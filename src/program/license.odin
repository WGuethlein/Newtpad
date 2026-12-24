// Layer: program -- THE LICENSE, around the check. The check itself
// is src/base/license.odin; a review reads that, then this file, and has all of
// it. The updater has no license rule.
//
//   license_start       at start: read license.txt and license-state.txt
//   license_enter       a pasted block: check it at once, store it, one line
//   license_remove      forget the key
//   license_frame       once per frame: the time of use, and the reminder at a calm
//                       moment of a day of use (the rule is src/base/license_use.odin)
//   license_close       the window closes: the use that is not in the file yet
//
// The words are in license_words.odin.
//   license_buy         the Buy link, on a click only
//
// No feature is locked, ever. Nothing here touches the
// network. The reminder is an Info notice: it never takes focus and never blocks.
//
// NO KEYS, NO SALES: a build whose license_pubkey.txt trusts no key (`none`,
// before the owner makes the license key) cannot accept any key, so it sells
// nothing: no reminder, no Buy, no price, no License row (license_selling).
//
// NOTHING SOLD BEFORE 1.0: a 0.x version is free under the
// Sustainable Use License, so it sells nothing either: no reminder, no Buy, no
// price. It still ACCEPTS a key (Paste, the check, About's line, Remove, the
// update window), so a real key can be tried before 1.0 (license_accepting).
// Read from NEWTPAD_VERSION: 1.0.0 turns selling on with no other change.
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// The trusted license public keys and the revoked list, compiled in.
LICENSE_PUBKEY_TEXT :: #load("license_pubkey.txt", string)
LICENSE_REVOKED_TEXT :: #load("license_revoked.txt", string)

// The checkout page. Opened only when the user clicks Buy, never on its own.
LICENSE_BUY_URL :: "https://newtpad.com/buy"
// No price anywhere in the program: one that is compiled in is wrong the day it changes.

License_State :: struct {
	have:  bool, // a key that passed base.license_check: not revoked, a trusted signature
	lic:   base.License,
	use:   base.License_Use, // what license-state.txt says, as this window last knew it
	clock: base.License_Use_Clock,
}


when NEWTPAD_TESTS {
	// licensetest's and updateapplytest's own trusted key (a fixed test seed), as
	// g_update_test_key is for the updater. A release build trusts only
	// license_pubkey.txt.
	g_license_test_keys: base.License_Keys
	g_license_test_keys_on: bool
	g_license_test_keys_none: bool // with the test keys: trust none (license_pubkey.txt = none)
	g_license_test_revoked: string // with the test keys: the revoked list
	g_license_test_today: [3]int // zero: the real local date
	g_license_buy_count: int // Buy clicks a test build counted instead of opening
	g_license_state_no_write: bool // the state file cannot be written
	g_license_state_tries: int // how often a write of it was tried
	g_license_test_major_on: bool // with it: the version major the selling check sees
	g_license_test_major: int
	g_license_test_build_date: [3]int // zero: this build's own date

	// The seed of the test key. Published here on purpose: only a test build
	// can trust it.
	LICENSE_TEST_SEED := [32]u8{11, 22, 33, 44, 55, 66, 77, 88, 99, 11, 22, 33, 44, 55, 66, 77, 88, 99, 11, 22, 33, 44, 55, 66, 77, 88, 99, 11, 22, 33, 44, 55}

	license_test_keys_enable :: proc() {
		s := LICENSE_TEST_SEED
		pub, _ := base.release_public_key(s[:])
		g_license_test_keys = base.license_keys_parse(fmt.tprintf("t1 %s\n", base.release_hex_encode(pub[:])))
		g_license_test_keys_on = true
	}

	// A block signed by the test key.
	license_test_block :: proc(name, order: string, issued, until: [3]int, id := "t1", org := "", seats := 0) -> string {
		s := LICENSE_TEST_SEED
		l, _ := base.license_sign(s[:], id, name, order, issued, until, org, seats)
		return base.license_block(&l)
	}
}

