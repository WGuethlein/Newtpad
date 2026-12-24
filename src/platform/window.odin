// Layer: platform — all Win32/COM lives here and never leaks upward.
// This file owns the OS window and its message pump.
package platform

import "base:runtime"
import "core:strings"
import "core:time"
import win "core:sys/windows"

// Not present in core:sys/windows; hand-declare (used for click-count timing).
foreign import user32_extra "system:User32.lib"
foreign import kernel32_extra "system:Kernel32.lib"
foreign import dwmapi "system:Dwmapi.lib"

@(default_calling_convention = "system")
foreign kernel32_extra {
	GetTickCount :: proc() -> u32 ---
}
@(default_calling_convention = "system")
foreign user32_extra {
	GetDoubleClickTime :: proc() -> u32 ---
	InSendMessage :: proc() -> win.BOOL ---
	GetMessageTime :: proc() -> i32 ---
	ShutdownBlockReasonCreate :: proc(hwnd: win.HWND, reason: win.LPCWSTR) -> win.BOOL ---
	ShutdownBlockReasonDestroy :: proc(hwnd: win.HWND) -> win.BOOL ---
	FlashWindowEx :: proc(info: ^FLASHWINFO) -> win.BOOL ---
	MsgWaitForMultipleObjectsEx :: proc(nCount: win.DWORD, pHandles: ^win.HANDLE, dwMilliseconds: win.DWORD, dwWakeMask: win.DWORD, dwFlags: win.DWORD) -> win.DWORD ---
}
QS_ALLINPUT :: 0x04FF
@(private = "file")
WM_GETOBJECT :: 0x003D

FLASHWINFO :: struct {
	cbSize:    win.UINT,
	hwnd:      win.HWND,
	dwFlags:   win.DWORD,
	uCount:    win.UINT,
	dwTimeout: win.DWORD,
}
FLASHW_ALL :: 0x3
FLASHW_TIMERNOFG :: 0xC

// Why a sign-out waits, as Windows shows it over "Sign out anyway".
@(private = "file")
END_SESSION_REASON: cstring16 : "Newtpad has unsaved changes that are not backed up."

// Block until a message arrives (any input, window event, or posted message) or
// `timeout_ms` elapses, then return so the caller can pump + render. This is what
// keeps the app off a CPU core when idle — instead of spinning at vsync it sleeps
// here, waking the instant an event lands. The caller spins (skips this) only
// while it genuinely needs continuous frames (a drag auto-scrolling).
//
// A screen reader's question is answered here and does not end the wait (uia_serve).
// True: the time went by, and nothing arrived.
window_wait_message :: proc(w: ^Window, timeout_ms: u32) -> (nothing: bool) {
	until := time.tick_add(time.tick_now(), time.Duration(timeout_ms) * time.Millisecond)
	left := timeout_ms
	for {
		n: u32
		h: ^win.HANDLE
		// Driven: also wake for the driver's pipe and its parent process, so a
		// command lands at once whatever the idle timeout is (drive.odin).
		when NEWTPAD_TESTS {
			if g_drive.on && g_drive.wait_n > 0 {n, h = u32(g_drive.wait_n), &g_drive.wait[0]}
		}
		got := MsgWaitForMultipleObjectsEx(n, h, left, QS_ALLINPUT, 0)
		if got != n {return got == win.WAIT_TIMEOUT} // the time is over, or a handle
		if !uia_serve(w, until) {return}
		left = u32(max(0, time.duration_milliseconds(time.tick_diff(time.tick_now(), until))))
		if left == 0 {return true}
	}
}

// Minimized: no pixel of the window is on a screen.
window_minimized :: proc(w: ^Window) -> bool {return w.hwnd != nil && bool(win.IsIconic(w.hwnd))}
@(default_calling_convention = "system")
foreign dwmapi {
	DwmExtendFrameIntoClientArea :: proc(hwnd: win.HWND, margins: ^MARGINS) -> win.HRESULT ---
	DwmSetWindowAttribute :: proc(hwnd: win.HWND, attr: u32, value: rawptr, size: u32) -> win.HRESULT ---
	DwmGetWindowAttribute :: proc(hwnd: win.HWND, attr: u32, value: rawptr, size: u32) -> win.HRESULT ---
}

// --- custom (borderless) window frame: we keep the OS resize/min/max behavior
// and the Win11 rounded corners + shadow, but replace the caption with our tab
// bar. See wnd_proc's WM_NCCALCSIZE / WM_NCHITTEST / WM_NCLBUTTONDOWN. ---
@(private = "file")
MARGINS :: struct {
	cxLeftWidth, cxRightWidth, cyTopHeight, cyBottomHeight: i32,
}
@(private = "file")
NCCALCSIZE_PARAMS :: struct {
	rgrc:  [3]win.RECT,
	lppos: ^win.WINDOWPOS,
}
DWMWA_WINDOW_CORNER_PREFERENCE :: 33
DWMWCP_ROUND: i32 : 2
RESIZE_BORDER_96 :: i32(6) // hit-test thickness of the resize edges, at 96 DPI
CAPTION_BTN_W_96 :: i32(46) // width of each min/max/close button, at 96 DPI

// Non-client metrics are pure functions of this window's DPI, so the platform
// computes them itself rather than having the program mirror them in (the way
// titlebar_h and the caption controls are). Mirroring would leave them zero on the first frame
// and stale for a frame after every DPI change — and wnd_proc needs them correct
// during window creation, before the program has drawn anything.
window_resize_border :: proc "contextless" (w: ^Window) -> i32 {
	return max(1, RESIZE_BORDER_96 * i32(w.dpi) / 96)
}
window_caption_btn_w :: proc "contextless" (w: ^Window) -> i32 {
	return caption_btn_w_at(w.dpi)
}

// The same width at a DPI, for a layout caller that holds the scale but not the
// window (the menu dropdown's anchor reads the title row). One formula, so the
// row the program lays out and the buttons this file hit-tests cannot differ.
caption_btn_w_at :: proc "contextless" (dpi: u32) -> i32 {
	return max(1, CAPTION_BTN_W_96 * i32(dpi) / 96)
}

// Scale factor for the program's layout. Always >= 1.0: dpi is clamped at the
// capture site, because GetDpiForWindow returns 0 for an invalid HWND and a zero
// scale propagates into divisions (char_w, line_h) whose +Inf result is poison
// when converted to int — negative row counts and out-of-range indices.
window_scale :: proc "contextless" (w: ^Window) -> f32 {return f32(w.dpi) / 96}

// The smallest the window may become, in LOGICAL pixels, scaled by DPI at the
// point Windows asks.
//
// the UI design 5 gives a drop order -- status cells, then tabs to their floor, then
// the >_ and + buttons, then the menu bar to a hamburger -- and then says the
// actual fix: "Enforcing a real minimum is the actual fix; a drop order with no
// floor still eventually overlaps." There was no floor at all, so the window
// could be dragged until the tab rail ran under the caption buttons, which is
// the one overlap that matters: WM_NCHITTEST claims that region first, so a tab
// drawn there sends HT_CLOSE and one click exits the app.
//
// 318 was what the 2026-07 spec's floor left room for: a hamburger, one tab at its
// 132 minimum, and three caption buttons. Hearth sets the
// floor at 360 x 240: ☰, one tab at 96, "+N", a 24 px drag area and the captions.
MIN_W_96 :: i32(360)
MIN_H_96 :: i32(240)

// The clamped minimum at a given DPI. The wnd_proc computes this inline for
// WM_GETMINMAXINFO; this is the same arithmetic, exposed so a headless mode can
// assert it without a message pump. Kept beside the constants rather than in the
// handler so there is one expression, not two that agree today.
window_min_size :: proc "contextless" (dpi: u32) -> (w, h: i32) {
	s := f32(dpi) / 96
	return i32(f32(MIN_W_96) * s + 0.5), i32(f32(MIN_H_96) * s + 0.5)
}

DPI_MIN :: u32(96)
DPI_MAX :: u32(960) // 1000% — well past what Windows offers

@(private)
clamp_dpi :: proc "contextless" (dpi: u32) -> u32 {
	return DPI_MIN if dpi < DPI_MIN else (DPI_MAX if dpi > DPI_MAX else dpi)
}

// Exposed so `newtpad dpitest` can exercise the clamp without a real window.
clamp_dpi_for_test :: proc "contextless" (dpi: u32) -> u32 {return clamp_dpi(dpi)}
// hit-test codes (not all in core:sys/windows)
HT_CLIENT :: 1
HT_CAPTION :: 2
HT_MINBUTTON :: 8
HT_MAXBUTTON :: 9
HT_LEFT :: 10
HT_RIGHT :: 11
HT_TOP :: 12
HT_TOPLEFT :: 13
HT_TOPRIGHT :: 14
HT_BOTTOM :: 15
HT_BOTTOMLEFT :: 16
HT_BOTTOMRIGHT :: 17
HT_CLOSE :: 20

// Window class name, also used by instance.odin to find a running instance.
WINDOW_CLASS :: "NewtpadWindowClass"

// The class this process registers and looks for. Always WINDOW_CLASS in a real
// launch; a driven instance (platform/drive.odin) gets a namespaced one, so the
// owner's FindWindowW can never return a driven window, nor the reverse. One
// proc used at both sites -- registration and lookup -- so they cannot diverge.
window_class_name :: proc() -> string {
	when NEWTPAD_TESTS {
		if g_drive.on {return g_drive.class_name}
	}
	return WINDOW_CLASS
}

// Which keys are down, by virtual-key code: what a question remembers when it opens
// so it can ignore input until every one of them has come up (program question.odin).
Held_Keys :: [256]bool

// The keys down now. GetKeyState is the state as of the last message this thread
// took, so it agrees with the input the frame is about to read. Mouse buttons are
// not keys here. In a driven launch, the driver's virtual keyboard.
held_keys_now :: proc() -> (h: Held_Keys) {
	when NEWTPAD_TESTS {
		if g_drive.on {
			h = g_drive.held
			h[win.VK_CONTROL] = h[win.VK_CONTROL] || g_drive.ctrl
			h[win.VK_SHIFT] = h[win.VK_SHIFT] || g_drive.shift
			h[win.VK_MENU] = h[win.VK_MENU] || g_drive.alt
			return
		}
	}
	for vk in 0x08 ..< 0xFF {
		switch vk {
		case 0x01, 0x02, 0x04, 0x05, 0x06: // VK_LBUTTON.. VK_XBUTTON2
			continue
		}
		h[vk] = (int(win.GetKeyState(i32(vk))) & 0x8000) != 0
	}
	return
}

// Forget every key in `h` that has come up since; true while any is still down.
held_keys_release :: proc(h: ^Held_Keys) -> (any_down: bool) {
	now := held_keys_now()
	for vk in 0 ..< len(h) {
		if h[vk] && !now[vk] {h[vk] = false}
		if h[vk] {any_down = true}
	}
	return
}

