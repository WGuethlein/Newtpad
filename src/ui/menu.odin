// Layer: ui -- a menu panel's geometry: the bar's
// dropdowns, their submenus, the ☰ root and every context menu.
//
// ONE PRODUCER for every panel in an open menu chain. `program` turns its item
// tables into plain rows (kind, measured label and hint widths, has-icon,
// has-submenu) and says where the panel hangs; this places the panel, keeps it
// inside the work area, decides how many rows fit and where each one is. The
// draw, the hit test, the hover, the keyboard scroll, the submenu's anchor and
// the driver's `menu.item[k]` all read the result, so a row is clickable exactly
// where it is drawn.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Menu_Row_Kind :: enum u8 {
	Item, // a command row, a submenu row, or a disabled row
	Separator, // 1 px rule with its margins
	Heading, // a muted group heading ("Reopen with")
	Label, // a full-height row of text that is not a command (the filter's search box)
}

// One row as program measured it.
Menu_Row_In :: struct {
	kind:    Menu_Row_Kind,
	label_w: f32, // the label's measured width
	hint_w:  f32, // the key hint or the disabled reason, whichever the row shows
	has_sub: bool, // draws a chevron and opens a submenu
}

// Spec the design / the design in device pixels.
Menu_Metrics :: struct {
	row_h:    f32, // 30
	sep_h:    f32, // 11: 5 above, 1 px, 5 below
	head_h:   f32, // 28: a heading, padding 8 10 4 around 16 px of caption
	border:   f32, // 1
	pad:      f32, // 6: inside the border, around the rows
	row_pl:   f32, // 8: row padding left
	row_pr:   f32, // 10: row padding right
	icon:     f32, // 16: the icon column, present on every row so labels align
	icon_gap: f32, // 10
	hint_gap: f32, // 28: label to key hint
	sub_w:    f32, // 28: 16 + a 12 px chevron, when any row has a submenu
	min_w:    f32, // 220
	max_w:    f32, // 480
	edge:     f32, // 8: a panel stays this far inside the work area
	drop_gap: f32, // 4: a bar menu's top below its title
	drop_dx:  f32, // -2: a bar menu's left from its title's left
	sub_gap:  f32, // 4: a submenu's content from its parent row's edge
	sub_keep: f32, // 96: what a submenu hung over its parent leaves of the parent row, or it drops (0 = never)
	lane:     f32, // the scrollbar lane, inside the panel, when the rows scroll
	bar_w:    f32, // 8: the drawn thumb
	bar_in:   f32, // 3: thumb inset from the panel's right edge
	thumb_min: f32, // the shortest thumb
}

Menu_Anchor :: enum u8 {
	Below, // under a menu title or ☰: `anchor` is the title's rect
	Point, // a context menu: `anchor.x, anchor.y` is the pointer (or the caret)
	Side, // a submenu: `anchor` is the parent row's rect
	// A footer flyout: `anchor` is the footer cell's hit rect, and the
	// box comes from picker_layout -- bottom `gap` above the footer, right edge on
	// the cell's, slid to stay inside, cut to the room above.
	Above,
}

Menu_Panel_In :: struct {
	rows:     []Menu_Row_In,
	anchor:   Rect,
	kind:     Menu_Anchor,
	work:     Rect, // the panel stays `edge` inside this (the window's client area)
	top:      int, // first row shown, when the rows scroll
	// A cap on the rows' height before the work area's (0 = none). The column
	// filter generates a row per value and asks for twelve rows' worth.
	cap_h:    f32,
	// When kind == .Below and there is more room above the anchor than below,
	// may the panel open upward? A bar menu may not (its title is at the top).
	no_flip_up: bool,
	// .Above only: the flyout's width (spec's 290), and its gap above the
	// footer (6). 0 width = the rows' natural width.
	fixed_w:  f32,
	gap:      f32,
}

Menu_Row_Out :: struct {
	i:    int, // index into the rows given
	kind: Menu_Row_Kind,
	r:    Rect, // the row's box: the hover fill, the hit test, the text's band
}

