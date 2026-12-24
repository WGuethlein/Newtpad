// Layer: platform — read-only file access honoring the locked buffer decision:
// copy small files into private memory, and read large ones in blocks on demand
// through a File_Source (file_source.odin) that holds no handle while idle. No
// file is ever memory-mapped: a mapping made
// truncation and CREATE_ALWAYS rewrites by other programs fail with 1224 for as
// long as the tab was open. Every open here is share-read|write|delete.
package platform

import fmt "src:say"
import "core:strings"
import "core:time"
import win "core:sys/windows"
import base "src:base"

// Not in core:sys/windows; hand-declared.
foreign import kernel32_fs "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32_fs {
	GetDriveTypeW :: proc(lpRootPathName: win.wstring) -> u32 ---
	GetSystemWindowsDirectoryW :: proc(lpBuffer: [^]u16, uSize: u32) -> u32 ---
	CancelSynchronousIo :: proc(hThread: win.HANDLE) -> win.BOOL ---
	ReplaceFileW :: proc(lpReplacedFileName, lpReplacementFileName, lpBackupFileName: win.wstring, dwReplaceFlags: win.DWORD, lpExclude, lpReserved: rawptr) -> win.BOOL ---
}
DRIVE_UNKNOWN :: 0
DRIVE_NO_ROOT_DIR :: 1
DRIVE_REMOVABLE :: 2
DRIVE_FIXED :: 3
DRIVE_REMOTE :: 4
DRIVE_CDROM :: 5
DRIVE_RAMDISK :: 6
REPLACEFILE_WRITE_THROUGH :: win.DWORD(0x1)
REPLACEFILE_IGNORE_MERGE_ERRORS :: win.DWORD(0x2)

// Copy below, a File_Source at or above (on a local fixed NTFS/ReFS volume; a
// private copy everywhere else -- file_source_open decides).
FILE_SOURCE_THRESHOLD :: 16 * 1024 * 1024

// Mirrors program/test_modes.odin's NEWTPAD_TESTS -- same name, same default,
// so one -define:NEWTPAD_TESTS=... on the odin build command line gates both
// packages' test-only scaffolding together. Needed on this side for
// the shell calls' record and message_error's headless-silence flag: the
// platform half of the program/links.odin link_follow seam test (see
// link_stat_count in links.odin for the sibling that lives on that side).
NEWTPAD_TESTS :: #config(NEWTPAD_TESTS, ODIN_DEBUG)

// Mirrors program/diag.odin's NEWTPAD_DEBUG: debug BEHAVIOR, which the release
// build turns off while it keeps `-debug` for the PDB.
NEWTPAD_DEBUG :: #config(NEWTPAD_DEBUG, ODIN_DEBUG)

when NEWTPAD_TESTS {
	// Every path is on a drive that is not a local fixed one (a share, a USB stick).
	drive_not_fixed_test: bool
}

// Live, uncached GetDriveTypeW for one letter. Microsoft does not document that
// this call never touches the volume -- only that it reads the type Windows
// already recorded for the mount -- so treat it as fast-in-practice, not as a
// guaranteed-local call; nothing here depends on it being instant, only on it
// being current.
@(private)
get_drive_type :: proc(letter: u8) -> u32 {
	up := letter
	if up >= 'a' && up <= 'z' {up -= 32}
	if up < 'A' || up > 'Z' {return 0}
	// No wide_path here: the argument is the three-character volume root, which
	// can never approach MAX_PATH, and GetDriveTypeW wants a plain root anyway.
	root := [4]u16{u16(up), u16(':'), u16('\\'), 0} // "C:\"
	return GetDriveTypeW(win.wstring(raw_data(root[:])))
}

// Volume type per drive letter: drive_cached (trust.odin), an answer kept for
// DRIVE_CACHE_TTL. It used to be kept for the process lifetime, so a letter that
// was a local fixed volume when first asked and was later `net use`d stayed
// "local" here until restart. It feeds path_is_local's
// link-safety judgment and path_auto_read. It is NOT used by the
// file-source-vs-copy choice in file_source_open, which calls get_drive_type live
// (drive_is_fixed_live): main-thread block reads on SMB must never follow even a
// 10 s old answer.
@(private = "file")
drive_type_cached :: proc(letter: u8) -> u32 {
	buf: [SERVER_BUF]u8
	t, _ := drive_cached(letter, buf[:])
	return t
}

// A file source only on a local fixed drive, using a LIVE volume-type call (see
// the comment on drive_type_cache -- this must never read the cache). Drive-letter
// paths are checked by volume type; UNC / relative paths are treated as
// non-fixed (a private copy).
@(optimization_mode = "favor_size")
drive_is_fixed_live :: proc(path: string) -> bool {
	when NEWTPAD_TESTS {if drive_not_fixed_test {return false}}
	if len(path) >= 3 && path[1] == ':' {
		return get_drive_type(path[0]) == DRIVE_FIXED
	}
	return false
}

// May this path be stat'd from the UI thread?
//
// GetFileAttributesW has no timeout. A stat of a path on an unreachable UNC host
// does not return until the SMB redirector gives up -- measured at over 100
// seconds for a single call on this machine -- and the thread that asked is stuck
// for the duration. watch.odin's header states the rule this enforces: "The main
// thread must never block on the filesystem." Anything on the frame path that
// wants to stat must ask here first and treat `false` as "the answer is no",
// because the alternative is a content-triggered freeze: a UNC path in a pasted
// stack trace or a downloaded build log is attacker-controllable text.
//
// A UNC path is refused without asking Windows anything at all -- there is no
// local answer for `\\host\share`, and obtaining one is precisely the call being
// avoided. A relative path is refused too: it has no volume to judge, and
// callers here deal in resolved absolute paths.
//
// A lettered volume is judged by KIND, not narrowed to DRIVE_FIXED: only
// DRIVE_REMOTE carries the redirector timeout that this guard exists to avoid.
// DRIVE_REMOVABLE (USB sticks, SD cards) and DRIVE_RAMDISK are local and fast,
// so refusing them along with network shares would silently break links in any
// document opened from removable media for no safety benefit. DRIVE_CDROM is
// refused too -- optical media can stall on spin-up or a missing disc, and nothing
// depends on that case working. DRIVE_NO_ROOT_DIR (unmapped letter) and
// DRIVE_UNKNOWN are refused because there is no volume to be confident about.
//
// This judges the PATH's shape and the drive letter it names, nothing more. A
// directory symlink or junction that lives on a fixed drive but points at a UNC
// target still traverses and still blocks, because Windows resolves the reparse
// point during the stat itself -- this predicate never sees the redirection. Not
// resolved here deliberately: it requires a pre-existing reparse point, which is
// low-probability, and resolving one would itself need a filesystem call of the
// exact shape this guard exists to avoid.
path_is_local :: proc(path: string) -> bool {
	p := path
	// `\\?\C:\...` and `\\?\UNC\host\...` are a local drive and a UNC wearing the
	// extended-length prefix. Judge what is underneath, not the prefix.
	if len(p) >= 4 && p[0] == '\\' && p[1] == '\\' && (p[2] == '?' || p[2] == '.') && p[3] == '\\' {
		p = p[4:]
		if len(p) >= 4 && strings.equal_fold(p[:4], "UNC\\") {return false}
	}
	if len(p) >= 2 && (p[0] == '\\' || p[0] == '/') && (p[1] == '\\' || p[1] == '/') {return false}
	if len(p) < 3 || p[1] != ':' {return false} // no volume to judge
	return drive_type_is_local(drive_type_cached(p[0]))
}

// May a path taken from a document's TEXT be touched (stat'd, opened, read)
// without the user asking for it? path_auto_read (trust.odin) is the one producer
// of that answer, and this is its yes/no: every automatic reader -- the preview's
// image worker (md_img_request), link decoration and the wikilink/embed existence
// check (link_stat), the HTML reader's notices -- asks here or there. A Ctrl+click
// is a user action and goes through link_follow's question instead.
//
// Refused, whatever the safe list says:
//
//   - The device namespace, whole: `\\.\anything` (pipes, volumes, serial ports)
//     and `\\?\` followed by anything but `X:\` or `UNC\` (`GLOBALROOT`,
//     `Volume{...}`). Opening `\\.\pipe\x` connects to that pipe's server.
//   - A DOS device name in any component (`C:\x\COM1`, `C:\x\con.png` on older
//     Windows): Win32 maps it to the device whatever folder it is in.
//   - Relative and drive-relative paths, an unmapped or unknown letter, optical.
//
// A UNC path in any spelling (`\\host\s`, `//host/s`, `\\?\UNC\host\s`) or a
// mapped network drive is allowed ONLY when its server is (trust.odin: Local
// intranet or Trusted sites, or the safe list). Opening one starts an SMB session
// with `host`, and Windows answers that host's challenge with the user's NTLM
// credentials; a document is attacker-controllable text. Such a path is read only
// on the network image worker, never stat'd on the UI thread (path_auto_read says
// which: .Network).
//
// What is left is `X:\...` (or `\\?\X:\...`) on a letter path_is_local accepts:
// fixed, removable or RAM disk.
//
// Never touches the path.
path_auto_readable :: proc(path: string) -> bool {
	r := path_auto_read(path)
	return r == .Local || r == .Network
}

// Does any component of `rest` name a DOS device (CON, PRN, AUX, NUL, COM0-9,
// LPT0-9, CONIN$, CONOUT$)? Judged on the part before the first `.` or `:`
// with trailing spaces dropped, case folded -- the widest of the rules Windows
// has used, so `con.png` is refused even where Windows 11 would call it a file.
@(private)
@(optimization_mode = "favor_size")
path_has_dos_device :: proc(rest: string) -> bool {
	s := rest
	for len(s) > 0 {
		j := 0
		for j < len(s) && s[j] != '\\' && s[j] != '/' {j += 1}
		c := s[:j]
		s = s[j + 1:] if j < len(s) else ""
		if k := strings.index_any(c, ".:"); k >= 0 {c = c[:k]}
		c = strings.trim_right(c, " ")
		switch {
		case strings.equal_fold(c, "CON"), strings.equal_fold(c, "PRN"), strings.equal_fold(c, "AUX"), strings.equal_fold(c, "NUL"):
			return true
		case strings.equal_fold(c, "CONIN$"), strings.equal_fold(c, "CONOUT$"):
			return true
		case len(c) >= 4 && (strings.equal_fold(c[:3], "COM") || strings.equal_fold(c[:3], "LPT")):
			// COM1, and the superscript-digit spellings Windows also reserves (COM¹).
			d := c[3:]
			if len(d) == 1 && d[0] >= '0' && d[0] <= '9' {return true}
			if d == "¹" || d == "²" || d == "³" {return true}
		}
	}
	return false
}

// Pure classification of a GetDriveTypeW answer, no syscall: is this KIND of
// drive safe to treat as local? Split out from path_is_local above so the
// DRIVE_* -> local/non-local mapping can be asserted directly, one constant at
// a time, without needing a machine that actually has a removable drive, a RAM
// disk and a mapped network drive all attached — see linktest.
drive_type_is_local :: proc(kind: u32) -> bool {
	switch kind {
	case DRIVE_REMOTE, DRIVE_NO_ROOT_DIR, DRIVE_UNKNOWN, DRIVE_CDROM:
		return false
	case:
		return true
	}
}

