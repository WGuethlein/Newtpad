#+build-project-name !product
// Tests of Pt_Build: a whole new tree, in one pass over the text.
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

// A table whose text is in many parts, and that text.
@(private = "file")
broken_table :: proc(n: int) -> (pt: Piece_Table, text: string) {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< n {strings.write_byte(&sb, 'a' + u8(i % 26))}
	pt = pt_init(transmute([]u8)strings.to_string(sb))
	for i in 0 ..< n / 20 {
		at := rand.int_max(pt.length + 1)
		if i % 3 == 0 {pt_delete(&pt, at, 1 + rand.int_max(4))} else {pt_insert(&pt, at, transmute([]u8)string("XYZ"))}
	}
	return pt, string(pt_collect(&pt, context.temp_allocator))
}

@(private = "file")
check_tree :: proc(t: ^testing.T, n: ^Node) -> int {
	if n == nil {return 0}
	testing.expect(t, n.piece.len > 0, "no part is empty")
	testing.expect(t, n.left == nil || n.left.priority <= n.priority, "the heap order, left")
	testing.expect(t, n.right == nil || n.right.priority <= n.priority, "the heap order, right")
	sub := check_tree(t, n.left) + n.piece.len + check_tree(t, n.right)
	testing.expect_value(t, n.sub, sub)
	return sub
}

@(test)
test_pt_build :: proc(t: ^testing.T) {
	for run in 0 ..< 60 {
		pt, text := broken_table(40 + rand.int_max(4000))
		defer pt_destroy(&pt)
		before := pt_piece_count(&pt)
		b := pt_build_begin(&pt)
		want := strings.builder_make(context.temp_allocator)
		new := strings.repeat("new", 1 + rand.int_max(4000), context.temp_allocator)
		at := 0
		for at < len(text) {
			n := min(1 + rand.int_max(80), len(text) - at)
			switch rand.int_max(4) {
			case 0:
				pt_build_old(&b, at, n)
				strings.write_string(&want, text[at:][:n])
			case 1:
				pt_build_copy(&b, at, n)
				strings.write_string(&want, text[at:][:n])
			case 2:
				k := rand.int_max(len(new)) if run % 7 == 0 else rand.int_max(9)
				pt_build_new(&b, transmute([]u8)new[:k])
				strings.write_string(&want, new[:k])
			case: // left out
			}
			at += n
		}
		testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), text) // not touched
		testing.expect_value(t, pt_piece_count(&pt), before)
		root, length, ok := pt_build_take(&b)
		testing.expect(t, ok, "nothing failed")
		pt_restore(&pt, root, length)
		testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), strings.to_string(want))
		testing.expect_value(t, check_tree(t, pt.root), len(want.buf))
		// The arena goes on right behind it.
		pt_insert(&pt, pt.length, transmute([]u8)string("END"))
		got := string(pt_collect(&pt, context.temp_allocator))
		testing.expect_value(t, got, strings.concatenate({strings.to_string(want), "END"}, context.temp_allocator))
		free_all(context.temp_allocator)
	}
}

@(test)
test_pt_build_drop :: proc(t: ^testing.T) {
	pt, text := broken_table(3000)
	defer pt_destroy(&pt)
	chunks, used := len(pt.add_chunks), pt.add_used
	b := pt_build_begin(&pt)
	big := make([]u8, 3 * ADD_CHUNK_MAX, context.temp_allocator)
	pt_build_old(&b, 0, 100)
	pt_build_new(&b, big)
	pt_build_old(&b, 200, 100)
	testing.expect(t, len(pt.add_chunks) > chunks, "the new bytes are in the arena")
	pt_build_drop(&b)
	testing.expect_value(t, len(pt.add_chunks), chunks)
	testing.expect_value(t, pt.add_used, used)
	testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), text)
	free_all(context.temp_allocator)
}

// Copied and new bytes that follow each other are one part, however many calls made them.
@(test)
test_pt_build_one_part :: proc(t: ^testing.T) {
	pt := pt_init(transmute([]u8)strings.repeat("line one\n", 5000, context.temp_allocator))
	defer pt_destroy(&pt)
	b := pt_build_begin(&pt)
	for i in 0 ..< 5000 {
		pt_build_new(&b, transmute([]u8)string("LINE"))
		pt_build_copy(&b, i * 9 + 4, 5)
	}
	root, length, ok := pt_build_take(&b)
	testing.expect(t, ok, "nothing failed")
	pt_restore(&pt, root, length)
	testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), strings.repeat("LINE one\n", 5000, context.temp_allocator))
	testing.expect(t, pt_piece_count(&pt) < 8, "a part for each chunk of the arena")
	free_all(context.temp_allocator)
}

// Every text that is named after a sweep can still be read, and what no text names is gone.
@(test)
test_pt_arena_sweep :: proc(t: ^testing.T) {
	pt, text := broken_table(3000)
	defer pt_destroy(&pt)
	big := make([]u8, 3 * ADD_CHUNK_MAX, context.temp_allocator)
	for &b, i in big {b = 'A' + u8(i % 23)}
	fill :: proc(pt: ^Piece_Table, big: []u8) -> (root: ^Node, length: int) {
		b := pt_build_begin(pt)
		pt_build_old(&b, 0, 50)
		pt_build_new(&b, big)
		root, length, _ = pt_build_take(&b)
		return
	}
	kept, kept_len := fill(&pt, big)
	lost, _ := fill(&pt, big)
	span := pt_insert(&pt, 0, transmute([]u8)string("another program's line"))
	now := string(pt_collect(&pt, context.temp_allocator))
	pt_insert(&pt, 0, big[:ADD_CHUNK_MAX]) // the chunk with the span is not the last one
	pt_delete(&pt, 0, ADD_CHUNK_MAX)
	pt_free_node_tree(lost)
	before := pt_arena_bytes(&pt)
	freed := pt_arena_sweep(&pt, {kept}, {span})
	testing.expectf(t, freed >= 2 * ADD_CHUNK_MAX && freed < 4 * ADD_CHUNK_MAX, "the lost text is given back, and the kept one is not: %d", freed)
	testing.expect_value(t, pt_arena_bytes(&pt), before - freed)
	testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), now)
	testing.expect_value(t, string(pt_span_bytes(&pt, span)), "another program's line")
	testing.expect_value(t, pt_arena_sweep(&pt, {kept}, {span}), 0)
	pt_insert(&pt, 0, transmute([]u8)string("more"))
	pt_restore(&pt, kept, kept_len)
	got := string(pt_collect(&pt, context.temp_allocator))
	testing.expect(t, got[:50] == text[:50] && got[50:] == string(big), "the kept text is whole")
	free_all(context.temp_allocator)
}
