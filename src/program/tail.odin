// Layer: program -- tail-follow: a view scrolled to the bottom of a growing file
// stays at the bottom, like `tail -f`.
//
// THE RULE IS THE VIEW'S, NOT THE CARET'S (Wyatt's known bug 5, audit
// 2026-12-09). It used to be "the caret is at EOF", decided inside
// doc_absorb_append, which got both halves wrong: a user scrolled to the bottom
// with the caret left at the top (where a freshly opened file puts it) never
// followed, and a user who had scrolled up to read something with the caret
// still at EOF was yanked back down on every append, because the caret moved and
// the frame loop scrolls to a caret that moved. Pinned now means "the last row is
// on screen", asked of the same scroll model the scrollbar draws from
// (doc_max_top; doc_filter_max_top in the filter view), so it holds with wrap on
// and in the filter view without a case of its own.
package main

import base "src:base"
import plat "src:platform"

// The view is at the bottom: scrolling down would not move it.
//
// `view_rows` is the frame's own row count (frame_doc_resync writes it), so a tab
// that has never been laid out has none and is never pinned -- it has no bottom
// to be at. The grid and full Preview lay out to their own measure and do not
// tail; Split's editor pane does.
doc_tail_pinned :: proc(doc: ^Document, t: ^plat.Text) -> bool {
	if doc == nil || doc.kind != .Text || doc_read_only_view(doc) || doc.view_rows <= 0 {return false}
	if doc_filtering(doc) {return doc.filter_top >= doc_filter_max_top(doc, doc.view_rows)}
	return doc.top >= doc_max_top(doc, t, doc.view_rows)
}

// The document is taller than the view, so it has a bottom that is not also its
// top. Read from the same scroll model as doc_tail_pinned.
doc_tail_scrollable :: proc(doc: ^Document, t: ^plat.Text) -> bool {
	if doc == nil || doc.view_rows <= 0 {return false}
	if doc_filtering(doc) {return doc_filter_max_top(doc, doc.view_rows) > 0}
	return doc_max_top(doc, t, doc.view_rows) > 0
}

// Put the view back at its bottom.
doc_tail_repin :: proc(doc: ^Document, t: ^plat.Text) {
	if doc_filtering(doc) {
		doc.filter_top = doc_filter_max_top(doc, doc.view_rows)
	} else {
		doc.top = doc_max_top(doc, t, doc.view_rows)
	}
}

// The content just changed under the view (an append, or a reload). `was_pinned`
// and `old_len` are what doc_tail_pinned and pt.length said BEFORE the change.
//
// A view that was not pinned is left exactly where it was: doc.top is a byte
// offset and an append never moves an earlier one, and doc_reload_forced keeps
// the offset too. The caret only rides the tail when the view does AND it sat at
// the old end with nothing selected -- the one case where leaving it behind
// would strand it on a line that is no longer the last.
doc_tail_follow :: proc(doc: ^Document, t: ^plat.Text, was_pinned: bool, old_len: int) {
	if doc.pt.length > old_len {doc.tail_grown = true}
	if !was_pinned {return}
	if doc.cursor == old_len && doc.anchor == old_len {
		doc.cursor = doc.pt.length
		doc.anchor = doc.cursor
	}
	doc_tail_repin(doc, t)
	// The filter list grows for as long as the search publishes, which on a big
	// tail is over several frames; doc_tail_after_merge keeps it at the bottom.
	doc.tail_follow = true
}

// Around the frame's find_merge: `pinned_before` is doc_tail_pinned read just
// before it. New filter rows arriving from a search an append started keep a
// pinned list at its bottom; a user who scrolled up in the meantime is not pinned
// any more and is left alone. Ends when the search does.
doc_tail_after_merge :: proc(doc: ^Document, t: ^plat.Text, pinned_before: bool) {
	if doc == nil || !doc.tail_follow {return}
	if pinned_before {doc_tail_repin(doc, t)}
	if find_settled(doc) {doc.tail_follow = false}
}

