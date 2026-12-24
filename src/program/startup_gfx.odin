// Layer: program -- the graphics at start-up, and what the user is told when
// there are none.
//
// Before this, main made the device, the text pipeline and the quad pipeline
// one after another, and each failure was `fmt.eprintln(...); return`. The
// shipped exe is GUI-subsystem, so the line went nowhere, and the return reached
// the hard exit with code 0: no window, no message, nothing in the log. The user
// double-clicked Newtpad and nothing happened. Now every way out of here that is
// not a working renderer is a message box, a log line and exit code 4.
package main

import fmt "src:say"
import "core:time"
import base "src:base"
import plat "src:platform"

// The exit code of a start that found no graphics (not 0: a script that starts
// Newtpad can tell).
STARTUP_GFX_EXIT :: 4

Gfx_Fail_Step :: enum u8 {
	None,
	Device,
	Swap_Chain,
	Text,
	Quads,
}

Gfx_Fail :: struct {
	step:           Gfx_Fail_Step,
	hr:             i32, // the failing step's HRESULT (0 where the step has none: text, quads)
	hr_hardware:    i32,
	hr_warp:        i32,
	tried_hardware: bool,
	tried_warp:     bool,
	retried_warp:   bool, // a later step failed on hardware and was tried again on WARP
}

when NEWTPAD_TESTS {
	// Steps after the device that a test makes fail (the device and the swap
	// chain fail through plat.gfx_test_set_fail / NEWTPAD_TEST_GFX).
	g_startup_test_fail: bit_set[Gfx_Fail_Step]
	// The same, on the first attempt only: the retry on WARP then succeeds.
	g_startup_test_fail_first: bit_set[Gfx_Fail_Step]
	// What the retry released (gfxfailtest): the first device, held one more
	// reference so its count can be read at the end; how many text and shapes
	// objects went; the face generation before the retry.
	Startup_Test_Retry :: struct {
		held:     rawptr,
		text_n:   int,
		quads_n:  int,
		face_gen: u64,
	}
	g_startup_test_retry: Startup_Test_Retry
}

// The device, the swap chain, the text and the quad pipelines, in that order.
// A later step that fails on a hardware device is tried once more on WARP: a
// driver that makes a device but cannot run our shaders is exactly the broken
// machine the software rung is for.
startup_graphics :: proc(window: ^plat.Window) -> (gfx: plat.Gfx, text: plat.Text, quads: plat.Quad_Pipeline, fail: Gfx_Fail) {
	faces := false
	for attempt in 0 ..< 2 {
		fail = startup_graphics_try(window, &gfx, &text, &quads, &faces, attempt)
		if attempt == 1 {fail.retried_warp = true}
		// No faces is DirectWrite, not the device: WARP would not help.
		if fail.step == .None || fail.step == .Device || gfx.how != .Hardware || attempt == 1 || (fail.step == .Text && !faces) {break}
		base.log_warn("gfx: start-up step %v failed on the hardware device (0x%X); trying the software device", fail.step, u32(fail.hr))
		// As device_recover does: the first attempt's pipeline objects hold
		// references to its device, so they go first, then the chain, flushed,
		// then the device. The DirectWrite faces are not device objects: the
		// retry keeps them rather than loading (and leaking) a second set.
		when NEWTPAD_TESTS {g_startup_test_retry = {held = plat.gfx_test_hold_device(&gfx), face_gen = plat.text_face_gen(&text)}}
		tn := plat.text_device_release(&text)
		qn := plat.quads_release(&quads)
		plat.gfx_release_for_new(&gfx)
		when NEWTPAD_TESTS {g_startup_test_retry.text_n, g_startup_test_retry.quads_n = tn, qn}
		gfx = {}
		plat.gfx_force_software(true)
	}
	return
}

