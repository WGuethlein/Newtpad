// Layer: ui -- the tooltip's geometry (the UI design: 24 tall, padding 0 8,
// radius 6, 12 px; Hearth batch 9b).
//
// ONE PRODUCER. tooltip_layout places the box against the control it describes
// (its ANCHOR, a rect the control's own layout produced); the draw reads it and
// so does the test that checks the box never covers its anchor.
//
// Placement: under the anchor, `gap` below it, centered on it; pushed sideways to
// stay `edge` inside the window; above the anchor when there is no room below
// (the footer's cells). The box is as wide as its text plus the padding, and no
// wider than the window allows: the caller ellipsizes the text to `text.w`.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Tooltip_Metrics :: struct {
	h:     f32, // 24
	pad_x: f32, // 8
	gap:   f32, // 6: between the anchor and the box
	edge:  f32, // 8: the box stays this far inside the window
}

Tooltip_In :: struct {
	win:    Rect, // the client area
	anchor: Rect, // the control the tooltip describes
	text_w: f32, // the measured text
}

Tooltip :: struct {
	shown: bool,
	box:   Rect,
	text:  Rect, // the text's box: x is its origin, w the room it has
	above: bool, // placed above the anchor (no room below)
}

@(private = "file")
tr :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

// THE PRODUCER.
tooltip_layout :: proc(in_: Tooltip_In, m: Tooltip_Metrics) -> (T: Tooltip) {
	a := in_.anchor
	if a.w <= 0 || a.h <= 0 || in_.text_w <= 0 {return}
	room := in_.win.w - 2 * m.edge
	// The text's width rounded UP: rounded to nearest, a label 0.4 px wider than
	// its box was ellipsized with the whole window free beside it.
	tw := f32(int(in_.text_w))
	if tw < in_.text_w {tw += 1}
	w := min(tw + 2 * m.pad_x, room)
	if w <= 2 * m.pad_x || m.h <= 0 {return} // no room for a single glyph
	x := a.x + (a.w - w) * 0.5
	x = clamp(x, in_.win.x + m.edge, in_.win.x + in_.win.w - m.edge - w)
	y := a.y + a.h + m.gap
	if y + m.h > in_.win.y + in_.win.h - m.edge {
		// No room below: above the anchor. If that does not fit either, there is
		// nowhere to put it that does not cover the control it describes.
		y = a.y - m.gap - m.h
		T.above = true
		if y < in_.win.y {return {}}
	}
	T.shown = true
	T.box = {tr(x), tr(y), w, m.h}
	T.text = {T.box.x + m.pad_x, T.box.y, w - 2 * m.pad_x, m.h}
	return
}
