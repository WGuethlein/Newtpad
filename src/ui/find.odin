// Layer: ui -- the find card and the matching-lines band (UI spec §12.1, §12.2;
// Hearth batch 6).
//
// ONE PRODUCER EACH. find_card_layout places the floating card over the top
// right of the editor and every control inside it; filter_band_layout places the
// band that the filter view puts above its rows. program feeds them measured text
// widths and the editor's box, and every consumer -- the draw, the click, the
// hover, the pointer shape, the driver's `layout` and the ensure-visible
// obstruction -- reads the rects these return. Nothing else computes a coordinate
// on either surface.
//
// The card FLOATS: it does not push the document down (the full-width find bar it
// replaces did, through doc_top_bar_h). So the card's box is also the one rect
// the editor gives up: a press inside it belongs to the card and a press one pixel
// outside belongs to the text (find_card_eats), and a match scrolled into view is
// scrolled clear of it (program's find_card_clear). The band, unlike the card, is
// a ROW: it moves the editor's top edge down by its height.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Find_Card_Metrics :: struct {
	w_max:      f32, // 452
	min_w:      f32, // 200: the card never gets narrower than this
	side:       f32, // 16: the card stays this far inside the editor on each side
	top:        f32, // 12: below the editor's top edge
	right:      f32, // 24: from the editor's right edge
	pad:        f32, // 6
	row_h:      f32, // 36
	field_h:    f32, // 30
	field_pad:  f32, // 10: inside the field, either side
	icon:       f32, // 16
	icon_gap:   f32, // 8: icon to text
	count_min:  f32, // 64: the count's column never narrower (so it does not jump)
	count_gap:  f32, // 8: query text to count
	text_min:   f32, // 48: the query's own room never goes below this
	btn:        f32, // 28: the icon buttons
	btn_gap:    f32, // 2
	field_gap:  f32, // 6: field to the first button
	chip_h:     f32, // 24
	chip_row_h: f32, // 30: the chips' row (24 + its gap)
	chip_pad_l: f32, // 8
	chip_x:     f32, // 22: the × target at a chip's right end (14 glyph + pad)
	chip_gap_x: f32, // 4: between a chip's label and its × target (the label's ink overhangs)
	chip_gap:   f32, // 6
	act_h:      f32, // 30: Replace / Replace all
	act_pad:    f32, // 14
	act_gap:    f32, // 6
	act_min_field: f32, // 96: below this the replace field keeps the row, the buttons drop
	link_h:     f32, // 26: the "Show only lines with this text" row
	link_pad:   f32, // 4: around the link text (its hit box)
}

FIND_CHIP_MAX :: 4

Find_Card_In :: struct {
	editor:  Rect, // the editor pane the card floats over: x, y = its top-left, w, h
	replace: bool, // Ctrl+H: the replace row is shown
	count_w: f32, // the measured count (or error) text; 0 when there is none
	chip_w:  [FIND_CHIP_MAX]f32, // each ON option's label width, in order
	n_chips: int,
	fold_w:  f32, // the folded chip's label width ("3 options")
	link_w:  f32, // the link's label width
	act_w:   [2]f32, // "Replace", "Replace all" label widths
}

Find_Chip :: struct {
	box:  Rect, // the chip
	x:    Rect, // its × target (inside box); w == 0 on the folded chip
	tx:   f32, // label origin x
}

Find_Card :: struct {
	shown:      bool,
	card:       Rect, // border included: the lift, border, fill -- and the obstruction
	field:      Rect, // the query field's box (hover, I-beam, press)
	icon:       Rect, // its search icon
	text:       Rect, // the query's text area (the field layout's box)
	count:      Rect, // the count / error, right-aligned in it
	prev, next, options, close: Rect,
	chips:      [FIND_CHIP_MAX]Find_Chip,
	n_chips:    int,
	folded:     bool, // the chips did not fit: one chip, "N options", that opens the menu
	r_field:    Rect, // the replace row (r_field.w == 0 when it is not shown)
	r_icon:     Rect,
	r_text:     Rect,
	acts:       [2]Rect, // Replace, Replace all (w == 0 when dropped)
	link:       Rect, // the filter link's hit box
	link_tx:    f32,
	row_y:      [4]f32, // each row's top: find, chips, replace, link (for the draw's centering)
}

@(private = "file")
fw :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private = "file")
fr :: proc(x, y, w, h: f32) -> Rect {return {fw(x), fw(y), fw(w), fw(h)}}

