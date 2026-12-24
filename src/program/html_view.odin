// Layer: program -- the HTML reader view.
//
// The HTML source is converted (base.html_to_md) into a Markdown text, and the
// Markdown preview draws that text from a second, hidden Document: the SHADOW.
// This file owns the shadow's lifetime and the one accessor every preview call
// site goes through.
//
// T3: the shadow, its one free site, md_pdoc, the sync map, and H4's fence
// answer. T6: the worker, the first-open prefix, and the swap's rules (drag
// deferral, the reader's place, the px carry). The product reaches all of it only
// through html_view_frame, which acts on a tab whose reader is .Html -- and the
// Html row's reader is .None until T9, so no tab is one yet.
//
// THE THREADING. The main thread notices a stale shadow (O(1)), and
// on a tab's FIRST open converts a 64 KB prefix inline so no frame is empty.
// Every other conversion runs on a worker: one job per tab, over a pt_view taken
// at the job's start (the add chunks never move, so the view stays valid across
// edits), into an Html_Out it allocates itself. The job polls `cancel` once per
// 64 KB block; a newer edit sets it. The main thread takes a finished result
// once per frame (html_view_frame) and builds the shadow Document from it there.
// No Document is ever built, read or freed on the worker.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

// The switch (html_switch.odin). Around the whole file, and not indented for it.
when HTML_VIEW {

// Spec the design: a job starts this long after the last edit (typing in Split).
HTML_DEBOUNCE_MS :: 60
// Spec the design: what the main thread converts on a tab's first open.
HTML_PREFIX :: 64 * 1024
// How often the frame loop wakes while a job runs: its result merges at most this
// late. Not "at once": a wake is a whole frame and a Present.
HTML_JOB_POLL_MS :: 25
// A conversion whose read was refused (a file source under a short sharing
// violation) is shown, and tried again after this, doubling to 8 s. The view's fault is not the tab's: doc_fault_pending cannot see it.
HTML_FAULT_BACKOFF_MS :: 1000

// The edits a tab took since some revision, folded into one span: enough to carry
// a source offset across them when they all lie on one side of it. `lo`/`hi` are in the CURRENT buffer's offsets; `delta` is the net change in
// length. `whole` is a replacement with no edit record (undo, redo): nothing can
// be carried across it, and the place is re-derived from the editor.
Html_Edits :: struct {
	lo, hi: int,
	delta:  int,
	any:    bool,
	whole:  bool,
}

// The worker's state, inside Html_View (heap-boxed, so its address is stable for
// the thread). Everything but `cancel` and `done` is written by the main thread
// before the start and read by it after the join; the worker writes `out`, then
// `done`.
Html_Job :: struct {
	th:     ^thread.Thread,
	view:   base.Piece_Table, // the buffer at `rev`; destroyed after the join
	fsrc:   ^plat.File_Source, // held in slices while the worker reads (never locks the file)
	out:    ^base.Html_Out, // the result, nil when canceled; owned by the job until merged
	rev:    u64, // the tab's revision the view was taken at
	edits:  Html_Edits, // the tab's edits from the shadow's revision to `rev`
	started: time.Tick, // the frame clock when it started: an older job is let land
	cancel: bool, // atomic: a newer edit, a close, a type change
	done:   bool, // atomic: the worker has returned
}

// On the real tab (Document.html).
Html_View :: struct {
	shadow:      ^Document, // the current shadow; nil until the first build lands
	gen:         u64, // bumped at every swap; a Preview_Target from another gen is refused
	built_rev:   u64, // the tab's revision the current shadow came from
	partial:     bool, // the current shadow is the first-open prefix
	job:         Html_Job,
	since_built: Html_Edits, // the tab's edits since built_rev
	since_job:   Html_Edits, // ...and since the running job's view was taken
	seen_rev:    u64, // the debounce: the revision last seen, and when
	seen_at:     time.Tick,
	faults:      int, // conversions in a row whose read was refused; 0 when the shadow is whole
	fault_at:    time.Tick, // ...and when the last of them landed
	// Remote images.
	remote_ok:   bool, // the user allowed this tab's images from the internet, for the session
	seen:        base.Html_Seen, // the typing throttle: when each remote URL first appeared
	seen_due:    i64, // ms: the throttle's next URL becomes fetchable then; 0 = to compute, -1 = none waits
	sites:       int, // distinct hosts among the shadow's remote images (the placeholder's "N sites")
	// Root-relative image sources resolved by html_image_path (url -> absolute
	// path), for the shadow of generation `roots_gen`: every relayout would stat the
	// same folders again otherwise. Evicted whole at every swap (a new shadow) and
	// at HTML_ROOTS_MAX entries.
	roots:       map[string]string,
	roots_gen:   u64,
}

HTML_ROOTS_MAX :: 1024

// Every shadow's revision is at least this, and above every shadow's before it,
// whichever tab it belonged to. The spec asks for prev.revision + 1 (a new shadow
// at a freed shadow's address must not hit a cache keyed rawptr(doc) + revision);
// one counter for all shadows also covers the same address reused by ANOTHER tab's
// shadow, and the base keeps it clear of every revision a Markdown document reaches.
@(private = "file")
g_html_rev: u64 = 1 << 48

// Every swap's gen, process-wide. Per view it would restart at 1 after a free and
// a rebuild (a type change away and back), and a Preview_Target taken before the
// free would match the new view's gen and be accepted against a different shadow.
@(private = "file")
g_html_gen: u64

when NEWTPAD_TESTS {
	html_shadow_built: int // html_shadow_into calls
	html_shadow_freed: int // html_shadow_free calls that freed a shadow
	doc_type_resolve_count: int // doc_type_resolve calls (the shadow must make none)
	html_main_converts: int // conversions on the main thread (the first-open prefix only)
	html_main_bytes: int // ...and the most source bytes one of them read
	html_jobs_started: int // worker jobs started
	html_jobs_canceled: int // atomic: jobs whose conversion stopped on `cancel`
	html_jobs_finished: int // atomic: jobs whose conversion ran to the end
	html_swaps_deferred: int // frames a finished result waited for a drag to end
	html_outs_live: int // atomic: Html_Outs allocated and not yet freed
	html_test_fault_next: bool // the next job's view reads as refused (a file source's fault)
}

// THE ACCESSOR: the Document the preview reads and writes -- the
// shadow for a tab with an HTML reader, the tab itself otherwise. Everything the
// preview owns (md_top, md_sel_*, md_max*, md_slot*, the layout and its caches,
// links, images, folds, preview text) goes through it; the editor's state
// (md_mode, top, md_sync_top, caret, chrome, the menu's doc_gen) stays on the tab.
//
// It copies the tab's md_mode and note_h onto the shadow on EVERY call, so a hit-test in the
// same frame as Ctrl+M cannot see a stale mode: md_pane_box reads only kind and
// md_mode, and the height of the message rows, from the Document it is given, so the two
// boxes are then the same box.
md_pdoc :: proc(doc: ^Document) -> ^Document {
	if doc == nil || doc.html == nil || doc.html.shadow == nil {return doc}
	s := doc.html.shadow
	s.md_mode, s.note_h, s.waited = doc.md_mode, doc.note_h, doc.waited
	when NEWTPAD_DEBUG {
		a0, a1, a2, a3, _ := md_pane_box(doc, 1280, 800, 0.5)
		b0, b1, b2, b3, _ := md_pane_box(s, 1280, 800, 0.5)
		assert(a0 == b0 && a1 == b1 && a2 == b2 && a3 == b3, "md_pdoc: the shadow's pane is not the tab's")
	}
	return s
}

// Spec the design: a tab with the HTML reader whose shadow has not landed. md_pdoc
// gives the tab itself then, and the preview's two entries (md_pass, which draws
// and hit-tests, and md_scroll_ctx, which every scroll and sync goes through)
// treat it as an empty pane -- never as Markdown, which would draw the HTML
// source. html_view_frame converts the first-open prefix before the first draw,
// so this lasts at most until then (a resize repaint that runs before the frame).
html_unready :: proc(doc: ^Document) -> bool {
	return doc.html_out == nil && (doc.html == nil || doc.html.shadow == nil) && doc.kind == .Text && doc_reader(doc) == .Html
}

// The tab's Preview_Target generation: 0 for every tab without a shadow.
html_gen :: proc(doc: ^Document) -> u64 {
	return doc.html.gen if doc != nil && doc.html != nil else 0
}

// Editor -> preview: the shadow offset of the block that holds source
// offset `top`. The identity for every Markdown document.
md_sync_to_preview :: proc(doc: ^Document, top: int) -> int {
	if doc.html == nil || doc.html.shadow == nil {return top}
	return base.html_src_to_md(doc.html.shadow.html_out, top)
}

// Preview -> editor: the source line holding the block at shadow offset `md_off`,
// or `html` false (and `md_off` back) for a Markdown document. The line start is
// CAPPED (review #3): an uncapped pt_line_start on a one-line 100 MB page would
// read back to byte 0 on every wheel tick. When the cap is reached the floor is the
// top, as the editor's own upward scroll uses it (doc.odin, prev_row_start_capped).
@(optimization_mode = "favor_size")
md_sync_to_editor :: proc(doc: ^Document, md_off: int) -> (src: int, html: bool) {
	if doc.html == nil || doc.html.shadow == nil {return md_off, false}
	src, _ = base.pt_line_start_cap(&doc.pt, base.html_md_to_src(doc.html.shadow.html_out, md_off), RENDER_LINE_CAP)
	return src, true
}

// H4: the shadow's fence state at `top_byte`, from the
// converter's fence list -- exact at any depth, where the lexer's resync is a
// guess past LEX_RESYNC_WINDOW. A fence holds `top_byte` when it starts before it
// and ends after it: the opener line itself is outside (the walk reads it), the
// closer line inside (the walk closes on it). `fences` is in shadow order.
@(optimization_mode = "favor_size")
html_fence_seed :: proc(doc: ^Document, top_byte: int) -> (in_fence: Md_Fence, fence_lex: Lexer_Proc) {
	fs := doc.html_out.fences[:]
	lo, hi := 0, len(fs)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(fs[mid].start) < top_byte {lo = mid + 1} else {hi = mid}
	}
	if lo == 0 || top_byte >= int(fs[lo - 1].end) {return}
	f := fs[lo - 1]
	// The opener's run, past any container prefix (`> `, a list indent): the
	// converter writes backtick fences only, and the info word separately.
	buf: [RENDER_LINE_CAP]u8
	line, _, _ := md_line_at(doc, int(f.start), buf[:])
	n := 0
	if i := base.find_byte(line, '`'); i >= 0 {
		for i + n < len(line) && line[i + n] == '`' {n += 1}
	}
	in_fence = {'`', u8(clamp(n, 3, 255))}
	fence_lex = md_fence_lexer(f.info)
	return
}