@(optimization_mode = "favor_size")
license_keys :: proc() -> base.License_Keys {
	when NEWTPAD_TESTS {if g_license_test_keys_on {return {} if g_license_test_keys_none else g_license_test_keys}}
	return base.license_keys_parse(LICENSE_PUBKEY_TEXT)
}

// 0.x: before the first version sold, read from the one version string.
license_before_sales :: proc() -> bool {
	when NEWTPAD_TESTS {if g_license_test_major_on {return g_license_test_major == 0}}
	return base.license_version_before_sales(NEWTPAD_VERSION)
}

// Whether this build can take a key: it trusts at least one license key. With
// none, no key could ever be accepted, so nothing about a license is offered.
license_accepting :: proc() -> bool {
	return license_keys().n > 0
}

// Whether this build sells: it takes keys, and it is 1.0 or later. Only then a
// reminder, a Buy, a price anywhere.
license_selling :: proc() -> bool {
	return !license_before_sales() && license_accepting()
}

// THE CHECK, with this build's keys and revoked list.
license_check_text :: proc(text: string) -> (base.License_Verdict, base.License) {
	keys := license_keys()
	revoked := LICENSE_REVOKED_TEXT
	when NEWTPAD_TESTS {if g_license_test_keys_on {revoked = g_license_test_revoked}}
	return base.license_check(&keys, revoked, text)
}

license_today_date :: proc() -> [3]int {
	when NEWTPAD_TESTS {if g_license_test_today != {} {return g_license_test_today}}
	return plat.local_date()
}

// THIS BUILD'S RELEASE DATE: the UTC day it was compiled (ODIN_COMPILE_TIMESTAMP,
// the same day About shows as "Built"). release.ps1 builds and then signs within
// a minute, and the .sig's date is also the UTC day, so the two agree except for
// a build made seconds before UTC midnight; the .sig's date is not used here.
license_build_date :: proc() -> [3]int {
	when NEWTPAD_TESTS {if g_license_test_build_date != {} {return g_license_test_build_date}}
	y, mo, d := time.date(time.unix(0, ODIN_COMPILE_TIMESTAMP))
	return {y, int(mo), d}
}

// A key that covers the build that runs: valid, and the build released on or
// before its updates-until. A valid key that does not cover it acts as no key
// (the reminder, worded for a renewal); nothing is ever refused or locked.
license_covered :: proc(st: ^License_State) -> bool {
	return st.have && base.license_covers(st.lic.until, license_build_date())
}

// 0 when the PC's clock is wrong for certain: before the day this build was made (less one
// for the time zone). A PC with an empty battery starts in the past, day after day.
@(optimization_mode = "favor_size")
license_today :: proc() -> int {
	d := license_today_date()
	if !base.license_date_valid(d) {return 0}
	n := base.license_day_number(d)
	return n if n >= base.license_day_number(license_build_date()) - 1 else 0
}

// --- the store ------------------------------------------------------------------

// The session ROOT: a torn-off window's process reads the same key.
@(private = "file")
license_dir :: proc() -> (string, bool) {
	when NEWTPAD_TESTS {if headless_store_refused() {return "", false}}
	return session_root()
}

@(optimization_mode = "favor_size")
license_file_path :: #force_no_inline proc() -> (string, bool) {
	dir, ok := license_dir()
	if !ok {return "", false}
	return fmt.tprintf("%s\\license.txt", dir), true
}

@(private = "file")
@(optimization_mode = "favor_size")
license_state_path :: proc() -> (string, bool) {
	dir, ok := license_dir()
	if !ok {return "", false}
	return fmt.tprintf("%s\\license-state.txt", dir), true
}

LICENSE_STATE_MAX :: 4096

// Read license.txt and check it again. One that is not there, or not good, is evaluation;
// the file is left in place (a later build may accept it). `known` is false when there is
// one and it could not be read now: it can hold a good key, and nothing changes.
@(private = "file")
license_load :: proc(st: ^License_State) -> (known: bool) {
	path, ok := license_file_path()
	if !ok {return false}
	fs, why := plat.file_stamp_why(path)
	if !fs.ok && why != .Not_Found {return false}
	text := ""
	if fs.ok && fs.size > 0 && fs.size <= base.LICENSE_INPUT_MAX {
		data, rok := plat.file_read_range(path, 0, int(fs.size), context.temp_allocator)
		if !rok {return false}
		text = string(data)
	}
	st.have = false
	st.lic = {}
	if text == "" {return true}
	v, l := license_check_text(text)
	if v != .Ok {
		base.log_info("license: license.txt is not used: %v", v)
		return true
	}
	st.have = true
	st.lic = l
	return true
}

