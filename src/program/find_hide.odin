// Layer: program -- HIDDEN LINES: the texts whose lines the filter does not show ("Without
// health check").
//
// Any number of them. Each is a label in the filter bar, "Without ...", with an x that shows
// its lines again; what has no room is behind one label more, "+7 more", which opens the
// list of all. So a line is never hidden without a word about it on the screen.
//
// THEY BELONG TO THE FILTER. The search leaves out the lines that hold one of them
// (Scan_Spec.hidden), so the list, the counts, the numbers, F3, Copy and Replace all know
// only the lines that show, and none of them has a rule of its own. When the filter ends,
// every line is there again, and Ctrl+L brings the list back with its labels.
//
// WITH AN EMPTY SEARCH FIELD the list is every line that is not hidden (Scan_Spec.lines).
//
// A hidden text is plain text: whole word and regex are about the search field. Capitals
// follow Match case, as the search does. One text is one label, however it was typed.
//
// They are made and changed by hide_put, hide_remove and hide_clear only: a step for Ctrl+Z,
// a new search, and the list stays where it is.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

Find_Hide :: struct {
	texts:   [dynamic]string, // heap, in the order they were added
	off:     bool, // no line is hidden for now: a replace in all tabs that was asked in another one
	set:     ^base.Text_Set, // all of them as one machine; nil: none
	stale:   bool, // `texts` changed since `set` was made
	// Sets that a store or a search can still have. They go at the next search
	// (hide_set_settle), when both are gone.
	retired: [dynamic]^base.Text_Set,
	// The row where one is typed: in the place of the replace row, whose field it takes.
	row:     bool,
	at:      int, // the one that is corrected, -1: a new one
	buf:     [dynamic]u8,
}

hide_free :: proc(h: ^Find_Hide) {
	for t in h.texts {delete(t)}
	delete(h.texts)
	base.text_set_free(h.set)
	for s in h.retired {base.text_set_free(s)}
	delete(h.retired)
	delete(h.buf)
	h^ = {}
}

// Lines are hidden now.
hide_on :: proc(doc: ^Document) -> bool {return doc != nil && doc.filter && !doc.find.hide.off && len(doc.find.hide.texts) > 0}

// There is something to look for: a text in the field, or lines to leave out.
find_asks :: proc(doc: ^Document) -> bool {return len(doc.find.query) > 0 || hide_on(doc)}

// The set for a search that starts now, nil when nothing is hidden. Not ok: no memory for it.
hide_set_ready :: proc(doc: ^Document) -> (set: ^base.Text_Set, ok: bool) {
	h := &doc.find.hide
	if !hide_on(doc) {return nil, true}
	fold := !doc.find.case_sens
	if h.set != nil && !h.stale && h.set.fold == fold {return h.set, true}
	made := base.text_set_make(h.texts[:], fold) or_return
	if h.set != nil {
		if n, _ := append(&h.retired, h.set); n != 1 {
			base.text_set_free(made)
			return nil, false
		}
	}
	h.set, h.stale = made, false
	return made, true
}

// The old search and its results are gone (search_reset). `hold`: its results still show.
hide_set_settle :: proc(doc: ^Document, hold: bool) {
	if hold {return}
	for s in doc.find.hide.retired {base.text_set_free(s)}
	clear(&doc.find.hide.retired)
}

// What the list is a list of: the search and the hidden texts (Filter_Return, Replace_Owed).
filter_key :: proc(doc: ^Document) -> u64 {
	h := find_query_key(doc)
	for t in doc.find.hide.texts {
		for i in 0 ..< len(t) {h = (h ~ u64(t[i])) * 1099511628211}
		h = (h ~ 0x1FF) * 1099511628211
	}
	return h
}

// --- changing them -------------------------------------------------------------------------

@(private = "file")
hide_same :: proc(a, b: string, case_sens: bool) -> bool {return a == b || !case_sens && base.fold_equal(a, b)}

Hide_Put :: enum u8 {
	Done,
	Had, // it is hidden already
	Empty,
	Bad, // it holds a byte that is no character
}

