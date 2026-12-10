// Layer: platform -- the live driver's input half and its pipe. DEBUG ONLY: the
// whole file is inside `when NEWTPAD_TESTS`, so a release exe carries none of it.
//
// What this is for (docs/superpowers/specs/2026-12-09-live-driver-design.md): an
// agent drives a real Newtpad through its real frame loop -- keys, text, focus --
// without ever touching the physical keyboard, mouse or foreground. The rules this
// file exists to keep, all of them safety rules because the owner is using the
// same machine while it runs:
//
//   * Input is INJECTED, never synthesised at the OS: a same-thread SendMessageW
//     into the real wnd_proc, under `g_drive.injecting`. No SendInput, no
//     SetCursorPos, no PostMessage (a posted key reads the real modifier state
//     and TranslateMessage would type the wrong character).
//   * Every input message that did NOT arrive under that flag is dropped by
//     wnd_proc (drive_is_input_msg / drive_swallow). The owner's pointer passing
//     over a visible driven window, his wheel, a stray click: none of it lands.
//   * The window never activates: WS_EX_NOACTIVATE at create, SW_SHOWNOACTIVATE
//     at show (or nothing at all with --hidden), SW_SHOWMINNOACTIVE on minimize.
//   * Every live-OS read the frame makes (modifier keys, the cursor position, the
//     click clock) answers from the virtual state below instead.
//   * The window class and the single-instance mutex are namespaced, so a driven
//     process and the owner's real Newtpad can never find each other.
package platform

import "core:strings"
import win "core:sys/windows"

foreign import user32_drive "system:User32.lib"
foreign import advapi32_drive "system:Advapi32.lib"

