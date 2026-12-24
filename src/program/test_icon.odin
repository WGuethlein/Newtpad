#+build-project-name !product
// Layer: program -- `icontest`'s half for the UI design / the design: the application
// icon and the app mark in the title row are ONE drawing.
//
// icontest (test_modes.odin) decodes the committed src/platform/newtpad.ico.
// For every entry, icon_entry_check holds its pixels against ui.app_mark_layout
// at that size: every pixel of a text line is in a line's rect and every pixel
// of those rects is a text line's, the same for the caret, the border is on the
// paper's edge, the corners are transparent. So an .ico that was not
// regenerated after the drawing changed fails here, and so does a generator
// with its own idea of a rectangle.
//
// icon_mark_frame_check then draws the window's mark (mark_draw) into a real
// frame at 100 % in the Light theme, whose Accent is the icon's caret color,
// and compares it with the 16 px entry, pixel for pixel.
package main

import "core:fmt"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	ic_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-6s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ic_is :: proc(rgba: []u8, size, x, y: int, c: [3]u8) -> bool {
		i := (y * size + x) * 4
		return rgba[i] == c.r && rgba[i + 1] == c.g && rgba[i + 2] == c.b && rgba[i + 3] == 255
	}

	@(private = "file")
	ic_in :: proc(r: ui.Rect, x, y: int) -> bool {
		return f32(x) >= r.x && f32(x) < r.x + r.w && f32(y) >= r.y && f32(y) < r.y + r.h
	}

	// One decoded entry (top-down RGBA, size x size) against the producer.
	icon_entry_check :: proc(bad: ^int, size: int, rgba: []u8) {
		if len(rgba) < size * size * 4 {
			ic_chk(bad, false, fmt.tprintf("%dpx: decoded", size))
			return
		}
		M := ui.app_mark_layout({0, 0, f32(size), f32(size)}, ui.app_icon_border(size))
		ink_out, ink_miss, caret_out, caret_miss := 0, 0, 0, 0
		for y in 0 ..< size {
			for x in 0 ..< size {
				in_line := ic_in(M.line1, x, y) || ic_in(M.line2, x, y)
				in_caret := ic_in(M.caret, x, y)
				is_ink := ic_is(rgba, size, x, y, ui.APP_MARK_INK)
				is_caret := ic_is(rgba, size, x, y, ui.APP_MARK_CARET)
				if is_ink && !in_line {ink_out += 1}
				if in_line && !is_ink {ink_miss += 1}
				if is_caret && !in_caret {caret_out += 1}
				if in_caret && !is_caret {caret_miss += 1}
			}
		}
		ic_chk(bad, ink_out == 0 && ink_miss == 0, fmt.tprintf("%dpx: the two text lines #8A8076 are the layout's rects %v and %v (%d px outside, %d missing)", size, M.line1, M.line2, ink_out, ink_miss))
		ic_chk(bad, caret_out == 0 && caret_miss == 0, fmt.tprintf("%dpx: the caret #B0542A is the layout's rect %v (%d px outside, %d missing)", size, M.caret, caret_out, caret_miss))
		// The lines are above the caret, and all three start at one x.
		ic_chk(bad, M.line1.y + M.line1.h <= M.line2.y && M.line2.y + M.line2.h <= M.caret.y && M.line1.x == M.line2.x && M.line2.x == M.caret.x, fmt.tprintf("%dpx: line, line, caret, top to bottom, on one left edge", size))
		// The border: the paper's edge at mid-height and mid-width, and the fill
		// just inside it.
		p, b := M.paper, int(M.border)
		mx, my := int(p.x + p.w * 0.5), int(p.y + p.h * 0.5)
		edge_ok, fill_ok := true, true
		for k in 0 ..< b {
			if !ic_is(rgba, size, int(p.x) + k, my, ui.APP_MARK_EDGE) {edge_ok = false}
			if !ic_is(rgba, size, int(p.x + p.w) - 1 - k, my, ui.APP_MARK_EDGE) {edge_ok = false}
			if !ic_is(rgba, size, mx, int(p.y) + k, ui.APP_MARK_EDGE) {edge_ok = false}
			if !ic_is(rgba, size, mx, int(p.y + p.h) - 1 - k, ui.APP_MARK_EDGE) {edge_ok = false}
		}
		if !ic_is(rgba, size, int(p.x) + b, int(M.caret.y), ui.APP_MARK_PAPER) {fill_ok = false}
		if !ic_is(rgba, size, int(p.x + p.w) - 1 - b, my, ui.APP_MARK_PAPER) {fill_ok = false}
		ic_chk(bad, edge_ok && fill_ok, fmt.tprintf("%dpx: a %d px #B9B0A2 border on the paper's edge %v, #F2EBE0 inside it", size, b, p))
		// Nothing outside the paper, and the paper's corners are cut.
		outside := 0
		for y in 0 ..< size {
			for x in 0 ..< size {
				if !ic_in(p, x, y) && rgba[(y * size + x) * 4 + 3] != 0 {outside += 1}
			}
		}
		corner := rgba[(int(p.y) * size + int(p.x)) * 4 + 3]
		ic_chk(bad, outside == 0 && corner < 128, fmt.tprintf("%dpx: nothing is drawn outside the paper (%d px), and its corner pixel is cut (alpha %d)", size, outside, corner))
	}

	// The 16 px entry against the mark the title row draws.
	icon_mark_frame_check :: proc(bad: ^int, rgba16: []u8) {
		W :: 32
		h: Headless_Gpu
		if !headless_gpu_init(&h, W, W, "icontest") {
			ic_chk(bad, false, "an offscreen device came up")
			return
		}
		defer headless_gpu_destroy(&h)
		saved_theme, saved_scale := g_theme, UI_SCALE
		defer {g_theme = saved_theme;UI_SCALE = saved_scale}
		g_theme = theme_light()
		UI_SCALE = 1
		BG :: [3]f32{0.2, 0.3, 0.9} // a color the mark does not hold
		plat.text_frame_begin(&h.gfx, &h.text)
		plat.gfx_begin_frame(&h.gfx, BG.r, BG.g, BG.b)
		dl: rd.Draw_List
		rd.begin(&dl, &h.gfx, &h.quads, &h.text)
		OX, OY :: 8, 8
		mark_draw(&dl, {OX, OY, 16, 16})
		rd.flush(&dl)
		plat.gfx_end_frame(&h.gfx, 0)
		px, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		ic_chk(bad, g_theme[.Accent] == [4]f32{f32(ui.APP_MARK_CARET.r) / 255, f32(ui.APP_MARK_CARET.g) / 255, f32(ui.APP_MARK_CARET.b) / 255, 1}, "the Light theme's Accent is the icon's caret color #B0542A")
		// Every pixel of the entry that is one whole color (not a blended corner)
		// is that color in the frame; every transparent one is the background.
		same, differ, first := 0, 0, ""
		for y in 0 ..< 16 {
			for x in 0 ..< 16 {
				i := (y * 16 + x) * 4
				a := rgba16[i + 3]
				if a != 0 && a != 255 {continue}
				j := ((y + OY) * W + (x + OX)) * 4
				want := [3]u8{rgba16[i], rgba16[i + 1], rgba16[i + 2]}
				if a == 0 {
					bg := BG
					want = {u8(int(bg.r * 255 + 0.5)), u8(int(bg.g * 255 + 0.5)), u8(int(bg.b * 255 + 0.5))}
				}
				got := [3]u8{px[j + 2], px[j + 1], px[j]}
				d := abs(int(got.r) - int(want.r)) + abs(int(got.g) - int(want.g)) + abs(int(got.b) - int(want.b))
				// A corner pixel the icon cuts whole and the GPU blends, or the other
				// way round, is not a different drawing: only the four corner pixels
				// of the paper may differ so.
				M := ui.app_mark_layout({0, 0, 16, 16}, 1)
				cx := f32(x) < M.paper.x + M.radius || f32(x) >= M.paper.x + M.paper.w - M.radius
				cy := f32(y) < M.paper.y + M.radius || f32(y) >= M.paper.y + M.paper.h - M.radius
				// The paper's outermost ring: the GPU's rounded rect is anti-aliased
				// along its straight sides too (about 90 % cover), the icon's is not.
				// Still the border's color, not the paper's (178 away) or nothing.
				// The ring inside it is the fill's own edge: the same, over the border
				// (up to about 32 away from the paper; the border itself is 178 away).
				ring := f32(x) == M.paper.x || f32(x) == M.paper.x + M.paper.w - 1 || f32(y) == M.paper.y || f32(y) == M.paper.y + M.paper.h - 1
				ring2 := f32(x) == M.paper.x + 1 || f32(x) == M.paper.x + M.paper.w - 2 || f32(y) == M.paper.y + 1 || f32(y) == M.paper.y + M.paper.h - 2
				if d <= (60 if ring else (40 if ring2 else 6)) {
					same += 1
				} else if !(cx && cy) {
					differ += 1
					if first == "" {first = fmt.tprintf(" -- first at (%d,%d): icon %v, window %v", x, y, want, got)}
				}
			}
		}
		ic_chk(bad, differ == 0 && same > 200, fmt.tprintf("the 16 px entry is the mark the title row draws at 100 %%, pixel for pixel (%d the same, %d different%s)", same, differ, first))
	}
}
