// Layer: base (pure) -- THE DIFFERENT VALUES OF A COLUMN: each one once, with a number, and
// the numbers in order. A sort and the list of a column filter are both made from it.
//
// Ten million rows with twenty cities are twenty values. So a sort compares the values and
// not the rows, and the rows only take the rank of theirs.
//
// The order is made by the bytes seven at a time (Value_Key), never by comparing two texts:
// ten million different texts with the same beginning would be 200 million walks through
// memory. Everything that can take long asks `stop`.
package base

import "base:intrinsics"
import "core:hash"
import "core:mem"
import "core:slice"

@(private = "file")
VALUE_CHUNK :: 1 << 20

Value_Table :: struct {
	chunks: [dynamic][]u8,
	used:   int, // of the last chunk
	refs:   Big(u32), // where each value is, in steps of 4 bytes: 2 bytes of length, then the text
	slots:  []u64, // hash << 32 | number + 1; nil when nothing more is looked up
	bytes:  int, // all of the memory
	stop:   ^bool, // atomic; nil: never
	done:   ^int, // atomic; how far value_order is, of twice the number of values; nil: nobody asks
}

value_count :: #force_inline proc(v: ^Value_Table) -> int {return v.refs.n}

value_at :: proc(v: ^Value_Table, i: int) -> string {
	r := int(big_at(&v.refs, i)) * 4
	c := v.chunks[r / VALUE_CHUNK][r % VALUE_CHUNK:]
	n := int(c[0]) | int(c[1]) << 8
	return string(c[2:][:n])
}

value_stopped :: #force_inline proc(v: ^Value_Table) -> bool {return v.stop != nil && intrinsics.atomic_load_explicit(v.stop, .Relaxed)}

// The number of `s`, which is new or not. At most 64 KB long. False: no memory, or stopped.
value_add :: proc(v: ^Value_Table, s: string) -> (i: int, ok: bool) {
	if v.refs.n * 3 >= len(v.slots) * 2 {
		if !value_slots_grow(v) {return}
	}
	h := value_hash(s)
	mask := len(v.slots) - 1
	k := int(h) & mask
	for v.slots[k] != 0 {
		if u32(v.slots[k] >> 32) == h {
			i = int(u32(v.slots[k])) - 1
			if value_at(v, i) == s {return i, true}
		}
		k = (k + 1) & mask
	}
	need := (2 + len(s) + 3) &~ 3
	if len(v.chunks) == 0 || v.used + need > VALUE_CHUNK {
		c, err := mem.alloc_bytes_non_zeroed(VALUE_CHUNK, 8)
		if err != nil {return}
		if n, aerr := append(&v.chunks, c); n != 1 || aerr != nil {delete(c);return}
		v.used = 0
		v.bytes += VALUE_CHUNK
	}
	at := (len(v.chunks) - 1) * VALUE_CHUNK + v.used
	if at / 4 > int(max(u32)) {return}
	c := v.chunks[len(v.chunks) - 1][v.used:]
	c[0], c[1] = u8(len(s)), u8(len(s) >> 8)
	copy(c[2:], s)
	if !big_push(&v.refs, u32(at / 4)) {return}
	if v.refs.n % BIG_PIECE == 1 {v.bytes += BIG_PIECE * 4}
	v.used += need
	v.slots[k] = u64(h) << 32 | u64(v.refs.n)
	return v.refs.n - 1, true
}

@(private = "file")
value_hash :: proc(s: string) -> u32 {
	h := hash.fnv64a(transmute([]u8)s) if len(s) < 16 else hash.murmur64a(transmute([]u8)s)
	return u32(h) ~ u32(h >> 32)
}

@(private = "file")
value_slots_grow :: proc(v: ^Value_Table) -> bool {
	n := max(256, len(v.slots) * 2)
	slots, err := make([]u64, n)
	if err != nil || len(slots) != n {return false}
	for e, i in v.slots {
		if i & 0xFFFF == 0 && value_stopped(v) {delete(slots);return false}
		if e == 0 {continue}
		k := int(e >> 32) & (n - 1)
		for slots[k] != 0 {k = (k + 1) & (n - 1)}
		slots[k] = e
	}
	v.bytes += (n - len(v.slots)) * 8
	delete(v.slots)
	v.slots = slots
	return true
}

value_slots_free :: proc(v: ^Value_Table) {
	v.bytes -= len(v.slots) * 8
	delete(v.slots)
	v.slots = nil
}

value_free :: proc(v: ^Value_Table) {
	for c in v.chunks {delete(c)}
	delete(v.chunks)
	big_free(&v.refs)
	delete(v.slots)
	v^ = {}
}

// --- the order ------------------------------------------------------------------------

Value_Order :: enum u8 {
	Text, // by the bytes
	Number, // by what `number` says; two spellings of one number are in no order
	List, // as a person looks for them: without upper and lower case, then by the bytes
	List_Number, // by the number, then as List
}

Value_Key :: struct #packed {
	key: u64,
	i:   u32,
}

