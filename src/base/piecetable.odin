// Layer: base — a mutable text buffer as a balanced PIECE TREE (an implicit
// treap keyed by byte position) over an immutable original + append-only add
// arena. O(log n) insert/delete/read via split/merge; each node caches its
// subtree byte count. Replaces the earlier linear piece list, whose insert was
// O(n^2) for scattered edits (the frag spike). Same public API as before, so
// the document code and the existing tests are unchanged. Undo snapshots the
// tree by cloning it (see pt_snapshot/pt_restore).
package base

Piece :: struct {
	from_add: bool,
	chunk:    i32, // index into add_chunks (add pieces only)
	start:    int, // offset within `original`, or within add_chunks[chunk]
	len:      int,
}

// Bytes that lie in the add arena: what one pt_insert wrote. Chunks never move,
// shrink or go away before pt_destroy, so a span stays readable for the life of
// the table, whatever the tree does with the pieces over it.
//
// With `chunk` SPAN_ORIGINAL it is a range of the original instead (pt_grow_src): only
// pt_insert_span takes such a one, and pt_span_bytes has nothing for it.
SPAN_ORIGINAL :: i32(-1)

Span :: struct {
	chunk:      i32,
	start, len: int,
}

Node :: struct {
	piece:       Piece,
	left, right: ^Node,
	priority:    u32,
	sub:         int, // total byte length of this subtree
}

// The add arena is a list of chunks that are allocated once and never moved,
// resized, or freed until pt_destroy. A single insert always lands entirely in
// one chunk, so a piece never spans chunks. This is what makes a piece tree
// readable from a worker thread: a `[dynamic]u8` arena reallocs on append and
// frees the old block, so any slice a reader held became dangling the moment the
// user typed. Chunks don't move, so they don't.
//
// Note the header array itself is still a [dynamic] and does realloc when a
// chunk is added — a reader must not index it concurrently. pt_view hands a
// worker its own copy of the headers (16 bytes each, not the bytes).
ADD_CHUNK_MIN :: 4 << 10
ADD_CHUNK_MAX :: 1 << 20

Piece_Table :: struct {
	// The immutable original, read only through src_read (source.odin): memory,
	// or a file read in blocks on demand. Pieces name offsets in it.
	src:        Source,
	// How this table's reads of `src` are issued: false for the document's own
	// table (the main thread, through a file source's block cache), true for a
	// worker's view (pt_view), whose sequential scans must bypass that cache.
	stream:     bool,
	add_chunks: [dynamic][]u8,
	add_used:   int, // bytes used in the last chunk (only the last is ever written)
	// Nodes made in advance (linked by `right`): what lets an edit that has begun not
	// fail for want of memory. See pt_ready.
	spare:      ^Node,
	spare_n:    int,
	root:       ^Node,
	length:     int,
	fault:      bool, // a read out of `src` came back short (see pt_take_fault)
}

// Set on the Piece_Table whose read of `src` came back short (a file source
// refused: the file changed underneath it, or an I/O error); the owning
// document polls it once per frame (pt_take_fault) and reacts
// (doc_recover_from_fault).
//
// This is per-table, not global: each document has its own `original`, and a
// worker reading a pt_view gets the flag on its own copy of the struct. A global
// would let one document's fault trigger recovery on whichever document happened
// to be active, while the real fault went unnoticed.
//
// Only ever touched by the one thread reading that table, so it needs no atomic;
// a worker mirrors it into its own atomic flag for the main thread to observe.
pt_take_fault :: proc(pt: ^Piece_Table) -> bool {
	f := pt.fault
	pt.fault = false
	return f
}

// The same flag, PEEKED rather than taken: for a caller that has just read a
// region and has to decide whether the bytes it is holding are real, but must
// not consume the flag -- doc_fault_pending is the one place allowed to do that,
// because taking it is what arms the recovery. A mid-command check that took it
// would refuse correctly and then leave the document unrecovered.
pt_faulted :: proc(pt: ^Piece_Table) -> bool {return pt.fault}

@(private = "file")
rng: u64 = 0x243F6A8885A308D3

@(private = "file")
rprio :: proc() -> u32 {
	rng ~= rng << 13
	rng ~= rng >> 7
	rng ~= rng << 17
	return u32(rng)
}

@(private = "file")
subbytes :: proc(n: ^Node) -> int {return n.sub if n != nil else 0}

@(private = "file")
upd :: proc(n: ^Node) {
	if n != nil {
		n.sub = subbytes(n.left) + n.piece.len + subbytes(n.right)
	}
}

// AN EDIT HAPPENS COMPLETELY, OR NOT AT ALL.
//
// A tree operation cuts pieces as it goes, so one that ran out of memory half-way would
// leave a tree that is neither the old text nor the new one. So nothing in the middle of
// one allocates: every operation first makes the nodes it can need (pt_ready) and the
// room for its bytes (pt_reserve), and returns false, with nothing changed, when it
// cannot. A caller that deletes and then inserts does both once, before the delete:
// then neither can fail.
//
// A cut takes two nodes and gives one back. An insert cuts one piece and adds one; a
// delete cuts two. NODES_PER_EDIT ready before a delete leaves enough for an insert
// after it.
NODES_PER_INSERT :: 3
NODES_PER_DELETE :: 4
NODES_PER_EDIT :: NODES_PER_INSERT + NODES_PER_DELETE

// `nodes` of them ready. False when there is no memory; the ones made stay for later.
pt_ready :: proc(pt: ^Piece_Table, nodes := NODES_PER_EDIT) -> bool {
	for pt.spare_n < nodes {
		n := new(Node)
		if n == nil {return false}
		give_back(pt, n)
	}
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
give_back :: #force_no_inline proc(pt: ^Piece_Table, n: ^Node) {
	n^ = {right = pt.spare}
	pt.spare = n
	pt.spare_n += 1
}

