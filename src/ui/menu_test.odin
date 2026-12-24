#+build-project-name !product
// `odin test src/ui -collection:src=src` -- menu_panel_layout without a window:
// the width rule, placement and flips, the work-area margin, scrolling, and that
// the rows it hands out are the rows menu_panel_row_at answers for.
package ui

import "core:fmt"
import "core:testing"

@(private = "file")
MMX :: Menu_Metrics {
	row_h = 30, sep_h = 11, head_h = 28, border = 1, pad = 6, row_pl = 8, row_pr = 10,
	icon = 16, icon_gap = 10, hint_gap = 28, sub_w = 28, min_w = 220, max_w = 480,
	edge = 8, drop_gap = 4, drop_dx = -2, sub_gap = 4, sub_keep = 96, lane = 12, bar_w = 8, bar_in = 3, thumb_min = 15,
}

@(private = "file")
rows_of :: proc(n_items, sep_every: int, sub := false) -> []Menu_Row_In {
	out := make([dynamic]Menu_Row_In, context.temp_allocator)
	for i in 0 ..< n_items {
		if sep_every > 0 && i > 0 && i % sep_every == 0 {append(&out, Menu_Row_In{kind = .Separator})}
		append(&out, Menu_Row_In{kind = .Item, label_w = 60 + f32(i % 5) * 9, hint_w = 40 if i % 2 == 0 else 0, has_sub = sub && i == 1})
	}
	return out[:]
}

// Every invariant one panel must hold.
@(private = "file")
check_panel :: proc(t: ^testing.T, P: Menu_Panel, in_: Menu_Panel_In, where_: string) {
	m := MMX
	wk := in_.work
	inside := P.box.x >= wk.x + m.edge - 0.5 && P.box.y >= wk.y + m.edge - 0.5 &&
		P.box.x + P.box.w <= wk.x + wk.w - m.edge + 0.5 && P.box.y + P.box.h <= wk.y + wk.h - m.edge + 0.5
	testing.expectf(t, inside, "%s: the panel %v leaves the work area %v (edge %v)", where_, P.box, wk, m.edge)
	// Whole pixels.
	for v in ([]f32{P.box.x, P.box.y, P.box.w, P.box.h}) {
		testing.expectf(t, v == f32(int(v)), "%s: panel edge %v is not on a whole pixel", where_, v)
	}
	// Each shown row answers for itself at its middle, a separator for nothing,
	// and the rows stack without gaps inside the view.
	y := P.view.y
	for o in P.rows {
		testing.expectf(t, o.r.y == y, "%s: row %d at %v, want %v (no gaps)", where_, o.i, o.r.y, y)
		y += o.r.h
		got := menu_panel_row_at(P, o.r.x + o.r.w * 0.5, o.r.y + o.r.h * 0.5)
		testing.expectf(t, got == o.i, "%s: row %d hit-tests as %d at its middle", where_, o.i, got)
		testing.expectf(t, o.r.y + o.r.h <= P.view.y + P.view.h + 0.01, "%s: row %d runs below the view", where_, o.i)
	}
	if P.count < len(in_.rows) {
		testing.expectf(t, P.vbar.shown, "%s: %d of %d rows shown and no scrollbar", where_, P.count, len(in_.rows))
		lx := P.vbar.lane.x + 1
		for o in P.rows {
			testing.expectf(t, menu_panel_row_at(P, lx, o.r.y + 1) == -1, "%s: the scrollbar lane hit-tests as row %d", where_, o.i)
		}
	}
}

