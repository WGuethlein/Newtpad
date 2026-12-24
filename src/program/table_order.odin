// Layer: program -- WHICH ROW STANDS WHERE in the table: the live sort and the live column
// filter, and what the user asks of them.
//
// A VIEW, NEVER THE FILE. No byte moves, the tab is not modified, and a cell is edited
// through it. "Which line is visible row r" is answered in one place (table_row_start), and
// under a sort or a filter through here.
//
// THE RISK IS DATA, NOT LAYOUT. The table turns a pixel into the bytes of a cell and writes
// them. An order that the draw follows and the edit does not, or one of other bytes, puts a
// value into a row that nobody clicked. So:
//
//   - every edit goes through table_sort_shift (pt_edit_replace), which moves the starts of
//     the rows with it, or ends the view when a line break comes or goes;
//   - whatever replaces the text as a whole ends it (table_view_reset);
//   - an order is taken only for the text it was made from (table_run.odin).
//
// WHAT IS KEPT (base/row_order.odin), and nothing of it depends on how long the rows are:
//
//	starts   4.03 bytes a row   where it begins; the sort and the filter share it
//	order    6.05               a sort
//	ids      4                  a filter: which value of the column the row has...
//	shown    0.2                ...and whether it shows
//	values   each different value once
//
// The work that needs the whole text is table_run.odin's. Here is what takes no time: a step,
// a look-up, one row that moves to its new place, a check mark.
//
// doc.top stays a byte offset, always. The wheel, a find, a restored session and the text
// view write and read it without knowing of any of this.
package main

import "base:intrinsics"
import "core:slice"
import "core:strconv"
import "core:strings"
import base "src:base"

TABLE_SORT_NONE :: -1

// The most columns of one sort: "by department, then by name" is what people have. The order
// of the array is the order in which they count, and that is the order they were added in.
TABLE_SORT_KEYS_MAX :: 2

// From this many rows on an edit, an undo or a paste moves only the rows it changed. A smaller
// table is sorted again whole, in a moment. A variable only for the tests.
TABLE_INPLACE_MIN :: 100_000
table_inplace_min := TABLE_INPLACE_MIN
TABLE_INPLACE_ROWS :: 500 // ...and with more rows than this in one step it is sorted again too

Sort_Key :: struct {
	col:     int, // TABLE_SORT_NONE in a slot that is not used: 0 is a column
	desc:    bool,
	numeric: bool, // every cell of it that is not empty is a number: decided over all rows
}

Table_Sort :: struct {
	keys:   [TABLE_SORT_KEYS_MAX]Sort_Key,
	nkeys:  int, // 0: not sorted
	order:  base.Row_Order,
	starts: base.Row_Starts,
	// The rows that begin inside a cell of the line before, one bit each; empty when there is
	// none. Known for the first `inside_n` rows, so nothing has to be read to ask
	// (table_row_whole).
	inside:   [dynamic]u64,
	inside_n: int,
	// Lines came to the end of the text, from this byte on (+ 1; 0: none), and are no rows here
	// yet: table_settle takes them in, before the frame looks.
	tail:     int,
	late:     [dynamic]int, // rows that were edited since, by any way: table_settle sorts them in
}

Table_Filter :: struct {
	active:  bool, // not a special `col`: 0 is a column
	made:    int, // a number of its own for each one that was made (menu_filter_refresh)
	col:     int,
	values:  base.Value_Table, // the different ones, in the order of the list
	numeric: bool, // that order is by number
	off:     [dynamic]u64, // the values without a check mark, one bit each
	n_off:   int,
	ids:     base.Big(u32), // the value of each row, or VALUE_NEW
	// EXACT VALUES OF OTHER COLUMNS, which all must be there too: Filter to This Value on a
	// column that is not `col` adds one. Not in the list, so it has no check mark there.
	pins:    [dynamic]Table_Pin,
	pass:    [dynamic]u64, // the rows that have all of those; empty without any
	shown:   base.Row_Shown,
	stale:   [dynamic]int, // rows that were edited since `ids` and `pass` were made (filter_fresh)
}

Table_Pin :: struct {
	col: int,
	val: string, // heap
}

// The cell got a value that was not in the column when the list was made. It has no check
// mark, so nothing could bring the row back: it always shows.
VALUE_NEW :: max(u32)

// --- asked by everybody ---------------------------------------------------------------

// The place of `col` among the live keys.
table_sort_key :: proc(doc: ^Document, col: int) -> (k: int, ok: bool) {
	if doc == nil {return 0, false}
	for key, i in doc.table_sort.keys[:doc.table_sort.nkeys] {if key.col == col {return i, true}}
	return 0, false
}

// `doc.table` belongs to both: the scroll of every document asks, and what a table left
// behind must not steer the text.
table_sorted :: #force_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.table && doc.table_sort.nkeys > 0 && base.order_len(&doc.table_sort.order) > 0
}
table_filtered :: #force_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.table && doc.table_filter.active
}
// Do the visible rows come from an index, and not from line to line?
table_indexed :: #force_inline proc(doc: ^Document) -> bool {
	return table_sorted(doc) || table_filtered(doc)
}

@(private = "file")
order_of :: #force_inline proc(doc: ^Document) -> ^base.Row_Order {
	return &doc.table_sort.order if table_sorted(doc) else nil
}

