// Layer: program -- highlight other uses of the selected word, and Ctrl+D "select
// next occurrence" (the project notes, competitors-2026-12 gap 2).
//
// THE HIGHLIGHT is viewport-first: it reads only the rows on screen, through the
// same visible_begin/visible_next walk the draw uses, under a per-frame byte
// budget, and its rectangles come from range_rects -- the ONE producer that also
// draws find matches. So word wrap, field wrap, horizontal scroll and the filter
// view agree with the find highlight by construction (wordhitest holds the two
// against each other at wrap boundaries).
//
// It lights only when the SELECTION is a single-line word of at most
// WORD_HI_MAX bytes (Sublime and VS Code's selection highlight; a bare caret
// lights nothing), and matches are whole-word and case-sensitive.
//
// SELECT NEXT (Ctrl+D): with no selection it selects the word at the caret; with one it
// ADDS a caret with the next occurrence of the selected text (carets.odin), going back to
// the top at the end with a notice. (Until 2026-12-24 it moved the one selection there.)
package main

import fmt "src:say"
import base "src:base"
import plat "src:platform"

// The longest selection that lights other uses. Longer than any identifier; a
// selection past it is prose or a block, and lighting copies of it is noise.
WORD_HI_MAX :: 200
// How far either side of the caret Ctrl+D (and a bare-caret case change) looks
// for the edges of a word. A "word" longer than this is not one.
WORD_SCAN_CAP :: 4096
// The longest selection Ctrl+D searches for.
SELECT_NEXT_MAX :: 4096
// The most bytes one Ctrl+D scans before giving up with a notice. A search the
// worker has not run is a synchronous scan on the input thread; 64 MB of
// memcmp-free byte compare is tens of milliseconds, and past it Find (Ctrl+F),
// which searches on a worker, is the right tool.
SELECT_NEXT_SCAN_MAX :: 64 * 1024 * 1024

// --- the shared rectangle producer -------------------------------------------

// Byte ranges, ascending by start: two arrays, or (`find`) the shown matches.
Ranges :: struct {
	starts, lens: []int,
	find:         bool,
}

@(private = "file")
range_at :: #force_inline proc(doc: ^Document, r: Ranges, i: int) -> (at, n: int, ok: bool) {
	if r.find {return find_match(doc, i)}
	if i >= len(r.starts) {return}
	return r.starts[i], r.lens[i], true
}

// The first range that ends after `off`. They ascend and do not go over each other's end,
// so their ends ascend too.
range_from :: proc(doc: ^Document, r: Ranges, off: int) -> int {
	if r.find {
		i := find_first_from(doc, off)
		for i > 0 {
			at, n, ok := find_match(doc, i - 1)
			if !ok || at + n <= off {break}
			i -= 1
		}
		return i
	}
	lo, hi := 0, len(r.starts)
	for lo < hi {
		mid := (lo + hi) / 2
		if r.starts[mid] + r.lens[mid] <= off {lo = mid + 1} else {hi = mid}
	}
	return lo
}

// Room for `per` marks on each row of the window, for a producer that makes at most that many.
row_quads :: proc(rows: int, per := 1) -> []plat.Quad {
	return make([]plat.Quad, max(rows, 0) * per, context.temp_allocator)
}

// plat.quads_draw drops what is over plat.MAX_QUADS: a page of marks goes out in parts.
quads_draw_all :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, quads: []plat.Quad) {
	for i := 0; i < len(quads); i += plat.MAX_QUADS {
		plat.quads_draw(gfx, qp, quads[i:min(i + plat.MAX_QUADS, len(quads))])
	}
}