File_View :: struct {
	bytes:  []u8, // the file's bytes, a private copy; empty for a 0-byte file
	// The file as it was BEFORE any byte of it was read: taken
	// through the same handle the read used, so it describes `bytes` and not
	// whatever the file became a moment later. doc_open adopts it as the
	// change-detection baseline; a stamp taken after the read could already
	// include an append the buffer does not have, and the watcher would then
	// never report it.
	stamp:  File_Stamp,
}

when NEWTPAD_TESTS {
	// Runs between the "before" stamp and the read in file_open_readonly, so a
	// test can make the 06-03 race happen every time instead of 2 opens in 300.
	// nil outside the one test that sets it.
	file_read_hook: proc()
}

// How often a small-file read is retried when the file changes underneath it, or
// when another program has a part of it locked, and how long that part gets.
@(private = "file")
SNAPSHOT_TRIES :: 3
@(private = "file")
SNAPSHOT_LOCK_MS :: 20

// The whole file as a private copy, with the stamp that describes exactly those
// bytes (06-03). Every file the document layer does not read through a
// File_Source comes here: anything under FILE_SOURCE_THRESHOLD, and a large file
// on a volume a file source refuses (network, removable, FAT, no file IDs) or in
// an encoding that must be transcoded anyway. Nothing is ever mapped.
//
// `why`: the reason of a failure. A file that cannot be read whole is a failure.
file_open_readonly :: proc(path: string, why: ^Open_Why = nil) -> (fv: File_View, ok: bool) {
	// One share-everything handle for the stamp AND the read (audit: the
	// copy path used core:os's open, whose share mode has no FILE_SHARE_DELETE,
	// so a logger's rename or delete failed for the length of every read).
	// wide_path makes the \\?\ decision here, so no registry opt-in is needed.
	// ok implies s0.ok, and on !ok there is no handle to close (file_reader_open
	// closes one whose stamp failed).
	r, s0, rok := file_reader_open(path)
	if !rok {
		open_why(why, path, u32(win.GetLastError()))
		return
	}
	defer file_reader_close(&r)
	if s0.size == 0 {
		fv.stamp = s0
		return fv, true // empty file: bytes = nil
	}
	data, st, sok := reader_snapshot(&r, context.allocator)
	if !sok {
		open_why(why, path, r.err, true)
		return
	}
	fv.bytes = data
	fv.stamp = st
	return fv, true
}

// An opaque identity for "the file as we last saw it". The program layer never
// sees a FILETIME or a file ID's layout (platform types don't leak upward); it
// compares with file_stamp_same, NOT ==, because a stamp restored from an older
// session has no ID (see file_stamp_same).
File_Stamp :: struct {
	mtime: u64,
	size:  i64,
	// Which file this is, not just what it looks like: the volume serial and the
	// 128-bit FILE_ID_INFO id (128-bit so ReFS works). Both zero = unknown -- the
	// watcher's cheap stat (file_stamp), a dirty tab restored from a session whose
	// file changed while Newtpad was closed (the session store never records an
	// ID), or a file system that gives none. An atomic-rename save by another
	// editor, `git checkout`, and a rotate-by-rename all put a NEW file at the
	// same path, which size and mtime alone can mistake for the old one grown.
	vol:   u64,
	id:    [16]u8,
	ok:    bool, // false when the file could not be stat'd (missing, unreachable)
}

// Does this stamp say which file it is?
file_stamp_has_id :: proc(s: File_Stamp) -> bool {
	return s.vol != 0 || s.id != {}
}

// Are these the same FILE (not the same contents)? Unknown on either side is
// "cannot tell", which answers yes: the caller then has only size and mtime to
// go on, which is all it ever had before IDs existed.
file_stamp_same_file :: proc(a, b: File_Stamp) -> bool {
	if !file_stamp_has_id(a) || !file_stamp_has_id(b) {return true}
	return a.vol == b.vol && a.id == b.id
}

// The comparison the watcher makes: has the file changed since `b` was taken?
// IDs count only when BOTH sides carry one. The watcher's own poll carries none
// (file_stamp), and a document's baseline usually does (the open's handle), so
// a plain == would call every watched file changed on every poll -- the exact
// bug session.odin's format-2 comment describes, back again.
@(optimization_mode = "favor_size")
file_stamp_same :: #force_no_inline proc(a, b: File_Stamp) -> bool {
	return a.ok == b.ok && a.mtime == b.mtime && a.size == b.size && file_stamp_same_file(a, b)
}

when NEWTPAD_TESTS {
	// Fault injection: makes handle_stamp fail, so a test can drive every early
	// return that follows a failed stamp and prove the handle was closed on it
	// (a leaked GENERIC_READ handle blocks another program's rename-over of the
	// file for the rest of the process). false outside the one test that sets it.
	handle_stamp_fail: bool
}

// Everything a stamp needs, through an open handle. One FileBasicInfo, one
// FileStandardInfo, one FileIdInfo (falling back to the 64-bit index on a file
// system without FileIdInfo). Package-private: file_source.odin stamps its own
// handles with it.
@(private)
@(optimization_mode = "favor_size")
handle_stamp :: proc(h: win.HANDLE) -> File_Stamp {
	when NEWTPAD_TESTS {if handle_stamp_fail {return {}}}
	bi: win.FILE_BASIC_INFO
	si: win.FILE_STANDARD_INFO
	if !win.GetFileInformationByHandleEx(h, .FileBasicInfo, &bi, size_of(bi)) {return {}}
	if !win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) {return {}}
	s := File_Stamp {
		mtime = u64(bi.LastWriteTime),
		size  = i64(si.EndOfFile),
		ok    = true,
	}
	ii: win.FILE_ID_INFO
	if win.GetFileInformationByHandleEx(h, .FileIdInfo, &ii, size_of(ii)) {
		s.vol = u64(ii.VolumeSerialNumber)
		s.id = transmute([16]u8)ii.FileId.Identifier
	} else {
		bh: win.BY_HANDLE_FILE_INFORMATION
		if win.GetFileInformationByHandle(h, &bh) {
			s.vol = u64(bh.dwVolumeSerialNumber)
			lo, hi := bh.nFileIndexLow, bh.nFileIndexHigh
			for i in 0 ..< 4 {
				s.id[i] = u8(lo >> (8 * uint(i)))
				s.id[4 + i] = u8(hi >> (8 * uint(i)))
			}
		}
	}
	return s
}

// The CHEAP stat: size and mtime by GetFileAttributesExW, no handle of ours, no
// file ID. This is what the watcher polls with, once a second per open file,
// forever -- so it is the call whose lock window matters.
//
// MEASURED (the project notes, `stamplockprobe`): a second process renaming a file
// over the polled path (MoveFileExW REPLACE_EXISTING) in a loop fails with error
// 5 whenever the rename lands while someone has the file open. A tight loop of
// GetFileAttributesExW (whose own internal open is all the window there is)
// failed it about 136 times in 3000; a tight loop of an ID stamp through a
// FILE_READ_ATTRIBUTES handle failed it about 3x as often. "Never lock the
// user's file" means the poll must not be the wider one, so the poll stays here
// and the ID is taken through a handle only where it is needed (file_stamp_id):
// once at open/reload (File_View.stamp), inside doc_absorb_append on the handle
// it reads with anyway, once after a save, once per restored dirty tab, and in
// the watcher only AFTER this cheap stat has already reported a change.
//
// THE ONE EXCEPTION: a reparse point. GetFileAttributesExW does not follow a
// symlink -- it reports the LINK, size 0 and the link's own mtime, which never
// change when the target is appended to, so a symlinked log was never seen to
// change (audit, the detection half; saving through a link is a separate,
// still-open defect). Following it takes an open, so a path whose attributes
// say REPARSE_POINT is stamped through the handle on every poll. The wider
// window then applies to that file only, and to its target. (OneDrive
// placeholders and dedup files are reparse points too; a FILE_READ_ATTRIBUTES
// open does not hydrate them.)
//
// Cheap only when the path is reachable: on a dropped network share the call
// blocks for the SMB redirector timeout -- tens of seconds -- so the watcher
// worker calls it with its mutex released (watch.odin) rather than holding the
// main thread out of the lock.
//
// Some call sites run it on the UI THREAD anyway. That is a real risk, not a
// contract violation this comment can wish away, and each one accepts it for the
// same reason: it stands next to a blocking file operation on the same path, so
// it adds a timeout only where one was already going to be paid.
//   commands.odin reopen_with_encoding -- only on the branch that is about to
//                                open the file; the recorded stamp refuses first
//                                when it can, costing nothing
//   commands.odin save_request -- the changed-on-disk stage (file_stamp_why),
//                                immediately before the write to the same path
//                                (and its read of the file, when the stamp moved)
//   question.odin Save_Damaged's "Save over it" -- the same, one step earlier
//   commands.odin save_same_file -- file_identity_why on a Save As target, just
//                                before the write that opens it anyway; a second
//                                open of the tab's own file only when the target
//                                exists on that file's volume
// and file_stamp_id's two (below). doc_open and doc_reload_forced used to be on
// this list; they adopt the stamp the read itself took now (File_View.stamp),
// which is also the 06-03 fix. A NEW UI-thread caller is not covered by that
// argument, and there is no bounded or off-thread stat helper in the tree to
// reach for instead.
@(optimization_mode = "favor_size")
file_stamp :: #force_no_inline proc(path: string) -> File_Stamp {
	d: win.WIN32_FILE_ATTRIBUTE_DATA
	if !win.GetFileAttributesExW(wide_path(path), win.GetFileExInfoStandard, &d) {
		return File_Stamp{}
	}
	if d.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		return file_stamp_id(path)
	}
	return File_Stamp {
		mtime = (u64(d.ftLastWriteTime.dwHighDateTime) << 32) | u64(d.ftLastWriteTime.dwLowDateTime),
		size = (i64(d.nFileSizeHigh) << 32) | i64(d.nFileSizeLow),
		ok = true,
	}
}

// Why a stat failed, for the one caller that must tell "gone" from "cannot
// tell": save_request's changed-on-disk stage. Only a file that is
// NOT FOUND may be written back without a question; access denied, a pending
// delete or a dropped share is a file that may still hold another program's
// bytes.
Stamp_Fail :: enum u8 {
	None,
	Not_Found, // ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND
	Other, // anything else: the file may exist
}

when NEWTPAD_TESTS {
	// Forces file_stamp_why to fail with `stamp_fail_class` for this one path
	// (case-insensitive), so savechangedtest can reach the "exists but cannot be
	// stat'd" class without ACL fixtures. file_stamp itself is untouched. "" =
	// off.
	stamp_fail_path:  string
	stamp_fail_class: Stamp_Fail
}