@(private = "file")
mk :: proc(pt: ^Piece_Table, p: Piece) -> ^Node {
	n := pt.spare
	pt.spare = n.right
	pt.spare_n -= 1
	n^ = {}
	n.piece = p
	n.priority = rprio()
	n.sub = p.len
	return n
}

@(private = "file")
free_tree :: proc(t: ^Node) {
	if t == nil {return}
	free_tree(t.left)
	free_tree(t.right)
	free(t)
}

// merge two treaps: all of `a`'s bytes come before all of `b`'s.
@(private = "file")
merge :: proc(a, b: ^Node) -> ^Node {
	if a == nil {return b}
	if b == nil {return a}
	if a.priority > b.priority {
		a.right = merge(a.right, b)
		upd(a)
		return a
	}
	b.left = merge(a, b.left)
	upd(b)
	return b
}

// split so `l` holds the first `pos` bytes and `r` the rest (may split a piece).
@(private = "file")
split :: proc(pt: ^Piece_Table, t: ^Node, pos: int) -> (l, r: ^Node) {
	if t == nil {return nil, nil}
	lb := subbytes(t.left)
	if pos <= lb {
		a, b := split(pt, t.left, pos)
		t.left = b
		upd(t)
		return a, t
	}
	if pos >= lb + t.piece.len {
		a, b := split(pt, t.right, pos - lb - t.piece.len)
		t.right = a
		upd(t)
		return t, b
	}
	// split point falls inside this node's piece
	local := pos - lb
	lp := Piece{t.piece.from_add, t.piece.chunk, t.piece.start, local}
	rp := Piece{t.piece.from_add, t.piece.chunk, t.piece.start + local, t.piece.len - local}
	tl, tr := t.left, t.right
	give_back(pt, t)
	return merge(tl, mk(pt, lp)), merge(mk(pt, rp), tr)
}

// A table over memory: the wrapper every test and every memory document uses.
pt_init :: proc(original: []u8) -> (pt: Piece_Table, ok: bool) #optional_ok {
	return pt_init_src(src_from_bytes(original))
}

// Not ok, and an empty table, when there is no memory: the caller must not take it for
// an empty text.
pt_init_src :: proc(src: Source) -> (pt: Piece_Table, ok: bool) #optional_ok {
	pt.src = src
	if src.len > 0 {
		if !pt_ready(&pt) {
			pt_destroy(&pt)
			return {}, false
		}
		pt.root = mk(&pt, Piece{false, 0, 0, src.len})
		pt.length = src.len
	}
	return pt, true
}

pt_destroy :: proc(pt: ^Piece_Table) {
	free_tree(pt.root)
	for pt.spare != nil {
		n := pt.spare
		pt.spare = n.right
		free(n)
	}
	pt.spare_n = 0
	for c in pt.add_chunks {delete(c)}
	delete(pt.add_chunks)
}

// Reserve `n` contiguous bytes in the add arena, growing by a new chunk when the
// last one can't hold them. Chunk sizes double up to ADD_CHUNK_MAX so a scratch
// buffer doesn't pay a megabyte for one keystroke; an insert larger than the max
// gets an exact-size chunk of its own, so an insert never spans chunks.
//
// The caller writes into `bytes`, and then puts them in with pt_insert_span: a large
// text needs no copy of its own beside the arena's. Not ok, and nothing taken, when
// there is no memory.
pt_reserve :: proc(pt: ^Piece_Table, n: int) -> (s: Span, bytes: []u8, ok: bool) {
	if n <= 0 {return}
	last := len(pt.add_chunks) - 1
	if last < 0 || pt.add_used + n > len(pt.add_chunks[last]) {
		size := ADD_CHUNK_MIN if last < 0 else min(len(pt.add_chunks[last]) * 2, ADD_CHUNK_MAX)
		c := make([]u8, max(size, n))
		if len(c) < n {return}
		if got, _ := append(&pt.add_chunks, c); got != 1 {
			delete(c)
			return
		}
		pt.add_used = 0
		last += 1
	}
	s = Span{i32(last), pt.add_used, n}
	pt.add_used += n
	return s, pt.add_chunks[last][s.start:s.start + n], true
}

// The last pt_reserve was for an edit that did not happen: its room can be used again.
// Only while no piece names those bytes.
pt_unreserve :: proc(pt: ^Piece_Table, s: Span) {
	last := len(pt.add_chunks) - 1
	if s.len > 0 && int(s.chunk) == last && s.start + s.len == pt.add_used {pt.add_used = s.start}
}

// `bytes` (heap, and the table's from now on) become a chunk of the arena, and `root` a text
// of nothing else, for pt_swap: a whole new text that a worker has written. It cannot fail
// after pt_adopt_ready.
pt_adopt_ready :: proc(pt: ^Piece_Table) -> bool {
	return pt_ready(pt) && reserve(&pt.add_chunks, len(pt.add_chunks) + 1) == nil
}
pt_adopt :: proc(pt: ^Piece_Table, bytes: []u8) -> (root: ^Node) {
	append(&pt.add_chunks, bytes)
	pt.add_used = len(bytes)
	return mk(pt, {true, i32(len(pt.add_chunks) - 1), 0, len(bytes)})
}

pt_len :: proc(pt: ^Piece_Table) -> int {return pt.length}

