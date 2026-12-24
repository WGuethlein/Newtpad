#+build-project-name !product
// `odin test src/ui -collection:src=src` -- scrollbar_layout and split_layout
// without a window.
package ui

import "core:testing"

@(private = "file")
SM :: Scrollbar_Metrics{thumb = 8, inset = 3, min_thumb = 24}

@(private = "file")
PM :: Split_Metrics{min_pane = 320, hit = 8, line = 1, line_hot = 2}

@(test)
scrollbar_thumb_is_8_wide_3_from_the_edge :: proc(t: ^testing.T) {
	S := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.25, frac = 0}, SM)
	testing.expect(t, S.shown)
	testing.expect_value(t, S.thumb, Rect{989, 40, 8, 150})
	testing.expect_value(t, S.radius, f32(4))
	// The thumb is inside its lane, on both axes.
	testing.expect(t, S.thumb.x >= S.lane.x && S.thumb.x + S.thumb.w <= S.lane.x + S.lane.w)
	// At the end of the range the thumb's END meets the track's end.
	E := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.25, frac = 1}, SM)
	testing.expect_value(t, E.thumb.y + E.thumb.h, f32(640))
	// The horizontal bar: the same producer, turned.
	H := scrollbar_layout({horizontal = true, lane = {24, 686, 900, 14}, edge = 700, size = 0.5, frac = 1}, SM)
	testing.expect_value(t, H.thumb, Rect{474, 689, 450, 8})
}

// H15: with `ends`, the thumb's run stops 3 px short of both ends of the lane;
// the lane (the target) is unchanged and the drag is still the exact inverse.
@(test)
scrollbar_run_is_inset_from_the_lane_ends :: proc(t: ^testing.T) {
	SE := SM
	SE.ends = 3
	S := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.25, frac = 0}, SE)
	testing.expect_value(t, S.lane, Rect{986, 40, 14, 600})
	testing.expect_value(t, S.thumb, Rect{989, 43, 8, 148.5})
	E := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.25, frac = 1}, SE)
	testing.expect_value(t, E.thumb.y + E.thumb.h, f32(637))
	H := scrollbar_layout({horizontal = true, lane = {24, 686, 900, 14}, edge = 700, size = 0.5, frac = 1}, SE)
	testing.expect_value(t, H.thumb, Rect{474, 689, 447, 8})
	testing.expect_value(t, H.thumb.x + H.thumb.w, f32(921))
	for want in ([]f32{0, 0.5, 1}) {
		D := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.2, frac = want}, SE)
		p := D.thumb_lo + 5
		testing.expect(t, abs(scrollbar_frac_at(D, p, scrollbar_grab(D, p, 0)) - want) < 1e-5)
	}
	// The run's ends are still the lane's for the hit-test: the 3 px above the
	// thumb at the top is lane, not outside it.
	testing.expect_value(t, scrollbar_hit(S, 990, 40), Scrollbar_Part.Lane)
	// A lane with no room for the ends keeps the whole lane as its run.
	T := scrollbar_layout({lane = {0, 0, 14, 28}, edge = 14, size = 0.001, frac = 0}, SE)
	testing.expect_value(t, T.thumb_lo, f32(0))
}

@(test)
scrollbar_min_thumb_and_short_lanes :: proc(t: ^testing.T) {
	S := scrollbar_layout({lane = {0, 0, 14, 600}, edge = 14, size = 0.001, frac = 0.5}, SM)
	testing.expect_value(t, S.thumb_len, f32(24))
	// A lane shorter than the minimum: the thumb is the lane, never longer.
	T := scrollbar_layout({lane = {0, 0, 14, 10}, edge = 14, size = 0.001, frac = 0.5}, SM)
	testing.expect_value(t, T.thumb_len, f32(10))
	testing.expect_value(t, T.thumb_lo, f32(0))
	// No lane, no bar. A size out of range is clamped, not trusted.
	testing.expect(t, !scrollbar_layout({lane = {0, 0, 14, 0}, edge = 14, size = 1}, SM).shown)
	N := scrollbar_layout({lane = {0, 0, 14, 600}, edge = 14, size = -3, frac = 7}, SM)
	testing.expect_value(t, N.thumb_len, f32(24))
	testing.expect_value(t, N.thumb_lo + N.thumb_len, f32(600))
}