// The HTML reader's shadow: a hidden Markdown Document over
// the converter's output, filled IN PLACE on the main thread (`d` must be zero; no
// Document is ever returned or copied by value, the project notes).
//
// doc_from_content_into MINUS doc_type_resolve: that reads g_type_memory, which the
// main thread writes, and with the tab's `.html` path the extension would make the
// shadow an Html document. The type is set to Markdown instead, through its one
// writer. No line index and no lex index are started: H4 answers the fence state
// from out.fences.
//
// `the project notes` becomes the original WITHOUT being owned by the Document: the Html_Out
// owns it, and html_shadow_free frees the Document first and the Html_Out after.
// Revision and epoch carry on from `prev` (as doc_reload carries them), so a cache
// keyed by rawptr(doc) + revision cannot hit on a new shadow allocated at a freed
// shadow's address -- the ABA case links.odin documents.
@(optimization_mode = "favor_size")
html_shadow_into :: proc(d: ^Document, out: ^base.Html_Out, prev: ^Document, tab: ^Document) {
	d.kind = .Text
	d.enc = .UTF8
	d.original = out.md[:]
	d.pt = base.pt_init(d.original)
	if tab.path != "" {
		d.path = strings.clone(tab.path)
		d.path_owned = true
	}
	d.idx.src = d.pt.src
	d.idx.total = len(d.original)
	d.idx.edit_floor = max(int)
	doc_type_set(d, .Markdown, .Default)
	d.html_out = out
	out.owner = rawptr(tab)
	d.md_mode = tab.md_mode
	if prev != nil {
		d.revision = prev.revision + 1
		d.offset_epoch = prev.offset_epoch + 1
	}
	when NEWTPAD_TESTS {html_shadow_built += 1}
}

