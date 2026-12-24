#+build-project-name !product
// Layer: program -- updateapplytest, the updater's trust path end to end.
//
// THE RULE: no traffic leaves this machine. The API's answer comes from
// g_update_api_fake; every download goes through the REAL plat.http_fetch policy
// with ONE HOP replaced (plat.g_http_hop) by a table that answers from memory,
// including GitHub's redirect to its asset host. The release is signed with a
// FIXED TEST SEED (never the release key) and checked against its public key
// through g_update_test_key. The "installed" exe is a file in a temp folder.
//
// The registry is in memory (platform/reg_fake.odin). updatewaytest runs these
// cases too. `newtpad updatewaytest hold` is the child the running-exe case
// starts from a copy of this exe: it sleeps, then exits.
package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ua_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	UA_SEED := [32]u8{7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1, 7, 1}
	UA_OTHER_SEED := [32]u8{3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3, 3}

	// --- the fake hop ------------------------------------------------------------

	@(private = "file")
	Ua_Route :: struct {
		host, path: string,
		location:   string, // a redirect (302)
		body:       []u8, // 200 with these bytes
		status:     int, // otherwise this status (404)
		huge:       bool, // a body larger than any cap: Too_Large, nothing allocated
	}

	@(private = "file")
	g_ua: struct {
		mu:     sync.Mutex,
		routes: [dynamic]Ua_Route,
		asked:  [dynamic]string, // "host path", heap
	}

	ua_hop :: proc(r: plat.Http_Request, allocator: runtime.Allocator) -> plat.Http_Hop {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		append(&g_ua.asked, strings.concatenate({r.host, " ", r.path}, runtime.heap_allocator()))
		h := plat.Http_Hop{res = .Network, peer_ok = true}
		for rt in g_ua.routes {
			if rt.host != r.host || rt.path != r.path {continue}
			switch {
			case rt.huge:
				h.status, h.res = 200, .Too_Large
			case rt.location != "":
				h.status, h.res, h.location = 302, .Bad_Status, strings.clone(rt.location, allocator)
			case rt.body != nil:
				if len(rt.body) > r.max_bytes {
					h.status, h.res = 200, .Too_Large
				} else {
					h.status, h.res = 200, .Ok
					h.body = make([]u8, len(rt.body), allocator)
					copy(h.body, rt.body)
				}
			case:
				h.status, h.res = rt.status, .Bad_Status
			}
			return h
		}
		return h
	}

	ua_reset :: proc() {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		for s in g_ua.asked {delete(s, runtime.heap_allocator())}
		clear(&g_ua.asked)
		clear(&g_ua.routes)
	}

	ua_asked :: proc() -> int {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		return len(g_ua.asked)
	}

	ua_asked_host :: proc(host: string) -> bool {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		for s in g_ua.asked {if strings.has_prefix(s, strings.concatenate({host, " "}, context.temp_allocator)) {return true}}
		return false
	}

	// Whether an address that ends like this was asked for.
	ua_asked_end :: proc(end: string) -> bool {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		for s in g_ua.asked {if strings.has_suffix(s, end) {return true}}
		return false
	}

	// Publish a release for version `v`: GitHub's two URLs redirect to the asset
	// host, which serves `sig` and `exe`.
	ua_publish :: proc(v: [3]int, sig, exe: []u8) {
		sync.mutex_lock(&g_ua.mu)
		defer sync.mutex_unlock(&g_ua.mu)
		tag := fmt.aprintf("v%d.%d.%d", v[0], v[1], v[2])
		gh := fmt.aprintf("/WGuethlein/Newtpad/releases/download/%s/", tag)
		asset := fmt.aprintf("/assets/%s/", tag)
		append(&g_ua.routes, Ua_Route{host = "github.com", path = strings.concatenate({gh, UPDATE_ASSET_SIG}), location = strings.concatenate({"https://objects.githubusercontent.com", asset, "sig"})})
		append(&g_ua.routes, Ua_Route{host = "github.com", path = strings.concatenate({gh, UPDATE_ASSET_EXE}), location = strings.concatenate({"https://objects.githubusercontent.com", asset, "exe"})})
		if sig != nil {append(&g_ua.routes, Ua_Route{host = "objects.githubusercontent.com", path = strings.concatenate({asset, "sig"}), body = sig})} else {append(&g_ua.routes, Ua_Route{host = "objects.githubusercontent.com", path = strings.concatenate({asset, "sig"}), status = 404})}
		if exe != nil {append(&g_ua.routes, Ua_Route{host = "objects.githubusercontent.com", path = strings.concatenate({asset, "exe"}), body = exe})} else {append(&g_ua.routes, Ua_Route{host = "objects.githubusercontent.com", path = strings.concatenate({asset, "exe"}), huge = true})}
	}

	// --- helpers -----------------------------------------------------------------

	ua_exe_bytes :: proc(tag: u8, n := 4096) -> []u8 {
		b := make([]u8, n)
		b[0], b[1] = 'M', 'Z'
		for i in 2 ..< n {b[i] = u8(i * 13) ~ tag}
		return b
	}

	ua_sign :: proc(seed: [32]u8, v: [3]int, exe: []u8) -> []u8 {
		s := seed
		f, _ := base.release_sign(s[:], v, {2026, 12, 13}, exe, context.allocator)
		return transmute([]u8)f
	}

	ua_file_is :: proc(path: string, want: []u8) -> bool {
		got, ok := plat.file_read_all(path, context.temp_allocator)
		return ok && len(got) == len(want) && string(got) == string(want)
	}

	ua_exists :: proc(path: string) -> bool {
		e, _ := plat.path_exists(path)
		return e
	}

	// Nothing but the target in its folder.
	ua_only_target :: proc(dir: string) -> bool {
		names, ok := plat.dir_entries(dir, context.temp_allocator)
		return ok && len(names) == 1 && strings.equal_fold(names[0], "newtpad.exe")
	}

	ua_wait_worker :: proc(app: ^App) -> bool {
		deadline := time.tick_add(time.tick_now(), 15 * time.Second)
		for update_running(&app.update) {
			if time.tick_diff(deadline, time.tick_now()) > 0 {return false}
			time.sleep(5 * time.Millisecond)
		}
		update_poll(app, nil)
		return true
	}

	// --- the cases -----------------------------------------------------------------

	@(private = "file")
	ua_end_to_end :: proc(bad: ^int, dir: string, running, next: [3]int) {
		fmt.println("-- check -> Update -> verify -> swap -> restart, through the App --")
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		old := ua_exe_bytes(1)
		neu := ua_exe_bytes(2, 5000)
		defer delete(old)
		defer delete(neu)
		plat.file_write_atomic(target, old)
		ua_reset()
		ua_publish(next, ua_sign(UA_SEED, next, neu), neu)
		g_update_api_fake = true
		g_update_api_body = fmt.tprintf(`{"url":"x","tag_name":"v%d.%d.%d","name":"y"}`, next[0], next[1], next[2])
		g_update_test_target = target
		defer g_update_test_target = ""

		app: App
		menu_init(&app.menu)
		app_new_scratch(&app)
		app.settings = settings_default()
		update_start(&app, true)
		ua_chk(bad, ua_wait_worker(&app), "the check finished")
		ua_chk(bad, app.update.stage == .Available && app.update.avail == next, fmt.tprintf("a newer version is Available (stage %v, avail %v)", app.update.stage, app.update.avail))
		ua_chk(bad, app.notice_id == .Update_Available && app.notice_acts[0].cmd == .Update_Install, fmt.tprintf("the quiet check still posts the Update notice: %q", app.notice))
		ua_chk(bad, ua_asked() == 0, "the check made no hop (the API answer is the fake's)")

		update_apply_start(&app)
		ua_chk(bad, app.update.stage == .Downloading, fmt.tprintf("Update -> Downloading (stage %v)", app.update.stage))
		note, _, _ := update_about(&app)
		ua_chk(bad, strings.has_prefix(note, "Downloading Newtpad"), fmt.tprintf("About says %q", note))
		ua_chk(bad, ua_wait_worker(&app), "the download finished")
		ua_chk(bad, app.update.stage == .Ready, fmt.tprintf("verified and swapped -> Ready (stage %v, reason %q)", app.update.stage, app.update.reason))
		ua_chk(bad, app.notice_id == .Update_Ready && app.notice_kind == .Success && app.notice_acts[0].cmd == .Update_Restart, fmt.tprintf("a Success notice offers Restart now: %q", app.notice))
		ua_chk(bad, ua_file_is(target, neu), "the target now holds the new, verified bytes")
		aside := plat.exe_aside_name(target)
		ua_chk(bad, ua_file_is(aside, old), "the old exe is beside it, renamed aside (newtpad.exe.old-<pid>)")
		ua_chk(bad, !ua_exists(plat.exe_staged_name(target)), "no staged file is left")
		ua_chk(bad, ua_asked() == 4 && ua_asked_host("objects.githubusercontent.com"), fmt.tprintf("4 hops: two GitHub URLs, each redirected to the asset host (%d)", ua_asked()))

		// The restart: armed with this exe, no arguments; the close is the ordinary one.
		update_restart(&app, nil)
		cmd := plat.exit_restart_command_for_test()
		ua_chk(bad, cmd == fmt.tprintf("\"%s\"", target), fmt.tprintf("Restart now arms the new exe with no arguments: %s", cmd))
		plat.exit_restart_disarm()
		// Restore session off + a tab with changes: refused, nothing armed.
		app.settings.restore_session = false
		if d := app_active(&app); d != nil {d.modified = true}
		update_restart(&app, nil)
		ua_chk(bad, plat.exit_restart_command_for_test() == "" && app.notice_kind == .Error, fmt.tprintf("Restore session off and unsaved text: refused, not armed (%q)", app.notice))
		if d := app_active(&app); d != nil {d.modified = false}

		// The next start removes what the swap left.
		update_cleanup()
		ua_chk(bad, !ua_exists(aside) && ua_only_target(dir), "update_cleanup removed newtpad.exe.old-<pid>; only newtpad.exe is left")
		app_destroy(&app)
		g_update_api_fake = false
	}

	// Each refusal: the target byte-identical, nothing beside it.
	@(private = "file")
	ua_refusals :: proc(bad: ^int, dir: string, running, next: [3]int) {
		fmt.println("-- every refusal leaves the installed exe as it was --")
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		old := ua_exe_bytes(1)
		neu := ua_exe_bytes(2, 5000)
		defer delete(old)
		defer delete(neu)
		later := next
		later[2] += 1
		Case :: struct {
			why:      string,
			expected: [3]int,
			setup:    proc(next, later: [3]int, neu: []u8),
			want:     string, // a word of the reason
			no_hops:  bool,
		}
		cases := []Case {
			{"signed by another key", next, proc(next, later: [3]int, neu: []u8) {ua_publish(next, ua_sign(UA_OTHER_SEED, next, neu), neu)}, "not signed by Newtpad", false},
			{"the exe is not the signed one", next, proc(next, later: [3]int, neu: []u8) {
					t := make([]u8, len(neu))
					copy(t, neu)
					t[100] ~= 0xFF
					ua_publish(next, ua_sign(UA_SEED, next, neu), t)
				}, "damaged", false},
			{"an older signed release replayed as a newer tag", later, proc(next, later: [3]int, neu: []u8) {ua_publish(later, ua_sign(UA_SEED, next, neu), neu)}, "not the version", false},
			{"no signature file (404)", next, proc(next, later: [3]int, neu: []u8) {ua_publish(next, nil, neu)}, "no download", false},
			{"an exe larger than the cap", next, proc(next, later: [3]int, neu: []u8) {ua_publish(next, ua_sign(UA_SEED, next, neu), nil)}, "larger", false},
		}
		for c in cases {
			plat.file_write_atomic(target, old)
			ua_reset()
			c.setup(next, later, neu)
			cancel := false
			ok, why, _ := update_apply_run(target, c.expected, &cancel)
			ua_chk(bad, !ok && strings.contains(why, c.want), fmt.tprintf("%s: refused (%q)", c.why, why))
			ua_chk(bad, ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("%s: the installed exe is untouched and alone", c.why))
		}
		// Not newer: refused before any download.
		ua_reset()
		cancel := false
		ok, why, _ := update_apply_run(target, running, &cancel)
		ua_chk(bad, !ok && ua_asked() == 0 && ua_file_is(target, old), fmt.tprintf("the running version itself: refused with no download (%q)", why))
		// No key compiled in: the product's own state until the owner makes one.
		g_update_test_key_on = false
		ua_reset()
		ua_publish(next, ua_sign(UA_SEED, next, neu), neu)
		ok, why, _ = update_apply_run(target, next, &cancel)
		_, has_real := base.release_pubkeys_parse(RELEASE_PUBKEY_TEXT)
		if !has_real {
			ua_chk(bad, !ok && why == base.release_verdict_text(.No_Key), fmt.tprintf("release_pubkey.txt says none: every update refused (%q)", why))
		} else {
			ua_chk(bad, !ok, fmt.tprintf("the real key does not verify a test-key release (%q)", why))
		}
		ua_chk(bad, ua_file_is(target, old) && ua_only_target(dir), "and the installed exe is untouched")
		g_update_test_key_on = true
	}

	// exe_replace's own failures, real and injected: always rolled back.
	@(private = "file")
	ua_replace_failures :: proc(bad: ^int, dir: string) {
		fmt.println("-- exe_replace: every failure puts the old exe back --")
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		old := ua_exe_bytes(1)
		neu := ua_exe_bytes(2, 5000)
		defer delete(old)
		defer delete(neu)
		for renames in ([]bool{false, true}) {
			plat.exe_replace_renames_only = renames
			for r in ([]plat.Replace_Result{.Write_Failed, .Aside_Failed, .Move_Failed, .Readback_Failed}) {
				plat.file_write_atomic(target, old)
				plat.exe_replace_trip = r
				got := plat.exe_replace(target, neu)
				plat.exe_replace_trip = .Ok
				ua_chk(bad, got == r && ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("a %v (%s): reported, the old exe back, nothing left beside it (got %v)", r, "two renames" if renames else "one step", got))
			}
		}
		plat.exe_replace_renames_only = false
		// A REAL refusal: another program holds the exe without sharing delete, so
		// it cannot be renamed aside.
		plat.file_write_atomic(target, old)
		h := plat.file_hold_no_delete_for_test(target)
		got := plat.exe_replace(target, neu)
		plat.handle_close_for_test(h)
		ua_chk(bad, h != nil && got == .Aside_Failed && ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("the exe held by another program: Aside_Failed, untouched (got %v)", got))
		// The same hold, let go after 250 ms (a scan of the exe that just ran):
		// the rename aside retries and the update goes through. Before v0.141.0
		// the forward renames had no retry, and this was Aside_Failed.
		g_ua_hold = {step = .After_Aside, which = .Target, ms = 250}
		ua_hold_hook(.After_Aside, target, "") // holds the target now, frees it in 250 ms
		got = plat.exe_replace(target, neu)
		ua_hold_release()
		ua_chk(bad, got == .Ok && ua_file_is(target, neu), fmt.tprintf("the exe held for 250 ms: the rename aside retries, the update goes in (got %v)", got))
		// The old exe stays beside it under the aside name until the next
		// start's cleanup; remove it here so the cases below start clean.
		plat.file_delete(plat.exe_aside_name(target))
		plat.file_write_atomic(target, old)
		// And a real write failure: a folder where the staged file would go.
		staged := plat.exe_staged_name(target)
		plat.dir_create(staged)
		got = plat.exe_replace(target, neu)
		plat.dir_remove(staged)
		ua_chk(bad, got == .Write_Failed && ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("nowhere to stage: Write_Failed, untouched (got %v)", got))
		// A first install: no target yet.
		plat.file_delete(target)
		got = plat.exe_replace(target, neu)
		ua_chk(bad, got == .Ok && ua_file_is(target, neu) && ua_only_target(dir), fmt.tprintf("no exe there yet: created (got %v)", got))
	}

	// --- the roll back itself fails ---------------------------
	//
	// The trip tests above fail a step BEFORE its real operation, so the roll back
	// always runs on an unlocked folder. These hold a real file open, without
	// delete sharing, at the moment a scanner's lock would land, so the roll back's
	// own renames fail for real.

	@(private = "file")
	g_ua_hold: struct {
		step:  plat.Replace_Step,
		which: enum u8 {Target, Aside},
		h:     rawptr,
		ms:    int, // > 0: let go after this long (a transient lock)
	}

	@(private = "file")
	ua_hold_hook :: proc(step: plat.Replace_Step, target, aside: string) {
		if step != g_ua_hold.step || g_ua_hold.h != nil {return}
		g_ua_hold.h = plat.file_hold_no_delete_for_test(target if g_ua_hold.which == .Target else aside)
		if g_ua_hold.ms > 0 {
			t := thread.create_and_start_with_data(nil, proc(_: rawptr) {
				time.sleep(time.Duration(g_ua_hold.ms) * time.Millisecond)
				plat.handle_close_for_test(g_ua_hold.h)
				g_ua_hold.h = nil
			})
			g_ua_thread = t
		}
	}

	@(private = "file")
	g_ua_thread: ^thread.Thread

	@(private = "file")
	ua_hold_release :: proc() {
		if g_ua_thread != nil {
			thread.join(g_ua_thread)
			thread.destroy(g_ua_thread)
			g_ua_thread = nil
		}
		plat.handle_close_for_test(g_ua_hold.h)
		g_ua_hold = {}
		plat.exe_replace_hook = nil
		plat.exe_replace_trip = .Ok
	}

	@(private = "file")
	ua_rollback_failures :: proc(bad: ^int, dir: string) {
		fmt.println("-- exe_replace: the roll back itself fails, and says what it left --")
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		prev := plat.exe_previous_name(target)
		old := ua_exe_bytes(1)
		neu := ua_exe_bytes(2, 5000)
		defer delete(old)
		defer delete(neu)

		// 1. The readback fails, and a scanner wants the new exe at that very moment: it
		// does not get it, because the swap still holds both files, so the old one goes back.
		for renames in ([]bool{false, true}) {
			for which in ([]type_of(g_ua_hold.which){.Target, .Aside}) {
				plat.exe_replace_renames_only = renames
				plat.file_write_atomic(target, old)
				g_ua_hold = {step = .Before_Readback, which = which}
				plat.exe_replace_hook = ua_hold_hook
				plat.exe_replace_trip = .Readback_Failed
				got := plat.exe_replace(target, neu)
				taken := g_ua_hold.h != nil
				ua_hold_release()
				ua_chk(bad, !taken && got == .Readback_Failed && ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("%s, readback failed, a scanner wants the %v exe: refused, the old exe back, nothing beside it (taken %v, got %v)", "two renames" if renames else "one step", which, taken, got))
			}
			// 2. Windows itself refuses the way back and the way out.
			plat.file_write_atomic(target, old)
			plat.exe_replace_trip = .Readback_Failed
			plat.exe_replace_refuse = {.Back, .Out}
			got := plat.exe_replace(target, neu)
			plat.exe_replace_trip, plat.exe_replace_refuse = .Ok, {}
			ua_chk(bad, got == .Kept_New && ua_file_is(target, neu) && ua_file_is(prev, old), fmt.tprintf("the way back refused: Kept_New, the new exe at the target, the old one kept as newtpad.exe.previous (got %v)", got))
			ua_chk(bad, plat.exe_kept_old(target) == prev, fmt.tprintf("exe_kept_old names it: %q", plat.exe_kept_old(target)))
			plat.exe_cleanup_beside(target)
			ua_chk(bad, ua_file_is(prev, old), "the next start's cleanup does not delete .previous")
			plat.file_delete(prev)
		}

		// 3. The move in fails, and so does the way back: nothing is at the target.
		plat.exe_replace_renames_only = true
		plat.file_write_atomic(target, old)
		plat.exe_replace_trip = .Move_Failed
		plat.exe_replace_refuse = {.Back}
		got := plat.exe_replace(target, neu)
		plat.exe_replace_trip, plat.exe_replace_refuse = .Ok, {}
		plat.exe_replace_renames_only = false
		e, _ := plat.path_exists(target)
		ua_chk(bad, got == .No_Exe && !e, fmt.tprintf("move in and way back refused: No_Exe, nothing at the target (got %v)", got))
		ua_chk(bad, ua_file_is(prev, old) && plat.exe_kept_old(target) == prev, fmt.tprintf("the old exe is at %q, and exe_kept_old says so", plat.exe_kept_old(target)))
		n := plat.exe_cleanup_beside(target)
		ua_chk(bad, n == 0 && ua_file_is(prev, old), "with no exe at the target, the cleanup deletes nothing")
		plat.file_move(prev, target)
		ua_chk(bad, ua_file_is(target, old) && ua_only_target(dir), "(put back by hand for the next case)")

		// 4. What landed has the right size and one wrong byte.
		for renames in ([]bool{false, true}) {
			plat.exe_replace_renames_only = renames
			plat.exe_replace_hook = proc(step: plat.Replace_Step, target, aside: string) {
				if step == .Before_Readback {plat.file_poke_for_test(target, 2000, 0xAA)}
			}
			got = plat.exe_replace(target, neu)
			plat.exe_replace_hook = nil
			ua_chk(bad, got == .Readback_Failed && ua_file_is(target, old) && ua_only_target(dir), fmt.tprintf("one byte of the new exe is wrong on the disk: Readback_Failed, the old exe back (got %v)", got))
		}
		plat.exe_replace_renames_only = false
	}

	// The swap of an exe that is RUNNING: a copy of this exe, started as a child.
	@(private = "file")
	ua_running_exe :: proc(bad: ^int, dir: string) {
		fmt.println("-- a running exe is renamed aside and replaced --")
		self := plat.exe_path()
		self_bytes, ok := plat.file_read_all(self, context.allocator)
		defer delete(self_bytes)
		if !ok {
			ua_chk(bad, false, "read this exe")
			return
		}
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		plat.file_delete(target)
		plat.file_write_atomic(target, self_bytes)
		child := plat.process_start_for_test(target, {"updatewaytest", "hold"})
		ua_chk(bad, child != nil, "the child started from the target")
		time.sleep(300 * time.Millisecond)
		// While it runs, the image is in use: a delete fails. This is what proves
		// the case is about a RUNNING exe and not just a file.
		in_use := !plat.file_delete(target)
		ua_chk(bad, in_use, "the running exe cannot be deleted (it really is running)")
		neu := ua_exe_bytes(3, 6000)
		defer delete(neu)
		before := plat.exe_replace_one_steps
		got := plat.exe_replace(target, neu)
		ua_chk(bad, got == .Ok && ua_file_is(target, neu), fmt.tprintf("exe_replace on the running exe: %v, the new bytes in place", got))
		ua_chk(bad, plat.exe_replace_one_steps == before + 1, "in one step: the running exe never left its name")
		aside := plat.exe_aside_name(target)
		ua_chk(bad, !plat.file_delete(aside), "the renamed-aside old exe is still the running image (cannot be deleted yet)")
		// A second update before the restart: the name of the first old exe is taken
		// by the image that still runs.
		neu2 := ua_exe_bytes(4, 7000)
		defer delete(neu2)
		got = plat.exe_replace(target, neu2)
		ua_chk(bad, got == .Ok && ua_file_is(target, neu2), fmt.tprintf("a second update in the same run: %v, in place", got))
		ua_chk(bad, plat.process_wait_for_test(child, 15_000), "the child ran on from the renamed file and exited by itself")
		// The image can stay held for a moment after the process exits (the
		// loader, or a scan of the exe that just ran): under load the first
		// cleanup found it still locked. The product runs this cleanup at every
		// start, so a miss is only deferred; the test allows 2 s for the lock to go.
		g_update_test_target = target
		n := 0
		for _ in 0 ..< 20 {
			n += plat.exe_cleanup_beside(target)
			if n >= 2 {break}
			time.sleep(100 * time.Millisecond)
		}
		g_update_test_target = ""
		ua_chk(bad, n == 2 && ua_only_target(dir), fmt.tprintf("after it exited, the cleanup removed both old exes (%d)", n))
	}

	// The child of ua_running_exe (`updateapplytest hold`, `updatewaytest hold`):
	// nothing but a wait.
	ua_hold_child :: proc() {
		if len(os.args) > 2 && os.args[2] == "hold" {
			time.sleep(2 * time.Second)
			os.exit(0)
		}
	}

	update_apply_test_run :: proc() -> int {
		ua_hold_child()
		bad := 0
		base.log_init(.Warn)
		running, rok := update_running_version()
		ua_chk(&bad, rok, "NEWTPAD_VERSION parses")
		next := running
		next[1] += 1
		next[2] = 0

		scratch, state := plat.env_read("NEWTPAD_SESSION_DIR")
		if state != .Set {
			ua_chk(&bad, false, "a scratch folder of its own")
			return bad
		}
		root := fmt.tprintf("%s\\newtpad-updateapplytest-%d", scratch, plat.process_id())
		plat.dir_create(root)
		dir := fmt.tprintf("%s\\inst", root)
		plat.dir_create(dir)
		// exe_replace refuses in a test build with no registry to test against. This
		// one is in memory: the mode reaches no key of the PC's registry.
		reg: plat.Reg_Fake
		pub, _ := base.release_public_key(UA_SEED[:])
		g_update_test_key, g_update_test_key_on = pub, true
		saved := plat.g_http_hop
		plat.g_http_hop = ua_hop
		defer {
			plat.g_http_hop = saved
			g_update_test_key_on = false
			plat.g_reg_fake = nil
			for n in ([]string{"newtpad.exe", "newtpad.exe.previous"}) {plat.file_delete(fmt.tprintf("%s\\%s", dir, n))}
			plat.exe_cleanup_beside(fmt.tprintf("%s\\newtpad.exe", dir))
			plat.dir_remove(dir)
			plat.dir_remove(root)
		}

		// The guard first: with no test root, exe_replace refuses.
		{
			got := plat.exe_replace(fmt.tprintf("%s\\newtpad.exe", dir), {'M', 'Z'})
			ua_chk(&bad, got == .Write_Failed && !ua_exists(fmt.tprintf("%s\\newtpad.exe", dir)), "a test build with no test root: exe_replace refuses and writes nothing")
		}
		plat.g_reg_fake = &reg
		ua_end_to_end(&bad, dir, running, next)
		ua_refusals(&bad, dir, running, next)
		ua_replace_failures(&bad, dir)
		ua_rollback_failures(&bad, dir)
		ua_license_window(&bad, dir, next)
		ua_running_exe(&bad, dir)
		ua_reset()
		return bad
	}

	// No license rule in the updater: a key
	// whose window ended before the release still installs it. Through the App,
	// so the whole path (update_start, the worker, the poll) is the one that runs.
	@(private = "file")
	ua_license_window :: proc(bad: ^int, dir: string, next: [3]int) {
		fmt.println("-- a key past its window: the update installs --")
		target := fmt.tprintf("%s\\newtpad.exe", dir)
		old := ua_exe_bytes(1)
		neu := ua_exe_bytes(2, 5000)
		defer delete(old)
		defer delete(neu)
		plat.file_write_atomic(target, old)
		ua_reset()
		ua_publish(next, ua_sign(UA_SEED, next, neu), neu) // signed 2026-12-13
		g_update_api_fake = true
		// Heap, not temp: the worker reads it while this thread allocates.
		// (fmt reads "{" as an argument index: the braces are joined on.)
		body := strings.concatenate({"{", fmt.tprintf(`"tag_name":"v%d.%d.%d"`, next[0], next[1], next[2]), "}"})
		defer delete(body)
		g_update_api_body = body
		g_update_test_target = target
		defer g_update_test_target = ""
		app: App
		menu_init(&app.menu)
		app_new_scratch(&app)
		app.settings = settings_default()
		app.license.have = true
		app.license.lic.until = {2026, 12, 12} // the day before the release was signed
		license_test_keys_enable()
		defer g_license_test_keys_on = false
		g_license_test_major_on, g_license_test_major = true, 1
		defer g_license_test_major_on = false
		update_start(&app, true)
		ua_chk(bad, ua_wait_worker(&app) && app.update.stage == .Available, fmt.tprintf("the check finds the release (stage %v, %q)", app.update.stage, app.update.reason))
		update_apply_start(&app)
		ua_chk(bad, ua_wait_worker(&app), "the download finished")
		ua_chk(bad, app.update.stage == .Ready && ua_file_is(target, neu) && app.notice_id == .Update_Ready, fmt.tprintf("a key whose window ended 2026-12-12, a release signed 2026-12-13: installed (stage %v, %q)", app.update.stage, app.notice))
		plat.exe_cleanup_beside(target)
		app_destroy(&app)
		g_update_api_fake = false
	}
}
