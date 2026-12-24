// Layer: platform — Windows clipboard (CF_UNICODETEXT), UTF-8 at the seam.
package platform

import "core:slice"
import win "core:sys/windows"
import base "src:base"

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

// What other programs see for a NUL: U+2400.
// CF_UNICODETEXT ends at its first 0 unit, so no program but Newtpad can be
// handed a NUL through the clipboard.
NUL_SHOWN_AS :: u16(0x2400)

// The private format beside CF_UNICODETEXT when the text holds a NUL: a
// little-endian u64 byte count, then the exact UTF-8 bytes. Only a program that
// knows the name reads it, so a paste in Newtpad gets the NULs back.
CLIP_EXACT_FORMAT :: "Newtpad UTF-8 Text"

// The CF_UNICODETEXT block for `s`: every unit of the conversion, each NUL shown
// as NUL_SHOWN_AS, then one terminator. The length is the conversion's, never a
// scan for 0: U+0000 converts to a 0 unit, and a scan that stopped there put only
// the text before the first NUL on the clipboard while Cut deleted all of it. `stray`: bytes that are no character and have no UTF-16
// form; each is U+FFFD there. Not ok over 2 GB, which MultiByteToWideChar cannot take, or
// without memory.
@(optimization_mode = "favor_size")
clipboard_payload :: proc(s: string, allocator := context.temp_allocator) -> (units: []u16, nuls: int, ok: bool, stray: int) {
	if len(s) == 0 {
		units = make([]u16, 1, allocator)
		return units, 0, true, 0
	}
	u := win.utf8_to_utf16(s, allocator)
	if u != nil {
		// utf8_to_utf16 allocates one unit past the slice for a terminator and
		// zeroes it, so the block is the same allocation, one longer.
		units = ([^]u16)(raw_data(u))[:len(u) + 1]
	} else {
		// It gives nil on ANY invalid UTF-8 byte. Half a surrogate pair, as a damaged
		// UTF-16 file holds it, has a UTF-16 form after all, and the clipboard takes it.
		stray = base.encode_lossy_count(transmute([]u8)s, .UTF16LE)
		b, eok := base.encode_from_utf8(transmute([]u8)s, .UTF16LE, false, allocator)
		if eok {units = make([]u16, len(b) / 2 + 1, allocator)}
		if len(units) == 0 {return nil, 0, false, 0}
		copy(slice.to_bytes(units), b)
	}
	for &c in units[:len(units) - 1] {
		if c == 0 {
			c = NUL_SHOWN_AS
			nuls += 1
		}
	}
	units[len(units) - 1] = 0
	return units, nuls, true, stray
}

// The private block for `s` (CLIP_EXACT_FORMAT's layout).
clipboard_exact_block :: proc(s: string, allocator := context.temp_allocator) -> []u8 {
	b := make([]u8, 8 + len(s), allocator)
	if len(b) == 0 {return nil}
	n := u64(len(s))
	for i in 0 ..< 8 {b[i] = u8(n >> uint(8 * i))}
	copy(b[8:], s)
	return b
}

Clip_Read_Fail :: enum {
	None,
	No_Text, // nothing on it, or nothing that is text
	Busy, // another program holds it
	No_Memory,
}

// What a paste gets. `replaced`: units of the text that were half a surrogate pair,
// which is no character; each is U+FFFD in `text`.
Clip_Read :: struct {
	text:     string,
	replaced: int,
	why:      Clip_Read_Fail,
}

// What any program reads from a CF_UNICODETEXT block: the units up to the first
// 0, and never past the block. A block another program left unterminated used
// to be read past its end; the caller passes GlobalSize / 2 units.
clipboard_text_from_block :: proc(block: []u16, allocator := context.allocator) -> (r: Clip_Read) {
	n := 0
	for n < len(block) && block[n] != 0 {n += 1}
	if n == 0 {return}
	d, ok := base.decode_to_utf8(slice.to_bytes(block[:n]), .UTF16LE, 0, allocator)
	if !ok {return {why = .No_Memory}}
	r = {text = string(d.text), replaced = d.surrogates}
	if d.surrogates > 0 {
		// The internal text can hold half a pair, for a file that has it. A paste does
		// not bring one in: the character it stood for is gone already.
		for i := 0; i + 2 < len(d.text); i += 1 {
			if d.text[i] == 0xED && d.text[i + 1] >= 0xA0 {d.text[i], d.text[i + 1], d.text[i + 2] = 0xEF, 0xBF, 0xBD}
		}
	}
	return
}

