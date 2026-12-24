#+build-project-name !product
package base

import "core:testing"

// A file-backed-shaped source with TINY blocks, so a few bytes of text cross
// several of them. It walks blocks exactly as the platform's File_Source does
// (block = off / B, take = min(B - within, remaining)) and records what it was
// asked for, so a test can see the piece tree's calls rather than just bytes.
@(private = "file")
Fake_Src :: struct {
	bytes:   []u8,
	block:   int,
	limit:   int, // bytes at or past this offset are refused (a short read); max(int) = none
	// A refused WINDOW [refuse_lo, refuse_hi); equal values = none. A read that
	// runs into it stops at refuse_lo; a read that starts inside it gets 0. A read
	// that starts past it is clean, as a file source's refusal is per block.
	refuse_lo, refuse_hi: int,
	calls:   int, // src_read -> backend calls
	blocks:  [dynamic]int, // every block touched, in order
	streams: int, // calls made with stream = true
}

@(private = "file")
fake_read :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int {
	f := (^Fake_Src)(impl)
	f.calls += 1
	if stream {f.streams += 1}
	done := 0
	for done < len(dst) {
		at := off + done
		if at >= f.limit {break}
		if at >= f.refuse_lo && at < f.refuse_hi {break}
		blk := at / f.block
		within := at % f.block
		take := min(f.block - within, len(dst) - done, f.limit - at)
		if at < f.refuse_lo && f.refuse_hi > f.refuse_lo {take = min(take, f.refuse_lo - at)}
		append(&f.blocks, blk)
		copy(dst[done:][:take], f.bytes[blk * f.block + within:][:take])
		done += take
	}
	return done
}

@(private = "file")
fake_source :: proc(f: ^Fake_Src) -> Source {
	return Source{impl = f, read = fake_read, len = len(f.bytes)}
}

// A read that spans three blocks and two original pieces: one src_read per
// piece, each at the piece's own offset, and the bytes in document order.
@(test)
test_src_cross_block_two_pieces :: proc(t: ^testing.T) {
	text := "abcdefghijklmnop" // 16 bytes = four 4-byte blocks
	f := Fake_Src{bytes = transmute([]u8)text, block = 4, limit = max(int)}
	defer delete(f.blocks)
	pt := pt_init_src(fake_source(&f))
	defer pt_destroy(&pt)
	pt_delete(&pt, 5, 2) // "abcde" ++ "hijklmnop": two original pieces
	testing.expect_value(t, str_of(&pt), "abcdehijklmnop")

	f.calls = 0
	clear(&f.blocks)
	dst: [9]u8
	// "bcde" is original 1..4 (blocks 0,1); "hijkl" is original 7..11 (blocks 1,2).
	n := pt_read(&pt, 1, dst[:])
	testing.expect_value(t, n, 9)
	testing.expect_value(t, string(dst[:]), "bcdehijkl")
	testing.expect_value(t, f.calls, 2) // one per piece
	testing.expect_value(t, len(f.blocks), 4) // 0,1 then 1,2
	seen := map[int]bool{}
	defer delete(seen)
	for b in f.blocks {seen[b] = true}
	testing.expect_value(t, len(seen), 3) // three distinct blocks
	testing.expect(t, !pt.fault, "a complete read must not raise fault")
}

// A backend that refuses mid-piece: the rest of the range comes back as zeros,
// the count is still the full count (pt_read's contract), and fault is raised.
@(test)
test_src_short_read_raises_fault :: proc(t: ^testing.T) {
	text := "abcdefghijklmnop"
	f := Fake_Src{bytes = transmute([]u8)text, block = 4, limit = 10}
	defer delete(f.blocks)
	pt := pt_init_src(fake_source(&f))
	defer pt_destroy(&pt)
	pt_insert(&pt, 2, transmute([]u8)string("XY")) // an add piece before the refusal
	dst: [18]u8
	for i in 0 ..< len(dst) {dst[i] = '?'}
	n := pt_read(&pt, 0, dst[:])
	testing.expect_value(t, n, 18)
	testing.expect_value(t, string(dst[:12]), "abXYcdefghij") // original 0..9 + the add piece
	for i in 12 ..< 18 {testing.expect_value(t, dst[i], 0)}
	testing.expect(t, pt_faulted(&pt), "a short read must raise fault")
	testing.expect(t, pt_take_fault(&pt), "...and pt_take_fault takes it")
	testing.expect(t, !pt_faulted(&pt), "...once")

	// A read wholly below the refusal is clean.
	small: [4]u8
	pt_read(&pt, 0, small[:])
	testing.expect(t, !pt.fault, "a read below the refusal must not fault")
}