// One external change, reported by the watcher, applied to one document. The
// frame loop's merge calls this and nothing else for it, so tailfollowtest drives
// the same procedure the product runs.
//
// The three-way decision in the middle is the watcher merge's, moved here
// verbatim: a modified buffer is never touched, a pure append is absorbed, and
// anything else is a full reload. Only the pin is new -- read before, applied
// after, whichever branch changed the bytes (both bump `revision`).
doc_merge_disk_change :: proc(d: ^Document, stamp: plat.File_Stamp, t: ^plat.Text) {
	pinned, rev, old_len := doc_tail_pinned(d, t), d.revision, d.pt.length
	if d.modified {
		// Never discard the user's edits silently. Mark and let them choose.
		d.disk_changed = true
		d.disk_stamp = stamp
	} else if doc_absorb_append(d, stamp.size) {
		d.disk_stamp = stamp
	} else if !doc_reload(d) {
		d.disk_changed = true
		d.disk_stamp = stamp
	}
	if d.revision != rev {doc_tail_follow(d, t, pinned, old_len)}
}

// The whole of what the frame loop does with one reported change to `d`, in its
// order. A proc so csvedittest and tailfollowtest drive the sequence the product
// runs rather than a copy of it.
//
//  1. AN OPEN GRID CELL IS SETTLED FIRST -- committed if its text changed, closed
//     if not (table_edit_settle). It used to be CANCELLED here whenever the tab was
//     unmodified, on the grounds that the absorb or reload below rebuilds the
//     buffer under the edit's captured span. But the tab is unmodified BECAUSE the
//     typed text lives only in table_edit_buf, so the cancel threw it away with no
//     notice and nothing to undo -- on every append, which since tail-follow is
//     the normal life of a growing CSV. Committing instead puts the text in the
//     buffer, which makes the tab modified, which sends doc_merge_disk_change down
//     its MODIFIED branch: nothing is absorbed or reloaded, disk_changed is set and
//     the user chooses. An untouched cell commits nothing, the tab stays clean, and
//     the append is absorbed (or the rewrite reloaded) exactly as before.
//     Before the detach: the commit's line-identity check reads the bytes the edit
//     was opened on, and on a mapped file those are still the mapping. A rewrite
//     in place under a mapping fails that check and the commit refuses -- the same
//     "nowhere safe to write" answer it gives any moved line.
//  2. Off the mapping, before anything else touches the file (doc_detach_mapping).
//  3. Modified / append / reload, and the tail-follow pin (doc_merge_disk_change).
doc_take_disk_change :: proc(d: ^Document, stamp: plat.File_Stamp, t: ^plat.Text) {
	table_edit_settle(d)
	doc_detach_mapping(d)
	doc_merge_disk_change(d, stamp, t)
}

// --- what a reload keeps ---------------------------------------------------
//
// doc_reload_forced rebuilds the Document from a fresh doc_open, which zeroes
// everything. On the tail-follow path that rebuild is routine -- a BOM, a UTF-16
// or CP1252 log, or a rewrite all take it on every change -- so what it drops,
// the user loses once a second. What survives:
//
//   - the find bar: open/closed, mode, query, replacement, the three toggles,
//     which field has focus. The search RE-RUNS on the new bytes, without the
//     auto-jump, and the match that was current is made current again if one
//     still starts at the same offset (find_rerun_after_reload);
//   - the filter view, and its scroll row (clamped to the new list);
//   - bookmarks, ALL of them or NONE: kept only when the new text is
//     byte-identical to the old from offset 0 through the end of the last
//     bookmarked line (doc_reload_bookmarks_keep). A bookmark is an offset, and
//     after a rewrite or a rotation an offset that is still a line start names a
//     DIFFERENT line -- a confident wrong answer, which is worse than none. The
//     first version kept every offset that was still a line start and was exactly
//     that. The compare is capped at RELOAD_BOOKMARK_CAP; past it they are
//     dropped rather than guessed at. No notice says so: none exists for lost
//     bookmarks, and this path has no App to raise one on (owed);
//   - horizontal scroll, the view's measured size, the tab's `gen` (the watcher
//     matches reports by it), and whether the file has grown before.
//
// Position (caret, selection, top) and the view mode were already kept by
// doc_reload_forced itself; a pinned view is re-pinned by doc_tail_follow.
// Undo history is deliberately NOT kept: it describes a buffer that is gone.
Reload_Carry :: struct {
	find:       Find,
	filter:     bool,
	filter_top: int,
	bookmarks:  [dynamic]int,
	// The old text from 0 through the end of the last bookmarked line, which the
	// new text must reproduce exactly for the bookmarks to survive. nil = drop.
	bm_prefix:  []u8,
	current_at: int, // offset of the current match, -1 = none
	h_scroll:   int,
	view_cols:  int,
	view_rows:  int,
	snap_cols:  int,
	gen:        u64,
	tail_grown: bool,
}

