// Layer: program -- MAKING THE ORDER OF A TABLE: a sort and a column filter need every row,
// and that takes seconds for ten million of them.
//
// A WORKER READS THE TEXT, once, from a view of it, as a save and the line endings do
// (lineend.odin). The main thread waits TABLE_RUN_WAIT_MS; for a table of some hundred
// thousand rows that is all of it. A longer one goes on, the tab says "Sorting the table,
// 40%" with Cancel, and the table can be read and scrolled as it was. Then the new order is
// put in its place in one step. (g_save_wait_ms 0: all of it on this thread.)
//
// NO ROW SHOWS EARLY. The first row of a sort can be the last one that is read, and a list of
// values without the last one would hide rows that nobody could bring back.
//
// WHAT WAS ASKED FOR LAST IS WHAT THE TABLE SHOWS IN THE END: these columns, this filter, these
// check marks. An order is for one text, so when the text changes the work begins again, for
// the same request: after an edit, an undo, lines of another program and a reload. A run that
// waits for the text to be whole again is a WISH (run_wish): a run without a thread. Only the
// user takes a request back, by Cancel, by clearing it, by another one or by leaving the table.
//
// A read that is refused, or a file that is another one at the end, gives no order: a wrong
// one looks like a right one. It is said, and the request waits for the next text (`parked`).
//
// AN ORDER THAT LANDS CHANGES WHERE ROWS ARE DRAWN AND NOTHING ELSE. The user went on working
// while it was made. So the current cell, the marked cells and an open cell stay with the rows
// they are on, by their place in the file, and the conditions of the filter stay all. Marked
// rows that are no neighbors in the new order are marked no more. The view goes to the first
// row, as after a click on a name, only when the user has not moved or scrolled since; and a list of values
// opens only then. (run_finish; a run that is ready within the wait is a part of the click,
// and nobody could do a thing in it.)
//
// THE LIMIT IS THE MEMORY OF THE PC (run_room), never a number of rows.
package main

import "base:intrinsics"
import "core:bytes"
import fmt "src:say"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import base "src:base"
import plat "src:platform"

TABLE_RUN_WAIT_MS :: 35 // a click ends within 50 with it

// What is asked for. Its strings and `prior` are its own (table_spec_free).
Table_Spec :: struct {
	sort:      bool,
	keys:      [TABLE_SORT_KEYS_MAX]Sort_Key,
	nk:        int,
	filter:    bool,
	col:       int,
	pins:      [dynamic]Table_Pin,
	keep:      bool, // the filter that is live stays, and gets `pins`
	only:      string, // nothing but this value has a check mark, when `one`
	one:       bool,
	prior:     Table_Filter, // the check marks are those of this one, when `has_prior`
	has_prior: bool,
	top:       bool, // the view goes to the first row
	list:      bool, // the list of the values opens
	list_at:   [2]f32,
	list_kbd:  bool,
	// What stands there now is no order of this text, or nothing stands there any more: when
	// the run fails or is canceled, it goes.
	lost_sort, lost_filter: bool,
	from:      Run_From, // when it was asked for
}

@(private = "file")
Run_From :: struct {
	set:         bool,
	cursor, top: int,
	puts:        int, // Table_Cur.puts
}

// Has the user gone somewhere else since, or begun to type?
@(private = "file")
run_moved :: proc(doc: ^Document, f: Run_From) -> bool {
	return doc.table_editing || doc.cursor != f.cursor || doc.table_cur.puts != f.puts || doc.top != f.top
}

table_spec_free :: proc(s: ^Table_Spec) {
	table_pins_free(&s.pins)
	delete(s.only)
	filter_free(&s.prior)
	s^ = {}
}

Table_Run :: struct {
	doc:      ^Document, // doc_close stops the run first
	gen:      u64,
	spec:     Table_Spec,
	revision: u64, // the text that is read
	here:     bool, // all of it was in Newtpad's own hands at the start (doc_text_here)
	delim:    u8,
	first:    int, // where the first row of data can begin
	cols:     [dynamic]Run_Col, // the columns that are looked at, from the left
	started:  time.Tick,
	// The worker's: nothing of it is touched here until `done`.
	view:     base.Piece_Table,
	fsrc:     ^plat.File_Source,
	parked:   bool, // it failed for now: it begins again when the text is another one
	held:     bool, // it is a background job of the source since before its thread began
	failed:   Table_Undo_Drop, // all of it; .Kept: it was made
	no_col:   bool, // ...but the filter's column is in no row
	starts:   base.Row_Starts,
	inside:   [dynamic]u64,
	keys:     [TABLE_SORT_KEYS_MAX]Run_Key,
	order:    base.Row_Order,
	filter:   Table_Filter,
	peak:     int, // bytes it had at most, about (tablelargeperf)
	th:       ^thread.Thread,
	woke:     sync.Sema,
	cancel, done: bool, // atomic
	loose:    bool, // atomic: the worker reads `spec` no more
	// How far it is. Atomic: bytes read; the values put in order, of twice how many; and how
	// many columns are done.
	pos, step, step_n, col_n: int,
	pct:      int, // what was said last: it never goes back
	shows:    bool, // the tab says it: (table_run_settle)
}

@(private = "file")
Run_Col :: struct {
	col:  int,
	val:  string, // of the row in hand: without quotes and the spaces around it
}

@(private = "file")
Run_Key :: struct {
	values: base.Value_Table,
	ids:    base.Big(u32),
}

@(private = "file")
g_runs: [dynamic]^Table_Run
// Those that nobody wants any more, until their workers have seen it. The window does not
// wait for that; doc_close does, because they read the document's text.
@(private = "file")
g_gone: [dynamic]^Table_Run

@(private = "file")
g_filters: int

// What ended without the user looking: said in the next frame.
@(private = "file")
Run_Said :: struct {
	gen:  u64,
	text: string, // heap
}
@(private = "file")
g_said: [dynamic]Run_Said