// file_stamp, plus the class of its failure. The same cheap stat (a reparse
// point through file_stamp_id); a reparse point whose open fails is classed by
// the error of that open.
@(optimization_mode = "favor_size")
file_stamp_why :: proc(path: string) -> (File_Stamp, Stamp_Fail) {
	when NEWTPAD_TESTS {
		if stamp_fail_path != "" && strings.equal_fold(stamp_fail_path, path) {return {}, stamp_fail_class}
	}
	class :: proc(e: win.DWORD) -> Stamp_Fail {
		return .Not_Found if e == win.ERROR_FILE_NOT_FOUND || e == win.ERROR_PATH_NOT_FOUND else .Other
	}
	d: win.WIN32_FILE_ATTRIBUTE_DATA
	if !win.GetFileAttributesExW(wide_path(path), win.GetFileExInfoStandard, &d) {
		return {}, class(win.GetLastError())
	}
	if d.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
		s := file_stamp_id(path)
		// The last error may belong to the close or the info call rather than the
		// open: anything but a clear not-found is Other, which asks.
		if !s.ok {return s, class(win.GetLastError())}
		return s, .None
	}
	return File_Stamp {
		mtime = (u64(d.ftLastWriteTime.dwHighDateTime) << 32) | u64(d.ftLastWriteTime.dwLowDateTime),
		size = (i64(d.nFileSizeHigh) << 32) | i64(d.nFileSizeLow),
		ok = true,
	}, .None
}

// The stat WITH the file's identity, through a FILE_READ_ATTRIBUTES handle
// opened share-everything and closed before returning. It follows symlinks (no
// FILE_FLAG_OPEN_REPARSE_POINT) and makes no data access, so no AV scan; but it
// IS an open, and an open is what fails another program's rename-over while it
// lasts -- see file_stamp for the measurement, and for why this is never the
// poll. FILE_FLAG_BACKUP_SEMANTICS so a directory can be stamped too.
//
// UI-thread callers, each beside a blocking operation on the same path (the
// argument file_stamp's list makes): doc.odin doc_save_err, immediately after
// writing it; session.odin session_restore, once per restored dirty tab, beside
// the read of its backup. Its twin file_identity_why (below) has its own.
when NEWTPAD_TESTS {
	// How many times file_stamp_id has opened a handle: diskstamptest asserts the
	// watcher's poll of an unchanged file adds none. Not atomic -- the tests that
	// read it run no watcher thread.
	stamp_id_opens: int
}

@(optimization_mode = "favor_size")
file_stamp_id :: #force_no_inline proc(path: string) -> File_Stamp {
	when NEWTPAD_TESTS {stamp_id_opens += 1}
	h := win.CreateFileW(
		wide_path(path),
		win.FILE_READ_ATTRIBUTES,
		win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
		nil,
		win.OPEN_EXISTING,
		win.FILE_FLAG_BACKUP_SEMANTICS,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {return File_Stamp{}}
	defer win.CloseHandle(h)
	return handle_stamp(h)
}

when NEWTPAD_TESTS {
	// Forces file_identity_why to fail with `identity_fail_class` for this one
	// path (case-insensitive), so samefiletest can reach "exists, identity
	// unreadable" (data safety spec, cases 11-12). "" = off.
	identity_fail_path:  string
	identity_fail_class: Stamp_Fail
}