// Is the text exactly `original`, as pt_init left it? Structural and O(1): one
// piece spanning all of it (or nothing over an empty original). Conservative --
// an edit that happens to restore the bytes in different pieces answers false.
pt_is_original :: proc(pt: ^Piece_Table) -> bool {
	if pt.length != pt.src.len {return false}
	if pt.root == nil {return pt.length == 0}
	r := pt.root
	return r.left == nil && r.right == nil && !r.piece.from_add && r.piece.start == 0 && r.piece.len == pt.src.len
}

// Returns where the bytes went, for a caller that may put them back later with
// pt_insert_span (most ignore it).
//
// TEXT THAT CONTINUES THE LAST INSERT joins its piece: what is typed at one place is
// one node, not one for each character. The tree is copied whole for every undo step
// and every worker's view, and every read walks it, so a node for each character
// made both cost the length of everything typed.
//
// Snapshots and views stay right without knowing of it. They are deep copies, so the
// node that grows is in no other tree, and their own pieces name their own lengths:
// the new bytes lie after all of them. Only a piece that ends where the arena's used
// part ends can grow, and growing moves that end, so no arena byte is ever given to
// two texts (after an undo the restored piece ends before it, and a new piece starts).
//
// Not ok, with nothing changed, when there is no memory.
pt_insert :: proc(pt: ^Piece_Table, pos: int, text: []u8) -> (s: Span, ok: bool) #optional_ok {
	if len(text) == 0 {return {}, true}
	bytes: []u8
	s, bytes, ok = pt_reserve(pt, len(text))
	if !ok {return}
	copy(bytes, text)
	if !pt_insert_span(pt, pos, s) {
		pt_unreserve(pt, s)
		return {}, false
	}
	return s, true
}

// Make the piece that ends at `pos` longer by `n`, when it is one of the add arena that ends
// at `end` in `chunk`, or one of the original that ends at `end`. False, with nothing
// changed, when it is not.
@(private = "file")
grow_piece :: proc(root: ^Node, pos: int, from_add: bool, chunk: i32, end, n: int) -> bool {
	if pos <= 0 {return false}
	// The node that holds byte pos-1.
	t, p := root, pos
	for t != nil {
		lb := subbytes(t.left)
		if p <= lb {
			t = t.left
			continue
		}
		p -= lb
		if p <= t.piece.len {break}
		p -= t.piece.len
		t = t.right
	}
	if t == nil || p != t.piece.len || t.piece.from_add != from_add || (from_add && t.piece.chunk != chunk) || t.piece.start + t.piece.len != end {return false}
	// Its byte count, and that of every node above it.
	last := t
	p = pos
	for t = root; t != last; {
		t.sub += n
		lb := subbytes(t.left)
		if p <= lb {
			t = t.left
		} else {
			p -= lb + t.piece.len
			t = t.right
		}
	}
	last.sub += n
	last.piece.len += n
	return true
}

// The bytes of a span. nil for one that is not inside this table's arena.
pt_span_bytes :: proc(pt: ^Piece_Table, s: Span) -> []u8 {
	if s.chunk < 0 || int(s.chunk) >= len(pt.add_chunks) || s.start < 0 || s.len <= 0 {return nil}
	c := pt.add_chunks[s.chunk]
	if s.start + s.len > len(c) {return nil}
	return c[s.start:s.start + s.len]
}

// Insert bytes that are in the add arena already: one more piece over them, no
// copy, or a longer one when they lie right after the piece before `pos`. Any number of
// pieces may name the same bytes (an undo snapshot's do). False, with nothing changed,
// for a span that is not in the arena, or without memory for a node.
pt_insert_span :: proc(pt: ^Piece_Table, pos: int, s: Span) -> bool {
	add := s.chunk != SPAN_ORIGINAL
	if add ? pt_span_bytes(pt, s) == nil : (s.start < 0 || s.len <= 0 || s.start + s.len > pt.src.len) {return false}
	at := clamp(pos, 0, pt.length)
	if grow_piece(pt.root, at, add, s.chunk, s.start, s.len) {
		pt.length += s.len
		return true
	}
	if !pt_ready(pt, NODES_PER_INSERT) {return false}
	l, r := split(pt, pt.root, at)
	pt.root = merge(merge(l, mk(pt, Piece{add, s.chunk if add else 0, s.start, s.len})), r)
	pt.length += s.len
	return true
}

// The original has `len` bytes now, the old ones and more after them (a file that grew). The
// text is the same as before: pt_insert_span with SPAN_ORIGINAL puts the new ones in it.
pt_grow_src :: proc(pt: ^Piece_Table, len: int) {if pt.src.len < len {pt.src.len = len}}

// False, with nothing changed, without memory for the nodes the cuts need.
pt_delete :: proc(pt: ^Piece_Table, pos, count: int) -> bool {
	p := clamp(pos, 0, pt.length)
	n := min(count, pt.length - p)
	if n <= 0 {return true}
	if !pt_ready(pt, NODES_PER_DELETE) {return false}
	l, m := split(pt, pt.root, p)
	mid, r := split(pt, m, n)
	free_tree(mid)
	pt.root = merge(l, r)
	pt.length -= n
	return true
}

