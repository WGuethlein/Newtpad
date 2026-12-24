// Layer: platform -- a large file read in blocks on demand, with no mapping and
// no handle held while idle (block-read spec, the design notes, section 2, Amendment 1 and Amendment 2).
//
// Every UTF-8 file of FILE_SOURCE_THRESHOLD or more on a local fixed NTFS/ReFS
// volume is opened through this (doc_open, since the spec's T8, the project notes);
// everything else is a private copy (file_open_readonly). Nothing maps a file.
//
// WHAT IT PROMISES
//   - Reads never fault and never serve a byte of a different version of the
//     file at an old offset. A change it can see makes the source HARD (Changed
//     or Io_Error): the bytes of that read are discarded, the read comes back
//     short, and the source never asks the disk again. Blocks it cached before
//     are still served (they are the old version, which is what the buffer was
//     built from); everything else is short. The piece tree turns a short read
//     into zeros plus pt.fault, which is the event the document already handles.
//   - "Never lock the user's file." A plain share-read|write|delete handle
//     blocks no truncate, overwrite, append or delete, but it DOES make another
//     program's rename-over (MoveFileExW REPLACE_EXISTING, every atomic save)
//     fail with error 5 for as long as it is open -- measured by `lockprobe`,
//     Amendment 1. So no handle is kept while idle: the file is opened on the
//     first disk read of a burst and closed FILE_SOURCE_IDLE_MS after the last
//     one. A cache hit opens nothing.
//   - SLICED HOLDS (Amendment 2c). A background job (index, search, pin) takes a
//     hold so it is not reopened per block, but a held handle is closed once it
//     has been open FILE_SOURCE_SLICE_MS and no read is in flight; the job's next
//     read reopens it. So a job of any length leaves another program's
//     rename-over a gap every slice, and each reopen repeats the identity check.
//   - REOPEN BY IDENTITY (Amendment 2a). Every reopen is OpenFileById with the
//     volume + 128-bit file ID recorded at file_source_open (the volume root is
//     opened as the hint only for the call). A file another program RENAMES
//     stays readable; a file that was deleted, or replaced by a rename-over or
//     ReplaceFileW, cannot be reopened and the source goes hard. Then the size
//     must still cover skip + len. A volume that gives no file ID is refused at
//     file_source_open: identity could not be proved.
//   - STRIDE HASHES (T6). Every cache fill, and every fully covered 64 KB stride
//     of a stream read, is compared with the hash the index worker published
//     for that stride (when it has). This is what catches a same-ID rewrite that
//     keeps the file at least as large, which size and mtime report as Grown.
//     Since T8 the index worker counts lines first and publishes the hashes in a
//     second pass after `done` (doc.odin index_hash_pass), so the count is not
//     slowed by hashing. The window that remains: a stride not yet hashed,
//     changed in place, read before the hash pass reaches it (spec, now
//     lasting until the pass, not the count, reaches the stride). A growth that
//     arrives before the pass is done waits for it (doc_hashes_pending).
//   - A TRANSIENT sharing violation on reopen (error 32/33: another program
//     holds the file share-none for a moment) is retried briefly and then the
//     read is refused WITHOUT going hard: the next read tries again.
//
// THE PIN. A document with unsaved edits must not depend on
// bytes another program can change, so file_source_pin_start copies the source
// into a private spool file (DELETE_ON_CLOSE, so a crash cleans it up) on a
// worker, with every read checked as above. When the copy is complete the
// backend is swapped atomically: from then on every read is a positioned read of
// the spool, the original is never opened again, and its handle is retired
// (closed as soon as no read is using it). A copy that sees the source change
// fails, and the document decides what that means (src_damaged).
//
// THREADS
//   - The block cache is the OWNER thread's (the thread that opened the source:
//     the main thread, which opens documents). No lock: nothing else touches it.
//     Debug builds check the thread on every cached read.
//   - Workers read with `stream` set: straight into their own buffers, never
//     through the cache. A read of at least base.SRC_BULK on the cached path is
//     treated as a stream read too (save, pt_collect, sort...), so bulk reads do
//     not flush the viewport's blocks.
//   - The handle is shared. `lock` (an SRWLOCK) guards only the handle's
//     lifetime -- open, close, the user and hold counts, the idle timer -- and is
//     NEVER held across a read or an open (srctest proves it with a read that
//     stalls inside the I/O). The handle is opened with FILE_FLAG_OVERLAPPED and
//     every read is positioned, so a main-thread miss does not queue behind a
//     worker's large read on the file object's lock.
//
// THE IDLE CLOSE is a threadpool timer, not a main-thread tick. The frame loop
// blocks in GetMessage while the editor is idle, so a tick would stop exactly
// when a log rotator is most likely to run: the last read before the user walks
// away would keep the handle open until the next input. The timer fires on a
// pool thread whatever the main thread is doing, and takes the lock only to
// check the counts and close.
package platform

import "base:intrinsics"
import "base:runtime"
import "core:thread"
import "core:time"
import "core:strings"
import win "core:sys/windows"
import base "src:base"

foreign import kernel32_src "system:Kernel32.lib"
@(private = "file")
Tp_Timer_Callback :: #type proc "system" (instance: rawptr, ctx: rawptr, timer: rawptr)

// FILE_ID_DESCRIPTOR: dwSize, a FILE_ID_TYPE, then a union whose widest member
// (FILE_ID_128) is 16 bytes at offset 8 -- 24 bytes in all.
@(private = "file")
File_Id_Descriptor :: struct {
	size: win.DWORD,
	kind: i32, // 0 FileIdType (64-bit), 2 ExtendedFileIdType (128-bit)
	id:   struct #raw_union {
		short: i64,
		long:  [16]u8,
	},
}
#assert(size_of(File_Id_Descriptor) == 24)

@(default_calling_convention = "system", private = "file")
foreign kernel32_src {
	CreateThreadpoolTimer :: proc(pfnti: Tp_Timer_Callback, pv: rawptr, pcbe: rawptr) -> rawptr ---
	SetThreadpoolTimer :: proc(pti: rawptr, pftDueTime: ^win.FILETIME, msPeriod: win.DWORD, msWindowLength: win.DWORD) ---
	WaitForThreadpoolTimerCallbacks :: proc(pti: rawptr, fCancelPendingCallbacks: win.BOOL) ---
	CloseThreadpoolTimer :: proc(pti: rawptr) ---
	OpenFileById :: proc(hVolumeHint: win.HANDLE, lpFileId: ^File_Id_Descriptor, dwDesiredAccess, dwShareMode: win.DWORD, lpSecurityAttributes: rawptr, dwFlagsAndAttributes: win.DWORD) -> win.HANDLE ---
	GetVolumePathNameW :: proc(lpszFileName: win.wstring, lpszVolumePathName: [^]u16, cchBufferLength: win.DWORD) -> win.BOOL ---
	GetVolumeInformationByHandleW :: proc(hFile: win.HANDLE, lpVolumeNameBuffer: [^]u16, nVolumeNameSize: win.DWORD, lpVolumeSerialNumber, lpMaximumComponentLength, lpFileSystemFlags: ^win.DWORD, lpFileSystemNameBuffer: [^]u16, nFileSystemNameSize: win.DWORD) -> win.BOOL ---
}

// Block reads only on a local NTFS or ReFS volume (owner's decision on spec /
// D8): a held handle on FAT/exFAT can block delete-then-recreate and "Safely
// remove", and a main-thread miss on a network volume can block for the SMB
// redirector timeout. Asked of the handle, so a junction or a mount point is
// judged by where the file really lives.
@(private = "file")
fs_supports_source :: proc(h: win.HANDLE) -> bool {
	name: [32]u16
	if !GetVolumeInformationByHandleW(h, nil, 0, nil, nil, nil, &name[0], len(name)) {return false}
	eq :: proc(w: []u16, s: string) -> bool {
		if len(w) < len(s) + 1 || w[len(s)] != 0 {return false}
		for c, i in transmute([]u8)s {if w[i] != u16(c) {return false}}
		return true
	}
	return eq(name[:], "NTFS") || eq(name[:], "ReFS")
}

