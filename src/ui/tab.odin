// Layer: ui -- the inside of one raised-card tab: the label box,
// the 22 px close slot, the close hit area and the dirty dot.
//
// `title_bar_layout` places the cards; this places what is inside one. The draw,
// the hover (the × appears over the slot), the close click and the drag all read
// it, so "where the × is" has one answer.
package ui

// In device pixels (the caller scales spec's values).
Tab_Metrics :: struct {
	pad_l:    f32, // 12: before the label
	pad_r:    f32, // 4: after the close slot
	slot:     f32, // 22: the close slot, square
	slot_gap: f32, // 6: between the label and the slot
	close_w:  f32, // 24: the close HIT area's width (full card height)
	dot:      f32, // 7: the dirty dot
}

Tab_Parts :: struct {
	label:     Rect, // where the (fitted) label may draw
	rest:      Rect, // ...and where it may while the slot is empty: to the card's right edge
	slot:      Rect, // the drawn close slot: the × glyph, its hover fill, the dot
	close_hit: Rect, // what a click closes on: 24 wide, the card's full height
	dot:       Rect, // the dirty dot, centered in the slot
}

// A tab's natural width (spec: label + 12 + 4 + 22 + 6), clamped to [lo, hi]
// and on a whole pixel. The slot is reserved on every tab, so a tab becoming dirty
// -- or showing its × on hover -- never moves its label.
tab_natural_w :: proc(label_w: f32, m: Tab_Metrics, lo, hi: f32) -> f32 {
	w := label_w + m.pad_l + m.slot_gap + m.slot + m.pad_r
	w = f32(int(w + 0.999)) // up: a label must never lose its last pixel to rounding
	return clamp(w, lo, hi)
}

// THE ONE PRODUCER of a card's inside. Whole pixels in, whole pixels out.
tab_layout :: proc(card: Rect, m: Tab_Metrics) -> (p: Tab_Parts) {
	sx := card.x + card.w - m.pad_r - m.slot
	sy := card.y + f32(int((card.h - m.slot) * 0.5 + 0.5))
	p.slot = {sx, sy, m.slot, m.slot}
	// The hit area is wider than the slot and the full height of the card (spec: targets of at least 24 x 24), centered on the slot and kept inside the
	// card so it can never reach a neighbor or the gap beside it.
	hx := sx - f32(int((m.close_w - m.slot) * 0.5))
	hx0 := max(card.x, hx)
	hx1 := min(card.x + card.w, hx + m.close_w)
	p.close_hit = {hx0, card.y, max(0, hx1 - hx0), card.h}
	lx := card.x + m.pad_l
	p.label = {lx, card.y, max(0, sx - m.slot_gap - lx), card.h}
	p.rest = {lx, card.y, max(p.label.w, card.w - 2 * m.pad_l), card.h}
	d := m.dot
	p.dot = {sx + f32(int((m.slot - d) * 0.5)), sy + f32(int((m.slot - d) * 0.5)), d, d}
	return
}
