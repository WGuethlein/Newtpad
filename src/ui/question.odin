// Layer: ui -- the question dialog's geometry.
//
// ONE PRODUCER. question_layout places the card, the title, the wrapped body and
// the buttons; program feeds it the window size, the body text, the button labels
// and a way to measure text, and every consumer -- the draw, the click, the hover,
// the keyboard focus ring, the driver's `layout` and `state` -- reads the rects it
// returns. Nothing else computes a coordinate on the dialog.
//
// The dialog is MODAL in the frame sense, not the Win32 sense: nothing here
// blocks. program's question queue (question.odin) owns that.
//
// It must FIT. The window's floor is 360 x 240, and the card has to be
// whole and every button clickable there: the buttons stack full-width when they
// do not fit in one row, and the body gives up lines (the last one is drawn with
// an ellipsis) until the card fits the window's height. The title is one line;
// the draw elides it in the middle, so a long file name keeps both ends.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

QUESTION_BUTTONS_MAX :: 3
QUESTION_LINES_MAX :: 3

Question_Metrics :: struct {
	w_max:     f32, // 440
	side:      f32, // 16: the card stays this far inside the window on each side
	margin:    f32, // 8: and this far from the top and bottom edges
	pad_t:     f32, // 22
	pad_x:     f32, // 22
	pad_b:     f32, // 18
	title_h:   f32, // 22
	body_gap:  f32, // 8: title to body
	line_h:    f32, // 20
	btn_gap_y: f32, // 20: body to the buttons
	btn_h:     f32, // 30
	btn_pad:   f32, // 14: inside a button, each side
	btn_gap:   f32, // 8: between buttons (and between stacked rows)
	top_frac:  f32, // 0.4: the card's center sits at this fraction of the window height
}

Question_In :: struct {
	win:     Rect, // the client area
	body:    string, // the body text; '\n' forces a break
	labels:  [QUESTION_BUTTONS_MAX]string, // in order: primary, other, Cancel (right end)
	n:       int, // buttons used
	strong:  int, // the index drawn semibold (the primary), or -1
}

Question_Line :: struct {
	lo, hi: int, // byte range of the body
}

Question_Layout :: struct {
	shown:   bool,
	card:    Rect, // border included
	title:   Rect, // one line; the draw elides it in the middle to this width
	body:    Rect, // the body's box (lines are line_h tall from body.y)
	lines:   [QUESTION_LINES_MAX]Question_Line,
	n_lines: int,
	cut:     bool, // the body did not fit: the last line runs to the end and is ellipsized
	buttons: [QUESTION_BUTTONS_MAX]Rect,
	n:       int,
	stacked: bool, // one button per row, full width
}

@(private = "file")
qr :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private = "file")
qrect :: proc(x, y, w, h: f32) -> Rect {return {qr(x), qr(y), qr(w), qr(h)}}

// Greedy line breaks of `s` into lines no wider than `w` (spec: shape_run's
// greedy break). Breaks at spaces; a '\n' forces one; a word wider than the line
// is cut between characters. Fills `out` and returns how many lines there are in
// all (which may be more than len(out)).
@(optimization_mode = "favor_size")
question_wrap :: proc(s: string, w: f32, m: Metrics, size: Text_Size, out: []Question_Line) -> int {
	n := 0
	emit :: proc(out: []Question_Line, n: ^int, lo, hi: int) {
		if n^ < len(out) {out[n^] = {lo, hi}}
		n^ += 1
	}
	i := 0
	for i < len(s) {
		// One paragraph: up to the next '\n'.
		pe := i
		for pe < len(s) && s[pe] != '\n' {pe += 1}
		if pe == i {
			emit(out, &n, i, i)
			i = pe + 1
			continue
		}
		ls := i // the current line's start
		for ls < pe {
			// Skip leading spaces of a continuation line.
			for ls < pe && s[ls] == ' ' {ls += 1}
			if ls >= pe {break}
			// Extend word by word while it fits.
			end := ls // best break so far (exclusive)
			j := ls
			for j < pe {
				we := j
				for we < pe && s[we] != ' ' {we += 1}
				if measure(m, s[ls:we], size) <= w {
					end = we
					j = we
					for j < pe && s[j] == ' ' {j += 1}
					continue
				}
				break
			}
			if end == ls {
				// The first word alone is too wide: cut it between characters, as
				// many as fit (at least one, so the loop always moves).
				we := ls
				for we < pe && s[we] != ' ' {we += 1}
				cut := ls + rune_len_at(s, ls)
				k := cut
				for k < we {
					nk := k + rune_len_at(s, k)
					if measure(m, s[ls:nk], size) > w {break}
					k = nk
					cut = k
				}
				end = cut
			}
			emit(out, &n, ls, end)
			ls = end
		}
		i = pe + 1
	}
	return n
}

