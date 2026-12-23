// Layer: program -- `filterbartest` (filter bar design, 2026-12-23): the parts of Find
// and of the filter bar that have one right answer without a person at the keyboard.
//
//   1. the words: counts in threes and right for one, each state of the search, and that
//      the field, the bar and the list never say two different things;
//   2. a list with NO lines through every procedure that reads the rows;
//   3. a regex that does not compile keeps the last good result, also over an edit and
//      an append, and refuses a replace;
//   4. Ctrl+Z: the last action first, over the fields and the text;
//   5. the seam, in real frames: every glyph of the bar lies in the box of the control
//      it belongs to, at 4 scales and 5 widths, and one caret shows;
//   6. nothing in the bar moves while the numbers grow;
//   7. Replace again and again: one press, one match, from where the last one was, and
//      a stop at the end; Undo takes back the replace it names and never what was typed;
//   8. where the keyboard, the list's place and the text's place go.
//
// Who has the keyboard after which key and press is main()'s loop, so it is tested there:
// tools/drive/filterbartest.py. The dispatch arm is in test_modes.odin.
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import plat "src:platform"
import ui "src:ui"

when NEWTPAD_TESTS {

	@(private = "file")
	fb_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	fb_eq :: proc(bad: ^int, got, want, what: string) {
		fb_chk(bad, got == want, fmt.tprintf("%s: %q%s", what, got, "" if got == want else fmt.tprintf(" (want %q)", want)))
	}

	@(private = "file")
	fb_app :: proc(app: ^App) {
		menu_init(&app.menu)
		app.settings = settings_default()
	}

	@(private = "file")
	fb_doc :: proc(app: ^App, src: string, name := "bar.log") -> ^Document {
		c := make([]u8, len(src))
		copy(c, transmute([]u8)src)
		d := new(Document)
		d^ = doc_from_content(c, name, .UTF8)
		d.wrap = false
		app_activate(app, app_add(app, d))
		for !doc_index_done(d) {time.sleep(time.Millisecond)}
		return d
	}

	// `n` lines, every `every`-th one an ERROR line.
	@(private = "file")
	fb_log :: proc(n, every: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< n {
			if i > 0 {strings.write_byte(&sb, '\n')}
			fmt.sbprintf(&sb, "%s line %d", "ERROR" if i % every == 1 else "info", i)
		}
		return strings.to_string(sb)
	}

	@(private = "file")
	fb_type :: proc(d: ^Document, s: string) {
		for r in s {find_input_rune(d, r)}
		find_wait(d)
	}

	@(private = "file")
	fb_text :: proc(d: ^Document) -> string {return strings.clone(doc_debug_string(d), context.temp_allocator)}

	filter_bar_test :: proc() -> (bad: int) {
		fmt.println("filterbartest:")
		g_theme = theme_dark()
		bad += fb_words_part()
		bad += fb_states_part()
		bad += fb_zero_part()
		bad += fb_regex_part()
		bad += fb_undo_part()
		bad += fb_undo_order_part()
		bad += fb_tabs_part()
		bad += fb_step_part()
		bad += fb_replace_run_part()
		bad += fb_undo_named_part()
		bad += fb_undo_file_part()
		bad += fb_undo_ends_part()
		bad += fb_from_here_part()
		bad += fb_list_letters_part()
		bad += fb_view_part()
		bad += fb_buttons_part()
		bad += fb_place_part()
		bad += fb_leave_part()
		bad += fb_old_list_part()
		bad += fb_seam_part()
		bad += fb_still_part()
		return
	}

	// --- 1. the words -----------------------------------------------------------------
	@(private = "file")
	fb_words_part :: proc() -> (bad: int) {
		fmt.println("-- a count is written in threes, and one is one --")
		for c in ([]struct {n: int, s: string}{{0, "0"}, {7, "7"}, {999, "999"}, {1000, "1,000"}, {12345, "12,345"}, {100_000, "100,000"}, {1_234_567, "1,234,567"}, {-1234, "-1,234"}}) {
			if count_text(c.n) != c.s {fb_eq(&bad, count_text(c.n), c.s, fmt.tprintf("count_text(%d)", c.n))}
		}
		fb_eq(&bad, count_text(1_234_567), "1,234,567", "1234567")
		fb_eq(&bad, count_lines(1), "1 line", "one line")
		fb_eq(&bad, count_lines(0), "0 lines", "no line")
		fb_eq(&bad, find_count_words(-1, 1, false), "1 match", "one match, none current")
		fb_eq(&bad, find_count_words(-1, 160, false), "160 matches", "no current match is not \"0 of 160\"")
		fb_eq(&bad, find_count_words(1233, 100_000, true), "1,234 of 100,000+", "a capped count")
		fb_eq(&bad, filter_gap_label(.Hidden, 1), "1 line hidden", "a gap of one")
		fb_eq(&bad, filter_gap_label(.Hidden, 12_345), "12,345 lines hidden", "a long gap")
		return
	}

	// Each state of the search, said in four places at once.
	@(private = "file")
	fb_states_part :: proc() -> (bad: int) {
		fmt.println("-- the field, the bar (with room and without) and the list, state by state --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(1200, 3))
		State :: struct {field, bar, list, short: string, red: bool}
		at :: proc(bad: ^int, app: ^App, d: ^Document, what: string, w: State) {
			count, red := find_bar_count(app, d)
			long, short := filter_lines_text(d)
			g := State{count, long, filter_empty_text(d), short, red}
			fb_chk(bad, g == w, fmt.tprintf("%s: field %q%s, bar %q, or %q, list %q%s", what, g.field, " (red)" if g.red else "", g.bar, g.short, g.list, "" if g == w else fmt.tprintf(" -- want %v", w)))
		}
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		at(&bad, &app, d, "nothing typed", {"", "All 1,200 lines", "", "1,200 lines", false})
		fb_type(d, "ERROR")
		at(&bad, &app, d, "matches", {"400 matches", "400 of 1,200 lines", "", "400 of 1,200 lines", false})
		find_step(&app, d, true)
		at(&bad, &app, d, "after a step", {"1 of 400", "400 of 1,200 lines", "", "400 of 1,200 lines", false})
		_ = filter_focus_list(d)
		filter_caret_move(d, nil, .Cursor_End, false)
		at(&bad, &app, d, "the list's caret goes somewhere else", {"400 matches", "400 of 1,200 lines", "", "400 of 1,200 lines", false})
		find_give_field_keys(d, 0)
		at(&bad, &app, d, "...and the keyboard goes to the field", {"400 matches", "400 of 1,200 lines", "", "400 of 1,200 lines", false})
		find_step(&app, d, true)
		d.find.truncated = true
		at(&bad, &app, d, "the match limit", {"2 of 400+", "400+ of 1,200 lines, from the first 100,000 matches", "", "400+ of 1,200 lines", false})
		d.find.truncated = false
		intrinsics.atomic_store(&d.search.fault, true)
		at(&bad, &app, d, "bytes that cannot be read", {"2 of 400+", "400+ of 1,200 lines, the rest could not be read", "", "400+ of 1,200 lines", false})
		intrinsics.atomic_store(&d.search.fault, false)
		intrinsics.atomic_store(&d.search.done, false)
		at(&bad, &app, d, "still running", {"2 of 400+", "400 lines so far", "", "400 lines so far", false})
		intrinsics.atomic_store(&d.search.done, true)
		fb_type(d, " line 1199")
		at(&bad, &app, d, "no match", {"No matches", "0 of 1,200 lines", "No lines with \"ERROR line 1199\"", "0 of 1,200 lines", true})
		find_backspace(d)
		fb_type(d, "5")
		at(&bad, &app, d, "one match", {"1 match", "1 of 1,200 lines", "", "1 of 1,200 lines", false})
		fb_type(d, "#")
		intrinsics.atomic_store(&d.search.done, false)
		at(&bad, &app, d, "running, nothing found yet", {FIND_SEARCHING, "0 lines so far", FIND_SEARCHING, "0 lines so far", false})
		intrinsics.atomic_store(&d.search.done, true)
		intrinsics.atomic_store(&d.search.fault, true)
		at(&bad, &app, d, "nothing found before the bytes that cannot be read", {FIND_UNREADABLE, "0+ of 1,200 lines", FIND_UNREADABLE, "0+ of 1,200 lines", true})
		intrinsics.atomic_store(&d.search.fault, false)
		find_toggle_regex(d)
		clear(&d.find.query)
		fb_type(d, "info")
		n := len(d.filter_lines)
		fb_type(d, "(")
		at(&bad, &app, d, "a bad regex after a good one", {"A ( or [ is not closed", fmt.tprintf("%d of 1,200 lines, still for \"info\"", n), "", fmt.tprintf("%d lines, old search", n), true})
		d.table = true
		at(&bad, &app, d, "over a table, which shows every line", {"A ( or [ is not closed", fmt.tprintf("%d of 1,200 lines match, this view shows all lines", n), "", fmt.tprintf("%d of 1,200 lines match", n), true})
		d.table = false
		// A one-line file.
		e := fb_doc(&app, "ERROR", "one.log")
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		at(&bad, &app, e, "a file of one line, nothing typed", {"", "1 line", "", "1 line", false})
		fb_type(e, "(")
		find_toggle_regex(e)
		at(&bad, &app, e, "a bad regex and nothing before it", {"A ( or [ is not closed", "0 of 1 line", "The lines show when the regex is valid.", "0 of 1 line", true})
		return
	}

	// --- 2. a list with no lines ---------------------------------------------------------
	@(private = "file")
	fb_zero_part :: proc() -> (bad: int) {
		fmt.println("-- a list with no lines, through every reader of the rows --")
		h: Headless_Gpu
		if !headless_gpu_init(&h, 900, 600, "filterbartest") {return bad + 1}
		defer headless_gpu_destroy(&h)
		for wrap in ([]bool{false, true}) {
			for ctx_on in ([]bool{false, true}) {
				free_all(context.temp_allocator)
				app: App
				fb_app(&app)
				rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
				active_render_ctx = &rc
				BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
				metrics_recompute(&rc)
				d := fb_doc(&app, fb_log(300, 3))
				d.wrap = wrap
				d.find.show_context = ctx_on
				d.cursor, d.anchor = 40, 40
				before, rev := fb_text(d), d.revision
				t := &h.text
				command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, &h.window, t, 20)
				fb_type(d, "ERROR")
				d.filter_top = 50
				_ = filter_focus_list(d)
				fb_type(d, "zzz") // typing takes the keys back and empties the list
				label := fmt.tprintf("wrap %v, nearby lines %v", wrap, ctx_on)
				fb_chk(&bad, doc_filtering(d) && filter_row_count(d) == 0 && find_field_has_keys(d), fmt.tprintf("%s: the filter is on, with no rows, and the field has the keyboard", label))
				d.filter_top, d.filter_top_off = 7, 3 // what a list that emptied under the view leaves
				filter_clamp_top(d, t, 20)
				ok := d.filter_top == 0 && d.filter_top_off == 0
				ok &&= !filter_focus_list(d) && !doc_tail_pinned(d, t) && !doc_tail_scrollable(d, t)
				filter_scroll(d, t, 5, 20)
				filter_scroll(d, t, -5, 20)
				filter_select_all(d)
				filter_caret_move(d, t, .Cursor_Down, true)
				filter_context_toggle(d, t, 20)
				filter_context_toggle(d, t, 20)
				ln, cl := filter_status_pos(d, t)
				_, res, _ := filter_sel_text(d, FILTER_COPY_MAX, context.temp_allocator)
				ok &&= ln == 0 && cl == 0 && res == .Empty && !filter_sel_live(d)
				tg := filter_target_at(d, t, 200, 200, rc.px, rc.char_w, 20)
				ok &&= !tg.ok
				for c in ([]Command_Id{.Cursor_Down, .Page_Down, .Page_Up, .Doc_End, .Doc_Start, .Copy, .Select_All, .Bookmark_Toggle, .Bookmark_Cycle, .Filter_Jump, .Find_Step_Next, .Find_Step_Prev, .Find_Filter_Page_Down, .Find_Filter_Page_Up, .Find_Confirm, .Find_Replace_One, .Undo, .Redo, .Delete_Fwd, .Toggle_Wrap, .Toggle_Wrap}) {
					command_dispatch(c, {}, &app, &h.window, t, 20)
				}
				d.find.replace_mode = false
				ok &&= d.filter && d.cursor == 40 && d.anchor == 40 && d.revision == rev && fb_text(d) == before
				fb_chk(&bad, ok, fmt.tprintf("%s: every reader takes it, and no caret or byte moved (caret %d)", label, d.cursor))
				glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
				for app.notice != "" {notice_next(&app)} // what the commands said is over the text
				render_frame(&rc, false)
				plat.draw_capture(&glyphs)
				render_frame(&rc, false)
				plat.draw_capture(nil)
				box, s := filter_empty_box(&app, d, t, f32(h.window.width), rc.px)
				in_line, below := 0, 0
				foot := f32(h.window.height) - doc_bottom_bar_h(d)
				for g in glyphs {
					if g.size.x <= 0 || g.pos.y < CONTENT_TOP + TOP_INSET || g.pos.y >= foot {continue}
					if g.pos.y >= box.y && g.pos.y + g.size.y <= box.y + box.h {in_line += 1} else {below += 1}
				}
				// The words, less their spaces: glyphs with no ink are not drawn.
				want := len(s) - strings.count(s, " ")
				fb_chk(&bad, s == "No lines with \"ERRORzzz\"" && in_line == want && below == 0, fmt.tprintf("%s: the frame shows that one line of text and nothing under it (%q, %d of %d glyphs, %d below)", label, s, in_line, want, below))
				active_render_ctx = nil
				app_destroy(&app)
			}
		}
		return
	}

	// --- 3. a regex that does not compile ----------------------------------------------
	@(private = "file")
	fb_regex_part :: proc() -> (bad: int) {
		fmt.println("-- a regex that does not compile keeps the last good result --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(300, 3))
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		find_toggle_regex(d)
		fb_type(d, "ERR.R")
		rows, gen := filter_row_count(d), d.filter_gen
		d.filter_top = 30
		fb_chk(&bad, rows == 100, fmt.tprintf("precondition: %d lines", rows))
		for r in "[ab" {find_input_rune(d, r)}
		same := search_bad_pattern(d) && filter_row_count(d) == rows && d.filter_top == 30 && d.filter_gen == gen && len(d.find.matches) == rows
		fb_chk(&bad, same, fmt.tprintf("a class that is not closed: the list and its place stay (%d rows, top %d)", filter_row_count(d), d.filter_top))
		// An edit under it: the good text is searched again, over the new text.
		doc_replace_range(d, 0, 0, transmute([]u8)string("ERROR first\n"))
		find_merge(d)
		find_wait(d)
		fb_chk(&bad, search_bad_pattern(d) && filter_row_count(d) == rows + 1 && string(d.find.query[:]) == "ERR.R[ab", fmt.tprintf("an edit under it searches the good text again (%d rows, the field %q)", filter_row_count(d), string(d.find.query[:])))
		// A replace refuses: what is listed is not what the field says.
		before, rev := fb_text(d), d.revision
		append(&d.find.replace, "X")
		d.find.replace_mode = true
		for c in ([]Command_Id{.Find_Replace_All, .Find_Replace_One}) {
			app_note(&app, "")
			command_dispatch(c, {}, &app, nil, nil, 20)
			fb_chk(&bad, fb_text(d) == before && d.revision == rev && app.notice == REGEX_BAD_NOTE, fmt.tprintf("%v changes nothing and says so (%q)", c, app.notice))
		}
		d.find.field = 1
		app_note(&app, "")
		command_dispatch(.Find_Confirm, {key = .Enter}, &app, nil, nil, 20)
		fb_chk(&bad, d.revision == rev && app.notice == REGEX_BAD_NOTE, "...and Enter in the replace field")
		d.find.field = 0
		// Finished, it is searched; and a bad one with nothing good before it lists nothing.
		fb_type(d, " ]")
		fb_chk(&bad, !search_bad_pattern(d) && find_settled(d) && filter_row_count(d) == rows + 1, fmt.tprintf("the finished regex is searched (%d rows)", filter_row_count(d)))
		find_field_select_all(d)
		fb_type(d, "(")
		fb_chk(&bad, search_bad_pattern(d) && filter_row_count(d) > 0, "a bad regex typed over a good one still shows the good one's lines")
		find_backspace(d)
		find_wait(d)
		fb_type(d, "(")
		fb_chk(&bad, search_bad_pattern(d) && filter_row_count(d) == 0 && doc_filtering(d), "after an empty field there is no good one: an empty list, not the whole file")
		// The option off: the same text is a plain search and compiles.
		find_toggle_regex(d)
		find_wait(d)
		fb_chk(&bad, !search_bad_pattern(d) && !d.find.bad, "with Regex off the same text is a search")
		return
	}

	// --- 4. Ctrl+Z ------------------------------------------------------------------------
	@(private = "file")
	fb_key :: proc(app: ^App, d: ^Document, k: plat.Key, shift := false) {
		ev := plat.Key_Event{key = k, ctrl = true, shift = shift}
		r := key_route(app, d, ev, 20)
		if !r.consumed {command_dispatch(r.cmd, ev, app, nil, nil, 20)}
		find_wait(d)
	}

	@(private = "file")
	fb_undo_part :: proc() -> (bad: int) {
		fmt.println("-- Ctrl+Z in a field: runs, the caret, the selection, the limit --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, "alpha beta gamma\nbeta\n")
		find_open(d, false, true)
		fb_type(d, "bet")
		find_field_move(d, .Home, false)
		fb_type(d, "xy")
		q :: proc(d: ^Document) -> string {return string(d.find.query[:])}
		fb_eq(&bad, q(d), "xybet", "typed in two places")
		fb_key(&app, d, .Z)
		fb_chk(&bad, q(d) == "bet" && d.find.fstate[0].caret == 0, fmt.tprintf("a caret move ends a run: the second one goes alone (%q, caret %d)", q(d), d.find.fstate[0].caret))
		fb_key(&app, d, .Y)
		fb_chk(&bad, q(d) == "xybet" && d.find.fstate[0].caret == 2, fmt.tprintf("Ctrl+Y brings it back with its caret (%q, %d)", q(d), d.find.fstate[0].caret))
		fb_key(&app, d, .Z)
		fb_key(&app, d, .Z)
		fb_eq(&bad, q(d), "", "...and then the first")
		fb_key(&app, d, .Z, shift = true)
		fb_eq(&bad, q(d), "bet", "Ctrl+Shift+Z is Redo here too")
		find_field_select_all(d)
		fb_type(d, "g")
		fb_key(&app, d, .Z)
		lo, hi := field_sel(d.find.fstate[0])
		fb_chk(&bad, q(d) == "bet" && lo == 0 && hi == 3, fmt.tprintf("a text typed over comes back, selected as it was (%q, %d..%d)", q(d), lo, hi))
		n := len(d.find.history.undo)
		find_field_move(d, .Home, false)
		find_backspace(d)
		fb_chk(&bad, len(d.find.history.undo) == n, "a Backspace that changes nothing is no step")
		for _ in 0 ..< 3 * FIND_HISTORY_MAX {
			find_paste(d, "z")
			find_field_move(d, .Home, false)
		}
		fb_chk(&bad, len(d.find.history.undo) == FIND_HISTORY_MAX, fmt.tprintf("at most %d steps are kept (%d)", FIND_HISTORY_MAX, len(d.find.history.undo)))
		return
	}

	@(private = "file")
	fb_undo_order_part :: proc() -> (bad: int) {
		fmt.println("-- the last action first, over the fields and the text --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, "one cat\ntwo cat\nthree cat\n")
		d.cursor, d.anchor = 0, 0
		doc_insert_text(d, transmute([]u8)string("NEW ")) // before Find: the oldest
		t1 := fb_text(d)
		find_open(d, true, true)
		fb_type(d, "cat")
		d.find.field = 1
		fb_type(d, "dog")
		command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
		find_wait(d)
		t2 := fb_text(d)
		d.find.field = 0
		fb_type(d, "s")
		S :: struct {text, q, r: string}
		now :: proc(d: ^Document) -> S {return {fb_text(d), strings.clone(string(d.find.query[:]), context.temp_allocator), strings.clone(string(d.find.replace[:]), context.temp_allocator)}}
		// The text typed before Find is not Find's to take back.
		want := [?]S{{t2, "cats", "dog"}, {t2, "cat", "dog"}, {t1, "cat", "dog"}, {t1, "cat", ""}, {t1, "", ""}, {t1, "", ""}}
		names := [?]string{"as typed", "the letter after the replace", "the replace", "the replacement's letters", "the search's letters", "nothing more: the rest was typed in the text"}
		ok := now(d) == want[0]
		for i in 1 ..< len(want) {
			fb_key(&app, d, .Z)
			g := now(d)
			fb_chk(&bad, ok && g == want[i], fmt.tprintf("Ctrl+Z %d: %s (%q, %q, %q)", i, names[i], g.text, g.q, g.r))
		}
		fwd := true
		for i := len(want) - 3; i >= 0; i -= 1 {
			fb_key(&app, d, .Y)
			if now(d) != want[i] {fwd = false}
		}
		fb_chk(&bad, fwd, fmt.tprintf("Ctrl+Y, four times, does them again in the same order (%v)", now(d)))
		// With the keyboard in the text, the text's own history and nothing else.
		find_give_text_keys(d)
		fb_key(&app, d, .Z)
		g := now(d)
		fb_chk(&bad, g.text == t1 && g.q == "cats" && g.r == "dog", fmt.tprintf("with the keyboard in the text, Ctrl+Z is the text's (%q, fields %q %q)", g.text, g.q, g.r))

		// In the filter only a replace goes back: another change is on lines nobody sees.
		find_open(d, true, true)
		clear(&d.find.query)
		fb_type(d, "cat")
		find_history_free(&d.find.history)
		find_set_filter(d, true)
		find_give_field_keys(d, 0)
		rev := d.revision
		app_note(&app, "")
		fb_key(&app, d, .Z)
		fb_chk(&bad, d.revision == rev && app.notice == FIND_UNDO_HIDDEN_NOTE, fmt.tprintf("in the filter, an earlier change of the text stays, and a notice says why (%q)", app.notice))
		_ = filter_focus_list(d)
		app_note(&app, "")
		fb_key(&app, d, .Z)
		fb_chk(&bad, d.revision == rev && app.notice == FILTER_READ_ONLY_NOTE, fmt.tprintf("...and from the list (%q)", app.notice))
		find_give_field_keys(d, 0)
		d.find.current = 0
		command_dispatch(.Find_Replace_One, {}, &app, nil, nil, 20)
		find_wait(d)
		changed := fb_text(d)
		_ = filter_focus_list(d)
		fb_key(&app, d, .Z)
		fb_chk(&bad, changed != t1 && fb_text(d) == t1, fmt.tprintf("a replace made in the filter goes back from the list (%q)", fb_text(d)))
		fb_key(&app, d, .Y)
		fb_chk(&bad, fb_text(d) == changed, "...and Ctrl+Y makes it again")
		return
	}

	// The notice's Undo over several tabs, and what makes it stale.
	@(private = "file")
	fb_tabs_part :: proc() -> (bad: int) {
		fmt.println("-- the Undo button of the \"Replaced\" notice --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		a := fb_doc(&app, "cat cat\n", "a.txt")
		b := fb_doc(&app, "one cat\n", "b.txt")
		c := fb_doc(&app, "no match\n", "c.txt")
		app_activate(&app, 0)
		find_open(a, true, true)
		app.find_all = true
		fb_type(a, "cat")
		append(&a.find.replace, "dog")
		find_all_tick(&app)
		replace_all_tabs_run(&app, nil)
		fb_chk(&bad, app.notice == "Replaced 3 matches in 2 tabs." && app.notice_id == .Replaced && app.notice_n_acts == 1, fmt.tprintf("all tabs: %q, %d button", app.notice, app.notice_n_acts))
		// The second tab changes after it: its replace is not the newest change any more.
		doc_insert_text(b, transmute([]u8)string("X"))
		tb := fb_text(b)
		fb_chk(&bad, replace_undo_live(&app), "...the button still works for the other tab")
		command_dispatch(.Replace_Undo, {}, &app, nil, nil, 20)
		fb_chk(&bad, fb_text(a) == "cat cat\n" && fb_text(b) == tb && fb_text(c) == "no match\n", fmt.tprintf("it undoes where the replace is still the newest change, and nothing else (%q, %q)", fb_text(a), fb_text(b)))
		fb_chk(&bad, !replace_undo_live(&app), "...and then it has nothing left to undo")
		// The notice goes with it.
		app.find_all = false
		find_wait(a)
		command_dispatch(.Find_Replace_All, {}, &app, nil, nil, 20)
		up := app.notice_id == .Replaced
		notice_tick(&app, false)
		still := app.notice_id == .Replaced
		doc_undo(a)
		notice_tick(&app, false)
		fb_chk(&bad, up && still && app.notice == "", fmt.tprintf("the notice stays while its button is true and goes when it is not (%v, %v, %q)", up, still, app.notice))
		return
	}

	// Next and Previous from the text, while the search has not come to the caret yet: the
	// matches published so far are all ABOVE it, and none of them is the answer.
	@(private = "file")
	fb_step_part :: proc() -> (bad: int) {
		fmt.println("-- a step from the text while the search is still above the caret --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(3000, 3))
		find_open(d, false, true)
		fb_type(d, "ERROR")
		all := len(d.find.matches)
		at := d.find.matches[700] + 9 // in the line of match 700, after its word
		for fwd in ([]bool{true, false}) {
			find_give_text_keys(d)
			d.cursor, d.anchor = at, at
			// What a frame early in the scan has: ten matches, and more to come.
			d.find.matches, d.find.match_len = d.search.matches[:10], d.search.match_len[:10]
			d.find.merged, d.find.current = 10, 3
			intrinsics.atomic_store(&d.search.done, false)
			find_step(&app, d, fwd)
			early := d.cursor == at || d.anchor == d.search.matches[701 if fwd else 700]
			intrinsics.atomic_store(&d.search.done, true)
			find_merge(d)
			want := 701 if fwd else 700
			fb_chk(&bad, early && d.anchor == d.search.matches[want] && d.find.current == want && len(d.find.matches) == all, fmt.tprintf("%s: match %d (want %d), and not one above the caret on the way (%v)", "Next" if fwd else "Previous", d.find.current, want, early))
		}
		return
	}

	// --- 7. Replace, pressed again and again -----------------------------------------------

	// A character as main()'s loop hands it out: to the field, or to the text.
	@(private = "file")
	fb_char :: proc(app: ^App, d: ^Document, s: string) {
		for r in s {
			if app.footer.focus || focus_chrome(app, d) {continue}
			if d.find.active && !find_text_has_keys(d) {find_input_rune(d, r)} else {editor_input_rune(app, d, nil, r)}
		}
		if d.find.active {find_wait(d)}
	}

	@(private = "file")
	fb_press :: proc(app: ^App, d: ^Document, k: plat.Key, ctrl := false, shift := false, alt := false) {
		ev := plat.Key_Event{key = k, ctrl = ctrl, shift = shift, alt = alt}
		r := key_route(app, d, ev, 20)
		if !r.consumed && r.cmd != .None {command_dispatch(r.cmd, ev, app, nil, nil, 20)}
		if d.find.active {find_wait(d)}
	}

	@(private = "file")
	fb_run :: proc(app: ^App, d: ^Document, c: Command_Id) {
		app_note(app, "")
		command_dispatch(c, {}, app, nil, nil, 20)
		if d.find.active {find_wait(d)}
	}

	@(private = "file")
	fb_row :: proc(d: ^Document, ri: int) -> int {
		row, _ := filter_row_at(d, ri)
		return row.line_start
	}

	@(private = "file")
	fb_caret :: proc(d: ^Document, at: int) {d.cursor, d.anchor = at, at}

	// The match the view shows as the selected one, or -1.
	@(private = "file")
	fb_shown :: proc(d: ^Document) -> int {
		if !find_sel_is_current(d) {return -1}
		return d.find.matches[d.find.current]
	}

	// `src` with its matches lo..=hi of ERROR replaced by FAIL.
	@(private = "file")
	fb_model :: proc(src: string, which: ..int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		rest, k := src, 0
		for {
			i := strings.index(rest, "ERROR")
			if i < 0 {break}
			strings.write_string(&sb, rest[:i])
			hit := false
			for w in which {if w == k {hit = true}}
			strings.write_string(&sb, "FAIL" if hit else "ERROR")
			rest = rest[i + 5:]
			k += 1
		}
		strings.write_string(&sb, rest)
		return strings.to_string(sb)
	}

	// Find open with ERROR -> FAIL, in the card or the bar, the keyboard in the replace
	// field, and the match `at` the current one.
	@(private = "file")
	fb_replace_open :: proc(app: ^App, d: ^Document, bar: bool, at: int) {
		d.cursor, d.anchor = 0, 0
		if bar {command_dispatch(.Filter_Open, {key = .L, ctrl = true}, app, nil, nil, 20)} else {find_open(d, true, true)}
		fb_type(d, "ERROR")
		d.find.replace_mode = true
		find_give_field_keys(d, 1)
		fb_type(d, "FAIL")
		for i := 0; i < 500 && d.find.current != at; i += 1 {find_step(app, d, true)}
	}

	@(private = "file")
	fb_replace_run_part :: proc() -> (bad: int) {
		fmt.println("-- Replace, pressed again and again: from here on, and a stop at the end --")
		src := strings.clone(fb_log(120, 3))
		defer delete(src)
		for bar in ([]bool{false, true}) {
			for enter in ([]bool{false, true}) {
				app: App
				fb_app(&app)
				d := fb_doc(&app, src)
				d.view_rows = 10
				fb_replace_open(&app, d, bar, 20)
				d.filter_top = min(d.filter_top, 18) if bar else 0
				what := fmt.tprintf("%s, %s", "the bar" if bar else "the card", "Enter in the replace field" if enter else "the Replace button")
				cmd := Command_Id.Find_Confirm if enter else .Find_Replace_One
				list_top := d.filter_top
				ok, note := true, ""
				for n in 1 ..= 3 {
					fb_run(&app, d, cmd)
					got := fb_text(d)
					which := [3]int{20, 21, 22}
					want := fb_model(src, ..which[:n])
					if got != want || fb_shown(d) < 0 || d.find.current != 20 {
						ok = false
						if note == "" {note = fmt.tprintf(" -- press %d: right text %v, match %d shown at %d", n, got == want, d.find.current, fb_shown(d))}
					}
				}
				fb_chk(&bad, ok, fmt.tprintf("%s: three presses replace three matches in a row, from the 21st on%s", what, note))
				if bar {fb_chk(&bad, abs(d.filter_top - list_top) <= 1, fmt.tprintf("%s: the list keeps its place (row %d, then %d)", what, list_top, d.filter_top))}
				// To the last two.
				for i := 0; i < 500 && d.find.current != len(d.find.matches) - 2; i += 1 {find_step(&app, d, true)}
				fb_run(&app, d, cmd)
				fb_run(&app, d, cmd)
				ends := fb_model(src, 20, 21, 22, 38, 39)
				at_end := fb_text(d) == ends
				said := app.notice
				rev := d.revision
				fb_run(&app, d, cmd)
				fb_chk(&bad, at_end && fb_text(d) == ends && d.revision == rev && said != "" && app.notice != "", fmt.tprintf("%s: after the last match a press changes nothing and says so (%v, %q, %q)", what, fb_text(d) == ends, said, app.notice))
				find_step(&app, d, true)
				first := fb_shown(d)
				fb_run(&app, d, cmd)
				fb_chk(&bad, first == strings.index(src, "ERROR") && fb_text(d) == fb_model(src, 0, 20, 21, 22, 38, 39), fmt.tprintf("%s: Next goes to the first one, and then Replace replaces that one (shown at %d)", what, first))
				app_destroy(&app)
			}
		}
		// The replacement holds the search text: each press takes the next one, once. And
		// matches of no length, which stay where they are.
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, "cat cat cat\n")
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		fb_type(d, "cat")
		d.find.replace_mode = true
		find_give_field_keys(d, 1)
		fb_type(d, "cat cat")
		find_step(&app, d, true)
		for _ in 0 ..< 5 {fb_run(&app, d, .Find_Replace_One)}
		fb_eq(&bad, fb_text(d), "cat cat cat cat cat cat\n", "a replacement that holds the search text, five presses")
		e := fb_doc(&app, "a\nb\nc")
		find_open(e, true, true)
		find_toggle_regex(e)
		fb_type(e, "$")
		find_give_field_keys(e, 1)
		fb_type(e, ";")
		e.cursor, e.anchor = 0, 0
		find_step(&app, e, false) // to a known place: the last
		find_step(&app, e, true) // ...and round to the first
		for _ in 0 ..< 5 {fb_run(&app, e, .Find_Replace_One)}
		fb_eq(&bad, fb_text(e), "a;\nb;\nc;", "the end of each line, five presses")
		return
	}

	// Undo names one replace: the one whose result is still the text.
	@(private = "file")
	fb_undo_named_part :: proc() -> (bad: int) {
		fmt.println("-- Undo in Find takes back a replace, and never what was typed --")
		src := strings.clone(fb_log(60, 3))
		defer delete(src)
		Way :: enum {Field_Key, List_Key, Field_Redo}
		for one in ([]bool{false, true}) {
			for way in Way {
				app: App
				fb_app(&app)
				d := fb_doc(&app, src)
				fb_replace_open(&app, d, false, 0)
				fb_run(&app, d, .Find_Replace_One if one else .Find_Replace_All)
				fb_press(&app, d, .Z, ctrl = true) // the replace goes back
				back := fb_text(d) == src
				find_give_text_keys(d)
				fb_caret(d, 0)
				fb_char(&app, d, "IMPORTANT NOTE ")
				typed := fb_text(d)
				if way == .Field_Redo {
					find_give_text_keys(d)
					fb_press(&app, d, .Z, ctrl = true)
					typed = fb_text(d) // the note is undone: Redo in Find must not bring it
				}
				command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
				find_wait(d)
				if way == .List_Key {_ = filter_focus_list(d)} else {find_give_field_keys(d, 0)}
				rows := filter_row_count(d)
				for _ in 0 ..< 30 {fb_press(&app, d, .Y if way == .Field_Redo else .Z, ctrl = true)}
				fb_chk(&bad, back && rows == 20 && fb_text(d) == typed, fmt.tprintf("%s, undone; a note typed; then in the filter, %v: the text stays (%q...)", "one Replace" if one else "Replace all", way, fb_text(d)[:min(24, len(fb_text(d)))]))
				app_destroy(&app)
			}
		}
		// The button of the notice that stays, after the replace was undone and more typed.
		{
			app: App
			fb_app(&app)
			defer app_destroy(&app)
			d := fb_doc(&app, src)
			fb_replace_open(&app, d, false, 0)
			d.search.truncated = true
			d.find.truncated = true
			fb_run(&app, d, .Find_Replace_All)
			kept := app.notice_id == .Replace_Incomplete
			fb_press(&app, d, .Z, ctrl = true)
			find_give_text_keys(d)
			fb_caret(d, 0)
			fb_char(&app, d, "IMPORTANT ")
			typed := fb_text(d)
			notice_tick(&app, false)
			undo := false
			for k in 0 ..< app.notice_n_acts {if app.notice_acts[k].cmd == .Replace_Undo {undo = true}}
			command_dispatch(.Replace_Undo, {}, &app, nil, nil, 20)
			fb_chk(&bad, kept && !undo && fb_text(d) == typed, fmt.tprintf("the notice of an incomplete replace offers no Undo for another change, and takes back nothing (offered %v, %q...)", undo, fb_text(d)[:min(18, len(fb_text(d)))]))
		}
		// Letters typed right after a replace are not a part of it, nor it of them.
		{
			app: App
			fb_app(&app)
			defer app_destroy(&app)
			d := fb_doc(&app, "one ERROR\ntwo\n")
			fb_caret(d, 0)
			fb_char(&app, d, "x")
			fb_replace_open(&app, d, false, 0)
			fb_run(&app, d, .Find_Replace_One)
			after := fb_text(d)
			find_give_text_keys(d)
			fb_char(&app, d, "yz")
			fb_press(&app, d, .Z, ctrl = true)
			first := fb_text(d)
			find_give_field_keys(d, 0)
			fb_press(&app, d, .Z, ctrl = true)
			fb_chk(&bad, first == after && fb_text(d) == "xone ERROR\ntwo\n", fmt.tprintf("typed before and after a replace: three steps, not one (%q, then %q)", first, fb_text(d)))
		}
		// The notice's Undo in two tabs: both of them.
		{
			app: App
			fb_app(&app)
			defer app_destroy(&app)
			a := fb_doc(&app, "cat cat\n", "a.txt")
			b := fb_doc(&app, "one cat\n", "b.txt")
			app_activate(&app, 0)
			find_open(a, true, true)
			app.find_all = true
			fb_type(a, "cat")
			append(&a.find.replace, "dog")
			find_all_tick(&app)
			replace_all_tabs_run(&app, nil)
			done := fb_text(a) == "dog dog\n" && fb_text(b) == "one dog\n"
			command_dispatch(.Replace_Undo, {}, &app, nil, nil, 20)
			fb_chk(&bad, done && fb_text(a) == "cat cat\n" && fb_text(b) == "one cat\n", fmt.tprintf("the notice's Undo restores every tab it speaks of (%q, %q)", fb_text(a), fb_text(b)))
		}
		return
	}

	// The file changes under a replace: lines that another program adds are no change of the
	// person's, and a file that is read again starts its numbers again.
	@(private = "file")
	fb_undo_file_part :: proc() -> (bad: int) {
		fmt.println("-- a replace, and then the file changes --")
		path := fmt.tprintf("%s\\undo.log", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		MORE :: "\nERROR from outside"
		{
			app: App
			fb_app(&app)
			defer app_destroy(&app)
			src := fb_log(60, 3)
			_ = os.write_entire_file(path, transmute([]u8)src)
			d := new(Document)
			d^, _ = doc_open(path)
			app_activate(&app, app_add(&app, d))
			for !doc_index_done(d) {time.sleep(time.Millisecond)}
			fb_replace_open(&app, d, true, 0)
			fb_run(&app, d, .Find_Replace_All)
			replaced := fb_text(d)
			saved := doc_save(d, path)
			d.disk_stamp = plat.file_stamp_id(path)
			_ = os.write_entire_file(path, transmute([]u8)strings.concatenate({replaced, MORE}, context.temp_allocator))
			took := doc_absorb_append(d, plat.file_stamp_id(path))
			find_wait(d)
			live := replace_undo_live(&app)
			fb_press(&app, d, .Z, ctrl = true)
			back := fb_text(d) == strings.concatenate({src, MORE}, context.temp_allocator)
			fb_press(&app, d, .Y, ctrl = true)
			fb_chk(&bad, saved && took && live && back && fb_text(d) == strings.concatenate({replaced, MORE}, context.temp_allocator), fmt.tprintf("saved, and a line added by another program: Ctrl+Z still takes the replace back, Ctrl+Y makes it again, and the line stays (saved %v, absorbed %v, offered %v, back %v)", saved, took, live, back))
		}
		{
			app: App
			fb_app(&app)
			defer app_destroy(&app)
			_ = os.write_entire_file(path, transmute([]u8)string("one ERROR\ntwo\n"))
			d := new(Document)
			d^, _ = doc_open(path)
			app_activate(&app, app_add(&app, d))
			fb_replace_open(&app, d, false, 0)
			fb_run(&app, d, .Find_Replace_All)
			n := d.state_id
			read := doc_reload(d)
			find_wait(d)
			find_give_text_keys(d)
			for d.state_id < n && len(d.undo) < 9 {fb_char(&app, d, "x")}
			typed := fb_text(d)
			offered := replace_undo_live(&app)
			find_give_field_keys(d, 0)
			for _ in 0 ..< 4 {fb_press(&app, d, .Z, ctrl = true)}
			fb_chk(&bad, read && d.state_id == n && !offered && fb_text(d) == typed, fmt.tprintf("read again from the file, then typed until the state has the replace's old number: nothing typed goes (%v, %q)", offered, fb_text(d)))
		}
		return
	}

	// Ctrl+Z in a field ends with Find's own steps.
	@(private = "file")
	fb_undo_ends_part :: proc() -> (bad: int) {
		fmt.println("-- Ctrl+Z in a field stops at the end of Find's own steps --")
		for bar in ([]bool{false, true}) {
			app: App
			fb_app(&app)
			d := fb_doc(&app, "eggs\nmilk\n")
			fb_caret(d, 0)
			fb_char(&app, d, "my note ")
			typed := fb_text(d)
			if bar {command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)} else {find_open(d, false, true)}
			fb_type(d, "eggs")
			app_note(&app, "")
			for _ in 0 ..< 10 {fb_press(&app, d, .Z, ctrl = true)}
			fb_chk(&bad, fb_text(d) == typed && len(d.find.query) == 0 && app.notice != "", fmt.tprintf("%s: ten times Ctrl+Z empty the field, leave the text, and say so (%q, field %q, %q)", "the bar" if bar else "the card", fb_text(d), string(d.find.query[:]), app.notice))
			for _ in 0 ..< 10 {fb_press(&app, d, .Y, ctrl = true)}
			fb_chk(&bad, fb_text(d) == typed && string(d.find.query[:]) == "eggs", fmt.tprintf("...and Ctrl+Y brings the field back (%q)", string(d.find.query[:])))
			app_destroy(&app)
		}
		return
	}

	// The keyboard goes from another place in the text or the list to a field of Find.
	@(private = "file")
	fb_from_here_part :: proc() -> (bad: int) {
		fmt.println("-- Replace and Next go on from where the person is --")
		src := strings.clone(fb_log(120, 3))
		defer delete(src)
		at := strings.index(src, "info line 75") // between the matches 24 (line 73) and 25 (76)
		for bar in ([]bool{false, true}) {
			for cmd in ([]Command_Id{.Find_Confirm, .Find_Replace_One}) {
				app: App
				fb_app(&app)
				d := fb_doc(&app, src)
				fb_replace_open(&app, d, bar, 3)
				if bar {
					filter_sel_set(d, fb_row(d, 25), false) // a press on that line of the list
					d.fsel.focus = true
				} else {
					find_give_text_keys(d)
					fb_caret(d, at)
				}
				find_give_field_keys(d, 1) // a press in the replace field
				count, _ := find_bar_count(&app, d)
				fb_run(&app, d, cmd)
				same := fb_text(d) == src
				m := d.find.current
				fb_run(&app, d, cmd)
				fb_chk(&bad, count == "40 matches" && same && m == 25 && fb_text(d) == fb_model(src, 25), fmt.tprintf("%s, %v: %q, then the match after that place is shown, then replaced (match %d, unchanged %v)", "the bar" if bar else "the card", cmd, count, m, same))
				app_destroy(&app)
			}
		}
		return
	}

	// --- 8. the keyboard's place, the list's and the text's ----------------------------------

	@(private = "file")
	fb_list_letters_part :: proc() -> (bad: int) {
		fmt.println("-- typed in the list: the search text, never the replacement --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(60, 3))
		fb_replace_open(&app, d, true, 2)
		S :: struct {q, r: string}
		now :: proc(d: ^Document) -> S {return {strings.clone(string(d.find.query[:]), context.temp_allocator), strings.clone(string(d.find.replace[:]), context.temp_allocator)}}
		_ = filter_focus_list(d)
		fb_char(&app, d, " l")
		g := now(d)
		fb_chk(&bad, g == {"ERROR l", "FAIL"} && d.find.field == 0, fmt.tprintf("letters (%q, %q)", g.q, g.r))
		find_give_field_keys(d, 1)
		_ = filter_focus_list(d)
		fb_press(&app, d, .Backspace)
		g = now(d)
		fb_chk(&bad, g == {"ERROR ", "FAIL"}, fmt.tprintf("Backspace (%q, %q)", g.q, g.r))
		return
	}

	// The replace row is open and its field has the keyboard, and then the view becomes the
	// table, which takes no replace.
	@(private = "file")
	fb_view_part :: proc() -> (bad: int) {
		fmt.println("-- the replace row, and the view becomes the table --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		t: plat.Text
		plat.text_load_faces(&t) // the grid measures its columns
		d := fb_doc(&app, "name,qty\npear,1\nfig,2\nfig,3\n", "data.csv")
		d.table = false
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		fb_type(d, "fig")
		_, one := filter_banner_band(d)
		fb_press(&app, d, .H, ctrl = true)
		find_give_field_keys(d, 1)
		fb_char(&app, d, "plum")
		_, two := filter_banner_band(d)
		command_dispatch(.Toggle_Table, {key = .T, ctrl = true}, &app, nil, &t, 20)
		_, table := filter_banner_band(d)
		fb_char(&app, d, "s")
		q, r := string(d.find.query[:]), string(d.find.replace[:])
		fb_chk(&bad, d.table && two > one && table == one && q == "figs" && r == "plum", fmt.tprintf("the row goes and the letters go to the search field (bar %.0f, %.0f, %.0f high; %q, %q)", one, two, table, q, r))
		find_backspace(d)
		command_dispatch(.Show_As_Text, {}, &app, nil, &t, 20)
		_, back := filter_banner_band(d)
		fb_chk(&bad, !d.table && d.filter && back == two && filter_row_count(d) == 2 && focus_in_field(&app, d), fmt.tprintf("Show as text: the text with its two lines, and the row again (%.0f high, %d lines)", back, filter_row_count(d)))
		return
	}

	// Find's chords from one of its buttons.
	@(private = "file")
	fb_buttons_part :: proc() -> (bad: int) {
		fmt.println("-- Find's keys from a button of Find --")
		for bar in ([]bool{false, true}) {
			app: App
			fb_app(&app)
			d := fb_doc(&app, fb_log(60, 3))
			if bar {command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)} else {find_open(d, false, true)}
			fb_type(d, "ERROR")
			what := "the bar" if bar else "the card"
			button :: proc(app: ^App, d: ^Document) {
				find_give_field_keys(d, 0)
				app.focus = {.Find, 2} // Tab reached Next
			}
			button(&app, d)
			c := d.find.current
			fb_press(&app, d, .F3)
			after := d.find.current
			fb_press(&app, d, .C, alt = true)
			fb_chk(&bad, after == c + 1 && d.find.case_sens && app.focus.region == .Find, fmt.tprintf("%s: F3 and Alt+C work, and the button keeps the keyboard (match %d, then %d, case %v)", what, c, after, d.find.case_sens))
			find_toggle_case(d)
			find_wait(d)
			button(&app, d)
			fb_press(&app, d, .H, ctrl = true)
			fb_chk(&bad, app.focus == {} && d.find.replace_mode && find_field_has_keys(d), fmt.tprintf("%s: Ctrl+H opens the replace row and gives a field the keyboard (%v)", what, app.focus))
			button(&app, d)
			fb_press(&app, d, .F, ctrl = true)
			fb_char(&app, d, "line")
			fb_chk(&bad, app.focus == {} && strings.has_suffix(string(d.find.query[:]), "line") && !d.filter, fmt.tprintf("%s: Ctrl+F gives the search field the keyboard, and the letters go there (%v, %q)", what, app.focus, string(d.find.query[:])))
			app_destroy(&app)
		}
		return
	}

	@(private = "file")
	fb_place_part :: proc() -> (bad: int) {
		fmt.println("-- the filter off and on again: the list where it was --")
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(900, 3))
		d.view_rows = 20
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		fb_type(d, "ERROR")
		d.filter_top = 90
		filter_sel_set(d, fb_row(d, 95) + 3, false)
		d.fsel.focus = true
		at := d.fsel.caret
		fb_press(&app, d, .L, ctrl = true)
		off := !d.filter && d.find.active
		fb_press(&app, d, .L, ctrl = true)
		fb_chk(&bad, off && d.filter && d.filter_top == 90 && filter_sel_live(d) && d.fsel.caret == at, fmt.tprintf("Ctrl+L twice: row %d on top (want 90), the caret at %d (want %d)", d.filter_top, d.fsel.caret, at))
		// In between another match became the current one: that one shows.
		fb_press(&app, d, .L, ctrl = true)
		find_give_field_keys(d, 0)
		find_step(&app, d, true)
		find_step(&app, d, true)
		m := d.find.matches[d.find.current]
		fb_press(&app, d, .L, ctrl = true)
		lo, _ := doc_view_sel_range(d)
		fb_chk(&bad, d.filter && lo == m, fmt.tprintf("a match stepped to in between is the one the list shows (%d, want %d)", lo, m))
		return
	}

	// The end of the filter: at the line the person went to in the list, or where the
	// text was.
	@(private = "file")
	fb_leave_part :: proc() -> (bad: int) {
		fmt.println("-- where the text is when the filter ends --")
		Way :: enum {Esc, End_Button, Ctrl_L, Menu}
		for way in Way {
			for moved in ([]bool{false, true}) {
				app: App
				fb_app(&app)
				d := fb_doc(&app, fb_log(900, 3))
				home := strings.index(fb_text(d), "info line 300") + 4
				fb_caret(d, home)
				command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
				fb_type(d, "ERROR")
				_ = filter_focus_list(d)
				want := home
				if moved {
					filter_sel_set(d, fb_row(d, 200) + 2, false)
					d.fsel.focus = true
					want = fb_row(d, 200) + 2
				}
				d.fsel.reveal = false
				switch way {
				case .Esc:
					fb_press(&app, d, .Escape)
				case .End_Button:
					fb_run(&app, d, .Find_Close)
				case .Ctrl_L:
					fb_press(&app, d, .L, ctrl = true)
				case .Menu:
					fb_run(&app, d, .Filter_Open)
				}
				fb_chk(&bad, !d.filter && d.cursor == want && d.fsel.reveal == moved, fmt.tprintf("%v, %s: the caret at %d (want %d), brought on the screen %v", way, "after a click in the list" if moved else "nothing clicked", d.cursor, want, d.fsel.reveal))
				app_destroy(&app)
			}
		}
		// A replace in the filter does not take the place in the text along.
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(90, 3))
		home := strings.index(fb_text(d), "info line 50")
		fb_caret(d, home)
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		fb_type(d, "ERROR")
		append(&d.find.replace, "FAIL")
		d.find.replace_mode = true
		fb_run(&app, d, .Find_Replace_All)
		want := strings.index(fb_text(d), "info line 50")
		fb_run(&app, d, .Find_Close)
		fb_chk(&bad, d.cursor == want && d.anchor == want, fmt.tprintf("Replace all in the filter, then the end: the same place in the text (%d, want %d)", d.cursor, want))
		return
	}

	// The list of an old search says so, however little room there is.
	@(private = "file")
	fb_old_list_part :: proc() -> (bad: int) {
		fmt.println("-- a bad regex with every option on: the bar says that the list is old --")
		t: plat.Text
		plat.text_load_faces(&t)
		saved := UI_SCALE
		defer {UI_SCALE = saved;FILTER_BAR_TWO_ROWS = false}
		UI_SCALE = 1
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(12_001, 5))
		_ = fb_doc(&app, "ERROR\n", "other.txt")
		app_activate(&app, 0)
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		find_toggle_regex(d)
		fb_type(d, "ERR")
		d.find.case_sens, d.find.whole_word, app.find_all = true, false, true
		find_query_changed(d)
		fb_type(d, "(")
		n, missed, first := 0, 0, ""
		for w := f32(1300); w >= 360; w -= 20 {
			menu_bar_apply(&app, w)
			V := find_card(d, &t, w, find_env(&app, d))
			n += 1
			if !(strings.contains(V.lines_text, "still for") || strings.contains(V.lines_text, "old")) || find_lines_w(&t, V.lines_text) > V.lines.w + 1 {
				missed += 1
				if first == "" {first = fmt.aprintf("%.0f px: %q in %.0f px", w, V.lines_text, V.lines.w)}
			}
		}
		fb_chk(&bad, d.find.bad && missed == 0, fmt.tprintf("%d of %d widths do not say it, or cut it%s%s", missed, n, " -- first: " if first != "" else "", first))
		return
	}

	// --- 5. the seam, in real frames ------------------------------------------------------
	@(private = "file")
	fb_seam_part :: proc() -> (bad: int) {
		fmt.println("-- the bar's seam: drawn == laid out, 4 scales x 5 widths x 0-4 chips x replace --")
		n_ok, n_all, first := 0, 0, ""
		for width in ([]i32{360, 420, 700, 1000, 1280}) {
			h: Headless_Gpu
			if !headless_gpu_init(&h, width, 480, "filterbartest") {return bad + 1}
			defer headless_gpu_destroy(&h)
			for dpi in ([]u32{96, 120, 144, 192}) {
				h.window.dpi = dpi
				// Under 360 px at 100 % the window cannot be made.
				if f32(width) * 96 / f32(dpi) < 350 {continue}
				for chips in 0 ..= 4 {
					for replace in ([]bool{false, true}) {
						free_all(context.temp_allocator)
						why := fb_seam_case(&h, width, chips, replace)
						n_all += 1
						if why == "" {n_ok += 1} else if first == "" {first = fmt.aprintf("%d px @%d%%, %d chips, replace %v: %s", width, dpi * 100 / 96, chips, replace, why)}
					}
				}
			}
		}
		fb_chk(&bad, n_ok == n_all && n_all >= 100, fmt.tprintf("%d of %d combinations drawn exactly as laid out%s%s", n_ok, n_all, " -- first: " if first != "" else "", first))
		return
	}

	@(private = "file")
	fb_seam_case :: proc(h: ^Headless_Gpu, width: i32, chips: int, replace: bool) -> (why: string) {
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		rc := Render_Ctx{&h.gfx, &h.text, &h.quads, &app, &h.window, 0, 0, 0, true}
		active_render_ctx = &rc
		defer active_render_ctx = nil
		BASE_PX = f32(clamp(app.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&rc)
		d := fb_doc(&app, fb_log(1200, 3))
		if chips == 4 {
			_ = fb_doc(&app, "ERROR\n", "other.txt")
			app_activate(&app, 0)
		}
		menu_bar_apply(&app, f32(width))
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, &h.window, &h.text, 20)
		// An empty field filters nothing: the text shows, and the caret is the field's.
		render_frame(&rc, false)
		if doc_filtering(d) || g_drive_caret.on {return "the text draws a caret while the field has the keyboard"}
		fb_type(d, "ERROR")
		d.find.replace_mode = replace
		if replace {append(&d.find.replace, "omega")}
		d.find.case_sens, d.find.whole_word, d.find.regex, app.find_all = chips >= 1, chips >= 2, chips >= 3, chips >= 4
		find_recompute(d)
		find_wait(d)
		find_all_tick(&app)
		glyphs := make([dynamic]plat.Text_Instance, context.temp_allocator)
		render_frame(&rc, false)
		plat.draw_capture(&glyphs)
		render_frame(&rc, false)
		plat.draw_capture(nil)
		W := f32(width)
		V := find_card(d, &h.text, W, find_env(&app, d))
		if !V.bar {return "no bar"}
		if V.card.y + V.card.h > row_rect_y(rc.px, 0) {return fmt.tprintf("the bar's end %.0f is under the first line's top %.0f", V.card.y + V.card.h, row_rect_y(rc.px, 0))}
		Box :: struct {
			r:     ui.Rect,
			what:  string,
			label: bool, // it must hold ink
		}
		boxes := make([dynamic]Box, context.temp_allocator)
		append(&boxes, Box{V.text, "the search text", true}, Box{V.icon, "the search icon", false}, Box{V.lines, "the lines", true}, Box{V.sw, "the switch", true}, Box{V.close, "the end button", V.close_tx >= 0})
		if V.count.w > 0 {append(&boxes, Box{V.count, "the count", true})}
		for r, k in ([3]ui.Rect{V.prev, V.next, V.options}) {append(&boxes, Box{r, fmt.tprintf("button %d", k), false})}
		for k in 0 ..< V.n_chips {
			c := V.chips[k]
			append(&boxes, Box{c.box, fmt.tprintf("chip %d", k), true})
		}
		if V.r_field.w > 0 {append(&boxes, Box{V.r_text, "the replacement", true}, Box{V.r_icon, "the replace icon", false})}
		for k in 0 ..< 2 {if V.acts[k].w > 0 {append(&boxes, Box{V.acts[k], fmt.tprintf("action %d", k), true})}}
		inked := make([]int, len(boxes), context.temp_allocator)
		c := V.card
		for g in glyphs {
			if g.size.x <= 0 || g.size.y <= 0 {continue}
			x0, y0, x1, y1 := g.pos.x, g.pos.y, g.pos.x + g.size.x, g.pos.y + g.size.y
			if y0 >= c.y + c.h || y1 <= c.y {continue} // not on the bar's rows
			home := -1
			for b, i in boxes {
				if x0 >= b.r.x - 2 && x1 <= b.r.x + b.r.w + 2 && y0 >= b.r.y - 1 && y1 <= b.r.y + b.r.h + 1 {home = i;break}
			}
			if home < 0 {return fmt.tprintf("a glyph at %.0f..%.0f x %.0f..%.0f is in no control's box", x0, x1, y0, y1)}
			inked[home] += 1
		}
		for b, i in boxes {
			if b.label && inked[i] == 0 {return fmt.tprintf("%s holds no glyph (%v)", b.what, b.r)}
			if b.r.w > 0 && (b.r.x < 0 || b.r.x + b.r.w > W) {return fmt.tprintf("%s leaves the window (%v)", b.what, b.r)}
		}
		if g_drive_caret.on {return "the list draws a caret while the field has the keyboard"}
		for cell in doc_footer_layout(&app, d, &h.text, W, f32(h.window.height)).cells {
			if strings.contains(cell.label, " of ") {return fmt.tprintf("the footer repeats the bar: %q", cell.label)}
		}
		_ = filter_focus_list(d)
		render_frame(&rc, false)
		if !g_drive_caret.on {return "the list has the keyboard and draws no caret"}
		return ""
	}

	// --- 6. nothing moves while the numbers grow --------------------------------------------
	@(private = "file")
	fb_still_part :: proc() -> (bad: int) {
		fmt.println("-- the controls stay where they are while the numbers grow --")
		t: plat.Text
		plat.text_load_faces(&t)
		saved := UI_SCALE
		defer {UI_SCALE = saved;FILTER_BAR_TWO_ROWS = false}
		UI_SCALE = 1
		app: App
		fb_app(&app)
		defer app_destroy(&app)
		d := fb_doc(&app, fb_log(12_000, 2))
		command_dispatch(.Filter_Open, {key = .L, ctrl = true}, &app, nil, nil, 20)
		fb_type(d, "ERROR")
		total := len(d.filter_lines)
		moved, first := 0, ""
		n_all := 0
		for w := f32(1400); w >= 360; w -= 20 {
			menu_bar_apply(&app, w)
			ref: ui.Find_Card
			for n, i in ([]int{total, 0, 1, 9, 99, 999, total - 1}) {
				free_all(context.temp_allocator)
				resize(&d.filter_lines, n)
				d.find.matches = d.search.matches[:n]
				for done in ([]bool{true, false}) {
					intrinsics.atomic_store(&d.search.done, done)
					V := find_card(d, &t, w, find_env(&app, d))
					L := V.L
					// Inside the field the count takes its room from the text; the hairline
					// is the search's own.
					L.text, L.count, L.icon, L.progress = {}, {}, {}, {}
					if i == 0 && done {ref = L}
					n_all += 1
					if L != ref {
						moved += 1
						if first == "" {first = fmt.aprintf("%.0f px, %d lines, done %v", w, n, done)}
					}
				}
			}
			intrinsics.atomic_store(&d.search.done, true)
		}
		resize(&d.filter_lines, 0)
		fb_chk(&bad, moved == 0 && n_all > 500, fmt.tprintf("%d layouts, %d with a control in another place%s%s", n_all, moved, " -- first: " if first != "" else "", first))
		return
	}
}
