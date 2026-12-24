// Layer: base -- CAPITAL AND SMALL LETTERS ARE THE SAME: É and é, П and п, and not only A
// to Z.
//
// THE ONE RULE for every search that ignores case: Find, the filter, its hidden texts, the
// palette and the column filter. It is Unicode's simple case folding, letter for letter
// (fold_table.odin). One letter never becomes two, so ß is not ss. Odin's own tables have only
// a part of the letters: not Ș and ș, nor any letter past U+FFFF.
//
// THE FORMS OF ONE LETTER CAN DIFFER IN LENGTH. k is one byte, and the Kelvin sign K is three.
// So a match is as long as the text it was found in, and never as long as what was typed.
//
// The forms are looked up once, for the typed text. The text that is searched is compared
// with their bytes and is never folded, so a search costs what it did.
package base

import "core:unicode/utf8"

// No letter has more forms: Θ θ ϑ ϴ.
FOLD_FORMS :: 4

@(private)
Fold_Range :: struct {
	first, last: rune,
	step, delta: i32,
}

// The letter that stands for all forms of `r`.
@(private)
fold_of :: proc(r: rune) -> rune {
	lo, hi := 0, len(fold_table)
	for lo < hi {
		mid := (lo + hi) / 2
		if fold_table[mid].last < r {lo = mid + 1} else {hi = mid}
	}
	if lo == len(fold_table) {return r}
	f := fold_table[lo]
	return r + rune(f.delta) if r >= f.first && i32(r - f.first) % f.step == 0 else r
}

// All forms of `r`, itself first.
fold_forms :: proc(r: rune, out: ^[FOLD_FORMS]rune) -> (n: int) {
	out[0] = r
	n = 1
	add :: proc(out: ^[FOLD_FORMS]rune, n: ^int, x: rune) {
		if x == out[0] || n^ == FOLD_FORMS {return}
		out[n^] = x
		n^ += 1
	}
	if r < 0x80 { // the most common ones, without the table
		if r | 0x20 < 'a' || r | 0x20 > 'z' {return}
		add(out, &n, r ~ 0x20)
		if r | 0x20 == 'k' {add(out, &n, 0x212A)}
		if r | 0x20 == 's' {add(out, &n, 0x017F)}
		return
	}
	to := fold_of(r)
	add(out, &n, to)
	for f in fold_table {
		x := to - rune(f.delta)
		if x >= f.first && x <= f.last && i32(x - f.first) % f.step == 0 {add(out, &n, x)}
	}
	return
}

// Every letter that folds to another one, with that one: `for l, to in fold_next(&at)`.
Fold_At :: struct {
	row:  int,
	step: i32,
}

fold_next :: proc(at: ^Fold_At) -> (letter, to: rune, ok: bool) {
	if at.row == len(fold_table) {return}
	f := fold_table[at.row]
	letter = f.first + rune(at.step)
	at.step += f.step
	if f.first + rune(at.step) > f.last {at.row, at.step = at.row + 1, 0}
	return letter, letter + rune(f.delta), true
}

fold_same :: proc(a, b: rune) -> bool {
	if a == b {return true}
	if a < 0x80 && b < 0x80 {return a | 0x20 == b | 0x20 && a | 0x20 >= 'a' && a | 0x20 <= 'z'}
	return fold_of(a) == fold_of(b)
}

// The same text, but for its case. A byte that is no character is only itself.
fold_equal :: proc(a, b: string) -> bool {
	i, j := 0, 0
	for i < len(a) && j < len(b) {
		x, y := char_at(transmute([]u8)a[i:]), char_at(transmute([]u8)b[j:])
		if x.bad || y.bad {
			if x.size != y.size || a[i:][:x.size] != b[j:][:y.size] {return false}
		} else if !fold_same(x.r, y.r) {
			return false
		}
		i += x.size
		j += y.size
	}
	return i == len(a) && j == len(b)
}

// One way to write a character.
Fold_Form :: struct {
	n: u8,
	b: [CHAR_MAX]u8,
}

// A character that is searched for: `lo` or `up`, when it is one byte in the text, or one of
// `forms`. 0xFF in both: it has no form of one byte.
Fold_Char :: struct {
	lo, up: u8,
	n:      u8,
	forms:  [FOLD_FORMS]Fold_Form,
}

// A text that is searched for.
Fold_Text :: struct {
	chars: []Fold_Char,
	first: [256]bool, // the bytes that a match can start with
	most:  int, // the longest match, in bytes
	fixed: int, // the length of every match, or -1: they differ
}

// `fold` false: only as it is typed. Not ok: no memory.
fold_text_make :: proc(s: []u8, fold: bool, allocator := context.allocator) -> (t: Fold_Text, ok: bool) {
	n := 0
	for i := 0; i < len(s); n += 1 {i += char_at(s[i:]).size}
	t.chars = make([]Fold_Char, n, allocator)
	if len(t.chars) != n {return {}, false}
	at := 0
	for &c, k in t.chars {
		ch := char_at(s[at:])
		c.lo, c.up = 0xFF, 0xFF // no text has this byte in a character...
		long := 0
		add :: proc(c: ^Fold_Char, b: []u8, long: ^int) {
			long^ = max(long^, len(b))
			if len(b) == 1 && b[0] < 0x80 {
				if c.lo == 0xFF {c.lo = b[0]}
				c.up = b[0]
				return
			}
			c.forms[c.n].n = u8(len(b))
			copy(c.forms[c.n].b[:], b)
			c.n += 1
		}
		size := ch.size
		if ch.bad || !fold {
			add(&c, s[at:][:size], &long) // ...and one that is searched for as such is a form
		} else {
			forms: [FOLD_FORMS]rune
			for r in forms[:fold_forms(ch.r, &forms)] {
				b, m := utf8.encode_rune(r)
				if m != size {t.fixed = -1}
				add(&c, b[:m], &long)
			}
		}
		t.most += long
		if t.fixed >= 0 {t.fixed += size}
		if k == 0 {
			if c.lo != 0xFF {t.first[c.lo], t.first[c.up] = true, true}
			for f in c.forms[:c.n] {t.first[f.b[0]] = true}
		}
		at += size
	}
	return t, true
}

fold_text_free :: proc(t: ^Fold_Text, allocator := context.allocator) {
	delete(t.chars, allocator)
	t^ = {}
}

// The length of the match that `b` starts with, or -1.
fold_match :: #force_inline proc(t: ^Fold_Text, b: []u8) -> int #no_bounds_check {
	i := 0
	chars: for &c in t.chars {
		if i >= len(b) {return -1}
		x := b[i]
		if x < 0x80 {
			if x != c.lo && x != c.up {return -1}
			i += 1
			continue
		}
		forms: for &f in c.forms[:c.n] {
			n := int(f.n)
			if i + n > len(b) {continue}
			for k in 0 ..< n {if b[i + k] != f.b[k] {continue forms}}
			i += n
			continue chars
		}
		return -1
	}
	return i
}

// Is `t` in `s`? For short texts: a cell.
fold_has :: proc(t: ^Fold_Text, s: string) -> bool {
	for i in 0 ..= len(s) {if fold_match(t, transmute([]u8)s[i:]) >= 0 {return true}}
	return false
}
