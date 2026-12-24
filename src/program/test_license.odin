#+build-project-name !product
// Layer: program -- licensetest, the license through the App. One argument, exits non-zero on a failure.
//
// THE RULES: the store is NEWTPAD_SESSION_DIR (a missing one is a failure, never
// the real %APPDATA%\Newtpad); the keys are a fixed TEST seed (never the owner's
// license key); the clipboard is the virtual one; Buy is counted, never opened;
// "today" and the time of a frame are injected (g_license_test_today, Lt_Use.now), and so
// is the build's date, so no case depends on the PC's clock.
package main

import "core:crypto/ed25519"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	// The day this build was made, for every case: the dates below are after it.
	@(private = "file")
	LT_BUILT :: [3]int{2026, 11, 1}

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
		lt_chk(bad, desc == "Not licensed. Nothing is locked. A license gives 3 years of updates." && buy && paste && !remove, fmt.tprintf("About, no key: %q with Buy license and Paste license key", desc))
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
		g_license_test_build_date = LT_BUILT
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

	// The product's own frame call (license_frame), one frame a second, on a clock of the
	// test's own.
	@(private = "file")
	Lt_Use :: struct {
		app: App,
		w:   plat.Window,
		now: time.Tick,
	}

	@(private = "file")
	lt_begin :: proc(date: [3]int) -> ^Lt_Use {
		s := new(Lt_Use)
		s.now = {_nsec = 1_000_000_000}
		s.w.active = true
		lt_app(&s.app)
		g_license_test_today = date
		license_start(&s.app)
		lt_quiet(&s.app)
		return s
	}

	@(private = "file")
	lt_end :: proc(s: ^Lt_Use) {
		app_destroy(&s.app)
		free(s)
	}

	// `seconds` of frames, with input in every `every`th one (0: none). Whether the
	// reminder showed; it stays on screen, and the frames after it see that.
	@(private = "file")
	lt_frames :: proc(s: ^Lt_Use, seconds: int, every := 0) -> bool {
		for k in 0 ..< seconds {
			s.now = time.tick_add(s.now, time.Second)
			license_frame(&s.app, &s.w, every > 0 && k % every == 0, s.now)
			if s.app.notice_id == .License_Reminder {return true}
		}
		return false
	}

	@(private = "file")
	lt_date :: proc(from: [3]int, days: int) -> [3]int {
		return base.license_day_date(base.license_day_number(from) + days)
	}

	// A day of reading in one window: `minutes` with the wheel every 5 s, and then a rest
	// with nothing. A night before it. Whether the reminder showed.
	@(private = "file")
	lt_day :: proc(s: ^Lt_Use, date: [3]int, minutes := 6) -> bool {
		lt_quiet(&s.app)
		g_license_test_today = date
		s.w.active = false
		s.now = time.tick_add(s.now, 14 * time.Hour)
		lt_frames(s, 1)
		s.w.active = true
		return lt_frames(s, minutes * 60 + 1, 5) || lt_frames(s, 90)
	}

	@(private = "file")
	lt_state :: proc() -> string {
		_, state := lt_paths()
		return lt_read(state)
	}

	@(private = "file")
	lt_state_put :: proc(text: string) {
		_, state := lt_paths()
		plat.file_write_atomic(state, transmute([]u8)text)
	}

	// 20 days of use from 2026-12-01 on, the last on 2026-12-20: due on the next day of use.
	@(private = "file")
	LT_DUE :: "newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2026-12-20\ndays_used 20\nday 2026-12-20\nday_seconds 300\n"

	@(private = "file")
	lt_reminder :: proc(bad: ^int, dir: string) {
		fmt.println("-- the reminder: after 14 days of use, once a day, at a calm moment --")
		lt_clean()
		first := [3]int{2026, 12, 1}
		s := lt_begin(first)
		app := &s.app
		lt_chk(bad, lt_state() == "newtpad-license-state 1\nquiet_from 2026-12-01\n", "the first start writes the first day, and no day of use")
		early := 0
		for d in 0 ..< 14 {if lt_day(s, lt_date(first, d)) {early += 1}}
		lt_chk(bad, early == 0 && base.license_use_days(app.license.use) == 14, "14 days of reading, not one save: counted, no reminder")
		lt_chk(bad, strings.contains(lt_state(), "days_used 14\nday 2026-12-14\nday_seconds 300\n"), "license-state.txt has the count and the date")
		// A fortnight later nobody has used it; it was only open.
		g_license_test_today = {2026, 12, 28}
		lt_chk(bad, !lt_frames(s, 3600), "open for an hour and not used: no reminder")
		lt_chk(bad, !lt_day(s, {2026, 12, 29}, 3), "three minutes of use: not a day of use, no reminder")
		// The day after: the fifth minute, still scrolling, then a rest.
		lt_quiet(app)
		g_license_test_today = {2026, 12, 30}
		s.now = time.tick_add(s.now, 14 * time.Hour)
		lt_chk(bad, !lt_frames(s, 1200, 5), "20 minutes of scrolling with no rest: nothing shows")
		lt_chk(bad, !lt_frames(s, 5), "and not in the first seconds of a rest")
		lt_chk(bad, lt_frames(s, 10), "after ten seconds of rest: the reminder")
		lt_chk(bad, app.notice_kind == .Info && app.notice == "15 days of use. If you keep using Newtpad, please buy a license. Nothing is locked.", fmt.tprintf("an ordinary notice with the number of days: %q", app.notice))
		lt_chk(bad, !strings.contains(strings.to_lower(app.notice, context.temp_allocator), "one-time") && !strings.contains(app.notice, "$"), "no price, never one-time")
		lt_chk(bad, app.notice_n_acts == 2 && app.notice_acts[0].cmd == .License_Buy && app.notice_acts[0].label == "Buy license" && app.notice_acts[1].cmd == .License_Enter && app.notice_acts[1].label == "Enter key", "its buttons: Buy license, Enter key")
		lt_chk(bad, !question_active(app) && !sheet_is_open(app), "no question, no window")
		lt_chk(bad, strings.contains(lt_state(), "last_reminder 2026-12-30"), "license-state.txt has the day")
		m: Sheet_Model
		app.sheet.section = .About
		sheet_model(app, &m)
		detail := ""
		for k in 0 ..< m.n {if m.rows[k].label == "15 days of use" {detail = m.rows[k].desc}}
		lt_chk(bad, detail == LICENSE_DAY_OF_USE, fmt.tprintf("About has the same number, and says what a day of use is: %q", detail))
		lt_quiet(app)
		lt_chk(bad, !lt_frames(s, 1800, 5) && !lt_frames(s, 90) && !lt_frames(s, 300, 20) && !lt_frames(s, 90), "the rest of that day: none")
		lt_chk(bad, lt_day(s, {2026, 12, 31}) && !(proc(s: ^Lt_Use) -> bool {lt_quiet(&s.app);return lt_frames(s, 1200, 20) || lt_frames(s, 90)})(s), "the next day of use: once")
		// A save is not a reason any more, and changes nothing.
		lt_quiet(app)
		g_license_test_today = {2027, 1, 2}
		path := fmt.tprintf("%s\\note.txt", dir)
		plat.file_write_atomic(path, transmute([]u8)string("note\n"))
		app_open_path(app, path)
		lt_quiet(app)
		d := app_active(app)
		doc_insert_text(d, transmute([]u8)string("x"))
		r := save_request(app, d, d.path, &s.w)
		lt_chk(bad, r == .Saved && app.notice_id != .License_Reminder, "a save on a new day: no reminder")
		plat.file_delete(path)
		// Licensed: nothing, and nothing is counted.
		lic, _ := lt_paths()
		plat.file_write_atomic(lic, transmute([]u8)lt_good())
		lt_chk(bad, !lt_day(s, {2027, 1, 3}) && app.license.have, "a key entered in another window: no reminder, and this window is licensed")
		was := lt_state()
		lt_chk(bad, !lt_day(s, {2027, 6, 1}) && lt_state() == was, "licensed: none months later, and no day is written")
		lt_end(s)
		lt_clean()
	}

	// What a calm moment is not. The day is not used up: it comes when that is over.
	@(private = "file")
	lt_reminder_busy :: proc(bad: ^int, dir: string) {
		fmt.println("-- the reminder waits for a calm moment --")
		Case :: struct {
			why:     string,
			on, off: proc(s: ^Lt_Use),
		}
		cases := []Case {
			{"another notice shows", proc(s: ^Lt_Use) {notice_error(&s.app, "Could not save.", .Save_Failed)}, proc(s: ^Lt_Use) {lt_quiet(&s.app)}},
			{"a question is open", proc(s: ^Lt_Use) {question_ask(&s.app, Question{kind = .Close_Tab}, app_active(&s.app))}, proc(s: ^Lt_Use) {question_drop_all(&s.app)}},
			{"Settings is open", proc(s: ^Lt_Use) {s.app.sheet.open = true}, proc(s: ^Lt_Use) {s.app.sheet.open = false}},
			{"the palette is open", proc(s: ^Lt_Use) {s.app.palette.active = true}, proc(s: ^Lt_Use) {s.app.palette.active = false}},
			{"a menu is open", proc(s: ^Lt_Use) {s.app.menu.open = 0}, proc(s: ^Lt_Use) {s.app.menu.open = -1}},
			{"the mouse button is held", proc(s: ^Lt_Use) {s.w.mouse_down = true}, proc(s: ^Lt_Use) {s.w.mouse_down = false}},
			{"Find is open", proc(s: ^Lt_Use) {app_active(&s.app).find.active = true}, proc(s: ^Lt_Use) {app_active(&s.app).find.active = false}},
			{"the filter bar is open", proc(s: ^Lt_Use) {
					d := app_active(&s.app)
					d.filter = true
					find_view_fake(d, {0}, nil, {0}, {1})
				}, proc(s: ^Lt_Use) {
					d := app_active(&s.app)
					d.filter = false
					search_release(d)
				}},
			{"a row says that the file is gone", proc(s: ^Lt_Use) {app_active(&s.app).disk_gone = true}, proc(s: ^Lt_Use) {app_active(&s.app).disk_gone = false}},
			{"a table cell is being edited", proc(s: ^Lt_Use) {app_active(&s.app).table_editing = true}, proc(s: ^Lt_Use) {app_active(&s.app).table_editing = false}},
			{"a slide show or a game fills the screen", proc(s: ^Lt_Use) {plat.user_state_for_test = 3}, proc(s: ^Lt_Use) {plat.user_state_for_test = plat.QUNS_ACCEPTS_NOTIFICATIONS}},
			{"presentation settings are on", proc(s: ^Lt_Use) {plat.user_state_for_test = 4}, proc(s: ^Lt_Use) {plat.user_state_for_test = plat.QUNS_ACCEPTS_NOTIFICATIONS}},
			{"Newtpad fills the screen (F11)", proc(s: ^Lt_Use) {s.w.full.on = true}, proc(s: ^Lt_Use) {s.w.full.on = false}},
			{"another program is in front", proc(s: ^Lt_Use) {s.w.active = false}, proc(s: ^Lt_Use) {s.w.active = true}},
		}
		for c in cases {
			lt_clean()
			lt_state_put(LT_DUE)
			s := lt_begin({2026, 12, 21})
			lt_frames(s, 361, 5)
			c.on(s)
			shown := lt_frames(s, 55) || s.app.notice_id == .License_Reminder
			waits := false
			for wt in s.app.notice_wait {if wt.id == .License_Reminder {waits = true}}
			free_day := !strings.contains(lt_state(), "last_reminder 2026-12-21")
			c.off(s)
			after := lt_frames(s, 1, 1) || lt_frames(s, 30)
			lt_chk(bad, !shown && !waits && free_day && after, fmt.tprintf("%s: no reminder, and it comes at the next rest (%v %v %v %v)", c.why, shown, waits, free_day, after))
			lt_end(s)
		}
		lt_clean()
		// The first minutes after a start: another window counted this day already.
		lt_state_put(LT_DUE)
		s := lt_begin({2026, 12, 21})
		lt_state_put("newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2026-12-20\ndays_used 21\nday 2026-12-21\nday_seconds 300\n")
		license_start(&s.app)
		lt_chk(bad, !lt_frames(s, 1, 1) && !lt_frames(s, 50) && !lt_frames(s, 1, 1) && !lt_frames(s, 50), "the first two minutes after a start: none")
		lt_chk(bad, !lt_frames(s, 20, 5) && lt_frames(s, 20), "after them, at a rest: the reminder")
		lt_end(s)
		real, rok := plat.user_state_real()
		lt_chk(bad, rok && real >= 1 && real <= 7, "Windows answers whether a program fills the screen")
		// The person went away.
		lt_clean()
		lt_state_put(LT_DUE)
		s = lt_begin({2026, 12, 21})
		plat.user_state_for_test = 1 // locked
		lt_frames(s, 361, 5)
		lt_frames(s, 90)
		plat.user_state_for_test = plat.QUNS_ACCEPTS_NOTIFICATIONS
		lt_chk(bad, !lt_frames(s, 3600), "nobody there for an hour: it does not show to an empty chair")
		lt_chk(bad, !lt_frames(s, 1, 1) && lt_frames(s, 15), "back at the PC, at the first rest: the reminder")
		lt_end(s)
		lt_clean()
	}

	@(private = "file")
	lt_reminder_edges :: proc(bad: ^int, dir: string) {
		fmt.println("-- the clock, other windows, and a file that is gone, damaged or cannot be written --")
		// The clock goes back over one day (a flight to the west), and a restart.
		lt_clean()
		lt_state_put(LT_DUE)
		s := lt_begin({2026, 12, 21})
		lt_chk(bad, lt_day(s, {2026, 12, 21}), "2026-12-21: shown")
		lt_end(s)
		s = lt_begin({2026, 12, 20})
		lt_chk(bad, !lt_day(s, {2026, 12, 20}) && !lt_day(s, {2026, 12, 21}), "the clock one day back, and that day again: not a second time")
		lt_chk(bad, lt_day(s, {2026, 12, 22}) && strings.has_prefix(s.app.notice, "22 days of use."), fmt.tprintf("the day after: shown, and no day is counted twice (%q)", s.app.notice))
		// Far ahead, then right again.
		lt_chk(bad, lt_day(s, {2031, 5, 5}), "a clock years ahead: a new day, as far as anyone can know")
		lt_end(s)
		s = lt_begin({2026, 12, 23})
		lt_chk(bad, !lt_day(s, {2026, 12, 23}), "put right: none on that day")
		lt_chk(bad, lt_day(s, {2026, 12, 24}), "the next day of use: once, and not silent until 2031")
		// Two reminders of one window are 12 hours apart, whatever the calendar says.
		lt_quiet(&s.app)
		g_license_test_today = {2026, 12, 25}
		lt_chk(bad, !lt_frames(s, 361, 5) && !lt_frames(s, 90), "ten minutes later, after midnight: not again")
		lt_end(s)
		// Before this build was made: the PC does not know the date.
		lt_clean()
		s = lt_begin({2001, 1, 1})
		lt_chk(bad, lt_state() == "" && !lt_day(s, {2001, 1, 1}) && lt_state() == "", "a clock before this build's date: nothing is written, nothing shows")
		lt_day(s, {2026, 12, 3})
		lt_chk(bad, strings.contains(lt_state(), "quiet_from 2026-12-03\ndays_used 1\n"), fmt.tprintf("the clock is right again: that is the first day (%q)", lt_state()))
		lt_end(s)
		// A first day in the future: kept.
		lt_clean()
		lt_state_put("newtpad-license-state 1\nquiet_from 2027-01-10\n")
		s = lt_begin({2026, 12, 1})
		early := 0
		for d in 0 ..< 54 {if lt_day(s, lt_date({2026, 12, 1}, d)) {early += 1}}
		lt_chk(bad, early == 0 && strings.contains(lt_state(), "quiet_from 2027-01-10"), "a first day in the future: kept, and quiet until 14 days after it")
		lt_chk(bad, lt_day(s, {2027, 1, 24}), "then the reminder")
		lt_end(s)

		// Another window: it showed it, or it counted the minutes.
		lt_clean()
		lt_state_put(LT_DUE)
		s = lt_begin({2026, 12, 21})
		b := lt_begin({2026, 12, 21})
		lt_chk(bad, lt_day(s, {2026, 12, 21}) && !lt_day(b, {2026, 12, 21}), "two windows: the one that is used first shows it, the other does not")
		lt_chk(bad, base.license_use_days(b.app.license.use) == 21, "and the day counts once")
		lt_quiet(&s.app)
		lt_quiet(&b.app)
		g_license_test_today = {2026, 12, 22}
		s.now = time.tick_add(s.now, 14 * time.Hour)
		b.now = time.tick_add(b.now, 14 * time.Hour)
		lt_frames(s, 121, 5)
		lt_frames(s, 15)
		lt_frames(b, 181, 5)
		lt_frames(b, 15)
		lt_chk(bad, strings.contains(lt_state(), "days_used 22\nday 2026-12-22\nday_seconds 300"), fmt.tprintf("two minutes in one and three in the other: a day of use (%q)", lt_state()))
		// Both counted the day before either could ask.
		lt_state_put(LT_DUE)
		s2, b2 := lt_begin({2026, 12, 21}), lt_begin({2026, 12, 21})
		plat.user_state_for_test = 4
		lt_frames(s2, 361, 5)
		lt_frames(b2, 361, 5)
		plat.user_state_for_test = plat.QUNS_ACCEPTS_NOTIFICATIONS
		lt_chk(bad, lt_frames(s2, 30) && !lt_frames(b2, 50), "two windows at the end of a slide show: one of them shows it")
		lt_end(s2)
		lt_end(b2)
		lt_state_put("newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2026-12-21\ndays_used 22\nday 2026-12-22\nday_seconds 300\n")
		// The file goes away under an open window, and comes back old.
		lt_quiet(&s.app)
		_, state := lt_paths()
		plat.file_delete(state)
		lt_chk(bad, lt_day(s, {2026, 12, 23}) && strings.contains(lt_state(), "quiet_from 2026-12-01\nlast_reminder 2026-12-23\ndays_used 22\n"), "the file deleted under an open window: the window writes what it knows, a day less and not one more")
		lt_state_put(LT_DUE)
		lt_quiet(&s.app)
		lt_chk(bad, !lt_frames(s, 361, 5) && !lt_frames(s, 90), "an old copy put back under an open window: not twice that day")
		lt_end(s)
		lt_end(b)
		// ...and with no window open: it starts again, or it goes on from the old copy.
		plat.file_delete(state)
		s = lt_begin({2026, 12, 24})
		lt_chk(bad, !lt_day(s, {2026, 12, 24}) && base.license_use_days(s.app.license.use) == 1, "the file deleted while Newtpad is closed: the quiet days start again")
		lt_end(s)
		for text in ([]string{"", "\x00\x01\x02", "quiet_from yesterday\ndays_used 9999\nday \xff\n", "days_used 40\nday 2026-12-23\nday_seconds 300\n", strings.repeat("quiet_from 2020-01-01\n", 400, context.temp_allocator)}) {
			lt_state_put(text)
			s = lt_begin({2026, 12, 24})
			lt_chk(bad, !lt_day(s, {2026, 12, 24}) && strings.contains(lt_state(), "quiet_from 2026-12-24"), fmt.tprintf("a damaged file (%d bytes, %q): the quiet days start again", len(text), text[:min(len(text), 24)]))
			lt_end(s)
		}
		// It is there and cannot be read now: nothing is written over it.
		lt_clean()
		lt_state_put(LT_DUE)
		plat.stamp_fail_path, plat.stamp_fail_class = state, .Other
		s = lt_begin({2026, 12, 21})
		lt_chk(bad, !lt_day(s, {2026, 12, 21}) && lt_state() == LT_DUE, "a file that cannot be read now: no reminder, and it is left as it is")
		plat.stamp_fail_path, plat.stamp_fail_class = "", .None
		lt_chk(bad, lt_day(s, {2026, 12, 22}) && strings.contains(lt_state(), "days_used 21\n"), fmt.tprintf("and when it can: the count goes on (%q)", lt_state()))
		lt_end(s)
		lt_clean()
	}

	// One day, `n` starts of Newtpad, each used for `seconds` with a rest and a close.
	// How many reminders.
	@(private = "file")
	lt_starts :: proc(date: [3]int, n: int, seconds := 361, rest := 90) -> (shown: int) {
		for _ in 0 ..< n {
			s := lt_begin(date)
			if lt_frames(s, seconds, 5) || lt_frames(s, rest) {shown += 1}
			license_close(&s.app)
			lt_end(s)
		}
		return
	}

	// At most once a day: only when the date is in the file.
	@(private = "file")
	lt_reminder_store :: proc(bad: ^int, dir: string) {
		fmt.println("-- no reminder when its date cannot be kept --")
		lic, state := lt_paths()
		today := [3]int{2026, 12, 21}
		lt_clean()
		lt_state_put(LT_DUE)
		lt_chk(bad, lt_starts(today, 3) == 1, "three starts on one day: one reminder")
		// A real read-only file.
		lt_state_put(LT_DUE)
		plat.file_readonly_for_test(state, true)
		n := lt_starts(today, 3)
		plat.file_readonly_for_test(state, false)
		lt_chk(bad, n == 0 && lt_state() == LT_DUE, fmt.tprintf("a read-only state file, three starts: none (%d)", n))
		lt_chk(bad, lt_starts({2026, 12, 22}, 2) == 1, "when it can be written again: one")
		// The day was counted before the file became read-only.
		counted := "newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2026-12-20\ndays_used 21\nday 2026-12-21\nday_seconds 300\n"
		lt_state_put(counted)
		plat.file_readonly_for_test(state, true)
		n = lt_starts(today, 3)
		k := lt_begin(today)
		lt_frames(k, 361, 5)
		before := g_license_state_tries
		lt_frames(k, 90)
		once := g_license_state_tries - before
		lt_end(k)
		plat.file_readonly_for_test(state, false)
		lt_chk(bad, n == 0 && lt_state() == counted, fmt.tprintf("a counted day in a read-only file, three starts: none (%d)", n))
		lt_chk(bad, once == 1, fmt.tprintf("and one try in a rest (%d)", once))
		// It cannot be read at the moment of the notice, and it says "shown today".
		k = lt_begin(today)
		lt_frames(k, 361, 5)
		seen := strings.concatenate({counted, "last_reminder 2026-12-21\n"}, context.temp_allocator)
		lt_state_put(seen)
		plat.stamp_fail_path, plat.stamp_fail_class = state, .Other
		late := lt_frames(k, 90)
		plat.stamp_fail_path, plat.stamp_fail_class = "", .None
		lt_end(k)
		lt_chk(bad, !late && lt_state() == seen, "shown today in a file that cannot be read now: none, and the file is left as it is")
		// A folder in its place.
		lt_clean()
		plat.dir_create(state)
		n = 0
		for d in 0 ..< 20 {n += lt_starts(lt_date(today, d), 2)}
		s := lt_begin(today)
		for d in 0 ..< 20 {if lt_day(s, lt_date(today, d)) {n += 1}}
		lt_end(s)
		plat.dir_remove(state)
		lt_chk(bad, n == 0, fmt.tprintf("a folder with its name: none, also in a window that is open for 20 days (%d)", n))
		// A renewal key, and "shown today" is in a file that cannot be read.
		g_license_test_build_date = {2029, 12, 21}
		plat.file_write_atomic(lic, transmute([]u8)lt_good())
		lt_state_put("newtpad-license-state 1\nquiet_from 2026-12-01\nlast_reminder 2030-01-05\n")
		plat.stamp_fail_path, plat.stamp_fail_class = state, .Other
		n = lt_starts({2030, 1, 5}, 2)
		plat.stamp_fail_path, plat.stamp_fail_class = "", .None
		lt_chk(bad, n == 0, fmt.tprintf("a renewal key and a file that cannot be read, two starts: none (%d)", n))
		lt_chk(bad, lt_starts({2030, 1, 6}, 2) == 1, "the next day, when it can be read: one")
		g_license_test_build_date = LT_BUILT
		// The key file cannot be read: it can hold a good key.
		lt_state_put(LT_DUE)
		plat.stamp_fail_path, plat.stamp_fail_class = lic, .Other
		n = lt_starts(today, 1)
		plat.stamp_fail_path, plat.stamp_fail_class = "", .None
		lt_chk(bad, n == 0 && lt_state() != "", "license.txt is there and cannot be read: no reminder")
		plat.file_delete(lic)
		// The write says yes, and the date is not there to read.
		lt_state_put(LT_DUE)
		@(static) lt_state_name: string
		lt_state_name = state
		s = lt_begin(today)
		plat.user_state_for_test = 4
		lt_frames(s, 361, 5)
		lt_frames(s, 15)
		plat.user_state_for_test = plat.QUNS_ACCEPTS_NOTIFICATIONS
		plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {
			plat.stamp_fail_path, plat.stamp_fail_class = lt_state_name, .Other
			return 0
		}
		shown := lt_frames(s, 40)
		plat.atomic_commit_fault = nil
		hit := plat.stamp_fail_path != ""
		plat.stamp_fail_path, plat.stamp_fail_class = "", .None
		lt_chk(bad, hit && !shown, "a date that was written and cannot be read back: none")
		lt_end(s)

		fmt.println("-- short visits, and when the file is written --")
		lt_clean()
		lt_starts({2026, 12, 1}, 5, 56, 3)
		lt_chk(bad, strings.contains(lt_state(), "days_used 0\nday 2026-12-01\nday_seconds 275\n"), fmt.tprintf("five visits of 55 seconds: 275 seconds (%q)", lt_state()))
		lt_starts({2026, 12, 1}, 1, 56, 3)
		lt_chk(bad, strings.contains(lt_state(), "days_used 1\nday 2026-12-01\nday_seconds 300\n"), "the sixth: a day of use")
		tries := g_license_state_tries
		lt_starts({2026, 12, 1}, 5, 56, 3)
		lt_chk(bad, g_license_state_tries == tries, "more visits that day: no more writes")
		// A long day.
		s = lt_begin({2026, 12, 2})
		tries = g_license_state_tries
		lt_frames(s, 1200, 5)
		lt_chk(bad, g_license_state_tries == tries, "20 minutes of input: no write in all that time")
		lt_frames(s, 15)
		lt_chk(bad, g_license_state_tries == tries + 1 && strings.contains(lt_state(), "days_used 2\n"), "at the rest: one write")
		g_license_test_today = {2026, 12, 3}
		tries = g_license_state_tries
		for _ in 0 ..< 60 {
			lt_frames(s, 16, 5)
			lt_frames(s, 12)
		}
		lt_chk(bad, g_license_state_tries - tries <= 5 && strings.contains(lt_state(), "days_used 3\n"), fmt.tprintf("60 short rests on one day: %d writes", g_license_state_tries - tries))
		// Midnight.
		lt_quiet(&s.app)
		g_license_test_today = {2026, 12, 4}
		s.now = time.tick_add(s.now, 14 * time.Hour)
		s.w.active = false
		lt_frames(s, 1)
		s.w.active = true
		lt_frames(s, 241, 5)
		g_license_test_today = {2026, 12, 5}
		lt_frames(s, 200, 5)
		lt_frames(s, 15)
		lt_chk(bad, base.license_use_days(s.app.license.use) == 3 && strings.contains(lt_state(), "days_used 3\nday 2026-12-05\n"), fmt.tprintf("four minutes before midnight and three after it: no day of use (%q)", lt_state()))
		lt_end(s)
		// Another program holds the file.
		lt_clean()
		s = lt_begin({2026, 12, 1})
		plat.atomic_commit_fault = proc(step: string, attempt: int) -> u32 {return 32}
		lt_frames(s, 361, 5)
		tries = g_license_state_tries
		t0 := time.tick_now()
		lt_frames(s, 90)
		took := time.duration_milliseconds(time.tick_since(t0))
		one := g_license_state_tries - tries
		lt_chk(bad, one == 1 && plat.atomic_commit_attempts[0] <= 1 && plat.atomic_commit_attempts[1] <= 1, fmt.tprintf("the file is held: one try in a rest, and no wait in it (%d, %v, %.0f ms)", one, plat.atomic_commit_attempts, took))
		lt_frames(s, 1, 1)
		lt_frames(s, 90)
		lt_chk(bad, g_license_state_tries - tries == 2, "the next rest: one more")
		plat.atomic_commit_fault = nil
		lt_frames(s, 1, 1)
		lt_frames(s, 15)
		lt_chk(bad, strings.contains(lt_state(), "days_used 1\n"), "when it is free: the day is written")
		lt_end(s)
		lt_clean()
	}

	// The reminder, About and the offer tell one story.
	@(private = "file")
	lt_words :: proc(bad: ^int) {
		fmt.println("-- the words --")
		st := License_State{use = {first = 1, days = 15, day = 400}}
		all := []string{license_reminder_text(&st), license_offer_text(), LICENSE_DAY_OF_USE}
		for t, k in all {
			low := strings.to_lower(t, context.temp_allocator)
			lt_chk(bad, strings.contains(low, "of use") && !strings.contains(low, "one-time") && !strings.contains(low, "$") && (k == 2 || strings.contains(t, "Nothing is locked.")), t)
		}
		lt_chk(bad, license_days_text(1) == "1 day of use" && license_days_text(0) == "0 days of use", "1 day, 0 days")
	}

	// No keys, no sales: a build whose license_pubkey.txt says none shows no
	// reminder, no price and no Buy anywhere.
	@(private = "file")
	lt_no_keys :: proc(bad: ^int, dir: string) {
		fmt.println("-- a build that trusts no license key sells nothing --")
		lt_clean()
		lt_state_put(LT_DUE)
		g_license_test_keys_none = true
		defer g_license_test_keys_none = false
		s := lt_begin({2026, 12, 21})
		lt_chk(bad, !license_selling(), "license_selling is false with no trusted key")
		lt_chk(bad, !lt_day(s, {2026, 12, 21}) && lt_state() == LT_DUE, "after 20 days of use, one more: no reminder, nothing written")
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
		lt_end(s)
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
		lic, _ := lt_paths()
		lt_state_put(LT_DUE)
		s := lt_begin({2026, 12, 21})
		lt_chk(bad, !license_selling() && license_accepting(), "major 0: not selling, still taking keys")
		lt_chk(bad, !lt_day(s, {2026, 12, 21}) && lt_state() == LT_DUE, "after 20 days of use, one more: no reminder, nothing written")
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
		g_license_test_build_date = LT_BUILT
		lt_chk(bad, c1 && !c2, "what it covers applies, to the day")
		lt_quiet(&s.app)
		license_remove(&s.app)
		lt_chk(bad, !s.app.license.have && !lt_exists(lic), "Remove license key works")
		lt_end(s)
		lt_clean()
	}

	// A key the running build is newer than: never
	// a refusal; it acts as no key, with the reminder worded for a renewal, from
	// the first day of use, once a day. Nothing in 0.x.
	@(private = "file")
	lt_expired :: proc(bad: ^int, dir: string) {
		fmt.println("-- a key this build is newer than: as no key, a renewal reminder --")
		lt_clean()
		lic, _ := lt_paths()
		plat.file_write_atomic(lic, transmute([]u8)lt_good()) // updates until 2029-12-20
		g_license_test_build_date = {2029, 12, 21}
		defer g_license_test_build_date = LT_BUILT
		s := lt_begin({2030, 1, 5})
		app := &s.app
		lt_chk(bad, app.license.have && !license_covered(&app.license), "the key is valid and does not cover this build")
		lt_chk(bad, !lt_day(s, {2030, 1, 4}, 3), "three minutes of use: none")
		lt_chk(bad, lt_day(s, {2030, 1, 5}) && app.notice == "Your license covers versions released until 2029-12-20. Renew for 3 more years of updates.", fmt.tprintf("the first day of use, no quiet days: the renewal reminder (%q)", app.notice))
		lt_chk(bad, app.notice_n_acts == 2 && app.notice_acts[0].cmd == .License_Buy && app.notice_acts[0].label == "Renew license" && app.notice_acts[1].cmd == .License_Enter, "its actions: Renew license, Enter key")
		lt_quiet(app)
		lt_chk(bad, !lt_frames(s, 600, 5) && !lt_frames(s, 90), "later that day: none")
		lt_chk(bad, lt_day(s, {2030, 1, 6}), "the next day: once")
		desc, buy, paste, remove := lt_about(app)
		lt_chk(bad, desc == "Licensed to Jane Example. This version is newer than your license covers (updates until 2029-12-20)." && buy && paste && !remove, fmt.tprintf("About: says so, with Renew license and Paste license key (%q)", desc))
		// The build released on the key's last day: covered, nothing shown.
		g_license_test_build_date = {2029, 12, 20}
		lt_chk(bad, !lt_day(s, {2030, 1, 7}), "a build released on the last day the key covers: no reminder")
		desc, _, _, _ = lt_about(app)
		lt_chk(bad, desc == "Licensed to Jane Example. Updates until 2029-12-20.", fmt.tprintf("and About is the plain line (%q)", desc))
		// 0.x: nothing, also for a key the build is newer than.
		g_license_test_build_date = {2029, 12, 21}
		g_license_test_major = 0
		lt_chk(bad, !lt_day(s, {2030, 1, 8}), "0.x, the same key: no reminder")
		desc, buy, paste, remove = lt_about(app)
		lt_chk(bad, strings.contains(desc, "newer than your license covers") && !buy && remove, fmt.tprintf("0.x About: says so, no Renew, Remove (%q)", desc))
		g_license_test_major = 1
		// A renewal key covers it again.
		lt_quiet(app)
		plat.clipboard_set_text(nil, license_test_block("Jane Example", "txn_02renew", {2030, 1, 8}, {2033, 1, 8}))
		license_enter_clipboard(app, nil)
		lt_chk(bad, license_covered(&app.license) && !lt_day(s, {2030, 1, 9}), "after a renewal key: covered, no reminder")
		lt_end(s)
		lt_clean()
	}

	// The quiet days start when selling starts: a 0.x build
	// records nothing, and a first_run written by 0.141.0 to 0.142.1 is not read.
	// What an earlier build that sold wrote (two dates and no count) is kept.
	@(private = "file")
	lt_quiet_from :: proc(bad: ^int, dir: string) {
		fmt.println("-- the quiet days start at the first run of a build that sells --")
		lt_clean()
		lt_state_put("newtpad-license-state 1\nfirst_run 2027-01-01\n")
		g_license_test_major = 0
		s := lt_begin({2027, 1, 1})
		seen := 0
		for d in 0 ..< 60 {if lt_day(s, lt_date({2027, 1, 1}, d)) {seen += 1}}
		lt_chk(bad, seen == 0 && lt_state() == "newtpad-license-state 1\nfirst_run 2027-01-01\n", "0.x, 60 days of use: no reminder, and nothing is counted")
		lt_end(s)
		g_license_test_major = 1
		s = lt_begin({2027, 3, 2}) // the first run of 1.0
		lt_chk(bad, strings.contains(lt_state(), "quiet_from 2027-03-02"), "the first 1.0 run: quiet_from is that day, the old first_run is not read")
		for d in 0 ..< 14 {if lt_day(s, lt_date({2027, 3, 2}, d)) {seen += 1}}
		lt_chk(bad, seen == 0, "14 days of use after the update: quiet")
		lt_chk(bad, lt_day(s, {2027, 3, 16}), "the next: the reminder")
		lt_end(s)
		// An older file: the first day and the last reminder carry over, the count starts.
		lt_clean()
		lt_state_put("newtpad-license-state 1\nquiet_from 2027-01-01\nlast_reminder 2027-03-01\n")
		s = lt_begin({2027, 3, 1})
		lt_chk(bad, s.app.license.use.first == base.license_day_number({2027, 1, 1}) && s.app.license.use.shown == base.license_day_number({2027, 3, 1}), "a file with no count: its first day and its last reminder are kept")
		for d in 0 ..< 14 {if lt_day(s, lt_date({2027, 3, 1}, d)) {seen += 1}}
		lt_chk(bad, seen == 0 && strings.contains(lt_state(), "quiet_from 2027-01-01\nlast_reminder 2027-03-01\ndays_used 14\n"), "and the days are counted from now, so the number is true")
		lt_chk(bad, lt_day(s, {2027, 3, 15}) && strings.has_prefix(s.app.notice, "15 days of use."), "then the reminder")
		lt_end(s)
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
				g_license_test_build_date = LT_BUILT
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
		g_license_test_build_date = LT_BUILT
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
		g_license_test_build_date = LT_BUILT
		defer g_license_test_build_date = {}
		tmp := os.get_env("TEMP", context.temp_allocator)
		dir := fmt.tprintf("%s\\newtpad-licensetest-%d", tmp, plat.process_id())
		plat.dir_create(dir)
		defer plat.dir_remove(dir)
		lt_enter(&bad)
		lt_reminder(&bad, dir)
		lt_reminder_edges(&bad, dir)
		lt_reminder_store(&bad, dir)
		lt_words(&bad)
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
