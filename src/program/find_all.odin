// Layer: program -- Find in All Tabs (the project notes, competitors-2026-12 gap 5).
//
// ONE toggle in the find bar ("All tabs", Alt+A), drawn only while more than one
// text tab is open, off by default and never saved: principle 3 (fight options)
// says a scope is the most this earns, not a second find surface. With it on:
//
//   - the count reads `3 of 41 in 4 tabs`: the active tab's own search, plus a
//     COUNT-ONLY search of every other text tab (Find_Count, find.odin) -- the
//     same scan on the same worker, holding a file source in the same 50 ms
//     slices, so the number a tab shows here is the number its own bar finds;
//   - stepping (F3/Shift+F3, Enter/Shift+Enter, the arrows) walks this tab's
//     matches, and past the last one moves to the next tab in strip order that
//     has any, wrapping, taking the query with it (find_all_adopt);
//   - Replace All asks once and replaces in every tab, one undo step per tab;
//   - the filter shows the lines of all tabs (all_list.odin), not only of this one.
//
// A count is keyed on (doc.revision, pt.length, find_all_key): an edit or a new query
// makes it stale, and find_all_tick restarts it. At most FIND_ALL_WORKERS large tabs are
// counted at once; small ones are counted inline the way find_recompute scans them.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:time"
import base "src:base"

FIND_ALL_WORKERS :: 2
// How long one frame counts small tabs. The rest of them is for the next frame, which comes
// at once (find_all_wait_ms).
FIND_ALL_FRAME :: 6 * time.Millisecond

// What every tab is searched for, as one number. With the list of all tabs on, the text that
// it shows the lines of: the last good one while a regex is being typed, and the hidden texts
// count for all of them.
find_all_key :: proc(src: ^Document) -> u64 {
	f := &src.find
	if !f.all.on {return find_query_key(src)}
	if f.bad {find_good_swap(f)}
	defer if f.bad {find_good_swap(f)}
	return filter_key(src) if hide_on(src) else find_query_key(src)
}

@(private = "file")
find_all_asks :: proc(src: ^Document) -> bool {
	if src.find.all.on {return find_shown_query(src) != "" || hide_on(src)}
	return len(src.find.query) > 0
}

// Text tabs open in this window. The scope is offered only past one.
@(optimization_mode = "favor_size")
find_text_tabs :: #force_no_inline proc(app: ^App) -> int {
	n := 0
	for d in app.docs {if d != nil && d.kind == .Text {n += 1}}
	return n
}

// THE ONE ANSWER to "is the scope chip drawn, and is it on", handed by the
// caller to every procedure that places row 0 of the bar (find_controls), so the
// draw, the click, the hover and the driver's layout cannot disagree.
@(optimization_mode = "favor_size")
find_scope :: #force_no_inline proc(app: ^App) -> Find_Scope {
	if app == nil {return {}}
	offered := find_text_tabs(app) > 1
	return {offered = offered, on = offered && app.find_all}
}

// Alt+A, the chip, the palette, View > Find: All Tabs. Refused with a note when
// there is only one tab (the chip is not drawn then, and a hidden mode is the
// thing the chips exist to prevent).
@(optimization_mode = "favor_size")
find_all_toggle :: proc(app: ^App) -> bool {
	if !find_scope(app).offered {
		app_note(app, "Find in all tabs needs a second tab.")
		return false
	}
	app.find_all = !app.find_all
	if !app.find_all {find_all_stop(app)}
	return true
}

// Stop every tab's count (the scope went off, or the window is closing).
find_all_stop :: proc(app: ^App) {
	for d in app.docs {if d != nil {find_count_stop(d)}}
}

