// Layer: program -- THE OWNER OF A SEARCH'S RESULTS: every match, and every line that has
// one, however many there are.
//
// A search used to keep four numbers for each match, in arrays that held 100,000 of them.
// In a log of several GB that was the first percent of the lines, and the newest ones were
// not in the filter.
//
// WHAT IS KEPT. The matches lie in PIECES, in the order of the text. A piece is the matches
// of at most STORE_SPAN bytes. It keeps the state in which the scan came to its first
// match, and how many matches and lines are in it and before it. What it holds is then
// known in one of two ways:
//
//   - few matches: they are written into it, each as the distance from the one before;
//   - many: only the count is kept, and the piece is SEARCHED AGAIN when somebody asks for
//     one of them, by the same code, from the same state, for the same number of matches.
//     So the answer is the same one. That is one block of the text, which a view that
//     shows those lines reads anyway.
//
// So the results take less than a hundredth of the text's size: 4 MB for the 11 million
// matching lines of a log of 1 GB, where four numbers for each match would take 350 MB. Only a
// search that matches nearly every character takes more, about 3 % (findstoreperf). A text of at most STORE_KEEP_TEXT writes all of its matches down.
//
// WHO MAY DO WHAT. One thread writes, and only at the end: a published piece is not changed
// and does not move, because the pieces lie in blocks that are never made larger. The main
// thread reads the pieces below the count that it took last (Match_View), so what it sees
// changes once a frame, in find_merge. store_trim takes pieces away, and only when no
// worker runs.
//
// NOBODY ELSE KNOWS HOW A MATCH IS KEPT. The readers ask for a match by its number, for a
// line by its number, or for the first one from an offset on, and they get numbers, never
// a place in memory. `ok` is false when the piece could not be read again: the file changed
// on disk, or the text was edited and the search has not started again yet. Then nothing is
// drawn or done for that match in this frame, and the next one has a new search.
package main

import "base:intrinsics"
import base "src:base"

// The bytes that one piece covers: a block of a file source, and what it costs at most to
// read one match again.
STORE_SPAN :: 64 << 10
// The most matches in a piece. In a text where every byte matches, a piece is this long.
STORE_PIECE_MAX :: 8 << 10
// A piece with no more than this many has them written down.
STORE_KEEP_N :: 64
// A text no longer than this has all of its matches written down. A variable for the tests.
STORE_KEEP_TEXT :: 2 << 20
store_keep_text := STORE_KEEP_TEXT
// What a regex may cost in one piece, in ops of the machine: past this the piece ends, when
// it has enough matches to be searched again. One that costs more than twice this has its
// matches written down, however many they are.
STORE_WORK :: 1 << 17

@(private = "file")
STORE_SLOTS :: 64
@(private = "file")
STORE_BLOCK0 :: 32 // pieces in the first block; each one after it holds twice as many
@(private = "file")
STORE_BLOCKS :: 40

// What was searched for. The store has its own copy of the text: the field, and the search
// that made the store, can have moved on while its results are still on the screen.
Scan_Spec :: struct {
	query:                        []u8,
	regex, case_sens, whole_word: bool,
	// The filter's hidden texts: no match is in a line that holds one of them. nil: none.
	// Find.hide owns it, and lets go of it only when no search and no store has it.
	hidden:                       ^base.Text_Set,
	// Nothing is searched for: each line that is not hidden has one match of no length at
	// its start.
	lines:                        bool,
}

// A line that has a match. `row` is the row it is on when the filter shows the lines around
// each match too (FILTER_CONTEXT_LINES).
Store_Line :: struct {
	ls, no, row: int,
}

Store_Match :: struct {
	at, len: int,
}

@(private = "file")
Match_Piece :: struct {
	at:    Scan_State, // the scan as it was at the first match; at.n matches are before it
	n:     int, // matches
	line0: int, // lines before the piece...
	lines: int, // ...and the ones that begin in it
	line:  Store_Line, // the last line before it
	last:  int, // where its last match starts; the first one starts at at.pos
	mask:  u64, // which 1 KB parts of STORE_SPAN a match starts in
	data:  []u8, // the matches, or nil: search again
}
#assert(STORE_SPAN / 64 == 1 << 10)

// A piece's matches and lines, for the reader. Main thread only.
Store_Slot :: struct {
	key: int, // piece + 1, 0 = empty
	gen: u64,
	m:   [dynamic]Store_Match,
	l:   [dynamic]Store_Line,
}

