#+build-project-name !product
// `odin test src/ui -collection:src=src` -- the title-bar row's rules, without a
// window: the narrow-rule order, the floors, and that the published controls and
// `title_hit` describe the same row.
package ui

import "core:fmt"
import "core:testing"

// 7 px a rune; File/Edit/View come out 28/28/28 + 16 padding.
@(private = "file")
tb_measure :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {
	n := 0
	for _ in s {n += 1}
	return f32(n) * 7
}

@(private = "file")
TM :: Title_Metrics {
	row_h = 40, menu_row_h = 30, pad_l = 12, mark = 16, mark_gap = 6, title_h = 26, title_pad = 8,
	own_pad = 8, menu_btn = 28, div_ml = 6, div_mr = 10, div_w = 1, div_h = 16,
	tab_h = 30, tab_min = 96, tab_max = 200, tab_gap = 4,
	tab = Tab_Metrics{pad_l = 12, pad_r = 4, slot = 22, slot_gap = 6, close_w = 24, dot = 7},
	over_h = 26, over_pad = 6, over_chev = 12, over_chev_gap = 2,
	plus = 28, plus_ml = 2, drag_min = 40, drag_min_floor = 24,
	search_w = 32, search_h = 28, search_mr = 4, cap_w = 46,
}

@(private = "file")
MM :: Metrics{measure = tb_measure}

@(private = "file")
TITLES := []string{"File", "Edit", "View"}

@(private = "file")
tabs_n :: proc(n: int) -> []string {
	out := make([]string, n, context.temp_allocator)
	for i in 0 ..< n {out[i] = fmt.tprintf("file-%02d.txt", i)}
	return out
}

// The row's invariants at one size: nothing overlaps, every rect is on a whole
// pixel, the drag area holds its minimum, the active tab is shown, no tab is
// below the minimum, and title_hit agrees with title_controls on every pixel.
@(private = "file")
check_row :: proc(t: ^testing.T, L: Title_Layout, in_: Title_In, where_: string) {
	m := TM
	ok := true
	ctl: [TITLE_CONTROLS_MAX]Rect
	nc := title_controls(L, ctl[:])
	for i in 0 ..< nc {
		r := ctl[i]
		if r.x != f32(int(r.x)) || r.w != f32(int(r.w)) || r.y != f32(int(r.y)) {
			testing.expectf(t, false, "%s: control %d is not on whole pixels: %v", where_, i, r)
			ok = false
		}
		for j in i + 1 ..< nc {
			s := ctl[j]
			if r.x < s.x + s.w && s.x < r.x + r.w && r.y < s.y + s.h && s.y < r.y + r.h {
				testing.expectf(t, false, "%s: controls %d and %d overlap: %v %v", where_, i, j, r, s)
				ok = false
			}
		}
		if r.x + r.w > L.caps[0].x && r.y < L.row.h {
			testing.expectf(t, false, "%s: control %d runs under the caption buttons: %v", where_, i, r)
			ok = false
		}
	}
	drag_min := m.drag_min_floor if .Mark in L.taken else m.drag_min
	if L.fits {
		testing.expectf(t, L.drag.w >= drag_min, "%s: the drag area %.0f holds its minimum %.0f", where_, L.drag.w, drag_min)
	}
	for tb in L.tabs {
		testing.expectf(t, tb.card.w >= m.tab_min, "%s: a tab is %.0f, below the minimum", where_, tb.card.w)
	}
	if in_.active >= 0 && L.fits {
		seen := false
		for tb in L.tabs {if tb.index == in_.active {seen = true}}
		testing.expectf(t, seen, "%s: the active tab %d is shown", where_, in_.active)
	}
	// Every pixel: a point title_hit calls a control lies in a published rect, and
	// a point it calls the caption lies in none.
	for y := f32(0); y < L.height; y += 1 {
		for x := f32(0); x < L.width; x += 1 {
			h := title_hit(L, x, y)
			in_ctl := false
			for i in 0 ..< nc {if rect_hit(ctl[i], x, y) {in_ctl = true}}
			is_cap := h.kind == .Cap_Min || h.kind == .Cap_Max || h.kind == .Cap_Close
			want_ctl := !(h.kind == .Caption || is_cap)
			if in_ctl != want_ctl {
				testing.expectf(t, false, "%s: (%.0f,%.0f) title_hit %v but published %v", where_, x, y, h.kind, in_ctl)
				return
			}
		}
	}
}

@(test)
title_row_wide_holds_everything :: proc(t: ^testing.T) {
	in_ := Title_In{width = 1600, mode = .Merged, titles = TITLES, tabs = tabs_n(4), active = 1}
	buf: [TITLE_TABS_MAX]Title_Tab
	L := title_bar_layout(in_, TM, MM, buf[:])
	testing.expect(t, L.taken == {}, "a wide row takes no step")
	testing.expect_value(t, len(L.tabs), 4)
	testing.expect(t, L.mark_on && L.titles_on && L.search_on && L.plus_on && L.divider_on)
	// spec: 12 pad, 16 mark, 6 gap -> File at 34.
	testing.expect_value(t, L.titles[0].x, f32(34))
	check_row(t, L, in_, "1600")
}

