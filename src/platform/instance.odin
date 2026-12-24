// Layer: platform — single-instance ownership and the cross-process "open this
// file" hand-off.
//
// A second launch (Explorer double-click, `newtpad foo.txt`) must not become a
// second process: two instances would race on the one session file and the
// shared backups directory and lose unsaved buffers. Instead the second launch
// finds the running window, hands it the path over WM_COPYDATA, focuses it, and
// exits — the file lands as a new tab in the window the user already has.
package platform

import "core:fmt"
import "core:hash"
import "core:os"
import "core:strings"
import win "core:sys/windows"

foreign import kernel32_inst "system:Kernel32.lib"
foreign import user32_inst "system:User32.lib"

// Not present in core:sys/windows; hand-declare.
@(default_calling_convention = "system")
foreign kernel32_inst {
	CreateMutexW :: proc(attrs: rawptr, initial_owner: win.BOOL, name: win.wstring) -> win.HANDLE ---
	OpenMutexW :: proc(access: u32, inherit: win.BOOL, name: win.wstring) -> win.HANDLE ---
}
@(default_calling_convention = "system")
foreign user32_inst {
	// Lets the process we're about to hand a file to steal focus from us.
	AllowSetForegroundWindow :: proc(pid: win.DWORD) -> win.BOOL ---
}

// Payload tag on the WM_COPYDATA hand-off, so we ignore anything else that
// happens to reach our window. Arbitrary but fixed ('NEWT').
OPEN_REQUEST :: win.ULONG_PTR(0x4E455754)

// Session-local (per user, per login session), not global: two different users
// on one machine each get their own Newtpad.
@(private = "file")
MUTEX_NAME :: "Local\\NewtpadSingleInstance"

// One instance per STORE. NEWTPAD_SESSION_DIR names another store than the user's
// own, so a process that has it set is not a second launch of the user's Newtpad:
// it must not send its file there, and above all it must not hold the user's
// mutex, or a Newtpad started meanwhile would come up without its tabs. (The
// release gate runs the shipped exe on a scratch store on the owner's machine.)
// Unset, which is every normal start, the name is unchanged.
@(private)
store_scoped :: proc(name: string) -> string {
	dir := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
	if dir == "" {return name}
	abs := strings.to_lower(path_absolute(dir), context.temp_allocator)
	return fmt.tprintf("%s.%x", name, hash.fnv64a(transmute([]u8)strings.trim_right(abs, `\/`)))
}

@(private = "file")
instance_mutex: win.HANDLE

// Claim this user's single Newtpad instance. True = we are the primary and own
// the session file; false = another instance is already live. Windows releases
// the mutex on process exit, so a crash doesn't wedge the next launch.
instance_claim :: proc() -> bool {
	instance_mutex = CreateMutexW(nil, win.BOOL(false), win.utf8_to_wstring(claim_name()))
	if instance_mutex == nil {return true} // can't tell; behave as primary
	return win.GetLastError() != win.ERROR_ALREADY_EXISTS
}

@(private = "file")
claim_name :: proc() -> string {
	name := store_scoped(MUTEX_NAME)
	when NEWTPAD_TESTS {
		// A driven instance (drive.odin) claims a namespaced mutex, so it can never
		// collide with -- or be mistaken for -- the owner's real Newtpad.
		if g_drive.on {name = g_drive.mutex_name}
		if instance_test_mutex != "" {name = instance_test_mutex}
	}
	return name
}

// Would a Newtpad that starts now hand over to ANOTHER process than this one, and end?
// True in a torn-off window while the main window is open: only that one holds the
// mutex.
instance_elsewhere :: proc() -> bool {
	if instance_mutex != nil {return false}
	SYNCHRONIZE :: 0x0010_0000
	h := OpenMutexW(SYNCHRONIZE, win.FALSE, win.utf8_to_wstring(claim_name()))
	if h == nil {return false}
	win.CloseHandle(h)
	return true
}

// Is any Newtpad window open, in any process? A torn-off window runs in its own
// process and does not hold the mutex, so instance_running alone misses it. The
// uninstall refuses while one is open.
instance_window_open :: proc() -> bool {
	return win.FindWindowW(win.utf8_to_wstring(WINDOW_CLASS), nil) != nil
}

