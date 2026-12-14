// Layer: program -- THE UPDATER'S TRUST PATH, end to end, in one file
// (installer/updater spec §4-§5, HANDOFF §6ez). A security review reads
// src/base/release_sig.odin (the check) and then this file (everything around
// it), and has the whole of it.
//
//   update_apply_run   (worker) download the .sig and the exe -> release_check
//                       -> the license seam -> exe_replace (swap + read back)
//   update_restart     (main)   arm the restart, close the ordinary way
//   update_cleanup     (main, at start) delete what the last swap left
//
// What it trusts, and what it does not:
//   - The download URLs are built from THREE INTEGERS (the API's tag_name after
//     version_parse) and constants. Nothing else from the API reaches them.
//   - The bytes reach the disk only after base.release_check said .Ok: the
//     signature by the compiled-in public key, the signed version equal to the
//     announced one, newer than this build, and the exe's size and SHA-256 the
//     signed ones.
//   - With no key compiled in (release_pubkey.txt says "none"), every update is
//     refused (.No_Key). That is the state until the owner makes the key.
//   - plat.http_fetch follows GitHub's redirect to its asset host: https only,
//     port 443, public names only, at most 3 hops, size cap inside the read loop,
//     a wall deadline. Never from the UI thread.
//   - plat.exe_replace writes beside the exe, renames the running exe aside,
//     moves the new one in, reads it back and compares the hash; any failure puts
//     the old exe back. The running process keeps running the old image until
//     the user restarts.
package main

import "core:fmt"
import "core:os"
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

// The release public key: 64 lowercase hex characters, or "none". Written once
// by `newtpad-sign keygen` (tools/sign); the private half never enters the repo.
RELEASE_PUBKEY_TEXT :: #load("release_pubkey.txt", string)

when NEWTPAD_TESTS {
	// updateapplytest's key (a fixed test seed's). Test builds only: a release
	// exe has no way to verify against anything but RELEASE_PUBKEY_TEXT.
	g_update_test_key: [32]u8
	g_update_test_key_on: bool
}

// The key every download is checked against.
update_pubkey :: proc() -> (key: [32]u8, ok: bool) {
	when NEWTPAD_TESTS {if g_update_test_key_on {return g_update_test_key, true}}
	return base.release_pubkey_parse(RELEASE_PUBKEY_TEXT)
}

// The URL of a release asset, from the version's three integers. Temp-allocated.
update_asset_url :: proc(v: [3]int, asset: string) -> string {
	return fmt.tprintf("%s%d.%d.%d/%s", UPDATE_DOWNLOAD_BASE, v[0], v[1], v[2], asset)
}

// THE LICENSE SEAM (license spec §6). A key covers releases SIGNED on or before
// its "updates-until" date; `release_date` is the date in the verified .sig,
// never the PC clock. With no key (evaluation) every update is allowed. The rule
// is base.license_update_allows; `lic` is the worker's copy, taken at the start
// of the job (license_update_window).
update_license_allows :: proc(lic: Update_License, release_date: [3]int) -> bool {
	return base.license_update_allows(lic.have, lic.until, release_date)
}

// The reason update_apply_run gives for a release past the key's window. The
// main thread turns it into the note with the date and Renew (update_poll_apply).
UPDATE_LICENSE_REFUSED :: "your license does not cover this version"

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
update_apply_run :: proc(target: string, expected: [3]int, cancel: ^bool, lic: Update_License) -> (ok: bool, reason: string, rr: plat.Replace_Result) {
	running, rok := update_running_version()
	if !rok {return false, "this build's own version could not be read", .Ok}
	if !base.release_version_newer(expected, running) {return false, "the release is not newer than this version", .Ok}

	// 1. The signature file, then the exe. Each fetch follows GitHub's redirect
	// under http_fetch's policy and holds the body to its cap.
	sig := plat.http_fetch(update_asset_url(expected, UPDATE_ASSET_SIG), UPDATE_SIG_MAX, UPDATE_SIG_WALL_MS, cancel, nil, context.allocator, UPDATE_ACCEPT)
	defer plat.http_hop_free(&sig)
	if sig.res != .Ok || sig.body == nil {return false, update_fetch_reason(sig, "the signature"), .Ok}
	if intrinsics.atomic_load(cancel) {return false, "the update was cancelled", .Ok}
	exe := plat.http_fetch(update_asset_url(expected, UPDATE_ASSET_EXE), UPDATE_EXE_MAX, UPDATE_EXE_WALL_MS, cancel, nil, context.allocator, UPDATE_ACCEPT)
	defer plat.http_hop_free(&exe)
	if exe.res != .Ok || exe.body == nil {return false, update_fetch_reason(exe, "the update"), .Ok}

	// 2. THE CHECK (src/base/release_sig.odin). Nothing below runs unless .Ok.
	key, kok := update_pubkey()
	verdict, m := base.release_check(key, kok, sig.body, exe.body, expected, running)
	if verdict != .Ok {
		base.log_warn("update: refused v%d.%d.%d: %v", expected[0], expected[1], expected[2], verdict)
		return false, base.release_verdict_text(verdict), .Ok
	}
	// 3. The license seam: after the signature, so the date is the signed one.
	if !update_license_allows(lic, m.date) {
		base.log_warn("update: refused v%d.%d.%d: signed %d-%02d-%02d, after the license's window", expected[0], expected[1], expected[2], m.date[0], m.date[1], m.date[2])
		return false, UPDATE_LICENSE_REFUSED, .Ok
	}
	// 4. Last chance to stop before the disk. The swap below runs to the end once
	// begun (four renames): a half-swapped exe is never left by a cancel.
	if intrinsics.atomic_load(cancel) {return false, "the update was cancelled", .Ok}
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
update_fetch_reason :: proc(h: plat.Http_Hop, what: string) -> string {
	base.log_warn("update: could not download %s (%v, HTTP %d, refused=%v)", what, h.res, h.status, h.refused)
	#partial switch h.res {
	case .Timeout:
		return "the download timed out"
	case .Too_Large:
		return "the download was larger than expected"
	case .Bad_Status:
		return "GitHub has no download for this version"
	}
	return "could not download the update"
}

// --- the restart (main thread) ---------------------------------------------------

// "Restart now": the ordinary close, then the new exe (spec §5.3). Refused, with
// nothing closed, when Restore session is off and a tab has unsaved changes:
// the restarted Newtpad would not bring them back.
update_restart :: proc(app: ^App, w: ^plat.Window) {
	if app.update.stage != .Ready {
		app_note(app, "There is no update waiting for a restart.")
		return
	}
	if !app.settings.restore_session {
		for d in app.docs {
			if d != nil && d.modified {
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
		if n := plat.exe_cleanup_beside(t); n > 0 {base.log_info("update: removed %d file(s) left by the last update", n)}
	}
	// An uninstall moved its own running exe to %TEMP% (install_remove); it
	// could not delete itself. Not in a test build: %TEMP% is the owner's.
	when !NEWTPAD_TESTS {
		tmp := os.get_env("TEMP", context.temp_allocator)
		if tmp == "" {return}
		names, ok := plat.dir_entries(tmp, context.temp_allocator)
		if !ok {return}
		for n in names {
			l := strings.to_lower(n, context.temp_allocator)
			if strings.has_prefix(l, "newtpad-uninstall-") && strings.has_suffix(l, ".exe") {plat.file_delete(fmt.tprintf("%s\\%s", tmp, n))}
		}
	}
}
