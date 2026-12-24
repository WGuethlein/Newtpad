// Layer: program -- THE LINES OF ALL TABS IN ONE LIST (design 2026-12-23, "A results list for
// Find in All Tabs").
//
// It is the filter, over all tabs: the filter is on and "All tabs" is on (all_list_settle). The
// list lies over the text of the tab in front, whose Find has the search field, and under the
// filter bar. For each tab with a match there is a heading, and below it the lines.
//
// NOTHING IS COPIED. Each tab has the results of its own search (Find.view for the one in
// front, Find_Count.view for the others), and the list is their sum: a row is found by
// adding up the tabs, and only the rows on the screen are read. The rows of one tab are the
// filter's own (filter_row_at), so nearby lines and hidden texts mean here what they mean there.
//
// A PLACE IN THE LIST IS "THIS TAB, THIS LINE" and never a number of a row (All_Place): 500 new
// lines in the first log do not move what a person reads.
//
// THE LIST BELONGS TO THE WINDOW. A tab that comes to the front ends it (all_list_settle), and
// Ctrl+Shift+F brings it back at the same row (All_List.back).
//
// The paint and the geometry are in all_draw.odin, the replace is in all_replace.odin.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"

// What the tab in front knows of the list over it, for the procedures that have no App.
// all_sum fills in the numbers.
All_Here :: struct {
	on:        bool,
	keys:      bool, // the list has the keyboard, not a field of Find
	rows:      int, // headings and lines
	line:      int, // the line number of the row with the keyboard; 0: none
	using sum: All_Sum,
}

All_Sum :: struct {
	matches, lines, tabs: int, // of the tabs with a match
	searched:             int, // the text tabs there are
	take, take_tabs:      int, // what a replace changes: matches, and the tabs they are in
	stays:                int, // tabs with a match that a replace leaves alone (all_tab_stays)
	final:                bool, // no number changes any more by itself
	unread:               int, // tabs whose file nobody reads now (later_paused)
	short:                bool, // a tab could not be searched to its end
	scan:                 f32, // how much of all the texts is searched, 0..1
}

// A row, as something that stays true while rows come and go above it.
All_Place :: struct {
	gen:    u64, // the tab; 0: no place
	head:   bool, // its heading
	ls, no: int, // the line: where it starts, and its number
	epoch:  u64, // Document.offset_epoch for `ls`. Another one now: the number says it
	m:      int, // the match in it that is the current one, -1: none
}

// What the window remembers of a tab in the list.
All_Tab :: struct {
	gen:    u64,
	folded: bool,
	out:    [2]All_Out, // the lines that a replace leaves alone (all_replace.odin): now, and before the last replace
	seen:   All_Seen,
}

All_List :: struct {
	on:     bool,
	src:    u64, // the tab whose Find is the list's
	front:  u64, // the tab in front when all_list_settle looked last
	key:    u64, // what is searched for (find_all_key)
	at:     All_Place, // the row with the keyboard, or the one that had it
	at_i:   int, // ...as a number, at the last frame: for when its tab is closed
	top:    All_Place, // the first row on the screen; no place: the list's start
	top_i:  int, // ...as a number, for this frame
	fit:    int, // the rows that fit, at the last frame
	reveal: bool, // bring `at` on the screen
	digits: int, // room for the line numbers. It only grows, so that the text does not move
	tabs:   [dynamic]All_Tab,
	back:   struct {
		key:     u64,
		at, top: All_Place,
	},
	held:   bool, // a button is held down, and only the list knows (all_list_press)
	drag:   bool, // ...on its scroll bar
	grab:   f32,
	undo:   All_Undo,
}

all_list_free :: proc(a: ^All_List) {
	for &t in a.tabs {for &o in t.out {delete(o.lines)}}
	delete(a.tabs)
	a^ = {}
}

// What is remembered of tab `d`, nil: nothing yet.
all_tab_of :: proc(app: ^App, d: ^Document) -> ^All_Tab {
	tabs := app.all.tabs[:]
	if k := d.all_at - 1; k >= 0 && k < len(tabs) && tabs[k].gen == d.gen {return &tabs[k]}
	for &t, k in tabs {
		if t.gen != d.gen {continue}
		d.all_at = k + 1
		return &t
	}
	return nil
}

all_tab :: proc(app: ^App, d: ^Document) -> ^All_Tab {
	if t := all_tab_of(app, d); t != nil {return t}
	if n, _ := append(&app.all.tabs, All_Tab{gen = d.gen}); n != 1 { // no memory: it is not remembered
		@(static) nobody: All_Tab
		nobody = {}
		return &nobody
	}
	d.all_at = len(app.all.tabs)
	return &app.all.tabs[len(app.all.tabs) - 1]
}