Match_Store :: struct {
	spec:   Scan_Spec,
	total:  int, // the length of the text that was searched
	fixed:  int, // a literal's matches all have this length; -1: they differ
	blocks: [STORE_BLOCKS][^]Match_Piece,
	np:     int, // atomic: pieces published
	full:   bool, // atomic: there was no memory for the next one
	// The writer's.
	arena:  [dynamic][]u8, // what `data` points into: chunks that never move
	used:   int, // of the last chunk
	open:   Store_Open,
	line:   Store_Line, // the last line that had a match
	lines:  int,
	// The reader's.
	gen:    u64, // pieces were taken away: what a slot holds is not theirs any more
	slots:  ^[STORE_SLOTS]Store_Slot,
}

// The piece that is being filled.
@(private = "file")
Store_Open :: struct {
	using p: Match_Piece,
	cost:    int, // ops it takes to find its matches again
	work:    int, // Machine.work after the last of them
	prev:    int, // offset of the last one
	prev_no: int,
	buf:     [dynamic]u8,
}

// What the main thread shows: the first `np` pieces, with the number of matches and lines
// in them. Zero: nothing.
Match_View :: struct {
	st:           ^Match_Store,
	np, n, lines: int,
}

// --- pieces -----------------------------------------------------------------------------

@(private = "file")
store_place :: #force_inline proc(i: int) -> (block, k: int) {
	block = 63 - int(intrinsics.count_leading_zeros(u64(i / STORE_BLOCK0 + 1)))
	return block, i - STORE_BLOCK0 * (1 << uint(block) - 1)
}

@(private = "file")
store_piece :: #force_inline proc(st: ^Match_Store, i: int) -> ^Match_Piece {
	b, k := store_place(i)
	return &st.blocks[b][k]
}

store_new :: proc(spec: Scan_Spec, total: int) -> ^Match_Store {
	st := new(Match_Store)
	if st == nil {return nil}
	st.spec = spec
	st.spec.query = make([]u8, len(spec.query))
	if len(st.spec.query) != len(spec.query) {
		free(st)
		return nil
	}
	copy(st.spec.query, spec.query)
	st.total = total
	st.fixed = -1
	if !spec.regex { // a letter's two forms can differ in length
		t, ok := base.fold_text_make(spec.query, !spec.case_sens)
		if ok {st.fixed = t.fixed}
		base.fold_text_free(&t)
	}
	return st
}

// No worker may write to it any more.
store_free :: proc(st: ^Match_Store) {
	if st == nil {return}
	for b in st.blocks {if b != nil {free(b)}}
	for c in st.arena {delete(c)}
	delete(st.arena)
	delete(st.open.buf)
	delete(st.spec.query)
	if st.slots != nil {
		for &s in st.slots {store_slot_free(&s)}
		free(st.slots)
	}
	free(st)
}

@(private = "file")
store_slot_free :: proc(s: ^Store_Slot) {
	delete(s.m)
	delete(s.l)
	s^ = {}
}

// Bytes that the results take, without what the reader keeps for a while (store_slots_bytes).
store_bytes :: proc(st: ^Match_Store) -> (n: int) {
	if st == nil {return 0}
	n = size_of(Match_Store) + cap(st.open.buf)
	for b, i in st.blocks {if b != nil {n += (STORE_BLOCK0 << uint(i)) * size_of(Match_Piece)}}
	for c in st.arena {n += len(c)}
	return
}

store_slots_bytes :: proc(st: ^Match_Store) -> (n: int) {
	if st == nil || st.slots == nil {return 0}
	for s in st.slots {n += cap(s.m) * size_of(Store_Match) + cap(s.l) * size_of(Store_Line)}
	return
}

store_view :: proc(st: ^Match_Store) -> (v: Match_View) {
	if st == nil {return}
	v.st, v.np = st, intrinsics.atomic_load(&st.np)
	if v.np > 0 {
		p := store_piece(st, v.np - 1)
		v.n, v.lines = p.at.n + p.n, p.line0 + p.lines
	}
	return
}

// --- the writer --------------------------------------------------------------------------

// A line's row when the lines around each match show too: the one before it, that one's
// neighbors and its own, or a row that stands for the lines between. `gone`: how many of those
// neighbors are hidden lines, which are no rows (near_gone).
@(private = "file")
store_line_row :: #force_inline proc(prev: Store_Line, first: bool, no, gone: int) -> int {
	if first {return min(FILTER_CONTEXT_LINES, no - 1) - gone}
	d := no - prev.no - 1
	return prev.row + 1 - gone + (d if d <= 2 * FILTER_CONTEXT_LINES else 2 * FILTER_CONTEXT_LINES + 1)
}

