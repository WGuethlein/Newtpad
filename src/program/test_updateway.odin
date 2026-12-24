#+build-project-name !product
// Layer: program -- `newtpad updatewaytest`: the way through an update as a user
// meets it. A failed update names the next step; the folder and the signature are
// tested before the exe is downloaded; a version with other terms says so first;
// and a window that stays open asks again after a day.
//
// Everything runs through the App: the check's answer is g_update_api_fake's, each
// download goes through the real http_fetch with one hop answered from memory
// (test_update_apply.odin's table), the registry is in memory, and the exe is a
// file in the scratch store. No request leaves the PC.
package main

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	uw_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	// One installed copy, one published release and one App, for one case.
	Uw_Env :: struct {
		app:      App,
		dir:      string,
		target:   string,
		old, neu: []u8,
		sig:      []u8,
		next:     [3]int,
		body:     string,
		reg:      plat.Reg_Fake,
	}

	@(private = "file")
	g_uw_seq: int

	// `next` is the version GitHub offers, signed 2026-12-13 (ua_sign's day).
	@(private = "file")
	uw_begin :: proc(next: [3]int) -> ^Uw_Env {
		g_uw_seq += 1
		e := new(Uw_Env)
		e.dir = fmt.aprintf("%s\\uw-%d", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator), g_uw_seq)
		plat.dir_create(e.dir)
		e.target = fmt.aprintf("%s\\newtpad.exe", e.dir)
		e.old, e.neu = ua_exe_bytes(1), ua_exe_bytes(2, 5000)
		plat.file_write_atomic(e.target, e.old)
		e.next = next
		e.sig = ua_sign(UA_SEED, next, e.neu)
		ua_reset()
		ua_publish(next, e.sig, e.neu)
		g_update_api_fake = true
		e.body = uw_api(next)
		g_update_api_body = e.body
		g_update_test_target = e.target
		plat.g_reg_fake = &e.reg
		menu_init(&e.app.menu)
		app_new_scratch(&e.app)
		e.app.settings = settings_default()
		return e
	}

	@(private = "file")
	uw_end :: proc(e: ^Uw_Env) {
		app_destroy(&e.app)
		g_update_api_fake = false
		g_update_test_target = ""
		g_license_test_major_on = false
		g_license_test_keys_on = false
		plat.g_reg_fake = nil
		os.remove_all(e.dir)
	}

	// Heap: the worker reads it.
	@(private = "file")
	uw_api :: proc(v: [3]int) -> string {
		return strings.concatenate({"{", fmt.tprintf(`"tag_name":"v%d.%d.%d"`, v[0], v[1], v[2]), "}"})
	}

	@(private = "file")
	uw_quiet :: proc(app: ^App) {for app.notice != "" {notice_next(app)}}

	// The exe's own address was asked for (and not only the signature's).
	@(private = "file")
	uw_asked_exe :: proc() -> bool {return ua_asked_end("/exe") || ua_asked_end("newtpad.exe")}

	// The hop from memory and the test seed's key, for every case below.
	@(private = "file")
	uw_setup :: proc() -> (saved: plat.Http_Hop_Proc) {
		seed := UA_SEED
		g_update_test_key, _ = base.release_public_key(seed[:])
		g_update_test_key_on = true
		saved = plat.g_http_hop
		plat.g_http_hop = ua_hop
		return
	}

	@(private = "file")
	uw_page_button :: proc(app: ^App) -> bool {
		for k in 0 ..< app.notice_n_acts {
			a := app.notice_acts[k]
			if a.label == "Open download page" && a.url == UPDATE_RELEASES_URL && a.cmd == .None {return true}
		}
		return false
	}

	@(private = "file")
	uw_untouched :: proc(e: ^Uw_Env) -> bool {return ua_file_is(e.target, e.old) && ua_only_target(e.dir)}

	@(private = "file")
	uw_next :: proc() -> [3]int {
		v, _ := update_running_version()
		return {v[0], v[1] + 1, 0}
	}

	// --- a failed update names the next step ----------------------------------------

	@(private = "file")
	uw_failures :: proc(bad: ^int) {
		fmt.println("-- a failed update: what happened, and a button to the download page --")
		{
			// A folder that takes no new file: the answer comes before any download.
			e := uw_begin(uw_next())
			defer uw_end(e)
			missing := fmt.aprintf("%s\\no-such-folder\\newtpad.exe", e.dir)
			g_update_test_target = missing
			update_start(&e.app, true)
			ua_wait_worker(&e.app)
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, ua_asked() == 0, fmt.tprintf("a folder Newtpad cannot write to: nothing is downloaded first (%d requests)", ua_asked()))
			uw_chk(bad, e.app.notice_kind == .Error && strings.contains(e.app.notice, "cannot write to its own folder"), fmt.tprintf("and the notice says why: %q", e.app.notice))
			uw_chk(bad, uw_page_button(&e.app), "with a button to the download page")
			uw_chk(bad, e.app.update.stage == .Available, "About still offers the update")
			g_update_test_target = e.target
		}
		{
			// A release signed by another key: refused on its signature file alone.
			e := uw_begin(uw_next())
			defer uw_end(e)
			other := ua_sign(UA_OTHER_SEED, e.next, e.neu)
			ua_reset()
			ua_publish(e.next, other, e.neu)
			update_start(&e.app, true)
			ua_wait_worker(&e.app)
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.notice_kind == .Error && strings.contains(e.app.notice, "not signed by Newtpad") && uw_untouched(e), fmt.tprintf("a release signed by another key: refused, the exe untouched (%q)", e.app.notice))
			uw_chk(bad, !uw_asked_exe() && ua_asked() == 2, fmt.tprintf("on the signature file alone: the exe is not downloaded (%d requests)", ua_asked()))
			uw_chk(bad, uw_page_button(&e.app), "with a button to the download page")
		}
		// The two ends of a swap that could not be undone, and a cut download.
		Row :: struct {
			why:      string,
			replaced: plat.Replace_Result,
			reason:   string,
		}
		for r in ([]Row{{"nothing at the target", .No_Exe, "the old version could not be put back"}, {"the new exe unchecked", .Kept_New, "the new version could not be checked after the copy, and the old one could not be put back"}, {"the download was cut", .Ok, "the download timed out"}}) {
			e := uw_begin(uw_next())
			defer uw_end(e)
			u := &e.app.update
			u.avail, u.stage = e.next, .Downloading
			uw_finished(&e.app, .Apply)
			u.target = strings.clone(e.target)
			u.expected, u.applied, u.replaced, u.reason = e.next, false, r.replaced, r.reason
			update_poll(&e.app, nil)
			uw_chk(bad, e.app.notice_kind == .Error && strings.contains(e.app.notice, r.reason) && uw_page_button(&e.app), fmt.tprintf("%s: the button is there (%q)", r.why, e.app.notice))
			uw_chk(bad, !strings.contains(e.app.notice, "Copy  to") && !strings.contains(e.app.notice, " at ."), "and no path is missing from the sentence")
		}
		for name in ([]string{"newtpad.exe.previous", fmt.tprintf("newtpad.exe.old-%d", plat.process_id())}) {
			// Nothing is at the target, and the old exe is there under another name.
			// What the user is told to do must be right also when another copy of
			// Newtpad has put the new version there meanwhile: a rename that the new
			// file stops, and only if there is none. Never a copy over it.
			e := uw_begin(uw_next())
			defer uw_end(e)
			plat.file_write_atomic(fmt.tprintf("%s\\%s", e.dir, name), e.old)
			plat.file_delete(e.target)
			u := &e.app.update
			u.avail, u.stage = e.next, .Downloading
			uw_finished(&e.app, .Apply)
			u.target = strings.clone(e.target)
			u.expected, u.applied, u.replaced, u.reason = e.next, false, .No_Exe, "the old version could not be put back"
			update_poll(&e.app, nil)
			want := fmt.tprintf("Could not update: the old version could not be put back. Before you close Newtpad, open %s. If there is no newtpad.exe in it, rename %s to newtpad.exe.", e.dir, name)
			uw_chk(bad, e.app.notice == want, fmt.tprintf("the old exe is kept as %s: %q", name, e.app.notice))
		}
		{
			// A check by hand that cannot reach GitHub.
			e := uw_begin(uw_next())
			defer uw_end(e)
			uw_finished(&e.app, .Check)
			e.app.update.status, e.app.update.reason = .Failed, "could not reach GitHub"
			update_poll(&e.app, nil)
			uw_chk(bad, e.app.notice == "Could not check for updates." && uw_page_button(&e.app), fmt.tprintf("a check by hand that failed: the button too (%q)", e.app.notice))
			uw_finished(&e.app, .Check)
			uw_quiet(&e.app)
			e.app.update.status, e.app.update.quiet = .Failed, true
			update_poll(&e.app, nil)
			uw_chk(bad, e.app.notice == "", "the daily check that failed says nothing")
		}
	}

	// A click on Update, or on Check for updates, while the worker works.
	@(private = "file")
	uw_busy :: proc(bad: ^int) {
		fmt.println("-- a click while Newtpad is busy says what it is busy with --")
		for r in ([]struct {
				job:           Update_Job,
				stage:         Update_Stage,
				update, check: string,
			} {
				{.Apply, .Downloading, "Newtpad is already downloading the update.", "Newtpad is already downloading the update."},
				{.Check, .Idle, "Newtpad is still checking for updates. Try again in a moment.", "Already checking for updates..."},
				{.Check, .Available, "Newtpad is still checking for updates. Try again in a moment.", "Already checking for updates..."},
				{.Install, .Idle, "Newtpad is still installing itself. Try again in a moment.", "Newtpad is still installing itself. Try again in a moment."},
			}) {
			e := uw_begin(uw_next())
			defer uw_end(e)
			u := &e.app.update
			uw_finished(&e.app, r.job)
			intrinsics.atomic_store(&u.done, false) // still at work
			u.stage, u.avail = r.stage, e.next
			update_apply_start(&e.app)
			uw_chk(bad, e.app.notice == r.update, fmt.tprintf("Update, during %v (%v): %q", r.job, r.stage, e.app.notice))
			uw_quiet(&e.app)
			update_start(&e.app)
			uw_chk(bad, e.app.notice == r.check, fmt.tprintf("Check for updates, during %v: %q", r.job, e.app.notice))
			intrinsics.atomic_store(&u.done, true)
		}
	}

	// "Restart now" closes this window and starts newtpad.exe. In a torn-off window, while
	// the main one is open, that new process hands over to the main window and ends: this
	// window would go, its unsaved text with it until every window is closed, and the old
	// version would stay.
	@(private = "file")
	uw_restart :: proc(bad: ^int) {
		fmt.println("-- Restart now, in the main window and in a torn-off one --")
		plat.instance_test_mutex = fmt.tprintf("Local\\NewtpadRestartTest-%d", plat.process_id())
		defer plat.instance_test_mutex = ""
		for who in ([]enum {Main, Torn_Off, Torn_Off_Alone}{.Main, .Torn_Off, .Torn_Off_Alone}) {
			e := uw_begin(uw_next())
			defer uw_end(e)
			other: rawptr
			#partial switch who {
			case .Main:
				plat.instance_claim()
			case .Torn_Off:
				other = plat.instance_other_for_test()
			}
			may := who != .Torn_Off
			update_start(&e.app, true)
			ua_wait_worker(&e.app)
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			uw_quiet(&e.app)
			ua_wait_worker(&e.app)
			v := fmt.tprintf("Newtpad %d.%d.%d is installed. ", e.next[0], e.next[1], e.next[2])
			want := strings.concatenate({v, "Restart to use it." if may else "Close every Newtpad window and start Newtpad again to use it."}, context.temp_allocator)
			offered := false
			for i in 0 ..< e.app.notice_n_acts {if e.app.notice_acts[i].cmd == .Update_Restart {offered = true}}
			uw_chk(bad, e.app.update.stage == .Ready && e.app.notice == want && offered == may, fmt.tprintf("%v: %q, Restart now offered: %v", who, e.app.notice, offered))
			note, label, cmd := update_about(&e.app)
			uw_chk(bad, note == want && (cmd == .Update_Restart) == may && (label == "Restart now") == may && (label != "") == may, fmt.tprintf("%v: About says %q, its button %q", who, note, label))
			sheet_open(&e.app, false)
			sheet_section_set(&e.app, .About)
			m: Sheet_Model
			sheet_model(&e.app, &m)
			at, _ := sheet_find(&m, .Check_Updates)
			uw_chk(bad, (at >= 0) == may, fmt.tprintf("%v: the Updates row has a button: %v", who, at >= 0))
			sheet_close(&e.app)
			uw_quiet(&e.app)
			// The palette can always ask for it.
			update_restart(&e.app, nil)
			armed := plat.exit_restart_command_for_test() != ""
			plat.exit_restart_disarm()
			uw_chk(bad, armed == may && (may || e.app.notice == want), fmt.tprintf("%v: Restart from the palette: it goes on %v (%q)", who, armed, e.app.notice))
			plat.handle_close_for_test(other)
			plat.instance_release_for_test()
		}
		// Restore session is off, and the last copy of a file is in a tab: the file is gone,
		// the text was not edited. A restart would lose it.
		e := uw_begin(uw_next())
		defer uw_end(e)
		e.app.settings.restore_session = false
		e.app.update.stage = .Ready
		d := new(Document)
		doc_from_content_into(d, transmute([]u8)strings.clone("the last copy\n"), "C:\\gone\\last.txt", .UTF8)
		d.modified, d.disk_gone, d.saved_len = false, true, d.pt.length
		app_activate(&e.app, app_add(&e.app, d))
		update_restart(&e.app, nil)
		armed := plat.exit_restart_command_for_test() != ""
		plat.exit_restart_disarm()
		uw_chk(bad, doc_unsaved(d) && !armed && strings.has_prefix(e.app.notice, "Save your changes first."), fmt.tprintf("Restore session off, the last copy of a deleted file: no restart (%q)", e.app.notice))
	}

	// The window closes during the download: the worker stops before its next step.
	@(private = "file")
	uw_cancel :: proc(bad: ^int) {
		fmt.println("-- a cancel stops before the next step --")
		@(static) at: string
		@(static) cancel: bool
		for step in ([]string{"/sig", "/exe"}) {
			e := uw_begin(uw_next())
			defer uw_end(e)
			at, cancel = step, false
			keep := plat.g_http_hop
			plat.g_http_hop = proc(r: plat.Http_Request, allocator: runtime.Allocator) -> plat.Http_Hop {
				h := ua_hop(r, allocator)
				asked := r.path
				if strings.has_suffix(asked, at) {intrinsics.atomic_store(&cancel, true)} // as the last byte arrives
				return h
			}
			ok, why, _ := update_apply_run(e.target, e.next, &cancel)
			plat.g_http_hop = keep
			uw_chk(bad, !ok && why == "the update was canceled" && uw_untouched(e), fmt.tprintf("canceled as %s arrives: stopped, the exe untouched (%v, %q)", step, ok, why))
			if step == "/sig" {uw_chk(bad, !uw_asked_exe(), "and the exe is not asked for")}
		}
	}

	// A worker that has finished, so update_poll takes the fields as they are set.
	@(private = "file")
	uw_finished :: proc(app: ^App, job: Update_Job) {
		app.update.th = thread.create_and_start(proc() {})
		for !thread.is_done(app.update.th) {time.sleep(time.Millisecond)}
		app.update.job = job
		app.update.quiet = false
		intrinsics.atomic_store(&app.update.done, true)
	}

	// --- a version with other terms ---------------------------------------------------

	@(private = "file")
	UW_PAID :: "Versions from 1.0 are paid"
	@(private = "file")
	UW_NEWER :: "Your license covers versions released until"

	// The offer for `next`, as the notice and as About say it.
	@(private = "file")
	uw_offer :: proc(e: ^Uw_Env) -> (notice, about: string) {
		uw_quiet(&e.app)
		update_start(&e.app, true)
		ua_wait_worker(&e.app)
		notice = strings.clone(e.app.notice, context.temp_allocator)
		about, _, _ = update_about(&e.app)
		return
	}

	@(private = "file")
	uw_key :: proc(app: ^App, until: [3]int) {
		app.license.have = true
		app.license.lic.until = until
	}

	@(private = "file")
	uw_terms :: proc(bad: ^int) {
		fmt.println("-- other terms are said before the download, and never refused --")
		{
			// 0.x to 0.x: nothing about money.
			e := uw_begin(uw_next())
			defer uw_end(e)
			n, a := uw_offer(e)
			want := fmt.tprintf("Newtpad %d.%d.%d is available. You are running %s.", e.next[0], e.next[1], e.next[2], NEWTPAD_VERSION)
			uw_chk(bad, n == want && a == want, fmt.tprintf("0.x to 0.x: the plain offer (%q)", n))
		}
		for next in ([][3]int{{1, 0, 0}, {1, 2, 0}, {2, 0, 0}}) {
			// 0.x to a paid version: in the notice and in About, before any click.
			e := uw_begin(next)
			defer uw_end(e)
			n, a := uw_offer(e)
			uw_chk(bad, strings.contains(n, UW_PAID) && strings.contains(a, UW_PAID) && e.app.notice_acts[0].cmd == .Update_Install, fmt.tprintf("0.x to %d.%d.%d: the offer says it (%q)", next[0], next[1], next[2], n))
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready && ua_file_is(e.target, e.neu), fmt.tprintf("and one click installs it (stage %v, %q)", e.app.update.stage, e.app.notice))
		}
		{
			// A 0.x user whose key ended: 0.x sells nothing, so nothing is said.
			e := uw_begin(uw_next())
			defer uw_end(e)
			uw_key(&e.app, {2026, 1, 1})
			uw_offer(e)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready, fmt.tprintf("0.x to 0.x with a key that ended: installs, no question (%v)", e.app.update.stage))
		}
		{
			// 0.x to 1.0 with a key: only what the key does not cover is news.
			e := uw_begin({1, 0, 0})
			defer uw_end(e)
			uw_key(&e.app, {2026, 12, 12})
			n, _ := uw_offer(e)
			uw_chk(bad, !strings.contains(n, UW_PAID), fmt.tprintf("0.x to 1.0 with a key: the offer does not ask for a purchase (%q)", n))
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, strings.contains(e.app.notice, UW_NEWER) && uw_untouched(e), fmt.tprintf("and a key that does not cover it is named at the click (%q)", e.app.notice))
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready, "and the next click installs it")
		}
		g_license_test_major = 1
		{
			// 1.x, no key: the reminder is the same before and after.
			e := uw_begin({4, 2, 0})
			defer uw_end(e)
			g_license_test_major_on = true
			n, _ := uw_offer(e)
			uw_chk(bad, !strings.contains(n, UW_PAID) && !strings.contains(n, UW_NEWER), fmt.tprintf("1.x with no key: the plain offer (%q)", n))
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready, "and it installs")
		}
		for until in ([][3]int{{2026, 12, 13}, {2029, 12, 20}}) {
			// The key covers the release (signed 2026-12-13), to the day.
			e := uw_begin({4, 2, 0})
			defer uw_end(e)
			g_license_test_major_on = true
			uw_key(&e.app, until)
			uw_offer(e)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready, fmt.tprintf("a key until %04d-%02d-%02d, a release of 2026-12-13: installs, no question (%v)", until[0], until[1], until[2], e.app.update.stage))
		}
		{
			// The key ended the day before the release.
			e := uw_begin({4, 2, 0})
			defer uw_end(e)
			g_license_test_major_on = true
			uw_key(&e.app, {2026, 12, 12})
			uw_offer(e)
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, strings.contains(e.app.notice, UW_NEWER) && strings.contains(e.app.notice, "2026-12-12") && e.app.notice_kind == .Info, fmt.tprintf("a key until 2026-12-12: the click says so first (%q)", e.app.notice))
			uw_chk(bad, uw_untouched(e) && ua_asked() == 2 && !uw_asked_exe(), fmt.tprintf("the exe is not downloaded yet, the old one untouched (%d requests)", ua_asked()))
			uw_chk(bad, e.app.notice_n_acts == 2 && e.app.notice_acts[0].cmd == .Update_Install && e.app.notice_acts[1].label == "Not now", "its actions: Update and Not now")
			a, _, cmd := update_about(&e.app)
			uw_chk(bad, strings.contains(a, UW_NEWER) && cmd == .Update_Install, fmt.tprintf("About says it too, and still offers the update (%q)", a))
			// The next day's check, before any click.
			n, _ := uw_offer(e)
			uw_chk(bad, strings.contains(n, UW_NEWER), fmt.tprintf("the next offer of this version says it at once (%q)", n))
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.stage == .Ready && ua_file_is(e.target, e.neu), fmt.tprintf("the second click installs it: never refused because of a license (%v, %q)", e.app.update.stage, e.app.notice))
		}
		{
			// Told about one release, and then GitHub has another one: what the user was
			// told, and the date, were about the first.
			e := uw_begin({4, 2, 0})
			defer uw_end(e)
			g_license_test_major_on = true
			uw_key(&e.app, {2026, 12, 12})
			uw_offer(e)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, e.app.update.avail_date == {2026, 12, 13}, fmt.tprintf("4.2.0 was told about, with its date (%v)", e.app.update.avail_date))
			next := [3]int{4, 3, 0}
			sig := ua_sign(UA_SEED, next, e.neu)
			defer delete(sig)
			ua_reset()
			ua_publish(next, sig, e.neu)
			g_update_api_body = uw_api(next)
			n, _ := uw_offer(e)
			uw_chk(bad, e.app.update.avail == next && e.app.update.avail_date == {} && !strings.contains(n, UW_NEWER), fmt.tprintf("4.3.0 is offered with no date yet (%v, %q)", e.app.update.avail_date, n))
			uw_quiet(&e.app)
			update_apply_start(&e.app)
			ua_wait_worker(&e.app)
			uw_chk(bad, strings.contains(e.app.notice, UW_NEWER) && uw_untouched(e) && !uw_asked_exe(), fmt.tprintf("its first click says it again, and downloads nothing (%q)", e.app.notice))
			g_update_api_body = e.body
		}
	}

	// --- a window that stays open -------------------------------------------------------

	@(private = "file")
	uw_activate :: proc(app: ^App, w: ^plat.Window) -> (checked: bool) {
		w.active = false
		update_poll(app, w)
		w.active = true
		update_poll(app, w)
		checked = app.update.th != nil
		ua_wait_worker(app)
		return
	}

	@(private = "file")
	uw_activation :: proc(bad: ^int) {
		fmt.println("-- the daily check, also in a window that stays open --")
		DAY :: i64(UPDATE_AUTO_SECONDS)
		T0 :: i64(1_800_000_000)
		e := uw_begin(uw_next())
		defer uw_end(e)
		defer g_update_test_now = 0
		app := &e.app
		w := new(plat.Window)
		defer free(w)
		w.active = true
		g_update_test_now = T0
		update_start_work(app, T0)
		uw_chk(bad, app.update.th != nil, "the start checks")
		ua_wait_worker(app)
		uw_chk(bad, !uw_activate(app, w), "back to the window a moment later: no check")
		g_update_test_now = T0 + DAY - 1
		uw_chk(bad, !uw_activate(app, w), "one second short of 24 hours: no check")
		g_update_test_now = T0 + DAY
		// Time alone does nothing: the window has been active all along.
		for _ in 0 ..< 5 {update_poll(app, w)}
		uw_chk(bad, app.update.th == nil, "24 hours have passed and the window stays active: no check (nothing runs on a timer)")
		uw_quiet(app)
		uw_chk(bad, uw_activate(app, w), "the window becomes active after 24 hours: a check")
		uw_chk(bad, app.notice_id == .Update_Available, fmt.tprintf("quiet, and its answer is the ordinary offer (%q)", app.notice))
		uw_chk(bad, update_state_load().last_check == T0 + DAY, "the time is on disk, so another start does not ask again")
		uw_chk(bad, !uw_activate(app, w), "and again a moment later: no check")
		// Another window checked in the meantime: the file says so.
		g_update_test_now = T0 + 2 * DAY + 10
		update_state_save({last_check = T0 + 2 * DAY})
		uw_chk(bad, !uw_activate(app, w), "another window checked 10 seconds ago: no check")
		// Off.
		g_update_test_now = T0 + 4 * DAY
		app.settings.update_auto = false
		uw_chk(bad, !uw_activate(app, w), "the setting off: no check, however long")
		app.settings.update_auto = true
		// An update already in place waits for a restart; the new start checks.
		app.update.stage = .Ready
		uw_chk(bad, !uw_activate(app, w), "an update waits for a restart: no check")
		app.update.stage = .Idle
		uw_chk(bad, uw_activate(app, w), "the setting on again: a check")
		// A window that never ran the start's work (a torn-off one) stays out of it.
		e2 := uw_begin(uw_next())
		defer uw_end(e2)
		g_update_test_now = T0 + 9 * DAY
		uw_chk(bad, !uw_activate(&e2.app, w), "a torn-off window, whose start does not check: no check")
	}

	// --- the names beside the exe ---------------------------------------------------------

	@(private = "file")
	uw_names :: proc(bad: ^int) {
		fmt.println("-- the files beside the exe: a name per copy, and a cleanup that knows them --")
		e := uw_begin(uw_next())
		defer uw_end(e)
		LIVE :: 4 // the System process: always there, never ours
		DEAD :: 4294967292 // no process has this number
		put :: proc(e: ^Uw_Env, name: string) {plat.file_write_atomic(fmt.tprintf("%s\\%s", e.dir, name), transmute([]u8)string("theirs"))}
		has :: proc(e: ^Uw_Env, name: string) -> bool {
			b, ok := plat.file_read_all(fmt.tprintf("%s\\%s", e.dir, name), context.temp_allocator)
			return ok && string(b) == "theirs"
		}
		staged := plat.exe_staged_name(e.target)
		uw_chk(bad, strings.has_suffix(staged, fmt.tprintf(".new-%d", plat.process_id())), fmt.tprintf("the staged file carries this process's number (%q)", staged[len(e.dir) + 1:]))
		// Another copy is writing its own staged file, and one from an older version
		// writes the old shared name: our swap touches neither.
		live := fmt.tprintf("newtpad.exe.new-%d", LIVE)
		put(e, live)
		put(e, "newtpad.exe.new")
		got := plat.exe_replace(e.target, e.neu)
		uw_chk(bad, got == .Ok && ua_file_is(e.target, e.neu) && has(e, live) && has(e, "newtpad.exe.new"), fmt.tprintf("two copies at the same moment: each writes its own file (%v)", got))
		// The next start's cleanup.
		gone := []string{"newtpad.exe.new", "newtpad.exe.bad", fmt.tprintf("newtpad.exe.new-%d", u32(DEAD)), fmt.tprintf("newtpad.exe.bad-%d", u32(DEAD)), fmt.tprintf("newtpad.exe.old-%d", u32(DEAD)), fmt.tprintf("newtpad.exe.new-%d.newtpad~", u32(DEAD))}
		stay := []string{live, "newtpad.exe.previous", "newtpad.exe.config", "newtpad.exe.newer", "newtpad.exe.new-notes", "newtpad.exe.old-", "newtpad.exe.old-12x", "other.exe.new", "newtpad.txt"}
		for n in gone {put(e, n)}
		for n in stay {put(e, n)}
		update_cleanup()
		for n in gone {uw_chk(bad, !has(e, n), fmt.tprintf("%s: removed", n))}
		for n in stay {uw_chk(bad, has(e, n), fmt.tprintf("%s: left alone", n))}
		uw_chk(bad, ua_file_is(e.target, e.neu), "and the exe itself")
	}

	// --- the texts, laid out ------------------------------------------------------------

	// An offscreen window, for measuring a text where the user reads it.
	Fit_Gpu :: struct {
		h:  Headless_Gpu,
		a:  App,
		rc: Render_Ctx,
	}

	fit_begin :: proc(g: ^Fit_Gpu, W, H: i32, dpi: u32) -> bool {
		if !headless_gpu_init(&g.h, W, H, "textfit") {return false}
		g.h.window.dpi = dpi
		menu_init(&g.a.menu)
		g.a.settings = settings_default()
		g_theme = theme_resolve("Dark")
		app_new_scratch(&g.a)
		g.rc = Render_Ctx{&g.h.gfx, &g.h.text, &g.h.quads, &g.a, &g.h.window, 0, 0, 0, true}
		active_render_ctx = &g.rc
		BASE_PX = f32(clamp(g.a.settings.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX))
		metrics_recompute(&g.rc)
		return true
	}

	fit_end :: proc(g: ^Fit_Gpu) {
		active_render_ctx = nil
		app_destroy(&g.a)
		headless_gpu_destroy(&g.h)
	}

	// Is the notice that shows now drawn whole (not ended with an ellipsis)?
	fit_notice :: proc(g: ^Fit_Gpu, W, H: f32) -> bool {
		L := notice_layout_for(&g.a, &g.h.text, W, H)
		return L.shown && !L.cut
	}

	// Is the About row with this label drawn whole?
	fit_about :: proc(g: ^Fit_Gpu, label: string, W, H: f32) -> (whole: bool, desc: string) {
		sheet_open(&g.a, false)
		sheet_section_set(&g.a, .About)
		L, m := sheet_layout_for(&g.a, &g.h.text, W, H)
		for r in 0 ..< m.n {
			if m.rows[r].label == label {whole, desc = !L.rows[r].cut, m.rows[r].desc}
		}
		sheet_close(&g.a)
		return
	}

	FIT_SIZES := [][3]i32{{1280, 720, 96}, {1600, 900, 120}, {2560, 1440, 192}, {960, 600, 96}}

	@(private = "file")
	uw_fit :: proc(bad: ^int) {
		fmt.println("-- the sentences are shown whole, in the notice and in About --")
		for s in FIT_SIZES {
			g := new(Fit_Gpu)
			defer free(g)
			if !fit_begin(g, s[0], s[1], u32(s[2])) {uw_chk(bad, false, "an offscreen device");return}
			defer fit_end(g)
			W, H := f32(s[0]), f32(s[1])
			at := fmt.tprintf("%dx%d @%d%%", s[0], s[1], s[2] * 100 / 96)
			u := &g.a.update
			u.stage = .Available
			offer :: proc(g: ^Fit_Gpu, v: [3]int) {
				// The product's own words, through the product's own poll.
				uw_quiet(&g.a)
				uw_finished(&g.a, .Check)
				g.a.update.status = .Newer
				g.a.update.tag_len = len(fmt.bprintf(g.a.update.tag[:], "v%d.%d.%d", v[0], v[1], v[2]))
				update_poll(&g.a, nil)
			}
			offer(g, {1, 10, 0})
			w, d := fit_about(g, "Check once a day", W, H)
			uw_chk(bad, w && d != "", fmt.tprintf("%s: About, the daily check (%q)", at, d))
			w, d = fit_about(g, "Updates", W, H)
			uw_chk(bad, fit_notice(g, W, H) && strings.contains(g.a.notice, UW_PAID), fmt.tprintf("%s: the notice, 0.x to a paid version", at))
			uw_chk(bad, w && strings.contains(d, UW_PAID), fmt.tprintf("%s: About, the same (%q)", at, d))
			uw_key(&g.a, {2026, 12, 12})
			u.avail_date = {2026, 12, 13}
			offer(g, {1, 10, 0})
			w, d = fit_about(g, "Updates", W, H)
			uw_chk(bad, fit_notice(g, W, H) && strings.contains(g.a.notice, UW_NEWER), fmt.tprintf("%s: the notice, a key that does not cover it", at))
			uw_chk(bad, w && strings.contains(d, UW_NEWER), fmt.tprintf("%s: About, the same (%q)", at, d))
			{
				// In place, in a torn-off window: the long sentence.
				plat.instance_test_mutex = fmt.tprintf("Local\\NewtpadRestartTest-%d", plat.process_id())
				other := plat.instance_other_for_test()
				uw_quiet(&g.a)
				uw_finished(&g.a, .Apply)
				u.stage, u.expected, u.applied, u.replaced, u.terms = .Downloading, {1, 10, 0}, true, .Ok, {}
				update_poll(&g.a, nil)
				w, d = fit_about(g, "Updates", W, H)
				uw_chk(bad, fit_notice(g, W, H) && w && strings.contains(d, "Close every Newtpad window"), fmt.tprintf("%s: the notice and About, an update in a torn-off window (%q)", at, d))
				plat.handle_close_for_test(other)
				plat.instance_test_mutex = ""
			}
			for why in ([]string{UPDATE_FOLDER_REFUSED, base.release_verdict_text(.Bad_Signature), "your network's proxy asks for a sign-in, which Newtpad cannot do", "GitHub or your network refused the download"}) {
				uw_quiet(&g.a)
				uw_finished(&g.a, .Apply)
				u.stage, u.expected, u.applied, u.replaced, u.reason = .Downloading, {1, 10, 0}, false, .Ok, why
				u.terms = {}
				update_poll(&g.a, nil)
				uw_chk(bad, fit_notice(g, W, H) && uw_page_button(&g.a), fmt.tprintf("%s: %q", at, g.a.notice))
			}
		}
	}

	// --- a kill, a gap, another copy -------------------------------------------------

	@(private = "file")
	UW_KILL :: "NEWTPAD_SWAP_KILL" // "<step> <1: only the two renames> <target>"
	@(private = "file")
	UW_OLD :: "the exe that was there\n"
	@(private = "file")
	UW_NEW :: "the new exe, which is longer\n"

	// The child of uw_kills: one swap, ended without a word at the step it was told.
	@(private = "file")
	uw_kill_child :: proc() {
		if len(os.args) > 2 && os.args[2] == "swap" { // uw_random_kills
			reg: plat.Reg_Fake
			plat.g_reg_fake = &reg
			t, _ := plat.env_read(UW_KILL)
			// Time for the scanner of uw_random_kills to take the new file first.
			plat.exe_replace_hook = proc(step: plat.Replace_Step, target, aside: string) {if step == .After_Stage {time.sleep(200 * time.Millisecond)}}
			os.exit(0 if plat.exe_replace(t, transmute([]u8)string(UW_NEW)) == .Ok else 4)
		}
		if len(os.args) > 2 && os.args[2] == "pair" { // uw_pair: its own version, 60 times
			reg: plat.Reg_Fake
			plat.g_reg_fake = &reg
			v, _ := plat.env_read(UW_KILL) // "<tag> <target>"
			mine := make([]u8, 200_000)
			for &b in mine {b = v[0]}
			bad := 0
			for i in 0 ..< 60 {
				mine[0] = u8(i)
				if plat.exe_replace(v[2:], mine) != .Ok {bad += 1}
			}
			os.exit(bad)
		}
		if len(os.args) <= 2 || os.args[2] != "kill" {return}
		@(static) at: plat.Replace_Step
		p := strings.split_n(os.get_env(UW_KILL, context.temp_allocator), " ", 3, context.temp_allocator)
		at = plat.Replace_Step(p[0][0] - '0')
		plat.exe_replace_renames_only = p[1] == "1"
		reg: plat.Reg_Fake
		plat.g_reg_fake = &reg // exe_replace refuses without one
		plat.exe_replace_hook = proc(step: plat.Replace_Step, target, aside: string) {
			if step == at {plat.process_kill_self_for_test()}
		}
		plat.exe_replace(p[2], transmute([]u8)string(UW_NEW))
		os.exit(3) // the step never came
	}

	@(private = "file")
	uw_text :: proc(path: string) -> string {
		b, ok := plat.file_read_all(path, context.temp_allocator)
		return string(b) if ok else "<none>"
	}

	// `dir` as the install folder, and nothing else of an install.
	@(private = "file")
	uw_install_at :: proc(dir: string) {
		g_install_test_on = dir != ""
		g_install_test_paths = {dir = dir}
	}

	@(private = "file")
	uw_at :: proc(dir, n: string) -> string {return fmt.tprintf("%s\\%s", dir, n)}

	// The power goes, or somebody ends Newtpad, at each step of a swap. In one step
	// there is always a whole newtpad.exe. With the two renames there is a moment
	// without one, and the next Newtpad that starts, from any folder, repairs the
	// install folder.
	@(private = "file")
	uw_kills :: proc(bad: ^int, scratch: string, self: []u8) {
		fmt.println("-- ended in the middle of a swap: there is a whole newtpad.exe --")
		other := uw_at(scratch, "elsewhere.exe")
		plat.file_write_atomic(other, transmute([]u8)string("a copy"))
		for renames in ([]bool{false, true}) {
			for step in plat.Replace_Step {
				way := "two renames" if renames else "one step"
				dir := fmt.tprintf("%s\\kill-%d-%d", scratch, 1 if renames else 0, int(step))
				plat.dir_create(dir)
				defer os.remove_all(dir)
				target := uw_at(dir, "newtpad.exe")
				old := self if renames else transmute([]u8)string(UW_OLD) // the repair takes a real one only
				plat.file_write_atomic(target, old)
				os.set_env(UW_KILL, fmt.tprintf("%d %d %s", int(step), 1 if renames else 0, target))
				code, exited := plat.process_wait_code_for_test(plat.process_start_for_test(plat.exe_path(), {"updatewaytest", "kill"}), 30_000)
				os.unset_env(UW_KILL)
				uw_chk(bad, exited && code == plat.PROCESS_KILLED_CODE, fmt.tprintf("%s, %v: the child was ended there (0x%x)", way, step, code))
				want := transmute([]u8)string(UW_NEW) if step == .Before_Readback else old
				gap := renames && step == .After_Aside
				uw_chk(bad, ua_file_is(target, want) != gap && ua_exists(target) != gap, fmt.tprintf("%s, %v: %s", way, step, "this is the moment without one" if gap else "newtpad.exe is there and whole"))
				// A Newtpad in some other folder starts.
				uw_install_at(dir)
				g_update_test_target = other
				update_cleanup()
				uw_chk(bad, ua_file_is(target, want), fmt.tprintf("%s, %v: after any start, newtpad.exe is there and whole", way, step))
				// And newtpad.exe itself, once: nothing is left over.
				g_update_test_target = target
				update_cleanup()
				uw_chk(bad, ua_only_target(dir), fmt.tprintf("%s, %v: and nothing else stays there after its own start", way, step))
				g_update_test_target = ""
				uw_install_at("")
			}
		}
		plat.file_delete(other)
	}

	// The install folder has no newtpad.exe: which file gets the name back. A name that
	// can be started is given only to a whole exe of Newtpad's, only there.
	@(private = "file")
	uw_repair :: proc(bad: ^int, scratch: string, self: []u8) {
		fmt.println("-- a folder with no newtpad.exe: what the repair takes --")
		notepad, nok := plat.file_read_all("C:\\Windows\\System32\\notepad.exe", context.temp_allocator)
		uw_chk(bad, nok, "(another program's exe to try it with)")
		older := if_exe_with_version({0, 1, 7})
		defer delete(older)
		Put :: struct {
			name: string,
			data: []u8,
			days: int, // how old
		}
		Case :: struct {
			why:  string,
			puts: []Put,
			away: bool, // not the install folder
			want: []u8, // nil: no newtpad.exe
		}
		for c, i in ([]Case {
				{"the exe a swap put aside", {{"newtpad.exe.old-12", self, 1}}, false, self},
				{"two of them: the newer one", {{"newtpad.exe.old-12", older, 9}, {"newtpad.exe.old-3", self, 2}, {"newtpad.exe.old-9", older, 5}}, false, self},
				{"the one that a failed roll back kept, before all others", {{"newtpad.exe.old-12", older, 0}, {"newtpad.exe.previous", self, 9}}, false, self},
				{"a text file with that name", {{"newtpad.exe.old-1", transmute([]u8)string("not a program"), 1}}, false, nil},
				{"a text file, and an older exe", {{"newtpad.exe.old-1", transmute([]u8)string("not a program"), 0}, {"newtpad.exe.old-2", self, 5}}, false, self},
				{"half of an exe", {{"newtpad.exe.old-1", self[:len(self) / 2], 1}}, false, nil},
				{"another program", {{"newtpad.exe.old-1", notepad, 1}}, false, nil},
				{"a new exe that never ran", {{"newtpad.exe.new-4294967292", self, 1}}, false, nil},
				{"names that are not exact", {{"newtpad.exe.old-", self, 1}, {"newtpad.exe.old-12x", self, 1}, {"newtpad.exe.old", self, 1}, {"other.exe.old-12", self, 1}}, false, nil},
				{"a folder that is not the install folder", {{"newtpad.exe.old-12", self, 1}}, true, nil},
			}) {
			dir := fmt.tprintf("%s\\repair-%d", scratch, i)
			plat.dir_create(dir)
			defer os.remove_all(dir)
			for p in c.puts {
				f := uw_at(dir, p.name)
				plat.file_write_atomic(f, p.data)
				t := time.time_add(time.now(), -time.Duration(p.days) * 24 * time.Hour)
				os.change_times(f, t, t)
			}
			uw_install_at(uw_at(scratch, "no-such-folder") if c.away else dir)
			g_update_test_target = uw_at(dir, "Newtpad (2).exe")
			update_cleanup()
			g_update_test_target = ""
			uw_install_at("")
			t := uw_at(dir, "newtpad.exe")
			got := ua_exists(t)
			names, _ := plat.dir_entries(dir, context.temp_allocator)
			uw_chk(bad, ua_file_is(t, c.want) if c.want != nil else (!got && len(names) == len(c.puts)), fmt.tprintf("%s: %s", c.why, "newtpad.exe again" if got else "left alone"))
		}
	}

	// --- a scanner --------------------------------------------------------------------

	@(private = "file")
	uw_watch_start :: proc(target: string) -> ^thread.Thread {
		g_uw_watch = {target = target}
		return thread.create_and_start(proc() {
			w := &g_uw_watch
			for !intrinsics.atomic_load(&w.stop) {
				e, _ := plat.path_exists(w.target)
				w.looks += 1
				if !e {w.gone += 1}
				free_all(context.temp_allocator)
			}
		})
	}

	@(private = "file")
	uw_watch_stop :: proc(t: ^thread.Thread) {
		intrinsics.atomic_store(&g_uw_watch.stop, true)
		thread.join(t)
		thread.destroy(t)
	}

	@(private = "file")
	g_uw_scan: struct {
		h:  rawptr,
		ms: int,
	}

	@(private = "file")
	uw_scan :: proc(path: string, ms: int) {
		g_uw_scan = {plat.file_hold_no_delete_for_test(path), ms}
		thread.create_and_start(proc() {
			h := g_uw_scan.h
			time.sleep(time.Duration(g_uw_scan.ms) * time.Millisecond)
			plat.handle_close_for_test(h)
		}, self_cleanup = true)
	}

	// Another program opens one of the files for a moment and does not let anybody
	// rename it. That may cost time, or the update; never the name newtpad.exe.
	@(private = "file")
	uw_scanner :: proc(bad: ^int, scratch: string) {
		fmt.println("-- a scanner holds a file of the swap --")
		for c, i in ([]struct {
				new_: bool,
				ms:   int,
				want: plat.Replace_Result,
			}{{true, 600, .Ok}, {true, 1500, .Ok}, {true, 6000, .Write_Failed}, {false, 600, .Ok}, {false, 1500, .Ok}, {false, 6000, .Aside_Failed}}) {
			dir := fmt.tprintf("%s\\scan-%d", scratch, i)
			plat.dir_create(dir)
			target := uw_at(dir, "newtpad.exe")
			plat.file_write_atomic(target, transmute([]u8)string(UW_OLD))
			t := uw_watch_start(target)
			@(static) ms: int
			ms = c.ms
			if c.new_ {
				plat.exe_replace_hook = proc(step: plat.Replace_Step, target, aside: string) {if step == .After_Stage {uw_scan(plat.exe_staged_name(target), ms)}}
			} else {
				uw_scan(target, ms)
			}
			before := plat.exe_replace_one_steps
			got := plat.exe_replace(target, transmute([]u8)string(UW_NEW))
			plat.exe_replace_hook = nil
			uw_watch_stop(t)
			what := "the new exe" if c.new_ else "newtpad.exe"
			uw_chk(bad, g_uw_scan.h != nil && got == c.want && uw_text(target) == (UW_NEW if c.want == .Ok else UW_OLD), fmt.tprintf("%s held for %d ms: %v (want %v)", what, c.ms, got, c.want))
			uw_chk(bad, g_uw_watch.gone == 0 && g_uw_watch.looks > 20, fmt.tprintf("%s held for %d ms: newtpad.exe was gone in %d of %d looks", what, c.ms, g_uw_watch.gone, g_uw_watch.looks))
			uw_chk(bad, plat.exe_replace_one_steps == before + (1 if c.want == .Ok else 0), fmt.tprintf("%s held for %d ms: %s", what, c.ms, "in one step, once it was free" if c.want == .Ok else "nothing was moved"))
			if c.want != .Ok {time.sleep(3500 * time.Millisecond)} // the hold ends
			plat.exe_cleanup_beside(target)
			uw_chk(bad, ua_only_target(dir), "and the next clean-up leaves nothing beside it")
			os.remove_all(dir)
		}
	}

	// Ended at any moment, while a scanner holds the new file for 2 s, as it does when
	// the first try of everything fails. Eight at a time.
	@(private = "file")
	uw_random_kills :: proc(bad: ^int, scratch: string) {
		fmt.println("-- ended at random moments, with a scanner on the new exe --")
		n := 16
		if v, s := plat.env_read("NEWTPAD_SWAP_LOOPS"); s == .Set {n, _ = strconv.parse_int(v)}
		Run :: struct {
			dir, target: string,
			h, hold:     rawptr,
			start:       time.Tick,
			until, kill: f64, // ms
			done:        bool,
		}
		at_old, at_new, gone, held, killed := 0, 0, 0, 0, 0
		for batch := 0; batch < n; batch += 8 {
			runs: [8]Run
			for &r, k in runs {
				r.dir = fmt.tprintf("%s\\rk-%d", scratch, k)
				plat.dir_create(r.dir)
				r.target = uw_at(r.dir, "newtpad.exe")
				plat.file_write_atomic(r.target, transmute([]u8)string(UW_OLD))
				os.set_env(UW_KILL, r.target)
				r.kill = 15_000 // until the new file is seen
				r.h = plat.process_start_for_test(plat.exe_path(), {"updatewaytest", "swap"})
				r.start = time.tick_now()
			}
			os.unset_env(UW_KILL)
			for left := len(runs); left > 0; {
				left = 0
				for &r in runs {
					if r.done {continue}
					left += 1
					ms := time.duration_milliseconds(time.tick_since(r.start))
					if r.hold == nil && r.until == 0 {
						fs, _ := plat.dir_files(r.dir, "newtpad.exe.new-*")
						for f in fs {
							if f.name[len(f.name) - 1] == '~' {continue} // still being written
							if r.hold = plat.file_hold_no_delete_for_test(uw_at(r.dir, f.name)); r.hold != nil {
								r.until = ms + 2000
								r.kill = ms + rand.float64() * 2600
								held += 1
							}
						}
					}
					if r.hold != nil && ms >= r.until {
						plat.handle_close_for_test(r.hold)
						r.hold = nil
					}
					if ms >= r.kill {
						if plat.process_running_for_test(r.h) {killed += 1}
						plat.process_wait_code_for_test(r.h, 0) // ends it
						plat.handle_close_for_test(r.hold)
						r.done = true
						switch uw_text(r.target) {
						case UW_OLD:
							at_old += 1
						case UW_NEW:
							at_new += 1
						case:
							gone += 1
						}
						os.remove_all(r.dir)
					}
				}
				time.sleep(time.Millisecond)
			}
		}
		uw_chk(bad, gone == 0 && at_old + at_new >= n && held > n / 2, fmt.tprintf("%d runs, %d ended in the middle, %d with the new exe held: the old exe %d, the new one %d, none or a broken one %d", at_old + at_new + gone, killed, held, at_old, at_new, gone))
	}

	// Two copies of Newtpad put two different versions in at the same moment, over and
	// over: each of them finds its own bytes when it looks.
	@(private = "file")
	uw_pair :: proc(bad: ^int, scratch: string) {
		fmt.println("-- two copies, two versions, at the same time --")
		dir := fmt.tprintf("%s\\pair", scratch)
		plat.dir_create(dir)
		defer os.remove_all(dir)
		target := uw_at(dir, "newtpad.exe")
		plat.file_write_atomic(target, transmute([]u8)string(UW_OLD))
		h: [2]rawptr
		for tag, i in ([]string{"a", "b"}) {
			os.set_env(UW_KILL, fmt.tprintf("%s %s", tag, target))
			h[i] = plat.process_start_for_test(plat.exe_path(), {"updatewaytest", "pair"})
		}
		os.unset_env(UW_KILL)
		failed: [2]u32
		for p, i in h {failed[i], _ = plat.process_wait_code_for_test(p, 60_000)}
		plat.exe_cleanup_beside(target)
		uw_chk(bad, failed == {0, 0} && len(uw_text(target)) == 200_000 && ua_only_target(dir), fmt.tprintf("120 swaps by two processes: %d and %d were not Ok", failed[0], failed[1]))
	}

	// The exe is marked read-only.
	@(private = "file")
	uw_readonly :: proc(bad: ^int, scratch: string) {
		fmt.println("-- an exe that is marked read-only --")
		dir := fmt.tprintf("%s\\ro", scratch)
		plat.dir_create(dir)
		defer os.remove_all(dir)
		target := uw_at(dir, "newtpad.exe")
		plat.file_write_atomic(target, transmute([]u8)string(UW_OLD))
		plat.file_readonly_for_test(target, true)
		before := plat.exe_replace_one_steps
		t0 := time.tick_now()
		got := plat.exe_replace(target, transmute([]u8)string(UW_NEW))
		ms := time.duration_milliseconds(time.tick_since(t0))
		uw_chk(bad, got == .Ok && uw_text(target) == UW_NEW && plat.exe_replace_one_steps == before + 1 && ms < 900, fmt.tprintf("the update goes in, in one step, at once (%v, %.0f ms)", got, ms))
		// What an older version left like that.
		left := uw_at(dir, "newtpad.exe.old-4294967292")
		plat.file_write_atomic(left, transmute([]u8)string("x"))
		plat.file_readonly_for_test(left, true)
		plat.exe_cleanup_beside(target)
		uw_chk(bad, ua_only_target(dir), "the next clean-up deletes the old exe, and a read-only one of an earlier update")
		// An update that fails changes nothing, the mark included.
		plat.file_readonly_for_test(target, true)
		plat.exe_replace_trip = .Readback_Failed
		got = plat.exe_replace(target, transmute([]u8)string("another\n"))
		plat.exe_replace_trip = .Ok
		uw_chk(bad, got == .Readback_Failed && uw_text(target) == UW_NEW && plat.file_is_readonly_for_test(target), fmt.tprintf("a failed update leaves it read-only, as it was (%v)", got))
		plat.file_readonly_for_test(target, false)
	}

	@(private = "file")
	g_uw_watch: struct {
		target:       string,
		stop:         bool,
		looks, gone: int,
	}

	// Somebody clicks the Start menu entry while the swap runs: is there a moment
	// without a newtpad.exe?
	@(private = "file")
	uw_gap :: proc(bad: ^int, scratch: string) {
		fmt.println("-- during a swap the exe never leaves its name --")
		dir := fmt.tprintf("%s\\gap", scratch)
		plat.dir_create(dir)
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		plat.file_write_atomic(target, transmute([]u8)string(UW_OLD))
		t := uw_watch_start(target)
		ok := 0
		for i in 0 ..< 60 {
			if plat.exe_replace(target, transmute([]u8)fmt.tprintf("exe number %d", i)) == .Ok {ok += 1}
		}
		uw_watch_stop(t)
		os.remove_all(dir)
		uw_chk(bad, ok == 60 && g_uw_watch.gone == 0 && g_uw_watch.looks > 20, fmt.tprintf("60 swaps (%d ok), %d looks: the exe was gone %d times", ok, g_uw_watch.looks, g_uw_watch.gone))
	}

	// Two copies of Newtpad update at the same moment (with the two renames, where
	// they can meet). The other one put the same new exe in place first.
	@(private = "file")
	uw_two_copies :: proc(bad: ^int, scratch: string) {
		fmt.println("-- another copy of Newtpad was faster --")
		plat.exe_replace_renames_only = true
		defer plat.exe_replace_renames_only = false
		for c in ([]struct {
				theirs, why: string,
				want:        plat.Replace_Result,
			}{{UW_NEW, "the same new version", .Ok}, {"yet another version\n", "another version", .Move_Failed}}) {
			dir := fmt.tprintf("%s\\two-%v", scratch, c.want)
			plat.dir_create(dir)
			target := fmt.tprintf("%s\\newtpad.exe", dir)
			plat.file_write_atomic(target, transmute([]u8)string(UW_OLD))
			@(static) theirs: string
			theirs = c.theirs
			plat.exe_replace_hook = proc(step: plat.Replace_Step, target, aside: string) {
				if step == .After_Aside {plat.file_write_atomic(target, transmute([]u8)theirs)}
			}
			got := plat.exe_replace(target, transmute([]u8)string(UW_NEW))
			plat.exe_replace_hook = nil
			uw_chk(bad, got == c.want && uw_text(target) == c.theirs, fmt.tprintf("it put in %s: %v (want %v), and its file stays (%q)", c.why, got, c.want, uw_text(target)))
			uw_chk(bad, !ua_exists(plat.exe_previous_name(target)), "nothing is kept as .previous: there is a good newtpad.exe")
			os.remove_all(dir)
		}
	}

	update_way_test :: proc() -> int {
		ua_hold_child()
		uw_kill_child()
		bad := update_apply_test_run() // the trust path's own cases, first
		saved := uw_setup()
		uw_failures(&bad)
		uw_restart(&bad)
		uw_busy(&bad)
		uw_cancel(&bad)
		uw_terms(&bad)
		uw_activation(&bad)
		uw_names(&bad)
		{
			// These work on plain files; the fake registry is what lets a swap run.
			scratch := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
			reg: plat.Reg_Fake
			plat.g_reg_fake = &reg
			self, _ := plat.file_read_all(plat.exe_path(), context.allocator)
			defer delete(self)
			uw_kills(&bad, scratch, self)
			uw_repair(&bad, scratch, self)
			uw_scanner(&bad, scratch)
			uw_random_kills(&bad, scratch)
			uw_pair(&bad, scratch)
			uw_readonly(&bad, scratch)
			uw_gap(&bad, scratch)
			uw_two_copies(&bad, scratch)
			plat.g_reg_fake = nil
		}
		uw_fit(&bad)
		plat.g_http_hop = saved
		g_update_test_key_on = false
		ua_reset()
		return bad
	}
}
