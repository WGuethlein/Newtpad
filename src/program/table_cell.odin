// Layer: program -- the table's current cell: where it is, the keys and the press that
// move it, the block of cells around it, and the field of a cell that is open.
//
// ONE PLACE WITH THE CARET. The current cell is the cell that the caret
// (Document.cursor) lies in, so the text and the table are always at the same spot: a
// find that jumps, an undo, a restored session and Ctrl+T need nothing of their own.
// What an offset cannot say is kept beside it in Table_Cur, and counts only while the
// caret is where this file left it: a column that a short row does not have, and the
// other corner of a block.
//
// The header is a row too, one above the first: Up from the first row goes there. And one
// below the last is an empty row that the file does not have: Enter and Down on the last
// row and Tab in the last cell go there, and a value typed there makes it a row.
//
// table_write.odin writes cells. The open field commits through table_edit_commit.
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

Table_Cur :: struct {
	at, col: int, // the caret as this file left it, and the column it means there
	head:    bool, // byte 0 is the header's first cell, not the start of a file nobody moved in
	below:   bool, // the empty row after the last one; the caret is at the end of the text
	reveal:  bool, // bring the cell on screen in this frame
	seen:    int, // the caret of the last frame, while `shown`: a caret that something else
	shown:   bool, // moved (a find) is brought on screen too
	rows:    int, // how many rows that frame had: a message can take some
	// The other corner of a block of cells. An edit moves it only in table_write.odin;
	// after any other the block is over.
	block:   bool,
	far_p:   int,
	far_col: int,
	epoch:   u64,
	typed:   bool, // the open cell was opened by typing: the arrows leave it, as in a spreadsheet
	owed:    bool, // a value of a row changed and the row is not sorted in yet: the one at owed_p
	owed_p:  int,
	puts:    int, // how often a cell was made the current one, the same one too (run_moved)
	// The open cell was closed, but not by the user's own "I am done" (a save, another tab,
	// a file that was read again), or they could not go on from it: the next letter goes
	// behind the value instead of over it. Until the current cell is another one.
	resume:  bool,
}

Table_Pos :: struct {
	p:     int, // the row: where its line begins (table_row_start). 0 for the header
	col:   int,
	head:  bool,
	below: bool, // the empty row after the last; p is the end of the text
}

table_delim_of :: proc(doc: ^Document) -> u8 {return doc.table_delim if doc.table_delim != 0 else ','}

// The columns the keys can go to. The widths are empty between an edit and the next draw.
table_col_count :: proc(doc: ^Document) -> int {
	return max(1, len(doc.table_widths) if len(doc.table_widths) > 0 else doc.table_cols)
}

// The row that byte `off` is in.
@(private = "file")
@(optimization_mode = "favor_size")
row_of :: proc(doc: ^Document, off: int) -> int {
	p, _ := base.pt_line_start_cap(&doc.pt, clamp(off, 0, doc.pt.length), RENDER_LINE_CAP)
	// The empty line after the last line break is no row.
	if p >= doc.pt.length && p > 0 {p, _ = base.pt_line_start_cap(&doc.pt, doc.pt.length - 1, RENDER_LINE_CAP)}
	// A line over the cap is several rows (table_row_next).
	if e := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP); off >= e && e < doc.pt.length && table_byte_at(doc, e) != '\n' {p = e}
	return p
}

// The field that byte `at` of the shown line is in, and the number of fields.
@(private = "file")
@(optimization_mode = "favor_size")
field_of :: proc(line: string, delim: u8, at: int) -> (col, n: int) {
	pos := 0
	col = -1
	for f in base.csv_next_field(line, delim, &pos) {
		if col < 0 && at <= f.e {col = n}
		n += 1
	}
	return col if col >= 0 else n - 1, n
}

// Where the field `col` begins in the line; the end of the line when it has no such field.
@(private = "file")
field_start :: proc(line: string, delim: u8, col: int) -> int {
	pos, k := 0, 0
	for f in base.csv_next_field(line, delim, &pos) {
		if k == col {return f.s}
		k += 1
	}
	return len(line)
}

// THE CURRENT CELL. Not ok when there is none: an empty text, or a filter that hides
// every row.
@(optimization_mode = "favor_size")
table_cur :: proc(doc: ^Document) -> (c: Table_Pos, ok: bool) {
	if doc == nil || !doc.table || doc.kind != .Text {return}
	at := min(doc.cursor, doc.anchor)
	cur := &doc.table_cur
	goal := cur.col if cur.at == doc.cursor && cur.at == at else -1
	if doc.pt.length == 0 {return {below = true, col = max(goal, 0)}, true}
	if cur.below && goal >= 0 && !table_filtered(doc) {return {p = doc.pt.length, col = goal, below = true}, true}
	first, has := table_first_data_row(doc)
	if !doc.table_headerless && (!has || at < first) {
		// Names and nothing below them: the first cell is the one that can be typed in.
		if !has && (at == 0 && !cur.head || at > base.pt_line_end_cap(&doc.pt, 0, RENDER_LINE_CAP)) {return {p = doc.pt.length, below = true}, true}
		if at > 0 || cur.head {
			c.head = true
			n: int
			c.col, n = field_of(table_row_shown_line(doc, 0), table_delim_of(doc), at)
			if goal >= n {c.col = goal}
			return c, true
		}
		// Byte 0 and nobody went to the header: a file as it was opened. The first cell.
		if table_indexed(doc) {
			p, pok := table_sort_row_at(doc, 0)
			return {p = p}, pok
		}
		return {p = first}, true
	}
	p := max(row_of(doc, at), first)
	hidden := false
	if table_indexed(doc) {
		pos, pok := table_sort_pos(doc, p)
		q, qok := table_sort_row_at(doc, pos)
		if !pok || !qok {return}
		hidden = q != p // the filter hides it: the next row that shows
		p = q
	}
	c.p = p
	n: int
	c.col, n = field_of(table_row_shown_line(doc, p), table_delim_of(doc), max(0, at - p))
	if hidden {
		c.col = max(goal, 0)
	} else if goal >= n && c.col == n - 1 {
		c.col = goal // a short row, and the user is right of its end
	}
	return c, true
}

