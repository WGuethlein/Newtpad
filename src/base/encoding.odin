// Layer: base — text encoding detection + decode to internal UTF-8.
// Pure (operates on byte slices); no platform, no COM. UTF-8 is Newtpad's
// internal representation; wide/UTF-16 is decoded at the seam.
package base

import "base:intrinsics"
import "core:simd"
import "core:unicode/utf8"

Encoding :: enum {
	UTF8,
	UTF16LE,
	UTF16BE,
	CP1252, // Windows-1252, the Windows "ANSI" codepage
}

encoding_name :: proc(e: Encoding) -> string {
	switch e {
	case .UTF8:
		return "UTF-8"
	case .UTF16LE:
		return "UTF-16 LE"
	case .UTF16BE:
		return "UTF-16 BE"
	case .CP1252:
		return "Windows-1252"
	}
	return "?"
}

// How many bytes to sniff when there is no BOM. Enough to be confident without
// touching more than the first page of a multi-GB file.
SNIFF :: 4096

// UTF-8 OR WINDOWS-1252, with no mark in the file to say it. Every high byte that was
// read is evidence, and there are two kinds:
//
//   bad    bytes that are no part of a valid UTF-8 sequence. In Windows-1252 text
//          nearly every accented letter is one.
//   good   valid sequences. One counts GOOD_TYPICAL when Windows-1252 text does not
//          have it: lead byte C2 or C3 (`Ã©`), E2 with 80, 82 or 84 (`â€™`), four
//          bytes, or right beside another valid sequence. Any other counts 1, because
//          real Windows-1252 text has it by chance: `ß“`, `É’`, `à »`.
//
// UTF-8 when nothing is bad, or when there is GOOD_FOR_BAD of good for each bad byte:
// two ordinary letters. A file that is UTF-8 but for a few bytes shows right, and the
// bytes stay as they are; read as Windows-1252, all of it was wrong on the screen.
//
// Measured on 47 real files in other encodings (Vim's tutor in 25 languages, Python's
// CJK test texts): none is taken for UTF-8, and 1 of their 13,564 lines would be if it
// were a file of its own.
GOOD_TYPICAL :: 4
GOOD_FOR_BAD :: 8

@(private = "file")
Utf8_Judge :: struct {
	good, bad: int,
	// Bytes of a sequence that the end of the file cut: no evidence, but not text.
	cut:       int,
	beside:    bool, // the byte before was the end of a valid sequence...
	light:     bool, // ...that counted 1
}

// Bytes of the UTF-8 sequence at `data[i]`: its length, or 0 when it is none. `short`:
// `data` ends inside it, and what is there is right.
@(private = "file")
utf8_seq :: proc(data: []u8, i: int) -> (size: int, short: bool) {
	c := data[i]
	lo, hi := u8(0x80), u8(0xBF)
	switch {
	case c >= 0xC2 && c <= 0xDF:
		size = 2
	case c >= 0xE0 && c <= 0xEF:
		size = 3
		if c == 0xE0 {lo = 0xA0} else if c == 0xED {hi = 0x9F} // overlong; surrogates
	case c >= 0xF0 && c <= 0xF4:
		size = 4
		if c == 0xF0 {lo = 0x90} else if c == 0xF4 {hi = 0x8F} // overlong; over U+10FFFF
	case:
		return 0, false
	}
	for k in 1 ..< size {
		if i + k >= len(data) {return size, true}
		if data[i + k] < lo || data[i + k] > hi {return 0, false}
		lo, hi = 0x80, 0xBF
	}
	return size, false
}

// Judge `data`, which goes on from the last call. Returns how much of it was judged: a
// sequence that the end of `data` cuts is left for the next call, unless `last`.
@(private = "file")
utf8_judge :: proc(j: ^Utf8_Judge, data: []u8, last: bool) -> (done: int) {
	i := 0
	for i < len(data) {
		if data[i] < 0x80 {
			i += 1
			j.beside = false
			continue
		}
		size, short := utf8_seq(data, i)
		if short {
			if last {
				j.cut = len(data) - i
				i = len(data)
			}
			return i
		}
		if size == 0 {
			j.bad += 1
			i += 1
			j.beside = false
			continue
		}
		typical := size == 4 || data[i] == 0xC2 || data[i] == 0xC3 || (data[i] == 0xE2 && (data[i + 1] == 0x80 || data[i + 1] == 0x82 || data[i + 1] == 0x84))
		if j.beside {
			if j.light {j.good += GOOD_TYPICAL - 1} // the one before is beside this one
			typical = true
		}
		j.good += GOOD_TYPICAL if typical else 1
		j.beside, j.light = true, !typical
		i += size
	}
	return i
}

