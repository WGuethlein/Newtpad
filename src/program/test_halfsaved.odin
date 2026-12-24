#+build-project-name !product
// Layer: program -- `halfsavedtest` (save and open paths, review 1): a write into the
// file that stopped in the middle, and everything a person can do after it. The file on
// disk is damaged then, and one whole text of it stays in the Recovered folder until a
// save of that file has gone through. The rows of what cannot damage a file at all are
// here too. Helpers in test_saveopen.odin; the dispatch arm in test_modes.odin.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	// An empty store of its own for one row, and a folder for its files.
	@(private = "file")
	hs_store :: proc(name: string) -> (files: string) {
		store := fmt.aprintf("%s\\%s", so_root, name)
		plat.dir_create(store)
		os.set_env("NEWTPAD_SESSION_DIR", store)
		files = strings.concatenate({store, "\\files"})
		plat.dir_create(files)
		return
	}

	// `f.txt` with a second name, `g.txt`.
	@(private = "file")
	hs_pair :: proc(dir, body: string) -> (p, other: string) {
		p, other = strings.clone(so_join(dir, "f.txt")), strings.clone(so_join(dir, "g.txt"))
		plat.file_delete(other)
		so_write(p, body)
		plat.file_hard_link_for_test(other, p)
		return
	}

	// A save of `d` as `path` that stops at its second piece.
	@(private = "file")
	hs_stop :: proc(a: ^App, d: ^Document, path: string) -> Save_Result {
		w: plat.Window
		so_fault = {step = "write", n = 1, code = 1117}
		plat.in_place_fault = so_fault_proc
		defer plat.in_place_fault = nil
		return save_request(a, d, path, &w)
	}

	// A tab with the old text on disk and the new one in it, stopped.
	@(private = "file")
	hs_stopped :: proc(a: ^App, p: string) -> ^Document {
		d := so_open(a, p)
		doc_select_all(d)
		doc_insert_text(d, transmute([]u8)so_new_text(true))
		hs_stop(a, d, p)
		return d
	}

	// The files in the Recovered folder that hold exactly `body`, and how many there are.
	@(private = "file")
	hs_copies :: proc(body: string) -> (whole, all: int, name: string) {
		dir, _ := recovered_dir()
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		for n in names {
			all += 1
			if so_disk(so_join(dir, n)) == body {
				whole += 1
				name = n
			}
		}
		return
	}

	@(private = "file")
	hs_said :: proc(a: ^App) -> string {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, a.notice)
		for w in a.notice_wait {fmt.sbprintf(&sb, " | %s", w.text)}
		return strings.to_string(sb)
	}

	@(private = "file")
	hs_body :: proc(a: ^App) -> string {
		q := question_head(a)
		return question_view(a, q).body if q != nil else "(no question)"
	}

	@(private = "file")
	Hs_Start :: struct {
		a:     ^App,
		tabs:  int, // with a text or a path
		whole: int, // ...that hold `want`
		said:  string,
	}

	// The next start of the window.
	@(private = "file")
	hs_start :: proc(want: string, restore := true) -> (r: Hs_Start) {
		r.a = new(App)
		r.a.settings.restore_session = restore
		app_new_scratch(r.a)
		session_start_restore(r.a, restore)
		notice_tick(r.a, false)
		for d in r.a.docs {
			if d == nil || (d.path == "" && d.pt.length == 0) {continue}
			r.tabs += 1
			if so_text(d) == want {r.whole += 1}
		}
		r.said = strings.clone(hs_said(r.a), context.temp_allocator)
		return
	}

	@(private = "file")
	hs_end :: proc(r: Hs_Start) {
		app_destroy(r.a)
		free(r.a)
	}

	// Does `said` name the damaged file and the place of the whole text?
	@(private = "file")
	hs_names :: proc(said: string) -> bool {return strings.contains(said, "f.txt is damaged") && strings.contains(said, "whole text")}

	half_saved_test :: proc() -> int {
		bad := 0
		fmt.println("halfsavedtest:")
		root, _ := session_dir()
		so_root = fmt.aprintf("%s\\halfsaved-%d", root, os.get_pid())
		plat.dir_create(so_root)
		home := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		if !plat.drive_enable(fmt.tprintf("halfsaved-%d", plat.drive_pid()), true) {
			fmt.println("  FAIL drive_enable")
			return 1
		}
		hs_close_part(&bad)
		hs_typed_into_mix(&bad)
		hs_copies_part(&bad)
		hs_other_file_part(&bad)
		hs_end_part(&bad)
		hs_start_part(&bad)
		hs_avoid_part(&bad)
		hs_rules_part(&bad)
		hs_fit_part(&bad)
		hs_damaged_text_part(&bad)
		hs_outside_part(&bad)
		hs_corner_part(&bad)
		hs_delete_part(&bad)
		plat.drive_dialog_clear()
		return bad
	}

	// --- the answers of a person after a stopped write ---------------------------------

	@(private = "file")
	hs_close_part :: proc(bad: ^int) {
		fmt.println("-- 1. whatever the person answers, one whole text stays on disk --")
		after := so_new_text(true)
		Way :: enum {Close, Close_Autosaved, Reload, Reload_Autosaved, Reopen}
		for way in Way {
			dir := hs_store(fmt.tprintf("answer-%v", way))
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			d := hs_stopped(a, p)
			said := strings.clone(a.notice, context.temp_allocator)
			if way == .Close_Autosaved || way == .Reload_Autosaved {session_save(a)}
			// The card says where the text is, and there it is.
			_, _, name0 := hs_copies(after)
			card := strings.contains(said, "damaged") && strings.contains(said, "Recovered folder") && name0 != ""
			ans := Question_Answer.Primary
			switch way {
			case .Close, .Close_Autosaved:
				request_close_tab(a, a.active, &w)
				ans = .Other
			case .Reload, .Reload_Autosaved:
				command_dispatch(.Reload, {}, a, &w, nil, 10)
			case .Reopen:
				question_ask(a, Question{kind = .Reopen_Encoding, enc = .CP1252}, d)
			}
			body := strings.clone(hs_body(a), context.temp_allocator)
			tells := strings.contains(body, "damaged") && strings.contains(body, "Recovered folder")
			so_answer(a, ans, &w)
			session_save(a)
			whole, all, name := hs_copies(after)
			mix := so_what(p, so_old_text(), after)
			so_chk(bad, card && tells && mix == "a mix" && whole == 1 && all == 1, fmt.tprintf("1a %v: the card is true %v; asked %q; the file has %s, whole copies %d of %d", way, card, body, mix, whole, all))
			app_destroy(a)
			free(a)
			// The next start says it again, and opens nothing the person let go of.
			r := hs_start(after)
			so_chk(bad, hs_names(r.said) && strings.contains(r.said, "Recovered folder") && name != "" && r.whole == 0, fmt.tprintf("1b %v, the next start: %d tab(s) with that text, said: %q", way, r.whole, r.said))
			// The whole text saved over the file ends it.
			ed := so_open(r.a, p)
			doc_select_all(ed)
			doc_insert_text(ed, transmute([]u8)after)
			res := save_request(r.a, ed, p, &w)
			_, left, _ := hs_copies(after)
			hs_end(r)
			r = hs_start(after)
			so_chk(bad, res == .Saved && so_disk(p) == after && left == 0 && !strings.contains(r.said, "damaged"), fmt.tprintf("1c %v, saved: %v, copies left %d; the start after that says %q", way, res, left, r.said))
			hs_end(r)
		}
	}

	// The backup had the whole text, and the person let go of it. Then they type into the
	// damaged one: that tab has unsaved text too, and it is not the whole text.
	@(private = "file")
	hs_typed_into_mix :: proc(bad: ^int) {
		for closed in ([]bool{true, false}) {
			dir := hs_store(fmt.tprintf("typed-%v", closed))
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			d := hs_stopped(a, p)
			session_save(a)
			if closed {
				request_close_tab(a, a.active, &w)
				so_answer(a, .Other, &w)
				d = so_open(a, p)
			} else {
				command_dispatch(.Reload, {}, a, &w, nil, 10)
				so_answer(a, .Primary, &w)
			}
			opened := strings.contains(hs_said(a), "f.txt is damaged") || !closed
			so_type(d, "typed into it")
			session_save(a)
			app_destroy(a)
			free(a)
			r := hs_start(so_new_text(true))
			so_chk(bad, opened && hs_names(r.said) && strings.contains(r.said, "Recovered folder") && !strings.contains(r.said, "Its tab"), fmt.tprintf("1d closed and opened again %v (told then %v), and typed into: %q", closed, opened, r.said))
			hs_end(r)
		}
	}

	// --- one copy for each file --------------------------------------------------------

	@(private = "file")
	hs_copies_part :: proc(bad: ^int) {
		fmt.println("-- 2. one copy for each file, with the newest whole text --")
		{
			dir := hs_store("tries")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			d := hs_stopped(a, p)
			ok := true
			for k in 0 ..< 3 {
				so_type(d, fmt.tprintf("line %d\n", k))
				if k == 1 {session_save(a)}
				hs_stop(a, d, p)
				whole, all, _ := hs_copies(so_text(d))
				ok = ok && whole == 1 && all == 1
			}
			so_chk(bad, ok, fmt.tprintf("2a each failed try leaves one copy, of the newest text: %q", so_recovered()))
			// The next copy cannot be written: the one that is there stays.
			held := strings.clone(so_text(d), context.temp_allocator)
			so_type(d, "one more\n")
			recovered, _ := recovered_dir()
			plat.file_permissions_for_test(recovered, SO_NO_NEW_FILES)
			res := save_request(a, d, p, &w)
			plat.file_permissions_for_test(recovered, SO_ALL)
			whole, all, _ := hs_copies(held)
			so_chk(bad, res == .Failed && whole == 1 && all == 1, fmt.tprintf("2b no new copy possible: %v, the older one stays %v", res, whole == 1))
			// Refused before the first byte: the file is still damaged, the text is kept.
			so_fault = {step = "open", n = 0, code = 32}
			plat.in_place_fault = so_fault_proc
			res = save_request(a, d, p, &w)
			plat.in_place_fault = nil
			whole, all, _ = hs_copies(so_text(d))
			so_chk(bad, res == .Failed && whole == 1 && all == 1 && so_what(p, so_old_text(), so_new_text(true)) == "a mix", fmt.tprintf("2c a try that is refused at once: %v, whole copies of the newest text %d of %d", res, whole, all))
			res = save_request(a, d, p, &w)
			want := strings.clone(so_text(d), context.temp_allocator)
			_, all, _ = hs_copies(want)
			session_save(a)
			app_destroy(a)
			free(a)
			r := hs_start(want)
			so_chk(bad, res == .Saved && so_disk(p) == want && all == 0 && r.tabs == 1 && r.said == "", fmt.tprintf("2d then it is saved: %v, copies left %d, the next start has %d tab(s) and says %q", res, all, r.tabs, r.said))
			hs_end(r)
		}
		{
			// The other name of the file, in another tab, repairs it as well.
			dir := hs_store("other-name")
			p, q := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			hs_stopped(a, p)
			d2 := so_open(a, q)
			doc_select_all(d2)
			doc_insert_text(d2, transmute([]u8)string("short\n"))
			res := save_request(a, d2, q, &w)
			_, all, _ := hs_copies("")
			so_chk(bad, res == .Saved && so_disk(p) == "short\n" && all == 0, fmt.tprintf("2e saved through its other name: %v, copies left %d", res, all))
			app_destroy(a)
			free(a)
		}
		{
			// The person takes the copy away: Newtpad names it no more.
			dir := hs_store("removed")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			hs_stopped(a, p)
			_, _, name := hs_copies(so_new_text(true))
			recovered, _ := recovered_dir()
			plat.file_delete(so_join(recovered, name))
			request_close_tab(a, a.active, &w)
			body := strings.clone(hs_body(a), context.temp_allocator)
			so_answer(a, .Other, &w)
			app_destroy(a)
			free(a)
			r := hs_start("")
			so_chk(bad, !strings.contains(body, "Recovered folder") && !strings.contains(r.said, "Recovered folder"), fmt.tprintf("2f the person removed the copy: asked %q, the next start says %q", body, r.said))
			hs_end(r)
		}
		{
			// Another program writes a file of its own there: nothing is said to be damaged,
			// and the text comes back beside it.
			dir := hs_store("repaired")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			hs_stopped(a, p)
			app_destroy(a)
			free(a)
			so_write_keep(p, "from a backup\n")
			r := hs_start(so_new_text(true))
			so_chk(bad, !strings.contains(r.said, "damaged") && r.whole == 1, fmt.tprintf("2g repaired by another program: the text comes back in %d tab(s), said: %q", r.whole, r.said))
			hs_end(r)
		}
	}

	// --- Save As into another file that stops ------------------------------------------

	@(private = "file")
	hs_other_file_part :: proc(bad: ^int) {
		fmt.println("-- 3. a Save As into another file that stops says nothing about the tab's own --")
		dir := hs_store("other-file")
		p, _ := hs_pair(dir, so_old_text())
		mine := strings.clone(so_join(dir, "mine.txt"))
		so_write(mine, "mine\n")
		after := so_new_text(true)
		a := new(App)
		w: plat.Window
		d := so_open(a, mine)
		doc_select_all(d)
		doc_insert_text(d, transmute([]u8)after)
		hs_stop(a, d, p)
		request_close_tab(a, a.active, &w)
		body := strings.clone(hs_body(a), context.temp_allocator)
		so_answer(a, .Cancel, &w)
		for len(d.undo) > 0 {doc_undo(d)}
		clean := !d.modified && so_text(d) == "mine\n"
		for len(d.redo) > 0 {doc_redo(d)}
		res := save_request(a, d, mine, &w)
		session_save(a)
		whole, all, _ := hs_copies(after)
		so_chk(bad, clean && !strings.contains(body, "damaged") && res == .Saved && so_disk(mine) == after && whole == 1 && all == 1, fmt.tprintf("3a all undone, the tab is its own file again %v; asked %q; saved there: %v; the other file's copy stays %v", clean, body, res, whole == 1))
		app_destroy(a)
		free(a)
		r := hs_start(after)
		so_chk(bad, hs_names(r.said), fmt.tprintf("3b the next start: %q", r.said))
		hs_end(r)
	}

	// --- the window closes with a stopped write -----------------------------------------

	@(private = "file")
	hs_end_part :: proc(bad: ^int) {
		fmt.println("-- 4. the window closes, and starts again --")
		after := so_new_text(true)
		for restore in ([]bool{true, false}) {
			dir := hs_store(fmt.tprintf("window-%v", restore))
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			d := hs_stopped(a, p)
			a.settings.restore_session = restore
			settings_save(a.settings)
			if !restore {so_type(d, "typed after it\n")}
			want := strings.clone(so_text(d))
			risks := session_keep(a, true, true, !restore) // off: a sign-out, where nobody can be asked
			session_save(a)
			whole, all, name := hs_copies(want)
			app_destroy(a)
			free(a)
			r := hs_start(want, restore)
			// One tab with the text. Which one, the card says.
			where_ := strings.contains(r.said, "Its tab has") if restore else strings.contains(r.said, "“Recovered” tab has")
			so_chk(bad, len(risks) == 0 && whole == 1 && all == 1 && r.whole == 1 && hs_names(r.said) && where_, fmt.tprintf("4 restore session %v: at risk %d, whole copies %d of %d; the next start has it in %d tab(s) and says %q", restore, len(risks), whole, all, r.whole, r.said))
			w: plat.Window
			// The text of that tab goes over the file, and the card is not said again.
			for t in r.a.docs {
				if t == nil || so_text(t) != want {continue}
				res := save_request(r.a, t, p, &w)
				if question_active(r.a) {so_answer(r.a, .Other, &w)}
				session_save(r.a)
				_, all, _ = hs_copies(want)
				so_chk(bad, so_disk(p) == want && all == 0, fmt.tprintf("4 ...saved over the file: %v, right %v, copies left %d (%q)", res, so_disk(p) == want, all, name))
				break
			}
			hs_end(r)
			r = hs_start(want, restore)
			so_chk(bad, !strings.contains(r.said, "damaged"), fmt.tprintf("4 ...the start after that says %q", r.said))
			hs_end(r)
		}
	}

	// --- the next start after the process ended -----------------------------------------

	@(private = "file")
	hs_start_part :: proc(bad: ^int) {
		fmt.println("-- 5. a text that is too large to open again, and a tab that is edited --")
		after := so_new_text(true)
		{
			dir := hs_store("large")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			hs_stopped(a, p)
			app_destroy(a)
			free(a)
			_, _, name := hs_copies(after)
			most := backup_max
			backup_max = 1 << 20
			r := hs_start(after)
			hs_end(r)
			r2 := hs_start(after)
			backup_max = most
			open_ := false
			for act in r2.a.notice_acts {open_ = open_ || act.label == HALF_OPEN_LABEL}
			so_chk(bad, hs_names(r.said) && name != "" && strings.contains(r.said, "Recovered folder") && strings.contains(r.said, "too large") && !strings.contains(r.said, "could not be opened") && r2.said == r.said && open_, fmt.tprintf("5a over the limit: %q, a button to open the copy %v", r.said, open_))
			hs_end(r2)
		}
		{
			// The tab of the copy is edited: its text is in the session from then on, and the
			// older text does not come back beside it.
			dir := hs_store("edited")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			hs_stopped(a, p)
			app_destroy(a)
			free(a)
			r := hs_start(after)
			first := r.whole
			names := hs_names(r.said) && strings.contains(r.said, "“Recovered” tab has")
			for t in r.a.docs {
				if t != nil && t.path == "" && t.pt.length > 0 {so_type(t, "more\n")}
			}
			session_save(r.a)
			hs_end(r)
			r = hs_start(strings.concatenate({after, "more\n"}, context.temp_allocator))
			whole, _, _ := hs_copies(after)
			so_chk(bad, first == 1 && names && r.whole == 1 && r.tabs == 1 && whole == 1 && hs_names(r.said), fmt.tprintf("5b its tab edited: %d tab(s) at the first start, then %d of %d; the copy stays %v; said: %q", first, r.whole, r.tabs, whole == 1, r.said))
			// Closed without saving: the copy stays, and is said.
			w: plat.Window
			for t, i in r.a.docs {
				if t != nil && t.path == "" && t.pt.length > 0 {request_close_tab(r.a, i, &w)}
			}
			so_answer(r.a, .Other, &w)
			session_save(r.a)
			hs_end(r)
			r = hs_start(after)
			whole, _, _ = hs_copies(after)
			so_chk(bad, whole == 1 && r.whole == 0 && hs_names(r.said), fmt.tprintf("5c closed without saving: the copy stays %v, said: %q", whole == 1, r.said))
			hs_end(r)
		}
		{
			// Three damaged files are three cards.
			dir := hs_store("three")
			for n in ([]string{"one.txt", "two.txt", "three.txt"}) {
				sub := so_join(dir, n)
				plat.dir_create(sub)
				q, twin := so_join(sub, n), so_join(sub, "twin")
				so_write(q, so_old_text())
				plat.file_hard_link_for_test(twin, q)
				a := new(App)
				hs_stopped(a, q)
				app_destroy(a)
				free(a)
			}
			r := hs_start(after)
			so_chk(bad, r.whole == 3 && strings.count(r.said, " is damaged") == 3 && strings.contains(r.said, "one.txt is") && strings.contains(r.said, "two.txt is") && strings.contains(r.said, "three.txt is"), fmt.tprintf("5d three files: %d tab(s), said: %q", r.whole, r.said))
			hs_end(r)
		}
		{
			// A clean tab whose file cannot be read at the start.
			dir := hs_store("clean")
			p := so_join(dir, "locked.txt")
			so_write(p, "text\n")
			gone := so_join(dir, "gone.txt")
			so_write(gone, "text\n")
			a := new(App)
			so_open(a, p)
			so_open(a, gone)
			session_save(a)
			app_destroy(a)
			free(a)
			plat.file_delete(gone)
			h, _ := plat.file_lock_range_for_test(p, 0, 100)
			r := hs_start("")
			plat.file_release_for_test(h)
			so_chk(bad, strings.contains(r.said, "Could not open 2 files") && strings.contains(r.said, "locked.txt: partly locked") && strings.contains(r.said, "gone.txt: not there"), fmt.tprintf("5e clean tabs whose files cannot be read: %q", r.said))
			hs_end(r)
		}
	}

	// --- what need not damage a file ----------------------------------------------------

	// Refuses every request from number `from` on, or only that one.
	@(private = "file")
	Hs_Count :: struct {
		under:    mem.Allocator,
		n, from:  int,
		only_one: bool,
	}

	@(private = "file")
	hs_count_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		s := (^Hs_Count)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			s.n += 1
			if s.n == s.from || (s.n > s.from && !s.only_one) {return nil, .Out_Of_Memory}
		}
		return s.under.procedure(s.under.data, mode, size, alignment, old, old_size, loc)
	}

	@(private = "file")
	hs_held: rawptr
	@(private = "file")
	hs_th: ^thread.Thread
	@(private = "file")
	hs_path: string

	@(private = "file")
	hs_avoid_part :: proc(bad: ^int) {
		fmt.println("-- 6. a write that cannot be finished does not begin --")
		dir := hs_store("avoid")
		row :: proc(bad: ^int, label: string, a: ^App, d: ^Document, p, before: string, release: proc()) {
			w: plat.Window
			res := save_request(a, d, p, &w)
			same := so_disk(p) == before
			said := strings.clone(a.notice, context.temp_allocator)
			_, all, _ := hs_copies("")
			release()
			again := save_request(a, d, p, &w)
			so_chk(bad, res == .Failed && same && strings.contains(said, "Another program has the file open") && all == 0 && again == .Saved && !question_active(a) && so_disk(p) == so_text(d), fmt.tprintf("%s: %v, the file is as it was %v, copies %d, said: %q; without it: %v", label, res, same, all, said, again))
		}
		for longer in ([]bool{false, true}) {
			// Mapped: Windows cuts no file under a mapping, and lets it grow.
			before := so_old_text()
			p, _ := hs_pair(dir, before)
			a := new(App)
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)so_new_text(longer))
			hs_held = plat.file_map_for_test(p)
			if longer {
				w: plat.Window
				res := save_request(a, d, p, &w)
				so_chk(bad, hs_held != nil && res == .Saved && so_disk(p) == so_text(d), fmt.tprintf("6a mapped by a reader, a longer text: %v", res))
				plat.file_unmap_for_test(hs_held)
			} else {
				row(bad, "6a mapped by a reader, a shorter text", a, d, p, before, proc() {plat.file_unmap_for_test(hs_held)})
			}
			app_destroy(a)
			free(a)
		}
		for off in ([]i64{0, 2 << 20}) {
			before := so_old_text()
			p, _ := hs_pair(dir, before)
			a := new(App)
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)so_new_text(false))
			hs_held, _ = plat.file_lock_shared_for_test(p, off, 100)
			row(bad, fmt.tprintf("6b a reader has locked 100 bytes at %d", off), a, d, p, before, proc() {plat.file_release_for_test(hs_held)})
			app_destroy(a)
			free(a)
		}
		for in_the_middle in ([]bool{false, true}) {
			// A lock that is there for a moment: before the save, or taken while it writes.
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)so_new_text(false))
			hs_held, hs_th, hs_path = nil, nil, p
			lock :: proc() {
				hs_held, _ = plat.file_lock_shared_for_test(hs_path, 2 << 20, 100)
				hs_th = thread.create_and_start(proc() {
					time.sleep(45 * time.Millisecond)
					plat.file_release_for_test(hs_held)
				})
			}
			if in_the_middle {
				plat.in_place_fault = proc(step: string, n: int) -> u32 {
					if step == "write" && n == 1 {lock()}
					return 0
				}
			} else {
				lock()
			}
			res := save_request(a, d, p, &w)
			plat.in_place_fault = nil
			thread.join(hs_th)
			thread.destroy(hs_th)
			so_chk(bad, hs_held != nil && res == .Saved && so_disk(p) == so_text(d), fmt.tprintf("6c locked for 45 ms, in the middle of the write %v: %v, said: %q", in_the_middle, res, a.notice))
			app_destroy(a)
			free(a)
		}
		// Every request for memory refused in turn: alone, and with all after it.
		text := strings.repeat("ab\u4e2d\U0001F600 line\n", 200_000, context.temp_allocator)
		for enc in ([]base.Encoding{.UTF8, .UTF16LE, .CP1252}) {
			for only_one in ([]bool{true, false}) {
				p, _ := hs_pair(dir, "")
				d := new(Document)
				doc_from_content_into(d, transmute([]u8)strings.clone(text), p, enc)
				before := strings.repeat("old\n", 1_100_000, context.temp_allocator)
				mixed, saved, rows := 0, 0, 0
				for from := 1; from < 400; from += 1 {
					so_write_keep(p, before)
					c := Hs_Count{context.allocator, 0, from, only_one}
					ct := Hs_Count{context.temp_allocator, 0, from, only_one}
					err: plat.Write_Error
					{
						context.allocator = {hs_count_proc, &c}
						err = doc_save_err(d, p)
					}
					disk := so_disk(p)
					full := string(so_encoded(text, enc, d.had_bom)) // a save can add the mark
					rows += 1
					if err == .None {saved += 1}
					if !((err == .None && disk == full) || (err != .None && disk == before)) {mixed += 1}
					if c.n < from {break} // the save asked for less than that
					_ = ct
				}
				so_chk(bad, mixed == 0 && saved > 0, fmt.tprintf("6d %v, a request refused (alone %v): %d places, saved %d, the file neither old nor new %d", enc, only_one, rows, saved, mixed))
				doc_close(d)
				free(d)
			}
		}
	}

	// --- rules that the review's planted bugs broke unseen --------------------------------

	@(private = "file")
	hs_copy_patched: bool

	@(private = "file")
	hs_rules_part :: proc(bad: ^int) {
		fmt.println("-- 7. single rules --")
		dir := hs_store("rules")
		{
			// V1: the bytes that come back from the copy are not the ones that went in.
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			w: plat.Window
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)so_new_text(false))
			save_copy_hook = proc(copy_path: string) {hs_copy_patched = plat.file_patch_for_test(copy_path, 1_500_000, transmute([]u8)string("another program"))}
			res := save_request(a, d, p, &w)
			save_copy_hook = nil
			so_chk(bad, hs_copy_patched && res == .Failed && d.modified, fmt.tprintf("7a the copy is changed on the way: %v, unsaved %v, the file has %s", res, d.modified, so_what(p, so_old_text(), so_new_text(false))))
			res = save_request(a, d, p, &w)
			so_chk(bad, res == .Saved && so_disk(p) == so_new_text(false), fmt.tprintf("7a ...and then not: %v", res))
			app_destroy(a)
			free(a)
		}
		{
			// V3 and V7: the room was made and then refused.
			before := so_old_text()
			p, _ := hs_pair(dir, before)
			a := new(App)
			w: plat.Window
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)so_new_text(true))
			was := plat.file_stamp(p)
			time.sleep(20 * time.Millisecond)
			so_fault = {step = "grown", n = 0, code = 112}
			plat.in_place_fault = so_fault_proc
			res := save_request(a, d, p, &w)
			plat.in_place_fault = nil
			now := plat.file_stamp(p)
			length := now.size == i64(len(before))
			again := save_request(a, d, p, &w)
			so_chk(bad, so_fault.hits > 0 && res == .Failed && length && so_what(p, before, so_new_text(true)) == "new", fmt.tprintf("7b no room after all: %v, its old length is back %v", res, length))
			so_chk(bad, now.mtime != was.mtime && again == .Saved && !question_active(a), fmt.tprintf("7c Newtpad's own time on it (%v) is no change to ask about: %v", now.mtime != was.mtime, again))
			app_destroy(a)
			free(a)
		}
		{
			// The same over the size where a new time alone is a change: below it the bytes
			// are compared, and they are the same.
			before := strings.repeat("0123456789abcde\n", 1_100_000, context.temp_allocator)
			p, _ := hs_pair(dir, before)
			a := new(App)
			w: plat.Window
			d := so_open(a, p, "one line more\n")
			was := plat.file_stamp(p)
			time.sleep(20 * time.Millisecond)
			so_fault = {step = "grown", n = 0, code = 112}
			plat.in_place_fault = so_fault_proc
			res := save_request(a, d, p, &w)
			plat.in_place_fault = nil
			now := plat.file_stamp(p)
			again := save_request(a, d, p, &w)
			so_chk(bad, d.fsrc != nil && now.size >= plat.FILE_SOURCE_THRESHOLD && now.mtime != was.mtime && res == .Failed && again == .Saved && !question_active(a), fmt.tprintf("7c ...nor for a file of %d MB: %v, then %v", now.size >> 20, res, again))
			app_destroy(a)
			free(a)
		}
		{
			// V5: a reparse point that is no link.
			p := so_join(dir, "cloud.txt")
			so_write(p, "text\n")
			made := plat.file_reparse_for_test(p)
			t := plat.save_target(p)
			l := so_join(dir, "real-link.txt")
			plat.symlink_for_test(l, so_join(dir, "f.txt"))
			so_chk(bad, made && plat.path_is_link_for_test(p) && !t.link && plat.save_target(l).link, fmt.tprintf("7d a reparse point that is the file itself (made %v) is a link: %v", made, t.link))
			plat.file_delete(p)
		}
		{
			// After the old file is gone, no undo makes the tab clean.
			p := so_join(dir, "kept.txt")
			so_write(p, "old\n")
			a := new(App)
			w: plat.Window
			d := so_open(a, p, "NEW\n")
			hs_gone = p
			plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {
				plat.file_delete(hs_gone)
				return 1176 if step == "replace" else 5
			}
			res := save_request(a, d, p, &w)
			plat.atomic_commit_fault = nil
			kept := strings.contains(a.notice, "The old file is gone")
			for len(d.undo) > 0 {doc_undo(d)}
			so_chk(bad, res == .Failed && kept && d.modified, fmt.tprintf("7e the old file is gone (%v), all undone before the watcher looks: unsaved %v", kept, d.modified))
			app_destroy(a)
			free(a)
		}
		{
			// A new name that is refused: there was no old file.
			p := so_join(dir, "brandnew.txt")
			for code in ([]u32{5, 32}) {
				a := new(App)
				w: plat.Window
				d := so_open(a, so_join(dir, "g.txt"), "NEW\n")
				hs_code = code
				plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return hs_code}
				res := save_request(a, d, p, &w)
				plat.atomic_commit_fault = nil
				so_chk(bad, res == .Failed && !strings.contains(a.notice, "gone") && strings.has_prefix(a.notice, "Could not save brandnew.txt.") && !strings.contains(so_names(dir), "brandnew"), fmt.tprintf("7f Save As to a new name, error %d: %v, said: %q, left there: %v", code, res, a.notice, strings.contains(so_names(dir), "brandnew")))
				app_destroy(a)
				free(a)
			}
		}
		{
			// A circle of links, and a folder.
			c1, c2, fl := so_join(dir, "c1.txt"), so_join(dir, "c2.txt"), so_join(dir, "to-folder")
			sub := so_join(dir, "a folder")
			plat.dir_create(sub)
			plat.symlink_for_test(c1, c2)
			plat.symlink_for_test(c2, c1)
			plat.symlink_for_test(fl, sub, true)
			a := new(App)
			w: plat.Window
			so_open(a, c1)
			notice_tick(a, false)
			so_chk(bad, a.notice == "Could not open c1.txt. It is a link that leads back to itself, so there is no file.", fmt.tprintf("7g a circle of links, opened: %q", a.notice))
			d := so_open(a, so_join(dir, "g.txt"), "NEW\n")
			save_request(a, d, c1, &w)
			so_chk(bad, strings.contains(hs_said(a), "Could not save c1.txt. It is a link that leads back to itself, so there is no file."), fmt.tprintf("7g ...saved: %q", hs_said(a)))
			for to in ([]string{sub, fl}) {
				res := save_request(a, d, to, &w)
				name := filepath.base(to)
				so_chk(bad, res == .Failed && strings.contains(hs_said(a), fmt.tprintf("Could not save %s. It is a folder. Choose another name.", name)) && !strings.contains(so_names(dir), "folder.newtpad~"), fmt.tprintf("7h a save onto %q: %v, %q", name, res, hs_said(a)))
			}
			app_destroy(a)
			free(a)
		}
		{
			// No folder: known at the first question, and no more are put to a server that
			// does not answer.
			t := plat.save_target(so_join(so_join(dir, "no folder"), "x.txt"))
			so_chk(bad, t.err == .No_Folder && t.code == 3, fmt.tprintf("7j a save into a folder that is not there: %v at once (error %d)", t.err, t.code))
		}
		{
			// The disk is full for the copy: the card says that.
			p, _ := hs_pair(dir, "old\n")
			a := new(App)
			w: plat.Window
			d := so_open(a, p, "NEW\n")
			hs_code = 112
			plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return hs_code}
			res := save_request(a, d, p, &w)
			plat.atomic_commit_fault = nil
			so_chk(bad, res == .Failed && so_disk(p) == "old\n" && strings.contains(a.notice, "that disk is full"), fmt.tprintf("7i no room for the copy: %v, %q", res, a.notice))
			app_destroy(a)
			free(a)
		}
	}

	// Every new text is on its card to the last word.
	@(private = "file")
	hs_fit_part :: proc(bad: ^int) {
		fmt.println("-- 8. the texts fit --")
		dir := hs_store("fit")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "halfsavedtest") {
			so_chk(bad, false, "8 the renderer")
			return
		}
		defer headless_gpu_destroy(&h)
		p, _ := hs_pair(dir, so_old_text())
		name := strings.clone(so_join(dir, "minutes of the meeting in June.txt"))
		plat.file_move(p, name)
		a := new(App)
		menu_init(&a.menu)
		a.settings = settings_default()
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, a, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		d := hs_stopped(a, name)
		cards := make([dynamic]string, 0, 8, context.temp_allocator)
		append(&cards, strings.clone(a.notice, context.temp_allocator))
		append(&cards, save_error_text({err = .No_Copy, code = 112}, name))
		rec, look, ok := half_saved_for(d)
		for s in ([]Half_State{.Damaged, .Changed, .Gone, .Unsure}) {
			at := Half_Look{s, look.path}
			append(&cards, half_saved_text({h = rec, look = at, large = true}), half_saved_text({h = rec, look = at, opened = true}), half_saved_text({h = rec, look = at, in_tab = true}))
		}
		cut := 0
		for dpi in ([]u32{96, 192}) {
			for wide in ([]f32{900, 1280, 2560}) {
				w := wide * f32(dpi) / 96
				h.window.dpi, h.window.width, h.window.height = dpi, i32(w), i32(900 * dpi / 96)
				metrics_recompute(&rc)
				for c in cards {
					notice_clear_for(a, .Save_Failed, 0)
					notice_clear_for(a, .Save_Failed, d.gen)
					notice_error(a, c, .Save_Failed, {{HALF_OPEN_LABEL, .None, ""}, {HALF_DELETE_LABEL, .None, ""}})
					if L := notice_layout_for(a, &h.text, w, f32(h.window.height)); L.cut {
						cut += 1
						fmt.printfln("       cut at %v px, %d dpi: %q", wide, dpi, c)
					}
				}
				for kind in ([]Question_Kind{.Close_Tab, .Reload, .Reopen_Encoding, .Delete_Copy}) {
					question_ask(a, Question{kind = kind, target = rec.name if kind == .Delete_Copy else ""}, d if kind != .Delete_Copy else nil)
					if L, v := question_layout_for(a, &h.text, w, f32(h.window.height)); L.cut {
						cut += 1
						fmt.printfln("       cut at %v px, %d dpi: %q", wide, dpi, v.body)
					}
					w0: plat.Window
					so_answer(a, .Cancel, &w0)
				}
			}
		}
		so_chk(bad, ok && cut == 0, fmt.tprintf("8 %d cards and 4 questions at three widths and two sizes: %d cut", len(cards), cut))
		app_destroy(a)
		free(a)
	}

	// --- texts that are damaged themselves -----------------------------------------------

	Hs_Text :: enum {
		Utf16_LE, // half pairs, and half a character at the end
		Utf16_BE,
		Utf8, // a few bytes that are no text, and half pairs written as UTF-8
	}

	// The bytes of such a file: its mark, and 2.6 MB or more, so that a save makes several
	// pieces of it. A line has 31 bytes of text and the odd places move through the pieces.
	@(private = "file")
	hs_damaged_bytes :: proc(kind: Hs_Text) -> (mark, body: []u8) {
		out := make([dynamic]u8, 0, 4 << 20, context.temp_allocator)
		if kind == .Utf8 {
			for i in 0 ..< 90_000 {
				append(&out, "caf\u00e9 \u4e2d\U0001F600 a line of text\n")
				if i % 30_000 == 100 {append(&out, 0xFF, 'x', 0xC3, '\n', 0xED, 0xA0, 0x80, '\n')}
			}
			return nil, out[:]
		}
		unit :: proc(out: ^[dynamic]u8, v: u16, le: bool) {
			if le {append(out, u8(v), u8(v >> 8))} else {append(out, u8(v >> 8), u8(v))}
		}
		le := kind == .Utf16_LE
		for i in 0 ..< 60_000 {
			for r in "caf\u00e9 \u4e2d a line of text" {unit(&out, u16(r), le)}
			unit(&out, 0xD83D, le) // a whole pair
			unit(&out, 0xDE00, le)
			if i % 7_000 == 3 {
				unit(&out, 0xD83D, le) // its first half alone
				unit(&out, 'x', le)
				unit(&out, 0xDE00, le) // and its second
			}
			unit(&out, '\n', le)
		}
		append(&out, 0x41) // half a character
		m := make([]u8, 2, context.temp_allocator)
		m[0], m[1] = 0xFF if le else 0xFE, 0xFE if le else 0xFF
		return m, out[:]
	}

	@(private = "file")
	hs_state_path: string
	@(private = "file")
	hs_state_seen: [2]Half_State

	// The save, the copy, the compare of the file with the copy, and what is read again all
	// know the same bytes.
	@(private = "file")
	hs_damaged_text_part :: proc(bad: ^int) {
		fmt.println("-- 9. a text that is damaged itself --")
		Way :: enum {Plain, Link, Two_Names}
		for kind in Hs_Text {
			mark, body := hs_damaged_bytes(kind)
			join :: proc(parts: ..[]u8) -> string {return string(slice.concatenate(parts, context.temp_allocator))}
			before := join(mark, body)
			enc := base.Encoding.UTF8
			if kind != .Utf8 {enc = .UTF16LE if kind == .Utf16_LE else .UTF16BE}
			typed := so_encoded("typed ", enc, false)
			after := join(mark, typed, body)
			for way in Way {
				dir := hs_store(fmt.tprintf("text-%v-%v", kind, way))
				p, other := hs_pair(dir, before)
				at := p
				if way != .Two_Names {plat.file_delete(other)}
				if way == .Link {
					at = strings.clone(so_join(dir, "l.txt"))
					plat.symlink_for_test(at, p)
				}
				a := new(App)
				w: plat.Window
				d := so_open(a, at)
				right := d.enc == enc
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("typed "))
				// Looked at when the last byte is written: the start after a crash asks the same.
				hs_state_path = p
				hs_state_seen = {}
				plat.in_place_fault = proc(step: string, n: int) -> u32 {
					if step == "write" && n == 1 {hs_state_seen[0] = half_look(half_saved_of(plat.save_target(hs_state_path))).state}
					if step == "done" {hs_state_seen[1] = half_look(half_saved_of(plat.save_target(hs_state_path))).state}
					return 0
				}
				res := save_request(a, d, at, &w)
				plat.in_place_fault = nil
				states := way != .Two_Names || hs_state_seen == {.Damaged, .Written}
				ok := right && res == .Saved && !question_active(a) && so_disk(p) == after && (way != .Two_Names || so_disk(other) == after) && (way != .Link || plat.path_is_link_for_test(at))
				_, changed := watch_poll(d.path, watch_stamp_of(d))
				so_chk(bad, ok && states && !changed, fmt.tprintf("9a %v, %v (read as %v): %v, every byte right %v, the watcher sees a change %v; the file looks %v in the middle and %v at the end", kind, way, d.enc, res, so_disk(p) == after, changed, hs_state_seen[0], hs_state_seen[1]))
				// Read again, and undone: the first bytes come back.
				text := strings.clone(so_text(d), context.temp_allocator)
				doc_reload(d)
				same := so_text(d) == text && d.enc == enc
				doc_replace_range(d, 0, 6, nil)
				res = save_request(a, d, at, &w)
				so_chk(bad, same && res == .Saved && so_disk(p) == before, fmt.tprintf("9b %v, %v: read again the same %v; the typed text taken out: %v, the first bytes %v", kind, way, same, res, so_disk(p) == before))
				// Unsaved over a restart, then saved.
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("typed "))
				session_save(a)
				app_destroy(a)
				free(a)
				r := hs_start(text)
				for t in r.a.docs {
					if t == nil || t.path == "" {continue}
					res = save_request(r.a, t, t.path, &w)
					break
				}
				so_chk(bad, r.whole == 1 && res == .Saved && so_disk(p) == after, fmt.tprintf("9c %v, %v, after a restart: %d tab(s) with the text, %v, every byte right %v", kind, way, r.whole, res, so_disk(p) == after))
				hs_end(r)
				if way != .Two_Names {continue}
				// It stops in the middle; the tab of the copy repairs the file, to the last byte.
				p, _ = hs_pair(hs_store(fmt.tprintf("text-%v-stopped", kind)), before)
				at = p
				a = new(App)
				d = so_open(a, at)
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("typed "))
				hs_stop(a, d, at)
				whole, all, _ := hs_copies(text)
				app_destroy(a)
				free(a)
				r = hs_start(text)
				for t in r.a.docs {
					if t == nil || t.path != "" || t.pt.length == 0 {continue}
					res = save_request(r.a, t, at, &w)
					break
				}
				so_chk(bad, whole == 1 && all == 1 && r.whole == 1 && hs_names(r.said) && res == .Saved && so_disk(p) == after, fmt.tprintf("9d %v stopped in the middle: the copy has the text %v, the tab of it too %v; saved over the file: %v, every byte right %v", kind, whole == 1, r.whole == 1, res, so_disk(p) == after))
				hs_end(r)
			}
		}
		// Read in blocks, saved under another name, and read again from there.
		_, body := hs_damaged_bytes(.Utf8)
		old := doc_source_threshold
		doc_source_threshold = 256 * 1024
		defer doc_source_threshold = old
		for way in ([]Way{.Link, .Two_Names}) {
			dir := hs_store(fmt.tprintf("text-blocks-%v", way))
			p, other := hs_pair(dir, "x\n")
			at := p
			if way == .Link {
				plat.file_delete(other)
				at = strings.clone(so_join(dir, "l.txt"))
				plat.symlink_for_test(at, p)
			}
			src := strings.clone(so_join(dir, "source.log"))
			so_write(src, string(body))
			a := new(App)
			w: plat.Window
			d := so_open(a, src)
			blocks := d.fsrc != nil
			res := save_request(a, d, at, &w)
			so_write_keep(src, "") // nobody's now
			text := so_text(d) == string(body)
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("typed "))
			again := save_request(a, d, at, &w)
			want := strings.concatenate({"typed ", string(body)}, context.temp_allocator)
			so_chk(bad, blocks && res == .Saved && text && again == .Saved && so_disk(p) == want && so_text(d) == want, fmt.tprintf("9e read in blocks, Save As, %v: %v, the tab has every byte %v; edited: %v, the file too %v", way, res, text, again, so_disk(p) == want))
			app_destroy(a)
			free(a)
		}
	}

	// --- what other programs do to the file afterwards -----------------------------------

	Hs_Outside :: enum {
		None,
		Touch, // a new time only
		Append, // a line more, as a log gets
		Rename, // moved.txt
		Rename_And_New, // moved.txt, and a good new f.txt
		New_Same_Length, // a good file, as long as the text of the save
		New_Other_Length,
		Exact, // the whole text of the save, from a hand that repaired it
		Deleted,
	}

	@(private = "file")
	hs_outside :: proc(dir, p, after: string, what: Hs_Outside) {
		switch what {
		case .None:
		case .Touch:
			b := so_disk(p)
			plat.file_patch_for_test(p, 0, transmute([]u8)b[:1])
			older := so_join(dir, "older.txt") // a time that is not the old one, whatever the clock does
			so_write(older, "x")
			plat.file_time_copy_for_test(p, older)
		case .Append:
			plat.file_append_for_test(p, transmute([]u8)string("a line of another program\n"))
		case .Rename:
			plat.file_move(p, so_join(dir, "moved.txt"))
		case .Rename_And_New:
			plat.file_move(p, so_join(dir, "moved.txt"))
			so_write(p, "a good new file\n")
		case .New_Same_Length:
			// One line of the text is another: the usual file with fields of a fixed width.
			b := strings.clone(after, context.temp_allocator)
			copy((transmute([]u8)b)[len(b) / 2:], "another value")
			so_write_keep(p, b)
		case .New_Other_Length:
			so_write_keep(p, "a good new text\n")
		case .Exact:
			so_write_keep(p, after)
		case .Deleted:
			plat.file_delete(p)
		}
	}

	// What a start says then. "" when nothing.
	@(private = "file")
	hs_outside_says :: proc(what: Hs_Outside) -> (say: string, over: bool) {
		switch what {
		case .None, .Touch:
			return "f.txt is damaged: its last save stopped in the middle.", true
		case .Rename, .Rename_And_New:
			return "moved.txt is damaged: its last save stopped in the middle.", true
		case .Append, .New_Same_Length, .New_Other_Length:
			return "A save of f.txt stopped in the middle, and the file has changed since.", false
		case .Deleted:
			return "A save of f.txt stopped in the middle, and the file is not there any more.", false
		case .Exact:
			return "", false
		}
		return
	}

	@(private = "file")
	hs_outside_part :: proc(bad: ^int) {
		fmt.println("-- 10. another program changes the file afterwards --")
		after := so_new_text(true)
		Stop :: enum {Closed, Reloaded, Open_Close, Open_Reload, Ended}
		for stop in Stop {
			for what in Hs_Outside {
				dir := hs_store(fmt.tprintf("outside-%v-%v", stop, what))
				p, other := hs_pair(dir, so_old_text())
				w: plat.Window
				body := ""
				if stop == .Ended {
					// The process ends after its first piece.
					plat.process_kill_for_test(plat.exe_path(), {"saveopentest", "child", p, "write", "1", "true", "kill"}, p, -1)
					plat.file_delete(other) // one name from here on, or a rename leaves the other
					hs_outside(dir, p, after, what)
				} else {
					a := new(App)
					d := hs_stopped(a, p)
					plat.file_delete(other)
					before := stop == .Open_Close || stop == .Open_Reload
					if before {hs_outside(dir, p, after, what)}
					if stop == .Closed || stop == .Open_Close {
						request_close_tab(a, a.active, &w)
						body = strings.clone(hs_body(a), context.temp_allocator)
						so_answer(a, .Other, &w)
					} else {
						command_dispatch(.Reload, {}, a, &w, nil, 10)
						body = strings.clone(hs_body(a), context.temp_allocator)
						so_answer(a, .Primary, &w)
					}
					session_save(a)
					app_destroy(a)
					free(a)
					if !before {hs_outside(dir, p, after, what)}
				}
				exact := what == .Exact
				whole, _, _ := hs_copies(after)
				kept := whole == 1 || exact
				asked := stop == .Ended || strings.contains(body, "stays in the Recovered folder") || (exact && stop == .Open_Close) || (exact && stop == .Open_Reload)
				say, over := hs_outside_says(what)
				ok := true
				said := ""
				for start in 0 ..< 3 {
					r := hs_start(after)
					if start == 0 {said = strings.clone(r.said, context.temp_allocator)}
					right := strings.contains(r.said, say) if say != "" else !strings.contains(r.said, "stopped in the middle")
					// To save over it is said for the mix alone, and never of the tab of another file.
					right &&= over || !strings.contains(r.said, "save it")
					right &&= !(what == .Rename || what == .Rename_And_New) || !strings.contains(r.said, "Its tab")
					whole, _, _ = hs_copies(after)
					ok &&= right && (whole == 1) == !exact
					for t, i in r.a.docs {
						if t == nil || t.path != "" || t.pt.length == 0 {continue}
						request_close_tab(r.a, i, &w)
						if question_active(r.a) {so_answer(r.a, .Other, &w)}
					}
					session_save(r.a)
					hs_end(r)
					whole, _, _ = hs_copies(after)
					ok &&= (whole == 1) == !exact
				}
				so_chk(bad, kept && asked && ok, fmt.tprintf("10 %v, then %v: the copy stays %v, asked right %v; three starts and closes right %v, the first says %q", stop, what, kept, asked, ok, said))
			}
		}
	}

	@(private = "file")
	hs_corner_part :: proc(bad: ^int) {
		after := so_new_text(true)
		w: plat.Window
		{
			// The disk did not confirm the last bytes: the file reads as whole, out of the
			// memory of the PC. That is no reason to delete the copy.
			dir := hs_store("flush")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			d := so_open(a, p)
			doc_select_all(d)
			doc_insert_text(d, transmute([]u8)after)
			so_fault = {step = "flush", n = 0, code = 1117}
			plat.in_place_fault = so_fault_proc
			res := save_request(a, d, p, &w)
			plat.in_place_fault = nil
			request_close_tab(a, a.active, &w)
			body := strings.clone(hs_body(a), context.temp_allocator)
			so_answer(a, .Other, &w)
			whole, _, _ := hs_copies(after)
			so_chk(bad, res == .Failed && so_disk(p) == after && strings.contains(body, "stays in the Recovered folder") && whole == 1, fmt.tprintf("10x not confirmed by the disk, and closed: asked %q, copies %d", body, whole))
			app_destroy(a)
			free(a)
		}
		for newer in ([]bool{false, true}) {
			// The window closes with a newer text than the one that stopped. Then a hand puts
			// one of the two into the file: only the newer one makes the copy needless.
			dir := hs_store(fmt.tprintf("newer-%v", newer))
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			d := hs_stopped(a, p)
			a.settings.restore_session = false
			settings_save(a.settings)
			so_type(d, "typed after it\n")
			last := strings.clone(so_text(d))
			session_keep(a, true, true, true)
			app_destroy(a)
			free(a)
			so_write_keep(p, last if newer else after)
			r := hs_start(last, false)
			whole, _, _ := hs_copies(last)
			so_chk(bad, whole == (0 if newer else 1) && r.whole == (0 if newer else 1) && strings.contains(r.said, "has changed since") == !newer, fmt.tprintf("10y the file has the newer text %v: copies of it %d, in %d tab(s), said: %q", newer, whole, r.whole, r.said))
			hs_end(r)
		}
		{
			// Changed by another program, and a second try that is refused at once: it is
			// still not the mix that Newtpad left.
			dir := hs_store("again")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			d := hs_stopped(a, p)
			hs_outside(dir, p, after, .Append)
			so_type(d, "typed after it\n")
			last := strings.clone(so_text(d))
			so_fault = {step = "open", n = 0, code = 32}
			plat.in_place_fault = so_fault_proc
			res := save_request(a, d, p, &w)
			if question_active(a) {so_answer(a, .Other, &w)} // "changed on disk": save over it
			plat.in_place_fault = nil
			whole, all, _ := hs_copies(last)
			app_destroy(a)
			free(a)
			r := hs_start(last)
			so_chk(bad, so_fault.hits > 0 && whole == 1 && all == 1 && strings.contains(r.said, "has changed since") && !strings.contains(r.said, "is damaged"), fmt.tprintf("10z a second try after another program's line: %v, copies %d of %d, said: %q", res, whole, all, r.said))
			hs_end(r)
		}
	}

	// The way to be rid of a copy: a button on its card, and a question.
	@(private = "file")
	hs_delete_part :: proc(bad: ^int) {
		fmt.println("-- 11. the person deletes the copy, or opens it --")
		after := so_new_text(true)
		w: plat.Window
		press :: proc(a: ^App, label: string) -> bool {
			for a.notice != "" {
				for act in a.notice_acts[:a.notice_n_acts] {
					if a.notice_id == .File_Damaged && act.label == label {
						gen := a.notice_gen
						notice_next(a)
						half_saved_press(a, gen, act.label)
						return true
					}
				}
				notice_next(a)
			}
			return false
		}
		for answer in ([]Question_Answer{.Cancel, .Primary}) {
			dir := hs_store(fmt.tprintf("delete-%v", answer))
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			hs_stopped(a, p)
			request_close_tab(a, a.active, &w)
			so_answer(a, .Other, &w)
			// At once after the close the card is there, with its buttons.
			pressed := press(a, HALF_DELETE_LABEL)
			body := strings.clone(hs_body(a), context.temp_allocator)
			kind := so_kind(a)
			so_answer(a, answer, &w)
			whole, _, _ := hs_copies(after)
			records, _ := plat.dir_entries(so_join(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator), HALF_SAVED_DIR), context.temp_allocator)
			session_save(a)
			app_destroy(a)
			free(a)
			r := hs_start(after)
			want := 1 if answer == .Cancel else 0
			so_chk(bad, pressed && kind == .Delete_Copy && strings.contains(body, "No other file has the whole text") && whole == want && len(records) == want && strings.contains(r.said, "f.txt is damaged") == (want == 1), fmt.tprintf("11a delete, answered %v: asked %q, copies %d; the next start says %q", answer, body, whole, r.said))
			hs_end(r)
		}
		{
			// The tab of the copy keeps its text, and is an ordinary unsaved tab then.
			dir := hs_store("delete-tab")
			p, _ := hs_pair(dir, so_old_text())
			a := new(App)
			hs_stopped(a, p)
			app_destroy(a)
			free(a)
			r := hs_start(after)
			pressed := press(r.a, HALF_DELETE_LABEL)
			so_answer(r.a, .Primary, &w)
			whole, _, _ := hs_copies(after)
			// The crash journal would send the next start to the file that is gone.
			forgot := true
			for t in r.a.docs {if t != nil && t.recovered_file != "" {forgot = false}}
			session_save(r.a)
			hs_end(r)
			r = hs_start(after)
			so_chk(bad, pressed && forgot && whole == 0 && r.whole == 1 && !strings.contains(r.said, "damaged"), fmt.tprintf("11b deleted while a tab shows it: copies %d; the next start has the text in %d tab(s), said: %q", whole, r.whole, r.said))
			hs_end(r)
		}
		for large in ([]bool{false, true}) {
			dir := hs_store(fmt.tprintf("open-copy-%v", large))
			p, _ := hs_pair(dir, so_old_text())
			most := backup_max
			if large {backup_max = 1 << 20}
			a := new(App)
			hs_stopped(a, p)
			request_close_tab(a, a.active, &w)
			so_answer(a, .Other, &w)
			pressed := press(a, HALF_OPEN_LABEL)
			d := app_active(a)
			shown := so_text(d) == after
			res := save_request(a, d, p, &w)
			_, all, _ := hs_copies(after)
			so_chk(bad, pressed && shown && res == .Saved && so_disk(p) == after && all == 0, fmt.tprintf("11c the copy opened (too large to come back by itself %v): its text %v; saved over the file: %v, copies left %d", large, shown, res, all))
			app_destroy(a)
			free(a)
			backup_max = most
		}
	}

	@(private = "file")
	hs_gone: string
	@(private = "file")
	hs_code: u32

	// `text` as a file in `enc`. Ends the test when there is no memory for all of it: a
	// short expectation would be compared with bytes that are right.
	so_encoded :: proc(text: string, enc: base.Encoding, bom: bool) -> []u8 {
		out, ok := base.encode_from_utf8(transmute([]u8)text, enc, bom, context.temp_allocator)
		if !ok {
			fmt.printfln("  FAIL no memory for the test's own text (%d bytes)", len(text))
			os.exit(1)
		}
		return out
	}

	// --- `halfsavedtest kills <count> <megabytes> [autosave | outside]` ---------------------

	// Ended from outside, at any moment (Task Manager), then the next start. By hand: it
	// takes a second or two for each.
	half_saved_kills :: proc(args: []string) -> int {
		count, mb := strconv.parse_int(args[0]) or_else 1, strconv.parse_int(args[1]) or_else 5
		how := args[2] if len(args) > 2 else "plain"
		bad := 0
		root, _ := session_dir()
		so_root = fmt.aprintf("%s\\kills-%d", root, os.get_pid())
		plat.dir_create(so_root)
		dir := hs_store("one")
		seen: map[string]int
		before := strings.repeat("the old text ..\n", mb * 65_536)
		after := strings.repeat("THE NEW TEXT !!!\n", mb * 65_536)
		seed := u64(time.now()._nsec)
		// How long one save takes, so that the ends fall all over it.
		p, _ := hs_pair(dir, before)
		go_file := strings.clone(so_join(dir, "go"))
		run_ms := 0
		mixes := 0
		for k in 0 ..= count {
			hs_pair(dir, before) // two names again, whatever the round before did
			plat.file_delete(go_file)
			seed = seed * 6364136223846793005 + 1442695040888963407
			ms := int((seed >> 33) % u64(max(run_ms, 1)))
			// Two of three are aimed at the write into the file: it begins when the record is
			// there. The others fall anywhere in the save.
			start := go_file
			half := so_join(so_join(so_root, "one"), HALF_SAVED_DIR)
			plat.dir_remove(half)
			if k > 0 && k % 3 != 0 {start, ms = half, ms % max(run_ms / 3, 4)}
			took, ended := plat.process_kill_for_test(plat.exe_path(), {"halfsavedtest", "child", p, fmt.tprintf("%d", mb), how}, start, -1 if k == 0 else ms)
			if k == 0 {
				run_ms = took + took / 5
				if so_disk(p) != after {
					fmt.printfln("  FAIL the save that is not ended: %s", so_what(p, before, after))
					return 1
				}
			}
			got := so_what(p, before, after)
			if got != "old" && got != "new" && got != "old and zeros" {got = "a mix"}
			whole, all, copy_name := hs_copies(after)
			if _, shaped := recovered_shape(copy_name); !shaped {whole = 0} // still under its temp name
			// Without a record the write had not begun: the text is a recovered one as any other.
			begun, _ := plat.path_exists(so_join(half, copy_name))
			begun &&= whole >= 1
			safe := got == "old" || got == "new" || begun
			// Another program, before the next start.
			what := Hs_Outside.None
			if how == "outside" && k > 0 {
				plat.file_delete(so_join(dir, "g.txt"))
				plat.file_delete(so_join(dir, "moved.txt"))
				seed = seed * 6364136223846793005 + 1442695040888963407
				what = Hs_Outside((seed >> 33) % len(Hs_Outside))
				hs_outside(dir, p, after, what)
			}
			// What must be said, from the bytes alone: new ones up to one place, and the ones
			// that stood there after it, are damage. No text of the two may be taken for it.
			at := so_join(dir, "moved.txt") if what == .Rename || what == .Rename_And_New else p
			now := so_disk(at)
			there, _ := plat.path_exists(at)
			same := 0
			for same < min(len(now), len(after)) && now[same] == after[same] {same += 1}
			damaged := there && len(now) == len(after) && same < len(after) && begun
			for i := same; damaged && i < len(now); i += 1 {
				if now[i] != (before[i] if i < len(before) else 0) {damaged = false}
			}
			exact := there && now == after
			since := begun && !damaged && !exact && !(there && now == before)
			r := hs_start(after)
			told := strings.contains(r.said, " is damaged: ") == damaged && strings.contains(r.said, "stopped in the middle, and the file") == since
			left, _, _ := hs_copies(after)
			kept := whole == 0 || exact || left == 1
			if !begun {kept = whole == 0 || r.whole == 1}
			gone := !exact || !begun || left == 0
			if damaged {mixes += 1}
			if !safe || !told || !kept || !gone {
				bad += 1
				fmt.printfln("  FAIL ended after %d ms (%v): the file has %s, whole copies %d of %d; then %v: damaged %v, exact %v, copies %d; the next start: %d tab(s), said %q", ms, ended, got, whole, all, what, damaged, exact, left, r.whole, r.said)
			}
			if k > 0 {seen[fmt.aprintf("%s, copy %d%s", got, whole, fmt.tprintf(", then %v", what) if how == "outside" else "")] += 1} // the first was not ended
			hs_end(r)
			for sub in ([]string{"backups", "recovered", "half-saved", "."}) {
				store := so_join(so_root, "one")
				at := so_join(store, sub)
				names, _ := plat.dir_entries(at, context.temp_allocator)
				for n in names {if _, is_dir := plat.path_exists(so_join(at, n)); !is_dir {plat.file_delete(so_join(at, n))}}
			}
			free_all(context.temp_allocator)
		}
		fmt.printfln("  %d ends of a save of %d MB (%s, about %d ms):", count, mb, how, run_ms)
		for k, v in seen {fmt.printfln("    %4d  %s", v, k)}
		if count >= 20 && mixes == 0 {
			bad += 1
			fmt.println("  FAIL no end left a damaged file: this run shows nothing")
		}
		return bad
	}

	half_saved_child :: proc(args: []string) {
		a := new(App)
		w: plat.Window
		d := so_open(a, args[0])
		if d == nil {os.exit(3)}
		doc_select_all(d)
		doc_insert_text(d, transmute([]u8)strings.repeat("THE NEW TEXT !!!\n", (strconv.parse_int(args[1]) or_else 5) * 65_536))
		if args[2] == "autosave" {session_save(a)}
		so_write_keep(so_join(filepath.dir(args[0]), "go"), "1")
		save_request(a, d, args[0], &w)
		os.exit(0)
	}
}
