#+build-project-name !product
// Layer: program -- small faults that a person sees, one mode each.
//
//   seenmarkstest  every find match, highlighted word, selected row, bookmark and log
//                  row in the window has its mark, however tall the window is and however
//                  many there are on a line; and what a frame full of them costs.
//
//   seeneoltest    a file with both kinds of line ending says so, wherever the second kind
//                  begins; a save writes every one as it is; what the count costs.
//   seentabstest   the tab in front shows its name whole where its neighbors do, and tabs
//                  that are closed one after another keep the close button in its place.
//   seenlooktest   the look that lets an idle window draw nothing: every change of the
//                  picture changes its number, and nothing else does. (The loop itself:
//                  tools/drive/idledrawtest.py.)
//   seenfoldertest the folder that Newtpad was started in is free, and the dialogs still
//                  begin in it. (The start itself: tools/drive/idledrawtest.py.)
//   seencallouttest the title of a callout can be read in every built-in theme.
//   seentexttest   so can the texts of the window: footer, placeholders, hints.
//   seenseamtest   a callout, a code block and a table row of the Read view are one even
//                  surface at every scale and scroll position.
//
// The dispatch arms are in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	sn_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	sn_doc :: proc(app: ^App, src, name: string, wrap := false) -> ^Document {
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
	sn_find :: proc(d: ^Document, what: string) {
		find_open(d, false)
		clear(&d.find.query)
		for r in what {find_input_rune(d, r)}
		find_wait(d)
	}

	// The picture's marks: does the pixel in the middle of a mark's left edge, one in
	// from its corner, have the color?
	@(private = "file")
	sn_px :: proc(px: []u8, w, h: int, x, y: f32, c: [4]f32) -> bool {
		xi, yi := int(x), int(y)
		if xi < 0 || yi < 0 || xi >= w || yi >= h {return false}
		i := (yi * w + xi) * 4
		near :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 3}
		return near(px[i + 2], c.r) && near(px[i + 1], c.g) && near(px[i], c.b)
	}

	seen_marks_test :: proc() -> (bad: int) {
		fmt.println("seenmarkstest:")
		g_theme = theme_dark()
		h: Headless_Gpu
		W, H :: 3840, 2160
		if !headless_gpu_init(&h, W, H, "seenmarkstest") {return 1}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = 11
		metrics_recompute(&rc)
		frame :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> []u8 {
			render_frame(rc, false)
			px, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
			return px
		}
		// Every row of the window is lit in column 0: the rows that are not.
		unlit :: proc(rc: ^Render_Ctx, buf: []u8, d: ^Document, x: f32, want: [4]f32) -> (rows, dark: int) {
			it := visible_begin(d, rc.text, doc_visible_rows(d, H, rc.line_h))
			for {
				row, start, end, _, _, _, ok := visible_next(&it)
				if !ok {break}
				if end <= start {continue}
				rows += 1
				if !sn_px(buf, W, H, x, row_rect_y(rc.px, row) + 4, want) {dark += 1}
			}
			return
		}

		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 400 {
			for _ in 0 ..< 200 {strings.write_string(&sb, "ab ")}
			strings.write_byte(&sb, '\n')
		}
		dense := strings.to_string(sb)
		for wrap in ([]bool{false, true}) {
			lab := "word wrap" if wrap else "no wrap"
			d := sn_doc(&app, dense, "dense.txt", wrap)
			// Find: the last row's marks, and one in each of its first cells.
			sn_find(d, "ab")
			d.anchor, d.cursor = 0, 0 // no current match, which has a color of its own
			buf := frame(&rc, &h)
			rows, dark := unlit(&rc, buf, d, col_x(rc.char_w, 0, 0) + 2, g_theme[.Find_Match_Bg])
			q := find_match_quads(d, rc.text, rc.px, rc.char_w, doc_drawn_rows(d, H, rc.line_h))
			sn_chk(&bad, rows > 117 && dark == 0, fmt.tprintf("%s: every one of %d rows is marked by Find (%d not, %d marks)", lab, rows, dark, len(q)))
			// Each match in its own place: what the row's own cells say.
			wrong := 0
			for i := 0; i < len(q); i += 97 {
				x := q[i]
				at := doc_pos_at(d, rc.text, i32(x.pos.x + 1), i32(x.pos.y + 2), rc.px, rc.char_w, 400)
				if abs(x.size.x - 2 * rc.char_w) > 0.5 && x.pos.x + x.size.x < W - 60 || doc_byte(d, at) != 'a' {wrong += 1}
			}
			sn_chk(&bad, wrong == 0, fmt.tprintf("%s: each mark covers its own `ab` (%d do not)", lab, wrong))
			// The cost, as render_frame pays it.
			ms := f64(1e9)
			for _ in 0 ..< 10 {
				t0 := time.tick_now()
				find_match_draw(rc.gfx, &h.quads, find_match_quads(d, rc.text, rc.px, rc.char_w, doc_drawn_rows(d, H, rc.line_h)))
				ms = min(ms, time.duration_milliseconds(time.tick_since(t0)))
			}
			sn_find(d, "a")
			one := f64(1e9)
			whole := f64(1e9)
			for _ in 0 ..< 10 {
				t0 := time.tick_now()
				find_match_draw(rc.gfx, &h.quads, find_match_quads(d, rc.text, rc.px, rc.char_w, doc_drawn_rows(d, H, rc.line_h)))
				one = min(one, time.duration_milliseconds(time.tick_since(t0)))
				t0 = time.tick_now()
				render_frame(&rc, false)
				whole = min(whole, time.duration_milliseconds(time.tick_since(t0)))
			}
			find_close(d)
			plain := f64(1e9)
			for _ in 0 ..< 10 {
				t0 := time.tick_now()
				render_frame(&rc, false)
				plain = min(plain, time.duration_milliseconds(time.tick_since(t0)))
			}
			fmt.printfln("       %s, %d rows of 3840 x 2160: the marks cost %.2f ms and %.2f ms; a frame %.2f ms, without marks %.2f ms", lab, rows, ms, one, whole, plain)
			// The other uses of a selected word.
			d.anchor, d.cursor = 0, 2
			buf = frame(&rc, &h)
			_, dark = unlit(&rc, buf, d, col_x(rc.char_w, 0, 0) + 2, g_theme[.Bg_Hover])
			sn_chk(&bad, dark <= 1, fmt.tprintf("%s: the selected word is shown on every row (%d not; its own row is the selection)", lab, dark))
			// Select All.
			d.anchor, d.cursor = 0, d.pt.length
			buf = frame(&rc, &h)
			_, dark = unlit(&rc, buf, d, col_x(rc.char_w, 0, 0) + 1, g_theme[.Selection_Doc])
			sn_chk(&bad, dark == 0, fmt.tprintf("%s: Select All fills every row (%d not)", lab, dark))
			d.anchor, d.cursor = 0, 0
		}

		// Bookmarks and log rows: one for each line.
		{
			d := sn_doc(&app, strings.repeat("2026-01-01 10:00:01 ERROR disk full\n", 400, context.temp_allocator), "server.log")
			for i in 0 ..< 300 {doc_bookmark_toggle_at(d, i * 36)}
			buf := frame(&rc, &h)
			rows, dark := unlit(&rc, buf, d, sx(BOOKMARK_MARK_X_96) + 1, g_theme[.Bookmark])
			sn_chk(&bad, rows > 117 && dark == 0, fmt.tprintf("each of %d lines has its bookmark (%d have none)", rows, dark))
			n := log_error_rects(d, rc.text, rc.px, W, 400, row_quads(400))
			sn_chk(&bad, n >= rows, fmt.tprintf("each of %d ERROR lines has its tint (%d)", rows, n))
		}
		return
	}

	seen_eol_test :: proc() -> (bad: int) {
		fmt.println("seeneoltest:")
		dir := fmt.aprintf("%s\\newtpad-seeneol-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(dir)
		defer os.remove_all(dir)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		g_save_wait_ms = 0
		open :: proc(app: ^App, dir, name, text: string) -> (d: ^Document, path: string) {
			path = fmt.tprintf("%s\\%s", dir, name)
			_ = os.write_entire_file(path, transmute([]u8)text)
			if !app_open_path(app, path) {return nil, path}
			d = app_active(app)
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			reports: [dynamic]Watch_Entry
			beside_frame(app, &reports)
			return
		}
		text_of :: proc(d: ^Document) -> string {
			b := make([]u8, d.pt.length, context.temp_allocator)
			base.pt_read(&d.pt, 0, b)
			return string(b)
		}
		rep :: proc(s: string, n: int) -> string {return strings.repeat(s, n, context.temp_allocator)}
		cat :: proc(a: ..string) -> string {return strings.concatenate(a, context.temp_allocator)}

		cases := []struct {
			name, text: string,
			shown, enter: base.Line_Ending,
		} {
			{"lf-then-crlf.txt", cat(rep("a line\n", 2000), rep("a line\r\n", 5)), .Mixed, .LF},
			{"crlf-then-lf.txt", cat(rep("a line\r\n", 2000), "one\n", rep("a line\r\n", 5)), .Mixed, .CRLF},
			{"head.txt", cat("one\r\n", rep("a line\n", 2000)), .Mixed, .Mixed},
			{"lf.txt", cat(rep("a line\n", 30000), "a lone \r is no line end\n"), .LF, .LF},
			{"crlf.txt", rep("a line\r\n", 30000), .CRLF, .CRLF},
			{"late.txt", cat(rep("x", 9000), "\r\ntwo\r\n"), .CRLF, .CRLF}, // nothing in the first 4 KB
			{"none.txt", rep("x", 9000), .LF, .LF},
			// The \r is the last byte of one stride of the worker, the \n the first of the next.
			{"seam.txt", cat(rep("x", LINE_CKPT_STRIDE - 1), "\r\nend\r\n"), .CRLF, .CRLF},
			{"seam-lf.txt", cat("x\n", rep("x", LINE_CKPT_STRIDE - 3), "\r\n"), .Mixed, .LF},
			{"utf16.txt", cat("\xff\xfe", rep("a\x00\n\x00", 4000), "\r\x00\n\x00"), .Mixed, .LF},
		}
		for c in cases {
			d, path := open(&app, dir, c.name, c.text)
			if d == nil {sn_chk(&bad, false, c.name);continue}
			sn_chk(&bad, doc_eol_shown(d) == c.shown && d.eol == c.enter, fmt.tprintf("%s says %v, and Enter writes %v (want %v, %v)", c.name, doc_eol_shown(d), d.eol, c.shown, c.enter))
			F := footer_cell_unusual(d, .Eol)
			sn_chk(&bad, F == (c.shown == .Mixed), fmt.tprintf("...the footer warns: %v", F))
			// A save writes every line end as it was.
			d.cursor, d.anchor = 0, 0
			doc_insert_rune(d, 'Z')
			doc_backspace(d)
			ok := doc_save(d, path)
			back, _ := os.read_entire_file(path, context.temp_allocator)
			sn_chk(&bad, ok && string(back) == c.text, "...and a save writes every line end as it was")
		}

		// The command, and its undo.
		{
			mixed := cases[0].text
			d, _ := open(&app, dir, "command.txt", mixed)
			line_ending_dispatch(&app, d, .LF)
			all, _ := strings.replace_all(mixed, "\r\n", "\n", context.temp_allocator)
			sn_chk(&bad, text_of(d) == all && doc_eol_shown(d) == .LF && len(d.undo) == 1, fmt.tprintf("LF chosen: every line end is one, and the footer says %v", doc_eol_shown(d)))
			doc_undo(d)
			sn_chk(&bad, text_of(d) == mixed && doc_eol_shown(d) == .Mixed, fmt.tprintf("undone: both kinds are back, and the footer says %v", doc_eol_shown(d)))
			doc_redo(d)
			sn_chk(&bad, doc_eol_shown(d) == .LF, "redone: LF")
		}
		// A log whose writer changed its mind.
		{
			d, path := open(&app, dir, "grows.log", rep("a line\n", 1000))
			before := doc_eol_shown(d)
			_ = os.write_entire_file(path, transmute([]u8)cat(rep("a line\n", 1000), "more\r\n"))
			took := doc_absorb_append(d, plat.file_stamp_id(path))
			sn_chk(&bad, took && before == .LF && doc_eol_shown(d) == .Mixed, fmt.tprintf("a CRLF line arrives in an LF log: %v, then %v", before, doc_eol_shown(d)))
		}
		// What it costs: the worker's count of the lines, alone and with the kinds.
		for eol in ([]string{"\n", "\r\n"}) {
			N :: 128 * 1024 * 1024
			unit := cat("2026-01-01 10:00:01 INFO request 1234 took 17 ms, user 42, region east", eol)
			buf := make([]u8, N)
			defer delete(buf)
			for i := 0; i < N; i += len(unit) {copy(buf[i:], unit)}
			alone, both := f64(1e9), f64(1e9)
			lines, kinds := 0, base.Eol_Kinds{}
			for _ in 0 ..< 5 {
				t0 := time.tick_now()
				for i := 0; i < N; i += LINE_CKPT_STRIDE {
					for b in buf[i:i + LINE_CKPT_STRIDE] {if b == '\n' {lines += 1}}
				}
				alone = min(alone, time.duration_milliseconds(time.tick_since(t0)))
				t0 = time.tick_now()
				prev: u8
				for i := 0; i < N; i += LINE_CKPT_STRIDE {
					scan := buf[i:i + LINE_CKPT_STRIDE]
					k, breaks := base.eol_kinds(prev, scan)
					kinds += k
					lines += breaks
					prev = scan[len(scan) - 1]
				}
				both = min(both, time.duration_milliseconds(time.tick_since(t0)))
			}
			fmt.printfln("       128 MB of %s in memory: the count %.1f ms, with the kinds %.1f ms (%v)", "CRLF" if len(eol) == 2 else "LF", alone, both, kinds)
		}
		return
	}

	seen_tabs_test :: proc() -> (bad: int) {
		fmt.println("seentabstest:")
		g_theme = theme_dark()
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 720, "seentabstest") {return 1}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = 16
		metrics_recompute(&rc)
		defer g_title_pointer_test = nil
		away := [2]i32{-1, -1}
		NAMES := []string{"sample.md", "people.csv", "a.py", "server.log", "release-notes.md", "todo.txt", "config.json", "readme.md", "values.yaml", "x.c", "invoice-2026.csv", "notes.txt", "main.odin", "query.sql"}
		fill :: proc(app: ^App, names: []string) {
			for i := len(app.docs) - 1; i >= 0; i -= 1 {if i < len(app.docs) && app.docs[i] != nil {app_close(app, i)}}
			for n in names {
				buf := make([]u8, 1)
				buf[0] = 'x'
				d := new(Document)
				d^ = doc_from_content(buf, fmt.tprintf("C:\\x\\%s", n), .UTF8)
				d.modified = false
				doc_saved_mark(d)
				app_add(app, d)
			}
		}
		win := &h.window
		H :: 720

		// 1. The name of the tab in front, as drawn.
		for w in ([]i32{1000, 1280}) { // too narrow for all, and the nine tabs side by side
			fill(&app, NAMES[:9])
			h.gfx.width, win.width = w, w
			short, all := 0, 0
			for d, slot in app.docs {
				if d == nil {continue}
				app_activate(&app, slot)
				g_title_pointer_test = away
				glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
				render_frame(&rc, false)
				plat.draw_capture(&glyphs)
				render_frame(&rc, false)
				plat.draw_capture(nil)
				for v in title_bar(&app, win, &h.text, f32(w)).views {
					if v.slot != slot {continue}
					n := 0
					for g in glyphs {
						if g.size.x > 0 && g.pos.x >= v.card.x && g.pos.x + g.size.x <= v.card.x + v.card.w && g.pos.y >= v.card.y && g.pos.y < v.card.y + v.card.h {n += 1}
					}
					all += 1
					if v.rest == tab_label(&app, d) && n < len(v.rest) {short += 1}
				}
			}
			sn_chk(&bad, all >= 7 && short == 0, fmt.tprintf("%d wide: %d of %d names are cut in front and whole behind", w, short, all))
		}

		// 2. Closing one after another: the x of the tab that comes lies where the last one lay.
		for scale in ([]f32{1, 1.5}) {
			UI_SCALE = scale
			metrics_recompute(&rc)
			for w in ([]i32{420, 700, 1000, 1280, 1900}) {
				for at in ([]int{0, 1, 3}) {
					fill(&app, NAMES)
					win.width = w
					for _, slot in app.docs {if app.docs[slot] != nil {app_activate(&app, slot);break}}
					app.tab_hold.n = 0
					B := title_bar(&app, win, &h.text, f32(w))
					if at >= len(B.views) - 1 {continue}
					box := B.views[at].parts.close_hit
					mx, my := i32(box.x + box.w * 0.5), i32(box.y + box.h * 0.5)
					g_title_pointer_test = [2]i32{mx, my}
					closed, missed, have := 0, 0, app_live_count(&app)
					for {
						tab_hold_settle(&app, win)
						B = title_bar(&app, win, &h.text, f32(w))
						if at >= len(B.views) {break}
						now := B.views[at].parts.close_hit
						if ui.title_hit(B.lay, f32(mx), f32(my)) != {.Tab_Close, at} || now != box {missed += 1}
						last := B.hidden == 0 && at == len(B.views) - 1
						before := app_live_count(&app)
						win.mouse_x, win.mouse_y, win.mouse_pressed = mx, my, true
						tabs_hit_test(&app, win, &h.text)
						if app_live_count(&app) != before - 1 {break}
						closed += 1
						if last || app_live_count(&app) == 1 {break}
					}
					sn_chk(&bad, closed == have - max(at, 1) && missed == 0, fmt.tprintf("%.0f %%, %d wide: %d tabs closed at place %d with the pointer still (%d times it missed)", scale * 100, w, closed, at + 1, missed))
				}
			}
			// The pointer leaves: the names take their room again.
			fill(&app, NAMES)
			win.width = 1000
			B := title_bar(&app, win, &h.text, 1000)
			box := B.views[1].parts.close_hit
			win.mouse_x, win.mouse_y, win.mouse_pressed = i32(box.x + 5), i32(box.y + 5), true
			g_title_pointer_test = [2]i32{win.mouse_x, win.mouse_y}
			tabs_hit_test(&app, win, &h.text)
			held := app.tab_hold.n > 0
			g_title_pointer_test = [2]i32{win.mouse_x, H / 2}
			tab_hold_settle(&app, win)
			sn_chk(&bad, held && app.tab_hold.n == 0, fmt.tprintf("%.0f %%: the widths are held after a click (%v), and not when the pointer has left the row", scale * 100, held))
		}
		return
	}

	seen_look_test :: proc() -> (bad: int) {
		fmt.println("seenlooktest:")
		g_theme = theme_dark()
		h: Headless_Gpu
		W, H :: 1000, 600
		if !headless_gpu_init(&h, W, H, "seenlooktest") {return 1}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = 16
		metrics_recompute(&rc)
		pixels :: proc(rc: ^Render_Ctx, h: ^Headless_Gpu) -> []u8 {
			render_frame(rc, false)
			px, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
			return px
		}
		log := sn_doc(&app, strings.repeat("2026-01-01 10:00:01 INFO request took 17 ms\n", 200, context.temp_allocator), "server.log")
		csv := sn_doc(&app, strings.repeat("name,town,amount\nYoung,Paris,17\n", 50, context.temp_allocator), "people.csv")
		md := sn_doc(&app, "# Title\n\nSome *text*.\n\n> [!note]\n> A note.\n\n- [ ] one\n", "read.md")
		csv.table, md.md_mode = true, .Preview

		Step :: struct {
			name: string,
			run:  proc(rc: ^Render_Ctx, log, csv, md: ^Document),
		}
		steps := []Step {
			{"the caret goes out", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {rc.caret_on = false}},
			{"a line arrives at the end of the log", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {
				doc_replace_range(log, log.pt.length, 0, transmute([]u8)string("one more\n"))
				log.top = 0
			}},
			{"a selection", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {log.anchor, log.cursor = 0, 10}},
			{"a notice shows", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {app_note(rc.app, "Something ended.")}},
			{"...and is gone", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {
				rc.app.notice_started = time.tick_add(rc.app.notice_started, -time.Hour)
			}},
			{"the text turns red (Danger)", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {g_theme[.Text_Primary] = g_theme[.Danger]}},
			{"the table", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {for d, i in rc.app.docs {if d == csv {app_activate(rc.app, i)}}}},
			{"...sorted", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {table_sort_cycle(csv, 0)}},
			{"the Read view", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {for d, i in rc.app.docs {if d == md {app_activate(rc.app, i)}}}},
			{"the background color", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {g_theme[.Bg_Base] = {0.2, 0.2, 0.2, 1}}},
			{"the window is smaller", proc(rc: ^Render_Ctx, log, csv, md: ^Document) {rc.window.width -= 40;rc.gfx.width -= 40}},
		}
		for d, i in app.docs {if d == log {app_activate(&app, i)}}
		_ = pixels(&rc, &h)
		was, _ := frame_look(&rc)
		before := pixels(&rc, &h)
		for s in steps {
			// Nothing happened: the same number, and a look leaves the picture alone.
			same, ok := frame_look(&rc)
			after_look, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
			quiet := same == was && ok && string(after_look) == string(before)
			s.run(&rc, log, csv, md)
			now, _ := frame_look(&rc)
			after := pixels(&rc, &h)
			sn_chk(&bad, quiet && string(after) != string(before) && now != was, fmt.tprintf("%s: the picture changes, and the number (%v); before it, nothing does (%v)", s.name, now != was, quiet))
			_ = pixels(&rc, &h)
			was, _ = frame_look(&rc)
			before = pixels(&rc, &h)
		}
		// The loop's rule.
		last: u64
		first := frame_shows_something_new(&rc, &last, true, false)
		second := frame_shows_something_new(&rc, &last, true, false)
		third := frame_shows_something_new(&rc, &last, false, false)
		fourth := frame_shows_something_new(&rc, &last, true, false)
		sn_chk(&bad, first && !second && third && fourth, fmt.tprintf("an idle frame is drawn once (%v, %v), and after a message always (%v, then %v)", first, second, third, fourth))
		none := !frame_shows_something_new(&rc, &last, true, true) && !frame_shows_something_new(&rc, &last, false, true)
		sn_chk(&bad, none && frame_shows_something_new(&rc, &last, true, false), "a minimized window draws nothing, and the first frame after it is drawn")
		t0 := time.tick_now()
		for _ in 0 ..< 50 {_, _ = frame_look(&rc)}
		fmt.printfln("       one look: %.2f ms", time.duration_milliseconds(time.tick_since(t0)) / 50)
		return
	}

	seen_folder_test :: proc() -> (bad: int) {
		fmt.println("seenfoldertest:")
		dir := fmt.aprintf("%s\\newtpad-seenfolder-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		a, b := strings.concatenate({dir, "\\started here"}), strings.concatenate({dir, "\\renamed"})
		plat.dir_create(dir)
		plat.dir_create(a)
		defer os.remove_all(dir)
		here :: proc() -> string {return plat.path_absolute(".")}
		_ = os.set_working_directory(a)
		sn_chk(&bad, strings.equal_fold(here(), a) && os.rename(a, b) != nil, "before: the folder is in use, and cannot be renamed")
		whole := plat.path_absolute("notes.txt")
		plat.start_folder_leave()
		sn_chk(&bad, strings.contains(whole, "started here\\notes.txt"), "a relative path was made whole there")
		sn_chk(&bad, !strings.equal_fold(here(), a) && here() != "", fmt.tprintf("after: the current folder is %q", here()))
		plat.start_folder_enter()
		sn_chk(&bad, strings.equal_fold(here(), a), "a dialog has the old one while it is open")
		plat.start_folder_leave()
		out := here()
		sn_chk(&bad, os.rename(a, b) == nil, "the folder can be renamed")
		plat.start_folder_enter()
		sn_chk(&bad, here() == out, "one that is gone is not entered")
		return
	}

	seen_callout_test :: proc() -> (bad: int) {
		fmt.println("seencallouttest:")
		for b in THEME_BUILTINS {
			g_theme = b.make()
			name := b.name
			for k in Md_Callout {
				text := md_callout_color(k)
				fill := md_over(md_callout_color(k, 0.1), g_theme[.Bg_Base])
				c := theme_contrast(text, fill)
				if c < 4.5 {sn_chk(&bad, false, fmt.tprintf("%s, %v: %.2f to 1", name, k, c))}
			}
			least := f32(99)
			for k in Md_Callout {least = min(least, theme_contrast(md_callout_color(k), md_over(md_callout_color(k, 0.1), g_theme[.Bg_Base])))}
			sn_chk(&bad, least >= 4.5, fmt.tprintf("%s: the title of every callout has at least %.2f to 1 on its own fill", name, least))
		}
		return
	}

	seen_text_test :: proc() -> (bad: int) {
		fmt.println("seentexttest:")
		Pair :: struct {
			fg:   Color_Role,
			on:   []Color_Role,
			min:  f32,
			what: string,
		}
		pairs := []Pair {
			{.Text_Muted, {.Bg_Base, .Bg_Panel, .Bg_Raised, .Bg_Sunk, .Bg_Hover}, 4.5, "footer, placeholders, hints, shortcuts"},
			{.Text_Secondary, {.Bg_Base, .Bg_Panel, .Bg_Raised, .Bg_Hover}, 4.5, "tab names, menu titles"},
			{.Accent_Text, {.Bg_Base, .Bg_Panel, .Bg_Raised, .Bg_Sunk, .Bg_Hover, .Accent_Wash}, 4.5, "the selection's size in the footer, links, found letters"},
			{.Warning, {.Bg_Base, .Bg_Panel}, 4.5, "Mixed, and the footer's messages"},
			{.Success, {.Bg_Base}, 4.5, "Saved"},
			{.Danger, {.Bg_Base, .Bg_Panel, .Bg_Raised}, 4.5, "No matches"},
			{.Text_Dim, {.Bg_Base, .Bg_Panel, .Bg_Raised}, 3, "what is switched off"},
		}
		for b in THEME_BUILTINS {
			t := b.make()
			for p in pairs {
				least, where_ := f32(99), Color_Role{}
				for on in p.on {if c := theme_contrast(t[p.fg], t[on]); c < least {least, where_ = c, on}}
				sn_chk(&bad, least >= p.min, fmt.tprintf("%-14s %v: %.2f to 1 at least, on %v (%s)", b.name, p.fg, least, where_, p.what))
			}
		}
		return
	}

	seen_seam_test :: proc() -> (bad: int) {
		fmt.println("seenseamtest:")
		h: Headless_Gpu
		W, H :: 900, 2100
		if !headless_gpu_init(&h, W, H, "seenseamtest") {return 1}
		defer headless_gpu_destroy(&h)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = 16
		saved := UI_SCALE
		defer UI_SCALE = saved
		// One color for each surface that is looked for.
		TEXT :: "> [!note] A note\n> Its text.\n>\n> - in a list\n> - and one more\n>\n> The end.\n\n- a list\n  > [!tip] In a list\n  > Its text.\n  >\n  > More.\n\n> quote\n>\n> > [!bug] In a quote\n> > Its text.\n> >\n> > > [!example] In that\n> > > Its text.\n> >\n> > After.\n\n```python\na = 1\n\nb = 2\nc = 3\n```\n\n| a | b |\n|---|---|\n| 1 | 2 |\n| 3 | 4 |\n| 5 | 6 |\n"
		d := sn_doc(&app, TEXT, "read.md")
		d.md_mode = .Preview
		for b in THEME_BUILTINS {
			for scale in ([]f32{1, 1.25, 1.5, 1.75}) {
				h.window.dpi = u32(96 * scale)
				g_theme = b.make()
				g_theme[.Md_Code_Bg] = {0.30, 0.10, 0.50, 1}
				g_theme[.Md_Table_Head] = {0.10, 0.45, 0.30, 1}
				metrics_recompute(&rc)
				page := g_theme[.Bg_Base]
				note := md_over(md_callout_color(.Note, 0.1), page)
				tip := md_over(md_callout_color(.Tip, 0.1), page)
				bug := md_over(md_callout_color(.Bug, 0.1), page)
				inner := md_over(md_callout_color(.Example, 0.1), bug)
				surfaces := []([4]f32){note, tip, bug, inner, g_theme[.Md_Code_Bg], g_theme[.Md_Table_Head]}
				seams, seen := 0, 0
				first := ""
				for step in 0 ..< 16 {
					d.md_top = {}
					d.md_top.px = f32(step) * 0.4375
					d.md_sync_top = d.top
					render_frame(&rc, false)
					px, _ := plat.gfx_readback_bgra(&h.gfx, context.temp_allocator)
					for c, k in surfaces {
						is :: proc(px: []u8, x, y: int, c: [4]f32) -> bool {
							i := (y * W + x) * 4
							near :: proc(a: u8, b: f32) -> bool {return abs(int(a) - int(b * 255 + 0.5)) <= 1}
							return near(px[i + 2], c.r) && near(px[i + 1], c.g) && near(px[i], c.b)
						}
						// The surface's own left strip, where nothing else is drawn.
						left := -1
						col: for x in 0 ..< W {
							n := 0
							for y in 0 ..< H {if is(px, x, y, c) {n += 1;if n >= 12 {left = x;break col}}}
						}
						if left < 0 {continue}
						x := left + int(5 * scale)
						y0, y1 := -1, -1
						for y in 0 ..< H {if is(px, x, y, c) {if y0 < 0 {y0 = y};y1 = y}}
						if y0 < 0 {continue}
						seen += 1
						for y in y0 ..= y1 {
							if !is(px, x, y, c) {
								seams += 1
								if first == "" {
									i := (y * W + x) * 4
									first = fmt.tprintf("surface %d, x %d, row %d of %d..%d is (%d, %d, %d)", k, x, y, y0, y1, px[i + 2], px[i + 1], px[i])
								}
								break
							}
						}
					}
				}
				sn_chk(&bad, seams == 0 && seen >= 90, fmt.tprintf("%-14s %.0f %%: %d of %d surfaces have a line across them %s", b.name, scale * 100, seams, seen, first))
				free_all(context.temp_allocator)
			}
		}
		return
	}
}