@(private = "file")
all_folded :: proc(app: ^App, d: ^Document) -> bool {
	t := all_tab_of(app, d)
	return t != nil && t.folded
}

all_doc :: proc(app: ^App, gen: u64) -> (d: ^Document, slot: int) {
	for x, i in app.docs {if x != nil && x.gen == gen {return x, i}}
	return nil, -1
}

// --- on and off -----------------------------------------------------------------------------

// Is the list on the screen? The one place that turns it on and off: before each event and
// after each command, so that whoever asks Find.all.on has the answer for this moment.
all_list_settle :: proc(app: ^App) {
	a := &app.all
	d := app_active(app)
	want := d != nil && d.kind == .Text && d.find.active && d.filter && find_scope(app).on
	front := d.gen if d != nil else 0
	if want && a.front != 0 && a.front != front {
		// Another tab came to the front, and it has a filter of its own: that is what it shows.
		want, app.find_all = false, false
	}
	a.front = front
	if a.on && (!want || !d.find.all.on) {
		a.back = {a.key, a.at, a.top}
		a.on, a.held, a.drag = false, false, false
		for &t in a.tabs {t.seen, t.out[1].live = {}, false}
		for x in app.docs {
			if x == nil || !x.find.all.on {continue}
			keys := x.find.all.keys
			x.find.all = {}
			if x != d {
				find_close(x) // the tab was left while its list was on the screen
				continue
			}
			if keys && x.filter {_ = filter_focus_list(x)} // All tabs was turned off: this tab's own list has the keys
		}
		// What the lines were read from is not needed any more.
		for x in app.docs {if x != nil && x != d {doc_blocks_drop(x)}}
	}
	if !want {return}
	was_on := a.on
	if !a.on {
		if a.undo.gen != 0 {all_undo_mark(app, d)}
		a.on, a.src, a.key = true, d.gen, 0
		d.find.all = {on = true, keys = d.fsel.focus}
		d.fsel.focus, d.fsel.drag, d.fsel.dragging = false, false, false
		d.find.text_keys = false
		table_edit_settle(d) // what is typed in a cell is a part of the text
		for i := len(a.tabs) - 1; i >= 0; i -= 1 { // tabs that were closed
			if x, _ := all_doc(app, a.tabs[i].gen); x != nil {continue}
			for &o in a.tabs[i].out {delete(o.lines)}
			unordered_remove(&a.tabs, i)
		}
	}
	if key := find_all_key(d); key != a.key {
		// Another search: from the top, all of it open, and no line left out. The one that the
		// list was left with: as it was.
		a.key, a.at, a.top, a.top_i, a.digits, a.drag = key, {}, {}, 0, 0, false
		if a.back.key == key {
			a.at, a.top, a.reveal = a.back.at, a.back.top, true
			if a.at.gen != 0 {d.find.all.keys = true}
		} else {
			for &t in a.tabs {
				t.folded = false
				if was_on {all_out_keep(&t, key)} else {t.out[0].live, t.out[1].live = false, false}
			}
		}
		a.back = {}
	}
	all_sum(app, d)
}

@(private = "file")
doc_blocks_drop :: proc(d: ^Document) {
	if d.fsrc != nil && plat.file_source_state(d.fsrc) < .Changed {plat.file_source_trim(d.fsrc)}
}

// Ctrl+Shift+F, the menu, the palette: the list, from anywhere, with the selection as the
// search text. When it is on the screen already the keyboard goes to the field.
all_list_open :: proc(app: ^App, doc: ^Document) {
	if doc == nil || doc.kind != .Text {return}
	had := focus_in_field(app, doc)
	focus_chrome_leave(app)
	if doc.find.all.on {
		find_give_field_keys(doc, 0)
		if !had {field_select_all(&doc.find.fstate[0], doc.find.query[:])}
		return
	}
	seed, has := find_seed(doc)
	app.find_all = find_text_tabs(app) > 1 // with one tab it is the filter of that tab
	// The list is the window's: it comes back with what it was looking for, in whatever tab.
	if last, _ := all_doc(app, app.all.src); app.find_all && !has && !doc.find.active && last != nil && last != doc && len(last.find.query) > 0 {
		f, g := &doc.find, &last.find
		clear(&f.query)
		append(&f.query, ..g.query[:])
		clear(&f.replace)
		append(&f.replace, ..g.replace[:])
		f.regex, f.case_sens, f.whole_word, f.show_context = g.regex, g.case_sens, g.whole_word, g.show_context
	}
	find_set_filter(doc, true, restore = false)
	find_open_seeded(doc, doc.find.active && doc.find.replace_mode, seed, has, no_jump = true)
	if !had {field_select_all(&doc.find.fstate[0], doc.find.query[:])}
	all_list_settle(app)
}

