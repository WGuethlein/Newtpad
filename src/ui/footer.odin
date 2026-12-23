// Layer: ui -- the footer's geometry (the UI design, the design's narrow rule).
//
// ONE PRODUCER for the 28 px row along the bottom of the window. `program` turns
// the document's facts into cells (a measured label width, which side, whether
// the cell shows only while the footer is revealed, whether it may drop) and this
// places them. The draw, the click, the hover, the pointer cursor, the flyout's
// anchor, the keyboard focus and the driver's `status.cell[k]` all read the
// result, so a cell is clickable exactly where it is drawn.
//
// THE RULE THAT KEEPS CELLS STILL (owner decision Q4 = A, spec: "the
// always cells do not move when they do"). The right side is laid out from the
// right edge in two passes: first every cell that shows at rest, in the order
// given, then -- only while the footer is revealed -- the cells that show on
// hover, further left. A revealed cell can therefore never sit between two rest
// cells, and nothing that was on screen before the pointer arrived moves when it
// does. The same two passes run on the left side, rightward. The rule lives here
// rather than in the caller's ordering so `odin test` holds it.
//
// THE NARROW RULE: `keep` cells (position, type, the view switch)
// never drop. Any other right cell drops once the right side would leave the
// left side less than `min_left`, and every cell after a dropped one in its
// pass drops too, so cells drop from the left end of the list and never leave a
// hole. The left side ellipsizes first: a left cell is narrowed to what is left,
// and dropped only below `min_label`.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Footer_Side :: enum u8 {
	Left,
	Right,
}

Footer_Cell_In :: struct {
	side:   Footer_Side,
	w:      f32, // the label's measured width (unused for a switch)
	segs:   []f32, // a segmented switch: each segment's label width
	reveal: bool, // shown only while the footer is revealed (hover, focus, linger)
	keep:   bool, // never drops at a narrow width
	must:   bool, // left side: has its whole width before any other cell of either side
}

// Spec the design / the design in device pixels.
Footer_Metrics :: struct {
	h:         f32, // 28: the footer row
	cell_h:    f32, // 22
	pad_l:     f32, // 10: the row's left padding
	pad_r:     f32, // 8
	cell_pad:  f32, // 8: inside a cell, each side
	gap:       f32, // 2: between cells
	seg_h:     f32, // 20: a footer segment
	seg_pad:   f32, // 10: inside a segment, each side
	seg_gap:   f32, // 2
	track_pad: f32, // 2: the segmented track around its segments
	min_left:  f32, // the room the left side keeps before a right cell drops
	min_label: f32, // a left label narrower than this drops instead of ellipsizing
}

FOOTER_SEGS_MAX :: 4

Footer_Cell_Out :: struct {
	i:       int, // index into the cells given
	box:     Rect, // what is drawn: the cell (cell_h tall) or the switch's track
	hit:     Rect, // what is clicked: the box's columns, the footer's full height
	tx:      f32, // the label's left
	label_w: f32, // the room the label may draw in (narrower than its width when ellipsized)
	segs:    [FOOTER_SEGS_MAX]Rect,
	nseg:    int,
}

Footer_Layout :: struct {
	bar:   Rect,
	cells: []Footer_Cell_Out, // left side left to right, then right side right to left
	nleft: int, // cells[:nleft] are the left side's
	// The room between the two sides: the message run (warnings, progress) and the
	// centered notice draw in it and nowhere else.
	free:  Rect,
}

@(private = "file")
ceil_px :: proc(v: f32) -> f32 {
	i := f32(int(v))
	return i if i >= v else i + 1
}

// A cell's natural width, rounded up to a whole pixel so every placement is.
footer_cell_w :: proc(c: Footer_Cell_In, m: Footer_Metrics) -> f32 {
	if len(c.segs) == 0 {return ceil_px(2 * m.cell_pad + c.w)}
	n := min(len(c.segs), FOOTER_SEGS_MAX)
	w := 2 * m.track_pad + f32(n - 1) * m.seg_gap
	for k in 0 ..< n {w += ceil_px(2 * m.seg_pad + c.segs[k])}
	return ceil_px(w)
}

