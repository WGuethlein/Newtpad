// `odin test src/ui -collection:src=src`
//
// The point of this file is not that the arithmetic is hard. It is that this
// package is pure, so its rules can be pinned WITHOUT a device, a window or a
// font — which is the whole argument for putting geometry here rather than in
// `program`. Everything below would need a GPU and a message pump to assert one
// layer up.
package ui

import "core:testing"
import "core:unicode/utf8"

// A FIXED advance per role: 7 px a rune for a label (.Body), 6 for a chord
// (.Caption). The monospace numbers these tests were written against, kept so
// their arithmetic still reads; measure is the only route to them now.
@(private = "file")
fixed_measure :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {
	cw := f32(6) if size == .Caption else f32(7)
	return f32(utf8.rune_count_in_string(s)) * cw
}

// A PROPORTIONAL table: 'i' and 'l' are 3, 'W' and 'M' are 11, everything else
// 7 (a Caption is 6/7 of that). What a monospace producer cannot fake: "iiii" and
// "WWWW" have the same rune count and widths of 12 and 44.
@(private = "file")
prop_adv :: proc(r: rune) -> f32 {
	switch r {
	case 'i', 'l':
		return 3
	case 'W', 'M':
		return 11
	}
	return 7
}
@(private = "file")
prop_measure :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {
	w := f32(0)
	for r in s {w += prop_adv(r)}
	return w * 6 / 7 if size == .Caption else w
}

@(private = "file")
M :: Metrics {
	h        = 24,
	pad      = 8,
	gap      = 6,
	label    = .Body,
	chord    = .Caption,
	measure  = fixed_measure,
	baseline = 16,
}

@(test)
button_box_and_hit_agree :: proc(t: ^testing.T) {
	b := button_layout(100, 50, "Filter", "Ctrl+L", M)
	// 8 + 6*7 + 8 + 6 + 6*6 = 100
	testing.expect_value(t, b.w, f32(100))
	testing.expect_value(t, b.h, f32(24))

	// THE SEAM: every edge of the box the draw fills is the box the click reads.
	testing.expect(t, button_hit(b, b.x, b.y), "top-left corner is inside")
	testing.expect(t, button_hit(b, b.x + b.w - 0.5, b.y + b.h - 0.5), "bottom-right is inside")
	testing.expect(t, !button_hit(b, b.x - 0.5, b.y), "one pixel left is outside")
	testing.expect(t, !button_hit(b, b.x + b.w, b.y), "the right edge is exclusive")
	testing.expect(t, !button_hit(b, b.x, b.y - 0.5), "one pixel above is outside")
	testing.expect(t, !button_hit(b, b.x, b.y + b.h), "the bottom edge is exclusive")
}

@(test)
adjacent_buttons_cannot_both_claim_an_edge :: proc(t: ^testing.T) {
	a := button_layout(0, 0, "Aa", "", M)
	b := button_layout(a.x + a.w, 0, "ab|", "", M)
	shared := b.x
	testing.expect(t, !button_hit(a, shared, 0), "the left control does not own the shared edge")
	testing.expect(t, button_hit(b, shared, 0), "the right control does")
}

@(test)
label_and_chord_sit_inside_the_box :: proc(t: ^testing.T) {
	b := button_layout(10, 0, "Filter", "Ctrl+L", M)
	testing.expect(t, b.tx >= b.x, "label starts inside")
	end := b.cx + measure(M, b.chord, M.chord)
	testing.expect(t, end <= b.x + b.w, "chord ends inside")
	testing.expect(t, b.cx > b.tx, "chord follows the label")
	// EXACTLY one gap after the label, not merely somewhere inside the box.
	//
	// The three checks above have slack: a button sized from its own content has
	// room to spare at the chord end, and shifting cx by 6px passed all of them.
	// Found by sabotaging this producer after folding find_actions and
	// menu_bar_command onto it -- two call sites whose chord placement nothing
	// else pins, since their seam tests compare the BOX against the hit-test and
	// never ask where the text inside it went.
	testing.expect_value(t, b.cx, b.tx + measure(M, "Filter", M.label) + M.gap)
}

