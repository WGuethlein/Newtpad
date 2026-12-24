// Layer: platform -- what the built-in installer and the updater need from
// Windows:
//
//   - HKCU registry values and keys, through ONE prefix (reg_full). In a test
//     build every write and delete refuses unless a test root is set, and the
//     test root is a key under HKCU\Software\NewtpadTest -- so no test can ever
//     touch the owner's file associations, his Apps list or his PATH.
//   - a Start menu shortcut (IShellLinkW, hand-declared like dwrite.odin's COM)
//   - the shell / environment broadcasts (never in a test build)
//   - exe_replace: write a new exe beside the target, give the target a second
//     name (it may be RUNNING), put the new one under the first name in one step,
//     read it back. Every failure puts the target back as it was.
package platform

import "base:intrinsics"
import base "src:base"
import fmt "src:say"
import "core:strings"
import win "core:sys/windows"

foreign import advapi32_inst "system:Advapi32.lib"
foreign import kernel32_swap "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_swap {
	ReleaseMutex :: proc(hMutex: win.HANDLE) -> win.BOOL ---
}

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
//
// THE REGISTRY IS BEHIND THE PROCEDURES BELOW. In a test build each asks
// g_reg_fake (reg_fake.odin) first: with one set, the whole install runs against
// a table in memory and nothing reaches Windows. With none, every write refuses
// unless installtest set its own root.

when NEWTPAD_TESTS {
	// installtest's root: `Software\NewtpadTest\<pid>`. Empty: every write and
	// delete below REFUSES (a test build never touches the real HKCU keys).
	reg_test_root: string
	// How many times a broadcast or a recycle would have run, for the tests.
	install_broadcasts: int
	// The folder the last recycle was asked for.
	recycle_asked: string
	recycle_answer: bool // what Windows says to it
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return true}}
	_, ok := reg_full("x")
	return ok
}

@(optimization_mode = "favor_size")
reg_set_sz :: proc(sub, name, value: string, expand := false) -> bool {
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_set_sz(sub, name, value, expand)}}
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_set_dword(sub, name, v)}}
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_create_key(sub)}}
	full, ok := reg_full(sub)
	if !ok {return false}
	key: win.HKEY
	if win.RegCreateKeyExW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full), 0, nil, 0, win.KEY_WRITE, nil, &key, nil) != 0 {return false}
	win.RegCloseKey(key)
	return true
}

// What a registry read found. MISSING and FAILED are different answers on
// purpose: the user PATH is rewritten from what was read, and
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
@(optimization_mode = "favor_size")
reg_read_sz :: proc(sub, name: string) -> (value: string, expand: bool, res: Reg_Read) {
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_read_sz(sub, name)}}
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_delete_value(sub, name)}}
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_delete_tree(sub)}}
	full, ok := reg_full(sub)
	if !ok || sub == "" {return false}
	r := RegDeleteTreeW(win.HKEY_CURRENT_USER, win.utf8_to_wstring(full))
	return r == 0 || r == ERROR_FILE_NOT_FOUND
}

