// Layer: program -- `sysmenutest` (owner's hand checks H03 and H04, 2026-12-13):
// the title row's behaviour that Windows, not the program, carries out, tested
// at the seam on a REAL hidden window with real messages through wnd_proc.
//
//   1. H03, snap layouts: Windows 11 opens the flyout over a point that
//      WM_NCHITTEST answers HTMAXBUTTON. For every pixel of the maximize button
//      the row DRAWS (title_bar's caps[1]), at 100/125/150 %, restored and
//      maximized, the real WM_NCHITTEST answers HTMAXBUTTON; the pixels either
//      side of it answer HTMINBUTTON and HTCLOSE.
//   2. H04, the system menu: a right-click on the drag area (WM_NCRBUTTONUP over
//      HTCAPTION) opens it at the pointer; Alt+Space opens it under the row's
//      left end; a right-click on a tab is a client press (its own menu) and on a
//      caption button opens nothing; a pick acts through WM_SYSCOMMAND; the items
//      live in each state are Windows' own.
//
// The menu is never opened: plat.g_sysmenu_probe counts the request instead of
// running TrackPopupMenu's modal loop, and nothing is ever shown.
//
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	sm_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	sysmenu_test :: proc() -> int {
		bad := 0
		fmt.println("sysmenutest:")
		// At the owner's right-hand monitor, and never shown (window_create makes
		// the window hidden; nothing here calls window_show).
		w := plat.window_create("Newtpad sysmenutest", 640, 400, 2560, 32)
		if w == nil || w.hwnd == nil {
			sm_chk(&bad, false, "window_create made a window")
			return bad
		}
		defer plat.window_hide(w)
		plat.g_sysmenu_probe = {on = true}
		defer plat.g_sysmenu_probe = {}
		t: plat.Text
		plat.text_load_faces(&t)
		saved_row := MENU_ROW_SHOWN
		saved_scale := UI_SCALE
		defer {MENU_ROW_SHOWN = saved_row;UI_SCALE = saved_scale;chrome_apply()}

		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		for i in 0 ..< 3 {
			c := make([]u8, 5);copy(c, transmute([]u8)string("data\n"))
			d := new(Document)
			d^ = doc_from_content(c, fmt.tprintf("C:\\w\\%d\\note%d.txt", i, i), .UTF8)
			app_add(&app, d)
		}
		app_activate(&app, 0)

		// --- 1. H03: the maximize button, as drawn, is HTMAXBUTTON ---------------------
		for dpi in ([]u32{96, 120, 144}) {
			for zoomed in ([]bool{false, true}) {
				for wl in ([]f32{800, 1280}) {
					W := i32(wl * f32(dpi) / 96)
					w.dpi, w.width, w.height = dpi, W, i32(600 * f32(dpi) / 96)
					plat.window_test_set_zoomed(w, zoomed)
					w.maximized = zoomed
					rc := Render_Ctx{window = w, text = &t}
					metrics_recompute(&rc) // publishes the row, as a DPI change does
					B := title_bar(&app, w, &t, f32(W))
					title_publish(w, B)
					tag := fmt.tprintf("@%d%% %s %d px", dpi * 100 / 96, "maximized" if zoomed else "restored", W)
					sm_chk(&bad, plat.window_test_is_zoomed(w) == zoomed, fmt.tprintf("%s: IsZoomed answers %v (precondition)", tag, zoomed))
					mx := B.caps[1]
					rb := i32(0) if zoomed else plat.window_resize_border(w)
					cy := i32(mx.y + mx.h * 0.5)
					wrong, cols := 0, 0
					first := ""
					// Every column across the middle of the button, and every row down
					// its centre (restored: below the top resize edge, which is the
					// window's own and is HTTOP by design).
					for x := i32(mx.x); x < i32(mx.x + mx.w); x += 1 {
						cols += 1
						if ht := plat.window_test_nc_hit(w, x, cy); ht != plat.HT_MAXBUTTON {
							wrong += 1
							if first == "" {first = fmt.tprintf(" -- first (%d,%d) answers %d", x, cy, ht)}
						}
					}
					cx := i32(mx.x + mx.w * 0.5)
					for y := max(i32(mx.y), rb); y < i32(mx.y + mx.h); y += 1 {
						cols += 1
						if ht := plat.window_test_nc_hit(w, cx, y); ht != plat.HT_MAXBUTTON {
							wrong += 1
							if first == "" {first = fmt.tprintf(" -- first (%d,%d) answers %d", cx, y, ht)}
						}
					}
					sm_chk(&bad, wrong == 0 && cols > 0, fmt.tprintf("%s: the drawn maximize button (x %.0f..%.0f, y %.0f..%.0f) answers HTMAXBUTTON at all %d probes (%d wrong)%s", tag, mx.x, mx.x + mx.w, mx.y, mx.y + mx.h, cols, wrong, first))
					l := plat.window_test_nc_hit(w, i32(mx.x) - 1, cy)
					r := plat.window_test_nc_hit(w, i32(mx.x + mx.w), cy)
					sm_chk(&bad, l == plat.HT_MINBUTTON && r == plat.HT_CLOSE, fmt.tprintf("%s: one pixel left is HTMINBUTTON (%d), one right is HTCLOSE (%d)", tag, l, r))
				}
			}
		}

		// --- 2. H04: the system menu ---------------------------------------------------
		plat.window_test_set_zoomed(w, false)
		w.dpi, w.width, w.height, w.maximized = 96, 1280, 600, false
		{
			rc := Render_Ctx{window = w, text = &t}
			metrics_recompute(&rc)
		}
		B := title_bar(&app, w, &t, 1280)
		title_publish(w, B)
		probe := &plat.g_sysmenu_probe
		rclick :: proc(w: ^plat.Window, x, y: i32) -> int {
			ht := plat.window_test_nc_hit(w, x, y)
			sx, sy := plat.window_test_to_screen(w, x, y)
			lp := plat.window_test_point_lparam(sx, sy)
			if ht == plat.HT_CLIENT {
				// What Windows sends for a client-area right press: client coordinates.
				plat.window_test_send(w, plat.WM_RBUTTONDOWN_, 0x2, plat.window_test_point_lparam(x, y))
				return ht
			}
			plat.window_test_send(w, plat.WM_NCRBUTTONDOWN_, uintptr(ht), lp)
			plat.window_test_send(w, plat.WM_NCRBUTTONUP_, uintptr(ht), lp)
			return ht
		}

		// The empty drag area.
		dx, dy := i32(B.drag.x + B.drag.w * 0.5), i32(B.drag.y + B.drag.h * 0.5)
		probe.count = 0
		ht := rclick(w, dx, dy)
		sx, sy := plat.window_test_to_screen(w, dx, dy)
		sm_chk(&bad, ht == plat.HT_CAPTION, fmt.tprintf("the drag area (%d,%d) answers HTCAPTION (precondition, got %d)", dx, dy, ht))
		sm_chk(&bad, probe.count == 1 && probe.x == sx && probe.y == sy, fmt.tprintf("a right-click there opens the system menu once, at the pointer (count %d, at %d,%d, pointer %d,%d)", probe.count, probe.x, probe.y, sx, sy))
		// The mark (left end of the row) is drag area too.
		if B.mark_on {
			probe.count = 0
			mk := rclick(w, i32(B.mark.x + B.mark.w * 0.5), i32(B.mark.y + B.mark.h * 0.5))
			sm_chk(&bad, mk == plat.HT_CAPTION && probe.count == 1, fmt.tprintf("a right-click on the app mark opens it too (HT %d, count %d)", mk, probe.count))
		}

		// A tab: a client press, so the tab's own menu; no system menu.
		if len(B.views) > 0 {
			card := B.views[0].card
			probe.count = 0
			w.mouse_right_pressed = false
			th := rclick(w, i32(card.x + card.w * 0.3), i32(card.y + card.h * 0.5))
			sm_chk(&bad, th == plat.HT_CLIENT && w.mouse_right_pressed && probe.count == 0, fmt.tprintf("a right-click on a tab is a client right press (HT %d, pressed %v) and no system menu (count %d)", th, w.mouse_right_pressed, probe.count))
			plat.window_clear_oneshot_presses(w)
		}
		// A caption button: nothing of ours.
		{
			probe.count = 0
			c := B.caps[1]
			ch := rclick(w, i32(c.x + c.w * 0.5), i32(c.y + c.h * 0.5))
			sm_chk(&bad, ch == plat.HT_MAXBUTTON && probe.count == 0, fmt.tprintf("a right-click on the maximize button opens no system menu (HT %d, count %d)", ch, probe.count))
		}

		// Alt+Space: under the row's left end; no key, no character, no Alt tap.
		{
			probe.count = 0
			w.key_count, w.char_count, w.sys_char_count = 0, 0, 0
			ALT_UP_BIT :: 1 << 29
			plat.window_test_send(w, plat.WM_SYSKEYDOWN_, uintptr(plat.VK_SPACE_), ALT_UP_BIT | 1)
			plat.window_test_send(w, plat.WM_SYSCHAR_, uintptr(' '), ALT_UP_BIT | 1)
			ax, ay := plat.window_test_to_screen(w, 0, w.caption_row_h)
			sm_chk(&bad, probe.count == 1 && probe.x == ax && probe.y == ay, fmt.tprintf("Alt+Space opens the system menu once, at the row's bottom-left (count %d, at %d,%d, want %d,%d)", probe.count, probe.x, probe.y, ax, ay))
			sm_chk(&bad, w.key_count == 0 && w.char_count == 0 && w.sys_char_count == 0 && !w.alt_tapped, fmt.tprintf("...and queues no key, character or mnemonic (keys %d, chars %d, sys %d, alt tap %v)", w.key_count, w.char_count, w.sys_char_count, w.alt_tapped))
		}

		// The items live in each state.
		{
			r := plat.system_menu_enabled(false)
			z := plat.system_menu_enabled(true)
			sm_chk(&bad, !r[.Restore] && r[.Move] && r[.Size] && r[.Minimize] && r[.Maximize] && r[.Close], fmt.tprintf("restored: Restore greyed; Move, Size, Minimize, Maximize, Close live (%v)", r))
			sm_chk(&bad, z[.Restore] && !z[.Move] && !z[.Size] && z[.Minimize] && !z[.Maximize] && z[.Close], fmt.tprintf("maximized: Restore, Minimize, Close live; Move, Size, Maximize greyed (%v)", z))
		}

		// A pick acts: Close picked from the menu reaches WM_CLOSE through
		// WM_SYSCOMMAND and DefWindowProc.
		{
			probe.count, probe.pick = 0, plat.SC_CLOSE_
			w.should_close = false
			rclick(w, dx, dy)
			probe.pick = 0
			plat.window_pump_events(w)
			sm_chk(&bad, probe.count == 1 && w.should_close, fmt.tprintf("picking Close closes the window through WM_SYSCOMMAND (count %d, should_close %v)", probe.count, w.should_close))
			w.should_close = false
		}
		_ = ui.Rect{}
		return bad
	}
}
