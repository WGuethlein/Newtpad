// Layer: platform -- the end of the process. A hard exit, and a watchdog on the
// teardown before it.
//
// THE BUG THIS FILE EXISTS FOR. The owner's installed
// v0.124.0 was closed at 8:47 PM. Its log ends with "Newtpad exiting" and its
// session was saved -- main() ran to its last defer. The PROCESS stayed for 21
// hours: one thread left, in a wait, about 1000 handles, no window. So the hang
// was after main: in the C runtime's exit / ExitProcess / DLL detach (the D3D11
// and DXGI unload lives there, see window_hide). The hidden window still carried
// the primary mark, so every later launch handed over to it and exited: Newtpad
// could not be opened until the ghost was ended by hand.
//
// Nothing in that phase is ours and nothing in it is needed: by the time main
// returns the session is saved and the log is flushed and closed. So the product
// does not run it.
package platform

import "base:intrinsics"
import win "core:sys/windows"
import base "src:base"

// End this process NOW, from inside. No C runtime atexit, no DLL_PROCESS_DETACH,
// no @(fini) -- on purpose: that is the phase that hung (above). The kernel
// closes every handle and frees every page, the same as for any ended process.
// Only call it when all user data is on disk.
@(optimization_mode = "favor_size")
process_exit_hard :: proc "contextless" (code: u32) {
	// exittest.py's control: with the hard exit off, the after-main hang below
	// must keep the process alive, or the test proves nothing.
	when NEWTPAD_TESTS {if exit_test_env_is("NEWTPAD_TEST_EXIT_SOFT", "1") {return}}
	exit_restart_fire()
	win.TerminateProcess(win.GetCurrentProcess(), code)
	for {win.Sleep(win.INFINITE)} // TerminateProcess on ourselves does not return
}

// --- the restart after an update ----------------
//
// "Restart now" arms this and then closes the window the ordinary way: hot exit
// saves every tab. The successor is started HERE, in process_exit_hard -- the one
// exit every GUI run takes, the teardown watchdog's included -- after every defer
// of main, so the session is on disk. The single-instance mutex is let go first,
// so the new process claims it and is the primary that restores the session. It
// gets no arguments. Nothing else is ended: this process ends itself, as always.

@(private = "file")
restart_cmd: [1100]u16
@(private = "file")
restart_armed: bool // atomic: the main thread and the teardown watchdog can both reach the exit

// Arm the restart with the exe to start. False (nothing armed) on a path that
// does not fit, or in a driven process (the driver must never start a product
// process) -- but for a test that asks for it, which gets the driven process again,
// with its own command line. Main thread.
@(optimization_mode = "favor_size")
exit_restart_arm :: proc(exe: string) -> bool {
	cmd := ""
	when NEWTPAD_TESTS {
		if g_drive.on {
			if !exit_test_env_is("NEWTPAD_TEST_RESTART", "1") {return false}
			args := command_line_args(context.temp_allocator)
			cmd = cmdline_quote(exe, args[1:])
		}
	}
	if !base.program_path_ok(exe) {return false} // process_spawn's rule
	if cmd == "" {cmd = cmdline_quote(exe, nil)}
	w := win.utf8_to_utf16(cmd, context.temp_allocator)
	if len(w) + 1 > len(restart_cmd) {return false}
	copy(restart_cmd[:], w)
	restart_cmd[len(w)] = 0
	intrinsics.atomic_store(&restart_armed, true)
	return true
}

exit_restart_waits :: proc() -> bool {return intrinsics.atomic_load(&restart_armed)}
exit_restart_disarm :: proc() {intrinsics.atomic_store(&restart_armed, false)}

when NEWTPAD_TESTS {
	// updateapplytest: the command line an armed restart would run, "" when none.
	exit_restart_command_for_test :: proc() -> string {
		if !intrinsics.atomic_load(&restart_armed) {return ""}
		n := 0
		for restart_cmd[n] != 0 {n += 1}
		s, _ := win.utf16_to_utf8(restart_cmd[:n], context.temp_allocator)
		return s
	}
}

