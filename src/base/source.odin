// Layer: base -- where the piece tree's ORIGINAL bytes come from.
//
// A Source is either memory (a slice: a small file copied at open, a transcoded
// file, a restored session buffer, a test fixture) or a backend behind a read
// procedure (the platform's File_Source, which reads a large file in blocks on
// demand -- the design notes). The
// piece tree never sees which: it asks src_read for a range and gets a count.
//
// The contract every backend keeps: src_read copies up to len(dst) bytes at
// `off` and returns how many it copied. It returns FEWER only past s.len or when
// the backend refuses (the file changed underneath it, an I/O error). It never
// faults and never blocks on a lock another thread holds across I/O. A short
// count is the whole signal -- read_rec zero-fills the rest and raises pt.fault.
//
// No Win32 here: `impl` is opaque, and the platform layer supplies `read`.
package base

import "base:intrinsics"

// The file-backed cache's block, and the line index's checkpoint stride: block k
// is stride k, which is what lets a per-stride hash verify a cache fill (T6).
// program/doc.odin asserts the equality.
SRC_BLOCK :: 64 * 1024

// A read at least this large on the cached (main-thread) path is treated as a
// stream read: it bypasses the block cache, so save, pt_collect, replace-all,
// sort and format do not flush the viewport's blocks out of it.
SRC_BULK :: 4 * SRC_BLOCK

Source_Read_Proc :: #type proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int

Source :: struct {
	// Memory-backed content; nil when file-backed.
	bytes: []u8,
	// File-backed: an opaque backend (^platform.File_Source) and its reader.
	impl:  rawptr,
	read:  Source_Read_Proc,
	len:   int,
}

src_from_bytes :: proc(b: []u8) -> Source {
	return Source{bytes = b, len = len(b)}
}

src_is_memory :: proc(s: ^Source) -> bool {return s.read == nil}

// Copy up to len(dst) bytes at `off` into dst; returns how many were copied.
// `stream` tells a cached backend that this is a sequential scan by a worker (or
// a bulk read) that must not go through, or pollute, the main thread's cache.
// Memory sources ignore it.
src_read :: proc(s: ^Source, off: int, dst: []u8, stream := false) -> int {
	if off < 0 || off >= s.len || len(dst) == 0 {return 0}
	n := min(len(dst), s.len - off)
	if s.read != nil {
		return s.read(s.impl, off, dst[:n], stream)
	}
	copy(dst[:n], s.bytes[off:][:n])
	return n
}

// --- stride hashes ---------------------------
//
// One u64 per SRC_BLOCK stride of an original, computed by the line-index worker
// as it scans (it already reads every byte) and published in stride order. They
// are the witness for "is this still the file the buffer was built from?" that
// size and mtime cannot give: a same-ID rewrite that keeps the file at least as
// large, or an in-place overwrite, looks like an append to a stamp. A file
// source checks every cache fill and every fully covered stride of a stream
// read against them; doc_absorb_append checks a growth's prefix against them.
//
// The hash is for detecting accidental change, not an adversary: four
// independent lanes of rotate-xor-multiply over 8-byte words (each step is a
// bijection of the lane, so ONE changed word always changes the result), folded
// with a murmur finalizer and the length. Four lanes keep the multiplier busy;
// the cost is measured against the index build in the project notes.
stride_hash :: proc(b: []u8) -> u64 {
	K1 :: u64(0x9E37_79B9_7F4A_7C15)
	K2 :: u64(0xC2B2_AE3D_27D4_EB4F)
	rotl :: #force_inline proc "contextless" (x: u64, r: uint) -> u64 {return (x << r) | (x >> (64 - r))}
	fmix :: #force_inline proc "contextless" (x: u64) -> u64 {
		h := x
		h ~= h >> 33
		h *= 0xFF51_AFD7_ED55_8CCD
		h ~= h >> 33
		h *= 0xC4CE_B9FE_1A85_EC53
		h ~= h >> 33
		return h
	}
	l0, l1, l2, l3 := u64(0x243F_6A88_85A3_08D3), u64(0x1319_8A2E_0370_7344), u64(0xA409_3822_299F_31D0), u64(0x082E_FA98_EC4E_6C89)
	n := len(b)
	p := uintptr(raw_data(b))
	i := 0
	#no_bounds_check for ; i + 32 <= n; i += 32 {
		w0 := intrinsics.unaligned_load((^u64)(p + uintptr(i)))
		w1 := intrinsics.unaligned_load((^u64)(p + uintptr(i + 8)))
		w2 := intrinsics.unaligned_load((^u64)(p + uintptr(i + 16)))
		w3 := intrinsics.unaligned_load((^u64)(p + uintptr(i + 24)))
		l0 = rotl(l0 ~ w0, 31) * K1
		l1 = rotl(l1 ~ w1, 31) * K1
		l2 = rotl(l2 ~ w2, 31) * K1
		l3 = rotl(l3 ~ w3, 31) * K1
	}
	#no_bounds_check for ; i + 8 <= n; i += 8 {
		l0 = rotl(l0 ~ intrinsics.unaligned_load((^u64)(p + uintptr(i))), 31) * K1
	}
	if i < n {
		// The last 1..7 bytes, little-endian in one word, with a marker byte above
		// them so "ab" and "ab\x00" differ.
		w := u64(0)
		#no_bounds_check for j := n - 1; j >= i; j -= 1 {w = (w << 8) | u64(b[j])}
		w |= u64(1) << (uint(n - i) * 8)
		l1 = rotl(l1 ~ w, 31) * K1
	}
	h := u64(n) * K2
	h = (h ~ fmix(l0)) * K1
	h = (h ~ fmix(l1)) * K1
	h = (h ~ fmix(l2)) * K1
	h = (h ~ fmix(l3)) * K1
	return fmix(h)
}

