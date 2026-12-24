#+build-project-name !product
// The piece tree against a plain byte string: typed text that joins the piece
// before it, snapshots, restores, spans put back and workers' views, in random
// order. The model is the text itself, so nothing here can be wrong in the same
// way as the tree.
package base

import "core:math/rand"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:testing"

@(private = "file")
Pt_Snap :: struct {
	root:   ^Node,
	length: int,
	caret:  int,
	text:   []u8, // what the tree must read back as
}

@(private = "file")
Pt_View :: struct {
	v:    Piece_Table,
	text: []u8,
}

@(private = "file")
Pt_Put :: struct {
	span: Span,
	text: []u8,
}

// Every node's byte count is its subtree's, and the pieces lie inside the arena.
@(private = "file")
tree_ok :: proc(pt: ^Piece_Table, n: ^Node) -> (bytes: int, ok: bool) {
	if n == nil {return 0, true}
	l, lok := tree_ok(pt, n.left)
	r, rok := tree_ok(pt, n.right)
	bytes = l + n.piece.len + r
	ok = lok && rok && n.sub == bytes && n.piece.len > 0
	if n.piece.from_add {
		if int(n.piece.chunk) >= len(pt.add_chunks) {return bytes, false}
		end := n.piece.start + n.piece.len
		if end > len(pt.add_chunks[n.piece.chunk]) {ok = false}
		if int(n.piece.chunk) == len(pt.add_chunks) - 1 && end > pt.add_used {ok = false}
	}
	return
}

@(private = "file")
tree_text :: proc(pt: ^Piece_Table, root: ^Node, length: int, want: []u8) -> bool {
	t := pt^
	t.root, t.length = root, length
	if length != len(want) {return false}
	got := make([]u8, length)
	defer delete(got)
	return pt_read(&t, 0, got) == length && slice.equal(got, want)
}

// One run of `steps` random steps. Returns the step that was wrong, or -1.
@(private = "file")
differential :: proc(t: ^testing.T, seed: u64, steps: int) -> (joined: int) {
	state := rand.create(seed)
	context.random_generator = rand.default_random_generator(&state)
	n :: proc(k: int) -> int {return rand.int_max(max(k, 1))}
	fill :: proc(b: []u8) {for &x in b {x = u8(rand.int_max(256))}}

	original := make([]u8, 300)
	defer delete(original)
	fill(original)
	pt := pt_init(original)
	defer pt_destroy(&pt)
	model: [dynamic]u8
	defer delete(model)
	append(&model, ..original)
	snaps: [dynamic]Pt_Snap
	views: [dynamic]Pt_View
	puts: [dynamic]Pt_Put
	defer {
		for s in snaps {pt_free_node_tree(s.root);delete(s.text)}
		for &v in views {pt_view_destroy(&v.v);delete(v.text)}
		for p in puts {delete(p.text)}
		delete(snaps)
		delete(views)
		delete(puts)
	}
	caret := 0
	buf: [64]u8

	put :: proc(pt: ^Piece_Table, model: ^[dynamic]u8, at: int, b: []u8) -> Span {
		inject_at(model, at, ..b)
		return pt_insert(pt, at, b)
	}
	cut :: proc(pt: ^Piece_Table, model: ^[dynamic]u8, at, k: int) {
		m := min(k, len(model) - at)
		if m <= 0 {return}
		remove_range(model, at, at + m)
		pt_delete(pt, at, m)
	}

	for step in 0 ..< steps {
		op := ""
		pieces := pt_piece_count(&pt)
		roll := n(1000)
		switch {
		case roll < 460:
			op = "type"
			k := 1 + n(4)
			fill(buf[:k])
			put(&pt, &model, caret, buf[:k])
			caret += k
			if pt_piece_count(&pt) == pieces {joined += 1}
		case roll < 540:
			op = "insert"
			caret = n(len(model) + 1)
			k := 1 + n(40)
			fill(buf[:k])
			s := put(&pt, &model, caret, buf[:k])
			append(&puts, Pt_Put{s, slice.clone(buf[:k])})
			if len(puts) > 12 {
				delete(puts[0].text)
				ordered_remove(&puts, 0)
			}
			caret += k
		case roll < 680:
			op = "backspace"
			k := min(caret, 1 + n(3))
			cut(&pt, &model, caret - k, k)
			caret -= k
		case roll < 730:
			op = "delete"
			caret = n(len(model) + 1)
			cut(&pt, &model, caret, n(60))
		case roll < 810:
			op = "snapshot"
			append(&snaps, Pt_Snap{pt_snapshot(&pt), pt.length, caret, slice.clone(model[:])})
			if len(snaps) > 10 {
				pt_free_node_tree(snaps[0].root)
				delete(snaps[0].text)
				ordered_remove(&snaps, 0)
			}
		case roll < 880:
			op = "restore"
			if len(snaps) == 0 {continue}
			i := n(len(snaps))
			s := snaps[i]
			ordered_remove(&snaps, i)
			pt_restore(&pt, s.root, s.length)
			clear(&model)
			append(&model, ..s.text)
			delete(s.text)
			caret = s.caret // where a person goes on typing after an undo
		case roll < 910:
			op = "view"
			append(&views, Pt_View{pt_view(&pt), slice.clone(model[:])})
			if len(views) > 5 {
				pt_view_destroy(&views[0].v)
				delete(views[0].text)
				ordered_remove(&views, 0)
			}
		case roll < 950:
			op = "span"
			if len(puts) == 0 {continue}
			p := puts[n(len(puts))]
			at := n(len(model) + 1)
			if n(2) == 0 {at = caret}
			inject_at(&model, at, ..p.text)
			pt_insert_span(&pt, at, p.span)
			caret = at + len(p.text)
		case roll < 952:
			op = "large insert"
			big := make([]u8, ADD_CHUNK_MIN + n(9000))
			fill(big)
			put(&pt, &model, caret, big)
			caret += n(2) * len(big)
			delete(big)
		case:
			op = "go"
			caret = n(len(model) + 1)
		}
		if len(model) > 9000 {
			cut(&pt, &model, 2000, len(model) - 4000)
			caret = min(caret, len(model))
		}

		// The length, and the bytes around the caret, at every step.
		at := max(0, caret - 32)
		w := min(len(buf), len(model) - at)
		ok := pt.length == len(model) && pt_read(&pt, at, buf[:]) == w && slice.equal(buf[:w], model[at:at + w])
		if ok && step % 16 == 0 {ok = tree_text(&pt, pt.root, pt.length, model[:])}
		if ok && step % 64 == 0 {_, ok = tree_ok(&pt, pt.root)}
		if ok && step % 32 == 0 {
			// THE POINT: an older tree shows its own text, whatever joined after it.
			for s in snaps {ok = ok && tree_text(&pt, s.root, s.length, s.text)}
			for &v in views {ok = ok && tree_text(&v.v, v.v.root, v.v.length, v.text)}
			for p in puts {ok = ok && slice.equal(pt_span_bytes(&pt, p.span), p.text)}
		}
		if !ok {
			testing.expectf(t, false, "seed %d, step %d (%s): the tree and the text differ (%d bytes, %d)", seed, step, op, pt.length, len(model))
			return
		}
	}
	return
}

