// Layer: program -- cells as text: copy, cut, paste and delete of a cell or a block, and
// the typed text that could not be written.
//
// ONLY THE BYTES OF THE CELLS THAT CHANGE are written. A cell that was in quotes stays in
// quotes, one that needs quotes gets them, and the separators, the line breaks and every
// other cell stay byte for byte. All cells of a block are checked before the first one is
// written, and they are one undo step: a block is written whole or not at all.
package main

import fmt "src:say"
import "core:slice"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// More cells than this are refused in one paste or delete. They are written on the main
// thread, one edit each.
TABLE_WRITE_MAX :: 100_000

TABLE_BREAKS_NOTE :: "The copied text had line breaks inside a cell. They were pasted as spaces."

// `s` with each line break as one space: a cell is one line of the file here.
table_one_line :: proc(s: string, allocator := context.temp_allocator) -> (out: string, breaks: bool) {
	if strings.index_any(s, "\r\n") < 0 {return s, false}
	b := make([]u8, len(s), allocator)
	n := 0
	for i := 0; i < len(b); i += 1 {
		c := s[i]
		if c == '\r' && i + 1 < len(s) && s[i + 1] == '\n' {continue}
		b[n] = ' ' if c == '\r' || c == '\n' else c
		n += 1
	}
	return string(b[:n]), true
}

// Values by rows, for rows x cols cells. `wide` x (len(cells) / wide) values are there;
// a larger block repeats them, as a spreadsheet does (table_paste). 0: as wide as cols.
Table_Fill :: struct {
	rows, cols: int,
	cells:      []string,
	wide:       int,
}

@(private = "file")
fill_at :: proc(f: Table_Fill, r, c: int) -> string {
	wide := f.wide if f.wide > 0 else f.cols
	return f.cells[r % (len(f.cells) / wide) * wide + c % wide]
}

Table_Write :: enum u8 {
	Done, // or nothing to change
	Refused, // a cell of the block cannot be edited (`why`)
	Too_Many,
	Dropped, // the file changed on disk, or no memory: said by others
}

@(private = "file")
Splice :: struct {
	at, n: int,
	text:  string,
	col:   int, // the first cell of it
}

// Write `fill` from the cell `to` on, down the rows of the view. Rows that the view does not
// have are added at the end of the file (all of them, from the empty row below the last);
// the columns must all be there.
table_write :: proc(app: ^App, doc: ^Document, to: Table_Pos, fill: Table_Fill) -> (res: Table_Write, why: Table_Cell_Refusal, added: int) {
	if fill.rows * fill.cols > TABLE_WRITE_MAX {return .Too_Many, .None, 0}
	if !edit_may_begin(app, doc) {return .Dropped, .None, 0}
	view: Table_Undo_Result
	res, why, added, view = table_write_cells(doc, to, fill)
	if !table_undo_kept(view) {app_note(app, table_undo_note(view, "Done."))}
	return
}

