#+build-project-name !product
// Layer: program -- `storeordertest`: nothing that holds a text goes before what replaces it
// is on the disk.
//
// Each case runs the product's own steps over a small store, and copies the store after EVERY
// change of a file (plat.disk_step_hook): that copy is what a process leaves that ends there.
// Then each copy gets a start of its own, and every unsaved text has to be in exactly one tab;
// the start saves, and the start after it is asked the same. The dispatch arm is in
// test_modes.odin; real processes that are killed are in tools/drive/storeordertest.py.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	so_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	so_root: string // the folder of all cases (heap)
	@(private = "file")
	so_live: string // the store of the case that runs (heap)
	@(private = "file")
	so_snaps: int // copies made of it
	@(private = "file")
	so_steps: [dynamic]string // what each was made after (heap)

	// Another process than this one, and no running one: files that carry this process's
	// number get this one in a copy.
	@(private = "file")
	SO_DEAD :: "4000000001"

	@(private = "file")
	so_copy :: proc(from, to: string) {
		plat.dir_create(to)
		names, _ := plat.dir_entries(from, context.temp_allocator)
		me := fmt.tprintf("handover-%d-", plat.process_id())
		for n in names {
			f := fmt.tprintf("%s\\%s", from, n)
			out := n
			if strings.has_prefix(n, me) {out = fmt.tprintf("handover-%s-%s", SO_DEAD, n[len(me):])}
			t := fmt.tprintf("%s\\%s", to, out)
			if _, dir := plat.path_exists(f); dir {
				so_copy(f, t)
				continue
			}
			b, _ := plat.file_read_all(f, context.temp_allocator) // a lock that is held reads as empty
			_ = os.write_entire_file(t, b)
			// With its time: a crash journal and a mark know a session.txt by it.
			if st, err := os.stat(f, context.temp_allocator); err == nil {os.change_times(t, st.modification_time, st.modification_time)}
		}
	}

	@(private = "file")
	so_hook :: proc(changed: string) {
		if !strings.has_prefix(changed, so_live) {return}
		plat.disk_step_hook = nil
		so_copy(so_live, fmt.tprintf("%s-%d", so_live, so_snaps))
		append(&so_steps, strings.clone(changed[len(so_live):]))
		so_snaps += 1
		plat.disk_step_hook = so_hook
	}

	@(private = "file")
	so_use :: proc(dir: string) {
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		session_store_reset(dir)
	}

	@(private = "file")
	so_begin :: proc(name: string) -> string {
		so_live = fmt.aprintf("%s\\%s", so_root, name)
		plat.dir_create(so_live)
		so_use(so_live)
		so_snaps = 0
		clear(&so_steps)
		return so_live
	}

	@(private = "file")
	so_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}

	@(private = "file")
	So_Tab :: struct {
		path, text: string, // no path: an untitled text. No text: a clean tab of that file
	}

	// A store as session_save leaves it. `old`: without a check sum, as builds before 0.143.14.
	@(private = "file")
	so_store :: proc(dir: string, tabs: []So_Tab, old := false) {
		plat.dir_create(dir)
		plat.dir_create(fmt.tprintf("%s\\backups", dir))
		out := make([dynamic]Session_Out, context.temp_allocator)
		n := 0
		for t in tabs {
			b := -1
			if t.text != "" {
				b = n
				n += 1
				so_write(fmt.tprintf("%s\\backups\\backup-%d", dir, b), t.text)
			}
			append(&out, Session_Out{fmt.tprintf("0 0 0 0 0 %d 0 0 0 0 0 0 - 0 %s\n", b, t.path), b >= 0})
		}
		body := session_txt_make(out[:], 0, u64(1000 + len(dir)))
		if old {
			body, _ = strings.replace(body, SESSION_CHECKED + "\n", "", 1, context.temp_allocator)
			body = body[:strings.index(body, "\nsum ") + 1]
		}
		so_write(fmt.tprintf("%s\\session.txt", dir), body)
	}

	@(private = "file")
	so_start :: proc(restore: bool) -> (a: ^App, sweep: bool) {
		a = new(App)
		a.settings = settings_default()
		a.settings.restore_session = restore
		menu_init(&a.menu)
		st := session_start_restore(a, restore)
		return a, !st.had_session || st.restored
	}

	@(private = "file")
	so_end :: proc(a: ^App) {
		app_destroy(a)
		free(a)
	}

	// How many tabs hold each text, and what is in the others.
	@(private = "file")
	so_wrong :: proc(a: ^App, texts: []string, clean: int) -> string {
		got := make([]int, len(texts), context.temp_allocator)
		others, with_file := "", 0
		for d in a.docs {
			if d == nil {continue}
			t := string(base.pt_collect(&d.pt, context.temp_allocator))
			known := false
			for x, i in texts {
				if x == t {
					got[i] += 1
					known = true
				}
			}
			if !known && !doc_unsaved(d) && d.path != "" {
				with_file += 1
				known = true
			}
			if !known {others = fmt.tprintf("%s%q ", others, t)}
		}
		for n, i in got {if n != 1 {return fmt.tprintf("%q is in %d tabs", texts[i], n)}}
		if others != "" {return fmt.tprintf("also: %s", others)}
		if with_file > clean {return fmt.tprintf("%d tabs of files, not %d", with_file, clean)}
		return ""
	}

	// A start over each copy. `clean`: that many tabs with nothing unsaved, at most.
	@(private = "file")
	so_judge :: proc(bad: ^int, what: string, texts: []string, clean: int, restore := true) {
		plat.disk_step_hook = nil
		wrong := 0
		first := ""
		for k in 0 ..< so_snaps {
			so_use(fmt.tprintf("%s-%d", so_live, k))
			why := ""
			for round in 0 ..< 3 {
				a, sweep := so_start(restore)
				if w := so_wrong(a, texts, clean); w != "" && why == "" {why = fmt.tprintf("start %d: %s", round + 1, w)}
				if round > 0 {
					session_retry_pinned()
					session_save(a, sweep)
				} // the first one ends before its first save
				so_end(a)
			}
			if why != "" {
				wrong += 1
				if first == "" {first = fmt.aprintf("ended after change %d (%s): %s", k + 1, so_steps[k], why)}
			}
			free_all(context.temp_allocator)
		}
		so_chk(bad, wrong == 0 && so_snaps > 0, fmt.tprintf("%s: %d ends, %d of them wrong %s", what, so_snaps, wrong, first))
		delete(first)
	}

	store_order_test :: proc() -> int {
		bad := 0
		so_root = fmt.aprintf("%s\\newtpad-storeorder-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(so_root)
		age := g_handover_rescue_age_s
		g_handover_rescue_age_s = 0
		defer g_handover_rescue_age_s = age
		so_adopt_part(&bad)
		so_refused_part(&bad)
		so_beside_part(&bad)
		so_tear_part(&bad)
		so_recovered_part(&bad)
		so_journal_part(&bad)
		so_damage_part(&bad)
		_ = os.remove_all(so_root)
		return bad
	}

	@(private = "file")
	so_refused_part :: proc(bad: ^int) {
		fmt.println("-- the journal of a window that is gone, held by another program at the start --")
		{
			dir := strings.clone(so_begin("held-journal"))
			so_store(dir, {{"", "main text\n"}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			store := fmt.aprintf("%s\\windows\\4000000001", dir)
			so_store(store, {{"", "older\n"}})
			so_use(store)
			c, _ := so_start(true)
			doc_insert_text(c.docs[0], transmute([]u8)string("newer, "))
			emergency_prepare(c)
			so_chk(bad, emergency_write(c), "a journal")
			emergency_close()
			so_end(c)
			so_use(dir)
			jp := fmt.aprintf("%s\\emergency.bin", store)
			h, hok := plat.file_hold_for_test(jp, false)
			so_chk(bad, hok, "held")
			a, sweep := so_start(true)
			plat.file_release_for_test(h)
			ex, _ := plat.path_exists(jp)
			so_chk(bad, ex, "the journal is there before the save")
			session_save(a, sweep)
			ex, _ = plat.path_exists(jp)
			so_chk(bad, ex, "the unread journal is still there after the save")
			so_end(a)
			b, _ := so_start(true)
			w := so_wrong(b, {"main text\n", "newer, older\n"}, 0)
			so_chk(bad, w == "", fmt.tprintf("the next start shows the newest text (%s)", w))
			so_end(b)
		}
		fmt.println("-- a torn-off tab that is done, less than 10 s before the next start --")
		{
			dir := strings.clone(so_begin("young"))
			so_store(dir, {{"", "main text\n"}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			store := fmt.aprintf("%s\\windows\\4000000001", dir)
			so_store(store, {{"", "torn\n"}}, old = true) // the line below is written by hand
			hp := fmt.aprintf("%s\\handover-4000000002-1", dir)
			so_write(hp, "newtpad-handover 1\n0 0 0 0 0 1 \ntorn\n")
			st := plat.file_stamp(hp)
			sp := fmt.aprintf("%s\\session.txt", store)
			old, _ := plat.file_read_all(sp, context.temp_allocator)
			so_write(sp, fmt.tprintf("%sadopted handover-4000000002-1 %d %d -\n", string(old), st.size, st.mtime))
			g_handover_rescue_age_s = 10
			so_use(dir)
			a, sweep := so_start(true)
			session_save(a, sweep)
			for d in a.docs {if d != nil && string(base.pt_collect(&d.pt, context.temp_allocator)) == "torn\n" {doc_insert_text(d, transmute([]u8)string("edited "))}}
			session_save(a, sweep)
			so_end(a)
			g_handover_rescue_age_s = 0
			b, _ := so_start(true)
			n := 0
			for d in b.docs {if d != nil {n += 1}}
			so_chk(bad, n == 2, fmt.tprintf("it stays one tab (%d tabs in all, want 2)", n))
			so_end(b)
		}
		fmt.println("-- a full disk: no new backup, but session.txt can be written --")
		{
			dir := strings.clone(so_begin("full"))
			so_store(dir, {{"", "main text\n"}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			store := fmt.aprintf("%s\\windows\\4000000001", dir)
			so_store(store, {{"", "torn\n"}, {"", "torn too\n"}})
			so_use(dir)
			a, sweep := so_start(true)
			plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return 112 if step == "move" else 0}
			ok := session_save(a, sweep)
			plat.atomic_commit_fault = nil
			ex, _ := plat.path_exists(fmt.tprintf("%s\\backups\\backup-1", store))
			b, _ := plat.file_read_all(fmt.tprintf("%s\\session.txt", dir), context.temp_allocator)
			so_chk(bad, ok && ex && !strings.contains(string(b), "adopted "), fmt.tprintf("saved %v, store whole %v, mark %v", ok, ex, strings.contains(string(b), "adopted ")))
			session_save(a, sweep)
			ex, _ = plat.path_exists(store)
			so_chk(bad, !ex, "gone after the next good save")
			so_end(a)
			c, _ := so_start(true)
			w := so_wrong(c, {"main text\n", "torn\n", "torn too\n"}, 0)
			so_chk(bad, w == "", fmt.tprintf("...and every text is there at the next start (%s)", w))
			so_end(c)
		}
	}

	// The new backup is still being written beside the window: the old place is not done yet.
	@(private = "file")
	so_beside_part :: proc(bad: ^int) {
		fmt.println("-- the new backup is still being written --")
		dir := strings.clone(so_begin("beside"))
		so_store(dir, {{"", "main text\n"}})
		plat.dir_create(fmt.tprintf("%s\\windows", dir))
		store := fmt.aprintf("%s\\windows\\4000000001", dir)
		so_store(store, {{"", "torn\n"}})
		so_use(dir)
		wait := g_save_wait_ms
		g_save_wait_ms, backup_beside_min = 1, 1
		defer g_save_wait_ms, backup_beside_min = wait, BACKUP_BESIDE_MIN
		w := new(plat.Window)
		defer free(w)
		a, sweep := so_start(true)
		session_save(a, sweep, time.tick_now())
		marked :: proc(dir: string) -> bool {
			b, _ := plat.file_read_all(fmt.tprintf("%s\\session.txt", dir), context.temp_allocator)
			return strings.contains(string(b), "adopted ")
		}
		ex, _ := plat.path_exists(fmt.tprintf("%s\\backups\\backup-0", store))
		so_chk(bad, save_run_work() && ex && !marked(dir), fmt.tprintf("a save of the session beside it: backup under way %v, old store whole %v, marked as done %v", save_run_work(), ex, marked(dir)))
		for t := time.tick_now(); save_run_work() && time.duration_seconds(time.tick_since(t)) < 6; {
			save_run_frame(a, w)
			time.sleep(time.Millisecond)
		}
		session_save(a, sweep, time.tick_now())
		ex, _ = plat.path_exists(store)
		so_chk(bad, !ex, "the backup is whole: the next save lets the old store go")
		so_end(a)
		g_save_wait_ms, backup_beside_min = wait, BACKUP_BESIDE_MIN
		c, _ := so_start(true)
		wrong := so_wrong(c, {"main text\n", "torn\n"}, 0)
		so_chk(bad, wrong == "", fmt.tprintf("...and every text is there at the next start (%s)", wrong))
		so_end(c)
	}

	@(private = "file")
	so_adopt_part :: proc(bad: ^int) {
		fmt.println("-- the stores of windows that are gone --")
		Row :: struct {
			name:             string,
			main, two, second: bool, // a session of its own; two dead windows; the user types before the save
			restore:          bool,
		}
		for r in ([]Row {
				{"with a session", true, false, false, true},
				{"with no session yet", false, false, false, true},
				{"two windows", true, true, false, true},
				{"restore session off", true, true, false, false},
			}) {
			dir := strings.clone(so_begin(fmt.tprintf("adopt-%v-%v-%v", r.main, r.two, r.restore)))
			f1, f2 := fmt.aprintf("%s\\one.txt", so_root), fmt.aprintf("%s\\two.txt", so_root)
			so_write(f1, "file one\n")
			so_write(f2, "file two\n")
			texts := make([dynamic]string)
			clean := 1
			if r.main {
				so_store(dir, {{f1, ""}, {"", "main text\n"}})
				append(&texts, "main text\n") // with the setting off it is a Recovered tab
				clean += 1
			}
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			so_store(fmt.tprintf("%s\\windows\\4000000001", dir), {{"", "torn one\n"}, {f2, ""}, {f2, "file two, edited\n"}, {"", "torn three\n"}})
			append(&texts, "torn one\n", "file two, edited\n", "torn three\n")
			if r.two {
				so_store(fmt.tprintf("%s\\windows\\4000000002", dir), {{"", "second window\n"}})
				append(&texts, "second window\n")
			}
			plat.disk_step_hook = so_hook
			a, sweep := so_start(r.restore)
			session_retry_pinned()
			session_save(a, sweep)
			// ...then the user types, and the window closes.
			for d in a.docs {
				if d != nil && d.path == f1 {
					doc_insert_text(d, transmute([]u8)string("now edited: "))
					break
				}
			}
			plat.disk_step_hook = nil
			left, _ := plat.dir_entries(fmt.tprintf("%s\\windows", dir), context.temp_allocator)
			so_chk(bad, len(left) == 0, fmt.tprintf("%s: after the first save the old stores are gone (%d left)", r.name, len(left)))
			so_end(a)
			so_judge(bad, r.name, texts[:], clean, r.restore)
		}
	}

	// A tab is torn off, and each of the two windows ends at each step.
	@(private = "file")
	so_tear_part :: proc(bad: ^int) {
		fmt.println("-- a tab that is torn off --")
		for child_first in ([]bool{true, false}) {
			dir := strings.clone(so_begin(fmt.tprintf("tear-%v", child_first)))
			so_store(dir, {{"", "stays\n"}, {"", "goes to a window\n"}})
			a, sweep := so_start(true)
			plat.disk_step_hook = so_hook
			h := strings.clone(handover_path())
			so_chk(bad, handover_write(a.docs[1], h), "the text is handed over")
			app_close(a, 1)
			b := new(App)
			b.settings = settings_default()
			menu_init(&b.menu)
			child :: proc(b: ^App, h: string) {
				session_use_window_store()
				if t, ok := handover_read(h); ok {
					d := new(Document)
					doc_from_handover(d, &t)
					app_activate(b, app_add(b, d))
					handover_took(b, h, d)
				}
				session_save(b)
				session_window_store_forget_for_test()
			}
			if child_first {child(b, h)}
			session_store_reset(dir)
			session_save(a, sweep)
			if !child_first {child(b, h)}
			plat.lock_release()
			plat.disk_step_hook = nil
			so_end(b)
			so_end(a)
			so_judge(bad, "the new window saves first" if child_first else "the old window saves first", {"stays\n", "goes to a window\n"}, 0)
		}
	}

	@(private = "file")
	so_recovered_part :: proc(bad: ^int) {
		fmt.println("-- the Recovered folder --")
		for restore in ([]bool{true, false}) {
			dir := strings.clone(so_begin(fmt.tprintf("recovered-%v", restore)))
			so_store(dir, {{"", "in the session\n"}})
			so_write(fmt.tprintf("%s\\backups\\backup-7", dir), "a backup nobody names\n")
			plat.dir_create(fmt.tprintf("%s\\recovered", dir))
			so_write(fmt.tprintf("%s\\recovered\\2026-01-02 030405 1 Untitled.txt", dir), "recovered text\n")
			so_write(fmt.tprintf("%s\\handover-4000000001-1", dir), "newtpad-handover 1\n0 0 0 0 0 1 \nhanded over\n")
			plat.disk_step_hook = so_hook
			a, sweep := so_start(restore)
			for d in a.docs {
				if d != nil && d.recovered_file != "" {d.revision += 1} // as if typed in
			}
			session_save(a, sweep)
			plat.disk_step_hook = nil
			so_end(a)
			texts := []string{"recovered text\n", "handed over\n", "in the session\n", "a backup nobody names\n"}
			so_judge(bad, fmt.tprintf("restore %v", restore), texts if restore else texts[:3], 0, restore)
		}
		// A commit that failed with the old file gone (Write_Error.Kept) leaves the only text in
		// the temporary file.
		dir := strings.clone(so_begin("kept"))
		so_store(dir, {{"", "kept beside\n"}, {"", "ordinary\n"}})
		plat.file_move(fmt.tprintf("%s\\backups\\backup-0", dir), fmt.tprintf("%s\\backups\\backup-0.newtpad~", dir))
		so_write(fmt.tprintf("%s\\backups\\backup-1.newtpad~", dir), "ordi") // an ordinary half-written one
		plat.disk_step_hook = so_hook
		session_sweep_tmp()
		a, sweep := so_start(true)
		session_save(a, sweep)
		so_end(a)
		so_judge(bad, "a backup whose new text stayed beside it", {"kept beside\n", "ordinary\n"}, 0)
	}

	// session.txt is damaged (session_damage.odin): every unsaved text comes back in the first
	// start, also after an end at any step of it, no text gets the path of another one, and the
	// damaged file is kept.
	@(private = "file")
	so_damage_part :: proc(bad: ^int) {
		fmt.println("-- a damaged session.txt --")
		Row :: struct {
			name:   string,
			damage: proc(good: string) -> string,
			held:   bool, // another program has it open and shares nothing
			keeps:  bool, // there is something in it to keep
		}
		rows := []Row {
			{"zeros", proc(s: string) -> string {return string(make([]u8, len(s), context.temp_allocator))}, false, true},
			{"empty", proc(s: string) -> string {return ""}, false, false},
			{"cut in the path of an unsaved text", proc(s: string) -> string {return s[:strings.index(s, "two.txt.bak") + len("two.txt")]}, false, true},
			{"cut after a line", proc(s: string) -> string {return s[:strings.index(s, "one.txt\n") + len("one.txt\n")]}, false, true},
			{"cut in the numbers", proc(s: string) -> string {return s[:strings.index(s, "0 0 0 0 0 1") + len("0 0 0 0 0 1")]}, false, true},
			{"the end is zeros", proc(s: string) -> string {
					b := make([]u8, len(s), context.temp_allocator)
					copy(b, s[:strings.index(s, "two.txt.bak") + 3])
					return string(b)
				}, false, true},
			{"zeros in the middle", proc(s: string) -> string {
					b := make([]u8, len(s), context.temp_allocator)
					copy(b, s)
					for i in strings.index(s, "one.txt") ..< strings.index(s, "two.txt.bak") + 4 {b[i] = 0}
					return string(b)
				}, false, true},
			{"another text", proc(s: string) -> string {return "a letter that somebody wrote to a friend\nand it has more than six words in each line\n"}, false, true},
			{"another text in the middle", proc(s: string) -> string {
					r, _ := strings.replace(s, "0 0 0 0 0 0 0", "a line from another text that has more words in it than a line of this file has fields\n0 0 0 0 0 0 0", 1, context.temp_allocator)
					return r
				}, false, true},
			{"a wrong version line", proc(s: string) -> string {
					r, _ := strings.replace(s, "session 6", "session six", 1, context.temp_allocator)
					return r
				}, false, true},
			{"no first line", proc(s: string) -> string {return s[strings.index(s, "\n") + 1:]}, false, true},
			{"another program has it", nil, true, true},
		}
		f1, f2 := fmt.aprintf("%s\\one.txt", so_root), fmt.aprintf("%s\\two.txt.bak", so_root)
		so_write(f1, "file one\n")
		so_write(f2, "file two\n")
		so_write(fmt.tprintf("%s\\two.txt", so_root), "not this file\n") // what a cut path names
		texts := []string{"first\n", "file two, edited\n", "third\n"}
		so_damage_more(bad)
		for r in rows do for restore in ([]bool{true, false}) {
			if r.held && !restore {continue}
			dir := strings.clone(so_begin(fmt.tprintf("damage-%s-%v", r.name, restore)))
			so_store(dir, {{f1, ""}, {"", texts[0]}, {f2, texts[1]}, {"", texts[2]}})
			sp := fmt.aprintf("%s\\session.txt", dir)
			good, _ := plat.file_read_all(sp, context.allocator)
			h: rawptr
			if r.held {h, _ = plat.file_hold_for_test(sp, false)} else {so_write(sp, r.damage(string(good)))}
			was, _ := plat.file_read_all(sp, context.allocator)
			if !r.held {plat.disk_step_hook = so_hook}
			a, sweep := so_start(restore)
			w := so_wrong(a, texts, 1)
			for d in a.docs {if d != nil && d.path != "" && !save_same_path(d.path, f1) && !save_same_path(d.path, f2) {w = fmt.tprintf("a tab has the path %q", d.path)}}
			so_chk(bad, w == "", fmt.tprintf("%s, restore %v: each text is in one tab of the first start (%s)", r.name, restore, w))
			said := a.notice
			so_chk(bad, a.notice_id == .Session_Damaged, fmt.tprintf("...and it is said: %q", said))
			plat.file_release_for_test(h)
			session_retry_pinned()
			session_save(a, sweep)
			for d in a.docs {if d != nil && doc_unsaved(d) {doc_insert_text(d, transmute([]u8)string("x"));break}}
			session_save(a, sweep)
			plat.disk_step_hook = nil
			so_end(a)
			if r.held {was = good}
			kept := false
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			for n in names {
				if !strings.has_prefix(n, "session-damaged-") {continue}
				b, _ := plat.file_read_all(fmt.tprintf("%s\\%s", dir, n), context.temp_allocator)
				if string(b) == string(was) {kept = true}
			}
			so_chk(bad, kept == r.keeps, fmt.tprintf("...and the damaged file is kept: %v", kept))
			if r.held {continue}
			// The last copies are from after the x: they are not asked.
			so_snaps = max(so_snaps - 2, 0)
			for s, i in so_steps {if strings.has_suffix(s, "session.txt") {so_snaps = i + 1;break}}
			so_judge(bad, fmt.aprintf("%s, restore %v", r.name, restore), texts, 1, restore)
		}
	}

	// The file is cut, or zeros from there on, at a sample of its places (a review tried every
	// one); one number of a backup is another one; a line is there twice. Three starts each.
	@(private = "file")
	so_damage_places :: proc(bad: ^int) {
		f := []string{fmt.aprintf("%s\\notes", so_root), fmt.aprintf("%s\\notes one", so_root), fmt.aprintf("%s\\notes one.txt", so_root)}
		for p, i in f {so_write(p, fmt.tprintf("on the disk %d\n", i))}
		texts := []string{"first, edited\n", "a loose note\n", "third, edited\n", "torn\n"}
		dir := strings.clone(so_begin("damage-places"))
		sp := fmt.aprintf("%s\\session.txt", dir)
		Kind :: enum {
			Cut,
			Zeros,
			Number,
			Twice,
			Bits, // one bit is another one
			Version, // the number in the first line
			Gone, // a piece in the middle is not there
		}
		runs := [Kind]int{}
		wrong := [Kind]string{}
		one :: proc(dir, sp: string, f, texts: []string, damage: proc(good: string, k: int, kind: int) -> string, k, kind: int) -> (why: string, more: bool) {
			_ = os.remove_all(dir)
			so_store(dir, {{f[2], texts[0]}, {"", texts[1]}, {f[0], ""}, {f[1], texts[2]}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			so_store(fmt.tprintf("%s\\windows\\4000000001", dir), {{"", texts[3]}})
			good, _ := plat.file_read_all(sp, context.temp_allocator)
			bytes := damage(string(good), k, kind)
			if bytes == "" && k > 0 {return "", false}
			so_write(sp, bytes)
			for round in 0 ..< 3 {
				so_use(dir)
				a, sweep := so_start(true)
				why = so_wrong(a, texts, 3)
				for d in a.docs {
					if d == nil || d.path == "" || !doc_unsaved(d) {continue}
					t := string(base.pt_collect(&d.pt, context.temp_allocator))
					if d.path != (f[2] if t == texts[0] else f[1] if t == texts[2] else "") {why = fmt.tprintf("%q has the path %q", t, d.path)}
				}
				if round > 0 {session_save(a, sweep)}
				so_end(a)
				if why != "" {return fmt.tprintf("place %d, start %d: %s", k, round + 1, why), true}
			}
			return "", true
		}
		rnd :: proc(k, what, n: int) -> int {
			s := fmt.tprintf("%d %d", k, what)
			return int(fnv1a(FNV_OFFSET, transmute([]u8)s) >> 20 % u64(n))
		}
		damage :: proc(good: string, k, kind: int) -> string {
			switch Kind(kind) {
			case .Cut:
				return good[:k] if k < len(good) else ""
			case .Zeros:
				if k >= len(good) {return ""}
				b := make([]u8, len(good), context.temp_allocator)
				copy(b, good[:k])
				return string(b)
			case .Number:
				// Line k's text is said to be in the next one's backup.
				lines := strings.split(good, "\n", context.temp_allocator)
				if k >= 4 {return ""}
				p := strings.split_n(lines[3 + k], " ", 7, context.temp_allocator)
				p[5] = "2" if p[5] == "0" else "0"
				lines[3 + k] = strings.join(p, " ", context.temp_allocator)
				return strings.join(lines, "\n", context.temp_allocator)
			case .Twice:
				lines := make([dynamic]string, context.temp_allocator)
				append(&lines, ..strings.split(good, "\n", context.temp_allocator))
				if k >= 4 {return ""}
				inject_at(&lines, 3 + (k * 3) % 5, lines[3 + k])
				return strings.join(lines[:], "\n", context.temp_allocator)
			case .Bits:
				if k >= 150 {return ""}
				at, bit := rnd(k, 1, len(good)), rnd(k, 2, 8)
				b := make([]u8, len(good), context.temp_allocator)
				copy(b, good)
				b[at] ~= 1 << uint(bit)
				return string(b)
			case .Version:
				if k >= 9 {return ""}
				v, _ := strings.replace(good, "session 6", fmt.tprintf("session %d", k + 1 if k < 5 else k + 2), 1, context.temp_allocator)
				return v if k < 8 else good
			case .Gone:
				if k >= 150 {return ""}
				x := rnd(k, 3, len(good) - 1)
				y := x + 1 + rnd(k, 4, len(good) - x - 1)
				return strings.concatenate({good[:x], good[y:]}, context.temp_allocator)
			}
			return ""
		}
		for kind in Kind {
			for k := 0;; k += 23 if kind == .Cut || kind == .Zeros else 1 {
				why, more := one(dir, sp, f, texts, damage, k, int(kind))
				if !more {break}
				runs[kind] += 1
				if why != "" && wrong[kind] == "" {wrong[kind] = strings.clone(why)}
				free_all(context.temp_allocator)
			}
			so_chk(bad, wrong[kind] == "", fmt.tprintf("%v: %d kinds of damage, three starts each %s", kind, runs[kind], wrong[kind]))
		}
	}

	@(private = "file")
	so_damage_more :: proc(bad: ^int) {
		so_damage_places(bad)
		{
			// The files of older builds have no check sum, and are not damaged.
			dir := strings.clone(so_begin("damage-older"))
			f := fmt.aprintf("%s\\one.txt", so_root)
			so_write(f, "file one\n")
			so_store(dir, {{f, "file one, edited\n"}, {"", "main text\n"}}, old = true)
			old, _ := plat.file_read_all(fmt.tprintf("%s\\session.txt", dir), context.temp_allocator)
			a, sweep := so_start(true)
			w := so_wrong(a, {"file one, edited\n", "main text\n"}, 0)
			so_chk(bad, w == "" && a.notice == "" && a.docs[0].path == f, fmt.tprintf("a file of an older build: no card, and the path stays %s", w))
			session_save(a, sweep)
			so_end(a)
			now, _ := plat.file_read_all(fmt.tprintf("%s\\session.txt", dir), context.temp_allocator)
			t := session_txt_parse(string(now))
			so_chk(bad, t.proven && t.damage == .None && !session_txt_parse(string(old)).proven, "...and the next save writes the check sum")
			// What those builds do with a line that is no tab's (session_restore of v0.142.2 and
			// after): under six words, it is passed over.
			extra, tabs_ := 0, 0
			for line, i in strings.split_lines(string(now), context.temp_allocator) {
				if i < 2 || line == "" {continue}
				if len(strings.split_n(line, " ", 15, context.temp_allocator)) < 6 {extra += 1} else {tabs_ += 1}
			}
			so_chk(bad, extra == 3 && tabs_ == 2, fmt.tprintf("an older build sees %d tabs in it, and passes over %d lines", tabs_, extra))
		}
		{
			// The changes of a tab are undone in the run after it: they do not come back.
			dir := strings.clone(so_begin("damage-undone"))
			f := fmt.aprintf("%s\\one.txt", so_root)
			so_write(f, "file one\n")
			so_store(dir, {{f, "file one, edited\n"}, {"", "main text\n"}})
			sp := fmt.aprintf("%s\\session.txt", dir)
			good, _ := plat.file_read_all(sp, context.temp_allocator)
			so_write(sp, fmt.tprintf("%s0 0 0", string(good)))
			a, sweep := so_start(true)
			session_save(a, sweep)
			for d in a.docs {if d != nil && d.path == f {doc_reload(d)}}
			session_save(a, sweep)
			so_end(a)
			b, _ := so_start(true)
			w := so_wrong(b, {"main text\n"}, 1)
			so_chk(bad, w == "", fmt.tprintf("changes that were given up in that run do not come back %s", w))
			so_end(b)
		}
		zeros :: proc(p: string) {
			b, _ := plat.file_read_all(p, context.temp_allocator)
			so_write(p, string(make([]u8, len(b), context.temp_allocator)))
		}
		for empty in ([]bool{false, true}) {
			// The window that is gone has the damaged one.
			dir := strings.clone(so_begin(fmt.tprintf("damage-window-%v", empty)))
			so_store(dir, {{"", "main text\n"}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			store := fmt.aprintf("%s\\windows\\4000000001", dir)
			so_store(store, {{"", "torn one\n"}, {"", "torn two\n"}})
			sp := fmt.aprintf("%s\\session.txt", store)
			if empty {so_write(sp, "")} else {zeros(sp)}
			plat.disk_step_hook = so_hook
			a, sweep := so_start(true)
			w := so_wrong(a, {"main text\n", "torn one\n", "torn two\n"}, 0)
			said := a.notice_id == .Session_Damaged
			session_save(a, sweep)
			plat.disk_step_hook = nil
			so_end(a)
			ex, _ := plat.path_exists(fmt.tprintf("%s\\session-damaged-1.txt", dir))
			so_chk(bad, w == "" && said && ex != empty, fmt.tprintf("in the store of a window that is gone, empty %v: said %v, kept %v %s", empty, said, ex, w))
			so_judge(bad, "...and at every end", {"main text\n", "torn one\n", "torn two\n"}, 0)
		}
		{
			// Not in this run: a backup that is not named stays where it is.
			dir := strings.clone(so_begin("damage-sweep"))
			so_store(dir, {{"", "main text\n"}, {"", "beside\n"}})
			sp := fmt.aprintf("%s\\session.txt", dir)
			good, _ := plat.file_read_all(sp, context.temp_allocator)
			so_write(sp, string(good[:len(good) - 40]))
			a, _ := so_start(true)
			so_write(fmt.tprintf("%s\\backups\\backup-9", dir), "nobody knows this one\n")
			session_save(a, true)
			ex, _ := plat.path_exists(fmt.tprintf("%s\\backups\\backup-9", dir))
			so_chk(bad, ex, "no backup is deleted in the run after it for not being named")
			so_end(a)
		}
		{
			// Its marks are no proof: the store that it says is done is still opened.
			dir := strings.clone(so_begin("damage-marks"))
			so_store(dir, {{"", "main text\n"}})
			plat.dir_create(fmt.tprintf("%s\\windows", dir))
			store := fmt.aprintf("%s\\windows\\4000000001", dir)
			so_store(store, {{"", "torn\n"}})
			m := store_mark_of(store)
			sp := fmt.aprintf("%s\\session.txt", dir)
			good, _ := plat.file_read_all(sp, context.temp_allocator)
			so_write(sp, fmt.tprintf("%sadopted 4000000001 %d %d -\n0 0 0 0", string(good), m.a, m.b))
			a, sweep := so_start(true)
			w := so_wrong(a, {"main text\n", "torn\n"}, 0)
			so_chk(bad, w == "", fmt.tprintf("a damaged file does not say what may be deleted (%s)", w))
			session_save(a, sweep)
			so_end(a)
		}
		{
			// A whole new session.txt was written and never got its name.
			dir := strings.clone(so_begin("damage-tmp"))
			f := fmt.aprintf("%s\\one.txt", so_root)
			so_write(f, "file one\n")
			so_store(dir, {{f, ""}, {"", "main text\n"}, {"", "beside\n"}})
			sp := fmt.aprintf("%s\\session.txt", dir)
			good, _ := plat.file_read_all(sp, context.temp_allocator)
			so_write(fmt.tprintf("%s.newtpad~", sp), string(good))
			zeros(sp)
			plat.disk_step_hook = so_hook
			session_sweep_tmp()
			a, sweep := so_start(true)
			w := so_wrong(a, {"main text\n", "beside\n"}, 1)
			so_chk(bad, w == "" && app_live_count(a) == 3 && a.notice == "", fmt.tprintf("a whole one under its temporary name takes its place: %d tabs %s", app_live_count(a), w))
			session_save(a, sweep)
			so_end(a)
			so_judge(bad, "...and at every end", {"main text\n", "beside\n"}, 1)
			// ...and a backup that never got its name, which nothing names for sure.
			dir = strings.clone(so_begin("damage-tmp-backup"))
			so_store(dir, {{"", "main text\n"}, {"", "beside\n"}})
			plat.file_move(fmt.tprintf("%s\\backups\\backup-1", dir), fmt.tprintf("%s\\backups\\backup-1.newtpad~", dir))
			zeros(fmt.tprintf("%s\\session.txt", dir))
			session_sweep_tmp()
			b, _ := so_start(true)
			w = so_wrong(b, {"main text\n", "beside\n"}, 0)
			so_chk(bad, w == "", fmt.tprintf("a backup under its temporary name comes back too %s", w))
			so_end(b)
		}
		{
			// Never more than a few of them, and the newest is always kept.
			dir := strings.clone(so_begin("damage-many"))
			for k in 0 ..< SESSION_ASIDE_MAX + 3 {
				so_store(dir, {{"", "main text\n"}})
				so_write(fmt.tprintf("%s\\session.txt", dir), fmt.tprintf("damaged %d", k))
				a, sweep := so_start(true)
				session_save(a, sweep)
				so_end(a)
				time.sleep(20 * time.Millisecond)
			}
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			n, newest := 0, false
			for f in names {
				if !strings.has_prefix(f, "session-damaged-") {continue}
				n += 1
				b, _ := plat.file_read_all(fmt.tprintf("%s\\%s", dir, f), context.temp_allocator)
				if string(b) == fmt.tprintf("damaged %d", SESSION_ASIDE_MAX + 2) {newest = true}
			}
			so_chk(bad, n == SESSION_ASIDE_MAX && newest, fmt.tprintf("%d damaged files are kept, the newest one %v", n, newest))
		}
	}

	@(private = "file")
	so_journal_part :: proc(bad: ^int) {
		fmt.println("-- the crash journal --")
		for orphan in ([]bool{false, true}) {
			dir := strings.clone(so_begin(fmt.tprintf("journal-%v", orphan)))
			store := fmt.tprintf("%s\\windows\\4000000001", dir) if orphan else dir
			if orphan {
				so_store(dir, {{"", "main text\n"}})
				plat.dir_create(fmt.tprintf("%s\\windows", dir))
			}
			// The journal of a run over a store with an older text.
			so_store(store, {{"", "older\n"}, {"", "as it was\n"}})
			so_use(store)
			c, _ := so_start(true)
			doc_insert_text(c.docs[0], transmute([]u8)string("newer, "))
			emergency_prepare(c)
			wrote := emergency_write(c)
			emergency_close()
			so_end(c)
			so_use(dir)
			plat.disk_step_hook = so_hook
			a, sweep := so_start(true)
			session_save(a, sweep)
			plat.disk_step_hook = nil
			so_chk(bad, wrote, "a journal")
			so_end(a)
			texts := []string{"newer, older\n", "as it was\n", "main text\n"}
			so_judge(bad, "in the store of a window that crashed" if orphan else "in the own store", texts if orphan else texts[:2], 0)
			// A start that cannot read a journal keeps it: another program has it open.
			if !orphan {
				dir2 := strings.clone(so_begin("journal-held"))
				so_store(dir2, {{"", "base\n"}})
				k := fmt.aprintf("%s\\emergency-kept-1.bin", dir2)
				so_write(k, "a journal, whatever it holds")
				lk := plat.lock_take(k)
				b, _ := so_start(true)
				plat.lock_drop(lk)
				ex, _ := plat.path_exists(k)
				so_chk(bad, ex, "a journal that cannot be read now stays")
				so_end(b)
			}
		}
		_ = time.Second
	}
}