// A modifier key's state. The real keyboard in a real launch; the driver's
// virtual modifiers in a driven one, because the person at the keyboard is not
// the one driving it. "contextless" so wnd_proc can call it.
@(private)
mod_down :: proc "contextless" (vk: i32) -> bool {
	when NEWTPAD_TESTS {
		if g_drive.on {
			switch vk {
			case win.VK_CONTROL:
				return g_drive.ctrl
			case win.VK_SHIFT:
				return g_drive.shift
			case win.VK_MENU:
				return g_drive.alt
			}
			return false
		}
	}
	return (int(win.GetKeyState(vk)) & 0x8000) != 0
}

// The click clock and the double-click window. Per-machine and real-time in a
// real launch; in a driven one the virtual clock (only the driver advances it)
// and a pinned 500 ms, so whether two presses count as a double-click is decided
// by the script, not by how fast the agent happened to send them.
@(private)
click_now :: proc "contextless" () -> (now, dbl: u32) {
	when NEWTPAD_TESTS {
		if g_drive.on {return g_drive.clock_ms, 500}
	}
	// The click's own time: a window that was busy takes two clicks of two seconds in one go.
	return message_ms(), GetDoubleClickTime()
}

// The non-client hit-test, pure: client coordinates in, HT_* out. wnd_proc's
// WM_NCHITTEST is this plus the coordinate conversion, and the driver asks it
// before every press so a click is non-client exactly when the OS would say so.
@(optimization_mode = "favor_size")
window_nc_hit :: proc "contextless" (w: ^Window, x, y: i32, zoomed: bool) -> int {
	W, H := w.width, w.height
	if !zoomed && !w.full.on {
		rb := window_resize_border(w)
		top, bot, lft, rgt := y < rb, y >= H - rb, x < rb, x >= W - rb
		switch {
		case top && lft:
			return HT_TOPLEFT
		case top && rgt:
			return HT_TOPRIGHT
		case bot && lft:
			return HT_BOTTOMLEFT
		case bot && rgt:
			return HT_BOTTOMRIGHT
		case top:
			return HT_TOP
		case bot:
			return HT_BOTTOM
		case lft:
			return HT_LEFT
		case rgt:
			return HT_RIGHT
		}
	}
	// An open menu panel first: see popup_controls.
	for i in 0 ..< min(int(w.popup_count), len(w.popup_controls)) {
		r := w.popup_controls[i]
		if x >= r.x0 && x < r.x1 && y >= r.y0 && y < r.y1 {return HT_CLIENT}
	}
	if y < w.titlebar_h {
		// The caption buttons, from the platform's own width (it must answer
		// before the program has drawn anything). HTMAXBUTTON is what makes
		// Windows 11's snap layouts flyout appear on hover.
		row := w.caption_row_h if w.caption_row_h > 0 else w.titlebar_h
		if y < row {
			switch {
			case x >= W - window_caption_btn_w(w):
				return HT_CLOSE
			case x >= W - 2 * window_caption_btn_w(w):
				return HT_MAXBUTTON
			case x >= W - 3 * window_caption_btn_w(w):
				return HT_MINBUTTON
			}
		}
		// The program's controls: the program handles the click.
		for i in 0 ..< min(int(w.caption_count), CAPTION_CONTROLS_MAX) {
			r := w.caption_controls[i]
			if x >= r.x0 && x < r.x1 && y >= r.y0 && y < r.y1 {return HT_CLIENT}
		}
		// Everything else -- the mark, the gaps between tabs, the drag area: the
		// OS drags, double-click maximizes, right-click is the system menu. A full
		// screen has none of the three.
		return HT_CLIENT if w.full.on else HT_CAPTION
	}
	return HT_CLIENT
}

// One HTCLIENT box of the title area, half-open, client pixels.
Caption_Rect :: struct {
	x0, y0, x1, y1: i32,
}
// Room for every control the program's title row can publish (it asserts its own
// maximum fits).
CAPTION_CONTROLS_MAX :: 128

// How many paths ONE FRAME takes from the queue of files to open (dropped on the
// window, or handed over by other launches: a batch in Explorer sends one launch per
// file). The queue itself has no limit; what a frame leaves stays for the next one.
//
// Paths on this queue are deliberately NOT \\?\-prefixed. They arrive from
// another process (WM_COPYDATA) or from Explorer (WM_DROPFILES) and are carried
// as plain UTF-8; the prefix is applied at the syscall, inside platform/file.odin.
OPEN_QUEUE :: 1024
// The longest path that Windows has, in UTF-16 units with the NUL. In UTF-8 a unit is
// three bytes at most.
OPEN_PATH_MAX :: 32768

// A single top-level OS window. Platform types stay in this layer; upper
// layers see only this opaque handle and the procs below.

// OS-neutral key codes. The message pump translates Win32 VK codes to these so
// the program layer binds keys without touching Win32 (semantics live above the
// platform seam). Letters/digits are contiguous for range translation.
Key :: enum u16 {
	None = 0,
	A, B, C, D, E, F, G, H, I, J, K, L, M, N, O, P, Q, R, S, T, U, V, W, X, Y, Z,
	Num0, Num1, Num2, Num3, Num4, Num5, Num6, Num7, Num8, Num9,
	Left, Right, Up, Down, Home, End, Page_Up, Page_Down,
	Backspace, Delete, Enter, Tab, Escape,
	Plus, Minus, // the =/+ and -/_ keys, and their numpad twins (zoom)
	// The whole F1-F12 range, contiguous, even though only F2/Ctrl+F2 are bound
	// today. Adding one at a time is how a key set acquires holes that the next
	// feature re-discovers: before this, VK_F2 fell through vk_to_key to .None
	// and every function key was silently swallowed by the message pump.
	// F10 is the one to know about: Windows treats a bare F10 as the menu-bar
	// activation key and delivers it as WM_SYSKEYDOWN. wnd_proc takes it all the
	// same, down and up: our own menu answers it, not the system menu.
	F1, F2, F3, F4, F5, F6, F7, F8, F9, F10, F11, F12,
	Apps, // VK_APPS, the context-menu key
	// The /? key (VK_OEM_2) and numpad /, for Ctrl+/ (Toggle Line Comment). Last,
	// so no existing Key changes value. It is the US layout's slash; on a layout
	// where VK_OEM_2 is another character the chord follows the key, not the
	// character, as VS Code's does.
	Slash,
	// The ,< key (VK_OEM_COMMA), for Ctrl+, (Settings, spec). Last, as above.
	Comma,
}

// Chords the OS owns, which must reach DefWindowProc instead of the key queue.
// `sys` is "this arrived as WM_SYSKEYDOWN", which is how Windows delivers a
// key pressed with Alt held.
//
// This exists because adding F1–F12 to `Key` above SILENTLY BROKE Alt+F4. The
// pump's rule is "translate and queue what we recognize, let DefWindowProc
// handle the rest", and Alt+F4 / F10 were previously "the rest" only because
// vk_to_key returned .None for them — an accident of the key set, not a
// decision. The moment VK_F4 translated, Alt+F4 was queued and swallowed, and
// the window stopped closing. Nothing in the type system could catch that: the
// enum grew, every exhaustive switch still compiled.
//
// Deliberately a named predicate rather than an inline condition in wnd_proc,
// so the rule can be asserted from a headless test (keytest) — the pump itself
// needs a real HWND and a message loop, which this environment cannot drive.
//
// Only the one: Alt+Space is VK_SPACE, which has no Key at all, and Alt+Tab
// and Ctrl+Alt+Del never reach an application window.
key_belongs_to_windows :: proc "contextless" (key: Key, sys: bool) -> bool {
	return sys && key == .F4 // Alt+F4 closes; a bare F4 is ordinary and stays bindable
}

// The same question asked from a CHORD rather than from a message, for callers
// that never see a WM_ at all -- the keys.txt parser, which has to refuse
// `alt+f4 = ...` rather than accept a binding the pump will swallow before the
// lookup ever runs. Alt held means WM_SYSKEYDOWN by definition.
key_chord_belongs_to_windows :: proc "contextless" (key: Key, alt: bool) -> bool {
	return key_belongs_to_windows(key, alt)
}

// Is this key-down the keyboard's context-menu request in its Shift+F10 form?
// Shift alone: with Ctrl or Alt too it is an ordinary chord.
is_shift_f10 :: proc "contextless" (key: Key, ctrl, shift, alt: bool) -> bool {
	return key == .F10 && shift && !ctrl && !alt
}

// THE ONE PATH for a keyboard context-menu request, whatever produced it: the
// Apps key's release, Shift+F10's press, or a WM_CONTEXTMENU with no point
// (lParam -1) from anything else. It queues the same bare .Apps event, so the
// program has one binding and one handler. Each gesture reaches this exactly
// once because wnd_proc never lets DefWindowProc see an Apps up or a Shift+F10
// down -- which are what make DefWindowProc raise WM_CONTEXTMENU(-1) itself,
// and (for F10) arm the SC_KEYMENU menu-bar loop on the up.
@(private)
context_key :: proc "contextless" (w: ^Window) {
	w.kbd_nav = true
	window_input_push(w, {ev = {key = .Apps}, kind = .Key})
}

// The window's system menu (Restore, Move, Size, Minimize, Maximize, Close), the
// items that are live in a state. Windows enables these itself only for a
// window that has a standard caption; this one removes it (WM_NCCALCSIZE), so
// the menu is ours to open and its items are ours to set. Pure, so a test reads
// it without a menu.
System_Menu_Item :: enum u8 {
	Restore,
	Move,
	Size,
	Minimize,
	Maximize,
	Close,
}
SYSTEM_MENU_SC := [System_Menu_Item]u32 {
	.Restore  = win.SC_RESTORE,
	.Move     = win.SC_MOVE,
	.Size     = win.SC_SIZE,
	.Minimize = win.SC_MINIMIZE,
	.Maximize = win.SC_MAXIMIZE,
	.Close    = win.SC_CLOSE,
}
system_menu_enabled :: proc "contextless" (zoomed: bool) -> (on: [System_Menu_Item]bool) {
	on[.Restore] = zoomed
	on[.Move] = !zoomed
	on[.Size] = !zoomed
	on[.Minimize] = true
	on[.Maximize] = !zoomed
	on[.Close] = true
	return
}

// A test's view of window_system_menu: when `on`, the menu is NOT opened (no
// modal loop, nothing on screen); the request is counted and its point kept,
// and a non-zero `pick` is dispatched exactly as a pick from the real menu is.
// A driven window always takes this path.
System_Menu_Probe :: struct {
	on:      bool,
	count:   int,
	x, y:    i32, // screen pixels
	zoomed:  bool,
	pick:    u32, // an SC_* to act on, as though picked; 0 = dismissed
}
when NEWTPAD_TESTS {
	g_sysmenu_probe: System_Menu_Probe
}