// A new hidden text, or (`at` >= 0) the text that text `at` becomes. `line`, `y`: hide_changed.
hide_put :: proc(doc: ^Document, text: string, at := -1, line := -1, y: f32 = 0) -> Hide_Put {
	h := &doc.find.hide
	if text == "" {return .Empty}
	// A stray byte can be a part of a good character in the text (scan_literal's `edges`).
	for i := 0; i < len(text); {
		c := base.char_at(transmute([]u8)text[i:])
		if c.bad || text[i] == '\n' {return .Bad}
		i += c.size
	}
	for t, i in h.texts {if i != at && hide_same(t, text, doc.find.case_sens) {return .Had}}
	hide_step(doc)
	if at >= 0 && at < len(h.texts) {
		delete(h.texts[at])
		h.texts[at] = strings.clone(text)
	} else {
		append(&h.texts, strings.clone(text))
	}
	hide_changed(doc, line, y)
	return .Done
}

hide_remove :: proc(doc: ^Document, i: int) {
	h := &doc.find.hide
	if i < 0 || i >= len(h.texts) {return}
	hide_step(doc)
	delete(h.texts[i])
	ordered_remove(&h.texts, i)
	// The one that is being corrected can have moved, or be the one that went.
	if h.at == i {hide_row_close(doc)} else if h.at > i {h.at -= 1}
	hide_changed(doc)
}

hide_clear :: proc(doc: ^Document) {
	h := &doc.find.hide
	if len(h.texts) == 0 {return}
	hide_step(doc)
	for t in h.texts {delete(t)}
	clear(&h.texts)
	if h.row && h.at >= 0 {hide_row_close(doc)}
	hide_changed(doc)
}

// All of them as one text, a line each, for a step of Find's Ctrl+Z (find_undo.odin): none
// of them can hold a line break.
hide_joined :: proc(doc: ^Document, allocator := context.allocator) -> string {return strings.join(doc.find.hide.texts[:], "\n", allocator)}

hide_from_joined :: proc(doc: ^Document, s: string) {
	h := &doc.find.hide
	for t in h.texts {delete(t)}
	clear(&h.texts)
	if h.at >= 0 {hide_row_close(doc)}
	rest := s
	for rest != "" {
		k := strings.index_byte(rest, '\n')
		append(&h.texts, strings.clone(rest if k < 0 else rest[:k]))
		rest = "" if k < 0 else rest[k + 1:]
	}
	hide_changed(doc)
}

// --- the row where one is typed --------------------------------------------------------------

// Show it, with the keyboard in it. `at` >= 0: to correct that one.
hide_row_open :: proc(doc: ^Document, at := -1) {
	h := &doc.find.hide
	h.row, h.at = true, at
	clear(&h.buf)
	if at >= 0 && at < len(h.texts) {append(&h.buf, h.texts[at])}
	doc.find.fstate[2] = {}
	field_select_all(&doc.find.fstate[2], h.buf[:])
	find_give_field_keys(doc, 1)
}

@(optimization_mode = "favor_size")
hide_row_close :: #force_no_inline proc(doc: ^Document) {
	h := &doc.find.hide
	if !h.row {return}
	h.row, h.at = false, -1
	clear(&h.buf)
	find_steps_forget(doc, FIELD_HIDE)
	if doc.find.field == 1 && !doc.find.replace_mode {doc.find.field = 0}
}

HIDE_PLACEHOLDER :: "Hide lines with…"
HIDE_BUTTON :: "Hide lines"
// For a screen reader: what the x at the end of a row in the list does, by its key.
HIDE_ROW_HELP :: "Delete shows these lines again"
HIDE_HAD_NOTE :: "Lines with that text are hidden already."
HIDE_VIEW_NOTE :: "This view shows every line. Go back to the text first."
HIDE_NONE_NOTE :: "No lines are hidden in this tab."
HIDE_BAD_NOTE :: "That text has a byte that is no character, so its lines cannot be hidden."