reg_key_exists :: proc(sub: string) -> bool {
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_key_exists(sub)}}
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
	when NEWTPAD_TESTS {if g_reg_fake != nil {return reg_fake_delete_if_empty(sub)}}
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
path_same_file :: #force_no_inline proc(a, b: string) -> bool {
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
// FOF_WANTNUKEWARNING: when Windows cannot recycle -- a
// folder too big for the bin, a bin set to delete at once, a %APPDATA%
// redirected to a network share -- it asks the user before it deletes for good,
// even with FOF_NOCONFIRMATION. That folder holds the text of unsaved tabs.
// A "No" there aborts, and this returns false: nothing was deleted.
folder_recycle :: proc(path: string) -> bool {
	when NEWTPAD_TESTS {
		install_broadcasts += 1
		recycle_asked = strings.clone(path)
		return recycle_answer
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

// The version in an exe's own VERSIONINFO: what the FILE is, whatever the
// registry says about it. Read as data (nothing of it runs) through kernel32's
// resource calls and not version.dll, which this program does not load. False
// when the file is not there, is not an exe or has no version.
exe_file_version :: proc(path: string) -> (v: [3]int, ok: bool) {
	v, _, ok = exe_version_info(path)
	return
}

// Is this a whole exe that calls itself Newtpad? Windows maps it as an image, which it
// does not do with half of one, and its version resource names the original file. That
// keeps a text file or another program out. It is no proof of where the file came
// from: the signature of a release is not kept on this PC.
exe_is_newtpad :: proc(path: string) -> bool {
	_, ours, ok := exe_version_info(path)
	return ok && ours
}

@(private = "file")
@(optimization_mode = "favor_size")
exe_version_info :: proc(path: string) -> (v: [3]int, ours: bool, ok: bool) {
	m := win.LoadLibraryExW(wide_path(path), nil, {.LOAD_LIBRARY_AS_DATAFILE, .LOAD_LIBRARY_AS_IMAGE_RESOURCE})
	if m == nil {return}
	defer win.FreeLibrary(m)
	// Two numbers in the place of names: VS_VERSION_INFO (1) and RT_VERSION (16).
	res := win.FindResourceW(m, transmute(win.LPCWSTR)uintptr(1), transmute(win.LPCWSTR)uintptr(16))
	if res == nil {return}
	size := int(win.SizeofResource(m, res))
	data := ([^]u8)(win.LockResource(win.LoadResource(m, res)))
	if data == nil {return}
	// VS_FIXEDFILEINFO follows a header whose key is a fixed string: 40 bytes.
	OFF :: 40
	if size < OFF + size_of(win.VS_FIXEDFILEINFO) {return}
	fi := intrinsics.unaligned_load((^win.VS_FIXEDFILEINFO)(&data[OFF]))
	if fi.dwSignature != 0xFEEF04BD {return}
	// A string in the resource is its key, zeros up to a multiple of four, its value.
	KEY, VALUE :: "OriginalFilename", "newtpad.exe"
	wide_at :: proc(d: [^]u8, size, at: int, s: string) -> bool {
		if at + 2 * len(s) + 2 > size {return false}
		for i in 0 ..< len(s) {if d[at + 2 * i] != s[i] || d[at + 2 * i + 1] != 0 {return false}}
		return d[at + 2 * len(s)] == 0 && d[at + 2 * len(s) + 1] == 0
	}
	for at := 0; at + 2 * len(KEY) < size && !ours; at += 2 {
		if !wide_at(data, size, at, KEY) {continue}
		ours = wide_at(data, size, (at + 2 * len(KEY) + 2 + 3) &~ 3, VALUE)
	}
	return {int(fi.dwFileVersionMS >> 16), int(fi.dwFileVersionMS & 0xFFFF), int(fi.dwFileVersionLS >> 16)}, ours, true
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
// failed. Every rollback step is checked, so a failure that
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
	// updateapplytest: called when the new exe is on the disk beside the target
	// (`.After_Stage`), when the old one has its other name (`.After_Aside`) and when
	// the new one is in place, before the readback (`.Before_Readback`), so a test
	// can hold a file, or end the process, at that exact moment.
	Replace_Step :: enum u8 {
		After_Stage,
		After_Aside,
		Before_Readback,
	}
	// Only the two renames, as on a drive that cannot do the replace in one step.
	exe_replace_renames_only: bool
	exe_replace_one_steps: int // how many replaces were done in one step
	// Windows refuses to put the old exe back (.Back), or to take the new one out
	// again (.Out): what no lock of another program can bring about any more.
	exe_replace_refuse: bit_set[enum {Back, Out}]
	exe_replace_hook: proc(step: Replace_Step, target, aside: string)
}

@(private = "file")
@(optimization_mode = "favor_size")
move_file :: #force_no_inline proc(from, to: string, replace := false) -> bool {
	flags := win.MOVEFILE_WRITE_THROUGH
	if replace {flags |= win.MOVEFILE_REPLACE_EXISTING}
	return bool(win.MoveFileExW(wide_path(from), wide_path(to), flags))
}

// The other name the old exe gets: `<target>.old-<pid>`, then `.old-<pid>-2` to
// `-9`. Per process, so an old exe still held by an old torn-off window never
// blocks this one; and more than one per process, because a second update in one
// run finds the first name held by the image that still runs. exe_cleanup_beside
// deletes these at the next start.
@(optimization_mode = "favor_size")
exe_aside_name :: proc(target: string, nth := 1) -> string {
	if nth <= 1 {return fmt.tprintf("%s.old-%d", target, process_id())}
	return fmt.tprintf("%s.old-%d-%d", target, process_id(), nth)
}

@(private = "file")
EXE_ASIDE_NAMES :: 9

// The first of them that is free, or that can be made free.
@(private = "file")
@(optimization_mode = "favor_size")
exe_aside_free :: proc(target: string) -> string {
	for i in 1 ..= EXE_ASIDE_NAMES {
		n := exe_aside_name(target, i)
		if e, _ := path_exists(n); !e || exe_delete_left(n) {return n}
	}
	return exe_aside_name(target)
}

// The name the new exe is written to first: `<target>.new-<pid>`. Per process, so
// two copies that update at the same moment never write one file.
@(optimization_mode = "favor_size")
exe_staged_name :: proc(target: string) -> string {
	return fmt.tprintf("%s.new-%d", target, process_id())
}

// Can a new file be made beside `target`? Asked before a download, because
// nothing can be installed into a folder that refuses it. The probe has the
// staged file's own name, holds no bytes and is gone when its handle closes.
exe_folder_writable :: proc(target: string) -> bool {
	when NEWTPAD_TESTS {if !install_allowed() {return true}} // no test paths set: exe_replace refuses later
	h := win.CreateFileW(wide_path(exe_staged_name(target)), win.GENERIC_WRITE, 0, nil, win.CREATE_ALWAYS, win.FILE_FLAG_DELETE_ON_CLOSE, nil)
	if h == win.INVALID_HANDLE_VALUE {return false}
	win.CloseHandle(h)
	return true
}

// Is `rest`, the part of a file name after the exe's own name, something a swap
// leaves behind? `.old-<pid>` (also with `-2` to `-9`), `.new-<pid>`, `.bad-<pid>`,
// and the `.new` and `.bad` of versions before the names had a number. Lowercase. The number of a
// process that still runs is not a leftover: it may be writing that file now.
// `.previous` never is: it can be the only copy of Newtpad left.
@(optimization_mode = "favor_size")
exe_leftover_suffix :: proc(rest: string) -> bool {
	if rest == ".new" || rest == ".bad" {return true}
	for p in ([]string{".old-", ".new-", ".bad-"}) {
		if !strings.has_prefix(rest, p) {continue}
		num := strings.trim_suffix(rest[len(p):], ".newtpad~") // the staged file's own temp file
		if n := len(num); p == ".old-" && n > 2 && num[n - 2] == '-' && num[n - 1] >= '2' && num[n - 1] <= '9' {num = num[:n - 2]}
		pid := 0
		if len(num) == 0 || len(num) > 10 {return false}
		for i in 0 ..< len(num) {
			if num[i] < '0' || num[i] > '9' {return false}
			pid = pid * 10 + int(num[i] - '0')
		}
		if p == ".old-" {return true} // an old exe that still runs refuses the delete itself
		return pid == int(process_id()) || !process_alive(u32(pid))
	}
	return false
}

// Where a roll back that failed keeps the old exe: `<target>.previous`. Nothing
// deletes it automatically; the error line names it.
@(optimization_mode = "favor_size")
exe_previous_name :: #force_no_inline proc(target: string) -> string {
	return strings.concatenate({target, ".previous"}, context.temp_allocator)
}

