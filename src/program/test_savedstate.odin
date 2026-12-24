#+build-project-name !product
// Layer: program -- `savedstatetest`: a tab is
// marked clean only when its text is the text Newtpad last read from or wrote to
// its file, undo never removes lines another program appended, and a tab whose
// file is gone counts as unsaved.
//
// THE TRUTH IS THE FILE. Every claim about `modified` is checked against bytes:
// the buffer, encoded the way a save would write it, against what is on disk.
// The numbers behind the flag (Document.state_id, saved_id) are never read,
// except by the one oracle that says a number names one text for ever.
//
// Row 7 is the heart: random sequences over the real document code (typing,
// paste, Replace All, column edits, undo, redo, history jumps, saves, encodings,
// another program appending, rewriting, deleting, moving away and back, and the
// tab written down and built again by an exit, a crash or a tear-off), with the
// check after every step. More truths are checked there: a file that holds bytes
// Newtpad never read or wrote is said to have changed; Ctrl+S never goes over such
// bytes without a question; and another program never takes the redo list, nor the
// last copy of a deleted file, nor turns a large file that it did not touch into gaps
// (ss_watch, ss_judge). A run that fails prints its seed and its last steps.
// A second random test does the same one level up, through session_save, a kill, a
// crash journal, a clean exit and a restart.
//
// The random rows have modes of their own (savedtruthtest, savedtruthmoretest,
// savedapptest), so that they can run beside each other and beside the rest.
//
// NEWTPAD_SS_SEED=t<seed> (row 7) or a<seed> (row 11) runs that one alone, every
// step printed, in any of the modes; t<seed>+<count> runs that many from there: a
// wider search than a sweep has time for.
package main

