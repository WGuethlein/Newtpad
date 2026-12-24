#+build-project-name !product
// Layer: program -- `findstoretest`: the owner of a search's results (find_store.odin).
//
//   1. What the store answers is what a plain walk of the text finds, for texts and
//      patterns that fill its pieces in every way, with the matches written down and with
//      every piece searched again.
//   2. A log with more matches than the old limit: every line is in the filter, the newest one
//      last, the counts are right, a line that is added comes at the end, and the memory
//      stays below a hundredth of the text.
//   3. The main thread reads while the worker writes.
//   4. A text that was edited gives no answer that is not true any more.
//
// `findstoreperf [MB]` prints what it costs.
package main

import "base:intrinsics"
import "core:fmt"
import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	st_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	st_open :: proc(src, query: string, regex := false, case_sens := true, word := false) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
		d.find.regex, d.find.case_sens, d.find.whole_word = regex, case_sens, word
		append(&d.find.query, query)
		find_open(d, false, true)
		find_wait(d)
		return d
	}

	@(private = "file")
	st_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	// The matches of a literal text, with their lines, by the plainest walk there is.
	@(private = "file")
	st_walk :: proc(src, query: string) -> (at, ls, no: [dynamic]int) {
		line, n := 0, 1
		for i in 0 ..< len(src) {
			if strings.has_prefix(src[i:], query) {
				append(&at, i)
				if len(ls) == 0 || ls[len(ls) - 1] != line {
					append(&ls, line)
					append(&no, n)
				}
			}
			if src[i] == '\n' {line, n = i + 1, n + 1}
		}
		return
	}

	// How many of the pieces are searched again, and how many are more than one reader's
	// question may cost.
	@(private = "file")
	st_pieces :: proc(d: ^Document) -> (again, large: int) {
		for i in 0 ..< d.find.view.np {
			n, span, kept := store_piece_info(d.search.store, i)
			if !kept {again += 1}
			if n > STORE_PIECE_MAX || span >= STORE_SPAN {large += 1}
		}
		return
	}

	// Every reader of the store against lists of all matches and lines. "" when they agree.
	@(private = "file")
	st_against :: proc(d: ^Document, at, lens, ls, no: []int) -> string {
		if find_total(d) != len(at) || find_line_count(d) != len(ls) {return fmt.tprintf("%d matches in %d lines, want %d in %d", find_total(d), find_line_count(d), len(at), len(ls))}
		w: Match_Walk
		defer match_walk_end(&w)
		for want, i in at {
			n := lens[i] if lens != nil else len(d.find.query)
			if m, k, ok := match_walk_next(d, &w); !ok || m != want || k != n {return fmt.tprintf("the walk: match %d is %d+%d (%v), want %d+%d", i, m, k, ok, want, n)}
		}
		if _, _, ok := match_walk_next(d, &w); ok || w.failed {return "the walk does not end after the last match"}
		row := 0
		for want, i in ls {
			l, ok := find_line(d, i)
			if i == 0 {row = min(FILTER_CONTEXT_LINES, no[0] - 1)} else {row += 1 + min(no[i] - no[i - 1] - 1, 2 * FILTER_CONTEXT_LINES + 1)}
			if !ok || l != {want, no[i], row} {return fmt.tprintf("line %d is %v (%v), want %v", i, l, ok, Store_Line{want, no[i], row})}
		}
		for _ in 0 ..< 400 {
			off := rand.int_max(d.pt.length + 2)
			k, j := 0, -1
			for k < len(at) && at[k] < off {k += 1}
			for j + 1 < len(ls) && ls[j + 1] <= off {j += 1}
			if got := find_first_from(d, off); got != k {return fmt.tprintf("the first match from %d on is %d, want %d", off, got, k)}
			if got := find_line_from(d, off); got != j {return fmt.tprintf("the last line up to %d is %d, want %d", off, got, j)}
			if len(at) > 0 {
				i := rand.int_max(len(at))
				if m, _, ok := find_match(d, i); !ok || m != at[i] {return fmt.tprintf("match %d is %d (%v), want %d", i, m, ok, at[i])}
			}
			piece := 0
			_, _ = find_mark_from(d, rand.int_max(off + 1), &piece)
			mark, ok := find_mark_from(d, off, &piece)
			if ok != (k < len(at)) || ok && (mark < off || at[k] - mark >= 1 << 10 && (k == 0 || mark - at[k - 1] >= 1 << 10)) {return fmt.tprintf("the mark from %d on is at %d (%v), want %d", off, mark, ok, at[k] if k < len(at) else -1)}
		}
		return ""
	}

	@(private = "file")
	st_answers :: proc(bad: ^int) {
		fmt.println("-- 1: the answers, with the matches written down and searched again --")
		defer store_keep_text = STORE_KEEP_TEXT
		log := strings.builder_make()
		defer strings.builder_destroy(&log)
		for i in 0 ..< 9000 {
			fmt.sbprintf(&log, "2026-12-23 %s request %d served, aaaa%s\n", "ERROR" if i % 3 == 0 else "INFO", i, " e" if i % 7 == 0 else "")
			if i % 1500 == 1499 {for _ in 0 ..< 3000 {strings.write_string(&log, "plain text without it ")}; strings.write_byte(&log, '\n')}
			if i % 4000 == 3999 {for _ in 0 ..< 200 {strings.write_string(&log, "nothing\n")}}
		}
		one := strings.repeat("cat, dog; ", 60_000)
		defer delete(one)
		empty := strings.repeat("\n", 300_000)
		defer delete(empty)
		every := strings.repeat("a", 400_000)
		defer delete(every)
		Case :: struct {
			name, src, query: string,
		}
		cases := []Case {
			{"a log", strings.to_string(log), "ERROR"},
			{"a log", strings.to_string(log), "e"},
			{"a log", strings.to_string(log), "aa"}, // they overlap
			{"a log", strings.to_string(log), "without"},
			{"a log", strings.to_string(log), "\n"},
			{"a log", strings.to_string(log), "request 8999"},
			{"a log", strings.to_string(log), "not there"},
			{"one line", one, "cat"},
			{"one line", one, " "},
			{"empty lines", empty, "\n"},
			{"a match at every byte", every, "a"},
			{"a match at every byte", every, "aaa"},
		}
		for c in cases {
			at, ls, no := st_walk(c.src, c.query)
			defer {delete(at);delete(ls);delete(no)}
			for keep in ([]int{STORE_KEEP_TEXT, 0}) {
				store_keep_text = keep
				d := st_open(c.src, c.query)
				why := st_against(d, at[:], nil, ls[:], no[:])
				again, large := st_pieces(d)
				if large > 0 {why = fmt.tprintf("%d pieces are too large to be searched again in a frame", large)}
				st_chk(bad, why == "" && (keep > 0) == (again == 0) || why == "" && keep == 0 && len(at) < 2000, fmt.tprintf("%s, %q: %d matches in %d lines, %d of %d pieces are searched again %s", c.name, c.query, len(at), len(ls), again, d.find.view.np, why))
				st_close(d)
			}
		}
		// A regex has no plain walk here (regexlinestest and the random runs hold the scan
		// itself against others): searched again is the same as written down.
		for q in ([]string{`E?RROR|INFO`, `.`, `x*`, `\w+`, `^`, `e$`, `[a-z]+ [a-z]+`, `d.*,`, `.*aaaa`, `(a|b)*c?`}) {
			for c in ([]Case{{"a log", strings.to_string(log), ""}, {"one line", one, ""}}) {
				store_keep_text = STORE_KEEP_TEXT
				d := st_open(c.src, q, regex = true)
				n := find_total(d)
				at, lens, ls, no := find_matches_all(d), find_matches_all(d, lens = true), find_lines_all(d), find_lines_all(d, nos = true)
				st_close(d)
				store_keep_text = 0
				d = st_open(c.src, q, regex = true)
				why := st_against(d, at, lens, ls, no)
				again, large := st_pieces(d)
				if large > 0 {why = fmt.tprintf("%d pieces are too large to be searched again in a frame", large)}
				st_chk(bad, why == "" && n == len(at), fmt.tprintf("%s, %s: %d matches, %d of %d pieces are searched again %s", c.name, q, n, again, d.find.view.np, why))
				st_close(d)
				free_all(context.temp_allocator)
			}
		}
	}

	// What a piece needs to know of the text before it, and of the text's end as it was.
	@(private = "file")
	st_borders :: proc(bad: ^int) {
		fmt.println("-- 1b: whole words at the start of a piece, and a text that has grown since --")
		defer store_keep_text = STORE_KEEP_TEXT
		src := strings.repeat("xcat cat catx cat_ .cat.", 40_000)
		defer delete(src)
		for regex in ([]bool{false, true}) {
			store_keep_text = STORE_KEEP_TEXT
			d := st_open(src, "cat", regex = regex, word = true)
			at := find_matches_all(d)
			n := find_total(d)
			st_close(d)
			store_keep_text = 0
			d = st_open(src, "cat", regex = regex, word = true)
			why := st_against(d, at, nil, {0}, {1})
			st_chk(bad, n == 80_000 && why == "", fmt.tprintf("whole word, regex %v: %d matches (want 80000) %s", regex, n, why))
			// The same piece from its middle: each one starts at a match, behind a word or not.
			st_close(d)
		}
		// "\ncat" as a whole word at the end of the file, and then "s" comes: the old results
		// show until the new search is done, and they are those of the old text.
		store_keep_text = 0
		t: plat.Text
		plat.text_load_faces(&t)
		path := tf_path("store-grown.log")
		defer delete(path)
		body := strings.repeat("row.\ncat.\n", 50_000)
		defer delete(body)
		d := tf_open(path, transmute([]u8)strings.concatenate({body, "end.\ncat"}, context.temp_allocator))
		defer tf_close(d)
		d.find.whole_word = true
		append(&d.find.query, "\ncat")
		find_open(d, false, true)
		find_wait(d)
		n := find_total(d)
		tf_append(path, transmute([]u8)strings.concatenate({"s\n", body}, context.temp_allocator))
		tf_merge(d, &t)
		held := d.find.hold.on
		store_slots_drop(d.find.view.st)
		at, _, ok := find_match(d, n - 1)
		if held {st_chk(bad, n == 50_001 && ok && at == len(body) + 4, fmt.tprintf("the last match of the text as it was: %d of %d at %d (%v)", n - 1, n, at, ok))} else {st_chk(bad, false, "precondition: the old results are held")}
		find_wait(d)
		st_chk(bad, find_total(d) == 100_000, fmt.tprintf("...and then the new ones (%d)", find_total(d)))
	}

	@(private = "file")
	st_log :: proc(path: string, lines: int) -> int {
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		for i in 0 ..< lines {fmt.sbprintf(&sb, "2026-12-23 10:00:00.000 %s api request %09d served\n", "ERROR" if i % 2 == 0 else "INFO ", i)}
		d := tf_open(path, sb.buf[:]) // writes it
		n := d.pt.length
		doc_close(d)
		free(d)
		return n
	}

	@(private = "file")
	st_large :: proc(bad: ^int) {
		fmt.println("-- 2: a log with a million matches, and it grows --")
		LINES :: 2_000_000
		path := tf_path("store-large.log")
		defer delete(path)
		st_log(path, LINES)
		t: plat.Text
		plat.text_load_faces(&t)
		d := new(Document)
		ok: bool
		d^, ok = doc_open(path)
		defer tf_close(d)
		d.view_rows, d.view_cols = 40, 100
		doc_index_start(d)
		for t0 := time.tick_now(); (!doc_index_done(d) || doc_hashes_pending(d)) && time.duration_seconds(time.tick_since(t0)) < 60; {time.sleep(time.Millisecond)}
		for regex in ([]bool{false, true}) {
			clear(&d.find.query)
			append(&d.find.query, "ERR.R" if regex else "ERROR")
			d.find.regex = regex
			find_open(d, false, true)
			find_wait(d)
			find_set_filter(d, true)
			n := LINES / 2 + (1 if regex else 0) // the line that the first round added
			lines := find_line_count(d)
			last, lok := filter_row_at(d, filter_row_count(d) - 1)
			long, _ := filter_lines_text(d)
			st_chk(bad, ok && find_total(d) == n && lines == n && !d.find.truncated && lok && last.line_no == (LINES + 1 if regex else LINES - 1), fmt.tprintf("%s: %s matches, the last one in line %d; %s", string(d.find.query[:]), count_text(find_total(d)), last.line_no, long))
			bytes, slots := store_bytes(d.search.store), store_slots_bytes(d.search.store)
			st_chk(bad, bytes < d.pt.length / 100 && slots < 16 << 20, fmt.tprintf("the results take %d KB, %.2f %% of the text (and %d KB for what was read last); four numbers for each match took %d KB", bytes >> 10, 100 * f64(bytes) / f64(d.pt.length), slots >> 10, n * 32 >> 10))
			// Pinned to the end, and the file grows by one line.
			d.filter_top = doc_filter_max_top(d, d.view_rows)
			t0 := time.tick_now()
			tf_append(path, transmute([]u8)string("2026-12-23 11:00:00.000 ERROR the newest line\n"))
			tf_merge(d, &t)
			took := time.duration_milliseconds(time.tick_since(t0))
			held := d.find.hold.on || !find_settled(d)
			last, lok = filter_row_at(d, filter_row_count(d) - 1)
			l := make([]u8, 45, context.temp_allocator)
			base.pt_read(&d.pt, last.line_start, l)
			st_chk(bad, lok && !held && find_total(d) == n + 1 && strings.has_suffix(string(l), "the newest line"), fmt.tprintf("a line that is added is the last one of the list in the same frame (%.1f ms, %d matches, %q)", took, find_total(d), string(l)))
			find_close(d)
		}
		// Every line of it, one at a time, does not cost a piece for each.
		append(&d.find.query, "")
		clear(&d.find.query)
		append(&d.find.query, "newest")
		d.find.regex = false
		find_open(d, false, true)
		find_wait(d)
		reloads, at_once := doc_reload_count, 0
		for _ in 0 ..< 300 {
			before := find_total(d)
			tf_append(path, transmute([]u8)string("another newest line\nand one without it\n"))
			tf_merge(d, &t)
			if find_total(d) == before + 1 && !d.find.hold.on {at_once += 1}
		}
		find_wait(d)
		st_chk(bad, doc_reload_count == reloads && at_once == 300 && find_total(d) == 302 && d.find.view.np < 12 && store_bytes(d.search.store) < 64 << 10, fmt.tprintf("300 matches added one at a time, %d of them there in the same frame (%d reloads): %d matches in %d pieces, %d KB", at_once, doc_reload_count - reloads, find_total(d), d.find.view.np, store_bytes(d.search.store) >> 10))
	}

	@(private = "file")
	st_threads :: proc(bad: ^int) {
		fmt.println("-- 3: read while the worker writes --")
		N :: 3_000_000
		src := strings.repeat("row ERROR\n", N)
		defer delete(src)
		wrong, reads, merges := 0, 0, 0
		in_row := [3]int{1, 2, 4}
		for q in ([]string{"ERROR", "R", "ERR"}) {
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
			d.find.case_sens = true
			append(&d.find.query, q)
			find_open(d, false, true)
			per := 3 if q == "R" else 1
			for !find_settled(d) {
				find_merge(d)
				merges += 1
				n := find_total(d)
				if n == 0 {continue}
				for _ in 0 ..< 50 {
					i := rand.int_max(n)
					at, _, ok := find_match(d, i)
					want := i / per * 10 + 4 + in_row[i % 3] if per == 3 else i * 10 + 4
					if !ok || at != want {wrong += 1}
					k := rand.int_max(find_line_count(d))
					if l, lok := find_line(d, k); !lok || l.ls != k * 10 || l.no != k + 1 {wrong += 1}
					reads += 2
				}
			}
			if find_total(d) != N * per {wrong += 1}
			st_close(d)
		}
		// The count of a tab that is not in front goes to the end too, and keeps no match.
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
		defer st_close(d)
		find_count_start(d, 1, transmute([]u8)string("ERROR"), false, true, false)
		n, done := find_count_read(d)
		for t := time.tick_now(); !done && time.duration_seconds(time.tick_since(t)) < 60; {n, done = find_count_read(d)}
		st_chk(bad, done && n == N && d.fcount.s.store == nil, fmt.tprintf("another tab's count: %s", count_text(n)))
		st_chk(bad, wrong == 0 && merges > 20, fmt.tprintf("%d reads in %d frames while the worker wrote: %d wrong", reads, merges, wrong))
	}

	@(private = "file")
	st_edited :: proc(bad: ^int) {
		fmt.println("-- 4: after an edit, before the search has started again --")
		defer store_keep_text = STORE_KEEP_TEXT
		store_keep_text = 0
		src := strings.repeat("row ERROR\n", 60_000)
		defer delete(src)
		d := st_open(src, "ERROR")
		defer st_close(d)
		_, _, before := find_match(d, 50_000)
		store_slots_drop(d.search.store)
		// A line as long as the others: every match still seems to be where one was.
		d.cursor, d.anchor = 0, 0
		doc_insert_text(d, transmute([]u8)string("a new one\n"))
		_, _, after := find_match(d, 50_000)
		_, row := filter_row_at(d, 50_000)
		find_wait(d)
		at, _, again := find_match(d, 50_000)
		st_chk(bad, before && !after && !row && again && at == 50_001 * 10 + 4, fmt.tprintf("a match is not guessed (%v), and the new search has it (%d)", after, at))
	}

	// The scroll bar of the filtered list: where it is drawn, what a press hits, and that a
	// held thumb does not move the list.
	@(private = "file")
	st_bar :: proc(bad: ^int) {
		fmt.println("-- 5: the list's scroll bar --")
		t: plat.Text
		plat.text_load_faces(&t)
		saved := UI_SCALE
		defer UI_SCALE = saved
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		for i in 0 ..< 300_000 {
			fmt.sbprintf(&sb, "%s %d", "ERROR" if i % 3 > 0 else "INFO", i)
			if i % 10 == 1 {for _ in 0 ..< 30 {strings.write_string(&sb, " words that go on")}}
			strings.write_byte(&sb, '\n')
		}
		W, H :: f32(900), f32(700)
		for wrap in ([]bool{false, true}) {
			for scale in ([]f32{1, 1.5}) {
				UI_SCALE = scale
				d := st_open(strings.to_string(sb), "ERROR")
				defer st_close(d)
				d.wrap = wrap
				find_set_filter(d, true)
				px := f32(int(BASE_PX_96 * scale + 0.5))
				cw := plat.text_char_width(&t, px, .Doc)
				doc_update_top_inset(d)
				d.view_cols = doc_view_cols(W, cw, wrap)
				rows := doc_visible_rows(d, H, line_height(px))
				n := filter_row_count(d)
				bar :: proc(d: ^Document, t: ^plat.Text, W, H: f32, rows: int) -> Vbar {
					g_vbar_editor = vscrollbar_geo(d, W - SCROLLBAR_W, H, 0, t, rows)
					return g_vbar_editor
				}
				held, back, off_bar, worst := 0, 0, 0, 0.0
				for k in 0 ..= 200 {
					filter_scroll_to(d, &t, f32(k) / 200, rows)
					b := bar(d, &t, W, H, rows)
					y := b.thumb_y + b.thumb_h / 2
					x := b.thumb.x + b.thumb.w / 2
					if bar_at(d, &t, W, H, 0.5, cw, x, y) != .V_Editor || b.thumb_y < CHROME_TOP + sx(40) {off_bar += 1}
					top, sub := d.filter_top, d.filter_top_off
					grab := vbar_grab_at(b, y)
					for _ in 0 ..< 3 {vbar_drag_to(d, &t, bar(d, &t, W, H, rows), y, grab, rows)}
					if d.filter_top != top || d.filter_top_off != sub {held += 1}
					worst = max(worst, abs(f64(top) / f64(n) - f64(k) / 200))
					// One pixel down and one up again: at most a pixel's worth of rows away.
					vbar_drag_to(d, &t, bar(d, &t, W, H, rows), y + 1, grab, rows)
					vbar_drag_to(d, &t, bar(d, &t, W, H, rows), y, grab, rows)
					if f32(abs(d.filter_top - top)) > f32(n) / b.track_h {back += 1}
				}
				last, _ := filter_max_top(d, &t, rows)
				end := d.filter_top == last
				b := bar(d, &t, W, H, rows)
				low := b.track_y + b.track_h - (b.thumb_y + b.thumb_h)
				st_chk(bad, b.shown && held == 0 && back == 0 && off_bar == 0 && worst < 0.01 && end && low <= sx(4), fmt.tprintf("wrap %v at %.0f %%: %d rows, %d places: moved while held %d, not back %d, not under the pointer %d, off by %.4f at most; at the end the last rows show (%v, %.0f px below the thumb)", wrap, scale * 100, n, 201, held, back, off_bar, worst, end, low))
				// A list that fits has no bar, and no place that takes a press for one.
				clear(&d.find.query)
				append(&d.find.query, "ERROR 299")
				find_query_changed(d)
				find_wait(d)
				d.find.view.n, d.find.view.lines = 3, 3
				b = bar(d, &t, W, H, rows)
				st_chk(bad, !b.shown && bar_at(d, &t, W, H, 0.5, cw, W - 4, H / 2) == .None, "a list that fits has no bar")
				g_vbar_editor = {}
			}
		}
	}

	// A match that starts above the first row on the screen is marked on the rows it reaches.
	@(private = "file")
	st_above :: proc(bad: ^int) {
		fmt.println("-- 6: a match that starts above the view --")
		t: plat.Text
		plat.text_load_faces(&t)
		saved := UI_SCALE
		defer UI_SCALE = saved
		UI_SCALE = 1
		src := strings.concatenate({"b", strings.repeat("a", 400, context.temp_allocator), " b\nnext\n"}, context.temp_allocator)
		d := st_open(src, "a+", regex = true)
		defer st_close(d)
		d.wrap = true
		doc_update_top_inset(d)
		cw := plat.text_char_width(&t, 16, .Doc)
		d.view_cols = 40
		doc_scroll(d, &t, 3, 5)
		q: [32]plat.Quad
		n := find_match_rects(d, &t, 16, cw, 5, q[:])
		first := range_from(d, {find = true}, d.top)
		st_chk(bad, d.top > 1 && d.top < 400 && first == 0 && n == 5, fmt.tprintf("from byte %d on, inside match %d: %d of 5 rows are marked", d.top, first, n))
	}

	// Replace, one match after the other: the search goes on from the line of the match, and
	// what it has then is what a search from the top has. The filter's rows are there at once.
	@(private = "file")
	st_replace_on :: proc(bad: ^int) {
		fmt.println("-- after Replace the list keeps its rows --")
		sb := strings.builder_make()
		defer strings.builder_destroy(&sb)
		for i := 0; strings.builder_len(sb) < 6 << 20; i += 1 {
			fmt.sbprintf(&sb, "%d %s item n=%d %s\n", i, "ERROR ERROR" if i % 7 == 0 else "WARN" if i % 3 == 0 else "ok", i, strings.repeat("ERROR,", 40, context.temp_allocator) if i % 501 == 0 else "")
		}
		Case :: struct {
			q, with:     string,
			regex, word: bool,
		}
		keep := store_keep_text
		defer store_keep_text = keep
		for c, ci in ([]Case{{"ERROR", "x", false, false}, {"ERROR", "ERROR ERROR", false, true}, {"ERROR", "a\nERROR\n", false, false}, {`ERR(O)R\b`, "$1", true, false}, {"WARN", "", false, false}, {`^\d+ ERROR`, "", true, false}}) {
			store_keep_text = 0 if ci % 2 == 0 else keep // pieces that are searched again, and written ones
			d := st_open(strings.to_string(sb), c.q, c.regex, true, c.word)
			append(&d.find.replace, c.with)
			find_wait(d)
			d.view_rows = 30
			find_set_filter(d, true)
			find_wait(d)
			gone, wrong, slow, first := 0, "", 0, false
			for round in 0 ..< 12 {
				n := find_total(d)
				d.find.current = clamp(n * (round + 1) / 14, 0, n - 1)
				at, _, _ := find_current_match(d)
				ri, _ := filter_row_of(d, at)
				d.filter_top = clamp(ri - 10, 0, filter_row_count(d) - 1)
				before, _ := filter_row_at(d, d.filter_top)
				find_replace_current(d)
				after, ok := filter_row_at(d, d.filter_top)
				if !ok || after.line_start != before.line_start || d.filter_return.pending {gone += 1}
				if !intrinsics.atomic_load(&d.search.done) {slow += 1}
				find_wait(d)
				at_, lens, ls := find_matches_all(d), find_matches_all(d, true), find_lines_all(d)
				nos := find_lines_all(d, true)
				find_recompute(d)
				find_wait(d)
				if !slice.equal(at_, find_matches_all(d)) || !slice.equal(lens, find_matches_all(d, true)) || !slice.equal(ls, find_lines_all(d)) || !slice.equal(nos, find_lines_all(d, true)) {wrong = fmt.tprintf("round %d", round)}
			}
			st_chk(bad, gone == 0 && slow > 0, fmt.tprintf("%q -> %q: the first row is the same at once, 12 times (%d not; %d with the search still running)", c.q, c.with, gone, slow))
			st_chk(bad, wrong == "", fmt.tprintf("...and the matches are those of a search from the top %s", wrong))
			st_close(d)
			free_all(context.temp_allocator)
		}
	}

	// A step, or the first match of a query, that waits while the file grows.
	@(private = "file")
	st_waits :: proc(bad: ^int) {
		fmt.println("-- a file that grows does not end a wait --")
		for step in ([]bool{true, false}) {
			for q in ([]string{"last\n", "last"}) {
				d := st_open("one\ntwo\nlast", q)
				find_wait(d)
				d.cursor, d.anchor = 2, 2
				// As it is while the scan runs: no match yet, and the append came in the middle.
				f := &d.find
				f.aim, f.aim_at, f.aim_reveal, f.jumped = 1 if step else 0, 4, step, step
				f.aim_cursor, f.aim_anchor = 2, 2
				f.tail_owed = true
				base.pt_insert(&d.pt, d.pt.length, transmute([]u8)string("\nlast\n"))
				find_merge(d)
				find_wait(d)
				st_chk(bad, d.anchor == 8 && d.cursor == 8 + len(q) && d.fsel.reveal, fmt.tprintf("%q, %s: the match is selected and shown [%d, %d)", q, "a step" if step else "the first match", d.anchor, d.cursor))
				st_close(d)
			}
		}
	}

	find_store_test :: proc() -> (bad: int) {
		rand.reset(7)
		st_answers(&bad)
		st_borders(&bad)
		st_threads(&bad)
		st_edited(&bad)
		st_replace_on(&bad)
		st_waits(&bad)
		st_bar(&bad)
		st_above(&bad)
		st_large(&bad)
		return
	}

	// --- what it costs ---------------------------------------------------------------------

	find_store_perf :: proc(mb: int) {
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1400, 1100, "findstoreperf") {return}
		defer headless_gpu_destroy(&h)
		g_theme = theme_dark()
		ms :: proc(t: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(t))}
		frame :: proc(h: ^Headless_Gpu, d: ^Document) -> f64 {
			free_all(context.temp_allocator)
			t := time.tick_now()
			fs_frame(h, d, 1400, 1100, 1)
			q: [4096]plat.Quad
			_ = find_match_rects(d, &h.text, 16, plat.text_char_width(&h.text, 16, .Doc), d.view_rows, q[:])
			_, _ = find_mark_rects(d, 0, 16, 0, 1000, q[:])
			return time.duration_milliseconds(time.tick_since(t))
		}
		line :: "2026-12-23 10:00:00.000 %s api-server-%02d request %09d served in 12 ms path=/v1/items\n"
		sb := strings.builder_make(0, mb << 20 + 200)
		n := 0
		for ; len(sb.buf) < mb << 20; n += 1 {fmt.sbprintf(&sb, line, "ERROR" if n % 1000 == 0 else "WARN " if n % 20 == 0 else "INFO ", n % 40, n)}
		d := new(Document)
		doc_from_content_into(d, sb.buf[:], "perf.log", .UTF8)
		fmt.printfln("%d MB, %d lines", mb, n)
		Case :: struct {
			q:     string,
			regex: bool,
		}
		for c in ([]Case{{"ERROR", false}, {"WARN", false}, {"INFO", false}, {"2026", false}, {"e", false}, {"INFO|WARN", true}, {`\d+ served`, true}, {`[A-Za-z]+-[a-z]+`, true}, {`.`, true}}) {
			for keep in ([]int{STORE_KEEP_TEXT, max(int)}) {
				if keep == max(int) && c.q == "." {continue}
				store_keep_text = keep
				clear(&d.find.query)
				append(&d.find.query, c.q)
				d.find.regex, d.find.case_sens = c.regex, true
				d.filter, d.filter_top = false, 0
				t := time.tick_now()
				find_open(d, false, true)
				key := ms(t)
				find_wait(d)
				whole := ms(t)
				st := d.search.store
				again := 0
				for i in 0 ..< st.np {if _, _, kept := store_piece_info(st, i); !kept {again += 1}}
				find_set_filter(d, true)
				rows := filter_row_count(d)
				worst, sum := 0.0, 0.0
				for i in 0 ..< 60 {
					d.filter_top = rand.int_max(max(1, rows - 50))
					f := frame(&h, d)
					worst, sum = max(worst, f), sum + f
				}
				page := sum / 60
				wheel := 0.0
				for i in 0 ..< 60 {
					d.filter_top = min(d.filter_top + 3, max(0, rows - 50))
					wheel = max(wheel, frame(&h, d))
				}
				d.find.show_context = true
				ctx := 0.0
				for i in 0 ..< 60 {
					d.filter_top = rand.int_max(max(1, filter_row_count(d) - 50))
					ctx = max(ctx, frame(&h, d))
				}
				d.find.show_context = false
				q: [4096]plat.Quad
				t = time.tick_now()
				_, _ = find_mark_rects(d, 0, 16, 0, 1000, q[:])
				marks := ms(t)
				t = time.tick_now()
				for i in 0 ..< 1000 {_ = find_first_from(d, rand.int_max(d.pt.length))}
				find1000 := ms(t)
				fmt.printfln("%-18s %-7s key %5.2f  search %6.0f ms  %9d matches %8d lines  %7.1f KB (%.3f%%) + %5d KB read, %d of %d pieces again | frame: jump %.2f (max %.2f)  wheel max %.2f  context max %.2f  ticks %.3f  1000 look-ups %.2f ms", c.q, "written" if keep == max(int) else "", key, whole, find_total(d), rows, f64(store_bytes(st)) / 1024, 100 * f64(store_bytes(st)) / f64(d.pt.length), store_slots_bytes(st) >> 10, again, st.np, page, worst, wheel, ctx, marks, find1000)
				find_close(d)
			}
		}
		store_keep_text = STORE_KEEP_TEXT
		// The editor view, nothing filtered: the frame that every key press draws.
		clear(&d.find.query)
		append(&d.find.query, "ERROR")
		d.find.regex = false
		find_open(d, false, true)
		find_wait(d)
		ed := 0.0
		for i in 0 ..< 60 {
			d.top = 0
			doc_scroll(d, &h.text, i * 7, 50)
			ed = max(ed, frame(&h, d))
		}
		fmt.printfln("the text with Find open: frame max %.2f ms", ed)
		find_close(d)
		for c in ([][3]string{{"ERROR", "FAULT", ""}, {"WARN", "WARNING", ""}, {"INFO", "INFORMATION", ""}, {" (\\d+) served", " served $1", "regex"}}) {
			clear(&d.find.query)
			clear(&d.find.replace)
			append(&d.find.query, c[0])
			append(&d.find.replace, c[1])
			d.find.regex = c[2] != ""
			find_open(d, true, true)
			find_wait(d)
			mem0, _ := plat.process_memory()
			t := time.tick_now()
			r := find_replace_all_ex(d)
			took := ms(t)
			mem1, _ := plat.process_memory()
			find_wait(d)
			nodes := base.pt_piece_count(&d.pt)
			t = time.tick_now()
			d.cursor, d.anchor = 100, 100
			doc_insert_text(d, transmute([]u8)string("x"))
			key := ms(t)
			doc_undo(d)
			t = time.tick_now()
			doc_undo(d)
			fmt.printfln("Replace all %q -> %q: %v, %d replaced in %.0f ms, about %d MB asked for, %d MB taken, %d parts; the next key %.2f ms, undo %.2f ms", c[0], c[1], r.why, r.replaced, took, r.need >> 20, (mem1.private_bytes - mem0.private_bytes) >> 20, nodes, key, ms(t))
			find_close(d)
		}
	}
}