// Is a Newtpad running on this user's own store (the single-instance mutex
// exists)? The uninstall mode asks it before it removes anything; it closes
// nothing. One on another store is found by its window, above.
instance_running :: proc() -> bool {
	SYNCHRONIZE :: 0x0010_0000
	h := OpenMutexW(SYNCHRONIZE, win.FALSE, win.utf8_to_wstring(MUTEX_NAME))
	if h == nil {return false}
	win.CloseHandle(h)
	return true
}

// Let the single-instance mutex go, at the very end of a process that is about
// to start its successor (exit.odin's armed restart). Contextless: it runs inside
// process_exit_hard, after every defer of main. The session is on disk by then.
instance_release :: proc "contextless" () {
	if instance_mutex != nil {win.CloseHandle(instance_mutex)}
	instance_mutex = nil
}

// Hand `path` (empty = just focus) to the running instance. False if no window
// was found — the owner is still starting up or already shutting down — or if
// the window did not answer (a hung owner), and the caller should run normally
// rather than drop the file on the floor.
instance_send_open :: proc(path: string) -> bool {
	// Never in a driven process: main.odin exits a non-primary driven launch
	// with code 2 before it gets here, because this hand-off ends in
	// SW_RESTORE + SetForegroundWindow on the driven window. A tripwire, so a
	// bypassed gate is caught rather than raising a window over the owner's work.
	when NEWTPAD_TESTS {if drive_trip("instance_send_open") {return false}}
	// The PRIMARY's window, not the first window of the class (08-05): torn-off
	// windows share the class, and FindWindowW returns whichever is first in
	// z-order, so an Explorer open could land in a torn-off window's private store.
	hwnd := instance_find_primary_in(window_class_name())
	if hwnd == nil {return false}

	// The receiving instance has its own working directory, so a relative path
	// from a shell would resolve differently there. Send an absolute one.
	//
	// Absolute, but deliberately NOT \\?\-prefixed: this crosses a process
	// boundary, and the receiver stores what it is given as doc.path — the string
	// in the title bar and in the session file. The prefix is a syscall-time
	// detail applied in platform/file.odin, not something we carry around.
	abs := transmute([]u8)path_absolute(path)
	if len(abs) > 0 {
		cds := win.COPYDATASTRUCT {
			dwData = OPEN_REQUEST,
			cbData = win.DWORD(len(abs)),
			lpData = raw_data(abs),
		}
		pid: win.DWORD
		win.GetWindowThreadProcessId(hwnd, &pid)
		AllowSetForegroundWindow(pid)
		// Synchronous: the target copies the bytes out before this returns.
		// False = the primary did not answer, or did not take the path; this launch
		// runs normally.
		if answered, res := instance_ask(hwnd, win.WM_COPYDATA, win.LPARAM(uintptr(&cds)), HANDOVER_TIMEOUT_MS); !answered || res == 0 {return false}
	} else if answered, _ := instance_ask(hwnd, win.WM_NULL, 0, HANDOVER_TIMEOUT_MS); !answered {
		// Nothing to send, but still ask: a launch must not "focus" a primary
		// that is hung and then exit, or Newtpad cannot be opened at all.
		return false
	}

	if bool(win.IsIconic(hwnd)) {win.ShowWindow(hwnd, win.SW_RESTORE)}
	win.SetForegroundWindow(hwnd)
	return true
}

// How long a hand-over waits for the primary to answer. A live primary answers
// in well under a frame; 3 s is "it is hung", and then this launch runs itself.
@(private = "file")
HANDOVER_TIMEOUT_MS :: u32(3000)

// Send one message to the primary's window and say if it was ANSWERED, and what. Never
// SendMessageW: that waits forever on a window whose thread does not pump, and
// the launch that called it becomes one more process that never ends (the project notes -- the ghost primary). ABORTIFHUNG gives up at once on a window the system
// already knows is hung.
@(private = "file")
instance_ask :: proc(hwnd: win.HWND, msg: win.UINT, lparam: win.LPARAM, timeout_ms: u32) -> (answered: bool, res: win.DWORD_PTR) {
	SMTO_ABORTIFHUNG :: 0x0002
	answered = win.SendMessageTimeoutW(hwnd, msg, 0, lparam, SMTO_ABORTIFHUNG, timeout_ms, &res) != 0
	return
}