// One src_read per original piece, however many blocks it spans: the source
// walks its own blocks. A short count -- the backend refused (the file changed
// underneath it, an I/O error) -- is zero-filled here and raises pt.fault. So
// pt_read keeps returning the full count, and the many
// callers that ignore the count see no change; the ones that must not trust the
// bytes peek pt_faulted.
@(private = "file")
read_rec :: proc(pt: ^Piece_Table, t: ^Node, pos: int, dst: []u8, d: ^int, stream: bool) {
	if t == nil || d^ >= len(dst) {return}
	lb := subbytes(t.left)
	if pos < lb {
		read_rec(pt, t.left, pos, dst, d, stream)
	}
	if d^ >= len(dst) {return}
	piece_off := max(pos, lb) - lb
	if piece_off < t.piece.len {
		p := t.piece
		take := min(p.len - piece_off, len(dst) - d^)
		dsub := dst[d^:d^ + take]
		if p.from_add {
			copy(dsub, pt.add_chunks[p.chunk][p.start + piece_off:][:take])
		} else if got := src_read(&pt.src, p.start + piece_off, dsub, stream); got < take {
			for i in max(got, 0) ..< take {dsub[i] = 0}
			pt.fault = true
		}
		d^ += take
	}
	if d^ >= len(dst) {return}
	read_rec(pt, t.right, max(pos - lb - t.piece.len, 0), dst, d, stream)
}

// Copy up to len(dst) logical bytes starting at pos into dst; returns bytes copied.
pt_read :: proc(pt: ^Piece_Table, pos: int, dst: []u8) -> int {
	return pt_read_ex(pt, pos, dst, pt.stream)
}

// pt_read with the source's read mode chosen by the caller rather than by the
// table: `stream` bypasses a file source's block cache (see Piece_Table.stream).
pt_read_ex :: proc(pt: ^Piece_Table, pos: int, dst: []u8, stream: bool) -> int {
	if pos < 0 || pos >= pt.length || len(dst) == 0 {
		return 0
	}
	d := 0
	read_rec(pt, pt.root, pos, dst, &d, stream)
	return d
}

// The whole text in one slice. NOT OK MEANS NO MEMORY, and there is no text: a caller
// that writes it somewhere must ask, or it writes an empty one. (A refused read is the
// other way to a wrong text, and pt_faulted tells of it.)
pt_collect :: proc(pt: ^Piece_Table, allocator := context.allocator) -> (text: []u8, ok: bool) #optional_ok {
	out := make([]u8, pt.length, allocator)
	if len(out) != pt.length {return nil, false}
	pt_read(pt, 0, out)
	return out, true
}

// --- undo support: clone/restore the tree (nodes reference the append-only add
// arena, which is never truncated, so a cloned old tree stays valid) ---

// `count` is the nodes made. `ok` turns false, and the copy ends early, without memory.
@(private = "file")
clone :: proc(t: ^Node, count: ^int, ok: ^bool) -> ^Node {
	if t == nil || !ok^ {return nil}
	n := new(Node)
	if n == nil {
		ok^ = false
		return nil
	}
	n^ = t^
	count^ += 1
	n.left = clone(t.left, count, ok)
	n.right = clone(t.right, count, ok)
	return n
}

pt_snapshot :: proc(pt: ^Piece_Table) -> (root: ^Node, ok: bool) #optional_ok {
	root, _, ok = pt_snapshot_counted(pt)
	return
}

// The same, and how many nodes it is: what the snapshot costs. Not ok, and nothing
// kept, when there is no memory for all of it.
pt_snapshot_counted :: proc(pt: ^Piece_Table) -> (root: ^Node, nodes: int, ok: bool) {
	ok = true
	root = clone(pt.root, &nodes, &ok)
	if !ok {
		free_tree(root)
		return nil, 0, false
	}
	return
}

pt_node_count :: proc(root: ^Node) -> int {
	if root == nil {return 0}
	return pt_node_count(root.left) + 1 + pt_node_count(root.right)
}
pt_piece_count :: proc(pt: ^Piece_Table) -> int {return pt_node_count(pt.root)}

// --- a whole new tree, for many edits at once ---
//
// Replace All in a large text: a cut and an insert for each match took the tree apart and
// put it together again a million times, and left two nodes for each match, which every
// later undo step copies. Here the new text is written down from its first byte to its
// last, as parts of the old text (pt_build_old) and new bytes (pt_build_new, and
// pt_build_copy for old bytes that are too few to be a part of their own). New bytes that
// follow each other are one piece. The table is not touched before pt_build_take, so a
// build that is given up (no memory, a refused read) changed nothing.
//
// The nodes go into the tree in the order of the text, so it is made in one pass: `spine`
// is the path from the root along its right side.
Pt_Build :: struct {
	pt:     ^Piece_Table,
	spine:  [dynamic]^Node,
	length: int,
	nodes:  int,
	failed: bool, // no memory: whatever is asked next does nothing
	fault:  bool, // the old text could not be read
	chunks: int, // the arena before the build
	used:   int,
	room:   Span, // what is left of the piece of the arena that is being written
	win:    []u8, // old bytes from `win_at` on, for pt_build_copy
	win_at: int,
	win_n:  int,
}

@(private = "file")
BUILD_WINDOW :: 256 << 10

pt_build_begin :: proc(pt: ^Piece_Table) -> (b: Pt_Build) {
	b.pt = pt
	b.chunks, b.used = len(pt.add_chunks), pt.add_used
	b.win = make([]u8, BUILD_WINDOW)
	b.failed = len(b.win) != BUILD_WINDOW
	return
}