@(private = "file")
put_number :: #force_inline proc(b: []u8, n: ^int, v: int) {
	v := u64(v)
	for v >= 0x80 {
		b[n^] = u8(v) | 0x80
		n^ += 1
		v >>= 7
	}
	b[n^] = u8(v)
	n^ += 1
}
// The most bytes that one match takes: five numbers of up to ten bytes.
@(private = "file")
STORE_MATCH_BYTES :: 50

@(private = "file")
get_number :: #force_inline proc(b: []u8, i: ^int) -> int {
	v, shift := u64(0), uint(0)
	for i^ < len(b) {
		c := b[i^]
		i^ += 1
		v |= u64(c & 0x7F) << shift
		if c < 0x80 {break}
		shift += 7
	}
	return int(v)
}

// The next match, [at.pos, at.pos + length), in line `no`, which starts at `ls`. `at` is
// the state from which the scan finds it as the next one. `find`: what the search for it
// alone cost, and `work` what the scan has cost so far (Machine.work). `gone`: for a line that
// has no match yet, near_gone. False: no memory.
store_put :: proc(st: ^Match_Store, at: Scan_State, length, ls, no: int, find := 0, work := 0, gone := 0) -> bool {
	o := &st.open
	m := at.pos
	if o.n > 0 && (m - o.at.pos >= STORE_SPAN || o.n >= STORE_PIECE_MAX || o.n >= STORE_KEEP_N && o.cost >= STORE_WORK) {
		if !store_flush(st) {return false}
	}
	if o.n == 0 {
		buf := o.buf
		clear(&buf)
		o^ = {buf = buf, cost = find, prev = m, prev_no = st.line.no}
		o.at, o.line, o.line0 = at, st.line, st.lines
	} else {
		o.cost += work - o.work
	}
	o.work = work
	n := len(o.buf)
	if cap(o.buf) - n < STORE_MATCH_BYTES && reserve(&o.buf, max(2 * cap(o.buf), 1 << 10)) != nil {
		intrinsics.atomic_store(&st.full, true)
		return false
	}
	non_zero_resize(&o.buf, n + STORE_MATCH_BYTES)
	new_line := st.lines == 0 || ls != st.line.ls
	put_number(o.buf[:], &n, (m - o.prev) << 1 | (1 if new_line else 0))
	if st.fixed < 0 {put_number(o.buf[:], &n, length)}
	if new_line {
		put_number(o.buf[:], &n, m - ls)
		put_number(o.buf[:], &n, no - o.prev_no)
		if st.spec.hidden != nil {put_number(o.buf[:], &n, gone)}
		o.prev_no = no
		st.line = {ls, no, store_line_row(st.line, st.lines == 0, no, gone)}
		st.lines += 1
		o.lines += 1
	}
	resize(&o.buf, n)
	o.prev, o.last = m, m
	o.mask |= 1 << uint((m - o.at.pos) >> 10)
	o.n += 1
	return true
}

// Publish what was put so far. False: no memory, and nothing more can be put.
store_flush :: proc(st: ^Match_Store) -> bool {
	o := &st.open
	if intrinsics.atomic_load(&st.full) {return false}
	if o.n == 0 {return true}
	refuse :: proc(st: ^Match_Store) -> bool {
		intrinsics.atomic_store(&st.full, true)
		return false
	}
	np := st.np
	b, k := store_place(np)
	if st.blocks[b] == nil {
		st.blocks[b] = make([^]Match_Piece, STORE_BLOCK0 << uint(b))
		if st.blocks[b] == nil {return refuse(st)}
	}
	p := o.p
	if st.total <= store_keep_text || o.n <= STORE_KEEP_N || o.cost > 2 * STORE_WORK {
		n := len(o.buf)
		c := len(st.arena) - 1
		if c < 0 || st.used + n > len(st.arena[c]) {
			size := 1 << 10 if c < 0 else min(2 * len(st.arena[c]), 1 << 20)
			chunk := make([]u8, max(size, n))
			if len(chunk) < n {return refuse(st)}
			if got, _ := append(&st.arena, chunk); got != 1 {
				delete(chunk)
				return refuse(st)
			}
			st.used = 0
			c += 1
		}
		p.data = st.arena[c][st.used:][:n]
		copy(p.data, o.buf[:])
		st.used += n
	}
	st.blocks[b][k] = p
	intrinsics.atomic_store(&st.np, np + 1)
	o.n = 0
	return true
}

