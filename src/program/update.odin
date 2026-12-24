// Layer: program — the update check: at most once a day by itself, and whenever
// the user asks (Settings ▸ About, the palette).
//
// One HTTPS GET to the GitHub Releases API, a numeric compare against
// NEWTPAD_VERSION, and either "you are up to date", an offer to update, or "could
// not check". The daily check runs at a start, or when the window becomes active
// (a window can stay open for weeks); nothing runs on a timer, and the setting
// turns it off. No telemetry: the only bytes that leave the machine are a plain
// GET with a product-name User-Agent — no identifiers, no query parameters.
//
// **The request never runs on the UI thread.** the project rules: the main thread builds
// UI and handles input and nothing else. A synchronous WinHTTP call on it freezes
// the window for the connect timeout on a captive portal, which is exactly the
// network people are on when they wonder whether the app is broken. The worker
// follows the same shape as the line-count indexer (doc.odin's Line_Index) and the
// search worker (find.odin): copy nothing that can move, work in private memory,
// publish once, cancel via a polled flag, and join on teardown.
//
// **The version compare is the part that will be wrong if anything is.**
// "v0.19.0" vs "v0.9.0" is not a string compare — string order says 0.9.0 wins.
// It parses three integers, and a tag it cannot parse is "could not check", never
// "up to date". The safe answer when we do not know is not silence.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

UPDATE_HOST :: "api.github.com"
UPDATE_PATH :: "/repos/WGuethlein/Newtpad/releases/latest"
// Where the user is sent if they want the new version. The human page, not the
// API — and a constant, never anything assembled from the response, so a
// compromised or spoofed API can direct the browser nowhere we did not choose.
UPDATE_RELEASES_URL :: "https://github.com/WGuethlein/Newtpad/releases/latest"

// The real response is ~3.5 KB. 256 KB is generous room for release notes and
// still refuses anything absurd rather than allocating it (platform/http.odin
// enforces this inside the read loop).
UPDATE_MAX_BYTES :: 256 * 1024

// Per WinHTTP phase (resolve / connect / send / receive), not for the whole
// call. It is deliberately short because `update_stop` JOINS this thread at
// teardown and a blocking WinHTTP call cannot be interrupted.
//
// **It is NOT a 4-second bound on exit, and an earlier version of this comment
// said it was.** Resolve, connect and send all stack inside one
// `WinHttpSendRequest`, and `WINHTTP_OPTION_CONNECT_RETRIES` defaults to 5, so
// the true worst case is tens of seconds on a black-holed route. Worse, there
// is no `window_destroy` in this tree: the window is still on screen with its
// pump dead for the whole join, so Windows ghosts it as "Not Responding".
// No data is at risk — `session_save` has already run by then — but a slow,
// visibly hung exit is the exact opposite of what this product is for.
//
// **The fix is to remove the reason to join, not to shorten this.** The join
// exists only because `Update_Check` lives in a local of `main` and
// `diag_shutdown` runs after `app_destroy`, so a detached worker would write
// into a dead frame and log into a closed sink. Move it to package-level
// storage (or heap-box it and abandon it) and `update_stop` becomes
// `atomic_store(&cancel, true)` with no wait at all. ~15 lines, tracked in
// the project notes.
UPDATE_TIMEOUT_MS :: 4000

// Longest tag we will keep. Real tags are "v0.19.0"; anything approaching this is
// already not a version.
UPDATE_TAG_MAX :: 64

Update_Status :: enum u8 {
	Idle, // never run
	Up_To_Date,
	Newer,
	Failed, // "could not check" — `reason` says why
}