@(private = "file")
build_piece :: proc(b: ^Pt_Build, p: Piece) {
	if b.failed || p.len <= 0 {return}
	if k := len(b.spine); k > 0 {
		// The last node of the text is the last one of the spine.
		q := &b.spine[k - 1].piece
		if q.from_add == p.from_add && (!p.from_add || q.chunk == p.chunk) && q.start + q.len == p.start {
			q.len += p.len
			b.length += p.len
			return
		}
	}
	n := new(Node)
	if n == nil {
		b.failed = true
		return
	}
	n.piece = p
	n.priority = rprio()
	below: ^Node
	for len(b.spine) > 0 && b.spine[len(b.spine) - 1].priority < n.priority {
		below = pop(&b.spine)
		upd(below) // nothing is added under it any more
	}
	n.left = below
	if k := len(b.spine); k > 0 {b.spine[k - 1].right = n}
	if got, _ := append(&b.spine, n); got != 1 {
		// Not in the spine: hang it where pt_build_drop finds it.
		if len(b.spine) == 0 {free_tree(n)}
		b.failed = true
		return
	}
	b.length += p.len
	b.nodes += 1
}

// `n` old bytes from `at` on stay where they are.
pt_build_old :: proc(b: ^Pt_Build, at, n: int) {
	walk :: proc(b: ^Pt_Build, t: ^Node, from, to: int) {
		if t == nil || from >= to || b.failed {return}
		lb := subbytes(t.left)
		if from < lb {walk(b, t.left, from, min(to, lb))}
		p := t.piece
		if lo, hi := max(from, lb), min(to, lb + p.len); lo < hi {
			p.start += lo - lb
			p.len = hi - lo
			build_piece(b, p)
		}
		if after := lb + t.piece.len; to > after {walk(b, t.right, max(from - after, 0), to - after)}
	}
	walk(b, b.pt.root, at, at + n)
}

// New bytes. They are written into the arena, one chunk of it at a time.
pt_build_new :: proc(b: ^Pt_Build, text: []u8) {
	text := text
	for len(text) > 0 && !b.failed {
		if b.room.len == 0 {
			// The rest of the last chunk, or a whole new one.
			pt := b.pt
			n := ADD_CHUNK_MIN
			if k := len(pt.add_chunks); k > 0 {
				size := len(pt.add_chunks[k - 1])
				n = size - pt.add_used if pt.add_used < size else min(2 * size, ADD_CHUNK_MAX)
			}
			s, _, ok := pt_reserve(pt, n)
			if !ok {
				b.failed = true
				return
			}
			b.room = s
		}
		k := min(len(text), b.room.len)
		copy(b.pt.add_chunks[b.room.chunk][b.room.start:][:k], text[:k])
		build_piece(b, {true, b.room.chunk, b.room.start, k})
		b.room.start += k
		b.room.len -= k
		text = text[k:]
	}
}

// New bytes that stand at many places of the new text (a letter typed at a thousand carets): once
// in the arena, and a part of the text at each place. Before the first pt_build_new. What is
// typed next at the same places lies right behind them, so those parts only get longer.
pt_build_share :: proc(b: ^Pt_Build, text: []u8) -> (s: Span) {
	bytes: []u8
	ok: bool
	s, bytes, ok = pt_reserve(b.pt, len(text))
	if !ok {b.failed = true}
	copy(bytes, text)
	return
}
pt_build_span :: proc(b: ^Pt_Build, s: Span) {build_piece(b, {true, s.chunk, s.start, s.len})}

// Old bytes, written again as new ones. `at` only goes up from call to call.
pt_build_copy :: proc(b: ^Pt_Build, at, n: int) {
	at, n := at, n
	for n > 0 && !b.failed && !b.fault {
		if at < b.win_at || at >= b.win_at + b.win_n {
			had := b.pt.fault
			b.pt.fault = false
			b.win_at = at
			b.win_n = pt_read_ex(b.pt, at, b.win, true)
			b.fault = b.pt.fault || b.win_n == 0
			b.pt.fault = b.pt.fault || had
			if b.fault {return}
		}
		k := min(n, b.win_at + b.win_n - at)
		pt_build_new(b, b.win[at - b.win_at:][:k])
		at += k
		n -= k
	}
}

// The new tree, for pt_swap. Not ok, and all of it is given back, when something failed.
pt_build_take :: proc(b: ^Pt_Build) -> (root: ^Node, length: int, ok: bool) {
	if b.failed || b.fault {
		pt_build_drop(b)
		return
	}
	for len(b.spine) > 0 {
		root = pop(&b.spine)
		upd(root)
	}
	length = b.length
	pt_unreserve(b.pt, b.room)
	delete(b.spine)
	delete(b.win)
	b^ = {}
	return root, length, true
}

// Give the build up. The table and its arena are as they were before it.
pt_build_drop :: proc(b: ^Pt_Build) {
	if b.pt == nil {return}
	if len(b.spine) > 0 {free_tree(b.spine[0])}
	delete(b.spine)
	delete(b.win)
	for len(b.pt.add_chunks) > b.chunks {delete(pop(&b.pt.add_chunks))}
	b.pt.add_used = b.used
	b^ = {}
}

// Give back the chunks of the arena that no text names any more: not this table's, not one of
// `roots` (the undo history), and not one of `spans`. The place of a chunk in the list
// stays, because pieces name chunks by it, and the last one stays, because it is being
// filled. NO WORKER MAY READ A VIEW of this table meanwhile: a view names chunks too.
pt_arena_sweep :: proc(pt: ^Piece_Table, roots: []^Node, spans: []Span) -> (freed: int) {
	used := make([]bool, len(pt.add_chunks), context.temp_allocator)
	if len(used) != len(pt.add_chunks) {return} // no memory to find out: later
	mark :: proc(n: ^Node, used: []bool) {
		if n == nil {return}
		if n.piece.from_add {used[n.piece.chunk] = true}
		mark(n.left, used)
		mark(n.right, used)
	}
	mark(pt.root, used)
	for r in roots {mark(r, used)}
	for s in spans {used[s.chunk] = true}
	for i in 0 ..< len(used) - 1 {
		if used[i] || len(pt.add_chunks[i]) == 0 {continue}
		freed += len(pt.add_chunks[i])
		delete(pt.add_chunks[i])
		pt.add_chunks[i] = nil
	}
	return
}