// The same, for a caller that has asked whether the edit may begin.
@(optimization_mode = "favor_size")
table_write_cells :: proc(doc: ^Document, to: Table_Pos, fill: Table_Fill) -> (res: Table_Write, why: Table_Cell_Refusal, added: int, kept: Table_Undo_Result) {
	p, col := to.p, to.col
	_, temp := edit_mem_begin()
	context.temp_allocator = temp
	delim := table_delim_of(doc)

	// The rows, and which row of `fill` each takes: in the order of the file from here on.
	Row :: struct {
		p, r: int,
	}
	rows := make([dynamic]Row, 0, fill.rows, context.temp_allocator)
	q := p
	for r in 0 ..< (0 if to.below else fill.rows) {
		append(&rows, Row{q, r})
		nq, n := table_step(doc, q, 1)
		if n == 0 {break}
		q = nq
	}
	last_p := rows[len(rows) - 1].p if len(rows) > 0 else p
	added = fill.rows - len(rows)
	slice.sort_by(rows[:], proc(a, b: Row) -> bool {return a.p < b.p})

	edits := make([dynamic]Splice, 0, len(rows) * fill.cols, context.temp_allocator)
	for row in rows {
		line: string
		line, why = table_line_open(doc, row.p, TABLE_CHECK_WAIT)
		if why != .None {return .Refused, why, 0, {}}
		pos, k, quoted := 0, 0, false
		for f in base.csv_next_field(line, delim, &pos) {
			c := k - col
			k += 1
			quoted = f.quoted
			if f.open {
				if c >= 0 && c < fill.cols || k <= col {return .Refused, .Open_Field, 0, {}}
			}
			if c < 0 || c >= fill.cols {continue}
			val := fill_at(fill, row.r, c)
			if val == base.csv_field_value(line, f, context.temp_allocator) {continue}
			append(&edits, Splice{row.p + f.s, f.e - f.s, csv_serialize(val, delim, f.quoted), c + col})
		}
		// Cells that this row does not have yet: the separators up to the last one that
		// gets a value.
		sb := strings.builder_make(context.temp_allocator)
		pending, had := 0, k
		for ; k < col + fill.cols; k += 1 {
			pending += 1
			val := fill_at(fill, row.r, k - col) if k >= col else ""
			if val == "" {continue}
			for _ in 0 ..< pending {strings.write_byte(&sb, delim)}
			pending = 0
			strings.write_string(&sb, csv_serialize(val, delim, quoted))
		}
		if strings.builder_len(sb) > 0 {append(&edits, Splice{row.p + len(line), 0, strings.to_string(sb), had})}
	}
	made := 0 // where the first new row begins
	if added > 0 {
		text: string
		lead: int
		text, lead, why = new_rows(doc, col, fill, len(rows), delim)
		made = doc.pt.length + lead
		if why != .None {return .Refused, why, 0, {}}
		append(&edits, Splice{doc.pt.length, 0, text, -1 - col}) // new rows: see table_undo
	}
	if len(edits) == 0 {return .Done, .None, 0, {}}
	if edit_mem_failed(doc) {return .Dropped, .None, 0, {}}

	// Bottom up, so that every offset is still true when its turn comes. The sort and the
	// filter are taken down before and built once after: kept, each edit would move every
	// row of theirs.
	first := edits[0]
	if doc.pt.length == 0 {
		// A new table: what is typed in it are values, and a header would close the first
		// row to the user. "First row is data" turns it into the names.
		doc.table_header_mode, doc.table_headerless = .Data, true
	}
	indexed := table_indexed(doc)
	view := table_view_hold(doc)
	doc_batch_begin(doc, .Replace)
	#reverse for e in edits {doc_replace_range(doc, e.at, e.n, transmute([]u8)e.text)}
	ok := doc_batch_end(doc, len(edits))
	moved :: proc(edits: []Splice, at: int) -> int {
		d := 0
		for e in edits {
			if e.at >= at {break}
			d += len(e.text) - e.n
		}
		return at + d
	}
	if ok {
		doc.state_cell = {first.at + 1, first.col}
		doc.top = clamp(moved(edits[:], doc.top), 0, doc.pt.length)
		clear(&doc.table_widths) // the columns fit again in the next frame
	}
	switch {
	case !ok:
		table_view_back(doc, &view) // the text is what it was
	case !table_view_stays(doc, &view, len(rows) + added):
		kept = table_view_put(doc, &view)
	case:
		shifts := make([dynamic]Row_Shift, 0, len(edits), context.temp_allocator)
		#reverse for e in edits {append(&shifts, Row_Shift{e.at, len(e.text) - e.n})}
		lines := make([dynamic]int, 0, len(rows), context.temp_allocator)
		for row in rows {append(&lines, moved(edits[:], row.p))}
		news := make([dynamic]int, 0, added, context.temp_allocator)
		if added > 0 {
			at := made // before the other cells got longer or shorter
			for e in edits[:len(edits) - 1] {at += len(e.text) - e.n}
			append(&news, at)
			for len(news) < added {
				q := base.pt_line_end_cap(&doc.pt, news[len(news) - 1], RENDER_LINE_CAP) + 1
				if q >= doc.pt.length || table_byte_at(doc, q - 1) != '\n' {break}
				append(&news, q)
			}
		}
		if len(news) != added || !table_view_go_on(doc, &view, shifts[:], lines[:], news[:]) {kept = table_view_put(doc, &view)}
	}
	if !ok {return .Dropped, .None, 0, kept}
	table_cur_put(doc, {p = made if to.below else moved(edits[:], p), col = col})
	doc.table_cur.reveal = true
	// What was written is marked, where the rows are still beside each other.
	if !indexed && added == 0 && fill.rows * fill.cols > 1 {table_block_set(doc, moved(edits[:], last_p), col + fill.cols - 1)}
	return .Done, .None, added, kept
}

