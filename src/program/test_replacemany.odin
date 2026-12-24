#+build-project-name !product
// Layer: program -- `replacemanytest`: Replace All as one new text (replace_many.odin).
//
//   1. It is what the same edits one after the other are: the text, the caret, the bookmarks,
//      the folds, the list's saved place, the line numbers, the undo and the redo. Random
//      texts, patterns and replacements.
//   2. A million matches: all of them, in one undo step, in a time and with a tree that stay
//      small.
//   3. Without room for it nothing is changed, and it says so before it starts.
//   4. Pressed while the search still runs, it waits for the search, and any edit, another
//      search text or a closed card ends the wait.
package main

import "base:intrinsics"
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
	rm_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	Rm_Case :: struct {
		src, query, repl: string,
		regex:            bool,
		marks:            []int,
		folds:            [3]int,
		cursor, anchor:   int,
		top, back:        int,
		filter:           bool,
	}

	@(private = "file")
	rm_doc :: proc(c: Rm_Case) -> ^Document {
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone(c.src), "", .UTF8)
		if d.idx.th == nil {doc_index_start(d)}
		for !doc_index_done(d) {time.sleep(10 * time.Microsecond)}
		d.find.regex, d.find.case_sens = c.regex, true
		append(&d.find.query, c.query)
		append(&d.find.replace, c.repl)
		d.cursor, d.anchor = c.cursor, c.anchor
		find_open(d, true, true)
		find_wait(d)
		for m in c.marks {append(&d.bookmarks, m)}
		d.md_fold_epoch = d.offset_epoch
		for f, i in c.folds {d.md_fold_flips[i] = f}
		if c.filter {
			find_set_filter(d, true)
			d.top = c.back
		}
		d.filter_return = {valid = true, top_line = c.top, anchor = c.back, caret = c.cursor, cur = -1}
		return d
	}

	// The same edits, one after the other from the last to the first, as Replace All was made
	// before.
	@(private = "file")
	rm_one_by_one :: proc(d: ^Document) -> int {
		at, lens := find_matches_all(d), find_matches_all(d, lens = true)
		keep := make([dynamic]int, context.temp_allocator)
		next := 0
		for m, i in at {if find_keep(&next, m, lens[i]) {append(&keep, i)}}
		reps := make([][]u8, len(keep), context.temp_allocator)
		sub: Subst
		defer find_subst_end(&sub)
		if d.find.regex {find_subst_begin(&sub, d.search.query, true)}
		for i, k in keep {
			out := make([dynamic]u8, context.temp_allocator)
			if d.find.regex && find_subst_wanted(d.find.replace[:]) {find_subst_one(&sub, &d.pt, at[i], lens[i], d.find.replace[:], &out)} else {append(&out, ..d.find.replace[:])}
			reps[k] = out[:]
		}
		p := find_replace_begin(d, -1)
		doc_batch_begin(d, .Replace)
		#reverse for i, k in keep {
			d.anchor, d.cursor = at[i], at[i] + lens[i]
			doc_replace_sel(d, reps[k])
			find_replace_moved(&p, at[i], lens[i], len(reps[k]))
		}
		doc_batch_end(d, len(keep))
		find_replace_end(d, &p)
		return len(keep)
	}

	@(private = "file")
	rm_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// Both ways, and what differs, or "".
	@(private = "file")
	rm_compare :: proc(c: Rm_Case) -> string {
		a, b := rm_doc(c), rm_doc(c)
		defer {doc_close(a);free(a);doc_close(b);free(b)}
		steps, nodes, epoch := len(a.undo), 0, a.offset_epoch
		r := find_replace_all_ex(a)
		n := rm_one_by_one(b)
		find_recompute(b) // it selects the next match
		find_wait(a)
		find_wait(b)
		if r.why != .Done || r.replaced != n || !r.complete {return fmt.tprintf("%d replaced (%v, complete %v), want %d", r.replaced, r.why, r.complete, n)}
		if n == 0 {return ""}
		if r.replaced > 0 && len(a.undo) == steps { // matches of no length, and nothing for them
			return "" if rm_text(a) == c.src && rm_text(b) == c.src else "no step, and another text"
		}
		text := rm_text(a)
		if text != rm_text(b) {return "the text differs"}
		if a.pt.length != len(text) || base.pt_node_count(a.pt.root) == 0 && len(text) > 0 {return "the tree does not say its length"}
		nodes = base.pt_piece_count(&a.pt)
		if nodes > base.pt_piece_count(&b.pt) {return fmt.tprintf("%d nodes, and %d one by one", nodes, base.pt_piece_count(&b.pt))}
		if !c.filter && a.cursor != b.cursor || c.filter && (a.cursor != b.cursor || a.anchor != b.anchor || a.top != b.top) {return fmt.tprintf("the caret is at %d..%d, top %d; want %d..%d, top %d", a.cursor, a.anchor, a.top, b.cursor, b.anchor, b.top)}
		if !slice.equal(a.bookmarks[:], b.bookmarks[:]) {return fmt.tprintf("bookmarks %v, want %v", a.bookmarks[:], b.bookmarks[:])}
		for f in a.bookmarks {if f > 0 && text[f - 1] != '\n' {return fmt.tprintf("a bookmark at %d is in no line's start", f)}}
		for f, i in a.md_fold_flips {if f != b.md_fold_flips[i] {return fmt.tprintf("fold %d is at %d, want %d", i, f, b.md_fold_flips[i])}}
		if !c.filter {
			x, y := a.filter_return, b.filter_return
			if x.top_line != y.top_line || x.anchor != y.anchor || x.caret != y.caret {return fmt.tprintf("the list's place is %d, %d, %d; want %d, %d, %d", x.top_line, x.anchor, x.caret, y.top_line, y.anchor, y.caret)}
		}
		if a.offset_epoch == epoch {return "nothing says that places in the text have moved (offset_epoch)"}
		if a.nl_delta != b.nl_delta {return fmt.tprintf("%d line breaks more, want %d", a.nl_delta, b.nl_delta)}
		// Every line number that is given is right, and one is given everywhere.
		lines := 0
		at := 0
		for _ in 0 ..< 12 {
			to := min(at + rand.int_max(len(text) / 6 + 2), len(text))
			lines += strings.count(text[at:to], "\n")
			at = to
			if got, exact := doc_line_no_at(a, at); !exact || got != lines {return fmt.tprintf("the line at %d is %d (%v), want %d", at, got, exact, lines)}
		}
		if len(a.undo) != steps + 1 {return fmt.tprintf("%d undo steps", len(a.undo) - steps)}
		// Undo, redo, and an edit on top of it.
		doc_undo(a)
		if rm_text(a) != c.src || !slice.equal(a.bookmarks[:], c.marks) {return "the undo is not the text before"}
		doc_redo(a)
		if rm_text(a) != text {return "the redo is not the text after"}
		a.cursor, a.anchor = 0, 0
		doc_insert_text(a, transmute([]u8)string("Q"))
		if got := rm_text(a); got[0] != 'Q' || got[1:] != text {return "typing after it changes something else"}
		return ""
	}

	@(private = "file")
	rm_random_text :: proc(n: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		words := [?]string{"cat", "a", "aa", "\n", " ", "dog", "é", "\r\n", "\n\n", "catcat", "x", "日本", "the quick brown fox jumps over the lazy dog and on it goes"}
		for strings.builder_len(sb) < n {
			strings.write_string(&sb, words[rand.int_max(len(words))])
			if rand.int_max(400) == 0 {for _ in 0 ..< rand.int_max(3000) {strings.write_byte(&sb, '.')}}
			if rand.int_max(3000) == 0 {for _ in 0 ..< 200 {strings.write_string(&sb, "filler line without a match..........\n")}}
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	rm_same :: proc(bad: ^int, runs: int) {
		fmt.println("-- 1: the same as one after the other --")
		Query :: struct {
			q:     string,
			regex: bool,
		}
		queries := [?]Query{{"cat", false}, {"a", false}, {"aa", false}, {"\n", false}, {"\n\n", false}, {"t\n", false}, {" ", false}, {"é", false}, {`^`, true}, {`$`, true}, {`x*`, true}, {`c(a)t`, true}, {`(\w)(\w+)`, true}, {`.+`, true}, {`^cat`, true}}
		repls := [?]string{"", "x", "\n", "dogs", "ab\n", "\nq", "é", "$1", "<$2$1>", "a much longer text than the one before it, with\ntwo lines"}
		wrong, big := 0, 0
		first := ""
		for run in 0 ..< runs {
			free_all(context.temp_allocator)
			c: Rm_Case
			large := run % 12 == 0
			c.src = rm_random_text(200_000 + rand.int_max(400_000) if large else rand.int_max(900))
			if large {big += 1}
			q := queries[rand.int_max(len(queries))]
			c.query, c.regex = q.q, q.regex
			c.repl = repls[rand.int_max(len(repls))]
			if !c.regex && strings.contains(c.repl, "$") {c.repl = "z"}
			place :: proc(n: int) -> int {return rand.int_max(n + 1)}
			n := len(c.src)
			c.cursor, c.anchor, c.top, c.back = place(n), place(n), place(n), place(n)
			c.filter = rand.int_max(2) == 0
			marks := make([dynamic]int, context.temp_allocator)
			if rand.int_max(3) == 0 {append(&marks, 0)}
			skip := 1 + rand.int_max(5) if !large else 200
			seen := 0
			for ch, i in c.src {
				if ch != '\n' {continue}
				seen += 1
				if seen % skip == 0 {append(&marks, i + 1)}
			}
			c.marks = marks[:]
			for &f in c.folds {if rand.int_max(3) > 0 {f = place(n) + 1}}
			if why := rm_compare(c); why != "" {
				wrong += 1
				if first == "" {first = fmt.aprintf(" -- first: run %d, %q (regex %v) -> %q in %d bytes %q: %s", run, c.query, c.regex, c.repl, n, c.src if n < 90 else "...", why)}
			}
		}
		rm_chk(bad, wrong == 0, fmt.tprintf("%d random replaces, %d of them in a text over 200 KB: %d differ%s", runs, big, wrong, first))
	}

	@(private = "file")
	rm_open :: proc(src, query, repl: string) -> ^Document {
		return rm_doc({src = src, query = query, repl = repl})
	}

	@(private = "file")
	rm_million :: proc(bad: ^int) {
		fmt.println("-- 2: a million matches --")
		N :: 1_000_000
		src := strings.repeat("2026-12-23 INFO request served, INFO\n", N)
		defer delete(src)
		d := rm_open(src, "INFO request", "WARNING")
		defer {doc_close(d);free(d)}
		before, _ := plat.process_memory()
		t := time.tick_now()
		r := find_replace_all_ex(d)
		took := time.duration_milliseconds(time.tick_since(t))
		after, _ := plat.process_memory()
		taken := after.private_bytes - before.private_bytes
		rm_chk(bad, taken < r.need + 8 << 20, fmt.tprintf("it takes no more memory than it says: %d MB of %d MB", taken >> 20, r.need >> 20))
		find_wait(d)
		length := len(src) - N * 5
		head := make([]u8, 40, context.temp_allocator)
		base.pt_read(&d.pt, length - 32, head)
		nodes := base.pt_piece_count(&d.pt)
		rm_chk(bad, r.why == .Done && r.complete && r.replaced == N && d.pt.length == length && find_total(d) == 0 && string(head[:32]) == "2026-12-23 WARNING served, INFO\n", fmt.tprintf("%s matches are replaced (%v), %d bytes, %q", count_text(r.replaced), r.why, d.pt.length, string(head[:32])))
		rm_chk(bad, nodes < 2000 && len(d.undo) == 1, fmt.tprintf("the text is %d parts, and it is %d undo step", nodes, len(d.undo)))
		fmt.printfln("  ---  %.0f ms, for a new text of %d MB", took, length >> 20)
		t = time.tick_now()
		doc_undo(d)
		back := time.duration_milliseconds(time.tick_since(t))
		rm_chk(bad, rm_text(d) == src, fmt.tprintf("one undo brings all of it back (%.0f ms)", back))
	}

	// The line index can finish while the new text is made. Its places are those of the old
	// text then, and no line number may come from them.
	@(private = "file")
	rm_index :: proc(bad: ^int) {
		fmt.println("-- 2b: the line index finishes in the middle of it --")
		src := strings.repeat("2026-12-23 INFO request served\n", 20_000)
		defer delete(src)
		d := rm_open(src, "INFO", "WARNING")
		defer {doc_close(d);free(d)}
		intrinsics.atomic_store(&d.idx.done, false)
		d.idx.ckpt_doc = false
		m := many_begin(d, 1 << 10, {})
		intrinsics.atomic_store(&d.idx.done, true)
		for i in 0 ..< 20_000 {many_edit(&m, i * 31 + 11, 4, transmute([]u8)string("WARNING"), 0)}
		ok, _ := many_end(&m)
		wrong, given := 0, 0
		for i in 0 ..< 20_000 {
			if got, exact := doc_line_no_at(d, i * 34); exact {
				given += 1
				if got != i {wrong += 1}
			}
		}
		rm_chk(bad, ok && wrong == 0 && doc_line_count(d) == 20_001, fmt.tprintf("%d line numbers are given, %d of them wrong", given, wrong))
	}

	@(private = "file")
	rm_no_room :: proc(bad: ^int) {
		fmt.println("-- 3: without room for it --")
		N :: 1_200_000
		src := strings.repeat("2026-12-23 INFO request served\n", N)
		defer delete(src)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		d := rm_open(src, "INFO", "WARNING")
		app_activate(&app, app_add(&app, d))
		plat.memory_free_test, plat.memory_total_test = 1 << 30 + 1 << 20, 16 << 30
		defer plat.memory_free_test = -1
		chunks, used, state := len(d.pt.add_chunks), d.pt.add_used, d.state_id
		command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
		same := d.pt.length == len(src) && len(d.undo) == 0 && d.state_id == state && len(d.pt.add_chunks) == chunks && d.pt.add_used == used
		rm_chk(bad, same && strings.contains(app.notice, "not enough memory to replace 1,200,000 matches") && strings.contains(app.notice, "Nothing was changed"), fmt.tprintf("nothing is changed, and it says why: %q", app.notice))
		// With room for it the same press does it.
		plat.memory_free_test = 8 << 30
		command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
		rm_chk(bad, len(d.undo) == 1 && d.pt.length == len(src) + 3 * N, fmt.tprintf("with room for it: %q", app.notice))
	}

	// The memory of a Replace all that was undone, when nothing can bring it back.
	@(private = "file")
	rm_memory :: proc(bad: ^int) {
		fmt.println("-- 2c: the memory of an undone Replace all --")
		src := strings.repeat("2026-12-23 INFO request served, INFO\n", 600_000)
		defer delete(src)
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		d := rm_open(src, "INFO", "W")
		app_activate(&app, app_add(&app, d))
		arena :: proc(d: ^Document) -> int {return base.pt_arena_bytes(&d.pt) >> 20}
		find_replace_all_ex(d)
		find_wait(d)
		after := rm_text(d)
		full := arena(d)
		doc_undo(d)
		find_wait(d)
		find_all_tick(&app)
		kept := arena(d)
		doc_redo(d)
		redone := rm_text(d) == after
		doc_undo(d)
		find_wait(d)
		// Something else is done: there is no redo. A worker still reads.
		d.cursor, d.anchor = 0, 0
		doc_insert_text(d, transmute([]u8)string("x"))
		find_wait(d)
		intrinsics.atomic_store(&d.search.done, false)
		find_all_tick(&app)
		waits := arena(d)
		intrinsics.atomic_store(&d.search.done, true)
		find_all_tick(&app)
		left := arena(d)
		ok := rm_text(d)[1:] == src
		doc_undo(d)
		ok = ok && rm_text(d) == src
		doc_redo(d)
		ok = ok && rm_text(d)[1:] == src
		rm_chk(bad, full >= 16 && kept == full && redone && waits == full && left <= 2 && ok, fmt.tprintf("%d MB for it, %d after the undo, %d while a worker reads, %d MB when its redo is gone; redo %v, texts whole %v", full, kept, waits, left, redone, ok))
	}

	// The text of an older Replace all that only the history names is not given back.
	@(private = "file")
	rm_memory_history :: proc(bad: ^int) {
		src := strings.repeat("2026-12-23 INFO request served, INFO\n", 300_000)
		defer delete(src)
		d := rm_open(src, "2026", "one")
		defer {doc_close(d);free(d)}
		again :: proc(d: ^Document, query, repl: string) -> string {
			clear(&d.find.query)
			clear(&d.find.replace)
			append(&d.find.query, query)
			append(&d.find.replace, repl)
			find_recompute(d)
			find_wait(d)
			find_replace_all_ex(d)
			find_wait(d)
			return rm_text(d)
		}
		one := again(d, "2026", "one")
		two := again(d, "INFO", "W")
		_ = again(d, "served", "done")
		full := base.pt_arena_bytes(&d.pt)
		doc_undo(d)
		d.cursor, d.anchor = 0, 0
		doc_insert_text(d, transmute([]u8)string("x"))
		find_wait(d)
		doc_arena_tick(d)
		left := base.pt_arena_bytes(&d.pt)
		ok := rm_text(d)[1:] == two
		doc_undo(d)
		doc_undo(d)
		ok = ok && rm_text(d) == one
		doc_undo(d)
		ok = ok && rm_text(d) == src
		doc_redo(d)
		doc_redo(d)
		ok = ok && rm_text(d) == two
		rm_chk(bad, ok && left < full - 6 << 20, fmt.tprintf("three Replace alls, the last one undone: %d MB, then %d MB, and every step of the history is whole (%v)", full >> 20, left >> 20, ok))
	}

	// Write the file and open it. A scanner can hold a file that is a moment old: then the
	// open fails, or takes another way than the test is about, and it is tried again.
	@(private = "file")
	rm_opened :: proc(path, src: string, from_file: bool) -> ^Document {
		for n := 0; ; n += 1 {
			_ = os.write_entire_file(path, src)
			d := new(Document)
			if doc_open_into(d, path) && doc_is_file_backed(d) == from_file || n == 100 {return d}
			doc_close(d)
			free(d)
			time.sleep(50 * time.Millisecond)
		}
	}

	// A file that another program holds and does not share is not a file that changed.
	@(private = "file")
	rm_locked :: proc(bad: ^int) {
		fmt.println("-- 3b: a file that another program holds --")
		src := strings.repeat("2026-12-23 INFO request served, and a line that is longer\n", 400_000)
		defer delete(src)
		path := tf_path("held.log")
		defer {os.remove(path);delete(path)}
		app: App
		menu_init(&app.menu)
		app.settings = settings_default()
		defer app_destroy(&app)
		d := rm_opened(path, src, true)
		doc_index_start(d)
		for !doc_index_done(d) || doc_hashes_pending(d) {time.sleep(time.Millisecond)}
		app_activate(&app, app_add(&app, d))
		append(&d.find.query, "INFO")
		append(&d.find.replace, "WARNING")
		find_open(d, true, true)
		find_wait(d)
		held, ok := plat.file_hold(path, true)
		for t := time.tick_now(); !ok && time.duration_seconds(time.tick_since(t)) < 5; { // its own handle closes when it is idle
			plat.file_source_trim(d.fsrc)
			time.sleep(20 * time.Millisecond)
			held, ok = plat.file_hold(path, true)
		}
		r := find_replace_all_ex(d)
		says := replace_faulted_text(d)
		plat.file_hold_release(&held)
		rm_chk(bad, doc_is_file_backed(d) && ok && r.why == .Faulted && says == "Nothing was replaced. Another program has the file open and does not share it.", fmt.tprintf("held: %v, and it says %q", r.why, says))
		d.pt.fault = false
		r = find_replace_all_ex(d)
		rm_chk(bad, r.why == .Done && r.replaced == 400_000, fmt.tprintf("let go: %d are replaced", r.replaced))
	}

	// What the person does while it waits, and what they are told. "": no word at all.
	@(private = "file")
	Rm_Owed :: struct {
		what, says: string,
	}

	@(private = "file")
	rm_owed :: proc(bad: ^int) {
		fmt.println("-- 4: pressed while the search still runs --")
		src := strings.repeat("2026-12-23 INFO request served\n", 400_000)
		defer delete(src)
		cases := [?]Rm_Owed {
			{"it waits", "Replaced 400,000 matches."},
			{"typing in the text", REPLACE_ENDED_TEXT},
			{"another search text", REPLACE_ENDED_FIELDS},
			{"another replacement", REPLACE_ENDED_FIELDS},
			{"an empty replacement", REPLACE_ENDED_FIELDS},
			{"another option", REPLACE_ENDED_FIELDS},
			{"all tabs", REPLACE_ENDED_FIELDS},
			{"another tab", REPLACE_ENDED_TAB},
			{"a reload", REPLACE_ENDED_TEXT},
			{"a line added to the file", "Replaced 400,000 matches."},
			{"the card is closed", ""},
		}
		for c in cases {
			app: App
			menu_init(&app.menu)
			app.settings = settings_default()
			path := tf_path("owed.log")
			defer {os.remove(path);delete(path)}
			d := rm_opened(path, src, false)
			doc_index_start(d)
			for !doc_index_done(d) || doc_hashes_pending(d) {time.sleep(time.Millisecond)}
			append(&d.find.query, "INFO")
			append(&d.find.replace, "WARNING")
			d.find.case_sens = true
			find_open(d, true, true)
			find_wait(d)
			slot := app_add(&app, d)
			app_activate(&app, slot)
			find_recompute(d)
			// As while the worker is at it: nothing says that it is done.
			for !intrinsics.atomic_load(&d.search.done) {time.sleep(time.Millisecond)}
			intrinsics.atomic_store(&d.search.done, false)
			command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
			waits := d.find.owed.on && len(d.undo) == 0 && app.notice == REPLACE_OWED_NOTE
			find_merge(d)
			find_all_tick(&app)
			waits = waits && d.find.owed.on && len(d.undo) == 0
			intrinsics.atomic_store(&d.search.done, true)
			steps := 0
			switch c.what {
			case "typing in the text":
				d.cursor, d.anchor = 0, 0
				doc_insert_text(d, transmute([]u8)string("x"))
				steps = 1
			case "another search text":
				find_input_rune(d, 'R')
			case "another replacement":
				d.find.field = 1
				find_input_rune(d, 'S')
			case "an empty replacement":
				d.find.field = 1
				find_field_select_all(d)
				find_backspace(d)
			case "another option":
				find_toggle_word(d)
			case "all tabs":
				o := new(Document)
				doc_new_into(o)
				app_add(&app, o)
				app.find_all = true
			case "another tab":
				o := new(Document)
				doc_new_into(o)
				app_activate(&app, app_add(&app, o))
			case "a reload":
				doc_reload(d)
			case "a line added to the file":
				tf_append(path, transmute([]u8)string("a line without it\n"))
				for n, had := 0, d.pt.length; n < 100 && d.pt.length == had; n += 1 { // the scanner again
					if n > 0 {time.sleep(50 * time.Millisecond)}
					doc_take_disk_change(d, plat.file_stamp(path), nil)
				}
			case "the card is closed":
				find_close(d)
			}
			for _ in 0 ..< 3 {
				if d.find.active {find_wait(d)}
				find_all_tick(&app)
			}
			app_activate(&app, slot) // a notice shows with its tab
			says := app.notice
			replaced := len(d.undo) == steps + 1
			rm_chk(bad, waits && replaced == strings.has_prefix(c.says, "Replaced") && says == c.says && !d.find.owed.on, fmt.tprintf("%s: %s, and it says %q (want %q)", c.what, "all are replaced" if replaced else "nothing is replaced", says, c.says))
			find_all_stop(&app)
			app_destroy(&app)
		}
	}

	// Esc in the middle of a long replace, of all matches and of one: nothing is changed.
	@(private = "file")
	rm_stopped :: proc(bad: ^int) {
		defer g_test_replace_stop = false
		for c in ([]Rm_Case{{src = strings.repeat("a line\n", 5000, context.temp_allocator), query = "line", repl = "x"}, {src = strings.repeat("ab", 3000, context.temp_allocator), query = "(.{1,3})+", repl = "$1", regex = true}}) {
			d := rm_doc(c)
			d.find.current = 0
			caret, steps, state := d.cursor, len(d.undo), d.state_id
			g_test_replace_stop = true
			r := find_replace_all_ex(d)
			said := replace_refused_text(d, r)
			same := rm_text(d) == c.src && d.cursor == caret && len(d.undo) == steps && d.state_id == state
			if c.regex {
				find_replace_current(d)
				same = same && rm_text(d) == c.src && len(d.undo) == steps
			}
			g_test_replace_stop = false
			after := find_replace_all_ex(d)
			rm_chk(bad, r.why == .Stopped && r.replaced == 0 && same && said != "" && after.why == .Done && rm_text(d) != c.src, fmt.tprintf("%q: stopped (%v), nothing is changed (%v), %q; the next one runs (%v)", c.query, r.why, same, said, after.why))
			doc_close(d)
			free(d)
		}
	}

	replace_many_test :: proc() -> (bad: int) {
		rand.reset(11)
		rm_stopped(&bad)
		rm_same(&bad, 1500)
		rm_million(&bad)
		rm_index(&bad)
		rm_memory(&bad)
		rm_memory_history(&bad)
		rm_no_room(&bad)
		rm_locked(&bad)
		rm_owed(&bad)
		return
	}
}