// THE ONE PATH that opens the system menu: a right-click on the title row's
// drag area (WM_NCRBUTTONUP over HTCAPTION) and Alt+Space (WM_SYSCHAR ' ').
// At (sx, sy), screen pixels. A pick goes back through WM_SYSCOMMAND, so
// DefWindowProc does the move, size, minimize, maximize or close as for any
// window.
@(private)
window_system_menu :: proc "contextless" (w: ^Window, sx, sy: i32) {
	zoomed := bool(win.IsZoomed(w.hwnd))
	// The menu's own loop eats the Alt up of an Alt+Space: forget the Alt so the
	// next tap still enters menu mode.
	w.alt_down, w.alt_used = false, false
	when NEWTPAD_TESTS {
		if g_sysmenu_probe.on || g_drive.on {
			g_sysmenu_probe.count += 1
			g_sysmenu_probe.x, g_sysmenu_probe.y = sx, sy
			g_sysmenu_probe.zoomed = zoomed
			if g_sysmenu_probe.pick != 0 {
				win.PostMessageW(w.hwnd, win.WM_SYSCOMMAND, win.WPARAM(g_sysmenu_probe.pick), 0)
			}
			return
		}
	}
	menu := win.GetSystemMenu(w.hwnd, false)
	if menu == nil {return}
	on := system_menu_enabled(zoomed)
	for it in System_Menu_Item {
		win.EnableMenuItem(menu, SYSTEM_MENU_SC[it], win.MF_BYCOMMAND | (win.MF_ENABLED if on[it] else win.MF_GRAYED))
	}
	win.SetMenuDefaultItem(menu, win.SC_CLOSE, 0)
	cmd := win.TrackPopupMenu(menu, win.TPM_RETURNCMD | win.TPM_RIGHTBUTTON, sx, sy, 0, w.hwnd, nil)
	if cmd != 0 {
		win.PostMessageW(w.hwnd, win.WM_SYSCOMMAND, win.WPARAM(uintptr(cmd)), 0)
	}
}

when NEWTPAD_TESTS {
	// Seams for `sysmenutest`, on a real hidden (not driven) window: real
	// messages through wnd_proc, as the OS would send them.
	window_test_send :: proc(w: ^Window, msg: u32, wparam: uintptr, lparam: int) -> int {
		return int(win.SendMessageW(w.hwnd, msg, win.WPARAM(wparam), win.LPARAM(lparam)))
	}
	window_test_to_screen :: proc(w: ^Window, x, y: i32) -> (sx, sy: i32) {
		pt := win.POINT{x, y}
		win.ClientToScreen(w.hwnd, &pt)
		return pt.x, pt.y
	}
	window_test_point_lparam :: proc(x, y: i32) -> int {
		return int(u32(u16(i16(x))) | u32(u16(i16(y))) << 16)
	}
	// WM_NCHITTEST at a CLIENT point, sent as the OS sends it (screen point).
	window_test_nc_hit :: proc(w: ^Window, x, y: i32) -> int {
		sx, sy := window_test_to_screen(w, x, y)
		return window_test_send(w, win.WM_NCHITTEST, 0, window_test_point_lparam(sx, sy))
	}
	// IsZoomed reads the WS_MAXIMIZE style bit; setting it on a HIDDEN window
	// answers "maximized" to every check without showing or moving anything.
	window_test_set_zoomed :: proc(w: ^Window, zoomed: bool) {
		st := win.GetWindowLongPtrW(w.hwnd, win.GWL_STYLE)
		if zoomed {st |= win.LONG_PTR(win.WS_MAXIMIZE)} else {st &~= win.LONG_PTR(win.WS_MAXIMIZE)}
		win.SetWindowLongPtrW(w.hwnd, win.GWL_STYLE, st)
	}
	window_test_is_zoomed :: proc(w: ^Window) -> bool {return bool(win.IsZoomed(w.hwnd))}
	WM_NCRBUTTONDOWN_ :: win.WM_NCRBUTTONDOWN
	WM_NCRBUTTONUP_ :: win.WM_NCRBUTTONUP
	WM_RBUTTONDOWN_ :: win.WM_RBUTTONDOWN
	WM_SYSKEYDOWN_ :: win.WM_SYSKEYDOWN
	WM_SYSCHAR_ :: win.WM_SYSCHAR
	VK_SPACE_ :: win.VK_SPACE
	SC_CLOSE_ :: win.SC_CLOSE
}

// A raw key press, drained once per frame. The program maps (key, modifiers) to
// a command via its keymap — the platform assigns no meaning.
Key_Event :: struct {
	key:   Key,
	ctrl:  bool,
	shift: bool,
	alt:   bool,
}

@(private)
vk_to_key :: proc "contextless" (vk: win.WPARAM) -> Key {
	switch vk {
	case win.VK_LEFT:
		return .Left
	case win.VK_RIGHT:
		return .Right
	case win.VK_UP:
		return .Up
	case win.VK_DOWN:
		return .Down
	case win.VK_HOME:
		return .Home
	case win.VK_END:
		return .End
	case win.VK_PRIOR:
		return .Page_Up
	case win.VK_NEXT:
		return .Page_Down
	case win.VK_BACK:
		return .Backspace
	case win.VK_DELETE:
		return .Delete
	case win.VK_RETURN:
		return .Enter
	case win.VK_TAB:
		return .Tab
	case win.VK_ESCAPE:
		return .Escape
	case win.VK_OEM_PLUS, win.VK_ADD:
		return .Plus
	case win.VK_OEM_MINUS, win.VK_SUBTRACT:
		return .Minus
	case win.VK_APPS:
		return .Apps
	case win.VK_OEM_2, win.VK_DIVIDE:
		return .Slash
	case win.VK_OEM_COMMA:
		return .Comma
	}
	if vk >= win.WPARAM('A') && vk <= win.WPARAM('Z') {
		return Key(u16(Key.A) + u16(vk - win.WPARAM('A')))
	}
	if vk >= win.WPARAM('0') && vk <= win.WPARAM('9') {
		return Key(u16(Key.Num0) + u16(vk - win.WPARAM('0')))
	}
	// VK_F1..VK_F12 are contiguous (0x70..0x7B), as are Key.F1..Key.F12, so the
	// range translates the same way the letters and digits above do.
	if vk >= win.WPARAM(win.VK_F1) && vk <= win.WPARAM(win.VK_F12) {
		return Key(u16(Key.F1) + u16(vk - win.WPARAM(win.VK_F1)))
	}
	return .None
}

Window :: struct {
	hwnd:         win.HWND,
	width:        i32,
	height:       i32,
	should_close: bool,
	destroyed:    bool, // WM_DESTROY: there is no window left to ask a question in
	// Whether the last input was the KEYBOARD. The UI design 18: the focus ring
	// "appears on keyboard focus only… never on mouse click" -- a ring that
	// follows the mouse is noise on every click, and a ring that never appears
	// makes the app unusable without one. Latched at the platform seam because
	// this is the only place that sees both event kinds arrive.
	kbd_nav:      bool,
	// Is this window the ACTIVE one? Distinct from the .Focus_Lost event, a one-shot
	// edge that closes a menu; this is the standing state.
	//
	// It exists for the caret blink and it is not decoration: the blink is a timer,
	// and a timer that keeps running while the app is in the background wakes the
	// process twice a second forever to redraw a window nobody is looking at --
	// which is the opposite of the spec's "idle cost zero". A caret in an inactive
	// window is drawn solid, the way every other Windows app draws one.
	active:       bool,
	resized:      bool,
	maximized:    bool,
	// The custom title area, PUBLISHED by the program's one title-bar producer
	// (ui.title_bar_layout, Hearth batch 3) and read by the NC hit-test, which
	// cannot call up into the program. `titlebar_h` is the whole title area (the
	// 40 px row, plus the own menu row when the menus have one); `caption_row_h`
	// is the row the three caption buttons occupy. Inside the title area a point
	// is HTCLIENT exactly when it lies in one of `caption_controls` -- a menu
	// title, a tab card, "+N", +, search -- and the window's own (HTCAPTION, a
	// caption button) everywhere else: the mark, the gaps between tabs, the
	// drag area.
	//
	// It replaced a single `tabs_right` x (client left of it, caption right of
	// it). One x cannot describe a row whose drag holes sit BETWEEN controls,
	// which is what merging the menus into the tab row makes it.
	titlebar_h:       i32,
	caption_row_h:    i32,
	caption_controls: [CAPTION_CONTROLS_MAX]Caption_Rect,
	caption_count:    i32,
	// The open menu panels, HTCLIENT ahead of everything above:
	// a bar menu hangs 4 px into the title area by spec, and those pixels are the
	// panel's even where they lie over a caption button's column.
	popup_controls:   [4]Caption_Rect,
	popup_count:      i32,
	// This window's DPI (clamped, never 0). 96 == 100%.
	dpi:          u32,
	// Set when the DPI changed this frame; the program recomputes its layout
	// metrics and re-rasterizes glyphs, then clears it.
	dpi_changed:  bool,
	// Set by WM_SETTINGCHANGE whose lParam names "ImmersiveColorSet": the user
	// switched Windows between light and dark apps. The program re-reads the
	// answer (system_apps_use_light) and re-resolves a Follow Windows theme, then
	// clears it.
	theme_changed: bool,
	// Set by any WM_SETTINGCHANGE and by WM_SYSCOLORCHANGE: high contrast may have
	// been switched or its colors changed. The program re-reads
	// system_high_contrast and re-resolves the theme, then clears it.
	contrast_changed: bool,
	// Invoked from WM_DPICHANGED *before* the window is resized, so the nested
	// WM_SIZE repaint already uses the new scale. A poll-only flag would repaint
	// a whole cross-monitor drag at the old scale, since the OS runs a modal loop.
	on_dpi:       proc "contextless" (user: rawptr),
	dpi_user:     rawptr,
	// optional repaint callback, invoked from WM_SIZE so the app can render live
	// during the OS modal resize loop (which blocks the main loop).
	on_resize:    proc "contextless" (user: rawptr),
	resize_user:  rawptr,
	// WM_QUERYENDSESSION (ending = false) and WM_ENDSESSION(TRUE) (ending = true):
	// the program writes its session snapshot before Windows can end the process, and
	// says whether every unsaved text is on disk. False holds the logoff, with a
	// reason, and the close questions are raised; Windows lets the user end the
	// session anyway.
	on_end_session:   proc "contextless" (user: rawptr, ending: bool) -> bool,
	end_session_user: rawptr,
	// Set by the program each frame, without touching the disk: a text is open that
	// a sign-out would lose for a reason known now. The reason is then given to
	// Windows before the writes, which can take a while.
	end_session_block: bool,
	// The keyboard, in the order it was used (input.odin). The program takes the
	// events one at a time.
	input:         Input_Queue,
	pump_more:     bool, // the pump stopped at a press: more messages may wait
	// Whose character a WM_CHAR is (input.odin): the last key-down whose key-up has not
	// come (0 = none), its lParam and its time; how many returns, tabs ... key-downs still owe,
	// without and with a scan code; and whether the last text was a return.
	down_vk:       win.WPARAM,
	down_lp:       win.LPARAM,
	down_at:       time.Tick,
	owed:          [2][14]u16,
	text_cr:       bool,
	// The wheel (wheel.odin), settled once per frame. `page_lines` is the program's: the
	// lines of a page, for Windows' "one screen at a time".
	wheel:         Wheel,
	page_lines:    int,
	scroll_delta:  int, // mouse-wheel lines this frame (+down / -up)
	hscroll_delta: int, // ...and columns (+right / -left)
	// Cursor the program wants over the client area this frame. The window class
	// set one IDC_ARROW for the process lifetime and handled no WM_SETCURSOR, so
	// the pointer never changed shape over anything.
	cursor:        Cursor_Kind,
	cursors:       [Cursor_Kind]win.HCURSOR,
	// High surrogate awaiting its low half across two WM_CHAR messages. Another key's
	// character can land between the two, so only the low half or a new high one ends it.
	pending_high:  u16,
	// Alt gesture tracking. The release of a bare Alt press is the "enter menu mode"
	// gesture, an .Alt_Tap event.
	alt_down:       bool,
	alt_used:       bool, // another key was pressed while Alt was held
	full:           Full_Screen, // F11 (fullscreen.odin)
	caret:          System_Caret, // what Windows has now (caret.odin)
	// mouse (client coords)
	mouse_x:       i32,
	mouse_y:       i32,
	mouse_pressed: bool, // a press happened this frame
	mouse_count:   int, // 1 single, 2 double, 3 triple
	mouse_shift:   bool,
	taking:       bool, // in the program's own message loop (window_pump_events, uia_serve)
	click_ends:   bool, // window_click: the button is up at the next frame
	mouse_down:    bool, // button held (dragging)
	mouse_middle_pressed: bool, // a middle-click happened this frame
	// A right-click happened this frame. No mouse_down partner and no capture:
	// nothing in the program drags with the right button, so this is a press
	// event and not a gesture. The program clears it once per frame (main.odin)
	// rather than relying on a consumer to claim it, which is what mouse_pressed
	// does -- a right press that lands where nothing reads it has no terminal
	// consumer to fall through to.
	mouse_right_pressed:  bool,
	press_at:      time.Tick, // when the last button went down (message_tick)
	held:          Held_Press, // a press that waits for the text before it (input.odin)
	// Paths to open, dropped or handed over by other instances (instance.odin): one
	// block of the process heap, each path as its length (u32) and its bytes
	// (window_open_push). open_taken of the open_count are with the program now.
	open_buf:      [^]u8,
	open_len:      int,
	open_cap:      int,
	open_count:    int,
	open_taken:    int,
	// internal click-count tracking
	last_click_ms: u32,
	last_click_x:  i32,
	last_click_y:  i32,
	click_count:   int,
}

