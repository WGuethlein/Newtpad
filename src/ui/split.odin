// Layer: ui -- the Split view's divider (UI spec §9.4; Hearth batch 9c).
//
// ONE PRODUCER: split_layout returns both panes, the divider's line and its hit
// band. The draw (the line), the press and the pointer shape (the band), the
// wrap width and every pane boundary (split_x, which split_layout itself calls)
// read it, so the line that is drawn is the line that is grabbed.
//
// Pure arithmetic over f32 in device pixels: the caller scales the metrics.
package ui

Split_Metrics :: struct {
	min_pane: f32, // 320: neither pane gets narrower
	hit:      f32, // 8: the grab band, centered on the boundary
	line:     f32, // 1: the line at rest
	line_hot: f32, // 2: hovered or dragged
}

// The boundary's x for a window `w` wide: the fraction, kept `min_pane` from
// each side, on a whole pixel. A window too narrow for two minimum panes splits
// down the middle (the user asked for a split and must see one).
split_x :: proc(w, frac, min_pane: f32) -> f32 {
	if w < min_pane * 2 {return f32(int(w * 0.5))}
	return f32(int(clamp(w * frac, min_pane, w - min_pane)))
}

Split :: struct {
	shown: bool,
	x:     f32, // the boundary: the left pane ends here, the right one starts
	left:  Rect,
	right: Rect,
	line:  Rect, // what is drawn
	hit:   Rect, // what is grabbed, and where the pointer is the resize arrow
}

// THE PRODUCER. `area` is the content box both panes share (x is 0 in the
// product; the boundary is measured from area.x). `hot`: hovered or dragged.
split_layout :: proc(area: Rect, frac: f32, hot: bool, m: Split_Metrics) -> (S: Split) {
	if area.w <= 0 {return}
	S.shown = true
	S.x = area.x + split_x(area.w, frac, m.min_pane)
	h := max(0, area.h)
	S.left = {area.x, area.y, S.x - area.x, h}
	S.right = {S.x, area.y, area.x + area.w - S.x, h}
	// Whole pixels. The line grows to the LEFT when hot (1 px sits on the right
	// pane's first column; the second takes the left pane's last), so the pane
	// boundary does not move under it.
	lw := max(1, f32(int((m.line_hot if hot else m.line) + 0.5)))
	l1 := max(1, f32(int(m.line + 0.5)))
	S.line = {S.x + l1 - lw, area.y, lw, h}
	hx, hw := split_band(S.x, m)
	S.hit = {hx, area.y, hw, h}
	return
}

// The hit band's left edge and width for a boundary at `x`. split_layout's own
// arithmetic, exported because the editor's scrollbar lane stops where the
// band starts (program's editor_scrollbar_hit_x) and must not restate it.
split_band :: proc(x: f32, m: Split_Metrics) -> (lo, w: f32) {
	w = max(1, f32(int(m.hit + 0.5)))
	return x - f32(int(w * 0.5)), w
}

split_hit :: proc(S: Split, x, y: f32) -> bool {return S.shown && rect_hit(S.hit, x, y)}

// The fraction a drag to window x `px` stores: clamped in PIXELS first, through
// split_x's own rule, then converted and kept inside [lo, hi] (the bound on a
// value read off disk). Clamping only the fraction would let a drag store a
// value the layout then ignores.
split_frac_at :: proc(px, w, min_pane, lo, hi: f32) -> f32 {
	x := f32(int(w * 0.5))
	if w >= min_pane * 2 {x = clamp(px, min_pane, w - min_pane)}
	return clamp(x / max(1, w), lo, hi)
}
