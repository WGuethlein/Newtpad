// Layer: program -- which drawn caret Windows is told about (platform/caret.odin).
package main

import "core:math"
import plat "src:platform"

// The caret drawn last in this frame. Every place that draws one says so here, with the
// rectangle it draws, so there is no second calculation of where the caret is. Paint order
// is stacking order: a field over the text is drawn after it and wins.
@(private = "file")
g_caret_drawn: plat.System_Caret

caret_drawn :: proc(x, y, w, h: f32) {
	// The pixels a rectangle covers are those whose center is in it.
	px :: proc(v: f32) -> i32 {return i32(math.ceil(v - 0.5))}
	x0, y0 := px(x), px(y)
	g_caret_drawn = {true, x0, y0, max(1, px(x + w) - x0), max(1, px(y + h) - y0)}
}

// A surface that takes the keys from everything under it: the caret drawn there is not the
// place of typing any more. A field of its own reports after this, if it is in view.
caret_drawn_under :: proc() {g_caret_drawn = {}}

// Does what is typed now go to the caret that was drawn last? A question and a menu lie
// over the text without hiding it, and take the keys.
@(private = "file")
caret_takes_typing :: proc(app: ^App) -> bool {
	switch {
	case question_active(app):
		return false
	case app.palette.active:
		return true
	case menu_is_active(app):
		return false
	}
	return true
}

// The end of a frame, a resize repaint too.
caret_tell_windows :: proc(rc: ^Render_Ctx) {
	c := g_caret_drawn
	g_caret_drawn = {}
	if !caret_takes_typing(rc.app) {c = {}}
	plat.window_caret_set(rc.window, c)
	a11y_frame(rc)
}
