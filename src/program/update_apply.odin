// Layer: program -- THE UPDATER'S TRUST PATH, end to end, in one file
// (installer/updater spec-the design, the project notes). A security review reads
// src/base/release_sig.odin (the check) and then this file (everything around
// it), and has the whole of it.
//
//   update_apply_run   (worker) the folder takes a file? -> download the .sig ->
//                       release_check_sig -> other terms to say first? -> download
//                       the exe -> release_check -> exe_replace (swap + read back)
//   update_restart     (main)   arm the restart, close the ordinary way
//   update_cleanup     (main, at start) delete what the last swap left
//
// What it trusts, and what it does not:
//   - The download URLs are built from THREE INTEGERS (the API's tag_name after
//     version_parse) and constants. Nothing else from the API reaches them.
//   - The bytes reach the disk only after base.release_check said .Ok: the
//     signature by a compiled-in public key, the signed version equal to the
//     announced one, newer than this build, and the exe's size and SHA-256 the
//     signed ones.
//   - With no key compiled in (release_pubkey.txt says "none"), every update is
//     refused (.No_Key). That is the state until the owner makes the key.
//   - plat.http_fetch follows GitHub's redirect to its asset host: https only,
//     port 443, public names only, at most 3 hops, size cap inside the read loop,
//     a wall deadline. Never from the UI thread. The connected ADDRESS may be a
//     private one for GitHub's hosts (.Release): behind a proxy it is the proxy's.
//   - plat.exe_replace writes beside the exe, gives the running exe a second name,
//     puts the new one under the first name in one step, reads it back and compares
//     the hash; any failure puts the old exe back. The running process keeps
//     running the old image until the user restarts.
package main

import fmt "src:say"
import "base:intrinsics"
import "core:strings"
import base "src:base"
import plat "src:platform"

UPDATE_DOWNLOAD_BASE :: "https://github.com/WGuethlein/Newtpad/releases/download/v"
UPDATE_ASSET_EXE :: "newtpad.exe"
UPDATE_ASSET_SIG :: "newtpad.exe.sig"
UPDATE_EXE_MAX :: 64 * 1024 * 1024
UPDATE_SIG_MAX :: 4 * 1024
UPDATE_EXE_WALL_MS :: 120_000
UPDATE_SIG_WALL_MS :: 30_000
UPDATE_ACCEPT :: "Accept: application/octet-stream"

// The release public keys: one or two lines of 64 lowercase hex characters (the
// second is the spare), or "none". Written by `newtpad-sign keygen` (tools/sign);
// the private halves never enter the repo.
RELEASE_PUBKEY_TEXT :: #load("release_pubkey.txt", string)

when NEWTPAD_TESTS {
	// updateapplytest's key (a fixed test seed's). Test builds only: a release
	// exe has no way to verify against anything but RELEASE_PUBKEY_TEXT.
	g_update_test_key: [32]u8
	g_update_test_spare: [32]u8 // zero: this copy knows one key
	g_update_test_key_on: bool
}

// The keys every download is checked against: the first one and, when there is one,
// the spare.
update_pubkey :: proc() -> (keys: base.Release_Keys, ok: bool) {
	when NEWTPAD_TESTS {if g_update_test_key_on {return {keys = {g_update_test_key, g_update_test_spare}, n = 1 if g_update_test_spare == {} else 2}, true}}
	return base.release_pubkeys_parse(RELEASE_PUBKEY_TEXT)
}

// The URL of a release asset, from the version's three integers. Temp-allocated.
@(optimization_mode = "favor_size")
update_asset_url :: proc(v: [3]int, asset: string) -> string {
	return fmt.tprintf("%s%d.%d.%d/%s", UPDATE_DOWNLOAD_BASE, v[0], v[1], v[2], asset)
}

// NO UPDATE IS REFUSED BECAUSE OF A LICENSE. A build that a key does not cover acts
// as a copy with no key (license_covered in license.odin): it works in full and
// reminds once a day. But that is a change of terms, and one click must not make
// it in silence. So the user is told first, once per version, and the next click
// installs.
//
// Two facts are needed. That a version is paid (1.0 and later) is in its number,
// so the offer itself says it (update_terms_text). The day a release was made is
// only in its signed .sig, which the check does not fetch: the check would then
// ask GitHub for a second file every day, from every user, for a date that matters
// to one user in a few. Instead the date is read when the user clicks Update: the
// .sig comes first anyway, and when the key does not cover its date the download
// stops there and says so.
Update_Terms :: struct {
	have:  bool, // a license key is in use, and `until` is its last covered day
	until: [3]int,
	told:  bool, // the user has seen the sentence for this version
	// The answer.
	ask:   bool, // stopped before the exe: the user has to be told first
	date:  [3]int, // the signed release date; zero until a signature was good
}