// `x`/`y` place the window's top-left in SCREEN pixels. CW_USEDEFAULT (the
// default) lets Windows choose, which is what a normal launch wants; the tab
// tear-off passes a real point so the new window appears where the tab was
// dropped rather than wherever the shell would have put it.
window_create :: proc(title: string, width, height: i32, x: i32 = win.CW_USEDEFAULT, y: i32 = win.CW_USEDEFAULT) -> ^Window {
	w := new(Window)
	w.width = width
	w.height = height
	// Active until Windows says otherwise. A window that never receives
	// WM_ACTIVATE -- the headless render path has no message pump at all -- must
	// still behave as the foreground one rather than as a background window whose
	// caret never blinks.
	w.active = true
	wheel_settings_read(w)

	hinstance := win.HINSTANCE(win.GetModuleHandleW(nil))

	// RegisterClassExW copies the class name, so a temp wstring is fine here.
	class_name := win.utf8_to_wstring(window_class_name())

	// Resource id 1 in the ICON namespace, embedded by newtpad.rc (see that
	// file's comment) from src/platform/newtpad.ico. Setting both hIcon and
	// hIconSm here is what gives the *window* its icon — title bar, taskbar,
	// Alt+Tab — as opposed to the .exe's own file icon, which Explorer takes
	// straight from the resource without any code running at all. A LoadIconW
	// failure (e.g. a corrupt or missing resource) yields a nil HICON, which
	// Windows quietly falls back to a default system icon for, so this is not
	// worth failing the whole window creation over.
	app_icon := win.LoadIconW(hinstance, transmute(win.LPCWSTR)win.MAKEINTRESOURCEW(1))

	wc := win.WNDCLASSEXW {
		cbSize        = size_of(win.WNDCLASSEXW),
		style         = win.CS_HREDRAW | win.CS_VREDRAW | win.CS_OWNDC,
		lpfnWndProc   = wnd_proc,
		hInstance     = hinstance,
		// IDC_ARROW is an integer resource id typed as cstring; reinterpret it
		// as the wide-string form LoadCursorW expects.
		hCursor       = win.LoadCursorW(nil, transmute(win.wstring)win.IDC_ARROW),
		hIcon         = app_icon,
		hIconSm       = app_icon,
		lpszClassName = class_name,
	}
	win.RegisterClassExW(&wc)

	// Loaded once. IDC_* are integer resource ids typed as cstring; reinterpret
	// them as the wide-string form LoadCursorW expects.
	w.cursors[.Arrow] = win.LoadCursorW(nil, transmute(win.wstring)win.IDC_ARROW)
	w.cursors[.Hand] = win.LoadCursorW(nil, transmute(win.wstring)win.IDC_HAND)
	w.cursors[.IBeam] = win.LoadCursorW(nil, transmute(win.wstring)win.IDC_IBEAM)
	w.cursors[.SizeWE] = win.LoadCursorW(nil, transmute(win.wstring)win.IDC_SIZEWE)

	// No AdjustWindowRectEx: WM_NCCALCSIZE gives this window a client area equal
	// to its whole window rect, so there is no frame to add. (It was also the
	// non-DPI variant, returning primary-monitor frame metrics.)
	//
	// The size here is provisional. CW_USEDEFAULT means the target monitor — and
	// therefore the DPI — isn't knowable until the window exists, so we create at
	// the 96-DPI size and rescale immediately below.
	w.dpi = DPI_MIN

	// NOT WS_VISIBLE. The window is created hidden and shown by window_show
	// once the first frame has been presented.
	//
	// Measured 2026-07-31 on real desktop pixels: with WS_VISIBLE here the window appeared 20 ms
	// into startup, DWM faded it to solid white by ~85 ms, and it stayed white
	// until the first present at ~220 ms -- a 196 ms white box, on every build
	// back to v0.32.0. hbrBackground is deliberately still unset (an erase brush
	// would only choose the color of the flash, not remove it); creating hidden
	// removes the gap itself. The cost being covered is gfx_init, which measured
	// 132-145 ms of that 196 -- D3D11 device + swapchain creation, which cannot
	// usefully be made faster and must simply not be watched.
	title_w := win.utf8_to_wstring(title)
	// A driven window must never activate: no click, show or minimize can make it
	// the foreground window while its owner is using the machine (drive.odin).
	ex_style: u32 = 0
	when NEWTPAD_TESTS {
		if g_drive.on {ex_style = win.WS_EX_NOACTIVATE}
	}
	w.hwnd = win.CreateWindowExW(
		ex_style,
		class_name,
		title_w,
		win.WS_OVERLAPPEDWINDOW,
		x,
		y,
		width,
		height,
		nil,
		nil,
		hinstance,
		w, // handed to WM_NCCREATE so wnd_proc can find this Window
	)

	// Now the window exists, so its monitor's DPI is knowable. Capturing here
	// rather than in WM_NCCREATE avoids the CW_USEDEFAULT position quirk and the
	// fact that w.hwnd is still nil that early; nothing before this point needs
	// the DPI (WM_NCCALCSIZE only reads system metrics when maximized, which a
	// freshly created WS_OVERLAPPEDWINDOW is not).
	w.dpi = clamp_dpi(win.GetDpiForWindow(w.hwnd))
	if w.dpi != DPI_MIN {
		sw := width * i32(w.dpi) / 96
		sh := height * i32(w.dpi) / 96
		// Don't hand back a window bigger than the monitor: at 300% a 1280x720
		// default becomes 3840x2160, which is the whole screen on a 4K laptop.
		if mi, ok := monitor_work_area(w.hwnd); ok {
			sw = min(sw, mi.right - mi.left)
			sh = min(sh, mi.bottom - mi.top)
		}
		win.SetWindowPos(w.hwnd, nil, 0, 0, sw, sh, win.SWP_NOMOVE | win.SWP_NOZORDER | win.SWP_NOACTIVATE)
	}

	// Custom frame: keep a 1px DWM frame extension for the drop shadow, and force
	// Win11 rounded corners. The caption itself is removed in WM_NCCALCSIZE.
	m := MARGINS{0, 0, 1, 0}
	DwmExtendFrameIntoClientArea(w.hwnd, &m)
	corner := DWMWCP_ROUND
	DwmSetWindowAttribute(w.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, size_of(corner))
	// Force the frame to recompute now that our WM_NCCALCSIZE is in effect.
	frame_flags := u32(win.SWP_FRAMECHANGED) | win.SWP_NOMOVE | win.SWP_NOSIZE | win.SWP_NOZORDER
	when NEWTPAD_TESTS {
		if g_drive.on {frame_flags |= win.SWP_NOACTIVATE}
	}
	win.SetWindowPos(w.hwnd, nil, 0, 0, 0, 0, frame_flags)

	// Explorer drag-and-drop. Dropped paths join the same queue the
	// single-instance handoff uses (WM_COPYDATA below), so there is one producer
	// contract and one consumer rather than two to keep in sync. Not on a driven
	// window: the owner must not be able to drop a file onto one by accident.
	accept_drops := true
	when NEWTPAD_TESTS {
		if g_drive.on {
			accept_drops = false
			g_drive.hwnd = w.hwnd
		}
	}
	win.DragAcceptFiles(w.hwnd, win.BOOL(accept_drops))
	return w
}