// The rows of the view.
table_sort_rows :: proc(doc: ^Document) -> int {
	if table_filtered(doc) {return doc.table_filter.shown.total}
	return base.order_len(&doc.table_sort.order) if table_sorted(doc) else 0
}

// Rows that a filter hides.
table_hidden_rows :: proc(doc: ^Document) -> int {
	return base.rows_len(&doc.table_sort.starts) - doc.table_filter.shown.total if table_filtered(doc) else 0
}

// The row at a place of the view, by its number in the file.
table_sort_perm_row :: proc(doc: ^Document, pos: int) -> (j: int, ok: bool) {
	if pos < 0 || pos >= table_sort_rows(doc) {return 0, false}
	if table_filtered(doc) {j = base.shown_row(&doc.table_filter.shown, order_of(doc), pos)} else {j = base.order_row(&doc.table_sort.order, pos)}
	return j, j >= 0
}

table_sort_row_at :: proc(doc: ^Document, pos: int) -> (off: int, ok: bool) {
	j := table_sort_perm_row(doc, pos) or_return
	if j >= base.rows_len(&doc.table_sort.starts) {return}
	return base.rows_at(&doc.table_sort.starts, j), true
}

// The place of the row that byte `off` is in. A row that the filter hides gives the next one
// in the file that shows, or the last: doc.top is written by a find, a session and a clamp
// that know of no filter, and the table must not go blank for it.
table_sort_pos :: proc(doc: ^Document, off: int) -> (pos: int, ok: bool) {
	j := base.rows_find(&doc.table_sort.starts, off)
	if j < 0 || !table_indexed(doc) {return}
	if !table_filtered(doc) {
		pos = base.order_place(&doc.table_sort.order, j)
		return max(pos, 0), pos >= 0
	}
	s := &doc.table_filter.shown
	if next := base.shown_next(s, j); next >= 0 {
		pos = base.shown_place(s, order_of(doc), next)
		return max(pos, 0), pos >= 0
	}
	return s.total - 1, s.total > 0
}

// Does the row that begins at `p` begin inside a cell of the line before? Not known without
// an index.
table_row_inside :: proc(doc: ^Document, p: int) -> (inside, known: bool) {
	if !table_indexed(doc) {return}
	s := &doc.table_sort
	j := base.rows_find(&s.starts, p)
	if j < 0 || j >= s.inside_n || base.rows_at(&s.starts, j) != p {return}
	return j >> 6 < len(s.inside) && s.inside[j >> 6] >> uint(j & 63) & 1 != 0, true
}

// --- the end of it --------------------------------------------------------------------

// The sort goes. The filter, when there is one, keeps its rows, in the order of the file.
@(optimization_mode = "favor_size")
table_sort_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	table_run_drop(doc, sort = true)
	s := &doc.table_sort
	s.nkeys = 0
	for &k in s.keys {k = {col = TABLE_SORT_NONE}}
	base.order_free(&s.order)
	base.shown_count_order(&doc.table_filter.shown, nil)
	if !doc.table_filter.active {rows_drop(doc)}
}

table_filter_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	table_run_drop(doc, filter = true)
	table_filter_free(doc)
	doc.table_filter.col = TABLE_SORT_NONE
	if doc.table_sort.nkeys == 0 {rows_drop(doc)}
}

// Both go: the view is left. Or (`text`) the text is another one, and then they come back for
// that (table_wish_keep).
table_view_reset :: proc(doc: ^Document, text := false) {
	if doc == nil {return}
	if text && doc.table {table_wish_keep(doc)} else {table_run_drop(doc, sort = true, filter = true)}
	table_view_drop(doc)
}

@(private = "file")
table_view_drop :: proc(doc: ^Document) {
	table_filter_free(doc)
	doc.table_filter.col = TABLE_SORT_NONE
	table_sort_free(doc)
	for &k in doc.table_sort.keys {k = {col = TABLE_SORT_NONE}}
}

@(private = "file")
rows_drop :: proc(doc: ^Document) {
	base.rows_free(&doc.table_sort.starts)
	delete(doc.table_sort.inside)
	delete(doc.table_sort.late)
	doc.table_sort.late = nil
	doc.table_sort.inside, doc.table_sort.inside_n, doc.table_sort.tail = nil, 0, 0
}

table_sort_free :: proc(doc: ^Document) {
	base.order_free(&doc.table_sort.order)
	rows_drop(doc)
	doc.table_sort = {}
}
table_filter_free :: proc(doc: ^Document) {
	filter_free(&doc.table_filter)
}
@(optimization_mode = "favor_size")
filter_free :: proc(f: ^Table_Filter) {
	base.value_free(&f.values)
	base.big_free(&f.ids)
	base.shown_free(&f.shown)
	delete(f.off)
	delete(f.pass)
	delete(f.stale)
	table_pins_free(&f.pins)
	f^ = {}
}
table_pins_free :: proc(pins: ^[dynamic]Table_Pin) {
	for p in pins {delete(p.val)}
	delete(pins^)
	pins^ = nil
}

// --- what is asked for -----------------------------------------------------------------

