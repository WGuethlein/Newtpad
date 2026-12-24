// Layer: ui -- the find surface: the floating card, and what it
// shares with the filter bar (find_bar.odin).
//
// ONE SURFACE, TWO SHAPES. Find shows as the card over the top right of the editor,
// or, while lines are filtered, as the bar above them. find_card_layout and
// find_bar_layout place the same controls in the same struct (Find_Card), so every
// consumer -- the draw, the click, the hover, the pointer shape, the Tab walk, the
// driver's `layout` -- reads one set of rects and never asks which shape it is.
//
// The card FLOATS: it does not push the document down (the full-width find bar it
// replaces did, through doc_top_bar_h). So the card's box is also the one rect
// the editor gives up: a press inside it belongs to the card and a press one pixel
// outside belongs to the text (find_card_eats), and a match scrolled into view is
// scrolled clear of it (program's find_card_clear). The bar, unlike the card, is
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
// Labels of hidden texts that the bar can show at once; the others are behind "+7 more".
FIND_HIDE_MAX :: 24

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
	bar:        bool, // the filter bar's shape (find_bar.odin): `card` is the bar's box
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
	hides:      [FIND_HIDE_MAX]Find_Chip, // the bar: the hidden texts' labels, each with its x
	n_hides:    int,
	more:       Find_Chip, // ...and the label that opens the list of all (box.w == 0: all of them are here)
	row_y:      [4]f32, // each row's top: find, chips, replace, link (for the draw's centering)
	// The bar only (all zero in the card):
	close_tx:   f32, // the end button's label origin; < 0 when it shows its x alone
	close_x:    Rect, // the end button's x, inside `close`
	lines:      Rect, // the number of lines (its left edge is the text's origin)
	lines_long: bool, // there is room for the long form
	sw:         Rect, // "Show nearby lines": the switch and its label, one target
	sw_track:   Rect,
	sw_tx:      f32, // the label's origin
	sw_short:   bool, // its one word, for want of room
	show:       Rect, // "Show as text", behind the lines (w == 0: the view is the text)
	show_tx:    f32,
	progress:   Rect, // the scan's hairline (w == 0 when nothing runs)
}

@(private)
fw :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

@(private)
fr :: #force_no_inline proc(x, y, w, h: f32) -> Rect {return {fw(x), fw(y), fw(w), fw(h)}}

// Inside the search field, in either shape: the icon, the text's area and the count.
// The query keeps at least text_min to type into. A field too narrow for the icon, the
// count and that drops the icon first, then shrinks the count (the draw ellipsizes
// it), then drops the count: what you type wins.
@(optimization_mode = "favor_size")
field_inner :: proc(C: ^Find_Card, count_w: f32, m: Find_Card_Metrics) {
	f := C.field
	fend := f.x + f.w - m.field_pad
	reserve := (max(m.count_min, 0) + m.count_gap) if count_w > 0 else 0
	tl := f.x + m.field_pad
	if fend - tl - m.icon - m.icon_gap - reserve >= m.text_min {
		C.icon = fr(f.x + m.field_pad, f.y + (f.h - m.icon) * 0.5, m.icon, m.icon)
		tl = C.icon.x + C.icon.w + m.icon_gap
	}
	// The count keeps a fixed minimum so it does not jump as digits change, and
	// never takes more than 0.65 of the text area (a longer reason ellipsizes). The
	// width rounds UP, as the link's does.
	cw := f32(0)
	if count_w > 0 {
		cap_w := max(m.count_min, (fend - tl) * 0.65)
		cw = clamp(f32(int(count_w)) + 1, m.count_min, cap_w)
		room := fend - tl - m.count_gap - m.text_min
		if cw > room {cw = max(0, room)}
		if cw < m.btn {cw = 0} // too narrow to say anything
	}
	C.count = fr(fend - cw, f.y, cw, f.h)
	tr := fend - (cw + m.count_gap if cw > 0 else 0)
	C.text = fr(tl, f.y, max(0, tr - tl), f.h)
}

@(optimization_mode = "favor_size")
r_field_inner :: proc(C: ^Find_Card, m: Find_Card_Metrics) {
	g := C.r_field
	C.r_icon = fr(g.x + m.field_pad, g.y + (g.h - m.icon) * 0.5, m.icon, m.icon)
	rl := C.r_icon.x + C.r_icon.w + m.icon_gap
	C.r_text = fr(rl, g.y, max(0, g.x + g.w - m.field_pad - rl), g.h)
}

// The width of one chip per option that is on, side by side.
chips_width :: proc(in_: Find_Card_In, m: Find_Card_Metrics) -> (w: f32) {
	for k in 0 ..< in_.n_chips {w += m.chip_pad_l + in_.chip_w[k] + m.chip_gap_x + m.chip_x}
	return w + f32(max(0, in_.n_chips - 1)) * m.chip_gap
}

