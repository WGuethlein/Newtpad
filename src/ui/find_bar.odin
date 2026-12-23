// Layer: ui -- the filter bar: Find's other shape (filter bar design, 2026-12-23, the design).
//
// While lines are filtered the search field sits in a row above them, so nothing
// covers the results. find_bar_layout fills the card's own struct (Find_Card), so
// find_card_hit, find_card_stops and every consumer in program take either shape.
//
//     wide      [ field ......... count ] ^ v options  chips  lines      switch  end
//               [ replace field ....... ] Replace  Replace all
//
//     narrow    [ field ......... count ] ^ v options  x
//               [ replace field ] Replace  Replace all
//               chips  lines                                  switch
//
// Over a table or the reader, which show every line, a button beside the lines offers the
// text ("Show as text"), and there is no switch: nothing is hidden for it to bring back.
//
// NOTHING MOVES WHILE A NUMBER GROWS. The left group is placed from the left edge and
// the right group from the right edge; what gives way is chosen with the widest text
// the number can come to (lines_w), and the number of rows depends on the window and on
// Ctrl+H alone (find_bar_height), never on a text.
package ui

Find_Bar_Metrics :: struct {
	row:       f32, // 40: the first row
	row_repl:  f32, // 36: the replace row
	row_lines: f32, // 32: chips, lines and switch in a narrow window
	pad_l:     f32, // 14: the field's icon then stands over the text column
	pad_r:     f32, // 10
	field_min: f32, // 260
	field_max: f32, // 440
	share:     f32, // 0.28 of the bar
	gap:       f32, // 12: the buttons to the chips or the lines
	group:     f32, // 16: between the groups on the right
	sw_w:      f32, // 32: the switch track
	sw_h:      f32, // 18
	sw_gap:    f32, // 8: track to its label
	end_pad:   f32, // 8: inside the end button, either side
	end_gap:   f32, // 6: its label to its x
	progress:  f32, // 2: the scan's hairline
}

Find_Bar_In :: struct {
	using c:  Find_Card_In, // `editor` is where the bar goes: x, y, w
	two_rows: bool, // the window is narrow
	lines_w:  [2]f32, // the line text's widest long and short form
	sw_lbl_w: [2]f32, // "Show nearby lines", and the word when there is no room
	end_w:    f32, // the end button's words as they are now...
	end_wide: f32, // ...and the widest they can be: the button keeps that room
	show_w:   f32, // > 0: the button "Show as text", and no switch
	line_w:   [2]f32, // that button follows the line text: its width now, long and short
	scan:     f32, // 0..1 while the search runs; < 0 when it does not
}

// THE ONE FORMULA for the bar's height: the row grid's origin (program's
// filter_banner_band) and the layout both ask it.
find_bar_height :: proc(two_rows, replace: bool, m: Find_Bar_Metrics) -> f32 {
	return m.row + (m.row_repl if replace else 0) + (m.row_lines if two_rows else 0)
}