// Make the window visible. Called ONCE, immediately after the first frame has
// been presented -- see the WS_VISIBLE note in window_create for the measurement
// that put it there.
//
// SetForegroundWindow as well as ShowWindow because WS_VISIBLE at creation used
// to get the activation for free from the shell's launch rules; a window shown
// later is not covered by them, and starting behind the window the user launched
// from would be a worse bug than the flash. This process still holds the
// foreground right at this point (it was launched by the user seconds earlier),
// so the call is not the "steal focus" case the API refuses.
//
// Idempotent by construction: the caller latches it to the first frame, and
// ShowWindow/SetForegroundWindow on an already-visible foreground window are
// both no-ops anyway.
window_show :: proc(w: ^Window) {
	if w.hwnd == nil {return}
	instance_mark_open(w.hwnd)
	// A driven window is shown WITHOUT activation, and never asks for the
	// foreground; with --hidden it is not shown at all.
	when NEWTPAD_TESTS {
		if g_drive.on {
			if !g_drive.hidden {win.ShowWindow(w.hwnd, win.SW_SHOWNOACTIVATE)}
			return
		}
	}
	win.ShowWindow(w.hwnd, win.SW_SHOW)
	win.SetForegroundWindow(w.hwnd)
}

// Take the window off screen at the START of shutdown, so the teardown that
// follows it is not something the user sits and watches.
//
// The mirror of window_show, and it exists for the measurement in the same bug
// report: WM_CLOSE to process exit measured 94-157 ms, of which only ~46-80 ms
// is inside main() -- the rest is CRT/DLL detach, chiefly the D3D11 and DXGI
// unload, which is not ours to speed up. All of it used to happen with the
// window still on screen and its message pump dead.
//
// Deliberately NOT a DestroyWindow: the crash handler can still be reached from
// the exit-path save below, message_error takes this hwnd as its parent, and a
// destroyed handle would make that message box parentless mid-crash. Hidden is
// enough -- the pixels are what the user is waiting on.
window_hide :: proc(w: ^Window) {
	if w.hwnd == nil {return}
	uia_close(w) // the teardown frees what a screen reader asks for
	win.ShowWindow(w.hwnd, win.SW_HIDE)
}

// Is the window on screen? Exists so `windowshowtest` can assert the create-
// hidden / show-after-present ordering against the OS rather than against the
// source, and so nothing above the platform layer has to name IsWindowVisible.
window_is_visible :: proc(w: ^Window) -> bool {
	if w.hwnd == nil {return false}
	return bool(win.IsWindowVisible(w.hwnd))
}

// Live Ctrl state, for gestures that aren't key presses (Ctrl+wheel).
Cursor_Kind :: enum u8 {
	Arrow,
	Hand,
	IBeam,
	SizeWE, // horizontal resize, e.g. hovering/dragging the Markdown Split divider
}

// What the pointer should look like over the client area. Set per frame by the
// program; WM_SETCURSOR applies it. Setting it every frame is deliberate — the
// program decides from live state (is Ctrl held, is the pointer over a link)
// rather than trying to track enter/leave events.
window_set_cursor :: proc(w: ^Window, k: Cursor_Kind) {w.cursor = k}

// Headless seam. These three read the *physical* keyboard, not a queued event,
// so a frame built by a windowless measurement mode would still branch on
// whatever the person at the keyboard happens to be holding — Ctrl alone adds a
// link-underline quad per visible link to `drawcount`'s reading. A measurement
// whose value depends on that is not a measurement. Off in the product, where
// reading the real keyboard is exactly the point.
@(private)
keys_ignored: bool

keys_ignore_physical :: proc(on: bool) {keys_ignored = on}

key_ctrl_down :: proc() -> bool {
	if keys_ignored {return false}
	return mod_down(win.VK_CONTROL)
}

key_shift_down :: proc() -> bool {
	if keys_ignored {return false}
	return mod_down(win.VK_SHIFT)
}

key_alt_down :: proc() -> bool {
	if keys_ignored {return false}
	return mod_down(win.VK_MENU)
}

// Ask the window to close, exactly as the ✕ button does.
window_request_close :: proc(w: ^Window) {
	win.PostMessageW(w.hwnd, win.WM_CLOSE, 0, 0)
}

// A question of a close is up, and the close can come from the taskbar, with this
// window minimized or behind others: a minimized window is restored, and one in the
// background flashes until it is activated. The foreground is never taken by force.
// Nothing in a driven instance: it is never on screen.
window_ask_attention :: proc(w: ^Window) {
	when NEWTPAD_TESTS {if g_drive.on {return}}
	if w.hwnd == nil {return}
	if win.IsIconic(w.hwnd) {win.ShowWindow(w.hwnd, win.SW_RESTORE)}
	if win.GetForegroundWindow() == w.hwnd {return}
	info := FLASHWINFO{cbSize = size_of(FLASHWINFO), hwnd = w.hwnd, dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG}
	FlashWindowEx(&info)
}

// Work area (screen minus taskbar) of the monitor this window is on.
@(private)
monitor_work_area :: proc(hwnd: win.HWND) -> (win.RECT, bool) {
	mon := win.MonitorFromWindow(hwnd, .MONITOR_DEFAULTTONEAREST)
	if mon == nil {
		return {}, false
	}
	mi: win.MONITORINFO
	mi.cbSize = size_of(mi)
	if !win.GetMonitorInfoW(mon, &mi) {
		return {}, false
	}
	return mi.rcWork, true
}

// Cursor position in this window's client coordinates (for title-bar button
// hover, since the buttons are non-client and don't get WM_MOUSEMOVE).
// Clear the one-shot button presses -- the ones a frame either consumes or
// discards, never carries forward.
//
// `mouse_pressed` (left) is NOT among them: the caret path claims every left
// press that reaches it, so it has a terminal consumer and clears itself. The
// right and middle buttons have none. A right press that landed on the canvas, or
// in a document that is not a grid, would otherwise still be pending next frame
// and open a menu nobody asked for; a middle press in the document body used to
// latch true for the REST OF THE SESSION, because all five of its clears were
// region-conditional (the palette, the tab strip, a read-only surface, the bottom
// bar, the top chrome) and none covered an ordinary editable document.
//
// What that latch cost was out of proportion to the flag: the main loop counts it
// as input, so `last_input` refreshed every frame forever -- the 2 s debounced
// session autosave never ran again, the caret stopped blinking, the app never
// idled, and the next Ctrl+P opened already "clicked" at the stale coordinate.
//
// It is a proc rather than two lines inline so the invariant has a name and a
// test can call it. Add a button here when you add one to Window.
window_clear_oneshot_presses :: proc(w: ^Window) {
	w.mouse_right_pressed = false
	w.mouse_middle_pressed = false
}

// A click at a client point that no mouse made: a screen reader's press on a control. The frame
// that asked for it handles the press as any other, and the next one finds the button up.
window_click :: proc(w: ^Window, x, y: i32) {
	w.mouse_x, w.mouse_y = x, y
	w.kbd_nav = false
	w.mouse_pressed, w.mouse_down, w.click_ends = true, true, true
	w.press_at = time.tick_now()
	w.click_count, w.mouse_count = 1, 1
	w.mouse_shift = false
	w.last_click_x = -10_000 // no half of a double click
}

@(optimization_mode = "favor_size")
window_cursor_client :: #force_no_inline proc(w: ^Window) -> (x, y: i32) {
	// A windowless Window (the headless render path: no hwnd, just a size) has
	// no client space to map into. ScreenToClient(nil) FAILS SILENTLY and leaves
	// the point in SCREEN coordinates, so every hover hit-test downstream —
	// tabs, the menu bar, the palette, the history panel — would read the
	// physical mouse position as though it were inside the window and light up
	// whatever it landed on. Report a point outside every widget instead, so a
	// headless frame draws no hover state at all.
	if w.hwnd == nil {return -1, -1}
	// Driven: the virtual pointer, never the owner's real one.
	when NEWTPAD_TESTS {
		if g_drive.on {return g_drive.px, g_drive.py}
	}
	pt: win.POINT
	win.GetCursorPos(&pt)
	win.ScreenToClient(w.hwnd, &pt)
	return pt.x, pt.y
}

// The pointer in SCREEN pixels, independent of any window. The tear-off needs it
// to place the new window where the tab was dropped, and by then the point is
// outside the source window's client area, where window_mouse's ScreenToClient
// answer is a negative number rather than a position on the desktop.
// "Let Windows choose", for window_create's x/y. Exposed so the program layer can
// name the default without importing core:sys/windows, which the layer rules keep
// on this side of the seam.
WINDOW_POS_DEFAULT :: i32(win.CW_USEDEFAULT)

cursor_screen :: proc() -> (x, y: i32) {
	// Driven: the virtual pointer mapped through the window's position.
	when NEWTPAD_TESTS {
		if g_drive.on && g_drive.hwnd != nil {
			vp := win.POINT{g_drive.px, g_drive.py}
			win.ClientToScreen(g_drive.hwnd, &vp)
			return vp.x, vp.y
		}
	}
	pt: win.POINT
	win.GetCursorPos(&pt)
	return pt.x, pt.y
}

window_set_title :: proc(w: ^Window, title: string) {
	win.SetWindowTextW(w.hwnd, win.utf8_to_wstring(title, context.temp_allocator))
}

// The first files to open, oldest first, up to len(out). Copies, in temp memory: a
// path that arrives while the program opens these can move the queue.
window_open_requests :: proc(w: ^Window, out: []string) -> int {
	w.open_taken = min(w.open_count, len(out))
	at := 0
	for i in 0 ..< w.open_taken {
		n := open_entry_len(w, at)
		out[i] = strings.clone(string(w.open_buf[at + 4:][:n]), context.temp_allocator)
		at += 4 + n
	}
	return w.open_taken
}

// The paths of the last window_open_requests are done with, and only those. When more
// are waiting, the window gets a message, so that the frame loop does not sleep on them.
window_clear_open_requests :: proc(w: ^Window) {
	at := 0
	for _ in 0 ..< w.open_taken {at += 4 + open_entry_len(w, at)}
	if at > 0 {runtime.mem_copy(w.open_buf, w.open_buf[at:], w.open_len - at)}
	w.open_len -= at
	w.open_count -= w.open_taken
	w.open_taken = 0
	if w.open_count > 0 {
		if w.hwnd != nil {win.PostMessageW(w.hwnd, win.WM_NULL, 0, 0)}
	} else if w.open_buf != nil {
		win.HeapFree(win.GetProcessHeap(), 0, w.open_buf)
		w.open_buf, w.open_cap = nil, 0
	}
}

@(private = "file")
open_entry_len :: proc "contextless" (w: ^Window, at: int) -> int {
	n: u32
	runtime.mem_copy(&n, w.open_buf[at:], size_of(n))
	return int(n)
}