// The text changed, and everything below `ls`, the start of a line, is as it was. Take
// away what has to be searched again, and give the state to go on from. The last piece goes
// too while it is short, so a file that grows by a line at a time does not get a piece for
// each line. No worker may run.
store_trim :: proc(st: ^Match_Store, ls: int, from: Scan_State) -> Scan_State {
	from := from
	st.open.n = 0
	for np := st.np; np > 0; np -= 1 {
		p := store_piece(st, np - 1)
		if p.last < ls && ls - p.at.pos >= STORE_SPAN {break}
		if p.at.pos < ls {from = p.at} else {from.n, from.nlines = p.at.n, p.at.nlines} // in the line at `ls`
		st.line, st.lines = p.line, p.line0
		if c := len(st.arena) - 1; c >= 0 && len(p.data) > 0 {
			// Its room is the last that was taken, or lies in a chunk before.
			at := int(uintptr(raw_data(p.data))) - int(uintptr(raw_data(st.arena[c])))
			if at >= 0 && at + len(p.data) == st.used {st.used = at}
		}
		st.np = np - 1
		st.gen += 1
		if p.at.pos < ls {break}
	}
	return from
}

// --- the reader ----------------------------------------------------------------------------

store_slot_clear :: proc(s: ^Store_Slot) {
	clear(&s.m)
	clear(&s.l)
}

// The line before the one at `ls`, and whether that one is new.
store_slot_line :: proc(s: ^Store_Slot, before: Store_Line, line0, ls: int) -> (prev: Store_Line, first, new_line: bool) {
	prev = s.l[len(s.l) - 1] if len(s.l) > 0 else before
	first = line0 == 0 && len(s.l) == 0
	return prev, first, first || ls != prev.ls
}

// One match of a piece that is searched again. False when it was the last one (`want`), or
// there is no memory.
store_slot_add :: proc(s: ^Store_Slot, before: Store_Line, line0, want, at, length, ls, no, gone: int) -> bool {
	prev, first, new_line := store_slot_line(s, before, line0, ls)
	if new_line {
		if n, _ := append(&s.l, Store_Line{ls, no, store_line_row(prev, first, no, gone)}); n != 1 {return false}
	}
	n, _ := append(&s.m, Store_Match{at, length})
	return n == 1 && len(s.m) < want
}

@(private = "file")
store_read :: proc(doc: ^Document, st: ^Match_Store, i: int, s: ^Store_Slot, stream: bool) -> bool {
	p := store_piece(st, i)
	store_slot_clear(s)
	if p.data != nil {
		if reserve(&s.m, p.n) != nil || reserve(&s.l, p.lines) != nil {return false}
		at, line, k := p.at.pos, p.line, 0
		for _ in 0 ..< p.n {
			v := get_number(p.data, &k)
			at += v >> 1
			n := st.fixed if st.fixed >= 0 else get_number(p.data, &k)
			if v & 1 != 0 {
				ls := at - get_number(p.data, &k)
				no := line.no + get_number(p.data, &k)
				gone := get_number(p.data, &k) if st.spec.hidden != nil else 0
				line = {ls, no, store_line_row(line, p.line0 == 0 && len(s.l) == 0, no, gone)}
				append(&s.l, line)
			}
			append(&s.m, Store_Match{at, n})
		}
		return true
	}
	if doc.find.dirty {return false} // the text was edited: it is not what was searched
	// The text as long as it was then, so that a line another program has made longer since
	// is not searched differently.
	pt := doc.pt
	pt.length = min(pt.length, st.total)
	pt.fault = false
	pt.stream = stream
	scan_again(&st.spec, &pt, p.at, p.last, p.n, s, p.line, p.line0)
	if pt.fault {
		doc.pt.fault = true // the frame's recovery reads it
		return false
	}
	return len(s.m) == p.n && len(s.l) == p.lines
}

// Piece i, for a reader. nil: it could not be read.
@(private = "file")
store_slot :: proc(doc: ^Document, i: int) -> ^Store_Slot {
	st := doc.find.view.st
	if st.slots == nil {
		st.slots = new([STORE_SLOTS]Store_Slot)
		if st.slots == nil {return nil}
	}
	s := &st.slots[i % STORE_SLOTS]
	if s.key == i + 1 && s.gen == st.gen {return s}
	s.key = 0
	if !store_read(doc, st, i, s, false) {return nil}
	s.key, s.gen = i + 1, st.gen
	return s
}