// One check. Lives on the App; there is at most one in flight (update_start
// refuses a second) because two would race to publish into the same fields for
// no benefit.
//
// Everything below `th` is written by the worker and read by the main thread,
// and the handoff is the join in `update_poll`, not the `done` flag: `done` only
// tells the main thread that joining will not block. Reading the payload after
// `thread.join` needs no atomics and no ordering argument, which is why the tag
// is a fixed array and `reason` is always a string literal — nothing crosses the
// thread boundary that either side has to free.
Update_Check :: struct {
	th:       ^thread.Thread,
	cancel:   bool, // atomic
	done:     bool, // atomic
	job:      Update_Job,
	quiet:    bool, // a check started at start: silent unless there is a newer version
	register: bool, // before the job: write the Installed apps entry again (install_entry_refresh)
	status:   Update_Status,
	tag:      [UPDATE_TAG_MAX]u8,
	tag_len:  int,
	reason:   string, // literal; empty unless status == .Failed (or an apply failed)
	// .Apply: the exe to replace (heap, freed at the reap) and the version the
	// API announced; `applied` is the worker's answer.
	target:   string,
	expected: [3]int,
	applied:  bool,
	terms:    Update_Terms, // .Apply: the user's key going in, the signed date coming out
	replaced: plat.Replace_Result, // .Apply: exe_replace's final state
	warn:     string, // .Install: literal; a part that was skipped (the PATH)
	// Main thread only: what About shows, and the version it is about.
	stage:    Update_Stage,
	avail:    [3]int,
	// The signed date of `avail`, known once a click on Update read its .sig and had
	// to stop there. Zero: not known, or the user's key covers it.
	avail_date: [3]int,
	// The daily check of this window (the primary's; false: this process does none).
	auto:       bool,
	last_check: i64, // Unix seconds, as update-state.txt had it
	was_active: bool, // the window's state at the last frame
}

// The one worker runs one of these at a time. .Install shares it with the
// updater: the install copies megabytes, writes ~80 registry
// values, makes a COM shortcut and broadcasts WM_SETTINGCHANGE with a 2 s wait
// per window, none of which may run on the UI thread.
Update_Job :: enum u8 {
	Check, // ask the API for the latest version
	Apply, // download, verify and swap in `expected` (update_apply.odin)
	Install, // install this exe (install.odin, install_job_run)
	Register, // nothing but `register` above: a start with no check due
}

// What the Updates row in About says. Main thread only.
Update_Stage :: enum u8 {
	Idle,
	Available, // `avail` is newer than this build
	Downloading,
	Ready, // `avail` is in place; a restart starts it
}

// --- version compare (pure) -------------------------------------------------

// Longest run of digits accepted per component. A version number is not a
// bignum, and refusing an absurd one is better than silently wrapping: an
// overflowed component could compare as *smaller* than the running version and
// turn a real update into "you are up to date".
@(private = "file")
VERSION_DIGITS_MAX :: 9

// "v0.19.0" / "0.19.0" -> (0, 19, 0). ok=false on anything else: a missing or
// extra component, a non-numeric component, an empty component, trailing text,
// or a component too long to hold. Callers must treat !ok as "could not check".
@(optimization_mode = "favor_size")
version_parse :: proc(s: string) -> (major, minor, patch: int, ok: bool) {
	t := s
	// The leading `v` is optional because GitHub tags carry it and the constant
	// in version.odin does not; both must parse to the same triple or every
	// comparison is off by a prefix.
	// Canonical only: a lowercase `v`, and no
	// leading zero in a component. The download URL is rebuilt from the three
	// integers as `v<a>.<b>.<c>`, so a tag spelled `V0.139.0` or `v0.0139.0` would
	// pass here and then 404 with a message that blames GitHub.
	if len(t) > 0 && t[0] == 'v' {t = t[1:]}

	out: [3]int
	at := 0
	for i in 0 ..< 3 {
		if i > 0 {
			if at >= len(t) || t[at] != '.' {return 0, 0, 0, false}
			at += 1
		}
		start := at
		n := 0
		for at < len(t) && t[at] >= '0' && t[at] <= '9' {
			n = n * 10 + int(t[at] - '0')
			at += 1
		}
		digits := at - start
		if digits == 0 || digits > VERSION_DIGITS_MAX {return 0, 0, 0, false}
		if digits > 1 && t[start] == '0' {return 0, 0, 0, false}
		out[i] = n
	}
	// Trailing anything — "0.19.0.1", "0.19.0-rc1", "0.19.0 " — is not a version
	// we know how to order, so it is not a version. Pre-release suffixes would
	// need real precedence rules; refusing is honest and says "could not check".
	if at != len(t) {return 0, 0, 0, false}
	return out[0], out[1], out[2], true
}