// Room for `n` more bytes of the queue, or false (no memory). The process heap and no
// Odin allocator: this runs in wnd_proc, which has no context (WM_DROPFILES says why).
@(private = "file")
open_reserve :: proc "contextless" (w: ^Window, n: int) -> bool {
	if w.open_len + n <= w.open_cap {return true}
	cap := max(w.open_len + n, w.open_cap * 2, 4096)
	heap := win.GetProcessHeap()
	p := win.HeapAlloc(heap, 0, uint(cap)) if w.open_buf == nil else win.HeapReAlloc(heap, 0, w.open_buf, uint(cap))
	if p == nil {return false}
	w.open_buf, w.open_cap = ([^]u8)(p), cap
	return true
}

// One more path at the end of the queue. False when it is empty, longer than a path
// can be, or when there is no memory: then the caller still has it.
window_open_push :: proc "contextless" (w: ^Window, path: []u8) -> bool {
	if len(path) == 0 || len(path) > 3 * OPEN_PATH_MAX || !open_reserve(w, 4 + len(path)) {return false}
	n := u32(len(path))
	runtime.mem_copy(w.open_buf[w.open_len:], &n, size_of(n))
	runtime.mem_copy(w.open_buf[w.open_len + 4:], raw_data(path), len(path))
	w.open_len += 4 + len(path)
	w.open_count += 1
	return true
}

// Every path of a drop, into the queue. The wide path is read into the queue's own
// free end, past the room for its UTF-8 form, so no path needs a buffer of its own.
// Never inlined: wnd_proc runs for every message of the window.
@(private = "file")
drop_take :: #force_no_inline proc "contextless" (w: ^Window, hdrop: win.HDROP) {
	for i in 0 ..< win.DragQueryFileW(hdrop, 0xFFFFFFFF, nil, 0) {
		// The length without the NUL. DragQueryFileW cuts a path into a buffer that is
		// too small and does not say so, so the buffer is made for this path.
		units := int(win.DragQueryFileW(hdrop, i, nil, 0))
		if !drop_wide_fits(units + 1) {continue}
		room := 4 + 3 * units + 1 // one more, to start the wide path at an even address
		if !open_reserve(w, room + 2 * (units + 1)) {continue}
		at := w.open_len + room
		if (uintptr(w.open_buf) + uintptr(at)) & 1 != 0 {at -= 1}
		wide := ([^]u16)(w.open_buf[at:])
		got := int(win.DragQueryFileW(hdrop, i, win.LPWSTR(wide), u32(units + 1)))
		s, ok := drop_path_convert(wide[:got], w.open_buf[w.open_len + 4:][:3 * units])
		if !ok {continue}
		n := u32(len(s))
		runtime.mem_copy(w.open_buf[w.open_len:], &n, size_of(n))
		w.open_len += 4 + len(s)
		w.open_count += 1
	}
}

// Is this a length that a path can have, the null terminator included? Anything longer
// is skipped, never cut: a cut path can be another file's. "contextless" so it can be
// called from wnd_proc, a raw WNDPROC with no Odin context of its own.
drop_wide_fits :: proc "contextless" (need: int) -> bool {
	return need > 0 && need <= OPEN_PATH_MAX
}

// Convert a wide path DragQueryFileW has already copied into `out`, a
// caller-owned UTF-8 buffer. Calls WideCharToMultiByte directly rather than
// core:sys/windows's wstring_to_utf8: that helper is an ordinary
// "odin"-convention proc, so even though its buffer-based overload doesn't
// itself allocate, calling it still requires an Odin context at the call
// site -- which would force wnd_proc to fabricate one via
// runtime.default_context(), silently resetting context.assertion_failure_proc
// away from diag_assert_fail (main() sets that once so it propagates down the
// whole frame loop -- see main.odin). Going straight to the Win32 call keeps
// this "contextless" and sidesteps the question entirely.
//
// A name with half a surrogate pair in it has no UTF-8 form. It arrives with the
// replacement character there, so the open of it fails and says so.
//
// Fails (empty path, ok=false) if the UTF-8 form does not fit in `out`: three bytes
// per UTF-16 unit always do.
drop_path_convert :: proc "contextless" (wide: []u16, out: []u8) -> (path: string, ok: bool) {
	if len(wide) == 0 {return}
	need := win.WideCharToMultiByte(win.CP_UTF8, 0, win.wstring(raw_data(wide)), win.c_int(len(wide)), nil, 0, nil, nil)
	if need == 0 || int(need) > len(out) {return}
	got := win.WideCharToMultiByte(win.CP_UTF8, 0, win.wstring(raw_data(wide)), win.c_int(len(wide)), raw_data(out), need, nil, nil)
	if got == 0 {return}
	return string(out[:got]), true
}