// A file opened so that it can be renamed through the handle, and so that nobody
// else can stop that: a program that wants the file without letting others rename it
// is refused while this handle is open. A scanner that has it already is waited for,
// up to 3 s (this runs on a worker). Nil when it keeps the file.
//
// The handle goes with the NAME it was opened by. Once another file has taken that
// name (replace in one step), a handle made through it protects nothing any more.
@(private = "file")
@(optimization_mode = "favor_size")
rename_open :: proc(path: string) -> win.HANDLE {
	TRIES :: 30
	for i in 0 ..< TRIES {
		// OPEN_REPARSE_POINT: a link is renamed itself, as MoveFileEx does it.
		h := win.CreateFileW(wide_path(path), win.DELETE | win.SYNCHRONIZE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_FLAG_OPEN_REPARSE_POINT | win.FILE_FLAG_WRITE_THROUGH, nil)
		if h != win.INVALID_HANDLE_VALUE {return h}
		if win.GetLastError() == ERROR_FILE_NOT_FOUND {break}
		if i + 1 < TRIES {win.Sleep(100)}
	}
	return nil
}

@(private = "file")
rename_close :: proc(h: ^win.HANDLE) {
	if h^ != nil {win.CloseHandle(h^)}
	h^ = nil
}

@(private = "file")
Rename_Way :: enum u8 {
	New_Name, // `to` must be free
	Over, // over a file at `to`
	// Over the file at `to`, in one step that never leaves the name without a file, also
	// when that is the exe of a process that runs. (Windows 10 and later on NTFS. A
	// running image can lose a name only while it has another one: exe_replace gives it
	// one first.)
	One_Step,
}

