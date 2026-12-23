// Layer: platform -- the mouse wheel and the touchpad: Windows' units to lines and
// columns.
//
// Windows counts 120 for a notch, and a touchpad or a fine wheel sends parts of one. So
// the messages are added up as they come, and what is less than a line stays for the
// next one. How many lines a notch is, is the user's setting in Windows.
package platform

import win "core:sys/windows"

WHEEL_NOTCH :: 120
// "One screen at a time": a notch is Window.page_lines.
WHEEL_PAGE :: -1

Wheel :: struct {
	raw_v, raw_h:    int, // this frame, in 1/120 notch: + is down, + is right
	rest_v, rest_h:  int, // 1/120 of a line (a column) carried to the next message
	lines, chars:    int, // a notch, by Windows' setting (WHEEL_PAGE: a page)
	x, y:            i32, // where the wheel was turned, client pixels
}

@(private)
wheel_message :: proc "contextless" (w: ^Window, wparam: win.WPARAM, lparam: win.LPARAM, sideways: bool) {
	delta := int(i16(u16(uintptr(wparam) >> 16)))
	if sideways {w.wheel.raw_h += delta} else {w.wheel.raw_v -= delta} // away from the user is up
	pt := win.POINT{i32(i16(lparam & 0xFFFF)), i32(i16((lparam >> 16) & 0xFFFF))}
	win.ScreenToClient(w.hwnd, &pt)
	w.wheel.x, w.wheel.y = pt.x, pt.y
}

window_wheel_turned :: proc "contextless" (w: ^Window) -> bool {return w.wheel.raw_v != 0 || w.wheel.raw_h != 0}

// This frame's wheel as whole lines and columns, in scroll_delta and hscroll_delta. Once
// per frame, before anything reads them (window_mouse_settle).
window_wheel_settle :: proc "contextless" (w: ^Window) {
	v, h := w.wheel.raw_v, w.wheel.raw_h
	w.wheel.raw_v, w.wheel.raw_h = 0, 0
	// A swipe on a touchpad is never quite straight. The larger direction counts, so a
	// page read downwards does not creep sideways.
	if abs(h) > abs(v) {v = 0} else {h = 0}
	per := w.wheel.lines if w.wheel.lines != WHEEL_PAGE else max(w.page_lines, 1)
	w.scroll_delta += wheel_steps(&w.wheel.rest_v, v, per)
	w.hscroll_delta += wheel_steps(&w.wheel.rest_h, h, w.wheel.chars)
}

@(private = "file")
wheel_steps :: proc "contextless" (rest: ^int, raw, per: int) -> int {
	if raw == 0 {return 0}
	if (rest^ < 0) != (raw < 0) {rest^ = 0} // the other way: begin again
	rest^ += raw * per
	n := rest^ / WHEEL_NOTCH
	rest^ -= n * WHEEL_NOTCH
	return n
}

// Windows' settings for a notch, at start and when a setting changed. Not in a driven
// window: there they are the standard ones, or the driver's.
@(private)
wheel_settings_read :: proc "contextless" (w: ^Window) {
	when NEWTPAD_TESTS {
		if g_drive.on {
			if w.wheel.lines == 0 && w.wheel.chars == 0 {w.wheel.lines, w.wheel.chars = 3, 3}
			return
		}
	}
	w.wheel.lines, w.wheel.chars = 3, 3
	n: u32
	if win.SystemParametersInfoW(win.SPI_GETWHEELSCROLLLINES, 0, &n, 0) {
		w.wheel.lines = WHEEL_PAGE if n == max(u32) else int(min(n, 1000))
	}
	if win.SystemParametersInfoW(win.SPI_GETWHEELSCROLLCHARS, 0, &n, 0) {w.wheel.chars = int(min(n, 1000))}
}