@(private)
wnd_proc :: proc "system" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
	// Stash the Window pointer in GWLP_USERDATA on creation, then recover it.
	if msg == win.WM_NCCREATE {
		cs := (^win.CREATESTRUCTW)(uintptr(lparam))
		win.SetWindowLongPtrW(hwnd, win.GWLP_USERDATA, win.LONG_PTR(uintptr(cs.lpCreateParams)))
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}

	w := (^Window)(uintptr(win.GetWindowLongPtrW(hwnd, win.GWLP_USERDATA)))
	if w == nil {
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}

	if msg == WM_GETOBJECT {
		if r, taken := uia_get_object(w, wparam, lparam); taken {return r}
		return win.DefWindowProcW(hwnd, msg, wparam, lparam)
	}
	uia_note_message()

	// Driven: real input never lands. Only what drive_send injects does.
	when NEWTPAD_TESTS {
		if msg == WM_DRIVE_POST_END {
			drive_post_end(hwnd)
			return 0
		}
		if drive_post_fake(msg, wparam, lparam) {return 0}
		if g_drive.on && !g_drive.injecting && drive_is_input_msg(msg) && !drive_post_takes(msg) {
			return drive_swallow(hwnd, msg, wparam, lparam)
		}
	}

	switch msg {
	case win.WM_SYSCOMMAND:
		// Restore or Maximize asked of a full screen (Win+Down, Win+Up): it goes back to
		// what it was. Done by Windows, it would leave the size of one and the state of
		// the other. A minimized one is only shown again.
		sc := wparam & 0xFFF0
		if w.full.on && (sc == win.SC_RESTORE || sc == win.SC_MAXIMIZE) && !bool(win.IsIconic(hwnd)) {
			window_full_screen_toggle(w)
			return 0
		}
		// Driven: Windows' own Restore, Maximize and Minimize show a hidden window.
		when NEWTPAD_TESTS {
			if g_drive.on && g_drive.hidden && (sc == win.SC_RESTORE || sc == win.SC_MAXIMIZE || sc == win.SC_MINIMIZE) {return 0}
		}
	case win.WM_CLOSE, win.WM_DESTROY:
		w.should_close = true
		if msg == win.WM_DESTROY {
			w.destroyed = true
			uia_close(w)
		}
		return 0
	case win.WM_COPYDATA:
		// Another instance handing us a file to open. The payload is only valid
		// for the duration of this call, so copy it out now.
		cds := (^win.COPYDATASTRUCT)(uintptr(lparam))
		if cds == nil || cds.lpData == nil || (cds.dwData != OPEN_REQUEST && cds.dwData != WAIT_REQUEST) {break}
		// 0: not taken, and the other instance opens the file itself.
		entry := (cast([^]u8)cds.lpData)[:cds.cbData]
		if (cds.dwData == WAIT_REQUEST) != (len(entry) > 0 && entry[0] == WAIT_MARK) {return 0}
		return 1 if window_open_push(w, entry) else 0
	case win.WM_QUERYENDSESSION:
		// Logoff, restart or shutdown. The program writes its unsaved text NOW,
		// synchronously (the process may be ended at any point after this returns),
		// and says yes when all of it is on disk. When some of it cannot be written,
		// the answer is no with a reason, which Windows shows with "Sign out anyway"
		// and "Cancel"; the frame loop then asks about each tab. No dialog is raised
		// from here.
		kept := !w.end_session_block
		if !kept {ShutdownBlockReasonCreate(hwnd, END_SESSION_REASON)}
		if w.on_end_session != nil {kept = w.on_end_session(w.end_session_user, false)}
		if kept {
			ShutdownBlockReasonDestroy(hwnd)
			return 1
		}
		ShutdownBlockReasonCreate(hwnd, END_SESSION_REASON)
		w.should_close = true // the gate asks (window_close_request)
		return 0
	case win.WM_ENDSESSION:
		if wparam == 0 {ShutdownBlockReasonDestroy(hwnd)} // the session goes on
		// wParam TRUE: the session really is ending. Flush once more -- anything
		// typed between the query and now, and what the query could not place -- and
		// return; the process can be ended as soon as this returns.
		if wparam != 0 && w.on_end_session != nil {w.on_end_session(w.end_session_user, true)}
		return 0
	case win.WM_DROPFILES:
		// Explorer drop. The same queue as WM_COPYDATA above.
		//
		// No Odin context needed: DragQueryFileW and the process heap are raw Win32
		// calls, so nothing here reads `context`. That matters because wnd_proc is
		// invoked directly by the OS as a raw WNDPROC and has no context
		// flowing in the way an ordinary call gets one -- establishing one
		// with `context = runtime.default_context()` (the fix that made this
		// compile originally) is not free: it would silently reset
		// context.assertion_failure_proc away from diag_assert_fail, which
		// main() sets once specifically so it propagates down the whole frame
		// loop's context (see main.odin). A panic or bounds check hit from in
		// here would then skip the crash/log path the rest of the app gets.
		// Staying context-free sidesteps the question rather than getting it
		// wrong; on_resize/on_dpi in main.odin call default_context() too, but
		// they live in package main and can reassign assertion_failure_proc
		// there directly -- this file (package platform) cannot reach
		// diag_assert_fail without inverting the platform/program layering.
		hdrop := win.HDROP(uintptr(wparam))
		drop_take(w, hdrop)
		win.DragFinish(hdrop)
		return 0
	case win.WM_NCCALCSIZE:
		if wparam == 0 {
			break // wParam==FALSE: let DefWindowProc handle it
		}
		// Remove the caption: leave the client rect = full window rect. When
		// maximized, inset by the frame so we don't overflow the monitor/taskbar.
		// A full screen has no frame, also when it was maximized before.
		if bool(win.IsZoomed(hwnd)) && !w.full.on {
			p := (^NCCALCSIZE_PARAMS)(uintptr(lparam))
			// ...ForDpi: the plain GetSystemMetrics returns primary-monitor values
			// once the process is per-monitor aware, so a window maximized on a
			// different-DPI monitor would inset by the wrong amount and either
			// overflow the taskbar or fall short of it.
			fx := win.GetSystemMetricsForDpi(win.SM_CXFRAME, w.dpi) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, w.dpi)
			fy := win.GetSystemMetricsForDpi(win.SM_CYFRAME, w.dpi) + win.GetSystemMetricsForDpi(win.SM_CXPADDEDBORDER, w.dpi)
			p.rgrc[0].left += fx
			p.rgrc[0].right -= fx
			p.rgrc[0].top += fy
			p.rgrc[0].bottom -= fy
		}
		return 0
	case win.WM_GETMINMAXINFO:
		// Scaled at the moment it is asked, not cached: this arrives before the
		// first WM_DPICHANGED on a non-96 monitor, and it arrives again after
		// each one, so reading the window's current DPI here is both simpler and
		// more correct than keeping a mirrored value in step.
		mmi := (^win.MINMAXINFO)(uintptr(lparam))
		mmi.ptMinTrackSize.x, mmi.ptMinTrackSize.y = window_min_size(w.dpi)
		return 0
	case win.WM_SETTINGCHANGE:
		// Only the light/dark switch is ours. lParam is a wide string naming the
		// area that changed; compared by hand because this proc is contextless.
		if lparam != 0 && wide_equals((^u16)(uintptr(lparam)), "ImmersiveColorSet") {
			w.theme_changed = true
		}
		// High contrast is announced with SPI_SETHIGHCONTRAST in wParam; any
		// setting change re-reads it (one SystemParametersInfo, cheap and rare).
		w.contrast_changed = true
		wheel_settings_read(w)
	case win.WM_SYSCOLORCHANGE:
		w.contrast_changed = true
	case win.WM_DPICHANGED:
		// Order matters. The SetWindowPos below sends WM_NCCALCSIZE and WM_SIZE
		// nested, and WM_SIZE runs the program's repaint callback — so the DPI and
		// the program's layout metrics must both already be current, or that
		// nested frame draws at the old scale against the new physical size and
		// WM_NCCALCSIZE insets using the old DPI.
		w.dpi = clamp_dpi(u32(wparam & 0xFFFF)) // LOWORD; X and Y are equal on Windows
		w.dpi_changed = true
		if w.on_dpi != nil {
			w.on_dpi(w.dpi_user)
		}
		// Honoring the suggested rect is not optional: ignoring it breaks
		// cursor-relative position when dragging across monitors and can put the
		// window into a recursive DPI-change cycle.
		if sug := (^win.RECT)(uintptr(lparam)); sug != nil {
			win.SetWindowPos(
				hwnd,
				nil,
				sug.left,
				sug.top,
				sug.right - sug.left,
				sug.bottom - sug.top,
				win.SWP_NOZORDER | win.SWP_NOACTIVATE,
			)
		}
		return 0
	case win.WM_NCHITTEST:
		pt := win.POINT{i32(i16(lparam & 0xFFFF)), i32(i16((lparam >> 16) & 0xFFFF))}
		win.ScreenToClient(hwnd, &pt)
		return win.LRESULT(window_nc_hit(w, pt.x, pt.y, bool(win.IsZoomed(hwnd))))
	case win.WM_NCLBUTTONDOWN:
		switch wparam {
		case HT_MINBUTTON:
			// Driven: a no-op, visible or hidden. Any ShowWindow would SHOW a
			// --hidden window, and where a minimized window with no taskbar button
			// lands (possibly the primary monitor's bottom-left) was never
			// measured; drive_press_allowed refuses the press, and this is the
			// second line.
			when NEWTPAD_TESTS {
				if g_drive.on {return 0}
			}
			win.ShowWindow(hwnd, win.SW_MINIMIZE)
			return 0
		case HT_MAXBUTTON:
			if w.full.on {
				window_full_screen_toggle(w) // the way back with the mouse
				return 0
			}
			// Driven: a no-op. SW_MAXIMIZE is documented to activate and would show
			// a hidden window (spec risk R1, unmeasured); drive_button refuses the
			// press, and this is the second line.
			when NEWTPAD_TESTS {
				if g_drive.on {return 0}
			}
			win.ShowWindow(hwnd, win.SW_RESTORE if bool(win.IsZoomed(hwnd)) else win.SW_MAXIMIZE)
			return 0
		case HT_CLOSE:
			win.PostMessageW(hwnd, win.WM_CLOSE, 0, 0)
			return 0
		}
	case win.WM_NCRBUTTONDOWN:
		// Over the drag area the release opens the menu (below); the press is ours
		// so DefWindowProc starts nothing of its own.
		if wparam == HT_CAPTION {return 0}
	case win.WM_NCRBUTTONUP:
		// A right-click on the title row's drag area (the mark, the gaps between
		// tabs, the empty row): the system menu at the pointer. DefWindowProc's own
		// answer (WM_CONTEXTMENU, then the menu over a caption) opened nothing on
		// this captionless window. The tabs, the menu
		// titles and the other controls are HTCLIENT, so their right-click is a
		// WM_RBUTTONDOWN and stays theirs; the caption buttons fall through.
		if wparam == HT_CAPTION {
			window_system_menu(w, i32(i16(lparam & 0xFFFF)), i32(i16((lparam >> 16) & 0xFFFF)))
			return 0
		}
	case win.WM_SIZE:
		w.width = i32(lparam & 0xFFFF)
		w.height = i32((lparam >> 16) & 0xFFFF)
		w.maximized = bool(win.IsZoomed(hwnd))
		if w.on_resize != nil {
			w.on_resize(w.resize_user) // repaint live during the modal resize loop
		} else {
			w.resized = true // pre-callback (startup): main handles the resize
		}
		return 0
	case win.WM_SETCURSOR:
		// Only the client area; the caption and borders keep the system's own
		// cursors (resize arrows at the edges) by falling through.
		if (u32(lparam) & 0xFFFF) == win.HTCLIENT {
			win.SetCursor(w.cursors[w.cursor])
			return 1
		}
	case win.WM_MOUSEWHEEL, win.WM_MOUSEHWHEEL:
		wheel_message(w, wparam, lparam, msg == win.WM_MOUSEHWHEEL)
		return 0
	case win.WM_CHAR:
		r := rune(wparam)
		// wparam is a UTF-16 code unit, not a rune. Anything outside the BMP -- an
		// emoji from Win+., most IME output above U+FFFF -- arrives as TWO WM_CHARs,
		// a high surrogate then a low one. Treating each as a rune inserted two lone
		// surrogates, which cannot be encoded as valid UTF-8: the document came out
		// mojibake and other editors read the saved file as corrupt.
		switch {
		case r >= 0xD800 && r <= 0xDBFF:
			w.pending_high = u16(r) // wait for the low half
			return 0
		case r >= 0xDC00 && r <= 0xDFFF:
			if w.pending_high == 0 {
				return 0 // orphan low surrogate: drop rather than insert garbage
			}
			r = 0x10000 + (rune(w.pending_high) - 0xD800) << 10 + (r - 0xDC00)
			w.pending_high = 0
		}
		if r < 32 || r == 0x7F {input_control_char(w, r, lparam)} else {input_text_char(w, r, lparam)}
		return 0
	case win.WM_SYSCHAR:
		// Alt+Space: the system menu, at the window's top-left under the title row,
		// where Windows puts it for a window with a caption. It used to be swallowed
		// below with every other Alt character, so DefWindowProc never turned it into
		// SC_KEYMENU and Alt+Space did nothing.
		if wparam == win.WPARAM(' ') {
			row := w.caption_row_h if w.caption_row_h > 0 else w.titlebar_h
			pt := win.POINT{0, row}
			win.ClientToScreen(hwnd, &pt)
			window_system_menu(w, pt.x, pt.y)
			return 0
		}
		// Still swallowed so DefWindowProc doesn't beep or run its own mnemonic
		// lookup — but the character is captured first. Mnemonics must match on
		// the CHARACTER, not the virtual key: VK codes are layout-dependent (the
		// key printed "A" sends VK_Q on AZERTY), so a VK-based mnemonic would
		// silently address the wrong menu on non-US keyboards.
		if r := rune(wparam); r >= 32 {window_input_push(w, input_char_event(w, .Sys_Char, r, lparam))}
		return 0
	case win.WM_SYSKEYUP:
		w.down_vk = 0
		// A bare Alt press-and-release is the "enter menu mode" gesture. It only
		// counts if no other key was pressed while Alt was held, which is what
		// separates it from Alt+Z. Returning 0 (rather than falling through)
		// stops DefWindowProc synthesizing WM_SYSCOMMAND/SC_KEYMENU — otherwise
		// the OS enters its own system-menu keyboard mode at the same time as
		// ours and eats the next letter (e.g. "n" = Minimize).
		if wparam == win.WPARAM(win.VK_MENU) {
			if !w.alt_used {window_input_push(w, {kind = .Alt_Tap})}
			w.alt_down = false
			return 0
		}
		if wparam == win.WPARAM(win.VK_F10) {return 0} // its down was ours: never SC_KEYMENU
	case win.WM_KEYUP:
		w.down_vk = 0
		// Alt let go while Ctrl is held (an AltGr can end so): no tap, and Alt is up.
		if wparam == win.WPARAM(win.VK_MENU) {w.alt_down = false}
		if wparam == win.WPARAM(win.VK_F10) {return 0}
		// The Apps key opens on RELEASE, as Windows' own WM_CONTEXTMENU does; the
		// down is swallowed below. Not passed on, so DefWindowProc does not raise
		// a second request as WM_CONTEXTMENU(-1).
		if wparam == win.WPARAM(win.VK_APPS) {
			context_key(w)
			return 0
		}
	case win.WM_CONTEXTMENU:
		// lParam -1 is a keyboard request from something other than our own two
		// keys (they never reach DefWindowProc). A request WITH a point comes from
		// a right-button release: it queues nothing (the menu already opened on the
		// press) and goes on to DefWindowProc exactly as before -- which does
		// nothing over the client area (this window has no menu). A right-click on
		// the caption never gets here: WM_NCRBUTTONUP opens the system menu itself.
		if i32(uintptr(lparam)) == -1 {
			context_key(w)
			return 0
		}
	case win.WM_CAPTURECHANGED:
		// Capture lost to a dialog, the file picker, or another window. The
		// matching WM_LBUTTONUP goes there, not here, so without this mouse_down
		// stays true forever and the caret is dragged to the last known position
		// every frame — recoverable only by clicking again.
		w.mouse_down, w.held.down = false, false
		return 0
	case win.WM_ACTIVATE:
		// Losing activation must close any open menu. Without this, Alt+Tabbing
		// away leaves the dropdown drawn and the app in menu mode, tracking a
		// cursor that is now driving a different window.
		w.active = (wparam & 0xFFFF) != 0
		if !w.active {
			window_caret_set(w, {}) // now, not at the next frame: another window may make its own
			window_input_push(w, {kind = .Focus_Lost})
			w.alt_down, w.alt_used = false, false
			w.down_vk = 0 // its key-up goes to the other window
			w.mouse_down, w.held.down = false, false // a drag cannot continue into another window
		}
		return 0
	case win.WM_KEYDOWN, win.WM_SYSKEYDOWN:
		// WM_SYSKEYDOWN carries Alt combos (e.g. Alt+Z). Translate and queue keys
		// we recognize; let DefWindowProc handle the rest (Alt+F4, Alt+Space).
		input_key_down(w, wparam, lparam)
		if wparam == win.WPARAM(win.VK_MENU) {
			// A fresh press. With Ctrl held it is AltGr or a chord, never a tap.
			if !w.alt_down {w.alt_used = mod_down(win.VK_CONTROL)}
			w.alt_down = true
			return 0 // see WM_SYSKEYUP
		}
		if w.alt_down {w.alt_used = true} // Alt is a modifier here, not a tap
		key := vk_to_key(wparam)
		ctrl := mod_down(win.VK_CONTROL)
		shift := mod_down(win.VK_SHIFT)
		alt := mod_down(win.VK_MENU)
		// Shift+F10 is the context-menu key's other form. Asked BEFORE the
		// Windows-owned check (F10 arrives as WM_SYSKEYDOWN even without Alt), and
		// never passed on: DefWindowProc would raise WM_CONTEXTMENU(-1) -- a second
		// request -- and arm the menu-bar loop for the F10 up. Auto-repeat does not
		// reopen: only the first down (bit 30 clear) asks.
		if is_shift_f10(key, ctrl, shift, alt) {
			if (u32(uintptr(lparam)) >> 30) & 1 == 0 {context_key(w)}
			return 0
		}
		// The Apps key acts on its up (WM_KEYUP above); its down is only swallowed.
		if key == .Apps {return 0}
		if key == .None || key_belongs_to_windows(key, msg == win.WM_SYSKEYDOWN) {
			break
		}
		w.kbd_nav = true
		window_input_push(w, input_event(.Key, key, 0, lparam))
		return 0
	case win.WM_LBUTTONDOWN:
		lp := u32(uintptr(lparam))
		xi := int(lp & 0xFFFF);if xi >= 0x8000 {xi -= 0x10000}
		yi := int(lp >> 16);if yi >= 0x8000 {yi -= 0x10000}
		x, y := i32(xi), i32(yi)
		now, dbl := click_now()
		if now - w.last_click_ms < dbl && abs(x - w.last_click_x) < 4 && abs(y - w.last_click_y) < 4 {
			w.click_count += 1
			if w.click_count > 3 {w.click_count = 1}
		} else {
			w.click_count = 1
		}
		w.last_click_ms = now;w.last_click_x = x;w.last_click_y = y
		w.mouse_x = x;w.mouse_y = y
		w.kbd_nav = false
		w.mouse_pressed = true
		w.press_at = message_tick()
		w.mouse_count = w.click_count
		w.mouse_shift = mod_down(win.VK_SHIFT)
		w.mouse_down = true
		if w.alt_down {w.alt_used = true} // Alt is a modifier here, not a tap
		// Not when driven: capture only keeps moves arriving from outside the
		// window, injected moves can carry any coordinate, and capture would make
		// the owner's real pointer ours for the length of the drag.
		capture := true
		when NEWTPAD_TESTS {capture = !g_drive.on}
		if capture {win.SetCapture(hwnd)}
		return 0
	case win.WM_MOUSEMOVE:
		if w.mouse_down {
			lp := u32(uintptr(lparam))
			xi := int(lp & 0xFFFF);if xi >= 0x8000 {xi -= 0x10000}
			yi := int(lp >> 16);if yi >= 0x8000 {yi -= 0x10000}
			w.mouse_x = i32(xi);w.mouse_y = i32(yi)
		}
		return 0
	case win.WM_LBUTTONUP:
		w.mouse_down = false
		release := true
		when NEWTPAD_TESTS {release = !g_drive.on}
		if release {win.ReleaseCapture()}
		return 0
	case win.WM_MBUTTONDOWN:
		lp := u32(uintptr(lparam))
		xi := int(lp & 0xFFFF);if xi >= 0x8000 {xi -= 0x10000}
		yi := int(lp >> 16);if yi >= 0x8000 {yi -= 0x10000}
		w.mouse_x = i32(xi);w.mouse_y = i32(yi)
		w.mouse_middle_pressed = true
		w.press_at = message_tick()
		return 0
	case win.WM_RBUTTONDOWN:
		// Same shape as the middle button above: record where it happened and set
		// the flag. `return 0` here only accounts for WM_RBUTTONDOWN itself -- it
		// does not stop WM_CONTEXTMENU, which Windows raises from the UP message
		// (WM_RBUTTONUP, or WM_NCRBUTTONUP for a non-client click), not the down
		// one. This file has no case for either UP message, so it falls through to
		// DefWindowProcW unchanged and WM_CONTEXTMENU still fires -- and the
		// WM_CONTEXTMENU case above queues nothing for one that carries a point
		// (the menu already opened on this press) and hands it to DefWindowProc,
		// which has no window menu to open over the client area.
		lp := u32(uintptr(lparam))
		xi := int(lp & 0xFFFF);if xi >= 0x8000 {xi -= 0x10000}
		yi := int(lp >> 16);if yi >= 0x8000 {yi -= 0x10000}
		w.mouse_x = i32(xi);w.mouse_y = i32(yi)
		// kbd_nav, same as WM_LBUTTONDOWN above: a right press is mouse input same
		// as a left one, and the focus ring the UI design 18 gates on this is not
		// supposed to survive ANY click.
		w.kbd_nav = false
		w.mouse_right_pressed = true
		w.press_at = message_tick()
		return 0
	}
	return win.DefWindowProcW(hwnd, msg, wparam, lparam)
}

