#+build-project-name !product
// Layer: program -- `orphanbackuptest`: an
// unsaved text whose backup cannot be restored at a start is never deleted. It
// is moved to the Recovered folder and comes back as a "Recovered - <name>" tab.
//
// Stores are written by the real session_save: NEWTPAD_SESSION_DIR points at
// <root>\windows\<n> for a torn-off window's store and back at <root> after.
// Locks are real handles held by this test, the way a scanner or an indexer
// holds a file: with no sharing, or with share-delete only. Every case has its
// own root under the mode's scratch NEWTPAD_SESSION_DIR (asserted not under
// %APPDATA%), and every case checks bytes on disk. The main-store cases run the
// start through session_start_restore, the procedure main.odin calls. The
// dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ob_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ob_scratch: string

	@(private = "file")
	ob_seq: int

	// A fresh root for one case, made the session root. Refused (a FAIL) under
	// %APPDATA%: this mode moves and deletes files in the store it is given.
	@(private = "file")
	ob_root :: proc(bad: ^int, name: string) -> (string, bool) {
		ob_seq += 1
		dir := fmt.aprintf("%s\\orphan-%d-%d-%s", ob_scratch, plat.process_id(), ob_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			ob_chk(bad, false, fmt.tprintf("root %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		if r, _ := session_root(); r != dir {
			ob_chk(bad, false, fmt.tprintf("session_root %q is not the case's root %q", r, dir))
			return "", false
		}
		return dir, true
	}

	@(private = "file")
	ob_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	ob_exists :: proc(p: string) -> bool {
		ex, _ := plat.path_exists(p)
		return ex
	}

	// A modified tab holding `body` (untitled when `path` is "").
	@(private = "file")
	ob_add :: proc(a: ^App, body: string, path := "") -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(body), path, .UTF8)
		app_add(a, d)
		return d
	}

	@(private = "file")
	ob_bytes :: proc(d: ^Document) -> string {
		return string(base.pt_collect(&d.pt, context.temp_allocator))
	}

	@(private = "file")
	ob_tabs :: proc(a: ^App) -> int {
		n := 0
		for d in a.docs {if d != nil {n += 1}}
		return n
	}

	// The files in <root>\recovered (names), or none.
	@(private = "file")
	ob_recovered :: proc(root: string) -> []string {
		names, _ := plat.dir_entries(fmt.tprintf("%s\\recovered", root), context.temp_allocator)
		return names
	}

	// THE ACCOUNTING: every unsaved text that existed before is held by exactly
	// one of {an open tab, a file in the Recovered folder}, byte for byte.
	@(private = "file")
	// The review's invariant, per text: held by an open tab, by a backup the
	// store's CURRENT session.txt names, or by a file in the Recovered folder --
	// at least once -- and never by two tabs (a duplicate restore) or two
	// Recovered files.
	ob_accounted :: proc(a: ^App, root: string, texts: []string) -> (ok: bool, why: string) {
		ok = true
		sb := strings.builder_make(context.temp_allocator)
		named := make([dynamic]string, 0, 4, context.temp_allocator)
		for k := 0;; k += 1 {
			bidx := ob_line_bidx(root, k)
			if bidx == -99 {break}
			if bidx >= 0 {append(&named, ob_disk(fmt.tprintf("%s\\backups\\backup-%d", root, bidx)))}
		}
		for t in texts {
			tabs, rec, nb := 0, 0, 0
			if a != nil {for d in a.docs {if d != nil && ob_bytes(d) == t {tabs += 1}}}
			for f in ob_recovered(root) {if ob_disk(fmt.tprintf("%s\\recovered\\%s", root, f)) == t {rec += 1}}
			for b in named {if b == t {nb += 1}}
			fmt.sbprintf(&sb, "%q tabs %d named %d recovered %d; ", t, tabs, nb, rec)
			if tabs + nb + rec < 1 || tabs > 1 || rec > 1 {ok = false}
		}
		return ok, strings.to_string(sb)
	}

	// Write a torn-off window's store under <root>\windows\<n> with the real
	// session_save, holding these untitled tabs.
	@(private = "file")
	ob_write_orphan :: proc(root: string, n: int, texts: []string) -> string {
		plat.dir_create(fmt.tprintf("%s\\windows", root))
		store := fmt.aprintf("%s\\windows\\%d", root, n)
		os.set_env("NEWTPAD_SESSION_DIR", store)
		{
			a: App
			a.settings = settings_default()
			for t in texts {ob_add(&a, t)}
			session_save(&a)
			app_destroy(&a)
		}
		os.set_env("NEWTPAD_SESSION_DIR", root)
		return store
	}

	// The backup index field of session line `k`, or -99.
	@(private = "file")
	ob_line_bidx :: proc(store: string, k: int) -> int {
		lines := strings.split_lines(ob_disk(fmt.tprintf("%s\\session.txt", store)), context.temp_allocator)
		at := 3 + k if len(lines) > 2 && lines[2] == SESSION_CHECKED else 2 + k
		if at >= len(lines) {return -99}
		f := strings.split_n(lines[at], " ", 7, context.temp_allocator)
		if len(f) < 6 {return -99}
		v, vok := strconv.parse_int(f[5])
		return v if vok else -99
	}

	@(private = "file")
	ob_cards :: proc(a: ^App, id: Notice_Id) -> int {
		n := 0
		if a.notice != "" && a.notice_id == id {n += 1}
		for w in a.notice_wait {if w.id == id {n += 1}}
		return n
	}

	orphan_backup_test :: proc() -> int {
		bad := 0
		fmt.println("orphanbackuptest:")
		ob_scratch = strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer os.set_env("NEWTPAD_SESSION_DIR", ob_scratch)
		defer session_store_reset("")
		bad += ob_held_part()
		bad += ob_share_delete_part()
		bad += ob_no_session_part()
		bad += ob_empty_part()
		bad += ob_main_path_part()
		bad += ob_main_pinned_part()
		bad += ob_recovered_part()
		bad += ob_stuck_part()
		bad += ob_restore_off_part()
		bad += ob_close_part()
		return bad
	}

	// --- cases 1-2: an orphan's backup held with no sharing, across two starts -
	@(private = "file")
	ob_held_part :: proc() -> (bad: int) {
		fmt.println("-- 1-2: orphan backup held with no sharing, then released --")
		root, ok := ob_root(&bad, "held")
		if !ok {return}
		texts := []string{"orphan note one\r\nsecond line\n"}
		store := ob_write_orphan(root, 1, texts)
		b0 := fmt.tprintf("%s\\backups\\backup-0", store)
		h, hok := plat.file_hold_for_test(b0, false)
		{
			a: App
			a.settings = settings_default()
			n := session_adopt_orphans(&a)
			tabs := ob_tabs(&a)
			s_ex, t_ex, b_ex := ob_exists(store), ob_exists(fmt.tprintf("%s\\session.txt", store)), ob_exists(b0)
			ob_chk(&bad, hok && n == 0 && tabs == 0 && s_ex && t_ex && b_ex, fmt.tprintf("1  held (%v): adopted %d, tabs %d; store %v, session.txt %v, backup-0 %v", hok, n, tabs, s_ex, t_ex, b_ex))
			app_destroy(&a)
		}
		plat.file_release_for_test(h)
		{
			a: App
			a.settings = settings_default()
			n := session_adopt_orphans(&a)
			body := ""
			for d in a.docs {if d != nil {body = ob_bytes(d)}}
			before := ob_exists(store) // until the session with the text is saved
			session_save(&a)
			s_ex := ob_exists(store)
			acc, why := ob_accounted(&a, root, texts)
			ob_chk(&bad, n == 1 && ob_tabs(&a) == 1 && body == texts[0] && before && !s_ex && acc, fmt.tprintf("2  the next start: adopted %d, bytes %q; the store stays (%v) until the save (left: %v); %s", n, body, before, s_ex, why))
			app_destroy(&a)
		}
		return
	}

	// --- case 3: held with share-delete only -----------------------------------
	@(private = "file")
	ob_share_delete_part :: proc() -> (bad: int) {
		fmt.println("-- 3: orphan backup held with share-delete only --")
		root, ok := ob_root(&bad, "sharedel")
		if !ok {return}
		texts := []string{"held by a scanner\n"}
		store := ob_write_orphan(root, 2, texts)
		h, hok := plat.file_hold_for_test(fmt.tprintf("%s\\backups\\backup-0", store), true)
		{
			a: App
			a.settings = settings_default()
			n := session_adopt_orphans(&a)
			plat.file_release_for_test(h)
			rec := ob_recovered(root)
			name := rec[0] if len(rec) == 1 else ""
			s_ex := ob_exists(store)
			acc, why := ob_accounted(&a, root, texts)
			ob_chk(&bad, hok && n == 0 && len(rec) == 1 && strings.has_suffix(name, " 0 Untitled.txt") && !s_ex && acc, fmt.tprintf("3  held share-delete (%v): adopted %d, recovered %v, store left %v; %s", hok, n, rec, s_ex, why))
			app_destroy(&a)
		}
		return
	}

	// --- case 4: backups and no session.txt ------------------------------------
	@(private = "file")
	ob_no_session_part :: proc() -> (bad: int) {
		fmt.println("-- 4: an orphan store with backups and no session.txt --")
		root, ok := ob_root(&bad, "nosession")
		if !ok {return}
		texts := []string{"before the first commit\n"}
		store := fmt.tprintf("%s\\windows\\3", root)
		plat.dir_create(fmt.tprintf("%s\\windows", root))
		plat.dir_create(store)
		plat.dir_create(fmt.tprintf("%s\\backups", store))
		plat.file_write_atomic(fmt.tprintf("%s\\backups\\backup-0", store), transmute([]u8)texts[0])
		{
			a: App
			a.settings = settings_default()
			session_adopt_orphans(&a)
			s_ex := ob_exists(store)
			acc, why := ob_accounted(nil, root, texts)
			ob_chk(&bad, !s_ex && acc, fmt.tprintf("4  no session.txt: store left %v; %s", s_ex, why))
			app_destroy(&a)
		}
		return
	}

	// --- case 5: the immortal store stays fixed --------------------------------
	@(private = "file")
	ob_empty_part :: proc() -> (bad: int) {
		fmt.println("-- 5: a store with an empty session and no backups --")
		root, ok := ob_root(&bad, "empty")
		if !ok {return}
		store := fmt.tprintf("%s\\windows\\4", root)
		plat.dir_create(fmt.tprintf("%s\\windows", root))
		plat.dir_create(store)
		plat.file_write_atomic(fmt.tprintf("%s\\session.txt", store), transmute([]u8)string("newtpad-session 6\nactive 0\n"))
		{
			a: App
			a.settings = settings_default()
			session_adopt_orphans(&a)
			s_ex := ob_exists(store)
			ob_chk(&bad, !s_ex && len(ob_recovered(root)) == 0, fmt.tprintf("5  empty session: store left %v, recovered %v", s_ex, ob_recovered(root)))
			app_destroy(&a)
		}
		return
	}

	// --- case 6: the main store, a dirty tab with a path -----------------------
	@(private = "file")
	ob_main_path_part :: proc() -> (bad: int) {
		fmt.println("-- 6: main store, a dirty tab with a path, backup held share-delete --")
		root, ok := ob_root(&bad, "mainpath")
		if !ok {return}
		p := fmt.tprintf("%s\\c6.txt", root)
		plat.file_write_atomic(p, transmute([]u8)string("on disk\n"))
		texts := []string{"on disk\nMY EDIT\n"}
		{
			a: App
			a.settings = settings_default()
			ob_add(&a, texts[0], p)
			session_save(&a)
			app_destroy(&a)
		}
		b0 := fmt.tprintf("%s\\backups\\backup-0", root)
		h, hok := plat.file_hold_for_test(b0, true)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			can_sweep := !st.had_session || st.restored
			disk_tab := false
			for d in a.docs {if d != nil && d.path == p && ob_bytes(d) == "on disk\n" && !d.modified {disk_tab = true}}
			rec1 := ob_recovered(root)
			session_save(&a, can_sweep)
			rec2 := ob_recovered(root)
			plat.file_release_for_test(h)
			acc, why := ob_accounted(&a, root, texts)
			ob_chk(&bad, hok && disk_tab && len(rec1) == 1 && len(rec2) == 1 && strings.has_suffix(rec2[0], " 0 c6.txt.txt") && acc && st.stuck == 1, fmt.tprintf("6  held (%v): tab open from disk %v; recovered after restore %v, after the save %v; stuck %d; %s", hok, disk_tab, rec1, rec2, st.stuck, why))
			app_destroy(&a)
		}
		return
	}

	// --- cases 7-8: two dirty tabs, backup-0 held with no sharing ---------------
	@(private = "file")
	ob_main_pinned_part :: proc() -> (bad: int) {
		fmt.println("-- 7-8: main store, backup-0 held with no sharing (pinned), then the next start --")
		root, ok := ob_root(&bad, "mainpinned")
		if !ok {return}
		texts := []string{"tab zero\n", "tab one\n"}
		{
			a: App
			a.settings = settings_default()
			for t in texts {ob_add(&a, t)}
			session_save(&a)
			app_destroy(&a)
		}
		b0 := fmt.tprintf("%s\\backups\\backup-0", root)
		h, hok := plat.file_hold_for_test(b0, false)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			can_sweep := !st.had_session || st.restored
			pinned0 := session_pinned(0)
			session_save(&a, can_sweep)
			bidx := ob_line_bidx(root, 0)
			named := ob_disk(fmt.tprintf("%s\\backups\\backup-%d", root, bidx)) if bidx >= 0 else "<none>"
			plat.file_release_for_test(h)
			kept := ob_disk(b0)
			// "tab zero" is held by the pinned file only, which no session names
			// and nothing deletes; the next start (case 8) moves it.
			acc, why := ob_accounted(&a, root, texts[1:])
			ob_chk(&bad, hok && pinned0 && ob_tabs(&a) == 1 && kept == "tab zero\n" && bidx > 0 && named == "tab one\n" && acc, fmt.tprintf("7  held (%v): pinned %v, tabs %d; backup-0 holds %q; the surviving line names backup %d = %q; %s", hok, pinned0, ob_tabs(&a), kept, bidx, named, why))
			app_destroy(&a)
		}
		{
			// 8. Released; the next start moves the pinned file and reopens it.
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			rtab: ^Document
			for d in a.docs {if d != nil && d.recovered_file != "" {rtab = d}}
			title := doc_display_name(rtab) if rtab != nil else ""
			body := ob_bytes(rtab) if rtab != nil else ""
			can_sweep := !st.had_session || st.restored
			// An edit (the revision moves, the text does not): an unedited Recovered
			// tab writes no backup and keeps its file.
			if rtab != nil {rtab.revision += 1}
			session_save(&a, can_sweep)
			acc, why := ob_accounted(&a, root, texts)
			ob_chk(&bad, st.opened == 1 && rtab != nil && rtab.modified && title == "Recovered - tab zero" && body == "tab zero\n" && ob_tabs(&a) == 2 && acc && len(ob_recovered(root)) == 0, fmt.tprintf("8  next start: opened %d, title %q, bytes %q, tabs %d, recovered left %v; %s", st.opened, title, body, ob_tabs(&a), ob_recovered(root), why))
			app_destroy(&a)
		}
		return
	}

	// --- case 9: a readable file in the Recovered folder ------------------------
	@(private = "file")
	ob_recovered_part :: proc() -> (bad: int) {
		fmt.println("-- 9: a readable file in the Recovered folder --")
		root, ok := ob_root(&bad, "recovered")
		if !ok {return}
		body := "kept\r\nwith a NUL \x00 and CRLF\r\n"
		dir := fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 3 notes.md.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)body)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			rtab: ^Document
			for d in a.docs {if d != nil && d.recovered_file != "" {rtab = d}}
			got := ob_bytes(rtab) if rtab != nil else ""
			title := doc_display_name(rtab) if rtab != nil else ""
			stays := ob_exists(f)
			info := ob_cards(&a, .Recovered_Opened)
			ob_chk(&bad, st.opened == 1 && rtab != nil && rtab.modified && rtab.path == "" && got == body && title == "Recovered - notes.md" && stays && info == 1, fmt.tprintf("9  at start: opened %d, title %q, exact bytes %v, file still there %v, notices %d (%q)", st.opened, title, got == body, stays, info, a.notice))
			// Unedited, the save leaves the file alone (O1)...
			session_save(&a, !st.had_session || st.restored)
			kept := ob_exists(f) && rtab.recovered_file != ""
			ob_chk(&bad, kept, fmt.tprintf("9  a save before any edit keeps the file %v", kept))
			// ...and after an edit its backup is written and the file goes.
			rtab.revision += 1
			session_save(&a, !st.had_session || st.restored)
			gone := !ob_exists(f)
			bidx := ob_line_bidx(root, 0)
			backup := ob_disk(fmt.tprintf("%s\\backups\\backup-%d", root, bidx))
			ob_chk(&bad, gone && backup == body && rtab.recovered_file == "", fmt.tprintf("9  after the save wrote its backup (%d, exact %v): the file is gone %v", bidx, backup == body, gone))
			app_destroy(&a)
		}
		return
	}

	// --- case 12: closing a Recovered tab: by the user, and at exit ------------
	@(private = "file")
	ob_close_part :: proc() -> (bad: int) {
		fmt.println("-- 12: a Recovered tab closed at exit, then by the user --")
		root, ok := ob_root(&bad, "close")
		if !ok {return}
		dir := fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 1 Untitled.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("close me\n"))
		{
			// The exit closes every tab with no save of its backup: the file stays.
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			app_destroy(&a)
			ob_chk(&bad, st.opened == 1 && ob_exists(f), fmt.tprintf("12 opened %d; after an exit with no backup written the file is still there %v", st.opened, ob_exists(f)))
		}
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			slot := -1
			for d, i in a.docs {if d != nil && d.recovered_file != "" && save_same_path(d.recovered_file, f) {slot = i}}
			close_now(&a, slot)
			ob_chk(&bad, st.opened == 1 && slot >= 0 && !ob_exists(f), fmt.tprintf("12 reopened %d (slot %d); the user closed it: the file is gone %v", st.opened, slot, !ob_exists(f)))
			app_destroy(&a)
		}
		return
	}

	// --- case 10: an unreadable file in the Recovered folder --------------------
	@(private = "file")
	ob_stuck_part :: proc() -> (bad: int) {
		fmt.println("-- 10: an unreadable file in the Recovered folder --")
		root, ok := ob_root(&bad, "stuck")
		if !ok {return}
		dir := fmt.tprintf("%s\\recovered", root)
		plat.dir_create(dir)
		f := fmt.tprintf("%s\\2026-01-02 030405 0 Untitled.txt", dir)
		plat.file_write_atomic(f, transmute([]u8)string("cannot read me now\n"))
		h, hok := plat.file_hold_for_test(f, false)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			session_save(&a, !st.had_session || st.restored)
			cards := ob_cards(&a, .Recovered_Stuck)
			act := a.notice_n_acts == 1 && a.notice_acts[0].cmd == .Open_Recovered_Folder
			plat.file_release_for_test(h)
			kept := ob_disk(f)
			ob_chk(&bad, hok && st.stuck == 1 && st.opened == 0 && cards == 1 && act && a.notice_kind == .Error && kept == "cannot read me now\n", fmt.tprintf("10 held (%v): stuck %d, opened %d, Error cards %d (%q), folder action %v, file still holds %q", hok, st.stuck, st.opened, cards, a.notice, act, kept))
			app_destroy(&a)
		}
		return
	}

	// --- case 11: restore off --------------------------------------------------
	@(private = "file")
	ob_restore_off_part :: proc() -> (bad: int) {
		fmt.println("-- 11: Restore session off --")
		root, ok := ob_root(&bad, "restoreoff")
		if !ok {return}
		{
			a: App
			a.settings = settings_default()
			ob_add(&a, "not adopted\n")
			session_save(&a)
			app_destroy(&a)
		}
		b0 := fmt.tprintf("%s\\backups\\backup-0", root)
		{
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, false)
			// Looked at before the save too: a save would write a reopened tab's
			// backup back into backup-0 and hide that it was ever moved.
			at_start := ob_disk(b0)
			rec0 := ob_recovered(root)
			session_save(&a, !st.had_session || st.restored)
			rec := ob_recovered(root)
			ob_chk(&bad, ob_tabs(&a) == 1 && at_start == "<missing>" && len(rec0) == 1 && len(rec) == 1, fmt.tprintf("11 restore off: the unsaved text opens as a Recovered tab (tabs %d; at start backup-0 %q, recovered %v; after a save recovered %v)", ob_tabs(&a), at_start, rec0, rec))
			app_destroy(&a)
		}
		{
			// The next start with restore on: the same tab, once.
			a: App
			a.settings = settings_default()
			st := session_start_restore(&a, true)
			acc, why := ob_accounted(&a, root, {"not adopted\n"})
			ob_chk(&bad, st.opened == 1 && acc, fmt.tprintf("11 the next start, restore on: opened %d; %s", st.opened, why))
			app_destroy(&a)
		}
		return
	}
}
