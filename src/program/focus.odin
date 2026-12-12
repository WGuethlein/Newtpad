// Layer: program -- keyboard focus regions and the one focus ring (UI spec §18.2,
// Hearth batch 9b).
//
// F6 walks the window's regions in this order, Shift+F6 backwards, and a region
// that is not shown is skipped:
//
//     title row (menus, tabs, +, search) -> editor -> find card -> band -> footer
//
// THE STATE IS SMALL ON PURPOSE. Three of the five regions already had an owner
// of the keyboard before this file, and a second copy of "who has the keys" is
// how two of them would come to disagree:
//
//   - the editor: nothing else has the keys (and, in the filter view, the list:
//     doc.fsel.focus);
//   - the find card: doc.find.active, the query or the replace field;
//   - the footer: app.footer.focus (footer.odin).
//
// So App.focus (a Focus_Id: region + index) holds only what had no owner: the
// title row and the band. focus_current reads all of them into one answer, and
// focus_region_set writes each to its own owner.
//
// THE RING has one producer, focus_ring: the focused control's rect, taken from
// that control's own layout producer (title_bar, filter_band, doc_footer_layout,
// and for the two modal surfaces sheet_focus_stop over ui.settings_sheet_layout
// and question_focus_stop over ui.question_layout). focus_ring_pass draws it,
// once, and no surface draws its own. The Settings sheet and the question trap
// the keyboard and keep their own state (Sheet_State.focus, Question_State.focus)
// by the rule above; they are regions (.Sheet, .Question) of the one Focus_Id
// (focus_id) and their ring is this file's. Until the Hearth owed-items batch
// each of them drew its own, at fifteen call sites.
package main

import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

Focus_Region :: enum u8 {
	None, // nothing in the chrome: the keys are where they always were
	Title,
	Editor,
	Find,
	Band,
	Footer,
	// The two MODAL surfaces. They trap the keyboard, so F6 does not reach them
	// and they are not in FOCUS_ORDER; they are regions so that "where is the
	// keyboard" has one answer (focus_id) and the ring one producer (focus_ring).
	Sheet, // the Settings sheet: index = int(Sheet_Ctl), its focused control
	Question, // the question dialog: index = its focused button
}

// F6's order.
FOCUS_ORDER := [5]Focus_Region{.Title, .Editor, .Find, .Band, .Footer}

Focus_Id :: struct {
	region: Focus_Region, // .Title, .Band, or .Find on a BUTTON or chip of the card; else .None (see the file comment)
	index:  int, // the stop in that region, left to right
}

Focus_Stop_Kind :: enum u8 {
	Menu, // File / Edit / View: index = the menu
	Menu_Button, // ☰
	Tab, // index = the slot in app.docs
	Overflow,
	Plus,
	Search,
	Band_Switch,
	Band_Link,
	Band_Close,
	Find, // a control of the find card: index = its place in ui.find_card_stops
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
}

// The title row's stops, left to right, from the row's one layout.
title_focus_stops :: proc(B: Title_Bar) -> []Focus_Stop {
	out := make([dynamic]Focus_Stop, 0, 8 + len(B.views), context.temp_allocator)
	R_TITLE, R_TAB := sx(MENU_TITLE_RADIUS_96), sx(TAB_RADIUS_96)
	if B.titles_on {
		for i in 0 ..< B.n_titles {append(&out, Focus_Stop{.Menu, i, B.titles[i], R_TITLE})}
	}
	if B.menu_btn_on {append(&out, Focus_Stop{.Menu_Button, 0, B.menu_btn, R_TITLE})}
	for v in B.views {append(&out, Focus_Stop{.Tab, v.slot, v.card, R_TAB})}
	if B.over_on {append(&out, Focus_Stop{.Overflow, 0, B.over, R_TITLE})}
	if B.plus_on {append(&out, Focus_Stop{.Plus, 0, B.plus, R_TITLE})}
	if B.search_on {append(&out, Focus_Stop{.Search, 0, B.search, R_TITLE})}
	// In own-row mode the menu titles sit on the row BELOW the tabs; they stay
	// first (the reading order of the spec's list: menus, tabs, +, search).
	return out[:]
}