// The UI design 1.6, Follow Windows: does Windows want LIGHT apps? Reads
// HKCU\...\Themes\Personalize\AppsUseLightTheme. 1 or missing -> light; 0 ->
// dark (system_light_from_reg holds the rule). One registry read; the program
// caches it and calls this again only when WM_SETTINGCHANGE names
// "ImmersiveColorSet" (Window.theme_changed). Never called by a headless or
// driven instance: their answer is set, so a test cannot depend on the machine.
system_apps_use_light :: proc() -> bool {
	val: u32
	size := u32(size_of(val))
	st := win.RegGetValueW(
		win.HKEY_CURRENT_USER,
		win.L(`Software\Microsoft\Windows\CurrentVersion\Themes\Personalize`),
		win.L("AppsUseLightTheme"),
		win.RRF_RT_REG_DWORD,
		nil,
		&val,
		&size,
	)
	return system_light_from_reg(val, st == 0)
}

// The rule on its own, so a test can drive every case without a registry.
system_light_from_reg :: proc(value: u32, present: bool) -> bool {
	return !present || value != 0
}

// High contrast: the six system colors a high-contrast theme is
// built from, as linear-ready sRGB floats (alpha 1).
Sys_Colors :: struct {
	window, window_text, gray_text, highlight, highlight_text, hotlight: [4]f32,
}

// Is Windows' high-contrast mode on, and its colors. Read at start and again
// when WM_SETTINGCHANGE or WM_SYSCOLORCHANGE arrives (Window.contrast_changed).
// Never called by a headless or driven instance: the driver sets the answer.
@(optimization_mode = "favor_size")
system_high_contrast :: proc() -> (on: bool, c: Sys_Colors) {
	HIGHCONTRASTW :: struct {
		cbSize, dwFlags:   u32,
		lpszDefaultScheme: rawptr,
	}
	HCF_HIGHCONTRASTON :: 0x1
	hc := HIGHCONTRASTW{cbSize = size_of(HIGHCONTRASTW)}
	if !win.SystemParametersInfoW(win.SPI_GETHIGHCONTRAST, size_of(HIGHCONTRASTW), &hc, 0) {return}
	on = hc.dwFlags & HCF_HIGHCONTRASTON != 0
	col :: proc(i: i32) -> [4]f32 {
		v := win.GetSysColor(i) // 0x00BBGGRR
		return {f32(v & 0xff) / 255, f32((v >> 8) & 0xff) / 255, f32((v >> 16) & 0xff) / 255, 1}
	}
	c.window, c.window_text, c.gray_text = col(5), col(8), col(17) // COLOR_WINDOW, _WINDOWTEXT, _GRAYTEXT
	c.highlight, c.highlight_text, c.hotlight = col(13), col(14), col(26) // COLOR_HIGHLIGHT, _HIGHLIGHTTEXT, _HOTLIGHT
	return
}

// Windows' "Animation effects" setting (SPI_GETCLIENTAREAANIMATION). False
// means every UI duration is 0. True when the call fails.
system_client_animation :: proc() -> bool {
	SPI_GETCLIENTAREAANIMATION :: 0x1042
	on: win.BOOL = true
	if !win.SystemParametersInfoW(SPI_GETCLIENTAREAANIMATION, 0, &on, 0) {return true}
	return bool(on)
}

// DWMWA_USE_IMMERSIVE_DARK_MODE (20): the DWM border, the snap preview and the
// system menu follow the theme's base, not Windows'. A no-op before
// Windows 10 20H1, which is harmless.
DWMWA_USE_IMMERSIVE_DARK_MODE :: 20
window_set_dark_frame :: proc(w: ^Window, dark: bool) {
	if w == nil || w.hwnd == nil {return}
	v := win.BOOL(dark)
	DwmSetWindowAttribute(w.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &v, size_of(v))
}

// What the DWM holds for attribute 20, read back (follow_windows_test). ok=false
// where the DWM does not answer for it (before Windows 10 20H1).
window_get_dark_frame :: proc(w: ^Window) -> (dark: bool, ok: bool) {
	v: win.BOOL
	hr := DwmGetWindowAttribute(w.hwnd, DWMWA_USE_IMMERSIVE_DARK_MODE, &v, size_of(v))
	return bool(v), win.SUCCEEDED(hr)
}

// Deliver WM_SETTINGCHANGE to the window as Windows does, naming rea (empty
// = a null lParam). For followwindowstest: the real message through the real
// window procedure.
window_send_setting_change :: proc(w: ^Window, area: string) {
	lp: win.LPARAM
	if area != "" {lp = win.LPARAM(uintptr(rawptr(win.utf8_to_wstring(area, context.temp_allocator))))}
	win.SendMessageW(w.hwnd, win.WM_SETTINGCHANGE, 0, lp)
}

// Deliver WM_SYSCOLORCHANGE, as Windows does when the system colors change (hctest).
window_send_syscolor_change :: proc(w: ^Window) {
	win.SendMessageW(w.hwnd, win.WM_SYSCOLORCHANGE, 0, 0)
}

// A NUL-terminated wide string against an ASCII literal, without the context
// (the window procedure has none).
@(private = "file")
wide_equals :: proc "contextless" (p: ^u16, s: string) -> bool {
	q := ([^]u16)(p)
	for i in 0 ..< len(s) {
		if q[i] != u16(s[i]) {return false}
	}
	return q[len(s)] == 0
}