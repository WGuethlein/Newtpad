// Layer: base (pure) -- THE ROWS OF A LARGE TABLE IN FEW BYTES: where each one begins, the
// order of a sort, and which ones a filter shows. For tens of millions of rows.
//
//	Row_Starts   4.03 bytes a row. An edit moves the starts after it by touching one span
//	             of 256 rows and one number for each span behind it.
//	Row_Order    6.05 bytes a row. A row that gets another value moves inside its blocks of
//	             1024 rows; the rest stays where it is.
//	Row_Shown    1 bit a row, and a count now and then.
//
// A row is its number in the file, from 0. A place is where it stands in the sorted table;
// with a filter, among the rows that show. Nothing here knows a text.
package base

import "base:intrinsics"
import "core:mem"

// An array that never moves and never needs twice its size to grow. `false` when there is
// no memory.
BIG_PIECE :: 1 << 16
Big :: struct($T: typeid) {
	pieces: [dynamic][^]T,
	n:      int,
}

big_push :: proc(b: ^Big($T), v: T) -> bool {
	k := b.n & (BIG_PIECE - 1)
	if k == 0 && b.n >> 16 == len(b.pieces) {
		p, err := mem.alloc_bytes_non_zeroed(BIG_PIECE * size_of(T), max(align_of(T), 8))
		if err != nil {return false}
		if m, aerr := append(&b.pieces, ([^]T)(raw_data(p))); m != 1 || aerr != nil {
			delete(p)
			return false
		}
	}
	b.pieces[b.n >> 16][k] = v
	b.n += 1
	return true
}
big_at :: #force_inline proc(b: ^Big($T), i: int) -> T {return b.pieces[i >> 16][i & (BIG_PIECE - 1)]}
big_ptr :: #force_inline proc(b: ^Big($T), i: int) -> ^T {return &b.pieces[i >> 16][i & (BIG_PIECE - 1)]}
big_free :: proc(b: ^Big($T)) {
	for p in b.pieces {free(p)}
	delete(b.pieces)
	b^ = {}
}

// --- where the rows begin ---------------------------------------------------------------

ROW_SPAN :: 256

Row_Starts :: struct {
	spans: [dynamic]int, // where each span of 256 rows begins
	steps: Big(u32), // ...and each row, from there
}

rows_len :: #force_inline proc(r: ^Row_Starts) -> int {return r.steps.n}

// `at` is behind every row that is in. False: no memory, or 256 rows of more than 4 GB.
rows_push :: proc(r: ^Row_Starts, at: int) -> bool {
	if r.steps.n % ROW_SPAN == 0 && r.steps.n / ROW_SPAN == len(r.spans) {
		if n, err := append(&r.spans, at); n != 1 || err != nil {return false}
	}
	step := at - r.spans[r.steps.n / ROW_SPAN]
	if step > int(max(u32)) {return false}
	return big_push(&r.steps, u32(step))
}

rows_at :: #force_inline proc(r: ^Row_Starts, j: int) -> int {return r.spans[j / ROW_SPAN] + int(big_at(&r.steps, j))}

// The row that begins at `at` or is the last one before it; -1 when all begin behind it.
rows_find :: proc(r: ^Row_Starts, at: int) -> int {
	lo, hi := 0, len(r.spans)
	for lo < hi {
		mid := (lo + hi) / 2
		if r.spans[mid] <= at {lo = mid + 1} else {hi = mid}
	}
	if lo == 0 {return -1}
	from := (lo - 1) * ROW_SPAN
	base := r.spans[lo - 1]
	a, b := from, min(from + ROW_SPAN, r.steps.n)
	for a < b {
		mid := (a + b) / 2
		if base + int(big_at(&r.steps, mid)) <= at {a = mid + 1} else {b = mid}
	}
	return a - 1
}

// Every row that begins behind `at` begins `d` bytes further on.
rows_shift :: proc(r: ^Row_Starts, at, d: int) {
	j := rows_find(r, at) + 1
	if j >= r.steps.n || d == 0 {return}
	span := j / ROW_SPAN
	if j % ROW_SPAN != 0 {
		for i in j ..< min((span + 1) * ROW_SPAN, r.steps.n) {
			p := big_ptr(&r.steps, i)
			p^ = u32(int(p^) + d)
		}
		span += 1
	}
	for &s in r.spans[span:] {s += d}
}

rows_free :: proc(r: ^Row_Starts) {
	delete(r.spans)
	big_free(&r.steps)
	r^ = {}
}

// --- the order of a sort ----------------------------------------------------------------

ORDER_BLOCK :: 1024

Order_Block :: struct {
	rows: []u32, // in the order of the places
	room: int, // how many fit in its memory
	own:  bool, // memory of its own, not a part of Row_Order.slab
}

Row_Order :: struct {
	blocks: [dynamic]Order_Block,
	first:  [dynamic]u32, // the place of each block's first row
	where_: [dynamic]u16, // the block of each row
	slab:   []u32,
}

