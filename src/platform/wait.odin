// Layer: platform -- `newtpad --wait <file>`: a process that ends when a file is closed in
// the window (program/wait_main.odin), and what the window knows about it (program/waited.odin).
//
// THE TWO SHARE THREE EVENTS, one for each answer, with a random name that goes to the window
// with the paths (WM_COPYDATA, WAIT_REQUEST). Each side also waits for the end of the other:
// a window that crashes or is killed ends the wait, and a wait that is ended (Ctrl+C) takes
// the line above the text away. Nothing is polled and nothing is left on the disk.
//
// The names are made new for every attempt. A window that did not answer in time can still
// find the request in its queue later: the events of that attempt are gone then, and it
// drops the request (waiter_open).
package platform

import fmt "src:say"
import base "src:base"
import win "core:sys/windows"

// Payload tag of the hand-over by a process that waits ('NEWW'). A Newtpad from before it
// answers 0, which means "not taken".
WAIT_REQUEST :: win.ULONG_PTR(0x4E455757)

// The first byte of such an entry in the queue of files to open. No path has it.
WAIT_MARK :: u8(1)

// What the window says when the last file is closed.
Wait_Answer :: enum u8 {
	Done, // each file on the disk is what the person left in the tab
	Not_Saved, // text was thrown away, or saved somewhere else
	Not_Opened, // a file could not be opened
}

foreign import kernel32_wait "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32_wait {
	OpenEventW :: proc(access: win.DWORD, inherit: win.BOOL, name: win.wstring) -> win.HANDLE ---
}

@(private = "file")
SYNCHRONIZE :: 0x0010_0000
@(private = "file")
EVENT_MODIFY_STATE :: 0x0002

@(private = "file")
wait_event_name :: proc(token: string, a: Wait_Answer) -> win.wstring {
	return win.utf8_to_wstring(fmt.tprintf("Local\\NewtpadWait-%s-%d", token, int(a)))
}

// --- the process that waits -----------------------------------------------------------

Wait_Ask :: struct {
	token: string, // temp
	ev:    [Wait_Answer]win.HANDLE,
	owner: win.HANDLE, // the process of the window
}

Wait_Child :: struct {
	h:   win.HANDLE,
	pid: u32,
}

// Take part in the console of the caller, if it has one. The exe has none of its own, so
// Ctrl+C there would not reach it, and it would go on waiting. Its messages go there too.
wait_console_join :: proc() {
	win.AttachConsole(max(win.DWORD)) // ATTACH_PARENT_PROCESS; fails for a console build, which has it
	win.SetConsoleCtrlHandler(nil, win.FALSE) // a caller can have told its children to ignore Ctrl+C
	// 1 AND NOT WINDOWS' OWN CODE FOR CTRL+C. Git runs its editor through a shell, and that
	// shell made 0 of 0xC000013A: Git took the editor for done, and amended the commit with
	// the old message. In the window of Git Bash the shell itself ends by a signal, and Git goes
	// on whatever this code is, as with every editor (the project notes has the limit).
	win.SetConsoleCtrlHandler(proc "system" (event: win.DWORD) -> win.BOOL {
		win.TerminateProcess(win.GetCurrentProcess(), 1)
		return true
	}, win.TRUE)
}

wait_ask_begin :: proc() -> (w: Wait_Ask, ok: bool) {
	r: [2]u64
	// NOT RtlGenRandom: advapi32 hands that name on to cryptbase.dll, and Windows looks for it
	// while it loads the exe, in the exe's own folder first (dllplanttest.py; dllsearch.odin).
	if win.BCryptGenRandom(nil, (^u8)(&r), size_of(r), win.BCRYPT_USE_SYSTEM_PREFERRED_RNG) != 0 {return}
	w.token = fmt.tprintf("%x%x", r[0], r[1])
	for a in Wait_Answer {
		w.ev[a] = win.CreateEventW(nil, win.TRUE, win.FALSE, wait_event_name(w.token, a))
		if w.ev[a] == nil {
			wait_ask_end(&w)
			return
		}
	}
	return w, true
}