when NEWTPAD_TESTS {

	@(default_calling_convention = "system")
	foreign user32_drive {
		@(link_name = "GetActiveWindow")
		drive_GetActiveWindow :: proc() -> win.HWND ---
	}
	@(default_calling_convention = "system")
	foreign advapi32_drive {
		@(link_name = "ConvertStringSecurityDescriptorToSecurityDescriptorW")
		drive_ConvertSddl :: proc(sddl: win.wstring, revision: u32, sd: ^rawptr, size: ^u32) -> win.BOOL ---
	}

	DRIVE_WAIT_MAX :: 4

	// The one global the context-free wnd_proc can read. Plain data, written only
	// on the main thread (the frame loop and wnd_proc share it).
	Drive_Input :: struct {
		on, hidden:       bool,
		injecting:        bool, // true only inside drive_send's SendMessageW
		ns:               string, // [a-z0-9-]{1,32}, validated by the program
		class_name:       string, // NewtpadWindowClass.drive.<ns>
		mutex_name:       string, // Local\NewtpadSingleInstance.drive.<ns>
		ctrl, shift, alt: bool, // the virtual GetKeyState
		px, py:           i32, // virtual pointer, client px; (-1,-1) = outside
		buttons:          u32, // MK_* bits of the buttons the driver holds down
		clock_ms:         u32, // virtual GetTickCount, for click counting only
		hwnd:             win.HWND,
		// Extra handles window_wait_message also waits on: the pipe's overlapped
		// event, and the parent process when there is one.
		wait:             [DRIVE_WAIT_MAX]win.HANDLE,
		wait_n:           int,
		parent:           win.HANDLE,
	}
	@(private)
	g_drive: Drive_Input

	// Turn drive mode on. Must run before instance_claim and window_create: the
	// mutex and the window class are both named from `ns`.
	drive_enable :: proc(ns: string, hidden: bool) -> bool {
		if len(ns) == 0 || len(ns) > 32 {return false}
		for c in ns {
			if !((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-') {return false}
		}
		g_drive.on = true
		g_drive.hidden = hidden
		g_drive.ns = strings.clone(ns)
		g_drive.class_name = strings.concatenate({WINDOW_CLASS, ".drive.", ns})
		g_drive.mutex_name = strings.concatenate({"Local\\NewtpadSingleInstance.drive.", ns})
		g_drive.px, g_drive.py = -1, -1
		// Start the click clock well away from zero so the first press can never
		// read as the second half of a double-click with last_click_ms == 0.
		g_drive.clock_ms = 100_000
		// Children (a torn-off tab, a second launch) inherit this, which is how a
		// driven child knows it is driven (spec §6 item 4; T6 picks it up).
		win.SetEnvironmentVariableW(win.utf8_to_wstring("NEWTPAD_DRIVE"), win.utf8_to_wstring(ns))
		return true
	}

	drive_is_on :: proc() -> bool {return g_drive.on}
	drive_is_hidden :: proc() -> bool {return g_drive.hidden}
	drive_namespace :: proc() -> string {return g_drive.ns}
	drive_pid :: proc() -> u32 {return u32(win.GetCurrentProcessId())}

	// --- the filter ----------------------------------------------------------

	// Every message that carries user input or can move focus. In drive mode
	// wnd_proc drops each of these unless it arrived from drive_send.
	@(private)
	drive_is_input_msg :: proc "contextless" (msg: win.UINT) -> bool {
		switch msg {
		case win.WM_MOUSEMOVE,
		     win.WM_LBUTTONDOWN, win.WM_LBUTTONUP, win.WM_LBUTTONDBLCLK,
		     win.WM_MBUTTONDOWN, win.WM_MBUTTONUP, win.WM_MBUTTONDBLCLK,
		     win.WM_RBUTTONDOWN, win.WM_RBUTTONUP, win.WM_RBUTTONDBLCLK,
		     win.WM_XBUTTONDOWN, win.WM_XBUTTONUP, win.WM_XBUTTONDBLCLK,
		     win.WM_MOUSEWHEEL, win.WM_MOUSEHWHEEL,
		     win.WM_KEYDOWN, win.WM_KEYUP, win.WM_SYSKEYDOWN, win.WM_SYSKEYUP,
		     win.WM_CHAR, win.WM_SYSCHAR, win.WM_DEADCHAR, win.WM_SYSDEADCHAR,
		     win.WM_NCLBUTTONDOWN, win.WM_NCLBUTTONUP, win.WM_NCLBUTTONDBLCLK,
		     win.WM_NCRBUTTONDOWN, win.WM_NCRBUTTONUP, win.WM_NCRBUTTONDBLCLK,
		     win.WM_NCMBUTTONDOWN, win.WM_NCMBUTTONUP, win.WM_NCMBUTTONDBLCLK,
		     win.WM_NCMOUSEMOVE,
		     win.WM_ACTIVATE, win.WM_MOUSEACTIVATE, win.WM_CAPTURECHANGED, win.WM_DROPFILES,
		     win.WM_NCHITTEST, win.WM_SETCURSOR:
			return true
		}
		return false
	}

	// What a dropped real input message returns. Hit-tests answer HTCLIENT so a
	// real click can never become a caption drag or HT_CLOSE; the cursor shape is
	// left to DefWindowProc so the owner's pointer is not repainted by ours.
	@(private)
	drive_swallow :: proc "contextless" (hwnd: win.HWND, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
		switch msg {
		case win.WM_NCHITTEST:
			return HT_CLIENT
		case win.WM_SETCURSOR:
			return win.DefWindowProcW(hwnd, msg, wparam, lparam)
		case win.WM_MOUSEACTIVATE:
			return 3 // MA_NOACTIVATE
		}
		return 0
	}

	// The only way input reaches a driven window. Same-thread SendMessageW calls
	// wnd_proc synchronously and never pumps, so no real queued message can slip
	// in while the flag is up; anything DefWindowProc raises in response (Alt+F4
	// -> WM_SYSCOMMAND -> WM_CLOSE) arrives inside it, which is correct.
	@(private)
	drive_send :: proc(w: ^Window, msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> win.LRESULT {
		was := g_drive.injecting
		g_drive.injecting = true
		r := win.SendMessageW(w.hwnd, msg, wparam, lparam)
		g_drive.injecting = was
		return r
	}

	// --- keyboard ------------------------------------------------------------

	// The inverse of vk_to_key. VK codes stay in this layer.
	@(private)
	key_to_vk :: proc(k: Key) -> win.WPARAM {
		switch k {
		case .None:
			return 0
		case .Left:
			return win.VK_LEFT
		case .Right:
			return win.VK_RIGHT
		case .Up:
			return win.VK_UP
		case .Down:
			return win.VK_DOWN
		case .Home:
			return win.VK_HOME
		case .End:
			return win.VK_END
		case .Page_Up:
			return win.VK_PRIOR
		case .Page_Down:
			return win.VK_NEXT
		case .Backspace:
			return win.VK_BACK
		case .Delete:
			return win.VK_DELETE
		case .Enter:
			return win.VK_RETURN
		case .Tab:
			return win.VK_TAB
		case .Escape:
			return win.VK_ESCAPE
		case .Plus:
			return win.VK_OEM_PLUS
		case .Minus:
			return win.VK_OEM_MINUS
		case .A ..= .Z:
			return win.WPARAM('A') + win.WPARAM(u16(k) - u16(Key.A))
		case .Num0 ..= .Num9:
			return win.WPARAM('0') + win.WPARAM(u16(k) - u16(Key.Num0))
		case .F1 ..= .F12:
			return win.WPARAM(win.VK_F1) + win.WPARAM(u16(k) - u16(Key.F1))
		}
		return 0
	}

	// lParam for a key message: repeat 1, bit 29 = Alt context, bits 30/31 on up.
	@(private)
	key_lparam :: proc(down, alt_ctx: bool) -> win.LPARAM {
		lp := u32(1)
		if alt_ctx {lp |= 1 << 29}
		if !down {lp |= 1 << 30 | 1 << 31}
		return win.LPARAM(uintptr(lp))
	}

	// One key message with Windows' own choice of WM_KEY* vs WM_SYSKEY*: a key
	// pressed while Alt is held without Ctrl, and Alt itself, are SYS keys.
	@(private)
	drive_vk :: proc(w: ^Window, vk: win.WPARAM, down: bool) {
		sys := vk == win.VK_MENU || (g_drive.alt && !g_drive.ctrl)
		msg: win.UINT
		if sys {
			msg = win.WM_SYSKEYDOWN if down else win.WM_SYSKEYUP
		} else {
			msg = win.WM_KEYDOWN if down else win.WM_KEYUP
		}
		drive_send(w, msg, vk, key_lparam(down, g_drive.alt))
	}

	Drive_Mod :: enum u8 {
		Ctrl,
		Shift,
		Alt,
	}

	// Press or release one modifier: the virtual GetKeyState moves first, then the
	// key message goes in, exactly the order a real keyboard produces. A modifier
	// already in the asked-for state sends nothing.
	drive_mod :: proc(w: ^Window, m: Drive_Mod, down: bool) {
		switch m {
		case .Ctrl:
			if g_drive.ctrl == down {return}
			if down {g_drive.ctrl = true}
			drive_vk(w, win.VK_CONTROL, down)
			if !down {g_drive.ctrl = false}
		case .Shift:
			if g_drive.shift == down {return}
			if down {g_drive.shift = true}
			drive_vk(w, win.VK_SHIFT, down)
			if !down {g_drive.shift = false}
		case .Alt:
			if g_drive.alt == down {return}
			if down {g_drive.alt = true}
			drive_vk(w, win.VK_MENU, down)
			if !down {g_drive.alt = false}
		}
	}

	drive_mods_held :: proc() -> (ctrl, shift, alt: bool) {return g_drive.ctrl, g_drive.shift, g_drive.alt}

	// One WM_CHAR (or WM_SYSCHAR). A rune past the BMP goes as the surrogate pair
	// a real IME sends, which is what exercises wnd_proc's pairing.
	drive_char :: proc(w: ^Window, r: rune, sys: bool) {
		msg := win.UINT(win.WM_SYSCHAR if sys else win.WM_CHAR)
		lp := key_lparam(true, g_drive.alt)
		if r > 0xFFFF {
			v := u32(r) - 0x10000
			drive_send(w, msg, win.WPARAM(0xD800 + (v >> 10)), lp)
			drive_send(w, msg, win.WPARAM(0xDC00 + (v & 0x3FF)), lp)
			return
		}
		drive_send(w, msg, win.WPARAM(u32(r)), lp)
	}

	// What TranslateMessage would produce for `key` under the virtual modifiers
	// (US layout). 0 = no character.
	@(private)
	chord_char :: proc(key: Key, ctrl, shift, alt: bool) -> (r: rune, sys: bool) {
		if ctrl && alt {return 0, false} // AltGr territory: nothing on a US layout
		switch key {
		case .A ..= .Z:
			c := rune('a' + int(u16(key) - u16(Key.A)))
			if ctrl {return c - 'a' + 1, false} // the control character, dropped by r >= 32
			if alt {return c, true}
			return c - 32 if shift else c, false
		case .Num0 ..= .Num9:
			if ctrl {return 0, false}
			d := int(u16(key) - u16(Key.Num0))
			if alt {return rune('0' + d), true}
			shifted := ")!@#$%^&*("
			if shift {return rune(shifted[d]), false}
			return rune('0' + d), false
		case .Plus:
			if ctrl {return 0, false}
			if alt {return '=', true}
			return '+' if shift else '=', false
		case .Minus:
			if ctrl {return 0x1F, false}
			if alt {return '-', true}
			return '_' if shift else '-', false
		case .Enter:
			if alt {return 0, false}
			return 10 if ctrl else 13, false
		case .Tab:
			if alt || ctrl {return 0, false}
			return 9, false
		case .Backspace:
			if alt {return 0, false}
			return 0x7F if ctrl else 8, false
		case .Escape:
			if alt {return 0, false}
			return 27, false
		case .None, .Left, .Right, .Up, .Down, .Home, .End, .Page_Up, .Page_Down, .Delete, .F1 ..= .F12:
		}
		return 0, false
	}

	// A whole chord as one gesture: the modifiers it needs go down (any the driver
	// already holds stay held), the key goes down with the character
	// TranslateMessage would raise, the key comes up, then only the modifiers this
	// call pressed come up again, in reverse.
	drive_chord :: proc(w: ^Window, key: Key, ctrl, shift, alt: bool) {
		pressed: [Drive_Mod]bool
		if ctrl && !g_drive.ctrl {drive_mod(w, .Ctrl, true);pressed[.Ctrl] = true}
		if shift && !g_drive.shift {drive_mod(w, .Shift, true);pressed[.Shift] = true}
		if alt && !g_drive.alt {drive_mod(w, .Alt, true);pressed[.Alt] = true}
		vk := key_to_vk(key)
		drive_vk(w, vk, true)
		if r, sys := chord_char(key, g_drive.ctrl, g_drive.shift, g_drive.alt); r != 0 {drive_char(w, r, sys)}
		drive_vk(w, vk, false)
		if pressed[.Alt] {drive_mod(w, .Alt, false)}
		if pressed[.Shift] {drive_mod(w, .Shift, false)}
		if pressed[.Ctrl] {drive_mod(w, .Ctrl, false)}
	}

	// The US layout, for typing. A deliberate table rather than VkKeyScanW, which
	// would follow the owner's layout and differ machine to machine (spec R4).
	@(private)
	us_key :: proc(r: rune) -> (vk: win.WPARAM, shift: bool, ok: bool) {
		switch r {
		case 'a' ..= 'z':
			return win.WPARAM('A' + (r - 'a')), false, true
		case 'A' ..= 'Z':
			return win.WPARAM(r), true, true
		case '0' ..= '9':
			return win.WPARAM(r), false, true
		case ' ':
			return 0x20, false, true
		case ')':
			return '0', true, true
		case '!':
			return '1', true, true
		case '@':
			return '2', true, true
		case '#':
			return '3', true, true
		case '$':
			return '4', true, true
		case '%':
			return '5', true, true
		case '^':
			return '6', true, true
		case '&':
			return '7', true, true
		case '*':
			return '8', true, true
		case '(':
			return '9', true, true
		case '-':
			return win.VK_OEM_MINUS, false, true
		case '_':
			return win.VK_OEM_MINUS, true, true
		case '=':
			return win.VK_OEM_PLUS, false, true
		case '+':
			return win.VK_OEM_PLUS, true, true
		case '[':
			return 0xDB, false, true
		case '{':
			return 0xDB, true, true
		case ']':
			return 0xDD, false, true
		case '}':
			return 0xDD, true, true
		case '\\':
			return 0xDC, false, true
		case '|':
			return 0xDC, true, true
		case ';':
			return 0xBA, false, true
		case ':':
			return 0xBA, true, true
		case '\'':
			return 0xDE, false, true
		case '"':
			return 0xDE, true, true
		case ',':
			return 0xBC, false, true
		case '<':
			return 0xBC, true, true
		case '.':
			return 0xBE, false, true
		case '>':
			return 0xBE, true, true
		case '/':
			return 0xBF, false, true
		case '?':
			return 0xBF, true, true
		case '`':
			return 0xC0, false, true
		case '~':
			return 0xC0, true, true
		}
		return 0, false, false
	}

	// Type one character the way a US keyboard would: a key-down, the WM_CHAR
	// TranslateMessage raises, a key-up -- with Shift around it when the character
	// needs it. \n and \t are Enter and Tab. A character with no key on the table
	// (é, emoji) goes as WM_CHAR alone, as an IME delivers it.
	drive_type_rune :: proc(w: ^Window, r: rune) {
		switch r {
		case '\r':
			return // "\r\n" is one Enter
		case '\n':
			drive_vk(w, win.VK_RETURN, true)
			drive_char(w, 13, false)
			drive_vk(w, win.VK_RETURN, false)
			return
		case '\t':
			drive_vk(w, win.VK_TAB, true)
			drive_char(w, 9, false)
			drive_vk(w, win.VK_TAB, false)
			return
		}
		vk, shift, ok := us_key(r)
		if !ok {
			drive_char(w, r, false)
			return
		}
		pressed := shift && !g_drive.shift
		if pressed {drive_mod(w, .Shift, true)}
		drive_vk(w, vk, true)
		drive_char(w, r, false)
		drive_vk(w, vk, false)
		if pressed {drive_mod(w, .Shift, false)}
	}

	// --- pointer, buttons, focus -----------------------------------------------

	Drive_Button :: enum u8 {
		Left,
		Right,
		Middle,
	}

	@(private)
	MK_LBUTTON :: 0x0001
	@(private)
	MK_RBUTTON :: 0x0002
	@(private)
	MK_SHIFT :: 0x0004
	@(private)
	MK_CONTROL :: 0x0008
	@(private)
	MK_MBUTTON :: 0x0010

	@(private)
	mk_flags :: proc() -> win.WPARAM {
		f := g_drive.buttons
		if g_drive.shift {f |= MK_SHIFT}
		if g_drive.ctrl {f |= MK_CONTROL}
		return win.WPARAM(f)
	}

	@(private)
	client_lparam :: proc(x, y: i32) -> win.LPARAM {
		return win.LPARAM(uintptr(u32(u16(i16(x))) | u32(u16(i16(y))) << 16))
	}

	// Client to screen, the one helper for it (WM_NC* and the wheel take screen
	// coordinates). ClientToScreen is arithmetic on the window position; it does
	// not read the cursor.
	drive_client_to_screen :: proc(w: ^Window, x, y: i32) -> (sx, sy: i32) {
		pt := win.POINT{x, y}
		win.ClientToScreen(w.hwnd, &pt)
		return pt.x, pt.y
	}

	// Each separate mouse COMMAND starts here: the virtual click clock jumps 10 s,
	// so two commands can never merge into a double-click however slowly the
	// agent works. Presses inside one command use drive_clock_tick.
	drive_mouse_command_begin :: proc() {g_drive.clock_ms += 10_000}
	drive_clock_tick :: proc(ms: u32) {g_drive.clock_ms += ms}

	// Move the virtual pointer, and tell the window the way a real move would.
	drive_pointer :: proc(w: ^Window, x, y: i32) {
		g_drive.px, g_drive.py = x, y
		drive_send(w, win.WM_MOUSEMOVE, mk_flags(), client_lparam(x, y))
	}

	// A button press or release at a client point. The non-client hit-test is
	// asked first: min and close go in as WM_NCLBUTTONDOWN (handled entirely in
	// wnd_proc); a caption or border press is REFUSED, because DefWindowProc would
	// enter the modal move/size loop, which tracks the real pointer. Maximize is
	// refused too until risk R1 (does SW_MAXIMIZE activate?) has been measured.
	// Returns the hit code and whether anything was sent.
	drive_button :: proc(w: ^Window, b: Drive_Button, down: bool, x, y: i32) -> (hit: int, ok: bool) {
		g_drive.px, g_drive.py = x, y
		hit = window_nc_hit(w, x, y, bool(win.IsZoomed(w.hwnd)))
		if hit != HT_CLIENT {
			if !down {return hit, false}
			if b == .Left && (hit == HT_MINBUTTON || hit == HT_CLOSE) {
				sx, sy := drive_client_to_screen(w, x, y)
				drive_send(w, win.WM_NCLBUTTONDOWN, win.WPARAM(uintptr(hit)), client_lparam(sx, sy))
				return hit, true
			}
			return hit, false
		}
		bit: u32
		msg: win.UINT
		switch b {
		case .Left:
			bit, msg = MK_LBUTTON, win.WM_LBUTTONDOWN if down else win.WM_LBUTTONUP
		case .Right:
			bit, msg = MK_RBUTTON, win.WM_RBUTTONDOWN if down else win.WM_RBUTTONUP
		case .Middle:
			bit, msg = MK_MBUTTON, win.WM_MBUTTONDOWN if down else win.WM_MBUTTONUP
		}
		if down {g_drive.buttons |= bit} else {g_drive.buttons &~= bit}
		drive_send(w, msg, mk_flags(), client_lparam(x, y))
		return hit, true
	}

	// Simulated activation change. Real WM_ACTIVATE never reaches a driven window.
	drive_activate :: proc(w: ^Window, active: bool) {
		drive_send(w, win.WM_ACTIVATE, win.WPARAM(1 if active else 0), 0)
	}

	// --- observing the OS --------------------------------------------------------

	Drive_Fg :: struct {
		foreground_is_us: bool, // GetForegroundWindow() == our hwnd
		active_is_us:     bool, // GetActiveWindow() == our hwnd (this thread's activation)
		active_nil:       bool, // GetActiveWindow() == nil
	}

	drive_foreground_snapshot :: proc(w: ^Window) -> Drive_Fg {
		a := drive_GetActiveWindow()
		return {win.GetForegroundWindow() == w.hwnd, a == w.hwnd, a == nil}
	}

	// Whether `hwnd` is what FindWindowW returns for `class`. For the isolation
	// assertions: the owner's class must never find a driven window.
	drive_find_window_is :: proc(class: string, w: ^Window) -> (found: bool, is_us: bool) {
		h := win.FindWindowW(win.utf8_to_wstring(class, context.temp_allocator), nil)
		return h != nil, h != nil && h == w.hwnd
	}

	// The window's title as the OS holds it (what main.odin's SetWindowTextW set).
	window_get_title :: proc(w: ^Window, allocator := context.temp_allocator) -> string {
		if w.hwnd == nil {return ""}
		buf: [512]u16
		n := win.GetWindowTextW(w.hwnd, &buf[0], i32(len(buf)))
		if n <= 0 {return ""}
		s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), allocator)
		return "" if err != nil else s
	}

	// Screen rectangle of the window.
	window_screen_rect :: proc(w: ^Window) -> (x, y, wd, ht: i32) {
		r: win.RECT
		if w.hwnd == nil || !win.GetWindowRect(w.hwnd, &r) {return}
		return r.left, r.top, r.right - r.left, r.bottom - r.top
	}

	// --- seams for `drivetest`: REAL (unflagged) messages ------------------------

	Drive_Real :: enum u8 {
		Key_Down, // WM_KEYDOWN 'S'
		Char, // WM_CHAR 'x'
		L_Button_Down, // WM_LBUTTONDOWN at (100, 100)
		Mouse_Move, // WM_MOUSEMOVE at (7, 9)
		Activate_Off, // WM_ACTIVATE(WA_INACTIVE)
	}

	// Post a message the way the OS would deliver real input: through the queue,
	// with no injecting flag. drivetest pumps it and asserts nothing landed.
	drive_test_post_real :: proc(w: ^Window, m: Drive_Real) {
		switch m {
		case .Key_Down:
			win.PostMessageW(w.hwnd, win.WM_KEYDOWN, win.WPARAM('S'), key_lparam(true, false))
		case .Char:
			win.PostMessageW(w.hwnd, win.WM_CHAR, win.WPARAM('x'), key_lparam(true, false))
		case .L_Button_Down:
			win.PostMessageW(w.hwnd, win.WM_LBUTTONDOWN, MK_LBUTTON, client_lparam(100, 100))
		case .Mouse_Move:
			win.PostMessageW(w.hwnd, win.WM_MOUSEMOVE, 0, client_lparam(7, 9))
		case .Activate_Off:
			win.PostMessageW(w.hwnd, win.WM_ACTIVATE, 0, 0)
		}
	}

	// A real WM_NCHITTEST at a client point (sent unflagged, as the OS sends it).
	drive_test_real_nchittest :: proc(w: ^Window, x, y: i32) -> int {
		sx, sy := drive_client_to_screen(w, x, y)
		return int(win.SendMessageW(w.hwnd, win.WM_NCHITTEST, 0, client_lparam(sx, sy)))
	}

	// GetFullPathNameW, for the session-directory guard.
	drive_full_path :: proc(path: string, allocator := context.temp_allocator) -> string {
		if path == "" {return ""}
		buf: [4096]u16
		n := win.GetFullPathNameW(win.utf8_to_wstring(path, context.temp_allocator), u32(len(buf)), win.LPCWSTR(&buf[0]), nil)
		if n == 0 || int(n) >= len(buf) {return path}
		s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), allocator)
		return path if err != nil else s
	}

	// --- waiting -------------------------------------------------------------------

	@(private)
	drive_wait_add :: proc(h: win.HANDLE) {
		if h == nil || g_drive.wait_n >= DRIVE_WAIT_MAX {return}
		g_drive.wait[g_drive.wait_n] = h
		g_drive.wait_n += 1
	}

	// Self-close when the process that started us dies (the MCP server, T7). The
	// handle joins the idle wait so its exit wakes the loop at once.
	drive_watch_parent :: proc(pid: u32) -> bool {
		SYNCHRONIZE :: 0x00100000
		h := win.OpenProcess(SYNCHRONIZE, false, pid)
		if h == nil {return false}
		g_drive.parent = h
		drive_wait_add(h)
		return true
	}

	drive_parent_gone :: proc() -> bool {
		if g_drive.parent == nil {return false}
		return win.WaitForSingleObject(g_drive.parent, 0) == win.WAIT_OBJECT_0
	}

	// --- the pipe ----------------------------------------------------------------

	Drive_Pipe_State :: enum u8 {
		Closed,
		Connecting, // ConnectNamedPipe pending
		Connected, // a client is on; no read outstanding
		Reading, // ReadFile pending
		Awaiting_Reply, // a whole request line is out; no read until it is answered
	}

	// Opaque to the program: it holds one by value and passes its address.
	Drive_Pipe :: struct {
		h:     win.HANDLE,
		ev:    win.HANDLE,
		ov:    win.OVERLAPPED,
		state: Drive_Pipe_State,
		rbuf:  [8192]u8,
		acc:   [dynamic]u8,
	}

	DRIVE_LINE_MAX :: 1 << 20
	@(private)
	ERROR_IO_INCOMPLETE :: 996
	@(private)
	ERROR_MORE_DATA :: 234

	// Create the server end: one instance, local clients only, owner-only DACL
	// (the default pipe DACL grants Everyone read), FIRST_PIPE_INSTANCE so a second
	// driver in the same namespace cannot squat on it.
	drive_pipe_open :: proc(p: ^Drive_Pipe, name: string) -> bool {
		sd: rawptr
		if !drive_ConvertSddl(win.utf8_to_wstring("D:P(A;;GA;;;OW)", context.temp_allocator), 1, &sd, nil) {return false}
		defer win.LocalFree(sd)
		sa := win.SECURITY_ATTRIBUTES {
			nLength              = size_of(win.SECURITY_ATTRIBUTES),
			lpSecurityDescriptor = sd,
			bInheritHandle       = false,
		}
		h := win.CreateNamedPipeW(
			win.utf8_to_wstring(name, context.temp_allocator),
			win.PIPE_ACCESS_DUPLEX | win.FILE_FLAG_OVERLAPPED | win.FILE_FLAG_FIRST_PIPE_INSTANCE,
			win.PIPE_TYPE_BYTE | win.PIPE_READMODE_BYTE | win.PIPE_WAIT | win.PIPE_REJECT_REMOTE_CLIENTS,
			1,
			65536,
			65536,
			0,
			&sa,
		)
		if h == win.INVALID_HANDLE_VALUE || h == nil {return false}
		p.h = h
		p.ev = win.CreateEventW(nil, true, false, nil)
		if p.ev == nil {
			win.CloseHandle(h)
			p.h = nil
			return false
		}
		drive_wait_add(p.ev)
		drive_pipe_listen(p)
		return true
	}

	@(private)
	drive_pipe_listen :: proc(p: ^Drive_Pipe) {
		clear(&p.acc)
		win.ResetEvent(p.ev)
		p.ov = {}
		p.ov.hEvent = p.ev
		if win.ConnectNamedPipe(p.h, &p.ov) {
			p.state = .Connected
			return
		}
		switch win.GetLastError() {
		case win.ERROR_IO_PENDING:
			p.state = .Connecting
		case win.ERROR_PIPE_CONNECTED:
			p.state = .Connected
		case:
			// A client that connected and left before we listened leaves the pipe
			// in a state ConnectNamedPipe refuses; disconnect and wait again.
			win.DisconnectNamedPipe(p.h)
			p.ov = {}
			p.ov.hEvent = p.ev
			if !win.ConnectNamedPipe(p.h, &p.ov) && win.GetLastError() == win.ERROR_IO_PENDING {
				p.state = .Connecting
			} else {
				p.state = .Connected
			}
		}
	}

	@(private)
	drive_pipe_drop :: proc(p: ^Drive_Pipe) {
		win.DisconnectNamedPipe(p.h)
		drive_pipe_listen(p)
	}

	// Advance the pipe without blocking. Complete request lines are appended to
	// `lines` (allocated with context.allocator; the caller owns them). At most
	// one line per connection is taken before a reply is required.
	drive_pipe_poll :: proc(p: ^Drive_Pipe, lines: ^[dynamic]string) {
		if p.h == nil {return}
		for _ in 0 ..< 8 {
			switch p.state {
			case .Closed, .Awaiting_Reply:
				return
			case .Connecting:
				n: u32
				if !win.GetOverlappedResult(p.h, &p.ov, &n, false) {
					e := win.GetLastError()
					if e == ERROR_IO_INCOMPLETE {return}
					if e != win.ERROR_PIPE_CONNECTED {
						drive_pipe_drop(p)
						return
					}
				}
				p.state = .Connected
			case .Connected:
				win.ResetEvent(p.ev)
				p.ov = {}
				p.ov.hEvent = p.ev
				if !win.ReadFile(p.h, &p.rbuf[0], u32(len(p.rbuf)), nil, &p.ov) {
					if win.GetLastError() != win.ERROR_IO_PENDING {
						drive_pipe_drop(p) // the client hung up: listen for the next one
						return
					}
				}
				p.state = .Reading
			case .Reading:
				n: u32
				if !win.GetOverlappedResult(p.h, &p.ov, &n, false) {
					e := win.GetLastError()
					if e == ERROR_IO_INCOMPLETE {return}
					if e != ERROR_MORE_DATA {
						drive_pipe_drop(p)
						return
					}
				}
				append(&p.acc, ..p.rbuf[:n])
				if nl := index_byte(p.acc[:], '\n'); nl >= 0 {
					line := strings.clone(strings.trim_right(string(p.acc[:nl]), "\r"))
					append(lines, line)
					remove_range(&p.acc, 0, nl + 1)
					p.state = .Awaiting_Reply
					win.ResetEvent(p.ev) // nothing outstanding: do not keep waking the loop
					return
				}
				if len(p.acc) > DRIVE_LINE_MAX {
					drive_pipe_drop(p) // no newline in a megabyte: not a client of ours
					return
				}
				p.state = .Connected
			}
		}
	}

	@(private)
	index_byte :: proc(b: []u8, c: u8) -> int {
		for v, i in b {if v == c {return i}}
		return -1
	}

	// Write one reply line and go back to reading, which is where the client's
	// disconnect is noticed. Bounded: a client that stopped reading costs at most
	// five seconds, never a hung editor.
	drive_pipe_reply :: proc(p: ^Drive_Pipe, line: string) -> bool {
		if p.h == nil || p.state != .Awaiting_Reply {return false}
		data := strings.concatenate({line, "\n"}, context.temp_allocator)
		ok := false
		win.ResetEvent(p.ev)
		p.ov = {}
		p.ov.hEvent = p.ev
		n: u32
		if win.WriteFile(p.h, raw_data(data), u32(len(data)), nil, &p.ov) {
			ok = bool(win.GetOverlappedResult(p.h, &p.ov, &n, true))
		} else if win.GetLastError() == win.ERROR_IO_PENDING {
			if win.WaitForSingleObject(p.ev, 5000) == win.WAIT_OBJECT_0 {
				ok = bool(win.GetOverlappedResult(p.h, &p.ov, &n, false))
			} else {
				win.CancelIo(p.h)
				win.GetOverlappedResult(p.h, &p.ov, &n, true)
			}
		}
		win.ResetEvent(p.ev)
		p.state = .Connected
		if !ok {drive_pipe_drop(p)}
		return ok
	}

	drive_pipe_close :: proc(p: ^Drive_Pipe) {
		if p.h != nil {
			win.CloseHandle(p.h) // not Disconnect: a reply already written stays readable
			p.h = nil
		}
		if p.ev != nil {
			win.CloseHandle(p.ev)
			p.ev = nil
		}
		delete(p.acc)
		p.acc = nil
		p.state = .Closed
	}
}
