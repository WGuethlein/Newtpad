#+build-project-name !product
// `odin test src/ui -collection:src=src` -- footer_layout and picker_layout
// without a window: rest cells never move when hover cells appear, cells drop
// from the left end at narrow widths and never leave a hole, the hit rect is the
// full footer height, and a flyout hangs from its cell inside the window.
package ui

import "core:testing"

@(private = "file")
FM :: Footer_Metrics {
	h = 28, cell_h = 22, pad_l = 10, pad_r = 8, cell_pad = 8, gap = 2,
	seg_h = 20, seg_pad = 10, seg_gap = 2, track_pad = 2, min_left = 80, min_label = 24,
}

// The cells program builds for a Markdown file with a selection: left
// "42 selected" (rest) and "340 lines" (hover); right, from the right edge:
// position (keep), type (keep), encoding (hover), EOL (hover), tab size (hover),
// zoom (rest), view switch (keep).
@(private = "file")
cells_md :: proc() -> []Footer_Cell_In {
	segs := make([]f32, 3, context.temp_allocator)
	segs[0], segs[1], segs[2] = 30, 28, 30
	c := make([]Footer_Cell_In, 9, context.temp_allocator)
	c[0] = {side = .Left, w = 70}
	c[1] = {side = .Left, w = 90, reveal = true}
	c[2] = {side = .Right, w = 80, keep = true} // Ln, Col
	c[3] = {side = .Right, w = 60, keep = true} // Markdown
	c[4] = {side = .Right, w = 40, reveal = true} // UTF-8
	c[5] = {side = .Right, w = 50, reveal = true} // Unix (LF)
	c[6] = {side = .Right, w = 70, reveal = true} // Tab size: 4
	c[7] = {side = .Right, w = 40} // 125 %
	c[8] = {side = .Right, segs = segs, keep = true} // Write Split Read
	return c
}

@(private = "file")
find_cell :: proc(L: Footer_Layout, i: int) -> (Footer_Cell_Out, bool) {
	for o in L.cells {if o.i == i {return o, true}}
	return {}, false
}

@(test)
footer_rest_cells_never_move :: proc(t: ^testing.T) {
	cells := cells_md()
	// Every width, not a handful: the bug this caught (a revealed LEFT cell
	// raising the right side's floor and dropping a rest cell) lived in a band a
	// few pixels wide.
	for w := f32(1280); w >= 300; w -= 1 {
		bar := Rect{0, 772, w, 28}
		a := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
		b := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
		quiet := footer_layout(cells, bar, false, FM, a)
		hov := footer_layout(cells, bar, true, FM, b)
		for q in quiet.cells {
			h, ok := find_cell(hov, q.i)
			testing.expectf(t, ok, "w=%v: cell %d shown at rest vanished on hover", w, q.i)
			if !ok {continue}
			// The left side may ELLIPSIZE further on hover (spec: it gives way
			// first), but never move its left edge; the right side never moves.
			testing.expectf(t, h.box.x == q.box.x, "w=%v: cell %d moved from x=%v to x=%v on hover", w, q.i, q.box.x, h.box.x)
			if cells[q.i].side == .Right {
				testing.expectf(t, h.box.w == q.box.w, "w=%v: right cell %d changed width on hover", w, q.i)
			}
		}
		// Every revealed right cell sits LEFT of every rest right cell.
		min_rest := bar.w
		for o in quiet.cells {if cells[o.i].side == .Right {min_rest = min(min_rest, o.box.x)}}
		for o in hov.cells {
			if cells[o.i].side == .Right && cells[o.i].reveal {
				testing.expectf(t, o.box.x + o.box.w <= min_rest, "w=%v: hover cell %d (right %v) sits inside the rest cells (from %v)", w, o.i, o.box.x + o.box.w, min_rest)
			}
		}
	}
}

@(test)
footer_no_overlap_and_full_height_hit :: proc(t: ^testing.T) {
	cells := cells_md()
	for w in ([]f32{1280, 640, 480, 360, 200}) {
		for rev in ([]bool{false, true}) {
			bar := Rect{0, 212, w, 28}
			out := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
			L := footer_layout(cells, bar, rev, FM, out)
			for a, i in L.cells {
				testing.expectf(t, a.hit.y == bar.y && a.hit.h == bar.h, "w=%v: cell %d hit %v is not the full footer height", w, a.i, a.hit)
				testing.expectf(t, a.box.x >= bar.x && a.box.x + a.box.w <= bar.x + bar.w, "w=%v rev=%v: cell %d %v leaves the bar", w, rev, a.i, a.box)
				for b, j in L.cells {
					if j <= i {continue}
					over := a.hit.x < b.hit.x + b.hit.w && b.hit.x < a.hit.x + a.hit.w
					testing.expectf(t, !over, "w=%v rev=%v: cells %d %v and %d %v overlap", w, rev, a.i, a.hit, b.i, b.hit)
				}
				got, _ := footer_cell_at(L, a.hit.x + a.hit.w * 0.5, bar.y + 1)
				testing.expectf(t, got == a.i, "w=%v: cell %d hit-tests as %d at its top row", w, a.i, got)
				got, _ = footer_cell_at(L, a.hit.x + a.hit.w * 0.5, bar.y + bar.h - 1)
				testing.expectf(t, got == a.i, "w=%v: cell %d hit-tests as %d at its bottom row", w, a.i, got)
			}
		}
	}
}