// 64 KB x 128 = 8 MB per source at most, allocated slot by slot as they fill.
FILE_SOURCE_SLOTS :: 128
// How long after the last disk read the handle is closed. The spec's starting
// value, and Amendment 2(d) keeps it for every tab; measure before moving it (a
// shorter one reopens more on a slow scroll, a longer one widens the
// rename-over window after every burst).
FILE_SOURCE_IDLE_MS :: 250
// The longest a background job keeps one handle (Amendment 2c). Reopen cost on
// an unchanged warm file measured 77 / 127 / 1649 us (min / median / max), so
// this costs a job about 0.25%.
FILE_SOURCE_SLICE_MS :: 50
// A reopen refused by a sharing violation is retried after each of these.
@(private = "file")
OPEN_RETRY_MS := [3]u32{2, 5, 10}

// The pin copies in reads of this size; each is a whole number of strides, so
// every one is checked against the stride hashes.
FILE_SOURCE_PIN_CHUNK :: 1024 * 1024
// Free space the spool's volume must keep beyond the copy itself.
FILE_SOURCE_PIN_MARGIN :: 256 * 1024 * 1024

#assert(FILE_SOURCE_PIN_CHUNK % base.SRC_BLOCK == 0)

// Ok and Grown serve reads. Changed, Io_Error and Frozen refuse every disk
// read; Changed / Io_Error say why, and Frozen is what the owner moves it to
// once it has reacted (file_source_freeze). Ordered: `>= .Changed` is "hard".
Src_State :: enum u8 {
	Ok,
	Grown, // soft: the file is larger or newer, the prefix is assumed intact
	Changed, // hard: a different file at the path, or shorter than our length
	Io_Error, // hard: the file could not be opened or read
	Frozen, // hard, acknowledged by the owner
}

Pin_State :: enum u8 {
	None,
	Running,
	Done, // every read now comes from the private spool
	Failed, // see Pin_Fail
}

Pin_Fail :: enum u8 {
	None,
	No_Space, // refused before starting: the spool's volume is too full
	Spool, // the spool file could not be created
	Source_Changed, // the original changed (or could not be read) mid-copy
	Write, // writing the spool failed
	Canceled, // the document closed first
}

File_Source_Stats :: struct {
	hits, misses:  u64, // cached path, per block touched
	memo_hits:     u64, // ...of which answered by the one-entry memo
	backend_reads: u64, // reads issued to the file (fills and stream reads)
	opens, closes: u64, // handles opened and closed
	transient:     u64, // reopens refused by a sharing violation (not hard)
	hash_checks:   u64, // strides compared with a published hash
	spool_reads:   u64, // reads served by the spool after the pin
}

File_Source :: struct {
	wpath:      win.wstring, // heap; the path the first open used
	vol_root:   []u16, // heap, NUL-terminated; the volume hint for OpenFileById
	ident:      File_Stamp, // the file at file_source_open, or as it last grew: identity, size, mtime
	skip:       int, // leading bytes not part of the source (a BOM)
	len:        int, // ident.size - skip
	state:      u8, // Src_State, atomic
	fail_code:  u32, // the Windows error of the read that made it Io_Error, atomic
	fail_said:  bool, // file_source_failure_take gave it out (owner thread)

	// --- the handle: guarded by `lock`, which is never held across I/O ---
	lock:       win.SRWLOCK,
	h:          win.HANDLE, // nil while idle
	users:      int, // reads in flight on `h`
	holds:      int, // background jobs registered (file_source_hold)
	last_use:   time.Tick,
	opened_at:  time.Tick, // when `h` was opened: a held handle closes a slice later
	armed:      bool, // the idle timer is set
	closing:    bool,
	timer:      rawptr,
	idle_ms:    u32,
	slice_ms:   u32,
	events:     [dynamic]win.HANDLE, // free manual-reset events for overlapped reads

	// --- the block cache: owner thread only, no lock ---
	owner_tid:  u32,
	slot_blk:   [FILE_SOURCE_SLOTS]int, // block index held, -1 = empty
	slot_len:   [FILE_SOURCE_SLOTS]int, // bytes valid (the last block can be short)
	slot_tick:  [FILE_SOURCE_SLOTS]u64,
	slot_mem:   [FILE_SOURCE_SLOTS][]u8,
	tick:       u64,
	memo:       int, // the slot of the last block served, -1 = none

	// --- stride hashes: published by the index worker, read by every reader ---
	hashes:     base.Stride_Hashes,
	// The hash of the FIRST bytes any cache fill or scanner (index, pin) got for
	// each stride, set once by compare-and-swap (0 = none yet; a real 0 is stored
	// as 1). `hashes` can only be published in stride order, so a block the main
	// thread cached ahead of the index had no witness at all: a same-size change
	// to it was copied into the spool by the pin, and the buffer changed silently
	// when the cached block was evicted and refilled from the spool. Every later read of the stride -- a refill, the pin's copy, the index's
	// scan -- must agree with this one, or the source is hard.
	seen:       []u64, // atomic entries

	// --- the pin ---
	pin_state:  u8, // Pin_State, atomic
	pin_fail:   u8, // Pin_Fail, atomic
	pin_done:   i64, // bytes copied, atomic
	pin_cancel: bool, // atomic
	pinned:     bool, // atomic: the swap -- every read comes from `spool`
	spool:      win.HANDLE, // written by the pin worker; read-only once pinned
	pin_th:     ^thread.Thread,

	stats:      File_Source_Stats, // fields updated atomically
}

when NEWTPAD_TESTS {
	// Called instead of panicking when the cached path runs on a thread that does
	// not own the cache, so srctest can prove the check fires. nil = assert.
	file_source_thread_hook: proc()
	// Called inside every original-file read, after the handle is taken and
	// before the bytes are requested -- i.e. while a read is "in the I/O". srctest
	// stalls one thread here and proves another can still take the lock.
	file_source_io_hook: proc(fs: ^File_Source)
	// Makes the next event creation fail (CreateEventW returning NULL).
	file_source_event_fail: bool
	// Makes file_source_open see a stamp with no file ID (a FAT-like volume).
	file_source_force_no_id: bool
	// Called instead of the close assertion when a source is closed with a read
	// in flight or a hold outstanding. nil = assert.
	file_source_close_hook: proc(users, holds: int)
	// Called before each pin chunk is read: srctest slows the pin to land a
	// change in the middle of it.
	file_source_pin_hook: proc(fs: ^File_Source, off: int)
	// Free bytes the pin's space check sees; negative = ask the volume.
	file_source_free_space_override: i64 = -1
	// Makes the pin's spool creation fail (Pin_Fail.Spool): pintest's retry row.
	file_source_spool_fail: bool
	// Closes the idle handle sooner. While it is open the source still reads a file
	// that a save has just replaced, so a fast test sees nothing of what a person
	// meets a quarter of a second later. 0 outside the tests that set it.
	file_source_idle_override: u32

	// Can the lock be taken right now? srctest asks while a read is stalled
	// inside the I/O: the lock must be free then.
	file_source_lock_free :: proc(fs: ^File_Source) -> bool {
		if !win.TryAcquireSRWLockExclusive(&fs.lock) {return false}
		win.ReleaseSRWLockExclusive(&fs.lock)
		return true
	}

	// The path the source was opened on, for a test hook that has only the source.
	file_source_path :: proc(fs: ^File_Source) -> string {
		s, _ := win.wstring_to_utf8(fs.wpath, -1, context.temp_allocator)
		return s
	}
}

@(private = "file")
SHARE_ALL_FS :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE

@(private = "file")
open_overlapped :: proc(w: win.wstring) -> (h: win.HANDLE, err: win.DWORD) {
	h = win.CreateFileW(w, win.GENERIC_READ, SHARE_ALL_FS, nil, win.OPEN_EXISTING, win.FILE_FLAG_OVERLAPPED, nil)
	if h == win.INVALID_HANDLE_VALUE {return nil, win.GetLastError()}
	return h, 0
}

@(private = "file")
id_descriptor :: proc(id: [16]u8) -> (d: File_Id_Descriptor) {
	d.size = size_of(File_Id_Descriptor)
	id := id
	hi_zero := true
	for b in id[8:] {if b != 0 {hi_zero = false}}
	if hi_zero {
		// The 64-bit index (NTFS's FILE_ID_INFO is the file reference, zero-
		// extended, so this is also what a 128-bit ID with an empty top half is).
		d.kind = 0
		v: i64
		for i in 0 ..< 8 {v |= i64(id[i]) << (8 * uint(i))}
		d.id.short = v
	} else {
		d.kind = 2
		d.id.long = id
	}
	return
}