// THE ONE FREE SITE of a shadow: the Document, then the side tables
// its text lives in, then the box. A shadow owns no image (md_img_owner names the
// tab), so this forgets none. `s^` is nil after.
@(optimization_mode = "favor_size")
html_shadow_free :: proc(s: ^^Document) {
	d := s^
	if d == nil {return}
	out := d.html_out
	doc_close(d)
	if out != nil {html_out_free(out)}
	free(d)
	s^ = nil
	when NEWTPAD_TESTS {html_shadow_freed += 1}
}

@(optimization_mode = "favor_size")
html_out_free :: proc(out: ^base.Html_Out) {
	base.html_out_destroy(out)
	free(out)
	when NEWTPAD_TESTS {intrinsics.atomic_sub(&html_outs_live, 1)}
}

@(optimization_mode = "favor_size")
html_out_new :: proc() -> ^base.Html_Out {
	when NEWTPAD_TESTS {intrinsics.atomic_add(&html_outs_live, 1)}
	return new(base.Html_Out)
}

// Does a worker of the tab's reader still read its text?
html_reads :: proc(doc: ^Document) -> bool {
	return doc.html != nil && doc.html.job.th != nil && !intrinsics.atomic_load(&doc.html.job.done)
}

// The tab's reader state, all of it. From doc_close (the tab closes or reloads,
// and every tab at exit) and doc_type_set (the type stops being Html). The job
// first: it is canceled and joined, and a result it finished but no frame merged
// is freed with it. The join is short -- the worker polls `cancel`
// once per 64 KB block -- so a close or the exit's teardown never waits on a
// conversion.
@(optimization_mode = "favor_size")
html_view_free :: proc(doc: ^Document) {
	v := doc.html
	if v == nil {return}
	html_job_stop(&v.job)
	html_shadow_free(&v.shadow)
	base.html_seen_destroy(&v.seen)
	html_roots_clear(v)
	delete(v.roots)
	free(v)
	doc.html = nil
	if g_html_act.tab == doc {g_html_act = {}}
	// The last reader tab: no page is left to want a download. Queued fetches are
	// dropped and running ones stopped at their next check (html_net_drop_all).
	g_html_views -= 1
	if g_html_views == 0 {html_net_drop_all()}
	// md_sync_top held a shadow offset; as a Markdown (or plain) tab it would be
	// read as the tab's own, and the preview would keep a stale top until the
	// editor scrolls. -1 makes the next frame re-derive it.
	doc.md_sync_top = -1
}

// What one swap installs: the revision its text came from, whether it is the
// first-open prefix, the edits between the old shadow's revision and `rev`
// (`carry`: the reader's place moves across them), and the edits since `rev`
// (`rest`: the next swap's carry).
Html_Swap :: struct {
	rev:         u64,
	partial:     bool,
	carry, rest: Html_Edits,
	at:          time.Tick, // the frame clock: the typing throttle notes the new shadow's URLs then
}

// Put `out` on screen as the tab's new shadow (spec's swap, steps 2-4):
// build it against the old one (revision and epoch carried), place the reader,
// bump gen, free the old one. Takes ownership of `out`. The caller has already
// refused a swap during a preview drag (step 1).
//
// THE PLACE (step 3). From a partial shadow -- the first-open prefix, or a
// session restore of a large tab -- the place is re-derived from the editor's top
// (md_sync_top = -1: the frame's sync does it), because the prefix's own md_top is
// clamped to the prefix and would lose a restored position. Otherwise the old
// shadow's top block maps to its source offset, which moves by the edits' delta
// when they lie before it; the new top is the block holding that offset in the
// new shadow, and keeps the old px when that block starts at the same source
// offset, so typing in Split does not snap the preview to the block's top.
@(optimization_mode = "favor_size")
html_view_swap :: proc(doc: ^Document, out: ^base.Html_Out, sw: Html_Swap, place: ^Html_Place = nil) {
	v := html_view_ensure(doc)
	html_view_seen(doc, v, out, sw)
	old := v.shadow
	s := new(Document)
	html_shadow_into(s, out, old, doc)
	g_html_rev = max(g_html_rev, s.revision) + 1
	s.revision = g_html_rev
	v.shadow = s
	g_html_gen += 1
	v.gen = g_html_gen
	v.built_rev = sw.rev
	v.since_built = sw.rest
	placed := false
	if old != nil && !v.partial && !sw.carry.whole && place != nil && doc.md_mode != .Off {
		placed = html_place(doc, old, s, sw.carry, place)
	}
	v.partial = sw.partial
	html_shadow_free(&old)
	if !placed {doc.md_sync_top = -1}
}

// A source offset of the old shadow, carried across `e`. ok is
// false when the edits STRADDLE it -- one edit over it, or edits on both sides
// (Replace All, a line-ending change, two edits in one debounce): the folded span
// cannot say where it went, and the span's start was the top of the document for
// a line-ending change. The caller re-derives the place from
// the editor then, which did not move.
@(optimization_mode = "favor_size")
html_edits_shift :: proc(e: Html_Edits, src: int) -> (int, bool) {
	if !e.any || src < e.lo {return src, true}
	// Every edit lies before `src`: it moves by their net delta.
	if src + e.delta >= e.hi {return src + e.delta, true}
	return src, false
}

@(optimization_mode = "favor_size")
html_edits_add :: proc(e: ^Html_Edits, at, removed, added: int) {
	if !e.any {
		e^ = {lo = at, hi = at + added, any = true, whole = e.whole} // an edit after a whole replacement does not undo it
	} else {
		e.lo = min(e.lo, at)
		// The span so far, moved by this edit when the edit lies before its end.
		if e.hi >= at + removed {e.hi += added - removed} else {e.hi = max(e.hi, at)}
		e.hi = max(e.hi, at + added)
	}
	e.delta += added - removed
}