// license-state.txt. A file that is not there, or is not one of ours, is an empty record.
// ok=false: there is one and it could not be read now, so nothing may be written over it.
// quiet_from is the first run of a build that SELLS. "first_run", which
// 0.141.0 to 0.142.1 wrote while they sold nothing, is not read: a 0.x user who updates to
// 1.0 has the quiet days from then.
@(private = "file")
@(optimization_mode = "favor_size")
license_use_read :: proc() -> (u: base.License_Use, ok: bool) {
	path, has := license_state_path()
	if !has {return}
	st, why := plat.file_stamp_why(path)
	if !st.ok {return {}, why == .Not_Found}
	if st.size <= 0 || st.size > LICENSE_STATE_MAX {return {}, true}
	data, rok := plat.file_read_range(path, 0, int(st.size), context.temp_allocator)
	if !rok {return}
	return base.license_use_parse(string(data)), true
}

// Take in what another window wrote, and put the dates right for today.
@(private = "file")
license_use_sync :: proc(st: ^License_State, today: int) -> (file: base.License_Use, ok: bool) {
	file, ok = license_use_read()
	st.use = base.license_use_settle(base.license_use_join(st.use, file), today)
	return
}

// One try: another program that holds the file is not waited for. The next quiet moment
// tries again.
@(private = "file")
license_use_save :: proc(u: base.License_Use) -> bool {
	when NEWTPAD_TESTS {
		g_license_state_tries += 1
		if g_license_state_no_write {return false}
	}
	path, ok := license_state_path()
	if !ok {return false}
	plat.commit_wait_left_ms = 0
	defer plat.commit_wait_left_ms = -1
	return plat.file_write_atomic(path, transmute([]u8)base.license_use_text(u))
}

// The use that is not in the file yet, added to what the file says now.
@(private = "file")
license_use_flush :: proc(st: ^License_State) {
	c := &st.clock
	file, ok := license_use_sync(st, c.day)
	if !ok {return}
	u := base.license_use_add(st.use, c.day, base.license_clock_seconds(c))
	if u != file && !license_use_save(u) {return}
	st.use = u
	base.license_clock_written(c)
}

// --- start ----------------------------------------------------------------------

// At start, every process (a torn-off window too): the key, and the first run.
license_start :: proc(app: ^App) {
	st := &app.license
	license_load(st)
	if st.have {
		ub: [10]u8
		base.log_info("license: licensed (key %s, updates until %s)", base.license_key_id(&st.lic), base.license_date_text(st.lic.until, ub[:]))
	}
	when NEWTPAD_TESTS {
		// A driven instance's pictures and tests: trust the test key, and show the selling
		// state whatever the version ("key"). A date after it is today's.
		if t := plat.env_text("NEWTPAD_LICENSE_TEST"); strings.has_prefix(t, "key") {
			g_license_test_major_on, g_license_test_major = true, 1
			license_test_keys_enable()
			g_license_test_today, _ = base.license_date_parse(strings.trim_prefix(t[3:], ","))
			license_load(st)
		}
	}
	// A build that sells nothing (0.x, or no trusted key) records nothing: the quiet
	// days start at the first run of a build that sells.
	st.use = {}
	if today := license_today(); today > 0 && license_selling() {
		if file, ok := license_use_sync(st, today); ok && file != st.use {license_use_save(st.use)}
	}
}

// --- entering and removing a key -------------------------------------------------

