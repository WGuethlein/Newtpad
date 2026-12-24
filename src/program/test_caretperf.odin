#+build-project-name !product
// Layer: program -- `newtpad caretperf`: what a key costs with 1, 100 and 10,000 carets.
// Measured and printed, not gated; run it on `build.bat release tests`.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	cp_say :: proc(what: string, ms: []f64) {
		slice.sort(ms)
		sum := 0.0
		for m in ms {sum += m}
		n := len(ms)
		fmt.printfln("  %-26s mean %8.4f   median %8.4f   99%% %8.4f   most %8.4f ms   (%d)", what, sum / f64(n), ms[n / 2], ms[min(n - 1, n * 99 / 100)], ms[n - 1], n)
	}

	@(private = "file")
	cp_keys :: proc(app: ^App, d: ^Document, w: ^plat.Window, t: ^plat.Text, what: string, cmd: Command_Id, r: rune, n: int) {
		ms := make([]f64, n, context.allocator)
		defer delete(ms)
		for &m in ms {
			t0 := time.tick_now()
			if cmd == .None {editor_input_rune(app, d, t, r)} else {command_dispatch(cmd, {key = .Up}, app, w, t, 40)}
			m = time.duration_milliseconds(time.tick_since(t0))
			free_all(context.temp_allocator)
		}
		cp_say(what, ms)
	}

	@(private = "file")
	cp_frames :: proc(rc: ^Render_Ctx, what: string) {
		frames := make([]f64, 100, context.allocator)
		defer delete(frames)
		render_frame(rc, false)
		for &m in frames {
			t0 := time.tick_now()
			render_frame(rc, false)
			m = time.duration_milliseconds(time.tick_since(t0))
			free_all(context.temp_allocator)
		}
		cp_say(what, frames)
	}

	caret_perf :: proc() {
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1400, 900, "caretperf") {return}
		defer headless_gpu_destroy(&h)
		cp_moves(&h)
		sb := strings.builder_make(context.allocator)
		defer strings.builder_destroy(&sb)
		for i in 0 ..< 200_000 {fmt.sbprintf(&sb, "2026-01-02 12:30:45.%03d [srv-%d] INFO request %7d served in %3d ms from the cache of the day\n", i % 1000, i % 7, i, i % 500)}
		for carets in ([]int{1, 100, 10_000}) {
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			d := new(Document)
			d^ = doc_from_content(transmute([]u8)strings.clone(strings.to_string(sb)), "perf.log", .UTF8)
			app_activate(&app, app_add(&app, d))
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
			metrics_recompute(&rc)
			t := &h.text
			d.view_rows = 40
			ls, _ := doc_line_offset(d, 100_000)
			d.top = ls
			doc_select_range(d, ls + 24, ls + 24)
			if carets > 1 {
				if !cp_carets(d, carets) {continue}
			}
			fmt.printfln("-- %d caret%s, a text of %.1f MB --", carets, "" if carets == 1 else "s", f64(d.pt.length) / (1 << 20))
			cp_frames(&rc, "a frame")
			cp_keys(&app, d, &h.window, t, "a letter", .None, 'a', 300)
			cp_frames(&rc, "a frame, 300 letters on")
			cp_keys(&app, d, &h.window, t, "Backspace", .Backspace, 0, 100)
			cp_keys(&app, d, &h.window, t, "Right", .Cursor_Right, 0, 50)
			cp_keys(&app, d, &h.window, t, "Down", .Cursor_Down, 0, 50)
			cp_keys(&app, d, &h.window, t, "Enter", .Insert_Newline, 0, 50)
			cp_keys(&app, d, &h.window, t, "undo", .Undo, 0, 2)
			cp_keys(&app, d, &h.window, t, "redo", .Redo, 0, 2)
			active_render_ctx = nil
			app_destroy(&app)
		}
	}

	// Up, Down and the page keys where each caret has a long way to the start of its line.
	@(private = "file")
	cp_moves :: proc(h: ^Headless_Gpu) {
		t := &h.text
		for c in ([]struct {name, unit: string, per_line, lines: int, wrap: bool}{
			{"one line of 100 KB, word wrap", "item 1234, ", 9000, 1, true},
			{"20 lines of 5 KB, word wrap", "item 1234, ", 450, 20, true},
			{"200 lines of 40 words", "it 12, ", 40, 200, false},
			{"40 lines of 220 words, which wrap by themselves", "it 12, ", 220, 40, false},
			{"one line of 100 KB", "item 1234, ", 9000, 1, false},
		}) {
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			sb := strings.builder_make(context.allocator)
			for _ in 0 ..< c.lines {
				for _ in 0 ..< c.per_line {strings.write_string(&sb, c.unit)}
				strings.write_string(&sb, "\n")
			}
			d := new(Document)
			d^ = doc_from_content(sb.buf[:], "x.txt", .UTF8)
			app_activate(&app, app_add(&app, d))
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			rc := Render_Ctx{&h.gfx, t, &h.quads, &app, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
			metrics_recompute(&rc)
			d.view_rows, d.view_cols, d.wrap = 40, 140, c.wrap
			doc_select_range(d, 0, 2)
			command_dispatch(.Select_All_Occurrences, {}, &app, &h.window, t, 40)
			fmt.printf("-- %s, %d carets:", c.name, carets_count(d))
			for cmd in ([]Command_Id{.Cursor_Right, .Cursor_Down, .Cursor_Down, .Cursor_Up, .Page_Down, .Page_Up, .Cursor_End, .Cursor_Home}) {
				free_all(context.temp_allocator)
				t0 := time.tick_now()
				command_dispatch(cmd, {}, &app, &h.window, t, 40)
				fmt.printf(" %v %.0f ms,", cmd, time.duration_milliseconds(time.tick_since(t0)))
			}
			fmt.println()
			active_render_ctx = nil
			app_destroy(&app)
		}
	}

	// `newtpad caretperf <file>`: carets all over a file that is read in blocks, and whether every one
	// of them did its part. Another program writes to its end meanwhile.
	caret_perf_file :: proc(p: string) {
		bad := 0
		t: plat.Text
		if !plat.text_load_faces(&t) {return}
		for carets in ([]int{10, 100, 1000, 10_000}) {
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			app_new_scratch(&app)
			app_open_path(&app, p)
			d := app_active(&app)
			d.wrap = false
			d.view_rows, d.view_cols = 40, 120
			for !doc_index_done(d) || doc_hashes_pending(d) {time.sleep(time.Millisecond)}
			w: plat.Window
			all := make([]Caret, carets)
			for &c, i in all {
				at := base.pt_line_start(&d.pt, d.pt.length / carets * i) + 3
				c = {cursor = at, anchor = at, nr = i32(i)}
			}
			before := len(all)
			carets_put(d, all)
			fmt.printfln("-- %d carets (of %d) in %.0f MB, read in blocks: %v --", carets_count(d), before, f64(d.pt.length) / (1 << 20), d.fsrc != nil)
			size, lines := d.pt.length, doc_line_count(d)
			cp_keys(&app, d, &w, &t, "the first letter", .None, 'q', 1)
			cp_keys(&app, d, &w, &t, "letters", .None, 'q', 20)
			f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
			os.write(f, transmute([]u8)string("another program was here\n"))
			os.close(f)
			doc_take_disk_report(d, plat.file_stamp(p), &t)
			cp_keys(&app, d, &w, &t, "letters", .None, 'q', 4)
			cp_keys(&app, d, &w, &t, "Backspace", .Backspace, 0, 5)
			cp_keys(&app, d, &w, &t, "Enter", .Insert_Newline, 0, 1)
			n := carets_count(d)
			wrong := 0
			for c in carets_all(d) {
				b: [21]u8
				base.pt_read(&d.pt, c.cursor - 21, b[:])
				for x, i in b {if i < 20 && x != 'q' || i == 20 && x != '\n' {wrong += 1;break}}
			}
			ok := n == before && wrong == 0 && d.pt.length - size - (25 if !d.disk_changed else 0) == n * 21 && doc_line_count(d) == lines + n + (1 if !d.disk_changed else 0)
			if !ok {bad += 1}
			fmt.printfln("  %-4s %d carets, %d of them wrong; %d bytes more, %d lines more; the other program's line: %v", "ok" if ok else "FAIL", n, wrong, d.pt.length - size, doc_line_count(d) - lines, "waits (the text is edited)" if d.disk_changed else "taken")
			cp_keys(&app, d, &w, &t, "Up", .Cursor_Up, 0, 2)
			cp_keys(&app, d, &w, &t, "Down", .Cursor_Down, 0, 2)
			for len(d.undo) > 0 {command_dispatch(.Undo, {}, &app, &w, &t, 40)}
			same := d.pt.length == size + (0 if d.disk_changed else 25) && doc_line_count(d) == lines + (0 if d.disk_changed else 1) && carets_count(d) == n
			if !same {bad += 1}
			fmt.printfln("  %-4s undo: %d bytes, %d lines, %d carets", "ok" if same else "FAIL", d.pt.length, doc_line_count(d), carets_count(d))
			app_destroy(&app)
			delete(all)
			free_all(context.temp_allocator)
		}
		fmt.printfln("%d wrong", bad)
	}

	// One in each line, from the one that is there on.
	@(private = "file")
	cp_carets :: proc(d: ^Document, n: int) -> bool {
		all := make([]Caret, n)
		defer delete(all)
		at := d.cursor
		for &c, i in all {
			c = {cursor = at, anchor = at, nr = i32(n - i)} // the first one is the main one, and on the screen
			at = base.pt_next_line_start(&d.pt, at) + 24
		}
		carets_put(d, all)
		return carets_count(d) == n
	}
}
