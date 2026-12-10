// Layer: program -- FIELD WRAP: a log line's visual rows break at its field
// boundaries, with a hanging indent (docs/superpowers/specs/
// 2026-12-10-field-wrap-design.md, HANDOFF §6dy).
//
// THE ROW MODEL. There is no second wrap producer. wrap_row_end (doc.odin) is
// still the one place a row ends; under field wrap it also ends one at the next
// field break of its logical line (field_next_break), and returns it as a
// mid-line break exactly like a word-wrap point. So the draw, the hit-test, the
// caret, the selection rects, the find rects, the link hits, the gutter (a
// continuation row is never numbered), the scroll range, the filter view and its
// context rows all follow with no edit -- they already ask wrap_row_end.
//
// The hang moves into ONE producer, row_hang_cells, which both wrap_row_end's
// budget and row_indent_cells (draw, caret, click, selection, find, links) call.
// That is §6cc's seam: a row broken at one width and painted at another is the
// drawn-vs-clicked bug §6j counts sixteen of.
//
// THE SHAPE A TRAP (spec §1.2). eff_wrap_at may hand wrap_row_end a FAKE line
// start 8 KiB back from a deep row of a long line. A split of that fake line
// would be confident and wrong, so field_line_split first checks the one-byte
// predicate "the byte before ls is a newline"; failing it is no split, cached.
package main

import base "src:base"
import plat "src:platform"

FIELD_INDENT :: 4 // cells; a definition may say 2..8 ([fields] indent)
FIELD_CACHE_N :: 64 // direct-mapped by line start
// A line longer than this gets plain word wrap. Equal to WRAP_START_CAP so that
// for every line within it, every row's capped line start is exact: visible_next
// (with the real line start) and eff_* (with eff_wrap_at's) ask about the same
// line and get the same answer.
FIELD_LINE_CAP :: WRAP_START_CAP
#assert(FIELD_LINE_CAP <= RENDER_LINE_CAP)

Field_Cache_Entry :: struct {
	ls:    int, // key
	rev:   u64, // doc.revision when filled
	gen:   u64, // the field source's gen when filled
	valid: bool, // a zeroed slot is not a hit for ls 0 at revision 0
	ok:    bool,
	split: base.Field_Split, // offsets relative to ls
}

// How many splits were computed (cache misses that read the line): the perf test
// proves the cost tracks the viewport, like hl_bytes_examined.
field_split_fills: int

// The one-byte predicate: is `ls` a real logical line start?
@(private = "file")
field_is_line_start :: proc(doc: ^Document, ls: int) -> bool {
	if ls == 0 {return true}
	one: [1]u8
	if base.pt_read(&doc.pt, ls - 1, one[:]) != 1 {return false}
	return one[0] == '\n'
}

// The cached split of the logical line at `ls`, or ok=false: no field wrap, no
// source, not a real line start, longer than FIELD_LINE_CAP, a pattern miss, or
// the budget ran out. Main thread only (it needs nothing from a worker, and the
// cache is unsynchronised).
field_line_split :: proc(doc: ^Document, ls: int) -> (s: ^base.Field_Split, ok: bool) {
	if doc == nil || !doc.field_wrap || doc.kind != .Text {return nil, false}
	if ls < 0 || ls >= doc.pt.length {return nil, false}
	gen := field_source_gen(doc)
	slot := &doc.field_cache[(ls >> 4) % FIELD_CACHE_N]
	if slot.valid && slot.ls == ls && slot.rev == doc.revision && slot.gen == gen {
		return &slot.split, slot.ok
	}
	slot^ = {ls = ls, rev = doc.revision, gen = gen, valid = true}
	// Shape A: a fake start (eff_wrap_at's cap) answers no, for one byte read.
	if !field_is_line_start(doc, ls) {return &slot.split, false}
	buf: [FIELD_LINE_CAP + 1]u8
	got := base.pt_read(&doc.pt, ls, buf[:min(len(buf), doc.pt.length - ls)])
	field_split_fills += 1
	end := -1
	for i in 0 ..< got {
		if buf[i] == '\n' {end = i;break}
	}
	if end < 0 {
		// No newline in the window: the line runs to EOF within it, or it is too
		// long to split (plain word wrap, as today).
		if ls + got < doc.pt.length {return &slot.split, false}
		end = got
	}
	sp, sok := field_split_line(doc, buf[:end])
	slot.split = sp
	slot.ok = sok
	return &slot.split, sok
}

// The first field break strictly after `p` on the line starting at `line_start`,
// or -1.
field_next_break :: proc(doc: ^Document, line_start, p: int) -> int {
	if line_start < 0 {return -1}
	s, ok := field_line_split(doc, line_start)
	if !ok {return -1}
	for k in 0 ..< int(s.nb) {
		if b := line_start + int(s.breaks[k]); b > p {return b}
	}
	return -1
}

// THE hang for the row starting at `row_start` of the logical line at
// `line_start`. 0 on a first row. Under field wrap with a split for this line:
// the field indent on a row that starts at a field break, and the field indent +
// WRAP_INDENT_EXTRA on a continuation inside a field (§8's rule, D8). Otherwise
// wrap_indent_cells (today's rule). Clamped to cols / WRAP_INDENT_MAX_FRAC in
// both cases.
row_hang_cells :: proc(doc: ^Document, t: ^plat.Text, line_start, row_start, cols: int) -> int {
	if row_start <= line_start {return 0}
	if s, ok := field_line_split(doc, line_start); ok {
		ind := int(s.indent) if s.indent > 0 else FIELD_INDENT
		rel := i32(row_start - line_start)
		at_break := false
		for k in 0 ..< int(s.nb) {
			if s.breaks[k] == rel {at_break = true;break}
		}
		h := ind if at_break else ind + WRAP_INDENT_EXTRA
		return min(h, max(0, cols / WRAP_INDENT_MAX_FRAC))
	}
	return wrap_indent_cells(doc, t, line_start, cols)
}

// The split of one line's bytes (no newline). F1: the fixed angle-comma splitter.
@(private = "file")
field_split_line :: proc(doc: ^Document, line: []u8) -> (base.Field_Split, bool) {
	return base.fields_angle_split(line)
}

// The cache key's source generation. F1 has one fixed source.
field_source_gen :: proc(doc: ^Document) -> u64 {
	return 0
}