// Strictly newer, component by component. Equal is NOT newer — a released build
// checking against its own tag must say "up to date", not offer itself.
version_newer :: proc(a, b: [3]int) -> bool {
	for i in 0 ..< 3 {
		if a[i] != b[i] {return a[i] > b[i]}
	}
	return false
}

// --- response parsing (untrusted bytes) -------------------------------------

// Pull `tag_name`'s value out of a GitHub release JSON document, into `out`.
// The returned string aliases `out`, so it lives exactly as long as the caller's
// buffer.
//
// A hand-rolled scan rather than a JSON dependency: one field does not justify a
// parser, and the dependency bar says hand-roll when in doubt. The input is
// bytes from the network, so nothing here trusts the shape of the document —
// every step can fail and every failure is "could not check".
//
// `"tag_name"` can legitimately appear inside another string (release notes
// quoting the field name), so a candidate that is not followed by `: "..."` is
// skipped rather than treated as a malformed document.
update_extract_tag :: proc(body: []u8, out: []u8) -> (tag: string, ok: bool) {
	KEY :: "\"tag_name\""
	s := string(body)
	at := 0
	for {
		i := strings.index(s[at:], KEY)
		if i < 0 {return "", false}
		p := at + i + len(KEY)
		at = p // next candidate starts after this key, whatever happens below

		for p < len(s) && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n') {p += 1}
		if p >= len(s) || s[p] != ':' {continue}
		p += 1
		for p < len(s) && (s[p] == ' ' || s[p] == '\t' || s[p] == '\r' || s[p] == '\n') {p += 1}
		// A null tag_name is valid JSON and means "no tag", not "parse error" —
		// but it is still nothing we can compare, so it fails like everything else.
		if p >= len(s) || s[p] != '"' {continue}
		p += 1

		start := p
		for p < len(s) && s[p] != '"' {
			// An escape means the value is not a plain tag. Real tags are
			// [A-Za-z0-9.\-_]; decoding \u sequences here would be a JSON string
			// parser, which is the dependency this scan exists to avoid. Refuse.
			if s[p] == '\\' {return "", false}
			p += 1
		}
		// Ran off the end without a closing quote: the body was truncated.
		if p >= len(s) {return "", false}
		val := s[start:p]
		if len(val) == 0 || len(val) > len(out) {return "", false}
		copy(out, transmute([]u8)val)
		return string(out[:len(val)]), true
	}
}

// Why a check failed, as a literal so nothing has to own it across the thread
// boundary. Every branch is "could not check" — none of them may ever be
// presented as "up to date".
update_http_reason :: proc(res: plat.Http_Result, status: int) -> string {
	switch res {
	case .Ok:
		return "" // not a failure
	case .Timeout:
		return "the connection to GitHub timed out"
	case .Network:
		return "could not reach GitHub"
	case .Too_Large:
		return "GitHub's reply was larger than expected"
	case .Bad_Status:
		return "GitHub refused the request" // includes a refused redirect
	}
	return "the check did not complete"
}

// The whole decision, as a pure function of what the network produced. Split out
// of the worker deliberately: "a tag that does not parse is could-not-check,
// never up-to-date" is a claim about this table, and a claim that can only be
// exercised by making a real request is a claim nothing checks. `updatetest`
// drives every row of it — every Http_Result, and every way a body can be
// hostile — with no socket involved.
//
// `tag` aliases `tag_out` and is empty on failure. A non-.Failed result ALWAYS
// means both versions parsed; there is no path to .Up_To_Date that skipped a
// comparison.
update_decide :: proc(
	res: plat.Http_Result,
	http_status: int,
	body: []u8,
	current: string,
	tag_out: []u8,
) -> (
	st: Update_Status,
	tag: string,
	reason: string,
) {
	if res != .Ok {
		return .Failed, "", update_http_reason(res, http_status)
	}
	got, tok := update_extract_tag(body, tag_out)
	if !tok {
		return .Failed, "", "GitHub's reply did not contain a version tag"
	}
	tmaj, tmin, tpat, tpok := version_parse(got)
	if !tpok {
		return .Failed, "", "the published version tag could not be read"
	}
	// The running build's own constant is parsed too, and a failure here is also
	// "could not check". Assuming it parses would make a typo in version.odin
	// silently answer every check with "up to date".
	cmaj, cmin, cpat, cpok := version_parse(current)
	if !cpok {
		return .Failed, "", "this build's own version could not be read"
	}
	if version_newer({tmaj, tmin, tpat}, {cmaj, cmin, cpat}) {
		return .Newer, got, ""
	}
	return .Up_To_Date, got, ""
}

