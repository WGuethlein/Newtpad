// Layer: program -- THE LICENSE, around the check (license spec
// docs/superpowers/specs/2026-12-13-license.md; HANDOFF §6fc). The check itself
// is src/base/license.odin; a review reads that, then this file, then
// update_license_allows in update_apply.odin, and has all of it.
//
//   license_start       at start: read license.txt and license-state.txt
//   license_enter       a pasted block: check it at once, store it, one line
//   license_remove      forget the key
//   license_on_save     after a save that succeeded: the reminder, once a day
//   license_buy         the Buy link, on a click only
//
// No feature is locked, ever (owner decision P01). Nothing here touches the
// network. The reminder is an Info notice: it never takes focus, never blocks,
// and runs after the save has finished.
//
// NO KEYS, NO SALES: a build whose license_pubkey.txt trusts no key (`none`,
// before the owner makes the license key) cannot accept any key, so it sells
// nothing: no reminder, no Buy, no price, no License row (license_selling).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import base "src:base"
import plat "src:platform"

// The trusted license public keys and the revoked list, compiled in (spec §2.3).
LICENSE_PUBKEY_TEXT :: #load("license_pubkey.txt", string)
LICENSE_REVOKED_TEXT :: #load("license_revoked.txt", string)

// The checkout page. Opened only when the user clicks Buy, never on its own.
LICENSE_BUY_URL :: "https://newtpad.com/buy"
// The price text. Never "one-time" (owner decision P03).
LICENSE_PRICE :: "$30"

License_State :: struct {
	have:       bool, // a key that passed base.license_check: not revoked, a trusted signature
	lic:        base.License,
	first_run:  int, // day numbers (base.license_day_number); 0 = not known
	last_shown: int, // the day the reminder last showed: license-state.txt's, or this process's
}

// What the update worker gets: a copy, taken when the job starts.
Update_License :: struct {
	have:  bool,
	until: [3]int,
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
	license_test_block :: proc(name, order: string, issued, until: [3]int, id := "t1") -> string {
		s := LICENSE_TEST_SEED
		l, _ := base.license_sign(s[:], id, name, order, issued, until)
		return base.license_block(&l)
	}
}

license_keys :: proc() -> base.License_Keys {
	when NEWTPAD_TESTS {if g_license_test_keys_on {return {} if g_license_test_keys_none else g_license_test_keys}}
	return base.license_keys_parse(LICENSE_PUBKEY_TEXT)
}

// Whether this build sells anything: it trusts at least one license key. With
// none, no key could ever be accepted, so there is no reminder, no Buy and no
// price anywhere.
license_selling :: proc() -> bool {
	return license_keys().n > 0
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

license_today :: proc() -> int {
	d := license_today_date()
	if !base.license_date_valid(d) {return 0}
	return base.license_day_number(d)
}

// --- the store ------------------------------------------------------------------

// The session ROOT (spec §3): a torn-off window's process reads the same key.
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

// license-state.txt: "first_run YYYY-MM-DD", "last_reminder YYYY-MM-DD". A
// line that does not parse is 0 (not known).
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
		case "first_run":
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
	if first_run > 0 {fmt.sbprintf(&b, "first_run %s\n", base.license_date_text(license_day_date(first_run), buf[:]))}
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
	// A missing first run becomes today and is written. A stored one is kept as
	// it is, also in the future (base.license_first_run_fix): never rewritten.
	st.first_run = base.license_first_run_fix(first, today)
	st.last_shown = last
	if first <= 0 && today > 0 {license_state_save(st.first_run, st.last_shown)}
	if st.have {
		ub: [10]u8
		base.log_info("license: licensed (key %s, updates until %s)", base.license_key_id(&st.lic), base.license_date_text(st.lic.until, ub[:]))
	}
	when NEWTPAD_TESTS {
		// A driven instance's pictures (HANDOFF §6fc): trust the test key, and show
		// the update-refused note. Test builds only.
		if t := os.get_env("NEWTPAD_LICENSE_TEST", context.temp_allocator); t != "" {
			if strings.contains(t, "key") {
				license_test_keys_enable()
				license_load(st)
			}
			if strings.contains(t, "refused") {license_update_refused_notice(app, {2029, 12, 20})}
		}
	}
}

// --- entering and removing a key -------------------------------------------------

// The one plain line for each verdict (spec §2.2).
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
	}
	return "Newtpad could not read this license key."
}

// "Licensed to Jane Example. Updates until 2029-12-20." Temp-allocated. The
// name as SHOWN: no bidi or zero-width characters (base.license_name_display).
license_summary :: proc(st: ^License_State) -> string {
	ub: [10]u8
	nb: [base.LICENSE_NAME_MAX]u8
	return fmt.tprintf("Licensed to %s. Updates until %s.", base.license_name_display(&st.lic, nb[:]), base.license_date_text(st.lic.until, ub[:]))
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

// --- the reminder (spec §4) ----------------------------------------------------------

// After a save that succeeded (save_request). The save is over: nothing here can
// stop, delay or change it. At most once a day; never for a licensed copy.
license_on_save :: proc(app: ^App) {
	st := &app.license
	if st.have || !license_selling() {return}
	today := license_today()
	if today <= 0 {return}
	// last_shown is set below in memory whether or not the file write works, so
	// a folder that cannot be written still gives once a day, never every save.
	if !base.license_reminder_due(st.have, st.first_run, st.last_shown, today) {return}
	// Another window may have shown it today, or a key may have been entered
	// there: read both files again before showing it.
	license_load(st)
	if st.have {return}
	first, last := license_state_load()
	if first > 0 {st.first_run = base.license_first_run_fix(first, today)}
	if last > 0 {st.last_shown = last}
	if !base.license_reminder_due(st.have, st.first_run, st.last_shown, today) {return}
	// It never replaces or queues behind a notice from the same save (a keys.txt
	// refusal, a theme error): it waits for a save with nothing to say, and the
	// day is not used up until it has really shown.
	if license_notice_busy(app) {return}
	st.last_shown = today
	license_state_save(st.first_run, st.last_shown)
	license_reminder_post(app)
}

// A notice is on screen, or one is waiting behind an Error.
@(private = "file")
license_notice_busy :: proc(app: ^App) -> bool {
	return app_error_active(app) || app_notice_active(app) || len(app.notice_wait) > 0
}

license_reminder_post :: proc(app: ^App) {
	notice_post(app, fmt.tprintf("A Newtpad license is %s.", LICENSE_PRICE), .Info, .License_Reminder, {{"Buy license", .License_Buy, ""}, {"Enter key", .License_Enter, ""}})
}

// The update worker refused a release signed after the key's window (spec §6).
license_update_refused_notice :: proc(app: ^App, until: [3]int) {
	ub: [10]u8
	msg := fmt.tprintf("Could not update: updates released after %s need a license renewal. Newtpad %s still works.", base.license_date_text(until, ub[:]), NEWTPAD_VERSION)
	if license_selling() {
		notice_error(app, msg, .Update_Failed, {{"Renew license", .License_Buy, ""}})
	} else {
		notice_error(app, msg, .Update_Failed)
	}
}

// About > License (spec §5.1): the description.
license_about :: proc(app: ^App) -> string {
	if app.license.have {return license_summary(&app.license)}
	return fmt.tprintf("Not licensed. A license is %s, with 3 years of updates. Copy your key, then click Paste license key.", LICENSE_PRICE)
}

// For the worker (update_spawn): the window, copied.
license_update_window :: proc(app: ^App) -> Update_License {
	if !app.license.have {return {}}
	return {have = true, until = app.license.lic.until}
}