// Give the open file the name `to`. False when Windows will not, and then nothing
// has changed.
@(private = "file")
@(optimization_mode = "favor_size")
rename_to :: proc(h: win.HANDLE, to: string, way: Rename_Way) -> bool {
	if h == nil {return false}
	FileRenameInfo :: 3
	FileRenameInfoEx :: 22
	REPLACE_IF_EXISTS :: 0x1
	POSIX_SEMANTICS :: 0x2
	Info :: struct {
		flags: u32, // FileRenameInfo: a BOOLEAN, replace or not
		root:  win.HANDLE,
		bytes: u32,
		name:  [1]u16,
	}
	w := ([^]u16)(wide_path(to))
	n := 0
	for w[n] != 0 {n += 1}
	size := int(offset_of(Info, name)) + (n + 1) * 2
	buf, err := make([]u64, size / 8 + 1, context.temp_allocator)
	if err != nil {return false}
	info := (^Info)(raw_data(buf))
	info.bytes = u32(n * 2)
	copy(([^]u16)(&info.name)[:n], w[:n])
	class := FileRenameInfo
	switch way {
	case .New_Name:
	case .Over:
		info.flags = 1
	case .One_Step:
		class = FileRenameInfoEx
		info.flags = REPLACE_IF_EXISTS | POSIX_SEMANTICS
	}
	TRIES :: 10
	for i in 0 ..< TRIES {
		if win.SetFileInformationByHandle(h, win.FILE_INFO_BY_HANDLE_CLASS(class), info, win.DWORD(size)) {
			when NEWTPAD_TESTS {if way == .One_Step {exe_replace_one_steps += 1}}
			return true
		}
		switch win.GetLastError() {
		case win.ERROR_INVALID_PARAMETER, win.ERROR_NOT_SUPPORTED, win.ERROR_INVALID_FUNCTION, win.ERROR_ALREADY_EXISTS, win.ERROR_FILE_EXISTS:
			return false // the drive cannot do it, or the name is taken: no wait helps
		}
		if i + 1 < TRIES {win.Sleep(100)}
	}
	return false
}

// Take the read-only mark off, for a file that is to be renamed over or deleted.
// True when there was one.
@(private = "file")
readonly_clear :: proc(path: string) -> bool {
	a := win.GetFileAttributesW(wide_path(path))
	if a == win.INVALID_FILE_ATTRIBUTES || a & win.FILE_ATTRIBUTE_READONLY == 0 {return false}
	return bool(win.SetFileAttributesW(wide_path(path), a &~ win.FILE_ATTRIBUTE_READONLY))
}