@(private = "file")
judge_says_utf8 :: proc(j: Utf8_Judge) -> bool {
	// `caf\xE9` and nothing else: the last letter of a Windows-1252 file, much sooner
	// than the first byte of the only character of a UTF-8 file that was cut there.
	if j.good == 0 && j.bad == 0 {return j.cut != 1}
	return j.good >= GOOD_FOR_BAD * j.bad
}

// Sniff the encoding. Returns it plus the BOM length to skip.
//
// Without a BOM there are three candidates and all three matter in practice:
// UTF-8 (the common case), UTF-16 (programs that write it with the BOM turned
// off; PowerShell 5's `>` is not one of them, it writes FF FE), and
// Windows-1252 (anything produced by older Windows tools). Getting this wrong
// is not cosmetic — a CP1252 file read as UTF-8 renders as garbage and is
// written back as garbage on save, corrupting the user's file.
detect_encoding :: proc(data: []u8) -> (enc: Encoding, bom_len: int) {
	if len(data) >= 3 && data[0] == 0xEF && data[1] == 0xBB && data[2] == 0xBF {
		return .UTF8, 3
	}
	if len(data) >= 2 && data[0] == 0xFF && data[1] == 0xFE {
		return .UTF16LE, 2
	}
	if len(data) >= 2 && data[0] == 0xFE && data[1] == 0xFF {
		return .UTF16BE, 2
	}

	n := min(len(data), SNIFF)
	if n == 0 {
		return .UTF8, 0
	}
	head := data[:n]

	// BOM-less UTF-16: Latin text alternates a character byte with a NUL, so one
	// parity position is overwhelmingly NUL and the other almost never is. Plain
	// UTF-8 text has essentially no NULs at all.
	even_nul, odd_nul := 0, 0
	for b, i in head {
		if b == 0 {
			if i % 2 == 0 {even_nul += 1} else {odd_nul += 1}
		}
	}
	pairs := n / 2
	if pairs >= 8 {
		// >30% of one parity being NUL, and the other essentially clear.
		if odd_nul * 10 > pairs * 3 && even_nul * 20 < pairs {
			return .UTF16LE, 0 // "a\0b\0" — NULs in odd positions
		}
		if even_nul * 10 > pairs * 3 && odd_nul * 20 < pairs {
			return .UTF16BE, 0 // "\0a\0b" — NULs in even positions
		}
	}

	j: Utf8_Judge
	utf8_judge(&j, head, n == len(data))
	return .UTF8 if judge_says_utf8(j) else .CP1252, 0
}

// How far detect_encoding_src looks for UTF-8 vs Windows-1252.
//
// The first 4 KB are not enough: an Excel CSV export whose first accented name sits
// past row 60 opened as UTF-8 -- replacement glyphs, Copy and Cut refused, and a save
// that mixed two encodings. So:
//
//   - a memory source up to ENC_FULL_MAX is validated WHOLE (it is already in
//     private memory, and validating 16 MB is milliseconds);
//   - anything larger, or file-backed, is judged by ENC_SAMPLE bytes at the head,
//     the middle and the tail -- bounded, and it says so (`exact = false`).
ENC_SAMPLE :: 64 * 1024
ENC_FULL_MAX :: 16 * 1024 * 1024

// What the bytes of a file say about its text.
Detected :: struct {
	enc:     Encoding,
	bom_len: int,
	exact:   bool, // every byte was looked at
	bad:     int, // UTF-8: bytes that are not part of a character (when not `exact`: at least)
}