// The window property that marks the primary instance's window. Only the
// process that won instance_claim sets it, once, right after creating its window.
@(private = "file")
PRIMARY_PROP :: "NewtpadPrimary"

instance_mark_primary :: proc(w: ^Window) {
	if w == nil || w.hwnd == nil {return}
	SetPropW(w.hwnd, win.utf8_to_wstring(store_scoped(PRIMARY_PROP)), win.HANDLE(uintptr(1)))
}

// Take the mark off again, at the START of shutdown (main.odin, right after
// window_hide). The window is only hidden there, not destroyed, and it lives
// until the process ends -- so with the mark left on, a process that hangs on its
// way out keeps taking every later launch's hand-over. NOT done by
// testing IsWindowVisible in the search: the window is hidden during startup too,
// and a multi-file open from Explorer must find it then.
//
// The open mark goes with it: a window on its way out is not one that another window may
// leave the user to (instance_other_window).
instance_unmark_primary :: proc(w: ^Window) {
	if w == nil || w.hwnd == nil {return}
	win.RemovePropW(w.hwnd, win.utf8_to_wstring(store_scoped(OPEN_PROP)))
	instance_unmark_hwnd(w.hwnd)
}

@(private = "file")
instance_unmark_hwnd :: proc(hwnd: win.HWND) {
	win.RemovePropW(hwnd, win.utf8_to_wstring(store_scoped(PRIMARY_PROP)))
}

// The property on every Newtpad window that is open, torn off or not: from its first picture
// (window_show) to the start of its shutdown. A window that is still starting has none, for
// it can fail to start.
@(private = "file")
OPEN_PROP :: "NewtpadOpen"

@(private)
instance_mark_open :: proc(hwnd: win.HWND) {
	SetPropW(hwnd, win.utf8_to_wstring(store_scoped(OPEN_PROP)), win.HANDLE(uintptr(1)))
}

// Is another Newtpad window of this user open, on this desktop and on the same store? One
// that does not answer is not counted: nobody can go on in it.
instance_other_window :: proc(w: ^Window) -> bool {
	Look :: struct {
		own:   win.HWND,
		prop:  win.wstring,
		found: bool,
	}
	if w == nil || w.hwnd == nil {return false}
	l := Look{own = w.hwnd, prop = win.utf8_to_wstring(store_scoped(OPEN_PROP))}
	win.EnumWindows(proc "system" (h: win.HWND, lp: win.LPARAM) -> win.BOOL {
		l := (^Look)(uintptr(lp))
		if h == l.own || GetPropW(h, l.prop) == nil || bool(IsHungAppWindow(h)) {return true}
		l.found = true
		return false
	}, win.LPARAM(uintptr(&l)))
	return l.found
}

// The top-level window of `class` that carries the primary mark, or nil.
@(private = "file")
instance_find_primary_in :: proc(class: string) -> win.HWND {
	wc := win.utf8_to_wstring(class)
	prop := win.utf8_to_wstring(store_scoped(PRIMARY_PROP))
	h := FindWindowExW(nil, nil, wc, nil)
	for h != nil {
		if GetPropW(h, prop) != nil {return h}
		h = FindWindowExW(nil, h, wc, nil)
	}
	return nil
}

@(default_calling_convention = "system")
foreign user32_inst {
	@(link_name = "SetPropW")
	SetPropW :: proc(hwnd: win.HWND, name: win.wstring, data: win.HANDLE) -> win.BOOL ---
	@(link_name = "GetPropW")
	GetPropW :: proc(hwnd: win.HWND, name: win.wstring) -> win.HANDLE ---
	IsHungAppWindow :: proc(hwnd: win.HWND) -> win.BOOL ---
	@(link_name = "FindWindowExW")
	FindWindowExW :: proc(parent, after: win.HWND, class, title: win.wstring) -> win.HWND ---
}