@(test)
test_pt_differential :: proc(t: ^testing.T) {
	joined := 0
	for seed in ([]u64{20261223, 7, 99, 1234567}) {joined += differential(t, seed, 40_000)}
	testing.expectf(t, joined > 20_000, "the runs never joined typed text (%d)", joined)
}

// Typing at one place is one piece for each chunk of the arena, whatever its
// length, and a line break is typed text too.
@(test)
test_pt_typing_is_one_piece :: proc(t: ^testing.T) {
	pt := pt_init(transmute([]u8)string("headtail"))
	defer pt_destroy(&pt)
	for i in 0 ..< 20_000 {
		c := [1]u8{'\n' if i % 60 == 59 else 'a' + u8(i % 26)}
		pt_insert(&pt, 4 + i, c[:])
	}
	testing.expect_value(t, pt_len(&pt), 20_008)
	testing.expect_value(t, pt_piece_count(&pt), 2 + len(pt.add_chunks))
}

@(test)
test_pt_join_rules :: proc(t: ^testing.T) {
	ins :: proc(pt: ^Piece_Table, pos: int, s: string) -> Span {return pt_insert(pt, pos, transmute([]u8)s)}
	text :: proc(pt: ^Piece_Table) -> string {return string(pt_collect(pt, context.temp_allocator))}
	pt := pt_init(transmute([]u8)string("[]"))
	defer pt_destroy(&pt)

	ins(&pt, 1, "ab")
	before := pt_snapshot(&pt)
	s := ins(&pt, 3, "cd")
	testing.expect_value(t, pt_piece_count(&pt), 3) // [ abcd ]
	testing.expect_value(t, string(pt_span_bytes(&pt, s)), "cd") // the span is this insert's own bytes
	testing.expect(t, tree_text(&pt, before, 4, transmute([]u8)string("[ab]")), "the snapshot from before the join shows the joined text")

	// At another place, or before the piece: no join.
	ins(&pt, 1, "X")
	testing.expect_value(t, text(&pt), "[Xabcd]")
	testing.expect_value(t, pt_piece_count(&pt), 4)
	// The piece ends at the caret, but not at the end of the arena any more.
	ins(&pt, 6, "e")
	testing.expect_value(t, text(&pt), "[Xabcde]")
	testing.expect_value(t, pt_piece_count(&pt), 5)

	// After an undo the restored piece ends before the arena's end: the next
	// character is not written over the text that was undone.
	redo, n := pt_snapshot(&pt), pt.length
	pt_restore(&pt, before, 4)
	ins(&pt, 3, "Z")
	testing.expect_value(t, text(&pt), "[abZ]")
	testing.expect(t, tree_text(&pt, redo, n, transmute([]u8)string("[Xabcde]")), "a redo state lost its text")
	pt_free_node_tree(redo)

	// A deleted end is not typed over either.
	ins(&pt, 4, "YW")
	mid, m := pt_snapshot(&pt), pt.length
	pt_delete(&pt, 5, 1)
	ins(&pt, 5, "V")
	testing.expect_value(t, text(&pt), "[abZYV]")
	testing.expect(t, tree_text(&pt, mid, m, transmute([]u8)string("[abZYW]")), "the deleted character came back as another")
	pt_free_node_tree(mid)
}