// The last of the shown pieces for which `before` is true: it is true for the first ones
// and false from some piece on. -1: for none.
@(private = "file")
store_last :: #force_inline proc(v: Match_View, key: int, $before: proc(p: ^Match_Piece, key: int) -> bool) -> int {
	lo, hi := -1, v.np
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		if before(store_piece(v.st, mid), key) {lo = mid} else {hi = mid}
	}
	return lo
}

// How many matches the document shows.
find_total :: proc(doc: ^Document) -> int {return doc.find.view.n}

// Match i.
find_match :: proc(doc: ^Document, i: int) -> (at, n: int, ok: bool) {
	v := doc.find.view
	if i < 0 || i >= v.n {return}
	k := store_last(v, i, proc(p: ^Match_Piece, i: int) -> bool {return p.at.n <= i})
	s := store_slot(doc, k)
	if s == nil {return}
	m := s.m[i - store_piece(v.st, k).at.n]
	return m.at, m.len, true
}

// The match that is the current one.
find_current_match :: proc(doc: ^Document) -> (at, n: int, ok: bool) {return find_match(doc, doc.find.current)}

// The number of the first match that starts at or after `off`: how many start before it.
find_first_from :: proc(doc: ^Document, off: int) -> int {
	v := doc.find.view
	k := store_last(v, off, proc(p: ^Match_Piece, off: int) -> bool {return p.at.pos < off})
	if k < 0 {return 0}
	p := store_piece(v.st, k)
	if p.last < off {return min(p.at.n + p.n, v.n)}
	s := store_slot(doc, k)
	if s == nil {return min(p.at.n, v.n)}
	lo, hi := 0, len(s.m)
	for lo < hi {
		mid := (lo + hi) / 2
		if s.m[mid].at < off {lo = mid + 1} else {hi = mid}
	}
	return min(p.at.n + lo, v.n)
}

// Where the first match at or after `off` starts, or, in a text that is too long to have its
// matches written down, a place at or after `off` that is less than 1 KB from a match. For the scroll bar, where
// 1 KB of such a text is less than a pixel. Nothing is ever read for it.
//
// `piece` is where the look-up before this one ended, 0 at first: `off` only goes up from
// call to call, and the next place is a few pieces further on.
find_mark_from :: proc(doc: ^Document, off: int, piece: ^int) -> (at: int, ok: bool) {
	v := doc.find.view
	// The first piece that has a match at or after `off`: it lies in (lo, hi].
	lo, step := piece^ - 1, 1
	for lo + step < v.np && store_piece(v.st, lo + step).last < off {lo, step = lo + step, 2 * step}
	k := min(lo + step, v.np)
	for k - lo > 1 {
		mid := (lo + k) / 2
		if store_piece(v.st, mid).last < off {lo = mid} else {k = mid}
	}
	piece^ = k
	if k >= v.np {return}
	p := store_piece(v.st, k)
	if p.at.pos >= off {return p.at.pos, true}
	if p.data != nil {
		if i := find_first_from(doc, off); i < v.n {
			at, _, ok = find_match(doc, i)
			return
		}
		return
	}
	bit := uint((off - p.at.pos) >> 10)
	rest := p.mask >> bit
	if rest == 0 {return p.last, true}
	return max(off, p.at.pos + int(bit + uint(intrinsics.count_trailing_zeros(rest))) << 10), true
}

// How many lines have a match: the filter's list.
find_line_count :: proc(doc: ^Document) -> int {return doc.find.view.lines}

find_line :: proc(doc: ^Document, i: int) -> (l: Store_Line, ok: bool) {
	v := doc.find.view
	if i < 0 || i >= v.lines {return}
	k := store_last(v, i, proc(p: ^Match_Piece, i: int) -> bool {return p.line0 <= i})
	s := store_slot(doc, k)
	if s == nil {return}
	return s.l[i - store_piece(v.st, k).line0], true
}

// The last line of the list that starts at or before `off`, -1 when none does.
find_line_from :: proc(doc: ^Document, off: int) -> int {
	return find_line_last(doc, off, proc(l: Store_Line, off: int) -> bool {return l.ls <= off})
}

// The last line of the list whose row (Store_Line.row) is `row` or before it.
find_line_by_row :: proc(doc: ^Document, row: int) -> int {
	return find_line_last(doc, row, proc(l: Store_Line, row: int) -> bool {return l.row <= row})
}

