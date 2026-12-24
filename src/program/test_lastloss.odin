#+build-project-name !product
// Layer: program -- `lastlosstest`: small ways to lose a text, or to be told something
// about it that is not so. One part for each. The dispatch arm is in test_modes.odin.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ll_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ll_dir: string // heap: this run's own folder

	@(private = "file")
	ll_path :: proc(name: string) -> string {return fmt.tprintf("%s\\%s", ll_dir, name)}

	@(private = "file")
	ll_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}

	@(private = "file")
	ll_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	@(private = "file")
	ll_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	@(private = "file")
	ll_app :: proc(restore := true) -> ^App {
		a := new(App)
		a.settings = settings_default()
		a.settings.restore_session = restore
		menu_init(&a.menu)
		return a
	}

	// A start over the store as it is.
	@(private = "file")
	ll_start :: proc(restore := true) -> (a: ^App, sweep: bool) {
		a = ll_app(restore)
		st := session_start_restore(a, restore)
		return a, !st.had_session || st.restored
	}

	@(private = "file")
	ll_end :: proc(a: ^App) {
		app_destroy(a)
		free(a)
	}

	@(private = "file")
	ll_open :: proc(a: ^App, p: string) -> ^Document {
		d := new(Document)
		if !doc_open_into(d, p) {return nil}
		app_activate(a, app_add(a, d))
		return d
	}

	// The tabs that have `text` in them, and the text of the last one.
	@(private = "file")
	ll_tabs_with :: proc(a: ^App, text: string) -> (n: int, whole: string) {
		for d in a.docs {
			if d == nil {continue}
			if t := ll_text(d); strings.contains(t, text) {
				n += 1
				whole = t
			}
		}
		return
	}

	// An empty store for the next part.
	@(private = "file")
	ll_fresh :: proc() {
		dir, _ := session_dir()
		for sub in ([]string{"backups", RECOVERED_DIR}) {
			names, _ := plat.dir_entries(pjoin({dir, sub}), context.temp_allocator)
			for n in names {plat.file_delete(pjoin({dir, sub, n}))}
		}
		plat.file_delete(pjoin({dir, "session.txt"}))
		session_store_reset(dir)
	}

	// 1. A large file goes away before its copy is done: what was typed is kept.
	@(private = "file")
	ll_pieces_part :: proc(bad: ^int) {
		fmt.println("-- 1: a large file goes away under the first edits --")
		ll_fresh()
		doc_source_threshold, doc_pin_disabled = 1, true
		defer doc_source_threshold, doc_pin_disabled = plat.FILE_SOURCE_THRESHOLD, false
		a := ll_app()
		p := ll_path("big.log")
		ll_write(p, strings.repeat("0123456789 a line of the log\n", 9000, context.temp_allocator))
		d := ll_open(a, p)
		doc_index_start(d)
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		one: [64]u8
		base.pt_read(&d.pt, 0, one[:])
		type_at :: proc(d: ^Document, at: int, s: string) {
			d.cursor, d.anchor = at, at
			doc_insert_text(d, transmute([]u8)s)
		}
		type_at(d, d.pt.length - 100, "typed near the end, line one\r\nand two é") // its surroundings were never read
		type_at(d, 40, "typed near the start")
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
		ll_write(p, "theirs\n")
		_ = ll_text(d)
		if doc_fault_pending(d) {doc_recover_from_fault(d)}
		pieces_frame(a)
		note := tab_note_of(d, .Damaged, a)
		said := strings.contains(note.text, "What you typed is in the Recovered folder")
		ll_chk(bad, d.src_damaged && pieces_held(d) && said, fmt.tprintf("the texts are in a file (damaged %v, kept %v) and the tab says so: %q", d.src_damaged, pieces_held(d), note.text))
		body := ll_disk(d.pieces_file)
		ok := strings.contains(body, "typed near the start") && strings.contains(body, "and two é") && strings.contains(body, "a line of the log\n0123456789") && strings.contains(body, "in 2 places") && !strings.contains(body, "\x00")
		ll_chk(bad, ok, fmt.tprintf("each with its place and what can still be read around it:\n%s", body))

		// The person types on, and is asked before the tab closes.
		type_at(d, 0, "and later ")
		question_ask(a, Question{kind = .Close_Tab}, d)
		v := question_view(a, question_head(a))
		ll_chk(bad, strings.contains(ll_disk(d.pieces_file), "and later ") && strings.contains(v.body, PIECES_STAY), fmt.tprintf("typed after that: in the file too; the question: %q", v.body))
		question_drop_all(a)

		// Another program holds that file: another one gets the text.
		asks :: proc(a: ^App, d: ^Document) -> bool { // does the question say that the text stays?
			question_ask(a, Question{kind = .Close_Tab}, d)
			defer question_drop_all(a)
			return strings.contains(question_view(a, question_head(a)).body, PIECES_STAY)
		}
		hold, hok := plat.file_hold_for_test(d.pieces_file, false)
		type_at(d, 0, "SECOND ")
		stays := asks(a, d)
		ll_chk(bad, hok && stays && strings.contains(ll_disk(d.pieces_file), "SECOND "), "its file is held by another program: the text is in a new one, and the question says that it stays")
		plat.file_release_for_test(hold)
		// Nothing can be written there at all: the question does not say that it stays, and
		// the write is tried again.
		root, _ := session_root()
		rdir, away := pjoin({root, RECOVERED_DIR}), pjoin({root, "recovered-away"})
		moved := os.rename(rdir, away) == nil
		ll_write(rdir, "in the way")
		type_at(d, 0, "THIRD ")
		stays = asks(a, d)
		told := strings.contains(tab_note_of(d, .Damaged, a).text, "What you typed is in the Recovered folder")
		plat.file_delete(rdir)
		back := os.rename(away, rdir) == nil
		d.pieces_at = {} // two seconds go by
		pieces_frame(a)
		ll_chk(bad, moved && back && !stays && !told && asks(a, d) && strings.contains(ll_disk(d.pieces_file), "THIRD "), fmt.tprintf("nothing can be written there: the question says that it stays: %v, the tab: %v; written when it can be", stays, told))
		close_now(a, a.active)
		ll_end(a)

		b, _ := ll_start(false)
		n, whole := ll_tabs_with(b, "typed near the start")
		ll_chk(bad, n >= 1 && strings.contains(whole, "THIRD "), fmt.tprintf("the next start opens it, also with Restore session off (%d tabs)", n))
		ll_end(b)

		// A save of the whole text: nothing is missing any more, and the file goes.
		ll_fresh()
		a = ll_app()
		ll_write(p, strings.repeat("0123456789 a line of the log\n", 9000, context.temp_allocator))
		d = ll_open(a, p)
		type_at(d, 0, "x")
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
		ll_write(p, "theirs\n")
		_ = ll_text(d)
		if doc_fault_pending(d) {doc_recover_from_fault(d)}
		pieces_frame(a)
		file := strings.clone(d.pieces_file, context.temp_allocator)
		had, _ := plat.path_exists(file)
		doc_select_all(d)
		doc_insert_text(d, transmute([]u8)string("all of it new"))
		d.pt.fault = false
		err := doc_save_err(d, ll_path("elsewhere.txt"))
		still, _ := plat.path_exists(file)
		ll_chk(bad, had && file != "" && err == .None && !still, fmt.tprintf("a save of a whole text (%v) takes the file away (there before %v, after %v)", err, had, still))
		ll_end(a)
	}

	// 2. Another program replaced a clean large file, and a person types a word.
	@(private = "file")
	ll_typed_part :: proc(bad: ^int) {
		fmt.println("-- 2: a word typed into a large file that was replaced --")
		ll_fresh()
		doc_source_threshold = 1
		defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
		a := ll_app()
		defer ll_end(a)
		p := ll_path("replaced.log")
		ll_write(p, strings.repeat("an old line\n", 9000, context.temp_allocator))
		d := ll_open(a, p)
		d.cursor, d.anchor = 24, 24
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
		theirs := strings.repeat("the new text\n", 9000, context.temp_allocator)
		ll_write(ll_path("next"), theirs)
		plat.file_delete(p)
		os.rename(ll_path("next"), p)
		w: plat.Window
		for r in "hel" {
			editor_input_rune(a, d, nil, r)
			disk_remade_settle(a) // the frame ends
		}
		command_dispatch(.Backspace, {}, a, &w, nil, 20)
		disk_remade_settle(a)
		editor_input_rune(a, d, nil, 'y')
		disk_remade_settle(a)
		same := ll_text(d) == theirs && !d.modified
		ll_chk(bad, same && a.notice_kind == .Error && strings.has_suffix(a.notice, ": hey"), fmt.tprintf("no letter is in the new text (%v), and the card has them: %q", same, a.notice))
		plat.drive_clip_set("")
		cmd := notice_run(a, 0)
		ll_chk(bad, cmd == .Table_Copy_Lost, fmt.tprintf("its button copies them (%v)", cmd))
		a.typed.last = {} // a second goes by
		editor_input_rune(a, d, nil, 'x')
		ll_chk(bad, d.modified && d.pt.length == len(theirs) + 1, fmt.tprintf("after a pause a letter is text again (%d bytes)", d.pt.length))
	}

	@(private = "file")
	ll_untitled :: proc(a: ^App, text: string) -> ^Document {
		app_new_scratch(a)
		d := app_active(a)
		doc_insert_text(d, transmute([]u8)text)
		return d
	}

	@(private = "file")
	ll_backups :: proc() -> string {
		dir, _ := session_dir()
		names, _ := plat.dir_entries(pjoin({dir, "backups"}), context.temp_allocator)
		sb := strings.builder_make(context.temp_allocator)
		for n in names {strings.write_string(&sb, ll_disk(pjoin({dir, "backups", n})))}
		return strings.to_string(sb)
	}

	// 3. What a question says about a text and what is on the disk are the same.
	@(private = "file")
	ll_words_part :: proc(bad: ^int) {
		fmt.println("-- 3: a text that was thrown away, and one that was kept --")
		dir, _ := session_dir()
		answer :: proc(a: ^App, d: ^Document) {
			for x, i in a.docs {if x == d {app_activate(a, i)}}
			question_ask(a, Question{kind = .Close_Tab}, d)
			q := question_head(a)^
			question_run(a, &q, .Other, nil)
			question_drop_all(a)
		}
		for restore in ([]bool{false, true}) {
			// The start did not restore a session that is there: no sweep.
			ll_fresh()
			ll_write(pjoin({dir, "session.txt"}), "newtpad-session 6\nactive 0\nseq 5\n")
			a, sweep := ll_start(restore)
			gone := ll_untitled(a, "thrown away")
			ll_untitled(a, "still here")
			session_save(a, sweep)
			both := ll_backups()
			answer(a, gone)
			// session.txt cannot be written from here on, or the process ends: it still names both.
			now := ll_backups()
			ll_end(a)
			b, _ := ll_start(!restore)
			n, _ := ll_tabs_with(b, "thrown away")
			k, _ := ll_tabs_with(b, "still here")
			ll_chk(bad, strings.contains(both, "thrown away") && now == "still here" && n == 0 && k == 1, fmt.tprintf("Restore session %v, Close without saving: the backup goes with the answer (%q), and the text does not come back (%d); the other does (%d)", restore, now, n, k))
			ll_end(b)
		}
		{
			ll_fresh()
			a, sweep := ll_start(true)
			p := ll_path("clean.txt")
			ll_write(p, "a file\n")
			ll_open(a, p)
			ll_untitled(a, "kept at the close")
			risks := session_keep(a, true, sweep)
			session_save(a, sweep)
			ll_end(a)
			for start in 1 ..= 2 {
				b, sw := ll_start(false)
				n, _ := ll_tabs_with(b, "kept at the close")
				f, _ := ll_tabs_with(b, "a file")
				ll_chk(bad, len(risks) == 0 && n == 1 && f == 0 && (start == 2 || strings.has_prefix(b.notice, "Restore session is off, but there was 1")), fmt.tprintf("kept without a question, then Restore session off: start %d opens the text (%d) and not the file (%d): %q", start, n, f, b.notice))
				session_save(b, sw)
				ll_end(b)
			}
		}
	}

	// 4. A saved text does not come back as an older, unsaved one.
	@(private = "file")
	ll_saved_part :: proc(bad: ^int) {
		fmt.println("-- 4: a save, and the process ends before the next autosave --")
		limit := backup_max
		defer backup_max = limit
		for grown in ([]bool{false, true}) {
			ll_fresh()
			a, sweep := ll_start()
			p := ll_path("saved.txt")
			ll_write(p, "one\n")
			d := ll_open(a, p)
			doc_insert_text(d, transmute([]u8)string("typed "))
			session_save(a, sweep)
			doc_insert_text(d, transmute([]u8)string("and more "))
			if grown { // over the limit now: the older backup stays named
				backup_max = 12
				session_save(a, sweep)
			}
			err := doc_save_err(d, p)
			ll_end(a) // killed: no session.txt after the save
			backup_max = limit
			b, _ := ll_start()
			n, whole := ll_tabs_with(b, "typed")
			o := app_active(b)
			ll_chk(bad, err == .None && n == 1 && whole == "typed and more one\n" && !doc_unsaved(o), fmt.tprintf("over the limit %v: %d tab, %q, unsaved %v", grown, n, whole, doc_unsaved(o)))
			ll_end(b)
		}
	}

	// 6. Half a surrogate pair, and a clipboard that refuses.
	@(private = "file")
	ll_half_part :: proc(bad: ^int) {
		fmt.println("-- 6: half a character, and a copy that fails --")
		ll_fresh()
		a := ll_app()
		defer ll_end(a)
		ACCENTS :: "\u00e9\u00e9\u00e9\u00e9 \u00e9\u00e9\u00e9\u00e9 \u00e9\u00e9\u00e9\u00e9 \u00e9\u00e9\u00e9\u00e9"
		p := ll_path("half.txt")
		ll_write(p, "\xFF\xFEa\x00\x3D\xD8b\x00") // UTF-16: a, half a pair, b
		d := ll_open(a, p)
		d.cursor, d.anchor = 1, 1
		doc_set_encoding(d, .UTF8)
		res := save_request(a, d, p, nil)
		q := question_head(a)
		body := question_view(a, q).body if q != nil else ""
		ll_chk(bad, res == .Asked && strings.has_prefix(body, "1 character in half.txt has no UTF-8 form") && ll_disk(p)[0] == 0xFF, fmt.tprintf("saved as UTF-8: asked first (%v): %q", res, body))
		if q != nil {
			ans := q^
			question_run(a, &ans, .Primary, nil)
			question_drop_all(a)
		}
		got := strings.trim_prefix(ll_disk(p), "\xEF\xBB\xBF")
		ll_chk(bad, got == "a\uFFFDb" && ll_text(d) == got && !d.modified && d.cursor == 1, fmt.tprintf("...and written as it said: %q", got))
		doc_undo(d)
		ll_chk(bad, save_request(a, d, p, nil) == .Asked, "an undo brings the half back: asked again")
		question_drop_all(a)
		// Windows-1252 first, and "Save as UTF-8" is the answer: UTF-8 does not have it either.
		ll_write(p, "\xFF\xFEa\x00\x3D\xD8b\x00")
		d = ll_open(a, p)
		doc_set_encoding(d, .CP1252)
		save_request(a, d, p, nil)
		first := question_head(a)^
		first.target = strings.clone(first.target, context.temp_allocator)
		question_drop_all(a) // the pump takes it out before it runs
		question_run(a, &first, .Primary, nil)
		second := len(a.question.queue) > 0 && a.question.queue[len(a.question.queue) - 1].enc == .UTF8
		ll_chk(bad, second && ll_disk(p)[0] == 0xFF, "from Windows-1252 to UTF-8: asked about UTF-8 too, before anything is written")
		question_drop_all(a)
		// A UTF-8 file that has such bytes already is written as it was.
		ll_write(p, "a\xED\xA0\xBDb " + ACCENTS)
		d = ll_open(a, p)
		doc_insert_text(d, transmute([]u8)string("x"))
		res = save_request(a, d, p, nil)
		ll_chk(bad, d.enc == .UTF8 && res == .Saved && ll_disk(p) == "xa\xED\xA0\xBDb " + ACCENTS, fmt.tprintf("a UTF-8 file with those bytes: no question (%v)", res))

		w: plat.Window
		a.menu.target = {surface = .Tab, doc_gen = d.gen, epoch = d.offset_epoch}
		plat.clip_test_max_bytes = 1
		command_dispatch(.Tab_Copy_Path, {}, a, &w, nil, 20)
		ll_chk(bad, app_error_active(a) && a.notice != "Path copied.", fmt.tprintf("Copy file path, and the clipboard refuses: %q", a.notice))
		plat.clip_test_max_bytes = 0
	}

	// 7. The Undo of a replace in two tabs, one of them typed in since.
	@(private = "file")
	ll_replaced_part :: proc(bad: ^int) {
		fmt.println("-- 7: Undo of a replace in two tabs --")
		ll_fresh()
		a := ll_app()
		defer ll_end(a)
		tabs: [2]^Document
		for &d, i in tabs {
			d = ll_untitled(a, fmt.tprintf("one %d", i))
			before := d.state_id
			p := find_replace_begin(d, -1)
			doc_replace_range(d, 0, 3, transmute([]u8)string("two"))
			find_replace_end(d, &p)
			_ = replace_undo_add(a, d, before, len(a.replaced) == 0)
		}
		d := tabs[1]
		d.cursor, d.anchor = d.pt.length, d.pt.length
		doc_insert_text(d, transmute([]u8)string(" typed"))
		replace_undo_run(a)
		ll_chk(bad, ll_text(tabs[0]) == "one 0" && ll_text(d) == "two 1 typed" && strings.has_prefix(a.notice, "The replace was not undone in \u201ctwo 1 typed\u201d"), fmt.tprintf("%q, %q, said: %q", ll_text(tabs[0]), ll_text(d), a.notice))
	}

	// 8. What is typed in a cell that is still open is in the backup and in the crash journal.
	@(private = "file")
	ll_cell_part :: proc(bad: ^int) {
		fmt.println("-- 8: a table cell that is still open --")
		Row :: struct {
			name, file, want: string,
			crash, below:     bool,
		}
		for r in ([]Row {
				{"backup", "a,b\n1,2\n3,4\n", "a,b\n\"x, y\",2\n3,4\n", false, false},
				{"crash", "a,b\n1,2\n3,4\n", "a,b\n\"x, y\",2\n3,4\n", true, false},
				{"backup, the empty row", "a,b\n1,2\n", "a,b\n1,2\n\"x, y\",\n", false, true},
				{"crash, the empty row", "a,b\n1,2\n", "a,b\n1,2\n\"x, y\",\n", true, true},
			}) {
			ll_fresh()
			a, sweep := ll_start()
			p := ll_path("cells.csv")
			ll_write(p, r.file)
			d := ll_open(a, p)
			d.table = true
			at := Table_Pos{p = 4, col = 0}
			if r.below {at = {p = d.pt.length, col = 0, below = true}}
			f := table_field_at_pos(d, at)
			table_edit_begin(d, at, f.s, f.e, f.val)
			session_save(a, sweep)
			clear(&d.table_edit_buf)
			append(&d.table_edit_buf, "x, y")
			steps, rev := len(d.undo), d.revision
			if r.crash {
				emergency_prepare(a)
				cell_out_make(d) // the frame's end
				emergency_write(a)
				emergency_close()
			} else {
				session_save(a, sweep)
			}
			same := d.table_editing && len(d.undo) == steps && d.revision == rev && !d.modified && ll_text(d) == r.file
			ll_end(a) // the process ends
			b, _ := ll_start()
			n, whole := ll_tabs_with(b, "x, y")
			ll_chk(bad, same && n == 1 && whole == r.want && doc_unsaved(app_active(b)) && ll_disk(p) == r.file, fmt.tprintf("%s: the document is as it was (%v), and the next start has %q in %d tab", r.name, same, whole, n))
			ll_end(b)
		}
		// Esc: the value goes from the backup with the next save of the session.
		ll_fresh()
		a, sweep := ll_start()
		p := ll_path("cells.csv")
		ll_write(p, "a,b\n1,2\n")
		d := ll_open(a, p)
		d.table = true
		f := table_field_at_pos(d, {p = 4, col = 1})
		table_edit_begin(d, {p = 4, col = 1}, f.s, f.e, f.val)
		append(&d.table_edit_buf, "typed")
		session_save(a, sweep)
		had := strings.contains(ll_backups(), "typed")
		table_edit_cancel(d)
		session_save(a, sweep)
		ll_chk(bad, had && ll_backups() == "" && !doc_unsaved(d), fmt.tprintf("Esc: it was in the backup (%v), and is not any more", had))
		ll_end(a)
	}

	// 9. The store of a window that is gone, which cannot be removed: its tabs come once.
	@(private = "file")
	ll_store_part :: proc(bad: ^int) {
		fmt.println("-- 9: a store that has to stay --")
		ll_fresh()
		dir, _ := session_dir()
		store := pjoin({dir, "windows", "4000000001"})
		plat.dir_create(pjoin({dir, "windows"}))
		plat.dir_create(store)
		plat.dir_create(pjoin({store, "backups"}))
		ll_write(pjoin({store, "session.txt"}), "newtpad-session 6\nactive 0\n0 0 0 0 0 0 0 0 0 0 0 0 - 0 \nseq 77\n")
		ll_write(pjoin({store, "backups", "backup-0"}), "torn off")
		stray := pjoin({store, "backups", "backup-5"})
		ll_write(stray, "held by another program")
		held := plat.lock_take(stray)
		for start in 1 ..= 3 {
			a, sweep := ll_start()
			n, _ := ll_tabs_with(a, "torn off")
			ex, _ := plat.path_exists(stray)
			ll_chk(bad, held != nil && ex && n == 1, fmt.tprintf("start %d: the store is there (%v), its text in %d tab", start, ex, n))
			session_save(a, sweep)
			ll_end(a)
		}
		plat.lock_drop(held)
		a, sweep := ll_start()
		session_save(a, sweep)
		n, _ := ll_tabs_with(a, "torn off")
		k, _ := ll_tabs_with(a, "held by another")
		ex, _ := plat.path_exists(store)
		ll_chk(bad, n == 1 && k == 1 && !ex, fmt.tprintf("let go: %d and %d tab, the store is gone (%v)", n, k, !ex))
		ll_end(a)
	}

	// 10. An allocator that refuses one request of the program's own code. Not the platform's:
	// the look-up of the store's folder is there.
	@(private = "file")
	Ll_Refuse :: struct {
		backing: mem.Allocator,
	}
	@(private = "file")
	ll_heap, ll_temp: Ll_Refuse
	@(private = "file")
	ll_at, ll_asked: int
	@(private = "file")
	ll_refuse_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		r := (^Ll_Refuse)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if size > 0 && !strings.contains(loc.file_path, "/platform/") {
				ll_asked += 1
				if ll_asked == ll_at {return nil, .Out_Of_Memory}
			}
		}
		return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
	}

	// Is each text in a backup that session.txt names?
	@(private = "file")
	ll_named_all :: proc(n: int, cell: string) -> (missing: int) {
		dir, _ := session_dir()
		nums, _ := session_named_numbers(dir)
		sb := strings.builder_make(context.temp_allocator)
		for k in nums {fmt.sbprintf(&sb, "%s|", ll_disk(backup_path(pjoin({dir, "backups"}), k)))}
		all := strings.to_string(sb)
		for i in 0 ..< n {if !strings.contains(all, fmt.tprintf("text %d.", i)) {missing += 1}}
		if !strings.contains(all, cell) {missing += 1}
		return
	}

	@(private = "file")
	ll_refused_part :: proc(bad: ^int) {
		fmt.println("-- 10: a save of the session with a cell open, each request for memory refused once --")
		ll_fresh()
		a, sweep := ll_start()
		defer ll_end(a)
		N :: 18 // the list of the numbers grows once
		for i in 0 ..< N {ll_untitled(a, fmt.tprintf("text %d.", i))}
		p := ll_path("refused.csv")
		ll_write(p, "a,b\n1,2\n")
		d := ll_open(a, p)
		d.table = true
		f := table_field_at_pos(d, {p = 4, col = 0})
		table_edit_begin(d, {p = 4, col = 0}, f.s, f.e, f.val)
		append(&d.table_edit_buf, ", typed") // in quotes, so it takes memory of its own
		session_save(a, sweep)
		before := ll_named_all(N, "1, typed")
		wrong, first, asked := 0, 0, 0
		for at := 1; at < 4000; at += 1 {
			d.cell_out.whole, d.cell_out.id = false, 0 // as if the frame had not made it
			ll_heap, ll_temp = {context.allocator}, {context.temp_allocator}
			{
				context.allocator = {ll_refuse_proc, &ll_heap}
				context.temp_allocator = {ll_refuse_proc, &ll_temp}
				ll_at, ll_asked = at, 0
				session_save(a, sweep)
				asked = ll_asked
				ll_at, ll_asked = 0, 0
			}
			if m := ll_named_all(N, "1, typed"); m > 0 {
				wrong += 1
				if first == 0 {first = at}
				for x in a.docs {if x != nil {x.backup_good = false}}
				session_save(a, sweep)
			}
			if at > asked {break}
		}
		ll_chk(bad, before == 0 && asked > 20 && wrong == 0, fmt.tprintf("%d requests: %d of them, refused, took a text away (the first: %d)", asked, wrong, first))
	}

	// 11. The commit of a cell finds another file. The keys after it are not for that one.
	@(private = "file")
	ll_cell_lost_part :: proc(bad: ^int) {
		fmt.println("-- 11: a cell that could not be written, and typing goes on --")
		ll_fresh()
		doc_source_threshold = 1
		defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
		a := ll_app()
		defer ll_end(a)
		p := ll_path("replaced.csv")
		ll_write(p, strings.repeat("name,town\n", 9000, context.temp_allocator))
		d := ll_open(a, p)
		d.table = true
		at := Table_Pos{p = 10, col = 0}
		f := table_field_at_pos(d, at)
		table_edit_begin(d, at, f.s, f.e, f.val)
		clear(&d.table_edit_buf)
		append(&d.table_edit_buf, "My value")
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
		theirs := strings.repeat("four,five\n", 9000, context.temp_allocator)
		ll_write(ll_path("next.csv"), theirs)
		plat.file_delete(p)
		os.rename(ll_path("next.csv"), p)
		table_accept(a, d, .Down, 10)
		for r in "567" {
			table_char(a, d, r, 10)
			table_lost_tick(a) // the frame ends
			disk_remade_settle(a)
		}
		table_edit_settle(d)
		same := ll_text(d) == theirs && !d.modified
		// Two cards, and each button copies its own text.
		got: [2]string
		for i in 0 ..< 2 {
			if !app_error_active(a) {break}
			id := a.notice_id
			w: plat.Window
			if cmd := notice_run(a, 0); cmd != .None {command_dispatch(cmd, {}, a, &w, nil, 10)}
			t, _ := plat.clipboard_get_text(nil, context.temp_allocator)
			got[0 if id == .Cell_Lost else 1] = t
		}
		ll_chk(bad, same && got == {"My value", "567"}, fmt.tprintf("no key is in the new file (%v); the cards copy %q", same, got))
		a.typed.last = {} // a second goes by
		table_char(a, d, '8', 10)
		ll_chk(bad, d.table_editing && strings.has_suffix(string(d.table_edit_buf[:]), "8"), fmt.tprintf("after a pause a key goes into the cell again: %q", string(d.table_edit_buf[:])))
		// Lost on the way to another tab: when the person comes back, the first key counts.
		table_edit_cancel(d)
		app_new_scratch(a)
		a.typed.gen = 0
		table_lose(d, transmute([]u8)string("left behind"))
		table_lost_tick(a) // the frame ends, with the other tab in front
		table_lost_hold(a, d)
		ll_chk(bad, a.typed.gen == 0, "lost on the way to another tab: no key is held later, back in that one")
	}

	// 12. Three deletes of a backup that would be one too many.
	@(private = "file")
	ll_last_copy_part :: proc(bad: ^int) {
		fmt.println("-- 12: a backup that is the only copy stays --")
		{ // Typed while the save runs beside the window.
			ll_fresh()
			a, sweep := ll_start()
			p := ll_path("beside.txt")
			ll_write(p, "file\n")
			d := ll_open(a, p)
			doc_insert_text(d, transmute([]u8)string("one "))
			wait := g_save_wait_ms
			g_save_wait_ms = 1
			ll_gate = true
			save_run_hook = proc(pos: int) {for intrinsics.atomic_load(&ll_gate) {time.sleep(time.Millisecond)}}
			w: plat.Window
			res := save_request(a, d, p, &w)
			doc_insert_text(d, transmute([]u8)string("newer "))
			session_save(a, sweep)
			intrinsics.atomic_store(&ll_gate, false)
			for t := time.tick_now(); save_run_any() && time.duration_seconds(time.tick_since(t)) < 6; {
				save_run_frame(a, &w)
				time.sleep(time.Millisecond)
			}
			save_run_hook = nil
			g_save_wait_ms = wait
			disk := ll_disk(p)
			ll_end(a) // killed
			b, _ := ll_start()
			n, whole := ll_tabs_with(b, "newer")
			ll_chk(bad, res == .Running && disk == "one file\n" && n == 1 && whole == "one newer file\n", fmt.tprintf("typed while the save ran (%v, the file is %q), then a kill: %q", res, disk, whole))
			ll_end(b)
		}
		{ // A crash journal that has the text of one tab and not of the other, Restore session off.
			ll_fresh()
			a, sweep := ll_start()
			torn := ll_untitled(a, "its autosave only")
			ll_untitled(a, "in the journal")
			session_save(a, sweep)
			emergency_prepare(a)
			torn.pt.length -= 1 // the crash came in the middle of an edit
			wrote := emergency_write(a)
			torn.pt.length += 1
			emergency_close()
			ll_end(a)
			b, _ := ll_start(false)
			n, _ := ll_tabs_with(b, "its autosave only")
			k, _ := ll_tabs_with(b, "in the journal")
			ll_chk(bad, wrote && n == 1 && k == 1, fmt.tprintf("a journal without the text of one tab: that one comes from its backup (%d), the other from the journal (%d)", n, k))
			ll_end(b)
		}
		{ // Reload, and there is nothing to read.
			ll_fresh()
			a, sweep := ll_start()
			p := ll_path("reload.txt")
			ll_write(p, "file\n")
			d := ll_open(a, p)
			doc_insert_text(d, transmute([]u8)string("typed "))
			session_save(a, sweep)
			plat.file_delete(p)
			res := reload_discarding(a, d)
			ll_chk(bad, !res && strings.contains(ll_backups(), "typed file"), fmt.tprintf("a reload that fails (%v): the backup is still there", !res))
			ll_end(a)
		}
	}
	@(private = "file")
	ll_gate: bool

	last_loss_test :: proc() -> int {
		bad := 0
		ll_dir = fmt.aprintf("%s\\newtpad-lastloss-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(ll_dir)
		ll_pieces_part(&bad)
		ll_typed_part(&bad)
		ll_words_part(&bad)
		ll_saved_part(&bad)
		ll_half_part(&bad)
		ll_replaced_part(&bad)
		ll_cell_part(&bad)
		ll_store_part(&bad)
		ll_refused_part(&bad)
		ll_cell_lost_part(&bad)
		ll_last_copy_part(&bad)
		free_all(context.temp_allocator)
		plat.dir_remove_all(ll_dir)
		fmt.println("lastlosstest:", "all ok" if bad == 0 else fmt.tprintf("%d FAIL", bad))
		return bad
	}
}