import "core:fmt"
import "core:hash"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ss_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ss_scratch: string // this run's own folder, on the heap
	@(private = "file")
	ss_t: plat.Text // faces only: the column edits and the tail pin measure with it

	@(private = "file")
	ss_path :: proc(name: string) -> string {return fmt.tprintf("%s\\%s", ss_scratch, name)}

	@(private = "file")
	ss_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}

	// Another program's writes: in place (same file ID), or appended.
	@(private = "file")
	ss_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}
	@(private = "file")
	ss_append :: proc(p, s: string) {
		f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
		os.write(f, transmute([]u8)s)
		os.close(f)
	}

	@(private = "file")
	ss_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// The buffer as doc_save_err would write it.
	@(private = "file")
	ss_encoded :: proc(d: ^Document) -> string {
		text := base.pt_collect(&d.pt, context.temp_allocator)
		bom: [3]u8
		n := base.encoding_bom(bom[:], d.enc, d.had_bom)
		body := text if d.enc == .UTF8 else base.encode_body_from_utf8(text, d.enc, context.temp_allocator)
		odd := [1]u8{d.odd_byte}
		tail := string(odd[:]) if d.odd && (d.enc == .UTF16LE || d.enc == .UTF16BE) else ""
		return strings.concatenate({string(bom[:n]), string(body), tail}, context.temp_allocator)
	}

	// The line index, and a file source's hash pass, finished: a growth waits for
	// the second, and row numbers for the first.
	@(private = "file")
	ss_index :: proc(d: ^Document) {
		if d.idx.th == nil {doc_index_start(d)}
		for !doc_index_done(d) && !doc_index_faulted(d) {thread.yield()}
		for doc_hashes_pending(d) {thread.yield()}
	}

	@(private = "file")
	ss_open :: proc(name, body: string) -> (^Document, string) {
		p := ss_path(name)
		ss_write(p, body)
		d := new(Document)
		if !doc_open_into(d, p) {fmt.printfln("  (could not open %q)", p)}
		ss_index(d)
		return d, p
	}

	@(private = "file")
	ss_close :: proc(d: ^Document) {
		p := strings.clone(d.path, context.temp_allocator)
		doc_close(d)
		free(d)
		if p != "" {os.remove(p)}
	}

	// The frame loop's tail for one document: a refused read, then the pin.
	@(private = "file")
	ss_frame :: proc(d: ^Document) {
		if doc_fault_pending(d) {doc_recover_from_fault(d)}
		doc_pin_poll(d)
	}

	// The watcher's poll of `d`'s file, and the frame loop's merge of its report.
	// `dirty`: the frame loop then saves the session again.
	@(private = "file")
	ss_poll :: proc(d: ^Document) -> (reported, dirty: bool) {
		now, changed := watch_poll(d.path, watch_stamp_of(d))
		if !changed {return}
		return true, doc_take_disk_report(d, now, &ss_t)
	}

	// The same for the random rows, with what must hold after any report:
	//   - the redo list is still there: it can hold text that the user typed;
	//   - the text of a deleted file, once its tab was the last copy, is not replaced;
	//   - a file that holds exactly the tab's text makes the tab clean. Not one that has
	//     a "?" for a letter its encoding does not know: that is another text.
	// Not for a large file whose text is still in the file itself: that text goes with it.
	// `seen` is the file's bytes as the tab last read or wrote them (heap).
	@(private = "file")
	Ss_Watch :: struct {
		reported, reloaded, absorbed: bool,
		why:                          string,
	}
	@(private = "file")
	ss_watch :: proc(d: ^Document, p: string, seen: ^string) -> (w: Ss_Watch) {
		here := d.fsrc == nil || plat.file_source_pinned(d.fsrc)
		redo, gone, reloads, appended := len(d.redo), d.disk_gone, doc_reload_count, d.appended
		text := ss_text(d) if here else ""
		w.reported, _ = ss_poll(d)
		w.reloaded = doc_reload_count != reloads
		w.absorbed = !w.reloaded && d.appended != appended
		here = here && (d.fsrc == nil || plat.file_source_pinned(d.fsrc) || w.reloaded)
		if !here || !w.reported {
			if w.reloaded || w.absorbed {ss_keep(seen, ss_disk(p))}
			return
		}
		file := ss_disk(p)
		equal := file != "<missing>" && ss_encoded(d) == file && base.encode_lossy_count(transmute([]u8)ss_text(d), d.enc) == 0
		if w.reloaded || w.absorbed || (equal && !d.disk_changed) {ss_keep(seen, file)}
		switch {
		case redo > 0 && len(d.redo) == 0:
			w.why = fmt.tprintf("another program's change took the redo list (%d)", redo)
		case gone && text != "" && !d.disk_gone && !w.absorbed && ss_text(d) != text:
			w.why = fmt.tprintf("the last copy of a deleted file was replaced: %q", text)
		case equal && doc_unsaved(d):
			w.why = "the file holds exactly the tab's text, and the tab is unsaved"
		}
		return
	}

	@(private = "file")
	ss_keep :: proc(to: ^string, s: string) {
		delete(to^)
		to^ = strings.clone(s)
	}

	@(private = "file")
	ss_type :: proc(d: ^Document, s: string) {for r in s {doc_insert_rune(d, r)}}

	@(private = "file")
	ss_paste_at :: proc(d: ^Document, at: int, s: string) {
		d.cursor, d.anchor = at, at
		doc_insert_text(d, transmute([]u8)s, .Paste)
	}

	@(private = "file")
	ss_replace_all_text :: proc(d: ^Document, s: string) {
		d.anchor, d.cursor = 0, d.pt.length
		doc_insert_text(d, transmute([]u8)s, .Paste)
	}

	// One state: its text, its mark, and the mark against the file's bytes.
	@(private = "file")
	ss_state :: proc(bad: ^int, d: ^Document, text: string, modified: bool, label: string) {
		got := ss_text(d)
		equal := ss_encoded(d) == ss_disk(d.path)
		ok := got == text && d.modified == modified && (d.modified || equal)
		ss_chk(bad, ok, fmt.tprintf("%s: text %q, modified %v, the file holds it %v (want %q, modified %v)", label, got, d.modified, equal, text, modified))
	}

	// Everything that names a place in the text, against a document freshly made
	// from the same text: the line count, the number of every line (or of `most`
	// offsets spread over a long text) with `exact`, the bookmarks, the caret.
	@(private = "file")
	ss_same_as_fresh :: proc(bad: ^int, d: ^Document, label: string, most := 400) {
		text := ss_text(d)
		f := new(Document)
		doc_from_content_into(f, slice.clone(transmute([]u8)text), "", .UTF8)
		ss_index(f)
		defer {doc_close(f);free(f)}
		n, fn := doc_line_count(d), doc_line_count(f)
		wrong, blank, asked := 0, 0, 0
		step := max(1, len(text) / most)
		for off := 0; off <= len(text); off += step {
			a, ae := doc_line_no_at(d, off)
			b, be := doc_line_no_at(f, off)
			asked += 1
			if !ae || !be {blank += 1} else if a != b {wrong += 1}
		}
		marks := true
		prev := -1
		for b in d.bookmarks {
			if b <= prev || b > len(text) || (b > 0 && text[b - 1] != '\n') {marks = false}
			prev = b
		}
		caret := d.cursor >= 0 && d.cursor <= len(text) && d.anchor >= 0 && d.anchor <= len(text)
		ss_chk(bad, n == fn && wrong == 0 && blank == 0 && marks && caret, fmt.tprintf("%s: %d lines (a fresh open says %d); of %d row numbers %d wrong, %d unknown; bookmarks are line starts %v (%v); caret inside %v", label, n, fn, asked, wrong, blank, marks, d.bookmarks[:], caret))
	}

	Saved_Part :: enum {
		Rows, // savedstatetest: everything but the random runs
		Truth, // savedtruthtest: row 7, the first part of its runs
		Truth_More, // savedtruthmoretest: the other part
		App, // savedapptest: row 11
	}

	saved_state_test :: proc(part: Saved_Part) -> int {
		bad := 0
		ss_scratch = fmt.aprintf("%s\\newtpad-savedstate-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(ss_scratch)
		defer os.remove_all(ss_scratch)
		saved_env := os.get_env("NEWTPAD_SESSION_DIR", context.allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", saved_env)
		if !plat.text_load_faces(&ss_t) {
			fmt.println("  FAIL no fonts: cannot lay out a column")
			return 1
		}
		if s := os.get_env("NEWTPAD_SS_SEED", context.temp_allocator); s != "" {
			plat.atomic_flush_skip = true
			defer plat.atomic_flush_skip = false
			plus := strings.index_byte(s, '+')
			seed, _ := strconv.parse_u64(s[1:plus] if plus > 0 else s[1:])
			count := 1
			if plus > 0 {count, _ = strconv.parse_int(s[plus + 1:])}
			app := s[0] == 'a' // `s` is temp memory, and the runs free that
			for i in 0 ..< count {
				if app {ss_app_run(&bad, seed + u64(i), count == 1)} else {ss_truth_one(&bad, seed + u64(i), count == 1)}
			}
			fmt.printfln("  %d run(s) from seed %d, %d failure(s)", count, seed, bad)
			return bad
		}
		switch part {
		case .Truth:
			ss_truth_part(&bad, 0)
			return bad
		case .Truth_More:
			ss_truth_part(&bad, 1)
			return bad
		case .App:
			ss_app_part(&bad)
			return bad
		case .Rows:
		}
		ss_undo_part(&bad)
		ss_run_part(&bad)
		ss_encoding_part(&bad)
		ss_lossy_part(&bad)
		ss_disk_part(&bad)
		ss_long_part(&bad)
		ss_restored_part(&bad)
		ss_absorb_part(&bad)
		ss_absorb_views_part(&bad)
		ss_absorb_crash_part(&bad)
		ss_gone_part(&bad)
		ss_sweep_part(&bad)
		ss_mark_part(&bad)
		ss_damage_part(&bad)
		ss_jump_part(&bad)
		ss_large_part(&bad)
		ss_large_same_part(&bad)
		ss_remade_part(&bad)
		ss_away_part(&bad)
		ss_watcher_part(&bad)
		ss_counts_part(&bad)
		ss_first_edit_part(&bad)
		ss_first_edit_more_part(&bad)
		ss_run_crash_part(&bad)
		return bad
	}

	// --- 1, 2: undo, redo and history jumps around a save -------------------------
	@(private = "file")
	ss_undo_part :: proc(bad: ^int) {
		fmt.println("-- 1: a save, then undo, redo and history jumps --")
		{
			d, _ := ss_open("r1a.txt", "alpha\nbeta\n")
			ss_replace_all_text(d, "NEW\n")
			ss_state(bad, d, "NEW\n", true, "1a replace all text")
			doc_save(d, d.path)
			ss_state(bad, d, "NEW\n", false, "1a saved")
			doc_undo(d)
			ss_state(bad, d, "alpha\nbeta\n", true, "1a undo after the save")
			ss_chk(bad, close_needs_prompt(d), "1a closing the tab asks")
			doc_redo(d)
			ss_state(bad, d, "NEW\n", false, "1a redo to the saved text")
			ss_close(d)
		}
		{
			d, _ := ss_open("r1b.txt", "0\n")
			for s in ([]string{"1\n", "2\n", "3\n", "4\n"}) {ss_paste_at(d, 0, s)}
			doc_history_goto(d, 2)
			doc_save(d, d.path)
			want := []string{"0\n", "1\n0\n", "2\n1\n0\n", "3\n2\n1\n0\n", "4\n3\n2\n1\n0\n"}
			for i in ([]int{0, 2, 4, 2, 3, 1, 2, 0, 4, 2}) {
				doc_history_goto(d, i)
				ss_state(bad, d, want[i], i != 2, fmt.tprintf("1b saved at state 2, jumped to %d", i))
			}
			ss_close(d)
		}
		fmt.println("-- 2: undo to the loaded text with no save --")
		{
			d, _ := ss_open("r2.txt", "loaded\n")
			ss_type(d, "abc")
			ss_paste_at(d, 0, "P")
			doc_backspace(d)
			doc_undo(d)
			doc_undo(d)
			ss_state(bad, d, "abcloaded\n", true, "2 one step before the loaded text")
			doc_undo(d)
			ss_state(bad, d, "loaded\n", false, "2 the loaded text")
			ss_chk(bad, !close_needs_prompt(d), "2 closing the tab asks nothing")
			ss_close(d)
		}
		{
			// An untitled tab: back to empty is nothing to keep.
			d := new(Document)
			doc_new_into(d)
			ss_type(d, "text")
			doc_undo(d)
			ss_chk(bad, !d.modified && d.pt.length == 0, fmt.tprintf("2 an untitled tab undone to empty is clean (modified %v)", d.modified))
			doc_redo(d)
			ss_chk(bad, d.modified && ss_text(d) == "text", "2 ...and its redo is unsaved again")
			doc_close(d)
			free(d)
		}
		fmt.println("-- 6: a new edit after an undo --")
		{
			d, _ := ss_open("r6a.txt", "L\n")
			ss_paste_at(d, 0, "A")
			doc_save(d, d.path)
			ss_paste_at(d, 0, "B")
			doc_undo(d)
			ss_paste_at(d, 0, "C") // the state B made is gone for good
			ss_state(bad, d, "CAL\n", true, "6 saved at A, B undone, C typed")
			doc_undo(d)
			ss_state(bad, d, "AL\n", false, "6 undo to the saved text")
			ss_close(d)
		}
		{
			// Saved at the state that is then lost: its number must never come back.
			d, _ := ss_open("r6b.txt", "L\n")
			ss_paste_at(d, 0, "A")
			ss_paste_at(d, 0, "B")
			doc_save(d, d.path)
			doc_undo(d)
			ss_paste_at(d, 0, "C")
			ss_state(bad, d, "CAL\n", true, "6 saved at B, B undone, C typed")
			for _ in 0 ..< 3 {doc_undo(d)}
			ss_state(bad, d, "L\n", true, "6 ...undone to the loaded text")
			for _ in 0 ..< 3 {doc_redo(d)}
			ss_state(bad, d, "CAL\n", true, "6 ...and redone")
			ss_close(d)
		}
	}

	// --- 3: a save in the middle of a run -----------------------------------------
	@(private = "file")
	ss_run_part :: proc(bad: ^int) {
		fmt.println("-- 3: a save ends the typing run and the column run --")
		{
			d, _ := ss_open("r3a.txt", "")
			ss_type(d, "abc")
			doc_save(d, d.path)
			ss_type(d, "def")
			doc_undo(d)
			ss_state(bad, d, "abc", false, "3 abc, save, def, one undo")
			doc_undo(d)
			ss_state(bad, d, "", true, "3 ...a second undo")
			ss_close(d)
		}
		{
			// Every typed character is a state of its own: a save may follow any.
			d, _ := ss_open("r3b.txt", "")
			ss_type(d, "a")
			one := d.state_id
			ss_type(d, "b")
			ss_chk(bad, d.state_id != one, fmt.tprintf("3 a character that continues the run is a new state (%d, %d)", one, d.state_id))
			ss_close(d)
		}
		{
			d, _ := ss_open("r3c.txt", "abcdef\nabcdef\nabcdef\n")
			block_set_from_points(d, &ss_t, 0, 1, 14, 1)
			p1 := block_replace(d, &ss_t, transmute([]u8)string("x"))
			one := d.state_id
			p2 := block_replace(d, &ss_t, transmute([]u8)string("y"))
			ss_chk(bad, p1 && p2 && d.state_id != one && doc_history_len(d) == 2, fmt.tprintf("3 a second press of a column run is a new state, one undo entry (%d, %d; %d states)", one, d.state_id, doc_history_len(d)))
			doc_save(d, d.path)
			block_replace(d, &ss_t, transmute([]u8)string("z"))
			ss_state(bad, d, "axyzbcdef\naxyzbcdef\naxyzbcdef\n", true, "3 a press after the save")
			doc_undo(d)
			ss_state(bad, d, "axybcdef\naxybcdef\naxybcdef\n", false, "3 ...undone: the saved text, not the text before the run")
			ss_close(d)
		}
	}

	// --- 4: the encoding and the BOM ----------------------------------------------
	@(private = "file")
	ss_encoding_part :: proc(bad: ^int) {
		fmt.println("-- 4: the encoding and the BOM are part of what the file holds --")
		{
			d, _ := ss_open("r4a.txt", "one\ntwo\n")
			doc_set_encoding(d, .CP1252)
			ss_type(d, "x")
			doc_undo(d)
			ss_state(bad, d, "one\ntwo\n", true, "4 encoding changed, then type and undo")
			doc_set_encoding(d, .UTF8)
			ss_type(d, "x")
			doc_undo(d)
			ss_state(bad, d, "one\ntwo\n", false, "4 ...changed back, then type and undo")
			ss_close(d)
		}
		{
			// Through UTF-16 and back it is the file again, with the mark that it has or has not.
			d, p := ss_open("r4b.txt", "one\ntwo\n")
			doc_set_encoding(d, .UTF16LE)
			doc_set_encoding(d, .UTF8)
			ss_type(d, "x")
			doc_undo(d)
			ss_state(bad, d, "one\ntwo\n", false, "4 UTF-16 and back: the file as it was")
			doc_save(d, d.path)
			ss_state(bad, d, "one\ntwo\n", false, "4 ...saved")
			ss_chk(bad, ss_disk(p) == "one\ntwo\n", "4 ...with no mark on disk")
			ss_type(d, "x")
			doc_undo(d)
			ss_state(bad, d, "one\ntwo\n", false, "4 ...type and undo")
			ss_close(d)
		}
		{
			d, _ := ss_open("r4c.txt", "one\n")
			ss_type(d, "x")
			doc_set_encoding(d, .UTF16BE)
			doc_save(d, d.path)
			ss_state(bad, d, "xone\n", false, "4 saved as UTF-16 BE")
			doc_undo(d)
			ss_state(bad, d, "one\n", true, "4 ...undone")
			doc_redo(d)
			ss_state(bad, d, "xone\n", false, "4 ...redone")
			ss_close(d)
		}
	}

	// "Save as UTF-8" on a clean tab whose encoding cannot hold its text, and the save
	// then fails: the tab is UTF-8 now, and the file is not.
	@(private = "file")
	ss_lossy_part :: proc(bad: ^int) {
		store := ss_store("r4l")
		sub := fmt.tprintf("%s\\sub", store)
		plat.dir_create(sub)
		p := fmt.tprintf("%s\\f.txt", sub)
		a, d := ss_app_open(p, "caf\xE9\n")
		w: plat.Window
		doc_insert_rune(d, '\u4E2D')
		doc_save(d, p) // as "Save as Windows-1252" does it: the file holds a "?"
		clean := !d.modified && d.enc == .CP1252
		// Refused at the last step: a folder that is gone is refused before the question.
		plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return 5}
		r := save_request(a, d, p, &w)
		ss_answer(a, .Primary, &w)
		plat.atomic_commit_fault = nil
		ss_chk(bad, clean && r == .Asked && d.enc == .UTF8 && d.modified, fmt.tprintf("4 a clean tab (%v), Save as UTF-8, the save fails: %v, unsaved %v", clean, d.enc, d.modified))
		question_drop_all(a)
		ss_quit(a)
	}

	// --- 4b: the file changed under the text --------------------------------------
	@(private = "file")
	ss_disk_part :: proc(bad: ^int) {
		fmt.println("-- 4b: while the file on disk is known to differ, an undo never makes the tab clean --")
		{
			d, p := ss_open("r4d.txt", "ours\n")
			ss_type(d, "x")
			ss_write(p, "another program's text\n")
			ss_poll(d)
			ss_chk(bad, d.disk_changed, "4b the watcher saw the rewrite")
			doc_undo(d)
			ss_state(bad, d, "ours\n", true, "4b rewritten under an edit, then undo")
			ss_close(d)
		}
		{
			// Away and back: a share that dropped for a moment, a rename and its undo.
			d, p := ss_open("r4e.txt", "ours\n")
			ss_type(d, "x")
			away := ss_path("r4e.away")
			os.rename(p, away)
			ss_poll(d)
			doc_undo(d)
			ss_chk(bad, d.disk_gone && d.modified, fmt.tprintf("4b the file is gone, then undo: unsaved (gone %v, modified %v)", d.disk_gone, d.modified))
			again, _ := ss_poll(d)
			ss_chk(bad, !again, "4b a file that is still gone is not reported again")
			reloads := doc_reload_count
			os.rename(away, p)
			_, dirty := ss_poll(d)
			ss_state(bad, d, "ours\n", false, "4b the same file is back: clean")
			ss_chk(bad, !d.disk_gone && !d.disk_changed && doc_reload_count == reloads && dirty, fmt.tprintf("4b ...with no reload (%d), and the session is saved again (%v)", doc_reload_count - reloads, dirty))
			doc_redo(d)
			ss_state(bad, d, "xours\n", true, "4b ...and the redo is still there")
			ss_close(d)
		}
		{
			// Away and back while clean: nothing to do, the history stays.
			d, p := ss_open("r4f.txt", "ours\n")
			ss_type(d, "x")
			doc_save(d, d.path)
			away := ss_path("r4f.away")
			os.rename(p, away)
			ss_poll(d)
			gone := doc_unsaved(d)
			os.rename(away, p)
			ss_poll(d)
			ss_chk(bad, gone && !doc_unsaved(d) && len(d.undo) == 1, fmt.tprintf("4b a clean tab whose file went and came back: unsaved while gone (%v), clean after (%v), undo kept (%d)", gone, !doc_unsaved(d), len(d.undo)))
			ss_close(d)
		}
		{
			// A report the worker made from the stamp before a save, delivered after it:
			// it saw the tab's own write.
			d, p := ss_open("r4s.txt", "ours\n")
			ss_type(d, "x")
			doc_save(d, d.path)
			reloads := doc_reload_count
			changed := doc_take_disk_report(d, plat.file_stamp(p), &ss_t)
			ss_chk(bad, !changed && doc_reload_count == reloads && len(d.undo) == 1 && !d.modified, fmt.tprintf("4b a late report of the tab's own save: no reload (%d), the undo history stays (%d)", doc_reload_count - reloads, len(d.undo)))
			ss_type(d, "y")
			doc_take_disk_report(d, plat.file_stamp(p), &ss_t)
			ss_chk(bad, !d.disk_changed, "4b ...nor does it mark an edited tab as changed on disk")
			ss_close(d)
		}
		{
			// The original of a large file changed before it was secured.
			doc_source_threshold, doc_pin_disabled = 1, true
			defer doc_source_threshold, doc_pin_disabled = plat.FILE_SOURCE_THRESHOLD, false
			body := strings.repeat("0123456789 a line of a file source\n", 6000, context.temp_allocator)
			d, p := ss_open("r4g.txt", body)
			ss_type(d, "x")
			ss_frame(d)
			time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
			ss_write(p, strings.repeat("9876543210 another program's line\n", 6000, context.temp_allocator))
			_ = ss_text(d)
			ss_frame(d)
			doc_undo(d)
			ss_chk(bad, d.fsrc != nil && d.src_damaged && d.modified, fmt.tprintf("4b a damaged file source, then undo: unsaved (damaged %v, modified %v)", d.src_damaged, d.modified))
			ss_close(d)
		}
		{
			// A large file deleted while its text was only partly read: what is left is a
			// salvaged copy with gaps, and that alone keeps it from being the file's.
			doc_source_threshold, doc_pin_disabled = 1, true
			defer doc_source_threshold, doc_pin_disabled = plat.FILE_SOURCE_THRESHOLD, false
			body := strings.repeat("0123456789 a line of a file source\n", 9000, context.temp_allocator)
			d, p := ss_open("r4r.txt", body)
			ss_type(d, "x")
			doc_undo(d)
			clean := !d.modified
			time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
			os.remove(p)
			_ = ss_text(d)
			ss_frame(d)
			d.disk_gone = false // so that only `recovered` can answer
			salvaged := d.recovered && !d.disk_changed && !d.src_damaged
			doc_redo(d)
			doc_undo(d)
			ss_chk(bad, d.fsrc != nil && clean && salvaged && d.modified, fmt.tprintf("4b a salvaged copy (%v), then redo and undo: unsaved %v", salvaged, d.modified))
			ss_close(d)
		}
		{
			// Clean by undo, then another program's rewrite: the redo list holds what the
			// user typed, so the tab is marked, not read again.
			d, p := ss_open("r4h.txt", "ours\n")
			ss_type(d, "x")
			doc_undo(d)
			ss_write(p, "theirs, longer\n")
			ss_poll(d)
			ss_state(bad, d, "ours\n", true, "4b clean by undo, rewritten: the text stays")
			ss_chk(bad, d.disk_changed && len(d.redo) == 1 && !doc_edited(d) && strings.contains(tab_note_says(d, &ss_t), "This tab shows the old text"), fmt.tprintf("4b ...marked (%v), with the redo list (%d): %q", d.disk_changed, len(d.redo), tab_note_says(d, &ss_t)))
			doc_redo(d)
			ss_state(bad, d, "xours\n", true, "4b ...and the redo brings the typed text back")
			ss_chk(bad, strings.contains(tab_note_says(d, &ss_t), "Your edits are not saved"), "4b ...now it has unsaved edits, and the footer says that")
			doc_undo(d)
			// The file gets its old bytes back: nothing differs any more.
			ss_write(p, "ours\n")
			ss_poll(d)
			ss_state(bad, d, "ours\n", false, "4b ...the old bytes are back: clean")
			ss_chk(bad, !d.disk_changed && len(d.redo) == 1, "4b ...and the redo list is still there")
			ss_close(d)
		}
		{
			// With nothing to redo it reloads, as any clean tab does.
			d, p := ss_open("r4j.txt", "ours\n")
			ss_type(d, "x")
			doc_save(d, p)
			ss_write(p, "theirs, longer\n")
			ss_poll(d)
			doc_redo(d)
			ss_state(bad, d, "theirs, longer\n", false, "4b saved, rewritten, nothing to redo: read again")
			d.cursor, d.anchor = 0, 0
			ss_type(d, "y")
			ss_state(bad, d, "ytheirs, longer\n", true, "4b ...and an edit after it is unsaved")
			ss_close(d)
		}
		{
			// A touch: the same bytes under a new time. Neither list is lost, and an
			// edited tab is not said to have a changed file.
			d, p := ss_open("r4t.txt", "ours\n")
			ss_type(d, "a")
			doc_save(d, p)
			d.cursor, d.anchor = 0, 0
			ss_type(d, "b")
			doc_undo(d)
			reloads := doc_reload_count
			time.sleep(20 * time.Millisecond)
			ss_write(p, "aours\n")
			seen, _ := ss_poll(d)
			ss_chk(bad, seen && !d.modified && !d.disk_changed && len(d.redo) == 1 && len(d.undo) == 1 && doc_reload_count == reloads, fmt.tprintf("4b touched while clean (seen %v): not read again (%d), undo %d, redo %d", seen, doc_reload_count - reloads, len(d.undo), len(d.redo)))
			doc_redo(d)
			time.sleep(20 * time.Millisecond)
			ss_write(p, "aours\n")
			ss_poll(d)
			ss_chk(bad, d.modified && !d.disk_changed, fmt.tprintf("4b touched while edited: unsaved %v, marked %v", d.modified, d.disk_changed))
			// Another program writes exactly what the tab shows.
			ss_write(p, ss_text(d))
			ss_poll(d)
			ss_state(bad, d, "baours\n", false, "4b the file gets the tab's own text: saved")
			ss_close(d)
		}
		for how in ([]string{"a redo", "an edit", "nothing"}) {
			// As long as before, and other bytes.
			d, p := ss_open(fmt.tprintf("r4w-%d.txt", len(how)), "ours\n")
			ss_type(d, "a")
			doc_save(d, p)
			if how != "nothing" {ss_type(d, "b")}
			if how == "a redo" {doc_undo(d)}
			text := ss_text(d)
			time.sleep(20 * time.Millisecond)
			ss_write(p, "THEIR\n")
			ss_poll(d)
			if how == "nothing" {
				ss_state(bad, d, "THEIR\n", false, "4b rewritten to the same length, nothing to lose: read again")
			} else {
				ss_chk(bad, d.disk_changed && d.modified && ss_text(d) == text, fmt.tprintf("4b rewritten to the same length, with %s: marked %v, %q", how, d.disk_changed, ss_text(d)))
			}
			ss_close(d)
		}
		for e in ([]base.Encoding{.UTF16LE, .UTF16BE, .CP1252, .UTF8}) {
			// Lines appended to a file that is not plain UTF-8 while there is a redo:
			// absorbed, and the redo puts them back. Without one it is read again.
			enc :: proc(s: string, e: base.Encoding, bom: bool) -> string {return string(base.encode_from_utf8(transmute([]u8)s, e, bom, context.temp_allocator))}
			bom := e != .CP1252
			d, p := ss_open(fmt.tprintf("r4u-%v.txt", e), enc("first liné\nsecond\n", e, bom))
			ss_chk(bad, d.enc == e && d.had_bom == bom, fmt.tprintf("4b %v, mark %v: opened as such", d.enc, d.had_bom))
			ss_type(d, "x")
			doc_undo(d)
			reloads := doc_reload_count
			ss_append(p, enc("thiré\n", e, false))
			ss_poll(d)
			ss_state(bad, d, "first liné\nsecond\nthiré\n", false, fmt.tprintf("4b %v appended to, with a redo: absorbed", e))
			again, _ := ss_poll(d)
			ss_chk(bad, !again, fmt.tprintf("4b %v ...and the next look finds nothing new", e))
			doc_redo(d)
			ss_state(bad, d, "xfirst liné\nsecond\nthiré\n", true, fmt.tprintf("4b %v ...and the redo keeps the new line", e))
			doc_undo(d)
			ss_chk(bad, !d.modified && ss_encoded(d) == ss_disk(p) && doc_reload_count == reloads, fmt.tprintf("4b %v ...the undo is the file again, never read again (%d)", e, doc_reload_count - reloads))
			ss_append(p, enc("4\n", e, false))
			ss_poll(d)
			ss_chk(bad, !d.modified && ss_encoded(d) == ss_disk(p) && len(d.redo) == 1, fmt.tprintf("4b %v ...a second append too", e))
			if e == .UTF16LE || e == .UTF16BE {
				// Half a character: what it reads as now does not start with what it will
				// read as then. Marked, never spliced.
				half := enc("é", e, false)
				ss_append(p, half[:1])
				ss_poll(d)
				ss_append(p, half[1:])
				ss_poll(d)
				ss_chk(bad, len(d.redo) == 1 && (d.disk_changed || ss_encoded(d) == ss_disk(p)), fmt.tprintf("4b %v ...a character in two halves: marked %v, redo %d", e, d.disk_changed, len(d.redo)))
			}
			ss_close(d)
			// A rewrite that is longer is not an append.
			d, p = ss_open(fmt.tprintf("r4v-%v.txt", e), enc("first liné\nsecond\n", e, bom))
			ss_type(d, "x")
			doc_undo(d)
			ss_write(p, enc("first linz\nsecond\nthird\n", e, bom))
			ss_poll(d)
			ss_chk(bad, d.disk_changed && len(d.redo) == 1 && ss_text(d) == "first liné\nsecond\n", fmt.tprintf("4b %v rewritten and longer, with a redo: marked %v, %q", e, d.disk_changed, ss_text(d)))
			ss_close(d)
		}
	}

	// --- 5: more edits than the undo list holds -----------------------------------
	@(private = "file")
	ss_long_part :: proc(bad: ^int) {
		fmt.println("-- 5: more edits after a save than the history has steps --")
		undo_max = 200
		defer undo_max = UNDO_MAX
		d, _ := ss_open("r5.txt", "L\n")
		ss_paste_at(d, 0, "S")
		doc_save(d, d.path)
		for i in 0 ..< undo_max + 50 {ss_paste_at(d, 0, fmt.tprintf("%d", i % 10))}
		steps := 0
		for len(d.undo) > 0 {doc_undo(d);steps += 1}
		equal := ss_encoded(d) == ss_disk(d.path)
		ss_chk(bad, steps == undo_max && d.modified && !equal, fmt.tprintf("5 undone %d steps, as far as it goes: unsaved %v, the file holds it %v", steps, d.modified, equal))
		doc_save(d, d.path)
		for len(d.redo) > 0 {doc_redo(d)}
		ss_chk(bad, d.modified, "5 saved there, redone to the end: unsaved")
		doc_history_goto(d, 0)
		ss_chk(bad, !d.modified && ss_encoded(d) == ss_disk(d.path), "5 ...and back: clean")
		ss_close(d)
	}

	// --- a document built from kept text starts, and stays, unsaved ---------------
	@(private = "file")
	ss_store :: proc(name: string) -> string {
		dir := fmt.aprintf("%s\\st-%s", ss_scratch, name)
		plat.dir_create(dir)
		os.set_env("NEWTPAD_SESSION_DIR", dir)
		return dir
	}

	@(private = "file")
	ss_tab :: proc(a: ^App, p: string) -> ^Document {
		for d in a.docs {if d != nil && d.path == p {return d}}
		return nil
	}

	// A start, as main.odin does it.
	@(private = "file")
	ss_start :: proc() -> ^App {
		a := new(App)
		a.settings.restore_session = true
		app_new_scratch(a)
		session_start_restore(a, true)
		return a
	}

	@(private = "file")
	ss_quit :: proc(a: ^App) {
		app_destroy(a)
		free(a)
	}

	@(private = "file")
	ss_app_open :: proc(p, body: string) -> (^App, ^Document) {
		ss_write(p, body)
		a := new(App)
		a.settings.restore_session = true
		app_new_scratch(a)
		app_open_path(a, p)
		d := ss_tab(a, p)
		ss_index(d)
		return a, d
	}

	@(private = "file")
	ss_crash :: proc(a: ^App) -> bool {
		emergency_prepare(a)
		ok := emergency_write(a)
		emergency_close()
		return ok
	}

	@(private = "file")
	ss_answer :: proc(a: ^App, ans: Question_Answer, w: ^plat.Window) {
		a.question.opened_at._nsec -= i64(time.Second)
		question_answer(a, ans)
		question_pump(a, w)
	}

	@(private = "file")
	ss_restored_part :: proc(bad: ^int) {
		fmt.println("-- 1c: a tab built from kept text is unsaved, and an undo to that text leaves it so --")
		still :: proc(bad: ^int, d: ^Document, text, label: string) {
			if d == nil {ss_chk(bad, false, fmt.tprintf("1c %s: no such tab", label));return}
			first := d.modified && ss_text(d) == text
			doc_insert_text(d, transmute([]u8)string("more"))
			doc_undo(d)
			ss_chk(bad, first && d.modified && ss_text(d) == text, fmt.tprintf("1c %s: unsaved at the start %v, after an edit and its undo %v, text %q", label, first, d.modified, ss_text(d)))
			doc_redo(d)
			doc_save(d, d.path if d.path != "" else ss_path("r1c-saved.txt"))
			doc_undo(d)
			ss_state(bad, d, text, true, fmt.tprintf("1c %s: saved, then undone", label))
		}
		for how in ([]string{"backup", "journal"}) {
			store := ss_store(fmt.tprintf("r1c-%s", how))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "file\n")
			ss_type(d, "x")
			ok := session_save(a)
			if how == "journal" {ss_type(d, "y");ok = ok && ss_crash(a)}
			ss_quit(a)
			b := ss_start()
			ss_chk(bad, ok, fmt.tprintf("1c %s: written", how))
			still(bad, ss_tab(b, p), "xfile\n" if how == "backup" else "xyfile\n", how)
			ss_quit(b)
		}
		{
			ss_store("r1c-recovered")
			rd, _ := recovered_dir(true)
			ss_write(fmt.tprintf("%s\\2026-12-22 101010 0 note.txt", rd), "recovered\n")
			b := ss_start()
			d: ^Document
			for x in b.docs {if x != nil && x.recovered_file != "" {d = x}}
			still(bad, d, "recovered\n", "the Recovered folder")
			ss_quit(b)
		}
		{
			ss_store("r1c-tearoff")
			d, p := ss_open("r1c.txt", "file\n")
			ss_type(d, "x")
			hp := handover_path()
			ok := handover_write(d, hp)
			h, rok := handover_read(hp, context.temp_allocator)
			n := new(Document)
			h.content = slice.clone(h.content)
			doc_from_handover(n, &h)
			ss_chk(bad, ok && rok, "1c a torn-off tab: written and read")
			still(bad, n, "xfile\n", "a torn-off tab")
			doc_close(n)
			free(n)
			ss_close(d)
			os.remove(p)
		}
	}

	// --- 7: the random truth test ---------------------------------------------------

	@(private = "file")
	Ss_Rng :: struct {s: u64}
	// splitmix64.
	@(private = "file")
	ss_u64 :: proc(r: ^Ss_Rng) -> u64 {
		r.s += 0x9E3779B97F4A7C15
		z := r.s
		z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
		z = (z ~ (z >> 27)) * 0x94D049BB133111EB
		return z ~ (z >> 31)
	}
	@(private = "file")
	ss_n :: proc(r: ^Ss_Rng, n: int) -> int {return int(ss_u64(r) % u64(max(n, 1)))}

	@(private = "file")
	Ss_Kind :: enum {
		Free, // everything
		// Text that never repeats, and only edits, undo, redo and saves: `modified`
		// with a text equal to the file is then a false alarm, and must not happen.
		Strict,
		// Insertions above another program's lines, appends, undo, redo and saves:
		// every line the other program appended must stay in the text.
		Append,
		Source, // Free, over a file source (block reads, the pin, the spool)
		// Free, over a file with bytes that are no text: stray ones in UTF-8, half a
		// surrogate pair and an odd last byte in UTF-16.
		Damaged,
	}

	@(private = "file")
	Ss_Run :: struct {
		kind:    Ss_Kind,
		r:       Ss_Rng,
		d:       ^Document,
		p, away: string,
		seen:    string, // heap: the file's bytes when Newtpad last read or wrote it
		pending: bool, // another program did something the watcher has not reported
		moved:   bool, // the file is at `away`
		enc:     base.Encoding, // the file's: what another program appends in
		uniq:    int,
		ids:     map[u64]u64, // state number -> hash of the text it named
		flat:    map[u64]bool, // ...and the ones whose text has no line break
		modes:   map[u64]base.Line_Ending, // state number -> its line-ending mode, when it was left
		reloads: int,
		store:   string, // heap: this run's session store, made at its first rebuild
		builds:  int, // times the tab was written down and built again
		why:     string, // a step's own failure (temp)
		// Source: another program wrote, renamed or deleted the file since the text was
		// last read from it. Only then may there be gaps.
		theirs:  bool,
		cold:    bool, // Source: the file changed on disk, so wait for the idle handle to close
		hidden:  bool, // Source: other bytes under the old size and time: the watcher cannot see them
		unread:  bool, // Source: the file just changed, and the next step comes with no read between
		seen_at: int, // the reload (doc_reload_count) that `seen` is of
		drops:   int, // Source: first edits that met another text and were dropped
		lines:   [dynamic]string, // the other program's absorbed lines, in order (Append)
		owed:    [dynamic]string, // appended, not reported yet
		steps:   [dynamic]string,
		alarms:  int, // modified although equal, after an undo, a redo or a jump
		grown:   int, // appends absorbed
		backs:   int, // undos, redos and jumps that put absorbed lines back
		exact:   int,
		asked:   int,
	}

	// A character no other step of this run has typed.
	@(private = "file")
	ss_uniq :: proc(x: ^Ss_Run) -> string {
		x.uniq += 1
		return fmt.tprintf("%r", rune(0x4E00 + x.uniq % 20000))
	}

	@(private = "file")
	ss_seen_file :: proc(x: ^Ss_Run) {
		delete(x.seen)
		x.seen = strings.clone(ss_disk(x.p))
		x.seen_at = doc_reload_count
	}

	@(private = "file")
	ss_line_start :: proc(x: ^Ss_Run, off: int) -> int {return base.pt_line_start(&x.d.pt, off)}

	// Where a step may insert: anywhere, or, for Append, above the other program's
	// first line.
	@(private = "file")
	ss_spot :: proc(x: ^Ss_Run) -> int {
		hi := x.d.pt.length
		if x.kind == .Append {
			if i := strings.index(ss_text(x.d), "SVC"); i >= 0 {hi = i}
		}
		at := ss_n(&x.r, hi + 1)
		for at > 0 && at < x.d.pt.length {
			one: [1]u8
			base.pt_read(&x.d.pt, at, one[:])
			if one[0] & 0xC0 != 0x80 {break}
			at -= 1
		}
		return at
	}

	// A key held for `n` presses. The text of each press gets its number checked, not
	// only the last one's: a save or an autosave can follow any of them.
	@(private = "file")
	ss_hold :: proc(x: ^Ss_Run, n: int, press: proc(d: ^Document)) {
		for _ in 0 ..< n {
			before := x.d.state_last
			rev := x.d.revision
			press(x.d)
			if x.d.revision == rev {return} // nothing left to delete
			if x.d.state_id != before + 1 {x.why = fmt.tprintf("a press gave state %d, and the last number was %d", x.d.state_id, before)}
			x.ids[x.d.state_id] = hash.fnv64a(transmute([]u8)ss_text(x.d))
		}
	}

	// One step. Returns its name, and whether it was an undo, a redo or a jump.
	@(private = "file")
	ss_step :: proc(x: ^Ss_Run) -> (name: string, walk: bool) {
		d, r := x.d, &x.r
		roll := ss_n(r, 100)
		disk := x.kind != .Strict
		if x.kind == .Source && (roll < 77 || (roll >= 89 && roll < 92)) && !d.modified && !doc_text_here(d) {
			// The first line of every way to edit (edit_may_begin). Whatever another program
			// did until now, the edit below begins on a text that can be read.
			reloads, appended := doc_reload_count, d.appended
			ok := edit_may_begin(nil, d)
			if doc_reload_count != reloads || d.appended != appended {
				x.pending, x.hidden = false, false
				for l in x.owed {delete(l)}
				clear(&x.owed)
				ss_seen_file(x)
			}
			if !ok {
				x.drops += 1
				return "the first edit is dropped", false
			}
			x.theirs, x.cold = false, true
		}
		switch {
		case roll < 22:
			if ss_n(r, 3) > 0 {
				at := ss_spot(x)
				d.cursor, d.anchor = at, at
			} else if x.kind == .Append {
				d.anchor = d.cursor // where the caret is, for a run that goes on
				if i := strings.index(ss_text(d), "SVC"); i >= 0 && d.cursor > i {d.cursor, d.anchor = 0, 0}
			}
			n := 1 + ss_n(r, 4)
			for _ in 0 ..< n {ss_type(d, ss_uniq(x) if x.kind != .Free || ss_n(r, 2) == 0 else "a")}
			return fmt.tprintf("type %d at %d", n, d.cursor), false
		case roll < 27:
			if x.kind == .Strict {return "nothing", false} // a bare line break repeats a text
			if ss_n(r, 3) > 0 || x.kind == .Append {
				at := ss_spot(x)
				d.cursor, d.anchor = at, at
			} else {d.anchor = d.cursor}
			n := 1 + ss_n(r, 3)
			ss_hold(x, n, doc_insert_newline)
			return fmt.tprintf("%d newlines to %d", n, d.cursor), false
		case roll < 34:
			at := ss_spot(x)
			ss_paste_at(d, at, fmt.tprintf("%spaste\n", ss_uniq(x)))
			return fmt.tprintf("paste at %d", at), false
		case roll < 40:
			// Backspace or Delete held; or a range deleted or replaced.
			if x.kind == .Append || (x.kind != .Strict && ss_n(r, 2) == 0) {
				if x.kind == .Append || ss_n(r, 3) > 0 {
					at := ss_spot(x)
					d.cursor, d.anchor = at, at
				} else {d.anchor = d.cursor} // where the last step left it: the run may go on
				n := 1 + ss_n(r, 5)
				back := x.kind == .Append || ss_n(r, 2) == 0 // Delete would reach the other program's lines
				ss_hold(x, n, doc_backspace if back else doc_delete_fwd)
				return fmt.tprintf("%s held, to %d", "Backspace" if back else "Delete", d.cursor), false
			}
			a, b := ss_spot(x), ss_spot(x)
			if abs(a - b) > 40 {b = a}
			d.anchor, d.cursor = a, b
			if x.kind == .Strict {
				ss_type(d, ss_uniq(x))
				return fmt.tprintf("replace [%d,%d)", min(a, b), max(a, b)), false
			}
			if ss_n(r, 2) == 0 {doc_backspace(d)} else {doc_delete_fwd(d)}
			return fmt.tprintf("delete [%d,%d)", min(a, b), max(a, b)), false
		case roll < 43:
			if x.kind == .Append {return "nothing", false}
			ss_replace_all_text(d, fmt.tprintf("%s\nwhole new text\n", ss_uniq(x)))
			return "replace all text", false
		case roll < 47:
			// Replace All, through Find.
			if x.kind == .Append {return "nothing", false}
			clear(&d.find.query)
			append(&d.find.query, 'e')
			d.anchor = d.cursor
			find_open(d, true, true)
			find_wait(d)
			clear(&d.find.replace)
			append(&d.find.replace, ..transmute([]u8)ss_uniq(x))
			n, _ := find_replace_all(d)
			find_close(d)
			return fmt.tprintf("Replace All (%d)", n), false
		case roll < 52:
			// A column edit of one to three presses.
			if x.kind == .Append {return "nothing", false}
			a, b := ss_line_start(x, ss_spot(x)), ss_line_start(x, ss_spot(x))
			if abs(a - b) > 400 {b = a}
			ref := block_set_from_points(d, &ss_t, min(a, b), 1, max(a, b), 1)
			presses := 1 + ss_n(r, 3)
			done := 0
			for _ in 0 ..< presses {if block_replace(d, &ss_t, transmute([]u8)ss_uniq(x)) {done += 1}}
			block_clear(d)
			return fmt.tprintf("column edit, %d presses (%v)", done, ref), false
		case roll < 64:
			doc_undo(d)
			return "undo", true
		case roll < 73:
			doc_redo(d)
			return "redo", true
		case roll < 77:
			to := ss_n(r, doc_history_len(d))
			doc_history_goto(d, to)
			return fmt.tprintf("jump to state %d", to), true
		case roll < 87:
			if x.moved {return "nothing", false}
			if x.kind == .Source && ss_n(r, 4) == 0 {
				// Save As, and then the old file goes. The tab has nothing to do with it.
				x.uniq += 1
				q := fmt.aprintf("%s\\truth-%s-%d.txt", ss_scratch, x.p[strings.last_index_byte(x.p, '-') + 1:len(x.p) - 4], x.uniq)
				err := doc_save_err(d, q)
				if err != .None {
					delete(q)
					return fmt.tprintf("Save As (%v)", err), false
				}
				gone := ss_n(r, 2) == 0
				if gone {os.remove(x.p)} else {ss_write(x.p, "")}
				delete(x.p)
				delete(x.away)
				x.p, x.away = q, fmt.aprintf("%s.away", q)
				x.pending, x.hidden, x.theirs, x.cold = false, false, false, true
				for l in x.owed {delete(l)}
				clear(&x.owed)
				x.enc = d.enc
				ss_seen_file(x)
				x.unread = true
				return fmt.tprintf("Save As, and the old file is %s", "deleted" if gone else "emptied"), false
			}
			// Ctrl+S first when the file holds bytes the tab never read or wrote: with
			// no App it cannot ask, so anything but Saved is a question. Then the save
			// that "Save over it" makes.
			if file := ss_disk(x.p); file != "<missing>" && file != x.seen && !x.hidden {
				if save_request(nil, d, x.p, nil) == .Saved {x.why = fmt.tprintf("Ctrl+S went over %q with no question", file)}
			}
			err := doc_save_err(d, x.p)
			if err == .None {
				x.pending = false
				for l in x.owed {delete(l)} // the save went over them
				clear(&x.owed)
				x.enc = d.enc
				ss_seen_file(x)
				x.theirs, x.hidden = false, false
			}
			x.cold = true
			return fmt.tprintf("save (%v)", err), false
		case roll < 88:
			_, _ = doc_bookmark_toggle_at(d, ss_n(r, d.pt.length + 1))
			return "bookmark", false
		case roll < 89:
			return ss_rebuild(x), false
		case roll < 91:
			if !disk || x.kind == .Append {return "nothing", false}
			e := base.Encoding(ss_n(r, 4))
			doc_set_encoding(d, e)
			return fmt.tprintf("encoding %v", e), false
		case roll < 92:
			if !disk || x.kind == .Append {return "nothing", false}
			e := base.Line_Ending.CRLF if d.eol != .CRLF else base.Line_Ending.LF
			return fmt.tprintf("line ending %v (%v)", e, doc_set_line_ending(d, e)), false
		case:
			if !disk {return "nothing", false}
			return ss_other_program(x), false
		}
	}

	// Another program's step, and most of the time the watcher's report of it.
	@(private = "file")
	ss_other_program :: proc(x: ^Ss_Run) -> string {
		d, r := x.d, &x.r
		name := ""
		op := ss_n(r, 12)
		if x.kind == .Append && op < 10 {op = 0}
		x.cold = true
		if op >= 5 && op < 10 || x.moved {x.theirs = true}
		switch {
		case !x.moved && x.kind == .Source && op >= 5 && op < 7:
			// Another file with the same size and the same time.
			file := ss_disk(x.p)
			if file == "<missing>" || len(file) == 0 {return "nothing"}
			body := transmute([]u8)strings.clone(file, context.temp_allocator)
			for &b in body {
				switch b {
				case 'a' ..= 'z':
					b -= 32
				case 'A' ..= 'Z':
					b += 32
				}
			}
			if !ss_twin(x.p, string(body)) {return "nothing"}
			x.hidden, x.unread = true, true
			return "replaced by a twin"
		case !x.moved && op >= 10:
			// The same bytes under a new time: a sync program, an indexer, a touch.
			if ex, _ := plat.path_exists(x.p); !ex {return "nothing"}
			if x.kind == .Source {
				// Only the time: a rewrite empties the file for a moment, and the copy that
				// secures the original can be reading it just then.
				now := time.now()
				os.change_times(x.p, now, now)
			} else {ss_write(x.p, ss_disk(x.p))}
			name = "touched"
		case x.moved:
			os.rename(x.away, x.p)
			x.moved = false
			name = "the file comes back"
		case op < 5:
			x.uniq += 1
			line := fmt.tprintf("SVC %d line%s", x.uniq, "\n" if ss_n(r, 8) > 0 else "")
			if x.kind == .Append && d.modified && !x.pending && ss_n(r, 4) > 0 {
				// Only a clean tab absorbs: most of these find one.
				doc_save(d, x.p)
				ss_seen_file(x)
			}
			ex, _ := plat.path_exists(x.p)
			if !ex {x.enc = .UTF8}
			body := line if x.enc == .UTF8 else string(base.encode_body_from_utf8(transmute([]u8)line, x.enc, context.temp_allocator))
			if ex {ss_append(x.p, body)} else {ss_write(x.p, body)}
			append(&x.owed, strings.clone(line))
			name = fmt.tprintf("appended %q", line)
		case op < 8:
			// A size the tab's stamp and the file do not have: the change is seen
			// whatever the clock's resolution.
			body := fmt.tprintf("%s rewritten\ntheirs\n", ss_uniq(x))
			for i64(len(body)) == d.disk_stamp.size || len(body) == len(ss_disk(x.p)) {body = strings.concatenate({body, "."}, context.temp_allocator)}
			if ss_n(r, 2) == 0 {ss_write(x.p, body)} else {plat.file_write_atomic(x.p, transmute([]u8)body)}
			x.enc = .UTF8
			name = "rewritten"
		case op < 9:
			os.remove(x.p)
			name = "deleted"
		case:
			if ex, _ := plat.path_exists(x.p); ex {
				os.rename(x.p, x.away)
				x.moved = true
			}
			name = "moved away"
		}
		x.pending = true
		// One in five times the report comes later: whatever the next steps do, they
		// do in the watcher's one-second gap.
		if ss_n(r, 5) == 0 {
			x.unread = true
			return fmt.tprintf("%s, not reported yet", name)
		}
		return fmt.tprintf("%s, %s", name, ss_report(x))
	}

	@(private = "file")
	ss_report :: proc(x: ^Ss_Run) -> string {
		d := x.d
		w := ss_watch(d, x.p, &x.seen)
		if w.why != "" {x.why = w.why}
		x.pending = false
		if w.absorbed {x.grown += 1}
		for l in x.owed {if w.absorbed && x.kind == .Append {append(&x.lines, l)} else {delete(l)}}
		clear(&x.owed)
		if d.disk_gone {return "seen gone"}
		if d.disk_changed {return "marked"}
		return "absorbed" if w.absorbed else "reloaded" if w.reloaded else "no change"
	}

	// The tab written down and built again: a close and a start, a crash and a
	// start, or a tear-off into another window. Its text, its mark and what it knows
	// about its file must come through.
	@(private = "file")
	ss_rebuild :: proc(x: ^Ss_Run) -> string {
		d := x.d
		unsaved := doc_unsaved(d)
		ex, _ := plat.path_exists(x.p)
		if d.pt.fault || d.src_damaged || d.recovered || (!unsaved && !ex) {return "nothing"}
		if x.store == "" {x.store = ss_store(fmt.tprintf("tr-%s", x.p[strings.last_index_byte(x.p, '-') + 1:]))} else {os.set_env("NEWTPAD_SESSION_DIR", x.store)}
		doc_save_lost(d) // a tab built again earlier may not have asked its file yet
		text, enc := ss_text(d), ss_encoded(d)
		// The odd last byte of a UTF-16 file is not in the store: the tab reads it again
		// from its file, while that is the version it knew.
		same_file := plat.file_stamp_same(plat.file_stamp(x.p), d.disk_stamp) && !d.disk_changed
		if d.odd && (d.enc == .UTF16LE || d.enc == .UTF16BE) && !same_file {enc = enc[:len(enc) - 1]}
		ways := []string{"exit", "crash", "tear-off"}
		how := ways[ss_n(&x.r, 3)]
		n: ^Document
		if how == "tear-off" {
			hp := handover_path()
			if !handover_write(d, hp) {return "nothing"}
			h, _ := handover_read(hp, context.temp_allocator)
			h.content = slice.clone(h.content)
			n = new(Document)
			doc_from_handover(n, &h)
			doc_close(d)
			free(d)
			// The window it left writes its session without the tab.
			a := new(App)
			app_new_scratch(a)
			session_save(a)
			ss_quit(a)
		} else {
			a := new(App)
			a.settings.restore_session = true
			app_add(a, d)
			// A file source's text is not in memory: a crash falls back on the autosave.
			if how == "exit" || d.fsrc != nil {session_save(a)}
			if how == "crash" {ss_crash(a)}
			ss_quit(a)
			b := ss_start()
			for &s in b.docs {
				if s != nil && s.path == x.p {n = s;s = nil} else if s != nil && s.pt.length > 0 {x.why = fmt.tprintf("another tab came back: %q", ss_text(s))}
			}
			ss_quit(b)
		}
		x.builds += 1
		if n == nil {
			x.why = fmt.tprintf("the tab did not come back (%s)", how)
			n = new(Document)
			doc_new_into(n)
			x.d = n
			return how
		}
		x.d = n
		ss_index(n)
		clear(&x.ids)
		clear(&x.flat)
		clear(&x.modes)
		x.theirs = false
		x.reloads = doc_reload_count
		// The file holds exactly the text that was kept: there is nothing unsaved in it.
		// (A "?" for a letter its encoding does not know is not that letter.)
		same := ss_disk(x.p) == enc && base.encode_lossy_count(transmute([]u8)text, n.enc) == 0
		if unsaved && same && n.modified {ss_poll(n)}
		if unsaved && same && n.modified && how != "tear-off" {x.why = fmt.tprintf("the file holds exactly the tab's text, and it came back unsaved (%s)", how)}
		if !unsaved || (same && !n.modified) {
			for l in x.owed {delete(l)}
			clear(&x.owed)
			x.pending = false
			ss_seen_file(x)
			if n.modified {x.why = fmt.tprintf("a clean tab came back unsaved (%s)", how)}
			return fmt.tprintf("%s, built again from the file", how)
		}
		doc_save_lost(n) // as a save would: it asks the file
		if ss_text(n) != text || ss_encoded(n) != enc || !n.modified {x.why = fmt.tprintf("the tab came back as %d bytes, unsaved %v, and it held %d (%s)", n.pt.length, n.modified, len(text), how)}
		// Before the watcher's first poll, one time in four.
		x.pending = true
		if ss_n(&x.r, 4) == 0 {return fmt.tprintf("%s, built again, not polled yet", how)}
		return fmt.tprintf("%s, built again, %s", how, ss_report(x))
	}

	// The check after every step. "" when all of it holds.
	@(private = "file")
	ss_judge :: proc(x: ^Ss_Run, walk: bool) -> string {
		d := x.d
		if x.kind == .Source {
			// The file changed, and nobody scrolls: a read here would find out, and read the
			// text again, before the next edit has to.
			if x.unread {
				x.unread = false
				if !d.modified && !doc_text_here(d) {
					// A save that read the file again: what it read is noted now. The next step may
					// take the file away.
					if doc_reload_count != x.reloads && doc_reload_count != x.seen_at {ss_seen_file(x)}
					return ""
				}
			}
			ss_frame(d)
			if x.cold && d.fsrc != nil {
				x.cold = false
				for _ in 0 ..< 100 {
					if !plat.file_source_handle_open(d.fsrc) {break}
					time.sleep(time.Millisecond)
				}
				// A text as small as these is in the block cache whole. A large one is not.
				if !plat.file_source_pinned(d.fsrc) {plat.file_source_trim(d.fsrc)}
				_ = ss_text(d)
				ss_frame(d)
			}
			if (d.recovered || d.src_damaged || d.pt.fault) && !x.theirs {return "gaps in the text, and no other program touched the file"}
			// Gaps in the text: nothing below holds for it, except that it is not clean --
			// unless every gap was edited away and a save wrote the rest.
			if d.recovered || (d.src_damaged && d.modified) {return ""}
		}
		if doc_reload_count != x.reloads {
			// A reload is a new document: its numbers start again.
			x.reloads = doc_reload_count
			x.theirs = x.pending && x.theirs
			x.hidden = false
			clear(&x.ids)
			clear(&x.flat)
			clear(&x.modes)
			for l in x.lines {delete(l)}
			clear(&x.lines)
			if doc_reload_count != x.seen_at {ss_seen_file(x)}
			ss_index(d)
		}
		text := ss_text(d)
		enc := ss_encoded(d)
		file := ss_disk(x.p)
		if d.pt.fault { // the source refused: the next frame reacts
			return "" if x.theirs else "gaps in the text, and no other program touched the file"
		}
		// THE RULE. Clean: the text is what Newtpad last read or wrote. And with no
		// change of another program's outstanding, that is the file, on disk, now.
		if !d.modified && enc != x.seen {return fmt.tprintf("marked clean, and the text is not what was last read or written (%d bytes, %d)", len(enc), len(x.seen))}
		unreadable := d.disk_gone && (d.fsrc != nil || d.pt.length == 0) // its text went with its file, or there was none
		if !doc_unsaved(d) && !x.pending && !x.hidden && !unreadable && enc != file {return fmt.tprintf("nothing to save, and the file does not hold the text (%d bytes, the file %d)", len(enc), len(file))}
		// The file holds bytes the tab never read or wrote: the tab says so.
		if !x.pending && !x.hidden && !d.disk_gone && file != "<missing>" && file != x.seen && !d.disk_changed {return fmt.tprintf("the file holds %d bytes that the tab never read or wrote, and nothing says so", len(file))}
		if walk && d.modified && !x.pending && !d.disk_gone && !d.disk_changed && enc == file {
			x.alarms += 1
			if x.kind == .Strict {return "marked unsaved, and the file holds exactly this text"}
		}
		// One number, one text, for ever.
		h := hash.fnv64a(transmute([]u8)text)
		if old, has := x.ids[d.state_id]; has && old != h {return fmt.tprintf("state number %d named another text before", d.state_id)}
		x.ids[d.state_id] = h
		// ...and one line-ending mode: a state an undo, a redo or a jump comes back to
		// has the mode it was left with.
		if m, has := x.modes[d.state_id]; has && !walk && m != d.eol {
			// A choice that changed no byte: it is no step, and holds for every such text.
			for id in x.flat {x.modes[id] = d.eol}
		}
		if m, has := x.modes[d.state_id]; has && walk && m != d.eol {return fmt.tprintf("state %d comes back with the mode %v, and it had %v", d.state_id, d.eol, m)}
		x.modes[d.state_id] = d.eol
		if strings.index_byte(text, '\n') < 0 {x.flat[d.state_id] = true}
		// The other program's lines, all of them, in order.
		at := 0
		for l in x.lines {
			i := strings.index(text[at:], l)
			if i < 0 {return fmt.tprintf("the other program's line %q is gone", l)}
			at += i + len(l)
		}
		// Places in the text.
		if doc_index_done(d) {
			if n := doc_line_count(d); n != strings.count(text, "\n") + 1 {return fmt.tprintf("%d lines, and the text has %d", n, strings.count(text, "\n") + 1)}
			for _ in 0 ..< 3 {
				off := ss_n(&x.r, len(text) + 1)
				x.asked += 1
				if n, exact := doc_line_no_at(d, off); exact {
					x.exact += 1
					if n != strings.count(text[:off], "\n") {return fmt.tprintf("offset %d is on line %d, said %d", off, strings.count(text[:off], "\n"), n)}
				}
			}
		}
		prev := -1
		for b in d.bookmarks {
			if b <= prev || b > len(text) || (b > 0 && text[b - 1] != '\n') {return fmt.tprintf("bookmark %d is not a line start (%v)", b, d.bookmarks[:])}
			prev = b
		}
		if d.cursor < 0 || d.cursor > len(text) || d.anchor < 0 || d.anchor > len(text) {return "the caret is outside the text"}
		return ""
	}

	// The seed decides the kind too, so one number repeats a run exactly.
	@(private = "file")
	ss_truth_one :: proc(bad: ^int, seed: u64, loud := false) -> (alarms, exact, asked, grown, backs, builds: int, kind: Ss_Kind) {
		x := new(Ss_Run)
		x.r.s = seed
		KINDS := [8]Ss_Kind{.Free, .Append, .Strict, .Free, .Source, .Damaged, .Append, .Strict}
		x.kind = KINDS[seed % 8]
		kind = x.kind
		if x.kind == .Source {
			doc_source_threshold = 1
			plat.file_source_idle_override = 1
			// In half of these runs the original cannot be secured: no room for the
			// spool, or no spool.
			switch seed / 8 % 4 {
			case 1:
				plat.file_source_spool_fail = true
			case 3:
				plat.file_source_free_space_override = 0
			}
		}
		defer {
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			plat.file_source_idle_override = 0
			plat.file_source_spool_fail = false
			plat.file_source_free_space_override = -1
		}
		x.p = fmt.aprintf("%s\\truth-%d.txt", ss_scratch, seed)
		x.away = fmt.aprintf("%s\\truth-%d.away", ss_scratch, seed)
		x.reloads = doc_reload_count
		bodies := [3]string {
			"café naïve éééé \xE9\xFF\nand the second\n\nthe fourth\xE3\x81",
			"\xFF\xFEa\x00\x3D\xD8\n\x00\x00\xDCb\x00\n\x00c",
			"\xFE\xFF\x00a\xD8\x3D\x00\r\x00\n\xDC\x00\x00b\x00\n\x00",
		}
		ss_write(x.p, bodies[seed / 8 % 3] if x.kind == .Damaged else "one line here\nand the second\n\nthe fourth line\n")
		x.d = new(Document)
		doc_open_into(x.d, x.p)
		x.enc = x.d.enc
		ss_index(x.d)
		ss_seen_file(x)
		n := 500 if seed % 40 == 1 || seed % 40 == 3 else 200
		// Most runs with a history that is trimmed, by steps or by bytes.
		switch seed / 8 % 3 {
		case 0:
			undo_max = 25
		case 1:
			undo_bytes_max, plat.memory_free_test = 30_000, 0
		}
		defer undo_max, undo_bytes_max, plat.memory_free_test = UNDO_MAX, UNDO_BYTES_MAX, -1
		for i in 0 ..< n {
			last := x.d.state_last
			name, walk := ss_step(x)
			if walk && x.d.state_last > last {x.backs += 1} // only a put-back makes a new state here
			if x.pending && ss_n(&x.r, 4) == 0 {name = fmt.tprintf("%s; the report: %s", name, ss_report(x))}
			append(&x.steps, strings.clone(name))
			if loud {fmt.printfln("    %3d %-60s %d bytes, state %d, modified %v", i, name, x.d.pt.length, x.d.state_id, x.d.modified)}
			why := x.why if x.why != "" else ss_judge(x, walk)
			if why != "" {
				ss_chk(bad, false, fmt.tprintf("7 seed %d (%v), step %d: %s", seed, x.kind, i, why))
				from := max(0, len(x.steps) - 14)
				for s, k in x.steps[from:] {fmt.printfln("         %3d %s", from + k, s)}
				break
			}
			free_all(context.temp_allocator)
		}
		alarms, exact, asked, grown, backs, builds = x.alarms, x.exact, x.asked, x.grown, x.backs, x.builds
		doc_close(x.d)
		free(x.d)
		os.remove(x.p)
		os.remove(x.away)
		delete(x.p)
		delete(x.away)
		delete(x.seen)
		delete(x.ids)
		delete(x.modes)
		delete(x.flat)
		for s in x.steps {delete(s)}
		delete(x.steps)
		for s in x.lines {delete(s)}
		delete(x.lines)
		for s in x.owed {delete(s)}
		delete(x.owed)
		if x.store != "" {
			os.remove_all(x.store)
			delete(x.store)
		}
		free(x)
		return
	}

	@(private = "file")
	SS_SEED :: u64(20261222)
	@(private = "file")
	SS_RUNS :: 200 // of row 7, in parts that a sweep can run side by side
	SS_TRUTH_PARTS :: 2

	@(private = "file")
	ss_truth_part :: proc(bad: ^int, part: int) {
		RUNS :: SS_RUNS / SS_TRUTH_PARTS
		first := SS_SEED + u64(part * RUNS)
		fmt.printfln("-- 7: %d random runs, seeds %d to %d: the mark against the file's bytes after every step --", RUNS, first, first + RUNS - 1)
		t0 := time.tick_now()
		plat.atomic_flush_skip = true
		defer plat.atomic_flush_skip = false
		alarms, runs: [Ss_Kind]int
		exact, asked, grown, backs, builds, failed := 0, 0, 0, 0, 0, 0
		for i in 0 ..< RUNS {
			b := 0
			al, ex, as, gr, ba, bu, k := ss_truth_one(&b, first + u64(i))
			alarms[k] += al
			runs[k] += 1
			exact += ex
			asked += as
			grown += gr
			backs += ba
			builds += bu
			bad^ += b
			failed += b
			if failed >= 6 {fmt.println("         (stopped: enough failures)");break}
		}
		ss_chk(bad, failed == 0 && grown > 100 && backs > 100 && builds > 50, fmt.tprintf("7 %v runs; %d failed; %d appends absorbed, put back by %d undos, redos and jumps; the tab built again %d times", runs, failed, grown, backs, builds))
		fmt.printfln("       unsaved although equal, after an undo, a redo or a jump: %v (Strict must be 0); row numbers known %d of %d; %.1f s", alarms, exact, asked, time.duration_seconds(time.tick_since(t0)))
	}

	// --- 8: lines another program appended ------------------------------------------
	@(private = "file")
	ss_absorb_part :: proc(bad: ^int) {
		for source in ([]bool{false, true}) {
			kind := "a file source" if source else "a copied document"
			fmt.printfln("-- 8: undo past lines another program appended, %s --", kind)
			if source {doc_source_threshold = 1}
			defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			step :: proc(bad: ^int, d: ^Document, text: string, modified: bool, label: string) {
				ss_frame(d)
				ss_state(bad, d, text, modified, label)
				ss_same_as_fresh(bad, d, label)
			}
			grow :: proc(bad: ^int, d: ^Document, p, s: string) {
				n, reloads := d.appended, doc_reload_count
				ss_append(p, s)
				ss_poll(d)
				if d.appended != n + len(s) || doc_reload_count != reloads {ss_chk(bad, false, fmt.tprintf("8 fixture: %q was not absorbed", s))}
			}
			{
				d, p := ss_open("r8a.txt", "line1\nline2\n")
				ss_chk(bad, (d.fsrc != nil) == source, fmt.tprintf("8 fixture: file source %v", d.fsrc != nil))
				ss_type(d, "X")
				doc_save(d, d.path)
				grow(bad, d, p, "SERVICE\n")
				step(bad, d, "Xline1\nline2\nSERVICE\n", false, "8a X typed and saved, SERVICE appended")
				doc_undo(d)
				step(bad, d, "line1\nline2\nSERVICE\n", true, "8a undo")
				doc_redo(d)
				step(bad, d, "Xline1\nline2\nSERVICE\n", false, "8a redo: the file's text again")
				doc_undo(d)
				ss_type(d, "Y")
				doc_save(d, d.path)
				ss_chk(bad, ss_disk(p) == "Yline1\nline2\nSERVICE\n", fmt.tprintf("8a undo, Y typed, saved: the file is %q", ss_disk(p)))
				doc_undo(d)
				step(bad, d, "line1\nline2\nSERVICE\n", true, "8a undo again")
				ss_close(d)
			}
			{
				d, p := ss_open("r8b.txt", "L\n")
				ss_type(d, "A")
				doc_save(d, d.path)
				grow(bad, d, p, "S1\n")
				d.cursor, d.anchor = 0, 0
				ss_type(d, "B")
				doc_save(d, d.path)
				grow(bad, d, p, "S2\n")
				grow(bad, d, p, "S3\n")
				d.cursor, d.anchor = 0, 0
				ss_type(d, "C")
				want := []string{"L\nS1\nS2\nS3\n", "AL\nS1\nS2\nS3\n", "BAL\nS1\nS2\nS3\n", "CBAL\nS1\nS2\nS3\n"}
				for i in ([]int{2, 1, 0, 1, 2, 3, 0, 3, 1}) {
					doc_history_goto(d, i)
					step(bad, d, want[i], i != 2, fmt.tprintf("8b appends between three edits, state %d", i))
				}
				ss_close(d)
			}
			{
				// A redo entry that is older than the append.
				d, p := ss_open("r8c.txt", "L\n")
				ss_type(d, "X")
				doc_undo(d)
				ss_chk(bad, !d.modified, "8c undone to the loaded text: clean")
				grow(bad, d, p, "S\n")
				doc_redo(d)
				step(bad, d, "XL\nS\n", true, "8c redo of an edit older than the append")
				doc_undo(d)
				step(bad, d, "L\nS\n", false, "8c ...and undo: the file's text")
				ss_close(d)
			}
			{
				// The older text has no final newline. The line goes at its end, as
				// spec says: onto the last line.
				d, p := ss_open("r8d.txt", "abc")
				d.cursor, d.anchor = 3, 3
				doc_insert_newline(d)
				doc_save(d, d.path)
				grow(bad, d, p, "SERVICE\n")
				doc_undo(d)
				step(bad, d, "abcSERVICE\n", true, "8d the older text has no final newline")
				ss_close(d)
			}
			{
				// The user removed the appended line and saved: that state stays theirs.
				d, p := ss_open("r8e.txt", "L\n")
				ss_type(d, "X")
				doc_save(d, d.path)
				grow(bad, d, p, "S\n")
				d.anchor, d.cursor = 3, 5
				doc_backspace(d)
				doc_save(d, d.path)
				step(bad, d, "XL\n", false, "8e the appended line deleted by the user, saved")
				doc_undo(d)
				step(bad, d, "XL\nS\n", true, "8e undo")
				doc_undo(d)
				step(bad, d, "L\nS\n", true, "8e undo past the append")
				doc_redo(d)
				doc_redo(d)
				step(bad, d, "XL\n", false, "8e redo to the saved text")
				ss_close(d)
			}
			{
				// Bookmarks: one on the empty line at the end, where the append lands.
				d, p := ss_open("r8f.txt", "a\nb\n")
				doc_bookmark_toggle_at(d, 2)
				doc_bookmark_toggle_at(d, 4)
				d.cursor, d.anchor = 0, 0
				ss_type(d, "X")
				doc_save(d, d.path)
				grow(bad, d, p, "S1\nS2\n")
				doc_undo(d)
				step(bad, d, "a\nb\nS1\nS2\n", true, "8f bookmarks, undo")
				ss_chk(bad, slice.equal(d.bookmarks[:], []int{2, 4}) && d.cursor == 0, fmt.tprintf("8f the bookmarks are on b and on S1 (%v), the caret at 0 (%d)", d.bookmarks[:], d.cursor))
				ss_close(d)
			}
			{
				// Past every checkpoint: a 300 KB text and appends longer than the
				// index's stride and its scan cap.
				body := strings.repeat("0123456789 a log line of the first part\n", 7500, context.temp_allocator)
				d, p := ss_open("r8g.txt", body)
				ss_type(d, "X\n")
				doc_save(d, d.path)
				tail := strings.repeat("SERVICE says one more thing\n", 9000, context.temp_allocator)
				grow(bad, d, p, tail)
				grow(bad, d, p, "last\n")
				ss_same_as_fresh(bad, d, "8g 300 KB, 252 KB appended")
				for how in ([]string{"undo", "undo", "redo", "redo", "undo"}) {
					if how == "undo" {doc_undo(d)} else {doc_redo(d)}
					ss_frame(d)
					ss_same_as_fresh(bad, d, fmt.tprintf("8g ...%s", how))
				}
				got := ss_text(d)
				ss_chk(bad, strings.has_suffix(got, strings.concatenate({tail, "last\n"}, context.temp_allocator)), fmt.tprintf("8g the appended 252 KB are all there (%d bytes)", len(got)))
				ss_close(d)
			}
		}
	}

	// The states that are not text: the grid, the highlighter's index, the HTML
	// reader, a live search.
	@(private = "file")
	ss_absorb_views_part :: proc(bad: ^int) {
		fmt.println("-- 8i: the views after an undo past an append --")
		{
			// A quoted record that opens in the appended tail: the scan of quotes
			// reached the end of the longer text before the undo.
			d, p := ss_open("r8i.csv", "id,name\n1,one\n2,two\n")
			doc_view_apply(d, Doc_View{table = true})
			table_compute_widths(d, &ss_t)
			doc_replace_range(d, 8, 1, transmute([]u8)string("10"))
			doc_save(d, d.path)
			ss_append(p, "3,\"three\nand more\"\n4,four\n")
			ss_poll(d)
			table_quote_at(d, d.pt.length)
			sorted := table_sort_build(d, {{col = 0}})
			doc_undo(d)
			f := new(Document)
			doc_from_content_into(f, slice.clone(transmute([]u8)ss_text(d)), p, .UTF8)
			ss_index(f)
			doc_view_apply(f, Doc_View{table = true})
			a, ae := table_row_count(d)
			b, be := table_row_count(f)
			quotes := true
			text := ss_text(d)
			for off := 0; off < len(text); off = off + strings.index(text[off:], "\n") + 1 {
				q1, v1 := table_quote_at(d, off)
				q2, v2 := table_quote_at(f, off)
				if q1 != q2 || v1 != v2 {quotes = false}
			}
			ss_chk(bad, sorted && text == "id,name\n1,one\n2,two\n3,\"three\nand more\"\n4,four\n" && a == b && ae && be && quotes && !table_sorted(d), fmt.tprintf("8i the grid: %d rows (a fresh one %d), the open quotes agree %v, the old sort is dropped %v", a, b, quotes, !table_sorted(d)))
			doc_close(f)
			free(f)
			ss_close(d)
		}
		{
			// The highlighter: `/*` opens in the older text, `*/` came with the tail.
			d, p := ss_open("r8i.c", "int a;\n/* open\nstill\n")
			lex_index_start(d)
			for !lex_index_done(d) {thread.yield()}
			ss_type(d, "x")
			doc_save(d, d.path)
			ss_append(p, "closed */\nint b;\n")
			ss_poll(d)
			doc_undo(d)
			stale := lex_index_live(d)
			t0 := time.tick_now()
			lex_index_frame(d, t0)
			lex_index_frame(d, time.tick_add(t0, time.Second))
			for !lex_index_done(d) {thread.yield()}
			f := new(Document)
			doc_from_content_into(f, slice.clone(transmute([]u8)ss_text(d)), p, .UTF8)
			lex_index_start(f)
			for !lex_index_done(f) {thread.yield()}
			same := slice.equal(d.lex_idx.line_starts[:], f.lex_idx.line_starts[:]) && slice.equal(d.lex_idx.states[:], f.lex_idx.states[:])
			ss_chk(bad, !stale && same && len(d.lex_idx.states) == 6, fmt.tprintf("8i the highlighter: the old index is not trusted %v, the rebuilt one equals a fresh one %v (%d lines)", !stale, same, len(d.lex_idx.states)))
			doc_close(f)
			free(f)
			ss_close(d)
		}
		when HTML_VIEW {
			d, p := ss_open("r8i.html", "<p>one</p>\n")
			v := html_view_ensure(d)
			ss_type(d, "x")
			doc_save(d, d.path)
			ss_append(p, "<p>two</p>\n")
			ss_poll(d)
			rev := d.revision
			v.since_built, v.since_job = {}, {}
			doc_undo(d)
			ss_chk(bad, v.since_built.whole && v.since_job.whole && d.revision > rev && ss_text(d) == "<p>one</p>\n<p>two</p>\n", "8i the HTML reader is told the whole text changed")
			ss_close(d)
		}
		{
			d, p := ss_open("r8i.log", "SERVICE a\nb\n")
			d.cursor, d.anchor = 10, 10
			ss_type(d, "SERVICE ")
			doc_save(d, d.path)
			ss_append(p, "SERVICE c\nSERVICE d\n")
			ss_poll(d)
			append(&d.find.query, ..transmute([]u8)string("service"))
			d.cursor, d.anchor = 0, 0
			find_open(d, false)
			find_wait(d)
			before := find_total(d)
			// The place Ctrl+L goes back to: the line of the first appended match. It is
			// where it was; the put-back is not an edit above it.
			d.filter_return.valid, d.filter_return.top_line = true, 30
			doc_undo(d)
			ss_chk(bad, d.filter_return.top_line == 30, fmt.tprintf("8i the filter view's saved place is not pushed down (%d)", d.filter_return.top_line))
			find_wait(d)
			ss_chk(bad, before == 4 && slice.equal(find_matches_all(d), []int{0, 12, 22}), fmt.tprintf("8i a live search finds the lines in the undone text (%d before, then %v)", before, find_matches_all(d)))
			ss_close(d)
		}
	}

	// A crash in the middle of an undo that puts lines back: the journal writes the
	// state before the undo, never a text without some of the lines.
	@(private = "file")
	ss_mid_app: ^App
	@(private = "file")
	ss_mid_ok: bool
	@(private = "file")
	ss_mid_n: int
	@(private = "file")
	ss_mid_at: int

	@(private = "file")
	ss_absorb_crash_part :: proc(bad: ^int) {
		fmt.println("-- 8j: a crash in the middle of an undo that puts lines back --")
		// The last autosave, when there is one, is older than the text before the undo:
		// neither it nor half a put-back may come back.
		for autosave in ([]bool{false, true}) do for at in 1 ..= 2 {
			store := ss_store(fmt.tprintf("r8j-%v-%d", autosave, at))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "L\n")
			ss_type(d, "A")
			doc_save(d, d.path)
			ss_append(p, "S1\n")
			ss_poll(d)
			// An insert between the two appends, so that their bytes do not touch.
			d.cursor, d.anchor = 0, 0
			ss_type(d, "B")
			doc_save(d, d.path)
			ss_append(p, "S2\n")
			ss_poll(d)
			d.cursor, d.anchor = 0, 0
			ss_type(d, "C")
			if autosave {session_save(a)}
			doc_undo(d)
			doc_undo(d) // "AL S1 S2": the next undo puts S1 and S2 back
			before := strings.clone(ss_text(d), context.temp_allocator)
			ss_mid_app, ss_mid_ok, ss_mid_n, ss_mid_at = a, false, 0, at
			emergency_prepare(a)
			g_edit_pure_hook = proc(_: ^Document) {
				ss_mid_n += 1
				if ss_mid_n == ss_mid_at {ss_mid_ok = emergency_write(ss_mid_app)}
			}
			doc_undo(d)
			g_edit_pure_hook = nil
			after := strings.clone(ss_text(d), context.temp_allocator)
			emergency_close()
			ss_quit(a)
			b := ss_start()
			got := ss_text(ss_tab(b, p)) if ss_tab(b, p) != nil else "<no tab>"
			ss_chk(bad, ss_mid_ok && before == "AL\nS1\nS2\n" && after == "L\nS1\nS2\n" && got == before, fmt.tprintf("8j the crash at put-back %d of %d (autosaved before %v): the tab comes back as %q (before the undo %q, after it %q)", at, ss_mid_n, autosave, got, before, after))
			ss_quit(b)
		}
	}

	// --- 9: the file is gone --------------------------------------------------------
	@(private = "file")
	ss_gone_part :: proc(bad: ^int) {
		fmt.println("-- 9: a file another program deleted: the tab is the last copy --")
		TEXT :: "the only copy\n"
		w: plat.Window
		{
			store := ss_store("r9a")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, TEXT)
			ss_chk(bad, !doc_unsaved(d) && !close_needs_prompt(d), "9 the file is there: nothing to keep")
			session_save(a)
			os.remove(p)
			_, dirty := ss_poll(d)
			ss_chk(bad, doc_unsaved(d) && !d.modified && dirty, fmt.tprintf("9 deleted and seen: unsaved %v (edited %v), and the session is saved again %v", doc_unsaved(d), d.modified, dirty))
			for x, i in a.docs {if x == d {request_close_tab(a, i, &w)}}
			q := question_head(a)
			v := question_view(a, q) if q != nil else {}
			ss_chk(bad, q != nil && q.kind == .Close_Tab && v.title == "Keep the text of notes.txt?" && v.body == "The file was deleted or moved by another program. This tab may be the only copy." && v.n == 3 && v.labels[0] == "Save" && v.labels[1] == "Don't save" && v.labels[2] == "Cancel", fmt.tprintf("9 closing asks: %q / %q / %v", v.title, v.body, v.labels[:max(v.n, 0)]))
			ss_answer(a, .Cancel, &w)
			ss_chk(bad, ss_tab(a, p) == d, "9 Cancel keeps the tab")
			session_save(a)
			bk := ss_disk(fmt.tprintf("%s\\backups\\backup-%d", store, d.backup_slot - 1))
			ss_chk(bad, bk == TEXT && d.backup_good, fmt.tprintf("9 the session's backup holds the text (%q)", bk))
			ss_quit(a)
			b := ss_start()
			r := ss_tab(b, p)
			ss_chk(bad, r != nil && ss_text(r) == TEXT && r.modified, fmt.tprintf("9 a restart brings the text back, unsaved (%q)", ss_text(r) if r != nil else "<no tab>"))
			// Save writes it back, and the tab is clean again.
			if r != nil {
				save_request(b, r, r.path, &w)
				ss_chk(bad, ss_disk(p) == TEXT && !doc_unsaved(r), fmt.tprintf("9 Save writes the file back (%q), and the tab is clean %v", ss_disk(p), !doc_unsaved(r)))
			}
			ss_quit(b)
		}
		for ans in ([]Question_Answer{.Primary, .Other}) {
			store := ss_store(fmt.tprintf("r9b-%v", ans))
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, TEXT)
			os.remove(p)
			ss_poll(d)
			for x, i in a.docs {if x == d {request_close_tab(a, i, &w)}}
			ss_answer(a, ans, &w)
			want := TEXT if ans == .Primary else "<missing>"
			ss_chk(bad, ss_tab(a, p) == nil && ss_disk(p) == want, fmt.tprintf("9 answered %v: the tab is closed %v, the file %q", ans, ss_tab(a, p) == nil, ss_disk(p)))
			ss_quit(a)
		}
		{
			// A crash with no autosave since: the journal carries it.
			store := ss_store("r9c")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, TEXT)
			session_save(a)
			os.remove(p)
			ss_poll(d)
			ok := ss_crash(a)
			ss_quit(a)
			b := ss_start()
			r := ss_tab(b, p)
			ss_chk(bad, ok && r != nil && ss_text(r) == TEXT && r.modified, fmt.tprintf("9 a crash: the text comes back (%q)", ss_text(r) if r != nil else "<no tab>"))
			ss_quit(b)
		}
		{
			// A tear-off carries the text, and the new window's tab is unsaved.
			ss_store("r9d")
			d, p := ss_open("r9d.txt", TEXT)
			os.remove(p)
			ss_poll(d)
			hp := handover_path()
			ok := tab_can_detach(d) && handover_write(d, hp)
			h, rok := handover_read(hp, context.temp_allocator)
			h.content = slice.clone(h.content)
			n := new(Document)
			doc_from_handover(n, &h)
			ss_chk(bad, ok && rok && ss_text(n) == TEXT && n.modified && doc_unsaved(n) && n.disk_gone, fmt.tprintf("9 torn off: %q, unsaved %v, still gone %v", ss_text(n), doc_unsaved(n), n.disk_gone))
			doc_close(n)
			free(n)
			ss_close(d)
		}
		{
			// "Restart now" with Restore session off would lose it.
			store := ss_store("r9e")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, TEXT)
			os.remove(p)
			ss_poll(d)
			a.settings.restore_session = false
			a.update.stage = .Ready
			g_update_test_target = "Z:\\nowhere\\newtpad.exe"
			update_restart(a, nil)
			g_update_test_target = ""
			ss_chk(bad, a.notice_id == .Update_Available && strings.has_prefix(a.notice, "Save your changes first."), fmt.tprintf("9 Restart now is refused with Restore session off (%q)", a.notice))
			ss_quit(a)
		}
		{
			// Its backup fails: warned about and tried again, as for an edited tab.
			store := ss_store("r9f")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, TEXT)
			os.remove(p)
			ss_poll(d)
			ss_write(fmt.tprintf("%s\\backups", store), "a file where the folder should be")
			session_save(a)
			backup_notice_settle(a)
			ss_chk(bad, d.backup_failed && session_backup_failing(a) && session_next_retry(a) != {} && a.notice_id == .Backup_Failed, fmt.tprintf("9 a failed backup of it is said and retried (failed %v, retrying %v, %q)", d.backup_failed, session_backup_failing(a), a.notice))
			os.remove(fmt.tprintf("%s\\backups", store))
			session_save(a)
			ss_chk(bad, d.backup_good && !session_backup_failing(a), "9 ...and the next try writes it")
			ss_quit(a)
		}
		{
			// A Recovered text saved to a file that is then deleted: its copy in the
			// Recovered folder goes only once a backup holds it.
			store := ss_store("r9g")
			rd, _ := recovered_dir(true)
			rp := fmt.tprintf("%s\\2026-12-22 101010 0 note.txt", rd)
			ss_write(rp, TEXT)
			a := ss_start()
			d: ^Document
			for x in a.docs {if x != nil && x.recovered_file != "" {d = x}}
			p := fmt.tprintf("%s\\saved.txt", store)
			ok := d != nil && doc_save(d, p)
			os.remove(p)
			if ok {ss_poll(d)}
			// The backup fails first (a file where its folder should be), then works.
			bdir := fmt.tprintf("%s\\backups", store)
			os.remove(bdir)
			ss_write(bdir, "")
			session_save(a)
			ss_chk(bad, ss_disk(rp) == TEXT, fmt.tprintf("9 a Recovered text saved to a file, the file deleted, the backup failed: its Recovered file stays (%q)", ss_disk(rp)))
			os.remove(bdir)
			session_save(a)
			ss_quit(a)
			b := ss_start()
			held := 0
			for x in b.docs {if x != nil && ss_text(x) == TEXT {held += 1}}
			ss_chk(bad, ok && held == 1, fmt.tprintf("9 a Recovered text saved to a file, the file deleted: it is back in %d tab(s)", held))
			ss_quit(b)
		}
		{
			// An empty file that is deleted: there is no text to keep.
			store := ss_store("r9e0")
			p := fmt.tprintf("%s\\empty.txt", store)
			a, d := ss_app_open(p, "")
			os.remove(p)
			_, dirty := ss_poll(d)
			ss_chk(bad, d.disk_gone && !doc_unsaved(d) && !close_needs_prompt(d), fmt.tprintf("9 an empty file deleted (gone %v, seen %v): unsaved %v", d.disk_gone, dirty, doc_unsaved(d)))
			ss_type(d, "a")
			typed := doc_unsaved(d)
			doc_undo(d)
			ss_chk(bad, typed && !doc_unsaved(d), fmt.tprintf("9 ...typed: unsaved %v; undone to nothing: unsaved %v", typed, doc_unsaved(d)))
			doc_redo(d)
			ss_chk(bad, doc_unsaved(d) && ss_text(d) == "a", "9 ...redone: unsaved again")
			ss_quit(a)
			// It had text when it went away, and the user then deleted that text: the text
			// is one undo away, so the tab still asks.
			p = fmt.tprintf("%s\\full.txt", store)
			a, d = ss_app_open(p, TEXT)
			os.remove(p)
			ss_poll(d)
			ss_replace_all_text(d, "x")
			doc_backspace(d)
			emptied := d.pt.length == 0 && doc_unsaved(d)
			doc_undo(d)
			doc_undo(d)
			ss_chk(bad, emptied && ss_text(d) == TEXT && doc_unsaved(d), fmt.tprintf("9 a deleted file's text emptied by the user: unsaved %v; undone to the last copy: unsaved %v", emptied, doc_unsaved(d)))
			ss_quit(a)
		}
		{
			// A large file read in blocks: gone and not secured, its text is not here.
			doc_source_threshold = 1
			defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			body := strings.repeat("a line of a file source, long enough to need blocks\n", 4000, context.temp_allocator)
			d, p := ss_open("r9h.txt", body)
			time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
			os.remove(p)
			ss_poll(d)
			ss_chk(bad, d.fsrc != nil && d.disk_gone && !doc_unsaved(d), fmt.tprintf("9 a file source that is not secured: gone %v, unsaved %v", d.disk_gone, doc_unsaved(d)))
			ss_close(d)
			d, p = ss_open("r9i.txt", body)
			ss_type(d, "x")
			ss_frame(d)
			doc_save(d, d.path)
			time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
			os.remove(p)
			ss_poll(d)
			full := ss_text(d) == strings.concatenate({"x", body}, context.temp_allocator)
			ss_chk(bad, plat.file_source_pinned(d.fsrc) && doc_unsaved(d) && full, fmt.tprintf("9 ...one that is secured: unsaved %v, the text whole %v", doc_unsaved(d), full))
			ss_close(d)
		}
	}

	// --- 10: the backup, the sweep, the journal and a tab that turned clean ---------
	@(private = "file")
	ss_sweep_part :: proc(bad: ^int) {
		fmt.println("-- 10: a tab that turns clean by undo, then a redo, a kill, a crash, a restart --")
		End :: enum {Kill, Crash, Exit}
		Row :: struct {
			name:  string,
			steps: string, // e edit, s autosave, u undo, r redo, w save to the file, o another program appends, x rewrites, d deletes
			text:  string,
			clean: bool,
			end:   End,
		}
		rows := []Row {
			{"edit, autosave, undo, autosave, redo, autosave, kill", "esusrs", "1f\n", false, .Kill},
			{"edit, autosave, undo, autosave, kill", "esus", "f\n", true, .Kill},
			{"edit, autosave, undo, autosave, redo, crash", "esusr", "1f\n", false, .Crash},
			{"edit, autosave, undo, crash", "esu", "f\n", true, .Crash},
			{"edit, autosave, undo, redo, crash", "esur", "1f\n", false, .Crash},
			{"edit, autosave, undo, a new edit, crash", "esue", "2f\n", false, .Crash},
			{"edit, autosave, undo, a new edit, exit", "esue", "2f\n", false, .Exit},
			{"edit, save, undo, kill after the autosave", "ewus", "f\n", false, .Kill},
			{"edit, save, undo, crash with no autosave", "ewu", "f\n", false, .Crash},
			{"edit, save, undo, exit with no autosave", "ewu", "f\n", false, .Exit},
			{"edit, save, undo, redo, crash", "ewur", "1f\n", true, .Crash},
			{"edit, save, undo, autosave, redo, autosave, kill", "ewusrs", "1f\n", true, .Kill},
			{"edit, save, append, undo, autosave, kill", "ewous", "f\nS\n", false, .Kill},
			{"edit, save, append, undo, crash", "ewou", "f\nS\n", false, .Crash},
			{"edit, undo, append, redo, exit", "euor", "1f\nS\n", false, .Exit},
			{"edit, undo, deleted, autosave, kill", "euds", "f\n", false, .Kill},
			{"edit, autosave, undo, deleted, crash", "esud", "f\n", false, .Crash},
			{"edit, save, deleted, undo, exit", "ewdu", "f\n", false, .Exit},
			// Clean by undo, then another program's rewrite: the redo list keeps the tab,
			// and its text is kept with it.
			{"edit, autosave, undo, rewritten, crash", "esux", "f\n", false, .Crash},
			{"edit, autosave, undo, rewritten, a new edit, crash", "esuxe", "2f\n", false, .Crash},
			{"edit, autosave, undo, rewritten, autosave, kill", "esuxs", "f\n", false, .Kill},
			{"edit, autosave, undo, rewritten, redo, exit", "esuxr", "1f\n", false, .Exit},
			// Nothing to redo: the tab reads the new file, and the backup of the edit is
			// nobody's text any more -- not a second tab.
			{"edit, autosave, save, rewritten, crash", "eswx", "THEIRS\n", true, .Crash},
			{"edit, autosave, save, rewritten, a new edit, crash", "eswxe", "2THEIRS\n", false, .Crash},
			{"edit, autosave, save, rewritten, autosave, kill", "eswxs", "THEIRS\n", true, .Kill},
			{"edit, autosave, save, rewritten, a new edit, exit", "eswxe", "2THEIRS\n", false, .Exit},
			// The file goes, and comes back as another one: the last copy is kept.
			{"deleted, autosave, made again, crash", "dsx", "f\n", false, .Crash},
			{"deleted, autosave, made again, autosave, kill", "dsxs", "f\n", false, .Kill},
			{"deleted, made again, exit", "dx", "f\n", false, .Exit},
		}
		for row, i in rows {
			store := ss_store(fmt.tprintf("r10-%d", i))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "f\n")
			session_save(a)
			edits := 0
			for c in row.steps {
				switch c {
				case 'e':
					edits += 1
					ss_paste_at(d, 0, fmt.tprintf("%d", edits))
				case 's':
					session_save(a, true, time.tick_now())
				case 'u':
					doc_undo(d)
				case 'r':
					doc_redo(d)
				case 'w':
					doc_save(d, d.path)
				case 'o':
					ss_append(p, "S\n")
					ss_poll(d)
				case 'x':
					ss_write(p, "THEIRS\n")
					ss_poll(d)
				case 'd':
					os.remove(p)
					ss_poll(d)
				}
			}
			ok := true
			switch row.end {
			case .Kill:
			case .Crash:
				ok = ss_crash(a)
			case .Exit:
				ok = session_save(a)
			}
			ss_quit(a)
			b := ss_start()
			r := ss_tab(b, p)
			tabs := 0
			for x in b.docs {if x != nil && (x.path != "" || x.pt.length > 0) {tabs += 1}}
			got := ss_text(r) if r != nil else "<no tab>"
			ss_chk(bad, ok && r != nil && got == row.text && r.modified == !row.clean && tabs == 1, fmt.tprintf("10 %s: %q, unsaved %v, %d tab(s) (want %q, unsaved %v)", row.name, got, r != nil && r.modified, tabs, row.text, !row.clean))
			ss_quit(b)
		}
	}

	// --- 14: a large file and Ctrl+S ---------------------------------------------------
	//
	// A file of 16 MB or more is read in blocks from the file itself. A save replaces
	// that file: what the tab still needs of it must be in Newtpad's hands before, or be
	// read again after. Whatever happens, no gap, no refused save, no lost history that
	// could have been kept. The idle handle is closed at once here (a person's next key
	// comes later than that quarter of a second, a test's does not).
	@(private = "file")
	Ss_Pin :: enum {Works, No_Room, No_Spool}
	@(private = "file")
	ss_pin_set :: proc(p: Ss_Pin) {
		plat.file_source_spool_fail = p == .No_Spool
		plat.file_source_free_space_override = 0 if p == .No_Room else -1
	}
	@(private = "file")
	ss_handle_gone :: proc(d: ^Document) {
		for d.fsrc != nil && plat.file_source_handle_open(d.fsrc) {time.sleep(time.Millisecond)}
	}

	@(private = "file")
	ss_large_part :: proc(bad: ^int) {
		fmt.println("-- 14: a large file and Ctrl+S --")
		doc_source_threshold = 1
		plat.file_source_idle_override = 1
		defer {
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			plat.file_source_idle_override = 0
			ss_pin_set(.Works)
		}
		// More than the block cache holds (8 MB): some of it can only come from the file.
		BODY := strings.repeat("a line of a large file, which is read in blocks of 64 KB\n", 160000)
		defer delete(BODY)
		w: plat.Window
		whole :: proc(d: ^Document) -> bool {
			ss_handle_gone(d)
			zeros := strings.index_byte(ss_text(d), 0) >= 0
			ss_frame(d)
			return !zeros && !d.src_damaged && !d.recovered && !d.pt.fault
		}
		for pin in Ss_Pin {
			ss_pin_set(pin)
			{
				// Ctrl+S with no edit writes nothing; then type.
				d, p := ss_open(fmt.tprintf("r14a-%v.log", pin), BODY)
				before := plat.file_stamp_id(p)
				res := save_request(nil, d, p, &w)
				same := plat.file_stamp_id(p) == before
				ss_type(d, "x")
				ok := whole(d) && len(ss_text(d)) == len(BODY) + 1
				ss_chk(bad, res == .Saved && same && ok, fmt.tprintf("14 %v: Ctrl+S with no edit: %v, the file untouched %v; then typed: the text is whole %v", pin, res, same, ok))
				res = save_request(nil, d, p, &w)
				ss_type(d, "y")
				ok = whole(d)
				ss_chk(bad, res == .Saved && len(ss_disk(p)) == len(BODY) + 1 && ok, fmt.tprintf("14 %v: ...saved (%v), typed on: whole %v", pin, res, ok))
				ss_close(d)
			}
			{
				// Saved, and the next key in the same frame.
				d, p := ss_open(fmt.tprintf("r14b-%v.log", pin), BODY)
				ss_type(d, "x")
				doc_save(d, p)
				doc_undo(d)
				first := whole(d)
				kept := len(d.redo) == 1
				ss_type(d, "z")
				ok := whole(d) && ss_disk(p) == strings.concatenate({"x", BODY}, context.temp_allocator)
				ss_chk(bad, first && ok && kept == (pin == .Works), fmt.tprintf("14 %v: edited, saved, undone at once: whole %v, the undo worked %v; typed: whole %v", pin, first, kept, ok))
				ss_close(d)
			}
			{
				// Written with no edit, so there is no history: the file has a new time and
				// the user saves over it; or it gets another encoding.
				for how in ([]string{"touched", "set to UTF-16"}) {
					ss_store(fmt.tprintf("r14c-%v-%d", pin, len(how)))
					p := ss_path(fmt.tprintf("r14c-%v-%d.log", pin, len(how)))
					a, d := ss_app_open(p, BODY)
					before := plat.file_stamp_id(p)
					if how == "touched" {ss_write(p, BODY)} else {doc_set_encoding(d, .UTF16LE)}
					res := save_request(a, d, p, &w)
					if res == .Asked {ss_answer(a, .Other, &w)}
					wrote := plat.file_stamp_id(p).id != before.id && !doc_unsaved(d)
					hist := len(d.undo)
					ss_type(d, "x")
					ok := whole(d) && len(ss_text(d)) == len(BODY) + 1
					ss_chk(bad, wrote && hist == 0 && ok, fmt.tprintf("14 %v: %s, then Ctrl+S (%v, written %v), typed: whole %v", pin, how, res, wrote, ok))
					ss_quit(a)
					os.remove(p)
				}
			}
			{
				// Not edited, and replaced by a file with the same bytes: the one it reads
				// from is gone, so the tab reads the new one. Also while the old one can
				// still be read, because its handle is open.
				plat.file_source_idle_override = 400
				d, p := ss_open(fmt.tprintf("r14i-%v.log", pin), BODY)
				plat.file_source_idle_override = 1
				_ = ss_text(d)
				plat.file_write_atomic(p, transmute([]u8)BODY)
				ss_poll(d)
				same := ss_text(d) == BODY
				ss_type(d, "x")
				ok := whole(d) && len(ss_text(d)) == len(BODY) + 1
				ss_chk(bad, same && ok, fmt.tprintf("14 %v: replaced by its twin: the text %v; typed: whole %v", pin, same, ok))
				ss_close(d)
			}
			{
				// Save As over a large file that a second tab has open.
				ss_store(fmt.tprintf("r14d-%v", pin))
				p2 := ss_path(fmt.tprintf("r14d-%v.log", pin))
				a, o := ss_app_open(p2, BODY)
				app_new_scratch(a)
				d := a.docs[a.active]
				ss_type(d, "new")
				ss_type(o, "x")
				res := save_request(a, d, p2, &w)
				ok := whole(o) && o.modified && len(ss_text(o)) == len(BODY) + 1
				want: Save_Result = .Saved if pin == .Works else .Failed
				ss_chk(bad, res == want && ok, fmt.tprintf("14 %v: Save As over another tab's file with unsaved text: %v, that tab is whole %v; %q", pin, res, ok, a.notice if app_error_active(a) else ""))
				ss_chk(bad, (ss_disk(p2) == "new") == (pin == .Works) , fmt.tprintf("14 %v: ...the file: %d bytes", pin, len(ss_disk(p2))))
				ss_quit(a)
				os.remove(p2)
			}
			{
				// The same, and that tab is clean: it reads the new file.
				ss_store(fmt.tprintf("r14e-%v", pin))
				p2 := ss_path(fmt.tprintf("r14e-%v.log", pin))
				a, o := ss_app_open(p2, BODY)
				app_new_scratch(a)
				d := a.docs[a.active]
				ss_type(d, "new")
				res := save_request(a, d, p2, &w)
				ss_poll(o)
				ss_chk(bad, res == .Saved && ss_text(o) == "new" && !o.modified, fmt.tprintf("14 %v: ...and a clean one reads the new file (%d bytes, unsaved %v)", pin, o.pt.length, o.modified))
				ss_quit(a)
				os.remove(p2)
			}
		}
		ss_pin_set(.Works)
		{
			// A save while the copy is still being made waits for it.
			d, p := ss_open("r14f.log", BODY)
			plat.file_source_pin_hook = proc(fs: ^plat.File_Source, off: int) {time.sleep(5 * time.Millisecond)}
			ss_type(d, "x")
			ss_frame(d)
			running := !plat.file_source_pinned(d.fsrc)
			doc_save(d, p)
			plat.file_source_pin_hook = nil
			doc_undo(d)
			ok := whole(d) && ss_text(d) == BODY
			ss_chk(bad, running && ok, fmt.tprintf("14 saved while the original is being secured (%v), undone: whole %v", running, ok))
			ss_close(d)
		}
		{
			// Not secured, and the new file cannot be read back: the tab says so.
			ss_pin_set(.No_Spool)
			d, p := ss_open("r14g.log", BODY)
			ss_type(d, "x")
			save_commit_hook = proc(path: string) {os.remove(path)}
			doc_save(d, p)
			save_commit_hook = nil
			ss_chk(bad, doc_unsaved(d) && d.modified && d.src_damaged && tab_note_says(d, &ss_t) != "", fmt.tprintf("14 saved, and the file is gone at once: unsaved %v, damaged %v, %q", doc_unsaved(d), d.src_damaged, tab_note_says(d, &ss_t)))
			ss_pin_set(.Works)
			ss_close(d)
		}
	}

	// The same bytes, asked of a file that is too large to read whole: only for a tab
	// that has something to lose, and then byte by byte.
	@(private = "file")
	ss_large_same_part :: proc(bad: ^int) {
		LINE :: "a line of a file over 16 MB, compared in pieces\n"
		body := strings.repeat(LINE, plat.FILE_SOURCE_THRESHOLD / len(LINE) + 1000)
		defer delete(body)
		xbody := strings.concatenate({"x", body})
		defer delete(xbody)
		other := transmute([]u8)strings.clone(xbody)
		defer delete(other)
		other[len(other) / 2] = '#'
		for same in ([]bool{true, false}) {
			theirs := xbody if same else string(other)
			d, p := ss_open(fmt.tprintf("r14h-%v.log", same), body)
			ss_type(d, "x")
			doc_save(d, p)
			// Touched, or one byte changed, while there is something to redo.
			ss_type(d, "y")
			doc_undo(d)
			reloads := doc_reload_count
			ss_write(p, theirs)
			ss_poll(d)
			ss_chk(bad, d.fsrc != nil && len(d.redo) == 1 && d.disk_changed == !same && d.modified == !same && doc_reload_count == reloads && ss_text(d) == xbody, fmt.tprintf("14 over 16 MB, with a redo, the same bytes %v: marked %v, redo %d", same, d.disk_changed, len(d.redo)))
			ss_write(p, xbody)
			ss_poll(d)
			ss_chk(bad, !d.modified && !d.disk_changed, fmt.tprintf("14 ...its own bytes again: unsaved %v", d.modified))
			os.remove(p)
			ss_poll(d)
			gone := doc_unsaved(d)
			ss_write(p, theirs)
			ss_poll(d)
			ss_chk(bad, gone && doc_unsaved(d) == !same && ss_text(d) == xbody, fmt.tprintf("14 over 16 MB, deleted (unsaved %v) and made again, the same bytes %v: unsaved %v", gone, same, doc_unsaved(d)))
			ss_close(d)
			free_all(context.temp_allocator)
		}
	}

	// --- 16: a deleted file that is made again ---------------------------------------------
	@(private = "file")
	ss_remade_part :: proc(bad: ^int) {
		fmt.println("-- 16: a deleted file that is made again: the last copy is not replaced --")
		OLD :: "PRECIOUS\nsecond\n"
		NEW :: "x\n"
		w: plat.Window
		// The frame loop's own order for one report.
		report :: proc(a: ^App, d: ^Document) {
			seen := watch_stamp_of(d)
			now, changed := watch_poll(d.path, seen)
			if changed {watch_report_take(a, d, Watch_Entry{stamp = now, seen = seen}, &ss_t)}
			disk_remade_settle(a)
		}
		open :: proc(name, body: string) -> (a: ^App, d: ^Document, p: string) {
			store := ss_store(name)
			p = fmt.aprintf("%s\\notes.txt", store)
			a, d = ss_app_open(p, body)
			os.remove(p)
			report(a, d)
			session_save(a)
			return
		}
		for ans in ([]string{"show", "keep", "neither"}) {
			a, d, p := open(fmt.tprintf("r16a-%s", ans), OLD)
			defer delete(p)
			ss_write(p, NEW)
			report(a, d)
			acts := a.notice_acts
			ss_chk(bad, ss_text(d) == OLD && doc_unsaved(d) && !d.disk_gone && d.disk_changed && a.notice == "notes.txt was deleted and made again. This tab shows the old text." && a.notice_kind == .Error && a.notice_n_acts == 2 && acts[0].label == "Show the new file" && acts[1].label == "Keep the old text", fmt.tprintf("16 %s: made again: %q, unsaved %v, marked %v, %q [%s] [%s]", ans, ss_text(d), doc_unsaved(d), d.disk_changed, a.notice, acts[0].label, acts[1].label))
			session_save(a)
			bk := ss_disk(fmt.tprintf("%s\\backups\\backup-%d", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator), d.backup_slot - 1))
			ss_chk(bad, bk == OLD, fmt.tprintf("16 %s: ...and the backup stays (%q)", ans, bk))
			switch ans {
			case "show":
				cmd := acts[0].cmd
				notice_next(a)
				command_dispatch(cmd, {}, a, &w, &ss_t, 20)
				ss_chk(bad, question_head(a) == nil && ss_text(d) == NEW && !doc_unsaved(d) && !d.disk_changed, fmt.tprintf("16 Show the new file: one click: %q, unsaved %v", ss_text(d), doc_unsaved(d)))
			case "keep":
				ss_chk(bad, acts[1].cmd == .None, "16 Keep the old text only closes the card")
				notice_next(a)
				res := save_request(a, d, p, &w)
				ss_chk(bad, res == .Asked && ss_disk(p) == NEW && ss_text(d) == OLD, fmt.tprintf("16 ...and Ctrl+S asks (%v)", res))
				ss_answer(a, .Other, &w)
				ss_chk(bad, ss_disk(p) == OLD && !doc_unsaved(d), fmt.tprintf("16 ...saved over it: %q", ss_disk(p)))
			case:
				// The old bytes again: clean, and the card goes.
				ss_write(p, OLD)
				report(a, d)
				ss_chk(bad, !doc_unsaved(d) && a.notice == "", fmt.tprintf("16 the old bytes are back: unsaved %v, the card %q", doc_unsaved(d), a.notice))
			}
			// The tab knows of a file again, whichever way: its next loss is news.
			os.remove(p)
			_, again := ss_poll(d)
			ss_chk(bad, again && d.disk_gone, fmt.tprintf("16 %s: ...deleted once more: reported %v", ans, again))
			ss_quit(a)
		}
		for body in ([]string{OLD, ""}) {
			// The same bytes in a new file; and an empty one (a shell's redirect).
			a, d, p := open(fmt.tprintf("r16b-%d", len(body)), OLD)
			defer delete(p)
			ss_write(p, body)
			report(a, d)
			if body == OLD {
				ss_chk(bad, !doc_unsaved(d) && !d.disk_changed && a.notice == "", fmt.tprintf("16 made again with the same bytes: unsaved %v, card %q", doc_unsaved(d), a.notice))
				ss_append(p, "more\n")
				report(a, d)
				ss_chk(bad, ss_text(d) == OLD + "more\n" && !doc_unsaved(d), fmt.tprintf("16 ...and it is followed: %q", ss_text(d)))
			} else {
				ss_chk(bad, ss_text(d) == OLD && d.disk_changed && a.notice != "", fmt.tprintf("16 an empty file made there: %q, marked %v", ss_text(d), d.disk_changed))
				os.remove(p)
				report(a, d)
				gone := d.disk_gone && a.notice == "" && ss_text(d) == OLD
				ss_write(p, NEW)
				report(a, d)
				ss_chk(bad, gone && ss_text(d) == OLD && a.notice_id == .File_Remade, fmt.tprintf("16 ...gone again: no card (%v); made once more: the card, and %q", gone, ss_text(d)))
			}
			ss_quit(a)
		}
		{
			// The very same file, put back with more lines: it grew.
			store := ss_store("r16c")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, OLD)
			away := fmt.tprintf("%s.away", p)
			os.rename(p, away)
			report(a, d)
			ss_append(away, "third\n")
			os.rename(away, p)
			report(a, d)
			ss_chk(bad, ss_text(d) == OLD + "third\n" && !doc_unsaved(d) && a.notice == "", fmt.tprintf("16 moved away, grown, put back: %q, unsaved %v", ss_text(d), doc_unsaved(d)))
			// A log that rotates: another file, even when it starts with the same text.
			os.rename(p, away)
			report(a, d)
			ss_write(p, OLD + "third\nfourth\n")
			report(a, d)
			ss_chk(bad, ss_text(d) == OLD + "third\n" && d.disk_changed && a.notice_id == .File_Remade, fmt.tprintf("16 another file that starts with the text: %q, marked %v", ss_text(d), d.disk_changed))
			// On a volume that gives no file ID nothing proves that it is the same file.
			doc_reload(d)
			text := ss_text(d)
			d.disk_stamp.vol, d.disk_stamp.id = 0, {}
			os.remove(p)
			report(a, d)
			ss_write(p, strings.concatenate({text, "fifth\n"}, context.temp_allocator))
			report(a, d)
			ss_chk(bad, ss_text(d) == text && d.disk_changed, fmt.tprintf("16 ...and with no file ID to tell: %q, marked %v", ss_text(d), d.disk_changed))
			ss_quit(a)
		}
		{
			// With edits: marked, as any edited tab, and no card that says "the old text".
			a, d, p := open("r16d", OLD)
			defer delete(p)
			ss_type(d, "e")
			ss_write(p, NEW)
			report(a, d)
			ss_chk(bad, ss_text(d) == "e" + OLD && d.disk_changed && doc_edited(d) && a.notice == "", fmt.tprintf("16 an edited tab: %q, marked %v, card %q", ss_text(d), d.disk_changed, a.notice))
			command_dispatch(.Reload, {}, a, &w, &ss_t, 20)
			ss_chk(bad, question_head(a) != nil && question_head(a).kind == .Reload, "16 ...and Reload from disk asks first")
			ss_answer(a, .Cancel, &w)
			ss_quit(a)
		}
		{
			// A rewrite with no "gone" between is an ordinary one, by rename-over too.
			store := ss_store("r16e")
			p := fmt.tprintf("%s\\notes.txt", store)
			a, d := ss_app_open(p, OLD)
			os.remove(p)
			ss_write(p, NEW)
			report(a, d)
			ss_chk(bad, ss_text(d) == NEW && !doc_unsaved(d) && a.notice == "", fmt.tprintf("16 deleted and made again within one poll: %q", ss_text(d)))
			plat.file_write_atomic(p, transmute([]u8)string("by a rename\n"))
			report(a, d)
			ss_chk(bad, ss_text(d) == "by a rename\n" && !doc_unsaved(d), fmt.tprintf("16 replaced by a rename: %q", ss_text(d)))
			ss_quit(a)
		}
		{
			// Two such tabs: one card after the other, and the tab that is closed takes its
			// card along.
			store := ss_store("r16f")
			p1, p2 := fmt.tprintf("%s\\one.txt", store), fmt.tprintf("%s\\two.txt", store)
			a, d1 := ss_app_open(p1, OLD)
			ss_write(p2, OLD)
			app_open_path(a, p2)
			d2 := ss_tab(a, p2)
			for d in ([]^Document{d1, d2}) {os.remove(d.path);report(a, d);ss_write(d.path, NEW);report(a, d)}
			first := a.notice_gen == d1.gen && len(a.notice_wait) == 1
			doc_reload(d2)
			disk_remade_settle(a)
			waiting := len(a.notice_wait)
			doc_reload(d1)
			disk_remade_settle(a)
			ss_chk(bad, first && waiting == 0 && a.notice == "", fmt.tprintf("16 two cards (%v); each goes when its tab is read again (%d waiting, %q)", first, waiting, a.notice))
			ss_quit(a)
		}
		{
			// A large file whose original is secured.
			doc_source_threshold = 1
			defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			store := ss_store("r16g")
			p := fmt.tprintf("%s\\big.log", store)
			body := strings.repeat("a line of a file source, long enough to need blocks\n", 4000, context.temp_allocator)
			a, d := ss_app_open(p, body)
			ss_type(d, "x")
			doc_save(d, p)
			os.remove(p)
			report(a, d)
			ss_write(p, NEW)
			report(a, d)
			full := ss_text(d) == strings.concatenate({"x", body}, context.temp_allocator)
			ss_chk(bad, full && d.disk_changed && a.notice_id == .File_Remade, fmt.tprintf("16 a large file that is secured: the text stays %v, marked %v", full, d.disk_changed))
			ss_quit(a)
		}
	}

	// --- 17: a file that was away at the close ------------------------------------------------
	//
	// A network share that dropped: the tab was the last copy, and its text is in a
	// backup. The file is there again, unchanged: nothing is unsaved, and it is followed.
	@(private = "file")
	ss_away_part :: proc(bad: ^int) {
		fmt.println("-- 17: a file that was away at the close and comes back unchanged --")
		Kind :: struct {
			name: string,
			enc:  base.Encoding,
			bom:  bool,
		}
		kinds := []Kind{{"UTF-8", .UTF8, false}, {"UTF-8 with a mark", .UTF8, true}, {"UTF-16", .UTF16LE, true}, {"Windows-1252", .CP1252, false}}
		TEXT :: "first liné\nsecond\n"
		for k, i in kinds {
			for end in ([]string{"exit", "crash", "kill", "tear-off"}) {
				for when_back in ([]string{"before the start", "after the start", "other text"}) {
					raw := string(base.encode_from_utf8(transmute([]u8)string(TEXT), k.enc, k.bom, context.temp_allocator))
					store := ss_store(fmt.tprintf("r17-%d-%s-%d", i, end, when_back[0]))
					p := fmt.tprintf("%s\\f.txt", store)
					away := fmt.tprintf("%s.away", p)
					a, d := ss_app_open(p, raw)
					os.rename(p, away)
					ss_poll(d)
					unsaved := doc_unsaved(d)
					if when_back == "other text" {ss_write(away, strings.concatenate({raw[:len(raw) - 2], raw}, context.temp_allocator))}
					n: ^Document
					b: ^App
					switch end {
					case "exit", "kill":
						session_save(a, end == "kill", time.tick_now())
					case "crash":
						ss_crash(a)
					case:
						hp := handover_path()
						handover_write(d, hp)
						h, _ := handover_read(hp, context.temp_allocator)
						h.content = slice.clone(h.content)
						n = new(Document)
						doc_from_handover(n, &h)
					}
					ss_quit(a)
					if when_back != "after the start" {os.rename(away, p)}
					if n == nil {
						b = ss_start()
						n = ss_tab(b, p)
					}
					if n == nil {
						ss_chk(bad, false, fmt.tprintf("17 %s, %s, back %s: no tab", k.name, end, when_back))
						continue
					}
					if when_back == "after the start" {
						ss_poll(n)
						unsaved = unsaved && doc_unsaved(n) && ss_text(n) == TEXT
						os.rename(away, p)
					}
					ss_poll(n)
					ok := unsaved && ss_text(n) == TEXT && doc_unsaved(n) == (when_back == "other text")
					if ok && when_back != "other text" {
						more := string(base.encode_from_utf8(transmute([]u8)string("third\n"), k.enc, false, context.temp_allocator))
						ss_append(p, more)
						ss_poll(n)
						ok = ss_text(n) == TEXT + "third\n" && !doc_unsaved(n)
					}
					if !ok || (end == "exit" && when_back != "after the start") {
						ss_chk(bad, ok, fmt.tprintf("17 %s, %s, back %s: %q, unsaved %v (while away %v)", k.name, end, when_back, ss_text(n), doc_unsaved(n), unsaved))
					}
					if b != nil {ss_quit(b)} else {
						doc_close(n)
						free(n)
					}
				}
			}
		}
	}

	// --- 18: the watcher and Newtpad's own saves ------------------------------------------------
	@(private = "file")
	ss_watcher_part :: proc(bad: ^int) {
		fmt.println("-- 18: the watcher while the file is replaced --")
		store := ss_store("r18")
		p := fmt.aprintf("%s\\f.txt", store) // the loop below frees the temp memory
		defer delete(p)
		{
			// The report the worker makes between the old file and the new one, taken after
			// the save, as the frame loop does.
			a, d := ss_app_open(p, "ours\n")
			c := Watch_Entry{seen = watch_stamp_of(d)}
			before := watch_report_current(d, c)
			ss_type(d, "x")
			doc_save(d, p)
			ss_chk(bad, before && !watch_report_current(d, c), "18 \"gone\", seen in the middle of the tab's own save, is not taken")
			c = Watch_Entry{seen = watch_stamp_of(d)}
			doc_reload(d)
			ss_chk(bad, watch_report_current(d, c), "18 ...a report about what the tab knows is")
			ss_quit(a)
		}
		// The real worker, as fast as it goes, against the real save.
		w := new(Watcher)
		w.interval_ms = 1
		a, d := ss_app_open(p, "ours\n")
		watcher_start(w)
		plat.atomic_flush_skip = true
		found: [dynamic]Watch_Entry
		take :: proc(w: ^Watcher, a: ^App, d: ^Document, found: ^[dynamic]Watch_Entry) -> (gone, other: int) {
			watcher_publish(w, a)
			watcher_take(w, found)
			for c in found {
				if watch_report_take(a, d, c, &ss_t) {
					if !c.stamp.ok {gone += 1} else {other += 1}
				}
				delete(c.path)
			}
			clear(found)
			return
		}
		gone, other, saves := 0, 0, 0
		t0 := time.tick_now()
		for time.tick_since(t0) < 1500 * time.Millisecond {
			ss_type(d, "x")
			if doc_save(d, p) {saves += 1}
			g, o := take(w, a, d, &found)
			gone += g
			other += o
			free_all(context.temp_allocator)
		}
		ss_chk(bad, gone == 0 && other == 0 && !d.disk_changed && !d.disk_gone, fmt.tprintf("18 %d of the tab's own saves under a watcher that looks all the time: %d reports of a deletion, %d of a change", saves, gone, other))
		// Another program that deletes the file and makes it again a moment later. A round
		// in which this machine took longer over that than the worker waits says nothing.
		w.interval_ms = WATCH_GONE_AGAIN_MS
		gone, other = 0, 0
		quick, slow := 0, 0
		for quick < 4 && slow < 12 {
			t1 := time.tick_now()
			os.remove(p)
			time.sleep(40 * time.Millisecond)
			ss_write(p, fmt.tprintf("theirs %d %s\n", quick, strings.repeat(".", quick + slow, context.temp_allocator)))
			away := time.tick_since(t1)
			g, o := 0, 0
			t1 = time.tick_now()
			for time.tick_since(t1) < 700 * time.Millisecond {
				g1, o1 := take(w, a, d, &found)
				g += g1
				o += o1
				time.sleep(5 * time.Millisecond)
			}
			if away > 150 * time.Millisecond {
				slow += 1
				doc_reload(d)
				continue
			}
			quick += 1
			gone += g
			other += o
		}
		ss_chk(bad, quick == 4 && gone == 0 && other >= 4 && ss_text(d) == ss_disk(p) && !doc_unsaved(d), fmt.tprintf("18 another program deletes and makes the file again, %d times: %d deletions, %d changes, the tab holds the new file %v", quick, gone, other, ss_text(d) == ss_disk(p)))
		gone = 0
		os.remove(p)
		t1 := time.tick_now()
		for gone == 0 && time.tick_since(t1) < 5 * time.Second {
			g, _ := take(w, a, d, &found)
			gone += g
			time.sleep(5 * time.Millisecond)
		}
		ss_chk(bad, gone == 1 && d.disk_gone, fmt.tprintf("18 a file that stays away is said to be gone, once (%d)", gone))
		t1 = time.tick_now()
		watcher_stop(w)
		stopped := time.duration_milliseconds(time.tick_since(t1))
		ss_chk(bad, stopped < 100, fmt.tprintf("18 the watcher stops at once (%.1f ms)", stopped))
		plat.atomic_flush_skip = false
		delete(found)
		free(w)
		ss_quit(a)
	}

	// --- 19: a tab whose file is gone counts wherever unsaved text counts --------------------------
	@(private = "file")
	ss_counts_part :: proc(bad: ^int) {
		fmt.println("-- 19: a tab whose file is gone counts wherever unsaved text counts --")
		TEXT :: "the only copy\n"
		{
			// session.txt cannot be written: what only the store would hold is marked.
			store := ss_store("r19a")
			a, d := ss_app_open(fmt.tprintf("%s\\f.txt", store), TEXT)
			session_txt_held_flag(a)
			before := d.backup_failed
			os.remove(d.path)
			ss_poll(d)
			session_txt_held_flag(a)
			ss_chk(bad, !before && d.backup_failed, fmt.tprintf("19 a held session.txt: marked %v, and with the file there %v", d.backup_failed, before))
			ss_quit(a)
		}
		{
			// More tabs than a session reopens: the journal of a crash still has it.
			store := ss_store("r19b")
			a := new(App)
			a.settings.restore_session = true
			app_new_scratch(a)
			for i in 0 ..< MAX_SESSION_TABS + 1 {
				p := fmt.tprintf("%s\\t%d.txt", store, i)
				ss_write(p, "in its file\n")
				app_open_path(a, p)
			}
			p := fmt.tprintf("%s\\last.txt", store)
			ss_write(p, TEXT)
			app_open_path(a, p)
			d := ss_tab(a, p)
			os.remove(p)
			ss_poll(d)
			ok := ss_crash(a)
			ss_quit(a)
			b := ss_start()
			held := 0
			for x in b.docs {if x != nil && ss_text(x) == TEXT {held += 1}}
			ss_chk(bad, ok && held == 1, fmt.tprintf("19 a crash with %d tabs, the last one's file gone: its text is back in %d tab(s)", MAX_SESSION_TABS + 2, held))
			ss_quit(b)
		}
		{
			// The encoding that a load found is the one that is saved: another one for the
			// same letters is a change, and the first one again is none.
			d, p := ss_open("r19d.txt", "caf\xe9 au lait, cr\xe8me br\xfbl\xe9e\n")
			opened := d.enc == .CP1252 && !doc_unsaved(d)
			doc_set_encoding(d, .UTF8)
			changed := doc_unsaved(d) && doc_edited(d)
			doc_set_encoding(d, .CP1252)
			back := !doc_unsaved(d)
			doc_set_encoding(d, .UTF8)
			doc_save(d, p)
			ss_chk(bad, opened && changed && back && !doc_unsaved(d) && ss_disk(p) == ss_text(d), fmt.tprintf("19 a Windows-1252 file (%v) set to UTF-8: unsaved %v; set back: unsaved %v; saved as UTF-8: unsaved %v", opened, changed, !back, doc_unsaved(d)))
			ss_close(d)
		}
	}

	// --- 20: the first edit of a clean large tab ---------------------------------------------
	//
	// A tab that nobody edited reads its text from the file, and the file can be gone when
	// the first key comes: replaced, rewritten, deleted, and the watcher has not looked, or
	// has nothing to say (the same size and time). That key must not make a tab of gaps.
	// Checked for every way in, because each takes its offsets in its own place.
	@(private = "file")
	SS_L :: "a line of a large file, which is read in blocks of 64 KB\n"
	@(private = "file")
	SS_T :: "THE OTHER PROGRAM'S LINE, JUST AS LONG AS THE ONE BEFORE\n"
	#assert(len(SS_L) == len(SS_T))

	// Another file at `p`, with the same size and the same time.
	@(private = "file")
	ss_twin :: proc(p, body: string) -> bool {
		was := plat.file_stamp(p)
		st, err := os.stat(p, context.temp_allocator)
		if err != nil {return false}
		tmp := fmt.tprintf("%s.twin", p)
		ss_write(tmp, body)
		os.change_times(tmp, st.modification_time, st.modification_time)
		if os.rename(tmp, p) != nil {return false}
		return plat.file_stamp_same(plat.file_stamp(p), was)
	}

	// What the frame's end does for the next frame.
	@(private = "file")
	ss_next_frame :: proc(a: ^App) {
		if d := app_active(a); d != nil {ss_frame(d)}
		disk_remade_settle(a)
		a.typed.gen = 0 // the typing has paused
	}

	@(private = "file")
	ss_first_edit_part :: proc(bad: ^int) {
		fmt.println("-- 20: the first edit of a clean large tab whose file is gone --")
		doc_source_threshold = 1
		plat.file_source_idle_override = 1
		defer {
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			plat.file_source_idle_override = 0
			ss_pin_set(.Works)
		}
		N :: 160000 // more than the block cache holds
		MINE := strings.repeat(SS_L, N)
		THEIRS := strings.repeat(SS_T, N)
		defer {delete(MINE);delete(THEIRS)}
		store := ss_store("r20")
		w: plat.Window
		whole :: proc(d: ^Document) -> bool {
			ss_handle_gone(d)
			zeros := strings.index_byte(ss_text(d), 0) >= 0
			ss_frame(d)
			return !zeros && !d.src_damaged && !d.recovered && !d.pt.fault
		}

		// Every way to edit. `prep` readies the tab (a rectangle, a search); then the file
		// is replaced; then `act` runs twice, a frame apart.
		Route :: struct {
			name: string,
			ext:  string,
			prep: proc(a: ^App, d: ^Document),
			act:  proc(a: ^App, d: ^Document, w: ^plat.Window),
			cmd:  Command_Id, // act == nil: this command
			sure: bool, // the second act must have edited
		}
		routes: [dynamic]Route // the loop below frees the temp memory
		defer delete(routes)
		append(&routes, Route{name = "typing", sure = true, act = proc(a: ^App, d: ^Document, w: ^plat.Window) {
			for r in "MY NOTES" {editor_input_rune(a, d, &ss_t, r)}
		}})
		column := proc(a: ^App, d: ^Document) {block_set_from_points(d, &ss_t, 0, 1, 2 * len(SS_L), 1)}
		append(&routes, Route{name = "a column edit", prep = column, act = proc(a: ^App, d: ^Document, w: ^plat.Window) {editor_input_rune(a, d, &ss_t, 'c')}, sure = true})
		append(&routes, Route{name = "a column delete", prep = column, cmd = .Delete_Fwd})
		append(&routes, Route{name = "a column cut", prep = column, cmd = .Cut})
		search := proc(a: ^App, d: ^Document) {
			find_open(d, true)
			clear(&d.find.query)
			append(&d.find.query, 'l') // in both files
			clear(&d.find.replace)
			append(&d.find.replace, "##")
			find_invalidate(d)
			find_wait(d)
			d.find.field = 1
		}
		append(&routes, Route{name = "Replace", prep = search, cmd = .Find_Replace_One})
		append(&routes, Route{name = "Enter in the replace field", prep = search, cmd = .Find_Confirm})
		append(&routes, Route{name = "a preview checkbox", ext = "md", prep = proc(a: ^App, d: ^Document) {}, act = proc(a: ^App, d: ^Document, w: ^plat.Window) {
			g_md_task_click, g_md_task_done = 0, true
			command_dispatch(.Md_Toggle_Task, {}, a, w, &ss_t, 20)
		}})
		// The table's own ways to write (table_cell.odin, table_write.odin).
		grid := proc(a: ^App, d: ^Document) {
			d.table, d.table_delim, d.table_cols = true, ' ', 5
			table_cur_put(d, {p = len(SS_L), col = 1})
		}
		grid_block := proc(a: ^App, d: ^Document) {
			d.table, d.table_delim, d.table_cols = true, ' ', 5
			table_cur_put(d, {p = len(SS_L), col = 1})
			table_block_set(d, 2 * len(SS_L), 2)
		}
		append(&routes, Route{name = "typing in the table", ext = "csv", prep = grid, sure = true, act = proc(a: ^App, d: ^Document, w: ^plat.Window) {
			for r in "MY" {table_char(a, d, r, 20)}
			menu_init(&a.menu)
			table_field_key(a, d, {key = .Enter}, 20)
		}})
		append(&routes, Route{name = "a cell deleted", ext = "csv", prep = grid, cmd = .Delete_Fwd, sure = true})
		append(&routes, Route{name = "a cell pasted", ext = "csv", prep = grid, cmd = .Paste, sure = true})
		append(&routes, Route{name = "a block deleted", ext = "csv", prep = grid_block, cmd = .Delete_Fwd, sure = true})
		append(&routes, Route{name = "a block cut", ext = "csv", prep = grid_block, cmd = .Cut, sure = true})
		append(&routes, Route{name = "a block pasted", ext = "csv", prep = grid_block, sure = true, act = proc(a: ^App, d: ^Document, w: ^plat.Window) {
			plat.drive_clip_set("P\tQ\r\nR\tS")
			command_dispatch(.Paste, {}, a, w, &ss_t, 20)
		}})
		edits := 0
		for c in Command_Id {
			if !command_edits_text(c) {continue}
			edits += 1
			if c == .Find_Replace_One || c == .Find_Replace_All || c == .Find_Confirm || c == .Md_Toggle_Task {continue} // above, and part 21
			append(&routes, Route{cmd = c, sure = c == .Paste || c == .Insert_Newline || c == .Insert_Tab || c == .Delete_Fwd || c == .Duplicate_Line || c == .Delete_Line || c == .Delete_Word_Fwd || c == .Insert_Time_Date})
		}
		// Named here, one by one: a loop over the list cannot miss what is not in it.
		unknown := 0
		for c in ([]Command_Id{
			.Backspace, .Delete_Fwd, .Delete_Word_Back, .Insert_Newline, .Insert_Tab, .Undo, .Redo, .Cut, .Paste, .Move_Line_Up, .Move_Line_Down,
			.Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines, .Unwrap_Lines, .Reflow_Paragraph, .Eol_LF, .Eol_CRLF, .History_Jump,
			.Find_Replace_One, .Find_Replace_All, .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case,
			.Trim_Trailing_Whitespace, .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252, .Format_Document, .Md_Toggle_Task, .Find_Confirm, .Replace_Undo,
			.Delete_Word_Fwd, .Insert_Time_Date,
		}) {
			if !command_edits_text(c) {
				unknown += 1
				ss_chk(bad, false, fmt.tprintf("20 %v is not known as an edit", c))
			}
		}
		shown := 0
		g_edit_unchecked = 0
		for r, i in routes {
			ext := r.ext if r.ext != "" else "log"
			p := fmt.aprintf("%s\\r20-%d.%s", store, i, ext)
			defer delete(p)
			head := "- [ ] a task of the same length as a line of the other two\n" if ext == "md" else ""
			mine := strings.concatenate({head, MINE}, context.temp_allocator) if head != "" else MINE
			theirs := strings.concatenate({head, THEIRS}, context.temp_allocator) if head != "" else THEIRS
			a, d := ss_app_open(p, mine)
			plat.drive_clip_set("PASTED")
			if r.prep != nil {r.prep(a, d)}
			ss_handle_gone(d)
			fixture := d.fsrc != nil && !plat.file_source_pinned(d.fsrc) && ss_twin(p, theirs)
			go :: proc(a: ^App, d: ^Document, r: Route, w: ^plat.Window) {
				if r.act != nil {r.act(a, d, w)} else {command_dispatch(r.cmd, {}, a, w, &ss_t, 20)}
			}
			go(a, d, r, &w)
			first := whole(d) && !d.modified && ss_text(d) == theirs
			note := a.notice_id == .Source_Reread
			ss_next_frame(a)
			if r.prep != nil {r.prep(a, d)}
			go(a, d, r, &w)
			second := whole(d) && (!r.sure || (d.modified && ss_text(d) != theirs))
			ok := fixture && first && note && second
			if !ok {shown += 1}
			name := r.name if r.name != "" else fmt.tprintf("%v", r.cmd)
			if !ok && shown <= 12 {ss_chk(bad, false, fmt.tprintf("20 %s: fixture %v; the other file is read and nothing in it changed %v, said %v; again: whole and done %v (damaged %v, %d bytes)", name, fixture, first, note, second, d.src_damaged, d.pt.length))} else if !ok {bad^ += 1}
			ss_quit(a)
			os.remove(p)
			free_all(context.temp_allocator)
		}
		ss_chk(bad, shown == 0 && edits == 38 && unknown == 0, fmt.tprintf("20 every way to edit (%d commands and the rest; a new one goes into the list above), the file replaced before it: %d of them left gaps, landed in the other text or said nothing", edits, shown))
		ss_chk(bad, g_edit_unchecked == 0, fmt.tprintf("20 ...and no edit of an unsecured text began unchecked (%d)", g_edit_unchecked))
	}

	@(private = "file")
	ss_first_edit_more_part :: proc(bad: ^int) {
		fmt.println("-- 21: ...in every tab at once, in a cell, and what the file can do --")
		doc_source_threshold = 1
		plat.file_source_idle_override = 1
		defer {
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			plat.file_source_idle_override = 0
			ss_pin_set(.Works)
			plat.file_source_pin_hook = nil
			plat.drive_not_fixed_test = false
		}
		N :: 160000
		MINE := strings.repeat(SS_L, N)
		THEIRS := strings.repeat(SS_T, N)
		XMINE := strings.concatenate({"x", MINE})
		defer {delete(MINE);delete(THEIRS);delete(XMINE)}
		w: plat.Window
		whole :: proc(d: ^Document) -> bool {
			ss_handle_gone(d)
			zeros := strings.index_byte(ss_text(d), 0) >= 0
			ss_frame(d)
			return !zeros && !d.src_damaged && !d.recovered && !d.pt.fault
		}
		{
			// Replace in all tabs: one tab's file is replaced while the question shows.
			store := ss_store("r21a")
			p1, p2 := fmt.tprintf("%s\\one.log", store), fmt.tprintf("%s\\two.log", store)
			a, d1 := ss_app_open(p1, MINE)
			ss_write(p2, MINE)
			app_open_path(a, p2)
			d2 := ss_tab(a, p2)
			ss_index(d2)
			find_open(d2, true)
			clear(&d2.find.query)
			append(&d2.find.query, "a large file")
			append(&d2.find.replace, "##")
			find_all_toggle(a)
			find_invalidate(d2)
			find_wait(d2)
			replace_tabs_ask(a, d2)
			asked := question_head(a) != nil && question_head(a).kind == .Replace_Tabs
			ss_handle_gone(d1)
			ss_twin(p1, THEIRS)
			ss_answer(a, .Primary, &w)
			for i := 0; i < 2000 && question_head(a) == nil; i += 1 { // it asks when all are counted
				ss_index(d1)
				find_merge(d2)
				find_all_tick(a)
				time.sleep(time.Millisecond)
			}
			again := question_head(a) != nil && question_head(a).kind == .Replace_Tabs
			untouched := !d1.modified && !d2.modified && whole(d1) && ss_text(d1) == THEIRS
			ss_chk(bad, asked && again && untouched, fmt.tprintf("21 Replace in all tabs (asked %v), one file replaced meanwhile: asked again %v, nothing changed %v", asked, again, untouched))
			// And between the answer and that tab's turn (the search of the tab before it can
			// take a while): it is left alone, and the count says that not all is done.
			ss_next_frame(a)
			ss_index(d1)
			ss_handle_gone(d1)
			ss_twin(p1, MINE)
			find_count_stop(d1) // not counted, as when its turn comes in the middle of a count
			all := find_all_replace_all(a)
			tabs, complete := all.tabs, all.refused == ""
			ss_chk(bad, !d1.modified && d2.modified && tabs == 1 && !complete && whole(d1) && whole(d2), fmt.tprintf("21 ...replaced again before its turn: %d tab done, all of it %v, that tab untouched %v", tabs, complete, !d1.modified))
			ss_quit(a)
			os.remove(p1)
			os.remove(p2)
			free_all(context.temp_allocator)
		}
		CSV_L :: "name of the thing,another column,12345,a last cell\n"
		CSV_T :: "name of the thing,another column,99999,a last cell\n"
		CMINE := strings.repeat(CSV_L, 180000)
		CTHEIRS := strings.repeat(CSV_T, 180000)
		defer {delete(CMINE);delete(CTHEIRS)}
		for how in ([]string{"the same bytes", "other bytes", "deleted", "seen by the watcher"}) {
			// A cell of the grid, typed into, and closed by a click elsewhere.
			store := ss_store(fmt.tprintf("r21b-%d", len(how)))
			p := fmt.tprintf("%s\\big.csv", store)
			a, d := ss_app_open(p, CMINE)
			d.table = true
			val :: "another column"
			fs := len(CSV_L) + len("name of the thing,")
			fe := fs + len(val)
			ok := ss_text(d)[fs:fe] == val
			table_edit_start(d, 1, 1, fs, fe, val)
			for r in "TYPED" {table_edit_rune(d, r)}
			ss_handle_gone(d)
			want := strings.concatenate({CMINE[:fe], "TYPED", CMINE[fe:]}, context.temp_allocator)
			switch how {
			case "other bytes":
				ss_twin(p, CTHEIRS)
			case "deleted":
				os.remove(p)
			case "seen by the watcher":
				plat.file_write_atomic(p, transmute([]u8)CMINE)
				ss_poll(d)
			case:
				ss_twin(p, CMINE)
			}
			table_edit_settle(d)
			switch how {
			case "other bytes":
				ss_chk(bad, ok && whole(d) && ss_text(d) == CTHEIRS && !d.modified, fmt.tprintf("21 a cell, the file replaced by %s: the cell is not written into the other line", how))
			case "deleted":
				kept := string(d.table_edit_buf[:])
				ss_chk(bad, ok && !d.modified && d.table_editing && kept == strings.concatenate({val, "TYPED"}, context.temp_allocator), fmt.tprintf("21 a cell, the file deleted: nothing is written, the cell stays open (%v) with %q", d.table_editing, kept))
				ss_write(p, CMINE)
				table_edit_settle(d)
				ss_chk(bad, whole(d) && ss_text(d) == want && d.modified, "21 ...the file is back: written")
			case:
				ss_chk(bad, ok && whole(d) && ss_text(d) == want && d.modified && !d.disk_changed, fmt.tprintf("21 a cell, the file replaced, %s: written (%v), marked %v", how, ss_text(d) == want, d.disk_changed))
			}
			table_lost_tick(a) // the frame ends
			ss_quit(a)
			os.remove(p)
			free_all(context.temp_allocator)
		}
		for how in ([]string{"deleted", "replaced"}) {
			// The old file can still be read for a moment, through the handle of the last
			// scroll. It is gone all the same.
			plat.file_source_idle_override = 400
			store := ss_store(fmt.tprintf("r21k-%s", how))
			p := fmt.tprintf("%s\\big.log", store)
			a, d := ss_app_open(p, MINE)
			plat.file_source_idle_override = 1
			_ = ss_text(d)
			open := plat.file_source_handle_open(d.fsrc)
			if how == "deleted" {os.remove(p)} else {plat.file_write_atomic(p, transmute([]u8)THEIRS)}
			editor_input_rune(a, d, &ss_t, 'x')
			ss_chk(bad, open && !d.modified && a.edits_dropped && (how == "deleted" || (whole(d) && ss_text(d) == THEIRS)), fmt.tprintf("21 %s while a handle on it is open (%v), then a key: not taken, %q", how, open, a.notice))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		for how, i in ([]string{"deleted", "emptied", "rewritten", "rewritten to the same length", "grown", "rotated"}) {
			// Any size and time, and the key comes before the watcher looks.
			store := ss_store(fmt.tprintf("r21c-%d", i))
			p := fmt.tprintf("%s\\big.log", store)
			a, d := ss_app_open(p, MINE)
			ss_handle_gone(d)
			LINE :: "one more line\n"
			want, first := "", true // is the first key taken?
			switch how {
			case "deleted":
				os.remove(p)
				want, first = "", false
			case "emptied":
				ss_write(p, "")
				want, first = "", false
			case "rewritten":
				ss_write(p, THEIRS[:len(THEIRS) - len(SS_T)])
				want, first = THEIRS[:len(THEIRS) - len(SS_T)], false
			case "rewritten to the same length":
				ss_write(p, THEIRS)
				want, first = THEIRS, false
			case "grown":
				ss_append(p, LINE)
				want = strings.concatenate({XMINE, LINE}, context.temp_allocator)
			case "rotated":
				os.rename(p, fmt.tprintf("%s.1", p))
				ss_write(p, LINE)
				want = XMINE
			}
			editor_input_rune(a, d, &ss_t, 'x')
			if how == "deleted" {
				ss_chk(bad, !d.modified && a.notice_id == .Source_Gone, fmt.tprintf("21 %s, then a key: not taken (unsaved %v), said: %q", how, d.modified, a.notice))
				ss_next_frame(a)
				ss_write(p, "back\n")
				editor_input_rune(a, d, &ss_t, 'x')
				ss_next_frame(a)
				editor_input_rune(a, d, &ss_t, 'x')
				ss_chk(bad, ss_text(d) == "xback\n" && d.modified, fmt.tprintf("21 ...there again: read, and the next key is taken (%d bytes)", d.pt.length))
			} else {
				ss_chk(bad, whole(d) && ss_text(d) == want && d.modified == first && (a.notice_id == .Source_Reread) == !first, fmt.tprintf("21 %s, then a key: whole, the key taken %v, said %v", how, d.modified, a.notice_id == .Source_Reread))
			}
			if how == "rotated" {
				ss_poll(d)
				ss_chk(bad, d.disk_changed && whole(d) && ss_text(d) == want, fmt.tprintf("21 ...then the watcher marks it (%v), and the text stays", d.disk_changed))
			}
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		{
			// The same bytes in another file, with the same size and time but its own ID: not
			// provably the same, so the key is dropped. A tab switch and a key in one frame:
			// the drop holds for the frame, and only for it.
			store := ss_store("r21d")
			p := fmt.tprintf("%s\\big.log", store)
			a, d := ss_app_open(p, MINE)
			ss_handle_gone(d)
			ss_twin(p, MINE)
			command_dispatch(.Insert_Newline, {}, a, &w, &ss_t, 20)
			dropped := a.edits_dropped && !d.modified
			editor_input_rune(a, d, &ss_t, 'x')
			command_dispatch(.Delete_Fwd, {}, a, &w, &ss_t, 20)
			same := ss_text(d) == MINE && !d.modified
			ss_next_frame(a)
			editor_input_rune(a, d, &ss_t, 'x')
			ss_chk(bad, dropped && same && ss_text(d) == XMINE && whole(d), fmt.tprintf("21 the rest of the frame is dropped too (%v, %v), the next one edits", dropped, same))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		for pin in Ss_Pin {
			for how, i in ([]string{"emptied", "deleted"}) {
				// Save As, and then the OLD file goes. The new one is whole, nobody touched it,
				// and the watcher has nothing to say about it, however long it takes.
				for prep in ([]string{"", "edited", "undone"}) {
					ss_pin_set(pin)
					store := ss_store(fmt.tprintf("r21e-%v-%d-%d", pin, i, len(prep)))
					p, q := fmt.tprintf("%s\\A.log", store), fmt.tprintf("%s\\B.log", store)
					a, d := ss_app_open(p, MINE)
					if prep != "" {editor_input_rune(a, d, &ss_t, 'x')}
					if prep == "undone" {doc_undo(d)}
					body := XMINE if prep == "edited" else MINE
					res := save_request(a, d, q, &w)
					kept := prep == "" || len(d.undo) + len(d.redo) == 1
					ss_index(d)
					ss_handle_gone(d)
					if how == "emptied" {ss_write(p, "")} else {os.remove(p)}
					_, dirty := ss_poll(d)
					still := whole(d) && ss_text(d) == body && !d.modified && !dirty
					editor_input_rune(a, d, &ss_t, 'n')
					taken := len(ss_text(d)) == len(body) + 1 && d.modified && whole(d)
					ok := res == .Saved && ss_disk(q) == body && still && taken && kept == (pin == .Works || prep == "")
					if !ok || (pin == .Works && how == "emptied") {
						ss_chk(bad, ok, fmt.tprintf("21 %v: %s Save As B, A %s: B whole and clean %v; a key: taken, whole %v; the history %v", pin, prep if prep != "" else "untouched,", how, still, taken, kept))
					}
					ss_quit(a)
					free_all(context.temp_allocator)
				}
			}
		}
		ss_pin_set(.Works)
		{
			// Save As to a share: the new file is not read back (it would be read whole); the
			// old one is copied on the side, and the text is Newtpad's own soon after.
			store := ss_store("r21f")
			p, q := fmt.tprintf("%s\\A.log", store), fmt.tprintf("%s\\B.log", store)
			a, d := ss_app_open(p, MINE)
			reloads := doc_reload_count
			plat.drive_not_fixed_test = true
			save_request(a, d, q, &w)
			plat.drive_not_fixed_test = false
			none := doc_reload_count == reloads && d.fsrc != nil
			pinned :: proc(d: ^Document) -> bool {return d.fsrc != nil && plat.file_source_pinned(d.fsrc)}
			for k := 0; k < 300 && !pinned(d); k += 1 {time.sleep(10 * time.Millisecond)}
			os.remove(p)
			editor_input_rune(a, d, &ss_t, 'x')
			ss_chk(bad, none && pinned(d) && doc_reload_count == reloads && whole(d) && ss_text(d) == XMINE, fmt.tprintf("21 Save As to another kind of drive: not read back %v, secured %v; the old file deleted, a key: whole", none, pinned(d)))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		for how in ([]string{"a key", "a column edit"}) {
			// ...and when it cannot be copied (no spool): the old file goes, and the new one is
			// exactly the one that was written. The same bytes, so a key keeps its place. A
			// rectangle is gone with the reload, and its key would land at the caret.
			store := ss_store(fmt.tprintf("r21l-%d", len(how)))
			p, q := fmt.tprintf("%s\\A.log", store), fmt.tprintf("%s\\B.log", store)
			a, d := ss_app_open(p, MINE)
			plat.drive_not_fixed_test = true
			ss_pin_set(.No_Spool)
			save_request(a, d, q, &w)
			plat.drive_not_fixed_test = false
			ss_handle_gone(d)
			os.remove(p)
			d.cursor, d.anchor = len(SS_L), len(SS_L)
			if how == "a column edit" {block_set_from_points(d, &ss_t, 0, 1, 2 * len(SS_L), 1)}
			editor_input_rune(a, d, &ss_t, 'x')
			ss_pin_set(.Works)
			kept := how == "a key"
			text := ss_text(d)
			ok := whole(d) && d.modified == kept && len(text) == len(MINE) + (1 if kept else 0) && (!kept || text[len(SS_L)] == 'x')
			ss_chk(bad, ok, fmt.tprintf("21 Save As to another kind of drive, nothing secured, the old file deleted, %s: read back whole, taken %v", how, d.modified))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		{
			// Newtpad's own Save As over a file that is open and clean in another tab, and a
			// key there before any look.
			store := ss_store("r21g")
			p := fmt.tprintf("%s\\big.log", store)
			a, o := ss_app_open(p, MINE)
			app_new_scratch(a)
			n := a.docs[a.active]
			ss_type(n, "small")
			res := save_request(a, n, p, &w)
			editor_input_rune(a, o, &ss_t, 'x')
			ss_chk(bad, res == .Saved && whole(o) && ss_text(o) == "xsmall" && !a.edits_dropped, fmt.tprintf("21 Save As over a file that is clean in another tab: that tab reads it at once, and takes a key (%d bytes)", o.pt.length))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		{
			// F2. The text is in Newtpad's hands, and the file has other bytes under the same
			// size, time and ID: Ctrl+S writes.
			store := ss_store("r21h")
			p := fmt.tprintf("%s\\big.log", store)
			a, d := ss_app_open(p, MINE)
			editor_input_rune(a, d, &ss_t, 'x')
			save_request(a, d, p, &w)
			st, _ := os.stat(p, context.temp_allocator)
			f, _ := os.open(p, os.O_WRONLY)
			os.write(f, transmute([]u8)string("EVIL"))
			os.close(f)
			os.change_times(p, st.modification_time, st.modification_time)
			hidden := plat.file_stamp_same(plat.file_stamp_id(p), d.disk_stamp) && ss_disk(p) != XMINE
			res := save_request(a, d, p, &w)
			ss_chk(bad, hidden && res == .Saved && ss_disk(p) == XMINE, fmt.tprintf("21 other bytes under the old stamp (%v): Ctrl+S (%v) puts the text back %v", hidden, res, ss_disk(p) == XMINE))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		{
			// F3. A second tab with nothing but a redo keeps it when Save As takes its file.
			// The copy is slow, so only the wait for it can save it.
			store := ss_store("r21i")
			p := fmt.tprintf("%s\\big.log", store)
			a, o := ss_app_open(p, MINE)
			editor_input_rune(a, o, &ss_t, 'x')
			doc_undo(o)
			app_new_scratch(a)
			n := a.docs[a.active]
			ss_type(n, "small")
			plat.file_source_pin_hook = proc(fs: ^plat.File_Source, off: int) {time.sleep(time.Millisecond)}
			res := save_request(a, n, p, &w)
			plat.file_source_pin_hook = nil
			ss_poll(o)
			redo := len(o.redo)
			doc_redo(o)
			ss_chk(bad, res == .Saved && redo == 1 && whole(o) && ss_text(o) == XMINE, fmt.tprintf("21 Save As over the file of a tab with only a redo: it keeps it (%d), and the text is whole", redo))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
		{
			// F3. The file was rotated and could not be read (another program held it): the tab
			// is marked and knows the new stamp. "Save over it" writes.
			store := ss_store("r21j")
			p := fmt.tprintf("%s\\big.log", store)
			a, d := ss_app_open(p, MINE)
			os.rename(p, fmt.tprintf("%s.1", p))
			ss_write(p, "theirs\n")
			held := plat.lock_take(p)
			ss_poll(d)
			plat.lock_drop(held)
			marked := d.disk_changed && !d.modified && plat.file_stamp_same(plat.file_stamp_id(p), d.disk_stamp)
			res := save_request(a, d, p, &w)
			if res == .Asked {ss_answer(a, .Other, &w)}
			ss_chk(bad, held != nil && marked && res == .Asked && ss_disk(p) == MINE && !d.modified, fmt.tprintf("21 a file that changed and could not be read (marked %v), saved over (%v): written %v", marked, res, ss_disk(p) == MINE))
			ss_quit(a)
			free_all(context.temp_allocator)
		}
	}

	// --- 12: "changed on disk" over a restart ----------------------------------------
	//
	// A tab with edits whose file another program changed: the mark, and the question
	// at Ctrl+S that it stands for, must come through a close, a crash, a kill and a
	// tear-off. Without them the next Ctrl+S puts the older text over the other
	// program's.
	@(private = "file")
	ss_mark_part :: proc(bad: ^int) {
		fmt.println("-- 12: a tab marked as changed on disk, over a restart --")
		THEIRS :: "THEIRS, newer\n"
		Row :: struct {
			name:   string,
			closed: string, // what another program does while Newtpad is closed: 2 changes it again, b puts the read bytes back, d deletes it, "" nothing
			gone:   bool, // deleted before the close too
			twice:  bool, // a second restart before the watcher's first poll
		}
		rows := []Row {
			{"unchanged since", "", false, false},
			{"changed again while closed", "2", false, false},
			{"the bytes it had read are back", "b", false, false},
			{"deleted while closed", "d", false, false},
			{"deleted before the close", "", true, false},
			{"deleted before the close, then made again", "2", true, false},
			{"two restarts in the first second", "", false, true},
		}
		w: plat.Window
		for how in ([]string{"exit", "crash", "kill", "tear-off"}) do for row, i in rows {
			if how == "tear-off" && (row.closed != "" || row.twice) {continue} // nothing is closed
			store := ss_store(fmt.tprintf("r12-%s-%d", how, i))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "read\n")
			doc_bookmark_toggle_at(d, 0)
			ss_type(d, "x")
			ss_write(p, THEIRS)
			ss_poll(d)
			marked := d.disk_changed
			if row.gone {
				os.remove(p)
				ss_poll(d)
			}
			r: ^Document
			b: ^App
			if how == "tear-off" {
				hp := handover_path()
				handover_write(d, hp)
				h, _ := handover_read(hp, context.temp_allocator)
				h.content = slice.clone(h.content)
				r = new(Document)
				doc_from_handover(r, &h)
				ss_quit(a)
				// ...and the new window's own close and start.
				a = new(App)
				a.settings.restore_session = true
				app_add(a, r)
				session_save(a)
			} else if how == "crash" {ss_crash(a)} else {session_save(a)}
			ss_quit(a)
			switch row.closed {
			case "2":
				ss_write(p, "THEIRS, a second change\n")
			case "b":
				ss_write(p, "read\n")
			case "d":
				os.remove(p)
			}
			disk := strings.clone(ss_disk(p), context.temp_allocator)
			b = ss_start()
			if row.twice {
				session_save(b)
				ss_quit(b)
				b = ss_start()
			}
			r = ss_tab(b, p)
			if r == nil {
				ss_chk(bad, false, fmt.tprintf("12 %s, %s: the tab is not there", how, row.name))
				ss_quit(b)
				continue
			}
			text := ss_text(r)
			back := text == "xread\n" && r.modified
			// Ctrl+S before the watcher's first poll, then after it.
			first := save_request(b, r, p, &w)
			question_drop_all(b)
			untouched := ss_disk(p) == disk
			reloads := doc_reload_count
			ss_poll(r)
			kept := ss_text(r) == "xread\n" && doc_reload_count == reloads
			if disk == "<missing>" {
				ss_chk(bad, marked && back && kept && first == .Saved && ss_disk(p) == "xread\n", fmt.tprintf("12 %s, %s: the text is back %v; no file is there, so Ctrl+S writes it with no question (%v)", how, row.name, back, first))
			} else {
				told := r.disk_changed
				second := save_request(b, r, p, &w)
				q := question_head(b)
				asks := q != nil && q.kind == .Save_Changed
				ss_answer(b, .Other, &w)
				over := ss_disk(p) == "xread\n" && !r.modified
				ss_chk(bad, marked && back && kept && told && first == .Asked && untouched && second == .Asked && asks && over, fmt.tprintf("12 %s, %s: marked before %v, the text is back %v and not reloaded %v; Ctrl+S before the first poll: %v, the file untouched %v; marked after it %v; Ctrl+S: %v; \"Save over it\" does %v", how, row.name, marked, back, kept, first, untouched, told, second, over))
			}
			ss_quit(b)
		}
		{
			// In one session the byte compare still answers: the disk holds what the tab
			// last read, under a new time. No question, and nothing of theirs is lost.
			store := ss_store("r12-same")
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "read\n")
			ss_type(d, "x")
			ss_write(p, THEIRS)
			ss_poll(d)
			marked := d.disk_changed
			ss_write(p, "read\n")
			ss_poll(d)
			res := save_request(a, d, p, &w)
			ss_chk(bad, marked && res == .Saved && ss_disk(p) == "xread\n" && !d.disk_changed, fmt.tprintf("12 changed, and changed back in the same session: %v, the file %q", res, ss_disk(p)))
			ss_quit(a)
		}
		{
			// A clean tab whose reload failed shows an older text than its file. The next
			// start opens the file: its bookmarks named lines of the older text.
			store := ss_store("r12-clean")
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "one\ntwo\nthree\n")
			doc_bookmark_toggle_at(d, 4)
			ss_write(p, "0\n1\n2\n3\n")
			h, held := plat.file_hold_for_test(p, false)
			ss_poll(d)
			plat.file_release_for_test(h)
			marked := held && d.disk_changed && !d.modified
			session_save(a)
			ss_quit(a)
			b := ss_start()
			r := ss_tab(b, p)
			ss_chk(bad, marked && r != nil && ss_text(r) == "0\n1\n2\n3\n" && !r.modified && !r.disk_changed && len(r.bookmarks) == 0, fmt.tprintf("12 a clean tab that could not reload (%v): the start opens the file, with no bookmark on a line nobody marked (%v)", marked, r.bookmarks[:] if r != nil else nil))
			ss_quit(b)
		}
		{
			// The line an older Newtpad reads: the same fields, the time and the size
			// zero. From v0.142.1 on that is "unknown" there too; before, the live file's
			// stamp, which is what such a build made of the old line as well.
			// The first tab's line: the one after `active` and the words that newer builds add.
			tab_line :: proc(store: string) -> string {
				for l in strings.split_lines(ss_disk(fmt.tprintf("%s\\session.txt", store)), context.temp_allocator) {
					if len(l) > 0 && l[0] >= '0' && l[0] <= '9' {return l}
				}
				return ""
			}
			store := ss_store("r12-line")
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "read\n")
			ss_type(d, "x")
			session_save(a)
			l1 := tab_line(store)
			ss_write(p, THEIRS)
			ss_poll(d)
			session_save(a)
			l2 := tab_line(store)
			f1, f2 := strings.split_n(l1, " ", 15, context.temp_allocator), strings.split_n(l2, " ", 15, context.temp_allocator)
			same := len(f1) == 15 && len(f2) == 15
			for k in 0 ..< min(len(f1), len(f2)) {if k != 6 && k != 7 && f1[k] != f2[k] {same = false}}
			ss_chk(bad, same && f1[6] != "0" && f2[6] == "0" && f2[7] == "0", fmt.tprintf("12 the session line keeps its 15 fields, and only the stamp says unknown: %q", l2))
			ss_quit(a)
		}
	}

	// --- 13: a large file that changed under its edits, saved whole ------------------
	@(private = "file")
	SS_LINE :: "0123456789 a line of a file source\n"

	// An edited file source whose original was rewritten before it was secured. The
	// first block of the original was read, and is all that is left of it.
	@(private = "file")
	ss_damaged :: proc(name: string, salvaged := false) -> (^Document, string) {
		doc_source_threshold, doc_pin_disabled = 1, true
		d, p := ss_open(name, strings.repeat(SS_LINE, 9000, context.temp_allocator))
		one: [1]u8
		base.pt_read(&d.pt, 0, one[:])
		if !salvaged {ss_type(d, "x")}
		time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
		if salvaged {os.remove(p)} else {ss_write(p, "theirs\n")}
		_ = ss_text(d)
		ss_frame(d)
		doc_pin_disabled = false
		return d, p
	}

	@(private = "file")
	ss_damage_part :: proc(bad: ^int) {
		fmt.println("-- 13: a large file that changed under its edits, then a save of the whole text --")
		defer doc_source_threshold, doc_pin_disabled = plat.FILE_SOURCE_THRESHOLD, false
		// Normal again: not damaged, clean, the next Ctrl+S writes with no question, and
		// an edit is secured as for any file.
		normal :: proc(bad: ^int, d: ^Document, p, text, label: string) {
			was := ss_text(d) == text && ss_disk(p) == text && !d.src_damaged && !d.recovered && !d.modified
			status := tab_note_says(d, &ss_t)
			d.cursor, d.anchor = 0, 0
			ss_type(d, "y")
			ss_frame(d)
			_ = doc_pin_settle(d)
			ss_frame(d)
			res := save_request(nil, d, p, nil)
			ss_frame(d)
			again := strings.concatenate({"y", text}, context.temp_allocator)
			ss_chk(bad, was && status == "" && res == .Saved && ss_disk(p) == again && !d.src_damaged && !d.modified, fmt.tprintf("13 %s: normal after the save %v (damaged %v, status %q); the next edit and Ctrl+S: %v", label, was, d.src_damaged, strings.trim_space(status), res))
			doc_undo(d)
			ss_chk(bad, ss_text(d) == text && d.modified, fmt.tprintf("13 %s: ...and its undo", label))
		}
		{
			d, p := ss_damaged("r13a.txt")
			fixture := d.src_damaged && d.fsrc != nil
			err := doc_save_err(d, p)
			ss_frame(d)
			ss_chk(bad, fixture && err == .Source_Changed && ss_disk(p) == "theirs\n" && d.src_damaged && d.modified, fmt.tprintf("13 with gaps in the text (%v): the save is refused (%v), the file is theirs, the tab still damaged %v", fixture, err, d.src_damaged))
			ss_replace_all_text(d, "all new\n")
			ss_frame(d) // the replace counted the lines it took away: a refused read
			err = doc_save_err(d, p)
			ss_frame(d)
			ss_chk(bad, err == .None, fmt.tprintf("13 every byte replaced: %v", err))
			normal(bad, d, p, "all new\n", "every byte replaced")
			ss_close(d)
		}
		{
			// What is left of the original is whole too: the block that was read.
			d, p := ss_damaged("r13b.txt")
			keep := 100 * len(SS_LINE) + 1
			d.anchor, d.cursor = keep, d.pt.length
			doc_backspace(d)
			ss_frame(d)
			want := strings.concatenate({"x", strings.repeat(SS_LINE, 100, context.temp_allocator)}, context.temp_allocator)
			err := doc_save_err(d, p)
			ss_frame(d)
			ss_chk(bad, err == .None && ss_disk(p) == want, fmt.tprintf("13 the unread rest deleted: %v, the file holds the old lines %v", err, ss_disk(p) == want))
			normal(bad, d, p, want, "the unread rest deleted")
			ss_close(d)
		}
		{
			d, p := ss_damaged("r13c.txt")
			ss_replace_all_text(d, "elsewhere\n")
			ss_frame(d)
			p2 := ss_path("r13c-as.txt")
			err := doc_save_err(d, p2)
			ss_frame(d)
			ss_chk(bad, err == .None && ss_disk(p) == "theirs\n" && d.path == p2, fmt.tprintf("13 Save As to another file: %v, the other program's file is theirs %q", err, ss_disk(p)))
			normal(bad, d, p2, "elsewhere\n", "Save As to another file")
			ss_close(d)
			os.remove(p)
		}
		{
			// A clean tab whose file was deleted: a salvaged copy, "recovered".
			d, p := ss_damaged("r13d.txt", salvaged = true)
			fixture := d.recovered
			ss_replace_all_text(d, "salvaged\n")
			ss_frame(d)
			err := doc_save_err(d, p)
			ss_frame(d)
			ss_chk(bad, fixture && err == .None, fmt.tprintf("13 a salvaged copy (%v), every byte replaced: %v", fixture, err))
			normal(bad, d, p, "salvaged\n", "a salvaged copy")
			ss_close(d)
		}
		{
			// Typed after the save, before the frame's end: the edit is kept.
			d, p := ss_damaged("r13e.txt")
			ss_replace_all_text(d, "saved\n")
			ss_frame(d)
			doc_save(d, p)
			d.cursor, d.anchor = 0, 0
			ss_type(d, "z")
			ss_frame(d)
			ss_chk(bad, ss_text(d) == "zsaved\n" && d.modified, fmt.tprintf("13 typed right after the save: the edit stays (%q, unsaved %v)", ss_text(d), d.modified))
			doc_save(d, p)
			ss_frame(d)
			normal(bad, d, p, "zsaved\n", "typed right after the save, saved again")
			ss_close(d)
		}
		{
			// The file goes in that same moment: the tab is the only copy.
			d, p := ss_damaged("r13f.txt")
			ss_replace_all_text(d, "only copy\n")
			ss_frame(d)
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD // the new text is no large file
			doc_save(d, p)
			os.remove(p)
			ss_poll(d)
			at_once := doc_unsaved(d) // before the frame's end, or in a tab that is not on screen
			for _ in 0 ..< 3 {ss_frame(d)}
			ss_chk(bad, at_once && ss_text(d) == "only copy\n" && doc_unsaved(d), fmt.tprintf("13 the file deleted right after the save: unsaved at once %v, the text stays (%q), unsaved after the reload failed %v", at_once, ss_text(d), d.modified))
			ss_close(d)
		}
	}

	// --- 15: a history jump is one step ----------------------------------------------
	@(private = "file")
	ss_jump_part :: proc(bad: ^int) {
		fmt.println("-- 15: a history jump past an append: the lines go back once, and a crash finds a whole text --")
		// Twelve states, an append after state 6 and one after state 9, with typed text
		// between the two in the arena.
		build :: proc(name: string) -> (a: ^App, d: ^Document, p: string) {
			store := ss_store(name)
			p = fmt.tprintf("%s\\f.txt", store)
			a, d = ss_app_open(p, "L\n")
			for i in 0 ..< 11 {
				ss_paste_at(d, 0, fmt.tprintf("%d\n", i % 10))
				if i == 5 || i == 8 {
					doc_save(d, d.path)
					ss_append(p, fmt.tprintf("S%d\n", i))
					ss_poll(d)
				}
			}
			return
		}
		want :: proc(state: int) -> string {
			sb := strings.builder_make(context.temp_allocator)
			for i := state - 1; i >= 0; i -= 1 {fmt.sbprintf(&sb, "%d\n", i % 10)}
			strings.write_string(&sb, "L\nS5\nS8\n")
			return strings.to_string(sb)
		}
		{
			a, d, _ := build("r15a")
			ss_chk(bad, doc_history_len(d) == 12 && ss_text(d) == want(11), fmt.tprintf("15 fixture: %d states", doc_history_len(d)))
			for to in ([]int{0, 11, 3, 8, 1, 9, 7, 0, 5, 11}) {
				ss_mid_n = 0
				g_edit_pure_hook = proc(_: ^Document) {ss_mid_n += 1}
				doc_history_goto(d, to)
				g_edit_pure_hook = nil
				puts := ss_mid_n
				got := ss_text(d)
				ss_chk(bad, got == want(to) && puts <= 2 && d.modified == (to != 9), fmt.tprintf("15 a jump to state %d: the text %v, %d put-back(s), unsaved %v", to, got == want(to), puts, d.modified))
			}
			// Every state on the way was left without the lines: one step at a time shows
			// them all.
			steps := true
			for i := 10; i >= 0; i -= 1 {doc_undo(d);if ss_text(d) != want(i) {steps = false}}
			for i in 1 ..= 11 {doc_redo(d);if ss_text(d) != want(i) {steps = false}}
			ss_chk(bad, steps, "15 ...then every state, one undo and one redo at a time")
			ss_same_as_fresh(bad, d, "15 ...and the last one")
			ss_quit(a)
		}
		// The crash filter at every point of a jump where it can look: before and after
		// each tree is swapped, and at each put-back.
		for dir in ([]string{"back", "forward"}) {
			to := 0 if dir == "back" else 8
			points, whole := 0, 0
			worst := ""
			for at := 1; at <= 60; at += 1 {
				a, d, p := build(fmt.tprintf("r15b-%s-%d", dir, at))
				if dir == "forward" {doc_history_goto(d, 0)} // the states ahead now lack lines too
				ss_mid_app, ss_mid_ok, ss_mid_n, ss_mid_at = a, false, 0, at
				emergency_prepare(a)
				look :: proc() {
					ss_mid_n += 1
					if ss_mid_n == ss_mid_at {ss_mid_ok = emergency_write(ss_mid_app)}
				}
				before := strings.clone(ss_text(d), context.temp_allocator)
				g_undo_mid_hook = proc(_: ^Document, _: ^base.Node, _: int) {look()}
				g_edit_pure_hook = proc(_: ^Document) {look()}
				g_walk_step_hook = proc(_: ^Document) {look()}
				doc_history_goto(d, to)
				g_undo_mid_hook, g_edit_pure_hook, g_walk_step_hook = nil, nil, nil
				hit := ss_mid_n >= at
				ok := ss_mid_ok
				emergency_close()
				ss_quit(a)
				if !hit {break}
				points += 1
				b := ss_start()
				got := ss_text(ss_tab(b, p)) if ss_tab(b, p) != nil else "<no tab>"
				ss_quit(b)
				if ok && got == before {whole += 1} else if worst == "" {worst = fmt.tprintf("; at point %d the tab came back as %q", at, got)}
			}
			ss_chk(bad, points >= 17 && whole == points, fmt.tprintf("15 a crash at each of the %d points of a jump %s: the text before the jump comes back at %d%s", points, dir, whole, worst))
		}
		// The last copy of a deleted file, and an undo over a state that is empty: the
		// text before the undo is what there is to keep, not the empty one.
		for autosave in ([]bool{false, true}) {
			store := ss_store(fmt.tprintf("r15c-%v", autosave))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "")
			ss_paste_at(d, 0, "the last copy\n")
			doc_save(d, d.path)
			os.remove(p)
			ss_poll(d)
			if autosave {session_save(a)}
			ss_mid_app, ss_mid_ok = a, false
			emergency_prepare(a)
			g_walk_step_hook = proc(_: ^Document) {ss_mid_ok = emergency_write(ss_mid_app)}
			doc_undo(d)
			g_walk_step_hook = nil
			emergency_close()
			after := doc_unsaved(d)
			ss_quit(a)
			b := ss_start()
			got := ss_text(ss_tab(b, p)) if ss_tab(b, p) != nil else "<no tab>"
			ss_quit(b)
			ss_chk(bad, ss_mid_ok && got == "the last copy\n" && after, fmt.tprintf("15 a crash in an undo from the last copy of a deleted file to an empty text (autosaved %v): %q comes back", autosave, got))
		}
	}

	// --- 16: a crash inside a run or a line-ending change ---------------------------
	@(private = "file")
	ss_run_crash_part :: proc(bad: ^int) {
		fmt.println("-- 16: a crash inside a key of a run, inside a line-ending change --")
		// The text before the key comes back, never the one before the whole run and never
		// an older autosave. `Torn`: another thread crashed while a typed character was
		// joining its piece, so the live tree does not add up: the autosave.
		Op :: enum {Type, Backspace, Delete, Enter, Line_Ending, Torn}
		for op in Op do for autosave in ([]bool{false, true}) {
			if op == .Torn && !autosave {continue} // with neither there is no whole text to write
			store := ss_store(fmt.tprintf("r16-%v-%v", op, autosave))
			p := fmt.tprintf("%s\\f.txt", store)
			a, d := ss_app_open(p, "one\ntwo\nthree\n")
			d.cursor = 4 if op == .Delete else 5 // three characters before the next line break
			d.anchor = d.cursor
			press :: proc(d: ^Document, op: Op) {
				switch op {
				case .Type, .Torn:
					doc_insert_rune(d, 'x')
				case .Backspace:
					doc_backspace(d)
				case .Delete:
					doc_delete_fwd(d)
				case .Enter:
					doc_insert_newline(d)
				case .Line_Ending:
					doc_set_line_ending(d, .LF if d.eol == .CRLF else .CRLF)
				}
			}
			press(d, op)
			if autosave {session_save(a)}
			saved := strings.clone(ss_text(d), context.temp_allocator)
			press(d, op) // a run goes on, and the autosave is older than this text
			before, mode, steps := strings.clone(ss_text(d), context.temp_allocator), d.eol, len(d.undo)
			// A line-ending change has two steps: before the new text is in place, and after.
			ss_mid_app, ss_mid_ok, ss_mid_n, ss_mid_at = a, false, 0, 2 if op == .Line_Ending && autosave else 1
			emergency_prepare(a)
			hook :: proc(_: ^Document) {
				ss_mid_n += 1
				if ss_mid_n == ss_mid_at {ss_mid_ok = emergency_write(ss_mid_app)}
			}
			if op == .Torn {
				d.pt.length -= 1
				ss_mid_ok = emergency_write(a)
				d.pt.length += 1
			} else {
				g_edit_pure_hook, g_edit_mid_hook, g_batch_step_hook = hook, hook, hook
				press(d, op)
				g_edit_pure_hook, g_edit_mid_hook, g_batch_step_hook = nil, nil, nil
			}
			one_step := op == .Line_Ending || len(d.undo) == steps
			emergency_close()
			ss_quit(a)
			b := ss_start()
			t := ss_tab(b, p)
			got := ss_text(t) if t != nil else "<no tab>"
			want := saved if op == .Torn else before
			unsaved := want != ss_disk(p) // two line-ending changes give the file's text again
			ss_chk(bad, ss_mid_ok && one_step && got == want && t != nil && t.modified == unsaved && t.eol == mode, fmt.tprintf("16 %v, autosaved before %v: the tab comes back as %q (want %q), unsaved %v, mode %v (%v)", op, autosave, got, want, t != nil && t.modified, t.eol if t != nil else mode, mode))
			ss_quit(b)
		}
	}

	// --- the random test one level up: autosave, kill, crash, exit, restart ---------
	//
	// What is on disk when a process ends decides what the next start must show.
	// `kept` is the tab as the last written session (or journal) recorded it, or as the last
	// save left it: unsaved, with its text, or clean, and then the file itself is its text.

	@(private = "file")
	Ss_Kept :: struct {
		unsaved: bool,
		text:    string,
		bytes:   string, // the same as a save would write it, "" when that would lose a letter
		eol:     base.Line_Ending,
		seen:    string, // the file's bytes as Newtpad had last read or written them then
	}

	@(private = "file")
	ss_kept_set :: proc(k: ^Ss_Kept, d: ^Document, seen: string) {
		delete(k.text)
		delete(k.seen)
		delete(k.bytes)
		k.bytes = strings.clone(ss_encoded(d) if doc_save_lost(d) == 0 else "")
		k.unsaved, k.text, k.seen = doc_unsaved(d), strings.clone(ss_text(d)), strings.clone(seen)
		k.eol = d.eol
	}

	// The watcher's poll, and what the tab has read since: the file, when it took
	// the change, and nothing when it only marked it.
	@(private = "file")
	ss_app_poll :: proc(d: ^Document, p: string, seen: ^string, why: ^string) {
		if w := ss_watch(d, p, seen); w.why != "" && why^ == "" {why^ = w.why}
	}

	@(private = "file")
	ss_app_run :: proc(bad: ^int, seed: u64, loud := false) -> (restarts: int, ok: bool) {
		r := Ss_Rng{seed}
		store := ss_store(fmt.tprintf("app-%d", seed))
		defer delete(store)
		p := fmt.aprintf("%s\\f.txt", store)
		defer delete(p)
		a, d := ss_app_open(p, "first\nsecond\n")
		session_save(a)
		kept: Ss_Kept
		defer {delete(kept.text);delete(kept.bytes);delete(kept.seen)}
		seen := strings.clone(ss_disk(p)) // the file's bytes as Newtpad last read or wrote them
		defer delete(seen)
		polled := true // the watcher has seen the file as it is
		ss_kept_set(&kept, d, seen)
		steps: [dynamic]string
		defer {for s in steps {delete(s)};delete(steps)}
		uniq := 0
		why := ""
		w: plat.Window
		away := false // the file is at `gone_to`: a share that dropped
		gone_to := fmt.aprintf("%s.away", p)
		defer delete(gone_to)
		for i in 0 ..< 60 {
			name := ""
			ended := false
			crashed := false
			roll := ss_n(&r, 100)
			switch {
			case roll < 14:
				uniq += 1
				at := ss_n(&r, 3)
				ss_paste_at(d, min(at, d.pt.length), fmt.tprintf("<%d>", uniq))
				name = fmt.tprintf("edit %d", uniq)
			case roll < 26:
				// The keys that make a run, half of the time where the last one left off.
				if ss_n(&r, 2) == 0 {
					at := ss_n(&r, d.pt.length + 1)
					d.cursor, d.anchor = at, at
				}
				n := 1 + ss_n(&r, 3)
				keys := []string{"type", "Backspace", "Delete", "Enter", "line endings"}
				k := ss_n(&r, len(keys))
				switch k {
				case 4:
					res := doc_set_line_ending(d, .LF if d.eol == .CRLF else .CRLF)
					name = fmt.tprintf("%v (%v)", d.eol, res)
				case:
					for _ in 0 ..< n {
						switch k {
						case 0:
							uniq += 1
							doc_insert_rune(d, rune(0x4E00 + uniq))
						case 1:
							doc_backspace(d)
						case 2:
							doc_delete_fwd(d)
						case 3:
							doc_insert_newline(d)
						}
					}
					name = fmt.tprintf("%d x %s", n, keys[k])
				}
			case roll < 40:
				doc_undo(d)
				name = "undo"
			case roll < 50:
				doc_redo(d)
				name = "redo"
			case roll < 58:
				// Ctrl+S. Over bytes that Newtpad never read or wrote, it asks.
				file := ss_disk(p)
				theirs := file != "<missing>" && file != seen
				res := save_request(a, d, p, &w)
				name = fmt.tprintf("Ctrl+S (%v)", res)
				saved := res == .Saved
				if res == .Saved && theirs {why = fmt.tprintf("Ctrl+S went over %q with no question", file)}
				if res == .Asked {
					if ss_n(&r, 3) > 0 {
						ss_answer(a, .Other, &w)
						saved = true
						name = "Ctrl+S, asked, saved over it"
					} else {
						ss_answer(a, .Cancel, &w)
						name = "Ctrl+S, asked, canceled"
					}
				}
				if !d.modified && !d.disk_gone {
					away = false
					delete(seen)
					seen = strings.clone(ss_disk(p))
					polled = true
					// The save took the older backup away: a process that ends now starts again
					// with the file, clean, and not with the text of the last autosave.
					if saved {ss_kept_set(&kept, d, seen)}
				}
			case roll < 72:
				session_save(a, true, time.tick_now())
				ss_kept_set(&kept, d, seen)
				name = "autosave"
			case roll < 77:
				uniq += 1
				if ex, _ := plat.path_exists(p); ex {ss_append(p, fmt.tprintf("S%d\n", uniq))} else {ss_write(p, fmt.tprintf("S%d\n", uniq))}
				ss_app_poll(d, p, &seen, &why)
				polled = true
				name = "another program appends"
			case roll < 80:
				uniq += 1
				body := fmt.tprintf("rewritten %d\n", uniq)
				for i64(len(body)) == d.disk_stamp.size {body = strings.concatenate({body, "."}, context.temp_allocator)}
				ss_write(p, body)
				ss_app_poll(d, p, &seen, &why)
				polled = true
				name = "another program rewrites"
			case roll < 84:
				if away {
					os.rename(gone_to, p)
					away = false
					name = "the file is back"
				} else if ss_n(&r, 2) == 0 {
					os.remove(p)
					name = "another program deletes"
				} else {
					away = os.rename(p, gone_to) == nil
					name = "the file goes away"
				}
				ss_app_poll(d, p, &seen, &why)
				polled = true
			case roll < 87:
				if ex, _ := plat.path_exists(p); ex {ss_write(p, ss_disk(p))}
				ss_app_poll(d, p, &seen, &why)
				polled = true
				name = "touched"
			case roll < 90:
				name = "KILL"
				ended = true
			case roll < 95:
				if !ss_crash(a) {why = "the journal was not written"}
				ss_kept_set(&kept, d, seen)
				name = "CRASH"
				ended, crashed = true, true
			case:
				if !session_save(a) {why = "the exit save failed"}
				ss_kept_set(&kept, d, seen)
				name = "EXIT"
				ended = true
			}
			if why == "" && !d.modified && !d.disk_gone && ss_encoded(d) != ss_disk(p) {why = "marked clean, and the file does not hold the text"}
			if ended && why == "" {
				restarts += 1
				ss_quit(a)
				if away && ss_n(&r, 3) > 0 {
					// Back before the next start, as a share that was away at the close is.
					os.rename(gone_to, p)
					away = false
					name = fmt.tprintf("%s, the file is back", name)
				}
				a = ss_start()
				d = ss_tab(a, p)
				file := ss_disk(p)
				extra := 0
				for x in a.docs {if x != nil && x != d && x.pt.length > 0 {extra += 1}}
				switch {
				case d == nil:
					if kept.unsaved || file != "<missing>" {why = fmt.tprintf("the tab is not there (it held %q, unsaved %v)", kept.text, kept.unsaved)} else {
						// Clean, and its file is gone: nothing was lost, nothing to go on with.
						append(&steps, strings.clone(name))
						free_all(context.temp_allocator)
						ss_quit(a)
						return restarts, true
					}
				case kept.unsaved && file == kept.bytes && (file != "" || kept.text == ""):
					// The file holds it: nothing is unsaved, and the tab follows its file. At
					// the start, or at the watcher's first poll.
					if d.modified {ss_poll(d)}
					if ss_text(d) != kept.text || doc_unsaved(d) {why = fmt.tprintf("the file holds exactly the tab's text, and it came back as %q, unsaved %v", ss_text(d), doc_unsaved(d))}
				case kept.unsaved:
					if ss_text(d) == kept.text && d.eol != kept.eol {why = fmt.tprintf("the tab came back with the line-ending mode %v, and it had %v", d.eol, kept.eol)}
					if ss_text(d) != kept.text || !d.modified {why = fmt.tprintf("the tab came back as %q (unsaved %v), and it held %q", ss_text(d), d.modified, kept.text)}
				case:
					if ss_encoded(d) != file || d.modified {why = fmt.tprintf("a clean tab came back as %q (unsaved %v), and the file holds %q", ss_text(d), d.modified, file)}
				}
				if why == "" && extra > 0 {
					x := ""
					for y in a.docs {if y != nil && y != d && y.pt.length > 0 {x = fmt.tprintf("%q (%s)", ss_text(y), doc_display_name(y))}}
					why = fmt.tprintf("%d more tab(s) came back: %s", extra, x)
				}
				if d != nil {
					ss_index(d)
					// What the tab knows of its file is what it knew when it was kept; a clean
					// tab has just read it. The watcher's first poll comes now, or only after
					// the next steps: Ctrl+S in the first second must ask too.
					delete(seen)
					seen = strings.clone(kept.seen if kept.unsaved && file != kept.bytes else file)
					polled = ss_n(&r, 2) == 0
					if polled {ss_app_poll(d, p, &seen, &why)}
				}
			}
			// The file holds bytes that Newtpad never read or wrote: the tab says so, also
			// after a restart (a Save would put an older text over them).
			if why == "" && d != nil && polled && !d.disk_gone && !d.disk_changed {
				if file := ss_disk(p); file != "<missing>" && file != seen {why = fmt.tprintf("the file holds %q, the tab last read or wrote %q, and nothing says so", file, seen)}
			}
			append(&steps, strings.clone(name))
			if loud {fmt.printfln("    %3d %-26s %q unsaved %v, file %q", i, name, ss_text(d) if d != nil else "", d != nil && doc_unsaved(d), ss_disk(p))}
			if why != "" {break}
			free_all(context.temp_allocator)
		}
		if why != "" {
			ss_chk(bad, false, fmt.tprintf("11 seed %d, step %d: %s", seed, len(steps) - 1, why))
			from := max(0, len(steps) - 16)
			for s, k in steps[from:] {fmt.printfln("         %3d %s", from + k, s)}
		}
		ss_quit(a)
		return restarts, why == ""
	}

	@(private = "file")
	SS_APP_RUNS :: 60

	@(private = "file")
	ss_app_part :: proc(bad: ^int) {
		fmt.printfln("-- 11: %d random runs through autosave, kill, crash, exit and restart, seeds %d on --", SS_APP_RUNS, SS_SEED)
		t0 := time.tick_now()
		plat.atomic_flush_skip = true
		defer plat.atomic_flush_skip = false
		restarts, failed := 0, 0
		for i in 0 ..< SS_APP_RUNS {
			n, ok := ss_app_run(bad, SS_SEED + u64(i))
			restarts += n
			if !ok {failed += 1}
			if failed >= 6 {fmt.println("         (stopped: enough failures)");break}
		}
		ss_chk(bad, failed == 0 && restarts > SS_APP_RUNS, fmt.tprintf("11 %d restarts; %d runs failed; %.1f s", restarts, failed, time.duration_seconds(time.tick_since(t0))))
	}
}
