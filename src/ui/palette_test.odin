#+build-project-name !product
package ui

import "core:testing"

@(private = "file")
PM :: Palette_Metrics {
	w = 620, top = 64, input_h = 48, row_h = 34, head_h = 28, msg_h = 56, pad = 6, list_max = 400,
	hint_h = 32, border = 1, edge = 16, lane = 12, bar_w = 8, bar_in = 3, thumb_min = 24,
}

@(test)
palette_geometry_is_the_spec :: proc(t: ^testing.T) {
	rows := []Palette_Row_Kind{.Heading, .Item, .Item, .Heading, .Item}
	out: [8]Palette_Row_Out
	P := palette_panel_layout(rows, 0, 1280, 800, true, PM, out[:])
	testing.expect_value(t, P.box.w, 620)
	testing.expect_value(t, P.box.x, 330)
	testing.expect_value(t, P.box.y, 64)
	testing.expect_value(t, P.input.h, 48)
	testing.expect_value(t, P.view.y, 64 + 1 + 48 + 6)
	testing.expect_value(t, P.count, 5)
	testing.expect_value(t, P.box.h, 2 + 48 + (28 + 34 + 34 + 28 + 34) + 12 + 32)
	// Headings pick nothing; items pick themselves at their centers.
	for o in P.rows {
		got := palette_panel_row_at(P, o.r.x + o.r.w * 0.5, o.r.y + o.r.h * 0.5)
		testing.expect_value(t, got, o.i if o.kind == .Item else -1)
	}
	// Narrow: 16 px each side.
	N := palette_panel_layout(rows, 0, 400, 800, true, PM, out[:])
	testing.expect_value(t, N.box.w, 368)
	testing.expect_value(t, N.box.x, 16)
}

@(test)
palette_list_caps_at_400_then_scrolls :: proc(t: ^testing.T) {
	rows: [30]Palette_Row_Kind
	rows[0] = .Heading
	out: [30]Palette_Row_Out
	P := palette_panel_layout(rows[:], 0, 1280, 2000, true, PM, out[:])
	testing.expect(t, P.list.h <= 400, "the list is at most 400 tall")
	testing.expect(t, P.vbar.shown && P.count < 30, "and scrolls")
	// The selection's heading comes into view with it.
	top := palette_resolve_top(20, 1, rows[:], P.view.h, PM)
	testing.expect_value(t, top, 0)
	last := palette_resolve_top(0, 29, rows[:], P.view.h, PM)
	Q := palette_panel_layout(rows[:], last, 1280, 2000, true, PM, out[:])
	testing.expect_value(t, Q.rows[len(Q.rows) - 1].i, 29)
	// A short window: the panel ends 16 px above the bottom.
	S := palette_panel_layout(rows[:], 0, 1280, 300, true, PM, out[:])
	testing.expect(t, S.box.y + S.box.h <= 300 - 16 + 0.01, "the panel stays inside a short window")
}

// The smallest windows show three rows, with and without the hint, and no row leaves the
// window. A window with room is as it was.
@(test)
test_palette_short_window :: proc(t: ^testing.T) {
	rows := [?]Palette_Row_Kind{.Heading, .Item, .Item, .Item, .Item, .Item, .Item, .Item}
	for h in ([]f32{200, 240, 280, 300, 400, 800}) {
		out: [8]Palette_Row_Out
		P := palette_panel_layout(rows[:], 0, 360, h, true, PM, out[:])
		testing.expectf(t, len(P.rows) >= 3, "%v tall: %d rows", h, len(P.rows))
		testing.expectf(t, P.box.y >= PM.edge && P.box.y <= PM.top && P.box.y + P.box.h <= h - PM.edge + 1, "%v tall: the panel is at %v..%v", h, P.box.y, P.box.y + P.box.h)
		testing.expectf(t, h < 400 || P.box.y == PM.top && P.hint.h == PM.hint_h, "%v tall: a window with room moves nothing", h)
		one := palette_panel_layout(rows[:2], 0, 360, h, true, PM, out[:])
		testing.expectf(t, one.box.y == P.box.y, "%v tall: typing does not move the panel (%v, %v)", h, one.box.y, P.box.y)
	}
}