// A list of values that is ready to open.
@(private = "file")
g_list: struct {
	gen: u64,
	col: int,
	at:  [2]f32,
	kbd: bool,
	late: bool, // the user has seen frames since it was asked for
}

when NEWTPAD_TESTS {
	// Runs on the worker before each piece.
	table_run_hook: proc(pos: int, cancel: ^bool)
	// The memory of the last run that landed, for tablelargeperf.
	table_run_peak: int
	table_run_landed: int // how many have
	// The worker of a driven window waits so long before it reads, so that somebody can act
	// meanwhile (randomuser.py): NEWTPAD_TEST_TABLE_SLOW, in ms.
	table_run_slow_ms: int
}

@(private = "file")
run_of :: proc(d: ^Document) -> ^Table_Run {
	for r in g_runs {if r.doc == d && d != nil {return r}}
	return nil
}
table_run_on :: proc(d: ^Document) -> bool {
	r := run_of(d)
	return r != nil && !r.parked
}
// Does a worker still read the text?
table_run_reads :: proc(d: ^Document) -> bool {
	for r in g_gone {if r.doc == d {return true}}
	return run_of(d) != nil
}

// The keys that are being sorted by.
table_run_keys :: proc(d: ^Document) -> (keys: [TABLE_SORT_KEYS_MAX]Sort_Key, n: int, ok: bool) {
	r := run_of(d)
	if r == nil || !r.spec.sort || r.parked {return}
	return r.spec.keys, r.spec.nk, true
}

// --- the worker -----------------------------------------------------------------------

@(private = "file")
run_worker :: proc(data: rawptr) {
	r := (^Table_Run)(data)
	run_work(r)
	run_release(r)
	intrinsics.atomic_store(&r.done, true)
	sync.sema_post(&r.woke)
}

@(private = "file")
run_release :: proc(r: ^Table_Run) {
	if r.held {plat.file_source_release(r.fsrc)}
	r.held = false
}

@(private = "file")
run_stopped :: #force_inline proc(r: ^Table_Run) -> bool {return intrinsics.atomic_load_explicit(&r.cancel, .Relaxed)}

// Is there memory for `more` bytes, and does the PC keep a part for the rest? Windows gives
// out more than there is, and then everything on the PC crawls: the answer comes before that.
@(private = "file")
run_room :: proc(r: ^Table_Run, more: int) -> bool {
	if r.view.length < 1 << 20 {return true} // it needs less than what is kept free
	free, total := plat.memory_free()
	return total == 0 || free - i64(more) > min(total / 10, 2 << 30)
}

@(private = "file")
run_bytes :: proc(r: ^Table_Run, more := 0) {
	n := more + r.starts.steps.n * 4 + len(r.starts.spans) * 8 + r.filter.values.bytes + r.filter.ids.n * 4
	for k in r.keys {n += k.values.bytes + k.ids.n * 4}
	r.peak = max(r.peak, n)
}

@(private = "file")
run_work :: proc(r: ^Table_Run) {
	defer for &k in r.keys {
		base.value_free(&k.values)
		base.big_free(&k.ids)
	}
	defer intrinsics.atomic_store(&r.loose, true) // before those: they can take a while
	for &k in r.keys {k.values.stop = &r.cancel}
	r.filter.values.stop = &r.cancel
	r.failed = run_read(r)
	run_bytes(r)
	if r.failed == .Kept && r.spec.sort {r.failed = run_sort(r)}
	if r.failed == .Kept && r.spec.filter && !r.no_col {r.failed = run_filter(r)}
	r.filter.values.stop, r.filter.values.done = nil, nil // it outlives the run
}

// The cells of one row that are asked for. `buf` holds a line.
@(private = "file")
run_cells :: proc(r: ^Table_Run, line: string, buf: []u8) {
	pos, w, used := 0, 0, 0
	for c := 0; w < len(r.cols); c += 1 {
		f, ok := base.csv_next_field(line, r.delim, &pos)
		if !ok {break}
		if r.cols[w].col != c {continue}
		val := line[f.s:f.e]
		if f.quoted {
			val = base.csv_field_value_into(line, f, buf[used:])
			used += len(val)
		}
		r.cols[w].val = strings.trim_space(val)
		if r.spec.filter && c == r.spec.col {r.no_col = false}
		w += 1
	}
	for &c in r.cols[w:] {c.val = ""} // the row is too short: it has nothing there
}

@(private = "file")
run_cell :: proc(r: ^Table_Run, col: int) -> string {
	for c in r.cols {if c.col == col {return c.val}}
	return ""
}

@(private = "file")
bit_push :: proc(bits: ^[dynamic]u64, j: int, on: bool) -> bool {
	for len(bits) <= j >> 6 {if n, err := append(bits, 0); n != 1 || err != nil {return false}}
	if on {bits[j >> 6] |= 1 << uint(j & 63)}
	return true
}

@(private = "file")
run_row :: proc(r: ^Table_Run, at: int, line: []u8, in_quote: bool, buf: []u8) -> bool {
	j := base.rows_len(&r.starts)
	base.rows_push(&r.starts, at) or_return
	if in_quote || len(r.inside) > 0 {bit_push(&r.inside, j, in_quote) or_return}
	line := line
	if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
	run_cells(r, string(line), buf)
	s := &r.spec
	if s.sort {
		for k, i in s.keys[:s.nk] {
			id := base.value_add(&r.keys[i].values, run_cell(r, k.col)) or_return
			base.big_push(&r.keys[i].ids, u32(id)) or_return
		}
	}
	if s.filter && !s.keep {
		id := base.value_add(&r.filter.values, run_cell(r, s.col)) or_return
		base.big_push(&r.filter.ids, u32(id)) or_return
	}
	if len(s.pins) > 0 {
		all := true
		for p in s.pins {all &&= run_cell(r, p.col) == p.val}
		bit_push(&r.filter.pass, j, all) or_return
	}
	return true
}

