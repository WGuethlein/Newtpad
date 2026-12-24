#+build-project-name !product
// Layer: program -- nohtmltest: the program without the HTML view (html_switch.odin).
//
//   1. an .html file is a text file with colors, like .xml: no view, no switch in the
//      footer, no submenu, no command, nothing on a Settings page, and Ctrl+M says so;
//      Format document and the colors are there;
//   2. what an older version stored is kept and not used: settings.txt, keys.txt;
//   3. a session of v0.143.15 with HTML tabs in Read and Split opens as text at the same
//      place, unsaved text untouched, and session.txt and closed.txt still name the view
//      afterwards, for the version that has it.
//
// The dispatch arm is in test_modes.odin (modeguardtest and the sweep read it there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS && !HTML_VIEW {
	@(private = "file")
	nh_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// Words that only the HTML view would say.
	@(private = "file")
	nh_says :: proc(s: string) -> bool {
		l := strings.to_lower(s, context.temp_allocator)
		return strings.contains(l, "html") || strings.contains(l, "images from the internet")
	}

	@(private = "file")
	nh_page :: proc(n: int) -> string {
		sb := strings.builder_make()
		strings.write_string(&sb, "<!doctype html>\n<html><body>\n")
		for k in 0 ..< n {fmt.sbprintf(&sb, "<p>paragraph %d <img src=\"https://img.example.com/%d.png\"></p>\n", k, k)}
		strings.write_string(&sb, "</body></html>\n")
		return strings.to_string(sb)
	}

	// The view that the store's text file names for each of its tabs, in order.
	@(private = "file")
	nh_modes :: proc(field: int, name: string) -> string {
		dir, _ := session_dir()
		if name == "closed.txt" {dir, _ = session_root()}
		data, _ := plat.file_read_all(fmt.tprintf("%s\\%s", dir, name), context.temp_allocator)
		out := strings.builder_make(context.temp_allocator)
		for line in strings.split_lines(string(data), context.temp_allocator) {
			p := strings.split(line, " ", context.temp_allocator)
			if len(p) > field + 1 && len(p[0]) > 0 && p[0][0] >= '0' && p[0][0] <= '9' {strings.write_string(&out, p[field])}
		}
		return strings.to_string(out)
	}

	no_html_view_test :: proc() -> int {
		bad := 0
		dir := fmt.aprintf("%s\\newtpad-nohtmltest-%d", os.get_env("TEMP", context.temp_allocator), time.tick_now()._nsec % 1000000007)
		os.make_directory(dir)
		page := nh_page(300)
		one, two, md := fmt.aprintf("%s\\one.html", dir), fmt.aprintf("%s\\two.htm", dir), fmt.aprintf("%s\\note.md", dir)
		_ = os.write_entire_file(one, transmute([]u8)page)
		_ = os.write_entire_file(two, transmute([]u8)page)
		_ = os.write_entire_file(md, transmute([]u8)string("# Note\n\ntext\n"))
		defer {
			for f in ([]string{one, two, md}) {os.remove(f)}
			os.remove(dir)
		}
		tt: plat.Text
		dummy: plat.Window

		fmt.println("-- 1. an .html file is a text file with colors --")
		{
			a: App
			menu_init(&a.menu)
			a.settings = settings_default()
			a.settings.html_default, a.settings.md_default = .Preview, .Preview // as an older version learned it
			app_open_path(&a, one)
			d := app_active(&a)
			lexer, _, _, _ := doc_lexer(d)
			nh_chk(&bad, doc_file_type(d) == .Html && lexer != nil && format_kind_for(d) == .Html, "its type is HTML, with colors and Format document")
			nh_chk(&bad, d.md_mode == .Off && !doc_can_markdown(d), fmt.tprintf("it opens as text, whatever settings.txt learned, and no view fits it (%v)", d.md_mode))
			nh_chk(&bad, !footer_offers_md_views(d), "the footer has no Write | Split | Read")
			l := session_line_of(d, -1)
			nh_chk(&bad, l.md_mode == 0, "...and the session does not say that it had one")
			rev := d.revision
			command_dispatch(.Toggle_Preview, {}, &a, &dummy, &tt, 10)
			command_dispatch(.Md_View_Set, {}, &a, &dummy, &tt, 10)
			command_dispatch(.Html_Show_Remote_Images, {}, &a, &dummy, &tt, 10)
			nh_chk(&bad, d.md_mode == .Off && d.revision == rev && d.html == nil, "Ctrl+M, the menu's command and the images command do nothing to it")
			menu_open_target(&a, editor_ctx_items, 10, 10, menu_editor_target(d, 0))
			nh_chk(&bad, raw_data(a.menu.ctx_items) == raw_data(editor_ctx_items), "its context menu is that of a text file")
			menu_close(&a)

			said := ""
			for cmd in Command_Id {if command_in_palette(cmd) && nh_says(command_table[cmd].title) {said = command_table[cmd].title}}
			nh_chk(&bad, said == "", fmt.tprintf("no command in the palette speaks of the view (%q)", said))
			for m in menus {for it in m.items {if nh_says(it.text) || it.cmd == .Html_Show_Remote_Images {said = it.text if it.text != "" else "a row"}}}
			nh_chk(&bad, said == "", fmt.tprintf("no menu row does (%q)", said))
			rows := 0
			for s in Sheet_Section {
				a.sheet.section = s
				m: Sheet_Model
				sheet_model(&a, &m)
				for k in 0 ..< m.n {
					rows += 1
					if nh_says(m.rows[k].label) || nh_says(m.rows[k].desc) {said = m.rows[k].label}
				}
			}
			nh_chk(&bad, said == "" && rows > 10, fmt.tprintf("no row of Settings does (%q, %d rows)", said, rows))
			app_destroy(&a)

			// A tab with no file, whose text is a page: the same.
			u := new(Document)
			doc_from_content_into(u, transmute([]u8)strings.clone(page), "", .UTF8)
			nh_chk(&bad, doc_file_type(u) == .Html && !doc_can_markdown(u), "a page in a tab with no file has no view either")
			doc_close(u)
			free(u)
		}

		fmt.println("-- 2. settings.txt and keys.txt of an older version --")
		{
			fresh := settings_serialize(settings_default())
			nh_chk(&bad, !strings.contains(fresh, "html"), "a new settings.txt has no line about it")
			p, _ := settings_path()
			for v in ([]string{"html_remote_images 1\nhtml_default 1\n", "html_remote_images 0\nhtml_default 0\n", "html_default 2\n"}) {
				plat.file_write_atomic(p, transmute([]u8)strings.concatenate({"newtpad-settings 1\nfont_size 17\n", v}, context.temp_allocator))
				s := settings_load()
				s.font_size = 18
				settings_save(s)
				got, _ := plat.file_read_all(p, context.temp_allocator)
				kept := true
				for line in strings.split_lines(strings.trim_space(v), context.temp_allocator) {if !strings.contains(string(got), fmt.tprintf("\n%s\n", line)) {kept = false}}
				nh_chk(&bad, kept && strings.contains(string(got), "font_size 18"), fmt.tprintf("a save keeps %q", v))
			}
			settings_save(settings_default())

			km := keymap_parse("ctrl+alt+g = Undo\nctrl+alt+g = Html_Show_Remote_Images\nctrl+alt+h = html_show_remote_images\n")
			nh_chk(&bad, len(km.entries) == 1 && km.entries[0].cmd == .Undo, fmt.tprintf("a key for the images command is no key: the line before it stands (%d keys)", len(km.entries)))
			nh_chk(&bad, keymap_reject_total(km) == 0, fmt.tprintf("...and no line counts as refused, so nothing is said (%d)", keymap_reject_total(km)))
			keymap_destroy(&km)
			nh_chk(&bad, !strings.contains(keymap_seed_text(), "Html"), "a new keys.txt does not name the command")
		}

		fmt.println("-- 3. a session of the version that had the view --")
		for later in ([]bool{false, true}) {
			top := strings.index(page, "<p>paragraph 150 ")
			mark := strings.index(page, "<p>paragraph 151 ")
			{
				// What v0.143.15 stores: the same fields, with the view set.
				w: App
				w.settings = settings_default()
				app_open_path(&w, one)
				d := app_active(&w)
				d.md_mode, d.top, d.cursor, d.anchor = .Preview, top, top + 5, top + 5
				append(&d.bookmarks, mark)
				app_open_path(&w, two)
				d = app_active(&w)
				doc_insert_text(d, transmute([]u8)string("<!-- unsaved -->\n"))
				d.md_mode, d.top, d.cursor, d.anchor = .Split, top, top + 7, top + 7
				u := new(Document)
				doc_from_content_into(u, transmute([]u8)strings.clone(page), "", .UTF8)
				u.modified = true
				u.md_mode, u.top = .Split, top
				app_add(&w, u)
				app_open_path(&w, md)
				app_active(&w).md_mode = .Split
				nh_chk(&bad, session_save(&w), "fixture: the session is stored")
				closed_push(&w, w.docs[0])
				app_destroy(&w)
				nh_chk(&bad, nh_modes(10, "session.txt") == "1222", fmt.tprintf("fixture: Read, Split, Split, and a note in Split (%s)", nh_modes(10, "session.txt")))
			}
			for round in 1 ..= 2 { 	// the second time from what this version stored
				r: App
				r.settings = settings_default()
				r.later.on = later
				ok := session_restore(&r)
				name := fmt.tprintf("start %d%s", round, ", files read later" if later else "")
				if later && len(r.docs) == 4 {
					w := r.docs[0]
					nh_chk(&bad, w.later != nil && !footer_offers_md_views(w) && session_line_of(w, -1).md_mode == 1, fmt.tprintf("%s: a tab that waits for its file has no view switch, and the session keeps its view", name))
				}
				tabs_load_all(&r)
				if !ok || len(r.docs) != 4 {
					nh_chk(&bad, false, fmt.tprintf("%s: the four tabs come back (%d)", name, len(r.docs)))
					app_destroy(&r)
					break
				}
				a, b, u, n := r.docs[0], r.docs[1], r.docs[2], r.docs[3]
				nh_chk(&bad, a.md_mode == .Off && b.md_mode == .Off && u.md_mode == .Off, fmt.tprintf("%s: the HTML tabs are text (%v, %v, %v)", name, a.md_mode, b.md_mode, u.md_mode))
				nh_chk(&bad, n.md_mode == .Split, fmt.tprintf("%s: the Markdown tab is in Split as before (%v)", name, n.md_mode))
				nh_chk(&bad, a.top == top && b.top == top && u.top == top && a.cursor == top + 5 && b.cursor == top + 7, fmt.tprintf("%s: at the same place in the file (%d, %d, %d; want %d)", name, a.top, b.top, u.top, top))
				nh_chk(&bad, len(a.bookmarks) == 1 && a.bookmarks[0] == mark, fmt.tprintf("%s: the bookmark is there", name))
				buf := make([]u8, b.pt.length, context.temp_allocator)
				base.pt_read(&b.pt, 0, buf)
				nh_chk(&bad, doc_unsaved(b) && string(buf) == strings.concatenate({"<!-- unsaved -->\n", page}, context.temp_allocator), fmt.tprintf("%s: the unsaved text is whole, and still unsaved", name))
				if round == 1 {
					doc_reload(a) // the file changed on the disk: the view that is kept stays
					nh_chk(&bad, a.md_mode == .Off && a.top == top, "after a reload it is text, at its place")
				}
				session_save(&r)
				nh_chk(&bad, nh_modes(10, "session.txt") == "1222", fmt.tprintf("%s: session.txt still names the views (%s)", name, nh_modes(10, "session.txt")))
				if round == 2 {
					doc_type_set(a, .Markdown, .User)
					l := session_line_of(a, -1)
					nh_chk(&bad, l.md_mode == 0, fmt.tprintf("called Markdown now, it is a text in Write, and is stored so (%d)", l.md_mode))
					doc_type_set(a, .Html, .User)
					r.active = 0
					closed_push(&r, a)
					nh_chk(&bad, nh_modes(4, "closed.txt") == "1", fmt.tprintf("closed.txt names the view too (%s)", nh_modes(4, "closed.txt")))
					app_drop(&r, 0)
					closed_reopen(&r)
					d := app_active(&r)
					nh_chk(&bad, d != nil && d.path == one && d.md_mode == .Off && d.top == top, "Reopen Closed Tab gives the text, at its place")
				}
				app_destroy(&r)
				free_all(context.temp_allocator)
			}
		}
		empty: App
		app_new_scratch(&empty)
		closed_clear(&empty)
		closed_save(&empty)
		session_save(&empty)
		app_destroy(&empty)
		return bad
	}
}

// A mode of the other build says so and ends: without an arm it would open a window.
when NEWTPAD_TESTS {
	html_mode_absent :: proc() -> int {
		fmt.printfln("%s: not in this build, which is made %s the HTML view (html_switch.odin)", os.args[1], "with" if HTML_VIEW else "without")
		os.exit(2)
	}
}
when NEWTPAD_TESTS && HTML_VIEW {
	no_html_view_test :: html_mode_absent
}
when NEWTPAD_TESTS && !HTML_VIEW {
	html_shadow_test_run :: html_mode_absent
	html_sync_test_run :: html_mode_absent
	html_reader_test_run :: html_mode_absent
	html_fuzz_test_run :: html_mode_absent
	html_link_test_run :: html_mode_absent
	html_image_test_run :: html_mode_absent
	html_swap_test_run :: html_mode_absent
	html_view_test_run :: html_mode_absent
	html_perf_test_run :: html_mode_absent
	html_remote_test_run :: html_mode_absent
	html_placeholder_test_run :: html_mode_absent
}