// --- the results of the tabs ---------------------------------------------------------------

All_Trouble :: enum u8 {
	None,
	Unread, // its file is not read, and nobody reads it now
	Fault, // a part of the file could not be read
	Short, // there was no memory for all matches
}

// What tab `d` shows in the list. An empty view: nothing, or nothing yet.
all_view :: proc(src, d: ^Document, key: u64) -> (v: Match_View) {
	if d == src {return d.find.view}
	if !find_count_current(d, key) {return}
	return d.fcount.view
}

all_trouble :: proc(src, d: ^Document, key: u64) -> All_Trouble {
	if d.later != nil {return .Unread if later_paused() && tab_later_waits(d) else .None}
	if find_tab_unread(d, d == src, key) {return .Fault}
	if d == src {return .Short if d.find.truncated else .None}
	if find_count_current(d, key) && intrinsics.atomic_load(&d.fcount.s.truncated) {return .Short}
	return .None
}

// Is its number the last one?
all_final :: proc(src, d: ^Document, key: u64) -> bool {
	if d == src {return find_settled(d)}
	if d.later != nil {return later_paused() && tab_later_waits(d)}
	return find_count_current(d, key) && !d.fcount.owed && intrinsics.atomic_load(&d.fcount.s.done) && d.fcount.s.store != nil && d.fcount.view == store_view(d.fcount.s.store)
}

// THE FILTER'S PROCEDURES READ A TAB IN THE BACKGROUND between these two: its results stand in
// the place of the ones that its own Find has. Nothing else may run in between.
All_Peek :: struct {
	view:           Match_View,
	dirty, context_: bool,
	gen:            u64,
	on:             bool,
}

all_peek :: proc(src, d: ^Document) -> (p: All_Peek) {
	if d == src {return}
	p = {d.find.view, d.find.dirty, d.find.show_context, d.filter_gen, true}
	d.find.view, d.find.dirty, d.find.show_context = d.fcount.view, false, src.find.show_context
	d.filter_gen = 1 << 63 | d.fcount.serial // so that what filter_ctx knows of another list is not taken for this one's
	return
}

all_unpeek :: proc(d: ^Document, p: All_Peek) {
	if !p.on {return}
	d.find.view, d.find.show_context, d.filter_gen = p.view, p.context_, p.gen
	d.find.dirty = d.find.dirty || p.dirty // an edit in between made it so
}

// A tab's part of the list: its heading is row `first`, and `n` counts it too.
All_Seg :: struct {
	d:        ^Document,
	slot:     int,
	first, n: int,
	folded:   bool,
	trouble:  All_Trouble,
}

all_segs :: proc(app: ^App, src: ^Document) -> (segs: []All_Seg, total: int) {
	out := make([dynamic]All_Seg, 0, len(app.docs), context.temp_allocator)
	key := app.all.key
	for d, slot in app.docs {
		if d == nil || d.kind != .Text {continue}
		v := all_view(src, d, key)
		tr := all_trouble(src, d, key)
		if v.lines == 0 && tr == .None {continue}
		s := All_Seg{d, slot, total, 1, all_folded(app, d), tr}
		if !s.folded && v.lines > 0 {
			if src.find.show_context && !v.st.spec.lines {
				p := all_peek(src, d)
				s.n += filter_row_count(d)
				all_unpeek(d, p)
			} else {
				s.n += v.lines
			}
		}
		total += s.n
		append(&out, s)
	}
	return out[:], total
}

// The part that holds row `i`.
all_seg_of :: proc(segs: []All_Seg, i: int) -> int {
	for s, k in segs {if i < s.first + s.n {return k}}
	return len(segs) - 1
}

// Row `i`: a heading (`r` is zero), or a row of the filter.
all_row :: proc(src: ^Document, segs: []All_Seg, i: int) -> (k: int, r: Filter_Row, head, ok: bool) {
	if i < 0 || len(segs) == 0 {return}
	k = all_seg_of(segs, i)
	s := segs[k]
	if i >= s.first + s.n {return}
	if i == s.first {return k, {}, true, true}
	p := all_peek(src, s.d)
	r, ok = filter_row_at(s.d, i - s.first - 1)
	all_unpeek(s.d, p)
	return
}

