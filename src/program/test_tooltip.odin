// Layer: program -- `tooltiptest`:
//
//   1. the target: with the pointer on each control that has a tooltip, the
//      anchor is that control's rect from its own layout, and the words are the
//      spec's (a tab's full path, "Not saved. Close tab", "Search commands and
//      tabs (Ctrl+P)", "Menu (Alt)", a footer cell's action);
//   2. THE SEAM: the box that is DRAWN is ui.tooltip_layout's for that anchor, it
//      never covers the anchor, it is inside the window, and every glyph of the
//      label is inside the box -- at three widths and two scales;
//   3. the delay: nothing before 500 ms, the tooltip at 500 ms; a key or a press
//      hides it until the pointer goes to another control; the idle wait is told
//      when it is due;
//   4. nothing while a menu, the palette, the sheet or a question is up, or with
//      a button held.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:time"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	tt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	tt_new_doc :: proc(app: ^App, src, path: string) -> ^Document {
		c := make([]u8, len(src))
		copy(c, transmute([]u8)src)
		d := new(Document)
		d^ = doc_from_content(c, path, .UTF8)
		d.wrap = false
		d.modified = false
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	@(private = "file")
	tt_center :: proc(r: ui.Rect) -> (f32, f32) {return r.x + r.w * 0.5, r.y + r.h * 0.5}

	@(private = "file")
	tt_overlap :: proc(a, b: ui.Rect) -> bool {
		return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
	}

	// Rest the pointer at a point for `ms` of the timer, through the frame's own
	// update (title_pointer's test override is the pointer).
	@(private = "file")
	tt_rest :: proc(app: ^App, h: ^Headless_Gpu, x, y: f32, ms: int, input := false) {
		g_title_pointer_test = [2]i32{i32(x), i32(y)}
		tooltip_update(app, app_active(app), &h.text, &h.window, input)
		if ms > 0 && app.tip.id.kind != .None {app.tip.since = time.tick_add(app.tip.since, -time.Duration(ms) * time.Millisecond)}
	}

	// One control: the target, then the drawn box against its anchor.
	@(private = "file")
	tt_control :: proc(bad: ^int, app: ^App, h: ^Headless_Gpu, what: string, want_anchor: ui.Rect, want_kind: Tip_Kind, want_text: string) {
		W, H := f32(h.window.width), f32(h.window.height)
		x, y := tt_center(want_anchor)
		app.tip = {}
		tt_rest(app, h, x, y, TOOLTIP_DELAY_MS + TOOLTIP_FADE_MS) // opaque
		tip, ok := tooltip_target(app, app_active(app), &h.text, &h.window, x, y)
		tt_chk(bad, ok && tip.id.kind == want_kind && tip.anchor == want_anchor, fmt.tprintf("%s: the anchor is the control's own rect (%v %v, the control %v)", what, tip.id.kind, tip.anchor, want_anchor))
		tt_chk(bad, tip.text == want_text, fmt.tprintf("%s: it says %q (want %q)", what, tip.text, want_text))
		// What the frame draws.
		dl: rd.Draw_List
		rd.begin(&dl, &h.gfx, &h.quads, &h.text)
		tooltip_draw(&dl, &h.text, app, app_active(app), &h.window)
		if len(dl.rects) < 2 {
			tt_chk(bad, false, fmt.tprintf("%s: a box is drawn after the delay (%d rects)", what, len(dl.rects)))
			return
		}
		q := dl.rects[0]
		box := ui.Rect{q.pos.x, q.pos.y, q.size.x, q.size.y}
		m := tooltip_metrics()
		tw := chrome_text_w(&h.text, want_text, UI_SMALL_PX)
		L := ui.tooltip_layout({win = {0, 0, W, H}, anchor = want_anchor, text_w = tw}, m)
		tt_chk(bad, L.shown && box == L.box, fmt.tprintf("%s: the box drawn is the layout's for that anchor (drawn %v, layout %v)", what, box, L.box))
		gap := (box.y - (want_anchor.y + want_anchor.h)) if !L.above else (want_anchor.y - (box.y + box.h))
		tt_chk(bad, !tt_overlap(box, want_anchor) && gap == m.gap, fmt.tprintf("%s: it does not cover its control, and sits %.0f px from it (gap %.0f, above %v)", what, m.gap, gap, L.above))
		tt_chk(bad, box.x >= m.edge && box.x + box.w <= W - m.edge && box.y >= 0 && box.y + box.h <= H, fmt.tprintf("%s: it is inside the window (%v in %.0f x %.0f)", what, box, W, H))
		// With room in the window the label is the whole text, not an ellipsis.
		if tw + 2 * m.pad_x + 2 * m.edge <= W {
			V := tooltip_view_at(app, app_active(app), &h.text, &h.window, x, y)
			tt_chk(bad, V.label == want_text, fmt.tprintf("%s: the window has room, so the label is not cut (%q)", what, V.label))
		}
		out := 0
		for g in dl.glyphs {
			if g.pos.x < box.x || g.pos.x + g.size.x > box.x + box.w || g.pos.y < box.y || g.pos.y + g.size.y > box.y + box.h {out += 1}
		}
		tt_chk(bad, len(dl.glyphs) > 0 && out == 0, fmt.tprintf("%s: every glyph of the label is inside the box (%d glyphs, %d outside)", what, len(dl.glyphs), out))
	}

	tooltip_test :: proc() -> int {
		bad := 0
		fmt.println("tooltiptest:")
		g_theme = theme_dark()
		defer g_title_pointer_test = nil
		// 360 logical px is the window's floor: 540 px at 150 %.
		for width in ([]i32{1280, 480, 360}) {bad += tt_run(width, 720, 1)}
		for width in ([]i32{1280, 720, 540}) {bad += tt_run(width, 720, 1.5)}
		return bad
	}

	@(private = "file")
	tt_run :: proc(width, height: i32, scale: f32) -> (bad: int) {
		fmt.printfln("-- %d x %d at %.0f %% --", width, height, scale * 100)
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		h: Headless_Gpu
		if !headless_gpu_init(&h, width, height, "tooltiptest") {return 1}
		defer headless_gpu_destroy(&h)
		h.window.dpi = u32(96 * scale + 0.5)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		UI_SCALE = scale
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		W, H := f32(width), f32(height)
		t := &h.text
		LONG :: `C:\Users\someone\Documents\projects\a rather long folder name\and another one below it\meeting notes 2026-12-12.md`
		_ = tt_new_doc(&app, "plain\n", "")
		md := tt_new_doc(&app, "# one\n\ntext\n", LONG)
		menu_bar_apply(&app, W)
		plat.gfx_begin_frame(&h.gfx, 0, 0, 0)

		// --- 1 and 2: every control ----------------------------------------------
		B := title_bar(&app, &h.window, t, W)
		for v in B.views {
			if v.slot != app.active {continue}
			tt_control(&bad, &app, &h, "the active tab", v.card, .Tab, LONG)
			tt_control(&bad, &app, &h, "a clean tab's close slot", v.parts.slot, .Tab_Close, "Close tab (Ctrl+W)")
			md.modified = true
			tt_control(&bad, &app, &h, "a dirty tab's close slot", v.parts.slot, .Tab_Close, "Not saved. Close tab")
			md.modified = false
		}
		for v in B.views {
			if app.docs[v.slot].path != "" {continue}
			x, y := tt_center(v.parts.label)
			_, ok := tooltip_target(&app, md, t, &h.window, x, y)
			tt_chk(&bad, !ok, "an untitled tab has no path, and no tooltip")
			// Spec the design: "Untitled" for a new tab (it was "untitled" until 9c).
			tt_chk(&bad, tab_label(&app, app.docs[v.slot]) == "Untitled", fmt.tprintf("a new tab's label is \"Untitled\" (%q)", tab_label(&app, app.docs[v.slot])))
		}
		if B.search_on {tt_control(&bad, &app, &h, "the search button", B.search, .Search, "Search commands and tabs (Ctrl+P)")}
		if B.menu_btn_on {tt_control(&bad, &app, &h, "the menu button", B.menu_btn, .Menu_Button, "Menu (Alt)")}
		if B.plus_on {tt_control(&bad, &app, &h, "the + button", B.plus, .Plus, "New tab (Ctrl+N)")}
		tt_chk(&bad, B.search_on || B.menu_btn_on, "precondition: this width shows the search button or the menu button")
		// The footer's cells, revealed (as the pointer over the footer reveals them).
		app.footer.over = true
		F := doc_footer_layout(&app, md, t, W, H)
		nf := 0
		for &c in F.cells {
			s := footer_cell_tip(&c)
			if s == "" {continue}
			nf += 1
			tt_control(&bad, &app, &h, fmt.tprintf("the footer's %v cell", c.kind), c.o.box, .Footer_Cell, s)
		}
		tt_chk(&bad, nf >= 2, fmt.tprintf("precondition: the footer shows cells with a tooltip (%d)", nf))
		pos_ok := false
		for &c in F.cells {if c.kind == .Position {pos_ok = footer_cell_tip(&c) == "Go to line (Ctrl+G)"}}
		tt_chk(&bad, pos_ok, "the position cell says what a click does, with its chord")

		// A DISABLED control says why: the find card's step buttons
		// when there is nothing to step to. Enabled, they say nothing.
		{
			find_open(md, false, true)
			clear(&md.find.query)
			for r in "zzqq" {find_input_rune(md, r)}
			find_wait(md)
			V := find_card(md, t, W, find_env(&app, md))
			tt_chk(&bad, V.shown && len(md.find.matches) == 0 && !find_can_step(md, V.env), "precondition: a query with no results dims Previous and Next")
			tt_control(&bad, &app, &h, "the dimmed Next button", V.next, .Find_Step, "No matches")
			tt_control(&bad, &app, &h, "the dimmed Previous button", V.prev, .Find_Step, "No matches")
			clear(&md.find.query)
			find_recompute(md)
			find_wait(md)
			V = find_card(md, t, W, find_env(&app, md))
			tt_control(&bad, &app, &h, "Next with an empty query", V.next, .Find_Step, "Type the text to find")
			for r in "e" {find_input_rune(md, r)}
			find_wait(md)
			V = find_card(md, t, W, find_env(&app, md))
			tt_chk(&bad, len(md.find.matches) > 0, "precondition: a query with results")
			// Every control without words says what it does and its key, in both shapes.
			tt_control(&bad, &app, &h, "Next", V.next, .Find_Step, "Next match (F3)")
			tt_control(&bad, &app, &h, "Previous", V.prev, .Find_Step, "Previous match (Shift+F3)")
			tt_control(&bad, &app, &h, "the Options button", V.options, .Find_Ctl, "Search options")
			tt_control(&bad, &app, &h, "the card's x", V.close, .Find_Ctl, "Close (Esc)")
			find_toggle_case(md)
			find_set_filter(md, true)
			find_wait(md)
			menu_bar_apply(&app, W)
			V = find_card(md, t, W, find_env(&app, md))
			tt_chk(&bad, V.bar && V.n_chips == 1, "precondition: the filter bar with one chip")
			tt_control(&bad, &app, &h, "the bar's end button", V.close, .Find_Ctl, "Show all lines (Esc)")
			tt_control(&bad, &app, &h, "the switch", V.sw, .Find_Ctl, "Show 3 lines above and below each match (Alt+X)")
			tt_control(&bad, &app, &h, "a chip's x", V.chips[0].x, .Find_Ctl, "Turn off Match case (Alt+C)")
			find_toggle_case(md)
			find_close(md)
		}

		// --- 3. the delay ---------------------------------------------------------
		anchor := B.search if B.search_on else B.menu_btn
		x, y := tt_center(anchor)
		app.tip = {}
		tt_rest(&app, &h, x, y, 0)
		ms, owed := tooltip_wait_ms(&app)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown && owed && ms > TOOLTIP_DELAY_MS - 50 && ms <= TOOLTIP_DELAY_MS + 1, fmt.tprintf("the pointer has just arrived: nothing yet, and the idle wait is told when (%d ms)", ms))
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS - 20)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "at 480 ms: nothing yet")
		tt_rest(&app, &h, x, y, 20)
		// The fade: due at 500 ms with opacity 0, opaque 50 ms later,
		// and a frame is owed all the way there.
		ms, owed = tooltip_wait_ms(&app)
		a0 := tooltip_alpha(&app)
		tt_chk(&bad, tooltip_view(&app, md, t, &h.window).shown && owed && ms <= 16 && a0 < 0.2, fmt.tprintf("at 500 ms: the tooltip is due, nearly transparent, and a frame is owed (alpha %.2f, wait %d ms)", a0, ms))
		tt_rest(&app, &h, x, y, 25)
		a1 := tooltip_alpha(&app)
		{
			dl: rd.Draw_List
			rd.begin(&dl, &h.gfx, &h.quads, &h.text)
			tooltip_draw(&dl, t, &app, md, &h.window)
			drawn_a := dl.rects[0].color.a if len(dl.rects) > 0 else -1
			tt_chk(&bad, a1 > 0.4 && a1 < 0.7 && abs(drawn_a - g_theme[.Bg_Raised].a * a1) < 0.05, fmt.tprintf("at 525 ms: half way, and the box is drawn at that opacity (alpha %.2f, drawn %.2f)", a1, drawn_a))
		}
		tt_rest(&app, &h, x, y, 30)
		_, owed = tooltip_wait_ms(&app)
		tt_chk(&bad, tooltip_alpha(&app) == 1 && !owed, "at 555 ms: opaque, and no wait is owed")
		g_motion = false
		app.tip = {}
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS)
		_, owed = tooltip_wait_ms(&app)
		tt_chk(&bad, tooltip_alpha(&app) == 1 && !owed, "with Windows' animations off: opaque at 500 ms, no fade")
		g_motion = true
		tt_rest(&app, &h, x, y, TOOLTIP_FADE_MS)
		tt_rest(&app, &h, x, y, 0, true)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "a key or a press hides it")
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS * 4)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "...and it stays hidden while the pointer rests on the same control")
		for v in B.views {
			if v.slot != app.active {continue}
			vx, vy := tt_center(v.card)
			tt_rest(&app, &h, vx, vy, 0)
			tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown && app.tip.id.kind == .Tab, "the pointer goes to another control: the timer starts again")
			tt_rest(&app, &h, vx, vy, TOOLTIP_DELAY_MS)
			tt_chk(&bad, tooltip_view(&app, md, t, &h.window).shown, "...and that control's tooltip shows after its own 500 ms")
		}
		tt_rest(&app, &h, W * 0.5, H * 0.5, TOOLTIP_DELAY_MS)
		tt_chk(&bad, app.tip == {} && !tooltip_view(&app, md, t, &h.window).shown, "the pointer over the text: no tooltip, no timer")

		// --- 4. never under a surface that owns the window -------------------------
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS)
		tt_chk(&bad, tooltip_view(&app, md, t, &h.window).shown, "precondition: the tooltip shows")
		kb := app.footer.focus
		palette_open(&app)
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "with the palette open: none")
		palette_close(&app)
		menu_open_at(&app, 0)
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "with a menu open: none")
		menu_close(&app)
		h.window.mouse_down = true
		tt_rest(&app, &h, x, y, TOOLTIP_DELAY_MS)
		tt_chk(&bad, !tooltip_view(&app, md, t, &h.window).shown, "with a button held: none")
		h.window.mouse_down = false
		tt_chk(&bad, app.footer.focus == kb && app.focus == {}, "a tooltip never moves the keyboard focus")
		return
	}
}
