#+build-project-name !product
// Layer: program -- `focustest`: the keyboard
// focus regions and the one focus ring.
//
//   1. F6 visits the regions in order (title row, editor or list, Find, footer)
//      and skips the ones not shown; Shift+F6 goes back;
//   2. inside the title row, Find and the footer, Tab reaches every control and
//      Shift+Tab goes back; the arrows do the same;
//   3. THE SEAM: for every control of every region, the ring that is DRAWN (the
//      rect focus_ring_pass appends) is the ring of that control's own layout
//      rect, read here from the producer and not from focus.odin;
//   4. Enter opens the focused control; a menu or the palette opened from the
//      title row gives the focus back to that control on Esc; a command picked
//      from the menu does not; Esc leaves the region.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	ft_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ft_new_doc :: proc(app: ^App, src, name: string) -> ^Document {
		c := make([]u8, len(src))
		copy(c, transmute([]u8)src)
		d := new(Document)
		d^ = doc_from_content(c, name, .UTF8)
		d.wrap = false
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	// One key, through the real route and the real dispatch.
	@(private = "file")
	ft_key :: proc(app: ^App, h: ^Headless_Gpu, key: plat.Key, shift := false) -> Command_Id {
		ev := plat.Key_Event{key = key, shift = shift}
		r := key_route(app, app_active(app), ev, 20)
		if !r.consumed && r.cmd != .None {command_dispatch(r.cmd, ev, app, &h.window, &h.text, 20)}
		return r.cmd
	}

	// The ring the frame draws now: the last rect focus_ring_pass appends.
	@(private = "file")
	ft_drawn :: proc(app: ^App, h: ^Headless_Gpu, W, H: f32) -> (r: ui.Rect, stroke: f32, ok: bool) {
		dl: rd.Draw_List
		rd.begin(&dl, nil, nil, nil)
		focus_ring_pass(&dl, app, app_active(app), &h.text, &h.window, W, H, true)
		if len(dl.rects) != 1 {return}
		q := dl.rects[0]
		return {q.pos.x, q.pos.y, q.size.x, q.size.y}, q.stroke, true
	}

	// The ring of a control rect, clamped to its surface: 2 px wide, 2 px out.
	@(private = "file")
	ft_want :: proc(c: ui.Rect, lo, hi: f32) -> ui.Rect {
		g := sx(2) + sx(2)
		r := ui.Rect{c.x - g, c.y - g, c.w + 2 * g, c.h + 2 * g}
		if r.y < lo {
			r.h -= lo - r.y
			r.y = lo
		}
		if r.y + r.h > hi {r.h = hi - r.y}
		return r
	}

	@(private = "file")
	ft_walk :: proc(app: ^App, h: ^Headless_Gpu, n: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< n {
			if i > 0 {strings.write_string(&sb, " ")}
			fmt.sbprintf(&sb, "%v", focus_current(app, app_active(app)))
			if i + 1 < n {ft_key(app, h, .F6)}
		}
		return strings.to_string(sb)
	}

	// The rings one layer's pass draws: every rect it appends.
	@(private = "file")
	ft_layer :: proc(app: ^App, h: ^Headless_Gpu, W, H: f32, layer: Focus_Region) -> (r: ui.Rect, n: int) {
		dl: rd.Draw_List
		rd.begin(&dl, nil, nil, nil)
		focus_ring_pass(&dl, app, app_active(app), &h.text, &h.window, W, H, true, layer)
		if len(dl.rects) > 0 {
			q := dl.rects[0]
			r = {q.pos.x, q.pos.y, q.size.x, q.size.y}
		}
		return r, len(dl.rects)
	}

	// Strokes in the ring's color that a surface's OWN draw appends. None: the
	// ring is focus_ring_pass's.
	@(private = "file")
	ft_own_rings :: proc(app: ^App, h: ^Headless_Gpu, W, H: f32, question: bool) -> (n: int) {
		dl: rd.Draw_List
		rd.begin(&dl, &h.gfx, &h.quads, &h.text)
		if question {question_draw(&dl, &h.text, app, W, H)} else {sheet_draw(&dl, &h.text, app, W, H)}
		for q in dl.rects {
			if q.stroke > 0 && q.color == g_theme[.Focus_Ring] {n += 1}
		}
		return
	}

	// A real frame (render_frame), and in it the bounding box of the pixels that
	// are the ring's color. The test sets Focus_Ring to a color nothing else has.
	@(private = "file")
	ft_ring_pixels :: proc(h: ^Headless_Gpu) -> (box: ui.Rect, n: int) {
		rc := active_render_ctx
		if rc == nil {return}
		render_frame(rc, false)
		render_frame(rc, false)
		px, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		w, hh := int(h.gfx.width), int(h.gfx.height)
		c := g_theme[.Focus_Ring]
		x0, y0, x1, y1 := 1 << 30, 1 << 30, -1, -1
		for y in 0 ..< hh {
			for x in 0 ..< w {
				i := (y * w + x) * 4
				// More than half way to the ring's color: a rounded corner's
				// outermost pixels are blended.
				d := abs(int(px[i + 2]) - int(c.r * 255 + 0.5)) + abs(int(px[i + 1]) - int(c.g * 255 + 0.5)) + abs(int(px[i]) - int(c.b * 255 + 0.5))
				if d > 150 {continue}
				n += 1
				x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
			}
		}
		if n == 0 {return}
		return {f32(x0), f32(y0), f32(x1 - x0 + 1), f32(y1 - y0 + 1)}, n
	}

	// THE MODAL SURFACES (the Hearth owed items): the Settings sheet and the
	// question are regions of the one Focus_Id, and their ring is focus_ring's --
	// the control's rect read here from ui.Sheet_Layout / ui.Question_Layout by
	// kind, not from settings_sheet.odin or question.odin.
	@(private = "file")
	ft_modal_part :: proc(app: ^App, h: ^Headless_Gpu, W, H: f32) -> (bad: int) {
		t := &h.text
		d := app_active(app)
		g_theme[.Focus_Ring] = {0.9, 0.1, 0.7, 1} // a color nothing else in the sheet has
		font_choices_refresh()

		// --- the sheet: every Tab stop of every page ------------------------------
		pages, stops_seen, ring_bad, id_bad, own_total, first_bad := 0, 0, 0, 0, 0, ""
		for page in 0 ..= len(Sheet_Section) {
			if page == len(Sheet_Section) {
				sheet_open(app, true)
			} else {
				sheet_open(app, false)
				sheet_section_set(app, Sheet_Section(page))
			}
			app.sheet.focus = .None
			_, m0 := sheet_layout_for(app, t, W, H)
			n_stops := len(sheet_stops(app, m0))
			pages += 1
			for _ in 0 ..< n_stops {
				sheet_key(app, t, W, H, plat.Key_Event{key = .Tab}, false)
				free_all(context.temp_allocator)
				L, m := sheet_layout_for(app, t, W, H)
				ctl := app.sheet.focus
				// The control's rect from the sheet's layout, by kind.
				c: ui.Rect
				#partial switch ctl {
				case .Nav:
					c = L.nav_seg.cells[int(app.sheet.section)] if L.narrow else L.nav_items[int(app.sheet.section)]
				case .Close:
					c = L.close
				case .Crumb:
					c = L.crumb
				case:
					ri, k := sheet_find(m, ctl)
					if ri >= 0 {
						p := L.rows[ri].parts[k]
						c = p.r
						#partial switch p.kind {
						case .Switch:
							c = p.sw.track
						case .Segments:
							c = p.seg.cells[max(m.sel[ri][k], 0)]
						case .Stepper:
							c = p.st.box
						case .Select:
							c = p.sel.box
						}
						if !p.inside {c = {}} // Tab reveals the control: it must be drawn
					}
				}
				stops_seen += 1
				r, n := ft_layer(app, h, W, H, .Sheet)
				_, n_main := ft_layer(app, h, W, H, .None)
				_, n_q := ft_layer(app, h, W, H, .Question)
				if w := ft_want(c, 0, H); n != 1 || r != w || c.w <= 0 || n_main != 0 || n_q != 0 {
					ring_bad += 1
					// (Heap: the loop frees the temp allocator at every stop.)
					if first_bad == "" {first_bad = fmt.aprintf("page %d %v: drawn %v (%d on the sheet's layer, %d on the main window's, %d on the question's), the control's ring %v", page, ctl, r, n, n_main, n_q, w)}
				}
				if focus_id(app, d) != (Focus_Id{region = .Sheet, index = int(ctl)}) || focus_current(app, d) != .Sheet {id_bad += 1}
				own_total += ft_own_rings(app, h, W, H, false)
			}
			sheet_close(app)
		}
		ft_chk(&bad, own_total == 0, fmt.tprintf("the sheet's own draw appends no ring at any of those stops (%d)", own_total))
		ft_chk(&bad, stops_seen > 20 && pages == len(Sheet_Section) + 1, fmt.tprintf("the sheet: Tab reached %d controls on %d pages", stops_seen, pages))
		ft_chk(&bad, ring_bad == 0, fmt.tprintf("the sheet: the ring drawn is the ring of each control's layout rect, once, on the sheet's layer (%d wrong%s%s)", ring_bad, " -- first: " if ring_bad > 0 else "", first_bad))
		ft_chk(&bad, id_bad == 0, fmt.tprintf("the sheet: the keyboard's place is Focus_Id{{.Sheet, the control}} at every stop (%d wrong)", id_bad))

		// The sheet draws no ring itself, and none without keyboard focus.
		sheet_open(app, false)
		sheet_section_set(app, .General)
		sheet_key(app, t, W, H, plat.Key_Event{key = .Tab}, false)
		sheet_key(app, t, W, H, plat.Key_Event{key = .Tab}, false)
		ring_s, n_kbd := ft_layer(app, h, W, H, .Sheet)
		// THE FRAME draws that ring, and draws it over the sheet: the pixels in the
		// ring's color are the ring's rect.
		box, px := ft_ring_pixels(h)
		ft_chk(&bad, n_kbd == 1 && px > 0 && box == ring_s, fmt.tprintf("the frame paints the sheet's ring where the pass puts it (%d px, box %v, the ring %v)", px, box, ring_s))
		app.sheet.kbd = false // what a pointer press does
		_, n_ptr := ft_layer(app, h, W, H, .Sheet)
		ft_chk(&bad, n_ptr == 0, fmt.tprintf("after a pointer press the sheet shows no ring (%d)", n_ptr))
		// The main window's ring is not drawn under the sheet.
		app.footer.focus = true
		_, n_under := ft_layer(app, h, W, H, .None)
		ft_chk(&bad, n_under == 0 && focus_current(app, d) == .Sheet, fmt.tprintf("a focused footer cell shows no ring under the sheet (%d), and the keyboard's region is the sheet", n_under))
		app.footer.focus = false
		app.sheet.kbd = true

		// --- the question, over the sheet ----------------------------------------------
		question_ask(app, Question{kind = .Lossy_Encoding, enc = .CP1252, lost = 3}, d)
		QL, _ := question_layout_for(app, t, W, H)
		q_bad, q_first := 0, ""
		for k in 0 ..< QL.n {
			app.question.focus = k
			r, n := ft_layer(app, h, W, H, .Question)
			_, n_sheet := ft_layer(app, h, W, H, .Sheet)
			_, n_main := ft_layer(app, h, W, H, .None)
			if w := ft_want(QL.buttons[k], 0, H); n != 1 || r != w || n_sheet != 0 || n_main != 0 || focus_id(app, d) != (Focus_Id{region = .Question, index = k}) {
				q_bad += 1
				if q_first == "" {q_first = fmt.tprintf("button %d: drawn %v (%d, sheet %d, main %d), the button's ring %v, id %v", k, r, n, n_sheet, n_main, w, focus_id(app, d))}
			}
		}
		ft_chk(&bad, QL.shown && QL.n >= 2 && q_bad == 0, fmt.tprintf("the question: the ring is each button's layout rect, the only ring in the frame, and the id is {{.Question, k}} (%d buttons, %d wrong%s%s)", QL.n, q_bad, " -- first: " if q_bad > 0 else "", q_first))
		ft_chk(&bad, ft_own_rings(app, h, W, H, true) == 0, "the question's own draw appends no ring")
		{
			app.question.focus = 0
			ring_q, _ := ft_layer(app, h, W, H, .Question)
			qbox, qpx := ft_ring_pixels(h)
			ft_chk(&bad, qpx > 0 && qbox == ring_q, fmt.tprintf("the frame paints the question's ring, and no other, where the pass puts it (%d px, box %v, the ring %v)", qpx, qbox, ring_q))
		}
		question_drop_all(app)
		_, n_back := ft_layer(app, h, W, H, .Sheet)
		ft_chk(&bad, n_back == 1 && focus_current(app, d) == .Sheet, "the question gone, the ring is the sheet's again")
		sheet_close(app)
		ft_chk(&bad, focus_current(app, d) != .Sheet && focus_id(app, d).region != .Sheet, "the sheet closed, the keyboard is back in the window")
		return
	}

	focus_test :: proc() -> int {
		bad := 0
		fmt.println("focustest:")
		g_theme = theme_dark()
		// 360 logical px is the window's floor: 540 px at 150 %.
		for width in ([]i32{1280, 480, 360}) {bad += ft_run(width, 720, 1)}
		for width in ([]i32{1280, 720, 540}) {bad += ft_run(width, 720, 1.5)}
		return bad
	}

	// THE FILTER BAR: Tab goes round the fields, the list and every control of the bar,
	// forwards and backwards, and the ring is each control's own rect.
	@(private = "file")
	ft_bar_part :: proc(app: ^App, h: ^Headless_Gpu, d: ^Document, W, H: f32) -> (bad: int) {
		t := &h.text
		if !d.find.replace_mode {command_dispatch(.Find_Toggle_Replace_Mode, {}, app, &h.window, t, 20)}
		if !d.find.case_sens {
			find_toggle_case(d)
			find_wait(d)
		}
		find_give_field_keys(d, 0)
		V := find_card(d, t, W, find_env(app, d))
		rects := [?]ui.Rect{V.prev, V.next, V.options, V.acts[0], V.acts[1], V.chips[0].box, V.sw, V.close}
		names := [?]string{"Previous", "Next", "Options", "Replace", "Replace all", "the chip", "the switch", "the end button"}
		want := 0
		for r in rects {if r.w > 0 {want += 1}}
		ft_chk(&bad, V.bar && want >= 6 && V.n_chips == 1, fmt.tprintf("precondition: the bar shows its controls (%d, %d chips)", want, V.n_chips))
		ft_key(app, h, .Tab)
		ft_chk(&bad, d.find.field == 1 && app.focus == {} && !find_list_has_keys(d), "Tab from the search field is the replace field")
		ft_key(app, h, .Tab)
		ft_chk(&bad, find_list_has_keys(d) && app.focus == {} && focus_current(app, d) == .Editor, "...then the list")
		seen, ring_bad, first_bad := 0, 0, ""
		for r, k in rects {
			if r.w <= 0 {continue}
			ft_key(app, h, .Tab)
			if app.focus.region == .Find && !find_list_has_keys(d) {seen += 1}
			got, _, ok := ft_drawn(app, h, W, H)
			if w := ft_want(r, V.card.y, V.card.y + V.card.h); !ok || got != w {
				ring_bad += 1
				if first_bad == "" {first_bad = fmt.tprintf("%s: drawn %v, the control's ring %v", names[k], got, w)}
			}
		}
		ft_chk(&bad, seen == want && ring_bad == 0, fmt.tprintf("...then every control of the bar, the end button last, each with its ring (%d of %d, %d wrong%s%s)", seen, want, ring_bad, " -- first: " if ring_bad > 0 else "", first_bad))
		ft_key(app, h, .Tab)
		ft_chk(&bad, app.focus == {} && d.find.field == 0 && find_field_has_keys(d), "...and the search field again")
		back := 0
		for _ in 0 ..< want {
			ft_key(app, h, .Tab, true)
			if app.focus.region == .Find {back += 1}
		}
		ft_key(app, h, .Tab, true)
		list := find_list_has_keys(d)
		ft_key(app, h, .Tab, true)
		ft_chk(&bad, back == want && list && d.find.field == 1 && find_field_has_keys(d), fmt.tprintf("Shift+Tab goes the same way back (%d of %d, the list %v, field %d)", back, want, list, d.find.field))
		// Enter on the switch and on the end button does what a click does.
		stops := find_focus_stops(V)
		on := d.find.show_context
		app.focus = {region = .Find, index = len(stops) - 2}
		ft_key(app, h, .Enter)
		ft_chk(&bad, d.find.show_context != on && app.focus.region == .Find, "Enter on the switch turns nearby lines on; the focus stays")
		ft_key(app, h, .Enter)
		// Find's own chords work from a button of it.
		r := key_route(app, d, plat.Key_Event{key = .L, ctrl = true}, 20)
		r2 := key_route(app, d, plat.Key_Event{key = .C, alt = true}, 20)
		r3 := key_route(app, d, plat.Key_Event{key = .F3}, 20)
		ft_chk(&bad, r.cmd == .Find_Toggle_Filter && r2.cmd == .Find_Toggle_Case && r3.cmd == .Find_Step_Next, fmt.tprintf("Ctrl+L, Alt+C and F3 on a button are Find's (%v, %v, %v)", r.cmd, r2.cmd, r3.cmd))
		app.focus = {region = .Find, index = len(stops) - 1}
		ft_key(app, h, .Enter)
		ft_chk(&bad, !d.filter && !d.find.active && app.focus == {} && focus_current(app, d) == .Editor, "Enter on the end button ends the filter; the text has the keyboard")
		return
	}

	// The find card: Tab from its fields reaches every button and chip, goes
	// round, and the ring is each control's own rect from ui.find_card_layout.
	@(private = "file")
	ft_find_part :: proc(app: ^App, h: ^Headless_Gpu, d: ^Document, W, H: f32) -> (bad: int) {
		t := &h.text
		find_set_filter(d, false)
		find_recompute(d)
		find_wait(d)
		if !d.find.replace_mode {command_dispatch(.Find_Toggle_Replace_Mode, {}, app, &h.window, t, 20)}
		if !d.find.case_sens {
			find_toggle_case(d)
			find_wait(d)
		}
		focus_region_set(app, d, .Find, t, &h.window)
		d.find.field = 0
		V := find_card(d, t, W, find_env(app, d))
		// The controls the card shows, counted from the layout's own fields.
		want := 2 + 4 + V.n_chips + int(V.acts[0].w > 0) + int(V.acts[1].w > 0) + 1
		stops := find_focus_stops(V)
		ft_chk(&bad, len(stops) == want && V.n_chips >= 1 && V.r_field.w > 0, fmt.tprintf("the find card has one stop per control it shows (%d stops, %d controls, %d chips)", len(stops), want, V.n_chips))
		ft_key(app, h, .Tab)
		ft_chk(&bad, d.find.field == 1 && app.focus == {} && focus_current(app, d) == .Find, "Tab from the query is the replace field, as before")
		ft_key(app, h, .Tab)
		ft_chk(&bad, app.focus.region == .Find && app.focus.index == 2, fmt.tprintf("Tab from the replace field is the first button (%v %d)", app.focus.region, app.focus.index))
		// Each control's rect read from the card's layout BY NAME, not from the stops.
		rect_of :: proc(V: Find_Card_View, hit: ui.Find_Hit) -> ui.Rect {
			#partial switch hit.kind {
			case .Prev:
				return V.prev
			case .Next:
				return V.next
			case .Options:
				return V.options
			case .Close:
				return V.close
			case .Chip, .Chip_X:
				return V.chips[hit.index].box
			case .Replace:
				return V.acts[0]
			case .Replace_All:
				return V.acts[1]
			case .Link:
				return V.link
			}
			return {}
		}
		seen, ring_bad, first_bad := 0, 0, ""
		kinds := strings.builder_make(context.temp_allocator)
		for k in 2 ..< len(stops) {
			if app.focus.region == .Find && app.focus.index == k {seen += 1}
			hit := find_focus_hit(V, k)
			fmt.sbprintf(&kinds, "%v ", hit.kind)
			c := rect_of(V, hit)
			r, stroke, ok := ft_drawn(app, h, W, H)
			if w := ft_want(c, V.card.y, V.card.y + V.card.h); !ok || r != w || stroke != sx(2) || c.w <= 0 {
				ring_bad += 1
				if first_bad == "" {first_bad = fmt.tprintf("%v[%d]: drawn %v, the control's ring %v", hit.kind, hit.index, r, w)}
			}
			ft_key(app, h, .Tab if k % 2 == 0 else .Right)
		}
		ft_chk(&bad, seen == len(stops) - 2, fmt.tprintf("Tab and Right reach every button and chip in order (%d of %d: %s)", seen, len(stops) - 2, strings.to_string(kinds)))
		ft_chk(&bad, ring_bad == 0, fmt.tprintf("find card: the ring drawn is the ring of each control's layout rect (%d wrong%s%s)", ring_bad, " -- first: " if ring_bad > 0 else "", first_bad))
		ft_chk(&bad, app.focus == {} && d.find.field == 0 && focus_current(app, d) == .Find, fmt.tprintf("Tab after the last control goes round to the query field (%v %d, field %d)", app.focus.region, app.focus.index, d.find.field))
		ft_key(app, h, .Tab, true)
		ft_chk(&bad, app.focus.region == .Find && app.focus.index == len(stops) - 1, fmt.tprintf("Shift+Tab from the query is the last control (%d of %d)", app.focus.index, len(stops)))
		go :: proc(app: ^App, V: Find_Card_View, kind: ui.Find_Hit_Kind) -> bool {
			for k in 0 ..< ui.FIND_STOP_MAX {
				if find_focus_hit(V, k).kind == kind {
					app.focus = {region = .Find, index = k}
					return true
				}
			}
			return false
		}
		if go(app, V, .Next) && find_total(d) > 1 {
			at, cur := app.focus.index, d.find.current
			ft_key(app, h, .Enter)
			ft_chk(&bad, d.find.current != cur && app.focus == (Focus_Id{region = .Find, index = at}), fmt.tprintf("Enter on Next steps to the next hit and the focus stays on the button (%d -> %d)", cur, d.find.current))
		} else {
			ft_chk(&bad, false, "the card has a Next button and more than one hit")
		}
		if go(app, V, .Options) {
			at := app.focus.index
			ft_key(app, h, .Enter)
			ft_chk(&bad, find_options_menu_open(app), "Enter on Options opens its menu")
			ft_key(app, h, .Escape)
			ft_chk(&bad, !menu_is_active(app) && app.focus == (Focus_Id{region = .Find, index = at}), "Esc closes the menu and the focus is back on Options")
		}
		if go(app, V, .Chip_X) {
			ft_key(app, h, .Enter)
			find_wait(d)
			ft_chk(&bad, !d.find.case_sens, "Enter on the Match case chip turns the option off")
		} else {
			ft_chk(&bad, false, "the card shows a chip with a close target")
		}
		_ = go(app, find_card(d, t, W, find_env(app, d)), .Prev)
		ft_key(app, h, .Escape)
		ft_chk(&bad, app.focus == {} && d.find.active && focus_current(app, d) == .Find, "Esc gives the keys back to the field; the card stays")
		// Find only (no replace row): Tab from the query goes to the buttons.
		command_dispatch(.Find_Toggle_Replace_Mode, {}, app, &h.window, t, 20)
		d.find.field = 0
		ft_key(app, h, .Tab)
		V = find_card(d, t, W, find_env(app, d))
		ft_chk(&bad, !d.find.replace_mode && app.focus.region == .Find && find_focus_hit(V, app.focus.index).kind == .Prev, "with no replace row, Tab from the query is the first button")
		ft_key(app, h, .Escape)
		// The filter view: Tab from the search field is the list, and from there it goes on
		// to the buttons (it turned back to the field, so Tab never reached them).
		find_set_filter(d, true)
		find_recompute(d)
		find_wait(d)
		ft_key(app, h, .Tab)
		ft_chk(&bad, find_list_has_keys(d) && app.focus == {}, "in the filter Tab from the search field is the list, as before")
		ft_key(app, h, .Tab)
		V = find_card(d, t, W, find_env(app, d))
		ft_chk(&bad, !find_list_has_keys(d) && app.focus.region == .Find && find_focus_hit(V, app.focus.index).kind == .Prev, "...and from the list the first button")
		ft_key(app, h, .Tab, true)
		ft_key(app, h, .Tab, true)
		ft_chk(&bad, find_field_has_keys(d) && app.focus == {} && d.find.field == 0, "...and Shift+Tab, twice, the search field")
		ft_key(app, h, .Tab, true)
		V = find_card(d, t, W, find_env(app, d))
		ft_chk(&bad, app.focus.region == .Find && find_focus_hit(V, app.focus.index).kind == .Close, "...and once more the last control, the end button")
		ft_key(app, h, .Escape)
		ft_chk(&bad, d.filter && app.focus == {} && find_field_has_keys(d), "Esc on a button is the field again; the filter stays")
		return
	}

	@(private = "file")
	ft_run :: proc(width, height: i32, scale: f32) -> (bad: int) {
		fmt.printfln("-- %d x %d at %.0f %% --", width, height, scale * 100)
		saved_scale := UI_SCALE
		defer UI_SCALE = saved_scale
		h: Headless_Gpu
		if !headless_gpu_init(&h, width, height, "focustest") {return 1}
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

		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 60 {fmt.sbprintf(&sb, "%s line %d\n", "ERROR" if i % 7 == 3 else "info", i)}
		_ = ft_new_doc(&app, "# one\n\ntext\n", "notes.md")
		_ = ft_new_doc(&app, "a,b\n1,2\n", "data.csv")
		d := ft_new_doc(&app, strings.to_string(sb), "server.log")
		menu_bar_apply(&app, W)

		// --- 1. the regions, in F6 order ------------------------------------------
		ft_chk(&bad, focus_current(&app, d) == .Editor, "at rest the keys are with the text")
		got := ft_walk(&app, &h, 4)
		ft_chk(&bad, got == "Editor Footer Title Editor", fmt.tprintf("F6 with no find card: editor, footer, title row, and round (%s)", got))
		ft_key(&app, &h, .F6, true)
		ft_chk(&bad, focus_current(&app, d) == .Title, fmt.tprintf("Shift+F6 goes back (%v)", focus_current(&app, d)))
		ft_key(&app, &h, .Escape)
		ft_chk(&bad, focus_current(&app, d) == .Editor && app.focus == {}, "Esc gives the keys back to the text")

		find_open(d, false, true)
		for r in "ERROR" {find_input_rune(d, r)}
		find_wait(d)
		ft_chk(&bad, focus_current(&app, d) == .Find, "with the find card up the keys are in its field")
		got = ft_walk(&app, &h, 5)
		ft_chk(&bad, got == "Find Footer Title Editor Find", fmt.tprintf("F6 with the card: the text is a place too, the card stays open (%s)", got))

		find_set_filter(d, true)
		find_recompute(d)
		find_wait(d)
		got = ft_walk(&app, &h, 5)
		ft_chk(&bad, got == "Find Footer Title Editor Find", fmt.tprintf("F6 in the filter: the bar is Find, the list stands in for the text (%s)", got))
		ft_chk(&bad, !find_list_has_keys(d), "...and Find has the keys again, not the list")
		// A list with no line takes no keys: F6 skips it.
		clear(&d.find.query)
		for r in "zzzz" {find_input_rune(d, r)}
		find_wait(d)
		got = ft_walk(&app, &h, 4)
		ft_chk(&bad, got == "Find Footer Title Find", fmt.tprintf("F6 over an empty list goes past it (%s)", got))
		clear(&d.find.query)
		for r in "ERROR" {find_input_rune(d, r)}
		find_wait(d)

		// --- 2 and 3. every control: reachable by Tab, and ringed where it is -----
		// The title row.
		focus_region_set(&app, d, .Title, t, &h.window)
		B := title_bar(&app, &h.window, t, W)
		want_n := (B.n_titles if B.titles_on else 0) + int(B.menu_btn_on) + len(B.views) + int(B.over_on) + int(B.plus_on) + int(B.search_on)
		stops := title_focus_stops(B)
		ft_chk(&bad, len(stops) == want_n && want_n >= 3, fmt.tprintf("the title row has one stop per control the layout shows (%d stops, %d controls)", len(stops), want_n))
		on_tab := false
		if app.focus.index < len(stops) {on_tab = stops[app.focus.index].kind == .Tab && stops[app.focus.index].index == app.active}
		ft_chk(&bad, on_tab, "F6 into the title row starts on the active tab")
		for _ in 0 ..< len(stops) + 2 {ft_key(&app, &h, .Tab, true)}
		ft_chk(&bad, app.focus.index == 0, fmt.tprintf("Shift+Tab walks to the first control and stops there (%d)", app.focus.index))
		seen, ring_bad, first_bad := 0, 0, ""
		for k in 0 ..< len(stops) {
			if app.focus.index == k {seen += 1}
			// The control's rect from the row's own layout, by kind.
			c: ui.Rect
			s := stops[k]
			switch s.kind {
			case .Menu:
				c = B.titles[s.index]
			case .Menu_Button:
				c = B.menu_btn
			case .Tab:
				for v in B.views {if v.slot == s.index {c = v.card}}
			case .Overflow:
				c = B.over
			case .Plus:
				c = B.plus
			case .Search:
				c = B.search
			case .Find, .Sheet, .Question, .Notice_Action, .Notice_Close, .Tab_Note, .Wait_Close:
			}
			r, stroke, ok := ft_drawn(&app, &h, W, H)
			if w := ft_want(c, 0, B.height); !ok || r != w || stroke != sx(2) || c.w <= 0 {
				ring_bad += 1
				if first_bad == "" {first_bad = fmt.tprintf("%v[%d]: drawn %v, the control's ring %v", s.kind, s.index, r, w)}
			}
			ft_key(&app, &h, .Tab if k % 2 == 0 else .Right)
		}
		ft_chk(&bad, seen == len(stops), fmt.tprintf("Tab and Right reach every title-row control in order (%d of %d)", seen, len(stops)))
		ft_chk(&bad, ring_bad == 0, fmt.tprintf("title row: the ring drawn is the ring of each control's layout rect (%d wrong%s%s)", ring_bad, " -- first: " if ring_bad > 0 else "", first_bad))
		ft_chk(&bad, app.focus.index == len(stops) - 1, "Tab stops on the last control: F6 is the way out")

		// The filter bar.
		focus_region_set(&app, d, .Find, t, &h.window)
		bad += ft_bar_part(&app, &h, d, W, H)
		find_open(d, false, true)
		find_set_filter(d, true)
		find_wait(d)

		// The footer.
		// The log tab's cells, then the Markdown tab's, whose Write | Split | Read
		// switch is one stop per SEGMENT (the ring is the segment's, not the cell's).
		segs_seen := 0
		for slot in ([]int{app.active, 0}) {
			app_activate(&app, slot)
			fd := app_active(&app)
			focus_region_set(&app, fd, .Footer, t, &h.window)
			F := doc_footer_layout(&app, fd, t, W, H)
			fstops := footer_stops(&F)
			for _ in 0 ..< len(fstops) + 2 {ft_key(&app, &h, .Tab, true)}
			seen, ring_bad, first_bad = 0, 0, ""
			for s, i in fstops {
				F = doc_footer_layout(&app, fd, t, W, H)
				c, seg := footer_focused(&app, &F)
				if c != nil && c.kind == s.k && seg == s.seg {seen += 1}
				cell := footer_cell_of(&F, s.k)
				box := cell.o.segs[s.seg] if s.seg >= 0 else cell.o.box
				if s.seg >= 0 {segs_seen += 1}
				r, _, ok := ft_drawn(&app, &h, W, H)
				if w := ft_want(box, F.bar.y, H); !ok || r != w {
					ring_bad += 1
					if first_bad == "" {first_bad = fmt.tprintf("%v seg %d: drawn %v, the cell's ring %v", s.k, s.seg, r, w)}
				}
				ft_key(&app, &h, .Tab if i % 2 == 0 else .Right)
			}
			name := "log" if slot != 0 else "Markdown"
			ft_chk(&bad, seen == len(fstops) && len(fstops) >= 2, fmt.tprintf("Tab and Right reach every footer cell of the %s tab in order (%d of %d)", name, seen, len(fstops)))
			ft_chk(&bad, ring_bad == 0, fmt.tprintf("footer, %s tab: the ring drawn is the ring of each cell's layout rect (%d wrong%s%s)", name, ring_bad, " -- first: " if ring_bad > 0 else "", first_bad))
		}
		ft_chk(&bad, segs_seen >= 3, fmt.tprintf("...and the Markdown tab's view switch gave one stop per segment (%d)", segs_seen))
		app_activate(&app, 2)
		d = app_active(&app)

		// The find card's buttons and chips.
		bad += ft_find_part(&app, &h, d, W, H)

		// No keyboard focus, no ring; a ring is keyboard-only.
		focus_region_set(&app, d, .Find, t, &h.window)
		_, _, any := ft_drawn(&app, &h, W, H)
		ft_chk(&bad, !any, "the keys in the find field: the main window draws no ring")
		focus_region_set(&app, d, .Footer, t, &h.window)
		dl: rd.Draw_List
		rd.begin(&dl, nil, nil, nil)
		focus_ring_pass(&dl, &app, d, t, &h.window, W, H, false)
		ft_chk(&bad, len(dl.rects) == 0, "after a pointer press (kbd_nav off) the footer's ring is not drawn")

		// --- 4. Enter, and where the focus goes afterwards ------------------------
		find_close(d)
		focus_region_set(&app, d, .Title, t, &h.window)
		B = title_bar(&app, &h.window, t, W)
		stops = title_focus_stops(B)
		goto :: proc(app: ^App, stops: []Focus_Stop, kind: Focus_Stop_Kind, index := -1) -> bool {
			for s, i in stops {
				if s.kind == kind && (index < 0 || s.index == index) {
					app.focus.index = i
					return true
				}
			}
			return false
		}
		opener := Focus_Stop_Kind.Menu if B.titles_on else Focus_Stop_Kind.Menu_Button
		if goto(&app, stops, opener) {
			at := app.focus.index
			ft_key(&app, &h, .Enter)
			ft_chk(&bad, menu_is_active(&app) && app.menu.open >= 0, fmt.tprintf("Enter on the focused %v opens its menu", opener))
			ft_key(&app, &h, .Escape)
			if menu_is_active(&app) {ft_key(&app, &h, .Escape)}
			ft_chk(&bad, !menu_is_active(&app) && focus_current(&app, app_active(&app)) == .Title && app.focus.index == at, "Esc closes the menu and the focus is back on that control")
		} else {
			ft_chk(&bad, false, "the title row has a menu control to focus")
		}
		if goto(&app, stops, .Tab, 0) {
			ft_key(&app, &h, .Enter)
			ft_chk(&bad, app.active == 0 && focus_current(&app, app_active(&app)) == .Title, fmt.tprintf("Enter on a tab switches to it and keeps the focus in the row (active %d)", app.active))
		}
		if goto(&app, stops, .Search) {
			ft_key(&app, &h, .Enter)
			ft_chk(&bad, app.palette.active, "Enter on the search button opens the palette")
			ft_key(&app, &h, .Escape)
			ft_chk(&bad, !app.palette.active && focus_current(&app, app_active(&app)) == .Title, "Esc closes it and the focus is back in the title row")
		}
		// A command picked from the menu leaves the title row.
		if goto(&app, stops, opener) {
			ft_key(&app, &h, .Enter)
			menu_run_pick(&app, Menu_Item{cmd = .Toggle_Wrap}, {}, &h.window, t, 20)
			ft_chk(&bad, app.focus == {} && focus_current(&app, app_active(&app)) == .Editor, "a command picked from that menu gives the keys to the text")
		}
		if B.plus_on {
			focus_region_set(&app, app_active(&app), .Title, t, &h.window)
			n0 := 0
			for x in app.docs {if x != nil {n0 += 1}}
			if goto(&app, title_focus_stops(title_bar(&app, &h.window, t, W)), .Plus) {ft_key(&app, &h, .Enter)}
			n1 := 0
			for x in app.docs {if x != nil {n1 += 1}}
			ft_chk(&bad, n1 == n0 + 1 && app.focus == {}, fmt.tprintf("Enter on + opens a tab and the keys are in its text (%d -> %d tabs)", n0, n1))
		}
		// A modified chord still works from a region (it is not a field).
		focus_region_set(&app, app_active(&app), .Title, t, &h.window)
		r := key_route(&app, app_active(&app), plat.Key_Event{key = .P, ctrl = true}, 20)
		ft_chk(&bad, r.ctx == .Region && r.cmd == .Palette_Open, fmt.tprintf("Ctrl+P from the title row is still the palette (%v in %v)", r.cmd, r.ctx))
		r = key_route(&app, app_active(&app), plat.Key_Event{key = .Backspace}, 20)
		ft_chk(&bad, r.cmd == .None, fmt.tprintf("...and Backspace reaches nothing: the text is not edited from the row (%v)", r.cmd))

		// --- 5. the modal surfaces: the Settings sheet and the question -----------
		focus_region_set(&app, app_active(&app), .Editor, t, &h.window)
		saved_theme := g_theme
		bad += ft_modal_part(&app, &h, W, H)
		g_theme = saved_theme
		return
	}
}
