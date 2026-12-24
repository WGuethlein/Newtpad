#+build-project-name !product
package base

import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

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
	out_d := decode_to_utf8(data, enc, bom)
	out, alloc := out_d.text, out_d.allocated
	defer if alloc {delete(out)}
	testing.expect(t, alloc)
	testing.expect_value(t, string(out), "Aß😀")
}

@(test)
test_decode_utf8_nocopy :: proc(t: ^testing.T) {
	data := []u8{0xEF, 0xBB, 0xBF, 'h', 'i'}
	enc, bom := detect_encoding(data)
	out_d := decode_to_utf8(data, enc, bom)
	out, alloc := out_d.text, out_d.allocated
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
	back_d := decode_to_utf8(le, enc, bom)
	back, alloc := back_d.text, back_d.allocated
	defer if alloc {delete(back)}
	testing.expect_value(t, string(back), orig)

	// UTF-16BE round-trip
	be := encode_from_utf8(utf8_bytes, .UTF16BE, true)
	defer delete(be)
	testing.expect(t, be[0] == 0xFE && be[1] == 0xFF)
	e2, b2 := detect_encoding(be)
	back2_d := decode_to_utf8(be, e2, b2)
	back2, a2 := back2_d.text, back2_d.allocated
	defer if a2 {delete(back2)}
	testing.expect_value(t, string(back2), orig)

	// UTF-8 with BOM
	u8b := encode_from_utf8(utf8_bytes, .UTF8, true)
	defer delete(u8b)
	testing.expect(t, u8b[0] == 0xEF && u8b[1] == 0xBB && u8b[2] == 0xBF)
	testing.expect_value(t, string(u8b[3:]), orig)
}

// A5 b1: a BOM only when asked for, UTF-16 like UTF-8. The expected bytes are
// literals, so the product's encoder is never its own oracle.
@(test)
test_encoding_bom_only_when_asked :: proc(t: ^testing.T) {
	Row :: struct {
		enc:  Encoding,
		add:  bool,
		want: string,
	}
	rows := []Row {
		{.UTF16LE, false, ""},
		{.UTF16BE, false, ""},
		{.UTF16LE, true, "\xff\xfe"},
		{.UTF16BE, true, "\xfe\xff"},
		{.UTF8, false, ""},
		{.UTF8, true, "\xef\xbb\xbf"},
		{.CP1252, true, ""},
	}
	for r in rows {
		dst: [3]u8
		n := encoding_bom(dst[:], r.enc, r.add)
		testing.expectf(t, string(dst[:n]) == r.want, "encoding_bom(%v, add_bom=%v) = %v, want %v", r.enc, r.add, dst[:n], transmute([]u8)r.want)
	}
}

// A5 b2: the whole-file reference encoder agrees: no BOM unless asked for.
@(test)
test_encode_from_utf8_no_bom :: proc(t: ^testing.T) {
	src := transmute([]u8)string("hi\r\n")
	le := encode_from_utf8(src, .UTF16LE, false, context.temp_allocator)
	testing.expectf(t, string(le) == "h\x00i\x00\r\x00\n\x00", "UTF-16 LE, add_bom=false: %v", le)
	be := encode_from_utf8(src, .UTF16BE, false, context.temp_allocator)
	testing.expectf(t, string(be) == "\x00h\x00i\x00\r\x00\n", "UTF-16 BE, add_bom=false: %v", be)
	leb := encode_from_utf8(src, .UTF16LE, true, context.temp_allocator)
	testing.expectf(t, string(leb) == "\xff\xfeh\x00i\x00\r\x00\n\x00", "UTF-16 LE, add_bom=true: %v", leb)
}

