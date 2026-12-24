// Layer: program — external-change detection.
//
// the project rules requires this ("external-change detection via timestamp polling,
// never held handles") and it was unimplemented: a file changed by another
// program was neither noticed nor reloaded, and saving silently clobbered it.
//
// Polling runs on a worker because a stat on a dropped network share blocks for
// the redirector timeout — the same reason doc_open never reads a non-fixed
// drive through a file source (it copies the file instead). The main thread must never block on the filesystem.
//
// The worker copies its inputs. It holds no Document pointer
// and no borrowed path: documents are freed on close and doc.path is reallocated
// on every save, so either would be a use-after-free.
package main

import "base:intrinsics"
import "base:runtime"
import fmt "src:say"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import plat "src:platform"

WATCH_INTERVAL_MS :: 1000

// How many files the worker looks at in one cycle. EVERY file of a tab is watched: the one
// in front in every cycle, and the others in turn, so with up to this many tabs each is
// looked at once a second, and with 1,000 every 16 seconds. A tab that comes to the front is
// looked at within a second, and a save looks for itself (doc_save_before), so a late look
// costs a late message and no text.
//
// Two reasons for a budget. A look at a local file takes about 25 us, and 1,000 of them each
// second would keep a core of an idle PC 3 % busy, for nothing. And a look "can block for
// many seconds on an unreachable share" (watch_worker): a cycle over all of them would keep
// the file in front waiting for as many dead paths as there are tabs.
WATCH_PER_CYCLE :: 64

// One watched file. `gen` guards against a slot being reused by a different
// document while the worker is mid-stat: the result is discarded unless the
// generation still matches.
Watch_Entry :: struct {
	slot:  int,
	gen:   u64,
	path:  string, // owned by the watcher, cloned from doc.path
	stamp: plat.File_Stamp,
	seen:  plat.File_Stamp, // in `found`: what the worker compared `stamp` with
}

Watcher :: struct {
	th:      ^thread.Thread,
	cancel:  bool, // atomic
	// Posted by watcher_stop to break the worker out of its between-cycles wait
	// immediately. See watch_worker's wait and watcher_stop.
	wake:    sync.Sema,
	mu:      sync.Mutex, // guards `want` and `found`
	want:    [dynamic]Watch_Entry, // what the main thread asked to watch, the active tab first
	lead:    bool, // ...when it has a file: `want[0]` is looked at in every cycle
	found:   [dynamic]Watch_Entry, // stamps the worker observed as changed
	pending: bool, // atomic: `found` is non-empty
	// What the worker's own temp arena still holds at the end of a cycle, and how
	// many cycles it has run (both atomic; watchtest reads them -- audit).
	temp_held: int,
	cycles:    int,
	// The wait between cycles; 0 is WATCH_INTERVAL_MS. Only watchtest sets it.
	interval_ms: int,
}

// Bytes the calling thread's default temp arena holds right now; 0 when the
// context's temp allocator is something else.
watch_temp_used :: proc() -> int {
	ta := context.temp_allocator
	if ta.procedure != runtime.default_temp_allocator_proc || ta.data == nil {return 0}
	return int((^runtime.Default_Temp_Allocator)(ta.data).arena.total_used)
}

watcher_start :: proc(w: ^Watcher) {
	w.th = thread.create_and_start_with_data(w, watch_worker)
}

// Cancel and join. The post is what makes the join cheap: without it the worker
// only notices `cancel` when its next sleep slice expires, which measured a
// median 18-27 ms and a worst case of 58 ms on the exit path -- for a thread
// whose entire remaining job is to notice a flag and return.
//
// The store must precede the post: the worker rechecks `cancel` after waking,
// and a post observed before the store would send it round for another full
// cycle of stats.
watcher_stop :: proc(w: ^Watcher) {
	if w.th == nil {return}
	intrinsics.atomic_store(&w.cancel, true)
	sync.sema_post(&w.wake)
	thread.join(w.th)
	thread.destroy(w.th)
	w.th = nil
	sync.mutex_lock(&w.mu)
	for e in w.want {delete(e.path)}
	for e in w.found {delete(e.path)}
	delete(w.want)
	delete(w.found)
	sync.mutex_unlock(&w.mu)
}

