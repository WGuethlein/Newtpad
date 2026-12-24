#+build-project-name !product
package base

import "core:mem"
import "core:testing"
import "core:unicode/utf8"

// Every text of up to 5 bytes over 16 bytes that matter, against a second definition: the
// longest piece from the lead byte that is one valid character on its own. Forward, back,
// inside, in a tree of one-byte pieces, and the iterator that draws.
@(test)
test_characters :: proc(t: ^testing.T) {
	ALPHABET := [16]u8{'a', '\n', 0x00, 0x80, 0x92, 0x9F, 0xA0, 0xBF, 0xC0, 0xC3, 0xE2, 0xE9, 0xED, 0xF0, 0xF4, 0xFF}
	size_of_one :: proc(s: []u8) -> int {
		for k := min(4, len(s)); k > 1; k -= 1 {
			if utf8.valid_string(string(s[:k])) && utf8.rune_count_in_string(string(s[:k])) == 1 {return k}
			if k == 3 && s[0] == 0xED && s[1] >= 0xA0 && s[1] <= 0xBF && s[2] >= 0x80 && s[2] <= 0xBF {return k}
		}
		return 1
	}
	buf: [5]u8
	bad, texts := 0, 0
	for length in 1 ..= 5 {
		total := 1 << uint(4 * length)
		for v := 0; v < total; v += 1 if length < 5 else 7 {
			for i in 0 ..< length {buf[i] = ALPHABET[(v >> uint(4 * i)) & 15]}
			s := buf[:length]
			texts += 1
			starts: [6]bool
			it := char_iter(string(s))
			for at := 0; at < length; {
				starts[at] = true
				n := size_of_one(s[at:])
				r, off, more := char_next(&it)
				c := char_at(s[at:])
				if c.size != n || !more || off != at || r != c.r || char_before(s[:at + n]) != n {bad += 1}
				at += n
			}
			starts[length] = true
			for i in 0 ..= length {
				f := i
				for !starts[f] {f -= 1}
				if char_floor(s, i) != f {bad += 1}
			}
		}
	}
	testing.expectf(t, bad == 0, "%d of %d texts read as other characters", bad, texts)
	testing.expect(t, texts > 200_000)

	pt := pt_init(nil)
	defer pt_destroy(&pt)
	text := "a\x92\xC3\xA9\xE9 \xED\xA0\xBD\xF0\x9F\x98\x80\xE4\xB8"
	for i in 0 ..< len(text) {pt_insert(&pt, i / 2, transmute([]u8)text[i:i + 1])} // pieces in any order...
	pt_delete(&pt, 0, pt.length)
	for i := len(text) - 1; i >= 0; i -= 1 {pt_insert(&pt, 0, transmute([]u8)text[i:i + 1])} // ...then one for each byte
	want := []int{0, 1, 2, 4, 5, 6, 9, 13, 14, 15}
	for k in 0 ..< len(want) - 1 {
		testing.expect_value(t, whole_next(&pt, want[k]), want[k + 1])
		testing.expect_value(t, whole_prev(&pt, want[k + 1]), want[k])
		for i in want[k] ..< want[k + 1] {testing.expect_value(t, pt_char_floor(&pt, i), want[k])}
	}
	testing.expect_value(t, whole_next(&pt, len(text)), len(text))
	testing.expect_value(t, whole_prev(&pt, 0), 0)
}

// The question before a save whether a UTF-16 file needs a mark, without memory.
@(test)
test_utf16_needs_bom_no_memory :: proc(t: ^testing.T) {
	context.temp_allocator = {proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {return nil, .Out_Of_Memory}, nil}
	context.allocator = context.temp_allocator
	text := "hello, a long enough line of plain text"
	testing.expect(t, !utf16_needs_bom(transmute([]u8)text, .UTF16LE))
	testing.expect(t, !utf16_needs_bom(transmute([]u8)text, .UTF16BE))
	testing.expect(t, utf16_needs_bom(transmute([]u8)string("ab"), .UTF16LE))
}
