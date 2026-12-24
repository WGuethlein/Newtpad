// Layer: base (pure) — character classification and word-boundary walking.
//
// Lives here rather than in program/doc.odin so it is reachable by `odin test`:
// the previous two-class predicate was file-private in package main, and the
// asymmetry it caused therefore had no unit test to catch it.
package base

// Three classes, which is what makes the two directions agree. With only
// word/non-word, a rightward walk skipped punctuation runs into the next word
// and stopped at its END, while a leftward walk stopped at word STARTS — so
// Ctrl+Right and Ctrl+Left visited different offsets in the same text.
Char_Class :: enum u8 {
	Space,
	Word,
	Punct,
}

// Byte-level classification. Every byte >= 0x80 classes as Word, which keeps
// CJK and accented text behaving as words but also lumps non-ASCII punctuation
// (curly quotes, em dashes) in with them. Fixing that means decoding runes in
// the nav loop; recorded as a known limitation in the batch-1 spec rather than
// silently inherited.
char_class :: proc(b: u8) -> Char_Class {
	switch {
	case b == ' ', b == '\t', b == '\r', b == '\n':
		return .Space
	case b >= '0' && b <= '9', b >= 'A' && b <= 'Z', b >= 'a' && b <= 'z', b == '_', b >= 0x80:
		return .Word
	}
	return .Punct
}

@(private = "file")
class_at :: proc(pt: ^Piece_Table, pos: int) -> Char_Class {
	b: [1]u8
	if pt_read(pt, pos, b[:]) != 1 {return .Space}
	return char_class(b[0])
}

// NO WORD IS LONGER THAN THIS. A file can be one word of a gigabyte (hex, a dump), and a key
// that walked over all of it would stop the window. The next key goes on from there.
WORD_MAX :: 16 << 20

// How far the bytes of class `c` go on from `p`, not past `stop`. `ok` false: a read was
// refused there, and what comes after is not known.
//
// In blocks: a tree walk for each byte took 75 ms for a word of 4 MB, and this takes 11. The first block is
// short, because nearly every word is.
@(private = "file")
class_on :: proc(pt: ^Piece_Table, p, stop: int, c: Char_Class) -> (to: int, ok: bool) {
	p := p
	buf: [16 * 1024]u8
	for n := 64; p < stop; n = min(4 * n, len(buf)) {
		got := pt_read(pt, p, buf[:min(n, stop - p)])
		if got <= 0 || pt_faulted(pt) {return p, false}
		for b in buf[:got] {
			if char_class(b) != c {return p, true}
			p += 1
		}
	}
	return p, true
}

@(private = "file")
class_back :: proc(pt: ^Piece_Table, p, stop: int, c: Char_Class) -> (to: int, ok: bool) {
	p := p
	buf: [16 * 1024]u8
	for n := 64; p > stop; n = min(4 * n, len(buf)) {
		m := min(n, p - stop)
		if pt_read(pt, p - m, buf[:m]) != m || pt_faulted(pt) {return p, false}
		#reverse for b in buf[:m] {
			if char_class(b) != c {return p, true}
			p -= 1
		}
	}
	return p, true
}

// The end of the run of `c` that goes on at `p`. A whole character (whole.odin) has the class
// of its first byte, so a run ends only where one begins: "!" with an accent is a sign.
// A refused read: `p` itself, because nothing is known.
pt_run_end :: proc(pt: ^Piece_Table, p: int, c: Char_Class) -> int {
	from, p := p, p
	stop := min(pt.length, p + WORD_MAX)
	for p < stop {
		ok: bool
		p, ok = class_on(pt, p, stop, c)
		if !ok {return from}
		if p >= stop {break}
		q := whole_land(pt, p)
		if q <= p {return p}
		p = q
	}
	return whole_land(pt, p)
}

// Its mirror: the start of the run of `c` that ends at `p`.
pt_run_start :: proc(pt: ^Piece_Table, p: int, c: Char_Class) -> int {
	from, p := p, p
	stop := max(0, p - WORD_MAX)
	for p > stop {
		ok: bool
		p, ok = class_back(pt, p, stop, c)
		if !ok {return from}
		if p <= stop {break}
		q := whole_prev(pt, p) // of the character that ends at `p`, or that `p` is inside of
		if class_at(pt, q) != c {return whole_land(pt, p)}
		p = q
	}
	return whole_floor(pt, p)
}

// Start of the next token at or after `pos`: skip the current run, then any
// whitespace. Lands on a token START, which is what makes it the mirror of
// pt_word_left.
pt_word_right :: proc(pt: ^Piece_Table, pos: int) -> int {
	p := whole_floor(pt, pos)
	if p >= pt.length {return pt.length}
	if c := class_at(pt, p); c != .Space {p = pt_run_end(pt, p, c)}
	return pt_run_end(pt, p, .Space)
}

// Start of the token before `pos`: skip whitespace backwards, then the run that
// ends there, stopping at its first byte.
pt_word_left :: proc(pt: ^Piece_Table, pos: int) -> int {
	p := whole_land(pt, pos)
	if p > 0 && class_at(pt, whole_prev(pt, p)) == .Space {p = pt_run_start(pt, p, .Space)}
	if p == 0 {return 0}
	return pt_run_start(pt, p, class_at(pt, whole_prev(pt, p)))
}