// To the first row of the order that is live now. The current cell stays in its column and
// goes along: left behind, the next key would throw the view to wherever its row is now.
table_sort_scroll_top :: proc(doc: ^Document) {
	if doc == nil {return}
	// A cell that is open is written first; when it cannot be, the user stays in it.
	table_cell_done(doc)
	if doc.table_editing {return}
	if doc.table_cur.owed {table_pay(doc)} // the user leaves that row (a check mark, a cleared filter)
	off, ok := table_sort_row_at(doc, 0)
	if !ok {off, ok = table_first_data_row(doc)}
	if !ok {return}
	doc.top = off
	if c, cok := table_cur(doc); cok && !c.head && (doc.cursor > 0 || doc.table_headerless) {table_cur_put(doc, {p = off, col = c.col})}
}

// The keys that the user has asked for: those of the sort that is being made, or the live
// ones. A second click while the first is worked on is a second click.
table_sort_wanted :: proc(doc: ^Document) -> (keys: [TABLE_SORT_KEYS_MAX]Sort_Key, n: int) {
	if k, m, on := table_run_keys(doc); on {return k, m}
	return doc.table_sort.keys, doc.table_sort.nkeys
}

@(private = "file")
key_wanted :: proc(keys: []Sort_Key, col: int) -> (i: int, ok: bool) {
	for k, at in keys {if k.col == col {return at, true}}
	return
}

// Every sort that a click, a key or a menu asks for begins here. The open cell is written
// first, while its line is where it was.
@(private = "file")
sort_ask :: proc(doc: ^Document, keys: []Sort_Key) {
	doc.table_cur.resume = false
	if len(keys) == 0 {
		table_sort_clear(doc)
		table_sort_scroll_top(doc)
		return
	}
	spec := Table_Spec{sort = true, nk = len(keys), top = true}
	copy(spec.keys[:], keys)
	table_run_say(doc.gen, table_run_ask(doc, spec), false)
}

// The open cell is written, while its line is where it was. The row waits (table_owe) for the
// order that is asked for next; when that never comes, it still goes to its place in this one.
table_cell_done :: proc(doc: ^Document) {
	if doc.table_editing && table_edit_commit(doc, resort = false) == .Written {table_owe(doc, doc.table_edit_line)}
}

// This column and no other.
table_sort_set :: proc(doc: ^Document, col: int, desc: bool) {
	if doc == nil || col < 0 {return}
	table_cell_done(doc)
	k := [1]Sort_Key{{col = col, desc = desc}}
	sort_ask(doc, k[:])
}

// A click on a name: up, down, and the order of the file again.
@(optimization_mode = "favor_size")
table_sort_cycle :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	table_cell_done(doc)
	keys, n := table_sort_wanted(doc)
	if i, ok := key_wanted(keys[:n], col); ok && keys[i].desc {sort_ask(doc, nil)} else {table_sort_set(doc, col, ok)}
}

// Is there room for one more column? A column that is a key already needs none.
table_sort_can_add :: proc(doc: ^Document, col: int) -> bool {
	if doc == nil {return false}
	keys, n := table_sort_wanted(doc)
	_, ok := key_wanted(keys[:n], col)
	return ok || n < TABLE_SORT_KEYS_MAX
}

// One more column, behind the others. A column that is a key already gets this direction and
// keeps its place: taken out and added again it would silently count last.
@(optimization_mode = "favor_size")
table_sort_add :: proc(doc: ^Document, col: int, desc: bool) {
	if doc == nil || col < 0 {return}
	table_cell_done(doc)
	if !table_sort_can_add(doc, col) {return}
	keys, n := table_sort_wanted(doc)
	i, ok := key_wanted(keys[:n], col)
	if !ok {
		i = n
		n += 1
	}
	keys[i] = {col = col, desc = desc}
	sort_ask(doc, keys[:n])
}

@(optimization_mode = "favor_size")
table_sort_drop :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	table_cell_done(doc)
	keys, n := table_sort_wanted(doc)
	i, ok := key_wanted(keys[:n], col)
	if !ok {return}
	copy(keys[i:], keys[i + 1:n])
	sort_ask(doc, keys[:n - 1])
}

// Ctrl+click: this column joins, turns round, and leaves; the others stay.
@(optimization_mode = "favor_size")
table_sort_toggle :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	table_cell_done(doc)
	keys, n := table_sort_wanted(doc)
	i, ok := key_wanted(keys[:n], col)
	switch {
	case !ok:
		if table_sort_can_add(doc, col) {table_sort_add(doc, col, false)}
	case !keys[i].desc:
		table_sort_add(doc, col, true)
	case:
		table_sort_drop(doc, col)
	}
}

// --- the check marks --------------------------------------------------------------------

table_filter_count :: proc(f: ^Table_Filter) -> int {return base.value_count(&f.values)}
table_filter_value :: proc(f: ^Table_Filter, i: int) -> string {return base.value_at(&f.values, i)}
table_filter_on :: #force_inline proc(f: ^Table_Filter, i: int) -> bool {return f.off[i >> 6] >> uint(i & 63) & 1 == 0}