// detect_encoding over a whole Source, read only through src_read (so it works
// the same over memory or a file source).
detect_text :: proc(s: ^Source) -> (d: Detected) {
	head: [SNIFF]u8
	// Through the cache, not streamed: a file source's opener reads block 0 for
	// the first screen anyway, so this is one disk read rather than two.
	hn := src_read(s, 0, head[:])
	d.enc, d.bom_len = detect_encoding(head[:hn])
	// A BOM is the file's own word for it, and UTF-16 shows in the first 4 KB. UTF-8 or
	// Windows-1252 is a question for more of the file, whatever those 4 KB say.
	if d.enc == .UTF16LE || d.enc == .UTF16BE {
		d.exact = hn >= s.len
		return
	}
	j: Utf8_Judge
	j, d.exact = utf8_look(s, d.bom_len)
	if d.bom_len == 0 {d.enc = .UTF8 if judge_says_utf8(j) else .CP1252}
	if d.enc == .UTF8 {d.bad = j.bad + j.cut}
	return
}

// How many bytes from `from` on are not part of a UTF-8 character: for a file that is
// read as UTF-8 because the user says so.
utf8_bad_bytes :: proc(s: ^Source, from: int) -> (bad: int, exact: bool) {
	j: Utf8_Judge
	j, exact = utf8_look(s, from)
	return j.bad + j.cut, exact
}

@(private = "file")
utf8_look :: proc(s: ^Source, from: int) -> (j: Utf8_Judge, exact: bool) {
	buf: [ENC_SAMPLE]u8
	whole := (src_is_memory(s) && s.len <= ENC_FULL_MAX) || s.len <= from + ENC_SAMPLE
	if whole {
		// A window at a time, resuming at any sequence a window boundary cut.
		for off := from; off < s.len; {
			n := src_read(s, off, buf[:], stream = true)
			if n == 0 {break}
			done := utf8_judge(&j, buf[:n], off + n >= s.len)
			if done == 0 {break} // a read came back too short for one character
			off += done
		}
		return j, true
	}
	// Bounded: the head, the middle and the tail, each of the later two started past
	// any continuation bytes the sample boundary landed inside.
	end := from
	for at in ([3]int{from, s.len / 2 - ENC_SAMPLE / 2, s.len - ENC_SAMPLE}) {
		start := max(at, end) // never re-judge what the one before covered; never skip past it
		if start >= s.len {continue}
		n := src_read(s, start, buf[:], stream = true)
		k := 0
		if start > from {for k < min(n, 3) && buf[k] >= 0x80 && buf[k] <= 0xBF {k += 1}}
		j.beside = false
		utf8_judge(&j, buf[k:n], start + n >= s.len)
		end = start + n
	}
	return j, false
}

detect_encoding_src :: proc(s: ^Source) -> (enc: Encoding, bom_len: int, exact: bool) {
	d := detect_text(s)
	return d.enc, d.bom_len, d.exact
}

// Line ending style. Newtpad stores text with whatever the file had; this is
// what it reports and what a conversion targets.
Line_Ending :: enum {
	LF, // Unix
	CRLF, // Windows
	Mixed, // both present — worth telling the user, since tools disagree about it
}

line_ending_name :: proc(e: Line_Ending) -> string {
	switch e {
	case .LF:
		return "LF"
	case .CRLF:
		return "CRLF"
	case .Mixed:
		return "Mixed"
	}
	return "?"
}

// Sniff line endings from the head of the buffer. Bounded, like encoding
// detection: a multi-GB file must not be scanned to report a status-bar field.
detect_line_ending :: proc(data: []u8) -> Line_Ending {
	n := min(len(data), SNIFF)
	crlf, lf := 0, 0
	for i in 0 ..< n {
		if data[i] != '\n' {continue}
		if i > 0 && data[i - 1] == '\r' {crlf += 1} else {lf += 1}
	}
	if crlf > 0 && lf > 0 {return .Mixed}
	if crlf > 0 {return .CRLF}
	return .LF // no newlines at all: LF is the harmless default
}

// The line breaks of `data`, and which kinds they are. `prev` is the byte before it. For the
// worker that counts the lines of a file, so it looks at 32 bytes at once: with the kinds,
// it is faster than the plain count of the lines was without them.
Eol_Kinds :: bit_set[Line_Ending; u8]

