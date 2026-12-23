// Layer: base -- WHAT ONE CHARACTER OF THE INTERNAL TEXT IS.
//
// The text is UTF-8, and a damaged file brings bytes in that are not. A character is:
//
//   - one valid UTF-8 sequence, or
//   - half a surrogate pair of a UTF-16 file, kept as three bytes (encoding.odin), or
//   - one byte that is part of neither.
//
// THE ONE RULE for everything that steps through text: the arrows, Delete and Backspace,
// a click, a column, a wrapped row, the count of a selection, a search, a re-encoded
// save, and the drawing. Never the length that the first byte promises: after a stray
// byte that takes good characters along.
//
// A lead byte is never inside another character. So where the characters begin does not
// depend on where a walk starts, and a step back is as sure as a step forward.
//
// A CR LF is two characters here. The callers for which a line break is one caret step
// say so themselves (pt_crlf_at).
package base

import "core:unicode/utf8"

// No character is longer. A walk that reads a text in pieces decides on a character only
// with this many bytes of it, or with the end of the text.
CHAR_MAX :: 4

Char :: struct {
	r:         rune, // U+FFFD when `bad`: what is drawn for it
	size:      int, // bytes of the internal text
	bad:       bool, // no text: a stray byte, or half a pair
	surrogate: bool, // ...half a pair, and `unit` is it
	unit:      u16,
}

// The character that `data` starts with. Not for an empty `data`.
char_at :: proc(data: []u8) -> Char #no_bounds_check {
	if data[0] < 0x80 {return {r = rune(data[0]), size = 1}}
	r, size := utf8.decode_rune(data)
	if r != utf8.RUNE_ERROR || size > 1 {return {r = r, size = size}}
	if len(data) >= 3 && data[0] == 0xED && data[1] >= 0xA0 && data[1] <= 0xBF && data[2] >= 0x80 && data[2] <= 0xBF {
		return {r = utf8.RUNE_ERROR, size = 3, bad = true, surrogate = true, unit = 0xD000 | u16(data[1] & 0x3F) << 6 | u16(data[2] & 0x3F)}
	}
	return {r = utf8.RUNE_ERROR, size = 1, bad = true}
}

// The size of the character that `data` ends with, 0 for an empty `data`.
char_before :: proc(data: []u8) -> int {
	n := len(data)
	if n == 0 {return 0}
	for k in 1 ..= min(n, CHAR_MAX) {
		if data[n - k] & 0xC0 == 0x80 {continue} // a lead byte may be further back
		return k if char_at(data[n - k:]).size == k else 1
	}
	return 1
}

// `i`, or the start of the character that `i` is inside of.
char_floor :: proc(data: []u8, i: int) -> int {
	if i <= 0 || i >= len(data) {return clamp(i, 0, len(data))}
	for k in 1 ..< min(i + 1, CHAR_MAX) {
		if data[i - k + 1] & 0xC0 != 0x80 {break}
		if data[i - k] & 0xC0 == 0x80 {continue}
		return i - k if char_at(data[i - k:]).size > k else i
	}
	return i
}

// for r, off in char_next(&it): the characters of a string as they are drawn.
Char_Iter :: struct {
	s:  string,
	at: int,
}

char_iter :: #force_inline proc(s: string) -> Char_Iter {return {s = s}}

char_next :: #force_inline proc(it: ^Char_Iter) -> (r: rune, off: int, ok: bool) {
	if it.at >= len(it.s) {return}
	off = it.at
	if b := it.s[off]; b < 0x80 {
		it.at += 1
		return rune(b), off, true
	}
	c := char_at(transmute([]u8)it.s[off:])
	it.at += c.size
	return c.r, off, true
}

char_count :: proc(s: string) -> (n: int) {
	it := char_iter(s)
	for _ in char_next(&it) {n += 1}
	return
}

// The place after the character at `pos`, and the place before the one that ends there.
pt_char_next :: proc(pt: ^Piece_Table, pos: int) -> int {
	if pos >= pt.length {return pt.length}
	b: [CHAR_MAX]u8
	n := pt_read(pt, pos, b[:min(len(b), pt.length - pos)])
	return pos + (char_at(b[:n]).size if n > 0 else 1)
}

pt_char_prev :: proc(pt: ^Piece_Table, pos: int) -> int {
	p := min(pos, pt.length)
	if p <= 0 {return 0}
	b: [CHAR_MAX]u8
	n := min(len(b), p)
	return p - max(char_before(b[:pt_read(pt, p - n, b[:n])]), 1)
}

// `pos`, or the start of the character that `pos` is inside of.
pt_char_floor :: proc(pt: ^Piece_Table, pos: int) -> int {
	if pos <= 0 || pos >= pt.length {return clamp(pos, 0, pt.length)}
	b: [2 * CHAR_MAX]u8
	lo := max(0, pos - CHAR_MAX + 1)
	n := pt_read(pt, lo, b[:min(pos + CHAR_MAX - 1, pt.length) - lo])
	return lo + char_floor(b[:n], pos - lo)
}
