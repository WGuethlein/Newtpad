#+build-project-name !product
// Layer: program, tests -- `newtpad inputtest`: one ordered input queue and the
// standard keys, headless, through the frame's own event procedure. The pump and real frames are covered by
// tools/drive/inputkeystest.py.
package main

import "core:fmt"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	// --- helpers for every headless test that types ---------------------------------

	test_key :: proc(w: ^plat.Window, key: plat.Key, ctrl := false, shift := false, alt := false, repeat := false, at := time.Tick{}) {
		plat.window_input_push(w, {ev = {key, ctrl, shift, alt}, kind = .Key, repeat = repeat, at = at})
	}
	test_char :: proc(w: ^plat.Window, r: rune, kind := plat.Input_Kind.Char, shift := false, repeat := false, at := time.Tick{}) {
		plat.window_input_push(w, {ev = {shift = shift, alt = kind == .Sys_Char}, kind = kind, r = r, repeat = repeat, at = at})
	}
	// Text as a US keyboard sends it: a key and its character for each letter, a key
	// alone for a line break and a backspace.
	test_type :: proc(w: ^plat.Window, s: string) {
		for r in s {
			switch r {
			case '\n':
				test_key(w, .Enter)
			case '\t':
				test_key(w, .Tab)
			case '\b':
				test_key(w, .Backspace)
			case:
				if k := char_key(r); k != .None {test_key(w, k)}
				test_char(w, r)
			}
		}
	}

	// One frame's input: the events, then the mouse for the two modal surfaces, in the
	// frame loop's order. Returns the sheet's command for a click.
	test_frame_input :: proc(app: ^App, w: ^plat.Window, text: ^plat.Text) -> Command_Id {
		fd: Frame_Doc
		_ = frame_input(app, w, text, &fd, 20, 14, 8)
		plat.window_mouse_settle(w)
		if question_active(app) {question_mouse(app, w, text)}
		return sheet_take_mouse(app, w, text)
	}

	// Every event that waits, over as many frames as the budget makes of it.
	@(private = "file")
	it_drain :: proc(app: ^App, w: ^plat.Window, text: ^plat.Text) -> (frames: int) {
		for plat.window_input_pending(w) {
			frames += 1
			fd: Frame_Doc
			_ = frame_input(app, w, text, &fd, 20, 14, 8)
			if question_active(app) {question_pump(app, w)}
			free_all(context.temp_allocator)
			if frames > 100_000 {break}
		}
		return
	}

	@(private = "file")
	it_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	It :: struct {
		a: App,
		w: plat.Window,
		h: Headless_Gpu,
	}

	@(private = "file")
	it_doc :: proc(t: ^It, content: string) -> ^Document {
		d := new(Document)
		d^ = doc_from_content(transmute([]u8)strings.clone(content), "", .UTF8)
		app_activate(&t.a, app_add(&t.a, d))
		return d
	}

	input_test :: proc() -> (bad: int) {
		t := new(It)
		defer free(t)
		if !headless_gpu_init(&t.h, 800, 600, "inputtest") {return 1}
		defer headless_gpu_destroy(&t.h)
		menu_init(&t.a.menu)
		t.w.width, t.w.height = 800, 600
		w, text := &t.w, &t.h.text

		fmt.println("-- the text is what was typed, in one frame --")
		{
			d := it_doc(t, "")
			test_type(w, "Best regards,\nJohn\nteh\b\bhe cat")
			it_drain(&t.a, w, text)
			got := doc_debug_string(d)
			it_chk(&bad, got == "Best regards,\nJohn\nthe cat", fmt.tprintf("lines and backspaces in their places (%q)", got))
			test_key(w, .Left)
			test_key(w, .Left)
			test_type(w, "X")
			test_key(w, .Home)
			test_type(w, "Y")
			it_drain(&t.a, w, text)
			got = doc_debug_string(d)
			it_chk(&bad, strings.has_suffix(got, "\nYthe cXat"), fmt.tprintf("arrows and Home between letters (%q)", got))
		}
		fmt.println("-- each event goes to what is on top at that moment --")
		{
			d := it_doc(t, "alpha beta\nalpha gamma\n")
			test_key(w, .F, ctrl = true)
			test_type(w, "gam")
			test_key(w, .Escape)
			test_type(w, "Z")
			it_drain(&t.a, w, text)
			got := doc_debug_string(d)
			it_chk(&bad, string(d.find.query[:]) == "gam" && !d.find.active && got == "alpha beta\nalpha Zma\n", fmt.tprintf("Ctrl+F, gam, Esc, Z: a search, then the match replaced by Z (query %q, %q)", string(d.find.query[:]), got))
		}
		{
			d := it_doc(t, "keep")
			d.modified = false
			before := app_live_count(&t.a)
			test_key(w, .N, ctrl = true)
			test_type(w, "new")
			it_drain(&t.a, w, text)
			n := app_active(&t.a)
			it_chk(&bad, app_live_count(&t.a) == before + 1 && n != d && doc_debug_string(n) == "new" && doc_debug_string(d) == "keep", "Ctrl+N, new: the text is in the new tab")
			test_key(w, .Tab)
			test_char(w, 'b')
			it_drain(&t.a, w, text)
			it_chk(&bad, doc_debug_string(app_active(&t.a)) == "new\tb", "Tab and a letter")
		}
		{
			// An access letter: after a tap of Alt, and with Alt held.
			d := it_doc(t, "")
			plat.window_input_push(w, {kind = .Alt_Tap})
			test_type(w, "e")
			it_drain(&t.a, w, text)
			it_chk(&bad, t.a.menu.open == 1 && doc_debug_string(d) == "", fmt.tprintf("Alt, then E: the Edit menu (open %d, text %q)", t.a.menu.open, doc_debug_string(d)))
			plat.window_input_push(w, {kind = .Focus_Lost})
			test_type(w, "x")
			it_drain(&t.a, w, text)
			it_chk(&bad, !menu_is_active(&t.a) && doc_debug_string(d) == "x", fmt.tprintf("the focus lost closes it, and the next letter is text (%q)", doc_debug_string(d)))
			plat.window_input_push(w, {kind = .Alt_Tap})
			test_type(w, "q")
			it_drain(&t.a, w, text)
			it_chk(&bad, !menu_is_active(&t.a) && doc_debug_string(d) == "xq", "Alt, then a letter of no menu: typed")
			test_key(w, .F, shift = true, alt = true)
			test_char(w, 'F', .Sys_Char, shift = true)
			it_drain(&t.a, w, text)
			it_chk(&bad, !menu_is_active(&t.a), "Alt+Shift+F belongs to Format Document: no menu")
			test_key(w, .F, alt = true)
			test_char(w, 'f', .Sys_Char)
			it_drain(&t.a, w, text)
			it_chk(&bad, t.a.menu.open == 0, "Alt+F opens File")
			menu_close(&t.a)
		}
		it_question_part(&bad, t)
		it_queue_part(&bad, t)
		it_keys(&bad, t)
		app_destroy(&t.a)
		return
	}

	// A question and the keys around it.
	@(private = "file")
	it_question_part :: proc(bad: ^int, t: ^It) {
		fmt.println("-- the questions' guard --")
		w, text := &t.w, &t.h.text
		ask :: proc(t: ^It) -> ^Document {
			d := it_doc(t, "")
			doc_insert_text(d, transmute([]u8)string("unsaved"))
			return d
		}
		{
			// Typed ahead of a question that the first of these keys opens, or in the guard's
			// 250 ms: not an answer, also when a backlog or a hang brings it much later.
			d := ask(t)
			now := time.tick_now()
			test_key(w, .W, ctrl = true, at = now)
			test_key(w, .Enter, at = now)
			test_char(w, 'd', .Sys_Char, at = time.tick_add(now, 200 * time.Millisecond))
			fd: Frame_Doc
			input_budget = 0 // one event a frame
			_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
			shown := question_active(&t.a)
			t.a.question.opened_at._nsec -= i64(time.Second) // the guard's time is over
			t.a.question.held = {}
			_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
			_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
			it_chk(bad, shown && t.a.question.answer == .None && doc_debug_string(d) == "unsaved", fmt.tprintf("Ctrl+W, Enter, Alt+D in one burst: the question waits for a real answer (%v)", t.a.question.answer))
			test_key(w, .Enter, at = time.tick_add(now, 400 * time.Millisecond))
			_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
			it_chk(bad, t.a.question.answer == .Primary, fmt.tprintf("...and an Enter pressed after 400 ms is one (%v)", t.a.question.answer))
			ages := [4]i64{plat.message_age_ms(1000, 400), plat.message_age_ms(100, max(u32) - 99), plat.message_age_ms(5, 5), plat.message_age_ms(400, 1000)}
			it_chk(bad, ages == {600, 200, 0, 0}, fmt.tprintf("a message's age, also where Windows' tick starts again at 0: %v", ages))
			input_budget = INPUT_BUDGET
			question_drop_all(&t.a)
			d.modified = false
			plat.window_input_clear(w)
		}
		{
			// After the answer the rest waits for the answer to run.
			d := ask(t)
			request_close_tab(&t.a, t.a.active, w)
			t.a.question.opened_at._nsec -= i64(time.Second)
			t.a.question.held = {}
			test_key(w, .Escape)
			test_type(w, "x")
			fd: Frame_Doc
			_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
			waits := plat.window_input_pending(w) && t.a.question.answer == .Cancel
			question_pump(&t.a, w)
			it_drain(&t.a, w, text)
			it_chk(bad, waits && !question_active(&t.a) && doc_debug_string(d) == "unsavedx", fmt.tprintf("Esc, then x: canceled, and the x is text (%q)", doc_debug_string(d)))
		}
	}

	// The queue itself.
	@(private = "file")
	it_queue_part :: proc(bad: ^int, t: ^It) {
		fmt.println("-- the queue --")
		w, text := &t.w, &t.h.text
		N :: 20_000
		{
			d := it_doc(t, "")
			for i in 0 ..< N {
				if i % 50 == 49 {test_key(w, .Enter)} else {test_char(w, rune('a' + i % 26))}
			}
			it_chk(bad, plat.window_input_count(w, .Char) + plat.window_input_count(w, .Key) == N, fmt.tprintf("%d events fit (%d)", N, len(plat.window_input_list(w))))
			input_budget = 100 * time.Microsecond // less than any machine needs for all of them
			t0 := time.tick_now()
			frames := it_drain(&t.a, w, text)
			took := time.tick_since(t0)
			input_budget = INPUT_BUDGET
			s := doc_debug_string(d)
			right := len(s) == N
			for i in 0 ..< min(len(s), N) {
				if s[i] != ('\n' if i % 50 == 49 else u8('a' + i % 26)) {right = false}
			}
			it_chk(bad, right, fmt.tprintf("all of them are in the text, in order (%d bytes)", len(s)))
			it_chk(bad, frames > 1, fmt.tprintf("over %d frames of 100 µs, %v in all", frames, took))
			it_chk(bad, w.input.cap == 0, "the large buffer went back to the heap")
		}
		{
			// A frame ends with the first event past its budget, and handles at least one.
			// Counted in events, because a time in a test is the machine's, not the rule's.
			d := it_doc(t, "")
			left: [3]int
			for budget, i in ([3]time.Duration{0, time.Hour, 0}) {
				input_budget = budget
				for _ in 0 ..< 500 {test_char(w, 'x')}
				fd: Frame_Doc
				_ = frame_input(&t.a, w, text, &fd, 20, 14, 8)
				left[i] = len(plat.window_input_list(w))
			}
			input_budget = INPUT_BUDGET
			it_drain(&t.a, w, text)
			it_chk(bad, left == {499, 0, 499} && d.pt.length == 1500, fmt.tprintf("no budget: one event a frame; a large one: all of them (left %v, %d in the text)", left, d.pt.length))
		}
		{
			// More events put in while some are taken (a file dialog's message loop).
			plat.window_input_clear(w)
			next, seen := 0, 0
			ok := true
			for round in 0 ..< 300 {
				for _ in 0 ..< 7 {
					test_char(w, rune(0x4E00 + next))
					next += 1
				}
				for _ in 0 ..< (5 if round % 2 == 0 else 8) {
					ev, more := plat.window_input_take(w)
					if !more {break}
					if ev.r != rune(0x4E00 + seen) {ok = false}
					seen += 1
				}
			}
			for {
				ev, more := plat.window_input_take(w)
				if !more {break}
				if ev.r != rune(0x4E00 + seen) {ok = false}
				seen += 1
			}
			it_chk(bad, ok && seen == next, fmt.tprintf("put and taken in turns: %d of %d, in order", seen, next))
		}
	}

	// The standard keys' parts that need no frame.
	@(private = "file")
	it_keys :: proc(bad: ^int, t: ^It) {
		fmt.println("-- Ctrl+Delete --")
		for c in ([][3]string {
			{"one two\r\nthree", "two\r\nthree", "\r\nthree"}, // the word, then the last word up to the break
			{"\r\nthree", "three", ""}, // the break, both bytes of it
			{"größe klein", "klein", ""},
			{"  x", "x", ""},
			{"日本語 x", "x", ""},
		}) {
			d := it_doc(t, c[0])
			for want in ([2]string{c[1], c[2]}) {
				before := doc_debug_string(d)
				test_key(&t.w, .Delete, ctrl = true)
				it_drain(&t.a, &t.w, &t.h.text)
				got := doc_debug_string(d)
				it_chk(bad, got == want && d.cursor == 0, fmt.tprintf("%q: %q", before, got))
			}
		}
		fmt.println("-- F5: the time and the date, in the user's format --")
		for c in ([][2]string{{"en-US", "3:45 PM 12/23/2026"}, {"en-GB", "15:45 23/12/2026"}, {"de-DE", "15:45 23.12.2026"}, {"ja-JP", "15:45 2026/12/23"}, {"sv-SE", "15:45 2026-12-23"}}) {
			got := plat.clock_format(2026, 12, 23, 15, 45, c[0])
			it_chk(bad, got == c[1], fmt.tprintf("%s: %q", c[0], got))
		}
		it_chk(bad, len(plat.clock_text()) >= 10, fmt.tprintf("now, for this user: %q", plat.clock_text()))
		fmt.println("-- Ctrl+1 to Ctrl+9: tabs as they stand, also over a closed one --")
		{
			for len(t.a.docs) < 6 {it_doc(t, "tab")}
			app_close(&t.a, 1)
			live: [dynamic]int
			defer delete(live)
			for d, i in t.a.docs {if d != nil {append(&live, i)}}
			ok := true
			for n in 1 ..= 9 {
				app_activate(&t.a, live[1])
				test_key(&t.w, plat.Key(int(plat.Key.Num0) + n), ctrl = true)
				it_drain(&t.a, &t.w, &t.h.text)
				want := live[1] // no such tab: nothing happens
				if n == 9 {want = live[len(live) - 1]} else if n <= len(live) {want = live[n - 1]}
				if t.a.active != want {
					ok = false
					fmt.printfln("       Ctrl+%d: slot %d, want %d", n, t.a.active, want)
				}
			}
			it_chk(bad, ok, fmt.tprintf("%d tabs in %d slots", len(live), len(t.a.docs)))
		}
		fmt.println("-- a key held down --")
		{
			d := it_doc(t, "abc\n")
			test_key(&t.w, .F10)
			for _ in 0 ..< 5 {test_key(&t.w, .F10, repeat = true)}
			it_drain(&t.a, &t.w, &t.h.text)
			it_chk(bad, t.a.menu.mode, "F10 held: the menu mode is on, once")
			menu_close(&t.a)
			test_key(&t.w, .Right)
			for _ in 0 ..< 2 {test_key(&t.w, .Right, repeat = true)}
			it_drain(&t.a, &t.w, &t.h.text)
			it_chk(bad, d.cursor == 3, fmt.tprintf("Right held: it repeats (%d)", d.cursor))
		}
		it_held(bad, t)
		fmt.println("-- the command line of a new window --")
		{
			path, detach, x, y, wd, ht := parse_args([]string{"newtpad.exe", "--detach", "10", "20", "800", "600", ""})
			it_chk(bad, path == "" && detach && x == 10 && y == 20 && wd == 800 && ht == 600, "a window of its own, at that place, with no document to fetch")
		}
	}

	@(private = "file")
	it_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// One press is one run (command_runs_once), whatever the way to the command. "cat" becomes
	// "cat cat": a second round shows in the length.
	@(private = "file")
	it_held :: proc(bad: ^int, t: ^It) {
		keep := find_scope(&t.a).on
		defer t.a.find_all = keep
		press :: proc(t: ^It, key: plat.Key, ctrl, alt: bool, r: rune = 0) {
			for i in 0 ..< 12 {
				if r != 0 {test_char(&t.w, r, repeat = i > 0)} else {test_key(&t.w, key, ctrl = ctrl, alt = alt, repeat = i > 0)}
				it_drain(&t.a, &t.w, &t.h.text)
			}
		}
		find :: proc(t: ^It, d: ^Document) {
			find_open(d, true)
			clear(&d.find.query)
			clear(&d.find.replace)
			append(&d.find.query, "cat")
			append(&d.find.replace, "cat cat")
			d.find.field = 1
			find_query_changed(d)
			find_wait(d)
		}
		focus :: proc(t: ^It, d: ^Document, kind: ui.Find_Hit_Kind) -> bool {
			t.a.focus = {region = .Find}
			for s, i in focus_stops(&t.a, d, &t.h.text, &t.w, f32(t.w.width)) {
				if s.kind != .Find {continue}
				V := find_card(d, &t.h.text, f32(t.w.width), find_env(&t.a, d))
				if find_focus_hit(V, s.index).kind != kind {continue}
				t.a.focus.index = i
				return true
			}
			return false
		}
		ONCE :: "cat cat one\ncat cat two\n"
		for way in ([]string{"Ctrl+Alt+Enter", "Enter on the button", "Space on the button"}) {
			d := it_doc(t, "cat one\ncat two\n")
			find(t, d)
			ok := way[0] == 'C' || focus(t, d, .Replace_All)
			switch way[0] {
			case 'C':
				press(t, .Enter, true, true)
			case 'E':
				press(t, .Enter, false, false)
			case 'S':
				press(t, .None, false, false, ' ')
			}
			got := it_text(d)
			it_chk(bad, ok && got == ONCE && len(d.undo) == 1, fmt.tprintf("%s held: Replace all runs once (%d bytes, %d undo steps)", way, len(got), len(d.undo)))
			find_wait(d)
			if way[0] == 'C' {
				test_key(&t.w, .Enter, ctrl = true, alt = true)
				it_drain(&t.a, &t.w, &t.h.text)
				it_chk(bad, len(it_text(d)) == 2 * len(ONCE) - 8, fmt.tprintf("...and a new press runs it again (%d bytes)", len(it_text(d))))
			}
			t.a.focus = {}
			find_close(d)
		}
		{
			d := it_doc(t, "cat one\ncat two\ncat three\n")
			find(t, d)
			press(t, .Enter, true, false)
			it_chk(bad, it_text(d) == "cat cat one\ncat cat two\ncat cat three\n" && len(d.undo) == 3, fmt.tprintf("Ctrl+Enter held: Replace takes one match after the other, each once (%q, %d undo steps)", it_text(d), len(d.undo)))
			find_close(d)
		}
		{
			d := it_doc(t, "")
			press(t, .F5, false, false)
			it_chk(bad, len(d.undo) == 1, fmt.tprintf("F5 held: the time is written once (%q)", it_text(d)))
		}
		// Ctrl or Alt goes up before the key: what is left is a plain letter or Enter.
		for c in ([]struct {name: string, key: plat.Key, ctrl, alt: bool, r: rune, enter: bool}{{"Ctrl+C", .C, true, false, 'c', false}, {"Ctrl+D", .D, true, false, 'd', false}, {"Alt+Enter", .Enter, false, true, 0, true}, {"Ctrl+Tab", .Tab, true, false, 0, false}}) {
			d := it_doc(t, "cat one\ncat two\n")
			d.anchor, d.cursor = 0, 3
			test_key(&t.w, c.key, ctrl = c.ctrl, alt = c.alt)
			it_drain(&t.a, &t.w, &t.h.text)
			for _ in 0 ..< 6 {
				if c.r != 0 {test_char(&t.w, c.r, repeat = true)} else {test_key(&t.w, c.key, repeat = true)}
				it_drain(&t.a, &t.w, &t.h.text)
			}
			it_chk(bad, it_text(d) == "cat one\ncat two\n" && len(d.undo) == 0, fmt.tprintf("%s held, and the first key up first: nothing is typed (%q)", c.name, it_text(d)))
		}
		{
			d := it_doc(t, "")
			for i in 0 ..< 4 {
				test_char(&t.w, 'a', repeat = i > 0)
				it_drain(&t.a, &t.w, &t.h.text)
			}
			it_chk(bad, it_text(d) == "aaaa", fmt.tprintf("a letter held goes on as ever (%q)", it_text(d)))
		}
		{ // from the palette: the same key goes on in the text, and must not write there
			d := it_doc(t, "b\na\n")
			palette_open(&t.a)
			for c in "sort lines" {test_char(&t.w, c)}
			press(t, .Enter, false, false)
			it_chk(bad, !t.a.palette.active && it_text(d) == "a\nb\n", fmt.tprintf("Enter held in the palette: one sort, and no line break in the text (%q)", it_text(d)))
		}
	}

} // when NEWTPAD_TESTS