// Make (p, col) the current cell. The view is not asked to follow; see table_go.
@(optimization_mode = "favor_size")
table_cur_put :: proc(doc: ^Document, c: Table_Pos) {
	if block_active(doc) {block_clear(doc)}
	c := c
	// The last row can go: one column, no line break at the end, and its value deleted.
	if !c.head && c.p >= doc.pt.length && can_add(doc) {c.below = true}
	if c.below {c.p = doc.pt.length}
	at := doc.pt.length if c.below else c.p + field_start(table_row_shown_line(doc, c.p), table_delim_of(doc), c.col)
	// A row that is a later part of a line over the cap can begin inside a character. The
	// caret goes behind that one, in the same row: the text view types where it is.
	if base.pt_char_floor(&doc.pt, at) != at {at = base.whole_land(&doc.pt, at)}
	doc.cursor, doc.anchor = at, at
	doc.last_edit = .None // the caret moved: a run of typing is over
	doc.goal = {}
	cur := &doc.table_cur
	cur.puts += 1
	cur.at, cur.col, cur.head, cur.below, cur.block, cur.resume = at, c.col, c.head, c.below, false, false
	cur.seen = at
}

// From the header to the first row, same column. An undo puts the caret where the change was:
// that of a Replace all with its first match in the header made the header current, and the
// next Enter sorted the rows (history_walk).
table_off_header :: proc(doc: ^Document) {
	c, ok := table_cur(doc)
	if !ok || !c.head {return}
	if p, any := row_first(doc); any {table_cur_put(doc, {p = p, col = c.col})}
}

// Can a row be added below the last one? Not under a filter: it would be hidden, or show
// in another place, and the keys would go on in a row the user did not choose.
@(private = "file")
can_add :: proc(doc: ^Document) -> bool {return !table_filtered(doc)}

// The rows that the view has more than the file: the empty one, while it is current.
table_extra_rows :: proc(doc: ^Document) -> int {
	return 1 if doc.table_cur.below && doc.table_cur.at == doc.cursor else 0
}

// --- rows ------------------------------------------------------------------------

