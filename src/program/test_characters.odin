#+build-project-name !product
// Layer: program -- part G of `textstatetest`: one key at every caret stop of a damaged
// text, and of a text of whole characters (base/whole.odin). The model knows a character
// without the product's code: it asks whether a piece of the text, on its own, is one valid
// character, and joins the few signs that the texts here have.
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
	tc_size :: proc(s: string, i: int) -> int {
		if strings.has_prefix(s[i:], "\r\n") {return 2}
		r, n := tc_point(s, i)
		if r < ' ' {return n}
		flag := r >= 0x1F1E6 && r <= 0x1F1FF
		picture, joined := r >= 0x1F440 && r <= 0x1F64F, false
		for i + n < len(s) {
			q, k := tc_point(s, i + n)
			switch {
			case q == 0x301, q == 0xFE0F, q == 0x1F3FD, q == 0x200D:
				if joined {picture = false} // a joiner joins only what is right after it
				joined = picture && q == 0x200D
				flag = false
			case joined && q >= 0x1F440 && q <= 0x1F64F:
				joined = false
			case flag && q >= 0x1F1E6 && q <= 0x1F1FF:
				flag = false
			case:
				return n
			}
			n += k
		}
		return n
	}

	// One code point, 0 for what stands alone.
	@(private = "file")
	tc_point :: proc(s: string, i: int) -> (r: rune, size: int) {
		size = tc_bytes(s, i)
		if utf8.valid_string(s[i:i + size]) {r, _ = utf8.decode_rune(s[i:])}
		return
	}

	// Where Backspace after the character [from, to) deletes from.
	@(private = "file")
	tc_back :: proc(s: string, from, to: int) -> int {
		r, _ := tc_point(s, from)
		if from == to || r == '\r' || r >= 0x1F1E6 && r <= 0x1F64F && r != 0x1F3FD {return from}
		at := to
		for at > from {
			at -= 1
			for s[at] & 0xC0 == 0x80 && at > from {at -= 1}
			if q, _ := tc_point(s, at); q != 0xFE0F && q != 0x1F3FD {break}
		}
		return at
	}

	@(private = "file")
	tc_bytes :: proc(s: string, i: int) -> int {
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
	tc_stops :: proc(s: string) -> []int {
		l := make([dynamic]int, context.temp_allocator)
		append(&l, 0)
		for i := 0; i < len(s); {
			i += tc_size(s, i)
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
					lo, hi = tc_back(s, prev, at), at
					doc_backspace(d)
				case:
					if at == len(s) {continue} // nothing to select
					doc_cursor_right(d, true)
					doc_backspace(d)
				}
				want := strings.concatenate({s[:lo], s[hi:]}, context.temp_allocator)
				if got := tc_now(d); got != want {return fmt.tprintf("%s at %d leaves %q, want %q", key, at, got, want)}
				if _, on := slice.binary_search(tc_stops(want), d.cursor); !on || d.anchor != d.cursor {return fmt.tprintf("%s at %d puts the caret at %d of %q, inside a character", key, at, d.cursor, want)}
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

	// The same in a cell of the grid and in a text field.
	@(private = "file")
	tc_fields :: proc(s: string) -> (why: string) {
		stops := tc_stops(s)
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
					lo = tc_back(s, prev, at)
					to = lo
				}
				want := strings.concatenate({s[:lo], s[hi:]}, context.temp_allocator)
				for x in tc_stops(want) {if x >= to {to = x;break}} // two that joined: after both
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
		stops := tc_stops(s)
		is :: proc(stops: []int, at: int) -> bool {
			_, ok := slice.binary_search(stops, at)
			return ok
		}
		for ls := 0; ls <= len(s); {
			le := strings.index_byte(s[ls:], '\n')
			line := s[ls:] if le < 0 else strings.trim_suffix(s[ls:][:le], "\r")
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
		wide := false // a character wider than the row: it is cut
		for a, k in stops[:len(stops) - 1] {wide ||= plat.text_cells(&tc_text, transmute([]u8)s[a:stops[k + 1]], 0, .Doc) > cols}
		for at := 0; at < len(s) && !wide; {
			end, line_end := wrap_row_end(d, &tc_text, at, cols)
			k, on := slice.binary_search(stops, end)
			if !on && !(line_end && s[end - 1] == '\r') {return fmt.tprintf("a wrapped row (%d columns) from %d ends at %d, inside a character", cols, at, end)}
			w := plat.text_cells(&tc_text, transmute([]u8)s[at:end], 0, .Doc)
			if w > cols && end > at + tc_size(s, at) {return fmt.tprintf("a wrapped row from %d has %d cells of %d", at, w, cols)}
			// ...and the next character did not fit, or the row ended at a space or the line.
			if last := s[stops[max(k - 1, 0)]]; !line_end && last != ' ' && last != '\t' {
				if more := plat.text_cells(&tc_text, transmute([]u8)s[at:end + tc_size(s, end)], 0, .Doc); more <= cols {return fmt.tprintf("a wrapped row from %d ends at %d with %d of %d cells, and one more fits", at, end, w, cols)}
			}
			at = end + (1 if line_end else 0)
			if end == len(s) {break}
		}
		return ""
	}

	// Whole characters, as a person meets them: `|` is the caret, before and after.
	@(private = "file")
	tc_whole :: proc(bad: ^int) {
		FAMILY :: "👨\u200D👩\u200D👧\u200D👦"
		chk :: proc(bad: ^int, ok: bool, label: string) {
			if !ok {bad^ += 1}
			fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
		}
		show :: proc(d: ^Document) -> string {
			s := tc_now(d)
			return strings.concatenate({s[:d.cursor], "|", s[d.cursor:]}, context.temp_allocator)
		}
		for r in ([]struct {
				key, text, want: string,
			} {
				{"Right", "a|" + FAMILY + "b", "a" + FAMILY + "|b"},
				{"Left", "🇩🇪🇫🇷|", "🇩🇪|🇫🇷"},
				{"Left", "xe\u0301|", "x|e\u0301"},
				{"Left", "가각|", "가|각"},
				{"Left", "a\r\n|b", "a|\r\nb"},
				{"Backspace", "a" + FAMILY + "|b", "a|b"},
				{"Backspace", "🇩🇪🇫🇷|", "🇩🇪|"},
				{"Backspace", "xe\u0301|", "xe|"},
				{"Delete", "|e\u0301x", "|x"},
				{"Delete", "a|" + FAMILY + "b", "a|b"},
				{"Delete", "🇩|a🇪x", "🇩🇪|x"}, // two halves meet: after both, so that the next Delete takes the x
				{"Backspace", "ea|\u0301x", "ea|x"}, // it stands inside: that whole letter's accent
				{"Ctrl+Right", "|!\u0301x y", "!\u0301|x y"},
				{"Ctrl+Left", "!\u0301x|", "!\u0301|x"},
				{"Ctrl+Left", "a \u0301b|", "a \u0301|b"},
				{"Ctrl+Backspace", "a " + FAMILY + "| b", "a | b"},
				{"Ctrl+Backspace", "x abc|\u0301y", "x \u0301|y"}, // the accent joins the space: the caret goes after it
				{"Ctrl+Delete", "|a!\u0301b", "|!\u0301b"},
				{"Ctrl+Delete", "!|a\u0301 b", "!|b"},
				{"type xy", "|\u0301", "xy\u0301|"}, // the text stays in the order that it was typed in
				{"type family", "|👧", FAMILY + "|👧"},
				{"type family", "\u200D|", "\u200D" + FAMILY + "|"},
				{"paste, type", "|\u0301", "xyz\u0301|"},
				{"paste, Backspace", "a|\u0301", "axy|"},
				{"Down", "a|bc\n🇩🇪🇫🇷", "abc\n|🇩🇪🇫🇷"},
				{"Down", "abcdefghi|\n" + FAMILY + "b", "abcdefghi\n" + FAMILY + "b|"},
				{"Up", FAMILY + "b\nabc|", "|" + FAMILY + "b\nabc"},
				{"Home", "e\u0301b|", "|e\u0301b"},
				{"End", "|be\u0301\r\n", "be\u0301|\r\n"},
			}) {
			at := strings.index_byte(r.text, '|')
			d := tc_doc(strings.concatenate({r.text[:at], r.text[at + 1:]}, context.temp_allocator))
			d.cursor, d.anchor = at, at
			d.view_cols = 200
			switch r.key {
			case "Right":
				doc_cursor_right(d, false)
			case "Left":
				doc_cursor_left(d, false)
			case "Up":
				doc_cursor_up(d, &tc_text, false)
			case "Down":
				doc_cursor_down(d, &tc_text, false)
			case "Home":
				doc_cursor_home(d, false)
			case "End":
				doc_cursor_end(d, false)
			case "Backspace":
				doc_backspace(d)
			case "Delete":
				doc_delete_fwd(d)
			case "Ctrl+Right":
				doc_word_right(d, false)
			case "Ctrl+Left":
				doc_word_left(d, false)
			case "Ctrl+Backspace":
				doc_delete_word_back(d)
			case "Ctrl+Delete":
				doc_delete_word_fwd(d)
			case "type xy":
				doc_insert_rune(d, 'x')
				doc_insert_rune(d, 'y')
			case "type family":
				for q in FAMILY {doc_insert_rune(d, q)}
			case "paste, type":
				doc_insert_text(d, transmute([]u8)string("xy"))
				doc_insert_rune(d, 'z')
			case "paste, Backspace":
				doc_insert_text(d, transmute([]u8)string("xy"))
				doc_backspace(d)
			}
			got := show(d)
			chk(bad, got == r.want && d.anchor == d.cursor, fmt.tprintf("G %s: %q (want %q)", r.key, got, r.want))
			if strings.has_prefix(r.key, "type") {
				n := len(d.undo)
				doc_undo(d)
				chk(bad, n == 1 && show(d) == r.text, fmt.tprintf("G %s, one undo: %q", r.key, show(d)))
			}
			doc_close(d)
			free(d)

			// The same key in a text field and in a cell of the grid.
			f := make([dynamic]u8, context.temp_allocator)
			append(&f, r.text[:at])
			append(&f, r.text[at + 1:])
			st := Field_State{caret = at, anchor = at, known = len(f)}
			c := tc_doc("")
			append(&c.table_edit_buf, ..f[:])
			c.table_edit_caret = at
			switch r.key {
			case "Backspace":
				if at == 2 && f[0] == 'e' {st.caret, st.anchor, c.table_edit_caret = 4, 4, 4} // a field never stands inside
				field_backspace(&st, &f)
				table_edit_backspace(c)
			case "Delete":
				field_delete(&st, &f)
				table_edit_delete(c)
			case "type xy", "type family":
				for q in ("xy" if r.key == "type xy" else FAMILY) {
					b, n := utf8.encode_rune(q)
					field_insert(&st, &f, string(b[:n]))
					table_edit_rune(c, q)
				}
			case:
				doc_close(c)
				free(c)
				continue
			}
			in_field := strings.concatenate({string(f[:st.caret]), "|", string(f[st.caret:])}, context.temp_allocator)
			in_cell := strings.concatenate({string(c.table_edit_buf[:c.table_edit_caret]), "|", string(c.table_edit_buf[c.table_edit_caret:])}, context.temp_allocator)
			chk(bad, in_field == r.want && in_cell == r.want, fmt.tprintf("G %s in a field: %q, in a cell: %q", r.key, in_field, in_cell))
			doc_close(c)
			free(c)
		}

		{
			// Text that came from outside has the length of the old one: nothing goes inside a letter.
			f := make([dynamic]u8, context.temp_allocator)
			st: Field_State
			field_insert(&st, &f, "x")
			field_insert(&st, &f, "yz")
			clear(&f)
			append(&f, "漢")
			st.typed = 1
			field_insert(&st, &f, "!")
			chk(bad, string(f[:]) == "漢!", fmt.tprintf("G a field that was filled again, then a letter: %q", string(f[:])))
		}

		{
			// The place that is drawn, the place that is clicked and the place in the text.
			s := "a" + FAMILY + "🇩🇪e\u0301가\u11A8b"
			d := tc_doc(s)
			d.view_cols = 200
			wrong := 0
			stops := tc_stops("a" + FAMILY + "🇩🇪e\u0301")
			for at in stops {
				cell := line_cell_col(d, &tc_text, 0, at)
				if line_offset_at_cell(d, &tc_text, 0, len(s), cell) != at {wrong += 1}
			}
			chk(bad, wrong == 0, fmt.tprintf("G drawn and clicked: %d of %d places differ", wrong, len(stops)))
			w := line_cell_col(d, &tc_text, 0, 1 + len(FAMILY)) - 1
			cut := 0
			for c in 0 ..< w {if line_offset_at_cell(d, &tc_text, 0, len(s), 1 + c) != 1 {cut += 1}}
			chk(bad, w == 8 && cut == 0, fmt.tprintf("G a click on each of the %d cells of a family goes before it: %d wrong", w, cut))
			doc_select_word_at(d, 1 + 4)
			chk(bad, d.anchor == 0 && d.cursor == len(s), "G a double click inside a family takes the word")
			d.anchor, d.cursor = 0, len(s)
			n, _, _ := doc_sel_measure(d)
			chk(bad, n == 6, fmt.tprintf("G the footer counts %d characters selected (want 6)", n))
			stp := Field_State{caret = len(s), anchor = len(s), known = len(s)}
			cf := chrome_field_layout(&tc_text, transmute([]u8)s, stp, 0, 0, 2000, 30, 4, 16)
			chk(bad, len(cf.offs) == 7 && cf.caret_k == 6, fmt.tprintf("G a text field has %d places for the caret (want 7)", len(cf.offs)))
			doc_close(d)
			free(d)
		}

		{
			// A letter with 100,000 accents, longer than a row can be: every key gets past it.
			s := strings.concatenate({"ab\nxe", strings.repeat("\u0301", 100_000, context.temp_allocator), "y\ncd"}, context.temp_allocator)
			lo, hi := 4, len(s) - 4
			for wrap in ([]bool{false, true}) {
				d := tc_doc(s)
				d.view_cols, d.wrap = 40, wrap
				is :: proc(d: ^Document, lo, hi: int) -> bool {return d.cursor <= lo || d.cursor >= hi}
				ok := true
				steps := 0
				for ; d.cursor < len(s) && steps < 40; steps += 1 {doc_cursor_down(d, &tc_text, false);ok &&= is(d, lo, hi)}
				down := d.cursor == len(s)
				for steps = 0; d.cursor > 0 && steps < 40; steps += 1 {doc_cursor_up(d, &tc_text, false);ok &&= is(d, lo, hi)}
				chk(bad, ok && down && d.cursor == 0, fmt.tprintf("G over 100,000 accents, down and up again (word wrap %v)", wrap))
				d.cursor, d.anchor = lo, lo
				doc_cursor_right(d, false)
				right := d.cursor == hi
				doc_cursor_left(d, true)
				chk(bad, right && d.cursor == lo && d.anchor == hi, fmt.tprintf("G ...and across, with one key each (word wrap %v)", wrap))
				at := line_offset_at_cell(d, &tc_text, 3, 3 + RENDER_LINE_CAP, 5)
				chk(bad, at <= lo || at >= hi, "G ...and a click after it is not inside")
				doc_close(d)
				free(d)
			}
		}

		{
			// A column caret inside a wide character: nothing is selected, so typing takes nothing
			// away, and what is typed stays together. Backspace takes it back.
			for wide in ([]string{FAMILY, "漢字漢", "🇩🇪🇫🇷🇩🇪", "\t\t", "e\u0301中"}) {
				s := strings.concatenate({"abcdefgh\n", wide, "yz\nabcdefgh"}, context.temp_allocator)
				second := 9
				for c in 1 ..= 5 {
					d := tc_doc(s)
					d.view_cols = 200
					set :: proc(d: ^Document, c, last: int) {
						d.block, d.block_run = true, d.block_run + 1
						d.block_anchor_line_start, d.block_anchor_cell, d.block_cursor_line_start, d.block_cursor_cell = 0, c, last, c
					}
					set(d, c, len(s) - 8)
					ok := true
					row :: proc(d: ^Document, k: int) -> string {return strings.split(tc_now(d), "\n", context.temp_allocator)[k]}
					for q in "x中" {
						b, n := utf8.encode_rune(q)
						ok &&= block_replace(d, &tc_text, b[:n])
					}
					at := strings.index(row(d, 1), "x中")
					ok &&= at >= 0
					if ok {
						r := row(d, 1)
						rest := strings.concatenate({r[:at], r[at + 4:]}, context.temp_allocator)
						_, on := slice.binary_search(tc_stops(s), second + at)
						ok = on && rest == strings.concatenate({wide, "yz"}, context.temp_allocator) && row(d, 0) == strings.concatenate({s[:c], "x中", s[c:8]}, context.temp_allocator) && row(d, 2) == row(d, 0)
					}
					typed := tc_now(d)
					block_delete(d, &tc_text, false)
					one := strings.count(tc_now(d), "中") == strings.count(s, "中") && strings.count(tc_now(d), "x") == 3
					block_delete(d, &tc_text, false)
					chk(bad, ok && one && tc_now(d) == s, fmt.tprintf("G a column caret at cell %d of %q: %q, two Backspace %q", c, wide, typed, tc_now(d)))
					doc_close(d)
					free(d)
				}
			}
			// With a width, a character that it cuts is marked as a whole, and goes as a whole.
			s := strings.concatenate({"abcdefghij\n", FAMILY, "yz"}, context.temp_allocator)
			d := tc_doc(s)
			d.block, d.block_anchor_cell, d.block_cursor_line_start, d.block_cursor_cell = true, 3, 11, 5
			block_replace(d, &tc_text, transmute([]u8)string("x"))
			block_replace(d, &tc_text, transmute([]u8)string("w"))
			chk(bad, tc_now(d) == "abcxwfghij\nxwyz", fmt.tprintf("G a column with a width through a family, typed over: %q", tc_now(d)))
			doc_close(d)
			free(d)
		}

		{
			// The file changed while Newtpad was closed, and the caret would be inside a family.
			d := tc_doc("ab " + FAMILY + "Z end")
			l := Session_Line{cursor = 14, anchor = 14}
			session_tab_place(d, &l, false, false)
			doc_delete_word_back(d)
			chk(bad, tc_now(d) == "ab Z end", fmt.tprintf("G a restored caret inside a family, then Ctrl+Backspace: %q", tc_now(d)))
			doc_close(d)
			free(d)
		}

		{
			// Word wrap: a family goes to the next row as a whole. In a window that is too narrow
			// for it, it is cut so that all of it shows, and the caret still gets past it.
			s := "abc" + FAMILY + "def" + FAMILY
			d := tc_doc(s)
			d.wrap = true
			d.view_cols = 10
			end, _ := wrap_row_end(d, &tc_text, 0, 10)
			chk(bad, end == 3, fmt.tprintf("G a wrapped row ends before a family that does not fit: at %d (want 3)", end))
			d.view_cols = 5
			stops, ok, turn := tc_stops(s), true, 0
			for ; d.cursor < len(s) && turn < 20; turn += 1 {
				doc_cursor_down(d, &tc_text, false)
				_, on := slice.binary_search(stops, d.cursor)
				ok &&= on
			}
			ok &&= d.cursor == len(s)
			for turn = 0; d.cursor > 0 && turn < 20; turn += 1 {
				doc_cursor_up(d, &tc_text, false)
				_, on := slice.binary_search(stops, d.cursor)
				ok &&= on
			}
			chk(bad, ok && d.cursor == 0, "G down and up through families in a window of five columns")
			doc_close(d)
			free(d)
		}

		{
			// A column over a flag, a family and a letter with an accent takes each as a whole.
			s := "ab🇩🇪c\nab" + FAMILY + "\nabe\u0301e\u0301"
			d := tc_doc(s)
			got := make([dynamic]string, context.temp_allocator)
			for ls in ([]int{0, strings.index(s, "\n") + 1, strings.last_index(s, "\n") + 1}) {
				lo, hi, _, ok := block_row_range(d, &tc_text, ls, 2, 3)
				append(&got, s[lo:hi] if ok else "?")
			}
			chk(bad, got[0] == "🇩🇪" && got[1] == FAMILY && got[2] == "e\u0301", fmt.tprintf("G a column one cell wide: %q", got[:]))
			doc_close(d)
			free(d)
		}
	}

	// Lines that a command moves can meet as one line break, or as a letter and its accent: the
	// caret and the selection are never put inside. Found by randomuser.py.
	@(private = "file")
	tc_lines :: proc(s: string) -> (why: string) {
		d := tc_doc(s)
		defer {doc_close(d);free(d)}
		{
			// Whole lines, moved to the end of a text that ends without a break.
			m := tc_doc("a\nb\nlast")
			m.anchor, m.cursor = 0, 4
			doc_move_lines(m, 1)
			if m.anchor != 5 || m.cursor != m.pt.length {why = fmt.tprintf("two lines moved down: %d to %d of %d", m.anchor, m.cursor, m.pt.length)}
			doc_close(m)
			free(m)
			if why != "" {return}
		}
		is_stop :: proc(s: string, at: int) -> bool {
			_, on := slice.binary_search(tc_stops(s), at)
			return on
		}
		stops := tc_stops(s)
		for name in ([]string{"up", "down", "duplicate", "delete", "join", "trim", "sort", "upper", "comment"}) do for at in stops do for other in stops {
			d.cursor, d.anchor = at, other
			steps := len(d.undo)
			switch name {
			case "up": doc_move_lines(d, -1)
			case "down": doc_move_lines(d, 1)
			case "duplicate": doc_duplicate_lines(d)
			case "delete": doc_delete_lines(d)
			case "join": doc_join_lines(d)
			case "trim": doc_trim_trailing(d)
			case "sort": doc_sort_lines(d, .Ascending)
			case "upper": doc_change_case(d, .Upper)
			case "comment": doc_toggle_line_comment(d)
			}
			got := tc_now(d)
			if !is_stop(got, d.cursor) || !is_stop(got, d.anchor) {return fmt.tprintf("%s with the caret at %d and %d of %q puts it at %d and %d of %q", name, at, other, s, d.cursor, d.anchor, got)}
			for len(d.undo) > steps {doc_undo(d)}
			if now := tc_now(d); now != s {return fmt.tprintf("%s and undo: %q", name, now)}
		}
		return ""
	}

	text_characters_part :: proc(bad: ^int) {
		chk :: proc(bad: ^int, ok: bool, label: string) {
			if !ok {bad^ += 1}
			fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
		}
		fmt.println("-- G: one key at each caret stop of a damaged text --")
		for t in ([]string{"b\ntail\r", "a\r\nb\r\nc\r", "e\n\u0301x\nf", " \u0301a \n \u0301b\n", "x\r\n\r\ny", "👩\n\u200d👧\nz"}) {
			why := tc_lines(t)
			chk(bad, why == "", fmt.tprintf("G line commands on %q%s%s", t, ": " if why != "" else "", why))
		}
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

		tc_whole(bad)

		PIECES := []string {
			"a", "b", " ", "\n", "\r\n", "\r", "\t", "é", "中", "😀", "’", "\u0301",
			"👩", "👧", "\u200D", "\uFE0F", "🏽", "🇩", "🇪", "\u0301", "👩\u200D👧",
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