// A list panel's scrollbar (a menu's, the palette's), from THE scrollbar
// producer: the lane is the column at the rows' right that no row claims, the
// thumb is inset from the panel's inner right edge, its length is rows shown
// over rows and its place is `top` over the last top. scrollbar_hit,
// scrollbar_grab and scrollbar_frac_at then work on it as on the editor's bar.
panel_scrollbar :: proc(lane: Rect, edge: f32, shown, total, top, last_top: int, bar_w, bar_in, thumb_min: f32) -> Scrollbar {
	span := max(1, last_top)
	return scrollbar_layout(
		{lane = lane, edge = edge, size = f32(shown) / f32(max(1, total)), frac = f32(clamp(top, 0, span)) / f32(span)},
		{thumb = bar_w, inset = bar_in, min_thumb = thumb_min},
	)
}

Menu_Panel :: struct {
	box:       Rect, // the panel, border included: the lift, border and fill draw this
	view:      Rect, // where rows may be: inside border and padding (minus the lane)
	top:       int,
	count:     int, // rows shown, from `top`
	last_top:  int, // the largest `top` that still fills the view (menu_scroll_last)
	rows:      []Menu_Row_Out, // the shown rows; the caller's buffer
	// Columns, absolute x.
	icon_x:    f32, // the 16 px icon box's left
	label_x:   f32,
	hint_r:    f32, // the key hint's RIGHT edge (right-aligned)
	chev_x:    f32, // the 12 px chevron's left; 0 when no row has a submenu
	label_max: f32, // the widest a label may draw before it must be elided (no hint)
	vbar:      Scrollbar, // shown when the rows scroll; its lane is no row's
	flip_x:    bool, // a context menu or submenu opened to the left of its anchor
	flip_y:    bool, // it opened upward
	drop:      bool, // a submenu with room on neither side: under its parent row (over it with flip_y)
}

menu_row_h :: proc(k: Menu_Row_Kind, m: Menu_Metrics) -> f32 {
	switch k {
	case .Item, .Label:
		return m.row_h
	case .Separator:
		return m.sep_h
	case .Heading:
		return m.head_h
	}
	return m.row_h
}

// The panel's width for these rows: the padding, the icon column, the
// widest label, the hint gap, the widest hint, the submenu column when any row has
// one, clamped to [min_w, min(max_w, work - 2 * edge)].
menu_panel_width :: proc(rows: []Menu_Row_In, m: Menu_Metrics, work_w: f32) -> f32 {
	label, hint := f32(0), f32(0)
	any_sub := false
	for r in rows {
		switch r.kind {
		case .Item:
			label = max(label, r.label_w)
			hint = max(hint, r.hint_w)
			if r.has_sub {any_sub = true}
		case .Label, .Heading:
			// No icon column, no hint: the text spans the row from the icon's edge.
			label = max(label, r.label_w - m.icon - m.icon_gap)
		case .Separator:
		}
	}
	w := 2 * m.border + 2 * m.pad + m.row_pl + m.icon + m.icon_gap + label + m.row_pr
	w += m.hint_gap + hint
	if any_sub {w += m.sub_w}
	w = f32(int(w + 0.999))
	hi := min(m.max_w, work_w - 2 * m.edge)
	return max(min(w, hi), min(m.min_w, hi))
}

// Rows that fit in `h` from `from`.
@(optimization_mode = "favor_size")
menu_rows_fitting :: #force_no_inline proc(rows: []Menu_Row_In, from: int, h: f32, m: Menu_Metrics) -> (count: int) {
	used := f32(0)
	for i := max(0, from); i < len(rows); i += 1 {
		ih := menu_row_h(rows[i].kind, m)
		if used + ih > h + 0.01 {return}
		used += ih
		count += 1
	}
	return
}

// The largest `top` after which every remaining row fits. ONE definition for the
// wheel, the thumb and the drag (rows are not one height, so `n - rows` is wrong).
menu_scroll_last :: proc(rows: []Menu_Row_In, h: f32, m: Menu_Metrics) -> int {
	last := 0
	for last < len(rows) {
		if menu_rows_fitting(rows, last, h, m) >= len(rows) - last {break}
		last += 1
	}
	return last
}

// The smallest scroll move that brings row `item` into view of height `h`.
menu_resolve_top :: proc(top, item: int, rows: []Menu_Row_In, h: f32, m: Menu_Metrics) -> int {
	if item < 0 {return top}
	t := clamp(top, 0, max(0, len(rows) - 1))
	if item < t {t = item}
	for {
		n := menu_rows_fitting(rows, t, h, m)
		if n == 0 || item < t + n {break}
		t += 1
	}
	return clamp(t, 0, menu_scroll_last(rows, h, m))
}

