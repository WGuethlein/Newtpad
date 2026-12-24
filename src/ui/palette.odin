// Layer: ui -- the command palette's geometry.
//
// The same split as the menus: `program` turns its result list into plain rows
// (a heading or an item) and this places the panel, the input row, the list and
// the hint row, decides how many rows fit and where each one is. The draw, the
// hit test, the hover, the keyboard scroll and the driver's `palette.row[k]` all
// read the result. The list scrolls by whole rows, the menu's rule, with the
// palette's own heights; the thumb is the menus' (panel_scrollbar).
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

// Spec the design in device pixels.
Palette_Metrics :: struct {
	w:        f32, // 620
	top:      f32, // 64: the panel's top, from the window's
	input_h:  f32, // 48
	row_h:    f32, // 34
	head_h:   f32, // 28: 12 px caption, padding 8 10 4
	msg_h:    f32, // the empty and no-result line's row
	pad:      f32, // 6: the list's padding
	list_max: f32, // 400: the list's tallest, padding included, before it scrolls
	hint_h:   f32, // 32: 12 px caption, padding 8 16, a hairline above
	border:   f32, // 1
	edge:     f32, // 16: the panel stays this far inside a narrow window
	lane:     f32, // the scrollbar lane, inside the list, when the rows scroll
	bar_w:    f32,
	bar_in:   f32,
	thumb_min: f32,
	// A FOOTER FLYOUT (spec; the file-type list): a non-zero anchor is the
	// footer cell's hit rect, and the panel hangs above it through picker_layout
	// instead of sitting centered at `top`. `w` is then the flyout's 290 and
	// `list_max` its 330.
	anchor:   Rect,
	gap:      f32, // 6: the flyout's bottom edge above the footer
}

// Is this the anchored (flyout) form?
palette_anchored :: proc(m: Palette_Metrics) -> bool {return m.anchor.w > 0}

Palette_Row_Kind :: enum u8 {
	Item, // a result
	Heading, // "Open tabs", "Commands"...
	Message, // the empty state or "Nothing matches": one line, not a result
}

Palette_Row_Out :: struct {
	i:    int, // index into the rows given
	kind: Palette_Row_Kind,
	r:    Rect,
}

Palette_Panel :: struct {
	box:      Rect, // border included
	input:    Rect, // the input row (inside the border)
	list:     Rect, // the list region, padding included; zero height when empty
	view:     Rect, // where rows may be: inside the list padding (minus the lane)
	hint:     Rect, // the hint row; zero height when there is none
	top:      int,
	count:    int,
	last_top: int,
	rows:     []Palette_Row_Out,
	vbar:     Scrollbar,
}

palette_row_h :: proc(k: Palette_Row_Kind, m: Palette_Metrics) -> f32 {
	switch k {
	case .Item:
		return m.row_h
	case .Heading:
		return m.head_h
	case .Message:
		return m.msg_h
	}
	return m.row_h
}

// Rows that fit in `h` from `from` -- and with a Message row, its own height.
@(optimization_mode = "favor_size")
palette_rows_fitting :: #force_no_inline proc(rows: []Palette_Row_Kind, from: int, h: f32, m: Palette_Metrics) -> (count: int) {
	used := f32(0)
	for i := max(0, from); i < len(rows); i += 1 {
		ih := palette_row_h(rows[i], m)
		if used + ih > h + 0.01 {return}
		used += ih
		count += 1
	}
	return
}

// The largest `top` after which every remaining row fits.
@(optimization_mode = "favor_size")
palette_scroll_last :: #force_no_inline proc(rows: []Palette_Row_Kind, h: f32, m: Palette_Metrics) -> int {
	last := 0
	for last < len(rows) {
		if palette_rows_fitting(rows, last, h, m) >= len(rows) - last {break}
		last += 1
	}
	return last
}

// The smallest scroll move that brings display row `item` into a view of height
// `h`; a heading directly above it comes along, so a section's first row is never
// shown without its name.
palette_resolve_top :: proc(top, item: int, rows: []Palette_Row_Kind, h: f32, m: Palette_Metrics) -> int {
	if item < 0 {return clamp(top, 0, palette_scroll_last(rows, h, m))}
	t := clamp(top, 0, max(0, len(rows) - 1))
	want := item
	if item > 0 && rows[item - 1] == .Heading {want = item - 1}
	if want < t {t = want}
	for {
		n := palette_rows_fitting(rows, t, h, m)
		if n == 0 || item < t + n {break}
		t += 1
	}
	return clamp(t, 0, palette_scroll_last(rows, h, m))
}

