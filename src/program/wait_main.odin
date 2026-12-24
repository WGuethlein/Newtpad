// Layer: program -- `newtpad --wait <file>...`: this process ends when the files are closed
// in the window, so that Git and other programs can use Newtpad as their editor.
//
//   git config --global core.editor "newtpad --wait"
//
// The files open as tabs of the window in use, and this process stays, with no window of its
// own (platform/wait.odin has the signal, waited.odin the window's side). With no Newtpad open
// it starts one, in the normal way. It opens a window of its own for the files only when the
// one in use cannot take them: an older version, one that does not answer, or one that does
// not run as administrator while this process does.
//
// THE EXIT CODE IS WHAT THE CALLER GOES BY. Git takes every code but 0 as "the editor failed"
// and stops. So 0 is given in one case only: every file on the disk is what the person left
// in its tab.
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

WAIT_ARG :: "--wait"
// A Newtpad that was started for a waiting process, as the last argument. Its first tab is the
// file, and it closes when the file is done and nothing else is open (waits_frame).
WAIT_STARTED_ARG :: "--started-by-wait"

WAIT_DONE :: 0
WAIT_STOPPED :: 1 // the text was not saved, or Newtpad ended before the file was closed
WAIT_USAGE :: 2
WAIT_NOT_OPENED :: 3

g_wait_started: bool

// main.odin's one call, on the command line as it came. `--wait` does not come back.
@(optimization_mode = "favor_size")
wait_args :: proc(args: []string) -> []string {
	if len(args) > 1 && args[1] == WAIT_ARG {plat.process_exit_hard(wait_main(args[2:]))}
	if len(args) > 1 && args[len(args) - 1] == WAIT_STARTED_ARG {
		g_wait_started = true
		return args[:len(args) - 1]
	}
	return args
}

// How long a window that is open may take to answer, and one that was started for this.
WAIT_ANSWER_MS :: u32(3000)
WAIT_START_MS :: u32(30_000)
WAIT_PAYLOAD_MAX :: 3 * plat.OPEN_PATH_MAX

@(optimization_mode = "favor_size")
wait_main :: proc(files: []string) -> u32 {
	git := plat.env_text("GIT_EXEC_PATH") != "" // Git sets it for every program that it starts
	plat.wait_console_join()
	when NEWTPAD_TESTS {plat.wait_test_begin()}
	names := 0
	for f in files {if f != "" {names += 1}}
	if names == 0 {
		fmt.eprintln("Newtpad: name a file after --wait, for example: newtpad --wait notes.txt")
		return WAIT_USAGE
	}
	plat.env_path_absolute("NEWTPAD_SESSION_DIR")
	tail := wait_payload_files(files, git)
	if len(tail) + 100 > WAIT_PAYLOAD_MAX {
		fmt.eprintln("Newtpad: too many files for one --wait.")
		return WAIT_USAGE
	}

	child: plat.Wait_Child
	t0 := base.tick()
	since :: proc(t: time.Tick) -> f64 {return time.duration_milliseconds(time.tick_since(t))}
	for starts := 0; true; {
		if h := plat.wait_window_main(); h != nil {
			if plat.wait_window_weaker(h) {break}
			own := child.h != nil && plat.wait_window_pid(h) == child.pid
			if code, taken := wait_in(h, tail, WAIT_START_MS if own else WAIT_ANSWER_MS); taken {return code}
			if own {return wait_failed()}
			break
		}
		if child.h != nil {
			if code, ended := plat.wait_child_ended(child); ended {
				// 0: another one was faster, and its window comes. Anything else: it cannot start.
				if code != 0 {return wait_failed()}
				plat.wait_child_free(&child)
				t0 = base.tick()
			}
		} else if !plat.instance_elsewhere() {
			if starts == 3 {return wait_failed()}
			starts += 1
			ok: bool
			if child, ok = plat.wait_start({WAIT_STARTED_ARG}); !ok {return wait_failed()}
			t0 = base.tick()
		}
		// (One that is open and has no window is on its way in or out.)
		if since(t0) > f64(WAIT_START_MS if child.h != nil else WAIT_ANSWER_MS) {
			if child.h != nil {return wait_failed()}
			break
		}
		time.sleep(10 * time.Millisecond)
	}

	// A window of its own, as Ctrl+Shift+N opens one.
	at := fmt.tprintf("%d", plat.WINDOW_POS_DEFAULT)
	ok: bool
	if child, ok = plat.wait_start({"--detach", at, at, "1280", "720", "", WAIT_STARTED_ARG}); !ok {return wait_failed()}
	t0 = base.tick()
	for since(t0) < f64(WAIT_START_MS) {
		if _, ended := plat.wait_child_ended(child); ended {break}
		if h := plat.wait_window_of(child.pid); h != nil {
			if code, taken := wait_in(h, tail, WAIT_START_MS); taken {return code}
			break
		}
		time.sleep(10 * time.Millisecond)
	}
	return wait_failed()
}

@(private = "file")
wait_failed :: proc() -> u32 {
	fmt.eprintln("Newtpad could not open a window for the file.")
	return WAIT_STOPPED
}

// Give the files to that window and wait. `taken` false: it did not take them.
@(private = "file")
@(optimization_mode = "favor_size")
wait_in :: proc(h: rawptr, tail: string, timeout_ms: u32) -> (code: u32, taken: bool) {
	ask, ok := plat.wait_ask_begin()
	if !ok {return}
	defer plat.wait_ask_end(&ask)
	if !plat.wait_ask(&ask, h, wait_payload(ask.token, plat.process_id(), tail), timeout_ms) {return}
	a, answered := plat.wait_answer(&ask)
	if !answered {
		fmt.eprintln("Newtpad ended before the file was closed.")
		return WAIT_STOPPED, true
	}
	switch a {
	case .Done:
	case .Not_Saved:
		fmt.eprintln("The text was not saved in Newtpad.")
		return WAIT_STOPPED, true
	case .Not_Opened:
		fmt.eprintln("Newtpad could not open the file.")
		return WAIT_NOT_OPENED, true
	}
	return WAIT_DONE, true
}

// --- what goes to the window -----------------------------------------------------------
//
// Lines, because no path has a line break in it:
//     <WAIT_MARK><token> / <process number> / git, or nothing / a path / a path ...

@(private = "file")
wait_payload_files :: proc(files: []string, git: bool) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "git" if git else "")
	for f in files {
		if f == "" {continue}
		strings.write_byte(&b, '\n')
		// Whole: the window has another current folder.
		strings.write_string(&b, plat.path_absolute(f))
	}
	return strings.to_string(b)
}

wait_payload :: proc(token: string, pid: u32, tail: string) -> string {
	return fmt.tprintf("%c%s\n%d\n%s", rune(plat.WAIT_MARK), token, pid, tail)
}

Wait_Request :: struct {
	token: string,
	pid:   u32,
	git:   bool,
	files: []string, // temp
}

wait_request_read :: proc(entry: string) -> (r: Wait_Request, ok: bool) {
	if len(entry) == 0 || entry[0] != plat.WAIT_MARK {return}
	lines := strings.split_lines(entry[1:], context.temp_allocator)
	if len(lines) < 4 || lines[0] == "" {return}
	pid := 0
	for c in lines[1] {
		if c < '0' || c > '9' || pid > int(max(u32)) {return}
		pid = pid * 10 + int(c - '0')
	}
	if pid == 0 || pid > int(max(u32)) {return}
	return {lines[0], u32(pid), lines[2] == "git", lines[3:]}, true
}
