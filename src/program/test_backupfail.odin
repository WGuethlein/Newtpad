#+build-project-name !product
// Layer: program -- `backupfailtest`: a backup
// that cannot be written is said (footer, one card), keeps the last good backup,
// and is retried.
//
// Real failures, no hooks: a directory where the atomic write's temp file must
// go makes its CreateFileW fail; a directory named like the backup makes the
// commit fail; a directory named like session.txt's temp makes the session file
// fail. Every case runs in its own store under NEWTPAD_SESSION_DIR (asserted
// not under %APPDATA%) and checks the bytes on disk. The dispatch arm is in
// test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	bf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	bf_root: string // the scratch NEWTPAD_SESSION_DIR this mode was started with

	@(private = "file")
	bf_seq: int

	// A fresh, empty store for one case, made the process's session root. False
	// (and a FAIL) if it would land under %APPDATA%: this batch is about that
	// store, and no case may ever write to the real one.
	@(private = "file")
	bf_store :: proc(bad: ^int, name: string) -> (string, bool) {
		bf_seq += 1
		dir := fmt.aprintf("%s\\backupfail-%d-%d-%s", bf_root, plat.process_id(), bf_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			bf_chk(bad, false, fmt.tprintf("store %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		r, _ := session_root()
		if r != dir {
			bf_chk(bad, false, fmt.tprintf("session_root %q is not the case's store %q", r, dir))
			return "", false
		}
		return dir, true
	}

	@(private = "file")
	bf_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	bf_backup :: proc(store: string, i: int) -> string {
		return fmt.tprintf("%s\\backups\\backup-%d", store, i)
	}

	// The backup index field of session line `k` (0-based tab), or -99.
	@(private = "file")
	bf_line_bidx :: proc(store: string, k: int) -> int {
		lines := strings.split_lines(bf_disk(fmt.tprintf("%s\\session.txt", store)), context.temp_allocator)
		at := 3 + k if len(lines) > 2 && lines[2] == SESSION_CHECKED else 2 + k
		if at >= len(lines) {return -99}
		f := strings.split_n(lines[at], " ", 7, context.temp_allocator)
		if len(f) < 6 {return -99}
		n, ok := strconv.parse_int(f[5])
		return n if ok else -99
	}

	// An untitled, modified tab holding `body`.
	@(private = "file")
	bf_add :: proc(a: ^App, body: string, path := "") -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(body), path, .UTF8)
		app_add(a, d)
		return d
	}

	@(private = "file")
	bf_append :: proc(d: ^Document, s: string) {
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)s)
	}

	// How many .Backup_Failed notices for `gen`, showing or waiting.
	@(private = "file")
	bf_cards :: proc(a: ^App, gen: u64) -> int {
		n := 0
		if a.notice != "" && a.notice_id == .Backup_Failed && a.notice_gen == gen {n += 1}
		for w in a.notice_wait {if w.id == .Backup_Failed && w.gen == gen {n += 1}}
		return n
	}

	backup_fail_test :: proc() -> int {
		bad := 0
		fmt.println("backupfailtest:")
		bf_root = strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer os.set_env("NEWTPAD_SESSION_DIR", bf_root)
		bad += bf_main_part()
		bad += bf_commit_part()
		bad += bf_session_txt_part()
		bad += bf_due_part()
		bad += bf_clean_part()
		bad += bf_cap_part()
		bad += bf_shift_part()
		bad += bf_restoreoff_adopt_part()
		bad += bf_recovered_off_part()
		bad += bf_reorder_part(.Swap)
		bad += bf_reorder_part(.Drag)
		bad += bf_reorder_part(.Close_Left)
		bad += bf_freed_part()
		bad += bf_card_part()
		bad += bf_card_now_part()
		bad += bf_past64_part()
		bad += bf_retry_only_part()
		bad += bf_stuck_part()
		bad += bf_pinned_part()
		bad += bf_reserve_part(false)
		bad += bf_reserve_part(true)
		bad += bf_many_part()
		bad += bf_names_part()
		bad += rv_wrongtab()
		bad += bf_f2_reread_part()
		bad += rv_dupgrow()
		bad += rv_saveas_recovered()
		bad += bf_f1_explorer_part()
		bad += rv_pidreuse()
		bad += da3_gone_part()
		bad += da3_alias_part()
		bad += da3_card_part()
		bad += da3_o1_part()
		bad += r3_txt_held_part()
		bad += r3_handover_part()
		return bad
	}

	// --- cases 1-6: one untitled tab, a blocked temp, then unblocked ------------
	@(private = "file")
	bf_main_part :: proc() -> (bad: int) {
		fmt.println("-- 1-6: a blocked temp file, then a good write --")
		store, ok := bf_store(&bad, "main")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			t: plat.Text
			d := bf_add(&a, "version one\n")
			gen := d.gen
			s1 := session_save(&a)
			b0 := bf_disk(bf_backup(store, 0))
			bf_chk(&bad, s1 && b0 == "version one\n" && !d.backup_failed, fmt.tprintf("1  first save %v: backup-0 %q, flag %v", s1, b0, d.backup_failed))

			// 2. The temp file's place is taken by a directory: CreateFileW fails.
			bf_append(d, "version two\n")
			blk := fmt.tprintf("%s.newtpad~", bf_backup(store, 0))
			made := plat.dir_create(blk)
			s2 := session_save(&a)
			b0 = bf_disk(bf_backup(store, 0))
			bidx := bf_line_bidx(store, 0)
			bf_chk(&bad, made && d.backup_failed && b0 == "version one\n" && bidx == 0, fmt.tprintf("2  temp blocked (%v), save %v: flag %v, backup-0 still %q, the line names backup %d", made, s2, d.backup_failed, b0, bidx))

			// 4. The tab says so, with a way on.
			run := tab_note_says(d, &t)
			notes, nn := tab_notes(d, &t)
			warn := nn == 1 && notes[0] == .Backup_Failed && tab_note_of(d, notes[0]).acts[0].cmd == .Save
			bf_chk(&bad, strings.contains(run, "cannot back up this text") && warn, fmt.tprintf("4  footer %q, warn %v", run, warn))

			// 5. One card for the episode, not one per retry.
			backup_notice_settle(&a)
			c1 := bf_cards(&a, gen)
			session_save(&a) // still failing
			backup_notice_settle(&a)
			c2 := bf_cards(&a, gen)
			msg := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			bf_chk(&bad, c1 == 1 && c2 == 1 && d.backup_failed, fmt.tprintf("5  cards after the first settle %d, after a second failing save and settle %d (flag %v)", c1, c2, d.backup_failed))
			bf_chk(&bad, strings.contains(msg, "“version one”") && strings.contains(msg, "Save the file to keep them") && a.notice_n_acts == 1 && a.notice_acts[0].cmd == .Save, fmt.tprintf("5  the card %q names the tab and offers Save (%d actions)", msg, a.notice_n_acts))

			// 3. What a crash now would restore: the older backup, not nothing.
			{
				r: App
				r.settings = settings_default()
				rok := session_restore(&r)
				body := ""
				n := 0
				for rd in r.docs {
					if rd == nil {continue}
					n += 1
					body = string(base_collect(rd))
				}
				bf_chk(&bad, rok && n == 1 && body == "version one\n", fmt.tprintf("3  restore of the failed store: %v, %d tab(s), bytes %q", rok, n, body))
				app_destroy(&r)
			}

			// 6. The blocker goes; the next save succeeds and takes the card down.
			plat.dir_remove(blk)
			s6 := session_save(&a)
			backup_notice_settle(&a)
			b0 = bf_disk(bf_backup(store, 0))
			run = tab_note_says(d, &t)
			c3 := bf_cards(&a, gen)
			bf_chk(&bad, s6 && !d.backup_failed && b0 == "version one\nversion two\n" && c3 == 0 && !strings.contains(run, "cannot back up this text") && !a.backup_card, fmt.tprintf("6  unblocked, save %v: flag %v, backup-0 %q, cards %d, footer %q", s6, d.backup_failed, b0, c3, run))
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// A tab's bytes, in the temp allocator.
	@(private = "file")
	base_collect :: proc(d: ^Document) -> []u8 {
		return base.pt_collect(&d.pt, context.temp_allocator)
	}

	// --- case 7: the commit itself fails ---------------------------------------
	@(private = "file")
	bf_commit_part :: proc() -> (bad: int) {
		fmt.println("-- 7: the commit is blocked --")
		store, ok := bf_store(&bad, "commit")
		if !ok {return}
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		made := plat.dir_create(bf_backup(store, 0))
		{
			a: App
			a.settings = settings_default()
			d := bf_add(&a, "never written\n")
			s := session_save(&a)
			tmp_left, _ := plat.path_exists(fmt.tprintf("%s.newtpad~", bf_backup(store, 0)))
			bf_chk(&bad, made && d.backup_failed && !tmp_left, fmt.tprintf("7  backup-0 is a directory (%v), save %v: flag %v, temp left %v", made, s, d.backup_failed, tmp_left))
			app_destroy(&a)
		}
		plat.dir_remove(bf_backup(store, 0))
		return
	}

	// --- case 8: session.txt cannot be written ---------------------------------
	@(private = "file")
	bf_session_txt_part :: proc() -> (bad: int) {
		fmt.println("-- 8: session.txt is blocked --")
		store, ok := bf_store(&bad, "sessiontxt")
		if !ok {return}
		clean := fmt.tprintf("%s\\clean.txt", store)
		plat.file_write_atomic(clean, transmute([]u8)string("on disk\n"))
		blk := fmt.tprintf("%s\\session.txt.newtpad~", store)
		made := plat.dir_create(blk)
		{
			a: App
			a.settings = settings_default()
			d1 := bf_add(&a, "first\n")
			d2 := bf_add(&a, "second\n")
			app_open_path(&a, clean)
			dc: ^Document
			for d in a.docs {if d != nil && d.path == clean {dc = d}}
			s := session_save(&a)
			b0 := bf_disk(bf_backup(store, 0))
			bf_chk(&bad, made && !s && d1.backup_failed && d2.backup_failed && dc != nil && !dc.backup_failed && b0 == "first\n", fmt.tprintf("8  session.txt blocked (%v), save %v: dirty flags %v %v, clean tab flag %v, backup-0 %q", made, s, d1.backup_failed, d2.backup_failed, dc.backup_failed if dc != nil else true, b0))
			app_destroy(&a)
		}
		plat.dir_remove(blk)
		return
	}

	// --- case 9: the autosave's decision ---------------------------------------
	@(private = "file")
	bf_due_part :: proc() -> (bad: int) {
		fmt.println("-- 9: autosave_due --")
		t0 := time.tick_now()
		sec :: proc(t: time.Tick, s: f64) -> time.Tick {return time.tick_add(t, time.Duration(s * f64(time.Second)))}
		waits := [4]f64{snapshot_wait_s(0.01), snapshot_wait_s(0.25), snapshot_wait_s(1), snapshot_wait_s(60)}
		bf_chk(&bad, waits == {10, 25, 30, 30}, fmt.tprintf("typing without a rest: snapshots of 0.01, 0.25, 1 and 60 s come every %v s (10, 25, 30, 30)", waits))
		base_ := autosave_due(true, 3, false, {}, t0)
		quiet := autosave_due(true, 1, false, {}, t0)
		clean := autosave_due(false, 3, true, {}, t0)
		bf_chk(&bad, base_ && !quiet && !clean, fmt.tprintf("9  no failure: 3 s idle %v, 1 s idle %v, not dirty %v", base_, quiet, clean))
		// A failing tab's retry: it runs a pass of its own when due, and never
		// holds back new edits.
		r := Autosave_Sched{retry_at = sec(t0, BACKUP_RETRY_S)}
		at5 := autosave_due(false, 3, false, r, sec(t0, 5))
		at5e := autosave_due(true, 3, false, r, sec(t0, 5))
		at11 := autosave_due(false, 0, false, r, sec(t0, 11))
		bf_chk(&bad, !at5 && at5e && at11, fmt.tprintf("9  a tab failing: no edits at 5 s %v, new edits at 5 s %v, the retry at 11 s %v", at5, at5e, at11))
		// A failed session.txt holds every pass back.
		h := Autosave_Sched{txt_hold = sec(t0, BACKUP_RETRY_S)}
		h5 := autosave_due(true, 3, true, h, sec(t0, 5))
		h11 := autosave_due(true, 3, false, h, sec(t0, 11))
		bf_chk(&bad, !h5 && h11, fmt.tprintf("9  session.txt failing: edits at 5 s (overdue) %v, at 11 s %v", h5, h11))
		// The backoff: 10, 20, 40 ... up to 300 s.
		steps := make([dynamic]f64, 0, 8, context.temp_allocator)
		iv := BACKUP_RETRY_S
		for _ in 0 ..< 7 {append(&steps, iv);iv = backup_retry_next(iv)}
		want := []f64{10, 20, 40, 80, 160, 300, 300}
		same := len(steps) == len(want)
		for w, i in want {if steps[i] != w {same = false}}
		bf_chk(&bad, same, fmt.tprintf("9  the backoff: intervals %v", steps))
		return
	}

	// --- review: one stuck tab, one healthy tab edited every second -
	// The main loop's own procedures (autosave_due, session_save with a clock,
	// autosave_after) over 950 simulated seconds. The healthy tab's backup is
	// never older than the normal interval; the stuck tab is tried at 10, 20, 40
	// ... 300 s; when it is unblocked a success resets it, and only it: a third
	// tab that stays stuck keeps its 300 s.
	@(private = "file")
	bf_stuck_part :: proc() -> (bad: int) {
		fmt.println("-- F3: one stuck tab does not starve a healthy one --")
		store, ok := bf_store(&bad, "stuck")
		if !ok {return}
		a: App
		a.settings = settings_default()
		healthy := bf_add(&a, "healthy\n")
		stuck := bf_add(&a, "stuck\n")
		other := bf_add(&a, "other\n")
		session_save(&a) // numbers 0, 1, 2 and good files
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		blk1 := fmt.tprintf("%s.newtpad~", bf_backup(store, stuck.backup_slot - 1))
		blk2 := fmt.tprintf("%s.newtpad~", bf_backup(store, other.backup_slot - 1))
		plat.dir_create(blk1)
		plat.dir_create(blk2)
		bf_append(stuck, "more\n")
		bf_append(other, "more\n")
		t0 := time.tick_now()
		at :: proc(t0: time.Tick, s: int) -> time.Tick {return time.tick_add(t0, time.Duration(s) * time.Second)}
		sched: Autosave_Sched
		dirty, tracked := false, false
		dirty_since := 0
		last_fresh, worst := 0, 0
		tries := make([dynamic]int, 0, 16, context.temp_allocator)
		prev_at := stuck.backup_retry_at
		unblock_at := 640
		for t in 1 ..= 950 {
			now := at(t0, t)
			if t == unblock_at {plat.dir_remove(blk1)}
			bf_append(healthy, "x")
			dirty = true
			if !tracked {tracked, dirty_since = true, t}
			overdue := f64(t - dirty_since) > SESSION_SNAPSHOT_MAX_S
			if autosave_due(dirty, 0, overdue, sched, now) {
				txt_ok := session_save(&a, true, now = now)
				autosave_after(&sched, &a, txt_ok, now)
				if txt_ok {dirty, tracked = false, false}
			}
			if bf_disk(bf_backup(store, healthy.backup_slot - 1)) == string(base_collect(healthy)) {last_fresh = t}
			worst = max(worst, t - last_fresh)
			if stuck.backup_retry_at != prev_at {
				append(&tries, t)
				prev_at = stuck.backup_retry_at
			}
		}
		gaps := make([dynamic]int, 0, 16, context.temp_allocator)
		for i in 1 ..< len(tries) {append(&gaps, tries[i] - tries[i - 1])}
		want := []int{10, 20, 40, 80, 160, 300}
		gaps_ok := len(gaps) >= len(want)
		for w, i in want {if i < len(gaps) && gaps[i] != w {gaps_ok = false}}
		reset := !stuck.backup_failed && stuck.backup_retry_s == 0 && bf_disk(bf_backup(store, stuck.backup_slot - 1)) == "stuck\nmore\n"
		bf_chk(&bad, worst <= int(SESSION_SNAPSHOT_MAX_S) + 1, fmt.tprintf("F3 the healthy tab's backup was at most %d s old (normal interval %.0f s)", worst, SESSION_SNAPSHOT_MAX_S))
		bf_chk(&bad, gaps_ok && reset && other.backup_failed && other.backup_retry_s == BACKUP_RETRY_MAX_S, fmt.tprintf("F3 the stuck tab was tried at %v (gaps %v); unblocked at %d s: reset %v; the third tab still failing %v at %.0f s", tries[:], gaps[:], unblock_at, reset, other.backup_failed, other.backup_retry_s))
		plat.dir_remove(blk2)
		app_destroy(&a)
		return
	}

	// --- case 10: tabs that need no backup are never "failed" -------------------
	@(private = "file")
	bf_clean_part :: proc() -> (bad: int) {
		fmt.println("-- 10: clean and saved tabs --")
		store, ok := bf_store(&bad, "clean")
		if !ok {return}
		p := fmt.tprintf("%s\\saved.txt", store)
		plat.file_write_atomic(p, transmute([]u8)string("saved\n"))
		// Every backup write would fail: a clean tab must still not be flagged.
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		blk := fmt.tprintf("%s.newtpad~", bf_backup(store, 0))
		plat.dir_create(blk)
		{
			a: App
			a.settings = settings_default()
			app_open_path(&a, p)
			ds: ^Document
			for d in a.docs {if d != nil && d.path == p {ds = d}}
			// A tab that WAS failing and has since been saved to its file.
			if ds != nil {ds.backup_failed = true}
			s := session_save(&a)
			bf_chk(&bad, ds != nil && !ds.modified && !ds.backup_failed && s, fmt.tprintf("10 a saved tab whose flag was set: save %v, flag now %v", s, ds.backup_failed if ds != nil else true))
			app_destroy(&a)
		}
		plat.dir_remove(blk)
		return
	}

	// --- the 128 MB cap: too large to back up is not a failed backup -----------
	@(private = "file")
	bf_cap_part :: proc() -> (bad: int) {
		fmt.println("-- cap: a tab over BACKUP_MAX --")
		store, ok := bf_store(&bad, "cap")
		if !ok {return}
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		blk := fmt.tprintf("%s.newtpad~", bf_backup(store, 0))
		plat.dir_create(blk)
		{
			a: App
			a.settings = settings_default()
			t: plat.Text
			big := make([]u8, BACKUP_MAX + 1)
			for &c in big {c = 'a'}
			d := new(Document)
			doc_from_content_into(d, big, "", .UTF8)
			app_add(&a, d)
			d.backup_failed = true // left from an earlier failure: must clear
			session_save(&a)
			backup_notice_settle(&a)
			run := tab_note_says(d, &t)
			bf_chk(&bad, d.modified && !d.backup_failed && bf_cards(&a, d.gen) == 0 && strings.contains(run, "too large for a backup") && !strings.contains(run, "cannot back up this text"), fmt.tprintf("cap  %d bytes, temp blocked: flag %v, cards %d, footer %q", d.pt.length, d.backup_failed, bf_cards(&a, d.gen), run))
			app_destroy(&a)
		}
		plat.dir_remove(blk)
		return
	}

	// --- review: a failed write after a tab to the left closed --------------
	// Ported from the review round. A and B saved; A is closed, so B moves to
	// position 0; then every backup write fails. B's last good backup must stay
	// on disk, named by session.txt, and a crash-restore must give back B's text.
	@(private = "file")
	bf_shift_part :: proc() -> (bad: int) {
		fmt.println("-- DA1: a failed write after a tab to the left closed --")
		store, ok := bf_store(&bad, "shift")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			_ = bf_add(&a, "AAA discarded\n")
			db := bf_add(&a, "BBB only copy\n")
			session_save(&a)
			app_close(&a, 0) // A closed: B moves to position 0
			bf_append(db, "more\n")
			// Every write fails: both temp names are taken by a directory.
			blk0 := fmt.tprintf("%s.newtpad~", bf_backup(store, 0))
			blk1 := fmt.tprintf("%s.newtpad~", bf_backup(store, 1))
			plat.dir_create(blk0)
			plat.dir_create(blk1)
			s := session_save(&a)
			bidx := bf_line_bidx(store, 0)
			named := bf_disk(bf_backup(store, bidx)) if bidx >= 0 else "<none>"
			body := ""
			n := 0
			{
				r: App
				r.settings = settings_default()
				session_restore(&r)
				for rd in r.docs {if rd != nil {n += 1;body = string(base_collect(rd))}}
				app_destroy(&r)
			}
			bf_chk(&bad, db.backup_failed && named == "BBB only copy\n" && n == 1 && body == "BBB only copy\n", fmt.tprintf("DA1 save %v, flag %v; the line names backup %d = %q; crash-restore: %d tab(s), %q", s, db.backup_failed, bidx, named, n, body))
			plat.dir_remove(blk0)
			plat.dir_remove(blk1)
			app_destroy(&a)
		}
		return
	}

	// --- review: restore off, and an orphan is adopted ----------------------
	// The old session's unsaved texts must survive a start that does not restore it,
	// whatever else the start adopts: they are in the Recovered folder.
	@(private = "file")
	bf_restoreoff_adopt_part :: proc() -> (bad: int) {
		fmt.println("-- DA2: restore off + an adopted orphan --")
		store, ok := bf_store(&bad, "offadopt")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			bf_add(&a, "OLD SESSION untitled zero\n")
			bf_add(&a, "OLD SESSION untitled one\n")
			session_save(&a)
			app_destroy(&a)
		}
		w := fmt.tprintf("%s\\windows\\77", store)
		plat.dir_create(fmt.tprintf("%s\\windows", store))
		os.set_env("NEWTPAD_SESSION_DIR", w)
		{
			a: App
			a.settings = settings_default()
			bf_add(&a, "orphan text\n")
			session_save(&a)
			app_destroy(&a)
		}
		os.set_env("NEWTPAD_SESSION_DIR", store)
		{
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			st := session_start_restore(&a, false)
			bf_add(&a, "typed after the start\n")
			session_save(&a, true)
			old0, old1 := 0, 0
			names, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
			for n in names {
				b := bf_disk(fmt.tprintf("%s\\recovered\\%s", store, n))
				if b == "OLD SESSION untitled zero\n" {old0 += 1}
				if b == "OLD SESSION untitled one\n" {old1 += 1}
			}
			bf_chk(&bad, old0 == 1 && old1 == 1 && !st.restored, fmt.tprintf("DA2 restore off, adopted %d, restored %v: old texts in the Recovered folder %d and %d (files %v)", st.adopted, st.restored, old0, old1, names))
			app_destroy(&a)
		}
		return
	}

	// --- review: a Recovered text with Restore session off ------------------
	// The Recovered file may go only once its text is somewhere the NEXT start
	// opens. With restore off that is never a backup.
	@(private = "file")
	bf_recovered_off_part :: proc() -> (bad: int) {
		fmt.println("-- DA3: a Recovered text with Restore session off --")
		store, ok := bf_store(&bad, "recoff")
		if !ok {return}
		plat.dir_create(fmt.tprintf("%s\\recovered", store))
		f := fmt.tprintf("%s\\recovered\\2026-01-02 030405 0 Untitled.txt", store)
		plat.file_write_atomic(f, transmute([]u8)string("RECOVERED TEXT\n"))
		{ // start 1, restore off: the tab opens, the autosave and the exit save run
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			session_start_restore(&a, false)
			session_save(&a, true)
			session_save(&a, true)
			app_destroy(&a)
		}
		f_after1, _ := plat.path_exists(f)
		{ // start 2, restore off: the user types in a new tab
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			session_start_restore(&a, false)
			bf_add(&a, "new typing\n")
			session_save(&a, true)
			held := 0
			for d in a.docs {if d != nil && string(base_collect(d)) == "RECOVERED TEXT\n" {held += 1}}
			ex, _ := plat.path_exists(f)
			bf_chk(&bad, f_after1 && ex && held == 1, fmt.tprintf("DA3 the Recovered file after start 1 %v, after start 2 %v; tabs holding the text at start 2: %d", f_after1, ex, held))
			app_destroy(&a)
		}
		return
	}

	// --- review: a reorder, then a session.txt that fails, then a crash ------
	Reorder_Kind :: enum {Swap, Drag, Close_Left}

	// Two tabs with files, both dirty; the order changes; their backups are
	// written and session.txt is not; the process dies. The old session.txt is
	// what the next start reads: each tab must come back with ITS OWN text (the
	// old or the newer edits), never the other's -- a Save would write it over
	// the wrong file.
	@(private = "file")
	bf_reorder_part :: proc(kind: Reorder_Kind) -> (bad: int) {
		fmt.printfln("-- C1 (%v): a reorder, a failed session.txt, a crash --", kind)
		store, ok := bf_store(&bad, fmt.tprintf("reorder-%v", kind))
		if !ok {return}
		px := fmt.tprintf("%s\\x.txt", store)
		py := fmt.tprintf("%s\\y.txt", store)
		plat.file_write_atomic(px, transmute([]u8)string("x file\n"))
		plat.file_write_atomic(py, transmute([]u8)string("y file\n"))
		{
			a: App
			a.settings = settings_default()
			if kind == .Close_Left {bf_add(&a, "left tab, discarded\n")}
			dx := bf_add(&a, "x file\n", px)
			dy := bf_add(&a, "y file\n", py)
			bf_append(dx, "X EDIT\n")
			bf_append(dy, "Y EDIT\n")
			session_save(&a)
			sx, sy := -1, -1
			for d, i in a.docs {if d == dx {sx = i};if d == dy {sy = i}}
			switch kind {
			case .Swap:
				app_swap_tabs(&a, sx, sy)
			case .Drag:
				// A drag is a run of neighbor swaps (ui_tabs.odin), there and back
				// and there again.
				app_swap_tabs(&a, sx, sy)
				app_swap_tabs(&a, sx, sy)
				app_swap_tabs(&a, sx, sy)
			case .Close_Left:
				app_close(&a, 0)
			}
			bf_append(dx, "X MORE\n")
			bf_append(dy, "Y MORE\n")
			blk := fmt.tprintf("%s\\session.txt.newtpad~", store)
			plat.dir_create(blk)
			s := session_save(&a)
			plat.dir_remove(blk)
			// The crash: no exit save. The next start reads the old session.txt.
			xb, yb := "<none>", "<none>"
			{
				r: App
				r.settings = settings_default()
				session_restore(&r)
				for rd in r.docs {
					if rd == nil {continue}
					if rd.path == px {xb = string(base_collect(rd))}
					if rd.path == py {yb = string(base_collect(rd))}
				}
				app_destroy(&r)
			}
			x_ok := strings.has_prefix(xb, "x file\nX EDIT\n") && !strings.contains(xb, "Y")
			y_ok := strings.has_prefix(yb, "y file\nY EDIT\n") && !strings.contains(yb, "X")
			bf_chk(&bad, !s && x_ok && y_ok, fmt.tprintf("C1 %v: session.txt write %v; crash-restore x.txt %q, y.txt %q", kind, s, xb, yb))
			app_destroy(&a)
		}
		return
	}

	// --- review round 4: one card for the whole app ------------------------------
	@(private = "file")
	bf_card_part :: proc() -> (bad: int) {
		fmt.println("-- D1: one card for many failing tabs --")
		store, ok := bf_store(&bad, "card")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			ds := [3]^Document{bf_add(&a, "one\n"), bf_add(&a, "two\n"), bf_add(&a, "three\n")}
			plat.dir_create(fmt.tprintf("%s\\backups", store))
			blk: [3]string
			for i in 0 ..< 3 {
				blk[i] = fmt.aprintf("%s.newtpad~", bf_backup(store, i))
				plat.dir_create(blk[i])
			}
			session_save(&a)
			backup_notice_settle(&a)
			n1 := bf_all_cards(&a)
			text := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			session_save(&a)
			backup_notice_settle(&a)
			n2 := bf_all_cards(&a)
			bf_chk(&bad, n1 == 1 && n2 == 1 && strings.contains(text, "in 3 tabs") && strings.contains(text, "may be lost") && strings.contains(text, "Save the files"), fmt.tprintf("D1 three failing tabs: cards %d, after a second failing save %d; %q", n1, n2, text))
			for b in blk {plat.dir_remove(b)}
			session_save(&a)
			backup_notice_settle(&a)
			n3 := bf_all_cards(&a)
			bf_chk(&bad, n3 == 0 && !a.backup_card, fmt.tprintf("D1 the backups succeed: cards %d", n3))
			// A new episode, one tab: one new card that names it.
			plat.dir_create(blk[1])
			bf_append(ds[1], "more\n")
			session_save(&a)
			backup_notice_settle(&a)
			n4 := bf_all_cards(&a)
			text4 := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			// The user saves that tab: the card goes at the next settle, with no
			// autosave in between.
			p := fmt.tprintf("%s\\two.txt", store)
			saved := doc_save(ds[1], p)
			backup_notice_settle(&a)
			n5 := bf_all_cards(&a)
			bf_chk(&bad, n4 == 1 && strings.contains(text4, "in “two”") && strings.contains(text4, "may be lost") && saved && n5 == 0, fmt.tprintf("D1 a new episode, one tab: cards %d (%q); saved %v, cards after %d", n4, text4, saved, n5))
			plat.dir_remove(blk[1])
			app_destroy(&a)
		}
		return
	}

	// Every .Backup_Failed notice, showing or waiting, whatever its tab.
	@(private = "file")
	bf_all_cards :: proc(a: ^App) -> int {
		n := 0
		if a.notice != "" && a.notice_id == .Backup_Failed {n += 1}
		for w in a.notice_wait {if w.id == .Backup_Failed {n += 1}}
		return n
	}

	// --- review: pins past eight, the bounded start, a released pin ---------------
	PIN_N :: 10

	@(private = "file")
	bf_pinned_part :: proc() -> (bad: int) {
		fmt.printfln("-- pins: %d backups held at a start, then released --", PIN_N)
		store, ok := bf_store(&bad, "pinned")
		if !ok {return}
		texts: [PIN_N]string
		{
			a: App
			a.settings = settings_default()
			for i in 0 ..< PIN_N {
				texts[i] = fmt.aprintf("pinned text %d\n", i)
				bf_add(&a, texts[i])
			}
			session_save(&a)
			app_destroy(&a)
		}
		holds: [PIN_N]rawptr
		held := 0
		for i in 0 ..< PIN_N {
			h, hok := plat.file_hold_for_test(bf_backup(store, i), false)
			holds[i] = h
			if hok {held += 1}
		}
		{
			a: App
			a.settings = settings_default()
			g_read_sleeps = 0
			t0 := time.tick_now()
			st := session_start_restore(&a, true)
			ms := time.duration_milliseconds(time.tick_since(t0))
			sleeps := g_read_sleeps
			pins := 0
			for i in 0 ..< PIN_N {if session_pinned(i) {pins += 1}}
			bf_chk(&bad, held == PIN_N && pins == PIN_N && sleeps * 50 <= START_READ_BUDGET_MS && ms < 1500, fmt.tprintf("pins held %d: pinned %d; the start slept %d x 50 ms, took %.0f ms (budget %d ms)", held, pins, sleeps, ms, START_READ_BUDGET_MS))
			_ = st
			// A new tab takes a number outside the pins and keeps it.
			nd := bf_add(&a, "typed while pinned\n")
			session_save(&a, true)
			slot1 := nd.backup_slot
			// Release three; a retry moves exactly those, and nothing else moves.
			for i in 0 ..< 3 {plat.file_release_for_test(holds[i])}
			session_retry_pinned()
			session_save(&a, true)
			slot2 := nd.backup_slot
			left := 0
			for i in 0 ..< PIN_N {if session_pinned(i) {left += 1}}
			mine := bf_disk(bf_backup(store, slot2 - 1)) if slot2 > 0 else "<none>"
			bf_chk(&bad, slot1 > PIN_N && slot1 == slot2 && left == PIN_N - 3 && mine == "typed while pinned\n", fmt.tprintf("pins: the new tab took backup %d, after three releases %d (holds %q); still pinned %d", slot1 - 1, slot2 - 1, mine, left))
			for i in 3 ..< PIN_N {plat.file_release_for_test(holds[i])}
			// Untouched while held: each pinned file still holds its own text.
			intact := 0
			for i in 3 ..< PIN_N {if bf_disk(bf_backup(store, i)) == texts[i] {intact += 1}}
			session_retry_pinned()
			session_save(&a, true)
			left2 := 0
			for i in 0 ..< PIN_N {if session_pinned(i) {left2 += 1}}
			rec, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
			found := 0
			for t in texts {
				for f in rec {if bf_disk(fmt.tprintf("%s\\recovered\\%s", store, f)) == t {found += 1;break}}
			}
			bf_chk(&bad, intact == PIN_N - 3 && left2 == 0 && found == PIN_N && nd.backup_slot == slot1, fmt.tprintf("pins: intact while held %d; all released: pinned %d, texts in Recovered %d of %d; the new tab's number %d", intact, left2, found, PIN_N, nd.backup_slot - 1))
			app_destroy(&a)
		}
		return
	}

	// --- review/C2: a start that did not restore reserves the old backups ----
	@(private = "file")
	bf_reserve_part :: proc(unreadable: bool) -> (bad: int) {
		label := "unreadable session.txt" if unreadable else "restore off"
		fmt.printfln("-- C2: %s reserves the old backups --", label)
		store, ok := bf_store(&bad, "reserve-bad" if unreadable else "reserve-off")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			bf_add(&a, "old zero\n")
			bf_add(&a, "old one\n")
			session_save(&a)
			app_destroy(&a)
		}
		if unreadable {
			// Not a session at all: "newtpad-session 99" would still be READ (any
			// version is accepted), which is the restore path, not this one.
			plat.file_write_atomic(fmt.tprintf("%s\\session.txt", store), transmute([]u8)string("not a session\nactive 0\n"))
		}
		{
			a: App
			a.settings = settings_default()
			a.settings.restore_session = !unreadable
			st := session_start_restore(&a, unreadable)
			d := bf_add(&a, "new typing\n")
			session_save(&a, true)
			bf_append(d, "more\n")
			session_save(&a, true)
			b0, b1 := bf_disk(bf_backup(store, 0)), bf_disk(bf_backup(store, 1))
			// Unreadable: the new number is above anything a session.txt can name.
			num_ok := d.backup_slot - 1 >= NUMBER_BASE_UNKNOWN if unreadable else d.backup_slot > 2
			old := b0 == "old zero\n" && b1 == "old one\n"
			{ // its texts are read: they are Recovered tabs, and no new text takes their numbers
				rec, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
				old = b0 == "<missing>" && b1 == "<missing>" && len(rec) == 2 && st.opened == 2
			}
			bf_chk(&bad, !st.restored && old && num_ok, fmt.tprintf("C2 %s: after two saves with the sweep on, backup-0 %q, backup-1 %q; the new tab took backup %d", label, b0, b1, d.backup_slot - 1))
			app_destroy(&a)
		}
		if !unreadable {
			// The next start with restore on: the same two tabs, once each.
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			z, o := 0, 0
			for d in a.docs {
				if d == nil {continue}
				b := string(base_collect(d))
				if b == "old zero\n" {z += 1}
				if b == "old one\n" {o += 1}
			}
			rec, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
			bf_chk(&bad, z == 1 && o == 1, fmt.tprintf("C2 the next start with restore on: opened %d, tabs with the old texts %d and %d, recovered %v", st.opened, z, o, rec))
			app_destroy(&a)
		}
		return
	}

	// --- review: more Recovered files than the tab limit; a 65th dirty tab -----
	@(private = "file")
	bf_many_part :: proc() -> (bad: int) {
		N :: MAX_SESSION_TABS + 6
		fmt.printfln("-- C4: %d files in the Recovered folder --", N)
		store, ok := bf_store(&bad, "many")
		if !ok {return}
		dir := fmt.tprintf("%s\\recovered", store)
		plat.dir_create(dir)
		for i in 0 ..< N {
			f := fmt.tprintf("%s\\2026-01-02 030405 %d Untitled.txt", dir, i)
			plat.file_write_atomic(f, transmute([]u8)fmt.tprintf("recovered %d\n", i))
		}
		// C9: a file of another shape is neither opened nor deleted.
		other := fmt.tprintf("%s\\my notes.txt", dir)
		plat.file_write_atomic(other, transmute([]u8)string("mine\n"))
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			msg := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			act := a.notice_n_acts == 1 && a.notice_acts[0].cmd == .Open_Recovered_Folder
			bf_chk(&bad, st.opened == MAX_SESSION_TABS && st.more == 6 && strings.contains(msg, "6 more unsaved texts are in the Recovered folder.") && act, fmt.tprintf("C4 opened %d, more %d; %q, folder action %v", st.opened, st.more, msg, act))
			// Each Recovered tab "edited" (its revision moves, its text does not):
			// an unedited one needs no backup (O1), and this case is about the
			// backups of edited ones.
			for d in a.docs {if d != nil && d.recovered_file != "" {d.revision += 1}}
			// One more dirty tab past the limit: it is backed up all the same.
			extra := bf_add(&a, "the 65th tab\n")
			session_save(&a, true)
			all := strings.split_lines(strings.trim_right(bf_disk(fmt.tprintf("%s\\session.txt", store)), "\n"), context.temp_allocator)
			// The tab lines: not `checked` before them, and not `order`, `seq` and `sum` after them.
			lines := all[1:]
			for w in ([]string{"sum ", "seq ", "order "}) {if len(lines) > 0 && strings.has_prefix(lines[len(lines) - 1], w) {lines = lines[:len(lines) - 1]}}
			eb := bf_disk(bf_backup(store, extra.backup_slot - 1)) if extra.backup_slot > 0 else "<none>"
			left, _ := plat.dir_entries(dir, context.temp_allocator)
			bf_chk(&bad, len(lines) - 2 == MAX_SESSION_TABS + 1 && eb == "the 65th tab\n" && !extra.backup_failed && len(left) == 7 && bf_disk(other) == "mine\n", fmt.tprintf("C4 tabs in session.txt %d; the tab over the limit's backup %q; files left in Recovered %d (6 + the user's own, which holds %q)", len(lines) - 2, eb, len(left), bf_disk(other)))
			app_destroy(&a)
		}
		{
			// Every text is accounted for at the next start: 65 restored, and the
			// 6 still in the folder.
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			miss := 0
			for i in 0 ..< N {
				t := fmt.tprintf("recovered %d\n", i)
				n := 0
				for d in a.docs {if d != nil && string(base_collect(d)) == t {n += 1}}
				left, _ := plat.dir_entries(dir, context.temp_allocator)
				for f in left {if bf_disk(fmt.tprintf("%s\\%s", dir, f)) == t {n += 1}}
				if n != 1 {miss += 1}
			}
			bf_chk(&bad, miss == 0 && st.more == 6, fmt.tprintf("C4 the next start: texts not held exactly once %d; more %d", miss, st.more))
			app_destroy(&a)
		}
		return
	}

	// --- review: Recovered file names -----------------------------------------
	@(private = "file")
	bf_names_part :: proc() -> (bad: int) {
		fmt.println("-- C5: names in the Recovered folder --")
		long := strings.concatenate({strings.repeat("n", 150, context.temp_allocator), ".json"}, context.temp_allocator)
		a := recovered_safe_name(long)
		b := recovered_safe_name("a<b>c:d|e?f*g.txt")
		c := recovered_safe_name("")
		_, shaped := recovered_shape(fmt.tprintf("2026-01-02 030405 7 %s.txt", a))
		_, mine := recovered_shape("notes.txt")
		bf_chk(&bad, strings.rune_count(a) == RECOVERED_NAME_MAX && strings.has_suffix(a, ".json") && b == "a_b_c_d_e_f_g.txt" && c == "Untitled" && shaped && !mine, fmt.tprintf("C5 a 155-character name -> %d characters ending %q; %q; %q; shaped %v, a user's file shaped %v", strings.rune_count(a), a[len(a) - 8:], b, c, shaped, mine))
		// A name ending in " (2)" keeps it; a taken name's counter is in the number.
		n1, s1 := recovered_shape("2026-01-02 030405 7 notes (2).txt")
		n2, s2 := recovered_shape("2026-01-02 030405 7-2 notes.txt")
		_, s3 := recovered_shape("2026-01-02 030405 7-x notes.txt")
		bf_chk(&bad, s1 && n1 == "notes (2)" && s2 && n2 == "notes" && !s3, fmt.tprintf("C5 \"notes (2)\" -> %q (%v); a taken name -> %q (%v); a bad counter shaped %v", n1, s1, n2, s2, s3))
		// Two moves of the same number and name in one second: both kept, apart.
		store, ok := bf_store(&bad, "collide")
		if ok {
			plat.dir_create(fmt.tprintf("%s\\backups", store))
			for t in ([]string{"first\n", "second\n"}) {
				src := fmt.tprintf("%s\\backups\\backup-3", store)
				plat.file_write_atomic(src, transmute([]u8)t)
				recovered_move(src, 3, "x (2)")
			}
			names, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", store), context.temp_allocator)
			titles := make([dynamic]string, 0, 2, context.temp_allocator)
			for f in names {if nm, sh := recovered_shape(f); sh {append(&titles, nm)}}
			bf_chk(&bad, len(names) == 2 && len(titles) == 2 && titles[0] == "x (2)" && titles[1] == "x (2)", fmt.tprintf("C5 two moves in one second: %v -> names %v", names, titles[:]))
		}
		return
	}

	// --- review 1(c): a closed tab's number is free only after a commit -----------
	// A and B saved; A is closed; a new tab C is typed in; session.txt fails; a
	// crash. The old session.txt still names A's file for an untitled tab: C must
	// not have written into it, or the restore gives A's tab C's text.
	@(private = "file")
	bf_freed_part :: proc() -> (bad: int) {
		fmt.println("-- 1(c): a closed tab's number, a new tab, a failed session.txt --")
		store, ok := bf_store(&bad, "freed")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			bf_add(&a, "AAA closed\n")
			bf_add(&a, "BBB kept\n")
			session_save(&a)
			app_close(&a, 0)
			dc := bf_add(&a, "CCC new\n")
			blk := fmt.tprintf("%s\\session.txt.newtpad~", store)
			plat.dir_create(blk)
			s := session_save(&a)
			plat.dir_remove(blk)
			c_num := dc.backup_slot - 1
			got := make([dynamic]string, 0, 4, context.temp_allocator)
			{
				r: App
				r.settings = settings_default()
				session_restore(&r)
				for rd in r.docs {if rd != nil {append(&got, strings.clone(string(base_collect(rd)), context.temp_allocator))}}
				app_destroy(&r)
			}
			// The old session.txt: A then B, each with its own text.
			good := len(got) == 2 && got[0] == "AAA closed\n" && got[1] == "BBB kept\n"
			bf_chk(&bad, !s && c_num >= 2 && good, fmt.tprintf("1c session.txt write %v; the new tab took backup %d; crash-restore %q", s, c_num, got[:]))
			// Once a session.txt without A commits, its number is free again.
			session_save(&a)
			dd := bf_add(&a, "DDD later\n")
			session_save(&a)
			bf_chk(&bad, dd.backup_slot - 1 == 0, fmt.tprintf("1c after a commit, a newer tab takes the freed backup %d", dd.backup_slot - 1))
			app_destroy(&a)
		}
		return
	}

	// --- review: a retry writes only what failed ------------------------------
	// A's backup is good; B's fails. The retry must not write A's file again: a
	// mark put into A's file stays. Then A changes: the retry writes it.
	@(private = "file")
	bf_retry_only_part :: proc() -> (bad: int) {
		fmt.println("-- C7: a retry writes only the failed backups --")
		store, ok := bf_store(&bad, "retryonly")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			da := bf_add(&a, "AAA good\n")
			db := bf_add(&a, "BBB failing\n")
			session_save(&a)
			bf_append(db, "more\n")
			blk := fmt.tprintf("%s.newtpad~", bf_backup(store, db.backup_slot - 1))
			plat.dir_create(blk)
			session_save(&a)
			fa := bf_backup(store, da.backup_slot - 1)
			plat.file_write_atomic(fa, transmute([]u8)string("MARKMARK\n"))  // the same size: a rewrite of an unchanged file is what this catches
			session_save(&a, true)
			kept := bf_disk(fa)
			named := bf_line_bidx(store, 0) == da.backup_slot - 1
			bf_append(da, "changed\n")
			session_save(&a, true, now = time.tick_now())
			after := bf_disk(fa)
			bf_chk(&bad, kept == "MARKMARK\n" && named && after == "AAA good\nchanged\n" && db.backup_failed, fmt.tprintf("C7 a retry with A unchanged: A's file %q (named %v); A changed: %q; B still failing %v", kept, named, after, db.backup_failed))
			plat.dir_remove(blk)
			app_destroy(&a)
		}
		return
	}

	// --- second review round: the reviewer's probes R1-R4, ported --------------
	@(private = "file")
	rv_chk :: proc(bad: ^int, ok: bool, label: string) {bf_chk(bad, ok, label)}
	@(private = "file")
	rv_disk :: proc(p: string) -> string {return bf_disk(p)}
	// Unlike bf_add, marks the tab modified whatever its content.
	@(private = "file")
	rv_add :: proc(a: ^App, body: string, path := "") -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(body), path, .UTF8)
		d.modified = true
		app_add(a, d)
		return d
	}
	@(private = "file")
	rv_bytes :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}
	@(private = "file")
	rv_count :: proc(a: ^App, root: string, text: string) -> (tabs, rec: int) {
		for d in a.docs {if d != nil && rv_bytes(d) == text {tabs += 1}}
		names, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", root), context.temp_allocator)
		for f in names {if rv_disk(fmt.tprintf("%s\\recovered\\%s", root, f)) == text {rec += 1}}
		return
	}
	// A fresh store, through bf_store's %APPDATA% guard.
	@(private = "file")
	rv_root :: proc(name: string) -> string {
		bad: int
		dir, _ := bf_store(&bad, name)
		return dir
	}

	// R1: a session.txt names a number whose file is gone; a start that does not
	// read session.txt reuses the number; a crash before commit; a restore-on start
	// puts another text into the tab with a path.
	@(private = "file")
	rv_wrongtab :: proc() -> (bad: int) {
		fmt.println("-- R1: missing-but-named number reused by a restore-off run --")
		root := rv_root("wrongtab")
		pfile := fmt.tprintf("%s\\user.txt", root)
		plat.file_write_atomic(pfile, transmute([]u8)string("USER FILE ON DISK\n"))
		b0 := fmt.tprintf("%s\\backups\\backup-0", root)
		{ // run 0: P dirty, number 0, committed
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			d := rv_add(&a, "P EDITS\n", strings.clone(pfile))
			d.disk_stamp = plat.file_stamp(pfile)
			session_save(&a)
			app_destroy(&a)
		}
		{ // run 1: restore on; backup-0 held with share-delete: lost, moved to Recovered. Crash (no save).
			h, _ := plat.file_hold_for_test(b0, true)
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			plat.file_release_for_test(h)
			// the user discards the Recovered tab
			for d, i in a.docs {if d != nil && d.recovered_file != "" {close_now(&a, i);break}}
			fmt.printfln("     run1: opened %d, backup-0 now %q", st.opened, rv_disk(b0))
			app_destroy(&a) // crash: nothing saved
		}
		{ // run 2: restore OFF. A new untitled text; session.txt cannot commit; crash.
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			st2 := session_start_restore(&a, false)
			for d, i in a.docs {if d != nil && d.recovered_file != "" {close_now(&a, i);break}}
			fmt.printfln("     run2: recovered opened %d (the user discards it)", st2.opened)
			rv_add(&a, "SOMEONE ELSE'S TEXT\n")
			blk := fmt.tprintf("%s\\session.txt.newtpad~", root)
			plat.dir_create(blk)
			s := session_save(&a, false)
			plat.dir_remove(blk)
			fmt.printfln("     run2: save %v, backup-0 %q", s, rv_disk(b0))
			app_destroy(&a)
		}
		{ // run 3: restore on.
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			got := "<no tab>"
			for d in a.docs {if d != nil && d.path == pfile {got = rv_bytes(d)}}
			rv_chk(&bad, got != "SOMEONE ELSE'S TEXT\n", fmt.tprintf("R1 tab %q holds %q", pfile, got))
			app_destroy(&a)
		}
		return
	}

	// R2: a Recovered file with restore off over N starts; then restore on.
	@(private = "file")
	rv_dupgrow :: proc() -> (bad: int) {
		fmt.println("-- R2: Recovered text with restore off for several starts --")
		root := rv_root("dupgrow")
		dir := fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		text := "ONE TEXT\n"
		plat.file_write_atomic(fmt.tprintf("%s\\2026-01-02 030405 0 Untitled.txt", dir), transmute([]u8)text)
		for i in 0 ..< 4 {
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			st := session_start_restore(&a, false)
			session_save(&a, !st.had_session || st.restored) // the exit save
			app_destroy(&a)
		}
		names, _ := plat.dir_entries(fmt.tprintf("%s\\backups", root), context.temp_allocator)
		a: App
		a.settings = settings_default()
		st := session_start_restore(&a, true)
		tabs, rec := rv_count(&a, root, text)
		// O1: an unedited Recovered tab writes no backup, so nothing piles up.
		rv_chk(&bad, len(names) == 0 && tabs == 1 && rec == 1, fmt.tprintf("O1 after 4 restore-off starts: backups %v; restore on: at most one tab holds the text: %d tab(s), %d Recovered file(s)", names, tabs, rec))
		rv_chk(&bad, tabs <= 2, fmt.tprintf("R2 after 4 restore-off starts: backups %v; restore on: opened %d, tabs holding it %d, Recovered files %d", names, st.opened, tabs, rec))
		app_destroy(&a)
		return
	}

	// R3: a Recovered tab saved (Save As) over its own Recovered file, then closed.
	@(private = "file")
	rv_saveas_recovered :: proc() -> (bad: int) {
		fmt.println("-- R3: Save As onto the Recovered file itself --")
		root := rv_root("saveas")
		dir := fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 0 notes.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("MY NOTES\n"))
		{
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			slot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" {slot = i}}
			d := a.docs[slot]
			ok := doc_save(d, strings.clone(f))
			after_save := rv_disk(f)
			session_save(&a)
			after_commit := rv_disk(f)
			fmt.printfln("     saved %v modified %v path %q; file after save %q, after autosave %q", ok, d.modified, d.path, after_save, after_commit)
			rv_chk(&bad, after_commit == "MY NOTES\n", fmt.tprintf("R3a autosave after Save As onto it: the user's saved file %q", after_commit))
			app_destroy(&a)
		}
		// and the close path, with no autosave in between. A fresh store: in the
		// first one the saved tab now has that file open, so no Recovered tab opens.
		root = rv_root("saveas2")
		dir = fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		f = fmt.tprintf("%s\\2026-01-02 030405 0 notes.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("MY NOTES\n"))
		{
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			slot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" {slot = i}}
			d := a.docs[slot]
			doc_save(d, strings.clone(f))
			close_now(&a, slot)
			after := rv_disk(f)
			rv_chk(&bad, after == "MY NOTES\n", fmt.tprintf("R3b closed after Save As onto it: the user's saved file %q", after))
			app_destroy(&a)
		}
		return
	}

	// R4: a dead torn-off window's store taken by a new process with the same pid.
	@(private = "file")
	rv_pidreuse :: proc() -> (bad: int) {
		fmt.println("-- R4: a store reused by a new window (same pid) --")
		root := rv_root("pidreuse")
		store := fmt.tprintf("%s\\windows\\4242", root)
		plat.dir_create(fmt.tprintf("%s\\windows", root))
		os.set_env("NEWTPAD_SESSION_DIR", store)
		{ // the window that died
			a: App
			a.settings = settings_default()
			rv_add(&a, "DEAD WINDOW A\n")
			rv_add(&a, "DEAD WINDOW B\n")
			session_save(&a)
			app_destroy(&a)
		}
		{ // the new window, same pid: session_use_window_store's choice of folder
			session_store_reset("")
			mine := window_store_pick(fmt.tprintf("%s\\windows", root), "4242")
			plat.dir_create(mine)
			os.set_env("NEWTPAD_SESSION_DIR", mine)
			fmt.printfln("     the new window's store: %q", mine)
			a: App
			a.settings = settings_default()
			rv_add(&a, "NEW WINDOW\n")
			session_save(&a, true) // can_sweep for a detach process: !had_session(primary&&...) = true
			app_destroy(&a)
		}
		b0 := rv_disk(fmt.tprintf("%s\\backups\\backup-0", store))
		b1 := rv_disk(fmt.tprintf("%s\\backups\\backup-1", store))
		rv_chk(&bad, b0 == "DEAD WINDOW A\n" || b1 == "DEAD WINDOW B\n", fmt.tprintf("R4 the dead window's texts: backup-0 %q, backup-1 %q", b0, b1))
		os.set_env("NEWTPAD_SESSION_DIR", root)
		return
	}

	// --- review 2, F1(c): the Recovered file opened as a file in another tab -----
	// Restore off keeps the file in the folder; the user opens it from Explorer
	// in a normal tab, edits and saves it, then closes the "Recovered - x" tab.
	// The file holds the user's saved edits: it must stay.
	@(private = "file")
	bf_f1_explorer_part :: proc() -> (bad: int) {
		fmt.println("-- F1(c): the Recovered file opened and saved in a normal tab --")
		store, ok := bf_store(&bad, "f1explorer")
		if !ok {return}
		dir := fmt.tprintf("%s\\recovered", store)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 0 notes.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("MY NOTES\n"))
		{
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			session_start_restore(&a, false)
			rslot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" {rslot = i}}
			opened := app_open_path(&a, strings.clone(f))
			nd: ^Document
			for d in a.docs {if d != nil && d.path == f {nd = d}}
			saved := false
			if nd != nil {
				bf_append(nd, "SAVED EDIT\n")
				saved = doc_save(nd, nd.path)
			}
			if rslot >= 0 {close_now(&a, rslot)}
			after := bf_disk(f)
			bf_chk(&bad, rslot >= 0 && opened && saved && after == "MY NOTES\nSAVED EDIT\n", fmt.tprintf("F1c Recovered tab %d, opened as a file %v, saved %v; after closing the Recovered tab the file holds %q", rslot, opened, saved, after))
			app_destroy(&a)
		}
		// The same file open (not edited) in a normal tab: closing the Recovered
		// tab must not delete the file under it, though its bytes are unchanged.
		g := fmt.tprintf("%s\\2026-01-02 030405 1 other.txt", dir)
		plat.file_write_atomic(g, transmute([]u8)string("OTHER\n"))
		{
			a: App
			a.settings = settings_default()
			a.settings.restore_session = false
			session_start_restore(&a, false)
			rslot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" && save_same_path(d.recovered_file, g) {rslot = i}}
			opened := app_open_path(&a, strings.clone(g))
			if rslot >= 0 {close_now(&a, rslot)}
			after := bf_disk(g)
			bf_chk(&bad, rslot >= 0 && opened && after == "OTHER\n", fmt.tprintf("F1c the file open in a tab, unchanged; after closing the Recovered tab (%d) it holds %q", rslot, after))
			app_destroy(&a)
		}
		// Another program writes the file while the Recovered tab is open (no tab
		// has it): it no longer holds the bytes Newtpad read, so it stays.
		h := fmt.tprintf("%s\\2026-01-02 030405 2 third.txt", dir)
		plat.file_write_atomic(h, transmute([]u8)string("THIRD\n"))
		{
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			rslot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" && save_same_path(d.recovered_file, h) {rslot = i}}
			plat.file_write_atomic(h, transmute([]u8)string("THIRD, CHANGED ELSEWHERE\n"))
			if rslot >= 0 {close_now(&a, rslot)}
			after := bf_disk(h)
			bf_chk(&bad, rslot >= 0 && after == "THIRD, CHANGED ELSEWHERE\n", fmt.tprintf("F1 the file changed by another program; after closing the Recovered tab (%d) it holds %q", rslot, after))
			app_destroy(&a)
		}
		return
	}

	// --- review 2, F2: session.txt unreadable at the start, readable at the save -
	// It names backup 0 (present) and backup 1 (missing). Held exclusively during
	// the start, released before the first save: the save reads it again, and the
	// new tab takes neither 0 nor 1.
	@(private = "file")
	bf_f2_reread_part :: proc() -> (bad: int) {
		fmt.println("-- F2: an unreadable session.txt read again at the first save --")
		store, ok := bf_store(&bad, "f2reread")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			bf_add(&a, "named zero\n")
			bf_add(&a, "named one\n")
			session_save(&a)
			app_destroy(&a)
		}
		plat.file_delete(bf_backup(store, 1))
		sp := fmt.tprintf("%s\\session.txt", store)
		h, hok := plat.file_hold_for_test(sp, false)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			plat.file_release_for_test(h)
			d := bf_add(&a, "new text\n")
			session_save(&a)
			n := d.backup_slot - 1
			b0 := ""
			for x in a.docs {if x != nil && x.recovered_file != "" {b0 = strings.clone(bf_disk(x.recovered_file), context.temp_allocator)}}
			bf_chk(&bad, hok && !st.restored && n != 0 && n != 1 && n < NUMBER_BASE_UNKNOWN && b0 == "named zero\n", fmt.tprintf("F2 held at start %v, restored %v; the new tab took backup %d; the Recovered tab's file %q", hok, st.restored, n, b0))
			app_destroy(&a)
		}
		return
	}

	// --- review 2 nit: the card describes the tabs failing NOW ------------------
	@(private = "file")
	bf_card_now_part :: proc() -> (bad: int) {
		fmt.println("-- D1: the card follows the failing tabs --")
		store, ok := bf_store(&bad, "cardnow")
		if !ok {return}
		pa := fmt.tprintf("%s\\alpha.txt", store)
		pb := fmt.tprintf("%s\\beta.txt", store)
		plat.file_write_atomic(pa, transmute([]u8)string("a\n"))
		plat.file_write_atomic(pb, transmute([]u8)string("b\n"))
		{
			a: App
			a.settings = settings_default()
			da := bf_add(&a, "a\n", pa)
			db := bf_add(&a, "b\n", pb)
			bf_append(da, "A EDIT\n")
			bf_append(db, "B EDIT\n")
			plat.dir_create(fmt.tprintf("%s\\backups", store))
			blk := [2]string{fmt.aprintf("%s.newtpad~", bf_backup(store, 0)), fmt.aprintf("%s.newtpad~", bf_backup(store, 1))}
			for b in blk {plat.dir_create(b)}
			session_save(&a)
			backup_notice_settle(&a)
			t1 := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			f1a, f1b := da.backup_failed, db.backup_failed
			saved := doc_save(da, pa)
			backup_notice_settle(&a)
			t2 := strings.clone(a.notice, context.temp_allocator) // the notice buffer is reused
			cards := bf_all_cards(&a)
			bf_chk(&bad, strings.contains(t1, "in 2 tabs") && saved && strings.contains(t2, "in beta.txt") && cards == 1, fmt.tprintf("D1 two failing (backups %d %d, failed %v %v): %q; alpha saved %v: %q (cards %d)", da.backup_slot - 1, db.backup_slot - 1, f1a, f1b, t1, saved, t2, cards))
			for b in blk {plat.dir_remove(b)}
			app_destroy(&a)
		}
		return
	}

	// --- review 2 nit: a clean tab past the 64th line has no good backup --------
	@(private = "file")
	bf_past64_part :: proc() -> (bad: int) {
		fmt.println("-- nit: a clean tab past the session's tab limit --")
		store, ok := bf_store(&bad, "past64")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			for i in 0 ..< MAX_SESSION_TABS {bf_add(&a, fmt.tprintf("tab %d\n", i))}
			p := fmt.tprintf("%s\\last.txt", store)
			plat.file_write_atomic(p, transmute([]u8)string("last\n"))
			d := bf_add(&a, "last\n", p)
			bf_append(d, "EDIT\n")
			session_save(&a)
			good1 := d.backup_good
			saved := doc_save(d, p)
			session_save(&a)
			gone := bf_disk(bf_backup(store, d.backup_slot - 1)) == "<missing>"
			bf_chk(&bad, good1 && saved && !d.backup_good && gone, fmt.tprintf("nit the 65th tab dirty: good %v; saved %v: good %v, its old file swept %v", good1, saved, d.backup_good, gone))
			app_destroy(&a)
		}
		return
	}

	// --- third review round: the reviewer's probes P1, P2, P4, P5, ported --------

	// P1: a dirty tab's backup deleted by another program; the tab not edited
	// since. The autosave and the exit save must write it again. Also: the file
	// truncated to zero bytes, and the file replaced by a directory.
	@(private = "file")
	da3_gone_part :: proc() -> (bad: int) {
		fmt.println("-- P1: a backup deleted, truncated or replaced by another program --")
		Harm :: enum {Delete, Truncate, Directory}
		for harm in Harm {
			store, ok := bf_store(&bad, fmt.tprintf("da3gone-%v", harm))
			if !ok {continue}
			a: App
			a.settings = settings_default()
			session_start_restore(&a, true)
			d := rv_add(&a, "ONLY COPY\n")
			session_save(&a)
			bp := bf_backup(store, d.backup_slot - 1)
			before := bf_disk(bp)
			switch harm {
			case .Delete:
				plat.file_delete(bp)
			case .Truncate:
				plat.file_write_atomic(bp, nil)
			case .Directory:
				plat.file_delete(bp)
				plat.dir_create(bp)
			}
			session_save(&a, true, now = time.tick_now()) // the autosave
			mid := bf_disk(bp)
			if harm == .Directory {plat.dir_remove(bp)} // the directory goes away again
			session_save(&a) // the exit save (hot exit)
			after := bf_disk(bp)
			app_destroy(&a)
			b: App
			b.settings = settings_default()
			session_start_restore(&b, true)
			tabs, rec := rv_count(&b, store, "ONLY COPY\n")
			app_destroy(&b)
			want_mid := harm != .Directory
			bf_chk(&bad, (!want_mid || mid == "ONLY COPY\n") && after == "ONLY COPY\n" && tabs + rec >= 1, fmt.tprintf("P1 %v: before %q, after the autosave %q, after the exit save %q; next start tabs %d recovered %d", harm, before, mid, after, tabs, rec))
		}
		return
	}

	// P2: the Recovered file is open in a tab through a directory junction (a
	// second spelling of the same file). recovered_open must not open a second
	// "Recovered - x" tab for it (A4), and an edited Recovered tab's commit must
	// keep the file the other tab has open (the file-ID compare, A2).
	@(private = "file")
	da3_alias_part :: proc() -> (bad: int) {
		fmt.println("-- P2: a Recovered file open through a junction --")
		store, ok := bf_store(&bad, "da3alias")
		if !ok {return}
		junc := fmt.tprintf("%s-junction", store)
		// A junction needs no elevation. Made by PowerShell, not cmd: cmd /c
		// mangles a command line whose every argument is quoted.
		mk := fmt.tprintf("New-Item -ItemType Junction -Path '%s' -Target '%s' | Out-Null", junc, store)
		code, ran := plat.process_run_wait("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", {"-NoProfile", "-NonInteractive", "-Command", mk}, 30_000)
		if !ran || code != 0 {
			bf_chk(&bad, false, fmt.tprintf("P2 the junction was not made (ran %v, exit %d)", ran, code))
			return
		}
		defer plat.dir_remove(junc) // the link only; the store stays
		dir := fmt.tprintf("%s\\recovered", store)
		plat.dir_create(dir)
		fname := "2026-01-02 030405 0 alias.txt"
		f := fmt.tprintf("%s\\%s", dir, fname)
		plat.file_write_atomic(f, transmute([]u8)string("ALIAS\n"))
		// A second Recovered file that does get a tab: its commit must not touch f.
		g := fmt.tprintf("%s\\2026-01-02 030405 1 other.txt", dir)
		plat.file_write_atomic(g, transmute([]u8)string("OTHER\n"))
		{
			a: App
			a.settings = settings_default()
			opened := app_open_path(&a, strings.clone(fmt.tprintf("%s\\recovered\\%s", junc, fname)))
			o, _, _ := recovered_open(&a)
			dup := 0
			for d in a.docs {if d != nil && d.recovered_file != "" && save_same_path(d.recovered_file, f) {dup += 1}}
			bf_chk(&bad, opened && o == 1 && dup == 0, fmt.tprintf("P2 open through the junction %v; recovered_open opened %d (want 1: only other.txt); a Recovered tab for alias.txt: %d", opened, o, dup))
			app_destroy(&a)
		}
		{
			// recovered_release itself: a Recovered tab pointed at f while f is open
			// through the junction. The delete must see the same file by its ID.
			a: App
			a.settings = settings_default()
			app_open_path(&a, strings.clone(fmt.tprintf("%s\\recovered\\%s", junc, fname)))
			d := rv_add(&a, "ALIAS\n")
			d.recovered_file = strings.clone(f)
			d.recovered_stamp = plat.file_stamp_id(f)
			recovered_release(&a, d)
			left := bf_disk(f)
			bf_chk(&bad, left == "ALIAS\n", fmt.tprintf("P2 a release while the file is open through the junction: the file holds %q", left))
			app_destroy(&a)
		}
		return
	}

	// P4: the card closed by the user, then a second tab starts failing.
	@(private = "file")
	da3_card_part :: proc() -> (bad: int) {
		fmt.println("-- P4: a closed card, then another tab fails --")
		store, ok := bf_store(&bad, "da3card")
		if !ok {return}
		a: App
		a.settings = settings_default()
		bf_add(&a, "A\n")
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		b0 := fmt.aprintf("%s.newtpad~", bf_backup(store, 0))
		plat.dir_create(b0)
		session_save(&a)
		backup_notice_settle(&a)
		c1 := bf_all_cards(&a)
		notice_next(&a) // the user closes the card
		c2 := bf_all_cards(&a)
		// The same tab failing again: the closed card stays closed.
		session_save(&a)
		backup_notice_settle(&a)
		c2b := bf_all_cards(&a)
		b1 := fmt.aprintf("%s.newtpad~", bf_backup(store, 1))
		plat.dir_create(b1)
		db := bf_add(&a, "B\n")
		session_save(&a)
		backup_notice_settle(&a)
		c3 := bf_all_cards(&a)
		text := strings.clone(a.notice, context.temp_allocator)
		// And the same count again: no new card.
		session_save(&a)
		backup_notice_settle(&a)
		c4 := bf_all_cards(&a)
		bf_chk(&bad, c1 == 1 && c2 == 0 && c2b == 0 && c3 == 1 && strings.contains(text, "in 2 tabs") && c4 == 1, fmt.tprintf("P4 card: first %d, closed %d (after a save %d), a second tab fails (B failed %v): cards %d (%q); the next save %d", c1, c2, c2b, db.backup_failed, c3, text, c4))
		plat.dir_remove(b0)
		plat.dir_remove(b1)
		app_destroy(&a)
		return
	}

	// P5: an unedited Recovered tab whose file the user deletes in Explorer. The
	// next save must back it up (O1 skips it only while its file exists).
	@(private = "file")
	da3_o1_part :: proc() -> (bad: int) {
		fmt.println("-- P5: an unedited Recovered tab whose file is deleted --")
		store, ok := bf_store(&bad, "da3o1")
		if !ok {return}
		dir := fmt.tprintf("%s\\recovered", store)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 0 gone.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("RECOVERED GONE\n"))
		a: App
		a.settings = settings_default()
		session_start_restore(&a, true)
		session_save(&a, true, now = time.tick_now())
		nb0, _ := plat.dir_entries(fmt.tprintf("%s\\backups", store), context.temp_allocator)
		plat.file_delete(f)
		session_save(&a, true, now = time.tick_now())
		nb1, _ := plat.dir_entries(fmt.tprintf("%s\\backups", store), context.temp_allocator)
		app_destroy(&a)
		b: App
		b.settings = settings_default()
		session_start_restore(&b, true)
		tabs, rec := rv_count(&b, store, "RECOVERED GONE\n")
		app_destroy(&b)
		bf_chk(&bad, len(nb0) == 0 && len(nb1) == 1 && tabs + rec >= 1, fmt.tprintf("P5 the file deleted: backups before %v, after %v; next start tabs %d recovered %d", nb0, nb1, tabs, rec))
		return
	}

	// A3: session.txt is held back after a failed write. A tab edited after that
	// pass was never tried, yet the next start would not find its edits either.
	@(private = "file")
	r3_txt_held_part :: proc() -> (bad: int) {
		fmt.println("-- A3: session.txt held back, then a new tab is edited --")
		store, ok := bf_store(&bad, "txtheld")
		if !ok {return}
		blk := fmt.tprintf("%s\\session.txt.newtpad~", store)
		made := plat.dir_create(blk)
		a: App
		a.settings = settings_default()
		t: plat.Text
		sched: Autosave_Sched
		da := bf_add(&a, "AAA\n")
		txt_ok := session_save(&a, true, now = time.tick_now())
		autosave_after(&sched, &a, txt_ok, time.tick_now())
		a_flag := da.backup_failed
		da.modified = false // A saved by the user
		dc := bf_add(&a, "CCC\n") // edited while session.txt is held: no save runs
		held := sched.txt_hold != {}
		// What main.odin runs each frame.
		if sched.txt_hold != {} {session_txt_held_flag(&a)}
		backup_notice_settle(&a)
		run := tab_note_says(dc, &t)
		cards := bf_all_cards(&a)
		text := strings.clone(a.notice, context.temp_allocator)
		bf_chk(&bad, made && !txt_ok && held && a_flag && strings.contains(run, "cannot back up this text") && cards == 1 && strings.contains(text, doc_name_said(dc)), fmt.tprintf("A3 session.txt blocked (%v), save %v, held %v, A flagged %v; A saved, C edited: C's footer %q; cards %d %q", made, txt_ok, held, a_flag, run, cards, text))
		// session.txt writable again: the next save clears C's flag.
		plat.dir_remove(blk)
		txt_ok = session_save(&a, true, now = time.tick_now())
		autosave_after(&sched, &a, txt_ok, time.tick_now())
		if sched.txt_hold != {} {session_txt_held_flag(&a)}
		backup_notice_settle(&a)
		bf_chk(&bad, txt_ok && !dc.backup_failed && bf_all_cards(&a) == 0, fmt.tprintf("A3 unblocked: save %v, C flagged %v, cards %d", txt_ok, dc.backup_failed, bf_all_cards(&a)))
		app_destroy(&a)
		return
	}

	// A6: a handover file left behind (the torn-off window never read it).
	// Written by the real writer, taken by the real start.
	@(private = "file")
	r3_handover_part :: proc() -> (bad: int) {
		fmt.println("-- A6: leftover handover files --")
		store, ok := bf_store(&bad, "handover")
		if !ok {return}
		DEAD :: 4294967280 // a multiple of 4 no process has
		clean := fmt.tprintf("%s\\clean.txt", store)
		plat.file_write_atomic(clean, transmute([]u8)string("on disk\n"))
		hroot := fmt.tprintf("%s\\handover-%d-7", store, DEAD)
		hclean := fmt.tprintf("%s\\handover-%d-8", store, DEAD)
		hmine := fmt.tprintf("%s\\handover-%d-9", store, plat.process_id())
		wdir := fmt.tprintf("%s\\windows\\%d", store, DEAD)
		plat.dir_create(fmt.tprintf("%s\\windows", store))
		plat.dir_create(wdir)
		hwin := fmt.tprintf("%s\\handover-%d-1", wdir, DEAD)
		w1, w2, w3, w4: bool
		{
			a: App
			a.settings = settings_default()
			d1 := bf_add(&a, "TORN OFF ROOT\n")
			d2 := bf_add(&a, "TORN OFF WINDOW\n")
			d3 := bf_add(&a, "IN FLIGHT\n")
			app_open_path(&a, clean)
			dc: ^Document
			for d in a.docs {if d != nil && d.path == clean {dc = d}}
			w1 = handover_write(d1, hroot)
			w2 = handover_write(d2, hwin)
			w3 = handover_write(dc, hclean)
			w4 = handover_write(d3, hmine)
			app_destroy(&a)
		}
		// Young files are left for the window that is starting.
		young_moved, young_kept := handover_rescue(store, 10)
		g_handover_rescue_age_s = 0
		defer g_handover_rescue_age_s = 10
		b: App
		b.settings = settings_default()
		r := session_start_restore(&b, true)
		root_t, root_r := rv_count(&b, store, "TORN OFF ROOT\n")
		win_t, win_r := rv_count(&b, store, "TORN OFF WINDOW\n")
		gone_root, _ := plat.path_exists(hroot)
		gone_clean, _ := plat.path_exists(hclean)
		gone_win, _ := plat.path_exists(wdir)
		mine, _ := plat.path_exists(hmine)
		// The text, not the header: the tab holds exactly what the writer had.
		exact := false
		for d in b.docs {
			if d != nil && d.recovered_file != "" {
				got := base.pt_collect(&d.pt, context.temp_allocator)
				if string(got) == "TORN OFF ROOT\n" {exact = true}
			}
		}
		app_destroy(&b)
		bf_chk(&bad, w1 && w2 && w3 && w4 && young_moved == 0 && young_kept == 3, fmt.tprintf("A6 written %v %v %v %v; a rescue at once moved %d, kept %d", w1, w2, w3, w4, young_moved, young_kept))
		bf_chk(&bad, root_t + root_r >= 1 && win_t + win_r >= 1 && exact && r.opened >= 2 && !gone_root && !gone_clean && !gone_win && mine, fmt.tprintf("A6 the start: root text in tabs %d / folder %d, window text %d / %d, exact %v, opened %d; left: root file %v, clean file %v, window store %v, ours in flight %v", root_t, root_r, win_t, win_r, exact, r.opened, gone_root, gone_clean, gone_win, mine))
		plat.file_delete(hmine)
		return
	}
}
