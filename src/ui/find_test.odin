#+build-project-name !product
// `odin test src/ui -collection:src=src` -- find_card_layout and find_bar_layout
// without a window: the card sits where the design puts it, and in both shapes every control
// is inside the box and none overlaps another, each control's center hits as that
// control, the padding hits as the surface, one pixel outside hits nothing, chips fold
// when they cannot fit, the bar gives way in order, and no control of it moves while
// only a number changes.
package ui

import "core:fmt"
import "core:testing"

@(private = "file")
CM :: Find_Card_Metrics {
	w_max = 452, min_w = 200, side = 16, top = 12, right = 24, pad = 6, row_h = 36, field_h = 30,
	field_pad = 10, icon = 16, icon_gap = 8, count_min = 64, count_gap = 8, btn = 28, btn_gap = 2,
	field_gap = 6, chip_h = 24, chip_row_h = 30, chip_pad_l = 8, text_min = 48, chip_x = 22, chip_gap_x = 4, chip_gap = 6,
	act_h = 30, act_pad = 14, act_gap = 6, act_min_field = 96, link_h = 26, link_pad = 4,
}

@(private = "file")
BM :: Find_Bar_Metrics {
	row = 40, row_repl = 36, row_lines = 32, row_hide = 32, hide_min = 120, pad_l = 14, pad_r = 10, field_min = 260, field_max = 440, share = 0.28,
	gap = 12, group = 16, sw_w = 32, sw_h = 18, sw_gap = 8, end_pad = 8, end_gap = 6, progress = 2,
}

@(private = "file")
inside :: proc(a, b: Rect) -> bool {
	return a.w <= 0 || (a.x >= b.x && a.y >= b.y && a.x + a.w <= b.x + b.w && a.y + a.h <= b.y + b.h)
}