@(private = "file")
all_place :: proc(src: ^Document, segs: []All_Seg, i: int) -> (p: All_Place) {
	k, r, head, ok := all_row(src, segs, i)
	if !ok {return}
	d := segs[k].d
	p = {gen = d.gen, head = head, ls = r.line_start, no = r.line_no, epoch = d.offset_epoch, m = -1}
	if !head && r.kind == .Match {
		pk := all_peek(src, d)
		if m, _, found := find_match(d, find_first_from(d, r.line_start)); found {p.m = m}
		all_unpeek(d, pk)
	}
	return
}

// The row where a place is now. Not ok: its line is not listed now, and `i` is what is nearest.
all_place_row :: proc(app: ^App, src: ^Document, segs: []All_Seg, p: All_Place) -> (i: int, ok: bool) {
	if p.gen == 0 {return 0, false}
	d, slot := all_doc(app, p.gen)
	for s in segs {
		if s.slot > slot {return s.first, false}
		if s.d.gen != p.gen {
			i = s.first + s.n - 1
			continue
		}
		if p.head || s.folded || s.n == 1 {return s.first, p.head || s.folded}
		pk := all_peek(src, d)
		defer all_unpeek(d, pk)
		ri: int
		same: bool
		if p.epoch == d.offset_epoch {
			ri, _ = filter_row_of(d, p.ls)
			r, _ := filter_row_at(d, ri)
			if r.line_start < p.ls {ri += 1} else {same = true}
		} else {
			// The text is another one: a replace, its undo, the file read again. The number of
			// the line still says where it was.
			k := max(find_line_by_no(d, p.no), 0)
			l, _ := find_line(d, k)
			if l.no < p.no && k + 1 < find_line_count(d) {
				k += 1
				l, _ = find_line(d, k)
			}
			same = l.no == p.no
			ri = l.row if d.filter_ctx.n > 0 else k
		}
		return s.first + 1 + min(ri, s.n - 2), same && ri <= s.n - 2
	}
	return
}

// --- the numbers ------------------------------------------------------------------------------

// Count everything that the bar, the button and the empty list say (All_Sum). Each caller of
// find_env asks for it, so the words and the list are of one moment.
all_sum :: proc(app: ^App, src: ^Document) {
	h := &src.find.all
	if !h.on {return}
	s := All_Sum{final = !src.find.bad}
	key := app.all.key
	rep := all_replacing(src)
	bytes, scanned := 1, 1
	for d in app.docs {
		if d == nil || d.kind != .Text {continue}
		s.searched += 1
		v := all_view(src, d, key)
		bytes += d.pt.length
		if all_final(src, d, key) {
			scanned += d.pt.length
		} else {
			s.final = false
			if d == src {scanned += find_scanned(d)} else if find_count_current(d, key) {scanned += intrinsics.atomic_load(&d.fcount.s.scanned)}
		}
		switch all_trouble(src, d, key) {
		case .None:
		case .Unread:
			s.unread += 1
		case .Fault, .Short:
			s.short = true
		}
		if v.lines == 0 {continue}
		s.tabs += 1
		s.lines += v.lines
		s.matches += v.n
		if !rep {continue}
		if all_tab_stays(src, d, key) != "" {
			s.stays += 1
		} else if n := v.n - all_out_count(app, src, d); n > 0 {
			s.take += n
			s.take_tabs += 1
		}
	}
	s.scan = f32(f64(scanned) / f64(bytes))
	if find_shown_query(src) == "" && !hide_on(src) {s.final = true} // nothing is searched for
	h.sum = s
}

// The count in the field: "7 matches", or "3 of 7" with a match in the list.
all_count_text :: proc(app: ^App, doc: ^Document) -> (text: string, none: bool) {
	s := doc.find.all.sum
	if find_shown_query(doc) == "" {return "", false}
	if s.matches == 0 {
		if !s.final {return FIND_SEARCHING, false}
		return FIND_UNREADABLE if s.short else "No matches", true
	}
	return find_count_words(all_current(app, doc), s.matches, !s.final || s.short), false
}