// --- the worker -------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
update_worker :: proc(data: rawptr) {
	u := (^Update_Check)(data)
	// Set last, always, on every path: `update_poll` will not join until it is
	// set, so a worker that returns without setting it is a thread the main loop
	// waits on forever.
	defer intrinsics.atomic_store(&u.done, true)

	fail :: proc(u: ^Update_Check, why: string) {
		u.status = .Failed
		u.reason = why
	}

	// Polled at each point where there is real work still to come. It cannot
	// interrupt the blocking WinHTTP call in the middle — that is what
	// UPDATE_TIMEOUT_MS bounds — but it stops us doing anything further for a
	// window that is already closing.
	if intrinsics.atomic_load(&u.cancel) {
		fail(u, "the check was canceled")
		return
	}

	if u.register {install_entry_refresh()}
	if u.job == .Register {return}

	if u.job == .Apply {
		// The trust path, whole, in update_apply.odin.
		u.applied, u.reason, u.replaced = update_apply_run(u.target, u.expected, &u.cancel, &u.terms)
		return
	}
	if u.job == .Install {
		u.applied, u.reason, u.warn = install_job_run()
		return
	}

	body, status, res := update_api_get()
	defer delete(body)

	if intrinsics.atomic_load(&u.cancel) {
		fail(u, "the check was canceled")
		return
	}

	// Everything past this point is the pure decision table. The worker holds no
	// judgment of its own, which is what lets updatetest exercise all of it.
	st, tag, reason := update_decide(res, status, body, NEWTPAD_VERSION, u.tag[:])
	u.status = st
	u.tag_len = len(tag)
	u.reason = reason
	if st == .Failed {
		base.log_warn("update: could not check (%v, HTTP %d, %d bytes): %s", res, status, len(body), reason)
	} else {
		base.log_info("update: latest=%s running=%s -> %v", tag, NEWTPAD_VERSION, st)
	}
}

// The API's answer. In a test build updateapplytest can answer instead, so the
// check runs end to end with no socket (and counts that it never reached one).
when NEWTPAD_TESTS {
	g_update_api_fake: bool
	g_update_api_body: string
}

@(private = "file")
update_api_get :: proc() -> (body: []u8, status: int, res: plat.Http_Result) {
	when NEWTPAD_TESTS {
		if g_update_api_fake {
			b := make([]u8, len(g_update_api_body))
			copy(b, g_update_api_body)
			return b, 200, .Ok
		}
	}
	return plat.http_get(UPDATE_HOST, UPDATE_PATH, UPDATE_MAX_BYTES, UPDATE_TIMEOUT_MS)
}

// --- lifecycle (main thread only) -------------------------------------------

update_running :: proc(u: ^Update_Check) -> bool {
	return u.th != nil && !intrinsics.atomic_load(&u.done)
}

// Reap a finished worker. Idempotent; returns true if a result was just
// collected (so update_poll knows to surface it exactly once).
@(private = "file")
update_reap :: proc(u: ^Update_Check) -> bool {
	if u.th == nil || !intrinsics.atomic_load(&u.done) {return false}
	thread.join(u.th) // already done; this cannot block
	thread.destroy(u.th)
	u.th = nil
	return true
}