order_len :: #force_inline proc(o: ^Row_Order) -> int {return len(o.where_)}

// `perm[place]` is the row. The order takes the memory. False: no memory, and `perm` is
// still the caller's; or `stop`.
order_make :: proc(perm: []u32, stop: ^bool = nil) -> (o: Row_Order, ok: bool) {
	size := max(ORDER_BLOCK, (len(perm) + 59_999) / 60_000)
	n := (len(perm) + size - 1) / size
	o.blocks, o.first, o.where_ = make([dynamic]Order_Block, n), make([dynamic]u32, n), make([dynamic]u16, len(perm))
	if len(o.blocks) != n || len(o.first) != n || len(o.where_) != len(perm) {
		order_free(&o)
		return
	}
	for &b, i in o.blocks {
		if i & 63 == 0 && stop != nil && intrinsics.atomic_load(stop) {
			order_free(&o)
			return
		}
		from := i * size
		b.rows = perm[from:min(from + size, len(perm))]
		b.room = len(b.rows)
		o.first[i] = u32(from)
		for r in b.rows {o.where_[r] = u16(i)}
	}
	o.slab = perm
	return o, true
}

order_free :: proc(o: ^Row_Order) {
	for b in o.blocks {if b.own {free(raw_data(b.rows))}}
	delete(o.blocks)
	delete(o.first)
	delete(o.where_)
	delete(o.slab)
	o^ = {}
}

@(private = "file")
order_block_at :: proc(first: []u32, place: int) -> int {
	lo, hi := 0, len(first)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(first[mid]) <= place {lo = mid + 1} else {hi = mid}
	}
	return lo - 1
}

// -1: no such place.
order_row :: proc(o: ^Row_Order, place: int) -> int {
	if place < 0 || place >= order_count(o) {return -1}
	b := order_block_at(o.first[:], place)
	return int(o.blocks[b].rows[place - int(o.first[b])])
}

@(private = "file")
order_in_block :: proc(b: ^Order_Block, row: u32) -> int {
	for r, i in b.rows {if r == row {return i}}
	return -1
}

// -1: no such row.
order_place :: proc(o: ^Row_Order, row: int) -> int {
	if row < 0 || row >= len(o.where_) {return -1}
	b := int(o.where_[row])
	i := order_in_block(&o.blocks[b], u32(row))
	return int(o.first[b]) + i if i >= 0 else -1
}

// The row leaves its place. It has none until order_insert.
order_remove :: proc(o: ^Row_Order, row: int) {
	k := int(o.where_[row])
	b := &o.blocks[k]
	i := order_in_block(b, u32(row))
	copy(b.rows[i:], b.rows[i + 1:])
	b.rows = b.rows[:len(b.rows) - 1]
	for &f in o.first[k + 1:] {f -= 1}
}

// Rows in the blocks: not those that were taken out.
order_count :: proc(o: ^Row_Order) -> int {
	k := len(o.blocks) - 1
	return int(o.first[k]) + len(o.blocks[k].rows) if k >= 0 else 0
}

// `row` stands at `place`, and what was there goes one down. It is a row that was taken
// out, or the next number. False: no memory, nothing changed.
order_insert :: proc(o: ^Row_Order, place, row: int) -> bool {
	if len(o.blocks) == 0 {
		if n, err := append(&o.blocks, Order_Block{}); n != 1 || err != nil {return false}
		if n, err := append(&o.first, 0); n != 1 || err != nil {pop(&o.blocks);return false}
	}
	k := order_block_at(o.first[:], place)
	// Behind the last row of a block and in front of the next one's first: the same place.
	// An empty block has the first place of its neighbor, so any of them will do.
	b := &o.blocks[k]
	i := place - int(o.first[k])
	if len(b.rows) == b.room {
		room := b.room + max(16, b.room / 8)
		mem_, err := mem.alloc_bytes_non_zeroed(room * size_of(u32), align_of(u32))
		if err != nil {return false}
		rows := ([^]u32)(raw_data(mem_))[:len(b.rows)]
		copy(rows, b.rows)
		if b.own {free(raw_data(b.rows))}
		b.rows, b.room, b.own = rows, room, true
	}
	if row == len(o.where_) {
		if n, err := append(&o.where_, u16(k)); n != 1 || err != nil {return false}
	}
	b.rows = raw_data(b.rows)[:len(b.rows) + 1]
	copy(b.rows[i + 1:], b.rows[i:])
	b.rows[i] = u32(row)
	o.where_[row] = u16(k)
	for &f in o.first[k + 1:] {f += 1}
	return true
}

// --- the rows a filter shows ------------------------------------------------------------

@(private = "file")
SHOWN_SPAN :: 16 // words of 64 rows

Row_Shown :: struct {
	bits:     [dynamic]u64,
	n:        int, // rows
	total:    int, // ...that show
	in_file:  [dynamic]u32, // how many show before each 1024 rows, in the order of the file
	in_order: [dynamic]u32, // ...before each block of the order, when there is one
}

