// Layer: platform -- the caret that Windows knows about.
package platform

import win "core:sys/windows"

foreign import user32_caret "system:User32.lib"

@(default_calling_convention = "system")
foreign user32_caret {
	CreateCaret :: proc(hwnd: win.HWND, bitmap: win.HBITMAP, w, h: i32) -> win.BOOL ---
	DestroyCaret :: proc() -> win.BOOL ---
	SetCaretPos :: proc(x, y: i32) -> win.BOOL ---
}

// Client pixels. `on` false: there is no caret.
System_Caret :: struct {
	on:         bool,
	x, y, w, h: i32,
}

// Newtpad draws its own caret. Magnifier, the emoji panel, the touch keyboard and input
// methods ask Windows for the place instead, so Windows gets a caret at the same one.
//
// NEVER ShowCaret: a shown one is drawn over ours, and Windows blinks it with a timer
// message to this thread, which would wake an idle Newtpad twice a second. The place of a
// hidden caret, and the events when it moves, reach other programs all the same.
//
// A thread has one caret, so an inactive window has none: a dialog of this thread makes its
// own, and ours would take it away. WM_ACTIVATE removes it at once. Cheap to call each frame:
// nothing changed, nothing asked of Windows.
window_caret_set :: proc "contextless" (w: ^Window, c: System_Caret) {
	want := c if c.on && w.active else System_Caret{}
	if want == w.caret || w.hwnd == nil {return}
	had := w.caret
	w.caret = {}
	if !want.on {
		DestroyCaret()
		return
	}
	// CreateCaret replaces the one before it.
	if !had.on || had.w != want.w || had.h != want.h {
		if !CreateCaret(w.hwnd, nil, want.w, want.h) {return}
		// A new caret at the place of the last one keeps, for other programs, the last one's
		// size: seen after a zoom on the first line. A step aside makes Windows measure it.
		SetCaretPos(want.x, want.y + 1)
	}
	if SetCaretPos(want.x, want.y) {w.caret = want}
}