// A view over a file-backed-shaped source keeps reading the buffer as it was
// across edits, and issues stream reads; the table itself issues cached ones.
@(test)
test_src_view_survives_edits :: proc(t: ^testing.T) {
	text := "0123456789abcdefghijklmnopqrstuv" // 32 bytes, eight blocks
	f := Fake_Src{bytes = transmute([]u8)text, block = 4, limit = max(int)}
	defer delete(f.blocks)
	pt := pt_init_src(fake_source(&f))
	defer pt_destroy(&pt)
	pt_insert(&pt, 10, transmute([]u8)string("<>"))
	before := str_of(&pt)

	v := pt_view(&pt)
	defer pt_view_destroy(&v)
	testing.expect(t, v.stream && !pt.stream, "a view streams; the table does not")
	for i in 0 ..< 3000 {pt_insert(&pt, pt_len(&pt), transmute([]u8)string("tail-"))}
	pt_delete(&pt, 0, 20)
	pt_insert(&pt, 3, transmute([]u8)string("!!"))

	f.streams = 0
	f.calls = 0
	got := make([]u8, v.length)
	defer delete(got)
	testing.expect_value(t, pt_read(&v, 0, got), len(before))
	testing.expect_value(t, string(got), before)
	testing.expect(t, f.calls > 0 && f.streams == f.calls, "every view read was a stream read")

	f.streams = 0
	head: [4]u8
	pt_read(&pt, 0, head[:])
	testing.expect_value(t, f.streams, 0)
	// pt_read_ex overrides the table's mode.
	pt_read_ex(&pt, 0, head[:], true)
	testing.expect_value(t, f.streams, 1)
}

// The memory backend: bounds.
@(test)
test_src_memory :: proc(t: ^testing.T) {
	b := transmute([]u8)string("hello")
	s := src_from_bytes(b)
	testing.expect(t, src_is_memory(&s), "a slice source is memory")
	dst: [8]u8
	testing.expect_value(t, src_read(&s, 3, dst[:]), 2)
	testing.expect_value(t, string(dst[:2]), "lo")
	testing.expect_value(t, src_read(&s, 5, dst[:]), 0)
	testing.expect_value(t, src_read(&s, -1, dst[:]), 0)
}

@(private = "file")
str_of :: proc(pt: ^Piece_Table) -> string {
	return string(pt_collect(pt, context.temp_allocator))
}

// stride_hash: one changed bit anywhere changes the hash; the result does not
// depend on where the bytes sit in memory; length is part of it.
@(test)
stride_hash_detects_every_bit :: proc(t: ^testing.T) {
	buf := make([]u8, 257 + 1)
	defer delete(buf)
	for i in 0 ..< len(buf) {buf[i] = u8(i * 131 + 7)}
	b := buf[1:] // deliberately unaligned
	base_h := stride_hash(b)
	same := 0
	for i in 0 ..< len(b) {
		for bit in 0 ..< 8 {
			b[i] ~= u8(1) << uint(bit)
			if stride_hash(b) == base_h {same += 1}
			b[i] ~= u8(1) << uint(bit)
		}
	}
	testing.expect_value(t, same, 0)
	testing.expect_value(t, stride_hash(b), base_h)
	cp := make([]u8, len(b))
	defer delete(cp)
	copy(cp, b)
	testing.expect_value(t, stride_hash(cp), base_h)
	// Length: a prefix, and the same bytes plus a zero.
	testing.expect(t, stride_hash(b[:len(b) - 1]) != base_h, "a prefix hashes differently")
	z := [3]u8{'a', 'b', 0}
	testing.expect(t, stride_hash(z[:2]) != stride_hash(z[:3]), "\"ab\" and \"ab\\x00\" differ")
	testing.expect(t, stride_hash(nil) != stride_hash(z[2:3]), "empty and one zero byte differ")
	// Every tail length 0..40 hashes to something distinct from its neighbors.
	for n in 1 ..= 40 {
		testing.expect(t, stride_hash(b[:n]) != stride_hash(b[:n - 1]), "neighboring lengths differ")
	}
}

