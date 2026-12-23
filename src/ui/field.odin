// Layer: ui -- a single-line text field's caret, selection and click geometry.
//
// the UI design: "Glyph x-stops (shape_run's positions) are the one source for a
// caret, a selection and a click inside a chrome text field ... One producer per
// field: field_layout." The find, replace and palette fields typed at the end of
// a string and drew their caret at `len(query) * cw` -- a byte count times a
// monospace advance, which is wrong for any proportional face and for any
// non-ASCII query on any face. The stops come DOWN as numbers (the caller asks
// the platform for them, text_x_stops); this file never measures anything.
//
// Stop k is the boundary BEFORE the k-th rune: stops[0] == 0 and the last stop is
// the text's width, so a string of n runes has n + 1 stops. The caller keeps the
// map between a stop index and its byte offset; ui only knows indices.
package ui

import "core:math"

Field :: struct {
	x, y, w, h:   f32, // the box: the hover, the I-beam cursor and the click read this
	inner_l:      f32, // the text area's left edge (box + pad)
	inner_r:      f32, // its right edge
	tx:           f32, // x of stop 0 -- left of the first glyph, after scrolling
	ty:           f32, // baseline
	stops:        []f32, // relative x of every rune boundary (caller-owned)
}

// THE ONE PRODUCER. `caret` is the stop the caret sits at; the text scrolls left
// just far enough to keep it inside the text area, and not at all while the whole
// string fits. Stateless on purpose: a scroll offset remembered across frames is
// a second piece of state for the click and the draw to disagree about.
//
// The origin is rounded to a whole pixel (the UI design: "the pen x of each run
// starts on a whole pixel"); stops keep their fractions, as the draw does.
field_layout :: proc(x, y, w, h, pad, baseline: f32, stops: []f32, caret: int) -> (f: Field) {
	f.x, f.y, f.w, f.h = x, y, w, h
	f.inner_l = x + pad
	f.inner_r = max(f.inner_l, x + w - pad)
	f.ty = y + baseline
	f.stops = stops
	scroll := f32(0)
	if len(stops) > 0 {
		k := clamp(caret, 0, len(stops) - 1)
		avail := f.inner_r - f.inner_l
		if stops[k] > avail {scroll = stops[k] - avail}
	}
	f.tx = math.floor(f.inner_l - scroll + 0.5)
	return
}

// The caret's x for stop k: the SAME number the draw puts the caret at and the
// click compares against.
field_caret_x :: proc(f: Field, k: int) -> f32 {
	if len(f.stops) == 0 {return f.tx}
	return f.tx + f.stops[clamp(k, 0, len(f.stops) - 1)]
}

// The stop a click at x lands on: the nearest boundary, so a click on the right
// half of a glyph puts the caret after it and on the left half before it. Clamped
// to the string's ends for a click past either.
field_stop_at :: proc(f: Field, mx: f32) -> int {
	n := len(f.stops)
	if n == 0 {return 0}
	best, bd := 0, max(f32)
	for k in 0 ..< n {
		d := abs(f.tx + f.stops[k] - mx)
		if d < bd {best, bd = k, d}
	}
	return best
}

// The selection between stops a and b, as an x span clipped to the text area.
// Empty (x0 == x1) when a == b.
field_sel_span :: proc(f: Field, a, b: int) -> (x0, x1: f32) {
	lo, hi := min(a, b), max(a, b)
	x0 = clamp(field_caret_x(f, lo), f.inner_l, f.inner_r)
	x1 = clamp(field_caret_x(f, hi), f.inner_l, f.inner_r)
	return
}

// The runs [k0, k1) wholly inside the text area -- what the draw shows of a
// string that has scrolled. The chrome pass has no scissor, so a glyph straddling
// either edge is left out rather than drawn over the label or the border.
field_visible :: proc(f: Field) -> (k0, k1: int) {
	n := len(f.stops)
	if n < 2 {return 0, 0}
	k0 = 0
	for k0 < n - 1 && f.tx + f.stops[k0] < f.inner_l - 0.5 {k0 += 1}
	k1 = n - 1
	for k1 > k0 && f.tx + f.stops[k1] > f.inner_r + 0.5 {k1 -= 1}
	return
}

field_hit :: proc(f: Field, mx, my: f32) -> bool {
	return mx >= f.x && mx < f.x + f.w && my >= f.y && my < f.y + f.h
}
