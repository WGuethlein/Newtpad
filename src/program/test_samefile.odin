#+build-project-name !product
// Layer: program -- `samefiletest`: a Save As onto
// the tab's own file under another spelling is the same file, by FILE IDENTITY,
// at every place that used to compare strings: the changed-on-disk stage, the
// damaged-original stage, and doc_save_err's pin settle.
//
// Real files in the scratch session's folder, a real rewrite by "another
// program" between the open and the save, and real aliases: \\?\, `..`, \\.\, a
// hard link, the 8.3 name. Every case asserts the bytes on disk, not only the
// return value. The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	sf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	sf_skips: int

	@(private = "file")
	sf_written: string // the last path a save wrote

	@(private = "file")
	sf_skip :: proc(label: string) {
		sf_skips += 1
		fmt.printfln("  skip %s", label)
	}

	@(private = "file")
	sf_dirname :: proc() -> string {
		root, _ := session_dir()
		dir := strings.concatenate({root, "\\samefile-fixtures"}, context.temp_allocator)
		plat.dir_create(dir)
		return dir
	}

	@(private = "file")
	sf_path :: proc(name: string) -> string {
		return strings.concatenate({sf_dirname(), "\\", name}, context.temp_allocator)
	}

	@(private = "file")
	sf_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	sf_slot :: proc(a: ^App, path: string) -> int {
		for d, i in a.docs {if d != nil && d.path == path {return i}}
		return -1
	}

	// Another program rewrites `p` (an atomic save: a NEW file object at the
	// path, as another editor or `git checkout` makes), landing on an mtime that
	// differs from `avoid`'s -- or the case could never fail (savechangedtest's
	// sc_rewrite, the fixture trap). Returns whether the stamp moved.
	@(private = "file")
	sf_rewrite :: proc(p, body: string, avoid: plat.File_Stamp) -> bool {
		for _ in 0 ..< 500 {
			plat.file_write_atomic(p, transmute([]u8)body)
			if s := plat.file_stamp(p); s.ok && s.mtime != avoid.mtime {return true}
			time.sleep(2 * time.Millisecond)
		}
		return false
	}

	// An App with `body` in a file, open, and EDIT appended.
	@(private = "file")
	sf_open_dirty :: proc(a: ^App, name, body: string) -> (^Document, string) {
		p := sf_path(name)
		plat.file_delete(p)
		plat.file_write_atomic(p, transmute([]u8)body)
		app_new_scratch(a)
		if !app_open_path(a, p) {return nil, p}
		s := sf_slot(a, p)
		if s < 0 {return nil, p}
		d := a.docs[s]
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)string("EDIT"))
		return d, p
	}

	@(private = "file")
	sf_head_kind :: proc(a: ^App) -> Question_Kind {
		if q := question_head(a); q != nil {return q.kind}
		return .None
	}

	@(private = "file")
	sf_head_target :: proc(a: ^App) -> string {
		// A copy: the queue frees its own when the question is answered.
		if q := question_head(a); q != nil {return strings.clone(q.target, context.temp_allocator)}
		return ""
	}

	// The title of the question shown, as the user reads it.
	@(private = "file")
	sf_head_title :: proc(a: ^App) -> string {
		if q := question_head(a); q != nil {return question_view(a, q).title}
		return ""
	}

	@(private = "file")
	sf_hold :: proc(kinds: ..plat.Drive_Dialog_Kind) {
		plat.drive_dialog_clear()
		for k in kinds {plat.drive_dialog_queue(k, "hold", "")}
	}

	@(private = "file")
	sf_answer :: proc(a: ^App, ans: Question_Answer, w: ^plat.Window) {
		a.question.opened_at._nsec -= i64(time.Second)
		question_answer(a, ans)
		question_pump(a, w)
	}

	// The aliases of one absolute path.
	@(private = "file")
	Alias :: enum {Prefix, Dotdot, Device}

	@(private = "file")
	sf_alias :: proc(p: string, k: Alias) -> string {
		switch k {
		case .Prefix:
			return strings.concatenate({`\\?\`, p}, context.temp_allocator)
		case .Dotdot:
			dir := filepath.dir(p)
			return strings.concatenate({dir, `\..\`, filepath.base(dir), `\`, filepath.base(p)}, context.temp_allocator)
		case .Device:
			return strings.concatenate({`\\.\`, p}, context.temp_allocator)
		}
		return p
	}

	BODY_SF :: "theirs line one\ntheirs line two\n"
	THEIRS_SF :: "THEIRS, rewritten by another program\n"

	same_file_test :: proc() -> (bad: int, note: string) {
		sf_skips = 0
		fmt.println("samefiletest:")
		if !plat.drive_enable(fmt.tprintf("samefile-%d", plat.drive_pid()), true) {
			fmt.println("  FAIL drive_enable")
			return 1, ""
		}
		bad += sf_alias_part()
		bad += sf_link_part()
		bad += sf_quiet_part()
		bad += sf_opens_part()
		bad += sf_unknown_part()
		bad += sf_damaged_part()
		bad += sf_pin_part()
		plat.drive_dialog_clear()
		plat.identity_fail_path = ""
		// A skip is not a pass: a run that could not reach the 8.3 case or the
		// large file has not shown them, and "all ok" would say it had. It fails unless NEWTPAD_ALLOW_SKIPS=1, and then the last line says
		// how many it skipped.
		if sf_skips > 0 {
			if os.get_env("NEWTPAD_ALLOW_SKIPS", context.temp_allocator) == "1" {
				note = fmt.tprintf(" (%d skipped)", sf_skips)
			} else {
				fmt.printfln("  FAIL %d case(s) skipped; a skip is not a pass (NEWTPAD_ALLOW_SKIPS=1 accepts them)", sf_skips)
				bad += 1
			}
		} else {
			fmt.println("  0 case(s) skipped")
		}
		return
	}

	// --- 1-3: a rewritten file, saved As under \\?\, `..` and \\.\ ---------------
	@(private = "file")
	sf_alias_part :: proc() -> (bad: int) {
		fmt.println("-- 1-3: Save As the tab's own file under another spelling, after a rewrite --")
		for k in Alias {
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, fmt.tprintf("c1-%v.txt", k), BODY_SF)
			if d == nil {
				sf_chk(&bad, false, fmt.tprintf("%v: could not open the fixture", k))
				app_destroy(&a)
				continue
			}
			sf_hold()
			moved := sf_rewrite(p, THEIRS_SF, d.disk_stamp)
			alias := sf_alias(p, k)
			spelled_apart := !save_same_path(alias, p)
			r := save_request(&a, d, alias, &w)
			kind := sf_head_kind(&a)
			tgt := sf_head_target(&a)
			title := sf_head_title(&a)
			// Spelled out, not filepath.base(alias): that gives the whole `\\.\` path.
			want_title := fmt.tprintf("c1-%v.txt changed on disk", k)
			disk := sf_disk(p)
			n := 1 + int(k)
			sf_chk(&bad, moved && spelled_apart && r == .Asked && kind == .Save_Changed && tgt == alias && disk == THEIRS_SF && d.modified, fmt.tprintf("%d  Save As %q: %v, head %v, target carried %v, disk %q", n, alias, r, kind, tgt == alias, disk))
			sf_chk(&bad, title == want_title, fmt.tprintf("%d  the title names the picked spelling: %q", n, title))
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- 4, 5, 7: a hard link and the 8.3 name; Save over it writes the picked path
	@(private = "file")
	sf_link_part :: proc() -> (bad: int) {
		fmt.println("-- 4, 5, 7: a hard link, the 8.3 name, and Save over it --")
		{
			// 4. The rewrite comes first (it makes a new file object at the path), then
			// the link to that file: the link names the file the tab's path names now.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c4.txt", BODY_SF)
			link := sf_path("c4-hardlink.txt")
			plat.file_delete(link)
			sf_hold()
			moved := d != nil && sf_rewrite(p, THEIRS_SF, d.disk_stamp)
			linked := plat.file_hard_link_for_test(link, p)
			if d != nil && linked {
				by_string := save_same_path(link, p)
				by_identity := save_same_file(d, link)
				r := save_request(&a, d, link, &w)
				// The base name differs from the tab's here (in cases 1-3 it does not),
				// so this is the row that can tell the picked name from the tab's.
				title := sf_head_title(&a)
				sf_chk(&bad, title == "c4-hardlink.txt changed on disk", fmt.tprintf("4  the title names the picked link, not the tab: %q", title))
				disk, ldisk := sf_disk(p), sf_disk(link)
				sf_chk(&bad, moved && !by_string && by_identity == .Same && r == .Asked && sf_head_kind(&a) == .Save_Changed && disk == THEIRS_SF && ldisk == THEIRS_SF, fmt.tprintf("4  Save As a hard link: string compare says same %v, identity %v, %v, head %v, disk %q", by_string, by_identity, r, sf_head_kind(&a), disk))
			} else {
				sf_chk(&bad, false, fmt.tprintf("4  fixture: open %v, hard link made %v", d != nil, linked))
			}
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(link)
		}
		{
			// 5. The 8.3 name, when this volume makes them.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "case five with a long file name.txt", BODY_SF)
			if d == nil {
				sf_chk(&bad, false, "5  could not open the fixture")
			} else {
				sf_hold()
				moved := sf_rewrite(p, THEIRS_SF, d.disk_stamp)
				short, sok := plat.short_path_for_test(p)
				if !sok || save_same_path(short, p) {
					sf_skip(fmt.tprintf("5  (8.3 off on this volume: %q)", short))
				} else {
					r := save_request(&a, d, short, &w)
					title := sf_head_title(&a)
					sf_chk(&bad, title == fmt.tprintf("%s changed on disk", filepath.base(short)), fmt.tprintf("5  the title names the 8.3 name: %q", title))
					disk := sf_disk(p)
					sf_chk(&bad, moved && r == .Asked && sf_head_kind(&a) == .Save_Changed && disk == THEIRS_SF, fmt.tprintf("5  Save As the 8.3 name %q: %v, head %v, disk %q", short, r, sf_head_kind(&a), disk))
				}
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 7. Save over it writes the path the user picked, not doc.path. Through a
			// hard link the two are different names of one file, which stays one file: so
			// the save's own hook says WHICH of them was written.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c7.txt", BODY_SF)
			link := sf_path("c7-hardlink.txt")
			plat.file_delete(link)
			sf_hold()
			moved := d != nil && sf_rewrite(p, THEIRS_SF, d.disk_stamp)
			linked := plat.file_hard_link_for_test(link, p)
			if d != nil && linked {
				r := save_request(&a, d, link, &w)
				tgt := sf_head_target(&a)
				sf_written = ""
				save_commit_hook = proc(path: string) {sf_written = strings.clone(path, context.temp_allocator)}
				sf_answer(&a, .Other, &w)
				save_commit_hook = nil
				disk, ldisk := sf_disk(p), sf_disk(link)
				want := BODY_SF + "EDIT"
				sf_chk(&bad, moved && r == .Asked && tgt == link && sf_written == link && ldisk == want && disk == want && !d.modified && d.path == link && !question_active(&a), fmt.tprintf("7  Save over it: the question's target %q, written %q, its text %q, the other name's %q, the tab now shows %q", tgt, sf_written, ldisk, disk, d.path))
			} else {
				sf_chk(&bad, false, fmt.tprintf("7  fixture: open %v, hard link made %v", d != nil, linked))
			}
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(link)
		}
		return
	}

	// --- 6: not changed on disk: an alias saves with no question ------------------
	@(private = "file")
	sf_quiet_part :: proc() -> (bad: int) {
		fmt.println("-- 6: the file did not change: Save As an alias saves at once --")
		a: App
		w: plat.Window
		d, p := sf_open_dirty(&a, "c6.txt", BODY_SF)
		if d == nil {
			sf_chk(&bad, false, "6  could not open the fixture")
			app_destroy(&a)
			return
		}
		sf_hold()
		alias := sf_alias(p, .Dotdot)
		r := save_request(&a, d, alias, &w)
		disk := sf_disk(p)
		// D5: the tab shows the name the user picked.
		sf_chk(&bad, r == .Saved && !question_active(&a) && disk == BODY_SF + "EDIT" && !d.modified && d.path == alias, fmt.tprintf("6  unchanged, Save As %q: %v, no question %v, disk %q, the tab shows the picked name %v", alias, r, !question_active(&a), disk, d.path == alias))
		question_drop_all(&a)
		app_destroy(&a)
		return
	}

	// --- 8-10: the cost, in opens ------------------------------------------------
	@(private = "file")
	sf_opens_part :: proc() -> (bad: int) {
		fmt.println("-- 8-10: what the identity check costs, in opens --")
		{
			// 8. A new name: one open, which fails not-found. The save adds the one
			// stamp doc_save_err always takes after the commit.
			a: App
			w: plat.Window
			d, _ := sf_open_dirty(&a, "c8.txt", BODY_SF)
			fresh := sf_path("c8-new-name.txt")
			plat.file_delete(fresh)
			if d != nil {
				o0 := plat.stamp_id_opens
				own := save_same_file(d, fresh)
				o1 := plat.stamp_id_opens
				sf_hold()
				r := save_request(&a, d, fresh, &w)
				o2 := plat.stamp_id_opens
				sf_chk(&bad, own == .Different && o1 - o0 == 1 && r == .Saved && !question_active(&a) && o2 - o1 == 4 && sf_disk(fresh) == BODY_SF + "EDIT", fmt.tprintf("8  a new name: %v with %d open(s); the save %v with %d (identity 1, the version to replace 1, the last look 1, the stamp after the commit 1)", own, o1 - o0, r, o2 - o1))
			} else {
				sf_chk(&bad, false, "8  could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(fresh)
		}
		{
			// 9. Another existing file in the same folder: two opens, no question.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c9.txt", BODY_SF)
			other := sf_path("c9-other.txt")
			plat.file_write_atomic(other, transmute([]u8)string("another file, replaced on purpose\n"))
			if d != nil {
				sf_hold()
				moved := sf_rewrite(p, THEIRS_SF, d.disk_stamp) // so a wrongly run stage would ask
				o0 := plat.stamp_id_opens
				own := save_same_file(d, other)
				o1 := plat.stamp_id_opens
				r := save_request(&a, d, other, &w)
				sf_chk(&bad, moved && own == .Different && o1 - o0 == 2 && r == .Saved && !question_active(&a) && sf_disk(other) == BODY_SF + "EDIT" && sf_disk(p) == THEIRS_SF, fmt.tprintf("9  another existing file, same volume: %v with %d open(s), %v, theirs kept %v", own, o1 - o0, r, sf_disk(p) == THEIRS_SF))
			} else {
				sf_chk(&bad, false, "9  could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(other)
		}
		{
			// 9b. A target on ANOTHER volume than the tab's file: one open, because
			// the volumes already differ. The tab's stamp is given another volume
			// number, so the case runs on a machine with one volume too.
			a: App
			d, _ := sf_open_dirty(&a, "c9b.txt", BODY_SF)
			far := sf_path("c9b-far.txt")
			plat.file_write_atomic(far, transmute([]u8)string("far\n"))
			fs := plat.file_stamp_id(far)
			if d != nil && fs.ok && plat.file_stamp_has_id(d.disk_stamp) && fs.vol == d.disk_stamp.vol {
				d.disk_stamp.vol = ~d.disk_stamp.vol
				o0 := plat.stamp_id_opens
				own := save_same_file(d, far)
				o1 := plat.stamp_id_opens
				sf_chk(&bad, own == .Different && o1 - o0 == 1, fmt.tprintf("9b another volume: %v with %d open(s)", own, o1 - o0))
			} else {
				sf_chk(&bad, false, "9b could not open the fixture, or its stamp has no identity")
			}
			app_destroy(&a)
			plat.file_delete(far)
		}
		{
			// 9c. The same with a real second volume, when the exe's folder is on
			// one. Not a skip when it is not: 9b has shown the rule.
			a: App
			d, _ := sf_open_dirty(&a, "c9c.txt", BODY_SF)
			exe_dir := filepath.dir(os.args[0])
			far := strings.concatenate({exe_dir, fmt.tprintf("\\samefile-vol-%d.txt", os.get_pid())}, context.temp_allocator)
			plat.file_write_atomic(far, transmute([]u8)string("far\n"))
			fs := plat.file_stamp_id(far)
			if d == nil || !fs.ok || !plat.file_stamp_has_id(d.disk_stamp) || fs.vol == d.disk_stamp.vol {
				fmt.printfln("  --   9c not run: the exe's folder %q is on the scratch folder's volume, or cannot be written", exe_dir)
			} else {
				o0 := plat.stamp_id_opens
				own := save_same_file(d, far)
				o1 := plat.stamp_id_opens
				sf_chk(&bad, own == .Different && o1 - o0 == 1, fmt.tprintf("9c a real second volume: %v with %d open(s)", own, o1 - o0))
			}
			app_destroy(&a)
			plat.file_delete(far)
		}
		{
			// 10. The tab's own spelling: no open for the identity check.
			a: App
			d, p := sf_open_dirty(&a, "c10.txt", BODY_SF)
			if d != nil {
				o0 := plat.stamp_id_opens
				own := save_same_file(d, d.path)
				own2 := save_same_file(d, strings.to_upper(p, context.temp_allocator))
				o1 := plat.stamp_id_opens
				sf_chk(&bad, own == .Same && own2 == .Same && o1 == o0, fmt.tprintf("10 the tab's own spelling (and its case): %v / %v with %d open(s)", own, own2, o1 - o0))
			} else {
				sf_chk(&bad, false, "10 could not open the fixture")
			}
			app_destroy(&a)
		}
		return
	}

	// --- 11, 12: identity unknown is the safe case: the stage runs and asks ------
	@(private = "file")
	sf_unknown_part :: proc() -> (bad: int) {
		fmt.println("-- 11, 12: identity cannot be read --")
		defer plat.identity_fail_path = ""
		{
			// 11. The target's identity cannot be read.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c11.txt", BODY_SF)
			if d != nil {
				sf_hold()
				moved := sf_rewrite(p, THEIRS_SF, d.disk_stamp)
				alias := sf_alias(p, .Dotdot)
				plat.identity_fail_path = alias
				plat.identity_fail_class = .Other
				own := save_same_file(d, alias)
				r := save_request(&a, d, alias, &w)
				plat.identity_fail_path = ""
				disk := sf_disk(p)
				sf_chk(&bad, moved && own == .Unknown && r == .Asked && sf_head_kind(&a) == .Save_Changed && disk == THEIRS_SF, fmt.tprintf("11 the target's identity unreadable: %v, %v, head %v, disk %q", own, r, sf_head_kind(&a), disk))
			} else {
				sf_chk(&bad, false, "11 could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 12. The tab's stamp has no ID and its own file's identity cannot be read.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c12.txt", BODY_SF)
			if d != nil {
				sf_hold()
				moved := sf_rewrite(p, THEIRS_SF, d.disk_stamp)
				d.disk_stamp.vol = 0
				d.disk_stamp.id = {}
				alias := sf_alias(p, .Dotdot)
				plat.identity_fail_path = p
				plat.identity_fail_class = .Other
				own := save_same_file(d, alias)
				r := save_request(&a, d, alias, &w)
				plat.identity_fail_path = ""
				disk := sf_disk(p)
				sf_chk(&bad, moved && own == .Unknown && r == .Asked && sf_head_kind(&a) == .Save_Changed && disk == THEIRS_SF, fmt.tprintf("12 no ID in the tab's stamp, its file's identity unreadable: %v, %v, head %v, disk %q", own, r, sf_head_kind(&a), disk))
			} else {
				sf_chk(&bad, false, "12 could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		return
	}

	// --- 13: the damaged-original stage -------------------------------------------
	@(private = "file")
	sf_damaged_part :: proc() -> (bad: int) {
		fmt.println("-- 13: a damaged original, saved As under another spelling --")
		defer plat.identity_fail_path = ""
		{
			// 13. src_damaged set by hand (savechangedtest does the same).
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c13.txt", BODY_SF)
			if d != nil {
				d.src_damaged = true
				sf_hold()
				alias := sf_alias(p, .Prefix)
				r := save_request(&a, d, alias, &w)
				title := sf_head_title(&a)
				sf_chk(&bad, title == "c13.txt changed on disk", fmt.tprintf("13 the damaged question's title names the picked spelling: %q", title))
				disk := sf_disk(p)
				sf_chk(&bad, r == .Asked && sf_head_kind(&a) == .Save_Damaged && sf_head_target(&a) == alias && disk == BODY_SF, fmt.tprintf("13 damaged, Save As %q: %v, head %v, target carried %v, disk %q", alias, r, sf_head_kind(&a), sf_head_target(&a) == alias, disk))
			} else {
				sf_chk(&bad, false, "13 could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
		}
		{
			// 13b. Damaged, and the target is ANOTHER existing file whose identity
			// cannot be read (Unknown, so the stage asks). "Save over it" agrees to
			// overwrite the file the save writes -- the picked one -- so the
			// changed-on-disk stage does not ask a second question about it.
			a: App
			w: plat.Window
			d, p := sf_open_dirty(&a, "c13b.txt", BODY_SF)
			other := sf_path("c13b-other.txt")
			plat.file_write_atomic(other, transmute([]u8)string("another file\n"))
			if d != nil {
				d.src_damaged = true
				sf_hold(.Confirm_Question)
				plat.identity_fail_path = other
				plat.identity_fail_class = .Other
				r := save_request(&a, d, other, &w)
				k1 := sf_head_kind(&a)
				title := sf_head_title(&a)
				sf_chk(&bad, title == "c13b-other.txt changed on disk", fmt.tprintf("13b the title names the other file, not the tab: %q", title))
				sf_answer(&a, .Other, &w)
				plat.identity_fail_path = ""
				odisk, disk := sf_disk(other), sf_disk(p)
				sf_chk(&bad, r == .Asked && k1 == .Save_Damaged && a.question.asked == 1 && odisk == BODY_SF + "EDIT" && disk == BODY_SF && !question_active(&a), fmt.tprintf("13b damaged, unknown target, Save over it: %d question(s), the picked file %q, the tab's old file %q", a.question.asked, odisk, disk))
			} else {
				sf_chk(&bad, false, "13b could not open the fixture")
			}
			question_drop_all(&a)
			app_destroy(&a)
			plat.file_delete(other)
		}
		return
	}

	// --- 14: a file-source document with history, saved As an alias -------------
	@(private = "file")
	sf_pin_part :: proc() -> (bad: int) {
		fmt.println("-- 14: a file-source document with history, Save As an alias, then Undo --")
		p := sf_path("c14-large.txt")
		plat.file_delete(p)
		line := "0123456789 a large file line, for the file source path of the buffer\n"
		body := make([dynamic]u8, 0, plat.FILE_SOURCE_THRESHOLD + 4096)
		defer delete(body)
		for len(body) < plat.FILE_SOURCE_THRESHOLD + 1024 {append(&body, ..transmute([]u8)line)}
		if !plat.file_write_atomic(p, body[:]) {
			sf_chk(&bad, false, "14 could not write the fixture")
			return
		}
		defer plat.file_delete(p)
		a: App
		w: plat.Window
		app_new_scratch(&a)
		s := -1
		if app_open_path(&a, p) {s = sf_slot(&a, p)}
		if s < 0 || a.docs[s].fsrc == nil {
			sf_skip(fmt.tprintf("14 (the fixture did not open as a file source: slot %d)", s))
			app_destroy(&a)
			return
		}
		d := a.docs[s]
		d.cursor = 0
		d.anchor = 0
		doc_insert_text(d, transmute([]u8)string("EDIT "))
		// No frame ran, so nothing has started the pin: only the save can.
		st0, _, _, _ := plat.file_source_pin_poll(d.fsrc)
		alias := sf_alias(p, .Dotdot)
		sf_hold()
		r := save_request(&a, d, alias, &w)
		pinned := plat.file_source_pinned(d.fsrc)
		// Past the source's idle close: the save's own stream read left its handle
		// open, and through that handle the replaced file is still readable. The
		// undo must reopen by ID, as it would a moment later in real use.
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 250) * time.Millisecond)
		doc_undo(d)
		got := base.pt_collect(&d.pt, context.temp_allocator)
		fault := base.pt_faulted(&d.pt)
		same := len(got) == len(body) && string(got) == string(body[:])
		sf_chk(&bad, st0 == .None && r == .Saved && pinned && !fault && same, fmt.tprintf("14 pin before save %v, %v, pinned by the save %v, undo reads a refused range %v, undo gives the original back %v", st0, r, pinned, fault, same))
		question_drop_all(&a)
		app_destroy(&a)
		return
	}
}
