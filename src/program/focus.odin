// Layer: program -- keyboard focus regions and the one focus ring.
//
// F6 walks the window's regions in this order, Shift+F6 backwards, and a region
// that is not shown is skipped:
//
//     title row (menus, tabs, +, search) -> editor or list -> Find -> messages -> footer
//
// The messages are the notice card and the tab's own rows above the footer.
// Find is one region in both its shapes, the card and the filter bar (find_card).
//
// THE STATE IS SMALL ON PURPOSE. Three of the four regions already had an owner
// of the keyboard before this file, and a second copy of "who has the keys" is
// how two of them would come to disagree:
//
//   - the editor: nothing else has the keys (and, in the filter view, the list:
//     doc.fsel.focus);
//   - Find: doc.find.active, the search or the replace field;
//   - the footer: app.footer.focus (footer.odin).
//
// So App.focus (a Focus_Id: region + index) holds only what had no owner: the
// title row, and a button of Find. focus_current reads all of them into one answer, and
// focus_region_set writes each to its own owner.
//
// THE RING has one producer, focus_ring: the focused control's rect, taken from
// that control's own layout producer (title_bar, find_card, doc_footer_layout,
// and for the two modal surfaces sheet_focus_stop over ui.settings_sheet_layout
// and question_focus_stop over ui.question_layout). focus_ring_pass draws it,
// once, and no surface draws its own. The Settings sheet and the question trap
// the keyboard and keep their own state (Sheet_State.focus, Question_State.focus)
// by the rule above; they are regions (.Sheet, .Question) of the one Focus_Id
// (focus_id) and their ring is this file's. Until the Hearth owed-items batch
// each of them drew its own, at fifteen call sites.
package main

import "core:time"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

Focus_Region :: enum u8 {
	None, // nothing in the chrome: the keys are where they always were
	Title,
	Editor,
	Find, // the card or the filter bar
	Notice, // the notice card and the tab's message rows (notice_focus_stops)
	Footer,
	// The two MODAL surfaces. They trap the keyboard, so F6 does not reach them
	// and they are not in FOCUS_ORDER; they are regions so that "where is the
	// keyboard" has one answer (focus_id) and the ring one producer (focus_ring).
	Sheet, // the Settings sheet: index = int(Sheet_Ctl), its focused control
	Question, // the question dialog: index = its focused button
}

// F6's order.
FOCUS_ORDER := [5]Focus_Region{.Title, .Editor, .Find, .Notice, .Footer}

Focus_Id :: struct {
	region: Focus_Region, // .Title, .Notice, or .Find on a BUTTON or chip; else .None (see the file comment)
	index:  int, // the stop in that region, left to right. Not in .Notice:
	// A MESSAGE COMES AND GOES BY ITSELF, so there the focus is on a certain button of a
	// certain message and never on "the second button". With the message it goes too.
	button: Focus_Button,
	seen:   bool, // .Notice: the ring has been drawn there, so a key can mean it
}

Focus_Button :: struct {
	kind: Focus_Stop_Kind, // .Notice_Action, .Notice_Close, .Tab_Note or .Wait_Close
	card: u64, // App.notice_serial
	doc:  u64, // a row: the gen of its tab
	row:  Tab_Note_Kind,
	act:  int, // which of its buttons
}

Focus_Stop_Kind :: enum u8 {
	Menu, // File / Edit / View: index = the menu
	Menu_Button, // ☰
	Tab, // index = the slot in app.docs
	Overflow,
	Plus,
	Search,
	Find, // a control of Find: index = its place in ui.find_card_stops
	Notice_Action, // a button of the notice card: index = the action
	Notice_Close,
	Tab_Note, // a button of a message row: index = its place there
	Wait_Close, // the button above the text of a file that another program waits for
	Sheet, // a control of the Settings sheet: index = int(Sheet_Ctl)
	Question, // a button of the question dialog: index = the button
}

// One control that can hold the focus: its rect AS ITS LAYOUT PRODUCED IT, and
// the radius it is drawn with.
Focus_Stop :: struct {
	kind:   Focus_Stop_Kind,
	index:  int,
	rect:   ui.Rect,
	radius: f32,
	button: Focus_Button, // of a message only
}

