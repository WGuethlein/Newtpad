#+build-project-name !product
// Layer: program -- `regexlinestest`: a regex search of one
// line never depends on the line before it, a match is made of whole characters, and
// Replace writes exactly the text it should.
//
//   1. ten lines that all match are ten matches, for patterns whose first
//      instruction is an alternative, an option, a wildcard or a boundary; empty
//      matches end, with no more searches than the line has characters, plus one;
//   2. random patterns over random lines: every published match, and every group Replace
//      recovers for it, is what a fresh machine started at each character of the line
//      gives; and a table whose expected values are Python's;
//   3. no match edge is inside a character; accented, Cyrillic, Chinese and emoji
//      text matches itself; a refused pattern says why, and where;
//   4. Replace All and Replace Match, byte for byte in the buffer and on disk
//      (UTF-8 and UTF-16); no replacement by groups deletes text;
//   5. the filter view lists exactly the matching lines;
//   6. over 256 KB, and lines of any length: a line is never cut, whichever way the
//      reads and the hand-over to the worker fall;
//   7. what one key press may cost, how fast a search is canceled, and what a Replace
//      All with groups costs, in the machine's own count of its work;
//   8. at the hand-over: the selection never turns back to a match above the caret, and
//      a count that is not final says so;
//   9. the guard: an edge inside a character is not published;
//  10. a file that cannot be read to its end: the search ends and says so.
//
// The dispatch arm is in test_modes.odin.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:thread"
import "core:time"
import "core:text/regex"
import rx_vm "core:text/regex/virtual_machine"
import "core:unicode/utf16"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	rxl_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Rxl_Span :: struct {
		at, n: int,
	}

	// A regex search over `src`, bytes as given, the way the find bar runs one.
	@(private = "file")
	rxl_open :: proc(src, pattern: string, case_sens := true, whole_word := false, repl := "") -> ^Document {
		c := make([]u8, len(src))
		copy(c, src)
		d := new(Document)
		doc_from_content_into(d, c, "rxl.txt", .UTF8)
		d.find.regex, d.find.case_sens, d.find.whole_word = true, case_sens, whole_word
		find_open(d, false)
		clear(&d.find.query)
		append(&d.find.query, pattern)
		clear(&d.find.replace)
		append(&d.find.replace, repl)
		find_recompute(d)
		rxl_settle(d)
		return d
	}

	// Wait for the search as the main loop does, but not for ever: a search that never
	// ends is then a FAIL line and not a mode that hangs. (doc_close stops its worker.)
	@(private = "file")
	rxl_stuck: int
	@(private = "file")
	rxl_settle :: proc(d: ^Document) {
		t0 := time.tick_now()
		for !find_settled(d) {
			find_merge(d)
			if time.duration_seconds(time.tick_since(t0)) > 20 {
				rxl_stuck += 1
				fmt.printfln("  FAIL the search for %q did not end in 20 s", string(d.find.query[:]))
				return
			}
		}
		find_merge(d) // a step can have waited for the end itself
	}

	@(private = "file")
	rxl_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	@(private = "file")
	rxl_spans :: proc(d: ^Document) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for m, i in find_matches_all(d) {
			if i == 24 {fmt.sbprintf(&sb, " ... (%d)", find_total(d));break}
			fmt.sbprintf(&sb, "%s%d+%d", "" if i == 0 else " ", m, find_matches_all(d, lens = true)[i])
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	rxl_text :: proc(d: ^Document) -> string {
		buf := make([]u8, d.pt.length, context.temp_allocator)
		base.pt_read(&d.pt, 0, buf)
		return string(buf)
	}

	// The ground truth for "inside a character": walk `s` from its start.
	@(private = "file")
	rxl_edges :: proc(s: string) -> []bool {
		edge := make([]bool, len(s) + 1, context.temp_allocator)
		for i := 0; i < len(s); {
			edge[i] = true
			_, n := utf8.decode_rune_in_string(s[i:])
			i += max(n, 1)
		}
		edge[len(s)] = true
		return edge
	}

	@(private = "file")
	RXL_TEN :: "ERROR request 0 failed\nERROR request 1 failed\nERROR request 2 failed\nERROR request 3 failed\nERROR request 4 failed\n" +
		"ERROR request 5 failed\nERROR request 6 failed\nERROR request 7 failed\nERROR request 8 failed\nERROR request 9 failed\n"
	@(private = "file")
	RXL_TEN_LINE :: 23 // bytes of one line, newline included

	regex_lines_test :: proc() -> int {
		bad := 0
		fmt.println("regexlinestest:")
		bad += rxl_lines_part()
		bad += rxl_empty_part()
		bad += rxl_random_part()
		bad += rxl_table_part()
		bad += rxl_differences_part()
		bad += rxl_chars_part()
		bad += rxl_faults_part()
		bad += rxl_large_part()
		bad += rxl_replace_part()
		bad += rxl_context_part()
		bad += rxl_keep_part()
		bad += rxl_save_part()
		bad += rxl_filter_part()
		bad += rxl_block_part()
		bad += rxl_long_line_part()
		bad += rxl_cut_part()
		bad += rxl_handover_part()
		bad += rxl_work_part()
		bad += rxl_press_part()
		bad += rxl_cancel_part()
		bad += rxl_groups_cost_part()
		bad += rxl_jump_plain_part()
		bad += rxl_jump_regex_part()
		bad += rxl_step_part()
		bad += rxl_filter_step_part()
		bad += rxl_replace_prefix_part()
		bad += rxl_status_part()
		bad += rxl_tabs_part()
		bad += rxl_guard_part()
		bad += rxl_unread_part()
		return bad + rxl_stuck
	}

	// --- 1. no line is skipped ------------------------------------------------------

	@(private = "file")
	rxl_lines_part :: proc() -> (bad: int) {
		fmt.println("-- 1: ten lines that all match are ten matches --")
		Case :: struct {
			pattern: string,
			n:       int, // length of the match at each line's start
		}
		cases := []Case{{`ERROR|WARN`, 5}, {`E?RROR`, 5}, {`.*ERROR.*`, 22}, {`\bERROR\b`, 5}, {`.+`, 22}, {`ERROR`, 5}, {`(WARN|ERROR) request`, 13}}
		for c in cases {
			want := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 10 {fmt.sbprintf(&want, "%s%d+%d", "" if i == 0 else " ", i * RXL_TEN_LINE, c.n)}
			d := rxl_open(RXL_TEN, c.pattern)
			got := rxl_spans(d)
			rxl_chk(&bad, got == strings.to_string(want), fmt.tprintf("%s: %d of 10 matches (%s)", c.pattern, find_total(d), got))
			// The other tabs' count (Find in All Tabs) is the same scan.
			find_count_start(d, 1, transmute([]u8)c.pattern, true, true, false)
			n, done := find_count_read(d)
			rxl_chk(&bad, done && n == 10, fmt.tprintf("%s: counted for another tab, %d of 10", c.pattern, n))
			rxl_close(d)
		}
		return
	}

	// Matches of no characters. Every search of a line starts at least one character after
	// the one before it, so a line of k characters takes at most k + 1; the count is
	// checked, at the end of a line and on an empty line too.
	@(private = "file")
	rxl_empty_part :: proc() -> (bad: int) {
		fmt.println("-- 1b: empty matches: where they are, and that the scan ends --")
		Case :: struct {
			src, pattern, want: string,
		}
		cases := []Case {
			{"a\n\nb\n", `^`, "0+0 2+0 3+0 5+0"},
			{"a\n\nb\n", `$`, "1+0 2+0 4+0 5+0"},
			{"a\n\n\nb", `^$`, "2+0 3+0"},
			{"é\n\nд\r\n", `$`, "2+0 3+0 6+0 8+0"},
			{"abc\nxx\nx", `x*`, "0+0 1+0 2+0 3+0 4+2 7+1"},
			{"abxd\n\nбx", `x*`, "0+0 1+0 2+1 4+0 5+0 6+0 8+1"},
			{"ab\ncd\n--\nef", `\b`, "0+0 2+0 3+0 5+0 9+0 11+0"},
			{"ab c\n\n", `\B`, "1+0 5+0 6+0"},
			{"ba\n\na", `(|a)`, "0+0 1+0 2+0 3+0 4+0 5+0"},
			{"ba\n\na", `(a|)`, "0+0 1+1 3+0 4+1"},
			{"ba\n\na", `(?:|a)+`, "0+0 1+0 2+0 3+0 4+0 5+0"},
			{"日a\r\n\r\n", `()`, "0+0 3+0 4+0 6+0 8+0"},
			{"日a\n\n", `(?:)*`, "0+0 3+0 4+0 5+0 6+0"},
			{"ab\n\n", `(|)`, "0+0 1+0 2+0 3+0 4+0"},
			{"ab\n\nb", `.*`, "0+2 3+0 4+1"},
			{"\xffa\n", `z*`, "0+0 1+0 2+0 3+0"},
		}
		for c in cases {
			regex_search_count = 0
			d := rxl_open(c.src, c.pattern)
			searches := regex_search_count
			got := rxl_spans(d)
			most := 1 // characters and lines of the text
			for i := 0; i < len(c.src); most += 1 {
				_, n := utf8.decode_rune(c.src[i:])
				i += n
			}
			rxl_chk(&bad, got == c.want && searches <= most, fmt.tprintf("%s over %q: %s (want %s), %d searches (at most %d)", c.pattern, c.src, got, c.want, searches, most))
			rxl_close(d)
		}
		return
	}

	// --- 2. against a fresh machine at every character --------------------------------

	@(private = "file")
	RXL_SEED :: u64(0x2026_1222_0006)
	@(private = "file")
	RXL_PATTERNS :: 500
	@(private = "file")
	RXL_LINES :: 24

	// `typed` is the pattern for the product, `ref` the same pattern as the bare library
	// reads it correctly: `#` escaped, {n,m} written so that it takes as many as it can.
	@(private = "file")
	Rxl_Gen :: struct {
		x:          u64,
		typed, ref: strings.Builder,
		groups:     int,
	}

	@(private = "file")
	rxl_rand :: proc(g: ^Rxl_Gen, n: int) -> int {
		g.x ~= g.x << 13
		g.x ~= g.x >> 7
		g.x ~= g.x << 17
		return int(g.x % u64(n))
	}

	@(private = "file")
	rxl_pick :: proc(g: ^Rxl_Gen, from: []string) -> string {return from[rxl_rand(g, len(from))]}

	@(private = "file")
	rxl_both :: proc(g: ^Rxl_Gen, s: string) {
		strings.write_string(&g.typed, s)
		strings.write_string(&g.ref, s)
	}

	@(private = "file")
	rxl_pattern :: proc(g: ^Rxl_Gen, depth: int) -> (empty: bool) { 	// it can match nothing
		lits := []string{"a", "b", "e", "E", "x", "1", " ", "é", "п", "日", "😀", "ERR"}
		sets := []string{".", ".", ".", `\w`, `\W`, `\d`, `\s`, `\D`, "[ab]", "[^a-z]", "[а-я]", "[éï]", "[^é]", "[0-9x]", "[#9]"}
		marks := []string{"^", "$", `\b`, `\B`, `\b`, `\B`}
		reps := []string{"*", "+", "?", "*?", "+?", "??", "{2}", "{2,}"}
		for alt in 0 ..< 1 + (rxl_rand(g, 5) / 3) {
			alt_empty := true
			defer if alt_empty {empty = true}
			if alt > 0 {rxl_both(g, "|")}
			for _ in 0 ..< 1 + rxl_rand(g, 3) {
				k := rxl_rand(g, 20)
				if k < 4 {
					rxl_both(g, rxl_pick(g, marks))
					continue // an anchor takes no repetition
				}
				from, groups := len(g.ref.buf), g.groups
				atom_empty := false
				switch {
				case k < 5:
					strings.write_string(&g.typed, "#")
					strings.write_string(&g.ref, `\#`)
				case k < 11:
					rxl_both(g, rxl_pick(g, lits))
				case k < 16 || depth >= 2:
					rxl_both(g, rxl_pick(g, sets))
				case:
					capture := g.groups < 4 && rxl_rand(g, 4) > 0
					if capture {g.groups += 1}
					rxl_both(g, "(" if capture else "(?:")
					atom_empty = rxl_pattern(g, depth + 1)
					rxl_both(g, ")")
				}
				defer if !atom_empty {alt_empty = false}
				switch rep := rxl_rand(g, 10); {
				case rep < 3:
					// Not {2,} of something that can be empty: the library writes it x x x*
					// and this program x x+, and the engines do not agree on it either.
					rs := rxl_pick(g, reps[:len(reps) - 1] if atom_empty else reps)
					rxl_both(g, rs)
					if rs[0] == '*' || rs[0] == '?' {atom_empty = true}
				case rep == 3 && g.groups == groups:
					// {1,3}, of something with no group: the thing once, then {,2} of it
					// again. (ERR{1,3} repeats the last R.)
					atom := strings.clone(string(g.ref.buf[from:]), context.temp_allocator)
					if atom == "ERR" {atom = "R"}
					strings.write_string(&g.typed, "{1,3}")
					strings.write_string(&g.ref, atom)
					strings.write_string(&g.ref, "{,2}")
				}
			}
		}
		return
	}

	@(private = "file")
	rxl_doc :: proc(g: ^Rxl_Gen) -> string {
		syms := []string{"a", "b", "e", "E", "x", "1", "9", " ", "_", "#", "ERR", "é", "ï", "Ж", "п", "日", "本", "😀", "\xff", "\x80", "\xc3", "\xe3\x81"}
		sb := strings.builder_make(context.temp_allocator)
		for l in 0 ..< RXL_LINES {
			if l > 0 {strings.write_string(&sb, "\r\n" if rxl_rand(g, 4) == 0 else "\n")}
			for _ in 0 ..< rxl_rand(g, 14) {strings.write_string(&sb, rxl_pick(g, syms))}
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	Rxl_Tally :: struct {
		spans, groups:        int, // match lists and groups that are wrong
		matches, later, word: int, // all; not the first of their line; those of a \b or \B pattern
	}

	// The reference: the leftmost match at or after `from`, from a machine that has run
	// nothing before, started at each character in turn on the whole line. It calls the
	// library only, and none of the product.
	@(private = "file")
	rxl_reference :: proc(re: regex.Regular_Expression, line: string, from: int) -> (saved: ^[20]int, ok: bool) {
		context.allocator = context.temp_allocator // the engine never frees `saved`
		for p := from; p <= len(line); {
			vm := rx_vm.create(re.program, line, context.temp_allocator)
			vm.class_data = re.class_data
			vm.string_pointer = p
			if p > 0 {vm.current_rune, _ = utf8.decode_last_rune(line[:p])}
			saved, ok = rx_vm.run(&vm, true)
			if ok && saved[0] == p {return}
			_, n := utf8.decode_rune(line[p:])
			p += max(n, 1)
		}
		return nil, false
	}

	// One pattern over one document: the published list and the groups Replace recovers,
	// against the reference.
	@(private = "file")
	rxl_compare :: proc(src, typed, ref: string, case_sens: bool, tally: ^Rxl_Tally) {
		flags := regex.Flags{.Unicode, .No_Optimization}
		if !case_sens {flags += {.Case_Insensitive}}
		re, err := regex.create(ref, flags, context.temp_allocator, context.temp_allocator)
		assert(err == nil)
		d := rxl_open(src, typed, case_sens)
		defer rxl_close(d)
		sub: Subst
		find_subst_begin(&sub, transmute([]u8)typed, case_sens)
		defer find_subst_end(&sub)
		has_word_edge := strings.contains(typed, `\b`) || strings.contains(typed, `\B`)

		want := make([dynamic]Rxl_Span, context.temp_allocator)
		out := make([dynamic]u8, context.temp_allocator)
		for ls := 0; ls <= len(src); {
			le := ls
			for le < len(src) && src[le] != '\n' {le += 1}
			te := le
			if te > ls && te < len(src) && src[te - 1] == '\r' {te -= 1}
			line := src[ls:te]
			last, first := -1, true
			for from := 0; from <= len(line); {
				saved, ok := rxl_reference(re, line, from)
				if !ok {break}
				a, b := saved[0], saved[1]
				from = b
				if a == b {
					_, n := utf8.decode_rune(line[b:])
					from += max(n, 1)
					if a == last {continue}
				}
				last = b
				append(&want, Rxl_Span{ls + a, b - a})
				exp, repl := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
				for g in 1 ..= sub.ngroups {
					x, y := saved[2 * g], saved[2 * g + 1]
					fmt.sbprintf(&exp, "<%s>", line[x:y] if x >= 0 && y >= x else "")
					fmt.sbprintf(&repl, "<${{%d}}>", g)
				}
				clear(&out)
				find_subst_one(&sub, &d.pt, ls + a, b - a, repl.buf[:], &out)
				tally.matches += 1
				if !first {tally.later += 1}
				if !first && has_word_edge {tally.word += 1}
				if string(out[:]) != strings.to_string(exp) {
					tally.groups += 1
					if tally.groups <= 5 {fmt.printfln("       groups of %q in %q at %d: %q, want %q", typed, line, a, string(out[:]), strings.to_string(exp))}
				}
				first = false
			}
			ls = le + 1
		}
		same := len(want) == find_total(d)
		for w, i in want {
			if !same {break}
			same = find_matches_all(d)[i] == w.at && find_matches_all(d, lens = true)[i] == w.n
		}
		if !same {
			tally.spans += 1
			if tally.spans <= 5 {
				exp := strings.builder_make(context.temp_allocator)
				for w, i in want {fmt.sbprintf(&exp, "%s%d+%d", "" if i == 0 else " ", w.at, w.n)}
				fmt.printfln("       pattern %q (case %v) over %q\n         published %s\n         reference %s", typed, case_sens, src, rxl_spans(d), strings.to_string(exp))
			}
		}
	}

	@(private = "file")
	rxl_random_part :: proc() -> (bad: int) {
		fmt.printfln("-- 2: %d random patterns, seed %x: published == a fresh machine at every character --", RXL_PATTERNS, RXL_SEED)
		arena: mem.Dynamic_Arena
		mem.dynamic_arena_init(&arena)
		defer mem.dynamic_arena_destroy(&arena)
		context.temp_allocator = mem.dynamic_arena_allocator(&arena)
		g := Rxl_Gen{x = RXL_SEED}
		tally: Rxl_Tally
		for i in 0 ..< RXL_PATTERNS {
			g.typed = strings.builder_make(context.temp_allocator)
			g.ref = strings.builder_make(context.temp_allocator)
			g.groups = 0
			_ = rxl_pattern(&g, 0)
			rxl_compare(rxl_doc(&g), strings.to_string(g.typed), strings.to_string(g.ref), i % 2 == 0, &tally)
			mem.dynamic_arena_free_all(&arena)
		}
		rxl_chk(&bad, tally.matches > 10 * RXL_PATTERNS && tally.word > 100, fmt.tprintf("%d matches, %d of them not the first of their line, %d of those of a \\b or \\B pattern", tally.matches, tally.later, tally.word))
		rxl_chk(&bad, tally.spans == 0, fmt.tprintf("%d of %d match lists differ from the reference", tally.spans, RXL_PATTERNS))
		rxl_chk(&bad, tally.groups == 0, fmt.tprintf("%d of %d matches give Replace other groups than the match had", tally.groups, tally.matches))
		return
	}

	// The matches of `d` as "at+length:group1:group2".
	@(private = "file")
	rxl_groups :: proc(d: ^Document) -> string {
		sub: Subst
		find_subst_begin(&sub, d.search.query, d.search.case_sens)
		defer find_subst_end(&sub)
		sb := strings.builder_make(context.temp_allocator)
		repl := strings.builder_make(context.temp_allocator)
		for g in 1 ..= sub.ngroups {fmt.sbprintf(&repl, ":${{%d}}", g)}
		out := make([dynamic]u8, context.temp_allocator)
		for m, i in find_matches_all(d) {
			clear(&out)
			find_subst_one(&sub, &d.pt, m, find_matches_all(d, lens = true)[i], repl.buf[:], &out)
			fmt.sbprintf(&sb, "%s%d+%d%s", "" if i == 0 else " ", m, find_matches_all(d, lens = true)[i], string(out[:]))
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	Rxl_Row :: struct {
		pattern, text, want: string,
		ignore_case:         bool,
	}

	// The expected values are Python's (3.13): re.finditer, with re.ASCII when both the
	// pattern and the text are ASCII and re.IGNORECASE when the row says so (both for
	// [\W]), offsets in
	// UTF-8 bytes. Python refuses [\w-.]; its `-` was escaped there.
	@(private = "file")
	rxl_table_part :: proc() -> (bad: int) {
		rows := []Rxl_Row {
			{`ERROR|WARN`, `ERROR a WARN b ERROR`, `0+5 8+4 15+5`, false},
			{`ERROR.*timeout|WARN`, `ERROR a WARN b WARN c`, `8+4 15+4`, false},
			{`ERROR.*timeout|WARN`, `WARN x ERROR y timeout WARN`, `0+4 7+15 23+4`, false},
			{`(ERROR|R).*$`, `xx ERROR foo`, `3+9:ERROR`, false},
			{`foo|foobar`, `foobar foo`, `0+3 7+3`, false},
			{`foobar|foo`, `foobar foo`, `0+6 7+3`, false},
			{`(a|ab)(c|bcd)(d*)`, `abcd`, `0+4:a:bcd:`, false},
			{`\bfoo`, `foofoo foo`, `0+3 7+3`, false},
			{`\Bfoo`, `foofoo foo`, `3+3`, false},
			{`foo\b`, `foofoo foo`, `3+3 7+3`, false},
			{`\b(\w)(\w)`, `abcd efgh`, `0+2:a:b 5+2:e:f`, false},
			{`\B(\w)(\w)`, `abcd efgh`, `1+2:b:c 6+2:f:g`, false},
			{`\b`, `ab cd`, `0+0 2+0 3+0 5+0`, false},
			{`\B`, `ab cd`, `1+0 4+0`, false},
			{`\bWARN\b`, `WARN WARNING WARN`, `0+4 13+4`, false},
			{`\w+( \w+!)?`, `foo bar baz`, `0+3: 4+3: 8+3:`, false},
			{`\w+( \w+!)?`, `foo bar! baz`, `0+8: bar! 9+3:`, false},
			{`id=\d+(, id=\d+!)?`, `id=12, id=34 id=56`, `0+5: 7+5: 13+5:`, false},
			{`\d(\.\d)?|\.`, `1.a2 3`, `0+1: 1+1: 3+1: 5+1:`, false},
			{`^`, `ab`, `0+0`, false},
			{`$`, `ab`, `2+0`, false},
			{`^$`, `ab`, ``, false},
			{`^a`, `aaa`, `0+1`, false},
			{`a$`, `aaa`, `2+1`, false},
			{`^\s*`, `  ab`, `0+2`, false},
			{`a.*b`, `axbxb a b`, `0+9`, false},
			{`a.*?b`, `axbxb a b`, `0+3 6+3`, false},
			{`<.+>`, `<a><b>`, `0+6`, false},
			{`<.+?>`, `<a><b>`, `0+3 3+3`, false},
			{`<[^>]+>`, `<a><b>`, `0+3 3+3`, false},
			{`".*?"`, `"a" "b" "c`, `0+3 4+3`, false},
			{`(a+)(a*)`, `aaab a`, `0+3:aaa: 5+1:a:`, false},
			{`(a+?)(a*)`, `aaab a`, `0+3:a:aa 5+1:a:`, false},
			{`(a*)b|c`, `aabbc`, `0+3:aa 3+1: 4+1:`, false},
			{`(?:(a)|(b))+`, `abab b`, `0+4:a:b 5+1::b`, false},
			{`\d{1,3}`, `1234 56`, `0+3 3+1 5+2`, false},
			{`\d{1,3}?`, `123`, `0+1 1+1 2+1`, false},
			{`\d{2}`, `12345`, `0+2 2+2`, false},
			{`\d{2}?`, `12345 1`, `0+2 2+2`, false},
			{`\d{2,}`, `1 12 1234`, `2+2 5+4`, false},
			{`\d{2,}?`, `1 12 1234`, `2+2 5+2 7+2`, false},
			{`x{,2}y`, `xxxy`, `1+3`, false},
			{`a{0,2}b`, `aaab b`, `1+3 5+1`, false},
			{`\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}`, `at 192.168.1.100, 10.0.0.255:80`, `3+13 18+10`, false},
			{`(\d{1,2}):(\d{2})`, `9:05 12:30`, `0+4:9:05 5+5:12:30`, false},
			{`color: #fff`, `color: #fff; color: red;`, `0+11`, false},
			{`#12`, `a #12 b`, `2+3`, false},
			{`\.?\b[/-^].`, `.(R9 .[R9`, `2+2 7+2`, false},
			{`a?\bb`, `a-b a b`, `2+1 6+1`, false},
			{`x(?:..+?){0,2}?!`, `xabc!!`, `0+6`, false},
			{`x(?:\d\d+?){0,2}?0`, `x1230450`, `0+8`, false},
			{`(a|ab){1,3}?c`, `abac`, `0+4:a`, false},
			{`(\d\d?){0,2}?-`, `123-4-`, `0+4:3 4+2:4`, false},
			{`(?:ab?){0,3}?b`, `ababab`, `0+6`, false},
			{`(a{2,3}?){2}`, `aaaaa`, `0+4:aa`, false},
			{`[\é]+`, `éa é`, `0+2 4+2`, false},
			{`[^\é]`, `éa`, `2+1`, false},
			{`[\S\éc]+`, `日 é c`, `0+3 4+2 7+1`, false},
			{`[\Sbdfhjln]`, `日 é b`, `0+3 4+2 7+1`, false},
			{`[\é-ё]+`, `аéёz`, `0+6`, false},
			{`[\W]+`, `kiss, sky!`, `4+2 9+1`, true},
			{`[^\W]+`, `kiss, sky!`, `0+4 6+3`, true},
			{`c$`, "abc\r", ``, false},
			{`\r$`, "abc\r", `3+1`, false},
			{`\#12`, `a #12 b`, `2+3`, false},
			{`\\#1`, `a\#1 #1`, `1+3`, false},
			{`#[0-9a-f]{3,6}`, `#fff #a0b1c2 #zz`, `0+4 5+7`, false},
			{`(#)(#)`, `a##b`, `1+2:#:#`, false},
			{`[!-#]`, `!"#$A0`, `0+1 1+1 2+1`, false},
			{`[#a]`, `#a b`, `0+1 1+1`, false},
			{`a b`, `ab a b`, `3+3`, false},
			{`  `, `a   b`, `1+2`, false},
			{"a\tb", "a\tb a b", `0+3`, false},
			{`\[[^]]*\]`, `x[ab][] y]`, `1+4 5+2`, false},
			{`[]a]+`, `a]b]`, `0+2 3+1`, false},
			{`[^]a]`, `a]b`, `2+1`, false},
			{`[\w-.]+@`, `a-b.c_d@x`, `0+8`, false},
			{`[_a-z0-9-.]+`, `A_b-1.c!`, `1+6`, false},
			{`[!-\/]+`, `a+-/0A!`, `1+3 6+1`, false},
			{`[+-\\]`, `+A\]z`, `0+1 1+1 2+1`, false},
			{`[A-\]]+`, `A\]^a`, `0+3`, false},
			{`[\s-]+`, `a - b_c`, `1+3`, false},
			{`[a\-z]+`, `a-z b`, `0+3`, false},
			{`\W|_`, `a_b c`, `1+1 3+1`, false},
			{`[^a]|a`, `ab`, `0+1 1+1`, false},
			{`\D|5`, `154`, `1+1`, false},
			{`[^,]|,`, `a,b`, `0+1 1+1 2+1`, false},
			{`\{"k"`, `a{"k":1}`, `1+4`, false},
			{`{"k"`, `a{"k":1}`, `1+4`, false},
			{`a{x}`, `a{x} aa`, `0+4`, false},
			{`\)|\(`, `f(x)`, `1+1 3+1`, false},
			{`f\(\)`, `f() f`, `0+3`, false},
			{`f()`, `f() f`, `0+1: 4+1:`, false}, // `()` is an empty group in every engine
			{`error|WARN`, `Error warn ERROR`, `0+5 6+4 11+5`, true},
			{`[a-c]+`, `aBCd`, `0+3`, true},
			{`[A-z]+`, `a_B[1`, `0+4`, true},
			{`[!-Z]+`, `ab{c`, `0+2 3+1`, true},
			{`[а-ё]+`, `ПРИвЁт z`, `0+12`, true},
			{`[À-ÿ]+`, `éÉčß×`, `0+4 6+4`, true},
			{`привет`, `ПРИВЕТ привет`, `0+12 13+12`, true},
			{`[^a-c]+`, `xAbY`, `0+1 3+1`, true},
			{`.`, `café na`, `0+1 1+1 2+1 3+2 5+1 6+1 7+1`, false},
			{`[^ -~]+`, `café naïve привет 日本 😀`, `3+2 8+2 13+12 26+6 33+4`, false},
			{`é|本`, `café naïve привет 日本 😀`, `3+2 29+3`, false},
			{`.$`, `café naïve привет 日本 😀`, `33+4`, false},
		}
		fmt.printfln("-- 2b: %d patterns against Python's matches and groups --", len(rows))
		for c in rows {
			d := rxl_open(c.text, c.pattern, !c.ignore_case)
			got := rxl_groups(d)
			refused := find_status_info(d) if search_bad_pattern(d) else ""
			rxl_chk(&bad, got == c.want && refused == "", fmt.tprintf("%s%s over %q: %s (want %s) %s", c.pattern, " (ignore case)" if c.ignore_case else "", c.text, got, c.want, refused))
			rxl_close(d)
		}
		return
	}

	// Where this search is not Python's on purpose. Both lists are written down.
	@(private = "file")
	rxl_differences_part :: proc() -> (bad: int) {
		fmt.println("-- 2c: where the search differs from Python by design --")
		Case :: struct {
			pattern, text, python, ours, why: string,
		}
		AFTER :: "no empty match where a match just ended, as in Go and sed"
		STEP :: "after an empty match the search goes on one character further, as in JavaScript and Go"
		ASCII :: `\w, \d and \b know ASCII letters and digits, as in JavaScript`
		cases := []Case {
			{`x*`, `abxd`, "0+0 1+0 2+1 3+0 4+0", "0+0 1+0 2+1 4+0", AFTER},
			{`.*`, `ab`, "0+2 2+0", "0+2", AFTER},
			{`a|`, `ba`, "0+0 1+1 2+0", "0+0 1+1", AFTER},
			{`|a`, `ab`, "0+0 0+1 1+0 2+0", "0+0 1+0 2+0", STEP},
			{`a*?`, `aa`, "0+0 0+1 1+0 1+1 2+0", "0+0 1+0 2+0", STEP},
			{`\w+`, `café été`, "0+5 6+5", "0+3 8+1", ASCII},
			{`\b`, `é a`, "0+0 2+0 3+0 4+0", "3+0 4+0", ASCII},
			{`\s`, "a\u00a0b\vc d", "1+2 4+1 6+1", "6+1", `\s is the space, \t, \n, \f and \r`},
			{`(a?)*b`, `aab`, "0+3:", "0+3:a", "a group in a repeat that can be empty keeps its last text"},
		}
		for c in cases {
			d := rxl_open(c.text, c.pattern)
			got := rxl_groups(d)
			rxl_chk(&bad, got == c.ours, fmt.tprintf("%s over %q: %s (want %s; Python %s): %s", c.pattern, c.text, got, c.ours, c.python, c.why))
			rxl_close(d)
		}
		return
	}

	// --- 3. whole characters --------------------------------------------------------

	@(private = "file")
	RXL_WORDS :: "café\nnaïve\nпривет\n日本\n😀" // lines at 0, 6, 13, 26, 33

	@(private = "file")
	rxl_chars_part :: proc() -> (bad: int) {
		fmt.println("-- 3: a match is whole characters --")
		Case :: struct {
			src, pattern, want: string,
			ignore_case:        bool,
		}
		cases := []Case {
			{RXL_WORDS, `caf.`, "0+5", false},
			{RXL_WORDS, `.$`, "3+2 11+1 23+2 29+3 33+4", false},
			{RXL_WORDS, `^.`, "0+1 6+1 13+2 26+3 33+4", false},
			{RXL_WORDS, `^.{4}`, "0+5 6+5 13+8", false},
			{RXL_WORDS, `[^a-z]`, "3+2 8+2 13+2 15+2 17+2 19+2 21+2 23+2 26+3 29+3 33+4", false},
			{RXL_WORDS, `\W`, "3+2 8+2 13+2 15+2 17+2 19+2 21+2 23+2 26+3 29+3 33+4", false},
			{RXL_WORDS, `.*`, "0+5 6+6 13+12 26+6 33+4", false},
			{RXL_WORDS, `café`, "0+5", false},
			{RXL_WORDS, `привет`, "13+12", false},
			{RXL_WORDS, `日本`, "26+6", false},
			{RXL_WORDS, `😀`, "33+4", false},
			{RXL_WORDS, `[а-я]+`, "13+12", false},
			{RXL_WORDS, `[éï]`, "3+2 8+2", false},
			{RXL_WORDS, `ПРИВЕТ|CAFÉ`, "0+5 13+12", true},
			{RXL_WORDS, `ПРИВЕТ|CAFÉ`, "", false},
			// Ignoring case, a letter has the forms that the plain search knows (base/fold.odin).
			{"Ș ș S", `ș`, "0+2 3+2", true},
			{"Ș ș S", `Ș`, "0+2 3+2", true},
			{"Ș ș S", `ș`, "3+2", false},
			{"σ ς Σ s", `σ`, "0+2 3+2 6+2", true},
			{"σ ς Σ s", `[ς]`, "0+2 3+2 6+2", true},
			{"σ ς Σ s", `[^σ ]`, "9+1", true},
			{"σ ς Σ s", `[α-σ]`, "0+2 3+2 6+2", true},
			{"𐐀𐐨 Ａａ", `𐐀+ [ａ-ｚ]+`, "0+15", true},
			{"k K \u212a ſ s", `k`, "0+1 2+1 4+3", true},
			{"k K \u212a ſ s", `S`, "8+2 11+1", true},
			{"k K \u212a ſ s", `[\W]+`, "1+1 3+8", true}, // a letter's range takes no other half
			{"k K \u212a ſ s", `\w`, "0+1 2+1 11+1", true},
			// Bytes that are not UTF-8 are one character each.
			{"a\xffb\xc3\n\xe3\x81\xe3\x81\x82", `.`, "0+1 1+1 2+1 3+1 5+1 6+1 7+3", false},
			{"ab\xffc\x80", "\ufffd", "2+1 4+1", false}, // ...and the character they show as finds them
		}
		for c in cases {
			d := rxl_open(c.src, c.pattern, !c.ignore_case)
			got := rxl_spans(d)
			edge := rxl_edges(c.src)
			inside := 0
			for m, i in find_matches_all(d) {if !edge[m] || !edge[m + find_matches_all(d, lens = true)[i]] {inside += 1}}
			rxl_chk(&bad, got == c.want && inside == 0, fmt.tprintf("%s%s: %s (want %s), %d with an edge inside a character", c.pattern, " (ignore case)" if c.ignore_case else "", got, c.want, inside))
			rxl_close(d)
		}
		// Whole word: a byte of a multi-byte character is a word character on
		// either side, whichever of its bytes it is.
		d := rxl_open("éab ab日 ab ïab\nab", `a.`, true, true)
		got := rxl_spans(d)
		rxl_chk(&bad, got == "11+2 19+2", fmt.tprintf("whole word a.: %s (want 11+2 19+2)", got))
		rxl_close(d)
		return
	}

	// A pattern the search cannot take is refused with a reason, and with the place in
	// what the user typed, counted in characters. What used to be read as something else
	// without a word is here too.
	@(private = "file")
	rxl_faults_part :: proc() -> (bad: int) {
		fmt.println("-- 3b: refused patterns, the reason and the place --")
		Case :: struct {
			pattern, want: string,
		}
		cases := []Case {
			{strings.repeat("п", 70_000, context.temp_allocator), "The regex is too large"},
			{strings.concatenate({strings.repeat("(?:", 5000, context.temp_allocator), "a", strings.repeat(")", 5000, context.temp_allocator)}, context.temp_allocator), "Too many groups"},
			{`a)b`, "The ) at 2 closes nothing"},
			{`日#(a))`, "The ) at 6 closes nothing"},
			{`#é#(*a)`, "Unexpected character at 5"},
			{`##|*a`, "Unexpected character at 4"},
			{`\##(?=a)`, "Unexpected character at 5"},
			{`foo\`, "The regex is not complete"},
			{`a|[b`, "The regex is not complete"},
			{`a|(`, "A ( or [ is not closed"},
			{`(a|b`, "A ( or [ is not closed"},
			{`é#\x41`, `\x at 3 is not supported`},
			{`(a)\1`, `\1 at 4 is not supported`},
			{`\u00e9`, `\u at 1 is not supported`},
			{`\pL`, `\p at 1 is not supported`},
			{`[a\b]`, `\b at 3 is not supported`},
			{`#[z-a]`, "The range at 3 is backward"},
			{`a**`, "Nothing to repeat"},
			{`a{2}{3}`, "Nothing to repeat"},
			{`a{0}`, "Nothing to repeat"},
			{"a|[\x00]", "The regex is not valid text"},
			{"a|\xff", "The regex is not valid text"},
			{"a|[\xff]", "The regex is not valid text"},
			{`a{99999999999999999999}`, "The regex is too large"},
			{`((a{9999}){9999}){9999}`, "The regex is too large"},
			{`(a)(a)(a)(a)(a)(a)(a)(a)(a)(a)`, "Too many groups"},
		}
		for c in cases {
			d := rxl_open("a", c.pattern)
			why := find_status_info(d)
			name := c.pattern if len(c.pattern) < 100 else "70,000 Cyrillic letters" if c.pattern[0] != '(' else "5000 groups in each other"
			rxl_chk(&bad, search_bad_pattern(d) && find_total(d) == 0 && why == c.want, fmt.tprintf("%s: %q (want %q)", name, why, c.want))
			rxl_close(d)
		}
		return
	}

	// Patterns that are large and still ordinary: v0.143.0 took them too.
	@(private = "file")
	rxl_large_part :: proc() -> (bad: int) {
		fmt.println("-- 3c: large patterns --")
		list, text := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
		for i in 0 ..< 700 {fmt.sbprintf(&list, "%s%d", "" if i == 0 else "|", 10_000_000 + i * 7919)}
		for i in 0 ..< 700 {fmt.sbprintf(&text, "id %d\n", 10_000_000 + i * 7919 * (1 if i % 2 == 0 else -1))}
		many := strings.repeat("a", 7001, context.temp_allocator)
		Case :: struct {
			name, pattern, src: string,
			n, len:             int,
		}
		for c in ([]Case{{"700 numbers", strings.to_string(list), strings.to_string(text), 350, 8}, {"a{7000}", `a{7000}`, many, 1, 7000}, {"a{0,3000}b", `a{0,3000}b`, strings.concatenate({many, "b"}, context.temp_allocator), 1, 3001}, {"a{16000}", `a{16000}`, many, 0, 0}}) {
			d := rxl_open(c.src, c.pattern)
			n := find_total(d)
			rxl_chk(&bad, !search_bad_pattern(d) && n == c.n && (n == 0 || find_matches_all(d, lens = true)[n - 1] == c.len), fmt.tprintf("%s: %d matches (want %d), the last of %d bytes (want %d) %s", c.name, n, c.n, find_matches_all(d, lens = true)[n - 1] if n > 0 else 0, c.len, find_status_info(d) if search_bad_pattern(d) else ""))
			rxl_close(d)
		}
		return
	}

	// --- 4. Replace -----------------------------------------------------------------

	@(private = "file")
	Rxl_Repl :: struct {
		src, pattern, repl: string,
		all, one:           string, // the buffer after Replace All, after Replace Match
		n:                  int, // replacements by Replace All
		again:              bool, // the new text still matches
	}

	// "ERROR ..." ten times with the match rewritten.
	@(private = "file")
	rxl_ten :: proc(head, tail: string, lines: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 10 {
			if i < lines {fmt.sbprintf(&sb, "%s%d%s\n", head, i, tail)} else {fmt.sbprintf(&sb, "ERROR request %d failed\n", i)}
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	rxl_replace_part :: proc() -> (bad: int) {
		fmt.println("-- 4: Replace All and Replace Match, byte for byte --")
		cases := []Rxl_Repl {
			{RXL_TEN, `ERROR|WARN`, "X", rxl_ten("X request ", " failed", 10), rxl_ten("X request ", " failed", 1), 10, false},
			{RXL_TEN, `E?RROR`, "$&!", rxl_ten("ERROR! request ", " failed", 10), rxl_ten("ERROR! request ", " failed", 1), 10, true},
			{RXL_TEN, `(WARN|ERROR)( .*)`, "[$1]$2", rxl_ten("[ERROR] request ", " failed", 10), rxl_ten("[ERROR] request ", " failed", 1), 10, true},
			{RXL_TEN, `\bERROR\b`, "é", rxl_ten("é request ", " failed", 10), rxl_ten("é request ", " failed", 1), 10, false},
			{RXL_TEN, `.+`, "<$&>", rxl_ten("<ERROR request ", " failed>", 10), rxl_ten("<ERROR request ", " failed>", 1), 10, true},
			{"café", `caf.`, "tea", "tea", "tea", 1, false},
			{"café", `(caf)(.)`, "$2$1", "écaf", "écaf", 1, false},
			{RXL_WORDS, `(.)$`, "<$1>", "caf<é>\nnaïv<e>\nприве<т>\n日<本>\n<😀>", "caf<é>\nnaïve\nпривет\n日本\n😀", 5, true},
			{RXL_WORDS, `^.`, "$&$&", "ccafé\nnnaïve\nппривет\n日日本\n😀😀", "ccafé\nnaïve\nпривет\n日本\n😀", 5, true},
			{RXL_WORDS, `^.{4}`, "#", "#\n#e\n#ет\n日本\n😀", "#\nnaïve\nпривет\n日本\n😀", 3, false},
			{RXL_WORDS, `[^a-z]`, "z", "cafz\nnazve\nzzzzzz\nzz\nz", "cafz\nnaïve\nпривет\n日本\n😀", 11, false},
			{RXL_WORDS, `\W`, "[$&]", "caf[é]\nna[ï]ve\n[п][р][и][в][е][т]\n[日][本]\n[😀]", "caf[é]\nnaïve\nпривет\n日本\n😀", 11, true},
			{RXL_WORDS, `.*`, "[$&]", "[café]\n[naïve]\n[привет]\n[日本]\n[😀]", "[café]\nnaïve\nпривет\n日本\n😀", 5, true},
			{RXL_WORDS, `привет`, "", "café\nnaïve\n\n日本\n😀", "café\nnaïve\n\n日本\n😀", 1, false},
			{RXL_WORDS, `(прив)(ет)`, "$2$1", "café\nnaïve\nетприв\n日本\n😀", "café\nnaïve\nетприв\n日本\n😀", 1, false},
			{"abcd efgh", `\b(\w)(\w)`, "$2$1", "bacd fegh", "bacd efgh", 2, true},
			{"foofoo", `\b(foo)`, "[$1]", "[foo]foo", "[foo]foo", 1, true},
			{"abcd efgh", `\B(\w)(\w)`, "$2$1", "acbd egfh", "acbd efgh", 2, true},
			{"ERROR a WARN b WARN c", `ERROR.*timeout|WARN`, "X", "ERROR a X b X c", "ERROR a X b WARN c", 2, false},
			{"color: #fff;\ncolor: red;", `color: #fff`, "X", "X;\ncolor: red;", "X;\ncolor: red;", 1, false},
			{"192.168.1.100", `(\d{1,3})$`, "<$1>", "192.168.1.<100>", "192.168.1.<100>", 1, true},
			{"1234 56", `\d{1,3}`, "N", "NN N", "N4 56", 3, false},
			{"baaa", `a*`, "X", "XbX", "Xbaaa", 2, true},
			{"ab\n\ncd", `^`, "> ", "> ab\n> \n> cd", "> ab\n\ncd", 3, true},
			{"(WARNING) x\nx", `(ERROR|N).*$`, "<$1>", "(WAR<N>\nx", "(WAR<N>\nx", 1, true},
			// The second match has a character of 2, 3 or 4 bytes before it.
			{"日é😀aпж", `(.)(.)`, "$2$1", "é日a😀жп", "é日😀aпж", 3, true},
			// A lone CR is text: no line starts after it.
			{"x\ra", `(^a)|(a)`, "<$1|$2>", "x\r<|a>", "x\r<|a>", 1, true},
		}
		for c in cases {
			d := rxl_open(c.src, c.pattern, repl = c.repl)
			n, complete := find_replace_all(d)
			got := rxl_text(d)
			find_wait(d)
			left := find_total(d)
			rxl_chk(&bad, n == c.n && complete && got == c.all && utf8.valid_string(got), fmt.tprintf("All   %s -> %s: %d replaced (want %d), %q (want %q)", c.pattern, c.repl, n, c.n, got, c.all))
			if !c.again {
				n2, _ := find_replace_all(d)
				rxl_chk(&bad, left == 0 && n2 == 0 && rxl_text(d) == c.all, fmt.tprintf("All   %s -> %s again: finds %d, replaces %d", c.pattern, c.repl, left, n2))
			}
			rxl_close(d)
			d = rxl_open(c.src, c.pattern, repl = c.repl)
			at := d.find.current
			find_replace_current(d)
			got = rxl_text(d)
			rxl_chk(&bad, at == 0 && got == c.one && utf8.valid_string(got), fmt.tprintf("Match %s -> %s: %q (want %q)", c.pattern, c.repl, got, c.one))
			rxl_close(d)
		}
		return
	}

	// The groups are right whatever character stands before the match: 1 to 4 bytes,
	// or bytes that are not UTF-8.
	@(private = "file")
	rxl_context_part :: proc() -> (bad: int) {
		fmt.println("-- 4b: the groups, with every kind of character before the match --")
		lefts := []string{"", "-", "é", "日", "😀", "\xff", "\x80", "\xc3", "\xe3\x81", "\xf0\x9f\x98", "\x80\x80\x80\x80", "é\x80"}
		for l in lefts {
			for pattern in ([]string{`\b(a)(é)`, `(a)(é)`, `(?:x|(a))(é)`}) {
				src := strings.concatenate({"q\n", l, "aé"}, context.temp_allocator)
				want := strings.concatenate({"q\n", l, "éa"}, context.temp_allocator)
				d := rxl_open(src, pattern, repl = "$2$1")
				n, _ := find_replace_all(d)
				got := rxl_text(d)
				if n != 1 || got != want {rxl_chk(&bad, false, fmt.tprintf("%s after %q: %d replaced, %q (want %q)", pattern, l, n, got, want))}
				rxl_close(d)
			}
		}
		if bad == 0 {rxl_chk(&bad, true, fmt.tprintf("$2$1 after each of %d left neighbors, 3 patterns", len(lefts)))}
		return
	}

	// Replace by a group that holds the whole match keeps the whole text, however long the
	// line is: a re-match that does not find the scan's match must not write empty groups.
	// `groups` is how many matches get their group back; the others stay as they were.
	@(private = "file")
	rxl_keep_part :: proc() -> (bad: int) {
		fmt.println("-- 4b2: no replacement by groups deletes text --")
		filler := strings.repeat("abc ", 40, context.temp_allocator)
		long := strings.repeat("abcdefg ", (SEARCH_BLOCK * 3) / 8, context.temp_allocator)
		Case :: struct {
			name, src, pattern: string,
			n, groups:          int,
		}
		cases := []Case {
			// The first window ends just after the x, 65 bytes past `foo`: ` .*x$` is true
			// there and not in the line.
			{"a line that goes on past the window, (foo)(?: .*x$|)", strings.concatenate({"foo ", filler[:63], "x", filler}, context.temp_allocator), `(foo)(?: .*x$|)`, 1, 1},
			{"one line of 768 KB, (.*)", long, `(.*)`, 1, 1},
			{"one line of 768 KB, (.+)$", long, `(.+)$`, 1, 1},
			{"one line of 768 KB, ^(.)", long, `^(.)`, 1, 1},
			{"one line of 16 KB, (\\w+)(?: .*z$|)", long[:SEARCH_BLOCK / 16], `(\w+)(?: .*z$|)`, 2048, 2048},
		}
		for c in cases {
			d := rxl_open(c.src, c.pattern, repl = "<$1>")
			n, _ := find_replace_all(d)
			text := rxl_text(d)
			got, marks := strings.remove_all(text, "<", context.temp_allocator)
			got, _ = strings.remove_all(got, ">", context.temp_allocator)
			groups := strings.count(text, "<") if marks else 0
			rxl_chk(&bad, n == c.n && groups == c.groups && got == c.src, fmt.tprintf("%s: %d replaced (want %d), %d with their group (want %d), %d bytes of the text kept (want %d)", c.name, n, c.n, groups, c.groups, len(got), len(c.src)))
			rxl_close(d)
		}
		return
	}

	// --- 4c. on disk ----------------------------------------------------------------

	@(private = "file")
	rxl_disk :: proc(p: string) -> string {
		data, err := os.read_entire_file(p, context.temp_allocator)
		return string(data) if err == nil else "<unreadable>"
	}

	@(private = "file")
	rxl_utf16 :: proc(s: string) -> string {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, "\xff\xfe")
		for r in s {
			u: [2]u16
			for k in 0 ..< utf16.encode(u[:], {r}) {
				strings.write_byte(&sb, u8(u[k]))
				strings.write_byte(&sb, u8(u[k] >> 8))
			}
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	rxl_save_part :: proc() -> (bad: int) {
		fmt.println("-- 4c: the replaced text on disk, UTF-8 and UTF-16 --")
		Case :: struct {
			src, pattern, repl, want: string,
		}
		cases := []Case {
			{"café", `caf.`, "tea", "tea"},
			{RXL_WORDS, `^(.)(.)`, "$2$1", "acfé\nanïve\nрпивет\n本日\n😀"},
			{RXL_TEN, `ERROR|WARN`, "é", rxl_ten("é request ", " failed", 10)},
		}
		p := fmt.tprintf("%s\\newtpad-regexlinestest-%d.txt", os.get_env("TEMP", context.temp_allocator), os.get_pid())
		defer plat.file_delete(p)
		for c in cases {
			d := rxl_open(c.src, c.pattern, repl = c.repl)
			find_replace_all(d)
			err := doc_save_err(d, p)
			got := rxl_disk(p)
			rxl_chk(&bad, err == .None && got == c.want, fmt.tprintf("%s -> %s, UTF-8: %v, %q (want %q)", c.pattern, c.repl, err, got, c.want))
			doc_set_encoding(d, .UTF16LE)
			err = doc_save_err(d, p)
			got = rxl_disk(p)
			rxl_chk(&bad, err == .None && got == rxl_utf16(c.want), fmt.tprintf("%s -> %s, UTF-16: %v, %d bytes (want %d)", c.pattern, c.repl, err, len(got), len(rxl_utf16(c.want))))
			rxl_close(d)
		}
		return
	}

	// --- 5. the filter view ---------------------------------------------------------

	@(private = "file")
	rxl_filter_part :: proc() -> (bad: int) {
		fmt.println("-- 5: the filter view lists exactly the matching lines --")
		Case :: struct {
			src, pattern, want: string, // want: line start:number
		}
		MIXED :: "INFO start\nERROR one\nWARN 日本\nINFO café\nERROR\n\nDEBUG x\nWARN y\nERROR z ERROR\n" // 0 11 21 33 44 50 51 59 66
		cases := []Case {
			{RXL_TEN, `ERROR|WARN`, "0:1 23:2 46:3 69:4 92:5 115:6 138:7 161:8 184:9 207:10"},
			{RXL_TEN, `.+`, "0:1 23:2 46:3 69:4 92:5 115:6 138:7 161:8 184:9 207:10"},
			{MIXED, `ERROR|WARN`, "11:2 21:3 44:5 59:8 66:9"},
			{MIXED, `.*(ERROR|WARN).*`, "11:2 21:3 44:5 59:8 66:9"},
			{MIXED, `[^ -~]`, "21:3 33:4"},
			{MIXED, `caf.$`, "33:4"},
		}
		for c in cases {
			d := rxl_open(c.src, c.pattern)
			find_set_filter(d, true)
			got := strings.builder_make(context.temp_allocator)
			for i in 0 ..< filter_row_count(d) {
				row, _ := filter_row_at(d, i)
				fmt.sbprintf(&got, "%s%d:%d", "" if i == 0 else " ", row.line_start, row.line_no)
			}
			rxl_chk(&bad, strings.to_string(got) == c.want, fmt.tprintf("%s: %s (want %s)", c.pattern, strings.to_string(got), c.want))
			rxl_close(d)
		}
		return
	}

	// --- 6. blocks ------------------------------------------------------------------

	@(private = "file")
	rxl_block_part :: proc() -> (bad: int) {
		fmt.println("-- 6: over 256 KB, a match in every line --")
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		starts := make([dynamic]Rxl_Span)
		defer delete(starts)
		for i := 0; strings.builder_len(sb) <= SEARCH_BLOCK * 3; i += 1 {
			at := strings.builder_len(sb)
			fmt.sbprintf(&sb, "ERROR %d größe 日本", i * 7919)
			append(&starts, Rxl_Span{at, strings.builder_len(sb) - at})
			strings.write_string(&sb, "\r\n" if i % 5 == 0 else "\n")
		}
		src := strings.to_string(sb)
		Case :: struct {
			pattern: string,
			n:       int, // -1: the whole line
		}
		for c in ([]Case{{`ERROR|WARN`, 5}, {`\bERROR\b`, 5}, {`.+`, -1}, {`E?RROR.*本$`, -1}}) {
			d := rxl_open(src, c.pattern)
			wrong := 0
			for w, i in starts {
				if at, n, ok := find_match(d, i); !ok || at != w.at || n != (c.n if c.n >= 0 else w.n) {wrong += 1;continue}
				if l, _ := find_line(d, find_line_from(d, w.at)); l.ls != w.at || l.no != i + 1 {wrong += 1} // counted across the hand-over to the worker
			}
			rxl_chk(&bad, find_total(d) == len(starts) && wrong == 0, fmt.tprintf("%s over %d KB: %d matches for %d lines, %d not where the line is, or with another line's number", c.pattern, len(src) >> 10, find_total(d), len(starts), wrong))
			rxl_chk(&bad, find_swept(d) == len(src), fmt.tprintf("%s: %d of %d bytes scanned once", c.pattern, find_swept(d), len(src)))
			rxl_close(d)
		}
		return
	}

	// One line of three reads, in characters of 2 to 4 bytes that the reads cannot all end
	// between: a half would be a one-byte character that is not in the text.
	@(private = "file")
	rxl_long_line_part :: proc() -> (bad: int) {
		fmt.println("-- 6b: one line longer than a read, in characters of 2 to 4 bytes --")
		for ch in ([]string{"é", "日", "😀"}) {
			for pad in ([]string{"", "a", "aa", "aaa"}) {
				sb := strings.builder_make()
				strings.write_string(&sb, pad)
				for strings.builder_len(sb) <= SEARCH_BLOCK * 3 {strings.write_string(&sb, ch)}
				src := strings.to_string(sb)
				d := rxl_open(src, fmt.tprintf("[^a%s]", ch))
				got := rxl_spans(d)
				ok := find_total(d) == 0 && find_swept(d) == len(src)
				if !ok {rxl_chk(&bad, false, fmt.tprintf("%q then %d KB of %s: [^a%s] finds %d (%s), %d of %d bytes scanned once", pad, len(src) >> 10, ch, ch, find_total(d), got, find_swept(d), len(src)))}
				rxl_close(d)
				strings.builder_destroy(&sb)
			}
		}
		if bad == 0 {rxl_chk(&bad, true, "3 characters x 4 alignments: no half character is ever matched")}
		return
	}

	// Lines of `n` bytes at the places where the first paint, a read and a hand-over end.
	// Replace All with a pattern that asks for the line's ends must write at the line's
	// ends and nowhere else. The expected text is made line by line, without a search.
	@(private = "file")
	rxl_cut_part :: proc() -> (bad: int) {
		fmt.println("-- 6c: a line is never cut: ^, $ and whole words at every length --")
		Shape :: struct {
			name:          string,
			before, x, after: int, // lines of `abc def`, the x's of the long line, lines again
			crlf:          bool,
		}
		shapes := []Shape {
			{"20,600 x across the first 64 KB of 305 KB", 5625, 20_600, 30_000, false},
			{"300,000 x and nothing else", 0, 300_000, 0, false},
			{"a line that ends with the first read, CRLF", 0, SEARCH_BLOCK - 1, 5, true},
			{"a line that ends one byte after it, CRLF", 0, SEARCH_BLOCK, 5, true},
			{"a line that ends with the first paint", 0, SEARCH_FIRST_PAINT, 40_000, false},
			{"600,000 x in the middle", 10_000, 600_000, 10_000, true},
		}
		Case :: struct {
			pattern, repl: string,
			lead, mid, tail: string, // what a long line of x becomes: lead, then its x's if mid is empty, then tail
			abc:           string, // what `abc def` becomes
		}
		cases := []Case {
			{`$`, ";", "", "", ";", "abc def;"},
			{`^`, "> ", "> ", "", "", "> abc def"},
			{`.+`, "[$&]", "[", "", "]", "[abc def]"},
			{`x+$`, "Y", "", "Y", "", "abc def"},
			{`^(x)`, "Z$1", "Z", "", "", "abc def"},
			{`(\w+)$`, "<$1>", "<", "", ">", "abc <def>"},
			{`\bdef\b|\bx`, "-$&", "-", "", "", "abc -def"},
		}
		for sh in shapes {
			nl := "\r\n" if sh.crlf else "\n"
			xs := strings.repeat("x", sh.x)
			defer delete(xs)
			build :: proc(sh: Shape, abc, long, nl: string) -> string {
				sb := strings.builder_make()
				for _ in 0 ..< sh.before {strings.write_string(&sb, abc);strings.write_string(&sb, nl)}
				strings.write_string(&sb, long)
				for _ in 0 ..< sh.after {strings.write_string(&sb, nl);strings.write_string(&sb, abc)}
				return strings.to_string(sb)
			}
			src := build(sh, "abc def", xs, nl)
			defer delete(src)
			for c in cases {
				long := strings.concatenate({c.lead, c.mid if c.mid != "" else xs, c.tail})
				defer delete(long)
				want := build(sh, c.abc, long, nl)
				defer delete(want)
				d := rxl_open(src, c.pattern, repl = c.repl)
				n, complete := find_replace_all(d)
				got := rxl_text(d)
				if !complete || got != want {
					k := 0
					for k < min(len(got), len(want)) && got[k] == want[k] {k += 1}
					rxl_chk(&bad, false, fmt.tprintf("%s: %s -> %s: %d replaced (complete %v), %d bytes (want %d), the first other byte at %d", sh.name, c.pattern, c.repl, n, complete, len(got), len(want), k))
				}
				rxl_close(d)
				free_all(context.temp_allocator)
			}
			// Whole word looks at the character after the match, which can be in the next read.
			d := rxl_open(src, `x{100}`, whole_word = true)
			if find_total(d) != 0 {rxl_chk(&bad, false, fmt.tprintf("%s: whole word, a hundred of the x: %d matches (want 0)", sh.name, find_total(d)))}
			rxl_close(d)
		}
		if bad == 0 {rxl_chk(&bad, true, fmt.tprintf("%d shapes x %d patterns, and whole words: every edge is the line's", len(shapes), len(cases)))}
		return
	}

	// The hand-over right after a match: the worker has to know that the match ended there,
	// or the word edge at the same place is one more match.
	@(private = "file")
	rxl_handover_part :: proc() -> (bad: int) {
		fmt.println("-- 6d: a hand-over just after a match --")
		src := strings.concatenate({strings.repeat("a", SEARCH_FIRST_PAINT, context.temp_allocator), strings.repeat(" ", SEARCH_SYNC_MAX, context.temp_allocator), "b\n"}, context.temp_allocator)
		d := rxl_open(src, `a+|\b`)
		defer rxl_close(d)
		want := fmt.tprintf("0+%d %d+0 %d+0", SEARCH_FIRST_PAINT, SEARCH_FIRST_PAINT + SEARCH_SYNC_MAX, SEARCH_FIRST_PAINT + SEARCH_SYNC_MAX + 1)
		rxl_chk(&bad, rxl_spans(d) == want, fmt.tprintf("a+|\\b: %s (want %s)", rxl_spans(d), want))
		// The machine numbers its lists of threads with 32 bits. After four billion
		// characters the numbers come round again.
		pat, _ := pattern_compile(transmute([]u8)string(`(a|b)+c`), true, context.temp_allocator)
		clear(&d.find.query)
		m := machine_make(&pat, &d.pt, 1 << 16, false, context.temp_allocator)
		doc_insert_text(d, transmute([]u8)string("xx abababac"))
		wrong := 0
		for back in 0 ..< u32(14) {
			for &k, i in m.mark {k = u32(i) % 14} // the marks of the first characters
			m.gen = max(u32) - back
			at := d.cursor - 11
			if machine_find(&m, -1, at, max(int)) != .Match || m.best[0] != at + 3 || m.best[1] != at + 11 {wrong += 1}
		}
		rxl_chk(&bad, wrong == 0, fmt.tprintf("the list numbers come round: %d of 14 searches wrong", wrong))
		return
	}

	// --- 7. what it costs ------------------------------------------------------------

	// `x.*#y|,` looks to the end of the line for each comma: the square of the line's
	// length. The calling thread stops after REGEX_WORK, in the middle of the line, and the
	// worker goes on from there. What was found is published at once, and nothing twice.
	@(private = "file")
	rxl_work_part :: proc() -> (bad: int) {
		fmt.println("-- 7: a pattern that costs the square of its line goes to a worker --")
		sb := strings.builder_make(context.temp_allocator)
		for _ in 0 ..< 100 {strings.write_string(&sb, "one, two\n")}
		for _ in 0 ..< 4096 {strings.write_string(&sb, "x,")}
		strings.write_string(&sb, "\nlast, one\n")
		src := strings.to_string(sb)
		d := rxl_open(src, `zz`)
		clear(&d.find.query)
		append(&d.find.query, `x.*#y|,`)
		find_recompute(d)
		first, worker := find_total(d), d.search.th != nil
		rxl_settle(d)
		rxl_chk(&bad, worker && first > 100, fmt.tprintf("the calling thread published %d matches, some of them in the long line, and left the rest to a worker (%v)", first, worker))
		wrong, at := 0, 0
		for i in 0 ..< find_total(d) {
			for at < len(src) && src[at] != ',' {at += 1}
			m, n, _ := find_match(d, i)
			if l, _ := find_line(d, find_line_from(d, at)); m != at || n != 1 || l.no != min(i, 100) + 1 + (1 if i == 4196 else 0) {wrong += 1}
			at += 1
		}
		rxl_chk(&bad, find_total(d) == 4197 && wrong == 0 && find_swept(d) == len(src), fmt.tprintf("%d matches (want 4197), %d wrong, %d of %d bytes scanned once", find_total(d), wrong, find_swept(d), len(src)))
		// The other tabs' count of the same pattern ends too, with the same number.
		started := find_count_start(d, 1, transmute([]u8)string(`x.*#y|,`), true, true, false)
		n := 0
		done := false
		for t1 := time.tick_now(); time.duration_seconds(time.tick_since(t1)) < 20 && !done; {n, done = find_count_read(d)}
		rxl_chk(&bad, started && done && n == 4197, fmt.tprintf("counted for another tab: %d, by a worker (%v)", n, started))
		rxl_close(d)
		return
	}

	// One key press costs at most REGEX_WORK ops, and one step of the machine more,
	// whatever the pattern and the size. findtest times what that is in milliseconds.
	@(private = "file")
	rxl_press_part :: proc() -> (bad: int) {
		fmt.println("-- 7b: the work of one key press has a limit --")
		as := strings.repeat("a", 250_000, context.temp_allocator)
		log := strings.repeat("2026-12-22 INFO api served GET /v1/items/7 status=200, bytes=9 ms\n", 3700, context.temp_allocator)
		Case :: struct {
			name, src, pattern: string,
			worker:             bool,
		}
		cases := []Case {
			{"log", log, `ERROR|WARN`, false},
			{"log", log, `\d+ms`, false},
			{"log", log, `.`, true}, // a match for every character: a few thousand of them are left
			{"log", log, `[^,]{1,300};`, true},
			{"log", log, `.{0,200}timeout Q`, true},
			{"a's", as, `.{0,1500}Q`, true},
			{"a's", as, `((a{1,9}){1,9}){1,9}x`, true},
		}
		for c in cases {
			d := rxl_open(c.src[:100], `zz`)
			rxl_close(d)
			d = rxl_open("", `zz`)
			doc_insert_text(d, transmute([]u8)c.src)
			clear(&d.find.query)
			append(&d.find.query, c.pattern)
			d.search.cost = 0
			find_recompute(d)
			cost, worker := d.search.cost, d.search.th != nil
			pat, _ := pattern_compile(transmute([]u8)c.pattern, true, context.temp_allocator)
			step := 4 * len(pat.ops) // the most one character can take: each op put in, and stepped, for this one and the next
			rxl_chk(&bad, cost > 0 && cost <= REGEX_WORK + step + 5000 && worker == c.worker, fmt.tprintf("%s over %d KB of %s: %d ops on the calling thread (at most %d), a worker for the rest: %v (want %v)", c.pattern, len(c.src) >> 10, c.name, cost, REGEX_WORK, worker, c.worker))
			rxl_close(d) // stops the worker
		}
		return
	}

	// The next key waits for the worker to stop. It looks inside a line too: one search of
	// this line is 5 MB long.
	@(private = "file")
	rxl_cancel_part :: proc() -> (bad: int) {
		fmt.println("-- 7c: a search is canceled inside a line --")
		src := strings.repeat("x,", 5 << 19)
		defer delete(src)
		for pattern in ([]string{`x.*Q|,`, `.{0,1500}Q`, `^.*Q`}) {
			d := rxl_open(src[:10], `zz`)
			doc_insert_text(d, transmute([]u8)src)
			clear(&d.find.query)
			append(&d.find.query, pattern)
			find_recompute(d)
			running := d.search.th != nil
			time.sleep(60 * time.Millisecond) // well inside the first search of the worker
			// What find_invalidate does, but with an end: a join of a worker that does not
			// look at its cancel would hang this mode for the length of the search.
			t0 := time.tick_now()
			intrinsics.atomic_store(&d.search.cancel, true)
			for running && !thread.is_done(d.search.th) && time.duration_seconds(time.tick_since(t0)) < 3 {}
			ms := time.duration_milliseconds(time.tick_since(t0))
			// 50 ms is what the next key may wait. The limit here is for a busy machine;
			// without the check in the machine it is seconds.
			rxl_chk(&bad, running && ms < 200, fmt.tprintf("%s over one line of 5 MB: canceled in %.1f ms (limit 200)", pattern, ms))
			if ms >= 50 {fmt.printfln("  WARN %.1f ms is more than the next key should wait", ms)}
			if ms < 3000 {rxl_close(d)} // else its worker still reads it
		}
		return
	}

	// The groups cost the length of the matches, not of what the pattern looked at to
	// find them: `(cat)[^,]*$` runs to the comma for every match, and fails there.
	@(private = "file")
	rxl_groups_cost_part :: proc() -> (bad: int) {
		fmt.println("-- 7d: what a Replace All with groups costs --")
		src := strings.concatenate({strings.repeat("cat dog ", 1500, context.temp_allocator), ", end"}, context.temp_allocator)
		pattern := `(cat)[^,]*$|(cat)`
		d := rxl_open(src, pattern, repl = "<$1$2>")
		defer rxl_close(d)
		sub: Subst
		find_subst_begin(&sub, transmute([]u8)pattern, true)
		out := make([dynamic]u8, context.temp_allocator)
		for m, i in find_matches_all(d) {find_subst_one(&sub, &d.pt, m, find_matches_all(d, lens = true)[i], d.find.replace[:], &out)}
		work := sub.m.work
		find_subst_end(&sub)
		n, _ := find_replace_all(d)
		want, _ := strings.replace_all(src, "cat", "<cat>", context.temp_allocator)
		rxl_chk(&bad, n == 1500 && rxl_text(d) == want, fmt.tprintf("%s: %d replaced (want 1500), the right text: %v", pattern, n, rxl_text(d) == want))
		rxl_chk(&bad, work <= 40 * n, fmt.tprintf("the groups of %d matches of 3 characters took %d ops (at most %d)", n, work, 40 * n))
		return
	}

	// --- 8. the hand-over --------------------------------------------------------------

	// A document over SEARCH_SYNC_MAX with `cat` at each of `at`.
	@(private = "file")
	rxl_cats :: proc(at: []int, size: int) -> string {
		b := make([]u8, size, context.temp_allocator)
		for &c, i in b {c = '\n' if i % 60 == 59 else '.'}
		for a in at {copy(b[a:], "cat")}
		return string(b)
	}

	@(private = "file")
	rxl_open_plain :: proc(src, query: string, repl := "") -> ^Document {
		d := rxl_open(src, "zz", repl = repl)
		d.find.regex = false
		clear(&d.find.query)
		append(&d.find.query, query)
		return d
	}

	// Plain text, over 256 KB: Replace Match goes on to the next match, which the first
	// pass has not reached, and not back to one above the caret.
	@(private = "file")
	rxl_jump_plain_part :: proc() -> (bad: int) {
		fmt.println("-- 8: Replace Match at the hand-over, plain text --")
		at := []int{0, 59_998, 69_604, 309_610}
		src := rxl_cats(at, 309_616)
		for quick in ([]bool{false, true}) {
			d := rxl_open_plain(src, "cat", "DOG")
			d.cursor, d.anchor = 59_000, 59_000
			find_recompute(d)
			rxl_settle(d)
			first := d.anchor
			find_replace_current(d)
			early := d.anchor // in the frame of the key press
			if !quick {rxl_settle(d)}
			next := d.anchor
			find_replace_current(d) // quick: the worker may have the next match by now or not
			rxl_settle(d)
			text := rxl_text(d)
			head, second := text[0:3], text[at[1]:at[1] + 3]
			rxl_chk(&bad, first == at[1] && early != 0 && next != 0 && head == "cat" && second == "DOG", fmt.tprintf("%s: from %d, then %d, then %d; the first cat is %q, the second %q", "two quick presses" if quick else "two presses", first, early, next, head, second))
			if !quick {rxl_chk(&bad, next == at[2] && text[at[2]:at[2] + 3] == "DOG" && d.anchor == at[3], fmt.tprintf("...the third one is next (%d, want %d), and the last after it (%d, want %d)", next, at[2], d.anchor, at[3]))}
			rxl_close(d)
		}
		return
	}

	// The same in a small file with a pattern that uses up REGEX_WORK.
	@(private = "file")
	rxl_jump_regex_part :: proc() -> (bad: int) {
		fmt.println("-- 8b: Replace Match at the hand-over, a slow pattern in a small file --")
		src := strings.concatenate({"alpha, 1\nbeta, 2\ngamma, 3\n", strings.repeat("x,", 3000, context.temp_allocator), "\nomega, 4"}, context.temp_allocator)
		d := rxl_open(src, `x.*Q|,`, repl = "NEW")
		defer rxl_close(d)
		start := d.find.current
		find_next(d)
		find_next(d)
		third := d.anchor
		find_replace_current(d)
		worker, early := d.search.th != nil, d.anchor
		rxl_settle(d)
		next := d.anchor
		find_replace_current(d)
		rxl_settle(d)
		text := rxl_text(d)
		want := strings.concatenate({"alpha, 1\nbeta, 2\ngammaNEW 3\nxNEW", strings.repeat("x,", 2999, context.temp_allocator), "\nomega, 4"}, context.temp_allocator)
		rxl_chk(&bad, start == 0 && third == 22 && worker && early != 5 && next == 29, fmt.tprintf("from match 3 at %d (want 22): the selection is at %d at once and then at %d (want 29); a worker ran: %v", third, early, next, worker))
		rxl_chk(&bad, text == want, fmt.tprintf("the skipped matches are as they were: %q...", text[:min(len(text), 44)]))
		return
	}

	// Find Next past the last published match waits for the next one. Find Previous before
	// the first one waits for the last of all. A caret that the user moves ends the wait.
	@(private = "file")
	rxl_step_part :: proc() -> (bad: int) {
		fmt.println("-- 8c: Find Next and Find Previous at the hand-over --")
		at := []int{600, 1200, 1800, 7_000_020, 7_900_020}
		src := rxl_cats(at, 8_000_000)
		for regex in ([]bool{false, true}) {
			d := rxl_open_plain(src, "c.t" if regex else "cat")
			defer rxl_close(d)
			d.find.regex = regex
			kind := "regex" if regex else "plain"
			d.cursor, d.anchor = 0, 0
			find_recompute(d)
			seen: [6]int
			for k in 0 ..< 4 {
				seen[k] = d.anchor
				find_next(d)
			}
			at_once := d.anchor
			rxl_settle(d)
			rxl_chk(&bad, seen[0] == at[0] && seen[1] == at[1] && seen[2] == at[2] && at_once != at[0] && d.anchor >= at[3], fmt.tprintf("%s, Find Next: %d %d %d, then %d at once and %d in the end (want %d or the one after)", kind, seen[0], seen[1], seen[2], at_once, d.anchor, at[3]))
			d.cursor, d.anchor = at[4], at[4]
			find_recompute(d)
			rxl_settle(d)
			find_next(d)
			rxl_chk(&bad, d.find.current == 0 && d.anchor == at[0], fmt.tprintf("%s, Find Next from the last match of a finished search: %d (want %d)", kind, d.anchor, at[0]))
			find_recompute(d) // the caret is on the first match
			find_prev(d)
			early := d.anchor
			rxl_settle(d)
			rxl_chk(&bad, (early == at[0] || early == at[4]) && d.anchor == at[4], fmt.tprintf("%s, Find Previous from the first: %d at once, %d in the end (want %d)", kind, early, d.anchor, at[4]))
			// A caret past every match: the first of all, but only when the scan is done.
			d.cursor, d.anchor = 7_950_000, 7_950_000
			find_recompute(d)
			early = d.anchor
			rxl_settle(d)
			rxl_chk(&bad, early == 7_950_000 && d.anchor == at[0], fmt.tprintf("%s, a caret below every match stays (%d) until the search is done, then the first one (%d)", kind, early, d.anchor))
			d.cursor, d.anchor = 7_950_000, 7_950_000
			find_recompute(d)
			d.cursor, d.anchor = 3000, 3000 // a click
			rxl_settle(d)
			rxl_chk(&bad, d.anchor == 3000 && d.cursor == 3000, fmt.tprintf("%s, a click during the wait: the caret stays there (%d)", kind, d.cursor))
			find_next(d)
			rxl_chk(&bad, d.anchor == at[3], fmt.tprintf("%s, ...and Find Next goes on from it: %d (want %d)", kind, d.anchor, at[3]))
		}
		return
	}

	// Stepping in the filter list, from the field: the same rule.
	@(private = "file")
	rxl_filter_step_part :: proc() -> (bad: int) {
		fmt.println("-- 8d: the filter list at the hand-over --")
		at := []int{600, 1200, 7_000_020}
		d := rxl_open_plain(rxl_cats(at, 8_000_000), "cat")
		defer rxl_close(d)
		find_set_filter(d, true)
		find_recompute(d)
		rows := find_line_count(d)
		find_next(d)
		a := d.find.current
		find_next(d)
		b := d.find.current
		find_next(d)
		c := d.find.current // the third is not published yet, or just now
		rxl_settle(d)
		row, _ := filter_row_at(d, 2)
		no := row.line_no
		rxl_chk(&bad, rows == 2 && a == 0 && b == 1 && c != 0 && d.find.current == 2 && no == 7_000_020 / 60 + 1, fmt.tprintf("%d rows at once; the steps go to %d, %d, %d and end at %d (want 2); the third row's line is %d (want %d)", rows, a, b, c, d.find.current, no, 7_000_020 / 60 + 1))
		return
	}

	// Replace All before the scan is done replaces what is found so far and says so. The
	// selection then is the first match that is left, whatever was selected before.
	@(private = "file")
	rxl_replace_prefix_part :: proc() -> (bad: int) {
		fmt.println("-- 8e: Replace All at the hand-over, with a selection in the text --")
		at := []int{600, 1200, 7_000_020, 7_900_020}
		d := rxl_open_plain(rxl_cats(at, 8_000_000), "cat", "DOG")
		defer rxl_close(d)
		d.anchor, d.cursor = 7_500_000, 7_600_000
		find_recompute(d)
		found := find_total(d)
		n, complete := find_replace_all(d)
		rxl_settle(d)
		text := rxl_text(d)
		left := strings.count(text, "cat")
		rxl_chk(&bad, n >= found && found == 2 && (complete || left == 4 - n) && d.anchor == (at[n] if n < 4 else d.anchor), fmt.tprintf("%d of 4 replaced, complete %v, %d left; the selection is on the next one (%d)", n, complete, left, d.anchor))
		n2, complete2 := find_replace_all(d)
		rxl_chk(&bad, complete2 && n + n2 == 4 && strings.count(rxl_text(d), "DOG") == 4 && len(rxl_text(d)) == 8_000_000, fmt.tprintf("...and again: %d more, complete %v", n2, complete2))
		return
	}

	// A count that is not final has a `+`, in a small file too. A search with nothing yet
	// says that it is running, and is not drawn as one that found nothing.
	@(private = "file")
	rxl_status_part :: proc() -> (bad: int) {
		fmt.println("-- 8f: the count says when it is not final --")
		app: App
		d := rxl_open(strings.concatenate({"a, b\n", strings.repeat("x,", 6000, context.temp_allocator)}, context.temp_allocator), "zz")
		defer rxl_close(d)
		clear(&d.find.query)
		append(&d.find.query, `x.*Q|,`)
		find_recompute(d)
		early, _ := find_bar_count(&app, d)
		early = strings.clone(early, context.temp_allocator)
		rxl_settle(d)
		late, _ := find_bar_count(&app, d)
		rxl_chk(&bad, strings.has_prefix(early, "1 of ") && strings.has_suffix(early, "+") && late == "1 of 6,001", fmt.tprintf("a small file, a slow pattern: %q, then %q", early, late))
		clear(&d.find.query)
		append(&d.find.query, `.{0,400}Q`)
		d.find.last_total = 0 // as a new query does (find_query_changed)
		find_recompute(d)
		early2, danger := find_bar_count(&app, d)
		early2 = strings.clone(early2, context.temp_allocator)
		running := !find_settled(d)
		rxl_settle(d)
		late2, danger2 := find_bar_count(&app, d)
		rxl_chk(&bad, running && early2 == "Searching…" && !danger && late2 == "No matches" && danger2, fmt.tprintf("nothing found yet: %q (danger %v), then %q (danger %v)", early2, danger, late2, danger2))
		return
	}

	// Find in All Tabs with a slow pattern: small tabs use workers too, at most
	// FIND_ALL_WORKERS at once, and every count is right in the end.
	@(private = "file")
	rxl_tabs_part :: proc() -> (bad: int) {
		fmt.println("-- 8g: a slow pattern in many small tabs --")
		app: App
		app.settings = settings_default()
		defer app_destroy(&app)
		src := strings.concatenate({"a, b\n", strings.repeat("x,", 6000, context.temp_allocator)}, context.temp_allocator)
		docs: [7]^Document
		for &d in docs {
			d = new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(src), "tab.txt", .UTF8)
			app_add(&app, d)
		}
		app_activate(&app, 0)
		app.find_all = true
		d := app_active(&app)
		d.find.regex, d.find.case_sens = true, true
		find_open(d, false, true)
		append(&d.find.query, `x.*Q|,`)
		find_recompute(d)
		most := 0
		t0 := time.tick_now()
		for time.duration_seconds(time.tick_since(t0)) < 60 {
			find_merge(d)
			find_all_tick(&app)
			busy := 0
			for o in app.docs {if o != nil && o.fcount.s.th != nil {busy += 1}}
			most = max(most, busy)
			if !find_all_running(&app) && find_settled(d) {break}
			time.sleep(time.Millisecond)
		}
		total := find_all_totals(&app)
		tabs := find_text_tabs(&app)
		rxl_chk(&bad, tabs >= 7 && most == FIND_ALL_WORKERS && !total.partial && total.total == 7 * 6001, fmt.tprintf("%d tabs: at most %d workers at once (want %d), %d matches in all (want %d, partial %v)", tabs, most, FIND_ALL_WORKERS, total.total, 7 * 6001, total.partial))
		return
	}

	// --- 9. the guard ---------------------------------------------------------------

	// A file whose rest cannot be read any more: the search ends, says so, and nothing
	// waits for it. The document is edited, so it cannot simply be read again.
	@(private = "file")
	rxl_unread_part :: proc() -> (bad: int) {
		fmt.println("-- a file that cannot be read to its end --")
		saved := doc_source_threshold
		doc_source_threshold = 300 * 1024
		doc_pin_disabled = true
		defer doc_source_threshold, doc_pin_disabled = saved, false
		path := fmt.aprintf("%s\\newtpad-rxl-unread-%d.log", os.get_env("TEMP", context.temp_allocator), os.get_pid())
		defer delete(path)
		defer os.remove(path)
		for regex in ([2]bool{false, true}) {
			for hit in ([2]bool{false, true}) { 	// one match before the place that cannot be read
				body := strings.builder_make()
				defer strings.builder_destroy(&body)
				strings.write_string(&body, "the needle is here\n" if hit else "nothing is here\n")
				for strings.builder_len(body) < 1100 * 1024 {strings.write_string(&body, "2026-12-23 04:12:57 INFO an ordinary line of a log\n")}
				_ = os.write_entire_file(path, body.buf[:])
				d := new(Document)
				ok := doc_open_into(d, path)
				rxl_chk(&bad, ok && d.fsrc != nil, "precondition: read in blocks")
				if !ok {
					free(d)
					continue
				}
				doc_index_start(d)
				for !doc_index_done(d) {time.sleep(time.Millisecond)}
				head := make([]u8, 200 * 1024, context.temp_allocator)
				_ = base.pt_read(&d.pt, 0, head)
				doc_insert_rune(d, 'x')
				// Other bytes: the source goes on reading a file that holds the same ones.
				other, _ := strings.replace_all(string(body.buf[:]), "INFO", "WARN", context.temp_allocator)
				_ = os.write_entire_file(path, transmute([]u8)other)
				time.sleep(300 * time.Millisecond) // the source lets its handle go
				d.find.active, d.find.regex, d.find.case_sens = true, regex, true
				append(&d.find.query, "needle")
				find_recompute(d)
				t0 := time.tick_now()
				for !find_settled(d) && time.tick_since(t0) < 5 * time.Second {
					find_merge(d)
					time.sleep(time.Millisecond)
				}
				ended, refused, text := find_settled(d), search_faulted(d), find_status_info(d)
				app := App{}
				append(&app.docs, d)
				in_front := find_all_totals(&app)
				key := find_query_key(d)
				// A background tab has no block of the old file in memory: refused from the first.
				_ = find_count_start(d, key, d.find.query[:], regex, true, false)
				for t := time.tick_now(); time.tick_since(t) < 5 * time.Second; {
					if _, done := find_count_read(d); done {break}
					time.sleep(time.Millisecond)
				}
				n, counted := find_count_read(d)
				rxl_chk(&bad, in_front.unread && !in_front.partial && counted && n == 0 && find_tab_unread(d, false, key), fmt.tprintf("...and over all tabs: front tab known as unread %v, as still searching %v; as a background tab it ends %v with %d", in_front.unread, in_front.partial, counted, n))
				find_count_stop(d)
				delete(app.docs)
				_, whole := find_replace_all(d)
				want := "1 of 1+" if hit else FIND_UNREADABLE
				rxl_chk(&bad, ended && refused && text == want && !whole, fmt.tprintf("%s, %s: ended %v, refused %v, says %q (want %q), Replace All calls itself complete %v", "regex" if regex else "plain", "one match before" if hit else "no match before", ended, refused, text, want, whole))
				doc_close(d)
				free(d)
			}
		}
		return
	}

	@(private = "file")
	rxl_guard_part :: proc() -> (bad: int) {
		fmt.println("-- 9: a match with an edge inside a character is not published --")
		Case :: struct {
			src, pattern: string,
			skew:         [2]int, // moves the engine's start and end
			want:         string,
		}
		cases := []Case {
			{"café x", `caf.`, {0, -1}, ""},
			{"café x", `é x`, {1, 0}, ""},
			{"日本", `^.`, {0, -1}, ""},
			{"日本", `^.`, {0, -2}, ""},
			{"日本", `本`, {1, 0}, ""},
			{"日本", `本`, {2, 0}, ""},
			{"a😀", `😀`, {1, 0}, ""},
			{"a😀", `😀`, {3, 0}, ""},
			{"a😀", `a.`, {0, -1}, ""},
			// An edge between two characters is a match, and so is one between two
			// bytes that are not UTF-8.
			{"café x", `caf.`, {0, 0}, "0+5"},
			{"café x", `caf.`, {0, -2}, "0+3"},
			{"\xe3\x81x", `..`, {0, -1}, "0+1"},
			{"\xe3\x81x", `..`, {1, 0}, "1+1"},
		}
		defer regex_edge_skew = {}
		for c in cases {
			regex_edge_skew = c.skew
			d := rxl_open(c.src, c.pattern, repl = "X")
			got := rxl_spans(d)
			n, _ := find_replace_all(d)
			text := rxl_text(d)
			rxl_chk(&bad, got == c.want && (c.want != "" || n == 0 && text == c.src), fmt.tprintf("%s over %q, edges moved by %v: %q (want %q), %d replaced", c.pattern, c.src, c.skew, got, c.want, n))
			rxl_close(d)
		}
		return
	}
}