// PROPORTIONAL (Hearth batch 2): the width is the label's MEASURED width, not a
// rune count times an advance. Two labels of four runes each, one of narrow
// glyphs and one of wide ones, must produce boxes 32 px apart -- a producer that
// fell back to counting runes would make them equal.
@(test)
button_width_is_the_measured_width :: proc(t: ^testing.T) {
	m := M
	m.measure = prop_measure
	narrow := button_layout(0, 0, "iiii", "", m)
	wide := button_layout(0, 0, "WWWW", "", m)
	testing.expect_value(t, narrow.w, f32(8 + 12 + 8))
	testing.expect_value(t, wide.w, f32(8 + 44 + 8))
	// And the chord starts exactly one gap after the label's measured end.
	b := button_layout(0, 0, "Wi", "Ctrl+L", m)
	testing.expect_value(t, b.cx, b.tx + 14 + m.gap)
	testing.expect_value(t, b.w, f32(8 + 14 + 6) + prop_measure(nil, "Ctrl+L", .Caption) + 8)
	// A square centres the measured ink: 'W' is 11 wide in a 24 box.
	sq := button_square(0, 0, 24, "W", m)
	testing.expect_value(t, sq.tx, f32(24 - 11) * 0.5)
}

// No measure at all (a Metrics built for boxes only) measures nothing rather than
// faulting on a nil proc.
@(test)
metrics_without_measure_measure_zero :: proc(t: ^testing.T) {
	m := M
	m.measure = nil
	testing.expect_value(t, button_width("Filter", "", m), f32(16))
}

// Odin's len() on a string is BYTES. Every glyph these controls actually use is
// multi-byte UTF-8 -- the find bar's ↑ ↓ ✕, the menu's ‹ ›. Measuring in bytes
// centres a 3-byte arrow as though it were three cells, which lands it a cell
// and a half off and reads as a wonky icon rather than as bad arithmetic.
@(test)
multibyte_glyphs_measure_as_one_cell :: proc(t: ^testing.T) {
	arrow := button_square(0, 0, 24, "↑", M)
	ascii := button_square(0, 0, 24, "x", M)
	testing.expect_value(t, arrow.tx, ascii.tx)

	// And in a labelled button, where the width is what drifts.
	testing.expect_value(t, button_width("✕", "", M), button_width("x", "", M))
	testing.expect_value(t, button_width("Filter", "Ctrl+L", M), f32(100))
}

// find_actions and menu_bar_command both hand-rolled their geometry and both
// snapped every coordinate to a whole pixel, "so the glyphs land on whole pixels
// rather than sampling between texels in the alpha atlas". Folding them onto
// button_layout would have dropped that silently -- the boxes would still agree
// with their hit-tests, and the text would just go slightly soft.
@(test)
snap_rounds_every_coordinate :: proc(t: ^testing.T) {
	ms := M
	ms.snap = true
	// Fractional origin AND a fractional advance, so nothing lands whole by luck.
	ms.measure = proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {return f32(utf8.rune_count_in_string(s)) * 7.4}
	b := button_layout(10.3, 20.7, "Filter", "Ctrl+L", ms)
	whole :: proc(v: f32) -> bool {return v == f32(int(v))}
	testing.expect(t, whole(b.x) && whole(b.y), "box origin is whole")
	testing.expect(t, whole(b.w) && whole(b.h), "box size is whole")
	testing.expect(t, whole(b.tx) && whole(b.ty), "label origin is whole")
	testing.expect(t, whole(b.cx), "chord origin is whole")
	// The seam still holds after rounding: both drawn edges hit, neither
	// neighbour pixel does.
	testing.expect(t, button_hit(b, b.x, b.y), "and the snapped box still hit-tests")
	testing.expect(t, !button_hit(b, b.x - 1, b.y), "...with its left edge exclusive below")

	// Off by default, or the centring test above would be asserting rounded values.
	u := button_layout(10.3, 20.7, "Filter", "Ctrl+L", M)
	testing.expect(t, u.x == 10.3, "snap is opt-in: unset leaves the origin alone")
}

@(test)
square_centres_its_glyph :: proc(t: ^testing.T) {
	b := button_square(0, 0, 24, "x", M)
	testing.expect_value(t, b.w, f32(24))
	// Ink is one 7-wide cell in a 24 box: (24-7)/2 = 8.5 either side.
	testing.expect_value(t, b.tx, f32(8.5))
	testing.expect_value(t, b.x + b.w - (b.tx + measure(M, "x", M.label)), f32(8.5))
}

// --- pack ----------------------------------------------------------------

@(private = "file")
three :: proc() -> [3]Item {
	return [3]Item{{w = 30, drop = 1, tag = 0}, {w = 40, drop = 3, tag = 1}, {w = 50, drop = 2, tag = 2}}
}

@(test)
pack_keeps_everything_when_it_fits :: proc(t: ^testing.T) {
	it := three()
	keep: [3]bool
	// 30+40+50 + two 10 gaps = 140
	used := pack(it[:], 140, 10, keep[:])
	testing.expect_value(t, used, f32(140))
	testing.expect(t, keep[0] && keep[1] && keep[2], "exactly-fits keeps all three")
}

