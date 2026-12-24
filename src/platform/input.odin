// Layer: platform -- the keyboard's queue: one list, in the order in which Windows sent
// it.
//
// Keys, characters, Alt+characters, an Alt tap and the loss of the focus are events of
// one queue, because the text depends on their order: "a", Enter, "b" is two lines,
// and with two lists it was "ab" and a line break. wnd_proc puts events in, the frame
// takes them out one at a time (program/input.odin).
//
// The mouse stays a set of flags on Window. A frame acts on at most one press:
// window_pump_events stops at one, so nothing typed after a click is handled before it,
// and window_mouse_settle holds it back until everything typed before it is handled.
package platform

import "base:runtime"
import "core:time"
import win "core:sys/windows"

Input_Kind :: enum u8 {
	Key, // a key went down
	Char, // text, one whole character
	Sys_Char, // Alt+character, translated by the layout (menu mnemonics; see WM_SYSCHAR)
	Alt_Tap, // Alt went down and up with nothing between: the menu's keyboard mode
	Focus_Lost, // the window is not the active one any more
}

// The modifiers are the ones held when Windows made the event, not the ones held when
// the frame gets to it.
Input_Event :: struct {
	using ev: Key_Event,
	kind:     Input_Kind,
	repeat:   bool, // the key was already down (an auto-repeat)
	r:        rune, // .Char, .Sys_Char
	at:       time.Tick, // when it was PRESSED (message_tick); {} when nobody knows
}

// `buf[head:tail]` waits. The memory comes from the process heap through contextless
// calls, because wnd_proc has no Odin context.
Input_Queue :: struct {
	buf:             [^]Input_Event,
	cap, head, tail: int,
}

// Events one message can add, with room to spare (a sent message can arrive inside
// the call that takes a posted one).
@(private = "file")
INPUT_ROOM :: 16
// Bigger than this, the buffer goes back to the heap when it is empty.
@(private = "file")
INPUT_KEEP :: 1024

@(private = "file")
input_reserve :: proc "contextless" (q: ^Input_Queue, n: int) -> bool {
	if q.cap - q.tail >= n {return true}
	if q.head > 0 {
		runtime.mem_copy(q.buf, &q.buf[q.head], (q.tail - q.head) * size_of(Input_Event))
		q.head, q.tail = 0, q.tail - q.head
		if q.cap - q.tail >= n {return true}
	}
	cap := max(q.cap * 2, q.tail + n, 64)
	p := runtime.heap_resize(q.buf, cap * size_of(Input_Event)) if q.buf != nil else runtime.heap_alloc(cap * size_of(Input_Event), false)
	if p == nil {return false}
	q.buf, q.cap = cast([^]Input_Event)p, cap
	return true
}

// Put an event at the end. False only when there is no memory for it.
window_input_push :: proc "contextless" (w: ^Window, ev: Input_Event) -> bool {
	q := &w.input
	if !input_reserve(q, 1) {return false}
	q.buf[q.tail] = ev
	q.tail += 1
	return true
}

// Take the oldest event. By value: the frame that handles it can run a file dialog,
// whose message loop puts more events in.
window_input_take :: proc "contextless" (w: ^Window) -> (ev: Input_Event, ok: bool) {
	q := &w.input
	if q.head >= q.tail {return}
	ev = q.buf[q.head]
	q.head += 1
	if q.head == q.tail {window_input_clear(w)}
	return ev, true
}

window_input_pending :: proc "contextless" (w: ^Window) -> bool {return w.input.head < w.input.tail}

// Does the next frame have work that no new message will announce: events over the
// last frame's time budget, or messages behind a press?
window_input_waiting :: proc "contextless" (w: ^Window) -> bool {return window_input_pending(w) || w.pump_more}

window_input_clear :: proc "contextless" (w: ^Window) {
	q := &w.input
	q.head, q.tail = 0, 0
	if q.cap > INPUT_KEEP {
		runtime.heap_free(q.buf)
		q^ = {}
	}
}