// Where is the file of the stamp `st` now? A rename moves the path and not the ID. `was`:
// where it used to be, which says the volume. `known` false: the volume could not be
// asked. A file in the Recycle Bin is not found: somebody deleted it. Temp-allocated.
file_by_id :: proc(was: string, st: File_Stamp) -> (path: string, found, known: bool) {
	if !file_stamp_has_id(st) {return}
	// The folder first: it can be on another volume than its path says (a junction).
	root := was[:strings.last_index_any(was, "\\/") + 1]
	hint := win.INVALID_HANDLE_VALUE
	for {
		if root == "" {return}
		hint = win.CreateFileW(wide_path(root), win.FILE_READ_ATTRIBUTES, SHARE_ALL_FS, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
		if hint != win.INVALID_HANDLE_VALUE {break}
		up := strings.last_index_any(root[:len(root) - 1], "\\/")
		root = root[:up + 1]
	}
	defer win.CloseHandle(hint)
	if handle_stamp(hint).vol != st.vol {return}
	d := id_descriptor(st.id)
	h := OpenFileById(hint, &d, win.FILE_READ_ATTRIBUTES, SHARE_ALL_FS, nil, win.FILE_FLAG_BACKUP_SEMANTICS)
	if h == win.INVALID_HANDLE_VALUE {return "", false, gone_error(win.GetLastError())}
	defer win.CloseHandle(h)
	si: win.FILE_STANDARD_INFO
	if !win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) || bool(si.DeletePending) || si.NumberOfLinks == 0 {return "", false, true}
	path = handle_final_path(h) or_return
	low := strings.to_lower(path, context.temp_allocator)
	return path, !strings.contains(low, "\\$recycle.bin\\"), true
}

// Reopen the file this source was opened on, BY ITS ID, not by its path: a
// rename moves the path and not the ID. The volume root is the hint handle,
// opened (attributes only, share-all) for this call and closed before it
// returns -- never held.
@(private = "file")
open_by_id :: proc(fs: ^File_Source) -> (h: win.HANDLE, err: win.DWORD) {
	hint := win.CreateFileW(win.wstring(raw_data(fs.vol_root)), win.FILE_READ_ATTRIBUTES, SHARE_ALL_FS, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
	if hint == win.INVALID_HANDLE_VALUE {return nil, win.GetLastError()}
	defer win.CloseHandle(hint)
	d := id_descriptor(fs.ident.id)
	h = OpenFileById(hint, &d, win.GENERIC_READ, SHARE_ALL_FS, nil, win.FILE_FLAG_OVERLAPPED)
	if h == win.INVALID_HANDLE_VALUE {return nil, win.GetLastError()}
	return h, 0
}

// Is the file this source reads still there, and still the one it was opened on?
Src_Look :: enum u8 {
	Same,
	Grown, // the same file, longer: whether only that, the stride hashes say
	Gone, // deleted, replaced, emptied or rewritten: nothing not in the cache can be read
}

// Asked with no read, once, before an edit that will need every byte of the file
// (doc.odin doc_source_fresh). Two opens, of the volume's root and of the file by its
// ID, both on the local volume the source lives on (fs_supports_source), and none is
// kept. A file that another program holds for a moment is taken for the same one: the
// reads that follow retry by themselves.
file_source_look :: proc(fs: ^File_Source) -> Src_Look {
	if file_source_state(fs) >= .Changed {return .Gone}
	h, err := open_by_id(fs)
	if h == nil {return .Same if transient_error(err) else .Gone}
	defer win.CloseHandle(h)
	st := handle_stamp(h)
	if !st.ok || !source_same_file(fs, st) || st.size < fs.ident.size {return .Gone}
	// Deleted, but not yet gone: while any handle on it is open (this source's own, for
	// FILE_SOURCE_IDLE_MS after a read) its ID still opens it.
	si: win.FILE_STANDARD_INFO
	if !win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) || bool(si.DeletePending) || si.NumberOfLinks == 0 {return .Gone}
	if st.size > fs.ident.size {return .Grown}
	return .Same if st.mtime == fs.ident.mtime else .Gone
}

// The file that the source reads, as it is now. Not ok when it is gone, or when another
// program holds it for itself.
file_source_now :: proc(fs: ^File_Source) -> (st: File_Stamp) {
	h, _ := open_by_id(fs)
	if h == nil {return}
	defer win.CloseHandle(h)
	return handle_stamp(h)
}

// Is the file of this stamp on the volume the source reads from? Then it is as near as
// the source is, and asking about it cannot wait for a network.
file_source_same_volume :: proc(fs: ^File_Source, st: File_Stamp) -> bool {
	return file_stamp_has_id(st) && st.vol == fs.ident.vol
}

// The errors an open by ID gives for "that file is not there any more": deleted,
// or replaced (a rename-over or ReplaceFileW deletes the file it replaces).
// Anything else that is not a sharing violation is an I/O error. Both are hard.
@(private = "file")
gone_error :: proc(e: win.DWORD) -> bool {
	switch e {
	case win.ERROR_FILE_NOT_FOUND, win.ERROR_PATH_NOT_FOUND, win.ERROR_INVALID_PARAMETER, 303 /* ERROR_DELETE_PENDING */, 1168 /* ERROR_NOT_FOUND */, win.ERROR_ACCESS_DENIED:
		return true
	}
	return false
}

@(private = "file")
transient_error :: proc(e: win.DWORD) -> bool {
	return e == win.ERROR_SHARING_VIOLATION || e == win.ERROR_LOCK_VIOLATION
}

@(private = "file")
wclone :: proc(w: []u16) -> []u16 {
	n := 0
	for n < len(w) && w[n] != 0 {n += 1}
	out := make([]u16, n + 1)
	copy(out, w[:n])
	return out
}

// Open `path` as a source. The stamp is taken through the handle BEFORE any
// byte is read (06-03) and is what every later open must still match. The
// handle stays open as the first burst's (the caller sniffs the head next) and
// closes on the idle timer like any other. Refused on a volume that gives no
// file ID (Amendment 2): every reopen is by that ID. Refused too, so the caller
// takes a private copy instead, anywhere but a local fixed NTFS/ReFS volume
// (fs_supports_source).
file_source_open :: proc(path: string) -> (fs: ^File_Source, stamp: File_Stamp, ok: bool) {
	if !drive_is_fixed_live(path) {return}
	w := wide_path(path, context.allocator)
	h, _ := open_overlapped(w)
	if h == nil {
		free(rawptr(w))
		return
	}
	st := handle_stamp(h)
	when NEWTPAD_TESTS {if file_source_force_no_id {st.vol, st.id = 0, {}}}
	root: []u16
	if st.ok && file_stamp_has_id(st) && fs_supports_source(h) {root = volume_root(path, w, st.vol)}
	if root == nil {
		win.CloseHandle(h)
		free(rawptr(w))
		return
	}
	fs = new(File_Source)
	fs.wpath = w
	fs.vol_root = root
	fs.ident = st
	fs.len = int(st.size)
	fs.hashes = base.stride_hashes_make(fs.len)
	fs.seen = make([]u64, base.stride_count(fs.len))
	fs.idle_ms = FILE_SOURCE_IDLE_MS
	when NEWTPAD_TESTS {if file_source_idle_override > 0 {fs.idle_ms = file_source_idle_override}}
	fs.slice_ms = FILE_SOURCE_SLICE_MS
	fs.owner_tid = u32(win.GetCurrentThreadId())
	fs.memo = -1
	for i in 0 ..< FILE_SOURCE_SLOTS {fs.slot_blk[i] = -1}
	fs.timer = CreateThreadpoolTimer(idle_timer_cb, fs, nil)
	fs.h = h
	fs.stats.opens = 1
	fs.last_use = base.tick()
	fs.opened_at = fs.last_use
	if fs.timer != nil {arm_locked(fs)}
	return fs, st, true
}

// The root of the volume `path` is on, NUL-terminated: the hint handle every
// reopen by ID needs. GetVolumePathNameW answers it, but costs 0.85 ms on this
// machine (measured in file_source_open, 2026-12-10), more than the rest of the
// open together. So the drive letter's root is tried first: it is the answer
// unless a volume is mounted in a folder on the way, and the volume serial says
// which -- the root's, read the same way as the file's (handle_stamp), must
// match. A mismatch, or a root that will not open, asks Windows. nil on failure.
@(private = "file")
volume_root :: proc(path: string, w: win.wstring, vol: u64) -> []u16 {
	if len(path) >= 2 && path[1] == ':' {
		r := []u16{u16(path[0]), ':', '\\', 0}
		rh := win.CreateFileW(win.wstring(raw_data(r)), win.FILE_READ_ATTRIBUTES, SHARE_ALL_FS, nil, win.OPEN_EXISTING, win.FILE_FLAG_BACKUP_SEMANTICS, nil)
		if rh != win.INVALID_HANDLE_VALUE {
			rst := handle_stamp(rh)
			win.CloseHandle(rh)
			if rst.ok && rst.vol == vol {return wclone(r)}
		}
	}
	vbuf: [1024]u16
	if !GetVolumePathNameW(w, &vbuf[0], len(vbuf)) {return nil}
	return wclone(vbuf[:])
}