// `n` rows on from row `p`, in the order of the view, stopping at its ends.
@(optimization_mode = "favor_size")
table_step :: proc(doc: ^Document, p, n: int) -> (q, moved: int) {
	q = p
	if table_indexed(doc) {
		pos, ok := table_sort_pos(doc, p)
		if !ok {return}
		to := clamp(pos + n, 0, max(0, table_sort_rows(doc) - 1))
		if off, rok := table_sort_row_at(doc, to); rok {return off, to - pos}
		return
	}
	first, _ := table_first_data_row(doc)
	for moved < n {
		np, more, _ := table_row_next(doc, q, 0)
		if !more {return}
		q = np
		moved += 1
	}
	for moved > n && q > first {
		s, _ := base.pt_line_start_cap(&doc.pt, q - 1, RENDER_LINE_CAP)
		q = max(s, first)
		moved -= 1
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
row_first :: proc(doc: ^Document) -> (p: int, ok: bool) {
	if table_indexed(doc) {return table_sort_row_at(doc, 0)}
	return table_first_data_row(doc)
}

@(private = "file")
@(optimization_mode = "favor_size")
row_last :: proc(doc: ^Document) -> (p: int, ok: bool) {
	if table_indexed(doc) {return table_sort_row_at(doc, table_sort_rows(doc) - 1)}
	first := table_first_data_row(doc) or_return
	return max(first, row_of(doc, doc.pt.length)), true
}

// Is row `a` above row `b` in the view?
@(private = "file")
@(optimization_mode = "favor_size")
row_above :: proc(doc: ^Document, a, b: int) -> bool {
	if !table_indexed(doc) {return a < b}
	pa, _ := table_sort_pos(doc, a)
	pb, _ := table_sort_pos(doc, b)
	return pa < pb
}

// Scroll no further than it takes to have row `p` on screen. The visible row it is in.
@(optimization_mode = "favor_size")
table_show_row :: proc(doc: ^Document, p, rows: int) -> (slot: int) {
	top, ok := table_row_start(doc, 0)
	if !ok {return -1}
	if rows <= 0 {doc.top = p;return 0}
	if table_indexed(doc) {
		tp, _ := table_sort_pos(doc, top)
		pp, _ := table_sort_pos(doc, p)
		switch {
		case pp < tp:
			doc.top = p
			return 0
		case pp - tp < rows:
			return pp - tp
		}
	} else {
		if p < top {doc.top = p;return 0}
		q := top
		for r in 0 ..< rows {
			if q == p {return r}
			np, more, _ := table_row_next(doc, q, r + 1)
			if !more || np > p {
				if q < p && more {doc.top = p;return 0} // inside a very long line
				break
			}
			q = np
		}
	}
	t, up := table_step(doc, p, -(rows - 1))
	doc.top = t
	return -up
}

// The visible row that `c` is in, or -1. THE producer for the frame, the box of an open
// cell and the press.
@(optimization_mode = "favor_size")
table_slot :: proc(doc: ^Document, c: Table_Pos, rows: int) -> int {
	if c.head {return -1}
	p, more := table_row_start(doc, 0)
	r := 0
	for ; r < rows && more; r += 1 {
		if !c.below && p == c.p {return r}
		p, more, _ = table_row_next(doc, p, r + 1)
	}
	return r if c.below && r < rows else -1
}

// table_show_row for any cell. The visible row it is in, or -1.
@(optimization_mode = "favor_size")
table_show :: proc(doc: ^Document, c: Table_Pos, rows: int) -> int {
	if c.head {return -1}
	if !c.below {return table_show_row(doc, c.p, rows)}
	last, any := row_last(doc)
	if !any {return 0}
	return table_show_row(doc, last, rows - 1) + 1 // with room for one more
}

@(private = "file")
@(optimization_mode = "favor_size")
show_col :: proc(doc: ^Document, col: int, char_w, width: f32) {
	x, w := f32(0), f32(0)
	for cells, c in doc.table_widths {
		w = table_col_w(cells, char_w)
		if c == col {break}
		x += w
	}
	view := table_view_w(doc, width)
	s := table_scroll_x(doc, char_w, width)
	if x + w > s + view {s = x + w - view}
	if x < s {s = x} // the left edge wins in a column wider than the window
	doc.table_hscroll_px = clamp(int(s + 0.999), 0, table_max_scroll_x(doc, char_w, width))
}

// --- the block -------------------------------------------------------------------

Table_Block :: struct {
	p0, p1: int, // the first and the last row, in the order of the view
	c0, c1: int,
	many:   bool, // more than the current cell
}

// The cells that Copy, Cut, Paste and Delete act on: the current one at least.
@(optimization_mode = "favor_size")
table_block :: proc(doc: ^Document) -> (b: Table_Block, ok: bool) {
	c := table_cur(doc) or_return
	if c.head || c.below {return}
	b = {p0 = c.p, p1 = c.p, c0 = c.col, c1 = c.col}
	cur := &doc.table_cur
	if !cur.block || cur.epoch != doc.offset_epoch || cur.at != doc.cursor || doc.anchor != doc.cursor {return b, true}
	b.c0, b.c1 = min(c.col, cur.far_col), max(c.col, cur.far_col)
	if row_above(doc, cur.far_p, c.p) {b.p0 = cur.far_p} else {b.p1 = cur.far_p}
	b.many = b.p0 != b.p1 || b.c0 != b.c1
	return b, true
}

table_block_set :: proc(doc: ^Document, far_p, far_col: int) {
	cur := &doc.table_cur
	cur.block, cur.far_p, cur.far_col, cur.epoch = true, far_p, far_col, doc.offset_epoch
}

@(optimization_mode = "favor_size")
table_block_has :: proc(doc: ^Document, b: Table_Block, p, col: int) -> bool {
	return col >= b.c0 && col <= b.c1 && !row_above(doc, p, b.p0) && !row_above(doc, b.p1, p)
}

// --- moving ---------------------------------------------------------------------

Table_Go :: enum u8 {
	Left,
	Right,
	Up,
	Down,
	Next, // Tab: the next cell, and after the last one the first of the next row
	Prev,
	Row_Start,
	Row_End,
	Page_Up,
	Page_Down,
	Column_Top,
	Column_Bottom,
	First,
	Last,
}

// Where `go` leads from `c`.
@(private = "file")
@(optimization_mode = "favor_size")
go_target :: proc(doc: ^Document, c: Table_Pos, go: Table_Go, rows: int) -> (t: Table_Pos) {
	t = c
	last_col := table_col_count(doc) - 1
	first, has := row_first(doc)
	last := first
	if has {last, _ = row_last(doc)}
	names := !doc.table_headerless && doc.pt.length > 0 // is there a header to go to?
	below := Table_Pos{p = doc.pt.length, below = true}
	can := can_add(doc)
	page := max(rows - 1, 1)
	at_first, at_last := has && !c.head && !c.below && c.p == first, has && !c.head && !c.below && c.p == last
	// One row up from `c`, in column `col`, and one row down.
	up :: proc(doc: ^Document, c: Table_Pos, col, last: int, has, names, at_first: bool) -> Table_Pos {
		switch {
		case c.below && has:
			return {p = last, col = col}
		case (c.below || at_first) && names:
			return {head = true, col = col}
		case c.head || c.below || at_first:
			return c
		}
		q, _ := table_step(doc, c.p, -1)
		return {p = q, col = col}
	}
	down :: proc(doc: ^Document, c, below: Table_Pos, col, first: int, has, can, at_last: bool) -> Table_Pos {
		b := below
		b.col = col
		switch {
		case c.below:
			return c
		case c.head && has:
			return {p = first, col = col}
		case c.head || at_last:
			return b if can else c
		}
		q, _ := table_step(doc, c.p, 1)
		return {p = q, col = col}
	}
	switch go {
	case .Left:
		t.col = max(0, c.col - 1)
	case .Right:
		t.col = min(last_col, c.col + 1)
	case .Row_Start:
		t.col = 0
	case .Row_End:
		t.col = last_col
	case .Next:
		if c.col < last_col {t.col += 1} else {t = down(doc, c, below, 0, first, has, can, at_last)}
	case .Prev:
		if c.col > 0 {t.col -= 1} else if !c.head {t = up(doc, c, last_col, last, has, names, at_first)}
		if t == (Table_Pos{p = c.p, col = last_col, below = c.below}) {t = c} // nothing above
	case .Up:
		t = up(doc, c, c.col, last, has, names, at_first)
	case .Down:
		t = down(doc, c, below, c.col, first, has, can, at_last)
	case .Column_Top:
		if c.head {break}
		t = {p = first, col = c.col} if has && !at_first else up(doc, c, c.col, last, has, names, at_first)
	case .Page_Up:
		if c.head {break}
		if c.below && !has {t = up(doc, c, c.col, last, has, names, at_first);break}
		q, _ := table_step(doc, last if c.below else c.p, -(page - 1 if c.below else page))
		t = {p = q, col = c.col}
	case .Page_Down:
		if c.below {break}
		if !has {t = down(doc, c, below, c.col, first, has, can, at_last);break}
		q, _ := table_step(doc, first if c.head else c.p, page)
		t = {p = q, col = c.col}
	case .Column_Bottom, .Last:
		// The last row of the file; the empty one only when there is no other.
		if go == .Column_Bottom && c.below {break}
		if has {t = {p = last}} else if can {t = below}
		t.col = last_col if go == .Last else c.col
	case .First:
		if has {t = {p = first}} else if can {t = below}
		t.col = 0
	}
	return
}

// Move the current cell and bring it on screen. `extend` (Shift) keeps the other corner
// of the block; a block has no header in it.
@(optimization_mode = "favor_size")
table_go :: proc(doc: ^Document, t: ^plat.Text, go: Table_Go, rows: int, extend := false) {
	c, ok := table_cur(doc)
	if !ok {
		// Every row is hidden. The header is there, and its menu clears the filter.
		if !doc.table_headerless {table_cur_put(doc, {head = true})}
		return
	}
	cur := &doc.table_cur
	if extend && cur.owed {
		// The block goes over rows in their order, so the row takes its place first.
		table_pay(doc)
		if c, ok = table_cur(doc); !ok {return} // the filter can hide it now
	}
	to := go_target(doc, c, go, rows)
	far_p, far_col := c.p, c.col
	extend := extend && !c.head && !c.below
	if extend {
		if to.head || to.below {to = {p = c.p, col = c.col}}
		if b, bok := table_block(doc); bok && b.many {far_p, far_col = cur.far_p, cur.far_col}
	}
	// A page moves the view with the cell, so the cell keeps its place on the screen.
	if (go == .Page_Up || go == .Page_Down) && !c.head && !c.below {
		if s, sok := table_data_start(doc); sok {doc.top = s}
		doc_scroll(doc, t, max(rows - 1, 1) * (1 if go == .Page_Down else -1), rows)
		if s, sok := table_data_start(doc); sok {doc.top = s}
	}
	table_leave_row(doc, c, to)
	table_cur_put(doc, to)
	if extend {table_block_set(doc, far_p, far_col)}
	cur.reveal = true
	table_show(doc, to, rows)
}

// A row whose sorted value was changed goes to its place when the user leaves it: under
// Tab it would slide away from the cells they go on to.
@(private = "file")
table_leave_row :: proc(doc: ^Document, from, to: Table_Pos) {
	cur := &doc.table_cur
	if !cur.owed || (from.p == to.p && !to.head) || from.below {return}
	table_pay(doc)
}

// The row at `p` has another value, and waits in its place while the user is in it.
table_owe :: proc(doc: ^Document, p: int) {doc.table_cur.owed, doc.table_cur.owed_p = table_sorted(doc), p}

table_pay :: proc(doc: ^Document) {
	doc.table_cur.owed = false
	table_resort(doc, doc.table_cur.owed_p)
}

// --- the open cell --------------------------------------------------------------

@(private = "file")
Open_How :: enum u8 {
	Keep, // F2, a double click: what is in it, the caret at the end
	Replace, // typing, Backspace: empty
}

// The user is told once for a row of keys, not once for each.
@(private = "file")
@(optimization_mode = "favor_size")
note_once :: proc(app: ^App, msg: string) {
	if app == nil || msg == "" {return}
	if app_notice_active(app) && app.notice == msg {return}
	app_note(app, msg)
}

@(optimization_mode = "favor_size")
table_head_note :: proc(app: ^App) {
	chord := command_chord(.Toggle_Table)
	note_once(app, fmt.tprintf("The column names cannot be changed in the table. Press %s to edit the text.", chord) if chord != "" else "The column names cannot be changed in the table. Turn off Table view to edit the text.")
}

// How long a key may wait for the check of the rows before its own for records of
// several lines. A click tries again; a key that did nothing is a lost letter.
TABLE_CHECK_WAIT :: 400 * time.Millisecond

// The field of `c`, waiting for the check of the rows before it.
table_field_at_pos :: proc(doc: ^Document, c: Table_Pos) -> (f: Table_Field) {
	if !c.below {return table_field_on(doc, c.p, c.col, TABLE_CHECK_WAIT)}
	f.s, f.e = doc.pt.length, doc.pt.length
	_, _, f.why = new_rows(doc, c.col, {rows = 1, cols = 1, cells = {""}}, 0, table_delim_of(doc))
	return
}

// Open the current cell. False, and the user is told, when it cannot be edited.
@(optimization_mode = "favor_size")
table_open :: proc(app: ^App, doc: ^Document, how: Open_How, rows: int) -> bool {
	if doc.table_editing {return true}
	how := how
	c, ok := table_cur(doc)
	if !ok {return false}
	if c.head {table_head_note(app);return false}
	// The file can have changed since this row was drawn. Then the table is read again and
	// what was typed is dropped, with a notice (edit_may_begin).
	if !edit_may_begin(app, doc) {return false}
	if doc.table_cur.resume {how = .Keep}
	if c.below {c.p = doc.pt.length} // another program can have added rows just now
	f := table_field_at_pos(doc, c)
	if f.why != .None {note_once(app, table_cell_refusal_note(f.why));return false}
	table_edit_begin(doc, c, f.s, f.e, f.val)
	doc.table_edit_row = table_show(doc, c, rows)
	doc.table_edit_pad, doc.table_edit_quote = f.pad, f.quote
	if how == .Replace {
		clear(&doc.table_edit_buf)
		doc.table_edit_caret = 0
	}
	doc.table_cur.typed = how == .Replace
	doc.table_cur.reveal = true
	return true
}

// Enter, Tab, or an arrow in a cell that typing opened: take the value and go on.
@(optimization_mode = "favor_size")
table_accept :: proc(app: ^App, doc: ^Document, go: Table_Go, rows: int) {
	c := Table_Pos{p = doc.table_edit_line, col = doc.table_edit_col, below = doc.table_edit_below}
	to := go_target(doc, c, go, rows) // read before the commit can move the row
	at, len0, last_col := doc.table_edit_s, doc.pt.length, table_col_count(doc) - 1
	filled := false
	if doc.table_edit_new && can_add(doc) && (go == .Down || go == .Next && c.col == last_col) {
		// Written already, and in a sorted table in some other place: the next new value
		// still goes below the last row, and not over the row that is under it there.
		to = {p = len0, col = c.col if go == .Down else 0, below = true}
	}
	switch table_edit_commit(doc, resort = false) {
	case .Open:
		// Not written, and still open. For want of memory notice_tick says it.
		if !doc.no_memory && app != nil {edit_refused_note(app, doc, .Gone)}
		return
	case .Lost:
		return
	case .Same:
	case .Written:
		filled = true
		if !c.below {
			if to.p > at {to.p += doc.pt.length - len0}
			table_owe(doc, c.p)
			break
		}
		// The empty row is a row of the file now, and another empty one is below it.
		c, _ = table_cur(doc)
		if to.below {
			if go == .Down {
				to.p = doc.pt.length
			} else if go == .Next && c.col == last_col {
				to = {p = doc.pt.length, below = true}
			} else {
				to = {p = c.p, col = to.col, head = c.head}
			}
		}
	}
	table_leave_row(doc, c, to)
	table_cur_put(doc, to)
	doc.table_cur.reveal = true
	table_show(doc, to, rows)
	if to == c {
		// Nowhere to go: the next letter must not take the place of what was just typed.
		doc.table_cur.resume = true
		if filled && (go == .Down || go == .Next) && table_filtered(doc) {
			note_once(app, "This is the last row that the filter shows. Clear the filter to add a row.")
		}
	}
}

@(private = "file")
field_state :: proc(doc: ^Document) -> Field_State {
	return {caret = doc.table_edit_caret, anchor = doc.table_edit_caret + doc.table_edit_sel, known = len(doc.table_edit_buf), typed = doc.table_edit_typed}
}

@(private = "file")
field_store :: proc(doc: ^Document, st: Field_State) {
	doc.table_edit_caret, doc.table_edit_sel, doc.table_edit_typed = st.caret, st.anchor - st.caret, st.typed
}

table_edit_insert :: proc(doc: ^Document, s: string) {
	st := field_state(doc)
	field_insert(&st, &doc.table_edit_buf, s)
	field_store(doc, st)
}

table_edit_rune :: proc(doc: ^Document, rn: rune) {
	if rn < 32 {return}
	bytes, n := utf8.encode_rune(rn)
	table_edit_insert(doc, string(bytes[:n]))
}

@(optimization_mode = "favor_size")
table_edit_backspace :: proc(doc: ^Document) {
	st := field_state(doc)
	field_backspace(&st, &doc.table_edit_buf)
	field_store(doc, st)
}

table_edit_delete :: proc(doc: ^Document) {
	st := field_state(doc)
	field_delete(&st, &doc.table_edit_buf)
	field_store(doc, st)
}

@(optimization_mode = "favor_size")
table_edit_caret_go :: proc(doc: ^Document, mv: Field_Move, extend := false) {
	st := field_state(doc)
	field_move(&st, doc.table_edit_buf[:], mv, extend)
	field_store(doc, st)
}

// Does the keyboard belong to the table: is nothing on top of it that takes the keys?
@(private = "file")
table_has_keys :: proc(app: ^App, doc: ^Document) -> bool {
	if doc == nil || !doc.table || doc.kind != .Text || menu_is_active(app) || app.palette.active || app.footer.focus || app.history.open {return false}
	return !focus_chrome(app, doc) && (!doc.find.active || find_text_has_keys(doc))
}

// The keys of a cell that is open (key_route). True when it took the key.
table_field_key :: proc(app: ^App, doc: ^Document, ev: plat.Key_Event, rows: int) -> bool {
	if !doc.table_editing || ev.ctrl || ev.alt || !table_has_keys(app, doc) {return false}
	doc.table_cur.reveal = true // the wheel can have taken the cell off the screen
	typed := doc.table_cur.typed && !ev.shift
	#partial switch ev.key {
	case .Backspace:
		table_edit_backspace(doc)
	case .Delete:
		table_edit_delete(doc)
	case .Left:
		if typed {table_accept(app, doc, .Left, rows)} else {table_edit_caret_go(doc, .Left, ev.shift)}
	case .Right:
		if typed {table_accept(app, doc, .Right, rows)} else {table_edit_caret_go(doc, .Right, ev.shift)}
	case .Home:
		table_edit_caret_go(doc, .Home, ev.shift)
	case .End:
		table_edit_caret_go(doc, .End, ev.shift)
	case .F2: // from typing to working on the text
		doc.table_cur.typed = !doc.table_cur.typed
	case .Escape:
		table_edit_cancel(doc)
	case .Enter:
		table_accept(app, doc, .Up if ev.shift else .Down, rows)
	case .Tab:
		table_accept(app, doc, .Prev if ev.shift else .Next, rows)
	case .Up:
		table_accept(app, doc, .Up, rows)
	case .Down:
		table_accept(app, doc, .Down, rows)
	case .Page_Up:
		table_accept(app, doc, .Page_Up, rows)
	case .Page_Down:
		table_accept(app, doc, .Page_Down, rows)
	case:
		return false
	}
	return true
}

// A command that works on the text of an open cell, ahead of everything that would run it
// on the document: a chord, a menu row, the palette. True when it was taken.
table_field_cmd :: proc(app: ^App, doc: ^Document, w: ^plat.Window, cmd: Command_Id) -> bool {
	if doc == nil || !doc.table || !doc.table_editing {return false}
	#partial switch cmd {
	// A search takes the user to other cells: it ends the edit as Enter does.
	case .Find_Open, .Replace_Open, .Filter_Open, .Find_Confirm, .Find_Step_Next, .Find_Step_Prev, .Find_Toggle_Filter:
		table_edit_commit(doc)
		doc.table_cur.resume = false
		return false
	}
	st := field_state(doc)
	buf := &doc.table_edit_buf
	lo, hi := field_sel(st)
	hwnd := w.hwnd if w != nil else nil
	#partial switch cmd {
	case .Word_Left:
		field_move(&st, buf[:], .Home, false)
	case .Word_Right:
		field_move(&st, buf[:], .End, false)
	case .Doc_Start:
		field_move(&st, buf[:], .Home, false)
	case .Doc_End:
		field_move(&st, buf[:], .End, false)
	case .Delete_Word_Back, .Delete_Word_Fwd:
		if lo == hi {st.anchor = 0 if cmd == .Delete_Word_Back else len(buf)}
		field_insert(&st, buf, "")
	case .Select_All:
		field_select_all(&st, buf[:])
	case .Undo: // back to the value it had
		clear(buf)
		append(buf, ..doc.table_edit_orig[:])
		st = {caret = len(buf), anchor = len(buf), known = len(buf)}
	case .Redo:
	case .Copy, .Cut:
		// With nothing selected, the whole text of the cell.
		if lo == hi {lo, hi = 0, len(buf)}
		if lo == hi {return true}
		ok, nuls, why, stray := plat.clipboard_set_text_nuls(hwnd, string(buf[lo:hi]))
		if !ok {app_error(app, clip_fail_text(why, cmd == .Cut));return true}
		clip_inexact_note(app, nuls, stray, cmd == .Cut)
		if cmd == .Cut {
			st.anchor, st.caret = lo, hi
			field_insert(&st, buf, "")
		}
	case .Paste:
		clip := plat.clipboard_read(hwnd, context.temp_allocator)
		if clip.why == .No_Memory {doc.no_memory = true}
		if clip.text == "" {return true}
		s, breaks := table_one_line(strings.trim_right(clip.text, "\r\n"))
		field_insert(&st, buf, s)
		if breaks {app_note(app, TABLE_BREAKS_NOTE)} else if clip.replaced > 0 {app_note(app, paste_replaced_text(clip.replaced))}
	case:
		return false
	}
	field_store(doc, st)
	return true
}

