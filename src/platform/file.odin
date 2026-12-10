// Layer: platform — read-only file access honoring the locked buffer decision:
// copy small files into private memory (crash-immune), memory-map large ones
// (instant open, ~0 private memory). Always share-everything so we never lock
// the user's file (delete + rename verified to work while mapped; see bench/).
package platform

import "core:fmt"
import "core:strings"
import win "core:sys/windows"

// Not in core:sys/windows; hand-declared.
foreign import kernel32_fs "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32_fs {
	GetDriveTypeW :: proc(lpRootPathName: win.wstring) -> u32 ---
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

FILE_MMAP_THRESHOLD :: 16 * 1024 * 1024 // copy below, mmap above

// Mirrors program/test_modes.odin's NEWTPAD_TESTS -- same name, same default,
// so one -define:NEWTPAD_TESTS=... on the odin build command line gates both
// packages' test-only scaffolding together. Needed on this side for
// shell_reveal's call counter and message_error's headless-silence flag: the
// platform half of the program/links.odin link_follow seam test (see
// link_stat_count in links.odin for the sibling that lives on that side).
NEWTPAD_TESTS :: #config(NEWTPAD_TESTS, ODIN_DEBUG)

// Live, uncached GetDriveTypeW for one letter. Microsoft does not document that
// this call never touches the volume -- only that it reads the type Windows
// already recorded for the mount -- so treat it as fast-in-practice, not as a
// guaranteed-local call; nothing here depends on it being instant, only on it
// being current.
@(private = "file")
get_drive_type :: proc(letter: u8) -> u32 {
	up := letter
	if up >= 'a' && up <= 'z' {up -= 32}
	if up < 'A' || up > 'Z' {return 0}
	// No wide_path here: the argument is the three-character volume root, which
	// can never approach MAX_PATH, and GetDriveTypeW wants a plain root anyway.
	root := [4]u16{u16(up), u16(':'), u16('\\'), 0} // "C:\"
	return GetDriveTypeW(win.wstring(raw_data(root[:])))
}

// Volume type per drive letter, answered once and kept for the process lifetime.
//
// This cache feeds ONLY path_is_local's link-safety judgment below, where a
// stale answer costs at most one skipped (or one over-eager) decoration -- never
// a data-safety decision. It is NOT used by the mmap-vs-copy choice in
// file_open_readonly, which calls get_drive_type live instead: a drive letter
// that was a local fixed volume when first asked and is later ejected and
// `net use`'d to the same letter (or vice versa) must be seen immediately there,
// because a stale "fixed" would both bypass the UI-thread stat guard AND mmap a
// file over SMB -- which the CAUTION comment on the mapping path below forbids
// outright. The trade this cache still makes, for the link guard alone, is that
// such a re-mapping is not noticed there until restart.
//
// 0 is DRIVE_UNKNOWN, which is also the zero value, so an unknown answer is simply
// re-asked. It is folded into "not safe to treat as local" wherever it is read.
@(private = "file")
drive_type_cache: [26]u32

@(private = "file")
drive_type_cached :: proc(letter: u8) -> u32 {
	up := letter
	if up >= 'a' && up <= 'z' {up -= 32}
	if up < 'A' || up > 'Z' {return 0}
	i := int(up - 'A')
	if drive_type_cache[i] == 0 {
		drive_type_cache[i] = get_drive_type(up)
	}
	return drive_type_cache[i]
}