// The paste's one decision, made the same way for the real clipboard and the
// virtual one: the exact bytes when the private block is there, well formed, and
// is the same text as the CF_UNICODETEXT block beside it; else that text. The
// second check is why a private block that outlived its copy (a program that set
// text without emptying the clipboard) cannot paste stale text.
@(optimization_mode = "favor_size")
clipboard_read_blocks :: proc(text_block: []u16, exact_block: []u8, allocator := context.allocator) -> Clip_Read {
	if len(exact_block) >= 8 {
		n: u64
		for i in 0 ..< 8 {n |= u64(exact_block[i]) << uint(8 * i)}
		if n <= u64(len(exact_block) - 8) {
			exact := string(exact_block[8:][:n])
			want, _, pok, _ := clipboard_payload(exact, context.temp_allocator)
			same := pok && len(want) <= len(text_block)
			if same {for i in 0 ..< len(want) {if want[i] != text_block[i] {same = false;break}}}
			if same {
				out := make([]u8, len(exact), allocator)
				if len(out) != len(exact) {return {why = .No_Memory}}
				copy(out, exact)
				return {text = string(out)}
			}
		}
	}
	return clipboard_text_from_block(text_block, allocator)
}

@(private = "file")
g_clip_exact_format: u32

// The private format's id, registered once per process. 0 when Windows refused;
// a copy that needs it then fails (clipboard_exact_ok).
@(private = "file")
clipboard_format_exact :: proc() -> u32 {
	if g_clip_exact_format == 0 {
		g_clip_exact_format = u32(win.RegisterClipboardFormatW(win.L(CLIP_EXACT_FORMAT)))
	}
	return g_clip_exact_format
}

// How many texts this process has put on the clipboard. Who remembers something about one of
// them sees by this that Newtpad has put another one there since.
clipboard_sets: u64

// Returns false when the text did not reach the clipboard, so a CUT can refuse to
// delete what it failed to copy. Every early return here used to be silent, and one
// of them was not a return at all -- see clipboard_payload's nil.
clipboard_set_text :: proc(owner: win.HWND, s: string) -> (ok: bool) {
	ok, _, _, _ = clipboard_set_text_nuls(owner, s)
	return
}

// Why a copy did not land, so Copy and Cut can say the right thing.
Clip_Set_Fail :: enum {
	None,
	Too_Large, // over what one conversion takes (CLIP_MAX_BYTES)
	Refused, // no memory, or the clipboard held by another program
	Exact, // the text holds a NUL or a stray byte, and its exact copy could not be put beside it
}

// The most UTF-8 bytes one copy converts: MultiByteToWideChar takes an i32 length.
CLIP_MAX_BYTES :: int(max(i32))

// The one decision about the private block, for the real path and the virtual
// one: a text with a NUL (`needs_exact`) goes on the clipboard only together with its exact
// copy. Without it a paste in Newtpad would give NUL_SHOWN_AS where the NULs
// were, and a Cut would have deleted them. Asked before the clipboard is opened
// (second_set_ok true) and again after the private block's SetClipboardData.
clipboard_exact_ok :: proc(needs_exact, format_ok, exact_copy_ok, second_set_ok: bool) -> bool {
	return !needs_exact || (format_ok && exact_copy_ok && second_set_ok)
}

when NEWTPAD_TESTS {
	// clipnultest: make one step of the private block fail on the VIRTUAL
	// clipboard, the steps the real path cannot be made to fail on demand.
	Clip_Exact_Step :: enum {
		None,
		Format, // RegisterClipboardFormatW gave 0
		Copy, // the private block's GlobalAlloc failed
		Set, // the private block's SetClipboardData failed
	}
	clip_virtual_fail: Clip_Exact_Step
	// A lower CLIP_MAX_BYTES, so the too-large refusal is reachable without
	// allocating gigabytes. 0: the real limit.
	clip_test_max_bytes: int
}

