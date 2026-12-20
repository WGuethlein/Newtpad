// Layer: program -- `emergencyencodetest` (crash and start-up batch, spec C2.2,
// task K3): the crash journal's adoption, in-process.
//
// The journal is written here by emergency_write on this (healthy) process,
// exactly as the crash filter writes it; crashsavetest proves the filter's
// side in crashing children. Every case runs on its own scratch store
// (asserted not under %APPDATA%) and checks bytes on disk:
//   E1 the adopted session.txt is byte for byte what session_save writes
//   E2 a text edited after the last autosave comes back as edited
//   E3 a flipped byte: set aside as emergency-bad-<n>.bin, nothing changed
//   E4 a journal cut short (no trailer): the same
//   E5 adoption is idempotent: twice, and a journal left behind after it
//   E6 a stop between the backups and session.txt: the next start redoes it
//   E7 an old journal against a newer session.txt: texts to Recovered only
//   E8 a journal the last start could not adopt is kept, not cut
//   E9 the start: session_start_restore adopts it and says so (D4)
package main

import "core:fmt"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ee_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ee_scratch: string
	@(private = "file")
	ee_seq: int

	@(private = "file")
	ee_store :: proc(bad: ^int, name: string) -> (string, bool) {
		ee_seq += 1
		dir := fmt.aprintf("%s\\ee-%d-%s", ee_scratch, ee_seq, name)
		plat.dir_create(dir)
		appdata := strings.to_lower(os.get_env("APPDATA", context.temp_allocator), context.temp_allocator)
		if appdata != "" && strings.has_prefix(strings.to_lower(dir, context.temp_allocator), appdata) {
			ee_chk(bad, false, fmt.tprintf("store %q is under %%APPDATA%%: refusing", dir))
			return "", false
		}
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir, true
	}

	@(private = "file")
	ee_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// session.txt without its `seq` line, and the seq.
	@(private = "file")
	ee_lines :: proc(store: string) -> (body: string, seq: string) {
		s := ee_disk(fmt.tprintf("%s\\session.txt", store))
		i := strings.index(s, "\nseq ")
		if i < 0 {return s, ""}
		return s[:i + 1], strings.trim_space(s[i + 5:])
	}

	// An App with: a dirty untitled tab with bookmarks, a clean file tab, and a
	// dirty file tab in word wrap. The file lives in the store's folder.
	@(private = "file")
	ee_app :: proc(a: ^App, store: string) {
		app_new_scratch(a)
		d0 := a.docs[0]
		doc_insert_text(d0, transmute([]u8)string("alpha one\nalpha two\n"))
		append(&d0.bookmarks, 0, 1)
		fp := fmt.tprintf("%s\\clean file.txt", store)
		plat.file_write_atomic(fp, transmute([]u8)string("on disk\n"))
		app_open_path(a, fp)
		gp := fmt.tprintf("%s\\edited.txt", store)
		plat.file_write_atomic(gp, transmute([]u8)string("before\n"))
		if app_open_path(a, gp) {
			d := a.docs[len(a.docs) - 1]
			d.wrap = true
			doc_insert_text(d, transmute([]u8)string("edited "))
		}
		a.active = 1
	}

	// Write the journal of `a` into the current store and close it.
	@(private = "file")
	ee_journal :: proc(a: ^App) -> bool {
		emergency_prepare(a)
		ok := emergency_write(a)
		emergency_close()
		return ok
	}

	emergency_encode_test :: proc() -> int {
		bad := 0
		tmp := os.get_env("TEMP", context.temp_allocator)
		ee_scratch = fmt.aprintf("%s\\newtpad-emergency-%d", tmp, plat.process_id())
		plat.dir_create(ee_scratch)
		defer os.remove_all(ee_scratch)
		saved_env := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", saved_env)

		fmt.println("-- E1: the adopted session.txt is what session_save writes --")
		if store, ok := ee_store(&bad, "encode"); ok {
			a: App
			ee_app(&a, store)
			ee_chk(&bad, session_save(&a, false), "precondition: session_save committed")
			want, wseq := ee_lines(store)
			wantb := make(map[int]string, 4, context.temp_allocator)
			for d in a.docs {if d.backup_slot > 0 {wantb[d.backup_slot - 1] = ee_disk(fmt.tprintf("%s\\backups\\backup-%d", store, d.backup_slot - 1))}}
			jok := ee_journal(&a)
			ee_chk(&bad, jok, "the journal was written to the end")
			r, _ := emergency_adopt(store)
			got, gseq := ee_lines(store)
			ee_chk(&bad, r.outcome == .Adopted, fmt.tprintf("adopted (%v)", r.outcome))
			ee_chk(&bad, got == want, "the tab lines are byte for byte session_save's" if got == want else fmt.tprintf("the tab lines are byte for byte session_save's\n         got  %q\n         want %q", got, want))
			ee_chk(&bad, gseq != "" && gseq != wseq, fmt.tprintf("session.txt carries the journal's own sequence (%s, was %s)", gseq, wseq))
			same := len(wantb) == 2
			for k, v in wantb {if ee_disk(fmt.tprintf("%s\\backups\\backup-%d", store, k)) != v {same = false}}
			ee_chk(&bad, same, fmt.tprintf("the two dirty tabs' backups hold the same bytes (%d backups)", len(wantb)))
			ee_chk(&bad, ee_disk(fmt.tprintf("%s\\%s", store, EMERG_FILE)) == "", "the journal was cut after its adoption")
			app_destroy(&a)
		}

		fmt.println("-- E2: an edit after the last autosave comes back --")
		if store, ok := ee_store(&bad, "edited"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			d0 := a.docs[0]
			doc_insert_text(d0, transmute([]u8)string("NEW "))
			want := string(base_collect(d0))
			// And a new untitled tab that has no backup number yet.
			d := new(Document)
			d^ = doc_from_content(nil, "", .UTF8)
			app_add(&a, d)
			doc_insert_text(d, transmute([]u8)string("brand new tab\n"))
			ee_journal(&a)
			r, _ := emergency_adopt(store)
			got := ee_disk(fmt.tprintf("%s\\backups\\backup-%d", store, d0.backup_slot - 1))
			ee_chk(&bad, r.outcome == .Adopted && got == want, fmt.tprintf("the edited text is in its own backup (%v, %q)", r.outcome, got))
			body, _ := ee_lines(store)
			found := false
			names, _ := plat.dir_entries(fmt.tprintf("%s\\backups", store), context.temp_allocator)
			for n in names {
				if ee_disk(fmt.tprintf("%s\\backups\\%s", store, n)) == "brand new tab\n" {
					num := n[len("backup-"):]
					found = strings.contains(body, fmt.tprintf(" %s ", num))
				}
			}
			ee_chk(&bad, found, "the new tab got a free backup number, and session.txt names it")
			app_destroy(&a)
		}

		damaged :: proc(bad: ^int, name: string, spoil: proc(b: []u8) -> []u8, label: string) {
			store, ok := ee_store(bad, name)
			if !ok {return}
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			before := ee_disk(fmt.tprintf("%s\\session.txt", store))
			ee_journal(&a)
			jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
			raw, _ := plat.file_read_all(jp, context.temp_allocator)
			plat.file_write_atomic(jp, spoil(raw))
			r, _ := emergency_adopt(store)
			bad_files := 0
			names, _ := plat.dir_entries(store, context.temp_allocator)
			for n in names {if strings.has_prefix(n, "emergency-bad-") {bad_files += 1}}
			ee_chk(bad, r.outcome == .Bad && bad_files == 1 && ee_disk(fmt.tprintf("%s\\session.txt", store)) == before, fmt.tprintf("%s: set aside (%v, %d kept), session.txt unchanged", label, r.outcome, bad_files))
			ex, _ := plat.path_exists(jp)
			ee_chk(bad, !ex, fmt.tprintf("%s: no journal left to adopt again", label))
			ee_chk(bad, emergency_note(r) == "Newtpad closed unexpectedly last time. The changes since its last autosave could not be recovered; the last autosave was restored.", fmt.tprintf("%s: the note says the last autosave stands", label))
			app_destroy(&a)
		}
		fmt.println("-- E3/E4: a damaged or short journal is set aside --")
		damaged(&bad, "flip", proc(b: []u8) -> []u8 {b[len(b) / 2] ~= 0x20;return b}, "E3 a flipped byte")
		damaged(&bad, "short", proc(b: []u8) -> []u8 {return b[:len(b) - 10]}, "E4 no trailer")
		damaged(&bad, "header", proc(b: []u8) -> []u8 {return b[:20]}, "E4 a header only")

		fmt.println("-- E5: adoption is idempotent --")
		if store, ok := ee_store(&bad, "idem"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			ee_journal(&a)
			jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
			copy_j, _ := plat.file_read_all(jp, context.temp_allocator)
			r1, _ := emergency_adopt(store)
			after := ee_disk(fmt.tprintf("%s\\session.txt", store))
			r2, _ := emergency_adopt(store)
			ee_chk(&bad, r1.outcome == .Adopted && r2.outcome == .None && ee_disk(fmt.tprintf("%s\\session.txt", store)) == after, fmt.tprintf("twice: %v then %v, session.txt unchanged", r1.outcome, r2.outcome))
			plat.file_write_atomic(jp, copy_j) // a start that stopped before it cut the journal
			r3, _ := emergency_adopt(store)
			ee_chk(&bad, r3.outcome == .Already && ee_disk(fmt.tprintf("%s\\session.txt", store)) == after && ee_disk(jp) == "", fmt.tprintf("left behind: %v, session.txt unchanged, journal cut", r3.outcome))
			ee_chk(&bad, emergency_note(r3) == "", "...and no second crash note")
			app_destroy(&a)
		}

		fmt.println("-- E6: a stop between the backups and session.txt --")
		if store, ok := ee_store(&bad, "redo"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("later "))
			want := string(base_collect(a.docs[0]))
			ee_journal(&a)
			jp := fmt.tprintf("%s\\%s", store, EMERG_FILE)
			sp := fmt.tprintf("%s\\session.txt", store)
			before := ee_disk(sp)
			// The rename onto session.txt fails: the backups are written, then the
			// adoption stops, as a start killed there would.
			h := plat.file_hold_readable_for_test(sp)
			r1, keep := emergency_adopt(store)
			plat.file_release_for_test(h)
			bk := ee_disk(fmt.tprintf("%s\\backups\\backup-%d", store, a.docs[0].backup_slot - 1))
			_, jok := emergency_parse(transmute([]u8)ee_disk(jp))
			ee_chk(&bad, h != nil && r1.outcome == .Failed && keep && bk == want && ee_disk(sp) == before && jok, fmt.tprintf("stopped: %v, the backup written, session.txt unchanged, the journal kept whole (%v)", r1.outcome, jok))
			ee_chk(&bad, strings.contains(emergency_note(r1), "They are kept, and Newtpad tries again at the next start."), fmt.tprintf("...and the note says so: %q", emergency_note(r1)))
			r2, _ := emergency_adopt(store)
			_, gseq := ee_lines(store)
			ee_chk(&bad, r2.outcome == .Adopted && gseq != "" && ee_disk(jp) == "", fmt.tprintf("the next start converts it (%v)", r2.outcome))
			app_destroy(&a)
		}

		fmt.println("-- E7: an old journal against a newer session.txt --")
		if store, ok := ee_store(&bad, "stale"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("in the journal "))
			jtext := string(base_collect(a.docs[0]))
			ee_journal(&a)
			doc_insert_text(a.docs[0], transmute([]u8)string("after "))
			session_save(&a, false) // a newer session.txt (an older build, or this one before it died)
			before := ee_disk(fmt.tprintf("%s\\session.txt", store))
			r, _ := emergency_adopt(store)
			rdir, _ := recovered_dir(false)
			in_rec := false
			names, _ := plat.dir_entries(rdir, context.temp_allocator)
			for n in names {if ee_disk(fmt.tprintf("%s\\%s", rdir, n)) == jtext {in_rec = true}}
			ee_chk(&bad, r.outcome == .Stale && in_rec && ee_disk(fmt.tprintf("%s\\session.txt", store)) == before, fmt.tprintf("its texts went to the Recovered folder, session.txt unchanged (%v, %v)", r.outcome, in_rec))
			app_destroy(&a)
		}

		fmt.println("-- E8: a journal the last start could not adopt is kept --")
		if store, ok := ee_store(&bad, "kept"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			ee_journal(&a)
			// This start does not adopt it (say its adoption failed): preparing
			// the journal again must not cut it.
			emergency_prepare(&a)
			emergency_close()
			kp := fmt.tprintf("%s\\emergency-kept-1.bin", store)
			kb, _ := plat.file_read_all(kp, context.temp_allocator)
			_, kok := emergency_parse(kb)
			ee_chk(&bad, kok, "the unadopted journal was kept whole as emergency-kept-1.bin")
			r, _ := emergency_adopt(store)
			ex, _ := plat.path_exists(kp)
			ee_chk(&bad, r.outcome == .Stale && !ex, fmt.tprintf("the next adoption gives its texts back through the Recovered folder (%v, kept file left %v)", r.outcome, ex))
			app_destroy(&a)
		}

		fmt.println("-- E9: the start adopts the journal and says so (D4) --")
		if store, ok := ee_store(&bad, "start"); ok {
			a: App
			ee_app(&a, store)
			session_save(&a, false)
			doc_insert_text(a.docs[0], transmute([]u8)string("unsaved at the crash "))
			want := string(base_collect(a.docs[0]))
			ee_journal(&a)
			app_destroy(&a)
			b: App
			app_new_scratch(&b)
			st := session_start_restore(&b, true)
			got := ""
			for d in b.docs {if d.path == "" {got = string(base_collect(d))}}
			ee_chk(&bad, st.crash.outcome == .Adopted && got == want, fmt.tprintf("the restored tab holds the journal's text (%v, %q)", st.crash.outcome, got))
			n := b.notice if b.notice_id == .Crash_Recovered else ""
			for w in b.notice_wait {if w.id == .Crash_Recovered {n = w.text}}
			ee_chk(&bad, n != "" && n == "Newtpad closed unexpectedly last time. Your unsaved changes were recovered.", fmt.tprintf("one note, D4's words: %q", n))
			app_destroy(&b)
		}
		return bad
	}

	@(private = "file")
	base_collect :: proc(d: ^Document) -> []u8 {
		return base.pt_collect(&d.pt)
	}
}