// Enter in the row, or its button. The row stays for the next text; after a correction it
// goes. A label that was made empty is one that is not wanted.
hide_row_commit :: proc(app: ^App, doc: ^Document) {
	h := &doc.find.hide
	if !h.row {return}
	at := h.at
	if len(h.buf) == 0 {
		if at >= 0 {hide_remove(doc, at)}
		hide_row_close(doc)
		return
	}
	switch hide_put(doc, string(h.buf[:]), at) {
	case .Had:
		app_note(app, HIDE_HAD_NOTE)
		return
	case .Bad:
		app_note(app, HIDE_BAD_NOTE)
		return
	case .Empty, .Done:
	}
	if at >= 0 {
		hide_row_close(doc)
	} else {
		clear(&h.buf)
		doc.find.fstate[2] = {}
		find_steps_forget(doc, FIELD_HIDE)
	}
}

// --- words ------------------------------------------------------------------------------------

hide_label :: proc(text: string) -> string {return fmt.tprintf("Without \"%s\"", hide_shown(text))}

// A text as a label shows it: a tab is a space there.
hide_shown :: proc(text: string) -> string {
	if base.find_byte(text, '\t') < 0 {return text}
	s, _ := strings.replace_all(text, "\t", " ", context.temp_allocator)
	return s
}

// Added to "Replaced 176 matches." when lines are hidden.
HIDE_REPLACED :: "Only in the lines that show: the hidden ones were not changed."
// Added to the question before a replace in all tabs: lines are hidden in this tab, or in
// another one.
HIDE_ASK :: "Hidden lines in this tab stay as they are. In the other tabs, every match is replaced."
HIDE_ASK_OTHER :: "Lines that are hidden in another tab are changed too."

// What "Hide lines with" of a context menu speaks of: the selection, if it is in one line, or
// the word that was pressed. Not ok: neither, and then the text is typed.
hide_ctx_text :: proc(app: ^App) -> (text: string, ok: bool) {
	if f, is_f := app.menu.target.v.(Filter_Row_Target); is_f {
		d, _, dok := menu_target_doc(app)
		if !dok || d.kind != .Text {return}
		lo, hi := min(f.anchor, f.caret), max(f.anchor, f.caret)
		if !f.on || f.all || lo == hi {
			lo, hi = word_range_at(d, f.off) or_return
		}
		if hi - lo > FIND_PASTE_CAP || hi > d.pt.length {return}
		buf := make([]u8, hi - lo, context.temp_allocator)
		if base.pt_read(&d.pt, lo, buf) != len(buf) {return}
		for c in buf {if c == '\n' || c == '\r' {return}}
		return string(buf), true
	}
	return menu_ctx_word(app)
}

// "Hide lines with ..." of a context menu. In the text, with no filter on, it shows every
// line but those: an empty search field, whatever was in it before (Ctrl+Z brings it back).
//
// The line that was pressed stays where it is, or the next one that shows comes there.
hide_run :: proc(app: ^App, doc: ^Document, text: string) {
	line, y := hide_pressed(app, doc)
	on := false
	if !doc.filter || !doc.find.active {
		if !doc.find.active {
			find_set_filter(doc, true, restore = false)
			find_open_seeded(doc, false, "", len(doc.find.query) > 0, no_jump = true)
		} else {
			if len(doc.find.query) > 0 {
				find_give_field_keys(doc, 0)
				find_edit_begin(doc, .Seed)
				clear(&doc.find.query)
				find_edit_end(doc)
			}
			find_set_filter(doc, true, restore = false)
		}
		doc.filter_return = {}
		on = true
	}
	focus_chrome_leave(app)
	put := hide_put(doc, text, -1, line, y)
	if put != .Done && on {hide_place(doc, line, 0, y)}
	switch put {
	case .Had:
		app_note(app, HIDE_HAD_NOTE)
	case .Bad:
		app_note(app, HIDE_BAD_NOTE)
	case .Empty, .Done:
	}
}

// The line that a context menu was opened on, and how high in the window its row is.
@(private = "file")
hide_pressed :: proc(app: ^App, doc: ^Document) -> (line: int, y: f32) {
	#partial switch v in app.menu.target.v {
	case Text_Target:
		line = base.pt_line_start(&doc.pt, clamp(v.off, 0, doc.pt.length))
	case Filter_Row_Target:
		line = v.line_start
	case:
		return -1, 0
	}
	y0 := hide_row_y(0)
	if y0 <= 0 {return}
	lh := line_height(active_render_ctx.px)
	at := app.menu.ctx_y - (lh if app.menu.ctx_kbd else 0) // from the keyboard the menu is under the caret's row
	return line, hide_row_y(max(0, int((at - y0) / lh)))
}

