// Layer: platform -- a large file read in blocks on demand, with no mapping and
// no handle held while idle (block-read spec, docs/superpowers/specs/
// 2026-12-09-block-read-source-design.md, section 2 and Amendment 1).
//
// NOTHING USES THIS YET. Documents still map their file (file_open_readonly);
// the swap is the spec's T8. This file is T5: the backend, its tests (`srctest`)
// and its row in the lock matrix (`lockprobe`).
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
//     one. A cache hit opens nothing. A background job (index, search, pin)
//     takes a hold for its duration so it does not reopen per block; that is the
//     one accepted window in which a rename-over can fail, bounded by the job.
//   - IDENTITY ON EVERY OPEN. Because the handle is not kept, the path may name a
//     different file by the next open (an atomic save renamed over it, a rotation,
//     a delete and recreate). Every open compares the handle's volume + file ID
//     and size against what was recorded at file_source_open BEFORE serving a
//     byte; a different ID, or a size below skip + len, is hard.
//
// WHAT IT DOES NOT CATCH (owed to the spec's T6 stride hashes): a rewrite of the
// SAME file (same ID) that keeps it at least as large -- CREATE_ALWAYS with larger
// content, an in-place overwrite -- looks like an append to size and mtime. It is
// reported as Grown (soft), and uncached blocks then read the new bytes.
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
//     NEVER held across a read or an open. The handle is opened with
//     FILE_FLAG_OVERLAPPED and every read is positioned, so a main-thread miss
//     does not queue behind a worker's large read on the file object's lock.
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
import "core:time"
import win "core:sys/windows"
import base "src:base"

foreign import kernel32_src "system:Kernel32.lib"
@(private = "file")
Tp_Timer_Callback :: #type proc "system" (instance: rawptr, ctx: rawptr, timer: rawptr)
@(default_calling_convention = "system", private = "file")
foreign kernel32_src {
	CreateThreadpoolTimer :: proc(pfnti: Tp_Timer_Callback, pv: rawptr, pcbe: rawptr) -> rawptr ---
	SetThreadpoolTimer :: proc(pti: rawptr, pftDueTime: ^win.FILETIME, msPeriod: win.DWORD, msWindowLength: win.DWORD) ---
	WaitForThreadpoolTimerCallbacks :: proc(pti: rawptr, fCancelPendingCallbacks: win.BOOL) ---
	CloseThreadpoolTimer :: proc(pti: rawptr) ---
}

// 64 KB x 128 = 8 MB per source at most, allocated slot by slot as they fill.
FILE_SOURCE_SLOTS :: 128
// How long after the last disk read the handle is closed. The spec's starting
// value; measure before moving it (a shorter one reopens more on a slow scroll,
// a longer one widens the rename-over window after every burst).
FILE_SOURCE_IDLE_MS :: 250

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

File_Source_Stats :: struct {
	hits, misses:  u64, // cached path, per block touched
	memo_hits:     u64, // ...of which answered by the one-entry memo
	backend_reads: u64, // reads issued to the file (fills and stream reads)
	opens, closes: u64, // handles opened and closed
}

File_Source :: struct {
	wpath:     win.wstring, // heap; the path every reopen uses
	ident:     File_Stamp, // the file at file_source_open: identity, size, mtime
	skip:      int, // leading bytes not part of the source (a BOM)
	len:       int, // ident.size - skip
	state:     u8, // Src_State, atomic

	// --- the handle: guarded by `lock`, which is never held across I/O ---
	lock:      win.SRWLOCK,
	h:         win.HANDLE, // nil while idle
	users:     int, // reads in flight on `h`
	holds:     int, // background jobs keeping `h` open
	last_use:  time.Tick,
	armed:     bool, // the idle timer is set
	closing:   bool,
	timer:     rawptr,
	idle_ms:   u32,
	events:    [dynamic]win.HANDLE, // free manual-reset events for overlapped reads

	// --- the block cache: owner thread only, no lock ---
	owner_tid: u32,
	slot_blk:  [FILE_SOURCE_SLOTS]int, // block index held, -1 = empty
	slot_len:  [FILE_SOURCE_SLOTS]int, // bytes valid (the last block can be short)
	slot_tick: [FILE_SOURCE_SLOTS]u64,
	slot_mem:  [FILE_SOURCE_SLOTS][]u8,
	tick:      u64,
	memo:      int, // the slot of the last block served, -1 = none

	stats:     File_Source_Stats, // fields updated atomically
}

