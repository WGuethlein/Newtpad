#+build-project-name !product
// Layer: program -- `journalmatrixtest`: the crash journal restores what session_save would have.
//
// THE RULE UNDER TEST. The journal's records are meant to be exactly what
// session_save writes at that moment. For each tab state below, the same
// scenario is built twice, in two scratch stores: once ending in session_save
// (the old crash save, and every autosave), once ending in the journal and its
// adoption. Both stores are then restored by session_start_restore, and the
// tabs must match: the same tabs, in order, with the same text and the same
// modified flag. The one allowed difference is a tab the journal marks
// unavailable (its text is not in memory: a file-source tab): it must come back
// as its LAST AUTOSAVE, never as anything older or half-made.
//
// Then the review's probes (P1-P4, P6), each a case that failed on the head
// the review read, as a regression test.
package main

import "core:fmt"
import "base:intrinsics"
import "core:hash"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	jm_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	jm_scratch: string
	@(private = "file")
	jm_seq: int

	@(private = "file")
	jm_store :: proc(bad: ^int, name: string) -> (string, bool) {
		jm_seq += 1
		dir := fmt.aprintf("%s\\jm-%d-%s", jm_scratch, jm_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			jm_chk(bad, false, fmt.tprintf("store %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir, true
	}

	@(private = "file")
	jm_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	jm_text :: proc(d: ^Document) -> string {
		return string(base.pt_collect(&d.pt, context.temp_allocator))
	}

	// Every place `text` is held after a start: tabs of b, backups, Recovered.
	@(private = "file")
	jm_where :: proc(b: ^App, store, text: string) -> (tabs, files: int, list: string) {
		sb := strings.builder_make(context.temp_allocator)
		if b != nil {for d, i in b.docs {if d != nil && jm_text(d) == text {tabs += 1;fmt.sbprintf(&sb, "tab%d ", i)}}}
		bn, _ := plat.dir_entries(fmt.tprintf("%s\\backups", store), context.temp_allocator)
		for n in bn {if jm_disk(fmt.tprintf("%s\\backups\\%s", store, n)) == text {fmt.sbprintf(&sb, "%s ", n)}}
		rd, _ := recovered_dir(false)
		rn, _ := plat.dir_entries(rd, context.temp_allocator)
		for n in rn {if jm_disk(fmt.tprintf("%s\\%s", rd, n)) == text {files += 1;fmt.sbprintf(&sb, "Recovered/%s ", n)}}
		return tabs, files, strings.to_string(sb)
	}

	@(private = "file")
	jm_notice :: proc(b: ^App, id: Notice_Id) -> string {
		if b.notice_id == id {return b.notice}
		for w in b.notice_wait {if w.id == id {return w.text}}
		return ""
	}

	// The crash, as the filter does it: the journal of `a`, in the store it uses.
	@(private = "file")
	jm_crash :: proc(a: ^App) -> bool {
		emergency_prepare(a)
		ok := emergency_write(a)
		emergency_close()
		return ok
	}

	// --- the matrix ---------------------------------------------------------------

	Jm_State :: enum {
		Untitled_Dirty,
		File_Dirty_Backup_Good, // edited, autosaved, unchanged since
		File_Saved_After_Autosave, // edited, autosaved, edited, saved to its file
		File_Clean,
		Recovered_Unedited_File_Present,
		Recovered_Unedited_File_Deleted,
		Recovered_Edited,
		Over_Limit, // a dirty file tab larger than BACKUP_MAX
		File_Source, // a dirty file-source tab: text not in memory
	}

	// One tab as a start brings it back.
	Jm_Tab :: struct {
		path:      string,
		recovered: bool,
		modified:  bool,
		size:      int,
		hash:      u64,
	}

	@(private = "file")
	jm_tabs :: proc(b: ^App) -> [dynamic]Jm_Tab {
		out := make([dynamic]Jm_Tab, 0, 4, context.temp_allocator)
		for d in b.docs {
			if d == nil {continue}
			if d.path == "" && !d.modified && d.pt.length == 0 {continue} // the empty scratch tab
			t := base.pt_collect(&d.pt, context.temp_allocator)
			append(&out, Jm_Tab{strings.clone(filepath_base_jm(d.path), context.temp_allocator), d.recovered_file != "", d.modified, len(t), hash.fnv64a(t)})
		}
		return out
	}

	@(private = "file")
	filepath_base_jm :: proc(p: string) -> string {
		i := strings.last_index_byte(p, '\\')
		return p[i + 1:] if i >= 0 else p
	}

	// Build the state in the current store. Returns the text the tab held at its
	// last autosave ("" when there was none), for the unavailable rule.
	@(private = "file")
	jm_build :: proc(a: ^App, store: string, s: Jm_State) -> (autosaved: string) {
		app_new_scratch(a)
		fp := fmt.tprintf("%s\\file.txt", store)
		switch s {
		case .Untitled_Dirty:
			doc_insert_text(a.docs[0], transmute([]u8)string("untitled text\n"))
			session_save(a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("more\n"))
		case .File_Dirty_Backup_Good:
			plat.file_write_atomic(fp, transmute([]u8)string("on disk\n"))
			app_open_path(a, fp)
			d := a.docs[len(a.docs) - 1]
			doc_insert_text(d, transmute([]u8)string("EDIT "))
			session_save(a, false)
		case .File_Saved_After_Autosave:
			plat.file_write_atomic(fp, transmute([]u8)string("v1\n"))
			app_open_path(a, fp)
			d := a.docs[len(a.docs) - 1]
			doc_insert_text(d, transmute([]u8)string("STALE "))
			session_save(a, false)
			doc_insert_text(d, transmute([]u8)string("X"))
			doc_save(d, d.path)
		case .File_Clean:
			plat.file_write_atomic(fp, transmute([]u8)string("clean\n"))
			app_open_path(a, fp)
			session_save(a, false)
		case .Recovered_Unedited_File_Present, .Recovered_Unedited_File_Deleted, .Recovered_Edited:
			rd, _ := recovered_dir(true)
			rp := fmt.tprintf("%s\\2026-12-20 101010 0 note.txt", rd)
			plat.file_write_atomic(rp, transmute([]u8)string("recovered text\n"))
			session_start_restore(a, true)
			session_save(a, false)
			if s == .Recovered_Unedited_File_Deleted {plat.file_delete(rp)}
			if s == .Recovered_Edited {
				for d in a.docs {if d != nil && d.recovered_file != "" {doc_insert_text(d, transmute([]u8)string("EDITED "))}}
			}
		case .Over_Limit:
			plat.file_write_atomic(fp, transmute([]u8)string("small\n"))
			app_open_path(a, fp)
			d := a.docs[len(a.docs) - 1]
			big := make([]u8, BACKUP_MAX + 16, context.allocator)
			defer delete(big)
			for i in 0 ..< len(big) {big[i] = 'a' + u8(i % 26)}
			doc_insert_text(d, big)
		case .File_Source:
			body := make([dynamic]u8, 0, plat.FILE_SOURCE_THRESHOLD + 4096, context.allocator)
			defer delete(body)
			line := "0123456789 a large file line, for the file source path of the buffer\n"
			for len(body) < plat.FILE_SOURCE_THRESHOLD + 1024 {append(&body, ..transmute([]u8)line)}
			plat.file_write_atomic(fp, body[:])
			if !app_open_path(a, fp) {return}
			d := a.docs[len(a.docs) - 1]
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("FIRST "))
			session_save(a, false)
			autosaved = strings.clone(jm_text(d), context.temp_allocator)
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("SECOND "))
		}
		return
	}

	@(private = "file")
	jm_case :: proc(bad: ^int, s: Jm_State) {
		name := fmt.tprintf("%v", s)
		// The control: session_save, then a start.
		want: [dynamic]Jm_Tab
		{
			store, ok := jm_store(bad, fmt.tprintf("save-%v", s))
			if !ok {return}
			a: App
			jm_build(&a, store, s)
			session_save(&a, true) // as the exit save does: it sweeps
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			want = jm_tabs(&b)
			app_destroy(&b)
		}
		// The crash: the journal, then a start (which adopts it).
		got: [dynamic]Jm_Tab
		autosaved: string
		{
			store, ok := jm_store(bad, fmt.tprintf("journal-%v", s))
			if !ok {return}
			a: App
			autosaved = jm_build(&a, store, s)
			jok := jm_crash(&a)
			app_destroy(&a)
			jm_chk(bad, jok, fmt.tprintf("%s: the journal was written to the end", name))
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			got = jm_tabs(&b)
			app_destroy(&b)
		}
		if s == .File_Source {
			// Unavailable: the restored tab is its last autosave, dirty.
			au := transmute([]u8)autosaved
			ok := len(got) == 1 && got[0].modified && got[0].size == len(au) && got[0].hash == hash.fnv64a(au)
			jm_chk(bad, ok, fmt.tprintf("%s: the journal could not carry the text; the tab is its last autosave (%v)", name, got[:]))
			return
		}
		same := len(want) == len(got)
		for i in 0 ..< min(len(want), len(got)) {if want[i] != got[i] {same = false}}
		jm_chk(bad, same, same ? fmt.tprintf("%s: the same tabs as session_save's (%d)", name, len(got)) : fmt.tprintf("%s: the same tabs as session_save's\n         session_save %v\n         journal      %v", name, want[:], got[:]))
	}

	journal_matrix_test :: proc() -> int {
		bad := 0
		tmp := os.get_env("TEMP", context.temp_allocator)
		jm_scratch = fmt.aprintf("%s\\newtpad-jmatrix-%d", tmp, plat.process_id())
		plat.dir_create(jm_scratch)
		defer os.remove_all(jm_scratch)
		saved_env := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", saved_env)

		fmt.println("-- the matrix: the journal restores what session_save would --")
		for s in Jm_State {jm_case(&bad, s)}

		fmt.println("-- P1: a crash, then a start with Restore session off --")
		if store, ok := jm_store(&bad, "p1"); ok {
			a: App
			app_new_scratch(&a)
			doc_insert_text(a.docs[0], transmute([]u8)string("autosaved "))
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("P1-AFTER-AUTOSAVE "))
			want := strings.clone(jm_text(a.docs[0]), context.temp_allocator)
			jm_crash(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, false)
			tabs, _, held := jm_where(&b, store, want)
			note := jm_notice(&b, .Crash_Recovered)
			jm_chk(&bad, tabs == 1, fmt.tprintf("P1 the text is shown in a tab (held by: %s)", held))
			jm_chk(&bad, strings.contains(note, "reopened from the Recovered folder"), fmt.tprintf("P1 the note says where it is: %q", note))
			app_destroy(&b)
		}

		fmt.println("-- P2: an unedited Recovered tab whose file another program deleted, then a crash --")
		if store, ok := jm_store(&bad, "p2"); ok {
			rd, _ := recovered_dir(true)
			rp := fmt.tprintf("%s\\2026-12-20 101010 0 note.txt", rd)
			plat.file_write_atomic(rp, transmute([]u8)string("P2-ONLY-COPY\n"))
			a: App
			app_new_scratch(&a)
			session_start_restore(&a, true)
			session_save(&a, false)
			plat.file_delete(rp)
			jm_crash(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			tabs, _, held := jm_where(&b, store, "P2-ONLY-COPY\n")
			jm_chk(&bad, tabs == 1, fmt.tprintf("P2 the only copy comes back in a tab (held by: %s)", held))
			app_destroy(&b)
		}

		fmt.println("-- S1: an unedited Recovered tab whose file changed to other bytes of the same size --")
		if store, ok := jm_store(&bad, "s1"); ok {
			rd, _ := recovered_dir(true)
			rp := fmt.tprintf("%s\\2026-12-20 101011 0 note.txt", rd)
			plat.file_write_atomic(rp, transmute([]u8)string("S1-ORIGINAL\n"))
			a: App
			app_new_scratch(&a)
			session_start_restore(&a, true)
			session_save(&a, false)
			plat.file_write_atomic(rp, transmute([]u8)string("S1-CHANGED!\n")) // same size
			jm_crash(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			tabs, _, held := jm_where(&b, store, "S1-ORIGINAL\n")
			jm_chk(&bad, tabs == 1, fmt.tprintf("S1 the tab's own text comes back, not dropped for the same size (held by: %s)", held))
			app_destroy(&b)
		}

		fmt.println("-- S5: a dropped Recovered record before the active tab --")
		if _, ok := jm_store(&bad, "s5"); ok {
			rd, _ := recovered_dir(true)
			plat.file_write_atomic(fmt.tprintf("%s\\2026-12-20 101012 0 a.txt", rd), transmute([]u8)string("S5-RECOVERED-A\n"))
			plat.file_write_atomic(fmt.tprintf("%s\\2026-12-20 101013 0 b.txt", rd), transmute([]u8)string("S5-RECOVERED-B\n"))
			a: App
			app_new_scratch(&a)
			session_start_restore(&a, true)
			app_new_scratch(&a)
			doc_insert_text(a.docs[len(a.docs) - 1], transmute([]u8)string("S5-ACTIVE\n"))
			app_new_scratch(&a)
			doc_insert_text(a.docs[len(a.docs) - 1], transmute([]u8)string("S5-AFTER\n"))
			app_activate(&a, len(a.docs) - 2)
			names := make([dynamic]string, 0, 8, context.temp_allocator)
			for x in a.docs {append(&names, strings.clone(jm_text(x), context.temp_allocator))}
			jm_crash(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			act := app_active(&b)
			got := strings.clone(jm_text(act), context.temp_allocator) if act != nil else ""
			jm_chk(&bad, got == "S5-ACTIVE\n", fmt.tprintf("S5 the active tab is the one that was active (got %q; tabs before %q)", got, names[:]))
			app_destroy(&b)
		}

		fmt.println("-- S2: a journal written at an adopted one's path is not taken for it --")
		{
			second: []u8
			if store2, ok := jm_store(&bad, "s2b"); ok {
				x: App
				app_new_scratch(&x)
				doc_insert_text(x.docs[0], transmute([]u8)string("S2-SECOND\n"))
				for _ in 0 ..< 12 {session_save(&x, false)}
				jm_crash(&x)
				app_destroy(&x)
				second, _ = plat.file_read_all(fmt.tprintf("%s\\%s", store2, EMERG_FILE), context.temp_allocator)
			}
			if store, ok := jm_store(&bad, "s2"); ok && len(second) > 0 {
				a: App
				app_new_scratch(&a)
				doc_insert_text(a.docs[0], transmute([]u8)string("S2-FIRST\n"))
				session_save(&a, false)
				doc_insert_text(a.docs[0], transmute([]u8)string("more\n"))
				jm_crash(&a)
				app_destroy(&a)
				jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
				h := plat.file_hold_readable_for_test(jp)
				b: App
				app_new_scratch(&b)
				session_start_restore(&b, true) // adopts; the cut fails, the stamp is remembered
				plat.file_release_for_test(h)
				time.sleep(20 * time.Millisecond)
				plat.file_write_atomic(jp, second) // another journal at the same path
				emergency_prepare(&b)
				emergency_close()
				kept, _ := plat.path_exists(fmt.tprintf("%s\\emergency-kept-1.bin", store))
				jm_chk(&bad, kept, "S2 the other journal is kept aside for the next start, not cut as the adopted one")
				emergency_forget_adopted_for_test()
				app_destroy(&b)
			}
		}

		fmt.println("-- P3: a tab saved to its file after the last autosave, then a crash --")
		if store, ok := jm_store(&bad, "p3"); ok {
			fp := fmt.tprintf("%s\\real.txt", store)
			plat.file_write_atomic(fp, transmute([]u8)string("v1\n"))
			a: App
			app_new_scratch(&a)
			app_open_path(&a, fp)
			d := a.docs[len(a.docs) - 1]
			doc_insert_text(d, transmute([]u8)string("STALE-EDIT "))
			stale := strings.clone(jm_text(d), context.temp_allocator)
			session_save(&a, false)
			doc_insert_text(d, transmute([]u8)string("X"))
			doc_save(d, d.path)
			jm_crash(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			ok3 := false
			for x in b.docs {if x != nil && x.path != "" {ok3 = !x.modified && jm_text(x) == jm_disk(fp)}}
			tabs, _, held := jm_where(&b, store, stale)
			jm_chk(&bad, ok3 && tabs == 0, fmt.tprintf("P3 the tab comes back clean, as its file; the older autosave is in no tab (held by: %s)", held))
			app_destroy(&b)
		}

		fmt.println("-- P3b: saved after the last autosave, edited again, and that autosave fails --")
		if store, ok := jm_store(&bad, "p3b"); ok {
			fp := fmt.tprintf("%s\\real.txt", store)
			plat.file_write_atomic(fp, transmute([]u8)string("v1\n"))
			a: App
			app_new_scratch(&a)
			app_open_path(&a, fp)
			d := a.docs[len(a.docs) - 1]
			doc_insert_text(d, transmute([]u8)string("OLD "))
			stale := strings.clone(jm_text(d), context.temp_allocator)
			session_save(&a, false)
			doc_insert_text(d, transmute([]u8)string("X"))
			doc_save(d, d.path)
			doc_insert_text(d, transmute([]u8)string("Y"))
			// The backup cannot be replaced (a scanner holds it without share-delete).
			bp := fmt.tprintf("%s\\backups\\backup-%d", store, d.backup_slot - 1)
			// The save deletes that backup (backup_drop); here it could not.
			plat.file_write_atomic(bp, transmute([]u8)stale)
			h, hok := plat.file_hold_for_test(bp, false)
			session_save(&a, false)
			if hok {plat.file_release_for_test(h)}
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			// The file's tab must not come back as the text from before the save
			// (dirty, under the file's stamp). A Recovered copy of that older
			// backup, unnamed and rescued, is allowed: it is a copy, not the tab.
			wrong := false
			for x in b.docs {if x != nil && x.path != "" && jm_text(x) == stale {wrong = true}}
			_, _, held := jm_where(&b, store, stale)
			jm_chk(&bad, hok && !wrong, fmt.tprintf("P3b the file's tab is not the text from before the save (held by: %s)", held))
			app_destroy(&b)
		}

		fmt.println("-- R1: a clean tab's record names no backup, whatever its flags say --")
		if store, ok := jm_store(&bad, "r1"); ok {
			fp := fmt.tprintf("%s\\real.txt", store)
			plat.file_write_atomic(fp, transmute([]u8)string("v1\n"))
			a: App
			app_new_scratch(&a)
			app_open_path(&a, fp)
			d := a.docs[len(a.docs) - 1]
			// A clean tab that still thinks its backup is good (any route to clean
			// that does not pass doc_save).
			d.backup_slot, d.backup_good = 5, true
			jm_crash(&a)
			app_destroy(&a)
			raw, _ := plat.file_read_all(fmt.tprintf("%s\\%s", store, EMERG_FILE), context.temp_allocator)
			j, jok := emergency_parse(raw)
			flags := j.records[0].rec.flags if jok && len(j.records) == 1 else 0xffff
			jm_chk(&bad, flags & EMERG_BACKUP_GOOD == 0 && flags & EMERG_CLEAN != 0, fmt.tprintf("R1 the record is clean and names no backup (flags %x)", flags))
		}

		fmt.println("-- P4: an adoption whose journal cut fails; the run autosaves; the next start --")
		if store, ok := jm_store(&bad, "p4"); ok {
			a: App
			app_new_scratch(&a)
			doc_insert_text(a.docs[0], transmute([]u8)string("P4-TEXT "))
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("more "))
			want := strings.clone(jm_text(a.docs[0]), context.temp_allocator)
			jm_crash(&a)
			app_destroy(&a)
			jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
			h := plat.file_hold_readable_for_test(jp) // a scanner: read, no share-write
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			plat.file_release_for_test(h)
			emergency_prepare(&b) // diag_bind_app
			session_save(&b, true)
			emergency_close()
			app_destroy(&b)
			c: App
			app_new_scratch(&c)
			session_start_restore(&c, true)
			tabs, files, held := jm_where(&c, store, want)
			note := jm_notice(&c, .Crash_Recovered)
			jm_chk(&bad, tabs == 1 && files == 0, fmt.tprintf("P4 the text is held once, by a tab (held by: %s)", held))
			jm_chk(&bad, note == "", fmt.tprintf("P4 no crash note after a normal exit: %q", note))
			app_destroy(&c)
		}

		P4_VARIANTS :: [3]string{"adopted, in the process that adopted it", "adopted, known only by session.txt's seq (a later process)", "stale (session.txt moved on), in the process that sent it to Recovered"}
		for variant, vi in P4_VARIANTS {
			by_seq, stale := vi == 1, vi == 2
			fmt.printfln("-- P4%c: the same, %s --", 'a' + vi, variant)
			store, ok := jm_store(&bad, "p4x")
			if !ok {continue}
			a: App
			app_new_scratch(&a)
			doc_insert_text(a.docs[0], transmute([]u8)string("P4X-TEXT "))
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("more "))
			want := strings.clone(jm_text(a.docs[0]), context.temp_allocator)
			jm_crash(&a)
			if stale {
				// Another writer replaced session.txt after the journal's base.
				time.sleep(20 * time.Millisecond)
				x: App
				app_new_scratch(&x)
				session_save(&x, false)
				app_destroy(&x)
			}
			app_destroy(&a)
			jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
			h := plat.file_hold_readable_for_test(jp)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			plat.file_release_for_test(h)
			if by_seq {emergency_forget_adopted_for_test()}
			b.settings.restore_session = true // the next save settles a Recovered tab's file
			emergency_prepare(&b)
			emergency_close()
			st := plat.file_stamp(jp)
			kept, _ := plat.path_exists(fmt.tprintf("%s\\emergency-kept-1.bin", store))
			jm_chk(&bad, st.ok && st.size == 0 && !kept, fmt.tprintf("P4 the adopted journal is cut, not kept aside (size %d, kept %v)", st.size, kept))
			session_save(&b, true)
			app_destroy(&b)
			c: App
			app_new_scratch(&c)
			session_start_restore(&c, true)
			tabs, files, held := jm_where(&c, store, want)
			// Stale: the text's own Recovered file holds it while its tab is unedited.
			jm_chk(&bad, tabs == 1 && files == (1 if stale else 0) && jm_notice(&c, .Crash_Recovered) == "", fmt.tprintf("P4 one tab, no crash note (held by: %s)", held))
			app_destroy(&c)
		}

		fmt.println("-- N6: a window that does not reopen the Recovered folder does not say it did --")
		{
			r := Emerg_Adopt{outcome = .Stale, texts = 1}
			n1, n2 := emergency_note(r), emergency_note(r, false)
			jm_chk(&bad, strings.contains(n1, "reopened from the Recovered folder"), fmt.tprintf("N6 the main start: %q", n1))
			jm_chk(&bad, !strings.contains(n2, "reopened") && strings.contains(n2, "Recovered folder"), fmt.tprintf("N6 a second session's window: %q", n2))
			src := #load("main.odin", string)
			jm_chk(&bad, strings.contains(src, "emergency_note(crash, false)"), "N6 main.odin's second-session note asks for that wording")
		}

		fmt.println("-- T7: session.txt's seq and the journal's id only grow, whatever the clock says --")
		if store, ok := jm_store(&bad, "seq"); ok {
			// A session.txt written by a clock far ahead (it was set back since).
			future := plat.file_time_now() + 10_000_000_000_000_000
			plat.file_write_atomic(fmt.tprintf("%s\\session.txt", store), transmute([]u8)fmt.tprintf("newtpad-session 6\nactive 0\nseq %d\n", future))
			session_store_reset(store)
			a: App
			app_new_scratch(&a)
			doc_insert_text(a.docs[0], transmute([]u8)string("seq\n"))
			session_save(&a, false)
			seq, _, _ := session_txt_base(store)
			jm_crash(&a)
			app_destroy(&a)
			raw, _ := plat.file_read_all(fmt.tprintf("%s\\%s", store, EMERG_FILE), context.temp_allocator)
			j, jok := emergency_parse(raw)
			jm_chk(&bad, seq > future, fmt.tprintf("T7 the next session.txt's seq is past the old one (%d > %d)", seq, future))
			jm_chk(&bad, jok && j.hdr.id > seq && j.hdr.base_seq == seq, fmt.tprintf("T7 the journal's id is past it, its base is it (%v, %d, %d)", jok, j.hdr.id, j.hdr.base_seq))
		}

		fmt.println("-- W: the crash walk refuses a tree that does not add up --")
		if store, ok := jm_store(&bad, "walk"); ok {
			for kind in ([]string{"cycle", "total"}) {
				a: App
				app_new_scratch(&a)
				doc_insert_text(a.docs[0], transmute([]u8)string("the other tab\n"))
				d := new(Document)
				doc_new_into(d)
				app_add(&a, d)
				for i in 0 ..< 40 {
					d.cursor, d.anchor = (i * 7) % (d.pt.length + 1), (i * 7) % (d.pt.length + 1)
					doc_insert_text(d, transmute([]u8)fmt.tprintf("piece %d ", i))
				}
				// Break the tree as a fault mid-edit could, and put it back after.
				leaf := d.pt.root
				for {
					if leaf.left != nil {leaf = leaf.left} else if leaf.right != nil {leaf = leaf.right} else {break}
				}
				old_len, old_piece := d.pt.length, leaf.piece.len
				if kind == "cycle" {
					// A cycle of bytes that count for nothing: only the visit
					// bound ends the walk.
					leaf.piece.len = 0
					leaf.right = leaf
				} else {
					d.pt.length += 5
				}
				Walk_Run :: struct {
					a:    ^App,
					ok:   bool,
					done: bool,
				}
				w := Walk_Run{a = &a}
				emergency_prepare(&a)
				t := thread.create_and_start_with_data(&w, proc(p: rawptr) {
					w := (^Walk_Run)(p)
					w.ok = emergency_write(w.a)
					intrinsics.atomic_store(&w.done, true)
				})
				t0 := time.tick_now()
				for !intrinsics.atomic_load(&w.done) && time.tick_since(t0) < 5 * time.Second {time.sleep(10 * time.Millisecond)}
				finished := intrinsics.atomic_load(&w.done)
				leaf.right = nil
				leaf.piece.len = old_piece
				d.pt.length = old_len
				thread.join(t)
				thread.destroy(t)
				emergency_close()
				app_destroy(&a)
				raw, _ := plat.file_read_all(fmt.tprintf("%s\\%s", store, EMERG_FILE), context.temp_allocator)
				j, jok := emergency_parse(raw)
				other, unavail := false, false
				if jok {
					for er in j.records {
						if string(er.text) == "the other tab\n" {other = true}
						if er.rec.flags & EMERG_UNAVAILABLE != 0 {unavail = true}
					}
				}
				jm_chk(&bad, finished && w.ok && jok && other && unavail, fmt.tprintf("W %s: the walk ends, the tab is unavailable, the journal is whole with the other tab (ended %v, written %v, whole %v, other %v, unavailable %v)", kind, finished, w.ok, jok, other, unavail))
			}
		}

		fmt.println("-- E8: a crash between the two halves of a replace --")
		if store, ok := jm_store(&bad, "midedit"); ok {
			a: App
			app_new_scratch(&a)
			d := a.docs[0]
			doc_insert_text(d, transmute([]u8)string("alpha BETA gamma\n"))
			session_save(&a, false)
			autosaved := strings.clone(jm_text(d), context.temp_allocator)
			emergency_prepare(&a)
			@(static) e8_app: ^App
			@(static) e8_ok: bool
			e8_app = &a
			g_edit_mid_hook = proc(doc: ^Document) {e8_ok = emergency_write(e8_app)}
			doc_replace_range(d, 6, 4, transmute([]u8)string("delta"))
			g_edit_mid_hook = nil
			emergency_close()
			after := strings.clone(jm_text(d), context.temp_allocator)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			got := "<none>"
			for x in b.docs {if x != nil && x.modified {got = jm_text(x)}}
			app_destroy(&b)
			jm_chk(&bad, e8_ok && after == "alpha delta gamma\n" && got == autosaved, fmt.tprintf("E8 the tab comes back as its last autosave, not half a replace (journal %v; got %q, autosave %q)", e8_ok, got, autosaved))
		}

		fmt.println("-- X10: one release of the main store per exit path --")
		{
			ex := #load("../platform/exit.odin", string)
			mn := #load("main.odin", string)
			jm_chk(&bad, !strings.contains(ex, "main_lock_release()"), "X10 exit_restart_fire does not release it a second time")
			jm_chk(&bad, strings.count(mn, "session_release_main_store()") == 1, "X10 main.odin releases it once, with the hot-exit save")
		}

		fmt.println("-- P6: another program holds the main store's lock file --")
		if store, ok := jm_store(&bad, "p6"); ok {
			lp := fmt.tprintf("%s\\lock", store)
			plat.file_write_atomic(lp, {})
			// For a moment (a scanner reads it and lets go). The child takes the
			// store as main.odin does.
			h := plat.file_hold_readable_for_test(lp)
			c := plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", "0"})
			time.sleep(250 * time.Millisecond)
			plat.file_release_for_test(h)
			v, _ := plat.process_wait_code_for_test(c, 20_000)
			jm_chk(&bad, v == SC_MAIN, fmt.tprintf("P6 a holder that lets go within the retry: the start takes the main store (verdict %d)", v))
			// For good, and not a Newtpad: a window store, and no D8 note.
			h2 := plat.file_hold_readable_for_test(lp)
			c2 := plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", "0"})
			v2, _ := plat.process_wait_code_for_test(c2, 20_000)
			plat.file_release_for_test(h2)
			jm_chk(&bad, v2 == SC_WINDOW, fmt.tprintf("P6 a holder that is not Newtpad: a window store, and no note about another Windows session (verdict %d)", v2))
		}

		fmt.println("-- C: who owns the main store, from its owner file (the lock held throughout) --")
		if store, ok := jm_store(&bad, "owner"); ok {
			lp, op := fmt.tprintf("%s\\lock", store), fmt.tprintf("%s\\%s", store, MAIN_LOCK_OWNER)
			plat.file_write_atomic(lp, {})
			h := plat.file_hold_readable_for_test(lp)
			me := plat.process_id()
			st, _ := plat.process_start_time(me)
			host := plat.computer_name()
			Owner_Case :: struct {
				label: string,
				body:  string,
				busy:  bool,
				other: bool, // the other-computer note
			}
			cases := []Owner_Case {
				{"C1 an owner on another computer: busy at once, the other-computer note", fmt.tprintf("%d %d NOT-%s\n", me, st, host), true, true},
				{"C2 a live pid with another start time (a reused pid): not busy", fmt.tprintf("%d %d %s\n", me, st + 1, host), false, false},
				{"C3 a live pid with its start time, this computer: busy, the session note", fmt.tprintf("%d %d %s\n", me, st, host), true, false},
				{"C4 the older two-field form, live: busy, the session note", fmt.tprintf("%d %d\n", me, st), true, false},
			}
			for c in cases {
				plat.file_write_atomic(op, transmute([]u8)c.body)
				session_other_computer = false
				t0 := time.tick_now()
				got, busy := session_claim_main_store()
				ms := time.duration_milliseconds(time.tick_since(t0))
				// Busy is decided on the first look: no retry wait.
				fast := !c.busy || ms < 250
				jm_chk(&bad, host != "" && !got && busy == c.busy && session_other_computer == c.other && fast, fmt.tprintf("%s (busy %v, other computer %v, %.0f ms)", c.label, busy, session_other_computer, ms))
			}
			session_other_computer = false
			plat.file_release_for_test(h)
			jm_chk(&bad, strings.contains(#load("main.odin", string), "OTHER_COMPUTER_NOTE if session_other_computer else OTHER_SESSION_NOTE"), "C main.odin picks the note by where the owner is")
		}
		fmt.println("-- Q: a window with no store asks before it closes --")
		if _, ok := jm_store(&bad, "nostore"); ok {
			for answer in ([]Question_Answer{.Other, .Cancel}) {
				a: App
				app_new_scratch(&a)
				app_new_scratch(&a)
				doc_insert_text(a.docs[1], transmute([]u8)string("typed in a window with no store\n"))
				w: plat.Window
				w.should_close = true // the X, Alt+F4
				asked := window_close_request(&a, &w, false, false) && question_active(&a) && !w.should_close // as main.odin does
				question_answer(&a, answer)
				question_pump(&a, &w)
				window_close_settle(&a, &w, false)
				if w.should_close {window_close_request(&a, &w, false, false)}
				left := 0
				for d in a.docs {if d != nil && d.modified {left += 1}}
				if answer == .Other {
					jm_chk(&bad, asked && w.should_close && left == 0, fmt.tprintf("Q1 Discard: asked, then the window closes (asked %v, closing %v, modified %d)", asked, w.should_close, left))
				} else {
					jm_chk(&bad, asked && !w.should_close && left == 1 && !a.closing && w.end_session_block, fmt.tprintf("Q2 Cancel: the window stays open with its text (closing %v, modified %d, logoff refused %v)", w.should_close, left, w.end_session_block))
				}
				app_destroy(&a)
			}
			b: App
			app_new_scratch(&b)
			w: plat.Window
			jm_chk(&bad, !window_close_request(&b, &w, false, false), "Q3 nothing modified: nothing asked, the window closes at once")
			app_destroy(&b)
			mn := #load("main.odin", string)
			jm_chk(&bad, strings.contains(mn, "if !window_close_request(&app, window, owns_store, session_can_sweep) {break}") && strings.contains(mn, "window_close_settle(&app, window, owns_store)") && !strings.contains(mn, "for !window.should_close"), "Q4 main.odin leaves the loop through the gate, and tells it whether there is a store")
			jm_chk(&bad, strings.contains(mn, "session_sweep_own_tmp(main_store)") && !strings.contains(mn, "\tsession_sweep_tmp()"), "Q5 main.odin sweeps temp files in its own store only")
		}
		fmt.println("-- Q7: a window with no store leaves the main store's temp files alone --")
		if store, ok := jm_store(&bad, "nostoresweep"); ok {
			tmp := fmt.tprintf("%s\\session.txt.newtpad~", store)
			plat.file_write_atomic(tmp, transmute([]u8)string("the owner's save in progress"))
			c := plat.process_start_for_test(plat.exe_path(), {"storeclaimchild", "window", "9"})
			v, _ := plat.process_wait_code_for_test(c, 20_000)
			still, _ := plat.path_exists(tmp)
			jm_chk(&bad, v == 39 && still, fmt.tprintf("Q7 the no-store child (verdict %d) did not delete the main store's temp file (still there %v)", v, still))
		}
		jm_mid_tests(&bad)
		return bad
	}
	// --- review round 2: a crash in the middle of a command -----------------------
	//
	// THE RULE: the journal's text for a tab is never worse than its named
	// autosave, and never nothing when a text exists. Mid-command (between the
	// halves of a replace, between the edits of a batch, inside an undo) the
	// journal writes the state BEFORE the command.

	@(private = "file")
	jm_mid_app: ^App
	@(private = "file")
	jm_mid_ok: bool
	@(private = "file")
	jm_mid_at, jm_mid_n: int

	// The crash filter, as the hooks call it: once, at the jm_mid_at-th call.
	@(private = "file")
	jm_mid_fire :: proc() {
		jm_mid_n += 1
		if jm_mid_n == jm_mid_at {jm_mid_ok = emergency_write(jm_mid_app)}
	}

	// The next start's tabs that hold unsaved text.
	@(private = "file")
	jm_dirty_texts :: proc() -> [dynamic]string {
		b: App
		app_new_scratch(&b)
		session_start_restore(&b, true)
		out := make([dynamic]string, 0, 2, context.temp_allocator)
		for x in b.docs {if x != nil && x.modified {append(&out, strings.clone(jm_text(x), context.temp_allocator))}}
		app_destroy(&b)
		return out
	}

	@(private = "file")
	jm_mid_tests :: proc(bad: ^int) {
		fmt.println("-- Z1: a crash in Replace All, just before the new text is there and just after --")
		for run in 0 ..< 4 {
			autosave, hit := run < 2, 1 + run % 2
			if _, ok := jm_store(bad, "replaceall"); ok {
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("cat1 cat2 cat3 cat4 cat5 cat6\n"))
				if autosave {session_save(&a, false)}
				doc_insert_text(d, transmute([]u8)string("tail"))
				before := strings.clone(jm_text(d), context.temp_allocator)
				emergency_prepare(&a)
				find_open(d, true, no_jump = true)
				for r in "cat" {find_input_rune(d, r)}
				find_wait(d)
				append(&d.find.replace, ..transmute([]u8)string("DOG"))
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, hit, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				n, _ := find_replace_all(d)
				g_batch_step_hook = nil
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				jm_chk(bad, jm_mid_ok && n == 6 && len(got) == 1 && got[0] == before, fmt.tprintf("Z1 (%s, %s): the tab comes back as it was before Replace All (%v, %d replaced; got %q, want %q)", "autosaved, then typed" if autosave else "never autosaved", "before" if hit == 1 else "after", jm_mid_ok, n, got[:], before))
			}
		}

		fmt.println("-- Z1b: a crash in the middle of a column delete (after 2 of 4 rows) --")
		if _, ok := jm_store(bad, "column"); ok {
			t: plat.Text
			if !plat.text_load_faces(&t) {
				jm_chk(bad, false, "Z1b no fonts: cannot lay out a column")
			} else {
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("abcdef\nabcdef\nabcdef\nabcdef\n"))
				session_save(&a, false)
				doc_insert_text(d, transmute([]u8)string("tail"))
				before := strings.clone(jm_text(d), context.temp_allocator)
				emergency_prepare(&a)
				ref := block_set_from_points(d, &t, 0, 1, 21, 3) // rows 0-3, cells [1, 3)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 2, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				cut := block_cut_delete(d, &t)
				g_batch_step_hook = nil
				after := strings.clone(jm_text(d), context.temp_allocator)
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				jm_chk(bad, ref == .None && cut && after == "adef\nadef\nadef\nadef\ntail" && jm_mid_ok && len(got) == 1 && got[0] == before, fmt.tprintf("Z1b the tab comes back as it was before the column delete (refusal %v, cut %v, after %q; got %q)", ref, cut, after, got[:]))
			}
		}

		fmt.println("-- Z1c: a crash in the second press of a column run (no undo snapshot of its own) --")
		for autosave in ([]bool{true, false}) {
			if _, ok := jm_store(bad, "columnrun"); ok {
				t: plat.Text
				if !plat.text_load_faces(&t) {
					jm_chk(bad, false, "Z1c no fonts: cannot lay out a column")
					continue
				}
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("abcdef\nabcdef\nabcdef\n"))
				saved := strings.clone(jm_text(d), context.temp_allocator)
				if autosave {session_save(&a, false)}
				emergency_prepare(&a)
				ref := block_set_from_points(d, &t, 0, 1, 14, 1) // a zero-width column at cell 1, rows 0-2
				p1 := block_replace(d, &t, transmute([]u8)string("x"))
				one := strings.clone(jm_text(d), context.temp_allocator)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 2, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				p2 := block_replace(d, &t, transmute([]u8)string("y"))
				g_batch_step_hook = nil
				after := strings.clone(jm_text(d), context.temp_allocator)
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				// The run's one snapshot is from before the first press, not this one:
				// the autosave stands when there is one; else the live tree (never nothing).
				// The press clones its own "before" (Document.run_pre): the state after
				// press 1 comes back, with or without an autosave.
				_ = saved
				want_ok := len(got) == 1 && got[0] == one
				jm_chk(bad, ref == .None && p1 && p2 && after == "axybcdef\naxybcdef\naxybcdef\n" && jm_mid_ok && want_ok, fmt.tprintf("Z1c (%s): the state after press 1 comes back (got %q; want %q)", "autosaved" if autosave else "never autosaved", got[:], one))
			}
		}

		fmt.println("-- Z5b: a torn tree with no autosave: the note says the changes are lost --")
		if _, ok := jm_store(bad, "lostnote"); ok {
			a: App
			app_new_scratch(&a)
			d := a.docs[0]
			doc_insert_text(d, transmute([]u8)string("never autosaved\n"))
			d.pt.length += 1 // the walk cannot prove the tree whole
			jm_crash(&a)
			d.pt.length -= 1
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			r := session_start_restore(&b, true)
			note := jm_notice(&b, .Crash_Recovered)
			app_destroy(&b)
			jm_chk(bad, r.crash.lost == 1 && strings.contains(note, "could not be recovered") && !strings.contains(note, "autosave"), fmt.tprintf("Z5b the note: %q (lost %d, unavailable %d)", note, r.crash.lost, r.crash.unavailable))
		}

		fmt.println("-- M6: column press 1, an autosave, press 2 crashes in the middle --")
		if _, ok := jm_store(bad, "q6"); ok {
			t: plat.Text
			if !plat.text_load_faces(&t) {
				jm_chk(bad, false, "M6 no fonts: cannot lay out a column")
			} else {
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("abcdef\nabcdef\nabcdef\n"))
				emergency_prepare(&a)
				block_set_from_points(d, &t, 0, 1, 14, 1)
				block_replace(d, &t, transmute([]u8)string("x"))
				session_save(&a, false)
				one := strings.clone(jm_text(d), context.temp_allocator)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 2, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				block_replace(d, &t, transmute([]u8)string("y"))
				g_batch_step_hook = nil
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				// Never older than the named autosave: the state before the run
				// ("abcdef...") would overwrite the newer backup at the adoption.
				jm_chk(bad, jm_mid_ok && len(got) == 1 && got[0] == one, fmt.tprintf("M6 the tab comes back as its autosave after press 1, never older (got %q, want %q)", got[:], one))
			}
		}

		fmt.println("-- M3: a crash inside a pure delete (Backspace), the live tree torn --")
		for autosave in ([]bool{false, true}) {
			if _, ok := jm_store(bad, "m3"); ok {
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("ten minutes of typing\n"), .Paste)
				if autosave {session_save(&a, false)}
				doc_insert_text(d, transmute([]u8)string("more typing after the autosave\n"), .Paste)
				before := strings.clone(jm_text(d), context.temp_allocator)
				emergency_prepare(&a)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 1, 0
				g_edit_pure_hook = proc(doc: ^Document) {
					doc.pt.length += 1 // the tree code faulted mid-mutation: the walk cannot prove it whole
					jm_mid_fire()
					doc.pt.length -= 1
				}
				doc_backspace(d)
				g_edit_pure_hook = nil
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				jm_chk(bad, jm_mid_ok && len(got) == 1 && got[0] == before, fmt.tprintf("M3 (%s): the tab comes back as it was before the Backspace (got %q)", "autosaved, then typed" if autosave else "never autosaved", got[:]))
			}
		}

		fmt.println("-- M4: typed after an autosave, then a column run; a crash in press 2 --")
		if _, ok := jm_store(bad, "m4"); ok {
			t: plat.Text
			if !plat.text_load_faces(&t) {
				jm_chk(bad, false, "M4 no fonts: cannot lay out a column")
			} else {
				a: App
				app_new_scratch(&a)
				d := a.docs[0]
				doc_insert_text(d, transmute([]u8)string("abcdef\nabcdef\nabcdef\n"))
				session_save(&a, false)
				d.cursor, d.anchor = d.pt.length, d.pt.length
				doc_insert_text(d, transmute([]u8)string("AN HOUR OF WORK\n"), .Paste)
				emergency_prepare(&a)
				block_set_from_points(d, &t, 0, 1, 14, 1)
				block_replace(d, &t, transmute([]u8)string("x"))
				one := strings.clone(jm_text(d), context.temp_allocator)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 2, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				block_replace(d, &t, transmute([]u8)string("y"))
				g_batch_step_hook = nil
				emergency_close()
				app_destroy(&a)
				got := jm_dirty_texts()
				jm_chk(bad, jm_mid_ok && len(got) == 1 && got[0] == one && strings.contains(got[0], "AN HOUR OF WORK"), fmt.tprintf("M4 the text typed after the autosave comes back, as it was before press 2 (got %q)", got[:]))
			}
		}

		fmt.println("-- M5: column press, a save, press 2 crashes in the middle --")
		if store, ok := jm_store(bad, "m5"); ok {
			t: plat.Text
			if !plat.text_load_faces(&t) {
				jm_chk(bad, false, "M5 no fonts: cannot lay out a column")
			} else {
				fp := fmt.tprintf("%s\\f.txt", store)
				plat.file_write_atomic(fp, transmute([]u8)string("abcdef\nabcdef\nabcdef\n"))
				a: App
				app_new_scratch(&a)
				app_open_path(&a, fp)
				d := a.docs[len(a.docs) - 1]
				emergency_prepare(&a)
				block_set_from_points(d, &t, 0, 1, 14, 1)
				block_replace(d, &t, transmute([]u8)string("x"))
				doc_save(d, d.path)
				saved := jm_disk(fp)
				jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 2, 0
				g_batch_step_hook = proc(doc: ^Document) {jm_mid_fire()}
				block_replace(d, &t, transmute([]u8)string("y"))
				g_batch_step_hook = nil
				emergency_close()
				app_destroy(&a)
				b: App
				app_new_scratch(&b)
				session_start_restore(&b, true)
				texts := make([dynamic]string, 0, 2, context.temp_allocator)
				for x in b.docs {if x != nil && x.pt.length > 0 {append(&texts, strings.clone(jm_text(x), context.temp_allocator))}}
				app_destroy(&b)
				// A state the user had: the saved file (press 1), never half of press 2.
				whole := len(texts) >= 1
				for x in texts {if x != saved {whole = false}}
				jm_chk(bad, jm_mid_ok && whole && saved == "axbcdef\naxbcdef\naxbcdef\n", fmt.tprintf("M5 every tab is the saved state, not half a press (got %q, saved %q)", texts[:], saved))
			}
		}

		fmt.println("-- Z5: a tab never autosaved, a crash between the halves of a replace --")
		if store, ok := jm_store(bad, "noauto"); ok {
			a: App
			app_new_scratch(&a)
			d := a.docs[0]
			doc_insert_text(d, transmute([]u8)string("ten minutes of typing, never autosaved\n"))
			typed := strings.clone(jm_text(d), context.temp_allocator)
			emergency_prepare(&a)
			jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 1, 0
			g_edit_mid_hook = proc(doc: ^Document) {jm_mid_fire()}
			doc_replace_range(d, 0, 3, transmute([]u8)string("TEN"))
			g_edit_mid_hook = nil
			emergency_close()
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			r := session_start_restore(&b, true)
			tabs, _, held := jm_where(&b, store, typed)
			note := jm_notice(&b, .Crash_Recovered)
			app_destroy(&b)
			jm_chk(bad, jm_mid_ok && tabs == 1, fmt.tprintf("Z5 the text before the replace comes back in a tab (held by: %s)", held))
			jm_chk(bad, !strings.contains(note, "last autosave"), fmt.tprintf("Z5 the note claims no autosave that does not exist: %q (%d unavailable)", note, r.crash.unavailable))
		}

		fmt.println("-- E8b: autosaved, typed more, a crash between the halves of a replace --")
		if _, ok := jm_store(bad, "midnewer"); ok {
			a: App
			app_new_scratch(&a)
			d := a.docs[0]
			doc_insert_text(d, transmute([]u8)string("alpha BETA gamma\n"))
			session_save(&a, false)
			doc_insert_text(d, transmute([]u8)string("typed after the autosave\n"))
			before := strings.clone(jm_text(d), context.temp_allocator)
			emergency_prepare(&a)
			jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 1, 0
			g_edit_mid_hook = proc(doc: ^Document) {jm_mid_fire()}
			doc_replace_range(d, 6, 4, transmute([]u8)string("delta"))
			g_edit_mid_hook = nil
			emergency_close()
			app_destroy(&a)
			got := jm_dirty_texts()
			jm_chk(bad, jm_mid_ok && len(got) == 1 && got[0] == before, fmt.tprintf("E8b the tab comes back as it was before the replace, newer than its autosave (got %q)", got[:]))
		}

		fmt.println("-- U: a crash in the middle of an undo --")
		if _, ok := jm_store(bad, "undo"); ok {
			a: App
			app_new_scratch(&a)
			d := a.docs[0]
			doc_insert_text(d, transmute([]u8)string("first line\n"))
			session_save(&a, false)
			doc_replace_range(d, 0, 5, transmute([]u8)string("FIRST"))
			before := strings.clone(jm_text(d), context.temp_allocator)
			emergency_prepare(&a)
			jm_mid_app, jm_mid_ok, jm_mid_at, jm_mid_n = &a, false, 1, 0
			// Inside pt_restore: the restored tree is in place, the length is
			// not yet (or the old tree is freed): the live tree is not whole.
			g_undo_mid_hook = proc(doc: ^Document, root: ^base.Node, length: int) {
				old_root := doc.pt.root
				doc.pt.root = root
				jm_mid_fire()
				doc.pt.root = old_root
			}
			doc_undo(d)
			g_undo_mid_hook = nil
			emergency_close()
			app_destroy(&a)
			got := jm_dirty_texts()
			jm_chk(bad, jm_mid_ok && len(got) == 1 && got[0] == before, fmt.tprintf("U the tab comes back as it was before the undo (got %q, want %q)", got[:], before))
		}

		fmt.println("-- Z2: a one-time start note, then an ordinary notice --")
		if _, ok := jm_store(bad, "notes"); ok {
			a: App
			app_new_scratch(&a)
			once := "Newtpad closed unexpectedly last time. Your unsaved changes were recovered and saved in the Recovered folder. " + OTHER_SESSION_NOTE
			notice_post(&a, once, .Info, .Other_Session, {{"Open folder", .Open_Recovered_Folder, ""}})
			app_note(&a, "Not opened: 1 file could not be read.")
			kept := a.notice == once
			waiting := len(a.notice_wait) == 1 && strings.has_prefix(a.notice_wait[0].text, "Not opened")
			jm_chk(bad, kept && waiting, fmt.tprintf("Z2 the one-time note stays; the other waits (%q, %d waiting)", a.notice, len(a.notice_wait)))
			notice_next(&a)
			jm_chk(bad, strings.has_prefix(a.notice, "Not opened"), fmt.tprintf("Z2 ...and shows after it (%q)", a.notice))
			// An Error comes first, and the one-time note waits behind it.
			notice_post(&a, once, .Info, .Crash_Recovered)
			notice_error(&a, "an error", .Save_Failed)
			found := false
			for w in a.notice_wait {if w.text == once && w.id == .Crash_Recovered {found = true}}
			jm_chk(bad, a.notice == "an error" && found, fmt.tprintf("Z2 an Error shows first; the one-time note waits (%q, waiting %v)", a.notice, found))
			app_destroy(&a)
			// So does the card of a file that a start could not open.
			e: App
			app_new_scratch(&e)
			notice_post(&e, once, .Info, .Other_Session)
			app_consume_open_requests(&e, {"Z:\\no\\such\\file.txt"})
			notice_tick(&e, false)
			front := strings.has_prefix(e.notice, "Could not open file.txt")
			notice_next(&e)
			jm_chk(bad, front && e.notice == once, fmt.tprintf("Z2 a file that does not open is said first (%v), and then the one-time note: %q", front, e.notice))
			app_destroy(&e)
		}

		fmt.println("-- Z2c: three one-time notes and an ordinary one in one start --")
		if _, ok := jm_store(bad, "notes3"); ok {
			settings_save(settings_default())
			a: App
			app_new_scratch(&a)
			a.settings = settings_load()
			soft: plat.Gfx
			soft.software = true
			crash := "Newtpad closed unexpectedly last time. Your unsaved changes were recovered."
			notice_post(&a, crash, .Info, .Crash_Recovered)
			notice_post(&a, OTHER_SESSION_NOTE, .Info, .Other_Session)
			app_note(&a, "Not opened: 1 file could not be read.")
			now := gfx_software_note(&a, &soft)
			again := gfx_software_note(&a, &soft) // a device recovery while it waits: not twice
			recorded_early := a.settings.gfx_note_shown
			seen := make([dynamic]string, 0, 8, context.temp_allocator)
			for _ in 0 ..< 8 {
				if a.notice == "" {break}
				append(&seen, strings.clone(a.notice, context.temp_allocator))
				notice_next(&a)
			}
			want := []string{crash, OTHER_SESSION_NOTE, "Not opened: 1 file could not be read.", GFX_SOFTWARE_NOTE}
			same := len(seen) == len(want)
			if same {for w, i in want {if seen[i] != w {same = false}}}
			disk := settings_load()
			jm_chk(bad, !now && !again && !recorded_early && same && a.settings.gfx_note_shown && disk.gfx_note_shown, fmt.tprintf("Z2c each note shows once, in order, none dropped; the software note is recorded when shown (now %v, again %v, early %v, recorded %v; shown %q)", now, again, recorded_early, disk.gfx_note_shown, seen[:]))
			app_destroy(&a)
			// Shown first, then an ordinary notice: it waits behind the software note.
			settings_save(settings_default())
			c: App
			app_new_scratch(&c)
			c.settings = settings_load()
			first := gfx_software_note(&c, &soft)
			app_note(&c, "Not opened: 1 file could not be read.")
			jm_chk(bad, first && c.notice == GFX_SOFTWARE_NOTE && len(c.notice_wait) == 1, fmt.tprintf("Z2c the software note is not replaced by an ordinary notice (%v, %q, %d waiting)", first, c.notice, len(c.notice_wait)))
			app_destroy(&c)
		}

		fmt.println("-- Z3: the clean tab's stale backup cannot be deleted at the adoption (owed: an extra copy) --")
		if store, ok := jm_store(bad, "cleandel"); ok {
			fp := fmt.tprintf("%s\\real.txt", store)
			plat.file_write_atomic(fp, transmute([]u8)string("v1\n"))
			a: App
			app_new_scratch(&a)
			app_open_path(&a, fp)
			d := a.docs[len(a.docs) - 1]
			doc_insert_text(d, transmute([]u8)string("STALE "))
			session_save(&a, false)
			doc_insert_text(d, transmute([]u8)string("X"))
			doc_save(d, d.path)
			slot := d.backup_slot - 1
			jm_crash(&a)
			app_destroy(&a)
			bp := fmt.tprintf("%s\\backups\\backup-%d", store, slot)
			plat.file_write_atomic(bp, transmute([]u8)string("STALE v1\n")) // the save could not delete it either
			h, hok := plat.file_hold_for_test(bp, false)
			b: App
			app_new_scratch(&b)
			session_start_restore(&b, true)
			if hok {plat.file_release_for_test(h)}
			good := false
			for x in b.docs {if x != nil && x.path == fp {good = !x.modified && jm_text(x) == jm_disk(fp)}}
			app_destroy(&b)
			jm_chk(bad, hok && good, "Z3 the file's tab is the saved file, clean (the stale text may come back only as an extra copy)")
		}
	}
}
