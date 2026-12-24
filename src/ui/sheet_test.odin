#+build-project-name !product
// `odin test src/ui -collection:src=src` -- settings_sheet_layout without a
// window: the sheet fits every window down to the 360 x 240 floor, the nav is a
// column at 640 and up and segments below, every shown control lies wholly inside
// the body and every shown control's center hits as that control (and a hidden
// one is never hit), the scroll clamps and reaches the last row, controls stack
// under the label when the row is too narrow for both, and the text segments
// never overlap.
package ui

import "core:fmt"
import "core:testing"

@(private = "file")
fixed7 :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {return f32(len(s)) * 7}

@(private = "file")
MM :: Metrics {
	measure = fixed7,
}

SHEET_TEST_METRICS :: Sheet_Metrics {
	w_max = 800, h_max = 560, margin = 24, narrow_w = 640, narrow_margin = 16,
	nav_w = 200, nav_pad_y = 16, nav_pad_x = 8, title_h = 22, title_pad_t = 4, title_pad_b = 12, title_pad_x = 12,
	nav_row_h = 32, nav_row_gap = 2, bar_h = 44,
	seg = {h = 26, track_pad = 2, gap = 2, pad = 12, pad_min = 6, size = .Body},
	pad_t = 24, pad_x = 32, pad_b = 24, narrow_pad = 16, close = 28, close_in = 12,
	head_h = 24, sub_gap = 4, sub_h = 16, rows_gap = 12, row_pad = 14, label_h = 20, desc_h = 16,
	label_min = 200, col_gap = 24, part_gap = 8, line_gap = 8, ctl_h = 30,
	sw = {w = 32, h = 18, hit_h = 24, knob = 12, inset = 3},
	step_btn_w = 30, step_val_w = 48, select_min = 160, select_max = 260, select_pad_l = 12, select_pad_r = 10, chev = 12,
	btn_pad = 14, list_row_h = 28, bar_w = 8, bar_in = 3, bar_min = 24,
}

@(private = "file")
SECTIONS := [?]string{"General", "Appearance", "Editor", "Advanced", "About"}
@(private = "file")
THEME := [?]string{"Follow Windows", "Light", "Dark"}
@(private = "file")
MORE := [?]string{"More themes"}
@(private = "file")
MORE_OPTS := [?]string{"Graphite Dark", "Graphite Light", "my-sepia"}
@(private = "file")
STEP := [?]string{"100%"}
@(private = "file")
BTN := [?]string{"Open settings file"}

@(private = "file")
test_rows :: proc() -> [8]Sheet_Row_In {
	r: [8]Sheet_Row_In
	r[0] = {label = "Theme", desc = "Follow Windows changes with your Windows light or dark setting.", n = 2}
	r[0].parts[0] = {kind = .Segments, labels = THEME[:]}
	r[0].parts[1] = {kind = .Select, labels = MORE[:], options = MORE_OPTS[:]}
	r[1] = {label = "Restore session", desc = "Reopen your tabs when Newtpad starts.", n = 1}
	r[1].parts[0] = {kind = .Switch, on = true}
	r[2] = {label = "Text size", desc = "Ctrl + plus and Ctrl + minus also work anywhere.", n = 1}
	r[2].parts[0] = {kind = .Stepper, labels = STEP[:]}
	r[3] = {label = "Settings file", n = 1}
	r[3].parts[0] = {kind = .Button, labels = BTN[:]}
	r[4] = {label = "Font", n = 1}
	r[4].parts[0] = {kind = .List, rows = 40, vis = 6, first = 3, full = true}
	r[5] = {label = "Line numbers", n = 1}
	r[5].parts[0] = {kind = .Switch}
	r[6] = {label = "Blink the caret", n = 1}
	r[6].parts[0] = {kind = .Switch}
	r[7] = {label = "Highlight the current line", desc = "A very long description that goes on and on so that it must wrap onto more than two lines at any width this test uses, and be cut. It keeps going for another sentence, and then one more, to be sure of it.", n = 1}
	r[7].parts[0] = {kind = .Switch}
	return r
}

@(private = "file")
contains :: proc(a, b: Rect) -> bool {
	return b.x >= a.x && b.y >= a.y && b.x + b.w <= a.x + a.w && b.y + b.h <= a.y + a.h
}

@(private = "file")
center :: proc(r: Rect) -> (f32, f32) {return r.x + r.w * 0.5, r.y + r.h * 0.5}