// Once over the text, line by line. A row is a line of the file; of a very long one only what
// the table shows is looked at.
@(private = "file")
run_read :: proc(r: ^Table_Run) -> Table_Undo_Drop {
	STEP :: 4 * base.SRC_BLOCK
	block, cell := make([]u8, RENDER_LINE_CAP + STEP), make([]u8, RENDER_LINE_CAP)
	defer delete(block)
	defer delete(cell)
	if len(block) == 0 || len(cell) == 0 {return .No_Memory}
	st: base.Csv_Scan
	have, tries := 0, 0
	when NEWTPAD_TESTS {for time.duration_milliseconds(time.tick_since(r.started)) < f64(table_run_slow_ms) && !run_stopped(r) {time.sleep(time.Millisecond)}}
	long := false // the line in hand is counted already: only its end is looked for
	for pos := 0; pos < r.view.length; {
		if run_stopped(r) {return .Stopped}
		when NEWTPAD_TESTS {if table_run_hook != nil {table_run_hook(pos, &r.cancel)}}
		if pos >> 24 != (pos + STEP) >> 24 || pos == 0 {
			// Every 16 MB, for what they can bring: the values' table doubles.
			grow := len(r.filter.values.slots) * 16
			for k in r.keys {grow += len(k.values.slots) * 16}
			if !run_room(r, grow + 32 << 20) {return .No_Memory}
		}
		// Whole steps of the file, so that its hashes are looked at (file_source.odin).
		n := base.pt_read(&r.view, pos, block[have:have + STEP])
		if r.view.fault || n == 0 {
			// Another program has the file open for itself, often only for a moment.
			if n == 0 || r.fsrc == nil || tries >= 20 || plat.file_source_state(r.fsrc) >= .Changed {return .Unreadable}
			r.view.fault = false
			tries += 1
			time.sleep(50 * time.Millisecond)
			continue
		}
		from := pos - have
		data := block[:have + n]
		pos += n
		i := 0
		for i < len(data) {
			e := bytes.index_byte(data[i:], '\n')
			whole := e >= 0 || pos >= r.view.length
			if e < 0 {e = len(data) - i}
			if !whole && e < RENDER_LINE_CAP && !long {break} // the rest of it comes
			line := data[i:i + e]
			if !long && from + i >= r.first {
				if !run_row(r, from + i, line[:min(e, RENDER_LINE_CAP)], base.csv_scan_in_quote(st), cell) {return .Stopped if run_stopped(r) else .No_Memory}
			}
			next := min(i + e + 1, len(data))
			if st != .Field_Start || long || !whole || bytes.index_byte(line, '"') >= 0 {st = base.csv_scan(st, data[i:next], r.delim)}
			long = !whole
			i = next
		}
		have = len(data) - i
		copy(block, data[i:])
		intrinsics.atomic_store(&r.pos, pos)
	}
	return .Kept if base.rows_len(&r.starts) > 0 else .No_Rows
}

@(private = "file")
run_step :: proc(r: ^Table_Run, v: ^base.Value_Table) {
	intrinsics.atomic_store(&r.step, 0)
	intrinsics.atomic_store(&r.step_n, 2 * base.value_count(v))
	v.done = &r.step
}

// The place of each value in the sort: values that count as the same have the same one. The
// empty one is before all others, so after them when the arrow points down. (row_above_by,
// table_order.odin, says the same of two rows.)
@(private = "file")
ranks_of :: proc(r: ^Table_Run, k: ^Run_Key, key: ^Sort_Key) -> (ranks: []u32, n: int) {
	v := &k.values
	base.value_slots_free(v)
	m := base.value_count(v)
	key.numeric = false
	for i in 0 ..< m {
		if s := base.value_at(v, i); s != "" {
			key.numeric = table_is_number(s)
			if !key.numeric {break}
		}
		if i & 0xFFFF == 0 && run_stopped(r) {return}
	}
	run_step(r, v)
	order := base.value_order(v, .Number if key.numeric else .Text, sort_number)
	if order == nil {return}
	defer delete(order)
	ranks = make([]u32, m)
	if len(ranks) != m {return nil, 0}
	for o, i in order {
		// (value_order leaves the number itself in `key`: the same number, the same place.)
		if i > 0 && !(key.numeric && order[i - 1].key == o.key) {n += 1}
		ranks[o.i] = u32(n)
	}
	n += 1
	if key.desc {for &x in ranks {x = u32(n - 1) - x}}
	return
}

@(private = "file")
run_sort :: proc(r: ^Table_Run) -> Table_Undo_Drop {
	n := base.rows_len(&r.starts)
	fail :: proc(r: ^Table_Run) -> Table_Undo_Drop {return .Stopped if run_stopped(r) else .No_Memory}
	if !run_room(r, n * 14) {return .No_Memory}
	perm, next := make([]u32, n), []u32{}
	defer delete(next)
	defer delete(perm)
	if len(perm) != n {return .No_Memory}
	// The last key first: each pass keeps the order of the one before among equals, and the
	// first pass that of the file.
	for i := r.spec.nk - 1; i >= 0; i -= 1 {
		k := &r.keys[i]
		if !run_room(r, base.value_count(&k.values) * 20) {return .No_Memory}
		ranks, m := ranks_of(r, k, &r.spec.keys[i])
		if ranks == nil {return fail(r)}
		defer delete(ranks)
		run_bytes(r, n * 8 + base.value_count(&k.values) * 16)
		base.value_free(&k.values)
		intrinsics.atomic_add(&r.col_n, 1)
		at := make([]u32, m + 1)
		defer delete(at)
		if len(at) != m + 1 {return .No_Memory}
		for j in 0 ..< n {
			if j & 0x3FFFF == 0 && run_stopped(r) {return .Stopped}
			at[ranks[base.big_at(&k.ids, j)] + 1] += 1
		}
		for x in 1 ..= m {at[x] += at[x - 1]}
		if i < r.spec.nk - 1 {
			next = perm
			perm = make([]u32, n)
			if len(perm) != n {return .No_Memory}
		}
		for x in 0 ..< n {
			if x & 0x3FFFF == 0 && run_stopped(r) {return .Stopped}
			j := x if i == r.spec.nk - 1 else int(next[x])
			p := &at[ranks[base.big_at(&k.ids, j)]]
			perm[p^] = u32(j)
			p^ += 1
		}
		delete(next)
		next = nil
		base.big_free(&k.ids)
	}
	ok: bool
	if r.order, ok = base.order_make(perm, &r.cancel); !ok {return fail(r)}
	perm = nil // the order's now
	return .Kept
}

