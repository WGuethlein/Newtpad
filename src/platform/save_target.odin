// Layer: platform -- which file does a save to this path write?
//
// THE ONE ANSWER, asked once at the start of a save (save_target). The check for
// another program's change, the write and the stamp after it all use the `real` it
// gives, so a link that is changed in the middle of a save cannot split them.
//
// Only the last part of a path is judged. A file in a linked folder (a junction)
// has an ordinary name in it, and is written through the path as given.
//
// A save on the UI thread pays for this with one attribute call and an open or two of
// the file it is about to write.
package platform

import "core:strings"
import win "core:sys/windows"

Save_Target :: struct {
	// The file to write: the path itself, or where the link at the path ends (then in
	// the \\?\ form that Windows gives). Temp-allocated, or the caller's own string.
	real:   string,
	link:   bool, // the path is a symbolic link
	exists: bool, // there is a file at `real`
	// A new file in its place would be wrong (the file has more than one name) or is
	// refused (it may be written and not deleted): the bytes go into the file itself.
	in_place: bool,
	// Not .None: the save cannot start, and `code` is Windows' reason.
	err:    Write_Error,
	code:   u32,
}

when NEWTPAD_TESTS {
	// Windows does not say where a link ends (some redirectors do not).
	save_target_nameless: bool
}