// The events that wait, for the tests and the driver.
window_input_list :: proc "contextless" (w: ^Window) -> []Input_Event {return w.input.buf[w.input.head:w.input.tail]}

window_input_count :: proc "contextless" (w: ^Window, kind: Input_Kind) -> (n: int) {
	for e in window_input_list(w) {if e.kind == kind {n += 1}}
	return
}

// Did someone type (a tap of Alt or a lost focus is no typing)?
window_input_typed :: proc "contextless" (w: ^Window) -> bool {
	for e in window_input_list(w) {if e.kind == .Key || e.kind == .Char {return true}}
	return false
}

@(private)
input_event :: proc "contextless" (kind: Input_Kind, key: Key, r: rune, lparam: win.LPARAM) -> Input_Event {
	return {ev = {key, mod_down(win.VK_CONTROL), mod_down(win.VK_SHIFT), mod_down(win.VK_MENU)}, kind = kind, repeat = (u32(uintptr(lparam)) >> 30) & 1 != 0, r = r, at = message_tick()}
}

// How long before `now` a message was sent, in ms. Both are Windows' 32-bit tick, which
// starts again at 0 every 49.7 days. A time that is not past yet (a tool can write any)
// is now.
message_age_ms :: proc "contextless" (now, sent: u32) -> i64 {return i64(max(i32(now - sent), 0))}

// When the message that wnd_proc has in hand was sent, in Windows' tick: for a click,
// when it was made. A window that was busy takes it long after that. A message of another
// thread's SendMessage has no time of its own: it is handled as it is sent.
@(private)
message_ms :: proc "contextless" () -> u32 {return GetTickCount() if InSendMessage() else u32(GetMessageTime())}

// The same as a Tick. {} for a driven message: a driven window has a clock of its own.
@(private)
message_tick :: proc "contextless" () -> time.Tick {
	when NEWTPAD_TESTS {
		if g_drive.injecting {return {}}
	}
	return time.tick_add(time.tick_now(), -time.Duration(message_age_ms(GetTickCount(), message_ms())) * time.Millisecond)
}

// --- whose character is it ---
//
// TranslateMessage posts a WM_CHAR for a key-down. For Enter, Tab and Backspace that
// character says nothing new, because the key has its own event. But the same characters
// also come as text with no key: from Unicode input (VK_PACKET), or from a tool that
// posts WM_CHAR. There a return, a tab and a backspace ARE the key.
//
// A key's character has the lParam of its key-down. With a scan code in it (bits 16-23)
// that is proof. A tool that posts keys without one posts its text the same way, and
// then only counting helps: a key-down owes one character of its kind.

@(private = "file")
has_scan :: proc "contextless" (lparam: win.LPARAM) -> bool {return (u32(uintptr(lparam)) >> 16) & 0xFF != 0}

// Did the key that is down now make the character with this lParam?
@(private = "file")
char_of_down_key :: proc "contextless" (w: ^Window, lparam: win.LPARAM) -> bool {
	return w.down_vk != 0 && has_scan(lparam) && lparam == w.down_lp
}

// WM_KEYDOWN, before anything else is done with it.
@(private)
input_key_down :: proc "contextless" (w: ^Window, vk: win.WPARAM, lparam: win.LPARAM) {
	w.down_vk, w.down_lp, w.down_at = vk, lparam, message_tick()
	if InSendMessage() {return} // not from the queue, so TranslateMessage never sees it
	c := 0
	ctrl := mod_down(win.VK_CONTROL)
	switch vk {
	case win.VK_RETURN:
		c = 10 if ctrl else 13
	case win.VK_TAB:
		c = 0 if ctrl else 9
	case win.VK_BACK:
		c = 0 if ctrl else 8 // with Ctrl it is DEL
	case 'H', 'I', 'J', 'M':
		c = int(vk) - 'A' + 1 if ctrl && !mod_down(win.VK_MENU) else 0
	}
	if c != 0 {w.owed[int(has_scan(lparam))][c] += 1}
}