@(private = "file")
startup_graphics_try :: proc(window: ^plat.Window, gfx: ^plat.Gfx, text: ^plat.Text, quads: ^plat.Quad_Pipeline, faces: ^bool, attempt: int) -> (fail: Gfx_Fail) {
	when NEWTPAD_TESTS {
		hooks := g_startup_test_fail
		if attempt == 0 {hooks += g_startup_test_fail_first}
	}
	step: plat.Gfx_Init_Step
	hr: i32
	gfx^, step, hr = plat.gfx_init_ex(window)
	fail.hr_hardware, fail.hr_warp = gfx.hr_hardware, gfx.hr_warp
	fail.tried_hardware, fail.tried_warp = gfx.tried_hardware, gfx.tried_warp
	switch step {
	case .None:
	case .Device:
		fail.step, fail.hr = .Device, hr
		return
	case .Swap_Chain:
		fail.step, fail.hr = .Swap_Chain, hr
		return
	}
	perf_mark("start: gfx_init")
	tok, qok: bool
	// text_init's two halves, so the retry keeps the faces (startup_graphics).
	if !faces^ {
		faces^ = plat.text_load_faces(text)
		if !faces^ {
			fail.step = .Text
			return
		}
	}
	tok = plat.text_device_restore(gfx, text)
	when NEWTPAD_TESTS {if .Text in hooks {tok = false}}
	if !tok {
		fail.step = .Text
		return
	}
	perf_mark("start: text_init")
	quads^, qok = plat.quads_init(gfx)
	when NEWTPAD_TESTS {if .Quads in hooks {qok = false}}
	if !qok {
		fail.step = .Quads
		return
	}
	perf_mark("start: quads_init")
	return
}

// The user's words for a step (the message's last line and the log).
startup_graphics_step_name :: proc(step: Gfx_Fail_Step) -> string {
	switch step {
	case .None: return "none"
	case .Device: return "device"
	case .Swap_Chain: return "swap chain"
	case .Text: return "text"
	case .Quads: return "shapes"
	}
	return "?"
}

// The message box's text ([D2]). The log path is written as `%APPDATA%`, never
// expanded: the expanded form names the user's account (CRASH-06's rule), and
// this text may be pasted into a support mail. Nothing in it is read from disk.
startup_graphics_message :: proc(fail: Gfx_Fail, allocator := context.temp_allocator) -> string {
	what: string
	switch fail.step {
	case .None, .Device:
		what = "Newtpad cannot start: Windows did not give it a graphics device (Direct3D 11), not even the software one."
	case .Swap_Chain:
		what = "Newtpad cannot start: it could not connect its window to the graphics device."
	case .Text, .Quads:
		what = "Newtpad cannot start: it could not set up drawing on the graphics device."
	}
	hr := fail.hr
	if fail.step == .Device {hr = fail.hr_warp if fail.tried_warp else fail.hr_hardware}
	// Text and shapes have no HRESULT to give; "error 0x00000000" would read as
	// "no error".
	code := fmt.tprintf(", error 0x%08X", u32(hr)) if hr != 0 else ""
	return fmt.aprintf(
		"%s\n\nYour files and your saved Newtpad tabs were not touched.\n\nRestarting Windows or updating the graphics driver can help. Details are in the log: %%APPDATA%%\\Newtpad\\logs\\newtpad.log\n(step: %s%s)",
		what,
		startup_graphics_step_name(fail.step),
		code,
		allocator = allocator,
	)
}

// --- software drawing: told once, and always in About -------

GFX_SOFTWARE_NOTE :: "Newtpad is drawing without graphics acceleration (normal over Remote Desktop). Scrolling large files may be slower."

// About's Graphics line for this device: the adapter's name, and "software, no
// graphics acceleration" when it is (the WARP rung, or a .HARDWARE request that
// landed on the Basic Render Driver over Remote Desktop).
gfx_about_set :: proc(app: ^App, gfx: ^plat.Gfx) {
	name := plat.gfx_adapter_name(gfx)
	if name == "" {name = "Unknown graphics adapter"}
	s := fmt.bprintf(app.gfx_about[:], "%s (software, no graphics acceleration)" if gfx.software else "%s", name)
	app.gfx_about_len = len(s)
}

gfx_about_text :: proc(app: ^App) -> string {return string(app.gfx_about[:app.gfx_about_len])}

