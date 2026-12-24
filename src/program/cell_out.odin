// Layer: program -- the text of a table cell that is still open, for the autosave and the
// crash journal.
//
// Until the cell is done, what is typed in it is in the field only, and the tab of a clean
// file does not even count as unsaved. The autosave must not write it into the text: it can
// come in the middle of a word, and it would make an undo step of it. So the backup and the
// journal get the text AS IF the cell had been taken: the document's own bytes, with one
// range replaced (Cell_Out). The document is not touched.
//
// Made once per frame when the cell changed (table_frame), because the crash filter can
// make nothing: no memory and no read. For a small text only (CELL_OUT_TEXT_MAX). A longer
// one is written by a worker, from a view of the document.
package main

import "base:intrinsics"

CELL_OUT_TEXT_MAX :: BACKUP_BESIDE_MIN
CELL_OUT_MAX :: 1 << 20

Cell_Out :: struct {
	whole:     bool, // atomic: `text` is complete
	short:     bool, // there was no memory for it
	id:        u64, // of the typed text and its place; never 0
	rev:       u64, // the text it fits
	s, e, col: int, // the cell it was made for
	at, n:     int, // these bytes of the text become `text`
	text:      [dynamic]u8, // heap
}

// What the open cell of `d` would write, or nil. For the crash filter too.
cell_out :: proc "contextless" (d: ^Document) -> ^Cell_Out {
	o := &d.cell_out
	if !d.table_editing || !intrinsics.atomic_load(&o.whole) || o.rev != d.revision {return nil}
	if o.s != d.table_edit_s || o.e != d.table_edit_e || o.col != d.table_edit_col || o.at + o.n > d.pt.length {return nil}
	return o
}

// NEVER BETWEEN edit_mem_begin AND edit_mem_refused of a caller: it begins a watch of its own,
// and the caller's refusals are forgotten.
cell_out_make :: proc(d: ^Document) {
	o := &d.cell_out
	o.short = false
	typed := string(d.table_edit_buf[:])
	if !d.table_editing || d.pt.length >= CELL_OUT_TEXT_MAX || len(typed) > CELL_OUT_MAX || !doc_text_here(d) || typed == string(d.table_edit_orig[:]) {
		intrinsics.atomic_store(&o.whole, false)
		return
	}
	id := max(fnv1a(fnv1a(FNV_OFFSET, transmute([]u8)typed), ([^]u8)(&d.table_edit_s)[:size_of(int)]), 1)
	if o.id == id && cell_out(d) != nil {return}
	intrinsics.atomic_store(&o.whole, false)
	_, temp := edit_mem_begin()
	defer if edit_mem_refused() {o.short = true}
	at, n := d.table_edit_s, d.table_edit_e - d.table_edit_s
	new: string
	if d.table_edit_below {
		context.temp_allocator = temp
		text, _, why := new_rows(d, d.table_edit_col, {rows = 1, cols = 1, cells = {typed}}, 0, table_delim_of(d))
		if why != .None {return}
		at, n, new = d.pt.length, 0, text
	} else {
		if !table_edit_line_intact(d) {return}
		new = table_edit_ser(d, table_delim_of(d), temp)
	}
	clear(&o.text)
	append(&o.text, new)
	if edit_mem_refused() || len(o.text) != len(new) {
		o.short = true
		return
	}
	o.id, o.rev, o.at, o.n = id, d.revision, at, n
	o.s, o.e, o.col = d.table_edit_s, d.table_edit_e, d.table_edit_col
	intrinsics.atomic_store(&o.whole, true)
}

// `text`, all of the document, with the cell in it. Nil without memory.
cell_out_put :: proc(o: ^Cell_Out, text: []u8, allocator := context.temp_allocator) -> []u8 {
	out := make([]u8, len(text) - o.n + len(o.text), allocator)
	if len(out) != len(text) - o.n + len(o.text) {return nil}
	copy(out, text[:o.at])
	copy(out[o.at:], o.text[:])
	copy(out[o.at + len(o.text):], text[o.at + o.n:])
	return out
}