@(private = "file")
exit_restart_fire :: proc "contextless" () {
	// Test and clear in ONE step: the main thread
	// and the 10 s watchdog can both call process_exit_hard, and two successors
	// must never start.
	if !intrinsics.atomic_exchange(&restart_armed, false) {return}
	instance_release()
	// The main store's lock is not let go here: main.odin did, with the hot-exit
	// save (session_release_main_store), which every exit path runs before this
	// one -- "Restart now" closes the window the ordinary way. One release per
	// exit path; exittest.py holds it (the lock is free during a teardown hang).
	si: win.STARTUPINFOW
	si.cb = size_of(si)
	pi: win.PROCESS_INFORMATION
	if win.CreateProcessW(nil, cstring16(&restart_cmd[0]), nil, nil, win.FALSE, 0, nil, nil, &si, &pi) {
		win.CloseHandle(pi.hThread)
		win.CloseHandle(pi.hProcess)
	}
}

// The exit code of a process its teardown watchdog had to end. Not 0, so the
// test (tools/drive/exittest.py) can tell the watchdog from a normal exit.
EXIT_WATCHDOG_CODE :: u32(0x4E57_0D06)

// How long the teardown may take before the watchdog ends the process. Measured
// teardown is 46-80 ms inside main (window_hide); 10 s is not a tuning value, it
// is "this is not coming back".
EXIT_WATCHDOG_MS :: u32(10_000)

// Arm the teardown watchdog: a thread that sleeps `ms`, then ends the process.
// For a hang INSIDE main's teardown (a thread join, a watcher stop) -- the part
// process_exit_hard cannot cover because main never reaches it. Start it only
// after the exit-path session save. Never joined, never stopped: a teardown that
// finishes ends the process and the thread with it.
exit_watchdog_start :: proc(ms: u32 = EXIT_WATCHDOG_MS) {
	n := ms
	when NEWTPAD_TESTS {
		// The test's own, shorter N (exittest.py). Digits only.
		buf: [16]u16
		got := win.GetEnvironmentVariableW(win.L("NEWTPAD_TEST_WATCHDOG_MS"), &buf[0], u32(len(buf)))
		if got > 0 && int(got) < len(buf) {
			v: u32
			valid := true
			for c in buf[:got] {
				if c < '0' || c > '9' {valid = false; break}
				v = v * 10 + u32(c - '0')
			}
			if valid && v > 0 {n = v}
		}
	}
	h := win.CreateThread(nil, 64 * 1024, exit_watchdog_thread, rawptr(uintptr(n)), 0, nil)
	if h != nil {win.CloseHandle(h)} // the thread runs on; only our handle goes
}

@(private = "file")
exit_watchdog_thread :: proc "system" (param: rawptr) -> win.DWORD {
	win.Sleep(win.DWORD(uintptr(param)))
	process_exit_hard(EXIT_WATCHDOG_CODE)
	return 0
}

when NEWTPAD_TESTS {
	// The two hangs of the project notes, on demand, so exittest.py can prove each
	// guard. NEWTPAD_TEST_EXIT_HANG = "teardown": main calls this right after it
	// arms the watchdog, and it never returns. = "after_main": the @(fini) below
	// never returns -- it runs after main() has returned, where the real hang was.
	// Not in a release exe.
	exit_test_hang :: proc "contextless" (stage: string) {
		if !exit_test_env_is("NEWTPAD_TEST_EXIT_HANG", stage) {return}
		for {win.Sleep(win.INFINITE)}
	}

	// Is environment variable `name` (ASCII) set to exactly `want` (ASCII)?
	// Contextless and allocation-free: it runs after main, in @(fini).
	@(private = "file")
	exit_test_env_is :: proc "contextless" (name, want: string) -> bool {
		wname: [64]u16
		if len(name) >= len(wname) {return false}
		for i in 0 ..< len(name) {wname[i] = u16(name[i])}
		buf: [32]u16
		got := win.GetEnvironmentVariableW(cstring16(&wname[0]), &buf[0], u32(len(buf)))
		if got == 0 || int(got) != len(want) {return false}
		for i in 0 ..< int(got) {
			if buf[i] != u16(want[i]) {return false}
		}
		return true
	}

	@(fini, private = "file")
	exit_test_fini :: proc "contextless" () {
		exit_test_hang("after_main")
	}
}