wait_ask_end :: proc(w: ^Wait_Ask) {
	for h in w.ev {if h != nil {win.CloseHandle(h)}}
	if w.owner != nil {win.CloseHandle(w.owner)}
	w^ = {}
}

// The main window of this user's Newtpad, or nil.
wait_window_main :: proc() -> rawptr {return rawptr(instance_find_primary_in(wait_class()))}

// The window of that process, or nil: it has none yet.
wait_window_of :: proc(pid: u32) -> rawptr {
	wc := win.utf8_to_wstring(wait_class())
	for h := FindWindowExW(nil, nil, wc, nil); h != nil; h = FindWindowExW(nil, h, wc, nil) {
		if wait_window_pid(rawptr(h)) == pid {return rawptr(h)}
	}
	return nil
}

wait_window_pid :: proc(h: rawptr) -> u32 {
	pid: win.DWORD
	win.GetWindowThreadProcessId(win.HWND(h), &pid)
	return u32(pid)
}

@(private = "file")
wait_class :: proc() -> string {
	when NEWTPAD_TESTS {if wait_test_ns != "" {return fmt.tprintf("%s.drive.%s", WINDOW_CLASS, wait_test_ns)}}
	return window_class_name()
}

when NEWTPAD_TESTS {
	// waittest.py: the wait goes to the driven window of this namespace, which is never
	// brought to the front, and no Newtpad is started for it.
	wait_test_ns: string
	wait_test_begin :: proc() {
		wait_test_ns = env_text("NEWTPAD_TEST_WAIT_NS", context.allocator)
		if wait_test_ns != "" {instance_test_mutex = fmt.aprintf("Local\\NewtpadSingleInstance.drive.%s", wait_test_ns)}
	}
}

// Does this process run as administrator, and that of the window not? Then the window cannot
// save what the caller may write, and its owner was not asked whether it may.
wait_window_weaker :: proc(h: rawptr) -> bool {
	mine, _ := process_elevated(win.GetCurrentProcess())
	if !mine {return false}
	p := win.OpenProcess(win.PROCESS_QUERY_LIMITED_INFORMATION, win.FALSE, wait_window_pid(h))
	if p == nil {return true}
	defer win.CloseHandle(p)
	its, known := process_elevated(p)
	return !known || !its
}

@(private = "file")
process_elevated :: proc(p: win.HANDLE) -> (on, known: bool) {
	t: win.HANDLE
	if !win.OpenProcessToken(p, win.TOKEN_QUERY, &t) {return}
	defer win.CloseHandle(t)
	v, n: win.DWORD
	if !win.GetTokenInformation(t, .TokenElevation, &v, size_of(v), &n) {return}
	return v != 0, true
}

// Ask the window to open the files. True: it has the request, and tells the events. The window
// comes to the front as for any file that another program opens.
wait_ask :: proc(w: ^Wait_Ask, h: rawptr, payload: string, timeout_ms: u32) -> bool {
	hwnd, pid := win.HWND(h), wait_window_pid(h)
	// First: when the window goes from here on, this handle tells it.
	w.owner = win.OpenProcess(SYNCHRONIZE, win.FALSE, pid)
	if w.owner == nil {return false}
	AllowSetForegroundWindow(pid)
	b := transmute([]u8)payload
	cds := win.COPYDATASTRUCT{dwData = WAIT_REQUEST, cbData = win.DWORD(len(b)), lpData = raw_data(b)}
	if answered, res := instance_ask(hwnd, win.WM_COPYDATA, win.LPARAM(uintptr(&cds)), timeout_ms); !answered || res == 0 {return false}
	when NEWTPAD_TESTS {if wait_test_ns != "" {return true}}
	if bool(win.IsIconic(hwnd)) {win.ShowWindow(hwnd, win.SW_RESTORE)}
	win.SetForegroundWindow(hwnd)
	return true
}

