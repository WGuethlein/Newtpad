// Layer: program -- part G of `textstatetest`: one key at every caret stop of a damaged
// text. The model knows a character without the product's code: it asks whether a piece
// of the text, on its own, is one valid character.
package main

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	tc_text: plat.Text // faces only

	// The character at `i`: a line break, one valid sequence, half a surrogate pair as a
	// damaged UTF-16 file has it, or one byte.
	@(private = "file")
	tc_size :: proc(s: string, i: int, crlf := true) -> int {
		if crlf && strings.has_prefix(s[i:], "\r\n") {return 2}
		for k := min(4, len(s) - i); k > 1; k -= 1 {
			if utf8.valid_string(s[i:i + k]) && utf8.rune_count_in_string(s[i:i + k]) == 1 {return k}
			if k == 3 && s[i] == 0xED && s[i + 1] >= 0xA0 && s[i + 1] <= 0xBF && s[i + 2] >= 0x80 && s[i + 2] <= 0xBF {return k}
		}
		return 1
	}

	@(private = "file")
	ts_random :: proc(r: ^u64, n: int) -> int {
		r^ ~= r^ << 13
		r^ ~= r^ >> 7
		r^ ~= r^ << 17
		return int(r^ % u64(n))
	}

	@(private = "file")
	tc_stops :: proc(s: string, crlf := true) -> []int {
		l := make([dynamic]int, context.temp_allocator)
		append(&l, 0)
		for i := 0; i < len(s); {
			i += tc_size(s, i, crlf)
			append(&l, i)
		}
		return l[:]
	}

	@(private = "file")
	tc_doc :: proc(s: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, slice.clone(transmute([]u8)s), "", .UTF8)
		doc_index_start(d)
		for !doc_index_done(d) {}
		return d
	}

	@(private = "file")
	tc_now :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// The first thing that is wrong with `s`, "" when nothing is.
	@(private = "file")
	tc_keys :: proc(s: string) -> (why: string) {
		d := tc_doc(s)
		defer {doc_close(d);free(d)}
		stops := tc_stops(s)
		chars := 0
		for at, k in stops {
			next := stops[min(k + 1, len(stops) - 1)]
			prev := stops[max(k - 1, 0)]
			put :: proc(d: ^Document, at: int) {d.cursor, d.anchor = at, at}
			put(d, at)
			doc_cursor_right(d, false)
			if d.cursor != next {return fmt.tprintf("Right at %d goes to %d, want %d", at, d.cursor, next)}
			put(d, at)
			doc_cursor_left(d, false)
			if d.cursor != prev {return fmt.tprintf("Left at %d goes to %d, want %d", at, d.cursor, prev)}
			for key in ([]string{"Delete", "Backspace", "Shift+Right, Backspace"}) {
				put(d, at)
				lo, hi := at, next
				switch key {
				case "Delete":
					doc_delete_fwd(d)
				case "Backspace":
					lo, hi = prev, at
					doc_backspace(d)
				case:
					if at == len(s) {continue} // nothing to select
					doc_cursor_right(d, true)
					doc_backspace(d)
				}
				want := strings.concatenate({s[:lo], s[hi:]}, context.temp_allocator)
				if got := tc_now(d); got != want {return fmt.tprintf("%s at %d leaves %q, want %q", key, at, got, want)}
				if lo == hi {continue}
				doc_undo(d)
				if got := tc_now(d); got != s {return fmt.tprintf("%s at %d and undo: %q", key, at, got)}
			}
			d.anchor, d.cursor = 0, at
			if n, _, _ := doc_sel_measure(d); n != chars {return fmt.tprintf("the first %d bytes selected: %d characters, want %d", at, n, chars)}
			if at < len(s) && s[at] != '\r' && s[at] != '\n' {chars += 1}
		}
		return ""
	}

	// The same in a cell of the grid and in a text field, which hold no line break.
	@(private = "file")
	tc_fields :: proc(s: string) -> (why: string) {
		stops := tc_stops(s, false)
		d := tc_doc("")
		defer {doc_close(d);free(d)}
		for at, k in stops {
			next, prev := stops[min(k + 1, len(stops) - 1)], stops[max(k - 1, 0)]
			for key in ([]string{"Right", "Left", "Delete", "Backspace"}) {
				lo, hi, to := at, at, at
				switch key {
				case "Right":
					to = next
				case "Left":
					to = prev
				case "Delete":
					hi = next
				case "Backspace":
					lo, to = prev, prev
				}
				want := strings.concatenate({s[:lo], s[hi:]}, context.temp_allocator)
				clear(&d.table_edit_buf)
				append(&d.table_edit_buf, s)
				d.table_edit_caret = at
				f := make([dynamic]u8, context.temp_allocator)
				append(&f, s)
				st := Field_State{caret = at, anchor = at, known = len(s)}
				switch key {
				case "Right":
					table_edit_caret_go(d, .Right)
					field_move(&st, f[:], .Right, false)
				case "Left":
					table_edit_caret_go(d, .Left)
					field_move(&st, f[:], .Left, false)
				case "Delete":
					table_edit_delete(d)
					field_delete(&st, &f)
				case "Backspace":
					table_edit_backspace(d)
					field_backspace(&st, &f)
				}
				if string(d.table_edit_buf[:]) != want || d.table_edit_caret != to {return fmt.tprintf("a cell, %s at %d: %q, caret %d (want %q, %d)", key, at, d.table_edit_buf[:], d.table_edit_caret, want, to)}
				if string(f[:]) != want || st.caret != to {return fmt.tprintf("a text field, %s at %d: %q, caret %d (want %q, %d)", key, at, f[:], st.caret, want, to)}
			}
		}
		return ""
	}

	// Every place that a click, a column selection or a wrapped row ends on is a stop, and
	// a wrapped row is as wide as the window at most.
	@(private = "file")
	tc_places :: proc(s: string, cols: int) -> (why: string) {
		d := tc_doc(s)
		defer {doc_close(d);free(d)}
		stops := tc_stops(s, false)
		is :: proc(stops: []int, at: int) -> bool {
			_, ok := slice.binary_search(stops, at)
			return ok
		}
		for ls := 0; ls <= len(s); {
			le := strings.index_byte(s[ls:], '\n')
			line := s[ls:] if le < 0 else s[ls:][:le]
			if len(line) > 0 && len(line) < 200 {
				cells := plat.text_cells(&tc_text, transmute([]u8)line, 0, .Doc)
				for c in 0 ..= cells {
					if at := ls + plat.text_bytes_for_cells(&tc_text, transmute([]u8)line, c, 0, .Doc); !is(stops, at) {return fmt.tprintf("a click on cell %d of the line at %d gives %d, inside a character", c, ls, at)}
					lo, hi, _, ok := block_row_range(d, &tc_text, ls, c, min(c + 2, cells))
					if ok && (!is(stops, lo) || !is(stops, hi)) {return fmt.tprintf("a column from cell %d of the line at %d: [%d, %d) cuts a character", c, ls, lo, hi)}
				}
			}
			if le < 0 {break}
			ls += le + 1
		}
		d.wrap = true
		for at := 0; at < len(s); {
			end, line_end := wrap_row_end(d, &tc_text, at, cols)
			if !is(stops, end) {return fmt.tprintf("a wrapped row (%d columns) from %d ends at %d, inside a character", cols, at, end)}
			w := plat.text_cells(&tc_text, transmute([]u8)s[at:end], 0, .Doc)
			if w > cols && end > at + tc_size(s, at) {return fmt.tprintf("a wrapped row from %d has %d cells of %d", at, w, cols)}
			// ...and the next character did not fit, or the row ended at a space or the line.
			if !line_end && s[end - 1] != ' ' && s[end - 1] != '\t' {
				if more := plat.text_cells(&tc_text, transmute([]u8)s[at:end + tc_size(s, end, false)], 0, .Doc); more <= cols {return fmt.tprintf("a wrapped row from %d ends at %d with %d of %d cells, and one more fits", at, end, w, cols)}
			}
			at = end + (1 if line_end else 0)
			if end == len(s) {break}
		}
		return ""
	}

	text_characters_part :: proc(bad: ^int) {
		chk :: proc(bad: ^int, ok: bool, label: string) {
			if !ok {bad^ += 1}
			fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
		}
		fmt.println("-- G: one key at each caret stop of a damaged text --")
		if tc_text.chains[.Doc].n == 0 && !plat.text_load_faces(&tc_text) {
			chk(bad, false, "no fonts: cannot lay out a line")
			return
		}
		for r in ([]struct {
				name, text, key: string,
				at:              int,
				want:            string,
			} {
				{"Delete before a stray byte", "don\x92t go", "Delete", 3, "dont go"},
				{"Backspace after a stray byte", "don\x92t go", "Backspace", 4, "dont go"},
				{"Delete before a stray lead byte", "caf\xE9 noir", "Delete", 3, "caf noir"},
				{"Delete before a stray byte at the end of a line", "caf\xE9\r\nnext", "Delete", 3, "caf\r\nnext"},
				{"Backspace after two stray bytes", "a\x92\x92b", "Backspace", 3, "a\x92b"},
				{"Delete before a cut character", "a\xE4\xB8b", "Delete", 1, "a\xB8b"},
				{"Delete before a stray byte at the end of the text", "ab\xF0", "Delete", 2, "ab"},
				{"Delete before half a pair", "a\xED\xA0\xBDb", "Delete", 1, "ab"},
				{"Delete before a line break", "a\r\nb", "Delete", 1, "ab"},
				{"Right over a stray byte, then X", "caf\xE9 noir", "Right, X", 3, "caf\xE9X noir"},
			}) {
			d := tc_doc(r.text)
			d.cursor, d.anchor = r.at, r.at
			switch r.key {
			case "Delete":
				doc_delete_fwd(d)
			case "Backspace":
				doc_backspace(d)
			case:
				doc_cursor_right(d, false)
				doc_insert_rune(d, 'X')
			}
			chk(bad, tc_now(d) == r.want, fmt.tprintf("G %s: %q (want %q)", r.name, tc_now(d), r.want))
			doc_close(d)
			free(d)
		}

		{
			// A character over the edge of one read (4,096 bytes): counted once, and a column
			// that ends beside it does not cut it.
			wrong := 0
			for ch in ([]string{"é", "中", "😀", "\xED\xA0\xBD"}) do for at in 4096 - 4 ..= 4096 {
				s := strings.concatenate({strings.repeat("a", at, context.temp_allocator), ch, "bcd"}, context.temp_allocator)
				d := tc_doc(s)
				d.anchor, d.cursor = 0, len(s)
				if n, _, _ := doc_sel_measure(d); n != at + 4 {wrong += 1}
				w := plat.text_cells(&tc_text, transmute([]u8)ch, at, .Doc)
				lo, hi, _, ok := block_row_range(d, &tc_text, 0, at, at + w)
				if !ok || lo != at || hi != at + len(ch) {wrong += 1}
				lo, hi, _, ok = block_row_range(d, &tc_text, 0, at + w, at + w + 1)
				if !ok || s[lo:hi] != "b" {wrong += 1}
				doc_close(d)
				free(d)
			}
			chk(bad, wrong == 0, fmt.tprintf("G a character over the edge of one read: %d of 60 wrong", wrong))
		}

		{
			// The same for a wrapped row, which is read 512 bytes at a time: in a window that
			// has room for the character the row takes it, and in one that has not it ends before.
			wrong, first := 0, ""
			for ch in ([]string{"é", "中", "😀", "\xED\xA0\xBD"}) do for at in 512 - 4 ..= 512 {
				s := strings.concatenate({strings.repeat("a", at, context.temp_allocator), ch, "bcd"}, context.temp_allocator)
				d := tc_doc(s)
				d.wrap = true
				w := plat.text_cells(&tc_text, transmute([]u8)ch, at, .Doc)
				fits, _ := wrap_row_end(d, &tc_text, 0, at + w)
				not, _ := wrap_row_end(d, &tc_text, 0, at + w - 1)
				if fits != at + len(ch) || not != at {
					wrong += 1
					if first == "" {first = fmt.tprintf(" -- %q at %d: the row ends at %d and at %d", ch, at, fits, not)}
				}
				doc_close(d)
				free(d)
			}
			chk(bad, wrong == 0, fmt.tprintf("G a character over the edge of one read, in a wrapped row: %d of 20 wrong%s", wrong, first))
		}

		PIECES := []string {
			"a", "b", " ", "\n", "\r\n", "\r", "\t", "é", "中", "😀", "’", "\u0301",
			"\xED\xA0\xBD", "\xED\xB0\x80", "\x92", "\xE9", "\xC3", "\xA9", "\xE4\xB8", "\xF0\x9F\x98", "\xFF", "\x80\x80", "\xC0\x80", "\xED\xA0", "\x00",
		}
		for part in ([]string{"keys", "cells and fields", "clicks, columns, wrap"}) {
			runs := 1500 if part != "clicks, columns, wrap" else 400
			first, wrong, long := "", 0, 0
			for i in 0 ..< runs {
				r := u64(20270101 + i) * 0x9E3779B97F4A7C15
				b := strings.builder_make(context.temp_allocator)
				n := 1 + ts_random(&r, 12)
				if part == "clicks, columns, wrap" && i % 4 == 0 {n = 400;long += 1} // over the 512 bytes of one read
				for _ in 0 ..< n {
					p := PIECES[ts_random(&r, len(PIECES))]
					if part == "cells and fields" && (p == "\n" || p == "\r\n" || p == "\r") {p = "x"}
					if n == 400 && (p == "\n" || p == "\r\n") {p = "é"}
					strings.write_string(&b, p)
				}
				s := strings.to_string(b)
				why := ""
				switch part {
				case "keys":
					why = tc_keys(s)
				case "cells and fields":
					why = tc_fields(s)
				case:
					why = tc_places(s, 3 + ts_random(&r, 90))
				}
				if why != "" {
					wrong += 1
					if first == "" {first = fmt.aprintf(" -- text %d, %q: %s", i, s[:min(len(s), 60)], why)}
				}
				free_all(context.temp_allocator)
			}
			chk(bad, wrong == 0, fmt.tprintf("G %s: %d damaged texts, %d wrong%s", part, runs, wrong, first))
			delete(first)
		}
	}
}