when NEWTPAD_TESTS {
	// Called instead of panicking when the cached path runs on a thread that does
	// not own the cache, so srctest can prove the check fires. nil = assert.
	file_source_thread_hook: proc()
}

@(private = "file")
SHARE_ALL_FS :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE

@(private = "file")
open_overlapped :: proc(w: win.wstring) -> (h: win.HANDLE, err: win.DWORD) {
	h = win.CreateFileW(w, win.GENERIC_READ, SHARE_ALL_FS, nil, win.OPEN_EXISTING, win.FILE_FLAG_OVERLAPPED, nil)
	if h == win.INVALID_HANDLE_VALUE {return nil, win.GetLastError()}
	return h, 0
}

// Open `path` as a source. The stamp is taken through the handle BEFORE any
// byte is read (06-03) and is what every later open must still match. The
// handle stays open as the first burst's (the caller sniffs the head next) and
// closes on the idle timer like any other.
file_source_open :: proc(path: string) -> (fs: ^File_Source, stamp: File_Stamp, ok: bool) {
	w := wide_path(path, context.allocator)
	h, _ := open_overlapped(w)
	if h == nil {
		free(rawptr(w))
		return
	}
	st := handle_stamp(h)
	if !st.ok {
		win.CloseHandle(h)
		free(rawptr(w))
		return
	}
	fs = new(File_Source)
	fs.wpath = w
	fs.ident = st
	fs.len = int(st.size)
	fs.idle_ms = FILE_SOURCE_IDLE_MS
	fs.owner_tid = u32(win.GetCurrentThreadId())
	fs.memo = -1
	for i in 0 ..< FILE_SOURCE_SLOTS {fs.slot_blk[i] = -1}
	fs.timer = CreateThreadpoolTimer(idle_timer_cb, fs, nil)
	fs.h = h
	fs.stats.opens = 1
	fs.last_use = time.tick_now()
	if fs.timer != nil {
		fs.armed = true
		arm_timer(fs, fs.idle_ms)
	}
	return fs, st, true
}

// The BOM length, after the sniff: source offset 0 is file offset `skip`.
// Drops anything cached, whose block numbers were in the old coordinates.
file_source_set_skip :: proc(fs: ^File_Source, skip: int) {
	fs.skip = clamp(skip, 0, int(fs.ident.size))
	fs.len = int(fs.ident.size) - fs.skip
	file_source_trim(fs)
}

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
	return
}

// Is a handle open right now? For the tests and the lock probe.
file_source_handle_open :: proc(fs: ^File_Source) -> bool {
	win.AcquireSRWLockExclusive(&fs.lock)
	defer win.ReleaseSRWLockExclusive(&fs.lock)
	return fs.h != nil
}

// Keep the handle across a background job, so it is not reopened per block.
// It opens on the job's first read, not here; release lets the idle timer
// close it again. Every hold must be released before file_source_close.
file_source_hold :: proc(fs: ^File_Source) {
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.holds += 1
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

// The caller has joined every worker that could read this source first.
file_source_close :: proc(fs: ^File_Source) {
	if fs == nil {return}
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.closing = true
	win.ReleaseSRWLockExclusive(&fs.lock)
	if fs.timer != nil {
		SetThreadpoolTimer(fs.timer, nil, 0, 0)
		WaitForThreadpoolTimerCallbacks(fs.timer, true)
		CloseThreadpoolTimer(fs.timer)
	}
	if fs.h != nil {win.CloseHandle(fs.h)}
	for e in fs.events {win.CloseHandle(e)}
	delete(fs.events)
	file_source_trim(fs)
	free(rawptr(fs.wpath))
	free(fs)
}

// The Source_Read_Proc. Copies up to len(dst) bytes of the source at `off`;
// fewer only past the end or when the source is (or just became) hard.
file_source_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
	fs := (^File_Source)(impl)
	if off < 0 || off >= fs.len || len(dst) == 0 {return 0}
	n := min(len(dst), fs.len - off)
	if stream || n >= base.SRC_BULK {
		if !backend_read(fs, i64(fs.skip + off), dst[:n]) {return 0}
		return n
	}
	return cached_read(fs, off, dst[:n])
}