// A character's event. It was typed when its key went down: the message itself is younger,
// because TranslateMessage made it only when the key was taken.
@(private)
input_char_event :: proc "contextless" (w: ^Window, kind: Input_Kind, r: rune, lparam: win.LPARAM) -> Input_Event {
	ev := input_event(kind, .None, r, lparam)
	if w.down_vk != 0 && lparam == w.down_lp {ev.at = w.down_at}
	return ev
}

// WM_CHAR of 32 and more: text.
@(private)
input_text_char :: proc "contextless" (w: ^Window, r: rune, lparam: win.LPARAM) {
	w.text_cr = false
	q := &w.input
	if !window_input_push(w, input_char_event(w, .Char, r, lparam)) {return}
	// An accent that waited for its letter comes with the next key, whatever that is: a
	// dead key and then Enter make the accent AND the return. The accent was typed first.
	n := q.tail - q.head
	if n < 2 || !char_of_down_key(w, lparam) {return}
	if last := q.buf[q.tail - 2]; last.kind == .Key {
		#partial switch last.key {
		case .Enter, .Tab, .Backspace, .Escape:
			q.buf[q.tail - 2], q.buf[q.tail - 1] = q.buf[q.tail - 1], last
		}
	}
}

// WM_CHAR below 32, or DEL. A line feed straight after a return is the same line break.
@(private)
input_control_char :: proc "contextless" (w: ^Window, r: rune, lparam: win.LPARAM) {
	key: Key
	switch r {
	case 13, 10:
		key = .Enter
	case 9:
		key = .Tab
	case 8:
		key = .Backspace
	case:
		return
	}
	if w.down_vk != win.VK_PACKET {
		if owed := &w.owed[int(has_scan(lparam))][r]; owed^ > 0 {
			owed^ -= 1
			return
		}
		if char_of_down_key(w, lparam) {return} // a chord that input_key_down does not know
	}
	after_cr := w.text_cr
	w.text_cr = r == 13
	if r == 10 && after_cr {return}
	window_input_push(w, {ev = {key = key}, kind = .Key, at = message_tick()})
}

// A button went down, and nothing has taken the press yet.
window_pressed :: proc "contextless" (w: ^Window) -> bool {return w.mouse_pressed || w.mouse_middle_pressed || w.mouse_right_pressed}

// A press and its hold, while window_mouse_settle keeps it back.
Held_Press :: struct {
	left, middle, right, down: bool,
}

// Once per frame, after the frame took its events. A click must not overtake what was
// typed before it: when the frame ran out of time and events still wait, the press waits
// with them, and so does the wheel, which can close an open table cell. The pump takes no
// message until then, so there is only ever one press to keep.
window_mouse_settle :: proc "contextless" (w: ^Window) {
	if !window_input_pending(w) {
		window_wheel_settle(w)
		return
	}
	if !window_pressed(w) {return}
	w.held = {w.mouse_pressed, w.mouse_middle_pressed, w.mouse_right_pressed, w.mouse_pressed && w.mouse_down}
	w.mouse_pressed, w.mouse_middle_pressed, w.mouse_right_pressed = false, false, false
	if w.held.down {w.mouse_down = false}
}

@(private = "file")
held_press_back :: proc "contextless" (w: ^Window) {
	h := w.held
	w.held = {}
	if h.left {w.mouse_pressed, w.mouse_down = true, h.down}
	if h.middle {w.mouse_middle_pressed = true}
	if h.right {w.mouse_right_pressed = true}
}

