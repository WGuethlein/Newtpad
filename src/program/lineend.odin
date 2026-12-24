// Layer: program -- the "Line endings" command: every line break of a text becomes one of
// the other kind.
//
// An edit like any other: one undo step, over the whole text. What names a place in the text
// keeps its place, and the line count is right as it is: a line has one '\n' in both kinds.
//
// A WORKER WRITES THE NEW TEXT, from a view of the old one, as a save does (save_run.odin):
// 300 MB take a second. The main thread waits EOL_WAIT_MS, and nearly every text is done by
// then. (g_save_wait_ms 0: all of it on this thread.) A longer one goes on, and the tab
// says "Changing the line endings, 40%" with Cancel. The text changes in one step at the end
// (eol_run_land), so until then nothing has happened, and Cancel only throws the work away.
//
// AN EDIT MEANWHILE ENDS IT, with a note: the new text is that of the start, and what was
// typed is not in it. The key is never refused. What another program writes to the file
// waits, as it does for a save (watch_report_free).
package main

import "base:intrinsics"
import fmt "src:say"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

Eol_Result :: enum u8 {
	Converted, // some line breaks were of the other kind: one undo step
	Mode_Only, // no line break needed a change, and the mode was another one
	Same, // ...and neither did the mode
	Unreadable, // a read was refused: nothing changed
	File_Changed, // another program wrote to the file while it was read: nothing changed
	No_Memory, // nothing changed, and Document.no_memory has it said
}

EOL_WAIT_MS :: 50

// How much of the old text lies between two places that are known in the new one.
// The worker reads in it too: a read that covers a whole stride of the file is compared
// with its hash (file_source.odin).
EOL_STEP :: base.SRC_BLOCK

Eol_Run :: struct {
	doc:          ^Document, // doc_close stops the run first
	gen:          u64,
	to:           base.Line_Ending,
	revision:     u64, // the text that is read
	here:         bool, // all of it was in Newtpad's own hands at the start (doc_text_here)
	started:      time.Tick,
	// The worker's: nothing of it is touched here until `done`.
	view:         base.Piece_Table,
	fsrc:         ^plat.File_Source,
	out:          Eol_Result, // .Converted, .Same (nothing to rewrite), .Unreadable, .No_Memory
	text:         []u8, // heap: the new text
	at:           []int, // heap: where each EOL_STEP of the old text begins in it
	ckpts:        []Line_Ckpt, // heap: its line numbers
	ckpt_n:       int,
	th:           ^thread.Thread,
	woke:         sync.Sema,
	cancel, done: bool, // atomic
	pos:          int, // atomic: bytes read, of twice the text
}

// The runs of all tabs, one for each at most. Main thread.
@(private = "file")
g_eol_runs: [dynamic]^Eol_Run
// Tabs whose text was read again meanwhile: said in the next frame, by gen.
@(private = "file")
g_eol_lost: [dynamic]u64

when NEWTPAD_TESTS {
	// Runs on the worker before each piece.
	eol_run_hook: proc(pos: int)
}

@(private = "file")
@(optimization_mode = "favor_size")
eol_run_of :: #force_no_inline proc(d: ^Document) -> ^Eol_Run {
	for r in g_eol_runs {if r.doc == d && d != nil {return r}}
	return nil
}
eol_run_on :: proc(d: ^Document) -> bool {return eol_run_of(d) != nil}

// --- the worker -----------------------------------------------------------------------

@(private = "file")
eol_run_worker :: proc(data: rawptr) {
	r := (^Eol_Run)(data)
	r.out = eol_run_work(r) // (held since before the thread began: line_ending_dispatch)
	if r.fsrc != nil {plat.file_source_release(r.fsrc)}
	intrinsics.atomic_store(&r.done, true)
	sync.sema_post(&r.woke)
}

