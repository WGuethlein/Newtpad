// Layer: platform -- what saveopentest needs of Windows to set its files up: links,
// permissions, the read-only mark, range locks. Tests only; the program layer calls
// no Win32. Every path is one of the test's own.
package platform

import "core:time"
import win "core:sys/windows"

when NEWTPAD_TESTS {
	foreign import advapi32_testkit "system:Advapi32.lib"
	@(default_calling_convention = "system")
	foreign advapi32_testkit {
		@(link_name = "SetFileSecurityW")
		testkit_SetFileSecurityW :: proc(name: win.wstring, info: win.DWORD, sd: rawptr) -> win.BOOL ---
	}

	foreign import kernel32_testkit "system:Kernel32.lib"
	@(default_calling_convention = "system")
	foreign kernel32_testkit {
		@(link_name = "SetFileTime")
		testkit_SetFileTime :: proc(h: win.HANDLE, created, accessed, written: ^win.FILETIME) -> win.BOOL ---
	}

	// A symbolic link at `link` to `target`, which can be relative and need not
	// exist. False without Developer Mode or administrator rights.
	symlink_for_test :: proc(link, target: string, dir := false) -> bool {
		flags := win.DWORD(0x2) // SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE
		if dir {flags |= 0x1}
		return bool(win.CreateSymbolicLinkW(wide_path(link), wide_path(target), flags))
	}

	// A new file with `body`, whatever the length of its name.
	file_make_for_test :: proc(path, body: string) -> bool {
		h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, 0, nil, win.CREATE_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		n: win.DWORD
		b := transmute([]u8)body
		return bool(win.WriteFile(h, raw_data(b), u32(len(b)), &n, nil))
	}

	path_is_link_for_test :: proc(path: string) -> bool {
		a := win.GetFileAttributesW(wide_path(path))
		return a != win.INVALID_FILE_ATTRIBUTES && a & win.FILE_ATTRIBUTE_REPARSE_POINT != 0
	}

	file_truncate_for_test :: proc(path: string, size: i64) -> bool {
		h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, 0, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		return bool(win.SetFilePointerEx(h, win.LARGE_INTEGER(size), nil, win.FILE_BEGIN)) && bool(win.SetEndOfFile(h))
	}

	// What a scanner or a cloud folder does to a file: an attribute, and no byte and no time.
	file_attribute_flip_for_test :: proc(path: string) -> bool {
		w := wide_path(path)
		return bool(win.SetFileAttributesW(w, (win.GetFileAttributesW(w) & 0x3F) ~ 0x2000)) // "not indexed"
	}

	file_is_read_only_for_test :: proc(path: string) -> bool {
		a := win.GetFileAttributesW(wide_path(path))
		return a != win.INVALID_FILE_ATTRIBUTES && a & win.FILE_ATTRIBUTE_READONLY != 0
	}

	// A pipe that nobody reads: a write into it waits for ever, in Windows itself.
	pipe_stuck_for_test :: proc() -> (write, read: rawptr, ok: bool) {
		r, w: win.HANDLE
		ok = bool(win.CreatePipe(&r, &w, nil, 4096))
		return rawptr(w), rawptr(r), ok
	}
	pipe_write_for_test :: proc(h: rawptr, data: []u8) -> bool {
		n: win.DWORD
		return bool(win.WriteFile(win.HANDLE(h), raw_data(data), win.DWORD(len(data)), &n, nil))
	}

	last_error_set_for_test :: proc(code: u32) {win.SetLastError(code)}

	// Is this a thread that a test started, not the one that reads the document? The
	// first caller of thread_main_for_test is that one.
	@(private = "file")
	testkit_main: win.DWORD
	thread_main_for_test :: proc() {testkit_main = win.GetCurrentThreadId()}
	thread_is_other_for_test :: proc() -> bool {return win.GetCurrentThreadId() != testkit_main}

	// The end of this process, here and now: no defer runs and nothing is flushed.
	process_end_for_test :: proc(code: u32) {
		win.TerminateProcess(win.GetCurrentProcess(), code)
	}

	// Start `exe args`, wait until the file `go` is there, and end the process `ms` later.
	// ms < 0: let it finish. `took`: from `go` to its end, in ms.
	process_kill_for_test :: proc(exe: string, args: []string, go: string, ms: int) -> (took: int, ended: bool) {
		si: win.STARTUPINFOW
		si.cb = size_of(si)
		si.dwFlags = win.STARTF_USESTDHANDLES
		pi: win.PROCESS_INFORMATION
		if !win.CreateProcessW(nil, win.utf8_to_wstring(cmdline_quote(exe, args), context.temp_allocator), nil, nil, win.BOOL(false), win.CREATE_NO_WINDOW, nil, nil, &si, &pi) {return}
		win.CloseHandle(pi.hThread)
		defer win.CloseHandle(pi.hProcess)
		wgo := wide_path(go)
		for i := 0; i < 60_000 && win.GetFileAttributesW(wgo) == win.INVALID_FILE_ATTRIBUTES; i += 1 {
			if win.WaitForSingleObject(pi.hProcess, 1) == win.WAIT_OBJECT_0 {break}
		}
		t := u64(time.tick_now()._nsec / 1_000_000)
		ended = win.WaitForSingleObject(pi.hProcess, 120_000 if ms < 0 else win.DWORD(ms)) != win.WAIT_OBJECT_0
		if ended {
			win.TerminateProcess(pi.hProcess, 99)
			win.WaitForSingleObject(pi.hProcess, 10_000)
		}
		return int(u64(time.tick_now()._nsec / 1_000_000) - t), ended
	}

	// Permissions from an SDDL text. The owner of a file can always set them back.
	file_permissions_for_test :: proc(path, sddl: string) -> bool {
		sd: rawptr
		if !drive_ConvertSddl(win.utf8_to_wstring(sddl), 1, &sd, nil) {return false}
		defer win.LocalFree(sd)
		return bool(testkit_SetFileSecurityW(wide_path(path), 0x4, sd)) // DACL_SECURITY_INFORMATION
	}

	// Lock [off, off + n) of `path` against every other handle, this process's own
	// included, as a database does. file_release_for_test ends it.
	file_lock_range_for_test :: proc(path: string, off, n: i64) -> (h: rawptr, ok: bool) {
		fh := win.CreateFileW(wide_path(path), win.GENERIC_READ | win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if fh == win.INVALID_HANDLE_VALUE {return nil, false}
		ov: win.OVERLAPPED
		ov.OffsetFull = u64(off)
		if !win.LockFileEx(fh, 0x3, 0, u32(n), u32(n >> 32), &ov) { // exclusive, fail at once
			win.CloseHandle(fh)
			return nil, false
		}
		return rawptr(fh), true
	}

	// The same as a program that only reads: a shared lock. Other programs can read, and
	// nobody can write there.
	file_lock_shared_for_test :: proc(path: string, off, n: i64) -> (h: rawptr, ok: bool) {
		fh := win.CreateFileW(wide_path(path), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if fh == win.INVALID_HANDLE_VALUE {return nil, false}
		ov: win.OVERLAPPED
		ov.OffsetFull = u64(off)
		if !win.LockFileEx(fh, 0x1, 0, u32(n), u32(n >> 32), &ov) {
			win.CloseHandle(fh)
			return nil, false
		}
		return rawptr(fh), true
	}

	// `path` mapped for reading, as an indexer or a viewer does, with the file itself
	// closed again. file_unmap_for_test ends it.
	file_map_for_test :: proc(path: string) -> (view: rawptr) {
		fh := win.CreateFileW(wide_path(path), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if fh == win.INVALID_HANDLE_VALUE {return nil}
		defer win.CloseHandle(fh)
		m := win.CreateFileMappingW(fh, nil, win.PAGE_READONLY, 0, 0, nil)
		if m == nil {return nil}
		defer win.CloseHandle(m)
		return win.MapViewOfFile(m, win.FILE_MAP_READ, 0, 0, 0)
	}
	file_unmap_for_test :: proc(view: rawptr) {win.UnmapViewOfFile(view)}

	// Make `path` a reparse point that is no link: a tag of nobody's, as a cloud or a
	// storage driver puts on a file that is still the file itself.
	file_reparse_for_test :: proc(path: string) -> bool {
		h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, 0, nil, win.OPEN_EXISTING, win.FILE_FLAG_OPEN_REPARSE_POINT | win.FILE_FLAG_BACKUP_SEMANTICS, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		Data :: struct {
			tag:      u32,
			len, res: u16,
			guid:     [4]u32,
			data:     u32,
		}
		d := Data{tag = 0x0000_4E54, len = 4, guid = {0x4E657774, 0x70616454, 0x65737400, 1}, data = 7}
		n: win.DWORD
		FSCTL_SET_REPARSE_POINT :: 0x000900A4
		return bool(win.DeviceIoControl(h, FSCTL_SET_REPARSE_POINT, &d, size_of(d), nil, 0, &n, nil))
	}

	// Add `data` at the end, as a program that writes a log does.
	file_append_for_test :: proc(path: string, data: []u8) -> bool {
		st := file_stamp(path)
		return st.ok && file_patch_for_test(path, st.size, data)
	}

	// Write `data` at `off` into the file as it is, the way a program that keeps its
	// file open does: same file, same size.
	file_patch_for_test :: proc(path: string, off: i64, data: []u8) -> bool {
		h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		n: win.DWORD
		return bool(win.SetFilePointerEx(h, win.LARGE_INTEGER(off), nil, win.FILE_BEGIN)) && bool(win.WriteFile(h, raw_data(data), u32(len(data)), &n, nil)) && int(n) == len(data)
	}

	// Give `path` the last write time of `from`.
	file_time_copy_for_test :: proc(path, from: string) -> bool {
		d: win.WIN32_FILE_ATTRIBUTE_DATA
		if !win.GetFileAttributesExW(wide_path(from), win.GetFileExInfoStandard, &d) {return false}
		h := win.CreateFileW(wide_path(path), win.FILE_WRITE_ATTRIBUTES, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, 0, nil)
		if h == win.INVALID_HANDLE_VALUE {return false}
		defer win.CloseHandle(h)
		return bool(testkit_SetFileTime(h, nil, nil, &d.ftLastWriteTime))
	}

	// Drop `paths` on the window as Explorer does: one WM_DROPFILES with a handle that
	// DragQueryFileW reads.
	drop_files_for_test :: proc(w: ^Window, paths: []string) -> bool {
		Drop_Files :: struct {
			offset: win.DWORD, // of the list, from the start of this block
			x, y:   i32,
			nc:     win.BOOL,
			wide:   win.BOOL,
		}
		list := make([dynamic]u16, context.temp_allocator)
		for p in paths {
			wide := win.utf8_to_utf16(p, context.temp_allocator)
			append(&list, ..wide)
			append(&list, 0)
		}
		append(&list, 0)
		size := size_of(Drop_Files) + len(list) * 2
		h := win.GlobalAlloc(win.GMEM_MOVEABLE, uint(size))
		if h == nil {return false}
		b := ([^]u8)(win.GlobalLock(win.HGLOBAL(h)))
		(^Drop_Files)(b)^ = {offset = size_of(Drop_Files), wide = true}
		for c, i in list {([^]u16)(b[size_of(Drop_Files):])[i] = c}
		win.GlobalUnlock(win.HGLOBAL(h))
		was := g_drive.injecting
		g_drive.injecting = true
		win.SendMessageW(w.hwnd, win.WM_DROPFILES, win.WPARAM(uintptr(h)), 0) // the window frees it
		g_drive.injecting = was
		return true
	}

	// Hand `path` over as a second launch does. The window's answer.
	hand_over_for_test :: proc(w: ^Window, path: string) -> int {
		b := transmute([]u8)path
		cds := win.COPYDATASTRUCT{dwData = OPEN_REQUEST, cbData = win.DWORD(len(b)), lpData = raw_data(b)}
		return int(win.SendMessageW(w.hwnd, win.WM_COPYDATA, 0, win.LPARAM(uintptr(&cds))))
	}
}
