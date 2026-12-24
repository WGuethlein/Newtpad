// Layer: program -- a save that goes on beside the window.
//
// A save of a large file, or of any file on a slow disk, takes seconds. The main thread
// waits SAVE_WAIT_MS for it, and an ordinary save is done by then: it ends at once, with
// nothing on the screen. A longer one goes on: the tab says "Saving, 40%" with Cancel, and
// the person reads, scrolls and types.
//
//   start    main thread   every question a save asks, the view of the text, the new file
//   write    a worker      reads the view, writes the new file beside the old one, flushes
//   landing  main thread   looks at the target again, replaces it, and marks the tab
//
// THE OLD FILE IS TOUCHED IN THE LANDING ONLY (save_run_finish), in one step with the mark
// "saved". Until then anything can stop the save, and nothing has happened: the new file
// has the "delete when closed" mark, so it goes with the process too.
//
// WHAT IS WRITTEN IS THE TEXT OF THE START. What is typed after it stays in the tab, and
// the tab stays unsaved: every state of a text has its own number (Document.state_id), and
// the file is said to hold the number of the start. So no key is refused and no text is
// called saved that is not.
//
// What each event does while a save runs is a table, in
// the design notes.
//
// THE MAIN THREAD NEVER WAITS FOR A WORKER THAT CAN BE STUCK. A disk or a server that does
// not answer holds a write for a minute. So Cancel, and whatever ends a tab or its text
// (doc_close), let go of the save at once (save_run_let_go): it can never land any more, and
// for the tab it is over. The worker ends when Windows gives its write back, and takes its
// new file along. If the document closes before that, the memory and the file that the
// worker still reads stay for it (Save_Keep).
//
// Not here, and on the main thread as ever: a save into the file itself (doc_save_into),
// one without memory for its buffers, one of a tab whose original is damaged.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

SAVE_WAIT_MS :: 100
SAVE_ROW_MS :: 300 // a save shorter than this shows no row: it would only flash

// How long the main thread waits before a save goes on beside the window. 0: every save
// runs on the main thread (a headless mode; doc_save_err always). Negative: a worker writes,
// and the main thread waits to the end. main.odin sets SAVE_WAIT_MS.
g_save_wait_ms: int

// For the save of a file that another program changed (Question_Kind.Save_Changed).
Save_Over :: enum u8 {
	No, // nobody was asked, or not about this save
	Dialog, // nobody; the file as it was when the person chose it for a Save as is in Document.save_over
	That_One, // "Save over it", about one version: Document.save_over
	Any, // ...and once more, about a newer one: whatever is there. So a log that grows can be saved
}

Save_Run :: struct {
	doc:         ^Document, // it stops the save before it closes or takes another text
	gen:         u64,
	path:        string, // heap: the name the tab gets
	t:           plat.Save_Target, // `real` on the heap
	what:        Save_Text,
	expect:      plat.Commit_Expect, // the version of the target that it may replace
	own:         bool, // the target is the tab's own file
	over:        Save_Over,
	source:      Save_Source, // the original, when it reads that itself, at least at its start
	pin:         bool, // the safe copy of the original counts in the progress
	skip_damaged, skip_lossy: bool, // answered at the start
	after:       Save_After,
	again:       bool, // Save was pressed again, for a newer text
	tries:       int, // how often it began again because the file moved (save_moved)
	taken:       bool, // the new file is not this save's any more: in place, or thrown away
	started:     time.Tick,
	tmp:         string, // heap: the new file, and which one it is
	tmp_is:      plat.File_Stamp,
	note:        string, // heap: the note on disk about it (save_note_write)
	keep:        ^Save_Keep, // what a closed document left for the worker
	// The worker's: nothing of it is touched here until `done`.
	view:        base.Piece_Table,
	fsrc:        ^plat.File_Source,
	bufs:        Save_Bufs,
	aw:          plat.Atomic_Write,
	sum:         Save_Sum,
	out:         Save_Outcome,
	push:        Save_Push,
	th:          ^thread.Thread,
	woke:        sync.Sema,
	io_mu:       sync.Mutex, // guards io_in (save_run_io)
	io_in:       bool,
	cancel, done: bool, // atomic
	pos:         int, // atomic: bytes of the text written
}

// (`path`, `t`, `before`, `over` and the like are a save's; a backup has none of them.)

// What the views of a closed document name: its text, and the file it is read from.
Save_Keep :: struct {
	users:      int,
	pt:         base.Piece_Table,
	original:   []u8,
	owned_orig: bool,
	fv:         plat.File_View,
	fsrc:       ^plat.File_Source,
}

