#+build-project-name !product
// Layer: program -- `alllisttest`: the lines of all tabs in one list, and the replace in it
// (all_list.odin, all_replace.odin, all_draw.odin).
//
//   1. The rows against a plain walk of random tabs: folded ones, nearby lines, an edit, a tab
//      that is closed. Each row number gives the same tab and line, there and back.
//   2. The replace against the same replace of a string: lines and tabs left out, plain text and
//      a regex with `$1`, both line endings; then Undo, and all that it brings back.
//   3. What must not be replaced: a tab that is not what the picture showed.
//   4. A log that grows, a tab that is closed, and the place that a person reads.
//   5. On, off and back.
//   6. What is drawn is what can be clicked.
//
// `alllistperf [MB] [tabs]` prints the times: 100 tabs, and one large log among them.
// The keys and the mouse are in tools/drive/alllisttest.py.
package main

import "core:fmt"
import "core:math/rand"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	al_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Al :: struct {
		app: App,
		win: plat.Window,
		rc:  Render_Ctx,
	}

	@(private = "file")
	al_begin :: proc(a: ^Al) {
		menu_init(&a.app.menu)
		a.app.settings = settings_default()
		a.win.width, a.win.height = 1280, 800
		a.rc = {app = &a.app, window = &a.win, px = 16, char_w = 9, line_h = 24}
		active_render_ctx = &a.rc
	}

	@(private = "file")
	al_end :: proc(a: ^Al) {
		active_render_ctx = nil
		app_destroy(&a.app)
	}

	@(private = "file")
	al_tab :: proc(a: ^Al, text, name: string) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(text), name, .UTF8)
		d.modified = false
		app_add(&a.app, d)
		return d
	}

	@(private = "file")
	al_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// The part of a frame that the list lives in.
	@(private = "file")
	al_frame :: proc(a: ^Al) {
		d := app_active(&a.app)
		all_list_settle(&a.app)
		find_merge(d)
		find_all_tick(&a.app)
		all_list_frame(&a.app, app_active(&a.app), &a.win)
	}

	@(private = "file")
	al_settle :: proc(a: ^Al) {
		for _ in 0 ..< 20_000 {
			al_frame(a)
			if d := app_active(&a.app); !find_all_running(&a.app) && find_settled(d) && (!d.find.all.on || d.find.all.final) {break}
			time.sleep(200 * time.Microsecond)
		}
		al_frame(a)
	}

	@(private = "file")
	al_open :: proc(a: ^Al, query: string, regex := false) -> ^Document {
		d := app_active(&a.app)
		clear(&d.find.query)
		append(&d.find.query, query)
		d.find.regex = regex
		command_dispatch(.All_Tabs_List, {}, &a.app, nil, nil, 20)
		al_settle(a)
		return d
	}

	@(private = "file")
	al_replace_with :: proc(a: ^Al, repl: string) {
		d := app_active(&a.app)
		clear(&d.find.replace)
		append(&d.find.replace, repl)
		d.find.replace_mode = true
		al_frame(a)
	}

	@(private = "file")
	al_select_line :: proc(a: ^Al, gen: u64, no: int) -> bool {
		doc := app_active(&a.app)
		segs, total := all_segs(&a.app, doc)
		for i in 0 ..< total {
			k, r, head, ok := all_row(doc, segs, i)
			if ok && segs[k].d.gen == gen && (head && no == 0 || !head && r.line_no == no && r.kind == .Match) {
				all_select(&a.app, doc, i)
				return true
			}
		}
		return false
	}

	@(private = "file")
	al_leave_out :: proc(a: ^Al, gen: u64, no: int) -> bool {
		if !al_select_line(a, gen, no) {return false}
		command_dispatch(.List_Leave_Out, {}, &a.app, nil, nil, 20)
		return true
	}

	// --- 1. the rows ------------------------------------------------------------------------------

	Al_Want :: struct {
		gen:  u64,
		no:   int, // 0: a heading; < 0: a row for -no lines that do not show
		near: bool,
	}

	@(private = "file")
	al_model :: proc(a: ^Al, query: string, near: bool) -> []Al_Want {
		out := make([dynamic]Al_Want, context.temp_allocator)
		for d in a.app.docs {
			if d == nil {continue}
			lines := strings.split(al_text(d), "\n", context.temp_allocator)
			hit := make([]bool, len(lines), context.temp_allocator)
			any := false
			for l, i in lines {hit[i] = strings.contains(l, query);any ||= hit[i]}
			if !any {continue}
			append(&out, Al_Want{gen = d.gen})
			if all_tab(&a.app, d).folded {continue}
			gap := 0
			shown := false
			for l, i in lines {
				if i == len(lines) - 1 && l == "" && !hit[i] {break} // nothing is behind the last line break
				close := false
				if near {for k in max(0, i - FILTER_CONTEXT_LINES) ..= min(len(lines) - 1, i + FILTER_CONTEXT_LINES) {close ||= hit[k]}}
				if !hit[i] && !close {
					gap += 1
					continue
				}
				if near && gap > 0 && shown {append(&out, Al_Want{gen = d.gen, no = -gap})}
				gap, shown = 0, true
				append(&out, Al_Want{d.gen, i + 1, !hit[i]})
			}
		}
		return out[:]
	}

	@(private = "file")
	al_same :: proc(a: ^Al, query: string) -> (wrong: string, rows: int) {
		doc := app_active(&a.app)
		want := al_model(a, query, doc.find.show_context)
		segs, total := all_segs(&a.app, doc)
		rows = total
		if total != len(want) {return fmt.tprintf("%d rows, want %d", total, len(want)), total}
		lines, tabs := 0, 0
		for w, i in want {
			k, r, head, ok := all_row(doc, segs, i)
			got := Al_Want{gen = segs[k].d.gen}
			if !head {got = {got.gen, -r.hidden if r.kind == .Gap else r.line_no, r.kind == .Context}}
			if !ok || got != w {return fmt.tprintf("row %d is %v, want %v", i, got, w), total}
			if w.no == 0 {tabs += 1} else if w.no > 0 && !w.near {lines += 1}
			if w.no < 0 {continue}
			all_select(&a.app, doc, i)
			if back, bok := all_place_row(&a.app, doc, segs, a.app.all.at); !bok || back != i {return fmt.tprintf("row %d comes back as %d (%v)", i, back, bok), total}
		}
		any_fold := false
		for t in a.app.all.tabs {any_fold ||= t.folded}
		if s := doc.find.all.sum; !any_fold && (s.lines != lines || s.tabs != tabs) {return fmt.tprintf("the bar says %d in %d, the list has %d in %d", s.lines, s.tabs, lines, tabs), total}
		return "", total
	}

	@(private = "file")
	al_rows :: proc(bad: ^int) {
		fmt.println("-- 1: the rows against a plain walk --")
		words := []string{"cat", "dog", "cat cat", "bird", "", "a cat and more", "nothing here"}
		most, runs := 0, 0
		for round in 0 ..< 160 {
			free_all(context.temp_allocator)
			a: Al
			al_begin(&a)
			defer al_end(&a)
			n := rand.int_max(7) + 1
			for t in 0 ..< n {
				sb := strings.builder_make(context.temp_allocator)
				for i in 0 ..< rand.int_max(60) {
					if i > 0 {strings.write_byte(&sb, '\n')}
					strings.write_string(&sb, words[rand.int_max(len(words))] if rand.int_max(3) == 0 else "x")
				}
				if rand.int_max(2) == 0 {strings.write_byte(&sb, '\n')}
				al_tab(&a, strings.to_string(sb), fmt.tprintf("t%d.txt", t))
			}
			app_activate(&a.app, rand.int_max(n))
			if n == 1 {al_tab(&a, "", "empty.txt")}
			doc := al_open(&a, "cat")
			for step in 0 ..< 8 {
				switch rand.int_max(5) {
				case 0:
					command_dispatch(.Filter_Context_Toggle, {}, &a.app, nil, nil, 20)
				case 1:
					if len(a.app.all.tabs) > 0 {
						t := &a.app.all.tabs[rand.int_max(len(a.app.all.tabs))]
						all_fold(&a.app, doc, t.gen, !t.folded)
					} else {
						for d in a.app.docs {if d != nil {_ = all_tab(&a.app, d)}}
					}
				case 2: // an edit of a tab: from outside, by its undo, by the list
					d := a.app.docs[rand.int_max(len(a.app.docs))]
					if d == nil {break}
					at := rand.int_max(d.pt.length + 1)
					d.cursor, d.anchor = at, at
					doc_insert_text(d, transmute([]u8)string("\ncat\n" if rand.int_max(2) == 0 else "cat"))
				case 3:
					slot := rand.int_max(len(a.app.docs))
					if slot != a.app.active && a.app.docs[slot] != nil && find_text_tabs(&a.app) > 2 {app_close(&a.app, slot)}
				case 4:
				}
				al_settle(&a)
				if !doc.find.all.on {break}
				wrong, rows := al_same(&a, "cat")
				most = max(most, rows)
				runs += 1
				if wrong != "" {
					al_chk(bad, false, fmt.tprintf("round %d step %d: %s", round, step, wrong))
					return
				}
			}
		}
		al_chk(bad, runs > 800 && most > 50, fmt.tprintf("%d lists, up to %d rows, there and back", runs, most))
	}

	// --- 2. the replace -----------------------------------------------------------------------------

	// What the replace of one line gives. `$1` is the letter that the regex takes.
	@(private = "file")
	al_line_replaced :: proc(line: string, regex: bool, repl: string) -> (out: string, n: int) {
		sb := strings.builder_make(context.temp_allocator)
		for i := 0; i < len(line); {
			if strings.has_prefix(line[i:], "cat") && (!regex || i + 3 < len(line) && line[i + 3] >= '0' && line[i + 3] <= '9') {
				n += 1
				if regex {
					fmt.sbprintf(&sb, "%s<%c>", repl[:strings.index(repl, "<")], line[i + 3])
					i += 4
				} else {
					strings.write_string(&sb, repl)
					i += 3
				}
				continue
			}
			strings.write_byte(&sb, line[i])
			i += 1
		}
		return strings.to_string(sb), n
	}

	@(private = "file")
	al_replaces :: proc(bad: ^int) {
		fmt.println("-- 2: the replace against a replace of a string --")
		done, matches, undone := 0, 0, 0
		REPLS := []string{"tiger", "", "cat cat", "ox"}
		LINES := []string{"cat1 and cat2", "a cat", "dog", "", "cat7", "catcat3cat"}
		for round in 0 ..< 250 {
			free_all(context.temp_allocator)
			a: Al
			al_begin(&a)
			defer al_end(&a)
			regex := round % 3 == 2
			eol := "\r\n" if round % 2 == 1 else "\n"
			repl := "tiger<$1>" if regex else REPLS[rand.int_max(4)]
			tabs := rand.int_max(4) + 2
			texts := make([][]string, tabs, context.temp_allocator)
			for t in 0 ..< tabs {
				lines := make([]string, rand.int_max(30) + 1, context.temp_allocator)
				for &l in lines {l = LINES[rand.int_max(6)]}
				texts[t] = lines
				al_tab(&a, strings.join(lines, eol, context.temp_allocator), fmt.tprintf("t%d.txt", t))
			}
			app_activate(&a.app, rand.int_max(tabs))
			doc := al_open(&a, `cat(\d)` if regex else "cat", regex)
			al_replace_with(&a, repl)
			// Leave some out: whole tabs, and lines, and lines of tabs that are out.
			out := make([]map[int]bool, tabs, context.temp_allocator)
			for t in 0 ..< tabs {
				out[t] = make(map[int]bool, 8, context.temp_allocator)
				d := a.app.docs[t]
				if rand.int_max(4) == 0 && al_leave_out(&a, d.gen, 0) {for i in 0 ..< len(texts[t]) {out[t][i] = true}}
				for _ in 0 ..< rand.int_max(5) {
					i := rand.int_max(len(texts[t]))
					if al_leave_out(&a, d.gen, i + 1) {out[t][i] = !out[t][i]}
				}
			}
			want := make([]string, tabs, context.temp_allocator)
			total, in_tabs := 0, 0
			for t in 0 ..< tabs {
				lines := slice.clone(texts[t], context.temp_allocator)
				n := 0
				for &l, i in lines {
					if out[t][i] {continue}
					k: int
					l, k = al_line_replaced(l, regex, repl)
					n += k
				}
				total += n
				in_tabs += 1 if n > 0 else 0
				want[t] = strings.join(lines, eol, context.temp_allocator)
			}
			al_frame(&a)
			s := doc.find.all.sum
			if s.take != total || s.take_tabs != in_tabs {
				al_chk(bad, false, fmt.tprintf("round %d: the button says %d in %d, want %d in %d", round, s.take, s.take_tabs, total, in_tabs))
				return
			}
			carets := make([]int, tabs, context.temp_allocator)
			for t in 0 ..< tabs {carets[t] = doc_caret_line_of(a.app.docs[t])}
			command_dispatch(.Find_Replace_All, {}, &a.app, nil, nil, 20)
			for t in 0 ..< tabs {
				if got := al_text(a.app.docs[t]); got != want[t] {
					al_chk(bad, false, fmt.tprintf("round %d, tab %d: %q, want %q", round, t, got, want[t]))
					return
				}
				if doc_caret_line_of(a.app.docs[t]) != carets[t] {
					al_chk(bad, false, fmt.tprintf("round %d, tab %d: the caret went to another line", round, t))
					return
				}
			}
			done += 1
			matches += total
			if total == 0 {continue}
			al_settle(&a)
			// What was left out is left out still: the lines are where they were.
			left := 0
			for t in 0 ..< tabs {
				d := a.app.docs[t]
				for i in 0 ..< len(texts[t]) {
					if !out[t][i] {continue}
					_, k := al_line_replaced(texts[t][i], regex, repl)
					if k == 0 {continue}
					left += 1
					if o := all_out(&a.app, doc, d); o == nil || !al_line_is_out(&a, d, i + 1) {
						al_chk(bad, false, fmt.tprintf("round %d, tab %d: line %d was left out, and after the replace it is not", round, t, i + 1))
						return
					}
				}
			}
			command_dispatch(.Replace_Undo, {}, &a.app, nil, nil, 20)
			al_settle(&a)
			for t in 0 ..< tabs {
				if got := al_text(a.app.docs[t]); got != strings.join(texts[t], eol, context.temp_allocator) {
					al_chk(bad, false, fmt.tprintf("round %d, tab %d: Undo gives %q", round, t, got))
					return
				}
			}
			if now := doc.find.all.sum; now.take != total {
				al_chk(bad, false, fmt.tprintf("round %d: after Undo the button says %d, before the replace %d", round, now.take, total))
				return
			}
			if round % 2 == 0 { // ...and Ctrl+Y the replaced ones, with the same lines left out
				command_dispatch(.Redo, {}, &a.app, nil, nil, 20)
				al_settle(&a)
				for t in 0 ..< tabs {
					if got := al_text(a.app.docs[t]); got != want[t] {
						al_chk(bad, false, fmt.tprintf("round %d, tab %d: Ctrl+Y gives %q", round, t, got))
						return
					}
				}
				if !strings.contains(repl, "cat") && doc.find.all.take != 0 {
					al_chk(bad, false, fmt.tprintf("round %d: after Ctrl+Y the button would replace %d", round, doc.find.all.take))
					return
				}
			}
			undone += 1
		}
		al_chk(bad, done == 250 && matches > 2000 && undone > 200, fmt.tprintf("%d replaces, %d matches, %d undone: each text is what it has to be, and the caret of each tab stays in its line", done, matches, undone))
	}

	@(private = "file")
	doc_caret_line_of :: proc(d: ^Document) -> int {return strings.count(al_text(d)[:min(d.cursor, d.pt.length)], "\n")}

	@(private = "file")
	al_line_is_out :: proc(a: ^Al, d: ^Document, no: int) -> bool {
		doc := app_active(&a.app)
		o := all_out(&a.app, doc, d)
		p := all_peek(doc, d)
		defer all_unpeek(d, p)
		k := find_line_by_no(d, no)
		l, ok := find_line(d, k)
		return ok && l.no == no && all_line_out(o, l.ls)
	}

	// --- 3. what must not be replaced ----------------------------------------------------------------

	@(private = "file")
	al_guards :: proc(bad: ^int) {
		fmt.println("-- 3: a tab that is not what the picture showed --")
		run :: proc(a: ^Al) {command_dispatch(.Find_Replace_All, {}, &a.app, nil, nil, 20)}
		{ // Edited between the picture and the press.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one, two := al_tab(&a, "a cat\nb cat\n", "one.txt"), al_tab(&a, "c cat\nd cat\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			two.cursor, two.anchor = 0, 0
			doc_insert_text(two, transmute([]u8)string("new "))
			find_all_tick(&a.app) // its new results are there, but no picture has shown them
			run(&a)
			al_chk(bad, al_text(one) == "a ox\nb ox\n" && al_text(two) == "new c cat\nd cat\n", fmt.tprintf("a tab that was edited is not touched, the other one is done: %q %q", al_text(one), al_text(two)))
			al_chk(bad, strings.contains(a.app.notice, "two.txt") && strings.contains(a.app.notice, "Replaced 2 matches in 1 tab."), fmt.tprintf("...and the message names it: %q", a.app.notice))
			al_settle(&a)
			al_chk(bad, doc.find.all.take == 2, "...and the next picture has it again")
		}
		{ // Opened after the picture.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			al_tab(&a, "a cat\n", "one.txt")
			al_tab(&a, "b cat\n", "two.txt")
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			late := al_tab(&a, "late cat\n", "late.txt")
			find_all_tick(&a.app)
			run(&a)
			al_chk(bad, al_text(late) == "late cat\n" && al_text(a.app.docs[0]) == "a ox\n", fmt.tprintf("a tab that came after the picture is not touched: %q, %q", al_text(late), a.app.notice))
		}
		{ // The second press, and a choice that another edit ends.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "cat 1\ncat 2\ncat 3\n", "one.txt")
			al_tab(&a, "x\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, one.gen, 2)
			al_frame(&a)
			run(&a)
			al_settle(&a)
			run(&a)
			al_chk(bad, al_text(one) == "ox 1\ncat 2\nox 3\n", fmt.tprintf("a second press leaves out what the first one did: %q", al_text(one)))
			one.cursor, one.anchor = 0, 0
			doc_insert_text(one, transmute([]u8)string("cat 0\n"))
			al_settle(&a)
			head :: proc(a: ^Al, doc, d: ^Document) -> string {
				segs, _ := all_segs(&a.app, doc)
				for s in segs {if s.d == d {return all_head_text(&a.app, doc, s)}}
				return ""
			}
			al_chk(bad, doc.find.all.take == 0 && strings.has_suffix(head(&a, doc, one), "changed: look again"), fmt.tprintf("after another edit the whole tab is left out, and its heading says so (%d, %q)", doc.find.all.take, head(&a, doc, one)))
			doc_undo(one)
			al_settle(&a)
			al_chk(bad, doc.find.all.lines == 1 && doc.find.all.take == 0 && !strings.contains(head(&a, doc, one), "look again"), fmt.tprintf("...undone, it is that one line again (%d of %d)", doc.find.all.take, doc.find.all.lines))
			doc_redo(one)
			al_settle(&a)
			for _ in 0 ..< 2 {al_leave_out(&a, one.gen, 0)} // the box of the heading: in, and out
			doc_undo(one)
			al_settle(&a)
			o := all_out(&a.app, doc, one)
			al_chk(bad, o != nil && o.all && len(o.lines) == 0, "...but a tab that the person took out as a whole stays out")
			doc_redo(one)
			al_settle(&a)
			al_leave_out(&a, one.gen, 0)
			al_settle(&a)
			al_chk(bad, doc.find.all.take == 2 && !strings.contains(head(&a, doc, one), "look again"), fmt.tprintf("...and its box puts the tab back in (%d)", doc.find.all.take))
		}
		{ // A choice is for one search. It is there after a look at the text, and not after another search.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "cat 1\ncat 2\ncat 3\n", "one.txt")
			al_tab(&a, "x\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, one.gen, 2)
			al_frame(&a)
			command_dispatch(.Filter_Jump, {}, &a.app, nil, nil, 20)
			al_settle(&a)
			command_dispatch(.All_Tabs_List, {}, &a.app, nil, nil, 20)
			al_settle(&a)
			al_chk(bad, doc.find.all.on && doc.find.all.take == 2, fmt.tprintf("a look at the text, and back: the line is left out still (%d)", doc.find.all.take))
			for q in ([]string{"dog", "cat"}) {
				clear(&doc.find.query)
				append(&doc.find.query, q)
				find_query_changed(doc)
				al_settle(&a)
			}
			al_chk(bad, string(doc.find.query[:]) == "cat" && doc.find.all.take == 3, fmt.tprintf("another search, and this one again: all of them (%d)", doc.find.all.take))
		}
		{ // The file is read again: a new text with old numbers.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			path := al_file("again.txt", "cat 1\ncat 2\ncat 3\n")
			d := new(Document)
			_ = doc_open_into(d, path)
			app_add(&a.app, d)
			al_tab(&a, "x cat\n", "two.txt")
			app_activate(&a.app, 1)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, d.gen, 1)
			al_frame(&a)
			al_file("again.txt", "dog\ncat 2\ncat 3\n")
			ok := doc_reload(d)
			al_settle(&a)
			segs, _ := all_segs(&a.app, doc)
			said := all_head_text(&a.app, doc, segs[0])
			al_chk(bad, ok && doc.find.all.take == 1 && strings.has_suffix(said, "changed on disk: look again"), fmt.tprintf("a file that was read again is left out as a whole, and its heading says so (%d, %q)", doc.find.all.take, said))
			run(&a)
			al_chk(bad, al_text(d) == "dog\ncat 2\ncat 3\n" && strings.contains(a.app.notice, "again.txt, because it changed on disk"), fmt.tprintf("...and so does the message of a replace (%q)", a.app.notice))
		}
		{ // Views that take no edit, a tab whose text is not all there.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			al_tab(&a, "a cat\n", "one.txt")
			table := al_tab(&a, "id,cat\n1,cat\n", "t.csv")
			table.table = true
			read := al_tab(&a, "# cat\n", "r.md")
			read.md_mode = .Preview
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_chk(bad, doc.find.all.tabs == 3 && doc.find.all.take == 1 && doc.find.all.stays == 2, fmt.tprintf("their lines are listed, and the button does not count them (%d tabs, %d of them stay)", doc.find.all.tabs, doc.find.all.stays))
			run(&a)
			al_chk(bad, al_text(table) == "id,cat\n1,cat\n" && al_text(read) == "# cat\n" && al_text(a.app.docs[0]) == "a ox\n", "a table and the Read view are not touched")
			al_chk(bad, strings.contains(a.app.notice, "t.csv, because it shows as a table") && strings.contains(a.app.notice, "r.md, because it is in the Read view"), fmt.tprintf("...and named: %q", a.app.notice))
		}
		{ // A large file that another program changed.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			was := doc_source_threshold
			doc_source_threshold = 1 << 20
			defer doc_source_threshold = was
			body := strings.repeat("2026-12-24 INFO nothing of note here\n", 60_000, context.temp_allocator)
			path := al_file("big.log", strings.concatenate({"a cat\n", body}, context.temp_allocator))
			d := new(Document)
			_ = doc_open_into(d, path)
			app_add(&a.app, d)
			small := al_tab(&a, "s cat\n", "s.txt")
			app_activate(&a.app, 1)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			time.sleep(20 * time.Millisecond)
			al_file("big.log", strings.concatenate({"a dog\n", body}, context.temp_allocator))
			run(&a)
			al_chk(bad, d.fsrc != nil && !strings.contains(al_text(d)[:200], "ox") && al_text(small) == "s ox\n", fmt.tprintf("a file that changed on disk is not touched: %q", al_text(d)[:12]))
			al_chk(bad, strings.contains(a.app.notice, "big.log, because its file changed on disk"), fmt.tprintf("...and named: %q", a.app.notice))
		}
		{ // Undo, when somebody typed in one of the tabs since.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			docs: [3]^Document
			for &d, i in docs {d = al_tab(&a, fmt.tprintf("%d cat\n", i), fmt.tprintf("t%d.txt", i))}
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			run(&a)
			docs[1].cursor, docs[1].anchor = docs[1].pt.length, docs[1].pt.length
			doc_insert_text(docs[1], transmute([]u8)string("typed"))
			al_frame(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(docs[0]) == "0 cat\n" && al_text(docs[1]) == "1 ox\ntyped" && al_text(docs[2]) == "2 cat\n", fmt.tprintf("Ctrl+Z in the list takes it back, but where somebody typed: %q %q %q", al_text(docs[0]), al_text(docs[1]), al_text(docs[2])))
			al_chk(bad, strings.contains(a.app.notice, "t1.txt"), fmt.tprintf("...and the message says which one: %q", a.app.notice))
			al_chk(bad, len(docs[1].undo) == 2 && doc.find.all.on, "...where the replace is a step of its own still")
			al_settle(&a)
			command_dispatch(.Redo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(docs[0]) == "0 ox\n" && al_text(docs[1]) == "1 ox\ntyped" && al_text(docs[2]) == "2 ox\n" && replace_undo_live(&a.app), fmt.tprintf("Ctrl+Y makes it again there: %q", a.app.notice))
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(docs[0]) == "0 cat\n" && al_text(docs[2]) == "2 cat\n", "...and Ctrl+Z takes it back once more")
			// A letter in the field is newer than the replace.
			al_settle(&a)
			run(&a)
			find_give_field_keys(doc, 1)
			find_input_rune(doc, 'y')
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, string(doc.find.replace[:]) == "ox" && al_text(docs[0]) == "0 ox\n", "what was typed in a field after it goes back first")
		}
		{ // Not while the search runs.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			al_tab(&a, "a cat\n", "one.txt")
			big := al_tab(&a, strings.repeat("many words and no more than that\ncat\n", 600_000, context.temp_allocator), "big.txt")
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			n := big.pt.length
			d := app_active(&a.app)
			pop(&d.find.query) // another search: the small tab has its lines at once, the large one not
			find_query_changed(d)
			al_frame(&a)
			al_chk(bad, d.find.all.take > 0 && !d.find.all.final, fmt.tprintf("(%d found so far)", d.find.all.take))
			run(&a)
			al_chk(bad, big.pt.length == n && al_text(a.app.docs[0]) == "a cat\n" && strings.contains(a.app.notice, "The search still runs"), fmt.tprintf("the button does nothing while the search runs: %q", a.app.notice))
		}
	}

	@(private = "file")
	al_file :: proc(name, text: string) -> string {
		path := fmt.tprintf("%s\\%s", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator), name)
		_ = os.write_entire_file(path, transmute([]u8)text)
		return path
	}

	// --- 4. live ------------------------------------------------------------------------------------------

	@(private = "file")
	al_live :: proc(bad: ^int) {
		fmt.println("-- 4: a log that grows, and the place that is read --")
		for front in ([]bool{true, false}) {
			a: Al
			al_begin(&a)
			defer al_end(&a)
			sb := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 30_000 {fmt.sbprintf(&sb, "%d %s and some words to make it long\n", i, "ERROR" if i % 100 == 0 else "info")}
			path := al_file("live.log", strings.to_string(sb))
			log := new(Document)
			_ = doc_open_into(log, path)
			app_add(&a.app, log)
			sb2 := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 400 {fmt.sbprintf(&sb2, "ERROR %d\n", i)}
			notes := al_tab(&a, strings.to_string(sb2), "notes.txt")
			app_activate(&a.app, 0 if front else 1)
			doc := al_open(&a, "ERROR")
			if !front {doc_index_start(log)}
			for !doc_index_done(log) {time.sleep(time.Millisecond)}
			al_chk(bad, doc.find.all.lines == 700, fmt.tprintf("%d lines", doc.find.all.lines))
			al_select_line(&a, notes.gen, 201)
			al_frame(&a)
			al_replace_with(&a, "x")
			al_leave_out(&a, log.gen, 101)
			al_select_line(&a, notes.gen, 201)
			al_frame(&a)
			i0 := a.app.all.top_i
			slot := a.app.all.at_i - i0
			swept := log.fcount.s.swept if !front else log.search.swept
			total := 0
			most := 0
			for g in 0 ..< 20 {
				add := strings.builder_make(context.temp_allocator)
				for i in 0 ..< 500 {fmt.sbprintf(&add, "%d ERROR new\n", i)}
				h, err := os.open(path, {.Write, .Append})
				if err == nil {
					os.write(h, add.buf[:])
					os.close(h)
				}
				total += len(add.buf)
				time.sleep(12 * time.Millisecond)
				_ = doc_absorb_append(log, plat.file_stamp_id(path))
				al_frame(&a)
				gone := !doc.find.all.on || a.app.all.at.no != 201 || a.app.all.at_i - a.app.all.top_i != slot
				if gone {most += 1}
				if doc.find.all.lines < 700 {most += 1000} // the old lines went away for a while
			}
			al_settle(&a)
			al_chk(bad, doc.find.all.lines == 700 + 10_000, fmt.tprintf("front %v: 20 times 500 new lines are listed (%d)", front, doc.find.all.lines))
			al_chk(bad, most == 0, fmt.tprintf("...and the row that is read stays at its height, and no line went (%d)", most))
			again := log.fcount.s.swept if !front else log.search.swept
			if !front {al_chk(bad, again - swept < 4 * total + (1 << 20), fmt.tprintf("...and only the new end is searched (%d bytes for %d)", again - swept, total))}
			al_chk(bad, al_line_is_out(&a, log, 101) && doc.find.all.take == 700 + 10_000 - 1, "...and the line that was left out is left out still")
			// A tab goes away under the list.
			if !front {
				app_close(&a.app, 0)
				al_settle(&a)
				al_chk(bad, !doc.find.all.on && doc.filter, "with one tab left it is the filter of that tab")
			}
		}
	}

	// --- 5. on, off, back -------------------------------------------------------------------------------------

	@(private = "file")
	al_ways :: proc(bad: ^int) {
		fmt.println("-- 5: on, off and back --")
		a: Al
		al_begin(&a)
		defer al_end(&a)
		one, two, three := al_tab(&a, "a cat\nb\nc cat cat\n", "one.txt"), al_tab(&a, "x\ny cat\n", "two.txt"), al_tab(&a, "z\n", "three.txt")
		app := &a.app
		app_activate(app, 0)
		cmd :: proc(a: ^Al, c: Command_Id, key := plat.Key.None, shift := false) {
			command_dispatch(c, {key = key, shift = shift}, &a.app, nil, nil, 20)
			al_settle(a)
		}
		one.cursor, one.anchor = 5, 2 // "cat"
		cmd(&a, .All_Tabs_List)
		al_chk(bad, one.find.all.on && string(one.find.query[:]) == "cat" && one.find.all.lines == 3 && one.find.all.matches == 4 && one.find.all.tabs == 2, "Ctrl+Shift+F takes the selection, and lists 3 lines in 2 tabs")
		al_chk(bad, find_field_has_keys(one) && !find_text_has_keys(one), "...and the field has the keyboard")
		cmd(&a, .Filter_Focus_List)
		al_chk(bad, find_list_has_keys(one) && app.all.at.head && app.all.at.gen == one.gen, "Down: the first heading")
		steps := [4][2]int{{1, 2}, {3, 10}, {3, 14}, {2, 4}}
		good := true
		for s in steps {
			cmd(&a, .Find_Step_Next)
			good &&= app.all.at.no == s[0] && app.all.at.m == s[1]
		}
		al_chk(bad, good && app.all.at.gen == two.gen, "F3 goes through the four matches, over the tabs")
		cmd(&a, .Find_Step_Next)
		al_chk(bad, app.all.at.gen == one.gen && app.all.at.m == 2, "...and round")
		cmd(&a, .Find_Step_Prev)
		text, _ := find_bar_count(app, one)
		al_chk(bad, app.all.at.gen == two.gen && text == "4 of 4", fmt.tprintf("Shift+F3: the last one (%q)", text))
		cmd(&a, .Filter_Jump)
		al_chk(bad, app_active(app) == two && two.anchor == 4 && two.cursor == 7 && find_text_has_keys(two) && !two.filter, "Enter goes to it in its tab, and the text has the keyboard")
		al_chk(bad, two.find.active && find_scope(app).on && !one.find.active && !one.find.all.on && !one.filter, "...Find is open there, and not in the tab it came from")
		al_chk(bad, two.find.current == 0, "...and it is the current match")
		cmd(&a, .All_Tabs_List)
		al_chk(bad, two.find.all.on && app.all.at.gen == two.gen && app.all.at.no == 2 && find_list_has_keys(two), "Ctrl+Shift+F comes back to the same row")
		app_activate(app, 0)
		al_settle(&a)
		al_chk(bad, !one.find.active && !two.find.active && !two.filter && one.cursor == 5, "a click on another tab shows that tab, as it was")
		app_activate(app, 2)
		al_settle(&a)
		cmd(&a, .All_Tabs_List)
		al_chk(bad, three.find.all.on && string(three.find.query[:]) == "cat" && app.all.at.gen == two.gen && find_list_has_keys(three), "from a tab that never searched the list comes back as it was")
		cmd(&a, .Find_Close)
		app_activate(app, 0)
		al_settle(&a)
		cmd(&a, .All_Tabs_List)
		app_activate(app, 0)
		// A tab with a filter of its own.
		app_activate(app, 1)
		al_settle(&a)
		find_set_filter(two, true, restore = false)
		app.find_all = false
		find_open_seeded(two, false, "y", true, no_jump = true)
		al_settle(&a)
		app_activate(app, 0)
		al_settle(&a)
		cmd(&a, .All_Tabs_List)
		al_chk(bad, one.find.all.on, "(the list, from a third state)")
		app_activate(app, 1)
		al_settle(&a)
		al_chk(bad, two.filter && !two.find.all.on && filter_list_owns(two) && string(two.find.query[:]) == "y", "a tab that is filtered itself shows its own filter")
		app_activate(app, 0)
		al_settle(&a)
		cmd(&a, .All_Tabs_List)
		cmd(&a, .Filter_Focus_List)
		cmd(&a, .Find_Toggle_All_Tabs)
		al_chk(bad, !one.find.all.on && filter_list_owns(one) && find_list_has_keys(one), "Alt+A: the filter of this tab, and its list has the keyboard")
		cmd(&a, .Find_Toggle_All_Tabs)
		al_chk(bad, one.find.all.on, "...and back")
		find_give_field_keys(one, 0)
		cmd(&a, .Find_Close, .Escape)
		al_chk(bad, one.find.all.on && find_list_has_keys(one), "Esc from the field: the list")
		cmd(&a, .Find_Close, .Escape)
		al_chk(bad, !one.find.active && !one.filter && one.cursor == 5 && one.anchor == 2, "Esc in the list: the text as it was")
		// Nothing that the list is over is changed by a key.
		cmd(&a, .All_Tabs_List)
		before := [3]string{al_text(one), al_text(two), al_text(three)}
		hits := 0
		for c in Command_Id {
			if !command_mutates_doc(c) || c == .Undo || c == .Redo {continue}
			_ = filter_focus_list(one)
			command_dispatch(c, {}, app, nil, nil, 20)
			hits += 1
		}
		al_chk(bad, hits > 15 && before == [3]string{al_text(one), al_text(two), al_text(three)} && one.cursor == 5, fmt.tprintf("%d commands that edit change nothing under the list, and leave the caret alone", hits))
		// The regex that is being typed.
		clear(&one.find.query)
		one.find.regex = true
		append(&one.find.query, "cat")
		find_query_changed(one)
		al_settle(&a)
		find_input_rune(one, '(')
		al_settle(&a)
		al_chk(bad, one.find.bad && one.find.all.lines == 3 && app.all.key == find_all_key(one), "a regex that is not complete keeps the lines of the last good one")
		one.find.regex = false
		// The hidden texts are for all tabs here.
		clear(&one.find.query)
		append(&one.find.query, "cat")
		find_query_changed(one)
		al_settle(&a)
		hide_put(one, "y")
		al_settle(&a)
		al_chk(bad, one.find.all.lines == 2 && one.find.all.tabs == 1, "a hidden text hides its lines in all tabs")
		hide_clear(one)
		al_settle(&a)
		al_chk(bad, one.find.all.lines == 3, "...and shows them again")
		find_input_rune(one, 'q')
		al_settle(&a)
		al_chk(bad, one.find.all.rows == 0 && filter_empty_text(one) == "No lines with \"catq\" in the 3 open tabs.", fmt.tprintf("nothing found: %q", filter_empty_text(one)))
	}

	// --- 6. the seam -------------------------------------------------------------------------------------------------

	@(private = "file")
	al_seam :: proc(bad: ^int) {
		fmt.println("-- 6: what is drawn is what can be clicked --")
		g_theme = theme_dark()
		all_n, wrong := 0, ""
		for width in ([]i32{360, 420, 500, 640, 760, 900, 1024, 1280, 1600, 1920}) {
			h: Headless_Gpu
			hgt := i32(300) if width < 500 else i32(700)
			if !headless_gpu_init(&h, width, hgt, "alllisttest") {
				al_chk(bad, false, "no device")
				return
			}
			defer headless_gpu_destroy(&h)
			for dpi in ([]u32{96, 120, 144, 192}) {
				for rep in ([]bool{false, true}) {
					free_all(context.temp_allocator)
					h.window.dpi = dpi
					a: Al
					menu_init(&a.app.menu)
					a.app.settings = settings_default()
					for t in 0 ..< 3 {
						sb := strings.builder_make(context.temp_allocator)
						for i in 0 ..< 40 {fmt.sbprintf(&sb, "%s%d cat and cats\n", strings.repeat("long ", 80, context.temp_allocator) if i % 5 == 4 else "", i)}
						al_tab(&a, strings.to_string(sb), fmt.tprintf("a rather long name of a file %d.txt", t))
					}
					rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &a.app, &h.window, 0, 0, 0, true}
					active_render_ctx = &rc
					BASE_PX = f32(clamp(a.app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
					metrics_recompute(&rc)
					app_activate(&a.app, 0)
					d := app_active(&a.app)
					append(&d.find.query, "cat")
					app := &a.app
					menu_bar_apply(app, f32(width))
					all_list_open(app, d)
					if rep {
						d.find.replace_mode = true
						append(&d.find.replace, "tiger")
					}
					for _ in 0 ..< 3 {
						all_list_settle(app)
						find_merge(d)
						find_all_tick(app)
						doc_update_top_inset(d)
						all_list_frame(app, d, &h.window)
					}
					all_scroll(app, d, 7)
					all_select(app, d, app.all.top_i + 3)
					glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
					render_frame(&rc, false)
					plat.draw_capture(&glyphs)
					render_frame(&rc, false)
					plat.draw_capture(nil)
					W, H := f32(width), f32(hgt)
					L := all_layout(app, d, W, H, rc.px, rc.char_w)
					for s, k in L.rows {
						all_n += 1
						y := s.box.y + s.box.h * 0.5
						if y >= L.area.y + L.area.h {continue}
						hit, row := all_hit(&L, s.box.x + s.box.w * 0.7, y)
						if hit != .Row || row != k {wrong = fmt.tprintf("%d px, %d dpi: row %d gives %v %d", width, dpi, k, hit, row)}
						if rep != (s.check.w > 0) {wrong = fmt.tprintf("%d px: row %d has a box: %v", width, k, s.check.w > 0)}
						if rep {if hit, row = all_hit(&L, s.check.x + s.check.w * 0.5, y); hit != .Check || row != k {wrong = fmt.tprintf("%d px, %d dpi: the box of row %d gives %v", width, dpi, k, hit)}}
						// Ink in the row, and none right of where its text ends.
						ink := 0
						for g in glyphs {
							if g.pos.y < s.box.y - 1 || g.pos.y + g.size.y > s.box.y + s.box.h + 1 || g.size.x <= 0 {continue}
							ink += 1
							if g.pos.x + g.size.x > L.right + 2 {wrong = fmt.tprintf("%d px, %d dpi: a letter of row %d ends at %.0f, the row at %.0f", width, dpi, k, g.pos.x + g.size.x, L.right)}
						}
						if ink == 0 && y + s.box.h * 0.5 <= L.area.y + L.area.h {wrong = fmt.tprintf("%d px, %d dpi: nothing is drawn in row %d", width, dpi, k)}
						// The match can be seen, however long the line is.
						if !s.head {
							pk := all_peek(d, L.segs[s.seg].d)
							P: All_Preview
							T := all_text(&h.text, L.segs[s.seg].d, s.r, int((L.right - L.text_x) / rc.char_w), -1, &P)
							all_unpeek(L.segs[s.seg].d, pk)
							if len(T.fills) == 0 || T.s[T.fills[0].a:T.fills[0].b] != "cat" {wrong = fmt.tprintf("%d px, %d dpi: no match to see in %q", width, dpi, T.s)}
						}
					}
					if L.area.h > 2 * L.rh && !L.bar.shown || app.all.top_i != 7 {wrong = fmt.tprintf("%d px: no scroll bar, or the wrong place (%d)", width, app.all.top_i)}
					if wrong != "" {wrong = strings.clone(wrong)}
					active_render_ctx = nil
					app_destroy(app)
				}
			}
		}
		metrics_reset_96()
		al_chk(bad, wrong == "" && all_n > 1000, fmt.tprintf("%d rows at 10 widths and 4 scales%s%s", all_n, ": " if wrong != "" else "", wrong))
	}

	// The numbers of a display at 100 %, for what comes after this test.
	@(private = "file")
	metrics_reset_96 :: proc() {UI_SCALE = 1}

	all_list_test :: proc() -> (bad: int) {
		rand.reset(24)
		al_rows(&bad)
		al_replaces(&bad)
		al_guards(&bad)
		al_live(&bad)
		al_ways(&bad)
		al_seam(&bad)
		rand.reset(77)
		rv_diff(&bad)
		rv_cases(&bad)
		return
	}

	// --- the times ------------------------------------------------------------------------------------------------------

	all_list_perf :: proc(mb, tabs: int) {
		ms :: proc(t: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(t))}
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 800, "alllistperf") {return}
		defer headless_gpu_destroy(&h)
		g_theme = theme_dark()
		for with_log in ([]bool{false, true}) {
			a: Al
			menu_init(&a.app.menu)
			a.app.settings = settings_default()
			app := &a.app
			for t in 0 ..< tabs {
				size := (200 << 10 if t % 4 != 0 else 2 << 20) * 100 / max(tabs, 100)
				sb := strings.builder_make(0, size + 200)
				for i := 0; len(sb.buf) < size; i += 1 {fmt.sbprintf(&sb, "2026-12-24 10:00:00.%03d %s server-%02d request %d served\n", i % 1000, "ERROR" if i % 50 == 0 else "INFO", t, i)}
				d := new(Document)
				doc_from_content_into(d, sb.buf[:], fmt.aprintf("tab%d.log", t), .UTF8)
				d.modified = false
				app_add(app, d)
			}
			if with_log {
				path := fmt.tprintf("%s\\perf.log", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
				if f, err := os.open(path, {.Write, .Create, .Trunc}); err == nil {
					sb := strings.builder_make()
					n := 0
					for wrote := 0; wrote < mb << 20; {
						strings.builder_reset(&sb)
						for len(sb.buf) < 8 << 20 {
							fmt.sbprintf(&sb, "2026-12-24 10:00:00.000 %s api request %09d served in 12 ms path=/v1/items\n", "ERROR" if n % 1000 == 0 else "INFO ", n)
							n += 1
						}
						os.write(f, sb.buf[:])
						wrote += len(sb.buf)
					}
					os.close(f)
					strings.builder_destroy(&sb)
				}
				d := new(Document)
				_ = doc_open_into(d, path)
				app_add(app, d)
			}
			rc := Render_Ctx{&h.gfx, &h.text, &h.quads, app, &h.window, 0, 0, 0, true}
			active_render_ctx = &rc
			BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
			metrics_recompute(&rc)
			app_activate(app, 0)
			d := app_active(app)
			all_list_open(app, d)
			frame :: proc(rc: ^Render_Ctx, d: ^Document) -> (work, draw: f64) {
				t := time.tick_now()
				all_list_settle(rc.app)
				find_merge(d)
				find_all_tick(rc.app)
				all_list_frame(rc.app, d, rc.window)
				work = ms(t)
				t = time.tick_now()
				render_frame(rc, false)
				draw = ms(t)
				free_all(context.temp_allocator)
				return
			}
			fmt.printfln("%d tabs%s", len(app.docs), fmt.tprintf(", one of them %d MB", mb) if with_log else "")
			for q in ([]string{"E", "ERROR", "server-07", "INFO", "nothing at all"}) {
				_, _ = frame(&rc, d)
				clear(&d.find.query)
				t0 := time.tick_now()
				for r in q[:len(q) - 1] {
					find_input_rune(d, r)
					_, _ = frame(&rc, d)
				}
				t := time.tick_now()
				find_input_rune(d, rune(q[len(q) - 1]))
				key := ms(t)
				first, worst_w, worst_d, frames := 0.0, 0.0, 0.0, 0
				t = time.tick_now()
				for {
					w, dr := frame(&rc, d)
					frames += 1
					worst_w, worst_d = max(worst_w, w), max(worst_d, dr)
					if first == 0 && d.find.all.rows > 0 {first = ms(t)}
					if d.find.all.final {break}
					if wait, ok := find_all_wait_ms(app); ok {time.sleep(time.Duration(wait) * time.Millisecond)} else {time.sleep(10 * time.Millisecond)}
				}
				whole := ms(t)
				_ = t0
				size := 0
				for x in app.docs {size += store_bytes(x.fcount.s.store if x != d else x.search.store)}
				t = time.tick_now()
				all_select(app, d, d.find.all.rows - 1)
				_, _ = frame(&rc, d)
				far := ms(t)
				t = time.tick_now()
				for _ in 0 ..< 20 {_, _ = frame(&rc, d)}
				still := ms(t) / 20
				fmt.printfln("%-16q key %5.2f ms | first lines %5.1f ms | all %6.0f ms, %4d frames | longest: work %5.1f ms, picture %5.1f ms | to the last row %5.1f ms | a frame %4.1f ms | %9d lines, %6d KB", q, key, first, whole, frames, worst_w, worst_d, far, still, d.find.all.lines, size >> 10)
				all_scroll(app, d, -max(int) / 4)
			}
			clear(&d.find.query)
			append(&d.find.query, "ERROR")
			find_query_changed(d)
			d.find.replace_mode = true
			append(&d.find.replace, "FAULT")
			for !d.find.all.final || find_all_running(app) || !find_settled(d) {_, _ = frame(&rc, d)}
			_, _ = frame(&rc, d)
			_, draw := frame(&rc, d)
			t := time.tick_now()
			command_dispatch(.Find_Replace_All, {}, app, nil, nil, 20)
			run := ms(t)
			fmt.printfln("replace: a picture %.1f ms, the press %.0f ms: %s", draw, run, app.notice)
			for !d.find.all.final || find_all_running(app) || !find_settled(d) {_, _ = frame(&rc, d)}
			t = time.tick_now()
			command_dispatch(.Replace_Undo, {}, app, nil, nil, 20)
			fmt.printfln("undo: %.0f ms", ms(t))
			active_render_ctx = nil
			app_destroy(app)
		}
	}

	// --- 7 and 8: the review of 2026-12-24 ----------------------------------------------------------

	@(private = "file")
	rv_run :: proc(a: ^Al) {command_dispatch(.Find_Replace_All, {}, &a.app, nil, nil, 20)}

	// The row's text with what goes and what comes: the line before, and after.
	@(private = "file")
	rv_row :: proc(T: All_Text) -> (before, after: string) {
		b, c := strings.builder_make(context.temp_allocator), strings.builder_make(context.temp_allocator)
		x := 0
		for f in T.fills {
			strings.write_string(&b, T.s[x:f.a])
			strings.write_string(&c, T.s[x:f.a])
			if f.kind == .New {strings.write_string(&c, T.s[f.a:f.b])} else {strings.write_string(&b, T.s[f.a:f.b])}
			x = f.b
		}
		strings.write_string(&b, T.s[x:])
		strings.write_string(&c, T.s[x:])
		return strings.to_string(b), strings.to_string(c)
	}

	@(private = "file")
	rv_diff :: proc(bad: ^int) {
		fmt.println("-- 7: against the replace of one tab, and the picture against the result --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 1280, 700, "rv") {return}
		defer headless_gpu_destroy(&h)
		LIT := []string{"aa", "a", "A", "ß", "ss", "İ", "i", "ς", "ΣΑ", "ﬁ", "fi", "é", ".", "a b", " "}
		REG := []string{"a*", "^", "$", `\b`, "(a)(b)?", `(\w+) (\w+)`, "a|aa", "^$", `\s+`, "(a*)(b*)", "[aß]+", "i"}
		REP := []string{"", "$1", "$2$1", "$0", "$$", "aa", "x", "$9", "ß", "$1$1x"}
		TOK := []string{"a", "aa", "ab", "aaaa", "A", "ß", "ss", "SS", "İ", "i", "I", "ı", "ς", "σ", "Σ", "ΣΑΣ", "ﬁ", "fi", "é", ".", " ", "  ", "b", "\t", "x"}
		EOL := []string{"\n", "\r\n", "\n", "\r"}
		rounds, shown, counts_off, preview_off, text_off, undo_off, left_off := 0, 0, 0, 0, 0, 0, 0
		first := [5]string{}
		note :: proc(s: ^string, t: string) {if s^ == "" {s^ = strings.clone(t)}}
		for round in 0 ..< 400 {
			free_all(context.temp_allocator)
			a: Al
			al_begin(&a)
			defer al_end(&a)
			regex := round % 2 == 1
			q := REG[rand.int_max(len(REG))] if regex else LIT[rand.int_max(len(LIT))]
			rep := REP[rand.int_max(len(REP))]
			cs, ww := rand.int_max(2) == 0, !regex && rand.int_max(4) == 0
			mixed := rand.int_max(3) == 0
			e0 := EOL[rand.int_max(2)]
			tabs := rand.int_max(3) + 2
			for t in 0 ..< tabs {
				sb := strings.builder_make(context.temp_allocator)
				for _ in 0 ..< rand.int_max(7) + 1 {
					for _ in 0 ..< rand.int_max(6) {strings.write_string(&sb, TOK[rand.int_max(len(TOK))])}
					strings.write_string(&sb, EOL[rand.int_max(4)] if mixed else e0)
				}
				if rand.int_max(2) == 0 {strings.write_string(&sb, "aa")}
				doc_saved_mark(al_tab(&a, strings.to_string(sb), fmt.tprintf("t%d.txt", t)))
			}
			app_activate(&a.app, rand.int_max(tabs))
			doc := app_active(&a.app)
			doc.find.case_sens, doc.find.whole_word = cs, ww
			al_open(&a, q, regex)
			al_replace_with(&a, rep)
			// The reference: each text in a tab of its own.
			was, ref := make([]string, tabs, context.temp_allocator), make([]string, tabs, context.temp_allocator)
			for t in 0 ..< tabs {
				was[t] = al_text(a.app.docs[t])
				d := new(Document)
				doc_from_content_into(d, transmute([]u8)strings.clone(was[t]), "ref.txt", .UTF8)
				d.find.active, d.find.regex, d.find.case_sens, d.find.whole_word = true, regex, cs, ww
				append(&d.find.query, q)
				append(&d.find.replace, rep)
				find_query_changed(d)
				find_wait(d)
				_ = find_replace_all_ex(d)
				ref[t] = al_text(d)
				doc_close(d)
				free(d)
			}
			// Some lines left out.
			out := make([]map[int]bool, tabs, context.temp_allocator)
			leave := rand.int_max(2) == 0
			for t in 0 ..< tabs {
				out[t] = make(map[int]bool, 8, context.temp_allocator)
				if !leave {continue}
				for i in 0 ..< strings.count(was[t], "\n") + 1 {
					if rand.int_max(3) == 0 && al_leave_out(&a, a.app.docs[t].gen, i + 1) {out[t][i] = true}
				}
			}
			al_frame(&a)
			// The picture.
			segs, total := all_segs(&a.app, doc)
			pic := make([]map[int]string, tabs, context.temp_allocator)
			for t in 0 ..< tabs {pic[t] = make(map[int]string, 8, context.temp_allocator)}
			for i in 0 ..< total {
				k, r, head, ok := all_row(doc, segs, i)
				if !ok || head || r.kind != .Match {continue}
				d := segs[k].d
				pk := all_peek(doc, d)
				P: All_Preview
				all_preview_begin(&P, doc, d, d.find.view)
				o := all_out(&a.app, doc, d)
				all_unpeek(d, pk)
				P.on = !all_line_out(o, r.line_start)
				pk = all_peek(doc, d)
				T := all_text(&h.text, d, r, 200, -1, &P)
				all_unpeek(d, pk)
				all_preview_end(&P)
				if P.on {_, pic[segs[k].slot][r.line_no - 1] = rv_row(T)}
			}
			take := doc.find.all.take
			ids := make([]u64, tabs, context.temp_allocator)
			for t in 0 ..< tabs {ids[t] = a.app.docs[t].state_id}
			rv_run(&a)
			rounds += 1
			id := fmt.tprintf("round %d q=%q regex=%v case=%v word=%v rep=%q", round, q, regex, cs, ww, rep)
			said := 0
			if strings.has_prefix(a.app.notice, "Replaced ") {
				for c in a.app.notice[9:] {if c >= '0' && c <= '9' {said = said * 10 + int(c - '0')} else {break}}
			}
			// "aa" in "aaaa": Find counts three, and a replace can make two of them.
			// Matches of no length with nothing for them change nothing: such a tab is not in the message.
			idle := false
			for t in 0 ..< tabs {idle ||= regex && al_text(a.app.docs[t]) == was[t]}
			if said != take && take > 0 && !((q == "aa" || q == "ss") && said < take) && !(idle && said < take) {
				counts_off += 1
				note(&first[0], fmt.tprintf("%s: the button said %d, the message %q", id, take, a.app.notice))
			}
			for t in 0 ..< tabs {
				got := al_text(a.app.docs[t])
				w, r, g := strings.split(was[t], "\n", context.temp_allocator), strings.split(ref[t], "\n", context.temp_allocator), strings.split(got, "\n", context.temp_allocator)
				if len(w) != len(r) || len(w) != len(g) {
					if got != ref[t] && !leave {
						text_off += 1
						note(&first[1], fmt.tprintf("%s: %q gives %q, one tab %q", id, was[t], got, ref[t]))
					}
					continue
				}
				for i in 0 ..< len(w) {
					want := w[i] if out[t][i] else r[i]
					if g[i] != want {
						text_off += 1
						note(&first[1], fmt.tprintf("%s: line %d %q gives %q, want %q (out %v)", id, i, w[i], g[i], want, out[t][i]))
					}
					p, has := pic[t][i]
					if !has && !out[t][i] && g[i] != w[i] {
						preview_off += 1
						note(&first[2], fmt.tprintf("%s: line %d %q became %q and was not in the list", id, i, w[i], g[i]))
					}
					if has {
						shown += 1
						// (A lone CR at the very end of a text shows in no list.)
						if strings.trim_right(p, "\r") != strings.trim_right(g[i], "\r") && !(i == len(w) - 1 && strings.has_suffix(w[i], "\r")) {
							preview_off += 1
							if preview_off % 5 == 1 {fmt.printfln("    preview: %s: line %d %q%s: %q / %q", id, i, w[i], " (last)" if i == len(w) - 1 else "", p, g[i])}
							note(&first[2], fmt.tprintf("%s: line %d %q: the picture %q, the text %q", id, i, w[i], p, g[i]))
						}
					}
				}
			}
			if take > 0 {
				al_settle(&a)
				command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
				for t in 0 ..< tabs {
					if al_text(a.app.docs[t]) != was[t] || a.app.docs[t].state_id != ids[t] || doc_unsaved(a.app.docs[t]) {
						undo_off += 1
						note(&first[3], fmt.tprintf("%s: undo gives %q (unsaved %v)", id, al_text(a.app.docs[t]), doc_unsaved(a.app.docs[t])))
					}
				}
				al_settle(&a)
				if doc.find.all.take != take {
					left_off += 1
					for t in 0 ..< tabs {
						fmt.printfln("    left %s: tab %d %q", id, t, was[t])
						if o := all_out(&a.app, doc, a.app.docs[t]); o != nil {fmt.println("      ", o.all, o.lines[:])}
						fmt.println("      out:", out[t], " after:", ref[t])
					}
					note(&first[4], fmt.tprintf("%s: %d, after undo %d", id, take, doc.find.all.take))
				}
			}
		}
		al_chk(bad, counts_off == 0, fmt.tprintf("the number in the button is the number in the message (%d off of %d) %s", counts_off, rounds, first[0]))
		al_chk(bad, text_off == 0, fmt.tprintf("each line is what the replace of one tab gives, or as it was (%d off) %s", text_off, first[1]))
		al_chk(bad, preview_off == 0, fmt.tprintf("the picture is the result (%d off of %d) %s", preview_off, shown, first[2]))
		al_chk(bad, undo_off == 0, fmt.tprintf("undo, and the saved mark (%d off) %s", undo_off, first[3]))
		al_chk(bad, left_off == 0, fmt.tprintf("the same number after undo (%d off) %s", left_off, first[4]))
	}

	@(private = "file")
	rv_cases :: proc(bad: ^int) {
		fmt.println("-- 8: what stays out, and what Ctrl+Z is about --")
		{ // A tab left out as a whole; its file is written again by its program.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			path := al_file("prod.env", "HOST=cat\nB=cat\n")
			d := new(Document)
			_ = doc_open_into(d, path)
			app_add(&a.app, d)
			al_tab(&a, "x cat\n", "two.txt")
			app_activate(&a.app, 1)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, d.gen, 0)
			al_frame(&a)
			t0 := doc.find.all.take
			al_file("prod.env", "HOST=cat\nB=cat\nC=1\n")
			_ = doc_reload(d)
			al_settle(&a)
			t1 := doc.find.all.take
			rv_run(&a)
			al_chk(bad, al_text(d) == "HOST=cat\nB=cat\nC=1\n", fmt.tprintf("a WHOLE tab that was left out, its file written again: take %d -> %d, text %q, notice %q", t0, t1, al_text(d), a.app.notice))
		}
		{ // The same, by an edit in the tab and an undo of it.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			d := al_tab(&a, "a cat\nb cat\n", "one.txt")
			al_tab(&a, "x cat\n", "two.txt")
			app_activate(&a.app, 1)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, d.gen, 0)
			al_frame(&a)
			d.cursor, d.anchor = 0, 0
			doc_insert_text(d, transmute([]u8)string("k"))
			al_settle(&a)
			t1 := doc.find.all.take
			al_chk(bad, t1 == 1, fmt.tprintf("a WHOLE tab left out, one letter typed in it: take 1 -> %d", t1))
		}
		{ // Three replaces, and Ctrl+Z three times. The list takes back the last one; the ones
			// before it are steps in each text.

			a: Al
			al_begin(&a)
			defer al_end(&a)
			one, two := al_tab(&a, "cat\n", "one.txt"), al_tab(&a, "cat\n", "two.txt")
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "cat cat")
			for _ in 0 ..< 3 {
				rv_run(&a)
				al_settle(&a)
			}
			t := strings.clone(al_text(one), context.temp_allocator)
			for _ in 0 ..< 3 {
				command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
				al_settle(&a)
			}
			al_chk(bad, al_text(one) == "cat cat cat cat\n" && al_text(two) == al_text(one) && len(one.undo) == 2, fmt.tprintf("three presses (%q), Ctrl+Z three times: %q %q, notice %q", t, al_text(one), al_text(two), a.app.notice))
		}
		{ // Two presses in one frame, and Undo.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "cat\n", "one.txt")
			al_tab(&a, "cat\n", "two.txt")
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "cat cat")
			rv_run(&a)
			n1 := strings.clone(a.app.notice, context.temp_allocator)
			rv_run(&a)
			n2 := strings.clone(a.app.notice, context.temp_allocator)
			al_settle(&a)
			live := replace_undo_live(&a.app)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(one) == "cat\n", fmt.tprintf("a second press in the same frame, then Undo: %q (undo live %v); %q then %q", al_text(one), live, n1, n2))
		}
		{ // A press that changes nothing, after a replace: is its Undo there still?
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one, two := al_tab(&a, "cat\n", "one.txt"), al_tab(&a, "cat\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			rv_run(&a)
			al_settle(&a)
			late := al_tab(&a, "cat\n", "three.txt")
			al_settle(&a)
			late.cursor, late.anchor = 0, 0
			doc_insert_text(late, transmute([]u8)string("k"))
			find_all_tick(&a.app)
			_ = doc
			rv_run(&a)
			n := strings.clone(a.app.notice, context.temp_allocator)
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(one) == "cat\n" && al_text(two) == "cat\n", fmt.tprintf("a press that replaced nothing (%q), then Ctrl+Z of the one before: %q %q", n, al_text(one), al_text(two)))
		}
		{ // Save in one tab, undo, redo: the saved mark.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			docs: [2]^Document
			for &d, i in docs {
				d = new(Document)
				_ = doc_open_into(d, al_file(fmt.tprintf("sv%d.txt", i), "cat\n"))
				app_add(&a.app, d)
			}
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			rv_run(&a)
			saved := doc_save(docs[1], docs[1].path)
			u0 := [2]bool{doc_unsaved(docs[0]), doc_unsaved(docs[1])}
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			u1 := [2]bool{doc_unsaved(docs[0]), doc_unsaved(docs[1])}
			al_settle(&a)
			command_dispatch(.Redo, {}, &a.app, nil, nil, 20)
			u2 := [2]bool{doc_unsaved(docs[0]), doc_unsaved(docs[1])}
			al_chk(bad, saved && u0 == {true, false} && u1 == {false, true} && u2 == {true, false}, fmt.tprintf("saved in one tab: unsaved %v, after undo %v, after redo %v", u0, u1, u2))
		}
		{ // No memory in the third of five tabs.
			silent := 0 // ...because there was no memory for the message
			for at in 1 ..= 60 {
				a: Al
				al_begin(&a)
				docs: [5]^Document
				for &d, i in docs {d = al_tab(&a, "cat 1\ncat 2\ncat 3\n", fmt.tprintf("m%d.txt", i))}
				app_activate(&a.app, 0)
				doc := al_open(&a, "cat")
				al_replace_with(&a, "lion")
				al_leave_out(&a, docs[2].gen, 2)
				al_frame(&a)
				r := Rv_Refuse{under = context.allocator, from = at, n = 6}
				{
					context.allocator = {rv_refuse, &r}
					rv_run(&a)
				}
				n_done := 0
				for d, i in docs {
					got := al_text(d)
					want := "lion 1\ncat 2\nlion 3\n" if i == 2 else "lion 1\nlion 2\nlion 3\n"
					if got == want {n_done += 1} else if got != "cat 1\ncat 2\ncat 3\n" {al_chk(bad, false, fmt.tprintf("refused from %d: tab %d is %q", at, i, got))}
				}
				if a.app.notice == "" {silent += 1} else if n_done < 5 && !strings.contains(a.app.notice, "Not changed") && a.app.notice != NO_MEMORY_NOTE {al_chk(bad, false, fmt.tprintf("refused from %d: %d of 5 done, and the message says %q", at, n_done, a.app.notice))}
				al_settle(&a)
				command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
				for d, i in docs {if al_text(d) != "cat 1\ncat 2\ncat 3\n" {al_chk(bad, false, fmt.tprintf("refused from %d: undo leaves tab %d %q (%q)", at, i, al_text(d), a.app.notice))}}
				_ = doc
				if at == 60 {al_chk(bad, true, fmt.tprintf("60 places of refusal (%d without a message); at the last one %d of 5 were done, %d requests", silent, n_done, r.seen))}
				al_end(&a)
			}
		}
		{ // A match over the line end, with the second line left out.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "x cat\ndog dog\ncat\ndog\n", "one.txt")
			al_tab(&a, "-\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat\ndog")
			q0 := doc.find.all.sum
			al_replace_with(&a, "Z")
			ok := al_leave_out(&a, one.gen, 2)
			al_frame(&a)
			rv_run(&a)
			fmt.printfln("  info over a line end: %d matches %d lines, line 2 left out %v -> %q, %q", q0.matches, q0.lines, ok, al_text(one), a.app.notice)
		}
		{ // The place of a left-out line after a replace that takes the line end before it.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "cat\ncat x\ncat\ncat y\ncat\ncat z\n", "one.txt")
			al_tab(&a, "-\n", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "cat\n")
			al_replace_with(&a, "")
			fmt.printfln("  info take %d lines %d", doc.find.all.take, doc.find.all.lines)
			rv_run(&a)
			fmt.printfln("  info -> %q", al_text(one))
		}
		{ // The replace was made from another tab's list.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one, two := al_tab(&a, "cat\n", "one.txt"), al_tab(&a, "cat\n", "two.txt")
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			rv_run(&a)
			al_settle(&a)
			app_activate(&a.app, 1)
			al_settle(&a)
			command_dispatch(.All_Tabs_List, {}, &a.app, nil, nil, 20)
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(one) == "cat\n" && al_text(two) == "cat\n" && a.app.notice == "The replace was undone in 2 tabs.", fmt.tprintf("the list opened from another tab: Ctrl+Z takes the replace back (%q %q, %q)", al_text(one), al_text(two), a.app.notice))
		}
		{ // Undo in the tab in front, with as many matches as before, at other places. The new results
			// can lie where the old ones lay in memory (by luck: rv_diff finds it now and then), so
			// what was counted in the old ones must not be marked as counted.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			one := al_tab(&a, "\n\n", "one.txt")
			al_tab(&a, "x\naa", "two.txt")
			app_activate(&a.app, 0)
			doc := al_open(&a, "$", true)
			al_replace_with(&a, "ZZ")
			al_leave_out(&a, one.gen, 2)
			al_frame(&a)
			t0 := doc.find.all.take
			rv_run(&a)
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			stale := all_tab(&a.app, one).out[0].view
			al_settle(&a)
			al_chk(bad, t0 == 4 && doc.find.all.take == 4 && stale == {}, fmt.tprintf("the button's number after Undo is the one from before (%d, %d), and not made from old results", t0, doc.find.all.take))
		}
		{ // Another search, while the list is open.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			d := al_tab(&a, "a cat\nb cats\n", "one.txt")
			al_tab(&a, "x cats\n", "two.txt")
			app_activate(&a.app, 1)
			doc := al_open(&a, "cat")
			al_replace_with(&a, "ox")
			al_leave_out(&a, d.gen, 0)
			al_frame(&a)
			append(&doc.find.query, "s")
			find_query_changed(doc)
			al_settle(&a)
			al_chk(bad, doc.find.all.lines == 2 && doc.find.all.take == 1, fmt.tprintf("a WHOLE tab left out, one more letter in the search: it stays out (%d of %d)", doc.find.all.take, doc.find.all.lines))
		}
		{ // A tab closed after the replace, and one that is reloaded: Undo of the others.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			docs: [4]^Document
			for &d, i in docs {
				d = new(Document)
				_ = doc_open_into(d, al_file(fmt.tprintf("cl%d.txt", i), "cat\n"))
				app_add(&a.app, d)
			}
			app_activate(&a.app, 0)
			al_open(&a, "cat")
			al_replace_with(&a, "ox")
			rv_run(&a)
			al_settle(&a)
			app_close(&a.app, 1)
			al_file("cl2.txt", "cat other\n")
			_ = doc_reload(docs[2])
			al_settle(&a)
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, al_text(docs[0]) == "cat\n" && al_text(docs[3]) == "cat\n" && al_text(docs[2]) == "cat other\n", fmt.tprintf("one closed, one read again: %q %q %q, %q", al_text(docs[0]), al_text(docs[2]), al_text(docs[3]), a.app.notice))
		}
		{ // A large file read in blocks, UTF-16, lines left out.
			a: Al
			al_begin(&a)
			defer al_end(&a)
			sb := strings.builder_make()
			defer strings.builder_destroy(&sb)
			for i in 0 ..< 500_000 {fmt.sbprintf(&sb, "%d %s some words of a line here\r\n", i, "cat" if i % 1000 == 0 else "dog")}
			d := new(Document)
			_ = doc_open_into(d, al_file("large.log", strings.to_string(sb)))
			app_add(&a.app, d)
			u := al_tab(&a, "cat\n", "small.txt")
			app_activate(&a.app, 1)
			doc := al_open(&a, "cat")
			for _ in 0 ..< 60_000 {
				al_frame(&a)
				if doc.find.all.final && doc.find.all.lines == 501 {break}
				time.sleep(time.Millisecond)
			}
			al_replace_with(&a, "lion")
			al_leave_out(&a, d.gen, 1001)
			al_leave_out(&a, d.gen, 400_001)
			al_frame(&a)
			take := doc.find.all.take
			rv_run(&a)
			want, _ := strings.replace_all(strings.to_string(sb), " cat ", " lion ")
			want, _ = strings.replace_all(want, "\r\n1000 lion ", "\r\n1000 cat ")
			want, _ = strings.replace_all(want, "\r\n400000 lion ", "\r\n400000 cat ")
			got := string(base.pt_collect(&d.pt))
			al_chk(bad, d.fsrc != nil && take == 499 && got == want && al_text(u) == "lion\n", fmt.tprintf("a file of %d MB in blocks: take %d, %q", d.pt.length >> 20, take, a.app.notice))
			for _ in 0 ..< 60_000 {
				al_frame(&a)
				if doc.find.all.final {break}
				time.sleep(time.Millisecond)
			}
			t2 := doc.find.all.take
			al_chk(bad, t2 == 0, fmt.tprintf("...and what was left out stays so (%d to take, %d lines)", t2, doc.find.all.lines))
			command_dispatch(.Undo, {}, &a.app, nil, nil, 20)
			al_chk(bad, string(base.pt_collect(&d.pt)) == strings.to_string(sb) && !doc_unsaved(d), "...and undone")
		}
	}

	@(private = "file")
	Rv_Refuse :: struct {
		under:   mem.Allocator,
		seen:    int,
		from, n: int,
	}

	@(private = "file")
	rv_refuse :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		r := (^Rv_Refuse)(data)
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			if size > 0 {
				r.seen += 1
				if r.seen >= r.from && r.seen < r.from + r.n {return nil, .Out_Of_Memory}
			}
		}
		return r.under.procedure(r.under.data, mode, size, alignment, old, old_size, loc)
	}

}