// Published in order only, read only below the published count.
@(test)
stride_hashes_publish_in_order :: proc(t: ^testing.T) {
	s := stride_hashes_make(2 * SRC_BLOCK + 1)
	defer stride_hashes_free(&s)
	testing.expect_value(t, len(s.h), 3)
	testing.expect_value(t, stride_count(0), 0)
	testing.expect_value(t, stride_count(SRC_BLOCK), 1)
	_, ok := stride_hash_get(&s, 0)
	testing.expect(t, !ok, "nothing published yet")
	testing.expect(t, !stride_hash_publish(&s, 1, 11), "out of order is refused")
	testing.expect(t, stride_hash_publish(&s, 0, 10), "k = 0 first")
	testing.expect(t, !stride_hash_publish(&s, 0, 99), "a republished entry is refused")
	v, ok2 := stride_hash_get(&s, 0)
	testing.expect(t, ok2 && v == 10, "entry 0 is the first value")
	testing.expect(t, stride_hash_publish(&s, 1, 11) && stride_hash_publish(&s, 2, 12), "then 1 and 2")
	testing.expect(t, !stride_hash_publish(&s, 3, 13), "past the end is refused")
	testing.expect_value(t, stride_hash_published(&s), 3)
	testing.expect_value(t, stride_hash_published(nil), 0)
}

// A second scanner's offer: compared below the count, published at it, unknown
// past it.
@(test)
stride_hashes_offer :: proc(t: ^testing.T) {
	s := stride_hashes_make(3 * SRC_BLOCK)
	defer stride_hashes_free(&s)
	testing.expect(t, stride_hash_offer(&s, 2, 99), "past the next one: unknown, agrees")
	testing.expect_value(t, stride_hash_published(&s), 0)
	testing.expect(t, stride_hash_offer(&s, 0, 10), "the next one: published")
	testing.expect_value(t, stride_hash_published(&s), 1)
	testing.expect(t, stride_hash_offer(&s, 0, 10), "the same value again agrees")
	testing.expect(t, !stride_hash_offer(&s, 0, 11), "a different value disagrees")
	testing.expect(t, !stride_hash_publish(&s, 0, 11), "and publish still refuses to rewrite it")
	v, _ := stride_hash_get(&s, 0)
	testing.expect_value(t, v, u64(10))
	testing.expect(t, stride_hash_offer(&s, 7, 1), "out of range: agrees, changes nothing")
}

// --- line scanners over a refused read (crash/start-up spec) ---
//
// A refused range reads back as zeros with pt.fault raised. Zeros hold no '\n'
// and are not blank, so a scanner that ignores the flag walks past them and
// answers with a confident wrong position. Each case below fails on such a
// scanner: the value it would return differs from the floor, and its flag says
// exact. The buffer is SCAN_BUF (4096) bytes per read, so the cases name the
// chunk the refusal lands in.

@(private = "file")
scan_text :: proc(n: int, fill: u8, at: []int = nil, put: u8 = '\n') -> []u8 {
	b := make([]u8, n)
	for i in 0 ..< n {b[i] = fill}
	for i in at {b[i] = put}
	return b
}

@(private = "file")
refusing_pt :: proc(f: ^Fake_Src, text: []u8, lo, hi: int) -> Piece_Table {
	f^ = Fake_Src{bytes = text, block = 512, limit = max(int), refuse_lo = lo, refuse_hi = hi}
	return pt_init_src(fake_source(f))
}