// Rectangles for every range in `src` that
// falls on a visible row, clipped per visual row: a range that wraps gets a rect
// on every row it touches. The find matches and the highlighted word both draw through
// this, so a find match and a word highlight over the same bytes are the same
// pixels -- the seam wordhitest checks.
//
// ALL of them, however many: a fixed count here left the lower rows of a dense page
// unmarked, as if nothing matched there. What bounds them is the picture: one that lies
// beside the text column gets no rect, and a row reads its cells once, from left to right.
range_quads :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, src: Ranges, col: [4]f32) -> []plat.Quad {
	if !src.find && len(src.starts) == 0 {return nil}
	out := make([dynamic]plat.Quad, 0, 64, context.temp_allocator)
	lh := line_height(px)
	// Each row looks for the first range that can reach it, when the last one that was drawn
	// ends before it: between two rows of the filter, and in a line that is longer than what
	// is drawn of it, there can be any number of ranges that are not on the screen. One that
	// STARTS above a row and runs into it still has to be drawn there.
	mi := -1

	it := visible_begin(doc, t, rows)
	for {
		row, start, end, vis_end, _, wrapped, ok := visible_next(&it)
		if !ok {break}
		// A Gap has no bytes. A context row holds no match START (it would be a
		// Match row), but a multi-line match's tail can reach one, and that is
		// highlighted by offset like anywhere else.
		if it.kind == .Gap {continue}
		if at, n, ok := range_at(doc, src, max(mi, 0)); mi < 0 || ok && at + n <= start {mi = range_from(doc, src, start)}
		ry := row_rect_y(px, row)
		rhs := 0 if wrapped else H_SCROLL
		// The cells the row shows: [rhs, right). One more on the right, which is cut.
		right := min(rhs + doc.view_cols + 1, VISIBLE_COLS) if doc.view_cols > 0 else VISIBLE_COLS
		cells: Row_Cells
		ind := f32(0)
		for {
			m, len_, rok := range_at(doc, src, mi)
			if !rok || !row_has_start(doc, m, end, vis_end) {break}
			mend := m + len_
			// A match can span visual rows -- word wrap, or a logical line past
			// RENDER_LINE_CAP. Emit a clipped rect on EVERY row it touches and only
			// advance `mi` once the row it ends on has been drawn. Emitting one rect
			// per match and advancing left the tail of a wrapped match unhighlighted,
			// while doc_selection_rects (same iterator, same producers) drew the same
			// bytes correctly -- so the two disagreed on screen. This is that file's
			// range rule, not a second geometry.
			if mend > start {
				if !cells.on {
					cells = row_cells_begin(doc, start, vis_end)
					// The row's hanging indent, from the same producer the draw and
					// the click read -- a match highlight that ignored it would sit to the
					// left of the text it is supposed to be marking on a continuation row.
					ind = f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
				}
				startcol := row_cells_at(&cells, t, max(m, start))
				if startcol > right {break} // the rest of the row is beside the window; the next row looks again
				endcol := min(row_cells_at(&cells, t, min(mend, vis_end)), VISIBLE_COLS)
				if endcol >= rhs {
					sx := col_x(char_w, startcol, rhs) + ind
					ex := col_x(char_w, endcol, rhs) + ind
					append(&out, plat.Quad{pos = {sx, ry}, size = {max(ex - sx, 2), lh}, color = col})
				}
			}
			if mend > end {break} // continues onto the next row; keep `mi` on it
			mi += 1
		}
	}
	return out[:]
}

// line_cell_col for one offset after the other of a row. Asked from the row's start each
// time, a row of 500 marks reads its cells 500 times over.
Row_Cells :: struct {
	on:         bool,
	start:      int,
	text:       []u8,
	at, col:    int, // `col` cells lie before text[at]
}

row_cells_begin :: proc(doc: ^Document, start, vis_end: int) -> (c: Row_Cells) {
	buf := make([]u8, clamp(vis_end - start, 0, VISIBLE_COLS * 4), context.temp_allocator)
	c = {on = true, start = start, text = buf[:base.pt_read(&doc.pt, start, buf)]}
	return
}

row_cells_at :: proc(c: ^Row_Cells, t: ^plat.Text, off: int) -> int {
	to := clamp(off - c.start, 0, len(c.text))
	if to < c.at {c.at, c.col = 0, 0}
	c.col += plat.text_cells(t, c.text[c.at:to], c.col, .Doc)
	c.at = to
	return c.col
}

when NEWTPAD_TESTS {
	range_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, src: Ranges, col: [4]f32, out: []plat.Quad) -> int {
		return copy(out, range_quads(doc, t, px, char_w, rows, src, col))
	}
	word_hi_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, out: []plat.Quad) -> int {
		return copy(out, word_hi_quads(doc, t, px, char_w, rows))
	}
	find_match_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, out: []plat.Quad) -> int {
		return copy(out, find_match_quads(doc, t, px, char_w, rows))
	}
}

// --- words ------------------------------------------------------------------