// The new shadow's top, from the old one's (step 3). False when there is no
// pane to measure in (the view is Write): the frame's sync re-derives it then.
@(private = "file")
@(optimization_mode = "favor_size")
html_place :: proc(doc, old, s: ^Document, carry: Html_Edits, p: ^Html_Place) -> bool {
	c, ok := md_scroll_ctx(p.gfx, p.text, s, p.px, p.winw, p.winh, p.split)
	if !ok {return false}
	src, sok := html_edits_shift(carry, base.html_md_to_src(old.html_out, old.md_top.block))
	if !sok {return false}
	start, _, _ := md_block_at_byte(&c, base.html_src_to_md(s.html_out, src))
	px := old.md_top.px if base.html_md_to_src(s.html_out, start) == src else 0
	s.md_top = md_scroll_clamp(&c, {start, px})
	return true
}

// --- the worker ---------------------------------------------------

@(private = "file")
html_job_worker :: proc(data: rawptr) {
	j := (^Html_Job)(data)
	if j.fsrc != nil {plat.file_source_hold(j.fsrc)}
	defer if j.fsrc != nil {plat.file_source_release(j.fsrc)}
	out := html_out_new()
	if base.html_to_md(base.html_source_pt(&j.view), {}, &j.cancel, out) {
		j.out = out
		when NEWTPAD_TESTS {intrinsics.atomic_add(&html_jobs_finished, 1)}
	} else {
		html_out_free(out)
		when NEWTPAD_TESTS {intrinsics.atomic_add(&html_jobs_canceled, 1)}
	}
	intrinsics.atomic_store(&j.done, true)
}

// Cancel and join the job, and free what it held: the view and a result no frame
// merged. A no-op with no job.
@(optimization_mode = "favor_size")
html_job_stop :: proc(j: ^Html_Job) {
	if j.th == nil {return}
	intrinsics.atomic_store(&j.cancel, true)
	thread.join(j.th)
	thread.destroy(j.th)
	base.pt_view_destroy(&j.view)
	if j.out != nil {html_out_free(j.out)}
	j^ = {}
}

// Start a conversion of the tab's buffer as it is now. A job already running is
// stopped first (its result, if any, is not wanted: a newer revision is).
@(optimization_mode = "favor_size")
html_job_start :: proc(doc: ^Document, now: time.Tick) {
	v := doc.html
	html_job_stop(&v.job)
	j := &v.job
	j.view = base.pt_view(&doc.pt)
	when NEWTPAD_TESTS {
		if html_test_fault_next {
			j.view.fault = true // every read of this view comes back short, as pt.fault makes it
			html_test_fault_next = false
		}
	}
	j.fsrc = doc.fsrc
	j.rev = doc.revision
	j.edits = v.since_built
	j.started = now
	v.since_job = {}
	j.th = thread.create_and_start_with_data(j, html_job_worker)
	when NEWTPAD_TESTS {html_jobs_started += 1}
}

// pt_edit_replace's hook (and apply_snapshot's, with `whole`): keep the edit
// records the swap carries the reader's place across.
@(optimization_mode = "favor_size")
html_view_note_edit :: proc(doc: ^Document, at, removed, added: int, whole := false) {
	v := doc.html
	if whole {
		v.since_built.whole = true
		v.since_job.whole = true
		return
	}
	html_edits_add(&v.since_built, at, removed, added)
	html_edits_add(&v.since_job, at, removed, added)
}

// THE ONE POINT PER FRAME, for the tab on screen, before the frame's
// scroll sync and the draw:
//
//   1. A finished job is merged -- unless a preview selection drag is on, when
//      the result waits (a swap would reset the drag) and no job is restarted.
//   2. A tab in Split or Read with no shadow converts its first 64 KB here, and
//      starts a worker for the rest when there is more.
//   3. A stale shadow (an edit, or the prefix) gets a job HTML_DEBOUNCE_MS after
//      the last edit. A running job for an older revision is canceled -- unless
//      it has run for the debounce already: it lands, and the next one follows
//      (T6 review item 4: a file appended to faster than it converts, canceled
//      at every append, would never show anything past its prefix).
//   4. A shadow whose read was refused is shown, and stays stale: it is tried
//      again after HTML_FAULT_BACKOFF_MS, doubling.
//
// `now` is a parameter so the test modes can drive the clock.
@(optimization_mode = "favor_size")
html_view_frame :: proc(doc: ^Document, now: time.Tick, place: ^Html_Place) {
	if doc == nil {return}
	v := doc.html
	if v != nil && v.job.th != nil && intrinsics.atomic_load(&v.job.done) {
		// A swap resets a preview drag: the selection's, or the scrollbar thumb's.
		if (v.shadow != nil && v.shadow.md_sel_drag) || (place != nil && place.hold) {
			when NEWTPAD_TESTS {html_swaps_deferred += 1}
			return
		}
		j := &v.job
		thread.join(j.th)
		thread.destroy(j.th)
		base.pt_view_destroy(&j.view)
		out, sw := j.out, Html_Swap{rev = j.rev, carry = j.edits, rest = v.since_job, at = now}
		j^ = {}
		if out != nil {
			faulted := out.truncated == .Read_Fault
			html_view_swap(doc, out, sw, place)
			v.faults = v.faults + 1 if faulted else 0
			if faulted {v.fault_at = now}
		}
	}
	if doc.kind != .Text || doc_reader(doc) != .Html {return}
	if v != nil && v.seen_rev != doc.revision {
		v.seen_rev = doc.revision
		v.seen_at = now
	}
	if doc.md_mode == .Off {return}
	if v == nil || v.shadow == nil {
		html_view_first(doc, now)
		return
	}
	if !v.partial && v.built_rev == doc.revision {
		if v.faults == 0 || v.job.th != nil || html_ms_since(v.fault_at, now) < html_fault_backoff(v.faults) {return}
		html_job_start(doc, now)
		return
	}
	j := &v.job
	if j.th != nil {
		if j.rev == doc.revision || html_ms_since(j.started, now) >= HTML_DEBOUNCE_MS {return}
		// A newer edit, and the job is young: its text is already old. Canceled
		// now; it is joined when the next one starts, a block of work later at most.
		intrinsics.atomic_store(&j.cancel, true)
	}
	if html_ms_since(v.seen_at, now) < HTML_DEBOUNCE_MS {return}
	html_job_start(doc, now)
}

