#+build-project-name !product
// Layer: program, tests -- `newtpad tablelargeperf [rows]`: what a sort and a column filter
// of a large table cost. Printed, not gated.
package main

import "base:intrinsics"
import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	// id (another order than the file's), a name that repeats, a city of twenty, a text that
	// no other row has, a number with decimals. About 62 bytes a row.
	tl_make :: proc(rows: int) -> []u8 {
		sb := strings.builder_make(0, rows * 72 + 64)
		strings.write_string(&sb, "id,name,city,note,amount\n")
		cities := [20]string{"Oslo", "Lima", "Paris", "Kyoto", "Rome", "Cairo", "Quito", "Delhi", "Perth", "Turin", "Milan", "Basel", "Porto", "Osaka", "Accra", "Dakar", "Malmo", "Split", "Tunis", "Hanoi"}
		x := u64(88172645463325252)
		for i in 0 ..< rows {
			x ~= x << 13
			x ~= x >> 7
			x ~= x << 17
			strings.write_int(&sb, int(x % 1_000_000_000))
			strings.write_string(&sb, ",person ")
			strings.write_int(&sb, int(x >> 20 % 50_000))
			strings.write_byte(&sb, ',')
			strings.write_string(&sb, cities[x >> 40 % 20])
			strings.write_string(&sb, ",note ")
			strings.write_u64(&sb, x, 16)
			strings.write_byte(&sb, ',')
			strings.write_int(&sb, int(x >> 30 % 100_000))
			strings.write_string(&sb, ".5\n")
		}
		return sb.buf[:]
	}

	table_large_perf :: proc(rows: int) {
		text := tl_make(rows)
		mb := len(text) >> 20
		d := new(Document)
		d^ = doc_from_content(text, "perf.csv", .UTF8)
		d.table, d.table_delim, d.table_cols = true, ',', 5
		defer {doc_close(d);free(d)}
		base_mem, _ := plat.process_memory()
		fmt.printfln("%d rows, %d MB", rows, mb)
		step :: proc(what: string, d: ^Document, base_mem: plat.Mem_Stats, run: proc(d: ^Document) -> bool) {
			t0 := time.tick_now()
			ok := run(d)
			ms := time.duration_milliseconds(time.tick_since(t0))
			m, _ := plat.process_memory()
			fmt.printfln("  %-34s %8.0f ms  %5d MB more, %5d MB at most  %s", what, ms, (m.private_bytes - base_mem.private_bytes) >> 20, (m.peak_working_set - base_mem.working_set) >> 20, fmt.tprintf("worker had %d MB", table_run_peak >> 20) if ok else "REFUSED")
		}
		step("sort by a number", d, base_mem, proc(d: ^Document) -> bool {k := [1]Sort_Key{{col = 0}};return table_sort_build(d, k[:])})
		step("sort by a text, 50,000 values", d, base_mem, proc(d: ^Document) -> bool {k := [1]Sort_Key{{col = 1}};return table_sort_build(d, k[:])})
		step("sort by a text, all different", d, base_mem, proc(d: ^Document) -> bool {k := [1]Sort_Key{{col = 3}};return table_sort_build(d, k[:])})
		step("sort by two", d, base_mem, proc(d: ^Document) -> bool {k := [2]Sort_Key{{col = 2}, {col = 4}};return table_sort_build(d, k[:])})
		step("...and filter, 20 values", d, base_mem, proc(d: ^Document) -> bool {return table_filter_open(d, 2) == .Kept})
		table_view_reset(d)
		step("filter alone, 20 values", d, base_mem, proc(d: ^Document) -> bool {return table_filter_open(d, 2) == .Kept})
		table_view_reset(d)
		step("filter alone, all different", d, base_mem, proc(d: ^Document) -> bool {return table_filter_open(d, 3) == .Kept})
		// What the window does itself, with both live.
		step("sort by a number", d, base_mem, proc(d: ^Document) -> bool {k := [1]Sort_Key{{col = 0}};return table_run_ask(d, {sort = true, keys = {0 = k[0]}, nk = 1}).sort == .Kept})
		// Beside the window: the longest time that it did not answer.
		g_save_wait_ms = 50
		a := new(App)
		append(&a.docs, d)
		for both in ([]bool{false, true}) {
			t0 := time.tick_now()
			ask, land := 0.0, 0.0
			table_sort_set(d, 3, both)
			if both {table_filter_open(d, 1)}
			ask = time.duration_milliseconds(time.tick_since(t0))
			for table_run_on(d) {
				t1 := time.tick_now()
				table_run_frame(a)
				land = max(land, time.duration_milliseconds(time.tick_since(t1)))
				time.sleep(5 * time.Millisecond)
			}
			fmt.printfln("  beside the window, %s: %.0f ms; the click %.0f ms, the longest frame %.1f ms", "sort and filter" if both else "sort", time.duration_milliseconds(time.tick_since(t0)), ask, land)
		}
		g_save_wait_ms = 0
		table_filter_open(d, 1)
		step("window: none, then all marks", d, base_mem, proc(d: ^Document) -> bool {table_filter_mark_all(&d.table_filter, false);table_filter_apply(d);table_filter_mark_all(&d.table_filter, true);return true})
		step("window: one check mark", d, base_mem, proc(d: ^Document) -> bool {table_filter_mark(&d.table_filter, 5, false);table_filter_apply(d);return true})
		step("window: 100 steps down", d, base_mem, proc(d: ^Document) -> bool {for i in 0 ..< 100 {doc_scroll(d, nil, 3, 40)};return true})
		step("window: 100 rows changed", d, base_mem, proc(d: ^Document) -> bool {
			for i in 0 ..< 100 {
				p, ok := table_sort_row_at(d, i * 997)
				if !ok || !tl_type(d, p, 0, fmt.tprintf("%d", i * 7_000_001)) {return false}
			}
			return true
		})
		step("window: undo of one", d, base_mem, proc(d: ^Document) -> bool {return table_undo_kept(table_undo(d, false))})
		step("window: filter cleared", d, base_mem, proc(d: ^Document) -> bool {table_filter_clear(d);return true})
		step("window: sort cleared", d, base_mem, proc(d: ^Document) -> bool {table_sort_clear(d);return true})
	}
}

when NEWTPAD_TESTS {
	// The sort of `keys`, made at once; false and no sort for one that nobody can ask for.
	table_sort_build :: proc(doc: ^Document, keys: []Sort_Key) -> bool {
		usable := len(keys) > 0 && len(keys) <= TABLE_SORT_KEYS_MAX
		if usable {for k in keys {usable &&= k.col >= 0}}
		spec := Table_Spec{sort = true, nk = len(keys)}
		if usable {copy(spec.keys[:], keys)}
		table_sort_clear(doc)
		if !usable {return false}
		return table_run_ask(doc, spec).sort == .Kept && table_sorted(doc)
	}

	// The check mark of one value; false when the list has not got it.
	tf_mark :: proc(d: ^Document, val: string, on: bool) -> bool {
		f := &d.table_filter
		i, ok := table_value_find(f, val)
		if ok {table_filter_mark(f, i, on)}
		return ok
	}
	tf_values :: proc(d: ^Document) -> []string {
		out := make([]string, table_filter_count(&d.table_filter), context.temp_allocator)
		for &s, i in out {s = table_filter_value(&d.table_filter, i)}
		return out
	}
	// The rows of the live sort by their places, and where each row of the file begins.
	ts_perm :: proc(d: ^Document) -> []int {
		out := make([]int, base.order_len(&d.table_sort.order), context.temp_allocator)
		for &r, i in out {r = base.order_row(&d.table_sort.order, i)}
		return out
	}
	ts_offs :: proc(d: ^Document) -> []int {
		out := make([]int, base.rows_len(&d.table_sort.starts), context.temp_allocator)
		for &r, i in out {r = base.rows_at(&d.table_sort.starts, i)}
		return out
	}
	// Does the way back agree: the place of each row?
	ts_whole :: proc(d: ^Document) -> bool {
		p := ts_perm(d)
		if len(p) != base.rows_len(&d.table_sort.starts) || base.order_count(&d.table_sort.order) != len(p) {return false}
		for r, i in p {if base.order_place(&d.table_sort.order, r) != i {return false}}
		return true
	}
}