// The list of the values in order, the check marks, and which rows show.
@(private = "file")
run_filter :: proc(r: ^Table_Run) -> Table_Undo_Drop {
	f, s := &r.filter, &r.spec
	if s.keep {return .Kept}
	v := &f.values
	n, m := f.ids.n, base.value_count(v)
	if !run_room(r, m * 24 + n / 4) {return .No_Memory}
	base.value_slots_free(v)
	for i in 0 ..< m {
		if t := base.value_at(v, i); t != "" {
			f.numeric = table_is_number(t)
			if !f.numeric {break}
		}
	}
	run_step(r, v)
	order := base.value_order(v, .List_Number if f.numeric else .List, sort_number)
	if order == nil {return .Stopped if run_stopped(r) else .No_Memory}
	defer delete(order)
	if m > 0 && base.value_at(v, int(order[0].i)) == "" { // the empty one is the last of the list
		first := order[0]
		copy(order, order[1:])
		order[m - 1] = first
	}
	to := make([]u32, m)
	defer delete(to)
	if len(to) != m {return .No_Memory}
	for o, i in order {to[o.i] = u32(i)}
	if !base.value_renumber(v, order) {return .Stopped if run_stopped(r) else .No_Memory}
	for j in 0 ..< n {
		if j & 0x3FFFF == 0 && run_stopped(r) {return .Stopped}
		p := base.big_ptr(&f.ids, j)
		p^ = to[p^]
	}
	f.off = make([dynamic]u64, (m + 63) / 64)
	if len(f.off) * 64 < m {return .No_Memory}
	if s.has_prior {
		// Marks are remembered by value.
		for i in 0 ..< table_filter_count(&s.prior) {
			if table_filter_on(&s.prior, i) {continue}
			if i & 0xFFFF == 0 && run_stopped(r) {return .Stopped}
			if k, ok := table_value_find(f, table_filter_value(&s.prior, i)); ok {table_filter_mark(f, k, false)}
		}
	} else if s.one {
		k, ok := table_value_find(f, s.only)
		table_filter_mark_all(f, false)
		if ok {table_filter_mark(f, k, true)}
	}
	f.col, f.active = s.col, true
	ok: bool
	if f.shown, ok = base.shown_make(n); !ok {return .No_Memory}
	filter_bits(f)
	if !base.shown_count(&f.shown, &r.order if s.sort else nil) {return .No_Memory}
	return .Kept
}

// --- the start ------------------------------------------------------------------------

// Make what `spec` asks for, now or beside the window. `spec` is used up. The answer is for a
// caller that speaks itself; `.Kept` means that it was made, or is being made.
@(optimization_mode = "favor_size")
table_run_ask :: proc(doc: ^Document, spec: Table_Spec, wait := true) -> Table_Undo_Result {
	spec := spec
	if old := run_of(doc); old != nil {
		// What is being made and is not asked for again is made too.
		o_, _ := table_run_take(doc)
		o := &o_
		if o.sort && !spec.sort {spec.sort, spec.keys, spec.nk = true, o.keys, o.nk}
		if o.top && !spec.top && !run_moved(doc, o.from) {spec.top, spec.from = true, o.from}
		if o.filter && !spec.filter {
			spec.filter, spec.col, spec.pins, spec.keep, spec.only, spec.one = true, o.col, o.pins, o.keep, o.only, o.one
			spec.prior, spec.has_prior = o.prior, o.has_prior
			spec.list, spec.list_at, spec.list_kbd = o.list, o.list_at, o.list_kbd
			o.pins, o.only, o.prior = nil, "", {}
		}
		spec.lost_sort ||= o.lost_sort
		spec.lost_filter ||= o.lost_filter
		table_spec_free(o)
	}
	for &k in spec.keys[spec.nk:] {k = {col = TABLE_SORT_NONE}}
	none := Table_Undo_Result{.No_Memory if spec.sort else .Kept, .No_Memory if spec.filter else .Kept}
	r := run_new(doc, &spec)
	if r == nil {
		table_spec_free(&spec)
		doc.no_memory = true
		return none
	}
	if g_save_wait_ms == 0 {
		run_work(r)
		return run_finish(r)
	}
	n, _ := append(&g_runs, r)
	// Before the thread begins: from now on the file does not grow under the view.
	if r.fsrc != nil {
		plat.file_source_hold(r.fsrc)
		r.held = true
	}
	if n == 1 {r.th = thread.create_and_start_with_data(r, run_worker)}
	if r.th == nil {
		run_release(r)
		run_end(r)
		run_free(r)
		doc.no_memory = true
		return none
	}
	for !intrinsics.atomic_load(&r.done) {
		if !wait || g_save_wait_ms > 0 && time.duration_milliseconds(time.tick_since(r.started)) >= f64(min(g_save_wait_ms, TABLE_RUN_WAIT_MS)) {return {}}
		sync.sema_wait_with_timeout(&r.woke, time.Millisecond)
	}
	return run_finish(r)
}