// A scrolling panel's bar is THE scrollbar producer's: its lane is the column
// no row claims, up to the panel's inner edge; the thumb is inside the lane;
// at the last top its far end is on the track's end; and scrollbar_frac_at
// gives back the top it was laid out for (press it, hold still, nothing moves).
@(test)
menu_panel_bar_is_the_scrollbar_producers :: proc(t: ^testing.T) {
	m := MMX
	rows := rows_of(40, 5)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	in_ := Menu_Panel_In{rows = rows, anchor = {60, 7, 40, 26}, kind = .Below, work = {0, 0, 640, 300}, no_flip_up = true}
	P0 := menu_panel_layout(in_, m, out)
	testing.expect(t, P0.vbar.shown && P0.last_top > 0, "precondition: the panel scrolls")
	for top in ([]int{0, 1, P0.last_top / 2, P0.last_top}) {
		in_.top = top
		P := menu_panel_layout(in_, m, out)
		S := P.vbar
		inner_r := P.box.x + P.box.w - m.border
		testing.expectf(t, S.lane.x == P.view.x + P.view.w && S.lane.x + S.lane.w == inner_r && S.lane.y == P.view.y && S.lane.h == P.view.h, "top %d: the lane %v is the column from the rows' right to the inner edge", top, S.lane)
		testing.expectf(t, S.thumb.x >= S.lane.x && S.thumb.x + S.thumb.w == inner_r - m.bar_in && S.thumb.w == m.bar_w, "top %d: the thumb %v is %v wide, %v from the inner edge %v", top, S.thumb, m.bar_w, m.bar_in, inner_r)
		testing.expectf(t, S.thumb.y >= S.lane.y && S.thumb.y + S.thumb.h <= S.lane.y + S.lane.h + 0.01, "top %d: the thumb %v is inside the lane %v", top, S.thumb, S.lane)
		want := scrollbar_layout({lane = S.lane, edge = inner_r, size = f32(P.count) / f32(len(rows)), frac = f32(top) / f32(P.last_top)}, {thumb = m.bar_w, inset = m.bar_in, min_thumb = m.thumb_min})
		testing.expectf(t, S == want, "top %d: the bar %v is scrollbar_layout's %v", top, S, want)
		back := int(scrollbar_frac_at(S, S.thumb_lo + 5, scrollbar_grab(S, S.thumb_lo + 5, 0)) * f32(P.last_top) + 0.5)
		testing.expectf(t, back == top, "top %d: a press on the thumb, held still, reads top %d", top, back)
		if top == P.last_top {
			testing.expectf(t, abs(S.thumb_lo + S.thumb_len - (S.track_lo + S.track_len)) < 0.01, "at the last top the thumb ends on the track's end (%v, %v)", S.thumb_lo + S.thumb_len, S.track_lo + S.track_len)
		}
		for o in P.rows {
			testing.expectf(t, o.r.x + o.r.w <= S.lane.x, "top %d: row %d runs into the lane", top, o.i)
			testing.expectf(t, scrollbar_hit(S, S.lane.x, o.r.y + 1) != .None && menu_panel_row_at(P, S.lane.x, o.r.y + 1) == -1, "top %d: beside row %d the lane is the bar's, not the row's", top, o.i)
		}
	}
}

@(test)
menu_width_rule :: proc(t: ^testing.T) {
	m := MMX
	rows := []Menu_Row_In{{kind = .Item, label_w = 100, hint_w = 50}, {kind = .Item, label_w = 150}}
	w := menu_panel_width(rows, m, 2000)
	// 2 border + 12 pad + 8 + 16 + 10 + 150 + 10 + 28 + 50 = 286
	testing.expectf(t, w == 286, "width %v, want 286", w)
	rows[0].has_sub = true
	testing.expectf(t, menu_panel_width(rows, m, 2000) == 286 + 28, "a submenu adds its column")
	small := []Menu_Row_In{{kind = .Item, label_w = 10}}
	testing.expectf(t, menu_panel_width(small, m, 2000) == 220, "min 220")
	huge := []Menu_Row_In{{kind = .Item, label_w = 900}}
	testing.expectf(t, menu_panel_width(huge, m, 2000) == 480, "max 480")
	testing.expectf(t, menu_panel_width(huge, m, 300) == 284, "max is the work width - 16")
}

@(test)
menu_bar_dropdown_placement :: proc(t: ^testing.T) {
	rows := rows_of(13, 4)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	title := Rect{60, 7, 40, 26}
	for W in ([]f32{1280, 640, 360}) {
		for H in ([]f32{720, 400, 240}) {
			in_ := Menu_Panel_In{rows = rows, anchor = title, kind = .Below, work = {0, 0, W, H}, no_flip_up = true}
			P := menu_panel_layout(in_, MMX, out)
			where_ := fmt.tprintf("bar %vx%v", W, H)
			check_panel(t, P, in_, where_)
			testing.expectf(t, P.box.y == 37, "%s: top %v, want title bottom + 4 = 37", where_, P.box.y)
			if W >= 640 {testing.expectf(t, P.box.x == 58, "%s: left %v, want title left - 2", where_, P.box.x)}
		}
	}
}