when NEWTPAD_TESTS {

	@(private = "file")
	tl_bad: int
	@(private = "file")
	tl_chk :: proc(ok: bool, label: string) {so_chk(&tl_bad, ok, label)}

	@(private = "file")
	tl_text :: proc(d: ^Document) -> string {
		s, _ := base.pt_collect(&d.pt, context.temp_allocator)
		return string(s)
	}

	// --- the model: the slow and simple way, from the text alone ---------------------------

	@(private = "file")
	Tl_Row :: struct {
		at:     int,
		line:   string,
		inside: bool,
		vals:   []string, // as the table shows them
	}

	@(private = "file")
	tl_rows :: proc(text: string, headerless: bool) -> []Tl_Row {
		out := make([dynamic]Tl_Row, context.temp_allocator)
		in_quote := false
		n := 0
		for at := 0; at < len(text); n += 1 {
			e := strings.index_byte(text[at:], '\n')
			end := at + e if e >= 0 else len(text)
			line := text[at:end]
			next_in := base.csv_line_ends_in_quote(line, ',', in_quote)
			shown := line[:min(len(line), RENDER_LINE_CAP)]
			shown = strings.trim_suffix(shown, "\r")
			if n > 0 || headerless {
				r := Tl_Row{at = at, line = line, inside = in_quote, vals = csv_fields(shown, ',')}
				for &v in r.vals {v = strings.trim_space(v)}
				append(&out, r)
			}
			in_quote = next_in
			if e < 0 {break}
			at = end + 1
		}
		return out[:]
	}
	@(private = "file")
	tl_val :: proc(r: Tl_Row, col: int) -> string {return r.vals[col] if col < len(r.vals) else ""}

	@(private = "file")
	Tl_Sort :: struct {
		rows: []Tl_Row,
		keys: []Sort_Key,
	}

	// The rows that must show, in their order: an insertion sort, which is stable.
	//
	// `edited`: a column that got its last number by an edit is still sorted as text, until it
	// is sorted again. The other way round is never allowed.
	@(private = "file")
	tl_model :: proc(rows: []Tl_Row, keys: []Sort_Key, col: int, off: map[string]bool, pins: []Table_Pin, edited: bool) -> []int {
		keys := slice.clone(keys, context.temp_allocator)
		for &k in keys {
			some, text := false, !k.numeric
			k.numeric = true
			for r in rows {
				v := tl_val(r, k.col)
				if v == "" {continue}
				some = true
				if !table_is_number(v) {k.numeric = false}
			}
			k.numeric &&= some && !(edited && text)
		}
		num :: proc(s: string) -> f64 {
			bare, _ := strings.replace_all(s, ",", "", context.temp_allocator)
			f, _ := strconv.parse_f64(bare)
			return f
		}
		after :: proc(a, b: Tl_Row, keys: []Sort_Key) -> bool {
			for k in keys {
				x, y := tl_val(a, k.col), tl_val(b, k.col)
				c := 0
				switch {
				case x == "" || y == "":
					c = int(x != "") - int(y != "")
				case k.numeric:
					c = int(num(x) > num(y)) - int(num(x) < num(y))
				case:
					c = strings.compare(x, y)
				}
				if c != 0 {return c > 0 if !k.desc else c < 0}
			}
			return false
		}
		out := make([dynamic]int, context.temp_allocator)
		next: for r, i in rows {
			if col >= 0 && off[tl_val(r, col)] {continue}
			for p in pins {if tl_val(r, p.col) != p.val {continue next}}
			k := len(out)
			for k > 0 && after(rows[out[k - 1]], r, keys) {k -= 1}
			inject_at(&out, k, i)
		}
		return out[:]
	}

	@(private = "file")
	tl_off :: proc(d: ^Document) -> map[string]bool {
		off := make(map[string]bool, context.temp_allocator)
		for v, i in tf_values(d) {if !table_filter_on(&d.table_filter, i) {off[v] = true}}
		return off
	}

	// Is the view what the model says? "" or what is wrong.
	@(private = "file")
	tl_wrong :: proc(d: ^Document, edited: bool) -> string {
		text := tl_text(d)
		rows := tl_rows(text, d.table_headerless)
		s, f := &d.table_sort, &d.table_filter
		if !table_indexed(d) {return ""}
		want := tl_model(rows, s.keys[:s.nkeys], f.col if f.active else -1, tl_off(d), f.pins[:], edited)
		if base.rows_len(&s.starts) != len(rows) {return fmt.tprintf("%d rows, not %d", base.rows_len(&s.starts), len(rows))}
		if s.nkeys > 0 && !ts_whole(d) {return "the order does not name every row once"}
		for r, i in rows {
			if base.rows_at(&s.starts, i) != r.at {return fmt.tprintf("row %d begins at %d, not %d", i, base.rows_at(&s.starts, i), r.at)}
			if inside, known := table_row_inside(d, r.at); known && inside != r.inside {return fmt.tprintf("row %d is inside a cell: %v", i, inside)}
		}
		if table_sort_rows(d) != len(want) {return fmt.tprintf("%d rows show, not %d", table_sort_rows(d), len(want))}
		for w, i in want {
			if j, ok := table_sort_perm_row(d, i); !ok || j != w {return fmt.tprintf("at place %d is row %d (%q), not %d (%q); keys %v", i, j, rows[max(j, 0)].line, w, rows[w].line, s.keys[:s.nkeys])}
			if p, ok := table_sort_pos(d, rows[w].at); !ok || p != i {return fmt.tprintf("row %d is at place %d, not %d", w, p, i)}
		}
		return ""
	}

	@(private = "file")
	tl_word :: proc(numbers: bool) -> string {
		nums := [?]string{"1", "2", "10", "-3", "+3", "1,000", "1000", "2.50", "2.5", "1e3", "0", "-0", "007", "99999999999"}
		words := [?]string{"a", "A", "b", "B", "École", "zebra", "zebra zebra", "zebra zebra 2", " a", "a ", "10", "2", "x,y", "say \"hi\"", "5\" pipe", "é"}
		if rand.int_max(7) == 0 {return ""}
		return nums[rand.int_max(len(nums))] if numbers else words[rand.int_max(len(words))]
	}

	@(private = "file")
	tl_random_text :: proc(rows: int) -> string {
		sb := strings.builder_make(context.temp_allocator)
		eol := "\r\n" if rand.int_max(3) == 0 else "\n"
		fmt.sbprintf(&sb, "k,n,w,m%s", eol)
		wild := rand.int_max(3) == 0
		for i in 0 ..< rows {
			for c in 0 ..< 4 {
				if c > 0 {
					if wild && rand.int_max(20) == 0 {break} // a row that is too short
					strings.write_byte(&sb, ',')
				}
				w := tl_word(c == 1 || c == 3 && rand.int_max(30) > 0)
				if wild && rand.int_max(25) == 0 {
					fmt.sbprintf(&sb, "\"two%slines, %d\"", eol, i)
				} else if wild && rand.int_max(60) == 0 {
					strings.write_string(&sb, "5\" pipe")
				} else if wild && rand.int_max(150) == 0 {
					for _ in 0 ..< 1000 {strings.write_string(&sb, "long line ")}
				} else {
					strings.write_string(&sb, csv_serialize(w, ',', rand.int_max(6) == 0))
				}
			}
			if i < rows - 1 || rand.int_max(2) == 0 {strings.write_string(&sb, eol)}
		}
		return strings.to_string(sb)
	}

	// One value into the cell of the row that begins at `p`, as the open cell writes it.
	@(private = "file")
	tl_type :: proc(d: ^Document, p, col: int, val: string) -> bool {
		f := table_field_on(d, p, col, time.Second)
		if f.why != .None {return false}
		table_edit_begin(d, {p = p, col = col}, f.s, f.e, f.val)
		d.table_edit_pad, d.table_edit_quote = f.pad, f.quote
		clear(&d.table_edit_buf)
		append(&d.table_edit_buf, val)
		table_edit_commit(d)
		if d.table_editing {table_edit_cancel(d)}
		return true
	}

	// Any sort, filter, edit, undo and row in any order, against the model.
	@(private = "file")
	tl_random :: proc(rounds: int) {
		fmt.println("-- random tables against a simple sort --")
		steps, moved, puts, could, went := 0, 0, 0, 0, table_went_on
		defer table_inplace_min = TABLE_INPLACE_MIN
		for round in 0 ..< rounds {
			seed := u64(round) + 1
			rand.reset(seed)
			table_inplace_min = 0 if round % 2 == 0 else max(int)
			g_save_wait_ms = -1 if round % 3 == 0 else 0
			text := tl_random_text(rand.int_max(60) if round % 10 > 0 else 3000)
			d := new(Document)
			d^ = doc_from_content(slice.clone(transmute([]u8)text), "random.csv", .UTF8)
			d.table, d.table_delim, d.table_cols = true, ',', 4
			if rand.int_max(5) == 0 {d.table_header_mode, d.table_headerless = .Data, true}
			ended, edited := false, false
			for step in 0 ..< 25 {
				if round % 10 == 0 && step > 6 {break}
				steps += 1
				col := rand.int_max(4)
				was := tl_text(d)
				rows := tl_rows(was, d.table_headerless)
				what := ""
				off := tl_off(d)
				same_text := true
				switch rand.int_max(13) {
				case 0, 1:
					what = fmt.tprintf("sort by %d", col)
					table_sort_set(d, col, rand.int_max(2) == 0)
					edited = false
				case 2, 3:
					what = fmt.tprintf("sort by %d too", col)
					n := d.table_sort.nkeys
					table_sort_toggle(d, col)
					if d.table_sort.nkeys != n {edited = false}
				case 4:
					what = fmt.tprintf("filter by %d", col)
					table_filter_open(d, col)
				case 5:
					if !d.table_filter.active {continue}
					f := &d.table_filter
					i := rand.int_max(table_filter_count(f))
					what = fmt.tprintf("mark %q", table_filter_value(f, i))
					table_filter_mark(f, i, !table_filter_on(f, i))
					table_filter_apply(d)
				case 6:
					p, ok := table_sort_row_at(d, rand.int_max(max(table_sort_rows(d), 1)))
					if !ok {continue}
					what = fmt.tprintf("filter to the value of %d at %d", col, p)
					table_filter_to_value(d, col, p)
				case 7, 8, 9: // one cell of a row that shows
					n := table_sort_rows(d)
					if n == 0 {continue}
					place := rand.int_max(n)
					// The row by the model, not by the program.
					s, f := &d.table_sort, &d.table_filter
					order := tl_model(rows, s.keys[:s.nkeys], f.col if f.active else -1, off, f.pins[:], edited)
					r := rows[order[place]]
					p, _ := table_sort_row_at(d, place)
					val := tl_word(col == 1 && rand.int_max(8) > 0)
					what = fmt.tprintf("type %q into column %d of place %d", val, col, place)
					sr := strings.trim_suffix(r.line, "\r")
					if !tl_type(d, p, col, val) {
						open := false
						at := 0
						for c in base.csv_next_field(sr, ',', &at) {if c.open {open = true}}
						if !r.inside && !open && len(sr) < RENDER_LINE_CAP {tl_chk(false, fmt.tprintf("round %d: %s: refused", round, what))}
						continue
					}
					// THE RULE THAT PROTECTS DATA: that row and no other has the value.
					now := tl_rows(tl_text(d), d.table_headerless)
					j := order[place]
					good := len(now) == len(rows)
					if good {
						for x, i in now {if i != j && x.line != rows[i].line {good = false}}
						good &&= tl_val(now[j], col) == strings.trim_space(val)
						for c in 0 ..< 4 {if c != col && tl_val(now[j], c) != tl_val(rows[j], c) {good = false}}
					}
					if !good {
						tl_chk(false, fmt.tprintf("round %d: %s went to another row", round, what))
						ended = true
					}
					same_text = false
					if d.table_filter.active {table_filter_apply(d)}
				case 10: // a block, or rows below the last
					n := table_sort_rows(d)
					p, ok := table_sort_row_at(d, rand.int_max(max(n, 1)))
					if !ok {continue}
					cells := [4]string{tl_word(false), tl_word(true), tl_word(false), tl_word(true)}
					to := Table_Pos{p = p, col = min(col, 2)}
					if rand.int_max(3) == 0 {to = {p = d.pt.length, col = min(col, 2), below = true}}
					res, _, added, _ := table_write_cells(d, to, {rows = 2, cols = 2, cells = cells[:]})
					if table_indexed(d) && table_inplace_min == 0 && res == .Done {could += 1}
					what = fmt.tprintf("write 2 x 2 at %v: %v, %d new", to, res, added)
					same_text = false
					puts += added
				case 11:
					redo := rand.int_max(3) == 0
					what = "redo" if redo else "undo"
					table_undo(d, redo)
					same_text = false
				case 12: // a letter or a quote in the text itself, as Replace writes it
					if d.pt.length == 0 || !table_indexed(d) {continue}
					at, n := rand.int_max(d.pt.length), rand.int_max(2)
					if was[at] == '\n' {continue}
					bits := [3]string{"\"", "x", ""}
					doc_replace_range(d, at, n, transmute([]u8)bits[rand.int_max(3)])
					what = fmt.tprintf("an edit of the text at %d", at)
					now := tl_rows(tl_text(d), d.table_headerless)
					good := !table_indexed(d) || base.rows_len(&d.table_sort.starts) == len(now)
					for r, i in now {
						if !good || !table_indexed(d) {break}
						inside, known := table_row_inside(d, r.at)
						good = base.rows_at(&d.table_sort.starts, i) == r.at && (!known || inside == r.inside)
					}
					if !good {
						tl_chk(false, fmt.tprintf("round %d: %s: the rows are not where the lines are", round, what))
						ended = true
					}
					table_view_reset(d) // (it is not sorted in)
					same_text = false
				}
				edited ||= !same_text
				if same_text && tl_text(d) != was {
					tl_chk(false, fmt.tprintf("round %d: %s changed the text", round, what))
					ended = true
				}
				if wrong := tl_wrong(d, edited); wrong != "" {
					tl_chk(false, fmt.tprintf("round %d, step %d, %s: %s", round, step, what, wrong))
					ended = true
				}
				if table_sorted(d) {moved += 1}
				if ended {break}
			}
			doc_close(d)
			free(d)
			free_all(context.temp_allocator)
		}
		g_save_wait_ms = 0
		went = table_went_on - went
		tl_chk(went > could, fmt.tprintf("a large table: %d pastes, and %d pastes and undos moved only their rows", could, went))
		tl_chk(moved > steps / 4 && puts > 10, fmt.tprintf("%d rounds, %d steps, %d of them sorted, %d new rows", rounds, steps, moved, puts))
	}

	// --- beside the window -------------------------------------------------------------------

	@(private = "file")
	tl_gate: struct {
		shut, waits: bool, // atomic
		at:          int,
	}
	@(private = "file")
	Tl :: struct {
		a: ^App,
		d: ^Document,
		p: string,
	}

	// A table of 40,000 rows in a tab, in a window without a window.
	@(private = "file")
	tl_begin :: proc(name: string, blocks := false, rows := 40_000) -> (s: Tl) {
		s.a = new(App)
		s.a.settings = settings_default()
		s.a.settings.remember_views = false
		menu_init(&s.a.menu)
		table_run_frame(s.a) // (what the closed window before this one had to say)
		app_new_scratch(s.a)
		text := tl_make(rows)
		defer delete(text)
		s.p = strings.clone(so_join(so_dir(name), "t.csv"))
		so_write(s.p, string(text))
		was := doc_source_threshold
		if blocks {doc_source_threshold = 256 * 1024}
		s.d = so_open(s.a, s.p)
		doc_source_threshold = was
		s.d.table, s.d.table_delim, s.d.table_cols = true, ',', 5
		return
	}
	@(private = "file")
	tl_end :: proc(s: Tl) {
		tl_open()
		app_destroy(s.a)
	}
	@(private = "file")
	tl_shut :: proc(at := 1 << 20) {
		tl_gate.at = at
		intrinsics.atomic_store(&tl_gate.waits, false)
		intrinsics.atomic_store(&tl_gate.shut, true)
		table_run_hook = proc(pos: int, cancel: ^bool) {
			if pos < tl_gate.at {return}
			for intrinsics.atomic_load(&tl_gate.shut) && !intrinsics.atomic_load(cancel) {
				intrinsics.atomic_store(&tl_gate.waits, true)
				time.sleep(time.Millisecond)
			}
		}
	}
	@(private = "file")
	tl_open :: proc() {intrinsics.atomic_store(&tl_gate.shut, false)}
	@(private = "file")
	tl_held :: proc() -> bool {
		for t := time.tick_now(); time.duration_seconds(time.tick_since(t)) < 6; {
			if intrinsics.atomic_load(&tl_gate.waits) {return true}
			time.sleep(time.Millisecond)
		}
		return false
	}
	// Frames until nothing runs.
	@(private = "file")
	tl_land :: proc(s: Tl) {
		tl_open()
		for t := time.tick_now(); table_run_on(s.d) && time.duration_seconds(time.tick_since(t)) < 20; {
			table_run_frame(s.a)
			time.sleep(time.Millisecond)
		}
		table_run_frame(s.a)
	}
	@(private = "file")
	tl_said :: proc(s: Tl) -> string {
		n := strings.clone(s.a.notice, context.temp_allocator)
		for s.a.notice != "" {notice_next(s.a)}
		return n
	}
	@(private = "file")
	tl_keys :: proc(d: ^Document) -> string {
		out := ""
		for k in d.table_sort.keys[:d.table_sort.nkeys] {out = fmt.tprintf("%s%d%s ", out, k.col, "-" if k.desc else "+")}
		return out
	}

	@(private = "file")
	tl_beside :: proc() {
		fmt.println("-- beside the window --")
		root, _ := session_dir()
		so_root = fmt.aprintf("%s\\tablelarge-%d", root, os.get_pid())
		plat.dir_create(so_root)
		plat.thread_main_for_test()
		g_save_wait_ms = 1
		defer g_save_wait_ms = 0
		defer table_run_hook = nil
		{
			s := tl_begin("lands")
			defer tl_end(s)
			d := s.d
			tl_shut()
			table_sort_cycle(d, 0)
			tl_chk(tl_held() && table_run_on(d) && !table_sorted(d), "a sort is being made, and the table is as it was")
			table_run_frame(s.a)
			time.sleep(SAVE_ROW_MS * time.Millisecond)
			table_run_settle(d)
			tl_chk(table_run_shows(d) && strings.has_prefix(table_run_text(d), "Sorting the table, "), fmt.tprintf("...with a row that says so (%q)", table_run_text(d)))
			row := tab_note_says(d, nil)
			tl_chk(row == table_run_text(d), fmt.tprintf("...among the messages of the tab (%q)", row))
			tl_land(s)
			sum := table_summary_text(d)
			tl_chk(strings.contains(sum, "sorted by id, smallest first  ·"), fmt.tprintf("the words for a column of numbers (%q)", sum))
			menu_open_target(s.a, table_header_menu_items, 0, 0, menu_header_target(s.a, 1))
			w1 := menu_item_label(s.a, table_header_menu_items[1])
			menu_open_target(s.a, table_header_menu_items, 0, 0, menu_header_target(s.a, 0))
			w0 := menu_item_label(s.a, table_header_menu_items[1])
			menu_close(s.a)
			tl_chk(w0 == "Sort Largest First" && w1 == "Sort Z to A", fmt.tprintf("...and in the menu (%q, %q)", w0, w1))
			tl_chk(tl_keys(d) == "0+ " && tl_said(s) == "" && tl_wrong_fast(d) == "", fmt.tprintf("it lands (%s, %s)", tl_keys(d), tl_wrong_fast(d)))
			top, _ := table_sort_row_at(d, 0)
			tl_chk(d.top == top, "...and the view is at its first row")
			// A click and another click, faster than the sort.
			tl_shut()
			table_sort_cycle(d, 3)
			tl_held()
			table_sort_cycle(d, 3)
			table_sort_toggle(d, 2)
			tl_chk(tl_keys(d) == "0+ ", "while two more clicks are worked on, the old order stands")
			tl_land(s)
			tl_chk(tl_keys(d) == "3- 2+ " && tl_wrong_fast(d) == "", fmt.tprintf("the clicks count from what was asked for last (%s)", tl_keys(d)))
			// A filter while a sort is being made: both come, and the list opens.
			tl_shut()
			table_sort_set(d, 4, true)
			tl_held()
			table_filter_open(d, 2, true, {50, 50})
			tl_land(s)
			tl_chk(tl_keys(d) == "4- " && table_filtered(d) && table_filter_count(&d.table_filter) == 20 && menu_is_filter_dropdown(s.a), fmt.tprintf("a sort and a filter, one over the other: both land (%s, %v)", tl_keys(d), table_filtered(d)))
			menu_close(s.a)
			table_filter_mark(&d.table_filter, 3, false)
			table_filter_apply(d)
			tl_chk(tl_wrong_fast(d) == "", fmt.tprintf("...and a check mark that goes (%s)", tl_wrong_fast(d)))
			// Another sort under a live filter, and one that is cleared before it comes.
			tl_shut()
			table_sort_set(d, 0, false)
			tl_held()
			table_filter_mark(&d.table_filter, 4, false)
			table_filter_apply(d)
			tl_land(s)
			tl_chk(tl_keys(d) == "0+ " && tl_wrong_fast(d) == "", fmt.tprintf("a check mark set meanwhile counts (%s)", tl_wrong_fast(d)))
			tl_shut()
			table_sort_set(d, 1, false)
			tl_held()
			table_sort_clear(d)
			tl_land(s)
			tl_chk(!table_sorted(d) && !table_run_on(d) && table_filtered(d) && tl_said(s) == "" && tl_wrong_fast(d) == "", "a sort that is cleared before it is made never comes, and nothing is said")
			// The names become a row: a filter that is on has one row more.
			t: plat.Text
			dummy: plat.Window
			tl_open()
			command_dispatch(.Table_First_Row_Is_Data, {}, s.a, &dummy, &t, 10)
			tl_land(s)
			tl_chk(d.table_headerless && table_filtered(d) && d.table_filter.n_off == 2 && tl_wrong_fast(d) == "", fmt.tprintf("First row is data, under a filter (%s)", tl_wrong_fast(d)))
			table_sort_set(d, 0, true)
			tl_land(s)
			tl_chk(tl_keys(d) == "0- " && tl_wrong_fast(d) == "", fmt.tprintf("...and a sort of it (%s)", tl_wrong_fast(d)))
		}
		{
			s := tl_begin("edit")
			defer tl_end(s)
			d := s.d
			table_sort_set(d, 0, false)
			tl_land(s)
			tl_shut()
			table_sort_set(d, 3, false)
			tl_held()
			p, _ := table_sort_row_at(d, 5)
			tl_type(d, p, 1, "typed")
			tl_land(s)
			tl_chk(tl_said(s) == "" && tl_keys(d) == "3+ " && tl_wrong_fast(d) == "", fmt.tprintf("an edit meanwhile: the sort that was asked for comes, for the new text (%s, %q)", tl_keys(d), tl_wrong_fast(d)))
			table_sort_set(d, 0, false)
			tl_land(s)
			tl_shut()
			table_sort_set(d, 3, false)
			tl_held()
			table_undo(d, false)
			tl_land(s)
			tl_chk(tl_said(s) == "" && tl_keys(d) == "3+ " && tl_wrong_fast(d) == "", fmt.tprintf("an undo meanwhile: the sort is made for the text that came back (%s, %q)", tl_keys(d), tl_wrong_fast(d)))
			// The cell that is open when an order lands is written into its own row.
			tl_shut()
			table_sort_set(d, 0, true)
			tl_held()
			p, _ = table_sort_row_at(d, 7)
			id := table_shown_cell(d, p, 0)
			f := table_field_on(d, p, 1, time.Second)
			table_edit_begin(d, {p = p, col = 1}, f.s, f.e, f.val)
			clear(&d.table_edit_buf)
			append(&d.table_edit_buf, "open cell")
			tl_land(s)
			tl_chk(tl_keys(d) == "0- " && d.table_editing, "an order lands under an open cell")
			table_edit_commit(d)
			tl_chk(strings.contains(tl_text(d), fmt.tprintf("\n%s,open cell,", id)) && tl_wrong_fast(d) == "", "...and what was typed goes into the row it was typed in")
			// A word in a column of numbers: another order altogether, and a second edit meanwhile.
			table_sort_set(d, 4, false)
			tl_land(s)
			tl_chk(d.table_sort.keys[0].numeric, "a column of numbers")
			tl_shut()
			p, _ = table_sort_row_at(d, 100)
			tl_type(d, p, 4, "a word")
			tl_chk(tl_held() && table_run_on(d), "...gets a word: the order is made again")
			p, _ = table_sort_row_at(d, 200)
			tl_type(d, p, 4, "12")
			table_run_frame(s.a)
			tl_land(s)
			tl_chk(tl_keys(d) == "4+ " && !d.table_sort.keys[0].numeric && tl_wrong_fast(d) == "" && tl_said(s) == "", fmt.tprintf("...also after a second edit in its middle (%s, %q)", tl_keys(d), tl_wrong_fast(d)))
			table_sort_set(d, 0, true)
			tl_land(s)
			tl_shut()
			table_sort_set(d, 1, true)
			tl_held()
			time.sleep(SAVE_ROW_MS * time.Millisecond)
			table_run_cancel(s.a, d)
			tl_chk(tl_said(s) == "The table was not sorted." && tl_keys(d) == "0- " && !table_run_on(d), "Cancel")
			// The table is left.
			tl_shut()
			table_sort_set(d, 1, true)
			tl_held()
			t: plat.Text
			dummy: plat.Window
			command_dispatch(.Toggle_Table, {}, s.a, &dummy, &t, 10)
			tl_chk(!d.table && !table_run_on(d) && base.rows_len(&d.table_sort.starts) == 0, "Ctrl+T back to the text ends it")
			d.table = true
			// The text is read again, and the tab is closed.
			tl_shut()
			table_sort_set(d, 1, true)
			tl_held()
			doc_reload(d)
			tl_land(s)
			tl_chk(tl_keys(d) == "1- " && tl_wrong_fast(d) == "", fmt.tprintf("a reload meanwhile: the sort comes for the new text (%s)", tl_keys(d)))
			tl_said(s)
			d.table, d.table_delim, d.table_cols = true, ',', 5
			tl_shut()
			table_sort_set(d, 1, true)
			tl_held()
		} // tl_end closes the tab with the sort in its middle
		tl_chk(true, "a tab that closes ends it")
		{
			s := tl_begin("list")
			defer tl_end(s)
			d := s.d
			p, _ := table_first_data_row(d)
			f := table_field_on(d, p, 3)
			doc_replace_range(d, f.s, f.e - f.s, nil) // one empty value
			table_filter_open(d, 3, true, {50, 50})
			tl_land(s)
			items := menu_items(s.a)
			last := items[len(items) - 1]
			tl_chk(len(items) == 3 + MENU_VALUES_MAX + 1 && items[0].text == "Type to search… (the first 10,000 of 40,000 values)", fmt.tprintf("40,000 values: a list with an end, that says so (%d rows, %q)", len(items), items[0].text))
			tl_chk(menu_item_label(s.a, last) == "(blank)", "...and the empty one, which nobody can type, is in it")
			want := table_filter_value(&d.table_filter, 39_990)
			for r in want {menu_filter_query_rune(s.a, r)}
			for t := time.tick_now(); menu_filter_waits(s.a) && time.duration_seconds(time.tick_since(t)) < 10; {table_run_frame(s.a)}
			items = menu_items(s.a)
			tl_chk(len(items) == 4 && menu_item_label(s.a, items[3]) == want && strings.has_suffix(items[0].text, "_ (1 of 40,000)"), fmt.tprintf("a value far behind the end of the list is found (%d rows, %q)", len(items), items[0].text))
			dummy: plat.Window
			t: plat.Text
			command_dispatch(.Table_Filter_All, {}, s.a, &dummy, &t, 10)
			s.a.menu.ctx_payload = items[3].payload
			command_dispatch(.Table_Filter_Toggle, {}, s.a, &dummy, &t, 10)
			tl_chk(table_sort_rows(d) == 1 && tl_wrong_fast(d) == "", fmt.tprintf("none, and then this one: one row shows (%d)", table_sort_rows(d)))
			// (Select All) under a search is what was found, also where the list does not reach.
			for app_ := s.a; app_.menu.query_len > 0; {menu_filter_query_back(app_)}
			for r in "note 1" {menu_filter_query_rune(s.a, r)}
			row := menu_items(s.a)[1]
			for t := time.tick_now(); menu_filter_waits(s.a) && time.duration_seconds(time.tick_since(t)) < 10; {
				tl_chk(!item_enabled(s.a, menu_items(s.a)[1]), "(Select All Found) waits until all are found")
				table_run_frame(s.a)
				break
			}
			for menu_filter_waits(s.a) {table_run_frame(s.a)}
			row = menu_items(s.a)[1]
			n := 0
			for v in tf_values(d) {if strings.contains(v, "note 1") {n += 1}}
			tl_chk(n > 0 && menu_item_label(s.a, row) == fmt.tprintf("(Select All %s Found)", group_int(n)) && !row.checked(s.a, row), fmt.tprintf("the row says how many (%q, %d)", menu_item_label(s.a, row), n))
			s.a.menu.ctx_payload = row.payload
			command_dispatch(.Table_Filter_All, {}, s.a, &dummy, &t, 10)
			tl_chk(abs(table_sort_rows(d) - n) <= 1 && row.checked(s.a, row) && tl_wrong_fast(d) == "", fmt.tprintf("...and marks those and no other (%d rows, %d found)", table_sort_rows(d), n))
			command_dispatch(.Table_Filter_All, {}, s.a, &dummy, &t, 10)
			tl_chk(table_sort_rows(d) <= 1 && !row.checked(s.a, row), fmt.tprintf("...and takes them away again (%d)", table_sort_rows(d)))
			for r in "no such thing" {menu_filter_query_rune(s.a, r)}
			for menu_filter_waits(s.a) {table_run_frame(s.a)}
			tl_chk(!item_enabled(s.a, menu_items(s.a)[1]), "nothing found: nothing to select")
			menu_close(s.a)
		}
		{
			s := tl_begin("memory")
			defer tl_end(s)
			d := s.d
			table_sort_set(d, 0, false)
			tl_land(s)
			plat.memory_free_test, plat.memory_total_test = 100 << 20, 8 << 30
			table_sort_set(d, 3, false)
			tl_land(s)
			plat.memory_free_test = -1
			why := tl_said(s)
			tl_chk(why == "The table was not sorted, because there is not enough free memory for it." && tl_keys(d) == "0+ " && !d.no_memory, fmt.tprintf("too little free memory: said, and the order that was there stays (%q, %s, %v)", why, tl_keys(d), d.no_memory))
		}
		{
			s := tl_begin("blocks", true)
			defer tl_end(s)
			d := s.d
			tl_chk(d.fsrc != nil, "a file that is read in blocks")
			table_sort_set(d, 0, false)
			tl_land(s)
			tl_chk(tl_keys(d) == "0+ " && tl_wrong_fast(d) == "", "...is sorted")
			tl_shut()
			table_sort_set(d, 3, false)
			tl_held()
			text := tl_make(40_000)
			defer delete(text)
			for &b in text[2 << 20:] {if b >= '0' && b <= '8' {b += 1}}
			_ = os.write_entire_file(s.p, text) // in place, the same size
			tl_land(s)
			why := tl_said(s)
			tl_chk(tl_keys(d) == "0+ " && strings.has_prefix(why, "The table was not sorted, because "), fmt.tprintf("another program writes to it meanwhile: no order of two halves (%q)", why))
		}
		free_all(context.temp_allocator)
	}

	// tl_wrong without the insertion sort: each row stands after the one above it, and every
	// row that must show does.
	@(private = "file")
	tl_wrong_fast :: proc(d: ^Document) -> string {
		rows := tl_rows(tl_text(d), d.table_headerless)
		s, f := &d.table_sort, &d.table_filter
		if !table_indexed(d) || base.rows_len(&s.starts) != len(rows) {return "no view, or another number of rows"}
		off := tl_off(d)
		n := 0
		for r, i in rows {
			if base.rows_at(&s.starts, i) != r.at {return "a row begins at another place"}
			if !f.active || !off[tl_val(r, f.col)] {n += 1}
		}
		if n != table_sort_rows(d) {return fmt.tprintf("%d rows show, not %d", table_sort_rows(d), n)}
		last := -1
		for i in 0 ..< n {
			j, _ := table_sort_perm_row(d, i)
			if f.active && off[tl_val(rows[j], f.col)] {return "a row shows that is filtered out"}
			if i > 0 {
				two := [2]Tl_Row{rows[min(j, last)], rows[max(j, last)]}
				if o := tl_model(two[:], s.keys[:s.nkeys], -1, nil, nil, true); (o[0] == 0) != (last < j) {return fmt.tprintf("row %d stands above row %d", last, j)}
			}
			last = j
		}
		return ""
	}

	// The column of the row numbers: the same space on both sides of the largest one, from the
	// first line that is counted on.
	@(private = "file")
	tl_numbers :: proc() {
		fmt.println("-- the column of the numbers --")
		for rows in ([]int{1, 999, 9_999, 10_000, 123_456}) {
			sb := strings.builder_make(context.temp_allocator)
			strings.write_string(&sb, "a\n")
			for i in 0 ..< rows {strings.write_string(&sb, "x\n")}
			d := new(Document)
			d^ = doc_from_content(slice.clone(sb.buf[:]), "n.csv", .UTF8)
			d.table, d.table_delim = true, ','
			doc_index_start(d)
			w := f32(0)
			steady := true
			for {
				done := doc_index_done(d)
				table_num_settle(d, 8)
				if table_gutter_w(d) < w {steady = false}
				w = table_gutter_w(d)
				if done {break}
			}
			digits := len(fmt.tprintf("%d", rows))
			want := max(TABLE_GUTTER_W, 2 * TABLE_CELL_PAD_X + 8 * f32(digits))
			tl_chk(steady && w == want, fmt.tprintf("%d rows: %.0f wide (want %.0f), and never less before that", rows, w, want))
			doc_close(d)
			free(d)
			free_all(context.temp_allocator)
		}
	}

	// AN ORDER THAT LANDS CHANGES WHERE ROWS ARE DRAWN AND NOTHING ELSE.
	@(private = "file")
	tl_landing :: proc() {
		fmt.println("-- what a landing leaves alone --")
		g_save_wait_ms = 1
		defer g_save_wait_ms = 0
		defer table_run_hook = nil
		row :: proc(d: ^Document, n: int) -> int {
			p, _ := table_first_data_row(d)
			for _ in 0 ..< n {p, _ = table_step(d, p, 1)}
			return p
		}
		// The current cell, whether the user went there after the click or before it.
		for after in ([]bool{true, false}) {
			s := tl_begin("cell")
			defer tl_end(s)
			d := s.d
			p := row(d, 20)
			if !after {table_cur_put(d, {p = p, col = 1})}
			tl_shut()
			table_sort_set(d, 0, false)
			tl_held()
			if after {table_cur_put(d, {p = p, col = 1})}
			tl_land(s)
			first, _ := table_sort_row_at(d, 0)
			c, _ := table_cur(d)
			tl_chk(c.p == p && c.col == 1 && p != first, fmt.tprintf("the current cell stays in its row (gone to %s)", "after the click" if after else "before it"))
			tl_chk((d.top == first) != after && d.table_cur.reveal == after, "...the view goes to the first row only when the user did nothing since, else to the cell")
			was := tl_rows(tl_text(d), false)
			table_delete(s.a, d)
			now := tl_rows(tl_text(d), false)
			other := 0
			for x, i in now {if i != 20 && x.line != was[i].line {other += 1}}
			tl_chk(tl_val(now[20], 1) == "" && other == 0, "...and Delete takes the value of that row and of no other")
			tl_said(s)
		}
		{ // A scroll meanwhile is not taken back.
			s := tl_begin("scroll")
			defer tl_end(s)
			d := s.d
			tl_shut()
			table_sort_set(d, 0, false)
			tl_held()
			d.top = row(d, 500)
			top := d.top
			tl_land(s)
			tl_chk(d.top == top, "a view that was scrolled meanwhile keeps its first row")
		}
		// Marked cells: rows that stand together afterwards too, and rows that do not.
		for near in ([]bool{false, true}) {
			s := tl_begin("block")
			defer tl_end(s)
			d := s.d
			table_sort_set(d, 0, false)
			tl_land(s)
			tl_shut()
			table_sort_toggle(d, 3 if near else 4) // one more column: rows with different ids stay where they are
			if !near {table_sort_set(d, 4, false)}
			tl_held()
			a, _ := table_sort_row_at(d, 3)
			b, _ := table_sort_row_at(d, 5)
			table_cur_put(d, {p = a, col = 1})
			table_block_set(d, b, 2)
			tl_land(s)
			bl, _ := table_block(d)
			n := table_block_rows(d, bl, 1_000_000)
			c, _ := table_cur(d)
			tl_chk(c.p == a && (bl.many && n == 3 && bl.p0 == a && bl.p1 == b && bl.c1 == 2 if near else !bl.many), fmt.tprintf("three marked rows that %s: %d rows are marked", "stay together" if near else "are taken apart", n if bl.many else 0))
			table_cur_put(d, {p = a, col = 1})
			table_block_set(d, a, 3) // cells of one row
			tl_shut()
			table_sort_set(d, 2, true)
			tl_held()
			bl, _ = table_block(d)
			tl_land(s)
			after, _ := table_block(d)
			tl_chk(bl.many && after == bl, "marked cells of one row stay")
		}
		{ // An order that comes back after an edit, under cells that were marked meanwhile.
			s := tl_begin("remade")
			defer tl_end(s)
			d := s.d
			table_sort_set(d, 4, false)
			tl_land(s)
			tl_shut()
			p, _ := table_sort_row_at(d, 100)
			tl_type(d, p, 4, "a word")
			tl_held()
			a, _ := table_sort_row_at(d, 3)
			b, _ := table_sort_row_at(d, 5)
			table_cur_put(d, {p = a, col = 1})
			table_block_set(d, b, 1)
			tl_land(s)
			bl, _ := table_block(d)
			tl_chk(!bl.many || table_block_rows(d, bl, 1_000_000) == 3, "a block is never more than what was marked")
		}
		// The conditions of a filter.
		for undo in ([]bool{false, true}) {
			s := tl_begin("conditions")
			defer tl_end(s)
			d := s.d
			p := row(d, 0)
			tl_type(d, p, 4, "7")
			table_filter_to_value(d, 2, p)
			tl_land(s)
			city := table_sort_rows(d)
			tl_shut()
			table_filter_to_value(d, 1, p)
			tl_held()
			if undo {table_undo(d, false)} else {table_filter_to_value(d, 4, p)}
			tl_land(s)
			want := 0
			rows := tl_rows(tl_text(d), false)
			for r in rows {
				if tl_val(r, 2) == tl_val(rows[0], 2) && tl_val(r, 1) == tl_val(rows[0], 1) && (undo || tl_val(r, 4) == tl_val(rows[0], 4)) {want += 1}
			}
			tl_chk(table_filtered(d) && len(d.table_filter.pins) == (1 if undo else 2) && table_sort_rows(d) == want && want < city, fmt.tprintf("%s while a second condition is looked for: all of them hold (%d rows, want %d)", "an undo" if undo else "a third one", table_sort_rows(d), want))
		}
		{ // Two conditions before the first one is there.
			s := tl_begin("two")
			defer tl_end(s)
			d := s.d
			p := row(d, 0)
			tl_shut()
			table_filter_to_value(d, 2, p)
			tl_held()
			table_filter_to_value(d, 1, p)
			tl_land(s)
			tl_chk(table_filtered(d) && d.table_filter.col == 2 && len(d.table_filter.pins) == 1 && d.table_filter.n_off == 19, "two conditions, the second before the first is there")
			// The marks of the filter that is on, set after another column was asked for.
			tl_shut()
			table_filter_open(d, 0)
			tl_held()
			t: plat.Text
			dummy: plat.Window
			s.a.menu.ctx_payload = 0
			command_dispatch(.Table_Filter_Toggle, {}, s.a, &dummy, &t, 10)
			off := d.table_filter.n_off
			tl_land(s)
			tl_chk(d.table_filter.col == 2 && d.table_filter.n_off == off && off != 19, "a check mark that was set meanwhile is not taken back by another column's list")
		}
		{ // A check mark, while a cell is open: it is written, and the current cell is the one that is seen.
			s := tl_begin("open cell")
			defer tl_end(s)
			d := s.d
			table_filter_open(d, 2)
			tl_land(s)
			p := row(d, 6)
			f := table_field_on(d, p, 1, time.Second)
			table_cur_put(d, {p = p, col = 1})
			table_edit_begin(d, {p = p, col = 1}, f.s, f.e, f.val)
			clear(&d.table_edit_buf)
			append(&d.table_edit_buf, "typed here")
			table_filter_check(d, 3)
			tl_chk(!d.table_editing && tl_val(tl_rows(tl_text(d), false)[6], 1) == "typed here" && tl_wrong_fast(d) == "", "a check mark while a cell is open: what was typed is in its row, and no cell is open")
		}
		// The list of values comes only when nothing else was begun.
		for what in 0 ..< 3 {
			s := tl_begin("list")
			defer tl_end(s)
			d := s.d
			tl_shut()
			table_filter_open(d, 2, true, {50, 50})
			tl_held()
			p := row(d, 9)
			if what == 1 {
				f := table_field_on(d, p, 1, time.Second)
				table_edit_begin(d, {p = p, col = 1}, f.s, f.e, f.val)
			}
			if what == 2 {table_cur_put(d, {p = p, col = 1})}
			tl_land(s)
			tl_chk(menu_is_active(s.a) == (what == 0) && table_filtered(d), fmt.tprintf("the list of the values %s", "opens" if what == 0 else "does not open over a cell that is typed in" if what == 1 else "does not open when the user went to a cell"))
			menu_close(s.a)
		}
		g_save_wait_ms = 0
		{ // A few rows, on a PC with little left.
			d := new(Document)
			d^ = doc_from_content(slice.clone(transmute([]u8)string("a,b\n3,x\n1,y\n2,z\n")), "m.csv", .UTF8)
			d.table, d.table_delim, d.table_cols = true, ',', 2
			plat.memory_free_test, plat.memory_total_test = 700 << 20, 8 << 30
			table_sort_set(d, 0, false)
			plat.memory_free_test = -1
			tl_chk(tl_wrong(d, false) == "" && table_sorted(d), "three rows are sorted, however little memory the PC has left")
			doc_close(d)
			free(d)
		}
	}

	// WHAT WAS ASKED FOR LAST IS WHAT THE TABLE SHOWS IN THE END. Everything that a person asks of
	// the view, and everything that changes the text under it, in every order, while nothing
	// is finished: all pairs, and longer rows of them by chance. The model knows only what was
	// asked; the rows are tl_wrong's.
	@(private = "file")
	Tl_Op :: enum {
		Sort,
		Sort_Down,
		Join, // Ctrl and a click
		Clear_Sort,
		Filter, // of another column
		Filter_Again, // of the first one: its marks stay
		Clear_Filter,
		To_Value,
		Mark,
		Search, // in the open list of values
		Edit,
		Word, // in the column of numbers
		Undo,
		Lines, // another program adds some...
		Half_Line,
		Reload, // ...or writes the file again
	}
	@(private = "file")
	Tl_Wish :: struct {
		keys:    [dynamic]Sort_Key,
		filter:  bool,
		col:     int,
		off:     map[string]bool,
		one:     string, // nothing but this value, when not ""
		pins:    map[int]string,
	}
	@(private = "file")
	tl_wish_copy :: proc(w: Tl_Wish) -> (c: Tl_Wish) {
		c = w
		c.keys = slice.clone_to_dynamic(w.keys[:], context.temp_allocator)
		c.off = make(map[string]bool, context.temp_allocator)
		for k, v in w.off {c.off[k] = v}
		c.pins = make(map[int]string, context.temp_allocator)
		for k, v in w.pins {c.pins[k] = v}
		return
	}

	@(private = "file")
	tl_wishes :: proc(ops: []Tl_Op, seed: int) -> (wrong: string) {
		g_save_wait_ms = -1
		s := tl_begin("wishes", rows = 150)
		defer tl_end(s)
		d := s.d
		undo := false
		for o in ops {undo ||= o == .Undo}
		cell :: proc(d: ^Document, row, col: int) -> (p: int) {
			p = 0
			for _ in 0 ..< row + 1 {p = base.pt_line_end_cap(&d.pt, p, RENDER_LINE_CAP) + 1}
			return
		}
		if undo {tl_type(d, cell(d, 11, 0), 4, "77")} // something to undo
		w: Tl_Wish
		w.keys.allocator = context.temp_allocator
		w.off.allocator, w.pins.allocator = context.temp_allocator, context.temp_allocator
		table_sort_set(d, 4, false)
		append(&w.keys, Sort_Key{col = 4})
		table_filter_open(d, 2)
		tf_mark(d, "Lima", false)
		table_filter_apply(d)
		w.filter, w.col = true, 2
		w.off["Lima"] = true
		tl_shut(0)
		g_save_wait_ms = 1
		seen := tl_wish_copy(w) // the filter whose list can be on the screen
		listed := -1 // the column of the list that is open
		frame :: proc(s: Tl) {
			table_run_frame(s.a)
			table_settle(s.d)
			menu_filter_refresh(s.a)
		}
		key_at :: proc(w: ^Tl_Wish, col: int) -> int {
			for k, i in w.keys {if k.col == col {return i}}
			return -1
		}
		text := 0
		for o, step in ops {
			switch o {
			case .Sort, .Sort_Down:
				col := 3 if o == .Sort else 1
				table_sort_set(d, col, o == .Sort_Down)
				clear(&w.keys)
				append(&w.keys, Sort_Key{col = col, desc = o == .Sort_Down})
			case .Join:
				table_sort_toggle(d, 0)
				if i := key_at(&w, 0); i < 0 {
					if len(w.keys) < TABLE_SORT_KEYS_MAX {append(&w.keys, Sort_Key{col = 0})}
				} else if !w.keys[i].desc {w.keys[i].desc = true} else {ordered_remove(&w.keys, i)}
			case .Clear_Sort:
				table_sort_clear(d)
				table_sort_scroll_top(d)
				clear(&w.keys)
			case .Filter:
				if w.filter && w.col != 1 && table_filter_list(d).active {seen = tl_wish_copy(w) if w.col == table_filter_list(d).col else seen}
				// What can be seen, and gone on with, is what is there: not a condition still looked for.
				clear(&seen.pins)
				for p in table_filter_list(d).pins {seen.pins[p.col] = strings.clone(p.val, context.temp_allocator)}
				table_filter_open(d, 1)
				if !w.filter || w.col != 1 {
					w.filter, w.col, w.one = true, 1, ""
					clear(&w.off)
					clear(&w.pins)
				}
				listed = -1
			case .Filter_Again:
				f := table_filter_list(d)
				// (The command itself asks for no new one when the live filter is that column's.)
				if d.table_filter.active && d.table_filter.col == 2 || w.filter && w.col != 2 || f.active && f.col != 2 {continue}
				table_filter_open(d, 2)
				if !w.filter {
					w.filter, w.col, w.one = true, 2, ""
					clear(&w.off)
					clear(&w.pins)
				}
				listed = -1
			case .Clear_Filter:
				table_filter_clear(d)
				w.filter, w.one, listed = false, "", -1
				clear(&w.off)
				clear(&w.pins)
			case .To_Value:
				p := cell(d, 5, 0)
				v := strings.clone(strings.trim_space(table_shown_cell(d, p, 3)), context.temp_allocator)
				table_filter_to_value(d, 3, p)
				if w.filter && w.col != 3 {w.pins[3] = v} else {
					w.filter, w.col, w.one = true, 3, v
					clear(&w.off)
				}
			case .Mark:
				f := table_filter_list(d)
				if !f.active || f.col != 2 {continue}
				i, ok := table_value_find(f, "Paris")
				if !ok {continue}
				if d.table_filter.active && w.filter && w.col != 2 { // they go on with the filter that they see
					keys := w.keys
					w = tl_wish_copy(seen)
					w.keys = keys
				}
				table_filter_check(d, i)
				if w.off["Paris"] {delete_key(&w.off, "Paris")} else {w.off["Paris"] = true}
			case .Search:
				if !d.table_filter.active || d.table_filter.col != 2 {continue}
				if w.filter && w.col != 2 {
					keys := w.keys
					w = tl_wish_copy(seen)
					w.keys = keys
				}
				table_filter_stays(d)
				menu_open_target(s.a, menu_filter_items(s.a), 50, 50, menu_header_target(s.a, 2, .Table_Filter))
				menu_filter_query_rune(s.a, 'r')
				for it, i in s.a.menu.ctx_items {if it.cmd == .Table_Filter_Toggle && menu_item_label(s.a, it) == "Rome" {s.a.menu.item = i}}
				listed = 2
			case .Edit, .Word:
				text += 1
				tl_type(d, cell(d, 20 + step, 0), 4 if o == .Word || step % 2 == 0 else 3, "a word" if o == .Word else fmt.tprintf("%d", text * 7))
			case .Undo:
				table_undo(d, false)
			case .Lines, .Half_Line:
				if d.modified || len(d.undo) > 0 {continue}
				f, _ := os.open(s.p, os.O_WRONLY | os.O_APPEND)
				os.write_string(f, "5,new,Paris,note x,12\n6,new,Rome,note y,3\n" if o == .Lines else "7,half,Pa")
				os.close(f)
				doc_absorb_append(d, plat.file_stamp_id(s.p))
			case .Reload:
				b := tl_make(150 + step)
				_ = os.write_entire_file(s.p, b)
				delete(b)
				doc_reload(d)
				seen = tl_wish_copy(w) if table_filter_list(d).active && w.col == 2 else seen
			}
			if (seed >> uint(step)) & 1 == 0 {frame(s)}
		}
		tl_open()
		for t := time.tick_now(); time.duration_seconds(time.tick_since(t)) < 20; {
			frame(s)
			if !table_run_on(d) {break}
			time.sleep(200 * time.Microsecond)
		}
		frame(s)
		// The end.
		if d.table_sort.nkeys != len(w.keys) || table_sorted(d) != (len(w.keys) > 0) {return fmt.tprintf("sorted by %s, and %v was asked for", tl_keys(d), w.keys[:])}
		for k, i in w.keys {if x := d.table_sort.keys[i]; x.col != k.col || x.desc != k.desc {return fmt.tprintf("sorted by %s, and %v was asked for", tl_keys(d), w.keys[:])}}
		f := &d.table_filter
		if f.active != w.filter || w.filter && f.col != w.col {return fmt.tprintf("filter %v of %d, and %v of %d was asked for", f.active, f.col, w.filter, w.col)}
		if w.filter {
			off := tl_off(d)
			if w.one != "" && (off[w.one] || f.n_off == 0) {return "not the one value"}
			for v in tf_values(d) {
				if w.one == "" && off[v] != w.off[v] {return fmt.tprintf("the mark of %q is %v", v, !off[v])}
			}
			if len(f.pins) != len(w.pins) {return fmt.tprintf("%d conditions, not %d", len(f.pins), len(w.pins))}
			for p in f.pins {if w.pins[p.col] != p.val {return "another condition"}}
		}
		if x := tl_wrong(d, true); x != "" {return x}
		if x := tl_said(s); x != "" {return fmt.tprintf("said %q", x)}
		if listed == 2 && w.filter && w.col == 2 {
			if !menu_is_filter_dropdown(s.a) {return "the open list is gone"}
			m := &s.a.menu
			if string(m.query[:m.query_len]) != "r" || m.item < 0 || menu_item_label(s.a, m.ctx_items[m.item]) != "Rome" {return fmt.tprintf("the search in the list: %q, on %d", string(m.query[:m.query_len]), m.item)}
			for it in m.ctx_items {if it.cmd == .Table_Filter_Toggle && !strings.contains(strings.to_lower(menu_item_label(s.a, it), context.temp_allocator), "r") {return "the list has another value"}}
		}
		return ""
	}

	@(private = "file")
	tl_pairs :: proc(random: int) {
		fmt.println("-- what was asked for last is what shows in the end --")
		defer {
			table_inplace_min = TABLE_INPLACE_MIN
			table_run_hook = nil
			g_save_wait_ms = 0
			tl_open()
		}
		bad, n := 0, 0
		run :: proc(ops: []Tl_Op, seed, inplace: int, bad, n: ^int) {
			table_inplace_min = inplace
			n^ += 1
			if w := tl_wishes(ops, seed); w != "" {
				bad^ += 1
				if bad^ <= 25 {tl_chk(false, fmt.tprintf("%v (frames %b, in place from %d): %s", ops, seed, inplace, w))}
			}
			free_all(context.temp_allocator)
		}
		for a in Tl_Op {
			for b in Tl_Op {
				ops := [2]Tl_Op{a, b}
				for seed in 0 ..< 2 {run(ops[:], seed, 0 if (int(a) + int(b) + seed) % 2 == 0 else max(int), &bad, &n)}
			}
		}
		for i in 0 ..< random {
			rand.reset(u64(i) + 1)
			ops: [5]Tl_Op
			for &o in ops {o = Tl_Op(rand.int_max(len(Tl_Op)))}
			run(ops[:3 + i % 3], i, 0 if i % 2 == 0 else max(int), &bad, &n)
		}
		tl_chk(bad == 0, fmt.tprintf("%d rows of requests and changes, %d of them wrong", n, bad))
	}

	// A row that waits with another value says nothing about the places of the others.
	@(private = "file")
	tl_waiting :: proc() {
		N :: 12
		bad := ""
		for stale in 0 ..< N {
			for moves in 0 ..< N {
				if stale == moves {continue}
				for to in ([]string{"000", "055", "999"}) {
					sb := strings.builder_make(context.temp_allocator)
					strings.write_string(&sb, "k\n")
					for i in 0 ..< N {fmt.sbprintf(&sb, "%03d\n", i * 10 + 5)}
					d := new(Document)
					d^ = doc_from_content(slice.clone(sb.buf[:]), "w.csv", .UTF8)
					d.table, d.table_delim, d.table_cols = true, ',', 1
					table_sort_set(d, 0, false)
					table_cur_put(d, {p = 2 + stale * 4, col = 0})
					for v, i in ([]string{"500" if stale < N / 2 else "001", to}) {
						at := 2 + (stale if i == 0 else moves) * 4
						doc_replace_range(d, at, 3, transmute([]u8)v)
						if i == 0 {d.cursor, d.anchor = at, at}
					}
					d.cursor, d.anchor = 2 + stale * 4, 2 + stale * 4
					table_settle(d)
					last := ""
					for i in 0 ..< N {
						p, _ := table_sort_row_at(d, i)
						if p == 2 + stale * 4 {continue}
						v := strings.clone(table_shown_cell(d, p, 0), context.temp_allocator)
						if v < last {bad = fmt.tprintf("%q stands below %q (row %d waits, row %d got %s)", v, last, stale, moves, to)}
						last = v
					}
					if len(d.table_sort.late) != 1 {bad = "no row waits"}
					doc_close(d)
					free(d)
				}
			}
			if bad != "" {bad = strings.clone(bad)}
			free_all(context.temp_allocator)
		}
		tl_chk(bad == "", fmt.tprintf("a row takes its place while another one waits (%s)", bad))
	}

	// A row that comes or goes without a line break.
	@(private = "file")
	tl_half_lines :: proc() {
		fmt.println("-- a row without a line break --")
		bad := ""
		for gone in ([]bool{false, true}) {
			for n in ([]int{1, 3, 63, 64, 65, 128, 129}) {
				sb := strings.builder_make(context.temp_allocator)
				strings.write_string(&sb, "a")
				for i in 0 ..< n {fmt.sbprintf(&sb, "\n%d", (i * 37) % 101 + 1)}
				if !gone {strings.write_string(&sb, "\n")}
				d := new(Document)
				d^ = doc_from_content(slice.clone(sb.buf[:]), "half.csv", .UTF8)
				d.table, d.table_delim, d.table_cols = true, ',', 1
				table_sort_set(d, 0, false)
				if gone {
					tl_type(d, base.rows_at(&d.table_sort.starts, n - 1), 0, "")
				} else {
					doc_replace_range(d, d.pt.length, 0, transmute([]u8)string("5"))
				}
				if w := tl_wrong(d, true); w != "" {bad = fmt.tprintf("%d rows: %s", n, w)}
				table_filter_open(d, 0)
				if w := tl_wrong(d, true); w != "" {bad = fmt.tprintf("%d rows, filtered: %s", n, w)}
				for at in 0 ..= d.pt.length {_, _ = table_sort_pos(d, at)}
				doc_close(d)
				free(d)
			}
		}
		tl_chk(bad == "", fmt.tprintf("the last row comes or goes, and then a filter (%s)", bad))
		o, _ := base.order_make(slice.clone([]u32{1, 0, 2}))
		s, _ := base.shown_make(3)
		base.shown_count(&s, &o)
		tl_chk(base.order_row(&o, 3) == -1 && base.order_row(&o, -1) == -1 && base.order_place(&o, 3) == -1 && base.shown_row(&s, &o, 0) == -1 && base.shown_row(&s, nil, 9) == -1 && base.shown_place(&s, &o, 7) == -1 && base.shown_next(&s, 7) == -1, "a place or a row that is not there: no answer, and no crash")
	}

	@(private = "file")
	tl_struct :: proc(d: ^Document) -> string { // the rows are the lines of the text, and each is in the view once
		if !table_indexed(d) {return ""}
		rows := tl_rows(tl_text(d), d.table_headerless)
		s := &d.table_sort
		if base.rows_len(&s.starts) != len(rows) {return fmt.tprintf("%d rows, not %d", base.rows_len(&s.starts), len(rows))}
		for r, i in rows {
			if base.rows_at(&s.starts, i) != r.at {return fmt.tprintf("row %d begins elsewhere", i)}
			if inside, known := table_row_inside(d, r.at); known && inside != r.inside {return fmt.tprintf("row %d inside: %v", i, inside)}
		}
		if s.nkeys > 0 && !ts_whole(d) {return "not every row once"}
		seen := make(map[int]bool, context.temp_allocator)
		for i in 0 ..< table_sort_rows(d) {
			j, ok := table_sort_perm_row(d, i)
			if !ok || seen[j] {return "a row twice or none"}
			seen[j] = true
			if p, pok := table_sort_pos(d, rows[j].at); !pok || p != i {return "place"}
		}
		return ""
	}
	@(private = "file")
	tl_mixed :: proc(rounds: int, seed0 := u64(0)) {
		fmt.println("-- random work while an order is made --")
		defer table_inplace_min = TABLE_INPLACE_MIN
		lands, mids := 0, 0
		for round in 0 ..< rounds {
			seed := seed0 + u64(round) + 1
			rand.reset(seed)
			table_inplace_min = 0 if round % 2 == 0 else max(int)
			g_save_wait_ms = 1
			a := new(App)
			a.settings = settings_default()
			a.settings.remember_views = false
			menu_init(&a.menu)
			app_new_scratch(a)
			text := tl_random_text(1 + rand.int_max(70))
			d := app_active(a)
			table_run_frame(a)
			doc_replace_range(d, 0, 0, transmute([]u8)text)
			d.table, d.table_delim, d.table_cols = true, ',', 4
			if rand.int_max(5) == 0 {d.table_header_mode, d.table_headerless = .Data, true}
			hist: [dynamic]string
			hist.allocator = context.temp_allocator
			bad := ""
			for step in 0 ..< 30 {
				col := rand.int_max(4)
				if !table_run_on(d) && rand.int_max(2) == 0 {tl_shut(0)}
				was := tl_text(d)
				what := ""
				mid := table_run_on(d)
				write := false
				op := rand.int_max(17)
				switch op {
				case 0, 1:
					what = fmt.tprintf("sort %d", col);table_sort_set(d, col, rand.int_max(2) == 0)
				case 2:
					what = fmt.tprintf("toggle %d", col);table_sort_toggle(d, col)
				case 3:
					what = fmt.tprintf("filter %d", col);table_filter_open(d, col)
				case 4:
					if !d.table_filter.active || table_filter_count(&d.table_filter) == 0 {continue}
					i := rand.int_max(table_filter_count(&d.table_filter))
					what = "mark"
					table_filter_mark(&d.table_filter, i, !table_filter_on(&d.table_filter, i));table_filter_apply(d)
				case 5:
					p, ok := table_sort_row_at(d, rand.int_max(max(table_sort_rows(d), 1)))
					if !ok {continue}
					what = "to value";table_filter_to_value(d, col, p)
				case 6, 7, 8: // a cell, by the row that the view says; or an open cell over a landing
					rows := tl_rows(was, d.table_headerless)
					if len(rows) == 0 {continue}
					p := rows[rand.int_max(len(rows))].at
					if table_indexed(d) {ok: bool;p, ok = table_sort_row_at(d, rand.int_max(max(table_sort_rows(d), 1)));if !ok {continue}}
					j := -1
					for r, i in rows {if r.at == p {j = i}}
					if j < 0 {bad = "the view names a row that is no line";break}
					val := tl_word(col == 1 && rand.int_max(4) > 0)
					what = fmt.tprintf("type %q col %d row %d (op %d)", val, col, j, op)
					f := table_field_on(d, p, col, time.Second)
					if f.why != .None {continue}
					table_edit_begin(d, {p = p, col = col}, f.s, f.e, f.val)
					d.table_edit_pad, d.table_edit_quote = f.pad, f.quote
					clear(&d.table_edit_buf);append(&d.table_edit_buf, val)
					if op == 8 { // the order lands under it
						tl_open()
						for table_run_on(d) {table_run_frame(a);time.sleep(200 * time.Microsecond)}
						if rand.int_max(2) == 0 {table_edit_flush(d)}
					}
					c := table_edit_commit(d)
					if d.table_cur.owed {d.table_cur.owed = false;table_resort(d, p)}
					if d.table_editing {table_edit_cancel(d)}
					now := tl_rows(tl_text(d), d.table_headerless)
					if len(now) == len(rows) {
						for x, i in now {if i != j && x.line != rows[i].line {bad = "ANOTHER ROW"}}
						if tl_val(now[j], col) != strings.trim_space(val) {bad = fmt.tprintf("not written (%v)", c)}
					} else if !(j == len(rows) - 1 && len(now) == j) {bad = "lines"}
					write = true
				case 9:
					what = "undo";table_undo(d, false);write = true
				case 10:
					what = "redo";table_undo(d, true);write = true
				case 11: // a line goes, or comes (another way than the table)
					rows := tl_rows(was, d.table_headerless)
					if len(rows) < 3 {continue}
					r := rows[rand.int_max(len(rows) - 1)]
					what = "line goes or comes"
					if rand.int_max(2) == 0 {doc_replace_range(d, r.at, len(r.line) + 1, nil)} else {doc_replace_range(d, r.at, 0, transmute([]u8)string("z,5,\"q\",1\n"))}
					write = true
				case 12: // a block
					p, ok := table_sort_row_at(d, rand.int_max(max(table_sort_rows(d), 1)))
					if !table_indexed(d) || !ok {continue}
					cells := [4]string{tl_word(false), tl_word(true), tl_word(false), tl_word(true)}
					to := Table_Pos{p = p, col = min(col, 2)}
					if rand.int_max(3) == 0 {to = {p = d.pt.length, col = min(col, 2), below = true}}
					// which rows, by the view as it is now
					rows := tl_rows(was, d.table_headerless)
					want := make(map[int]int, context.temp_allocator)
					if !to.below {
						pos, _ := table_sort_pos(d, p)
						for k in 0 ..< 2 {if q, qok := table_sort_row_at(d, pos + k); qok {for r, i in rows {if r.at == q {want[i] = k}}}}
					}
					res, _, added, _ := table_write_cells(d, to, {rows = 2, cols = 2, cells = cells[:]})
					what = fmt.tprintf("block %v %v +%d", to, res, added)
					now := tl_rows(tl_text(d), d.table_headerless)
					if res == .Done {
						if len(now) != len(rows) + added {bad = "block: lines"} else {
							for r, i in rows {
								k, in_ := want[i]
								if !in_ && now[i].line != r.line && !(i == len(rows) - 1 && added > 0) {bad = "BLOCK: ANOTHER ROW"}
								if in_ {for c in 0 ..< 2 {if tl_val(now[i], to.col + c) != strings.trim_space(cells[k * 2 + c]) {bad = fmt.tprintf("block: row %d has not got it: %q", i, now[i].line)}}}
							}
						}
					}
					write = true
				case 13:
					what = "clear sort";table_sort_clear(d)
				case 14:
					what = "cancel";table_run_cancel(a, d)
				case 15:
					what = "clear filter";table_filter_clear(d)
				case 16:
					what = "land"
					tl_open()
					for table_run_on(d) {table_run_frame(a);time.sleep(200 * time.Microsecond)}
				}
				if mid {mids += 1}
				append(&hist, fmt.tprintf("%s%s", "*" if mid else "", what))
				if !write && tl_text(d) != was {bad = "the text changed"}
				if bad == "" {bad = tl_struct(d)}
				if rand.int_max(3) == 0 {table_run_frame(a)}
				if bad == "" {bad = tl_struct(d)}
				if bad == "" && (op == 16 || rand.int_max(4) == 0) {
					tl_open()
					for table_run_on(d) {table_run_frame(a);time.sleep(200 * time.Microsecond)}
					lands += 1
					if d.table_filter.active {table_filter_apply(d)}
					bad = tl_wrong(d, true)
				}
				if bad != "" {
					tl_chk(false, fmt.tprintf("seed %d step %d: %s", seed, step, bad))
					for h in hist {fmt.println("      ", h)}
					break
				}
			}
			tl_open()
			app_destroy(a)
			free_all(context.temp_allocator)
		}
		table_run_hook = nil
		g_save_wait_ms = 0
		tl_chk(lands > rounds, fmt.tprintf("%d rounds, %d landings checked, %d steps while a run was on", rounds, lands, mids))
	}

	// The numbers beside the rows, with names above them and without, sorted and not.
	@(private = "file")
	tl_beside_rows :: proc() {
		for bare in ([]bool{false, true}) {
			d := new(Document)
			d^ = doc_from_content(slice.clone(transmute([]u8)string("a\nb\nc\nd\n")), "n.csv", .UTF8)
			d.table, d.table_delim, d.table_cols, d.table_headerless = true, ',', 1, bare
			doc_index_start(d)
			for !doc_index_done(d) {}
			plain := fmt.tprint(table_abs_rows(d, 3))
			table_sort_set(d, 0, false)
			tl_chk(plain == "[0, 1, 2]" && plain == fmt.tprint(table_abs_rows(d, 3)), fmt.tprintf("the numbers of the rows, %s: %s", "no names" if bare else "names", plain))
			doc_close(d)
			free(d)
		}
	}

	table_large_test :: proc() -> int {
		tl_bad = 0
		tl_beside_rows()
		tl_numbers()
		tl_random(400 if os.get_env("TL_QUICK", context.temp_allocator) == "" else 10)
		tl_beside()
		tl_landing()
		tl_pairs(200 if os.get_env("TL_QUICK", context.temp_allocator) == "" else 60)
		tl_waiting()
		tl_half_lines()
		tl_mixed(150 if os.get_env("TL_QUICK", context.temp_allocator) == "" else 20, u64(strconv.parse_int(os.get_env("TL_SEED", context.temp_allocator)) or_else 0))
		return tl_bad
	}
}