@(private = "file")
whole :: proc(v: f32) -> f32 {return f32(int(v + 0.5)) if v >= 0 else -f32(int(-v + 0.5))}

// THE PRODUCER. `out` must hold len(in_.rows) entries (only the shown ones are used).
menu_panel_layout :: proc(in_: Menu_Panel_In, m: Menu_Metrics, out: []Menu_Row_Out) -> (P: Menu_Panel) {
	rows := in_.rows
	wk := in_.work
	lo_x, hi_x := wk.x + m.edge, wk.x + wk.w - m.edge
	lo_y, hi_y := wk.y + m.edge, wk.y + wk.h - m.edge

	w := menu_panel_width(rows, m, wk.w)
	if in_.kind == .Above && in_.fixed_w > 0 {w = max(w, in_.fixed_w)}
	chrome := 2 * (m.border + m.pad)
	full := f32(0)
	for r in rows {full += menu_row_h(r.kind, m)}
	content := full
	if in_.cap_h > 0 {content = min(content, in_.cap_h)}

	// ---- vertical: where it opens, and how tall it may be ----
	x, y: f32
	a := in_.anchor
	h := content + chrome
	switch in_.kind {
	case .Below:
		y = a.y + a.h + m.drop_gap
		below := hi_y - y
		above := a.y - m.drop_gap - lo_y
		if h > below && above > below && !in_.no_flip_up {
			h = min(h, above)
			y = a.y - m.drop_gap - h
			P.flip_y = true
		} else {
			h = min(h, max(menu_row_h(.Item, m) + chrome, below))
		}
	case .Point:
		y = a.y
		below := hi_y - y
		above := y - lo_y
		if h > below && above > below {
			h = min(h, above)
			y = a.y - h
			P.flip_y = true
		} else if h > below {
			h = min(h, max(menu_row_h(.Item, m) + chrome, below))
		}
	case .Side:
		// Beside the row, or -- with room on neither side -- over the parent, or
		// under the row: the horizontal answer first, the vertical one needs it.
		x = a.x + a.w + m.sub_gap - m.pad - m.border
		if x + w > hi_x {
			x = a.x - m.sub_gap + m.pad + m.border - w
			P.flip_x = true
			// Room on neither side (a narrow window): hang it from the window's
			// right edge, over the parent's right part, so the parent's labels --
			// at its left -- stay readable. Flipped and clamped left, it would
			// cover the parent whole.
			if x < lo_x {
				x = hi_x - w
				P.flip_x = false
				// ...unless that leaves less than `sub_keep` of the parent row
				// showing. The third level under ☰ at 480 px did: the parent panel
				// is itself hung from the right edge, so its submenu lay over all of
				// it but the icon column, the row it hangs from included. It DROPS
				// then: under the parent row (over it when there is more room
				// there), indented by the icon column, so the row it belongs to
				// stays in view with its label.
				if m.sub_keep > 0 && x - a.x < m.sub_keep {
					P.drop = true
					x = clamp(a.x + m.icon + m.icon_gap - m.border - m.pad, lo_x, max(lo_x, hi_x - w))
				}
			}
		}
		if P.drop {
			below := hi_y - (a.y + a.h)
			above := a.y - lo_y
			if h <= below || below >= above {
				y = a.y + a.h
				h = min(h, below)
			} else {
				h = min(h, above)
				y = a.y - h
				P.flip_y = true
			}
			break
		}
		// The first sub row lines up with the parent row: the panel starts its
		// border and padding above it. Slid up (not flipped) to stay inside.
		y = a.y - m.pad - m.border
		h = min(h, hi_y - lo_y)
		if y + h > hi_y {y = hi_y - h}
	case .Above:
		// Not floored at one row: a flyout taller than the room above the footer is
		// cut, and one row's minimum would push it down over its own cell.
		PB := picker_layout(a, w, h, wk, in_.gap, m.edge)
		x, y, w, h = PB.box.x, PB.box.y, PB.box.w, PB.box.h
		P.flip_x = PB.slid
	}
	if y < lo_y && in_.kind != .Below && in_.kind != .Above {y = lo_y}
	if in_.kind != .Above {
		h = max(h, min(menu_row_h(.Item, m) + chrome, hi_y - lo_y))
	}
	// (A dropped submenu with less than one row's room on both sides: inside the
	// work area first, over its parent row if it must.)
	if P.drop && y + h > hi_y {y = max(lo_y, hi_y - h)}

	// ---- horizontal ----
	switch in_.kind {
	case .Below:
		// A bar menu SLIDES left at the right edge: flipped, it would hang off the
		// left of its title and belong to the title beside it.
		x = a.x + m.drop_dx
		if x + w > hi_x {x = hi_x - w}
	case .Point:
		x = a.x
		if x + w > hi_x {x = a.x - w;P.flip_x = true}
	case .Side: // placed with its height, above (spec: left = row right + 4 - 6)
	case .Above: // placed with its height, above
	}
	if x + w > hi_x {x = hi_x - w}
	if x < lo_x {x = lo_x}
	x, y, w, h = whole(x), whole(y), whole(w), whole(h)
	P.box = {x, y, w, h}

	// ---- the rows ----
	view_h := h - chrome
	P.view = {x + m.border + m.pad, y + m.border + m.pad, w - chrome, view_h}
	P.last_top = menu_scroll_last(rows, view_h, m)
	P.top = clamp(in_.top, 0, P.last_top)
	P.count = menu_rows_fitting(rows, P.top, view_h, m)
	scrolls := P.count < len(rows)
	if scrolls {
		// The lane takes the right padding and as much of the rows as it needs.
		cut := max(0, m.lane - m.pad)
		P.view.w -= cut
		lane_x := P.view.x + P.view.w
		inner_r := x + w - m.border
		P.vbar = panel_scrollbar({lane_x, P.view.y, inner_r - lane_x, view_h}, inner_r, P.count, len(rows), P.top, P.last_top, m.bar_w, m.bar_in, m.thumb_min)
	}
	n := min(P.count, len(out))
	ry := P.view.y
	for k in 0 ..< n {
		i := P.top + k
		rh := menu_row_h(rows[i].kind, m)
		out[k] = {i = i, kind = rows[i].kind, r = {P.view.x, ry, P.view.w, rh}}
		ry += rh
	}
	P.rows = out[:n]

	P.icon_x = P.view.x + m.row_pl
	P.label_x = P.icon_x + m.icon + m.icon_gap
	any_sub := false
	for r in rows {if r.kind == .Item && r.has_sub {any_sub = true;break}}
	right := P.view.x + P.view.w - m.row_pr
	if any_sub {
		// [hint | 16 | chevron 12]: the chevron's box ends at the row's padding.
		P.chev_x = right - m.sub_w * (12.0 / 28.0)
		P.hint_r = right - m.sub_w
	} else {
		P.hint_r = right
	}
	P.label_max = max(0, P.hint_r - P.label_x)
	return
}

