#+build-project-name !product
// `odin test src/ui -collection:src=src` -- question_layout and notice_layout
// without a window: the card fits every window down to the 360 x 240 floor, the
// buttons stack when a row cannot hold them, every button's center hits as that
// button and the card's padding as the card, the body wraps at spaces, cuts a
// word too long for a line, and gives up lines (with the cut flagged) when the
// window is short.
package ui

import "core:fmt"
import "core:testing"

@(private = "file")
QM :: Question_Metrics {
	w_max = 440, side = 16, margin = 8, pad_t = 22, pad_x = 22, pad_b = 18, title_h = 22, body_gap = 8,
	line_h = 20, btn_gap_y = 20, btn_h = 30, btn_pad = 14, btn_gap = 8, top_frac = 0.4,
}

@(private = "file")
NM :: Notice_Metrics {
	w_max = 420, side = 16, above = 16, pad_t = 12, pad_r = 8, pad_b = 12, pad_l = 14, icon = 16,
	icon_gap = 10, line_h = 18, act_gap = 12, act_pad = 4, act_h = 24, close = 28, text_min = 120,
}

// 7 px per byte at every size: enough to make widths depend on the strings.
@(private = "file")
fixed7 :: proc(ctx: rawptr, s: string, size: Text_Size) -> f32 {return f32(len(s)) * 7}

@(private = "file")
MM :: Metrics {
	measure = fixed7,
}

@(private = "file")
q_in :: proc(w, h: f32, body: string) -> Question_In {
	return {win = {0, 0, w, h}, body = body, labels = {"Save", "Close without saving", "Cancel"}, n = 3, strong = 0}
}

@(private = "file")
inside :: proc(a, b: Rect) -> bool {
	return a.x >= b.x && a.y >= b.y && a.x + a.w <= b.x + b.w && a.y + a.h <= b.y + b.h
}

@(test)
question_place :: proc(t: ^testing.T) {
	L := question_layout(q_in(1280, 800, "If you close it without saving, your changes are lost."), QM, MM)
	testing.expect(t, L.shown)
	testing.expect_value(t, L.card.w, 440)
	testing.expect_value(t, L.card.x, (1280 - 440) / 2)
	// The card's center at 40 % of the height (rounded once).
	testing.expect(t, abs(L.card.y + L.card.h * 0.5 - 320) <= 0.5, fmt.tprintf("center %v", L.card.y + L.card.h * 0.5))
	testing.expect(t, !L.stacked, "three short buttons fit one row at 440")
	// Right-aligned, Cancel at the right end, 22 in.
	testing.expect_value(t, L.buttons[2].x + L.buttons[2].w, L.card.x + L.card.w - 22)
	testing.expect(t, L.buttons[0].x < L.buttons[1].x && L.buttons[1].x < L.buttons[2].x, "order: primary, other, Cancel")
	testing.expect_value(t, L.n_lines, 1)
}

@(test)
question_fits_every_window :: proc(t: ^testing.T) {
	long := "This tab has text that is not saved in a file. If you close it without saving, the text is gone. And a third sentence to make it wrap past three lines at the narrow width."
	for w := f32(360); w <= 1600; w += 8 {
		for h in ([]f32{240, 300, 480, 800}) {
			L := question_layout(q_in(w, h, long), QM, MM)
			win := Rect{0, 0, w, h}
			ok := L.shown && inside(L.card, win)
			for k in 0 ..< L.n {
				ok = ok && inside(L.buttons[k], L.card)
				// Each button's center hits as itself.
				b := L.buttons[k]
				hb, on := question_hit(L, b.x + b.w * 0.5, b.y + b.h * 0.5)
				ok = ok && hb == k && on
				for j in k + 1 ..< L.n {
					a, c := L.buttons[k], L.buttons[j]
					ok = ok && !(a.x < c.x + c.w && c.x < a.x + a.w && a.y < c.y + c.h && c.y < a.y + a.h)
				}
			}
			ok = ok && L.n_lines >= 1 && L.n_lines <= QUESTION_LINES_MAX
			if !ok {
				testing.fail_now(t, fmt.tprintf("%vx%v: card %v buttons %v lines %d", w, h, L.card, L.buttons, L.n_lines))
			}
		}
	}
	// At the floor the three buttons cannot share a row: they stack, full width.
	L := question_layout(q_in(360, 240, long), QM, MM)
	testing.expect(t, L.stacked, "stacked at 360")
	testing.expect_value(t, L.buttons[0].w, L.card.w - 44)
	testing.expect(t, L.cut, "the body gives up lines at 240 tall")
}