// Which match of all is the current one, from 0; -1: none.
@(private = "file")
all_current :: proc(app: ^App, src: ^Document) -> int {
	p := app.all.at
	if p.gen == 0 || p.head || p.m < 0 {return -1}
	n := 0
	for d in app.docs {
		if d == nil || d.kind != .Text {continue}
		if d.gen != p.gen {
			n += all_view(src, d, app.all.key).n
			continue
		}
		if d.offset_epoch != p.epoch {return -1}
		pk := all_peek(src, d)
		k := find_first_from(d, p.m)
		at, _, ok := find_match(d, k)
		all_unpeek(d, pk)
		return n + k if ok && at == p.m else -1
	}
	return -1
}

// "7 lines in 3 tabs". `widest`: with the highest numbers, for the room.
all_lines_text :: proc(doc: ^Document, widest := false) -> (long, short: string) {
	s := doc.find.all.sum
	if widest {
		short = fmt.tprintf("%s lines", count_text(max(s.lines, 9_999)))
		return fmt.tprintf("%s in %s tabs", short, count_text(max(s.searched, 10))), short
	}
	if find_shown_query(doc) == "" && !hide_on(doc) {return "", ""}
	if !s.final && s.lines == 0 {return "", ""}
	short = count_lines(s.lines)
	long = fmt.tprintf("%s in %s", short, count_noun(s.tabs, "tab", "tabs")) if s.tabs > 0 else short
	switch {
	case !s.final && !doc.find.bad:
		long = fmt.tprintf("%s so far", long)
	case doc.find.bad:
		long = fmt.tprintf("%s, still for \"%s\"", long, menu_quote_24(find_shown_query(doc)))
	case s.short:
		long = fmt.tprintf("%s, not all of them", long)
	case s.unread > 0:
		long = fmt.tprintf("%s, %s not read yet", long, count_noun(s.unread, "tab is", "tabs are"))
	}
	return
}

// What an empty list says, a sentence a row. None when there are lines.
all_empty_text :: proc(doc: ^Document) -> (lines: [2]string) {
	s := doc.find.all.sum
	if doc.find.all.rows > 0 {return}
	q := menu_quote_24(find_shown_query(doc))
	switch {
	case doc.find.bad:
		return {"The lines show when the regex is valid.", ""}
	case q == "" && !hide_on(doc):
		return {"Type what you look for.", fmt.tprintf("Lines from all %s tabs show here.", count_text(s.searched))}
	case !s.final:
		return {FIND_SEARCHING, ""}
	case q == "":
		return {"All lines are hidden.", ""}
	}
	lines[0] = fmt.tprintf("No lines with \"%s\"%s in the %s open tabs.", q, " that are not hidden" if hide_on(doc) else "", count_text(s.searched))
	return
}

// --- moving -------------------------------------------------------------------------------------

@(private = "file")
all_set :: proc(app: ^App, doc: ^Document, p: All_Place) {
	if p.gen == 0 {return}
	app.all.at, app.all.reveal = p, true
	doc.find.all.line = p.no
}

// Where the keyboard is in the list, or would be.
all_at_row :: proc(app: ^App, doc: ^Document, segs: []All_Seg) -> (i: int, ok: bool) {
	if app.all.at.gen == 0 {return app.all.top_i, false}
	i, _ = all_place_row(app, doc, segs, app.all.at)
	return i, true
}

// To row `i`, or past it the way `dir` says, when it is one that stands for lines that do not show.
all_select :: proc(app: ^App, doc: ^Document, i: int, dir := 1) {
	segs, total := all_segs(app, doc)
	if total == 0 {return}
	i := clamp(i, 0, total - 1)
	for dir in ([2]int{dir, -dir}) {
		for k := i; k >= 0 && k < total; k += dir {
			_, r, head, ok := all_row(doc, segs, k)
			if ok && (head || r.kind != .Gap) {
				all_set(app, doc, all_place(doc, segs, k))
				return
			}
		}
	}
}

@(private = "file")
all_move :: proc(app: ^App, doc: ^Document, by: int) {
	segs, _ := all_segs(app, doc)
	i, ok := all_at_row(app, doc, segs)
	all_select(app, doc, i + by if ok else i, 1 if by >= 0 else -1)
}

// Ctrl+Up and Ctrl+Down: the heading before, the next one.
@(private = "file")
all_move_head :: proc(app: ^App, doc: ^Document, dir: int) {
	segs, _ := all_segs(app, doc)
	if len(segs) == 0 {return}
	i, _ := all_at_row(app, doc, segs)
	k := all_seg_of(segs, i)
	if dir > 0 {k += 1} else if i == segs[k].first {k -= 1}
	if k >= 0 && k < len(segs) {all_select(app, doc, segs[k].first)}
}

