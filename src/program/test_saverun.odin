#+build-project-name !product
// Layer: program -- `saveruntest`: a save that goes on beside the window (save_run.odin).
//
// THE TRUTH IS THE BYTES ON DISK. A gate on the worker holds a save at a place, so each
// row does its event in the middle of a write and not by luck. Then: what the file holds,
// what else is in the folder, and whether the tab says "saved" only when the file has its
// text.
//
// The random part has no gate: real workers, several tabs, any event at any time, against
// a model of the texts that a file may hold. `kills` ends a real process at any moment.
//
// The other modes about saving run through this path too, with NEWTPAD_TEST_SAVE_RUN=1:
// each save is written by a worker, and the main thread waits for it.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	save_run_test_env :: proc() {
		if os.get_env("NEWTPAD_TEST_SAVE_RUN", context.temp_allocator) != "" {g_save_wait_ms = -1}
		table_run_slow_ms = strconv.parse_int(os.get_env("NEWTPAD_TEST_TABLE_SLOW", context.temp_allocator)) or_else 0
		save_slow_ms_per_mb = strconv.parse_int(os.get_env("NEWTPAD_TEST_SAVE_SLOW", context.temp_allocator)) or_else 0
	}

	@(private = "file")
	sr_bad: int

	@(private = "file")
	sr_chk :: proc(ok: bool, label: string) {so_chk(&sr_bad, ok, label)}

	// --- the gate -------------------------------------------------------------------------

	@(private = "file")
	sr_gate: struct {
		shut, waits: bool, // atomic
		at:          int, // it stands from this byte of the text on
	}

	@(private = "file")
	sr_gate_shut :: proc(at := 0) {
		sr_gate.at = at
		intrinsics.atomic_store(&sr_gate.waits, false)
		intrinsics.atomic_store(&sr_gate.shut, true)
		save_run_hook = proc(pos: int) {
			if pos < sr_gate.at {return}
			for intrinsics.atomic_load(&sr_gate.shut) {
				intrinsics.atomic_store(&sr_gate.waits, true)
				time.sleep(time.Millisecond)
			}
		}
	}

	@(private = "file")
	sr_gate_open :: proc() {intrinsics.atomic_store(&sr_gate.shut, false)}

	// --- a window without a window --------------------------------------------------------

	@(private = "file")
	Sr :: struct {
		a:   ^App,
		w:   ^plat.Window,
		dir: string,
	}

	@(private = "file")
	sr_n: int
	@(private = "file")
	sr_path: string

	@(private = "file")
	sr_begin :: proc(name: string) -> (s: Sr) {
		sr_n += 1
		s.dir = strings.clone(so_dir(fmt.tprintf("%d-%s", sr_n, name)))
		s.a, s.w = new(App), new(plat.Window)
		s.a.settings.restore_session = true
		app_new_scratch(s.a)
		return
	}

	@(private = "file")
	sr_end :: proc(s: Sr) {
		sr_gate_open()
		question_drop_all(s.a)
		app_destroy(s.a)
		if save_run_any() {save_runs_settle_for_test()} // (tabs that went with the window are nobody's news)
		if !save_runs_settle_for_test() || save_run_work() {sr_chk(false, "a save outlived its tab, and its worker never ended")}
		save_run_hook = nil
		save_write_fault = 0
		free_all(context.temp_allocator)
	}

	// The end of one frame, in main.odin's order.
	@(private = "file")
	sr_frame :: proc(s: Sr) -> (ended: bool) {
		if question_active(s.a) || save_run_work() {
			question_pump(s.a, s.w)
			ended = save_run_frame(s.a, s.w)
		}
		window_close_settle(s.a, s.w, true)
		return
	}

	// A wait that began at `t` goes on for this long at most.
	@(private = "file")
	sr_young :: proc(t: time.Tick) -> bool {return time.duration_seconds(time.tick_since(t)) < 6}

	// Frames until no save runs.
	@(private = "file")
	sr_land :: proc(s: Sr) {
		sr_gate_open()
		for t := time.tick_now(); save_run_work() && sr_young(t); {
			sr_frame(s)
			time.sleep(time.Millisecond)
		}
		sr_frame(s)
	}

	// The save of the tab at `path`, held by the gate in its middle.
	@(private = "file")
	sr_hold :: proc(s: Sr, d: ^Document, path: string, at := 0) -> bool {
		sr_gate_shut(at)
		if save_request(s.a, d, path, s.w) != .Running {return false}
		for t := time.tick_now(); !intrinsics.atomic_load(&sr_gate.waits) && sr_young(t); {time.sleep(time.Millisecond)}
		return intrinsics.atomic_load(&sr_gate.waits)
	}

	// What is in the folder besides the files that are named: "" is right.
	@(private = "file")
	sr_litter :: proc(dir: string) -> string {
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		out := ""
		for n in names {if strings.contains(n, "newtpad~") {out = strings.concatenate({out, n, " "}, context.temp_allocator)}}
		return out
	}

	// Does the watcher see a change that the tab does not know of?
	@(private = "file")
	sr_seen_changed :: proc(d: ^Document) -> bool {
		_, changed := watch_poll(d.path, watch_stamp_of(d))
		return changed
	}

	@(private = "file")
	sr_big :: proc(mb: int, line := "a line of the old text\n") -> string {
		return strings.repeat(line, mb * (1 << 20) / len(line) + 1)
	}

	save_run_test :: proc(args: []string) -> int {
		fmt.println("saveruntest:")
		root, _ := session_dir()
		so_root = fmt.aprintf("%s\\saverun-%d", root, os.get_pid())
		plat.dir_create(so_root)
		// A store of its own: a mode that ran before this one can have left a settings.txt with
		// Restore session off, and then a close asks.
		home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		store := fmt.aprintf("%s\\store", so_root)
		plat.dir_create(store)
		os.set_env("NEWTPAD_SESSION_DIR", store)
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		g_save_wait_ms = 1
		defer g_save_wait_ms = 0
		if len(args) > 0 && args[0] == "kills" {return sr_kills(args[1:])}
		if len(args) > 0 && args[0] == "random" {
			sr_random(strconv.parse_int(args[1]) or_else 50, u64(strconv.parse_int(args[2]) or_else 1) if len(args) > 2 else 1)
			return sr_bad
		}
		save_slow_ms_per_mb = 0
		plat.thread_main_for_test()
		sr_text_part()
		sr_cancel_part()
		sr_again_part()
		sr_close_part()
		sr_stuck_part()
		sr_mix_part()
		sr_note_part()
		sr_outside_part()
		sr_review_part()
		sr_last_part()
		sr_fail_part()
		sr_large_part()
		sr_tabs_part()
		sr_form_part()
		sr_backup_part()
		sr_beside_part()
		sr_retry_part()
		sr_grown_part()
		sr_tries_part()
		sr_dialog_part()
		sr_memory_part()
		sr_unread_part()
		sr_cell_part()
		sr_random(60, u64(time.now()._nsec))
		if save_runs_started < 60 {sr_chk(false, "the saves ran beside the window at all")}
		return sr_bad
	}

	// --- 1. the text of the start -----------------------------------------------------------

	@(private = "file")
	sr_text_part :: proc() {
		fmt.println("-- 1. what is written is the text of the start --")
		{
			s := sr_begin("typed")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p)
			d.cursor, d.anchor = d.pt.length, d.pt.length
			for r in "one " {doc_insert_rune(d, r)}
			one := strings.clone(so_text(d))
			held := sr_hold(s, d, p)
			sr_chk(held && so_disk(p) == "old\n" && d.modified, "while it is written, the file is the old one and the tab is unsaved")
			for r in "two" {doc_insert_rune(d, r)} // one run of typing with what was there
			two := strings.clone(so_text(d))
			sr_land(s)
			sr_chk(so_disk(p) == one, "typed meanwhile: the file has the text of the start")
			sr_chk(d.modified && doc_unsaved(d) && so_text(d) == two, "...and the tab has all of it, and is unsaved")
			sr_chk(!sr_seen_changed(d) && !d.disk_changed && !question_active(s.a), "...and the save is no change by another program")
			doc_undo(d)
			sr_chk(so_text(d) == one && !d.modified, "one undo goes back to the saved text, not past it, and the tab is clean")
			doc_redo(d)
			sr_chk(so_text(d) == two && d.modified, "...and the redo is unsaved again")
			sr_chk(save_request(s.a, d, p, s.w) != .Failed, "a second save")
			sr_land(s)
			sr_chk(so_disk(p) == two && !d.modified && sr_litter(s.dir) == "", "...has the rest, and nothing is left in the folder")
		}
		{
			s := sr_begin("same")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			so_type(d, "two")
			doc_undo(d)
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && !d.modified, "typed and undone meanwhile: the tab is clean")
			sr_chk(s.a.saved_on, "...and the footer says Saved")
		}
		{
			s := sr_begin("new")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "new.txt"))
			d := app_active(s.a)
			so_type(d, "a text with no file")
			sr_hold(s, d, p)
			there, _ := plat.path_exists(p)
			sr_chk(d.path == "" && !there, "the first save of a new text: the tab has no name before the file is there")
			sr_land(s)
			sr_chk(d.path == p && !d.modified && so_disk(p) == "a text with no file", "...and then it has")
		}
		{
			s := sr_begin("shape")
			defer sr_end(s)
			// Many pieces, and edits at places that the worker has not read yet.
			p := strings.clone(so_join(s.dir, "a.txt"))
			body := sr_big(5)
			so_write(p, body)
			d := so_open(s.a, p, "end")
			want := strings.clone(so_text(d))
			sr_hold(s, d, p, 2 << 20)
			for at in ([]int{4 << 20, 100, 3 << 20, 0}) {
				d.cursor, d.anchor = at, at + 5000
				doc_insert_text(d, transmute([]u8)string("XYZ"))
			}
			now := strings.clone(so_text(d))
			sr_land(s)
			sr_chk(so_disk(p) == want && so_text(d) == now && d.modified, "edits all over a text of 5 MB, in the middle of the write: neither text has a byte of the other")
		}
	}

	// --- 2. Cancel ----------------------------------------------------------------------------

	@(private = "file")
	sr_cancel_part :: proc() {
		fmt.println("-- 2. Cancel --")
		s := sr_begin("cancel")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "old\n")
		stamp := plat.file_stamp_id(p)
		d := so_open(s.a, p, "one")
		sr_hold(s, d, p)
		r := save_run_of(d)
		r.started._nsec -= i64(time.Second)
		N := tab_note_of(d, .Saving, s.a)
		list, n := tab_notes(d, nil)
		sr_chk(n == 1 && list[0] == .Saving && strings.has_prefix(N.text, "Saving, ") && N.n == 1 && N.acts[0].label == "Cancel", fmt.tprintf("the row: %q with one button", N.text))
		sr_chk(tab_note_run(s.a, d, N.acts[0]) == .None && save_run_of(d) == nil && !d.disk_kept && save_runs_gone() == 1, "Cancel: over for the tab at once, though the worker still stands in its write")
		sr_land(s)
		sr_chk(plat.file_stamp_same(stamp, plat.file_stamp_id(p)) && so_disk(p) == "old\n" && sr_litter(s.dir) == "", "the old file is the same file, and nothing is left")
		sr_chk(d.modified && so_text(d) == "old\none" && strings.contains(s.a.notice, "was canceled"), fmt.tprintf("the tab is unsaved, and a card says it: %q", s.a.notice))
		save_request(s.a, d, p, s.w)
		sr_land(s)
		sr_chk(so_disk(p) == "old\none" && !d.modified, "the next save works")

		// ...also while the worker of the canceled one has the new file still open: by a new file
		// in its place, never by a write into the old one.
		so_type(d, "two")
		sr_hold(s, d, p)
		save_run_cancel(s.a, d)
		save_run_hook = nil // (the one that stands there is in it already)
		before := plat.file_stamp_id(p)
		for save_request(s.a, d, p, s.w) == .Running && save_run_of(d) != nil {
			sr_frame(s)
			time.sleep(time.Millisecond)
			if save_run_of(d) == nil {break}
		}
		after := plat.file_stamp_id(p)
		sr_chk(so_disk(p) == "old\nonetwo" && !d.modified && save_runs_gone() == 1 && before.id != after.id, "Save again while the canceled one stands: lands, as a new file")
		so_type(d, "!")
		wait := g_save_wait_ms
		g_save_wait_ms = 0
		sr_chk(save_request(s.a, d, p, s.w) == .Saved && plat.file_stamp_id(p).id != after.id && so_disk(p) == "old\nonetwo!", "...and the same on the main thread")
		g_save_wait_ms = wait
		sr_land(s)
		sr_chk(sr_litter(s.dir) == "" && so_disk(p) == "old\nonetwo!", "...and what the canceled one had goes")

		// Cancel, when every byte is written already: it still wins.
		so_type(d, "two")
		sr_hold(s, d, p)
		sr_gate_open()
		for !intrinsics.atomic_load(&save_run_of(d).done) {time.sleep(time.Millisecond)}
		save_run_cancel(s.a, d)
		sr_land(s)
		sr_chk(so_disk(p) == "old\nonetwo!" && d.modified && sr_litter(s.dir) == "", "Cancel after the last byte: not replaced")
	}

	// --- 3. Save again, and what has to wait ---------------------------------------------------

	@(private = "file")
	sr_again_part :: proc() {
		fmt.println("-- 3. Save again, Save as, Reload --")
		s := sr_begin("again")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "old\n")
		d := so_open(s.a, p, "one ")
		sr_hold(s, d, p)
		n := save_runs_started
		sr_chk(save_request(s.a, d, p, s.w) == .Running && !save_run_of(d).again, "Save again with the same text: this save is that one")
		so_type(d, "two")
		sr_chk(save_request(s.a, d, p, s.w) == .Running && save_run_of(d).again && save_runs_started == n, "with a newer text: one more save follows")
		sr_land(s)
		sr_chk(so_disk(p) == "old\none two" && !d.modified && save_runs_started == n + 1, "...and the file has the newest text")

		so_type(d, "three")
		sr_hold(s, d, p)
		q := strings.clone(so_join(s.dir, "b.txt"))
		sr_chk(save_request(s.a, d, q, s.w) == .Failed && strings.contains(s.a.notice, "still saving"), "Save as meanwhile: not now, with a note")
		command_dispatch(.Reload, {}, s.a, s.w, nil, 10)
		sr_chk(!question_active(s.a) && so_text(d) == "old\none twothree", "Reload meanwhile: not now")
		command_dispatch(.Reopen_UTF16LE, {}, s.a, s.w, nil, 10)
		sr_chk(!question_active(s.a) && so_text(d) == "old\none twothree", "Reopen with an encoding meanwhile: not now")
		sr_chk(!tab_can_detach(d), "no window of its own meanwhile")
		sr_land(s)
		there, _ := plat.path_exists(q)
		sr_chk(so_disk(p) == "old\none twothree" && !there && tab_can_detach(d), "...and the save that ran is as it should be")
	}

	// --- 4. the tab closes, the window closes ----------------------------------------------------

	@(private = "file")
	sr_slot :: proc(a: ^App, d: ^Document) -> int {
		for x, i in a.docs {if x == d {return i}}
		return -1
	}

	@(private = "file")
	sr_close_part :: proc() {
		fmt.println("-- 4. a close during a save --")
		open :: proc(name: string) -> (s: Sr, d: ^Document, p: string) {
			s = sr_begin(name)
			p = strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d = so_open(s.a, p, "one")
			sr_hold(s, d, p)
			return
		}
		{
			s, d, p := open("tab")
			defer sr_end(s)
			gen := d.gen
			request_close_tab(s.a, sr_slot(s.a, d), s.w)
			sr_chk(!question_active(s.a) && sr_slot(s.a, d) >= 0 && strings.contains(tab_note_of(d, .Saving, s.a).text, "The tab closes"), "the tab waits, asks nothing, and the row says it")
			sr_land(s)
			open := false
			for x in s.a.docs {if x != nil && x.gen == gen {open = true}}
			sr_chk(!open && so_disk(p) == "old\none", "...and closes when the text is in the file")
		}
		{
			s, d, p := open("tab-newer")
			defer sr_end(s)
			request_close_tab(s.a, sr_slot(s.a, d), s.w)
			so_type(d, "two")
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && sr_slot(s.a, d) >= 0 && so_kind(s.a) == .Close_Tab, "typed after that: it asks about the rest")
		}
		{
			s, d, p := open("tab-fail")
			defer sr_end(s)
			request_close_tab(s.a, sr_slot(s.a, d), s.w)
			save_write_fault = 112
			sr_land(s)
			sr_chk(so_disk(p) == "old\n" && sr_slot(s.a, d) >= 0 && d.modified && strings.contains(s.a.notice, "disk is full"), "the save fails: the tab stays")
		}
		{
			s, d, p := open("tab-cancel")
			defer sr_end(s)
			save_run_cancel(s.a, d)
			request_close_tab(s.a, sr_slot(s.a, d), s.w)
			sr_chk(so_kind(s.a) == .Close_Tab, "after Cancel: it asks as for any unsaved tab")
			so_answer(s.a, .Other, s.w)
			sr_chk(so_disk(p) == "old\n" && sr_slot(s.a, d) < 0 && save_runs_gone() == 1, "...and Close without saving closes it, with the worker still in its write")
			sr_land(s)
			sr_chk(so_disk(p) == "old\n" && sr_litter(s.dir) == "", "...whose file goes when it ends")
		}
		close :: proc(s: Sr) -> bool { // true: the window stays
			s.w.should_close = true
			return window_close_request(s.a, s.w, true, true)
		}
		{
			s, d, p := open("window")
			defer sr_end(s)
			other := app_add(s.a, new(Document))
			app_activate(s.a, other)
			sr_chk(close(s) && !s.w.should_close && app_active(s.a) == d, "the window waits, with the tab in front that it waits for")
			sr_chk(strings.contains(tab_note_of(d, .Saving, s.a).text, "Newtpad closes"), "...and the row says it")
			for _ in 0 ..< 5 {sr_frame(s)}
			sr_chk(!s.w.should_close && !question_active(s.a), "...quietly")
			sr_land(s)
			sr_chk(s.w.should_close && so_disk(p) == "old\none" && !d.modified, "the save lands, and the close goes on")
			sr_chk(!close(s) && s.a.active == other, "...to its end, with the tab in front that was there")
		}
		for how in ([]string{"fails", "is canceled"}) {
			s, d, p := open("window-no")
			defer sr_end(s)
			close(s)
			if how == "fails" {save_write_fault = 112} else {save_run_cancel(s.a, d)}
			sr_land(s)
			sr_chk(!s.w.should_close && !s.a.closing && d.modified && so_disk(p) == "old\n", fmt.tprintf("the save %s: the window stays", how))
			sr_chk(!close(s), "...and the next close keeps the text for the next start")
		}
		{
			s, d, p := open("window-stop")
			defer sr_end(s)
			save_run_cancel(s.a, d)
			sr_chk(!close(s) && d.modified, "after Cancel the window waits for nothing")
			sr_chk(so_disk(p) == "old\n", "...and the file is the old one")
		}
		{
			s, d, p := open("signout")
			defer sr_end(s)
			sr_chk(len(session_keep(s.a, true, true, forced = true)) == 0 && d.backup_good && so_disk(p) == "old\n", "a sign-out in the middle: the text is in the backup, and the file is the old one")
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && !d.modified && !d.backup_good, "...and when the sign-out does not come, the save lands")
		}
	}

	// --- 5. another program ----------------------------------------------------------------------

	@(private = "file")
	sr_outside :: proc(p, body: string) {
		time.sleep(20 * time.Millisecond)
		_ = os.write_entire_file(p, transmute([]u8)body)
	}

	@(private = "file")
	sr_outside_part :: proc() {
		fmt.println("-- 5. another program changes the file meanwhile --")
		{
			s := sr_begin("changed")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			sr_outside(p, "theirs, and longer\n")
			sr_chk(!watch_report_take(s.a, d, {gen = d.gen, stamp = plat.file_stamp_id(p), seen = watch_stamp_of(d)}, nil) && !d.disk_changed && so_text(d) == "old\none", "the watcher's report waits")
			sr_land(s)
			sr_chk(so_disk(p) == "theirs, and longer\n" && so_kind(s.a) == .Save_Changed && d.modified && sr_litter(s.dir) == "", "nothing is replaced, and the ordinary question comes")
			sr_gate_shut()
			so_answer(s.a, .Other, s.w)
			for t := time.tick_now(); !intrinsics.atomic_load(&sr_gate.waits) && sr_young(t); {time.sleep(time.Millisecond)}
			sr_outside(p, "theirs again\n")
			sr_land(s)
			q := question_head(s.a)
			sr_chk(so_disk(p) == "theirs again\n" && so_kind(s.a) == .Save_Changed && q.over == .That_One && strings.contains(question_view(s.a, q).title, "again"), "Save over it, and it changes once more: that is another version, and it asks again")
			sr_gate_shut()
			sr_outside(p, "theirs, while the question stands\n")
			so_answer(s.a, .Other, s.w)
			for t := time.tick_now(); !intrinsics.atomic_load(&sr_gate.waits) && sr_young(t); {time.sleep(time.Millisecond)}
			sr_outside(p, "theirs, once more\n")
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && !d.modified && !question_active(s.a), "the second Save over it counts for whatever is there")
			so_type(d, "two")
			sr_hold(s, d, p)
			sr_outside(p, "a day later\n")
			sr_land(s)
			sr_chk(so_disk(p) == "a day later\n" && so_kind(s.a) == .Save_Changed && question_head(s.a).over == .No, "...and not for the next save")
		}
		{
			s := sr_begin("late")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			sr_gate_open()
			for !intrinsics.atomic_load(&save_run_of(d).done) {time.sleep(time.Millisecond)}
			sr_outside(p, "at the last moment\n")
			sr_land(s)
			sr_chk(so_disk(p) == "at the last moment\n" && so_kind(s.a) == .Save_Changed, "changed after the last byte was written: the same")
		}
		{
			s := sr_begin("other")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "b.txt"))
			so_write(p, "old\n")
			so_write(q, "chosen to be replaced\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, q)
			sr_outside(q, "not that one\n")
			sr_land(s)
			sr_chk(so_disk(q) == "not that one\n" && d.path == p && d.modified && so_kind(s.a) == .Save_Changed, "Save as over a file that changes: nothing is written, and it asks")
			question_drop_all(s.a)
			save_request(s.a, d, q, s.w)
			sr_land(s)
			sr_chk(so_disk(q) == "old\none" && d.path == q && !d.modified && so_disk(p) == "old\n", "...and again: it lands")
		}
		{
			s := sr_begin("appears")
			defer sr_end(s)
			q := strings.clone(so_join(s.dir, "new.txt"))
			d := app_active(s.a)
			so_type(d, "mine")
			sr_hold(s, d, q)
			sr_outside(q, "somebody was faster\n")
			sr_land(s)
			sr_chk(so_disk(q) == "somebody was faster\n" && d.path == "" && d.modified, "a new file whose name is taken meanwhile: the other one stays")
		}
		{
			s := sr_begin("gone")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			plat.file_delete(p)
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && !d.modified && !d.disk_gone, "deleted meanwhile: the save makes it again")
		}
		{
			s := sr_begin("name")
			defer sr_end(s)
			p, l := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "second name.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			linked := plat.file_hard_link_for_test(l, p)
			sr_land(s)
			sr_chk(linked && so_disk(p) == "old\none" && so_disk(l) == "old\none" && !d.modified, "a second name meanwhile: both names have the new text")
		}
		{
			s := sr_begin("readonly")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			plat.file_readonly_for_test(p, true)
			sr_land(s)
			sr_chk(so_disk(p) == "old\n" && d.modified && s.a.notice_id == .Save_Read_Only && sr_litter(s.dir) == "", "read-only meanwhile: not replaced, and the card for that")
			plat.file_readonly_for_test(p, false)
		}
		{
			s := sr_begin("held")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			h, ok := plat.file_hold_for_test(p, false)
			sr_land(s)
			plat.file_release_for_test(h)
			sr_chk(ok && so_disk(p) == "old\n" && d.modified && s.a.notice_id == .Save_Failed && sr_litter(s.dir) == "", fmt.tprintf("held open by another program at the end: %q", s.a.notice))
		}
	}

	// Another program saves at the very last moment: after every look but the last one.
	@(private = "file")
	sr_last: struct {
		p, body: string,
		n:       int,
	}

	@(private = "file")
	sr_last_part :: proc() {
		fmt.println("-- 5c. the last look --")
		strike :: proc(path: string) {
			if sr_last.n == 0 {return}
			sr_last.n -= 1
			_ = os.write_entire_file(sr_last.p, transmute([]u8)sr_last.body)
		}
		defer plat.atomic_look_hook = nil
		was := g_save_wait_ms
		defer g_save_wait_ms = was
		for how in ([]string{"beside the window", "on the main thread", "into the file itself"}) {
			for as in ([]bool{false, true}) {
				g_save_wait_ms = 0 if how == "on the main thread" else 1
				s := sr_begin("last")
				defer sr_end(s)
				p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "b.txt"))
				so_write(p, "old\n")
				so_write(q, "chosen to be replaced\n")
				d := so_open(s.a, p, "one")
				to := q if as else p
				if how == "into the file itself" {plat.file_hard_link_for_test(strings.concatenate({to, " second name"}, context.temp_allocator), to)}
				was_is := plat.file_stamp_id(to)
				sr_last = {to, "theirs, at the last moment\n", 1}
				plat.atomic_look_hook = strike
				save_request(s.a, d, to, s.w)
				sr_land(s)
				now_is := plat.file_stamp_id(to)
				h := question_head(s.a)
				sr_chk(so_disk(to) == sr_last.body && was_is.id == now_is.id && d.modified && d.path == p && so_kind(s.a) == .Save_Changed && sr_litter(s.dir) == "" && strings.contains(question_view(s.a, h).title, filepath.base(to)), fmt.tprintf("%s%s: their text stays, the tab is unsaved, and it asks", "Save as, " if as else "", how))
				rec, _ := recovered_dir(false)
				sr_chk(so_names(rec) == "", "...and no copy stays in the Recovered folder")
				// The answer is about that version. Another one at the last moment asks again, and
				// the second answer counts.
				sr_last = {to, "theirs, once more\n", 1}
				so_answer(s.a, .Other, s.w)
				sr_land(s)
				again := so_disk(to) == sr_last.body && so_kind(s.a) == .Save_Changed && question_head(s.a).over == .That_One
				sr_last = {to, "theirs, a third time\n", 1}
				so_answer(s.a, .Other, s.w)
				sr_land(s)
				sr_chk(again && so_disk(to) == "old\none" && d.path == to && !d.modified && !question_active(s.a), "...Save over it: asks once more about a newer one, and then it lands")
				plat.atomic_look_hook = nil
			}
		}
		g_save_wait_ms = 1
		{
			s := sr_begin("put-there")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "b.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			for body in ([]string{"new\n", "old\n"}) {
				so_write(q, body)
				plat.file_time_copy_for_test(q, p)
				plat.file_delete(p)
				os.rename(q, p)
				save_request(s.a, d, p, s.w)
				sr_land(s)
				if body == "new\n" {
					sr_chk(so_disk(p) == "new\n" && so_kind(s.a) == .Save_Changed, "another file with the same length and the old time on it: it asks")
					question_drop_all(s.a)
				} else {
					sr_chk(so_disk(p) == "old\none" && !question_active(s.a), "...and with the same bytes: no question")
				}
			}
		}
		{
			s := sr_begin("ordinary")
			defer sr_end(s)
			p, keep := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "time.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p)
			plat.atomic_look_hook = proc(path: string) {plat.file_attribute_flip_for_test(path)}
			gaps, moves: [dynamic]f64
			asked := 0
			for i in 0 ..< 200 {
				g_save_wait_ms = 0 if i % 2 == 0 else 1
				so_type(d, "x")
				if i % 3 == 0 { // another program touches the file and puts the time back
					so_write(keep, "")
					plat.file_time_copy_for_test(keep, p)
					_ = os.write_entire_file(p, transmute([]u8)so_disk(p))
					plat.file_time_copy_for_test(p, keep)
				}
				if i % 10 == 1 {plat.file_time_copy_for_test(p, s.dir)} // ...or leaves another time, over the same bytes
				save_request(s.a, d, p, s.w)
				sr_land(s)
				append(&gaps, plat.atomic_gap_us)
				append(&moves, plat.atomic_replace_us)
				if question_active(s.a) || d.modified || so_disk(p) != so_text(d) {asked += 1}
				question_drop_all(s.a)
			}
			plat.atomic_look_hook = nil
			slice.sort(gaps[:])
			slice.sort(moves[:])
			sr_chk(asked == 0, fmt.tprintf("200 ordinary saves, with a time put back and an attribute set in between: %d questions", asked))
			fmt.printfln("       from the last look to ReplaceFileW: median %.1f us, longest %.1f us; ReplaceFileW itself: median %.0f us, longest %.0f us", gaps[100], gaps[199], moves[100], moves[199])
		}
	}

	// --- 6. it fails --------------------------------------------------------------------------------

	@(private = "file")
	sr_fail_part :: proc() {
		fmt.println("-- 6. the disk says no --")
		Row :: struct {
			code: u32,
			says: string,
		}
		for r in ([]Row{{112, "The disk is full."}, {21, "Its folder is not there, or cannot be reached."}, {1117, "Not all of it could be written"}, {64, "Its folder is not there, or cannot be reached."}}) {
			s := sr_begin("fault")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, sr_big(3))
			before := strings.clone(so_disk(p))
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p, 2 << 20)
			save_write_fault = r.code
			so_type(d, "two")
			sr_land(s)
			sr_chk(so_disk(p) == before && d.modified && strings.has_suffix(so_text(d), "onetwo") && strings.contains(s.a.notice, r.says) && sr_litter(s.dir) == "", fmt.tprintf("error %d in the middle: the old file, the whole text in the tab, and %q", r.code, r.says))
		}
		{
			s := sr_begin("flush")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			plat.atomic_close_fault = true
			sr_land(s)
			plat.atomic_close_fault = false
			sr_chk(so_disk(p) == "old\n" && d.modified && sr_litter(s.dir) == "", "the disk does not confirm it: the old file")
		}
		{
			s := sr_begin("lost")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			save_write_lost = true
			save_request(s.a, d, p, s.w)
			sr_land(s)
			save_write_lost = false
			sr_chk(so_disk(p) == "old\n" && d.modified && strings.contains(s.a.notice, "could not read all"), "writes that wrote nothing: the length on disk is asked, and the old file stays")
		}
		{
			s := sr_begin("folder")
			defer sr_end(s)
			sub := strings.clone(so_dir(fmt.tprintf("%d-stick", sr_n)))
			p := strings.clone(so_join(sub, "a.txt"))
			d := app_active(s.a)
			so_type(d, "mine")
			plat.dir_remove(sub)
			save_request(s.a, d, p, s.w)
			sr_land(s)
			sr_chk(d.path == "" && d.modified && s.a.notice_id == .Save_Failed, fmt.tprintf("a folder that is gone before the start: %q", s.a.notice))
		}
	}

	// --- 7. a large file, read in blocks from the very file ------------------------------------------

	@(private = "file")
	sr_large_part :: proc() {
		fmt.println("-- 7. a large file, read in blocks --")
		was := doc_source_threshold
		doc_source_threshold = 1 << 20
		defer doc_source_threshold = was
		open :: proc(name: string, mb := 6) -> (s: Sr, d: ^Document, p, body: string) {
			s = sr_begin(name)
			p = strings.clone(so_join(s.dir, "big.log"))
			body = sr_big(mb)
			so_write(p, body)
			d = so_open(s.a, p)
			return
		}
		{
			s, d, p, body := open("large")
			defer sr_end(s)
			so_type(d, "one")
			held := sr_hold(s, d, p, 3 << 20)
			d.cursor, d.anchor = 10, 10
			doc_insert_text(d, transmute([]u8)string("[in the middle]"))
			now := strings.clone(so_text(d))
			sr_land(s)
			sr_chk(held && d.fsrc != nil && so_disk(p) == strings.concatenate({body, "one"}), "the file has the text of the start")
			sr_chk(so_text(d) == now && d.modified && doc_text_here(d), "the tab reads every byte of its newer text from the safe copy")
			for len(d.undo) > 0 {doc_undo(d)}
			sr_chk(so_text(d) == body && d.modified, "the undo goes back to the text as it was opened")
		}
		for newer in ([]bool{false, true}) {
			s, d, p, body := open("large-slowcopy")
			defer sr_end(s)
			plat.file_source_pin_hook = proc(fs: ^plat.File_Source, off: int) {time.sleep(40 * time.Millisecond)}
			defer plat.file_source_pin_hook = nil
			so_type(d, "one")
			sr_hold(s, d, p, 3 << 20)
			if newer {so_type(d, "two")}
			sr_gate_open()
			for !intrinsics.atomic_load(&save_run_of(d).done) {time.sleep(time.Millisecond)}
			sr_frame(s)
			waits := save_run_of(d) != nil && so_disk(p) == body
			sr_land(s)
			steps := len(d.undo)
			for len(d.undo) > 0 {doc_undo(d)}
			sr_chk(waits && steps == (2 if newer else 1) && so_disk(p) == strings.concatenate({body, "one"}) && so_text(d) == body, fmt.tprintf("the safe copy is slower than the save%s: it waits, and the undo history stays whole", ", with a newer text" if newer else ""))
		}
		{
			// The original cannot be secured, and nothing was typed: as before, the tab is read again.
			s, d, p, body := open("large-noroom")
			defer sr_end(s)
			so_type(d, "one")
			plat.file_source_free_space_override = 0
			defer plat.file_source_free_space_override = -1
			sr_hold(s, d, p, 3 << 20)
			sr_land(s)
			want := strings.concatenate({body, "one"})
			sr_chk(so_disk(p) == want && so_text(d) == want && !d.modified && !d.src_damaged, "no room for the safe copy: it lands, and the tab is read again")
		}
		{
			s, d, p, body := open("large-noroom-newer")
			defer sr_end(s)
			so_type(d, "one")
			plat.file_source_free_space_override = 0
			defer plat.file_source_free_space_override = -1
			sr_hold(s, d, p, 3 << 20)
			so_type(d, "two")
			sr_land(s)
			want := strings.concatenate({body, "onetwo"})
			sr_chk(so_disk(p) == want && so_text(d) == want && !d.modified && !d.src_damaged, "...and with a newer text: all of it is saved, and no byte is lost")
		}
		for typed in ([]bool{false, true}) {
			s, d, p, body := open("large-as")
			defer sr_end(s)
			q := strings.clone(so_join(s.dir, "copy.log"))
			sr_hold(s, d, q, 3 << 20)
			if typed {so_type(d, "typed")}
			now := strings.clone(so_text(d))
			sr_land(s)
			plat.file_delete(p) // the old file is nobody's now
			for d.fsrc != nil && !doc_text_here(d) && d.modified && !d.src_damaged {
				doc_pin_poll(d)
				time.sleep(time.Millisecond)
			}
			sr_chk(so_disk(q) == body && d.path == q && so_text(d) == now && d.modified == typed && !d.src_damaged, fmt.tprintf("Save as of a clean large file%s", ", typed in meanwhile" if typed else ""))
		}
		{
			s, d, p, body := open("large-replaced")
			defer sr_end(s)
			q := strings.clone(so_join(s.dir, "copy.log"))
			sr_hold(s, d, q, 3 << 20)
			so_write(p, "another file\n") // deleted and made again
			time.sleep(2 * plat.FILE_SOURCE_IDLE_MS * time.Millisecond) // until then the old one can be read
			sr_land(s)
			there, _ := plat.path_exists(q)
			sr_chk(!there && s.a.notice_id == .Save_Failed && sr_litter(s.dir) == "", fmt.tprintf("the original goes while it is read: no half copy, and %q", s.a.notice))
			_ = body
		}
		for how in ([]string{"beside the window", "on the main thread"}) {
			// Rewritten in its place, where no hash looks: at the end of a read that an edit moved
			// off the strides. What was read is half of one text and half of the other.
			s, d, p, _ := open("large-rewritten")
			defer sr_end(s)
			for t := time.tick_now(); !doc_hashes_ready(d) && sr_young(t); {time.sleep(time.Millisecond)}
			plat.file_source_free_space_override = 0
			defer plat.file_source_free_space_override = -1
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("x"))
			q := strings.clone(so_join(s.dir, "copy.log"))
			sr_path = p
			patch :: proc(pos: int) {
				if pos >= 3 << 20 && sr_path != "" {
					plat.file_patch_for_test(sr_path, 5 << 20 - 100, transmute([]u8)string("ANOTHER TEXT"))
					sr_path = ""
				}
			}
			if how == "beside the window" {
				sr_hold(s, d, q, 3 << 20)
				patch(3 << 20)
				sr_land(s)
			} else {
				g_save_wait_ms = 0
				base_hook := plat.atomic_write_hook
				plat.atomic_write_hook = proc(written: int) {patch(written)}
				save_request(s.a, d, q, s.w)
				plat.atomic_write_hook = base_hook
				g_save_wait_ms = 1
			}
			there, _ := plat.path_exists(q)
			sr_chk(sr_path == "" && !there && s.a.notice_id == .Save_Failed && d.modified && sr_litter(s.dir) == "", fmt.tprintf("the original is rewritten in its place while it is read (%s): no file with half of each text", how))
		}
		{
			s, d, p, _ := open("large-reload")
			defer sr_end(s)
			q := strings.clone(so_join(s.dir, "copy.log"))
			sr_hold(s, d, q, 3 << 20)
			save_slow_ms_per_mb = 5
			sr_gate_open()
			again := doc_reload(d)
			save_slow_ms_per_mb = 0
			sr_frame(s)
			there, _ := plat.path_exists(q)
			sr_chk(again && !save_run_any() && !there && s.a.notice_id == .Save_Failed && d.path == p, "the tab is read again by the program itself: the save stops first, and a card says it")
		}
	}

	// --- 8. more than one ------------------------------------------------------------------------------

	@(private = "file")
	sr_tabs_part :: proc() {
		fmt.println("-- 8. several tabs --")
		s := sr_begin("tabs")
		defer sr_end(s)
		p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "b.txt"))
		so_write(p, "a\n")
		so_write(q, "b\n")
		d := so_open(s.a, p, "one")
		e := so_open(s.a, q, "two")
		sr_hold(s, d, p)
		save_request(s.a, e, q, s.w)
		sr_chk(save_run_of(d) != nil && save_run_of(e) != nil, "two saves run at the same time")
		sr_chk(save_request(s.a, e, p, s.w) == .Failed, "a tab that is being saved goes nowhere else")
		sr_land(s)
		sr_chk(so_disk(p) == "a\none" && so_disk(q) == "b\ntwo" && !d.modified && !e.modified, "...and both land")
		so_type(d, "!")
		sr_hold(s, d, p)
		sr_chk(save_request(s.a, e, p, s.w) == .Failed && strings.contains(s.a.notice, "Another tab is being saved"), "Save as of another tab to the file that is being written: not now")
		s.a.notice_kind = .Info
		sr_land(s)
		sr_chk(so_disk(p) == "a\none!" && strings.contains(s.a.notice, "a.txt is saved"), "a save that ends behind another tab says which one it was")
	}

	// --- 9. how it is written ------------------------------------------------------------------------------

	@(private = "file")
	sr_form_part :: proc() {
		fmt.println("-- 9. encodings --")
		s := sr_begin("form")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "\xFF\xFEo\x00l\x00d\x00")
		d := so_open(s.a, p, "\u20AC")
		sr_hold(s, d, p)
		doc_set_encoding(d, .UTF8)
		sr_land(s)
		sr_chk(so_disk(p) == "\xFF\xFEo\x00l\x00d\x00\xAC\x20" && d.modified && d.enc == .UTF8, "another encoding chosen meanwhile: the file has the old one, and the tab is unsaved")
		save_request(s.a, d, p, s.w)
		sr_land(s)
		sr_chk(so_disk(p) == "\uFEFFold\u20AC" && !d.modified, "...and the next save writes the new one")
	}

	// --- 10. the backup -------------------------------------------------------------------------------------

	@(private = "file")
	sr_backup_part :: proc() {
		fmt.println("-- 10. the backup of the text --")
		s := sr_begin("backup")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "old\n")
		d := so_open(s.a, p, "one")
		session_save(s.a)
		sr_hold(s, d, p)
		so_type(d, "two")
		sr_land(s)
		sr_chk(!d.backup_good, "a backup from before the save is no backup of the newer text")
		sr_hold(s, d, p)
		so_type(d, "three")
		session_save(s.a)
		sr_land(s)
		sr_chk(d.backup_good && d.backup_rev == d.revision, "one that was written during the save stays good")
	}

	@(private = "file")
	sr_backup_file :: proc(d: ^Document) -> string {
		dir, _ := session_dir()
		return so_disk(backup_path(so_join(dir, "backups"), d.backup_slot - 1))
	}

	@(private = "file")
	sr_beside_part :: proc() {
		fmt.println("-- 10b. the autosave of a long text --")
		backup_beside_min = 1
		defer backup_beside_min = BACKUP_BESIDE_MIN
		autosave :: proc(s: Sr) -> bool {return session_save(s.a, now = time.tick_now())}
		land :: proc(s: Sr) -> (ended: bool) {
			sr_gate_open()
			for t := time.tick_now(); save_run_work() && sr_young(t); {
				if save_run_frame(s.a, s.w) {ended = true}
				time.sleep(time.Millisecond)
			}
			return
		}
		s := sr_begin("beside")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "old\n")
		d := so_open(s.a, p, "one")
		one, rev := strings.clone(so_text(d)), d.revision
		sr_gate_shut()
		sr_chk(autosave(s) && !d.backup_good && !d.backup_failed && save_run_reads(d), "it is written beside the window, and nothing is called a backup yet")
		so_type(d, "two")
		autosave(s)
		sr_chk(land(s) && d.backup_good && d.backup_rev == rev && sr_backup_file(d) == one, "it lands: the backup is the text of its start")
		sr_gate_shut()
		autosave(s)
		sr_chk(int_in(session_store().committed[:], d.backup_slot - 1) && sr_backup_file(d) == one, "the next one begins, and session.txt names the one that is there")
		two := strings.clone(so_text(d))
		land(s)
		sr_chk(sr_backup_file(d) == two && d.backup_rev == d.revision, "...until the newer one is")

		so_type(d, "three")
		sr_gate_shut()
		autosave(s)
		save_write_fault = 112
		land(s)
		save_write_fault = 0
		sr_chk(d.backup_failed && d.backup_good && sr_backup_file(d) == two, "a full disk: the last good one stays, and the tab says that it has none of the newest text")
		sr_gate_shut()
		d.backup_retry_at = {}
		autosave(s)
		sr_gate_open()
		three := strings.clone(so_text(d))
		complete := session_save(s.a) && sr_backup_file(d) == three && d.backup_rev == d.revision
		land(s)
		sr_chk(complete && sr_backup_file(d) == three, "a close in the middle of one: that session is complete, with the newest text")

		so_type(d, "four")
		sr_gate_shut()
		autosave(s)
		was := g_save_wait_ms
		g_save_wait_ms = 0
		save_request(s.a, d, p, s.w)
		g_save_wait_ms = was
		so_type(d, "five")
		land(s)
		sr_chk(!d.backup_good && so_disk(p) == strings.concatenate({three, "four"}, context.temp_allocator), "a save lands in the middle of one: the older text is not the backup of the newer tab")
		sr_gate_shut()
		autosave(s)
		app_new_scratch(s.a)
		sr_gate_open()
		app_close(s.a, sr_slot(s.a, d))
		land(s)
		sr_chk(!save_run_work(), "the tab closes in the middle of one")
		dir, _ := session_dir()
		sr_chk(sr_litter(so_join(dir, "backups")) == "", "and nothing half is in the folder")
	}

	@(private = "file")
	sr_hash_go: bool

	// The original of a large file is written by another program while a copy of it is saved, and
	// it gets longer: a log that only grew, or another text. With the hashes there or on their
	// way, with an edit that moves every read off the strides or without.
	@(private = "file")
	sr_grown_part :: proc() {
		fmt.println("-- 10e. the original gets longer while it is read --")
		was := doc_source_threshold
		doc_source_threshold = 1 << 20
		plat.file_source_free_space_override = 0 // no safe copy
		defer {
			doc_source_threshold = was
			plat.file_source_free_space_override = -1
			g_save_wait_ms = 1
		}
		Kind :: enum {Grows, Patch_Grows, Rewrite_Longer}
		body := strings.clone(sr_big(4))
		other := strings.clone(sr_big(5, "A LINE OF THE NEW TEXT\n"))
		defer {delete(body);delete(other)}
		act :: proc(p, other: string, kind: Kind) {
			switch kind {
			case .Grows:
			case .Patch_Grows:
				plat.file_patch_for_test(p, 3 << 20 - 100, transmute([]u8)string("ANOTHER TEXT"))
			case .Rewrite_Longer:
				_ = os.write_entire_file(p, transmute([]u8)other)
				return
			}
			plat.file_append_for_test(p, transmute([]u8)string("one more line of the log\n"))
		}
		for n in 0 ..< 24 {
			pending, edited, main_thread, kind := n & 1 != 0, n & 2 != 0, n & 4 != 0, Kind(n / 8)
			if main_thread && !edited {continue} // the same reads
			s := sr_begin("grown")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "big.log")), strings.clone(so_join(s.dir, "copy.log"))
			so_write(p, body)
			intrinsics.atomic_store(&sr_hash_go, false)
			if pending {
				index_hash_hook = proc(k: int) {
					for t := time.tick_now(); k > 0 && !intrinsics.atomic_load(&sr_hash_go) && time.duration_milliseconds(time.tick_since(t)) < 200; {time.sleep(time.Millisecond)}
					if k > 0 {intrinsics.atomic_store(&sr_hash_go, true)}
				}
			}
			d := so_open(s.a, p)
			for t := time.tick_now(); !(doc_index_done(d) if pending else doc_hashes_ready(d)) && sr_young(t); {time.sleep(time.Millisecond)}
			if edited {
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("x"))
			}
			before := !doc_hashes_ready(d)
			@(static) hp, ho: string
			@(static) hk: Kind
			@(static) hit: bool
			hp, ho, hk, hit = p, other, kind, false
			if main_thread {
				g_save_wait_ms = 0
				plat.atomic_write_hook = proc(written: int) {if written >= 1 << 20 && !hit {hit = true;act(hp, ho, hk)}}
				save_request(s.a, d, q, s.w)
				plat.atomic_write_hook = nil
				g_save_wait_ms = 1
			} else {
				hit = sr_hold(s, d, q, 1 << 20)
				act(p, other, kind)
				sr_land(s)
			}
			index_hash_hook = nil
			got, now := so_disk(q), so_disk(p)
			pre := "x" if edited else ""
			there, _ := plat.path_exists(q)
			right := there && got == strings.concatenate({pre, body}, context.temp_allocator)
			one := pending && there && got == strings.concatenate({pre, now[:len(body)]}, context.temp_allocator) // all of it from the file as it is now
			saved := there && d.path == q && !d.modified
			ok := right && saved if kind == .Grows else (!there && d.path == p && s.a.notice_id == .Save_Failed && strings.contains(s.a.notice, "Try again")) || (right || one) && saved
			sr_chk(hit && before == pending && ok, fmt.tprintf("%v, hashes %s, %s, %s: %s", kind, "on their way" if pending else "ready", "edited" if edited else "clean", "the main thread" if main_thread else "a worker", "refused" if !there else "the whole old text" if right else "one whole text" if one else "HALF OF EACH TEXT"))
		}

		// The backup of such a tab: a good one is not replaced by one with bytes that the tab never
		// had, by no retry either. A log that only grows is backed up.
		backup_beside_min = 1
		defer backup_beside_min = BACKUP_BESIDE_MIN
		run :: proc(s: Sr) {
			for t := time.tick_now(); save_run_work() && sr_young(t); {
				save_run_frame(s.a, s.w)
				time.sleep(time.Millisecond)
			}
		}
		for kind in ([]string{"patched", "patched and longer", "rewritten and longer", "longer"}) {
			s := sr_begin("grown-backup")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "big.log"))
			so_write(p, body)
			d := so_open(s.a, p)
			for t := time.tick_now(); !doc_hashes_ready(d) && sr_young(t); {time.sleep(time.Millisecond)}
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("x"))
			session_save(s.a, now = time.tick_now())
			run(s)
			first := sr_backup_file(d) == strings.concatenate({"x", body}, context.temp_allocator)
			d.cursor, d.anchor = 1, 1
			doc_insert_text(d, transmute([]u8)string("y"))
			sr_gate_shut(1 << 20)
			session_save(s.a, now = time.tick_now())
			for t := time.tick_now(); !intrinsics.atomic_load(&sr_gate.waits) && sr_young(t); {time.sleep(time.Millisecond)}
			act(p, other, .Grows if kind == "longer" else .Rewrite_Longer if kind == "rewritten and longer" else .Patch_Grows)
			if kind == "patched" {plat.file_truncate_for_test(p, i64(len(body)))}
			sr_gate_open()
			run(s)
			for _ in 0 ..< 3 {
				d.backup_retry_at = {}
				session_save(s.a, now = time.tick_now())
				run(s)
			}
			b := sr_backup_file(d)
			newest := b == strings.concatenate({"xy", body}, context.temp_allocator)
			sr_chk(first && (newest || kind != "longer" && b == strings.concatenate({"x", body}, context.temp_allocator)), fmt.tprintf("...a backup while the original is %s: %s", kind, "the newest text" if newest else "the last good one stays"))
		}
	}

	// A save begins again when the file moved under it. Not without an end.
	@(private = "file")
	sr_tries_part :: proc() {
		fmt.println("-- 10f. a time that changes at every look --")
		@(static) hp: string
		@(static) looks: int
		for main_thread in ([]bool{false, true}) {
			s := sr_begin("tries")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			hp, looks = p, 0
			g_save_wait_ms = 0 if main_thread else 1
			save_slow_ms_per_mb = 20 // a save of its own frame, each time
			plat.atomic_look_hook = proc(path: string) {
				looks += 1
				t, _ := time.components_to_time(2020, 1, 2, looks / 60 % 24, looks % 60, 5)
				os.change_times(hp, t, t)
			}
			save_request(s.a, d, p, s.w)
			for t := time.tick_now(); save_run_work() && time.duration_seconds(time.tick_since(t)) < 3; {
				sr_frame(s)
				time.sleep(time.Millisecond)
			}
			plat.atomic_look_hook = nil
			save_slow_ms_per_mb = 0
			sr_chk(!save_run_work() && looks == SAVE_AGAIN_MAX + 1 && d.modified && so_disk(p) == "old\n" && s.a.notice_id == .Save_Failed, fmt.tprintf("%s: %d tries, then a card", "the main thread" if main_thread else "beside the window", looks))
			g_save_wait_ms = 1
			save_request(s.a, d, p, s.w)
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && !d.modified, "...and the next save lands")
		}
	}

	// Save as over another file, and then the question about characters: that file changes
	// while the question is open.
	@(private = "file")
	sr_dialog_part :: proc() {
		s := sr_begin("dialog")
		defer sr_end(s)
		for changes in ([]bool{true, false}) {
			p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, fmt.tprintf("b%v.txt", changes)))
			so_write(p, "old\n")
			so_write(q, "chosen\n")
			d := so_open(s.a, p, "\u4e2d")
			doc_set_encoding(d, .CP1252)
			save_request(s.a, d, q, s.w)
			lossy := so_kind(s.a) == .Lossy_Encoding
			if changes {sr_outside(q, "theirs, under the question\n")}
			so_answer(s.a, .Primary, s.w)
			sr_land(s)
			h := question_head(s.a)
			if changes {
				sr_chk(lossy && so_disk(q) == "theirs, under the question\n" && h != nil && h.kind == .Save_Changed && h.over == .No, "Save as, and the other file changes under the question about characters: it asks")
				question_drop_all(s.a)
				app_close(s.a, sr_slot(s.a, d))
			} else {
				sr_chk(lossy && so_disk(q) == "old\n\u4e2d" && h == nil && !d.modified, "...and it does not when nothing changed")
			}
		}
	}

	// The original of a large file cannot be read for a while: the backup is tried again by
	// itself, and not only when the person types.
	@(private = "file")
	sr_retry_part :: proc() {
		fmt.println("-- 10d. a backup whose original cannot be read --")
		was := doc_source_threshold
		doc_source_threshold, backup_beside_min = 1 << 20, 1
		plat.file_source_free_space_override = 0 // no safe copy
		defer {
			doc_source_threshold, backup_beside_min = was, BACKUP_BESIDE_MIN
			plat.file_source_free_space_override = -1
		}
		s := sr_begin("retry")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "big.log"))
		body := sr_big(3)
		so_write(p, body)
		d := so_open(s.a, p, "one")
		time.sleep(2 * plat.FILE_SOURCE_IDLE_MS * time.Millisecond)
		h, held := plat.file_hold_for_test(p, false) // another program has it for itself
		run :: proc(s: Sr) {
			for t := time.tick_now(); save_run_work() && sr_young(t); {
				save_run_frame(s.a, s.w)
				time.sleep(time.Millisecond)
			}
		}
		pauses: [3]f64
		for &pause in pauses {
			d.backup_retry_at = {} // the pause is over
			session_save(s.a, now = time.tick_now())
			run(s)
			pause = d.backup_retry_s
		}
		sr_chk(held && d.backup_failed && !d.backup_good && pauses[0] > 0 && pauses[1] > pauses[0] && pauses[2] > pauses[1] && session_next_retry(s.a) != {}, fmt.tprintf("it is tried again by itself, with growing pauses (%v s)", pauses))
		plat.file_release_for_test(h)
		if base.pt_take_fault(&d.pt) {} // (a read of the test)
		d.backup_retry_at = {}
		session_save(s.a, now = time.tick_now())
		run(s)
		sr_chk(!d.backup_failed && d.backup_good && d.backup_rev == d.revision && sr_backup_file(d) == strings.concatenate({body, "one"}, context.temp_allocator) && session_next_retry(s.a) == {}, "...until it worked, and then no more")
	}

	// A Replace all that was undone gives its memory back. Not while a save reads it.
	@(private = "file")
	sr_memory_part :: proc() {
		fmt.println("-- 10c. the memory of the text --")
		s := sr_begin("memory")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		d := app_active(s.a)
		body := sr_big(17, "text that only the save still needs\n")
		doc_insert_text(d, transmute([]u8)body)
		so_type(d, ".")
		sr_hold(s, d, p, 1 << 20)
		for len(d.undo) > 0 {doc_undo(d)}
		so_type(d, "short")
		d.arena_loose = true
		doc_arena_tick(d)
		held := d.arena_loose
		sr_land(s)
		sr_chk(held && so_disk(p) == strings.concatenate({body, "."}), "17 MB that no state of the tab names any more reach the file")
		doc_arena_tick(d)
		sr_chk(!d.arena_loose && base.pt_arena_bytes(&d.pt) < 17 << 20, "...and are given back after it")
	}

	// The window's X, and whether the window stays.
	@(private = "file")
	sr_x :: proc(s: Sr) -> bool {
		s.w.should_close = true
		return window_close_request(s.a, s.w, true, true)
	}

	// Frames, with the gate as it is. What the window does then.
	@(private = "file")
	sr_frames :: proc(s: Sr, n := 5) {
		for _ in 0 ..< n {
			sr_frame(s)
			if s.w.should_close && !window_close_request(s.a, s.w, true, true) {
				s.w.should_close = true
				return
			}
			time.sleep(time.Millisecond)
		}
	}

	// A canceled save whose worker stands in its write holds nobody up.
	@(private = "file")
	sr_stuck_part :: proc() {
		fmt.println("-- 4b. a write that does not come back --")
		was_max := backup_max
		defer backup_max = was_max
		for how in ([]string{"Restore session off", "a text over the limit"}) {
			for answer in ([]Question_Answer{.None, .Other, .Cancel}) {
				s := sr_begin("cancel-x")
				defer sr_end(s)
				set := settings_default()
				set.restore_session = how != "Restore session off"
				settings_save(set)
				backup_max = was_max if how == "Restore session off" else 3
				defer {
					backup_max = was_max
					set.restore_session = true
					settings_save(set)
				}
				p := strings.clone(so_join(s.dir, "a.txt"))
				so_write(p, "old\n")
				d := so_open(s.a, p, "one")
				sr_hold(s, d, p)
				save_run_cancel(s.a, d)
				asked := sr_x(s) && so_kind(s.a) == .Close_Tab
				sr_frames(s)
				switch answer {
				case .None:
					stays := so_kind(s.a) == .Close_Tab
					sr_gate_open()
					for t := time.tick_now(); save_run_work() && sr_young(t); {
						sr_frame(s)
						time.sleep(time.Millisecond)
					}
					sr_frames(s)
					sr_chk(asked && stays && so_kind(s.a) == .Close_Tab && s.a.closing, fmt.tprintf("%s: Cancel, then the X: the question stays when the canceled save has ended", how))
				case .Other:
					t := time.tick_now()
					so_answer(s.a, .Other, s.w)
					sr_frames(s)
					ms := time.duration_milliseconds(time.tick_since(t))
					sr_chk(asked && s.w.should_close && !question_active(s.a) && save_runs_gone() == 1 && ms < 1000 && so_disk(p) == "old\n", fmt.tprintf("%s: Close without saving: the window goes, though the worker still stands", how))
				case .Cancel:
					so_answer(s.a, .Cancel, s.w)
					sr_frames(s)
					sr_chk(asked && !s.w.should_close && !s.a.closing && d.modified, fmt.tprintf("%s: Cancel in the question: the window stays", how))
				case .Primary:
				}
			}
		}
		was := doc_source_threshold
		doc_source_threshold = 1 << 20
		defer doc_source_threshold = was
		pipe, pipe_read, pok := plat.pipe_stuck_for_test()
		defer {
			plat.file_release_for_test(pipe_read)
			plat.file_release_for_test(pipe)
			save_stuck_pipe = nil
			save_unstick_off = false
		}
		stuck :: proc(name: string, pipe: rawptr) -> (s: Sr, d: ^Document, p, body: string) {
			s = sr_begin(name)
			p = strings.clone(so_join(s.dir, "big.log"))
			body = sr_big(4)
			so_write(p, body)
			d = so_open(s.a, p, "one")
			doc_pin_settle(d)
			save_stuck_pipe = pipe
			save_request(s.a, d, p, s.w)
			time.sleep(20 * time.Millisecond)
			return
		}
		{
			s, d, p, body := stuck("pipe-cancel", pipe)
			defer sr_end(s)
			runs := save_run_of(d) != nil
			save_run_cancel(s.a, d)
			save_stuck_pipe = nil
			for t := time.tick_now(); save_run_work() && sr_young(t); {
				sr_frame(s)
				time.sleep(time.Millisecond)
			}
			sr_chk(pok && runs && save_runs_gone() == 0 && sr_litter(s.dir) == "", "a write that Windows does not give back: Cancel ends it, and its file goes")
			sr_chk(so_disk(p) == body && so_text(d) == strings.concatenate({body, "one"}, context.temp_allocator) && plat.file_source_state(d.fsrc) < .Changed, "...and the tab reads its original as before")
			save_request(s.a, d, p, s.w)
			sr_land(s)
			sr_chk(so_disk(p) == strings.concatenate({body, "one"}, context.temp_allocator) && !d.modified, "...and saves")
		}
		for large in ([]bool{false, true}) {
			// Not even that ends it: the tab closes, and the worker keeps the text and the file.
			doc_source_threshold = 1 << 20 if large else was
			s, d, p, body := stuck("pipe-close", pipe)
			sr_x(s) // (the window waits, and Cancel ends that)
			save_unstick_off = true
			save_run_cancel(s.a, d)
			session_save(s.a, now = time.tick_now())
			t := time.tick_now()
			app_close(s.a, sr_slot(s.a, d))
			ms := time.duration_milliseconds(time.tick_since(t))
			sr_chk(save_runs_gone() == 1 && ms < 500 && so_disk(p) == body, fmt.tprintf("the tab closes in %.0f ms with a worker that nothing ends (%s)", ms, "read in blocks" if large else "in memory"))
			save_stuck_pipe = nil
			save_unstick_off = false
			for t := time.tick_now(); save_run_work() && sr_young(t); {
				sr_frame(s)
				time.sleep(time.Millisecond)
			}
			sr_chk(save_runs_gone() == 0 && so_disk(p) == body && sr_litter(s.dir) == "", "...and when it ends, everything goes")
			sr_end(s)
		}
	}

	// Two closes, another program and Cancel in one save: one end each (finding 5).
	@(private = "file")
	sr_mix_part :: proc() {
		fmt.println("-- 4c. Ctrl+W, the X, another program, Cancel --")
		for order in ([]string{"WX", "XW", "W", "X"}) {
			for end in ([]string{"lands", "the row's Cancel", "the question's Cancel", "Save over it", "typed since"}) {
				s := sr_begin("mix")
				defer sr_end(s)
				p := strings.clone(so_join(s.dir, "a.txt"))
				so_write(p, "old\n")
				d := so_open(s.a, p, "one")
				gen := d.gen
				sr_hold(s, d, p)
				for c in order {if c == 'W' {request_close_tab(s.a, sr_slot(s.a, d), s.w)} else {sr_x(s)}}
				if end == "typed since" {so_type(d, "two")}
				if strings.contains(end, "question") || end == "Save over it" {sr_outside(p, "theirs\n")}
				if end == "the row's Cancel" {save_run_cancel(s.a, d)}
				sr_gate_open()
				for t := time.tick_now(); save_run_work() && sr_young(t); {
					sr_frames(s, 1)
					time.sleep(time.Millisecond)
				}
				if so_kind(s.a) == .Save_Changed {
					so_answer(s.a, .Other if end == "Save over it" else .Cancel, s.w)
					for t := time.tick_now(); save_run_work() && sr_young(t); {
						sr_frames(s, 1)
						time.sleep(time.Millisecond)
					}
				}
				sr_frames(s)
				tab := false
				for x in s.a.docs {if x != nil && x.gen == gen {tab = true}}
				goes := s.w.should_close
				w, x := strings.contains(order, "W"), strings.contains(order, "X")
				ok: bool
				switch end {
				case "lands", "Save over it":
					ok = goes == x && tab == !w && so_disk(p) == "old\none" && !question_active(s.a)
				case "the row's Cancel":
					ok = !goes && tab && !s.a.closing && so_disk(p) == "old\n" && !question_active(s.a)
				case "the question's Cancel":
					ok = !goes && tab && !s.a.closing && so_disk(p) == "theirs\n" && !question_active(s.a)
				case "typed since":
					ok = goes == x && tab && so_disk(p) == "old\none" && (so_kind(s.a) == .Close_Tab) == !x if w || x else true
				}
				sr_chk(ok, fmt.tprintf("%-2s, then %s: the window %s, the tab %s", order, end, "goes" if goes else "stays", "stays" if tab else "closes"))
			}
		}
	}

	// The rows for bugs that the review planted and this mode did not see, and a disk that says
	// no in the middle and yes at the end (findings 4 and 6).
	@(private = "file")
	sr_review_part :: proc() {
		fmt.println("-- 5b. what the review planted --")
		{
			s := sr_begin("same-length")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			sr_outside(p, "new\n")
			sr_land(s)
			sr_chk(so_disk(p) == "new\n" && so_kind(s.a) == .Save_Changed, "another program writes the same number of bytes: it is seen")
		}
		{
			s := sr_begin("enc-then-undo")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "\xFF\xFEo\x00l\x00d\x00")
			d := so_open(s.a, p, "x")
			sr_hold(s, d, p)
			doc_set_encoding(d, .UTF8)
			sr_land(s)
			so_type(d, "k")
			doc_undo(d)
			sr_chk(d.modified && d.enc == .UTF8, "another encoding chosen meanwhile, a key and its undo: still unsaved")
		}
		{
			was := doc_source_threshold
			doc_source_threshold = 1 << 20
			defer doc_source_threshold = was
			s := sr_begin("other-tab")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "big.log"))
			body := sr_big(6)
			so_write(p, body)
			a := app_active(s.a)
			so_type(a, "short text of the first tab")
			sr_hold(s, a, p)
			b := so_open(s.a, p)
			plat.file_source_pin_hook = proc(fs: ^plat.File_Source, off: int) {time.sleep(30 * time.Millisecond)}
			defer plat.file_source_pin_hook = nil
			so_type(b, "typed in the second tab")
			sr_land(s)
			for _ in 0 ..< 400 {
				doc_pin_poll(b)
				if doc_fault_pending(b) {doc_recover_from_fault(b)}
				time.sleep(time.Millisecond)
			}
			t := so_text(b)
			sr_chk(!b.src_damaged && !base.pt_faulted(&b.pt) && t == strings.concatenate({body, "typed in the second tab"}, context.temp_allocator), "the file is opened and edited in another tab while a Save as onto it runs: that tab keeps all of its text")
		}
		{
			s := sr_begin("flush-fault")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p, "one")
			sr_hold(s, d, p)
			plat.atomic_flush_fault = 112
			sr_land(s)
			plat.atomic_flush_fault = 0
			sr_chk(so_disk(p) == "old\n" && d.modified && strings.contains(s.a.notice, "disk is full") && sr_litter(s.dir) == "", "the last flush says no: the old file, and the reason")
			plat.atomic_flush_of, plat.atomic_flush_elsewhere, plat.atomic_flush_here = p, 0, 0
			defer plat.atomic_flush_of = ""
			save_request(s.a, d, p, s.w)
			sr_land(s)
			sr_chk(so_disk(p) == "old\none" && plat.atomic_flush_elsewhere == 1 && plat.atomic_flush_here == 0, fmt.tprintf("the flush, which can take as long as the write, is the worker's (%d there, %d on this thread)", plat.atomic_flush_elsewhere, plat.atomic_flush_here))
		}
		for code in ([]u32{1117, 112, 1}) {
			s := sr_begin("push-fault")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.txt"))
			so_write(p, "old\n")
			d := so_open(s.a, p)
			so_type(d, sr_big(9))
			want := strings.clone(so_text(d))
			plat.atomic_push_fault = code
			save_request(s.a, d, p, s.w)
			sr_land(s)
			plat.atomic_push_fault = 0
			if code == 1 {
				sr_chk(so_disk(p) == want && !d.modified, "a disk that knows no flush: it lands")
			} else {
				sr_chk(so_disk(p) == "old\n" && d.modified && s.a.notice_id == .Save_Failed && sr_litter(s.dir) == "", fmt.tprintf("a flush in the middle says no (%d), and the last one yes: a failed write, %q", code, s.a.notice))
			}
		}
	}

	// The note about a new file, and the start that finds it.
	@(private = "file")
	sr_note_part :: proc() {
		fmt.println("-- 4d. a new file that nobody took away --")
		root, _ := session_root()
		dir := strings.clone(so_join(root, UNFINISHED_DIR))
		notes :: proc(dir: string) -> int {
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			return len(names)
		}
		s := sr_begin("note")
		defer sr_end(s)
		p := strings.clone(so_join(s.dir, "a.txt"))
		so_write(p, "old\n")
		d := so_open(s.a, p, "one")
		save_notes_sweep() // what an earlier run left that was killed
		none := notes(dir)
		sr_hold(s, d, p)
		one := notes(dir)
		save_notes_sweep()
		mine := notes(dir)
		sr_land(s)
		sr_chk(none == 0 && one == 1 && mine == 1 && notes(dir) == 0 && so_disk(p) == "old\none", fmt.tprintf("a save that runs has a note; a start leaves it alone while the process lives; the landing takes it away (%d %d %d %d)", none, one, mine, notes(dir)))
		// While Windows puts it in place it is a whole text with a name of ours, and a process
		// that ends there leaves it. A start may not take it for half a file.
		@(static)
		during: int
		during = -1
		so_type(d, "two")
		sr_hold(s, d, p)
		plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {
			root, _ := session_root()
			names, _ := plat.dir_entries(so_join(root, UNFINISHED_DIR), context.temp_allocator)
			during = len(names)
			return 0
		}
		sr_land(s)
		plat.atomic_commit_fault = nil
		sr_chk(during == 0 && so_disk(p) == "old\nonetwo", "the note goes before the new file is put in place")
		// A process that is gone, its new file still there.
		half, other := strings.clone(so_join(s.dir, "b.txt.newtpad~")), strings.clone(so_join(s.dir, "c.txt.newtpad~"))
		so_write(half, "hal")
		so_write(other, "somebody's")
		st := plat.file_stamp_id(half)
		note :: proc(dir, name, file: string, st: plat.File_Stamp) {
			so_write(so_join(dir, name), fmt.tprintf("newtpad-unfinished 1\n%d %d\n%s", st.vol, transmute(u128)st.id, file))
		}
		note(dir, "4294967200-1", half, st)
		note(dir, "4294967200-2", other, st) // another file has the name now
		note(dir, "4294967200-3", so_join(s.dir, "nothing.txt.newtpad~"), st)
		note(dir, "4294967200-4", p, plat.file_stamp_id(p)) // no name of ours
		save_notes_sweep()
		sr_chk(so_disk(half) == "<missing>" && so_disk(other) == "somebody's" && so_disk(p) == "old\nonetwo", "the next start deletes that very file and no other")
		sr_chk(notes(dir) == 1, "...and the notes that are answered")
		plat.file_delete(so_join(dir, "4294967200-4"))
		plat.file_delete(other)
		// A real process without the mark, ended in the middle.
		found := 0
		for k in 0 ..< 4 {
			go := strings.clone(so_join(s.dir, "go"))
			plat.file_delete(go)
			big := strings.clone(so_join(s.dir, "big.txt"))
			body := sr_big(20)
			so_write(big, body)
			plat.process_kill_for_test(plat.exe_path(), {"saveruntest", "child", big, go, "slow"}, go, 250 + 60 * k)
			if sr_litter(s.dir) != "" {found += 1}
			save_notes_sweep()
			sr_chk(so_disk(big) == body && sr_litter(s.dir) == "" && notes(dir) == 0, fmt.tprintf("a process without the mark ends in a write: the next start takes the half file away (%v %q %d)", so_disk(big) == body, sr_litter(s.dir), notes(dir)))
		}
		sr_chk(found == 4, "...which was there")
	}

	// Typing goes on in a table's cell while a save runs, and the cell is open when it lands.
	@(private = "file")
	sr_cell_part :: proc() {
		fmt.println("-- 13b. a table cell that is open when a save lands --")
		cell :: proc(s: Sr, d: ^Document, at: int, text: string) -> bool {
			d.table, d.table_delim = true, ','
			d.cursor, d.anchor = at, at
			for r in text {table_char(s.a, d, r, 20)}
			return d.table_editing
		}
		has :: proc(d: ^Document, text: string) -> bool {
			t := doc_debug_string(d)
			defer delete(t)
			return strings.contains(t, text)
		}
		{
			s := sr_begin("cell-close")
			defer sr_end(s)
			p := strings.clone(so_join(s.dir, "a.csv"))
			so_write(p, "h,i\na,b\nc,d\n")
			d := so_open(s.a, p, "e,f\n")
			gen := d.gen
			sr_chk(sr_hold(s, d, p), "a save runs")
			request_close_tab(s.a, sr_slot(s.a, d), s.w)
			sr_chk(cell(s, d, 6, "LATE"), "the tab is asked to close, and a cell is typed in")
			sr_land(s)
			here := false
			for x in s.a.docs {if x != nil && x.gen == gen {here = true}}
			sr_chk(here && so_disk(p) == "h,i\na,b\nc,d\ne,f\n" && has(d, "a,LATE") && so_kind(s.a) == .Close_Tab, "the save lands: the tab stays with the cell's text, and it asks")
		}
		{
			// Save as of a large file that nobody changed: the tab reads the new file after it.
			s := sr_begin("cell-as")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "a.csv")), strings.clone(so_join(s.dir, "b.csv"))
			big := sr_big(17, "a,b\n")
			so_write(p, big)
			d := so_open(s.a, p)
			sr_chk(d.fsrc != nil && sr_hold(s, d, q), "Save as of a large table that nobody changed runs")
			sr_chk(cell(s, d, 6, "LATE"), "a cell is typed in")
			sr_land(s)
			sr_chk(so_disk(q) == big && d.path == q && d.modified && has(d, "a,LATE"), "the save lands: the new file is right, and the cell's text is in the tab, not saved")
		}
		{
			// Save as onto a large file that another tab has open, with a cell open there.
			s := sr_begin("cell-other")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "a.csv")), strings.clone(so_join(s.dir, "b.csv"))
			so_write(p, "x,y\n1,2\n")
			so_write(q, sr_big(17, "a,b\n"))
			o := so_open(s.a, q)
			gen := o.gen
			d := so_open(s.a, p, "3,4\n")
			sr_chk(sr_hold(s, d, q), "Save as onto the file of another tab runs")
			sr_chk(cell(s, o, 6, "LATE"), "a cell is typed in, in that tab")
			sr_land(s)
			kept := false
			for x in s.a.docs {if x != nil && x.gen == gen && x.modified && has(x, "a,LATE") {kept = true}}
			sr_chk(kept, fmt.tprintf("the save lands or is refused (%q), and the other tab keeps the cell's text, not saved", s.a.notice))
		}
	}

	@(private = "file")
	sr_unread_part :: proc() {
		when intrinsics.type_has_field(Document, "later") {
			fmt.println("-- 12. a tab whose file is not read yet --")
			s := sr_begin("unread")
			defer sr_end(s)
			p, q := strings.clone(so_join(s.dir, "a.txt")), strings.clone(so_join(s.dir, "b.txt"))
			so_write(p, "all of the text\n")
			d := app_active(s.a)
			d.path, d.path_owned = strings.clone(p), true
			d.disk_stamp = plat.file_stamp_id(p)
			job: type_of(d.later^)
			d.later = &job
			sr_chk(save_request(s.a, d, p, s.w) == .Failed && save_request(s.a, d, q, s.w) == .Failed && !save_run_work(), "Save and Save as: not yet")
			sr_chk(strings.contains(s.a.notice, "still reading"), fmt.tprintf("...with a note: %q", s.a.notice))
			sr_chk(doc_save_to(d, p, plat.save_target(p)).err != .None, "the save on the main thread: refused")
			_, ran := save_run_start(s.a, d, p, plat.save_target(p), s.w, true, {}, .No, .None, false, false)
			sr_chk(!ran && !backup_run_goes(d, so_join(s.dir, "0.txt")), "the worker: refused")
			there, _ := plat.path_exists(q)
			sr_chk(so_disk(p) == "all of the text\n" && !there && sr_litter(s.dir) == "", "...and the file has all of its text")
			d.later = nil
		} else {
			fmt.println("  (no tab waits for its file in this build: Document has no field `later`)")
		}
	}

	// --- 11. everything at once ------------------------------------------------------------------------------

	// Three tabs over three files, real workers, and every event of the table in any order. A
	// file may hold what another program wrote, or a text that a tab had when a save of it
	// began; a tab that says "saved" has the text of its file; and at the end nothing is
	// left over.
	@(private = "file")
	sr_random :: proc(runs: int, seed0: u64) {
		fmt.printfln("-- 11. at random: %d runs from seed %d --", runs, seed0)
		g_save_wait_ms = 1
		plat.atomic_flush_skip = true
		defer plat.atomic_flush_skip = false
		landed := 0
		for run in 0 ..< runs {
			seed := seed0 + u64(run)
			rnd := seed * 0x9E3779B97F4A7C15 + 1
			next :: proc(r: ^u64, n: int) -> int {
				r^ ~= r^ << 13
				r^ ~= r^ >> 7
				r^ ~= r^ << 17
				return int(r^ % u64(n))
			}
			s := sr_begin("random")
			was := doc_source_threshold
			if next(&rnd, 2) == 0 {doc_source_threshold = 64 << 10}
			paths: [3]string
			allowed: [3]map[string]bool
			for i in 0 ..< 3 {
				paths[i] = strings.clone(so_join(s.dir, fmt.tprintf("f%d.txt", i)))
				body := strings.repeat(fmt.tprintf("file %d of the run\n", i), 1 + next(&rnd, 12_000))
				so_write(paths[i], body)
				allowed[i][strings.clone(body)] = true
				so_open(s.a, paths[i])
			}
			save_slow_ms_per_mb = next(&rnd, 4)
			backup_beside_min = 1 if next(&rnd, 2) == 0 else BACKUP_BESIDE_MIN
			why := ""
			steps: [dynamic]string
			step: for k in 0 ..< 40 {
				i := next(&rnd, 3)
				d: ^Document
				for x in s.a.docs {if x != nil && x.path == paths[i] {d = x}}
				if d == nil {d = so_open(s.a, paths[i])}
				if d == nil {continue}
				what := next(&rnd, 12)
				append(&steps, fmt.aprintf("%d:%d", what, i))
				switch what {
				case 0, 1, 2:
					at := next(&rnd, d.pt.length + 1)
					d.cursor, d.anchor = at, min(at + next(&rnd, 30), d.pt.length)
					if edit_may_begin(s.a, d) {doc_insert_text(d, transmute([]u8)fmt.tprintf("<%d>", k))}
				case 3, 4, 5:
					t := strings.clone(so_text(d))
					allowed[i][t] = true
					save_request(s.a, d, d.path, s.w)
				case 6:
					doc_undo(d)
				case 7:
					save_run_cancel(s.a, d)
				case 8:
					if next(&rnd, 3) == 0 {
						body := fmt.aprintf("another program, step %d\n", k)
						sr_outside(paths[i], body)
						allowed[i][body] = true
					}
				case 9:
					if d.fsrc != nil {doc_pin_poll(d)}
					save_write_fault = 112 if next(&rnd, 4) == 0 else 0
				case 10:
					session_save(s.a, now = time.tick_now() if next(&rnd, 4) > 0 else {})
				case 11:
					time.sleep(time.Duration(next(&rnd, 3000)) * time.Microsecond)
				}
				if save_run_frame(s.a, s.w) {landed += 1}
				// A save that follows another one writes the text of its own start.
				for x, n in paths {
					for y in s.a.docs {if y != nil && y.path == x && !doc_fault_pending(y) {allowed[n][strings.clone(so_text(y))] = true}}
				}
				if question_active(s.a) {
					so_answer(s.a, .Cancel if next(&rnd, 2) == 0 else .Other, s.w)
				}
				for x, n in paths {if so_disk(x) not_in allowed[n] {
					why = fmt.aprintf("step %d: file %d holds a text that nobody saved (%d bytes)", k, n, len(so_disk(x)))
					break step
				}}
				for y in s.a.docs {
					if y == nil || y.modified || y.path == "" || y.disk_changed || y.recovered {continue}
					if _, changed := watch_poll(y.path, watch_stamp_of(y)); changed {continue} // not known yet
					if so_disk(y.path) != so_text(y) {
						why = fmt.aprintf("step %d: %s says saved, and its file has another text", k, y.path)
						break step
					}
				}
				for y in s.a.docs {
					if y == nil || !y.backup_good || y.backup_rev != y.revision || !doc_unsaved(y) || sr_backup_file(y) == so_text(y) {continue}
					if base.pt_faulted(&y.pt) {continue} // its original went before it was copied: the backup is the better one
					why = fmt.aprintf("step %d: the backup of %s is another text than it says (number %d, %q..., %d bytes, the tab %d)", k, filepath.base(y.path), y.backup_slot - 1, sr_backup_file(y)[:min(20, len(sr_backup_file(y)))], len(sr_backup_file(y)), len(so_text(y)))
					break step
				}
				s.a.edits_dropped = false
			}
			save_write_fault = 0
			sr_land(s)
			for x in s.a.docs {if x != nil && x.fsrc != nil {doc_pin_poll(x)}}
			if why == "" && sr_litter(s.dir) != "" {why = fmt.aprintf("left in the folder: %s", sr_litter(s.dir))}
			if why != "" {
				sr_chk(false, fmt.tprintf("seed %d: %s; steps %s", seed, why, strings.join(steps[:], " ", context.temp_allocator)))
			}
			save_slow_ms_per_mb = 0
			backup_beside_min = BACKUP_BESIDE_MIN
			sr_end(s)
			doc_source_threshold = was
			if why != "" {break}
		}
		sr_chk(sr_bad > 0 || landed > runs, fmt.tprintf("%d saves ended in a frame of their own", landed))
	}

	// --- the process ends --------------------------------------------------------------------------------------

	// `saveruntest kills <count> <megabytes>`: the file is the old one or the new one, whole,
	// and nothing half is beside it.
	@(private = "file")
	sr_kills :: proc(args: []string) -> int {
		count := strconv.parse_int(args[0]) or_else 100 if len(args) > 0 else 100
		mb := strconv.parse_int(args[1]) or_else 40 if len(args) > 1 else 40
		dir := strings.clone(so_dir("kills")) // the rounds give their memory back
		p, go := strings.clone(so_join(dir, "a.txt")), strings.clone(so_join(dir, "go"))
		before := sr_big(mb)
		after := strings.concatenate({before, "THE NEW END"})
		seen: map[string]int
		seed := u64(time.now()._nsec)
		run_ms := 0
		for k in 0 ..= count {
			so_write(p, before)
			plat.file_delete(go)
			seed = seed * 6364136223846793005 + 1442695040888963407
			ms := int((seed >> 33) % u64(max(run_ms, 1)))
			took, ended := plat.process_kill_for_test(plat.exe_path(), {"saveruntest", "child", p, go}, go, -1 if k == 0 else ms)
			if k == 0 {run_ms = took + took / 10}
			got := so_disk(p)
			what := "the old file" if got == before else ("the new file" if got == after else "A MIX")
			// Between the moment when the new file loses its mark and the one when it has the old
			// one's name, a few milliseconds, it is a whole file with a name of its own.
			litter := sr_litter(dir)
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			for n in names {
				if !strings.contains(n, "newtpad~") {continue}
				if got == before && so_disk(so_join(dir, n)) == after {
					litter = ""
					seen["the old file, and beside it the whole new one"] += 1
				}
				plat.file_delete(so_join(dir, n))
			}
			if what == "A MIX" || litter != "" || k == 0 && what != "the new file" {
				sr_chk(false, fmt.tprintf("ended after %d ms (%v): %s, beside it %q", ms, ended, what, litter))
			}
			if k > 0 && ended {seen[what] += 1}
			free_all(context.temp_allocator)
		}
		fmt.printfln("  %d ends of a save of %d MB that takes about %d ms:", count, mb, run_ms)
		for k, v in seen {fmt.printfln("    %4d  %s", v, k)}
		sr_chk(seen["the old file"] > count / 4, "enough of them fell into the write")
		return sr_bad
	}

	save_run_child :: proc(args: []string) {
		g_save_wait_ms = 1
		if len(args) > 2 && args[2] == "slow" {plat.atomic_vanish_off, save_slow_ms_per_mb = true, 60}
		s := Sr{a = new(App), w = new(plat.Window)}
		d := so_open(s.a, args[0], "THE NEW END")
		if d == nil {os.exit(3)}
		so_write(args[1], "1")
		save_request(s.a, d, args[0], s.w)
		sr_land(s)
		os.exit(0)
	}

	// `saveruntest time <file> [old]`: how long the main thread stands still, and the whole
	// save. `old`: the save on the main thread.
	save_run_time :: proc(args: []string) -> int {
		g_save_wait_ms = SAVE_WAIT_MS
		s := Sr{a = new(App), w = new(plat.Window)}
		p := args[0]
		d := so_open(s.a, p, "x")
		if d == nil {return 1}
		if len(args) > 1 && args[1] == "old" {g_save_wait_ms = 0}
		@(static)
		at: [4]time.Tick
		save_land_hook = proc(step: int) {at[step] = time.tick_now()}
		save_commit_hook = proc(path: string) {at[2] = time.tick_now()}
		for round in 0 ..< 3 {
			so_type(d, "y")
			t := time.tick_now()
			r := save_request(s.a, d, p, s.w)
			first := time.duration_milliseconds(time.tick_since(t))
			worst := 0.0
			for save_run_any() {
				time.sleep(2 * time.Millisecond)
				at = {}
				f := time.tick_now()
				sr_frame(s)
				worst = max(worst, time.duration_milliseconds(time.tick_since(f)))
			}
			fmt.printfln("  %s, %d MB, round %d: %v after %.0f ms, longest frame %.1f ms, whole save %.0f ms, clean %v; the landing: checks %.1f, replace %.1f, marks %.1f ms", filepath.base(p), d.pt.length >> 20, round, r, first, worst, time.duration_milliseconds(time.tick_since(t)), !d.modified, time.duration_milliseconds(time.tick_diff(at[0], at[1])), time.duration_milliseconds(time.tick_diff(at[1], at[2])), worst - time.duration_milliseconds(time.tick_diff(at[0], at[2])))
		}
		return 0
	}
}