// --- the cached path (owner thread) ------------------------------------------

@(private = "file")
cached_read :: proc(fs: ^File_Source, off: int, dst: []u8) -> int {
	when ODIN_DEBUG {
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
	if !backend_read(fs, i64(fs.skip + blk * base.SRC_BLOCK), fs.slot_mem[v][:want]) {return -1}
	fs.slot_blk[v] = blk
	fs.slot_len[v] = want
	return v
}

// --- the backend: open-while-reading, identity, post-read stamp ---------------

// Read exactly len(dst) bytes at file offset `foff`, or report the source hard
// and return false. Any thread.
@(private = "file")
backend_read :: proc(fs: ^File_Source, foff: i64, dst: []u8) -> bool {
	h, ev, ok := acquire(fs)
	if !ok {return false}
	n, rok := overlapped_read(h, ev, foff, dst)
	intrinsics.atomic_add(&fs.stats.backend_reads, 1)
	// The post-read stamp, through the same handle: what the file is NOW, after
	// the bytes arrived. Two calls, no ID (the handle's identity was checked at
	// open and a handle cannot change files).
	size, mtime, sok := handle_size_mtime(h)
	release(fs, ev)
	if !rok || !sok {
		set_hard(fs, .Io_Error)
		return false
	}
	// Shorter than our length: what was just read may already be the new
	// content (a CREATE_ALWAYS rewrite that came out smaller, a copytruncate
	// that has been appended to again). Discarded, whatever it looked like.
	if size < i64(fs.skip + fs.len) || n != len(dst) {
		set_hard(fs, .Changed)
		return false
	}
	if size != fs.ident.size || mtime != fs.ident.mtime {set_soft(fs, .Grown)}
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
			return
		}
		fs.users += 1
		h = fs.h
		win.ReleaseSRWLockExclusive(&fs.lock)
		return h, ev, true
	}
	win.ReleaseSRWLockExclusive(&fs.lock)

	nh, err := open_overlapped(fs.wpath)
	intrinsics.atomic_add(&fs.stats.opens, 1)
	if nh == nil {
		// Gone from the path (deleted, renamed away) is a change: the bytes the
		// buffer was built from are no longer reachable. Anything else is I/O.
		set_hard(fs, .Changed if err == win.ERROR_FILE_NOT_FOUND || err == win.ERROR_PATH_NOT_FOUND else .Io_Error)
		return
	}
	// IDENTITY ON EVERY OPEN, before a byte is served (Amendment 1).
	st := handle_stamp(nh)
	if !st.ok {
		win.CloseHandle(nh)
		intrinsics.atomic_add(&fs.stats.closes, 1)
		set_hard(fs, .Io_Error)
		return
	}
	if !source_same_file(fs, st) || st.size < i64(fs.skip + fs.len) {
		win.CloseHandle(nh)
		intrinsics.atomic_add(&fs.stats.closes, 1)
		set_hard(fs, .Changed)
		return
	}
	if st.size != fs.ident.size || st.mtime != fs.ident.mtime {set_soft(fs, .Grown)}

	win.AcquireSRWLockExclusive(&fs.lock)
	extra: win.HANDLE
	if fs.h == nil && Src_State(intrinsics.atomic_load(&fs.state)) < .Changed && !fs.closing {
		fs.h = nh
	} else {
		extra = nh
	}
	if fs.h == nil {
		win.ReleaseSRWLockExclusive(&fs.lock)
		win.CloseHandle(extra)
		intrinsics.atomic_add(&fs.stats.closes, 1)
		return
	}
	ev = take_event_locked(fs)
	if ev != nil {fs.users += 1}
	h = fs.h
	drop := idle_locked(fs) if ev == nil else nil
	win.ReleaseSRWLockExclusive(&fs.lock)
	if extra != nil {close_counted(fs, extra)}
	if drop != nil {close_counted(fs, drop)}
	return h, ev, ev != nil
}