// Start a worker for `job`. False (and nothing started) when one is running.
@(private = "file")
@(optimization_mode = "favor_size")
update_spawn :: proc(app: ^App, job: Update_Job, quiet: bool, register := false) -> bool {
	u := &app.update
	if update_running(u) {return false}
	update_reap(u) // a previous result whose worker was never joined
	delete(u.target)
	u.target = ""
	u.job = job
	u.quiet = quiet
	u.register = register
	u.status = .Idle
	u.reason = ""
	u.tag_len = 0
	u.applied = false
	u.replaced = .Ok
	u.warn = ""
	intrinsics.atomic_store(&u.done, false)
	intrinsics.atomic_store(&u.cancel, false)
	if job == .Apply {
		u.target = update_target(context.allocator)
		u.expected = u.avail
		// Copied, not shared: the worker never reads the App's license.
		u.terms = {have = app.license.have, until = app.license.lic.until, told = u.avail_date != {}}
	}
	u.th = thread.create_and_start_with_data(u, update_worker)
	if u.th == nil {
		intrinsics.atomic_store(&u.done, true)
		base.log_error("update: could not start the worker thread")
		return false
	}
	return true
}

// Start the install (install.odin) on the worker. False when it is busy.
update_spawn_install :: proc(app: ^App) -> bool {
	if update_running(&app.update) {return false}
	return update_spawn(app, .Install, false)
}

// Start a check. One worker at a time: a second invocation while one is running
// says so rather than spawning another. `quiet` (the daily check) says
// nothing unless there is a newer version.
@(optimization_mode = "favor_size")
update_start :: proc(app: ^App, quiet := false) {
	if update_running(&app.update) {
		if !quiet {app_note_program(app, "Already checking for updates..." if app.update.job == .Check else update_busy_text(&app.update))}
		return
	}
	if !update_spawn(app, .Check, quiet) {
		if !quiet {app_note_program(app, "Could not check for updates.")}
		return
	}
	if !quiet {app_note_program(app, "Checking github.com for updates...")}
}

// What the worker is doing, for a click that has to wait for it. A literal.
@(private = "file")
update_busy_text :: proc(u: ^Update_Check) -> string {
	switch u.job {
	case .Apply:
		return "Newtpad is already downloading the update."
	case .Install:
		return "Newtpad is still installing itself. Try again in a moment."
	case .Check:
		return "Newtpad is still checking for updates. Try again in a moment."
	case .Register:
	}
	return "Newtpad is busy for a moment. Try again."
}

// "Update": download, verify and swap in the version a check found.
@(optimization_mode = "favor_size")
update_apply_start :: proc(app: ^App) {
	u := &app.update
	if u.stage == .Ready {
		text, _ := update_ready_text(app)
		app_note_program(app, text)
		return
	}
	// Before the stage: "there is no update" is false while one is coming in.
	if update_running(u) {
		app_note_program(app, update_busy_text(u))
		return
	}
	if u.stage != .Available {
		app_note_program(app, "There is no update to install. Check for updates first.")
		return
	}
	if !update_spawn(app, .Apply, false) {
		notice_error(app, "Could not update: the download could not start. This version still works.", .Update_Failed, UPDATE_PAGE_ACT)
		return
	}
	u.stage = .Downloading
	app_note_program(app, fmt.tprintf("Downloading Newtpad %d.%d.%d...", u.avail[0], u.avail[1], u.avail[2]))
}

// Cancel and join. Called from app_destroy, before anything the worker's fields
// live in goes away. A worker that outlives the window is worse than no updater:
// it writes into a freed App and, if the process is mid-teardown, into a freed
// heap. The join can block for up to UPDATE_TIMEOUT_MS because a synchronous
// WinHTTP call cannot be interrupted — that bounded wait is the price, and it is
// the reason the timeout is four seconds rather than thirty. (A download is cut
// between reads by the cancel flag; its phases are HTTP_PHASE_MS each.)
update_stop :: proc(u: ^Update_Check) {
	if u.th != nil {
		intrinsics.atomic_store(&u.cancel, true)
		thread.join(u.th)
		thread.destroy(u.th)
		u.th = nil
	}
	delete(u.target)
	u.target = ""
}

// The next step of every update that failed: the page a person can download from.
@(private = "file")
UPDATE_PAGE_ACT := []Notice_Action{{"Open download page", .None, UPDATE_RELEASES_URL}}

