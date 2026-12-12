// Layer: program -- `logrowtest` (Hearth batch 9c; UI spec §8): log error rows,
// through real frames.
//
//   1. in a Log tab the rows whose level token is ERROR, FATAL or CRITICAL --
//      and only those -- get the Log_Error_Row tint, from the left edge to the
//      editor's right, in the PIXELS of the frame;
//   2. that token's glyphs are drawn in Danger, and no other glyph is;
//   3. the selection is drawn over the tint; the gutter's cover strip does not
//      erase the tint's left end;
//   4. a Plain Text tab with the same words gets neither;
//   5. every visual row of a wrapped error line is tinted; the filter view's
//      rows are tinted by their own lines.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	lr_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	LR_LOG :: "2026-01-01 10:00:00 INFO start\n2026-01-01 10:00:01 ERROR disk full\n2026-01-01 10:00:02 WARN retry\n2026-01-01 10:00:03 FATAL out of memory\n2026-01-01 10:00:04 CRITICAL lost quorum\n2026-01-01 10:00:05 INFO said \"ERROR\" quietly\n2026-01-01 10:00:06 DEBUG ERRORCODE=5\n"

	@(private = "file")
	lr_doc :: proc(app: ^App, src, name: string, wrap := false) -> ^Document {
		buf := make([]u8, len(src))
		copy(buf, src)
		d := new(Document)
		d^ = doc_from_content(buf, name, .UTF8)
		d.wrap = wrap
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	@(private = "file")
	Lr_Frame :: struct {
		px:     []u8,
		w, h:   int,
		glyphs: [dynamic]plat.Text_Instance,
	}

	@(private = "file")
	lr_frame :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> (f: Lr_Frame) {
		f.glyphs = make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(rc, false)
		plat.draw_capture(&f.glyphs)
		render_frame(rc, false)
		plat.draw_capture(nil)
		f.px, _ = plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		f.w, f.h = int(h.gfx.width), int(h.gfx.height)
		return
	}

	@(private = "file")
	lr_is :: proc(f: Lr_Frame, x, y: f32, c: [4]f32) -> bool {
		xi, yi := int(x), int(y)
		if xi < 0 || yi < 0 || xi >= f.w || yi >= f.h {return false}
		i := (yi * f.w + xi) * 4
		near :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 3}
		return near(f.px[i + 2], c.r) && near(f.px[i + 1], c.g) && near(f.px[i], c.b)
	}

	// The glyphs of colour `c` whose centre is on text row `row`.
	@(private = "file")
	lr_glyphs :: proc(f: Lr_Frame, px: f32, row: int, c: [4]f32) -> (n: int) {
		y0 := row_rect_y(px, row)
		y1 := y0 + line_height(px)
		for g in f.glyphs {
			cy := g.pos.y + g.size.y * 0.5
			if g.size.x <= 0 || cy < y0 || cy >= y1 {continue}
			if g.color == c {n += 1}
		}
		return
	}

	log_row_test :: proc() -> int {
		bad := 0
		fmt.println("logrowtest:")
		g_theme = theme_dark()
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 600, "logrowtest") {return 1}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		W := f32(1280)
		t := &h.text
		tint, danger, canvas := g_theme[.Log_Error_Row], g_theme[.Danger], doc_canvas_clear()
		lr_chk(&bad, tint != canvas && danger != g_theme[.Syn_Keyword], "precondition: the tint is not the canvas, Danger is not the keyword colour")

		// --- 1 and 2: a Log tab ------------------------------------------------------
		d := lr_doc(&app, LR_LOG, "server.log")
		menu_bar_apply(&app, W)
		lr_chk(&bad, d.file_type == .Log && log_rows_on(d), fmt.tprintf("server.log is the Log type (%v)", d.file_type))
		f := lr_frame(&rc, &h)
		px := rc.px
		want := [7]bool{false, true, false, true, true, false, false}
		words := [7]int{0, 5, 0, 5, 8, 0, 0}
		q: [32]plat.Quad
		nq := log_error_rects(d, t, px, W, 20, q[:])
		rows_ok := nq == 3
		if rows_ok {
			k := 0
			for w, row in want {
				if !w {continue}
				if q[k].pos.y != row_rect_y(px, row) || q[k].pos.x != 0 || q[k].size.y != line_height(px) {rows_ok = false}
				k += 1
			}
		}
		lr_chk(&bad, rows_ok, fmt.tprintf("the producer names rows 1, 3 and 4 and no other (%d rects)", nq))
		right := doc_editor_right(d, W, app.settings.split_frac) - SCROLLBAR_W - 4
		pix_bad, glyph_bad, first := 0, 0, ""
		for w, row in want {
			y := row_rect_y(px, row) + line_height(px) * 0.5
			on_r, on_l := lr_is(f, right, y, tint), lr_is(f, 2, y, tint)
			if on_r != w || on_l != w || (!w && !lr_is(f, right, y, canvas)) {
				pix_bad += 1
				if first == "" {first = fmt.tprintf("row %d: tint at the right %v, at the left %v, want %v", row, on_r, on_l, w)}
			}
			if n := lr_glyphs(f, px, row, danger); n != words[row] {
				glyph_bad += 1
				if first == "" {first = fmt.tprintf("row %d: %d Danger glyphs, want %d", row, n, words[row])}
			}
		}
		lr_chk(&bad, pix_bad == 0, fmt.tprintf("the frame tints the ERROR, FATAL and CRITICAL rows edge to edge, and only them (%d wrong%s%s)", pix_bad, " -- " if pix_bad > 0 else "", first if pix_bad > 0 else ""))
		lr_chk(&bad, glyph_bad == 0, fmt.tprintf("the level token is drawn in Danger, and no other glyph is (%d rows wrong%s%s)", glyph_bad, " -- " if glyph_bad > 0 && pix_bad == 0 else "", first if glyph_bad > 0 && pix_bad == 0 else ""))
		// A quoted "ERROR" and ERRORCODE are not level tokens: rows 5 and 6 stay plain.
		lr_chk(&bad, !want[5] && !want[6] && lr_glyphs(f, px, 5, danger) == 0, "a quoted \"ERROR\" on an INFO line tints nothing and colours nothing")

		// --- 3: the selection is over the tint; the gutter keeps the tint's left end ---
		doc_select_all(d)
		f = lr_frame(&rc, &h)
		sy := row_rect_y(px, 1) + line_height(px) * 0.5
		// Column 10 is the space between the date and the time: no glyph ink.
		sx_ := col_x(rc.char_w, 10, 0) + rc.char_w * 0.5
		lr_chk(&bad, lr_is(f, sx_, sy, g_theme[.Selection_Doc]) && lr_is(f, right, sy, tint), "selected: the selection is drawn over the tint, and the tint still runs past it")
		d.anchor, d.cursor = 0, 0
		app.settings.gutter = true
		f = lr_frame(&rc, &h)
		lr_chk(&bad, GUTTER.clip_x > 0 && lr_is(f, 2, sy, tint) && lr_is(f, 2, row_rect_y(px, 0) + line_height(px) * 0.5, canvas), fmt.tprintf("with line numbers on, the tint still starts at the left edge (gutter %.0f px)", GUTTER.clip_x))
		app.settings.gutter = false
		// Panned: the cover strip repaints the left margin with the canvas, and the
		// tint's left end is put back from the same producer.
		d.h_scroll = 4
		f = lr_frame(&rc, &h)
		lr_chk(&bad, H_SCROLL == 4 && lr_is(f, 2, sy, tint) && lr_is(f, 2, row_rect_y(px, 0) + line_height(px) * 0.5, canvas), fmt.tprintf("panned %d columns, the tint still starts at the left edge", H_SCROLL))
		d.h_scroll = 0

		// --- 4: not a log -------------------------------------------------------------
		// (The same LINES in a .txt would be sniffed as a log, and rightly tinted.)
		p := lr_doc(&app, "ERROR is a word in this sentence\nand FATAL is another\nCRITICAL too\n", "notes.txt")
		f = lr_frame(&rc, &h)
		any_tint, any_danger := false, 0
		for row in 0 ..< 3 {
			if lr_is(f, right, row_rect_y(px, row) + line_height(px) * 0.5, tint) {any_tint = true}
			any_danger += lr_glyphs(f, px, row, danger)
		}
		lr_chk(&bad, p.file_type != .Log && !any_tint && any_danger == 0 && log_error_rects(p, t, px, W, 20, q[:]) == 0, fmt.tprintf("the same words in a %v tab: no tint, no Danger (%d glyphs)", p.file_type, any_danger))

		// --- 5: a wrapped error line, and the filter view --------------------------------
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, "10:00 INFO short\n10:01 ERROR ")
		for _ in 0 ..< 60 {strings.write_string(&sb, "lorem ipsum ")}
		strings.write_string(&sb, "\n10:02 INFO after\n")
		wd := lr_doc(&app, strings.to_string(sb), "wrap.log", true)
		f = lr_frame(&rc, &h)
		// The rows of line 2, counted from the draw's own walk.
		line2 := len("10:00 INFO short\n")
		n_rows, last_row := 0, -1
		{
			it := visible_begin(wd, t, 20)
			for {
				row, _, _, _, _, _, ok := visible_next(&it)
				if !ok {break}
				if it.line_st == line2 {
					n_rows += 1
					last_row = row
				}
			}
		}
		nq = log_error_rects(wd, t, px, W, 20, q[:])
		lr_chk(&bad, doc_wraps(wd) && n_rows >= 3 && nq == n_rows, fmt.tprintf("a wrapped ERROR line: every one of its %d rows is tinted (%d rects)", n_rows, nq))
		lr_chk(&bad, last_row > 0 && lr_is(f, right, row_rect_y(px, last_row) + line_height(px) * 0.5, tint) && lr_is(f, right, row_rect_y(px, last_row + 1) + line_height(px) * 0.5, canvas), "...its last row is tinted in the frame, and the INFO row after it is not")

		app_activate(&app, 0)
		find_open(d, false, true)
		for r in "10:00" {find_input_rune(d, r)}
		find_set_filter(d, true)
		find_recompute(d)
		find_wait(d)
		nq = log_error_rects(d, t, px, W, 20, q[:])
		lr_chk(&bad, doc_filtering(d) && nq == 3, fmt.tprintf("the filter view: its ERROR, FATAL and CRITICAL rows are tinted (%d rects of %d rows)", nq, filter_row_count(d)))
		return bad
	}
}
