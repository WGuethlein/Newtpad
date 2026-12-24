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

	// A store as session_save leaves it.
	@(private = "file")
	so_store :: proc(dir: string, tabs: []So_Tab) {
		plat.dir_create(dir)
		plat.dir_create(fmt.tprintf("%s\\backups", dir))
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, "newtpad-session 6\nactive 0\n")
		n := 0
		for t in tabs {
			b := -1
			if t.text != "" {
				b = n
				n += 1
				so_write(fmt.tprintf("%s\\backups\\backup-%d", dir, b), t.text)
			}
			fmt.sbprintf(&sb, "0 0 0 0 0 %d 0 0 0 0 0 0 - 0 %s\n", b, t.path)
		}
		fmt.sbprintf(&sb, "seq %d\n", 1000 + len(dir))
		so_write(fmt.tprintf("%s\\session.txt", dir), strings.to_string(sb))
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
			so_store(store, {{"", "torn\n"}})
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