// What changes for this user with version `v`, in one sentence, or "". `date` is
// the release's signed date when it is known. With a key only the date matters:
// a key that covers the release means that nothing changes. It reads alone, too:
// About shows it beside the button that names the version. Temp-allocated.
@(optimization_mode = "favor_size")
update_terms_text :: proc(app: ^App, v, date: [3]int) -> string {
	if app.license.have {
		if date == {} || base.license_covers(app.license.lic.until, date) {return ""}
		ub: [10]u8
		return fmt.tprintf("Your license covers versions released until %s, and this one is newer. It works in full, but reminds you once a day to renew.", base.license_date_text(app.license.lic.until, ub[:]))
	}
	if license_before_sales() && v[0] >= 1 {
		return license_offer_text()
	}
	return ""
}

// "Newtpad 1.0.0 is available. ...", the offer.
@(private = "file")
@(optimization_mode = "favor_size")
update_offer_text :: proc(app: ^App) -> string {
	u := &app.update
	v := u.avail
	if t := update_terms_text(app, v, u.avail_date); t != "" {return fmt.tprintf("Newtpad %d.%d.%d is available. %s", v[0], v[1], v[2], t)}
	return fmt.tprintf("Newtpad %d.%d.%d is available. You are running %s.", v[0], v[1], v[2], NEWTPAD_VERSION)
}

// A notice with two actions, never a question: it only informs, and nothing that
// only informs is modal. It hides after a few seconds and About keeps the state.
@(private = "file")
@(optimization_mode = "favor_size")
update_offer_post :: proc(app: ^App) {
	notice_post(app, update_offer_text(app), .Info, .Update_Available, {{"Update", .Update_Install, ""}, {"Not now", .None, ""}})
}

// Once per frame. Collects a finished worker and tells the user. Nothing here
// runs while the worker does — the whole point is that the frame loop keeps
// drawing until this picks a result up. Also where the window's turn to active
// is seen: the daily check of a window that stays open (update_on_active).
update_poll :: proc(app: ^App, w: ^plat.Window) {
	about_doc_frame(app)
	install_sweep_frame()
	u := &app.update
	if w != nil {
		if w.active && !u.was_active {update_on_active(app, update_now())}
		u.was_active = w.active
	}
	if !update_reap(u) {return}
	if u.job == .Apply {
		update_poll_apply(app)
		return
	}
	if u.job == .Install {
		install_poll(app)
		return
	}
	if u.job == .Register {return} // the log has it; nothing to tell the user

	// The Settings sheet's About page shows the answer in its Updates row.
	sn := &app.sheet
	switch u.status {
	case .Up_To_Date:
		sn.update_len = len(fmt.bprintf(sn.update_note[:], "Newtpad %s is the latest version.", NEWTPAD_VERSION))
	case .Newer:
		sn.update_len = 0 // the stage says it (update_about)
	case .Failed:
		sn.update_len = len(fmt.bprintf(sn.update_note[:], "Could not check for updates."))
	case .Idle:
	}
	switch u.status {
	case .Up_To_Date:
		if u.stage == .Available {u.stage = .Idle} // a check that now says otherwise
		if !u.quiet {app_note_program(app, strings.concatenate({"Newtpad ", NEWTPAD_VERSION, " is the latest version."}, context.temp_allocator))}
	case .Newer:
		a, b, c, _ := version_parse(string(u.tag[:u.tag_len])) // update_decide parsed it already
		if u.stage == .Ready && u.avail == {a, b, c} {break} // already in place
		if u.avail != {a, b, c} {u.avail_date = {}} // another release, another date
		u.avail = {a, b, c}
		u.stage = .Available
		update_offer_post(app)
	case .Failed:
		// The reason goes in the log, not the status bar: the bar is one short
		// line and the distinction between "timed out" and "GitHub refused the
		// request" is a diagnostic, not something to act on.
		base.log_warn("update: could not check — %s", u.reason)
		if !u.quiet {notice_post(app, "Could not check for updates.", .Info, .Update_Failed, UPDATE_PAGE_ACT)}
	case .Idle:
	// A reaped worker always set one of the three above; nothing to say.
	}
	u.status = .Idle
}