// The one plain line for each verdict.
license_verdict_text :: proc(v: base.License_Verdict) -> string {
	switch v {
	case .Ok:
		return "License accepted."
	case .Not_License:
		return "This is not a Newtpad license key. Copy the whole key from the email, from BEGIN to END."
	case .Unknown_Key:
		return "This license key needs a newer version of Newtpad."
	case .Bad_Signature:
		return "This license key is damaged. Copy it again from the email."
	case .Revoked:
		return "Newtpad cannot use this license key. Newtpad still works as before."
	case .Needs_Newer_Version:
		// A field this version does not know changes what the key means (a
		// critical "!" field): a newer Newtpad reads it.
		return "This license key needs a newer version of Newtpad."
	}
	return "Newtpad could not read this license key."
}

// "Licensed to Jane Example. Updates until 2029-12-20.", or with a business
// key's fields "Licensed to Dana Smith, Acme Corp (25 seats). Updates until
// 2029-12-19." One seat is not said. Temp-allocated. The name and the org as
// SHOWN: no bidi or zero-width characters (base.license_name_display).
@(optimization_mode = "favor_size")
license_summary :: proc(st: ^License_State) -> string {
	ub: [10]u8
	nb, ob: [base.LICENSE_NAME_MAX]u8
	who := base.license_name_display(&st.lic, nb[:])
	if org := base.license_org_display(&st.lic, ob[:]); org != "" {who = fmt.tprintf("%s, %s", who, org)}
	if n := base.license_seats(&st.lic); n > 1 {who = fmt.tprintf("%s (%d seats)", who, n)}
	return fmt.tprintf("Licensed to %s. Updates until %s.", who, base.license_date_text(st.lic.until, ub[:]))
}

// A pasted block: checked at once, the result in one line. Only an accepted key
// is stored; a refusal changes nothing.
license_enter :: proc(app: ^App, text: string) -> base.License_Verdict {
	st := &app.license
	v, l := license_check_text(text)
	if v != .Ok {
		notice_error(app, license_verdict_text(v), .License_Result)
		return v
	}
	// A key that covers FEWER updates than the one in use (an old key found in
	// the mail after a renewal) does not replace it.
	if st.have && base.license_date_cmp(l.until, st.lic.until) < 0 {
		ub, nb: [10]u8
		notice_post(app, fmt.tprintf("Newtpad kept your current license key: it has updates until %s, and this key only until %s.", base.license_date_text(st.lic.until, ub[:]), base.license_date_text(l.until, nb[:])), .Info, .License_Result)
		return v
	}
	st.have = true
	st.lic = l
	notice_clear_for(app, .License_Reminder, 0)
	saved := false
	if path, ok := license_file_path(); ok {
		saved = plat.file_write_atomic(path, transmute([]u8)base.license_block(&st.lic))
	}
	if !saved {
		notice_error(app, "Newtpad accepted the license key but could not save it. Enter it again after a restart.", .License_Result)
		return v
	}
	base.log_info("license: a key was entered (key %s)", base.license_key_id(&st.lic))
	notice_post(app, fmt.tprintf("License accepted. %s", license_summary(st)), .Success, .License_Result)
	return v
}

// "Paste license key" (About), "Enter key" (the reminder), the palette.
@(optimization_mode = "favor_size")
license_enter_clipboard :: proc(app: ^App, w: ^plat.Window) {
	text, ok := plat.clipboard_get_text(w.hwnd if w != nil else nil, context.temp_allocator)
	if !ok || strings.trim_space(text) == "" {
		notice_error(app, "The clipboard has no text. Copy the whole license key from the email first.", .License_Result)
		return
	}
	license_enter(app, text)
}

@(optimization_mode = "favor_size")
license_remove :: proc(app: ^App) {
	st := &app.license
	path, ok := license_file_path()
	exists := false
	if ok {exists, _ = plat.path_exists(path)}
	if !st.have && !exists {
		app_note_program(app, "There is no license key to remove.")
		return
	}
	if exists && !plat.file_delete(path) {
		notice_error(app, fmt.tprintf("Could not remove the license key. Delete %s by hand.", path), .License_Result)
		return
	}
	st.have = false
	st.lic = {}
	base.log_info("license: the key was removed")
	notice_post(app, "License key removed. Newtpad works as before.", .Info, .License_Result)
}