when NEWTPAD_TESTS {
	// instancetest's own mutex name, so its two processes can never touch the
	// owner's (and without drive mode, which refuses to spawn a process).
	instance_test_mutex: string

	// updatewaytest: another process has the mutex. The handle, for the matching close.
	instance_other_for_test :: proc() -> rawptr {return rawptr(CreateMutexW(nil, win.FALSE, win.utf8_to_wstring(claim_name())))}

	// instancetest's handles on this file's private state.
	instance_release_for_test :: proc() {
		if instance_mutex != nil {win.CloseHandle(instance_mutex)}
		instance_mutex = nil
	}
	instance_find_primary_for_test :: proc(class: string) -> rawptr {return rawptr(instance_find_primary_in(class))}
	instance_find_first_for_test :: proc(class: string) -> rawptr {return rawptr(win.FindWindowW(win.utf8_to_wstring(class), nil))}

	// A bare, never-shown top-level window of `class` (registered here with
	// DefWindowProcW, so nothing of the product's wnd_proc runs), optionally
	// marked primary. It cannot take focus: it is never shown.
	instance_test_window :: proc(class: string, primary: bool) -> rawptr {
		wc := win.utf8_to_wstring(class)
		inst := win.HINSTANCE(win.GetModuleHandleW(nil))
		cls := win.WNDCLASSEXW {
			cbSize        = size_of(win.WNDCLASSEXW),
			lpfnWndProc   = win.DefWindowProcW,
			hInstance     = inst,
			lpszClassName = wc,
		}
		win.RegisterClassExW(&cls) // a second registration fails harmlessly
		h := win.CreateWindowExW(win.WS_EX_TOOLWINDOW, wc, win.utf8_to_wstring("instancetest"), win.WS_POPUP, 0, 0, 1, 1, nil, nil, inst, nil)
		if h != nil && primary {SetPropW(h, win.utf8_to_wstring(store_scoped(PRIMARY_PROP)), win.HANDLE(uintptr(1)))}
		return rawptr(h)
	}
	instance_test_window_destroy :: proc(h: rawptr) {if h != nil {win.DestroyWindow(win.HWND(h))}}
	drive_window_handle_set :: proc(w: ^Window, h: rawptr) {w.hwnd = win.HWND(h)}
	// ...and this thread looks at its messages, or its windows count as hung after 5 s.
	instance_mark_open_for_test :: proc(h: rawptr) {
		m: win.MSG
		win.PeekMessageW(&m, nil, 0, 0, win.PM_NOREMOVE)
		instance_mark_open(win.HWND(h))
	}
	instance_unmark_for_test :: proc(h: rawptr) {if h != nil {instance_unmark_hwnd(win.HWND(h))}}

	// The hand-over's message to the primary of `class`, with the test's own
	// timeout: instance_send_open's delivery without the SW_RESTORE and
	// SetForegroundWindow that follow it (a test must not take the focus).
	// `found` = a primary window of that class exists; `answered` = it replied.
	instance_ask_for_test :: proc(class: string, payload: string, timeout_ms: u32) -> (found, answered: bool) {
		hwnd := instance_find_primary_in(class)
		if hwnd == nil {return false, false}
		b := transmute([]u8)payload
		cds := win.COPYDATASTRUCT{dwData = OPEN_REQUEST, cbData = win.DWORD(len(b)), lpData = raw_data(b)}
		answered, _ = instance_ask(hwnd, win.WM_COPYDATA, win.LPARAM(uintptr(&cds)), timeout_ms)
		return true, answered
	}
}

// Absolute form of `path`, temp-allocated by default. Falls back to the input unchanged if
// the OS can't resolve it (the caller's open attempt reports the real error).
path_absolute :: proc(path: string, allocator := context.temp_allocator) -> string {
	if path == "" {return ""}
	buf: [4096]u16
	n := win.GetFullPathNameW(win.utf8_to_wstring(path), u32(len(buf)), win.LPCWSTR(&buf[0]), nil)
	if n == 0 || int(n) >= len(buf) {return strings.clone(path, allocator)}
	s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), allocator)
	return strings.clone(path, allocator) if err != nil else s
}
