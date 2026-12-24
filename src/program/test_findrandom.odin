#+build-project-name !product
// Layer: program -- `findrandomtest`: Find, the filter, Replace, Undo and typing in random
// order, against a MODEL of the text. 400 runs, each with its own seed, over two tabs.
//
// The model is a plain string and two lists of texts, and it knows five rules, stated here
// and not read from the program:
//
//   - Replace changes one thing: the bytes that the view showed as the selected match, and
//     only when they are the search text. With no such selection it changes nothing. Then
//     the next match below is the selected one, or none is.
//   - Replace all changes every match, leftmost first, none twice.
//   - From Find (a field, the list, the notice's button) an undo takes back the newest
//     change only when that is a replace, and then it does take it back.
//   - From the text it takes back the newest change, whatever it is.
//   - What is typed is one step for as long as it goes on. It is over when the caret goes
//     somewhere else, also when it comes back (a click, a step in Find), and when another
//     tab comes to the front.
//
// After every action the text of both tabs is compared, byte for byte, and the number of
// their steps. FR_SEED moves the seeds, for more runs than the 400. The dispatch arm is
// in test_modes.odin.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	FR_RUNS :: 400
	@(private = "file")
	FR_STEPS :: 160

	@(private = "file")
	Fr_Step :: struct {
		before, after: string, // heap
		replace:       bool,
		id:            int, // unique, for the notice
	}

	@(private = "file")
	Fr_Tab :: struct {
		d:          ^Document,
		text:       string, // heap
		undo, redo: [dynamic]Fr_Step,
		typed_end:  int, // the caret is where the typing left it; -1: what comes is another step
	}

	@(private = "file")
	Fr_Op :: enum {
		Find,
		Replace_Row,
		Filter,
		Query,
		Bad_Query,
		With,
		Next,
		Prev,
		One_Button,
		One_Enter,
		One_From_List,
		All,
		All_Tabs,
		Undo,
		Redo,
		Undo_Many,
		Notice_Undo,
		Type_Text,
		Type_List,
		Click_Text,
		Click_List,
		Click_Field,
		Escape,
		End,
		Other_Tab,
	}

	@(private = "file")
	Fr :: struct {
		app:     App,
		tabs:    [2]Fr_Tab,
		noticed: [2]int, // the replace that the notice speaks of, in each tab (0: none)
		ids:     int,
		counts:  [Fr_Op]int,
		typed, ones, alls, undone, redone: int, // text changes, by what made them
		log:     [dynamic]string, // of this run
		why:     string,
	}

	@(private = "file")
	fr_text :: proc(d: ^Document) -> string {return strings.clone(doc_debug_string(d), context.temp_allocator)}

	@(private = "file")
	fr_cur :: proc(r: ^Fr) -> ^Fr_Tab {
		d := app_active(&r.app)
		return &r.tabs[0] if r.tabs[0].d == d else &r.tabs[1]
	}

	@(private = "file")
	fr_fail :: proc(r: ^Fr, s: string) {if r.why == "" {r.why = strings.clone(s)}}

	@(private = "file")
	fr_settle :: proc(r: ^Fr) {
		for t in r.tabs {if t.d.find.active {find_wait(t.d)}}
		find_all_tick(&r.app)
		notice_tick(&r.app, false)
	}

	@(private = "file")
	fr_press :: proc(r: ^Fr, k: plat.Key, ctrl := false, shift := false) {
		ev := plat.Key_Event{key = k, ctrl = ctrl, shift = shift}
		k := key_route(&r.app, app_active(&r.app), ev, 20)
		if !k.consumed && k.cmd != .None {command_dispatch(k.cmd, ev, &r.app, nil, nil, 20)}
	}

	// As main()'s loop hands a character out.
	@(private = "file")
	fr_chars :: proc(r: ^Fr, s: string) {
		for c in s {
			d := app_active(&r.app)
			if d.find.active && !find_text_has_keys(d) {find_input_rune(d, c)} else {editor_input_rune(&r.app, d, nil, c)}
		}
	}

	@(private = "file")
	fr_clear :: proc(l: ^[dynamic]Fr_Step) {
		for s in l {
			delete(s.before)
			delete(s.after)
		}
		clear(l)
	}

	// The model's text of `t` becomes `now`, by a new change.
	@(private = "file")
	fr_change :: proc(r: ^Fr, t: ^Fr_Tab, now: string, replace: bool, joins := false) -> int {
		now := strings.clone(now, context.temp_allocator) // it can be t.text itself
		fr_clear(&t.redo)
		n := len(t.undo)
		if joins && n > 0 {
			delete(t.undo[n - 1].after)
			t.undo[n - 1].after = strings.clone(now)
		} else {
			r.ids += 1
			append(&t.undo, Fr_Step{strings.clone(t.text), strings.clone(now), replace, r.ids})
		}
		delete(t.text)
		t.text = strings.clone(now)
		if replace {t.typed_end = -1}
		return r.ids
	}

	@(private = "file")
	fr_walk :: proc(t: ^Fr_Tab, redo: bool) {
		from, to := &t.undo, &t.redo
		if redo {from, to = to, from}
		s := pop(from)
		append(to, s)
		delete(t.text)
		t.text = strings.clone(s.after if redo else s.before)
		t.typed_end = -1
	}

	@(private = "file")
	fr_replace_all :: proc(s, q, with: string) -> string {
		if q == "" {return s}
		out, _ := strings.replace_all(s, q, with, context.temp_allocator)
		return out
	}

	// Ctrl+Z or Ctrl+Y where the keyboard is.
	@(private = "file")
	fr_undo :: proc(r: ^Fr, redo: bool) {
		t := fr_cur(r)
		d := t.d
		steps := &t.redo if redo else &t.undo
		in_find := d.find.active && !find_text_has_keys(d)
		in_list := find_list_has_keys(d)
		q, w := strings.clone(string(d.find.query[:]), context.temp_allocator), strings.clone(string(d.find.replace[:]), context.temp_allocator)
		steps_of :: proc(d: ^Document) -> int {return len(d.find.history.undo)}
		had := steps_of(d)
		fr_press(r, .Y if redo else .Z, ctrl = true)
		top := len(steps) > 0
		if !in_find {
			if top {
				fr_walk(t, redo)
				if redo {r.redone += 1} else {r.undone += 1}
			}
			return
		}
		// By the number of steps as well: the same word typed over itself is a step that
		// changes no letter.
		fields := string(d.find.query[:]) != q || string(d.find.replace[:]) != w || steps_of(d) != had
		changed := fr_text(d) != t.text
		is_replace := top && steps[len(steps) - 1].replace
		switch {
		case changed && fields:
			fr_fail(r, "one key changed the text and a field")
		case fields && in_list:
			fr_fail(r, "a key in the list changed a field")
		case fields:
		case is_replace && steps[len(steps) - 1].before != steps[len(steps) - 1].after:
			// It must go, and the comparison after this step says whether it did.
			fr_walk(t, redo)
			if redo {r.redone += 1} else {r.undone += 1}
		case is_replace: // it changed no byte: gone or not, the text is the same
			fr_walk(t, redo)
		}
	}

	// One press that replaces one match, however it is made.
	@(private = "file")
	fr_one :: proc(r: ^Fr, press: proc(r: ^Fr)) {
		t := fr_cur(r)
		d := t.d
		q := strings.clone(string(d.find.query[:]), context.temp_allocator)
		with := string(d.find.replace[:])
		lo, hi := doc_view_sel_range(d)
		shown := d.find.active && d.find.replace_mode && q != "" && !d.find.bad && find_sel_is_current(d) && hi - lo == len(q) && hi <= len(t.text) && t.text[lo:hi] == q
		now := strings.concatenate({t.text[:lo], with, t.text[hi:]}, context.temp_allocator) if shown else t.text
		press(r)
		if !shown {return}
		_ = fr_change(r, t, now, true)
		r.ones += 1
		// The next one is the first below what was written; below the last there is none.
		find_wait(d)
		at := lo + len(with)
		next := strings.index(now[at:], q)
		if next >= 0 {next += at}
		is := -1
		if find_sel_is_current(d) {is, _ = doc_view_sel_range(d)}
		if is != next {fr_fail(r, fmt.tprintf("after the replace at %d the current match is the one at %d, the next one below is at %d", lo, is, next))}
	}

	@(private = "file")
	fr_all_one :: proc(r: ^Fr, i: int) -> bool {
		t := &r.tabs[i]
		src := &app_active(&r.app).find
		q := string(src.query[:])
		if q == "" || !strings.contains(t.text, q) {return false}
		now := fr_replace_all(t.text, q, string(src.replace[:]))
		r.noticed[i] = fr_change(r, t, now, true)
		r.alls += 1
		return true
	}

	// A click in the text. A caret that goes somewhere else ends the run of typing, in the
	// program (set_cursor, which is doc.odin's own) and in the model.
	@(private = "file")
	fr_click :: proc(t: ^Fr_Tab, at: int) {
		if at != t.d.cursor {
			doc_run_end(t.d)
			t.typed_end = -1
		}
		t.d.cursor, t.d.anchor = at, at
	}

	@(private = "file")
	fr_field :: proc(r: ^Fr, field: int, s: string) {
		d := app_active(&r.app)
		find_give_field_keys(d, field)
		find_field_select_all(d)
		if s == "" {find_backspace(d)} else {fr_chars(r, s)}
	}

	@(private = "file")
	fr_step :: proc(r: ^Fr, op: Fr_Op) {
		t := fr_cur(r)
		d := t.d
		r.counts[op] += 1
		QUERIES := [?]string{"ab", "a", "ba", "x", "ab ", "aba", "yy", "q", "zz"}
		// Lower case only: the search does not look at the case, and the model does.
		WITH := [?]string{"", "kk", "ab", "aab", "long text", "x", "abab"}
		switch op {
		case .Find:
			fr_press(r, .F, ctrl = true)
		case .Replace_Row:
			fr_press(r, .H, ctrl = true)
		case .Filter:
			fr_press(r, .L, ctrl = true)
		case .Query:
			if d.find.active {fr_field(r, 0, rand.choice(QUERIES[:]))}
		case .Bad_Query:
			if d.find.active {
				if !d.find.regex {find_toggle_regex(d)}
				fr_field(r, 0, "ab(" if rand.int_max(2) == 0 else "ab")
				if string(d.find.query[:]) == "ab" && rand.int_max(2) == 0 {find_toggle_regex(d)}
			}
		case .With:
			if d.find.active && d.find.replace_mode {fr_field(r, 1, rand.choice(WITH[:]))}
		case .Next:
			fr_press(r, .F3)
		case .Prev:
			fr_press(r, .F3, shift = true)
		case .One_Button:
			if d.find.active && !find_list_has_keys(d) {
				fr_one(r, proc(r: ^Fr) {command_dispatch(.Find_Replace_One, {}, &r.app, nil, nil, 20)})
			}
		case .One_Enter:
			if d.find.active && d.find.replace_mode {
				find_give_field_keys(d, 1)
				fr_one(r, proc(r: ^Fr) {fr_press(r, .Enter)})
			}
		case .One_From_List:
			// The button pressed while the list has the keyboard (frame_find_press).
			if find_list_has_keys(d) {
				find_give_field_keys(d, 1)
				fr_one(r, proc(r: ^Fr) {command_dispatch(.Find_Replace_One, {}, &r.app, nil, nil, 20)})
			}
		case .All:
			run := d.find.active && d.find.replace_mode && !d.find.bad && !find_list_has_keys(d)
			if !run || len(d.find.query) == 0 {return}
			r.noticed = {}
			command_dispatch(.Find_Replace_All, {}, &r.app, nil, nil, 20)
			_ = fr_all_one(r, 0 if t == &r.tabs[0] else 1)
		case .All_Tabs:
			if !d.find.active || !d.find.replace_mode || d.find.bad || len(d.find.query) == 0 {return}
			fr_settle(r)
			r.noticed = {}
			for i in 0 ..< 2 {_ = fr_all_one(r, i)}
			replace_all_tabs_run(&r.app, nil)
		case .Undo:
			fr_undo(r, false)
		case .Redo:
			fr_undo(r, true)
		case .Undo_Many:
			for _ in 0 ..< 1 + rand.int_max(12) {
				fr_undo(r, false)
				fr_settle(r)
				if fr_text(d) != t.text {return}
			}
		case .Notice_Undo:
			offered := false
			for k in 0 ..< r.app.notice_n_acts {if r.app.notice != "" && r.app.notice_acts[k].cmd == .Replace_Undo {offered = true}}
			hit := false
			for &tab, i in r.tabs {
				n := len(tab.undo)
				if r.noticed[i] == 0 || n == 0 || tab.undo[n - 1].id != r.noticed[i] {continue}
				hit = true
				if offered {
					fr_walk(&tab, false)
					r.undone += 1
				}
			}
			if offered && !hit {fr_fail(r, "the notice offers an Undo with nothing of its own to undo")}
			if offered {command_dispatch(.Replace_Undo, {}, &r.app, nil, nil, 20)}
		case .Type_Text:
			if d.find.active {
				if d.filter && doc_filtering(d) {return}
				find_give_text_keys(d)
			}
			// One in four goes on where the typing was: a coincidence is too rare.
			at := t.typed_end if t.typed_end >= 0 && rand.int_max(4) == 0 else rand.int_max(len(t.text) + 1)
			fr_click(t, at)
			joins := at == t.typed_end
			s := rand.choice([]string{"n", "ab", "x y", "new line"})
			fr_chars(r, s)
			now := strings.concatenate({t.text[:at], s, t.text[at:]}, context.temp_allocator)
			_ = fr_change(r, t, now, false, joins)
			t.typed_end = at + len(s)
			r.typed += 1
		case .Type_List:
			if filter_focus_list(d) {
				w := strings.clone(string(d.find.replace[:]), context.temp_allocator)
				fr_chars(r, "b")
				if string(d.find.replace[:]) != w {fr_fail(r, "a letter typed in the list went to the replacement")}
			}
		case .Click_Text:
			if d.find.active && !doc_filtering(d) {
				find_give_text_keys(d)
				fr_click(t, rand.int_max(len(t.text) + 1))
			}
		case .Click_List:
			if filter_list_takes_keys(d) {
				row, _ := filter_row_at(d, rand.int_max(filter_row_count(d)))
				filter_sel_set(d, row.line_start, false)
				d.fsel.focus = true
			}
		case .Click_Field:
			if d.find.active {find_give_field_keys(d, rand.int_max(2) if find_replace_row(d) else 0)}
		case .Escape:
			fr_press(r, .Escape)
		case .End:
			if d.find.active {command_dispatch(.Find_Close, {}, &r.app, nil, nil, 20)}
		case .Other_Tab:
			app_activate(&r.app, 1 - r.app.active)
			t.typed_end = -1
		}
	}

	@(private = "file")
	fr_source :: proc() -> string {
		sb := strings.builder_make(context.temp_allocator)
		WORDS := [?]string{"ab", "ba", "aba", "x", "yy", "plain", "ab ab", "q"}
		for i in 0 ..< 4 + rand.int_max(24) {
			for _ in 0 ..< rand.int_max(5) {
				strings.write_string(&sb, rand.choice(WORDS[:]))
				strings.write_byte(&sb, ' ')
			}
			strings.write_byte(&sb, '\n')
		}
		return strings.to_string(sb)
	}

	// The short sequences behind a run that failed, each by itself: typed, something, typed on
	// in the same place. Two steps; Find takes neither; the text takes one, then the other.
	@(private = "file")
	fr_fixed_part :: proc() -> (bad: int) {
		Between :: enum {Nothing, Other_Tab, Find_Steps, Find_Selects}
		for b in Between {
			r := new(Fr)
			menu_init(&r.app.menu)
			r.app.settings = settings_default()
			for &t, i in r.tabs {
				t.d = new(Document)
				t.d^ = doc_from_content(transmute([]u8)strings.clone(" ab ab\n"), "one.txt" if i == 0 else "two.txt", .UTF8)
				app_activate(&r.app, app_add(&r.app, t.d))
			}
			app_activate(&r.app, 0)
			d := r.tabs[0].d
			find_open(d, false, true)
			fr_field(r, 0, "ab")
			find_wait(d)
			find_give_text_keys(d)
			d.cursor, d.anchor = 0, 0
			fr_chars(r, "ab")
			switch b {
			case .Nothing:
			case .Other_Tab:
				app_activate(&r.app, 1)
				app_activate(&r.app, 0)
			case .Find_Steps: // to the next match and back to the one that was typed
				find_wait(d)
				fr_press(r, .F3)
				fr_press(r, .F3, shift = true)
				fr_press(r, .Right) // its end, where the typing was
			case .Find_Selects: // the match before the caret is what was typed: the caret stays
				find_wait(d)
				fr_press(r, .F3, shift = true)
				fr_press(r, .Right)
			}
			at := d.cursor
			fr_chars(r, "cd")
			typed := fr_text(d)
			find_give_field_keys(d, 0)
			for _ in 0 ..< 4 {fr_press(r, .Z, ctrl = true)}
			kept := fr_text(d)
			find_give_text_keys(d)
			fr_press(r, .Z, ctrl = true)
			one := fr_text(d)
			fr_press(r, .Z, ctrl = true)
			two := fr_text(d)
			want := " ab ab\n" if b == .Nothing else "ab ab ab\n"
			ok := at == 2 && typed == "abcd ab ab\n" && kept == typed && one == want && two == " ab ab\n"
			fmt.printfln("  %-4s typed \"ab\", %v, typed \"cd\" behind it: Ctrl+Z in Find leaves %q, in the text %q, then %q", "ok" if ok else "FAIL", b, kept, one, two)
			if !ok {bad += 1}
			app_destroy(&r.app)
			free(r)
		}
		return
	}

	find_random_test :: proc() -> (bad: int) {
		fmt.println("findrandomtest:")
		g_theme = theme_dark()
		bad += fr_fixed_part()
		first := 0
		if n, ok := strconv.parse_int(os.get_env("FR_SEED", context.temp_allocator)); ok {first = n}
		total: Fr
		failed := 0
		t0 := time.tick_now()
		for run in 0 ..< FR_RUNS {
			state := rand.create(u64(first + run) + 1)
			context.random_generator = rand.default_random_generator(&state)
			r := new(Fr)
			menu_init(&r.app.menu)
			r.app.settings = settings_default()
			for &t, i in r.tabs {
				src := fr_source()
				t.text = strings.clone(src)
				t.typed_end = -1
				c := make([]u8, len(src))
				copy(c, src)
				t.d = new(Document)
				t.d^ = doc_from_content(c, "one.txt" if i == 0 else "two.txt", .UTF8)
				t.d.view_rows = 8
				app_activate(&r.app, app_add(&r.app, t.d)) // which starts the line index
				for !doc_index_done(t.d) {time.sleep(time.Millisecond)}
			}
			app_activate(&r.app, 0)
			for n in 0 ..< FR_STEPS {
				op := Fr_Op(rand.int_max(len(Fr_Op)))
				if rand.int_max(3) == 0 {
					// One replace after another, with steps between: the most ways to go wrong.
					op = rand.choice([]Fr_Op{.One_Button, .One_Enter, .One_From_List, .Click_List, .Next, .Replace_Row, .Query})
				}
				if n == 0 {op = .Filter if run % 2 == 0 else .Find}
				if n == 1 {op = .Query}
				if n == 2 {op = .Replace_Row}
				if n == 3 {op = .With}
				d := app_active(&r.app)
				append(&r.log, fmt.aprintf("%v", op))
				fr_step(r, op)
				fr_settle(r)
				for &t, i in r.tabs {
					if got := fr_text(t.d); got != t.text {
						fr_fail(r, fmt.tprintf("tab %d holds %q, the model %q", i + 1, got[:min(60, len(got))], t.text[:min(60, len(t.text))]))
					}
					if len(t.d.undo) != len(t.undo) || len(t.d.redo) != len(t.redo) {
						fr_fail(r, fmt.tprintf("tab %d has %d steps back and %d forward, the model %d and %d", i + 1, len(t.d.undo), len(t.d.redo), len(t.undo), len(t.redo)))
					}
					// Seen, not computed: a step in Find moves the caret too.
					if t.d.cursor != t.typed_end || t.d.anchor != t.typed_end {t.typed_end = -1}
				}
				if r.why != "" {
					failed += 1
					if failed <= 6 {
						from := max(0, len(r.log) - 14)
						fmt.printfln("  FAIL seed %d, step %d, %v (find %v, filter %v, field %d, list %v): %s", first + run, n, op, d.find.active, d.filter, d.find.field, d.fsel.focus, r.why)
						fmt.printfln("       the last ones: %s", strings.join(r.log[from:], " ", context.temp_allocator))
					}
					break
				}
				free_all(context.temp_allocator)
			}
			for op in Fr_Op {total.counts[op] += r.counts[op]}
			total.typed += r.typed
			total.ones += r.ones
			total.alls += r.alls
			total.undone += r.undone
			total.redone += r.redone
			for &t in r.tabs {
				fr_clear(&t.undo)
				fr_clear(&t.redo)
				delete(t.undo)
				delete(t.redo)
				delete(t.text)
			}
			for s in r.log {delete(s)}
			delete(r.log)
			delete(r.why)
			app_destroy(&r.app)
			free(r)
			free_all(context.temp_allocator)
		}
		changes := total.typed + total.ones + total.alls + total.undone + total.redone
		fmt.printfln("  %-4s %d of %d runs of %d actions went as the model says", "ok" if failed == 0 else "FAIL", FR_RUNS - failed, FR_RUNS, FR_STEPS)
		// Not a rule of the program: a mix that hardly changes a text proves nothing.
		enough := total.typed > 800 && total.ones > 800 && total.alls > 800 && total.undone > 800 && total.redone > 150
		fmt.printfln("  %-4s %d text changes: %d typed, %d replaced one, %d replaced all, %d undone, %d made again (%.1f s)", "ok" if enough || failed > 0 else "FAIL", changes, total.typed, total.ones, total.alls, total.undone, total.redone, time.duration_seconds(time.tick_since(t0)))
		if failed > 0 {bad += 1}
		if failed == 0 && !enough {bad += 1}
		return
	}
}