@(private = "file")
expect_pair :: proc(t: ^testing.T, what: string, got: int, got_b: bool, want: int, want_b: bool, loc := #caller_location) {
	testing.expectf(t, got == want && got_b == want_b, "%s: expected (%d, %v), got (%d, %v)", what, want, want_b, got, got_b, loc = loc)
}

// "a\n" + b's, refused [1000, 2000). The true line start is 2; today the scan
// walks over the zeros to it and calls that exact.
@(test)
scan_line_start_cap_refused :: proc(t: ^testing.T) {
	text := scan_text(5002, 'b', {1})
	text[0] = 'a'
	defer delete(text)
	f: Fake_Src
	pt := refusing_pt(&f, text, 1000, 2000)
	defer {pt_destroy(&pt); delete(f.blocks)}

	// The first chunk [404, 4500) runs into the refusal: nothing below 4500 is
	// known, so the floor is the chunk's high end, the caret's own offset.
	s, ex := pt_line_start_cap(&pt, 4500, 8192)
	expect_pair(t, "refused in the first chunk", s, ex, 4500, false)
	testing.expect(t, pt_faulted(&pt), "pt_faulted still true: the scanner peeks, the frame's recovery takes")

	// A longer line: the first chunk [3904, 8000) is clean and holds no newline;
	// the second runs into the refusal. The floor is 3904, not 2, not 0.
	text2 := scan_text(10002, 'b', {1})
	defer delete(text2)
	f2: Fake_Src
	pt2 := refusing_pt(&f2, text2, 1000, 2000)
	defer {pt_destroy(&pt2); delete(f2.blocks)}
	s, ex = pt_line_start_cap(&pt2, 8000, 1 << 20)
	expect_pair(t, "refused in the second chunk", s, ex, 3904, false)
	testing.expect(t, pt_faulted(&pt2), "pt_faulted still true")

	// The refusal covers offset 0: today the zeros reach the buffer start, which
	// is a real line start, so today says (0, true).
	f3: Fake_Src
	pt3 := refusing_pt(&f3, text2, 0, 2000)
	defer {pt_destroy(&pt3); delete(f3.blocks)}
	s, ex = pt_line_start_cap(&pt3, 8000, 1 << 20)
	expect_pair(t, "refused at offset 0", s, ex, 3904, false)

	// Uncapped forms: the same floor, never 0.
	f4: Fake_Src
	pt4 := refusing_pt(&f4, text2, 1000, 2000)
	defer {pt_destroy(&pt4); delete(f4.blocks)}
	s, ex = pt_line_start_ex(&pt4, 8000)
	expect_pair(t, "pt_line_start_ex", s, ex, 3904, false)
	testing.expect_value(t, pt_line_start(&pt4, 8000), 3904)
	s, ex = pt_prev_line_start_ex(&pt4, 8000)
	testing.expect(t, !ex, "pt_prev_line_start_ex: unknown")
	testing.expect(t, s != 0, "pt_prev_line_start never answers 0 from zeros")
}

// "abc\n" + 6000 blanks + "\n\n": the content row ends at 4. Refused
// [1000, 1100): the first backward chunk is clean blanks, the second meets the
// zeros, which are not blank -- today that is "content" and an exact wrong end.
@(test)
scan_content_end_cap_refused :: proc(t: ^testing.T) {
	text := scan_text(6006, ' ', {3, 6004, 6005})
	copy(text, "abc")
	defer delete(text)
	f: Fake_Src
	pt := refusing_pt(&f, text, 1000, 1100)
	defer {pt_destroy(&pt); delete(f.blocks)}
	e, ex := pt_content_end_cap(&pt, 1 << 20)
	expect_pair(t, "pt_content_end_cap", e, ex, 6006, false)
	testing.expect(t, pt_faulted(&pt), "pt_faulted still true")
}

