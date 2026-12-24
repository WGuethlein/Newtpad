#+build-project-name !product
// Layer: program -- `saveopentest` (save and open paths, spec
// the project notes): a save reaches the real file behind a link
// and every name of it, a refusal gives its true reason, and nothing that cannot be
// read whole is shown as if it were.
//
// Real links, permissions, locks and files in the scratch session's folder; the
// second volume is the exe's own folder. What a person's machine cannot be made to do
// (a full disk, ReplaceFileW's 1175 to 1177, a crash in the middle of a write) is a
// fault at one named step. Every row compares bytes on disk. The dispatch arm is in
// test_modes.odin.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	so_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	so_root: string

	// A folder of this run, made when it is not there.
	so_dir :: proc(name: string) -> string {
		d := strings.concatenate({so_root, "\\", name}, context.temp_allocator)
		plat.dir_create(d)
		return d
	}

	so_join :: proc(dir, name: string) -> string {return strings.concatenate({dir, "\\", name}, context.temp_allocator)}

	so_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	so_write :: proc(p, body: string) {
		plat.file_delete(p)
		_ = os.write_entire_file(p, transmute([]u8)body)
	}

	so_names :: proc(dir: string) -> string {
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		return strings.join(names, " ", context.temp_allocator)
	}

	so_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	so_type :: proc(d: ^Document, s: string) {
		d.cursor = d.pt.length
		d.anchor = d.cursor
		doc_insert_text(d, transmute([]u8)s)
	}

	// The tab for `p`, opened the way every open does it, with `add` typed at its end.
	so_open :: proc(a: ^App, p: string, add := "") -> ^Document {
		a.settings.restore_session = true
		if app_live_count(a) == 0 {app_new_scratch(a)}
		if !app_open_path(a, p) {return nil}
		d := app_active(a)
		if add != "" {so_type(d, add)}
		return d
	}

	so_kind :: proc(a: ^App) -> Question_Kind {
		if q := question_head(a); q != nil {return q.kind}
		return .None
	}

	so_answer :: proc(a: ^App, ans: Question_Answer, w: ^plat.Window) {
		a.question.opened_at._nsec -= i64(time.Second)
		question_answer(a, ans)
		question_pump(a, w)
	}

	// The watcher's own question about the tab, asked the way its worker asks it.
	@(private = "file")
	so_seen_changed :: proc(d: ^Document) -> bool {
		_, changed := watch_poll(d.path, watch_stamp_of(d))
		return changed
	}

	save_open_test :: proc() -> int {
		bad := 0
		fmt.println("saveopentest:")
		root, _ := session_dir()
		so_root = fmt.aprintf("%s\\saveopen-%d", root, os.get_pid())
		plat.dir_create(so_root)
		// A store of its own: the rows say exactly what is in the Recovered folder, and a
		// sweep gives every mode the same store.
		home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		os.set_env("NEWTPAD_SESSION_DIR", so_join(so_root, "store"))
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		junction := so_junction_make()
		so_crash_part(&bad)
		if !plat.drive_enable(fmt.tprintf("saveopen-%d", plat.drive_pid()), true) {
			fmt.println("  FAIL drive_enable")
			return 1
		}
		so_link_part(&bad, junction)
		so_names_part(&bad)
		so_save_as_large_part(&bad)
		so_refusing_folder_part(&bad)
		so_in_place_fails_part(&bad)
		so_whole_part(&bad)
		so_lost_row(&bad)
		so_memory_row(&bad)
		so_reason_part(&bad)
		so_commit_part(&bad)
		so_unreadable_part(&bad)
		so_open_memory_row(&bad)
		so_unreadable_large_part(&bad)
		so_open_says_part(&bad)
		so_queue_part(&bad)
		so_same_size_part(&bad)
		plat.drive_dialog_clear()
		return bad
	}

	// --- 1. a save through a link (F1) ---------------------------------------------

	// A folder and a junction to it. Before drive_enable, which refuses children.
	@(private = "file")
	so_junction_make :: proc() -> string {
		real, junc := so_dir("junction-real"), so_join(so_root, "junction")
		if ex, _ := plat.path_exists(junc); ex {return junc}
		mk := fmt.tprintf("New-Item -ItemType Junction -Path '%s' -Target '%s' | Out-Null", junc, real)
		plat.process_run_wait("C:\\Windows\\System32\\WindowsPowerShell\\v1.0\\powershell.exe", {"-NoProfile", "-NonInteractive", "-Command", mk}, 30_000)
		return junc
	}

	// Open `link`, type, save, type again, save again: the text is in `real`, `link`
	// is still a link, the tab has the path that was opened, and the watcher sees
	// nothing new after each save.
	@(private = "file")
	so_link_row :: proc(bad: ^int, label, link, real, body: string) {
		a: App
		w: plat.Window
		d := so_open(&a, link, "ONE\n")
		if d == nil {so_chk(bad, false, fmt.tprintf("%s: could not open the link", label));return}
		defer app_destroy(&a)
		r1 := save_request(&a, d, link, &w)
		disk1 := so_disk(real)
		seen1 := so_seen_changed(d)
		so_type(d, "TWO\n")
		r2 := save_request(&a, d, link, &w)
		disk2 := so_disk(real)
		is_link := plat.path_is_link_for_test(link)
		ok := r1 == .Saved && r2 == .Saved && !question_active(&a) && is_link && disk1 == strings.concatenate({body, "ONE\n"}, context.temp_allocator) && disk2 == strings.concatenate({body, "ONE\nTWO\n"}, context.temp_allocator)
		so_chk(bad, ok, fmt.tprintf("%s: %v, %v; still a link %v; the real file %q, then %q", label, r1, r2, is_link, disk1, disk2))
		so_chk(bad, d.path == link && !seen1 && !so_seen_changed(d) && !d.modified && plat.file_stamp_same(d.disk_stamp, plat.file_stamp_id(real)), fmt.tprintf("%s: the tab keeps %q; the watcher sees a change after the saves %v, %v", label, filepath.base(d.path), seen1, so_seen_changed(d)))
	}

	@(private = "file")
	so_link_part :: proc(bad: ^int, junction: string) {
		fmt.println("-- 1. a save through a link writes the real file --")
		real, links := so_dir("real"), so_dir("links")
		BODY :: "settings = old\n"
		if !plat.symlink_for_test(so_join(links, "probe"), "x") {
			so_chk(bad, false, fmt.tprintf("a symbolic link can be made here (Windows error %d; Developer Mode is needed)", plat.last_error()))
			return
		}
		{
			r, l := so_join(real, "abs.txt"), so_join(links, "abs.txt")
			so_write(r, BODY)
			plat.symlink_for_test(l, r)
			so_link_row(bad, "1a absolute", l, r, BODY)
			so_chk(bad, !strings.contains(so_names(real), "newtpad~") && !strings.contains(so_names(links), "newtpad~"), "1a no temp file is left in either folder")
		}
		{
			r, l, l2 := so_join(real, "rel.txt"), so_join(links, "rel.txt"), so_join(links, "chain.txt")
			so_write(r, BODY)
			plat.symlink_for_test(l, "..\\real\\rel.txt")
			plat.symlink_for_test(l2, "rel.txt")
			so_link_row(bad, "1b a chain with relative targets", l2, r, BODY)
			so_chk(bad, plat.path_is_link_for_test(l), "1b the link in the middle is still a link")
		}
		{
			// Another volume: the exe's folder.
			far_dir := so_join(filepath.dir(plat.exe_path()), fmt.tprintf("saveopen-%d", os.get_pid()))
			plat.dir_create(far_dir)
			r, l := so_join(far_dir, "far.txt"), so_join(links, "far.txt")
			so_write(r, BODY)
			plat.symlink_for_test(l, r)
			two := plat.file_stamp_id(r).vol != plat.file_stamp_id(links).vol
			so_chk(bad, two, "1c the exe's folder is on another volume than the session's (or this row shows nothing)")
			so_link_row(bad, "1c on another volume", l, r, BODY)
			plat.file_delete(r)
			plat.dir_remove(far_dir)
		}
		{
			// The real file's own path is over 260 characters.
			deep := so_dir("deep")
			for _ in 0 ..< 3 {
				deep = so_join(deep, strings.repeat("d", 80, context.temp_allocator))
				plat.dir_create(deep)
			}
			r, l := so_join(deep, "long.txt"), so_join(links, "long.txt")
			plat.file_delete(r)
			plat.file_write_atomic(r, transmute([]u8)string(BODY))
			plat.symlink_for_test(l, r)
			so_link_row(bad, fmt.tprintf("1d a real path of %d characters", len(r)), l, r, BODY)
		}
		so_link_gone(bad, real, links)
		so_link_moved(bad, real, links)
		so_link_large(bad, real, links)
		so_link_restart(bad, real, links)
		{
			// Save As onto a link that is not the tab's file, and Newtpad's own writes.
			r, l := so_join(real, "as.txt"), so_join(links, "as.txt")
			so_write(r, BODY)
			plat.symlink_for_test(l, r)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			a.settings.restore_session = true
			app_new_scratch(&a)
			d := app_active(&a)
			so_type(d, "new text")
			res := save_request(&a, d, l, &w)
			so_chk(bad, res == .Saved && plat.path_is_link_for_test(l) && so_disk(r) == "new text", fmt.tprintf("1i Save As onto a link: %v, still a link %v, the real file %q", res, plat.path_is_link_for_test(l), so_disk(r)))
			wrote := plat.file_write_atomic(l, transmute([]u8)string("setting = new\n"))
			so_chk(bad, wrote && plat.path_is_link_for_test(l) && so_disk(r) == "setting = new\n", fmt.tprintf("1i Newtpad's own atomic write: still a link %v, the real file %q", plat.path_is_link_for_test(l), so_disk(r)))
		}
		{
			// A file in a linked folder is not a link.
			in_junc, in_real := so_join(junction, "in.txt"), so_join(so_dir("junction-real"), "in.txt")
			so_write(in_real, BODY)
			made := plat.path_is_link_for_test(junction)
			a: App
			w: plat.Window
			d := so_open(&a, in_junc, "ONE\n")
			defer app_destroy(&a)
			res := save_request(&a, d, in_junc, &w) if d != nil else .Failed
			so_chk(bad, made && res == .Saved && so_disk(in_real) == BODY + "ONE\n" && plat.path_is_link_for_test(junction) && !plat.path_is_link_for_test(in_real), fmt.tprintf("1j a file in a linked folder: %v, %q, the folder is still linked %v", res, so_disk(in_real), plat.path_is_link_for_test(junction)))
		}
	}

	@(private = "file")
	so_link_gone :: proc(bad: ^int, real, links: string) {
		{
			r, l := so_join(real, "gone.txt"), so_join(links, "gone.txt")
			so_write(r, "text\n")
			plat.symlink_for_test(l, r)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, l, "MORE\n")
			plat.file_delete(r)
			res := save_request(&a, d, l, &w)
			so_chk(bad, res == .Saved && !question_active(&a) && plat.path_is_link_for_test(l) && so_disk(r) == "text\nMORE\n", fmt.tprintf("1e the real file was deleted: %v, still a link %v, the real file is back %q", res, plat.path_is_link_for_test(l), so_disk(r)))
		}
		{
			sub := so_dir("real-sub")
			r, l := so_join(sub, "x.txt"), so_join(links, "nofolder.txt")
			so_write(r, "text\n")
			plat.symlink_for_test(l, r)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, l, "MORE\n")
			plat.file_delete(r)
			plat.dir_remove(sub)
			res := save_request(&a, d, l, &w)
			so_chk(bad, res == .Failed && d.modified && plat.path_is_link_for_test(l) && strings.contains(a.notice, "nofolder.txt") && strings.contains(a.notice, "is not there"), fmt.tprintf("1e the real file's folder is gone: %v, unsaved %v, still a link %v, said: %q", res, d.modified, plat.path_is_link_for_test(l), a.notice))
		}
	}

	// The link names another file by the time of the save: one more file that is not
	// the one that was read, so the save asks, also when size and time are equal.
	@(private = "file")
	so_link_moved :: proc(bad: ^int, real, links: string) {
		for same_look in ([]bool{false, true}) {
			r1, r2, l := so_join(real, "one.txt"), so_join(real, "two.txt"), so_join(links, "moved.txt")
			so_write(r1, "AAAA\n")
			so_write(r2, "BBBB\n" if same_look else "the other file\n")
			theirs := so_disk(r2)
			if same_look {plat.file_time_copy_for_test(r2, r1)}
			plat.file_delete(l)
			plat.symlink_for_test(l, r1)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, l, "MINE\n")
			plat.file_delete(l)
			plat.symlink_for_test(l, r2)
			plat.drive_dialog_clear()
			plat.drive_dialog_queue(.Confirm_Question, "hold", "")
			res := save_request(&a, d, l, &w)
			so_chk(bad, res == .Asked && so_kind(&a) == .Save_Changed && so_disk(r2) == theirs && so_disk(r1) == "AAAA\n", fmt.tprintf("1f the link names another file now (same size and time %v): %v, %v, both files as they were %v", same_look, res, so_kind(&a), so_disk(r2) == theirs))
			so_answer(&a, .Other, &w)
			so_chk(bad, so_disk(r2) == "AAAA\nMINE\n" && so_disk(r1) == "AAAA\n" && plat.path_is_link_for_test(l) && !so_seen_changed(d), fmt.tprintf("1f ...Save over it: %q, the first file %q, the watcher sees a change %v", so_disk(r2), so_disk(r1), so_seen_changed(d)))
		}
	}

	// A file that is read in blocks from the disk, opened through a link on another
	// volume's file: edit, save, undo everything.
	@(private = "file")
	so_link_large :: proc(bad: ^int, real, links: string) {
		far_dir := so_join(filepath.dir(plat.exe_path()), fmt.tprintf("saveopen-large-%d", os.get_pid()))
		plat.dir_create(far_dir)
		r, l := so_join(far_dir, "large.txt"), so_join(links, "large.txt")
		body := strings.repeat("0123456789abcdef\n", 40_000, context.temp_allocator)
		so_write(r, body)
		defer {plat.file_delete(r);plat.dir_remove(far_dir)}
		plat.symlink_for_test(l, r)
		old := doc_source_threshold
		doc_source_threshold = 256 * 1024
		defer doc_source_threshold = old
		a: App
		w: plat.Window
		defer app_destroy(&a)
		d := so_open(&a, l, "TAIL\n")
		if d == nil {so_chk(bad, false, "1g could not open");return}
		blocks := d.fsrc != nil
		res := save_request(&a, d, l, &w)
		saved := so_disk(r) == strings.concatenate({body, "TAIL\n"}, context.temp_allocator)
		doc_undo(d)
		so_chk(bad, blocks && res == .Saved && saved && plat.path_is_link_for_test(l) && so_text(d) == body && d.modified, fmt.tprintf("1g read in blocks %v, through a link to another volume: %v, the real file is right %v, undo gives the first text %v", blocks, res, saved, so_text(d) == body))
	}

	// The session keeps the link's path and the real file's stamp: after a restart
	// nothing is said to have changed, and the save still goes through the link.
	@(private = "file")
	so_link_restart :: proc(bad: ^int, real, links: string) {
		r, l := so_join(real, "again.txt"), so_join(links, "again.txt")
		so_write(r, "text\n")
		plat.symlink_for_test(l, r)
		{
			a := new(App)
			w: plat.Window
			d := so_open(a, l, "SAVED\n")
			save_request(a, d, l, &w)
			so_type(d, "UNSAVED\n")
			session_save(a)
			app_destroy(a)
			free(a)
		}
		b := new(App)
		defer {app_destroy(b);free(b)}
		b.settings.restore_session = true
		app_new_scratch(b)
		session_start_restore(b, true)
		w: plat.Window
		d: ^Document
		for o in b.docs {if o != nil && o.path == l {d = o}}
		if d == nil {so_chk(bad, false, "1h the tab is back under the link's path");return}
		changed := so_seen_changed(d)
		text := so_text(d) == "text\nSAVED\nUNSAVED\n"
		res := save_request(b, d, l, &w)
		so_chk(bad, text && !changed && res == .Saved && plat.path_is_link_for_test(l) && so_disk(r) == "text\nSAVED\nUNSAVED\n", fmt.tprintf("1h after a restart: the text %v, the watcher sees a change %v, %v, still a link %v, the real file %q", text, changed, res, plat.path_is_link_for_test(l), so_disk(r)))
	}

	// --- 2 and 3. the file itself is written, not replaced (F2, F3) -----------------

	so_recovered :: proc() -> string {
		dir, _ := recovered_dir()
		return so_names(dir)
	}

	// Save `d` as `path` and compare: the bytes, the same file (its ID) as before, and
	// no copy, temp file or question left.
	so_in_place_row :: proc(bad: ^int, label: string, a: ^App, d: ^Document, path, want: string) {
		w: plat.Window
		before := plat.file_stamp_id(path)
		res := save_request(a, d, path, &w)
		after := plat.file_stamp_id(path)
		disk := so_disk(path)
		ok := res == .Saved && !question_active(a) && disk == want && before.ok && plat.file_stamp_same_file(before, after) && !d.modified && !so_seen_changed(d) && so_recovered() == ""
		show := disk if len(disk) < 80 else fmt.tprintf("%d bytes", len(disk))
		so_chk(bad, ok, fmt.tprintf("%s: %v, %q (right %v), the same file %v, the watcher sees a change %v, copies left %q%s", label, res, show, disk == want, plat.file_stamp_same_file(before, after), so_seen_changed(d), so_recovered(), "" if a.notice == "" else fmt.tprintf(", said: %q", a.notice)))
	}

	@(private = "file")
	so_names_part :: proc(bad: ^int) {
		fmt.println("-- 2. a file with two names stays one file --")
		dir := so_dir("names")
		pair :: proc(dir, name, body: string) -> (p, other: string) {
			p, other = so_join(dir, name), so_join(dir, strings.concatenate({"other-", name}, context.temp_allocator))
			so_write(p, body)
			plat.file_delete(other)
			plat.file_hard_link_for_test(other, p)
			return
		}
		{
			p, other := pair(dir, "a.txt", "one\ntwo\nthree\n")
			_ = os.write_entire_file(strings.concatenate({p, ":mark"}, context.temp_allocator), transmute([]u8)string("stream"))
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p, "four\n")
			so_in_place_row(bad, "2a longer", &a, d, p, "one\ntwo\nthree\nfour\n")
			so_chk(bad, so_disk(other) == "one\ntwo\nthree\nfour\n", fmt.tprintf("2a the other name: %q", so_disk(other)))
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)string("s\n"))
			so_in_place_row(bad, "2a shorter", &a, d, p, "s\n")
			so_chk(bad, so_disk(other) == "s\n" && so_disk(strings.concatenate({p, ":mark"}, context.temp_allocator)) == "stream", fmt.tprintf("2a the other name: %q, and the file's second stream is kept", so_disk(other)))
			doc_undo(d)
			so_chk(bad, d.modified && so_text(d) == "one\ntwo\nthree\nfour\n", "2a an undo after the save gives the text before it, unsaved")
			doc_select_all(d)
			doc_backspace(d)
			so_in_place_row(bad, "2a an empty text", &a, d, p, "")
			so_chk(bad, !strings.contains(so_names(dir), "newtpad~"), fmt.tprintf("2a in the folder: %q", so_names(dir)))
		}
		{
			// More than one piece, in an encoding that is converted on the way.
			unit := "ab\u4e2d\U0001F600\n"
			text := strings.repeat(unit, (3 << 20) / len(unit), context.temp_allocator)
			enc := so_encoded(text, .UTF16LE, true)
			p, other := pair(dir, "u16.txt", string(enc))
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p, "end\n")
			want := string(so_encoded(strings.concatenate({text, "end\n"}, context.temp_allocator), .UTF16LE, true))
			so_in_place_row(bad, fmt.tprintf("2b %v with a BOM, %d bytes", d.enc if d != nil else base.Encoding.UTF8, len(want)), &a, d, p, want)
			so_chk(bad, so_disk(other) == want, "2b the other name has the same bytes")
		}
		{
			// Read in blocks from the very file that is written.
			body := strings.repeat("0123456789abcdef\n", 60_000, context.temp_allocator)
			p, other := pair(dir, "large.txt", body)
			old := doc_source_threshold
			doc_source_threshold = 256 * 1024
			defer {doc_source_threshold = old;doc_pin_disabled = false}
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p)
			blocks := d != nil && d.fsrc != nil
			d.cursor, d.anchor = 1000, 1000
			doc_insert_text(d, transmute([]u8)string("INSERTED\n"))
			want := strings.concatenate({body[:1000], "INSERTED\n", body[1000:]}, context.temp_allocator)
			doc_pin_disabled = true
			w: plat.Window
			res := save_request(&a, d, p, &w)
			doc_pin_disabled = false
			so_chk(bad, blocks && res == .Failed && d.modified && so_disk(other) == body && so_recovered() == "" && strings.contains(a.notice, "The file was not changed"), fmt.tprintf("2c read in blocks %v, and the original cannot be secured: %v, the file is as it was %v, said: %q", blocks, res, so_disk(other) == body, a.notice))
			so_in_place_row(bad, "2c ...and can be", &a, d, p, want)
			if doc_fault_pending(d) {doc_recover_from_fault(d)} // the end of the frame
			so_chk(bad, so_disk(other) == want && so_text(d) == want && !d.modified && !d.src_damaged, fmt.tprintf("2c the other name is right %v, and so is the text on screen %v", so_disk(other) == want, so_text(d) == want))
			doc_undo(d)
			back := so_text(d) == body
			doc_redo(d)
			so_chk(bad, back && so_text(d) == want, fmt.tprintf("2c undo gives the first text %v, redo the saved one %v", back, so_text(d) == want))
			so_type(d, "TAIL\n")
			so_in_place_row(bad, "2c saved again", &a, d, p, strings.concatenate({want, "TAIL\n"}, context.temp_allocator))
		}
		{
			// A link to a file with two names, and Save As onto one of two names.
			p, other := pair(dir, "via.txt", "text\n")
			l := so_join(so_dir("links"), "via.txt")
			plat.symlink_for_test(l, p)
			a: App
			defer app_destroy(&a)
			d := so_open(&a, l, "MORE\n")
			so_in_place_row(bad, "2d through a link", &a, d, l, "text\nMORE\n")
			so_chk(bad, so_disk(other) == "text\nMORE\n" && plat.path_is_link_for_test(l), fmt.tprintf("2d the other name %q, still a link %v", so_disk(other), plat.path_is_link_for_test(l)))
			app_new_scratch(&a)
			n := app_active(&a)
			so_type(n, "another text")
			w: plat.Window
			res := save_request(&a, n, other, &w)
			so_chk(bad, res == .Saved && so_disk(p) == "another text" && so_disk(other) == "another text", fmt.tprintf("2d Save As onto one of the names: %v, %q and %q", res, so_disk(p), so_disk(other)))
		}
	}

	// After a Save As a large document reads the new file, and nothing of it hangs on
	// the old one: also when the new name is a link, or one of two names, and also when
	// the text goes into that file and not beside it.
	@(private = "file")
	so_save_as_large_part :: proc(bad: ^int) {
		fmt.println("-- 2e. Save As of a large file: the old file is nobody's then --")
		dir := so_dir("save-as")
		body := strings.repeat("0123456789abcdef\n", 60_000, context.temp_allocator)
		old := doc_source_threshold
		doc_source_threshold = 256 * 1024
		defer doc_source_threshold = old
		To :: enum {Link, Two_Names, Far_Link}
		for to in To {
			for edited in ([]bool{false, true}) {
				src, real, other, target := so_join(dir, "old.log"), so_join(dir, "new.log"), so_join(dir, "new-2.log"), so_join(dir, "new.log")
				for p in ([]string{src, real, other, so_join(dir, "l.log")}) {plat.file_delete(p)}
				far_dir := so_join(filepath.dir(plat.exe_path()), fmt.tprintf("saveopen-as-%d", os.get_pid()))
				so_write(src, body)
				switch to {
				case .Link:
					so_write(real, "x\n")
				case .Far_Link:
					plat.dir_create(far_dir)
					real = so_join(far_dir, "far.log")
					so_write(real, "x\n")
				case .Two_Names:
					so_write(real, "x\n")
					plat.file_hard_link_for_test(other, real)
				}
				if to != .Two_Names {
					target = so_join(dir, "l.log")
					plat.symlink_for_test(target, real)
				}
				a: App
				w: plat.Window
				d := so_open(&a, src, "TAIL\n" if edited else "")
				want := strings.concatenate({body, "TAIL\n" if edited else ""}, context.temp_allocator)
				blocks := d != nil && d.fsrc != nil
				res := save_request(&a, d, target, &w)
				// Another program empties the old file, and then a key is typed.
				_ = os.write_entire_file(src, transmute([]u8)string(""))
				so_type(d, "+")
				if doc_fault_pending(d) {doc_recover_from_fault(d)}
				text := so_text(d) == strings.concatenate({want, "+"}, context.temp_allocator)
				disk := so_disk(real) == want && (to != .Two_Names || so_disk(other) == want)
				again := save_request(&a, d, target, &w)
				disk2 := so_disk(real) == strings.concatenate({want, "+"}, context.temp_allocator)
				link := to == .Two_Names || plat.path_is_link_for_test(target)
				so_chk(bad, blocks && res == .Saved && d.path == target && disk && text && !d.src_damaged && again == .Saved && disk2 && link && so_recovered() == "", fmt.tprintf("2e %v, edited before %v: %v, the new file is right %v; the old one emptied and a key typed: the tab is whole %v, saved again %v and right %v, still a link or two names %v", to, edited, res, disk, text, again, disk2, link))
				app_destroy(&a)
				if to == .Far_Link {
					plat.file_delete(real)
					plat.dir_remove(far_dir)
				}
			}
		}
		// Two tabs on two names of one large file. A save of the one goes into the file, and
		// the other must not read its old text at the new file's offsets.
		for longer in ([]bool{true, false}) {
			p, q := so_join(dir, "tab-1.log"), so_join(dir, "tab-2.log")
			plat.file_delete(q)
			so_write(p, body)
			plat.file_hard_link_for_test(q, p)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d1, d2 := so_open(&a, p), so_open(&a, q)
			doc_select_all(d1)
			doc_insert_text(d1, transmute([]u8)strings.repeat("ANOTHER TEXT OF IT\n", 60_000 if longer else 40_000, context.temp_allocator))
			res := save_request(&a, d1, p, &w)
			want := so_text(d1)
			so_chk(bad, res == .Saved && so_disk(q) == want && so_text(d2) == want && !d2.modified && !d2.src_damaged, fmt.tprintf("2e a second tab on the other name (the new text longer %v): %v, that tab has the new text at once %v", longer, res, so_text(d2) == want))
			// With unsaved text of its own it keeps that, over the bytes it was typed on.
			mine := strings.concatenate({want, "MINE\n"}, context.temp_allocator)
			so_type(d2, "MINE\n")
			doc_select_all(d1)
			doc_insert_text(d1, transmute([]u8)string("short\n"))
			res = save_request(&a, d1, p, &w)
			so_chk(bad, res == .Saved && so_disk(q) == "short\n" && so_text(d2) == mine && d2.modified && !d2.src_damaged, fmt.tprintf("2e ...and with unsaved text in that tab: %v, its text is whole %v", res, so_text(d2) == mine))
		}
	}

	SO_NO_NEW_FILES :: "D:P(D;;0x42;;;WD)(A;;FA;;;WD)" // no new file, no delete of what is in it
	SO_ALL :: "D:P(A;;FA;;;WD)"

	@(private = "file")
	so_refusing_folder_part :: proc(bad: ^int) {
		fmt.println("-- 3. the folder refuses new files --")
		row :: proc(bad: ^int, label, dir_acl, file_acl: string, saves: bool) {
			dir := so_dir("refuse")
			plat.file_permissions_for_test(dir, SO_ALL)
			p := so_join(dir, "f.txt")
			plat.file_permissions_for_test(p, SO_ALL)
			so_write(p, "old\n")
			set := plat.file_permissions_for_test(p, file_acl) && plat.file_permissions_for_test(dir, dir_acl)
			defer {
				plat.file_permissions_for_test(dir, SO_ALL)
				plat.file_permissions_for_test(p, SO_ALL)
			}
			_, can := os.open(so_join(dir, "probe.txt"), {.Write, .Create})
			refuses := can != nil
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			if !set || d == nil {so_chk(bad, false, fmt.tprintf("%s: the fixture (permissions set %v, opened %v)", label, set, d != nil));return}
			if saves {
				so_in_place_row(bad, fmt.tprintf("%s (new files refused %v)", label, refuses), &a, d, p, "old\nNEW\n")
				return
			}
			w: plat.Window
			res := save_request(&a, d, p, &w)
			so_chk(bad, res == .Failed && d.modified && so_disk(p) == "old\n" && so_recovered() == "" && strings.contains(a.notice, "do not have permission"), fmt.tprintf("%s: %v, %q, unsaved %v, copies left %q, said: %q", label, res, so_disk(p), d.modified, so_recovered(), a.notice))
		}
		row(bad, "3a the file can be written", SO_NO_NEW_FILES, SO_ALL, true)
		row(bad, "3b it can be written and not deleted, new files allowed", "D:P(D;;0x40;;;WD)(A;;FA;;;WD)", "D:P(D;;SD;;;WD)(A;;FA;;;WD)", true)
		row(bad, "3c the file refuses too", SO_NO_NEW_FILES, "D:P(A;;FR;;;WD)(A;;WD;;;WD)", false)
		{
			// The temp file's name is nine characters longer than the file's.
			name := strings.concatenate({strings.repeat("n", 246, context.temp_allocator), ".txt"}, context.temp_allocator)
			p := so_join(so_dir("long-name"), name)
			made := plat.file_make_for_test(p, "old\n")
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			if !made || d == nil {so_chk(bad, false, "3d the fixture")} else {so_in_place_row(bad, "3d a file name of 250 characters", &a, d, p, "old\nNEW\n")}
		}
		{
			// Something else has the temp file's name: that says nothing about the file.
			p := so_join(so_dir("taken"), "f.txt")
			so_write(p, "old\n")
			blk := strings.concatenate({p, ".newtpad~"}, context.temp_allocator)
			plat.dir_create(blk)
			err := plat.file_write_atomic_err(p, transmute([]u8)string("NEW"))
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			res := save_request(&a, d, p, &w)
			so_chk(bad, err == .Create_Temp && res == .Failed && so_disk(p) == "old\n" && d.modified, fmt.tprintf("3e a folder has the temp file's name: %v, %v, %q", err, res, so_disk(p)))
			plat.dir_remove(blk)
		}
	}

	// --- 4. the write into the file fails, or the process ends in it (F4) -------------

	so_fault: struct {
		step: string,
		n:    int,
		code: u32,
		hits: int,
	}

	so_fault_proc :: proc(step: string, n: int) -> u32 {
		if step != so_fault.step || n < so_fault.n {return 0}
		so_fault.hits += 1
		return so_fault.code
	}

	// Two texts of three pieces each, with no line in common.
	so_old_text :: proc() -> string {return strings.repeat("the old text ..\n", 200_000, context.temp_allocator)}
	so_new_text :: proc(longer: bool) -> string {return strings.repeat("THE NEW TEXT !!!\n", 220_000 if longer else 160_000, context.temp_allocator)}

	// What a file holds, in one word.
	so_what :: proc(p, before, after: string) -> string {
		b := so_disk(p)
		switch {
		case b == before:
			return "old"
		case b == after:
			return "new"
		case len(b) > len(before) && b[:len(before)] == before && strings.trim(b[len(before):], "\x00") == "":
			return "old and zeros"
		case len(b) == len(after) && strings.has_prefix(before, b):
			return "old, cut"
		case strings.has_prefix(b, after[:1 << 20]):
			return "a mix"
		}
		return fmt.tprintf("%d other bytes", len(b))
	}

	@(private = "file")
	so_mid: plat.File_Stamp
	@(private = "file")
	so_mid_path: string

	@(private = "file")
	so_in_place_fails_part :: proc(bad: ^int) {
		fmt.println("-- 4. a write into the file that fails --")
		dir := so_dir("faults")
		recovered, _ := recovered_dir()
		row :: proc(bad: ^int, dir, recovered, label, step: string, n: int, code: u32, longer: bool, want_file: string, half: bool, say: string) {
			before, after := so_old_text(), so_new_text(longer)
			p, other := so_join(dir, "f.txt"), so_join(dir, "g.txt")
			plat.file_delete(p)
			plat.file_delete(other)
			so_write(p, before)
			plat.file_hard_link_for_test(other, p)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)after)
			so_fault = {step = step, n = n, code = code}
			plat.in_place_fault = so_fault_proc
			res := save_request(&a, d, p, &w)
			plat.in_place_fault = nil
			got := so_what(p, before, after)
			left := so_recovered()
			copy_ok := left == "" if !half else so_disk(so_join(recovered, left)) == after && d.recovered_file != ""
			so_chk(bad, so_fault.hits > 0 && res == .Failed && d.modified && got == want_file && copy_ok && strings.contains(a.notice, say), fmt.tprintf("%s: %v, the file has %s, unsaved %v, copy %q (right %v), said: %q", label, res, got, d.modified, left, copy_ok, a.notice))
			// Nothing in the way any more: saved with no question, and no copy stays.
			for len(d.undo) > 0 {doc_undo(d)}
			undone := d.modified || !half
			for len(d.redo) > 0 {doc_redo(d)}
			again := save_request(&a, d, p, &w)
			asked := question_active(&a)
			session_save(&a)
			so_chk(bad, undone && again == .Saved && !asked && so_what(p, before, after) == "new" && so_recovered() == "", fmt.tprintf("%s, all undone: unsaved %v; redone and saved again: %v, asked %v, the file has %s, copies left %q", label, undone, again, asked, so_what(p, before, after), so_recovered()))
		}
		row(bad, dir, recovered, "4a no open", "open", 0, 32, true, "old", false, "Another program has the file open")
		row(bad, dir, recovered, "4b no room for a longer text", "grow", 0, 112, true, "old", false, "The disk is full")
		row(bad, dir, recovered, "4c the first piece is refused", "write", 0, 33, true, "old", false, "Another program has the file open")
		row(bad, dir, recovered, "4d the second piece fails", "write", 1, 1117, true, "a mix", true, "the file on disk is damaged")
		row(bad, dir, recovered, "4e a longer text is not cut", "cut", 0, 1224, false, "old", false, "Another program has the file open")
		row(bad, dir, recovered, "4f the flush fails", "flush", 0, 1117, true, "new", true, "the file on disk is damaged")
		{
			// Real refusals: a program that writes to the file has it open, and no copy can
			// be written.
			p, other := so_join(dir, "r.txt"), so_join(dir, "s.txt")
			so_write(p, "old\n")
			plat.file_delete(other)
			plat.file_hard_link_for_test(other, p)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			h, _ := plat.file_lock_range_for_test(p, 100, 10)
			res := save_request(&a, d, p, &w)
			plat.file_release_for_test(h)
			so_chk(bad, h != nil && res == .Failed && so_disk(p) == "old\n" && so_recovered() == "" && strings.contains(a.notice, "Another program has the file open"), fmt.tprintf("4g another program writes to it: %v, %q, said: %q", res, so_disk(p), a.notice))
			plat.file_permissions_for_test(recovered, SO_NO_NEW_FILES)
			res = save_request(&a, d, p, &w)
			plat.file_permissions_for_test(recovered, SO_ALL)
			so_chk(bad, res == .Failed && so_disk(p) == "old\n" && d.modified && strings.contains(a.notice, "in its own folder, and could not"), fmt.tprintf("4h no copy can be written: %v, %q, said: %q", res, so_disk(p), a.notice))
			res = save_request(&a, d, p, &w)
			so_chk(bad, res == .Saved && so_disk(other) == "old\nNEW\n", fmt.tprintf("4h ...and then it can: %v, %q", res, so_disk(other)))
		}
		{
			// The watcher's worker looks at the file while Newtpad writes into it, and its
			// report comes after the save: not another program's change.
			p, other := so_join(dir, "watched.txt"), so_join(dir, "watched-2.txt")
			before, after := so_old_text(), so_new_text(false)
			so_write(p, before)
			plat.file_delete(other)
			plat.file_hard_link_for_test(other, p)
			older := so_join(dir, "older.txt")
			so_write(older, "x")
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)after)
			so_mid = {}
			so_mid_path = p
			plat.in_place_fault = proc(step: string, n: int) -> u32 {
				if step == "write" && n == 1 {
					so_mid = plat.file_stamp_id(so_mid_path)
					time.sleep(40 * time.Millisecond) // the file's clock has steps of up to 16 ms
				}
				return 0
			}
			seen := watch_stamp_of(d) // what the worker compared with
			res := save_request(&a, d, p, &w)
			plat.in_place_fault = nil
			doc_reload_count = 0
			differs := so_mid.ok && !plat.file_stamp_same(so_mid, d.disk_stamp)
			watch_report_take(&a, d, Watch_Entry{gen = d.gen, stamp = so_mid, seen = seen}, nil)
			so_chk(bad, res == .Saved && differs && doc_reload_count == 0 && len(d.undo) > 0 && !d.disk_changed, fmt.tprintf("4j a report from the middle of the save (another stamp %v): read again %d time(s), undo kept %v, called changed %v", differs, doc_reload_count, len(d.undo) > 0, d.disk_changed))
			// A real change that brings an older time is still one.
			_ = os.write_entire_file(p, transmute([]u8)string("restored from a backup\n"))
			plat.file_time_copy_for_test(p, older)
			st, changed := watch_poll(d.path, watch_stamp_of(d))
			if changed {watch_report_take(&a, d, Watch_Entry{gen = d.gen, stamp = st, seen = watch_stamp_of(d)}, nil)}
			so_chk(bad, changed && st.mtime < so_mid.mtime && so_text(d) == "restored from a backup\n", fmt.tprintf("4j another program's file with an older time (%v): seen %v, read again %d time(s)", st.mtime < so_mid.mtime, changed, doc_reload_count))
		}
		{
			// A link whose end has no name: written through the link.
			r, l := so_join(so_dir("real"), "nameless.txt"), so_join(so_dir("links"), "nameless.txt")
			so_write(r, "old\n")
			plat.symlink_for_test(l, r)
			a: App
			defer app_destroy(&a)
			d := so_open(&a, l, "NEW\n")
			plat.save_target_nameless = true
			so_in_place_row(bad, "4i a link whose end Windows cannot name", &a, d, l, "old\nNEW\n")
			plat.save_target_nameless = false
			so_chk(bad, plat.path_is_link_for_test(l) && so_disk(r) == "old\nNEW\n", "4i ...the link is a link, and the real file has the text")
		}
	}

	// The process that ends in the middle of a save: `saveopentest child <file> <step>
	// <n> <longer> <how>`. `how`: "kill" (a power cut or Task Manager), "autosave"
	// (the same, and the session was written before), "crash" (the crash filter wrote
	// its journal). Never returns.
	save_open_child :: proc(args: []string) {
		so_child.step, so_child.how = args[1], args[4]
		so_child.n = 1 if args[2] == "1" else 0
		a := new(App)
		so_child.app = a
		w: plat.Window
		d := so_open(a, args[0])
		if d == nil {os.exit(3)}
		doc_select_all(d)
		doc_insert_text(d, transmute([]u8)so_new_text(args[3] == "true"))
		if so_child.how != "kill" {session_save(a)}
		if so_child.how == "crash" {emergency_prepare(a)}
		plat.in_place_fault = proc(step: string, n: int) -> u32 {return so_child_end(step, n)}
		plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return so_child_end("copy", 0)}
		save_request(a, d, args[0], &w)
		os.exit(4)
	}

	@(private = "file")
	so_child: struct {
		step, how: string,
		n:         int,
		app:       ^App,
	}

	@(private = "file")
	so_child_end :: proc(step: string, n: int) -> u32 {
		if step != so_child.step || n != so_child.n {return 0}
		if so_child.how == "crash" {emergency_write(so_child.app)}
		plat.process_end_for_test(99)
		return 0
	}

	@(private = "file")
	so_crash_part :: proc(bad: ^int) {
		fmt.println("-- 4. the process ends in the middle of it --")
		home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		Step :: struct {
			step:   string,
			n:      int,
			longer: bool,
			file:   string, // what the file must hold
			copied: bool, // the copy is whole by then
		}
		steps := []Step {
			{"copy", 0, true, "old", false},
			{"open", 0, true, "old", true},
			{"grow", 0, true, "old", true},
			{"write", 0, true, "old and zeros", true},
			{"write", 1, true, "a mix", true},
			{"cut", 0, false, "old", true},
			{"write", 0, false, "old, cut", true},
			{"write", 1, false, "a mix", true},
			{"flush", 0, true, "new", true},
			{"done", 0, true, "new", true},
		}
		for how in ([]string{"kill", "autosave", "crash"}) {
			for s, i in steps {
				store := fmt.aprintf("%s\\end-%s-%d", so_root, how, i)
				plat.dir_create(store)
				os.set_env("NEWTPAD_SESSION_DIR", store)
				before, after := so_old_text(), so_new_text(s.longer)
				p, other := so_join(store, "f.txt"), so_join(store, "g.txt")
				so_write(p, before)
				plat.file_hard_link_for_test(other, p)
				code, ran := plat.process_run_wait(plat.exe_path(), {"saveopentest", "child", p, s.step, fmt.tprintf("%d", s.n), "true" if s.longer else "false", how}, 30_000)
				got := so_what(p, before, after)
				names := so_recovered()
				whole := 0
				for n in strings.split(names, "\n", context.temp_allocator) {if strings.has_suffix(n, ".txt") && so_disk(so_join(so_join(store, "recovered"), n)) == after {whole += 1}}
				// The next start.
				a := new(App)
				a.settings.restore_session = true
				app_new_scratch(a)
				session_start_restore(a, true)
				said := strings.clone(a.notice, context.temp_allocator)
				for n in a.notice_wait {said = strings.concatenate({said, " | ", n.text}, context.temp_allocator)}
				back, tabs := 0, 0
				for d in a.docs {
					if d == nil || (d.path == "" && d.pt.length == 0) {continue}
					tabs += 1
					if so_text(d) == after {back += 1}
				}
				session_save(a)
				stays := so_recovered()
				app_destroy(a)
				free(a)
				for sub in ([]string{"", "\\backups", "\\recovered"}) { // ten megabytes a row
					dir := strings.concatenate({store, sub}, context.temp_allocator)
					for n in strings.split(so_names(dir), " ", context.temp_allocator) {if strings.has_prefix(n, "backup-") || n == "f.txt" || n == "g.txt" {plat.file_delete(so_join(dir, n))}}
				}
				if whole > 0 {plat.file_delete(so_join(so_join(store, "recovered"), names))}
				// A file with the whole new text needs no copy, and it goes at the start. Any
				// other copy stays until a save of the file has gone through, or, with the old
				// file whole, until the person saves its tab or closes it.
				needed := s.copied && got != "new"
				damaged := needed && got != "old"
				// With the old file whole and the same text in the session, the copy says nothing
				// new: no second tab, and it goes when session.txt has that text (store_order.odin).
				twin := needed && !damaged && how != "kill"
				stays_want := needed && !twin
				want_back := (1 if stays_want else 0) + (1 if how != "kill" else 0)
				told := strings.contains(said, "f.txt is damaged: its last save stopped in the middle") == damaged && strings.contains(said, "damaged") == damaged
				ok := ran && code == 99 && got == s.file && whole == (1 if s.copied else 0) && back == want_back && tabs == want_back && strings.has_suffix(stays, ".txt") == stays_want && told
				so_chk(bad, ok, fmt.tprintf("%s at %s %d: the file has %s; whole copies %d; the next start shows the new text in %d tab(s) of %d (want %d); the copy after the next session save: %q (child %v, %d), said: %q", how, s.step, s.n, got, whole, back, tabs, want_back, stays, ran, code, said))
			}
		}
	}

	// --- 5. a save that does not reach the end of the text (F8) -----------------------

	@(private = "file")
	so_whole_part :: proc(bad: ^int) {
		fmt.println("-- 5. the text is read to its end, or nothing is replaced --")
		body := strings.repeat("0123456789abcde\n", 200_000, context.temp_allocator)
		dir := so_dir("whole")
		for two_names in ([]bool{false, true}) {
			for at in ([]int{0, 1 << 20}) {
				p, other := so_join(dir, "w.txt"), so_join(dir, "x.txt")
				so_write(p, body)
				plat.file_delete(other)
				if two_names {plat.file_hard_link_for_test(other, p)}
				a: App
				w: plat.Window
				defer app_destroy(&a)
				d := so_open(&a, p, "NEW\n")
				save_read_stop = at
				res := save_request(&a, d, p, &w)
				save_read_stop = -1
				so_chk(bad, res == .Failed && d.modified && so_disk(p) == body && !strings.contains(so_names(dir), "newtpad~") && so_recovered() == "" && strings.contains(a.notice, "could not read all of the text"), fmt.tprintf("5 the text ends early, at %d (into the file %v): %v, unsaved %v, the file has %d of its %d bytes, said: %q", at, two_names, res, d.modified, len(so_disk(p)), len(body), a.notice))
			}
		}
	}

	// An allocator that has nothing for a request over `most` bytes.
	So_Small :: struct {
		under: mem.Allocator,
		most:  int,
	}

	so_small_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		s := (^So_Small)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if size > s.most {return nil, .Out_Of_Memory}
		}
		return s.under.procedure(s.under.data, mode, size, alignment, old, old_size, loc)
	}

	// There is memory for a piece of the text and not for the piece as the file holds
	// it: the file has all of the text, or it is as it was. Never a part.
	@(private = "file")
	so_memory_row :: proc(bad: ^int) {
		dir := so_dir("whole")
		text := strings.repeat("ab\u4e2d\U0001F600\n", 300_000, context.temp_allocator)
		for enc in ([]base.Encoding{.UTF8, .UTF16LE, .CP1252}) {
			for two_names in ([]bool{false, true}) {
				p, other := so_join(dir, "mem.txt"), so_join(dir, "mem-2.txt")
				so_write(p, "old\n")
				plat.file_delete(other)
				if two_names {plat.file_hard_link_for_test(other, p)}
				content := strings.clone(text)
				d := new(Document)
				doc_from_content_into(d, transmute([]u8)content, p, enc)
				d.had_bom = enc == .UTF16LE
				doc_from := string(so_encoded(text, enc, d.had_bom))
				saved, wrong := 0, 0
				for most := 4096; most <= 8 << 20; most *= 2 {
					so_write_keep(p, "old\n")
					small := So_Small{context.allocator, most}
					err: plat.Write_Error
					{
						context.allocator = {so_small_proc, &small}
						err = doc_save_err(d, p)
					}
					disk := so_disk(p)
					ok := (err == .None && disk == doc_from) || (err != .None && disk == "old\n")
					if !ok && wrong == 0 {fmt.printfln("       requests over %d bytes refused: %v, the file has %d of %d bytes", most, err, len(disk), len(doc_from))}
					if !ok {wrong += 1}
					if err == .None {saved += 1}
				}
				so_chk(bad, wrong == 0 && saved > 0, fmt.tprintf("5 little memory, %v, into the file %v: all of the text or the old file (%d saved, %d wrong)", enc, two_names, saved, wrong))
				doc_close(d)
				free(d)
			}
		}
	}

	// `body` into the file as it is, every name of it.
	so_write_keep :: proc(p, body: string) {_ = os.write_entire_file(p, transmute([]u8)body)}

	// The writes say that they worked, and the new file does not have the bytes.
	@(private = "file")
	so_lost_row :: proc(bad: ^int) {
		p := so_join(so_dir("whole"), "lost.txt")
		so_write(p, "old\n")
		a: App
		w: plat.Window
		defer app_destroy(&a)
		d := so_open(&a, p, "NEW\n")
		save_write_lost = true
		res := save_request(&a, d, p, &w)
		save_write_lost = false
		so_chk(bad, res == .Failed && d.modified && so_disk(p) == "old\n", fmt.tprintf("5 the new file is shorter than what was written to it: %v, unsaved %v, %q", res, d.modified, so_disk(p)))
	}

	// --- 6. the reason for a failed save, and what the card offers (F7) ---------------

	@(private = "file")
	so_labels :: proc(a: ^App) -> string {
		out := make([dynamic]string, context.temp_allocator)
		for k in 0 ..< a.notice_n_acts {append(&out, a.notice_acts[k].label)}
		return strings.join(out[:], " | ", context.temp_allocator)
	}

	// A save of `d` as `path` that must fail and say `say`, with these buttons.
	@(private = "file")
	so_reason_row :: proc(bad: ^int, label: string, a: ^App, d: ^Document, path, say, labels: string) {
		w: plat.Window
		t0 := time.tick_now()
		res := save_request(a, d, path, &w)
		ms := time.duration_milliseconds(time.tick_since(t0))
		so_chk(bad, res == .Failed && d.modified && a.notice_kind == .Error && strings.contains(a.notice, say) && so_labels(a) == labels, fmt.tprintf("%s: %v after %.0f ms, said: %q [%s]", label, res, ms, a.notice, so_labels(a)))
	}

	@(private = "file")
	SO_BOTH :: "Save as… | Try again"
	@(private = "file")
	SO_AS :: "Save as…"

	@(private = "file")
	so_reason_part :: proc(bad: ^int) {
		fmt.println("-- 6. the reason for a failed save --")
		dir := so_dir("reasons")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "saveopentest") {
			so_chk(bad, false, "6 the renderer for the card's buttons")
			return
		}
		defer headless_gpu_destroy(&h)
		{
			p := so_join(dir, "readonly.txt")
			plat.file_readonly_for_test(p, false)
			so_write(p, "old\n")
			a: App
			menu_init(&a.menu)
			a.settings = settings_default()
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			defer {active_render_ctx = nil;app_destroy(&a)}
			d := so_open(&a, p, "NEW\n")
			plat.file_readonly_for_test(p, true)
			so_reason_row(bad, "6a a read-only file", &a, d, p, "is read-only", "Remove read-only and save | Save as…")
			so_chk(bad, so_disk(p) == "old\n" && !strings.contains(so_names(dir), "newtpad~"), "6a nothing was written")
			// The button, pressed where it is drawn, and its command run as the frame does.
			app_new_scratch(&a)
			L := notice_layout_for(&a, &h.text, f32(h.window.width), f32(h.window.height))
			h.window.mouse_x, h.window.mouse_y = i32(L.acts[0].x + 4), i32(L.acts[0].y + 4)
			h.window.mouse_pressed = true
			cmd, eaten := notice_press(&a, &h.window, &h.text)
			h.window.mouse_pressed = false
			on_tab := app_active(&a) == d
			if cmd != .None {command_dispatch(cmd, {}, &a, &h.window, &h.text, 10)}
			so_chk(bad, eaten && cmd == .Save && on_tab && so_disk(p) == "old\nNEW\n" && !d.modified && a.notice == "" && !plat.file_is_read_only_for_test(p), fmt.tprintf("6a the button: %v on its own tab %v; the file %q, unsaved %v, still read-only %v", cmd, on_tab, so_disk(p), d.modified, plat.file_is_read_only_for_test(p)))
			// A link to a read-only file, and Save As onto one.
			l := so_join(so_dir("links"), "readonly.txt")
			plat.symlink_for_test(l, p)
			dl := so_open(&a, l, "L\n")
			plat.file_readonly_for_test(p, true)
			so_reason_row(bad, "6a a link to a read-only file", &a, dl, l, "is read-only", "Remove read-only and save | Save as…")
			notice_clear_gen(&a, dl.gen) // one card at a time: the next would wait behind it
			app_new_scratch(&a)
			n := app_active(&a)
			so_type(n, "text")
			so_reason_row(bad, "6a Save As onto a read-only file", &a, n, p, "is read-only", SO_AS)
			plat.file_readonly_for_test(p, false)
		}
		{
			a: App
			defer app_destroy(&a)
			p := so_join(dir, "busy.txt")
			so_write(p, "old\n")
			d := so_open(&a, p, "NEW\n")
			held, _ := plat.file_hold_for_test(p, false)
			// Shared with nobody: the file cannot be looked at either, so the save asks first.
			plat.drive_dialog_clear()
			plat.drive_dialog_queue(.Confirm_Question, "yes", "")
			w: plat.Window
			res := save_request(&a, d, p, &w)
			if question_active(&a) {so_answer(&a, .Other, &w)}
			so_chk(bad, d.modified && strings.contains(a.notice, "Another program has the file open") && so_labels(&a) == SO_BOTH, fmt.tprintf("6b open in another program, shared with nobody: %v, said: %q [%s]", res, a.notice, so_labels(&a)))
			plat.file_release_for_test(held)
			held = plat.file_hold_readable_for_test(p)
			so_reason_row(bad, "6b open in another program, shared for reading", &a, d, p, "Another program has the file open", SO_BOTH)
			plat.file_release_for_test(held)
			save_write_fault = 112
			so_reason_row(bad, "6c a full disk", &a, d, p, "The disk is full", SO_BOTH)
			save_write_fault = 1117
			so_reason_row(bad, "6c another error of the disk", &a, d, p, "Windows error 1117", SO_BOTH)
			save_write_fault = 0
			so_reason_row(bad, "6d a name that Windows refuses", &a, d, so_join(dir, "what?.txt"), "does not allow this name", SO_AS)
			long := strings.concatenate({strings.repeat("n", 250, context.temp_allocator), ".txt"}, context.temp_allocator)
			so_reason_row(bad, "6e a new file with a name of 254 characters", &a, d, so_join(dir, long), "too long", SO_AS)
			so_chk(bad, len(a.notice) < 140, fmt.tprintf("6e ...and the card still has room for the reason (%d bytes)", len(a.notice)))
			so_reason_row(bad, "6f a folder that is not there", &a, d, so_join(dir, "no-such-folder\\x.txt"), "folder is not there", SO_AS)
			// Save As elsewhere failed: trying "again" with Save would write the tab's own
			// file, which the person did not choose.
			so_chk(bad, so_disk(p) == "old\n", "6f the tab's own file is as it was")
			res = save_request(&a, d, p, &w)
			so_chk(bad, res == .Saved && a.notice == "" && len(a.notice_wait) == 0, fmt.tprintf("6g a save that works takes the card away: %v, %q, %d waiting", res, a.notice, len(a.notice_wait)))
		}
		{
			refuse := so_dir("refuse-new")
			plat.file_permissions_for_test(refuse, SO_NO_NEW_FILES)
			a: App
			defer app_destroy(&a)
			app_new_scratch(&a)
			so_type(app_active(&a), "text")
			so_reason_row(bad, "6h a new file in a folder that refuses it", &a, app_active(&a), so_join(refuse, "n.txt"), "permission to save in this folder", SO_AS)
			plat.file_permissions_for_test(refuse, SO_ALL)
		}
		{
			// The folder of an open file goes away: trying again can help.
			gone := so_dir("goes-away")
			p := so_join(gone, "f.txt")
			so_write(p, "old\n")
			a: App
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			plat.file_delete(p)
			plat.dir_remove(gone)
			so_reason_row(bad, "6i the file's own folder is gone", &a, d, p, "folder is not there", SO_BOTH)
		}
	}

	// --- 7. a commit that fails (F8) ---------------------------------------------------

	@(private = "file")
	so_commit: struct {
		dst:     string,
		code:    u32, // what ReplaceFileW fails with
		move:    u32, // what every rename fails with, 0 = the real one is made
		aside:   string, // where 1177 leaves the old file
		land:    bool, // the rename is made and reported as failed
		calls:   int,
	}

	// ReplaceFileW's failures, with what each of them leaves on the disk:
	//   1175 both files where they were
	//   1176 (no backup name) the old file is gone, the new one has its temp name
	//   1177 the old file has a name that Windows chose, the new one its temp name
	@(private = "file")
	so_commit_fault :: proc(step: string, attempt: int) -> u32 {
		c := &so_commit
		c.calls += 1
		if step == "replace" {
			if attempt == 0 {
				switch c.code {
				case 1176:
					plat.file_delete(c.dst)
				case 1177:
					plat.file_move(c.dst, c.aside)
				}
				return c.code
			}
			return c.code if c.code == 1175 else 2 // the file it replaces is not there
		}
		if c.land {
			plat.file_delete(c.dst)
			plat.file_move(strings.concatenate({c.dst, ".newtpad~"}, context.temp_allocator), c.dst)
			c.land = false
			return 5
		}
		return c.move
	}

	@(private = "file")
	so_commit_part :: proc(bad: ^int) {
		fmt.println("-- 7. the last file with the text is never deleted --")
		row :: proc(bad: ^int, label: string, code, move: u32, land: bool, want: Save_Result, at_path: string) {
			dir := so_dir("commit")
			p := so_join(dir, "f.txt")
			tmp := strings.concatenate({p, ".newtpad~"}, context.temp_allocator)
			aside := so_join(dir, "f.txt~RF12.TMP")
			plat.file_delete(tmp)
			plat.file_delete(aside)
			so_write(p, "old\n")
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			so_commit = {dst = p, code = code, move = move, aside = aside, land = land}
			plat.atomic_commit_fault = so_commit_fault
			res := save_request(&a, d, p, &w)
			plat.atomic_commit_fault = nil
			at, side, tm := so_disk(p), so_disk(aside), so_disk(tmp)
			// The new text is in a file, or the old file is whole under its own name.
			safe := at == "old\nNEW\n" || at == "old\n" || tm == "old\nNEW\n"
			said := res == .Saved || (at != "<missing>") || strings.contains(a.notice, "f.txt.newtpad~")
			ok := res == want && at == at_path && safe && said && d.modified == (res != .Saved) && (at == "<missing>" || tm == "<missing>")
			so_chk(bad, ok, fmt.tprintf("%s: %v, f.txt %q, the temp file %q, set aside %q, said: %q", label, res, at, tm, side, a.notice))
			if res == .Saved {return}
			// The next save, with nothing in the way.
			plat.drive_dialog_clear()
			again := save_request(&a, d, p, &w)
			// The temp file that was kept has done its work, and it is Newtpad's own.
			litter := strings.count(so_names(dir), "newtpad~")
			so_chk(bad, again == .Saved && so_disk(p) == "old\nNEW\n" && !d.modified && litter == 0, fmt.tprintf("%s, saved again: %v, %q, in the folder: %q", label, again, so_disk(p), so_names(dir)))
		}
		row(bad, "7a 1175, no rename either", 1175, 5, false, .Failed, "old\n")
		row(bad, "7b 1176, the rename works", 1176, 0, false, .Saved, "old\nNEW\n")
		row(bad, "7c 1176, no rename either", 1176, 5, false, .Failed, "<missing>")
		row(bad, "7d 1177, the rename works", 1177, 0, false, .Saved, "old\nNEW\n")
		row(bad, "7e 1177, no rename either", 1177, 32, false, .Failed, "<missing>")
		row(bad, "7f the rename is made and said to have failed", 87, 5, true, .Saved, "old\nNEW\n")
		{
			// The save fails that way again and again: one file has the newest text, and the
			// card names it. A file that somebody changed since is theirs.
			dir := so_dir("commit-2")
			p := so_join(dir, "f.txt")
			so_write(p, "old\n")
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p, "1\n")
			so_commit = {dst = p, code = 1176, move = 5}
			plat.atomic_commit_fault = so_commit_fault
			save_request(&a, d, p, &w)
			so_type(d, "2\n")
			save_request(&a, d, p, &w)
			so_type(d, "3\n")
			save_request(&a, d, p, &w)
			names := so_names(dir)
			one := so_disk(so_join(dir, names))
			so_chk(bad, one == "old\n1\n2\n3\n" && strings.contains(a.notice, names), fmt.tprintf("7g failed three times: in the folder %q with %q, said: %q", names, one, a.notice))
			_ = os.write_entire_file(so_join(dir, names), transmute([]u8)string("somebody's words"))
			plat.atomic_commit_fault = nil
			save_request(&a, d, p, &w)
			so_chk(bad, so_disk(p) == "old\n1\n2\n3\n" && so_disk(so_join(dir, names)) == "somebody's words", fmt.tprintf("7g ...changed by somebody, and then saved: in the folder %q", so_names(dir)))
			plat.file_delete(so_join(dir, names))
			// Newtpad's own writes (the session, a backup) try again by themselves. What was
			// there before is kept once; a file that never was leaves nothing.
			plat.file_delete(p)
			plat.atomic_commit_fault = so_commit_fault
			for _ in 0 ..< 3 {plat.file_write_atomic(p, transmute([]u8)string("own"))}
			never := so_names(dir)
			plat.atomic_commit_fault = nil
			so_write(p, "own, before")
			plat.atomic_commit_fault = so_commit_fault
			for _ in 0 ..< 3 {plat.file_write_atomic(p, transmute([]u8)string("own"))}
			plat.atomic_commit_fault = nil
			lost := so_names(dir)
			so_chk(bad, never == "" && so_disk(so_join(dir, lost)) == "own", fmt.tprintf("7g its own file, three failures: %q when none was there, %q when the old one is gone", never, lost))
			plat.file_delete(so_join(dir, lost))
		}
		{
			// "Access denied" from both steps: permissions, or a file that is open. The file
			// says which.
			p := so_join(so_dir("commit"), "denied.txt")
			so_write(p, "old\n")
			a: App
			w: plat.Window
			defer app_destroy(&a)
			d := so_open(&a, p, "NEW\n")
			plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return 5}
			save_request(&a, d, p, &w)
			free_ := strings.clone(a.notice, context.temp_allocator)
			held := plat.file_hold_readable_for_test(p)
			save_request(&a, d, p, &w)
			busy := strings.clone(a.notice, context.temp_allocator)
			plat.file_release_for_test(held)
			plat.atomic_commit_fault = nil
			so_chk(bad, strings.contains(free_, "may have the file open") && strings.contains(busy, "Another program has the file open") && so_disk(p) == "old\n", fmt.tprintf("7h error 5 twice: %q; and while a program has it open: %q", free_, busy))
		}
	}

	// --- 8. a file that cannot be read whole (F5) ---------------------------------------

	// The end of a frame, as far as notices go.
	@(private = "file")
	so_frame :: proc(a: ^App) {notice_tick(a, false)}

	// `p` must not open, and the card must say `say`.
	@(private = "file")
	so_refused_row :: proc(bad: ^int, label: string, a: ^App, p, say: string) {
		notice_next(a)
		tabs := app_live_count(a)
		opened := app_open_path(a, p)
		so_frame(a)
		so_chk(bad, !opened && app_live_count(a) == tabs && a.notice_kind == .Error && strings.contains(a.notice, filepath.base(p)) && strings.contains(a.notice, say) && len(a.notice_wait) == 0, fmt.tprintf("%s: opened %v (%d bytes on screen), %d new tab(s), said: %q", label, opened, app_active(a).pt.length, app_live_count(a) - tabs, a.notice))
	}

	@(private = "file")
	so_brief: rawptr

	@(private = "file")
	so_unreadable_part :: proc(bad: ^int) {
		fmt.println("-- 8. a file that cannot be read whole does not open as if it were --")
		dir := so_dir("unreadable")
		body := strings.repeat("0123456789abcde\n", 12_500, context.temp_allocator) // 200,000 bytes
		p := so_join(dir, "db.txt")
		so_write(p, body)
		a: App
		defer app_destroy(&a)
		app_new_scratch(&a)
		for r in ([][2]i64{{0, 10}, {100_000, 100}, {199_990, 10}}) {
			h, _ := plat.file_lock_range_for_test(p, r[0], r[1])
			so_refused_row(bad, fmt.tprintf("8a %d bytes locked at %d of %d", r[1], r[0], len(body)), &a, p, "locked a part of it")
			plat.file_release_for_test(h)
			for app_live_count(&a) > 1 {app_close(&a, a.active)}
		}
		{
			// A lock for a moment is no reason to refuse.
			so_brief, _ = plat.file_lock_range_for_test(p, 100_000, 100)
			th := thread.create_and_start(proc() {
				time.sleep(12 * time.Millisecond)
				plat.file_release_for_test(so_brief)
			})
			opened := app_open_path(&a, p)
			thread.join(th)
			thread.destroy(th)
			so_chk(bad, opened && so_text(app_active(&a)) == body, fmt.tprintf("8a locked for 12 ms: opened %v, whole", opened))
			for app_live_count(&a) > 1 {app_close(&a, a.active)}
		}
		d := so_open(&a, p)
		so_chk(bad, d != nil && so_text(d) == body, "8b the lock is gone: it opens, whole")
		{
			// The file grows and is locked: the tab's text stays, and is not called unsaved.
			h, _ := plat.file_lock_range_for_test(p, 100_000, 100)
			_ = plat.file_patch_for_test(p, i64(len(body)), transmute([]u8)string("GROWN\n"))
			st, changed := watch_poll(d.path, watch_stamp_of(d))
			if changed {doc_take_disk_report(d, st, nil)}
			kept := so_text(d) == body
			plat.file_release_for_test(h)
			reloaded := doc_reload(d)
			so_chk(bad, changed && kept && reloaded && so_text(d) == strings.concatenate({body, "GROWN\n"}, context.temp_allocator), fmt.tprintf("8c locked while it changes: the tab keeps its text %v (%d bytes); unlocked and reloaded: %v, %d bytes", kept, len(body), reloaded, d.pt.length))
		}
		// The disk or the network gives up in the middle, and no memory for all of it.
		q := so_join(dir, "disk.txt")
		so_write(q, body)
		plat.file_reader_fail_at = 150_000
		plat.file_reader_fail_code = 1117
		so_refused_row(bad, "8d a read error in the middle", &a, q, "could not give all of it (Windows error 1117)")
		reloaded, now := doc_reload(d), d.pt.length
		plat.file_reader_fail_code = 0
		so_chk(bad, !reloaded && now == len(body) + 6, fmt.tprintf("8d the tab that is open keeps its text: read again %v, %d bytes", reloaded, now))
	}

	// There is memory for the file and not for its text: refused, never a part of it.
	@(private = "file")
	so_open_memory_row :: proc(bad: ^int) {
		dir := so_dir("unreadable")
		for enc in ([]base.Encoding{.UTF8, .UTF16LE, .CP1252}) {
			// Characters that take more bytes in the tab than in the file.
			text := strings.repeat("\u4e2d\u6587\u4e2d\u6587\n" if enc != .CP1252 else "\u00e9\u00e8\u00e9\u00e8\n", 180_000 if enc != .CP1252 else 300_000, context.temp_allocator)
			p := so_join(dir, "mem.txt")
			so_write(p, string(so_encoded(text, enc, enc == .UTF16LE)))
			whole, _ := doc_open(p, enc)
			want := so_text(&whole)
			doc_close(&whole)
			opened, refused, wrong := 0, 0, 0
			for most := 64 * 1024; most <= 8 << 20; most *= 2 {
				small := So_Small{context.allocator, most}
				d := new(Document)
				why: plat.Open_Why
				ok: bool
				{
					context.allocator = {so_small_proc, &small}
					ok = doc_open_into(d, p, enc, &why)
				}
				switch {
				case ok && so_text(d) == want:
					opened += 1
				case !ok && why.err == .No_Memory:
					refused += 1
				case:
					if wrong == 0 {fmt.printfln("       requests over %d bytes refused: opened %v (%v), %d of %d bytes", most, ok, why, d.pt.length, len(want))}
					wrong += 1
				}
				if ok {doc_close(d)}
				free(d)
			}
			so_chk(bad, wrong == 0 && opened > 0 && refused > 0, fmt.tprintf("8d little memory, %v: whole %d time(s), refused %d, a part %d", enc, opened, refused, wrong))
		}
	}

	// A large file is read on demand, so its open cannot know everything. What it does
	// see is refused; what comes later is said, and nothing is tried over and over.
	@(private = "file")
	so_unreadable_large_part :: proc(bad: ^int) {
		dir := so_dir("unreadable")
		body := strings.repeat("0123456789abcde\n", 250_000, context.temp_allocator) // 4,000,000 bytes
		p := so_join(dir, "large.log")
		so_write(p, body)
		old := doc_source_threshold
		doc_source_threshold = 256 * 1024
		defer doc_source_threshold = old
		{
			a: App
			defer app_destroy(&a)
			app_new_scratch(&a)
			h, _ := plat.file_lock_range_for_test(p, 0, 10)
			so_refused_row(bad, "8e large, the beginning is locked", &a, p, "locked a part of it")
			plat.file_release_for_test(h)
			if app_live_count(&a) > 1 {app_close(&a, a.active)}
			h, _ = plat.file_lock_range_for_test(p, i64(len(body) - 5), 5)
			so_refused_row(bad, "8e large, the end is locked", &a, p, "locked a part of it")
			plat.file_release_for_test(h)
			if app_live_count(&a) > 1 {app_close(&a, a.active)}
			// One of the eight samples: the sniff for the encoding does not look there.
			at := i64(verify_regions(len(body))[2].off) + 100
			h, _ = plat.file_lock_range_for_test(p, at, 5)
			so_refused_row(bad, fmt.tprintf("8e large, a sample at %d is locked", at), &a, p, "locked a part of it")
			plat.file_release_for_test(h)
		}
		{
			// With a BOM there are no samples, so the open sees only the beginning. The
			// count of the lines finds it, and the next open knows it.
			q := so_join(dir, "large-bom.log")
			so_write(q, strings.concatenate({"\xef\xbb\xbf", body}, context.temp_allocator))
			a: App
			defer app_destroy(&a)
			app_new_scratch(&a)
			h, _ := plat.file_lock_range_for_test(q, i64(len(body) - 5), 5)
			d := so_open(&a, q)
			for k := 0; k < 400 && a.notice == ""; k += 1 {
				if d != nil && doc_fault_pending(d) {doc_recover_from_fault(d)}
				so_frame(&a)
				time.sleep(5 * time.Millisecond)
			}
			so_chk(bad, d != nil && d.fsrc != nil && d.recovered && strings.contains(a.notice, "cannot read all of large-bom.log"), fmt.tprintf("8e large with a BOM, the end is locked: marked %v, said: %q", d != nil && d.recovered, a.notice))
			so_refused_row(bad, "8e ...opened again", &a, so_join(so_dir("unreadable"), ".\\large-bom.log"), "locked a part of it")
			plat.file_release_for_test(h)
		}
		// Locked between the places that the open looks at (verify_regions).
		AT :: 3 * 64 * 1024 + 1000
		a: App
		w: plat.Window
		defer app_destroy(&a)
		app_new_scratch(&a)
		h, _ := plat.file_lock_range_for_test(p, AT, 10)
		d := so_open(&a, p)
		if d == nil {
			so_chk(bad, false, "8f large, a place in the middle is locked: it opens")
			plat.file_release_for_test(h)
			return
		}
		blocks := d.fsrc != nil
		doc_reload_count = 0
		cards := 0
		for _ in 0 ..< 40 { // forty frames: the background count of the lines finds the lock
			if doc_fault_pending(d) {doc_recover_from_fault(d)}
			was := a.notice
			so_frame(&a)
			if a.notice != "" && raw_data(a.notice) != raw_data(was) {cards += 1}
			time.sleep(5 * time.Millisecond)
		}
		so_chk(bad, blocks && doc_reload_count <= 1 && d.recovered && cards == 1 && len(a.notice_wait) == 0 && strings.contains(a.notice, "cannot read all of large.log") && strings.contains(a.notice, "locked a part of it") && so_labels(&a) == "Reload", fmt.tprintf("8f large, a place in the middle is locked: read again %d time(s) in 40 frames, marked %v, %d card(s): %q [%s]", doc_reload_count, d.recovered, cards, a.notice, so_labels(&a)))
		t: plat.Text
		foot := tab_note_says(d, &t)
		so_chk(bad, strings.contains(foot, "could not be read") && !strings.contains(foot, "changed on disk"), fmt.tprintf("8f ...the footer: %q", foot))
		so_type(d, "MINE\n")
		res := save_request(&a, d, p, &w)
		if question_active(&a) {
			// "Save over it" as well: there are holes in what it would write.
			so_answer(&a, .Other, &w)
		}
		plat.file_release_for_test(h)
		so_chk(bad, so_disk(p) == body && d.modified, fmt.tprintf("8g a save of it is refused (%v), the file is as it was %v, said: %q", res, so_disk(p) == body, a.notice))
		h, _ = plat.file_lock_range_for_test(p, AT, 10)
		b: App
		defer app_destroy(&b)
		app_new_scratch(&b)
		so_refused_row(bad, "8h opened again while it is locked", &b, p, "locked a part of it")
		plat.file_release_for_test(h)
		again := so_open(&b, p)
		whole := again != nil && doc_index_wait_for_test(again) && so_text(again) == body
		reloaded := doc_reload(d)
		so_chk(bad, whole && reloaded && doc_index_wait_for_test(d) && so_text(d) == body && !d.recovered && !d.modified, fmt.tprintf("8i the lock is gone: opened whole %v; the first tab, reloaded %v: whole %v, no mark left %v", whole, reloaded, so_text(d) == body, !d.recovered && !d.src_damaged))
	}

	@(private = "file")
	doc_index_wait_for_test :: proc(d: ^Document) -> bool {
		for _ in 0 ..< 400 {
			if doc_index_done(d) {return true}
			if doc_fault_pending(d) {return false}
			time.sleep(5 * time.Millisecond)
		}
		return false
	}

	// --- 9. every failed open says so (F6) -------------------------------------------------

	@(private = "file")
	so_open_says_part :: proc(bad: ^int) {
		fmt.println("-- 9. a file that does not open: the reason, on every way in --")
		dir := so_dir("opens")
		a: App
		w: plat.Window
		t: plat.Text
		defer app_destroy(&a)
		app_new_scratch(&a)
		gone := so_join(dir, "not-there.txt")
		plat.file_delete(gone)
		so_refused_row(bad, "9a not there", &a, gone, "There is no file with this name")
		so_refused_row(bad, "9a its folder is not there", &a, so_join(dir, "no-folder\\x.txt"), "folder is not there")
		so_refused_row(bad, "9a a folder", &a, so_dir("opens"), "It is a folder")
		so_refused_row(bad, "9a a name that Windows refuses", &a, so_join(dir, "what?.txt"), "does not allow this name")
		busy, denied := so_join(dir, "busy.txt"), so_join(dir, "denied.txt")
		so_write(busy, "text\n")
		so_write(denied, "text\n")
		h, _ := plat.file_hold_for_test(busy, false)
		so_refused_row(bad, "9a open in another program, shared with nobody", &a, busy, "Another program has it open")
		plat.file_permissions_for_test(denied, "D:P(D;;FR;;;WD)(A;;FA;;;WD)")
		so_refused_row(bad, "9a no permission", &a, denied, "do not have permission")
		{
			// Ctrl+O.
			notice_next(&a)
			plat.drive_dialog_clear()
			plat.drive_dialog_queue(.Open_File, "ok", busy)
			command_dispatch(.Tab_Open, {}, &a, &w, &t, 10)
			so_frame(&a)
			so_chk(bad, strings.contains(a.notice, "busy.txt") && strings.contains(a.notice, "Another program has it open") && len(a.notice_wait) == 0, fmt.tprintf("9b Ctrl+O: %q", a.notice))
		}
		{
			// A link in a text, Recent Files and Reopen Closed Tab: one card, not two.
			notice_next(&a)
			text := strings.concatenate({"see ", busy, " there"}, context.temp_allocator)
			ls := links_scan(text)
			if len(ls) == 1 {link_follow(&a, &t, &w, app_active(&a), text, ls[0])}
			so_frame(&a)
			one := len(ls) == 1 && strings.contains(a.notice, "busy.txt") && strings.contains(a.notice, "Another program has it open") && len(a.notice_wait) == 0
			so_chk(bad, one, fmt.tprintf("9c a link: %q, %d waiting", a.notice, len(a.notice_wait)))
			notice_next(&a)
			recent_open(&a, busy, false)
			so_frame(&a)
			one = strings.contains(a.notice, "busy.txt") && strings.contains(a.notice, "Another program has it open") && len(a.notice_wait) == 0
			so_chk(bad, one, fmt.tprintf("9c Recent Files: %q, %d waiting", a.notice, len(a.notice_wait)))
			notice_next(&a)
			append(&a.closed, Closed_Tab{path = strings.clone(gone)})
			command_dispatch(.Reopen_Closed_Tab, {}, &a, &w, &t, 10)
			so_frame(&a)
			one = strings.contains(a.notice, "not-there.txt") && strings.contains(a.notice, "There is no file with this name") && len(a.notice_wait) == 0
			so_chk(bad, one, fmt.tprintf("9c Reopen Closed Tab: %q, %d waiting", a.notice, len(a.notice_wait)))
		}
		{
			// A drop or many launches at once: every file that can open does, one card for
			// the rest, and the first file is in front.
			notice_next(&a)
			paths := make([dynamic]string, context.temp_allocator)
			append(&paths, gone)
			for k in 0 ..< 40 {
				q := so_join(dir, fmt.tprintf("many-%02d.txt", k))
				so_write(q, fmt.tprintf("%d\n", k))
				append(&paths, q)
				if k == 20 {append(&paths, busy)}
			}
			append(&paths, denied)
			append(&paths, so_join(dir, "what?.txt"))
			tabs := app_live_count(&a)
			app_consume_open_requests(&a, paths[:])
			so_frame(&a)
			so_chk(bad, app_live_count(&a) == tabs + 40 && filepath.base(app_active(&a).path) == "many-00.txt", fmt.tprintf("9d 44 files, 4 of them bad: %d opened, in front %q", app_live_count(&a) - tabs, filepath.base(app_active(&a).path)))
			n := a.notice
			so_chk(bad, a.notice_kind == .Error && len(a.notice_wait) == 0 && strings.contains(n, "4 files") && strings.contains(n, "not-there.txt") && strings.contains(n, "busy.txt") && strings.contains(n, "denied.txt"), fmt.tprintf("9d ...said once: %q", n))
			notice_next(&a)
			so_frame(&a)
			so_chk(bad, a.notice == "", "9d ...and not again in the next frame")
		}
		plat.file_release_for_test(h)
		plat.file_permissions_for_test(denied, SO_ALL)
	}

	// --- 10. any number of files at once (F6) ------------------------------------------------

	// What the frame loop does with the queue, for as many frames as it takes.
	@(private = "file")
	so_queue_frames :: proc(a: ^App, w: ^plat.Window) -> (frames: int) {
		for w.open_count > 0 && frames < 100 {
			reqs: [plat.OPEN_QUEUE]string
			app_consume_open_requests(a, reqs[:plat.window_open_requests(w, reqs[:])])
			plat.window_clear_open_requests(w)
			frames += 1
		}
		return
	}

	@(private = "file")
	so_queue_part :: proc(bad: ^int) {
		fmt.println("-- 10. many files at once --")
		dir := so_dir("queue")
		w := plat.window_create("saveopentest", 400, 300) // driven and hidden: never shown
		if w == nil || w.hwnd == nil {
			so_chk(bad, false, "10 a hidden window")
			return
		}
		// One path is longer than 1,024 characters.
		deep := dir
		for _ in 0 ..< 11 {
			deep = so_join(deep, strings.repeat("d", 95, context.temp_allocator))
			plat.dir_create(deep)
		}
		long := so_join(deep, "long.txt")
		plat.file_make_for_test(long, "long\n")
		paths := make([dynamic]string, context.temp_allocator)
		for k in 0 ..< 40 {
			p := so_join(dir, fmt.tprintf("drop-%02d \u4e2d.txt", k))
			so_write(p, "x\n")
			append(&paths, p)
		}
		append(&paths, long)
		{
			a: App
			defer app_destroy(&a)
			app_new_scratch(&a)
			dropped := plat.drop_files_for_test(w, paths[:])
			frames := so_queue_frames(&a, w)
			so_chk(bad, dropped && app_live_count(&a) == 1 + 41 && app_active(&a).path == paths[0] && frames == 1, fmt.tprintf("10a 41 files dropped, one with a path of %d characters: %d opened in %d frame(s), in front %q", len(long), app_live_count(&a) - 1, frames, filepath.base(app_active(&a).path)))
			has_long := false
			for d in a.docs {if d != nil && d.path == long {has_long = true}}
			so_chk(bad, has_long, "10a the long path is one of them")
		}
		{
			a: App
			defer app_destroy(&a)
			app_new_scratch(&a)
			took := 0
			for p in paths {took += plat.hand_over_for_test(w, p)}
			so_queue_frames(&a, w)
			so_chk(bad, took == len(paths) && app_live_count(&a) == 1 + 41, fmt.tprintf("10b 41 launches before the next frame: %d taken, %d opened", took, app_live_count(&a) - 1))
		}
		{
			// More than one frame takes: the rest stays, in order, and so does a path that
			// arrives while a frame has the queue.
			names := make([dynamic]string, context.temp_allocator)
			for k in 0 ..< 2_500 {append(&names, fmt.tprintf("C:\\x\\%04d.txt", k))}
			plat.drop_files_for_test(w, names[:])
			got := make([dynamic]string, context.temp_allocator)
			frames := 0
			for w.open_count > 0 && frames < 10 {
				reqs: [plat.OPEN_QUEUE]string
				for p in reqs[:plat.window_open_requests(w, reqs[:])] {append(&got, strings.clone(p, context.temp_allocator))}
				if frames == 0 {
					plat.hand_over_for_test(w, "C:\\x\\late.txt")
					append(&names, "C:\\x\\late.txt")
				}
				plat.window_clear_open_requests(w)
				frames += 1
			}
			same := len(got) == len(names)
			for p, i in got {if same && p != names[i] {same = false}}
			so_chk(bad, same, fmt.tprintf("10c %d paths and one that arrives late: %d taken in %d frame(s), in order %v", len(names), len(got), frames, same))
		}
	}

	// --- 11. a large file written in place, at the same size, under the first edit (D-16) ----

	// The bytes of the other program can get into the copy of the original that the
	// first edit starts: nothing has read that place before, so nothing can tell. The
	// save must ask then, whether or not the watcher was faster.
	@(private = "file")
	so_same_size_part :: proc(bad: ^int) {
		fmt.println("-- 11. a large file changed in place, at the same size, right after the first edit --")
		dir := so_dir("same-size")
		body := strings.repeat("0123456789abcde\n", 250_000, context.temp_allocator)
		old := doc_source_threshold
		doc_source_threshold = 256 * 1024
		defer doc_source_threshold = old
		AT :: 3 * 64 * 1024 + 1000
		for reported in ([]bool{false, true}) {
			p := so_join(dir, "same.log")
			so_write(p, body)
			a: App
			w: plat.Window
			defer app_destroy(&a)
			app_new_scratch(&a)
			// The count of the lines waits, so that no hash of the place is there yet.
			plat.thread_main_for_test()
			so_hold_reads = true
			plat.file_source_io_hook = proc(fs: ^plat.File_Source) {
				for so_hold_reads && fs != nil && plat.thread_is_other_for_test() {time.sleep(time.Millisecond)}
			}
			d := so_open(&a, p, "MINE\n")
			blocks := d != nil && d.fsrc != nil
			wrote := plat.file_patch_for_test(p, AT, transmute([]u8)string("THEIRS"))
			doc_pin_poll(d) // the frame after the edit starts the copy
			so_hold_reads = false
			secured := doc_pin_settle(d)
			plat.file_source_io_hook = nil
			theirs := strings.contains(so_text(d), "THEIRS")
			if reported {
				st, changed := watch_poll(d.path, watch_stamp_of(d))
				if changed {doc_take_disk_report(d, st, nil)}
			}
			plat.drive_dialog_clear()
			plat.drive_dialog_queue(.Confirm_Question, "hold", "")
			res := save_request(&a, d, p, &w)
			disk := so_disk(p)
			untouched := len(disk) == len(body) && disk[AT:][:6] == "THEIRS"
			so_chk(bad, blocks && wrote && res == .Asked && (so_kind(&a) == .Save_Changed || so_kind(&a) == .Save_Damaged) && untouched, fmt.tprintf("11 the watcher was first %v: the copy worked %v, their bytes are in the tab %v; Ctrl+S: %v, %v; the file is as they left it %v", reported, secured, theirs, res, so_kind(&a), untouched))
		}
	}

	@(private = "file")
	so_hold_reads: bool
}