@(test)
question_hit_card_and_scrim :: proc(t: ^testing.T) {
	L := question_layout(q_in(1280, 800, "x"), QM, MM)
	b, on := question_hit(L, L.card.x + 3, L.card.y + 3)
	testing.expect(t, b == -1 && on, "the card's padding is the card")
	b, on = question_hit(L, L.card.x - 1, L.card.y + 3)
	testing.expect(t, b == -1 && !on, "one px outside is the scrim")
	// Each button's edges: its first and last pixel are it, one outside is not.
	for k in 0 ..< L.n {
		r := L.buttons[k]
		h0, _ := question_hit(L, r.x, r.y)
		h1, _ := question_hit(L, r.x + r.w - 0.5, r.y + r.h - 0.5)
		hx, _ := question_hit(L, r.x - 0.5, r.y + 1)
		testing.expect(t, h0 == k && h1 == k && hx != k, fmt.tprintf("button %d edges: %d %d %d", k, h0, h1, hx))
	}
}

@(test)
question_wrap_breaks :: proc(t: ^testing.T) {
	out: [8]Question_Line
	s := "aaa bbb ccc"
	n := question_wrap(s, 7 * 7, MM, .Body, out[:]) // 7 chars wide
	testing.expect_value(t, n, 2)
	testing.expect_value(t, s[out[0].lo:out[0].hi], "aaa bbb")
	testing.expect_value(t, s[out[1].lo:out[1].hi], "ccc")
	// A word too long for the line is cut between characters.
	w := "abcdefghij"
	n = question_wrap(w, 4 * 7, MM, .Body, out[:])
	testing.expect_value(t, n, 3)
	testing.expect_value(t, w[out[0].lo:out[0].hi], "abcd")
	testing.expect_value(t, w[out[2].lo:out[2].hi], "ij")
	// '\n' forces a break.
	p := "a\nb"
	n = question_wrap(p, 1000, MM, .Body, out[:])
	testing.expect_value(t, n, 2)
}

@(test)
notice_place :: proc(t: ^testing.T) {
	in_ := Notice_In{win = {0, 0, 1280, 800}, footer_top = 772, icon = true, text = "Could not save notes.txt. The file is read-only.", act_w = {60, 60}, n_acts = 2}
	L := notice_layout(in_, NM, MM)
	testing.expect(t, L.shown)
	testing.expect_value(t, L.card.w, 420)
	testing.expect_value(t, L.card.y + L.card.h, 772 - 16)
	testing.expect_value(t, L.card.x, (1280 - 420) / 2)
	for k in 0 ..< L.n_acts {
		r := L.acts[k]
		h, i := notice_hit(L, r.x + r.w * 0.5, r.y + r.h * 0.5)
		testing.expect(t, h == .Action && i == k, fmt.tprintf("action %d hits as itself (%v %d)", k, h, i))
		testing.expect(t, inside(r, L.card), "action inside the card")
	}
	h, _ := notice_hit(L, L.close.x + 14, L.close.y + 14)
	testing.expect_value(t, h, Notice_Hit.Close)
	// Narrow: the actions go under the text and still fit.
	in_.win = {0, 0, 360, 240}
	in_.footer_top = 212
	L = notice_layout(in_, NM, MM)
	testing.expect(t, inside(L.card, {0, 0, 360, 240}), fmt.tprintf("card %v", L.card))
	for k in 0 ..< L.n_acts {testing.expect(t, inside(L.acts[k], L.card), fmt.tprintf("narrow action %d %v in %v", k, L.acts[k], L.card))}
}