eol_kinds :: proc(prev: u8, data: []u8) -> (kinds: Eol_Kinds, breaks: int) {
	if len(data) == 0 {return}
	crlf := int(prev == '\r' && data[0] == '\n')
	breaks = int(data[0] == '\n')
	i := 1
	N :: 32
	V :: #simd[N]u8
	lf, cr: V = '\n', '\r'
	#no_bounds_check for i + N <= len(data) {
		// A lane counts one per round, so 255 rounds at most fit in it.
		n, m: V
		for _ in 0 ..< min(255, (len(data) - i) / N) {
			is_lf := simd.lanes_eq(intrinsics.unaligned_load((^V)(&data[i])), lf)
			n = simd.sub(n, is_lf)
			m = simd.sub(m, simd.bit_and(is_lf, simd.lanes_eq(intrinsics.unaligned_load((^V)(&data[i - 1])), cr)))
			i += N
		}
		for v in simd.to_array(n) {breaks += int(v)}
		for v in simd.to_array(m) {crlf += int(v)}
	}
	for ; i < len(data); i += 1 {
		if data[i] != '\n' {continue}
		breaks += 1
		crlf += int(data[i - 1] == '\r')
	}
	if crlf > 0 {kinds += {.CRLF}}
	if breaks > crlf {kinds += {.LF}}
	return
}

// Rewrite line endings. Returns a fresh buffer.
//
// CRLF and LF are converted; a LONE CR is left exactly as it is. It used to
// become a line break, which is wrong twice over. Newtpad's own line model
// counts only '\n' (see detect_line_ending, and every line index in the
// program layer), so a bare CR is not a break here to begin with -- rewriting
// it invents a row that did not exist. And it is real data: a CR inside a CSV
// field, or terminal output with a progress bar redrawn by carriage return,
// pasted into an LF document. Paste is the common way text enters a buffer
// (commands.odin) and it is not allowed to alter the bytes it was handed
// beyond the ending normalization it was asked for.
//
// nil when there is no memory for it (and for an empty text).
convert_line_endings :: proc(data: []u8, to: Line_Ending, allocator := context.allocator) -> []u8 {
	count := Eol_Pass{to = to}
	eol_pass(&count, data, nil)
	eol_pass_end(&count, nil)
	out := make([]u8, count.out, allocator)
	if len(out) != count.out {return nil}
	write := Eol_Pass{to = to}
	eol_pass(&write, data, out)
	eol_pass_end(&write, out)
	return out
}

// One conversion of a text that is read in windows: eol_pass for each window, then
// eol_pass_end. With no `dst` it only counts. The rule itself is above.
Eol_Pass :: struct {
	to:       Line_Ending, // .CRLF, or anything else for LF
	n, out:   int, // bytes read, and written or counted
	crlf, lf: int, // the line breaks met
	// Places in the text read, ascending. Each becomes its place in the text
	// written. One between a CR and its LF goes before the break.
	at:       []int,
	done:     int, // how many of them have
	cr:       bool, // the last byte was a CR, and what it is depends on the next one
}

@(private = "file")
eol_put :: #force_inline proc(p: ^Eol_Pass, dst: []u8, b: u8) {
	if dst != nil {dst[p.out] = b}
	p.out += 1
}

eol_pass :: proc(p: ^Eol_Pass, src: []u8, dst: []u8) {
	for b in src {
		if p.cr && b != '\n' {
			eol_put(p, dst, '\r')
			p.cr = false
		}
		for p.done < len(p.at) && p.at[p.done] <= p.n {
			p.at[p.done] = p.out
			p.done += 1
		}
		p.n += 1
		switch b {
		case '\r':
			p.cr = true
		case '\n':
			if p.cr {p.crlf += 1} else {p.lf += 1}
			p.cr = false
			if p.to == .CRLF {eol_put(p, dst, '\r')}
			eol_put(p, dst, '\n')
		case:
			eol_put(p, dst, b)
		}
	}
}

eol_pass_end :: proc(p: ^Eol_Pass, dst: []u8) {
	if p.cr {eol_put(p, dst, '\r')}
	p.cr = false
	for ; p.done < len(p.at); p.done += 1 {p.at[p.done] = p.out}
}