@(private = "file")
is_word :: proc(b: u8) -> bool {return base.char_class(b) == .Word}

// The word at `pos` (or ending at it: a caret just past a word's last byte is
// on that word, as in every editor). ok=false on no word, and on a "word" whose
// edge is further than WORD_SCAN_CAP away -- refused, never scanned unbounded.
word_range_at :: proc(doc: ^Document, pos: int) -> (lo, hi: int, ok: bool) {
	L := doc.pt.length
	p := pos
	if p >= L || !is_word(doc_byte(doc, p)) {
		if p > 0 && p <= L && is_word(doc_byte(doc, p - 1)) {p -= 1} else {return 0, 0, false}
	}
	floor := max(0, p - WORD_SCAN_CAP)
	ceil := min(L, p + WORD_SCAN_CAP)
	buf := make([]u8, ceil - floor, context.temp_allocator)
	if len(buf) != ceil - floor || base.pt_read(&doc.pt, floor, buf) != len(buf) {return 0, 0, false}
	s, e := p - floor, p - floor
	for s > 0 && is_word(buf[s - 1]) {s -= 1}
	for e < len(buf) && is_word(buf[e]) {e += 1}
	if (s == 0 && floor > 0) || (e == len(buf) && ceil < L) {return 0, 0, false}
	// A run of word bytes can begin with the accent of a sign.
	lo, hi = base.whole_land(&doc.pt, floor + s), base.whole_land(&doc.pt, floor + e)
	return lo, hi, lo < hi
}

// Is `w` a whole word (every byte a word byte)?
@(private = "file")
all_word :: proc(w: []u8) -> bool {
	if len(w) == 0 {return false}
	for b in w {if !is_word(b) {return false}}
	return true
}

// What the highlight looks for: the selection's bytes, when the selection is a
// word on one line, not over WORD_HI_MAX, and the view draws a selection at all.
word_hi_query :: proc(doc: ^Document) -> (word: []u8, ok: bool) {
	if doc == nil || doc.kind != .Text {return nil, false}
	if doc.table || doc.md_mode == .Preview {return nil, false}
	if doc_filtering(doc) && !filter_list_owns(doc) {return nil, false}
	if block_active(doc) {return nil, false}
	lo, hi := doc_view_sel_range(doc)
	if hi <= lo || hi - lo > WORD_HI_MAX {return nil, false}
	buf := make([]u8, hi - lo, context.temp_allocator)
	if base.pt_read(&doc.pt, lo, buf) != len(buf) {return nil, false}
	if !all_word(buf) {return nil, false} // a word has no newline by construction
	return buf, true
}

// The whole-word occurrences of `word` that START on a visible row, ascending.
// Reads each row once, plus len(word) bytes past it so an occurrence that wraps
// onto the next row is still found on the row it starts on.
word_hi_ranges :: proc(doc: ^Document, t: ^plat.Text, rows: int, word: []u8, starts, lens: ^[dynamic]int) {
	if len(word) == 0 {return}
	L := doc.pt.length
	it := visible_begin(doc, t, rows)
	last := -1 // the last start appended: rows of one line never report one twice
	for {
		_, start, end, _, _, _, ok := visible_next(&it)
		if !ok {break}
		if it.kind == .Gap || end <= start {continue}
		// One byte before (the left word edge) through len(word) past the row end.
		w0 := max(0, start - 1)
		w1 := min(L, end + len(word) + 1)
		n := w1 - w0
		if n <= 0 {continue}
		buf := make([]u8, n, context.temp_allocator)
		if base.pt_read(&doc.pt, w0, buf) != n {break}
		// Starts in [start, end): the rows partition the line, so each start is
		// considered on exactly one row.
		k := len(word)
		for i := start - w0; w0 + i < end && i + k <= n; i += 1 {
			if buf[i] != word[0] || string(buf[i:i + k]) != string(word) {continue}
			if i > 0 && is_word(buf[i - 1]) {continue}
			// The buffer's end (w1 == L) is a word edge too.
			if i + k < n && is_word(buf[i + k]) {continue}
			at := w0 + i
			if at <= last {continue}
			append(starts, at)
			append(lens, len(word))
			last = at
		}
	}
}