// A footer flyout: 290 wide, right edge on its cell's, bottom 6
// above the footer, inside the window at every size down to 360x240, and its
// rows still hit-test as themselves.
@(test)
menu_footer_flyout :: proc(t: ^testing.T) {
	rows := rows_of(7, 3)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	for W in ([]f32{1280, 640, 360}) {
		for H in ([]f32{800, 400, 240}) {
			for cx in ([]f32{W - 120, 30, W * 0.5}) {
				cell := Rect{cx, H - 28, 70, 28}
				in_ := Menu_Panel_In{rows = rows, anchor = cell, kind = .Above, work = {0, 0, W, H}, fixed_w = 290, gap = 6}
				P := menu_panel_layout(in_, MMX, out)
				where_ := fmt.tprintf("flyout %vx%v cell@%v", W, H, cx)
				check_panel(t, P, in_, where_)
				testing.expectf(t, P.box.y + P.box.h == H - 28 - 6, "%s: bottom %v, want %v", where_, P.box.y + P.box.h, H - 34)
				testing.expectf(t, P.box.w == min(290, W - 16), "%s: width %v", where_, P.box.w)
				if cx + 70 - 290 >= 8 {
					testing.expectf(t, P.box.x + P.box.w == cx + 70, "%s: right %v, want the cell's %v", where_, P.box.x + P.box.w, cx + 70)
				}
			}
		}
	}
}

@(test)
menu_context_flips :: proc(t: ^testing.T) {
	rows := rows_of(6, 3)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	W, H := f32(800), f32(600)
	// Room on both sides: opens at the point.
	in_ := Menu_Panel_In{rows = rows, anchor = {300, 200, 0, 0}, kind = .Point, work = {0, 0, W, H}}
	P := menu_panel_layout(in_, MMX, out)
	check_panel(t, P, in_, "point")
	testing.expect(t, P.box.x == 300 && P.box.y == 200 && !P.flip_x && !P.flip_y, "opens at the point")
	// Near the right edge: flips LEFT, its right edge at the pointer.
	in_.anchor = {W - 30, 200, 0, 0}
	P = menu_panel_layout(in_, MMX, out)
	check_panel(t, P, in_, "point right")
	testing.expectf(t, P.flip_x && P.box.x + P.box.w == W - 30, "flips left at the right edge (%v)", P.box)
	// Near the bottom: flips UP, its bottom edge at the pointer.
	in_.anchor = {300, H - 20, 0, 0}
	P = menu_panel_layout(in_, MMX, out)
	check_panel(t, P, in_, "point bottom")
	testing.expectf(t, P.flip_y && P.box.y + P.box.h == H - 20, "flips up at the bottom (%v)", P.box)
}