// mmap only on a local fixed drive, using a LIVE volume-type call (see the
// comment on drive_type_cache -- this must never read the cache). Drive-letter
// paths are checked by volume type; UNC / relative paths are treated as
// non-fixed (copy, crash-safe).
@(private = "file")
drive_is_fixed_live :: proc(path: string) -> bool {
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
	bytes:  []u8, // the file's bytes (mapped or copied); empty for a 0-byte file
	hmap:   win.HANDLE,
	view:   rawptr,
	mapped: bool,
	// The file as it was BEFORE any byte of it was read (audit 06-03): taken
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

// How often a small-file read is retried when the file changes underneath it.
@(private = "file")
SNAPSHOT_TRIES :: 3

file_open_readonly :: proc(path: string) -> (fv: File_View, ok: bool) {
	// One share-everything handle for the stamp AND the read (audit 06-07: the
	// copy path used core:os's open, whose share mode has no FILE_SHARE_DELETE,
	// so a logger's rename or delete failed for the length of every read).
	// wide_path makes the \\?\ decision here, so no registry opt-in is needed.
	for _ in 0 ..< SNAPSHOT_TRIES {
		// ok implies s0.ok, and on !ok there is no handle to close (file_reader_open
		// closes one whose stamp failed). Every return below closes `r` itself.
		r, s0, rok := file_reader_open(path)
		if !rok {return}
		n := int(s0.size)
		if n == 0 {
			file_reader_close(&r)
			fv.stamp = s0
			return fv, true // empty file: bytes = nil
		}

		// Copy (crash-immune) unless the file is large AND on a local fixed drive.
		// mmap'd pages on a network/removable volume fault - and block the faulting
		// thread for the SMB timeout - if the media drops; copying avoids that. Live
		// call, deliberately not the link guard's cache above: this decision governs
		// whether a fault can block the UI thread, so a stale answer here is a data-
		// safety bug, not a missed optimisation.
		if n < FILE_MMAP_THRESHOLD || !drive_is_fixed_live(path) {
			data, st, sok := reader_snapshot(&r, context.allocator)
			file_reader_close(&r)
			if !sok {return}
			fv.bytes = data
			fv.stamp = st
			return fv, true
		}

		// Large: memory-map, share everything, then close the file handle.
		//
		// CAUTION: a mapping is NOT free of consequences for other programs. While a
		// user-mapped section is open, Windows fails truncation and CREATE_ALWAYS
		// rewrites of that file with ERROR_USER_MAPPED_FILE (1224) regardless of the
		// sharing mode requested here (06-platform's matrix). A service rotating a
		// log therefore cannot roll it while we hold the mapping. The block-read
		// spec (docs/superpowers/specs/2026-12-09-block-read-source-design.md) is
		// the fix; until it lands, the document layer detaches to a private copy as
		// soon as it detects the file changing (see doc_detach_mapping).
		//
		// S0 (above) is taken before the section exists, which is "before the read"
		// for a mapping: the bytes are read lazily, later. The second stamp below
		// is after it, and from then on the file cannot shrink (1224), so a file
		// that is at least as large as S0 then really does back every byte of
		// [0, n). One that shrank in between is retried.
		when NEWTPAD_TESTS {if file_read_hook != nil {file_read_hook()}}
		hmap := win.CreateFileMappingW(r.h, nil, win.PAGE_READONLY, 0, 0, nil)
		if hmap == nil {
			file_reader_close(&r)
			return
		}
		s1 := file_reader_stamp(&r)
		if !s1.ok || s1.size < s0.size || !file_stamp_same_file(s0, s1) {
			win.CloseHandle(hmap)
			file_reader_close(&r)
			continue
		}
		view := win.MapViewOfFile(hmap, win.FILE_MAP_READ, 0, 0, 0)
		file_reader_close(&r)
		if view == nil {
			win.CloseHandle(hmap)
			return
		}
		fv.hmap = hmap
		fv.view = view
		fv.bytes = (cast([^]u8)view)[:n]
		fv.mapped = true
		fv.stamp = s0
		return fv, true
	}
	return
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
	// same path, which size and mtime alone can mistake for the old one grown
	// (audit 06-01).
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
file_stamp_same :: proc(a, b: File_Stamp) -> bool {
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
// MEASURED (HANDOFF §6dj, `stamplockprobe`): a second process renaming a file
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
// change (audit 06-05, the detection half; saving through a link is a separate,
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
//   main.odin the tear-off receiver -- beside the open of a handed-over dirty tab
// and file_stamp_id's two (below). doc_open and doc_reload_forced used to be on
// this list; they adopt the stamp the read itself took now (File_View.stamp),
// which is also the 06-03 fix. A NEW UI-thread caller is not covered by that
// argument, and there is no bounded or off-thread stat helper in the tree to
// reach for instead.
file_stamp :: proc(path: string) -> File_Stamp {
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
// the read of its backup.
when NEWTPAD_TESTS {
	// How many times file_stamp_id has opened a handle: diskstamptest asserts the
	// watcher's poll of an unchanged file adds none. Not atomic -- the tests that
	// read it run no watcher thread.
	stamp_id_opens: int
}

file_stamp_id :: proc(path: string) -> File_Stamp {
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

// A file opened for reading, share-everything, for as long as one operation
// needs it and no longer. The stamp, every read and the stamp after all go
// through the same handle, so they describe the same file object even if
// another program renames a different file over the path meanwhile.
File_Reader :: struct {
	h: win.HANDLE,
}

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
// means the file ended there (or the read failed).
file_reader_read :: proc(r: ^File_Reader, off: i64, dst: []u8) -> int {
	if r.h == nil || len(dst) == 0 {return 0}
	// SetFilePointerEx, not SetFilePointer: see file_read_range on 4 GB - 1.
	if !win.SetFilePointerEx(r.h, win.LARGE_INTEGER(off), nil, win.FILE_BEGIN) {return 0}
	total := 0
	for total < len(dst) {
		want := min(len(dst) - total, 1 << 30)
		got: win.DWORD
		if !win.ReadFile(r.h, raw_data(dst[total:]), win.DWORD(want), &got, nil) || got == 0 {break}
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
// again rather than trust them.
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
		buf := make([]u8, int(s0.size), allocator)
		n := file_reader_read(r, 0, buf)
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
// crash mid-write never corrupts the original. Never holds `path` open. Works
// even when the original is memory-mapped (delete+rename succeed; see bench/).
// (This header had drifted up the file and was sitting above File_Stamp, which
// it says nothing true about.)
// Read a whole file, through the long-path form.
//
// core:os's read_entire_file goes through _fix_long_path, which returns the path
// UNCHANGED unless the HKLM LongPathsEnabled opt-in is set -- the registry
// dependency CLAUDE.md forbids relying on, and one that does nothing at all
// without the longPathAware manifest entry this app deliberately does not ship.
// Every program-layer read that used it therefore had a silent 260-character
// ceiling. Reachable in practice: NEWTPAD_SESSION_DIR relocates the whole store,
// so a long override lost the session, the settings, the keymap and the log --
// each without saying anything.
file_read_all :: proc(path: string, allocator := context.allocator) -> ([]u8, bool) {
	st := file_stamp(path)
	if !st.ok {return nil, false}
	if st.size == 0 {return make([]u8, 0, allocator), true}
	return file_read_range(path, 0, int(st.size), allocator)
}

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
	tmp: string, // heap; the ".newtpad~" temp path
	dst: string, // heap; the final path
}

atomic_write_begin :: proc(path: string) -> (aw: Atomic_Write, ok: bool) {
	tmp := strings.concatenate({path, ".newtpad~"}) // heap: outlives this call
	// wide_path on `tmp`, not on `path`: the prefix is a property of the string
	// handed to the syscall, and the suffix is nine characters longer than the
	// target. So the temp is thresholded on its own length and crosses the
	// threshold nine characters before the target does — which is what leaves a
	// 239-247 character save with a prefixed temp beside a plain destination.
	// atomic_write_commit hands ReplaceFileW one of each; longpathtest's
	// mixed-pair row is what says Win32 accepts that.
	wtmp := wide_path(tmp)
	h := win.CreateFileW(wtmp, win.GENERIC_WRITE, 0, nil, win.CREATE_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win.INVALID_HANDLE_VALUE {
		delete(tmp)
		return {}, false
	}
	return Atomic_Write{h = h, tmp = tmp, dst = strings.clone(path)}, true
}

// Write one chunk; false on any write failure (disk full). Caller then aborts.
atomic_write :: proc(aw: ^Atomic_Write, data: []u8) -> bool {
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
atomic_write_free :: proc(aw: ^Atomic_Write) {
	delete(aw.tmp)
	delete(aw.dst)
	aw^ = {}
}

// Flush for durability (a rename committing while the bytes are still in cache
// would leave a zero-length file after a power loss, with the original already
// gone), then replace the target. ReplaceFileW keeps the original's ACLs,
// attributes, creation time and alternate data streams (Zone.Identifier); it
// needs the target to exist, so a first save falls through to the rename.
// ReplaceFileW as a named operation. Extracted so the long-path round-trip can
// ask it directly whether it accepts an extended-length path: atomic_write_commit
// silently falls back to MoveFileExW when it fails, which would hide the answer
// behind a save that still succeeded — with the ACLs and alternate data streams
// quietly gone.
file_replace :: proc(dst, src: string) -> bool {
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

when NEWTPAD_TESTS {
	// Fault injection for the commit: called before each ReplaceFileW ("replace")
	// and MoveFileExW ("move") attempt, `attempt` counting from 0. A non-zero
	// return is taken as that call failing with that Win32 error, and the real
	// call is not made. nil outside the test that sets it.
	atomic_commit_fault: proc(step: string, attempt: int) -> u32
	// How many attempts the last commit made at each step, for the same test.
	atomic_commit_attempts: [2]int
}

@(private = "file")
commit_retryable :: proc(e: u32) -> bool {
	return e == u32(win.ERROR_SHARING_VIOLATION) || e == u32(win.ERROR_ACCESS_DENIED) || e == 1175 || e == 1176
}

atomic_write_commit :: proc(aw: ^Atomic_Write) -> Write_Error {
	win.FlushFileBuffers(aw.h)
	win.CloseHandle(aw.h)
	wtmp := wide_path(aw.tmp)
	wdst := wide_path(aw.dst)
	defer atomic_write_free(aw)
	when NEWTPAD_TESTS {atomic_commit_attempts = {}}
	// One step, retried: true on success, else the last error.
	attempt :: proc(step: string, wdst, wtmp: win.wstring, dst, tmp: string) -> (ok: bool) {
		for i := 0;; i += 1 {
			e: u32
			injected := false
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
					if file_replace(dst, tmp) {return true}
				} else if win.MoveFileExW(wtmp, wdst, win.MOVEFILE_REPLACE_EXISTING | win.MOVEFILE_WRITE_THROUGH) {
					return true
				}
				e = u32(win.GetLastError())
			}
			if i >= len(COMMIT_RETRY_MS) || !commit_retryable(e) {return false}
			win.Sleep(COMMIT_RETRY_MS[i])
		}
	}
	if win.GetFileAttributesW(wdst) != win.INVALID_FILE_ATTRIBUTES {
		if attempt("replace", wdst, wtmp, aw.dst, aw.tmp) {
			return .None
		}
	}
	if !attempt("move", wdst, wtmp, aw.dst, aw.tmp) {
		win.DeleteFileW(wtmp)
		return .Replace
	}
	return .None
}

atomic_write_abort :: proc(aw: ^Atomic_Write) {
	win.CloseHandle(aw.h)
	win.DeleteFileW(wide_path(aw.tmp))
	atomic_write_free(aw)
}

// As file_write_atomic, but says why it failed. Now a thin wrapper over the
// streaming API (one chunk). The replace step fails with ERROR_ACCESS_DENIED
// whenever another process holds the target open — the normal state of a log a
// service is writing, i.e. exactly the file a user is most likely to be editing.
file_write_atomic_err :: proc(path: string, data: []u8) -> Write_Error {
	aw, ok := atomic_write_begin(path)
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
// path (heap-allocated) or ok=false if cancelled.
file_save_dialog :: proc(owner: win.HWND) -> (path: string, ok: bool) {
	// Driven: the dialog oracle answers (drive.odin); nothing is shown.
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, p := drive_dialog_answer(.Save_File, "Save As")
			return p, ans == "ok" && p != ""
		}
	}
	buf: [520]u16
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
// it) or ok=false if cancelled. The file must exist (OFN_FILEMUSTEXIST).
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

// Not all in core:sys/windows; hand-declared constants for MessageBoxW.
@(private = "file")
MB_YESNOCANCEL :: 0x00000003
@(private = "file")
MB_ICONWARNING :: 0x00000030
@(private = "file")
ID_YES :: 6
@(private = "file")
ID_NO :: 7
@(private = "file")
MB_YESNO :: 0x00000004
@(private = "file")
MB_DEFBUTTON2 :: 0x00000100 // second button is default: Cancel, not the destructive one
@(private = "file")
MB_ICONQUESTION :: 0x00000020

Save_Choice :: enum {
	Save,
	Discard,
	Cancel,
}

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
}

// Ask whether to save changes to `name` before closing. Yes/No/Cancel.
// Report a failure the user must know about. Release builds are -subsystem:windows,
// so anything printed to stderr is discarded — a failed save reported that way is
// indistinguishable from a successful one.
message_error :: proc(owner: win.HWND, text: string) {
	when NEWTPAD_TESTS {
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
	// The document's own original could not be read back while the save
	// streamed it (a mapped page faulted: the file was truncated, went offline,
	// or failed to decompress), so what would have been written holds zeros.
	// The temp is abandoned BEFORE the commit and the target is untouched
	// (audit 06-06).
	Source_Changed,
}

write_error_text :: proc(e: Write_Error, path: string) -> string {
	switch e {
	case .Create_Temp:
		return strings.concatenate({"Could not create a temporary file next to\n", path, "\n\nCheck permissions on that folder."}, context.temp_allocator)
	case .Write:
		return strings.concatenate({"Could not write all data to\n", path, "\n\nThe disk may be full."}, context.temp_allocator)
	case .Replace:
		return strings.concatenate({"Could not replace\n", path, "\n\nAnother program may have the file open. Your changes have NOT been saved."}, context.temp_allocator)
	case .Source_Changed:
		return strings.concatenate({"The original file changed on disk while saving\n", path, "\n\nNothing was written; use Save As."}, context.temp_allocator)
	case .None:
		return ""
	}
	return ""
}

// A plain Yes/No question with nothing destructive behind either answer, so Yes
// is the default button (unlike confirm_reopen, where a mis-aimed Enter costs
// unsaved work). The caller supplies the whole text; this only owns the framing.
confirm_question :: proc(owner: win.HWND, text: string) -> bool {
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, _ := drive_dialog_answer(.Confirm_Question, text)
			return ans == "yes"
		}
	}
	wmsg := win.utf8_to_wstring(text, context.temp_allocator)
	wcap := win.utf8_to_wstring("Newtpad", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("confirm_question") {return false}}
	return win.MessageBoxW(owner, wmsg, wcap, MB_YESNO | MB_ICONQUESTION) == ID_YES
}

confirm_discard :: proc(owner: win.HWND, name: string) -> Save_Choice {
	msg := strings.concatenate({"Save changes to ", name, "?"}, context.temp_allocator)
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, _ := drive_dialog_answer(.Confirm_Discard, msg)
			switch ans {
			case "save":
				return .Save
			case "discard":
				return .Discard
			}
			return .Cancel
		}
	}
	wmsg := win.utf8_to_wstring(msg, context.temp_allocator)
	wcap := win.utf8_to_wstring("Newtpad", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("confirm_discard") {return .Cancel}}
	switch win.MessageBoxW(owner, wmsg, wcap, MB_YESNOCANCEL | MB_ICONWARNING) {
	case ID_YES:
		return .Save
	case ID_NO:
		return .Discard
	}
	return .Cancel
}

// Re-reading the file under a different encoding throws the buffer away. Asked
// only when there is something to lose; No is the default button, because a
// mis-aimed Enter on this dialog destroys unsaved work.
confirm_reopen :: proc(owner: win.HWND, name, enc: string) -> bool {
	msg := strings.concatenate(
		{
			"Reopen ",
			name,
			" as ",
			enc,
			"?\n\nIt will be re-read from disk and your unsaved changes will be lost.",
		},
		context.temp_allocator,
	)
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, _ := drive_dialog_answer(.Confirm_Reopen, msg)
			return ans == "yes"
		}
	}
	wmsg := win.utf8_to_wstring(msg, context.temp_allocator)
	wcap := win.utf8_to_wstring("Newtpad", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("confirm_reopen") {return false}}
	return win.MessageBoxW(owner, wmsg, wcap, MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2) == ID_YES
}

Encoding_Choice :: enum {
	Save_As_UTF8,
	Save_Anyway,
	Cancel,
}

// The file's encoding cannot represent something the user typed. Offer the
// lossless option first: saving as UTF-8 keeps the text, and the alternative
// destroys it. Notepad prompts here too rather than silently substituting.
confirm_lossy_encoding :: proc(owner: win.HWND, name, enc: string, lost: int) -> Encoding_Choice {
	count := fmt.tprintf("%d", lost)
	msg := strings.concatenate(
		{
			name,
			" is ",
			enc,
			", which cannot represent ",
			count,
			" character(s) in it.\n\nSave as UTF-8 instead to keep them?\n\n",
			"Yes  - save as UTF-8 (nothing is lost)\n",
			"No   - save as ",
			enc,
			" anyway (those characters become '?')\n",
			"Cancel - do not save",
		},
		context.temp_allocator,
	)
	when NEWTPAD_TESTS {
		if g_drive.on {
			ans, _ := drive_dialog_answer(.Confirm_Lossy_Encoding, msg)
			switch ans {
			case "utf8":
				return .Save_As_UTF8
			case "anyway":
				return .Save_Anyway
			}
			return .Cancel
		}
	}
	wmsg := win.utf8_to_wstring(msg, context.temp_allocator)
	wcap := win.utf8_to_wstring("Newtpad", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("confirm_lossy_encoding") {return .Cancel}}
	switch win.MessageBoxW(owner, wmsg, wcap, MB_YESNOCANCEL | MB_ICONWARNING) {
	case ID_YES:
		return .Save_As_UTF8
	case ID_NO:
		return .Save_Anyway
	}
	return .Cancel
}

// --- opening things the user clicked ---------------------------------------
//
// The rule: never hand an arbitrary string to ShellExecute. Text the user is
// reading may have been written by anyone -- a build log, a downloaded file, a
// pasted stack trace -- so a link in it is untrusted input.

// URL schemes allowed to reach the shell. A whitelist, because a blacklist
// fails open: search-ms:, ms-msdt: (Follina), ms-officecmd: and friends are
// delivered exactly this way, and the list of dangerous handlers grows.
@(private = "file")
URL_SCHEMES := [?]string{"http://", "https://", "mailto:"}

// True if `s` is a URL we are willing to open. file:// is deliberately absent:
// it is a path, and paths go through the classify-and-reveal path below.
url_is_openable :: proc(s: string) -> bool {
	for scheme in URL_SCHEMES {
		if len(s) > len(scheme) && strings.equal_fold(s[:len(scheme)], scheme) {
			return true
		}
	}
	return false
}

// Hand a URL to the default browser. Refuses anything not whitelisted, so a
// caller that forgets to check cannot open a handler URL by accident.
shell_open_url :: proc(url: string) -> bool {
	if !url_is_openable(url) {
		return false
	}
	// Driven: recorded (events.shell), no browser. After the whitelist, so a
	// driven run still sees a refused scheme refused.
	when NEWTPAD_TESTS {
		if g_drive.on {
			drive_event(.Shell, "open_url", url, "recorded")
			return true
		}
	}
	// NOT wide_path: this is a URL, not a path, and ShellExecuteW rejects \\?\
	// outright. Prefixing here would be a regression, not a fix.
	wurl := win.utf8_to_wstring(url, context.temp_allocator)
	wop := win.utf8_to_wstring("open", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("shell_open_url") {return false}}
	r := win.ShellExecuteW(nil, wop, wurl, nil, nil, win.SW_SHOWNORMAL)
	return uintptr(rawptr(r)) > 32 // ShellExecute's documented success threshold
}

// The /select,"path" argument for revealing `path` in Explorer, quoted so a
// comma or space in the name (an %APPDATA% under a Windows user name with a
// space, for instance) doesn't truncate it or get split into extra arguments.
// Pure and allocator-parameterized so a test can assert on its output without
// touching ShellExecuteW.
//
// SECURITY: plain concatenation, no escaping of `path` itself. Safe only
// because `path` cannot contain a `"` -- not because this proc guarantees it.
// The one caller that matters, link_follow's bare-reveal branch in
// program/links.odin (see the SECURITY NOTE there), builds `path` from a
// scanned link token, and program/links.odin's is_delim treats `"` as a token
// boundary, so a token can never carry one through to here. That dependency
// lives in is_delim, not in this proc -- a future change there that lets a
// path token contain a `"` (to support quoted paths with spaces, say) turns
// this concatenation into argument injection with no warning at this end.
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
	// Every call shell_reveal has received, for the tests. Mirrors
	// link_stat_count in program/links.odin: the claim under test is
	// "link_follow's bare-reveal branch actually reached shell_reveal", and
	// that can't be read off ShellExecuteW's own return value, which succeeds
	// or fails for reasons unrelated to whether this proc was even called.
	// Test-only scaffolding, gated behind the same NEWTPAD_TESTS the rest of
	// the headless harness uses, so it costs nothing (not even the `int`) in
	// a release build.
	shell_reveal_count: int
	// When set, shell_reveal counts the call but does not hand it to
	// ShellExecuteW -- a headless run has nobody to close the Explorer window
	// a real call would pop. Off by default, so an interactive debug-build
	// session still reveals for real; a headless caller opts in explicitly.
	shell_reveal_silent: bool
	shell_reveal_set_silent :: proc(v: bool) {shell_reveal_silent = v}
}