// A newline far ahead, the refusal between: the end is the low end of the chunk
// that met the refusal, flagged, never the newline past the zeros.
@(test)
scan_line_end_cap_refused :: proc(t: ^testing.T) {
	text := scan_text(10000, 'x', {3000})
	defer delete(text)
	f: Fake_Src
	pt := refusing_pt(&f, text, 1000, 2000)
	defer {pt_destroy(&pt); delete(f.blocks)}
	e, ex := pt_line_end_cap_ex(&pt, 0, 8192)
	expect_pair(t, "refused in the first chunk", e, ex, 0, false)
	testing.expect(t, pt_faulted(&pt), "pt_faulted still true")

	text2 := scan_text(10000, 'x', {6000})
	defer delete(text2)
	f2: Fake_Src
	pt2 := refusing_pt(&f2, text2, 5000, 5500)
	defer {pt_destroy(&pt2); delete(f2.blocks)}
	e, ex = pt_line_end_cap_ex(&pt2, 0, 8192)
	expect_pair(t, "refused in the second chunk", e, ex, 4096, false)
	testing.expect_value(t, pt_line_end_cap(&pt2, 0, 8192), 4096)
	e, ex = pt_line_end_ex(&pt2, 0)
	expect_pair(t, "pt_line_end_ex", e, ex, 4096, false)
	testing.expect_value(t, pt_line_end(&pt2, 0), 4096)
	e, ex = pt_next_line_start_ex(&pt2, 0)
	testing.expect(t, !ex, "pt_next_line_start_ex: unknown")
	testing.expect(t, e != 6001, "pt_next_line_start never answers from past the zeros")

	// No refusal: a cap hit is not a line end, the buffer end and a newline are.
	f3: Fake_Src
	pt3 := refusing_pt(&f3, text2, 0, 0)
	defer {pt_destroy(&pt3); delete(f3.blocks)}
	e, ex = pt_line_end_cap_ex(&pt3, 0, 8192)
	expect_pair(t, "clean, newline found", e, ex, 6000, true)
	e, ex = pt_line_end_cap_ex(&pt3, 0, 100)
	expect_pair(t, "clean, cap hit", e, ex, 100, false)
	e, ex = pt_line_end_cap_ex(&pt3, 6001, 1 << 20)
	expect_pair(t, "clean, buffer end", e, ex, 10000, true)
}

// A refused tail of a 1 MB line: the uncapped scan stops after the chunk that
// met it, two backend calls, not a walk to the end on the input thread.
@(test)
scan_line_end_refused_tail_is_bounded :: proc(t: ^testing.T) {
	text := scan_text(1 << 20, 'x')
	defer delete(text)
	f: Fake_Src
	pt := refusing_pt(&f, text, 5000, 1 << 20)
	defer {pt_destroy(&pt); delete(f.blocks)}
	e, ex := pt_line_end_ex(&pt, 0)
	expect_pair(t, "refused tail", e, ex, 4096, false)
	testing.expectf(t, f.calls == 2, "a refused tail costs one chunk past the clean one: expected 2 backend calls, got %d", f.calls)
}

// A fault left by an earlier read must neither be cleared by a scan nor make a
// clean scan unknown; a scan that meets its own refusal is still unknown.
@(test)
scan_earlier_fault :: proc(t: ^testing.T) {
	text := scan_text(10000, 'x', {100, 9000})
	defer delete(text)
	f: Fake_Src
	pt := refusing_pt(&f, text, 5000, 5500)
	defer {pt_destroy(&pt); delete(f.blocks)}
	pt.fault = true // raised by some read earlier in the frame
	s, ex := pt_line_start_cap(&pt, 300, 8192)
	expect_pair(t, "clean scan after an earlier fault", s, ex, 101, true)
	testing.expect(t, pt_faulted(&pt), "the earlier fault is still raised after a clean scan")
	e, eex := pt_line_end_cap_ex(&pt, 101, 8192)
	expect_pair(t, "clean forward scan after an earlier fault", e, eex, 4096 + 101, false)
	testing.expect(t, pt_faulted(&pt), "...and after a refused one")
}