@(private = "file")
eol_run_work :: proc(r: ^Eol_Run) -> Eol_Result {
	count, ok := eol_run_pass(r, nil)
	if !ok {return .Unreadable}
	if (count.lf if r.to == .CRLF else count.crlf) == 0 {return .Same}
	r.at = make([]int, r.view.length / EOL_STEP + 1)
	r.ckpts = make([]Line_Ckpt, (count.out - 1) / LINE_CKPT_STRIDE + 1)
	text, err := mem.alloc_bytes_non_zeroed(count.out, 1)
	if err != nil || len(text) != count.out {return .No_Memory}
	r.text = text
	if len(r.at) == 0 || len(r.ckpts) == 0 {return .No_Memory}
	if _, ok = eol_run_pass(r, r.text); !ok {return .Unreadable}
	line := 0
	for &c, i in r.ckpts {
		if intrinsics.atomic_load(&r.cancel) {return .Unreadable}
		c = {offset = i * LINE_CKPT_STRIDE, line_no = line}
		for b in r.text[c.offset:min(c.offset + LINE_CKPT_STRIDE, len(r.text))] {if b == '\n' {line += 1}}
	}
	r.ckpt_n = len(r.ckpts)
	return .Converted
}

// Once over the whole text; into `dst`, or only counted. False when it was canceled or a read
// was refused: zeros are not the text.
@(private = "file")
eol_run_pass :: proc(r: ^Eol_Run, dst: []u8) -> (p: base.Eol_Pass, ok: bool) {
	p.to = r.to
	buf: [EOL_STEP]u8 // no memory of its own: this must not fail for want of it
	for pos, tries := 0, 0; pos < r.view.length; {
		if intrinsics.atomic_load(&r.cancel) {return}
		when NEWTPAD_TESTS {if eol_run_hook != nil {eol_run_hook(pos)}}
		n := base.pt_read(&r.view, pos, buf[:])
		if r.view.fault || n == 0 {
			// Another program has the file open for itself, often only for a moment
			// (save_run_read). Anything else is final.
			if n == 0 || r.fsrc == nil || tries >= 20 || plat.file_source_state(r.fsrc) >= .Changed {return}
			r.view.fault = false
			tries += 1
			time.sleep(50 * time.Millisecond)
			continue
		}
		if dst != nil {
			r.at[pos / EOL_STEP] = p.out
			// `dst` has the length that the first pass found. Another text needs another one.
			need := p
			base.eol_pass(&need, buf[:n], nil)
			if need.out + int(need.cr) > len(dst) {return}
		}
		base.eol_pass(&p, buf[:n], dst)
		pos += n
		intrinsics.atomic_add(&r.pos, n)
	}
	base.eol_pass_end(&p, dst)
	return p, dst == nil || p.out == len(dst)
}

// --- the start ------------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
eol_run_new :: proc(doc: ^Document, eol: base.Line_Ending) -> (r: ^Eol_Run) {
	r = new(Eol_Run)
	if r == nil {return}
	r.doc, r.gen, r.to, r.revision, r.fsrc = doc, doc.gen, eol, doc.revision, doc.fsrc
	r.started = base.tick()
	r.here = doc_text_here(doc)
	ok: bool
	if r.view, ok = base.pt_view(&doc.pt); !ok {
		eol_run_free(r)
		return nil
	}
	return
}

@(private = "file")
eol_run_free :: proc(r: ^Eol_Run) {
	base.pt_view_destroy(&r.view)
	delete(r.text)
	delete(r.at)
	delete(r.ckpts)
	free(r)
}

// Only the worker's end, or its cancel, is waited for: it looks at `cancel` after every
// EOL_STEP, and it reads memory or a file of a drive in this PC.
@(private = "file")
eol_run_end :: proc(r: ^Eol_Run, cancel: bool) {
	if cancel {intrinsics.atomic_store(&r.cancel, true)}
	if r.th != nil {
		thread.join(r.th)
		thread.destroy(r.th)
		r.th = nil
	}
	for o, i in g_eol_runs {if o == r {ordered_remove(&g_eol_runs, i);break}}
}

@(private = "file")
eol_index_ended :: proc(doc: ^Document) -> bool {return doc.idx.th == nil || doc_index_done(doc) || doc_index_faulted(doc)}