// The shown row at (x, y): its index into the rows given, or -1. Not the lane.
menu_panel_row_at :: proc(P: Menu_Panel, x, y: f32) -> int {
	if x < P.box.x || x >= P.box.x + P.box.w || y < P.box.y || y >= P.box.y + P.box.h {return -1}
	if P.vbar.shown && x >= P.vbar.lane.x {return -1}
	for r in P.rows {
		if y >= r.r.y && y < r.r.y + r.r.h && x >= r.r.x && x < r.r.x + r.r.w {return r.i}
	}
	return -1
}

// Is (x, y) anywhere on the panel (its border included)?
menu_panel_hit :: proc(P: Menu_Panel, x, y: f32) -> bool {
	return x >= P.box.x && x < P.box.x + P.box.w && y >= P.box.y && y < P.box.y + P.box.h
}

// The shown row rect for row `i`, or ok=false when it is scrolled out.
menu_panel_row_rect :: proc(P: Menu_Panel, i: int) -> (r: Rect, ok: bool) {
	for o in P.rows {if o.i == i {return o.r, true}}
	return {}, false
}

// Is `p` inside the triangle (a, b, c)? For the submenu's safe triangle: the
// pointer leaving its parent row toward the submenu crosses other rows of the
// parent, and a hover there must not swap the submenu out from under it.
point_in_triangle :: proc(p, a, b, c: [2]f32) -> bool {
	cross :: proc(o, u, v: [2]f32) -> f32 {return (u.x - o.x) * (v.y - o.y) - (u.y - o.y) * (v.x - o.x)}
	d1 := cross(p, a, b)
	d2 := cross(p, b, c)
	d3 := cross(p, c, a)
	neg := d1 < 0 || d2 < 0 || d3 < 0
	pos := d1 > 0 || d2 > 0 || d3 > 0
	return !(neg && pos)
}
