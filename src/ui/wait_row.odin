// Layer: ui -- the one row above the text of a file that another program waits for.
//
// ONE PRODUCER. wait_row places the row, its words and its button; the draw, the click, the
// pointer, the focus ring, a screen reader and the driver read the same rects. Always one row
// of the same height, so the text does not move when the words change.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Wait_Row_Metrics :: struct {
	h:     f32, // 40
	pad_x: f32, // 18: the footer's first label starts there too
	gap:   f32, // 16: from the words to the button
	btn_h: f32, // 28
	btn_pad: f32, // 14: each side of the button's label
}

Wait_Row :: struct {
	shown:  bool,
	row:    Rect,
	text:   Rect,
	button: Rect,
}

// THE PRODUCER. `y`: under the title row. The button stands at the right and is never cut by
// the words: they get what it leaves, which can be nothing.
wait_row :: proc(y, w, label_w: f32, m: Wait_Row_Metrics) -> (R: Wait_Row) {
	if w <= 0 {return}
	whole :: proc(v: f32) -> f32 {return f32(int(v + 0.5))}
	R.shown = true
	R.row = {0, y, w, m.h}
	bw := min(whole(label_w + 2 * m.btn_pad), w)
	bx := max(w - m.pad_x - bw, 0)
	R.button = {whole(bx), y + whole((m.h - m.btn_h) * 0.5), bw, m.btn_h}
	R.text = {m.pad_x, y, max(R.button.x - m.gap - m.pad_x, 0), m.h}
	return
}
