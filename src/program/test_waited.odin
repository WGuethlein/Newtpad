#+build-project-name !product
// Layer: program -- `waitedtest`: files that another program waits for (waited.odin).
//
// THE TRUTH IS WHAT THE CALLER IS TOLD, AND WHEN, beside the bytes on the disk at that
// moment. This process is both sides: it makes the events as a waiting process does
// (plat.wait_ask_begin) and gives the request to the window's queue procedure. Real
// processes, real Git and a real end of the window are in tools/drive/waittest.py.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	wt_bad: int
	@(private = "file")
	wt_chk :: proc(ok: bool, label: string) {
		if !ok {wt_bad += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// A window without a window, and a folder and a store of its own.
	@(private = "file")
	Wt :: struct {
		a:     ^App,
		w:     ^plat.Window,
		dir:   string,
		asks:  [dynamic]plat.Wait_Ask,
	}
	@(private = "file")
	wt_n: int
	@(private = "file")
	wt_root: string

	@(private = "file")
	wt_begin :: proc(name: string) -> (s: Wt) {
		wt_n += 1
		s.dir = fmt.aprintf("%s\\%d-%s", wt_root, wt_n, name)
		plat.dir_create(s.dir)
		store := fmt.tprintf("%s\\store", s.dir)
		plat.dir_create(store)
		os.set_env("NEWTPAD_SESSION_DIR", store)
		recent_reset()
		s.a, s.w = new(App), new(plat.Window)
		menu_init(&s.a.menu)
		s.a.settings = settings_default()
		s.a.settings.restore_session = true
		app_new_scratch(s.a)
		plat.drive_dialog_clear()
		for _ in 0 ..< 40 {plat.drive_dialog_queue(.Confirm_Discard, "hold", "")}
		return
	}

	@(private = "file")
	wt_end :: proc(s: ^Wt) {
		for &k in s.asks {plat.wait_ask_end(&k)}
		if s.a != nil {
			question_drop_all(s.a)
			app_destroy(s.a)
		}
		save_runs_settle_for_test()
		save_slow_ms_per_mb = 0
		free_all(context.temp_allocator)
	}

	@(private = "file")
	wt_file :: proc(s: Wt, name, body: string) -> string {
		p := fmt.aprintf("%s\\%s", s.dir, name)
		_ = os.write_entire_file(p, transmute([]u8)body)
		return p
	}

	@(private = "file")
	wt_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// A caller asks for these files, as a second process does. Its number in s.asks.
	@(private = "file")
	wt_ask :: proc(s: ^Wt, files: ..string, git := true) -> int {
		k, ok := plat.wait_ask_begin()
		assert(ok)
		k.token = strings.clone(k.token)
		append(&s.asks, k)
		tail := strings.concatenate({"git" if git else "", "\n", strings.join(files, "\n", context.temp_allocator)}, context.temp_allocator)
		app_consume_open_requests(s.a, {wait_payload(k.token, plat.process_id(), tail)})
		return len(s.asks) - 1
	}

	// "" while the caller waits.
	@(private = "file")
	wt_told :: proc(s: Wt, i := 0) -> string {
		a, told := plat.wait_told(&s.asks[i])
		return fmt.tprintf("%v", a) if told else ""
	}

	@(private = "file")
	wt_type :: proc(d: ^Document, text: string) {
		d.cursor = 0
		d.anchor = 0
		doc_insert_text(d, transmute([]u8)text)
	}

	@(private = "file")
	wt_frame :: proc(s: Wt) -> (closed: bool) {
		question_pump(s.a, s.w)
		if save_run_work() {save_run_frame(s.a, s.w)}
		window_close_settle(s.a, s.w, true)
		return s.w.should_close && !window_close_request(s.a, s.w, true, true)
	}

	@(private = "file")
	wt_answer :: proc(s: Wt, r: Question_Answer) -> bool {
		question_answer(s.a, r)
		return wt_frame(s)
	}

	@(private = "file")
	wt_said :: proc(a: ^App) -> string {
		q := question_head(a)
		if q == nil {return "<none>"}
		v := question_view(a, q)
		return fmt.tprintf("%s | %s | %d", v.title, v.body, len(a.question.queue))
	}

	@(private = "file")
	wt_tab :: proc(a: ^App, p: string) -> ^Document {
		for d in a.docs {if d != nil && d.path == p {return d}}
		return nil
	}

	@(private = "file")
	wt_slot :: proc(a: ^App, d: ^Document) -> int {
		for x, i in a.docs {if x == d && d != nil {return i}}
		return -1
	}

	@(private = "file")
	wt_close :: proc(s: Wt, d: ^Document) {request_close_tab(s.a, wt_slot(s.a, d), s.w)}

	@(private = "file")
	wt_session :: proc(s: Wt) -> string {return wt_disk(fmt.tprintf("%s\\store\\session.txt", s.dir))}

	waited_test :: proc() -> int {
		fmt.println("waitedtest:")
		home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		home = strings.clone(home)
		wt_root = fmt.aprintf("%s\\waited-%d", home, os.get_pid())
		plat.dir_create(wt_root)
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		if !plat.drive_enable(fmt.tprintf("waited-%d", plat.drive_pid()), true) {
			wt_chk(false, "drive_enable")
			return wt_bad
		}
		plat.thread_main_for_test()
		wt_answer_part()
		wt_slow_part()
		wt_elsewhere_part()
		wt_many_part()
		wt_open_part()
		wt_view_part()
		wt_window_part()
		wt_store_part()
		wt_read_part()
		wt_row_part()
		return wt_bad
	}

	// --- 1. what the caller is told ---------------------------------------------------------
	@(private = "file")
	wt_answer_part :: proc() {
		fmt.println("-- 1. what the caller is told, and when --")
		{
			s := wt_begin("saved")
			defer wt_end(&s)
			p := wt_file(s, "COMMIT_EDITMSG", "\n# Lines with '#' go.\n# On branch main\n")
			wt_ask(&s, p)
			d := app_active(s.a)
			wt_chk(d != nil && d.path == p && d.waited == 1 && wt_told(s) == "", "the file is the tab in front, and the caller waits")
			wt_type(d, "A message\n")
			save_request(s.a, d, p, s.w)
			wt_frame(s)
			wt_chk(wt_disk(p) == "A message\n\n# Lines with '#' go.\n# On branch main\n" && wt_told(s) == "", "Ctrl+S writes the file, with its LF line ends, and the caller still waits")
			wt_close(s, d)
			wt_chk(wt_told(s) == "Done" && wt_tab(s.a, p) == nil && len(s.a.waits) == 0, "the tab closes: done")
		}
		{
			s := wt_begin("unchanged")
			defer wt_end(&s)
			p := wt_file(s, "MERGE_MSG", "Merge branch 'x'\n")
			wt_ask(&s, p)
			wt_close(s, app_active(s.a))
			wt_chk(wt_told(s) == "Done", "closed as it was: done")
		}
		{
			s := wt_begin("thrown")
			defer wt_end(&s)
			p := wt_file(s, "COMMIT_EDITMSG", "old\n")
			wt_ask(&s, p)
			d := app_active(s.a)
			wt_type(d, "new ")
			wt_close(s, d)
			wt_chk(wt_said(s.a) == "Save changes to COMMIT_EDITMSG? | Git is waiting for this file. If you close it without saving, your changes are lost and Git stops. | 1" && wt_told(s) == "", fmt.tprintf("closed with changes: the question says who waits (%s)", wt_said(s.a)))
			wt_answer(s, .Cancel)
			wt_chk(wt_told(s) == "" && wt_tab(s.a, p) != nil, "Cancel: the caller waits")
			wt_close(s, d)
			wt_answer(s, .Other)
			wt_chk(wt_told(s) == "Not_Saved" && wt_disk(p) == "old\n", "Close without saving: not saved, and the file is as it was")
		}
		{
			s := wt_begin("question-save")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p, git = false)
			d := app_active(s.a)
			wt_type(d, "new ")
			wt_close(s, d)
			wt_chk(strings.contains(wt_said(s.a), "Another program is waiting for this file."), "another program than Git is not called Git")
			wt_answer(s, .Primary)
			wt_chk(wt_told(s) == "Done" && wt_disk(p) == "new old\n", "Save in the question: written, then done")
		}
		{
			s := wt_begin("button")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			d := app_active(s.a)
			wt_type(d, "new ")
			wait_save_close(s.a, d, s.w)
			wt_chk(wt_told(s) == "Done" && wt_disk(p) == "new old\n" && !question_active(s.a), "Save and close: written, then done, with no question")
		}
		{
			s := wt_begin("readonly")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			d := app_active(s.a)
			wt_type(d, "new ")
			save_write_fault = 112
			wait_save_close(s.a, d, s.w)
			wt_frame(s)
			wt_chk(wt_told(s) == "" && wt_tab(s.a, p) == d && d.modified && app_error_active(s.a), "a save that fails: the tab stays, the card says it, the caller waits")
			save_write_fault = 0
			wait_save_close(s.a, d, s.w)
			wt_chk(wt_told(s) == "Done" && wt_disk(p) == "new old\n", "...and the next one goes through")
		}
		{
			s := wt_begin("under")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			time.sleep(20 * time.Millisecond)
			_ = os.write_entire_file(p, transmute([]u8)string("another program\n"))
			wt_close(s, app_active(s.a))
			wt_chk(wt_told(s) == "Not_Saved", "another program wrote the file in the last second: not done, for the caller would take that text")
			wt_chk(s.a.notice == "Git stopped, because another program changed x.txt right before you closed it.", fmt.tprintf("...and a card says so (%s)", s.a.notice))
		}
		{
			s := wt_begin("gone-way")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			app_close(s.a, wt_slot(s.a, app_active(s.a)))
			wt_frame(s)
			wt_chk(wt_told(s) == "Not_Saved", "a tab that went with nobody asked: not done")
		}
	}

	// --- 2. a save that takes long ----------------------------------------------------------
	@(private = "file")
	wt_slow_part :: proc() {
		fmt.println("-- 2. a save that goes on beside the window --")
		g_save_wait_ms = 1
		defer g_save_wait_ms = 0
		for how in ([]string{"button", "Ctrl+S, Ctrl+W", "window"}) {
			s := wt_begin("slow")
			defer wt_end(&s)
			p := wt_file(s, "big.txt", strings.repeat("a line of text\n", 200_000, context.temp_allocator))
			wt_ask(&s, p)
			d := app_active(s.a)
			wt_type(d, "FIRST ")
			save_slow_ms_per_mb = 60
			switch how {
			case "button":
				wait_save_close(s.a, d, s.w)
			case "Ctrl+S, Ctrl+W":
				save_request(s.a, d, p, s.w)
				wt_close(s, d)
			case "window":
				save_request(s.a, d, p, s.w)
				s.w.should_close = true
				wt_frame(s)
			}
			ran := save_run_of(d) != nil
			closed := false
			for t := time.tick_now(); wt_told(s) == "" && time.duration_seconds(time.tick_since(t)) < 10; {
				closed = wt_frame(s) || closed
				time.sleep(time.Millisecond)
			}
			wt_chk(ran && wt_told(s) == "Done" && strings.has_prefix(wt_disk(p), "FIRST ") && closed == (how == "window"), fmt.tprintf("%s: the caller is told when the file has landed, not when the save began", how))
		}
	}

	// --- 3. saved as another file ------------------------------------------------------------
	@(private = "file")
	wt_elsewhere_part :: proc() {
		fmt.println("-- 3. Save as under another name --")
		s := wt_begin("elsewhere")
		defer wt_end(&s)
		p := wt_file(s, "COMMIT_EDITMSG", "old\n")
		q := fmt.aprintf("%s\\notes.txt", s.dir)
		wt_ask(&s, p)
		d := app_active(s.a)
		wt_type(d, "new ")
		save_request(s.a, d, q, s.w)
		wt_chk(d.path == q && wt_told(s) == "" && d.waited == 1, "the caller still waits")
		wt_close(s, d)
		wt_chk(wt_told(s) == "Not_Saved" && wt_disk(p) == "old\n", "closed: not saved, for the caller's file has the old text")
		wt_chk(strings.contains(s.a.notice, "Git did not get this text") && strings.contains(s.a.notice, "COMMIT_EDITMSG"), fmt.tprintf("...and a card says so (%s)", s.a.notice))
		wt_ask(&s, p)
		d = app_active(s.a)
		wt_type(d, "newer ")
		save_request(s.a, d, q, s.w)
		wait_save_close(s.a, d, s.w)
		wt_frame(s)
		wt_chk(wt_told(s, 1) == "Done" && wt_disk(p) == "newer old\n" && wt_disk(q) == "newer old\n", "Save and close gives the text to the caller's file all the same")
	}

	// --- 4. more than one ----------------------------------------------------------------------
	@(private = "file")
	wt_many_part :: proc() {
		fmt.println("-- 4. several files, several callers --")
		{
			s := wt_begin("three")
			defer wt_end(&s)
			p, q, r := wt_file(s, "1.txt", "1\n"), wt_file(s, "2.txt", "2\n"), wt_file(s, "3.txt", "3\n")
			wt_ask(&s, p, q, r)
			wt_chk(app_active(s.a).path == p, "three files: the first is in front")
			wt_close(s, wt_tab(s.a, q))
			wt_close(s, wt_tab(s.a, p))
			wt_chk(wt_told(s) == "", "two closed: the caller waits")
			wt_close(s, wt_tab(s.a, r))
			wt_chk(wt_told(s) == "Done", "all closed: done")
		}
		{
			s := wt_begin("one-thrown")
			defer wt_end(&s)
			p, q := wt_file(s, "1.txt", "1\n"), wt_file(s, "2.txt", "2\n")
			wt_ask(&s, p, q)
			wt_type(wt_tab(s.a, p), "x")
			wt_close(s, wt_tab(s.a, p))
			wt_answer(s, .Other)
			wt_close(s, wt_tab(s.a, q))
			wt_chk(wt_told(s) == "Not_Saved", "one of two thrown away: not saved")
		}
		{
			s := wt_begin("missing")
			defer wt_end(&s)
			p := wt_file(s, "1.txt", "1\n")
			gone := fmt.tprintf("%s\\no such file.txt", s.dir)
			wt_ask(&s, gone, p)
			wt_chk(wt_told(s) == "" && len(s.a.open_failed) == 1, "one of two cannot be opened: the window says so, and the caller waits for the other")
			wt_close(s, wt_tab(s.a, p))
			wt_chk(wt_told(s) == "Not_Opened", "...and then hears it")
			wt_ask(&s, gone)
			wt_ask(&s, s.dir)
			wt_chk(wt_told(s, 1) == "Not_Opened" && wt_told(s, 2) == "Not_Opened", "no file at all, or a folder: at once")
		}
		{
			s := wt_begin("two-callers")
			defer wt_end(&s)
			p := wt_file(s, "1.txt", "1\n")
			wt_ask(&s, p, p)
			wt_ask(&s, strings.to_upper(p, context.temp_allocator))
			d := app_active(s.a)
			wt_chk(app_live_count(s.a) == 2 && d.waited == 3, fmt.tprintf("the same file twice, and by a second caller in other letters: one tab (%d tabs)", app_live_count(s.a)))
			wt_type(d, "x")
			wait_save_close(s.a, d, s.w)
			wt_chk(wt_told(s, 0) == "Done" && wt_told(s, 1) == "Done", "...and both go on when it closes")
		}
		{
			s := wt_begin("others")
			defer wt_end(&s)
			keep, p, q := wt_file(s, "keep.txt", "k\n"), wt_file(s, "1.txt", "1\n"), wt_file(s, "2.txt", "2\n")
			app_open_path(s.a, keep)
			wt_ask(&s, p)
			wt_ask(&s, q)
			wt_type(wt_tab(s.a, q), "x")
			for i := len(s.a.docs) - 1; i >= 0; i -= 1 {if s.a.docs[i] != nil && s.a.docs[i].path != keep {request_close_tab(s.a, i, s.w)}} // Close others
			wt_chk(wt_told(s, 0) == "Done" && wt_told(s, 1) == "" && question_active(s.a), "Close others: the clean one is done, the other one asks")
		}
	}

	// --- 5. a file that is open already ----------------------------------------------------------
	@(private = "file")
	wt_open_part :: proc() {
		fmt.println("-- 5. a file that is open already --")
		{
			s := wt_begin("stale")
			defer wt_end(&s)
			p := wt_file(s, "COMMIT_EDITMSG", "last week\n")
			app_open_path(s.a, p)
			d := app_active(s.a)
			time.sleep(20 * time.Millisecond)
			_ = os.write_entire_file(p, transmute([]u8)string("today, by Git\n"))
			wt_ask(&s, p)
			wt_chk(app_active(s.a) == d && so_text(d) == "today, by Git\n" && d.waited == 1, "its tab is used, and shows the file as it is now, not the text of before")
			wt_close(s, d)
			wt_chk(wt_told(s) == "Done" && len(s.a.closed) == 1, "...and it is an ordinary closed tab, for it was one")
		}
		{
			s := wt_begin("dirty")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			app_open_path(s.a, p)
			d := app_active(s.a)
			wt_type(d, "mine ")
			time.sleep(20 * time.Millisecond)
			_ = os.write_entire_file(p, transmute([]u8)string("today, by Git\n"))
			wt_ask(&s, p)
			wt_chk(strings.has_prefix(wt_said(s.a), "Reload x.txt from disk?"), fmt.tprintf("with unsaved text, and a newer file: the question comes first (%s)", wt_said(s.a)))
			wt_answer(s, .Primary)
			wt_chk(so_text(d) == "today, by Git\n" && d.waited == 1, "...Reload: the new text, and the caller waits")
		}
		{
			s := wt_begin("same")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			app_open_path(s.a, p)
			d := app_active(s.a)
			wt_type(d, "mine ")
			wt_ask(&s, p)
			wt_chk(!question_active(s.a) && so_text(d) == "mine old\n", "with unsaved text, and the same file: nothing is asked")
		}
	}

	// --- 6. the window closes ----------------------------------------------------------------------
	@(private = "file")
	wt_view_part :: proc() {
		s := wt_begin("view")
		defer wt_end(&s)
		s.a.settings.md_default, s.a.settings.table_default = .Preview, true
		wt_ask(&s, wt_file(s, "PULL_REQUEST.md", "# Title\n"), wt_file(s, "t.csv", "a,b\n1,2\n"))
		n := 0
		for d in s.a.docs {if d != nil && d.waited > 0 && d.md_mode == .Off && !d.table {n += 1}}
		wt_chk(n == 2, "it opens as text to write in, also when the person reads such files in another view")
	}

	@(private = "file")
	wt_window_part :: proc() {
		fmt.println("-- 6. the window closes --")
		for how in ([]Question_Answer{.Primary, .Other, .Cancel}) {
			s := wt_begin("window")
			defer wt_end(&s)
			other, p := wt_file(s, "other.txt", "o\n"), wt_file(s, "COMMIT_EDITMSG", "old\n")
			app_open_path(s.a, other)
			wt_type(app_active(s.a), "kept ")
			wt_ask(&s, p)
			wt_type(app_active(s.a), "new ")
			s.w.should_close = true
			gone := wt_frame(s)
			wt_chk(!gone && wt_said(s.a) == "Save changes to COMMIT_EDITMSG? | Git is waiting for this file. If you close it without saving, your changes are lost and Git stops. | 1" && wt_told(s) == "", "one question, about the waited file and not about the other unsaved one")
			gone = wt_answer(s, how)
			switch how {
			case .Primary:
				wt_chk(gone && wt_told(s) == "Done" && wt_disk(p) == "new old\n", "Save: written, done, and the window goes")
			case .Other:
				wt_chk(gone && wt_told(s) == "Not_Saved" && wt_disk(p) == "old\n", "Close without saving: not saved, and the window goes")
			case .Cancel:
				wt_chk(!gone && !s.w.should_close && wt_told(s) == "" && wt_tab(s.a, p) != nil && so_text(wt_tab(s.a, p)) == "new old\n", "Cancel: the window, the tab and the wait stay")
				continue
			case .None:
			}
			session_save(s.a, true)
			txt := wt_session(s)
			wt_chk(!strings.contains(txt, "COMMIT_EDITMSG") && strings.contains(txt, "other.txt"), "...the next start has the other tab and not the waited one")
		}
		// A tab that was open before anybody waited.
		for how in ([]string{"clean", "Save", "Close without saving"}) {
			s := wt_begin("window-own")
			defer wt_end(&s)
			p, other := wt_file(s, "notes.txt", "old\n"), wt_file(s, "other.txt", "o\n")
			app_open_path(s.a, p)
			app_open_path(s.a, other)
			wt_ask(&s, p)
			if how != "clean" {wt_type(app_active(s.a), "new ")}
			s.w.should_close = true
			gone := wt_frame(s)
			if how != "clean" {gone = !gone && question_active(s.a) && wt_answer(s, .Primary if how == "Save" else .Other)}
			told := wt_told(s)
			session_save(s.a, true)
			b := new(App)
			b.settings = settings_default()
			session_start_restore(b, true)
			t := wt_tab(b, p)
			want := "new old\n" if how == "Save" else "old\n"
			wt_chk(gone && told == ("Not_Saved" if how == "Close without saving" else "Done") && wt_disk(p) == want && t != nil && so_text(t) == want && !doc_unsaved(t) && wt_tab(b, other) != nil,
				fmt.tprintf("a tab that was open before, %s: the caller hears it (%s), and the next start has the tab", how, told))
			app_destroy(b)
			free(b)
		}
		wt_started_part()
		{
			s := wt_begin("window-clean")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			s.w.should_close = true
			wt_chk(wt_frame(s) && wt_told(s) == "Done" && !question_active(s.a), "nothing changed in it: the window goes, done, with no question")
		}
		{
			s := wt_begin("destroyed")
			defer wt_end(&s)
			p := wt_file(s, "x.txt", "old\n")
			wt_ask(&s, p)
			wt_type(app_active(s.a), "new ")
			s.w.should_close, s.w.destroyed = true, true
			wt_chk(wt_frame(s) && wt_told(s) == "", "the window is gone and nobody can be asked: no answer, so the caller sees the process end")
		}
	}

	// The window that was started for a caller closes after it, unless somebody uses it.
	@(private = "file")
	wt_started_part :: proc() {
		defer g_wait_started = false
		for how in ([]string{"nothing", "Settings", "palette", "Find", "menu", "letter, undone", "Settings during it", "a tab during it", "Find during it", "card"}) {
			s := wt_begin("started")
			defer wt_end(&s)
			g_wait_started = true
			p := wt_file(s, "COMMIT_EDITMSG", "old\n")
			wt_ask(&s, p)
			d := app_active(s.a)
			one := app_live_count(s.a) == 1
			wt_frame(s)
			switch how {
			case "Settings during it":
				sheet_open(s.a, false)
				wt_frame(s)
				s.a.sheet.open = false
			case "a tab during it":
				app_new_scratch(s.a)
				wt_frame(s)
				app_close(s.a, wt_slot(s.a, app_active(s.a)))
			case "Find during it":
				find_open(d, false)
				wt_frame(s)
			case "card":
				save_request(s.a, d, fmt.tprintf("%s\\n.txt", s.dir), s.w)
			}
			wt_close(s, d)
			wt_frame(s)
			switch how {
			case "Settings":
				sheet_open(s.a, false)
			case "palette":
				palette_open(s.a)
			case "Find":
				find_open(app_active(s.a), false)
			case "menu":
				menu_open_at(s.a, 0)
			case "letter, undone":
				wt_type(app_active(s.a), "x")
				doc_undo(app_active(s.a))
			}
			wt_frame(s)
			s.a.wait_ended._nsec -= i64(time.Second)
			wt_frame(s)
			closes := how == "nothing" || how == "Find during it"
			wt_chk(one && s.w.should_close == closes, fmt.tprintf("the window that was started for Git, %s: it %s", how, "closes" if closes else "stays"))
			if how == "card" {
				notice_next(s.a)
				wt_frame(s)
				wt_chk(s.w.should_close, "...until the card has gone")
			}
		}
	}

	// --- 7. the store --------------------------------------------------------------------------------
	@(private = "file")
	wt_store_part :: proc() {
		fmt.println("-- 7. what is kept --")
		s := wt_begin("store")
		defer wt_end(&s)
		p := wt_file(s, "COMMIT_EDITMSG", "old\n")
		wt_ask(&s, p)
		d := app_active(s.a)
		session_save(s.a, true)
		wt_chk(!strings.contains(wt_session(s), "COMMIT_EDITMSG"), "a clean waited tab is not in the saved session")
		wt_chk(len(recent_list()) == 0, "...nor in Recent Files")
		wt_type(d, "typed ")
		session_save(s.a, true)
		// The window is killed here. The next start:
		b := new(App)
		b.settings = settings_default()
		session_start_restore(b, true)
		t := wt_tab(b, p)
		wt_chk(t != nil && so_text(t) == "typed old\n" && t.waited == 0 && doc_unsaved(t), "a killed window: the text comes back, in an ordinary tab")
		app_destroy(b)
		free(b)
		wt_chk(wt_told(s) == "", "...and the caller got no answer from it")
		save_request(s.a, d, p, s.w)
		wt_close(s, d)
		wt_chk(len(s.a.closed) == 0 && len(recent_list()) == 0, "closed: not in Reopen Closed Tab")
		wt_ask(&s, p)
		d = app_active(s.a)
		app_new_scratch(s.a)
		s.a.tab_drag_slot = wt_slot(s.a, d)
		wt_chk(!tab_detach(s.a, s.w) && wt_tab(s.a, p) == d && strings.contains(s.a.notice, "Git is waiting"), fmt.tprintf("it cannot be dragged into another window, and a card says why (%s)", s.a.notice))
	}

	// --- 8. a request ----------------------------------------------------------------------------------
	@(private = "file")
	wt_read_part :: proc() {
		fmt.println("-- 8. the request --")
		r, ok := wait_request_read(wait_payload("abc", 42, "git\nC:\\a b\\ü.txt\nC:\\c.txt"))
		wt_chk(ok && r.token == "abc" && r.pid == 42 && r.git && len(r.files) == 2 && r.files[0] == "C:\\a b\\ü.txt", "it is read as it was written")
		bad := 0
		for e in ([]string{"", "\x01", "x\n1\n\nC:\\a", "\x01\n1\n\nC:\\a", "\x01t\n\n\nC:\\a", "\x01t\n-1\n\nC:\\a", "\x01t\n99999999999999999999\n\nC:\\a", "\x01t\n1\n", "\x01t\n1\ngit"}) {
			if _, good := wait_request_read(e); good {bad += 1}
		}
		wt_chk(bad == 0, "anything else is refused")
		s := wt_begin("late")
		defer wt_end(&s)
		p := wt_file(s, "x.txt", "old\n")
		app_consume_open_requests(s.a, {wait_payload("0123", plat.process_id(), strings.concatenate({"\n", p}, context.temp_allocator))})
		wt_chk(wt_tab(s.a, p) == nil && len(s.a.waits) == 0, "a caller that is gone by now: its file is not opened")
	}

	// --- 9. the row ------------------------------------------------------------------------------------
	@(private = "file")
	wt_row_part :: proc() {
		fmt.println("-- 9. the row: drawn against clickable, over sizes and scales --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1400, 800, "waitedtest") {
			wt_bad += 1
			return
		}
		defer headless_gpu_destroy(&h)
		s := wt_begin("row")
		defer wt_end(&s)
		p := wt_file(s, "COMMIT_EDITMSG", strings.repeat("line\n", 300, context.temp_allocator))
		plain := wt_file(s, "plain.txt", strings.repeat("line\n", 300, context.temp_allocator))
		wt_ask(&s, p)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, s.a, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(s.a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		d := app_active(s.a)
		n, wrong, cut, over := 0, 0, 0, 0
		for dpi in ([]u32{96, 120, 144, 192}) {
			h.window.dpi = dpi
			metrics_recompute(&rc)
			for w in ([]i32{300, 420, 640, 1280}) {
				W := f32(w * i32(dpi) / 96)
				h.window.width, h.window.height = i32(W), 600
				for find in 0 ..< 3 { // no Find, the card, the filter bar
					find_close(d)
					if find > 0 {find_open(d, false, true)}
					if find == 2 {find_set_filter(d, true)}
					doc_update_top_inset(d)
					V := wait_row_view(s.a, d, &h.text, W)
					n += 1
					if !V.shown || V.row.y != CHROME_TOP || V.row.w != W || V.button.x + V.button.w > W || V.button.y < V.row.y || V.button.y + V.button.h > V.row.y + V.row.h {wrong += 1}
					if chrome_text_w(&h.text, WAIT_LABEL, UI_PX, .UI_Semibold) > V.button.w - sx(8) {cut += 1}
					if V.text.w > 0 && V.text.x + chrome_text_w(&h.text, V.said, UI_PX) > V.button.x {cut += 1}
					top, _ := doc_content_box(d, 600)
					if top < V.row.y + V.row.h {over += 1}
					if find > 0 && find_card(d, &h.text, W, find_env(s.a, d)).card.y < V.row.y + V.row.h {over += 1}
					press :: proc(s: Wt, h: ^Headless_Gpu, d: ^Document, x, y: f32) -> (Command_Id, bool) {
						h.window.mouse_x, h.window.mouse_y, h.window.mouse_pressed = i32(x), i32(y), true
						return wait_row_press(s.a, &h.window, &h.text, d)
					}
					b := V.button
					c0, t0 := press(s, &h, d, b.x + 1, b.y + 1)
					c1, t1 := press(s, &h, d, b.x + b.w - 1, b.y + b.h - 1)
					c2, t2 := press(s, &h, d, b.x - 1, b.y + 1)
					c3, t3 := press(s, &h, d, b.x + 1, V.row.y + V.row.h)
					if c0 != .Wait_Save_Close || c1 != .Wait_Save_Close || !t0 || !t1 || c2 != .None || !t2 || c3 != .None || t3 {wrong += 1}
				}
			}
		}
		find_close(d)
		h.window.mouse_pressed = false
		wt_chk(wrong == 0, fmt.tprintf("%d sizes: the row is under the title row, and its button works where it is drawn (%d wrong)", n, wrong))
		wt_chk(cut == 0, fmt.tprintf("...no word is over the button or cut in it (%d)", cut))
		wt_chk(over == 0, fmt.tprintf("...and the text, Find and the filter bar begin below it (%d not)", over))

		h.window.dpi = 96
		metrics_recompute(&rc)
		h.window.width, h.window.height = 1280, 800
		stops := notice_focus_stops(s.a, d, &h.text, 1280, 800)
		wt_chk(len(stops) == 1 && stops[0].rect == wait_row_view(s.a, d, &h.text, 1280).button && focus_region_shown(s.a, d, .Notice), "F6 reaches the button, and the ring is its own")
		found := false
		for c in controls_all(&rc, 0, 0, reader = true) {if c.name == "wait.button" && c.words == WAIT_LABEL && .Press in c.is && c.parent == "wait" {found = true}}
		wt_chk(found, "a screen reader is told of it")
		app_open_path(s.a, plain)
		e := app_active(s.a)
		wt_chk(!wait_row_view(s.a, e, &h.text, 1280).shown && wait_row_h(e) == 0, "a tab that nobody waits for has none")
	}
}
