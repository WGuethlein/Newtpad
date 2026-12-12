// Layer: program -- `findcardtest` (Hearth batch 6): the find card and the
// matching-lines band, through their one producers and through real frames.
//
//   1. the card's seam at 100/125/150/200 % and 360/480/640/1280 wide, with 0-4
//      chips and with and without the replace row: every glyph the card draws is
//      inside the card, inside the control it labels, and every label holds ink;
//   2. the current match is never under the card -- plain, wrapped, field-wrapped,
//      panned, in Split and in the filter view, and on line 1 (headroom);
//   3. a press one pixel outside the card is the text's, one pixel inside is the
//      card's (and so is a right press);
//   4. one chip per option that is on, and the Options menu's rows and chords;
//   5. the count's words (`3 of 26`, `No matches`, a pattern's reason);
//   6. Esc closes one level: the Options menu, then the card;
//   7. the gap rows' quiet band in a real frame; the footer's position text.
//
// The dispatch arm is in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	fc_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	fc_new_doc :: proc(app: ^App, src, name: string) -> ^Document {
		c := make([]u8, len(src))
		copy(c, transmute([]u8)src)
		d := new(Document)
		d^ = doc_from_content(c, name, .UTF8)
		d.wrap = false
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	@(private = "file")
	fc_type :: proc(d: ^Document, q: string) {
		clear(&d.find.query)
		for r in q {find_input_rune(d, r)}
		find_wait(d)
	}

	find_card_test :: proc() -> int {
		bad := 0
		fmt.println("findcardtest:")
		bad += fc_seam_part()
		bad += fc_obstruct_part()
		bad += fc_press_part()
		bad += fc_chips_part()
		bad += fc_count_part()
		bad += fc_esc_part()
		bad += fc_band_part()
		return bad
	}

	// --- 1. the seam, in real frames ------------------------------------------------
	@(private = "file")
	fc_seam_part :: proc() -> (bad: int) {
		fmt.println("-- the card's seam: drawn == laid out, 4 DPIs x 4 widths x 0-4 chips x replace --")
		g_theme = theme_dark()
		n_ok, n_all := 0, 0
		first := ""
		for width in ([]i32{360, 480, 640, 1280}) {
			hgt := i32(240) if width == 360 else i32(720) // the minimum window is 360 x 240
			h: Headless_Gpu
			if !headless_gpu_init(&h, width, hgt, "findcardtest") {return bad + 1}
			defer headless_gpu_destroy(&h)
			for dpi in ([]u32{96, 120, 144, 192}) {
				h.window.dpi = dpi
				for chips in 0 ..= 4 {
					for replace in ([]bool{false, true}) {
						free_all(context.temp_allocator)
						app: App
						menu_init(&app.menu)
						app.settings = settings_default()
						d := fc_new_doc(&app, "alpha WWW beta\nsecond alpha line\n", "seam.txt")
						if chips == 4 {_ = fc_new_doc(&app, "alpha\n", "other.txt");app_activate(&app, 0)}
						rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
						active_render_ctx = &rc
						BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
						metrics_recompute(&rc)
						find_open(d, replace, true)
						fc_type(d, "alpha")
						if replace {append(&d.find.replace, ..transmute([]u8)string("omega"))}
						if chips >= 1 {d.find.case_sens = true}
						if chips >= 2 {d.find.whole_word = true}
						if chips >= 3 {d.find.regex = true}
						if chips >= 4 {app.find_all = true}
						find_recompute(d)
						find_wait(d)
						// The frame under the card first -- the same caret, the card shut: what
						// the card covers (a gutter number turned current, say) is not its ink.
						// Keyed WITHOUT the colour: the current hit's glyphs change colour when the card opens.
						Gk :: struct {pos, size, uv_min, uv_max: [2]f32}
						base_g := make(map[Gk]int, 256, context.temp_allocator)
						{
							d.find.active = false
							bg := make([dynamic]plat.Text_Instance, context.temp_allocator)
							render_frame(&rc, false)
							plat.draw_capture(&bg)
							render_frame(&rc, false)
							plat.draw_capture(nil)
							for g in bg {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] += 1}
							d.find.active = true
						}
						glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
						render_frame(&rc, false)
						plat.draw_capture(&glyphs)
						render_frame(&rc, false)
						plat.draw_capture(nil)
						W := f32(width)
						V := find_card(d, &h.text, W, find_env(&app, d))
						if width == 1280 && dpi == 96 && chips == 0 && !replace {
							// The current hit's text is On_Match_Current, on its five
							// letters only (the fill alone left dark-theme text unreadable).
							oncur := 0
							for g in glyphs {if g.color == g_theme[.On_Match_Current] && g.size.x > 0 {oncur += 1}}
							fc_chk(&bad, find_sel_is_current(d) && oncur == 5, fmt.tprintf("the current hit \"alpha\" draws its 5 letters in On_Match_Current (%d glyphs; on the hit %v)", oncur, find_sel_is_current(d)))
						}
						Box :: struct {
							r:     ui.Rect,
							what:  string,
							label: bool,
						}
						boxes := make([dynamic]Box, context.temp_allocator)
						append(&boxes, Box{V.text, "query text", true})
						if V.count.w > 0 {append(&boxes, Box{V.count, "count", true})}
						for k in 0 ..< V.n_chips {
							c := V.chips[k]
							lr := ui.Rect{c.box.x, c.box.y, (c.x.x if c.x.w > 0 else c.box.x + c.box.w) - c.box.x, c.box.h}
							append(&boxes, Box{lr, fmt.tprintf("chip %d label", k), true})
							if c.x.w > 0 {append(&boxes, Box{c.x, fmt.tprintf("chip %d x", k), false})}
						}
						for r, k in ([4]ui.Rect{V.prev, V.next, V.options, V.close}) {append(&boxes, Box{r, fmt.tprintf("button %d", k), false})}
						for k in 0 ..< 2 {if V.acts[k].w > 0 {append(&boxes, Box{V.acts[k], fmt.tprintf("action %d", k), true})}}
						if V.r_field.w > 0 {append(&boxes, Box{V.r_text, "replace text", true})}
						append(&boxes, Box{V.link, "link", true})
						inked := make([]int, len(boxes), context.temp_allocator)
						why := ""
						outside, straddle := 0, 0
						c := V.card
						for g in glyphs {
							if g.size.x <= 0 || g.size.y <= 0 {continue}
							if n, under := base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}]; under && n > 0 {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] = n - 1;continue}
							gx0, gy0, gx1, gy1 := g.pos.x, g.pos.y, g.pos.x + g.size.x, g.pos.y + g.size.y
							// Only the card's glyphs: anything drawn over the card's box.
							if !(gx0 < c.x + c.w && gx1 > c.x && gy0 < c.y + c.h && gy1 > c.y) {continue}
							if gx0 < c.x - 1 || gx1 > c.x + c.w + 1 || gy0 < c.y - 1 || gy1 > c.y + c.h + 1 {
								outside += 1
								if why == "" {why = fmt.tprintf("glyph %.0f..%.0f x %.0f..%.0f runs out of the card %.0f..%.0f x %.0f..%.0f", gx0, gx1, gy0, gy1, c.x, c.x + c.w, c.y, c.y + c.h)}
							}
							for b, bi in boxes {
								r := b.r
								if !(gx0 < r.x + r.w && gx1 > r.x && gy0 < r.y + r.h && gy1 > r.y) {continue}
								if gx0 >= r.x - 2 && gx1 <= r.x + r.w + 2 {
									inked[bi] += 1
								} else {
									straddle += 1
									if why == "" {why = fmt.tprintf("%s: glyph x %.0f..%.0f y %.0f..%.0f col %v vs box %.0f..%.0f y %.0f..%.0f", b.what, gx0, gx1, gy0, gy1, g.color, r.x, r.x + r.w, r.y, r.y + r.h)}
								}
							}
						}
						empty := 0
						for b, bi in boxes {if b.label && inked[bi] == 0 {empty += 1;if why == "" {why = fmt.tprintf("%s holds no glyph", b.what)}}}
						// The chips the card shows: every option that is on, or the fold.
						want_chips := chips
						chip_ok := V.n_chips == want_chips || (V.folded && V.n_chips == 1 && want_chips > 0)
						if !chip_ok && why == "" {why = fmt.tprintf("%d chips shown for %d options on", V.n_chips, want_chips)}
						// Inside the window, clear of the editor's right edge.
						er := doc_editor_right(d, W, app.settings.split_frac)
						in_win := c.x >= 0 && c.x + c.w <= er + 0.5
						if !in_win && why == "" {why = fmt.tprintf("card %.0f..%.0f leaves the editor (right %.0f)", c.x, c.x + c.w, er)}
						ok := outside == 0 && straddle == 0 && empty == 0 && chip_ok && in_win
						n_all += 1
						if ok {n_ok += 1} else if first == "" {first = fmt.aprintf("%dpx @%d%% chips %d replace %v: %s", width, dpi * 100 / 96, chips, replace, why)}
						if !ok || (chips == 2 && replace && dpi == 96) {
							fc_chk(&bad, ok, fmt.tprintf("%4d px @%3d%% chips %d replace %-5v: card %.0fx%.0f, %d glyphs out, %d straddling, %d empty labels%s%s", width, dpi * 100 / 96, chips, replace, c.w, c.h, outside, straddle, empty, " -- " if why != "" else "", why))
						}
						active_render_ctx = nil
						app_destroy(&app)
					}
				}
			}
		}
		fc_chk(&bad, n_ok == n_all, fmt.tprintf("%d of %d combinations drawn exactly as laid out%s%s", n_ok, n_all, " -- first: " if first != "" else "", first))
		return
	}

	// --- 2. the obstruction ---------------------------------------------------------
	Fc_View :: enum {
		Plain,
		Line_One,
		Wrap,
		Field_Wrap,
		H_Scroll,
		Split,
		Filter,
	}

	@(private = "file")
	fc_obstruct_part :: proc() -> (bad: int) {
		fmt.println("-- the current match is never under the card --")
		g_theme = theme_dark()
		t: plat.Text
		plat.text_load_faces(&t)
		for view in Fc_View {
			for dpi in ([]u32{96, 144}) {
				bad += fc_obstruct_case(&t, view, dpi)
			}
		}
		return
	}

	@(private = "file")
	fc_obstruct_case :: proc(t: ^plat.Text, view: Fc_View, dpi: u32) -> (bad: int) {
		free_all(context.temp_allocator)
		win: plat.Window
		win.dpi = dpi
		win.width, win.height = 1280, 800
		rc := Render_Ctx{window = &win, text = t}
		metrics_recompute(&rc)
		px, char_w, lh := rc.px, rc.char_w, rc.line_h
		W, H := f32(win.width), f32(win.height)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		// Where the card will be, so the needle can be put under it: a throwaway
		// document of the same kind gives the card's box.
		name := "obs.md" if view == .Split else ("obs.csv" if view == .Field_Wrap else "obs.txt")
		NEEDLE :: "NEEDLE"
		target_line := 0 if view == .Line_One else 120
		build :: proc(col, target_line: int, view: Fc_View) -> string {
			sb := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 200 {
				if i == target_line {
					switch view {
					case .Field_Wrap:
						// Fields of 12, the needle in a field that lands under the card.
						for k in 0 ..< col / 13 {fmt.sbprintf(&sb, "f%02d-aaaaaaaa,", k % 100)}
						strings.write_string(&sb, NEEDLE)
						strings.write_string(&sb, ",tail,tail")
					case .Wrap:
						for _ in 0 ..< col + 400 {strings.write_byte(&sb, 'w')}
						strings.write_string(&sb, " ")
						for _ in 0 ..< col {strings.write_byte(&sb, 'x')}
						strings.write_string(&sb, NEEDLE)
					case .H_Scroll:
						for _ in 0 ..< col + 600 {strings.write_byte(&sb, '.')}
						strings.write_string(&sb, NEEDLE)
					case .Plain, .Line_One, .Split, .Filter:
						for _ in 0 ..< col {strings.write_byte(&sb, '.')}
						strings.write_string(&sb, NEEDLE)
					}
				} else if view == .Field_Wrap {
					fmt.sbprintf(&sb, "a,b,c%d", i)
				} else {
					fmt.sbprintf(&sb, "line %d", i)
				}
				strings.write_byte(&sb, '\n')
			}
			return strings.to_string(sb)
		}
		// A throwaway document of the same kind and length: where the card sits
		// (Split moves it) and where the text starts (the gutter), so the needle
		// can be put under the card's middle.
		col := 4
		{
			// (A tab of its own: the index only runs on a document in the app.)
			tmp := fc_new_doc(&app, build(10, target_line, view), name)
			if view == .Split {tmp.md_mode = .Split}
			tmp.find.active = true
			card := find_card(tmp, t, W, {split = app.settings.split_frac}).card
			tmp.find.active = false
			doc_update_gutter(tmp, char_w)
			col = max(4, int((card.x + card.w * 0.5 - col_x(char_w, 0, 0)) / char_w))
		}
		d := fc_new_doc(&app, build(col, target_line, view), name)
		#partial switch view {
		case .Wrap:
			d.wrap = true
		case .Field_Wrap:
			d.field_wrap = true
		case .Split:
			d.md_mode = .Split
		}
		fd: Frame_Doc
		rows, drawn, _, _ := frame_doc_resync(&fd, &app, t, &win, d, lh, px, char_w)
		find_open(d, false, true)
		fc_type(d, NEEDLE)
		lo := 0
		if len(d.find.matches) > 0 {lo = d.find.matches[0]}
		d.find.current = 0
		d.anchor, d.cursor = lo, lo + len(NEEDLE)
		label := fmt.tprintf("%v @%d%%", view, dpi * 100 / 96)
		if view == .Filter {
			find_set_filter(d, true)
			find_wait(d)
			rows, drawn, _, _ = frame_doc_resync(&fd, &app, t, &win, d, lh, px, char_w)
			filter_sel_set(d, lo, false)
			filter_sel_set(d, lo + len(NEEDLE), true)
			// The match row on the top row, then the main loop's reveal.
			ri, _ := filter_row_of(d, lo)
			d.filter_top, d.filter_top_off = ri, 0
			filter_ensure_caret_visible(d, t, rows, drawn)
		} else {
			// The match's row on the top row of the view: where it would sit under
			// the card. Then the main loop's own ensure-visible (it pans an h-scroll).
			if view != .Line_One {
				d.top = base.pt_line_start(&d.pt, lo)
				if doc_wraps(d) {
					// The visual row holding the match.
					it := visible_begin(d, t, 400)
					for {
						_, start, _, vis_end, _, _, ok := visible_next(&it)
						if !ok {break}
						if lo >= start && lo < vis_end {d.top = start;break}
					}
				}
			}
			// Panned so the needle sits at the card's column (the user scrolled
			// sideways along the line before stepping to it).
			if view == .H_Scroll {d.h_scroll = 600}
			rows, drawn, _, _ = frame_doc_resync(&fd, &app, t, &win, d, lh, px, char_w)
			doc_ensure_cursor_visible(d, t, rows, drawn)
		}
		rows, drawn, _, _ = frame_doc_resync(&fd, &app, t, &win, d, lh, px, char_w)
		V := find_card(d, t, W, find_env(&app, d))
		doc_update_hscroll(d) // the frame mirrors the pan before anything reads a column
		before := find_card_covers_match(d, t, px, char_w, drawn, V.card)
		fc_chk(&bad, before, fmt.tprintf("%s: precondition -- the match starts under the card (top %d, h_scroll %d)", label, d.top, d.h_scroll))
		_ = find_card_clear(d, t, V.card, px, char_w, H)
		rows, drawn, _, _ = frame_doc_resync(&fd, &app, t, &win, d, lh, px, char_w)
		after := find_card_covers_match(d, t, px, char_w, drawn, V.card)
		q: [64]plat.Quad
		n := doc_selection_rects(d, t, px, char_w, drawn, q[:])
		top_ok := n > 0 && q[0].pos.y >= CONTENT_TOP + TOP_INSET - 0.5 && q[n - 1].pos.y + q[n - 1].size.y <= H - doc_bottom_bar_h(d) + 0.5
		fc_chk(&bad, !after && top_ok, fmt.tprintf("%s: after the clear the match is on screen and clear of the card (covered %v, %d rects, first y %.0f, card bottom %.0f, headroom %.0f)", label, after, n, q[0].pos.y if n > 0 else -1, V.card.y + V.card.h, find_headroom(d)))
		if view == .Line_One {
			fc_chk(&bad, find_headroom(d) > 0 && TOP_INSET >= find_headroom(d), fmt.tprintf("%s: line 1 cannot scroll, so the card asks for headroom (%.0f, inset %.0f)", label, find_headroom(d), TOP_INSET))
			// The next hit is far from the card (line 3, column 0): the headroom
			// the first one asked for goes, rather than pushing the view down for good.
			l3 := doc_line_offset(d, 2)
			d.anchor, d.cursor = l3, l3 + 4
			_ = find_card_clear(d, t, V.card, px, char_w, H)
			fc_chk(&bad, find_headroom(d) == 0, fmt.tprintf("%s: a later hit clear of the card gives the headroom back (%.0f)", label, find_headroom(d)))
			find_close(d)
			fc_chk(&bad, find_headroom(d) == 0 && d.find.headroom == 0, "...and closing the card gives it back")
		}
		return
	}

	// --- 3. presses at the card's edge ----------------------------------------------
	@(private = "file")
	fc_press_part :: proc() -> (bad: int) {
		fmt.println("-- a press one pixel outside the card is the text's; inside, the card's --")
		g_theme = theme_dark()
		t: plat.Text
		plat.text_load_faces(&t)
		win: plat.Window
		win.dpi = 96
		win.width, win.height = 1280, 800
		rc := Render_Ctx{window = &win, text = &t}
		metrics_recompute(&rc)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 60 {fmt.sbprintf(&sb, "%s row %d\n", strings.repeat("long text ", 20, context.temp_allocator), i)}
		d := fc_new_doc(&app, strings.to_string(sb), "press.txt")
		find_open(d, false, true)
		fc_type(d, "row")
		fd: Frame_Doc
		_, drawn, _, srows := frame_doc_resync(&fd, &app, &t, &win, d, rc.line_h, rc.px, rc.char_w)
		V := find_card(d, &t, f32(win.width), find_env(&app, d))
		c := V.card
		// A point on the card that is no control (its left padding), and its
		// neighbour one pixel outside; the same at the bottom edge.
		Probe :: struct {
			x, y: f32,
			in_:  bool,
			what: string,
		}
		probes := [?]Probe {
			{c.x, c.y + c.h * 0.5, true, "the card's left edge"},
			{c.x - 1, c.y + c.h * 0.5, false, "one pixel left of it"},
			{c.x + c.w * 0.5, c.y + c.h - 1, true, "the card's bottom edge"},
			{c.x + c.w * 0.5, c.y + c.h, false, "one pixel below it"},
		}
		for p in probes {
			d.cursor, d.anchor = 0, 0
			win.mouse_x, win.mouse_y = i32(p.x), i32(p.y)
			win.mouse_pressed, win.mouse_down = true, true
			doc := d
			frame_find_press(&app, &win, &t, &doc, srows)
			eaten := !win.mouse_pressed
			placed := false
			if !eaten {
				mp := doc_pos_at(d, &t, win.mouse_x, win.mouse_y, rc.px, rc.char_w, drawn)
				placed = mp > 0
			}
			fc_chk(&bad, eaten == p.in_ && (p.in_ || placed), fmt.tprintf("%s (%.0f, %.0f): %s", p.what, p.x, p.y, "eaten by the card" if eaten else (fmt.tprintf("reaches the text (caret would go to %d)", doc_pos_at(d, &t, win.mouse_x, win.mouse_y, rc.px, rc.char_w, drawn)) if placed else "reaches nothing")))
			win.mouse_pressed, win.mouse_down = false, false
		}
		// The pointer agrees: an arrow on the card, not the text's I-beam.
		k, over := find_pointer(&app, d, &t, f32(win.width), c.x + 1, c.y + c.h * 0.5)
		k2, over2 := find_pointer(&app, d, &t, f32(win.width), c.x - 1, c.y + c.h * 0.5)
		fc_chk(&bad, over && k == .Arrow && !over2, fmt.tprintf("the pointer is the card's inside (%v %v) and not outside (%v %v)", over, k, over2, k2))
		// A right press on the card opens no menu (it is the card's, like a left one).
		win.mouse_x, win.mouse_y = i32(c.x + 2), i32(c.y + c.h * 0.5)
		win.mouse_right_pressed = true
		frame_context_press(&app, nil, &t, &win, d, rc.px, rc.char_w, drawn, 0)
		fc_chk(&bad, !app.menu.ctx, "a right press on the card opens no context menu")
		win.mouse_x = i32(c.x - 2)
		win.mouse_right_pressed = true
		frame_context_press(&app, nil, &t, &win, d, rc.px, rc.char_w, drawn, 0)
		fc_chk(&bad, app.menu.ctx, "...and one beside it opens the editor's")
		menu_close(&app)
		return
	}

	// --- 4. chips and the Options menu ----------------------------------------------
	@(private = "file")
	fc_chips_part :: proc() -> (bad: int) {
		fmt.println("-- one chip per option that is on; the Options menu --")
		g_theme = theme_dark()
		t: plat.Text
		plat.text_load_faces(&t)
		UI_SCALE = 1
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fc_new_doc(&app, "alpha beta\n", "chips.txt")
		_ = fc_new_doc(&app, "alpha\n", "two.txt")
		app_activate(&app, 0)
		find_open(d, false, true)
		fc_type(d, "alpha")
		opts := FIND_OPTIONS
		for o, k in opts {
			d.find.case_sens, d.find.whole_word, d.find.regex, app.find_all = k == 0, k == 1, k == 2, k == 3
			V := find_card(d, &t, 1280, find_env(&app, d))
			ok := V.n_chips == 1 && V.chip_cmd[0] == o.cmd && V.chip_label[0] == o.chip && V.chips[0].x.w > 0
			x := V.chips[0].x
			ok = ok && find_control_at(d, &t, 1280, find_env(&app, d), x.x + x.w * 0.5, x.y + x.h * 0.5) == o.cmd
			fc_chk(&bad, ok, fmt.tprintf("%q on: one chip, %q, whose x runs %v (%d chips)", o.row, V.chip_label[0] if V.n_chips > 0 else "", o.cmd, V.n_chips))
		}
		d.find.case_sens, d.find.whole_word, d.find.regex, app.find_all = false, false, false, false
		V := find_card(d, &t, 1280, find_env(&app, d))
		fc_chk(&bad, V.n_chips == 0, fmt.tprintf("all off: no chips (%d)", V.n_chips))
		// The Options menu: four rows through the menu producer, checked from
		// the live state, each with the chord that works while the card has focus.
		find_options_open(&app, V)
		fc_chk(&bad, find_options_menu_open(&app) && len(app.menu.ctx_items) == 5, fmt.tprintf("Options opens the menu (open %v, %d rows)", find_options_menu_open(&app), len(app.menu.ctx_items)))
		chords := [4]string{"Alt+C", "Alt+W", "Alt+R", "Alt+A"}
		for o, k in opts {
			ch := command_chord(o.cmd)
			fc_chk(&bad, ch == chords[k], fmt.tprintf("the %q row shows %q (%q)", o.row, chords[k], ch))
		}
		d.find.regex = true
		rowi := find_option_items[2]
		fc_chk(&bad, rowi.checked(&app, rowi), "the regex row is checked while regex is on")
		d.find.regex = false
		menu_close(&app)
		return
	}

	// --- 5. the count's words ---------------------------------------------------------
	@(private = "file")
	fc_count_part :: proc() -> (bad: int) {
		fmt.println("-- the count: `3 of 26`, `No matches`, a pattern's reason --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		d := fc_new_doc(&app, "cat cat cat\nbird\n", "count.txt")
		find_open(d, false, true)
		Case :: struct {
			q:      string,
			regex:  bool,
			want:   string,
			danger: bool,
		}
		cases := [?]Case {
			{"cat", false, "1 of 3", false},
			{"zzz", false, "No matches", true},
			{"(ab", true, "Pattern: a ( or [ is not closed", true},
			{"*a", true, "Pattern: unexpected character at 1", true},
			{"c[a", true, "Pattern: ends too soon", true},
		}
		for c in cases {
			d.find.regex = c.regex
			fc_type(d, c.q)
			got, danger := find_bar_count(&app, d)
			fc_chk(&bad, got == c.want && danger == c.danger, fmt.tprintf("%q%s: %q, danger %v (want %q, %v)", c.q, " (regex)" if c.regex else "", got, danger, c.want, c.danger))
		}
		d.find.regex = false
		fc_type(d, "cat")
		d.find.truncated = true
		got, _ := find_bar_count(&app, d)
		fc_chk(&bad, got == "1 of 3+", fmt.tprintf("a capped list says its total is a floor (%q)", got))
		d.find.truncated = false
		return
	}

	// --- 6. Esc closes one level -----------------------------------------------------
	@(private = "file")
	fc_esc_part :: proc() -> (bad: int) {
		fmt.println("-- Esc closes one level: the Options menu, then the card --")
		t: plat.Text
		plat.text_load_faces(&t)
		UI_SCALE = 1
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		win: plat.Window
		win.dpi = 96
		win.width, win.height = 1280, 800
		d := fc_new_doc(&app, "alpha beta\n", "esc.txt")
		find_open(d, false, true)
		fc_type(d, "alpha")
		V := find_card(d, &t, 1280, find_env(&app, d))
		find_options_open(&app, V)
		esc := plat.Key_Event{key = .Escape}
		r := key_route(&app, d, esc, 20)
		if !r.consumed {command_dispatch(r.cmd, esc, &app, &win, &t, 20)}
		fc_chk(&bad, !menu_is_active(&app) && d.find.active, fmt.tprintf("the first Esc closes the menu and keeps the card (%v; menu %v, card %v)", r.cmd, menu_is_active(&app), d.find.active))
		r = key_route(&app, d, esc, 20)
		if !r.consumed {command_dispatch(r.cmd, esc, &app, &win, &t, 20)}
		fc_chk(&bad, !d.find.active, fmt.tprintf("the second closes the card (%v; card %v)", r.cmd, d.find.active))
		fc_chk(&bad, string(d.find.query[:]) == "alpha", fmt.tprintf("...and the query persists for the next Ctrl+F (%q)", string(d.find.query[:])))
		// Alt+R from the card toggles the pattern option (and so its chip).
		find_open(d, false, true)
		r = key_route(&app, d, plat.Key_Event{key = .R, alt = true}, 20)
		fc_chk(&bad, r.cmd == .Find_Toggle_Regex, fmt.tprintf("Alt+R with the card focused is the pattern option (%v)", r.cmd))
		return
	}

	// --- 7. the band's gap rows, in a real frame; the footer's position text ---------
	@(private = "file")
	fc_band_part :: proc() -> (bad: int) {
		fmt.println("-- the band and its gap rows, in a real frame; the footer's position --")
		g_theme = theme_dark()
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 720, "findcardtest") {return 1}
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
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 300 {fmt.sbprintf(&sb, "%s line %d\n", "ERROR" if i % 40 == 5 else "info", i)}
		d := fc_new_doc(&app, strings.to_string(sb), "server.log")
		// The footer's position: no figure-space gaps, and a fixed width.
		{
			s := footer_position_text(d, &h.text)
			fc_chk(&bad, s == "Ln 1, Col 1", fmt.tprintf("the position reads %q with no gaps where no digit is", s))
			F := doc_footer_layout(&app, d, &h.text, 1280, 720)
			w1 := f32(-1)
			for c in F.cells {if c.kind == .Position {w1 = c.o.box.w}}
			d.cursor = base.pt_line_start(&d.pt, 250 * 11)
			F = doc_footer_layout(&app, d, &h.text, 1280, 720)
			w2 := f32(-2)
			for c in F.cells {if c.kind == .Position {w2 = c.o.box.w}}
			fc_chk(&bad, w1 == w2 && w1 > 0, fmt.tprintf("...and its cell keeps its width as the caret moves (%.0f, %.0f)", w1, w2))
			d.cursor, d.anchor = 0, 0
		}
		find_open(d, false, true)
		fc_type(d, "ERROR")
		find_set_filter(d, true)
		d.find.show_context = true
		find_recompute(d)
		find_wait(d)
		buf := gd_frame_fc(&rc, &h)
		// The hits are FILLED in the filter view (Hearth batch 9c): one rect per
		// listed ERROR row, over the five letters of the word, and the frame paints
		// it. Until 9c the filter view drew no fill at all.
		{
			fq: [80]plat.Quad
			nf := find_match_rects(d, &h.text, rc.px, rc.char_w, 40, fq[:])
			match_rows := 0
			it := visible_begin(d, &h.text, 40)
			for {
				_, _, _, _, _, _, ok := visible_next(&it)
				if !ok {break}
				if it.kind == .Match {match_rows += 1}
			}
			x0 := col_x(rc.char_w, 0, 0)
			geo := nf > 0
			for q in fq[:nf] {
				if q.pos.x != x0 || abs(q.size.x - 5 * rc.char_w) > 0.5 || q.size.y != line_height(rc.px) {geo = false}
			}
			fc_chk(&bad, doc_filtering(d) && nf == match_rows && match_rows >= 3 && geo, fmt.tprintf("the filter view fills its hits: %d rects for %d listed ERROR rows, each over the word", nf, match_rows))
			if nf > 0 {
				q := fq[0]
				// Between two letters' ink is still the fill: the top-left pixel of the rect.
				i := (int(q.pos.y + 1) * int(h.gfx.width) + int(q.pos.x + 1)) * 4
				want := g_theme[.Find_Match_Bg]
				near :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 3}
				fc_chk(&bad, near(buf[i + 2], want.r) && near(buf[i + 1], want.g) && near(buf[i], want.b), fmt.tprintf("...and the frame paints the fill there (%d,%d,%d)", buf[i + 2], buf[i + 1], buf[i]))
			}
			// The first range is found from the first ROW, not from the hidden
			// document's top: scrolled to the end of the list, the rects are still the
			// rows on screen.
			saved_top := d.filter_top
			d.filter_top = filter_row_count(d) / 2
			nl := find_match_rects(d, &h.text, rc.px, rc.char_w, 40, fq[:])
			rows2, first_row := 0, -1
			it = visible_begin(d, &h.text, 40)
			for {
				row, _, _, _, _, _, ok := visible_next(&it)
				if !ok {break}
				if it.kind != .Match {continue}
				rows2 += 1
				if first_row < 0 {first_row = row}
			}
			fc_chk(&bad, d.filter_top > 0 && rows2 >= 1 && nl == rows2 && fq[0].pos.y == row_rect_y(rc.px, first_row), fmt.tprintf("...scrolled half way down the list, the fills are on the rows shown (%d rects, %d rows, first on row %d)", nl, rows2, first_row))
			d.filter_top = saved_top
		}
		by, bh := filter_banner_band(d)
		B := filter_band(d, &h.text, 1280)
		fc_chk(&bad, by == CHROME_TOP && bh == sx(40) && B.shown, fmt.tprintf("the band is the first row under the chrome, 40 tall (y %.0f, h %.0f)", by, bh))
		txt := filter_banner_text(d)
		fc_chk(&bad, strings.has_prefix(txt, "Showing 8 of 301 lines with \"ERROR\"") && strings.contains(txt, "context ±"), fmt.tprintf("its sentence: %q", txt))
		// The first Gap row on screen, and its pixels: Bg_Sunk, not the canvas.
		W := int(h.gfx.width)
		gap_row := -1
		{
			it := visible_begin(d, &h.text, 40)
			for {
				row, _, _, _, _, _, ok := visible_next(&it)
				if !ok {break}
				if it.kind == .Gap {gap_row = row;break}
			}
		}
		fc_chk(&bad, gap_row >= 0, fmt.tprintf("precondition: a gap row is on screen (row %d)", gap_row))
		if gap_row >= 0 {
			y := int(row_rect_y(rc.px, gap_row) + line_height(rc.px) * 0.5)
			x := int(doc_editor_right(d, 1280, 0.5)) - 40
			i := (y * W + x) * 4
			want := g_theme[.Bg_Sunk]
			got := [3]u8{buf[i + 2], buf[i + 1], buf[i]}
			close :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 3}
			fc_chk(&bad, close(got[0], want.r) && close(got[1], want.g) && close(got[2], want.b), fmt.tprintf("the gap row is the quiet Bg_Sunk band at (%d, %d): %v", x, y, got))
		}
		return
	}

	@(private = "file")
	gd_frame_fc :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> []u8 {
		render_frame(rc, false)
		render_frame(rc, false)
		buf, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
		return buf
	}
}