@(private = "file")
run_new :: proc(doc: ^Document, spec: ^Table_Spec) -> (r: ^Table_Run) {
	r = new(Table_Run)
	if r == nil {return}
	r.doc, r.gen, r.revision, r.fsrc = doc, doc.gen, doc.revision, doc.fsrc
	r.here = doc_text_here(doc)
	r.delim = table_delim_of(doc)
	r.started = time.tick_now()
	r.no_col = spec.filter && !spec.keep
	r.first = doc.pt.length
	if first, ok := table_first_data_row(doc); ok {r.first = first}
	want :: proc(r: ^Table_Run, col: int) -> bool {
		i := 0
		for i < len(r.cols) && r.cols[i].col < col {i += 1}
		if i < len(r.cols) && r.cols[i].col == col {return true}
		ok, err := inject_at(&r.cols, i, Run_Col{col = col})
		return ok && err == nil
	}
	ok := true
	if spec.sort {for k in spec.keys[:spec.nk] {ok &&= want(r, k.col)}}
	if spec.filter && !spec.keep {ok &&= want(r, spec.col)}
	for p in spec.pins {ok &&= want(r, p.col)}
	if ok {r.view, ok = base.pt_view(&doc.pt)}
	if !ok {
		run_free(r)
		return nil
	}
	r.spec = spec^
	spec^ = {}
	if !r.spec.from.set {r.spec.from = {true, doc.cursor, doc.top, doc.table_cur.puts}}
	return
}

@(private = "file")
run_free :: proc(r: ^Table_Run) {
	base.pt_view_destroy(&r.view)
	base.rows_free(&r.starts)
	delete(r.inside)
	delete(r.cols)
	base.order_free(&r.order)
	filter_free(&r.filter)
	table_spec_free(&r.spec)
	free(r)
}

// Its worker is at its end, or is waited for.
@(private = "file")
run_end :: proc(r: ^Table_Run) {
	if r.th != nil {
		thread.join(r.th)
		thread.destroy(r.th)
		r.th = nil
	}
	for o, i in g_runs {if o == r {ordered_remove(&g_runs, i);break}}
}

// Nobody wants it any more. It looks at `cancel` after each piece of the file and in every
// long step, and goes when it has seen it (table_run_frame).
@(private = "file")
run_drop :: proc(r: ^Table_Run) {
	intrinsics.atomic_store(&r.cancel, true)
	if r.th == nil || intrinsics.atomic_load(&r.done) {
		run_end(r)
		run_free(r)
		return
	}
	for o, i in g_runs {if o == r {ordered_remove(&g_runs, i);break}}
	if n, _ := append(&g_gone, r); n != 1 {
		run_end(r)
		run_free(r)
	}
}

// --- the landing ----------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
run_finish :: proc(r: ^Table_Run, late := false) -> (res: Table_Undo_Result) {
	run_end(r)
	defer run_free(r)
	doc, s := r.doc, &r.spec
	failed := r.failed
	if doc.revision != r.revision {failed = .Text_Changed}
	if failed == .Kept && table_delim_of(doc) != r.delim {failed = .Stopped}
	// The file is what it was, or nothing lands: see eol_run_land.
	// Longer is no other file: the lines that were read are the ones it had, or a read of them
	// was refused, and the new ones are taken in when nothing reads any more (doc_grow).
	if failed == .Kept && !r.here && plat.file_source_look(doc.fsrc) == .Gone {failed = .File_Changed}
	if failed != .Kept {
		run_lost(doc, s^)
		if failed == .Unreadable || failed == .File_Changed {
			w := s^
			s^ = {}
			run_wish(doc, w, parked = true)
			s.sort, s.filter = w.sort, w.filter
		}
		if s.sort {res.sort = failed}
		if s.filter {res.filter = failed}
		return
	}
	when NEWTPAD_TESTS {
		table_run_peak = r.peak
		table_run_landed += 1
	}
	moved := run_moved(doc, s.from)
	cell, has_cell := table_cur(doc)
	marked := run_marked(doc)
	S, F := &doc.table_sort, &doc.table_filter
	S.starts, r.starts = r.starts, S.starts
	S.inside, r.inside = r.inside, S.inside
	S.inside_n = base.rows_len(&S.starts)
	S.tail = 0
	if s.sort {
		clear(&S.late)
		S.order, r.order = r.order, S.order
		S.keys, S.nkeys = s.keys, s.nk
	}
	// (A filter of other rows than these: a table that begins with another row now.)
	if F.active && !(s.filter && !s.keep) && F.shown.n != base.rows_len(&S.starts) {table_filter_clear(doc)}
	counted := false
	switch {
	case s.filter && r.no_col:
		// A filter there would hide every row at the first check mark, and say nothing.
		res.filter = .Column_Gone
	case s.filter && s.keep && F.active:
		F.pins, s.pins = s.pins, F.pins
		F.pass, r.filter.pass = r.filter.pass, F.pass
		table_filter_apply(doc)
		counted = true
	case s.filter && !s.keep:
		r.filter.pins, s.pins = s.pins, nil
		F^, r.filter = r.filter, F^
		g_filters += 1
		F.made = g_filters
		counted = s.sort || S.nkeys == 0
	}
	// Never: an order of other rows.
	if S.nkeys > 0 && base.order_len(&S.order) != base.rows_len(&S.starts) {table_sort_clear(doc)}
	if F.active && !counted && !base.shown_count_order(&F.shown, &S.order if S.nkeys > 0 else nil) {
		doc.no_memory = true
		table_view_reset(doc)
	}
	if S.nkeys == 0 && !F.active { // nothing came of it
		table_view_reset(doc)
		return
	}
	run_mark(doc, marked)
	if s.sort {doc.table_cur.owed = false} // the row stands by the value it has now
	now, _ := table_cur(doc)
	switch {
	case !late:
		if s.top && !doc.table_editing {table_sort_scroll_top(doc)}
	case has_cell && !cell.head && !cell.below && cell.p != now.p && !doc.table_editing && (doc.cursor > 0 || doc.table_headerless):
		// (The caret was in a row that the filter hid, and the cell in the next one.)
		pos, _ := table_sort_pos(doc, cell.p)
		if q, _ := table_sort_row_at(doc, pos); q == cell.p {table_cur_put(doc, cell)} else {table_sort_scroll_top(doc)} // hidden now: the first row, in sight
	case s.top && !moved:
		if off, ok := table_sort_row_at(doc, 0); ok {doc.top = off}
	}
	// The cell that they went to, or type in, stays in sight.
	if doc.table_editing || late && (doc.cursor != s.from.cursor || doc.table_cur.puts != s.from.puts) {doc.table_cur.reveal = true}
	if s.list && res.filter == .Kept && !(late && moved) {g_list = {doc.gen, s.col, s.list_at, s.list_kbd, late}}
	return
}