// How often the bytes go from the cache to the disk. Without it the cache takes a whole
// file in a second, and the flush at the end stands at "99%" for a minute.
Save_Push :: struct {
	since, step: int,
}
SAVE_PUSH_MIN :: 1 << 20
SAVE_PUSH_MAX :: 256 << 20

// The saves that run, oldest first. Main thread.
@(private = "file")
g_saves: [dynamic]^Save_Run
// The ones that were let go of, and whose worker has not ended: saves and backups.
@(private = "file")
g_saves_gone: [dynamic]^Save_Run
// Tabs whose text went while they were being saved: said in the next frame.
@(private = "file")
Save_Lost :: struct {
	gen:  u64,
	path: string, // heap
}
@(private = "file")
g_saves_lost: [dynamic]Save_Lost

when NEWTPAD_TESTS {
	// Every save waits this long for each megabyte, as on a slow stick. Not a backup.
	save_slow_ms_per_mb: int
	// Runs on the worker before each piece, with the bytes written so far.
	save_run_hook: proc(pos: int)
	// Runs in the landing: 0 before the checks, 1 after them, right before the replacement.
	save_land_hook: proc(step: int)
	save_runs_started: int
	save_unstick_off:  bool // a write that not even thread_io_cancel ends
	// The worker writes every piece into this pipe too, which nobody reads: a write that
	// Windows does not give back (plat.pipe_stuck_for_test).
	save_stuck_pipe: rawptr
	save_runs_gone :: proc() -> int {return len(g_saves_gone)}
	// The tabs of a test are gone: wait for the workers that were let go of.
	save_runs_settle_for_test :: proc() -> bool {
		for l in g_saves_lost {delete(l.path)}
		clear(&g_saves_lost)
		for i := 0; len(g_saves_gone) > 0 && i < 10_000; i += 1 {
			save_runs_reap()
			time.sleep(time.Millisecond)
		}
		return len(g_saves_gone) == 0
	}
}

@(optimization_mode = "favor_size")
save_run_of :: #force_no_inline proc(d: ^Document) -> ^Save_Run {
	for r in g_saves {if r.doc == d && d != nil {return r}}
	return nil
}

// Does a worker of this file read a view of the text?
@(optimization_mode = "favor_size")
save_run_reads :: #force_no_inline proc(d: ^Document) -> bool {
	for list in ([][dynamic]^Save_Run{g_backups, g_saves_gone}) {
		for r in list {if r.doc == d && d != nil {return true}}
	}
	return save_run_of(d) != nil
}

save_run_any :: proc() -> bool {return len(g_saves) > 0 || len(g_saves_lost) > 0}

// ...or a backup: is there work for save_run_frame?
save_run_work :: proc() -> bool {return save_run_any() || len(g_backups) > 0 || len(g_saves_gone) > 0}

// --- the worker -----------------------------------------------------------------------

@(private = "file")
save_run_worker :: proc(data: rawptr) {
	r := (^Save_Run)(data)
	if r.fsrc != nil {plat.file_source_hold(r.fsrc)}
	r.sum, r.out = save_pieces(&r.bufs, r.what.form, r.what.length, r, save_run_read, r, save_run_put)
	if r.view.fault {r.out = {err = .Source_Changed, code = plat.file_source_failure(r.fsrc) if r.fsrc != nil else 0}}
	if r.fsrc != nil {plat.file_source_release(r.fsrc)}
	if r.out.err == .None && plat.atomic_write_size(&r.aw) != r.sum.written {r.out = {err = .Incomplete}}
	if r.out.err == .None && save_run_io(r, true) {
		plat.atomic_write_flush(&r.aw)
		save_run_io(r, false)
	}
	// The one who wrote the file lets go of it: that can wait for the disk too.
	if r.out.err != .None || intrinsics.atomic_load(&r.cancel) {save_run_drop(r)}
	intrinsics.atomic_store(&r.done, true)
	sync.sema_post(&r.woke)
}

// The worker goes into a write or a flush of the new file (`begin`), or comes out of it.
// False: the save is over, and nothing more is written.
//
// WHY A LOCK. plat.thread_io_cancel ends whatever the thread waits for in Windows. While
// save_run_unstick holds the lock the worker can be in the write to the new file, or wait
// for the lock, and nowhere else. An open of the ORIGINAL that were ended so would look like a
// file that cannot be read, and the tab would be marked for it.
@(private = "file")
save_run_io :: proc(r: ^Save_Run, begin: bool) -> bool {
	sync.guard(&r.io_mu)
	if begin && intrinsics.atomic_load(&r.cancel) {return false}
	r.io_in = begin
	return true
}