// The band's stops, from filter_band.
band_focus_stops :: proc(B: Filter_Band_View) -> []Focus_Stop {
	out := make([dynamic]Focus_Stop, 0, 3, context.temp_allocator)
	if !B.shown {return out[:]}
	if B.sw.w > 0 {append(&out, Focus_Stop{.Band_Switch, 0, B.sw, sx(6)})}
	if B.link.w > 0 {append(&out, Focus_Stop{.Band_Link, 0, B.link, sx(4)})}
	if B.close.w > 0 {append(&out, Focus_Stop{.Band_Close, 0, B.close, sx(6)})}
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
		if buf[k].hit.kind == .Chip || buf[k].hit.kind == .Chip_X || buf[k].hit.kind == .Link {rad = sx(4)}
		out[k] = {.Find, k, buf[k].rect, rad}
	}
	return out
}

// What the find card's stop `k` is, in find_card_hit's vocabulary.
find_focus_hit :: proc(V: Find_Card_View, k: int) -> ui.Find_Hit {
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	n := ui.find_card_stops(V.L, &buf)
	if k < 0 || k >= n {return {}}
	return buf[k].hit
}

// The stops of the region App.focus names (nil for every other region).
focus_stops :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W: f32) -> []Focus_Stop {
	#partial switch app.focus.region {
	case .Title:
		return title_focus_stops(title_bar(app, win, t, W))
	case .Band:
		return band_focus_stops(filter_band(doc, t, W))
	case .Find:
		if doc == nil || doc.kind != .Text {return nil}
		return find_focus_stops(find_card(doc, t, W, find_env(app, doc)))
	}
	return nil
}

// Is the region on screen, and able to take the keyboard?
focus_region_shown :: proc(app: ^App, doc: ^Document, r: Focus_Region) -> bool {
	if doc == nil {return r == .Title}
	find := doc.kind == .Text && doc.find.active
	switch r {
	case .None:
		return false
	case .Title:
		return true
	case .Editor:
		// With the find card up the text takes no keys (the card's field has
		// them); the filter view's list does, and it stands in for the editor.
		return !find || filter_list_owns(doc)
	case .Find:
		return find
	case .Band:
		_, bh := filter_banner_band(doc)
		return doc.kind == .Text && bh > 0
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
// row, the band, a button of the find card. Each surface still OWNS its state
// (Question_State.focus, Sheet_State.focus, app.footer, App.focus: see the file
// comment); this reads them into the one vocabulary focus_ring works in.
// region .None: the keys are in a text (the editor, or a field of the card).
focus_id :: proc(app: ^App, doc: ^Document) -> Focus_Id {
	if question_active(app) {return {.Question, app.question.focus}}
	if sheet_is_open(app) {return {.Sheet, int(app.sheet.focus)}}
	if app.footer.focus {return {.Footer, int(app.footer.focus_k)}}
	if focus_chrome(app, doc) {return app.focus}
	return {}
}

// Where the keyboard is now.
focus_current :: proc(app: ^App, doc: ^Document) -> Focus_Region {
	if question_active(app) {return .Question}
	if sheet_is_open(app) {return .Sheet}
	if app.footer.focus {return .Footer}
	if app.focus.region != .None && focus_region_shown(app, doc, app.focus.region) {return app.focus.region}
	if doc != nil && doc.kind == .Text && doc.find.active && !find_list_has_keys(doc) {return .Find}
	return .Editor
}

// The chrome has the keys (the title row or the band): the key route's .Region.
// A region that has gone (the band, when the filter ends) drops the focus here.
focus_chrome :: proc(app: ^App, doc: ^Document) -> bool {
	if app.focus.region == .None {return false}
	if !focus_region_shown(app, doc, app.focus.region) {
		app.focus = {}
		return false
	}
	return true
}

// Give the keyboard to a region. `t`/`win` are for the title row's layout (the
// focus starts on the active tab).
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
		if doc != nil && doc.kind == .Text && doc.find.active {_ = filter_focus_list(doc)}
	case .Find:
		if doc != nil {doc.fsel.focus = false}
	case .Band:
		app.focus.region = .Band
	case .Footer:
		footer_focus_enter(app)
	case .Sheet, .Question: // modal: they take the keyboard when they open, not from here
	}
	if win != nil {win.kbd_nav = true} // a key moved the focus: the ring shows
}

