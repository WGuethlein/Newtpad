// Layer: program -- licensetest, the license through the App. One argument, exits non-zero on a failure.
//
// THE RULES: the store is NEWTPAD_SESSION_DIR (a missing one is a failure, never
// the real %APPDATA%\Newtpad); the keys are a fixed TEST seed (never the owner's
// license key); the clipboard is the virtual one; Buy is counted, never opened;
// "today" is injected (g_license_test_today), so no case depends on the clock.
package main

import "core:crypto/ed25519"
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
		lt_chk(bad, desc == "Not licensed. A license gives 3 years of updates. Copy your key, then click Paste license key." && buy && paste && !remove, fmt.tprintf("About, no key: %q with Buy license and Paste license key", desc))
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
		lt_business(bad, &app)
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

	// A key from a later version: a business key's org and seats
	// in About, an unknown field ignored, a critical one refused in plain words.
	@(private = "file")
	lt_business :: proc(bad: ^int, app: ^App) {
		fmt.println("-- a business key, and a key with fields this version does not know --")
		lic, _ := lt_paths()
		enter :: proc(app: ^App, text: string) {
			lt_quiet(app)
			plat.clipboard_set_text(nil, text)
			license_enter_clipboard(app, nil)
		}
		biz := license_test_block("Dana Smith", "txn_04biz", {2029, 12, 19}, {2032, 12, 19}, org = "Acme Corp", seats = 25)
		enter(app, biz)
		desc, _, _, remove := lt_about(app)
		lt_chk(bad, app.license.have && desc == "Licensed to Dana Smith, Acme Corp (25 seats). Updates until 2032-12-19." && remove && lt_read(lic) == biz, fmt.tprintf("a business key: About names the org and the seats (%q)", desc))
		lt_chk(bad, app.notice == "License accepted. Licensed to Dana Smith, Acme Corp (25 seats). Updates until 2032-12-19.", fmt.tprintf("and the accepted line does too (%q)", app.notice))
		enter(app, license_test_block("Dana Smith", "txn_05org", {2029, 12, 20}, {2032, 12, 20}, org = "Acme Corp"))
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, desc == "Licensed to Dana Smith, Acme Corp. Updates until 2032-12-20.", fmt.tprintf("an org and no seats line (%q)", desc))
		enter(app, license_test_block("Dana Smith", "txn_06one", {2029, 12, 21}, {2032, 12, 21}, seats = 1))
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, desc == "Licensed to Dana Smith. Updates until 2032-12-21.", fmt.tprintf("seats 1: not said (%q)", desc))
		enter(app, license_test_block("Dana Smith", "txn_07seats", {2029, 12, 22}, {2032, 12, 22}, seats = 3))
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, desc == "Licensed to Dana Smith (3 seats). Updates until 2032-12-22.", fmt.tprintf("seats and no org (%q)", desc))

		// A later version's key: an unknown field, signed. Accepted; stored with
		// the field (the signature covers it); the window the updater gets is the
		// same as without it.
		s := LICENSE_TEST_SEED
		later, _ := base.license_sign(s[:], "t1", "Dana Smith", "txn_08later", {2029, 12, 23}, {2032, 12, 23})
		plain := base.license_block(&later)
		body, _ := strings.replace(string(base.license_signed_text(&later)), "order txn_08later\n", "order txn_08later\nsupport-tier gold\n", 1, context.temp_allocator)
		grown := lt_sign_body(body)
		enter(app, grown)
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, app.license.have && app.notice_kind == .Success && desc == "Licensed to Dana Smith. Updates until 2032-12-23." && lt_read(lic) == grown && !strings.contains(desc, "gold"), fmt.tprintf("a key with a field this version does not know: accepted, the field stored, never shown (%q)", desc))
		g_license_test_build_date = {2032, 12, 23}
		c1 := license_covered(&app.license)
		g_license_test_build_date = {2032, 12, 24}
		c2 := license_covered(&app.license)
		g_license_test_build_date = {}
		lt_chk(bad, app.license.lic.until == {2032, 12, 23} && c1 && !c2, "what that key covers: builds released until 2032-12-23, to the day")
		// Restarted: license.txt (with the unknown line) checks again.
		app2: App
		lt_app(&app2)
		license_start(&app2)
		lt_chk(bad, app2.license.have && app2.license.lic.until == {2032, 12, 23}, "the next start reads that key back")
		app_destroy(&app2)
		// The same field added after signing: damaged.
		tampered, _ := strings.replace(plain, "order txn_08later\n", "order txn_08later\nsupport-tier gold\n", 1, context.temp_allocator)
		enter(app, tampered)
		lt_chk(bad, app.notice_kind == .Error && strings.contains(app.notice, "damaged") && lt_read(lic) == grown, fmt.tprintf("a field added after signing: damaged, nothing replaced (%q)", app.notice))
		// Revoked with an unknown line in it.
		was := g_license_test_revoked
		g_license_test_revoked = "order txn_09rev\n"
		rbody, _ := strings.replace(body, "txn_08later", "txn_09rev", 1, context.temp_allocator)
		rbody, _ = strings.replace(rbody, "2032-12-23", "2033-01-01", 2, context.temp_allocator)
		enter(app, lt_sign_body(rbody))
		lt_chk(bad, app.notice == "Newtpad cannot use this license key. Newtpad still works as before." && lt_read(lic) == grown, fmt.tprintf("a revoked key with an unknown line: refused (%q)", app.notice))
		g_license_test_revoked = was
		// A critical field: refused in plain words, nothing stored.
		cbody, _ := strings.replace(body, "support-tier gold", "!seat-check online", 1, context.temp_allocator)
		cbody, _ = strings.replace(cbody, "2032-12-23", "2033-01-02", 2, context.temp_allocator)
		enter(app, lt_sign_body(cbody))
		lt_chk(bad, app.notice_kind == .Error && app.notice == "This license key needs a newer version of Newtpad." && lt_read(lic) == grown && app.license.lic.until == {2032, 12, 23}, fmt.tprintf("a critical field this version does not know: needs a newer version, nothing stored (%q)", app.notice))
	}

	// A block whose signature covers `body` as written (the test seed).
	@(private = "file")
	lt_sign_body :: proc(body: string) -> string {
		s := LICENSE_TEST_SEED
		priv: ed25519.Private_Key
		ed25519.private_key_set_bytes(&priv, s[:])
		sig: [64]u8
		ed25519.sign(&priv, transmute([]u8)body, sig[:])
		hex := base.release_hex_encode(sig[:])
		return strings.concatenate({base.LICENSE_BEGIN, "\n", body, "ed25519\n", hex[:64], "\n", hex[64:], "\n", base.LICENSE_END, "\n"}, context.temp_allocator)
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
		lt_chk(bad, strings.contains(lt_read(state), "quiet_from 2026-12-01"), "the first start writes the first run")
		g_license_test_today = {2026, 12, 14}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "day 13: the save goes through, no reminder")
		g_license_test_today = {2026, 12, 15}
		ok := lt_save(s)
		app := &s.app
		lt_chk(bad, ok && app.notice_id == .License_Reminder && app.notice_kind == .Info, fmt.tprintf("day 14: the save is on disk, then an Info notice: %q", app.notice))
		lt_chk(bad, app.notice == "If you keep using Newtpad, buy a license." && !strings.contains(strings.to_lower(app.notice, context.temp_allocator), "one-time"), fmt.tprintf("its words: no price, never one-time (%q)", app.notice))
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
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2026-12-20\n"))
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
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2027-01-10\n"))
		g_license_test_today = {2026, 12, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, strings.contains(lt_read(state), "quiet_from 2027-01-10"), "a first run in the future: kept as it is, not rewritten")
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
		plat.file_write_atomic(state, transmute([]u8)string("quiet_from yesterday\nlast_reminder \x00\x01\n"))
		g_license_test_today = {2026, 12, 1}
		s2 := new(Lt_Save)
		defer free(s2)
		lt_open(s2, dir)
		license_start(&s2.app)
		lt_chk(bad, strings.contains(lt_read(state), "quiet_from 2026-12-01") && !lt_reminded(s2), "a state file that does not parse: the first run is today")
		app_destroy(&s2.app)
		plat.file_delete(s2.path)
		delete(s2.path)
		// The state file cannot be written: still once a day, never at every save.
		lt_clean()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2026-11-01\nlast_reminder 2026-11-20\n"))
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
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2026-11-01\n"))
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
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2026-11-01\n"))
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
		for r in 0 ..< m.n {if strings.contains(m.rows[r].desc, "$") || strings.contains(m.rows[r].desc, "Not licensed") {price = true}}
		lt_chk(bad, !price, "About: no price, no Not licensed")
		lt_chk(bad, !lt_palette_has(&s.app, .License_Buy) && !lt_palette_has(&s.app, .License_Enter), "the palette offers no Buy a License, no Enter License Key")
		n := g_license_buy_count
		license_buy(&s.app)
		lt_chk(bad, g_license_buy_count == n, "Buy by a keys.txt chord: nothing")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		lt_clean()
	}

	// Nothing sold before 1.0: a 0.x build that trusts a key takes
	// one and shows it, and shows no reminder, no price and no Buy.
	@(private = "file")
	lt_before_sales :: proc(bad: ^int, dir: string) {
		fmt.println("-- a 0.x build sells nothing, and still takes a key --")
		lt_chk(bad, base.license_version_before_sales(NEWTPAD_VERSION) == strings.has_prefix(NEWTPAD_VERSION, "0."), fmt.tprintf("version %s: before sales is read from the version string", NEWTPAD_VERSION))
		g_license_test_major = 0
		defer g_license_test_major = 1
		lt_clean()
		lic, state := lt_paths()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nquiet_from 2026-11-01\n"))
		g_license_test_today = {2026, 12, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, !license_selling() && license_accepting(), "major 0: not selling, still taking keys")
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "30 days after the first run, a save: no reminder")
		lt_chk(bad, !strings.contains(lt_read(state), "last_reminder"), "and no reminder day written")
		desc, buy, paste, remove := lt_about(&s.app)
		lt_chk(bad, desc == "Newtpad is free until version 1.0. If you have a license key, copy it, then click Paste license key." && !buy && paste && !remove, fmt.tprintf("About: no price, no Buy, Paste license key (%q)", desc))
		lt_chk(bad, !lt_palette_has(&s.app, .License_Buy) && lt_palette_has(&s.app, .License_Enter), "the palette: no Buy a License, Enter License Key offered")
		n := g_license_buy_count
		license_buy(&s.app)
		lt_chk(bad, g_license_buy_count == n, "Buy by a keys.txt chord: nothing")
		lt_quiet(&s.app)
		plat.clipboard_set_text(nil, lt_good())
		license_enter_clipboard(&s.app, nil)
		lt_chk(bad, s.app.license.have && s.app.notice == "License accepted. Licensed to Jane Example. Updates until 2029-12-20." && lt_read(lic) == lt_good(), fmt.tprintf("a pasted key: accepted, stored, one line (%q)", s.app.notice))
		desc, buy, paste, remove = lt_about(&s.app)
		lt_chk(bad, desc == "Licensed to Jane Example. Updates until 2029-12-20." && remove && !buy && !paste, fmt.tprintf("About shows it, with Remove license key (%q)", desc))
		g_license_test_build_date = {2029, 12, 20}
		c1 := license_covered(&s.app.license)
		g_license_test_build_date = {2029, 12, 21}
		c2 := license_covered(&s.app.license)
		g_license_test_build_date = {}
		lt_chk(bad, c1 && !c2, "what it covers applies, to the day")
		lt_quiet(&s.app)
		license_remove(&s.app)
		lt_chk(bad, !s.app.license.have && !lt_exists(lic), "Remove license key works")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		lt_clean()
	}

	// A key the running build is newer than: never
	// a refusal; it acts as no key, with the reminder worded for a renewal, from
	// the first day, once a day. Nothing in 0.x.
	@(private = "file")
	lt_expired :: proc(bad: ^int, dir: string) {
		fmt.println("-- a key this build is newer than: as no key, a renewal reminder --")
		lt_clean()
		lic, _ := lt_paths()
		plat.file_write_atomic(lic, transmute([]u8)lt_good()) // updates until 2029-12-20
		g_license_test_build_date = {2029, 12, 21}
		defer g_license_test_build_date = {}
		g_license_test_today = {2030, 1, 5}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		app := &s.app
		lt_chk(bad, app.license.have && !license_covered(&app.license), "the key is valid and does not cover this build")
		ok := lt_save(s)
		lt_chk(bad, ok && app.notice_id == .License_Reminder && app.notice == "Your license covers versions released until 2029-12-20. Renew for 3 more years of updates.", fmt.tprintf("the first save of the first day, no quiet days: the renewal reminder (%q)", app.notice))
		lt_chk(bad, app.notice_n_acts == 2 && app.notice_acts[0].cmd == .License_Buy && app.notice_acts[0].label == "Renew license" && app.notice_acts[1].cmd == .License_Enter, "its actions: Renew license, Enter key")
		lt_quiet(app)
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "the second save that day: none")
		g_license_test_today = {2030, 1, 6}
		lt_chk(bad, lt_save(s) && lt_reminded(s), "the next day: once")
		desc, buy, paste, remove := lt_about(app)
		lt_chk(bad, desc == "Licensed to Jane Example. This version is newer than your license covers (updates until 2029-12-20)." && buy && paste && !remove, fmt.tprintf("About: says so, with Renew license and Paste license key (%q)", desc))
		// The build released on the key's last day: covered, nothing shown.
		g_license_test_build_date = {2029, 12, 20}
		g_license_test_today = {2030, 1, 7}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "a build released on the last day the key covers: no reminder")
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, desc == "Licensed to Jane Example. Updates until 2029-12-20.", fmt.tprintf("and About is the plain line (%q)", desc))
		// 0.x: nothing, also for a key the build is newer than.
		g_license_test_build_date = {2029, 12, 21}
		g_license_test_major = 0
		g_license_test_today = {2030, 1, 8}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "0.x, the same key: no reminder")
		desc, buy, paste, remove = lt_about(app)
		lt_chk(bad, strings.contains(desc, "newer than your license covers") && !buy && remove, fmt.tprintf("0.x About: says so, no Renew, Remove (%q)", desc))
		g_license_test_major = 1
		// A renewal key covers it again.
		lt_quiet(app)
		plat.clipboard_set_text(nil, license_test_block("Jane Example", "txn_02renew", {2030, 1, 8}, {2033, 1, 8}))
		license_enter_clipboard(app, nil)
		g_license_test_today = {2030, 1, 9}
		lt_chk(bad, license_covered(&app.license) && lt_save(s) && !lt_reminded(s), "after a renewal key: covered, no reminder")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		lt_clean()
	}

	// The renewal's length is the key's own: a business key can be for one year.
	@(private = "file")
	lt_renew_length :: proc(bad: ^int) {
		fmt.println("-- the renewal reminder offers the length the key had --")
		app: App
		lt_app(&app)
		defer app_destroy(&app)
		lt_clean()
		Row :: struct {
			issued, until: [3]int,
			want:          string,
		}
		for r in ([]Row {
				{{2026, 12, 20}, {2027, 12, 20}, "Your license covers versions released until 2027-12-20. Renew for 1 more year of updates."},
				{{2026, 12, 20}, {2028, 12, 20}, "Your license covers versions released until 2028-12-20. Renew for 2 more years of updates."},
				{{2026, 12, 20}, {2029, 12, 20}, "Your license covers versions released until 2029-12-20. Renew for 3 more years of updates."},
				{{2028, 2, 29}, {2029, 2, 28}, "Your license covers versions released until 2029-02-28. Renew for 1 more year of updates."},
				{{2026, 12, 20}, {2027, 6, 30}, "Your license covers versions released until 2027-06-30. Renew it to cover newer versions."},
			}) {
			// A key as the tool signs it, entered as a user enters it.
			app.license = {}
			license_enter(&app, license_test_block("Dana Smith", "txn_10years", r.issued, r.until, org = "Acme Corp", seats = 25))
			got := license_reminder_text(&app.license)
			lt_chk(bad, app.license.have && got == r.want, fmt.tprintf("a key from %04d-%02d-%02d: %q", r.issued[0], r.issued[1], r.issued[2], got))
		}
		lt_clean()
	}

	// The quiet days start when selling starts: a 0.x build
	// records nothing, and a first_run written by 0.141.0 to 0.142.1 is not read.
	@(private = "file")
	lt_quiet_from :: proc(bad: ^int, dir: string) {
		fmt.println("-- the 14 quiet days start at the first run of a build that sells --")
		_, state := lt_paths()
		// A fresh 1.0 install.
		lt_clean()
		g_license_test_today = {2027, 3, 1}
		s := new(Lt_Save)
		defer free(s)
		lt_open(s, dir)
		license_start(&s.app)
		lt_chk(bad, strings.contains(lt_read(state), "quiet_from 2027-03-01"), "a fresh 1.0 install: quiet_from is today")
		g_license_test_today = {2027, 3, 14}
		lt_chk(bad, lt_save(s) && !lt_reminded(s), "day 13: quiet")
		g_license_test_today = {2027, 3, 15}
		lt_chk(bad, lt_save(s) && lt_reminded(s), "day 14: the reminder")
		app_destroy(&s.app)
		plat.file_delete(s.path)
		delete(s.path)
		// 0.x for 60 days, then 1.0. The 0.142.1 state file had first_run.
		lt_clean()
		plat.file_write_atomic(state, transmute([]u8)string("newtpad-license-state 1\nfirst_run 2027-01-01\n"))
		g_license_test_major = 0
		g_license_test_today = {2027, 1, 1}
		s2 := new(Lt_Save)
		defer free(s2)
		lt_open(s2, dir)
		license_start(&s2.app)
		g_license_test_today = {2027, 3, 2}
		lt_chk(bad, lt_save(s2) && !lt_reminded(s2) && !strings.contains(lt_read(state), "quiet_from"), "0.x, 60 days on: no reminder, and no quiet_from written")
		app_destroy(&s2.app)
		plat.file_delete(s2.path)
		delete(s2.path)
		g_license_test_major = 1
		s3 := new(Lt_Save)
		defer free(s3)
		lt_open(s3, dir)
		license_start(&s3.app) // the first run of 1.0, on 2027-03-02
		lt_chk(bad, strings.contains(lt_read(state), "quiet_from 2027-03-02"), "the first 1.0 run: quiet_from is that day, the old first_run is not read")
		lt_chk(bad, lt_save(s3) && !lt_reminded(s3), "the first save under 1.0: quiet")
		g_license_test_today = {2027, 3, 15}
		lt_chk(bad, lt_save(s3) && !lt_reminded(s3), "13 days after the upgrade: quiet")
		g_license_test_today = {2027, 3, 16}
		lt_chk(bad, lt_save(s3) && lt_reminded(s3), "14 days after the upgrade: the reminder")
		app_destroy(&s3.app)
		plat.file_delete(s3.path)
		delete(s3.path)
		lt_clean()
	}

	// No price anywhere: every string the license code can show,
	// in every state, holds no "$".
	@(private = "file")
	lt_no_price :: proc(bad: ^int) {
		fmt.println("-- no price in any license text, in any state --")
		texts := make([dynamic]string, context.temp_allocator)
		for v in base.License_Verdict {append(&texts, license_verdict_text(v))}
		for c in ([]Command_Id{.License_Buy, .License_Enter, .License_Remove}) {append(&texts, command_table[c].title)}
		app: App
		lt_app(&app)
		s := LICENSE_TEST_SEED
		lic, _ := base.license_sign(s[:], "t1", "Dana Smith", "txn_np", {2026, 12, 19}, {2029, 12, 19}, "Acme Corp", 25)
		for major in 0 ..= 1 {
			g_license_test_major = major
			for state in 0 ..< 3 {
				// No key; a key that covers the build; a key the build is newer than.
				app.license = {}
				g_license_test_build_date = {}
				if state > 0 {app.license.have, app.license.lic = true, lic}
				if state == 2 {g_license_test_build_date = {2030, 1, 1}}
				append(&texts, license_about(&app), license_reminder_text(&app.license))
				if state > 0 {append(&texts, license_summary(&app.license))}
				m: Sheet_Model
				app.sheet.section = .About
				sheet_model(&app, &m)
				for r in 0 ..< m.n {append(&texts, m.rows[r].label, m.rows[r].desc)}
			}
		}
		g_license_test_major = 1
		g_license_test_build_date = {}
		app_destroy(&app)
		with := ""
		for t in texts {if strings.contains(t, "$") {with = t;break}}
		lt_chk(bad, with == "" && len(texts) > 20, fmt.tprintf("%d texts, none with a price (%q)", len(texts), with))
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
		// Every case but lt_before_sales is the selling state, 1.0 and later.
		g_license_test_major_on, g_license_test_major = true, 1
		defer g_license_test_major_on = false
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
		lt_before_sales(&bad, dir)
		lt_expired(&bad, dir)
		lt_quiet_from(&bad, dir)
		lt_renew_length(&bad)
		lt_no_price(&bad)
		return bad
	}
}
