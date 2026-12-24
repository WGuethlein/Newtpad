// Layer: base -- does a line hold one of many texts? One pass, however many there are.
//
// The filter can hide the lines that hold any of a number of texts. Looking for each of them
// in turn would read a line as often as there are texts. This is one machine for all of them
// (Aho and Corasick): its state is the longest end of what was read that one of the texts
// begins with, and each byte takes it to the next state by one look into a table. So five
// hundred texts cost what one does.
//
// The table has a row for each beginning of a text and a column for each different byte that
// they use; every other byte is one column more. A line ends the search: '\n' has a column of
// its own, and no text can hold one.
//
// WHEN CASE IS IGNORED a letter has several forms (fold.odin), and all of them lead from the
// beginning before it to the ONE beginning after it. A form of more than one byte has rows of
// its own between the two. A text cannot begin inside a character, so what follows such a row
// is found as for any other.
package base

import "core:unicode/utf8"

Text_Set :: struct {
	fold:  bool, // the forms of a letter are one letter
	class: [256]u16, // the column of a byte
	width: i32,
	next:  []i32, // rows of `width`: the next row (as its place in `next`), or one of the two below
}

TEXT_SET_HIT :: i32(-1) // one of the texts ends here
TEXT_SET_END :: i32(-2) // the line does

// Not ok: no memory. Empty texts are left out, and so is what comes after a '\n' in one, or
// after a byte that is no character.
text_set_make :: proc(texts: []string, fold: bool, allocator := context.allocator) -> (set: ^Text_Set, ok: bool) {
	context.allocator = allocator
	set = new(Text_Set)
	if set == nil {return}
	set.fold = fold

	// The next character of a text, in all its forms.
	forms_at :: proc(t: string, i: ^int, fold: bool, out: ^[FOLD_FORMS]Fold_Form) -> (n: int) {
		if i^ >= len(t) || t[i^] == '\n' {return}
		c := char_at(transmute([]u8)t[i^:])
		if c.bad {return}
		i^ += c.size
		runes: [FOLD_FORMS]rune
		n = 1
		runes[0] = c.r
		if fold {n = fold_forms(c.r, &runes)}
		for r, k in runes[:n] {
			b, size := utf8.encode_rune(r)
			out[k] = {u8(size), b}
		}
		return
	}

	// The columns: 0 for a byte that no text has, 1 for '\n'. And how many rows there can be.
	set.class['\n'] = 1
	set.width = 2
	total := 1
	forms: [FOLD_FORMS]Fold_Form
	for t in texts {
		i := 0
		for {
			n := forms_at(t, &i, fold, &forms)
			if n == 0 {break}
			one: u16 // the forms of one byte have one column: A and a
			for &f in forms[:n] {
				total += int(f.n)
				for b in f.b[:f.n] {
					if set.class[b] != 0 {
						if f.n == 1 {one = set.class[b]}
						continue
					}
					if f.n == 1 && one != 0 {
						set.class[b] = one
						continue
					}
					set.class[b] = u16(set.width)
					set.width += 1
					if f.n == 1 {one = set.class[b]}
				}
			}
		}
	}

	Row :: struct {
		fail:   i32, // the row of the longest end of this one that is a beginning too
		hit:    bool,
		inside: bool, // of a character
		queued: bool,
	}
	w := int(set.width)
	set.next = make([]i32, total * w)
	rows := make([]Row, total)
	defer delete(rows)
	// The rows in the order of their length in characters, and those inside a character after
	// the ones between two: when a row's turn comes, the row of its `fail` is done.
	level := make([]i32, total)
	defer delete(level)
	after := make([]i32, total)
	defer delete(after)
	inside := make([]i32, total)
	defer delete(inside)
	if len(set.next) != total * w || len(rows) != total || len(level) != total || len(after) != total || len(inside) != total {
		text_set_free(set, allocator)
		return nil, false
	}

	// The beginnings, as a tree. 0 is "no way on" here: nothing leads back to the root.
	used := 1
	for t in texts {
		at := 0
		i := 0
		for {
			n := forms_at(t, &i, fold, &forms)
			if n == 0 {break}
			// Where one form leads, all do.
			to := at
			for b in forms[0].b[:forms[0].n] {
				to = int(set.next[to * w + int(set.class[b])])
				if to == 0 {break}
			}
			if to == 0 {
				to = used
				used += 1
				for &f in forms[:n] {
					from := at
					for b, k in f.b[:f.n] {
						c := &set.next[from * w + int(set.class[b])]
						if k == int(f.n) - 1 {
							c^ = i32(to)
						} else if c^ == 0 {
							c^ = i32(used)
							rows[used].inside = true
							used += 1
						}
						from = int(c^)
					}
				}
			}
			at = to
		}
		if at != 0 {rows[at].hit = true}
	}

	// Where a beginning does not go on, its longest end does.
	level[0] = 0
	n_level := 1
	for n_level > 0 {
		n_after, n_inside := 0, 0
		for k := 0; k < n_level + n_inside; k += 1 {
			at := int(level[k] if k < n_level else inside[k - n_level])
			f := int(rows[at].fail)
			if rows[f].hit {rows[at].hit = true}
			for c in 0 ..< w {
				to := set.next[at * w + c]
				if to == 0 {
					set.next[at * w + c] = set.next[f * w + c] if at != 0 else 0
					continue
				}
				r := &rows[to]
				if at != 0 {r.fail = set.next[f * w + c]}
				if r.queued {continue} // another form has led to it
				r.queued = true
				if r.inside {
					inside[n_inside] = to
					n_inside += 1
				} else {
					after[n_after] = to
					n_after += 1
				}
			}
		}
		level, after = after, level
		n_level = n_after
	}
	// What a look into the table gives: the place of the next row, or why there is none.
	for at in 0 ..< used {
		for c in 0 ..< w {
			to := &set.next[at * w + c]
			if c == 1 {to^ = TEXT_SET_END} else if rows[to^].hit {to^ = TEXT_SET_HIT} else {to^ *= i32(w)}
		}
	}
	return set, true
}

text_set_free :: proc(set: ^Text_Set, allocator := context.allocator) {
	if set == nil {return}
	delete(set.next, allocator)
	free(set, allocator)
}

// Read `b` on from `state` (0 at a line's start). `i` is how many bytes were read before the
// one that ended the search, or len(b) when none did, and then `state` is where to go on.
text_set_read :: proc(set: ^Text_Set, state: ^i32, b: []u8) -> (i: int, ended: i32) #no_bounds_check {
	s := state^
	next := raw_data(set.next)
	for c, k in b {
		s = next[s + i32(set.class[c])]
		if s < 0 {return k, s}
	}
	state^ = s
	return len(b), 0
}