@(private = "file")
html_ms_since :: proc(t, now: time.Tick) -> int {
	return int(time.duration_milliseconds(time.tick_diff(t, now)))
}

@(private = "file")
html_fault_backoff :: proc(faults: int) -> int {
	return HTML_FAULT_BACKOFF_MS << uint(clamp(faults - 1, 0, 3))
}

// The first open (step 2): the main thread's only conversion, of the first
// HTML_PREFIX bytes. A larger file's prefix ends with "Reading the rest of the
// file…" and a worker converts the whole of it at once.
@(private = "file")
@(optimization_mode = "favor_size")
html_view_first :: proc(doc: ^Document, now: time.Tick) {
	out := html_out_new()
	base.html_to_md(base.html_source_pt(&doc.pt), {src_cap = HTML_PREFIX, partial = true}, nil, out)
	when NEWTPAD_TESTS {
		html_main_converts += 1
		html_main_bytes = max(html_main_bytes, min(doc.pt.length, HTML_PREFIX))
	}
	partial := doc.pt.length > HTML_PREFIX
	html_view_swap(doc, out, {rev = doc.revision, partial = partial, at = now})
	v := doc.html
	v.seen_rev, v.since_built, v.since_job = doc.revision, {}, {}
	if partial {html_job_start(doc, now)}
}

// How soon the frame loop must wake for this tab's reader: within
// HTML_JOB_POLL_MS while a job runs, else when the debounce or a fault's backoff
// ends. The gate is html_view_frame's: a tab whose reader is
// not .Html starts no job, so waking for one would spin the loop. Also within
// HTML_NET_POLL_MS while a download is in flight (it lands through html_net_merge),
// and when the typing throttle's next URL may be fetched: neither sends a
// message when it is due.
html_view_wait_ms :: proc(doc: ^Document, now: time.Tick) -> (ms: int, ok: bool) {
	ms, ok = html_view_job_wait_ms(doc, now)
	if html_net_pending() {ms, ok = min(ms, HTML_NET_POLL_MS) if ok else HTML_NET_POLL_MS, true}
	if doc != nil && doc.html != nil && doc.html.seen_due > 0 {
		left := max(1, int(doc.html.seen_due - html_ms(now)))
		ms, ok = min(ms, left) if ok else left, true
	}
	return
}

@(private = "file")
html_view_job_wait_ms :: proc(doc: ^Document, now: time.Tick) -> (ms: int, ok: bool) {
	if doc == nil || doc.html == nil || doc.md_mode == .Off {return}
	v := doc.html
	if v.job.th != nil {return HTML_JOB_POLL_MS, true}
	if v.shadow == nil || doc.kind != .Text || doc_reader(doc) != .Html {return}
	if !v.partial && v.built_rev == doc.revision {
		if v.faults == 0 {return}
		return max(1, html_fault_backoff(v.faults) - html_ms_since(v.fault_at, now)), true
	}
	return max(1, HTML_DEBOUNCE_MS - html_ms_since(v.seen_at, now)), true
}

// --- links, anchors, images (T5: hooks H5, H6, and the anchor click) -------------

// The resource a shadow destination `nwt:N` (or `nwt://N`, a link to a URL: the
// form that carries the external-link icon) names, or ok false for anything else
// (the converter writes no other destination but `#id`).
@(optimization_mode = "favor_size")
html_res_of :: proc(doc: ^Document, url: string) -> (r: ^base.Html_Res, ok: bool) {
	at := 6 if strings.has_prefix(url, "nwt://") else 4
	if doc.html_out == nil || !strings.has_prefix(url, "nwt:") || len(url) == at || len(url) > at + 8 {return}
	n := 0
	for c in transmute([]u8)url[at:] {
		if c < '0' || c > '9' {return}
		n = n * 10 + int(c - '0')
	}
	if n >= len(doc.html_out.res) {return}
	return &doc.html_out.res[n], true
}

// H5: what a shadow link span's destination stands for, as
// md_block_links hands it on -- the real target and its Link, or for `#id` the
// anchor. The ONE resolution: the underline, the hand cursor, the Ctrl+click and
// the context menu all read md_preview_link_at's hits, which come from here.
//
// A .Link_Url goes through link_whole (url_is_openable: the schemes a Markdown
// link may open). A .Link_Path is a path by the converter's classification -- not
// by looks_like_path's guess at a bare token -- so `photo.jpg` is a link here as
// `<a href>` made it one; link_resolve anchors it to the file's folder (the
// shadow's path is the tab's), refuses `..`, and stats it only through link_stat
// (plat.path_auto_readable), exactly as a Markdown link's target.
@(optimization_mode = "favor_size")
html_link_target :: proc(doc: ^Document, url: string) -> (target: string, l: Link, anchor: string, ok: bool) {
	if len(url) > 1 && url[0] == '#' {return url, {}, url[1:], true}
	r, rok := html_res_of(doc, url)
	if !rok {return}
	#partial switch r.kind {
	case .Link_Url:
		l, ok = link_whole(r.url)
		ok = ok && l.kind == .URL
	case .Link_Path:
		l, ok = Link{len = len(r.url), kind = .Path, target_len = len(r.url)}, len(r.url) > 0
	}
	return r.url, l, "", ok
}

// The anchor click: the block that holds `id`, put at the top of the
// preview through md_preview_scroll, so in Split the editor follows. False when
// no element of the page is named `id`.
@(optimization_mode = "favor_size")
html_anchor_scroll :: proc(doc: ^Document, c: ^Md_Scroll_Ctx, t: ^plat.Text, id: string, rows: int) -> bool {
	pd := md_pdoc(doc)
	if pd.html_out == nil || c.doc != pd {return false}
	off, found := pd.html_out.anchors[id]
	if !found {return false}
	md_preview_scroll(doc, c, t, md_anchor_from_top(c, int(off)), rows)
	return true
}

