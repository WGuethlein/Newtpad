#+build-project-name !product
// `odin test src/ui -collection:src=src` -- tooltip_layout without a window: the
// box never covers its anchor, sits one gap from it, stays inside the window,
// is centered on the anchor when there is room, and goes above when the anchor is
// at the bottom (a footer cell).
package ui

import "core:testing"

@(private = "file")
TM :: Tooltip_Metrics{h = 24, pad_x = 8, gap = 6, edge = 8}

@(private = "file")
overlaps :: proc(a, b: Rect) -> bool {
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

@(test)
tooltip_below_and_centered :: proc(t: ^testing.T) {
	win := Rect{0, 0, 1280, 720}
	a := Rect{600, 6, 32, 28}
	T := tooltip_layout({win, a, 100}, TM)
	testing.expect(t, T.shown && !T.above)
	testing.expect_value(t, T.box.y, a.y + a.h + TM.gap)
	testing.expect_value(t, T.box.w, f32(116))
	testing.expect_value(t, T.box.h, f32(24))
	testing.expect_value(t, T.box.x + T.box.w * 0.5, a.x + a.w * 0.5)
	testing.expect_value(t, T.text.x, T.box.x + TM.pad_x)
	testing.expect_value(t, T.text.w, f32(100))
	testing.expect(t, !overlaps(T.box, a))
	// A fractional text width: the text's room is never less than the text.
	F := tooltip_layout({win, a, 100.4}, TM)
	testing.expect(t, F.text.w >= 100.4)
	testing.expect_value(t, F.box.w, f32(117))
}

@(test)
tooltip_stays_inside_the_window :: proc(t: ^testing.T) {
	win := Rect{0, 0, 400, 300}
	// An anchor at each side: the box is pushed in, never past the edge.
	for ax in ([]f32{0, 380}) {
		a := Rect{ax, 6, 20, 28}
		T := tooltip_layout({win, a, 200}, TM)
		testing.expect(t, T.shown)
		testing.expect(t, T.box.x >= win.x + TM.edge)
		testing.expect(t, T.box.x + T.box.w <= win.x + win.w - TM.edge)
		testing.expect(t, !overlaps(T.box, a))
	}
	// A text wider than the window: the box is the window less the edges, and
	// the text's room is what is left for the caller to ellipsize into.
	T := tooltip_layout({win, {100, 6, 60, 28}, 900}, TM)
	testing.expect(t, T.shown)
	testing.expect_value(t, T.box.w, win.w - 2 * TM.edge)
	testing.expect_value(t, T.text.w, win.w - 2 * TM.edge - 2 * TM.pad_x)
}

@(test)
tooltip_goes_above_a_footer_cell :: proc(t: ^testing.T) {
	win := Rect{0, 0, 1280, 720}
	a := Rect{1100, 695, 80, 22}
	T := tooltip_layout({win, a, 120}, TM)
	testing.expect(t, T.shown && T.above)
	testing.expect_value(t, T.box.y + T.box.h, a.y - TM.gap)
	testing.expect(t, !overlaps(T.box, a))
}

@(test)
tooltip_needs_an_anchor_a_text_and_room :: proc(t: ^testing.T) {
	win := Rect{0, 0, 1280, 720}
	testing.expect(t, !tooltip_layout({win, {}, 100}, TM).shown)
	testing.expect(t, !tooltip_layout({win, {10, 10, 20, 20}, 0}, TM).shown)
	// A window too short for the box above or below the anchor: not shown, rather
	// than drawn over the control it describes.
	short := Rect{0, 0, 300, 40}
	testing.expect(t, !tooltip_layout({short, {10, 6, 20, 28}, 100}, TM).shown)
	// A window too narrow for the padding.
	testing.expect(t, !tooltip_layout({{0, 0, 30, 300}, {4, 6, 20, 28}, 100}, TM).shown)
}