// Publish the current watch list. Called once per frame from the main thread;
// paths are cloned so the worker never aliases doc.path (freed on save/close). An entry
// whose path is the same as in the last frame keeps its copy: with many tabs, that is all.
watcher_publish :: proc(w: ^Watcher, app: ^App) {
	if w.th == nil {return}
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)
	n := 0
	put :: proc(w: ^Watcher, app: ^App, slot: int, n: ^int) {
		if slot < 0 || slot >= len(app.docs) {return}
		d := app.docs[slot]
		if d == nil || d.path == "" || d.later != nil {return} // not read yet: what is read is the newest
		if n^ == len(w.want) {append(&w.want, Watch_Entry{})}
		if n^ == len(w.want) {return} // no memory: the next frame tries again
		e := &w.want[n^]
		if e.path != d.path {
			delete(e.path)
			e.path = strings.clone(d.path)
		}
		e.slot, e.gen, e.stamp = slot, d.gen, watch_stamp_of(d)
		n^ += 1
	}
	// THE ACTIVE DOCUMENT FIRST: an external change to it is the case where missing it
	// costs the most, because that is the buffer the user is about to save over. The rest
	// in slot order, and not the active one again: it would be reported twice.
	put(w, app, app.active, &n)
	w.lead = n > 0
	for _, slot in app.docs {
		if slot != app.active {put(w, app, slot, &n)}
	}
	for len(w.want) > n {
		e := pop(&w.want)
		delete(e.path)
	}
}

// Which entries of a list of `n` the next cycle looks at: the first one when it `leads`, and
// then the others in turn, from where the last cycle ended (`next`). Appends indexes.
watch_turn :: proc(n: int, leads: bool, next: ^int, out: ^[dynamic]int) {
	if n <= WATCH_PER_CYCLE {
		for i in 0 ..< n {append(out, i)}
		return
	}
	first := 1 if leads else 0
	if leads {append(out, 0)}
	for _ in first ..< WATCH_PER_CYCLE {
		if next^ < first || next^ >= n {next^ = first}
		append(out, next^)
		next^ += 1
	}
}

// What the tab knows about its file, for the worker to compare with. A tab that was
// told its file is gone knows of no file: "still gone" is then no news, and the
// file being there again is -- also the same file with the same stamp, which a
// compare with the tab's own disk_stamp would never report, so the tab would call
// it gone for good (doc_take_disk_report).
@(optimization_mode = "favor_size")
watch_stamp_of :: proc(d: ^Document) -> plat.File_Stamp {
	return d.disk_stamp if !d.disk_gone else {}
}

// Drain what the worker saw. Returns entries whose stamp differs from the one
// the main thread published; the caller re-resolves the slot before acting.
watcher_take :: proc(w: ^Watcher, out: ^[dynamic]Watch_Entry) {
	if w.th == nil || !intrinsics.atomic_load(&w.pending) {return}
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)
	for e in w.found {append(out, e)} // path ownership transfers to the caller
	clear(&w.found)
	intrinsics.atomic_store(&w.pending, false)
}

// The worker's one decision: is `now` a change from the stamp we were given?
// Through plat.file_stamp_same, never ==. The poll's cheap stat has no file ID
// and a document's baseline usually has one (taken through the open's handle),
// and == would call every such tab changed on every poll -- telling the user to
// reload away the work hot exit had just restored. Its own proc so diskstamptest
// asks the exact question the worker does.
watch_stamp_changed :: proc(now, seen: plat.File_Stamp) -> bool {
	return !plat.file_stamp_same(now, seen)
}

// One poll of one file, exactly as the worker makes it: the CHEAP stat first
// (no handle of ours -- plat.file_stamp says why, with the measurement), and the
// file's identity through a handle only once that has ALREADY seen a change, so
// the merge's identity gate (doc_absorb_append) has an ID to compare. A file
// that has not changed is never opened by the poll. Its own proc so the tests
// drive the poll the product runs.
watch_poll :: proc(path: string, seen: plat.File_Stamp) -> (now: plat.File_Stamp, changed: bool) {
	now = plat.file_stamp(path)
	if !watch_stamp_changed(now, seen) {return now, false}
	if now.ok && !plat.file_stamp_has_id(now) {
		if id := plat.file_stamp_id(path); id.ok {now = id}
	}
	return now, watch_stamp_changed(now, seen)
}

// Is this report about what the tab knows NOW? The worker looks at the file while the
// main thread saves to it, reads it again or takes an earlier report, and its answer
// comes after that. It compared the file with a version the tab knows no more, and it
// may have looked in the moment between the old file and the new one of Newtpad's own
// save, when there is none. The next poll compares with what the tab knows now.
watch_report_current :: proc(d: ^Document, c: Watch_Entry) -> bool {
	return c.seen == watch_stamp_of(d)
}

// Is nothing being made of the text of this tab that another text would spoil: a save, or
// other line endings? The report comes again.
watch_report_free :: proc(d: ^Document) -> bool {return save_run_of(d) == nil && !eol_run_on(d)}