// The rows of `fill` from `from` on as lines for the end of the file. They have as many
// cells as the header, quotes where the last row has them, and the line break of the
// file; and the file ends with one afterwards if it did before, or was empty. `lead`: the
// bytes before the first of them.
@(optimization_mode = "favor_size")
new_rows :: proc(doc: ^Document, col: int, fill: Table_Fill, from: int, delim: u8) -> (text: string, lead: int, why: Table_Cell_Refusal) {
	end := doc.pt.length
	ends := end == 0 || table_byte_at(doc, end - 1) == '\n'
	last, exact := base.pt_line_start_cap(&doc.pt, end - 1 if ends else end, RENDER_LINE_CAP)
	if end == 0 {last, exact = 0, true}
	line := ""
	line, why = table_line_open(doc, last, TABLE_CHECK_WAIT)
	if why == .None && !exact {why = .Line_Too_Long}
	if why != .None {return}
	quoted := make([dynamic]bool, 0, 16, context.temp_allocator)
	pos := 0
	for f in base.csv_next_field(line, delim, &pos) {
		if f.open {return "", 0, .Open_Field} // new rows would be a part of that cell
		append(&quoted, f.quoted)
	}
	// The line break the file has, wherever one is near; its mode for a single line.
	eol := "\r\n" if doc.eol == .CRLF else "\n"
	if brk := end - 1 if ends else last - 1; brk >= 0 {
		eol = "\r\n" if brk > 0 && table_byte_at(doc, brk - 1) == '\r' else "\n"
	}
	head := len(csv_fields(table_row_shown_line(doc, 0), delim))
	width := max(head, col + fill.cols)
	if !ends {lead = len(eol)}
	sb := strings.builder_make(context.temp_allocator)
	for r in from ..< fill.rows {
		if !ends {strings.write_string(&sb, eol)}
		for c in 0 ..< width {
			if c > 0 {strings.write_byte(&sb, delim)}
			val := fill_at(fill, r, c - col) if c >= col && c < col + fill.cols else ""
			strings.write_string(&sb, csv_serialize(val, delim, c < len(quoted) && quoted[c]))
		}
		if ends {strings.write_string(&sb, eol)}
	}
	return strings.to_string(sb), lead, .None
}

// --- the commands -----------------------------------------------------------------

@(private = "file")
write_said :: proc(app: ^App, res: Table_Write, why: Table_Cell_Refusal, what: string) -> bool {
	switch res {
	case .Done:
		return true
	case .Refused:
		app_note(app, table_cell_refusal_note(why))
	case .Too_Many:
		app_note(app, fmt.tprintf("%s The limit is %d cells at a time.", what, TABLE_WRITE_MAX))
	case .Dropped:
	}
	return false
}

// One value into the current cell, through the open field's own commit, so that a sorted
// row waits in its place until the user leaves it.
@(private = "file")
write_one :: proc(app: ^App, doc: ^Document, c: Table_Pos, val: string) {
	if !edit_may_begin(app, doc) {return}
	f := table_field_on(doc, c.p, c.col, TABLE_CHECK_WAIT)
	if f.why != .None {
		app_note(app, table_cell_refusal_note(f.why))
		return
	}
	table_edit_begin(doc, c, f.s, f.e, f.val)
	doc.table_edit_pad, doc.table_edit_quote = f.pad, f.quote
	clear(&doc.table_edit_buf)
	append(&doc.table_edit_buf, ..transmute([]u8)val)
	switch table_edit_commit(doc, resort = false) {
	case .Open: // no memory: said by notice_tick. Nothing is typed here that could be lost
		table_edit_cancel(doc)
	case .Written:
		table_owe(doc, c.p)
	case .Same, .Lost:
	}
	doc.table_cur.reveal, doc.table_cur.resume = true, false // typing after this replaces the value
}

