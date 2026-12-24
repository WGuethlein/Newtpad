// Layer: program -- the empty tab's one hint line.
//
// A new tab shows the caret at the text origin and, on the line below it, one
// line of 13 px Text_Muted chrome text: "Type, or drop a file here · Ctrl+O to
// open". It goes with the first character or the first dropped file, and it
// never fades. No splash, no list of recent files.
//
// ONE PRODUCER, empty_hint: whether the line shows, where, and its words. The
// draw and emptyhinttest read it.
package main

import fmt "src:say"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

// An untitled tab with nothing in it. A file that is empty on disk is not "a
// new tab": it has a name, and the hint's "drop a file here" would be wrong.
empty_hint_shown :: proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && doc.pt.length == 0 && doc.path == ""
}

Empty_Hint :: struct {
	shown: bool,
	box:   ui.Rect, // the second text row, from the text origin to the editor's right edge
	text:  string, // as drawn (ellipsized to the box)
}

empty_hint :: proc(app: ^App, doc: ^Document, t: ^plat.Text, W, px, char_w: f32) -> (E: Empty_Hint) {
	if !empty_hint_shown(doc) || doc_filtering(doc) {return} // an empty filter list has its own line
	x := col_x(char_w, 0, 0)
	right := doc_editor_right(doc, W, app.settings.split_frac if app != nil else 0.5) - sx(24)
	if right - x < sx(40) {return}
	E.box = {x, row_rect_y(px, 1), right - x, line_height(px)}
	s := "Type, or drop a file here"
	// The chord is the keymap's: a keys.txt that moves Open moves this too.
	if ch := command_chord(.Tab_Open); ch != "" {s = fmt.tprintf("%s · %s to open", s, ch)}
	E.text = chrome_text_fit(t, s, E.box.w, UI_PX)
	E.shown = E.text != ""
	return
}

empty_hint_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, doc: ^Document, W, px, char_w: f32) {
	E := empty_hint(app, doc, t, W, px, char_w)
	if !E.shown {return}
	chrome_text(dl, E.text, E.box.x, chrome_baseline(t, E.box.y, E.box.h, UI_PX), UI_PX, g_theme[.Text_Muted])
}