find_bar_layout :: proc(in_: Find_Bar_In, m: Find_Card_Metrics, b: Find_Bar_Metrics) -> (C: Find_Card) {
	C.shown, C.bar = true, true
	C.sw_tx, C.close_tx = -1, -1
	box := fr(in_.editor.x, in_.editor.y, in_.editor.w, find_bar_height(in_.two_rows, in_.replace, b))
	C.card = box
	left, right := box.x + b.pad_l, box.x + box.w - b.pad_r

	// --- the first row: the field and its three buttons ---
	mid := box.y + b.row * 0.5
	btns := 3 * m.btn + 2 * m.btn_gap
	fx := left
	fwid: f32
	if in_.two_rows {
		fwid = right - m.btn - m.field_gap - btns - m.field_gap - left
	} else {
		fwid = clamp(box.w * b.share, b.field_min, b.field_max)
	}
	C.row_y[0] = box.y
	C.field = fr(fx, mid - m.field_h * 0.5, max(0, fwid), m.field_h)
	field_inner(&C, in_.count_w, m)
	bx := C.field.x + C.field.w + m.field_gap
	for r in ([3]^Rect{&C.prev, &C.next, &C.options}) {
		r^ = fr(bx, mid - m.btn * 0.5, m.btn, m.btn)
		bx += m.btn + m.btn_gap
	}

	// --- the replace row: under the field, its buttons under the field's buttons ---
	ry := box.y + b.row
	if in_.replace {
		C.row_y[2] = ry
		rm := ry + b.row_repl * 0.5 - (b.row - m.field_h) * 0.25 // as far under the field as the field is under the edge
		aw := [2]f32{in_.act_w[0] + 2 * m.act_pad, in_.act_w[1] + 2 * m.act_pad}
		ax := C.prev.x
		fr_r := C.field.x + C.field.w
		if in_.two_rows {
			ax = right - aw[1] - m.act_gap - aw[0]
			fr_r = ax - m.field_gap
			if fr_r - left < m.act_min_field {fr_r, ax = right, -1}
		}
		if ax >= 0 {
			C.acts[0] = fr(ax, rm - m.act_h * 0.5, aw[0], m.act_h)
			C.acts[1] = fr(C.acts[0].x + C.acts[0].w + m.act_gap, rm - m.act_h * 0.5, aw[1], m.act_h)
		}
		C.r_field = fr(left, rm - m.field_h * 0.5, fr_r - left, m.field_h)
		r_field_inner(&C, m)
		ry += b.row_repl
	}

	// --- the end button, and the row that the lines and the switch are on ---
	end_full := b.end_pad * 2 + f32(int(max(in_.end_w, in_.end_wide))) + 1 + b.end_gap + m.icon
	lx, lr, lmid := bx - m.btn_gap + b.gap, right, mid
	if in_.two_rows {
		C.close = fr(right - m.btn, mid - m.btn * 0.5, m.btn, m.btn)
		C.close_x = fr(C.close.x + (m.btn - m.icon) * 0.5, mid - m.icon * 0.5, m.icon, m.icon)
		lx, lmid = left, ry + b.row_lines * 0.5 - (b.row - m.field_h) * 0.25
	}

	// --- what gives way, in order: the long form of the lines, the chips (into one),
	// the switch's words (into one), the end button's words; then the lines are cut ---
	for level in 0 ..= 4 {
		fold := level >= 2 && in_.n_chips >= 2
		r := lr
		if !in_.two_rows {r -= (end_full if level < 4 else m.btn) + b.group}
		sw_w := f32(0)
		C.sw_short = level >= 3
		if in_.show_w <= 0 {
			sw_w = b.sw_w + b.sw_gap + f32(int(in_.sw_lbl_w[1 if C.sw_short else 0])) + 1
			r -= sw_w
		} else {
			r += b.group // nothing is there to stand apart from
		}
		cw := f32(0)
		if in_.n_chips > 0 {cw = (fold_width(in_, m) if fold else chips_width(in_, m)) + m.count_gap}
		need := in_.lines_w[0] if level == 0 else in_.lines_w[1]
		text_l := lx + cw
		if in_.two_rows && in_.n_chips == 0 {text_l = lx + m.field_pad} // under the field's icon
		show_w := f32(0)
		if in_.show_w > 0 {
			show_w = 2 * b.end_pad + f32(int(in_.show_w)) + 1
			need += b.gap + show_w
		}
		if text_l + need > r - b.group && level < 4 {continue}

		if !in_.two_rows {
			w := end_full if level < 4 else m.btn
			C.close = fr(right - w, mid - m.btn * 0.5, w, m.btn)
			// The words and the x in the middle of the box, which has the room of the longest.
			in_w := f32(int(in_.end_w)) + 1 + b.end_gap + m.icon if level < 4 else m.icon
			ix := C.close.x + (C.close.w - in_w) * 0.5
			if level < 4 {C.close_tx = fw(ix)}
			C.close_x = fr(ix + in_w - m.icon, mid - m.icon * 0.5, m.icon, m.icon)
		}
		if sw_w > 0 {
			C.sw = fr(r, lmid - m.btn * 0.5, sw_w, m.btn)
			C.sw_track = fr(C.sw.x, lmid - b.sw_h * 0.5, b.sw_w, b.sw_h)
			C.sw_tx = C.sw_track.x + C.sw_track.w + fw(b.sw_gap)
		}
		if in_.n_chips > 0 {
			C.row_y[1] = lmid - m.chip_h * 0.5
			chips_place(&C, in_, m, lx, lmid - m.chip_h * 0.5, fold)
		}
		C.lines_long = level == 0
		room := max(0, r - b.group - text_l)
		if show_w > 0 {
			// Right behind the text, which is cut before the button is.
			room = min(max(0, room - b.gap - show_w), f32(int(in_.line_w[0 if level == 0 else 1])) + 1)
			C.show = fr(text_l + room + b.gap, lmid - m.btn * 0.5, show_w, m.btn)
			C.show_tx = C.show.x + fw(b.end_pad)
		}
		C.lines = fr(text_l, lmid - m.btn * 0.5, room, m.btn)
		break
	}

	if in_.scan >= 0 {
		C.progress = fr(box.x, box.y + box.h - b.progress, box.w * clamp(in_.scan, 0, 1), b.progress)
	}
	return
}