// file_stamp_id, plus why it failed. For save_same_file: a target that is NOT
// FOUND is another file (nothing there to overwrite); any other failure is
// "cannot tell", which the caller treats as the same file. Counts in
// stamp_id_opens like file_stamp_id.
//
// A UI-thread caller (file_stamp's argument): commands.odin save_same_file, on
// the Save As target just before the write to it opens it anyway, and on the
// tab's own file only when the target exists on the volume the tab's file was
// last seen on (spec, "The cost").
@(optimization_mode = "favor_size")
file_identity_why :: proc(path: string) -> (File_Stamp, Stamp_Fail) {
	when NEWTPAD_TESTS {
		stamp_id_opens += 1
		if identity_fail_path != "" && strings.equal_fold(identity_fail_path, path) {return {}, identity_fail_class}
	}
	h := win.CreateFileW(
		wide_path(path),
		win.FILE_READ_ATTRIBUTES,
		win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
		nil,
		win.OPEN_EXISTING,
		win.FILE_FLAG_BACKUP_SEMANTICS,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {
		e := win.GetLastError()
		return {}, .Not_Found if e == win.ERROR_FILE_NOT_FOUND || e == win.ERROR_PATH_NOT_FOUND else .Other
	}
	defer win.CloseHandle(h)
	s := handle_stamp(h)
	if !s.ok {return s, .Other}
	return s, .None
}

when NEWTPAD_TESTS {
	// samefiletest's fixtures. The program layer does not call Win32.
	file_hard_link_for_test :: proc(link, existing: string) -> bool {
		return bool(win.CreateHardLinkW(wide_path(link), wide_path(existing), nil))
	}
	// The 8.3 short form of an existing path, as GetShortPathNameW gives it. Equal
	// to the input when the volume makes no short names.
	short_path_for_test :: proc(path: string) -> (string, bool) {
		wp := win.utf8_to_wstring(path, context.temp_allocator)
		buf: [1024]u16
		n := win.GetShortPathNameW(wp, win.wstring(&buf[0]), u32(len(buf)))
		if n == 0 || int(n) >= len(buf) {return "", false}
		s, err := win.utf16_to_utf8(buf[:n], context.temp_allocator)
		return s, err == nil
	}
}

// A file opened for reading, share-everything, for as long as one operation
// needs it and no longer. The stamp, every read and the stamp after all go
// through the same handle, so they describe the same file object even if
// another program renames a different file over the path meanwhile.
File_Reader :: struct {
	h:   win.HANDLE,
	// Why the last read came back short: a Windows error, or 0 when the file ended.
	err: u32,
}

when NEWTPAD_TESTS {
	// A read that reaches this offset fails with this error (0 = off): a disk or a
	// network that gives up in the middle of a file.
	file_reader_fail_at:   i64
	file_reader_fail_code: u32
}

@(optimization_mode = "favor_size")
file_reader_open :: proc(path: string) -> (r: File_Reader, s0: File_Stamp, ok: bool) {
	h := win.CreateFileW(
		wide_path(path),
		win.GENERIC_READ,
		win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
		nil,
		win.OPEN_EXISTING,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {return}
	// A handle whose stamp failed is closed HERE, not handed back with ok=false
	// for every caller to remember: file_open_readonly once returned on
	// `!s0.ok` without closing, and a leaked GENERIC_READ handle fails every
	// rename-over of that file (error 5) for as long as the process lives.
	s0 = handle_stamp(h)
	if !s0.ok {
		win.CloseHandle(h)
		return {}, {}, false
	}
	r.h = h
	return r, s0, true
}

file_reader_stamp :: proc(r: ^File_Reader) -> File_Stamp {
	if r.h == nil {return {}}
	return handle_stamp(r.h)
}

// Read up to len(dst) bytes at `off`. Returns how many arrived; fewer than asked
// means the file ended there, or the read failed (then r.err says why).
@(optimization_mode = "favor_size")
file_reader_read :: proc(r: ^File_Reader, off: i64, dst: []u8) -> int {
	r.err = 0
	if r.h == nil || len(dst) == 0 {return 0}
	when NEWTPAD_TESTS {
		if file_reader_fail_code != 0 && off + i64(len(dst)) > file_reader_fail_at {
			r.err = file_reader_fail_code
			return 0
		}
	}
	// SetFilePointerEx, not SetFilePointer: see file_read_range on 4 GB - 1.
	if !win.SetFilePointerEx(r.h, win.LARGE_INTEGER(off), nil, win.FILE_BEGIN) {
		r.err = u32(win.GetLastError())
		return 0
	}
	total := 0
	for total < len(dst) {
		want := min(len(dst) - total, 1 << 30)
		got: win.DWORD
		if !win.ReadFile(r.h, raw_data(dst[total:]), win.DWORD(want), &got, nil) {
			if e := win.GetLastError(); e != win.ERROR_HANDLE_EOF {r.err = u32(e)}
			break
		}
		if got == 0 {break}
		total += int(got)
	}
	return total
}

file_reader_close :: proc(r: ^File_Reader) {
	if r.h != nil {win.CloseHandle(r.h)}
	r^ = {}
}

// The whole file, with the stamp that describes exactly these bytes (06-03).
//
// S0 is taken BEFORE the read and the read is exactly S0.size bytes, so anything
// a writer appends while we read is past the end of what we return -- and S0's
// size says so, which makes the next poll see a larger file and absorb it. The
// old order (read, then stat) handed back a stamp that already counted the
// appended bytes; the buffer did not have them, the watcher saw no difference,
// and the lines never appeared (measured: 2 opens in 300 under a 1 ms appender).
//
// A file that shrank, or was swapped for another, while we read is retried;
// after SNAPSHOT_TRIES the bytes that did arrive are kept with `size` set to
// their count, so the stamp cannot equal the file's and the next poll must look
// again rather than trust them. That is for a file that ENDED early. A read that
// FAILED says nothing about the rest of the file: a locked part gets a moment to
// come free, and then the whole read is refused, with the reason in r.err.
file_read_snapshot :: proc(path: string, allocator := context.allocator) -> (bytes: []u8, stamp: File_Stamp, ok: bool) {
	r, _, rok := file_reader_open(path)
	if !rok {return}
	defer file_reader_close(&r)
	return reader_snapshot(&r, allocator)
}

@(private = "file")
reader_snapshot :: proc(r: ^File_Reader, allocator := context.allocator) -> (bytes: []u8, stamp: File_Stamp, ok: bool) {
	for attempt in 0 ..< SNAPSHOT_TRIES {
		s0 := file_reader_stamp(r)
		if !s0.ok {return}
		when NEWTPAD_TESTS {if file_read_hook != nil {file_read_hook()}}
		buf, merr := make([]u8, int(s0.size), allocator)
		if merr != nil {
			r.err = ERROR_NOT_ENOUGH_MEMORY
			return
		}
		n := file_reader_read(r, 0, buf)
		if r.err != 0 {
			delete(buf, allocator)
			if r.err != u32(win.ERROR_LOCK_VIOLATION) || attempt == SNAPSHOT_TRIES - 1 {return}
			win.Sleep(SNAPSHOT_LOCK_MS)
			continue
		}
		s1 := file_reader_stamp(r)
		if n == len(buf) && s1.ok && s1.size >= s0.size && file_stamp_same_file(s0, s1) {
			return buf, s0, true
		}
		if attempt == SNAPSHOT_TRIES - 1 {
			s0.size = i64(n)
			return buf[:n], s0, true
		}
		delete(buf, allocator)
	}
	return
}

// Read [offset, offset+count) with no handle retained. Used to pick up bytes
// appended to a file we already have open — cheaper and safer than remapping,
// and it holds no lock.
file_read_range :: proc(path: string, offset: i64, count: int, allocator := context.allocator) -> ([]u8, bool) {
	if count <= 0 {
		return nil, true
	}
	wpath := wide_path(path)
	h := win.CreateFileW(
		wpath,
		win.GENERIC_READ,
		win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
		nil,
		win.OPEN_EXISTING,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {
		return nil, false
	}
	defer win.CloseHandle(h)
	// SetFilePointerEx, not SetFilePointer: the latter returns the new low dword,
	// and INVALID_SET_FILE_POINTER (0xFFFFFFFF) is a legal one -- any offset whose
	// low 32 bits are all ones, i.e. every 4 GB boundary minus one. Distinguishing
	// it from a real error needs a SetLastError/GetLastError pair that was not
	// there, so a seek to 4 GB-1 read as failure and the tail of a multi-GB log
	// silently never appeared. That is precisely the file this function exists for.
	if !win.SetFilePointerEx(h, win.LARGE_INTEGER(offset), nil, win.FILE_BEGIN) {
		return nil, false
	}
	buf := make([]u8, count, allocator)
	total := 0
	for total < count {
		got: win.DWORD
		if !win.ReadFile(h, raw_data(buf[total:]), win.DWORD(count - total), &got, nil) || got == 0 {
			break
		}
		total += int(got)
	}
	if total != count {
		// Short read: the file shrank or is mid-write. Return what we got so the
		// caller can decide, rather than pretending we have the whole range.
		return buf[:total], false
	}
	return buf, true
}

// Write data to a sibling temp file then atomically rename it over `path`, so a
// crash mid-write never corrupts the original. Never holds `path` open.
// (This header had drifted up the file and was sitting above File_Stamp, which
// it says nothing true about.)
// Read a whole file, through the long-path form.
//
// core:os's read_entire_file goes through _fix_long_path, which returns the path
// UNCHANGED unless the HKLM LongPathsEnabled opt-in is set -- the registry
// dependency the project rules forbids relying on, and one that does nothing at all
// without the longPathAware manifest entry this app deliberately does not ship.
// Every program-layer read that used it therefore had a silent 260-character
// ceiling. Reachable in practice: NEWTPAD_SESSION_DIR relocates the whole store,
// so a long override lost the session, the settings, the keymap and the log --
// each without saying anything.
@(optimization_mode = "favor_size")
file_read_all :: #force_no_inline proc(path: string, allocator := context.allocator) -> ([]u8, bool) {
	st := file_stamp(path)
	if !st.ok {return nil, false}
	if st.size == 0 {return make([]u8, 0, allocator), true}
	return file_read_range(path, 0, int(st.size), allocator)
}

@(optimization_mode = "favor_size")
file_write_atomic :: proc(path: string, data: []u8) -> bool {
	err := file_write_atomic_err(path, data)
	return err == .None
}

// A streaming atomic write: create the temp file, write chunks, then commit
// (flush + replace/rename). This lets a multi-GB save go out in bounded chunks
// instead of one giant buffer — the whole-buffer collect+encode was several GB of
// transient heap on the main thread and a real OOM. The temp/dst paths are heap-
// owned by the writer and freed by commit or abort.
Atomic_Write :: struct {
	h:   win.HANDLE,
	tmp: string, // heap; the ".newtpad~" temp path (atomic_tmp_create)
	dst: string, // heap; the final path
	// An earlier commit of the caller took the old file (.Kept): this text is again the
	// only one that a file has.
	old_gone: bool,
	// The new file has the "delete when closed" mark: a process that ends in the middle
	// takes it along. The commit takes the mark off.
	vanishes: bool,
	// atomic_write_flush has run, and what it came to.
	flushed:   enum u8 {
		Not_Yet,
		Yes,
		No,
	},
	flush_err: win.DWORD,
	expect:    Commit_Expect,
}

// The version of the file that a save may replace, or write into: the one that the person
// knows. The last look is in the same breath as the replacement (atomic_write_commit): the
// write before it can take a minute, and another program can save its own text meanwhile.
Commit_Expect :: struct {
	on:  bool, // false: whatever is there
	was: File_Stamp,
	why: Stamp_Fail, // when `was` is not ok
}

// What a save asks about a file: which one it is, its size and its time. Where the user may not
// open it, what its folder says of it, with no identity.
@(optimization_mode = "favor_size")
file_look :: proc(path: string) -> (now: File_Stamp, why: Stamp_Fail) {
	now, why = file_identity_why(path)
	if !now.ok && why != .Not_Found {
		if s, w := file_stamp_why(path); s.ok {return s, w}
	}
	return
}

// Is the file at `real` still that one? By identity, size and time. A file that is gone is no
// other version: the save makes it again. Attributes are not looked at, so a scanner or a
// cloud folder that sets one has changed nothing.
@(optimization_mode = "favor_size")
commit_expect_holds :: proc(real: string, e: Commit_Expect) -> bool {
	if !e.on {return true}
	now, why := file_look(real)
	if commit_expect_is(e, now, why) {return true}
	if !now.ok || !e.was.ok || now.mtime != e.was.mtime || now.size != e.was.size {return false}
	// Only the identity is another one: a file that was put there with the old time. Or a
	// server that numbers a file anew each time it is asked, and then a number says nothing.
	again, _ := file_look(real)
	return again.ok && again.mtime == now.mtime && again.size == now.size && !file_stamp_same_file(again, now)
}

@(private)
commit_expect_is :: proc(e: Commit_Expect, now: File_Stamp, why: Stamp_Fail) -> bool {
	switch {
	case now.ok && e.was.ok:
		return file_stamp_same(now, e.was)
	case now.ok:
		return false
	case why == .Not_Found:
		return true
	}
	return !e.was.ok && e.why == why // there, and it cannot be looked at, as before
}

// `vanishes`: for a write that can take long. Where Windows does not give the right to
// delete, or the file system has no such mark, the new file is an ordinary one.
@(optimization_mode = "favor_size")
atomic_write_begin :: proc(path: string, vanishes := false) -> (aw: Atomic_Write, ok: bool) {
	h := win.INVALID_HANDLE_VALUE
	tmp: string
	if vanishes {h, tmp = atomic_tmp_create(path, win.DELETE)}
	if h == win.INVALID_HANDLE_VALUE {h, tmp = atomic_tmp_create(path)} else {aw.vanishes = tmp_vanishes_set(h, true)}
	when NEWTPAD_TESTS {if atomic_vanish_off && aw.vanishes {aw.vanishes = !tmp_vanishes_set(h, false)}}
	if h == win.INVALID_HANDLE_VALUE {return {}, false}
	aw.h, aw.tmp, aw.dst = h, tmp, strings.clone(path)
	return aw, true
}

@(private = "file")
tmp_vanishes_set :: proc(h: win.HANDLE, on: bool) -> bool {
	del := win.BOOLEAN(on)
	return bool(win.SetFileInformationByHandle(h, .FileDispositionInfo, &del, size_of(del)))
}

// A NEW file beside `path` to write into, with its name (heap). Never a file that
// is already there: it is somebody's, whatever it is called. The first name is
// `<path>.newtpad~`. When a file has it, the last eighth of the file's own name, 1
// to 8 characters, is replaced by letters and digits: a second name is never longer
// than the first, so a document whose name just fits still saves beside a file left
// over. Both end the same way, and the start of the name stays, which is how the
// session's sweep knows a backup's.
//
// Any other error ends it. A FOLDER with the first name is one: Windows answers
// "access denied", not "file exists". The tests of a failed save stand on that.
@(private = "file")
@(optimization_mode = "favor_size")
atomic_tmp_create :: proc(path: string, also: win.DWORD = 0) -> (h: win.HANDLE, tmp: string) {
	head, cut := atomic_tmp_head(path)
	seed := u64(base.tick()._nsec) ~ u64(win.GetCurrentProcessId()) << 32
	for i in 0 ..< 32 {
		if i == 0 {
			tmp = strings.concatenate({path, ".newtpad~"})
		} else {
			other: [8]u8
			for &c in other[:cut] {
				seed = seed * 6364136223846793005 + 1442695040888963407
				c = u8((seed >> 33) % 36)
				c += '0' if c < 10 else 'a' - 10
			}
			tmp = strings.concatenate({head, string(other[:cut]), ".newtpad~"})
		}
		h = atomic_tmp_open(tmp, also)
		if h != win.INVALID_HANDLE_VALUE {return}
		e := win.GetLastError()
		// A file with the "delete when closed" mark that is still open: another save writes
		// it, or one that was canceled has not let go of it. Windows says "access denied",
		// for the name itself as well. Without the look, that would read as a folder that
		// takes no new files, and the save would go into the old file.
		taken := e == win.ERROR_ACCESS_DENIED && win.GetFileAttributesW(wide_path(tmp)) == win.INVALID_FILE_ATTRIBUTES && win.GetLastError() == win.ERROR_ACCESS_DENIED
		win.SetLastError(e)
		delete(tmp)
		if e != win.ERROR_FILE_EXISTS && e != win.ERROR_ALREADY_EXISTS && !taken {break}
	}
	return win.INVALID_HANDLE_VALUE, ""
}

// What the second name keeps of `path`, and how many letters and digits follow it.
@(private = "file")
@(optimization_mode = "favor_size")
atomic_tmp_head :: proc(path: string) -> (head: string, cut: int) {
	name := path[strings.last_index_any(path, "\\/") + 1:]
	cut = clamp(strings.rune_count(name) / 8, 1, 8)
	head = path
	for _ in 0 ..< min(cut, len(name)) {
		// Whole characters: each of them is one or more units of the name's length.
		n := len(head) - 1
		for n > 0 && head[n] & 0xC0 == 0x80 {n -= 1}
		head = head[:n]
	}
	return
}

// Is `name` one of the names atomic_tmp_create gives the new file for one called `of`?
// For a sweep: what it says yes to is deleted.
@(optimization_mode = "favor_size")
atomic_tmp_is_of :: proc(name, of: string) -> bool {
	stem := strings.trim_suffix(name, ".newtpad~")
	if stem == name {return false}
	if stem == of {return true}
	head, cut := atomic_tmp_head(of)
	if len(stem) != len(head) + cut || !strings.has_prefix(stem, head) {return false}
	for c in stem[len(head):] {if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'z') {return false}}
	return true
}

@(private = "file")
atomic_tmp_open :: proc(tmp: string, also: win.DWORD) -> win.HANDLE {
	// wide_path on `tmp`, not on `path`: the prefix is a property of the string
	// handed to the syscall, and the suffix is nine characters longer than the
	// target. So the temp is thresholded on its own length and crosses the
	// threshold nine characters before the target does — which is what leaves a
	// 239-247 character save with a prefixed temp beside a plain destination.
	// atomic_write_commit hands ReplaceFileW one of each; longpathtest's
	// mixed-pair row is what says Win32 accepts that.
	return win.CreateFileW(wide_path(tmp), win.GENERIC_WRITE | also, 0, nil, win.CREATE_NEW, win.FILE_ATTRIBUTE_NORMAL, nil)
}

// Write one chunk; false on any write failure (disk full). Caller then aborts.
@(optimization_mode = "favor_size")
atomic_write :: #force_no_inline proc(aw: ^Atomic_Write, data: []u8) -> bool {
	when NEWTPAD_TESTS {if atomic_write_hook != nil {atomic_write_hook(int(atomic_write_size(aw)))}}
	total := 0
	for total < len(data) {
		written: win.DWORD
		if !win.WriteFile(aw.h, raw_data(data[total:]), win.DWORD(len(data) - total), &written, nil) || written == 0 {
			return false
		}
		total += int(written)
	}
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
atomic_write_free :: proc(aw: ^Atomic_Write) {
	delete(aw.tmp)
	delete(aw.dst)
	aw^ = {}
}

// Flush for durability (a rename committing while the bytes are still in cache
// would leave a zero-length file after a power loss, with the original already
// gone), then replace the target. A failed flush or close stops the commit
// (Write_Error.Flush) and leaves the target as it was. ReplaceFileW keeps the
// original's ACLs, attributes, creation time and alternate data streams
// (Zone.Identifier); it
// needs the target to exist, so a first save falls through to the rename.
// ReplaceFileW as a named operation. Extracted so the long-path round-trip can
// ask it directly whether it accepts an extended-length path: atomic_write_commit
// silently falls back to MoveFileExW when it fails, which would hide the answer
// behind a save that still succeeded — with the ACLs and alternate data streams
// quietly gone.
file_replace :: proc(dst, src: string) -> bool {
	when NEWTPAD_TESTS {
		atomic_gap_us = time.duration_microseconds(time.tick_since(atomic_look_at))
		t := base.tick()
		defer atomic_replace_us = time.duration_microseconds(time.tick_since(t))
	}
	return bool(
		ReplaceFileW(wide_path(dst), wide_path(src), nil, REPLACEFILE_WRITE_THROUGH | REPLACEFILE_IGNORE_MERGE_ERRORS, nil, nil),
	)
}

// The commit is RETRIED on the errors another process's brief open produces:
// a sharing violation (32), access denied (5 -- what a rename-over gets while
// anyone has the target open, including an AV scanner that just saw the temp
// file, a search indexer, or Newtpad's own file source inside its idle window),
// and ReplaceFileW's 1175 / 1176 (it could not remove the replaced file, or
// could not move the replacement into place -- the replacement still has its
// own name, so trying again is safe). Waits 10, 20, 40, 80 ms: 150 ms at worst
// per step, which a save can afford and a scanner's open nearly always fits.
// This is what `longpathtest` used to flake on, one run in a few.
COMMIT_RETRY_MS := [4]u32{10, 20, 40, 80}

// The waits left to every commit until this is set again; negative: no such limit. For
// a caller that writes many files and has a second place for each (session.odin
// backup_write). Main thread, like every commit it is set for.
commit_wait_left_ms: int = -1

when NEWTPAD_TESTS {
	// Fault injection for the commit: called before each ReplaceFileW ("replace")
	// and MoveFileExW ("move") attempt, `attempt` counting from 0. A non-zero
	// return is taken as that call failing with that Win32 error, and the real
	// call is not made. nil outside the test that sets it.
	atomic_commit_fault: proc(step: string, attempt: int) -> u32
	// How many attempts the last commit made at each step, for the same test.
	atomic_commit_attempts: [2]int
	// Runs right before the last look at the file, and when that look had its answer.
	atomic_look_hook: proc(path: string)
	atomic_write_hook: proc(written: int) // before each piece, with the bytes that are there
	atomic_look_at:   time.Tick
	atomic_gap_us, atomic_replace_us: f64 // from that answer to ReplaceFileW, and how long that took
	// savestreamtest's flush rows. atomic_flush_readonly swaps the temp's
	// handle for a read-only one before the flush, so the REAL FlushFileBuffers
	// fails (error 5) on a real handle. atomic_close_fault reports the real
	// CloseHandle as failed after it ran: no fixture makes a close fail after a
	// good flush. Both false outside the rows that set them.
	atomic_flush_readonly: bool
	atomic_close_fault:    bool
	// Reports the flush as failed with ERROR_INVALID_FUNCTION (the volume's driver
	// does not implement flush), after the real call ran.
	atomic_flush_unsupported: bool
	// Commits without the flush. A flush is about a power cut, which no test makes,
	// and it is most of the cost of a save: savedstatetest's random runs save
	// thousands of times. False outside them.
	atomic_flush_skip: bool
	// saveruntest: every atomic_write_push fails with this Windows error, and every
	// atomic_write_flush with that one, after the real call ran.
	atomic_push_fault:  u32
	// A file system that has no "delete when closed" mark.
	atomic_vanish_off:  bool
	atomic_flush_fault: u32
	// The last flush ran on another thread than thread_main_for_test's.
	atomic_flush_elsewhere, atomic_flush_here: int
	atomic_flush_of: string // ...of this file only: a slow save has a note, and that one the main thread writes
}

// The flush errors that mean "this driver has no flush", not "the data did not
// land": ERROR_INVALID_FUNCTION (1) and ERROR_NOT_SUPPORTED (50).
@(private)
flush_unsupported :: proc(e: win.DWORD) -> bool {
	return e == win.ERROR_INVALID_FUNCTION || e == win.ERROR_NOT_SUPPORTED
}

@(private = "file")
commit_retryable :: proc(e: u32) -> bool {
	return e == u32(win.ERROR_SHARING_VIOLATION) || e == u32(win.ERROR_ACCESS_DENIED) || e == 1175 || e == 1176
}

// Have the bytes reached the disk? Any thread, once, before the commit: it can take as long
// as the write itself. A full disk or a dropped share says no here, to data that the writes
// left in the cache.
@(optimization_mode = "favor_size")
atomic_write_flush :: proc(aw: ^Atomic_Write) -> bool {
	when NEWTPAD_TESTS {
		if atomic_flush_readonly {
			win.CloseHandle(aw.h)
			aw.h = win.CreateFileW(wide_path(aw.tmp), win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, 0, nil)
		}
	}
	// Both results decide the commit, this one and the close's: a commit past a
	// flush that failed put a short or zero-filled file in place of the original and said
	// "Saved". A close that fails after a good flush (a redirector's deferred write error, or
	// a bad handle) leaves the temp unconfirmed and maybe still open, so it is the same
	// answer: no commit, the target untouched.
	skip := false
	when NEWTPAD_TESTS {skip = atomic_flush_skip}
	ok := skip || bool(win.FlushFileBuffers(aw.h))
	aw.flush_err = 0 if ok else win.GetLastError()
	when NEWTPAD_TESTS {
		if atomic_flush_unsupported {
			ok = false
			aw.flush_err = win.ERROR_INVALID_FUNCTION
		}
		if atomic_flush_fault != 0 {ok, aw.flush_err = false, win.DWORD(atomic_flush_fault)}
		if atomic_flush_of != "" && strings.equal_fold(aw.dst, atomic_flush_of) {
			if thread_is_other_for_test() {atomic_flush_elsewhere += 1} else {atomic_flush_here += 1}
		}
	}
	if !ok && flush_unsupported(aw.flush_err) {
		// A driver that does not implement flush (some RAM disks, user-mode file
		// systems, shared folders): it was never a durability promise there, and
		// refusing would fail every save on that volume. Commit as before A3.
		base.log_info("flush not supported (error %d) for %s; committing without it", aw.flush_err, aw.dst)
		ok = true
	}
	aw.flushed = .Yes if ok else .No
	return ok
}

// The bytes so far, on their way to the disk. For a long write, whose progress would else be
// that of the cache. A no from the disk is a failed write (last_error): the flush at the end
// can say yes to the rest and not speak of these.
atomic_write_push :: proc(aw: ^Atomic_Write) -> bool {
	when NEWTPAD_TESTS {
		if atomic_push_fault != 0 {
			win.SetLastError(win.DWORD(atomic_push_fault))
			return flush_unsupported(win.DWORD(atomic_push_fault))
		}
		if atomic_flush_skip {return true}
	}
	return bool(win.FlushFileBuffers(aw.h)) || flush_unsupported(win.GetLastError())
}

// Which file the new text is in. Before another thread writes it: a look at the file waits
// for the write that is under way.
atomic_write_stamp :: proc(aw: ^Atomic_Write) -> File_Stamp {return handle_stamp(aw.h)}

// The write that another thread waits in ends now, and fails. Only what a thread waits for in
// Windows itself: an open, a write, a flush, whatever it is at. So the caller has to know that
// it is at a file that nobody needs (save_run_io, program/save_run.odin). `th`: its handle.
thread_io_cancel :: proc(th: rawptr) -> bool {return bool(CancelSynchronousIo(win.HANDLE(th)))}

// `kept`: with .Kept, the name of the file that has the new text (temp-allocated).
// After any other failure plat.last_error() is Windows' reason.
//
// A file is kept only when an old one was there and is gone now: once, and not one more
// for every try of a caller that tries again by itself.
@(optimization_mode = "favor_size")
atomic_write_commit :: proc(aw: ^Atomic_Write, kept: ^string = nil) -> Write_Error {
	if aw.flushed == .Not_Yet {atomic_write_flush(aw)}
	flushed, flush_err := aw.flushed == .Yes, aw.flush_err
	if flushed && aw.vanishes && !tmp_vanishes_set(aw.h, false) {
		// The close would delete it.
		flushed, flush_err = false, win.GetLastError()
	}
	new_is := handle_stamp(aw.h) // which file the new text is in, for a failure below
	closed := bool(win.CloseHandle(aw.h))
	when NEWTPAD_TESTS {if atomic_close_fault {closed = false}}
	wtmp := wide_path(aw.tmp)
	wdst := wide_path(aw.dst)
	defer atomic_write_free(aw)
	if !flushed || !closed {
		win.DeleteFileW(wtmp) // best effort: may fail when the close did not take
		win.SetLastError(flush_err)
		return .Flush
	}
	when NEWTPAD_TESTS {atomic_commit_attempts = {}}
	// One step, retried: true on success, else the last error.
	// `changed`: another program has saved its own text there, and nothing was touched. The
	// file can also be this very one: a try that Windows called failed had done its work.
	attempt :: proc(step: string, wdst, wtmp: win.wstring, dst, tmp: string, expect: Commit_Expect, new_is: File_Stamp) -> (ok: bool, err: u32, changed: bool) {
		for i := 0;; i += 1 {
			e: u32
			injected := false
			when NEWTPAD_TESTS {if atomic_look_hook != nil {atomic_look_hook(dst)}}
			if !commit_expect_holds(dst, expect) {
				at := file_stamp_id(dst)
				if at.ok && file_stamp_has_id(at) && file_stamp_has_id(new_is) && file_stamp_same_file(at, new_is) {return true, 0, false}
				return false, 0, true
			}
			when NEWTPAD_TESTS {atomic_look_at = base.tick()}
			when NEWTPAD_TESTS {
				atomic_commit_attempts[0 if step == "replace" else 1] += 1
				if atomic_commit_fault != nil {
					if f := atomic_commit_fault(step, i); f != 0 {
						e = f
						injected = true
					}
				}
			}
			if !injected {
				if step == "replace" {
					if file_replace(dst, tmp) {return true, 0, false}
				} else if win.MoveFileExW(wtmp, wdst, win.MOVEFILE_REPLACE_EXISTING | win.MOVEFILE_WRITE_THROUGH) {
					return true, 0, false
				}
				e = u32(win.GetLastError())
			}
			if i >= len(COMMIT_RETRY_MS) || !commit_retryable(e) || commit_wait_left_ms == 0 {return false, e, false}
			win.Sleep(COMMIT_RETRY_MS[i])
			if commit_wait_left_ms > 0 {commit_wait_left_ms = max(commit_wait_left_ms - int(COMMIT_RETRY_MS[i]), 0)}
		}
	}
	first: u32
	had_old := win.GetFileAttributesW(wdst) != win.INVALID_FILE_ATTRIBUTES
	if had_old {
		ok, e, changed := attempt("replace", wdst, wtmp, aw.dst, aw.tmp, aw.expect, new_is)
		if changed {
			win.DeleteFileW(wtmp)
			return .Target_Changed
		}
		if ok {
			when NEWTPAD_TESTS {disk_step(aw.dst)}
			return .None
		}
		first = e
	}
	ok, e, changed := attempt("move", wdst, wtmp, aw.dst, aw.tmp, aw.expect, new_is)
	if changed {
		win.DeleteFileW(wtmp)
		return .Target_Changed
	}
	if ok {
		when NEWTPAD_TESTS {disk_step(aw.dst)}
		return .None
	}

	// WHAT IS ON THE DISK DECIDES, not the error. ReplaceFileW can fail with the old
	// file already gone (1176) or under a name that Windows chose (1177), and a call
	// that failed can have done its work.
	at := file_stamp_id(aw.dst)
	there, _ := path_exists(aw.tmp)
	switch {
	case !there && at.ok && file_stamp_has_id(at) && at.vol == new_is.vol && at.id == new_is.id:
		return .None // the new file is in place
	case there && !at.ok && (had_old || aw.old_gone) && !file_there(aw.dst):
		// The old file is gone and nothing took its place: the temp file is the only file
		// that holds the text. (With no old file nothing is lost: an ordinary failure.)
		if kept != nil {kept^ = strings.clone(aw.tmp, context.temp_allocator)}
		base.log_error("commit failed (%d, %d) with no file left at %s; the text stays in %s", first, e, aw.dst, aw.tmp)
		win.SetLastError(e)
		return .Kept
	}
	if there {win.DeleteFileW(wtmp)}
	why, code := commit_refused(aw.dst, first, e)
	win.SetLastError(code)
	return why
}

@(optimization_mode = "favor_size")
atomic_write_abort :: proc(aw: ^Atomic_Write) {
	win.CloseHandle(aw.h)
	win.DeleteFileW(wide_path(aw.tmp))
	atomic_write_free(aw)
}

// As file_write_atomic, but says why it failed. Now a thin wrapper over the
// streaming API (one chunk). The replace step fails with ERROR_ACCESS_DENIED
// whenever another process holds the target open — the normal state of a log a
// service is writing, i.e. exactly the file a user is most likely to be editing.
//
// Through a symbolic link it writes the file behind it, as a save of a tab does:
// a settings file is often a link into a folder that somebody keeps elsewhere.
file_write_atomic_err :: proc(path: string, data: []u8) -> Write_Error {
	t := save_target(path)
	if t.err != .None {return t.err}
	aw, ok := atomic_write_begin(t.real)
	if !ok {
		return .Create_Temp
	}
	if !atomic_write(&aw, data) {
		atomic_write_abort(&aw)
		return .Write
	}
	return atomic_write_commit(&aw)
}

// Build a comdlg filter string (label\0pattern\0...\0\0) as wide chars.
//
// NOT wide_path, here or in either dialog below: comdlg32 does not accept \\?\ in
// lpstrFile, and the path it hands *back* must stay in plain form because it goes
// on to become doc.path — the string shown in the title bar, written to the
// session file and compared against on reopen. The prefix belongs at the moment
// of the syscall, not in the value we carry around. (These are also the two sites
// where a long path is unreachable anyway: the dialogs cannot navigate past
// MAX_PATH.)
@(private = "file")
@(optimization_mode = "favor_size")
build_filter :: proc(dst: ^[256]u16, parts: []string) {
	i := 0
	for s in parts {
		for c in s {
			if i < len(dst) - 2 {
				dst[i] = u16(c)
				i += 1
			}
		}
		dst[i] = 0
		i += 1
	}
	dst[i] = 0
}

// Native Save-As dialog with file-type filters and a default .txt extension
// (so a name typed without an extension becomes name.txt). Returns the chosen
// path (heap-allocated) or ok=false if canceled. `name`: the file name that the field
// starts with, with its extension; the person can type over it.
@(optimization_mode = "favor_size")
file_save_dialog :: proc(owner: win.HWND, name := "") -> (path: string, ok: bool) {
	// Driven: the dialog oracle answers (drive.odin); nothing is shown.
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, p := drive_dialog_answer(.Save_File, "Save As" if name == "" else fmt.tprintf("Save As: %s", name))
			return p, ans == "ok" && p != ""
		}
	}
	buf: [520]u16
	if w := win.utf8_to_utf16(name, context.temp_allocator); len(w) < len(buf) {copy(buf[:], w)}
	fbuf: [256]u16
	build_filter(
		&fbuf,
		{
			"Text Documents (*.txt)",
			"*.txt",
			"JSON (*.json)",
			"*.json",
			"Markdown (*.md)",
			"*.md",
			"Log Files (*.log)",
			"*.log",
			"All Files (*.*)",
			"*.*",
		},
	)
	defext := [?]u16{'t', 'x', 't', 0}
	ofn := win.OPENFILENAMEW {
		lStructSize  = size_of(win.OPENFILENAMEW),
		hwndOwner    = owner,
		lpstrFile    = win.wstring(&buf[0]),
		nMaxFile     = u32(len(buf)),
		lpstrFilter  = win.wstring(&fbuf[0]),
		nFilterIndex = 1,
		lpstrDefExt  = win.wstring(&defext[0]),
		Flags        = u32(win.OFN_OVERWRITEPROMPT | win.OFN_EXPLORER | win.OFN_NOCHANGEDIR),
	}
	when NEWTPAD_TESTS {if drive_trip("file_save_dialog") {return "", false}}
	start_folder_enter()
	defer start_folder_leave()
	dialog_dlls_load()
	if !win.GetSaveFileNameW(&ofn) {
		return "", false
	}
	n := 0
	for n < len(buf) && buf[n] != 0 {n += 1}
	// temp-allocated: the caller (doc_save) clones it into the doc; freed at frame end.
	s, err := win.utf16_to_utf8(buf[:n], context.temp_allocator)
	if err != nil {
		return "", false
	}
	return s, true
}