// The first time Newtpad ever draws in software, one note; the flag in
// settings.txt keeps it from coming back. Called after the first present (the
// window is on screen) and after a device recovery. Returns whether it showed now.
//
// It is a one-time note (notice_is_once): another notice showing (a file that
// could not be opened, a recovered crash, an Error) is not replaced, and this one
// waits behind it in the queue; no ordinary notice replaces it once shown. The
// flag is recorded when it is shown (notice_show -> gfx_note_recorded), so a note
// still waiting when the window closes comes back at the next start.
gfx_software_note :: proc(app: ^App, gfx: ^plat.Gfx) -> bool {
	if !gfx.software || app.settings.gfx_note_shown {return false}
	if notice_pending(app, .Gfx_Software) {return false} // a recovery while it waits
	notice_post(app, GFX_SOFTWARE_NOTE, .Info, .Gfx_Software)
	return app.notice_id == .Gfx_Software
}

// The note is on screen: remember it, in this window and in settings.txt.
gfx_note_recorded :: proc(app: ^App) {
	if app.settings.gfx_note_shown {return}
	app.settings.gfx_note_shown = true
	settings_save_note_shown()
}

// Write the one key, over what is on disk now: this window's copy of the other
// settings may be older (a torn-off window, or another window that changed one
// since), and the note is no reason to put them back.
settings_save_note_shown :: proc() -> bool {
	s := settings_load()
	s.gfx_note_shown = true
	return settings_save(s)
}

// --- a device lost while Newtpad runs -----
//
// A driver update, a hung GPU anywhere on the system (TDR), an eGPU unplugged,
// a Remote Desktop session that changes the adapter: before D3 each of these
// saved the session and closed Newtpad. Now the frame loop makes the device and
// everything on it again and keeps going, the tabs as they were. A device that
// keeps failing is bounded: the third loss inside 30 s moves to software drawing,
// and three more there give up into the old save-and-close. From software it goes back
// to the card once (gfx_hardware_again).

GFX_LOSS_WINDOW :: 30 * time.Second
GFX_LOSS_LIMIT :: 3

Gfx_Loss_Action :: enum u8 {
	Recover, // make the device again, the same ladder
	Recover_Software, // the third loss in GFX_LOSS_WINDOW: make it again on WARP
	Give_Up, // three losses in the window on software too: save and close
}

// The last losses, oldest first.
Gfx_Losses :: struct {
	at:         [GFX_LOSS_LIMIT]time.Tick,
	n:          int,
	hard:       bool, // this run has drawn with a graphics card
	again:      bool, // ...and has tried to go back to one
	asked:      time.Tick, // when the list of cards was last looked at
	changed_at: time.Tick, // and when it last changed
}

// Drawing moved from the card to software. When the list of graphics cards has changed and
// then stayed the same for this long, the driver update that took the card away is over.
GFX_AGAIN_QUIET :: 10 * time.Second

// Every frame: back to the graphics card, once in a run, when it is there again. The device is
// marked as lost, and the recovery that follows in the same frame goes to the card, or stays
// in software when that fails. Never when software was asked for from outside
// (NEWTPAD_GFX), for then this run had no card.
gfx_hardware_again :: proc(gfx: ^plat.Gfx, l: ^Gfx_Losses, now: time.Tick) {
	if !gfx.software {
		l.hard = true
		return
	}
	if !l.hard || l.again || time.tick_diff(l.asked, now) < time.Second {return}
	l.asked = now
	if plat.gfx_adapters_changed() {l.changed_at = now}
	if l.changed_at == {} || time.tick_diff(l.changed_at, now) < GFX_AGAIN_QUIET {return}
	base.log_info("gfx: the list of graphics cards changed; trying the card again")
	l.again, l.n = true, 0
	plat.gfx_force_software(false)
	plat.gfx_force_lost(gfx)
}

