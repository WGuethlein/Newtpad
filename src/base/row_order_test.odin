#+build-project-name !product
package base

import "core:math/rand"
import "core:slice"
import "core:testing"

// Everything against plain arrays that do it the slow way.
@(test)
row_order_is_what_plain_arrays_say :: proc(t: ^testing.T) {
	rand.reset(20261224)
	for round in 0 ..< 60 {
		n := 1 + rand.int_max(4000)
		starts: Row_Starts
		defer rows_free(&starts)
		at := make([dynamic]int)
		defer delete(at)
		pos := rand.int_max(10)
		for _ in 0 ..< n {
			append(&at, pos)
			testing.expect(t, rows_push(&starts, pos))
			pos += 1 + rand.int_max(40)
		}
		perm := make([]u32, n)
		for &p, i in perm {p = u32(i)}
		rand.shuffle(perm)
		want := make([dynamic]int)
		defer delete(want)
		for p in perm {append(&want, int(p))}
		o, ok := order_make(perm)
		defer order_free(&o)
		testing.expect(t, ok)
		s, sok := shown_make(n)
		defer shown_free(&s)
		testing.expect(t, sok)
		on := make([dynamic]bool, n)
		defer delete(on)
		odds := rand.int_max(5)
		for i in 0 ..< n {
			on[i] = rand.int_max(5) <= odds
			if on[i] {s.bits[i >> 6] |= 1 << uint(i & 63)}
		}
		testing.expect(t, shown_count(&s, &o))
		for _ in 0 ..< 40 {
			switch rand.int_max(4) {
			case 0: // an edit in the text
				j := rand.int_max(n)
				p, d := at[j] + rand.int_max(2), rand.int_max(30)
				rows_shift(&starts, p, d)
				for &a in at {if a > p {a += d}}
			case 1: // a row gets another value
				j := rand.int_max(n)
				i, _ := slice.linear_search(want[:], j)
				if order_place(&o, j) != i {testing.expectf(t, false, "row %d stands at %d, not %d", j, order_place(&o, j), i);return}
				ordered_remove(&want, i)
				shown_set(&s, &o, j, false)
				order_remove(&o, j)
				testing.expect_value(t, order_count(&o), n - 1)
				k := rand.int_max(n)
				inject_at(&want, k, j)
				testing.expect(t, order_insert(&o, k, j))
				shown_set(&s, &o, j, on[j])
			case 2:
				j := rand.int_max(n)
				on[j] = !on[j]
				shown_set(&s, &o, j, on[j])
			case 3: // a new row at the end
				append(&at, pos)
				if at[n - 1] >= pos {pos = at[n - 1] + 1;at[n] = pos}
				testing.expect(t, rows_push(&starts, pos))
				pos += 1 + rand.int_max(40)
				testing.expect(t, shown_grow(&s, n + 1))
				append(&on, rand.int_max(2) == 0)
				k := rand.int_max(n + 1)
				inject_at(&want, k, n)
				testing.expect(t, order_insert(&o, k, n))
				shown_set(&s, &o, n, on[n])
				n += 1
			}
		}
		good := rows_len(&starts) == n && order_len(&o) == n && order_count(&o) == n
		file, sorted := 0, 0
		for i in 0 ..< n {
			good &&= rows_at(&starts, i) == at[i] && rows_find(&starts, at[i]) == i && rows_find(&starts, at[i] - 1) == i - 1
			good &&= order_row(&o, i) == want[i] && order_place(&o, want[i]) == i
			if on[i] {
				good &&= shown_row(&s, nil, file) == i && shown_place(&s, nil, i) == file
				file += 1
			}
			if on[want[i]] {
				good &&= shown_row(&s, &o, sorted) == want[i] && shown_place(&s, &o, want[i]) == sorted
				sorted += 1
			}
			next := -1
			for k in i ..< n {if on[k] {next = k;break}}
			good &&= shown_next(&s, i) == next
		}
		testing.expectf(t, good && file == s.total, "round %d, %d rows", round, n)
		if !good {return}
	}
}
