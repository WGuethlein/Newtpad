// `odin test src/ui -collection:src=src` -- find_card_layout and
// filter_band_layout without a window: the card sits where the design puts it, every
// control is inside it and none overlaps another, each control's center hits as
// that control, the card's padding hits as the card, one pixel outside hits
// nothing, chips fold when they cannot fit, and the band gives way in order.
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
BM :: Filter_Band_Metrics {
	h = 40, pad_l = 20, pad_r = 10, icon = 16, icon_gap = 10, sw_w = 32, sw_h = 18, sw_gap = 8,
	gap = 16, btn = 28, link_pad = 4, bar = 2, text_max = 0.4,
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

@(test)
filter_band_gives_way :: proc(t: ^testing.T) {
	for w := f32(1600); w >= 300; w -= 1 {
		B := filter_band_layout({band = {0, 40, w, 0}, sw_lbl_w = 110, link_w = 86, progress = 0.5}, BM)
		rs := []Rect{B.icon, B.text, B.sw, B.link, B.close}
		for r, i in rs {
			testing.expectf(t, inside(r, B.band), "w=%v: part %d inside the band", w, i)
			for j in i + 1 ..< len(rs) {testing.expectf(t, !overlap(r, rs[j]), "w=%v: parts %d and %d do not overlap", w, i, j)}
		}
		testing.expect_value(t, B.band.h, 40)
		testing.expect_value(t, B.bar.w, f32(int(w * 0.5 + 0.5)))
		testing.expect(t, filter_band_hit(B, B.close.x + 4, B.close.y + 4) == .Close)
		if B.link.w > 0 {testing.expect(t, filter_band_hit(B, B.link.x + 2, B.link.y + 4) == .Show_All)}
		if B.sw.w > 0 {testing.expect(t, filter_band_hit(B, B.sw.x + 2, B.sw.y + 4) == .Switch)}
		// The order: the label goes before the link, the link before the switch.
		if B.link.w == 0 {testing.expectf(t, B.sw_tx < 0, "w=%v: no link means no switch label", w)}
	}
	F := filter_band_layout({band = {0, 40, 1280, 0}, sw_lbl_w = 110, link_w = 86, progress = -1}, BM)
	testing.expect(t, F.sw_tx > 0 && F.link.w > 0 && F.bar.w == 0, "1280: everything, no bar while not scanning")
}