@(test)
pack_drops_by_priority_not_by_position :: proc(t: ^testing.T) {
	it := three()
	keep: [3]bool
	// One pixel short of fitting: the HIGHEST drop (item 1, drop=3) goes, even
	// though it is neither the widest nor the last. A positional rule would take
	// item 2.
	pack(it[:], 139, 10, keep[:])
	testing.expect(t, keep[0] && !keep[1] && keep[2], "the highest drop priority goes first")
}

@(test)
pack_drops_in_priority_order_all_the_way_down :: proc(t: ^testing.T) {
	it := three()
	keep: [3]bool
	pack(it[:], 60, 10, keep[:]) // 30+50+gap = 90 still too wide; next out is drop=2
	testing.expect(t, keep[0] && !keep[1] && !keep[2], "then the next-highest")
	pack(it[:], 10, 10, keep[:])
	testing.expect(t, !keep[0] && !keep[1] && !keep[2], "and finally everything")
}

@(test)
pack_ties_break_toward_the_later_item :: proc(t: ^testing.T) {
	it := [3]Item{{w = 30, drop = 1}, {w = 30, drop = 1}, {w = 30, drop = 1}}
	keep: [3]bool
	// All equal: a caller listing controls left-to-right gets right-to-left
	// removal, which is what the status bar wants and what it had to hand-roll.
	pack(it[:], 65, 5, keep[:])
	testing.expect(t, keep[0] && keep[1] && !keep[2], "rightmost goes first on a tie")
}

// SHAPE A (HANDOFF §4): a bounded scan must not report a confident wrong answer.
// `used` has to describe the set `keep` marks, not the set pack started with.
//
// SWEEPS EVERY WIDTH, and the first version of this test did not — it checked
// one `avail` and PASSED under the subtract-as-you-go sabotage it was written to
// catch. The reason is worth keeping: removing k of n items removes exactly k
// gaps, so subtracting `w + gap` per victim agrees with a recount at every step
// EXCEPT the last, when the final survivor leaves and there was no gap left to
// take. One sample missed it; the invariant checked across the whole range does
// not. A test aimed at a shape has to be aimed at where the shape bites.
@(test)
pack_reports_the_width_of_what_survived :: proc(t: ^testing.T) {
	it := three()
	for avail := f32(0); avail <= 160; avail += 1 {
		keep: [3]bool
		used := pack(it[:], avail, 10, keep[:])
		want := f32(0)
		seen := 0
		for k, i in keep {
			if !k {continue}
			want += it[i].w
			if seen > 0 {want += 10}
			seen += 1
		}
		if used != want {
			testing.expectf(t, false, "avail=%.0f: reported %.0f, survivors need %.0f", avail, used, want)
			return
		}
		if used > avail {
			testing.expectf(t, false, "avail=%.0f: kept %.0f, which does not fit", avail, used)
			return
		}
	}
}

@(test)
pack_survives_an_impossible_width :: proc(t: ^testing.T) {
	it := three()
	keep: [3]bool
	used := pack(it[:], 0, 10, keep[:])
	testing.expect_value(t, used, f32(0))
	for k in keep {testing.expect(t, !k, "nothing survives zero width")}
}

@(test)
pack_tolerates_a_short_keep_buffer :: proc(t: ^testing.T) {
	it := three()
	keep: [2]bool // deliberately smaller than items
	used := pack(it[:], 1000, 10, keep[:])
	// It must describe only what it could answer for, rather than indexing past
	// the caller's buffer or reporting the third item as surviving.
	testing.expect_value(t, used, f32(80)) // 30 + 40 + one gap
	testing.expect(t, keep[0] && keep[1], "both answerable items survive")
}

// --- the segmented control (the preview's column control) --------------------

@(private = "file")
seg_m :: proc() -> Metrics {
	return Metrics{h = 20, pad = 6, gap = 4, measure = fixed_measure, baseline = 14}
}

@(test)
segmented_width_counts_the_gaps_between :: proc(t: ^testing.T) {
	// Four cells have THREE gaps, not four. The off-by-one here is the whole
	// arithmetic, and it is what a caller placing from the right edge steps by.
	testing.expect_value(t, segmented_width(4, 20, 4), f32(4 * 20 + 3 * 4))
	testing.expect_value(t, segmented_width(1, 20, 4), f32(20))
	testing.expect_value(t, segmented_width(0, 20, 4), f32(0))
}

@(test)
segmented_places_from_its_right_edge :: proc(t: ^testing.T) {
	m := seg_m()
	cells: [4]Button
	s := segmented_layout(500, 100, 20, 4, []string{"a", "b", "c", "d"}, m, cells[:])
	// The strip ENDS at the x it was given -- that is what "placed from the right"
	// means, and it is the property a pane whose left edge moves depends on.
	testing.expect_value(t, s.x + s.w, f32(500))
	testing.expect_value(t, s.n, 4)
	// ...and the last cell ends there too, or the strip's box and its contents
	// disagree about where the control is.
	last := cells[3]
	testing.expect_value(t, last.x + last.w, f32(500))
	testing.expect_value(t, cells[0].x, f32(500) - s.w)
}