when NEWTPAD_TESTS {
	html_root_stats: int // path_exists calls html_image_path made (htmlimagetest)
}

@(optimization_mode = "favor_size")
html_roots_clear :: proc(v: ^Html_View) {
	for k, val in v.roots {
		delete(k)
		delete(val)
	}
	clear(&v.roots)
}

// An Image_Local source as a path to read. A relative source is
// beside the page (link_target_path, as before). A ROOT-RELATIVE source -- the
// page wrote `/img/x.png`, which the converter keeps as `\img\x.png` -- names the
// root of the SITE the page was saved from, which on disk is some folder that
// holds the page. The rule: the page's own folder, then each folder above it up
// to the volume's root, and the first of those that holds the file wins; when
// none does, the page's folder (so the notice names a path the reader can find).
// So a site saved to C:\sites\blog with the page in C:\sites\blog\posts finds
// C:\sites\blog\img\x.png, as a web server would serve it.
//
// The walk is the one place this file stats a path from a document, so it asks
// the door first: a candidate is stat'd only when plat.path_auto_read calls it
// .Local, and the walk stops at the first one it does not (a page on a share, a
// `\\?\` prefix). Nothing here can become a UNC or a device path: every candidate
// is a folder of the page's own path joined to the source, `..` and `:` in the
// source are refused, and `\\host` never reaches here as root-relative (two
// leading separators are the converter's UNC case, which the image door judges).
// md_img_request then asks the door again before anything is read.
@(optimization_mode = "favor_size")
html_image_path :: proc(doc: ^Document, url: string) -> (abs: string, ok: bool) {
	if len(url) < 2 || url[0] != '\\' || url[1] == '\\' || url[1] == '/' {return link_target_path(doc, url)}
	rest := url[1:]
	// link_target_path's character rule too, which this source does not pass through.
	if strings.contains(rest, "..") || strings.contains(rest, ":") || !base.link_path_ok(rest) {return "", false}
	if doc == nil || doc.path == "" {return "", false}
	ci := strings.last_index_any(doc.path, "\\/")
	if ci <= 0 {return "", false}
	dir := doc.path[:ci]
	tp :: proc(a, b: string) -> string {return strings.concatenate({a, "\\", b}, context.temp_allocator)}
	first := tp(dir, rest)
	// The cache lives on the real tab's view, for the current shadow.
	v: ^Html_View
	if doc.html_out != nil && doc.html_out.owner != nil {v = (^Document)(doc.html_out.owner).html}
	if v != nil {
		if v.roots_gen != v.gen || len(v.roots) >= HTML_ROOTS_MAX {
			html_roots_clear(v)
			v.roots_gen = v.gen
		}
		if hit, found := v.roots[url]; found {return strings.clone(hit, context.temp_allocator), true}
	}
	abs = first
	d := dir
	for {
		cand := tp(d, rest)
		if plat.path_auto_read(cand) != .Local {break}
		when NEWTPAD_TESTS {html_root_stats += 1}
		if exists, is_dir := plat.path_exists(cand); exists && !is_dir {
			abs = cand
			break
		}
		k := strings.last_index_byte(d, '\\')
		if k <= 0 {break}
		d = d[:k]
	}
	if v != nil {v.roots[strings.clone(url)] = strings.clone(abs)}
	return abs, true
}

// H6: lay out the shadow's image block `![alt|w](nwt:N)`. Sets e's
// image fields as md_embed_layout's Markdown branch does and returns "", or
// returns the notice the block shows instead.
//
//   Image_Local   -> beside the file (link_target_path), then md_img_request with
//                    the reader's formats: THE DOOR (plat.path_auto_readable) is
//                    inside it, so a refused path is never queued, never read.
//   Image_Data    -> a bytes job keyed by the converter's hash (md_img_request_data).
//   Image_Remote  -> html_remote_embed: the consent placeholder with its action,
//                    or -- allowed, and past the typing throttle -- the download.
//   Image_Refused -> the reason, from the url the converter kept.
//
// The action (`act`, `act_url`) is the placeholder's link-colored span, laid out
// by md_embed_layout after the message; "" for every other notice.
//
// A decoded image of 2 x 2 px or less (a lazy-load spacer) is dropped: no image,
// no notice, and a hairline's height -- not the spec's zero, because every block
// must advance the walk by more than 0 (md_layout_build's table separator rule).
@(optimization_mode = "favor_size")
html_embed :: proc(e: ^Md_Layout, doc: ^Document, emb: Md_Embed, measure: f32) -> (msg, act, act_url: string) {
	r, ok := html_res_of(doc, emb.target)
	if !ok {return "This image could not be shown.", "", ""}
	name := r.alt
	if name == "" {
		name = r.url
		if k := strings.last_index_any(name, "\\/"); k >= 0 {name = name[k + 1:]}
	}
	tp :: proc(parts: ..string) -> string {return strings.concatenate(parts, context.temp_allocator)}
	host := plat.http_host_shown(r.host)
	fit := Md_Img_Fit{emb.sw, emb.sh, max(1, measure - e.indent)}
	img: ^Md_Img
	abs := ""
	#partial switch r.kind {
	case .Image_Local:
		a, aok := html_image_path(doc, r.url)
		if !aok {return tp("“", name, "” could not be found."), "", ""}
		abs = a
		img = md_img_request(doc, abs, plat.IMAGE_FORMATS_READER, fit)
	case .Image_Data:
		if r.alt == "" {name = ""}
		img = md_img_request_data(doc, fmt.tprintf("data|%x|%d", r.hash, len(r.url)), r.url, fit)
	case .Image_Remote:
		msg, act, act_url, img = html_remote_embed(e, doc, r, emb.target[4:], host, name, fit)
		if img == nil {return}
	case:
		switch {
		case r.url == base.HTML_DATA_LARGE:
			return "The image in this file is too large to show.", "", ""
		case r.url == "data:":
			return "The image in this file could not be shown.", "", ""
		case len(r.url) >= 7 && strings.equal_fold(r.url[:7], "http://"):
			return tp("Not loaded: ", host, " does not use a secure address."), "", ""
		case len(r.url) >= 8 && strings.equal_fold(r.url[:8], "https://"):
			return tp("Not loaded: ", host, " is on this computer or network."), "", ""
		}
		return "Not loaded: this image is on another computer.", "", ""
	}
	what := tp("“", name, "”") if name != "" else "The image in this file"
	if r.kind == .Image_Remote {what = tp("The image from ", host)}
	e.img_gen = g_md_img_gen
	switch img.state {
	case .Pending:
		e.img_wait = true
	case .Ready:
		if img.w <= 2 && img.h <= 2 {
			e.img_drop = true
			return
		}
		e.img_key = strings.clone(img.key)
		e.img_w, e.img_h = md_image_size(img.w, img.h, emb.sw, emb.sh, max(1, measure - e.indent))
	case .Missing:
		if abs != "" && !plat.path_auto_readable(abs) {return "Not loaded: this image is on another computer.", "", ""}
		return tp(what, " could not be found."), "", ""
	case .Failed:
		return tp(what, " could not be shown."), "", ""
	case .Too_Large:
		e.img_wait = img.full // asked again when there is room
		return tp(what, " is too large to show."), "", ""
	}
	return
}