// An allocator that refuses its n-th request (and, with `on`, every one after it).
@(private = "file")
Refuse :: struct {
	backing: mem.Allocator,
	at, n:   int, // refuse request `at`; how many there were
	on:      bool,
}

@(private = "file")
refuse_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	r := (^Refuse)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 {
			r.n += 1
			if r.n == r.at || (r.on && r.at > 0 && r.n > r.at) {return nil, .Out_Of_Memory}
		}
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
}

// Every operation, with each of its requests for memory refused in turn: it says no and
// the text is the old one, or yes and the text is the new one. And the tree goes on.
@(test)
test_pt_no_memory :: proc(t: ^testing.T) {
	Op :: enum {Insert, Insert_Large, Insert_Span, Delete, Snapshot, View, Collect, Replace}
	big := make([]u8, ADD_CHUNK_MIN * 3)
	defer delete(big)
	for &b, i in big {b = u8('A' + i % 26)}
	refused_ops := 0
	for op in Op do for on in ([]bool{false, true}) do for at := 1;; at += 1 {
		r := Refuse{backing = context.allocator, on = on}
		plain := context.allocator
		pt := pt_init(transmute([]u8)string("one two three four"))
		pt_insert(&pt, 4, transmute([]u8)string("1.5 "))
		pt_insert(&pt, 12, transmute([]u8)string("2.5 "))
		span := pt_insert(&pt, 0, transmute([]u8)string("zero "))
		OLD := "zero one 1.5 two 2.5 three four"
		new_text := OLD
		context.allocator = {refuse_proc, &r}
		// The arena's own array keeps the allocator it was made with.
		pt.add_chunks.allocator = context.allocator
		r.at, r.n = at, 0
		ok := true
		switch op {
		case .Insert:
			_, ok = pt_insert(&pt, 7, transmute([]u8)string("!!"))
			new_text = "zero on!!e 1.5 two 2.5 three four"
		case .Insert_Large:
			_, ok = pt_insert(&pt, 7, big)
		case .Insert_Span:
			ok = pt_insert_span(&pt, 7, span)
			new_text = "zero onzero e 1.5 two 2.5 three four"
		case .Delete:
			ok = pt_delete(&pt, 7, 11)
			new_text = "zero on.5 three four"
		case .Snapshot:
			s: ^Node
			s, ok = pt_snapshot(&pt)
			testing.expect(t, ok == (pt_node_count(s) == pt_piece_count(&pt)))
			pt_free_node_tree(s)
		case .View:
			v: Piece_Table
			v, ok = pt_view(&pt)
			testing.expect(t, v.length == (pt.length if ok else 0))
			pt_view_destroy(&v)
		case .Collect:
			c: []u8
			c, ok = pt_collect(&pt)
			testing.expect(t, string(c) == (OLD if ok else ""))
			delete(c)
		case .Replace:
			// As an edit does it: everything that can fail comes first.
			s, b, room := pt_reserve(&pt, 3)
			ok = room && pt_ready(&pt)
			if ok {
				copy(b, "???")
				r.at, r.on = r.n + 1, true // from here on nothing may be asked for
				testing.expect(t, pt_delete(&pt, 7, 11) && pt_insert_span(&pt, 7, s), "a prepared replace failed")
			} else if room {
				pt_unreserve(&pt, s)
			}
			new_text = "zero on???.5 three four"
		}
		asked := r.n
		r.at = 0
		context.allocator = plain
		want := new_text if ok else OLD
		got := string(pt_collect(&pt, context.temp_allocator))
		if op == .Insert_Large && ok {
			testing.expect_value(t, len(got), len(OLD) + len(big))
		} else {
			testing.expectf(t, got == want, "%v, request %d refused (%v): %v, %q, want %q", op, at, on, ok, got, want)
		}
		_, whole := tree_ok(&pt, pt.root)
		testing.expectf(t, whole, "%v, request %d refused: the tree is damaged", op, at)
		// It goes on.
		pt_insert(&pt, 0, transmute([]u8)string("go "))
		pt_delete(&pt, 3, 5)
		if !(op == .Insert_Large && ok) {
			after := strings.concatenate({"go ", want[5:]}, context.temp_allocator)
			testing.expect_value(t, string(pt_collect(&pt, context.temp_allocator)), after)
		}
		if !ok {refused_ops += 1}
		pt.add_chunks.allocator = plain
		pt_destroy(&pt)
		if asked < at {break} // this run was refused nothing: every request had its turn
	}
	testing.expectf(t, refused_ops >= 20, "only %d refusals were tried", refused_ops)
}