// Delete a file that is Newtpad's by its exact name, read-only or not.
@(optimization_mode = "favor_size")
exe_delete_left :: proc(path: string) -> bool {
	readonly_clear(path)
	return file_delete(path)
}

// One swap at a time, over every Newtpad of this user: two copies that update at the
// same moment, perhaps to two versions, do not get between each other's steps. Not
// waited for longer than 10 s, and a process that ended with it leaves it free.
@(private = "file")
swap_lock :: proc() -> win.HANDLE {
	h := CreateMutexW(nil, win.FALSE, win.utf8_to_wstring(store_scoped("Local\\NewtpadSwap")))
	if h != nil {win.WaitForSingleObject(h, 10_000)}
	return h
}

@(private = "file")
swap_unlock :: proc(h: win.HANDLE) {
	if h == nil {return}
	ReleaseMutex(h)
	win.CloseHandle(h)
}

// Does the file at `path` hold exactly these bytes?
@(private = "file")
@(optimization_mode = "favor_size")
exe_is :: proc(path: string, size: int, hash: [32]u8) -> bool {
	back, ok := file_read_all(path, context.allocator) // the heap: this runs on a worker, and the exe is megabytes
	defer delete(back)
	return ok && len(back) == size && base.release_sha256(back) == hash
}

// Replace the file at `target` with `data` (already verified by the caller),
// safely: the design of the spec. `target` may be a running exe. On a failure the old
// exe is put back and the result says so; if putting it back fails too, the
// result says what is at the target now and the old exe is kept beside it under
// a name the next start does not delete. No staged file is left behind.
// A target that does not exist yet (a first install) is simply created.
//
// WHEN `target` HAS NO EXE. In the usual case never: the old one gets a second name,
// and the new one takes the first name in one step, so a power cut or a kill at any
// point leaves the old exe or the new one there. Where Windows refuses that step
// (FAT, some network drives) the old one is renamed aside and the new one renamed in,
// and for the instant between the two there is none. A process that ends just then
// leaves the folder without one: exe_repair_beside.
//
// BOTH FILES ARE HELD FIRST (rename_open), before the old one leaves its name. A
// scanner that has one of them is waited for while newtpad.exe is still where it
// was; and from then on no other program can take one of them and stand in the way
// of the second half, or of the way back.
//
// Before a failure is reported the target is looked at: the wanted bytes there are a
// success, whoever put them, and .No_Exe is said only when nothing is there.
@(optimization_mode = "favor_size")
exe_replace :: proc(target: string, data: []u8) -> (res: Replace_Result) {
	when NEWTPAD_TESTS {if !install_allowed() {return .Write_Failed}}
	lock := swap_lock()
	defer swap_unlock(lock)
	staged := exe_staged_name(target)
	want := base.release_sha256(data)
	file_delete(staged) // a leftover from a run that died mid-way
	trip :: proc(r: Replace_Result) -> bool {
		when NEWTPAD_TESTS {return exe_replace_trip == r} else {return false}
	}
	when NEWTPAD_TESTS {
		hook :: proc(step: Replace_Step, target, aside: string) {if exe_replace_hook != nil {exe_replace_hook(step, target, aside)}}
		may_back, may_out, may_link := .Back not_in exe_replace_refuse, .Out not_in exe_replace_refuse, !exe_replace_renames_only
	} else {
		hook :: proc(step: enum {After_Stage, After_Aside, Before_Readback}, target, aside: string) {}
		may_back, may_out, may_link :: true, true, true
	}
	// 1. Stage. file_write_atomic flushes and closes; the new bytes are on disk
	// beside the target before anything about the target changes. Then hold it.
	if trip(.Write_Failed) || !file_write_atomic(staged, data) {
		file_delete(staged)
		return .Write_Failed
	}
	hook(.After_Stage, target, staged)
	new_h := rename_open(staged)
	defer rename_close(&new_h)
	if new_h == nil {
		file_delete(staged) // refused too: the next start's cleanup takes it
		return .Write_Failed
	}
	// 2. Hold the old one, if there is one. Its read-only mark would refuse the one
	// step, and later the delete; a failed update puts it back.
	old_h, back_h: win.HANDLE
	defer {rename_close(&old_h);rename_close(&back_h)}
	had_target, _ := path_exists(target)
	was_readonly := had_target && readonly_clear(target)
	defer if was_readonly && res != .Ok {win.SetFileAttributesW(wide_path(target), win.GetFileAttributesW(wide_path(target)) | win.FILE_ATTRIBUTE_READONLY)}
	if had_target {
		if old_h = rename_open(target); old_h == nil {
			rename_close(&new_h)
			file_delete(staged)
			return .Aside_Failed
		}
	}
	// 3. In one step. A refusal leaves the target as it was, and the two renames try.
	aside := exe_aside_free(target)
	in_place := false
	if had_target && may_link && !trip(.Aside_Failed) && win.CreateHardLinkW(wide_path(aside), wide_path(target), nil) != win.FALSE {
		back_h = rename_open(aside) // the handle for the way back: `old_h` ends with its name
		hook(.After_Aside, target, aside)
		in_place = back_h != nil && !trip(.Move_Failed) && rename_to(new_h, target, .One_Step)
		if !in_place {
			rename_close(&back_h)
			file_delete(aside)
		}
	}
	// 4. With two renames: the target aside (if there is one), then the new one in.
	if !in_place {
		if had_target {
			aside = exe_aside_free(target)
			if trip(.Aside_Failed) || !rename_to(old_h, aside, .New_Name) {
				rename_close(&new_h)
				file_delete(staged)
				return .Aside_Failed
			}
			hook(.After_Aside, target, aside)
		}
		if trip(.Move_Failed) || !rename_to(new_h, target, .New_Name) {
			rename_close(&new_h)
			file_delete(staged)
			if !had_target {return .Move_Failed}
			if may_back && rename_to(old_h, target, .New_Name) {return .Move_Failed}
			if path_is_there(target) {
				// Another copy of Newtpad put its new exe there meanwhile.
				return .Ok if exe_is(target, len(data), want) else .Move_Failed
			}
			base.log_error("exe_replace: the old exe could not be put back at %s; it is at %s", target, aside)
			return replace_keep_old(target, aside, .No_Exe)
		}
	}
	hook(.Before_Readback, target, aside)
	// 5. Read it back: what is at `target` now is what was verified.
	if !trip(.Readback_Failed) && exe_is(target, len(data), want) {return .Ok}

	// The readback failed: the old exe back over the new one, in one step again.
	base.log_warn("exe_replace: the readback of %s did not match", target)
	if in_place && may_back && rename_to(back_h, target, .One_Step) {return .Readback_Failed}
	// Or take the new exe out, then put the old one back. Each step is checked.
	bad := fmt.tprintf("%s.bad-%d", target, process_id())
	file_delete(bad)
	out := may_out && rename_to(new_h, bad, .New_Name)
	if out {
		rename_close(&new_h)
		file_delete(bad)
	}
	if !had_target {
		if out {return .Readback_Failed}
		return .Kept_New // a first install: there is no old exe to keep
	}
	// The old exe back. Over the new one if it could not be moved out.
	if may_back && rename_to(back_h if in_place else old_h, target, .New_Name if out else .Over) {return .Readback_Failed}
	there := path_is_there(target)
	base.log_error("exe_replace: the old exe could not be put back at %s (the new one moved out: %v)", target, out)
	return replace_keep_old(target, aside, .Kept_New if there else .No_Exe)
}

