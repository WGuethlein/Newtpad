#+build-project-name !product
// Layer: program -- `textstatetest`: the text of a tab and what belongs to it.
//
//   A  line endings: the mode is part of a state, undo restores all of it, and
//      everything that names a place in the text keeps its place
//   B  Format Document writes the line endings the file has
//   C  a run of Backspace, Delete or Enter is one step of the history, and what ends it
//   D  the limits of the history: steps, bytes, and the memory the PC has left
//   E  a paste and a copy of text with half a surrogate pair
//   F  damaged files: what they open as, what is said, and the bytes after a save
//   G  one key at each caret stop of a damaged text (test_characters.odin)
//
// Everything is compared with a value made another way: a caret's new place with a
// marker character sent through the conversion, line numbers with a count over the
// text, a file with its bytes on disk.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ts_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	ts_scratch: string // this run's own folder, on the heap

	@(private = "file")
	ts_path :: proc(name: string) -> string {return fmt.tprintf("%s\\%s", ts_scratch, name)}
	@(private = "file")
	ts_write :: proc(p, s: string) {_ = os.write_entire_file(p, transmute([]u8)s)}
	@(private = "file")
	ts_disk :: proc(p: string) -> string {
		b, ok := plat.file_read_all(p, context.temp_allocator)
		return string(b) if ok else "<missing>"
	}
	@(private = "file")
	ts_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}
	@(private = "file")
	ts_index :: proc(d: ^Document) {
		if d.idx.th == nil {doc_index_start(d)}
		for !doc_index_done(d) && !doc_index_faulted(d) {thread.yield()}
		for doc_hashes_pending(d) {thread.yield()}
	}
	@(private = "file")
	ts_open :: proc(name, body: string) -> (^Document, string) {
		p := ts_path(name)
		ts_write(p, body)
		d := new(Document)
		if !doc_open_into(d, p) {fmt.printfln("  (could not open %q)", p)}
		ts_index(d)
		return d, p
	}
	@(private = "file")
	ts_close :: proc(d: ^Document) {
		p := strings.clone(d.path, context.temp_allocator)
		doc_close(d)
		free(d)
		if p != "" {os.remove(p)}
	}
	@(private = "file")
	ts_caret :: proc(d: ^Document, at: int) {d.cursor, d.anchor = at, at}
	@(private = "file")
	ts_type :: proc(d: ^Document, s: string) {
		for r in s {if r == '\n' {doc_insert_newline(d)} else {doc_insert_rune(d, r)}}
	}
	// A short form of a long text for a FAIL line.
	@(private = "file")
	ts_show :: proc(s: string) -> string {
		return fmt.tprintf("%q", s) if len(s) <= 60 else fmt.tprintf("%q... (%d bytes)", s[:60], len(s))
	}

	// The line count and line numbers against a count over the text itself. `known`
	// is how many of `asked` places the index answers.
	@(private = "file")
	ts_lines :: proc(d: ^Document) -> (count, want, wrong, asked, known: int) {
		text := ts_text(d)
		count, want = doc_line_count(d), strings.count(text, "\n") + 1
		step := max(1, len(text) / 300)
		ln, at := 0, 0
		for off := 0; off <= len(text); off += step {
			for ; at < off; at += 1 {if text[at] == '\n' {ln += 1}}
			asked += 1
			if n, exact := doc_line_no_at(d, off); exact {
				known += 1
				if n != ln {wrong += 1}
			}
		}
		return
	}

	// One whole state: text, mode, caret, bookmarks, and every line number known and right.
	@(private = "file")
	ts_state :: proc(bad: ^int, d: ^Document, text: string, eol: base.Line_Ending, cursor, anchor: int, marks: []int, label: string) {
		got := ts_text(d)
		count, want, wrong, asked, known := ts_lines(d)
		ok := got == text && d.eol == eol && d.cursor == cursor && d.anchor == anchor && slice.equal(d.bookmarks[:], marks) && count == want && wrong == 0 && known == asked
		ts_chk(bad, ok, fmt.tprintf(
			"%s: %s, mode %v, caret %d from %d, bookmarks %v, %d lines (the text has %d), %d of %d line numbers known, %d wrong (want %s, %v, %d from %d, %v)",
			label, ts_show(got), d.eol, d.cursor, d.anchor, d.bookmarks[:], count, want, known, asked, wrong, ts_show(text), eol, cursor, anchor, marks,
		))
	}

	text_state_test :: proc() -> int {
		bad := 0
		fmt.println("textstatetest:")
		ts_scratch = fmt.aprintf("%s\\newtpad-textstate-%d", os.get_env("TEMP", context.temp_allocator), plat.process_id())
		plat.dir_create(ts_scratch)
		defer os.remove_all(ts_scratch)
		ts_eol_part(&bad)
		ts_eol_places_part(&bad)
		ts_eol_long_part(&bad)
		ts_eol_refuse_part(&bad)
		ts_format_part(&bad)
		ts_runs_part(&bad)
		ts_runs_random_part(&bad)
		ts_limits_part(&bad)
		ts_paste_part(&bad)
		ts_damaged_part(&bad)
		ts_odd_part(&bad)
		ts_ask_part(&bad)
		ts_choice_part(&bad)
		ts_run_ends_part(&bad)
		ts_copy_stray_part(&bad)
		ts_find_stray_part(&bad)
		ts_join_part(&bad)
		ts_marks_part(&bad)
		ts_odd_grows_part(&bad)
		text_characters_part(&bad)
		return bad
	}

	// --- A: line endings ------------------------------------------------------------
	@(private = "file")
	ts_eol_part :: proc(bad: ^int) {
		fmt.println("-- A1: a line-ending change, undo, redo --")
		{
			d, p := ts_open("a1.txt", "one\ntwo\nthree\n")
			doc_bookmark_toggle_at(d, 4)
			doc_bookmark_toggle_at(d, 14)
			d.anchor, d.cursor = 5, 10
			doc_set_line_ending(d, .CRLF)
			ts_state(bad, d, "one\r\ntwo\r\nthree\r\n", .CRLF, 12, 6, {5, 17}, "A1 LF to CRLF")
			doc_undo(d)
			ts_state(bad, d, "one\ntwo\nthree\n", .LF, 10, 5, {4, 14}, "A1 undo")
			doc_redo(d)
			ts_state(bad, d, "one\r\ntwo\r\nthree\r\n", .CRLF, 12, 6, {5, 17}, "A1 redo")
			doc_undo(d)
			ts_caret(d, 14)
			ts_type(d, "\nfour")
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "one\ntwo\nthree\n\nfour", fmt.tprintf("A1 undo, Enter, saved: the file has one kind of line ending (%q)", ts_disk(p)))
			ts_close(d)
		}
		{
			// The audit's sequence: a CRLF file, three Enters, then LF.
			d, _ := ts_open("a2.txt", "a\r\nb\r\nc\r\nd")
			ts_caret(d, d.pt.length)
			ts_type(d, "\n\n\n")
			doc_set_line_ending(d, .LF)
			ts_state(bad, d, "a\nb\nc\nd\n\n\n", .LF, 10, 10, {}, "A2 three Enters in a CRLF file, then LF")
			doc_undo(d)
			ts_state(bad, d, "a\r\nb\r\nc\r\nd\r\n\r\n\r\n", .CRLF, 16, 16, {}, "A2 undo")
			ts_type(d, "\n")
			doc_history_goto(d, 0)
			ts_chk(bad, d.eol == .CRLF && ts_text(d) == "a\r\nb\r\nc\r\nd", fmt.tprintf("A2 back to the start: %q, mode %v", ts_text(d), d.eol))
			ts_close(d)
		}
		{
			// The mode of a text with no line breaks: no step, and each state keeps its own.
			d, _ := ts_open("a3.txt", "")
			ts_type(d, "ab")
			doc_set_line_ending(d, .CRLF)
			ts_chk(bad, d.eol == .CRLF && len(d.undo) == 1, fmt.tprintf("A3 no line break yet: only the mode changes (%v, %d steps)", d.eol, len(d.undo)))
			ts_type(d, "\nc")
			ts_state(bad, d, "ab\r\nc", .CRLF, 5, 5, {}, "A3 Enter writes it")
			doc_history_goto(d, 1)
			ts_state(bad, d, "ab", .CRLF, 2, 2, {}, "A3 back to that text")
			ts_close(d)
		}
		{
			// The command comes while the file is still being counted.
			d, _ := ts_open("a5.txt", "one\ntwo\nthree\n")
			intrinsics.atomic_store(&d.idx.done, false)
			later := thread.create_and_start_with_data(&d.idx, proc(data: rawptr) {
				time.sleep(80 * time.Millisecond)
				intrinsics.atomic_store(&(^Line_Index)(data).done, true)
			})
			doc_set_line_ending(d, .CRLF)
			thread.join(later)
			thread.destroy(later)
			ts_state(bad, d, "one\r\ntwo\r\nthree\r\n", .CRLF, 0, 0, {}, "A5 while the file is being counted")
			doc_undo(d)
			ts_state(bad, d, "one\ntwo\nthree\n", .LF, 0, 0, {}, "A5 undo")
			ts_close(d)
		}
		{
			// Another program's lines after a conversion, and undo past both.
			d, p := ts_open("a4.txt", "x\ny\n")
			ts_caret(d, 0)
			ts_type(d, "A")
			doc_set_line_ending(d, .CRLF)
			doc_save(d, d.path)
			f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
			os.write(f, transmute([]u8)string("S\r\n"))
			os.close(f)
			t: plat.Text
			doc_take_disk_report(d, plat.file_stamp(p), &t)
			ts_state(bad, d, "Ax\r\ny\r\nS\r\n", .CRLF, 1, 1, {}, "A4 converted, saved, a line appended")
			doc_undo(d)
			ts_state(bad, d, "Ax\ny\nS\r\n", .LF, 1, 1, {}, "A4 undo: the mode before, the other program's line stays as it came")
			doc_redo(d)
			ts_state(bad, d, "Ax\r\ny\r\nS\r\n", .CRLF, 1, 1, {}, "A4 redo")
			ts_close(d)
		}
	}

	// Every place in a text with each kind of break, both ways. The expected place comes
	// from a marker sent through the conversion with the text.
	@(private = "file")
	ts_eol_places_part :: proc(bad: ^int) {
		fmt.println("-- A5: every place keeps its place --")
		src := "a\r\nbb\n\r\n\rx\ry\r\r\n\n\nz\r"
		for to in ([]base.Line_Ending{.LF, .CRLF}) {
			wrong := 0
			first := ""
			for p in 0 ..= len(src) {
				at := p
				if p > 0 && p < len(src) && src[p - 1] == '\r' && src[p] == '\n' {at = p - 1} // inside a break: before it
				marked := strings.concatenate({src[:at], "#", src[at:]}, context.temp_allocator)
				want := strings.index_byte(string(base.convert_line_endings(transmute([]u8)marked, to, context.temp_allocator)), '#')
				d := new(Document)
				doc_from_content_into(d, slice.clone(transmute([]u8)src), "", .UTF8)
				ts_index(d)
				d.eol = .Mixed
				d.cursor, d.top = p, p
				d.anchor = len(src) - p
				doc_set_line_ending(d, to)
				if d.cursor != want || d.top != want {
					wrong += 1
					if first == "" {first = fmt.tprintf(": place %d is %d (top %d), want %d", p, d.cursor, d.top, want)}
				}
				doc_undo(d)
				if d.cursor != p || d.anchor != len(src) - p || d.eol != .Mixed || ts_text(d) != src {wrong += 1}
				doc_close(d)
				free(d)
			}
			ts_chk(bad, wrong == 0, fmt.tprintf("A5 to %v: %d of %d places wrong%s", to, wrong, len(src) + 1, first))
		}
	}

	// Past the index's stride, with the break that the first 4 KB do not show, over a
	// copied document and a file source, with an index that is done, still counting, or
	// was edited while it counted.
	@(private = "file")
	ts_eol_long_part :: proc(bad: ^int) {
		fmt.println("-- A6: a long file, and a mixed end that the first 4 KB hide --")
		Index :: enum {Done, Running, Edited_While_Counting}
		b := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 9000 {fmt.sbprintf(&b, "%d a line of the first part\n", i)}
		for i in 0 ..< 6000 {fmt.sbprintf(&b, "%d a line of the second part%s", i, "\r\n" if i % 3 != 0 else "\n")}
		body := strings.to_string(b)
		all_lf, _ := strings.replace_all(body, "\r\n", "\n", context.temp_allocator)
		for source in ([]bool{false, true}) {
			if source {doc_source_threshold = 1}
			defer doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			for how in Index {
				label := fmt.tprintf("A6 %s, index %v", "a file source" if source else "a copy", how)
				p := ts_path("a6.txt")
				ts_write(p, body)
				d := new(Document)
				doc_open_into(d, p)
				edit := ""
				switch how {
				case .Done:
					ts_index(d)
				case .Running:
					doc_index_start(d)
				case .Edited_While_Counting:
					ts_caret(d, 0)
					ts_type(d, "X") // before the index, so nothing says what to shift it by
					edit = "X"
					ts_index(d)
				}
				_, _ = doc_bookmark_toggle_at(d, len(edit) + strings.index(body, "\n8999 ") + 1)
				start := d.eol
				ts_caret(d, len(edit) + strings.index(body, "\n5000 a line of the second") + 3)
				doc_set_line_ending(d, .LF)
				want := strings.concatenate({edit, all_lf}, context.temp_allocator)
				cr := len(edit) + strings.index(want[len(edit):], "\n5000 a line of the second") + 3
				bm := len(edit) + strings.index(want[len(edit):], "\n8999 ") + 1
				ts_state(bad, d, want, .LF, cr, cr, {bm}, fmt.tprintf("%s: LF (the label said %v)", label, start))
				doc_undo(d)
				got := ts_text(d) == strings.concatenate({edit, body}, context.temp_allocator)
				count, lines, wrong, asked, known := ts_lines(d)
				// Edited while it counted: the old state had no line numbers, and has none.
				ts_chk(bad, got && d.eol == start && count == lines && wrong == 0 && (known == asked || how == .Edited_While_Counting), fmt.tprintf("%s: undo: the text %v, mode %v, %d lines (%d), %d of %d line numbers known, %d wrong", label, got, d.eol, count, lines, known, asked, wrong))
				doc_redo(d)
				ts_state(bad, d, want, .LF, cr, cr, {bm}, fmt.tprintf("%s: redo", label))
				doc_set_line_ending(d, .CRLF)
				to_crlf, _ := strings.replace_all(want, "\n", "\r\n", context.temp_allocator)
				saved := doc_save(d, d.path)
				ts_chk(bad, saved && ts_disk(p) == to_crlf, fmt.tprintf("%s: then CRLF, saved: the file is all CRLF", label))
				ts_close(d)
				free_all(context.temp_allocator)
				// The temp arena held the fixture: make it again.
				b = strings.builder_make(context.temp_allocator)
				for i in 0 ..< 9000 {fmt.sbprintf(&b, "%d a line of the first part\n", i)}
				for i in 0 ..< 6000 {fmt.sbprintf(&b, "%d a line of the second part%s", i, "\r\n" if i % 3 != 0 else "\n")}
				body = strings.to_string(b)
				all_lf, _ = strings.replace_all(body, "\r\n", "\n", context.temp_allocator)
			}
		}
	}

	@(private = "file")
	ts_note :: proc(a: ^App) -> string {
		s := strings.clone(a.notice, context.temp_allocator)
		for a.notice != "" {notice_next(a)}
		return s
	}

	@(private = "file")
	ts_eol_refuse_part :: proc(bad: ^int) {
		fmt.println("-- A7: nothing changes, and the command says why --")
		a: App
		defer app_destroy(&a)
		app_new_scratch(&a)
		{
			d, _ := ts_open("a7.txt", "a\nb\n")
			line_ending_dispatch(&a, d, .LF)
			n := ts_note(&a)
			ts_chk(bad, n == "The line endings are LF already." && len(d.undo) == 0 && !d.modified, fmt.tprintf("A7 LF on an LF file: %q, %d steps", n, len(d.undo)))
			line_ending_dispatch(&a, d, .CRLF)
			ts_chk(bad, ts_note(&a) == "" && ts_text(d) == "a\r\nb\r\n", fmt.tprintf("A7 CRLF: %q", ts_text(d)))
			ts_close(d)
		}
		{
			// A file source whose file changed: part of the text cannot be read.
			doc_source_threshold, doc_pin_disabled = 1, true
			defer doc_source_threshold, doc_pin_disabled = plat.FILE_SOURCE_THRESHOLD, false
			d, p := ts_open("a8.txt", strings.repeat("0123456789 a line of a file source\n", 9000, context.temp_allocator))
			time.sleep(time.Duration(plat.FILE_SOURCE_IDLE_MS + 100) * time.Millisecond)
			ts_write(p, strings.repeat("9876543210 another program's line\n", 9000, context.temp_allocator))
			length := d.pt.length
			line_ending_dispatch(&a, d, .CRLF)
			n := ts_note(&a)
			ts_chk(bad, d.fsrc != nil && n == "Could not change the line endings. A part of the file could not be read." && d.pt.length == length && d.eol == .LF && len(d.undo) == 0, fmt.tprintf("A8 a read is refused: %q, %d bytes (%d before), mode %v, %d steps", n, d.pt.length, length, d.eol, len(d.undo)))
			ts_close(d)
		}
	}

	// --- B: Format Document ---------------------------------------------------------
	@(private = "file")
	ts_format_part :: proc(bad: ^int) {
		fmt.println("-- B: Format Document keeps the line endings --")
		t: plat.Text
		if !plat.text_load_faces(&t) {
			ts_chk(bad, false, "no fonts: the tab width cannot be read")
			return
		}
		Row :: struct {
			ext, src: string, // `src` with LF
			breaks:   int, // how the breaks of `src` are written: see `write`
		}
		// The formatted text with LF is what the command makes of an LF file; every
		// other row must be that text with its own breaks.
		SRCS := [][2]string {
			{"json", "{\"b\":1,\n\"a\":[2,\n{\"c\":\"x\"}]\n}\n"},
			{"css", "/* one\ntwo */\na{color:red;\n}\nb{x:y}\n"},
			{"xml", "<a><!-- one\ntwo -->\n<b>t</b>\n<c/></a>\n"},
			{"html", "<div><!-- one\ntwo -->\n<p>t</p>\n<p>u</p></div>\n"},
		}
		// Every kind of break a file can have, `k` counting the breaks: all CRLF; all LF;
		// mostly CRLF; mostly LF.
		KINDS := [4]string{"CRLF", "LF", "mostly CRLF", "mostly LF"}
		write :: proc(src: string, kind: int) -> string {
			b := strings.builder_make(context.temp_allocator)
			k := 0
			for c in src {
				if c != '\n' {strings.write_rune(&b, c);continue}
				crlf := kind == 0 || (kind == 2 && k != 0) || (kind == 3 && k == 0)
				strings.write_string(&b, "\r\n" if crlf else "\n")
				k += 1
			}
			return strings.to_string(b)
		}
		run :: proc(a: ^App, t: ^plat.Text, ext, src: string) -> (d: ^Document, p: string) {
			d, p = ts_open(fmt.tprintf("b.%s", ext), src)
			app_add(a, d)
			app_activate(a, len(a.docs) - 1)
			command_dispatch(.Format_Document, {}, a, nil, t, 10)
			return
		}
		for s in SRCS {
			a: App
			lf, _ := run(&a, &t, s[0], s[1])
			ts_note(&a)
			formatted := ts_text(lf)
			for name, kind in KINDS {
				d, p := run(&a, &t, s[0], write(s[1], kind))
				ts_note(&a)
				crlf := kind == 0 || kind == 2
				want := formatted
				if crlf {want, _ = strings.replace_all(formatted, "\n", "\r\n", context.temp_allocator)}
				got := ts_text(d)
				mode := base.Line_Ending.CRLF if crlf else base.Line_Ending.LF
				ok := got == want && d.eol == mode && formatted != s[1]
				ts_chk(bad, ok, fmt.tprintf("B %s, %s: %s, mode %v (want %s)", s[0], name, ts_show(got), d.eol, ts_show(want)))
				// Enter, a save: one kind of break in the file. A second Format: nothing to do.
				ts_caret(d, d.pt.length)
				doc_insert_newline(d)
				doc_save(d, d.path)
				ts_chk(bad, ts_disk(p) == strings.concatenate({want, "\r\n" if crlf else "\n"}, context.temp_allocator), fmt.tprintf("B %s, %s: Enter, saved: the file is that text and one more break", s[0], name))
				doc_undo(d)
				steps := len(d.undo)
				command_dispatch(.Format_Document, {}, &a, nil, &t, 10)
				again := ts_note(&a)
				ts_chk(bad, again == "Already formatted." && len(d.undo) == steps, fmt.tprintf("B %s, %s: a second Format: %q", s[0], name, again))
				doc_undo(d)
				ts_chk(bad, ts_text(d) == write(s[1], kind) && d.eol == base.detect_line_ending(transmute([]u8)write(s[1], kind)), fmt.tprintf("B %s, %s: undo: the file's own text and mode (%v)", s[0], name, d.eol))
			}
			app_destroy(&a)
		}
		{
			// One line: the mode decides, the one the user picked for it.
			a: App
			d, _ := ts_open("b1.json", "{\"a\":1,\"b\":2}")
			app_add(&a, d)
			app_activate(&a, 0)
			doc_set_line_ending(d, .CRLF)
			command_dispatch(.Format_Document, {}, &a, nil, &t, 10)
			got := ts_text(d)
			ts_chk(bad, strings.count(got, "\r\n") > 1 && strings.count(got, "\r\n") == strings.count(got, "\n"), fmt.tprintf("B one line of JSON in a CRLF tab: %q", got))
			app_destroy(&a)
		}
	}

	// --- C: runs ---------------------------------------------------------------------

	// Undo to the oldest state: the text of every state on the way, the present one
	// first. Then redo all the way back, which must pass the same texts.
	@(private = "file")
	ts_states :: proc(d: ^Document) -> (texts: [dynamic]string, redo_same: bool) {
		texts = make([dynamic]string, context.temp_allocator)
		append(&texts, ts_text(d))
		for len(d.undo) > 0 {
			doc_undo(d)
			append(&texts, ts_text(d))
		}
		redo_same = true
		for i := len(texts) - 2; i >= 0; i -= 1 {
			doc_redo(d)
			if ts_text(d) != texts[i] {redo_same = false}
		}
		return
	}

	@(private = "file")
	ts_runs_part :: proc(bad: ^int) {
		fmt.println("-- C: Backspace, Delete and Enter in the undo history --")
		// Keys: `<` Backspace, `>` Delete, `n` Enter, `t` types a letter, `w` Ctrl+Backspace,
		// `l` / `r` an arrow, `L` / `R` the same with Shift, `S` a save. `|` in the text is
		// the caret. `want` is every state's text, the newest first.
		Row :: struct {
			name, text, keys: string,
			eol:              base.Line_Ending,
			want:             []string,
		}
		rows := []Row {
			{"five Backspaces", "hello world|", "<<<<<", .LF, {"hello ", "hello world"}},
			{"five Deletes", "|hello world", ">>>>>", .LF, {" world", "hello world"}},
			{"three Enters", "a|b", "nnn", .LF, {"a\n\n\nb", "ab"}},
			{"three Enters in a CRLF file", "a|b", "nnn", .CRLF, {"a\r\n\r\n\r\nb", "ab"}},
			{"characters of 2 and 4 bytes", "x\u00e9\u4e2d\U0001F600|", "<<<", .LF, {"x", "x\u00e9\u4e2d\U0001F600"}},
			{"the direction changes", "abc|def", "<<>><", .LF, {"f", "af", "adef", "abcdef"}},
			{"the caret moves", "abcd|", "<<l<", .LF, {"b", "ab", "abcd"}},
			{"the caret moves away and back", "abcd|", "<lr<", .LF, {"ab", "abc", "abcd"}},
			{"typing, a caret that moves away and back, typing", "|", "ttlrt", .LF, {"ttt", "tt", ""}},
			{"a selection before a run", "abcdef|", "LL<<<", .LF, {"ab", "abcd", "abcdef"}},
			{"a selection after a run", "abcdef|", "<<LL<<", .LF, {"a", "ab", "abcd", "abcdef"}},
			{"a line break starts a step", "ab\ncd|", "<<<<<", .LF, {"", "ab\n", "ab\ncd"}},
			{"a CRLF break starts a step", "ab\r\ncd|", "<<<<<", .CRLF, {"", "ab\r\n", "ab\r\ncd"}},
			{"breaks in a row are one step", "ab\n\n\n\n|", "<<<<<", .LF, {"a", "ab\n\n\n\n"}},
			{"Delete over line breaks", "|ab\ncd\n\nef", ">>>>>>>>>", .LF, {"", "\n\nef", "\ncd\n\nef", "ab\ncd\n\nef"}},
			{"typing, Backspace, typing", "|", "ttt<<tt", .LF, {"ttt", "t", "ttt", ""}},
			{"typing, Enters, typing", "|", "ttnnt", .LF, {"tt\n\nt", "tt\n\n", "tt", ""}},
			{"Ctrl+Backspace is a step each", "one two six|", "ww<<", .LF, {"on", "one ", "one two ", "one two six"}},
			{"a save ends a run", "abcdef|", "<<S<<", .LF, {"ab", "abcd", "abcdef"}},
			{"a save between Enters", "a|", "nSn", .LF, {"a\n\n", "a\n", "a"}},
			{"nothing left to delete", "ab|", "<<<<", .LF, {"", "ab"}},
		}
		for r in rows {
			at := strings.index_byte(r.text, '|')
			d, _ := ts_open("c.txt", strings.concatenate({r.text[:at], r.text[at + 1:]}, context.temp_allocator))
			d.eol = r.eol
			ts_caret(d, at)
			last := d.state_id
			numbers := true
			for k in r.keys {
				before := ts_text(d)
				switch k {
				case '<':
					doc_backspace(d)
				case '>':
					doc_delete_fwd(d)
				case 'n':
					doc_insert_newline(d)
				case 'w':
					doc_delete_word_back(d)
				case 'l', 'L':
					doc_cursor_left(d, k == 'L')
				case 'r', 'R':
					doc_cursor_right(d, k == 'R')
				case 'S':
					doc_save(d, d.path)
				case:
					doc_insert_rune(d, k)
				}
				if ts_text(d) != before && d.state_id <= last {numbers = false} // R1: every edit is a new state
				last = max(last, d.state_id)
			}
			label := strings.clone(doc_history_label(d, doc_history_current(d)), context.temp_allocator)
			texts, redo := ts_states(d)
			ts_chk(bad, slice.equal(texts[:], r.want) && redo && numbers, fmt.tprintf("C %s: %q, redo the same %v, a new number for each edit %v, %q (want %q)", r.name, texts[:], redo, numbers, label, r.want))
			ts_close(d)
		}
		{
			d, _ := ts_open("c1.txt", "abc")
			ts_caret(d, 3)
			doc_backspace(d)
			one := strings.clone(doc_history_label(d, 1), context.temp_allocator)
			doc_backspace(d)
			two := strings.clone(doc_history_label(d, 1), context.temp_allocator)
			doc_insert_newline(d)
			three := strings.clone(doc_history_label(d, 2), context.temp_allocator)
			doc_insert_newline(d)
			four := strings.clone(doc_history_label(d, 2), context.temp_allocator)
			ts_chk(bad, one == "Deleted 1 time" && two == "Deleted 2 times" && three == "New line" && four == "2 new lines", fmt.tprintf("C the history says %q, %q, %q, %q", one, two, three, four))
			doc_undo(d)
			doc_undo(d)
			ts_chk(bad, d.cursor == 3 && d.anchor == 3 && !d.modified, fmt.tprintf("C undone: the caret where the run began (%d), the tab clean", d.cursor))
			ts_close(d)
		}
		{
			// The audit's sequence: more Backspaces than the history had steps.
			body := strings.repeat("0123456789 abcdefghi\n", 32, context.temp_allocator)
			d, _ := ts_open("c2.txt", body)
			ts_caret(d, len(body))
			for _ in 0 ..< 300 {doc_backspace(d)}
			for _ in 0 ..< 400 {doc_undo(d)}
			ts_chk(bad, ts_text(d) == body, fmt.tprintf("C 300 Backspaces, 400 undos: %d of %d bytes are back", d.pt.length, len(body)))
			ts_close(d)
		}
	}

	// Random keys against a model that knows the rules and a list of the texts between
	// the steps, and nothing of the document's own history.
	@(private = "file")
	ts_runs_random_part :: proc(bad: ^int) {
		RUNS :: 400
		Class :: enum {Other, Type, Enter, Back, Forward}
		s := u64(0x9E3779B97F4A7C15)
		rnd :: proc(s: ^u64, n: int) -> int {
			s^ ~= s^ << 13
			s^ ~= s^ >> 7
			s^ ~= s^ << 17
			return int(s^ % u64(n))
		}
		wrong, steps, edits := 0, 0, 0
		for run in 0 ..< RUNS {
			seed := s
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("ab\ncd\n\n\nef gh\n\u00e9\u00e9\nxy\n\nz")), "", .UTF8)
			d.eol = .CRLF if run % 2 == 1 else .LF
			ts_caret(d, rnd(&s, 4))
			keys := strings.builder_make(context.temp_allocator)
			want := make([dynamic]string, context.temp_allocator)
			append(&want, ts_text(d))
			last := Class.Other
			last_break, open := false, false // `open`: an edit can go on with the newest step
			for _ in 0 ..< 60 {
				k := rnd(&s, 24)
				if rnd(&s, 3) != 0 && last != .Other {k = 4 * int(last)} // hold the key
				c := Class.Other
				sel := doc_has_sel(d)
				before, at, rev := ts_text(d), d.cursor, d.revision
				switch {
				case k < 4:
					switch rnd(&s, 4) {
					case 0:
						doc_cursor_left(d, false)
					case 1:
						doc_cursor_right(d, false)
					case 2:
						doc_cursor_left(d, true)
					case:
						doc_delete_word_back(d)
					}
				case k < 8:
					c = .Type
					doc_insert_rune(d, rune('A' + rnd(&s, 20)))
				case k < 12:
					c = .Enter
					doc_insert_newline(d)
				case k < 16:
					c = .Back
					doc_backspace(d)
				case:
					c = .Forward
					doc_delete_fwd(d)
				}
				fmt.sbprintf(&keys, "%v ", c)
				after := ts_text(d)
				if d.revision == rev {
					// No edit (one that writes the same text over a selection is one). A caret that moved ends the run; a Delete at the end does not.
					if c == .Other && (d.cursor != at || doc_has_sel(d) != sel) {open = false}
					continue
				}
				edits += 1
				// The text that went, for a delete: does it hold a line break?
				gone := 0
				if c == .Back || c == .Forward {gone = strings.count(before, "\n") - strings.count(after, "\n")}
				joins := open && !sel && c != .Other && c == last && (gone == 0 || last_break)
				if joins {want[len(want) - 1] = after} else {append(&want, after)}
				last_break = gone > 0
				last = c
				// A deleted selection and Ctrl+Backspace are whole steps.
				open = c != .Other && !(sel && (c == .Back || c == .Forward))
			}
			texts, redo := ts_states(d)
			slice.reverse(want[:])
			steps += len(texts) - 1
			if !redo || !slice.equal(texts[:], want[:]) {
				wrong += 1
				if wrong <= 2 {fmt.printfln("       seed %x: %d states, want %d; keys %s", seed, len(texts), len(want), strings.to_string(keys))}
			}
			doc_close(d)
			free(d)
			free_all(context.temp_allocator)
		}
		ts_chk(bad, wrong == 0 && steps > 4000, fmt.tprintf("C random keys: %d of %d runs differ from the rules (%d edits, %d steps)", wrong, RUNS, edits, steps))
	}

	// --- D: the limits of the history ------------------------------------------------
	@(private = "file")
	ts_hist_sum :: proc(d: ^Document) -> (n: int) {
		for s in d.undo {n += s.bytes}
		for s in d.redo {n += s.bytes}
		return
	}
	// `n` steps, each at a place of its own. Text k is what the first k steps made.
	@(private = "file")
	ts_scatter :: proc(d: ^Document, n: int, texts: ^[dynamic]string) {
		for i in 0 ..< n {
			ts_caret(d, (i * 7919) % (d.pt.length + 1))
			doc_insert_text(d, []u8{'a' + u8(i % 26)}) // a paste: never part of a run
			if texts != nil {append(texts, ts_text(d))}
		}
	}

	@(private = "file")
	ts_limits_part :: proc(bad: ^int) {
		fmt.println("-- D: the limits of the history --")
		defer {
			undo_max, undo_bytes_max = UNDO_MAX, UNDO_BYTES_MAX
			plat.memory_free_test, plat.memory_total_test = -1, 100
		}
		// A step for each edit, `steps` of them, under the limits given; then back as far as
		// it goes. The text there must be the text of that step, whichever it is.
		run :: proc(bad: ^int, steps, max_steps, max_bytes: int, left: i64, label: string) -> (kept, bytes, next: int) {
			undo_max, undo_bytes_max = max_steps, max_bytes
			plat.memory_free_test = left
			texts := make([dynamic]string, context.temp_allocator)
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)strings.repeat("0123456789", 30, context.temp_allocator)), "", .UTF8)
			append(&texts, ts_text(d))
			ts_scatter(d, steps, &texts)
			kept, bytes = len(d.undo), d.hist_bytes
			same := bytes == ts_hist_sum(d)
			// What the newest step that went would have cost, about: the oldest one kept.
			next = d.undo[0].bytes
			doc_history_goto(d, 0)
			first := ts_text(d) == texts[steps - kept]
			same = same && d.hist_bytes == ts_hist_sum(d)
			doc_history_goto(d, kept)
			last := ts_text(d) == texts[steps]
			same = same && d.hist_bytes == ts_hist_sum(d)
			doc_undo(d)
			ts_type(d, "z") // the redo list goes
			same = same && d.hist_bytes == ts_hist_sum(d)
			ts_chk(bad, first && last && same, fmt.tprintf("D %s: %d of %d steps kept, %d bytes; the oldest state is right %v, the newest %v, the sum is right after undo, redo and a new edit %v", label, kept, steps, bytes, first, last, same))
			doc_close(d)
			free(d)
			free_all(context.temp_allocator)
			return
		}
		KB :: 1024
		k, _, _ := run(bad, 60, 50, 1024 * KB, 100, "50 steps at most")
		ts_chk(bad, k == 50, fmt.tprintf("D ...50 are kept (%d)", k))
		b, n: int
		k, b, n = run(bad, 400, 10_000, 600 * KB, 24, "600 KB at most, little memory free")
		ts_chk(bad, k > 1 && k < UNDO_KEEP && b <= 600 * KB && b + n > 600 * KB, fmt.tprintf("D ...as many as fit: %d bytes, and one more would be %d", b, b + n))
		k, _, _ = run(bad, 400, 10_000, 600 * KB, 25, "600 KB at most, a quarter of the memory free")
		ts_chk(bad, k == UNDO_KEEP, fmt.tprintf("D ...the newest %d stay whatever they take (%d)", UNDO_KEEP, k))
		GB :: 1024 * 1024 * 1024
		plat.memory_total_test = 64 * GB
		k, _, _ = run(bad, 400, 10_000, 600 * KB, 3 * GB, "600 KB at most, 3 GB of 64 free")
		ts_chk(bad, k == UNDO_KEEP, fmt.tprintf("D ...3 GB are enough, whatever share they are (%d)", k))
		k, _, _ = run(bad, 400, 10_000, 600 * KB, 3 * GB / 2, "600 KB at most, 1.5 GB of 64 free")
		ts_chk(bad, k < UNDO_KEEP, fmt.tprintf("D ...1.5 GB are not (%d)", k))
		plat.memory_total_test = 100
		k, _, _ = run(bad, 5, 10_000, 1, 0, "nothing fits")
		ts_chk(bad, k == 1, fmt.tprintf("D ...the newest step is never dropped (%d)", k))
		// The product's own limits.
		k, b, _ = run(bad, 1500, UNDO_MAX, UNDO_BYTES_MAX, 0, "the real limits, 1,500 edits all over, no memory free")
		ts_chk(bad, k == 1500 && b < UNDO_BYTES_MAX, fmt.tprintf("D ...all %d are kept, in %.0f MB", k, f64(b) / (1024 * 1024)))
		{
			undo_max, undo_bytes_max = UNDO_MAX, UNDO_BYTES_MAX
			d := new(Document)
			doc_new_into(d)
			for i in 0 ..< UNDO_MAX / 2 + 100 {ts_type(d, "x\n")} // two steps each
			ts_chk(bad, len(d.undo) == UNDO_MAX && d.hist_bytes < 8 * 1024 * KB, fmt.tprintf("D %d steps of plain typing: %d kept, in %.1f MB", UNDO_MAX + 200, len(d.undo), f64(d.hist_bytes) / (1024 * 1024)))
			doc_history_goto(d, 0)
			ts_chk(bad, d.pt.length == 200, fmt.tprintf("D ...the oldest is the text after the first 200 (%d bytes)", d.pt.length))
			doc_close(d)
			free(d)
		}
	}

	// --- E: half a surrogate pair on the clipboard -------------------------------------
	@(private = "file")
	ts_paste_part :: proc(bad: ^int) {
		fmt.println("-- E: a paste of UTF-16 with half a surrogate pair --")
		a: App
		defer app_destroy(&a)
		app_new_scratch(&a)
		t: plat.Text
		w: plat.Window
		Row :: struct {
			units: []u16,
			want:  string,
			note:  string,
		}
		one := "1 character in the copied text was damaged. It was pasted as \uFFFD."
		two := "2 characters in the copied text were damaged. They were pasted as \uFFFD."
		rows := []Row {
			{{'a', 0xD83D, 'b', 0}, "a\uFFFDb", one},
			{{'a', 0xDE00, 'b', 0}, "a\uFFFDb", one},
			{{0xDE00, 0xD83D, 0}, "\uFFFD\uFFFD", two},
			{{'x', 0xD83D, 0xD83D, 0xDE00, 0}, "x\uFFFD\U0001F600", one},
			{{0xD83D, 0xDE00, 0}, "\U0001F600", ""},
			{{'a', 0xFFFD, 0}, "a\uFFFD", ""}, // the character itself is not damage
			{{0xD7FF, 0xE000, 0}, "\uD7FF\uE000", ""}, // the two beside the range
			{{'a', 0xD83D}, "a\uFFFD", one}, // a block with no terminator
		}
		for r in rows {
			d, _ := ts_open("e1.txt", "[]")
			app_add(&a, d)
			app_activate(&a, len(a.docs) - 1)
			ts_caret(d, 1)
			plat.drive_clip_set_blocks(r.units, nil)
			command_dispatch(.Paste, {}, &a, &w, &t, 10)
			note := ts_note(&a)
			got := ts_text(d)
			_, field := plat.clipboard_get_text(nil, context.temp_allocator) // the find bar and the palette
			ok := got == fmt.tprintf("[%s]", r.want) && note == r.note && len(d.undo) == 1 && field
			ts_chk(bad, ok, fmt.tprintf("E a paste of %x: %q, note %q (want %q, %q)", r.units, got, note, r.want, r.note))
			app_close(&a, a.active)
		}
		{
			// A damaged UTF-16 file: what it holds reaches other programs unit for unit, and
			// comes back into Newtpad as it was.
			d, p := ts_open("e2.txt", "\xFF\xFEa\x00\x3D\xD8b\x00\x00\x00\x00\xDC")
			app_add(&a, d)
			app_activate(&a, len(a.docs) - 1)
			d.anchor, d.cursor = 0, d.pt.length
			command_dispatch(.Copy, {}, &a, &w, &t, 10)
			units, _, has := plat.drive_clip_blocks(context.temp_allocator)
			ts_chk(bad, has && slice.equal(units, []u16{'a', 0xD83D, 'b', plat.NUL_SHOWN_AS, 0xDC00, 0}), fmt.tprintf("E a copy from a damaged file, for other programs: %x", units))
			ts_note(&a)
			ts_caret(d, d.pt.length)
			command_dispatch(.Paste, {}, &a, &w, &t, 10)
			note := ts_note(&a)
			doc_save(d, d.path)
			ts_chk(bad, note == "" && ts_disk(p) == "\xFF\xFEa\x00\x3D\xD8b\x00\x00\x00\x00\xDCa\x00\x3D\xD8b\x00\x00\x00\x00\xDC", fmt.tprintf("E ...pasted back in Newtpad and saved: twice the same units, note %q (%x)", note, ts_disk(p)))
			app_close(&a, a.active)
		}
		{
			// With no NUL beside it, the private copy is there for the half pair alone.
			plat.clipboard_set_text(nil, "a\xED\xA0\xBDb")
			r := plat.clipboard_read(nil, context.temp_allocator)
			ts_chk(bad, r.text == "a\xED\xA0\xBDb" && r.replaced == 0, fmt.tprintf("E half a pair copied and pasted in Newtpad: %x, %d replaced", r.text, r.replaced))
		}
	}

	// --- F: damaged files ---------------------------------------------------------------
	@(private = "file")
	ts_damaged_part :: proc(bad: ^int) {
		fmt.println("-- F: a damaged file opens, says so, and saves as the same bytes --")
		a: App
		defer app_destroy(&a)
		app_new_scratch(&a)
		japanese := strings.repeat("これは日本語のファイルです。\n", 640, context.temp_allocator)
		many := strings.repeat("日本語 \xE9 です\n", 30, context.temp_allocator)
		Row :: struct {
			name, body: string,
			enc:        base.Encoding,
			note:       string,
			source:     bool,
		}
		rows := []Row {
			{"26 KB of Japanese, one stray byte", strings.concatenate({japanese[:9000], "\xE9", japanese[9000:]}, context.temp_allocator), .UTF8, "1 byte in this file is not UTF-8 text. It is kept as it is.", false},
			{"30 stray bytes", many, .UTF8, "30 bytes in this file are not UTF-8 text. They are kept as they are.", false},
			{"a large file, read in blocks, a stray byte at its start", strings.concatenate({"\xE9", strings.repeat(japanese, 12, context.temp_allocator)}, context.temp_allocator), .UTF8, "At least 1 byte in this file is not UTF-8 text. It is kept as it is.", true},
			{"a UTF-8 mark and two stray bytes", "\xEF\xBB\xBFa\xE9b\xFF\n", .UTF8, "2 bytes in this file are not UTF-8 text. They are kept as they are.", false},
			{"UTF-16 LE, half a pair", "\xFF\xFEa\x00\x3D\xD8b\x00", .UTF16LE, "1 character in this file is damaged. It is kept as it is.", false},
			{"UTF-16 BE, half a pair", "\xFE\xFF\x00a\xD8\x3D\x00b", .UTF16BE, "1 character in this file is damaged. It is kept as it is.", false},
			{"UTF-16 LE, an odd last byte", "\xFF\xFEa\x00b\x00c", .UTF16LE, "1 character in this file is damaged. It is kept as it is.", false},
			{"UTF-16 LE, half a pair and an odd last byte", "\xFF\xFEa\x00\x00\xDCb\x00\xFF", .UTF16LE, "2 characters in this file are damaged. They are kept as they are.", false},
			{"UTF-16 LE with no mark, an odd last byte", "h\x00e\x00l\x00l\x00o\x00 \x00w\x00o\x00r\x00l\x00d\x00!\x00x", .UTF16LE, "1 character in this file is damaged. It is kept as it is.", false},
			// Nothing to say.
			{"Windows-1252", "Voil\xE0, c\x92est l\x92\xE9t\xE9.\n", .CP1252, "", false},
			{"UTF-8", "Voilà, c’est l’été.\n", .UTF8, "", false},
			{"UTF-16 LE", "\xFF\xFEa\x00\x3D\xD8\x00\xDE", .UTF16LE, "", false},
		}
		for r in rows {
			p := ts_path("f1.txt")
			ts_write(p, r.body)
			if r.source {doc_source_threshold = 1}
			ok := app_open_path(&a, p)
			doc_source_threshold = plat.FILE_SOURCE_THRESHOLD
			d := app_active(&a)
			note := ts_note(&a)
			ts_index(d)
			first := ok && d.enc == r.enc && note == r.note && !d.modified && (d.fsrc != nil) == r.source
			// A save with no edit, and one after an edit that is deleted again.
			doc_save(d, d.path)
			same := ts_disk(p) == r.body
			ts_caret(d, 0)
			doc_insert_rune(d, 'é')
			doc_backspace(d)
			doc_save(d, d.path)
			again := ts_disk(p) == r.body
			ts_caret(d, 0)
			doc_insert_rune(d, 'é')
			doc_save(d, d.path)
			typed := string(base.encode_from_utf8(transmute([]u8)string("é"), d.enc, false, context.temp_allocator))
			n := 3 if strings.has_prefix(r.body, "\xEF\xBB\xBF") else 2 if strings.has_prefix(r.body, "\xFF\xFE") || strings.has_prefix(r.body, "\xFE\xFF") else 0
			added := ts_disk(p) == strings.concatenate({r.body[:n], typed, r.body[n:]}, context.temp_allocator)
			ts_chk(bad, first && same && again && added, fmt.tprintf("F %s: %v, note %q; saved as the same bytes %v, after an edit and its delete %v, with one letter more %v (want %v, %q)", r.name, d.enc, note, same, again, added, r.enc, r.note))
			app_close(&a, a.active)
			// Opened again: said again. Restored by a start: not (the restore does not come here).
			os.remove(p)
		}
	}

	// The byte at the end of a UTF-16 file that is half a character, and what a save in
	// another encoding would lose.
	@(private = "file")
	ts_odd_part :: proc(bad: ^int) {
		BODY :: "\xFF\xFEa\x00b\x00c"
		{
			// A tab built from kept text does not have the byte: it reads it again.
			for changed in ([]bool{false, true}) {
				p := ts_path("f2.txt")
				ts_write(p, BODY)
				d := new(Document)
				doc_from_content_into(d, slice.clone(transmute([]u8)string("Xab")), p, .UTF16LE)
				d.had_bom = true
				d.disk_stamp = plat.file_stamp(p)
				if changed {ts_write(p, "\xFF\xFEo\x00t\x00h")} // odd as well, and another program's
				doc_save(d, d.path)
				want := "\xFF\xFEX\x00a\x00b\x00" if changed else "\xFF\xFEX\x00a\x00b\x00c"
				ts_chk(bad, ts_disk(p) == want, fmt.tprintf("F a restored tab, its file changed since %v: saved as %x, want %x", changed, ts_disk(p), want))
				ts_close(d)
			}
		}
		{
			// The file was away when the tab asked for its last byte, and it is back.
			p, away := ts_path("f10.txt"), ts_path("f10.away")
			ts_write(p, "\xFF\xFEa\x00b\x00c")
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("Xab")), p, .UTF16LE)
			d.had_bom = true
			d.disk_stamp = plat.file_stamp(p)
			os.rename(p, away)
			gone := doc_save_lost(d)
			os.rename(away, p)
			doc_set_encoding(d, .UTF8)
			back := doc_save_lost(d)
			doc_set_encoding(d, .UTF16LE)
			doc_save(d, d.path)
			ts_chk(bad, gone == 0 && back == 1 && ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00c", fmt.tprintf("F a restored tab, its file away for a moment: %d lost, then %d as UTF-8; saved as %x", gone, back, ts_disk(p)))
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00c", fmt.tprintf("F ...and saved again: %x", ts_disk(p)))
			ts_close(d)
		}
		{
			// Its file is away at the save too: the new file is the tab's own.
			p, away := ts_path("f11.txt"), ts_path("f11.away")
			ts_write(p, "\xFF\xFEa\x00b\x00c")
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("Xab")), p, .UTF16LE)
			d.had_bom = true
			d.disk_stamp = plat.file_stamp(p)
			os.rename(p, away)
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00" && !d.form_unknown, fmt.tprintf("F a restored tab, saved while its file is away: %x, still asks %v", ts_disk(p), d.form_unknown))
			os.remove(away)
			ts_close(d)
		}
		{
			// Marked: another program wrote the file, and the tab knows that version by its
			// stamp. It does not hold it, so the last byte is none of the tab's.
			p := ts_path("f9.txt")
			ts_write(p, "\xFF\xFEa\x00b\x00c")
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("Xab")), p, .UTF16LE)
			d.had_bom = true
			d.disk_stamp, d.disk_changed = plat.file_stamp(p), true
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00", fmt.tprintf("F a restored tab that is marked changed: %x", ts_disk(p)))
			ts_close(d)
		}
		{
			// Little endian on disk, and the tab was set to big endian before the start.
			p := ts_path("f8.txt")
			ts_write(p, "\xFF\xFEa\x00b\x00c")
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("Xab")), p, .UTF16BE)
			d.had_bom = true
			d.disk_stamp = plat.file_stamp(p)
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "\xFE\xFF\x00X\x00a\x00bc", fmt.tprintf("F a restored tab, set to the other UTF-16: %x", ts_disk(p)))
			ts_close(d)
		}
		{
			// The user set UTF-16 for a UTF-8 file with an odd number of bytes: its last byte
			// is a letter, and it is in the text already.
			p := ts_path("f5.txt")
			ts_write(p, "abc")
			d := new(Document)
			doc_from_content_into(d, slice.clone(transmute([]u8)string("Xabc")), p, .UTF16LE)
			d.had_bom = true
			d.disk_stamp = plat.file_stamp(p)
			doc_save(d, d.path)
			ts_chk(bad, ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00c\x00", fmt.tprintf("F a restored tab over a UTF-8 file, saved as UTF-16: %x", ts_disk(p)))
			ts_close(d)
		}
		{
			// Through the store: edit, autosave, a start, Save.
			store := fmt.aprintf("%s\\st", ts_scratch)
			plat.dir_create(store)
			old := os.get_env("NEWTPAD_SESSION_DIR", context.allocator)
			os.set_env("NEWTPAD_SESSION_DIR", store)
			defer os.set_env("NEWTPAD_SESSION_DIR", old)
			p := ts_path("f3.txt")
			ts_write(p, BODY)
			a := new(App)
			a.settings.restore_session = true
			app_new_scratch(a)
			app_open_path(a, p)
			ts_caret(app_active(a), 0)
			doc_insert_rune(app_active(a), 'X')
			saved := session_save(a)
			app_destroy(a)
			free(a)
			b := new(App)
			b.settings.restore_session = true
			app_new_scratch(b)
			session_start_restore(b, true)
			d: ^Document
			for x in b.docs {if x != nil && x.path == p {d = x}}
			lost := -1
			if d != nil {
				lost = doc_save_lost(d)
				doc_save(d, d.path)
			}
			ts_chk(bad, saved && d != nil && lost == 0 && ts_disk(p) == "\xFF\xFEX\x00a\x00b\x00c", fmt.tprintf("F edited, kept, started again, saved: %x (nothing lost: %d)", ts_disk(p), lost))
			app_destroy(b)
			free(b)
			os.remove(p)
		}
		// What a save loses, counted before it asks.
		Row :: struct {
			name, body: string,
			as:         base.Encoding,
			lost:       int,
			file:       string,
		}
		for r in ([]Row {
			{"UTF-16 with an odd byte, as it is", BODY, .UTF16LE, 0, BODY},
			{"...as UTF-8", BODY, .UTF8, 1, "\xEF\xBB\xBFab"},
			{"...as Windows-1252", BODY, .CP1252, 1, "ab"},
			{"half a pair, as UTF-8", "\xFF\xFEa\x00\x3D\xD8b\x00", .UTF8, 1, "\xEF\xBB\xBFa\xED\xA0\xBDb"}, // asked about; the answer puts U+FFFD there (lastlosstest)
			{"half a pair, as Windows-1252", "\xFF\xFEa\x00\x3D\xD8b\x00", .CP1252, 1, "a?b"},
			{"a stray byte, as UTF-8", "éé \xE9", .UTF8, 0, "éé \xE9"},
			{"a stray byte, as UTF-16", "éé \xE9", .UTF16LE, 1, "\xFF\xFE\xE9\x00\xE9\x00 \x00\xFD\xFF"},
			{"text that Windows-1252 has", "éé", .CP1252, 0, "\xE9\xE9"},
			{"text that it does not have", "é中文", .CP1252, 2, "\xE9??"},
		}) {
			d, p := ts_open("f4.txt", r.body)
			doc_set_encoding(d, r.as)
			lost := doc_save_lost(d)
			doc_save(d, d.path)
			got := ts_disk(p)
			after := doc_save_lost(d)
			doc_set_encoding(d, .UTF16LE) // the byte is not there any more: a later save must not bring it back
			doc_save(d, d.path)
			back := len(ts_disk(p)) % 2 == 0 || r.lost == 0
			ts_chk(bad, lost == r.lost && got == r.file && back && (after == 0 || r.as == .CP1252 || r.as == .UTF16LE), fmt.tprintf("F %s: %d lost, the file is %x (want %d, %x); lost by a second save %d", r.name, lost, got, r.lost, r.file, after))
			ts_close(d)
		}
	}

	// --- F: what a save would lose is asked before the first one --------------------------
	@(private = "file")
	ts_ask_part :: proc(bad: ^int) {
		fmt.println("-- F: Ctrl+S asks before it loses a byte --")
		w: plat.Window
		t: plat.Text
		Row :: struct {
			name, body: string,
			cmd:        Command_Id,
			title:      string,
			n:          int, // buttons
			answers:    []Question_Answer,
			files:      []string,
		}
		rows := []Row {
			{"UTF-16 with an odd byte, set to UTF-8", "\xFF\xFEa\x00b\x00c", .Enc_UTF8, "The last byte cannot be saved as UTF-8", 2, {.Cancel, .Primary}, {"\xFF\xFEa\x00b\x00c", "ab"}},
			{"UTF-8 with a stray byte, set to UTF-16", "éé \xE9", .Enc_UTF16LE, "Some text cannot be saved as UTF-16 LE", 3, {.Cancel, .Primary, .Other}, {"éé \xE9", "éé \xE9", "\xFF\xFE\xE9\x00\xE9\x00 \x00\xFD\xFF"}},
			{"UTF-16 with half a pair, set to Windows-1252", "\xFF\xFEa\x00\x3D\xD8b\x00", .Enc_CP1252, "Some text cannot be saved as Windows-1252", 3, {.Other}, {"a?b"}},
			{"UTF-16 with an odd byte, set to Windows-1252", "\xFF\xFEa\x00b\x00c", .Enc_CP1252, "The last byte cannot be saved as Windows-1252", 2, {.Cancel, .Other}, {"\xFF\xFEa\x00b\x00c", "ab"}},
			{"UTF-16 with half a pair and an odd byte, set to Windows-1252", "\xFF\xFEa\x00\x3D\xD8c", .Enc_CP1252, "Some text cannot be saved as Windows-1252", 3, {.Cancel, .Other}, {"\xFF\xFEa\x00\x3D\xD8c", "a?"}},
			{"UTF-16 with an odd byte, as it is", "\xFF\xFEa\x00b\x00c", .Enc_UTF16LE, "", 0, {.None}, {"\xFF\xFEa\x00b\x00c"}},
		}
		for r in rows do for ans, i in r.answers {
			p := ts_path("f6.txt")
			ts_write(p, r.body)
			a := new(App)
			app_new_scratch(a)
			app_open_path(a, p)
			d := app_active(a)
			ts_note(a)
			command_dispatch(r.cmd, {}, a, &w, &t, 10)
			command_dispatch(.Save, {}, a, &w, &t, 10)
			q := question_head(a)
			v := question_view(a, q) if q != nil else {}
			before := ts_disk(p) == r.body
			if q != nil {
				a.question.opened_at._nsec -= i64(time.Second)
				question_answer(a, ans)
				question_pump(a, &w)
			}
			ts_chk(bad, v.title == r.title && v.n == r.n && before && ts_disk(p) == r.files[i] && !question_active(a), fmt.tprintf("F %s, %v: asked %q, %d buttons, %q; the file is %x (want %x)", r.name, ans, v.title, v.n, v.body, ts_disk(p), r.files[i]))
			// Whatever the file loses, the question names: the "?" and the last byte.
			if q != nil {ts_chk(bad, strings.contains(v.body, "half a character") == strings.has_suffix(r.body, "c") && strings.contains(v.body, "will be saved as") == (r.n == 3), fmt.tprintf("F %s, %v: the question names what is lost", r.name, ans))}
			_ = d
			app_destroy(a)
			free(a)
			os.remove(p)
		}
		{
			// The command's own words.
			a := new(App)
			app_new_scratch(a)
			p := ts_path("f7.txt")
			ts_write(p, "a\nb\n")
			app_open_path(a, p)
			command_dispatch(.Eol_LF, {}, a, &w, &t, 10)
			n := ts_note(a)
			command_dispatch(.Eol_CRLF, {}, a, &w, &t, 10)
			ts_chk(bad, n == "The line endings are LF already." && ts_note(a) == "" && ts_text(app_active(a)) == "a\r\nb\r\n", fmt.tprintf("F Line endings, through the command: %q, then %q", n, ts_text(app_active(a))))
			app_destroy(a)
			free(a)
			os.remove(p)
		}
	}

	// --- A: a choice of the line ending that changes no byte ------------------------------
	@(private = "file")
	ts_choice_part :: proc(bad: ^int) {
		fmt.println("-- A: a line-ending choice that is no step stays --")
		{
			d, _ := ts_open("a6.txt", "abc")
			ts_caret(d, 3)
			ts_type(d, "x")
			doc_set_line_ending(d, .CRLF)
			doc_undo(d)
			ts_chk(bad, d.eol == .CRLF && ts_text(d) == "abc", fmt.tprintf("A6 one line, x typed, CRLF chosen, undone: %q, mode %v", ts_text(d), d.eol))
			ts_type(d, "\n")
			ts_chk(bad, ts_text(d) == "abc\r\n", fmt.tprintf("A6 ...Enter: %q", ts_text(d)))
			doc_undo(d)
			doc_set_line_ending(d, .LF)
			doc_redo(d)
			ts_chk(bad, d.eol == .CRLF && ts_text(d) == "abc\r\n", fmt.tprintf("A6 LF chosen for the one line, redo: %q keeps its mode %v", ts_text(d), d.eol))
			ts_close(d)
		}
		{
			// A state with breaks of the other kind keeps its mode; one without takes the choice.
			d, _ := ts_open("a7.txt", "a\nb")
			ts_caret(d, 1)
			doc_delete_fwd(d)
			doc_set_line_ending(d, .CRLF)
			doc_undo(d)
			ts_chk(bad, d.eol == .LF && ts_text(d) == "a\nb", fmt.tprintf("A7 the break deleted, CRLF chosen, undone: %q, mode %v", ts_text(d), d.eol))
			doc_redo(d)
			ts_chk(bad, d.eol == .CRLF && ts_text(d) == "ab", fmt.tprintf("A7 redo: %q, mode %v", ts_text(d), d.eol))
			ts_close(d)
		}
		{
			d, _ := ts_open("a8.txt", "")
			for s in ([]string{"a", " ", "b"}) {
				ts_type(d, s)
				doc_batch_begin(d, .Replace) // a step of its own
				doc_replace_range(d, 0, 0, transmute([]u8)string("-"))
				doc_batch_end(d, 1)
			}
			doc_set_line_ending(d, .CRLF)
			wrong := 0
			for k := doc_history_len(d) - 1; k >= 0; k -= 1 {
				doc_history_goto(d, k)
				if d.eol != .CRLF {wrong += 1}
			}
			ts_chk(bad, wrong == 0 && doc_history_len(d) > 3, fmt.tprintf("A8 every older one-line text takes the choice: %d of %d do not", wrong, doc_history_len(d)))
			ts_close(d)
		}
	}

	// --- C: what ends a run besides the keys ----------------------------------------------
	@(private = "file")
	ts_run_ends_part :: proc(bad: ^int) {
		fmt.println("-- C: another tab, an encoding, a redo end a run --")
		w: plat.Window
		t: plat.Text
		for how in ([]string{"nothing", "another tab and back", "the encoding", "the encoding and back", "an undo and a redo"}) do for key in ([]string{"Backspace", "Delete", "typing"}) {
			a := new(App)
			app_new_scratch(a)
			p := ts_path("c9.txt")
			ts_write(p, "0123456789")
			app_open_path(a, p)
			slot := a.active
			d := app_active(a)
			ts_caret(d, 5)
			press :: proc(d: ^Document, key: string) {
				switch key {
				case "Backspace":
					doc_backspace(d)
				case "Delete":
					doc_delete_fwd(d)
				case:
					doc_insert_rune(d, 'x')
				}
			}
			press(d, key)
			press(d, key)
			middle := ts_text(d)
			switch how {
			case "another tab and back":
				app_new_scratch(a)
				app_activate(a, slot)
			case "the encoding":
				command_dispatch(.Enc_UTF16LE, {}, a, &w, &t, 10)
			case "the encoding and back":
				command_dispatch(.Enc_UTF16LE, {}, a, &w, &t, 10)
				command_dispatch(.Enc_UTF8, {}, a, &w, &t, 10)
			case "an undo and a redo":
				doc_undo(d)
				doc_redo(d)
			}
			press(d, key)
			doc_undo(d)
			want := "0123456789" if how == "nothing" else middle
			ts_chk(bad, app_active(a) == d && ts_text(d) == want, fmt.tprintf("C %s twice, %s, once more, undone: %q (want %q)", key, how, ts_text(d), want))
			app_destroy(a)
			free(a)
			os.remove(p)
		}
	}

	// --- E: Copy and Cut of bytes that are no text ------------------------------------------
	// A plain search for a byte that is no text finds that byte, never a part of a good
	// character that has the same byte in it.
	@(private = "file")
	ts_find_stray_part :: proc(bad: ^int) {
		fmt.println("-- E: a search for a stray byte --")
		search :: proc(src, query, repl: string) -> ^Document {
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(src), "s.txt", .UTF8)
			d.find.active, d.find.case_sens = true, true
			append(&d.find.query, query)
			append(&d.find.replace, repl)
			find_recompute(d)
			find_wait(d)
			return d
		}
		text :: proc(d: ^Document) -> string {
			b := make([]u8, d.pt.length, context.temp_allocator)
			return string(b[:base.pt_read(&d.pt, 0, b)])
		}
		dash := "\u2014"
		{
			many := strings.repeat(dash, 21, context.temp_allocator)
			d := search(strings.concatenate({many, "a\x94b", many}, context.temp_allocator), "\x94", "'")
			found := find_total(d)
			n, _ := find_replace_all(d)
			ts_chk(bad, found == 1 && n == 1 && text(d) == strings.concatenate({many, "a'b", many}, context.temp_allocator), fmt.tprintf("42 dashes and one stray 0x94: %d found, %d replaced, the dashes are whole", found, n))
			doc_close(d)
			free(d)
		}
		// Over the edges of the search's blocks, on both threads: 1.5 MB of dashes, a stray
		// byte every 997 of them.
		{
			b := strings.builder_make(context.temp_allocator)
			want := 0
			for i in 0 ..< 500_000 {
				strings.write_string(&b, dash)
				if i % 997 == 500 {
					strings.write_string(&b, "\x94")
					want += 1
				}
			}
			d := search(strings.to_string(b), "\x94", "")
			cut := 0
			for m in find_matches_all(d) {if base.pt_char_floor(&d.pt, m) != m {cut += 1}}
			ts_chk(bad, find_total(d) == want && cut == 0, fmt.tprintf("1.5 MB: %d found (want %d), %d inside a dash", find_total(d), want, cut))
			doc_close(d)
			free(d)
		}
		// Any slice of a damaged text as the query: both ends of each hit are between two characters.
		{
			pieces := []string{"a", "\u00e9", dash, "\U0001F600", "\x94", "\xE2", "\xE2\x80", "\xC3", "\xA9", "\n"}
			seed := u64(4)
			rnd :: proc(s: ^u64, n: int) -> int {
				s^ = s^ * 6364136223846793005 + 1442695040888963407
				return int((s^ >> 33) % u64(n))
			}
			cut, tried, hits := 0, 0, 0
			for _ in 0 ..< 1500 {
				b := strings.builder_make(context.temp_allocator)
				for _ in 0 ..< 40 {strings.write_string(&b, pieces[rnd(&seed, len(pieces))])}
				src := strings.to_string(b)
				at := rnd(&seed, len(src) - 4)
				q := src[at:at + 1 + rnd(&seed, 3)]
				if strings.contains(q, "\n") {continue}
				d := search(src, q, "")
				tried += 1
				for m, i in find_matches_all(d) {
					hits += 1
					e := m + find_matches_all(d, lens = true)[i]
					if base.pt_char_floor(&d.pt, m) != m || base.pt_char_floor(&d.pt, e) != e {cut += 1}
				}
				doc_close(d)
				free(d)
				free_all(context.temp_allocator)
			}
			ts_chk(bad, tried > 1000 && hits > 1000 && cut == 0, fmt.tprintf("%d random searches, %d hits: %d cut a character", tried, hits, cut))
		}
	}

	// Two stray bytes that fit together are one character when what was between them goes:
	// the caret is then after it, never inside, and never before it: there the next Delete would
	// take what was in front of the caret.
	@(private = "file")
	ts_join_part :: proc(bad: ^int) {
		fmt.println("-- E: two stray bytes become one character --")
		for how in ([]string{"Backspace", "Delete", "a selection"}) {
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone("1\xC3x\xA92\n"), "j.txt", .UTF8)
			switch how {
			case "Backspace":
				d.cursor, d.anchor = 3, 3
				doc_backspace(d)
			case "Delete":
				d.cursor, d.anchor = 2, 2
				doc_delete_fwd(d)
			case "a selection":
				d.anchor, d.cursor = 2, 3
				doc_delete_fwd(d)
			}
			b: [8]u8
			got := string(b[:base.pt_read(&d.pt, 0, b[:])])
			at := d.cursor
			doc_backspace(d)
			after := string(b[:base.pt_read(&d.pt, 0, b[:min(8, d.pt.length)])])
			ts_chk(bad, at == 3 && after == "12\n", fmt.tprintf("%s: the caret is at %d (want 3), and one more Backspace takes that character (%q)", how, at, after))
			_ = got
			doc_close(d)
			free(d)
		}
	}

	@(private = "file")
	ts_copy_stray_part :: proc(bad: ^int) {
		fmt.println("-- E: Copy and Cut with a stray byte --")
		w: plat.Window
		t: plat.Text
		ONE :: "1 character could not be copied exactly. Other programs get \uFFFD in its place; a paste in Newtpad keeps it."
		rows := []struct {
			name, body, others, note: string,
		} {
				{"one stray byte", "don\x92t go\n", "don\uFFFDt go\n", ONE},
				{"three", "\xE9 a \x92\x92", "\uFFFD a \uFFFD\uFFFD", "3 characters could not be copied exactly. Other programs get \uFFFD in their place; a paste in Newtpad keeps them."},
				{"a stray byte and a NUL", "a\x92b\x00", "a\uFFFDb\u2400", "1 NUL character shows as \u2400 in other programs; a paste in Newtpad keeps it. " + ONE},
				{"half a pair is exact", "a\xED\xA0\xBDb", "a\xED\xA0\xBDb", ""},
				{"nothing damaged", "é\uFFFD", "é\uFFFD", ""},
		}
		for r in rows do for cut in ([]bool{false, true}) {
			a := new(App)
			app_new_scratch(a)
			d := app_active(a)
			doc_insert_text(d, transmute([]u8)r.body)
			d.anchor, d.cursor = 0, d.pt.length
			ts_note(a)
			plat.drive_clip_set("before")
			command_dispatch(.Cut if cut else .Copy, {}, a, &w, &t, 10)
			note := ts_note(a)
			tb, xb, _ := plat.drive_clip_blocks(context.temp_allocator)
			want := "" if r.note == "" else fmt.tprintf("%s. %s", "Cut" if cut else "Copied", r.note)
			// What another program reads: the block alone, half pairs as units.
			other, _ := base.decode_to_utf8(slice.to_bytes(tb[:max(len(tb) - 1, 0)]), .UTF16LE, 0, context.temp_allocator)
			left := ts_text(d)
			if cut {doc_undo(d)}
			back := ts_text(d)
			ts_chk(bad, string(other.text) == r.others && note == want && left == ("" if cut else r.body) && back == r.body, fmt.tprintf("E %s, %s: others read %q, note %q, the text left %q, after undo %q", "Cut" if cut else "Copy", r.name, other.text, note, left, back))
			_ = xb
			// In Newtpad, and when another program has put its own text there since.
			ts_caret(d, d.pt.length)
			command_dispatch(.Paste, {}, a, &w, &t, 10)
			ts_chk(bad, ts_text(d) == strings.concatenate({r.body, r.body}, context.temp_allocator), fmt.tprintf("E ...pasted here: %q", ts_text(d)))
			app_destroy(a)
			free(a)
		}
	}

	// --- F: the mark of the file comes back with its encoding ---------------------------------
	@(private = "file")
	ts_marks_part :: proc(bad: ^int) {
		fmt.println("-- F: an encoding and back leaves the file as it is --")
		wide :: proc(s, mark: string, le: bool) -> string {
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, mark)
			for i in 0 ..< len(s) {
				if !le {strings.write_byte(&b, 0)}
				strings.write_byte(&b, s[i])
				if le {strings.write_byte(&b, 0)}
			}
			return strings.to_string(b)
		}
		LINE :: "a line of plain text, long enough\n"
		Row :: struct {
			name, body: string,
			enc:        base.Encoding,
		}
		rows := []Row {
			{"UTF-8", "héllo wörld\n", .UTF8},
			{"UTF-8 with a mark", "\xEF\xBB\xBFhéllo\n", .UTF8},
			{"UTF-16 LE", wide(LINE, "\xFF\xFE", true), .UTF16LE},
			{"UTF-16 LE without a mark", wide(LINE, "", true), .UTF16LE},
			{"UTF-16 BE without a mark", wide(LINE, "", false), .UTF16BE},
			{"Windows-1252", "caf\xE9 na\xEFve, d\xE9j\xE0 vu\n", .CP1252},
		}
		for r in rows do for restored in ([]bool{false, true}) {
			first, wrong := "", 0
			for via in base.Encoding do for then in base.Encoding {
				if via == r.enc || then == r.enc {continue}
				d, p := ts_open("f12.txt", r.body)
				right := d.enc == r.enc
				if restored {
					// A tab built from its kept text, in the encoding that was chosen before.
					doc_set_encoding(d, via)
					e := new(Document)
					doc_from_content_into(e, slice.clone(transmute([]u8)ts_text(d)), p, via)
					e.had_bom, e.eol, e.disk_stamp = d.had_bom, d.eol, d.disk_stamp
					doc_close(d)
					free(d)
					d = e
				} else {doc_set_encoding(d, via)}
				doc_set_encoding(d, then)
				doc_set_encoding(d, r.enc)
				modified := d.modified && !restored // a restored tab does not know its file's text
				doc_save(d, d.path)
				if ts_disk(p) != r.body || !right || modified {
					wrong += 1
					if first == "" {first = fmt.tprintf(" -- over %v and %v: opened as %v, modified %v, saved as %x", via, then, d.enc, modified, ts_disk(p)[:min(len(ts_disk(p)), 12)])}
				}
				ts_close(d)
			}
			ts_chk(bad, wrong == 0, fmt.tprintf("F %s%s: %d ways over other encodings change the file%s", r.name, ", restored" if restored else "", wrong, first))
		}
		{
			// The count of what a save would lose is taken in pieces of 16 KB.
			wrong := 0
			for ch in ([]string{"é", "中", "😀", "\xED\xA0\xBD"}) do for at in 16 * 1024 - 5 ..= 16 * 1024 + 1 {
				d := new(Document)
				doc_new_into(d)
				doc_insert_text(d, transmute([]u8)strings.concatenate({strings.repeat("a", at, context.temp_allocator), ch, "bcd"}, context.temp_allocator))
				doc_set_encoding(d, .UTF16LE)
				if doc_save_lost(d) != 0 {wrong += 1}
				doc_close(d)
				free(d)
			}
			ts_chk(bad, wrong == 0, fmt.tprintf("F a character over the edge of a piece is not counted as lost: %d of 28 are", wrong))
		}
	}

	// --- F: a UTF-16 file with an odd last byte grows under a redo list ---------------------
	@(private = "file")
	ts_odd_grows_part :: proc(bad: ^int) {
		fmt.println("-- F: a file with an odd last byte grows --")
		t: plat.Text
		for r in ([]struct {
				more, text, file: string,
			} {
				{"\x00d\x00", "abcd", "\xFF\xFEX\x00a\x00b\x00c\x00d\x00"},
				{"\x00d", "abc", "\xFF\xFEX\x00a\x00b\x00c\x00d"},
				{"\x00d\x00\n\x00e", "abcd\n", "\xFF\xFEX\x00a\x00b\x00c\x00d\x00\n\x00e"},
			}) {
			d, p := ts_open("f13.txt", "\xFF\xFEa\x00b\x00c")
			ts_caret(d, 0)
			ts_type(d, "X")
			doc_undo(d)
			f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
			os.write(f, transmute([]u8)r.more)
			os.close(f)
			doc_take_disk_report(d, plat.file_stamp(p), &t)
			grown, redo := ts_text(d), len(d.redo)
			doc_redo(d)
			doc_save(d, d.path)
			ts_chk(bad, grown == r.text && redo == 1 && ts_disk(p) == r.file, fmt.tprintf("F an odd last byte, %x more, a redo list (%d): %q, redone and saved as %x (want %q, %x)", r.more, redo, grown, ts_disk(p), r.text, r.file))
			ts_close(d)
		}
	}
}