// The highlight's rectangles for this frame: every visible whole-word occurrence
// of the selected word, through range_rects. Theme role Bg_Hover: the quiet "this
// is related" fill the chrome already uses for hover, a step off the canvas and
// well below Selection_Doc and Find_Match_Bg -- so the selection and a find match
// both read above it.
word_hi_quads :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int) -> []plat.Quad {
	word, ok := word_hi_query(doc)
	if !ok {return nil}
	starts := make([dynamic]int, 0, 32, context.temp_allocator)
	lens := make([dynamic]int, 0, 32, context.temp_allocator)
	word_hi_ranges(doc, t, rows, word, &starts, &lens)
	return range_quads(doc, t, px, char_w, rows, {starts = starts[:], lens = lens[:]}, g_theme[.Bg_Hover])
}

// --- Select Next Occurrence (Ctrl+D) -------------------------------------------

Select_Next_Result :: enum u8 {
	Selected_Word, // no selection: the word at the caret is selected now
	Found,
	Wrapped, // found, after wrapping to the start
	Only_One, // the selection is the only occurrence
	No_More, // every occurrence has a caret
	Too_Many, // carets_max of them
	No_Word, // no selection and no word at the caret
	Too_Long, // the selection is over SELECT_NEXT_MAX
	Gave_Up, // scanned SELECT_NEXT_SCAN_MAX without finding one
	Faulted,
}

// Find `needle` at or after `from` and before `to` (exclusive of a match that would
// run past `to`), whole-word when asked, and append a selection of it to `found`, until that
// has `most`. One that lies over a selection of `taken`, or over the match before it, is
// passed over. Reads in 1 MB windows overlapping by len(needle); counts every byte read
// against `budget`, which is 0 afterwards when it did not reach.
@(private = "file")
scan_for :: proc(doc: ^Document, needle: []u8, from, to: int, whole: bool, budget: ^int, taken: []Caret, found: ^[dynamic]Caret, most: int) -> (faulted: bool) {
	CHUNK :: 1024 * 1024
	k := len(needle)
	p, next := from, from
	buf := make([]u8, CHUNK + k + 2)
	defer delete(buf)
	for p + k <= to {
		w0 := max(0, p - 1)
		w1 := min(doc.pt.length, min(to, p + CHUNK) + k + 1)
		n := w1 - w0
		if n > budget^ {
			// Not another window: spent, and the caller reports the give-up.
			budget^ = 0
			return false
		}
		if base.pt_read(&doc.pt, w0, buf[:n]) != n || base.pt_faulted(&doc.pt) {return true}
		budget^ -= n
		b := buf[:n]
		lim := min(to, p + CHUNK) // starts considered this window: [p, lim)
		for i := max(p, next) - w0; w0 + i < lim && i + k <= n; i += 1 {
			if b[i] != needle[0] {continue}
			if string(b[i:i + k]) != string(needle) {continue}
			at := w0 + i
			if at + k > to {continue}
			if whole {
				if i > 0 && is_word(b[i - 1]) {continue}
				if i + k < n && is_word(b[i + k]) {continue}
			}
			if q := carets_from(taken, at + 1); q < len(taken) {
				if lo, hi := caret_span(taken[q]); lo < hi && lo < at + k {continue}
			}
			// Whole characters: "e" is found in an "e" with an accent of its own, too.
			c := Caret{cursor = base.whole_land(&doc.pt, at + k), anchor = base.whole_floor(&doc.pt, at)}
			if got, _ := append(found, c); got != 1 || len(found) >= most {return false}
			next = c.cursor
			i += k - 1
		}
		p = lim
	}
	return false
}

// What the commands below look for: the selection of the main caret.
@(private = "file")
select_next_needle :: proc(doc: ^Document) -> (needle: []u8, whole: bool, res: Select_Next_Result) {
	lo, hi := doc_sel_range(doc)
	if hi - lo > SELECT_NEXT_MAX {return nil, false, .Too_Long}
	needle = make([]u8, hi - lo, context.temp_allocator)
	if len(needle) != hi - lo || base.pt_read(&doc.pt, lo, needle) != len(needle) || base.pt_faulted(&doc.pt) {return nil, false, .Faulted}
	// Whole-word when the selection is one (the Ctrl+D-selected word is); a
	// hand-made selection of part of a word finds it anywhere.
	whole = all_word(needle)
	if whole {
		if lo > 0 && is_word(doc_byte(doc, lo - 1)) {whole = false}
		if hi < doc.pt.length && is_word(doc_byte(doc, hi)) {whole = false}
	}
	return needle, whole, .Found
}