// Select `path` in Explorer rather than opening it. This is what a non-text
// file gets: the user sees where it is and decides what to do, and nothing we
// did executed it.
shell_reveal :: proc(path: string) -> bool {
	when NEWTPAD_TESTS {
		shell_reveal_count += 1
		if g_drive.on {
			drive_event(.Shell, "reveal", path, "recorded")
			return true
		}
		if shell_reveal_silent {return true}
	}
	arg := explorer_select_arg(path)
	// NOT wide_path: `arg` is an Explorer command line, and the path inside it is
	// handed to another process. explorer.exe does not accept \\?\, so a long path
	// simply cannot be revealed — that is a shell limitation, not one we can fix by
	// prefixing, and prefixing would break the short paths that work today.
	warg := win.utf8_to_wstring(arg, context.temp_allocator)
	wexe := win.utf8_to_wstring("explorer.exe", context.temp_allocator)
	wop := win.utf8_to_wstring("open", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("shell_reveal") {return false}}
	r := win.ShellExecuteW(nil, wop, wexe, warg, nil, win.SW_SHOWNORMAL)
	return uintptr(rawptr(r)) > 32
}

// Open a directory in Explorer. Refuses anything that is not an existing
// directory: file.odin's rule is that nothing arbitrary reaches ShellExecuteW,
// and while the only caller builds its path from session_dir rather than from
// document text, a guard that lives in the helper is one a future caller cannot
// forget.
shell_open_folder :: proc(path: string) -> bool {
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
	arg := explorer_folder_arg(path)
	// NOT wide_path, same reason as shell_reveal: inter-process, and explorer.exe
	// rejects \\?\. (The path_exists guard above *is* long-path aware, so the
	// refusal a long path gets here is Explorer's, not a stat that failed.)
	warg := win.utf8_to_wstring(arg, context.temp_allocator)
	wexe := win.utf8_to_wstring("explorer.exe", context.temp_allocator)
	wop := win.utf8_to_wstring("open", context.temp_allocator)
	when NEWTPAD_TESTS {if drive_trip("shell_open_folder") {return false}}
	r := win.ShellExecuteW(nil, wop, wexe, warg, nil, win.SW_SHOWNORMAL)
	return uintptr(rawptr(r)) > 32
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
	if fv.mapped {
		if fv.view != nil {win.UnmapViewOfFile(fv.view)}
		if fv.hmap != nil {win.CloseHandle(fv.hmap)}
	} else if fv.bytes != nil {
		delete(fv.bytes)
	}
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
exe_path :: proc(allocator := context.temp_allocator) -> string {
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
process_spawn :: proc(exe: string, args: []string) -> bool {
	if exe == "" {return false}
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
	if exe == "" {return}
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
@(private = "file")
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