// Once per frame, after find_merge: reap finished count workers, and start a
// count for every other text tab whose count is stale for the active query.
//
// Returns whether a step that waited went on to another tab.
find_all_tick :: proc(app: ^App) -> (moved: bool) {
	if d := app_active(app); d != nil {moved = find_hop(app, d)}
	for d in app.docs {
		if d == nil {continue}
		if d != app_active(app) {d.find.aim_tabs = false} // the person left it: its step stays in it
		find_count_reap(d)
		find_count_look(d)
		doc_arena_tick(d)
	}
	replace_all_tick(app)
	src := app_active(app)
	app.find_more = false
	if !find_scope(app).on || src == nil || src.kind != .Text || !src.find.active || !find_all_asks(src) {return moved}
	key := find_all_key(src)
	f := &src.find
	keep := f.all.on
	busy := 0
	for d in app.docs {if d != nil && d.fcount.s.th != nil {busy += 1}}
	if keep && src.fcount.s.store != nil && src.fcount.s.th == nil {find_count_stop(src)} // it has the matches of its own search
	cost := 0
	t0 := base.tick()
	for d in app.docs {
		if d == nil || d == src || d.kind != .Text || d.later != nil {continue} // not read yet: no count, and the search is not over
		if find_count_current(d, key) && (!keep || d.fcount.s.store != nil || intrinsics.atomic_load(&d.fcount.s.truncated)) {
			if d.fcount.owed && intrinsics.atomic_load(&d.fcount.s.done) {
				if d.pt.length - d.fcount.length > SEARCH_SYNC_MAX && busy >= FIND_ALL_WORKERS {continue}
				if find_count_on(d) {busy += 1}
			} else if find_count_waiting(d) && busy < FIND_ALL_WORKERS {
				find_count_go(d)
				busy += 1
			}
			if d.fcount.live {continue}
		}
		if time.tick_since(t0) > FIND_ALL_FRAME {
			app.find_more = true
			break
		}
		own := 1 if d.fcount.s.th != nil else 0 // a stale worker of its own is replaced, not added
		if d.pt.length > SEARCH_SYNC_MAX && busy - own >= FIND_ALL_WORKERS {continue} // a later frame
		ask := Count_Ask{f.query[:], f.regex, f.case_sens, f.whole_word, keep, nil}
		if keep && f.bad {ask.query, ask.regex, ask.case_sens, ask.whole_word = f.good.query[:], f.good.regex, f.good.case_sens, f.good.whole_word}
		if keep && hide_on(src) {ask.hide = f.hide.texts[:]}
		started := find_count_ask(d, key, ask, busy - own < FIND_ALL_WORKERS)
		busy += (1 if started else 0) - own
		// Small tabs are counted here, on this thread: no more of a slow pattern in one
		// frame than one search of the active tab may cost.
		cost += d.fcount.s.cost
		if cost > REGEX_WORK {
			app.find_more = true
			break
		}
	}
	return moved
}

// How long the main loop may sleep while tabs are counted. A worker sends no message when it
// is done, and with the list of all tabs on the screen its lines are waited for.
find_all_wait_ms :: proc(app: ^App) -> (ms: int, ok: bool) {
	src := app_active(app)
	if src == nil || !find_all_running(app) {return}
	if app.find_more {return 1, true}
	if !src.find.all.on {return}
	key := find_all_key(src)
	for d in app.docs { // one that waits for a worker that is free soon
		if d != nil && d != src && d.kind == .Text && d.later == nil && (!find_count_current(d, key) || find_count_waiting(d)) {return 4, true}
	}
	return 33, true
}

// Should the main loop keep polling: a count is running or still to start.
find_all_running :: proc(app: ^App) -> bool {
	for d in app.docs {if d != nil && d.fcount.s.th != nil {return true}}
	src := app_active(app)
	if !find_scope(app).on || src == nil || !src.find.active || !find_all_asks(src) {return false}
	key := find_all_key(src)
	for d in app.docs {
		if d != nil && d != src && d.kind == .Text && (!find_count_current(d, key) || find_count_waiting(d) || d.fcount.owed) {return true}
	}
	return false
}

// Is all that can be counted now counted? A tab whose file is not read while memory is short
// has no end that a person could wait for, nor has one in a careful start. `unread`: how many of those there are.
@(optimization_mode = "favor_size")
find_all_counted :: proc(app: ^App) -> (counted: bool, unread: int) {
	src := app_active(app)
	short := later_paused()
	for d in app.docs {
		if d == nil {continue}
		if d.fcount.s.th != nil {return false, 0}
		if d == src || d.kind != .Text {continue}
		if short && tab_later_waits(d) {
			unread += 1
		} else if key := find_all_key(src); !find_count_current(d, key) || find_count_waiting(d) || d.fcount.owed {
			return false, 0
		}
	}
	return true, unread
}

// Matches in one tab for the active query: the active tab's own search, or the
// tab's count. `partial` while either is still running, or when no count for this query exists yet.
@(optimization_mode = "favor_size")
find_all_tab_count :: proc(app: ^App, d: ^Document, key: u64) -> (n: int, partial: bool) {
	if d == app_active(app) {
		f := &d.find
		n = find_total(d)
		// Mid-restart after an edit, the last published figure (find_status_info).
		if n == 0 && !find_settled(d) {n = f.last_total}
		return n, !find_settled(d) || f.truncated
	}
	if !find_count_current(d, key) {return 0, true}
	c, done := find_count_read(d)
	if d.fcount.s.store != nil {c = d.fcount.view.n} // what the list shows
	return c, !done || d.fcount.owed || intrinsics.atomic_load(&d.fcount.s.truncated)
}

