#+build-project-name !product
// Layer: program -- `savechangedtest`: Ctrl+S asks before it
// overwrites a file that another program changed on disk.
//
// Drives save_request, doc_merge_disk_change and question_run (through
// question_pump) on real files in the scratch session's folder, the cases of
// the design notes in its
// numbering. Every case asserts the bytes on disk, not only the return value.
// The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	sc_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	sc_dir :: proc() -> string {
		root, _ := session_dir()
		dir := strings.concatenate({root, "\\savechanged-fixtures"}, context.temp_allocator)
		plat.dir_create(dir)
		return dir
	}

	@(private = "file")
	sc_path :: proc(name: string) -> string {
		return strings.concatenate({sc_dir(), "\\", name}, context.temp_allocator)
	}

	@(private = "file")
	sc_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	sc_slot :: proc(a: ^App, path: string) -> int {
		for d, i in a.docs {if d != nil && d.path == path {return i}}
		return -1
	}

	// Another program writes `body` to `p`, and the write is made to land on an
	// mtime that differs from `avoid`'s. THE FIXTURE TRAP: a fast rewrite can land
	// on the same timestamp as the stamp the tab holds, and then a case that needs
	// a changed stamp could never fail. No helper sets a file's time, so this
	// rewrites until the clock has moved, bounded at about a second. Returns
	// whether the stamp differs; every caller asserts it.
	@(private = "file")
	sc_rewrite :: proc(p, body: string, avoid: plat.File_Stamp) -> bool {
		for _ in 0 ..< 500 {
			plat.file_write_atomic(p, transmute([]u8)body)
			if s := plat.file_stamp(p); s.ok && s.mtime != avoid.mtime {return true}
			time.sleep(2 * time.Millisecond)
		}
		return false
	}

	// An App with `body` in a file, open, and EDIT appended.
	@(private = "file")
	sc_open_dirty :: proc(a: ^App, name, body: string) -> (^Document, string) {
		p := sc_path(name)
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)body)
		app_new_scratch(a)
		if !app_open_path(a, p) {return nil, p}
		s := sc_slot(a, p)
		if s < 0 {return nil, p}
		d := a.docs[s]
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("EDIT"))
		return d, p
	}

	@(private = "file")
	sc_head_kind :: proc(a: ^App) -> Question_Kind {
		if q := question_head(a); q != nil {return q.kind}
		return .None
	}

	// The oracle answers a question shown inside a pump at once, with its safe
	// default, unless it is told to hold. Every case starts from an empty FIFO.
	@(private = "file")
	sc_hold :: proc(kinds: ..plat.Drive_Dialog_Kind) {
		plat.drive_dialog_clear()
		for k in kinds {plat.drive_dialog_queue(k, "hold", "")}
	}

	// Answer the question shown, the way questiontest does: the guard passed, the
	// answer recorded, acted on by the pump.
	@(private = "file")
	sc_answer :: proc(a: ^App, ans: Question_Answer, w: ^plat.Window) {
		a.question.opened_at._nsec -= i64(time.Second)
		if ans == .None {
			question_key(a, plat.Key_Event{key = .Escape})
		} else {
			question_answer(a, ans)
		}
		question_pump(a, w)
	}

	save_changed_test :: proc() -> int {
		bad := 0
		fmt.println("savechangedtest:")
		// The dialog oracle (no real file dialogs; questions shown inside a pump are
		// answered from the FIFO).
		if !plat.drive_enable(fmt.tprintf("savechanged-%d", plat.drive_pid()), true) {
			fmt.println("  FAIL drive_enable")
			return 1
		}
		bad += sc_basic_part()
		bad += sc_answers_part()
		bad += sc_reask_part()
		bad += sc_other_paths_part()
		bad += sc_witness_part()
		bad += sc_chain_part()
		bad += sc_roundtrip_part()
		bad += sc_reload_part()
		bad += sc_tearoff_part()
		bad += sc_session_part()
		bad += sc_unreadable_part()
		bad += sc_close_part()
		plat.drive_dialog_clear()
		return bad
	}

	BODY :: "theirs line one\ntheirs line two\n"

	// --- cases 1-5 and 10: does the save ask? ----------------------------------
	@(private = "file")
	sc_basic_part :: proc() -> (bad: int) {
		fmt.println("-- 1-5, 10: does Ctrl+S ask? --")
		{
			// 1. Dirty; rewritten with a different size; no watcher pass.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c1.txt", BODY)
			sc_hold()
			moved := sc_rewrite(p, "THEIRS, a longer version\n", d.disk_stamp)
			r := save_request(&a, d, d.path, &w)
			k := sc_head_kind(&a)
			disk := sc_disk(p)
			sc_chk(&bad, moved && r == .Asked && k == .Save_Changed && disk == "THEIRS, a longer version\n", fmt.tprintf("1  dirty, rewritten (new size), no watcher pass: %v, head %v, disk %q", r, k, disk))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 2. Dirty; rewritten; the watcher's merge ran: the stamp is equal
			// again, only disk_changed says so.
			a: App
			w: plat.Window
			t: plat.Text
			d, p := sc_open_dirty(&a, "c2.txt", BODY)
			sc_hold()
			moved := sc_rewrite(p, "THEIRS rewritten\n", d.disk_stamp)
			doc_merge_disk_change(d, plat.file_stamp(p), &t)
			reached := d.disk_changed && plat.file_stamp_same(plat.file_stamp(p), d.disk_stamp)
			r := save_request(&a, d, d.path, &w)
			disk := sc_disk(p)
			sc_chk(&bad, moved && reached && r == .Asked && sc_head_kind(&a) == .Save_Changed && disk == "THEIRS rewritten\n", fmt.tprintf("2  dirty, the watcher merged (stamp equal %v, disk_changed %v): %v, disk %q", reached, d.disk_changed, r, disk))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 3. Dirty; the same size, different bytes, a different mtime.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c3.txt", BODY)
			sc_hold()
			other := strings.to_upper(BODY, context.temp_allocator)
			moved := sc_rewrite(p, other, d.disk_stamp)
			now := plat.file_stamp(p)
			reached := moved && !plat.file_stamp_same(now, d.disk_stamp) && now.size == d.disk_stamp.size
			r := save_request(&a, d, d.path, &w)
			disk := sc_disk(p)
			sc_chk(&bad, reached && r == .Asked && sc_head_kind(&a) == .Save_Changed && disk == other, fmt.tprintf("3  dirty, same size, other bytes, new mtime (fixture reached %v): %v, disk %q", reached, r, disk))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 4. Dirty; the SAME bytes written again with a new mtime.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c4.txt", BODY)
			sc_hold()
			moved := sc_rewrite(p, BODY, d.disk_stamp)
			now := plat.file_stamp(p)
			reached := moved && !plat.file_stamp_same(now, d.disk_stamp)
			r := save_request(&a, d, d.path, &w)
			disk := sc_disk(p)
			sc_chk(&bad, reached && r == .Saved && !question_active(&a) && disk == BODY + "EDIT" && !d.disk_changed && !d.modified, fmt.tprintf("4  dirty, same bytes, new mtime (fixture reached %v): %v, no question %v, disk %q, disk_changed %v", reached, r, !question_active(&a), disk, d.disk_changed))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 5. Dirty; the file deleted: written back, no question.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c5.txt", BODY)
			sc_hold()
			plat.file_delete(p)
			gone := !plat.file_stamp(p).ok
			r := save_request(&a, d, d.path, &w)
			disk := sc_disk(p)
			sc_chk(&bad, gone && r == .Saved && !question_active(&a) && disk == BODY + "EDIT", fmt.tprintf("5  dirty, file deleted (gone %v): %v, no question %v, disk %q", gone, r, !question_active(&a), disk))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 10. CLEAN tab; rewritten inside the poll window; saved.
			a: App
			w: plat.Window
			p := sc_path("c10.txt")
			plat.file_write_atomic(p, transmute([]u8)string(BODY))
			app_new_scratch(&a)
			app_open_path(&a, p)
			s := sc_slot(&a, p)
			ok := s >= 0
			if ok {
				d := a.docs[s]
				sc_hold()
				moved := sc_rewrite(p, "THEIRS new\n", d.disk_stamp)
				r := save_request(&a, d, d.path, &w)
				disk := sc_disk(p)
				ok = moved && !d.modified && r == .Asked && sc_head_kind(&a) == .Save_Changed && disk == "THEIRS new\n"
				sc_chk(&bad, ok, fmt.tprintf("10 clean tab, rewritten, saved: %v, head %v, disk %q", r, sc_head_kind(&a), disk))
			} else {
				sc_chk(&bad, false, "10 clean tab: could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- case 6: each answer ----------------------------------------------------
	@(private = "file")
	sc_answers_part :: proc() -> (bad: int) {
		fmt.println("-- 6: every answer to the question (after a watcher pass) --")
		How :: enum {Save_As, Save_Over, Cancel, Esc}
		other := sc_path("c6-saved-as.txt")
		for how in How {
			plat.file_delete(other)
			a: App
			w: plat.Window
			t: plat.Text
			d, p := sc_open_dirty(&a, fmt.tprintf("c6-%v.txt", how), BODY)
			sc_hold()
			if how == .Save_As {plat.drive_dialog_queue(.Save_File, "ok", other)}
			moved := sc_rewrite(p, "THEIRS\n", d.disk_stamp)
			// The watcher saw it too, so Cancel must leave disk_changed set.
			doc_merge_disk_change(d, plat.file_stamp(p), &t)
			r := save_request(&a, d, d.path, &w)
			asked := r == .Asked && sc_head_kind(&a) == .Save_Changed
			v: Question_View
			if q := question_head(&a); q != nil {v = question_view(&a, q)}
			switch how {
			case .Save_As:
				sc_answer(&a, .Primary, &w)
			case .Save_Over:
				sc_answer(&a, .Other, &w)
			case .Cancel:
				sc_answer(&a, .Cancel, &w)
			case .Esc:
				sc_answer(&a, .None, &w)
			}
			over, new_ := sc_disk(p), sc_disk(other)
			ok: bool
			switch how {
			case .Save_As:
				ok = over == "THEIRS\n" && new_ == BODY + "EDIT" && !d.modified
			case .Save_Over:
				ok = over == BODY + "EDIT" && new_ == "<missing>" && !d.modified && !d.disk_changed && d.save_over == {} && a.question.asked == 1
			case .Cancel, .Esc:
				ok = over == "THEIRS\n" && new_ == "<missing>" && d.modified && d.disk_changed
			}
			shape := v.n == 3 && v.focus == 0 && v.esc == .Cancel && v.destructive[1] && v.labels[1] == "Save over it" && v.keys[1] == 'o'
			sc_chk(&bad, moved && asked && shape && ok && !question_active(&a), fmt.tprintf("6  %-9v: the file %q, the new file %q, modified %v, disk_changed %v, questions %d (title %q)", how, over, new_, d.modified, d.disk_changed, a.question.asked, v.title))
			question_drop_all(&a)
			app_destroy(&a)
		}
		plat.file_delete(other)
		return
	}

	// --- case 7: changed again while the question showed ------------------------
	@(private = "file")
	sc_reask_part :: proc() -> (bad: int) {
		fmt.println("-- 7: Save over it, but the file changed again under the question --")
		a: App
		w: plat.Window
		d, p := sc_open_dirty(&a, "c7.txt", BODY)
		sc_hold(.Confirm_Question) // the second question, shown inside the pump
		moved := sc_rewrite(p, "THEIRS v2\n", d.disk_stamp)
		r := save_request(&a, d, d.path, &w)
		q1 := question_head(&a)
		s1: plat.File_Stamp
		if q1 != nil {s1 = q1.stamp}
		moved2 := sc_rewrite(p, "THEIRS v3, later\n", s1)
		sc_answer(&a, .Other, &w)
		q2 := question_head(&a)
		now := plat.file_stamp(p)
		again := q2 != nil && q2.kind == .Save_Changed && q2.stamp.mtime == now.mtime && q2.stamp.size == now.size
		disk := sc_disk(p)
		sc_chk(&bad, moved && moved2 && r == .Asked && again && disk == "THEIRS v3, later\n" && a.question.asked == 2 && d.modified, fmt.tprintf("7  asked again (%v) about the version now on disk; disk %q; %d questions", again, disk, a.question.asked))
		// The second answer is to what is on disk now: it saves.
		sc_answer(&a, .Other, &w)
		disk = sc_disk(p)
		sc_chk(&bad, disk == BODY + "EDIT" && !d.modified && !question_active(&a), fmt.tprintf("7  ...and Save over it on the second question writes the edit (disk %q)", disk))
		question_drop_all(&a)
		app_destroy(&a)
		return
	}

	// --- cases 8, 12, 13: the paths that must not ask, or ask once ------------
	@(private = "file")
	sc_other_paths_part :: proc() -> (bad: int) {
		fmt.println("-- 8, 12, 13: Save As elsewhere, the damaged twin, an unknown witness --")
		{
			// 8. Save As to another path while the tab's own file changed. The
			// target EXISTS (the system dialog already asked about replacing it):
			// a missing target would pass a stage that wrongly ran for it, since a
			// missing file never asks.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c8.txt", BODY)
			other := sc_path("c8-elsewhere.txt")
			plat.file_write_atomic(other, transmute([]u8)string("another file, replaced on purpose\n"))
			sc_hold()
			moved := sc_rewrite(p, "THEIRS\n", d.disk_stamp)
			r := save_request(&a, d, other, &w)
			sc_chk(&bad, moved && r == .Saved && !question_active(&a) && sc_disk(other) == BODY + "EDIT" && sc_disk(p) == "THEIRS\n", fmt.tprintf("8  Save As elsewhere: %v, no question %v, the new file %q, theirs kept %q", r, !question_active(&a), sc_disk(other), sc_disk(p)))
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(other)
		}
		{
			// 12. Save_Damaged answered "Save over it" on a tab whose file also
			// changed: one question, not two.
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, "c12.txt", BODY)
			d.src_damaged = true
			sc_hold()
			moved := sc_rewrite(p, "THEIRS\n", d.disk_stamp)
			r := save_request(&a, d, d.path, &w)
			first := sc_head_kind(&a)
			sc_answer(&a, .Other, &w)
			disk := sc_disk(p)
			sc_chk(&bad, moved && r == .Asked && first == .Save_Damaged && a.question.asked == 1 && disk == BODY + "EDIT" && !question_active(&a), fmt.tprintf("12 damaged + changed, Save over it: first %v, %d question(s), disk %q", first, a.question.asked, disk))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 13. No witness (a tab built from content, as a session restore does)
			// with a path and a stamp: the same bytes under a new mtime still ask.
			a: App
			w: plat.Window
			p := sc_path("c13.txt")
			plat.file_write_atomic(p, transmute([]u8)string(BODY))
			app_new_scratch(&a)
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(BODY + "EDIT"), p, .UTF8)
			d.disk_stamp = plat.file_stamp_id(p)
			app_add(&a, d)
			sc_hold()
			moved := sc_rewrite(p, BODY, d.disk_stamp)
			reached := moved && !d.disk_hash_ok && !plat.file_stamp_same(plat.file_stamp(p), d.disk_stamp)
			r := save_request(&a, d, d.path, &w)
			sc_chk(&bad, reached && r == .Asked && sc_head_kind(&a) == .Save_Changed && sc_disk(p) == BODY, fmt.tprintf("13 no witness, same bytes, new mtime (fixture reached %v): %v (unknown is ask)", reached, r))
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- case 9: the witness the save leaves -------------------------------------
	@(private = "file")
	sc_witness_part :: proc() -> (bad: int) {
		fmt.println("-- 9: the witness set by a save --")
		for sub in 0 ..< 2 {
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, fmt.tprintf("c9%c.txt", 'a' + rune(sub)), BODY)
			sc_hold()
			r0 := save_request(&a, d, d.path, &w)
			saved := sc_disk(p)
			d.cursor = d.pt.length
			d.anchor = d.cursor
			doc_insert_text(d, transmute([]u8)string(" MORE"))
			if sub == 0 {
				// (a) What the save wrote, written again under a new mtime.
				moved := sc_rewrite(p, saved, d.disk_stamp)
				reached := moved && !plat.file_stamp_same(plat.file_stamp(p), d.disk_stamp) && saved == BODY + "EDIT"
				r := save_request(&a, d, d.path, &w)
				sc_chk(&bad, r0 == .Saved && reached && r == .Saved && !question_active(&a) && sc_disk(p) == BODY + "EDIT MORE", fmt.tprintf("9a saved, edited, the saved bytes rewritten with a new mtime (fixture reached %v): %v, disk %q", reached, r, sc_disk(p)))
			} else {
				// (b) A different rewrite.
				moved := sc_rewrite(p, "THEIRS after our save\n", d.disk_stamp)
				r := save_request(&a, d, d.path, &w)
				sc_chk(&bad, r0 == .Saved && moved && r == .Asked && sc_head_kind(&a) == .Save_Changed && sc_disk(p) == "THEIRS after our save\n", fmt.tprintf("9b saved, edited, then a different rewrite: %v, disk %q", r, sc_disk(p)))
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- case 11: changed AND lossy -----------------------------------------------
	@(private = "file")
	sc_chain_part :: proc() -> (bad: int) {
		fmt.println("-- 11: a Windows-1252 tab that is also lossy, file changed --")
		a: App
		w: plat.Window
		p := sc_path("c11.txt")
		plat.file_write_atomic(p, transmute([]u8)string("plain\n"))
		app_new_scratch(&a)
		app_open_path(&a, p)
		s := sc_slot(&a, p)
		if s < 0 {
			sc_chk(&bad, false, "11 could not open the fixture")
			app_destroy(&a)
			return
		}
		d := a.docs[s]
		doc_set_encoding(d, .CP1252)
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("a\u2192b"))
		sc_hold(.Confirm_Lossy_Encoding) // the second question, shown inside the pump
		moved := sc_rewrite(p, "THEIRS\n", d.disk_stamp)
		r := save_request(&a, d, d.path, &w)
		k1 := sc_head_kind(&a)
		sc_answer(&a, .Other, &w) // Save over it
		k2 := sc_head_kind(&a)
		mid := sc_disk(p)
		sc_answer(&a, .Other, &w) // Save as Windows-1252
		disk := sc_disk(p)
		sc_chk(&bad, moved && r == .Asked && k1 == .Save_Changed && k2 == .Lossy_Encoding && mid == "THEIRS\n" && disk == "plain\na?b" && a.question.asked == 2 && !question_active(&a), fmt.tprintf("11 %v, then %v, then written: disk %q, %d questions", k1, k2, disk, a.question.asked))
		question_drop_all(&a)
		app_destroy(&a)
		return
	}

	// --- a reload swaps a fresh document in: its witness, and no agreement ---------
	@(private = "file")
	sc_reload_part :: proc() -> (bad: int) {
		fmt.println("-- reload: the witness is the new file's, save_over is gone --")
		a: App
		w: plat.Window
		d, p := sc_open_dirty(&a, "reload.txt", BODY)
		sc_hold()
		moved := sc_rewrite(p, "THEIRS, reloaded\n", d.disk_stamp)
		d.save_over = plat.file_stamp(p) // as if "Save over it" had been answered
		ok := doc_reload(d)
		want := base.disk_hash_bytes(transmute([]u8)string("THEIRS, reloaded\n"))
		carried := d.disk_hash_ok && d.disk_hash == want && d.disk_hash_size == i64(len("THEIRS, reloaded\n"))
		zeroed := d.save_over == {}
		// And the agreement really is gone: a further change asks again.
		moved2 := sc_rewrite(p, "THEIRS, once more\n", d.disk_stamp)
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("EDIT"))
		r := save_request(&a, d, d.path, &w)
		sc_chk(&bad, moved && ok && carried && zeroed && moved2 && r == .Asked && sc_disk(p) == "THEIRS, once more\n", fmt.tprintf("reload: the new file's witness %v, save_over zeroed %v, a later change asks %v", carried, zeroed, r))
		question_drop_all(&a)
		app_destroy(&a)
		return
	}

	// --- review round 1, fix 1: a torn-off dirty tab ----------------------------------
	// The real handover_write / handover_read, and doc_from_handover, the one
	// construction main.odin's receiver runs.
	@(private = "file")
	sc_tearoff_part :: proc() -> (bad: int) {
		fmt.println("-- R1: a dirty tab torn off into a new window --")
		Kind :: enum {Merged, Poll_Window, No_Change, Old_Format}
		for k in Kind {
			a: App
			w: plat.Window
			t: plat.Text
			d, p := sc_open_dirty(&a, fmt.tprintf("tear-%v.txt", k), BODY)
			sc_hold()
			moved := true
			theirs := BODY
			switch k {
			case .Merged:
				theirs = "THEIRS, seen by the old window\n"
				moved = sc_rewrite(p, theirs, d.disk_stamp)
				doc_merge_disk_change(d, plat.file_stamp(p), &t)
				moved = moved && d.disk_changed
			case .Poll_Window:
				theirs = "THEIRS, inside the poll window\n"
				moved = sc_rewrite(p, theirs, d.disk_stamp)
			case .No_Change, .Old_Format:
			}
			hp := sc_path(fmt.tprintf("handover-%v", k))
			handed := handover_write(d, hp)
			if k == .Old_Format {
				// What an older build writes: format 1, no disk line.
				hb := fmt.tprintf("newtpad-handover 1\n%d 0 %d %d 0 1 %s\n%s", int(d.enc), int(d.eol), d.cursor, d.path, BODY + "EDIT")
				plat.file_write_atomic(hp, transmute([]u8)hb)
			}
			h, hok := handover_read(hp)
			nd := new(Document)
			if hok {doc_from_handover(nd, &h)}
			// The old window's tab is gone (the tear-off closed it).
			app_close(&a, sc_slot(&a, p))
			app_add(&a, nd)
			arrived_dirty := nd.modified
			r := save_request(&a, nd, nd.path, &w)
			disk := sc_disk(p)
			ok: bool
			switch k {
			case .Merged, .Poll_Window, .Old_Format:
				ok = r == .Asked && sc_head_kind(&a) == .Save_Changed && disk == theirs
			case .No_Change:
				ok = r == .Saved && !question_active(&a) && disk == BODY + "EDIT"
			}
			sc_chk(&bad, moved && handed && hok && arrived_dirty && ok, fmt.tprintf("R1 torn off, %-11v: %v, head %v, disk %q (carried stamp ok %v, disk_changed %v, witness %v)", k, r, sc_head_kind(&a), disk, nd.disk_stamp.ok, nd.disk_changed, nd.disk_hash_ok))
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// No memory for its text in the new window: that window says where the text is.
			a: App
			app_new_scratch(&a)
			h := Handover{path = "C:\\x\\torn.txt", content = transmute([]u8)strings.clone("the text of the tab"), modified = true}
			nd := new(Document)
			none := mem.nil_allocator()
			kept: bool
			{
				context.allocator = none
				kept = doc_from_handover(nd, &h)
			}
			app_activate(&a, app_add(&a, nd))
			empty := nd.pt.length == 0
			handover_arrived(&a, sc_path("no-such-handover"), nd, &h, true)
			sc_chk(&bad, h.no_room && empty && a.notice_id == .Recovered_Stuck && strings.contains(a.notice, "Recovered folder") && a.notice_n_acts == 1, fmt.tprintf("a torn-off tab without memory (kept %v): %q", kept, a.notice))
			app_destroy(&a)
		}
		return
	}

	// --- review round 1, fix 2: a restored tab whose file was gone at exit -----------
	// The real session_save / session_restore in the scratch store.
	@(private = "file")
	sc_session_part :: proc() -> (bad: int) {
		fmt.println("-- R2: a restored dirty tab whose file was gone when the session was written --")
		for recreated in ([]bool{true, false}) {
			p := sc_path("restore-gone.txt" if !recreated else "restore-back.txt")
			plat.file_delete(p)
			{
				// A dirty tab whose file is gone and whose stamp is not ok (it was
				// restored that way, or built from content): what session_save records
				// as mtime 0.
				wa: App
				wa.settings = settings_default()
				d := new(Document)
				doc_from_content_into(d, transmute([]u8)strings.clone("OURS\n"), p, .UTF8)
				app_add(&wa, d)
				sc_chk(&bad, !d.disk_stamp.ok && session_save(&wa), "R2 fixture: the session saved a dirty tab with no stamp")
				app_destroy(&wa)
			}
			if recreated {plat.file_write_atomic(p, transmute([]u8)string("THEIRS, made while Newtpad was closed\n"))}
			r: App
			r.settings = settings_default()
			restored := session_restore(&r)
			s := sc_slot(&r, p)
			if !restored || s < 0 {
				sc_chk(&bad, false, fmt.tprintf("R2 the restore brought the tab back (%v, slot %d)", restored, s))
				app_destroy(&r)
				continue
			}
			d := r.docs[s]
			w: plat.Window
			t: plat.Text
			sc_hold()
			// What the watcher does with it, by the procedures it runs.
			now, wchanged := watch_poll(p, d.disk_stamp)
			stamp_ok := d.disk_stamp.ok
			if wchanged && now.ok {doc_merge_disk_change(d, now, &t)}
			rq := save_request(&r, d, d.path, &w)
			disk := sc_disk(p)
			if recreated {
				sc_chk(&bad, !stamp_ok && wchanged && d.disk_changed && rq == .Asked && sc_head_kind(&r) == .Save_Changed && disk == "THEIRS, made while Newtpad was closed\n", fmt.tprintf("R2 the file was recreated while closed: stamp ok %v, the watcher reports it %v, disk_changed %v, save %v, disk %q", stamp_ok, wchanged, d.disk_changed, rq, disk))
			} else {
				sc_chk(&bad, !stamp_ok && !wchanged && rq == .Saved && !question_active(&r) && disk == "OURS\n", fmt.tprintf("R2 the file is still gone: the watcher says nothing (%v), save %v with no question, disk %q", wchanged, rq, disk))
			}
			question_drop_all(&r)
			app_destroy(&r)
		}
		{
			// The bare stage case the review listed: stamp not ok, file now exists.
			a: App
			w: plat.Window
			p := sc_path("notok-exists.txt")
			plat.file_write_atomic(p, transmute([]u8)string(BODY))
			app_new_scratch(&a)
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone("OURS\n"), p, .UTF8)
			app_add(&a, d)
			sc_hold()
			r := save_request(&a, d, d.path, &w)
			sc_chk(&bad, !d.disk_stamp.ok && r == .Asked && sc_disk(p) == BODY, fmt.tprintf("R2 stamp not ok, the file exists: %v, disk %q", r, sc_disk(p)))
			question_drop_all(&a)
			app_destroy(&a)
		}
		empty: App
		app_new_scratch(&empty)
		session_save(&empty)
		app_destroy(&empty)
		return
	}

	// --- review round 1, fix 3: a file that exists but cannot be stat'd -------------
	// Through plat.stamp_fail_path (a NEWTPAD_TESTS hook in file_stamp_why): no
	// ACL fixture makes GetFileAttributesExW fail reliably without elevation.
	@(private = "file")
	sc_unreadable_part :: proc() -> (bad: int) {
		fmt.println("-- R3: the file exists but cannot be stat'd --")
		defer plat.stamp_fail_path, plat.identity_fail_path = "", ""
		Kind :: enum {Save_Over, Readable_Again, Not_Found, Damaged}
		for k in Kind {
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, fmt.tprintf("unreadable-%v.txt", k), BODY)
			if k == .Damaged {d.src_damaged = true}
			sc_hold(.Confirm_Question)
			plat.stamp_fail_path = p
			plat.stamp_fail_class = .Not_Found if k == .Not_Found else .Other
			plat.identity_fail_path, plat.identity_fail_class = p, plat.stamp_fail_class // nor through a handle
			_, why := plat.file_stamp_why(p)
			r := save_request(&a, d, d.path, &w)
			k1 := sc_head_kind(&a)
			switch k {
			case .Save_Over:
				sc_answer(&a, .Other, &w)
				disk := sc_disk(p)
				sc_chk(&bad, why == .Other && r == .Asked && k1 == .Save_Changed && disk == BODY + "EDIT" && a.question.asked == 1 && !question_active(&a), fmt.tprintf("R3 unreadable: %v (%v); Save over it writes once (disk %q, %d question(s))", r, k1, disk, a.question.asked))
			case .Readable_Again:
				// Readable again, and different, before the answer: a new question.
				plat.stamp_fail_path, plat.identity_fail_path = "", ""
				moved := sc_rewrite(p, "THEIRS, readable now\n", d.disk_stamp)
				sc_answer(&a, .Other, &w)
				disk := sc_disk(p)
				sc_chk(&bad, moved && r == .Asked && sc_head_kind(&a) == .Save_Changed && disk == "THEIRS, readable now\n" && a.question.asked == 2, fmt.tprintf("R3 unreadable, then readable and different under the question: asked again (%v), disk %q", sc_head_kind(&a), disk))
			case .Not_Found:
				disk := sc_disk(p)
				sc_chk(&bad, why == .Not_Found && r == .Saved && !question_active(&a) && disk == BODY + "EDIT", fmt.tprintf("R3 not found: %v with no question, disk %q", r, disk))
			case .Damaged:
				sc_answer(&a, .Other, &w)
				disk := sc_disk(p)
				sc_chk(&bad, r == .Asked && k1 == .Save_Damaged && disk == BODY + "EDIT" && a.question.asked == 1, fmt.tprintf("R3 damaged and unreadable: Save over it writes with %d question(s), disk %q", a.question.asked, disk))
			}
			plat.stamp_fail_path, plat.identity_fail_path = "", ""
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- review round 1: the close prompt's Save on a changed file -------------------
	@(private = "file")
	sc_close_part :: proc() -> (bad: int) {
		fmt.println("-- R4: Close -> Save on a file that changed on disk --")
		for over in ([]bool{true, false}) {
			a: App
			w: plat.Window
			d, p := sc_open_dirty(&a, fmt.tprintf("close-%v.txt", over), BODY)
			sc_hold(.Confirm_Question) // Save_Changed shows inside the close answer's pump
			moved := sc_rewrite(p, "THEIRS\n", d.disk_stamp)
			request_close_tab(&a, sc_slot(&a, p), &w)
			k1 := sc_head_kind(&a)
			sc_answer(&a, .Primary, &w) // Save
			k2 := sc_head_kind(&a)
			sc_answer(&a, .Other if over else .Cancel, &w)
			s := sc_slot(&a, p)
			disk := sc_disk(p)
			if over {
				sc_chk(&bad, moved && k1 == .Close_Tab && k2 == .Save_Changed && s < 0 && disk == BODY + "EDIT", fmt.tprintf("R4 Save, then Save over it: written %q and the tab closed (%v)", disk, s < 0))
			} else {
				sc_chk(&bad, moved && k1 == .Close_Tab && k2 == .Save_Changed && s >= 0 && a.docs[s].modified && disk == "THEIRS\n", fmt.tprintf("R4 Save, then Cancel: the tab stays open and modified (%v), disk %q", s >= 0, disk))
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- the witness agrees with itself across an unedited round trip ---------------
	// The open hashes the raw file (BOM and all), the save hashes what it hands the
	// temp file. For an unedited save they must be the same bytes and the same
	// hash, in every encoding, or every save of a file in that encoding would ask
	// after any touch.
	@(private = "file")
	sc_roundtrip_part :: proc() -> (bad: int) {
		fmt.println("-- the witness: an unedited open/save round trip, per encoding --")
		Rt :: struct {
			name: string,
			raw:  string,
			enc:  base.Encoding,
		}
		cases := []Rt {
			{"utf8.txt", "caf\u00e9 one\ntwo\n", .UTF8},
			{"utf8bom.txt", "\xef\xbb\xbfcaf\u00e9 one\ntwo\n", .UTF8},
			{"cp1252.txt", "caf\xe9 one\ntwo \x93q\x94\n", .CP1252},
			{"utf16le.txt", "\xff\xfeh\x00i\x00\n\x00", .UTF16LE},
			{"utf16be.txt", "\xfe\xff\x00h\x00i\x00\n", .UTF16BE},
			{"empty.txt", "", .UTF8},
		}
		for c in cases {
			a: App
			w: plat.Window
			p := sc_path(fmt.tprintf("rt-%s", c.name))
			plat.file_write_atomic(p, transmute([]u8)c.raw)
			app_new_scratch(&a)
			app_open_path(&a, p)
			s := sc_slot(&a, p)
			if s < 0 {
				sc_chk(&bad, false, fmt.tprintf("round trip %s: could not open", c.name))
				app_destroy(&a)
				continue
			}
			d := a.docs[s]
			open_ok := d.disk_hash_ok && d.disk_hash == base.disk_hash_bytes(transmute([]u8)c.raw) && d.disk_hash_size == i64(len(c.raw))
			h0 := d.disk_hash
			sc_hold()
			r := save_request(&a, d, d.path, &w)
			after := sc_disk(p)
			same := after == c.raw && d.disk_hash_ok && d.disk_hash == h0 && d.disk_hash_size == i64(len(c.raw))
			// And so a new mtime over those bytes saves without a question.
			moved := sc_rewrite(p, c.raw, d.disk_stamp)
			r2 := save_request(&a, d, d.path, &w)
			sc_chk(&bad, d.enc == c.enc && open_ok && r == .Saved && same && moved && r2 == .Saved && !question_active(&a), fmt.tprintf("round trip %-12s (%v): open witness %v, saved bytes identical with the same hash %v, a touch then saves silently %v", c.name, d.enc, open_ok, same, r2 == .Saved))
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}
}
