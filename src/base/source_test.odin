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
		blk := at / f.block
		within := at % f.block
		take := min(f.block - within, len(dst) - done, f.limit - at)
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

// The memory backend: bounds, and a guarded copy that faults comes back short.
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

	failing :: proc(dst, src: []u8) -> bool {
		copy(dst, src)
		return false
	}
	g := src_from_bytes(b, guarded = true)
	testing.expect_value(t, src_read(&g, 0, dst[:]), 5)
	safe_copy = failing
	got := src_read(&g, 0, dst[:])
	safe_copy = default_copy
	testing.expect_value(t, got, 0)
	// Unguarded memory never consults the hook.
	safe_copy = failing
	got = src_read(&s, 0, dst[:])
	safe_copy = default_copy
	testing.expect_value(t, got, 5)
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
	// Every tail length 0..40 hashes to something distinct from its neighbours.
	for n in 1 ..= 40 {
		testing.expect(t, stride_hash(b[:n]) != stride_hash(b[:n - 1]), "neighbouring lengths differ")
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