Find_All_Total :: struct {
	total:   int, // matches in every text tab
	tabs:    int, // tabs holding at least one
	before:  int, // matches in the tabs left of the active one (strip order)
	partial: bool, // some count is not final: the total is a floor
	unread:  bool, // a tab's file could not be read to its end: a floor too, for good
}

@(optimization_mode = "favor_size")
find_all_totals :: proc(app: ^App) -> (t: Find_All_Total) {
	src := app_active(app)
	if src == nil {return}
	key := find_all_key(src)
	for d, slot in app.docs {
		if d == nil || d.kind != .Text {continue}
		n, partial := find_all_tab_count(app, d, key)
		if slot < app.active {t.before += n}
		t.total += n
		if n > 0 {t.tabs += 1}
		if partial {t.partial = true}
		if find_tab_unread(d, d == src, key) {t.unread = true}
	}
	return
}

// The find bar's count text and whether it is the "nothing found" state (drawn
// in danger). ONE producer for both, so the color cannot describe one scope
// while the text describes the other. Off scope it is find_status_info's text.
// Danger is for three states only: a regex that does not compile, and a search that
// is OVER and found nothing, or could not read the file to its end. One that still runs
// has found nothing yet.
find_bar_count :: proc(app: ^App, doc: ^Document) -> (text: string, none: bool) {
	f := &doc.find
	if search_bad_pattern(doc) {return find_status_info(doc), true}
	if f.all.on {return all_count_text(app, doc)}
	if !find_scope(app).on || len(f.query) == 0 {
		return find_status_info(doc), find_total(doc) == 0 && len(f.query) > 0 && find_settled(doc)
	}
	t := find_all_totals(app)
	plus := "+" if t.partial || t.unread else ""
	if t.total == 0 {
		if f.truncated {return FIND_NO_MEMORY, true}
		if t.partial {return FIND_SEARCHING, false} // still counting: no number yet, like one tab
		return FIND_UNREADABLE if t.unread else "No matches", true
	}
	where_ := count_noun(t.tabs, "tab", "tabs")
	if f.current >= 0 && f.current < find_total(doc) && !find_current_left(doc) {
		return fmt.tprintf("%s of %s%s in %s", count_text(t.before + f.current + 1), count_text(t.total), plus, where_), false
	}
	return fmt.tprintf("%s%s in %s", count_text(t.total), plus, where_), false
}

// Step through matches with the scope on. Inside the active tab it is
// find_next/find_prev; at its edge -- past its last match forward, before its
// first backward, or with none at all -- it moves to the nearest tab in strip
// order (wrapping) whose count is above zero, opens the bar there with this
// query, and selects that tab's first (forward) or last (backward) match. With
// no other tab holding a match it wraps inside this one, as one tab does.
//
// Forward, only from a SETTLED search: an edge that is merely the end of what
// has been published so far is not the end of the tab.
@(optimization_mode = "favor_size")
find_step :: proc(app: ^App, doc: ^Document, forward: bool) {
	if doc == nil || !doc.find.active || len(doc.find.query) == 0 {return}
	at, from_caret := find_step_from_caret(doc, forward)
	if app != nil && find_all_step(app, doc, forward) {return}
	if from_caret {
		find_aim(doc, 1 if forward else -1, at)
		return
	}
	tabs := app != nil && doc == app_active(app) && find_scope(app).on
	if forward {find_next(doc, tabs)} else {find_prev(doc, tabs)}
	if tabs {find_hop(app, doc)}
}

// A step that had to wait for its match came to the end of this tab: on to the next one, or
// with none, round in this one. Returns whether another tab is in front now.
@(optimization_mode = "favor_size")
find_hop :: proc(app: ^App, doc: ^Document) -> (moved: bool) {
	dir := doc.find.hop
	if dir == 0 {return false}
	doc.find.hop = 0
	if find_all_step(app, doc, dir > 0) {return true}
	if dir > 0 {find_next(doc)} else {find_prev(doc)}
	return false
}

@(optimization_mode = "favor_size")
find_all_step :: proc(app: ^App, src: ^Document, forward: bool) -> (moved: bool) {
	if src != app_active(app) || !find_scope(app).on || len(src.find.query) == 0 {return false}
	f := &src.find
	n := find_total(src)
	// Backward past the FIRST match is an edge however far the scan has got
	// (matches publish in offset order); forward past the last, or with none,
	// is one only once the scan is settled.
	edge: bool
	switch {
	case !forward && n > 0:
		edge = f.current == 0
	case:
		edge = find_settled(src) && (n == 0 || f.current == n - 1)
	}
	if !edge {return false}
	key := find_query_key(src)
	cnt := len(app.docs)
	for k in 1 ..< cnt {
		slot := (app.active + (k if forward else cnt - k)) % cnt
		d := app.docs[slot]
		if d == nil || d.kind != .Text {continue}
		if c, _ := find_all_tab_count(app, d, key); c == 0 {continue}
		app_activate(app, slot)
		text_keys := find_text_has_keys(src)
		if d.filter && !src.filter {find_set_filter(d, false)} // the card comes along, and with it the text: not a filter that this tab had
		find_all_adopt(d, src)
		d.find.text_keys = text_keys // the keyboard stays where it was, a field or the text
		d.find.jumped = true // the step selects, not the caret-nearest jump
		// The first match as soon as one is published, the last once the scan is
		// done: at once when the search ran inline.
		find_merge(d)
		find_aim(d, 1 if forward else -1, 0, reveal = true)
		return true
	}
	return false
}