// The worker that counts the lines writes where the new line numbers go.
@(private = "file")
eol_run_ready :: proc(r: ^Eol_Run) -> bool {
	return intrinsics.atomic_load(&r.done) && (r.out == .Unreadable || r.out == .No_Memory || eol_index_ended(r.doc))
}

// All of it at once, on this thread: for a caller that has no frames.
//
// Every line break is looked at: the mode is what the first 4 KB said when the file was
// opened, so it cannot say that nothing is to do.
doc_set_line_ending :: proc(doc: ^Document, eol: base.Line_Ending) -> Eol_Result {
	if eol == .Mixed {return .Same}
	r := eol_run_new(doc, eol)
	if r == nil {
		doc.no_memory = true
		return .No_Memory
	}
	defer eol_run_free(r)
	r.out = eol_run_work(r)
	for r.out != .Unreadable && r.out != .No_Memory && !eol_index_ended(doc) {time.sleep(time.Millisecond)}
	return eol_run_land(r)
}

// The command. A conversion shows in the footer, and so does a mode that changed with no
// line break to rewrite. The rest changes nothing on the screen, so it is said.
@(optimization_mode = "favor_size")
line_ending_dispatch :: proc(app: ^App, doc: ^Document, eol: base.Line_Ending) {
	if doc == nil || doc.kind != .Text || eol == .Mixed {return}
	if r := eol_run_of(doc); r != nil {
		if r.to == eol {return} // that is what it does
		eol_run_end(r, true)
		eol_run_free(r)
	}
	if g_save_wait_ms == 0 {
		eol_run_say(app, eol, doc_set_line_ending(doc, eol))
		return
	}
	r := eol_run_new(doc, eol)
	if r != nil {
		if r.fsrc != nil {plat.file_source_hold(r.fsrc)} // from now on the file does not grow under the view
		if n, _ := append(&g_eol_runs, r); n == 1 {r.th = thread.create_and_start_with_data(r, eol_run_worker)}
		if r.th == nil {
			if r.fsrc != nil {plat.file_source_release(r.fsrc)}
			eol_run_end(r, false)
			eol_run_free(r)
			r = nil
		}
	}
	if r == nil {
		doc.no_memory = true
		return
	}
	for !eol_run_ready(r) {
		if g_save_wait_ms > 0 && time.duration_milliseconds(time.tick_since(r.started)) >= f64(min(g_save_wait_ms, EOL_WAIT_MS)) {return}
		sync.sema_wait_with_timeout(&r.woke, time.Millisecond)
	}
	eol_run_finish(app, r)
}

@(private = "file")
eol_run_say :: proc(app: ^App, eol: base.Line_Ending, res: Eol_Result) {
	switch res {
	case .Converted, .Mode_Only, .No_Memory: // notice_tick says the last one
	case .Same:
		app_note(app, fmt.tprintf("The line endings are %s already.", base.line_ending_name(eol)))
	case .Unreadable:
		app_error(app, "Could not change the line endings. A part of the file could not be read.")
	case .File_Changed:
		app_note_program(app, "The line endings were not changed, because another program changed the file at the same time.")
	}
}

// --- the landing ----------------------------------------------------------------------

@(private = "file")
eol_run_finish :: proc(app: ^App, r: ^Eol_Run) {
	eol_run_end(r, false)
	defer eol_run_free(r)
	// What is being typed in a cell of a table goes into the text first: then it is another one.
	if r.doc.table_editing {app_settle_cell_edits(app)}
	if r.doc.revision != r.revision {
		eol_run_note_changed(app)
		return
	}
	eol_run_say(app, r.to, eol_run_land(r))
}

@(private = "file")
eol_run_note_changed :: proc(app: ^App) {
	app_note_program(app, "The line endings were not changed, because the text changed at the same time.")
}

