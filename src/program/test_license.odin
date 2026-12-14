// Layer: program -- licensetest, the license through the App (license spec §9;
// HANDOFF §6fc). One argument, exits non-zero on a failure.
//
// THE RULES: the store is NEWTPAD_SESSION_DIR (a missing one is a failure, never
// the real %APPDATA%\Newtpad); the keys are a fixed TEST seed (never the owner's
// license key); the clipboard is the virtual one; Buy is counted, never opened;
// "today" is injected (g_license_test_today), so no case depends on the clock.
package main

import "core:fmt"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	lt_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	lt_read :: proc(path: string) -> string {
		b, ok := plat.file_read_all(path, context.temp_allocator)
		return string(b) if ok else ""
	}

	@(private = "file")
	lt_exists :: proc(path: string) -> bool {
		e, _ := plat.path_exists(path)
		return e
	}

	@(private = "file")
	lt_paths :: proc() -> (lic, state: string) {
		dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		return fmt.tprintf("%s\\license.txt", dir), fmt.tprintf("%s\\license-state.txt", dir)
	}

	@(private = "file")
	lt_clean :: proc() {
		lic, state := lt_paths()
		plat.file_delete(lic)
		plat.file_delete(state)
	}

	@(private = "file")
	lt_good :: proc() -> string {
		return license_test_block("Jane Example", "txn_01test", {2026, 12, 20}, {2029, 12, 20})
	}

	@(private = "file")
	lt_app :: proc(app: ^App) {
		menu_init(&app.menu)
		app_new_scratch(app)
		app.settings = settings_default()
	}

	@(private = "file")
	lt_quiet :: proc(app: ^App) {
		for app.notice != "" {notice_next(app)}
	}

	@(private = "file")
	lt_about :: proc(app: ^App) -> (desc: string, buy, paste, remove: bool) {
		app.sheet.section = .About
		app.sheet.font = false
		m: Sheet_Model
		sheet_model(app, &m)
		for r in 0 ..< m.n {
			if m.rows[r].label == "License" {desc = m.rows[r].desc}
		}
		r1, _ := sheet_find(&m, .License_Buy)
		r2, _ := sheet_find(&m, .License_Paste)
		r3, _ := sheet_find(&m, .License_Remove)
		return desc, r1 >= 0, r2 >= 0, r3 >= 0
	}

	// Whether the palette offers `cmd` for the query "license".
	@(private = "file")
	lt_palette_has :: proc(app: ^App, cmd: Command_Id) -> bool {
		palette_open(app)
		append(&app.palette.query, "license")
		palette_recompute(app)
		found := false
		for r in app.palette.results {if r.is_cmd && r.cmd == cmd {found = true}}
		app.palette.active = false
		clear(&app.palette.query)
		return found
	}

	// --- entering a key ------------------------------------------------------------

	@(private = "file")
	lt_enter :: proc(bad: ^int) {
		fmt.println("-- entering a key: checked at once, one line, only a good key stored --")
		lt_clean()
		lic, _ := lt_paths()
		app: App
		lt_app(&app)
		license_start(&app)
		desc, buy, paste, remove := lt_about(&app)
		lt_chk(bad, strings.has_prefix(desc, "Not licensed.") && strings.contains(desc, "$30") && buy && paste && !remove, fmt.tprintf("About, no key: %q with Buy license and Paste license key", desc))
		lt_chk(bad, !strings.contains(strings.to_lower(desc, context.temp_allocator), "one-time") && !strings.contains(strings.to_lower(desc, context.temp_allocator), "one time"), "About never says one-time")
		lt_chk(bad, sheet_button(&app, .License_Paste) == .License_Enter && sheet_button(&app, .License_Buy) == .License_Buy, "About's buttons run Enter License Key and Buy")
		lt_chk(bad, lt_palette_has(&app, .License_Buy) && lt_palette_has(&app, .License_Enter), "the palette offers Buy a License and Enter License Key")

		Bad_Case :: struct {
			why, text, want: string,
		}
		damaged, _ := strings.replace(lt_good(), "name Jane Example", "name Jane Exemple", 1, context.temp_allocator)
		cases := []Bad_Case {
			{"empty clipboard", "", "The clipboard has no text"},
			{"not a key", "hello, here is my key: 1234", "This is not a Newtpad license key"},
			{"one character changed", damaged, "damaged"},
			{"a key ID this build does not trust", license_test_block("Jane", "txn_01test", {2026, 12, 20}, {2029, 12, 20}, "t9"), "needs a newer version"},
		}
		for c in cases {
			lt_quiet(&app)
			plat.clipboard_set_text(nil, c.text)
			license_enter_clipboard(&app, nil)
			lt_chk(bad, !app.license.have && !lt_exists(lic) && app.notice_kind == .Error && app.notice_id == .License_Result && strings.contains(app.notice, c.want), fmt.tprintf("%s: refused, nothing stored, one line: %q", c.why, app.notice))
		}
		// Revoked: no hostile word, evaluation.
		g_license_test_revoked = "order txn_rev\n"
		lt_quiet(&app)
		plat.clipboard_set_text(nil, license_test_block("Jane", "txn_rev", {2026, 12, 20}, {2029, 12, 20}))
		license_enter_clipboard(&app, nil)
		lt_chk(bad, !app.license.have && !lt_exists(lic) && app.notice == "Newtpad cannot use this license key. Newtpad still works as before.", fmt.tprintf("a revoked key: evaluation, a plain line: %q", app.notice))
		// The good key, as the email has it (CRLF, quoted, the words around it).
		lt_quiet(&app)
		mail, _ := strings.replace_all(lt_good(), "\n", "\r\n> ", context.temp_allocator)
		plat.clipboard_set_text(nil, strings.concatenate({"Hi Jane,\r\n\r\n> ", mail, "\r\nThanks!\r\n"}, context.temp_allocator))
		license_enter_clipboard(&app, nil)
		lt_chk(bad, app.license.have && app.notice_kind == .Success && app.notice == "License accepted. Licensed to Jane Example. Updates until 2029-12-20.", fmt.tprintf("the key from the email: accepted, one line: %q", app.notice))
		lt_chk(bad, lt_read(lic) == lt_good(), "license.txt holds the canonical block")
		desc, buy, paste, remove = lt_about(&app)
		lt_chk(bad, desc == "Licensed to Jane Example. Updates until 2029-12-20." && remove && !buy && !paste, fmt.tprintf("About, licensed: %q with Remove license key only", desc))
		// An older key (fewer updates) found in the mail after a renewal: kept out.
		lt_quiet(&app)
		plat.clipboard_set_text(nil, license_test_block("Jane Example", "txn_00old", {2026, 12, 14}, {2029, 12, 14}))
		license_enter_clipboard(&app, nil)
		lt_chk(bad, app.license.have && app.license.lic.until == {2029, 12, 20} && lt_read(lic) == lt_good() && app.notice == "Newtpad kept your current license key: it has updates until 2029-12-20, and this key only until 2029-12-14.", fmt.tprintf("a key with an earlier updates-until: the current key kept, one line: %q", app.notice))
		// A renewal (a later window): replaces it.
		lt_quiet(&app)
		renewal := license_test_block("Jane Example", "txn_02renew", {2029, 12, 1}, {2032, 12, 1})
		plat.clipboard_set_text(nil, renewal)
		license_enter_clipboard(&app, nil)
		lt_chk(bad, app.license.lic.until == {2032, 12, 1} && lt_read(lic) == renewal, "a renewal key (a later window) replaces it")
		// A name with bidi and zero-width characters: shown without them.
		lt_quiet(&app)
		plat.clipboard_set_text(nil, license_test_block("Jane\u202eelpmaxE\u200b", "txn_03bidi", {2029, 12, 2}, {2032, 12, 2}))
		license_enter_clipboard(&app, nil)
		desc, _, _, _ = lt_about(&app)
		lt_chk(bad, app.license.have && desc == "Licensed to JaneelpmaxE. Updates until 2032-12-02." && !strings.contains(app.notice, "\u202e"), fmt.tprintf("a bidi override in the name: shown without it (%q)", desc))
		plat.file_write_atomic(lic, transmute([]u8)lt_good())
		app_destroy(&app)

		// The next start reads it back.
		app2: App
		lt_app(&app2)
		license_start(&app2)
		lt_chk(bad, app2.license.have && base.license_name(&app2.license.lic) == "Jane Example", "the next start reads license.txt and checks it again")
		// Remove: the file goes, About offers Buy again.
		lt_quiet(&app2)
		license_remove(&app2)
		desc, buy, paste, remove = lt_about(&app2)
		lt_chk(bad, !app2.license.have && !lt_exists(lic) && app2.notice == "License key removed. Newtpad works as before." && buy && paste && !remove, fmt.tprintf("Remove: the file is gone, About offers Buy again (%q)", app2.notice))
		lt_quiet(&app2)
		license_remove(&app2)
		lt_chk(bad, app2.notice == "There is no license key to remove.", "Remove with no key: says so")
		app_destroy(&app2)

		// A tampered license.txt: evaluation, the file left alone.
		tampered, _ := strings.replace(lt_good(), "updates-until 2029-12-20", "updates-until 2099-12-20", 1, context.temp_allocator)
		plat.file_write_atomic(lic, transmute([]u8)tampered)
		app3: App
		lt_app(&app3)
		license_start(&app3)
		lt_chk(bad, !app3.license.have && lt_read(lic) == tampered, "a tampered license.txt (a later window): evaluation, the file left in place")
		app_destroy(&app3)
		// A license.txt over 64 KB is not read at all (its size is checked first).
		huge := strings.concatenate({lt_good(), strings.repeat(" ", base.LICENSE_INPUT_MAX, context.temp_allocator)}, context.temp_allocator)
		plat.file_write_atomic(lic, transmute([]u8)huge)
		app6: App
		lt_app(&app6)
		license_start(&app6)
		lt_chk(bad, !app6.license.have, "a license.txt over 64 KB: not read, evaluation")
		app_destroy(&app6)
		// A revoked one, stored by an older build.
		plat.file_write_atomic(lic, transmute([]u8)license_test_block("Jane", "txn_rev", {2026, 12, 20}, {2029, 12, 20}))
		app4: App
		lt_app(&app4)
		license_start(&app4)
		lt_chk(bad, !app4.license.have, "a stored key this build revokes: evaluation")
		app_destroy(&app4)
		g_license_test_revoked = ""
		lt_clean()

		// Buy: counted, never opened, and only when asked.
		n := g_license_buy_count
		app5: App
		lt_app(&app5)
		license_buy(&app5)
		lt_chk(bad, g_license_buy_count == n + 1, "Buy opens the page once (counted in a test build, no browser)")
		lt_chk(bad, strings.has_prefix(LICENSE_BUY_URL, "https://"), "the buy page is https")
		app_destroy(&app5)
	}

	// --- the reminder ----------------------------------------------------------------

	@(private = "file")
	Lt_Save :: struct {
		app:  App,
		w:    plat.Window,
		path: string,
		n:    int,
	}

	// One edit and one REAL save of a temp file: true when it reached the disk.
	@(private = "file")
	lt_save :: proc(s: ^Lt_Save) -> bool {
		d := app_active(&s.app)
		if d == nil {return false}
		d.cursor = d.pt.length
		d.anchor = d.cursor
		s.n += 1
		doc_insert_text(d, transmute([]u8)fmt.tprintf("%d\n", s.n))
		r := save_request(&s.app, d, d.path, &s.w)
		body := lt_read(s.path)
		tail := fmt.tprintf("%d\n", s.n)
		return r == .Saved && len(body) >= len(tail) && body[len(body) - len(tail):] == tail
	}

	@(private = "file")
	lt_reminded :: proc(s: ^Lt_Save) -> bool {
		shown := s.app.notice_id == .License_Reminder
		lt_quiet(&s.app)
		return shown
	}

	@(private = "file")
	lt_open :: proc(s: ^Lt_Save, dir: string) {
		s.path = fmt.aprintf("%s\\note.txt", dir)
		plat.file_write_atomic(s.path, transmute([]u8)string("note\n"))
		lt_app(&s.app)
		app_open_path(&s.app, s.path)
		lt_quiet(&s.app)
	}

	@(private = "file")
	lt_reminder :: proc(bad: ^int, dir: string) {
		fmt.println("-- the reminder: after 14 days, at a save, once a day, never blocking --")
		lt_clean()
		_, state := lt_paths()
		g_license_test_today = {2026, 12, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, strings.contains(lt_read(state), "first_run 2026-12-01"), "the first start writes the first run")
		g_license_test_today = {2026, 12, 14}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "day 13: the save goes through, no reminder")
		g_license_test_today = {2026, 12, 15}
		ok := lt_save(s)
		app := &s.app
		lt_chk(bad, ok && app.notice_id == .License_Reminder && app.notice_kind == .Info, fmt.tprintf("day 14: the save is on disk, then an Info notice: %q", app.notice))
		lt_chk(bad, app.notice == "A Newtpad license is $30." && !strings.contains(strings.to_lower(app.notice, context.temp_allocator), "one-time"), "its words: the price, never one-time")
		lt_chk(bad, app.notice_n_acts == 2 && app.notice_acts[0].cmd == .License_Buy && app.notice_acts[0].label == "Buy license" && app.notice_acts[1].cmd == .License_Enter && app.notice_acts[1].label == "Enter key", "its actions: Buy license, Enter key (the close button is Not now)")
		lt_chk(bad, !question_active(app) && !sheet_is_open(app), "no question, no sheet: nothing modal")
		lt_chk(bad, strings.contains(lt_read(state), "last_reminder 2026-12-15"), "license-state.txt records the day")
		lt_quiet(app)
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "the second save that day: no reminder")
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "the third: none")
		g_license_test_today = {2026, 12, 16}
		lt_chk(bad, lt_save(s) && lt_reminded(s), "the next day: once")
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "and not again that day")
		// The clock goes back a day: the stored day is in the future. Once, not silenced.
		g_license_test_today = {2026, 12, 15}
		license_start(&s.app) // a new process (a restart) reads last_reminder 2026-12-16
		lt_chk(bad, lt_save(s) && lt_reminded(s), "the clock set back a day (a restart): shown once, not silenced for months")
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "and not again that day")
		// Another window showed it today: the file says so.
		g_license_test_today = {2026, 12, 20}
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2026-12-01\nlast_reminder 2026-12-20\n"))
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "another window showed it today (license-state.txt): not again")
		// A key entered in another window.
		g_license_test_today = {2026, 12, 21}
		lic, _ := lt_paths()
		plat.file_write_atomic(lic, transmute([]u8)lt_good())
		lt_chk(bad, lt_save(s) && !lt_reminded(s) && s.app.license.have, "a key entered in another window: no reminder, and this window is licensed")
		// Licensed: never.
		g_license_test_today = {2027, 6, 1}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "licensed: none, months later")
		plat.file_delete(lic)
		s.app.license.have = false
		// A failed save: no reminder.
		g_license_test_today = {2027, 6, 2}
		d := app_active(&s.app)
		r := save_request(&s.app, d, fmt.tprintf("%s\\no-such-folder\\x.txt", dir), &s.w)
		waiting := false
		for wt in s.app.notice_wait {if wt.id == .License_Reminder {waiting = true}}
		lt_chk(bad, r == .Failed && s.app.notice_id != .License_Reminder && !waiting, fmt.tprintf("a failed save: no reminder, shown or waiting (%v, %v)", r, s.app.notice_id))
		lt_quiet(&s.app)
		lt_chk(bad, lt_save(s) && lt_reminded(s), "the next save that works: the reminder")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
	}

	@(private = "file")
	lt_reminder_edges :: proc(bad: ^int, dir: string) {
		fmt.println("-- the reminder's clock edges and a state file that cannot be written --")
		_, state := lt_paths()
		// The clock set back before the first run: the first run moves to today.
		lt_clean()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2027-01-10\n"))
		g_license_test_today = {2026, 12, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, strings.contains(lt_read(state), "first_run 2027-01-10"), "a first run in the future: kept as it is, not rewritten")
		g_license_test_today = {2026, 12, 20}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "and not due before it")
		g_license_test_today = {2027, 1, 23}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "13 days after it: quiet")
		g_license_test_today = {2027, 1, 24}
		lt_chk(bad, lt_save(s) && lt_reminded(s), "14 days after it: the reminder")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		// Garbage in the state file: a first run of today.
		lt_clean()
		plat.file_write_atomic(state, transmute([]u8)string("first_run yesterday\nlast_reminder \x00\x01\n"))
		g_license_test_today = {2026, 12, 1}
		s2 := new(Lt_Save)
		defer free(s2)
		lt_open(s2, dir)
		license_start(&s2.app)
		lt_chk(bad, strings.contains(lt_read(state), "first_run 2026-12-01") && !lt_reminded(s2), "a state file that does not parse: the first run is today")
		app_destroy(&s2.app)
		plat.file_delete(s2.path)
		delete(s2.path)
		// The state file cannot be written: still once a day, never at every save.
		lt_clean()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2026-11-01\nlast_reminder 2026-11-20\n"))
		g_license_state_no_write = true
		defer g_license_state_no_write = false
		g_license_test_today = {2026, 12, 1}
		s3 := new(Lt_Save)
		defer free(s3)
		lt_open(s3, dir)
		license_start(&s3.app)
		lt_chk(bad, lt_save(s3) && lt_reminded(s3), "no write possible: shown at the first save of the day")
		lt_chk(bad, lt_save(s3) && !lt_reminded(s3) && lt_save(s3) && !lt_reminded(s3), "and not at the next saves (the in-memory guard)")
		g_license_test_today = {2026, 12, 2}
		lt_chk(bad, lt_save(s3) && lt_reminded(s3), "the next day: once")
		app_destroy(&s3.app)
		plat.file_delete(s3.path)
		delete(s3.path)
		lt_clean()
	}

	// A notice from the same save (keys.txt's refusal) is not replaced, and the day
	// is not used up: the next save that has nothing to say shows the reminder.
	@(private = "file")
	lt_reminder_busy :: proc(bad: ^int, dir: string) {
		fmt.println("-- the reminder never replaces a notice from the same save --")
		lt_clean()
		_, state := lt_paths()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2026-11-01\n"))
		g_license_test_today = {2026, 12, 1}
		kp, kok := keymap_path()
		lt_chk(bad, kok, "keymap_path in the test session")
		plat.file_write_atomic(kp, transmute([]u8)string("this is not a binding\n"))
		defer {
			plat.file_delete(kp)
			keymap_load()
		}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		app_open_path(&s.app, kp)
		lt_quiet(&s.app)
		kd := app_active(&s.app)
		kd.cursor = kd.pt.length
		kd.anchor = kd.cursor
		doc_insert_text(kd, transmute([]u8)string("x\n"))
		r := save_request(&s.app, kd, kd.path, &s.w)
		lt_chk(bad, r == .Saved && strings.has_prefix(s.app.notice, "keys.txt:") && s.app.notice_id != .License_Reminder, fmt.tprintf("saving keys.txt with a bad line: its notice stays (%q)", s.app.notice))
		waiting := false
		for wt in s.app.notice_wait {if wt.id == .License_Reminder {waiting = true}}
		lt_chk(bad, !waiting, "and no reminder waits behind it")
		lt_chk(bad, !strings.contains(lt_read(state), "last_reminder"), "the day is not used up (license-state.txt has no last_reminder)")
		lt_quiet(&s.app)
		for d, i in s.app.docs {if d.path == s.path {app_activate(&s.app, i)}}
		lt_chk(bad, lt_save(s) && lt_reminded(s), "the next save, with nothing to say: the reminder")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		lt_clean()
	}

	// No keys, no sales: a build whose license_pubkey.txt says none shows no
	// reminder, no price and no Buy anywhere.
	@(private = "file")
	lt_no_keys :: proc(bad: ^int, dir: string) {
		fmt.println("-- a build that trusts no license key sells nothing --")
		lt_clean()
		_, state := lt_paths()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2026-11-01\n"))
		g_license_test_keys_none = true
		defer g_license_test_keys_none = false
		g_license_test_today = {2026, 12, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, !license_selling(), "license_selling is false with no trusted key")
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "30 days after the first run, a save: no reminder")
		desc, buy, paste, remove := lt_about(&s.app)
		lt_chk(bad, desc == "" && !buy && !paste && !remove, fmt.tprintf("About: no License row, no Buy (%q)", desc))
		m: Sheet_Model
		sheet_model(&s.app, &m)
		price := false
		for r in 0 ..< m.n {if strings.contains(m.rows[r].desc, "$30") || strings.contains(m.rows[r].desc, "Not licensed") {price = true}}
		lt_chk(bad, !price, "About: no price, no Not licensed")
		lt_chk(bad, !lt_palette_has(&s.app, .License_Buy) && !lt_palette_has(&s.app, .License_Enter), "the palette offers no Buy a License, no Enter License Key")
		n := g_license_buy_count
		license_buy(&s.app)
		lt_chk(bad, g_license_buy_count == n, "Buy by a keys.txt chord: nothing")
		lt_quiet(&s.app)
		license_update_refused_notice(&s.app, {2029, 12, 20})
		lt_chk(bad, s.app.notice_n_acts == 0, "the refused-update note has no Renew button")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		lt_clean()
	}

	license_test_run :: proc() -> int {
		bad := 0
		base.log_init(.Warn)
		if os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator) == "" {
			lt_chk(&bad, false, "NEWTPAD_SESSION_DIR is set (licensetest never uses the real store)")
			return bad
		}
		license_test_keys_enable()
		defer g_license_test_keys_on = false
		defer g_license_test_today = {}
		tmp := os.get_env("TEMP", context.temp_allocator)
		dir := fmt.tprintf("%s\\newtpad-licensetest-%d", tmp, plat.process_id())
		plat.dir_create(dir)
		defer plat.dir_remove(dir)
		lt_enter(&bad)
		lt_reminder(&bad, dir)
		lt_reminder_edges(&bad, dir)
		lt_reminder_busy(&bad, dir)
		lt_no_keys(&bad, dir)
		return bad
	}
}