@(private = "file")
update_poll_apply :: proc(app: ^App) {
	u := &app.update
	v := u.expected
	// A roll back that failed: say where the old exe is, before `target` goes.
	kept := ""
	if plat.replace_result_kept_old(u.replaced) {kept = plat.exe_kept_old(u.target)}
	target := strings.clone(u.target, context.temp_allocator)
	delete(u.target)
	u.target = ""
	if plat.replace_result_kept_old(u.replaced) {
		u.stage = .Idle
		base.log_error("update: v%d.%d.%d: %s; old exe kept at %q", v[0], v[1], v[2], u.reason, kept)
		then := ""
		switch {
		case u.replaced == .No_Exe && kept != "":
			// A rename, and only when nothing is there: another copy of Newtpad may
			// have put the new version in place since, and a copy would put the old one
			// over it.
			cut := base.find_last_byte(target, '\\') + 1
			then = fmt.tprintf(" Before you close Newtpad, open %s. If there is no %s in it, rename %s to %s.", target[:max(cut - 1, 0)], target[cut:], kept[base.find_last_byte(kept, '\\') + 1:], target[cut:])
		case u.replaced == .No_Exe:
			then = " Download Newtpad again before you close it."
		case kept != "":
			then = fmt.tprintf(" The old version is kept at %s.", kept)
		}
		notice_error(app, fmt.tprintf("Could not update: %s.%s", u.reason, then), .Update_Failed, UPDATE_PAGE_ACT)
		return
	}
	if u.terms.ask {
		// Nothing is downloaded and nothing has changed: say what this version
		// means for the user's key, and offer it again. The next click installs.
		u.stage = .Available
		u.avail_date = u.terms.date
		update_offer_post(app)
		return
	}
	if u.applied {
		u.stage = .Ready
		u.avail = v
		if text, can := update_ready_text(app); can {
			notice_post(app, text, .Success, .Update_Ready, {{"Restart now", .Update_Restart, ""}, {"Later", .None, ""}})
		} else {
			notice_post(app, text, .Success, .Update_Ready)
		}
		return
	}
	// One plain line, and the exe that runs is the one that ran before.
	u.stage = .Available
	why := u.reason if u.reason != "" else "the update did not complete"
	base.log_warn("update: v%d.%d.%d not installed: %s", v[0], v[1], v[2], why)
	notice_error(app, fmt.tprintf("Could not update: %s. Newtpad %s still works.", why, NEWTPAD_VERSION), .Update_Failed, UPDATE_PAGE_ACT)
}

// The Updates row in About: its description, its button's label ("": no
// button), and the command the button runs.
@(optimization_mode = "favor_size")
update_about :: proc(app: ^App) -> (note: string, label: string, cmd: Command_Id) {
	u := &app.update
	v := u.avail
	switch {
	case update_running(u) && u.job == .Apply:
		return fmt.tprintf("Downloading Newtpad %d.%d.%d…", v[0], v[1], v[2]), "Update", .None
	case update_running(u) && u.job == .Install:
		return "Installing Newtpad…", "Check for updates", .None
	case update_running(u):
		return "Checking…", "Check for updates", .None
	case u.stage == .Ready:
		text, can := update_ready_text(app)
		return text, "Restart now" if can else "", .Update_Restart if can else .None
	case u.stage == .Available:
		// The button names the version, so other terms get the two lines to themselves.
		note = update_terms_text(app, v, u.avail_date)
		return note if note != "" else update_offer_text(app), fmt.tprintf("Update to %d.%d.%d", v[0], v[1], v[2]), .Update_Install
	case app.sheet.update_len > 0:
		return string(app.sheet.update_note[:app.sheet.update_len]), "Check for updates", .Check_For_Updates
	}
	return "Newtpad asks GitHub if there is a newer version.", "Check for updates", .Check_For_Updates
}

// --- the daily check: at a start, or when the window becomes active -----------------

UPDATE_AUTO_SECONDS :: 24 * 60 * 60

// Is the daily check due? `now` and `last` are Unix seconds; `last` <= 0 is
// "never". A `last` in the future (the clock went back) counts as due, or a
// clock set a year ahead once would stop every check for a year.
update_auto_due :: proc(enabled: bool, now, last: i64) -> bool {
	if !enabled {return false}
	if last <= 0 || last > now {return true}
	return now - last >= UPDATE_AUTO_SECONDS
}