// A published run of stride hashes. `h` is sized once, before any writer runs,
// and never moves; entries [0, n) are complete, and `n` is published after the
// entry it covers (the same order Line_Index.ckpts uses), so a reader on another
// thread loads n first and never reads past it.
Stride_Hashes :: struct {
	h:     []u64,
	n:     int, // atomic
	// Writers serialize on this (readers never take it): two of them -- the index
	// worker and the pin, which both scan from stride 0 -- can reach the same k
	// together, and an unguarded "is k next? store, bump" lets both store.
	wlock: bool, // atomic
}

@(private = "file")
writer_lock :: proc(s: ^Stride_Hashes) {
	for {
		if _, ok := intrinsics.atomic_compare_exchange_strong(&s.wlock, false, true); ok {return}
		intrinsics.cpu_relax()
	}
}

@(private = "file")
writer_unlock :: proc(s: ^Stride_Hashes) {intrinsics.atomic_store(&s.wlock, false)}

// Strides in `len` bytes: the last one may be short.
stride_count :: proc(len: int) -> int {return (len + SRC_BLOCK - 1) / SRC_BLOCK}

stride_hashes_make :: proc(len: int, allocator := context.allocator) -> Stride_Hashes {
	return Stride_Hashes{h = make([]u64, stride_count(len), allocator)}
}

// The original grew from `old` bytes to `len`, at its end. The strides that were whole keep
// their hashes; a last one that was not is another stride now, and its hash and those of the
// new ones are still to be published, in order. False, with nothing changed, without memory.
// No other thread may be reading `s`: this moves the array.
stride_hashes_grow :: proc(s: ^Stride_Hashes, old, len_: int, allocator := context.allocator) -> bool {
	if len_ < old {return false}
	keep := min(old / SRC_BLOCK, intrinsics.atomic_load(&s.n))
	if stride_count(len_) > len(s.h) {
		h := make([]u64, stride_count(len_), allocator)
		if len(h) == 0 {return false}
		copy(h, s.h[:keep])
		delete(s.h, allocator)
		s.h = h
	}
	intrinsics.atomic_store(&s.n, keep)
	return true
}

stride_hashes_free :: proc(s: ^Stride_Hashes, allocator := context.allocator) {
	delete(s.h, allocator)
	s^ = {}
}

// Publish stride k's hash. In order only: a k that is not the next one is
// ignored, so a writer restarted over the same original (doc_set_line_ending)
// cannot rewrite an entry a reader may be comparing against.
stride_hash_publish :: proc(s: ^Stride_Hashes, k: int, v: u64) -> bool {
	if k < 0 || k >= len(s.h) {return false}
	writer_lock(s)
	defer writer_unlock(s)
	if k != intrinsics.atomic_load(&s.n) {return false}
	s.h[k] = v
	intrinsics.atomic_store(&s.n, k + 1)
	return true
}

// A second scanner's word on stride k (the pin's, block-read spec): does `v`
// agree with what is known? Already published: compare. The next one: publish it
// -- this scanner is ahead, and every later reader verifies against it. Beyond
// the next (or out of range): nothing is known, so nothing disagrees.
stride_hash_offer :: proc(s: ^Stride_Hashes, k: int, v: u64) -> (agrees: bool) {
	if k < 0 || k >= len(s.h) {return true}
	writer_lock(s)
	defer writer_unlock(s)
	n := intrinsics.atomic_load(&s.n)
	if k < n {return s.h[k] == v}
	if k == n {
		s.h[k] = v
		intrinsics.atomic_store(&s.n, k + 1)
	}
	return true
}

stride_hash_get :: proc(s: ^Stride_Hashes, k: int) -> (v: u64, ok: bool) {
	if s == nil || k < 0 || k >= intrinsics.atomic_load(&s.n) {return 0, false}
	return s.h[k], true
}

stride_hash_published :: proc(s: ^Stride_Hashes) -> int {
	if s == nil {return 0}
	return intrinsics.atomic_load(&s.n)
}