// The last line of the list whose line number is `no` or lower.
find_line_by_no :: proc(doc: ^Document, no: int) -> int {
	return find_line_last(doc, no, proc(l: Store_Line, no: int) -> bool {return l.no <= no})
}

@(private = "file")
find_line_last :: proc(doc: ^Document, key: int, $before: proc(l: Store_Line, key: int) -> bool) -> int {
	v := doc.find.view
	lo, hi := -1, v.np
	for hi - lo > 1 {
		mid := (lo + hi) / 2
		p := store_piece(v.st, mid)
		if p.line0 == 0 || before(p.line, key) {lo = mid} else {hi = mid}
	}
	if lo < 0 {return -1}
	p := store_piece(v.st, lo)
	n := 0
	if p.lines > 0 {
		if s := store_slot(doc, lo); s != nil {
			hi := len(s.l)
			for n < hi {
				mid := (n + hi) / 2
				if before(s.l[mid], key) {n = mid + 1} else {hi = mid}
			}
		}
	}
	return min(p.line0 + n, v.lines) - 1
}

// All the shown matches, from the first one to the last: Replace All. It reads past the
// block cache, so the blocks that the view needs stay in it.
Match_Walk :: struct {
	p, i:   int,
	slot:   Store_Slot,
	failed: bool, // a piece could not be read: what came before it is not all there is
}

match_walk_next :: proc(doc: ^Document, w: ^Match_Walk) -> (at, n: int, ok: bool) {
	v := doc.find.view
	for w.i >= len(w.slot.m) {
		if w.failed || w.p >= v.np {return}
		if !store_read(doc, v.st, w.p, &w.slot, true) {
			w.failed = true
			return
		}
		w.p += 1
		w.i = 0
	}
	m := w.slot.m[w.i]
	if store_piece(v.st, w.p - 1).at.n + w.i >= v.n {return}
	w.i += 1
	return m.at, m.len, true
}

match_walk_end :: proc(w: ^Match_Walk) {store_slot_free(&w.slot)}

// The most bytes that a replace of all the shown matches can take beside the new text itself.
// Text between two matches that is at most `gap` long is written again, and a longer one is a
// part of its own, which takes `part` bytes. From the counts alone: the most is taken when all
// of them are short, or when as many as there is room for are just too long.
store_replace_cost :: proc(v: Match_View, gap, part: int) -> (n: int) {
	end := 0
	for i in 0 ..< v.np {
		p := store_piece(v.st, i)
		span := p.last - end
		n += max(min(span, p.n * gap), min(p.n, span / (gap + 1) + 1) * part)
		end = p.last
	}
	return
}

when NEWTPAD_TESTS {
	// Forget what the reader has read: the next question reads again.
	store_slots_drop :: proc(st: ^Match_Store) {
		if st.slots != nil {for &s in st.slots {s.key = 0}}
	}

	store_piece_info :: proc(st: ^Match_Store, i: int) -> (n, span: int, kept: bool) {
		p := store_piece(st, i)
		return p.n, p.last - p.at.pos, p.data != nil
	}

	// The shown matches (their starts, or their lengths) and lines, in arrays of the frame.
	find_matches_all :: proc(doc: ^Document, lens := false) -> []int {
		out := make([]int, find_total(doc), context.temp_allocator)
		for &o, i in out {
			at, n, ok := find_match(doc, i)
			o = -1 if !ok else n if lens else at
		}
		return out
	}

	find_lines_all :: proc(doc: ^Document, nos := false) -> []int {
		out := make([]int, find_line_count(doc), context.temp_allocator)
		for &o, i in out {
			l, ok := find_line(doc, i)
			o = -1 if !ok else l.no if nos else l.ls
		}
		return out
	}

	// Results that no search made. `lens` nil: of no length. `lines`, `nos`: the line of each
	// match; nil: all are in the line at 0.
	find_view_fake :: proc(doc: ^Document, starts, lens: []int, lines: []int = nil, nos: []int = nil) {
		s := &doc.search
		store_free(s.store)
		s.store = store_new({regex = true}, 0)
		for at, i in starts {
			store_put(s.store, {pos = at, n = i}, lens[i] if lens != nil else 0, lines[i] if lines != nil else 0, nos[i] if nos != nil else 1)
		}
		store_flush(s.store)
		doc.find.view = store_view(s.store)
	}
}