@(optimization_mode = "favor_size")
save_target :: proc(path: string) -> (t: Save_Target) {
	t.real = path
	wpath := wide_path(path)
	attrs := win.GetFileAttributesW(wpath)
	if attrs == win.INVALID_FILE_ATTRIBUTES {
		// Nothing there, or the write says why not. But a name that Windows refuses is
		// known now, and there is nothing to ask about a file that cannot exist. So is a
		// folder that is not there; on a server that does not answer, every further
		// question costs the same wait again (18 s, measured).
		e := u32(win.GetLastError())
		if e == u32(win.ERROR_INVALID_NAME) || e == ERROR_FILENAME_EXCED_RANGE || write_error_of(e, .None) == .No_Folder {t.err, t.code = write_begin_error(path, e), e}
		return
	}
	t.exists = true
	t.link = attrs & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 && is_name_of_another(wpath)

	// Windows follows a link: a chain, a relative target, another volume, a share. The
	// open asks for the right to delete, which a replacement needs. Without that right,
	// or while another program's open does not allow it, it asks for less.
	h := win.CreateFileW(wpath, win.FILE_READ_ATTRIBUTES | win.DELETE, SAVE_SHARE_ALL, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h == win.INVALID_HANDLE_VALUE {
		t.in_place = win.GetLastError() == win.ERROR_ACCESS_DENIED
		h = win.CreateFileW(wpath, win.FILE_READ_ATTRIBUTES, SAVE_SHARE_ALL, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	}
	if h == win.INVALID_HANDLE_VALUE {
		if !t.link { // the write says why not
			if is_read_only(attrs) {t.err, t.code = .Read_Only, u32(win.ERROR_ACCESS_DENIED)}
			return
		}
		e := win.GetLastError()
		if e != win.ERROR_FILE_NOT_FOUND {
			t.err, t.code = .Link, u32(e)
			return
		}
		// The file it names is not there, and a save makes it. Where that is, only the
		// making says: made through the link, asked for its name, and gone again when
		// the handle closes, also in a crash.
		t.exists, t.in_place = false, false
		h = win.CreateFileW(wpath, win.FILE_READ_ATTRIBUTES | win.DELETE, SAVE_SHARE_ALL, nil, win.CREATE_NEW, win.FILE_ATTRIBUTE_NORMAL | win.FILE_FLAG_DELETE_ON_CLOSE, nil)
		if h == win.INVALID_HANDLE_VALUE {
			t.code = u32(win.GetLastError())
			t.err = write_error_of(t.code, .Link)
			if t.err == .Denied {t.err = .Folder_Denied}
			return
		}
	}
	defer win.CloseHandle(h)
	si: win.FILE_STANDARD_INFO
	if t.exists && win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) {
		if si.Directory {
			t.err = .Is_Folder
			return
		}
		if si.NumberOfLinks > 1 {t.in_place = true}
	}
	if t.link {
		name, ok := handle_final_path(h)
		switch {
		case ok:
			t.real = name
		case t.exists:
			t.in_place = true // through the link: every open follows it
		case:
			t.err, t.code = .Link, u32(win.GetLastError())
			return
		}
	}
	// The mark of the file itself, never of the link.
	bi: win.FILE_BASIC_INFO
	if t.exists && win.GetFileInformationByHandleEx(h, .FileBasicInfo, &bi, size_of(bi)) && is_read_only(bi.FileAttributes) {
		t.err, t.code = .Read_Only, u32(win.ERROR_ACCESS_DENIED)
	}
	return
}

// A new file beside `real` was refused with `code`: can the bytes go into the file
// itself? Yes when the folder is what refuses, or when only the longer name of the
// new file is not possible. Not for a reason that holds for both, and not when a
// folder has the new file's name, which says nothing about the file.
@(optimization_mode = "favor_size")
save_beside_refused :: proc(real: string, code: u32) -> bool {
	switch code {
	case u32(win.ERROR_ACCESS_DENIED):
		_, taken := path_exists(strings.concatenate({real, ".newtpad~"}, context.temp_allocator))
		return !taken
	case u32(win.ERROR_INVALID_NAME), ERROR_FILENAME_EXCED_RANGE:
		return true
	}
	return false
}

// Why there could be no new file beside `real`, where no write into the file itself
// is possible either.
@(optimization_mode = "favor_size")
write_begin_error :: proc(real: string, code: u32) -> Write_Error {
	switch code {
	case u32(win.ERROR_ACCESS_DENIED):
		if !save_beside_refused(real, code) {return .Create_Temp}
		ex, _ := path_exists(real)
		return .Denied if ex else .Folder_Denied
	case u32(win.ERROR_INVALID_NAME):
		// Windows gives one error for both. A part of a path has at most 255 characters,
		// and the temp file's name is nine longer than the file's.
		name := real
		if i := strings.last_index_any(name, "\\/"); i >= 0 {name = name[i + 1:]}
		n := 0
		for r in name {n += 2 if r > 0xFFFF else 1}
		return .Name_Too_Long if n + len(".newtpad~") > 255 else .Bad_Name
	}
	return write_error_of(code, .Create_Temp)
}

// Why neither a replacement nor a rename put the new file at `dst`: `a` and `b` are
// their errors. "Access denied" can mean permissions, and it is also what a rename
// over an open file gives. An open with the right to delete tells them apart.
@(private)
commit_refused :: proc(dst: string, a, b: u32) -> (Write_Error, u32) {
	for e in ([2]u32{a, b}) {
		if w := write_error_of(e, .Replace); w != .Replace && w != .Denied {return w, e}
	}
	if a != 5 && b != 5 {return .Replace, b}
	h := win.CreateFileW(wide_path(dst), win.DELETE, SAVE_SHARE_ALL, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h != win.INVALID_HANDLE_VALUE {
		win.CloseHandle(h)
		return .Replace, b
	}
	e := u32(win.GetLastError())
	return write_error_of(e, .Replace), e
}

// Is something at `path`, as far as can be known? Only a clear "not found" is a no.
@(private)
file_there :: proc(path: string) -> bool {
	if win.GetFileAttributesW(wide_path(path)) != win.INVALID_FILE_ATTRIBUTES {return true}
	e := win.GetLastError()
	return e != win.ERROR_FILE_NOT_FOUND && e != win.ERROR_PATH_NOT_FOUND
}

@(private)
ERROR_FILENAME_EXCED_RANGE :: u32(206)

// The reason behind a Windows error of a write, or `other` when the error names none
// that a person can act on.
@(optimization_mode = "favor_size")
write_error_of :: proc(code: u32, other: Write_Error) -> Write_Error {
	switch code {
	case 5: // ERROR_ACCESS_DENIED
		return .Denied
	case 32, 33, 1224: // a sharing violation, a lock violation, a mapped section of the file
		return .In_Use
	case 39, 112, 1295: // ERROR_HANDLE_DISK_FULL, ERROR_DISK_FULL, ERROR_DISK_QUOTA_EXCEEDED
		return .Disk_Full
	case 19: // ERROR_WRITE_PROTECT
		return .Write_Protected
	case 206: // ERROR_FILENAME_EXCED_RANGE
		return .Name_Too_Long
	case 123, 161: // ERROR_INVALID_NAME, ERROR_BAD_PATHNAME
		return .Bad_Name
	// ERROR_PATH_NOT_FOUND, _INVALID_DRIVE, _NOT_READY, _BAD_NETPATH, _NETNAME_DELETED,
	// _BAD_NET_NAME, _SEM_TIMEOUT, _NETWORK_UNREACHABLE, _HOST_UNREACHABLE
	case 3, 15, 21, 53, 64, 67, 121, 1231, 1232:
		return .No_Folder
	}
	return other
}

@(private = "file")
SAVE_SHARE_ALL :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE

// Windows uses the read-only mark of a folder for something else.
@(private = "file")
is_read_only :: proc(attrs: win.DWORD) -> bool {
	return attrs & win.FILE_ATTRIBUTE_READONLY != 0 && attrs & win.FILE_ATTRIBUTE_DIRECTORY == 0
}

// Take the read-only mark off the file that a save to `path` writes. Only when the
// person asked for it.
file_read_only_remove :: proc(path: string) -> (ok: bool, code: u32) {
	t := save_target(path)
	if t.err != .Read_Only {return t.err == .None, t.code}
	w := wide_path(t.real)
	attrs := win.GetFileAttributesW(w)
	if attrs != win.INVALID_FILE_ATTRIBUTES && win.SetFileAttributesW(w, attrs &~ win.FILE_ATTRIBUTE_READONLY) {return true, 0}
	return false, u32(win.GetLastError())
}

// Is the thing at `wpath` only a name for another file? A symbolic link is. A cloud
// placeholder or a deduplicated file is a reparse point too, and is the file itself.
// Windows marks the first kind with one bit of the tag (IsReparseTagNameSurrogate).
@(private = "file")
is_name_of_another :: proc(wpath: win.wstring) -> bool {
	h := win.CreateFileW(wpath, win.FILE_READ_ATTRIBUTES, SAVE_SHARE_ALL, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS | win.FILE_FLAG_OPEN_REPARSE_POINT, nil)
	if h == win.INVALID_HANDLE_VALUE {return false}
	defer win.CloseHandle(h)
	ti: win.FILE_ATTRIBUTE_TAG_INFO
	if !win.GetFileInformationByHandleEx(h, .FileAttributeTagInfo, &ti, size_of(ti)) {return false}
	return ti.ReparseTag & 0x2000_0000 != 0
}

// Where the file or folder at `path` really is, whatever it is spelled like: every link, short
// name and mapped drive followed, and without the `\\?\`. One open. False: it cannot be asked.
file_final_path :: proc(path: string) -> (real: string, ok: bool) {
	h := win.CreateFileW(wide_path(path), win.FILE_READ_ATTRIBUTES, SAVE_SHARE_ALL, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if h == win.INVALID_HANDLE_VALUE {return}
	defer win.CloseHandle(h)
	s := handle_final_path(h) or_return
	return path_identity(s), true
}

// Where the open file is, every link on the way followed: `\\?\C:\...`, or
// `\\?\UNC\server\share\...` on a share. A volume with no drive letter and no folder
// has only its volume name, which every file call takes as well. Temp-allocated.
@(private)
@(optimization_mode = "favor_size")
handle_final_path :: proc(h: win.HANDLE) -> (string, bool) {
	when NEWTPAD_TESTS {
		if save_target_nameless {
			win.SetLastError(1) // ERROR_INVALID_FUNCTION
			return "", false
		}
	}
	VOLUME_NAME_GUID :: 0x1
	for form in ([2]win.DWORD{0, VOLUME_NAME_GUID}) {
		n := win.GetFinalPathNameByHandleW(h, nil, 0, form)
		if n == 0 {continue}
		buf := make([]u16, n + 1, context.temp_allocator)
		got := win.GetFinalPathNameByHandleW(h, win.LPCWSTR(raw_data(buf)), n + 1, form)
		if got == 0 || got > n {continue}
		s, err := win.wstring_to_utf8(win.wstring(raw_data(buf)), int(got), context.temp_allocator)
		if err == nil {return s, true}
	}
	return "", false
}

// How many bytes are in the new file, asked of the file.
atomic_write_size :: proc(aw: ^Atomic_Write) -> i64 {
	size: win.LARGE_INTEGER
	return i64(size) if win.GetFileSizeEx(aw.h, &size) else -1
}

// Is the file that a save writes on a local fixed drive (asked live, as an open asks
// it)? By where a link ends, not by where the link is.
@(optimization_mode = "favor_size")
save_target_near :: proc(t: Save_Target) -> bool {
	p := t.real
	if strings.has_prefix(p, `\\?\`) {p = p[4:]}
	return drive_is_fixed_live(p) // a share or a volume with no letter is not
}