// Buy: the browser, on a click only. A test build with no driver counts it.
// Nothing in a build that sells nothing (a keys.txt chord can still name it).
license_buy :: proc(app: ^App) {
	if !license_selling() {return}
	when NEWTPAD_TESTS {
		if !g_driver.on {
			g_license_buy_count += 1
			return
		}
	}
	if !plat.shell_open_url(LICENSE_BUY_URL) {notice_error(app, fmt.tprintf("Could not open %s.", LICENSE_BUY_URL), .License_Result)}
}

// --- the reminder ----------------------------------------------------------

// No key covers this build, and it sells: only then is a day counted, or anything shown.
@(private = "file")
license_asks :: proc(st: ^License_State) -> bool {return license_selling() && !license_covered(st)}

// Once per frame, after the notices of the frame (main.odin). `input` is a key, a click or
// the wheel in this frame. No file is touched in such a frame.
license_frame :: proc(app: ^App, w: ^plat.Window, input: bool, now: time.Tick) {
	st := &app.license
	c := &st.clock
	if input && w.active {
		today := license_today() if license_asks(st) else 0
		if today != c.day {
			// Midnight: what was used before it belongs to the day before it.
			st.use = base.license_use_add(st.use, c.day, base.license_clock_seconds(c))
			c.used, c.day = 0, today
		}
	}
	base.license_clock_frame(c, now, w.active, input)
	if input {return}
	if c.day <= 0 || base.license_use_today(st.use, c.day) {c.used = 0} // nothing to count
	if s := base.license_clock_seconds(c); s > 0 && !c.tried_write && base.license_clock_quiet(c, now) {
		had := st.use.seconds if st.use.day == c.day else 0
		if s >= base.LICENSE_WRITE || had + s >= base.LICENSE_DAY_SECONDS {
			c.tried_write = true
			license_use_flush(st)
		}
	}
	if c.tried_show || st.use.seconds < base.LICENSE_DAY_SECONDS || !base.license_clock_calm(c, now) {return}
	today := license_today()
	if !license_asks(st) || !base.license_use_due(st.use, today, st.have) || license_busy(app, w) {return}
	c.tried_show = true
	// Another window may have shown it today, or a key may have been entered there: read
	// both files again before it shows.
	if !license_load(st) || license_covered(st) {return}
	if _, ok := license_use_sync(st, today); !ok || !base.license_use_due(st.use, today, st.have) {return}
	// AT MOST ONCE A DAY, for every window and every start: only when the file has today's
	// date, written and read back. When it cannot, this moment is quiet.
	u := st.use
	u.shown = today
	if !license_use_save(u) {return}
	if back, ok := license_use_read(); !ok || back.shown != today {return}
	st.use = u
	c.shown = now
	license_reminder_post(app)
}

// The window closes: short visits add up too.
license_close :: proc(app: ^App) {
	st := &app.license
	c := &st.clock
	if c.day <= 0 || base.license_clock_seconds(c) < 1 || !license_asks(st) || base.license_use_today(st.use, c.day) {return}
	license_use_flush(st)
}

// The person is in the middle of something, or something else has the screen. The
// reminder does not wait in a queue: it comes at a later calm moment.
@(private = "file")
license_busy :: proc(app: ^App, w: ^plat.Window) -> bool {
	if app_error_active(app) || app_notice_active(app) || len(app.notice_wait) > 0 {return true}
	if question_active(app) || app.closing || sheet_is_open(app) || app_content_overlay_active(app) {return true}
	if w.mouse_down || app.tab_drag {return true}
	// An open cell; Find, Replace or the filter bar.
	// Or a row above the footer that is about the text in front: in a low window a card takes
	// its room.
	if d := app_active(app); d != nil && (d.table_editing || d.find.active || doc_filtering(d) || tab_note_any(app, d)) {return true}
	return !plat.window_may_notify(w)
}

license_reminder_post :: proc(app: ^App) {
	buy := "Renew license" if app.license.have else "Buy license"
	notice_post(app, license_reminder_text(&app.license), .Info, .License_Reminder, {{buy, .License_Buy, ""}, {"Enter key", .License_Enter, ""}})
}