// THE ORDER: as the row narrows, the steps are taken in TITLE_GIVE_WAY's order and
// never out of it -- the set of steps taken only ever grows by the next one.
@(test)
title_row_gives_way_in_order :: proc(t: ^testing.T) {
	for mode in Title_Mode {
		for ntabs in ([]int{1, 4, 7, 12, 40}) {
			labels := tabs_n(ntabs)
			prev: bit_set[Title_Step]
			for w := f32(1600); w >= 360; w -= 8 {
				in_ := Title_In{width = w, mode = mode, titles = TITLES, tabs = labels, active = ntabs - 1}
				buf: [TITLE_TABS_MAX]Title_Tab
				L := title_bar_layout(in_, TM, MM, buf[:])
				// The taken set is a prefix of the order (with Own_Row's skips).
				seen_gap := false
				for s in TITLE_GIVE_WAY {
					skip := mode == .Own_Row && (s == .Menus || s == .Divider)
					if skip {
						testing.expectf(t, s not_in L.taken, "%v %d tabs @%.0f: own row never takes %v", mode, ntabs, w, s)
						continue
					}
					if s not_in L.taken {seen_gap = true} else if seen_gap {
						testing.expectf(t, false, "%v %d tabs @%.0f: %v taken before an earlier step (%v)", mode, ntabs, w, s, L.taken)
					}
				}
				testing.expectf(t, prev <= L.taken, "%v %d tabs @%.0f: a narrower row gave back a step (%v -> %v)", mode, ntabs, w, prev, L.taken)
				prev = L.taken
				testing.expectf(t, L.fits, "%v %d tabs @%.0f: the row fits at or above the 360 floor", mode, ntabs, w)
				check_row(t, L, in_, fmt.tprintf("%v %d tabs @%.0f", mode, ntabs, w))
				free_all(context.temp_allocator)
				labels = tabs_n(ntabs)
			}
		}
	}
}

@(test)
title_row_floor_keeps_the_active_tab :: proc(t: ^testing.T) {
	labels := tabs_n(12)
	in_ := Title_In{width = 360, mode = .Merged, titles = TITLES, tabs = labels, active = 11}
	buf: [TITLE_TABS_MAX]Title_Tab
	L := title_bar_layout(in_, TM, MM, buf[:])
	testing.expect(t, L.menu_btn_on && !L.titles_on, "the menus are folded into ☰ at the floor")
	testing.expect(t, len(L.tabs) >= 1 && L.tabs[len(L.tabs) - 1].index == 11, "the active tab takes the last shown slot")
	testing.expect(t, L.over_on && L.hidden == 11, "the other eleven are behind +11")
	testing.expect(t, !L.plus_on && !L.search_on && !L.mark_on)
}

// Own row: the menus are in their own row, client up to the last title and drag
// area past it; the title row has no divider.
@(test)
title_row_own_row :: proc(t: ^testing.T) {
	in_ := Title_In{width = 1000, mode = .Own_Row, titles = TITLES, tabs = tabs_n(3), active = 0}
	buf: [TITLE_TABS_MAX]Title_Tab
	L := title_bar_layout(in_, TM, MM, buf[:])
	testing.expect_value(t, L.height, f32(70))
	testing.expect(t, !L.divider_on)
	testing.expect_value(t, L.titles[0].y, f32(42))
	last := L.titles[2]
	testing.expect_value(t, title_hit(L, last.x + last.w - 1, 55).kind, Title_Hit_Kind.Title)
	testing.expect_value(t, title_hit(L, last.x + last.w, 55).kind, Title_Hit_Kind.Caption)
	testing.expect_value(t, title_hit(L, 2, 55).kind, Title_Hit_Kind.Menu_Row)
	// The caption buttons are the title row's only: below them is the menu row's drag area.
	testing.expect_value(t, title_hit(L, 990, 55).kind, Title_Hit_Kind.Caption)
	check_row(t, L, in_, "own row 1000")
}

@(test)
tab_parts_inside_the_card :: proc(t: ^testing.T) {
	card := Rect{100, 5, 120, 30}
	p := tab_layout(card, TM.tab)
	// slot at 100 + 120 - 4 - 22 = 194, 4 down.
	testing.expect_value(t, p.slot, Rect{194, 9, 22, 22})
	testing.expect_value(t, p.close_hit, Rect{193, 5, 24, 30})
	testing.expect_value(t, p.label.x, f32(112))
	testing.expect_value(t, p.label.x + p.label.w, f32(188))
	testing.expect_value(t, p.dot, Rect{201, 16, 7, 7})
	// natural: label 50 -> 50 + 12 + 6 + 22 + 4 = 94 -> the 96 floor.
	testing.expect_value(t, tab_natural_w(50, TM.tab, 96, 200), f32(96))
	testing.expect_value(t, tab_natural_w(120.2, TM.tab, 96, 200), f32(165))
	testing.expect_value(t, tab_natural_w(500, TM.tab, 96, 200), f32(200))
}