// Is the file the handle names the one this source was opened on? By volume +
// file ID when the open recorded one. A file system that gives no ID cannot
// prove identity, so there the mtime must be unchanged too -- stricter than
// needed for an append, which then reads as a change; T8 uses file sources only
// on NTFS / ReFS, which always give one.
@(private = "file")
source_same_file :: proc(fs: ^File_Source, st: File_Stamp) -> bool {
	if !file_stamp_has_id(fs.ident) {return st.mtime == fs.ident.mtime}
	return file_stamp_has_id(st) && st.vol == fs.ident.vol && st.id == fs.ident.id
}

@(private = "file")
release :: proc(fs: ^File_Source, ev: win.HANDLE) {
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.users -= 1
	fs.last_use = time.tick_now()
	if ev != nil {append(&fs.events, ev)}
	drop := idle_locked(fs)
	win.ReleaseSRWLockExclusive(&fs.lock)
	if drop != nil {close_counted(fs, drop)}
}

// Under the lock, after a user or a hold went away. A hard source closes at
// once (it will never read again); otherwise the idle timer is armed. Returns a
// handle the caller closes AFTER releasing the lock.
@(private = "file")
idle_locked :: proc(fs: ^File_Source) -> (drop: win.HANDLE) {
	if fs.h == nil || fs.users > 0 {return nil}
	if Src_State(intrinsics.atomic_load(&fs.state)) >= .Changed {
		drop = fs.h
		fs.h = nil
		return
	}
	if fs.holds == 0 && !fs.armed && fs.timer != nil && !fs.closing {
		fs.armed = true
		arm_timer(fs, fs.idle_ms)
	}
	return nil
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
	SetThreadpoolTimer(fs.timer, &ft, 0, 10) // 10 ms of slack lets the pool batch it
}

// A pool thread. Closes the handle when nothing has used it for idle_ms; if a
// read came since the timer was set, re-arms for the remainder.
@(private = "file")
idle_timer_cb :: proc "system" (instance: rawptr, ctx: rawptr, timer: rawptr) {
	context = runtime.default_context()
	fs := (^File_Source)(ctx)
	drop: win.HANDLE
	win.AcquireSRWLockExclusive(&fs.lock)
	fs.armed = false
	if fs.h != nil && fs.users == 0 && fs.holds == 0 && !fs.closing {
		el := u32(time.duration_milliseconds(time.tick_since(fs.last_use)))
		if el >= fs.idle_ms {
			drop = fs.h
			fs.h = nil
		} else {
			fs.armed = true
			arm_timer(fs, fs.idle_ms - el)
		}
	}
	win.ReleaseSRWLockExclusive(&fs.lock)
	if drop != nil {
		win.CloseHandle(drop)
		intrinsics.atomic_add(&fs.stats.closes, 1)
	}
}

@(private = "file")
take_event_locked :: proc(fs: ^File_Source) -> win.HANDLE {
	if n := len(fs.events); n > 0 {
		e := fs.events[n - 1]
		pop(&fs.events)
		return e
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
handle_size_mtime :: proc(h: win.HANDLE) -> (size: i64, mtime: u64, ok: bool) {
	bi: win.FILE_BASIC_INFO
	si: win.FILE_STANDARD_INFO
	if !win.GetFileInformationByHandleEx(h, .FileBasicInfo, &bi, size_of(bi)) {return}
	if !win.GetFileInformationByHandleEx(h, .FileStandardInfo, &si, size_of(si)) {return}
	return i64(si.EndOfFile), u64(bi.LastWriteTime), true
}
