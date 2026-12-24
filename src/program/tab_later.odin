// Layer: program -- tabs whose files are read after the first picture.
//
// A start needs the text of one tab: the one in front. The others are in the strip from the
// first frame, and their files are read by workers right after it, the nearest to the one
// in front first. A tab that is brought to the front before its turn is read at once.
//
// ONLY A TAB WITH NOTHING UNSAVED WAITS. Its text is in its file, and the session line that
// it came from says all the rest, so nothing can be lost while it waits. An unsaved text is
// in the session store and nowhere else, so it is read before the first frame, as ever
// (session_restore): 300 of them take 20 ms.
//
// WHAT A WAITING TAB IS: a Document with `later` set. Its path, place, view, bookmarks and
// disk_stamp are those of its session line, and its text is empty. So everything that asks a
// tab about these answers right without knowing: the strip, the palette, a tooltip, the save
// of the session, the crash journal, Reopen Closed Tab. `modified` is false and stays so.
// WHAT ASKS FOR THE TEXT has to know, and there are three ways:
//   - app_activate reads the file first (tab_load_now), so the tab in front is never waiting;
//   - Find in All Tabs does not count it (find_all_tick), and says that it is still
//     searching until it has; Replace All in every tab reads the file first;
//   - the watcher leaves it out: the file is read anyway, and what is read is the newest.
//
// WHEN MEMORY IS SHORT (memory_short) the workers stop, and go on when it is not. A thousand
// tabs of 15 MB are 15 GB; before, a start read them all. A tab that is needed is still read.
//
// IN A CAREFUL START (start_watch.odin) nobody reads them but the person who goes there.
//
// Files that do not open: their tabs go away, and ONE card names them, after the last one was
// tried (later_said). The one that a person goes to is said at once.
package main

import "base:intrinsics"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

Later_State :: enum i32 {
	Waiting,
	Taken, // somebody reads it now: a worker, or the main thread (tab_load_now)
	Read, // `doc` is the answer, or `why`
}

Later_Job :: struct {
	path:   string, // heap, the worker's own copy
	remote: bool, // not on a drive of this PC
	state:  Later_State, // atomic
	ok:     bool,
	why:    plat.Open_Why,
	doc:    ^Document, // heap, made by whoever reads the file
	rank:   int, // how far from the tab in front (later_rank)
	// The main thread's: the tab, nil when it was closed meanwhile.
	tab:    ^Document,
	id:     plat.File_Stamp, // the file's identity, asked for once (tab_later_id)
	asked:  bool,
}

// Three workers for the files of this PC, and two for the others. One file can take long: a
// share that does not answer, a cloud file that is fetched first. It holds up its own worker,
// and the next files go on.
LATER_LANES :: 5
LATER_HERE :: 3 // the first ones

Later_Tabs :: struct {
	on:     bool, // main.odin sets it; without it every tab is read at the start
	mu:     sync.Mutex, // guards `jobs` against the workers
	jobs:   [dynamic]^Later_Job,
	th:     [LATER_LANES]^thread.Thread,
	lane:   [LATER_LANES]Later_Lane,
	cancel: bool, // atomic
	ranks:  int, // given so far
	failed: [dynamic]Open_Failed, // to be said together
}

@(private = "file")
Later_Lane :: struct {
	l:      ^Later_Tabs,
	remote: bool,
	ended:  bool, // atomic: there was nothing more to take, or no memory for it
}

// How long one frame takes finished tabs in. At least one.
LATER_FRAME_MS :: 4

when NEWTPAD_TESTS {
	// Called on a worker before it reads a file: manytabstest holds it there.
	g_later_hook: proc(path: string)
}

// `d` (zero) as a waiting tab for the session line `l`. False without memory for it: the
// caller reads the file now.
tab_later_make :: proc(a: ^App, d: ^Document, l: ^Session_Line, stamp: plat.File_Stamp) -> bool {
	j := new(Later_Job)
	if j == nil {return false}
	path := strings.clone(l.path)
	j.path = strings.clone(l.path)
	marks := make([dynamic]int, 0, len(l.bookmarks))
	append(&marks, ..l.bookmarks)
	if len(path) != len(l.path) || len(j.path) != len(l.path) || len(marks) != len(l.bookmarks) || reserve(&a.later.jobs, max(len(a.later.jobs) + 1, 2 * len(a.later.jobs))) != nil {
		delete(path)
		delete(j.path)
		delete(marks)
		free(j)
		return false
	}
	doc_new_into(d)
	d.path, d.path_owned = path, true
	d.cursor, d.anchor, d.top = l.cursor, l.anchor, l.top
	d.wrap, d.field_wrap = l.wrap != 0, l.wrap == 2
	d.md_mode, d.table, d.table_header_mode = Md_Mode(l.md_mode), l.table, Table_Header_Mode(l.header_mode)
	when !HTML_VIEW {
		// A page waits as the text that it will be: no view switch in the footer meanwhile.
		if file_named_html(path) {d.md_mode, d.md_kept = .Off, d.md_mode}
	}
	d.enc, d.had_bom, d.eol = type_of(d.enc)(l.enc), l.bom, type_of(d.eol)(l.eol)
	d.bookmarks = marks
	d.disk_stamp = stamp
	j.remote = !plat.drive_is_fixed_live(path)
	j.tab = d
	d.later = j
	sync.mutex_lock(&a.later.mu)
	append(&a.later.jobs, j)
	sync.mutex_unlock(&a.later.mu)
	return true
}