@(private = "file")
place :: proc(c: Footer_Cell_In, i: int, x, w: f32, bar: Rect, m: Footer_Metrics) -> (o: Footer_Cell_Out) {
	o.i = i
	o.hit = {x, bar.y, w, bar.h}
	if len(c.segs) == 0 {
		o.box = {x, bar.y + f32(int((bar.h - m.cell_h) * 0.5)), w, m.cell_h}
		o.tx = x + m.cell_pad
		o.label_w = max(0, w - 2 * m.cell_pad)
		return
	}
	th := m.seg_h + 2 * m.track_pad
	o.box = {x, bar.y + f32(int((bar.h - th) * 0.5)), w, th}
	o.nseg = min(len(c.segs), FOOTER_SEGS_MAX)
	sx := x + m.track_pad
	for k in 0 ..< o.nseg {
		sw := ceil_px(2 * m.seg_pad + c.segs[k])
		o.segs[k] = {sx, o.box.y + m.track_pad, sw, m.seg_h}
		sx += sw + m.seg_gap
	}
	o.tx = x
	o.label_w = w
	return
}

// THE PRODUCER. `out` must hold len(cells) entries.
footer_layout :: proc(cells: []Footer_Cell_In, bar: Rect, revealed: bool, m: Footer_Metrics, out: []Footer_Cell_Out) -> (L: Footer_Layout) {
	L.bar = bar
	n := 0

	// The left side's natural need, for the right side's budget. TWO floors: the
	// rest pass is measured against the left side's REST cells only, so whether a
	// rest cell survives cannot depend on the reveal -- a revealed left cell that
	// raised the floor would drop a rest cell on the right as the pointer arrived,
	// which is the jump this producer exists to prevent.
	left_rest, left_all := f32(0), f32(0)
	for c in cells {
		if c.side != .Left {continue}
		if !c.reveal {left_rest += footer_cell_w(c, m) + m.gap}
		left_all += footer_cell_w(c, m) + m.gap
	}
	// A `must` cell has its whole width before anything else, on either side: it is a
	// warning, and what it says stands nowhere else.
	must := f32(0)
	for c in cells {if c.side == .Left && c.must {must += footer_cell_w(c, m) + m.gap}}
	floor_rest := bar.x + m.pad_l + max(min(left_rest, m.min_left), must)
	floor_all := bar.x + m.pad_l + max(min(left_all, m.min_left), must)

	// ---- the right side, from the right edge: rest cells, then revealed ones ----
	right_tmp := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
	nr := 0
	rx := bar.x + bar.w - m.pad_r
	for pass in 0 ..< 2 {
		if pass == 1 && !revealed {break}
		dropped := false
		for c, i in cells {
			if c.side != .Right || c.reveal != (pass == 1) {continue}
			w := footer_cell_w(c, m)
			x := rx - w
			// A keep cell gives way only when it would leave the bar: below ~360 px
			// position + type + a three-segment switch do not fit in one row, and a
			// cell drawn off the window is worse than one reached from a menu.
			left_floor := floor_rest if pass == 0 else floor_all
			gone := x < bar.x + m.pad_l + must if c.keep else (dropped || x - m.gap < left_floor)
			if gone {
				dropped = true
				continue
			}
			right_tmp[nr] = place(c, i, x, w, bar, m)
			nr += 1
			rx = x - m.gap
		}
	}
	right_edge := rx // the left side ends a gap before this

	// ---- the left side, from the left edge: rest cells, then revealed ones ----
	lx := bar.x + m.pad_l
	for pass in 0 ..< 2 {
		if pass == 1 && !revealed {break}
		dropped := false
		for c, i in cells {
			if c.side != .Left || c.reveal != (pass == 1) {continue}
			if dropped {continue}
			w := footer_cell_w(c, m)
			room := right_edge - lx
			if w > room {
				// Ellipsize first: the label gets what is left.
				if room - 2 * m.cell_pad < m.min_label {
					dropped = true
					continue
				}
				w = f32(int(room))
			}
			if n >= len(out) {break}
			out[n] = place(c, i, lx, w, bar, m)
			n += 1
			lx += w + m.gap
		}
	}
	L.nleft = n
	for k in 0 ..< nr {
		if n >= len(out) {break}
		out[n] = right_tmp[k]
		n += 1
	}
	L.cells = out[:n]
	L.free = {lx, bar.y, max(0, right_edge - lx), bar.h}
	return
}

// The cell whose hit rect holds (x, y): its index into the cells GIVEN, or -1.
footer_cell_at :: proc(L: Footer_Layout, x, y: f32) -> (cell: int, out_k: int) {
	for o, k in L.cells {
		if rect_hit(o.hit, x, y) {return o.i, k}
	}
	return -1, -1
}

// The segment of a switch cell at x, or -1.
footer_seg_at :: proc(o: Footer_Cell_Out, x, y: f32) -> int {
	for k in 0 ..< o.nseg {
		s := o.segs[k]
		if x >= s.x && x < s.x + s.w && y >= o.hit.y && y < o.hit.y + o.hit.h {return k}
	}
	return -1
}