// End the write that the worker is in, if it is in one. Only for a save that is over. Again and
// again until the worker has ended: it can be on its way into the write.
@(private = "file")
save_run_unstick :: proc(r: ^Save_Run) {
	when NEWTPAD_TESTS {if save_unstick_off {return}}
	sync.guard(&r.io_mu)
	if r.io_in {plat.thread_io_cancel(r.th.win32_thread)}
}

@(private = "file")
@(optimization_mode = "favor_size")
save_run_read :: proc(src: rawptr, at: int, dst: []u8) -> int {
	r := (^Save_Run)(src)
	when NEWTPAD_TESTS {
		if save_run_hook != nil {save_run_hook(at)}
		if save_slow_ms_per_mb > 0 && r.path != "" {time.sleep(time.Duration(save_slow_ms_per_mb) * time.Millisecond)}
	}
	for tries := 0; !intrinsics.atomic_load(&r.cancel); tries += 1 {
		n := base.pt_read(&r.view, at, dst)
		if !r.view.fault {return n}
		// Another program has the original open for itself, often only for a moment, as the
		// safe copy waits for it too (pin_worker). Anything else is final.
		if r.fsrc == nil || tries >= 20 || plat.file_source_state(r.fsrc) >= .Changed {return 0}
		r.view.fault = false
		time.sleep(50 * time.Millisecond)
	}
	return 0
}

@(private = "file")
@(optimization_mode = "favor_size")
save_run_put :: proc(sink: rawptr, text, bytes: []u8) -> bool {
	r := (^Save_Run)(sink)
	if !save_run_io(r, true) {return false}
	ok := save_run_put_now(r, bytes)
	code := plat.last_error()
	save_run_io(r, false)
	plat.last_error_set(code) // the lock can have changed it, and it is the reason for the person
	if !ok {return false}
	intrinsics.atomic_add(&r.pos, len(text))
	return true
}

@(private = "file")
save_run_put_now :: proc(r: ^Save_Run, bytes: []u8) -> bool {
	when NEWTPAD_TESTS {if save_stuck_pipe != nil && r.path != "" && !plat.pipe_write_for_test(save_stuck_pipe, bytes) {return false}}
	if !save_beside_put(&r.aw, bytes) {return false}
	p := &r.push
	p.since += len(bytes)
	if p.since < p.step {return true}
	t := base.tick()
	if !plat.atomic_write_push(&r.aw) {return false}
	// About five times a second, at the speed that this disk has.
	ms := time.duration_milliseconds(time.tick_since(t))
	if ms < 100 {p.step = min(p.step * 2, SAVE_PUSH_MAX)}
	if ms > 400 {p.step = max(p.step / 2, SAVE_PUSH_MIN)}
	p.since = 0
	return true
}

// Has the tab no text yet, because its file is not read (a tab of the last session that
// nobody looked at)? Its text is empty and says nothing: written, it would empty the file.
// Every way to a file asks here: save_request, doc_save_to, save_run_start, backup_run_goes.
doc_unread :: proc(d: ^Document) -> bool {
	return !tab_has_text(d)
}

// --- the start ------------------------------------------------------------------------

// Begin the save of `doc` as `path`, once every question about it is answered
// (save_request). `ran` false: nothing was begun, and the caller saves on this thread.
@(optimization_mode = "favor_size")
save_run_start :: proc(app: ^App, doc: ^Document, path: string, t: plat.Save_Target, w: ^plat.Window, own: bool, expect: plat.Commit_Expect, over: Save_Over, after: Save_After, skip_damaged, skip_lossy: bool) -> (res: Save_Result, ran: bool) {
	if g_save_wait_ms == 0 || app == nil || doc_unread(doc) || t.in_place || doc.src_damaged || doc.recovered || base.pt_faulted(&doc.pt) || doc_save_nothing(doc, path) {return}
	if doc.fsrc != nil && (own || save_run_history(doc)) {doc_pin_ask(doc)}
	doc_save_form(doc)
	doc_run_end(doc) // the state that is written is one an undo stops at
	r := new(Save_Run)
	if r == nil {return}
	r.doc, r.gen, r.t, r.own, r.over, r.after = doc, doc.gen, t, own, over, after
	r.skip_damaged, r.skip_lossy = skip_damaged, skip_lossy
	r.what = save_text(doc)
	r.path, r.t.real = strings.clone(path), strings.clone(t.real)
	r.expect = expect
	r.tries = g_save_again
	r.fsrc = doc.fsrc
	r.pin = save_run_pin_runs(r)
	r.source = save_source_begin(doc)
	r.push.step = 8 * SAVE_PUSH_MIN
	r.started = base.tick()
	r.bufs = save_bufs_make(r.what.form.enc)
	view_ok, aw_ok: bool
	r.view, view_ok = base.pt_view(&doc.pt)
	if view_ok && !r.bufs.fixed && len(r.path) == len(path) && len(r.t.real) == len(t.real) {r.aw, aw_ok = plat.atomic_write_begin(r.t.real, vanishes = true)}
	r.aw.expect = expect
	r.aw.old_gone = doc.save_kept != "" && save_same_path(path, doc.path)
	// (A folder that takes no new file, and every other reason: the save on this thread meets
	// it again, and has the answer.)
	if !aw_ok || !save_run_go(r, &g_saves) {
		save_run_free(r)
		return
	}
	when NEWTPAD_TESTS {save_runs_started += 1}
	for !save_run_ready(r) {
		if g_save_wait_ms > 0 && time.duration_milliseconds(time.tick_since(r.started)) >= f64(g_save_wait_ms) {
			save_note_write(r)
			return .Running, true
		}
		sync.sema_wait_with_timeout(&r.woke, time.Millisecond)
	}
	return save_run_finish(app, r, w), true
}