// Does this release change what the user's key gives them? Only a paid version
// can, and only for a user with a key.
update_terms_ask :: proc(t: ^Update_Terms, version, date: [3]int) -> bool {
	return t.have && !t.told && version[0] >= 1 && !base.license_covers(t.until, date)
}

// Why an update stops before it starts: a literal, like every reason here.
UPDATE_FOLDER_REFUSED :: "Newtpad cannot write to its own folder"

// The running build's version as three integers.
update_running_version :: proc() -> ([3]int, bool) {
	a, b, c, ok := version_parse(NEWTPAD_VERSION)
	return {a, b, c}, ok
}

// THE WHOLE APPLY, on the worker. `target` is the exe to replace (this one, in
// the product). `expected` is the version the API announced. Returns ok, or a
// plain reason (a literal) the user is shown in one line.
//
// `rr` is exe_replace's answer when the swap ran (.Ok otherwise). When it says
// the roll back failed (Kept_New, No_Exe), the main thread names the file that
// holds the old exe (update_poll_apply).
//
// `terms`: what the user's license key covers, copied by the caller; nil asks
// nothing. With terms.ask set the run stopped before the exe was downloaded, and
// nothing has changed.
update_apply_run :: proc(target: string, expected: [3]int, cancel: ^bool, terms: ^Update_Terms = nil) -> (ok: bool, reason: string, rr: plat.Replace_Result) {
	running, rok := update_running_version()
	if !rok {return false, "this build's own version could not be read", .Ok}
	if !base.release_version_newer(expected, running) {return false, "the release is not newer than this version", .Ok}

	// The folder first: a download that has nowhere to go is not started.
	if !plat.exe_folder_writable(target) {return false, UPDATE_FOLDER_REFUSED, .Ok}

	// 1. The signature file, and everything it says by itself; then the exe. Each
	// fetch follows GitHub's redirect under http_fetch's policy and holds the body
	// to its cap.
	sig := plat.http_fetch(update_asset_url(expected, UPDATE_ASSET_SIG), UPDATE_SIG_MAX, UPDATE_SIG_WALL_MS, cancel, nil, context.allocator, UPDATE_ACCEPT, .Release)
	defer plat.http_hop_free(&sig)
	if sig.res != .Ok || sig.body == nil {return false, update_fetch_reason(sig, "the signature"), .Ok}
	key, kok := update_pubkey()
	if v, m := base.release_check_sig(key, kok, sig.body, expected, running); v != .Ok {
		base.log_warn("update: refused v%d.%d.%d on its signature file: %v", expected[0], expected[1], expected[2], v)
		return false, base.release_verdict_text(v), .Ok
	} else if terms != nil {
		terms.date = m.date
		if update_terms_ask(terms, expected, m.date) {
			terms.ask = true
			return false, "", .Ok
		}
	}
	if intrinsics.atomic_load(cancel) {return false, "the update was canceled", .Ok}
	exe := plat.http_fetch(update_asset_url(expected, UPDATE_ASSET_EXE), UPDATE_EXE_MAX, UPDATE_EXE_WALL_MS, cancel, nil, context.allocator, UPDATE_ACCEPT, .Release)
	defer plat.http_hop_free(&exe)
	if exe.res != .Ok || exe.body == nil {return false, update_fetch_reason(exe, "the update"), .Ok}

	// 2. THE CHECK (src/base/release_sig.odin). Nothing below runs unless .Ok.
	verdict, _ := base.release_check(key, kok, sig.body, exe.body, expected, running)
	if verdict != .Ok {
		base.log_warn("update: refused v%d.%d.%d: %v", expected[0], expected[1], expected[2], verdict)
		return false, base.release_verdict_text(verdict), .Ok
	}
	// 3. Last chance to stop before the disk. The swap below runs to the end once
	// begun: a half-swapped exe is never left by a cancel.
	if intrinsics.atomic_load(cancel) {return false, "the update was canceled", .Ok}
	rr = plat.exe_replace(target, exe.body)
	switch rr {
	case .Ok:
		base.log_info("update: v%d.%d.%d is in place at %s", expected[0], expected[1], expected[2], target)
		return true, "", rr
	case .Write_Failed:
		return false, "the new version could not be saved next to Newtpad", rr
	case .Aside_Failed, .Move_Failed:
		return false, "Newtpad's file could not be replaced", rr
	case .Readback_Failed:
		return false, "the saved file did not match the download", rr
	case .Kept_New:
		return false, "the new version could not be checked after the copy, and the old one could not be put back", rr
	case .No_Exe:
		return false, "the old version could not be put back", rr
	}
	return false, "the update did not complete", rr
}