table_delete :: proc(app: ^App, doc: ^Document) -> bool {
	doc.table_cur.resume = false
	b, ok := table_block(doc)
	if !ok {
		if c, cok := table_cur(doc); cok && c.head {table_head_note(app)}
		return false
	}
	if !b.many {
		write_one(app, doc, {p = b.p0, col = b.c0}, "")
		return true
	}
	n := table_block_rows(doc, b, TABLE_WRITE_MAX + 1)
	res, why, _ := table_write(app, doc, {p = b.p0, col = b.c0}, {rows = n, cols = b.c1 - b.c0 + 1, cells = {""}, wide = 1})
	return write_said(app, res, why, "Nothing was deleted.")
}

// How many rows the block has, counted to `limit`.
table_block_rows :: proc(doc: ^Document, b: Table_Block, limit: int) -> int {
	if table_indexed(doc) {
		p0, _ := table_sort_pos(doc, b.p0)
		p1, _ := table_sort_pos(doc, b.p1)
		return min(p1 - p0 + 1, limit)
	}
	n := 1
	for p := b.p0; p < b.p1 && n < limit; n += 1 {
		q, m := table_step(doc, p, 1)
		if m == 0 {break}
		p = q
	}
	return n
}

// The block as text: the values of the cells, a tab between them, a line break between the
// rows. The caller frees it. `why`: a row holds only a piece of a value -- a part of a
// record of several lines, or of a line over the cap. Pieces look like data in the other
// program, so nothing is copied then. Not ok without a reason: over `limit` bytes.
//
// Past table_quote_cap nobody can say whether a row is such a part. There the row is copied
// as it shows.
table_block_text :: proc(doc: ^Document, b: Table_Block, limit := FILTER_COPY_MAX, allocator := context.allocator) -> (s: string, ok: bool, why: Table_Cell_Refusal) {
	sb := strings.builder_make(allocator)
	delim := table_delim_of(doc)
	pos := 0
	if table_indexed(doc) {pos, _ = table_sort_pos(doc, b.p0)}
	line: [RENDER_LINE_CAP]u8
	val: [RENDER_LINE_CAP]u8
	p := b.p0
	indexed := table_indexed(doc)
	known, goes_on := true, false // is it known where records begin, and does the last row's go on?
	for {
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		switch {
		case p == b.p0 || indexed:
			// The rows of a sorted view are not beside each other: each one is asked.
			why = table_row_whole(doc, p, TABLE_CHECK_WAIT)
			known = why != .Quote_Unknown
			if !known {why = .None}
		case known && goes_on:
			why = .Continuation
		case table_line_capped(doc, p, end):
			why = .Line_Too_Long
		}
		if why != .None {
			strings.builder_destroy(&sb)
			return "", false, why
		}
		goes_on = false
		n := base.pt_read(&doc.pt, p, line[:end - p])
		if n > 0 && line[n - 1] == '\r' {n -= 1}
		at, k := 0, 0
		for {
			f, fok := base.csv_next_field(string(line[:n]), delim, &at)
			if k > b.c1 && !fok {break}
			goes_on = fok && f.open
			if goes_on && k <= b.c1 {
				strings.builder_destroy(&sb)
				return "", false, .Open_Field
			}
			if k >= b.c0 && k <= b.c1 {
				if k > b.c0 {strings.write_byte(&sb, '\t')}
				if fok {base.clip_cell_write(&sb, base.csv_field_value_into(string(line[:n]), f, val[:]))}
			}
			k += 1
		}
		if strings.builder_len(sb) > limit {
			strings.builder_destroy(&sb)
			return "", false, .None
		}
		if p == b.p1 {break}
		// By position under a sort or a filter: a look-up, not a search for each row.
		if table_indexed(doc) {
			pos += 1
			p = table_sort_row_at(doc, pos) or_break
		} else {
			np, more, _ := table_row_next(doc, p, 0)
			if !more || np > b.p1 {break}
			p = np
		}
		strings.write_string(&sb, "\r\n")
	}
	return strings.to_string(sb), true, .None
}