// --- the keys of the table ------------------------------------------------------

// Commands that write text and have a meaning of their own in the table: the read-only
// guard of command_dispatch and the menus let them through to table_cmd.
table_takes :: proc(doc: ^Document, cmd: Command_Id) -> bool {
	if doc == nil || !doc.table || doc.kind != .Text {return false}
	#partial switch cmd {
	case .Backspace, .Delete_Fwd, .Insert_Newline, .Insert_Tab, .Cut, .Paste:
		return true
	}
	return false
}

// The keys that no editor command stands for, from the queue (input.odin). `cmd` is what
// the key is bound to in the text.
table_key :: proc(app: ^App, doc: ^Document, t: ^plat.Text, cmd: Command_Id, ev: plat.Key_Event, rows: int) -> bool {
	if doc.table_editing || !table_has_keys(app, doc) || ev.alt {return false}
	#partial switch ev.key {
	case .F2: // bookmarks are not drawn here
		if ev.ctrl || ev.shift {return false}
		table_open(app, doc, .Keep, rows)
	case .Up, .Down:
		if !ev.ctrl || cmd != .None {return false}
		table_go(doc, t, .Column_Top if ev.key == .Up else .Column_Bottom, rows, ev.shift)
	case:
		return false
	}
	return true
}

// A character typed in the table (input.odin): into the open cell, or in place of the
// current one.
table_char :: proc(app: ^App, doc: ^Document, r: rune, rows: int) {
	if r < 32 {return}
	app.kbd_tab_focus = false // the keyboard is in the table, not in the tab row
	if !doc.table_editing && !table_open(app, doc, .Replace, rows) {
		typed_held_rune(app, doc, r)
		return
	}
	doc.table_cur.reveal = true
	table_edit_rune(doc, r)
}