// Windows-1252 differs from Latin-1 only in 0x80..0x9F, where Latin-1 has unused
// control codes. Everything else maps to the same codepoint as its byte value.
@(private = "file")
CP1252_HIGH := [32]rune {
	0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
	0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
	0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
	0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
}

cp1252_to_rune :: proc(b: u8) -> rune {
	if b < 0x80 {return rune(b)}
	if b < 0xA0 {return CP1252_HIGH[b - 0x80]}
	return rune(b) // 0xA0..0xFF match Latin-1 / Unicode
}

// Reverse of cp1252_to_rune. ok=false when the character has no representation
// in the codepage, so the caller can warn instead of silently writing '?'.
rune_to_cp1252 :: proc(r: rune) -> (u8, bool) {
	if r < 0x80 {return u8(r), true}
	if r >= 0xA0 && r <= 0xFF {return u8(r), true}
	for h, i in CP1252_HIGH {
		if h == r {return u8(0x80 + i), true}
	}
	return '?', false
}

// THE INTERNAL TEXT CAN HOLD BYTES THAT ARE NO TEXT, so that a damaged file is not
// damaged further by opening and saving it:
//
//   - A byte that is not part of a valid UTF-8 sequence stays the byte it is.
//   - An unpaired surrogate of a UTF-16 file has no UTF-8 form. It is kept as the three
//     bytes the encoding scheme would give it (ED A0 80 to ED BF BF, "WTF-8"), which
//     valid UTF-8 never contains, and becomes the same unit again on a save as UTF-16.
//
// Every reader of the text takes both for damaged characters.

// One character in `enc` (UTF-16 or Windows-1252): its bytes, and whether they stand for
// something `enc` cannot say -- '?' or U+FFFD then.
@(private = "file")
encode_unit :: proc(u: Char, enc: Encoding) -> (b: [4]u8, n: int, lost: bool) {
	if enc == .CP1252 {
		c, ok := rune_to_cp1252(u.r)
		if u.bad {c, ok = '?', false}
		b[0] = c
		return b, 1, !ok
	}
	put :: proc(b: ^[4]u8, at: int, v: u16, le: bool) {
		b[at], b[at + 1] = u8(v), u8(v >> 8)
		if !le {b[at], b[at + 1] = b[at + 1], b[at]}
	}
	le := enc == .UTF16LE
	if u.r <= 0xFFFF {
		put(&b, 0, u.unit if u.surrogate else u16(u.r), le)
		return b, 2, u.bad && !u.surrogate
	}
	v := u32(u.r) - 0x10000
	put(&b, 0, u16(0xD800 + (v >> 10)), le)
	put(&b, 2, u16(0xDC00 + (v & 0x3FF)), le)
	return b, 4, false
}

// How many characters of `data` a save as `enc` would lose. UTF-8 loses nothing: it is
// written as it is, damaged bytes included. UTF-16 has every character, and a stray byte
// is none. Windows-1252 has one character for each byte.
encode_lossy_count :: proc(data: []u8, enc: Encoding) -> int {
	if enc == .UTF8 {return 0}
	n := 0
	for i := 0; i < len(data); {
		u := char_at(data[i:])
		if _, _, lost := encode_unit(u, enc); lost {n += 1}
		i += u.size
	}
	return n
}

// A file's bytes as the internal text.
Decoded :: struct {
	text:       []u8,
	allocated:  bool, // the caller owns `text`; else it is a part of the file's bytes
	surrogates: int, // UTF-16: units that are half a pair, kept in `text` (see above)
	// UTF-16: the file has an odd number of bytes. The last one is half a unit, so it is
	// not in `text`: the caller keeps it for the next save.
	odd:        bool,
	odd_byte:   u8,
}

