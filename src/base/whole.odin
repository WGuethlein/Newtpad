// Layer: base -- WHERE A WHOLE CHARACTER BEGINS AND ENDS: what the eye sees as one. A flag
// is two code points, a family up to eleven, and an accent can be a code point of its own.
//
// THE ONE RULE for the caret, the selection and the keys that delete, in the text and in
// every field. It is Unicode's (UAX #29, extended grapheme clusters). characters.odin says
// what ONE code point is, and stays the rule for finding, saving and drawing.
//
// Two ways to ask:
//   - forward, over text that is read anyway: a Whole_Walk, which is told each code point
//     and answers whether a new whole character begins with it;
//   - at one place: whole_next, whole_prev and the others below, on a []u8 or a Piece_Table.
//
// A byte that is not text stands alone: nothing joins it.
package base

// The class of a code point: Grapheme_Cluster_Break, with Extended_Pictographic and
// Indic_Conjunct_Break where they matter.
Whole_Class :: enum u8 {
	Other,
	CR,
	LF,
	Control,
	Mark, // goes with what is before it...
	Mark_Plain, // ...but ends an Indic conjunct
	Linker, // ...and joins the consonant after it, too
	Joiner, // U+200D
	Spacing,
	Prepend,
	Flag, // a regional indicator: two of them are a flag
	Picture,
	Consonant,
	L,
	V,
	T,
	LV,
	LVT,
}

whole_class :: proc(r: rune) -> Whole_Class {
	switch {
	case r < 0x300:
		switch r {
		case '\r':
			return .CR
		case '\n':
			return .LF
		case 0 ..< 0x20, 0x7F ..< 0xA0, 0xAD:
			return .Control
		case 0xA9, 0xAE:
			return .Picture
		}
		return .Other
	case r >= 0x3400 && r < 0xA000:
		return .Other // the Chinese characters, before a search
	case r >= 0xAC00 && r <= 0xD7A3:
		return .LV if (r - 0xAC00) % 28 == 0 else .LVT
	case r == 0xFFFD:
		return .Control // what char_at gives for a byte that is no text
	}
	lo, hi := 0, len(whole_table)
	for lo < hi {
		mid := (lo + hi) / 2
		if whole_table[mid] >> 8 <= u32(r) {lo = mid + 1} else {hi = mid}
	}
	return Whole_Class(whole_table[lo - 1] & 0xFF)
}

// The zero value is the start of a text, or any place where a whole character begins.
Whole_Walk :: struct {
	plain:   bool, // the last one was printable ASCII, so the next one begins anew if it is, too
	any:     bool,
	last:    Whole_Class,
	flag:    bool, // `last` is the first half of a flag
	picture: u8, // 1: a picture and its marks. 2: ...and a joiner
	indic:   u8, // 1: a consonant and its marks. 2: ...with a linker among them
}

// Does a whole character begin with `r`, the next code point?
whole_step :: #force_inline proc(w: ^Whole_Walk, r: rune) -> bool {
	if w.plain && r >= 0x20 && r < 0x7F {return true}
	return whole_step_class(w, whole_class(r), r >= 0x20 && r < 0x7F)
}

@(private = "file")
whole_step_class :: proc(w: ^Whole_Walk, c: Whole_Class, plain := false) -> (begins: bool) {
	begins = !w.any || whole_break(w, c)
	w.flag = c == .Flag && !(w.last == .Flag && w.flag)
	#partial switch c {
	case .Picture:
		w.picture = 1
	case .Mark, .Mark_Plain, .Linker:
		if w.picture == 2 {w.picture = 0}
	case .Joiner:
		w.picture = 2 if w.picture == 1 else 0
	case:
		w.picture = 0
	}
	#partial switch c {
	case .Consonant:
		w.indic = 1
	case .Linker:
		if w.indic == 1 {w.indic = 2}
	case .Mark, .Joiner:
	case:
		w.indic = 0
	}
	w.last, w.any, w.plain = c, true, plain
	return
}

@(private = "file")
whole_break :: proc(w: ^Whole_Walk, c: Whole_Class) -> bool {
	a := w.last
	#partial switch a { 	// GB3 to GB5
	case .CR:
		return c != .LF
	case .LF, .Control:
		return true
	}
	#partial switch c {
	case .CR, .LF, .Control:
		return true
	case .Mark, .Mark_Plain, .Linker, .Joiner, .Spacing: // GB9, GB9a
		return false
	}
	if a == .Prepend {return false} // GB9b
	#partial switch c {
	case .L, .LV, .LVT: // GB6
		return a != .L
	case .V: // GB6, GB7
		return a != .L && a != .V && a != .LV
	case .T: // GB7, GB8
		return a != .V && a != .LV && a != .T && a != .LVT
	case .Consonant: // GB9c
		return w.indic != 2
	case .Picture: // GB11
		return w.picture != 2
	case .Flag: // GB12, GB13
		return !(a == .Flag && w.flag)
	}
	return true
}

// Does one begin between `a` and `b` whatever is before them? The places where that needs
// more of the text say no.
@(private = "file")
whole_sure :: proc(a, b: Whole_Class) -> bool {
	#partial switch b {
	case .Consonant:
		if a == .Linker || a == .Mark || a == .Joiner {return false}
	case .Picture:
		if a == .Joiner {return false}
	case .Flag:
		if a == .Flag {return false}
	}
	w: Whole_Walk
	whole_step_class(&w, a)
	return whole_step_class(&w, b)
}

// --- at one place ---------------------------------------------------------------

// No text has a character this long. One that is longer is cut here, so that no key reads
// a whole file of accents.
WHOLE_MAX :: 1024 * 1024