all_fold :: proc(app: ^App, doc: ^Document, gen: u64, on: bool) {
	d, _ := all_doc(app, gen)
	if d == nil {return}
	all_tab(app, d).folded = on
	if on && app.all.at.gen == gen {all_set(app, doc, {gen = gen, head = true, m = -1})}
	all_sum(app, doc)
}

// F3, Shift+F3, and Enter in the search field: the next match, across the tabs.
all_step :: proc(app: ^App, doc: ^Document, forward: bool) {
	segs, _ := all_segs(app, doc)
	n := len(segs)
	if n == 0 || doc.find.all.matches == 0 {return}
	p := app.all.at
	k := 0 if forward else n - 1
	from := -1 // no place yet: from the end that lies behind
	for s, i in segs {if s.d.gen == p.gen {k, from = i, i}}
	for turn in 0 ..= n {
		s := segs[k]
		pk := all_peek(doc, s.d)
		total := find_total(s.d)
		x := 0 if forward else total - 1
		if turn == 0 && from == k {
			i, _ := all_place_row_in(doc, s, p)
			switch {
			case p.head:
				x = 0 if forward else -1
			case p.m >= 0 && p.epoch == s.d.offset_epoch:
				x = find_first_from(s.d, p.m + 1) if forward else find_first_from(s.d, p.m) - 1
			case:
				x = find_first_from(s.d, i) if forward else find_first_from(s.d, i) - 1
			}
		}
		at, _, ok := find_match(s.d, x)
		l: Store_Line
		if ok {l, ok = find_line(s.d, find_line_from(s.d, at))}
		all_unpeek(s.d, pk)
		if ok {
			if s.folded {all_fold(app, doc, s.d.gen, false)}
			all_set(app, doc, {gen = s.d.gen, ls = l.ls, no = l.no, epoch = s.d.offset_epoch, m = at})
			return
		}
		// The end of what is found so far is not the end: no turn to the other end of the list yet.
		if !doc.find.all.final && (forward ? k == n - 1 : k == 0) {return}
		k = (k + (1 if forward else n - 1)) % n
	}
}

// Where the line of a place starts now, in its own tab (between all_peek and all_unpeek).
@(private = "file")
all_place_row_in :: proc(src: ^Document, s: All_Seg, p: All_Place) -> (ls: int, ok: bool) {
	if p.head {return 0, false}
	if p.epoch == s.d.offset_epoch {return p.ls, true}
	l, found := find_line(s.d, max(find_line_by_no(s.d, p.no), 0))
	return l.ls, found
}

// ENTER, and a double click: to the line in its tab. The text has the keyboard, and Find stays
// open there with the same search, so F3 goes on from it. A heading opens or folds.
all_go :: proc(app: ^App, src: ^Document) {
	p := app.all.at
	d, slot := all_doc(app, p.gen)
	if d == nil {return}
	if p.head {
		all_fold(app, src, p.gen, !all_folded(app, d))
		return
	}
	segs, _ := all_segs(app, src)
	i, ok := all_place_row(app, src, segs, p)
	if !ok {return} // the line is not in the list any more
	if p.epoch != d.offset_epoch {p = all_place(src, segs, i)}
	n := 0
	if p.m >= 0 {
		pk := all_peek(src, d)
		at, len_, found := find_match(d, find_first_from(d, p.m))
		all_unpeek(d, pk)
		if found && at == p.m {n = len_} else {p.m = -1}
	}
	app.all.at = p
	if d != src {
		app_activate(app, slot)
		if app_active(app) != d {return}
		if d.filter {find_set_filter(d, false)}
		find_all_adopt(d, src)
	} else {
		find_set_filter(src, false)
		src.find.all = {}
	}
	all_list_settle(app) // the list is gone, and its place is kept
	at := p.m if p.m >= 0 else p.ls
	doc_run_end(d)
	if block_active(d) {block_clear(d)}
	d.anchor, d.cursor = at, at + n
	d.find.jumped = true
	find_give_text_keys(d)
	d.fsel.reveal = true
	if p.m >= 0 {
		find_merge(d)
		find_aim(d, 1, at, reveal = true) // it is the current match there, as soon as it is found
	}
}