@(test)
segmented_cells_do_not_overlap_and_step_evenly :: proc(t: ^testing.T) {
	m := seg_m()
	cells: [4]Button
	segmented_layout(500, 100, 20, 4, []string{"a", "b", "c", "d"}, m, cells[:])
	for i in 1 ..< 4 {
		gap := cells[i].x - (cells[i - 1].x + cells[i - 1].w)
		testing.expectf(t, gap == 4, "cell %d sits one gap after the last (got %.1f)", i, gap)
	}
}

@(test)
segmented_cell_at_finds_each_cell_and_refuses_the_gaps :: proc(t: ^testing.T) {
	m := seg_m()
	cells: [4]Button
	segmented_layout(500, 100, 20, 4, []string{"a", "b", "c", "d"}, m, cells[:])
	for i in 0 ..< 4 {
		c := cells[i]
		got := segmented_cell_at(cells[:], 4, c.x + 1, c.y + 1)
		testing.expectf(t, got == i, "the point inside cell %d resolves to it (got %d)", i, got)
	}
	// A point in the gap between two cells belongs to neither. This is why the
	// STRIP has its own hit test: the hover that reveals the control must not
	// flicker as the pointer crosses these pixels.
	gapx := cells[0].x + cells[0].w + 1
	testing.expect_value(t, segmented_cell_at(cells[:], 4, gapx, cells[0].y + 1), -1)
	testing.expect_value(t, segmented_cell_at(cells[:], 4, cells[0].x - 5, cells[0].y + 1), -1)
}

@(test)
segmented_strip_hit_covers_the_gaps_its_cells_do_not :: proc(t: ^testing.T) {
	m := seg_m()
	cells: [4]Button
	s := segmented_layout(500, 100, 20, 4, []string{"a", "b", "c", "d"}, m, cells[:])
	gapx := cells[0].x + cells[0].w + 1
	testing.expect(t, segmented_hit_strip(s, gapx, s.y + 1), "the strip owns the gaps between its cells")
	testing.expect(t, !segmented_hit_strip(s, s.x - 1, s.y + 1), "and stops at its own left edge")
	testing.expect(t, !segmented_hit_strip(s, s.x + s.w, s.y + 1), "half-open on the right, like every other hit")
}

@(test)
segmented_truncates_to_the_shorter_of_labels_and_buffer :: proc(t: ^testing.T) {
	m := seg_m()
	two: [2]Button // deliberately smaller than the label list
	s := segmented_layout(500, 100, 20, 4, []string{"a", "b", "c", "d"}, m, two[:])
	// It must describe only what it could write, rather than reporting four cells
	// into a two-cell buffer -- the same contract pack keeps with a short `keep`.
	testing.expect_value(t, s.n, 2)
}

@(test)
segmented_snapped_strip_matches_its_own_cells :: proc(t: ^testing.T) {
	// THE SNAPPED PATH, which had no test until the whole-branch review said so --
	// every case above uses seg_m(), whose `snap` is false, while the product sets
	// it true. The strip's box used to be rounded independently of its cells, so
	// s.x + s.w could differ from the last cell's right edge by a pixel: the
	// background quad and the buttons it sits behind disagreeing about where the
	// control is, out of a routine whose whole job is to be the one producer.
	m := seg_m()
	m.snap = true
	// Fractional inputs on purpose: whole numbers cannot tell a rounded value from
	// an unrounded one, so an integral fixture would pass against either version.
	for right in ([]f32{500.4, 500.5, 499.6, 777.3}) {
		cells: [4]Button
		s := segmented_layout(right, 100.7, 20.3, 4.2, []string{"a", "b", "c", "d"}, m, cells[:])
		testing.expectf(t, s.x == cells[0].x, "right=%.1f: the strip starts at its first cell (%.1f vs %.1f)", right, s.x, cells[0].x)
		last := cells[3].x + cells[3].w
		testing.expectf(t, s.x + s.w == last, "right=%.1f: and ends at its last (%.1f vs %.1f)", right, s.x + s.w, last)
		// ...and everything really is on whole pixels, or the equality above is
		// satisfied by a version that snaps nothing at all.
		testing.expectf(t, s.x == f32(int(s.x)) && s.w == f32(int(s.w)), "right=%.1f: the strip is pixel-aligned (%.2f, %.2f)", right, s.x, s.w)
	}
}