// The BOM length, after the sniff: source offset 0 is file offset `skip`.
// Drops anything cached, whose block numbers were in the old coordinates, and
// the stride hashes, which were sized for the old length. Before any reader.
// Nothing to drop when the offset does not move (no BOM, the usual case): the
// arrays made at the open are already the right size.
file_source_set_skip :: proc(fs: ^File_Source, skip: int) {
	if clamp(skip, 0, int(fs.ident.size)) == fs.skip {return}
	fs.skip = clamp(skip, 0, int(fs.ident.size))
	fs.len = int(fs.ident.size) - fs.skip
	base.stride_hashes_free(&fs.hashes)
	fs.hashes = base.stride_hashes_make(fs.len)
	delete(fs.seen)
	fs.seen = make([]u64, base.stride_count(fs.len))
	file_source_trim(fs)
}

// The calling thread owns the block cache from here on: a document that a worker opened,
// handed over to the main thread, which is the only one to read it now.
file_source_own :: proc(fs: ^File_Source) {fs.owner_tid = u32(win.GetCurrentThreadId())}

file_source_as_source :: proc(fs: ^File_Source) -> base.Source {
	return base.Source{impl = fs, read = file_source_read, len = fs.len}
}

file_source_state :: proc(fs: ^File_Source) -> Src_State {
	return Src_State(intrinsics.atomic_load(&fs.state))
}

// The owner has seen a hard state and reacted: Changed / Io_Error -> Frozen.
// Reads refuse either way; this only records that the event was handled.
file_source_freeze :: proc(fs: ^File_Source) {
	if file_source_state(fs) >= .Changed {intrinsics.atomic_store(&fs.state, u8(Src_State.Frozen))}
}

file_source_stats :: proc(fs: ^File_Source) -> (s: File_Source_Stats) {
	s.hits = intrinsics.atomic_load(&fs.stats.hits)
	s.misses = intrinsics.atomic_load(&fs.stats.misses)
	s.memo_hits = intrinsics.atomic_load(&fs.stats.memo_hits)
	s.backend_reads = intrinsics.atomic_load(&fs.stats.backend_reads)
	s.opens = intrinsics.atomic_load(&fs.stats.opens)
	s.closes = intrinsics.atomic_load(&fs.stats.closes)
	s.transient = intrinsics.atomic_load(&fs.stats.transient)
	s.hash_checks = intrinsics.atomic_load(&fs.stats.hash_checks)
	s.spool_reads = intrinsics.atomic_load(&fs.stats.spool_reads)
	return
}

// Is a handle on the ORIGINAL open right now? For the tests and the lock probe.
file_source_handle_open :: proc(fs: ^File_Source) -> bool {
	win.AcquireSRWLockExclusive(&fs.lock)
	defer win.ReleaseSRWLockExclusive(&fs.lock)
	return fs.h != nil
}

// The stride hashes the index worker publishes into (in stride order) and every
// read of this source verifies against.
file_source_hashes :: proc(fs: ^File_Source) -> ^base.Stride_Hashes {return &fs.hashes}

file_source_publish_hash :: proc(fs: ^File_Source, k: int, h: u64) -> bool {return base.stride_hash_publish(&fs.hashes, k, h)}

// A scanner's hash of stride k, as it read it (the index worker, the pin):
// checked against the first read of k by anyone (`seen`: a cached fill, or the
// other scanner) and against the published hash, and published if it is the
// next one. False: two reads of the same stride disagree, so the file changed
// under us -- the source goes hard (unless it is already reading the spool,
// whose bytes were checked as they were copied).
file_source_note_hash :: proc(fs: ^File_Source, k: int, h: u64) -> bool {
	if seen_agrees(fs, k, h) && base.stride_hash_offer(&fs.hashes, k, h) {return true}
	if !intrinsics.atomic_load(&fs.pinned) {set_hard(fs, .Changed)}
	return false
}

// Record `h` as stride k's first-seen hash, or compare with the one recorded.
@(private = "file")
seen_agrees :: proc(fs: ^File_Source, k: int, h: u64) -> bool {
	if k < 0 || k >= len(fs.seen) {return true}
	v := h if h != 0 else 1
	old, swapped := intrinsics.atomic_compare_exchange_strong(&fs.seen[k], 0, v)
	return swapped || old == v
}

when NEWTPAD_TESTS {
	// Has any read recorded a first-seen hash for stride k? (pintest: the no-cache
	// case has none where the change lands.)
	file_source_seen :: proc(fs: ^File_Source, k: int) -> bool {
		return k >= 0 && k < len(fs.seen) && intrinsics.atomic_load(&fs.seen[k]) != 0
	}
}

// --- a file that grew ---------------------------------------------------------------
//
// A log that is followed gets longer, and the new bytes are read from the file when they are
// needed, as the rest of it is: the source is made longer, and nothing is copied into memory.
// The caller has checked that the file IS the old one with more at its end
// (doc_absorb_append), and gives the bytes that the new stride hashes are made of.
//
// Owner thread, and only while nothing else reads: no job holds the source, no read is in
// flight. A source that reads its spool (the pin) cannot grow, because the spool does not.

// Can it grow now? False for good, or only until a search is over; the caller copies then.
file_source_can_grow :: proc(fs: ^File_Source) -> bool {
	if file_source_state(fs) >= .Changed || Pin_State(intrinsics.atomic_load(&fs.pin_state)) != .None {return false}
	win.AcquireSRWLockExclusive(&fs.lock)
	defer win.ReleaseSRWLockExclusive(&fs.lock)
	return fs.holds == 0 && fs.users == 0 && !fs.closing
}

// `b`: the file's bytes from `from`, the beginning of the stride that the source ended in, to
// the new end. False, with nothing changed: it cannot grow, there is no memory, or the bytes
// of the old last stride are not what they were.
file_source_grow :: proc(fs: ^File_Source, from: int, b: []u8) -> bool {
	B :: base.SRC_BLOCK
	old, new_len := fs.len, from + len(b)
	if from != old / B * B || new_len <= old || !file_source_can_grow(fs) {return false}
	first := from / B
	if n := old - from; n > 0 {
		want, ok := base.stride_hash_get(&fs.hashes, first)
		if !ok || base.stride_hash(b[:n]) != want {return false}
	} else if base.stride_hash_published(&fs.hashes) < first {return false}
	seen := make([]u64, base.stride_count(new_len))
	if len(seen) == 0 {return false}
	if !base.stride_hashes_grow(&fs.hashes, old, new_len) {
		delete(seen)
		return false
	}
	copy(seen, fs.seen[:min(first, len(fs.seen))])
	delete(fs.seen)
	fs.seen = seen
	for at := 0; at < len(b); at += B {
		base.stride_hash_publish(&fs.hashes, first + at / B, base.stride_hash(b[at:min(at + B, len(b))]))
	}
	// The old last block is in the cache as short as it was.
	for i in 0 ..< FILE_SOURCE_SLOTS {
		if fs.slot_blk[i] == first {fs.slot_blk[i] = -1}
	}
	fs.memo = -1
	fs.len = new_len
	return true
}

// The version of the file that the source stands for now, after it grew: what an open and
// file_source_look compare with.
file_source_grown :: proc(fs: ^File_Source, size: i64, mtime: u64) {
	fs.ident.size, fs.ident.mtime = size, mtime
	intrinsics.atomic_compare_exchange_strong(&fs.state, u8(Src_State.Grown), u8(Src_State.Ok))
}

// Register a background job. Its handle is still SLICED: closed once it has
// been open slice_ms with no read in flight, and reopened (by ID, identity
// checked) by the job's next read. A hold does not open the file; the job's
// first read does. Every hold must be released before file_source_close.
file_source_hold :: proc(fs: ^File_Source) {
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.holds += 1
	if fs.h != nil && fs.users == 0 && fs.timer != nil && !fs.closing {arm_locked(fs)}
	win.ReleaseSRWLockExclusive(&fs.lock)
}