// Native Open dialog. Returns the chosen path (temp-allocated; the caller clones
// it) or ok=false if canceled. The file must exist (OFN_FILEMUSTEXIST).
@(optimization_mode = "favor_size")
file_open_dialog :: proc(owner: win.HWND) -> (path: string, ok: bool) {
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, p := drive_dialog_answer(.Open_File, "Open")
			return p, ans == "ok" && p != ""
		}
	}
	buf: [520]u16
	fbuf: [256]u16
	build_filter(&fbuf, {"All Files (*.*)", "*.*", "Text (*.txt;*.md;*.log)", "*.txt;*.md;*.log", "Data (*.json;*.xml;*.yaml;*.toml;*.csv)", "*.json;*.xml;*.yaml;*.toml;*.csv"})
	ofn := win.OPENFILENAMEW {
		lStructSize  = size_of(win.OPENFILENAMEW),
		hwndOwner    = owner,
		lpstrFile    = win.wstring(&buf[0]),
		nMaxFile     = u32(len(buf)),
		lpstrFilter  = win.wstring(&fbuf[0]),
		nFilterIndex = 1,
		Flags        = u32(win.OFN_FILEMUSTEXIST | win.OFN_EXPLORER | win.OFN_NOCHANGEDIR),
	}
	when NEWTPAD_TESTS {if drive_trip("file_open_dialog") {return "", false}}
	start_folder_enter()
	defer start_folder_leave()
	dialog_dlls_load()
	if !win.GetOpenFileNameW(&ofn) {
		return "", false
	}
	n := 0
	for n < len(buf) && buf[n] != 0 {n += 1}
	s, err := win.utf16_to_utf8(buf[:n], context.temp_allocator)
	if err != nil {
		return "", false
	}
	return s, true
}