// Ctrl+C: the line, or on a heading all the lines of that tab.
@(private = "file")
all_copy :: proc(app: ^App, doc: ^Document, w: ^plat.Window) {
	p := app.all.at
	segs, _ := all_segs(app, doc)
	i, ok := all_place_row(app, doc, segs, p)
	if !ok {return}
	k := all_seg_of(segs, i)
	d := segs[k].d
	pk := all_peek(doc, d)
	defer all_unpeek(d, pk)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	lo, hi := find_line_from(d, p.ls), find_line_from(d, p.ls)
	if p.head {lo, hi = 0, find_line_count(d) - 1}
	context_row := -1
	if !p.head {
		if l, found := find_line(d, lo); !found || l.ls != p.ls {context_row = p.ls} // a line near a match
	}
	had := d.pt.fault
	d.pt.fault = false
	for x in lo ..= hi {
		l, found := find_line(d, x)
		ls := context_row if context_row >= 0 else l.ls
		if !found && context_row < 0 {
			d.pt.fault = true
			break
		}
		end, exact := base.pt_line_end_cap_ex(&d.pt, ls, FILTER_COPY_MAX)
		if !exact || strings.builder_len(b) + end - ls > FILTER_COPY_MAX {
			d.pt.fault = had
			app_error(app, fmt.tprintf("Could not copy: the lines are over %d MB", FILTER_COPY_MAX / (1024 * 1024)))
			return
		}
		buf := make([]u8, end - ls, context.temp_allocator)
		got := base.pt_read(&d.pt, ls, buf)
		if got > 0 && buf[got - 1] == '\r' {got -= 1}
		if x > lo {strings.write_string(&b, "\r\n")}
		strings.write_bytes(&b, buf[:got])
	}
	bad := d.pt.fault
	d.pt.fault ||= had
	if bad {
		app_error(app, "Could not copy: part of the file could not be read")
		return
	}
	if ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd if w != nil else nil, strings.to_string(b)); ok {
		clip_inexact_note(app, nuls, stray, false)
	} else {
		app_error(app, clip_fail_text(why, false))
	}
}

// --- the keys -------------------------------------------------------------------------------------

ALL_READ_ONLY_NOTE :: "This list cannot be edited. Press Enter to go to the line."
ALL_COPY_NOTE :: "Ctrl+C copies the line, or on the name of a tab all its lines."

// A command while the list is on the screen: a key, the menu, the palette, a button. True: it
// was the list's, or it is one that would act on the text that nobody sees.
all_command :: proc(app: ^App, doc: ^Document, cmd: Command_Id, ev: plat.Key_Event, w: ^plat.Window) -> bool {
	keys := doc.find.all.keys
	page := max(app.all.fit - 1, 1)
	#partial switch cmd {
	case .Cursor_Up:
		all_move(app, doc, -1)
	case .Cursor_Down:
		all_move(app, doc, 1)
	case .Page_Up, .Find_Filter_Page_Up:
		if keys {all_move(app, doc, -page)} else {all_scroll(app, doc, -page)}
	case .Page_Down, .Find_Filter_Page_Down:
		if keys {all_move(app, doc, page)} else {all_scroll(app, doc, page)}
	case .Cursor_Home, .Doc_Start:
		all_select(app, doc, 0)
	case .Cursor_End, .Doc_End:
		all_select(app, doc, max(int) / 2, -1)
	case .List_Prev_Tab:
		all_move_head(app, doc, -1)
	case .List_Next_Tab:
		all_move_head(app, doc, 1)
	case .Cursor_Left, .Cursor_Right:
		p := app.all.at
		switch {
		case p.gen == 0:
			all_move(app, doc, 0)
		case p.head:
			all_fold(app, doc, p.gen, cmd == .Cursor_Left)
		case cmd == .Cursor_Left:
			all_set(app, doc, {gen = p.gen, head = true, m = -1})
		}
	case .Filter_Jump:
		if app.all.at.gen == 0 {all_move(app, doc, 0)} else {all_go(app, doc)}
	case .Filter_Focus_List:
		if filter_focus_list(doc) && app.all.at.gen == 0 {all_move(app, doc, 0)}
	case .Find_Close:
		// Esc from a field goes to the list first, as in the filter of one tab.
		if ev.key != .Escape || keys || doc.find.hide.row && doc.find.field == 1 || app.focus.region == .Find || !filter_focus_list(doc) {return false}
		if app.all.at.gen == 0 {all_move(app, doc, 0)}
	case .Find_Step_Next, .Find_Step_Prev:
		all_step(app, doc, (cmd == .Find_Step_Next) != ev.shift)
	case .Find_Confirm:
		switch {
		case doc.find.field == 1 && doc.find.hide.row:
			return false
		case doc.find.field == 1:
			all_replace_note(app, doc)
		case:
			all_step(app, doc, !ev.shift)
		}
	case .Find_Replace_One:
		if !all_replacing(doc) {return false}
		all_replace_note(app, doc)
	case .Find_Replace_All:
		if !all_replacing(doc) {return false}
		all_replace_run(app, doc)
	case .List_Leave_Out:
		if !all_replacing(doc) {
			app_note(app, ALL_READ_ONLY_NOTE)
		} else if segs, _ := all_segs(app, doc); app.all.at.gen != 0 {
			if i, ok := all_place_row(app, doc, segs, app.all.at); ok {all_out_toggle(app, doc, segs, i)}
		}
	case .Copy:
		all_copy(app, doc, w)
	case .Select_All:
		app_note(app, ALL_COPY_NOTE)
	case .Open_Link, .Context_Menu, .Block_Extend_Left, .Block_Extend_Right, .Block_Extend_Up, .Block_Extend_Down, .Block_Extend_Page_Up, .Block_Extend_Page_Down:
	case .All_Tabs_List:
		return false
	case:
		switch filter_cmd_class(cmd) {
		case .Writer:
			app_note(app, ALL_READ_ONLY_NOTE)
		case .List: // about the caret and the selection of a text that is not on the screen
		case .Pass, .Bar, .Jump:
			return false
		}
	}
	return true
}