// The title row's stops, left to right, from the row's one layout.
@(optimization_mode = "favor_size")
title_focus_stops :: proc(B: Title_Bar) -> []Focus_Stop {
	out := make([dynamic]Focus_Stop, 0, 8 + len(B.views), context.temp_allocator)
	R_TITLE, R_TAB := sx(MENU_TITLE_RADIUS_96), sx(TAB_RADIUS_96)
	if B.titles_on {
		for i in 0 ..< B.n_titles {append(&out, Focus_Stop{.Menu, i, B.titles[i], R_TITLE, {}})}
	}
	if B.menu_btn_on {append(&out, Focus_Stop{.Menu_Button, 0, B.menu_btn, R_TITLE, {}})}
	for v in B.views {append(&out, Focus_Stop{.Tab, v.slot, v.card, R_TAB, {}})}
	if B.over_on {append(&out, Focus_Stop{.Overflow, 0, B.over, R_TITLE, {}})}
	if B.plus_on {append(&out, Focus_Stop{.Plus, 0, B.plus, R_TITLE, {}})}
	if B.search_on {append(&out, Focus_Stop{.Search, 0, B.search, R_TITLE, {}})}
	// In own-row mode the menu titles sit on the row BELOW the tabs; they stay
	// first (the reading order of the spec's list: menus, tabs, +, search).
	return out[:]
}

// The find card's stops, from ui.find_card_stops (the card's own rects). The
// two fields are stops too: the focus never RESTS on one here (a field has the
// keys through doc.find, see the file comment), but Tab walks through them.
find_focus_stops :: proc(V: Find_Card_View) -> []Focus_Stop {
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	n := ui.find_card_stops(V.L, &buf)
	out := make([]Focus_Stop, n, context.temp_allocator)
	for k in 0 ..< n {
		rad := sx(6)
		if buf[k].hit.kind == .Chip || buf[k].hit.kind == .Chip_X || buf[k].hit.kind == .Link || buf[k].hit.kind == .Hide || buf[k].hit.kind == .Hide_More {rad = sx(4)}
		out[k] = {.Find, k, buf[k].rect, rad, {}}
	}
	return out
}

// What the find card's stop `k` is, in find_card_hit's vocabulary.
@(optimization_mode = "favor_size")
find_focus_hit :: proc(V: Find_Card_View, k: int) -> ui.Find_Hit {
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	n := ui.find_card_stops(V.L, &buf)
	if k < 0 || k >= n {return {}}
	return buf[k].hit
}

// The stops of the region App.focus names (nil for every other region).
@(optimization_mode = "favor_size")
focus_stops :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W: f32) -> []Focus_Stop {
	#partial switch app.focus.region {
	case .Title:
		return title_focus_stops(title_bar(app, win, t, W))
	case .Find:
		if doc == nil || doc.kind != .Text {return nil}
		return find_focus_stops(find_card(doc, t, W, find_env(app, doc)))
	case .Notice:
		if win == nil {return nil}
		return notice_focus_stops(app, doc, t, W, f32(win.height))
	}
	return nil
}

// Is the region on screen, and able to take the keyboard?
@(optimization_mode = "favor_size")
focus_region_shown :: proc(app: ^App, doc: ^Document, r: Focus_Region) -> bool {
	if doc == nil {return r == .Title}
	find := doc.kind == .Text && doc.find.active
	switch r {
	case .None:
		return false
	case .Title:
		return true
	case .Editor:
		// The filter's list stands in for the text, unless it has no line.
		return !find || !doc_filtering(doc) || filter_list_takes_keys(doc)
	case .Find:
		return find
	case .Notice:
		return (app.notice != "" && notice_shows(app)) || doc.waited > 0 || doc.note_h > 0 || tab_note_any(app, doc)
	case .Footer:
		return doc.kind == .Text
	case .Sheet:
		return sheet_is_open(app)
	case .Question:
		return question_active(app)
	}
	return false
}