// Nobody reads its file at the moment.
tab_later_waits :: proc(d: ^Document) -> bool {
	return d.later != nil && intrinsics.atomic_load(&d.later.state) == .Waiting
}

// Which file a waiting tab is about, whatever its path is spelled like. One open.
tab_later_id :: proc(d: ^Document) -> plat.File_Stamp {
	j := d.later
	if !j.asked {j.id, j.asked = plat.file_stamp_id(d.path), true}
	return j.id
}

@(private = "file")
later_take :: proc(j: ^Later_Job) -> bool {
	_, took := intrinsics.atomic_compare_exchange_strong(&j.state, .Waiting, .Taken)
	return took
}

// Read the file of a job that the caller has taken. The type of the document is the main
// thread's to decide (doc_type_resolve reads its tables), after the hand-over.
@(private = "file")
@(optimization_mode = "favor_size")
later_read :: proc(j: ^Later_Job) {
	j.doc = new(Document)
	if j.doc == nil {j.why = {err = .No_Memory}} else {j.ok = doc_open_into(j.doc, j.path, nil, &j.why, typed = false)}
	intrinsics.atomic_store(&j.state, .Read)
}

@(private = "file")
@(optimization_mode = "favor_size")
later_worker :: proc(data: rawptr) {
	lane := (^Later_Lane)(data)
	l := lane.l
	for {
		j: ^Later_Job
		sync.mutex_lock(&l.mu)
		if !intrinsics.atomic_load(&l.cancel) && !memory_short() {
			best: ^Later_Job
			for x in l.jobs {
				if x.remote == lane.remote && intrinsics.atomic_load(&x.state) == .Waiting && (best == nil || x.rank < best.rank) {best = x}
			}
			// The main thread can take it in this moment (tab_load_now): then there is no other
			// answer than to look again.
			if best != nil {
				if later_take(best) {j = best} else {
					sync.mutex_unlock(&l.mu)
					continue
				}
			}
		}
		sync.mutex_unlock(&l.mu)
		if j == nil {
			intrinsics.atomic_store(&lane.ended, true)
			return
		}
		when NEWTPAD_TESTS {start_crash_here("later")}
		when NEWTPAD_TESTS {if g_later_hook != nil {g_later_hook(j.path)}}
		later_read(j)
		free_all(context.temp_allocator)
	}
}

// The files are not read by themselves now.
later_paused :: proc() -> bool {return memory_short() || start_careful()}

// Once per frame, after the picture: start the workers, and put the files they have read
// into their tabs.
tabs_later_frame :: proc(a: ^App) {
	l := &a.later
	later_said(a)
	if len(l.jobs) == 0 {return}
	short := later_paused()
	for &th, i in l.th {
		if th != nil && intrinsics.atomic_load(&l.lane[i].ended) {
			thread.join(th)
			thread.destroy(th)
			th = nil
		}
		if th != nil || short {continue}
		any := false
		remote := i >= LATER_HERE
		for j in l.jobs {if j.remote == remote && intrinsics.atomic_load(&j.state) == .Waiting {any = true;break}}
		if !any {continue}
		l.lane[i] = {l, remote, false}
		th = thread.create_and_start_with_data(&l.lane[i], later_worker)
	}
	t0 := base.tick()
	for i := 0; i < len(l.jobs); {
		j := l.jobs[i]
		if intrinsics.atomic_load(&j.state) != .Read {
			i += 1
			continue
		}
		if d := j.tab; d != nil {
			for x, slot in a.docs {if x == d {tab_later_land(a, slot);break}} // takes the job off the list
		} else {
			later_free(l, j)
		}
		if time.duration_milliseconds(time.tick_since(t0)) > LATER_FRAME_MS {break}
	}
	if len(l.jobs) == 0 {
		later_join(l)
		later_said(a)
	}
}

// The files that did not open, once nobody reads any more: then it is one card, with up to
// three names and the number of the others (open_fails_say). While memory is short nobody
// reads, and what is known is said.
@(private = "file")
@(optimization_mode = "favor_size")
later_said :: proc(a: ^App) {
	l := &a.later
	if len(l.failed) == 0 {return}
	if len(l.jobs) > 0 {
		if !later_paused() {return}
		for j in l.jobs {if intrinsics.atomic_load(&j.state) != .Waiting {return}}
	}
	append(&a.open_failed, ..l.failed[:]) // with their heap paths
	clear(&l.failed)
}