@(private = "file")
overlap :: proc(a, b: Rect) -> bool {
	if a.w <= 0 || b.w <= 0 {return false}
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

@(private = "file")
card_in :: proc(edw: f32, chips: int, replace: bool) -> Find_Card_In {
	in_ := Find_Card_In{editor = {0, 40, edw, 700}, replace = replace, count_w = 70, n_chips = chips, fold_w = 60, link_w = 190, act_w = {50, 70}}
	ws := [4]f32{72, 74, 40, 52} // Match case, Whole word, Regex, All tabs
	for k in 0 ..< chips {in_.chip_w[k] = ws[k]}
	return in_
}

@(test)
find_card_place :: proc(t: ^testing.T) {
	C := find_card_layout(card_in(1280, 0, false), CM)
	testing.expect(t, C.shown)
	testing.expect_value(t, C.card.w, 452)
	testing.expect_value(t, C.card.x + C.card.w, 1280 - 24)
	testing.expect_value(t, C.card.y, 40 + 12)
	// Height: pad + find row + link row + pad.
	testing.expect_value(t, C.card.h, 6 + 36 + 26 + 6)
	R := find_card_layout(card_in(1280, 2, true), CM)
	testing.expect_value(t, R.card.h, 6 + 36 + 30 + 36 + 26 + 6)
	// Narrow: min(452, W - 32).
	N := find_card_layout(card_in(360, 0, false), CM)
	testing.expect_value(t, N.card.w, 360 - 32)
	testing.expect(t, N.card.x >= 16 && N.card.x + N.card.w <= 360 - 16, "the card stays 16 inside a 360 px editor")
}

@(test)
find_card_seam :: proc(t: ^testing.T) {
	for w in ([]f32{360, 480, 640, 1280}) {
		for chips in 0 ..= 4 {
			for replace in ([]bool{false, true}) {
				C := find_card_layout(card_in(w, chips, replace), CM)
				tag := fmt.tprintf("w=%v chips=%d replace=%v", w, chips, replace)
				rs := [dynamic]Rect{}
				defer delete(rs)
				kinds := [dynamic]Find_Hit_Kind{}
				defer delete(kinds)
				add :: proc(rs: ^[dynamic]Rect, ks: ^[dynamic]Find_Hit_Kind, r: Rect, k: Find_Hit_Kind) {
					if r.w > 0 {append(rs, r);append(ks, k)}
				}
				add(&rs, &kinds, C.field, .Field)
				add(&rs, &kinds, C.prev, .Prev)
				add(&rs, &kinds, C.next, .Next)
				add(&rs, &kinds, C.options, .Options)
				add(&rs, &kinds, C.close, .Close)
				for k in 0 ..< C.n_chips {
					ch := C.chips[k]
					body := ch.box
					if ch.x.w > 0 {body.w -= ch.x.w}
					add(&rs, &kinds, body, .Chip)
					add(&rs, &kinds, ch.x, .Chip_X)
				}
				add(&rs, &kinds, C.r_field, .Replace_Field)
				add(&rs, &kinds, C.acts[0], .Replace)
				add(&rs, &kinds, C.acts[1], .Replace_All)
				add(&rs, &kinds, C.link, .Link)
				for r, i in rs {
					testing.expectf(t, inside(r, C.card), "%s: control %v %v inside the card %v", tag, kinds[i], r, C.card)
					for j in i + 1 ..< len(rs) {
						testing.expectf(t, !overlap(r, rs[j]), "%s: %v %v and %v %v do not overlap", tag, kinds[i], r, kinds[j], rs[j])
					}
					h := find_card_hit(C, r.x + r.w * 0.5, r.y + r.h * 0.5)
					testing.expectf(t, h.kind == kinds[i], "%s: the center of %v hits as %v", tag, kinds[i], h.kind)
				}
				// Chips: one per option that is on, unless folded.
				if chips > 0 {
					testing.expectf(t, C.folded || C.n_chips == chips, "%s: %d chips drawn (folded %v)", tag, C.n_chips, C.folded)
				}
				// The text area and the count never overlap; both are inside the field.
				testing.expectf(t, C.text.x + C.text.w <= C.count.x, "%s: query text clear of the count", tag)
				testing.expectf(t, inside(C.text, C.field) && inside(C.count, C.field), "%s: text and count inside the field", tag)
				// The card eats its box and nothing else.
				c := C.card
				testing.expectf(t, find_card_eats(C, c.x, c.y) && find_card_eats(C, c.x + c.w - 1, c.y + c.h - 1), "%s: corners eaten", tag)
				testing.expectf(t, !find_card_eats(C, c.x - 1, c.y + 5) && !find_card_eats(C, c.x + c.w, c.y + 5) && !find_card_eats(C, c.x + 5, c.y + c.h) && !find_card_eats(C, c.x + 5, c.y - 1), "%s: one pixel outside is not", tag)
				testing.expectf(t, find_card_hit(C, c.x + 2, c.y + 2).kind == .Card, "%s: the padding is the card's", tag)
			}
		}
	}
}

@(test)
find_card_chips_fold :: proc(t: ^testing.T) {
	// Four chips fit at 1280 and 480, not in a 260 px editor (Split at the floor).
	testing.expect(t, !find_card_layout(card_in(1280, 4, false), CM).folded)
	F := find_card_layout(card_in(260, 4, false), CM)
	testing.expect(t, F.folded && F.n_chips == 1 && F.chips[0].x.w == 0, "folded into one chip with no ×")
	testing.expect_value(t, find_card_hit(F, F.chips[0].box.x + 4, F.chips[0].box.y + 4).kind, Find_Hit_Kind.Chip)
}

@(test)
find_card_replace_drops_buttons :: proc(t: ^testing.T) {
	W := find_card_layout(card_in(1280, 0, true), CM)
	testing.expect(t, W.acts[0].w > 0 && W.acts[1].w > 0, "both buttons at 1280")
	testing.expect_value(t, W.acts[1].x + W.acts[1].w, W.card.x + W.card.w - 6)
	N := find_card_layout(card_in(240, 0, true), CM)
	testing.expect(t, N.acts[0].w == 0 && N.acts[1].w == 0 && N.r_field.w > 0, "a narrow card keeps the field and drops the buttons")
}

@(private = "file")
bar_in :: proc(w: f32, chips: int, replace, two: bool, count_w: f32 = 70, table := false) -> (in_: Find_Bar_In) {
	in_.c = card_in(w, chips, replace)
	in_.count_w = count_w
	in_.two_rows = two
	in_.lines_w = {300, 110}
	in_.sw_lbl_w, in_.end_w, in_.end_wide, in_.scan = {98, 40}, 62, 78, -1
	if table {in_.lines_w, in_.line_w, in_.show_w = {280, 140}, {270, 130}, 74}
	return
}

@(test)
find_bar_seam :: proc(t: ^testing.T) {
	for w := f32(1600); w >= 340; w -= 1 {
		two := w < 900
		for chips in 0 ..= 4 {
			// The third shape: over a table, which has no replace row.
			for shape in 0 ..< 3 {
				replace, table := shape == 1, shape == 2
				C := find_bar_layout(bar_in(w, chips, replace, two, table = table), CM, BM)
				tag := fmt.tprintf("w=%v chips=%d replace=%v table=%v", w, chips, replace, table)
				testing.expect_value(t, C.card.h, find_bar_height(two, replace, false, BM))
				rs: [20]Rect
				kinds: [20]Find_Hit_Kind
				n := 0
				add :: proc(rs: ^[20]Rect, ks: ^[20]Find_Hit_Kind, n: ^int, r: Rect, k: Find_Hit_Kind) {
					if r.w > 0 {rs[n^], ks[n^] = r, k;n^ += 1}
				}
				add(&rs, &kinds, &n, C.field, .Field)
				add(&rs, &kinds, &n, C.prev, .Prev)
				add(&rs, &kinds, &n, C.next, .Next)
				add(&rs, &kinds, &n, C.options, .Options)
				add(&rs, &kinds, &n, C.close, .Close)
				for k in 0 ..< C.n_chips {
					body := C.chips[k].box
					if C.chips[k].x.w > 0 {body.w -= C.chips[k].x.w}
					add(&rs, &kinds, &n, body, .Chip)
					add(&rs, &kinds, &n, C.chips[k].x, .Chip_X)
				}
				add(&rs, &kinds, &n, C.r_field, .Replace_Field)
				add(&rs, &kinds, &n, C.acts[0], .Replace)
				add(&rs, &kinds, &n, C.acts[1], .Replace_All)
				add(&rs, &kinds, &n, C.sw, .Switch)
				add(&rs, &kinds, &n, C.show, .Show_Text)
				add(&rs, &kinds, &n, C.lines, .Card) // text: a press there is the bar's
				for i in 0 ..< n {
					r := rs[i]
					testing.expectf(t, inside(r, C.card), "%s: %v %v inside the bar %v", tag, kinds[i], r, C.card)
					for j in i + 1 ..< n {testing.expectf(t, !overlap(r, rs[j]), "%s: %v %v and %v %v do not overlap", tag, kinds[i], r, kinds[j], rs[j])}
					h := find_card_hit(C, r.x + r.w * 0.5, r.y + r.h * 0.5)
					testing.expectf(t, h.kind == kinds[i], "%s: the center of %v hits as %v", tag, kinds[i], h.kind)
				}
				testing.expectf(t, C.field.w >= 180 && (C.sw.w > 0) != table && (C.show.w > 0) == table && C.close.w > 0, "%s: the field (%v), the switch or \"Show as text\", and the end button are always there", tag, C.field.w)
				lbl: f32 = 40 if C.sw_short else 98
				testing.expectf(t, table || (C.sw_tx > C.sw_track.x + C.sw_track.w && C.sw_tx + lbl <= C.sw.x + C.sw.w), "%s: the switch has a word, inside its box (%v in %v)", tag, C.sw_tx, C.sw)
				testing.expectf(t, C.close_tx < 0 || (C.close_tx >= C.close.x + BM.end_pad && C.close_tx + 62 <= C.close_x.x), "%s: the end button's words are inside it, before its x (%v in %v)", tag, C.close_tx, C.close)
				testing.expectf(t, C.folded || C.n_chips == chips, "%s: %d chips drawn (folded %v)", tag, C.n_chips, C.folded)
				testing.expectf(t, inside(C.close_x, C.close) && inside(C.text, C.field) && inside(C.count, C.field) && C.text.x + C.text.w <= C.count.x, "%s: the parts of the end button and of the field are inside them", tag)
				testing.expectf(t, find_card_eats(C, 0, C.card.y) && find_card_eats(C, w - 1, C.card.y + C.card.h - 1) && !find_card_eats(C, 5, C.card.y + C.card.h), "%s: the bar takes its box and nothing below it", tag)
				// Tab: every control once, the one that ends the filter last.
				buf: [FIND_STOP_MAX]Find_Stop
				ns := find_card_stops(C, &buf)
				want := 6 + C.n_chips + (1 if replace else 0) + (2 if C.acts[0].w > 0 else 0)
				testing.expectf(t, ns == want && buf[0].hit.kind == .Field && buf[ns - 1].hit.kind == .Close, "%s: %d stops, want %d, the last %v", tag, ns, want, buf[max(ns - 1, 0)].hit.kind)
			}
		}
	}
}

// Everything but the field's inside stays where it is while the count or the number of
// lines grows, and while the scan's hairline runs.
@(test)
find_bar_still :: proc(t: ^testing.T) {
	for w in ([]f32{400, 700, 900, 1000, 1280, 1920}) {
		for chips in 0 ..= 3 {
			A := find_bar_layout(bar_in(w, chips, true, w < 900, 0), CM, BM)
			for cw in ([]f32{20, 64, 90, 140, 400}) {
				in_ := bar_in(w, chips, true, w < 900, cw)
				in_.scan = 0.5
				B := find_bar_layout(in_, CM, BM)
				same := A.card == B.card && A.field == B.field && A.prev == B.prev && A.next == B.next && A.options == B.options && A.close == B.close && A.sw == B.sw && A.lines == B.lines && A.r_field == B.r_field && A.acts == B.acts && A.chips == B.chips
				testing.expectf(t, same && B.progress.w == f32(int(w * 0.5 + 0.5)), "w=%v chips=%d: a count %v wide moves nothing", w, chips, cw)
			}
		}
	}
}

// What gives way, and in which order.
@(test)
find_bar_gives_way :: proc(t: ^testing.T) {
	W := find_bar_layout(bar_in(1280, 1, false, false), CM, BM)
	testing.expect(t, W.lines_long && W.n_chips == 1 && !W.sw_short && W.close_tx > 0, "1280 with one chip: everything")
	last := 0
	for w := f32(1600); w >= 900; w -= 1 {
		C := find_bar_layout(bar_in(w, 3, false, false), CM, BM)
		level := 0
		if !C.lines_long {level = 1}
		if C.folded {level = 2}
		if C.sw_short {level = 3}
		if C.close_tx < 0 {level = 4}
		testing.expectf(t, level >= last, "w=%v: level %d after %d", w, level, last)
		testing.expectf(t, level == 4 || C.lines.w >= (300 if level == 0 else 110), "w=%v: at level %d the lines have their room (%v)", w, level, C.lines.w)
		last = level
	}
	testing.expectf(t, last == 2, "three chips at 900 fold into one, and every word stays (level %d)", last)
	// A narrow window: the x alone, and the lines under the field.
	N := find_bar_layout(bar_in(400, 0, true, true), CM, BM)
	testing.expect(t, N.close_tx < 0 && !N.sw_short && N.acts[0].w > 0, "400: the end button is its x, the switch keeps its words")
	testing.expect(t, N.lines.x == N.icon.x && N.lines.y > N.r_field.y + N.r_field.h, "...the lines stand under the field's icon, below the replace row")
	M := find_bar_layout(bar_in(400, 2, true, true), CM, BM)
	testing.expect(t, M.folded && !M.sw_short, "400 with two chips: one chip, and the switch keeps its words")
	S := bar_in(360, 2, true, true)
	S.lines_w = {300, 150}
	testing.expect(t, find_bar_layout(S, CM, BM).sw_short, "360 with two chips and a longer text: the switch says its one word")
	// The end button keeps the room of its longest words, so another text moves nothing.
	A, B := bar_in(1280, 1, false, false), bar_in(1280, 1, false, false)
	A.end_w, B.end_w = 62, 78
	LA, LB := find_bar_layout(A, CM, BM), find_bar_layout(B, CM, BM)
	testing.expect(t, LA.close == LB.close && LA.sw == LB.sw && LA.close_tx > LB.close_tx, "the end button's words change, its box does not")
	// Over a table the button stands right behind the text.
	T := find_bar_layout(bar_in(1280, 0, false, false, table = true), CM, BM)
	testing.expect_value(t, T.show.x, T.lines.x + 271 + BM.gap)
	testing.expect_value(t, find_card_hit(M, M.chips[0].box.x + 4, M.chips[0].box.y + 4).kind, Find_Hit_Kind.Chip)
}

// The labels of the hidden texts: one row whatever their number, inside the bar and apart from
// each other, and a label that opens the rest when they are not all there.
@(test)
find_bar_hidden_texts :: proc(t: ^testing.T) {
	long: [FIND_HIDE_MAX]f32
	for &w, i in long {w = f32(60 + (i * 37) % 161)}
	for w := f32(1600); w >= 340; w -= 1 {
		two := w < 900
		for n in ([]int{1, 2, 3, 10, 50, 500}) {
			for chips in ([]int{0, 3}) {
				in_ := bar_in(w, chips, false, two)
				in_.hides, in_.hide_w, in_.more_w = n, long[:min(n, FIND_HIDE_MAX)], 60
				in_.hide_row = n > 1 || two
				C := find_bar_layout(in_, CM, BM)
				tag := fmt.tprintf("w=%v hidden=%d chips=%d", w, n, chips)
				testing.expect_value(t, C.card.h, find_bar_height(two, false, in_.hide_row, BM))
				testing.expectf(t, C.card.h <= 40 + 32 + 32, "%s: the bar is never higher than three rows (%v)", tag, C.card.h)
				testing.expectf(t, C.n_hides >= 1 && (C.n_hides == n) == (C.more.box.w == 0), "%s: %d labels, and the one for the rest %v", tag, C.n_hides, C.more.box)
				rs: [FIND_HIDE_MAX + 8]Rect
				k := 0
				for h in C.hides[:C.n_hides] {rs[k] = h.box;k += 1}
				for r in ([]Rect{C.more.box, C.field, C.lines, C.sw, C.close, C.options}) {if r.w > 0 {rs[k] = r;k += 1}}
				for c in C.chips[:C.n_chips] {if k < len(rs) {rs[k] = c.box;k += 1}}
				for i in 0 ..< k {
					testing.expectf(t, inside(rs[i], C.card), "%s: %v is inside the bar %v", tag, rs[i], C.card)
					for j in i + 1 ..< k {testing.expectf(t, !overlap(rs[i], rs[j]), "%s: %v and %v do not overlap", tag, rs[i], rs[j])}
				}
				for h, i in C.hides[:C.n_hides] {
					x := find_card_hit(C, h.x.x + h.x.w * 0.5, h.x.y + 5)
					b := find_card_hit(C, h.box.x + 3, h.box.y + 5)
					testing.expectf(t, x == {.Hide_X, i} && b == {.Hide, i} && inside(h.x, h.box), "%s: label %d and its x are two targets (%v, %v)", tag, i, b, x)
				}
				if C.more.box.w > 0 {testing.expect_value(t, find_card_hit(C, C.more.box.x + 3, C.more.box.y + 5).kind, Find_Hit_Kind.Hide_More)}
				buf: [FIND_STOP_MAX]Find_Stop
				ns := find_card_stops(C, &buf)
				got := 0
				for s in buf[:ns] {if s.hit.kind == .Hide || s.hit.kind == .Hide_More {got += 1}}
				testing.expectf(t, got == C.n_hides + (1 if C.more.box.w > 0 else 0) && buf[ns - 1].hit.kind == .Close, "%s: Tab comes to each of them (%d)", tag, got)
			}
		}
	}
}