// The rows of a block of cells, by where they begin. None: no block, or only one row; `over`:
// more than are worth a look.
@(private = "file")
Run_Marked :: struct {
	rows: []int,
	over: bool,
}
@(private = "file")
RUN_MARKED_MAX :: 5_000

@(private = "file")
run_marked :: proc(doc: ^Document) -> (m: Run_Marked) {
	b, ok := table_block(doc)
	if !ok || !b.many || b.p0 == b.p1 {return}
	n := table_block_rows(doc, b, RUN_MARKED_MAX + 1)
	if n > RUN_MARKED_MAX {return {over = true}}
	m.rows = make([]int, n, context.temp_allocator)
	p := b.p0
	for &r in m.rows {
		r = p
		p, _ = table_step(doc, p, 1)
	}
	m.over = len(m.rows) != n
	return
}

// The same rows are marked, when they still stand together and the current cell is at an end
// of them. Else nothing is: what the next Delete takes is what is seen.
@(private = "file")
run_mark :: proc(doc: ^Document, m: Run_Marked) {
	if len(m.rows) == 0 && !m.over {return}
	cur := &doc.table_cur
	c, ok := table_cur(doc)
	lo, hi := max(int), -1
	for p in m.rows {
		pos, pok := table_sort_pos(doc, p)
		q, _ := table_sort_row_at(doc, pos)
		if !pok || q != p {ok = false;break} // the filter hides it
		lo, hi = min(lo, pos), max(hi, pos)
	}
	at, _ := table_sort_pos(doc, c.p)
	if m.over || !ok || hi - lo + 1 != len(m.rows) || at != lo && at != hi {
		cur.block = false
		return
	}
	cur.far_p, _ = table_sort_row_at(doc, hi if at == lo else lo)
}

@(private = "file")
run_lost :: proc(doc: ^Document, s: Table_Spec) {
	if s.lost_sort && s.sort {table_sort_clear(doc)}
	if s.lost_filter && s.filter {table_filter_clear(doc)}
}

// --- a request that waits for its text ---------------------------------------------------

// `spec` (used up) is asked for when the text has settled: in the next frame, or, `parked`,
// when it is another one than now.
@(private = "file")
run_wish :: proc(doc: ^Document, spec: Table_Spec, parked := false) {
	spec := spec
	r := new(Table_Run)
	if r != nil {
		if n, _ := append(&g_runs, r); n != 1 {
			free(r)
			r = nil
		}
	}
	if r == nil {
		table_spec_free(&spec)
		doc.no_memory = true
		return
	}
	r.doc, r.gen, r.spec, r.parked, r.started = doc, doc.gen, spec, parked, time.tick_now()
	r.revision = doc.revision if parked else max(u64)
}

// All that the user sees or has asked for goes away with the text under it, and is asked for
// again over the next one.
table_wish_keep :: proc(doc: ^Document) {
	if s, ok := table_wish_take(doc); ok {run_wish(doc, s)}
}
// The same across a reload, where the document itself is another one.
table_wish_take :: proc(doc: ^Document) -> (s: Table_Spec, ok: bool) {
	if doc == nil || !doc.table {return}
	v := table_view_hold(doc)
	return table_view_spec(&v)
}
table_wish_put :: proc(doc: ^Document, s: Table_Spec, ok: bool) {
	if !ok {return}
	if doc.table {
		run_wish(doc, s)
	} else {
		s := s
		table_spec_free(&s)
	}
}

// Before anything of a frame looks at the rows: new lines at the end take their places, and
// what waited for this text is asked for.
table_settle :: proc(doc: ^Document) {
	if doc == nil {return}
	if doc.table && doc.table_sort.tail > 0 {table_tail_in(doc)}
	if doc.table && table_sorted(doc) {table_late_in(doc)}
	r := run_of(doc)
	if r == nil || r.revision == doc.revision {return}
	if !doc.table {
		run_drop(r)
		return
	}
	gen, waited := r.gen, r.revision == max(u64)
	s, _ := table_run_take(doc)
	lost := s.lost_sort || s.lost_filter
	table_run_say(gen, table_run_ask(doc, s, wait = waited), lost)
}

// --- the filter's commands --------------------------------------------------------------

// The values of a column, each with a check mark. With `at` the list opens, now or when it
// is ready (table_list_frame).
table_filter_open :: proc(doc: ^Document, col: int, list := false, at := [2]f32{}, kbd := false) -> Table_Undo_Drop {
	if doc == nil || col < 0 {return .Column_Gone}
	table_cell_done(doc)
	// The same column again, while it is made: only its list is new, and the marks stay.
	if r := run_of(doc); r != nil && r.spec.filter && !r.spec.keep && r.spec.col == col {
		s, _ := table_run_take(doc)
		s.list, s.list_at, s.list_kbd, s.from = list, at, kbd, {}
		return table_run_ask(doc, s).filter
	}
	return table_run_ask(doc, {filter = true, col = col, list = list, list_at = at, list_kbd = kbd}).filter
}

