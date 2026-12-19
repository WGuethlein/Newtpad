// Layer: ui -- the notice card's geometry (UI spec §11.6; Hearth batch 7).
//
// ONE PRODUCER. notice_layout places the card above the footer, the icon, the
// wrapped text, the action links and the close button; the draw, the click, the
// hover (which pauses the timer) and the driver read its rects.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

NOTICE_ACTIONS_MAX :: 2
NOTICE_LINES_MAX :: 3

Notice_Metrics :: struct {
	w_max:    f32, // 420
	side:     f32, // 16 (min(420, W - 32))
	above:    f32, // 16: the card's bottom edge above the footer's top
	pad_t:    f32, // 12
	pad_r:    f32, // 8
	pad_b:    f32, // 12
	pad_l:    f32, // 14
	icon:     f32, // 16
	icon_gap: f32, // 10
	line_h:   f32, // 18
	act_gap:  f32, // 12: between actions, and text to the first action
	act_pad:  f32, // 4: each side of an action's label (its hit box)
	act_h:    f32, // 24
	close:    f32, // 28
	text_min: f32, // 120: below this the actions move under the text
}

Notice_In :: struct {
	win:        Rect, // the client area
	footer_top: f32, // the footer's top edge (the card sits above it)
	icon:       bool, // Success and Error carry an icon; Info does not
	text:       string,
	act_w:      [NOTICE_ACTIONS_MAX]f32, // each action label's measured width
	n_acts:     int,
}

Notice_Layout :: struct {
	shown:   bool,
	card:    Rect,
	icon:    Rect, // w == 0 without one
	text:    Rect, // the text column
	lines:   [NOTICE_LINES_MAX]Question_Line,
	n_lines: int,
	cut:     bool, // the last line runs to the end and is ellipsized
	acts:    [NOTICE_ACTIONS_MAX]Rect,
	n_acts:  int,
	close:   Rect,
}

@(private = "file")
nr :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private = "file")
nrect :: proc(x, y, w, h: f32) -> Rect {return {nr(x), nr(y), nr(w), nr(h)}}

// THE PRODUCER.
notice_layout :: proc(in_: Notice_In, m: Notice_Metrics, mm: Metrics) -> (L: Notice_Layout) {
	W := in_.win.w
	if W <= 0 || in_.win.h <= 0 || in_.text == "" {return}
	L.shown = true
	w := max(min(m.w_max, W - 2 * m.side), 0)
	x := in_.win.x + (W - w) * 0.5
	l := x + m.pad_l
	r := x + w - m.pad_r
	close_x := r - m.close
	tx := l + ((m.icon + m.icon_gap) if in_.icon else 0)

	n := min(in_.n_acts, NOTICE_ACTIONS_MAX)
	acts_w := f32(0)
	for k in 0 ..< n {acts_w += in_.act_w[k] + 2 * m.act_pad + m.act_gap}
	text_r := close_x - acts_w
	under := n > 0 && text_r - tx < m.text_min
	if under {text_r = close_x}
	tw := max(text_r - tx - (m.act_gap if n > 0 && !under else 0), 0)

	lines: [8]Question_Line
	total := question_wrap(in_.text, tw, mm, .Body, lines[:])
	// Beside the text the actions can squeeze it past three lines; under it the
	// text gets the full width. A cut sentence loses the reason, which is the
	// half of an error that matters.
	if n > 0 && !under && total > NOTICE_LINES_MAX {
		under = true
		text_r = close_x
		tw = max(text_r - tx, 0)
		total = question_wrap(in_.text, tw, mm, .Body, lines[:])
	}
	fit := min(total, NOTICE_LINES_MAX)
	L.n_lines = fit
	for k in 0 ..< fit {L.lines[k] = lines[k]}
	if fit < total && fit > 0 {
		L.cut = true
		L.lines[fit - 1].hi = len(in_.text)
	}
	text_h := max(f32(fit) * m.line_h, m.close)
	h := m.pad_t + text_h + (m.act_h if under else 0) + m.pad_b
	y := in_.footer_top - m.above - h
	y = max(y, in_.win.y + m.above)
	L.card = nrect(x, y, w, h)
	cy := L.card.y
	// The text block is centered on the close button's row when it is one line.
	ty := cy + m.pad_t + (text_h - f32(fit) * m.line_h) * 0.5
	L.text = nrect(tx, ty, tw, f32(fit) * m.line_h)
	if in_.icon {L.icon = nrect(l, ty + (m.line_h - m.icon) * 0.5, m.icon, m.icon)}
	L.close = nrect(close_x, cy + m.pad_t + (text_h - m.close) * 0.5 if fit <= 1 else cy + m.pad_t, m.close, m.close)
	L.n_acts = n
	if under {
		ax := tx
		ay := cy + m.pad_t + text_h
		for k in 0 ..< n {
			aw := in_.act_w[k] + 2 * m.act_pad
			L.acts[k] = nrect(ax - m.act_pad, ay, aw, m.act_h)
			ax += aw + m.act_gap
		}
	} else {
		ax := close_x
		for k := n - 1; k >= 0; k -= 1 {
			aw := in_.act_w[k] + 2 * m.act_pad
			ax -= aw + (m.act_gap if k < n - 1 else 0)
			L.acts[k] = nrect(ax, ty + (m.line_h - m.act_h) * 0.5, aw, m.act_h)
		}
	}
	return
}

Notice_Hit :: enum u8 {
	None,
	Card, // the card's own surface: eaten, and the timer pauses
	Action, // `index` names which
	Close,
}

notice_hit :: proc(L: Notice_Layout, x, y: f32) -> (h: Notice_Hit, index: int) {
	if !L.shown {return}
	if rect_hit(L.close, x, y) {return .Close, 0}
	for k in 0 ..< L.n_acts {if rect_hit(L.acts[k], x, y) {return .Action, k}}
	if rect_hit(L.card, x, y) {return .Card, 0}
	return
}