table_filter_mark :: proc(f: ^Table_Filter, i: int, on: bool) {
	if table_filter_on(f, i) == on {return}
	f.off[i >> 6] ~= 1 << uint(i & 63)
	f.n_off += -1 if on else 1
}
table_filter_mark_all :: proc(f: ^Table_Filter, on: bool) {
	for &w in f.off {w = 0 if on else max(u64)}
	n := table_filter_count(f)
	if !on && n & 63 != 0 {f.off[n >> 6] = 1 << uint(n & 63) - 1}
	f.n_off = 0 if on else n
}

// The values of a set, one bit each (App.filter_found).
table_filter_all_on :: proc(f: ^Table_Filter, set: []u64) -> bool {
	for w, i in f.off {if i < len(set) && w & set[i] != 0 {return false}}
	return true
}
table_filter_mark_found :: proc(f: ^Table_Filter, set: []u64, on: bool) {
	f.n_off = 0
	for &w, i in f.off {
		if i < len(set) {w = w &~ set[i] if on else w | set[i]}
		f.n_off += int(intrinsics.count_ones(w))
	}
}

// THE WORDS FOR A DIRECTION, wherever a sort is named. `title`: as a row of a menu.
table_order_words :: proc(number, desc: bool, title := false) -> string {
	switch {
	case !number:
		return "Z to A" if desc else "A to Z"
	case title:
		return "Largest First" if desc else "Smallest First"
	}
	return "largest first" if desc else "smallest first"
}

// Is it a column of numbers? What a live sort or filter found in all rows, or else what the
// first rows say (table_compute_widths).
table_col_number :: proc(doc: ^Document, col: int) -> bool {
	if doc == nil {return false}
	if k, ok := table_sort_key(doc, col); ok {return doc.table_sort.keys[k].numeric}
	if table_filtered(doc) && doc.table_filter.col == col {return doc.table_filter.numeric}
	return col >= 0 && col < len(doc.table_numbers) && doc.table_numbers[col]
}

@(private = "file")
row_shows :: #force_inline proc(f: ^Table_Filter, j: int) -> bool {
	id := base.big_at(&f.ids, j)
	if id != VALUE_NEW && !table_filter_on(f, int(id)) {return false}
	return len(f.pass) == 0 || f.pass[j >> 6] >> uint(j & 63) & 1 != 0
}

// Filter passes, for the tests: the paths that end a view must not pay for one.
table_filter_passes: int

// The marks changed: which rows show? Over the rows' numbers, not over the text: 10 million
// take less time than one frame of the screen.
table_filter_apply :: proc(doc: ^Document) {
	if doc == nil || !doc.table_filter.active {return}
	table_filter_passes += 1
	f := &doc.table_filter
	filter_fresh(doc)
	filter_bits(f)
	if !base.shown_count(&f.shown, order_of(doc)) {
		doc.no_memory = true
		table_filter_clear(doc)
	}
}

filter_bits :: proc(f: ^Table_Filter) {
	n := f.shown.n
	for &w, i in f.shown.bits {
		w = 0
		for k in 0 ..< min(64, n - i * 64) {
			id := base.big_at(&f.ids, i * 64 + k)
			if id == VALUE_NEW || f.off[id >> 6] >> uint(id & 63) & 1 == 0 {w |= 1 << uint(k)}
		}
		if len(f.pass) > 0 {w &= f.pass[i]}
	}
}

// --- values -----------------------------------------------------------------------------

// The value that a sort and a filter see: without quotes, without spaces around it.
order_value :: proc(line: string, delim: u8, col: int, out: []u8) -> string {
	return strings.trim_space(csv_field_into(line, delim, col, out))
}

// A cell that table_is_number took. The commas between groups are not strconv's.
sort_number :: proc(s: string) -> f64 {
	scratch: [64]u8
	n := 0
	for i in 0 ..< len(s) {
		if s[i] == ',' {continue}
		if n >= len(scratch) {break}
		scratch[n] = s[i]
		n += 1
	}
	v, _ := strconv.parse_f64(string(scratch[:n]))
	return v
}

// The order of the list, as base.value_order makes it, with the empty value last: it is no
// value, and nobody looks for it between the others.
@(private = "file")
list_less :: proc(a, b: string, numeric: rawptr) -> bool {
	if a == "" || b == "" {return b == "" && a != ""}
	if (^bool)(numeric)^ {
		if x, y := sort_number(a), sort_number(b); x != y {return x < y}
	}
	lower :: proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}
	for i in 0 ..< min(len(a), len(b)) {if x, y := lower(a[i]), lower(b[i]); x != y {return x < y}}
	return len(a) < len(b) if len(a) != len(b) else a < b
}

@(optimization_mode = "favor_size")
table_value_find :: proc(f: ^Table_Filter, s: string) -> (i: int, ok: bool) {
	// In a list of numbers another kind of text has no place that could be found.
	if f.numeric && s != "" && !table_is_number(s) {return}
	return base.value_find(&f.values, s, list_less, &f.numeric)
}

// --- one row that changed ----------------------------------------------------------------