// The worker starts, once the save is in its list: one that nobody knows of would go on
// reading a text that is gone.
@(private = "file")
@(optimization_mode = "favor_size")
save_run_go :: proc(r: ^Save_Run, list: ^[dynamic]^Save_Run) -> bool {
	// (Room for it among the ones that were let go of: that must not fail later.)
	r.tmp, r.tmp_is = strings.clone(r.aw.tmp), plat.atomic_write_stamp(&r.aw)
	room := reserve(&g_saves_gone, len(g_saves_gone) + len(g_saves) + len(g_backups) + 1) == nil
	if n, _ := append(list, r); n == 1 && room {
		r.th = thread.create_and_start_with_data(r, save_run_worker)
		if r.th != nil {return true}
	}
	for len(list) > 0 && list[len(list) - 1] == r {pop(list)}
	plat.atomic_write_abort(&r.aw)
	return false
}

// Does the safe copy of the original still run? A landing over the tab's own file waits
// for it (doc_pin_settle has the reason): the undo history reads the old file.
@(private = "file")
save_run_pin_runs :: proc(r: ^Save_Run) -> bool {
	if r.fsrc == nil || plat.file_source_pinned(r.fsrc) {return false}
	st, _, _, _ := plat.file_source_pin_poll(r.fsrc)
	return st == .Running
}

// Can it land, or has it ended otherwise? A text with something typed in it needs the safe
// copy after a Save as too: nobody watches the old file from then on.
@(private = "file")
@(optimization_mode = "favor_size")
save_run_ready :: proc(r: ^Save_Run) -> bool {
	if !intrinsics.atomic_load(&r.done) {return false}
	if r.out.err != .None {return true}
	if save_source_waits(r.doc, r.source) {return false}
	if r.fsrc != nil && save_run_history(r.doc) {doc_pin_begin(r.doc)} // only the first time
	return !save_run_pin_runs(r)
}

// Is there a text of this tab that is not in its file?
@(private = "file")
save_run_history :: proc(d: ^Document) -> bool {return d.modified || len(d.undo) > 0 || len(d.redo) > 0}

// --- the landing ----------------------------------------------------------------------