// The same, and how many NULs other programs will see as NUL_SHOWN_AS and how many bytes
// that are no character as U+FFFD, so Copy and Cut can say so; `why` says what went wrong
// when not ok.
@(optimization_mode = "favor_size")
clipboard_set_text_nuls :: proc(owner: win.HWND, s: string) -> (ok: bool, nuls: int, why: Clip_Set_Fail, stray: int) {
	// EVERYTHING THAT CAN FAIL HAPPENS BEFORE THE CLIPBOARD IS OPENED.
	//
	// This used to Open, Empty, and only then convert -- so a copy that could not
	// be converted had already destroyed whatever the user had on the clipboard
	// before it discovered it had nothing to replace it with. Found by the test
	// that covers the nil-conversion fix: it wiped a sentinel a later case in the
	// same mode depended on, which is exactly what it would do to a user.
	limit := CLIP_MAX_BYTES
	when NEWTPAD_TESTS {if clip_test_max_bytes > 0 {limit = clip_test_max_bytes}}
	if len(s) > limit {return false, 0, .Too_Large, 0}
	units, n, pok, bad := clipboard_payload(s)
	if !pok {return false, 0, .Refused, 0}
	// Half a surrogate pair is exact as it is for other programs; the private block saves
	// it from the paste's U+FFFD. A stray byte is U+FFFD for them. The note promises the
	// exact paste for that, so the block must be there, as for a NUL.
	must := n > 0 || bad > 0
	exact: []u8
	if must || utf8_damaged(s) {exact = clipboard_exact_block(s)}
	if must && exact == nil {return false, 0, .Exact, 0}

	// Driven (drive.odin): the VIRTUAL clipboard gets the very blocks the real
	// path hands to GlobalAlloc below, so a headless test sees what another
	// program would read. After the conversion, so invalid UTF-8 still fails here
	// exactly as it does for real; the owner's clipboard is never opened. The
	// private block's steps fail on request, through the same decision.
	when NEWTPAD_TESTS {
		if clipboard_is_virtual() {
			f := clip_virtual_fail
			if !clipboard_exact_ok(must, f != .Format, f != .Copy, true) {return false, 0, .Exact, 0}
			if !clipboard_exact_ok(must, true, true, f != .Set) {
				// As for real: the clipboard was emptied and took the text, then
				// refused the private block.
				drive_clip_set_blocks(units, nil)
				return false, 0, .Exact, 0
			}
			drive_clip_set_blocks(units, exact)
			clipboard_sets += 1
			if g_drive.on {drive_event(.Clipboard, "set", "", "virtual", "", len(s))}
			return true, n, .None, bad
		}
	}

	// From here on, only the hand-over to Windows: what the blocks hold and
	// whether to go on are decided above and by clipboard_exact_ok.
	h := clipboard_global_copy(([^]u8)(raw_data(units))[:len(units) * 2])
	if h == nil {return false, 0, .Refused, 0}
	hx: win.HGLOBAL
	fx := clipboard_format_exact() if exact != nil else 0
	if fx != 0 {hx = clipboard_global_copy(exact)}
	if !clipboard_exact_ok(must, fx != 0, hx != nil, true) {
		win.GlobalFree(h)
		if hx != nil {win.GlobalFree(hx)}
		return false, 0, .Exact, 0
	}

	when NEWTPAD_TESTS {
		if drive_trip("clipboard_set_text") {
			win.GlobalFree(h)
			if hx != nil {win.GlobalFree(hx)}
			return false, 0, .Refused, 0
		}
		clip_note_open()
	}
	if !win.OpenClipboard(owner) {
		// Routine, not exotic: any clipboard manager, an RDP session, or another
		// app mid-copy holds it briefly.
		win.GlobalFree(h)
		if hx != nil {win.GlobalFree(hx)}
		return false, 0, .Refused, 0
	}
	defer win.CloseClipboard()
	win.EmptyClipboard()
	if win.SetClipboardData(win.CF_UNICODETEXT, win.HANDLE(h)) == nil {
		win.GlobalFree(h) // ownership only transfers on success
		if hx != nil {win.GlobalFree(hx)}
		return false, 0, .Refused, 0
	}
	set_ok := hx == nil || win.SetClipboardData(win.UINT(fx), win.HANDLE(hx)) != nil
	if !set_ok {win.GlobalFree(hx)}
	// The text is on the clipboard either way; without the private block a
	// Cut must not delete the NULs, so this is a failure.
	if !clipboard_exact_ok(must, true, true, set_ok) {return false, 0, .Exact, 0}
	clipboard_sets += 1
	return true, n, .None, bad
}