// THE KEYBOARD'S PLACE, AS ONE Focus_Id, for every surface that shows a ring:
// the question (over everything), the Settings sheet, the footer, the title
// row, a button of Find. Each surface still OWNS its state
// (Question_State.focus, Sheet_State.focus, app.footer, App.focus: see the file
// comment); this reads them into the one vocabulary focus_ring works in.
// region .None: the keys are in a text (the editor, or a field of the card).
focus_id :: proc(app: ^App, doc: ^Document) -> Focus_Id {
	if question_active(app) {return {region = .Question, index = app.question.focus}}
	if sheet_is_open(app) {return {region = .Sheet, index = int(app.sheet.focus)}}
	if app.footer.focus {return {region = .Footer, index = int(app.footer.focus_k)}}
	if focus_chrome(app, doc) {return app.focus}
	return {}
}

// The footer, a message or the title row has the keyboard (F6). The text, the list and Find then show
// no caret and no ring of theirs: typed letters do not go there.
focus_in_chrome :: proc(app: ^App) -> bool {
	return app != nil && (app.footer.focus || app.focus.region == .Title || app.focus.region == .Notice)
}

// A FIELD of Find has the keyboard, not one of its buttons and not the chrome.
focus_in_field :: proc(app: ^App, doc: ^Document) -> bool {
	return find_field_has_keys(doc) && (app == nil || (!app.footer.focus && app.focus.region == .None))
}

// A command gives the keyboard to the text, the list or a field: the chrome lets go.
focus_chrome_leave :: proc(app: ^App) {if app != nil {app.focus, app.footer.focus = {}, false}}

// Where the keyboard is now.
focus_current :: proc(app: ^App, doc: ^Document) -> Focus_Region {
	if question_active(app) {return .Question}
	if sheet_is_open(app) {return .Sheet}
	if app.footer.focus {return .Footer}
	if app.focus.region != .None && focus_region_shown(app, doc, app.focus.region) {return app.focus.region}
	if doc != nil && doc.kind == .Text && find_field_has_keys(doc) {return .Find}
	return .Editor
}

// The chrome has the keys (the title row, or a button of Find): the key route's
// .Region. A region that has gone (Find, when it closes) drops the focus here.
@(optimization_mode = "favor_size")
focus_chrome :: #force_no_inline proc(app: ^App, doc: ^Document) -> bool {
	if app.focus.region == .None {return false}
	if !focus_region_shown(app, doc, app.focus.region) {
		app.focus = {}
		return false
	}
	return true
}

// Give the keyboard to a region. `t`/`win` are for the title row's layout (the
// focus starts on the active tab).
@(optimization_mode = "favor_size")
focus_region_set :: proc(app: ^App, doc: ^Document, r: Focus_Region, t: ^plat.Text = nil, win: ^plat.Window = nil) {
	app.focus = {}
	app.footer.focus = false
	switch r {
	case .None:
	case .Title:
		app.focus.region = .Title
		if win != nil {
			for s, i in title_focus_stops(title_bar(app, win, t, f32(win.width))) {
				if s.kind == .Tab && s.index == app.active {app.focus.index = i}
			}
		}
	case .Editor:
		if doc != nil && doc.kind == .Text && doc.find.active && !filter_focus_list(doc) {find_give_text_keys(doc)}
	case .Find:
		if doc != nil {find_give_field_keys(doc, doc.find.field)}
	case .Notice:
		// What waits for room comes on the screen. The first button is taken when there is
		// a layout to take it from (focus_message_settle).
		app.note_more = true
		app.focus.region = .Notice
	case .Footer:
		footer_focus_enter(app)
	case .Sheet, .Question: // modal: they take the keyboard when they open, not from here
	}
	if win != nil {win.kbd_nav = true} // a key moved the focus: the ring shows
}

// F6 (dir = 1) and Shift+F6 (dir = -1): the next region that is shown.
@(optimization_mode = "favor_size")
focus_cycle :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, dir: int) {
	cur := focus_current(app, doc)
	at := 0
	for r, i in FOCUS_ORDER {if r == cur {at = i}}
	n := len(FOCUS_ORDER)
	for step in 1 ..= n {
		r := FOCUS_ORDER[(at + dir * step) %% n]
		if focus_region_shown(app, doc, r) {
			focus_region_set(app, doc, r, t, win)
			return
		}
	}
}