pt_arena_bytes :: proc(pt: ^Piece_Table) -> (n: int) {
	for c in pt.add_chunks {n += len(c)}
	return
}

// --- worker views ---

// An immutable read-only view of the buffer as it is right now, safe to hand to
// another thread and to keep reading while the main thread edits. Cloning the
// tree is not sufficient on its own: pieces name bytes in `src` and in the
// add chunks, and readers reach the chunks *through* the header array, which
// reallocs when a chunk is added. So the view copies the tree and the headers —
// both proportional to piece/chunk count, never to file size — while the bytes
// themselves are aliased, because neither the source nor a chunk ever moves.
// The Source is copied by value: a slice, or a backend pointer plus a length,
// whose content never changes (a file source's cache is internal to it).
//
// The view therefore stays valid across any number of edits. It does NOT survive
// pt_destroy (frees the chunks) or the owning document closing its file source; a worker holding one must be canceled
// and joined before any of those.
//
// Views are for workers, so `stream` defaults to true: a worker's sequential
// scan must not go through the main thread's block cache (which is not thread
// safe, and which it would flush).
//
// Not ok, and an empty view, when there is no memory.
pt_view :: proc(pt: ^Piece_Table, allocator := context.allocator, stream := true) -> (v: Piece_Table, ok: bool) #optional_ok {
	v.src = pt.src
	v.stream = stream
	v.add_chunks = make([dynamic][]u8, len(pt.add_chunks), allocator)
	if len(v.add_chunks) != len(pt.add_chunks) {return}
	copy(v.add_chunks[:], pt.add_chunks[:])
	v.add_used = pt.add_used
	v.root, ok = pt_snapshot(pt)
	if !ok {
		delete(v.add_chunks)
		v.add_chunks = nil
		return
	}
	v.length = pt.length
	return
}

// Free a view. Releases only what pt_view allocated — the cloned tree and the
// header array — never the chunks or the source, which the document owns.
pt_view_destroy :: proc(v: ^Piece_Table) {
	free_tree(v.root)
	delete(v.add_chunks)
	v.root = nil
	v.length = 0
}

// Replace the tree with `root` (takes ownership), freeing the old one.
pt_restore :: proc(pt: ^Piece_Table, root: ^Node, length: int) {
	// The new tree in place first, the old one freed after: at no point does
	// pt.root name freed nodes (the crash journal reads it from another thread).
	old, _ := pt_swap(pt, root, length)
	free_tree(old)
}

// The same, but the old tree goes to the caller: an undo keeps it for its redo, with
// no copy, so it cannot fail for want of memory.
pt_swap :: proc(pt: ^Piece_Table, root: ^Node, length: int) -> (old: ^Node, old_length: int) {
	old, old_length = pt.root, pt.length
	pt.root = root
	pt.length = length
	return
}

pt_free_node_tree :: proc(root: ^Node) {free_tree(root)}

// --- line navigation over the buffer (chunked scans via pt_read) ---
//
// A REFUSED READ. A file source that refuses a range (the file changed on disk,
// an I/O error) reads back as zeros with pt.fault raised (read_rec). Zeros hold
// no '\n' and are not blank, so a scanner that ignored the flag walked over them
// and answered with a confident wrong position: an earlier line start, offset 0,
// a newline past the zeros, a NUL taken for content. Every scanner below checks
// the flag after each read and stops at the first refused chunk, reporting
// "unknown" (exact/known = false) with a FLOOR:
//
//   - a backward scan returns the refused chunk's HIGH end: every byte from
//     there up to `pos` was really read and holds no newline, so the true answer
//     is at or below it;
//   - a forward scan returns the refused chunk's LOW end: every byte from `pos`
//     up to there was really read, so the true answer is at or above it.
//
// The scanner cannot tell where inside the chunk the zeros begin, so the floor is
// chunk-grained. The one-result forms return the same floor: never 0 and never
// pt.length unless that is what was read. A COMMAND that edits or selects from
// the answer must use a two-result form and refuse on unknown; a VIEW may draw
// one frame from the floor (doc_fault_pending reloads right after).
//
// The flag is PEEKED, never taken: the frame's recovery must still see it. A
// flag raised before the scan (by an earlier read this frame) is set aside for
// the scan and put back after it, so the scan answers for its own reads only and
// a clean scan stays exact.

@(private = "file")
SCAN_BUF :: 4096

// Set aside an earlier fault so the scan sees only its own reads; scan_end puts
// it back. Without this, one refused read anywhere would make every later scan in
// the frame unknown, and a refused scan could not tell it was refused.
@(private = "file")
scan_begin :: proc(pt: ^Piece_Table) -> (had: bool) {
	had = pt.fault
	pt.fault = false
	return
}

@(private = "file")
scan_end :: proc(pt: ^Piece_Table, had: bool) {pt.fault = pt.fault || had}

// The start of the line holding `pos`; `known` is false when a read was refused,
// and `start` is then the floor described above.
pt_line_start_ex :: proc(pt: ^Piece_Table, pos: int) -> (start: int, known: bool) {
	had := scan_begin(pt)
	defer scan_end(pt, had)
	buf: [SCAN_BUF]u8
	q := clamp(pos, 0, pt.length)
	for q > 0 {
		chunk := min(len(buf), q)
		s := q - chunk
		pt_read(pt, s, buf[:chunk])
		if pt.fault {return q, false}
		for k := chunk - 1; k >= 0; k -= 1 {
			if buf[k] == '\n' {
				return s + k + 1, true
			}
		}
		q = s
	}
	return 0, true
}

