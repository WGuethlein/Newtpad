#+build-project-name !product
// Layer: program -- `scanfaulttest`: a line
// command, a caret move or a view re-anchor over a refused read does the safe
// thing. A file source that refuses a range (the file changed on disk) reads back
// as zeros with pt.fault raised; base's scanners now report that as "unknown",
// and every caller here must act on it rather than on the scan's floor.
//
// The document is a memory document over a fake source that refuses a WINDOW of
// offsets, the program-side twin of base's Fake_Src (base's test file is not
// importable). Each case puts the refusal at least one 4096-byte scan chunk away
// from where the scan starts, so the scan's floor differs from the caret: a caller
// left on a one-result form then moves, and the case fails.
//
// A refused line command answers .Faulted ("The file changed on disk while it
// was read"), not .Unresolved ("A line is too long to scan"), which would be false.
//
// What every case checks besides its own claim: the buffer is still the original
// (pt_is_original is structural -- any edit splits the piece, so this cannot pass
// with an edit made), and pt_faulted is still set, so the frame's recovery
// (doc_fault_pending) still runs.
package main

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import plat "src:platform"
import base "src:base"

when NEWTPAD_TESTS {

	@(private = "file")
	Sf_Src :: struct {
		bytes:  []u8,
		lo, hi: int, // refused window [lo, hi)
		// When > 0: a SECOND read starting at the same offset >= this is refused --
		// the file changed between a command's scan and its copy of the same bytes.
		repeat_from: int,
		seen:        map[int]bool,
	}

	// A read that runs into the window stops at lo; one that starts inside gets 0.
	@(private = "file")
	sf_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
		f := (^Sf_Src)(impl)
		if off < 0 || off >= len(f.bytes) {return 0}
		if off >= f.lo && off < f.hi {return 0}
		if f.repeat_from > 0 && off >= f.repeat_from {
			if off in f.seen {return 0}
			f.seen[off] = true
		}
		n := min(len(dst), len(f.bytes) - off)
		if off < f.lo {n = min(n, f.lo - off)}
		return copy(dst[:n], f.bytes[off:])
	}

	@(private = "file")
	sf_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// A Text document over `text` whose reads of [lo, hi) are refused.
	@(private = "file")
	sf_doc :: proc(src: ^Sf_Src, text: []u8, lo, hi: int) -> ^Document {
		src^ = Sf_Src{bytes = text, lo = lo, hi = hi}
		d := new(Document)
		doc_new_into(d)
		base.pt_destroy(&d.pt)
		d.pt = base.pt_init_src(base.Source{impl = src, read = sf_read, len = len(text)})
		d.kind = .Text
		return d
	}

	@(private = "file")
	sf_free :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	// `n` bytes of `fill` with '\n' at each offset in `nl`; temp-allocated.
	@(private = "file")
	sf_text :: proc(n: int, fill: u8, nl: []int) -> []u8 {
		b := make([]u8, n, context.temp_allocator)
		for i in 0 ..< n {b[i] = fill}
		for i in nl {b[i] = '\n'}
		return b
	}

	@(private = "file")
	sf_untouched :: proc(bad: ^int, d: ^Document, what: string) {
		sf_chk(bad, base.pt_is_original(&d.pt) && !d.modified, fmt.tprintf("%s: the buffer is the original, unmodified", what))
		sf_chk(bad, base.pt_faulted(&d.pt), fmt.tprintf("%s: pt_faulted is still set for the frame's recovery", what))
	}

	// Line 2 is 10000 b's; its start (4) lies behind a refusal at [2000, 2100).
	// The caret sits at 9000, so the first backward chunk [4904, 9000) is clean.
	@(private = "file")
	sf_delete_line_start_unknown :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10009, 'b', {3, 10004}), 2000, 2100)
		defer sf_free(d)
		d.anchor, d.cursor = 9000, 9000
		res := doc_delete_lines(d)
		sf_chk(bad, res == .Faulted, fmt.tprintf("Delete Line refuses when the line START is behind a refused read (%v)", res))
		sf_untouched(bad, d, "Delete Line (start)")
		sf_chk(bad, d.cursor == 9000 && d.anchor == 9000, fmt.tprintf("Delete Line (start): the caret stays (%d)", d.cursor))
	}

	// The caret's line starts cleanly at 4; its END lies past a refusal at
	// [6000, 6100). The first forward chunk [4, 4100) is clean, so a line end read
	// through the one-result form is 4100 -- a line end that does not exist.
	@(private = "file")
	sf_delete_line_end_unknown :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10009, 'b', {3, 10004}), 6000, 6100)
		defer sf_free(d)
		d.anchor, d.cursor = 4, 4
		res := doc_delete_lines(d)
		sf_chk(bad, res == .Faulted, fmt.tprintf("Delete Line refuses when the line END is past a refused read (%v)", res))
		sf_untouched(bad, d, "Delete Line (end)")
	}

	// Sort Lines over a selection whose line start is behind the refusal: refused
	// as .Faulted, so the note says the file changed rather than "too long".
	@(private = "file")
	sf_sort :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10009, 'b', {3, 10004}), 2000, 2100)
		defer sf_free(d)
		d.anchor, d.cursor = 9000, 9010
		res := doc_sort_lines(d, .Ascending)
		sf_chk(bad, res == .Faulted, fmt.tprintf("Sort Lines refuses as Faulted when the line start is behind a refused read (%v)", res))
		sf_untouched(bad, d, "Sort Lines")
	}

	// A regex Replace with a group: "aaa\n" + 100 b's + "x\n" + "zzz\n", the match
	// "(b+)x" at 4. `$1` is read back from the buffer; a refused read inside it
	// gives zeros at the full length, which Replace must not splice in.
	@(private = "file")
	sf_replace_doc :: proc(src: ^Sf_Src, lo, hi: int) -> ^Document {
		t := make([]u8, 110, context.temp_allocator)
		copy(t, "aaa\n")
		for i in 4 ..< 104 {t[i] = 'b'}
		copy(t[104:], "x\nzzz\n")
		d := sf_doc(src, t, lo, hi)
		d.search.regex = true
		d.search.query = transmute([]u8)strings.clone("(b+)x")
		intrinsics.atomic_store(&d.search.done, true)
		append(&d.find.replace, "[$1]")
		find_view_fake(d, {4}, {101}, {4}, {2})
		d.find.current = 0
		return d
	}

	@(private = "file")
	sf_replace :: proc(bad: ^int) {
		{
			src: Sf_Src
			d := sf_replace_doc(&src, 50, 60)
			defer sf_free(d)
			r := find_replace_all_ex(d)
			n, faulted := r.replaced, r.why == .Faulted
			sf_chk(bad, faulted && n == 0, fmt.tprintf("Replace All with $1 over a refused read refuses as faulted (%d replaced, faulted=%v)", n, faulted))
			sf_untouched(bad, d, "Replace All $1")
		}
		{
			src: Sf_Src
			d := sf_replace_doc(&src, 50, 60)
			defer sf_free(d)
			faulted := find_replace_current(d)
			sf_chk(bad, faulted, "Replace (one match) with $1 over a refused read refuses as faulted")
			sf_untouched(bad, d, "Replace $1")
		}
		want := strings.concatenate({"aaa\n[", strings.repeat("b", 100, context.temp_allocator), "]\nzzz\n"}, context.temp_allocator)
		{
			src: Sf_Src
			d := sf_replace_doc(&src, 0, 0)
			defer sf_free(d)
			r := find_replace_all_ex(d)
			n, faulted := r.replaced, r.why == .Faulted
			got := string(base.pt_collect(&d.pt, context.temp_allocator))
			sf_chk(bad, !faulted && n == 1 && got == want, fmt.tprintf("control: Replace All with $1 and nothing refused replaces (%d, faulted=%v, %q)", n, faulted, got))
		}
		{
			src: Sf_Src
			d := sf_replace_doc(&src, 0, 0)
			defer sf_free(d)
			faulted := find_replace_current(d)
			got := string(base.pt_collect(&d.pt, context.temp_allocator))
			sf_chk(bad, !faulted && got == want, fmt.tprintf("control: Replace with $1 and nothing refused replaces (faulted=%v, %q)", faulted, got))
		}
	}

	// A Replace all that is refused in the middle: what it had moved in its head until then
	// stays where it was. In the filter it had saved the list's place too.
	@(private = "file")
	sf_replace_keeps :: proc(bad: ^int) {
		text := strings.repeat("row ERROR\n", 60_000, context.temp_allocator)
		for filter in ([]bool{false, true}) {
			src: Sf_Src
			d := sf_doc(&src, transmute([]u8)text, 0, 0)
			defer sf_free(d)
			append(&d.find.query, "ERROR")
			append(&d.find.replace, "E")
			find_open(d, true, true)
			find_wait(d)
			if filter {
				find_set_filter(d, true)
				d.filter_top = 7
			}
			d.filter_return = {valid = true, key = 5, top_line = 400_000, anchor = 400_004, caret = 400_009, cur = 400_004}
			d.md_fold_epoch = d.offset_epoch
			d.md_fold_flips[0] = 400_001
			append(&d.bookmarks, 10, 400_000)
			d.cursor, d.anchor, d.top = 300_000, 300_003, 200_000
			if !filter {
				d.block = true
				d.block_anchor_line_start, d.block_cursor_line_start, d.block_cursor_cell = 10, 30, 2
			}
			Kept :: struct {
				r:                                                   Filter_Return,
				fold, mark, cursor, anchor, top, list, gen, current: int,
				epoch, rev, state:                                   u64,
				block:                                               bool,
			}
			kept :: proc(d: ^Document) -> Kept {
				return {d.filter_return, d.md_fold_flips[0] if d.md_fold_epoch == d.offset_epoch else -1, d.bookmarks[1], d.cursor, d.anchor, d.top, d.filter_top, int(d.filter_gen), d.find.current, d.offset_epoch, d.revision, d.state_id, block_active(d)}
			}
			before := kept(d)
			src.lo, src.hi = 500_000, 500_100
			r := find_replace_all_ex(d)
			sf_chk(bad, r.why == .Faulted && kept(d) == before, fmt.tprintf("a refused Replace all moves nothing, filter %v (%v)\n         now    %v\n         before %v", filter, r.why, kept(d), before))
			sf_untouched(bad, d, "Replace All, refused late")
		}
	}

	// Copy in the filter view: the row runs past the refusal, so it would be cut there. And the
	// scan of a row can be clean while the read of its bytes is refused.
	@(private = "file")
	sf_filter_copy :: proc(bad: ^int) {
		text := strings.concatenate({"x one\nx ", strings.repeat("b", 9000, context.temp_allocator), "\nx end\n"}, context.temp_allocator)
		for late in ([]bool{false, true}) {
			src: Sf_Src
			app := new(App)
			defer free(app)
			app.settings = settings_default()
			d := sf_doc(&src, transmute([]u8)text, 0, 0)
			defer {sf_free(d);delete(src.seen)}
			append(&d.find.query, "x ")
			find_open(d, false, true)
			find_wait(d)
			find_set_filter(d, true)
			filter_select_all(d)
			whole, res, _ := filter_sel_text(d, FILTER_COPY_MAX, context.temp_allocator)
			sf_chk(bad, res == .Ok && whole == text[:len(text) - 1], fmt.tprintf("control: with nothing refused all three rows are copied (%v, %d bytes)", res, len(whole)))
			if late {src.repeat_from = 6} else {src.lo, src.hi = 6000, 6100}
			win: plat.Window
			plat.clipboard_set_text(nil, "before")
			filter_copy(app, d, &win)
			clip, _ := plat.clipboard_get_text(nil, context.temp_allocator)
			sf_chk(bad, clip == "before" && app.notice == "Could not copy: part of the file could not be read", fmt.tprintf("a copy over a refused read (%s) leaves the clipboard (%d bytes) and says so (%q)", "of the bytes" if late else "in the scan", len(clip), app.notice))
			sf_untouched(bad, d, "Copy in the filter view")
			for app.notice != "" {notice_next(app)}
		}
	}

	// Replace all in all tabs: the tabs that were refused are in the note, the first by name.
	@(private = "file")
	sf_replace_tabs :: proc(bad: ^int) {
		app := new(App)
		app.settings = settings_default()
		defer {
			app_destroy(app)
			free(app)
		}
		srcs: [3]Sf_Src
		text := "aaa\nbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbx\nzzz\n"
		for &s, i in srcs {
			d := sf_doc(&s, transmute([]u8)text, 0, 0)
			d.path = strings.clone(fmt.tprintf("C:\\t\\tab%d.txt", i))
			app_add(app, d)
		}
		app_activate(app, 0)
		app.find_all = true
		d := app.docs[0]
		d.find.regex = true
		append(&d.find.query, "(b+)x")
		append(&d.find.replace, "[$1]")
		find_open(d, true, true)
		for o in app.docs[1:] {find_all_adopt(o, d)}
		for o in app.docs {find_wait(o)}
		srcs[1].lo, srcs[1].hi = 10, 20
		replace_all_tabs_run(app, nil)
		one := "Replaced 2 matches in 2 tabs. Not in tab1.txt: Nothing was replaced. The file changed on disk while it was read."
		sf_chk(bad, app.notice == one, fmt.tprintf("one refused tab is named (%q)", app.notice))
		for app.notice != "" {notice_next(app)}
		replace_undo_run(app)
		for app.notice != "" {notice_next(app)}
		srcs[2].lo, srcs[2].hi = 10, 20
		for o in app.docs {find_wait(o)}
		replace_all_tabs_run(app, nil)
		two := "Replaced 1 match in 1 tab. Not in tab1.txt: Nothing was replaced. The file changed on disk while it was read. Also not in 1 other tab."
		sf_chk(bad, app.notice == two, fmt.tprintf("of two refused tabs the second is counted (%q)", app.notice))
		for app.notice != "" {notice_next(app)}
	}

	// Alt+Down from line 2, whose end lies past the refusal: no move.
	@(private = "file")
	sf_move_line :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10009, 'b', {3, 10004}), 6000, 6100)
		defer sf_free(d)
		d.anchor, d.cursor = 4, 4
		doc_move_lines(d, 1)
		sf_untouched(bad, d, "Move Line Down")
		sf_chk(bad, d.cursor == 4, fmt.tprintf("Move Line Down: the caret stays (%d)", d.cursor))
	}

	// Move Line's copies are read after its scans. A file that changes between the
	// two refuses the copy of A ("bbbb" at 4, read a second time) though every scan
	// was clean; the move must not write the zeros back.
	@(private = "file")
	sf_move_line_copy :: proc(bad: ^int) {
		src: Sf_Src
		t := make([]u8, 15, context.temp_allocator)
		copy(t, "aaa\nbbbb\ncccc\nd")
		d := sf_doc(&src, t, 0, 0)
		defer {sf_free(d); delete(src.seen)}
		src.repeat_from = 1
		d.anchor, d.cursor = 6, 6
		doc_move_lines(d, 1)
		sf_untouched(bad, d, "Move Line Down, copy refused after clean scans")
	}

	// A column-selection edit on a row whose end lies past a refusal: the row
	// counts as truncated, so a rectangle past the floor refuses instead of being
	// padded and written at the floor as if the row ended there.
	@(private = "file")
	sf_block_row :: proc(bad: ^int, t: ^plat.Text) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10006, 'x', {10000}), 5000, 5100)
		defer sf_free(d)
		r := block_set_from_points(d, t, 0, 6000, 0, 6010)
		sf_chk(bad, r == .None, fmt.tprintf("fixture: the rectangle is set (%v)", r))
		ok := block_replace(d, t, transmute([]u8)string("Z"))
		sf_chk(bad, !ok, "typing into a rectangle past a refused read refuses")
		sf_untouched(bad, d, "block_replace past a refused read")
	}

	// A grid cell edit whose row runs past a refusal. While the refusal lasts the
	// row scan stops at the same floor every time, so a snapshot taken at the floor
	// matched it; the cell [2, floor) was then spliced and the old tail stayed.
	// The commit must refuse.
	@(private = "file")
	sf_table_edit :: proc(bad: ^int) {
		src: Sf_Src
		t := sf_text(9010, 'x', {9003})
		t[0], t[1] = 'a', ','
		d := sf_doc(&src, t, 5000, 5100)
		defer sf_free(d)
		d.table = true
		d.table_delim = ','
		d.table_editing = true
		d.table_edit_line = 0
		d.table_edit_s, d.table_edit_e = 2, 4096 // the cell as a row cut at the floor shows it
		append(&d.table_edit_snap, ..t[:4096]) // the snapshot a start at the floor took
		append(&d.table_edit_buf, "NEW")
		append(&d.table_edit_orig, "old")
		table_edit_commit(d, resort = false)
		sf_untouched(bad, d, "a cell edit committed across a refused read")
	}

	// Home and End, and a triple-click line select, with a refusal more than one
	// chunk away in each direction.
	@(private = "file")
	sf_home_end :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(20009, 'b', {3, 20004}), 2000, 2100)
		defer sf_free(d)
		d.anchor, d.cursor = 9000, 9000
		doc_cursor_home(d, false)
		sf_chk(bad, d.cursor == 9000 && d.anchor == 9000, fmt.tprintf("Home leaves the caret when the line start is behind a refused read (%d)", d.cursor))
		sf_untouched(bad, d, "Home")
		doc_select_line_at(d, 9000)
		sf_chk(bad, d.cursor == 9000 && d.anchor == 9000, fmt.tprintf("a line select leaves the selection (%d..%d)", d.anchor, d.cursor))
		base.pt_take_fault(&d.pt)

		src.lo, src.hi = 15000, 15100
		d.anchor, d.cursor = 9000, 9000
		doc_cursor_end(d, false)
		sf_chk(bad, d.cursor == 9000, fmt.tprintf("End leaves the caret when the line end is past a refused read (%d)", d.cursor))
		sf_untouched(bad, d, "End")
	}

	// "abc\n" + 6000 blanks + "\n\n", refused [1000, 1100): the content row ends at
	// 4, but a select-all that took the zeros for content would stop at 6005.
	@(private = "file")
	sf_select_all :: proc(bad: ^int) {
		src: Sf_Src
		t := sf_text(6006, ' ', {3, 6004, 6005})
		copy(t, "abc")
		d := sf_doc(&src, t, 1000, 1100)
		defer sf_free(d)
		doc_select_all(d)
		sf_chk(bad, d.anchor == 0 && d.cursor == d.pt.length, fmt.tprintf("Select All over a refused tail selects the whole buffer, no trim (%d..%d of %d)", d.anchor, d.cursor, d.pt.length))
		sf_untouched(bad, d, "Select All")
	}

	// Line 2 is 5100 x's with its newline at 5103, inside the zeros a read from
	// 4099 leaves when [5000, 5050) is refused. Go to Line 3 must refuse.
	@(private = "file")
	sf_goto_line :: proc(bad: ^int) {
		src: Sf_Src
		t := sf_text(5110, 'x', {2, 5103, 5106, 5109})
		d := sf_doc(&src, t, 5000, 5050)
		defer sf_free(d)
		d.anchor, d.cursor = 1, 1
		ok := doc_goto_line(d, 3)
		sf_chk(bad, !ok && d.cursor == 1 && d.anchor == 1, fmt.tprintf("Go to Line across a refused read refuses (ok=%v, caret %d)", ok, d.cursor))
		sf_untouched(bad, d, "Go to Line")
		_, lok := doc_line_offset(d, 3)
		sf_chk(bad, !lok, "doc_line_offset reports the line as not found")
	}

	// A view toggle re-anchors doc.top to its line start; behind a refused read
	// the top stays where it was (not on the scan floor, not at the file's top).
	@(private = "file")
	sf_view_top :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(20009, 'b', {3, 20004}), 2000, 2100)
		defer sf_free(d)
		app := new(App)
		defer free(app)
		d.top = 9000
		md_view_set(app, d, .Split)
		sf_chk(bad, d.top == 9000, fmt.tprintf("a Markdown view change leaves doc.top when its line start is behind a refused read (%d)", d.top))
		sf_untouched(bad, d, "md_view_set")
		base.pt_take_fault(&d.pt)
		// The same re-anchor with nothing refused still lands on the line start.
		src.lo, src.hi = 0, 0
		d.md_mode = .Off
		d.top = 9000
		md_view_set(app, d, .Split)
		sf_chk(bad, d.top == 4, fmt.tprintf("...and with nothing refused it re-anchors to the line start (%d)", d.top))
	}

	// Nothing refused: the commands still work (so the refusals above are about
	// the refusal, not about the fixture).
	@(private = "file")
	sf_clean_control :: proc(bad: ^int) {
		src: Sf_Src
		d := sf_doc(&src, sf_text(10009, 'b', {3, 10004}), 0, 0)
		defer sf_free(d)
		d.anchor, d.cursor = 9000, 9000
		doc_cursor_home(d, false)
		sf_chk(bad, d.cursor == 4, fmt.tprintf("control: Home with nothing refused goes to the line start (%d)", d.cursor))
		doc_cursor_end(d, false)
		sf_chk(bad, d.cursor == 10004, fmt.tprintf("control: End goes to the line end (%d)", d.cursor))
		res := doc_delete_lines(d)
		sf_chk(bad, res == .Ok && d.pt.length == 8, fmt.tprintf("control: Delete Line deletes the line (%v, %d bytes left)", res, d.pt.length))
		sf_chk(bad, !base.pt_faulted(&d.pt), "control: no fault")
	}

	scan_fault_test :: proc() -> int {
		bad := 0
		fmt.println("scanfaulttest:")
		sf_delete_line_start_unknown(&bad)
		sf_delete_line_end_unknown(&bad)
		sf_move_line(&bad)
		sf_move_line_copy(&bad)
		sf_table_edit(&bad)
		{
			t: plat.Text
			if plat.text_load_faces(&t) {
				sf_block_row(&bad, &t)
			} else {
				sf_chk(&bad, false, "no fonts loaded: the block case cannot run")
			}
		}
		sf_sort(&bad)
		sf_replace(&bad)
		sf_replace_keeps(&bad)
		sf_filter_copy(&bad)
		sf_replace_tabs(&bad)
		sf_home_end(&bad)
		sf_select_all(&bad)
		sf_goto_line(&bad)
		sf_view_top(&bad)
		sf_clean_control(&bad)
		free_all(context.temp_allocator)
		return bad
	}
}