// What a command does in the table, from a key, a menu or the palette (view_key). True
// when it was taken: the hidden caret of the text is never moved by the editor's own way.
table_cmd :: proc(app: ^App, doc: ^Document, t: ^plat.Text, w: ^plat.Window, cmd: Command_Id, ev: plat.Key_Event, rows: int) -> bool {
	go: Table_Go
	if doc.table_editing {
		// By name, from the palette or a menu, with a cell open: its keys (table_field_key).
		#partial switch cmd {
		case .Backspace:
			table_edit_backspace(doc)
			return true
		case .Delete_Fwd:
			table_edit_delete(doc)
			return true
		}
	}
	#partial switch cmd {
	case .Cursor_Left:
		go = .Left
	case .Cursor_Right:
		go = .Right
	case .Cursor_Up:
		go = .Up
	case .Cursor_Down:
		go = .Down
	case .Cursor_Home, .Word_Left:
		go = .Row_Start
	case .Cursor_End, .Word_Right:
		go = .Row_End
	case .Page_Up:
		go = .Page_Up
	case .Page_Down:
		go = .Page_Down
	case .Doc_Start:
		go = .First
	case .Doc_End:
		go = .Last
	case .Insert_Tab:
		go = .Prev if ev.shift else .Next
	case .Insert_Newline:
		c, ok := table_cur(doc)
		if ok && c.head {
			// What a click and a Ctrl+click on the name do.
			if ev.shift {table_sort_toggle(doc, c.col)} else {table_sort_cycle(doc, c.col)}
			doc.table_cur.reveal = true
			return true
		}
		go = .Up if ev.shift else .Down
	case .Backspace: // as in Excel: empty, and open for typing
		goes_on := doc.table_cur.resume
		if table_open(app, doc, .Replace, rows) && goes_on {table_edit_backspace(doc)}
		return true
	case .Delete_Fwd:
		table_delete(app, doc)
		return true
	case .Copy, .Cut:
		table_copy(app, doc, w, cmd == .Cut)
		return true
	case .Paste:
		table_paste(app, doc, w)
		return true
	case .Select_All:
		p0, ok0 := row_first(doc)
		p1, ok1 := row_last(doc)
		if ok0 && ok1 {
			table_cur_put(doc, {p = p0}) // the view stays where it is
			table_block_set(doc, p1, table_col_count(doc) - 1)
		}
		return true
	case .Clear_Selection:
		doc.table_cur.block = false
		return true
	// They work on columns of the text and on a caret that is not drawn.
	case .Block_Extend_Left, .Block_Extend_Right, .Block_Extend_Up, .Block_Extend_Down, .Block_Extend_Page_Up, .Block_Extend_Page_Down,
	     .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		return true
	case:
		return false
	}
	if doc.table_editing {
		table_accept(app, doc, go, rows)
	} else {
		table_go(doc, t, go, rows, ev.shift && cmd != .Insert_Tab && cmd != .Insert_Newline)
	}
	return true
}