pt_line_start :: proc(pt: ^Piece_Table, pos: int) -> int {
	s, _ := pt_line_start_ex(pt, pos)
	return s
}

// The '\n' ending the line holding `pos`, or pt.length; `known` is false when a
// read was refused, and `end` is then the floor described above. A refused tail
// costs one chunk, not a walk to the buffer end.
pt_line_end_ex :: proc(pt: ^Piece_Table, pos: int) -> (end: int, known: bool) {
	had := scan_begin(pt)
	defer scan_end(pt, had)
	buf: [SCAN_BUF]u8
	p := clamp(pos, 0, pt.length)
	for p < pt.length {
		n := pt_read(pt, p, buf[:])
		if pt.fault {return p, false}
		for k in 0 ..< n {
			if buf[k] == '\n' {
				return p + k, true
			}
		}
		p += n
	}
	return pt.length, true
}

pt_line_end :: proc(pt: ^Piece_Table, pos: int) -> int {
	e, _ := pt_line_end_ex(pt, pos)
	return e
}

// Like pt_line_end but scans at most `cap` bytes; if no '\n' is found within
// cap, returns pos+cap (a synthetic break). Keeps per-frame work bounded on
// pathologically long lines (multi-GB single-line files).
//
// `exact` is true only when `end` is a real line end: a '\n', or the buffer
// end. It is false at the synthetic cap break and on a refused read (where `end`
// is the floor described above). A caller that edits from the answer uses this
// form and refuses on false; draw and hit-test code uses pt_line_end_cap, which
// returns the same `end`.
pt_line_end_cap_ex :: proc(pt: ^Piece_Table, pos, cap: int) -> (end: int, exact: bool) {
	had := scan_begin(pt)
	defer scan_end(pt, had)
	buf: [SCAN_BUF]u8
	p := clamp(pos, 0, pt.length)
	limit := min(pt.length, p + cap)
	for p < limit {
		n := pt_read(pt, p, buf[:min(len(buf), limit - p)])
		if pt.fault {return p, false}
		if n == 0 {
			break
		}
		for k in 0 ..< n {
			if buf[k] == '\n' {
				return p + k, true
			}
		}
		p += n
	}
	return limit, limit >= pt.length
}

pt_line_end_cap :: proc(pt: ^Piece_Table, pos, cap: int) -> int {
	e, _ := pt_line_end_cap_ex(pt, pos, cap)
	return e
}

// Visible end of the row [start, end): excludes a trailing CR that is part of a
// CRLF break. `line_end` must be false at a wrap point, where a CR is ordinary
// content rather than half a line terminator.
//
// This is the single definition of where a rendered row's content stops. It used
// to exist only inside the text draw, so the caret, the selection, the wrap
// budget and the column readout each measured one cell too far on every CRLF
// line — a phantom cell with no glyph, because CR draws nothing while the pen
// still advances.
pt_row_vis_end :: proc(pt: ^Piece_Table, start, end: int, line_end: bool) -> int {
	if end <= start || !line_end {return end}
	// Only a CR that is genuinely half of a CRLF pair is excluded. `line_end` is
	// also true when a row ends at EOF and at a synthetic RENDER_LINE_CAP
	// boundary, where a trailing CR is ordinary content: stripping it there made
	// the caret and the click stop at one offset while Ctrl+End reached another —
	// the same two-consumers-disagree bug this helper exists to remove.
	if end >= pt.length {return end} // ends at EOF: nothing follows the CR
	b: [2]u8
	if pt_read(pt, end - 1, b[:]) == 2 && b[0] == '\r' && b[1] == '\n' {return end - 1}
	return end
}

// True when a CRLF pair begins at byte offset `at` (pt[at]=='\r' && pt[at+1]==
// '\n'). The single test for "is this the start of a two-byte line break" --
// doc.odin had this as four independent inline byte-pair checks (both arrow
// keys, and two more that were missing it entirely: Delete and Backspace each
// removed one byte of the pair and left the other, and a click-clamped
// double-click could select the CR as if it were content). One rule, one test.
pt_crlf_at :: proc(pt: ^Piece_Table, at: int) -> bool {
	if at < 0 || at + 1 >= pt.length {return false}
	b: [2]u8
	return pt_read(pt, at, b[:]) == 2 && b[0] == '\r' && b[1] == '\n'
}

// pt_line_start, bounded, mirroring pt_line_end_cap. `exact` is false when the
// cap was reached without finding a newline, or when a read was refused (the
// floor is then the refused chunk's high end; see the block comment above
// pt_line_start_ex). Either way the returned offset is a scan floor rather than
// a real line start, and the caller must not present a column derived from it
// as fact or edit from it.
//
// Needed because pt_line_start scans backward to the previous newline with no
// bound: on a minified JSON or a single-line log with the caret near the end,
// one call walks the whole document, and the status bar made that call every
// frame.
pt_line_start_cap :: proc(pt: ^Piece_Table, pos, cap: int) -> (start: int, exact: bool) {
	had := scan_begin(pt)
	defer scan_end(pt, had)
	buf: [SCAN_BUF]u8
	q := clamp(pos, 0, pt.length)
	floor := max(0, q - cap)
	for q > floor {
		chunk := min(len(buf), q - floor)
		s := q - chunk
		pt_read(pt, s, buf[:chunk])
		if pt.fault {return q, false}
		for k := chunk - 1; k >= 0; k -= 1 {
			if buf[k] == '\n' {
				return s + k + 1, true
			}
		}
		q = s
	}
	// Reaching offset 0 is a real line start; stopping at the cap is not.
	return floor, floor == 0
}