// THE PRODUCER. Rows top to bottom: find (always), chips (when any option is on),
// replace (Ctrl+H), link (always). Widths flex in the field; the buttons, chips and
// actions keep their measured sizes.
find_card_layout :: proc(in_: Find_Card_In, m: Find_Card_Metrics) -> (C: Find_Card) {
	ed := in_.editor
	if ed.w <= 0 || ed.h <= 0 {return}
	C.shown = true
	w := min(m.w_max, ed.w - 2 * m.side)
	w = max(w, min(m.min_w, ed.w))
	x := ed.x + ed.w - m.right - w
	if x < ed.x + m.side {x = max(ed.x, ed.x + ed.w - w - m.side)}
	y := ed.y + m.top
	inner_l := x + m.pad
	inner_r := x + w - m.pad
	iw := inner_r - inner_l

	// --- find row ---
	ry := y + m.pad
	C.row_y[0] = ry
	by := ry + (m.row_h - m.btn) * 0.5
	bx := inner_r - m.btn
	C.close = fr(bx, by, m.btn, m.btn);bx -= m.btn + m.btn_gap
	C.options = fr(bx, by, m.btn, m.btn);bx -= m.btn + m.btn_gap
	C.next = fr(bx, by, m.btn, m.btn);bx -= m.btn + m.btn_gap
	C.prev = fr(bx, by, m.btn, m.btn)
	fy := ry + (m.row_h - m.field_h) * 0.5
	fr_ := bx - m.field_gap
	C.field = fr(inner_l, fy, max(0, fr_ - inner_l), m.field_h)
	f := C.field
	fend := f.x + f.w - m.field_pad
	// The query keeps at least text_min to type into. A field too narrow for the
	// icon, the count and that drops the icon first, then shrinks the count (the
	// draw ellipsizes it), then drops the count: what you type wins.
	reserve := (max(m.count_min, 0) + m.count_gap) if in_.count_w > 0 else 0
	tl := f.x + m.field_pad
	if fend - tl - m.icon - m.icon_gap - reserve >= m.text_min {
		C.icon = fr(f.x + m.field_pad, f.y + (f.h - m.icon) * 0.5, m.icon, m.icon)
		tl = C.icon.x + C.icon.w + m.icon_gap
	}
	// The count keeps a fixed minimum so it does not jump as digits change, and
	// never takes more than about half the text area (an error message ellipsizes).
	cw := f32(0)
	if in_.count_w > 0 {
		// 0.65: a pattern's reason ("Pattern: a ( or [ is not closed") fits at
		// the card's full width. The width rounds UP, as the link's does.
		cap_w := max(m.count_min, (fend - tl) * 0.65)
		cw = clamp(f32(int(in_.count_w)) + 1, m.count_min, cap_w)
		room := fend - tl - m.count_gap - m.text_min
		if cw > room {cw = max(0, room)}
		if cw < m.btn {cw = 0} // too narrow to say anything
	}
	C.count = fr(fend - cw, f.y, cw, f.h)
	tr := fend - (cw + m.count_gap if cw > 0 else 0)
	C.text = fr(tl, f.y, max(0, tr - tl), f.h)
	ry += m.row_h

	// --- chips (S2 = A: one per option that is ON) ---
	if in_.n_chips > 0 {
		C.row_y[1] = ry
		cy := ry + (m.chip_row_h - m.chip_h) * 0.5
		total := f32(0)
		for k in 0 ..< in_.n_chips {total += m.chip_pad_l + in_.chip_w[k] + m.chip_gap_x + m.chip_x}
		total += f32(in_.n_chips - 1) * m.chip_gap
		cx := inner_l
		if total <= iw {
			C.n_chips = in_.n_chips
			for k in 0 ..< in_.n_chips {
				cwk := m.chip_pad_l + in_.chip_w[k] + m.chip_gap_x + m.chip_x
				b := fr(cx, cy, cwk, m.chip_h)
				C.chips[k] = {box = b, x = {b.x + b.w - fw(m.chip_x), b.y, fw(m.chip_x), b.h}, tx = b.x + fw(m.chip_pad_l)}
				cx += cwk + m.chip_gap
			}
		} else {
			// Folded: one chip that names how many are on and opens the Options menu.
			C.folded = true
			C.n_chips = 1
			b := fr(cx, cy, m.chip_pad_l * 2 + in_.fold_w, m.chip_h)
			C.chips[0] = {box = b, tx = b.x + fw(m.chip_pad_l)}
		}
		ry += m.chip_row_h
	}

	// --- replace row ---
	if in_.replace {
		C.row_y[2] = ry
		ay := ry + (m.row_h - m.act_h) * 0.5
		aw := [2]f32{in_.act_w[0] + 2 * m.act_pad, in_.act_w[1] + 2 * m.act_pad}
		ax := inner_r - aw[0] - aw[1] - m.act_gap
		field_r := inner_r
		if ax - m.field_gap - inner_l >= m.act_min_field {
			C.acts[0] = fr(ax, ay, aw[0], m.act_h)
			C.acts[1] = fr(ax + aw[0] + m.act_gap, ay, aw[1], m.act_h)
			field_r = ax - m.field_gap
		}
		C.r_field = fr(inner_l, ry + (m.row_h - m.field_h) * 0.5, field_r - inner_l, m.field_h)
		g := C.r_field
		C.r_icon = fr(g.x + m.field_pad, g.y + (g.h - m.icon) * 0.5, m.icon, m.icon)
		rl := C.r_icon.x + C.r_icon.w + m.icon_gap
		C.r_text = fr(rl, g.y, max(0, g.x + g.w - m.field_pad - rl), g.h)
		ry += m.row_h
	}

	// --- the filter link ---
	C.row_y[3] = ry
	C.link_tx = fw(inner_l + m.field_pad)
	// Rounded UP to a whole pixel: fr rounds to nearest, and a box that rounds
	// below the label's width makes the draw ellipsize a label that fits.
	lw := min(f32(int(in_.link_w)) + 1, iw - m.field_pad)
	C.link = fr(C.link_tx - m.link_pad, ry + 2, lw + 2 * m.link_pad, m.link_h - 4)
	ry += m.link_h

	C.card = fr(x, y, w, ry + m.pad - y)
	return
}