@(optimization_mode = "favor_size")
table_copy :: proc(app: ^App, doc: ^Document, w: ^plat.Window, cut: bool) {
	b, ok := table_block(doc)
	if !ok {
		c, cok := table_cur(doc)
		if !cok {return}
		if c.below {return}
		if cut {table_head_note(app);return}
		// A column's name.
		sb := strings.builder_make(context.temp_allocator)
		base.clip_cell_write(&sb, table_col_label(doc, c.col))
		if !plat.clipboard_set_text(w.hwnd if w != nil else nil, strings.to_string(sb)) {app_error(app, clip_fail_text(.None, false))}
		return
	}
	s, fits, piece := table_block_text(doc, b)
	defer delete(s)
	if piece != .None {
		app_note(app, table_piece_note(piece))
		return
	}
	if !fits {
		app_error(app, clip_fail_text(.Too_Large, cut))
		return
	}
	if s == "" && !cut {return} // one empty cell: what is on the clipboard is worth more
	if s != "" {
		done, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd if w != nil else nil, s)
		if !done {
			app_error(app, clip_fail_text(why, cut))
			return
		}
		if cut && !table_delete(app, doc) {return}
		clip_inexact_note(app, nuls, stray, cut)
	}
}

// Why a row is not copied.
table_piece_note :: proc(why: Table_Cell_Refusal) -> string {
	#partial switch why {
	case .Line_Too_Long:
		return fmt.tprintf("Nothing was copied. A row is longer than %d bytes. Copy it in the text view.", RENDER_LINE_CAP)
	case .Quote_Pending:
		return table_cell_refusal_note(why)
	}
	return "Nothing was copied. A cell goes on in the next line. Copy it in the text view."
}

table_paste :: proc(app: ^App, doc: ^Document, w: ^plat.Window) {
	doc.table_cur.resume = false
	b, ok := table_block(doc)
	to := Table_Pos{p = b.p0, col = b.c0}
	if !ok {
		c, cok := table_cur(doc)
		if cok && c.head {table_head_note(app)}
		if !cok || !c.below {return}
		to = c
	}
	clip := plat.clipboard_read(w.hwnd if w != nil else nil, context.temp_allocator)
	if clip.why == .No_Memory {doc.no_memory = true}
	if clip.text == "" {return}
	cells := make([dynamic]string, 0, 16, context.temp_allocator)
	ends := make([dynamic]int, 0, 16, context.temp_allocator) // where each row ends in `cells`
	pos, breaks, cols := 0, false, 0
	for {
		cell, row_end := base.clip_cell_next(clip.text, &pos) or_break
		one, brk := table_one_line(cell)
		breaks |= brk
		append(&cells, one)
		if row_end {
			append(&ends, len(cells))
			cols = max(cols, len(cells) - (ends[len(ends) - 2] if len(ends) > 1 else 0))
		}
		if len(cells) > TABLE_WRITE_MAX {
			write_said(app, .Too_Many, .None, "Nothing was pasted.")
			return
		}
	}
	fill := Table_Fill{rows = len(ends), cols = cols, cells = cells[:]}
	added := 0
	if len(cells) == 1 && !b.many && !to.below {
		write_one(app, doc, to, cells[0])
	} else {
		// An empty file has no columns yet, so it takes as many as there are.
		if room := table_col_count(doc) - to.col; cols > room && doc.pt.length > 0 {
			// A new column would change every row of the file.
			app_note(app, fmt.tprintf("Nothing was pasted. The copied cells have %d columns, and the table has %d from here on.", cols, room))
			return
		}
		if fill.rows * cols > TABLE_WRITE_MAX {
			write_said(app, .Too_Many, .None, "Nothing was pasted.")
			return
		}
		// Rows of different lengths: a cell that is not there is an empty one.
		if fill.rows * cols != len(cells) {
			full := make([]string, fill.rows * cols, context.temp_allocator)
			from := 0
			for end, r in ends {
				copy(full[r * cols:], cells[from:end])
				from = end
			}
			fill.cells = full
		}
		// A marked block that the copied one goes into without a rest is filled with it.
		fill.wide = cols
		if b.many {
			h, w := table_block_rows(doc, b, TABLE_WRITE_MAX + 1), b.c1 - b.c0 + 1
			if h % fill.rows == 0 && w % cols == 0 || len(cells) == 1 {fill.rows, fill.cols = h, w}
		}
		res, why, n := table_write(app, doc, to, fill)
		if !write_said(app, res, why, "Nothing was pasted.") {return}
		added = n
	}
	note := ""
	if added > 0 {note = "1 row was added at the end." if added == 1 else fmt.tprintf("%d rows were added at the end.", added)}
	if breaks {note = TABLE_BREAKS_NOTE if note == "" else fmt.tprintf("%s %s", note, TABLE_BREAKS_NOTE)}
	if clip.replaced > 0 {note = strings.trim_left_space(fmt.tprintf("%s %s", note, paste_replaced_text(clip.replaced)))}
	if note != "" {app_note(app, note)}
}