file_source_release :: proc(fs: ^File_Source) {
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.holds -= 1
	assert(fs.holds >= 0, "file_source_release without a hold")
	drop := idle_locked(fs)
	win.ReleaseSRWLockExclusive(&fs.lock)
	if drop != nil {close_counted(fs, drop)}
}

// Release the block cache (a tab that stopped being active). Owner thread.
file_source_trim :: proc(fs: ^File_Source) {
	for i in 0 ..< FILE_SOURCE_SLOTS {
		delete(fs.slot_mem[i])
		fs.slot_mem[i] = nil
		fs.slot_blk[i] = -1
		fs.slot_len[i] = 0
	}
	fs.memo = -1
}

// The caller has joined every worker that could read this source first; the
// pin worker, which this file owns, is canceled and joined here.
file_source_close :: proc(fs: ^File_Source) {
	if fs == nil {return}
	file_source_pin_join(fs)
	win.AcquireSRWLockExclusive(&fs.lock)
	users, holds := fs.users, fs.holds
	fs.closing = true
	win.ReleaseSRWLockExclusive(&fs.lock)
	// A read in flight or a job still registered would use the handle, the events
	// and the cache freed below.
	when NEWTPAD_TESTS {
		if users != 0 || holds != 0 {
			if file_source_close_hook != nil {file_source_close_hook(users, holds)} else {
				assert(false, "file_source_close with a read in flight or a hold outstanding")
			}
		}
	} else {
		assert(users == 0 && holds == 0, "file_source_close with a read in flight or a hold outstanding")
	}
	if fs.timer != nil {
		SetThreadpoolTimer(fs.timer, nil, 0, 0)
		WaitForThreadpoolTimerCallbacks(fs.timer, true)
		CloseThreadpoolTimer(fs.timer)
	}
	if fs.h != nil {win.CloseHandle(fs.h)}
	if fs.spool != nil {win.CloseHandle(fs.spool)} // DELETE_ON_CLOSE: the spool goes with it
	for e in fs.events {win.CloseHandle(e)}
	delete(fs.events)
	file_source_trim(fs)
	base.stride_hashes_free(&fs.hashes)
	delete(fs.seen)
	delete(fs.vol_root)
	free(rawptr(fs.wpath))
	free(fs)
}

// The Source_Read_Proc. Copies up to len(dst) bytes of the source at `off`;
// fewer only past the end or when the source is (or just became) hard, or a
// reopen was refused by a sharing violation.
file_source_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
	fs := (^File_Source)(impl)
	if off < 0 || off >= fs.len || len(dst) == 0 {return 0}
	n := min(len(dst), fs.len - off)
	if stream || n >= base.SRC_BULK {
		if !backend_read(fs, off, dst[:n]) {return 0}
		return n
	}
	return cached_read(fs, off, dst[:n])
}

// --- the cached path (owner thread) ------------------------------------------

@(private = "file")
cached_read :: proc(fs: ^File_Source, off: int, dst: []u8) -> int {
	when NEWTPAD_DEBUG {
		if u32(win.GetCurrentThreadId()) != fs.owner_tid {
			when NEWTPAD_TESTS {
				if file_source_thread_hook != nil {file_source_thread_hook()} else {
					assert(false, "file_source: the block cache read from a thread that does not own it")
				}
			} else {
				assert(false, "file_source: the block cache read from a thread that does not own it")
			}
		}
	}
	done := 0
	for done < len(dst) {
		at := off + done
		blk := at / base.SRC_BLOCK
		within := at % base.SRC_BLOCK
		slot := cache_find(fs, blk)
		if slot < 0 {
			intrinsics.atomic_add(&fs.stats.misses, 1)
			slot = cache_fill(fs, blk)
			if slot < 0 {break}
		} else {
			intrinsics.atomic_add(&fs.stats.hits, 1)
		}
		fs.tick += 1
		fs.slot_tick[slot] = fs.tick
		fs.memo = slot
		take := min(fs.slot_len[slot] - within, len(dst) - done)
		if take <= 0 {break}
		copy(dst[done:][:take], fs.slot_mem[slot][within:][:take])
		done += take
	}
	return done
}

@(private = "file")
cache_find :: proc(fs: ^File_Source, blk: int) -> int {
	if m := fs.memo; m >= 0 && fs.slot_blk[m] == blk {
		intrinsics.atomic_add(&fs.stats.memo_hits, 1)
		return m
	}
	// 128 compares against a syscall of 10+ us on a miss: no index needed.
	for i in 0 ..< FILE_SOURCE_SLOTS {
		if fs.slot_blk[i] == blk {return i}
	}
	return -1
}

// LRU: an empty slot if there is one, else the least recently touched.
@(private = "file")
cache_victim :: proc(fs: ^File_Source) -> int {
	best, best_tick := 0, max(u64)
	for i in 0 ..< FILE_SOURCE_SLOTS {
		if fs.slot_blk[i] < 0 {return i}
		if fs.slot_tick[i] < best_tick {best, best_tick = i, fs.slot_tick[i]}
	}
	return best
}

@(private = "file")
cache_fill :: proc(fs: ^File_Source, blk: int) -> int {
	want := min(base.SRC_BLOCK, fs.len - blk * base.SRC_BLOCK)
	if want <= 0 {return -1}
	v := cache_victim(fs)
	if fs.slot_mem[v] == nil {fs.slot_mem[v] = make([]u8, base.SRC_BLOCK)}
	// Empty until the read is proven: a refused read leaves no half-old,
	// half-new block behind to be served later.
	fs.slot_blk[v] = -1
	if fs.memo == v {fs.memo = -1}
	if !backend_read(fs, blk * base.SRC_BLOCK, fs.slot_mem[v][:want]) {return -1}
	// Block blk IS stride blk, whole. Ahead of the published hashes (which the
	// read above already checked where they exist), this fill is the witness the
	// pin's copy and any refill of the block will be held to -- or, if one was
	// recorded first, must agree with it. One hash per miss, ~10 us.
	if _, published := base.stride_hash_get(&fs.hashes, blk); !published && !intrinsics.atomic_load(&fs.pinned) {
		if !seen_agrees(fs, blk, base.stride_hash(fs.slot_mem[v][:want])) {
			set_hard(fs, .Changed)
			return -1
		}
	}
	fs.slot_blk[v] = blk
	fs.slot_len[v] = want
	return v
}

// --- the backend: open-while-reading, identity, post-read checks ---------------

// Read exactly len(dst) bytes at SOURCE offset `off`, or refuse and return
// false. Any thread. After the pin, from the spool; before it, from the original
// through a handle opened (by ID) only while reading.
@(private = "file")
backend_read :: proc(fs: ^File_Source, off: int, dst: []u8) -> bool {
	if intrinsics.atomic_load(&fs.pinned) {return spool_read(fs, off, dst)}
	h, ev, ok := acquire(fs)
	if !ok {
		// The swap may have happened while this read waited; the spool has the bytes.
		if intrinsics.atomic_load(&fs.pinned) {return spool_read(fs, off, dst)}
		return false
	}
	when NEWTPAD_TESTS {if file_source_io_hook != nil {file_source_io_hook(fs)}}
	n, rok := overlapped_read(h, ev, i64(fs.skip + off), dst)
	code: win.DWORD
	for i := 0; !rok; i += 1 {
		// Another program has a part of it locked, often only for a moment.
		code = win.GetLastError()
		if code != win.ERROR_LOCK_VIOLATION || i >= len(OPEN_RETRY_MS) {break}
		win.Sleep(OPEN_RETRY_MS[i])
		n, rok = overlapped_read(h, ev, i64(fs.skip + off), dst)
	}
	intrinsics.atomic_add(&fs.stats.backend_reads, 1)
	// The post-read stamp, through the same handle: what the file is NOW, after
	// the bytes arrived. Two calls, no ID (the handle's identity was checked at
	// open and a handle cannot change files).
	size, mtime, sok := handle_size_mtime(h)
	// Another version than the one that was opened. The strides that lie whole in this read are
	// checked below; the two at its ends are read whole for that.
	edges := true
	if rok && sok && n == len(dst) && (size != fs.ident.size || mtime != fs.ident.mtime) {edges = edges_match(fs, h, ev, off, dst)}
	release(fs, ev)
	bad := Src_State.Ok
	if !rok || !sok {
		bad = .Io_Error
	} else if size < i64(fs.skip + fs.len) || n != len(dst) {
		// Shorter than our length: what was just read may already be the new
		// content (a CREATE_ALWAYS rewrite that came out smaller, a copytruncate
		// that has been appended to again). Discarded, whatever it looked like.
		bad = .Changed
	} else if !edges || !strides_match(fs, off, dst) {
		// The same file, at least as long, but not the bytes the index saw: a
		// same-ID rewrite or an in-place overwrite, which size and mtime cannot tell
		// from an append.
		bad = .Changed
	}
	if bad != .Ok {
		// Pinned meanwhile: the original no longer matters, the spool is the truth.
		if intrinsics.atomic_load(&fs.pinned) {return spool_read(fs, off, dst)}
		if !rok {
			intrinsics.atomic_store(&fs.fail_code, u32(code))
			unreadable_note(fs, fs.skip + off, len(dst), u32(code))
		}
		set_hard(fs, bad)
		return false
	}
	if size != fs.ident.size || mtime != fs.ident.mtime {set_soft(fs, .Grown)}
	return true
}