@(private = "file")
Whole_Text :: struct {
	pt:  ^Piece_Table, // nil: `s` is all of the text
	n:   int,
	s:   []u8, // the bytes from `at` on
	at:  int,
	buf: [512]u8,
}

@(private = "file")
whole_open_bytes :: proc(t: ^Whole_Text, text: []u8) {t.pt, t.n, t.s, t.at = nil, len(text), text, 0}
@(private = "file")
whole_open_pt :: proc(t: ^Whole_Text, pt: ^Piece_Table) {t.pt, t.n, t.s, t.at = pt, pt.length, nil, 0}
@(private = "file")
whole_open :: proc {
	whole_open_bytes,
	whole_open_pt,
}

// The bytes around `pos`: enough to know the code point before it and the one after it.
@(private = "file")
whole_near :: proc(t: ^Whole_Text, pos: int) -> (s: []u8, i: int) {
	lo, hi := max(0, pos - 2 * CHAR_MAX), min(t.n, pos + 2 * CHAR_MAX)
	if t.pt != nil && (lo < t.at || hi > t.at + len(t.s)) {
		t.at = max(0, pos - len(t.buf) / 2)
		t.s = t.buf[:min(len(t.buf), t.n - t.at)]
		if got := pt_read(t.pt, t.at, t.s); got < len(t.s) {
			for &b in t.s[got:] {b = 0}
		}
	}
	return t.s, pos - t.at
}

// The whole character that holds the byte at `pos`, for a `pos` inside the text.
@(private = "file")
whole_around :: proc(t: ^Whole_Text, pos: int) -> (lo, hi: int) {
	s, i := whole_near(t, pos)
	p := t.at + char_floor(s, i)
	// Back to a place where one begins for sure.
	lo = p
	s, i = whole_near(t, lo)
	b := whole_class(char_at(s[i:]).r)
	for lo > 0 && p - lo < WHOLE_MAX {
		s, i = whole_near(t, lo)
		k := char_before(s[:i])
		a := whole_class(char_at(s[i - k:]).r)
		if whole_sure(a, b) {break}
		lo -= k
		b = a
	}
	// Forward from there.
	w: Whole_Walk
	hi = lo
	for hi < t.n && hi - p < WHOLE_MAX {
		s, i = whole_near(t, hi)
		c := char_at(s[i:])
		if whole_step(&w, c.r) {
			if hi > p {return}
			lo = hi
		}
		hi += c.size
	}
	return
}

// The end of the whole character that begins at `pos`, or that `pos` is inside of.
whole_next :: proc(text: $T, pos: int) -> int {
	t: Whole_Text = ---
	whole_open(&t, text)
	if pos >= t.n {return t.n}
	_, hi := whole_around(&t, max(pos, 0))
	return hi
}

// The start of the whole character that ends at `pos`, or that `pos` is inside of.
whole_prev :: proc(text: $T, pos: int) -> int {
	t: Whole_Text = ---
	whole_open(&t, text)
	p := min(pos, t.n)
	if p <= 0 {return 0}
	lo, _ := whole_around(&t, p - 1)
	return lo
}

// `pos`, or the start of the whole character that `pos` is inside of.
whole_floor :: proc(text: $T, pos: int) -> int {
	t: Whole_Text = ---
	whole_open(&t, text)
	if pos <= 0 || pos >= t.n {return clamp(pos, 0, t.n)}
	lo, _ := whole_around(&t, pos)
	return lo
}

// The place for a caret that an edit or a click left at `pos`: `pos`, or the END of the whole
// character that it is inside of. Never the start: the next Delete would take what was before
// the caret. Inside a CRLF it is the start, on the same line.
whole_land :: proc(text: $T, pos: int) -> int {
	t: Whole_Text = ---
	whole_open(&t, text)
	if pos <= 0 || pos >= t.n {return clamp(pos, 0, t.n)}
	lo, hi := whole_around(&t, pos)
	if lo == pos {return pos}
	s, i := whole_near(&t, pos)
	return lo if s[i] == '\n' else hi
}

// Backspace after an emoji of several code points takes all of it. False: only the last
// person of a family (multi-cursor design, question 4).
BACKSPACE_WHOLE_EMOJI :: true

// Where Backspace at `pos` deletes from: a flag, an emoji or a line break goes as a whole, and
// of a letter only the last accent, so that a wrong one can be put right. A sign that only
// chooses a form of the letter before it (a variation selector) goes with that letter.
whole_back :: proc(text: $T, pos: int) -> int {
	t: Whole_Text = ---
	whole_open(&t, text)
	p := min(pos, t.n)
	if p <= 0 {return 0}
	lo, _ := whole_around(&t, p - 1)
	s, i := whole_near(&t, lo)
	first := whole_class(char_at(s[i:]).r)
	s, i = whole_near(&t, p)
	k := char_before(s[:i])
	last := char_at(s[i - k:]).r
	if first == .CR || first == .Flag || last == 0x20E3 {return lo} // 0x20E3: the box around a digit
	if first == .Picture && BACKSPACE_WHOLE_EMOJI {return lo}
	p -= k
	for p > lo && (last >= 0xFE00 && last <= 0xFE0F || last >= 0xE0100 && last <= 0xE01EF || last >= 0x1F3FB && last <= 0x1F3FF) {
		s, i = whole_near(&t, p)
		k = char_before(s[:i])
		last = char_at(s[i - k:]).r
		p -= k
	}
	if first == .Picture && p > lo {
		s, i = whole_near(&t, p)
		if i >= 3 && string(s[i - 3:i]) == "\u200D" {p -= 3}
	}
	return p
}
