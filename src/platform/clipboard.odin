// Layer: platform — Windows clipboard (CF_UNICODETEXT), UTF-8 at the seam.
package platform

import win "core:sys/windows"

// Headless test modes (test_modes.odin) use the driver's VIRTUAL clipboard too.
// Every mode that copies, cuts or pastes used to round-trip the owner's REAL
// clipboard -- saving and restoring it, which is still a write: a clipboard
// manager records every one, an RDP session mirrors it, and anything he had
// copied that was not plain text came back as nothing. One switch, thrown at
// test-mode entry for every mode but `clipboardrealtest`, the one mode that
// exists to prove the real path still works.
when NEWTPAD_TESTS {
	@(private = "file")
	g_clip_virtual: bool

	clipboard_set_virtual :: proc(on: bool) {g_clip_virtual = on}
	clipboard_is_virtual :: proc() -> bool {return g_clip_virtual || g_drive.on}

	// How many times this process reached OpenClipboard. A headless mode on the
	// virtual clipboard must end at 0 (mode_done checks). The OS's own change
	// counter (GetClipboardSequenceNumber) cannot prove that on the owner's
	// machine: something there changes the clipboard about once a second whether
	// or not a test is running, so this count is the proof and the counter is a
	// cross-check.
	@(private = "file")
	g_clip_real_opens: int

	clipboard_real_opens :: proc() -> int {return g_clip_real_opens}

	@(private = "file")
	clip_note_open :: proc() {g_clip_real_opens += 1}
}

// Returns false when the text did not reach the clipboard, so a CUT can refuse to
// delete what it failed to copy. Every early return here used to be silent, and one
// of them was not a return at all -- see the nil check below.
clipboard_set_text :: proc(owner: win.HWND, s: string) -> (ok: bool) {
	// EVERYTHING THAT CAN FAIL HAPPENS BEFORE THE CLIPBOARD IS OPENED.
	//
	// This used to Open, Empty, and only then convert -- so a copy that could not
	// be converted had already destroyed whatever the user had on the clipboard
	// before it discovered it had nothing to replace it with. Found by the test
	// that covers the nil-conversion fix below: it wiped a sentinel a later case
	// in the same mode depended on, which is exactly what it would do to a user.
	ws := win.utf8_to_wstring(s, context.temp_allocator) // null-terminated UTF-16
	if ws == nil {
		// utf8_to_utf16 passes MB_ERR_INVALID_CHARS, so MultiByteToWideChar returns
		// 0 -- and this nil -- on ANY invalid UTF-8 byte. That is reachable: encoding
		// detection sniffs only the head of the file, so a document whose first window
		// is clean UTF-8 but which carries a stray high byte further down is held as
		// .UTF8 with those raw bytes intact. Dereferencing this nil crashed the whole
		// process on Ctrl+C.
		return false
	}
	src := ([^]u16)(ws)
	n := 0
	for src[n] != 0 {n += 1} // count units, excluding null

	// Driven (drive.odin): the VIRTUAL clipboard. After the conversion above, so
	// invalid UTF-8 still fails here exactly as it does for real (and a cut still
	// refuses to delete what it could not copy); the owner's clipboard is never
	// opened.
	when NEWTPAD_TESTS {
		if clipboard_is_virtual() {
			drive_clip_set(s)
			if g_drive.on {drive_event(.Clipboard, "set", "", "virtual", "", len(s))}
			return true
		}
	}

	h := win.GlobalAlloc(win.GMEM_MOVEABLE, uint(n + 1) * 2)
	if h == nil {
		return false
	}
	dst := ([^]u16)(win.GlobalLock(win.HGLOBAL(h)))
	if dst == nil {
		win.GlobalFree(win.HGLOBAL(h)) // the clipboard never took ownership
		return false
	}
	for i in 0 ..= n {dst[i] = src[i]} // include the terminating null
	win.GlobalUnlock(win.HGLOBAL(h))

	when NEWTPAD_TESTS {
		if drive_trip("clipboard_set_text") {
			win.GlobalFree(win.HGLOBAL(h))
			return false
		}
		clip_note_open()
	}
	if !win.OpenClipboard(owner) {
		// Routine, not exotic: any clipboard manager, an RDP session, or another
		// app mid-copy holds it briefly.
		win.GlobalFree(win.HGLOBAL(h))
		return false
	}
	defer win.CloseClipboard()
	win.EmptyClipboard()
	if win.SetClipboardData(win.CF_UNICODETEXT, win.HANDLE(h)) == nil {
		win.GlobalFree(win.HGLOBAL(h)) // ownership only transfers on success
		return false
	}
	return true
}

clipboard_get_text :: proc(owner: win.HWND, allocator := context.allocator) -> (text: string, ok: bool) {
	// Driven: paste from the virtual clipboard; an empty one is an empty clipboard.
	when NEWTPAD_TESTS {
		if clipboard_is_virtual() {
			text, ok = drive_clip_get(allocator)
			if g_drive.on {drive_event(.Clipboard, "get", "", "virtual", "", len(text))}
			if !ok {
				delete(text, allocator)
				return "", false
			}
			return
		}
		if drive_trip("clipboard_get_text") {return "", false}
		clip_note_open()
	}
	if !win.OpenClipboard(owner) {
		return "", false
	}
	defer win.CloseClipboard()

	h := win.GetClipboardData(win.CF_UNICODETEXT)
	if h == nil {
		return "", false
	}
	p := win.GlobalLock(win.HGLOBAL(h))
	if p == nil {
		return "", false
	}
	defer win.GlobalUnlock(win.HGLOBAL(h))

	src := ([^]u16)(p)
	n := 0
	for src[n] != 0 {n += 1}
	s, err := win.utf16_to_utf8(src[:n], allocator)
	if err != nil {
		return "", false
	}
	return s, true
}