// Record a loss at `now` and say what to do. Pure (no device): devicelosttest
// drives it with a clock of its own. `software` is whether software drawing is
// already forced (NEWTPAD_GFX=software, or an earlier Recover_Software).
gfx_loss_decide :: proc(l: ^Gfx_Losses, now: time.Tick, software: bool) -> Gfx_Loss_Action {
	k := 0
	for i in 0 ..< l.n {
		if time.tick_diff(l.at[i], now) < GFX_LOSS_WINDOW {
			l.at[k] = l.at[i]
			k += 1
		}
	}
	l.n = k
	if l.n == GFX_LOSS_LIMIT {
		copy(l.at[:], l.at[1:])
		l.n -= 1
	}
	l.at[l.n] = now
	l.n += 1
	if l.n < GFX_LOSS_LIMIT {return .Recover}
	if software {return .Give_Up}
	l.n = 0 // software drawing starts its own count
	return .Recover_Software
}

when NEWTPAD_TESTS {
	// The driven torn-off case: recovery off, so the loss takes the save-and-close
	// path (spec tests, "force lost with recovery disabled by test hook").
	g_test_no_recover: bool
	// Frames the loop drew at once after a recovery, skipping its idle wait for
	// that reason alone (redraw_now; the driver's state.window reports it).
	g_test_recover_redraws: int
}

// Make the device and everything on it again. False: it could not, and `gfx` is
// left lost; the caller saves and closes, as before D3. Every device object the
// program holds goes through here: the text pipeline (its DirectWrite faces and
// caches are not device objects and stay), the shapes pipeline, the preview's
// image pipeline and textures (decoded again when next drawn).
device_recover :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, quads: ^plat.Quad_Pipeline, action: Gfx_Loss_Action) -> bool {
	t0 := base.tick()
	reason := plat.gfx_lost_reason(gfx) // before the device is released
	when NEWTPAD_TESTS {
		if g_test_no_recover {
			base.log_warn("gfx: device lost (%s); recovery off (test)", reason)
			return false
		}
	}
	if action == .Give_Up {
		base.log_error("gfx: device lost (%s), %d times in %ds; giving up", reason, GFX_LOSS_LIMIT, int(GFX_LOSS_WINDOW / time.Second))
		return false
	}
	if action == .Recover_Software {
		base.log_warn("gfx: device lost %d times in %ds; drawing in software", GFX_LOSS_LIMIT, int(GFX_LOSS_WINDOW / time.Second))
		plat.gfx_force_software(true)
	}
	md_images_device_lost()
	plat.text_device_release(text)
	plat.quads_release(quads)
	ok := plat.gfx_recover(gfx)
	if !ok && !plat.gfx_software_requested() {
		// A device that cannot take a swap chain: WARP, as at start-up.
		base.log_warn("gfx: recovery on %s failed; trying the software device", plat.gfx_adapter_name(gfx))
		plat.gfx_force_software(true)
		ok = plat.gfx_recover(gfx)
	}
	ok = ok && plat.text_device_restore(gfx, text)
	if ok {quads^, ok = plat.quads_init(gfx)}
	if !ok {
		base.log_error("gfx: device lost (%s); recovery failed", reason)
		plat.gfx_force_lost(gfx)
		return false
	}
	buf: [256]u8
	base.log_info("gfx: device lost (%s), recovered on %s in %.1f ms", reason, plat.gfx_describe(gfx, buf[:]), time.duration_milliseconds(time.tick_since(t0)))
	gfx_about_set(app, gfx)
	gfx_software_note(app, gfx)
	return true
}

// Say why, and give the exit code main must leave with. Runs BEFORE any session
// is read or written (session restore is later in main), which is what makes the
// message's promise true: nothing of the user's has been touched.
startup_graphics_fail :: proc(fail: Gfx_Fail) -> int {
	base.log_error(
		"gfx: cannot start; step %s, error 0x%X; tried hardware=%v 0x%X, warp=%v 0x%X%s",
		startup_graphics_step_name(fail.step),
		u32(fail.hr),
		fail.tried_hardware,
		u32(fail.hr_hardware),
		fail.tried_warp,
		u32(fail.hr_warp),
		"; retried on warp" if fail.retried_warp else "",
	)
	plat.message_error(nil, startup_graphics_message(fail))
	return STARTUP_GFX_EXIT
}
