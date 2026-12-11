package base

import "core:testing"

@(test)
test_detect_encoding :: proc(t: ^testing.T) {
	utf8_bom := []u8{0xEF, 0xBB, 0xBF, 'h', 'i'}
	e, n := detect_encoding(utf8_bom)
	testing.expect_value(t, e, Encoding.UTF8)
	testing.expect_value(t, n, 3)

	le := []u8{0xFF, 0xFE, 'h', 0}
	e, n = detect_encoding(le)
	testing.expect_value(t, e, Encoding.UTF16LE)
	testing.expect_value(t, n, 2)

	be := []u8{0xFE, 0xFF, 0, 'h'}
	e, n = detect_encoding(be)
	testing.expect_value(t, e, Encoding.UTF16BE)
	testing.expect_value(t, n, 2)

	plain := []u8{'h', 'e', 'l', 'l', 'o'}
	e, n = detect_encoding(plain)
	testing.expect_value(t, e, Encoding.UTF8)
	testing.expect_value(t, n, 0)
}

// Audit 05-04: a file that is ASCII for its first 4 KB -- here, for its first
// 100 KB -- with one Windows-1252 byte after that is Windows-1252, not UTF-8.
// A Source over a byte slice that reads through a proc, as a file source does.
@(private = "file")
enc_test_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
	b := (^[]u8)(impl)^
	if off >= len(b) {return 0}
	return copy(dst, b[off:])
}

@(test)
test_detect_encoding_past_the_head :: proc(t: ^testing.T) {
	AT :: 100 * 1024
	data := make([]u8, AT + 64)
	defer delete(data)
	for i in 0 ..< len(data) {data[i] = 'a' if i % 80 != 79 else '\n'}
	data[AT] = 0xE9 // "é" in Windows-1252; an invalid lead byte in UTF-8
	mem := src_from_bytes(data)
	e, bom, exact := detect_encoding_src(&mem)
	testing.expectf(t, e == .CP1252 && bom == 0 && exact, "private memory, 0xE9 at 100 KB: %v (bom %d, exact %v), want CP1252", e, bom, exact)
	// The bounded path (a file source: any Source with a read proc): head,
	// middle, tail. 0xE9 at 100 KB of a 100 KB file is in the tail sample.
	g := Source{impl = &data, read = enc_test_read, len = len(data)}
	e, _, exact = detect_encoding_src(&g)
	testing.expectf(t, e == .CP1252 && !exact, "read-backed, 0xE9 at 100 KB: %v (exact %v), want CP1252 from a sample", e, exact)
	// Control: the same file with a valid UTF-8 "é" there is UTF-8.
	data2 := make([]u8, AT + 64)
	defer delete(data2)
	copy(data2, data)
	data2[AT], data2[AT + 1] = 0xC3, 0xA9
	m2 := src_from_bytes(data2)
	e, _, _ = detect_encoding_src(&m2)
	testing.expectf(t, e == .UTF8, "control: a UTF-8 é at 100 KB stays UTF-8 (%v)", e)
	// A multi-byte sequence split across the 64 KB window boundary is not a
	// false CP1252.
	data3 := make([]u8, 3 * ENC_SAMPLE)
	defer delete(data3)
	for i in 0 ..< len(data3) {data3[i] = 'b'}
	data3[ENC_SAMPLE - 1], data3[ENC_SAMPLE] = 0xC3, 0xA9
	m3 := src_from_bytes(data3)
	e, _, _ = detect_encoding_src(&m3)
	testing.expectf(t, e == .UTF8, "a sequence across a window edge stays UTF-8 (%v)", e)
	// The last bytes of the file: a lead byte whose "continuation" is a newline
	// is invalid even though the file ends two bytes later (the enctest probe
	// that found this: "caf\xE9\n" at the very end read as UTF-8).
	tail := make([]u8, 100 * 1024 + 5)
	defer delete(tail)
	for i in 0 ..< len(tail) {tail[i] = 'a'}
	copy(tail[100 * 1024:], "caf\xE9\n")
	mt := src_from_bytes(tail)
	e, _, _ = detect_encoding_src(&mt)
	testing.expectf(t, e == .CP1252, "\\xE9\\n as the file's last two bytes is Windows-1252 (%v)", e)
	// A BOM is still the file's own word.
	bomd := []u8{0xEF, 0xBB, 0xBF, 'h', 0xE9}
	mb := src_from_bytes(bomd)
	e, bom, _ = detect_encoding_src(&mb)
	testing.expectf(t, e == .UTF8 && bom == 3, "a UTF-8 BOM wins (%v, %d)", e, bom)
}