// --- remote images: consent, placeholders, the fetch ---------------
//
// THE GATE. A remote URL reaches html_net_want -- the only way into the network
// -- from ONE place, html_remote_embed below, and only when the tab is allowed:
// the Setting is Load, or the user clicked the placeholder's action (or ran the
// palette command) for this tab. In Ask nothing is queued, no worker exists, no
// name is resolved: opening, Read, scrolling and a session restore only lay out
// placeholders. Allowed, a URL still waits for the typing throttle.
//
// Consent is per tab, for the session: remote_ok lives on the tab's Html_View, is
// never saved, survives a reload of the file (doc_reload_carry, spec), and
// goes with the view when the type stops being HTML (doc_type_set frees it).

// The Setting "Images from the internet" is Load. Written by html_reader_frame
// once per frame from app.settings, and nowhere else.
g_html_load: bool
// The frame clock in ms (html_reader_frame), for the throttle in the layout.
g_html_now_ms: i64
// Html_Views alive: when the last goes, no page wants a download any more.
g_html_views: int

// A press on a placeholder action, waiting for its release.
g_html_act: struct {
	on:  bool,
	tab: ^Document,
	url: [32]u8,
	n:   int,
}

html_ms :: proc(t: time.Tick) -> i64 {return t._nsec / 1_000_000}

// Does any file type open in the HTML reader? False until T9 ships it: the
// Settings row and the palette command show only when it is true.
html_reader_shipped :: proc() -> bool {
	for t in FILE_TYPES {if t.reader == .Html {return true}}
	return false
}

@(optimization_mode = "favor_size")
html_view_ensure :: proc(doc: ^Document) -> ^Html_View {
	if doc.html == nil {
		doc.html = new(Html_View)
		g_html_views += 1
	}
	return doc.html
}

html_remote_allowed :: proc(v: ^Html_View) -> bool {return g_html_load || (v != nil && v.remote_ok)}

// What the fetch asks for: the URL as written (base Html_Res.fetch).
html_res_fetch :: proc(r: ^base.Html_Res) -> string {return r.fetch if r.fetch != "" else r.url}

// At every swap: the new shadow's remote URLs go through the typing throttle -- a shadow from the tab's unedited bytes (as opened, reloaded or saved)
// may fetch at once -- and the "N sites" count is taken.
@(private = "file")
@(optimization_mode = "favor_size")
html_view_seen :: proc(doc: ^Document, v: ^Html_View, out: ^base.Html_Out, sw: Html_Swap) {
	hashes := make([dynamic]u64, 0, 8, context.temp_allocator)
	hosts := make([dynamic]string, 0, 8, context.temp_allocator)
	for &r in out.res {
		if r.kind != .Image_Remote {continue}
		append(&hashes, html_net_hash(html_res_fetch(&r)))
		known := false
		for h in hosts {if h == r.host {known = true;break}}
		if !known && len(hosts) < 1000 {append(&hosts, r.host)}
	}
	v.sites = len(hosts)
	v.seen_due = 0
	if len(hashes) == 0 && len(v.seen.first) == 0 {return}
	base.html_seen_note(&v.seen, hashes[:], html_ms(sw.at), !doc.modified && sw.rev == doc.revision)
}

// The remote image's block (H6): a placeholder and its action, or the download's
// texture entry (img non-nil) for html_embed to lay out like any other image.
@(private = "file")
@(optimization_mode = "favor_size")
html_remote_embed :: proc(e: ^Md_Layout, doc: ^Document, r: ^base.Html_Res, idx, host, name: string, fit: Md_Img_Fit) -> (msg, act, act_url: string, img: ^Md_Img) {
	tp :: proc(parts: ..string) -> string {return strings.concatenate(parts, context.temp_allocator)}
	// Every state here moves without an edit (consent, a download landing, the
	// throttle's second): each of those bumps g_md_img_gen, the key this block is
	// cached on.
	e.img_wait, e.img_gen = true, g_md_img_gen
	tab := (^Document)(doc.html_out.owner)
	v := tab.html if tab != nil else nil
	if v == nil || !html_remote_allowed(v) {
		n := v.sites if v != nil else 1
		return tp("Image from ", host, ": ", name, " "), fmt.tprintf("Show all images from the internet in this file (%d site%s)", n, "" if n == 1 else "s"), tp("allow:", idx), nil
	}
	url := html_res_fetch(r)
	if !base.html_seen_ok(&v.seen, html_net_hash(url), g_html_now_ms) {return tp("Loading image from ", host, "…"), "", "", nil}
	st: Html_Net_State
	img, st = html_net_image(doc, url, fit)
	#partial switch st {
	case .Ready:
		e.img_wait = false
		return
	case .Failed:
		return tp("Could not load the image from ", host, ". "), "Try again", tp("retry:", idx), nil
	case .Too_Large:
		return tp("The image from ", host, " is too large to show."), "", "", nil
	case .Insecure:
		return tp("Not loaded: ", host, " does not use a secure address."), "", "", nil
	case .Local:
		return tp("Not loaded: ", host, " is on this computer or network."), "", "", nil
	}
	return tp("Loading image from ", host, "…"), "", "", nil
}

