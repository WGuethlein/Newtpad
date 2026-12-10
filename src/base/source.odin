// Layer: base -- where the piece tree's ORIGINAL bytes come from.
//
// A Source is either memory (a slice: a small file copied at open, a transcoded
// file, a restored session buffer, a test fixture) or a backend behind a read
// procedure (the platform's File_Source, which reads a large file in blocks on
// demand -- docs/superpowers/specs/2026-12-09-block-read-source-design.md). The
// piece tree never sees which: it asks src_read for a range and gets a count.
//
// The contract every backend keeps: src_read copies up to len(dst) bytes at
// `off` and returns how many it copied. It returns FEWER only past s.len or when
// the backend refuses (the file changed underneath it, an I/O error). It never
// faults and never blocks on a lock another thread holds across I/O. A short
// count is the whole signal -- read_rec zero-fills the rest and raises pt.fault,
// which is exactly what a faulted safe_copy produced before this existed.
//
// No Win32 here: `impl` is opaque, and the platform layer supplies `read`.
package base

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
	bytes:   []u8,
	// TRANSITIONAL (block-read spec T4-T9): `bytes` aliases a memory mapping, so
	// every copy out of it goes through safe_copy (the SEH shim). Removed with the
	// shim once no document maps its file.
	guarded: bool,
	// File-backed: an opaque backend (^platform.File_Source) and its reader.
	impl:    rawptr,
	read:    Source_Read_Proc,
	len:     int,
}

src_from_bytes :: proc(b: []u8, guarded := false) -> Source {
	return Source{bytes = b, guarded = guarded, len = len(b)}
}

src_is_memory :: proc(s: ^Source) -> bool {return s.read == nil}

// Copy up to len(dst) bytes at `off` into dst; returns how many were copied.
// `stream` tells a cached backend that this is a sequential scan by a worker (or
// a bulk read) that must not go through, or pollute, the main thread's cache.
// Memory sources ignore it.
//
// A guarded memory source whose copy faulted returns 0: safe_copy cannot say
// how much of the range it managed, and the caller zero-fills and flags it.
src_read :: proc(s: ^Source, off: int, dst: []u8, stream := false) -> int {
	if off < 0 || off >= s.len || len(dst) == 0 {return 0}
	n := min(len(dst), s.len - off)
	if s.read != nil {
		return s.read(s.impl, off, dst[:n], stream)
	}
	if s.guarded {
		if !safe_copy(dst[:n], s.bytes[off:][:n]) {return 0}
		return n
	}
	copy(dst[:n], s.bytes[off:][:n])
	return n
}
