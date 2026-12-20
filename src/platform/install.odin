// Layer: platform -- what the built-in installer and the updater need from
// Windows (installer/updater spec §5.1, §7; HANDOFF §6ez):
//
//   - HKCU registry values and keys, through ONE prefix (reg_full). In a test
//     build every write and delete refuses unless a test root is set, and the
//     test root is a key under HKCU\Software\NewtpadTest -- so no test can ever
//     touch the owner's file associations, his Apps list or his PATH.
//   - a Start menu shortcut (IShellLinkW, hand-declared like dwrite.odin's COM)
//   - the shell / environment broadcasts (never in a test build)
//   - exe_replace: write a new exe beside the target, rename the target aside
//     (Windows allows renaming a RUNNING exe), move the new one in, read it back.
//     Every failure puts the target back as it was.
package platform

import base "src:base"
import "core:fmt"
import "core:strings"
import win "core:sys/windows"

foreign import advapi32_inst "system:Advapi32.lib"

@(default_calling_convention = "system")
foreign advapi32_inst {
	RegDeleteTreeW :: proc(hKey: win.HKEY, lpSubKey: win.LPCWSTR) -> win.LSTATUS ---
	RegDeleteValueW :: proc(hKey: win.HKEY, lpValueName: win.LPCWSTR) -> win.LSTATUS ---
}

@(private = "file")
RRF_NOEXPAND :: 0x1000_0000
@(private = "file")
ERROR_FILE_NOT_FOUND :: 2

// --- the registry root ---------------------------------------------------------

when NEWTPAD_TESTS {
	// installtest's root: `Software\NewtpadTest\<pid>`. Empty: every write and
	// delete below REFUSES (a test build never touches the real HKCU keys).
	reg_test_root: string
	// How many times a broadcast or a recycle would have run, for the tests.
	install_broadcasts: int
}