// Take the messages that wait and put their input into the queue. Called at the top of
// each frame.
//
// While events of the last frame still wait, no message is taken: a click or a close
// must not overtake them. PeekMessage without removal still delivers what other
// programs send (a file to open, a sign-out), and Windows sees a program that answers.
//
// It stops after a mouse press. The frame acts on the press after the keys that came
// before it; what came after it is taken by the next frame.
//
// And before the release that ends a drag, when the drag moved in this call: after a frame
// that took long all of it waits here, and the release would end the drag before a frame
// had seen where it went.
window_pump_events :: proc(w: ^Window) {
	msg: win.MSG
	w.taking = true
	defer w.taking = false
	if w.click_ends {w.mouse_down, w.held.down, w.click_ends = false, false, false}
	held_press_back(w)
	if window_input_pending(w) {
		win.PeekMessageW(&msg, nil, 0, 0, win.PM_NOREMOVE)
		return
	}
	w.pump_more = false
	dragged := false
	// Room first: with no memory for an event its message stays with Windows.
	for input_reserve(&w.input, INPUT_ROOM) {
		if !win.PeekMessageW(&msg, nil, 0, 0, win.PM_REMOVE) {
			w.owed = {} // nothing waits, so no key's character is still to come
			break
		}
		pressed := window_pressed(w)
		x, y := w.mouse_x, w.mouse_y
		switch msg.message {
		case win.WM_QUIT:
			w.should_close = true
		case win.WM_KEYUP, win.WM_SYSKEYUP:
			// A tool can post a key-up that is marked as a key-down (lParam 0), and
			// TranslateMessage makes a second character of it.
			msg.lParam = win.LPARAM(uintptr(u32(uintptr(msg.lParam)) | 3 << 30))
		}
		pump_translate(&msg)
		win.DispatchMessageW(&msg)
		if msg.message == win.WM_KEYDOWN || msg.message == win.WM_SYSKEYDOWN {pump_own_chars(w, &msg)}
		if !pressed && window_pressed(w) {
			w.pump_more = true
			break
		}
		dragged = dragged || w.mouse_down && (w.mouse_x != x || w.mouse_y != y)
		if dragged && win.PeekMessageW(&msg, nil, 0, 0, win.PM_NOREMOVE) && msg.message == win.WM_LBUTTONUP {
			w.pump_more = true
			break
		}
	}
}

// In the middle of long work on this thread: is Esc the next key that waits? Then it is taken,
// and the work has to end. Every other key stays where it is. The look also tells Windows
// that the program is alive.
window_esc_take :: proc() -> bool {
	msg: win.MSG
	if !win.PeekMessageW(&msg, nil, win.WM_KEYDOWN, win.WM_KEYDOWN, win.PM_NOREMOVE) || msg.wParam != win.VK_ESCAPE {return false}
	return bool(win.PeekMessageW(&msg, nil, win.WM_KEYDOWN, win.WM_KEYDOWN, win.PM_REMOVE))
}

@(private = "file")
pump_translate :: proc(msg: ^win.MSG) {
	when NEWTPAD_TESTS {
		if drive_post_translated(msg) {return}
	}
	win.TranslateMessage(msg)
}

// The characters that TranslateMessage made of a key-down go in directly after the key.
// They are posted messages: with a key from the keyboard they are the next ones anyway,
// but behind POSTED keys they come after all of those.
//
// With a scan code the lParam finds them. Without one the first character with that
// lParam can as well be text of the same tool, so there it must also be the one that the
// key makes, and a key that makes none (an arrow) takes none.
@(private = "file")
pump_own_chars :: proc(w: ^Window, down: ^win.MSG) {
	when NEWTPAD_TESTS {drive_post_board_chars(down)}
	ch: win.UINT = win.WM_CHAR if down.message == win.WM_KEYDOWN else win.WM_SYSCHAR
	scan := has_scan(down.lParam)
	makes := win.WPARAM(win.MapVirtualKeyW(win.UINT(down.wParam), win.MAPVK_VK_TO_CHAR) & 0xFFFF)
	msg: win.MSG
	for _ in 0 ..< (8 if scan else 1) {
		if !win.PeekMessageW(&msg, down.hwnd, ch, ch, win.PM_NOREMOVE) || msg.lParam != down.lParam {return}
		if !scan {
			c := msg.wParam
			letter := makes >= 'A' && makes <= 'Z' && (c | 0x20 == makes | 0x20 || c == makes & 0x1F)
			if makes == 0 || c != makes && !letter {return}
		}
		if !win.PeekMessageW(&msg, down.hwnd, ch, ch, win.PM_REMOVE) {return}
		win.DispatchMessageW(&msg)
	}
}
