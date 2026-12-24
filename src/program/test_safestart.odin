#+build-project-name !product
// Layer: program -- `safestarttest`: a start that comes after starts that crashed
// (start_watch.odin), and one whose small files are damaged (settings.txt, keys.txt,
// closed.txt, recent.txt and the others). A damaged session.txt is in test_storeorder.odin;
// real processes that crash are in tools/drive/safestarttest.py. The dispatch arm is in
// test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ss_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ss_root: string

	@(private = "file")
	ss_write :: proc(name, s: string) {_ = os.write_entire_file(fmt.tprintf("%s\\%s", ss_root, name), transmute([]u8)s)}

	@(private = "file")
	ss_read :: proc(name: string) -> string {
		b, _ := os.read_entire_file(fmt.tprintf("%s\\%s", ss_root, name), context.temp_allocator)
		return string(b)
	}

	// Three files and two unsaved texts; the file in front has a table, the first a Read view.
	@(private = "file")
	ss_store :: proc() {
		_ = os.remove_all(ss_root)
		plat.dir_create(ss_root)
		plat.dir_create(fmt.tprintf("%s\\backups", ss_root))
		os.set_env("NEWTPAD_SESSION_DIR", ss_root)
		ss_write("a.md", "# head\n\ntext\n")
		ss_write("b.csv", "x,y\n1,2\n")
		ss_write("c.json", "{\"a\": 1}\n")
		ss_write("backups\\backup-0", "a note\n")
		ss_write("backups\\backup-1", "{\"a\": 2}\n")
		R := ss_root
		ss_write("session.txt", fmt.tprintf("newtpad-session 6\nactive 1\n0 0 0 0 0 -1 0 0 0 0 1 0 - 0 %s\\a.md\n0 0 0 0 0 -1 0 0 0 0 0 1 - 0 %s\\b.csv\n0 0 0 0 0 0 0 0 0 0 0 0 - 0 \n0 0 0 0 0 1 0 0 0 0 0 0 - 0 %s\\c.json\nseq 5\n", R, R, R))
		start_forget_for_test()
		session_store_reset(ss_root)
	}

	@(private = "file")
	ss_app :: proc() -> ^App {
		a := new(App)
		a.settings = settings_load()
		a.later.on = true
		menu_init(&a.menu)
		return a
	}

	@(private = "file")
	ss_end :: proc(a: ^App) {
		tabs_later_stop(a)
		app_destroy(a)
		free(a)
	}

	@(private = "file")
	ss_texts :: proc(a: ^App) -> (n: int) {
		for d in a.docs {
			if d == nil {continue}
			switch string(base.pt_collect(&d.pt, context.temp_allocator)) {
			case "a note\n", "{\"a\": 2}\n":
				n += 1
			}
		}
		return
	}

	safe_start_test :: proc() -> int {
		bad := 0
		ss_root = fmt.aprintf("%s\\newtpad-safestart-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		defer _ = os.remove_all(ss_root)
		defer start_forget_for_test()

		fmt.println("-- the number of failed starts --")
		for t in ([]struct {
				s: string,
				n: int,
			}{{"failed 2\n", 2}, {"failed 0\n", 0}, {"failed 12\n\n", 12}, {"failed 2", 0}, {"", 0}, {"failed -3\n", 0}, {"failed 99999999999999999999\n", 0}, {"\x00\x00\x00\x00\x00\x00\x00\x00\x00", 0}, {"failed two\n", 0}, {"failed 2 again\n", 2}, {"failed again\n", 0}}) {
			n, again := start_failed_parse(t.s)
			ss_chk(&bad, n == t.n && again == strings.contains(t.s, "2 again"), fmt.tprintf("%q is %d, again %v", t.s, n, again))
		}
		ss_store()
		for n in 1 ..= 12 {
			start_forget_for_test()
			start_begin(true)
			start_crashed()
			ss_chk(&bad, ss_read("starts.txt") == fmt.tprintf("failed %d\n", n), fmt.tprintf("after %d crashes the file says %q", n, ss_read("starts.txt")))
			session_window_store_forget_for_test()
			plat.lock_release()
		}

		ss_write("starts.txt", "")
		{
			t0 := time.tick_now()
			for _ in 0 ..< 200 {
				start_forget_for_test()
				start_begin(true)
				start_good()
			}
			fmt.printfln("       the count costs a start %.0f microseconds", time.duration_microseconds(time.tick_since(t0)) / 200)
		}

		fmt.println("-- after two crashes: a careful start --")
		{
			ss_store()
			ss_write("starts.txt", "failed 2\n")
			ss_chk(&bad, start_begin(true) && start_mode() == .Careful, "it is a careful one")
			a := ss_app()
			session_start_restore(a, true)
			for _ in 0 ..< 50 {tabs_later_frame(a)}
			waits, plain := 0, true
			for d in a.docs {
				if d == nil {continue}
				if d.later != nil {waits += 1} else if d.file_type != .Plain || d.md_mode != .Off || d.table {plain = false}
			}
			front := app_active(a)
			ss_chk(&bad, app_live_count(a) == 4 && ss_texts(a) == 2 && waits == 1, fmt.tprintf("4 tabs (%d), both unsaved texts (%d), 1 file not read (%d)", app_live_count(a), ss_texts(a), waits))
			ss_chk(&bad, plain && front != nil && front == a.docs[1] && front.pt.length == 8, "what is read is plain text, the file in front too")
			start_say(a)
			ss_chk(&bad, a.notice_id == .Start_Careful && a.notice_n_acts == 1, fmt.tprintf("%q", a.notice))
			_, polls := tabs_later_wait_ms(a)
			ss_chk(&bad, !polls, "nothing waits for the file that is not read")
			session_save(a)
			ss_chk(&bad, strings.contains(ss_read("session.txt"), " 1 0 - 0 ") && strings.contains(ss_read("session.txt"), "a.md"), "the Read view of the file that is not read stays in the session")
			// A person goes to it.
			app_activate(a, 0)
			d := app_active(a)
			ss_chk(&bad, d.later == nil && d.pt.length > 0 && d.md_mode == .Off && d.file_type == .Plain, "a click reads it, as plain text")
			start_press(a, .Start_Careful, "Open as usual")
			ss_chk(&bad, d.file_type == .Markdown && d.md_mode != .Off && front.table && a.docs[3].file_type == .Json, fmt.tprintf("as usual: %v %v, table %v, %v", d.file_type, d.md_mode, front.table, a.docs[3].file_type))
			ss_chk(&bad, ss_read("starts.txt") == "failed 1 again\n", "...and a crash now makes the next start a careful one")
			start_good()
			ss_chk(&bad, ss_read("starts.txt") == "failed 0\n", "it lived: the number is zero")
			ss_end(a)
		}
		{
			ss_store()
			ss_write("starts.txt", "failed 2\n")
			start_begin(true)
			start_good()
			one := ss_read("starts.txt") == "failed 1 again\n"
			start_forget_for_test()
			start_begin(true)
			usual := start_mode() == .Usual
			start_crashed()
			start_forget_for_test()
			start_begin(true)
			a := ss_app()
			start_say(a)
			ss_chk(&bad, one && usual && start_mode() == .Careful && strings.contains(a.notice, "unexpectedly again when"), fmt.tprintf("a careful start that lived counts as one: the next crash is enough: %q", a.notice))
			ss_end(a)
			start_forget_for_test()
			ss_write("starts.txt", "failed 1 again\n")
			start_begin(true)
			start_good()
			ss_chk(&bad, ss_read("starts.txt") == "failed 0\n", "...and a usual one that lives makes it zero")
		}
		ss_backup_part(&bad)
		fmt.println("-- after three: a new window, and the last session as it was --")
		{
			ss_store()
			was := strings.clone(ss_read("session.txt"))
			ss_write("starts.txt", "failed 3\n")
			main_store := start_begin(true)
			ss_chk(&bad, !main_store && session_owns_window_store() && start_mode() == .Bare, "it has a store of its own")
			a := ss_app()
			app_new_scratch(a)
			doc_insert_text(app_active(a), transmute([]u8)string("typed in it\n"))
			start_say(a)
			ss_chk(&bad, a.notice_id == .Start_Bare && a.notice_n_acts == 2, fmt.tprintf("%q", a.notice))
			session_save(a)
			start_good()
			ss_chk(&bad, ss_read("session.txt") == was && ss_read("backups\\backup-0") == "a note\n" && ss_read("backups\\backup-1") == "{\"a\": 2}\n", "session.txt and the backups are untouched")
			ss_chk(&bad, ss_read("starts.txt") == "failed 3\n", "the next start does not try either")
			ss_end(a)
			// The window closed. The next one is a bare one too, and has what was typed.
			next :: proc() -> (b: ^App, typed: int) {
				session_window_store_forget_for_test()
				plat.lock_release()
				start_forget_for_test()
				start_begin(true)
				b = ss_app()
				start_bare_adopt(b)
				for d in b.docs {if d != nil && string(base.pt_collect(&d.pt, context.temp_allocator)) == "typed in it\n" {typed += 1}}
				return
			}
			b, n := next()
			ss_chk(&bad, n == 1 && ss_read("session.txt") == was, fmt.tprintf("the next new window has what was typed (%d tab)", n))
			// It crashes before it saves: what it took over is not taken again...
			start_crashed()
			ss_end(b)
			b, n = next()
			ss_chk(&bad, n == 0 && ss_read("starts.txt") == "failed 4\n", fmt.tprintf("a crash with it: the one after it is empty (%d)", n))
			// ...but what is typed after the crash is.
			app_new_scratch(b)
			doc_insert_text(app_active(b), transmute([]u8)string("typed later\n"))
			time.sleep(30 * time.Millisecond)
			session_save(b)
			ss_end(b)
			b, n = next()
			ss_chk(&bad, n == 0 && app_live_count(b) == 1 && string(base.pt_collect(&app_active(b).pt, context.temp_allocator)) == "typed later\n", "...and has what was typed after that crash")
			start_say(b)
			ss_chk(&bad, strings.contains(b.notice, "the last four times"), fmt.tprintf("%q", b.notice))
			start_press(b, .Start_Bare, "Try again")
			ss_chk(&bad, ss_read("starts.txt") == "failed 2 again\n" && plat.exit_restart_waits(), "Try again: the next start is a careful one")
			plat.exit_restart_disarm()
			ss_end(b)
			session_window_store_forget_for_test()
			plat.lock_release()
			start_forget_for_test()
			session_store_reset(ss_root)
			start_begin(true)
			c := ss_app()
			session_start_restore(c, true)
			typed := 0
			for d in c.docs {if d != nil && string(base.pt_collect(&d.pt, context.temp_allocator)) == "typed in it\n" {typed += 1}}
			ss_chk(&bad, ss_texts(c) == 2 && typed == 1 && app_live_count(c) == 6, fmt.tprintf("...it has the texts (%d), and the one of the new window (%d)", ss_texts(c), typed))
			ss_end(c)
		}
		ss_files_part(&bad)
		return bad
	}

	// A backup file that a person opens is a copy, however its path is spelled, and no save
	// writes there.
	@(private = "file")
	ss_backup_part :: proc(bad: ^int) {
		fmt.println("-- a backup file opened by hand --")
		ss_store()
		a := ss_app()
		R := ss_root
		b0 := fmt.aprintf("%s\\backups\\backup-0", R)
		up, _ := strings.to_upper(b0, context.temp_allocator)
		slash, _ := strings.replace_all(b0, "\\", "/", context.temp_allocator)
		for p in ([]string{b0, up, slash, fmt.tprintf("\\\\?\\%s", b0), fmt.tprintf("%s\\backups\\..\\backups\\backup-0", R), plat.path_short_form_for_test(b0)}) {
			was := app_live_count(a)
			ok := app_open_path(a, p)
			d := app_active(a)
			ss_chk(bad, ok && app_live_count(a) == was + 1 && d.path == "" && doc_unsaved(d) && string(base.pt_collect(&d.pt, context.temp_allocator)) == "a note\n", fmt.tprintf("%q is a copy with no file", p))
		}
		recents := recent_list()
		ss_chk(bad, len(recents) == 0, "...and it is no recent file")
		d := app_active(a)
		res := save_request(a, d, b0, nil)
		ss_chk(bad, res == .Failed && d.path == "" && a.notice_id == .Save_Failed && ss_read("backups\\backup-0") == "a note\n", fmt.tprintf("Save As there is refused: %q", a.notice))
		plat.dir_create(fmt.tprintf("%s\\windows", R))
		plat.dir_create(fmt.tprintf("%s\\windows\\77", R))
		plat.dir_create(fmt.tprintf("%s\\windows\\77\\backups", R))
		ss_write("windows\\77\\backups\\backup-3", "in another window\n")
		app_open_path(a, fmt.tprintf("%s\\windows\\77\\backups\\backup-3", R))
		ss_chk(bad, app_active(a).path == "", "the backup of another window too")
		// Files with such a name that are the person's own.
		ss_write("backup-0", "mine\n")
		app_open_path(a, fmt.tprintf("%s\\backup-0", R))
		ss_chk(bad, app_active(a).path != "", "a file with that name in another folder is the file")
		ss_end(a)
		// A session of an older build has such a tab.
		ss_store()
		ss_write("session.txt", fmt.tprintf("newtpad-session 6\nactive 0\n0 0 0 0 0 -1 0 0 0 0 0 0 - 0 %s\n0 0 0 0 0 1 0 0 0 0 0 0 - 0 %s\nseq 5\n", b0, b0))
		a = ss_app()
		session_start_restore(a, true)
		files := 0
		for d in a.docs {if d != nil && d.path != "" {files += 1}}
		ss_chk(bad, files == 0 && ss_texts(a) == 2 && app_live_count(a) == 2, fmt.tprintf("tabs of a backup in the last session become texts with no file (%d with one)", files))
		ss_end(a)
	}

	// Each small file as zeros, cut at every place, and with random bytes: the start has every
	// unsaved text, and nothing ends the process.
	@(private = "file")
	ss_files_part :: proc(bad: ^int) {
		fmt.println("-- damaged settings.txt, keys.txt and the others --")
		File :: struct {
			name, good: string,
		}
		ss_store()
		s := settings_default()
		s.font_family, s.preview_font = "Consolas", "Georgia"
		settings_save(s)
		files := []File {
			{"settings.txt", strings.clone(ss_read("settings.txt"))},
			{"keys.txt", "# mine\nctrl+k = Duplicate_Line\nctrl+shift+alt+f12 = Save\n"},
			{"rules.txt", "error red\n/fail(ed)?/ yellow\n"},
			{"closed.txt", fmt.aprintf("newtpad-closed 1\n1 2 3 1 0 0 %s\\a.md\n0 0 0 2 1 1 %s\\b.csv\n", ss_root, ss_root)},
			{"recent.txt", fmt.aprintf("newtpad-recent 1\n%s\\a.md\n%s\\b.csv\n", ss_root, ss_root)},
			{"filetypes.txt", fmt.aprintf("newtpad-filetypes 1\njson %s\\a.md\n", ss_root)},
			{"update-state.txt", "newtpad-update 1\nlast 5\n"},
			{"license-state.txt", "newtpad-license 1\nfirst 5\n"},
			{"starts.txt", "failed 1\n"},
		}
		seed := u64(7)
		rnd :: proc(seed: ^u64) -> int {
			seed^ = seed^ * 6364136223846793005 + 1442695040888963407
			return int(seed^ >> 33)
		}
		for f in files {
			ran, wrong := 0, ""
			for k in 0 ..< len(f.good) + 120 {
				b := make([]u8, len(f.good), context.temp_allocator)
				copy(b, f.good)
				switch {
				case k < len(f.good):
					b = b[:k]
				case k == len(f.good):
					for &c in b {c = 0}
				case k % 2 == 0:
					for _ in 0 ..< 1 + rnd(&seed) % 6 {b[rnd(&seed) % len(b)] = u8(rnd(&seed))}
				case:
					for &c in b[rnd(&seed) % len(b):] {c = u8(rnd(&seed))}
				}
				ss_write(f.name, string(b))
				start_forget_for_test()
				start_begin(true)
				a := ss_app()
				keymap_load()
				rules_load()
				recent_reset()
				type_memory_reset()
				session_start_restore(a, true)
				license_start(a)
				update_state_load()
				if t := a.settings; !(t.split_frac > 0 && t.split_frac < 1) || t.font_size < FONT_SIZE_MIN || t.font_size > FONT_SIZE_MAX || t.tab_width < 1 || t.zoom_pct < ZOOM_STEPS[0] {wrong = fmt.tprintf("a setting out of its range with %q", string(b))}
				if start_mode() != .Usual {start_forget_for_test()} else if n := ss_texts(a); n != 2 {wrong = fmt.tprintf("%d texts with %q", n, string(b))}
				for len(a.closed) > 0 {if r, _ := closed_reopen(a); r == .Empty {break}}
				_ = recent_list()
				ran += 1
				ss_end(a)
				keymap_reset()
				rules_reset()
				// The next one starts from the same session.
				session_window_store_forget_for_test()
			}
			ss_chk(bad, wrong == "", fmt.tprintf("%s: %d kinds of damage %s", f.name, ran, wrong))
			_ = os.remove(fmt.tprintf("%s\\%s", ss_root, f.name))
			free_all(context.temp_allocator)
		}
	}
}