@(test)
footer_drop_order :: proc(t: ^testing.T) {
	cells := cells_md()
	// Narrowing never brings a cell back and never drops a keep cell; the right
	// side's survivors are always a prefix of its list (no hole).
	prev := 99
	for w := f32(1280); w >= 200; w -= 10 {
		bar := Rect{0, 0, w, 28}
		out := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
		L := footer_layout(cells, bar, true, FM, out)
		n := 0
		// Position and type never drop at any width the window allows (360 min);
		// the view switch only once it would leave the bar.
		for k in ([]int{2, 3, 8}) {
			_, ok := find_cell(L, k)
			if k == 8 && w < 420 {continue}
			testing.expectf(t, ok, "w=%v: keep cell %d dropped", w, k)
		}
		for o in L.cells {if cells[o.i].side == .Right {n += 1}}
		testing.expectf(t, n <= prev, "w=%v: %d right cells, more than %d at a wider width", w, n, prev)
		prev = n
		// Hover pass is 4, 5, 6 in order: a survivor implies all before it survive.
		_, e := find_cell(L, 4)
		_, l := find_cell(L, 5)
		_, s := find_cell(L, 6)
		testing.expectf(t, (!l || e) && (!s || l), "w=%v: hover cells left a hole (enc %v eol %v tab %v)", w, e, l, s)
	}
}

@(test)
footer_switch_segments :: proc(t: ^testing.T) {
	cells := cells_md()
	out := make([]Footer_Cell_Out, len(cells), context.temp_allocator)
	L := footer_layout(cells, {0, 0, 1280, 28}, false, FM, out)
	o, ok := find_cell(L, 8)
	testing.expect(t, ok, "the view switch is missing")
	testing.expectf(t, o.nseg == 3, "the switch has %d segments", o.nseg)
	pos, _ := find_cell(L, 2)
	testing.expectf(t, pos.box.x + pos.box.w == 1280 - FM.pad_r, "the position cell's right %v is not on the bar's padding", pos.box.x + pos.box.w)
	for k in 0 ..< o.nseg {
		s := o.segs[k]
		testing.expectf(t, footer_seg_at(o, s.x + s.w * 0.5, 14) == k, "segment %d does not answer for itself", k)
		testing.expectf(t, s.x >= o.box.x && s.x + s.w <= o.box.x + o.box.w, "segment %d leaves its track", k)
	}
}

// The file-type flyout is the palette's Pick list hung from its cell: 290 wide,
// list at most 330, bottom 6 above the footer, inside the window, rows answering
// for themselves.
@(test)
palette_flyout_anchored :: proc(t: ^testing.T) {
	kinds := make([]Palette_Row_Kind, 40, context.temp_allocator)
	out := make([]Palette_Row_Out, 40, context.temp_allocator)
	for W in ([]f32{1280, 480, 360}) {
		for H in ([]f32{800, 400, 240}) {
			cell := Rect{W - 160, H - 28, 60, 28}
			m := Palette_Metrics {
				w = 290, input_h = 34, row_h = 30, head_h = 28, msg_h = 40, pad = 6, list_max = 330,
				hint_h = 32, border = 1, edge = 8, lane = 12, bar_w = 8, bar_in = 3, thumb_min = 15,
				anchor = cell, gap = 6,
			}
			P := palette_panel_layout(kinds, 0, W, H, true, m, out)
			testing.expectf(t, P.box.y + P.box.h == H - 34, "%vx%v: bottom %v, want %v", W, H, P.box.y + P.box.h, H - 34)
			testing.expectf(t, P.box.x >= 8 && P.box.x + P.box.w <= W - 8 && P.box.y >= 8, "%vx%v: %v leaves the window", W, H, P.box)
			testing.expectf(t, P.box.w == 290, "%vx%v: width %v", W, H, P.box.w)
			testing.expectf(t, P.list.h <= 330, "%vx%v: list %v over 330", W, H, P.list.h)
			if W - 100 - 290 >= 8 {
				testing.expectf(t, P.box.x + P.box.w == W - 100, "%vx%v: right %v, want the cell's", W, H, P.box.x + P.box.w)
			}
			for o in P.rows {
				testing.expectf(t, palette_panel_row_at(P, o.r.x + 4, o.r.y + o.r.h * 0.5) == o.i, "%vx%v: row %d does not answer", W, H, o.i)
			}
		}
	}
}

@(test)
picker_anchor_flip_clamp :: proc(t: ^testing.T) {
	work := Rect{0, 0, 1280, 800}
	// A cell in the middle: right edges agree, bottom 6 above the footer.
	cell := Rect{900, 772, 60, 28}
	P := picker_layout(cell, 290, 200, work, 6, 8)
	testing.expectf(t, P.box.x + P.box.w == 960, "right edge %v, want the cell's 960", P.box.x + P.box.w)
	testing.expectf(t, P.box.y + P.box.h == 766, "bottom %v, want 766", P.box.y + P.box.h)
	testing.expect(t, !P.slid && !P.clamped, "a flyout with room moved")
	// A cell near the left edge: slides right to stay 8 inside.
	P = picker_layout({10, 772, 40, 28}, 290, 200, work, 6, 8)
	testing.expectf(t, P.box.x == 8 && P.slid, "left clamp: x %v slid %v", P.box.x, P.slid)
	// A short window: the box is cut to the room above the footer.
	P = picker_layout({200, 212, 60, 28}, 290, 330, {0, 0, 360, 240}, 6, 8)
	testing.expectf(t, P.box.y >= 8 && P.box.y + P.box.h == 206 && P.clamped, "short window: %v", P.box)
	testing.expectf(t, P.box.x >= 8 && P.box.x + P.box.w <= 352, "narrow window: %v leaves the work area", P.box)
}
