#+build-project-name !product
// Layer: program -- `logfieldstest` (plan row 6): log lines under field wrap, and the hint.
//
//   1. THE SEAM. In every shape, at every width, the long last part goes on under its own
//      start (or, in a narrow window, each part has a row): what is drawn is what a click,
//      Down and Up find. The wanted column comes from the fixture's text, not from the code.
//   2. The level is colored and its line tinted in every shape, in any letter case.
//   3. The cost: one reading of a line for each line on the screen, next to none in a second frame.
//   4. THE HINT: once ever, in a long log only, never beside another message, gone with the
//      filter or with "No thanks".
//
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	lf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Lf_Line :: struct {
		at, text: int, // the line's start; its last part, from there (0 = a line of another shape)
	}

	@(private = "file")
	LF_TEXT :: "could not open the file /srv/www/invoice-0093.pdf because the folder is not there any more, and the job is tried again in 30 seconds"

	// `only` = one shape, or -1 for all of them in one file.
	@(private = "file")
	lf_fixture :: proc(n, only: int, name := "é") -> (content: string, lines: [dynamic]Lf_Line) {
		sb := strings.builder_make(context.temp_allocator)
		lines = make([dynamic]Lf_Line, context.temp_allocator)
		for i in 0 ..< n {
			at := strings.builder_len(sb)
			shape := only if only >= 0 else (i / 3) % 6
			switch shape {
			case 0:
				fmt.sbprintf(&sb, "[2026-12-24 10:00:%02d] [error] ", i % 60)
				if i % 4 != 0 {fmt.sbprintf(&sb, "[client %s 1.2.3.%d] ", name, i % 99)}
			case 1:
				fmt.sbprintf(&sb, "time=2026-12-24T10:00:%02dZ level=error ", i % 60)
			case 2:
				fmt.sbprintf(&sb, "2026-12-24 10:00:%02d | ERROR | worker %d | ", i % 60, i % 20)
			case 3:
				fmt.sbprintf(&sb, "2026-12-24T10:00:%02d.166Z ERROR [gateway] ", i % 60)
			case 4:
				strings.write_string(&sb, "    at acme.Worker.run(Worker.java:88) ")
			case 5:
				strings.write_string(&sb, "=== the server starts again === ")
			}
			append(&lines, Lf_Line{at, strings.builder_len(sb) - at if shape < 4 else 0})
			if shape == 1 {fmt.sbprintf(&sb, "msg=\"%s\" path=/x\n", LF_TEXT)} else {fmt.sbprintf(&sb, "%s\n", LF_TEXT)}
		}
		return strings.to_string(sb), lines
	}

	@(private = "file")
	lf_open :: proc(content, name: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(content), name, .UTF8)
		d.saved_id = d.state_id // as read from its file
		doc_index_start(d)
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	log_fields_test :: proc() -> (bad: int) {
		fmt.println("logfieldstest:")
		g_theme = theme_dark()
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1400, 900, "logfieldstest") {return 1}
		defer headless_gpu_destroy(&h)
		saved_scale, saved_margin := UI_SCALE, TEXT_MARGIN_X
		bad += lf_seam(&h)
		bad += lf_cost(&h)
		UI_SCALE, TEXT_MARGIN_X = saved_scale, saved_margin
		bad += lf_levels()
		bad += lf_hint(&h)
		return
	}

	@(private = "file")
	lf_seam :: proc(h: ^Headless_Gpu) -> (bad: int) {
		fmt.println("-- the last part under itself: drawn, clicked, walked --")
		t := &h.text
		names := [?]string{"brackets", "key=value", "pipes", "a bare time", "all of them"}
		for name, k in names {
			content, lines := lf_fixture(120, k if k < 4 else -1)
			d := lf_open(content, "server.log")
			d.field_wrap = true
			hangs, wrong, click, walk, over, stacked := 0, 0, 0, 0, 0, 0
			why := ""
			for cols in ([]int{200, 140, 93, 45, 28}) {
				for top in ([]int{lines[0].at, lines[61].at}) {
					d.top, d.anchor, d.cursor = top, top, top
					fr := fw_frame(h, d, cols)
					lead := doc_field_source(d).auto.lead
					rows := fr.trace.rows[:]
					for tr, i in rows {
						L: Lf_Line
						for l in lines {if l.at <= tr.start {L = l}}
						rel := tr.start - L.at
						if rel > 0 && L.text > 0 {
							// The wanted column: the cells of the text before the last part.
							want := plat.text_cells(t, transmute([]u8)content[L.at:L.at + L.text], 0, .Doc)
							if lead * 2 > cols {
								// Narrow: 4 at the start of a part, 2 more inside the last one.
								want = 4 if rel <= L.text else 6
								stacked += 1
							} else {hangs += 1}
							if abs(tr.x0 - (col_x(fr.char_w, 0) + f32(want) * fr.char_w)) > 0.5 {
								wrong += 1
								if why == "" {why = fmt.tprintf(" -- %d columns, %q: at %.1f, want column %d", cols, content[tr.start:tr.vis_end], tr.x0, want)}
							}
						}
						hang := int((tr.x0 - col_x(fr.char_w, 0)) / fr.char_w + 0.5)
						if hang + plat.text_cells(t, transmute([]u8)content[tr.start:tr.vis_end], 0, .Doc) > cols + 1 {over += 1}
						my := i32(row_baseline_y(fr.px, tr.row) - fr.px / 2)
						if tr.vis_end > tr.start && doc_pos_at(d, t, i32(tr.x0 + fr.char_w * 0.25), my, fr.px, fr.char_w, fr.drawn) != tr.start {click += 1}
						if i > 0 {
							ns, _ := eff_next_row(d, t, rows[i - 1].start, cols)
							if ns != tr.start || eff_prev_row(d, t, tr.start, cols) != rows[i - 1].start {walk += 1}
						}
					}
				}
			}
			lf_chk(&bad, hangs > 20 && stacked > 40 && wrong == 0, fmt.tprintf("%s: %d rows under the last part, %d in a narrow window, %d in a wrong place%s", name, hangs, stacked, wrong, why))
			lf_chk(&bad, click == 0 && walk == 0 && over == 0, fmt.tprintf("...a click, Down and Up find the drawn rows, and none is too long (%d, %d, %d)", click, walk, over))
			doc_close(d)
			free(d)
		}
		// Another tab size moves the column of a line with a tab in its lead.
		content := strings.repeat("2026-12-24T10:00:01Z\tINFO\tmain.go:12\t" + LF_TEXT + "\n", 40, context.temp_allocator)
		d := lf_open(content, "tabs.log")
		d.field_wrap = true
		same := true
		was := plat.text_tab_width(t)
		for w in ([]int{4, 8, 4}) {
			plat.text_set_tab_width(t, w)
			fr := fw_frame(h, d, 140)
			want := plat.text_cells(t, transmute([]u8)content[:strings.index(content, "could")], 0, .Doc)
			if abs(fr.trace.rows[1].x0 - (col_x(fr.char_w, 0) + f32(want) * fr.char_w)) > 0.5 {same = false}
		}
		plat.text_set_tab_width(t, was)
		lf_chk(&bad, same && doc_field_source(d).auto.kind == .Tab, "tabs: the column follows the tab size")
		doc_close(d)
		free(d)
		return
	}

	@(private = "file")
	lf_cost :: proc(h: ^Headless_Gpu) -> (bad: int) {
		fmt.println("-- the cost --")
		content, lines := lf_fixture(200_000, -1)
		d := lf_open(content, "server.log")
		defer {
			doc_close(d)
			free(d)
		}
		best :: proc(h: ^Headless_Gpu, d: ^Document, cold: bool) -> f64 {
			us := max(f64)
			for _ in 0 ..< 20 {
				if cold {g_field_cache = {}}
				t0 := time.tick_now()
				_ = fw_frame(h, d, 140)
				us = min(us, time.duration_microseconds(time.tick_since(t0)))
			}
			return us
		}
		d.top = lines[150_000].at
		d.wrap = true
		plain := best(h, d, false)
		d.wrap, d.field_wrap = false, true
		_ = fw_frame(h, d, 140)
		cold := best(h, d, true)
		warm := best(h, d, false)
		g_field_cache = {}
		f0, b0 := field_split_fills, field_split_bytes
		fr := fw_frame(h, d, 140)
		fills, bytes := field_split_fills - f0, field_split_bytes - b0
		f1 := field_split_fills
		_ = fw_frame(h, d, 140)
		again := field_split_fills - f1 // two lines on the screen can share a place in the cache
		lf_chk(&bad, fills > 0 && fills <= len(fr.trace.rows) && again < fills, fmt.tprintf("%d MB: a frame reads %d lines (%d KB) for %d rows, the next one %d", len(content) >> 20, fills, bytes >> 10, len(fr.trace.rows), again))
		t0 := time.tick_now()
		n := 0
		for l in lines[:20_000] {
			if _, ok := base.log_lead(transmute([]u8)content[l.at:min(l.at + 200, len(content))]); ok {n += 1}
		}
		ns := time.duration_nanoseconds(time.tick_since(t0)) / 20_000
		fmt.printfln("       a frame: word wrap %.0f us, field wrap %.0f us, with nothing remembered %.0f us; one lead %d ns", plain, warm, cold, ns)
		lf_chk(&bad, n > 10_000 && cold < plain * 4 + 2000, "...and costs about what word wrap costs")
		return
	}

	@(private = "file")
	lf_levels :: proc() -> (bad: int) {
		fmt.println("-- the level in each shape --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		for shape in 0 ..< 4 {
			for lv in ([]string{"error", "ERROR", "warn", "info"}) {
				content, _ := lf_fixture(6, shape)
				content, _ = strings.replace_all(content, "ERROR" if shape >= 2 else "error", lv, context.temp_allocator)
				d := lf_open(content, "server.log")
				app_activate(&app, app_add(&app, d))
				spans: [64]plat.Text_Span
				e := strings.index_byte(content, '\n')
				n, _ := highlight_row_spans(d, transmute([]u8)content[:e], .Normal, spans[:])
				want := g_theme[.Danger] if strings.equal_fold(lv, "error") else g_theme[.Warning] if lv == "warn" else g_theme[.Syn_Keyword]
				ok := false
				for s in spans[:n] {if content[s.start:s.start + s.len] == lv && s.color == want {ok = true}}
				lf_chk(&bad, ok && log_line_is_error(d, 0) == strings.equal_fold(lv, "error"), fmt.tprintf("%q", content[:min(e, 52)]))
			}
		}
		return
	}

	@(private = "file")
	lf_hint :: proc(h: ^Headless_Gpu) -> (bad: int) {
		fmt.println("-- the hint --")
		rc: Render_Ctx
		t := &h.text
		W, H := f32(1280), f32(800)
		app: App
		rc = {&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		h.window.dpi = 96
		metrics_recompute(&rc)
		path, _ := settings_path()
		fresh :: proc(app: ^App, path: string) {
			app_destroy(app)
			app^ = {}
			app.settings = settings_default()
			os.remove(path)
		}
		up :: proc(app: ^App, d: ^Document, t: ^plat.Text, H: f32 = 800) -> bool {
			tab_note_frame(app, d, t, 1280, H, 24)
			V := tab_note_view(app, d, t, 1280, H)
			return V.n == 1 && V.notes[0].kind == .Log_Hint
		}
		add :: proc(app: ^App, lines: int, name: string, body := "2026-12-24 10:00:01 INFO text\n") -> ^Document {
			d := lf_open(strings.repeat(body, lines, context.temp_allocator), name)
			app_activate(app, app_add(app, d))
			return d
		}
		app.settings = settings_default()
		os.remove(path)
		defer app_destroy(&app)

		d := add(&app, LOG_HINT_LINES - 2, "short.log")
		lf_chk(&bad, !up(&app, d, t) && !app.settings.log_hint_shown, "a log of fewer lines: none")
		d = add(&app, LOG_HINT_LINES * 2, "notes.txt", "Milk and bread, and then the post office\n")
		lf_chk(&bad, !up(&app, d, t) && !app.settings.log_hint_shown, "a long text that is no log: none")
		d = add(&app, LOG_HINT_LINES, "written.log")
		doc_insert_rune(d, 'x')
		d.modified, d.saved_id = false, d.state_id // ...and saved
		lf_chk(&bad, len(d.undo) > 0 && !up(&app, d, t) && !app.settings.log_hint_shown, "a log that the person writes in: none")
		d = add(&app, LOG_HINT_LINES, "server.log")
		app_note(&app, "Formatted.")
		lf_chk(&bad, !up(&app, d, t) && !app.settings.log_hint_shown, "a card says something: the hint waits, and its one time is not used up")
		notice_next(&app)
		lf_chk(&bad, !up(&app, d, t, 130) && !app.settings.log_hint_shown && tab_note_waiting(&app, d, t, 1280, 130) == "", "no room for it: the same, and the footer says nothing")
		lf_chk(&bad, up(&app, d, t) && app.settings.log_hint_shown && settings_load().log_hint_shown, "a long log: the hint, and settings.txt remembers it from then on")
		d.disk_gone = true
		lf_chk(&bad, !up(&app, d, t), "a message of the tab goes before it")
		d.disk_gone = false
		lf_chk(&bad, up(&app, d, t), "...and it is back after that")
		e := add(&app, LOG_HINT_LINES, "second.log")
		lf_chk(&bad, !up(&app, e, t), "a second long log: none")
		app_activate(&app, 3)
		V := tab_note_view(&app, d, t, W, H)
		cmd := tab_note_press(&app, d, t, W, H, V.rows[0].acts[0].x + 2, V.rows[0].acts[0].y + 2)
		lf_chk(&bad, cmd == .Filter_Open && up(&app, d, t), "its button runs the command of Ctrl+L")
		d.filter = true
		lf_chk(&bad, !up(&app, d, t), "the filter is on: it goes")
		d.filter = false
		lf_chk(&bad, !up(&app, d, t), "...and does not come back")

		fresh(&app, path)
		d = add(&app, LOG_HINT_LINES, "server.log")
		ok := up(&app, d, t)
		V = tab_note_view(&app, d, t, W, H)
		if ok {cmd = tab_note_press(&app, d, t, W, H, V.rows[0].acts[1].x + 2, V.rows[0].acts[1].y + 2)}
		lf_chk(&bad, ok && cmd == .None && !up(&app, d, t) && !d.disk_kept && doc_type_is_named(d), "\"No thanks\" puts it away")

		fresh(&app, path)
		d = add(&app, 10, "small.log")
		d.filter = true
		_ = up(&app, d, t)
		d.filter = false
		d = add(&app, LOG_HINT_LINES, "server.log")
		lf_chk(&bad, !up(&app, d, t), "a person who used the filter before never sees it")

		fresh(&app, path)
		s := settings_default()
		s.log_hint_shown = true
		_ = settings_save(s)
		d = add(&app, LOG_HINT_LINES, "server.log")
		lf_chk(&bad, !up(&app, d, t), "another window showed it since this one started: none")
		os.remove(path)
		return
	}
}