// What a point in the card is. A press anywhere inside C.card that is none of the
// controls is still the card's (.Card): the card eats exactly its own box.
Find_Hit_Kind :: enum u8 {
	None, // outside the card
	Card, // inside, on no control
	Field,
	Replace_Field,
	Prev,
	Next,
	Options,
	Close,
	Chip, // the chip itself (index): a folded chip opens the menu
	Chip_X, // a chip's ×: turns that option off
	Replace,
	Replace_All,
	Link,
}

Find_Hit :: struct {
	kind:  Find_Hit_Kind,
	index: int, // the chip
}

find_card_hit :: proc(C: Find_Card, x, y: f32) -> Find_Hit {
	if !C.shown || !rect_hit(C.card, x, y) {return {}}
	if rect_hit(C.prev, x, y) {return {.Prev, 0}}
	if rect_hit(C.next, x, y) {return {.Next, 0}}
	if rect_hit(C.options, x, y) {return {.Options, 0}}
	if rect_hit(C.close, x, y) {return {.Close, 0}}
	for k in 0 ..< C.n_chips {
		ch := C.chips[k]
		if ch.x.w > 0 && rect_hit(ch.x, x, y) {return {.Chip_X, k}}
		if rect_hit(ch.box, x, y) {return {.Chip, k}}
	}
	if C.acts[0].w > 0 && rect_hit(C.acts[0], x, y) {return {.Replace, 0}}
	if C.acts[1].w > 0 && rect_hit(C.acts[1], x, y) {return {.Replace_All, 0}}
	if rect_hit(C.field, x, y) {return {.Field, 0}}
	if C.r_field.w > 0 && rect_hit(C.r_field, x, y) {return {.Replace_Field, 0}}
	if rect_hit(C.link, x, y) {return {.Link, 0}}
	return {.Card, 0}
}

// THE TAB STOPS, in the order Tab visits them (UI spec §18.2; Hearth batch 9c):
// the fields first (Tab between the two fields is what the card always did),
// then every button in visual order, then the chips, the actions and the link.
// A stop's rect is the control's own rect from find_card_layout, so the focus
// ring is drawn on what a click hits; `hit` is what Enter runs (find_card_hit's
// own vocabulary, so the key and the click cannot name two things).
FIND_STOP_MAX :: 6 + FIND_CHIP_MAX + 3

Find_Stop :: struct {
	hit:  Find_Hit,
	rect: Rect,
}

find_card_stops :: proc(C: Find_Card, out: ^[FIND_STOP_MAX]Find_Stop) -> (n: int) {
	if !C.shown {return}
	add :: proc(out: ^[FIND_STOP_MAX]Find_Stop, n: ^int, k: Find_Hit_Kind, r: Rect, index := 0) {
		if r.w <= 0 || r.h <= 0 || n^ >= FIND_STOP_MAX {return}
		out[n^] = {{k, index}, r}
		n^ += 1
	}
	add(out, &n, .Field, C.field)
	add(out, &n, .Replace_Field, C.r_field)
	add(out, &n, .Prev, C.prev)
	add(out, &n, .Next, C.next)
	add(out, &n, .Options, C.options)
	add(out, &n, .Close, C.close)
	for k in 0 ..< C.n_chips {
		// A chip is one stop: Enter does what its x does (turns the option off);
		// the folded chip has no x and opens the menu.
		add(out, &n, .Chip_X if C.chips[k].x.w > 0 else .Chip, C.chips[k].box, k)
	}
	add(out, &n, .Replace, C.acts[0])
	add(out, &n, .Replace_All, C.acts[1])
	add(out, &n, .Link, C.link)
	return
}

