// Layer: program -- the keyboard's part of a frame: the waiting input events, taken one
// at a time in the order in which Windows sent them (platform/input.odin).
//
// Where an event goes is decided again for EACH one, because the event before it can
// have opened or closed anything: Ctrl+F and then "error" in one burst is a search for
// "error". The order of the questions, from the top of the screen down:
//
//   the question dialog -> the Settings sheet -> a menu -> the palette ->
//   the footer, the title row or the band (F6) -> the find card -> a table cell -> the text
//
// key_route (commands.odin) gives the same answer for keys.
package main

import "core:time"
import base "src:base"
import plat "src:platform"

// The time a frame may spend on input. The rest of a large burst waits for the next
// frame, which does not sleep (window_input_waiting), so the window goes on drawing
// while a tool types ten thousand characters into it. A variable only for the tests.
INPUT_BUDGET :: 8 * time.Millisecond
input_budget := INPUT_BUDGET

// Handle the waiting events, and return the active document as they left it. `fd` holds
// the frame's row budgets (frame_doc_resync) and is current when this returns.
@(require_results)
frame_input :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, fd: ^Frame_Doc, line_h, px, char_w: f32) -> ^Document {
	t0 := base.tick()
	for n := 0; n == 0 || time.tick_since(t0) < input_budget; n += 1 {
		// The answer to a question runs at the end of the frame. What was typed after
		// it belongs to what the screen shows then.
		if question_answered(app) {break}
		ev, more := plat.window_input_take(window)
		if !more {break}
		frame_event(app, window, text, fd, line_h, px, char_w, ev)
	}
	a11y_apply(app, window, text, fd.rows, fd.drawn)
	return app_active(app)
}

@(private = "file")
frame_event :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, fd: ^Frame_Doc, line_h, px, char_w: f32, ev: plat.Input_Event) {
	if !key_held_event(app, ev) {return}
	defer app.key_held.repeat = false
	// Alt+Tab away must not leave a dropdown drawn over another window.
	if ev.kind == .Focus_Lost {menu_close(app)}
	app.menu.keyed = true // the menus belong to the keys until the pointer moves
	if question_active(app) {
		question_event(app, ev)
		return
	}
	if ev.kind == .Char || ev.kind == .Key && ev.key != .F3 {find_again_drop(app)}
	// The document of THIS event: the one before it may have closed or switched the
	// tab, and the old pointer is then freed memory.
	doc := app_active(app)
	focus_message_settle(app, doc, text, f32(window.width), f32(window.height))
	if focus_lost_key(app, ev) {return}
	// What a low window showed over the text on request goes when the person types on.
	if app.focus.region != .Notice && !app.footer.focus && (ev.kind == .Char || ev.kind == .Key) {app.note_more = false}
	if sheet_is_open(app) {
		cmd, taken := sheet_event(app, text, f32(window.width), f32(window.height), ev)
		if cmd != .None {
			doc = frame_command(cmd, {}, app, window, text, fd.srows)
			frame_doc_resync(fd, app, text, window, doc, line_h, px, char_w)
		}
		if taken {return}
	}
	switch ev.kind {
	case .Focus_Lost:
	case .Alt_Tap:
		menu_mode_toggle(app)
	case .Sys_Char:
		// Alt+letter opens a menu, matched on the character (the layout's), unless a
		// key binding owns the chord: its key event has run already.
		if !alt_char_claimed(char_key(ev.r), ev.shift) {menu_open_mnemonic(app, ev.r)}
	case .Char:
		cmd := frame_char(app, doc, text, ev.r, fd.trows)
		if cmd == .None {return}
		doc = frame_command(cmd, {}, app, window, text, fd.srows)
		frame_doc_resync(fd, app, text, window, doc, line_h, px, char_w)
	case .Key:
		r := key_route(app, doc, ev.ev, fd.trows)
		if r.consumed {return} // the cell editor's, or a field's Ctrl+A
		if carets_late_repeat(doc, ev, r.cmd) {return}
		if ev.repeat && r.cmd == .Region_Activate && app.focus.region == .Notice {return}
		// The table's own keys: F2 and Ctrl+Up and Down. The others are the text's
		// commands, with a meaning of their own there (table_cmd).
		if r.ctx == .Editor && table_key(app, doc, text, r.cmd, ev.ev, fd.trows) {return}
		// srows, the vertical scroll model's count: the grid's own in a grid, the
		// editor's everywhere else (doc_scroll_rows). The page keys move by it.
		doc = frame_command(r.cmd, ev.ev, app, window, text, fd.srows)
		// Ctrl+Tab and then Page Down: the second key pages the new tab, by its rows.
		frame_doc_resync(fd, app, text, window, doc, line_h, px, char_w)
	}
}

// One typed character. Returns the command it stands for, .None when it was text or
// was swallowed.
@(private = "file")
frame_char :: proc(app: ^App, doc: ^Document, text: ^plat.Text, r: rune, table_rows: int) -> Command_Id {
	// After a tap of Alt (no menu open yet) an access letter opens its menu. Any other
	// character ends that mode and is typed.
	if app.menu.mode && app.menu.open < 0 && !app.menu.ctx {
		if menu_open_mnemonic(app, r) {return .None}
		menu_close(app)
	}
	switch {
	case menu_filter_query_rune(app, r):
	// The column filter's dropdown has a search field, and it is on top.
	case menu_type_ahead(app, r):
	// Any other open menu: a letter goes to the next row that starts with it, and never
	// to the text behind the menu.
	case app.palette.active:
		palette_input_rune(app, r)
	case app.focus.region == .Notice && !app.footer.focus:
		// Only Enter presses a button of a message. Who types there is writing, and a space
		// in it must not save or reload a file: the keyboard goes back, and it is text.
		app.focus = {}
		return frame_char(app, doc, text, r, table_rows)
	case app.footer.focus, focus_chrome(app, doc):
		// No field there. Space opens the focused control, as Enter does (it has no
		// Key, so it comes as a character).
		if r == ' ' {return .Footer_Activate if app.footer.focus else .Region_Activate}
	case r == ' ' && all_replacing(doc) && find_list_has_keys(doc):
		return .List_Leave_Out // it has no Key, so it comes as a character
	case doc.find.active && !find_text_has_keys(doc):
		// With the card open and the keyboard in the text (find_keys.odin), letters are text.
		find_input_rune(doc, r)
	case doc_read_only_view(doc):
		// A rendered view has no caret to type at. The table's current cell takes the text.
		if doc.table {table_char(app, doc, r, table_rows)} else {view_read_only_note(app, doc)}
	case:
		app.kbd_tab_focus = false // typing goes to the text, so the tab row has no focus
		// Not doc_insert_rune: with a column rectangle one character is an edit on every
		// row of it.
		editor_input_rune(app, doc, text, r)
	}
	return .None
}