@(test)
scrollbar_drag_is_the_layouts_inverse :: proc(t: ^testing.T) {
	for want in ([]f32{0, 0.125, 0.5, 0.875, 1}) {
		S := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.2, frac = want}, SM)
		for grab in ([]f32{0, 7, 60, 119}) {
			// Press at `grab` inside the thumb and do not move: the fraction is unchanged.
			p := S.thumb_lo + grab
			testing.expect_value(t, scrollbar_grab(S, p, 0), grab)
			got := scrollbar_frac_at(S, p, scrollbar_grab(S, p, 0))
			testing.expect(t, abs(got - want) < 1e-5)
		}
	}
}

@(test)
scrollbar_hit_is_the_lane :: proc(t: ^testing.T) {
	S := scrollbar_layout({lane = {986, 40, 14, 600}, edge = 1000, size = 0.25, frac = 0.5}, SM)
	// Level with the thumb, anywhere across the lane (not only on its 8 px).
	testing.expect_value(t, scrollbar_hit(S, 986, S.thumb.y + 1), Scrollbar_Part.Thumb)
	testing.expect_value(t, scrollbar_hit(S, 999, S.thumb.y + 1), Scrollbar_Part.Thumb)
	testing.expect_value(t, scrollbar_hit(S, 990, 41), Scrollbar_Part.Lane)
	testing.expect_value(t, scrollbar_hit(S, 985, 300), Scrollbar_Part.None)
	testing.expect_value(t, scrollbar_hit(S, 1000, 300), Scrollbar_Part.None)
	testing.expect_value(t, scrollbar_hit(S, 990, 39), Scrollbar_Part.None)
	testing.expect_value(t, scrollbar_hit(S, 990, 640), Scrollbar_Part.None)
	// A narrowed lane (the editor's bar in Split) does not move the thumb.
	N := scrollbar_layout({lane = {986, 40, 10, 600}, edge = 1000, size = 0.25, frac = 0.5}, SM)
	testing.expect_value(t, N.thumb, S.thumb)
	testing.expect_value(t, scrollbar_hit(N, 996, 300), Scrollbar_Part.None)
}

@(test)
split_min_panes_and_the_band :: proc(t: ^testing.T) {
	area := Rect{0, 40, 1000, 600}
	S := split_layout(area, 0.5, false, PM)
	testing.expect_value(t, S.x, f32(500))
	testing.expect_value(t, S.left, Rect{0, 40, 500, 600})
	testing.expect_value(t, S.right, Rect{500, 40, 500, 600})
	testing.expect_value(t, S.line, Rect{500, 40, 1, 600})
	testing.expect_value(t, S.hit, Rect{496, 40, 8, 600})
	// Hot: 2 px, and the boundary under it does not move.
	H := split_layout(area, 0.5, true, PM)
	testing.expect_value(t, H.line, Rect{499, 40, 2, 600})
	testing.expect_value(t, H.x, S.x)
	// The line is inside the band it is grabbed by.
	testing.expect(t, H.line.x >= H.hit.x && H.line.x + H.line.w <= H.hit.x + H.hit.w)
	// 320 each side, at both ends; a window too narrow splits in the middle.
	testing.expect_value(t, split_layout(area, 0.05, false, PM).x, f32(320))
	testing.expect_value(t, split_layout(area, 0.95, false, PM).x, f32(680))
	testing.expect_value(t, split_layout({0, 40, 640, 600}, 0.2, false, PM).x, f32(320))
	testing.expect_value(t, split_layout({0, 40, 639, 600}, 0.2, false, PM).x, f32(319))
	testing.expect_value(t, split_layout({0, 40, 360, 600}, 0.9, false, PM).x, f32(180))
	testing.expect(t, !split_layout({0, 40, 0, 600}, 0.5, false, PM).shown)
	// The hit test is the band: half-open, and only inside the area's height.
	testing.expect(t, split_hit(S, 496, 41) && split_hit(S, 503, 639))
	testing.expect(t, !split_hit(S, 495, 41) && !split_hit(S, 504, 41) && !split_hit(S, 500, 39) && !split_hit(S, 500, 640))
}

@(test)
split_drag_stores_what_the_layout_shows :: proc(t: ^testing.T) {
	// A drag past the minimum stores the clamped value: the layout of the stored
	// fraction is where the drag stopped.
	for px in ([]f32{10, 320, 500, 700, 990}) {
		f := split_frac_at(px, 1000, 320, 0.15, 0.85)
		testing.expect_value(t, split_x(1000, f, 320), clamp(px, 320, 680))
	}
	testing.expect_value(t, split_frac_at(10, 400, 320, 0.15, 0.85), f32(0.5))
}