// The tabs in `slots`, the nearest to the one in front first: their files are read in this
// order.
later_rank :: proc(a: ^App, slots: []int) {
	for s in slots {
		if d := a.docs[s]; d != nil && d.later != nil {
			d.later.rank = a.later.ranks
			a.later.ranks += 1
		}
	}
}

// THE ONE QUESTION for whoever takes the text of a tab somewhere: is it here? A tab whose file
// is still to be read has none, and its empty text is not the file's. tab_load_now gets it.
tab_has_text :: proc "contextless" (d: ^Document) -> bool {return d != nil && d.later == nil}

// How long the frame loop may sleep while tabs wait: a file was read, or one is being read.
tabs_later_wait_ms :: proc(a: ^App) -> (ms: int, ok: bool) {
	if len(a.later.jobs) == 0 {return}
	taken := false
	for j in a.later.jobs {
		#partial switch intrinsics.atomic_load(&j.state) {
		case .Read:
			return 1, true
		case .Taken:
			taken = true
		}
	}
	return 100, taken || !later_paused()
}

// The text of the tab in `slot`, now. True at once for a tab that has it. False: the file
// did not open, and the tab is gone. `asked`: a person went to it, and is told now.
@(optimization_mode = "favor_size")
tab_load_now :: proc(a: ^App, slot: int, asked := false) -> bool {
	d := a.docs[slot]
	if d == nil {return false}
	j := d.later
	if j == nil {return true}
	if later_take(j) {
		later_read(j)
	} else {
		// A worker is at it: as long as an open here would take.
		for intrinsics.atomic_load(&j.state) != .Read {time.sleep(time.Millisecond)}
	}
	return tab_later_land(a, slot, asked)
}

// Every waiting tab, now (tests; the driver's `wait idle` has its own way).
tabs_load_all :: proc(a: ^App) {
	for i in 0 ..< len(a.docs) {if a.docs[i] != nil {tab_load_now(a, i)}}
}

// A file was read: its document takes the tab's place, with the tab's own number (`gen`)
// and place in it. The address of the tab's Document stays.
@(private = "file")
@(optimization_mode = "favor_size")
tab_later_land :: proc(a: ^App, slot: int, asked := false) -> bool {
	d := a.docs[slot]
	j := d.later
	if !j.ok {
		append(&a.open_failed if asked else &a.later.failed, Open_Failed{strings.clone(j.path), j.why})
		app_drop(a, slot) // lets go of the job
		later_free(&a.later, j)
		return false
	}
	l := session_line_of(d, -1)
	marks := make([]int, len(d.bookmarks), context.temp_allocator)
	copy(marks, d.bookmarks[:])
	l.bookmarks = marks
	gen, rev, epoch := d.gen, d.revision, d.offset_epoch
	fresh := j.doc
	j.doc = nil
	doc_close(d) // the placeholder's own path and bookmarks; lets go of the job
	doc_move(d, fresh)
	free(fresh) // the box only
	d.gen = gen
	d.revision, d.offset_epoch = rev + 1, epoch + 1 // as a reload: another text at the same address
	if d.fsrc != nil {plat.file_source_own(d.fsrc)}
	doc_type_resolve(d, .Open)
	session_tab_place(d, &l, true, false)
	later_free(&a.later, j)
	return true
}

// The tab goes (doc_close). What a worker is reading for it is dropped by the next frame.
tab_later_let_go :: proc(d: ^Document) {
	j := d.later
	if j == nil {return}
	d.later = nil
	j.tab = nil
	if later_take(j) {intrinsics.atomic_store(&j.state, .Read)} // nobody reads it any more
}

// Not while a worker has it.
@(private = "file")
@(optimization_mode = "favor_size")
later_free :: proc(l: ^Later_Tabs, j: ^Later_Job) {
	sync.mutex_lock(&l.mu)
	for x, i in l.jobs {if x == j {ordered_remove(&l.jobs, i);break}}
	sync.mutex_unlock(&l.mu)
	if j.doc != nil {
		if j.ok {doc_close(j.doc)}
		free(j.doc)
	}
	delete(j.path)
	free(j)
}

@(private = "file")
@(optimization_mode = "favor_size")
later_join :: proc(l: ^Later_Tabs) {
	for &th in l.th {
		if th == nil {continue}
		thread.join(th)
		thread.destroy(th)
		th = nil
	}
}

// The window goes. Waits for a file that is being read, at most; the session is saved by
// then, and the exit watchdog is on.
tabs_later_stop :: proc(a: ^App) {
	l := &a.later
	intrinsics.atomic_store(&l.cancel, true)
	later_join(l)
	for d in a.docs {if d != nil {tab_later_let_go(d)}}
	for len(l.jobs) > 0 {later_free(l, l.jobs[len(l.jobs) - 1])}
	delete(l.jobs)
	l.jobs = nil
	for f in l.failed {delete(f.path)}
	delete(l.failed)
	l.failed = nil
}
