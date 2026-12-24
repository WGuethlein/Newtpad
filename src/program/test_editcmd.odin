#+build-project-name !product
// Layer: program -- headless checks for the project notes: the line editing commands
// (linecmdtest), the selected-word highlight and Select Next (wordhitest), and
// Reopen Closed Tab + Recent Files (reopentest). The dispatch arms live in
// test_modes.odin with the rest (modeguardtest reads them there); each one is
// `return mode_done(<name>, <proc below>())`, so every verdict still exits through
// mode_done. Each case is its own procedure: test modes keep stack frames small.
package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ec_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ec_doc :: proc(src: string, path := "", crlf := false) -> Document {
		d := doc_from_content(transmute([]u8)strings.clone(src), path, .UTF8)
		d.wrap = false
		if crlf {d.eol = .CRLF}
		return d
	}

	@(private = "file")
	ec_text :: proc(d: ^Document) -> string {return doc_debug_string(d)}

	// Run `f` on a fixture, then check the text, the caret/selection, ONE undo
	// entry, and that undo gives the original back and redo the result again.
	@(private = "file")
	ec_case :: proc(bad: ^int, label, src: string, anchor, cursor: int, f: proc(d: ^Document) -> Line_Result, want: string, want_anchor, want_cursor: int, path := "", crlf := false) {
		d := ec_doc(src, path, crlf)
		defer doc_close(&d)
		d.anchor, d.cursor = anchor, cursor
		u := len(d.undo)
		r := f(&d)
		got := ec_text(&d)
		ec_chk(bad, r == .Ok && got == want, fmt.tprintf("%s: %v %q (want %q)", label, r, got, want))
		ec_chk(bad, d.anchor == want_anchor && d.cursor == want_cursor, fmt.tprintf("%s: selection [%d,%d] (want [%d,%d])", label, d.anchor, d.cursor, want_anchor, want_cursor))
		ec_chk(bad, len(d.undo) == u + 1, fmt.tprintf("%s: one undo entry (%d -> %d)", label, u, len(d.undo)))
		doc_undo(&d)
		back := ec_text(&d)
		doc_redo(&d)
		again := ec_text(&d)
		ec_chk(bad, back == src && again == want, fmt.tprintf("%s: undo gives %q back, redo %q", label, back, again))
	}

	@(private = "file")
	ec_refused :: proc(bad: ^int, label, src: string, anchor, cursor: int, f: proc(d: ^Document) -> Line_Result, want: Line_Result, path := "") {
		d := ec_doc(src, path)
		defer doc_close(&d)
		d.anchor, d.cursor = anchor, cursor
		u := len(d.undo)
		r := f(&d)
		ec_chk(bad, r == want && ec_text(&d) == src && len(d.undo) == u, fmt.tprintf("%s: %v, text and undo untouched (want %v)", label, r, want))
	}

	@(private = "file") lc_dup :: proc(d: ^Document) -> Line_Result {return doc_duplicate_lines(d)}
	@(private = "file") lc_del :: proc(d: ^Document) -> Line_Result {return doc_delete_lines(d)}
	@(private = "file") lc_join :: proc(d: ^Document) -> Line_Result {return doc_join_lines(d)}
	@(private = "file") lc_cmt :: proc(d: ^Document) -> Line_Result {return doc_toggle_line_comment(d)}
	@(private = "file") lc_trim :: proc(d: ^Document) -> Line_Result {return doc_trim_trailing(d)}
	@(private = "file") lc_up :: proc(d: ^Document) -> Line_Result {return doc_change_case(d, .Upper)}
	@(private = "file") lc_low :: proc(d: ^Document) -> Line_Result {return doc_change_case(d, .Lower)}
	@(private = "file") lc_title :: proc(d: ^Document) -> Line_Result {return doc_change_case(d, .Title)}

	@(private = "file")
	lc_part_duplicate :: proc(bad: ^int) {
		fmt.println("--- Duplicate Line ---")
		ec_case(bad, "middle line, caret moves onto the copy", "a\nb\nc", 2, 2, lc_dup, "a\nb\nb\nc", 4, 4)
		ec_case(bad, "first line", "a\nb", 0, 0, lc_dup, "a\na\nb", 2, 2)
		ec_case(bad, "last line, no final newline stays without one", "a\nb\nc", 5, 5, lc_dup, "a\nb\nc\nc", 7, 7)
		ec_case(bad, "CRLF line keeps CRLF", "a\r\nb\r\n", 3, 3, lc_dup, "a\r\nb\r\nb\r\n", 6, 6, crlf = true)
		ec_case(bad, "CRLF document, unterminated last line copies with CRLF", "a\r\nb", 3, 3, lc_dup, "a\r\nb\r\nb", 6, 6, crlf = true)
		ec_case(bad, "selection ending at column 0 does not take that line", "a\nb\nc", 0, 2, lc_dup, "a\na\nb\nc", 2, 4)
		ec_case(bad, "two-line selection duplicates both, stays selected on the copy", "a\nb\nc", 0, 3, lc_dup, "a\nb\na\nb\nc", 4, 7)
		ec_case(bad, "multi-byte line", "é\nb", 0, 0, lc_dup, "é\né\nb", 3, 3)
		ec_case(bad, "empty document", "", 0, 0, lc_dup, "\n", 1, 1)
	}

	@(private = "file")
	lc_part_delete :: proc(bad: ^int) {
		fmt.println("--- Delete Line ---")
		ec_case(bad, "middle line, caret to the next line's start", "a\nb\nc", 2, 2, lc_del, "a\nc", 2, 2)
		ec_case(bad, "first line", "a\nb\nc", 0, 0, lc_del, "b\nc", 0, 0)
		ec_case(bad, "last line takes the break before it", "a\nb\nc", 5, 5, lc_del, "a\nb", 2, 2)
		ec_case(bad, "CRLF last line takes the CRLF before it", "a\r\nb", 3, 3, lc_del, "a", 0, 0, crlf = true)
		ec_case(bad, "the only line", "abc", 1, 1, lc_del, "", 0, 0)
		ec_case(bad, "selection ending at column 0 keeps that line", "a\nb\nc", 0, 2, lc_del, "b\nc", 0, 0)
		ec_case(bad, "three-line selection", "a\nb\nc\nd\n", 1, 5, lc_del, "d\n", 0, 0)
		ec_case(bad, "multi-byte line", "x\né\ny", 2, 2, lc_del, "x\ny", 2, 2)
	}

	@(private = "file")
	lc_part_join :: proc(bad: ^int) {
		fmt.println("--- Join Lines ---")
		ec_case(bad, "caret line joins the next, its indent becomes one space", "a\n   b\nc", 0, 0, lc_join, "a b\nc", 2, 2)
		ec_case(bad, "CRLF break", "a\r\nb", 0, 0, lc_join, "a b", 2, 2, crlf = true)
		ec_case(bad, "a line already ending in a blank adds no second space", "a \nb", 0, 0, lc_join, "a b", 2, 2)
		ec_case(bad, "an empty next line adds no space", "a\n\nb", 0, 0, lc_join, "a\nb", 1, 1)
		ec_case(bad, "selection over three lines joins all, stays selected", "a\nb\nc\nd", 0, 5, lc_join, "a b c\nd", 0, 5)
		ec_refused(bad, "the last line has nothing below", "a\nb", 3, 3, lc_join, .No_Line_Below)
	}

	@(private = "file")
	lc_part_comment :: proc(bad: ^int) {
		fmt.println("--- Toggle Line Comment ---")
		{
			d := ec_doc("x", "x.c")
			defer doc_close(&d)
			ec_chk(bad, doc_line_comment_token(&d) == "//", fmt.tprintf("a .c document's token is // (%q)", doc_line_comment_token(&d)))
		}
		ec_case(bad, "caret line, caret pushed past the token", "int a;", 0, 0, lc_cmt, "// int a;", 3, 3, "x.c")
		ec_case(bad, "uncomment the caret line", "// int a;", 5, 5, lc_cmt, "int a;", 2, 2, "x.c")
		// Common indent: both lines at column 2, the inner one keeps its extra indent.
		ec_case(bad, "inserted at the COMMON indent; blank lines untouched", "  a\n\n    b", 0, 10, lc_cmt, "  // a\n\n  //   b", 0, 16, "x.c")
		ec_case(bad, "every line commented -> all come off", "  // a\n\n  //   b", 0, 16, lc_cmt, "  a\n\n    b", 0, 10, "x.c")
		// One line not commented: the whole set gets commented (again).
		ec_case(bad, "mixed -> comments every line", "// a\nb", 0, 6, lc_cmt, "// // a\n// b", 0, 12, "x.c")
		ec_case(bad, "CRLF stays CRLF", "a\r\nb", 0, 4, lc_cmt, "# a\r\n# b", 0, 8, "x.yaml", crlf = true)
		ec_case(bad, "selection ending at column 0 leaves that line", "a\nb", 0, 2, lc_cmt, "-- a\nb", 0, 5, "x.sql")
		ec_refused(bad, "JSON has no line comment", "{}", 0, 0, lc_cmt, .No_Comment, "x.json")
		ec_refused(bad, "only blank lines: nothing to change", "  \n", 0, 3, lc_cmt, .Unchanged, "x.c")
		{
			d := ec_doc("{}", "x.json")
			defer doc_close(&d)
			n := line_result_note(&d, .No_Comment, "TOGGLE LINE COMMENT")
			ec_chk(bad, n == "No line comment for JSON.", fmt.tprintf("the note names the type: %q", n))
		}
	}

	@(private = "file")
	lc_part_case :: proc(bad: ^int) {
		fmt.println("--- Upper / Lower / Title Case ---")
		ec_case(bad, "upper, Unicode", "hello wörld", 0, 12, lc_up, "HELLO WÖRLD", 0, 12)
		ec_case(bad, "lower, Unicode", "ÀB Ç", 0, 6, lc_low, "àb ç", 0, 6)
		ec_case(bad, "title, apostrophe stays in the word", "hello wÖrld it's", 0, 17, lc_title, "Hello Wörld It's", 0, 17)
		ec_case(bad, "a backwards selection stays backwards", "abc", 3, 0, lc_up, "ABC", 3, 0)
		ec_case(bad, "bare caret converts the word under it, caret stays", "foo bar", 5, 5, lc_up, "foo BAR", 5, 5)
		// Invalid UTF-8 is copied, not replaced with U+FFFD.
		ec_case(bad, "invalid UTF-8 untouched", "\xffab", 0, 3, lc_up, "\xffAB", 0, 3)
		ec_refused(bad, "already upper: nothing to change", "ABC", 0, 3, lc_up, .Unchanged)
		ec_refused(bad, "bare caret on no word", "a  b", 2, 2, lc_up, .Unchanged)
	}

	@(private = "file")
	lc_part_trim :: proc(bad: ^int) {
		fmt.println("--- Trim Trailing Whitespace ---")
		ec_case(bad, "whole document with no selection", "a  \nb\t\nc ", 1, 1, lc_trim, "a\nb\nc", 1, 1)
		ec_case(bad, "CRLF's \\r is the terminator, not whitespace", "a \r\nb", 0, 0, lc_trim, "a\r\nb", 0, 0, crlf = true)
		ec_case(bad, "selection: only its lines", "a \nb \nc ", 0, 2, lc_trim, "a\nb \nc ", 0, 1)
		ec_case(bad, "a caret in the trimmed blanks lands at the line end", "ab   \nc", 4, 4, lc_trim, "ab\nc", 2, 2)
		ec_refused(bad, "nothing trailing: no undo entry", "a\nb", 0, 0, lc_trim, .Unchanged)
	}

	// Move Line Up/Down now share the column-0 rule.
	@(private = "file")
	lc_part_move :: proc(bad: ^int) {
		fmt.println("--- Move Line, column-0 rule ---")
		d := ec_doc("a\nb\nc\n")
		defer doc_close(&d)
		d.anchor, d.cursor = 0, 2
		doc_move_lines(&d, 1) // down
		got := ec_text(&d)
		ec_chk(bad, got == "b\na\nc\n", fmt.tprintf("a selection ending at column 0 moves only its own line: %q (want %q)", got, "b\na\nc\n"))
		ec_chk(bad, d.anchor == 2 && d.cursor == 4, fmt.tprintf("...and the selection follows it: [%d,%d] (want [2,4])", d.anchor, d.cursor))
	}

	// A 100 MB single line: every command refuses (or finishes) quickly and the
	// document is unchanged.
	@(private = "file")
	lc_part_huge :: proc(bad: ^int) {
		fmt.println("--- 100 MB single line ---")
		N :: 100 * 1024 * 1024
		buf := make([]u8, N)
		for i in 0 ..< N {buf[i] = 'x' if i % 64 != 63 else ' '}
		d := doc_from_content(buf, "big.c", .UTF8)
		defer doc_close(&d)
		d.wrap = false
		fs := [?]proc(d: ^Document) -> Line_Result{lc_dup, lc_del, lc_join, lc_cmt, lc_trim, lc_up}
		names := [?]string{"duplicate", "delete", "join", "comment", "trim", "upper"}
		for pos in ([]int{0, N / 2, N}) {
			for f, i in fs {
				d.anchor, d.cursor = pos, pos
				t0 := time.tick_now()
				r := f(&d)
				ms := time.duration_milliseconds(time.tick_since(t0))
				// Upper with a bare caret converts the 63-byte word under it -- a real
				// edit, same length. Every other command must refuse the line.
				refused := r != .Ok || names[i] == "upper"
				ec_chk(bad, refused && d.pt.length == N && ms < 2000, fmt.tprintf("%s at %d: %v in %.1f ms, length unchanged", names[i], pos, r, ms))
			}
		}
		d.anchor, d.cursor = 0, N
		r := doc_change_case(&d, .Upper)
		ec_chk(bad, r == .Too_Big, fmt.tprintf("upper over the whole 100 MB selection: %v (want Too_Big)", r))
		n := line_result_note(&d, .Too_Big, "UPPER CASE")
		ec_chk(bad, strings.contains(n, "16 MB"), fmt.tprintf("...with a notice naming the limit: %q", n))
	}

	// Through command_dispatch: the read-only views and a live rectangle refuse
	// with a notice, and the result notes reach the status line.
	@(private = "file")
	lc_part_dispatch :: proc(bad: ^int) {
		fmt.println("--- dispatch: read-only, rectangle, notes ---")
		a: App
		dummy: plat.Window
		t: plat.Text
		app_new_scratch(&a)
		defer app_destroy(&a)
		ad := app_active(&a)
		doc_close(ad)
		ad^ = ec_doc("# t\n\nb\n", "x.md")
		ad.md_mode = .Preview
		cmds := [?]Command_Id{.Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Trim_Trailing_Whitespace}
		for c in cmds {
			a.notice = ""
			command_dispatch(c, {}, &a, &dummy, &t, 10)
			ec_chk(bad, ec_text(ad) == "# t\n\nb\n" && strings.contains(a.notice, "read-only"), fmt.tprintf("%v in Preview: refused, notice %q", c, a.notice))
		}
		ad.md_mode = .Off
		ad.block = true
		ad.block_anchor_line_start, ad.block_anchor_cell = 0, 0
		ad.block_cursor_line_start, ad.block_cursor_cell = 5, 1
		ad.anchor, ad.cursor = 0, 5
		a.notice = ""
		command_dispatch(.Delete_Line, {}, &a, &dummy, &t, 10)
		ec_chk(bad, ec_text(ad) == "# t\n\nb\n" && block_active(ad) && strings.contains(a.notice, "column"), fmt.tprintf("a live rectangle refuses, keeps the rectangle: notice %q", a.notice))
		block_clear(ad)
		ad.anchor, ad.cursor = 7, 7
		a.notice = ""
		command_dispatch(.Join_Lines, {}, &a, &dummy, &t, 10)
		ec_chk(bad, strings.contains(a.notice, "no line below"), fmt.tprintf("Join on the last line says so: %q", a.notice))
		ad.anchor, ad.cursor = 0, 0
		a.notice = ""
		command_dispatch(.Duplicate_Line, {}, &a, &dummy, &t, 10)
		ec_chk(bad, ec_text(ad) == "# t\n# t\n\nb\n", fmt.tprintf("Duplicate through dispatch: %q", ec_text(ad)))
		// The chords as shipped. Duplicate, Delete and Reopen are Ctrl+Shift since
		// the owner's D13 (2026-12-13); they were Ctrl+Alt only because a Binding had
		// no Shift bit, and the Ctrl+Alt rows are gone.
		chords := [?]struct {
			k:                 plat.Key,
			ctrl, alt, shift: bool,
			cmd:              Command_Id,
		}{{.D, true, false, true, .Duplicate_Line}, {.K, true, false, true, .Delete_Line}, {.J, true, false, false, .Join_Lines}, {.Slash, true, false, false, .Toggle_Line_Comment}, {.D, true, false, false, .Select_Next_Occurrence}, {.T, true, false, true, .Reopen_Closed_Tab}}
		for c in chords {
			found := false
			for b in default_bindings {
				if b.key == c.k && b.ctrl == c.ctrl && b.alt == c.alt && b.shift == c.shift && b.ctx == .Editor && b.cmd == c.cmd {found = true}
			}
			ec_chk(bad, found, fmt.tprintf("%v is bound in the editor (%v ctrl=%v alt=%v shift=%v)", c.cmd, c.k, c.ctrl, c.alt, c.shift))
			ec_chk(bad, resolve_key(c.k, c.ctrl, c.alt, .Editor, c.shift) == c.cmd, fmt.tprintf("...and the chord runs it (%v)", resolve_key(c.k, c.ctrl, c.alt, .Editor, c.shift)))
		}
		for k in ([]plat.Key{.D, .K, .T}) {
			ec_chk(bad, resolve_key(k, true, true, .Editor) == .None, fmt.tprintf("Ctrl+Alt+%v is no longer bound (%v)", k, resolve_key(k, true, true, .Editor)))
		}
	}

	linecmd_test_run :: proc() -> int {
		bad := 0
		lc_part_duplicate(&bad)
		lc_part_delete(&bad)
		lc_part_join(&bad)
		lc_part_comment(&bad)
		lc_part_case(&bad)
		lc_part_trim(&bad)
		lc_part_move(&bad)
		lc_part_huge(&bad)
		lc_part_dispatch(&bad)
		return bad
	}

	// --- wordhitest ------------------------------------------------------------------

	@(private = "file")
	wh_query :: proc(bad: ^int) {
		fmt.println("--- what lights ---")
		d := ec_doc("needle hay\nneedle")
		defer doc_close(&d)
		d.anchor, d.cursor = 3, 3
		_, ok := word_hi_query(&d)
		ec_chk(bad, !ok, "a bare caret lights nothing")
		d.anchor, d.cursor = 0, 6
		w, ok2 := word_hi_query(&d)
		ec_chk(bad, ok2 && string(w) == "needle", fmt.tprintf("a selected word lights: %v %q", ok2, string(w)))
		d.anchor, d.cursor = 6, 0
		_, ok3 := word_hi_query(&d)
		ec_chk(bad, ok3, "...selected backwards too")
		d.anchor, d.cursor = 0, 10
		_, ok4 := word_hi_query(&d)
		ec_chk(bad, !ok4, "two words (a space inside) light nothing")
		d.anchor, d.cursor = 7, 13
		_, ok5 := word_hi_query(&d)
		ec_chk(bad, !ok5, "a selection across lines lights nothing")
		long := ec_doc(strings.repeat("a", 201, context.temp_allocator))
		defer doc_close(&long)
		long.anchor, long.cursor = 0, 201
		_, ok6 := word_hi_query(&long)
		long.cursor = 200
		_, ok7 := word_hi_query(&long)
		ec_chk(bad, !ok6 && ok7, fmt.tprintf("201 bytes lights nothing, 200 does (%v %v)", ok6, ok7))
		d.table = true
		d.anchor, d.cursor = 0, 6
		_, ok8 := word_hi_query(&d)
		ec_chk(bad, !ok8, "the table view lights nothing")
	}

	@(private = "file")
	wh_ranges :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("--- whole word, case-sensitive, visible rows only ---")
		//         0      7       15      23     30       39
		src := "needle xneedle needlex Needle needle_2 needle.\nneedle"
		d := ec_doc(src)
		defer doc_close(&d)
		starts := make([dynamic]int, context.temp_allocator)
		lens := make([dynamic]int, context.temp_allocator)
		word_hi_ranges(&d, t, 10, transmute([]u8)string("needle"), &starts, &lens)
		want := []int{0, 39, 47}
		ec_chk(bad, slice.equal(starts[:], want), fmt.tprintf("starts %v (want %v)", starts[:], want))
		// Rows below the viewport are not read: a 1-row view sees only line 1.
		clear(&starts)
		clear(&lens)
		word_hi_ranges(&d, t, 1, transmute([]u8)string("needle"), &starts, &lens)
		ec_chk(bad, slice.equal(starts[:], []int{0, 39}), fmt.tprintf("a one-row view finds only that row's: %v", starts[:]))
	}

	// THE SEAM: the highlight's rects equal the find highlight's rects for the same
	// word, at a wrap boundary and across a RENDER_LINE_CAP row split.
	@(private = "file")
	wh_seam_one :: proc(bad: ^int, t: ^plat.Text, label, src: string, wrap: bool, cols, rows: int) {
		d := ec_doc(src)
		defer doc_close(&d)
		d.wrap = wrap
		d.view_cols = cols
		px := f32(16)
		cw := plat.text_char_width(t, 16)
		i := strings.index(src, "needle")
		d.anchor, d.cursor = i, i + 6
		mine: [256]plat.Quad
		nm := word_hi_rects(&d, t, px, cw, rows, mine[:])
		find_open(&d, false)
		clear(&d.find.query)
		for r in "needle" {find_input_rune(&d, r)}
		find_wait(&d)
		theirs: [256]plat.Quad
		nf := find_match_rects(&d, t, px, cw, rows, theirs[:])
		find_close(&d)
		same := nm == nf
		if same {
			for k in 0 ..< nm {
				if mine[k].pos != theirs[k].pos || mine[k].size != theirs[k].size {same = false}
			}
		}
		ec_chk(bad, nm > 0 && same, fmt.tprintf("%s: %d highlight rects == %d find rects, position and size", label, nm, nf))
		// Precondition: some occurrence is split across two visual rows, or the
		// boundary was never exercised.
		ys := map[f32]bool{}
		defer delete(ys)
		for k in 0 ..< nm {ys[mine[k].pos.y] = true}
		ec_chk(bad, nm > find_total(&d) || len(ys) > 1, fmt.tprintf("%s: the fixture reaches a row boundary (%d rects on %d rows)", label, nm, len(ys)))
	}

	@(private = "file")
	wh_seam :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("--- seam: drawn highlight == find highlight ---")
		// Word wrap at 40 columns: occurrences on the first row, at the start of a
		// continuation row, and on a hanging-indent row.
		w := "    needle aaa bbb ccc ddd eee fff needle ggg hhh needle iii jjj kkk lll mmm needle\nneedle"
		wh_seam_one(bad, t, "word wrap at 40", w, true, 40, 12)
		// No wrap, one line past RENDER_LINE_CAP with an occurrence straddling the
		// capped row split: drawn on both rows, by both producers.
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, "needle ")
		for strings.builder_len(b) < RENDER_LINE_CAP - 3 {strings.write_string(&b, "x")}
		strings.write_string(&b, " needle tail needle")
		wh_seam_one(bad, t, "capped row split", strings.to_string(b), false, 0, 4)
	}

	// THE LINE BREAK IN THE HIGHLIGHT (an earlier change, the owner's four "asd" lines). The
	// seam is the drawn rect against the text's own extent: a word highlight and a
	// selection of a word cover exactly its cells; a selection draws the newline
	// hint (0.4 of a cell) only on a row whose LINE BREAK it contains -- never on
	// the last selected line when its break is outside, never past the file's last
	// line with no break, never at a soft wrap. Against range_rects, the producer
	// that has no hint at all, so the two may differ only by that hint.
	@(private = "file")
	wh_eol :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("--- the line break: word highlight and selection widths ---")
		px := f32(16)
		cw := plat.text_char_width(t, 16)
		hint := cw * 0.4
		near :: proc(a, b: f32) -> bool {return abs(a - b) < 0.01}
		Fx :: struct {
			name: string,
			src:  string,
			crlf: bool,
		}
		fxs := [?]Fx{{"LF", "asd\nasd\nasd\nasd\n", false}, {"LF, no final break", "asd\nasd\nasd\nasd", false}, {"CRLF", "asd\r\nasd\r\nasd\r\nasd\r\n", true}}
		for fx in fxs {
			// (Field wrap is not in this matrix: "asd" has no fields, and with none
			// found the product's field wrap does not wrap -- (4) below is the soft-
			// wrap case both wraps share, the hint rule being per row.)
			for wrap_mode in 0 ..< 2 {
				d := ec_doc(fx.src, "", fx.crlf)
				defer doc_close(&d)
				wnames := [2]string{"no wrap", "word wrap"}
				wname := wnames[wrap_mode]
				if wrap_mode == 1 {d.wrap, d.view_cols = true, 40}
				nl := 2 if fx.crlf else 1
				ls := [4]int{0, 3 + nl, 2 * (3 + nl), 3 * (3 + nl)} // line starts
				L := d.pt.length
				lab := fmt.tprintf("%s, %s", fx.name, wname)
				sel_rects :: proc(d: ^Document, t: ^plat.Text, px, cw: f32) -> []plat.Quad {
					out := make([]plat.Quad, 32, context.temp_allocator)
					n := doc_selection_rects(d, t, px, cw, 12, out)
					return out[:n]
				}
				// (1) A word on every line: double-click (word_range_at), then the
				// word highlight, then Ctrl+D x3 -- each selection and every other
				// occurrence exactly three cells, the last line's included.
				for k in 0 ..< 4 {
					lo, hi, ok := word_range_at(&d, ls[k] + 1)
					d.anchor, d.cursor = lo, hi
					ec_chk(bad, ok && lo == ls[k] && hi == ls[k] + 3, fmt.tprintf("%s: double-click on line %d selects the word alone [%d,%d]", lab, k + 1, lo, hi))
					s := sel_rects(&d, t, px, cw)
					ec_chk(bad, len(s) == 1 && near(s[0].size.x, 3 * cw), fmt.tprintf("%s: line %d's word selection is 3 cells wide (%d rects, %.2f, want %.2f)", lab, k + 1, len(s), s[0].size.x if len(s) > 0 else -1, 3 * cw))
					hr: [8]plat.Quad
					nh := word_hi_rects(&d, t, px, cw, 12, hr[:])
					all3 := nh == 4
					for q in hr[:nh] {all3 = all3 && near(q.size.x, 3 * cw)}
					ec_chk(bad, all3, fmt.tprintf("%s: from line %d, 4 word highlights, each 3 cells wide (%d)", lab, k + 1, nh))
				}
				d.anchor, d.cursor = 1, 1
				doc_select_next(&d)
				for k in 1 ..< 4 {
					doc_select_next(&d)
					s := sel_rects(&d, t, px, cw)
					ec_chk(bad, d.anchor == ls[k] && d.cursor == ls[k] + 3 && len(s) == 1 && near(s[0].size.x, 3 * cw), fmt.tprintf("%s: Ctrl+D #%d selects line %d's word alone, 3 cells [%d,%d]", lab, k + 1, k + 1, d.anchor, d.cursor))
				}
				// (2) A line selection (triple-click / Shift+Down: the break included)
				// is not a word -- nothing else lights -- and draws the hint on its
				// one row.
				d.anchor, d.cursor = ls[0], ls[1]
				q, qok := word_hi_query(&d)
				ec_chk(bad, !qok, fmt.tprintf("%s: a line selection with its break is not a word (%q)", lab, string(q)))
				s := sel_rects(&d, t, px, cw)
				ec_chk(bad, len(s) == 1 && near(s[0].size.x, 3 * cw + hint), fmt.tprintf("%s: a selected line with its break: 3 cells + the hint (%.2f)", lab, s[0].size.x if len(s) > 0 else -1))
				// (3) Ctrl+A, and a drag from line 1 col 0 to line 4 col 3 (the last
				// break outside): the hint on exactly the rows whose break is in.
				for sel in ([2][2]int{{0, L}, {0, ls[3] + 3}}) {
					d.anchor, d.cursor = sel[0], sel[1]
					s = sel_rects(&d, t, px, cw)
					ok := len(s) == 4
					for r, k in s[:min(len(s), 4)] {
						brk := ls[k] + 3 < L && ls[k] + 3 < sel[1] // this row's break is selected
						want := 3 * cw + (hint if brk else 0)
						ok = ok && near(r.size.x, want)
					}
					ec_chk(bad, ok, fmt.tprintf("%s: selection [%d,%d]: 4 rows, the hint only where the row's break is selected (%v)", lab, sel[0], sel[1], [4]f32{s[0].size.x if len(s) > 0 else -1, s[1].size.x if len(s) > 1 else -1, s[2].size.x if len(s) > 2 else -1, s[3].size.x if len(s) > 3 else -1}))
				}
			}
		}
		// (4) A SOFT wrap is not a line break: a selection across a wrapped line
		// draws on every row exactly what range_rects (no hint) draws for the same
		// bytes, except the row that ends at the real break.
		src := "word word word word word word word word word word word word word word word word\nnext\n"
		{
			d := ec_doc(src)
			defer doc_close(&d)
			d.wrap, d.view_cols = true, 24
			nlpos := strings.index(src, "\n")
			d.anchor, d.cursor = 0, nlpos + 3 // into "next"
			sel: [16]plat.Quad
			ns := doc_selection_rects(&d, t, px, cw, 12, sel[:])
			starts := []int{0}
			lens := []int{nlpos + 3}
			rr: [16]plat.Quad
			nr := range_rects(&d, t, px, cw, 12, {starts = starts, lens = lens}, {}, rr[:])
			ok := ns == nr && ns >= 4
			breaks := 0
			for k in 0 ..< min(ns, nr) {
				dw := sel[k].size.x - rr[k].size.x
				if near(dw, hint) {breaks += 1} else if !near(dw, 0) {ok = false}
			}
			ec_chk(bad, ok && breaks == 1, fmt.tprintf("word wrap at 24: %d selection rows == %d range rows, the hint on the one real break only (%d)", ns, nr, breaks))
			// (5) A range that starts ON a wrap point is on the row below it alone, for
			// the find marks and for the selection (reported 2026-08-02: a sliver above).
			it := visible_begin(&d, t, 12)
			_, _, at, _, _, _, _ := visible_next(&it)
			d.anchor, d.cursor = at, at + 4
			nr = range_rects(&d, t, px, cw, 12, {starts = []int{at}, lens = []int{4}}, {}, rr[:])
			ns = doc_selection_rects(&d, t, px, cw, 12, sel[:])
			below := row_rect_y(px, 1)
			ec_chk(bad, nr == 1 && ns == 1 && near(rr[0].pos.y, below) && near(sel[0].pos.y, below) && rr[0].size.x > cw * 3, fmt.tprintf("a range that starts at the wrap point %d: one mark (%d) and one selection (%d), on the second row", at, nr, ns))
		}
	}

	@(private = "file")
	wh_huge :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("--- 100 MB single line ---")
		N :: 100 * 1024 * 1024
		buf := make([]u8, N)
		for i in 0 ..< N {buf[i] = 'x' if i % 16 != 15 else ' '}
		copy(buf[N / 2:], "needle ") // N/2 - 1 is already a space
		d := doc_from_content(buf, "big.txt", .UTF8)
		defer doc_close(&d)
		d.wrap = false
		d.anchor, d.cursor = 0, 15
		out: [256]plat.Quad
		t0 := time.tick_now()
		n := word_hi_rects(&d, t, 16, plat.text_char_width(t, 16), 40, out[:])
		ms := time.duration_milliseconds(time.tick_since(t0))
		ec_chk(bad, ms < 200, fmt.tprintf("one frame's highlight on a 100 MB line: %d rects in %.1f ms", n, ms))
		// Ctrl+D with the full budget: found, or a give-up notice -- never a hang.
		d.anchor, d.cursor = N / 2, N / 2 + 6
		t1 := time.tick_now()
		r := doc_select_next(&d)
		ms2 := time.duration_milliseconds(time.tick_since(t1))
		ec_chk(bad, r == .Only_One || r == .Gave_Up, fmt.tprintf("Ctrl+D on a word with one use in 100 MB: %v in %.0f ms", r, ms2))
		ec_chk(bad, ms2 < 3000, "...bounded")
		d.anchor, d.cursor = N / 2 + 2, N / 2 + 2
		r2 := doc_select_next(&d)
		ec_chk(bad, r2 == .Selected_Word && d.anchor == N / 2 && d.cursor == N / 2 + 6, fmt.tprintf("bare caret selects the word: %v [%d,%d]", r2, d.anchor, d.cursor))
		d.anchor, d.cursor = 5, 5
		r3 := doc_select_next(&d)
		ec_chk(bad, r3 == .Selected_Word || r3 == .No_Word, fmt.tprintf("bare caret in a 15-byte word: %v", r3))
	}

	@(private = "file")
	wh_select_next :: proc(bad: ^int) {
		fmt.println("--- Select Next Occurrence ---")
		//          0   4   8      15  19
		d := ec_doc("foo bar foobar foo\nfoo")
		defer doc_close(&d)
		d.anchor, d.cursor = 1, 1
		r := doc_select_next(&d)
		ec_chk(bad, r == .Selected_Word && d.anchor == 0 && d.cursor == 3, fmt.tprintf("no selection: the caret's word: %v [%d,%d]", r, d.anchor, d.cursor))
		r = doc_select_next(&d)
		ec_chk(bad, r == .Found && d.anchor == 15 && d.cursor == 18, fmt.tprintf("next WHOLE-word use skips foobar: %v [%d,%d]", r, d.anchor, d.cursor))
		r = doc_select_next(&d)
		ec_chk(bad, r == .Found && d.anchor == 19 && d.cursor == 22, fmt.tprintf("next line: %v [%d,%d]", r, d.anchor, d.cursor))
		r = doc_select_next(&d)
		ec_chk(bad, r == .No_More && carets_count(&d) == 3 && d.anchor == 19, fmt.tprintf("all three have a caret now: %v, %d carets [%d,%d]", r, carets_count(&d), d.anchor, d.cursor))
		carets_end(&d)
		r = doc_select_next(&d)
		ec_chk(bad, r == .Wrapped && d.anchor == 0 && d.cursor == 3, fmt.tprintf("from the last one alone it wraps to the top: %v [%d,%d]", r, d.anchor, d.cursor))
		ec_chk(bad, select_next_note(r) == "Select Next went back to the top.", "...with a notice")
		// Part of a word finds it anywhere (not whole-word).
		d.anchor, d.cursor = 8, 10 // "fo" of foobar
		r = doc_select_next(&d)
		ec_chk(bad, r == .Found && d.anchor == 15, fmt.tprintf("a part-word selection finds substrings: %v [%d,%d]", r, d.anchor, d.cursor))
		e := ec_doc("one two")
		defer doc_close(&e)
		e.anchor, e.cursor = 0, 3
		r = doc_select_next(&e)
		ec_chk(bad, r == .Only_One && e.anchor == 0 && e.cursor == 3, fmt.tprintf("the only use: %v, selection kept", r))
		e.anchor, e.cursor = 3, 3
		r = doc_select_next(&e)
		ec_chk(bad, r == .Selected_Word && e.anchor == 0 && e.cursor == 3, fmt.tprintf("a caret just past a word is on it: %v [%d,%d]", r, e.anchor, e.cursor))
		g := ec_doc("ab   ab")
		defer doc_close(&g)
		g.anchor, g.cursor = 3, 3
		r = doc_select_next(&g)
		ec_chk(bad, r == .No_Word, fmt.tprintf("caret between blanks: %v", r))
		g.anchor, g.cursor = 0, 2
		r = doc_select_next_budget(&g, 2)
		ec_chk(bad, r == .Gave_Up, fmt.tprintf("a spent budget gives up: %v", r))
	}

	@(private = "file")
	wh_dispatch :: proc(bad: ^int) {
		fmt.println("--- dispatch ---")
		a: App
		dummy: plat.Window
		t: plat.Text
		app_new_scratch(&a)
		defer app_destroy(&a)
		ad := app_active(&a)
		doc_close(ad)
		ad^ = ec_doc("ab x ab")
		ad.anchor, ad.cursor = 5, 7
		a.notice = ""
		command_dispatch(.Select_Next_Occurrence, {}, &a, &dummy, &t, 10)
		ec_chk(bad, ad.anchor == 0 && ad.cursor == 2 && strings.contains(a.notice, "went back to the top"), fmt.tprintf("Ctrl+D wraps with a notice: [%d,%d] %q", ad.anchor, ad.cursor, a.notice))
	}

	wordhi_test_run :: proc() -> int {
		bad := 0
		t: plat.Text
		if !plat.text_load_faces(&t) {
			fmt.println("  FAIL no fonts loaded")
			return 1
		}
		saved_hs := H_SCROLL
		defer H_SCROLL = saved_hs
		H_SCROLL = 0
		wh_query(&bad)
		wh_ranges(&bad, &t)
		wh_seam(&bad, &t)
		wh_eol(&bad, &t)
		wh_select_next(&bad)
		wh_huge(&bad, &t)
		wh_dispatch(&bad)
		return bad
	}

	// --- reopentest ------------------------------------------------------------------

	@(private = "file")
	ro_fixture_dir :: proc() -> string {
		root := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		dir := strings.concatenate({root, "\\reopen-fixtures"}, context.temp_allocator)
		plat.dir_create(dir)
		return dir
	}

	@(private = "file")
	ro_write :: proc(name, body: string) -> string {
		p := strings.concatenate({ro_fixture_dir(), "\\", name}, context.temp_allocator)
		plat.file_write_atomic(p, transmute([]u8)body)
		return p
	}

	@(private = "file")
	ro_slot_of :: proc(a: ^App, path: string) -> int {
		for d, i in a.docs {if d != nil && d.path == path {return i}}
		return -1
	}

	@(private = "file")
	ro_stack :: proc(bad: ^int) {
		fmt.println("--- close, reopen: caret, selection, scroll, view ---")
		p1 := ro_write("one.txt", "alpha\nbeta\ngamma\ndelta\n")
		p2 := ro_write("two.txt", "second file\n")
		a: App
		dummy: plat.Window
		t: plat.Text
		app_new_scratch(&a)
		defer app_destroy(&a)
		closed_clear(&a)
		ec_chk(bad, app_open_path(&a, p1) && app_open_path(&a, p2), "two fixtures open")
		d1 := a.docs[ro_slot_of(&a, p1)]
		d1.anchor, d1.cursor, d1.top = 6, 9, 6
		doc_view_apply(d1, Doc_View{wrap = true, md_mode = .Off, table = false, field_wrap = false})
		request_close_tab(&a, ro_slot_of(&a, p1), &dummy)
		request_close_tab(&a, ro_slot_of(&a, p2), &dummy)
		ec_chk(bad, ro_slot_of(&a, p1) < 0 && len(a.closed) == 2, fmt.tprintf("both closed, stack %d", len(a.closed)))
		// Untitled tabs are not kept.
		before := len(a.closed)
		scratch := -1
		for d, i in a.docs {if d != nil && d.path == "" {scratch = i}}
		if scratch >= 0 {request_close_tab(&a, scratch, &dummy)}
		ec_chk(bad, len(a.closed) == before, "closing an untitled tab pushes nothing")
		command_dispatch(.Reopen_Closed_Tab, {}, &a, &dummy, &t, 10)
		ad := app_active(&a)
		ec_chk(bad, ad != nil && ad.path == p2, "the newest closed comes back first")
		command_dispatch(.Reopen_Closed_Tab, {}, &a, &dummy, &t, 10)
		ad = app_active(&a)
		ok := ad != nil && ad.path == p1
		ec_chk(bad, ok, "then the one before it")
		if ok {
			ec_chk(bad, ad.anchor == 6 && ad.cursor == 9 && ad.top == 6 && ad.wrap, fmt.tprintf("selection, scroll and wrap restored: [%d,%d] top %d wrap %v", ad.anchor, ad.cursor, ad.top, ad.wrap))
		}
		a.notice = ""
		command_dispatch(.Reopen_Closed_Tab, {}, &a, &dummy, &t, 10)
		ec_chk(bad, strings.contains(a.notice, "No closed tabs"), fmt.tprintf("an empty stack says so: %q", a.notice))
		// A file gone from disk: refused with a notice, entry dropped.
		request_close_tab(&a, ro_slot_of(&a, p2), &dummy)
		plat.file_delete(p2)
		a.notice = ""
		command_dispatch(.Reopen_Closed_Tab, {}, &a, &dummy, &t, 10)
		notice_tick(&a, false) // the end of the frame says why (open_fails_say)
		ec_chk(bad, strings.contains(a.notice, "Could not open") && strings.contains(a.notice, "There is no file with this name") && len(a.closed) == 0, fmt.tprintf("a gone file: %q, stack %d", a.notice, len(a.closed)))
		// The cap, and a second close of one path replacing its entry.
		for k in 0 ..< CLOSED_MAX + 5 {
			fake := new(Document)
			fake.kind = .Text
			fake.path = fmt.tprintf("C:\\nowhere\\f%d.txt", k)
			closed_push(&a, fake)
			free(fake)
		}
		ec_chk(bad, len(a.closed) == CLOSED_MAX && a.closed[CLOSED_MAX - 1].path == fmt.tprintf("C:\\nowhere\\f%d.txt", CLOSED_MAX + 4), fmt.tprintf("capped at %d, newest last", len(a.closed)))
		fake := new(Document)
		fake.kind = .Text
		fake.path = "C:\\NOWHERE\\F10.TXT"
		closed_push(&a, fake)
		free(fake)
		n := 0
		for c in a.closed {if same_file_name(c.path, "C:\\nowhere\\f10.txt") {n += 1}}
		ec_chk(bad, n == 1 && len(a.closed) == CLOSED_MAX, "a second close of one path replaces its entry")
		closed_clear(&a)
		closed_save(&a)
	}

	@(private = "file")
	ro_persist :: proc(bad: ^int) {
		fmt.println("--- persistence: closed.txt, session.txt untouched ---")
		dir, _ := session_dir()
		p1 := ro_write("keep.txt", "k1\nk2\n")
		{
			a: App
			dummy: plat.Window
			app_new_scratch(&a)
			defer app_destroy(&a)
			closed_clear(&a)
			app_open_path(&a, p1)
			d := app_active(&a)
			d.anchor, d.cursor = 1, 3
			request_close_tab(&a, ro_slot_of(&a, p1), &dummy)
			ec_chk(bad, session_save(&a), "session saved")
		}
		sess, _ := plat.file_read_all(strings.concatenate({dir, "\\session.txt"}, context.temp_allocator), context.temp_allocator)
		s := string(sess)
		ec_chk(bad, strings.has_prefix(s, "newtpad-session 6"), fmt.tprintf("session.txt is still format 6: %q", s[:min(len(s), 20)]))
		ec_chk(bad, !strings.contains(s, "keep.txt"), "...and does not name the closed tab (an older build would read it as a tab)")
		cl, _ := plat.file_read_all(strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator), context.temp_allocator)
		ec_chk(bad, strings.has_prefix(string(cl), CLOSED_HEADER) && strings.contains(string(cl), "keep.txt"), fmt.tprintf("closed.txt holds it: %q", string(cl)))
		{
			a: App
			defer app_destroy(&a)
			session_restore(&a)
			ok := len(a.closed) == 1 && a.closed[0].path == p1 && a.closed[0].anchor == 1 && a.closed[0].cursor == 3
			ec_chk(bad, ok, fmt.tprintf("a restore brings the stack back: %d entries", len(a.closed)))
		}
		// The previous build's store: a format-6 session.txt and no closed.txt.
		plat.file_delete(strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator))
		fixture := fmt.tprintf("newtpad-session 6\nactive 0\n0 0 0 0 0 - %s\n", p1)
		plat.file_write_atomic(strings.concatenate({dir, "\\session.txt"}, context.temp_allocator), transmute([]u8)fixture)
		{
			a: App
			defer app_destroy(&a)
			r := session_restore(&a)
			tabs := 0
			for d in a.docs {if d != nil {tabs += 1}}
			ec_chk(bad, len(a.closed) == 0, fmt.tprintf("a previous-format store restores with an empty stack (restore %v, %d tabs)", r, tabs))
		}
		// A newer or foreign closed.txt is an empty stack, never a crash.
		plat.file_write_atomic(strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator), transmute([]u8)string("newtpad-closed 9\n1 2 3 0 0 0 C:\\x.txt\n"))
		{
			a: App
			defer app_destroy(&a)
			closed_load(&a)
			ec_chk(bad, len(a.closed) == 0, "a newer closed.txt loads as empty")
		}
		plat.file_write_atomic(strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator), transmute([]u8)string("newtpad-closed 1\ngarbage\n1 2 3 0 0 0 C:\\ok.txt\n"))
		{
			a: App
			defer app_destroy(&a)
			closed_load(&a)
			ec_chk(bad, len(a.closed) == 1 && a.closed[0].path == "C:\\ok.txt", "a malformed line drops only itself")
		}
		plat.file_delete(strings.concatenate({dir, "\\closed.txt"}, context.temp_allocator))
		plat.file_delete(strings.concatenate({dir, "\\session.txt"}, context.temp_allocator))
	}

	@(private = "file")
	ro_recent :: proc(bad: ^int) {
		fmt.println("--- Recent Files ---")
		f, fok := recent_file()
		ec_chk(bad, fok && strings.has_prefix(f, os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)), fmt.tprintf("the store is under NEWTPAD_SESSION_DIR: %q", f))
		plat.file_delete(f)
		recent_reset()
		ps: [3]string
		for k in 0 ..< 3 {ps[k] = ro_write(fmt.tprintf("r%d.txt", k), "x\n")}
		a: App
		dummy: plat.Window
		t: plat.Text
		app_new_scratch(&a)
		defer app_destroy(&a)
		for p in ps {app_open_path(&a, p)}
		l := recent_list()
		ec_chk(bad, len(l) == 3 && l[0] == ps[2] && l[2] == ps[0], fmt.tprintf("most recent first: %v", l))
		app_open_path(&a, ps[0]) // already open: still moves to the front
		l = recent_list()
		ec_chk(bad, len(l) == 3 && l[0] == ps[0], "re-opening moves it to the front, no duplicate")
		raw, _ := plat.file_read_all(f, context.temp_allocator)
		ec_chk(bad, strings.has_prefix(string(raw), RECENT_HEADER), "recent.txt has its header")
		// Another window's write is seen (stamp sync).
		plat.file_write_atomic(f, transmute([]u8)fmt.tprintf("%s\n%s\n", RECENT_HEADER, ps[1]))
		time.sleep(20 * time.Millisecond)
		l = recent_list()
		ec_chk(bad, len(l) == 1 && l[0] == ps[1], fmt.tprintf("another window's rewrite is read: %v", l))
		// The cap.
		for k in 0 ..< RECENT_MAX + 4 {recent_add(fmt.tprintf("C:\\nowhere\\n%d.txt", k))}
		l = recent_list()
		ec_chk(bad, len(l) == RECENT_MAX, fmt.tprintf("capped at %d", len(l)))
		// The palette list: a gone file is dimmed, and picking it removes it.
		recent_add(ps[1])
		recent_add(ps[2])
		plat.file_delete(ps[1])
		ok := palette_open_recent(&a)
		ec_chk(bad, ok && a.palette.active && a.palette.pick == .Recent_Files, "File > Open Recent opens the palette's Recent Files list")
		gone := -1
		for p, i in a.palette.recent {if p == ps[1] {gone = i}}
		ec_chk(bad, gone >= 0 && a.palette.recent_missing[gone] && !a.palette.recent_missing[0], "the gone file is marked missing, the present one is not")
		for r, i in a.palette.results {if r.item == gone {a.palette.selected = i}}
		a.notice = ""
		palette_execute(&a, &dummy, &t, 10)
		l = recent_list()
		still := false
		for p in l {if p == ps[1] {still = true}}
		ec_chk(bad, !still && strings.contains(a.notice, "is gone"), fmt.tprintf("picking it removes it with a notice: %q", a.notice))
		// Picking a present file opens it.
		palette_open_recent(&a)
		a.palette.selected = 0
		palette_execute(&a, &dummy, &t, 10)
		ad := app_active(&a)
		ec_chk(bad, ad != nil && ad.path == ps[2], fmt.tprintf("picking a present file opens it: %q", ad.path if ad != nil else ""))
		// A newer build's file is never overwritten.
		newer := fmt.tprintf("newtpad-recent 2\n%s\n", ps[0])
		plat.file_write_atomic(f, transmute([]u8)newer)
		recent_add(ps[2])
		raw2, _ := plat.file_read_all(f, context.temp_allocator)
		ec_chk(bad, string(raw2) == newer, "a newer-format recent.txt is left as it is")
		// Empty: the command says so instead of opening an empty list.
		plat.file_delete(f)
		recent_reset()
		os.set_env("NEWTPAD_SESSION_DIR", fmt.tprintf("%s\\empty-store", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)))
		a.notice = ""
		command_dispatch(.Open_Recent, {}, &a, &dummy, &t, 10)
		ec_chk(bad, strings.contains(a.notice, "No recent files"), fmt.tprintf("nothing recorded: %q", a.notice))
		plat.file_delete(fmt.tprintf("%s\\recent.txt", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)))
		for p in ps {plat.file_delete(p)}
		recent_reset()
	}

	// Without NEWTPAD_SESSION_DIR a headless run has no store at all.
	@(private = "file")
	ro_refused :: proc(bad: ^int) {
		fmt.println("--- headless without NEWTPAD_SESSION_DIR: no store ---")
		saved := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer delete(saved)
		os.unset_env("NEWTPAD_SESSION_DIR")
		_, ok := recent_file()
		ec_chk(bad, !ok, "recent.txt is refused")
		ec_chk(bad, !recent_add("C:\\x.txt"), "...and recent_add writes nothing")
		os.set_env("NEWTPAD_SESSION_DIR", saved)
		recent_reset()
	}

	reopen_test_run :: proc() -> int {
		bad := 0
		root := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer delete(root)
		ro_stack(&bad)
		ro_persist(&bad)
		ro_recent(&bad)
		os.set_env("NEWTPAD_SESSION_DIR", root)
		ro_refused(&bad)
		_ = filepath.SEPARATOR
		_ = base.Encoding.UTF8
		return bad
	}
}