// The rows that were edited get the numbers of the values they have now. An edited row goes
// on showing until the next check mark, or until it is sorted in.
@(private = "file")
filter_fresh :: proc(doc: ^Document) {
	f := &doc.table_filter
	if len(f.stale) == 0 {return}
	delim := table_delim_of(doc)
	key: [RENDER_LINE_CAP]u8
	for j in f.stale {
		line := table_row_shown_line(doc, base.rows_at(&doc.table_sort.starts, j))
		i, ok := table_value_find(f, order_value(line, delim, f.col, key[:]))
		base.big_ptr(&f.ids, j)^ = u32(i) if ok else VALUE_NEW
		if len(f.pass) == 0 {continue}
		all := true
		for p in f.pins {all &&= order_value(line, delim, p.col, key[:]) == p.val}
		bit := u64(1) << uint(j & 63)
		f.pass[j >> 6] = f.pass[j >> 6] | bit if all else f.pass[j >> 6] &~ bit
	}
	clear(&f.stale)
}

@(private = "file")
filter_stale :: proc(f: ^Table_Filter, j: int) -> bool {
	if !f.active || len(f.stale) > 0 && f.stale[len(f.stale) - 1] == j {return true}
	n, err := append(&f.stale, j)
	return n == 1 && err == nil
}

@(private = "file")
Row_Keys :: struct {
	num: [TABLE_SORT_KEYS_MAX]f64,
	key: [TABLE_SORT_KEYS_MAX]string,
}

@(private = "file")
row_keys :: proc(doc: ^Document, j: int, buf, key: []u8, allocator := context.temp_allocator) -> (k: Row_Keys, ok: bool) {
	off := base.rows_at(&doc.table_sort.starts, j)
	n := base.pt_read(&doc.pt, off, buf[:base.pt_line_end_cap(&doc.pt, off, RENDER_LINE_CAP) - off])
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	s := &doc.table_sort
	for sk, i in s.keys[:s.nkeys] {
		t := order_value(string(buf[:n]), table_delim_of(doc), sk.col, key)
		if sk.numeric && t != "" {k.num[i] = sort_number(t)}
		k.key[i] = strings.clone(t, allocator)
	}
	return k, !base.pt_faulted(&doc.pt)
}

// Does row `a` stand above row `b`? THE rules of a sort, once here for the row that moves and
// once in the ranks that table_run.odin gives (ranks_of): a random test holds them together.
//
// The first key that tells the two apart decides. An empty cell follows the direction, first
// upwards and last downwards, and is never compared as a value: as a number it would be a
// zero. Rows that are the same in every key stand as in the file, in both directions.
@(private = "file")
row_above_by :: proc(s: ^Table_Sort, a, b: Row_Keys, ja, jb: int) -> bool {
	for k, i in s.keys[:s.nkeys] {
		ea, eb := a.key[i] == "", b.key[i] == ""
		if ea != eb {return ea != k.desc}
		if ea {continue}
		if k.numeric {
			if a.num[i] != b.num[i] {return a.num[i] > b.num[i] if k.desc else a.num[i] < b.num[i]}
		} else if a.key[i] != b.key[i] {
			return a.key[i] > b.key[i] if k.desc else a.key[i] < b.key[i]
		}
	}
	return ja < jb
}

// Rows with other values go to the places those give them, and show or hide by them. About
// 24 rows are read for each, of ten million. `fresh`: rows from this number on were added and
// stand nowhere yet.
//
// False, and nothing is changed: a value in a column of numbers is no number now, so the
// whole order is another one; or a row could not be read.
@(private = "file")
rows_move :: proc(doc: ^Document, rows: []int, fresh: int) -> bool {
	s, f := &doc.table_sort, &doc.table_filter
	filtered := table_filtered(doc)
	if filtered {filter_fresh(doc)}
	if !table_sorted(doc) {
		if filtered {for j in rows {base.shown_set(&f.shown, nil, j, row_shows(f, j))}}
		return true
	}
	buf := make([]u8, RENDER_LINE_CAP, context.temp_allocator)
	key := make([]u8, RENDER_LINE_CAP, context.temp_allocator)
	mine := make([]Row_Keys, len(rows), context.temp_allocator)
	if len(key) == 0 || len(mine) != len(rows) {return false}
	for j, i in rows {
		ok: bool
		if mine[i], ok = row_keys(doc, j, buf, key); !ok {return false}
		for k, n in s.keys[:s.nkeys] {if k.numeric && mine[i].key[n] != "" && !table_is_number(mine[i].key[n]) {return false}}
	}
	// All of them out before the first goes in: between rows that are not in order nothing
	// can be looked up.
	was := make([]int, len(rows), context.temp_allocator)
	for j, i in rows {
		if j >= fresh {continue}
		if filtered {base.shown_set(&f.shown, &s.order, j, false)}
		was[i] = base.order_place(&s.order, j)
		base.order_remove(&s.order, j)
	}
	good := true
	for j, i in rows {
		place := 0
		if good {
			lo, hi := 0, base.order_count(&s.order)
			for lo < hi && good {
				mid := (lo + hi) / 2
				// A row that waits with another value (table_late_in) says nothing about its place.
				at := mid
				r := base.order_row(&s.order, at)
				for slice.contains(s.late[:], r) && at < hi {
					at += 1
					r = base.order_row(&s.order, at) if at < hi else -1
				}
				if at == hi {
					hi = mid
					continue
				}
				other: Row_Keys
				other, good = row_keys(doc, r, buf, key)
				if row_above_by(s, other, mine[i], r, j) {lo = at + 1} else {hi = mid}
			}
			place = lo
		}
		if !good {
			// A read was refused. The rows go back, so the order is whole; it is made again.
			place = min(was[i], base.order_count(&s.order))
		}
		if !base.order_insert(&s.order, place, j) {
			doc.no_memory = true
			table_view_reset(doc)
			return true
		}
		if filtered {base.shown_set(&f.shown, &s.order, j, row_shows(f, j))}
	}
	return good
}