// --- the text that could not be written -------------------------------------------
//
// Another program can replace the file while a cell is open. When the table is read again
// and the row is another one, there is no place for what was typed. It is shown in an
// error card, with a button that copies it, and it stays there until the user closes it.
// Not in the document: the tab can be closing.

@(private = "file")
Table_Lost :: struct {
	text, name: string, // heap; the last one
	due:        bool, // not said yet
	gen:        u64, // the tab, until the keys after it are held (table_lost_hold)
}
@(private = "file")
g_table_lost: Table_Lost

@(optimization_mode = "favor_size")
table_lose :: proc(doc: ^Document, text: []u8) {
	l := &g_table_lost
	delete(l.text)
	delete(l.name)
	l^ = {text = strings.clone(string(text)), name = strings.clone(doc_display_name(doc)), due = true, gen = doc.gen}
}

// The keys that come after a cell that could not be written were typed for the old file too
// (typed_held.odin). Whoever committed the cell may not have the App: so the next edit asks,
// and the frame.
table_lost_hold :: proc(app: ^App, doc: ^Document) {
	l := &g_table_lost
	if app == nil || doc == nil || l.gen == 0 || l.gen != doc.gen {return}
	l.gen = 0
	typed_held_begin(app, doc)
}

lost_text_short :: proc(s: string) -> string {
	return s if len(s) <= 80 else fmt.tprintf("%s…", s[:base.char_floor(transmute([]u8)s, 80)])
}

// The session ends, and nobody will see that card: a file in the Recovered folder has the text.
table_lost_keep :: proc() {
	l := &g_table_lost
	if !l.due || l.text == "" {return}
	if dst, ok := recovered_free_path(0, l.name, plat.process_id()); ok && kept_write(dst, transmute([]u8)l.text) {l.due = false}
}

// Does the user still have to be told? Then a tab or the window that is about to close
// stays (request_close_tab, window_close_request).
table_lost_due :: proc() -> bool {return g_table_lost.due}

table_lost_tick :: proc(app: ^App) {
	l := &g_table_lost
	table_lost_hold(app, app_active(app))
	l.gen = 0 // lost on the way to another tab: a key that comes later is for the new text
	if !l.due || app == nil {return}
	l.due = false
	shown := lost_text_short(l.text)
	notice_error(app, fmt.tprintf("%s changed on disk and was read again. What you typed in the cell was not written: %s", l.name, shown), .Cell_Lost, {{"Copy the text", .Table_Copy_Lost, ""}})
}

// The button of that card, and of the one for letters typed into a text read again
// (typed_held.odin). Both can be up, each with a text of its own.
table_lost_copy :: proc(app: ^App, w: ^plat.Window) {
	text := string(app.typed.said[:]) if app.typed.copies else g_table_lost.text
	app.typed.copies = false
	if text == "" {return}
	if !plat.clipboard_set_text(w.hwnd if w != nil else nil, text) {app_error(app, clip_fail_text(.None, false))}
}