shown_make :: proc(n: int) -> (s: Row_Shown, ok: bool) {
	words := (n + 63) / 64
	s.bits, s.in_file, s.n = make([dynamic]u64, words), make([dynamic]u32, (words + SHOWN_SPAN - 1) / SHOWN_SPAN), n
	return s, len(s.bits) == words && len(s.in_file) * SHOWN_SPAN >= words
}
shown_free :: proc(s: ^Row_Shown) {
	delete(s.bits)
	delete(s.in_file)
	delete(s.in_order)
	s^ = {}
}
shown_has :: #force_inline proc(s: ^Row_Shown, row: int) -> bool {return s.bits[row >> 6] >> uint(row & 63) & 1 != 0}

// After the bits were written: the counts. `o` may be nil. False: no memory.
shown_count :: proc(s: ^Row_Shown, o: ^Row_Order) -> bool {
	s.total = 0
	for w, i in s.bits {
		if i % SHOWN_SPAN == 0 {s.in_file[i / SHOWN_SPAN] = u32(s.total)}
		s.total += int(intrinsics.count_ones(w))
	}
	return shown_count_order(s, o)
}
shown_count_order :: proc(s: ^Row_Shown, o: ^Row_Order) -> bool {
	want := len(o.blocks) if o != nil else 0
	if resize(&s.in_order, want) != nil || len(s.in_order) != want {return false}
	sum := u32(0)
	for i in 0 ..< want {
		s.in_order[i] = sum
		for r in o.blocks[i].rows {sum += u32(shown_has(s, int(r)))}
	}
	return true
}

// One row shows, or does not any more. It is in its block of the order.
shown_set :: proc(s: ^Row_Shown, o: ^Row_Order, row: int, on: bool) {
	if shown_has(s, row) == on {return}
	s.bits[row >> 6] ~= 1 << uint(row & 63)
	d := 1 if on else -1
	s.total += d
	for &c in s.in_file[row >> 6 / SHOWN_SPAN + 1:] {c = u32(int(c) + d)}
	if o != nil && len(s.in_order) > 0 {
		for &c in s.in_order[int(o.where_[row]) + 1:] {c = u32(int(c) + d)}
	}
}

// Rows were added at the end; they do not show yet.
shown_grow :: proc(s: ^Row_Shown, n: int) -> bool {
	words := (n + 63) / 64
	spans := (words + SHOWN_SPAN - 1) / SHOWN_SPAN
	for len(s.bits) < words {if k, err := append(&s.bits, 0); k != 1 || err != nil {return false}}
	for len(s.in_file) < spans {if k, err := append(&s.in_file, u32(s.total)); k != 1 || err != nil {return false}}
	s.n = n
	return true
}

// Which row stands at `place` among those that show? -1: none.
shown_row :: proc(s: ^Row_Shown, o: ^Row_Order, place: int) -> int {
	if place < 0 || place >= s.total {return -1}
	if o != nil {
		k := order_block_at(s.in_order[:], place)
		if k < 0 || k >= len(o.blocks) {return -1}
		left := place - int(s.in_order[k])
		for r in o.blocks[k].rows {
			if !shown_has(s, int(r)) {continue}
			if left == 0 {return int(r)}
			left -= 1
		}
		return -1
	}
	k := order_block_at(s.in_file[:], place)
	left := place - int(s.in_file[k])
	for i in k * SHOWN_SPAN ..< len(s.bits) {
		w := s.bits[i]
		c := int(intrinsics.count_ones(w))
		if left >= c {left -= c;continue}
		for _ in 0 ..< left {w &= w - 1}
		return i * 64 + int(intrinsics.count_trailing_zeros(w))
	}
	return -1
}

// The place of a row that shows, among those that do. -1: no such row.
shown_place :: proc(s: ^Row_Shown, o: ^Row_Order, row: int) -> int {
	if row < 0 || row >= s.n {return -1}
	if o != nil {
		if row >= len(o.where_) {return -1}
		k := int(o.where_[row])
		if k >= len(s.in_order) {return -1}
		n := int(s.in_order[k])
		for r in o.blocks[k].rows {
			if int(r) == row {return n}
			n += int(shown_has(s, int(r)))
		}
		return -1
	}
	n := int(s.in_file[row >> 6 / SHOWN_SPAN])
	for i in row >> 6 / SHOWN_SPAN * SHOWN_SPAN ..< row >> 6 {n += int(intrinsics.count_ones(s.bits[i]))}
	return n + int(intrinsics.count_ones(s.bits[row >> 6] & (1 << uint(row & 63) - 1)))
}

// The first row from `row` on that shows, in the order of the file; -1 for none.
shown_next :: proc(s: ^Row_Shown, row: int) -> int {
	if row < 0 || row >= s.n {return -1}
	w := s.bits[row >> 6] >> uint(row & 63) << uint(row & 63)
	i := row >> 6
	for {
		if w != 0 {return i * 64 + int(intrinsics.count_trailing_zeros(w))}
		i += 1
		if i >= len(s.bits) {return -1}
		w = s.bits[i]
	}
}