// What a placeholder action's url (`allow:N`, `retry:N`) asks for, on a shadow.
@(optimization_mode = "favor_size")
html_action_of :: proc(doc: ^Document, url: string) -> Html_Action {
	if doc.html_out == nil {return .None}
	if strings.has_prefix(url, "allow:") {return .Allow}
	if strings.has_prefix(url, "retry:") {return .Retry}
	return .None
}

// Allow the tab's images from the internet, for this session: the placeholder's
// click and the palette command (Html_Show_Remote_Images).
@(optimization_mode = "favor_size")
html_allow :: proc(tab: ^Document) {
	if tab == nil || tab.html == nil || tab.html.remote_ok {return}
	tab.html.remote_ok = true
	g_md_img_gen += 1
}

// The palette offers the command on an HTML tab in Split or Read that shows a
// remote image it has not been allowed to load.
@(optimization_mode = "favor_size")
html_remote_offer :: proc(d: ^Document) -> bool {
	if d == nil || d.kind != .Text || d.md_mode == .Off || doc_reader(d) != .Html || d.html == nil || d.html.shadow == nil {return false}
	if html_remote_allowed(d.html) {return false}
	return d.html.sites > 0
}

// Do what the action `h` says, for the tab `tab`.
@(optimization_mode = "favor_size")
html_act_do :: proc(tab: ^Document, h: Md_Link_Hit) {
	switch h.action {
	case .None:
	case .Allow:
		html_allow(tab)
	case .Retry:
		// "Try again": the failure is forgotten, and the relayout
		// asks again -- exactly one fetch.
		s := md_pdoc(tab)
		if r, ok := html_res_of(s, strings.concatenate({"nwt:", h.url[6:]}, context.temp_allocator)); ok {
			html_net_retry(html_res_fetch(r))
			g_md_img_gen += 1
		}
	}
}

// The action under a point of the preview pane: md_preview_link_at's own hit,
// when it is an action. Nothing for a Markdown tab, whose pass is not run.
@(optimization_mode = "favor_size")
md_preview_allow_at :: proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (Md_Link_Hit, bool) {
	if doc == nil || doc.html_out == nil {return {}, false}
	h, ok := md_preview_link_at(gfx, text, doc, px, winw, winh, split_frac, mx, my)
	return h, ok && h.action != .None
}

// A click on a placeholder action, once per frame before the other
// press handlers. A plain click acts on the RELEASE, and only when the pointer is
// still on the same action; the press is consumed (and latched) so nothing under
// it selects or places a caret. A Ctrl+click acts at once and is never followed as
// a link. `ctrl` is a parameter so the test modes can give it. True when it acted.
@(optimization_mode = "favor_size")
html_action_frame :: proc(gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, split: f32, ctrl: bool) -> bool {
	if doc == nil {return false}
	W, H := f32(window.width), f32(window.height)
	acted := false
	if window.mouse_pressed {
		g_html_act = {} // a press starts a new gesture
		if h, ok := md_preview_allow_at(gfx, text, md_pdoc(doc), px, W, H, split, f32(window.mouse_x), f32(window.mouse_y)); ok {
			window.mouse_pressed = false
			if ctrl {
				html_act_do(doc, h)
				window.mouse_down = false
				return true
			}
			g_html_act.on, g_html_act.tab = true, doc
			g_html_act.n = copy(g_html_act.url[:], h.url)
		}
	}
	if g_html_act.on && !window.mouse_down {
		if g_html_act.tab == doc {
			if h, ok := md_preview_allow_at(gfx, text, md_pdoc(doc), px, W, H, split, f32(window.mouse_x), f32(window.mouse_y)); ok && h.url == string(g_html_act.url[:g_html_act.n]) {
				html_act_do(doc, h)
				acted = true
			}
		}
		g_html_act = {}
	}
	return acted
}

// The reader's work for the frame, at its one merge point (main loop): the
// Setting mirrored, the downloads merged, the tab's conversion (html_view_frame),
// and the typing throttle's clock. A drag on a placeholder action holds the swap,
// as a selection drag does.
@(optimization_mode = "favor_size")
html_reader_frame :: proc(app: ^App, doc: ^Document, now: time.Tick, place: ^Html_Place) {
	if g_html_load != app.settings.html_remote_images {
		g_html_load = app.settings.html_remote_images
		g_md_img_gen += 1 // every open tab's placeholders, at once
	}
	g_html_now_ms = html_ms(now)
	html_net_merge()
	if g_html_act.on {place.hold = true}
	html_view_frame(doc, now, place)
	if doc == nil || doc.html == nil {return}
	v := doc.html
	if v.seen_due > 0 && g_html_now_ms >= v.seen_due {
		g_md_img_gen += 1
		v.seen_due = 0
	}
	if v.seen_due == 0 {
		ms, ok := base.html_seen_wait_ms(&v.seen, g_html_now_ms)
		v.seen_due = g_html_now_ms + max(ms, 1) if ok else -1
	}
}

when NEWTPAD_TESTS {
	// Convert the whole tab now and swap: a synchronous build for the test modes
	// that are about the shadow, not about how it gets built. Never called by the
	// product, whose only conversions are html_view_frame's.
	html_view_build_sync :: proc(doc: ^Document) -> bool {
		out := html_out_new()
		if !base.html_to_md(base.html_source_pt(&doc.pt), {}, nil, out) {
			html_out_free(out)
			return false
		}
		html_view_swap(doc, out, {rev = doc.revision, at = base.tick()})
		if doc.html != nil {doc.html.since_built, doc.html.since_job = {}, {}}
		return true
	}
}

} // when HTML_VIEW
