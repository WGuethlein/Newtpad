// Layer: base -- the byte witness for "is the file on disk still what Newtpad
// last read or wrote?" (save-changed-on-disk spec, HANDOFF §6fe).
//
// One hash, in one place, so the open, the save and the check before a save
// cannot disagree about it. Streaming, because the save feeds it the chunks it
// hands to the temp file. It detects accidental change, not an adversary.
//
// XXH64, not XXH3-64 (which the spec named first): core:hash/xxhash's XXH3
// streaming digest DIFFERS from its one-shot XXH3 for some chunkings (a 1 MB +
// 5 byte input fed as 1 MB + 1 then 4, for one; disk_hash_test found it). The
// save's chunks are rune-aligned and so vary, so an XXH3 witness would have
// disagreed with the open's for ordinary files and asked for no reason. XXH64's
// streaming and one-shot agree, which the test checks at every length and step.
package base

import "core:hash/xxhash"

Disk_Hash :: struct {
	st: xxhash.XXH64_state,
}

disk_hash_begin :: proc(h: ^Disk_Hash) {
	_ = xxhash.XXH64_reset_state(&h.st)
}

disk_hash_update :: proc(h: ^Disk_Hash, b: []u8) {
	if len(b) > 0 {_ = xxhash.XXH64_update(&h.st, b)}
}

disk_hash_end :: proc(h: ^Disk_Hash) -> u64 {
	return xxhash.XXH64_digest(&h.st)
}

// The whole of `b` at once: the same value as begin, update(b), end.
disk_hash_bytes :: proc(b: []u8) -> u64 {
	h: Disk_Hash
	disk_hash_begin(&h)
	disk_hash_update(&h, b)
	return disk_hash_end(&h)
}