// The new text in the place of the old one, as one undo step. The text is still the one
// that was read. Everything that can fail comes before the first change.
@(private = "file")
@(optimization_mode = "favor_size")
eol_run_land :: proc(r: ^Eol_Run) -> Eol_Result {
	doc, eol := r.doc, r.to
	if r.out == .No_Memory {doc.no_memory = true}
	if r.out == .No_Memory || r.out == .Unreadable {return r.out}
	if r.out == .Same {
		// No edit, so no undo step: the state only has another mode from now on.
		if doc_eol_shown(doc) == eol {return .Same}
		doc.eol, doc.eol_one = eol, true
		eol_choice_keep(doc)
		doc_run_end(doc)
		return .Mode_Only
	}
	// THE FILE IS WHAT IT WAS, to the byte count and the time, or nothing lands. The hashes
	// cannot say it alone: they come some time after the file is opened, and an edit or a byte
	// order mark puts the worker's reads across the strides. Rewritten in the middle of it, the
	// new text was half of the one file and half of the other, with no word. A log that only grew is refused as well: from here nobody can tell.
	if !r.here && plat.file_source_look(doc.fsrc) != .Same {return .File_Changed}
	places, listed := eol_places(doc)
	if !listed || !base.pt_adopt_ready(&doc.pt) {
		doc.no_memory = true
		return .No_Memory
	}
	for &p in places {p.off = eol_run_place(r, p.off)}
	if base.pt_faulted(&doc.pt) {return .Unreadable}
	if !doc_batch_begin(doc, .Replace) { // no memory for the undo step: it says so
		doc_batch_end(doc, 1)
		return .No_Memory
	}
	if block_active(doc) {block_clear(doc)}
	old_len := doc.pt.length
	root := base.pt_adopt(&doc.pt, r.text)
	fold_valid := doc.md_fold_epoch == doc.offset_epoch
	doc_put_many(doc, root, len(r.text), 0, old_len, len(r.text))
	r.text = nil // the text's now
	doc.eol, doc.eol_one = eol, true
	for p in places {
		if p.to != nil {p.to^ = p.off + p.add} else {doc.bookmarks[p.mark] = p.off}
	}
	if fold_valid {doc.md_fold_epoch = doc.offset_epoch}
	// The line numbers, also for a text that had none above its first edit.
	doc.idx.ckpt_doc = false
	if doc_index_done(doc) {
		delete(doc.idx.ckpts)
		doc.idx.ckpts, r.ckpts = r.ckpts, nil
		intrinsics.atomic_store(&doc.idx.ckpt_n, r.ckpt_n)
		doc.idx.ckpt_doc = true
	}
	return .Converted if doc_batch_end(doc, 1) else .No_Memory
}

// Where the place `off` of the old text, which is still there, lies in the new one.
@(private = "file")
eol_run_place :: proc(r: ^Eol_Run, off: int) -> int {
	k := min(off / EOL_STEP, len(r.at) - 1)
	from := k * EOL_STEP
	one := [1]int{off}
	p := base.Eol_Pass{to = r.to, n = from, out = r.at[k], at = one[:]}
	p.cr = from > 0 && doc_byte(r.doc, from - 1) == '\r'
	buf: [EOL_STEP + 1]u8
	n := base.pt_read(&r.doc.pt, from, buf[:min(off - from + 1, r.doc.pt.length - from)])
	base.eol_pass(&p, buf[:n], nil)
	if p.done == 0 {base.eol_pass_end(&p, nil)}
	return one[0]
}

// The mode was chosen with no step to undo it. So it holds for every state of the history
// that has no line break: nothing in those says another. A state that has breaks keeps the
// mode it had, or Enter would write the other kind among them.
@(private = "file")
eol_choice_keep :: proc(doc: ^Document) {
	if len(doc.undo) + len(doc.redo) == 0 || !doc_index_done(doc) {return}
	lines := intrinsics.atomic_load(&doc.idx.line_count)
	for l in ([]^[dynamic]Snapshot{&doc.undo, &doc.redo}) {
		for &s in l {
			// (Lines of another program that the state gets when it comes back can have any.)
			if lines + s.nl_delta <= 1 && s.absorbed_n == doc.absorbed_n {s.eol, s.eol_one = doc.eol, true}
		}
	}
}

// What names a place in the text, for a command that rewrites all of it and knows where
// each byte goes: the caret and the other end of the selection, the top of the view,
// the bookmarks, the filter view's saved place, the folded callouts of Read.
@(private = "file")
Eol_Place :: struct {
	off:  int,
	to:   ^int, // where the new place is written, plus `add`; nil for a bookmark
	add:  int,
	mark: int, // the bookmark's index
}

