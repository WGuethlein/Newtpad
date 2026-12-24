#+build-project-name !product
// Layer: program -- `windowclosetest`: a window does
// not close while an unsaved text is in none of the places the next start shows,
// unless the user has answered for it.
//
// THE TRUTH IS THE NEXT START AND THE BYTES ON DISK. Each row runs the gate, the
// questions and the settle in the frame loop's order (wc_frame), then the way out
// (wc_leave), then a start over the same store, and looks at the tabs that come back.
// Nothing here has a window: tools/drive/windowclosetest.py runs the same rows
// through the real loop, a real exit and a restart.
//
// The last part is random: tabs, edits, autosaves, saves, folders that can and cannot
// be written, closes with random answers, sign-outs, crashes. After every end of the
// process, each text the user did not throw away must be in the next start or in its
// file (a forced sign-out may lose what is over the limit or has nowhere to go).
// NEWTPAD_WC_SEED=<seed> repeats one run and prints its steps; <seed>+<count> runs
// that many from there. NEWTPAD_WC_RUNS=<n> is the number of runs of the last part.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	wc_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	wc_root: string // the scratch NEWTPAD_SESSION_DIR of this run, on the heap
	@(private = "file")
	wc_seq: int

	@(private = "file")
	WC_LARGE :: "Newtpad cannot keep unsaved changes in a file this large. If you close without saving, they are lost."
	@(private = "file")
	WC_FAILED :: "Newtpad could not back up these changes. If you close without saving, they are lost."
	@(private = "file")
	WC_ORDINARY :: "If you close it without saving, your changes are lost."
	@(private = "file")
	WC_UNTITLED :: "This tab has text that is not saved in a file. If you close it without saving, the text is gone."

	// --- a store and its files ---------------------------------------------------

	// A fresh store for one case, made the process's session root. Heap-owned.
	@(private = "file")
	wc_store :: proc(name: string) -> string {
		wc_seq += 1
		dir := fmt.aprintf("%s\\wc-%d-%d-%s", wc_root, plat.process_id(), wc_seq, name)
		plat.dir_create(dir)
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		got, _ := session_root()
		assert(got == dir, "windowclosetest: the store is not the case's own")
		return dir
	}

	@(private = "file")
	wc_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}

	@(private = "file")
	wc_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// A folder that cannot be written: a file stands in its place. What it held is
	// moved aside and comes back with `on` false.
	@(private = "file")
	wc_block :: proc(store, folder: string, on: bool) {
		p := fmt.tprintf("%s\\%s", store, folder)
		aside := fmt.tprintf("%s\\%s-aside", store, folder)
		_, is_dir := plat.path_exists(p)
		if on {
			if is_dir {plat.file_move(p, aside)}
			wc_write(p, "not a folder")
		} else {
			if ex, dir := plat.path_exists(p); ex && !dir {plat.file_delete(p)}
			if ex, _ := plat.path_exists(aside); ex {plat.file_move(aside, p)}
		}
	}

	// session.txt cannot be written: a folder stands where its temp file goes.
	@(private = "file")
	wc_block_txt :: proc(store: string, on: bool) {
		p := fmt.tprintf("%s\\session.txt.newtpad~", store)
		if on {plat.dir_create(p)} else {plat.dir_remove(p)}
	}

	// --- an app, and the frame loop's steps ----------------------------------------

	// Settings > Restore session in this window, which writes the file.
	@(private = "file")
	wc_restore :: proc(a: ^App, on: bool) {
		a.settings.restore_session = on
		wc_restore_file(on)
	}

	// The same from another window, or from an editor: the file alone.
	@(private = "file")
	wc_restore_file :: proc(on: bool) {
		root, _ := session_root()
		wc_write(fmt.tprintf("%s\\settings.txt", root), fmt.tprintf("newtpad-settings 1\nrestore_session %d\nwrap_default 0\n", 1 if on else 0))
	}

	// A start, as main.odin does it.
	@(private = "file")
	wc_start :: proc(restore := true) -> ^App {
		a := new(App)
		a.settings = settings_default()
		wc_restore(a, restore)
		session_start_restore(a, restore)
		if app_live_count(a) == 0 {app_new_scratch(a)}
		return a
	}

	@(private = "file")
	wc_free :: proc(a: ^App) {
		app_destroy(a)
		free(a)
	}

	@(private = "file")
	wc_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	@(private = "file")
	wc_type :: proc(d: ^Document, s: string) {
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)s)
	}

	@(private = "file")
	wc_open :: proc(a: ^App, p, body: string) -> ^Document {
		wc_write(p, body)
		app_open_path(a, p)
		return wc_tab(a, p)
	}

	@(private = "file")
	wc_tab :: proc(a: ^App, p: string) -> ^Document {
		for d in a.docs {if d != nil && d.path == p {return d}}
		return nil
	}

	@(private = "file")
	wc_untitled :: proc(a: ^App, s: string) -> ^Document {
		app_new_scratch(a)
		d := app_active(a)
		wc_type(d, s)
		return d
	}

	// Questions that appear stay up until the test answers them (the driver's oracle
	// gives its default at once), and an answer is taken without the 250 ms guard.
	@(private = "file")
	wc_hold :: proc(kinds: []plat.Drive_Dialog_Kind = nil) {
		plat.drive_dialog_clear()
		for k in kinds {plat.drive_dialog_queue(k, "hold", "")}
		for _ in 0 ..< 80 {plat.drive_dialog_queue(.Confirm_Discard, "hold", "")}
	}

	// The end of a frame and the top of the next, in main.odin's order: the answers,
	// the settle, and the gate when a close waits. True: the loop has ended.
	@(private = "file")
	wc_frame :: proc(a: ^App, w: ^plat.Window, owns := true) -> bool {
		question_pump(a, w)
		window_close_settle(a, w, owns)
		return w.should_close && !window_close_request(a, w, owns, true)
	}

	// The X. True: the window closed at once.
	@(private = "file")
	wc_close :: proc(a: ^App, w: ^plat.Window, owns := true) -> bool {
		wc_hold()
		w.should_close = true
		return wc_frame(a, w, owns)
	}

	@(private = "file")
	wc_answer :: proc(a: ^App, w: ^plat.Window, ans: Question_Answer, owns := true) -> bool {
		question_answer(a, ans)
		return wc_frame(a, w, owns)
	}

	// After the loop, as main.odin leaves.
	@(private = "file")
	wc_leave :: proc(a: ^App, owns := true) {
		question_drop_all(a)
		app_settle_cell_edits(a)
		if owns {
			session_retry_pinned()
			session_save(a, true)
		}
		wc_free(a)
	}

	// What the question shown says: "title | body | buttons | queued".
	@(private = "file")
	wc_said :: proc(a: ^App) -> string {
		q := question_head(a)
		if q == nil {return "<none>"}
		v := question_view(a, q)
		return fmt.tprintf("%s | %s | %s | %d", v.title, v.body, strings.join(v.labels[:v.n], ", ", context.temp_allocator), len(a.question.queue))
	}

	// The tab the question is about is the visible one.
	@(private = "file")
	wc_front :: proc(a: ^App) -> bool {
		q := question_head(a)
		d := app_active(a)
		return q != nil && d != nil && d.gen == q.gen
	}

	// What a start shows: "name:text" for each tab, `*` after the name when unsaved.
	@(private = "file")
	wc_shows :: proc(a: ^App) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for d in a.docs {
			if d == nil {continue}
			if strings.builder_len(sb) > 0 {strings.write_string(&sb, ", ")}
			fmt.sbprintf(&sb, "%s%s:%q", doc_display_name(d), "*" if doc_unsaved(d) else "", wc_text(d))
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	wc_next :: proc(restore := true) -> string {
		b := wc_start(restore)
		s := wc_shows(b)
		wc_free(b)
		return s
	}

	// How many files of the store hold exactly `text`: named or not, both folders.
	@(private = "file")
	wc_copies :: proc(store, text: string) -> (n: int) {
		for folder in ([]string{"backups", "recovered"}) {
			dir := fmt.tprintf("%s\\%s", store, folder)
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			for f in names {if wc_disk(fmt.tprintf("%s\\%s", dir, f)) == text {n += 1}}
		}
		return
	}

	window_close_test :: proc() -> int {
		bad := 0
		fmt.println("windowclosetest:")
		wc_root = strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if wc_root == "" || (appdata != "" && strings.has_prefix(strings.to_lower(wc_root, context.temp_allocator), appdata)) {
			wc_chk(&bad, false, "a scratch NEWTPAD_SESSION_DIR that is not under %APPDATA%")
			return bad
		}
		defer os.set_env("NEWTPAD_SESSION_DIR", wc_root)
		if seed := os.get_env("NEWTPAD_WC_SEED", context.temp_allocator); seed != "" {
			wc_drive_on(&bad)
			first, _, more := strings.partition(seed, "+")
			s, _ := strconv.parse_u64(first)
			n, _ := strconv.parse_int(more)
			for k in 0 ..< max(n, 1) {wc_random_one(&bad, s + u64(k), n <= 1)}
			fmt.printfln("  %s", wc_counts(max(n, 1)))
			return bad
		}
		wc_restart_part(&bad) // before the driver's stubs, which refuse a restart
		wc_restart_marks_part(&bad)
		if !wc_drive_on(&bad) {return bad}
		wc_plain_part(&bad)
		wc_last_tab_part(&bad)
		wc_large_part(&bad)
		wc_failing_part(&bad)
		wc_txt_part(&bad)
		wc_nothing_part(&bad)
		wc_restore_off_part(&bad)
		wc_recovered_part(&bad)
		wc_setting_part(&bad)
		wc_order_part(&bad)
		wc_marks_part(&bad)
		wc_gone_part(&bad)
		wc_changed_part(&bad)
		wc_remade_part(&bad)
		wc_handed_part(&bad)
		wc_grown_part(&bad)
		wc_grown_crash_part(&bad)
		wc_budget_part(&bad)
		wc_gaps_part(&bad)
		wc_typed_part(&bad)
		wc_chain_part(&bad)
		wc_open_question_part(&bad)
		wc_after_cancel_part(&bad)
		wc_thrown_part(&bad)
		wc_signout_part(&bad)
		wc_window_store_part(&bad)
		wc_nostore_part(&bad)
		wc_lookup_part(&bad)
		wc_many_part(&bad)
		wc_cost_part(&bad)
		fmt.println("-- random: tabs, edits, autosaves, saves, blocked folders, closes with random answers, sign-outs, crashes --")
		before := bad
		runs := 150
		if n, ok := strconv.parse_int(os.get_env("NEWTPAD_WC_RUNS", context.temp_allocator)); ok {runs = n}
		for k in 0 ..< runs {wc_random_one(&bad, 20261222 + u64(k), false)}
		wc_chk(&bad, bad == before, fmt.tprintf("%s; every text not thrown away was in the next start or in its file", wc_counts(runs)))
		return bad
	}

	@(private = "file")
	wc_drive_on :: proc(bad: ^int) -> bool {
		ok := plat.drive_enable(fmt.tprintf("windowclose-%d", plat.drive_pid()), true)
		if !ok {wc_chk(bad, false, "drive_enable: no real file dialog may open")}
		return ok
	}

	// --- 1: a small unsaved text is kept without a question --------------------------
	@(private = "file")
	wc_plain_part :: proc(bad: ^int) {
		fmt.println("-- 1: small unsaved tabs --")
		store := wc_store("plain")
		a := wc_start()
		w: plat.Window
		d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "file\n")
		wc_type(d, "edit")
		wc_untitled(a, "scratch")
		closed := wc_close(a, &w)
		asked := a.question.asked
		wc_leave(a)
		got := wc_next()
		wc_chk(bad, closed && asked == 0 && got == `f.txt*:"file\nedit", scratch*:"scratch"`, fmt.tprintf("no question (%d), closed (%v); the next start: %s", asked, closed, got))

		store = wc_store("clean")
		b := wc_start()
		wc_open(b, fmt.tprintf("%s\\f.txt", store), "file\n")
		e := wc_untitled(b, "x")
		doc_backspace(e) // typed and deleted again: nothing in it
		wc_restore(b, false)
		closed = wc_close(b, &w)
		wc_chk(bad, closed && b.question.asked == 0 && e.modified, "a clean tab, and an untitled one emptied again: no question, also with Restore session off")
		wc_leave(b)
	}

	// --- the last tab, with and without another window -------------------------------
	//
	// Two bare windows of this process, never shown: `own` is the window under test, and
	// `other` has the mark of an open Newtpad window or not.
	@(private = "file")
	wc_last_tab_part :: proc(bad: ^int) {
		fmt.println("-- the last tab of a window --")
		cls := fmt.tprintf("NewtpadLastTab.%d", plat.drive_pid())
		own, other := plat.instance_test_window(cls, false), plat.instance_test_window(cls, false)
		defer plat.instance_test_window_destroy(own)
		defer plat.instance_test_window_destroy(other)
		// A window with one tab: the empty one of the start goes.
		only :: proc(a: ^App, p: string) -> ^Document {
			d := wc_open(a, p, "file\n")
			for x, slot in a.docs {if x != nil && x != d {close_now(a, slot)}}
			return d
		}
		w: plat.Window
		plat.drive_window_handle_set(&w, own)

		store := wc_store("last-alone")
		a := wc_start()
		only(a, fmt.tprintf("%s\\f.txt", store))
		plat.instance_mark_open_for_test(own)
		request_close_tab(a, a.active, &w)
		wc_chk(bad, !w.should_close && app_live_count(a) == 1 && app_active(a).path == "", "the only window (another one is still starting): an empty tab, and it stays")
		plat.instance_mark_open_for_test(other)
		only(a, fmt.tprintf("%s\\f.txt", store))
		wc_open(a, fmt.tprintf("%s\\g.txt", store), "file\n")
		request_close_tab(a, a.active, &w)
		wc_chk(bad, !w.should_close && app_live_count(a) == 1, "another window is open, one tab of two is closed: the window stays")
		// The mark is per store, so it is made again for each one.
		wc_free(a)

		store = wc_store("last")
		plat.instance_mark_open_for_test(other)
		b := wc_start()
		only(b, fmt.tprintf("%s\\f.txt", store))
		request_close_tab(b, b.active, &w)
		gone := w.should_close && wc_frame(b, &w)
		wc_leave(b)
		got := wc_next()
		wc_chk(bad, gone && got == `Untitled:""`, fmt.tprintf("another window is open: this one closes (%v), and nothing comes back: %s", gone, got))

		for ans in ([]Question_Answer{.Other, .Cancel, .Primary}) {
			w.should_close = false
			store = wc_store(fmt.tprintf("last-%v", ans))
			plat.instance_mark_open_for_test(other)
			c := wc_start()
			p := fmt.tprintf("%s\\f.txt", store)
			d := only(c, p)
			wc_type(d, "edit")
			wc_hold()
			request_close_tab(c, c.active, &w)
			asked := question_active(c) && !w.should_close
			gone = wc_answer(c, &w, ans)
			wc_leave(c)
			got = wc_next()
			want := `Untitled:""` if ans != .Cancel else `f.txt*:"file\nedit"`
			disk := wc_disk(p)
			wc_chk(bad, asked && gone == (ans != .Cancel) && got == want && disk == ("file\nedit" if ans == .Primary else "file\n"), fmt.tprintf("unsaved text, %v: asked first (%v), closed (%v), the next start: %s, the file: %q", ans, asked, gone, got, disk))
		}
	}

	// --- 2: a text over the limit ---------------------------------------------------
	@(private = "file")
	wc_large_part :: proc(bad: ^int) {
		fmt.println("-- 2: a text too large to back up --")
		backup_max = 32
		defer backup_max = BACKUP_MAX
		body :: "0123456789012345678901234567890123456789\n"
		for ans in ([]Question_Answer{.Primary, .Other, .Cancel}) {
			store := wc_store(fmt.tprintf("large-%v", ans))
			p := fmt.tprintf("%s\\big.log", store)
			a := wc_start()
			w: plat.Window
			d := wc_open(a, p, body)
			wc_type(d, "EDIT")
			wc_untitled(a, "small")
			on := app_active(a).gen
			closed := wc_close(a, &w)
			said := wc_said(a)
			wc_chk(bad, !closed && !w.should_close && said == "Save changes to big.log? | " + WC_LARGE + " | Save, Close without saving, Cancel | 1" && wc_front(a), fmt.tprintf("asked about it alone, with its tab in front: %s", said))
			closed = wc_answer(a, &w, ans)
			#partial switch ans {
			case .Primary:
				back := app_active(a).gen == on
				wc_leave(a)
				got := wc_next()
				wc_chk(bad, closed && back && wc_disk(p) == body + "EDIT" && got == `big.log:"` + "0123456789012345678901234567890123456789\\nEDIT" + `", small*:"small"`, fmt.tprintf("Save: closed (%v), the file has it, the next start opens on the user's tab (%v): %s", closed, back, got))
			case .Other:
				wc_leave(a)
				got := wc_next()
				wc_chk(bad, closed && wc_disk(p) == body && got == `big.log:"` + "0123456789012345678901234567890123456789\\n" + `", small*:"small"`, fmt.tprintf("Close without saving: closed (%v), the file as it was, the tab clean in the next start: %s", closed, got))
			case .Cancel:
				still := !closed && !w.should_close && !a.closing && !question_active(a) && wc_text(d) == body + "EDIT" && app_active(a) == d
				closed = wc_close(a, &w)
				again := wc_said(a) == said
				wc_answer(a, &w, .Other)
				wc_leave(a)
				wc_chk(bad, still && !closed && again, fmt.tprintf("Cancel: the window stays, at that tab, with the text (%v); a second close asks again (%v)", still, again))
			}
		}
		// Untitled: Save goes through the file dialog; discarded, the tab closes.
		store := wc_store("large-untitled")
		a := wc_start()
		w: plat.Window
		wc_untitled(a, body)
		wc_close(a, &w)
		said := wc_said(a)
		closed := wc_answer(a, &w, .Other)
		wc_leave(a)
		got := wc_next()
		wc_chk(bad, closed && said == "Save changes to “0123456789012345678901234567890123456789”? | " + WC_LARGE + " | Save…, Close without saving, Cancel | 1" && got == `Untitled:""`, fmt.tprintf("untitled: %s; discarded, gone: %s", said, got))
		out := fmt.tprintf("%s\\picked.txt", store)
		for ok in ([]bool{false, true}) {
			b := wc_start()
			wc_untitled(b, body)
			wc_close(b, &w)
			plat.drive_dialog_clear()
			if ok {plat.drive_dialog_queue(.Save_File, "ok", out)}
			closed = wc_answer(b, &w, .Primary)
			if ok {
				wc_leave(b)
				got = wc_next()
				wc_chk(bad, closed && wc_disk(out) == body && strings.has_prefix(got, "picked.txt:"), fmt.tprintf("untitled, Save…, a file picked: written, closed (%v), a clean tab in the next start: %s", closed, got))
			} else {
				wc_chk(bad, !closed && !b.closing && !question_active(b) && wc_text(app_active(b)) == body && wc_disk(out) == "<missing>", "untitled, Save…, the dialog canceled: the close ends, the text stays")
				wc_free(b)
			}
		}
	}

	// --- 3, 4: a backup that cannot be written ---------------------------------------
	@(private = "file")
	wc_failing_part :: proc(bad: ^int) {
		fmt.println("-- 3: another program holds the backup file --")
		{
			store := wc_store("held")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start()
			w: plat.Window
			d := wc_open(a, p, "file\n")
			wc_type(d, "one")
			session_save(a)
			old := fmt.tprintf("%s\\backups\\backup-%d", store, d.backup_slot - 1)
			h, hok := plat.file_hold_for_test(old, false)
			wc_type(d, " two")
			session_save(a, true, time.tick_now()) // the autosave fails and will wait 10 s
			failing := d.backup_failed
			closed := wc_close(a, &w)
			asked := a.question.asked
			moved := d.backup_slot - 1 != 0 && !d.backup_failed
			// The save on the way out, while the file is still held: it must keep the
			// new number, and its sweep must not take the new file.
			session_save(a, true)
			kept := wc_disk(fmt.tprintf("%s\\backups\\backup-%d", store, d.backup_slot - 1))
			plat.file_release_for_test(h)
			wc_leave(a)
			got := wc_next()
			wc_chk(bad, hok && failing && closed && asked == 0 && moved && kept == "file\none two" && got == `f.txt*:"file\none two"`, fmt.tprintf("a new number is used (%v), no question (%d); after the save on the way out: %q; the next start: %s", moved, asked, kept, got))
		}
		fmt.println("-- 4: the backups folder cannot be written, the Recovered folder can --")
		for how in 0 ..< 3 {
			// 0: never backed up; 1: an older autosave is on disk; 2: `backups` works
			// again before the save on the way out.
			store := wc_store("nobackups")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start()
			w: plat.Window
			d := wc_open(a, p, "file\n")
			if how > 0 {
				wc_type(d, "old")
				session_save(a)
			}
			wc_block(store, "backups", true)
			wc_type(d, "NEW")
			u := wc_untitled(a, "scratch")
			text := strings.clone(wc_text(d), context.temp_allocator)
			closed := wc_close(a, &w)
			asked := a.question.asked
			held := d.recovered_file != "" && wc_disk(d.recovered_file) == text && u.recovered_file != "" && wc_disk(u.recovered_file) == "scratch"
			// Another window's process can write in the same second under the same number.
			ours := strings.contains(d.recovered_file, fmt.tprintf("-%d001 f.txt.txt", plat.process_id())) && strings.contains(u.recovered_file, fmt.tprintf("-%d001 scratch.txt", plat.process_id()))
			quiet := ours && !d.backup_failed && !u.backup_failed && session_next_retry(a) == {}
			if how == 2 {wc_block(store, "backups", false)}
			wc_leave(a)
			if how != 2 {wc_block(store, "backups", false)}
			got := wc_next()
			right := false
			switch how {
			case 0:
				right = got == fmt.tprintf(`f.txt:"file\n", Recovered - f.txt*:%q, Recovered - scratch*:"scratch"`, text)
			case 1:
				// The folder is back with the older autosave in it, which nothing names: it
				// comes back too, beside the newest text. One copy too many, none too few.
				right = strings.has_prefix(got, `f.txt:"file\n", `) && strings.contains(got, fmt.tprintf(`Recovered - f.txt*:%q`, text)) && strings.contains(got, `Recovered - file*:"file\nold"`) && strings.contains(got, `Recovered - scratch*:"scratch"`)
			case 2:
				right = got == fmt.tprintf(`f.txt*:%q, Recovered - scratch*:"scratch"`, text)
			}
			wc_chk(bad, closed && asked == 0 && held && quiet && right, fmt.tprintf("case %d: no question (%d), both texts in the Recovered folder (%v), each under this process's own name and with no retry waiting (%v); the next start: %s", how, asked, held, quiet, got))
		}
	}

	// --- session.txt cannot be written --------------------------------------------------
	@(private = "file")
	wc_txt_part :: proc(bad: ^int) {
		fmt.println("-- 4b: session.txt cannot be written --")
		store := wc_store("txt")
		p := fmt.tprintf("%s\\f.txt", store)
		a := wc_start()
		w: plat.Window
		d := wc_open(a, p, "file\n")
		wc_type(d, "one")
		session_save(a) // session.txt names this tab's backup
		wc_block_txt(store, true)
		wc_type(d, " two")
		u := wc_untitled(a, "never autosaved")
		closed := wc_close(a, &w)
		asked := a.question.asked
		one, two := d.recovered_file == "", u.recovered_file != "" && wc_disk(u.recovered_file) == "never autosaved"
		wc_leave(a)
		wc_block_txt(store, false)
		got := wc_next()
		wc_chk(bad, closed && asked == 0 && one && two && strings.has_prefix(got, `f.txt*:"file\none two", Recovered - never autosaved*:"never autosaved"`), fmt.tprintf("the session.txt on disk names the first tab's backup, so that is its one home (%v); it does not know the other tab, whose text goes to the Recovered folder (%v): %s", one, two, got))
	}

	// --- 5: nothing can be written ---------------------------------------------------------
	@(private = "file")
	wc_nothing_part :: proc(bad: ^int) {
		fmt.println("-- 5: nothing can be written --")
		store := wc_store("nothing")
		p := fmt.tprintf("%s\\f.txt", store)
		a := wc_start()
		w: plat.Window
		d := wc_open(a, p, "file\n")
		wc_type(d, "one")
		session_save(a)
		wc_block(store, "backups", true)
		wc_block(store, "recovered", true)
		wc_type(d, " two")
		slot := d.backup_slot
		closed := wc_close(a, &w)
		said := wc_said(a)
		wc_chk(bad, !closed && said == "Save changes to f.txt? | " + WC_FAILED + " | Save, Close without saving, Cancel | 1" && d.backup_slot == slot && d.backup_failed, fmt.tprintf("one question, with the reason; the tab keeps its number and its warning: %s", said))
		wc_answer(a, &w, .Cancel)
		// A kill after the Cancel: the older autosave is still named and still there.
		wc_block(store, "backups", false)
		wc_block(store, "recovered", false)
		wc_chk(bad, wc_next() == `f.txt*:"file\none"`, fmt.tprintf("canceled, then killed: the last good autosave stands: %s", wc_next()))
		closed = wc_close(a, &w)
		same := d.backup_slot == slot // the first try works, though the retry time has not come
		wc_leave(a)
		got := wc_next()
		wc_chk(bad, closed && same && got == `f.txt*:"file\none two"`, fmt.tprintf("the folders work again: no question, the newest text is kept once, under its old number (%v): %s", same, got))
	}

	// --- 6: Restore session off ----------------------------------------------------------
	@(private = "file")
	wc_restore_off_part :: proc(bad: ^int) {
		fmt.println("-- 6: Restore session off --")
		store := wc_store("off")
		p1, p2, p3 := fmt.tprintf("%s\\a.txt", store), fmt.tprintf("%s\\b.txt", store), fmt.tprintf("%s\\c.txt", store)
		a := wc_start(false)
		w: plat.Window
		wc_type(wc_open(a, p1, "a\n"), "A")
		wc_open(a, p2, "b\n")
		wc_type(wc_open(a, p3, "c\n"), "C")
		wc_untitled(a, "scratch")
		closed := wc_close(a, &w)
		s1 := strings.clone(wc_said(a), context.temp_allocator)
		c1 := wc_answer(a, &w, .Primary)
		s2 := strings.clone(wc_said(a), context.temp_allocator)
		c2 := wc_answer(a, &w, .Other)
		s3 := strings.clone(wc_said(a), context.temp_allocator)
		c3 := wc_answer(a, &w, .Other)
		wc_leave(a)
		got := wc_next(false)
		wc_chk(bad, !closed && !c1 && !c2 && c3 && s1 == "Save changes to a.txt? | " + WC_ORDINARY + " | Save, Close without saving, Cancel | 3" && strings.has_prefix(s2, "Save changes to c.txt? | ") && s3 == "Save changes to “scratch”? | " + WC_UNTITLED + " | Save…, Close without saving, Cancel | 1", fmt.tprintf("one question for each unsaved tab, in tab order, none for b.txt: %q; %q; %q", s1, s2, s3))
		wc_chk(bad, wc_disk(p1) == "a\nA" && wc_disk(p3) == "c\n" && got == `Untitled:""`, fmt.tprintf("saved, thrown away, thrown away; the next start is empty: %s", got))
	}

	// --- 6b: Recovered tabs ------------------------------------------------------------------
	@(private = "file")
	wc_recovered_part :: proc(bad: ^int) {
		fmt.println("-- 6b: a Recovered tab --")
		put :: proc(store: string) -> string {
			plat.dir_create(fmt.tprintf("%s\\recovered", store))
			f := fmt.aprintf("%s\\recovered\\2026-12-01 101112 0 draft.txt", store)
			wc_write(f, "draft")
			return f
		}
		for restore in ([]bool{true, false}) {
			store := wc_store("rec")
			f := put(store)
			a := wc_start(restore)
			w: plat.Window
			closed := wc_close(a, &w)
			asked := a.question.asked
			wc_leave(a)
			got := wc_next(restore)
			wc_chk(bad, closed && asked == 0 && wc_disk(f) == "draft" && got == `Recovered - draft*:"draft"`, fmt.tprintf("restore %v, not edited: no question, it reopens from its own file: %s", restore, got))
		}
		{
			// Its file deleted, or changed, by another program: the tab is the only copy.
			for how in ([]string{"deleted", "changed"}) {
				store := wc_store("rec2")
				f := put(store)
				a := wc_start(false)
				w: plat.Window
				if how == "deleted" {plat.file_delete(f)} else {wc_write(f, "something else")}
				closed := wc_close(a, &w)
				wc_chk(bad, !closed && question_active(a), fmt.tprintf("restore off, not edited, its file %s: asked (%s)", how, wc_said(a)))
				wc_answer(a, &w, .Cancel)
				wc_restore(a, true)
				closed = wc_close(a, &w)
				wc_leave(a)
				got := wc_next()
				wc_chk(bad, closed && strings.contains(got, `*:"draft"`), fmt.tprintf("restore on, its file %s: kept with no question: %s", how, got))
			}
		}
		{
			store := wc_store("rec3")
			f := put(store)
			a := wc_start(false)
			w: plat.Window
			wc_type(app_active(a), " edited")
			closed := wc_close(a, &w)
			said := wc_said(a)
			done := wc_answer(a, &w, .Other)
			wc_leave(a)
			got := wc_next(false)
			wc_chk(bad, !closed && strings.has_prefix(said, "Save this text?") && done && wc_disk(f) == "<missing>" && got == `Untitled:""`, fmt.tprintf("restore off, edited: asked; thrown away, its file goes too: %s", got))
		}
		{
			// Edited, and no backup can be written: the new text goes beside the old
			// one, and only then the old one goes.
			store := wc_store("rec4")
			f := put(store)
			a := wc_start()
			w: plat.Window
			wc_type(app_active(a), " edited")
			wc_block(store, "backups", true)
			closed := wc_close(a, &w)
			wc_leave(a)
			wc_block(store, "backups", false)
			got := wc_next()
			wc_chk(bad, closed && wc_disk(f) == "<missing>" && got == `Recovered - draft*:"draft edited"`, fmt.tprintf("restore on, edited, no backup possible: one Recovered tab with the new text: %s", got))
		}
	}

	// --- 6c: what the NEXT start reads for "Restore session" ----------------------------------------
	@(private = "file")
	wc_setting_part :: proc(bad: ^int) {
		fmt.println("-- 6c: Restore session, changed by another window or an editor --")
		query :: proc(a: ^App, ending := false) -> bool {
			c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
			return on_end_session(&c, ending)
		}
		{
			store := wc_store("setting-off")
			a := wc_start()
			w: plat.Window
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
			wc_type(d, "edit")
			session_save(a)
			wc_restore_file(false)
			held := !query(a)
			closed := wc_close(a, &w)
			said := strings.clone(wc_said(a), context.temp_allocator)
			wc_answer(a, &w, .Cancel)
			forced := query(a, true)
			wc_free(a)
			got := wc_next(false)
			wc_chk(bad, held && !closed && strings.contains(said, WC_ORDINARY) && forced && strings.contains(got, `"f\nedit"`), fmt.tprintf("off in the file, on in this window: a sign-out is held (%v), the close asks: %s; the end forced: %s", held, said, got))
		}
		{
			store := wc_store("setting-on")
			a := wc_start(false)
			w: plat.Window
			wc_type(wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n"), "edit")
			wc_restore_file(true)
			yes := query(a)
			closed := wc_close(a, &w)
			asked := a.question.asked
			wc_leave(a)
			got := wc_next()
			wc_chk(bad, yes && closed && asked == 0 && got == `f.txt*:"f\nedit"`, fmt.tprintf("on in the file, off in this window: no question (%d): %s", asked, got))
		}
		{
			// No file: the next start takes the default, which is on.
			store := wc_store("setting-none")
			a := wc_start(false)
			w: plat.Window
			wc_untitled(a, "text")
			plat.file_delete(fmt.tprintf("%s\\settings.txt", store))
			closed := wc_close(a, &w)
			wc_leave(a)
			got := wc_next()
			wc_chk(bad, closed && got == `text*:"text"`, fmt.tprintf("no settings file: kept, as the next start restores: %s", got))
		}
		{
			// Another window saves its settings at this moment: the name is gone, or the
			// file is empty or half written, for some milliseconds. "Off" is what it holds.
			store := wc_store("setting-race")
			path := fmt.tprintf("%s\\settings.txt", store)
			for how in ([]string{"gone", "empty", "half written"}) {
				a := wc_start(false)
				w: plat.Window
				wc_untitled(a, "text")
				wc_restore_file(false)
				switch how {
				case "gone":
					plat.file_delete(path)
				case "empty":
					wc_write(path, "")
				case "half written":
					wc_write(path, "newtpad-settings 1\nrestore_session")
				}
				th := thread.create_and_start(proc() {
					time.sleep(10 * time.Millisecond)
					wc_restore_file(false)
				}, context)
				closed := wc_close(a, &w)
				thread.join(th)
				thread.destroy(th)
				wc_chk(bad, !closed && question_active(a), fmt.tprintf("off, and the file is %s for 10 ms: it asks (closed %v)", how, closed))
				wc_answer(a, &w, .Other)
				wc_leave(a)
			}
		}
		{
			// There, and not readable. Asked; and this window's own setting is not changed
			// by that, or the next change of any setting would write "off" to the file.
			store := wc_store("setting-held")
			plat.dir_create(fmt.tprintf("%s\\recovered", store))
			f := fmt.aprintf("%s\\recovered\\2026-12-01 101112 0 draft.txt", store)
			wc_write(f, "draft")
			a := wc_start()
			w: plat.Window
			wc_type(app_active(a), " edited")
			h, _ := plat.file_hold_for_test(fmt.tprintf("%s\\settings.txt", store), false)
			held := !query(a)
			closed := wc_close(a, &w)
			there := wc_disk(f) == "draft" // its file goes only when the next start surely restores
			wc_answer(a, &w, .Cancel)
			plat.file_release_for_test(h)
			on := a.settings.restore_session
			closed_after := wc_close(a, &w)
			asked := a.question.asked
			wc_leave(a)
			got := wc_next()
			wc_chk(bad, h != nil && held && !closed && there && on && closed_after && asked == 1 && strings.contains(got, `*:"draft edited"`), fmt.tprintf("the file is held by another program: asked, a sign-out held, the setting stays on (%v), the Recovered file stays (%v); free again: kept: %s", on, there, got))
		}
	}

	// --- 7: several tabs, and answers that end the close ---------------------------------------
	@(private = "file")
	wc_order_part :: proc(bad: ^int) {
		fmt.println("-- 7: three tabs at risk --")
		// First answer x second answer: the third is never asked, the first stands.
		for first in ([]Question_Answer{.Primary, .Other}) {
			for how in ([]string{"cancel", "the save fails"}) {
				store := wc_store("order")
				p1, p2, p3 := fmt.tprintf("%s\\a.txt", store), fmt.tprintf("%s\\b.txt", store), fmt.tprintf("%s\\c.txt", store)
				a := wc_start(false)
				w: plat.Window
				d1 := wc_open(a, p1, "a\n")
				d2 := wc_open(a, p2, "b\n")
				d3 := wc_open(a, p3, "c\n")
				wc_type(d1, "A");wc_type(d2, "B");wc_type(d3, "C")
				undos := len(d1.undo)
				wc_close(a, &w)
				o1 := wc_front(a) && app_active(a) == d1 && len(a.question.queue) == 3
				wc_answer(a, &w, first)
				o2 := wc_front(a) && app_active(a) == d2 && len(a.question.queue) == 2
				h: rawptr
				if how == "cancel" {
					wc_answer(a, &w, .Cancel)
				} else {
					h, _ = plat.file_hold_for_test(p2, false)
					wc_answer(a, &w, .Primary)
					plat.file_release_for_test(h)
				}
				ended := !w.should_close && !a.closing && !question_active(a) && a.question.asked == 3 && app_active(a) == d2
				texts := wc_text(d2) == "b\nB" && wc_text(d3) == "c\nC" && doc_unsaved(d2) && doc_unsaved(d3)
				// A Save stands; "Close without saving" was only a note: that tab is as before.
				stands := !doc_unsaved(d1) && wc_text(d1) == "a\nA" && wc_disk(p1) == "a\nA"
				if first == .Other {stands = doc_unsaved(d1) && wc_text(d1) == "a\nA" && wc_disk(p1) == "a\n" && len(d1.undo) == undos}
				said_why := how == "cancel" || (a.notice_kind == .Error && strings.has_prefix(a.notice, "Could not save b.txt."))
				wc_chk(bad, o1 && o2 && ended && texts && stands && said_why, fmt.tprintf("%v, then %s: each tab in front (%v %v), the close ends at b.txt (%v), b and c keep their text (%v), a.txt is saved, or as it was (%v)", first, how, o1, o2, ended, texts, stands))
				// The same close again asks about every tab that is still unsaved.
				wc_close(a, &w)
				n := len(a.question.queue)
				if first == .Other {wc_answer(a, &w, .Other)}
				wc_answer(a, &w, .Primary)
				done := wc_answer(a, &w, .Primary)
				wc_chk(bad, n == (3 if first == .Other else 2) && done && wc_disk(p1) == ("a\n" if first == .Other else "a\nA") && wc_disk(p2) == "b\nB" && wc_disk(p3) == "c\nC", fmt.tprintf("closed again: %d questions, b and c saved, closed (%v)", n, done))
				wc_leave(a)
			}
		}
	}

	// --- 7c: "Close without saving" is a note until the window really closes ---------------------
	//
	// Two tabs that a close must ask about, the first answered "Close without saving".
	@(private = "file")
	Wc_Marked :: struct {
		a:      ^App,
		w:      plat.Window,
		store:  string,
		p1, p2: string,
		d1, d2: ^Document,
		undos:  int,
		ok:     bool, // the second tab's question is up, and the first tab is as it was
	}

	@(private = "file")
	wc_marked :: proc(name: string, restore := false, block := false) -> (m: Wc_Marked) {
		m.store = wc_store(name)
		m.p1, m.p2 = fmt.aprintf("%s\\a.txt", m.store), fmt.aprintf("%s\\b.txt", m.store)
		m.a = wc_start(restore)
		if block {
			wc_block(m.store, "backups", true)
			wc_block(m.store, "recovered", true)
		}
		m.d1, m.d2 = wc_open(m.a, m.p1, "a\n"), wc_open(m.a, m.p2, "b\n")
		wc_type(m.d1, "A")
		wc_type(m.d2, "B")
		m.undos = len(m.d1.undo)
		wc_close(m.a, &m.w)
		closed := wc_answer(m.a, &m.w, .Other)
		q := question_head(m.a)
		m.ok = !closed && q != nil && q.gen == m.d2.gen && len(m.a.question.queue) == 1 && wc_as_was(&m)
		return
	}

	// The first tab: its edit, its undo history and its unsaved mark are there.
	@(private = "file")
	wc_as_was :: proc(m: ^Wc_Marked) -> bool {
		d := wc_tab(m.a, m.p1)
		return d == m.d1 && d != nil && doc_unsaved(d) && wc_text(d) == "a\nA" && len(d.undo) == m.undos && wc_disk(m.p1) != "a\nA"
	}

	@(private = "file")
	wc_marks_part :: proc(bad: ^int) {
		fmt.println("-- 7c: Close without saving on the first of two tabs --")
		t: plat.Text
		{
			m := wc_marked("mark-cancel")
			said := strings.clone(wc_said(m.a), context.temp_allocator)
			wc_answer(m.a, &m.w, .Cancel)
			kept := wc_as_was(&m)
			doc_undo(m.d1)
			undone := wc_text(m.d1) == "a\n" && !doc_unsaved(m.d1)
			doc_redo(m.d1)
			wc_chk(bad, m.ok && kept && undone && wc_text(m.d1) == "a\nA", fmt.tprintf("Cancel at the second: the first is as before (%v while asked, %v after), and its undo history works (%v)", m.ok, kept, undone))
			wc_chk(bad, said == "Save changes to b.txt? | " + WC_ORDINARY + " | Save, Close without saving, Cancel | 1", fmt.tprintf("the second question says nothing about the first: %s", said))
			wc_free(m.a)
		}
		{
			m := wc_marked("mark-both")
			closed := wc_answer(m.a, &m.w, .Other)
			gone := !doc_unsaved(m.d1) && wc_text(m.d1) == "a\n" && !doc_unsaved(m.d2) && wc_text(m.d2) == "b\n"
			wc_restore(m.a, true)
			wc_leave(m.a)
			got := wc_next()
			wc_chk(bad, m.ok && closed && gone && got == `a.txt:"a\n", b.txt:"b\n"`, fmt.tprintf("the last answer closes the window, and only then both are read again from disk: %s", got))
		}
		{
			// The untitled tab stays in the strip until then; a canceled Save as ends it.
			wc_store("mark-untitled")
			a := wc_start(false)
			w: plat.Window
			u := wc_untitled(a, "one")
			wc_untitled(a, "two")
			wc_close(a, &w)
			wc_answer(a, &w, .Other)
			n := app_live_count(a)
			plat.drive_dialog_clear() // the picker's default is Cancel
			wc_answer(a, &w, .Primary)
			wc_chk(bad, n == app_live_count(a) && !a.closing && !question_active(a) && wc_text(u) == "one" && doc_unsaved(u), "untitled, then a canceled Save as at the second: the first is still open, with its text")
			wc_free(a)
		}
		{
			// The only tab, in front of slots that closed tabs left empty: throwing it away
			// opens a fresh one, and the strip is packed under the loop.
			wc_store("mark-slots")
			a := wc_start(false)
			w: plat.Window
			u := wc_untitled(a, "one")
			for k in 0 ..< 3 {wc_untitled(a, fmt.tprintf("gone %d", k))}
			for i := len(a.docs) - 1; i >= 0; i -= 1 {if a.docs[i] != nil && a.docs[i] != u {close_now(a, i)}}
			wc_close(a, &w)
			closed := wc_answer(a, &w, .Other)
			wc_chk(bad, closed && app_live_count(a) == 1 && wc_text(app_active(a)) == "", "the only tab, with empty slots behind it: thrown away, closed")
			wc_leave(a)
		}
		// What another part of the program sees while the note exists: unsaved work.
		{
			m := wc_marked("mark-journal")
			emergency_prepare(m.a)
			wrote := emergency_write(m.a)
			emergency_close()
			wc_free(m.a)
			got := wc_next(false)
			wc_chk(bad, m.ok && wrote && strings.contains(got, `"a\nA"`) && strings.contains(got, `"b\nB"`), fmt.tprintf("a crash: both texts are in the next start: %s", got))
		}
		{
			m := wc_marked("mark-kill", true, true)
			wc_block(m.store, "backups", false)
			wc_block(m.store, "recovered", false)
			saved := session_save(m.a, true) // the autosave while the question is up
			wc_free(m.a) // and a kill
			got := wc_next()
			wc_chk(bad, m.ok && saved && got == `a.txt*:"a\nA", b.txt*:"b\nB"`, fmt.tprintf("an autosave, then a kill: both come back unsaved: %s", got))
		}
		for ending in ([]bool{false, true}) {
			m := wc_marked("mark-signout")
			c := End_Session_Ctx{app = m.a, owns = true, can_sweep = true}
			yes := on_end_session(&c, ending)
			if ending {
				wc_free(m.a)
				got := wc_next(false)
				wc_chk(bad, m.ok && yes && strings.contains(got, `"a\nA"`) && strings.contains(got, `"b\nB"`), fmt.tprintf("the session ends by force: both texts are in the next start: %s", got))
				continue
			}
			wc_hold()
			m.w.should_close = true // the window procedure's answer to a "no"
			wc_frame(m.a, &m.w)
			hd := question_head(m.a)
			again := hd != nil && hd.gen == m.d1.gen && len(m.a.question.queue) == 2
			wc_chk(bad, m.ok && !yes && again && wc_as_was(&m), fmt.tprintf("a sign-out: held (%v), and both tabs are asked about again (%v)", !yes, again))
			wc_free(m.a)
		}
		{
			m := wc_marked("mark-destroyed")
			m.w.destroyed, m.w.should_close = true, true
			closed := wc_frame(m.a, &m.w)
			wc_leave(m.a)
			got := wc_next(false)
			wc_chk(bad, m.ok && closed && strings.contains(got, `"a\nA"`) && strings.contains(got, `"b\nB"`), fmt.tprintf("the window destroyed: both texts are in the next start: %s", got))
		}
		// What happens to the first tab before the last answer.
		for how in ([]string{"an autosave", "its text changes", "another program rewrites the file", "another program deletes the file"}) {
			m := wc_marked("mark-changed")
			want := "Save changes to a.txt? | "
			switch how {
			case "an autosave":
				session_save(m.a, true)
			case "its text changes":
				wc_type(m.d1, "!")
			case "another program rewrites the file":
				wc_write(m.p1, "theirs, longer\n")
				doc_take_disk_report(m.d1, plat.file_stamp(m.p1), &t)
			case "another program deletes the file":
				plat.file_delete(m.p1)
				doc_take_disk_report(m.d1, plat.file_stamp(m.p1), &t)
				want = "Keep the text of a.txt? | "
			}
			text := strings.clone(wc_text(m.d1), context.temp_allocator)
			closed := wc_answer(m.a, &m.w, .Other)
			if how == "an autosave" {
				wc_chk(bad, m.ok && closed, fmt.tprintf("%s: nothing the user saw has changed; the last answer closes (%v)", how, closed))
				wc_leave(m.a)
				continue
			}
			said := strings.clone(wc_said(m.a), context.temp_allocator)
			asked := !closed && strings.has_prefix(said, want) && strings.has_suffix(said, " | 1") && wc_text(m.d1) == text && wc_text(m.d2) == "b\nB"
			closed = wc_answer(m.a, &m.w, .Other)
			wc_chk(bad, m.ok && asked && closed, fmt.tprintf("%s: it is asked about again, alone, with its text (%v): %s; answered, closed (%v)", how, asked, said, closed))
			wc_leave(m.a)
		}
		{
			// The X again: the same close goes on, about what has no answer yet.
			m := wc_marked("mark-again")
			wc_close(m.a, &m.w)
			hd := question_head(m.a)
			one := hd != nil && hd.gen == m.d2.gen && len(m.a.question.queue) == 1
			closed := wc_answer(m.a, &m.w, .Other)
			wc_chk(bad, m.ok && one && closed, fmt.tprintf("the X pressed again: only the second is asked about again (%v), then closed (%v)", one, closed))
			wc_leave(m.a)
		}
		{
			// A canceled close leaves no note behind: a later close asks again.
			m := wc_marked("mark-later")
			wc_answer(m.a, &m.w, .Cancel)
			wc_close(m.a, &m.w)
			n := len(m.a.question.queue)
			wc_answer(m.a, &m.w, .Primary)
			closed := wc_answer(m.a, &m.w, .Primary)
			wc_chk(bad, m.ok && n == 2 && closed && wc_disk(m.p1) == "a\nA", fmt.tprintf("canceled, closed again: both are asked about (%d), and a Save now saves the first", n))
			wc_leave(m.a)
		}
		{
			// The texts could not be kept when they were asked about, and can be now: the
			// answer stands, and no copy of what was thrown away stays.
			m := wc_marked("mark-healed", true, true)
			wc_block(m.store, "recovered", false)
			closed := wc_answer(m.a, &m.w, .Other)
			wc_leave(m.a)
			wc_block(m.store, "backups", false)
			got := wc_next()
			wc_chk(bad, m.ok && closed && got == `a.txt:"a\n", b.txt:"b\n"` && wc_copies(m.store, "a\nA") == 0 && wc_copies(m.store, "b\nB") == 0, fmt.tprintf("the Recovered folder works again before the last answer: both are thrown away, with every copy: %s", got))
		}
		{
			// The same, and the first text changed after its answer: nobody threw THIS text
			// away, and it can be kept, so it is, with no second question.
			m := wc_marked("mark-void-kept", true, true)
			wc_type(m.d1, "!")
			wc_block(m.store, "backups", false)
			wc_block(m.store, "recovered", false)
			closed := wc_answer(m.a, &m.w, .Other)
			asked := m.a.question.asked
			wc_leave(m.a)
			got := wc_next()
			wc_chk(bad, m.ok && closed && asked == 2 && got == `a.txt*:"a\nA!", b.txt:"b\n"`, fmt.tprintf("the folders work again, and the first text changed after its answer: it is kept, the second is thrown away (%d questions): %s", asked, got))
		}
		{
			// Asked about again because its file changed, and then saved over it: the tab is
			// again what the first answer was about, and that answer is no longer the user's.
			m := wc_marked("mark-then-saved")
			wc_write(m.p1, "theirs, longer\n")
			doc_take_disk_report(m.d1, plat.file_stamp(m.p1), &t)
			wc_answer(m.a, &m.w, .Other)
			wc_hold({.Confirm_Question})
			wc_answer(m.a, &m.w, .Primary) // Save, which asks about the changed file
			wc_hold()
			reloads := doc_reload_count
			closed := wc_answer(m.a, &m.w, .Other) // Save over it
			n := doc_reload_count - reloads
			wc_chk(bad, m.ok && closed && wc_disk(m.p1) == "a\nA" && len(m.d1.undo) == m.undos && n == 1, fmt.tprintf("rewritten, asked about again, saved over: the save stands, and only the second tab is read again from disk (%d)", n))
			wc_leave(m.a)
		}
		{
			// One tab closed by itself acts at once, as always.
			wc_store("mark-ctrlw")
			a := wc_start(false)
			w: plat.Window
			u := wc_untitled(a, "one")
			gen := u.gen
			wc_untitled(a, "two")
			wc_hold()
			for d, i in a.docs {if d == u {request_close_tab(a, i, &w);break}}
			closed := wc_answer(a, &w, .Other)
			open := false
			for d in a.docs {if d != nil && d.gen == gen {open = true}}
			wc_chk(bad, !closed && !open && !question_active(a) && !w.should_close, "Ctrl+W, Close without saving: the tab goes at once, the window stays")
			wc_free(a)
		}
	}

	// --- 8: the file is gone --------------------------------------------------------------------
	@(private = "file")
	wc_gone_part :: proc(bad: ^int) {
		fmt.println("-- 8: a tab whose file another program deleted --")
		t: plat.Text
		for restore in ([]bool{true, false}) {
			store := wc_store("gone")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start(restore)
			w: plat.Window
			d := wc_open(a, p, "the only copy\n")
			plat.file_delete(p)
			doc_take_disk_report(d, plat.file_stamp(p), &t)
			closed := wc_close(a, &w)
			if restore {
				wc_leave(a)
				got := wc_next()
				wc_chk(bad, closed && got == `f.txt*:"the only copy\n"`, fmt.tprintf("restore on: kept with no question: %s", got))
				continue
			}
			said := wc_said(a)
			wc_chk(bad, !closed && said == "Keep the text of f.txt? | The file was deleted or moved by another program. This tab may be the only copy. | Save, Don't save, Cancel | 1", fmt.tprintf("restore off: %s", said))
			closed = wc_answer(a, &w, .Other)
			wc_chk(bad, closed && wc_tab(a, p) == nil, "Don't save: there is no file to read again, so the tab closes, and the window")
			wc_leave(a)
			// Save writes it back.
			b := wc_start(false)
			e := wc_open(b, p, "the only copy\n")
			plat.file_delete(p)
			doc_take_disk_report(e, plat.file_stamp(p), &t)
			wc_close(b, &w)
			closed = wc_answer(b, &w, .Primary)
			wc_chk(bad, closed && wc_disk(p) == "the only copy\n", "Save: the file is back, the window closes")
			wc_leave(b)
			// The file comes back while the question is up: nothing left to decide.
			c := wc_start(false)
			f := wc_open(c, p, "the only copy\n")
			keep := fmt.tprintf("%s\\moved.txt", store)
			plat.file_move(p, keep)
			doc_take_disk_report(f, plat.file_stamp(p), &t)
			wc_close(c, &w)
			up := question_active(c)
			plat.file_move(keep, p)
			doc_take_disk_report(f, plat.file_stamp(p), &t)
			closed = wc_frame(c, &w)
			wc_chk(bad, up && closed && !question_active(c), fmt.tprintf("moved back while the question shows: it goes, the window closes (%v)", closed))
			wc_leave(c)
			// A discard that cannot read the file again.
			g := wc_start(false)
			x := wc_open(g, p, "on disk\n")
			wc_type(x, "typed")
			wc_close(g, &w)
			h, _ := plat.file_hold_for_test(p, false)
			plat.file_delete(p)
			plat.file_release_for_test(h)
			plat.file_delete(p)
			closed = wc_answer(g, &w, .Other)
			wc_chk(bad, closed && wc_tab(g, p) == nil, "deleted between the question and Close without saving: the read fails, the tab closes, and the window")
			wc_leave(g)
		}
	}

	// The file is made again, as another one: the text in the tab is still the only copy.
	@(private = "file")
	wc_remade_part :: proc(bad: ^int) {
		fmt.println("-- 8c: deleted, and another file made at its path --")
		t: plat.Text
		for up in ([]bool{true, false}) {
			for ans in ([]Question_Answer{.Primary, .Other}) {
				store := wc_store("remade")
				p := fmt.tprintf("%s\\f.txt", store)
				a := wc_start(false)
				w: plat.Window
				d := wc_open(a, p, "the only copy\n")
				plat.file_delete(p)
				doc_take_disk_report(d, plat.file_stamp(p), &t)
				if up {wc_close(a, &w)}
				wc_write(p, "a new, different file\n")
				doc_take_disk_report(d, plat.file_stamp(p), &t)
				closed := wc_frame(a, &w) if up else wc_close(a, &w)
				said := strings.clone(wc_said(a), context.temp_allocator)
				keeps := !closed && wc_text(d) == "the only copy\n" && said == "Keep the text of f.txt? | Another program replaced the file. This tab may be the only copy of the old text. | Save, Don't save, Cancel | 1"
				wc_hold({.Confirm_Question} if ans == .Primary else nil)
				closed = wc_answer(a, &w, ans)
				want := "a new, different file\n"
				if ans == .Primary {
					// Over another program's file: asked, as every save of a changed one.
					wc_hold()
					closed = wc_answer(a, &w, .Other)
					want = "the only copy\n"
				}
				wc_chk(bad, keeps && closed && wc_disk(p) == want, fmt.tprintf("the question %s: about the text in the tab: %s; answered %v: %q on disk", "is up when the new file comes" if up else "comes after the new file", said, ans, wc_disk(p)))
				wc_leave(a)
			}
		}
	}

	// --- 8b: another program changed the file under an edit --------------------------------------
	@(private = "file")
	wc_changed_part :: proc(bad: ^int) {
		fmt.println("-- 8b: a tab with edits whose file another program changed --")
		t: plat.Text
		for restore in ([]bool{true, false}) {
			store := wc_store("changed-under")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start(restore)
			w: plat.Window
			d := wc_open(a, p, "mine\n")
			wc_type(d, "typed")
			wc_write(p, "theirs, longer\n")
			doc_take_disk_report(d, plat.file_stamp(p), &t)
			marked := d.disk_changed
			closed := wc_close(a, &w)
			if !restore {
				said := wc_said(a)
				closed = wc_answer(a, &w, .Other)
				wc_chk(bad, marked && strings.has_prefix(said, "Save changes to f.txt?") && closed && wc_text(d) == "theirs, longer\n" && wc_disk(p) == "theirs, longer\n", "restore off: asked; thrown away, the tab is the other program's version, which stays")
				wc_leave(a)
				continue
			}
			asked := a.question.asked
			wc_leave(a)
			b := wc_start()
			got := wc_shows(b)
			// The first poll of the next start, and a Save there: it must ask.
			e := wc_tab(b, p)
			wc_hold({.Confirm_Question})
			res := save_request(b, e, p, &w)
			wc_chk(bad, marked && closed && asked == 0 && got == `f.txt*:"mine\ntyped"` && res == .Asked && wc_disk(p) == "theirs, longer\n", fmt.tprintf("restore on: kept with no question: %s; a Save in the next start asks first (%v)", got, res))
			wc_free(b)
		}
	}

	// --- 8d: a file that another launch hands over while the question shows ------------------------
	@(private = "file")
	wc_handed_part :: proc(bad: ^int) {
		fmt.println("-- 8d: a file handed over while the question shows --")
		for noted in ([]bool{false, true}) {
			store := wc_store("handed")
			p, q := fmt.tprintf("%s\\a.txt", store), fmt.tprintf("%s\\second.txt", store)
			wc_write(q, "second\n")
			a := wc_start(false)
			w: plat.Window
			d := wc_open(a, p, "a\n")
			wc_type(d, "A")
			u := wc_untitled(a, "x") if noted else nil
			wc_close(a, &w)
			if noted {wc_answer(a, &w, .Other)} // a.txt's text may go
			plat.window_open_push(&w, transmute([]u8)q)
			closed := wc_answer(a, &w, .Other)
			stays := !closed && !w.should_close && !a.closing && !question_active(a) && wc_text(d) == "a\nA" && doc_unsaved(d)
			if u != nil {stays = stays && wc_text(u) == "x"}
			// The next frame takes the queue, as main.odin does.
			reqs: [plat.OPEN_QUEUE]string
			app_consume_open_requests(a, reqs[:plat.window_open_requests(&w, reqs[:])])
			plat.window_clear_open_requests(&w)
			opened := wc_tab(a, q) != nil && app_active(a) == wc_tab(a, q)
			closed = wc_close(a, &w)
			for !closed && question_active(a) {closed = wc_answer(a, &w, .Other)}
			wc_chk(bad, stays && opened && closed, fmt.tprintf("the last answer does not close over it: the window stays with every text (%v), the file opens in front (%v); closed again, it closes (%v)", stays, opened, closed))
			wc_leave(a)
		}
	}

	// --- 2e: a text that grows over the limit keeps its last good backup -----------------------------
	@(private = "file")
	wc_grown_part :: proc(bad: ^int) {
		fmt.println("-- 2e: a text that grew over the limit after its autosave --")
		backup_max = 32
		defer backup_max = BACKUP_MAX
		OLD :: "file\nsmall"
		for how in ([]string{"cancel, then a kill", "a sign-out, then a kill", "a forced end", "a crash", "Save", "Close without saving"}) {
			store := wc_store("grown")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start()
			w: plat.Window
			d := wc_open(a, p, "file\n")
			wc_type(d, "small")
			session_save(a)
			wc_type(d, " and now it is over the limit")
			session_save(a, true, time.tick_now()) // an autosave
			full := strings.clone(wc_text(d), context.temp_allocator)
			c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
			fine := true
			switch how {
			case "cancel, then a kill":
				fine = !wc_close(a, &w) && strings.contains(wc_said(a), WC_LARGE)
				wc_answer(a, &w, .Cancel)
				wc_free(a)
			case "a sign-out, then a kill":
				fine = !on_end_session(&c, false)
				wc_free(a)
			case "a forced end":
				fine = !on_end_session(&c, true)
				wc_free(a)
			case "a crash":
				wc_close(a, &w)
				emergency_prepare(a)
				fine = emergency_write(a)
				emergency_close()
				wc_free(a)
			case:
				wc_close(a, &w)
				fine = wc_answer(a, &w, .Primary if how == "Save" else .Other)
				wc_leave(a)
				got := wc_next()
				want := full if how == "Save" else "file\n"
				wc_chk(bad, fine && wc_disk(p) == want && got == fmt.tprintf("f.txt:%q", want) && wc_copies(store, OLD) == 0, fmt.tprintf("%s: the answer is final, and the older backup is gone: %s", how, got))
				continue
			}
			got := wc_next()
			// (The journal has the real limit, so here it holds the whole text.)
			wc_chk(bad, fine && strings.contains(got, fmt.tprintf("*:%q", full if how == "a crash" else OLD)), fmt.tprintf("%s: the last good backup is in the next start: %s", how, got))
		}
	}

	// The same crash at the real limit: the journal does not hold the text either.
	@(private = "file")
	wc_grown_crash_part :: proc(bad: ^int) {
		fmt.println("-- 2f: over the real limit after its autosave, then a crash --")
		wc_store("grown-crash")
		a := wc_start()
		w: plat.Window
		body := make([]u8, BACKUP_MAX - 4)
		for &c in body {c = 'x'}
		d := new(Document)
		doc_from_content_into(d, body, "", .UTF8)
		app_activate(a, app_add(a, d))
		saved := session_save(a)
		wc_type(d, "over it")
		asked := !wc_close(a, &w)
		emergency_prepare(a)
		wrote := emergency_write(a)
		emergency_close()
		wc_free(a)
		b := wc_start()
		n := 0
		for x in b.docs {if x != nil && doc_unsaved(x) && x.pt.length == BACKUP_MAX - 4 {n += 1}}
		wc_chk(bad, saved && asked && wrote && n == 1, fmt.tprintf("asked, then a crash: the older text is in the next start, once (%d)", n))
		wc_free(b)
	}

	// --- 3b: many held backups, one waiting time -------------------------------------------------------
	@(private = "file")
	wc_budget_part :: proc(bad: ^int) {
		fmt.println("-- 3b: another program holds every backup file --")
		N :: 20
		wc_store("budget")
		a := wc_start()
		w: plat.Window
		for k in 0 ..< N {wc_untitled(a, fmt.tprintf("text %d", k))}
		session_save(a)
		hs: [N]rawptr
		dir, _ := session_dir()
		for k in 0 ..< N {hs[k], _ = plat.file_hold_for_test(fmt.tprintf("%s\\backups\\backup-%d", dir, k), false)}
		for d in a.docs {if d != nil && d.pt.length > 0 {wc_type(d, " more")}}
		t0 := time.tick_now()
		closed := wc_close(a, &w)
		ms := time.duration_milliseconds(time.tick_since(t0))
		asked := a.question.asked
		for h in hs {plat.file_release_for_test(h)}
		wc_leave(a)
		got := wc_next()
		all := true
		for k in 0 ..< N {all = all && strings.contains(got, fmt.tprintf(`text %d more*:"text %d more"`, k, k))}
		wc_chk(bad, closed && asked == 0 && all && ms < 3000, fmt.tprintf("%d held: %.0f ms (300 ms each before), no question (%d), every text kept (%v)", N, ms, asked, all))
	}

	// --- the rows that three planted bugs got past --------------------------------------------------------
	@(private = "file")
	wc_gaps_part :: proc(bad: ^int) {
		fmt.println("-- the gaps: over the limit and forced; emptied; nothing but clean tabs --")
		{
			// The next start refuses to open a Recovered file over the limit, so the forced
			// end must not make one and call the text kept.
			backup_max = 32
			defer backup_max = BACKUP_MAX
			store := wc_store("gap-large")
			a := wc_start(false)
			wc_untitled(a, "0123456789012345678901234567890123456789")
			c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
			kept := on_end_session(&c, true)
			names, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
			wc_chk(bad, !kept && len(names) == 0, fmt.tprintf("Restore session off, over the limit, the end forced: not kept, and not said to be (%v, %d files)", kept, len(names)))
			wc_free(a)
		}
		{
			store := wc_store("gap-emptied")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start(false)
			w: plat.Window
			d := wc_open(a, p, "text\n")
			doc_replace_range(d, 0, d.pt.length, nil)
			closed := wc_close(a, &w)
			said := strings.clone(wc_said(a), context.temp_allocator)
			done := wc_answer(a, &w, .Primary)
			wc_chk(bad, !closed && strings.has_prefix(said, "Save changes to f.txt?") && done && wc_disk(p) == "", fmt.tprintf("a file tab emptied and not saved: asked: %s", said))
			wc_leave(a)
		}
		{
			store := wc_store("gap-clean")
			a := wc_start()
			wc_open(a, fmt.tprintf("%s\\f.txt", store), "text\n")
			c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
			yes := on_end_session(&c, false)
			wc_free(a) // ended at once
			got := wc_next()
			wc_chk(bad, yes && got == `f.txt:"text\n"`, fmt.tprintf("only clean tabs: a sign-out writes the session: %s", got))
		}
	}

	// --- 9: the text changes between an answer and the close -------------------------------------
	@(private = "file")
	wc_typed_part :: proc(bad: ^int) {
		fmt.println("-- 9: typed between the last answer and the close --")
		store := wc_store("typed")
		p := fmt.tprintf("%s\\f.txt", store)
		a := wc_start(false)
		w: plat.Window
		d := wc_open(a, p, "f\n")
		wc_type(d, "one")
		wc_close(a, &w)
		question_answer(a, .Primary)
		question_pump(a, &w)
		window_close_settle(a, &w, true)
		going := w.should_close && !doc_unsaved(d)
		wc_type(d, "two") // in the same message batch as the answer
		stays := window_close_request(a, &w, true, true)
		wc_chk(bad, going && stays && !w.should_close && question_active(a) && wc_text(d) == "f\nonetwo" && wc_disk(p) == "f\none", fmt.tprintf("the gate runs again and asks about the new text (%v): %s", stays, wc_said(a)))
		wc_answer(a, &w, .Cancel)
		// Changed under the question: the discard is asked again, not run.
		wc_close(a, &w)
		wc_type(d, "three")
		closed := wc_answer(a, &w, .Other)
		wc_chk(bad, !closed && question_active(a) && wc_text(d) == "f\nonetwothree", "the text changed while the question showed: Close without saving asks again")
		closed = wc_answer(a, &w, .Other)
		wc_chk(bad, closed && wc_disk(p) == "f\none", "...and then it runs")
		wc_leave(a)
	}

	// --- the questions a Save raises ----------------------------------------------------------------
	@(private = "file")
	wc_chain_part :: proc(bad: ^int) {
		fmt.println("-- 2b: a Save that raises a question of its own --")
		// Two tabs at risk; the first is Windows-1252 and now holds a character that
		// has no form there. How the second question is answered:
		for ans in ([]Question_Answer{.Primary, .Other, .Cancel}) {
			store := wc_store("lossy")
			p, q := fmt.tprintf("%s\\old.txt", store), fmt.tprintf("%s\\two.txt", store)
			a := wc_start(false)
			w: plat.Window
			d := wc_open(a, p, "caf\xe9 ")
			doc_insert_text(d, transmute([]u8)string("\u2192"))
			e := wc_open(a, q, "two\n")
			wc_type(e, "2")
			wc_close(a, &w)
			wc_hold({.Confirm_Lossy_Encoding})
			wc_answer(a, &w, .Primary)
			hd := question_head(a)
			next := hd != nil && hd.kind == .Lossy_Encoding && len(a.question.queue) == 2 && wc_front(a) && app_active(a) == d
			wc_hold()
			closed := wc_answer(a, &w, ans)
			if ans == .Cancel {
				wc_chk(bad, next && !closed && !a.closing && !question_active(a) && doc_unsaved(d) && doc_unsaved(e), fmt.tprintf("the encoding question comes next, about the same tab (%v); Cancel there ends the close", next))
				wc_free(a)
				continue
			}
			wrote := wc_disk(p)
			head2 := question_head(a) != nil && question_head(a).gen == e.gen && wc_tab(a, p) != nil
			closed = wc_answer(a, &w, .Primary)
			wc_leave(a)
			wc_chk(bad, next && head2 && closed && (wrote == "\u2192caf\u00e9 " || wrote == "caf\u00e9 \u2192" || strings.contains(wrote, "caf\xe9")) && wc_disk(q) == "two\n2", fmt.tprintf("the encoding question comes next (%v), answered %v: saved as %q, the tab stays, then two.txt (%v), then closed (%v)", next, ans, wrote, head2, closed))
		}
		// Another program changed the file: the changed-on-disk question, its Save as
		// dialog canceled, and Save over it.
		for over in ([]bool{false, true}) {
			store := wc_store("changed")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start(false)
			w: plat.Window
			d := wc_open(a, p, "mine\n")
			wc_type(d, "typed")
			wc_write(p, "theirs, longer\n")
			wc_close(a, &w)
			wc_hold({.Confirm_Question})
			wc_answer(a, &w, .Primary)
			hd := question_head(a)
			next := hd != nil && hd.kind == .Save_Changed
			plat.drive_dialog_clear() // Save as...: the dialog's default is Cancel
			closed := wc_answer(a, &w, .Other if over else .Primary)
			if over {
				wc_chk(bad, next && closed && wc_disk(p) == "mine\ntyped", fmt.tprintf("changed on disk (%v), Save over it: written, closed (%v)", next, closed))
				wc_leave(a)
			} else {
				wc_chk(bad, next && !closed && !a.closing && !question_active(a) && wc_disk(p) == "theirs, longer\n" && doc_unsaved(d), "changed on disk, Save as…, the dialog canceled: the close ends, both texts are there")
				wc_free(a)
			}
		}
	}

	// --- a question that is up when the close comes -----------------------------------------------------
	@(private = "file")
	wc_open_question_part :: proc(bad: ^int) {
		fmt.println("-- 16: another question is up when the close comes --")
		for restore in ([]bool{true, false}) {
			store := wc_store("up")
			p := fmt.tprintf("%s\\f.txt", store)
			a := wc_start(restore)
			w: plat.Window
			d := wc_open(a, p, "f\n")
			wc_type(d, "typed")
			wc_hold()
			question_ask(a, Question{kind = .Reload}, d)
			question_answer(a, .Primary) // Reload, in the same message batch as the close
			closed := wc_close(a, &w)
			if restore {
				wc_leave(a)
				got := wc_next()
				wc_chk(bad, closed && got == `f.txt*:"f\ntyped"`, fmt.tprintf("restore on: its answer does not run, the window closes, the text is kept: %s", got))
				continue
			}
			one := !closed && question_active(a) && question_head(a).kind == .Close_Tab && len(a.question.queue) == 1 && wc_text(d) == "f\ntyped"
			// The X again, with an answer recorded in the same batch.
			question_answer(a, .Other)
			closed = wc_close(a, &w)
			still := !closed && question_active(a) && len(a.question.queue) == 1 && wc_text(d) == "f\ntyped"
			closed = wc_answer(a, &w, .Primary)
			wc_chk(bad, one && still && closed && wc_disk(p) == "f\ntyped", fmt.tprintf("restore off: it gives way to the close's (%v); a second close asks again and runs nothing (%v); Save closes (%v)", one, still, closed))
			wc_leave(a)
		}
	}

	// --- after a Cancel, the window goes on -------------------------------------------------------------
	@(private = "file")
	wc_after_cancel_part :: proc(bad: ^int) {
		fmt.println("-- 2c: a canceled close, then the ordinary life of the tabs it kept --")
		backup_max = 32
		defer backup_max = BACKUP_MAX
		big :: "0123456789012345678901234567890123456789\n"
		store := wc_store("goon")
		a := wc_start()
		w: plat.Window
		wc_open(a, fmt.tprintf("%s\\big.log", store), big)
		wc_type(app_active(a), "EDIT")
		p := fmt.tprintf("%s\\f.txt", store)
		d := wc_open(a, p, "f\n")
		wc_type(d, "one")
		u := wc_untitled(a, "scratch")
		session_save(a) // both named
		wc_block(store, "backups", true)
		wc_type(d, " two")
		wc_type(u, " two")
		wc_close(a, &w)
		wc_answer(a, &w, .Cancel)
		rd, ru := strings.clone(d.recovered_file, context.temp_allocator), strings.clone(u.recovered_file, context.temp_allocator)
		wc_chk(bad, !w.should_close && wc_disk(rd) == "f\none two" && wc_disk(ru) == "scratch two", "canceled at big.log: the two small texts are in the Recovered folder")
		// Autosaves while nothing works: neither file goes, and nothing older is named.
		wc_type(d, " three")
		session_save(a, true, time.tick_now())
		wc_chk(bad, d.backup_failed && !u.backup_failed && wc_disk(rd) == "f\none two" && wc_disk(ru) == "scratch two", "edited, the autosave fails: the text of the close is still in its file")
		// The folder works again: each text goes back to one home.
		wc_block(store, "backups", false)
		session_save(a)
		wc_chk(bad, wc_disk(rd) == "<missing>" && wc_copies(store, "f\none two three") == 1 && wc_copies(store, "scratch two") == 1, "the backups work again: the edited text is backed up and its Recovered file goes; the other stays in its file")
		wc_type(u, " more")
		session_save(a)
		got := wc_next() // killed here
		wc_chk(bad, wc_disk(ru) == "<missing>" && strings.has_suffix(got, `f.txt*:"f\none two three", scratch two more*:"scratch two more"`), fmt.tprintf("killed: each text once: %s", got))
		wc_free(a)
	}

	// A text that a canceled close put in the Recovered folder, then thrown away: it
	// must not come back.
	@(private = "file")
	wc_thrown_part :: proc(bad: ^int) {
		fmt.println("-- 2d: kept by a canceled close, then thrown away --")
		backup_max = 32
		defer backup_max = BACKUP_MAX
		for how in ([]string{"Reload from Disk", "Close without saving, at the next close", "a reload that fails"}) {
			store := wc_store("thrown")
			a := wc_start()
			w: plat.Window
			p, q := fmt.tprintf("%s\\f.txt", store), fmt.tprintf("%s\\g.txt", store)
			d := wc_open(a, p, "f\n")
			wc_type(d, "typed")
			wc_block(store, "backups", true)
			g := wc_open(a, q, "0123456789012345678901234567890123456789\n")
			wc_type(g, "over the limit, so it is asked about")
			wc_close(a, &w)
			wc_answer(a, &w, .Cancel)
			file := strings.clone(d.recovered_file, context.temp_allocator)
			held := wc_disk(file) == "f\ntyped"
			wc_hold()
			switch how {
			case "Reload from Disk":
				question_ask(a, Question{kind = .Reload}, d)
				question_answer(a, .Primary)
				question_pump(a, &w)
			case "a reload that fails":
				keep := fmt.tprintf("%s\\moved.txt", store)
				plat.file_move(p, keep)
				question_ask(a, Question{kind = .Reload}, d)
				question_answer(a, .Primary)
				question_pump(a, &w)
				wc_chk(bad, held && wc_text(d) == "f\ntyped" && wc_disk(file) == "f\ntyped", fmt.tprintf("%s: the tab keeps its text, and the copy on disk stays", how))
				wc_free(a)
				continue
			case:
				wc_type(d, " more")
				wc_restore(a, false)
				wc_close(a, &w)
				wc_answer(a, &w, .Other)
				held = held && wc_disk(file) == "f\ntyped" // g.txt is still asked about
				wc_answer(a, &w, .Other)
			}
			wc_chk(bad, held && wc_text(d) == "f\n" && !doc_unsaved(d) && wc_disk(file) == "<missing>", fmt.tprintf("%s: the tab is its file again, and the copy (%v) is gone", how, held))
			wc_free(a)
		}
	}

	// --- 10: Restart now ------------------------------------------------------------------------------------
	@(private = "file")
	wc_restart_part :: proc(bad: ^int) {
		fmt.println("-- 10: Restart now --")
		store := wc_store("restart")
		exe := fmt.aprintf("%s\\nothing-here.exe", store)
		g_update_test_target = exe
		backup_max = 32
		defer {
			g_update_test_target = ""
			backup_max = BACKUP_MAX
			plat.exit_restart_disarm()
		}
		for how in ([]string{"cancel", "save fails", "save"}) {
			a := wc_start()
			w: plat.Window
			p := fmt.tprintf("%s\\big-%s.log", store, how)
			d := wc_open(a, p, "0123456789012345678901234567890123456789\n")
			wc_type(d, "EDIT")
			a.update.stage = .Ready
			update_restart(a, nil)
			armed := plat.exit_restart_command_for_test() != ""
			w.should_close = true
			closed := wc_frame(a, &w)
			waiting := !closed && question_active(a) && plat.exit_restart_command_for_test() != ""
			h: rawptr
			if how == "save fails" {h, _ = plat.file_hold_for_test(p, false)}
			closed = wc_answer(a, &w, .Cancel if how == "cancel" else .Primary)
			plat.file_release_for_test(h)
			cmd := plat.exit_restart_command_for_test()
			if how == "save" {
				wc_chk(bad, armed && waiting && closed && cmd != "", fmt.tprintf("the question is answered with Save: the window closes, and the restart stands (%s)", cmd))
			} else {
				// A later, ordinary close must not start Newtpad again.
				w.should_close = true
				wc_frame(a, &w)
				closed = wc_answer(a, &w, .Primary)
				wc_chk(bad, armed && waiting && cmd == "" && closed && plat.exit_restart_command_for_test() == "", fmt.tprintf("%s: the restart is off, and a later close that goes through does not start Newtpad (%q)", how, cmd))
			}
			plat.exit_restart_disarm()
			wc_leave(a)
		}
		// Another launch hands over a file in the same frame: the window stays for it, and
		// the user, who asked for a restart, is told why there was none.
		for restart in ([]bool{true, false}) {
			a := wc_start()
			w: plat.Window
			wc_open(a, fmt.tprintf("%s\\small.log", store), "text\n")
			a.update.stage = .Ready
			if restart {update_restart(a, nil)}
			w.should_close, w.open_count = true, 1
			closed := wc_frame(a, &w)
			said := strings.has_prefix(a.notice, "Newtpad did not restart, because a file was opened.")
			wc_chk(bad, !closed && said == restart && plat.exit_restart_command_for_test() == "", fmt.tprintf("a file is handed over (restart asked for: %v): the window stays, no restart is left waiting, and it says %q", restart, a.notice))
			w.open_count = 0
			plat.exit_restart_disarm()
			wc_leave(a)
		}
	}

	// "Restart now" over two tabs, the first answered "Close without saving".
	@(private = "file")
	wc_restart_marks_part :: proc(bad: ^int) {
		fmt.println("-- 10b: Restart now, Close without saving on the first of two tabs --")
		big :: "0123456789012345678901234567890123456789\n"
		store := wc_store("restart2")
		g_update_test_target = fmt.aprintf("%s\\nothing-here.exe", store)
		backup_max = 32
		defer {
			g_update_test_target = ""
			backup_max = BACKUP_MAX
			plat.exit_restart_disarm()
		}
		for second in ([]Question_Answer{.Cancel, .Other}) {
			a := wc_start()
			w: plat.Window
			d1 := wc_open(a, fmt.tprintf("%s\\a.log", store), big)
			d2 := wc_open(a, fmt.tprintf("%s\\b.log", store), big)
			wc_type(d1, "A")
			wc_type(d2, "B")
			a.update.stage = .Ready
			update_restart(a, nil)
			w.should_close = true
			wc_frame(a, &w)
			wc_answer(a, &w, .Other)
			waits := question_active(a) && wc_text(d1) == big + "A" && plat.exit_restart_command_for_test() != ""
			closed := wc_answer(a, &w, second)
			armed := plat.exit_restart_command_for_test() != ""
			if second == .Cancel {
				wc_chk(bad, waits && !closed && !armed && wc_text(d1) == big + "A" && doc_unsaved(d1), "Cancel at the second: no restart, and the first keeps its text")
			} else {
				wc_chk(bad, waits && closed && armed && !doc_unsaved(d1) && !doc_unsaved(d2), "Close without saving at the second too: the window closes, and the restart stands")
			}
			plat.exit_restart_disarm()
			wc_free(a)
		}
	}

	// --- 12: sign-out ------------------------------------------------------------------------------------------
	@(private = "file")
	wc_signout_part :: proc(bad: ^int) {
		fmt.println("-- 12: sign-out --")
		query :: proc(a: ^App, ending := false, owns := true) -> bool {
			c := End_Session_Ctx{app = a, owns = owns, can_sweep = true}
			return on_end_session(&c, ending)
		}
		{
			store := wc_store("so")
			a := wc_start()
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
			wc_type(d, "typed")
			yes := query(a)
			got := wc_next() // ended at once
			wc_chk(bad, yes && !session_risk_known(a, true) && got == `f.txt*:"f\ntyped"`, fmt.tprintf("a small unsaved tab: yes, and it is on disk: %s", got))
			// Every way of writing gone, and nothing has failed before: only the attempt
			// can know it.
			wc_block(store, "backups", true)
			wc_block(store, "recovered", true)
			wc_type(d, " more")
			calm := !session_risk_known(a, true)
			no := !query(a)
			wc_chk(bad, calm && no && session_risk_known(a, true), "nothing can be written: no, although no reason was known before")
			wc_block(store, "recovered", false)
			yes = query(a)
			got = wc_next()
			wc_chk(bad, yes && strings.contains(got, `Recovered - f.txt*:"f\ntyped more"`), fmt.tprintf("the Recovered folder works: yes, and it is there: %s", got))
			wc_free(a)
			wc_block(store, "backups", false)
		}
		{
			// session.txt alone fails: a backup that nothing names is not kept.
			store := wc_store("so-txt")
			a := wc_start()
			wc_untitled(a, "typed")
			wc_block_txt(store, true)
			wc_block(store, "recovered", true)
			no := !query(a)
			wc_chk(bad, no && wc_copies(store, "typed") == 1, "the backup is written and session.txt is not: no")
			wc_free(a)
			wc_block_txt(store, false)
		}
		for off in ([]bool{true, false}) {
			// At risk: Restore session off; or no store. Refused; a Cancel; refused again;
			// then the end is forced, and the next start shows the text.
			store := wc_store("so-forced")
			a := wc_start(!off)
			w: plat.Window
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
			wc_type(d, "typed")
			owns := off
			known := session_risk_known(a, owns)
			n1 := !query(a, false, owns)
			wc_close(a, &w, owns)
			wc_answer(a, &w, .Cancel, owns)
			n2 := !query(a, false, owns) && w.end_session_block
			forced := query(a, true, owns)
			wc_free(a)
			got := wc_next(!off)
			wc_chk(bad, known && n1 && n2 && forced && strings.contains(got, `Recovered - f.txt*:"f\ntyped"`), fmt.tprintf("%s: no (%v), after a Cancel no again (%v); forced, the next start has the text: %s", "Restore session off" if off else "no store", n1, n2, got))
		}
		{
			// An open grid cell is text too, and a tab over the limit does not stop the
			// others from being written.
			backup_max = 32
			defer backup_max = BACKUP_MAX
			store := wc_store("so-large")
			a := wc_start()
			d := wc_open(a, fmt.tprintf("%s\\big.log", store), "0123456789012345678901234567890123456789\n")
			wc_type(d, "EDIT")
			wc_untitled(a, "small")
			known := session_risk_known(a, true)
			no := !query(a)
			end := query(a, true)
			wc_free(a)
			got := wc_next()
			wc_chk(bad, known && no && !end && strings.contains(got, `small*:"small"`) && !strings.contains(got, "EDIT"), fmt.tprintf("over the limit: no; forced, the small text is kept and the large edit is not: %s", got))
		}
	}

	// --- 19: a window with a store of its own ----------------------------------------------------------------------
	@(private = "file")
	wc_window_store_part :: proc(bad: ^int) {
		fmt.println("-- 19: a torn-off window's store --")
		for restore in ([]bool{true, false}) {
			store := wc_store("torn")
			a := new(App)
			a.settings = settings_default()
			wc_restore(a, restore)
			if !session_use_window_store() {
				wc_chk(bad, false, "a window store")
				return
			}
			w: plat.Window
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
			wc_type(d, "typed")
			wc_untitled(a, "scratch")
			closed := wc_close(a, &w)
			asked := a.question.asked
			for !closed && asked > 0 && question_active(a) {closed = wc_answer(a, &w, .Other)}
			wc_leave(a)
			session_release_window_store()
			session_window_store_forget_for_test()
			got := wc_next(restore)
			if restore {
				wc_chk(bad, closed && asked == 0 && got == `f.txt*:"f\ntyped", scratch*:"scratch"`, fmt.tprintf("restore on: no question; the next primary adopts both: %s", got))
			} else {
				wc_chk(bad, closed && asked == 2 && !strings.contains(got, "typed") && !strings.contains(got, "scratch"), fmt.tprintf("restore off: asked about both (%d); thrown away, they do not come back: %s", asked, got))
			}
		}
	}

	// --- 13: a window with no store ----------------------------------------------------------------------------------
	@(private = "file")
	wc_nostore_part :: proc(bad: ^int) {
		fmt.println("-- 13: a window with no store --")
		store := wc_store("nostore")
		a := new(App)
		a.settings = settings_default()
		w: plat.Window
		d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
		wc_type(d, "typed")
		closed := wc_close(a, &w, false)
		said := wc_said(a)
		txt, _ := plat.path_exists(fmt.tprintf("%s\\session.txt", store))
		wc_chk(bad, !closed && said == "Save changes to f.txt? | " + WC_ORDINARY + " | Save, Close without saving, Cancel | 1" && !txt, fmt.tprintf("asked, and nothing is written into another process's store: %s", said))
		closed = wc_answer(a, &w, .Primary, false)
		wc_chk(bad, closed && wc_disk(d.path) == "f\ntyped", "Save: written, closed")
		wc_leave(a, false)
		// The window is gone (WM_DESTROY): no question can be answered.
		b := new(App)
		b.settings = settings_default()
		w = {}
		w.destroyed = true
		wc_untitled(b, "typed")
		closed = wc_close(b, &w, false)
		wc_leave(b, false)
		got := wc_next()
		wc_chk(bad, closed && strings.contains(got, `Recovered - typed*:"typed"`), fmt.tprintf("the window itself destroyed: the loop ends, and the text is in the Recovered folder: %s", got))
	}

	// --- 13b: the store cannot be looked up, or there is no memory for a text --------------------------------

	// The folder variable set, and not readable: longer than any folder (plat.env_read).
	@(private = "file")
	wc_lose_store :: proc(store: string, on: bool) {
		os.set_env("NEWTPAD_SESSION_DIR", strings.repeat("x", 5000, context.temp_allocator) if on else store)
	}

	// The temp allocator with every request of WC_REFUSE_FROM bytes or more refused: the
	// copy of a large text, and nothing smaller (a path must never come out broken).
	@(private = "file")
	WC_REFUSE_FROM :: 64 * 1024
	@(private = "file")
	wc_refuse_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		under := (^mem.Allocator)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if size >= WC_REFUSE_FROM {return nil, .Out_Of_Memory}
		}
		return under.procedure(under.data, mode, size, alignment, old, old_size, loc)
	}

	@(private = "file")
	wc_lookup_part :: proc(bad: ^int) {
		fmt.println("-- 13b: the store cannot be looked up; no memory for a text --")
		{
			// At the start: no store of either kind, so the window is one with no store.
			store := wc_store("lookup-start")
			wc_lose_store(store, true)
			main_store, _ := session_take_store(true, false)
			owns := main_store || session_owns_window_store()
			a := new(App)
			a.settings = settings_default()
			w: plat.Window
			wc_untitled(a, "typed")
			closed := wc_close(a, &w, owns)
			said := wc_said(a)
			closed_after := wc_answer(a, &w, .Other, owns)
			wc_leave(a, owns)
			wc_lose_store(store, false)
			ex, _ := plat.path_exists(fmt.tprintf("%s\\session.txt", store))
			wc_chk(bad, !owns && !closed && closed_after && !ex && strings.has_prefix(said, "Save changes to “typed”?"), fmt.tprintf("at the start: a window with no store (owns %v), which asks and writes nothing: %s", owns, said))
		}
		{
			// While it runs, for a moment. Restore session was off at the start, so an
			// older session's backup is reserved: it must live through this.
			store := wc_store("lookup-run")
			b := wc_start()
			wc_untitled(b, "from the older session")
			session_save(b)
			wc_free(b)
			a := wc_start(false)
			wc_restore(a, true)
			w: plat.Window
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), "f\n")
			wc_type(d, "one")
			session_save(a)
			held := wc_copies(store, "from the older session") == 1
			wc_lose_store(store, true)
			same := !wc_close(a, &w) // on disk, but what the next start does is not known
			wc_answer(a, &w, .Cancel)
			wc_type(d, " two")
			closed := wc_close(a, &w)
			said := strings.clone(wc_said(a), context.temp_allocator)
			wc_answer(a, &w, .Cancel)
			wc_lose_store(store, false)
			session_save(a)
			still := wc_copies(store, "from the older session") == 1
			closed_after := wc_close(a, &w)
			asked := a.question.asked
			wc_leave(a)
			got := wc_next()
			wc_chk(bad, same && !closed && strings.contains(said, WC_ORDINARY) && closed_after && asked == 2 && strings.contains(got, `f.txt*:"f\none two"`), fmt.tprintf("while it runs: asked, because the setting cannot be read either (%v): %s; the folder is back: kept: %s", same, said, got))
			wc_chk(bad, held && still && strings.contains(got, `"from the older session"`), fmt.tprintf("...and the older session's reserved backup is still there (%v, then %v)", held, still))
		}
		{
			store := wc_store("memory")
			a := wc_start()
			w: plat.Window
			text := strings.repeat("0123456789abcde\n", 8192, context.temp_allocator) // 128 KB
			d := wc_open(a, fmt.tprintf("%s\\f.txt", store), text)
			wc_type(d, "EDIT")
			wc_untitled(a, "small")
			closed: bool
			{
				temp := context.temp_allocator
				context.temp_allocator = {wc_refuse_proc, &temp}
				closed = wc_close(a, &w)
			}
			said := strings.clone(wc_said(a), context.temp_allocator)
			wc_answer(a, &w, .Cancel)
			whole := wc_text(d)[len(text):] == "EDIT"
			closed_after := wc_close(a, &w)
			wc_leave(a)
			b := wc_start()
			e := wc_tab(b, fmt.tprintf("%s\\f.txt", store))
			back := e != nil && doc_unsaved(e) && e.pt.length == len(text) + 4
			wc_chk(bad, !closed && whole && strings.contains(said, WC_FAILED) && closed_after && back, fmt.tprintf("no memory for a copy of the text: asked (%v): %s; with memory again: kept whole (%v)", !closed, said, back))
			wc_free(b)
		}
	}

	// --- more questions than the queue holds ------------------------------------------------------------------------------
	@(private = "file")
	wc_many_part :: proc(bad: ^int) {
		fmt.println("-- 7b: 70 tabs at risk --")
		wc_store("many")
		a := wc_start(false)
		w: plat.Window
		for k in 0 ..< 70 {wc_untitled(a, fmt.tprintf("text %d", k))}
		closed := wc_close(a, &w)
		n := 0
		for !closed && question_active(a) && n < 200 {
			wc_hold()
			closed = wc_answer(a, &w, .Other)
			n += 1
		}
		wc_chk(bad, closed && n == 70, fmt.tprintf("each is asked about once (%d), and the window closes (%v)", n, closed))
		wc_leave(a)
	}

	// --- 15: cost ----------------------------------------------------------------------------------------------------------------
	@(private = "file")
	wc_cost_part :: proc(bad: ^int) {
		fmt.println("-- 15: cost --")
		{
			wc_store("frame")
			a := wc_start()
			for k in 0 ..< 400 {
				d := new(Document)
				doc_from_content_into(d, transmute([]u8)strings.clone("text"), "", .UTF8)
				app_add(a, d)
			}
			t0 := time.tick_now()
			n := 0
			for _ in 0 ..< 1000 {if session_risk_known(a, true) {n += 1}}
			us := time.duration_microseconds(time.tick_since(t0)) / 1000
			// 60 Hz is 16,667 us a frame; a disk access per tab would cost thousands.
			wc_chk(bad, n == 0 && us < 100, fmt.tprintf("the sign-out check, 400 unsaved tabs: %.2f us a frame", us))
			wc_free(a)
		}
		{
			store := wc_store("forty")
			a := wc_start()
			w: plat.Window
			body := strings.repeat("x", 100 * 1024, context.temp_allocator)
			for k in 0 ..< 40 {wc_type(wc_open(a, fmt.tprintf("%s\\f%d.txt", store, k), body), "EDIT")}
			t0 := time.tick_now()
			closed := wc_close(a, &w)
			gate := time.duration_milliseconds(time.tick_since(t0))
			s0 := plat.file_stamp(fmt.tprintf("%s\\backups\\backup-7", store))
			t0 = time.tick_now()
			session_save(a, true)
			second := time.duration_milliseconds(time.tick_since(t0))
			s1 := plat.file_stamp(fmt.tprintf("%s\\backups\\backup-7", store))
			wc_chk(bad, closed && a.question.asked == 0 && s0.ok && s0.mtime == s1.mtime, fmt.tprintf("40 unsaved tabs of 100 KB: the gate %.0f ms, the save on the way out %.0f ms, which writes no backup again", gate, second))
			wc_leave(a)
		}
	}

	// --- random ---------------------------------------------------------------------------------------------------------------------

	@(private = "file")
	wc_n_closed, wc_n_canceled, wc_n_asked, wc_n_ended, wc_n_undone: int

	@(private = "file")
	wc_counts :: proc(runs: int) -> string {
		return fmt.tprintf("%d runs: %d closes went through, %d were canceled (%d of them with a text already answered away), %d questions; %d sign-outs and crashes", runs, wc_n_closed, wc_n_canceled, wc_n_undone, wc_n_asked, wc_n_ended)
	}

	@(private = "file")
	Wc_Rng :: struct {
		s: u64,
	}
	@(private = "file")
	wc_rnd :: proc(r: ^Wc_Rng, n: int) -> int {
		r.s ~= r.s << 13
		r.s ~= r.s >> 7
		r.s ~= r.s << 17
		return int(r.s % u64(n))
	}

	// One text the user has and has not thrown away.
	@(private = "file")
	Wc_Owed :: struct {
		text: string, // heap
		path: string, // heap
	}

	@(private = "file")
	Wc_Thrown :: struct {
		gen:  u64,
		text: string, // heap
	}

	@(private = "file")
	wc_owed :: proc(a: ^App) -> (owed: [dynamic]Wc_Owed) {
		for x in a.docs {
			if x != nil && doc_unsaved(x) && x.pt.length > 0 {append(&owed, Wc_Owed{strings.clone(wc_text(x)), strings.clone(x.path)})}
		}
		return
	}

	@(private = "file")
	wc_owed_free :: proc(owed: ^[dynamic]Wc_Owed) {
		for o in owed {delete(o.text);delete(o.path)}
		delete(owed^)
	}

	// The first text that is neither an unsaved tab of this start nor its file's own
	// content, or "".
	@(private = "file")
	wc_missing :: proc(a: ^App, owed: []Wc_Owed) -> string {
		next: for o in owed {
			for x in a.docs {if x != nil && doc_unsaved(x) && wc_text(x) == o.text {continue next}}
			if o.path != "" && wc_disk(o.path) == o.text {continue}
			return fmt.aprintf("%q (%s) is gone", o.text, o.path)
		}
		return ""
	}

	@(private = "file")
	wc_random_one :: proc(bad: ^int, seed: u64, loud: bool) {
		r := Wc_Rng{seed * 0x9E3779B97F4A7C15 | 1}
		steps := strings.builder_make()
		defer strings.builder_destroy(&steps)
		say :: proc(sb: ^strings.Builder, loud: bool, s: string) {
			fmt.sbprintf(sb, "%s; ", s)
			if loud {fmt.printfln("       %s", s)}
		}
		store := wc_store("rnd")
		restore := wc_rnd(&r, 4) != 0
		backup_max = 60
		defer backup_max = BACKUP_MAX
		a := wc_start(restore)
		w: plat.Window
		blocked: [2]bool // backups, recovered
		folders := [2]string{"backups", "recovered"}
		txt := false
		token, files := 0, 0
		fail := ""
		loop: for step in 0 ..< 40 {
			free_all(context.temp_allocator)
			live := make([dynamic]^Document, 0, 16, context.temp_allocator)
			for d in a.docs {if d != nil {append(&live, d)}}
			d := live[wc_rnd(&r, len(live))]
			token += 1
			switch wc_rnd(&r, 14) {
			case 0:
				files += 1
				p := fmt.tprintf("%s\\f%d.txt", store, files)
				wc_open(a, p, fmt.tprintf("file %d\n", files))
				say(&steps, loud, fmt.tprintf("open f%d", files))
			case 1:
				wc_untitled(a, fmt.tprintf("[%d]", token))
				say(&steps, loud, fmt.tprintf("new [%d]", token))
			case 2, 3, 4:
				wc_type(d, fmt.tprintf("[%d]", token))
				say(&steps, loud, fmt.tprintf("type [%d] in %s (%d bytes)", token, doc_display_name(d), d.pt.length))
			case 5:
				doc_undo(d)
				say(&steps, loud, fmt.tprintf("undo in %s", doc_display_name(d)))
			case 6, 7:
				ok := session_save(a, true, time.tick_now())
				say(&steps, loud, fmt.tprintf("autosave %v", ok))
			case 8:
				if d.path != "" {
					doc_save(d, d.path)
					say(&steps, loud, fmt.tprintf("save %s", doc_display_name(d)))
				}
			case 9:
				k := wc_rnd(&r, 4)
				if k == 3 {
					restore = !restore
					wc_restore_file(restore)
					say(&steps, loud, fmt.tprintf("another window: Restore session %v", restore))
				} else if k == 2 {
					txt = !txt
					wc_block_txt(store, txt)
					say(&steps, loud, fmt.tprintf("session.txt blocked %v", txt))
				} else {
					blocked[k] = !blocked[k]
					wc_block(store, folders[k], blocked[k])
					say(&steps, loud, fmt.tprintf("%s blocked %v", folders[k], blocked[k]))
				}
			case 12, 13:
				if step < 5 {continue}
				// The process ends with no close: a sign-out that was told yes, a forced
				// one, a crash.
				c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
				how := wc_rnd(&r, 3)
				owed := wc_owed(a)
				defer wc_owed_free(&owed)
				switch how {
				case 0:
					yes := on_end_session(&c, false)
					say(&steps, loud, fmt.tprintf("sign-out: %v", yes))
					if !yes {
						if restore && !blocked[0] && !txt {
							for x in a.docs {if x != nil && x.pt.length > backup_max && doc_unsaved(x) {continue loop}}
							fail = "a sign-out was held, and every text could be kept"
							break loop
						}
						continue
					}
				case 1:
					on_end_session(&c, true)
					say(&steps, loud, "the session ends")
					for i := len(owed) - 1; i >= 0; i -= 1 {
						// Over the limit, or nowhere to write: the forced end loses it.
						if len(owed[i].text) > backup_max || blocked[1] {delete(owed[i].text);delete(owed[i].path);ordered_remove(&owed, i)}
					}
				case 2:
					emergency_prepare(a)
					ok := emergency_write(a)
					emergency_close()
					say(&steps, loud, fmt.tprintf("crash, journal %v", ok))
					if !ok {fail = "no journal";break loop}
				}
				if how == 2 {
					for k in 0 ..< 2 {if blocked[k] {blocked[k] = false;wc_block(store, folders[k], false)}}
					if txt {txt = false;wc_block_txt(store, false)}
				}
				wc_free(a)
				a = wc_start(restore)
				say(&steps, loud, fmt.tprintf("started: %s", wc_shows(a)))
				if fail = wc_missing(a, owed[:]); fail != "" {break loop}
				wc_n_ended += 1
				w = {}
			case 10, 11:
				if step < 5 {continue}
				// A close. What the user owns now, and what the answers throw away.
				owed := wc_owed(a)
				defer wc_owed_free(&owed)
				// `thrown`: the texts whose last answer is "Close without saving". Theirs until
				// the window is closed: whatever ends before that, they are still owed.
				// By tab: two of them can hold the same text.
				thrown := make([dynamic]Wc_Thrown)
				defer {
					for x in thrown {delete(x.text)}
					delete(thrown)
				}
				forget :: proc(thrown: ^[dynamic]Wc_Thrown, gen: u64) {
					for x, i in thrown {if x.gen == gen {delete(x.text);ordered_remove(thrown, i);return}}
				}
				t: plat.Text
				closed := wc_close(a, &w)
				rounds := 0
				for !closed && question_active(a) {
					rounds += 1
					if rounds > 200 {fail = "the questions never end";break loop}
					q := question_head(a)
					x, _ := question_doc(a, q)
					if x == nil || app_active(a) != x {fail = "the question is about a tab that is not in front";break loop}
					text := wc_text(x)
					if q.why == .Too_Large && x.pt.length <= backup_max {fail = "asked as too large, and it is not";break loop}
					if restore && x.pt.length <= backup_max && !(blocked[0] || txt) {fail = fmt.tprintf("asked about %q, which could be kept", text);break loop}
					forget(&thrown, x.gen) // asked again: the earlier answer is void
					// What can happen while the question is up.
					switch wc_rnd(&r, 12) {
					case 0:
						ok := session_save(a, true, time.tick_now())
						say(&steps, loud, fmt.tprintf("(autosave %v)", ok))
					case 1:
						c := End_Session_Ctx{app = a, owns = true, can_sweep = true}
						yes := on_end_session(&c, false)
						say(&steps, loud, fmt.tprintf("(sign-out: %v)", yes))
						if !yes {
							for x in thrown {delete(x.text)}
							clear(&thrown)
							closed = wc_close(a, &w)
							continue
						}
					case 2:
						// Another program appends to the file of some unsaved tab.
						y := live[wc_rnd(&r, len(live))]
						still := false
						for z in a.docs {if z == y {still = true}}
						if still && y.path != "" && doc_unsaved(y) {
							wc_write(y.path, fmt.tprintf("theirs %d\n", token))
							doc_take_disk_report(y, plat.file_stamp(y.path), &t)
							say(&steps, loud, fmt.tprintf("(another program rewrites %s)", doc_display_name(y)))
						}
					case 3:
						if wc_rnd(&r, 3) == 0 {
							emergency_prepare(a)
							ok := emergency_write(a)
							emergency_close()
							say(&steps, loud, fmt.tprintf("(crash with %d thrown, journal %v)", len(thrown), ok))
							for k in 0 ..< 2 {if blocked[k] {blocked[k] = false;wc_block(store, folders[k], false)}}
							if txt {txt = false;wc_block_txt(store, false)}
							wc_free(a)
							a = wc_start(restore)
							say(&steps, loud, fmt.tprintf("started: %s", wc_shows(a)))
							if fail = wc_missing(a, owed[:]); fail != "" {break loop}
							wc_n_ended += 1
							w = {}
							continue loop
						}
					}
					roll := wc_rnd(&r, 6)
					ans := Question_Answer.Cancel if roll < 2 else (.Other if roll < 4 || x.path == "" else .Primary)
					say(&steps, loud, fmt.tprintf("%s %s: %v", wc_said(a), text, ans))
					if ans == .Other {append(&thrown, Wc_Thrown{x.gen, strings.clone(text)})}
					wc_n_asked += 1
					if ans == .Cancel && len(thrown) > 0 {wc_n_undone += 1}
					if ans == .Primary && x.disk_changed {wc_hold({.Confirm_Question})} else {wc_hold()} // that Save asks first
					closed = wc_answer(a, &w, ans)
					if q := question_head(a); !closed && q != nil && q.kind == .Save_Changed {
						say(&steps, loud, "Save over it")
						wc_hold()
						closed = wc_answer(a, &w, .Other)
					}
				}
				if !closed {
					// Canceled: the window goes on, and every text is still in its tab.
					wc_n_canceled += 1
					if w.should_close || a.closing {fail = "canceled, and the close goes on";break loop}
					for o in owed {
						found := o.path != "" && wc_disk(o.path) == o.text
						for x in a.docs {if x != nil && doc_unsaved(x) && wc_text(x) == o.text {found = true}}
						if !found {fail = fmt.tprintf("canceled: %q is in no unsaved tab", o.text);break loop}
					}
					say(&steps, loud, "canceled")
					continue
				}
				wc_n_closed += 1
				for x in thrown {
					for o, i in owed {if o.text == x.text {delete(o.text);delete(o.path);ordered_remove(&owed, i);break}}
				}
				// The folders can start to work, or stop, before the save on the way out
				// and before the next start.
				if wc_rnd(&r, 3) == 0 {
					for k in 0 ..< 2 {if blocked[k] {blocked[k] = false;wc_block(store, folders[k], false)}}
					if txt {txt = false;wc_block_txt(store, false)}
				}
				wc_leave(a)
				say(&steps, loud, "closed")
				a = wc_start(restore)
				say(&steps, loud, fmt.tprintf("started: %s", wc_shows(a)))
				if fail = wc_missing(a, owed[:]); fail != "" {break loop}
				w = {}
			}
		}
		if fail != "" {
			wc_chk(bad, false, fmt.tprintf("seed %d (restore %v): %s", seed, restore, fail))
			fmt.printfln("       %s", strings.to_string(steps))
		}
		for k in 0 ..< 2 {if blocked[k] {wc_block(store, folders[k], false)}}
		wc_free(a)
	}
}
