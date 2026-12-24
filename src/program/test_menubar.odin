#+build-project-name !product
// Layer: program -- `menubartest` (Hearth, the owed items; the UI design, the design):
// a list panel's scrollbar, DRAWN against CLICKABLE, in real frames.
//
// A menu taller than its window scrolls, and its bar is ui.scrollbar_layout's
// (through ui.panel_scrollbar). For a bar menu, a submenu under the ☰ root, and
// the palette's list, at three window sizes and three scales:
//
//   1. the thumb's PIXELS in the presented frame are the layout's thumb rect:
//      8 wide, 3 from the panel's inner edge, never shorter than 24;
//   2. every drawn thumb pixel, and the lane to its last pixel, is that level's
//      bar to menu_bar_at (the press and the hover color both ask it), no pixel
//      beside the lane is, and no row answers in the lane;
//   3. a press on the drawn thumb, held still, does not move the list; dragged
//      to the end it reaches the last top; a submenu's bar drags its own list;
//   4. hovered the thumb is Text_Muted and dragged Text_Secondary, on the same
//      rect.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:os"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	mb_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Mb_Frame :: struct {
		px:   []u8,
		w, h: int,
	}

	@(private = "file")
	mb_frame :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> Mb_Frame {
		render_frame(rc, false)
		render_frame(rc, false)
		buf, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		// NEWTPAD_MENUBAR_SHOTS=<dir>: every frame the mode reads, as a BMP.
		if dir := os.get_env("NEWTPAD_MENUBAR_SHOTS", context.temp_allocator); dir != "" {
			@(static) k := 0
			bmp_write(fmt.tprintf("%s\\mb-%03d.bmp", dir, k), buf, int(h.gfx.width), int(h.gfx.height))
			k += 1
		}
		return {buf, int(h.gfx.width), int(h.gfx.height)}
	}

	// The bounding box, inside `r`, of the pixels that are nearer to `c` than to
	// the panel's fill (a rounded thumb's edge pixels are anti-aliased). `n`
	// counts the pixels that are `c` itself.
	@(private = "file")
	mb_box :: proc(f: Mb_Frame, r: ui.Rect, c, bg: [4]f32) -> (b: ui.Rect, n: int) {
		x0, y0, x1, y1 := 1 << 30, 1 << 30, -1, -1
		for y in int(r.y) ..< int(r.y + r.h + 0.999) {
			for x in int(r.x) ..< int(r.x + r.w + 0.999) {
				if x < 0 || y < 0 || x >= f.w || y >= f.h {continue}
				i := (y * f.w + x) * 4
				px3 := [3]u8{f.px[i + 2], f.px[i + 1], f.px[i]}
				dc, db := 0, 0
				for k in 0 ..< 3 {
					dc += abs(int(px3[k]) - int(c[k] * 255 + 0.5))
					db += abs(int(px3[k]) - int(bg[k] * 255 + 0.5))
				}
				if dc <= 12 {n += 1}
				if dc >= db {continue}
				x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
			}
		}
		if n == 0 {return}
		return {f32(x0), f32(y0), f32(x1 - x0 + 1), f32(y1 - y0 + 1)}, n
	}

	// Exact across the bar; within a pixel along it (the thumb's place along the
	// axis is not snapped).
	@(private = "file")
	mb_same :: proc(got, want: ui.Rect) -> bool {
		return got.x == want.x && got.w == want.w && abs(got.y - want.y) <= 1 && abs(got.y + got.h - want.y - want.h) <= 1
	}

	@(private = "file")
	Mb_Case :: enum {
		Bar_Menu, // Edit, from the bar: level 0 scrolls
		Submenu, // ☰ > Edit: level 1 scrolls
		Palette,
	}

	menubar_test :: proc() -> int {
		bad := 0
		fmt.println("menubartest:")
		g_theme = theme_dark()
		// Short windows: a menu scrolls only when it does not fit. The palette's
		// list is at most 400 px, so it scrolls at any size.
		sizes := [][2]i32{{480, 260}, {640, 300}, {1280, 320}}
		psizes := [][2]i32{{480, 400}, {640, 480}, {1280, 720}}
		for size, k in sizes {
			for dpi in ([]u32{96, 120, 144}) {
				bad += mb_run(size.x, size.y, dpi, .Bar_Menu)
				bad += mb_run(size.x, size.y, dpi, .Submenu)
				bad += mb_run(psizes[k].x, psizes[k].y, dpi, .Palette)
			}
		}
		return bad
	}

	@(private = "file")
	mb_run :: proc(width, height: i32, dpi: u32, c: Mb_Case) -> (bad: int) {
		free_all(context.temp_allocator)
		tag := fmt.tprintf("%dx%d @%d %v", width, height, dpi, c)
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		saved_row := MENU_ROW_SHOWN
		defer MENU_ROW_SHOWN = saved_row
		h: Headless_Gpu
		if !headless_gpu_init(&h, width, height, "menubartest") {return 1}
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
		W, H := f32(width), f32(height)
		t := &h.text
		buf := make([]u8, 6)
		copy(buf, "a\nb\nc\n")
		d := new(Document)
		d^ = doc_from_content(buf, "a.txt", .UTF8)
		app_activate(&app, app_add(&app, d))
		menu_bar_apply(&app, W)
		m := scrollbar_metrics()

		if c == .Palette {
			palette_open(&app)
			append(&app.palette.query, 'e') // every command with an "e": a long list
			palette_recompute(&app)
			PL := palette_layout(&app, W, H)
			S := PL.P.vbar
			mb_chk(&bad, S.shown, fmt.tprintf("%s: the list scrolls (%d rows shown)", tag, PL.P.count))
			if !S.shown {return}
			f := mb_frame(&rc, &h)
			box, n := mb_box(f, {S.lane.x - 3, S.lane.y, S.lane.w + 3 - sx(2), S.lane.h}, g_theme[.Scrollbar_Thumb], g_theme[.Bg_Raised])
			mb_chk(&bad, n > 0 && mb_same(box, S.thumb), fmt.tprintf("%s: the thumb drawn %v is the layout's thumb %v (%d px)", tag, box, S.thumb, n))
			inner_r := PL.P.box.x + PL.P.box.w - float_border()
			mb_chk(&bad, S.thumb.w == f32(int(m.thumb + 0.5)) && abs(inner_r - (S.thumb.x + S.thumb.w) - m.inset) < 1 && S.thumb_len >= min(m.min_thumb, S.track_len), fmt.tprintf("%s: the thumb is %.0f px wide, %.1f from the panel's inner edge, %.0f long (least %.0f)", tag, S.thumb.w, inner_r - (S.thumb.x + S.thumb.w), S.thumb_len, m.min_thumb))
			mb_chk(&bad, ui.palette_panel_row_at(PL.P, S.lane.x, S.thumb.y + 1) == -1 && ui.palette_panel_row_at(PL.P, S.lane.x + S.lane.w - 1, S.lane.y + S.lane.h - 1) == -1, fmt.tprintf("%s: no row answers in the lane", tag))
			return
		}

		lv := 0
		if c == .Bar_Menu {
			menu_open_at(&app, 1)
		} else {
			menu_open_root(&app, false)
			menu_sub_open(&app, 0, 1, false)
			lv = 1
		}
		app.menu.item = -1
		menu_settle(t, &app, W, H)
		C := menu_chain(t, &app, W, H)
		mb_chk(&bad, C.n == lv + 1 && C.L[lv].P.vbar.shown, fmt.tprintf("%s: level %d is open and scrolls (%d panels, %d of %d rows)", tag, lv, C.n, C.L[min(lv, MENU_LEVELS - 1)].count, len(C.L[min(lv, MENU_LEVELS - 1)].items)))
		if C.n != lv + 1 || !C.L[lv].P.vbar.shown {return}
		L := C.L[lv]
		S := L.P.vbar
		mb_chk(&bad, L.vbar.S == S, fmt.tprintf("%s: the layout the mouse reads carries the producer's bar", tag))

		// 1. Drawn == the layout's thumb.
		f := mb_frame(&rc, &h)
		// Looked for in the lane and 3 px before it (rows end there): a thumb drawn
		// outside its own target is the fault this test is for. Not the lane's last
		// 2 logical px: the panel's rounded border cuts into them at the corners.
		look := ui.Rect{S.lane.x - 3, S.lane.y, S.lane.w + 3 - sx(2), S.lane.h}
		box, n := mb_box(f, look, g_theme[.Scrollbar_Thumb], g_theme[.Bg_Raised])
		// The panel is the top layer: the strip under its last row is its own fill
		// (the footer was drawn over it once; an open menu takes the press there).
		{
			vw := L.P.view
			clean, seen := true, 0
			for y in int(vw.y + vw.h + 1) ..< int(L.P.box.y + L.P.box.h - float_border() - 1) {
				for x in int(vw.x + sx(10)) ..< int(vw.x + vw.w - sx(10)) { // (clear of the corners)
					if x < 0 || y < 0 || x >= f.w || y >= f.h {continue}
					i := (y * f.w + x) * 4
					seen += 1
					for k in 0 ..< 3 {
						if abs(int(f.px[i + 2 - k]) - int(g_theme[.Bg_Raised][k] * 255 + 0.5)) > 3 {clean = false}
					}
				}
			}
			mb_chk(&bad, clean && seen > 0, fmt.tprintf("%s: nothing is drawn over the panel's bottom padding (%d px read)", tag, seen))
		}
		mb_chk(&bad, n > 0 && mb_same(box, S.thumb), fmt.tprintf("%s: the thumb drawn %v is the layout's thumb %v (%d px)", tag, box, S.thumb, n))
		inside := box.x >= S.lane.x && box.x + box.w <= S.lane.x + S.lane.w && box.y >= S.lane.y && box.y + box.h <= S.lane.y + S.lane.h
		mb_chk(&bad, inside, fmt.tprintf("%s: the thumb drawn %v is inside its lane %v", tag, box, S.lane))
		inner_r := L.P.box.x + L.P.box.w - float_border()
		mb_chk(&bad, S.thumb.w == f32(int(m.thumb + 0.5)) && S.radius == S.thumb.w * 0.5 && abs(inner_r - (S.thumb.x + S.thumb.w) - m.inset) < 1, fmt.tprintf("%s: the thumb is %.0f px wide, radius %.1f, %.1f from the panel's inner edge (want %.2f)", tag, S.thumb.w, S.radius, inner_r - (S.thumb.x + S.thumb.w), m.inset))
		mb_chk(&bad, S.thumb_len >= min(m.min_thumb, S.track_len) && S.lane.x + S.lane.w == inner_r, fmt.tprintf("%s: the thumb is %.0f long (least %.0f), and the lane ends at the panel's inner edge", tag, S.thumb_len, m.min_thumb))

		// 2. Drawn is clickable; the lane is the target, and nothing more.
		own := 0
		pts := [5][2]f32{{box.x, box.y}, {box.x + box.w - 1, box.y}, {box.x, box.y + box.h - 1}, {box.x + box.w - 1, box.y + box.h - 1}, {box.x + box.w * 0.5, box.y + box.h * 0.5}}
		for p in pts {if menu_bar_at(&C, p.x, p.y) == lv {own += 1}}
		mb_chk(&bad, own == 5, fmt.tprintf("%s: every drawn thumb pixel is the bar's to menu_bar_at (%d of 5 probes)", tag, own))
		mx, my := S.lane.x + S.lane.w * 0.5, S.lane.y + S.lane.h * 0.5
		in_ok := menu_bar_at(&C, S.lane.x, my) == lv && menu_bar_at(&C, S.lane.x + S.lane.w - 1, my) == lv && menu_bar_at(&C, mx, S.lane.y) == lv && menu_bar_at(&C, mx, S.lane.y + S.lane.h - 1) == lv
		out_ok := menu_bar_at(&C, S.lane.x - 1, my) < 0 && menu_bar_at(&C, S.lane.x + S.lane.w, my) < 0 && menu_bar_at(&C, mx, S.lane.y - 1) < 0 && menu_bar_at(&C, mx, S.lane.y + S.lane.h) < 0
		mb_chk(&bad, in_ok && out_ok, fmt.tprintf("%s: the lane %v is the target to its last pixel, and no pixel more (in %v, out %v)", tag, S.lane, in_ok, out_ok))
		rows_ok := true
		for o in L.P.rows {
			if _, row := menu_chain_at(&C, S.lane.x, o.r.y + 1); row != -1 {rows_ok = false}
			if _, row := menu_chain_at(&C, S.lane.x + S.lane.w - 1, o.r.y + 1); row != -1 {rows_ok = false}
			if o.r.x + o.r.w > S.lane.x {rows_ok = false}
		}
		mb_chk(&bad, rows_ok, fmt.tprintf("%s: no row answers in the lane, and no row is drawn into it", tag))

		// 3. The press and the drag, through the frame loop's entry point.
		top := menu_level_top(&app, lv)
		top^ = 0
		win: plat.Window
		win.width, win.height = width, height
		win.mouse_pressed, win.mouse_down = true, true
		win.mouse_x, win.mouse_y = i32(box.x + box.w * 0.5), i32(box.y + box.h * 0.5)
		took := menu_scroll_mouse(&app, t, &win, W, H)
		mb_chk(&bad, took && app.menu.scroll_drag && app.menu.scroll_lv == lv && !win.mouse_pressed, fmt.tprintf("%s: a press on the drawn thumb starts a drag of level %d (took %v, drag %v, level %d)", tag, lv, took, app.menu.scroll_drag, app.menu.scroll_lv))
		mb_chk(&bad, top^ == 0, fmt.tprintf("%s: ...and held still it does not move the list (top %d)", tag, top^))
		// Dragged: Text_Secondary, on the same rect.
		{
			fd := mb_frame(&rc, &h)
			db, dn := mb_box(fd, look, g_theme[.Text_Secondary], g_theme[.Bg_Raised])
			mb_chk(&bad, dn > 0 && mb_same(db, S.thumb), fmt.tprintf("%s: dragged, the thumb is Text_Secondary on the same rect (%v, %d px)", tag, db, dn))
		}
		win.mouse_y = i32(S.track_lo + S.track_len + 400)
		menu_scroll_mouse(&app, t, &win, W, H)
		mb_chk(&bad, top^ == L.P.last_top && L.P.last_top > 0, fmt.tprintf("%s: dragged past the end, the list is at its last top (top %d, last %d)", tag, top^, L.P.last_top))
		if lv > 0 {mb_chk(&bad, app.menu.top == 0, fmt.tprintf("%s: ...and the parent's list did not move (top %d)", tag, app.menu.top))}
		{
			// At the end the thumb's far end meets the track's far end, in pixels.
			C2 := menu_chain(t, &app, W, H)
			S2 := C2.L[lv].P.vbar
			fe := mb_frame(&rc, &h)
			eb, en := mb_box(fe, look, g_theme[.Text_Secondary], g_theme[.Bg_Raised])
			mb_chk(&bad, en > 0 && mb_same(eb, S2.thumb) && abs(S2.thumb.y + S2.thumb.h - (S2.track_lo + S2.track_len)) < 0.01, fmt.tprintf("%s: at the end the thumb drawn %v is the layout's %v, on the track's end", tag, eb, S2.thumb))
		}
		win.mouse_down = false
		menu_scroll_mouse(&app, t, &win, W, H)
		mb_chk(&bad, !app.menu.scroll_drag, fmt.tprintf("%s: the release ends the drag", tag))

		// 4. Hovered: Text_Muted where menu_bar_at says the bar is, and not beside it.
		top^ = 0
		app.menu.ptr, app.menu.ptr_seen = {S.lane.x + 1, S.lane.y + S.lane.h - 2}, true
		{
			fh := mb_frame(&rc, &h)
			hb, hn := mb_box(fh, look, g_theme[.Text_Muted], g_theme[.Bg_Raised])
			mb_chk(&bad, hn > 0 && mb_same(hb, S.thumb), fmt.tprintf("%s: with the pointer in the lane the thumb is Text_Muted on the same rect (%v, %d px)", tag, hb, hn))
		}
		app.menu.ptr = {S.lane.x - 2, S.lane.y + S.lane.h - 2}
		{
			fh := mb_frame(&rc, &h)
			_, hn := mb_box(fh, look, g_theme[.Text_Muted], g_theme[.Bg_Raised])
			_, rn := mb_box(fh, look, g_theme[.Scrollbar_Thumb], g_theme[.Bg_Raised])
			mb_chk(&bad, hn == 0 && rn > 0, fmt.tprintf("%s: with the pointer one pixel left of the lane it is not (%d hot px, %d at rest)", tag, hn, rn))
		}
		menu_close(&app)
		return
	}
}