// --- the mouse ------------------------------------------------------------------

// A press on the cells: the first one makes the cell current, a double click opens it,
// with Shift the block reaches to it. In the open cell a press puts the caret there. The
// press is left for the read-only swallow after this (main.odin).
table_press :: proc(app: ^App, doc: ^Document, t: ^plat.Text, w: ^plat.Window, px, char_w: f32, rows: int) {
	if doc == nil || !doc.table || doc.kind != .Text || !w.mouse_pressed || plat.key_ctrl_down() {return}
	mx, my, W, H := f32(w.mouse_x), f32(w.mouse_y), f32(w.width), f32(w.height)
	if my < CONTENT_TOP + TOP_INSET || my >= H - doc_bottom_bar_h(doc) {return}
	if doc.table_editing {
		if b := table_edit_box(doc, t, px, char_w, W, rows); b.ok && mx >= b.x && mx < b.x + b.w && my >= b.y && my < b.y + b.h {
			cell := int(max(0, mx - b.tx) / char_w + 0.5)
			at := b.off + plat.text_bytes_for_cells(t, doc.table_edit_buf[b.off:], cell, 0, .Doc)
			doc.table_edit_sel = doc.table_edit_caret + doc.table_edit_sel - at if w.mouse_shift else 0
			doc.table_edit_caret = at
			doc.table_cur.typed = false
			return
		}
	}
	// Which cell, before a commit clears the widths and can move the row away.
	r, col, under := table_cell_under(doc, mx, my, px, char_w, rows, W)
	p, is_row := table_row_start(doc, r)
	if doc.table_editing {
		at, len0 := doc.table_edit_s, doc.pt.length
		if s := table_edit_commit(doc); s == .Open || s == .Lost {return}
		if p > at {p += doc.pt.length - len0}
	}
	cur := &doc.table_cur
	c, ok := table_cur(doc)
	if under && !is_row && ok && c.below && r == table_slot(doc, c, rows) {
		table_cur_put(doc, {p = c.p, col = col, below = true})
		if w.mouse_count == 2 {table_open(app, doc, .Keep, rows)}
		return
	}
	if !under || !is_row {return} // below the last row
	if w.mouse_shift && ok && !c.head && !c.below {
		if cur.owed {table_pay(doc)} // the block goes over rows in their order
		far_p, far_col := c.p, c.col
		if b, bok := table_block(doc); bok && b.many {far_p, far_col = cur.far_p, cur.far_col}
		table_cur_put(doc, {p = p, col = col})
		table_block_set(doc, far_p, far_col)
		return
	}
	table_leave_row(doc, c, {p = p})
	table_cur_put(doc, {p = p, col = col})
	if w.mouse_count == 2 {table_open(app, doc, .Keep, rows)}
}

