#+build-project-name !product
// Layer: program -- `questiontest`: the in-app
// question dialog and the notice card.
//
//   1. every question kind x every way to answer it -- its buttons, Enter on the
//      default, Esc, a letter, Tab to another button, and the window closing (hot
//      exit drops it) -- against the file on disk and the tab afterwards;
//   2. races: the target closed by another path, the text changed while the
//      question showed (an append), two questions queued, one request twice;
//   3. the seam: what the dialog DRAWS against what question_mouse takes as a
//      press, at 100/125/150/200 % and at 360 x 240; a long name elided in the
//      middle; every button label whole;
//   4. notices: 7 s for Info, Error stays, one at a time, waiting behind an Error,
//      the hover pause, an action running on its own tab, the card's seam.
//
// Answers go in the way the frame loop puts them in (question_key, question_char,
// question_mouse, then question_pump). The dispatch arm is in test_modes.odin
// (modeguardtest reads them there).
package main

import "core:fmt"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	qt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	qt_dir :: proc() -> string {
		root := os_env_session()
		dir := strings.concatenate({root, "\\question-fixtures"}, context.temp_allocator)
		plat.dir_create(dir)
		return dir
	}

	@(private = "file")
	os_env_session :: proc() -> string {
		s, _ := session_dir()
		return s
	}

	@(private = "file")
	qt_write :: proc(name, body: string) -> string {
		p := strings.concatenate({qt_dir(), "\\", name}, context.temp_allocator)
		plat.file_write_atomic(p, transmute([]u8)body)
		return p
	}

	@(private = "file")
	qt_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	qt_slot :: proc(a: ^App, path: string) -> int {
		for d, i in a.docs {if d != nil && d.path == path {return i}}
		return -1
	}

	// An App with one file open and edited: EDIT appended.
	@(private = "file")
	qt_open_dirty :: proc(a: ^App, name, body: string) -> (^Document, string) {
		p := qt_write(name, body)
		if !app_open_path(a, p) {return nil, p}
		d := a.docs[qt_slot(a, p)]
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("EDIT"))
		return d, p
	}

	// How a test answers: the way a user would, through the input procs.
	Qt_How :: enum {
		Primary, // a click on button 0
		Other, // a click on button 1 (of three)
		Cancel, // a click on the last button
		Enter, // Enter on the default
		Esc,
		Tab_Enter, // Tab once, then Enter: the button after the default
		Letter, // the second button's letter, no Alt
		Alt_Letter, // the second button's letter with Alt (WM_SYSCHAR)
		Closed, // the window closed under it (hot exit: question_drop_all)
	}

	@(private = "file")
	qt_answer :: proc(a: ^App, how: Qt_How, w: ^plat.Window) {
		q := question_head(a)
		if q == nil {return}
		v := question_view(a, q)
		qt_settle(a)
		switch how {
		case .Primary:
			question_answer(a, v.answers[0])
		case .Other:
			question_answer(a, v.answers[1])
		case .Cancel:
			question_answer(a, v.answers[v.n - 1])
		case .Enter:
			question_key(a, plat.Key_Event{key = .Enter})
		case .Esc:
			question_key(a, plat.Key_Event{key = .Escape})
		case .Tab_Enter:
			question_key(a, plat.Key_Event{key = .Tab})
			question_key(a, plat.Key_Event{key = .Enter})
		case .Letter:
			question_char(a, v.keys[1])
		case .Alt_Letter:
			question_char(a, v.keys[1], alt = true)
		case .Closed:
			question_drop_all(a)
			return
		}
		question_pump(a, w)
	}

	// The guard has passed: QUESTION_GUARD ago, and no key held since it opened.
	qt_settle :: proc(a: ^App) {
		a.question.opened_at._nsec -= i64(time.Second)
	}

	question_test :: proc() -> int {
		bad := 0
		fmt.println("questiontest:")
		// The dialog oracle on (a virtual clipboard, no real file dialogs): an
		// untitled Save's picker is answered from the FIFO, never shown.
		if !plat.drive_enable(fmt.tprintf("questiontest-%d", plat.drive_pid()), true) {
			fmt.println("  FAIL drive_enable")
			return 1
		}
		bad += qt_close_part()
		bad += qt_untitled_part()
		bad += qt_reload_part()
		bad += qt_reopen_part()
		bad += qt_lossy_part()
		bad += qt_damaged_part()
		bad += qt_replace_part()
		bad += qt_race_part()
		bad += qt_modal_part()
		bad += qt_seam_part()
		bad += qt_notice_part()
		bad += qt_review_notice_gen_part()
		bad += qt_review_long_path_part()
		bad += qt_review_guard_part()
		bad += qt_review_target_tab_part()
		bad += qt_review_notice_evict_part()
		bad += qt_review_replace_set_part()
		bad += qt_review_session_cost_part()
		bad += qt_review_tab_drag_part()
		bad += qt_review_resize_part()
		return bad
	}

	// The oracle answers a question at its first pump unless an answer is already
	// recorded -- these tests record theirs before the pump, so it is never asked
	// about the first question. A question shown INSIDE a pump (the next in the
	// queue, a re-ask) is asked, and would get the safe default at once: hold it.
	// Every case starts with an empty FIFO (qt_hold(0)).
	@(private = "file")
	qt_hold :: proc(n := 0) {
		plat.drive_dialog_clear()
		for _ in 0 ..< n {plat.drive_dialog_queue(.Confirm_Discard, "hold", "")}
	}

	// --- 1. Close_Tab on a file ------------------------------------------------------
	@(private = "file")
	qt_close_part :: proc() -> (bad: int) {
		fmt.println("-- close a tab with unsaved changes: every answer --")
		BODY :: "line one\nline two\n"
		Want :: struct {
			how:          Qt_How,
			closed:       bool, // the tab is gone
			disk:         string, // the file afterwards
			what:         string,
		}
		cases := []Want {
			{.Primary, true, BODY + "EDIT", "Save: written, then closed"},
			{.Enter, true, BODY + "EDIT", "Enter (default = Save): written, then closed"},
			{.Other, true, BODY, "Close without saving: closed, the file as it was"},
			{.Letter, false, BODY, "the bare letter o: Close without saving needs Alt (still open)"},
			{.Alt_Letter, true, BODY, "Alt+O (Close without saving): closed, the file as it was"},
			{.Tab_Enter, true, BODY, "Tab, Enter: the second button (Close without saving)"},
			{.Cancel, false, BODY, "Cancel: open, still edited"},
			{.Esc, false, BODY, "Esc: open, still edited (never discards)"},
			{.Closed, false, BODY, "the window closed under it: open, still edited (hot exit keeps it)"},
		}
		for c, i in cases {
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, fmt.tprintf("close%d.txt", i), BODY)
			qt_hold(0)
			request_close_tab(&a, qt_slot(&a, p), &w)
			q := question_head(&a)
			shown := q != nil && q.kind == .Close_Tab
			v: Question_View
			if shown {v = question_view(&a, q)}
			qt_answer(&a, c.how, &w)
			s := qt_slot(&a, p)
			closed := s < 0
			kept := !closed && a.docs[s] == d && d.modified && strings.has_suffix(doc_debug_string(d), "EDIT")
			ok := shown && closed == c.closed && qt_disk(p) == c.disk && (closed || kept) && !question_active(&a)
			qt_chk(&bad, ok, fmt.tprintf("%-52s shown %v (%q, focus %d), closed %v, disk %q", c.what, shown, v.title, v.focus, closed, qt_disk(p)))
			app_destroy(&a)
		}
		return
	}

	// --- 1b. Close_Tab on an untitled tab: Save goes through the picker ---------------
	@(private = "file")
	qt_untitled_part :: proc() -> (bad: int) {
		fmt.println("-- close an untitled tab with text --")
		out := strings.concatenate({qt_dir(), "\\untitled-saved.txt"}, context.temp_allocator)
		plat.file_delete(out)
		for k in 0 ..< 3 {
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d := app_active(&a)
			doc_insert_text(d, transmute([]u8)string("scratch text"))
			qt_hold(0)
			if k == 0 {plat.drive_dialog_queue(.Save_File, "ok", out)}
			request_close_tab(&a, a.active, &w)
			v := question_view(&a, question_head(&a))
			gen := d.gen
			qt_answer(&a, .Primary if k < 2 else .Other, &w)
			open := false
			for x in a.docs {if x != nil && x.gen == gen {open = true}}
			switch k {
			case 0:
				qt_chk(&bad, !open && qt_disk(out) == "scratch text", fmt.tprintf("%q / Save…, a path picked: written (%q), closed (%v)", v.title, qt_disk(out), !open))
			case 1:
				qt_chk(&bad, open && d.modified, "Save…, the picker canceled: the tab stays, with its text")
			case 2:
				qt_chk(&bad, !open, "Close without saving: closed")
			}
			plat.drive_dialog_clear()
			app_destroy(&a)
		}
		return
	}

	// --- 1c. Reload ------------------------------------------------------------------
	@(private = "file")
	qt_reload_part :: proc() -> (bad: int) {
		fmt.println("-- Reload a tab with unsaved changes --")
		for how in ([]Qt_How{.Primary, .Enter, .Esc, .Cancel, .Closed}) {
			a: App
			w: plat.Window
			t: plat.Text
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, "reload.txt", "disk text\n")
			qt_hold(0)
			app_activate(&a, qt_slot(&a, p))
			command_dispatch(.Reload, {}, &a, &w, &t, 10)
			q := question_head(&a)
			shown := q != nil && q.kind == .Reload
			v: Question_View
			if shown {v = question_view(&a, q)}
			qt_answer(&a, how, &w)
			txt := doc_debug_string(d)
			want_reload := how == .Primary
			ok := shown && v.focus == 1 && (txt == "disk text\n") == want_reload && d.modified != want_reload
			qt_chk(&bad, ok, fmt.tprintf("%v: %s (text %q; Cancel focused: %v)", how, "reloaded" if want_reload else "kept the edits", txt, v.focus == 1))
			app_destroy(&a)
		}
		return
	}

	// --- 1d. Reopen with an encoding -------------------------------------------------
	@(private = "file")
	qt_reopen_part :: proc() -> (bad: int) {
		fmt.println("-- Reopen as another encoding, with unsaved changes --")
		for how in ([]Qt_How{.Primary, .Enter, .Esc}) {
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d, _ := qt_open_dirty(&a, "reopen.txt", "caf\u00e9\n")
			qt_hold(0)
			reopen_with_encoding(&a, d, &w, .CP1252)
			shown := question_head(&a) != nil && question_head(&a).kind == .Reopen_Encoding
			qt_answer(&a, how, &w)
			re := how == .Primary
			ok := shown && (d.enc == .CP1252) == re && d.modified != re
			qt_chk(&bad, ok, fmt.tprintf("%v: %s (enc %v, modified %v)", how, "reopened" if re else "nothing", d.enc, d.modified))
			app_destroy(&a)
		}
		return
	}

	// --- 1e. Saving characters Windows-1252 has no form for ---------------------------
	@(private = "file")
	qt_lossy_part :: proc() -> (bad: int) {
		fmt.println("-- Save a Windows-1252 file holding an arrow (no 1252 form) --")
		for how in ([]Qt_How{.Primary, .Enter, .Other, .Cancel, .Esc}) {
			a: App
			w: plat.Window
			app_new_scratch(&a)
			p := qt_write("lossy.txt", "plain\n")
			app_open_path(&a, p)
			d := a.docs[qt_slot(&a, p)]
			doc_set_encoding(d, .CP1252)
			d.cursor = d.pt.length;d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)string("a\u2192b"))
			qt_hold(0)
			r := save_request(&a, d, d.path, &w)
			shown := r == .Asked && question_head(&a) != nil && question_head(&a).kind == .Lossy_Encoding
			qt_answer(&a, how, &w)
			disk := qt_disk(p)
			want: string
			#partial switch how {
			case .Primary, .Enter:
				want = "plain\na\u2192b"
			case .Other:
				want = "plain\na?b"
			case:
				want = "plain\n"
			}
			qt_chk(&bad, shown && disk == want, fmt.tprintf("%v: disk %q (want %q), enc %v", how, disk, want, d.enc))
			app_destroy(&a)
		}
		return
	}

	// --- 1f. Saving over a file that changed under a damaged tab ---------------------
	@(private = "file")
	qt_damaged_part :: proc() -> (bad: int) {
		fmt.println("-- Save a tab whose file changed before it was secured --")
		other := strings.concatenate({qt_dir(), "\\damaged-new.txt"}, context.temp_allocator)
		for how in ([]Qt_How{.Primary, .Enter, .Other, .Cancel, .Esc}) {
			plat.file_delete(other)
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, "damaged.txt", "theirs\n")
			d.src_damaged = true
			qt_hold(0)
			plat.drive_dialog_queue(.Save_File, "ok", other)
			r := save_request(&a, d, d.path, &w)
			shown := r == .Asked && question_head(&a) != nil && question_head(&a).kind == .Save_Damaged
			qt_answer(&a, how, &w)
			over, new_ := qt_disk(p), qt_disk(other)
			ok: bool
			#partial switch how {
			case .Primary, .Enter:
				ok = over == "theirs\n" && new_ == "theirs\nEDIT"
			case .Other:
				ok = over == "theirs\nEDIT" && new_ == "<missing>"
			case:
				ok = over == "theirs\n" && new_ == "<missing>" && d.modified
			}
			qt_chk(&bad, shown && ok, fmt.tprintf("%v: the file %q, a new file %q", how, over, new_))
			plat.drive_dialog_clear()
			app_destroy(&a)
		}
		return
	}

	// --- 1g. Replace in every tab ----------------------------------------------------
	@(private = "file")
	qt_replace_part :: proc() -> (bad: int) {
		fmt.println("-- Replace all with Find in All Tabs --")
		for how in ([]Qt_How{.Primary, .Enter, .Esc, .Cancel}) {
			a: App
			w: plat.Window
			t: plat.Text
			mk :: proc(a: ^App, s: string) -> ^Document {
				d := new(Document)
				d^ = doc_from_content(transmute([]u8)strings.clone(s), "", .UTF8)
				app_add(a, d)
				return d
			}
			da := mk(&a, "ERROR one\nok\n")
			db := mk(&a, "ERROR two ERROR\n")
			app_activate(&a, 0)
			a.find_all = true
			find_open(da, true, true)
			clear(&da.find.query)
			for r in "ERROR" {find_input_rune(da, r)}
			append(&da.find.replace, ..transmute([]u8)string("FAULT"))
			for _ in 0 ..< 10_000 {
				find_merge(da)
				find_all_tick(&a)
				if !find_all_running(&a) && find_settled(da) {break}
				time.sleep(time.Millisecond)
			}
			qt_hold(0)
			command_dispatch(.Find_Replace_All, {}, &a, &w, &t, 10)
			q := question_head(&a)
			v: Question_View
			if q != nil {v = question_view(&a, q)}
			qt_answer(&a, how, &w)
			ta, tb := doc_debug_string(da), doc_debug_string(db)
			done := how == .Primary || how == .Enter
			ok := q != nil && q.kind == .Replace_Tabs && strings.contains(ta, "FAULT") == done && strings.contains(tb, "FAULT") == done && strings.contains(tb, "ERROR") != done
			qt_chk(&bad, ok, fmt.tprintf("%v: %q -> %s (%q / %q)", how, v.title, "replaced in both tabs" if done else "nothing replaced", ta, tb))
			app_destroy(&a)
		}
		return
	}

	// --- 2. races --------------------------------------------------------------------
	@(private = "file")
	qt_race_part :: proc() -> (bad: int) {
		fmt.println("-- races: the target closes, the text moves, two questions --")
		{
			// Ask about A; A is closed by another path; answer Close without saving.
			// Nothing else may close: B, also edited, is the active tab.
			a: App
			w: plat.Window
			app_new_scratch(&a)
			_, pa := qt_open_dirty(&a, "raceA.txt", "a\n")
			db, pb := qt_open_dirty(&a, "raceB.txt", "b\n")
			qt_hold(0)
			request_close_tab(&a, qt_slot(&a, pa), &w)
			app_close(&a, qt_slot(&a, pa))
			app_activate(&a, qt_slot(&a, pb))
			question_answer(&a, .Other)
			question_pump(&a, &w)
			s := qt_slot(&a, pb)
			qt_chk(&bad, s >= 0 && a.docs[s] == db && db.modified && !question_active(&a), fmt.tprintf("a question whose tab closed is dropped: the other edited tab stays (slot %d, modified %v)", s, db.modified))
			app_destroy(&a)
		}
		{
			// The text grows (a tail append, a paste) while Close without saving is
			// on screen: the answer is to text the user did not see. Asked again.
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, "raceC.txt", "c\n")
			qt_hold(1) // the re-ask, shown inside the pump
			request_close_tab(&a, qt_slot(&a, p), &w)
			d.cursor = d.pt.length;d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)string(" more"))
			question_answer(&a, .Other)
			question_pump(&a, &w)
			again := question_head(&a)
			qt_chk(&bad, qt_slot(&a, p) >= 0 && again != nil && again.kind == .Close_Tab && again.length == d.pt.length, fmt.tprintf("the text moved under Close without saving: the tab stays and is asked about again (%v)", again != nil))
			question_answer(&a, .Other)
			question_pump(&a, &w)
			qt_chk(&bad, qt_slot(&a, p) < 0, "...and the second answer, to the text now shown, closes it")
			app_destroy(&a)
		}
		{
			// Two questions: both queued, one shown, in order; the second request for
			// a tab already asked about queues nothing.
			a: App
			w: plat.Window
			app_new_scratch(&a)
			_, p1 := qt_open_dirty(&a, "two1.txt", "1\n")
			d2, p2 := qt_open_dirty(&a, "two2.txt", "2\n")
			qt_hold(1) // the second question, shown inside the first one's pump
			request_close_tab(&a, qt_slot(&a, p1), &w)
			request_close_tab(&a, qt_slot(&a, p2), &w)
			request_close_tab(&a, qt_slot(&a, p1), &w)
			n := len(a.question.queue)
			qt_chk(&bad, n == 2, fmt.tprintf("two tabs asked about, one of them twice: %d queued (want 2)", n))
			qt_answer(&a, .Other, &w)
			h := question_head(&a)
			qt_chk(&bad, qt_slot(&a, p1) < 0 && h != nil && h.gen == d2.gen, "the first answer closes the first tab and the second question shows")
			qt_answer(&a, .Esc, &w)
			qt_chk(&bad, qt_slot(&a, p2) >= 0 && d2.modified && !question_active(&a), "Esc on the second keeps it")
			app_destroy(&a)
		}
		{
			// The reload's question, then the file is reloaded by another path and
			// edited again: Reload re-asks rather than throw away the new edit.
			a: App
			w: plat.Window
			t: plat.Text
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, "raceR.txt", "r\n")
			app_activate(&a, qt_slot(&a, p))
			qt_hold(1) // the re-ask
			command_dispatch(.Reload, {}, &a, &w, &t, 10)
			doc_insert_text(d, transmute([]u8)string("NEW"))
			question_answer(&a, .Primary)
			question_pump(&a, &w)
			qt_chk(&bad, strings.contains(doc_debug_string(d), "NEW") && question_head(&a) != nil && question_head(&a).kind == .Reload, "an edit while Reload was asked: nothing lost, asked again")
			app_destroy(&a)
		}
		{
			// The same for Reopen as another encoding (review round: only Reload's
			// re-check had a test).
			a: App
			w: plat.Window
			app_new_scratch(&a)
			d, _ := qt_open_dirty(&a, "raceO.txt", "café\n")
			plat.drive_dialog_clear()
			plat.drive_dialog_queue(.Confirm_Reopen, "hold", "")
			reopen_with_encoding(&a, d, &w, .CP1252)
			doc_insert_text(d, transmute([]u8)string("NEW"))
			question_answer(&a, .Primary)
			question_pump(&a, &w)
			h := question_head(&a)
			qt_chk(&bad, strings.contains(doc_debug_string(d), "NEW") && d.enc != .CP1252 && h != nil && h.kind == .Reopen_Encoding, "an edit while Reopen was asked: nothing lost, asked again")
			app_destroy(&a)
		}
		return
	}

	// --- 2b. the modal rules ---------------------------------------------------------
	@(private = "file")
	qt_modal_part :: proc() -> (bad: int) {
		fmt.println("-- a question takes the frame's input; Esc is never a losing answer --")
		{
			a: App
			w: plat.Window
			t: plat.Text
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, "modal.txt", "m\n")
			qt_hold(0)
			request_close_tab(&a, qt_slot(&a, p), &w)
			before := doc_debug_string(d)
			// A frame's worth of input: a typed character, Ctrl+W, Ctrl+S, a press.
			w.width, w.height = 800, 600
			test_char(&w, 'x')
			test_key(&w, .W, ctrl = true)
			test_key(&w, .S, ctrl = true)
			w.mouse_pressed = true;w.mouse_x, w.mouse_y = 5, 5
			test_frame_input(&a, &w, &t)
			qt_chk(&bad, !plat.window_input_pending(&w) && !w.mouse_pressed && doc_debug_string(d) == before && qt_disk(p) == "m\n" && a.question.answer == .None, "a typed x, Ctrl+W, Ctrl+S and a press on the scrim: all taken, nothing typed, saved or answered")
			app_destroy(&a)
		}
		// Esc is Cancel for every kind, and the default never loses data where a
		// safe button exists.
		kinds := []Question_Kind{.Close_Tab, .Reload, .Reopen_Encoding, .Lossy_Encoding, .Save_Damaged, .Save_Changed, .Replace_Tabs}
		esc_ok, def_ok := 0, 0
		for k in kinds {
			a: App
			q := Question{kind = k}
			v := question_view(&a, &q)
			if v.esc == .Cancel {esc_ok += 1}
			d := v.answers[v.focus]
			losing := (k == .Reload || k == .Reopen_Encoding) && d == .Primary
			if !losing {def_ok += 1}
			app_destroy(&a)
		}
		qt_chk(&bad, esc_ok == len(kinds), fmt.tprintf("Esc answers Cancel on %d of %d kinds", esc_ok, len(kinds)))
		qt_chk(&bad, def_ok == len(kinds), fmt.tprintf("the default loses nothing on %d of %d kinds (Reload / Reopen: Cancel focused)", def_ok, len(kinds)))
		return
	}

	// --- 3. the seam: drawn == clickable ---------------------------------------------
	@(private = "file")
	qt_seam_part :: proc() -> (bad: int) {
		fmt.println("-- the dialog's seam: drawn == clickable, 4 DPIs x 3 sizes x 2 questions --")
		g_theme = theme_dark()
		n_ok, n_all := 0, 0
		first := ""
		LONG :: "a-very-long-file-name-that-goes-on-and-on-and-on-for-a-while-final.txt"
		// The smallest window at each DPI is the window's own minimum (360 x 240 at
		// 100 %, scaled: plat.window_min_size), then 640 x 480 DIPs, then 1280 x 800.
		for dpi in ([]u32{96, 120, 144, 192}) {
			mw, mh := plat.window_min_size(dpi)
			s := f32(dpi) / 96
			for sz in ([][2]i32{{mw, mh}, {i32(640 * s), i32(480 * s)}, {1280, 800}}) {
				if sz[0] < mw || sz[1] < mh {continue}
				h: Headless_Gpu
				if !headless_gpu_init(&h, sz[0], sz[1], "questiontest") {return bad + 1}
				defer headless_gpu_destroy(&h)
				h.window.dpi = dpi
				for which in 0 ..< 2 {
					free_all(context.temp_allocator)
					a: App
					menu_init(&a.menu)
					a.settings = settings_default()
					app_new_scratch(&a)
					d, p := qt_open_dirty(&a, LONG, "x\n")
					app_activate(&a, qt_slot(&a, p))
					rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a, &h.window, 0, 0, 0, true}
					active_render_ctx = &rc
					BASE_PX = f32(clamp(a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
					metrics_recompute(&rc)
					// The frame under the dialog, to tell its glyphs from the dialog's.
					Gk :: struct {pos, size, uv_min, uv_max: [2]f32}
					base_g := make(map[Gk]int, 256, context.temp_allocator)
					{
						bg := make([dynamic]plat.Text_Instance, context.temp_allocator)
						render_frame(&rc, false)
						plat.draw_capture(&bg)
						render_frame(&rc, false)
						plat.draw_capture(nil)
						for g in bg {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] += 1}
					}
					qt_hold(0)
					if which == 0 {
						request_close_tab(&a, qt_slot(&a, p), &h.window)
					} else {
						question_ask(&a, Question{kind = .Lossy_Encoding, enc = .CP1252, lost = 3}, d)
					}
					W, H := f32(sz[0]), f32(sz[1])
					L, v := question_layout_for(&a, &h.text, W, H)
					glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
					render_frame(&rc, false)
					plat.draw_capture(&glyphs)
					render_frame(&rc, false)
					plat.draw_capture(nil)
					why := ""
					c := L.card
					inked: [3]int
					outside, straddle := 0, 0
					for g in glyphs {
						if g.size.x <= 0 || g.size.y <= 0 {continue}
						// The text under the scrim is drawn again in the same place: not the dialog's.
						if n, under := base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}]; under && n > 0 {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] = n - 1;continue}
						gx0, gy0, gx1, gy1 := g.pos.x, g.pos.y, g.pos.x + g.size.x, g.pos.y + g.size.y
						if gx0 < c.x - 1 || gx1 > c.x + c.w + 1 || gy0 < c.y - 1 || gy1 > c.y + c.h + 1 {
							outside += 1
							if why == "" {why = fmt.tprintf("glyph %.0f..%.0f x %.0f..%.0f outside the card %.0f..%.0f x %.0f..%.0f", gx0, gx1, gy0, gy1, c.x, c.x + c.w, c.y, c.y + c.h)}
							continue
						}
						for k in 0 ..< L.n {
							r := L.buttons[k]
							if !(gx0 < r.x + r.w && gx1 > r.x && gy0 < r.y + r.h && gy1 > r.y) {continue}
							if gx0 >= r.x - 1 && gx1 <= r.x + r.w + 1 && gy0 >= r.y - 1 && gy1 <= r.y + r.h + 1 {
								inked[k] += 1
							} else {
								straddle += 1
								if why == "" {why = fmt.tprintf("button %d: glyph %.0f..%.0f straddles %.0f..%.0f", k, gx0, gx1, r.x, r.x + r.w)}
							}
						}
					}
					empty := 0
					for k in 0 ..< L.n {if inked[k] == 0 {empty += 1;if why == "" {why = fmt.tprintf("button %d (%q) holds no glyph", k, v.labels[k])}}}
					// Every label whole (the button was sized for it), in the face it is drawn in.
					elided := 0
					for k in 0 ..< L.n {
						set := plat.Font_Set.UI_Semibold if k == 0 else plat.Font_Set.UI
						if chrome_text_fit(&h.text, v.labels[k], L.buttons[k].w - sx(8), UI_PX, set) != v.labels[k] {
							elided += 1
							if why == "" {why = fmt.tprintf("button %d's label %q is elided", k, v.labels[k])}
						}
					}
					// The press: each button's center answers it; one pixel outside the
					// button, on the card, answers nothing.
					missed := 0
					qt_settle(&a)
					for k in 0 ..< L.n {
						r := L.buttons[k]
						for pt in ([][3]f32{{r.x + r.w * 0.5, r.y + r.h * 0.5, 1}, {r.x + 1, r.y + 1, 1}, {r.x + r.w - 1, r.y + r.h - 1, 1}, {r.x - 1, r.y + r.h * 0.5, 0}, {r.x + r.w * 0.5, r.y - 1, 0}}) {
							a.question.answer = .None
							h.window.mouse_x, h.window.mouse_y = i32(pt.x), i32(pt.y)
							// Integer pixels: a fractional edge belongs to whichever side the
							// window's integer pointer lands on; skip that one pixel column.
							if f32(i32(pt.x)) != pt.x || f32(i32(pt.y)) != pt.y {
								fx, fy := f32(i32(pt.x)), f32(i32(pt.y))
								inside := fx >= r.x && fx < r.x + r.w && fy >= r.y && fy < r.y + r.h
								if (pt.z == 1) != inside {continue}
							}
							h.window.mouse_pressed = true
							question_mouse(&a, &h.window, &h.text)
							want := v.answers[k] if pt.z == 1 else Question_Answer.None
							// A press just outside a button may land on its neighbor: that
							// answers the neighbor, which is still the layout's word.
							if pt.z == 0 && a.question.answer != .None {
								nb, _ := ui.question_hit(L, f32(i32(pt.x)), f32(i32(pt.y)))
								if nb >= 0 && nb != k {want = v.answers[nb]}
							}
							if a.question.answer != want {
								missed += 1
								if why == "" {why = fmt.tprintf("a press at %.0f,%.0f (%s button %d) answered %v", pt.x, pt.y, "in" if pt.z == 1 else "beside", k, a.question.answer)}
							}
						}
					}
					a.question.answer = .None
					in_win := c.x >= 0 && c.y >= 0 && c.x + c.w <= W && c.y + c.h <= H
					if !in_win && why == "" {why = "the card leaves the window"}
					// A long name: elided in the MIDDLE, both ends kept.
					mid := true
					if which == 0 {
						tt := question_title_fit(&h.text, v, L.title.w)
						mid = strings.has_prefix(tt, "Save changes to a-") && strings.has_suffix(tt, "final.txt?") && strings.contains(tt, "…") && chrome_text_w(&h.text, tt, UI_TITLE_PX, .UI_Semibold) <= L.title.w + 0.5
						if !mid && why == "" {why = fmt.tprintf("the title %q is not elided in the middle", tt)}
					}
					ok := outside == 0 && straddle == 0 && empty == 0 && elided == 0 && missed == 0 && in_win && mid && L.shown
					n_all += 1
					if ok {n_ok += 1} else if first == "" {first = fmt.aprintf("%dx%d @%d%% q%d: %s", sz[0], sz[1], dpi * 100 / 96, which, why)}
					if !ok || (dpi == 144 && which == 0) {
						qt_chk(&bad, ok, fmt.tprintf("%dx%d @%3d%% %-14v card %.0fx%.0f stacked %v cut %v: %d out, %d straddling, %d empty, %d elided, %d presses wrong%s%s", sz[0], sz[1], dpi * 100 / 96, question_head(&a).kind, c.w, c.h, L.stacked, L.cut, outside, straddle, empty, elided, missed, " -- " if why != "" else "", why))
					}
					active_render_ctx = nil
					question_drop_all(&a)
					app_destroy(&a)
				}
			}
		}
		qt_chk(&bad, n_ok == n_all, fmt.tprintf("%d of %d combinations drawn exactly where they are clicked%s%s", n_ok, n_all, " -- first: " if first != "" else "", first))
		return
	}

	// --- 4. notices ------------------------------------------------------------------
	@(private = "file")
	qt_notice_part :: proc() -> (bad: int) {
		fmt.println("-- notices: timing, one at a time, waiting behind an Error, actions --")
		back :: proc(a: ^App, s: f64) {
			a.notice_started._nsec -= i64(s * 1e9)
			a.notice_tick = app_now()
		}
		{
			a: App
			app_note(&a, "Copied 3 lines.")
			notice_tick(&a, false)
			shown := a.notice == "Copied 3 lines." && a.notice_kind == .Info
			back(&a, 6.5)
			notice_tick(&a, false)
			still := a.notice != ""
			back(&a, 1.0)
			notice_tick(&a, false)
			qt_chk(&bad, shown && still && a.notice == "", fmt.tprintf("Info: shown, still there at 6.5 s, gone at 7.5 s (%q)", a.notice))
			app_destroy(&a)
		}
		{
			a: App
			app_note(&a, "Copied 3 lines.")
			back(&a, 5)
			// Hovered for 10 s: the timer does not run.
			a.notice_tick._nsec -= i64(10e9)
			notice_tick(&a, true)
			qt_chk(&bad, a.notice != "" && notice_age(&a) < 5.5, fmt.tprintf("hovered for 10 s: still up, age %.1f s", notice_age(&a)))
			app_destroy(&a)
		}
		{
			a: App
			app_note(&a, "Saved", .Success)
			qt_chk(&bad, a.notice == "" && app_saved_active(&a), "a plain save shows no card: the footer's Saved")
			app_destroy(&a)
		}
		{
			a: App
			notice_error(&a, "Could not save a.txt. The disk is full.", .Save_Failed, {{"Save as…", .Save_As, ""}, {"Try again", .Save, ""}})
			back(&a, 60)
			notice_tick(&a, false)
			up := app_error_active(&a) && a.notice_id == .Save_Failed
			app_note(&a, "Copied 3 lines.")
			waiting := a.notice_id == .Save_Failed && len(a.notice_wait) == 1
			app_note(&a, "Reopened as UTF-8.")
			notice_next(&a) // closed
			next := a.notice == "Copied 3 lines." && len(a.notice_wait) == 1
			app_note(&a, "Something else.")
			replaced := a.notice == "Something else."
			qt_chk(&bad, up && waiting && next && replaced, fmt.tprintf("an Error stays past 60 s (%v); notices wait behind it (%v); its close shows the first (%v); an Info is replaced by the next (%v)", up, waiting, next, replaced))
			app_destroy(&a)
		}
		{
			// The card's seam and its action, in a real layout.
			h: Headless_Gpu
			if !headless_gpu_init(&h, 1280, 800, "questiontest") {return bad + 1}
			defer headless_gpu_destroy(&h)
			miss := 0
			why := ""
			for dpi in ([]u32{96, 120, 144, 192}) {
				mw, _ := plat.window_min_size(dpi) // the narrowest window at this DPI
				for wd in ([]i32{mw, 1280}) {
					h.window.dpi = dpi
					h.window.width = wd
					a: App
					menu_init(&a.menu)
					a.settings = settings_default()
					app_new_scratch(&a)
					d0 := app_active(&a)
					d1, _ := qt_open_dirty(&a, "notice.txt", "n\n")
					app_activate(&a, 0)
					rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a, &h.window, 0, 0, 0, true}
					active_render_ctx = &rc
					BASE_PX = f32(clamp(a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
					metrics_recompute(&rc)
					// A first sentence long enough to end a line: it is drawn semibold, so
					// its lines must have been wrapped with the semibold advances.
					{
						app_note(&a, "The quick brown fox jumps over the lazy dog and then it keeps on running along the river bank for a long time. Then it stops.")
						L2 := notice_layout_for(&a, &h.text, f32(wd), 800)
						dl2: rd.Draw_List
						rd.begin(&dl2, &h.gfx, &h.quads, &h.text)
						notice_draw(&dl2, &h.text, &a, nil, f32(wd), 800)
						tb := L2.text
						past := f32(0)
						for g in dl2.glyphs {
							if g.size.x <= 0 {continue}
							gcy := g.pos.y + g.size.y * 0.5
							if gcy >= tb.y && gcy < tb.y + tb.h && g.pos.x >= tb.x - 1 && g.pos.x < tb.x + tb.w {past = max(past, g.pos.x + g.size.x - (tb.x + tb.w))}
						}
						if len(dl2.glyphs) < 40 || L2.n_lines < 2 || past > 1 {
							miss += 1
							if why == "" {why = fmt.aprintf("%d @%d: a long semibold first sentence runs %.0f px past its column (%d glyphs, %d lines)", wd, dpi, past, len(dl2.glyphs), L2.n_lines)}
						}
					}
					// The frame without the card: what it covers is not its ink.
					Gk :: struct {pos, size, uv_min, uv_max: [2]f32}
					base_g := make(map[Gk]int, 256, context.temp_allocator)
					{
						bg := make([dynamic]plat.Text_Instance, context.temp_allocator)
						render_frame(&rc, false)
						plat.draw_capture(&bg)
						render_frame(&rc, false)
						plat.draw_capture(nil)
						for g in bg {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] += 1}
					}
					notice_error(&a, "Could not save notice.txt. Another program may have the file open; your changes are not saved.", .Save_Failed, {{"Save as…", .Save_As, ""}, {"Try again", .Save, ""}}, d1.gen)
					W, H := f32(wd), f32(800)
					L := notice_layout_for(&a, &h.text, W, H)
					glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
					render_frame(&rc, false)
					plat.draw_capture(&glyphs)
					render_frame(&rc, false)
					plat.draw_capture(nil)
					c := L.card
					inked := [2]int{}
					for g in glyphs {
						if g.size.x <= 0 {continue}
						if n, under := base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}]; under && n > 0 {base_g[Gk{g.pos, g.size, g.uv_min, g.uv_max}] = n - 1;continue}
						gx0, gy0, gx1, gy1 := g.pos.x, g.pos.y, g.pos.x + g.size.x, g.pos.y + g.size.y
						if !(gx0 < c.x + c.w && gx1 > c.x && gy0 < c.y + c.h && gy1 > c.y) {continue}
						if gx0 < c.x - 1 || gx1 > c.x + c.w + 1 || gy1 > c.y + c.h + 1 || gy0 < c.y - 1 {
							miss += 1
							if why == "" {why = fmt.aprintf("%d @%d: glyph %.0f..%.0f x %.0f..%.0f out of the card %.0f..%.0f x %.0f..%.0f", wd, dpi, gx0, gx1, gy0, gy1, c.x, c.x + c.w, c.y, c.y + c.h)}
						}
						in_act := false
						for k in 0 ..< L.n_acts {
							r := L.acts[k]
							if gx0 >= r.x - 1 && gx1 <= r.x + r.w + 1 && gy0 >= r.y - 1 && gy1 <= r.y + r.h + 1 {inked[k] += 1;in_act = true}
						}
						// The TEXT stays in its own column: a glyph that starts in it ends
						// in it. The card alone is too loose a bound -- a line wider than
						// its column runs under the actions and is still inside the card
						// (the semibold first sentence did, wrapped with regular advances).
						tb := L.text
						gcy := (gy0 + gy1) * 0.5
						if !in_act && gcy >= tb.y && gcy < tb.y + tb.h && gx0 >= tb.x - 1 && gx0 < tb.x + tb.w && gx1 > tb.x + tb.w + 1 {
							miss += 1
							if why == "" {why = fmt.aprintf("%d @%d: a text glyph ends at %.0f, past its column's %.0f", wd, dpi, gx1, tb.x + tb.w)}
						}
					}
					if L.n_acts != 2 || inked[0] == 0 || inked[1] == 0 {
						miss += 1
						if why == "" {why = fmt.aprintf("%d @%d: %d actions, inked %v", wd, dpi, L.n_acts, inked)}
					}
					footer_top := H - footer_metrics().h
					if c.y + c.h > footer_top || c.x < 0 || c.x + c.w > W {
						miss += 1
						if why == "" {why = fmt.aprintf("%d @%d: the card %.0f..%.0f is over the footer (%.0f) or off the window", wd, dpi, c.y, c.y + c.h, footer_top)}
					}
					// Its action, pressed: Save as runs, on the notice's tab, and the card goes.
					r := L.acts[0]
					h.window.mouse_x, h.window.mouse_y = i32(r.x + r.w * 0.5), i32(r.y + r.h * 0.5)
					h.window.mouse_pressed = true
					cmd, eaten := notice_press(&a, &h.window, &h.text)
					if !(eaten && cmd == .Save_As && app_active(&a) == d1 && a.notice == "") {
						miss += 1
						if why == "" {why = fmt.aprintf("%d @%d: the action press gave %v (eaten %v), active is the notice's tab %v", wd, dpi, cmd, eaten, app_active(&a) == d1)}
					}
					_ = d0
					h.window.mouse_pressed = false
					active_render_ctx = nil
					app_destroy(&a)
					free_all(context.temp_allocator)
				}
			}
			qt_chk(&bad, miss == 0, fmt.tprintf("the notice card at 4 DPIs x the narrowest window / 1280: inside the window above the footer, every glyph inside, both actions inked, Save as runs on its own tab%s%s", " -- " if why != "" else "", why))
		}
		return
	}

	// --- the review round ---------------------------

	// Press notice action k through the real layout and notice_press.
	@(private = "file")
	qt_notice_act :: proc(a: ^App, h: ^Headless_Gpu, k: int) -> (cmd: Command_Id, eaten: bool) {
		L := notice_layout_for(a, &h.text, f32(h.window.width), f32(h.window.height))
		if !L.shown || k >= L.n_acts {return .None, false}
		r := L.acts[k]
		h.window.mouse_x, h.window.mouse_y = i32(r.x + r.w * 0.5), i32(r.y + r.h * 0.5)
		h.window.mouse_pressed = true
		cmd, eaten = notice_press(a, &h.window, &h.text)
		h.window.mouse_pressed = false
		return
	}

	// R1: a notice's actions run on the tab it was posted for, or on none.
	@(private = "file")
	qt_review_notice_gen_part :: proc() -> (bad: int) {
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "questiontest") {return 1}
		defer headless_gpu_destroy(&h)
		setup :: proc(a: ^App, h: ^Headless_Gpu) -> Render_Ctx {
			menu_init(&a.menu)
			a.settings = settings_default()
			return Render_Ctx{&h.gfx, &h.text, &h.quads, a, &h.window, 0, 0, 0, true}
		}
		BAD_DIR :: "Q:\\newtpad-no-such-folder\\x\\out.txt" // the save cannot create its temp file
		{
			// (a) A's save fails; A is closed without saving; "Try again" must not
			// run on the tab that is now active.
			a: App
			rc := setup(&a, &h)
			active_render_ctx = &rc
			app_new_scratch(&a)
			b := app_active(&a)
			doc_insert_text(b, transmute([]u8)string("B text"))
			da, _ := qt_open_dirty(&a, "r1a.txt", "a\n")
			r := save_request(&a, da, BAD_DIR, nil)
			posted := r == .Failed && a.notice_id == .Save_Failed && a.notice_gen == da.gen
			close_now(&a, qt_slot(&a, da.path))
			gone := a.notice == ""
			cmd, _ := qt_notice_act(&a, &h, 1)
			qt_chk(&bad, posted && gone && cmd == .None && app_active(&a) == b, fmt.tprintf("R1a: A's save failed, A closed: its card goes with it and Try again runs nothing (posted %v, card gone %v, cmd %v)", posted, gone, cmd))
			// The second guard: a card whose tab has gone is dismissed, runs nothing.
			notice_error(&a, "Could not save x.txt. Gone.", .Save_Failed, {{"Save as…", .Save_As, ""}, {"Try again", .Save, ""}}, 987654321)
			cmd2, eaten2 := qt_notice_act(&a, &h, 1)
			qt_chk(&bad, eaten2 && cmd2 == .None && a.notice == "", fmt.tprintf("R1a: an action whose tab is gone runs nothing and the card goes (cmd %v)", cmd2))
			active_render_ctx = nil
			app_destroy(&a)
		}
		{
			// (b) A's Save as fails (showing), then B's: B waits with ITS gen, and A's
			// card still acts on A. Its one button is Save as: Save would write A's own
			// file, which nobody chose.
			a: App
			rc := setup(&a, &h)
			active_render_ctx = &rc
			da, _ := qt_open_dirty(&a, "r1b-a.txt", "a\n")
			db, _ := qt_open_dirty(&a, "r1b-b.txt", "b\n")
			save_request(&a, da, BAD_DIR, nil)
			save_request(&a, db, BAD_DIR, nil)
			showing_a := a.notice_gen == da.gen
			waiting_b := len(a.notice_wait) == 1 && a.notice_wait[0].gen == db.gen
			app_activate(&a, qt_slot(&a, db.path))
			one := a.notice_n_acts == 1
			cmd, _ := qt_notice_act(&a, &h, 0)
			on_a := one && cmd == .Save_As && app_active(&a) == da
			next_b := a.notice_id == .Save_Failed && a.notice_gen == db.gen
			qt_chk(&bad, showing_a && waiting_b && on_a && next_b, fmt.tprintf("R1b: two failed saves: A's card keeps A (%v), B waits with B's gen (%v), A's one button, Save as, runs on A (%v, cmd %v), then B's card is B's (%v)", showing_a, waiting_b, on_a, cmd, next_b))
			// B saved for real: B's card clears (notice_clear_for matches its gen).
			save_request(&a, db, db.path, nil)
			qt_chk(&bad, a.notice == "" || a.notice_id != .Save_Failed, fmt.tprintf("R1b: B saved: its waiting error is cleared (%q)", a.notice))
			active_render_ctx = nil
			app_destroy(&a)
		}
		free_all(context.temp_allocator)
		return
	}

	// R2: a path longer than any fixed buffer (over 300 UTF-8 bytes, under MAX_PATH
	// UTF-16 units) goes through Close -> Save -> a second question -> its save
	// answer, and the save lands on THAT file: no stray file, the tab closed.
	@(private = "file")
	qt_review_long_path_part :: proc() -> (bad: int) {
		fmt.println("-- R2: a long path through a chained save question --")
		Case :: enum {Lossy, Damaged}
		for c in Case {
			dir := strings.concatenate({qt_dir(), fmt.tprintf("\\long-%v", c)}, context.temp_allocator)
			plat.dir_remove_all(dir)
			plat.dir_create(dir)
			sb := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< 110 {strings.write_string(&sb, "ж")} // Cyrillic zhe: 2 bytes each
			name := strings.concatenate({strings.to_string(sb), ".txt"}, context.temp_allocator)
			p := strings.concatenate({dir, "\\", name}, context.temp_allocator)
			a: App
			w: plat.Window
			app_new_scratch(&a)
			want: string
			switch c {
			case .Lossy:
				plat.file_write_atomic(p, transmute([]u8)string("plain\n"))
				app_open_path(&a, p)
				d := a.docs[qt_slot(&a, p)]
				doc_set_encoding(d, .CP1252)
				d.cursor = d.pt.length;d.anchor = d.cursor
				doc_insert_text(d, transmute([]u8)string("a→b"))
				want = "plain\na?b"
			case .Damaged:
				plat.file_write_atomic(p, transmute([]u8)string("theirs\n"))
				app_open_path(&a, p)
				d := a.docs[qt_slot(&a, p)]
				d.cursor = d.pt.length;d.anchor = d.cursor
				doc_insert_text(d, transmute([]u8)string("EDIT"))
				d.src_damaged = true
				want = "theirs\nEDIT"
			}
			// The second question is shown inside the pump: hold it for the answer below.
			qt_hold(0)
			plat.drive_dialog_queue(.Confirm_Lossy_Encoding if c == .Lossy else .Confirm_Question, "hold", "")
			request_close_tab(&a, qt_slot(&a, p), &w)
			first := question_head(&a) != nil && question_head(&a).kind == .Close_Tab
			if !first {fmt.printfln("  FAIL R2 %v: no close question (slot %d, docs %d)", c, qt_slot(&a, p), len(a.docs));bad += 1}
			question_answer(&a, .Primary) // Save
			question_pump(&a, &w)
			q := question_head(&a)
			second := q != nil && q.kind == (.Lossy_Encoding if c == .Lossy else .Save_Damaged)
			question_answer(&a, .Other) // Save as Windows-1252 / Save over it
			question_pump(&a, &w)
			ents, _ := plat.dir_entries(dir)
			only := len(ents) == 1 && ents[0] == name
			closed := qt_slot(&a, p) < 0
			qt_chk(&bad, second && only && closed && qt_disk(p) == want, fmt.tprintf("R2 %v: a %d-byte path: the second question (%v), saved to the file itself %q, no stray file (%d entries), the tab closed (%v)", c, len(p), second, qt_disk(p), len(ents), closed))
			app_destroy(&a)
			plat.dir_remove_all(dir)
		}
		return
	}

	// R3: a question takes no keystroke meant for something else.
	@(private = "file")
	qt_review_guard_part :: proc() -> (bad: int) {
		fmt.println("-- R3: the guard on a question's input --")
		Step :: enum {
			W_Char, // Ctrl+W, then a bare 'w' at once
			W_Char_After, // a bare 'w' after the guard: W is no answer at all
			Alt_W_After, // nor is Alt+W
			O_Char_Bare, // the discard's letter without Alt, after the guard
			Alt_O_In_Guard, // Alt+O 50 ms after it opened
			Alt_O_W_Held, // Alt+O after 250 ms, W (of Ctrl+W) still down
			Alt_O_Repeat, // Alt+O on auto-repeat
			Enter_In_Guard, // Enter 50 ms after (default = Save, but not yet)
			Enter_Repeat, // Enter on auto-repeat after the guard
			Space_In_Guard,
			Click_In_Guard, // a click on Close without saving at once
			Alt_O_After, // the deliberate act: the guard passed, nothing held
			Tab_Enter_After, // Tab to it, Enter
			Click_After,
		}
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "questiontest") {return 1}
		defer headless_gpu_destroy(&h)
		for s in Step {
			a: App
			w: plat.Window
			menu_init(&a.menu)
			a.settings = settings_default()
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			app_new_scratch(&a)
			d, p := qt_open_dirty(&a, fmt.tprintf("guard%d.txt", int(s)), "body\n")
			_ = d
			qt_hold(1) // the oracle holds: only the input under test answers
			if s == .Alt_O_W_Held {plat.drive_hold_key(.W, true)} // down as Ctrl+W asks
			request_close_tab(&a, qt_slot(&a, p), &w)
			plat.drive_hold_key(.W, false)
			if s == .Alt_O_W_Held {plat.drive_hold_key(.W, true)} // and still down
			early :: proc(a: ^App) {a.question.opened_at._nsec -= i64(50 * time.Millisecond)}
			click :: proc(a: ^App, h: ^Headless_Gpu, k: int) {
				L, _ := question_layout_for(a, &h.text, f32(h.window.width), f32(h.window.height))
				r := L.buttons[k]
				h.window.mouse_x, h.window.mouse_y = i32(r.x + r.w * 0.5), i32(r.y + r.h * 0.5)
				h.window.mouse_pressed = true
				question_mouse(a, &h.window, &h.text)
				h.window.mouse_pressed = false
			}
			want_closed := false
			switch s {
			case .W_Char:
				question_char(&a, 'w')
			case .W_Char_After:
				qt_settle(&a)
				question_char(&a, 'w')
			case .Alt_W_After:
				qt_settle(&a)
				question_char(&a, 'w', alt = true)
			case .O_Char_Bare:
				qt_settle(&a)
				question_char(&a, 'o')
			case .Alt_O_In_Guard:
				early(&a)
				question_char(&a, 'o', alt = true)
			case .Alt_O_W_Held:
				qt_settle(&a)
				question_char(&a, 'o', alt = true)
			case .Alt_O_Repeat:
				qt_settle(&a)
				question_char(&a, 'o', alt = true, repeat = true)
			case .Enter_In_Guard:
				early(&a)
				question_key(&a, plat.Key_Event{key = .Enter})
			case .Enter_Repeat:
				qt_settle(&a)
				question_key(&a, plat.Key_Event{key = .Enter}, repeat = true)
			case .Space_In_Guard:
				early(&a)
				question_char(&a, ' ')
			case .Click_In_Guard:
				early(&a)
				click(&a, &h, 1)
			case .Alt_O_After:
				qt_settle(&a)
				question_char(&a, 'o', alt = true)
				want_closed = true
			case .Tab_Enter_After:
				qt_settle(&a)
				question_key(&a, plat.Key_Event{key = .Tab})
				question_key(&a, plat.Key_Event{key = .Enter})
				want_closed = true
			case .Click_After:
				qt_settle(&a)
				click(&a, &h, 1)
				want_closed = true
			}
			question_pump(&a, &w)
			plat.drive_hold_key(.W, false)
			closed := qt_slot(&a, p) < 0
			open_q := question_active(&a)
			ok := closed == want_closed && (closed || open_q) && qt_disk(p) == "body\n"
			qt_chk(&bad, ok, fmt.tprintf("R3 %v: %s (closed %v, question up %v, disk %q)", s, "discarded, by a deliberate act" if want_closed else "still open, nothing answered", closed, open_q, qt_disk(p)))
			active_render_ctx = nil
			app_destroy(&a)
		}
		// No destructive letter is the letter of a chord that summons its question.
		clash := ""
		for kind in ([]Question_Kind{.Close_Tab, .Reload, .Reopen_Encoding, .Lossy_Encoding, .Save_Damaged, .Save_Changed}) {
			a: App
			app_new_scratch(&a)
			q := Question{kind = kind, gen = app_active(&a).gen}
			v := question_view(&a, &q)
			for k in 0 ..< v.n {
				if v.destructive[k] && (v.keys[k] == 'w' || v.keys[k] == 's') {clash = fmt.tprintf("%v %q has %c", kind, v.labels[k], v.keys[k])}
			}
			app_destroy(&a)
		}
		qt_chk(&bad, clash == "", fmt.tprintf("R3: no destructive choice answers to W or S (the chords that summon them) %s", clash))
		free_all(context.temp_allocator)
		return
	}

	// R4: each question shows over its own tab.
	@(private = "file")
	qt_review_target_tab_part :: proc() -> (bad: int) {
		fmt.println("-- R4: Close Other Tabs with three edited untitled tabs --")
		a: App
		w: plat.Window
		app_new_scratch(&a)
		keep := app_active(&a)
		gens: [3]u64
		for k in 0 ..< 3 {
			app_new_scratch(&a)
			d := app_active(&a)
			doc_insert_text(d, transmute([]u8)fmt.tprintf("untitled text %d", k))
			gens[k] = d.gen
		}
		app_activate(&a, 0)
		// What .Tab_Close_Others does for the tab kept (commands.odin).
		qt_hold(3)
		for i := len(a.docs) - 1; i >= 0; i -= 1 {
			if a.docs[i] == nil || a.docs[i] == keep {continue}
			request_close_tab(&a, i, &w)
		}
		seen := 0
		wrong := ""
		for question_active(&a) {
			q := question_head(&a)
			ad := app_active(&a)
			if ad == nil || ad.gen != q.gen {
				if wrong == "" {wrong = fmt.tprintf("question for gen %d shown over gen %d", q.gen, ad.gen if ad != nil else 0)}
			}
			seen += 1
			qt_settle(&a)
			question_key(&a, plat.Key_Event{key = .Escape})
			question_pump(&a, &w)
			if seen > 5 {break}
		}
		qt_chk(&bad, seen == 3 && wrong == "", fmt.tprintf("R4: each of the 3 questions shows over its own tab (%d shown) %s", seen, wrong))
		app_destroy(&a)
		return
	}

	// R7: a full waiting queue never loses an Error.
	@(private = "file")
	qt_review_notice_evict_part :: proc() -> (bad: int) {
		fmt.println("-- R7: the waiting queue, full --")
		errs :: proc(a: ^App) -> (n: int) {
			for w in a.notice_wait {if w.kind == .Error {n += 1}}
			return
		}
		{
			// One Info among seven Errors waiting: a ninth notice evicts the Info.
			a: App // (an Error about a save is never folded: firstminutestest)
			notice_error(&a, "E0 showing.", .Open_Failed)
			// The Info sits mid-queue, so dropping the oldest would drop an Error.
			for k in 0 ..< NOTICE_WAIT_MAX - 1 {
				if k == 3 {app_note(&a, "Info waiting.")}
				notice_error(&a, fmt.tprintf("E%d.", k + 1), .Open_Failed)
			}
			full := len(a.notice_wait) == NOTICE_WAIT_MAX && errs(&a) == NOTICE_WAIT_MAX - 1
			notice_error(&a, "E9.", .Open_Failed)
			kept := errs(&a) == NOTICE_WAIT_MAX && a.notice_wait[0].text == "E1." && a.notice_wait[NOTICE_WAIT_MAX - 1].text == "E9."
			qt_chk(&bad, full && kept, fmt.tprintf("R7: full with one Info: an Error arriving evicts the Info, every Error stays (%d Errors waiting, first %q)", errs(&a), a.notice_wait[0].text))
			app_destroy(&a)
		}
		{
			// Full of Errors: an Info is dropped; more Errors fold into one slot.
			a: App
			notice_error(&a, "E0 showing.", .Open_Failed)
			for k in 0 ..< NOTICE_WAIT_MAX {notice_error(&a, fmt.tprintf("E%d.", k + 1), .Open_Failed)}
			app_note(&a, "Info arriving.")
			info_dropped := errs(&a) == NOTICE_WAIT_MAX && a.notice_wait[0].text == "E1."
			notice_error(&a, "E9.", .Open_Failed)
			notice_error(&a, "E10.", .Open_Failed)
			last := a.notice_wait[NOTICE_WAIT_MAX - 1]
			folded := len(a.notice_wait) == NOTICE_WAIT_MAX && a.notice_wait[0].text == "E1." && last.id == .More_Errors && last.text == "And 3 more errors."
			qt_chk(&bad, info_dropped && folded, fmt.tprintf("R7: full of Errors: an Info is dropped (%v), the first Error stays, later ones fold into %q", info_dropped, last.text))
			app_destroy(&a)
		}
		return
	}

	// R8: Replace in All Tabs replaces exactly what was confirmed.
	@(private = "file")
	qt_review_replace_set_part :: proc() -> (bad: int) {
		fmt.println("-- R8: Replace in All Tabs: the confirmed set --")
		mk :: proc(a: ^App, s: string) -> ^Document {
			d := new(Document)
			d^ = doc_from_content(transmute([]u8)strings.clone(s), "", .UTF8)
			app_add(a, d)
			return d
		}
		setup :: proc(a: ^App) -> (da, db: ^Document) {
			da = mk(a, "ERROR one\nok\n")
			db = mk(a, "ERROR two ERROR\n")
			app_activate(a, 0)
			a.find_all = true
			find_open(da, true, true)
			clear(&da.find.query)
			for r in "ERROR" {find_input_rune(da, r)}
			append(&da.find.replace, ..transmute([]u8)string("FAULT"))
			for _ in 0 ..< 10_000 {
				find_merge(da)
				find_all_tick(a)
				if !find_all_running(a) && find_settled(da) {break}
				time.sleep(time.Millisecond)
			}
			return
		}
		{
			// A counted tab changes between the ask and the answer: asked again.
			a: App
			w: plat.Window
			t: plat.Text
			da, db := setup(&a)
			qt_hold(0)
			plat.drive_dialog_queue(.Confirm_Question, "hold", "")
			command_dispatch(.Find_Replace_All, {}, &a, &w, &t, 10)
			asked := question_head(&a) != nil && question_head(&a).kind == .Replace_Tabs
			// Behind the question: the other tab grows (a tail append, a reload).
			db.cursor = db.pt.length;db.anchor = db.cursor
			doc_insert_text(db, transmute([]u8)string("ERROR three\n"))
			question_answer(&a, .Primary)
			question_pump(&a, &w)
			for i := 0; i < 2000 && question_head(&a) == nil; i += 1 { // once it is counted again
				find_merge(da)
				find_all_tick(&a)
				time.sleep(time.Millisecond)
			}
			q := question_head(&a)
			reasked := q != nil && q.kind == .Replace_Tabs
			untouched := !strings.contains(doc_debug_string(da), "FAULT") && !strings.contains(doc_debug_string(db), "FAULT")
			qt_chk(&bad, asked && reasked && untouched, fmt.tprintf("R8: a counted tab changed under the question: nothing replaced, asked again (%v; %q)", reasked, doc_debug_string(db)))
			app_destroy(&a)
		}
		{
			// A tab that appears after the ask is not in what was confirmed.
			a: App
			w: plat.Window
			t: plat.Text
			da, db := setup(&a)
			qt_hold(0)
			command_dispatch(.Find_Replace_All, {}, &a, &w, &t, 10)
			dc := mk(&a, "ERROR late\n")
			app_activate(&a, 0)
			question_answer(&a, .Primary)
			question_pump(&a, &w)
			ok := strings.contains(doc_debug_string(da), "FAULT") && !strings.contains(doc_debug_string(db), "ERROR") && doc_debug_string(dc) == "ERROR late\n"
			qt_chk(&bad, ok, fmt.tprintf("R8: the two confirmed tabs replaced; a tab opened behind the question left alone (%q / %q / %q)", doc_debug_string(da), doc_debug_string(db), doc_debug_string(dc)))
			app_destroy(&a)
		}
		return
	}

	// A tab drag in progress when a question opens (review round, "not checked:
	// tear-off with a question up"): the dialog takes the mouse, so the strip
	// would see the button up and tear a tab dragged past the edge off. Checked on
	// the flags, not through frame_tab_strip: tab_detach starts a real process.
	@(private = "file")
	qt_review_tab_drag_part :: proc() -> (bad: int) {
		fmt.println("-- review: a tab drag ends when a question opens --")
		a: App
		w: plat.Window
		app_new_scratch(&a)
		d, p := qt_open_dirty(&a, "drag.txt", "d\n")
		_ = d
		app_activate(&a, qt_slot(&a, p))
		a.tab_drag = true
		a.tab_drag_moved = true
		qt_hold(1)
		request_close_tab(&a, a.active, &w)
		question_pump(&a, &w)
		qt_chk(&bad, question_active(&a) && !a.tab_drag && !a.tab_drag_moved,
			fmt.tprintf("a moved tab drag, then Ctrl+W: the question shows (%v) and the drag is over (drag %v, moved %v) -- no tear-off on the next frame", question_active(&a), a.tab_drag, a.tab_drag_moved))
		app_destroy(&a)
		return
	}

	// Resize, DPI change and minimize WITH the question up (review round, "not
	// checked"). The layout is a function of the window's size and scale each frame,
	// so the question laid out at one size must be clickable where it is drawn at
	// the next, and a minimized (0 x 0) window must neither answer nor fault.
	@(private = "file")
	qt_review_resize_part :: proc() -> (bad: int) {
		fmt.println("-- review: resize / DPI change / minimize with a question up --")
		g_theme = theme_dark()
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "questiontest") {return 1}
		defer headless_gpu_destroy(&h)
		h.window.dpi = 96
		a: App
		menu_init(&a.menu)
		a.settings = settings_default()
		app_new_scratch(&a)
		_, p := qt_open_dirty(&a, "resize.txt", "x\n")
		app_activate(&a, qt_slot(&a, p))
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		BASE_PX = f32(clamp(a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		qt_hold(0)
		request_close_tab(&a, qt_slot(&a, p), &h.window)
		render_frame(&rc, false)
		qt_settle(&a)
		press :: proc(a: ^App, h: ^Headless_Gpu, x, y: f32) -> Question_Answer {
			a.question.answer = .None
			h.window.mouse_x, h.window.mouse_y = i32(x), i32(y)
			h.window.mouse_pressed = true
			question_mouse(a, &h.window, &h.text)
			got := a.question.answer
			a.question.answer = .None
			return got
		}
		// Each step: the window changes under the open question, one frame is drawn,
		// and a press at the center of each button as NOW laid out answers it.
		Step :: struct {w, h: i32, dpi: u32, what: string}
		mw, mh := plat.window_min_size(192)
		for s in ([]Step{{1280, 800, 96, "as opened"}, {700, 500, 96, "resized smaller"}, {mw, mh, 192, "moved to a 200% monitor at its minimum"}, {1920, 1080, 144, "maximized at 150%"}}) {
			h.window.width, h.window.height, h.window.dpi = s.w, s.h, s.dpi
			plat.gfx_resize(&h.gfx, s.w, s.h)
			metrics_recompute(&rc)
			render_frame(&rc, false)
			L, v := question_layout_for(&a, &h.text, f32(s.w), f32(s.h))
			wrong := 0
			for k in 0 ..< L.n {
				r := L.buttons[k]
				if press(&a, &h, r.x + r.w * 0.5, r.y + r.h * 0.5) != v.answers[k] {wrong += 1}
			}
			c := L.card
			qt_chk(&bad, L.shown && wrong == 0 && c.x >= 0 && c.y >= 0 && c.x + c.w <= f32(s.w) && c.y + c.h <= f32(s.h) && question_active(&a),
				fmt.tprintf("%-40s %dx%d @%d%%: card inside, %d of %d buttons answer where drawn", s.what, s.w, s.h, s.dpi * 100 / 96, L.n - wrong, L.n))
		}
		// Minimized: WM_SIZE 0 x 0. on_resize returns before drawing; the frame
		// loop still runs input. A press must answer nothing and nothing faults.
		h.window.width, h.window.height = 0, 0
		got := press(&a, &h, 0, 0)
		L0, _ := question_layout_for(&a, &h.text, 0, 0)
		_ = L0
		qt_chk(&bad, got == .None && question_active(&a), fmt.tprintf("minimized (0 x 0): a press answers nothing (%v), the question stays", got))
		// Restored: the question is still there and still answers.
		h.window.width, h.window.height, h.window.dpi = 1280, 800, 96
		plat.gfx_resize(&h.gfx, 1280, 800)
		metrics_recompute(&rc)
		render_frame(&rc, false)
		L, v := question_layout_for(&a, &h.text, 1280, 800)
		r := L.buttons[L.n - 1]
		got = press(&a, &h, r.x + r.w * 0.5, r.y + r.h * 0.5)
		qt_chk(&bad, got == v.answers[L.n - 1], fmt.tprintf("restored: the last button answers %v (want %v)", got, v.answers[L.n - 1]))
		active_render_ctx = nil
		app_destroy(&a)
		return
	}

	// R9 (measurement, no verdict): what one session snapshot costs the main thread
	// with one dirty buffer of each size -- the number SESSION_SNAPSHOT_MAX_S is
	// chosen against (main.odin).
	@(private = "file")
	qt_review_session_cost_part :: proc() -> (bad: int) {
		fmt.println("-- R9: session_save cost, one dirty buffer --")
		for mb in ([]int{1, 16, 64, 128}) {
			a: App
			app_new_scratch(&a)
			d := app_active(&a)
			line := "the quick brown fox jumps over the lazy dog 0123456789\n"
			buf := make([]u8, mb * 1024 * 1024)
			for i in 0 ..< len(buf) {buf[i] = line[i % len(line)]}
			doc_insert_text(d, buf)
			delete(buf)
			best := max(f64)
			for _ in 0 ..< 3 {
				t0 := time.tick_now()
				session_save(&a, false)
				best = min(best, time.duration_milliseconds(time.tick_since(t0)))
				free_all(context.temp_allocator)
			}
			fmt.printfln("  info %4d MB dirty: session_save %.1f ms (best of 3)", mb, best)
			app_destroy(&a)
		}
		return
	}

	@(private = "file")
	_qt_unused :: proc() {_ = base.Encoding.UTF8}
}
