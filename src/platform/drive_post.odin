// Layer: platform -- the driver's POSTED keys: what a text expander, a remote desktop
// or a barcode scanner does to the program. A second thread posts real key and
// character messages into the driven window's queue at a chosen pace while the real
// frame loop runs, so what is tested is the pump and the frame, not an injection
// between two frames. DEBUG ONLY.
//
// Only on a HIDDEN window: while the post runs, wnd_proc lets keyboard messages
// through that did not come from drive_send, and a hidden window never has the focus,
// so none of them can be the owner's.
package platform

import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import win "core:sys/windows"

when NEWTPAD_TESTS {

	Drive_Post_Form :: enum u8 {
		Chars, // text as WM_CHAR; a line break, a tab and a backspace as key-downs
		Keys, // every character as a key-down, which TranslateMessage turns into text
		Unicode, // text as VK_PACKET pairs, a line break included (SendInput's KEYEVENTF_UNICODE)
		Raw, // the messages as given (Drive_Post_Msg)
	}

	// One message of a raw post, `gap_us` after the one before it. Beside Windows' own
	// messages, these stand for what a test cannot have for real:
	Drive_Post_Msg :: struct {
		gap_us: i64,
		msg:    u32,
		wp:     uintptr,
		lp:     int,
	}
	DRIVE_POST_STATE :: win.WM_APP + 0x60 // key `wp` is down (lp 1) or up (0), for TranslateMessage too
	DRIVE_POST_MODAL :: win.WM_APP + 0x61 // Windows' own message loop for `wp` ms (a move, a size, a menu)
	DRIVE_POST_HANG :: win.WM_APP + 0x62 // the window answers nothing for `wp` ms
	DRIVE_POST_OPEN :: win.WM_APP + 0x63 // another launch hands over the file `open`
	// The next key-down makes the characters `wp` and `lp` (low word), as after a dead key.
	// With bit 16 of `lp` it is a key of a keyboard: its characters come next, whatever a
	// tool has posted by then. Without it they come behind everything posted.
	DRIVE_POST_MADE :: win.WM_APP + 0x64

	// Characters that stand for a key in the text to post (private use, so no text
	// holds them).
	DRIVE_POST_LEFT :: rune(0xE001)
	DRIVE_POST_CLICK :: rune(0xE002) // a left press and release at (post.x, post.y)

	// Ends the post, from the same queue as the keys, so it arrives after them.
	@(private)
	WM_DRIVE_POST_END :: win.WM_APP + 0x51

	@(private = "file")
	Drive_Post :: struct {
		hwnd:   win.HWND,
		text:   []rune,
		msgs:   []Drive_Post_Msg,
		open:   string,
		form:   Drive_Post_Form,
		gap_us: i64,
		x, y:   i32,
		posted: int, // atomic: messages posted
		th:     ^thread.Thread,
	}
	@(private = "file")
	g_post: Drive_Post

	// Is the post still running: the thread, or messages it left in the queue?
	drive_posting :: proc() -> bool {return g_drive.posting}
	drive_posted :: proc() -> int {return sync.atomic_load(&g_post.posted)}

	// `text` one character at a time, `gap_us` microseconds apart (0: as fast as the
	// thread can post).
	drive_post_start :: proc(w: ^Window, text: string, form: Drive_Post_Form, gap_us: i64, x, y: i32, msgs: []Drive_Post_Msg = nil, open := "") -> bool {
		if !g_drive.on || !g_drive.hidden || g_drive.posting {return false}
		if g_post.th != nil {
			thread.join(g_post.th)
			thread.destroy(g_post.th)
			delete(g_post.text)
			delete(g_post.msgs)
			delete(g_post.open)
		}
		g_post = {hwnd = w.hwnd, form = form, gap_us = gap_us, x = x, y = y, msgs = slice.clone(msgs), open = strings.clone(open)}
		g_post.text = make([]rune, strings.rune_count(text))
		i := 0
		for r in text {
			g_post.text[i] = r
			i += 1
		}
		g_drive.posting = true
		g_post.th = thread.create_and_start(drive_post_thread)
		return g_post.th != nil
	}

	@(private = "file")
	drive_post_thread :: proc() {
		p := &g_post
		next := time.tick_now()
		for m in p.msgs {
			next = time.tick_add(next, time.Duration(m.gap_us) * time.Microsecond)
			if m.gap_us >= 20_000 {time.sleep(time.Duration(m.gap_us - 16_000) * time.Microsecond)}
			for time.tick_diff(time.tick_now(), next) > 0 {}
			if m.msg == DRIVE_POST_OPEN {
				cds := win.COPYDATASTRUCT{dwData = OPEN_REQUEST, cbData = win.DWORD(len(p.open)), lpData = raw_data(p.open)}
				win.SendMessageW(p.hwnd, win.WM_COPYDATA, 0, win.LPARAM(uintptr(&cds)))
				continue
			}
			for !win.PostMessageW(p.hwnd, win.UINT(m.msg), win.WPARAM(m.wp), win.LPARAM(m.lp)) {time.sleep(time.Millisecond)}
			sync.atomic_add(&p.posted, 1)
		}
		for r in p.text {
			// Spin: a sleep is 1 to 15 ms, and the paces that matter are shorter.
			for time.tick_diff(time.tick_now(), next) > 0 {}
			next = time.tick_add(next, time.Duration(p.gap_us) * time.Microsecond)
			post_rune(p, r)
		}
		win.PostMessageW(p.hwnd, WM_DRIVE_POST_END, 0, 0)
	}

	@(private = "file")
	post_rune :: proc(p: ^Drive_Post, r: rune) {
		send :: proc(p: ^Drive_Post, msg: win.UINT, wp: win.WPARAM, lp: win.LPARAM) {
			// The queue of a thread holds 10,000 posted messages: wait for room.
			for !win.PostMessageW(p.hwnd, msg, wp, lp) {time.sleep(time.Millisecond)}
			sync.atomic_add(&p.posted, 1)
		}
		key :: proc(p: ^Drive_Post, vk: u32) {
			lp := u32(1) | (win.MapVirtualKeyW(vk, 0) & 0xFF) << 16
			send(p, win.WM_KEYDOWN, win.WPARAM(vk), win.LPARAM(uintptr(lp)))
			send(p, win.WM_KEYUP, win.WPARAM(vk), win.LPARAM(uintptr(lp | 3 << 30)))
		}
		switch r {
		case DRIVE_POST_LEFT:
			key(p, win.VK_LEFT)
			return
		case DRIVE_POST_CLICK:
			at := win.LPARAM(uintptr(u32(u16(i16(p.x))) | u32(u16(i16(p.y))) << 16))
			send(p, win.WM_LBUTTONDOWN, 1, at)
			send(p, win.WM_LBUTTONUP, 0, at)
			return
		}
		if p.form == .Unicode {
			unit :: proc(p: ^Drive_Post, u: u32) {
				send(p, win.WM_KEYDOWN, win.VK_PACKET, 1)
				send(p, win.WM_CHAR, win.WPARAM(u), 1)
				send(p, win.WM_KEYUP, win.VK_PACKET, win.LPARAM(uintptr(u32(1 | 3 << 30))))
			}
			if r > 0xFFFF {
				v := u32(r) - 0x10000
				unit(p, 0xD800 + (v >> 10))
				unit(p, 0xDC00 + (v & 0x3FF))
			} else {
				unit(p, u32(r))
			}
			return
		}
		switch r {
		case '\n':
			key(p, win.VK_RETURN)
			return
		case '\t':
			key(p, win.VK_TAB)
			return
		case '\b':
			key(p, win.VK_BACK)
			return
		}
		if p.form == .Keys {
			// Unshifted US keys only: a posted Shift does not change the key state that
			// TranslateMessage reads.
			if vk, shift, ok := us_key(r); ok && !shift {
				key(p, u32(vk))
				return
			}
		}
		if r > 0xFFFF {
			v := u32(r) - 0x10000
			send(p, win.WM_CHAR, win.WPARAM(0xD800 + (v >> 10)), 1)
			send(p, win.WM_CHAR, win.WPARAM(0xDC00 + (v & 0x3FF)), 1)
			return
		}
		send(p, win.WM_CHAR, win.WPARAM(u32(r)), 1)
	}

	// The messages wnd_proc lets through while a post runs: the keyboard's, and the
	// left button's for a posted click.
	@(private)
	drive_post_takes :: proc "contextless" (msg: win.UINT) -> bool {
		if !g_drive.posting {return false}
		if g_post.form == .Raw {return true}
		switch msg {
		case win.WM_KEYDOWN, win.WM_KEYUP, win.WM_CHAR, win.WM_DEADCHAR, win.WM_LBUTTONDOWN, win.WM_LBUTTONUP:
			return true
		}
		return false
	}

	// The end of a post -- not before the characters that TranslateMessage made of its last
	// keys: Windows puts those behind this message.
	@(private)
	drive_post_end :: proc "contextless" (hwnd: win.HWND) {
		m: win.MSG
		if win.PeekMessageW(&m, hwnd, win.WM_KEYFIRST, win.WM_KEYLAST, win.PM_NOREMOVE) {
			win.PostMessageW(hwnd, WM_DRIVE_POST_END, 0, 0)
		} else {
			g_drive.posting = false
		}
	}

	// TranslateMessage for the key-down behind a DRIVE_POST_MADE: it posts the characters
	// that a keyboard layout with that dead key would make.
	@(private)
	drive_post_translated :: proc "contextless" (msg: ^win.MSG) -> bool {
		if g_drive.post_made == {} || msg.message != win.WM_KEYDOWN {return false}
		if g_drive.post_board {return true} // drive_post_board_chars
		for c in g_drive.post_made {
			if c != 0 {win.PostMessageW(msg.hwnd, win.WM_CHAR, win.WPARAM(c), msg.lParam)}
		}
		g_drive.post_made = {}
		return true
	}

	// ...and for a key of a keyboard: its characters are the next messages.
	@(private)
	drive_post_board_chars :: proc "contextless" (down: ^win.MSG) {
		if !g_drive.post_board || down.message != win.WM_KEYDOWN {return}
		m := down^
		m.message = win.WM_CHAR
		for c in g_drive.post_made {
			m.wParam = win.WPARAM(c)
			if c != 0 {win.DispatchMessageW(&m)}
		}
		g_drive.post_made, g_drive.post_board = {}, false
	}

	// wnd_proc's part of the DRIVE_POST_* messages. True when it was one.
	@(private)
	drive_post_fake :: proc "contextless" (msg: win.UINT, wparam: win.WPARAM, lparam: win.LPARAM) -> bool {
		if !g_drive.posting || g_post.form != .Raw {return false}
		switch msg {
		case DRIVE_POST_STATE:
			// The state table of this thread only.
			keys: [256]win.BYTE
			GetKeyboardState(&keys[0])
			keys[wparam & 0xFF] = 0x80 if lparam != 0 else 0
			SetKeyboardState(&keys[0])
			switch wparam {
			case win.VK_CONTROL:
				g_drive.ctrl = lparam != 0
			case win.VK_SHIFT:
				g_drive.shift = lparam != 0
			case win.VK_MENU:
				g_drive.alt = lparam != 0
			}
		case DRIVE_POST_MODAL:
			m: win.MSG
			for t0 := GetTickCount(); GetTickCount() - t0 < u32(wparam); {
				for win.PeekMessageW(&m, nil, 0, 0, win.PM_REMOVE) {
					if !drive_post_translated(&m) {win.TranslateMessage(&m)}
					win.DispatchMessageW(&m)
					drive_post_board_chars(&m)
				}
				win.Sleep(1)
			}
		case DRIVE_POST_MADE:
			g_drive.post_made = {u16(wparam), u16(lparam)}
			g_drive.post_board = (u32(uintptr(lparam)) >> 16) & 1 != 0
		case DRIVE_POST_HANG:
			win.Sleep(win.DWORD(wparam))
		case:
			return false
		}
		return true
	}

	foreign import user32_post "system:User32.lib"
	@(default_calling_convention = "system", private = "file")
	foreign user32_post {
		GetKeyboardState :: proc(keys: [^]win.BYTE) -> win.BOOL ---
		SetKeyboardState :: proc(keys: [^]win.BYTE) -> win.BOOL ---
	}

} // when NEWTPAD_TESTS