// The row that begins at `off` goes to where its values belong in the live sort.
@(optimization_mode = "favor_size")
table_resort :: proc(doc: ^Document, off: int) {
	if !table_sorted(doc) {return}
	j := base.rows_find(&doc.table_sort.starts, off)
	if j < 0 || base.rows_at(&doc.table_sort.starts, j) != off {return}
	r := [1]int{j}
	if i, late := slice.linear_search(doc.table_sort.late[:], j); late {unordered_remove(&doc.table_sort.late, i)}
	if !rows_move(doc, r[:], max(int)) {sort_again(doc)}
}

@(private = "file")
sort_again :: proc(doc: ^Document) {
	// Most often a text in a column of numbers. The view stays as it is until the new order is
	// made, and does not go to its top: this is an edit and not a sort that was asked for.
	if table_run_covers(doc) {return}
	keys, n := doc.table_sort.keys, doc.table_sort.nkeys
	table_run_say(doc.gen, table_run_ask(doc, {sort = true, keys = keys, nk = n, lost_sort = true}), true)
}

// The offsets go along with an edit of [at, at+n), before it is made (pt_edit_replace). A
// line break that comes or goes makes other rows, so the view ends; what adds rows on
// purpose holds the view back meanwhile (table_view_hold).
//
// Not only in the table: what is kept must be true for as long as it is kept.
table_sort_shift :: proc(doc: ^Document, at, n: int, text: []u8) {
	s := &doc.table_sort
	if base.rows_len(&s.starts) == 0 {return}
	if n == 0 && at == doc.pt.length && base.rows_len(&s.starts) >= table_inplace_min && (slice.contains(text, '\n') || len(text) > 0 && table_byte_at(doc, at - 1) == '\n') {
		if s.tail == 0 {s.tail = at + 1} // the rows that are there stay as they are
		return
	}
	if s.tail > 0 {
		if at + n >= s.tail - 1 {
			table_view_reset(doc, text = true)
			return
		}
		s.tail += len(text) - n
	}
	j := base.rows_find(&s.starts, at)
	// A row can come or go with no line break: the first half of a line that another program
	// writes, or the only cell of the last row.
	if at + n >= doc.pt.length && (n == 0) != (len(text) == 0) && (at == 0 || table_byte_at(doc, at - 1) == '\n') {
		table_view_reset(doc, text = true)
		return
	}
	if slice.contains(text, '\n') || n > 0 && sort_range_has_newline(doc, at, n) || j >= 0 && !filter_stale(&doc.table_filter, j) {
		table_view_reset(doc, text = true)
		return
	}
	if s.nkeys > 0 && j >= 0 && !slice.contains(s.late[:], j) {
		if n_, err := append(&s.late, j); n_ != 1 || err != nil || len(s.late) > TABLE_INPLACE_ROWS {
			table_view_reset(doc, text = true)
			return
		}
	}
	// A quote that comes or goes can put every row below inside a cell, or out of it.
	if j < s.inside_n && !row_ends_same(doc, j, at, n, text) {s.inside_n = j + 1}
	base.rows_shift(&s.starts, at, len(text) - n)
}

// Does the line of row `j` (-1: one before the rows) end inside a cell, or outside, as it
// does now, when `text` stands in the place of [at, at+n)?
@(private = "file")
row_ends_same :: proc(doc: ^Document, j, at, n: int, text: []u8) -> bool {
	if j < 0 {return false}
	from := base.rows_at(&doc.table_sort.starts, j)
	end := base.pt_line_end_cap(&doc.pt, at + n, RENDER_LINE_CAP)
	if at - from > RENDER_LINE_CAP || table_line_capped(doc, at + n, end) {return false}
	buf := make([]u8, end - from, context.temp_allocator)
	if base.pt_read(&doc.pt, from, buf) != end - from {return false}
	in_, _ := table_row_inside(doc, from)
	st := base.Csv_Scan.Quoted if in_ else .Field_Start
	d := table_delim_of(doc)
	lf := [1]u8{'\n'}
	was := base.csv_scan(base.csv_scan(st, buf, d), lf[:], d)
	now := base.csv_scan(base.csv_scan(st, buf[:at - from], d), text, d)
	return was == base.csv_scan(base.csv_scan(now, buf[at - from + n:], d), lf[:], d)
}

@(private = "file")
sort_range_has_newline :: proc(doc: ^Document, at, n: int) -> bool {
	buf: [512]u8
	for off := 0; off < n; {
		c := min(len(buf), n - off)
		got := base.pt_read(&doc.pt, at + off, buf[:c])
		if slice.contains(buf[:got], '\n') || got != c {return true} // not seen: the safe answer
		off += c
	}
	return false
}

// --- an edit of a few rows of a large table ------------------------------------------------