// A byte that a row can consist entirely of and still be blank. ASCII only, and
// deliberately: a NBSP (U+00A0) or an ideographic space is a character someone
// typed, and a row of them is content by any reading a user would recognize --
// "the row looks empty" is not the rule, "the row holds nothing but layout
// whitespace" is. CR and LF are in the set because a blank row IS its terminator
// and nothing else.
@(private = "file")
blank_byte :: proc(b: u8) -> bool {
	return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '\v' || b == '\f'
}

// The end of the last row that holds any non-blank byte, INCLUDING that row's
// terminator -- i.e. where a select-all should stop if it is not to swallow a
// run of trailing blank rows. Scans backward at most `cap` bytes from the buffer
// end; `exact` is false when the cap was reached without finding content, or
// when a read was refused (zeros are not blank, so a refused range would read as
// content), and `end` is then pt.length so an unguarded caller still gets
// today's whole-buffer behavior rather than a selection stopping mid-tail.
//
// THREE THINGS THIS IS NOT, each of which is a wrong implementation someone
// reaches for first:
//
//  1. It is not a backward whitespace trim. The trailing spaces of
//     "alpha\nbeta   " are content on a content row; trimming to the last
//     non-whitespace BYTE drops three bytes the user typed. The last non-blank
//     byte only identifies the ROW; the answer is that row's end.
//  2. It is not a forward scan for the first blank row. "one\n\ntwo\n\n\n" has a
//     blank row at offset 4 that sits BETWEEN two paragraphs and is content; a
//     forward scan stops there and loses the second paragraph. The rule is about
//     position relative to the last content, not about blankness.
//  3. It does not stop at the last content byte. The terminator of the last
//     content row is included -- both bytes of a CRLF -- so a copy of an
//     ordinary newline-terminated file is byte-identical to what it was before
//     this existed, and only a file with a RUN of trailing blanks changes at all.
//
// Bounded because the scan is backward from the end with nothing else to stop
// it: a multi-GB log whose tail is blank would walk the whole buffer on the
// input thread, inside a keystroke, with no way for the caller to tell it had
// been truncated. That is the project notes Shape A, the shape this
// codebase has produced eight times, and `exact` is the confession that shape
// always lacked.
pt_content_end_cap :: proc(pt: ^Piece_Table, cap: int) -> (end: int, exact: bool) {
	had := scan_begin(pt)
	defer scan_end(pt, had)
	buf: [SCAN_BUF]u8
	q := pt.length
	floor := max(0, q - cap) // max(): a zero or negative cap must not go below 0
	// Absolute offset of the nearest '\n' seen ABOVE the scan head, or -1. The
	// scan runs strictly backward, so each newline it meets is at a lower offset
	// than the last one it recorded -- which makes the most recent record the
	// FIRST newline after wherever the head now is, and therefore the terminator
	// of the content row the moment the head lands on content. Absolute, not an
	// index into `buf`: the terminator and the content byte routinely land in
	// different 4096-byte chunks (any blank tail longer than one chunk), and a
	// chunk-relative index is re-based by every read.
	nl := -1
	for q > floor {
		chunk := min(len(buf), q - floor)
		s := q - chunk
		pt_read(pt, s, buf[:chunk])
		if pt.fault {return pt.length, false}
		for k := chunk - 1; k >= 0; k -= 1 {
			b := buf[k]
			if b == '\n' {
				nl = s + k
				continue // a newline is blank too; the record above is the point
			}
			if !blank_byte(b) {
				// Content at s+k. Its row ends at the first newline above it, or
				// at the buffer end when the last content row is unterminated.
				return nl + 1 if nl >= 0 else pt.length, true
			}
		}
		q = s
	}
	// Nothing but blanks in everything scanned. Two very different reasons, and
	// the whole point of `exact` is to keep them apart:
	//   floor == 0 -- the scan saw the ENTIRE buffer, so the document really is
	//     all blank, and the answer is the whole buffer (the owner's decision 3: a
	//     select-all there must not visibly do nothing). That is a fact.
	//   floor  > 0 -- the cap ran out first. The same value is returned, but it
	//     is a fallback, not a finding, and a caller that wants to say "trimmed"
	//     in the UI must not say it here.
	return pt.length, floor == 0
}

// The start of the line after the one holding `pos`, or pt.length. On a refused
// read `known` is false and the value is one past pt_line_end_ex's floor: the
// next line starts no earlier than that.
pt_next_line_start_ex :: proc(pt: ^Piece_Table, pos: int) -> (next: int, known: bool) {
	e, k := pt_line_end_ex(pt, pos)
	return e + 1 if e < pt.length else pt.length, k
}

pt_next_line_start :: proc(pt: ^Piece_Table, pos: int) -> int {
	n, _ := pt_next_line_start_ex(pt, pos)
	return n
}

// The start of the line before the one holding `pos` (0 on the first line). On
// a refused read `known` is false and the value is pt_line_start_ex's floor for
// whichever of the two scans was refused.
pt_prev_line_start_ex :: proc(pt: ^Piece_Table, pos: int) -> (prev: int, known: bool) {
	ls, k := pt_line_start_ex(pt, pos)
	if !k {return ls, false}
	if ls == 0 {return 0, true}
	return pt_line_start_ex(pt, ls - 1)
}

pt_prev_line_start :: proc(pt: ^Piece_Table, pos: int) -> int {
	p, _ := pt_prev_line_start_ex(pt, pos)
	return p
}