// Not all in core:sys/windows; hand-declared for message_error's MessageBoxW.
// The four questions that used the rest are the in-app question dialog since
// Hearth batch 7 (program/question.odin, the project notes).
@(private = "file")
MB_ICONWARNING :: 0x00000030

when NEWTPAD_TESTS {
	// Suppresses the real MessageBoxW below. A headless caller that
	// deliberately drives a failure path (a broken resolution, a sabotaged
	// branch under test) has nobody at the keyboard to dismiss a modal
	// dialog — MessageBoxW blocks the calling thread until it is, which would
	// hang the run instead of failing it. Same shape as crash_set_silent in
	// crash.odin, same reason. Off by default, so an ordinary interactive
	// session against a debug build (also NEWTPAD_TESTS) still shows real
	// errors; only a caller that opts in gets silence.
	message_error_silent: bool
	message_error_set_silent :: proc(v: bool) {message_error_silent = v}

	// NEWTPAD_TEST_MSGFILE, temp-allocated, or "".
	@(private = "file")
	msgfile_env :: proc() -> string {
		buf: [1024]u16
		n := win.GetEnvironmentVariableW(win.L("NEWTPAD_TEST_MSGFILE"), &buf[0], u32(len(buf)))
		if n == 0 || n >= u32(len(buf)) {return ""}
		s, err := win.wstring_to_utf8_alloc(win.wstring(raw_data(buf[:])), int(n), context.temp_allocator)
		return s if err == nil else ""
	}
}

// Report a failure the user must know about. Release builds are -subsystem:windows,
// so anything printed to stderr is discarded — a failed save reported that way is
// indistinguishable from a successful one.
//
// TWO CALLERS since Hearth batch 7: the GPU-lost exit in main.odin,
// and a start with no graphics at all (program/startup_gfx.odin). Both run when
// there is no renderer to draw the in-app notice -- the same reason crash.odin
// keeps its box. Every other failure is a notice.
@(optimization_mode = "favor_size")
message_error :: proc(owner: win.HWND, text: string) {
	when NEWTPAD_TESTS {
		// A child process's box, for its parent test (gfxfailtest): the driver
		// records dialogs in memory, and a box raised before the driver's pipe is
		// up, in a process that then exits, can be read no other way.
		if mf := msgfile_env(); mf != "" {file_write_atomic(mf, transmute([]u8)text)}
		// Driven: recorded (events.dialogs), never shown. Before the silent
		// check so a driven run still sees that the error happened.
		if g_drive.on {
			drive_dialog_answer(.Message_Error, text)
			return
		}
		if message_error_silent {return}
	}
	wmsg := win.utf8_to_wstring(text, context.temp_allocator)
	wcap := win.utf8_to_wstring("Newtpad", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("message_error") {return}}
	win.MessageBoxW(owner, wmsg, wcap, MB_ICONWARNING)
}