@(private = "file")
eol_places :: proc(doc: ^Document) -> (l: [dynamic]Eol_Place, ok: bool) {
	most := 6 + len(doc.md_fold_flips) + len(doc.bookmarks)
	l = make([dynamic]Eol_Place, 0, most, context.temp_allocator)
	if cap(l) < most {return}
	for p in ([]^int{&doc.cursor, &doc.anchor, &doc.top}) {append(&l, Eol_Place{off = p^, to = p})}
	if r := &doc.filter_return; r.valid {
		for p in ([]^int{&r.top_line, &r.anchor, &r.caret}) {append(&l, Eol_Place{off = p^, to = p})}
	}
	if doc.md_fold_epoch == doc.offset_epoch { // an older epoch's flips name another text
		for &f in doc.md_fold_flips {if f > 0 {append(&l, Eol_Place{off = f - 1, to = &f, add = 1})}}
	}
	for b, i in doc.bookmarks {append(&l, Eol_Place{off = b, mark = i})}
	return l, true
}

// --- every frame, and what stops it ---------------------------------------------------

// Once per frame, for what goes on beside the window: a text with other line endings lands,
// and a log that grew by a lot takes its next piece (grow_frame) into `reports`. True: the
// session is to be written.
beside_frame :: proc(app: ^App, reports: ^[dynamic]Watch_Entry) -> (changed: bool) {
	for gen in g_eol_lost {
		for d in app.docs {if d != nil && d.gen == gen {eol_run_note_changed(app)}}
	}
	clear(&g_eol_lost)
	for d in app.docs {if d != nil {doc_eol_settle(d)}}
	for i := len(g_eol_runs) - 1; i >= 0; i -= 1 {
		r := g_eol_runs[i]
		if r.doc.revision != r.revision {
			eol_run_end(r, true)
			eol_run_free(r)
			eol_run_note_changed(app)
		} else if eol_run_ready(r) {
			eol_run_finish(app, r)
			changed = true
		}
	}
	table_run_frame(app)
	grow_frame(app, reports)
	return
}

beside_wait_ms :: proc(app: ^App) -> (ms: int, ok: bool) {
	ms, ok = grow_wait_ms(app)
	if len(g_eol_runs) > 0 || len(g_eol_lost) > 0 || table_run_waits(app) {return min(ms, 33), true}
	return
}

// The document closes, or its text is read again (doc_close, before anything of it goes).
eol_run_stop :: proc(d: ^Document) {
	r := eol_run_of(d)
	if r == nil {return}
	append(&g_eol_lost, r.gen)
	eol_run_end(r, true)
	eol_run_free(r)
}

// Cancel, from the row.
eol_run_cancel :: proc(app: ^App, d: ^Document) {
	r := eol_run_of(d)
	if r == nil {return}
	eol_run_end(r, true)
	eol_run_free(r)
	app_note_program(app, "The line endings were not changed.")
}

eol_run_shows :: proc(d: ^Document) -> bool {
	r := eol_run_of(d)
	return r != nil && time.duration_milliseconds(time.tick_since(r.started)) >= SAVE_ROW_MS
}

eol_run_text :: proc(d: ^Document) -> string {
	r := eol_run_of(d)
	if r == nil {return ""}
	pct := clamp(i64(intrinsics.atomic_load(&r.pos)) * 50 / i64(max(r.view.length, 1)), 0, 99)
	return fmt.tprintf("Changing the line endings, %d%%.", pct)
}

// The line ending for a command that writes the whole text again (Format Document): the
// one most of its line breaks have. Not the mode, which is what the first 4 KB said.
// The mode decides for a text with no line break, or as many of each.
eol_to_keep :: proc(text: []u8, mode: base.Line_Ending) -> base.Line_Ending {
	p: base.Eol_Pass
	base.eol_pass(&p, text, nil)
	if p.crlf != p.lf {return .CRLF if p.crlf > p.lf else .LF}
	return .CRLF if mode == .CRLF else .LF
}
