// Layer: platform -- full screen (F11), and where a second window goes.
//
// Full screen is the ordinary window without its frame, over the whole monitor. The
// tab row and the footer stay. The window's restored or maximized state is not touched,
// so the way back is its old frame at its old place.
package platform

import win "core:sys/windows"

Full_Screen :: struct {
	on:    bool,
	frame: win.LONG_PTR, // the frame's style bits, taken off while on
	place: win.RECT, // where the window was
}

window_full_screen_toggle :: proc "contextless" (w: ^Window) {
	if w == nil || w.hwnd == nil {return}
	f := &w.full
	style := win.GetWindowLongPtrW(w.hwnd, win.GWL_STYLE)
	mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
	if !win.GetMonitorInfoW(win.MonitorFromWindow(w.hwnd, .MONITOR_DEFAULTTONEAREST), &mi) {return}
	to: win.RECT
	corner := DWMWCP_ROUND
	if f.on {
		style |= f.frame
		to = f.place
		// Its monitor can be gone by now, as when a laptop left its dock.
		if win.MonitorFromRect(&to, .MONITOR_DEFAULTTONULL) == nil {
			dx, dy := mi.rcWork.left - to.left, mi.rcWork.top - to.top
			to = {to.left + dx, to.top + dy, to.right + dx, to.bottom + dy}
		}
	} else {
		if !win.GetWindowRect(w.hwnd, &f.place) {return}
		f.frame = style & win.LONG_PTR(win.WS_OVERLAPPEDWINDOW)
		style &~= win.LONG_PTR(win.WS_OVERLAPPEDWINDOW)
		to = mi.rcMonitor
		corner = 1 // DWMWCP_DONOTROUND
	}
	// First: the two calls below send WM_NCCALCSIZE and WM_SIZE, which ask for it.
	f.on = !f.on
	win.SetWindowLongPtrW(w.hwnd, win.GWL_STYLE, style)
	DwmSetWindowAttribute(w.hwnd, DWMWA_WINDOW_CORNER_PREFERENCE, &corner, size_of(corner))
	win.SetWindowPos(w.hwnd, nil, to.left, to.top, to.right - to.left, to.bottom - to.top, win.SWP_NOZORDER | win.SWP_NOOWNERZORDER | win.SWP_NOACTIVATE | win.SWP_FRAMECHANGED)
}

// The place for a second window: this one's size, a title row further down and to the
// right. The size is in 96-DPI pixels, as window_create takes it. A maximized or
// full-screen window gives the place it goes back to.
window_next_place :: proc(w: ^Window) -> (x, y, width, height: i32) {
	x, y, width, height = WINDOW_POS_DEFAULT, WINDOW_POS_DEFAULT, 1280, 720
	if w == nil || w.hwnd == nil {return}
	wp := win.WINDOWPLACEMENT{length = size_of(win.WINDOWPLACEMENT)}
	if !win.GetWindowPlacement(w.hwnd, &wp) {return}
	r := wp.rcNormalPosition
	if w.full.on && !bool(win.IsZoomed(w.hwnd)) {r = w.full.place}
	dpi := i32(w.dpi)
	step := 32 * dpi / 96
	return r.left + step, r.top + step, (r.right - r.left) * 96 / dpi, (r.bottom - r.top) * 96 / dpi
}

when NEWTPAD_TESTS {
	// The monitor the window is on, for the driver's state.
	window_monitor_rect :: proc(w: ^Window) -> (x, y, wd, ht: i32) {
		mi := win.MONITORINFO{cbSize = size_of(win.MONITORINFO)}
		if w.hwnd == nil || !win.GetMonitorInfoW(win.MonitorFromWindow(w.hwnd, .MONITOR_DEFAULTTONEAREST), &mi) {return}
		r := mi.rcMonitor
		return r.left, r.top, r.right - r.left, r.bottom - r.top
	}
}