// What the updater and the install offer remember between starts:
// update-state.txt beside settings.txt. Not settings: nothing here is a choice
// on the sheet, except that "Don't ask again" is one the notice made.
Update_Persist :: struct {
	last_check:       i64, // Unix seconds a daily check last began; 0 = never
	install_declined: bool,
}

@(private = "file")
@(optimization_mode = "favor_size")
update_state_path :: proc() -> (string, bool) {
	dir, ok := session_root()
	if !ok {return "", false}
	return fmt.tprintf("%s%cupdate-state.txt", dir, '\\'), true
}

@(optimization_mode = "favor_size")
update_state_load :: proc() -> (p: Update_Persist) {
	path, ok := update_state_path()
	if !ok {return}
	data, rok := plat.file_read_all(path, context.temp_allocator)
	if !rok {return}
	for line in strings.split_lines(string(data), context.temp_allocator) {
		parts := strings.fields(line, context.temp_allocator)
		if len(parts) != 2 {continue}
		switch parts[0] {
		case "last_check":
			if n, nok := strconv.parse_i64(parts[1]); nok {p.last_check = n}
		case "install_declined":
			p.install_declined = parts[1] == "1"
		}
	}
	return
}

@(optimization_mode = "favor_size")
update_state_save :: proc(p: Update_Persist) -> bool {
	path, ok := update_state_path()
	if !ok {return false}
	body := fmt.tprintf("newtpad-update-state 1\nlast_check %d\ninstall_declined %d\n", p.last_check, 1 if p.install_declined else 0)
	return plat.file_write_atomic(path, transmute([]u8)body)
}

// At start, the primary, after the window exists: one quiet check when due.
// Never in a test build: a debug exe started by a harness must not
// reach the network. The decision is update_auto_due, which updatetest drives.
update_start_auto :: proc(app: ^App) {
	when NEWTPAD_TESTS {return}
	update_start_work(app, update_now())
}

when NEWTPAD_TESTS {
	g_update_test_now: i64 // Unix seconds; zero: the real clock
}

@(private = "file")
update_now :: proc() -> i64 {
	when NEWTPAD_TESTS {if g_update_test_now != 0 {return g_update_test_now}}
	return time.to_unix_seconds(time.now())
}

// The work of a start, with the clock as an argument (a test calls this one).
update_start_work :: proc(app: ^App, now: i64) {
	p := update_state_load()
	app.update.auto = true
	app.update.last_check = p.last_check
	due := update_auto_due(app.settings.update_auto, now, p.last_check)
	// An in-app update replaced this exe: Windows still shows the old version.
	stale := false
	if ip, ok := install_paths(); ok {stale = install_entry_stale(ip, update_target())}
	if !due && !stale {return}
	if due {
		// Written when the check STARTS: a machine with no network checks once a
		// day, not at every start.
		update_check_began(app, &p, now)
	}
	update_spawn(app, .Check if due else .Register, true, stale)
}

@(private = "file")
update_check_began :: proc(app: ^App, p: ^Update_Persist, now: i64) {
	p.last_check = now
	app.update.last_check = now
	update_state_save(p^)
}

// The window became active. A window can stay open for weeks, and the check at
// its start is then the only one it ever made; so it asks again, by the same
// once-a-day rule, when the user comes back to it. The time in memory answers
// almost every turn; the file is read only when that says a day has passed,
// because another window may have checked since. An update that is downloading,
// or in place and waiting for a restart, needs no check: the next start does one.
update_on_active :: proc(app: ^App, now: i64) {
	u := &app.update
	if !u.auto || !update_auto_due(app.settings.update_auto, now, u.last_check) {return}
	// u.th, not update_running: a worker that has finished holds an answer this
	// frame still has to show.
	if u.stage == .Downloading || u.stage == .Ready || u.th != nil {return}
	p := update_state_load()
	u.last_check = p.last_check
	if !update_auto_due(app.settings.update_auto, now, p.last_check) {return}
	update_check_began(app, &p, now)
	update_start(app, true)
}