@(private = "file")
@(optimization_mode = "favor_size")
rune_len_at :: proc(s: string, i: int) -> int {
	b := s[i]
	switch {
	case b < 0x80:
		return 1
	case b >= 0xF0:
		return min(4, len(s) - i)
	case b >= 0xE0:
		return min(3, len(s) - i)
	case b >= 0xC0:
		return min(2, len(s) - i)
	}
	return 1
}

// THE PRODUCER.
question_layout :: proc(in_: Question_In, m: Question_Metrics, mm: Metrics) -> (L: Question_Layout) {
	W, H := in_.win.w, in_.win.h
	if W <= 0 || H <= 0 || in_.n <= 0 {return}
	L.shown = true
	n := min(in_.n, QUESTION_BUTTONS_MAX)
	L.n = n
	w := min(m.w_max, W - 2 * m.side)
	w = max(w, 0)
	inner := max(w - 2 * m.pad_x, 0)

	// Buttons: their natural widths, then one row if they fit, else stacked.
	bw: [QUESTION_BUTTONS_MAX]f32
	sum := f32(0)
	for k in 0 ..< n {
		size := Text_Size.Body_Strong if k == in_.strong else Text_Size.Body
		bw[k] = m.btn_pad + measure(mm, in_.labels[k], size) + m.btn_pad
		sum += bw[k]
	}
	sum += f32(n - 1) * m.btn_gap
	L.stacked = sum > inner
	btns_h := m.btn_h if !L.stacked else f32(n) * m.btn_h + f32(n - 1) * m.btn_gap

	// The body: as many lines as fit, at most QUESTION_LINES_MAX.
	lines: [16]Question_Line
	total := question_wrap(in_.body, inner, mm, .Body, lines[:]) if in_.body != "" else 0
	fixed := m.pad_t + m.title_h + m.btn_gap_y + btns_h + m.pad_b
	room := H - 2 * m.margin - fixed - (m.body_gap if total > 0 else 0)
	fit := total
	if fit > QUESTION_LINES_MAX {fit = QUESTION_LINES_MAX}
	for fit > 1 && f32(fit) * m.line_h > room {fit -= 1}
	L.n_lines = fit
	for k in 0 ..< fit {L.lines[k] = lines[k]}
	if fit < total && fit > 0 {
		L.cut = true
		L.lines[fit - 1].hi = len(in_.body)
	}
	body_h := f32(fit) * m.line_h
	h := fixed + (m.body_gap + body_h if fit > 0 else 0)

	x := in_.win.x + (W - w) * 0.5
	y := in_.win.y + H * m.top_frac - h * 0.5
	y = min(y, in_.win.y + H - m.margin - h)
	y = max(y, in_.win.y + m.margin)
	L.card = qrect(x, y, w, h)
	cx, cy := L.card.x, L.card.y
	L.title = qrect(cx + m.pad_x, cy + m.pad_t, inner, m.title_h)
	by := cy + m.pad_t + m.title_h
	if fit > 0 {
		L.body = qrect(cx + m.pad_x, by + m.body_gap, inner, body_h)
		by += m.body_gap + body_h
	}
	by += m.btn_gap_y
	if L.stacked {
		for k in 0 ..< n {
			L.buttons[k] = qrect(cx + m.pad_x, by + f32(k) * (m.btn_h + m.btn_gap), inner, m.btn_h)
		}
	} else {
		// Right-aligned, in order: primary, other, Cancel at the right end.
		bx := cx + m.pad_x + inner - sum
		for k in 0 ..< n {
			L.buttons[k] = qrect(bx, by, bw[k], m.btn_h)
			bx += bw[k] + m.btn_gap
		}
	}
	return
}

// What a point is over: a button's index, or -1 (and whether it is on the card at
// all -- a press on the card's padding is eaten, a press outside it hits the scrim).
@(optimization_mode = "favor_size")
question_hit :: #force_no_inline proc(L: Question_Layout, x, y: f32) -> (button: int, on_card: bool) {
	if !L.shown {return -1, false}
	for k in 0 ..< L.n {
		if rect_hit(L.buttons[k], x, y) {return k, true}
	}
	return -1, rect_hit(L.card, x, y)
}