// The roll back failed: keep the old exe under a name the next start's cleanup
// does not delete, and log where. Returns `r`.
@(private = "file")
@(optimization_mode = "favor_size")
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
	for i := EXE_ASIDE_NAMES; i >= 1; i -= 1 { // the last one taken
		if n := exe_aside_name(target, i); path_is_there(n) {return n}
	}
	return ""
}

@(private = "file")
path_is_there :: proc(path: string) -> bool {
	e, _ := path_exists(path)
	return e
}

// The install folder `dir` has no newtpad.exe, but one that a swap put aside: give it
// its name back. For a swap with two renames that was ended between them. By any
// Newtpad that starts, from any folder: the Start menu entry is dead until then.
//
// ONLY THERE. In a folder that other programs write to, Downloads above all, a file
// with such a name can come from anywhere, and this would make it a program.
//
// The kept one (`.previous`) first, then the newest `.old-<pid>`: both are an exe
// that ran here. Never an `.new-<pid>`: that one has not run yet. Each only when it is
// a whole exe that says it is Newtpad (exe_is_newtpad). The name is given back by a
// rename that replaces nothing, so an exe that comes meanwhile stays.
exe_repair_beside :: proc(dir: string) -> bool {
	NAME :: "newtpad.exe"
	target := fmt.tprintf("%s\\%s", dir, NAME)
	if path_is_there(target) {return false}
	best := ""
	newest: u64
	found, _ := dir_files(dir, NAME + ".*", true)
	for f in found {
		rest := strings.to_lower(f.name[len(NAME):], context.temp_allocator)
		kept := rest == ".previous"
		if !kept && !(strings.has_prefix(rest, ".old-") && exe_leftover_suffix(rest)) {continue}
		if !kept && best != "" && f.mtime <= newest {continue}
		if !exe_is_newtpad(fmt.tprintf("%s\\%s", dir, f.name)) {continue}
		best, newest = f.name, f.mtime
		if kept {break}
	}
	if best == "" || !move_file(fmt.tprintf("%s\\%s", dir, best), target) {return false}
	base.log_warn("update: %s had no %s; put %s back", dir, NAME, best)
	return true
}