// A movable global block holding `b`, or nil.
@(private = "file")
@(optimization_mode = "favor_size")
clipboard_global_copy :: proc(b: []u8) -> win.HGLOBAL {
	h := win.HGLOBAL(win.GlobalAlloc(win.GMEM_MOVEABLE, uint(max(len(b), 1))))
	if h == nil {return nil}
	dst := ([^]u8)(win.GlobalLock(h))
	if dst == nil {
		win.GlobalFree(h) // the clipboard never took ownership
		return nil
	}
	copy(dst[:len(b)], b)
	win.GlobalUnlock(h)
	return h
}

// A clipboard block as a slice bounded by its real size, locked until unlocked.
@(private = "file")
@(optimization_mode = "favor_size")
clipboard_global_view :: proc(h: win.HANDLE) -> (b: []u8, ok: bool) {
	if h == nil {return nil, false}
	p := win.GlobalLock(win.HGLOBAL(h))
	if p == nil {return nil, false}
	return ([^]u8)(p)[:int(win.GlobalSize(win.HGLOBAL(h)))], true
}

clipboard_get_text :: proc(owner: win.HWND, allocator := context.allocator) -> (text: string, ok: bool) {
	r := clipboard_read(owner, allocator)
	return r.text, r.why == .None
}

// Is there a byte in `s` that is not part of a UTF-8 character?
@(private = "file")
utf8_damaged :: proc(s: string) -> bool {
	for r, i in s {if r == '\uFFFD' && s[i] != 0xEF {return true}}
	return false
}

// The same, and what went wrong, for a paste that says so.
@(optimization_mode = "favor_size")
clipboard_read :: proc(owner: win.HWND, allocator := context.allocator) -> (r: Clip_Read) {
	// Driven: paste from the virtual clipboard's blocks, through the same
	// decision the real path makes; an empty one is an empty clipboard.
	when NEWTPAD_TESTS {
		if clipboard_is_virtual() {
			tb, xb, has := drive_clip_blocks(context.temp_allocator)
			switch {
			case !has:
				r.why = .No_Text
			case len(tb) == 0: // it has a terminator at least
				r.why = .No_Memory
			case:
				r = clipboard_read_blocks(tb, xb, allocator)
			}
			if g_drive.on {drive_event(.Clipboard, "get", "", "virtual", "", len(r.text))}
			return
		}
		if drive_trip("clipboard_get_text") {return {why = .No_Text}}
		clip_note_open()
	}
	if !win.OpenClipboard(owner) {return {why = .Busy}}
	defer win.CloseClipboard()

	// Both blocks bounded by GlobalSize, never by a terminator alone.
	h := win.GetClipboardData(win.CF_UNICODETEXT)
	tb, tok := clipboard_global_view(h)
	if !tok {return {why = .No_Text}}
	defer win.GlobalUnlock(win.HGLOBAL(h))
	if fx := clipboard_format_exact(); fx != 0 && win.IsClipboardFormatAvailable(win.UINT(fx)) {
		hx := win.GetClipboardData(win.UINT(fx))
		if xb, xok := clipboard_global_view(hx); xok {
			defer win.GlobalUnlock(win.HGLOBAL(hx))
			return clipboard_read_blocks(([^]u16)(raw_data(tb))[:len(tb) / 2], xb, allocator)
		}
	}
	return clipboard_read_blocks(([^]u16)(raw_data(tb))[:len(tb) / 2], nil, allocator)
}

when NEWTPAD_TESTS {
	// clipboardrealtest only: what another program reads, CF_UNICODETEXT alone.
	clipboard_real_standard_text :: proc(owner: win.HWND, allocator := context.allocator) -> (text: string, ok: bool) {
		clip_note_open()
		if !win.OpenClipboard(owner) {return "", false}
		defer win.CloseClipboard()
		h := win.GetClipboardData(win.CF_UNICODETEXT)
		tb, tok := clipboard_global_view(h)
		if !tok {return "", false}
		defer win.GlobalUnlock(win.HGLOBAL(h))
		r := clipboard_text_from_block(([^]u16)(raw_data(tb))[:len(tb) / 2], allocator)
		return r.text, r.why == .None
	}
}