// The numbers of the values in order, the empty one first. nil: no memory, or stopped.
value_order :: proc(v: ^Value_Table, how: Value_Order, number: proc(s: string) -> f64 = nil) -> []Value_Key {
	n := value_count(v)
	keys, err := make([]Value_Key, n)
	if err != nil || len(keys) != n {return nil}
	numeric := how == .Number || how == .List_Number
	for &k, i in keys {
		if i & 0xFFFF == 0 && value_stopped(v) {delete(keys);return nil}
		k.i = u32(i)
		s := value_at(v, i)
		k.key = 0 if s == "" else number_key(number(s)) if numeric else value_key(s, 0, how == .List)
	}
	ok: bool
	switch how {
	case .Number:
		ok = value_sort(v, keys)
	case .Text:
		ok = value_level(v, keys, 0, false)
	case .List:
		ok = value_level(v, keys, 0, true)
	case .List_Number:
		ok = value_sort(v, keys) && value_ties(v, keys, -1, true)
	}
	if !ok {delete(keys);return nil}
	return keys
}

// A number whose order as a u64 is that of the f64. Never 0, which is the empty value.
@(private = "file")
number_key :: proc(f: f64) -> u64 {
	b := transmute(u64)(f + 0) // -0 is 0
	if b >> 63 != 0 {return max(~b, 1)}
	return b | 1 << 63
}

// The seven bytes of `s` from level * 7 on, and how many there are: "ab" is before "ab\x00".
// Never 0.
@(private = "file")
value_key :: proc(s: string, level: int, lower: bool) -> u64 {
	from := level * 7
	left := max(len(s) - from, 0)
	k := u64(0)
	for i in 0 ..< 7 {
		c := u8(0)
		if i < left {
			c = s[from + i]
			if lower && c >= 'A' && c <= 'Z' {c += 32}
		}
		k = k << 8 | u64(c)
	}
	return k << 8 | u64(min(left, 8)) | u64(level > 0) << 4 // from the second level on 0 is a real answer
}

// Sort by the keys of `level`, then the values that are the same so far by the next one.
@(private = "file")
value_level :: proc(v: ^Value_Table, keys: []Value_Key, level: int, lower: bool) -> bool {
	return value_sort(v, keys, level) && value_ties(v, keys, level, lower)
}

@(private = "file")
value_ties :: proc(v: ^Value_Table, keys: []Value_Key, level: int, lower: bool) -> bool {
	whole := len(keys) == value_count(v) && v.done != nil
	for a := 0; a < len(keys); {
		if whole {intrinsics.atomic_store_explicit(v.done, len(keys) + a, .Relaxed)}
		b := a + 1
		for b < len(keys) && keys[b].key == keys[a].key {b += 1}
		run := keys[a:b]
		a = b
		if len(run) < 2 {continue}
		if value_stopped(v) {return false}
		// The last level said that nothing is left of them: only upper and lower case differ.
		done := level >= 0 && u8(run[0].key) & 15 < 8
		if done && !lower {continue}
		for &k in run {k.key = value_key(value_at(v, int(k.i)), 0 if done else level + 1, lower && !done)}
		if !value_level(v, run, 0 if done else level + 1, lower && !done) {return false}
	}
	return true
}

// By the key alone, in place. Large pieces are cut here, so that `stop` is seen in time.
@(private = "file")
value_sort :: proc(v: ^Value_Table, keys: []Value_Key, level := 0) -> bool {
	keys := keys
	for depth := 0; len(keys) > 1 << 15; depth += 1 {
		if value_stopped(v) {return false}
		if depth > 200 {break} // an order that is made to be slow: the library's sort has an answer
		n := len(keys)
		mid := proc(a, b, c: u64) -> u64 {return max(min(a, b), min(max(a, b), c))}
		p := mid(
			mid(keys[0].key, keys[n / 8].key, keys[n / 4].key),
			mid(keys[n / 2 - n / 16].key, keys[n / 2].key, keys[n / 2 + n / 16].key),
			mid(keys[n * 3 / 4].key, keys[n * 7 / 8].key, keys[n - 1].key),
		)
		// Three parts: below, the same, above.
		lo, i, hi := 0, 0, n
		for i < hi {
			switch {
			case keys[i].key < p:
				keys[lo], keys[i] = keys[i], keys[lo]
				lo += 1
				i += 1
			case keys[i].key > p:
				hi -= 1
				keys[hi], keys[i] = keys[i], keys[hi]
			case:
				i += 1
			}
		}
		// The smaller part by a call, so the calls are never many.
		small, large := keys[:lo], keys[hi:]
		if len(small) > len(large) {small, large = large, small}
		if !value_sort(v, small, level) {return false}
		keys = large
	}
	slice.sort_by(keys, proc(a, b: Value_Key) -> bool {return a.key < b.key})
	if level == 0 && v.done != nil {intrinsics.atomic_add(v.done, len(keys))}
	return true
}

// Give the values the numbers of their places in `order`: number 0 is the first of the
// list. The slots are gone after it; value_find looks them up. False: no memory, or stopped.
value_renumber :: proc(v: ^Value_Table, order: []Value_Key) -> bool {
	refs: Big(u32)
	for k, i in order {
		if i & 0xFFFF == 0 && value_stopped(v) {big_free(&refs);return false}
		if !big_push(&refs, big_at(&v.refs, int(k.i))) {big_free(&refs);return false}
	}
	big_free(&v.refs)
	v.refs = refs
	value_slots_free(v)
	return true
}

// Where is `s` in a list that value_renumber put in order? `less` is that order.
value_find :: proc(v: ^Value_Table, s: string, less: proc(a, b: string, data: rawptr) -> bool, data: rawptr) -> (i: int, ok: bool) {
	lo, hi := 0, value_count(v)
	for lo < hi {
		mid := (lo + hi) / 2
		if less(value_at(v, mid), s, data) {lo = mid + 1} else {hi = mid}
	}
	return lo, lo < value_count(v) && value_at(v, lo) == s
}