// The card's share of the editor: a press here is the card's, one pixel outside
// is the text's. Exactly the card's box -- the 3 px lift under it is decoration.
find_card_eats :: proc(C: Find_Card, x, y: f32) -> bool {
	return C.shown && rect_hit(C.card, x, y)
}

// --- the matching-lines band (§12.2) ----------------------------------------

Filter_Band_Metrics :: struct {
	h:        f32, // 40
	pad_l:    f32, // 20
	pad_r:    f32, // 10
	icon:     f32, // 16
	icon_gap: f32, // 10
	sw_w:     f32, // 32: the switch track
	sw_h:     f32, // 18
	sw_gap:   f32, // 8: track to its label
	gap:      f32, // 16: between the right-hand controls
	btn:      f32, // 28: close
	link_pad: f32, // 4: around the link's text (its hit box)
	bar:      f32, // 2: the progress hairline
	text_max: f32, // 0.4: the query's quoted part ellipsizes at this share of the band
}

Filter_Band_In :: struct {
	band:     Rect, // x, y, w: where it goes; h is ignored (m.h)
	sw_lbl_w: f32, // "Show nearby lines"
	link_w:   f32, // "Show all lines"
	progress: f32, // 0..1 while scanning; < 0 when not scanning
}

Filter_Band :: struct {
	shown:    bool,
	band:     Rect,
	icon:     Rect,
	text:     Rect, // the sentence's box (left edge = its origin)
	sw:       Rect, // the switch's hit box: track + label
	sw_track: Rect,
	sw_tx:    f32, // the switch label's origin
	link:     Rect, // "Show all lines"
	link_tx:  f32,
	close:    Rect,
	bar:      Rect, // the progress hairline (w == 0 when not scanning)
}

filter_band_layout :: proc(in_: Filter_Band_In, m: Filter_Band_Metrics) -> (B: Filter_Band) {
	B.shown = true
	b := fr(in_.band.x, in_.band.y, in_.band.w, m.h)
	B.band = b
	cy := b.y + (b.h - m.btn) * 0.5
	B.close = fr(b.x + b.w - m.pad_r - m.btn, cy, m.btn, m.btn)
	B.icon = fr(b.x + m.pad_l, b.y + (b.h - m.icon) * 0.5, m.icon, m.icon)
	tl := B.icon.x + B.icon.w + fw(m.icon_gap)
	// Narrow windows give way in this order: the switch's label, the link, the
	// switch. The close and the sentence stay (Ctrl+L, Alt+X and Esc reach the rest).
	// Level 0 keeps everything; the first level that leaves the sentence 30 % of
	// the band wins, else the last.
	for level in 0 ..= 3 {
		right := B.close.x - m.gap
		B.link, B.sw, B.sw_track, B.link_tx, B.sw_tx = {}, {}, {}, 0, -1
		if level < 2 {
			B.link_tx = fw(right - in_.link_w)
			B.link = fr(B.link_tx - m.link_pad, cy, in_.link_w + 2 * m.link_pad, m.btn)
			right = B.link.x - m.gap
		}
		if level < 3 {
			sw_w := m.sw_w + (m.sw_gap + in_.sw_lbl_w if level == 0 else 0)
			B.sw = fr(right - sw_w, cy, sw_w, m.btn)
			B.sw_track = fr(B.sw.x, b.y + (b.h - m.sw_h) * 0.5, m.sw_w, m.sw_h)
			if level == 0 {B.sw_tx = B.sw_track.x + B.sw_track.w + fw(m.sw_gap)}
			right = B.sw.x - m.gap
		}
		B.text = fr(tl, b.y, max(0, right - tl), b.h)
		if B.text.w >= b.w * 0.3 {break}
	}
	if in_.progress >= 0 {
		B.bar = fr(b.x, b.y + b.h - m.bar, b.w * clamp(in_.progress, 0, 1), m.bar)
	}
	return
}

Band_Hit :: enum u8 {
	None,
	Band, // inside, on no control
	Switch,
	Show_All,
	Close,
}

filter_band_hit :: proc(B: Filter_Band, x, y: f32) -> Band_Hit {
	if !B.shown || !rect_hit(B.band, x, y) {return .None}
	if rect_hit(B.close, x, y) {return .Close}
	if B.link.w > 0 && rect_hit(B.link, x, y) {return .Show_All}
	if B.sw.w > 0 && rect_hit(B.sw, x, y) {return .Switch}
	return .Band
}