// A right press on cell (p, col): it becomes the current one, unless it is in the block.
@(optimization_mode = "favor_size")
table_press_menu :: proc(doc: ^Document, p, col: int) {
	if b, ok := table_block(doc); ok && b.many && table_block_has(doc, b, p, col) {return}
	table_cur_put(doc, {p = p, col = col})
}

// The menu key and Shift+F10 (context_menu_key): the menu of the current cell, or of the
// column when the header has the keyboard, right below it.
table_menu_key :: proc(app: ^App, doc: ^Document, rc: ^Render_Ctx, W: f32) {
	rows := table_visible_rows(doc, f32(rc.window.height), rc.px)
	// The columns before the commit, which clears the widths.
	cols := table_cols_layout(doc, rc.char_w, W)
	if doc.table_editing {
		if s := table_edit_commit(doc); s == .Open || s == .Lost {return}
	}
	c, ok := table_cur(doc)
	if !ok || c.below {return}
	// A key after a scroll with the wheel: the cell comes on screen first.
	slot := table_show_row(doc, c.p, rows) if !c.head else 0
	x := table_gutter_w(doc)
	seen := false
	for k in cols {if k.c == c.col {x, seen = max(x, k.x), true}}
	if !seen && len(doc.table_widths) > 0 {
		show_col(doc, c.col, rc.char_w, W)
		for k in table_cols_layout(doc, rc.char_w, W) {if k.c == c.col {x = max(x, k.x)}}
	}
	if c.head {
		menu_open_target(app, table_header_menu_items, x, table_rows_top(rc.px), menu_header_target(app, c.col), true)
		return
	}
	tg, tok := menu_cell_target(doc, slot, c.col)
	if !tok {return}
	menu_open_target(app, table_cell_ctx_items, x, table_row_rect_y(rc.px, slot) + table_row_h(rc.px), tg, true)
}

// --- the frame -------------------------------------------------------------------

// The table's part of the update phase, once per frame, after everything that can have
// moved the view or the caret and before the draw: the scroll on a row the table has, the
// current cell on screen when a key moved it, and an open cell on its row (table_edit_hold).
table_frame :: proc(app: ^App, doc: ^Document, t: ^plat.Text, px, char_w, width: f32, rows: int) {
	table_lost_tick(app)
	if doc == nil {return}
	cur := &doc.table_cur
	if !doc.table || doc.kind != .Text {
		cur.shown = false
		return
	}
	menu_filter_refresh(app)
	table_settle(doc)
	menu_filter_refresh(app)
	table_num_settle(doc, char_w)
	moved := cur.shown && doc.cursor != cur.seen
	// Something else took the user to another place, a search that ended late: the open cell
	// is done, and the place is theirs.
	if moved && doc.table_editing {
		lo, hi, s, n := doc.anchor, doc.cursor, doc.table_edit_s, doc.pt.length
		if r := table_edit_commit(doc); r == .Same || r == .Written {
			d := doc.pt.length - n
			doc.anchor, doc.cursor = lo + (d if lo > s else 0), hi + (d if hi > s else 0)
			cur.resume = false
		}
	}
	if c, ok := table_cur(doc); ok && c.below && doc.cursor != doc.pt.length {
		// Another program added rows: the empty one is still the last.
		keep := cur.resume
		table_cur_put(doc, c)
		cur.resume = keep
	}
	// The user left the row by another way than the keys and the press: a search, an undo.
	if cur.owed && !doc.table_editing {
		if c, ok := table_cur(doc); !ok || c.head || c.below || c.p != cur.owed_p {table_pay(doc)}
	}
	top, by_itself := doc.top, !cur.reveal && !moved
	table_sort_snap(doc, rows)
	// A message came up under the rows, or the window got lower: a cell that was in sight
	// stays so. Not for messages that are shown for a moment on request, as in the text
	// (tab_note_clear_caret).
	if cur.shown && rows < cur.rows && !app.note_more {
		if c, ok := table_cur(doc); ok && !c.head && table_slot(doc, c, cur.rows) >= rows {cur.reveal = true}
	}
	if !app.note_more {cur.rows = rows}
	if cur.reveal || moved {
		if c, ok := table_cur(doc); ok {
			table_show(doc, c, rows)
			if len(doc.table_widths) == 0 {table_compute_widths(doc, t, char_w, px)}
			show_col(doc, c.col, char_w, width)
		}
	}
	cur.reveal, cur.seen, cur.shown = false, doc.cursor, true
	table_edit_hold(doc, rows)
	if by_itself && doc.top != top {table_run_scrolled(doc, top)}
	cell_out_make(doc) // for the crash journal
}