// Why a write failed, so the caller can say something better than "failed".
Write_Error :: enum {
	None,
	Create_Temp, // couldn't create the temp file (permissions, missing directory)
	Write, // the write itself failed (disk full)
	Replace, // couldn't replace the target — usually another process holds it open
	// The device or the share did not confirm the data (FlushFileBuffers or the
	// temp's CloseHandle failed). Checked before the commit: the target is
	// untouched.
	Flush,
	// The document's own original could not be read back while the save
	// streamed it (its file source refused: the file changed underneath it, or
	// an I/O error), so what would have been written holds zeros.
	// The temp is abandoned BEFORE the commit and the target is untouched.
	Source_Changed,
	// The path is a symbolic link, and where it ends could not be found (its folder
	// is gone, a circle, a kind of link that Windows has turned off). Nothing was
	// written (save_target).
	Link,
	Read_Only, // the file has the read-only mark (save_target saw it; nothing was tried)
	Denied, // the user's permissions do not allow it
	Folder_Denied, // they do not allow a new file in the folder, and there is no file yet
	In_Use, // another program has the file open and does not let others write it
	Disk_Full,
	Write_Protected, // the whole disk
	Is_Folder, // the path is a folder, or a link to one
	Name_Too_Long,
	Bad_Name, // a character or a name that Windows does not allow
	No_Folder, // the folder is not there, or its disk or server is not
	// The write into the file itself (save_inplace.odin). No_Copy: the copy of the text
	// that must be there first could not be written; the file was not touched.
	// Half_Written: it stopped in the middle, and the file is a mix of two texts.
	No_Copy,
	Half_Written,
	// The text could not be read, encoded or handed over to its end (no memory for a
	// piece of it, most likely). What was written was thrown away.
	Incomplete,
	// The commit failed after the old file was already gone. The new text is whole in
	// the temp file, which stays: atomic_write_commit says its name.
	Kept,
	// Another program changed the file after the person last knew it (Commit_Expect). The
	// new file was thrown away.
	Target_Changed,
}

write_error_text :: proc(e: Write_Error, path: string) -> string {
	switch e {
	case .Create_Temp:
		return strings.concatenate({"Could not create a temporary file next to\n", path, "\n\nCheck permissions on that folder."}, context.temp_allocator)
	case .Write:
		return strings.concatenate({"Could not write all data to\n", path, "\n\nThe disk may be full."}, context.temp_allocator)
	case .Replace:
		return strings.concatenate({"Could not replace\n", path, "\n\nAnother program may have the file open. Your changes have NOT been saved."}, context.temp_allocator)
	case .Flush:
		return strings.concatenate({"Could not write\n", path, "\n\nThe disk or network share did not confirm the data. The file was not changed."}, context.temp_allocator)
	case .Target_Changed:
		return strings.concatenate({"Another program changed\n", path, "\n\nwhile Newtpad was saving. Nothing was written."}, context.temp_allocator)
	case .Source_Changed:
		return strings.concatenate({"The original file changed on disk while saving\n", path, "\n\nNothing was written; use Save As."}, context.temp_allocator)
	case .Link:
		return strings.concatenate({"Could not write\n", path, "\n\nIt is a link, and the file it points to could not be found."}, context.temp_allocator)
	case .Read_Only:
		return strings.concatenate({"Could not write\n", path, "\n\nThe file is read-only."}, context.temp_allocator)
	case .Folder_Denied:
		return strings.concatenate({"Could not write\n", path, "\n\nYou do not have permission to make a file in this folder."}, context.temp_allocator)
	case .Write_Protected:
		return strings.concatenate({"Could not write\n", path, "\n\nThe disk is write-protected."}, context.temp_allocator)
	case .Is_Folder:
		return strings.concatenate({"Could not write\n", path, "\n\nIt is a folder."}, context.temp_allocator)
	case .Name_Too_Long:
		return strings.concatenate({"Could not write\n", path, "\n\nThe name is too long."}, context.temp_allocator)
	case .Bad_Name:
		return strings.concatenate({"Could not write\n", path, "\n\nWindows does not allow this name."}, context.temp_allocator)
	case .No_Folder:
		return strings.concatenate({"Could not write\n", path, "\n\nIts folder is not there, or cannot be reached."}, context.temp_allocator)
	case .Kept:
		return strings.concatenate({"Could not finish writing\n", path, "\n\nThe old file is gone. The new text is in the temporary file beside it."}, context.temp_allocator)
	case .Denied:
		return strings.concatenate({"Could not write\n", path, "\n\nYou do not have permission to change it."}, context.temp_allocator)
	case .In_Use:
		return strings.concatenate({"Could not write\n", path, "\n\nAnother program has the file open."}, context.temp_allocator)
	case .Disk_Full:
		return strings.concatenate({"Could not write\n", path, "\n\nThe disk is full."}, context.temp_allocator)
	case .No_Copy:
		return strings.concatenate({"Could not write\n", path, "\n\nThe copy of the text that must be written first could not be written. The file was not changed."}, context.temp_allocator)
	case .Half_Written:
		return strings.concatenate({"Could not finish writing\n", path, "\n\nThe file on disk is damaged. A copy of the text is in the Recovered folder."}, context.temp_allocator)
	case .Incomplete:
		return strings.concatenate({"Could not write all of the text to\n", path, "\n\nThe file was not changed."}, context.temp_allocator)
	case .None:
		return ""
	}
	return ""
}

// --- opening things the user clicked ---------------------------------------
//
// The rule: never hand an arbitrary string to ShellExecute. Text the user is
// reading may have been written by anyone -- a build log, a downloaded file, a
// pasted stack trace -- so a link in it is untrusted input. The rules on the
// text itself are base's (shell_text.odin); each procedure below asks them for
// what it is about to hand over, so a caller that forgets to check changes
// nothing. The program is always a full path: shell_execute refuses a bare name.

// URL schemes allowed to reach the shell. A whitelist, because a blacklist
// fails open: search-ms:, ms-msdt: (Follina), ms-officecmd: and friends are
// delivered exactly this way, and the list of dangerous handlers grows.
@(private = "file")
URL_SCHEMES := [?]string{"http://", "https://", "mailto:"}

// True if `s` is a URL we are willing to open. file:// is deliberately absent:
// it is a path, and paths go through the classify-and-reveal path below.
@(optimization_mode = "favor_size")
url_is_openable :: proc(s: string) -> bool {
	for scheme in URL_SCHEMES {
		if len(s) > len(scheme) && strings.equal_fold(s[:len(scheme)], scheme) {
			return true
		}
	}
	return false
}

// A web or mail address in the form the shell is given (base.url_shell_text), or
// ok=false when it has none. The one producer: shell_open_url hands over what
// this returns, and a link asks it before a click to say why it will not open.
@(optimization_mode = "favor_size")
url_for_shell :: proc(url: string) -> (out: string, ok: bool) {
	if !url_is_openable(url) {return "", false}
	return base.url_shell_text(url, idn_to_ascii)
}

// Hand a URL to the default browser. Refuses anything not whitelisted, so a
// caller that forgets to check cannot open a handler URL by accident.
shell_open_url :: proc(url: string) -> bool {
	url, uok := url_for_shell(url)
	if !uok {return false}
	// Driven: recorded (events.shell), no browser. After the whitelist, so a
	// driven run still sees a refused scheme refused.
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Shell, "open_url", url, "recorded")
			return true
		}
	}
	return shell_execute("shell_open_url", url, "")
}

// The one call of ShellExecuteW. `target` is a URL that url_for_shell returned,
// or a program with its parameters in `args`. A program is a full path, never a
// name for Windows to look up: the look-up includes the current folder.
//
// Text that is not valid UTF-8 has no wide form (utf8_to_wstring gives nil). It
// is refused: Explorer with no parameters would open some other folder.
//
// NOT wide_path, for either: a URL is not a path, and `args` is another program's
// command line. explorer.exe does not accept \\?\, so a path too long for the
// plain form cannot be shown there, and a prefix would break the short ones.
@(private = "file")
@(optimization_mode = "favor_size")
shell_execute :: proc(what, target, args: string) -> bool {
	if args != "" && !base.program_path_ok(target) {return false}
	wtarget := win.utf8_to_wstring(target, context.temp_allocator)
	wargs := win.utf8_to_wstring(args, context.temp_allocator)
	if wtarget == nil || (args != "" && wargs == nil) {return false}
	when NEWTPAD_TESTS {
		shell_calls += 1
		shell_last_target_len = copy(shell_last_target[:], target)
		shell_last_args_len = copy(shell_last_args[:], args)
		if shell_silent {return true}
		if drive_trip(what) {return false}
	}
	r := win.ShellExecuteW(nil, win.utf8_to_wstring("open", context.temp_allocator), wtarget, wargs, nil, win.SW_SHOWNORMAL)
	return uintptr(rawptr(r)) > 32 // ShellExecute's documented success threshold
}

// Windows' own Explorer, by its full path. "" when Windows does not name its
// folder: then nothing is started.
@(optimization_mode = "favor_size")
explorer_exe :: proc(allocator := context.temp_allocator) -> string {
	buf: [win.MAX_PATH]u16
	n := GetSystemWindowsDirectoryW(&buf[0], u32(len(buf)))
	if n == 0 || int(n) >= len(buf) {return ""}
	dir, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), context.temp_allocator)
	if err != nil {return ""}
	return strings.concatenate({strings.trim_right(dir, "\\"), "\\explorer.exe"}, allocator)
}

// The /select,"path" argument for revealing `path` in Explorer, quoted so a
// comma or space in the name (an %APPDATA% under a Windows user name with a
// space, for instance) doesn't truncate it or get split into extra arguments.
// Pure and allocator-parameterized so a test can assert on its output without
// touching ShellExecuteW.
//
// SECURITY: plain concatenation, no escaping of `path` itself. A `path` with a
// `"` in it would end the quoted text and add arguments of its own, and one can
// arrive: a Markdown link's target is every byte up to its `)`, and an HTML
// link's `%22` is decoded to a `"`. So both callers, shell_reveal and
// shell_open_folder, ask base.shell_path_ok first and refuse such a path. A new
// caller must do the same.
explorer_select_arg :: proc(path: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({"/select,\"", path, "\""}, allocator)
}

// The quoted lpParameters for opening `path` as a folder in Explorer. Same
// quoting rule as explorer_select_arg, and the same reason: an unquoted space
// in the path splits it into multiple ShellExecuteW arguments.
explorer_folder_arg :: proc(path: string, allocator := context.temp_allocator) -> string {
	return strings.concatenate({"\"", path, "\""}, allocator)
}