// --- a place in a file that could not be read -----------------------------------
//
// A document over a file source reads the file as it is needed, so a part that
// another program has locked, or that the disk cannot give, is met long after the
// open. The document then opens the file again -- right for a file that changed, and
// an endless loop for this. So the place is remembered, per file, and every open asks
// it first: still not readable, and the open is refused with the reason.
@(private = "file")
Unreadable :: struct {
	vol:  u64,
	id:   [16]u8,
	off:  int, // in the file, a BOM included
	len:  int,
	code: u32, // 0 = an empty slot
}

@(private = "file")
g_unreadable: [8]Unreadable
@(private = "file")
g_unreadable_next: int
@(private = "file")
g_unreadable_lock: win.SRWLOCK // written on worker threads

@(private = "file")
unreadable_note :: proc(fs: ^File_Source, off, n: int, code: u32) {
	win.AcquireSRWLockExclusive(&g_unreadable_lock)
	defer win.ReleaseSRWLockExclusive(&g_unreadable_lock)
	slot := &g_unreadable[g_unreadable_next]
	for &u in g_unreadable {if u.vol == fs.ident.vol && u.id == fs.ident.id {slot = &u}}
	if slot == &g_unreadable[g_unreadable_next] {g_unreadable_next = (g_unreadable_next + 1) % len(g_unreadable)}
	slot^ = {fs.ident.vol, fs.ident.id, off, n, code}
}

// Is a place of this file that failed before still not readable? A read of it that
// works, or one past the end of a file that is shorter now, forgets it. 0 = nothing
// is in the way. For a source just opened (no BOM skipped yet).
@(private = "file")
unreadable_still :: proc(fs: ^File_Source) -> u32 {
	win.AcquireSRWLockExclusive(&g_unreadable_lock)
	u: ^Unreadable
	for &o in g_unreadable {if o.code != 0 && o.vol == fs.ident.vol && o.id == fs.ident.id {u = &o}}
	at: Unreadable
	if u != nil {
		at = u^
		u^ = {}
	}
	win.ReleaseSRWLockExclusive(&g_unreadable_lock)
	if at.code == 0 || at.off >= fs.len {return 0}
	buf, merr := make([]u8, min(at.len, fs.len - at.off))
	if merr != nil {return ERROR_NOT_ENOUGH_MEMORY}
	defer delete(buf)
	if backend_read(fs, at.off, buf) {return 0}
	return file_source_failure(fs) // the failed read noted the place again
}

// Can this source, just opened, serve the file? The beginning is read (into `head`,
// `n` bytes of it), and any place that failed before, which the beginning is when that
// read failed. `code`: the reason why not, or 0. A file that CHANGED meanwhile is no
// failure of this kind.
file_source_ready :: proc(fs: ^File_Source, head: []u8) -> (n: int, code: u32) {
	return file_source_read(fs, 0, head, false), unreadable_still(fs)
}

// The Windows error that made this source stop reading, 0 when it is something else
// (the file changed) or nothing.
file_source_failure :: proc(fs: ^File_Source) -> u32 {return intrinsics.atomic_load(&fs.fail_code)}

// The same, once: for the one card that says it. Owner thread.
file_source_failure_take :: proc(fs: ^File_Source) -> u32 {
	code := file_source_failure(fs)
	if code == 0 || fs.fail_said || file_source_state(fs) < .Changed {return 0}
	fs.fail_said = true
	return code
}

// Every whole stride of [off, off+len(b)) that has a published hash must still
// hash to it. Published in stride order, so the first stride without one ends
// the check.
@(private = "file")
strides_match :: proc(fs: ^File_Source, off: int, b: []u8) -> bool {
	B :: base.SRC_BLOCK
	end := off + len(b)
	for k := (off + B - 1) / B;; k += 1 {
		s := k * B
		e := min(s + B, fs.len)
		if s >= fs.len || e > end {break}
		want, ok := base.stride_hash_get(&fs.hashes, k)
		if !ok {break}
		intrinsics.atomic_add(&fs.stats.hash_checks, 1)
		if base.stride_hash(b[s - off:e - off]) != want {return false}
	}
	return true
}

// Is what a read got of the strides that it only touches still the old text? Each is read whole
// and held to its hash, and the read to it.
@(private = "file")
edges_match :: proc(fs: ^File_Source, h: win.HANDLE, ev: win.HANDLE, off: int, b: []u8) -> bool {
	B :: base.SRC_BLOCK
	end := off + len(b)
	buf: [B]u8 = ---
	last := -1
	for at in ([2]int{off, end - 1}) {
		k := at / B
		s, e := k * B, min((k + 1) * B, fs.len)
		if k == last || s >= off && e <= end {continue}
		last = k
		want, ok := base.stride_hash_get(&fs.hashes, k)
		if !ok {continue}
		n, rok := overlapped_read(h, ev, i64(fs.skip + s), buf[:e - s])
		if !rok || n != e - s || base.stride_hash(buf[:e - s]) != want {return false}
		lo, hi := max(s, off), min(e, end)
		if string(buf[lo - s:hi - s]) != string(b[lo - off:hi - off]) {return false}
	}
	return true
}

// A read of the private spool, after the pin. Positioned and overlapped like
// any other; the spool is ours and never changes once pinned, so there is no
// stamp to check. Its failure is an I/O error on our own file: hard.
@(private = "file")
spool_read :: proc(fs: ^File_Source, off: int, dst: []u8) -> bool {
	win.AcquireSRWLockExclusive(&fs.lock)
	ev := take_event_locked(fs)
	win.ReleaseSRWLockExclusive(&fs.lock)
	if ev == nil {
		set_hard(fs, .Io_Error)
		return false
	}
	n, ok := overlapped_read(fs.spool, ev, i64(off), dst)
	intrinsics.atomic_add(&fs.stats.spool_reads, 1)
	win.AcquireSRWLockExclusive(&fs.lock)
	append(&fs.events, ev)
	win.ReleaseSRWLockExclusive(&fs.lock)
	if !ok || n != len(dst) {
		set_hard(fs, .Io_Error)
		return false
	}
	return true
}