fold_width :: proc(in_: Find_Card_In, m: Find_Card_Metrics) -> f32 {return m.chip_pad_l * 2 + in_.fold_w}

// The chips from x on, or, folded, one chip that names how many are on and opens the
// Options menu. Returns the right edge.
@(optimization_mode = "favor_size")
chips_place :: proc(C: ^Find_Card, in_: Find_Card_In, m: Find_Card_Metrics, x, y: f32, fold: bool) -> f32 {
	if in_.n_chips <= 0 {return x}
	if fold {
		C.folded = true
		C.n_chips = 1
		b := fr(x, y, fold_width(in_, m), m.chip_h)
		C.chips[0] = {box = b, tx = b.x + fw(m.chip_pad_l)}
		return b.x + b.w
	}
	cx := x
	C.n_chips = in_.n_chips
	for k in 0 ..< in_.n_chips {
		cwk := m.chip_pad_l + in_.chip_w[k] + m.chip_gap_x + m.chip_x
		b := fr(cx, y, cwk, m.chip_h)
		C.chips[k] = {box = b, x = {b.x + b.w - fw(m.chip_x), b.y, fw(m.chip_x), b.h}, tx = b.x + fw(m.chip_pad_l)}
		cx += cwk + m.chip_gap
	}
	return cx - m.chip_gap
}

// THE PRODUCER of the card. Rows top to bottom: find (always), chips (when any option is on),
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
	field_inner(&C, in_.count_w, m)
	ry += m.row_h

	// --- chips (S2 = A: one per option that is ON) ---
	if in_.n_chips > 0 {
		C.row_y[1] = ry
		chips_place(&C, in_, m, inner_l, ry + (m.chip_row_h - m.chip_h) * 0.5, chips_width(in_, m) > iw)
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
		r_field_inner(&C, m)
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
	Switch, // the bar's "Show nearby lines"
	Show_Text, // the bar's "Show as text"
	Hide, // a hidden text's label (index): correct it
	Hide_X, // its x: show those lines again
	Hide_More,
}

Find_Hit :: struct {
	kind:  Find_Hit_Kind,
	index: int, // the chip
}

@(optimization_mode = "favor_size")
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
	for k in 0 ..< C.n_hides {
		ch := C.hides[k]
		if rect_hit(ch.x, x, y) {return {.Hide_X, k}}
		if rect_hit(ch.box, x, y) {return {.Hide, k}}
	}
	if C.more.box.w > 0 && rect_hit(C.more.box, x, y) {return {.Hide_More, 0}}
	if C.acts[0].w > 0 && rect_hit(C.acts[0], x, y) {return {.Replace, 0}}
	if C.acts[1].w > 0 && rect_hit(C.acts[1], x, y) {return {.Replace_All, 0}}
	if rect_hit(C.field, x, y) {return {.Field, 0}}
	if C.r_field.w > 0 && rect_hit(C.r_field, x, y) {return {.Replace_Field, 0}}
	if rect_hit(C.link, x, y) {return {.Link, 0}}
	if C.sw.w > 0 && rect_hit(C.sw, x, y) {return {.Switch, 0}}
	if C.show.w > 0 && rect_hit(C.show, x, y) {return {.Show_Text, 0}}
	return {.Card, 0}
}

// THE TAB STOPS, in the order Tab visits them:
// the fields first (Tab between the two fields is what the card always did),
// then every button in visual order, then the chips, the actions and the link.
// A stop's rect is the control's own rect from find_card_layout, so the focus
// ring is drawn on what a click hits; `hit` is what Enter runs (find_card_hit's
// own vocabulary, so the key and the click cannot name two things).
//
// In the bar the control that ends the filter is the last one: walking through the
// buttons never comes to it by the way.
FIND_STOP_MAX :: 6 + FIND_CHIP_MAX + 3 + FIND_HIDE_MAX + 1

Find_Stop :: struct {
	hit:  Find_Hit,
	rect: Rect,
}

@(optimization_mode = "favor_size")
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
	if C.bar {
		add(out, &n, .Replace, C.acts[0])
		add(out, &n, .Replace_All, C.acts[1])
	} else {
		add(out, &n, .Close, C.close)
	}
	for k in 0 ..< C.n_chips {
		// A chip is one stop: Enter does what its x does (turns the option off);
		// the folded chip has no x and opens the menu.
		add(out, &n, .Chip_X if C.chips[k].x.w > 0 else .Chip, C.chips[k].box, k)
	}
	for k in 0 ..< C.n_hides {add(out, &n, .Hide, C.hides[k].box, k)}
	add(out, &n, .Hide_More, C.more.box)
	if C.bar {
		add(out, &n, .Show_Text, C.show)
		add(out, &n, .Switch, C.sw)
		add(out, &n, .Close, C.close)
		return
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