// Decode to UTF-8. UTF-8 input is the same bytes (BOM stripped), no copy. The others
// are transcoded into a new buffer; multi-GB files are expected to be UTF-8.
//
// Not ok means no memory: there is no text, and the caller must not open an empty one.
decode_to_utf8 :: proc(data: []u8, enc: Encoding, bom_len: int, allocator := context.allocator) -> (d: Decoded, ok: bool) #optional_ok {
	body := data[bom_len:]
	if enc == .UTF8 {return {text = body}, true}
	next :: proc(body: []u8, i: int, enc: Encoding) -> (r: rune, size: int) {
		if enc == .CP1252 {return cp1252_to_rune(body[i]), 1}
		unit :: proc(body: []u8, i: int, enc: Encoding) -> u32 {
			return u32(body[i]) | u32(body[i + 1]) << 8 if enc == .UTF16LE else u32(body[i]) << 8 | u32(body[i + 1])
		}
		a := unit(body, i, enc)
		if a >= 0xD800 && a <= 0xDBFF && i + 3 < len(body) {
			if b := unit(body, i + 2, enc); b >= 0xDC00 && b <= 0xDFFF {return rune(0x10000 + ((a - 0xD800) << 10) + (b - 0xDC00)), 4}
		}
		return rune(a), 2
	}
	whole := len(body)
	if enc != .CP1252 && whole % 2 == 1 {
		whole -= 1
		d.odd, d.odd_byte = true, body[whole]
	}
	// Most of a log is ASCII, and that goes eight bytes at a time: 4 units or 8 characters.
	// `ascii` has the bits that are none of ASCII's.
	ascii: u64
	switch enc {
	case .UTF8, .CP1252:
		ascii = 0x8080_8080_8080_8080
	case .UTF16LE:
		ascii = 0xFF80_FF80_FF80_FF80
	case .UTF16BE:
		ascii = 0x80FF_80FF_80FF_80FF // as a little-endian load has them
	}
	eight :: #force_inline proc(body: []u8, i: int) -> u64 #no_bounds_check {return intrinsics.unaligned_load((^u64)(&body[i]))}
	// Twice, so that the size is known before the memory is asked for: an append that
	// ran out half-way would open a part of the file.
	total := 0
	for i := 0; i < whole; {
		if i + 8 <= whole && eight(body, i) & ascii == 0 {
			total += 8 if enc == .CP1252 else 4
			i += 8
			continue
		}
		r, size := next(body, i, enc)
		switch {
		case r < 0x80:
			total += 1
		case r < 0x800:
			total += 2
		case r < 0x10000:
			total += 3
		case:
			total += 4
		}
		i += size
	}
	d.text = make([]u8, total, allocator)
	if len(d.text) != total {return {}, false}
	d.allocated = true
	n := 0
	for i := 0; i < whole; {
		if i + 8 <= whole {
			if w := eight(body, i); w & ascii == 0 {
				if enc == .CP1252 {
					intrinsics.unaligned_store((^u64)(&d.text[n]), w)
					n += 8
				} else {
					if enc == .UTF16BE {w >>= 8}
					// Four characters, each in the low byte of its unit.
					w = (w | w >> 8) & 0x0000_FFFF_0000_FFFF
					w |= w >> 16
					intrinsics.unaligned_store((^u32)(&d.text[n]), u32(w))
					n += 4
				}
				i += 8
				continue
			}
		}
		r, size := next(body, i, enc)
		i += size
		if r < 0x80 {
			d.text[n] = u8(r)
			n += 1
			continue
		}
		if r >= 0xD800 && r <= 0xDFFF {
			d.text[n], d.text[n + 1], d.text[n + 2] = 0xED, u8(0x80 | (r >> 6) & 0x3F), u8(0x80 | r & 0x3F)
			n += 3
			d.surrogates += 1
			continue
		}
		b, k := utf8.encode_rune(r)
		copy(d.text[n:], b[:k])
		n += k
	}
	return d, true
}

// The byte length of `buf` up to the last COMPLETE rune, so a streaming caller
// never splits a multi-byte character across chunks. Returns len(buf) when the
// final byte ends a whole rune (e.g. at EOF). Never 0 for a non-empty buffer that
// starts on a rune boundary.
utf8_complete_len :: proc(buf: []u8) -> int {
	n := len(buf)
	if n == 0 {return 0}
	i := n - 1
	for i > 0 && (buf[i] & 0xC0) == 0x80 {i -= 1} // back over continuation bytes
	size := 1
	switch {
	case buf[i] < 0x80:
		size = 1
	case buf[i] < 0xE0:
		size = 2
	case buf[i] < 0xF0:
		size = 3
	case:
		size = 4
	}
	return n if i + size <= n else i
}

