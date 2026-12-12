// Layer: program -- `emptyhinttest` (Hearth batch 9b; UI spec §15): the empty
// tab's one hint line, through real frames.
//
//   1. a new untitled tab draws the line on the SECOND text row, from the text
//      origin, with the words and the chord the keymap has for Open;
//   2. it goes with the first character and comes back with nothing else on
//      screen changed; an empty file that has a name never shows it;
//   3. the line is inside the editor at a narrow window (ellipsised, not cut by
//      the edge).
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	eh_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// The glyphs of one frame whose centre is on text row `row` (inside the
	// editor's rows, right of the gutter).
	@(private = "file")
	eh_row_glyphs :: proc(rc: ^Render_Ctx, row: int) -> (n: int, x0, x1: f32) {
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(rc, false)
		plat.draw_capture(&glyphs)
		render_frame(rc, false)
		plat.draw_capture(nil)
		y0 := row_rect_y(rc.px, row)
		y1 := y0 + line_height(rc.px)
		x0, x1 = 1e9, -1e9
		for g in glyphs {
			if g.size.x <= 0 {continue}
			cy := g.pos.y + g.size.y * 0.5
			if cy < y0 || cy >= y1 || g.pos.x < GUTTER.clip_x {continue}
			n += 1
			x0 = min(x0, g.pos.x)
			x1 = max(x1, g.pos.x + g.size.x)
		}
		return
	}

	empty_hint_test :: proc() -> int {
		bad := 0
		fmt.println("emptyhinttest:")
		g_theme = theme_dark()
		for width in ([]i32{1280, 360}) {
			fmt.printfln("-- %d x 600 --", width)
			h: Headless_Gpu
			if !headless_gpu_init(&h, width, 600, "emptyhinttest") {return bad + 1}
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
			metrics_recompute(&rc)
			W := f32(width)
			app_new_scratch(&app)
			d := app_active(&app)
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			menu_bar_apply(&app, W)

			E := empty_hint(&app, d, &h.text, W, rc.px, rc.char_w)
			chord := command_chord(.Tab_Open)
			want := fmt.tprintf("Type, or drop a file here · %s to open", chord)
			eh_chk(&bad, E.shown && E.box.y == row_rect_y(rc.px, 1) && E.box.x == col_x(rc.char_w, 0, 0), fmt.tprintf("a new tab: the hint is on the second row, at the text origin (%v)", E.box))
			if width >= 1280 {
				eh_chk(&bad, E.text == want && chord == "Ctrl+O", fmt.tprintf("it says %q", E.text))
			} else {
				eh_chk(&bad, strings.has_prefix(E.text, "Type, or drop") && chrome_text_w(&h.text, E.text, UI_PX) <= E.box.w, fmt.tprintf("narrow: the line is fitted to the editor (%q in %.0f px)", E.text, E.box.w))
			}
			n, x0, x1 := eh_row_glyphs(&rc, 1)
			right := doc_editor_right(d, W, app.settings.split_frac)
			eh_chk(&bad, n >= 10 && x0 >= E.box.x - 1 && x1 <= right, fmt.tprintf("the frame draws it there, inside the editor (%d glyphs, x %.0f..%.0f, editor right %.0f)", n, x0, x1, right))
			n0, _, _ := eh_row_glyphs(&rc, 0)
			eh_chk(&bad, n0 == 0, fmt.tprintf("...and nothing on the first row but the caret (%d glyphs)", n0))

			// The first character: the hint goes.
			doc_insert_rune(d, 'a')
			n, _, _ = eh_row_glyphs(&rc, 1)
			eh_chk(&bad, !empty_hint(&app, d, &h.text, W, rc.px, rc.char_w).shown && n == 0, fmt.tprintf("after the first character it is gone (%d glyphs on the second row)", n))
			// Back to nothing (Backspace): it is an empty untitled tab again.
			doc_backspace(d)
			n, _, _ = eh_row_glyphs(&rc, 1)
			eh_chk(&bad, n >= 10, fmt.tprintf("the character deleted again: the hint is back (%d glyphs)", n))
			// A file with a name is not "a new tab", even when it is empty.
			named := new(Document)
			named^ = doc_from_content(make([]u8, 0), `C:\x\empty.txt`, .UTF8)
			app_activate(&app, app_add(&app, named))
			for !doc_index_done(named) {time.sleep(time.Millisecond)}
			n, _, _ = eh_row_glyphs(&rc, 1)
			eh_chk(&bad, !empty_hint_shown(named) && n == 0, fmt.tprintf("an empty file that has a name shows no hint (%d glyphs)", n))

			active_render_ctx = nil
			app_destroy(&app)
			headless_gpu_destroy(&h)
			free_all(context.temp_allocator)
		}
		return bad
	}
}