// One report of the worker, as the frame loop takes it. True when the session must be
// written again: the tab's file is gone, is back, or changed.
watch_report_take :: proc(a: ^App, d: ^Document, c: Watch_Entry, t: ^plat.Text) -> bool {
	// While the tab is saved, the landing looks at the file itself (save_run_finish), and
	// taking in what is new there would only make the text another one than the one written.
	if !watch_report_current(d, c) || !watch_report_free(d) {return false}
	was_gone := d.disk_gone
	if !doc_take_disk_report(d, c.stamp, t) {return false}
	if was_gone && c.stamp.ok {disk_remade_notice(a, d)}
	return true
}

// A file that was there and is not is looked at again after this long, before the
// worker says that it is gone. Programs save by deleting or renaming the old file
// first, and a look in between must not turn an ordinary save into "deleted and made
// again" (doc_take_disk_report).
WATCH_GONE_AGAIN_MS :: 200

@(private = "file")
@(optimization_mode = "favor_size")
watch_worker :: proc(data: rawptr) {
	w := (^Watcher)(data)
	local: [dynamic]Watch_Entry
	turn: [dynamic]int
	next := 0
	defer delete(local)
	defer delete(turn)
	cycle: for !intrinsics.atomic_load(&w.cancel) {
		// Copy the request list, then stat with the lock released — a stat can
		// block for many seconds on an unreachable share and must not hold the
		// main thread out of the mutex while it does.
		sync.mutex_lock(&w.mu)
		for e in local {delete(e.path)}
		clear(&local)
		clear(&turn)
		watch_turn(len(w.want), w.lead, &next, &turn)
		for i in turn {
			e := w.want[i]
			p := strings.clone(e.path)
			if p == "" {continue} // no memory: no path is no answer about the file
			append(&local, Watch_Entry{e.slot, e.gen, p, e.stamp, {}})
		}
		sync.mutex_unlock(&w.mu)

		ms := WATCH_INTERVAL_MS if w.interval_ms <= 0 else w.interval_ms
		again := false
		for pass in 0 ..< 2 {
			if pass == 1 {
				if !again {break}
				sync.sema_wait_with_timeout(&w.wake, time.Duration(min(ms, WATCH_GONE_AGAIN_MS)) * time.Millisecond)
				if intrinsics.atomic_load(&w.cancel) {break cycle} // that was watcher_stop's post
			}
			for &e in local {
				if intrinsics.atomic_load(&w.cancel) {break}
				now, changed := watch_poll(e.path, e.stamp)
				if !changed {continue}
				if pass == 0 && !now.ok {
					again = true
					continue
				}
				sync.mutex_lock(&w.mu)
				append(&w.found, Watch_Entry{e.slot, e.gen, strings.clone(e.path), now, e.stamp})
				sync.mutex_unlock(&w.mu)
				intrinsics.atomic_store(&w.pending, true)
				e.stamp = now // don't re-report the same change every cycle
			}
		}

		// THIS THREAD'S temp arena, every cycle. plat.file_stamp's
		// wide path goes on context.temp_allocator, and the frame loop's free_all
		// frees only the MAIN thread's -- this one belongs to the worker and nothing
		// freed it, so it grew ~54 B per stat forever: about 63 MB a day with six
		// tabs open. Nothing temp-allocated outlives a cycle (paths are cloned to
		// the heap, stamps are values).
		free_all(context.temp_allocator)
		intrinsics.atomic_store(&w.temp_held, watch_temp_used())
		intrinsics.atomic_add(&w.cycles, 1)

		// Wait out the poll interval, but wake instantly when watcher_stop posts.
		//
		// This used to be twenty 50 ms sleeps with a cancel check between them, so
		// shutdown paid whatever was left of the current slice -- a measured 18-27 ms
		// median, 58 ms worst, purely waiting for a sleep to end. It also woke this
		// thread 20 times a second forever to test one flag. One signaled wait is
		// both faster to cancel and one wakeup per second instead of twenty.
		sync.sema_wait_with_timeout(&w.wake, time.Duration(ms) * time.Millisecond)
	}
	for e in local {delete(e.path)}
}

// Once per frame, after the draw: a tab whose file could not be read, or is another one now,
// is put right (doc_recover_from_fault). The tab in front, and ONE of the others: each can
// mean that a file is opened again. A tab whose file is not read yet has nothing to put
// right, and is not read for this.
faults_frame :: proc(a: ^App) {
	front := app_active(a)
	if front != nil && doc_fault_pending(front) {
		doc_recover_from_fault(front)
		fmt.eprintln("Newtpad: file changed on disk mid-read; showing a recovered copy")
	}
	for d in a.docs {
		if d == nil || d == front || doc_unread(d) || !doc_fault_pending(d) {continue}
		rev, was := d.revision, d.recovered
		doc_recover_from_fault(d)
		if d.revision != rev || d.recovered != was {return}
	}
}