// Tab / Shift+Tab and the arrows inside the title row, which stops at its ends (F6 is
// the way out, spec), and on the buttons of Find, which goes round.
@(optimization_mode = "favor_size")
focus_step :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, dir: int) {
	stops := focus_stops(app, doc, t, win, f32(win.width))
	if len(stops) == 0 {return}
	if app.focus.region == .Find {
		find_focus_walk(app, doc, t, win, clamp(app.focus.index, 0, len(stops) - 1), dir)
		return
	}
	if app.focus.region == .Notice {
		if k, ok := focus_button_at(stops, app.focus.button); ok {app.focus = {region = .Notice, button = stops[clamp(k + dir, 0, len(stops) - 1)].button}}
		return
	}
	app.focus.index = clamp(clamp(app.focus.index, 0, len(stops) - 1) + dir, 0, len(stops) - 1)
}

@(private = "file")
@(optimization_mode = "favor_size")
focus_button_at :: proc(stops: []Focus_Stop, b: Focus_Button) -> (k: int, ok: bool) {
	for s, i in stops {if s.button == b {return i, true}}
	return
}

// How long after a message went away a key can still have been meant for it.
FOCUS_LOST_GUARD :: 600 * time.Millisecond

// The keyboard in the messages: on the first button after F6, and back in the text when the
// message it was on is gone. Before each event and in frame_doc_resync.
@(optimization_mode = "favor_size")
focus_message_settle :: proc(app: ^App, doc: ^Document, t: ^plat.Text, W, H: f32) {
	if app.focus.region != .Notice {return}
	stops := notice_focus_stops(app, doc, t, W, H)
	if app.focus.button.kind == .Menu && len(stops) > 0 { // the zero value: not chosen yet
		app.focus.button = stops[0].button
		return
	}
	if _, ok := focus_button_at(stops, app.focus.button); ok {return}
	app.focus = {}
	app.focus_lost, app.focus_lost_at = true, app_now()
}

// A key that was on its way to a button when its message went: it does nothing. The text
// would take an Enter or a Tab for its own.
focus_lost_key :: proc(app: ^App, ev: plat.Input_Event) -> bool {
	if !app.focus_lost {return false}
	// (Who types a letter is in the text by now, and the Tab after it belongs to that.)
	if ev.kind == .Char || app_since(app.focus_lost_at) >= FOCUS_LOST_GUARD {
		app.focus_lost = false
		return false
	}
	if ev.kind != .Key || ev.ctrl || ev.alt {return false}
	#partial switch ev.key {
	case .Enter, .Tab, .Escape, .Left, .Right:
		return true
	}
	return false
}

// TAB INSIDE FIND goes round: the stops of ui.find_card_stops in their order and, in
// the filter, THE LIST after the fields. The list is no control of the bar and has no
// rect, so it is a place in the round and not a stop: FIND_LIST. A field or the list is
// passed to its owner (App.focus is cleared, doc.find.field or doc.fsel.focus has the
// keys); a button is App.focus's own.
FIND_LIST :: -1

@(private = "file")
find_focus_round :: proc(doc: ^Document, V: Find_Card_View, out: ^[ui.FIND_STOP_MAX + 1]int) -> (n: int) {
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	ns := ui.find_card_stops(V.L, &buf)
	list := filter_list_takes_keys(doc)
	for k in 0 ..< ns {
		if list && buf[k].hit.kind != .Field && buf[k].hit.kind != .Replace_Field {
			out[n] = FIND_LIST
			n += 1
			list = false
		}
		out[n] = k
		n += 1
	}
	return
}