// F6 (dir = 1) and Shift+F6 (dir = -1): the next region that is shown.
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

// Tab / Shift+Tab and the arrows inside the title row and the band. Stops at the
// ends: F6 is the way out (spec §18.2).
focus_step :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, dir: int) {
	stops := focus_stops(app, doc, t, win, f32(win.width))
	if len(stops) == 0 {return}
	if app.focus.region == .Find {
		find_focus_go(app, doc, t, win, clamp(app.focus.index, 0, len(stops) - 1) + dir)
		return
	}
	app.focus.index = clamp(clamp(app.focus.index, 0, len(stops) - 1) + dir, 0, len(stops) - 1)
}

// The find card's Tab walk goes ROUND (Tab between its two fields always did),
// and a field is a stop the focus passes to its owner: App.focus is cleared and
// doc.find.field has the keys again.
find_focus_go :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, to: int) {
	if doc == nil || doc.kind != .Text || !doc.find.active {return}
	V := find_card(doc, t, f32(win.width), find_env(app, doc))
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	n := ui.find_card_stops(V.L, &buf)
	if n == 0 {return}
	k := to %% n
	app.footer.focus = false
	#partial switch buf[k].hit.kind {
	case .Field, .Replace_Field:
		app.focus = {}
		doc.find.field = 0 if buf[k].hit.kind == .Field else 1
		doc.fsel.focus = false
	case:
		app.focus = {.Find, k}
		win.kbd_nav = true
	}
}

// Tab (dir 1) or Shift+Tab (dir -1) from a find FIELD: the next stop after it.
find_focus_from_field :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, dir: int) {
	V := find_card(doc, t, f32(win.width), find_env(app, doc))
	buf: [ui.FIND_STOP_MAX]ui.Find_Stop
	n := ui.find_card_stops(V.L, &buf)
	want := ui.Find_Hit_Kind.Replace_Field if doc.find.field == 1 && doc.find.replace_mode else .Field
	for k in 0 ..< n {
		if buf[k].hit.kind == want {
			find_focus_go(app, doc, t, win, k + dir)
			return
		}
	}
}

// Enter or Space on the focused control: what a click on it does. Returns a
// command for the caller to dispatch (.None when it acted itself).
focus_activate :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window) -> Command_Id {
	stops := focus_stops(app, doc, t, win, f32(win.width))
	if len(stops) == 0 {return .None}
	s := stops[clamp(app.focus.index, 0, len(stops) - 1)]
	switch s.kind {
	case .Menu:
		// The menu traps the keys while it is open; App.focus is left alone, so
		// when it closes the focus is back on this title (spec §18.2).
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
	case .Band_Switch:
		return .Filter_Context_Toggle
	case .Band_Link:
		app.focus = {} // the band goes with the filter
		return .Find_Toggle_Filter
	case .Band_Close:
		app.focus = {}
		return .Find_Close
	case .Find:
		// What a click on the control does (frame_find_press): the same hit, the
		// same command. The focus stays on the button, so Enter on Next steps again.
		V := find_card(doc, t, f32(win.width), find_env(app, doc))
		h := find_focus_hit(V, s.index)
		if find_card_opens_menu(h) {
			find_options_open(app, V, true)
			return .None
		}
		return find_hit_cmd(V, h)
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
		stops := focus_stops(app, doc, t, win, W)
		if len(stops) == 0 {return}
		s := stops[clamp(app.focus.index, 0, len(stops) - 1)]
		if app.focus.region == .Band {
			by, bh := filter_banner_band(doc)
			return s.rect, s.radius, by, by + bh, true, .None
		}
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
focus_ring_pass :: proc(dl: ^rd.Draw_List, app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, W, H: f32, kbd: bool, layer: Focus_Region = .None) {
	if r, radius, lo, hi, ok, on := focus_ring(app, doc, t, win, W, H, kbd); ok && on == layer {
		focus_ring_draw(dl, r.x, r.y, r.w, r.h, radius, lo, hi)
	}
}

// The ring focus_ring_draw paints for a control rect: 2 px wide, 2 px outside the
// control, clamped to [lo, hi] (spec §18.2). The draw and focustest both ask it.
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