// No refusal: every scanner agrees with a byte-by-byte reference at every
// offset, over a file-shaped source with an edit in it (two original pieces and
// an add piece).
@(test)
scan_clean_matches_reference :: proc(t: ^testing.T) {
	src := "ab\ncd\r\n\n  efg\nhij   \n\n\nk"
	f := Fake_Src{bytes = transmute([]u8)src, block = 3, limit = max(int)}
	defer delete(f.blocks)
	pt := pt_init_src(fake_source(&f))
	defer pt_destroy(&pt)
	pt_insert(&pt, 9, transmute([]u8)string("Z\nY"))
	all := pt_collect(&pt)
	defer delete(all)
	L := len(all)
	for pos in 0 ..= L {
		ls := pos
		for ls > 0 && all[ls - 1] != '\n' {ls -= 1}
		le := pos
		for le < L && all[le] != '\n' {le += 1}
		s, sk := pt_line_start_ex(&pt, pos)
		expect_pair(t, "pt_line_start_ex", s, sk, ls, true)
		s2, s2x := pt_line_start_cap(&pt, pos, 1 << 20)
		expect_pair(t, "pt_line_start_cap", s2, s2x, ls, true)
		e, ek := pt_line_end_ex(&pt, pos)
		expect_pair(t, "pt_line_end_ex", e, ek, le, true)
		e2, e2x := pt_line_end_cap_ex(&pt, pos, 1 << 20)
		expect_pair(t, "pt_line_end_cap_ex", e2, e2x, le, true)
		n, nk := pt_next_line_start_ex(&pt, pos)
		expect_pair(t, "pt_next_line_start_ex", n, nk, le + 1 if le < L else L, true)
		testing.expect_value(t, pt_next_line_start(&pt, pos), le + 1 if le < L else L)
		pl := 0
		if ls > 0 {
			pl = ls - 1
			for pl > 0 && all[pl - 1] != '\n' {pl -= 1}
		}
		p, pk := pt_prev_line_start_ex(&pt, pos)
		expect_pair(t, "pt_prev_line_start_ex", p, pk, pl, true)
	}
	ce, cex := pt_content_end_cap(&pt, 1 << 20)
	ref := L
	for ref > 0 && (all[ref - 1] == ' ' || all[ref - 1] == '\n') {ref -= 1}
	for ref < L && all[ref] != '\n' {ref += 1}
	if ref < L {ref += 1}
	expect_pair(t, "pt_content_end_cap", ce, cex, ref, true)
	testing.expect(t, !pt_faulted(&pt), "no refusal, no fault")
}

// Whole strides keep their hashes; a last one that was short is to be published again.
@(test)
stride_hashes_grow_keeps_whole_strides :: proc(t: ^testing.T) {
	B :: SRC_BLOCK
	s := stride_hashes_make(2 * B + 10)
	defer stride_hashes_free(&s)
	for k in 0 ..< 3 {stride_hash_publish(&s, k, u64(100 + k))}
	testing.expect(t, stride_hashes_grow(&s, 2 * B + 10, 2 * B + 20)) // inside the last one
	testing.expect_value(t, len(s.h), 3)
	testing.expect_value(t, stride_hash_published(&s), 2)
	testing.expect(t, stride_hash_publish(&s, 2, 7))
	testing.expect(t, stride_hashes_grow(&s, 2 * B + 20, 5 * B))
	testing.expect_value(t, len(s.h), 5)
	testing.expect_value(t, stride_hash_published(&s), 2)
	for k in 2 ..< 5 {testing.expect(t, stride_hash_publish(&s, k, u64(100 + k)))}
	for k in 0 ..< 5 {
		v, ok := stride_hash_get(&s, k)
		testing.expect(t, ok && v == u64(100 + k))
	}
	testing.expect(t, stride_hashes_grow(&s, 5 * B, 5 * B + 1)) // the last one was whole
	testing.expect_value(t, stride_hash_published(&s), 5)
	testing.expect(t, !stride_hashes_grow(&s, 5 * B, B)) // never shorter
}