// The BOM for `enc` when add_bom, for every encoding that has one, written into
// `dst`; returns the byte count. Used to emit the BOM once before a streamed body.
// A BOM-less UTF-16 file stays BOM-less: that keeps the user's bytes. Where the
// next open would read it as something else, doc_save_err sets add_bom first
// (utf16_needs_bom).
encoding_bom :: proc(dst: []u8, enc: Encoding, add_bom: bool) -> int {
	switch enc {
	case .UTF8:
		if add_bom {dst[0], dst[1], dst[2] = 0xEF, 0xBB, 0xBF;return 3}
	case .UTF16LE:
		if add_bom {dst[0], dst[1] = 0xFF, 0xFE;return 2}
	case .UTF16BE:
		if add_bom {dst[0], dst[1] = 0xFE, 0xFF;return 2}
	case .CP1252:
	}
	return 0
}

// How much of the start of the UTF-8 text utf16_needs_bom encodes: enough that
// the encoded bytes fill detect_encoding's SNIFF window even when every
// character is 3 bytes of UTF-8 and 2 of UTF-16.
UTF16_BOM_PROBE :: 2 * SNIFF

// Would a BOM-less UTF-16 file whose text starts with `head` reopen as `enc`?
// `head` is the start of the UTF-8 text, whole runes, at least UTF16_BOM_PROBE
// bytes when the text has that many. True when the open's own detection,
// given those encoded bytes, would answer anything else: a short file (under
// 8 byte pairs), one whose start is Cyrillic, Greek or CJK (too few NULs), one
// that starts with U+FEFF (read as a BOM and dropped), or an empty one (which
// opens as UTF-8). Such a file is saved with a BOM; one detection reads right
// keeps its bytes.
utf16_needs_bom :: proc(head: []u8, enc: Encoding) -> bool {
	if enc != .UTF16LE && enc != .UTF16BE {return false}
	buf: [2 * UTF16_BOM_PROBE]u8 // of its own: a save must not need memory for this
	got, bom := detect_encoding(encode_into(buf[:], head[:min(len(head), UTF16_BOM_PROBE)], enc))
	return got != enc || bom != 0
}

// Encode the internal text `data` to `enc` with NO BOM -- for streaming a large file
// chunk by chunk, the BOM written once up front by encoding_bom. `data` must end on a
// rune boundary (see utf8_complete_len). Freshly allocated; caller owns it.
//
// Not ok means no memory. A caller that writes a file must stop then, never write less.
encode_body_from_utf8 :: proc(data: []u8, enc: Encoding, allocator := context.allocator) -> (body: []u8, ok: bool) #optional_ok {
	return encode_from_utf8(data, enc, false, allocator)
}

// Encode the internal text `data` to `enc` as whole-file bytes, the BOM prepended only
// if add_bom (UTF-8 and UTF-16 alike; CP1252 has none). Always a freshly-allocated
// buffer the caller owns. Not ok means no memory.
encode_from_utf8 :: proc(data: []u8, enc: Encoding, add_bom: bool, allocator := context.allocator) -> (file: []u8, ok: bool) #optional_ok {
	bom: [3]u8
	head := encoding_bom(bom[:], enc, add_bom)
	total := head
	if enc == .UTF8 {
		total += len(data)
	} else {
		for i := 0; i < len(data); {
			u := char_at(data[i:])
			_, n, _ := encode_unit(u, enc)
			total += n
			i += u.size
		}
	}
	file = make([]u8, total, allocator)
	if len(file) != total {return nil, false}
	copy(file, bom[:head])
	encode_into(file[head:], data, enc)
	return file, true
}

// The same into `dst`, which has room for it (2 bytes for each byte of `data` always
// do). Returns the part written. For a caller that must not need memory.
encode_into :: proc(dst, data: []u8, enc: Encoding) -> []u8 {
	if enc == .UTF8 {return dst[:copy(dst, data)]}
	at := 0
	for i := 0; i < len(data); {
		u := char_at(data[i:])
		b, n, _ := encode_unit(u, enc)
		copy(dst[at:], b[:n])
		at += n
		i += u.size
	}
	return dst[:at]
}