when NEWTPAD_TESTS {
	// waittest: what the window has said so far, without a wait.
	wait_told :: proc(w: ^Wait_Ask) -> (a: Wait_Answer, told: bool) {
		for h, k in w.ev {if h != nil && win.WaitForSingleObject(h, 0) == win.WAIT_OBJECT_0 {return k, true}}
		return
	}
}

// Until the window answers, or its process ends: ok = false.
wait_answer :: proc(w: ^Wait_Ask) -> (a: Wait_Answer, ok: bool) {
	hs := [4]win.HANDLE{w.ev[.Done], w.ev[.Not_Saved], w.ev[.Not_Opened], w.owner}
	// (With more than one of them true it gives the first, so an answer comes before the end.)
	i := win.WaitForMultipleObjects(len(hs), &hs[0], win.FALSE, win.INFINITE)
	if i >= win.DWORD(len(Wait_Answer)) {return}
	return Wait_Answer(i), true
}

// Start a Newtpad for the file. It gets none of this process's handles: a program that reads
// the output of the caller would wait until the window is closed. Nor should it end with the
// terminal, where that is allowed.
wait_start :: proc(args: []string) -> (c: Wait_Child, ok: bool) {
	when NEWTPAD_TESTS {if wait_test_ns != "" {return}}
	exe := exe_path()
	if !base.program_path_ok(exe) {return} // process_spawn's rule
	si := win.STARTUPINFOW{cb = size_of(win.STARTUPINFOW)}
	pi: win.PROCESS_INFORMATION
	cmd := cmdline_quote(exe, args)
	for flags in ([2]win.DWORD{win.CREATE_BREAKAWAY_FROM_JOB, 0}) {
		if win.CreateProcessW(nil, win.utf8_to_wstring(cmd), nil, nil, win.FALSE, flags, nil, nil, &si, &pi) {
			win.CloseHandle(pi.hThread)
			return {pi.hProcess, u32(pi.dwProcessId)}, true
		}
	}
	return
}

// Has it ended, and with which code?
wait_child_ended :: proc(c: Wait_Child) -> (code: u32, ended: bool) {
	if win.WaitForSingleObject(c.h, 0) == win.WAIT_TIMEOUT {return}
	v: win.DWORD
	win.GetExitCodeProcess(c.h, &v)
	return u32(v), true
}

wait_child_free :: proc(c: ^Wait_Child) {
	if c.h != nil {win.CloseHandle(c.h)}
	c^ = {}
}

// --- the window -----------------------------------------------------------------------

Waiter :: struct {
	ev:   [Wait_Answer]win.HANDLE,
	life: win.HANDLE, // the process
}

// The other side of wait_ask. False: nobody waits any more.
//
// The process first and the events after it: they exist while it lives, so the number was
// still its own when it was opened, and not that of another process that has it by now.
waiter_open :: proc(token: string, pid: u32) -> (w: Waiter, ok: bool) {
	w.life = win.OpenProcess(SYNCHRONIZE, win.FALSE, pid)
	good := w.life != nil
	for a in Wait_Answer {
		if good {w.ev[a] = OpenEventW(EVENT_MODIFY_STATE, win.FALSE, wait_event_name(token, a))}
		good = good && w.ev[a] != nil
	}
	if !good {waiter_free(&w)}
	return w, good
}

waiter_gone :: proc(w: ^Waiter) -> bool {return win.WaitForSingleObject(w.life, 0) != win.WAIT_TIMEOUT}

waiter_tell :: proc(w: ^Waiter, a: Wait_Answer) {win.SetEvent(w.ev[a])}

waiter_free :: proc(w: ^Waiter) {
	for h in w.ev {if h != nil {win.CloseHandle(h)}}
	if w.life != nil {win.CloseHandle(w.life)}
	w^ = {}
}