// Delete what an earlier swap left beside `target` (exe_leftover_suffix). A file
// still in use (an old window still running) stays and is tried at the next
// start. Returns how many went.
//
// Never when nothing is at `target`: then an `.old-*` may be the only copy of
// Newtpad left (a roll back that failed). `.previous` is never deleted here.
@(optimization_mode = "favor_size")
exe_cleanup_beside :: proc(target: string) -> int {
	if e, _ := path_exists(target); !e {return 0}
	cut := strings.last_index_any(target, `\/`)
	if cut < 0 {return 0}
	dir, name := target[:cut], target[cut + 1:]
	found, _ := dir_files(dir, strings.concatenate({name, ".*"}, context.temp_allocator), true)
	n := 0
	for e in found {
		if !exe_leftover_suffix(strings.to_lower(e.name[len(name):], context.temp_allocator)) {continue}
		if exe_delete_left(fmt.tprintf("%s\\%s", dir, e.name)) {n += 1}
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
	ok := move_file(from, to)
	when NEWTPAD_TESTS {if ok {disk_step(to)}}
	return ok
}

// A yes/no message box for the uninstall mode (no window, no renderer there; the
// crash reporter's exception to spec). `default_no`: No has the focus.
@(optimization_mode = "favor_size")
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

@(optimization_mode = "favor_size")
message_info :: #force_no_inline proc(title, text: string) {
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
	// updatewaytest: one byte of the file is another one, its size and its name stay.
	file_poke_for_test :: proc(path: string, at: i64, b: u8) -> bool {
		h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		b := b
		n: win.DWORD
		win.SetFilePointerEx(h, win.LARGE_INTEGER(at), nil, win.FILE_BEGIN)
		return bool(win.WriteFile(h, &b, 1, &n, nil)) && n == 1
	}
	file_is_readonly_for_test :: proc(path: string) -> bool {
		a := win.GetFileAttributesW(wide_path(path))
		return a != win.INVALID_FILE_ATTRIBUTES && a & win.FILE_ATTRIBUTE_READONLY != 0
	}
	// updatewaytest: this process is ended now, by nothing it can stop.
	process_kill_self_for_test :: proc() {win.TerminateProcess(win.GetCurrentProcess(), PROCESS_KILLED_CODE)}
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