@(test)
menu_submenu_placement :: proc(t: ^testing.T) {
	m := MMX
	rows := rows_of(5, 0)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	parent := Rect{107, 300, 250, 30} // a parent row
	in_ := Menu_Panel_In{rows = rows, anchor = parent, kind = .Side, work = {0, 0, 1280, 720}}
	P := menu_panel_layout(in_, m, out)
	check_panel(t, P, in_, "sub")
	testing.expectf(t, P.rows[0].r.y == parent.y, "the first sub row lines up with its parent (%v vs %v)", P.rows[0].r.y, parent.y)
	testing.expectf(t, P.view.x == parent.x + parent.w + m.sub_gap, "the sub's content starts 4 right of the parent row (%v)", P.view.x)
	// At the right edge it flips to the parent's left.
	in_.anchor = {1000, 300, 250, 30}
	P = menu_panel_layout(in_, m, out)
	check_panel(t, P, in_, "sub flipped")
	testing.expectf(t, P.flip_x && P.view.x + P.view.w == 1000 - m.sub_gap, "flipped: content ends 4 left of the parent row (%v)", P.view)
	// At the bottom it slides up and stays inside.
	in_.anchor = {107, 700, 250, 30}
	P = menu_panel_layout(in_, m, out)
	check_panel(t, P, in_, "sub bottom")
	// A narrow window with room on neither side: it hangs from the right edge and
	// leaves the parent row's left part (its label) uncovered.
	in_.anchor = {39, 300, 240, 30}
	in_.work = {0, 0, 480, 800}
	P = menu_panel_layout(in_, m, out)
	check_panel(t, P, in_, "sub narrow")
	testing.expectf(t, P.box.x + P.box.w == 480 - m.edge && P.box.x > in_.anchor.x + 60, "narrow: the sub hangs from the right edge, clear of the parent's label (%v)", P.box)
	testing.expect(t, !P.drop, "...and does not drop: the parent row keeps more than sub_keep")
	// THE THIRD LEVEL at 480 px: its parent panel is itself hung from the right
	// edge (its rows at x 189..465), so a panel hung there again would lie over
	// the parent's labels and the row it belongs to. It drops under the row.
	wide := []Menu_Row_In{{kind = .Item, label_w = 170, hint_w = 40}, {kind = .Item, label_w = 120}, {kind = .Item, label_w = 90}}
	wout := make([]Menu_Row_Out, len(wide), context.temp_allocator)
	in_ = {rows = wide, anchor = {189, 300, 276, 30}, kind = .Side, work = {0, 0, 480, 800}}
	P = menu_panel_layout(in_, m, wout)
	check_panel(t, P, in_, "sub dropped")
	par := in_.anchor
	testing.expectf(t, P.drop && !P.flip_y && P.box.y == par.y + par.h, "the third level drops: its top is the parent row's bottom (%v, row %v)", P.box, par)
	over := P.box.y < par.y + par.h && P.box.y + P.box.h > par.y && P.box.x < par.x + par.w && P.box.x + P.box.w > par.x
	testing.expectf(t, !over, "...and no pixel of it is on the parent row (%v over %v)", P.box, par)
	testing.expectf(t, P.box.x + P.box.w == 480 - m.edge, "...inside the work area: a panel this wide ends at the right margin (%v)", P.box)
	// A narrower one is indented by the icon column: its icons start where the
	// parent's label starts.
	{
		small := rows_of(3, 0)
		sout := make([]Menu_Row_Out, len(small), context.temp_allocator)
		S := menu_panel_layout({rows = small, anchor = par, kind = .Side, work = {0, 0, 480, 800}}, m, sout)
		testing.expectf(t, S.drop && S.icon_x == par.x + m.row_pl + m.icon + m.icon_gap && S.box.y == par.y + par.h, "a narrow third level drops, indented by the icon column (icons at %v, the parent's label at %v)", S.icon_x, par.x + m.row_pl + m.icon + m.icon_gap)
	}
	// No room under the row: over it, its bottom on the row's top.
	in_.anchor = {189, 740, 276, 30}
	P = menu_panel_layout(in_, m, wout)
	check_panel(t, P, in_, "sub dropped up")
	testing.expectf(t, P.drop && P.flip_y && P.box.y + P.box.h == in_.anchor.y, "near the bottom it opens over the row: its bottom is the row's top (%v)", P.box)
	// sub_keep = 0 is the old rule: hung from the right edge.
	m0 := m
	m0.sub_keep = 0
	in_.anchor = par
	P = menu_panel_layout(in_, m0, wout)
	testing.expectf(t, !P.drop && P.box.x + P.box.w == 480 - m.edge, "sub_keep 0 never drops (%v)", P.box)
}

@(test)
menu_scrolls_when_short :: proc(t: ^testing.T) {
	rows := rows_of(40, 4)
	out := make([]Menu_Row_Out, len(rows), context.temp_allocator)
	for top in ([]int{0, 5, 999}) {
		in_ := Menu_Panel_In{rows = rows, anchor = {20, 7, 40, 26}, kind = .Below, work = {0, 0, 640, 240}, top = top, no_flip_up = true}
		P := menu_panel_layout(in_, MMX, out)
		check_panel(t, P, in_, fmt.tprintf("scroll top=%d", top))
		testing.expectf(t, P.top <= P.last_top, "top clamps to the last full page (%d > %d)", P.top, P.last_top)
		if top == 999 {testing.expectf(t, P.top + P.count == len(rows), "at the end the last row shows (%d+%d of %d)", P.top, P.count, len(rows))}
	}
	// The resolver brings an item into view and stops there.
	h := f32(150)
	for item in ([]int{0, 10, 30, len(rows) - 1}) {
		top := menu_resolve_top(0, item, rows, h, MMX)
		n := menu_rows_fitting(rows, top, h, MMX)
		testing.expectf(t, item >= top && item < top + n, "resolve_top: item %d in [%d, %d)", item, top, top + n)
	}
}

@(test)
menu_triangle :: proc(t: ^testing.T) {
	a, b, c := [2]f32{0, 0}, [2]f32{10, -5}, [2]f32{10, 20}
	testing.expect(t, point_in_triangle({5, 2}, a, b, c), "inside")
	testing.expect(t, !point_in_triangle({5, 15}, a, b, c), "outside")
}