when NEWTPAD_TESTS {
	// Every path shell_reveal has accepted, for the tests. Mirrors
	// link_stat_count in program/links.odin: the claim under test is
	// "link_follow's bare-reveal branch actually reached shell_reveal", and
	// that can't be read off ShellExecuteW's own return value, which succeeds
	// or fails for reasons unrelated to whether this proc was even called.
	// Test-only scaffolding, gated behind the same NEWTPAD_TESTS the rest of
	// the headless harness uses, so it costs nothing (not even the `int`) in
	// a release build.
	shell_reveal_count: int
	// What the last shell_execute was given, and how many there were: the exact
	// program and command line, which is what the rules above are about.
	shell_calls: int
	shell_last_target, shell_last_args: [1024]u8
	shell_last_target_len, shell_last_args_len: int
	shell_last :: proc() -> (target, args: string) {
		return string(shell_last_target[:shell_last_target_len]), string(shell_last_args[:shell_last_args_len])
	}
	// When set, a call is recorded and not handed to ShellExecuteW -- a headless
	// run has nobody to close the window a real call would open. Off by default,
	// so an interactive debug-build session still opens for real; a headless
	// caller opts in explicitly.
	shell_silent: bool
	shell_reveal_set_silent :: proc(v: bool) {shell_silent = v}
}

// Select `path` in Explorer rather than opening it. This is what a non-text
// file gets: the user sees where it is and decides what to do, and nothing we
// did executed it. Refuses a path that cannot stand between quotes.
@(optimization_mode = "favor_size")
shell_reveal :: proc(path: string) -> bool {
	if !base.shell_path_ok(path) {return false}
	when NEWTPAD_TESTS {
		shell_reveal_count += 1
		if g_drive.on {
			drive_event(.Shell, "reveal", path, "recorded")
			return true
		}
	}
	return shell_execute("shell_reveal", explorer_exe(), explorer_select_arg(path))
}

// Open a directory in Explorer. Refuses anything that is not an existing
// directory: file.odin's rule is that nothing arbitrary reaches ShellExecuteW,
// and while the only caller builds its path from session_dir rather than from
// document text, a guard that lives in the helper is one a future caller cannot
// forget. The same holds for the characters: base.shell_path_ok.
@(optimization_mode = "favor_size")
shell_open_folder :: proc(path: string) -> bool {
	if !base.shell_path_ok(path) {return false}
	exists, is_dir := path_exists(path)
	if !exists || !is_dir {
		return false
	}
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Shell, "open_folder", path, "recorded")
			return true
		}
	}
	// (path_exists above is long-path aware, so the refusal a long path gets here
	// is Explorer's, not a stat that failed.)
	return shell_execute("shell_open_folder", explorer_exe(), explorer_folder_arg(path))
}

// Does this path exist, and is it a directory? Callers stat before opening: a
// link to something that is not there should reach no handler at all.
path_exists :: proc(path: string) -> (exists, is_dir: bool) {
	wpath := wide_path(path)
	attrs := win.GetFileAttributesW(wpath)
	if attrs == win.INVALID_FILE_ATTRIBUTES {
		return false, false
	}
	return true, (attrs & win.FILE_ATTRIBUTE_DIRECTORY) != 0
}

// Whether `path` names a directory. Used by the drop handler: a dropped folder is
// skipped rather than opened, since a project tree is out of scope. Missing paths
// report false too — an unopenable file is a different failure, handled by the
// caller's own open attempt rather than by this check.
path_is_directory :: proc(path: string) -> bool {
	_, is_dir := path_exists(path)
	return is_dir
}

file_close :: proc(fv: ^File_View) {
	if fv.bytes != nil {delete(fv.bytes)}
	fv^ = {}
}

// --- spawning another copy of ourselves ------------------------------------
//
// Used by the tab tear-off (ui_tabs.odin): dragging a tab out of the window opens
// it in a window of its own, and a window of its own means a second PROCESS,
// because Newtpad has exactly one window per process by construction (one Gfx,
// one swapchain, one message loop, one set of DPI-scaled globals).
//
// That is cheaper than it sounds and the reason is already in main.odin: the
// single-instance mutex makes the FIRST process the primary, and `primary` gates
// every session interaction there is -- restore, autosave, hot-exit save, crash
// binding. A second process therefore already runs a complete editor that simply
// does not touch the session store, which is the property that would otherwise
// have made two windows a data-loss problem.

// This executable's own path. The tear-off spawns THIS binary rather than looking
// one up by name: an installed copy, a build directory copy and a portable copy on
// a USB stick are all plausibly on the machine at once, and a torn-off tab must
// open in the same build the user is looking at.
@(optimization_mode = "favor_size")
exe_path :: #force_no_inline proc(allocator := context.temp_allocator) -> string {
	buf: [win.MAX_PATH_WIDE]u16
	n := win.GetModuleFileNameW(nil, &buf[0], u32(len(buf)))
	if n == 0 || int(n) >= len(buf) {return ""}
	s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), allocator)
	if err != nil {return ""}
	return s
}

// Start `exe` with `args`, detached: we do not wait for it and we do not keep its
// handles. Returns false if it could not be started at all, which the caller must
// treat as "the tab stays where it is" rather than closing it first and hoping.
//
// The command line is built with each argument QUOTED and internal quotes
// escaped, because the one argument that matters here is a file path and paths
// contain spaces. Windows has no argv: the child re-parses this string, so the
// quoting is the interface.
@(optimization_mode = "favor_size")
process_spawn :: proc(exe: string, args: []string) -> bool {
	if !base.program_path_ok(exe) {return false} // a bare name is looked up in the current folder too
	sb := strings.builder_make(context.temp_allocator)
	// argv[0] is the exe, quoted like the rest.
	quote :: proc(sb: ^strings.Builder, s: string) {
		strings.write_byte(sb, '"')
		for i in 0 ..< len(s) {
			if s[i] == '"' {strings.write_byte(sb, '\\')}
			strings.write_byte(sb, s[i])
		}
		strings.write_byte(sb, '"')
	}
	quote(&sb, exe)
	for a in args {
		strings.write_byte(&sb, ' ')
		quote(&sb, a)
	}
	si: win.STARTUPINFOW
	si.cb = size_of(si)
	pi: win.PROCESS_INFORMATION
	// The command line buffer must be WRITABLE -- CreateProcessW is documented to
	// be able to modify it in place -- so it is a wstring built here and owned by
	// the frame, never a literal.
	// Driven: REFUSED and recorded (events.process). The one caller is the tab
	// tear-off, whose child would need to be driven too (same namespace, no
	// activation, its own pipe) -- that is T6. Until then a driven tear-off is a
	// recorded no-op: tab_detach sees the spawn fail and leaves the tab where it is.
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Process, "process_spawn", strings.to_string(sb), "refused")
			return false
		}
	}
	cmd := win.utf8_to_wstring(strings.to_string(sb), context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("process_spawn") {return false}}
	ok := win.CreateProcessW(nil, cmd, nil, nil, win.BOOL(false), 0, nil, nil, &si, &pi)
	if !ok {return false}
	// Neither handle is wanted: this is a sibling, not a child we supervise, and
	// leaking them would keep a zombie process object alive after it exits.
	win.CloseHandle(pi.hProcess)
	win.CloseHandle(pi.hThread)
	return true
}

// Start `exe` with `args` and wait for it: the supervised counterpart of
// process_spawn, for the harness's second-process tests (a real other process is
// what a log rotator is, and the lock semantics being measured are per-handle).
//
// `ok` is true only when the child ran to completion inside `timeout_ms`, and
// then `exit_code` is its real exit code. On a timeout the child is KILLED and
// reaped before returning (ok = false), so a hung helper can never outlive the
// test that started it. Every path closes both handles.
//
// The child gets no console and no standard handles: its output is not this
// process's output, and interleaving it into a measurement's table would be
// worse than losing it. A helper reports through its exit code.
process_run_wait :: proc(exe: string, args: []string, timeout_ms: u32) -> (exit_code: u32, ok: bool) {
	if !base.program_path_ok(exe) {return} // process_spawn's rule
	si: win.STARTUPINFOW
	si.cb = size_of(si)
	si.dwFlags = win.STARTF_USESTDHANDLES // all three left nil: nothing inherited
	pi: win.PROCESS_INFORMATION
	cmd := win.utf8_to_wstring(cmdline_quote(exe, args), context.temp_allocator)
	// Driven: refused like process_spawn. Only the harness's own modes call this,
	// never the frame loop, so this is belt-and-braces.
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Process, "process_run_wait", cmdline_quote(exe, args), "refused")
			return
		}
		if drive_trip("process_run_wait") {return}
	}
	if !win.CreateProcessW(nil, cmd, nil, nil, win.BOOL(false), win.CREATE_NO_WINDOW, nil, nil, &si, &pi) {
		return
	}
	win.CloseHandle(pi.hThread)
	defer win.CloseHandle(pi.hProcess)

	if win.WaitForSingleObject(pi.hProcess, win.DWORD(timeout_ms)) != win.WAIT_OBJECT_0 {
		// Timed out (or the wait itself failed): kill, then wait for the kill to
		// land, so the caller can rely on the child being gone -- its handles on
		// the files under test included -- when this returns.
		win.TerminateProcess(pi.hProcess, PROCESS_KILLED_CODE)
		win.WaitForSingleObject(pi.hProcess, 10_000)
		return PROCESS_KILLED_CODE, false
	}
	code: win.DWORD
	if !win.GetExitCodeProcess(pi.hProcess, &code) {return}
	return u32(code), true
}

// The exit code process_run_wait hands a child it had to kill. Bit 29 set marks
// it application-defined, so it cannot collide with a Win32 error code.
PROCESS_KILLED_CODE :: u32(0x2000_DEAD)

// One CreateProcessW command line, quoted by the rules CommandLineToArgvW and the
// C runtime parse it back with: backslashes are literal EXCEPT in a run that
// precedes a quote, where they are doubled -- including the run before the
// closing quote, which is what a directory path ending in `\` needs.
// (process_spawn's simpler quoting gets that last case wrong; it is only ever
// handed file paths, which do not end in a separator.)
@(private)
cmdline_quote :: proc(exe: string, args: []string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	one :: proc(sb: ^strings.Builder, s: string) {
		strings.write_byte(sb, '"')
		slashes := 0
		for i in 0 ..< len(s) {
			c := s[i]
			if c == '\\' {
				slashes += 1
				continue
			}
			if c == '"' {
				for _ in 0 ..< slashes * 2 + 1 {strings.write_byte(sb, '\\')}
			} else {
				for _ in 0 ..< slashes {strings.write_byte(sb, '\\')}
			}
			slashes = 0
			strings.write_byte(sb, c)
		}
		for _ in 0 ..< slashes * 2 {strings.write_byte(sb, '\\')}
		strings.write_byte(sb, '"')
	}
	one(&sb, exe)
	for a in args {
		strings.write_byte(&sb, ' ')
		one(&sb, a)
	}
	return strings.to_string(sb)
}

// Today's date on the PC's LOCAL calendar (year, month, day): the license
// reminder's "once a day" ends at the user's midnight, not at UTC midnight.
// Falls back to the UTC date if the conversion fails.
local_date :: proc() -> [3]int {
	ft: win.FILETIME
	win.GetSystemTimeAsFileTime(&ft)
	utc, loc: win.SYSTEMTIME
	if !win.FileTimeToSystemTime(&ft, &utc) {return {}}
	if !win.SystemTimeToTzSpecificLocalTime(nil, &utc, &loc) {loc = utc}
	return {int(loc.year), int(loc.month), int(loc.day)}
}