// One step (dir 1 or -1) from `from`: a stop's index, or FIND_LIST.
@(optimization_mode = "favor_size")
find_focus_walk :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, from, dir: int) {
	if doc == nil || doc.kind != .Text || !doc.find.active {return}
	V := find_card(doc, t, f32(win.width), find_env(app, doc))
	round: [ui.FIND_STOP_MAX + 1]int
	n := find_focus_round(doc, V, &round)
	if n == 0 {return}
	at := 0
	for r, i in round[:n] {if r == from {at = i}}
	app.footer.focus = false
	app.focus = {}
	k := round[(at + dir) %% n]
	if k == FIND_LIST {
		_ = filter_focus_list(doc)
		return
	}
	#partial switch find_focus_hit(V, k).kind {
	case .Field:
		find_give_field_keys(doc, 0)
	case .Replace_Field:
		find_give_field_keys(doc, 1)
	case:
		app.focus = {region = .Find, index = k}
		find_give_field_keys(doc, doc.find.field) // off the list; the button has the keys
		win.kbd_nav = true
	}
}

// Tab (dir 1) or Shift+Tab (dir -1) with the keyboard in a field of Find or in the
// list: the next place after it.
@(optimization_mode = "favor_size")
find_focus_tab :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, dir: int) {
	if find_list_has_keys(doc) {
		find_focus_walk(app, doc, t, win, FIND_LIST, dir)
		return
	}
	// The fields are the first stops: the search field 0, the replace field 1.
	find_focus_walk(app, doc, t, win, 1 if doc.find.field == 1 && find_replace_row(doc) else 0, dir)
}

// The control of the title row, of Find or of a message that has the keyboard (focus_chrome).
@(optimization_mode = "favor_size")
focus_stop_now :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W: f32) -> (s: Focus_Stop, ok: bool) {
	stops := focus_stops(app, doc, t, win, W)
	if len(stops) == 0 {return}
	k := clamp(app.focus.index, 0, len(stops) - 1)
	if app.focus.region == .Notice {k, ok = focus_button_at(stops, app.focus.button);if !ok {return}}
	return stops[k], true
}

// Enter or Space on the focused control: what a click on it does. Returns a
// command for the caller to dispatch (.None when it acted itself).
@(optimization_mode = "favor_size")
focus_activate :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window) -> Command_Id {
	stops := focus_stops(app, doc, t, win, f32(win.width))
	if len(stops) == 0 {return .None}
	s := stops[clamp(app.focus.index, 0, len(stops) - 1)]
	if app.focus.region == .Notice {
		// Only the button the ring is on, and only once the person could see that.
		k, ok := focus_button_at(stops, app.focus.button)
		if !ok || !app.focus.seen {return .None}
		s = stops[k]
	}
	switch s.kind {
	case .Menu:
		// The menu traps the keys while it is open; App.focus is left alone, so
		// when it closes the focus is back on this title.
		menu_open_at(app, s.index)
	case .Menu_Button:
		menu_open_root(app, true)
	case .Tab:
		app_activate(app, s.index)
	case .Overflow, .Search:
		palette_open(app)
	case .Plus:
		app.focus = {} // the new tab's text has the keys
		return .Tab_New
	case .Find:
		// What a click on the control does (frame_find_press): the same hit, the
		// same command. The focus stays on the button, so Enter on Next steps again --
		// but for the two that end the shape the button is in.
		V := find_card(doc, t, f32(win.width), find_env(app, doc))
		h := find_focus_hit(V, s.index)
		if find_card_opens_menu(h) {
			find_options_open(app, V, true)
			return .None
		}
		if h.kind == .Link || h.kind == .Close {app.focus = {}}
		app.menu.ctx_payload = h.index // which label of a hidden text
		return find_hit_cmd(V, h)
	case .Notice_Action:
		app.focus = {}
		return notice_run(app, s.index)
	case .Notice_Close:
		app.focus = {}
		notice_next(app)
	case .Tab_Note:
		app.focus = {}
		V := tab_note_view(app, doc, t, f32(win.width), f32(win.height))
		for &N in V.notes[:V.n] {if N.kind == s.button.row {return tab_note_run(app, doc, N.acts[s.button.act])}}
	case .Wait_Close:
		app.focus = {}
		return .Wait_Save_Close
	case .Sheet, .Question: // their own keys activate them (sheet_key, question_key)
	}
	return .None
}