// The list view's height for these rows in a window `work_h` tall: what the rows
// need, at most list_max, at most what the window leaves under the input row and
// over the hint row. The program's keyboard scroll resolves against this.
palette_view_h :: proc(rows: []Palette_Row_Kind, work_h: f32, has_hint: bool, m: Palette_Metrics) -> f32 {
	if len(rows) == 0 {return 0}
	m := m
	has_hint := has_hint
	m.top, has_hint = palette_short(work_h, has_hint, m)
	full := f32(0)
	for k in rows {full += palette_row_h(k, m)}
	room := work_h - m.edge - m.top - 2 * m.border - m.input_h - (m.hint_h if has_hint else 0) - 2 * m.pad
	if palette_anchored(m) {
		room = m.anchor.y - m.gap - m.edge - 2 * m.border - m.input_h - (m.hint_h if has_hint else 0) - 2 * m.pad
	}
	return max(0, min(full, m.list_max - 2 * m.pad, room))
}

// In a short window the panel makes room for three rows: first it moves up to the window's
// edge, then it does without the hint. Not a question of what is in the list, so that
// typing never moves the panel.
palette_short :: proc(work_h: f32, has_hint: bool, m: Palette_Metrics) -> (top: f32, hint: bool) {
	top, hint = m.top, has_hint
	if palette_anchored(m) {return}
	hint_h := m.hint_h if has_hint else 0
	missing := 3 * m.row_h - (work_h - m.edge - m.top - 2 * m.border - m.input_h - hint_h - 2 * m.pad)
	if missing <= 0 {return}
	top = max(min(m.edge, m.top), m.top - missing)
	hint = has_hint && missing <= m.top - top + 0.01
	return
}

@(private = "file")
pal_whole :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

// THE PRODUCER. `out` must hold len(rows) entries (only the shown ones are used).
palette_panel_layout :: proc(rows: []Palette_Row_Kind, top: int, work_w, work_h: f32, has_hint: bool, m: Palette_Metrics, out: []Palette_Row_Out) -> (P: Palette_Panel) {
	w := pal_whole(min(m.w, max(0, work_w - 2 * m.edge)))
	x := pal_whole((work_w - w) * 0.5)
	y := m.top
	has_hint := has_hint
	y, has_hint = palette_short(work_h, has_hint, m)
	y = pal_whole(y)
	// A flyout in a window too short for its note row gives the note up first:
	// the list and the query are the control, the note is commentary.
	if palette_anchored(m) && has_hint && 2 * m.border + m.input_h + m.hint_h > m.anchor.y - m.gap - m.edge {
		has_hint = false
	}
	view_h := palette_view_h(rows, work_h, has_hint, m)
	list_h := view_h + 2 * m.pad if len(rows) > 0 else 0
	hint_h := m.hint_h if has_hint else 0
	h := 2 * m.border + m.input_h + list_h + hint_h
	if palette_anchored(m) {
		PB := picker_layout(m.anchor, m.w, h, {0, 0, work_w, work_h}, m.gap, m.edge)
		x, y, w = PB.box.x, PB.box.y, PB.box.w
	}
	P.box = {x, y, w, h}
	ix := x + m.border
	iw := w - 2 * m.border
	P.input = {ix, y + m.border, iw, m.input_h}
	P.list = {ix, P.input.y + m.input_h, iw, list_h}
	P.hint = {ix, P.list.y + list_h, iw, hint_h}
	P.view = {ix + m.pad, P.list.y + m.pad, iw - 2 * m.pad, view_h}

	P.last_top = palette_scroll_last(rows, view_h, m)
	P.top = clamp(top, 0, P.last_top)
	P.count = palette_rows_fitting(rows, P.top, view_h, m)
	if P.count < len(rows) {
		cut := max(0, m.lane - m.pad)
		P.view.w -= cut
		lane_x := P.view.x + P.view.w
		P.vbar = panel_scrollbar({lane_x, P.view.y, ix + iw - lane_x, view_h}, ix + iw, P.count, len(rows), P.top, P.last_top, m.bar_w, m.bar_in, m.thumb_min)
	}
	n := min(P.count, len(out))
	ry := P.view.y
	for k in 0 ..< n {
		i := P.top + k
		rh := palette_row_h(rows[i], m)
		out[k] = {i = i, kind = rows[i], r = {P.view.x, ry, P.view.w, rh}}
		ry += rh
	}
	P.rows = out[:n]
	return
}

// The shown ITEM row at (x, y): its index into the rows given, or -1 (a heading,
// a message, the lane, the input or the hint row pick nothing).
palette_panel_row_at :: proc(P: Palette_Panel, x, y: f32) -> int {
	if P.vbar.shown && x >= P.vbar.lane.x {return -1}
	for r in P.rows {
		if r.kind != .Item {continue}
		if y >= r.r.y && y < r.r.y + r.r.h && x >= r.r.x && x < r.r.x + r.r.w {return r.i}
	}
	return -1
}

palette_panel_hit :: proc(P: Palette_Panel, x, y: f32) -> bool {
	b := P.box
	return x >= b.x && x < b.x + b.w && y >= b.y && y < b.y + b.h
}