// A5 review: a BOM-less UTF-16 save keeps its bytes only where the next open
// reads them as the same encoding.
@(test)
test_utf16_needs_bom :: proc(t: ^testing.T) {
	latin := strings.repeat("hello world, a line of log text\r\n", 300, context.temp_allocator) // ~10 KB
	cyr := strings.repeat("привет мир ", 400, context.temp_allocator) // ~8 KB of UTF-8
	greek := strings.repeat("καλημέρα κόσμε ", 300, context.temp_allocator)
	cjk := strings.repeat("你好世界日志", 300, context.temp_allocator)
	Row :: struct {
		name: string,
		text: string,
		enc:  Encoding,
		want: bool,
	}
	rows := []Row {
		{"4 pairs hi\\r\\n, LE", "hi\r\n", .UTF16LE, true},
		{"4 pairs hi\\r\\n, BE", "hi\r\n", .UTF16BE, true},
		{"long Latin, LE", latin, .UTF16LE, false},
		{"long Latin, BE", latin, .UTF16BE, false},
		{"Cyrillic first, LE", strings.concatenate({cyr, latin}, context.temp_allocator), .UTF16LE, true},
		{"Greek first, BE", strings.concatenate({greek, latin}, context.temp_allocator), .UTF16BE, true},
		{"CJK first, LE", strings.concatenate({cjk, latin}, context.temp_allocator), .UTF16LE, true},
		// 1500 Cyrillic characters typed at the top of a Latin file: 3000 of the
		// window's 4096 bytes have no NUL, so the parity test fails.
		{"Latin, Cyrillic typed at the top, LE", strings.concatenate({strings.repeat("ж", 1500, context.temp_allocator), latin}, context.temp_allocator), .UTF16LE, true},
		{"Latin, one Cyrillic word at the top, LE", strings.concatenate({"привет ", latin}, context.temp_allocator), .UTF16LE, false},
		// An empty BOM-less file opens as UTF-8.
		{"empty, LE", "", .UTF16LE, true},
		// U+FEFF as the first character would be read as a BOM and dropped.
		{"starts with U+FEFF, LE", strings.concatenate({"\uFEFF", latin}, context.temp_allocator), .UTF16LE, true},
		{"UTF-8 never", "hi\r\n", .UTF8, false},
		{"Windows-1252 never", "hi\r\n", .CP1252, false},
	}
	for r in rows {
		head := transmute([]u8)r.text
		if len(head) > UTF16_BOM_PROBE {head = head[:utf8_complete_len(head[:UTF16_BOM_PROBE])]}
		got := utf16_needs_bom(head, r.enc)
		testing.expectf(t, got == r.want, "%s: utf16_needs_bom = %v, want %v", r.name, got, r.want)
	}
	// The probe fills the open's window even for 3-byte characters.
	#assert(UTF16_BOM_PROBE * 2 / 3 >= SNIFF)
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

// Every UTF-16 file comes back byte for byte, also with half a pair or an odd last byte,
// at every place a unit can have in the file.
@(test)
test_utf16_damaged_round_trip :: proc(t: ^testing.T) {
	units := [][]u16 {
		{'a', 0xD800, 'b'}, // a high half alone
		{'a', 0xDC00, 'b'}, // a low half alone
		{0xDC00, 0xD800}, // the two in the wrong order
		{0xD83D, 0xD83D, 0xDE00}, // half a pair before a whole one
		{0xD83D, 0xDE00, 0xDE00},
		{0xDBFF}, // the last unit of the file
		{0xDFFF, 0x4E2D, 0xD7FF, 0xE000, 0xFFFD, 0xFFFF},
	}
	for enc in ([]Encoding{.UTF16LE, .UTF16BE}) do for us in units do for odd in ([]bool{false, true}) do for bom in ([]bool{false, true}) {
		file := make([dynamic]u8, context.temp_allocator)
		if bom {append(&file, ..([]u8{0xFF, 0xFE} if enc == .UTF16LE else []u8{0xFE, 0xFF}))}
		pairs := 0
		for u, i in us {
			append(&file, u8(u), u8(u >> 8))
			if enc == .UTF16BE {slice.swap(file[:], len(file) - 2, len(file) - 1)}
			if i > 0 && us[i - 1] >= 0xD800 && us[i - 1] < 0xDC00 && u >= 0xDC00 && u < 0xE000 {pairs += 1}
		}
		if odd {append(&file, 0x41)}
		d, ok := decode_to_utf8(file[:], enc, 2 if bom else 0, context.temp_allocator)
		back := make([dynamic]u8, context.temp_allocator)
		append(&back, ..encode_from_utf8(d.text, enc, bom, context.temp_allocator))
		if d.odd {append(&back, d.odd_byte)}
		testing.expectf(t, ok && d.odd == odd && slice.equal(back[:], file[:]), "%v, %x, odd %v: the file came back as %x", enc, file[:], odd, back[:])
		halves := 0
		for u in us {if u >= 0xD800 && u < 0xE000 {halves += 1}}
		testing.expect_value(t, d.surrogates, halves - 2 * pairs)
		testing.expect_value(t, encode_lossy_count(d.text, enc), 0)
		testing.expect_value(t, encode_lossy_count(d.text, .UTF8), 0)
		if halves > 2 * pairs {testing.expect(t, encode_lossy_count(d.text, .CP1252) >= halves - 2 * pairs)}
	}
}

// A stray byte in the internal text has no UTF-16 form, and that counts as a loss.
@(test)
test_encode_stray_bytes :: proc(t: ^testing.T) {
	text := transmute([]u8)string("a\xE9b\xC3\xA9\uFFFD\xE3\x81")
	testing.expect_value(t, encode_lossy_count(text, .UTF8), 0)
	testing.expect_value(t, encode_lossy_count(text, .UTF16LE), 3) // E9, E3, 81; U+FFFD itself is a character
	testing.expect_value(t, encode_lossy_count(text, .CP1252), 4) // and Windows-1252 has no U+FFFD
	got := encode_from_utf8(text, .UTF16LE, false, context.temp_allocator)
	want := []u8{'a', 0, 0xFD, 0xFF, 'b', 0, 0xE9, 0, 0xFD, 0xFF, 0xFD, 0xFF, 0xFD, 0xFF}
	testing.expectf(t, slice.equal(got, want), "%x, want %x", got, want)
}

// Without memory there is no text and no file: never a part of one.
@(test)
test_encoding_no_memory :: proc(t: ^testing.T) {
	refuse :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
		return nil, .Out_Of_Memory
	}
	none := mem.Allocator{refuse, nil}
	for enc in Encoding {
		d, ok := decode_to_utf8([]u8{'a', 0, 'b', 0}, enc, 0, none)
		testing.expectf(t, ok == (enc == .UTF8) && (ok || d.text == nil), "decode %v: %v, %d bytes", enc, ok, len(d.text))
		b, bok := encode_body_from_utf8([]u8{'a', 'b'}, enc, none)
		testing.expectf(t, !bok && b == nil, "encode %v: %v, %d bytes", enc, bok, len(b))
	}
	testing.expect(t, convert_line_endings([]u8{'a', '\n'}, .CRLF, none) == nil)
}

