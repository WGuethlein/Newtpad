// Layer: program -- THE LICENSE, around the check. The check itself
// is src/base/license.odin; a review reads that, then this file, and has all of
// it. The updater has no license rule.
//
//   license_start       at start: read license.txt and license-state.txt
//   license_enter       a pasted block: check it at once, store it, one line
//   license_remove      forget the key
//   license_on_save     after a save that succeeded: the reminder, once a day
//   license_buy         the Buy link, on a click only
//
// No feature is locked, ever. Nothing here touches the
// network. The reminder is an Info notice: it never takes focus, never blocks,
// and runs after the save has finished.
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

import "core:fmt"
import "core:os"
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
	have:       bool, // a key that passed base.license_check: not revoked, a trusted signature
	lic:        base.License,
	first_run:  int, // day numbers (base.license_day_number); 0 = not known
	last_shown: int, // the day the reminder last showed: license-state.txt's, or this process's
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
	return license_accepting() && !license_before_sales()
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

license_today :: proc() -> int {
	d := license_today_date()
	if !base.license_date_valid(d) {return 0}
	return base.license_day_number(d)
}

// --- the store ------------------------------------------------------------------

// The session ROOT: a torn-off window's process reads the same key.
@(private = "file")
license_dir :: proc() -> (string, bool) {
	when NEWTPAD_TESTS {if headless_store_refused() {return "", false}}
	return session_root()
}

license_file_path :: proc() -> (string, bool) {
	dir, ok := license_dir()
	if !ok {return "", false}
	return fmt.tprintf("%s\\license.txt", dir), true
}

@(private = "file")
license_state_path :: proc() -> (string, bool) {
	dir, ok := license_dir()
	if !ok {return "", false}
	return fmt.tprintf("%s\\license-state.txt", dir), true
}

// A small file, read only when its size is at most `max`: the size is checked
// BEFORE the read, so a huge file put there is never read into memory.
@(private = "file")
license_read_small :: proc(path: string, max: int) -> ([]u8, bool) {
	st := plat.file_stamp(path)
	if !st.ok || st.size <= 0 || st.size > i64(max) {return nil, false}
	return plat.file_read_range(path, 0, int(st.size), context.temp_allocator)
}

LICENSE_STATE_MAX :: 4096

// Read license.txt and check it again. Any failure is evaluation; the file is
// left in place (a later build may accept it).
@(private = "file")
license_load :: proc(st: ^License_State) {
	st.have = false
	st.lic = {}
	path, ok := license_file_path()
	if !ok {return}
	data, rok := license_read_small(path, base.LICENSE_INPUT_MAX)
	if !rok {return}
	v, l := license_check_text(string(data))
	if v != .Ok {
		base.log_info("license: license.txt is not used: %v", v)
		return
	}
	st.have = true
	st.lic = l
}

// license-state.txt: "quiet_from YYYY-MM-DD", "last_reminder YYYY-MM-DD". A
// line that does not parse is 0 (not known). quiet_from is the first run of a
// build that SELLS: the 14 quiet days count from when selling
// started. "first_run", which 0.141.0 to 0.142.1 wrote while they sold nothing,
// is not read: a 0.x user who updates to 1.0 gets 14 quiet days from then.
@(private = "file")
license_state_load :: proc() -> (first_run, last_shown: int) {
	path, ok := license_state_path()
	if !ok {return}
	data, rok := license_read_small(path, LICENSE_STATE_MAX)
	if !rok {return}
	for line in strings.split_lines(string(data), context.temp_allocator) {
		parts := strings.fields(line, context.temp_allocator)
		if len(parts) != 2 {continue}
		d, dok := base.license_date_parse(parts[1])
		if !dok {continue}
		switch parts[0] {
		case "quiet_from":
			first_run = base.license_day_number(d)
		case "last_reminder":
			last_shown = base.license_day_number(d)
		}
	}
	return
}

// The date of a day number (the inverse of base.license_day_number).
@(private = "file")
license_day_date :: proc(n: int) -> [3]int {
	z := n + 719468
	era := z / 146097
	doe := z - era * 146097
	yoe := (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
	y := yoe + era * 400
	doy := doe - (365 * yoe + yoe / 4 - yoe / 100)
	mp := (5 * doy + 2) / 153
	d := doy - (153 * mp + 2) / 5 + 1
	m := mp + 3 if mp < 10 else mp - 9
	return {y + (1 if m <= 2 else 0), m, d}
}

@(private = "file")
license_state_save :: proc(first_run, last_shown: int) -> bool {
	when NEWTPAD_TESTS {if g_license_state_no_write {return false}}
	path, ok := license_state_path()
	if !ok {return false}
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "newtpad-license-state 1\n")
	buf: [10]u8
	if first_run > 0 {fmt.sbprintf(&b, "quiet_from %s\n", base.license_date_text(license_day_date(first_run), buf[:]))}
	if last_shown > 0 {fmt.sbprintf(&b, "last_reminder %s\n", base.license_date_text(license_day_date(last_shown), buf[:]))}
	return plat.file_write_atomic(path, b.buf[:])
}

// --- start ----------------------------------------------------------------------

