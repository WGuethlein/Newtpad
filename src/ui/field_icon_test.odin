#+build-project-name !product
// `odin test src/ui -collection:src=src` -- field_layout and the icon rasterizer.
package ui

import "core:math"
import "core:testing"

// Stops for "iWi" with i = 3, W = 11: 0, 3, 14, 17.
@(private = "file")
STOPS := [4]f32{0, 3, 14, 17}

@(test)
field_click_lands_on_the_nearest_stop :: proc(t: ^testing.T) {
	f := field_layout(100, 10, 200, 30, 10, 20, STOPS[:], 0)
	testing.expect_value(t, f.tx, f32(110))
	// A click exactly at each drawn caret x resolves to that stop, and the caret
	// the draw would put there is that x: drawn == clickable, per stop.
	for k in 0 ..< len(STOPS) {
		x := field_caret_x(f, k)
		testing.expectf(t, field_stop_at(f, x) == k, "a click at stop %d's x (%.1f) lands on stop %d, got %d", k, x, k, field_stop_at(f, x))
	}
	// Either half of the wide glyph: left half before it, right half after.
	testing.expect_value(t, field_stop_at(f, 110 + 3 + 5), 1)
	testing.expect_value(t, field_stop_at(f, 110 + 3 + 6), 2)
	// Past either end clamps.
	testing.expect_value(t, field_stop_at(f, 0), 0)
	testing.expect_value(t, field_stop_at(f, 1000), 3)
}

@(test)
field_scrolls_only_to_keep_the_caret_visible :: proc(t: ^testing.T) {
	long := [5]f32{0, 50, 100, 150, 200}
	// 100 wide, 10 pad: an 80 px text area. Caret at 0: no scroll.
	f0 := field_layout(0, 0, 100, 30, 10, 20, long[:], 0)
	testing.expect_value(t, f0.tx, f32(10))
	// Caret at the end (200): the text moves left until 200 sits on the right edge.
	f4 := field_layout(0, 0, 100, 30, 10, 20, long[:], 4)
	testing.expect_value(t, field_caret_x(f4, 4), f4.inner_r)
	// And the click still maps through the same origin.
	testing.expect_value(t, field_stop_at(f4, field_caret_x(f4, 3)), 3)
}

@(test)
field_selection_span_is_ordered_and_clipped :: proc(t: ^testing.T) {
	f := field_layout(100, 10, 200, 30, 10, 20, STOPS[:], 0)
	x0, x1 := field_sel_span(f, 3, 1)
	testing.expect_value(t, x0, f32(113))
	testing.expect_value(t, x1, f32(127))
	a, b := field_sel_span(f, 2, 2)
	testing.expect(t, a == b, "an empty selection has no width")
}

// --- icons ---------------------------------------------------------------

@(test)
icon_set_has_the_spec_count :: proc(t: ^testing.T) {
	// The twenty-two come first; the rest are rotations and captions.
	testing.expect_value(t, int(Icon_Id.Alert) + 1, ICON_SPEC_COUNT)
}

// Every icon at 16, 20, 24 and 28 px: coverage only inside its geometry's box
// grown by half a stroke and one pixel of edge, and some coverage at all.
@(test)
icon_coverage_stays_inside_its_bounds :: proc(t: ^testing.T) {
	for id in Icon_Id {
		for px in ([]int{16, 20, 24, 28}) {
			a := icon_raster(id, px, context.temp_allocator)
			k := f32(px) / icon_grid(id)
			lo, hi := icon_bounds(id)
			grow := icon_stroke(id, px) * 0.5 + 1
			x0, y0 := lo.x * k - grow, lo.y * k - grow
			x1, y1 := hi.x * k + grow, hi.y * k + grow
			inked := 0
			for y in 0 ..< px {
				for x in 0 ..< px {
					c := a[y * px + x]
					if c == 0 {continue}
					inked += 1
					if f32(x) + 1 < x0 || f32(x) > x1 || f32(y) + 1 < y0 || f32(y) > y1 {
						testing.expectf(t, false, "%v @%d: pixel (%d,%d) = %d is outside its box", id, px, x, y, c)
						return
					}
				}
			}
			testing.expectf(t, inked > 0, "%v @%d draws something", id, px)
		}
	}
}

// A stroke's CROSS-SECTION carries the stroke's width of ink: across the plus's
// vertical bar at its middle row, the coverage sums to 1.5 * s px (within a
// quarter pixel), and the brightest pixel is >= 0.75 -- the most a 1.5 px stroke
// centered on a whole-pixel line can give each of the two pixels it straddles.
// (The plan asked for a center pixel >= 0.9; a 1.5 px stroke centered on an
// integer grid line puts 0.75 in two pixels, by the area it covers, so 0.9 is
// not reachable at 16 px without moving the geometry. The sum is the derivable
// value.)
@(test)
icon_stroke_cross_section_carries_the_stroke :: proc(t: ^testing.T) {
	for px in ([]int{16, 20, 24, 28, 32}) {
		a := icon_raster(.Plus, px, context.temp_allocator)
		k := f32(px) / 16
		row := int(5 * k) // on the vertical bar, clear of the horizontal one
		sum := f32(0)
		peak := f32(0)
		for x in 0 ..< px {
			c := f32(a[row * px + x]) / 255
			sum += c
			peak = max(peak, c)
		}
		want := 1.5 * k
		testing.expectf(t, abs(sum - want) <= 0.25, "plus @%d: cross-section %.2f px, want %.2f", px, sum, want)
		testing.expectf(t, peak >= 0.74, "plus @%d: peak coverage %.2f", px, peak)
	}
}

// The caption glyphs draw at max(1, round(s)) px: a 10 px minimize line is one
// full pixel row thick (5.5 is a pixel center), not a smear across two.
@(test)
caption_min_is_one_crisp_pixel_row :: proc(t: ^testing.T) {
	a := icon_raster(.Caption_Min, 10, context.temp_allocator)
	for x in 1 ..< 9 {
		testing.expectf(t, a[5 * 10 + x] == 255, "row 5 is solid at x=%d (got %d)", x, a[5 * 10 + x])
		testing.expectf(t, a[4 * 10 + x] == 0 && a[6 * 10 + x] == 0, "and its neighbors are empty at x=%d", x)
	}
	testing.expect_value(t, icon_stroke(.Caption_Min, 15), f32(2)) // 150 %: round(1.5) = 2
}

@(test)
theme_icon_fills_its_left_half :: proc(t: ^testing.T) {
	a := icon_raster(.Theme, 32, context.temp_allocator)
	// Grid (5, 8) is inside the disc on the left: filled. (11, 8) on the right:
	// inside the ring but not on it, so empty.
	l := a[16 * 32 + 10]
	r := a[16 * 32 + 22]
	testing.expectf(t, l == 255, "left half filled (got %d)", l)
	testing.expectf(t, r == 0, "right half hollow (got %d)", r)
	_ = math.PI
}