// Move what survives out of `doc`, leaving it nothing doc_close would free twice.
doc_reload_carry_take :: proc(doc: ^Document) -> (c: Reload_Carry) {
	f := &doc.find
	c.current_at = -1
	if f.current >= 0 && f.current < len(f.matches) {c.current_at = f.matches[f.current]}
	// The settings, not the results: matches/merged/current belong to a search
	// over bytes that are about to be freed, and keeping them would be the
	// stale-index shape development-loop §4 calls Shape B.
	c.find = Find {
		active       = f.active,
		replace_mode = f.replace_mode,
		field        = f.field,
		regex        = f.regex,
		case_sens    = f.case_sens,
		whole_word   = f.whole_word,
		query        = f.query,
		replace      = f.replace,
		current      = -1,
		last_current = -1,
	}
	f.query, f.replace = {}, {}
	c.filter, c.filter_top = doc.filter, doc.filter_top
	c.bookmarks, doc.bookmarks = doc.bookmarks, nil
	if len(c.bookmarks) > 0 {
		last := c.bookmarks[len(c.bookmarks) - 1]
		if last < RELOAD_BOOKMARK_CAP {
			// Through the last bookmarked line's '\n' (or the old end, if that line
			// had none), scanning no further than the cap allows.
			e := base.pt_line_end_cap(&doc.pt, last, RELOAD_BOOKMARK_CAP - last)
			span := min(e + 1, doc.pt.length)
			if span <= RELOAD_BOOKMARK_CAP {
				c.bm_prefix = make([]u8, span)
				if base.pt_read(&doc.pt, 0, c.bm_prefix) != span || base.pt_faulted(&doc.pt) {
					delete(c.bm_prefix)
					c.bm_prefix = nil
				}
			}
		}
	}
	c.h_scroll = doc.h_scroll
	c.view_cols, c.view_rows, c.snap_cols = doc.view_cols, doc.view_rows, doc.snap_cols
	c.gen = doc.gen
	c.tail_grown = doc.tail_grown
	return
}

doc_reload_carry_put :: proc(doc: ^Document, c: ^Reload_Carry) {
	doc.gen = c.gen
	doc.tail_grown = c.tail_grown
	doc.h_scroll = c.h_scroll
	doc.view_cols, doc.view_rows, doc.snap_cols = c.view_cols, c.view_rows, c.snap_cols

	delete(doc.bookmarks) // a fresh doc_open has none; freed rather than assumed
	doc.bookmarks = c.bookmarks
	c.bookmarks = nil
	if !doc_reload_bookmarks_keep(doc, c.bm_prefix) {clear(&doc.bookmarks)}
	delete(c.bm_prefix)
	c.bm_prefix = nil

	delete(doc.find.query)
	delete(doc.find.replace)
	doc.find = c.find
	c.find = {}
	doc.filter = c.filter && doc.find.active
	find_rerun_after_reload(doc, c.current_at)
	if doc.filter {
		doc.filter_top = clamp(c.filter_top, 0, doc_filter_max_top(doc, max(1, doc.view_rows)))
	}
}

// How much old text a reload will compare to keep bookmarks. A log's bookmarks
// sit near its top or near its tail; past this the copy and the compare would
// cost a frame, and the answer on a file that big is "drop them".
RELOAD_BOOKMARK_CAP :: 4 << 20

// The new buffer starts with exactly `prefix`. nil (nothing to compare, or the
// old text was not captured) is "no".
doc_reload_bookmarks_keep :: proc(doc: ^Document, prefix: []u8) -> bool {
	if prefix == nil || doc.pt.length < len(prefix) {return false}
	now := make([]u8, len(prefix))
	defer delete(now)
	if base.pt_read(&doc.pt, 0, now) != len(now) || base.pt_faulted(&doc.pt) {return false}
	return string(now) == string(prefix)
}