// --- once per frame -----------------------------------------------------------------------------------

// The view moves by rows, and the row with the keyboard stays where it is.
all_scroll :: proc(app: ^App, doc: ^Document, by: int) {
	segs, total := all_segs(app, doc)
	all_top_set(app, doc, segs, total, app.all.top_i + by)
}

all_top_set :: proc(app: ^App, doc: ^Document, segs: []All_Seg, total, i: int) {
	a := &app.all
	a.reveal = false
	a.top_i = clamp(i, 0, max(0, total - max(a.fit, 1)))
	a.top = all_place(doc, segs, a.top_i) if a.top_i > 0 else {}
}

// After the search has given what it has (find_all_tick), and before the draw: where the list
// stands now. `fit`: the rows that there is room for.
all_list_frame :: proc(app: ^App, doc: ^Document, window: ^plat.Window) {
	a := &app.all
	if a.held { // what all_list_press took from the frame's other readers
		a.held = false
		window.mouse_down = true
	}
	all_list_settle(app)
	if doc == nil || !doc.find.all.on {return}
	h := &doc.find.all
	reveal := a.reveal
	all_sum(app, doc)
	segs, total := all_segs(app, doc)
	h.rows = total
	a.fit = all_fit(doc, f32(window.height))
	if total == 0 {
		a.top_i = 0
		if h.final {h.keys = false} // a list with no line has no place for the keyboard
	} else {
		if a.top.gen != 0 {
			i, ok := all_place_row(app, doc, segs, a.top)
			d, _ := all_doc(app, a.top.gen)
			if d == nil {i = a.top_i}
			// While its tab is searched again the line can be missing for a moment.
			if ok || d == nil || all_final(doc, d, a.key) {all_top_set(app, doc, segs, total, i)} else {a.top_i = clamp(i, 0, max(0, total - a.fit))}
		} else {
			a.top_i = 0
		}
		reveal = reveal && a.at.gen != 0
		if a.at.gen != 0 {
			i, ok := all_place_row(app, doc, segs, a.at)
			d, _ := all_doc(app, a.at.gen)
			gone := !ok && (d == nil || all_final(doc, d, a.key))
			if d == nil {i = clamp(a.at_i, 0, total - 1)}
			// The line went (a replace, a tab that was closed): the one in its place has the
			// keyboard. Or the text above it is another one, and the line starts somewhere else.
			if gone || ok && !a.at.head && a.at.epoch != d.offset_epoch {a.at = all_place(doc, segs, i)}
			a.at_i = i
			if reveal && (ok || gone) {
				reveal = false
				// The first row on the screen is the heading of its tab, over the row that is
				// there (all_layout): a line is brought below it.
				top := a.top_i
				if i <= top && i > 0 {top = i - (0 if a.at.head else 1)}
				if i == 0 {top = 0}
				if i >= a.top_i + a.fit {top = i - a.fit + 1}
				all_top_set(app, doc, segs, total, top)
			}
		} else if h.keys {
			all_select(app, doc, a.top_i)
		}
	}
	a.reveal = reveal // not listed yet: when it is
	h.line = a.at.no if a.at.gen != 0 else 0
	for d in app.docs {if d != nil && d.kind == .Text {_ = all_tab(app, d)}} // so that no look-up goes through all of them
	all_seen_frame(app, doc)
}