// At start, every process (a torn-off window too): the key, and the first run.
license_start :: proc(app: ^App) {
	st := &app.license
	license_load(st)
	today := license_today()
	first, last := license_state_load()
	st.last_shown = last
	// A build that sells nothing (0.x, or no trusted key) records nothing: the
	// quiet days start at the first run of a build that sells.
	if !license_selling() {
		st.first_run = 0
	} else {
		// A missing first run becomes today and is written. A stored one is kept
		// as it is, also in the future (base.license_first_run_fix): never rewritten.
		st.first_run = base.license_first_run_fix(first, today)
		if first <= 0 && today > 0 {license_state_save(st.first_run, st.last_shown)}
	}
	if st.have {
		ub: [10]u8
		base.log_info("license: licensed (key %s, updates until %s)", base.license_key_id(&st.lic), base.license_date_text(st.lic.until, ub[:]))
	}
	when NEWTPAD_TESTS {
		// A driven instance's pictures: trust the test key. Test
		// builds only.
		if t := os.get_env("NEWTPAD_LICENSE_TEST", context.temp_allocator); t != "" {
			if strings.contains(t, "key") {
				// The pictures show the selling state, whatever the version.
				g_license_test_major_on, g_license_test_major = true, 1
				license_test_keys_enable()
				license_load(st)
			}
		}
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
license_enter_clipboard :: proc(app: ^App, w: ^plat.Window) {
	text, ok := plat.clipboard_get_text(w.hwnd if w != nil else nil, context.temp_allocator)
	if !ok || strings.trim_space(text) == "" {
		notice_error(app, "The clipboard has no text. Copy the whole license key from the email first.", .License_Result)
		return
	}
	license_enter(app, text)
}

license_remove :: proc(app: ^App) {
	st := &app.license
	path, ok := license_file_path()
	exists := false
	if ok {exists, _ = plat.path_exists(path)}
	if !st.have && !exists {
		app_note(app, "There is no license key to remove.")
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

// After a save that succeeded (save_request). The save is over: nothing here can
// stop, delay or change it. At most once a day; never for a copy whose key
// covers the build that runs.
license_on_save :: proc(app: ^App) {
	st := &app.license
	if license_covered(st) || !license_selling() {return}
	today := license_today()
	if today <= 0 {return}
	// last_shown is set below in memory whether or not the file write works, so
	// a folder that cannot be written still gives once a day, never every save.
	if !license_reminder_due_now(st, today) {return}
	// Another window may have shown it today, or a key may have been entered
	// there: read both files again before showing it.
	license_load(st)
	if license_covered(st) {return}
	first, last := license_state_load()
	if first > 0 {st.first_run = base.license_first_run_fix(first, today)}
	if last > 0 {st.last_shown = last}
	if !license_reminder_due_now(st, today) {return}
	// It never replaces or queues behind a notice from the same save (a keys.txt
	// refusal, a theme error): it waits for a save with nothing to say, and the
	// day is not used up until it has really shown.
	if license_notice_busy(app) {return}
	st.last_shown = today
	license_state_save(st.first_run, st.last_shown)
	license_reminder_post(app)
}

// No key: 14 quiet days from the first run, then once a day. A key the running
// build is newer than: once a day from the first day, no quiet days.
@(private = "file")
license_reminder_due_now :: proc(st: ^License_State, today: int) -> bool {
	if st.have {return base.license_renew_due(st.last_shown, today)}
	return base.license_reminder_due(false, st.first_run, st.last_shown, today)
}

// A notice is on screen, or one is waiting behind an Error.
@(private = "file")
license_notice_busy :: proc(app: ^App) -> bool {
	return app_error_active(app) || app_notice_active(app) || len(app.notice_wait) > 0
}

// The reminder's words: for no key, or for a key the running build is newer
// than. Temp-allocated.
license_reminder_text :: proc(st: ^License_State) -> string {
	if st.have {
		ub: [10]u8
		until := base.license_date_text(st.lic.until, ub[:])
		// The key's own length: not every key is for three years.
		switch n := base.license_years(st.lic.issued, st.lic.until); n {
		case 0:
			return fmt.tprintf("Your license covers versions released until %s. Renew it to cover newer versions.", until)
		case 1:
			return fmt.tprintf("Your license covers versions released until %s. Renew for 1 more year of updates.", until)
		case:
			return fmt.tprintf("Your license covers versions released until %s. Renew for %d more years of updates.", until, n)
		}
	}
	return "If you keep using Newtpad, buy a license."
}

license_reminder_post :: proc(app: ^App) {
	buy := "Renew license" if app.license.have else "Buy license"
	notice_post(app, license_reminder_text(&app.license), .Info, .License_Reminder, {{buy, .License_Buy, ""}, {"Enter key", .License_Enter, ""}})
}

// About > License: the description.
license_about :: proc(app: ^App) -> string {
	if app.license.have && !license_covered(&app.license) {
		ub: [10]u8
		nb, ob: [base.LICENSE_NAME_MAX]u8
		who := base.license_name_display(&app.license.lic, nb[:])
		if org := base.license_org_display(&app.license.lic, ob[:]); org != "" {who = fmt.tprintf("%s, %s", who, org)}
		return fmt.tprintf("Licensed to %s. This version is newer than your license covers (updates until %s).", who, base.license_date_text(app.license.lic.until, ub[:]))
	}
	if app.license.have {return license_summary(&app.license)}
	if !license_selling() {return "Newtpad is free until version 1.0. If you have a license key, copy it, then click Paste license key."}
	return "Not licensed. A license gives 3 years of updates. Copy your key, then click Paste license key."
}