@(test)
test_decode_utf16le :: proc(t: ^testing.T) {
	// "Aß" in UTF-16LE with BOM: A=0x0041, ß=0x00DF, plus an emoji surrogate pair
	// U+1F600 = D83D DE00
	data := []u8{0xFF, 0xFE, 0x41, 0x00, 0xDF, 0x00, 0x3D, 0xD8, 0x00, 0xDE}
	enc, bom := detect_encoding(data)
	out, alloc := decode_to_utf8(data, enc, bom)
	defer if alloc {delete(out)}
	testing.expect(t, alloc)
	testing.expect_value(t, string(out), "Aß😀")
}

@(test)
test_decode_utf8_nocopy :: proc(t: ^testing.T) {
	data := []u8{0xEF, 0xBB, 0xBF, 'h', 'i'}
	enc, bom := detect_encoding(data)
	out, alloc := decode_to_utf8(data, enc, bom)
	testing.expect(t, !alloc)
	testing.expect_value(t, string(out), "hi")
}

@(test)
test_encode_roundtrip :: proc(t: ^testing.T) {
	orig := "Aß😀 hi\nx" // ASCII + 2-byte + 4-byte (surrogate) + newline
	utf8_bytes := transmute([]u8)orig

	// UTF-16LE round-trip
	le := encode_from_utf8(utf8_bytes, .UTF16LE, true)
	defer delete(le)
	testing.expect(t, le[0] == 0xFF && le[1] == 0xFE) // BOM
	enc, bom := detect_encoding(le)
	testing.expect_value(t, enc, Encoding.UTF16LE)
	back, alloc := decode_to_utf8(le, enc, bom)
	defer if alloc {delete(back)}
	testing.expect_value(t, string(back), orig)

	// UTF-16BE round-trip
	be := encode_from_utf8(utf8_bytes, .UTF16BE, true)
	defer delete(be)
	testing.expect(t, be[0] == 0xFE && be[1] == 0xFF)
	e2, b2 := detect_encoding(be)
	back2, a2 := decode_to_utf8(be, e2, b2)
	defer if a2 {delete(back2)}
	testing.expect_value(t, string(back2), orig)

	// UTF-8 with BOM
	u8b := encode_from_utf8(utf8_bytes, .UTF8, true)
	defer delete(u8b)
	testing.expect(t, u8b[0] == 0xEF && u8b[1] == 0xBB && u8b[2] == 0xBF)
	testing.expect_value(t, string(u8b[3:]), orig)
}

@(test)
test_line_nav :: proc(t: ^testing.T) {
	b := transmute([]u8)string("alpha\nbeta\ngamma")
	testing.expect_value(t, line_end(b, 0), 5) // '\n' after alpha
	testing.expect_value(t, next_line_start(b, 0), 6) // start of beta
	testing.expect_value(t, next_line_start(b, 6), 11) // start of gamma
	testing.expect_value(t, prev_line_start(b, 11), 6) // back to beta
	testing.expect_value(t, prev_line_start(b, 6), 0) // back to alpha
	testing.expect_value(t, prev_line_start(b, 0), 0) // clamp at top
	testing.expect_value(t, line_end(b, 11), 16) // last line ends at len
}

// Windows-1252 cannot hold an em-dash, a curly quote or an emoji. The encoder
// substituted '?' for each and said nothing, so pasting modern text into a
// legacy file destroyed it on save while the app reported success. The count is
// what lets the save path ask the user first.
@(test)
test_encode_lossy_count :: proc(t: ^testing.T) {
	// Plain ASCII is representable everywhere.
	testing.expect_value(t, encode_lossy_count(transmute([]u8)string("hello"), Encoding.CP1252), 0)

	// These have CP1252 slots even though they are non-ASCII.
	testing.expect_value(t, encode_lossy_count(transmute([]u8)string("café — “quoted”"), Encoding.CP1252), 0)

	// These do not.
	testing.expect_value(t, encode_lossy_count(transmute([]u8)string("\U0001F600"), Encoding.CP1252), 1)
	testing.expect_value(t, encode_lossy_count(transmute([]u8)string("中文"), Encoding.CP1252), 2)
	testing.expect_value(t, encode_lossy_count(transmute([]u8)string("a\U0001F600b中c"), Encoding.CP1252), 2)

	// Unicode encodings can represent everything, so nothing is ever lost.
	for enc in ([]Encoding{.UTF8, .UTF16LE, .UTF16BE}) {
		testing.expect_value(t, encode_lossy_count(transmute([]u8)string("\U0001F600中"), enc), 0)
	}

	// And the loss the count predicts is the loss that actually happens.
	lossy := transmute([]u8)string("a\U0001F600b")
	out := encode_from_utf8(lossy, .CP1252, false, context.temp_allocator)
	testing.expect_value(t, string(out), "a?b")
}