// The way through runs of ASCII gives what the way character by character gives, wherever the
// runs begin and end: random text, cut into every alignment, against a decoder that knows
// nothing of runs.
@(test)
test_decode_ascii_runs :: proc(t: ^testing.T) {
	slow :: proc(data: []u8, enc: Encoding) -> (out: [dynamic]u8) {
		out = make([dynamic]u8, context.temp_allocator)
		if enc == .CP1252 {
			for b in data {
				e, n := utf8.encode_rune(cp1252_to_rune(b))
				append(&out, ..e[:n])
			}
			return
		}
		for i := 0; i + 1 < len(data); i += 2 {
			u := u16(data[i]) | u16(data[i + 1]) << 8 if enc == .UTF16LE else u16(data[i]) << 8 | u16(data[i + 1])
			switch { // no surrogates in this test
			case u < 0x80:
				append(&out, u8(u))
			case u < 0x800:
				append(&out, u8(0xC0 | u >> 6), u8(0x80 | u & 0x3F))
			case:
				append(&out, u8(0xE0 | u >> 12), u8(0x80 | (u >> 6) & 0x3F), u8(0x80 | u & 0x3F))
			}
		}
		return
	}
	s := u64(88172645463325252)
	rnd :: proc(s: ^u64) -> u64 {
		s^ ~= s^ << 13
		s^ ~= s^ >> 7
		s^ ~= s^ << 17
		return s^
	}
	units := []u16{0x7F, 0x80, 0xFF, 0x100, 0x7FF, 0x800, 0x4100, 0x0041, 0xFF41, 0x8000, 0xD7FF, 0xE000, 0xFFFD, 0}
	for enc in ([]Encoding{.CP1252, .UTF16LE, .UTF16BE}) {
		for round in 0 ..< 3000 {
			data := make([dynamic]u8, context.temp_allocator)
			n := int(rnd(&s) % 60)
			for _ in 0 ..< n {
				u := u16(rnd(&s) % 0x80) if rnd(&s) % 6 != 0 else units[rnd(&s) % u64(len(units))]
				switch enc {
				case .UTF8:
				case .CP1252:
					append(&data, u8(u))
				case .UTF16LE:
					append(&data, u8(u), u8(u >> 8))
				case .UTF16BE:
					append(&data, u8(u >> 8), u8(u))
				}
			}
			d, ok := decode_to_utf8(data[:], enc, 0, context.temp_allocator)
			want := slow(data[:], enc)
			if !testing.expectf(t, ok && string(d.text) == string(want[:]), "%v %v: %v, want %v", enc, data[:], d.text, want[:]) {return}
			if round % 500 == 0 {free_all(context.temp_allocator)}
		}
	}
}

// 32 bytes at a time and one by one say the same, at every length and across every seam.
@(test)
test_eol_kinds :: proc(t: ^testing.T) {
	data := make([]u8, 40_000)
	defer delete(data)
	seed := u32(7)
	for mode in 0 ..< 4 {
		for &b, i in data {
			seed = seed * 1664525 + 1013904223
			r := (seed >> 16) % 7
			b = 'x'
			switch mode {
			case 0:
				b = '\n' // more than a lane of the count holds
			case 1:
				b = '\r' if i % 2 == 0 else '\n'
			case 2:
				b = '\r' if r < 2 else ('\n' if r < 4 else 'x')
			case 3:
				b = '\n' if r == 0 else 'x'
			}
		}
		for n in ([]int{0, 1, 2, 31, 32, 33, 34, 63, 64, 65, 200, 8159, 8160, 8161, 8193, 39_999}) {
			for from in ([]int{0, 1, 2, 5}) {
				if from + n > len(data) {continue}
				d := data[from:from + n]
				prev := data[from - 1] if from > 0 else 0
				lf, cl := 0, 0
				for b, i in d {
					if b != '\n' {continue}
					if (d[i - 1] if i > 0 else prev) == '\r' {cl += 1} else {lf += 1}
				}
				want: Eol_Kinds
				if lf > 0 {want += {.LF}}
				if cl > 0 {want += {.CRLF}}
				k, breaks := eol_kinds(prev, d)
				testing.expectf(t, k == want && breaks == lf + cl, "mode %d, %d bytes from %d: %v, %d (want %v, %d)", mode, n, from, k, breaks, want, lf + cl)
			}
		}
	}
}
