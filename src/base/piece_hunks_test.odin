#+build-project-name !product
package base

import "core:math/rand"
import "core:testing"

@(test)
hunks_name_every_byte_that_differs :: proc(t: ^testing.T) {
	rand.reset(5)
	for round in 0 ..< 200 {
		defer free_all(context.temp_allocator)
		text := make([]u8, 200 + rand.int_max(3000), context.temp_allocator)
		for &b in text {b = u8('a' + rand.int_max(26))}
		pt := pt_init(text)
		defer pt_destroy(&pt)
		edit :: proc(pt: ^Piece_Table) {
			at := rand.int_max(pt.length)
			pt_delete(pt, at, min(rand.int_max(9), pt.length - at))
			new := make([]u8, rand.int_max(9), context.temp_allocator)
			for &b in new {b = u8('A' + rand.int_max(26))}
			if len(new) > 0 {pt_insert(pt, at, new)}
		}
		for _ in 0 ..< rand.int_max(20) {edit(&pt)}
		old, _ := pt_snapshot(&pt)
		defer pt_free_node_tree(old)
		was, _ := pt_collect(&pt, context.temp_allocator)
		edits := rand.int_max(6)
		for _ in 0 ..< edits {edit(&pt)}
		now, _ := pt_collect(&pt, context.temp_allocator)
		hs, ok := pt_hunks(old, pt.root, 100)
		testing.expect(t, ok)
		x, y, changed := 0, 0, 0
		for h in hs {
			n := h.old_at - x
			if n < 0 || n != h.new_at - y || string(was[x:x + n]) != string(now[y:y + n]) {
				testing.expectf(t, false, "round %d: the text before %v is not the same", round, h)
				return
			}
			x, y = h.old_at + h.old_n, h.new_at + h.new_n
			changed += h.old_n + h.new_n
		}
		testing.expect(t, string(was[x:]) == string(now[y:]))
		testing.expectf(t, changed <= edits * 80, "round %d: %d bytes for %d edits", round, changed, edits)
	}
}