// The real HKCU subkey for `sub`, or ok=false when this build may not write it.
@(private = "file")
reg_full :: proc(sub: string) -> (string, bool) {
	when NEWTPAD_TESTS {
		if reg_test_root == "" || !strings.has_prefix(reg_test_root, `Software\NewtpadTest\`) {return "", false}
		return strings.concatenate({reg_test_root, `\`, sub}, context.temp_allocator), true
	} else {
		return sub, true
	}
}

// May this build touch the install's registry and files at all?
install_allowed :: proc() -> bool {
	_, ok := reg_full("x")
	return ok
}

reg_set_sz :: proc(sub, name, value: string, expand := false) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	if win.RegCreateKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, nil, 0, win.KEY_WRITE, nil, &key, nil) != 0 {return false}
	defer win.RegCloseKey(key)
	w := win.utf8_to_utf16(value, context.temp_allocator)
	data := make([]u16, len(w) + 1, context.temp_allocator)
	copy(data, w)
	wn := win.utf8_to_wstring(name) if name != "" else nil
	return win.RegSetValueExW(key, wn, 0, win.REG_EXPAND_SZ if expand else win.REG_SZ, (^win.BYTE)(raw_data(data)), u32(len(data) * 2)) == 0
}

reg_set_dword :: proc(sub, name: string, v: u32) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	if win.RegCreateKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, nil, 0, win.KEY_WRITE, nil, &key, nil) != 0 {return false}
	defer win.RegCloseKey(key)
	val := v
	return win.RegSetValueExW(key, win.utf8_to_wstring(name), 0, win.REG_DWORD, (^win.BYTE)(&val), 4) == 0
}

// Make the key, with no values (an OpenWithList entry is a bare key).
reg_create_key :: proc(sub: string) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	if win.RegCreateKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, nil, 0, win.KEY_WRITE, nil, &key, nil) != 0 {return false}
	win.RegCloseKey(key)
	return true
}

// What a registry read found. MISSING and FAILED are different answers on
// purpose (red-team REVISE 1): the user PATH is rewritten from what was read, and
// a read that FAILED -- a value of another type (REG_MULTI_SZ, REG_BINARY), a
// value that grew between the two calls, text that is not valid UTF-16, a refused
// read -- must never be treated as "empty", or the rewrite would drop every
// other entry of the user's PATH.
Reg_Read :: enum u8 {
	Ok,
	Missing, // the key or the value does not exist
	Failed, // it exists, but could not be read as a string
}

@(private = "file")
ERROR_MORE_DATA :: 234

// A string value (REG_SZ or REG_EXPAND_SZ, NOT expanded). Temp-allocated.
reg_read_sz :: proc(sub, name: string) -> (value: string, expand: bool, res: Reg_Read) {
	full, fok := reg_full(sub)
	if !fok {return "", false, .Failed}
	wsub := win.utf8_to_wstring(full)
	wn := win.utf8_to_wstring(name) if name != "" else nil
	flags := u32(win.RRF_RT_REG_SZ | win.RRF_RT_REG_EXPAND_SZ | RRF_NOEXPAND)
	// Size, then read; the value can grow between the two (another program
	// writing PATH), which is ERROR_MORE_DATA: ask again, a few times.
	for _ in 0 ..< 4 {
		typ, size: u32
		r := win.RegGetValueW(win.HKEY_CURRENT_USER, wsub, wn, flags, &typ, nil, &size)
		if r == ERROR_FILE_NOT_FOUND {return "", false, .Missing}
		if r != 0 {return "", false, .Failed}
		buf := make([]u16, size / 2 + 1, context.temp_allocator)
		size = u32(len(buf) * 2)
		r = win.RegGetValueW(win.HKEY_CURRENT_USER, wsub, wn, flags, &typ, raw_data(buf), &size)
		if r == ERROR_MORE_DATA {continue}
		if r == ERROR_FILE_NOT_FOUND {return "", false, .Missing}
		if r != 0 {return "", false, .Failed}
		n := int(size / 2)
		for n > 0 && buf[n - 1] == 0 {n -= 1}
		s, err := win.utf16_to_utf8(buf[:n], context.temp_allocator)
		if err != nil {return "", false, .Failed}
		// utf16_to_utf8 turns a lone surrogate into U+FFFD instead of failing.
		// Written back, that would change the user's text: refuse it.
		if !utf16_pairs_ok(buf[:n]) {return "", false, .Failed}
		return s, typ == win.REG_EXPAND_SZ, .Ok
	}
	return "", false, .Failed
}

@(private = "file")
utf16_pairs_ok :: proc(u: []u16) -> bool {
	i := 0
	for i < len(u) {
		c := u[i]
		if c >= 0xD800 && c <= 0xDBFF {
			if i + 1 >= len(u) || u[i + 1] < 0xDC00 || u[i + 1] > 0xDFFF {return false}
			i += 2
			continue
		}
		if c >= 0xDC00 && c <= 0xDFFF {return false}
		i += 1
	}
	return true
}

// The same, for a caller that only needs "is there a readable string".
reg_get_sz :: proc(sub, name: string) -> (value: string, expand: bool, ok: bool) {
	v, e, r := reg_read_sz(sub, name)
	return v, e, r == .Ok
}

// Delete one value; a value that is not there is success.
reg_delete_value :: proc(sub, name: string) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	r := win.RegOpenKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, win.KEY_SET_VALUE, &key)
	if r == ERROR_FILE_NOT_FOUND {return true}
	if r != 0 {return false}
	defer win.RegCloseKey(key)
	d := RegDeleteValueW(key, win.utf8_to_wstring(name))
	return d == 0 || d == ERROR_FILE_NOT_FOUND
}

// Delete a key and everything under it; a key that is not there is success.
reg_delete_tree :: proc(sub: string) -> bool {
	full, ok := reg_full(sub)
	if !ok || sub == "" {return false}
	r := RegDeleteTreeW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full))
	return r == 0 || r == ERROR_FILE_NOT_FOUND
}

reg_key_exists :: proc(sub: string) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	if win.RegOpenKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, win.KEY_READ, &key) != 0 {return false}
	win.RegCloseKey(key)
	return true
}

// Delete `sub` only if it has no values and no subkeys (a per-extension key we
// may have created just to hold OpenWithList). Never deletes a key with content.
reg_delete_if_empty :: proc(sub: string) -> bool {
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	r := win.RegOpenKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, win.KEY_READ, &key)
	if r == ERROR_FILE_NOT_FOUND {return true}
	if r != 0 {return false}
	subs, vals: u32
	q := win.RegQueryInfoKeyW(key, nil, nil, nil, &subs, nil, nil, &vals, nil, nil, nil, nil)
	win.RegCloseKey(key)
	if q != 0 || subs != 0 || vals != 0 {return false}
	return RegDeleteTreeW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full)) == 0
}

when NEWTPAD_TESTS {
	// A READ-ONLY dump of a REAL HKCU key (no prefix), for installtest's "nothing
	// outside the test root changed" check: every value's name, type and bytes,
	// and every subkey, recursively. "" when the key does not exist.
	reg_snapshot_real :: proc(sub: string, allocator := context.temp_allocator) -> string {
		b := strings.builder_make(allocator)
		snap_key(&b, win.HKEY_CURRENT_USER, sub, 0)
		return strings.to_string(b)
	}

	@(private = "file")
	snap_key :: proc(b: ^strings.Builder, root: win.HKEY, sub: string, depth: int) {
		key: win.HKEY
		if win.RegOpenKeyExW(root, win.utf8_to_wstring(sub), 0, win.KEY_READ, &key) != 0 || depth > 8 {return}
		defer win.RegCloseKey(key)
		fmt.sbprintf(b, "[%s]\n", sub)
		for i: u32 = 0;; i += 1 {
			name: [512]u16
			nl := u32(len(name))
			data: [4096]win.BYTE
			dl := u32(len(data))
			typ: u32
			if win.RegEnumValueW(key, i, &name[0], &nl, nil, &typ, &data[0], &dl) != 0 {break}
			n, _ := win.utf16_to_utf8(name[:nl], context.temp_allocator)
			fmt.sbprintf(b, "%s=%d:%s\n", n, typ, base.release_hex_encode(transmute([]u8)data[:dl]))
		}
		for i: u32 = 0;; i += 1 {
			name: [512]u16
			nl := u32(len(name))
			if win.RegEnumKeyExW(key, i, &name[0], &nl, nil, nil, nil, nil) != 0 {break}
			n, _ := win.utf16_to_utf8(name[:nl], context.temp_allocator)
			snap_key(b, root, strings.concatenate({sub, `\`, n}, context.temp_allocator), depth + 1)
		}
	}

	// Is the test root empty (no values, no subkeys)? ok=false: it does not exist.
	reg_test_root_empty :: proc() -> (empty, ok: bool) {
		key: win.HKEY
		if reg_test_root == "" || win.RegOpenKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(reg_test_root), 0, win.KEY_READ, &key) != 0 {return false, false}
		defer win.RegCloseKey(key)
		subs, vals: u32
		if win.RegQueryInfoKeyW(key, nil, nil, nil, &subs, nil, nil, &vals, nil, nil, nil, nil) != 0 {return false, false}
		return subs == 0 && vals == 0, true
	}

	// Delete the test root itself (installtest's cleanup).
	reg_test_root_delete :: proc() {
		if !strings.has_prefix(reg_test_root, `Software\NewtpadTest\`) {return}
		RegDeleteTreeW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(reg_test_root))
		// And the parent, if no other test left a root there.
		parent := win.utf8_to_wstring(`Software\NewtpadTest`)
		key: win.HKEY
		if win.RegOpenKeyExW(win.HKEY_CURRENT_USER, parent, 0, win.KEY_READ, &key) == 0 {
			subs, vals: u32
			win.RegQueryInfoKeyW(key, nil, nil, nil, &subs, nil, nil, &vals, nil, nil, nil, nil)
			win.RegCloseKey(key)
			if subs == 0 && vals == 0 {RegDeleteTreeW(win.HKEY_CURRENT_USER, parent)}
		}
	}
}

// --- folders -------------------------------------------------------------------

// A known folder's path ("" when Windows has none). Temp-allocated.
@(private = "file")
folder_known :: proc(folder: win.GUID) -> string {
	id := folder
	p: win.LPWSTR
	if hr := win.SHGetKnownFolderPath(&id, 0, nil, &p); !win.SUCCEEDED(hr) || p == nil {return ""}
	defer win.CoTaskMemFree(p)
	u := ([^]u16)(p)
	n := 0
	for u[n] != 0 {n += 1}
	s, err := win.utf16_to_utf8(u[:n], context.temp_allocator)
	return "" if err != nil else s
}

folder_local_appdata :: proc() -> string {return folder_known(win.FOLDERID_LocalAppData)}
folder_roaming_appdata :: proc() -> string {return folder_known(win.FOLDERID_RoamingAppData)}
folder_start_menu_programs :: proc() -> string {return folder_known(win.FOLDERID_Programs)}

// Two paths name the same file (case-insensitive, `/` = `\`, extended prefix and
// 8.3 names resolved). For "is this exe the installed one".
path_same_file :: proc(a, b: string) -> bool {
	norm :: proc(p: string) -> string {
		s, _ := strings.replace_all(path_identity(p), "/", `\`, context.temp_allocator)
		return strings.trim_right(s, `\`)
	}
	return strings.equal_fold(norm(a), norm(b))
}

// --- the broadcasts ------------------------------------------------------------

// Tell Explorer the file associations changed, and every top-level window that
// the user environment did (PATH). Never in a test build: the tests count them.
install_notify_shell :: proc() {
	when NEWTPAD_TESTS {
		install_broadcasts += 1
	} else {
		win.SHChangeNotify(win.SHCNE_ASSOCCHANGED, win.SHCNF_IDLIST, nil, nil)
		SMTO_ABORTIFHUNG :: 0x0002
		res: win.DWORD_PTR
		win.SendMessageTimeoutW(win.HWND_BROADCAST, win.WM_SETTINGCHANGE, 0, win.LPARAM(uintptr(rawptr(win.utf8_to_wstring("Environment")))), SMTO_ABORTIFHUNG, 2000, &res)
	}
}

// Send a folder to the Recycle Bin (recoverable). In a test build: refused and
// counted -- the owner's Recycle Bin is outside the test's temp folder.
//
// FOF_WANTNUKEWARNING (red-team REVISE 4): when Windows cannot recycle -- a
// folder too big for the bin, a bin set to delete at once, a %APPDATA%
// redirected to a network share -- it asks the user before it deletes for good,
// even with FOF_NOCONFIRMATION. That folder holds the text of unsaved tabs.
// A "No" there aborts, and this returns false: nothing was deleted.
folder_recycle :: proc(path: string) -> bool {
	when NEWTPAD_TESTS {
		install_broadcasts += 1
		return false
	} else {
		w := win.utf8_to_utf16(path, context.temp_allocator)
		from := make([]u16, len(w) + 2, context.temp_allocator) // double NUL-terminated
		copy(from, w)
		op := win.SHFILEOPSTRUCTW {
			wFunc  = win.FO_DELETE,
			pFrom  = cstring16(raw_data(from)),
			fFlags = win.FILEOP_FLAGS(win.FOF_ALLOWUNDO | win.FOF_WANTNUKEWARNING | win.FOF_NOCONFIRMATION | win.FOF_SILENT | win.FOF_NOERRORUI),
		}
		return win.SHFileOperationW(&op) == 0 && !bool(op.fAnyOperationsAborted)
	}
}

// --- the Start menu shortcut (IShellLinkW + IPersistFile) ------------------------

@(private = "file")
CLSID_ShellLink := win.GUID{0x00021401, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
@(private = "file")
IID_IShellLinkW := win.GUID{0x000214F9, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}
@(private = "file")
IID_IPersistFile := win.GUID{0x0000010B, 0x0000, 0x0000, {0xC0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x46}}

@(private = "file")
IShellLinkW :: struct {
	vt: ^IShellLinkW_VT,
}
// The vtable in declaration order (ShObjIdl_core.h). Only the slots called are typed.
@(private = "file")
IShellLinkW_VT :: struct {
	QueryInterface:      proc "system" (this: rawptr, riid: ^win.GUID, out: ^rawptr) -> win.HRESULT,
	AddRef:              rawptr,
	Release:             proc "system" (this: rawptr) -> u32,
	GetPath:             proc "system" (this: rawptr, file: [^]u16, cch: i32, fd: rawptr, flags: u32) -> win.HRESULT,
	GetIDList:           rawptr,
	SetIDList:           rawptr,
	GetDescription:      rawptr,
	SetDescription:      proc "system" (this: rawptr, name: win.LPCWSTR) -> win.HRESULT,
	GetWorkingDirectory: rawptr,
	SetWorkingDirectory: proc "system" (this: rawptr, dir: win.LPCWSTR) -> win.HRESULT,
	GetArguments:        rawptr,
	SetArguments:        rawptr,
	GetHotkey:           rawptr,
	SetHotkey:           rawptr,
	GetShowCmd:          rawptr,
	SetShowCmd:          rawptr,
	GetIconLocation:     rawptr,
	SetIconLocation:     proc "system" (this: rawptr, path: win.LPCWSTR, idx: i32) -> win.HRESULT,
	SetRelativePath:     rawptr,
	Resolve:             rawptr,
	SetPath:             proc "system" (this: rawptr, file: win.LPCWSTR) -> win.HRESULT,
}
@(private = "file")
IPersistFile :: struct {
	vt: ^IPersistFile_VT,
}
@(private = "file")
IPersistFile_VT :: struct {
	QueryInterface: rawptr,
	AddRef:         rawptr,
	Release:        proc "system" (this: rawptr) -> u32,
	GetClassID:     rawptr,
	IsDirty:        rawptr,
	Load:           proc "system" (this: rawptr, name: win.LPCWSTR, mode: u32) -> win.HRESULT,
	Save:           proc "system" (this: rawptr, name: win.LPCWSTR, remember: win.BOOL) -> win.HRESULT,
}

// COM for this thread, if nobody has set it up yet. `owned`: we must
// CoUninitialize. A thread already in another apartment (RPC_E_CHANGED_MODE)
// can still create a shell link.
@(private = "file")
com_enter :: proc() -> (owned: bool) {
	hr := win.CoInitializeEx(nil, .APARTMENTTHREADED)
	return hr == 0 || hr == 1 // S_OK, S_FALSE
}

@(private = "file")
shell_link_new :: proc() -> ^IShellLinkW {
	sl: ^IShellLinkW
	if win.CoCreateInstance(&CLSID_ShellLink, nil, win.CLSCTX_INPROC_SERVER, &IID_IShellLinkW, (^rawptr)(&sl)) != 0 {return nil}
	return sl
}

// Write a .lnk at `lnk` that starts `target` in `workdir`. Overwrites one that
// is there (an older install's), which is what makes a reinstall in place.
shortcut_create :: proc(lnk, target, workdir, desc: string) -> bool {
	when NEWTPAD_TESTS {if !install_allowed() {return false}}
	owned := com_enter()
	defer if owned {win.CoUninitialize()}
	sl := shell_link_new()
	if sl == nil {return false}
	defer sl.vt.Release(sl)
	if sl.vt.SetPath(sl, win.utf8_to_wstring(target)) != 0 {return false}
	sl.vt.SetWorkingDirectory(sl, win.utf8_to_wstring(workdir))
	sl.vt.SetDescription(sl, win.utf8_to_wstring(desc))
	sl.vt.SetIconLocation(sl, win.utf8_to_wstring(target), 0)
	pf: ^IPersistFile
	if sl.vt.QueryInterface(sl, &IID_IPersistFile, (^rawptr)(&pf)) != 0 || pf == nil {return false}
	defer pf.vt.Release(pf)
	return pf.vt.Save(pf, win.utf8_to_wstring(lnk), win.TRUE) == 0
}

// The target a .lnk points at ("" when it cannot be read). Temp-allocated.
shortcut_target :: proc(lnk: string) -> string {
	owned := com_enter()
	defer if owned {win.CoUninitialize()}
	sl := shell_link_new()
	if sl == nil {return ""}
	defer sl.vt.Release(sl)
	pf: ^IPersistFile
	if sl.vt.QueryInterface(sl, &IID_IPersistFile, (^rawptr)(&pf)) != 0 || pf == nil {return ""}
	defer pf.vt.Release(pf)
	if pf.vt.Load(pf, win.utf8_to_wstring(lnk), 0) != 0 {return ""}
	buf: [1024]u16
	if sl.vt.GetPath(sl, &buf[0], i32(len(buf)), nil, 0) != 0 {return ""}
	n := 0
	for n < len(buf) && buf[n] != 0 {n += 1}
	s, _ := win.utf16_to_utf8(buf[:n], context.temp_allocator)
	return s
}

// --- the exe swap ----------------------------------------------------------------

// What exe_replace did, as the FINAL state of the target -- not only which step
// failed (red-team REVISE 5). Every rollback step is checked, so a failure that
// could not be undone is reported as what it left, never as "nothing changed".
Replace_Result :: enum u8 {
	Ok,
	Write_Failed, // the new exe could not be written beside the target; the target is untouched
	Aside_Failed, // the target could not be renamed aside; the target is untouched
	Move_Failed, // the new exe could not be moved in; the old one is back at the target
	Readback_Failed, // what landed was not what was verified; the old one is back at the target
	// The roll back itself failed. The old exe is kept at exe_previous_name(target)
	// (or, if even that rename failed, at exe_aside_name), which the cleanup at
	// the next start never deletes.
	Kept_New, // the readback failed and the NEW exe is still at the target
	No_Exe, // nothing is at the target; the old exe is at the kept path
}

// The rollback has failed for good: the result says where the old exe is.
replace_result_kept_old :: proc(r: Replace_Result) -> bool {return r == .Kept_New || r == .No_Exe}

when NEWTPAD_TESTS {
	// updateapplytest: fail at this step as though Windows had refused it.
	exe_replace_trip: Replace_Result
	// updateapplytest: called after the target was renamed aside (`.After_Aside`)
	// and after the new exe is in place, before the readback (`.Before_Readback`),
	// so a test can hold a file open at the exact moment a real lock would land.
	Replace_Step :: enum u8 {
		After_Aside,
		Before_Readback,
	}
	exe_replace_hook: proc(step: Replace_Step, target, aside: string)
}

@(private = "file")
move_file :: proc(from, to: string, replace := false) -> bool {
	flags := win.MOVEFILE_WRITE_THROUGH
	if replace {flags |= win.MOVEFILE_REPLACE_EXISTING}
	return bool(win.MoveFileExW(wide_path(from), wide_path(to), flags))
}

// A rename that an antivirus scan or the indexer can block for a moment: tried
// up to `tries` times, 100 ms apart. Used on every rename of exe_replace (it
// runs on a worker, so the wait blocks no frame). The forward steps had no
// retry until v0.141.0: updateapplytest's "running exe" case failed now and
// then under load with Aside_Failed, which a real update would hit too when a
// scan holds the just-started exe.
@(private = "file")
move_retry :: proc(from, to: string, replace: bool, tries := 10) -> bool {
	for i in 0 ..< tries {
		if move_file(from, to, replace) {return true}
		if i + 1 < tries {win.Sleep(100)}
	}
	return false
}

// The name the running exe is moved to: `<target>.old-<pid>`. Per process, so a
// previous update's old exe still held by an old torn-off window never blocks
// this one. exe_cleanup_beside deletes these at the next start.
exe_aside_name :: proc(target: string) -> string {
	return fmt.tprintf("%s.old-%d", target, process_id())
}

// Where a roll back that failed keeps the old exe: `<target>.previous`. Nothing
// deletes it automatically; the error line names it.
exe_previous_name :: proc(target: string) -> string {
	return strings.concatenate({target, ".previous"}, context.temp_allocator)
}

// Replace the file at `target` with `data` (already verified by the caller),
// safely: §5.1 of the spec. `target` may be a running exe. On a failure the old
// exe is put back and the result says so; if putting it back fails too, the
// result says what is at the target now and the old exe is kept beside it under
// a name the next start does not delete. No `.new` is left behind.
// A target that does not exist yet (a first install) is simply created.
exe_replace :: proc(target: string, data: []u8) -> Replace_Result {
	when NEWTPAD_TESTS {if !install_allowed() {return .Write_Failed}}
	staged := strings.concatenate({target, ".new"}, context.temp_allocator)
	aside := exe_aside_name(target)
	file_delete(staged) // a leftover from a run that died mid-way
	trip :: proc(r: Replace_Result) -> bool {
		when NEWTPAD_TESTS {return exe_replace_trip == r} else {return false}
	}
	hook :: proc(step: int, target, aside: string) {
		when NEWTPAD_TESTS {if exe_replace_hook != nil {exe_replace_hook(Replace_Step(step), target, aside)}}
	}
	// 1. Stage. file_write_atomic flushes and closes; the new bytes are on disk
	// beside the target before anything about the target changes.
	if trip(.Write_Failed) || !file_write_atomic(staged, data) {
		file_delete(staged)
		return .Write_Failed
	}
	// 2. The target aside (if there is one).
	had_target, _ := path_exists(target)
	if had_target {
		file_delete(aside)
		if trip(.Aside_Failed) || !move_retry(target, aside, false) {
			file_delete(staged)
			return .Aside_Failed
		}
	}
	hook(0, target, aside)
	// 3. The new one in.
	if trip(.Move_Failed) || !move_retry(staged, target, false) {
		file_delete(staged)
		if !had_target {return .Move_Failed}
		if move_retry(aside, target, false) {return .Move_Failed}
		base.log_error("exe_replace: the old exe could not be put back at %s; it is at %s", target, aside)
		return replace_keep_old(target, aside, .No_Exe)
	}
	hook(1, target, aside)
	// 4. Read it back: what is at `target` now is what was verified.
	back, ok := file_read_all(target, context.allocator) // the heap: this runs on a worker, and the exe is megabytes
	defer delete(back)
	want := base.release_sha256(data)
	if !trip(.Readback_Failed) && ok && len(back) == len(data) && base.release_sha256(back) == want {return .Ok}

	// The readback failed: take the new exe out, then put the old one back.
	// Each step is checked; a lock (an antivirus scan of the new file) can make
	// any of them fail, so each is retried before giving up.
	base.log_warn("exe_replace: the readback of %s did not match (read ok=%v)", target, ok)
	bad := strings.concatenate({target, ".bad"}, context.temp_allocator)
	file_delete(bad)
	out := move_retry(target, bad, false)
	if out {file_delete(bad)}
	if !had_target {
		if out {return .Readback_Failed}
		return .Kept_New // a first install: there is no old exe to keep
	}
	// The old exe back. Over the new one if it could not be moved out.
	if move_retry(aside, target, !out) {return .Readback_Failed}
	base.log_error("exe_replace: the old exe could not be put back at %s (the new one moved out: %v)", target, out)
	return replace_keep_old(target, aside, .No_Exe if out else .Kept_New)
}

// The roll back failed: keep the old exe under a name the next start's cleanup
// does not delete, and log where. Returns `r`.
@(private = "file")
replace_keep_old :: proc(target, aside: string, r: Replace_Result) -> Replace_Result {
	prev := exe_previous_name(target)
	if move_file(aside, prev, true) {
		base.log_error("exe_replace: the old exe is kept at %s", prev)
	} else {
		base.log_error("exe_replace: the old exe stays at %s", aside)
	}
	return r
}

// Where a failed roll back left the old exe ("" if it is not there).
exe_kept_old :: proc(target: string) -> string {
	if e, _ := path_exists(exe_previous_name(target)); e {return exe_previous_name(target)}
	if e, _ := path_exists(exe_aside_name(target)); e {return exe_aside_name(target)}
	return ""
}

// Delete what an earlier swap left beside `target`: `<name>.old-*`, `<name>.new`,
// `<name>.bad`. A file still in use (an old window still running) stays and is
// tried at the next start. Returns how many went.
//
// Never when nothing is at `target`: then an `.old-*` may be the only copy of
// Newtpad left (a roll back that failed). `.previous` is never deleted here.
exe_cleanup_beside :: proc(target: string) -> int {
	if e, _ := path_exists(target); !e {return 0}
	cut := strings.last_index_any(target, `\/`)
	if cut < 0 {return 0}
	dir, name := target[:cut], target[cut + 1:]
	names, ok := dir_entries(dir, context.temp_allocator)
	if !ok {return 0}
	n := 0
	for e in names {
		if !strings.has_prefix(strings.to_lower(e, context.temp_allocator), strings.to_lower(name, context.temp_allocator)) {continue}
		rest := strings.to_lower(e[len(name):], context.temp_allocator)
		if !(strings.has_prefix(rest, ".old-") || rest == ".new" || rest == ".bad") {continue}
		if file_delete(fmt.tprintf("%s\\%s", dir, e)) {n += 1}
	}
	return n
}

// Move this running exe out of the way (uninstall: the one file that cannot be
// deleted while it runs) to `dest`. Same volume as %TEMP% is the usual case;
// MOVEFILE_COPY_ALLOWED is NOT used -- a copy would leave the original in place.
// Also the session rescue's move of a backup to the Recovered folder
// (session.odin recovered_move): a rename needs no read, so it works on a file
// another program holds open with share-delete, and it never replaces a file.
file_move :: proc(from, to: string) -> bool {
	return move_file(from, to)
}

// A yes/no message box for the uninstall mode (no window, no renderer there; the
// crash reporter's exception to spec §11.5). `default_no`: No has the focus.
message_yes_no :: proc(title, text: string, default_no := false) -> bool {
	MB_YESNO :: 0x4
	MB_ICONQUESTION :: 0x20
	MB_DEFBUTTON2 :: 0x100
	IDYES :: 6
	when NEWTPAD_TESTS {return false} // a test build never puts up a box
	flags := u32(MB_YESNO | MB_ICONQUESTION)
	if default_no {flags |= MB_DEFBUTTON2}
	return win.MessageBoxW(nil, win.utf8_to_wstring(text), win.utf8_to_wstring(title), flags) == IDYES
}

message_info :: proc(title, text: string) {
	MB_ICONINFORMATION :: 0x40
	when NEWTPAD_TESTS {return}
	win.MessageBoxW(nil, win.utf8_to_wstring(text), win.utf8_to_wstring(title), MB_ICONINFORMATION)
}

when NEWTPAD_TESTS {
	// updateapplytest: a handle on `path` that does NOT share delete, so renaming
	// the file fails the way it does when another program holds it.
	file_hold_no_delete_for_test :: proc(path: string) -> rawptr {
		h := win.CreateFileW(wide_path(path), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		return nil if h == win.INVALID_HANDLE_VALUE else rawptr(h)
	}
	handle_close_for_test :: proc(h: rawptr) {if h != nil {win.CloseHandle(win.HANDLE(h))}}

	// updateapplytest: start `exe args` with no window and keep its process
	// handle, so the test can prove the image is in use and then wait for it.
	process_start_for_test :: proc(exe: string, args: []string) -> rawptr {
		si: win.STARTUPINFOW
		si.cb = size_of(si)
		si.dwFlags = win.STARTF_USESTDHANDLES
		pi: win.PROCESS_INFORMATION
		cmd := win.utf8_to_wstring(cmdline_quote(exe, args), context.temp_allocator)
		if !win.CreateProcessW(nil, cmd, nil, nil, win.FALSE, win.CREATE_NO_WINDOW, nil, nil, &si, &pi) {return nil}
		win.CloseHandle(pi.hThread)
		return rawptr(pi.hProcess)
	}
	// Wait for it; true when it exited inside `ms`. Closes the handle either way
	// (a child that does not exit is ended: it is the test's own, never the owner's).
	process_wait_for_test :: proc(h: rawptr, ms: u32) -> bool {
		if h == nil {return false}
		defer win.CloseHandle(win.HANDLE(h))
		if win.WaitForSingleObject(win.HANDLE(h), ms) == win.WAIT_OBJECT_0 {return true}
		win.TerminateProcess(win.HANDLE(h), PROCESS_KILLED_CODE)
		win.WaitForSingleObject(win.HANDLE(h), 5000)
		return false
	}
}

when NEWTPAD_TESTS {
	// installtest: write a value of any type (REG_MULTI_SZ, REG_BINARY) under the
	// test root, to give the PATH code a value it cannot read as text.
	reg_set_raw_for_test :: proc(sub, name: string, typ: u32, data: []u8) -> bool {
		full, ok := reg_full(sub)
		if !ok {return false}
		key: win.HKEY
		if win.RegCreateKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, nil, 0, win.KEY_WRITE, nil, &key, nil) != 0 {return false}
		defer win.RegCloseKey(key)
		return win.RegSetValueExW(key, win.utf8_to_wstring(name), 0, typ, (^win.BYTE)(raw_data(data)), u32(len(data))) == 0
	}
}