// The live view, taken out of the document while the text changes under it.
Table_View :: struct {
	sort:   Table_Sort,
	filter: Table_Filter,
	wanted: Table_Spec, // what was being made (table_run.odin), when `making`
	making: bool,
}

@(optimization_mode = "favor_size")
table_view_hold :: proc(doc: ^Document) -> (v: Table_View) {
	v.wanted, v.making = table_run_take(doc)
	v.sort, v.filter = doc.table_sort, doc.table_filter
	doc.table_sort, doc.table_filter = {}, {}
	return
}

// The text is the one it was: the view too, and what was being made is made.
@(optimization_mode = "favor_size")
table_view_back :: proc(doc: ^Document, v: ^Table_View) {
	table_view_reset(doc)
	doc.table_sort, doc.table_filter = v.sort, v.filter
	v.sort, v.filter = {}, {}
	if v.making {table_run_ask(doc, v.wanted, wait = false)}
	v^ = {}
}

// Can it stay, with only the changed rows moved?
table_view_stays :: proc(doc: ^Document, v: ^Table_View, rows: int) -> bool {
	return !v.making && rows <= TABLE_INPLACE_ROWS && base.rows_len(&v.sort.starts) >= table_inplace_min
}

Row_Shift :: struct {
	at, d: int, // the bytes behind `at` are `d` further on
}

// The view goes on over the new text: `shifts` from the last to the first, `lines` where a
// changed row begins now, `added` where each new one at the end does. False: it could not, and
// is what it was, for table_view_put.
table_view_go_on :: proc(doc: ^Document, v: ^Table_View, shifts: []Row_Shift, lines, added: []int) -> bool {
	n := base.rows_len(&v.sort.starts)
	for e in shifts {base.rows_shift(&v.sort.starts, e.at, e.d)}
	rows := make([dynamic]int, 0, len(lines) + len(added), context.temp_allocator)
	for p in lines {
		// The rows must be where the text says, or everything after this writes into wrong ones.
		j := base.rows_find(&v.sort.starts, p)
		if j < 0 || base.rows_at(&v.sort.starts, j) != p || !row_true(doc, v, j) || j + 1 < n && !row_true(doc, v, j + 1) {return false}
		append(&rows, j)
	}
	if n > 0 && !row_true(doc, v, n - 1) {return false}
	f := &v.filter
	for p, i in added {
		j := n + i
		if !base.rows_push(&v.sort.starts, p) {return false}
		if len(v.sort.inside) > 0 && j >> 6 >= len(v.sort.inside) {append(&v.sort.inside, 0)}
		if v.sort.inside_n == j {v.sort.inside_n = j + 1} // new_rows: outside of every cell
		if f.active {
			if !base.big_push(&f.ids, VALUE_NEW) || !base.shown_grow(&f.shown, j + 1) {return false}
			if len(f.pass) > 0 && j >> 6 >= len(f.pass) {append(&f.pass, 0)}
		}
		append(&rows, j)
	}
	when NEWTPAD_TESTS {table_went_on += 1}
	table_view_back(doc, v)
	for j in rows {
		// A quote that came or went: is the row below still where it says, inside a cell or not?
		if s := &doc.table_sort; j + 1 < s.inside_n {
			p := base.rows_at(&s.starts, j)
			q := base.rows_at(&s.starts, j + 1)
			if q - p > RENDER_LINE_CAP {
				s.inside_n = j + 1
			} else {
				was, _ := table_row_inside(doc, p)
				next, _ := table_row_inside(doc, q)
				line := make([]u8, q - p, context.temp_allocator)
				if base.pt_read(&doc.pt, p, line) != q - p || base.csv_scan_in_quote(base.csv_scan(.Quoted if was else .Field_Start, line, table_delim_of(doc))) != next {s.inside_n = j + 1}
			}
		}
		if filter_stale(&doc.table_filter, j) {continue}
		doc.no_memory = true
		table_view_reset(doc)
		return true
	}
	if !rows_move(doc, rows[:], n) {
		// (rows_move left an order that is whole, or nothing of the new rows in it.)
		again := table_view_hold(doc)
		_ = table_view_put(doc, &again)
	}
	return true
}

// After an undo or a redo: the text was `old`. The rows that differ take their places, when
// they are few and no line came or went. False: table_view_put.
table_view_undone :: proc(doc: ^Document, v: ^Table_View, old: ^base.Node) -> bool {
	if !table_view_stays(doc, v, 0) {return false}
	hunks := base.pt_hunks(old, doc.pt.root, TABLE_INPLACE_ROWS) or_return
	bytes := 0
	for h in hunks {bytes += h.old_n + h.new_n}
	if bytes > 1 << 20 {return false}
	rows := make([dynamic]int, 0, len(hunks), context.temp_allocator)
	shifts := make([]Row_Shift, len(hunks), context.temp_allocator)
	if len(shifts) != len(hunks) {return false}
	for h, i in hunks {
		if h.new_n > 0 && sort_range_has_newline(doc, h.new_at, h.new_n) {return false}
		// (The old text is not there to be read. A line that went is seen below: the rows after
		// it do not begin where a line does, or there is one too many.)
		shifts[len(hunks) - 1 - i] = {h.old_at, h.new_n - h.old_n}
		// The rows of what is between are in one line: that of the hunk.
		p, exact := base.pt_line_start_cap(&doc.pt, h.new_at, RENDER_LINE_CAP)
		if !exact {return false}
		if len(rows) == 0 || rows[len(rows) - 1] != p {append(&rows, p)}
	}
	// Rows that began inside a part that went: a line went with them.
	for h in hunks {
		if h.old_n > 0 && base.rows_find(&v.sort.starts, h.old_at) != base.rows_find(&v.sort.starts, h.old_at + h.old_n) {return false}
	}
	first, fok := table_first_data_row(doc)
	if !fok || len(rows) == 0 || rows[0] < first {return false} // the header changed, or there is none
	return table_view_go_on(doc, v, shifts, rows[:], nil)
}