// Only the rows with the value that the row at `line` has in `col`. On the column of the live
// filter its check marks say so; on another one the value is added to it as one more
// condition, in the place of an earlier one of that column.
table_filter_to_value :: proc(doc: ^Document, col, line: int) -> Table_Undo_Drop {
	if doc == nil || !doc.table || col < 0 || line < 0 || line >= doc.pt.length {return .Column_Gone}
	key: [RENDER_LINE_CAP]u8
	val := order_value(table_row_shown_line(doc, line), table_delim_of(doc), col, key[:])
	f := &doc.table_filter
	// One that is still being made counts too: the condition is added to it.
	if r := run_of(doc); r != nil && r.spec.filter && !(r.spec.keep && f.col == col) {
		s, _ := table_run_take(doc)
		if !s.keep && s.col == col {
			delete(s.only)
			filter_free(&s.prior)
			s.only, s.one, s.has_prior = strings.clone(val), true, false
		} else {
			pin_put(&s.pins, col, val)
		}
		s.top, s.list, s.from = true, false, {}
		return table_run_ask(doc, s).filter
	}
	if !table_filtered(doc) {
		return table_run_ask(doc, {filter = true, col = col, only = strings.clone(val), one = true, top = true}).filter
	}
	if f.col == col {
		i, ok := table_value_find(f, val)
		if !ok {return .Column_Gone}
		table_filter_mark_all(f, false)
		table_filter_mark(f, i, true)
		table_filter_apply(doc)
		table_sort_scroll_top(doc)
		return .Kept
	}
	spec := Table_Spec{filter = true, keep = true, col = f.col, top = true}
	for p in f.pins {append(&spec.pins, Table_Pin{p.col, strings.clone(p.val)})}
	pin_put(&spec.pins, col, val)
	return table_run_ask(doc, spec).filter
}

@(private = "file")
pin_put :: proc(pins: ^[dynamic]Table_Pin, col: int, val: string) {
	for &p in pins {
		if p.col != col {continue}
		delete(p.val)
		p.val = strings.clone(val)
		return
	}
	append(pins, Table_Pin{col, strings.clone(val)})
}

// The user goes on with the filter that is live: another column's, asked for before, does not
// come any more.
table_filter_stays :: proc(doc: ^Document) {
	if r := run_of(doc); r != nil && r.spec.filter && !r.spec.keep && table_filtered(doc) {table_run_drop(doc, filter = true)}
}

// The filter whose values an open list shows: the live one, or the one that is made again.
table_filter_list :: proc(doc: ^Document) -> ^Table_Filter {
	if !doc.table_filter.active {
		if r := run_of(doc); r != nil && r.spec.filter && r.spec.has_prior {return &r.spec.prior}
	}
	return &doc.table_filter
}

// A check mark: of value `i`, of all, or of those in `set`.
table_filter_check :: proc(doc: ^Document, i: int, all := false, set: []u64 = nil) {
	turn :: proc(f: ^Table_Filter, i: int, all: bool, set: []u64) {
		switch {
		case set != nil:
			table_filter_mark_found(f, set, !table_filter_all_on(f, set))
		case all:
			table_filter_mark_all(f, f.n_off > 0)
		case i >= 0 && i < table_filter_count(f):
			table_filter_mark(f, i, !table_filter_on(f, i))
		}
	}
	if doc.table_filter.active {
		table_filter_stays(doc)
		turn(&doc.table_filter, i, all, set)
		table_filter_apply(doc)
		table_sort_scroll_top(doc)
	} else if r := run_of(doc); r != nil && r.spec.filter && r.spec.has_prior {
		s, _ := table_run_take(doc)
		turn(&s.prior, i, all, set)
		s.top, s.from = true, {}
		lost := s.lost_sort || s.lost_filter
		table_run_say(doc.gen, table_run_ask(doc, s), lost)
	}
}

// --- every frame, and what stops it ---------------------------------------------------

table_drop_why :: proc(d: Table_Undo_Drop) -> string {
	switch d {
	case .Kept, .Stopped:
	case .No_Memory:
		return "there is not enough free memory for it"
	case .Column_Gone:
		return "no row has that column"
	case .No_Rows:
		return "there are no rows"
	case .Unreadable:
		return "a part of the file could not be read"
	case .File_Changed:
		return "another program changed the file at the same time"
	case .Text_Changed:
		return "the text changed at the same time"
	}
	return ""
}

// The words for a sort or a filter that was asked for and did not come; "" when it did.
table_not_made :: proc(sort, filter: Table_Undo_Drop) -> string {
	what, d := "The table was not sorted", sort
	switch {
	case sort != .Kept && filter != .Kept:
		what = "The table was not sorted and not filtered"
	case filter != .Kept:
		what, d = "The table was not filtered", filter
	}
	why := table_drop_why(d)
	return "" if d == .Kept else fmt.tprintf("%s.", what) if why == "" else fmt.tprintf("%s, because %s.", what, why)
}

table_run_say :: proc(gen: u64, res: Table_Undo_Result, lost: bool) {
	s := table_undo_note(res, "") if lost else table_not_made(res.sort, res.filter)
	if s != "" {append(&g_said, Run_Said{gen, strings.clone(s)})}
}

// Once per frame: what is ready lands, and what ended is said.
table_run_frame :: proc(app: ^App) {
	menu_filter_refresh(app)
	for i := len(g_runs) - 1; i >= 0; i -= 1 {
		if i >= len(g_runs) {continue} // (a run that is asked for again goes to the end)
		r := g_runs[i]
		if r.doc.revision != r.revision {
			table_settle(r.doc)
			continue
		}
		if r.parked || !intrinsics.atomic_load(&r.done) {continue}
		gen, lost := r.gen, r.spec.lost_sort || r.spec.lost_filter
		table_run_say(gen, run_finish(r, late = true), lost)
	}
	for d in app.docs {if d != nil && (d.table_sort.tail > 0 || len(d.table_sort.late) > 0) {table_settle(d)}}
	menu_filter_refresh(app)
	for i := len(g_gone) - 1; i >= 0; i -= 1 {
		if r := g_gone[i]; intrinsics.atomic_load(&r.done) {
			ordered_remove(&g_gone, i)
			run_end(r)
			run_free(r)
		}
	}
	for s in g_said {
		for d in app.docs {if d != nil && d.gen == s.gen {app_note_program(app, s.text)}}
		delete(s.text)
	}
	clear(&g_said)
	table_list_frame(app)
	menu_filter_frame(app)
}