// Every shown control: inside the body, its center hits as itself; every hidden
// one: never hit at its center. Returns the number of failures (for the sweep
// over sizes and scrolls).
@(private = "file")
check_seam :: proc(t: ^testing.T, L: Sheet_Layout, tag: string) {
	testing.expect(t, contains(L.sheet, L.body), tag)
	for ri in 0 ..< L.n_rows {
		row := L.rows[ri]
		for k in 0 ..< row.n {
			p := row.parts[k]
			cx, cy := center(p.r)
			// A list or segments is hit at a cell; probe a cell's center instead.
			if p.kind == .Segments {cx, cy = center(p.seg.cells[0])}
			if p.kind == .List && p.n_items > 0 {cx, cy = center(p.items[0])}
			h := sheet_hit(L, cx, cy)
			if p.inside {
				testing.expect(t, contains(L.body, p.r), fmt.tprintf("%s: row %d part %d drawn outside the body", tag, ri, k))
				testing.expect(t, contains(L.sheet, p.r), fmt.tprintf("%s: row %d part %d outside the sheet", tag, ri, k))
				// Never under the close button, which floats over the body.
				cl := L.close
				under := p.r.x < cl.x + cl.w && p.r.x + p.r.w > cl.x && p.r.y < cl.y + cl.h && p.r.y + p.r.h > cl.y
				testing.expect(t, !under, fmt.tprintf("%s: row %d part %d is shown under the close button", tag, ri, k))
				// The scrollbar sits over the body's right edge: a control under it
				// is the bar's, which is right, so do not count that.
				if !(L.bar_on && rect_hit(L.track, cx, cy)) {
					testing.expect(t, h.kind == .Part && h.row == ri && h.part == k, fmt.tprintf("%s: row %d part %d center hits %v r%d p%d", tag, ri, k, h.kind, h.row, h.part))
				}
			} else {
				testing.expect(t, !(h.kind == .Part && h.row == ri && h.part == k), fmt.tprintf("%s: hidden row %d part %d is clickable", tag, ri, k))
			}
		}
	}
}

@(test)
sheet_fits_every_window :: proc(t: ^testing.T) {
	rows := test_rows()
	sizes := [?][2]f32{{360, 240}, {640, 480}, {639, 480}, {1280, 800}, {1920, 1080}, {800, 600}}
	for s in sizes {
		for scroll in ([?]f32{0, 50, 95, 140, 1e6}) {
			in_ := Sheet_In{win = {0, 0, s[0], s[1]}, title = "Settings", sections = SECTIONS[:], section = 1, heading = "Appearance", sub = "Changes apply at once.", rows = rows[:], scroll = scroll}
			L := settings_sheet_layout(in_, SHEET_TEST_METRICS, MM)
			tag := fmt.tprintf("%vx%v@%v", s[0], s[1], scroll)
			testing.expect(t, L.shown, tag)
			testing.expect(t, contains(in_.win, L.sheet), fmt.tprintf("%s: sheet %v outside the window", tag, L.sheet))
			testing.expect_value(t, L.narrow, s[0] < 640)
			testing.expect(t, L.scroll >= 0 && L.scroll <= L.max_scroll, tag)
			for i in 0 ..< L.n_nav {testing.expect(t, contains(L.sheet, L.nav_items[i]), fmt.tprintf("%s: nav %d outside the sheet", tag, i))}
			testing.expect(t, contains(L.sheet, L.close), tag)
			check_seam(t, L, tag)
		}
	}
}

// Scrolled to the end, the last row's control is shown: nothing is unreachable.
@(test)
sheet_scroll_reaches_every_row :: proc(t: ^testing.T) {
	rows := test_rows()
	for s in ([?][2]f32{{360, 240}, {640, 480}, {1280, 800}}) {
		for ri in 0 ..< len(rows) {
			// Find a scroll at which row ri's first part is shown.
			found := false
			for sc := f32(0); sc <= 4000; sc += 10 {
				L := settings_sheet_layout({win = {0, 0, s[0], s[1]}, sections = SECTIONS[:], heading = "General", rows = rows[:], scroll = sc}, SHEET_TEST_METRICS, MM)
				if L.rows[ri].parts[0].inside {found = true;break}
				if sc > L.max_scroll {break}
			}
			testing.expect(t, found, fmt.tprintf("%vx%v: row %d's control is never shown at any scroll", s[0], s[1], ri))
		}
	}
}