// Take the handle for one read, opening the file if it is closed. The open
// happens with the lock RELEASED (an open can cost tens of ms under real-time
// AV scanning); if two threads race to open, the loser closes its own.
@(private = "file")
acquire :: proc(fs: ^File_Source) -> (h: win.HANDLE, ev: win.HANDLE, ok: bool) {
	win.AcquireSRWLockExclusive(&fs.lock)
	if Src_State(intrinsics.atomic_load(&fs.state)) >= .Changed || fs.closing {
		win.ReleaseSRWLockExclusive(&fs.lock)
		return
	}
	if fs.h != nil {
		ev = take_event_locked(fs)
		if ev == nil {
			win.ReleaseSRWLockExclusive(&fs.lock)
			set_hard(fs, .Io_Error)
			return
		}
		fs.users += 1
		h = fs.h
		win.ReleaseSRWLockExclusive(&fs.lock)
		return h, ev, true
	}
	win.ReleaseSRWLockExclusive(&fs.lock)

	nh, err := open_by_id(fs)
	for i := 0; nh == nil && transient_error(err) && i < len(OPEN_RETRY_MS); i += 1 {
		win.Sleep(OPEN_RETRY_MS[i])
		nh, err = open_by_id(fs)
	}
	intrinsics.atomic_add(&fs.stats.opens, 1)
	if nh == nil {
		// Someone holds the file share-none for a moment: refuse THIS read, but the
		// file is still ours to read later -- not hard (Amendment 2).
		if transient_error(err) {
			intrinsics.atomic_add(&fs.stats.transient, 1)
			return
		}
		// Gone (deleted, or replaced by a rename-over): the bytes the buffer was
		// built from are no longer reachable. Anything else is I/O.
		set_hard(fs, .Changed if gone_error(err) else .Io_Error)
		return
	}
	// IDENTITY ON EVERY OPEN, before a byte is served. OpenFileById already chose
	// the file by ID; the stamp still has to agree, and the size must still cover
	// the source.
	st := handle_stamp(nh)
	if !st.ok {
		close_counted(fs, nh)
		set_hard(fs, .Io_Error)
		return
	}
	if !source_same_file(fs, st) || st.size < i64(fs.skip + fs.len) {
		close_counted(fs, nh)
		set_hard(fs, .Changed)
		return
	}
	if st.size != fs.ident.size || st.mtime != fs.ident.mtime {set_soft(fs, .Grown)}

	win.AcquireSRWLockExclusive(&fs.lock)
	extra: win.HANDLE
	if fs.h == nil && Src_State(intrinsics.atomic_load(&fs.state)) < .Changed && !fs.closing && !intrinsics.atomic_load(&fs.pinned) {
		fs.h = nh
		fs.opened_at = base.tick()
	} else {
		extra = nh
	}
	if fs.h == nil {
		win.ReleaseSRWLockExclusive(&fs.lock)
		close_counted(fs, extra)
		return
	}
	ev = take_event_locked(fs)
	drop: win.HANDLE
	if ev != nil {
		fs.users += 1
		h = fs.h
	} else {
		// Hard first, so idle_locked retires the handle we just installed.
		set_hard(fs, .Io_Error)
		drop = idle_locked(fs)
	}
	win.ReleaseSRWLockExclusive(&fs.lock)
	if extra != nil {close_counted(fs, extra)}
	if drop != nil {close_counted(fs, drop)}
	if ev == nil {return nil, nil, false}
	return h, ev, true
}

// Is the file the handle names the one this source was opened on? By volume +
// file ID, which file_source_open refuses to go without.
@(private = "file")
source_same_file :: proc(fs: ^File_Source, st: File_Stamp) -> bool {
	return file_stamp_has_id(st) && st.vol == fs.ident.vol && st.id == fs.ident.id
}

@(private = "file")
release :: proc(fs: ^File_Source, ev: win.HANDLE) {
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.users -= 1
	fs.last_use = base.tick()
	if ev != nil {append(&fs.events, ev)}
	drop := idle_locked(fs)
	win.ReleaseSRWLockExclusive(&fs.lock)
	if drop != nil {close_counted(fs, drop)}
}

@(private = "file")
@(optimization_mode = "favor_size")
ms_since :: #force_no_inline proc(t: time.Tick) -> u32 {
	return u32(min(time.duration_milliseconds(time.tick_since(t)), f64(max(u32))))
}

// Under the lock, after a user or a hold went away. A hard or pinned source
// closes at once (it will never read the original again), and so does a held
// handle whose slice is up; otherwise the idle timer is armed. Returns a handle
// the caller closes AFTER releasing the lock.
@(private = "file")
idle_locked :: proc(fs: ^File_Source) -> (drop: win.HANDLE) {
	if fs.h == nil || fs.users > 0 {return nil}
	if Src_State(intrinsics.atomic_load(&fs.state)) >= .Changed || intrinsics.atomic_load(&fs.pinned) || (fs.holds > 0 && ms_since(fs.opened_at) >= fs.slice_ms) {
		drop = fs.h
		fs.h = nil
		return
	}
	if !fs.armed && fs.timer != nil && !fs.closing {arm_locked(fs)}
	return nil
}

// Set the timer for whichever comes first: the idle close, or (while a job holds
// the source) the end of the handle's slice.
@(private = "file")
arm_locked :: proc(fs: ^File_Source) {
	due := fs.idle_ms - min(ms_since(fs.last_use), fs.idle_ms)
	if fs.holds > 0 {due = min(due, fs.slice_ms - min(ms_since(fs.opened_at), fs.slice_ms))}
	fs.armed = true
	arm_timer(fs, max(due, 1))
}

@(private = "file")
close_counted :: proc(fs: ^File_Source, h: win.HANDLE) {
	win.CloseHandle(h)
	intrinsics.atomic_add(&fs.stats.closes, 1)
}

@(private = "file")
arm_timer :: proc(fs: ^File_Source, ms: u32) {
	due := -i64(ms) * 10_000 // relative, in 100 ns units
	ft := transmute(win.FILETIME)due
	SetThreadpoolTimer(fs.timer, &ft, 0, 5) // a few ms of slack lets the pool batch it
}

// A pool thread. Closes the handle when nothing has used it for idle_ms, or a
// held one once its slice is up; otherwise re-arms for the remainder.
@(private = "file")
idle_timer_cb :: proc "system" (instance: rawptr, ctx: rawptr, timer: rawptr) {
	context = runtime.default_context()
	fs := (^File_Source)(ctx)
	drop: win.HANDLE
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.armed = false
	if fs.h != nil && fs.users == 0 && !fs.closing {
		if ms_since(fs.last_use) >= fs.idle_ms || (fs.holds > 0 && ms_since(fs.opened_at) >= fs.slice_ms) {
			drop = fs.h
			fs.h = nil
		} else {
			arm_locked(fs)
		}
	}
	win.ReleaseSRWLockExclusive(&fs.lock)
	if drop != nil {
		win.CloseHandle(drop)
		intrinsics.atomic_add(&fs.stats.closes, 1)
	}
}

// A free event, or a new one; nil when CreateEventW fails, which every caller
// turns into Io_Error -- never a short read that leaves the source Ok.
@(private = "file")
take_event_locked :: proc(fs: ^File_Source) -> win.HANDLE {
	if n := len(fs.events); n > 0 {
		e := fs.events[n - 1]
		pop(&fs.events)
		return e
	}
	when NEWTPAD_TESTS {
		if file_source_event_fail {
			file_source_event_fail = false
			return nil
		}
	}
	return win.CreateEventW(nil, true, false, nil)
}

// Hard is sticky: once Changed or Io_Error, nothing moves it back (Frozen is
// only ever reached from a hard state).
@(private = "file")
set_hard :: proc(fs: ^File_Source, s: Src_State) {
	for {
		cur := intrinsics.atomic_load(&fs.state)
		if Src_State(cur) >= .Changed {return}
		if _, ok := intrinsics.atomic_compare_exchange_strong(&fs.state, cur, u8(s)); ok {return}
	}
}

@(private = "file")
set_soft :: proc(fs: ^File_Source, s: Src_State) {
	intrinsics.atomic_compare_exchange_strong(&fs.state, u8(Src_State.Ok), u8(s))
}

// A positioned read on an overlapped handle, waited for on `ev`. Returns how
// many bytes arrived (fewer at end of file) and false on an error.
@(private = "file")
overlapped_read :: proc(h, ev: win.HANDLE, foff: i64, dst: []u8) -> (n: int, ok: bool) {
	for n < len(dst) {
		ov: win.OVERLAPPED
		ov.OffsetFull = u64(foff + i64(n))
		ov.hEvent = ev
		want := win.DWORD(min(len(dst) - n, 1 << 30))
		got: win.DWORD
		// No byte count from ReadFile itself on an overlapped handle (the docs:
		// it can be wrong); GetOverlappedResult answers for both the synchronous
		// and the pending completion.
		if !win.ReadFile(h, raw_data(dst[n:]), want, nil, &ov) {
			e := win.GetLastError()
			if e == win.ERROR_HANDLE_EOF {return n, true}
			if e != win.ERROR_IO_PENDING {return n, false}
		}
		if !win.GetOverlappedResult(h, &ov, &got, true) {
			if win.GetLastError() == win.ERROR_HANDLE_EOF {return n, true}
			return n, false
		}
		if got == 0 {return n, true}
		n += int(got)
	}
	return n, true
}

@(private = "file")
overlapped_write :: proc(h, ev: win.HANDLE, foff: i64, src: []u8) -> bool {
	n := 0
	for n < len(src) {
		ov: win.OVERLAPPED
		ov.OffsetFull = u64(foff + i64(n))
		ov.hEvent = ev
		want := win.DWORD(min(len(src) - n, 1 << 30))
		got: win.DWORD
		if !win.WriteFile(h, raw_data(src[n:]), want, nil, &ov) {
			if win.GetLastError() != win.ERROR_IO_PENDING {return false}
		}
		if !win.GetOverlappedResult(h, &ov, &got, true) || got == 0 {return false}
		n += int(got)
	}
	return true
}