doc_select_next :: proc(doc: ^Document) -> Select_Next_Result {
	return doc_select_next_budget(doc, SELECT_NEXT_SCAN_MAX)
}

// `budget` is a parameter so wordhitest can reach the give-up without 64 MB.
doc_select_next_budget :: proc(doc: ^Document, budget_bytes: int) -> Select_Next_Result {
	if doc == nil || doc.kind != .Text {return .No_Word}
	all := carets_all(doc)
	if all == nil {return .No_Word}
	if doc.cursor == doc.anchor {
		if _, _, ok := word_range_at(doc, doc.cursor); !ok {return .No_Word}
		// Every caret that stands at a word selects it.
		for &c in all {
			if c.cursor != c.anchor {continue}
			if ws, we, ok := word_range_at(doc, c.cursor); ok {c = {cursor = we, anchor = ws, nr = c.nr}}
		}
		carets_put(doc, all)
		doc.last_edit = .None
		return .Selected_Word
	}
	needle, whole, res := select_next_needle(doc)
	if res != .Found {return res}
	_, hi := doc_sel_range(doc)
	budget := budget_bytes
	one := make([dynamic]Caret, 0, 1, context.temp_allocator)
	if scan_for(doc, needle, hi, doc.pt.length, whole, &budget, all, &one, 1) {return .Faulted}
	wrapped := false
	if len(one) == 0 {
		if budget <= 0 {return .Gave_Up}
		if scan_for(doc, needle, 0, hi, whole, &budget, all, &one, 1) {return .Faulted}
		if len(one) == 0 {return .Gave_Up if budget <= 0 else .No_More if len(all) > 1 else .Only_One}
		wrapped = true
	}
	if carets_add(doc, one[0].cursor, one[0].anchor) == .Too_Many {return .Too_Many}
	return .Wrapped if wrapped else .Found
}

// A caret at every use of the selected text, or of the word at the caret (Ctrl+Shift+L). The one
// that is selected already stays the main one, so the view stays where it is.
doc_select_all_same :: proc(doc: ^Document, budget_bytes := SELECT_NEXT_SCAN_MAX) -> Select_Next_Result {
	if doc == nil || doc.kind != .Text {return .No_Word}
	if doc.cursor == doc.anchor {
		lo, hi, ok := word_range_at(doc, doc.cursor)
		if !ok {return .No_Word}
		doc_select_range(doc, lo, hi)
	}
	needle, whole, res := select_next_needle(doc)
	if res != .Found {return res}
	budget := budget_bytes
	me := [1]Caret{{cursor = doc.cursor, anchor = doc.anchor}}
	found := make([dynamic]Caret, context.temp_allocator)
	if scan_for(doc, needle, 0, doc.pt.length, whole, &budget, me[:], &found, carets_max) {return .Faulted}
	if budget <= 0 {return .Gave_Up}
	if len(found) >= carets_max {return .Too_Many}
	if len(found) == 0 {return .Only_One}
	for &c, i in found {c.nr = i32(i)}
	append(&found, Caret{cursor = doc.cursor, anchor = doc.anchor, nr = i32(len(found))})
	carets_put(doc, found[:])
	doc.last_edit = .None
	return .Found
}

select_next_note :: proc(r: Select_Next_Result) -> string {
	switch r {
	case .Selected_Word, .Found:
	case .Wrapped:
		return "Select Next went back to the top."
	case .Only_One:
		return "This is the only one in the text."
	case .No_More:
		return "There are no more of them in the text."
	case .Too_Many:
		return fmt.tprintf("There can be no more than %s carets.", count_text(carets_max))
	case .No_Word:
		return "No word at the caret."
	case .Too_Long:
		return fmt.tprintf("Select Next was not done. The selection is over %d bytes.", SELECT_NEXT_MAX)
	case .Gave_Up:
		return fmt.tprintf("No next occurrence in the next %d MB. Use Find (Ctrl+F).", SELECT_NEXT_SCAN_MAX / (1024 * 1024))
	case .Faulted:
		return "Select Next was not done. The file changed on disk while it was read."
	}
	return ""
}