@(test)
sheet_nav_and_close :: proc(t: ^testing.T) {
	rows := test_rows()
	L := settings_sheet_layout({win = {0, 0, 1280, 800}, sections = SECTIONS[:], heading = "General", rows = rows[:]}, SHEET_TEST_METRICS, MM)
	testing.expect_value(t, L.sheet.w, 800)
	testing.expect_value(t, L.sheet.h, 560)
	testing.expect_value(t, L.sheet.x, 240)
	for i in 0 ..< L.n_nav {
		cx, cy := center(L.nav_items[i])
		h := sheet_hit(L, cx, cy)
		testing.expect(t, h.kind == .Nav && h.index == i, fmt.tprintf("nav %d hits %v %d", i, h.kind, h.index))
	}
	cx, cy := center(L.close)
	testing.expect_value(t, sheet_hit(L, cx, cy).kind, Sheet_Hit_Kind.Close)
	testing.expect_value(t, sheet_hit(L, 10, 10).kind, Sheet_Hit_Kind.None)
	testing.expect_value(t, sheet_hit(L, L.sheet.x + 2, L.sheet.y + L.sheet.h - 2).kind, Sheet_Hit_Kind.Sheet)
	// Narrow: the nav is segments, all inside the bar and not overlapping the close.
	N := settings_sheet_layout({win = {0, 0, 360, 240}, sections = SECTIONS[:], heading = "General", rows = rows[:]}, SHEET_TEST_METRICS, MM)
	testing.expect(t, N.narrow)
	for i in 0 ..< N.n_nav {
		c := N.nav_items[i]
		testing.expect(t, c.x + c.w <= N.close.x, fmt.tprintf("narrow nav %d overlaps the close", i))
		x, y := center(c)
		h := sheet_hit(N, x, y)
		testing.expect(t, h.kind == .Nav && h.index == i, fmt.tprintf("narrow nav %d hits %v %d", i, h.kind, h.index))
	}
}

@(test)
sheet_segments_and_stepper :: proc(t: ^testing.T) {
	rows := test_rows()
	L := settings_sheet_layout({win = {0, 0, 1280, 800}, sections = SECTIONS[:], heading = "Appearance", rows = rows[:]}, SHEET_TEST_METRICS, MM)
	seg := L.rows[0].parts[0].seg
	testing.expect_value(t, seg.n, 3)
	for i in 0 ..< seg.n {
		c := seg.cells[i]
		testing.expect(t, contains(seg.track, c), fmt.tprintf("segment %d outside its track", i))
		if i > 0 {testing.expect(t, seg.cells[i - 1].x + seg.cells[i - 1].w <= c.x, "segments overlap")}
		x, y := center(c)
		h := sheet_hit(L, x, y)
		testing.expect(t, h.kind == .Part && h.row == 0 && h.part == 0 && h.cell == i, fmt.tprintf("segment %d hits cell %d", i, h.cell))
	}
	// A switch row sits beside its label at 1280.
	testing.expect(t, !L.rows[1].stacked, "switch row stacked at 1280")
	// The stepper's three boxes hit as 0, 1, 2.
	st := L.rows[2].parts[0].st
	for b, i in ([?]Rect{st.minus, st.value, st.plus}) {
		x, y := center(b)
		testing.expect_value(t, sheet_hit(L, x, y).cell, i)
	}
	// The list is full width, so its row stacks; it shows its rows from 3 (one
	// fewer than the 6 asked for: see sheet_list_gives_rows_up_for_the_first_screen).
	lp := L.rows[4].parts[0]
	testing.expect(t, L.rows[4].stacked)
	testing.expect_value(t, lp.n_items, lp.vis)
	testing.expect_value(t, lp.first, 3)
	// The long description is cut at two lines.
	testing.expect_value(t, L.rows[7].n_desc, SHEET_DESC_LINES)
	testing.expect(t, L.rows[7].cut)
	// Narrow: the theme row stacks and its segments still fit the body.
	N := settings_sheet_layout({win = {0, 0, 360, 240}, sections = SECTIONS[:], heading = "Appearance", rows = rows[:]}, SHEET_TEST_METRICS, MM)
	testing.expect(t, N.rows[0].stacked, "theme row not stacked at 360")
}

