// Layer: program -- `padtest` (Hearth batch 9c; UI spec §2.3, §8): the editor's
// padding, 20 above the first row and 24 at the sides, in real frames -- and
// the preview pane, which must NOT have moved (its page is frozen against
// Obsidian).
//
//   1. the first text row starts 20 logical px below the chrome and the text
//      24 from the left, at three scales; the glyphs of the frame are there;
//   2. THE SEAM: the row a press lands on is the row drawn there, at each row's
//      first and last pixel;
//   3. the preview pane's top is 16 logical px below the chrome, in Split and
//      in Read, as it was before the editor's padding grew.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	pd_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	pad_test :: proc() -> int {
		bad := 0
		fmt.println("padtest:")
		g_theme = theme_dark()
		for dpi in ([]u32{96, 120, 144}) {bad += pd_run(dpi)}
		return bad
	}

	@(private = "file")
	pd_run :: proc(dpi: u32) -> (bad: int) {
		free_all(context.temp_allocator)
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 720, "padtest") {return 1}
		defer headless_gpu_destroy(&h)
		h.window.dpi = dpi
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		s := f32(dpi) / 96
		tag := fmt.tprintf("%d %%", int(s * 100 + 0.5))
		whole :: proc(v: f32) -> f32 {return f32(int(v + 0.5))}
		t := &h.text

		src := "first row\nsecond row\nthird row\n"
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, "a.txt", .UTF8)
		d.wrap = false
		app_activate(&app, app_add(&app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		menu_bar_apply(&app, 1280)

		// --- 1. the numbers, and the frame -------------------------------------------
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(&rc, false)
		plat.draw_capture(&glyphs)
		render_frame(&rc, false)
		plat.draw_capture(nil)
		px := rc.px
		top := row_rect_y(px, 0)
		pd_chk(&bad, top == CHROME_TOP + whole(20 * s), fmt.tprintf("%s: the first row starts 20 px below the chrome (%.0f, chrome %.0f)", tag, top, CHROME_TOP))
		pd_chk(&bad, col_x(rc.char_w, 0, 0) == whole(24 * s), fmt.tprintf("%s: the text starts 24 px from the left (%.0f)", tag, col_x(rc.char_w, 0, 0)))
		// The first row's glyphs: inside the row's box, starting at the text origin.
		gx, gy0, gy1, n := f32(1e9), f32(1e9), f32(-1e9), 0
		for g in glyphs {
			if g.size.x <= 0 || g.pos.y < CHROME_TOP || g.pos.y >= top + line_height(px) {continue}
			n += 1
			gx, gy0, gy1 = min(gx, g.pos.x), min(gy0, g.pos.y), max(gy1, g.pos.y + g.size.y)
		}
		pd_chk(&bad, n >= 8 && gy0 >= top && gy1 <= top + line_height(px) && gx >= col_x(rc.char_w, 0, 0) - 1 && gx < col_x(rc.char_w, 1, 0), fmt.tprintf("%s: the frame draws the first row inside it (%d glyphs, y %.0f..%.0f in %.0f..%.0f, x from %.0f)", tag, n, gy0, gy1, top, top + line_height(px), gx))
		pd_chk(&bad, table_grid_top() == top, fmt.tprintf("%s: the table grid starts where the rows do (%.0f)", tag, table_grid_top()))

		// --- 2. drawn row == clicked row ---------------------------------------------
		seam := 0
		for k in 0 ..< 3 {
			y0 := row_rect_y(px, k)
			if row_at_y(px, y0) != k || row_at_y(px, y0 + line_height(px) - 1) != k {seam += 1}
			if k > 0 && row_at_y(px, y0 - 1) != k - 1 {seam += 1}
			pos := doc_pos_at(d, t, i32(col_x(rc.char_w, 0, 0) + 1), i32(y0 + 1), px, rc.char_w, 20)
			if base_line_of(d, pos) != k {seam += 1}
		}
		pd_chk(&bad, seam == 0, fmt.tprintf("%s: a press on each row's first and last pixel is that row (%d wrong)", tag, seam))

		// --- 3. the preview has not moved ---------------------------------------------
		msrc := "# Title\n\ntext\n"
		mbuf := make([]u8, len(msrc))
		copy(mbuf, msrc)
		md := new(Document)
		md^ = doc_from_content(mbuf, "a.md", .UTF8)
		app_activate(&app, app_add(&app, md))
		for !doc_index_done(md) {time.sleep(time.Millisecond)}
		want_top := CHROME_TOP + whole(16 * s)
		for mode in ([]Md_Mode{.Split, .Preview}) {
			md.md_mode = mode
			_, _, ytop, _, ok := md_pane_box(md, 1280, 720, app.settings.split_frac)
			pd_chk(&bad, ok && ytop == want_top, fmt.tprintf("%s %v: the preview pane's top is still 16 px below the chrome (%.0f, want %.0f)", tag, mode, ytop, want_top))
		}
		md.md_mode = .Off
		return
	}

	// The 0-based line a byte offset is on (three short lines: a newline count).
	@(private = "file")
	base_line_of :: proc(d: ^Document, pos: int) -> int {
		n := 0
		for i in 0 ..< min(pos, d.pt.length) {
			if doc_byte(d, i) == '\n' {n += 1}
		}
		return n
	}
}
