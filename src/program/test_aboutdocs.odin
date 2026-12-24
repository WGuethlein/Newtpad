#+build-project-name !product
// Layer: program -- `newtpad aboutdocstest`: the license terms and the third-party
// notices are inside the exe, are right, and open from About.
//
// "Right" is checked against the files of the compiler that builds this exe: each
// license text below is read from the Odin installation at compile time, so a new
// compiler whose license or whose notices changed fails here instead of shipping
// the old words. Which of its files are linked into a release is the other half,
// and needs the release's PDB: tools\notices_check.py.
package main

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ad_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// `s` with comment marks removed and every run of white space made one space, so
	// a text in a source comment compares equal to the same text in the notices.
	ad_words :: proc(s: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		for w in strings.fields(s, context.temp_allocator) {
			if w == "//" || w == "/*" || w == "*/" {continue}
			if strings.builder_len(b) > 0 {strings.write_byte(&b, ' ')}
			strings.write_string(&b, w)
		}
		return strings.to_string(b)
	}

	// The part of `s` from `from` to the end of `to`.
	@(private = "file")
	ad_part :: proc(s, from, to: string) -> string {
		a := strings.index(s, from)
		if a < 0 {return ""}
		z := strings.index(s[a:], to)
		if z < 0 {return ""}
		return s[a:a + z + len(to)]
	}

	@(private = "file")
	ad_notices :: proc(bad: ^int) {
		fmt.println("-- the notices, against the compiler's own files --")
		ODIN := #load(ODIN_ROOT + "LICENSE", string)
		GO := #load(ODIN_ROOT + "core/math/math.odin", string)
		UNICODE := #load(ODIN_ROOT + "core/unicode/generated.odin", string)
		FIAT := #load(ODIN_ROOT + "core/crypto/_fiat/field_curve25519/field51.odin", string)
		NOTICES := #load("../../THIRD-PARTY-NOTICES.txt", string)
		have := ad_words(NOTICES)
		Row :: struct {
			who, text: string,
		}
		for r in ([]Row {
				{"Odin's license", ODIN},
				{"the Go Authors' license (round_f32, round_f64)", ad_part(GO, "Copyright (c) 2009 The Go Authors.", "POSSIBILITY OF SUCH DAMAGE.")},
				{"the Unicode License V3 (the character tables)", ad_part(UNICODE, "UNICODE LICENSE V3", "authorization of the copyright holder.")},
				{"the fiat-crypto license (the signature check)", ad_part(FIAT, "Copyright (c) 2015-2020 the fiat-crypto authors", "POSSIBILITY OF SUCH DAMAGE.")},
			}) {
			want := ad_words(r.text)
			ad_chk(bad, len(want) > 200 && strings.contains(have, want), fmt.tprintf("%s: whole and word for word (%d characters)", r.who, len(want)))
		}
		// musl's sort: Odin's file is a translation of it and does not say so, so there
		// is no text of the compiler's to compare with. Its notice is the MIT license,
		// word for word the one under Prism, and the two lines of its own.
		MIT_A :: "Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files"
		MIT_Z :: "OTHER DEALINGS IN THE SOFTWARE."
		prism := ad_part(have, "Copyright (c) 2012 Lea Verou", MIT_Z)
		musl := ad_part(have, "Copyright (C) 2011 by Lynn Ochs", MIT_Z)
		pa, ma := strings.index(prism, MIT_A), strings.index(musl, MIT_A)
		ad_chk(bad, pa > 0 && ma > 0 && len(prism) - pa > 900 && prism[pa:] == musl[ma:], fmt.tprintf("musl's license (the sort in core:slice): the whole MIT text (%d characters)", len(musl) - max(ma, 0)))
		ad_chk(bad, strings.contains(have, "Minor changes by Rich Felker for integration in musl, 2011-04-27."), "and the line about the changes in musl")
		for w in ([]string{"Feoramund", "zhibog", "Jeroen van Rijn", "Yann Collet", "Microsoft", "Prism"}) {
			ad_chk(bad, strings.contains(have, w), fmt.tprintf("credits %s", w))
		}
		for w in ([]string{"BSD-3-Clause. Copyright (c) 2016-2024", "no third-party components", "Inno Setup", "SEH shim"}) {
			ad_chk(bad, !strings.contains(have, w), fmt.tprintf("no longer says %q", w))
		}
	}

	// The rows, the press, the tab.
	@(private = "file")
	ad_tabs :: proc(bad: ^int) {
		fmt.println("-- About opens each text in a read-only tab --")
		app: App
		menu_init(&app.menu)
		app_new_scratch(&app)
		app.settings = settings_default()
		defer app_destroy(&app)
		before := app.settings
		Row :: struct {
			ctl:              Sheet_Ctl,
			label, tab, text: string,
		}
		rows := []Row{{.About_License, "License terms", "Newtpad license terms", ABOUT_LICENSE_TEXT}, {.About_Notices, "Third-party notices", "Third-party notices", ABOUT_NOTICES_TEXT}}
		for r in rows {
			sheet_open(&app, false)
			sheet_section_set(&app, .About)
			m: Sheet_Model
			sheet_model(&app, &m)
			at, _ := sheet_find(&m, r.ctl)
			ad_chk(bad, at >= 0 && m.rows[at].label == r.label, fmt.tprintf("About has a row %q with a link", r.label))
			front := app_active(&app)
			cmd := sheet_button(&app, r.ctl)
			ad_chk(bad, cmd == .None && !sheet_is_open(&app) && app_active(&app) == front, "the press closes the sheet and leaves the frame's tab alone")
			update_poll(&app, nil) // the frame's point for it
			d := app_active(&app)
			ad_chk(bad, d != nil && d != front && doc_display_name(d) == r.tab, fmt.tprintf("a tab %q is in front", doc_display_name(d)))
			if d == nil {continue}
			got := string(base.pt_collect(&d.pt, context.temp_allocator))
			ad_chk(bad, got == r.text, fmt.tprintf("it holds the whole text of the exe (%d bytes)", len(got)))
			ad_chk(bad, doc_read_only_view(d) && d.md_mode == .Preview && d.wrap, "in the Read view, which takes no typing")
			ad_chk(bad, !d.modified, "with nothing to save: it closes without a question")
			// A command that would change the text is refused in this view.
			w: plat.Window
			t: plat.Text
			command_dispatch(.Backspace, {}, &app, &w, &t, 20)
			ad_chk(bad, d.pt.length == len(r.text) && !d.modified, "Backspace changes nothing")
			// Asked for again: the same tab.
			n := app_live_count(&app)
			app_activate(&app, 0)
			about_doc_open(&app, .License if r.ctl == .About_License else .Notices)
			ad_chk(bad, app_live_count(&app) == n && app_active(&app) == d, "asked for again: the same tab comes to the front")
		}
		// By name: a sweep gives every mode one store, whose list holds other files.
		listed := 0
		for p in recent_list() {
			for r in rows {if strings.has_suffix(p, r.tab) {listed += 1}}
		}
		ad_chk(bad, listed == 0, fmt.tprintf("Recent Files does not list them (%d)", listed))
		ad_chk(bad, app.settings.md_default == before.md_default && app.settings.html_default == before.html_default, "the view other Markdown files open in is not changed")
	}

	@(private = "file")
	ad_app :: proc(app: ^App) {
		menu_init(&app.menu)
		app_new_scratch(app)
		app.settings = settings_default()
	}

	@(private = "file")
	ad_text :: proc(d: ^Document) -> string {return string(base.pt_collect(&d.pt, context.temp_allocator))}

	// Whatever a person does to the tab, its text is the exe's, and nothing of it is
	// their work.
	@(private = "file")
	ad_read_only :: proc(bad: ^int) {
		fmt.println("-- the tab is read-only for good --")
		app: App
		ad_app(&app)
		defer app_destroy(&app)
		about_doc_open(&app, .License)
		d := app_active(&app)
		w: plat.Window
		t: plat.Text
		// Every command there is, but those that leave the tab, ask Windows for
		// something, or open another surface.
		skip := []Command_Id{.Save, .Save_As, .Tab_New, .Tab_Open, .Tab_Close, .Tab_Close_This, .Tab_Close_Others, .Tab_Next, .Tab_Prev, .Exit, .Open_Link, .Open_Link_At, .Tab_Reveal, .Tab_Copy_Path, .Copy, .Cut, .Paste, .Copy_Cell, .Copy_Row, .Find_Paste, .Settings_File_Edit, .Theme_Edit, .Keys_Edit, .Rules_Edit, .Open_Logs_Folder, .Open_Recovered_Folder, .Open_Themes_Folder, .Open_Languages_Folder, .Check_For_Updates, .Update_Install, .Update_Restart, .Install_Newtpad, .Install_Decline, .License_Enter, .License_Remove, .License_Buy, .Reopen_Closed_Tab, .Open_Recent, .Region_Activate, .Footer_Activate, .Menu_Activate, .Palette_Confirm, .Settings_Pick, .Theme_Set}
		changed := make([dynamic]Command_Id, 0, 8, context.temp_allocator)
		left := make([dynamic]Command_Id, 0, 8, context.temp_allocator)
		for payload in ([]int{0, 1}) {
			for cmd in Command_Id {
				if cmd == .None || slice.contains(skip, cmd) {continue}
				app.menu.ctx_payload = payload
				d.cursor, d.anchor = 5, 9
				command_dispatch(cmd, {}, &app, &w, &t, 20)
				if app_active(&app) != d {continue}
				if ad_text(d) != ABOUT_LICENSE_TEXT || d.modified {
					append(&changed, cmd)
					d.modified = false
				}
				if !doc_read_only_view(d) || d.md_mode != .Preview || d.table {
					append(&left, cmd)
					d.md_mode, d.table = .Preview, false
				}
				menu_close(&app)
				palette_close(&app)
				if d.find.active {find_close(d)}
				d.filter = false
			}
		}
		ad_chk(bad, len(changed) == 0, fmt.tprintf("no command changes its text or marks it changed (%v)", changed))
		for app.notice != "" {notice_next(&app)}
		for cmd in ([]Command_Id{.Toggle_Wrap, .Toggle_Field_Wrap}) {command_dispatch(cmd, {}, &app, &w, &t, 20)}
		ad_chk(bad, app.notice == "", fmt.tprintf("word wrap does not send anybody to a key that this tab refuses (%q)", app.notice))
		ad_chk(bad, len(left) == 0, fmt.tprintf("no command takes it out of the Read view (%v)", left))
		for m in ([]Md_Mode{.Off, .Split}) {
			d.md_mode = m
			ad_chk(bad, doc_read_only_view(d), fmt.tprintf("and in %v it would still take no typing", m))
		}
		d.md_mode = .Preview
		ad_chk(bad, !footer_offers_md_views(d) && !footer_offers_table(d), "the footer offers no Write, Split or Table for it")

		// Find in All Tabs: the other tab is changed, this one is not.
		o := new(Document)
		doc_from_content_into(o, transmute([]u8)strings.clone("the software here\n"), "", .UTF8)
		app_activate(&app, app_add(&app, o))
		find_open(o, true)
		for c in "software" {find_input_rune(o, c)}
		o.find.field = 1
		for c in "XX" {find_input_rune(o, c)}
		find_wait(o)
		app.find_all = true
		tabs := find_all_replace_all(&app).tabs
		ad_chk(bad, strings.contains(ad_text(o), "XX") && ad_text(d) == ABOUT_LICENSE_TEXT && !d.modified, fmt.tprintf("Replace in all tabs: the other tab only (%d tab(s))", tabs))
		find_all_stop(&app)
		ad_chk(bad, !tab_can_detach(d), "it cannot be dragged into a window of its own")
	}

	// The one file name in the license is a link in the Read view.
	@(private = "file")
	ad_link :: proc(bad: ^int) {
		fmt.println("-- the license's link to the notices --")
		app: App
		ad_app(&app)
		defer app_destroy(&app)
		about_doc_open(&app, .License)
		lic := app_active(&app)
		found := links_scan(ABOUT_NOTICES_FILE)
		ad_chk(bad, strings.contains(ABOUT_LICENSE_TEXT, ABOUT_NOTICES_FILE) && len(found) == 1, "the license names the file, and that is a link")
		ad_chk(bad, about_tab_link(&app, lic, ABOUT_NOTICES_FILE) && app_active(&app) == lic, "it is answered, and the frame's tab stays until the frame's point")
		update_poll(&app, nil)
		ad_chk(bad, app_active(&app) != lic && ad_text(app_active(&app)) == ABOUT_NOTICES_TEXT, "then the notices are in front")
		ad_chk(bad, !about_tab_link(&app, lic, "other.txt") && !about_tab_link(&app, app.docs[0], ABOUT_NOTICES_FILE) && !about_tab_link(&app, nil, ABOUT_NOTICES_FILE), "any other name, and any other tab, goes the ordinary way")
		// link_follow asks it. Whether a click ever gets there is another question (the
		// pane first asks if this is a link at all): linkclicktest.py makes the click.
		w: plat.Window
		t: plat.Text
		for d, i in app.docs {if d == lic {app_activate(&app, i)}}
		link_follow(&app, &t, &w, lic, ABOUT_NOTICES_FILE, found[0])
		update_poll(&app, nil)
		ad_chk(bad, ad_text(app_active(&app)) == ABOUT_NOTICES_TEXT && app.notice_kind != .Error, fmt.tprintf("link_follow opens them (%q)", app.notice))
	}

	// Not a file, not a session's tab, not a text to keep.
	@(private = "file")
	ad_not_work :: proc(bad: ^int) {
		fmt.println("-- the tab is nobody's work: nothing keeps it --")
		root := fmt.tprintf("%s\\ad-store", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		plat.dir_create(root)
		was := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		os.set_env("NEWTPAD_SESSION_DIR", root)
		defer {
			os.set_env("NEWTPAD_SESSION_DIR", was)
			os.remove_all(root)
		}
		mark := "Newtpad" // in both texts
		app: App
		ad_app(&app)
		defer app_destroy(&app)
		o := new(Document)
		doc_from_content_into(o, transmute([]u8)strings.clone("my own words\n"), "", .UTF8)
		app_activate(&app, app_add(&app, o))
		about_doc_open(&app, .License)
		about_doc_open(&app, .Notices)
		d := app_active(&app)
		ad_chk(bad, d.path == "", fmt.tprintf("it has no file (%q)", d.path))
		ad_chk(bad, session_save(&app), "the session is saved")
		all := ad_folder(root)
		ad_chk(bad, strings.contains(all, "my own words") && !strings.contains(all, ABOUT_LICENSE_TEXT[:60]) && !strings.contains(all, "license terms") && !strings.contains(all, "hird-party"), "my own text is in the store, and nothing of the two texts or their names")
		ad_chk(bad, d.backup_slot == 0 && !d.backup_failed && !doc_backup_skipped(d), "no backup of it, and none is missing")

		// A crash: the journal, and the message.
		emergency_prepare(&app)
		ad_chk(bad, emergency_write(&app), "the crash save is whole")
		emergency_close()
		b, _ := plat.file_read_all(fmt.tprintf("%s\\%s", root, EMERG_FILE), context.temp_allocator)
		ad_chk(bad, strings.contains(string(b), "my own words") && !strings.contains(string(b), ABOUT_LICENSE_TEXT[:60]) && !strings.contains(string(b), "hird-party"), "it holds my own text and not theirs")
		ad_chk(bad, device_lost_text(&app, false, false) == "Newtpad could not save the changes in:\n    an untitled tab", fmt.tprintf("a message about lost work names my tab only (%q)", device_lost_text(&app, false, false)))

		// Closed: it is not on the list for Reopen Closed Tab.
		n := len(app.closed)
		closed_push(&app, d)
		ad_chk(bad, len(app.closed) == n, "a close does not put it on the list of closed tabs")
		w: plat.Window
		t: plat.Text
		live := app_live_count(&app)
		command_dispatch(.Tab_Close, {}, &app, &w, &t, 20)
		ad_chk(bad, app_live_count(&app) == live - 1 && !question_active(&app), "it closes with no question")
		command_dispatch(.Reopen_Closed_Tab, {}, &app, &w, &t, 20)
		ad_chk(bad, app_live_count(&app) == live - 1, "and Reopen Closed Tab does not bring it back")
		about_doc_open(&app, .Notices)
		ad_chk(bad, app_live_count(&app) == live && ad_text(app_active(&app)) == ABOUT_NOTICES_TEXT, "About opens it again, with the text of this exe")
	}

	// The question before a window closes, and the wait at a sign-out: both ask whether
	// a text would be lost. With Restore session off and with no store at all, where
	// every unsaved text is at risk. (Compiled where those two are: windowclosetest.)
	when #exists("test_windowclose.odin") {
		@(private = "file")
		ad_close :: proc(bad: ^int) {
			fmt.println("-- a close and a sign-out do not wait for it --")
			root := fmt.tprintf("%s\\ad-close", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
			plat.dir_create(root)
			was := strings.clone(os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
			os.set_env("NEWTPAD_SESSION_DIR", root)
			defer {
				os.set_env("NEWTPAD_SESSION_DIR", was)
				os.remove_all(root)
			}
			for restore in ([]bool{true, false}) {
				for owns in ([]bool{true, false}) {
					app: App
					ad_app(&app)
					defer app_destroy(&app)
					app.settings.restore_session = restore
					about_doc_open(&app, .License)
					about_doc_open(&app, .Notices)
					d := app_active(&app)
					ad_chk(bad, !doc_unsaved(d) && !session_risk_known(&app, owns), fmt.tprintf("restore %v, own store %v: it is not unsaved, and a sign-out does not wait", restore, owns))
					w: plat.Window
					stays := window_close_request(&app, &w, owns, true)
					ad_chk(bad, !stays && !question_active(&app), fmt.tprintf("restore %v, own store %v: the window closes with no question", restore, owns))
					ad_chk(bad, len(session_keep(&app, owns, true, forced = true)) == 0 && !strings.contains(ad_folder(root), ABOUT_LICENSE_TEXT[:60]), fmt.tprintf("restore %v, own store %v: and a forced save writes nothing of it", restore, owns))
					// The control: a text of my own in the same window is asked about.
					if !restore {
						o := new(Document)
						doc_from_content_into(o, transmute([]u8)strings.clone("my own words\n"), "", .UTF8)
						app_activate(&app, app_add(&app, o))
						ad_chk(bad, session_risk_known(&app, owns), fmt.tprintf("restore %v, own store %v: a text of my own is waited for", restore, owns))
					}
				}
			}
		}
	} else {
		@(private = "file")
		ad_close :: proc(bad: ^int) {}
	}

	// Every file below `dir`, one after the other.
	@(private = "file")
	ad_folder :: proc(dir: string) -> string {
		b := strings.builder_make(context.temp_allocator)
		names, _ := plat.dir_entries(dir, context.temp_allocator)
		for n in names {
			f := fmt.tprintf("%s\\%s", dir, n)
			strings.write_string(&b, n)
			if _, is_dir := plat.path_exists(f); is_dir {
				strings.write_string(&b, ad_folder(f))
			} else if data, ok := plat.file_read_all(f, context.temp_allocator); ok {
				strings.write_bytes(&b, data)
			}
		}
		return strings.to_string(b)
	}

	// Save As makes an ordinary file of it.
	@(private = "file")
	ad_save_as :: proc(bad: ^int) {
		fmt.println("-- Save As: the copy is an ordinary file --")
		app: App
		ad_app(&app)
		defer app_destroy(&app)
		about_doc_open(&app, .License)
		d := app_active(&app)
		to := fmt.tprintf("%s\\my copy.md", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		defer plat.file_delete(to)
		r := save_request(&app, d, to, nil)
		disk, _ := plat.file_read_all(to, context.temp_allocator)
		ad_chk(bad, r == .Saved && string(disk) == ABOUT_LICENSE_TEXT && doc_display_name(d) == "my copy.md", fmt.tprintf("the whole text is in the file, and the tab is that file now (%v, %q)", r, doc_display_name(d)))
		w: plat.Window
		t: plat.Text
		app.menu.ctx_payload = int(Md_Mode.Off)
		command_dispatch(.Md_View_Set, {}, &app, &w, &t, 20)
		d.cursor, d.anchor = 0, 0
		doc_insert_text(d, transmute([]u8)string("mine "))
		ad_chk(bad, d.md_mode == .Off && !doc_read_only_view(d) && d.modified && strings.has_prefix(ad_text(d), "mine "), "it can be put in Write and edited")
		ad_chk(bad, footer_offers_md_views(d) && tab_can_detach(d), "with the views and the tear-off of any file")
		n := app_live_count(&app)
		about_doc_open(&app, .License)
		ad_chk(bad, app_live_count(&app) == n + 1 && app_active(&app) != d && ad_text(app_active(&app)) == ABOUT_LICENSE_TEXT, "About opens the exe's own text beside it")
	}

	@(private = "file")
	ad_fit :: proc(bad: ^int) {
		fmt.println("-- the rows are shown whole --")
		for s in FIT_SIZES {
			g := new(Fit_Gpu)
			defer free(g)
			if !fit_begin(g, s[0], s[1], u32(s[2])) {ad_chk(bad, false, "an offscreen device");return}
			defer fit_end(g)
			for l in ([]string{"License terms", "Third-party notices"}) {
				whole, d := fit_about(g, l, f32(s[0]), f32(s[1]))
				ad_chk(bad, whole && d != "", fmt.tprintf("%dx%d @%d%%: %s (%q)", s[0], s[1], s[2] * 100 / 96, l, d))
			}
		}
	}

	about_docs_test :: proc() -> int {
		bad := 0
		ad_notices(&bad)
		ad_tabs(&bad)
		ad_read_only(&bad)
		ad_link(&bad)
		ad_not_work(&bad)
		ad_close(&bad)
		ad_save_as(&bad)
		ad_fit(&bad)
		return bad
	}
}