@(private = "file")
@(optimization_mode = "favor_size")
update_fetch_reason :: proc(h: plat.Http_Hop, what: string) -> string {
	base.log_warn("update: could not download %s (%v, HTTP %d, refused=%v)", what, h.res, h.status, h.refused)
	#partial switch h.res {
	case .Timeout:
		return "the download timed out"
	case .Too_Large:
		return "the download was larger than expected"
	case .Bad_Status:
		// Behind a proxy the answer can be the proxy's own.
		if h.status == 404 {return "GitHub has no download for this version"}
		if h.status == 407 {return "your network's proxy asks for a sign-in, which Newtpad cannot do"}
		return "GitHub or your network refused the download"
	}
	return "could not download the update"
}

// --- the restart (main thread) ---------------------------------------------------

// "Restart now": the ordinary close, then the new exe. Refused, with
// nothing closed, when Restore session is off and a tab has unsaved changes:
// the restarted Newtpad would not bring them back.
@(optimization_mode = "favor_size")
update_restart :: proc(app: ^App, w: ^plat.Window) {
	if app.update.stage != .Ready {
		app_note_program(app, "There is no update waiting for a restart.")
		return
	}
	if text, can := update_ready_text(app); !can {
		app_note_program(app, text)
		return
	}
	if !app.settings.restore_session {
		for d in app.docs {
			if d != nil && doc_unsaved(d) {
				notice_error(app, "Save your changes first. Restore session is off, so Newtpad would not bring them back.", .Update_Available)
				return
			}
		}
	}
	target := update_target(context.temp_allocator)
	if target == "" || !plat.exit_restart_arm(target) {
		notice_error(app, "Could not restart Newtpad. Close it and start it again to use the new version.", .Update_Available)
		return
	}
	base.log_info("update: restarting into %s", target)
	if w != nil {plat.window_request_close(w)}
}

// What an update that is in place asks for, and whether "Restart now" can do it. It
// cannot in a torn-off window while the main window is open: the Newtpad it starts
// hands over to that one and ends. This window would be gone, its unsaved text out of
// sight until every window is closed, and the old version would still run. Asked each
// time: the other window can close meanwhile. Temp-allocated.
@(optimization_mode = "favor_size")
update_ready_text :: proc(app: ^App) -> (text: string, can: bool) {
	v := app.update.avail
	can = !plat.instance_elsewhere()
	then := "Restart to use it." if can else "Close every Newtpad window and start Newtpad again to use it."
	return fmt.tprintf("Newtpad %d.%d.%d is installed. %s", v[0], v[1], v[2], then), can
}

// The exe the updater replaces and the restart starts: this one.
update_target :: proc(allocator := context.temp_allocator) -> string {
	when NEWTPAD_TESTS {if g_update_test_target != "" {return strings.clone(g_update_test_target, allocator)}}
	return plat.exe_path(allocator)
}

when NEWTPAD_TESTS {
	g_update_test_target: string
}

// At start, the primary: delete what the last swap left beside this exe
// (`newtpad.exe.old-<pid>` and friends). A file still in use stays for next time.
update_cleanup :: proc() {
	// A test build deletes nothing beside its own exe unless a test named the target.
	when NEWTPAD_TESTS {if g_update_test_target == "" {return}}
	if t := update_target(); t != "" {
		// The install folder, wherever this copy runs from; no other folder.
		if p, ok := install_paths(); ok {plat.exe_repair_beside(p.dir)}
		if n := plat.exe_cleanup_beside(t); n > 0 {base.log_info("update: removed %d file(s) left by the last update", n)}
	}
	// An uninstall moved its own running exe away (install_remove); it could not
	// delete itself.
	install_sweep_later()
}