// --- the labels in the bar ------------------------------------------------------------------

HIDE_LABEL_MAX_96 :: f32(220) // a longer label is cut, and the tooltip has all of it

// The labels' widths, as the layout takes them: as many as could ever fit.
hide_label_widths :: proc(doc: ^Document, t: ^plat.Text, out: []f32) -> (n: int) {
	for text in doc.find.hide.texts {
		if n == len(out) {break}
		out[n] = min(chrome_text_w(t, hide_label(text), UI_SMALL_PX), sx(HIDE_LABEL_MAX_96))
		n += 1
	}
	return
}

// "+7 more"
hide_more_label :: proc(n: int) -> string {return fmt.tprintf("+%s more", count_text(n))}

// Do the labels need a row of their own? One label in a wide window stands beside the
// options; more, or a narrow window, get one row, and never a second: the rest is behind
// "+7 more". It asks for no text's width, so the height is known without one (find_bar_height).
hide_row_shown :: proc(doc: ^Document) -> bool {
	n := len(doc.find.hide.texts)
	return n > 0 && (n > 1 || FILTER_BAR_TWO_ROWS)
}

// The list behind "+7 more": all of them, each with its x, and one row that shows all again.
hide_list_items :: proc(app: ^App, doc: ^Document) -> []Menu_Item {
	clear(&app.hide_items)
	for _, i in doc.find.hide.texts {append(&app.hide_items, Menu_Item{cmd = .Hide_Edit, payload = i, cross = true})}
	append(&app.hide_items, Menu_Item{})
	append(&app.hide_items, Menu_Item{cmd = .Hide_Clear, text = HIDE_CLEAR_LABEL})
	return app.hide_items[:]
}

HIDE_CLEAR_LABEL :: "Show all of these again"

hide_list_open :: proc(app: ^App, doc: ^Document, more: ui.Rect, keyboard := false) {
	menu_open_target(app, hide_list_items(app, doc), more.x, more.y + more.h + sx(4), {}, keyboard)
}

// The list is the menu that is open: a text went, so its rows are others now.
hide_list_open_now :: proc(app: ^App) -> bool {
	return app.menu.ctx && len(app.menu.ctx_items) > 0 && raw_data(app.menu.ctx_items) == raw_data(app.hide_items)
}

hide_list_again :: proc(app: ^App, doc: ^Document) {
	if len(doc.find.hide.texts) == 0 {
		menu_close(app)
		return
	}
	app.menu.ctx_items = hide_list_items(app, doc)
	app.menu.item = min(app.menu.item, len(doc.find.hide.texts) - 1)
	app.menu.hover = -1
	app.menu.item_scrolled = -2
}

// The label that has the keyboard, -1: none. `more`: it is "+7 more", which counts as the one
// after the last.
hide_focused :: proc(app: ^App, doc: ^Document, w: ^plat.Window, t: ^plat.Text) -> (i: int, more: bool) {
	if app == nil || doc == nil || w == nil || app.focus.region != .Find || !doc.find.active {return -1, false}
	V := find_card(doc, t, f32(w.width), find_env(app, doc))
	#partial switch h := find_focus_hit(V, app.focus.index); h.kind {
	case .Hide:
		return h.index, false
	case .Hide_More:
		return V.n_hides, true
	}
	return -1, false
}

// After a change of the labels, when label `i` had the keyboard: the one that is in its place
// now has it, else the last one, else the search field.
hide_focus_settle :: proc(app: ^App, doc: ^Document, w: ^plat.Window, t: ^plat.Text, i: int) {
	if i < 0 {return}
	V := find_card(doc, t, f32(w.width), find_env(app, doc))
	at := -1
	for k in 0 ..< ui.FIND_STOP_MAX {
		if g := find_focus_hit(V, k); g.kind == .Hide && g.index <= i {at = k}
	}
	if at >= 0 {
		app.focus = {region = .Find, index = at}
		return
	}
	app.focus = {}
	find_give_field_keys(doc, 0)
}