@(private = "file")
handle_size_mtime :: proc(h: win.HANDLE) -> (size: i64, mtime: u64, ok: bool) {
	bi: win.FILE_BASIC_INFO
	si: win.FILE_STANDARD_INFO
	if !win.GetFileInformationByHandleEx(h, .FileBasicInfo, &bi, size_of(bi)) {return}
	if !win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) {return}
	return i64(si.EndOfFile), u64(bi.LastWriteTime), true
}

// --- the pin (T7) --------------------------------------------------------------

// Start copying the source into a private spool at `spool_path` (which must
// not exist). False when it could not start; file_source_pin_poll then says
// why. Refused before anything is written when the spool's volume has less
// than len + FILE_SOURCE_PIN_MARGIN free, or when the source is already hard.
file_source_pin_start :: proc(fs: ^File_Source, spool_path: string) -> bool {
	if Pin_State(intrinsics.atomic_load(&fs.pin_state)) != .None {return false}
	fail :: proc(fs: ^File_Source, why: Pin_Fail) -> bool {
		intrinsics.atomic_store(&fs.pin_fail, u8(why))
		intrinsics.atomic_store(&fs.pin_state, u8(Pin_State.Failed))
		return false
	}
	if file_source_state(fs) >= .Changed {return fail(fs, .Source_Changed)}
	// The spool's directory, for the free-space question.
	dir := spool_path
	for i := len(dir) - 1; i >= 0; i -= 1 {
		if dir[i] == '\\' || dir[i] == '/' {
			dir = dir[:i + 1]
			break
		}
	}
	avail: win.ULARGE_INTEGER
	have := bool(win.GetDiskFreeSpaceExW(wide_path(dir), &avail, nil, nil))
	when NEWTPAD_TESTS {
		if file_source_free_space_override >= 0 {
			avail = win.ULARGE_INTEGER(file_source_free_space_override)
			have = true
		}
	}
	if !have || u64(avail) < u64(fs.len) + FILE_SOURCE_PIN_MARGIN {return fail(fs, .No_Space)}
	when NEWTPAD_TESTS {if file_source_spool_fail {return fail(fs, .Spool)}}
	h := win.CreateFileW(
		wide_path(spool_path),
		win.GENERIC_READ | win.GENERIC_WRITE,
		win.FILE_SHARE_READ,
		nil,
		win.CREATE_NEW,
		win.FILE_ATTRIBUTE_TEMPORARY | win.FILE_FLAG_DELETE_ON_CLOSE | win.FILE_FLAG_OVERLAPPED,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {return fail(fs, .Spool)}
	fs.spool = h
	intrinsics.atomic_store(&fs.pin_done, 0)
	intrinsics.atomic_store(&fs.pin_state, u8(Pin_State.Running))
	fs.pin_th = thread.create_and_start_with_data(fs, pin_worker)
	return true
}

// Where the pin is: its state, bytes copied, bytes in all, and why it failed.
file_source_pin_poll :: proc(fs: ^File_Source) -> (st: Pin_State, done, total: i64, why: Pin_Fail) {
	st = Pin_State(intrinsics.atomic_load(&fs.pin_state))
	why = Pin_Fail(intrinsics.atomic_load(&fs.pin_fail))
	return st, intrinsics.atomic_load(&fs.pin_done), i64(fs.len), why
}

file_source_pinned :: proc "contextless" (fs: ^File_Source) -> bool {return intrinsics.atomic_load(&fs.pinned)}

// Back to None after a failure that can go away (No_Space, Spool, Write), so the
// owner may start the pin again. False -- and nothing changes -- for any other
// state: a source that changed stays failed, and a running or finished pin is
// left alone. The failed worker (a Write failure had one) is joined first; it
// already closed its spool.
file_source_pin_reset :: proc(fs: ^File_Source) -> bool {
	if Pin_State(intrinsics.atomic_load(&fs.pin_state)) != .Failed {return false}
	switch Pin_Fail(intrinsics.atomic_load(&fs.pin_fail)) {
	case .No_Space, .Spool, .Write:
	case .None, .Source_Changed, .Canceled:
		return false
	}
	if file_source_state(fs) >= .Changed {return false}
	file_source_pin_join(fs)
	intrinsics.atomic_store(&fs.pin_cancel, false)
	intrinsics.atomic_store(&fs.pin_done, 0)
	intrinsics.atomic_store(&fs.pin_fail, u8(Pin_Fail.None))
	intrinsics.atomic_store(&fs.pin_state, u8(Pin_State.None))
	return true
}

// Nobody needs the copy any more. Does not wait.
file_source_pin_cancel :: proc(fs: ^File_Source) {intrinsics.atomic_store(&fs.pin_cancel, true)}

// Cancel a running pin and wait for its worker. Idempotent.
file_source_pin_join :: proc(fs: ^File_Source) {
	if fs.pin_th == nil {return}
	intrinsics.atomic_store(&fs.pin_cancel, true)
	thread.join(fs.pin_th)
	thread.destroy(fs.pin_th)
	fs.pin_th = nil
}

@(private = "file")
pin_worker :: proc(data: rawptr) {
	fs := (^File_Source)(data)
	why := Pin_Fail.None
	ev := win.CreateEventW(nil, true, false, nil)
	if ev == nil {why = .Write}
	buf: []u8
	if why == .None {buf = make([]u8, FILE_SOURCE_PIN_CHUNK)}
	file_source_hold(fs)
	copy_loop: for off := 0; why == .None && off < fs.len; off += FILE_SOURCE_PIN_CHUNK {
		if intrinsics.atomic_load(&fs.pin_cancel) {
			why = .Canceled
			break
		}
		when NEWTPAD_TESTS {if file_source_pin_hook != nil {file_source_pin_hook(fs, off)}}
		n := min(FILE_SOURCE_PIN_CHUNK, fs.len - off)
		// A stream read: the identity check, the post-read stamp and the stride
		// hashes all apply, so a change mid-copy fails the pin instead of being
		// copied. A refusal that left the source NOT hard was a transient sharing
		// violation: wait and try that chunk again, for about a second.
		for tries := 0; !backend_read(fs, off, buf[:n]); tries += 1 {
			if file_source_state(fs) >= .Changed || tries >= 20 || intrinsics.atomic_load(&fs.pin_cancel) {
				why = .Canceled if intrinsics.atomic_load(&fs.pin_cancel) else .Source_Changed
				break copy_loop
			}
			win.Sleep(50)
		}
		// The read checked the strides whose hashes were published when it ran.
		// The rest -- the pin usually starts before the index is done -- are held
		// to the first read anyone made of them (a block the main thread cached,
		// whose bytes the buffer may already show) and then PUBLISHED, so every
		// later fill, refill and absorb is held to what the spool holds. A stride
		// nobody has read yet has no witness: this copy is the first truth there
		// is (the project notes: the index closes that window as it advances).
		for s := 0; s < n; s += base.SRC_BLOCK {
			b := buf[s:min(s + base.SRC_BLOCK, n)]
			if !file_source_note_hash(fs, (off + s) / base.SRC_BLOCK, base.stride_hash(b)) {
				why = .Source_Changed
				break copy_loop
			}
		}
		if !overlapped_write(fs.spool, ev, i64(off), buf[:n]) {
			why = .Write
			break
		}
		intrinsics.atomic_store(&fs.pin_done, i64(off + n))
	}
	file_source_release(fs)
	delete(buf)
	if ev != nil {win.CloseHandle(ev)}
	if why == .None {
		// THE SWAP. Every read from here on is the spool's; the cache already
		// holds the same bytes. The original's handle is retired: closed now if
		// no read is using it, else by the last one out (idle_locked).
		intrinsics.atomic_store(&fs.pinned, true)
		win.AcquireSRWLockExclusive(&fs.lock)
		drop := idle_locked(fs)
		win.ReleaseSRWLockExclusive(&fs.lock)
		if drop != nil {close_counted(fs, drop)}
		intrinsics.atomic_store(&fs.pin_state, u8(Pin_State.Done))
		return
	}
	// Nothing reads the spool until `pinned` is set, so it can go now (and with
	// DELETE_ON_CLOSE, its disk space with it).
	win.CloseHandle(fs.spool)
	fs.spool = nil
	intrinsics.atomic_store(&fs.pin_fail, u8(why))
	intrinsics.atomic_store(&fs.pin_state, u8(Pin_State.Failed))
}