// THE RING'S RECT: the focused control's own layout rect and radius, and the
// vertical bounds of the surface it sits in. ok = false when no control of the
// main window shows a ring. `kbd` is Window.kbd_nav: the ring is for keyboard
// focus only, and a pointer press clears it.
//
// `layer` says which surface the ring belongs to, for the draw's order: .None is
// the main window (under a sheet's or a question's Scrim), .Sheet is over the
// sheet, .Question over the question. A modal surface's ring is the only ring:
// the main window's is not drawn under it.
focus_ring :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W, H: f32, kbd: bool) -> (r: ui.Rect, radius, lo, hi: f32, ok: bool, layer: Focus_Region) {
	hi = H
	// The question's focused button always shows the ring: Enter answers it.
	if question_active(app) {
		layer = .Question
		L, _ := question_layout_for(app, t, W, H)
		if s, shown := question_focus_stop(app, &L); shown {return s.rect, s.radius, 0, H, true, layer}
		return
	}
	// The sheet's: on keyboard focus only (Sheet_State.kbd, its own flag: a key
	// sets it, a press clears it).
	if sheet_is_open(app) {
		layer = .Sheet
		if !app.sheet.kbd {return}
		L, m := sheet_layout_for(app, t, W, H)
		if s, shown := sheet_focus_stop(app, &L, m); shown {return s.rect, s.radius, 0, H, true, layer}
		return
	}
	if app.footer.focus {
		if !kbd || doc == nil {return}
		F := doc_footer_layout(app, doc, t, W, H)
		c, seg := footer_focused(app, &F)
		if c == nil {return}
		r = c.o.segs[seg] if c.nseg > 0 && seg >= 0 else c.o.box
		return r, sx(6), F.bar.y, H, true, .None
	}
	if focus_chrome(app, doc) {
		s, on := focus_stop_now(app, doc, t, win, W)
		if !on {return}
		if app.focus.region == .Notice {return s.rect, s.radius, 0, H, true, .None}
		if app.focus.region == .Find {
			c := find_card(doc, t, W, find_env(app, doc)).card
			return s.rect, s.radius, c.y, c.y + c.h, true, .None
		}
		B := title_bar(app, win, t, W)
		return s.rect, s.radius, 0, B.height, true, .None
	}
	// Ctrl+Tab reached a tab by keyboard: the ring is on the active card until
	// the next press or typed character (the keys stay with the text).
	if app.kbd_tab_focus {
		B := title_bar(app, win, t, W)
		for v in B.views {
			if v.slot == app.active {return v.card, sx(TAB_RADIUS_96), 0, B.row.h, true, .None}
		}
	}
	return
}

// THE ONE DRAW of the focus ring. render_frame calls it once per layer, in
// paint order (the main window's chrome, then over the sheet, then over the
// question), and it draws only the ring that belongs to `layer`: there is one
// ring per frame (focus_ring), drawn once, over the surface it is on. No
// surface draws its own.
@(optimization_mode = "favor_size")
focus_ring_pass :: proc(dl: ^rd.Draw_List, app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W, H: f32, kbd: bool, layer: Focus_Region = .None) {
	if r, radius, lo, hi, ok, on := focus_ring(app, doc, t, win, W, H, kbd); ok && on == layer {
		focus_ring_draw(dl, r.x, r.y, r.w, r.h, radius, lo, hi)
		app.focus.seen = true
	}
}

// The ring focus_ring_draw paints for a control rect: 2 px wide, 2 px outside the
// control, clamped to [lo, hi]. The draw and focustest both ask it.
focus_ring_rect :: proc(x, y, w, h, radius, lo, hi: f32) -> (r: ui.Rect, stroke, rad: f32, ok: bool) {
	t := max(1, sx(2)) // 2px, and never scaled away
	o := max(1, sx(2)) // the 2px offset
	r = {x - o - t, y - o - t, w + 2 * (o + t), h + 2 * (o + t)}
	if r.y < lo {
		r.h -= lo - r.y
		r.y = lo
	}
	if r.y + r.h > hi {r.h = hi - r.y}
	if r.h <= 2 * t {return} // nothing left to ring
	// The control's radius + 2 is the ring's INNER edge; the stroke is measured
	// in from the outer one.
	return r, t, radius + o + t if radius > 0 else 0, true
}
