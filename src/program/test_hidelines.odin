#+build-project-name !product
// Layer: program -- `hidelinestest`: the filter's hidden texts (find_hide.odin).
//
//   1. The list, the counts, the line numbers and the matches against a plain walk of random
//      logs, with any number of hidden texts, with the matches written down and searched
//      again, for a search text, a regex and an empty field.
//   2. A log that grows, also in the middle of a line that then gets a hidden text.
//   3. What the person does: add, the same text twice, correct, remove, all again, Ctrl+Z, the
//      end of the filter and back, F3, Copy, Replace all.
//   4. The bar and the list behind "+7 more".
//
// `hidelinesperf [MB]` prints what 1, 50 and 500 of them cost.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	hl_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// Is `t` in `s`?
	@(private = "file")
	hl_has :: proc(s: string, t: ^base.Fold_Text) -> bool {
		if len(t.chars) == 0 {return true}
		return base.fold_has(t, s)
	}

	// The list as a plain walk of the text gives it.
	Hl_Want :: struct {
		ls, no, at: [dynamic]int,
		lens:       [dynamic]int, // of the matches
		start:      [dynamic]int, // of every line
		hid:        [dynamic]bool, // ...and whether it is a hidden neighbor
		plain:      bool, // nothing is searched for
	}

	@(private = "file")
	hl_walk :: proc(src, query: string, hidden: []string, fold: bool) -> (w: Hl_Want) {
		w.ls = make([dynamic]int, context.temp_allocator)
		w.no = make([dynamic]int, context.temp_allocator)
		w.at = make([dynamic]int, context.temp_allocator)
		w.start = make([dynamic]int, context.temp_allocator)
		w.lens = make([dynamic]int, context.temp_allocator)
		w.hid = make([dynamic]bool, context.temp_allocator)
		w.plain = query == ""
		q, _ := base.fold_text_make(transmute([]u8)query, fold, context.temp_allocator)
		texts := make([]base.Fold_Text, len(hidden), context.temp_allocator)
		for &t, i in texts {t, _ = base.fold_text_make(transmute([]u8)hidden[i], fold, context.temp_allocator)}
		at, no := 0, 1
		for {
			k := strings.index_byte(src[at:], '\n')
			line := src[at:] if k < 0 else src[at:][:k]
			shown := true
			for &t in texts {if hl_has(line, &t) {shown = false;break}}
			append(&w.start, at)
			near := false // ...in as much of it as is read for a neighbor
			for &t in texts {if hl_has(line[:min(len(line), FILTER_CTX_SCAN_CAP)], &t) {near = true;break}}
			append(&w.hid, near)
			if shown {
				n := len(w.at)
				if query == "" {
					append(&w.at, at)
					append(&w.lens, 0)
				} else {
					for i in 0 ..< len(line) {
						m := base.fold_match(&q, transmute([]u8)line[i:])
						if m < 0 {continue}
						append(&w.at, at + i)
						append(&w.lens, m)
					}
				}
				if len(w.at) > n {
					append(&w.ls, at)
					append(&w.no, no)
				}
			}
			if k < 0 {break}
			at += k + 1
			no += 1
		}
		if query == "" && len(w.ls) == 1 && len(src) > 0 && w.ls[0] == len(src) { // only the empty last line is left: nothing
			clear(&w.ls)
			clear(&w.no)
			clear(&w.at)
			clear(&w.lens)
		}
		return
	}

	@(private = "file")
	hl_open :: proc(src, query: string, hidden: []string, regex, fold: bool) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
		d.find.regex, d.find.case_sens = regex, !fold
		append(&d.find.query, query)
		find_set_filter(d, true, restore = false)
		find_open_seeded(d, false, "", false, no_jump = true)
		for t in hidden {hide_put(d, t)}
		find_wait(d)
		return d
	}

	@(private = "file")
	hl_close :: proc(d: ^Document) {
		doc_close(d)
		free(d)
	}

	@(private = "file")
	hl_differs :: proc(d: ^Document, w: Hl_Want) -> string {
		ls, no, at := find_lines_all(d), find_lines_all(d, nos = true), find_matches_all(d)
		if !slice.equal(ls, w.ls[:]) {return fmt.tprintf("%d lines, want %d", len(ls), len(w.ls))}
		if !slice.equal(no, w.no[:]) {return "a line has another number"}
		if !slice.equal(find_matches_all(d, lens = true), w.lens[:]) {return "a match has another length"}
		if !slice.equal(at, w.at[:]) {return fmt.tprintf("%d matches, want %d", len(at), len(w.at))}
		if !find_settled(d) || d.find.truncated || search_faulted(d) {return "the search did not end well"}
		// The row model, with nearby lines: every line with its own number, going up.
		was := d.find.show_context
		d.find.show_context = true
		defer d.find.show_context = was
		rows := hl_near(d, w)
		if n := filter_row_count(d); n != len(rows) {return fmt.tprintf("nearby lines: %d rows, want %d", n, len(rows))}
		for k in 0 ..< min(len(rows), 500) {
			ri := k if len(rows) <= 500 else rand.int_max(len(rows)) // and from any side
			r, ok := filter_row_at(d, ri)
			if want := rows[ri]; !ok || r.kind != want.kind || r.line_no != want.line_no || r.gap != want.gap || r.hidden != want.hidden || r.kind != .Gap && r.line_start != want.line_start {
				return fmt.tprintf("nearby lines: row %d is %v, want %v", ri, r, want)
			}
			if r.kind == .Gap {continue}
			if back, bok := filter_row_of(d, r.line_start); !bok || back != ri {return fmt.tprintf("nearby lines: the start of row %d is in row %d", ri, back)}
		}
		return ""
	}

	// The rows with nearby lines, line by line: a line with a match; one that is not hidden, at
	// most three from it; and one row for the lines between two such groups.
	@(private = "file")
	hl_near :: proc(d: ^Document, w: Hl_Want) -> []Filter_Row {
		out := make([dynamic]Filter_Row, context.temp_allocator)
		if w.plain {
			for ls, i in w.ls {append(&out, Filter_Row{kind = .Match, line_start = ls, line_no = w.no[i]})}
			return out[:]
		}
		n := len(w.start)
		size := proc(d: ^Document, w: Hl_Want, no: int) -> int {return (w.start[no] if no < len(w.start) else d.pt.length + 1) - w.start[no - 1]}
		// Is the line `no` out of reach from the match in line `m`?
		far :: proc(d: ^Document, w: Hl_Want, m, no: int, size: proc(d: ^Document, w: Hl_Want, no: int) -> int) -> bool {
			CAP :: FILTER_CTX_SCAN_CAP
			for x in min(m, no) ..= max(m, no) {
				if m < no && x == no || m > no && x == m {continue}
				if size(d, w, x) - 1 > CAP {return true}
			}
			return false
		}
		for L, i in w.no {
			prev := w.no[i - 1] if i > 0 else -1000
			if i > 0 && L - prev - 1 > 2 * FILTER_CONTEXT_LINES {
				append(&out, Filter_Row{kind = .Gap, gap = .Hidden, line_no = prev + FILTER_CONTEXT_LINES + 1, hidden = L - prev - 1 - 2 * FILTER_CONTEXT_LINES})
			}
			near :: proc(out: ^[dynamic]Filter_Row, w: Hl_Want, no: int, far, long: bool) {
				if far || long && !w.hid[no - 1] {
					append(out, Filter_Row{kind = .Gap, gap = .Unread, line_no = no, hidden = 1})
				} else if !w.hid[no - 1] {
					append(out, Filter_Row{kind = .Context, line_start = w.start[no - 1], line_no = no})
				}
			}
			long := proc(d: ^Document, w: Hl_Want, no: int, size: proc(d: ^Document, w: Hl_Want, no: int) -> int) -> bool {return d.find.view.st.spec.hidden != nil && size(d, w, no) - 1 >= FILTER_CTX_SCAN_CAP}
			for no in max(1, L - FILTER_CONTEXT_LINES, prev + FILTER_CONTEXT_LINES + 1) ..< L {near(&out, w, no, far(d, w, L, no, size), long(d, w, no, size))}
			append(&out, Filter_Row{kind = .Match, line_start = w.ls[i], line_no = L})
			next := w.no[i + 1] if i + 1 < len(w.no) else n + 1
			for no in L + 1 ..= min(L + FILTER_CONTEXT_LINES, next - 1) {
				if i + 1 == len(w.no) && (w.start[no - 1] >= d.pt.length || far(d, w, L, no, size)) {break}
				near(&out, w, no, far(d, w, L, no, size), long(d, w, no, size))
			}
		}
		return out[:]
	}

	@(private = "file")
	HL_WORDS := [?]string{"ERROR", "info", "GET", "/health", "/orders", "200", "500", "cache", "é", "timeout", "a", "ab", "aba", "Bab", " ", "日本", "worker", "É", "привет", "ПРИВЕТ", "Ärger", "ä", HL_KELVIN, "Kelvin", "iſt", "IST"}
	HL_KELVIN :: "\u212Aelvin"
	// A regex knows the two cases of a letter, and not its third form.
	@(private = "file")
	hl_query :: proc(regex: bool) -> string {return HL_WORDS[rand.int_max(len(HL_WORDS) - (4 if regex else 0))]}

	@(private = "file")
	hl_log :: proc(lines: int, long := 0) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< lines {
			for _ in 0 ..< rand.int_max(9) {
				strings.write_string(&sb, HL_WORDS[rand.int_max(len(HL_WORDS))])
				if rand.int_max(2) == 0 {strings.write_byte(&sb, ' ')}
			}
			if long > 0 && rand.int_max(long) == 0 {for _ in 0 ..< rand.int_max(200_000) {strings.write_byte(&sb, 'x')};strings.write_string(&sb, "ab GET")}
			if i < lines - 1 || rand.int_max(2) == 0 {strings.write_string(&sb, "\r\n" if rand.int_max(5) == 0 else "\n")}
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	hl_texts :: proc() -> []string {
		sizes := [8]int{0, 1, 1, 2, 3, 5, 12, 40}
		n := sizes[rand.int_max(8)]
		out := make([dynamic]string, context.temp_allocator)
		for _ in 0 ..< n {
			t := HL_WORDS[rand.int_max(len(HL_WORDS))]
			if rand.int_max(3) == 0 {t = strings.concatenate({t, HL_WORDS[rand.int_max(len(HL_WORDS))]}, context.temp_allocator)}
			if n > 3 && len(t) < 5 {t = fmt.tprintf("%s%d", t, rand.int_max(90))} // many short ones hide everything
			append(&out, t)
		}
		return out[:]
	}

	@(private = "file")
	hl_model :: proc(bad: ^int) {
		fmt.println("-- 1: random logs against a plain walk --")
		defer store_keep_text = STORE_KEEP_TEXT
		wrong, listed, large := 0, 0, 0
		first := ""
		for run in 0 ..< 1200 {
			free_all(context.temp_allocator)
			big := run % 40 == 0
			src := hl_log(rand.int_max(60) if !big else 30_000, 300 if run % 80 == 0 else 0)
			if big {large += 1}
			texts := hl_texts()
			regex, fold := rand.int_max(2) == 0, rand.int_max(2) == 0
			query := "" if rand.int_max(3) == 0 else hl_query(regex)
			if len(texts) == 0 && query == "" {continue}
			w := hl_walk(src, query, texts, fold)
			for keep in ([]int{STORE_KEEP_TEXT, 0}) {
				store_keep_text = keep
				d := hl_open(src, query, texts, regex, fold)
				// A regex publishes no overlapping match, and two of these words overlap themselves.
				why := "" if regex && (query == "aba" || query == "Bab") else hl_differs(d, w)
				listed += find_line_count(d)
				if why != "" {
					wrong += 1
					if first == "" {first = fmt.aprintf(" -- first: run %d, %q (regex %v, fold %v), hidden %v, kept %d, %d bytes %q: %s", run, query, regex, fold, texts, keep, len(src), src if len(src) < 200 else "...", why)}
				}
				hl_close(d)
			}
		}
		hl_chk(bad, wrong == 0 && listed > 100_000 && large > 20, fmt.tprintf("2,400 lists, %d over the size of a worker's text, %s lines: %d differ%s", large, count_text(listed), wrong, first))
	}

	@(private = "file")
	hl_grow :: proc(bad: ^int) {
		fmt.println("-- 2: a log that grows --")
		t: plat.Text
		plat.text_load_faces(&t)
		wrong, absorbed := 0, 0
		first := ""
		for run in 0 ..< 60 {
			free_all(context.temp_allocator)
			whole := hl_log(400 if run % 6 > 0 else 20_000)
			texts := hl_texts()
			query := "" if run % 3 == 0 else hl_query(run % 2 == 0)
			regex := run % 2 == 0 && query != "aba" && query != "Bab"
			if len(texts) == 0 {texts = {"/health"}}
			cut := rand.int_max(len(whole) / 2)
			path := tf_path("hide-grow.log")
			defer delete(path)
			d := tf_open(path, transmute([]u8)strings.clone(whole[:cut], context.temp_allocator))
			d.find.regex = regex
			append(&d.find.query, query)
			find_set_filter(d, true, restore = false)
			find_open_seeded(d, false, "", false, no_jump = true)
			for x in texts {hide_put(d, x)}
			find_wait(d)
			gen := d.filter_gen
			d.find.show_context = true
			for cut < len(whole) {
				n := min(1 + rand.int_max(max(1, len(whole) / 8)), len(whole) - cut)
				tf_append(path, transmute([]u8)whole[cut:][:n])
				cut += n
				tf_merge(d, &t)
				find_wait(d)
				if run % 6 > 0 && first == "" { // the nearby lines at each step: the last line gets longer
					if why := hl_differs(d, hl_walk(string(base.pt_collect(&d.pt, context.temp_allocator)), query, texts, true)); why != "" {
						wrong += 1
						first = fmt.aprintf(" -- first: run %d at %d bytes, %q regex %v, hidden %v: %s", run, cut, query, regex, texts, why)
					}
				}
			}
			if d.filter_gen == gen {absorbed += 1} // extended, not started again
			why := hl_differs(d, hl_walk(string(base.pt_collect(&d.pt, context.temp_allocator)), query, texts, true))
			if d.pt.length != len(whole) {why = "the text is not whole"}
			if why != "" {
				wrong += 1
				if first == "" {first = fmt.aprintf(" -- first: run %d, %q regex %v, hidden %v: %s", run, query, regex, texts, why)}
			}
			tf_close(d)
		}
		// The last line, near a match in a piece of the store that is not searched again.
		{
			path := tf_path("hide-last.log")
			defer delete(path)
			d := tf_open(path, transmute([]u8)strings.concatenate({"hit\n", strings.repeat("x\n", 31_500, context.temp_allocator), "hit\n", strings.repeat("y", 3000, context.temp_allocator), "\ninfo"}, context.temp_allocator))
			append(&d.find.query, "hit")
			find_set_filter(d, true, restore = false)
			find_open_seeded(d, false, "", false, no_jump = true)
			hide_put(d, "health")
			find_wait(d)
			d.find.show_context = true
			n0 := filter_row_count(d)
			tf_append(path, transmute([]u8)string(" health"))
			tf_merge(d, &t)
			find_wait(d)
			n1 := filter_row_count(d)
			hl_chk(bad, n1 == n0 - 1, fmt.tprintf("the last line gets a hidden text: %d rows, then %d", n0, n1))
			tf_close(d)
		}
		hl_chk(bad, wrong == 0 && absorbed > 40, fmt.tprintf("60 logs written in parts that end anywhere, %d of them without a new search: %d differ%s", absorbed, wrong, first))
	}

	@(private = "file")
	hl_person :: proc(bad: ^int) {
		fmt.println("-- 3: what the person does --")
		src := "1 GET /health\n2 GET /orders ERROR\n3 info Cache\n4 ERROR cache\n5 GET /orders\n6 ERROR\n"
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		open :: proc(app: ^App, src: string) -> ^Document {
			d := new(Document)
			doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
			doc_index_start(d)
			for !doc_index_done(d) {time.sleep(10 * time.Microsecond)}
			app_activate(app, app_add(app, d))
			return d
		}
		run :: proc(app: ^App, c: Command_Id, payload := 0) {
			app.menu.ctx_payload = payload
			command_dispatch(c, {}, app, nil, nil, 20)
			find_wait(app_active(app))
		}
		rows :: proc(d: ^Document) -> string {
			sb := strings.builder_make(context.temp_allocator)
			for n in find_lines_all(d, nos = true) {fmt.sbprintf(&sb, "%d", n)}
			return strings.to_string(sb)
		}
		text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

		// From the text, with an old search text in the field: every line but those.
		d := open(&app, src)
		append(&d.find.query, "orders")
		hide_run(&app, d, "/health")
		find_wait(d)
		long, _ := filter_lines_text(d)
		hl_chk(bad, doc_filtering(d) && len(d.find.query) == 0 && rows(d) == "234567" && long == "6 of 7 lines" && filter_banner_text(d) == long, fmt.tprintf("from the text: every line but those (%s, %q)", rows(d), long))
		hl_chk(bad, find_status_info(d) == "" && !find_can_step(d, {}), "with an empty field no match is counted, and there is none to step to")
		hide_run(&app, d, "CACHE")
		find_wait(d)
		hl_chk(bad, rows(d) == "2567", fmt.tprintf("one more: %s", rows(d)))
		app_note(&app, "")
		hide_run(&app, d, "cache")
		hl_chk(bad, len(d.find.hide.texts) == 2 && app.notice == HIDE_HAD_NOTE, fmt.tprintf("the same text again is no new label (%d, %q)", len(d.find.hide.texts), app.notice))
		// Match case makes them two.
		find_toggle_case(d)
		find_wait(d)
		hl_chk(bad, rows(d) == "234567", fmt.tprintf("with Match case CACHE hides nothing here: %s", rows(d)))
		hide_run(&app, d, "cache")
		find_wait(d)
		hl_chk(bad, rows(d) == "23567" && len(d.find.hide.texts) == 3, fmt.tprintf("...and cache is another text: %s", rows(d)))
		find_toggle_case(d)
		run(&app, .Hide_Remove, 2)
		hl_chk(bad, rows(d) == "2567" && len(d.find.hide.texts) == 2, fmt.tprintf("its x: %s", rows(d)))

		run(&app, .Undo)
		back := len(d.find.hide.texts)
		run(&app, .Redo)
		hl_chk(bad, back == 3 && len(d.find.hide.texts) == 2, fmt.tprintf("Ctrl+Z brings a label back after its x, Ctrl+Y takes it away (%d, %d)", back, len(d.find.hide.texts)))

		// A search text beside them, F3, Copy.
		find_give_field_keys(d, 0)
		for r in "ERROR" {find_input_rune(d, r)}
		find_wait(d)
		hl_chk(bad, rows(d) == "26" && find_status_info(d) == "2 matches", fmt.tprintf("with a search text: %s, %q", rows(d), find_status_info(d)))
		run(&app, .Find_Step_Next)
		a := find_status_info(d)
		run(&app, .Find_Step_Next)
		b := find_status_info(d)
		run(&app, .Find_Step_Next)
		hl_chk(bad, a == "1 of 2" && b == "2 of 2" && find_status_info(d) == "1 of 2", fmt.tprintf("F3 goes to the lines that show only: %q, %q, %q", a, b, find_status_info(d)))
		_ = filter_focus_list(d)
		run(&app, .Select_All)
		sel, _, _ := filter_sel_text(d)
		hl_chk(bad, strings.contains(sel, "2 GET /orders ERROR") && strings.contains(sel, "6 ERROR") && !strings.contains(sel, "4 ERROR"), fmt.tprintf("Copy takes the lines that show (%q)", sel))

		// The end of the filter, and back.
		run(&app, .Find_Toggle_Filter)
		hl_chk(bad, !d.filter && find_total(d) == 3, fmt.tprintf("the filter ends: all %d matches are there", find_total(d)))
		run(&app, .Find_Toggle_Filter)
		hl_chk(bad, d.filter && rows(d) == "26" && len(d.find.hide.texts) == 2, fmt.tprintf("Ctrl+L: the list is back with its labels (%s)", rows(d)))

		// Replace all: the shown lines, and it says so. Its undo.
		append(&d.find.replace, "FINE")
		d.find.replace_mode = true
		run(&app, .Find_Replace_All)
		hl_chk(bad, strings.count(text(d), "FINE") == 2 && strings.contains(text(d), "4 ERROR cache") && app.notice == "Replaced 2 matches. " + HIDE_REPLACED, fmt.tprintf("Replace all: %q, and %q", text(d), app.notice))
		run(&app, .Replace_Undo)
		hl_chk(bad, text(d) == src && rows(d) == "26", "...and its Undo brings the text and the list back")

		// Typed: the row, one after the other, and a correction.
		d.find.replace_mode = false
		clear(&d.find.query)
		find_query_changed(d)
		run(&app, .Hide_Clear)
		hl_chk(bad, len(d.find.hide.texts) == 0 && !doc_filtering(d), "all of them again: the whole text")
		run(&app, .Hide_Type)
		type_ :: proc(d: ^Document, s: string) {for r in s {find_input_rune(d, r)}}
		type_(d, "/health")
		run(&app, .Find_Confirm)
		stays := d.find.hide.row && len(d.find.hide.buf) == 0
		type_(d, "orders")
		run(&app, .Find_Confirm)
		hl_chk(bad, stays && rows(d) == "3467" && len(d.find.query) == 0, fmt.tprintf("typed, one after the other: %s", rows(d)))
		run(&app, .Hide_Edit, 1)
		had := string(d.find.hide.buf[:]) == "orders"
		type_(d, "ERROR") // over the selected text
		run(&app, .Find_Confirm)
		hl_chk(bad, had && !d.find.hide.row && rows(d) == "357" && d.find.hide.texts[1] == "ERROR", fmt.tprintf("a label corrected: %s, %v", rows(d), d.find.hide.texts[:]))
		// Letters that are typed in the row are taken back there, the labels after them.
		find_give_field_keys(d, 0)
		run(&app, .Undo)
		one := rows(d)
		run(&app, .Undo)
		two := rows(d)
		run(&app, .Redo)
		hl_chk(bad, one == "3467" && two == "234567" && rows(d) == "3467", fmt.tprintf("Ctrl+Z takes back the correction and the text before it, Ctrl+Y brings one again (%s, %s, %s)", one, two, rows(d)))
		run(&app, .Hide_Edit, 0)
		find_field_select_all(d)
		find_backspace(d)
		run(&app, .Find_Confirm)
		hl_chk(bad, len(d.find.hide.texts) == 1 && rows(d) == "13467", fmt.tprintf("a label that is made empty goes: %s", rows(d)))

		// Everything hidden; a byte that is no character.
		hide_put(d, " ")
		find_wait(d)
		hl_chk(bad, rows(d) == "7" || rows(d) == "", fmt.tprintf("a space hides the rest: %s", rows(d)))
		hl_chk(bad, hide_put(d, "a\xE2\x80") == .Bad && hide_put(d, "") == .Empty && hide_put(d, "a\nb") == .Bad, "half a character, nothing, and two lines are no hidden text")

		// A reload keeps them; the card's end too, and its next Ctrl+L.
		find_close(d)
		command_dispatch(.Filter_Open, {}, &app, nil, nil, 20)
		find_wait(d)
		hl_chk(bad, d.filter && len(d.find.hide.texts) == 2, "Find closed and Ctrl+L: they are there again")

		// The same in a file that ends in a line break.
		g2 := open(&app, "a\nab\nba\n")
		hide_run(&app, g2, "a")
		find_wait(g2)
		few, _ := filter_lines_text(g2)
		hl_chk(bad, find_line_count(g2) == 0 && filter_empty_text(g2) == "All lines are hidden.", fmt.tprintf("...also in a file that ends in a line break: %q, %q", filter_empty_text(g2), few))

		// A match of two lines, the second one hidden: it is no match, and Replace all leaves it.
		m2 := open(&app, "aaa one\nbbb secret\nccc\naaa one\nbbb open\none\n")
		append(&m2.find.query, "one\nbbb")
		find_set_filter(m2, true, restore = false)
		find_open_seeded(m2, true, "", false, no_jump = true)
		hide_put(m2, "secret")
		append(&m2.find.replace, "X")
		find_wait(m2)
		n2 := find_total(m2)
		run(&app, .Find_Replace_All)
		hl_chk(bad, n2 == 1 && text(m2) == "aaa one\nbbb secret\nccc\naaa X open\none\n", fmt.tprintf("a match that goes on into a hidden line is none: %d, %q", n2, text(m2)))
		clear(&m2.find.query)
		append(&m2.find.query, "one\n")
		find_query_changed(m2)
		find_wait(m2)
		run(&app, .Find_Replace_All)
		hl_chk(bad, text(m2) == "aaa one\nbbb secret\nccc\naaa X open\nX", fmt.tprintf("...nor is one that would join a hidden line to it: %q", text(m2)))

		// A neighbor that is too long to be read to its end: its row says so, and never shows it.
		lg := open(&app, strings.concatenate({"one\nhit\n", strings.repeat("x", 100_000, context.temp_allocator), "secret\nend\n"}, context.temp_allocator))
		append(&lg.find.query, "hit")
		find_set_filter(lg, true, restore = false)
		find_open_seeded(lg, false, "", false, no_jump = true)
		hide_put(lg, "secret")
		find_wait(lg)
		lg.find.show_context = true
		r2, _ := filter_row_at(lg, 2)
		hl_chk(bad, r2.kind == .Gap && r2.gap == .Unread && r2.line_no == 3, fmt.tprintf("a neighbor of 100,000 letters: %v", r2))

		// The key of Replace all in the row of a hidden text is Enter there.
		k1 := open(&app, "path a\npath b\n")
		append(&k1.find.query, "path")
		append(&k1.find.replace, "PP")
		find_set_filter(k1, true, restore = false)
		find_open_seeded(k1, true, "", false, no_jump = true)
		find_wait(k1)
		run(&app, .Hide_Type)
		type_(k1, "b")
		command_dispatch(.Find_Replace_All, {key = .Enter, ctrl = true, alt = true}, &app, nil, nil, 20)
		find_wait(k1)
		hl_chk(bad, text(k1) == "path a\npath b\n" && len(k1.find.hide.texts) == 1 && k1.find.hide.texts[0] == "b" && find_total(k1) == 1, fmt.tprintf("Ctrl+Alt+Enter in that row hides the text and replaces nothing: %q, %v", text(k1), k1.find.hide.texts[:]))

		// A place that was saved with other hidden texts is not this list's.
		key := filter_key(k1)
		run(&app, .Hide_Remove, 0)
		hl_chk(bad, filter_key(k1) != key && find_query_key(k1) == find_query_key(k1), "the list has another key without them")

		// The one that is corrected keeps being the same one when one before it goes, and its row
		// goes with it.
		run(&app, .Hide_Clear)
		for x in ([]string{"p", "q", "r"}) {hide_put(k1, x)}
		run(&app, .Hide_Edit, 2)
		run(&app, .Hide_Remove, 0)
		find_field_select_all(k1)
		type_(k1, "s")
		run(&app, .Find_Confirm)
		hl_chk(bad, len(k1.find.hide.texts) == 2 && k1.find.hide.texts[0] == "q" && k1.find.hide.texts[1] == "s", fmt.tprintf("the x of an earlier label, while one is corrected: %v", k1.find.hide.texts[:]))
		run(&app, .Hide_Edit, 1)
		run(&app, .Hide_Remove, 1)
		hl_chk(bad, !k1.find.hide.row && len(k1.find.hide.texts) == 1, "...and the x of that one takes its row away")

		// Nothing left: the list is empty and says so. It is not the whole text again.
		g := open(&app, "a\nab\nba")
		hide_run(&app, g, "a")
		find_wait(g)
		hl_chk(bad, doc_filtering(g) && find_line_count(g) == 0 && filter_empty_text(g) == "All lines are hidden.", fmt.tprintf("all lines hidden: an empty list, %q", filter_empty_text(g)))

		// A read ends in the middle of a line: what it had begun to see is not the next line's.
		aa := strings.concatenate({"b", strings.repeat("a", 61, context.temp_allocator), "\n"}, context.temp_allocator)
		s2 := strings.repeat(aa, 3 * SEARCH_BLOCK / len(aa), context.temp_allocator)
		c := hl_open(s2, "", {"ab"}, false, true)
		hl_chk(bad, find_line_count(c) == strings.count(s2, "\n") + 1, fmt.tprintf("lines that go over the end of a read: %d of %d", find_line_count(c), strings.count(s2, "\n") + 1))
		hl_close(c)

		// The table shows every line: a label there opens no row.
		tb := open(&app, "a,b\n1,2\n")
		hide_run(&app, tb, "1")
		tb.table = true
		run(&app, .Hide_Edit, 0)
		hl_chk(bad, !tb.find.hide.row && app.notice == HIDE_VIEW_NOTE, "over a table a label opens no row to type in, and says why")
		tb.table = false

		// The file is read again: the labels stay.
		path := tf_path("hide-reload.log")
		defer delete(path)
		r := tf_open(path, transmute([]u8)string("one\ntwo\nthree\n"))
		find_set_filter(r, true, restore = false)
		find_open_seeded(r, false, "", false, no_jump = true)
		hide_put(r, "two")
		find_wait(r)
		_ = os.write_entire_file(path, transmute([]u8)string("two 2\nfour\n"))
		doc_reload(r)
		find_wait(r)
		hl_chk(bad, len(r.find.hide.texts) == 1 && find_line_count(r) == 2, fmt.tprintf("the file is read again: %v, %d lines", r.find.hide.texts[:], find_line_count(r)))
		tf_close(r)

		// The place in a long list stays when one is added.
		long_src := strings.builder_make(context.temp_allocator)
		for i in 0 ..< 3000 {fmt.sbprintf(&long_src, "%d %s\n", i, "even" if i % 2 == 0 else "odd")}
		e := open(&app, strings.to_string(long_src))
		hide_run(&app, e, "77")
		find_wait(e)
		e.view_rows = 20
		e.filter_top = 1500
		top, _ := filter_row_at(e, e.filter_top)
		hide_run(&app, e, "odd")
		find_wait(e)
		now, _ := filter_row_at(e, e.filter_top)
		hl_chk(bad, abs(now.line_no - top.line_no) <= 1 && top.line_no > 1400, fmt.tprintf("a text more, and the list stays at its place (line %d, then %d)", top.line_no, now.line_no))
	}

	// All tabs: the hidden texts are the asking tab's own.
	@(private = "file")
	hl_tabs :: proc(bad: ^int) {
		fmt.println("-- 3a: all tabs --")
		for other in ([]bool{false, true}) {
			for mine in ([]bool{true, false}) {
				app: App
				menu_init(&app.menu)
				app.settings = settings_default()
				defer app_destroy(&app)
				docs: [2]^Document
				for &d, i in docs {
					d = new(Document)
					doc_from_content_into(d, transmute([]u8)strings.clone("GET /health\nGET /orders\nGET /health\n"), "", .UTF8)
					doc_index_start(d)
					for !doc_index_done(d) {time.sleep(10 * time.Microsecond)}
					app_activate(&app, app_add(&app, d))
					if i == 1 && !other || i == 0 && !mine {continue}
					append(&d.find.query, "GET")
					find_set_filter(d, true, restore = false)
					find_open_seeded(d, false, "", false, no_jump = true)
					hide_put(d, "health")
					find_wait(d)
				}
				a, b := docs[0], docs[1]
				app_activate(&app, 0)
				if !mine {
					append(&a.find.query, "GET")
					find_open_seeded(a, false, "", false, no_jump = true)
				}
				a.find.replace_mode = true
				append(&a.find.replace, "PUT")
				find_wait(a)
				app.find_all = true
				for find_all_running(&app) {find_all_tick(&app)}
				command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
				v := question_view(&app, question_head(&app))
				want_n := (1 if mine else 3) + 3
				says := HIDE_ASK if mine else HIDE_ASK_OTHER if other else ""
				hl_chk(bad, strings.contains(v.title, fmt.tprintf("%d matches", want_n)) && (strings.contains(v.body, says) if says != "" else !strings.contains(v.body, "idden")), fmt.tprintf("hidden here %v, there %v: %q %q", mine, other, v.title, v.body))
				set := make([dynamic]Replace_Tab, context.temp_allocator)
				for d in docs {append(&set, Replace_Tab{gen = d.gen})}
				replace_all_tabs_run(&app, set[:])
				for d in docs {if d.find.active {find_wait(d)}}
				ta, tb := string(base.pt_collect(&a.pt, context.temp_allocator)), string(base.pt_collect(&b.pt, context.temp_allocator))
				hl_chk(bad, strings.count(ta, "PUT") + strings.count(tb, "PUT") == want_n && strings.count(tb, "PUT") == 3 && strings.contains(app.notice, fmt.tprintf("Replaced %d ", want_n)), fmt.tprintf("...and as many are replaced: %q %q, %q", ta, tb, app.notice))
				hl_chk(bad, strings.contains(app.notice, HIDE_REPLACED) == mine, "...and the notice says that hidden lines here were not changed, only when there are any")
				hl_chk(bad, !b.find.hide.off && (!other || hide_on(b) && find_total(b) == 0), "...and the other tab hides its lines again")
			}
		}
	}

	// Capital and small letters past A to Z, in everything that searches (base/fold.odin).
	@(private = "file")
	hl_letters :: proc(bad: ^int) {
		fmt.println("-- 3c: letters past A to Z --")
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		src := "Übersicht\nÉté été\nПРИВЕТ привет\nk K " + HL_KELVIN + "\nİ ẞ ß ss Ș ș\n"
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(src), "", .UTF8)
		doc_index_start(d)
		for !doc_index_done(d) {time.sleep(10 * time.Microsecond)}
		app_activate(&app, app_add(&app, d))
		text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}
		find :: proc(d: ^Document, q: string) -> int {
			clear(&d.find.query)
			append(&d.find.query, q)
			find_open_seeded(d, true, "", false, no_jump = true)
			find_wait(d)
			return find_total(d)
		}
		for c in ([]struct {
				q: string,
				n: int,
			}{{"é", 4}, {"É", 4}, {"ПРИВЕТ", 2}, {"привет", 2}, {"ü", 1}, {"k", 3}, {"kelvin", 1}, {"\u212A", 3}, {"İ", 1}, {"i", 2}, {"ß", 2}, {"ẞ", 2}, {"ss", 1}, {"Ș", 2}, {"ſs", 1}}) {
			n := find(d, c.q)
			hl_chk(bad, n == c.n, fmt.tprintf("%q is found %d times (want %d)", c.q, n, c.n))
		}
		// Forms of one and of three bytes: each match is replaced as long as it is.
		clear(&d.find.replace)
		append(&d.find.replace, "x")
		_ = find(d, "k")
		r := find_replace_all_ex(d)
		want, _ := strings.replace_all(src, "k K " + HL_KELVIN, "x x xelvin", context.temp_allocator)
		hl_chk(bad, r.replaced == 3 && text(d) == want, fmt.tprintf("Replace all of k: %q", text(d)))
		doc_undo(d)
		hl_chk(bad, text(d) == src, "...and its undo")
		_ = find(d, "ẞ")
		d.find.current = 0
		for _ in 0 ..< 4 {
			replace_next(&app, d)
			find_wait(d)
		}
		hl_chk(bad, strings.contains(text(d), "İ x x ss"), fmt.tprintf("one after the other, of two and of three bytes: %q", text(d)))
		// Whole words look at the bytes beside the match that is there.
		d.find.whole_word = true
		n := find(d, "k")
		hl_chk(bad, n == 2, fmt.tprintf("whole word: k and K, and not the one that begins Kelvin (%d)", n))
		d.find.whole_word = false
		d.find.case_sens = true
		n = find(d, "é")
		hl_chk(bad, n == 3, fmt.tprintf("Match case: only the small ones (%d)", n))
		d.find.case_sens = false

		// A match that is longer than the typed letter, over the end of a read.
		lost := 0
		for back in 0 ..= 3 {
			c := hl_open(strings.concatenate({strings.repeat("x\n", (SEARCH_FIRST_PAINT + 2 * SEARCH_BLOCK - back) / 2, context.temp_allocator), "\n" if back % 2 == 1 else "", "\u212A k\n"}, context.temp_allocator), "k", {}, false, true)
			if find_total(c) != 2 {lost += 1}
			hl_close(c)
		}
		hl_chk(bad, lost == 0, fmt.tprintf("the Kelvin sign over the end of a read is found (%d of 4 lost)", lost))

		// Another tab is counted by the same rule.
		e := new(Document)
		doc_from_content_into(e, transmute([]u8)strings.clone("ÉÉ é\n"), "", .UTF8)
		app_add(&app, e)
		app.find_all = true
		_ = find(d, "é")
		for find_all_running(&app) {find_all_tick(&app)}
		t := find_all_totals(&app)
		hl_chk(bad, t.total == 4 + 3 && t.tabs == 2, fmt.tprintf("all tabs: %d in %d tabs", t.total, t.tabs))
		app.find_all = false

		// The palette, and the column filter's search box.
		palette_open(&app)
		for x in "übers" {palette_input_rune(&app, x)}
		hl_chk(bad, len(app.palette.results) > 0 && !app.palette.results[0].is_cmd, fmt.tprintf("the palette finds the tab Übersicht (%d results)", len(app.palette.results)))
		palette_close(&app)
		for v in ([]string{"École", "ecole", "ÉCOLE", "nothing"}) {base.value_add(&d.table_filter.values, v)}
		app.menu.query_len = copy(app.menu.query[:], "éc")
		shown := 0
		for it in menu_filter_items(&app) {if it.cmd == .Table_Filter_Toggle {shown += 1}}
		app.menu.query_len = 0
		hl_chk(bad, shown == 2, fmt.tprintf("the column filter's box: éc is in %d values (want 2)", shown))
	}

	// The set is made again only when it has to be, and no search reads one that is gone: many
	// changes while a worker runs.
	@(private = "file")
	hl_worker :: proc(bad: ^int) {
		fmt.println("-- 3b: changes while a worker reads --")
		src := strings.repeat("2026-12-23 INFO request served by worker 7\n2026-12-23 ERROR no\n", 60_000)
		defer delete(src)
		d := hl_open(src, "", {"nothing"}, false, true)
		defer hl_close(d)
		for i in 0 ..< 120 {
			switch i % 4 {
			case 0:
				hide_put(d, fmt.tprintf("text %d", i))
			case 1:
				find_toggle_case(d)
			case 2:
				hide_put(d, "INFO")
			case 3:
				hide_remove(d, len(d.find.hide.texts) - 1)
			}
			if i % 7 == 0 {time.sleep(time.Millisecond)}
			find_merge(d)
			_, _ = filter_row_at(d, 0)
		}
		if d.find.case_sens {find_toggle_case(d)}
		hide_put(d, "INFO")
		find_wait(d)
		hl_chk(bad, find_line_count(d) == 60_001 && len(d.find.hide.retired) == 0, fmt.tprintf("after 120 changes: %d lines (want 60001), %d old sets left", find_line_count(d), len(d.find.hide.retired)))
	}

	hide_lines_test :: proc() -> (bad: int) {
		rand.reset(5)
		hl_model(&bad)
		hl_grow(&bad)
		hl_person(&bad)
		hl_tabs(&bad)
		hl_letters(&bad)
		hl_worker(&bad)
		return
	}

	hide_lines_perf :: proc(mb: int) {
		ms :: proc(t: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(t))}
		sb := strings.builder_make(0, mb << 20 + 200)
		n := 0
		for ; len(sb.buf) < mb << 20; n += 1 {fmt.sbprintf(&sb, "2026-12-23 10:00:00.000 %s api-server-%02d request %09d served in 12 ms path=/v1/items\n", "ERROR" if n % 1000 == 0 else "WARN " if n % 20 == 0 else "INFO ", n % 40, n)}
		d := new(Document)
		doc_from_content_into(d, sb.buf[:], "perf.log", .UTF8)
		fmt.printfln("%d MB, %d lines", mb, n)
		for q in ([]string{"", "INFO", "WARN", "ERROR"}) {
			for k in ([]int{0, 1, 5, 50, 500}) {
				if q == "" && k == 0 {continue}
				hide_clear(d)
				clear(&d.find.query)
				append(&d.find.query, q)
				d.find.case_sens = false
				find_set_filter(d, true, restore = false)
				for i in 0 ..< k {append(&d.find.hide.texts, fmt.aprintf("server-%02d request %09d", (i * 7) % 40, i * 977))}
				d.find.hide.stale = true
				t := time.tick_now()
				_, _ = hide_set_ready(d)
				made := ms(t)
				t = time.tick_now()
				find_open_seeded(d, false, "", false, no_jump = true)
				key := ms(t)
				find_wait(d)
				whole := ms(t)
				t = time.tick_now()
				for i in 0 ..< 1000 {_, _ = filter_row_at(d, rand.int_max(max(1, filter_row_count(d))))}
				rows := ms(t)
				size := len(d.find.hide.set.next) * 4 if d.find.hide.set != nil else 0
				fmt.printfln("%-6q %4d hidden: machine %6.2f ms, %6d KB | key %5.2f ms | search %6.0f ms | %9d lines, store %6d KB | 1000 rows anywhere %6.1f ms", q, k, made, size >> 10, key, whole, find_line_count(d), store_bytes(d.search.store) >> 10, rows)
				find_close(d)
			}
		}
	}
}