when NEWTPAD_TESTS {
	table_went_on: int // how often an edit of a few rows kept the view
}

@(private = "file")
row_true :: proc(doc: ^Document, v: ^Table_View, j: int) -> bool {
	p := base.rows_at(&v.sort.starts, j)
	return p >= 0 && p < doc.pt.length && (p == 0 || table_byte_at(doc, p - 1) == '\n')
}

// The same sort and filter over a text that is another one: columns, directions, check marks
// and values mean the same there, and the rows are looked for again. A value the column has not any
// more has no check mark, and a new one has one. `v` is used up.
@(optimization_mode = "favor_size")
table_view_put :: proc(doc: ^Document, v: ^Table_View) -> Table_Undo_Result {
	waits := !v.making // the wait was used up by the run that this one follows
	spec, ok := table_view_spec(v)
	if !ok {return {}}
	table_view_reset(doc)
	spec.top = false
	return table_run_ask(doc, spec, waits)
}

// All that a view shows and that was asked for, as one request. `v` is used up. Not ok: nothing.
table_view_spec :: proc(v: ^Table_View) -> (spec: Table_Spec, ok: bool) {
	spec = v.wanted
	if !v.making {spec = {}}
	if !spec.sort && v.sort.nkeys > 0 {spec.sort, spec.keys, spec.nk = true, v.sort.keys, v.sort.nkeys}
	// (With `keep` one condition more was being looked for: `spec` has all of them, and the
	// filter that they belong to is the live one.)
	if (!spec.filter || spec.keep) && v.filter.active {
		if !spec.filter {spec.pins, v.filter.pins = v.filter.pins, nil} else {table_pins_free(&v.filter.pins)}
		spec.filter, spec.keep, spec.col = true, false, v.filter.col
		spec.prior, spec.has_prior = v.filter, true
		v.filter = {}
	}
	base.order_free(&v.sort.order)
	base.rows_free(&v.sort.starts)
	delete(v.sort.inside)
	filter_free(&v.filter)
	v^ = {}
	if !spec.sort && !spec.filter {
		table_spec_free(&spec)
		return
	}
	spec.lost_sort, spec.lost_filter = true, true
	return spec, true
}

// Rows with other values go to their places: not the one that the user is in (table_owe).
table_late_in :: proc(doc: ^Document) {
	s := &doc.table_sort
	if len(s.late) == 0 {return}
	c, _ := table_cur(doc)
	// (Nobody has gone to a cell yet: the first one of the view is nobody's row.)
	here := base.rows_find(&s.starts, c.p) if !c.head && !c.below && (doc.cursor > 0 || doc.table_headerless) else -1
	rows := make([dynamic]int, 0, len(s.late), context.temp_allocator)
	stays := false
	for j in s.late {if j == here {stays = true} else {append(&rows, j)}}
	clear(&s.late)
	if stays {append(&s.late, here)}
	if len(rows) == 0 {return}
	if doc.table_cur.owed {
		o := base.rows_find(&s.starts, doc.table_cur.owed_p)
		if slice.contains(rows[:], o) {doc.table_cur.owed = false}
	}
	if !rows_move(doc, rows[:], max(int)) {sort_again(doc)}
}

// The lines that came to the end of the text become rows. More than a few, and the order is
// made again.
table_tail_in :: proc(doc: ^Document) {
	from := doc.table_sort.tail - 1
	doc.table_sort.tail = 0
	pending, making := table_run_take(doc)
	v := Table_View{sort = doc.table_sort, filter = doc.table_filter}
	doc.table_sort, doc.table_filter = {}, {}
	lines: []int
	news := make([dynamic]int, 0, 16, context.temp_allocator)
	n := base.rows_len(&v.sort.starts)
	last := [1]int{base.rows_at(&v.sort.starts, n - 1)}
	p := from
	if from > 0 && table_byte_at(doc, from - 1) != '\n' { // the last line goes on
		lines = last[:]
		e, known := base.pt_line_end_ex(&doc.pt, from)
		p = e + 1 if known else doc.pt.length
	}
	for p < doc.pt.length && len(news) <= TABLE_INPLACE_ROWS {
		append(&news, p)
		e, known := base.pt_line_end_ex(&doc.pt, p)
		if !known {break}
		p = e + 1
	}
	res: Table_Undo_Result
	if p < doc.pt.length || base.pt_faulted(&doc.pt) || !table_view_go_on(doc, &v, nil, lines, news[:]) {res = table_view_put(doc, &v)}
	table_run_say(doc.gen, res, true)
	if making {table_run_ask(doc, pending, wait = false)}
}