// Give `dst` the find bar `src` has: the query, the replacement and the three
// toggles, open, searching. Its own search is reused when it is already for
// this query; otherwise it restarts with the auto-select spent.
@(optimization_mode = "favor_size")
find_all_adopt :: proc(dst, src: ^Document) {
	if dst == src {return}
	same := dst.find.active && !dst.find.dirty && find_query_key(dst) == find_query_key(src)
	df, sf := &dst.find, &src.find
	clear(&df.query)
	append(&df.query, ..sf.query[:])
	clear(&df.replace)
	append(&df.replace, ..sf.replace[:])
	df.regex, df.case_sens, df.whole_word = sf.regex, sf.case_sens, sf.whole_word
	if same {
		df.replace_mode = sf.replace_mode
		return
	}
	find_open_seeded(dst, sf.replace_mode, "", false, no_jump = true)
}

// Replace All across every text tab: each tab's search is brought up to date
// with this query and run to the end (find_wait -- blocking on a multi-GB tab,
// as a single tab's complete Replace All is), then replaced as one undo step in
// that tab (replace_many.odin). A tab whose view is read-only (the grid,
// a full Preview) is skipped and counted. A tab whose bar was closed has it
// closed again afterwards, so its results do not stay in memory.
//
// All or nothing in each tab: one that could not be replaced to its end is named in the
// result.
//
// `only`: the tabs the user confirmed (Replace_Tabs' frozen set, question.odin).
// A tab not in it is left alone even if it now holds matches -- a tab opened, or
// handed over, while the question showed was never in the number asked about.
Replace_Tabs_Result :: struct {
	replaced, tabs, skipped: int,
	refused, why:            string, // the first tab that was not done, and why; "" when every tab was
	more:                    int, // how many others were not
	changed:                 bool, // a text is another one now, so there is something to undo
}

find_all_replace_all :: proc(app: ^App, only: []Replace_Tab = nil) -> (r: Replace_Tabs_Result) {
	src := app_active(app)
	// The first tab where nothing was replaced, and why.
	refuse :: proc(r: ^Replace_Tabs_Result, d: ^Document, why: string) {
		if r.refused == "" {r.refused, r.why = doc_display_name(d), why} else {r.more += 1}
	}
	if src == nil {return}
	key := find_query_key(src)
	for d, slot in app.docs {
		if d == nil || d.kind != .Text {continue}
		if only != nil {
			in_set := false
			for t in only {if t.gen == d.gen {in_set = true;break}}
			if !in_set {continue}
		}
		if !tab_load_now(app, slot) {continue}
		if d != src {
			if n, partial := find_all_tab_count(app, d, key); n == 0 && !partial {continue}
		}
		if doc_read_only_view(d) {
			r.skipped += 1
			continue
		}
		// The confirmed text, or none (edit_may_begin): the search of the tab before this
		// one can have taken a while.
		if doc_source_fresh(d) != .Ready {
			refuse(&r, d, "The file changed on disk.")
			continue
		}
		was_open := d.find.active
		if d != src {
			// The hidden texts are the asking tab's own. This one can have a filter too, and it
			// was asked about, and counted, without it.
			d.find.hide.off = hide_on(d)
			find_all_adopt(d, src)
			if d.find.hide.off {hide_changed(d)}
		}
		find_wait(d)
		before := d.state_id
		one := find_replace_all_ex(d)
		if replace_undo_add(app, d, before, !r.changed) {r.changed = true}
		if text := replace_refused_text(d, one); text != "" {
			refuse(&r, d, text)
		} else if one.why == .No_Memory {
			refuse(&r, d, NO_MEMORY_NOTE)
		} else if !one.complete {
			refuse(&r, d, "The rest of the file could not be read.")
		}
		if one.replaced > 0 {
			r.replaced += one.replaced
			r.tabs += 1
		}
		hid := d.find.hide.off
		d.find.hide.off = false
		if d != src && !was_open {find_close(d)} else if hid {hide_changed(d)}
		if one.why == .Stopped {return} // the tabs before it are done, the ones after it are left alone
	}
	return
}
