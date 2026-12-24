#+build-project-name !product
package base

import "core:hash/xxhash"
import "core:testing"

// The save feeds the hash in chunks of whatever size the encoder hands back
// (rune-aligned, so they vary); the open and the check hash the file in one
// call. Every chunking must give the same value, at every length the streaming
// state treats differently. The one-shot XXH64 is the independent reference:
// core:hash/xxhash's XXH3 failed exactly this (disk_hash.odin).
@(test)
disk_hash_streaming_matches_one_shot :: proc(t: ^testing.T) {
	buf := make([]u8, 3 * 1024 * 1024 + 17)
	defer delete(buf)
	x := u32(2463534242)
	for i in 0 ..< len(buf) {
		x ~= x << 13
		x ~= x >> 17
		x ~= x << 5
		buf[i] = u8(x)
	}
	for n in ([]int{0, 1, 3, 16, 31, 32, 33, 128, 129, 240, 241, 255, 256, 257, 1023, 1024 * 1024 + 5, 2 * 1024 * 1024 + 1, len(buf)}) {
		whole := disk_hash_bytes(buf[:n])
		testing.expectf(t, whole == xxhash.XXH64(buf[:n]), "length %d: disk_hash_bytes is not XXH64", n)
		for step in ([]int{1, 3, 31, 64, 255, 256, 4096, 777_777, 1 << 20, 1 << 20 + 1}) {
			if step == 1 && n > 4096 {continue}
			h: Disk_Hash
			disk_hash_begin(&h)
			for at := 0; at < n; at += step {disk_hash_update(&h, buf[at:min(at + step, n)])}
			testing.expectf(t, disk_hash_end(&h) == whole, "length %d in steps of %d: streamed hash differs from one-shot", n, step)
		}
	}
	// One changed byte changes the value (the witness's whole job).
	a := disk_hash_bytes(buf[:1000])
	buf[500] ~= 1
	testing.expect(t, disk_hash_bytes(buf[:1000]) != a, "one flipped bit left the hash unchanged")
}