table_run_waits :: proc(app: ^App) -> bool {
	for r in g_runs {if !r.parked {return true}}
	return len(g_gone) + len(g_said) > 0 || menu_filter_waits(app)
}

// The list of the values opens where it was asked for, when the user has not gone on to
// something else.
table_list_frame :: proc(app: ^App) {
	if g_list.gen == 0 {return}
	l := g_list
	g_list = {}
	d := app_active(app)
	if d == nil || d.gen != l.gen || !d.table || !table_filtered(d) || d.table_filter.col != l.col || menu_dropdown_active(app) {return}
	// (The palette, the settings, a question, or a field of Find that is typed in.)
	if d.table_editing || app.palette.active || l.late && (menu_is_active(app) || app.sheet.open || app.history.open || question_active(app) || d.find.active) {return}
	app.menu.query_len = 0
	menu_open_target(app, menu_filter_items(app), l.at.x, l.at.y, menu_header_target(app, l.col, .Table_Filter), l.kbd)
}

// The document closes, or its text is read again (doc_close, before anything of it goes).
table_run_stop :: proc(d: ^Document) {
	for i := len(g_gone) - 1; i >= 0; i -= 1 {
		if r := g_gone[i]; r.doc == d {
			ordered_remove(&g_gone, i)
			run_end(r)
			run_free(r)
		}
	}
	r := run_of(d)
	if r == nil {return}
	intrinsics.atomic_store(&r.cancel, true)
	why := Table_Undo_Result{.Text_Changed if r.spec.sort else .Kept, .Text_Changed if r.spec.filter else .Kept}
	if !r.parked {table_run_say(r.gen, why, r.spec.lost_sort || r.spec.lost_filter)}
	run_end(r)
	run_free(r)
}

// The user does not want that half any more, and the other one is made.
@(optimization_mode = "favor_size")
table_run_drop :: proc(d: ^Document, sort := false, filter := false) {
	r := run_of(d)
	if r == nil || !(sort && r.spec.sort || filter && r.spec.filter) {return}
	if (sort || !r.spec.sort) && (filter || !r.spec.filter) {
		run_drop(r)
		return
	}
	s, _ := table_run_take(d)
	if sort {s.sort, s.nk = false, 0}
	if filter {
		table_pins_free(&s.pins)
		delete(s.only)
		filter_free(&s.prior)
		s.filter, s.one, s.only, s.has_prior, s.list, s.keep = false, false, "", false, false, false
	}
	table_run_ask(d, s, wait = false)
}

// The live order could not take in an edit, and another one is being made already: that one
// was asked for later, so nothing else is asked. Until it lands no order here is right.
table_run_covers :: proc(d: ^Document) -> bool {
	r := run_of(d)
	if r == nil || !r.spec.sort {return false}
	r.spec.lost_sort = true
	return true
}

// The run stops, and its caller begins it again over another text (table_view_hold).
table_run_take :: proc(d: ^Document) -> (s: Table_Spec, ok: bool) {
	r := run_of(d)
	if r == nil {return}
	intrinsics.atomic_store(&r.cancel, true)
	for r.th != nil && !intrinsics.atomic_load(&r.loose) {time.sleep(100 * time.Microsecond)} // some ms at most
	s = r.spec
	r.spec = {}
	run_drop(r)
	return s, true
}

// Cancel, from the row.
table_run_cancel :: proc(app: ^App, d: ^Document) {
	r := run_of(d)
	if r == nil {return}
	res := Table_Undo_Result{.Stopped if r.spec.sort else .Kept, .Stopped if r.spec.filter else .Kept}
	lost := Table_Spec{lost_sort = r.spec.lost_sort, lost_filter = r.spec.lost_filter, sort = r.spec.sort, filter = r.spec.filter}
	note := table_undo_note(res, "") if lost.lost_sort || lost.lost_filter else table_not_made(res.sort, res.filter)
	run_drop(r)
	run_lost(d, lost)
	app_note_program(app, note)
}

// The table moved its view by itself, from `was` (a message came up under it): that is not the
// user's doing.
table_run_scrolled :: proc(d: ^Document, was: int) {
	if r := run_of(d); r != nil && r.spec.from.top == was {r.spec.from.top = d.top}
}

// Long enough to be worth a row? Asked with the other rows (tab_note_frame) and not by the
// clock in between: the rows of the table are counted with that height.
table_run_settle :: proc(d: ^Document) {
	if r := run_of(d); r != nil {r.shows = time.duration_milliseconds(time.tick_since(r.started)) >= SAVE_ROW_MS}
}

table_run_shows :: proc(d: ^Document) -> bool {
	r := run_of(d)
	return r != nil && r.shows && !r.parked
}

table_run_text :: proc(d: ^Document) -> string {
	r := run_of(d)
	if r == nil {return ""}
	// Half for the text, half for the values of the columns: about right for values that are
	// all different, and the others take no time.
	cols := max((r.spec.nk if r.spec.sort else 0) + int(r.spec.filter && !r.spec.keep), 1)
	part := f64(intrinsics.atomic_load(&r.step)) / f64(max(intrinsics.atomic_load(&r.step_n), 1))
	of_text := f64(intrinsics.atomic_load(&r.pos)) / f64(max(r.view.length, 1))
	r.pct = clamp(int(50 * of_text + 50 * min(f64(intrinsics.atomic_load(&r.col_n)) + part, f64(cols)) / f64(cols)), r.pct, 99)
	what := "Sorting and filtering" if r.spec.sort && r.spec.filter else "Sorting" if r.spec.sort else "Filtering"
	return fmt.tprintf("%s the table, %d%%.", what, r.pct)
}