// Table view is about to be turned on or off (.Toggle_Table): is the place the user is at
// on the screen? Then it is afterwards too. A place they scrolled away from stays away.
@(optimization_mode = "favor_size")
table_cur_on_screen :: proc(doc: ^Document, rows: int) -> bool {
	c, ok := table_cur(doc)
	if !ok {return false}
	if c.head {return true}
	top := doc.top
	defer doc.top = top
	before, _ := table_row_start(doc, 0)
	table_show(doc, c, rows)
	after, _ := table_row_start(doc, 0)
	return before == after
}

// The same in the text, by whole lines: near enough for this question.
@(optimization_mode = "favor_size")
text_caret_on_screen :: proc(doc: ^Document, rows: int) -> bool {
	p := doc.top
	for _ in 0 ..< rows {
		e := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		if doc.cursor >= p && doc.cursor <= e {return true}
		if e >= doc.pt.length {break}
		p = e + 1 if table_byte_at(doc, e) == '\n' else e
	}
	return false
}

// --- what is drawn ---------------------------------------------------------------

// The box of the open cell: as many columns wide as its text needs, up to the window's
// edge, over the cells to its right. A text that is longer still shows the part with the caret.
Table_Edit_Box :: struct {
	x, y, w, h: f32,
	tx, base_y: f32, // where the text begins
	off, end:   int, // the part of table_edit_buf that shows
	ok:         bool,
}

@(optimization_mode = "favor_size")
table_edit_box :: proc(doc: ^Document, t: ^plat.Text, px, char_w, width: f32, rows: int) -> (b: Table_Edit_Box) {
	if !doc.table_editing || char_w <= 0 {return}
	// Asked now and not remembered: the view scrolls under an open cell.
	slot := table_slot(doc, {p = doc.table_edit_line, below = doc.table_edit_below}, rows)
	if slot < 0 {return}
	right := table_right(width)
	cols := table_cols_layout(doc, char_w, width)
	for col, k in cols {
		if col.c != doc.table_edit_col {continue}
		buf := doc.table_edit_buf[:]
		cells := plat.text_cells(t, buf, 0, .Doc)
		b.x = max(col.x, table_gutter_w(doc))
		b.y, b.h = table_row_rect_y(px, slot), table_row_h(px)
		b.base_y = table_row_baseline_y(px, slot)
		// Whole columns: a box that ends inside a cell leaves a piece of its text beside it.
		need := b.x + f32(cells) * char_w + TABLE_CELL_PAD_X * 2
		end := col.x + col.w
		for next in cols[k + 1:] {
			if end >= need {break}
			end = next.x + next.w
		}
		b.w = min(max(end, need), right) - b.x
		b.tx = b.x + TABLE_CELL_PAD_X
		fit := max(1, int((b.w - TABLE_CELL_PAD_X * 2) / char_w))
		if caret := plat.text_cells(t, buf[:doc.table_edit_caret], 0, .Doc); caret > fit { // at the end of the text it stands in the padding
			b.off = plat.text_bytes_for_cells(t, buf, caret - fit, 0, .Doc)
			// The box begins inside a wide character: after it, so that the caret shows.
			if plat.text_cells(t, buf[b.off:doc.table_edit_caret], 0, .Doc) > fit {b.off = base.whole_next(buf, b.off)}
		}
		b.end = b.off + plat.text_bytes_for_cells(t, buf[b.off:], fit, 0, .Doc)
		b.ok = b.w > 0
		return
	}
	return
}

// The frame around the current cell, clipped to what shows of it; not ok when none does.
table_cur_rect :: proc(doc: ^Document, px, char_w, width: f32, rows: int) -> (r: Table_Rect, ok: bool) {
	c := table_cur(doc) or_return
	r.y, r.h = table_grid_top(), table_header_h(px)
	if !c.head {
		slot := table_slot(doc, c, rows)
		if slot < 0 {return}
		r.y, r.h = table_row_rect_y(px, slot), table_row_h(px)
	}
	for col in table_cols_layout(doc, char_w, width) {
		if col.c != c.col {continue}
		r.x = max(col.x, table_gutter_w(doc))
		r.w = min(col.x + col.w, table_right(width)) - r.x
		return r, r.w > 0
	}
	return
}

table_frame_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, r: Table_Rect) {
	th := max(hairline(), sx(2))
	col := g_theme[.Focus_Ring]
	plat.quads_draw(gfx, qp, []plat.Quad {
		{pos = {r.x, r.y}, size = {r.w, th}, color = col},
		{pos = {r.x, r.y + r.h - th}, size = {r.w, th}, color = col},
		{pos = {r.x, r.y + th}, size = {th, r.h - 2 * th}, color = col},
		{pos = {r.x + r.w - th, r.y + th}, size = {th, r.h - 2 * th}, color = col},
	})
}