// The worker has ended, and the save lands or does not. THE ONE PLACE that replaces the file.
@(private = "file")
@(optimization_mode = "favor_size")
save_run_finish :: proc(app: ^App, r: ^Save_Run, w: ^plat.Window) -> (res: Save_Result) {
	save_run_join(r)
	defer save_run_free(r)
	tries := g_save_again
	g_save_again = r.tries
	defer g_save_again = tries
	doc := r.doc
	path := strings.clone(r.path, context.temp_allocator)
	real := strings.clone(r.t.real, context.temp_allocator)
	after := r.after
	if app.closing {after = .Close_Both if save_closes_tab(after) else .Close_Window}
	defer save_run_drop(r)
	slot := app.active
	for d, i in app.docs {if d == doc {slot = i}}
	// The window closes only after a save that worked.
	defer if app.closing && res == .Failed {window_close_stop(app, slot)}

	if ms := time.duration_milliseconds(time.tick_since(r.started)); ms > SAVE_ROW_MS {
		base.log_info("a save of %d bytes ran beside the window for %.0f ms: %v", r.what.length, ms, r.out.err)
	}
	when NEWTPAD_TESTS {if save_land_hook != nil {save_land_hook(0)}}
	if r.out.err != .None {
		out := r.out
		doc_save_failed(doc, path, r.t, &out)
		return save_done(app, doc, path, out, .None, w)
	}

	// The target, as it is now. A link that leads elsewhere, a second name of the file, a file
	// that is read-only: the save begins again, by the rules for that. So it does when another
	// program changed the tab's own file, and then it asks.
	t := plat.save_target(path)
	if t.err != .None {return save_done(app, doc, path, {err = t.err, code = t.code}, .None, w)}
	// (atomic_write_commit looks once more, as the last thing it does.)
	changed := !plat.commit_expect_holds(t.real, r.expect)
	if t.real != real || t.in_place || changed {
		save_run_drop(r) // first: its room on the disk
		if changed && t.real == real {return save_moved(app, doc, path, real, w, r.own, after, r.skip_damaged, r.skip_lossy, r.over)}
		return save_request(app, doc, path, w, after, r.skip_damaged, r.skip_lossy, r.over)
	}
	// (The tab's own file, with a safe copy by now: the look above has seen it.)
	if !(r.own && r.fsrc != nil && plat.file_source_pinned(r.fsrc)) && !save_source_whole(r.source) {
		if save_source_early(r.source) && save_source_hashed(doc) && plat.file_source_state(r.fsrc) < .Changed {
			save_run_drop(r)
			return save_request(app, doc, path, w, after, r.skip_damaged, r.skip_lossy, r.over)
		}
		return save_done(app, doc, path, {err = .Source_Changed}, .None, w)
	}
	// What is being typed in a cell of a table, in any tab, is text that no file has: into the
	// text with it, before anything below asks whether a text is newer or may be read again.
	app_settle_cell_edits(app)
	if !save_secure_others(app, doc, path) {return .Failed}

	// The tab's original, as doc_save_before has it. A text that is newer than the one that was
	// written cannot be read again from the file: without the safe copy it would be lost. So
	// this save is given up for one of the text as it is now, on this thread.
	newer := !save_text_same(doc, r.what)
	reread := doc.src_damaged || doc.recovered
	if doc.fsrc != nil && !reread {
		switch {
		case r.own || save_run_history(doc):
			reread = !plat.file_source_pinned(doc.fsrc)
		case plat.save_target_near(t):
			reread = true
		case:
			doc_pin_begin(doc)
		}
	}
	if reread && newer {
		if r.own {
			save_run_drop(r)
			out := doc_save_to(doc, path, t, app, r.expect)
			if out.err == .Target_Changed {return save_moved(app, doc, path, real, w, r.own, after, r.skip_damaged, r.skip_lossy, r.over)}
			return save_done(app, doc, path, out, after, w)
		}
		reread = false // another file: the original is where it was
	}

	when NEWTPAD_TESTS {if save_land_hook != nil {save_land_hook(1)}}
	half := half_saved_of(t)
	out: Save_Outcome
	save_note_done(r) // it is whole: nobody may take it for half a file
	r.taken = true
	out.err = plat.atomic_write_commit(&r.aw, &out.kept)
	if out.err != .None {out.code = plat.last_error()}
	if out.err == .Target_Changed {return save_moved(app, doc, path, real, w, r.own, after, r.skip_damaged, r.skip_lossy, r.over)}
	doc_save_failed(doc, path, t, &out)
	if out.err != .None {return save_done(app, doc, path, out, .None, w)}
	doc_save_landed(doc, app, strings.clone(path), t, r.what, r.sum, half, reread)
	res = save_done(app, doc, path, out, .None if newer else after, w)
	if !newer {return}
	g_save_again = 0 // this one is done: what follows is another save
	if r.again {return save_request(app, doc, path, w, after)}
	if after == .Close_Tab {request_close_tab(app, slot, w)} // it asks about what was typed since
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
save_run_drop :: proc(r: ^Save_Run) {
	if !r.taken {plat.atomic_write_abort(&r.aw)}
	r.taken = true
}

// Only of a worker that has said `done`: it has nothing left to wait for.
@(private = "file")
@(optimization_mode = "favor_size")
save_run_join :: proc(r: ^Save_Run) {
	thread.join(r.th)
	thread.destroy(r.th)
	r.th = nil
	for list in ([]^[dynamic]^Save_Run{&g_saves, &g_backups, &g_saves_gone}) {
		for o, i in list {
			if o == r {
				ordered_remove(list, i)
				break
			}
		}
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
save_run_free :: proc(r: ^Save_Run) {
	save_note_done(r)
	base.pt_view_destroy(&r.view)
	save_bufs_free(&r.bufs)
	save_keep_free(r.keep)
	delete(r.tmp)
	delete(r.path)
	delete(r.t.real)
	free(r)
}

// Once per frame. True: a save ended, so the session is to be written, and the active tab
// can be another one.
save_run_frame :: proc(app: ^App, w: ^plat.Window) -> (ended: bool) {
	for l in g_saves_lost {
		for d in app.docs {if d != nil && d.gen == l.gen {report_save(app, {err = .Source_Changed}, l.path, d)}}
		delete(l.path)
	}
	clear(&g_saves_lost)
	save_runs_reap()
	ended = backup_runs_frame(app)
	for i := 0; i < len(g_saves); {
		r := g_saves[i]
		if !save_run_ready(r) {
			i += 1
			continue
		}
		save_run_finish(app, r, w) // it can begin another one, at the end of the list
		ended = true
	}
	return
}

// The wait of the frame loop while a save runs: its number goes on, and it lands.
save_run_wait_ms :: proc() -> (ms: int, ok: bool) {return 50 if save_run_any() || len(g_backups) > 0 else 250, save_run_work()}

// --- what stops it --------------------------------------------------------------------

// Cancel, from the row. For the tab the save is over now.
save_run_cancel :: proc(app: ^App, d: ^Document) {
	r := save_run_of(d)
	if r == nil {return}
	app_note_program(app, fmt.tprintf("The save of %s was canceled. Nothing changed on disk.", save_error_name(r.path)))
	save_run_let_go(r)
	// A close that waited for this save ends with it. One that begins later has no save to
	// wait for.
	if app.closing {
		for x, i in app.docs {if x == d {window_close_stop(app, i);break}}
	}
}

// This save, or backup, never lands. Its worker ends by itself (save_runs_reap).
@(private = "file")
@(optimization_mode = "favor_size")
save_run_let_go :: #force_no_inline proc(r: ^Save_Run) {
	intrinsics.atomic_store(&r.cancel, true)
	for list in ([]^[dynamic]^Save_Run{&g_saves, &g_backups}) {
		for o, i in list {if o == r {ordered_remove(list, i);break}}
	}
	append(&g_saves_gone, r) // there is room (save_run_go)
	save_run_unstick(r)
}

// Take away what has ended.
@(private = "file")
@(optimization_mode = "favor_size")
save_runs_reap :: proc() {
	for i := len(g_saves_gone) - 1; i >= 0; i -= 1 {
		r := g_saves_gone[i]
		if !intrinsics.atomic_load(&r.done) {
			save_run_unstick(r)
			continue
		}
		save_run_join(r)
		save_run_drop(r)
		save_run_free(r)
	}
}

// The document closes, or its text is read again (doc_close, first of all).
save_run_stop :: proc(d: ^Document) {
	for i := len(g_backups) - 1; i >= 0; i -= 1 {if g_backups[i].doc == d {save_run_let_go(g_backups[i])}}
	if r := save_run_of(d); r != nil {
		append(&g_saves_lost, Save_Lost{r.gen, strings.clone(r.path)})
		save_run_let_go(r)
	}
}

SAVE_LET_GO_MS :: 50 // nearly every worker ends in a few milliseconds

// ...and right before the memory of the text goes: a worker that has not ended keeps it, and
// the file it reads. The document has none of them any more then.
save_run_keep :: proc(d: ^Document) {
	t := base.tick()
	for save_run_reads(d) && time.duration_milliseconds(time.tick_since(t)) < SAVE_LET_GO_MS {
		save_runs_reap()
		if save_run_reads(d) {time.sleep(time.Millisecond)}
	}
	if !save_run_reads(d) {return}
	k := new(Save_Keep) // no memory for it: the text stays in memory for good
	if k != nil {k^ = {pt = d.pt, original = d.original, owned_orig = d.owned_orig, fv = d.fv, fsrc = d.fsrc}}
	for r in g_saves_gone {
		if r.doc != d {continue}
		r.doc, r.keep = nil, k
		if k != nil {k.users += 1}
	}
	if d.fsrc != nil {plat.file_source_pin_cancel(d.fsrc)}
	d.pt, d.original, d.owned_orig, d.fv, d.fsrc = {}, nil, false, {}, nil
}

@(private = "file")
save_keep_free :: proc(k: ^Save_Keep) {
	if k == nil {return}
	k.users -= 1
	if k.users > 0 {return}
	base.pt_destroy(&k.pt)
	if k.owned_orig {delete(k.original)}
	plat.file_close(&k.fv)
	plat.file_source_close(k.fsrc)
	free(k)
}

// --- a new file that nobody took away -----------------------------------------------------
//
// The "delete when closed" mark takes a new file along with its process. Not after a power
// cut, nor on a file system without the mark. So a save that takes long has a note on disk
// from its first tenth of a second until right before it lands: where its new file is, and
// which one. A later start deletes that very file, and never one that a landing had begun
// with: that one is whole, and can be the only copy of a text.

UNFINISHED_DIR :: "unfinished"

@(private = "file")
g_note_n: int

@(private = "file")
@(optimization_mode = "favor_size")
save_note_write :: proc(r: ^Save_Run) {
	if !plat.file_stamp_has_id(r.tmp_is) {return}
	root, ok := session_root()
	if !ok {return}
	dir := pjoin({root, UNFINISHED_DIR})
	if dir == "" {return}
	plat.dir_create(dir)
	g_note_n += 1
	p := pjoin({dir, fmt.tprintf("%d-%d", plat.process_id(), g_note_n)})
	body := fmt.tprintf("newtpad-unfinished 1\n%d %d\n%s", r.tmp_is.vol, transmute(u128)r.tmp_is.id, r.tmp)
	if p == "" || !strings.has_suffix(body, r.tmp) {return}
	if plat.file_write_atomic(p, transmute([]u8)body) {r.note = strings.clone(p)}
}

@(private = "file")
@(optimization_mode = "favor_size")
save_note_done :: proc(r: ^Save_Run) {
	if r.note == "" {return}
	plat.file_delete(r.note)
	delete(r.note)
	r.note = ""
}

// Once in a start, on a thread of its own: the file can be on a server that is away.
@(optimization_mode = "favor_size")
save_notes_sweep :: proc() {
	root, ok := session_root()
	if !ok {return}
	dir := pjoin({root, UNFINISHED_DIR})
	names, _ := plat.dir_entries(dir, context.temp_allocator)
	for n in names {
		p := pjoin({dir, n})
		head, _, _ := strings.partition(n, "-")
		pid, is := strconv.parse_u64(head)
		if !is || plat.process_alive(u32(pid)) {continue}
		b, rok := plat.file_read_all(p, context.temp_allocator)
		if !rok {continue}
		text := string(b)
		first, _ := strings.split_lines_iterator(&text)
		id, _ := strings.split_lines_iterator(&text)
		vol_s, _, id_s := strings.partition(id, " ")
		vol, vok := strconv.parse_u64(vol_s)
		num, nok := strconv.parse_u128(id_s)
		if first != "newtpad-unfinished 1" || !vok || !nok || !strings.has_suffix(text, ".newtpad~") {continue}
		now, why := plat.file_identity_why(text)
		if !now.ok && why != .Not_Found {continue} // away: the next start looks again
		if now.ok && plat.file_stamp_has_id(now) && now.vol == vol && now.id == transmute([16]u8)num && !plat.file_delete(text) {continue}
		plat.file_delete(p)
	}
}

// The window begins (main.odin).
save_run_on :: proc() {
	g_save_wait_ms = SAVE_WAIT_MS
	thread.create_and_start(save_notes_sweep, self_cleanup = true)
}

// --- the backup of a long text ---------------------------------------------------------
//
// The autosave's copy of an unsaved text (session_save) stood in the way for as long as a
// save. It is written by the same worker, from the same kind of view, and it lands in
// the same place of the frame. Nothing about it is on the screen. While one runs, the last
// good backup of the tab stays the one that session.txt names.
//
// Only the autosave does this. A close, a sign-out and every other session_save has to be
// complete when it returns: it stops these first and writes for itself.

BACKUP_BESIDE_MIN :: 4 << 20 // a shorter text is written in the time of a frame

@(private = "file")
g_backups: [dynamic]^Save_Run

when NEWTPAD_TESTS {
	// saveruntest makes every backup one of these.
	backup_beside_min := BACKUP_BESIDE_MIN
} else {
	backup_beside_min :: BACKUP_BESIDE_MIN
}

// Is the backup of `d` into `path` on its way? Begins it when it is not. False: the caller
// writes it.
backup_run_goes :: proc(d: ^Document, path: string) -> bool {
	for r in g_backups {if r.doc == d {return true}} // of an older text too: the next one follows it
	if g_save_wait_ms <= 0 || doc_unread(d) || d.pt.length < backup_beside_min || base.pt_faulted(&d.pt) {return false}
	r := new(Save_Run)
	if r == nil {return false}
	r.doc, r.fsrc, r.source = d, d.fsrc, save_source_begin(d)
	r.what = {form = {enc = .UTF8}, revision = d.revision, length = d.pt.length}
	r.push.step = 8 * SAVE_PUSH_MIN
	r.bufs = save_bufs_make(.UTF8)
	view_ok, aw_ok: bool
	r.view, view_ok = base.pt_view(&d.pt)
	if view_ok && !r.bufs.fixed {r.aw, aw_ok = plat.atomic_write_begin(path, vanishes = true)}
	if !aw_ok || !save_run_go(r, &g_backups) {
		save_run_free(r)
		return false
	}
	return true
}

// A save landed: what is being written is older than the file.
backup_run_void :: proc(d: ^Document) {
	for i := len(g_backups) - 1; i >= 0; i -= 1 {if g_backups[i].doc == d {save_run_let_go(g_backups[i])}}
}

backup_runs_stop :: proc() {
	for len(g_backups) > 0 {save_run_let_go(g_backups[len(g_backups) - 1])}
}

// True: one landed or failed, and session.txt is to be written.
@(private = "file")
backup_runs_frame :: proc(app: ^App) -> (ended: bool) {
	for i := len(g_backups) - 1; i >= 0; i -= 1 {
		r := g_backups[i]
		d := r.doc
		if !intrinsics.atomic_load(&r.done) || save_source_waits(d, r.source) {continue}
		// A text that could not be read whole is no backup, and the last one stays (session_save).
		// It is tried again by itself, later and later (backup_not_done), as after any other
		// failure: another program can have the original open for a while. Not when the original
		// is another text now: nothing brings the old one back, and the tab says so.
		save_run_join(r)
		if r.out.err == .None && !save_source_whole(r.source) {
			r.out = {err = .Source_Changed}
			// There is a safe copy now, or the hashes: once more. (Without them for good, it is a
			// failure like any other, with its pauses.)
			if plat.file_source_pinned(r.fsrc) || save_source_hashed(d) && save_source_early(r.source) {
				ended = true
				save_run_drop(r)
				save_run_free(r)
				continue
			}
		}
		if r.out.err != .Source_Changed || r.fsrc == nil || plat.file_source_state(r.fsrc) < .Changed {
			ended = true
			ok := r.out.err == .None && !r.taken
			if ok {
				r.taken = true
				ok = plat.atomic_write_commit(&r.aw) == .None
			}
			if ok {backup_done(d, r.what.revision, r.sum.written)} else {backup_not_done(d, base.tick())}
		}
		save_run_drop(r)
		save_run_free(r)
	}
	return
}

// --- what else a person does meanwhile ------------------------------------------------

// Save again, or Save as, while this tab is being saved, or while another tab is being saved
// to that file. `taken`: that is the answer, and nothing is to be begun.
save_run_meets :: proc(app: ^App, doc: ^Document, path, real: string, after: Save_After) -> (res: Save_Result, taken: bool) {
	for r in g_saves {
		if r.doc == doc {
			if save_same_path(path, r.path) {
				r.again = r.again || !save_text_same(doc, r.what)
				if after != .None {r.after = after}
				return .Running, true
			}
			save_run_busy(app, doc)
			return .Failed, true
		}
		if save_same_path(real, r.t.real) {
			app_note(app, fmt.tprintf("Another tab is being saved to %s at the moment. Try again when that is done.", save_error_name(path)))
			return .Failed, true
		}
	}
	return
}

// A command that would need another text, or another file, than the one being saved. True,
// with a note: not now.
@(optimization_mode = "favor_size")
save_run_busy :: proc(app: ^App, doc: ^Document) -> bool {
	r := save_run_of(doc)
	if r == nil {return false}
	app_note(app, fmt.tprintf("Newtpad is still saving %s. Wait until it is done, or cancel the save.", save_error_name(r.path)))
	return true
}

// The close of a tab waits for its save.
save_run_close_tab :: proc(d: ^Document) -> bool {
	r := save_run_of(d)
	if r == nil {return false}
	r.after = .Close_Tab
	return true
}

// ...and so does the close of the window, with the tab in front that it waits for.
// window_close_settle goes on with the close when no save is left.
save_run_close_window :: proc(app: ^App) -> bool {
	for r in g_saves {
		for d, i in app.docs {if d == r.doc && i != app.active {app_activate(app, i)}}
		app.closing = true
		return true
	}
	return false
}

// --- the row --------------------------------------------------------------------------

save_run_shows :: proc(d: ^Document) -> bool {
	r := save_run_of(d)
	return r != nil && time.duration_milliseconds(time.tick_since(r.started)) >= SAVE_ROW_MS
}

save_run_percent :: proc(r: ^Save_Run) -> int {
	done, total := i64(intrinsics.atomic_load(&r.pos)), i64(r.what.length)
	if r.pin && r.fsrc != nil {
		_, d, t, _ := plat.file_source_pin_poll(r.fsrc)
		done += t if plat.file_source_pinned(r.fsrc) else d
		total += t
	}
	return int(clamp(done * 100 / max(total, 1), 0, 99))
}

SAVE_CANCEL_LABEL :: "Cancel"

// What the row of the tab says.
save_run_text :: proc(a: ^App, d: ^Document) -> string {
	r := save_run_of(d)
	if r == nil {return ""}
	then := ""
	if a != nil && a.closing {
		then = " Newtpad closes when it is done."
	} else if save_closes_tab(r.after) {
		then = " The tab closes when it is done."
	}
	return fmt.tprintf("Saving, %d%%.%s", save_run_percent(r), then)
}