// The Font screen's shape: a box (the preview), then a list. The list gives
// rows up so that its row ends on the first screen, and no further than that.
@(test)
sheet_list_gives_rows_up_for_the_first_screen :: proc(t: ^testing.T) {
	m := SHEET_TEST_METRICS
	mk :: proc(box_h: f32, vis, first: int) -> [3]Sheet_Row_In {
		r: [3]Sheet_Row_In
		r[0] = {label = "Preview", n = 1}
		r[0].parts[0] = {kind = .Box, full = true, h = box_h}
		r[1] = {label = "Family", desc = "Fixed-width fonts.", n = 2}
		r[1].parts[0] = {kind = .Field, full = true}
		r[1].parts[1] = {kind = .List, rows = 40, vis = vis, first = first, full = true}
		r[2] = {label = "Size", n = 1}
		r[2].parts[0] = {kind = .Stepper, labels = STEP[:]}
		return r
	}
	lay :: proc(rows: []Sheet_Row_In, H: f32, scroll: f32 = 0) -> Sheet_Layout {
		return settings_sheet_layout({win = {0, 0, 1280, H}, sections = SECTIONS[:], heading = "Appearance", sub = "Changes apply at once.", rows = rows, scroll = scroll}, SHEET_TEST_METRICS, MM)
	}
	// 1280 x 800, a 140 px preview: seven rows do not fit under it, some do.
	rows := mk(140, 7, 0)
	L := lay(rows[:], 800)
	lp := L.rows[1].parts[1]
	body_bot := L.body.y + L.body.h
	testing.expectf(t, lp.vis >= SHEET_LIST_MIN && lp.vis < 7, "the list gave rows up (%d of 7)", lp.vis)
	testing.expectf(t, L.rows[1].r.y + L.rows[1].r.h <= body_bot, "the list's row ends on the first screen (%v, body ends %v)", L.rows[1].r.y + L.rows[1].r.h, body_bot)
	testing.expectf(t, L.rows[1].r.y + L.rows[1].r.h + m.list_row_h > body_bot, "...and it gave up no more rows than that took (%v more would fit)", body_bot - (L.rows[1].r.y + L.rows[1].r.h))
	testing.expect(t, L.rows[0].parts[0].inside && lp.inside, "the preview box and the list are both shown at scroll 0")
	testing.expectf(t, lp.n_items == lp.vis && lp.r.h == f32(lp.vis) * m.list_row_h, "the list draws the rows it has (%d items, %v tall)", lp.n_items, lp.r.h)
	for i in 0 ..< lp.n_items {
		testing.expectf(t, contains(lp.r, lp.items[i]), "item %d is inside the list", i)
		x, y := center(lp.items[i])
		h := sheet_hit(L, x, y)
		testing.expectf(t, h.kind == .Part && h.row == 1 && h.part == 1 && h.cell == i, "item %d hits as itself (%v cell %d)", i, h.kind, h.cell)
	}
	// One pixel below the last item is not the list's.
	{
		last := lp.items[lp.n_items - 1]
		h := sheet_hit(L, last.x + 4, last.y + last.h + 1)
		testing.expect(t, !(h.kind == .Part && h.row == 1 && h.part == 1), "the pixel under the last row drawn is not a list row")
	}
	// `first` is clamped against the rows it HAS, so the last family can be shown.
	rows = mk(140, 7, 39)
	L2 := lay(rows[:], 800)
	lp2 := L2.rows[1].parts[1]
	testing.expectf(t, lp2.first == 40 - lp2.vis && lp2.n_items == lp2.vis, "first clamps to rows - vis (%d, vis %d)", lp2.first, lp2.vis)
	// The same at any scroll: the rows shown do not depend on where the body is.
	testing.expect_value(t, lay(rows[:], 800, 60).rows[1].parts[1].vis, lp2.vis)
	// Room for all seven: nothing is cut.
	rows = mk(20, 7, 0)
	testing.expect_value(t, lay(rows[:], 800).rows[1].parts[1].vis, 7)
	// A preview so tall that three rows would still end below the fold: the
	// list keeps what it asked for and the body scrolls.
	rows = mk(380, 7, 0)
	L3 := lay(rows[:], 800)
	testing.expect_value(t, L3.rows[1].parts[1].vis, 7)
	testing.expect(t, L3.max_scroll > 0, "...and the body scrolls")
}

@(test)
sheet_scrollbar :: proc(t: ^testing.T) {
	rows := test_rows()
	L := settings_sheet_layout({win = {0, 0, 640, 480}, sections = SECTIONS[:], heading = "General", rows = rows[:], scroll = 1e6}, SHEET_TEST_METRICS, MM)
	testing.expect(t, L.bar_on)
	testing.expect_value(t, L.scroll, L.max_scroll)
	testing.expect(t, contains(L.track, L.thumb))
	testing.expect_value(t, L.thumb.y + L.thumb.h, L.track.y + L.track.h)
	x, y := center(L.thumb)
	testing.expect_value(t, sheet_hit(L, x, y).kind, Sheet_Hit_Kind.Thumb)
}
