// Layer: ui -- the message rows of a tab, between its text and the footer.
//
// ONE PRODUCER. tab_note_layout places each row, its icon, its wrapped text and its
// buttons; the content box, the draw, the click, the pointer, the focus ring and the
// driver read the same rects. The rows take room of their own: they cover no text.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

TAB_NOTE_ROWS_MAX :: 3
TAB_NOTE_LINES_MAX :: 3

Tab_Note_Metrics :: struct {
	pad_x:    f32, // 18: the footer's first label starts there too
	pad_y:    f32, // 7
	icon:     f32, // 16
	icon_gap: f32, // 10
	line_h:   f32, // 18
	act_gap:  f32, // 16: from the text to its first button, and between two
	act_pad:  f32, // 4: each side of a button's label (its hit box)
	act_h:    f32, // 24
	text_min: f32, // 220: with less room than this the buttons go under the text
}

Tab_Note_In :: struct {
	text:   string,
	act_w:  [NOTICE_ACTIONS_MAX]f32, // each button label's width
	n_acts: int,
	mm:     Metrics, // measures this text
}

Tab_Note_Row :: struct {
	row:     Rect,
	icon:    Rect,
	text:    Rect,
	lines:   [TAB_NOTE_LINES_MAX]Question_Line,
	n_lines: int,
	cut:     bool, // the last line runs to the end and is ellipsized
	acts:    [NOTICE_ACTIONS_MAX]Rect,
	n_acts:  int,
}

Tab_Note_Layout :: struct {
	rows: [TAB_NOTE_ROWS_MAX]Tab_Note_Row,
	n:    int,
	h:    f32, // of all rows
}

@(private = "file")
tnr :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private = "file")
row_place :: proc(in_: Tab_Note_In, w: f32, m: Tab_Note_Metrics) -> (R: Tab_Note_Row) {
	n := min(in_.n_acts, NOTICE_ACTIONS_MAX)
	acts_w := f32(0)
	for k in 0 ..< n {acts_w += in_.act_w[k] + 2 * m.act_pad + m.act_gap}
	tx := m.pad_x + m.icon + m.icon_gap
	full := max(w - m.pad_x - tx, 0)
	room := full - acts_w
	lines: [8]Question_Line
	under := n > 0 && room < min(m.text_min, full)
	// Beside a sentence, never in the middle of one: a text of more lines has them under it.
	if !under && n > 0 {under = question_wrap(in_.text, max(room, 0), in_.mm, .Body, lines[:]) > 1}
	tw := full if under else max(room, 0)
	total := question_wrap(in_.text, tw, in_.mm, .Body, lines[:])
	fit := min(total, TAB_NOTE_LINES_MAX)
	R.n_lines = fit
	for k in 0 ..< fit {R.lines[k] = lines[k]}
	if fit < total && fit > 0 {
		R.cut = true
		R.lines[fit - 1].hi = len(in_.text)
	}
	th := f32(fit) * m.line_h
	R.text = {tx, m.pad_y, tw, tnr(th)}
	R.icon = {m.pad_x, m.pad_y + tnr((m.line_h - m.icon) * 0.5), m.icon, m.icon}
	R.row = {0, 0, w, m.pad_y * 2 + tnr(th) + (m.act_h if under else 0)}
	R.n_acts = n
	ax, ay := tx - m.act_pad, m.pad_y + tnr(th)
	if !under {
		// Straight after the text, on its first line.
		widest := f32(0)
		for k in 0 ..< fit {widest = max(widest, measure(in_.mm, in_.text[R.lines[k].lo:R.lines[k].hi], .Body))}
		ax = tx + tnr(min(widest, tw)) + m.act_gap - m.act_pad
		ay = m.pad_y + tnr((m.line_h - m.act_h) * 0.5)
	}
	for k in 0 ..< n {
		aw := in_.act_w[k] + 2 * m.act_pad
		R.acts[k] = {tnr(ax), ay, tnr(aw), m.act_h}
		ax += aw + m.act_gap - m.act_pad
	}
	return
}

// THE PRODUCER. The rows stand on `foot_y`, the footer's top edge, in the given order from
// the top. They take at most `max_h`: a row is shown whole or not at all, and the ones at the
// end go first. L.n says how many there are; the caller says the others in the footer.
tab_note_layout :: proc(ins: []Tab_Note_In, w, foot_y, max_h: f32, m: Tab_Note_Metrics) -> (L: Tab_Note_Layout) {
	if w <= 0 {return}
	for in_ in ins[:min(len(ins), TAB_NOTE_ROWS_MAX)] {
		R := row_place(in_, w, m)
		if L.h + R.row.h > max_h {break}
		L.rows[L.n] = R
		L.h += R.row.h
		L.n += 1
	}
	y := foot_y - L.h
	for k in 0 ..< L.n {
		R := &L.rows[k]
		R.row.y += y
		R.icon.y += y
		R.text.y += y
		for a in 0 ..< R.n_acts {R.acts[a].y += y}
		y += R.row.h
	}
	return
}

// The button at a point: its row and its place there, or ok = false.
@(optimization_mode = "favor_size")
tab_note_hit :: #force_no_inline proc(L: Tab_Note_Layout, x, y: f32) -> (row, act: int, ok: bool) {
	for k in 0 ..< L.n {
		for a in 0 ..< L.rows[k].n_acts {if rect_hit(L.rows[k].acts[a], x, y) {return k, a, true}}
	}
	return
}
