// Layer: program -- several carets at once: where they are, and how one edit is made at all
// of them. What each command does with them is in carets_cmd.odin.
//
// THE MAIN CARET IS Document.cursor AND Document.anchor, AS EVER. The others are in
// Document.more, and with nothing in there every command runs the code for one caret. The
// main one is the one that was added last: the view, Windows' own caret and a screen reader
// follow it, and it is the one that Esc leaves.
//
// A STALE LIST CANNOT EDIT. The list holds for one text (Document.revision) and one place of
// the main caret, and it counts only while both are as they were (carets_on). Whatever
// changes the text or moves the caret and does not know of the others -- a step of Find, a
// reload, a command that nobody thought of here -- so ends them, for good. The worst that a forgotten
// path can do is to leave one caret; it can never type at a place that has moved.
//
// A MOVE puts each caret in turn into the place of the main one and runs the procedure of one
// caret. AN EDIT is worked out for every caret first, against the text as it is, and then made
// in one piece (carets_write): one undo step, and all of it or none.
package main

import "core:slice"
import base "src:base"
import plat "src:platform"

// VS Code's number. Every key reads and draws from this list, so it has an end.
CARETS_MAX :: 10_000
when NEWTPAD_TESTS {
	carets_max := CARETS_MAX
	g_carets_overlap := 0 // lists of edits that carets_write refused: always a fault of a caller
} else {
	carets_max :: CARETS_MAX
}

Caret :: struct {
	cursor, anchor: int,
	nr:             i32, // the later it was added, the higher; the main one has the highest
	goal:           i32, // the column that Up and Down keep, plus 1 (Goal_Col); 0: none
	// What is typed next goes this many bytes before the caret: an accent behind it has joined
	// the typed text (Document.typed). 0 nearly always.
	tail:           i32,
	// The byte after the caret is ASCII. It is kept while only typing goes on, which does not
	// change it: ten thousand carets in a file that is read in blocks would read a block each,
	// for each letter. Set by a look at the text (carets_land), and gone with the next move.
	plain:          bool,
}

Carets :: struct {
	list:           [dynamic]Caret, // all but the main one, in the order of the text
	nr:             i32, // the main one's
	cols:           int, // what `goal` was measured in: Goal_Col.cols and .wraps
	wraps:          bool,
	rev:            u64, // the text and the main caret that they belong to
	cursor, anchor: int,
	memo:           ^Row_Memo, // only inside carets_move
	second:         bool, // a second one has come, and carets_second_frame has not looked yet
}

// WHERE THE ROWS OF A TEXT BEGIN, ANSWERED ONCE FOR ALL CARETS OF ONE MOVE. Up and Down read the
// line of a caret from its start, some times over, and ten thousand carets stand in the same few
// lines. The key is an offset with what was asked about it; a width in cells asks where the row
// that begins there ends. Each answer comes from the text, the width of the view and the font alone, and
// none of them changes during a move. (With field wrap a row would depend on more, and there is
// one caret then.)
Row_Memo :: map[[2]int][2]int
ROW_MEMO_LINE :: -1 // eff_wrap_at: the start of its line, and whether that wraps
ROW_MEMO_WRAPS :: -2 // line_wrap_decision for the line that begins there
ROW_MEMO_HANG :: -3 // the indent of the further rows of that line

row_memo_get :: #force_inline proc(m: ^Row_Memo, at, what: int) -> (a: [2]int, known: bool) {
	if m == nil {return}
	a, known = m[{at, what}]
	return
}

row_memo_set :: #force_inline proc(m: ^Row_Memo, at, what: int, a: [2]int) {
	if m != nil {m[{at, what}] = a} // without memory for it, it is asked again
}

caret_span :: proc(c: Caret) -> (lo, hi: int) {
	return min(c.cursor, c.anchor), max(c.cursor, c.anchor)
}

// What the next letter takes the place of.
@(private = "file")
caret_place :: proc(c: Caret) -> (lo, hi: int) {
	if c.cursor == c.anchor {return c.cursor - int(c.tail), c.cursor - int(c.tail)}
	return caret_span(c)
}

// Are there several carets, in the text as it is now? A list that is found not to fit is over for
// good: the main caret can come back to its place (a step of Find, and one back), and nobody
// expects the others with it. Every command and every frame asks this.
carets_on :: proc(doc: ^Document) -> bool {
	m := &doc.more
	if len(m.list) == 0 {return false}
	if m.rev == doc.revision && m.cursor == doc.cursor && m.anchor == doc.anchor && !doc.block && carets_view(doc) == .Ok {return true}
	clear(&m.list)
	return false
}

carets_count :: proc(doc: ^Document) -> int {return len(doc.more.list) + 1 if carets_on(doc) else 1}

// Why a view takes only one caret.
Carets_View :: enum u8 {
	Ok,
	Read_Only, // the table and Read view draw no caret
	Filter, // the lines between the rows are not on the screen
	Field_Wrap,
}

carets_view :: proc(doc: ^Document) -> Carets_View {
	switch {
	case doc.kind != .Text, doc.table, doc.md_mode == .Preview:
		return .Read_Only
	case doc.filter:
		return .Filter
	case doc.field_wrap:
		return .Field_Wrap
	}
	return .Ok
}

// The list belongs to the text and the main caret as they are now.
carets_mark :: proc(doc: ^Document) {
	m := &doc.more
	m.rev, m.cursor, m.anchor = doc.revision, doc.cursor, doc.anchor
}

// One caret again: the main one, with its selection.
carets_end :: proc(doc: ^Document) {
	if len(doc.more.list) == 0 {return}
	clear(&doc.more.list)
	doc.last_edit = .None // what is typed now is an undo step of its own
}

// All of them in the order of the text, the main one too; one when there is no other. In temp
// memory; nil without memory for it (Document.no_memory).
carets_all :: proc(doc: ^Document, room := 0) -> []Caret {
	if m := &doc.more; m.cols != doc.view_cols || m.wraps != doc_wraps(doc) {
		// The columns that they keep were measured in rows of another width.
		m.cols, m.wraps = doc.view_cols, doc_wraps(doc)
		for &c in m.list {c.goal = 0}
	}
	list := doc.more.list[:] if carets_on(doc) else nil
	out := make([]Caret, len(list) + 1 + room, context.temp_allocator)
	if len(out) == 0 {
		doc.no_memory = true
		return nil
	}
	me := caret_out(doc, doc.more.nr if len(list) > 0 else 0)
	at, _ := caret_place(me)
	k := 0
	for ; k < len(list); k += 1 {if lo, _ := caret_place(list[k]); lo >= at {break}}
	copy(out, list[:k])
	out[k] = me
	copy(out[k + 1:], list[k:])
	return out
}

// Put `c` in the place of the main caret, and read the main caret back.
@(private = "file")
caret_in :: proc(doc: ^Document, c: Caret) {
	doc.cursor, doc.anchor = c.cursor, c.anchor
	doc.goal, doc.typed = {}, {}
	if c.goal > 0 {doc.goal = {on = true, wraps = doc.more.wraps, col = int(c.goal) - 1, at = c.cursor, rev = doc.revision, cols = doc.more.cols}}
	if c.tail != 0 {doc.typed = {end = c.cursor - int(c.tail), caret = c.cursor, rev = doc.revision}}
}

@(private = "file")
caret_out :: proc(doc: ^Document, nr: i32) -> (c: Caret) {
	c = {cursor = doc.cursor, anchor = doc.anchor, nr = nr}
	if g := doc.goal; g.on && g.at == c.cursor && g.rev == doc.revision && g.cols == doc.view_cols && g.wraps == doc_wraps(doc) {c.goal = i32(g.col) + 1}
	if w := doc.typed; w.rev == doc.revision && w.caret == c.cursor && c.anchor == c.cursor {c.tail = i32(w.caret - w.end)}
	return
}

// `all` are the carets now: put in order, and carets that meet are one. The one with the
// highest number is the main one.
//
// Two meet when they share a character, or when they touch and one of them has nothing
// selected. Two selections that only touch stay two: "foofoo" with both halves selected is
// two words, and a letter typed there comes twice.
//
// Asked of the places where the next letter goes, not of where the carets are drawn: a flag
// comes as two characters, and the first halves of two of them side by side are one flag for
// a moment, with both carets behind it.
carets_put :: proc(doc: ^Document, all: []Caret) {
	before :: proc(a, b: Caret) -> bool {
		alo, ahi := caret_place(a)
		blo, bhi := caret_place(b)
		return alo < blo || alo == blo && ahi < bhi
	}
	if !slice.is_sorted_by(all, before) {slice.sort_by(all, before)}
	n, main := 0, 0
	for c in all {
		c := c
		if n > 0 {
			p := &all[n - 1]
			plo, phi := caret_place(p^)
			lo, hi := caret_place(c)
			if lo < phi || lo == phi && (plo == phi || lo == hi) {
				p^ = carets_join(p^, c)
				if p.nr > all[main].nr {main = n - 1}
				continue
			}
		}
		all[n] = c
		if c.nr > all[main].nr {main = n}
		n += 1
	}
	all := all[:n]
	if carets_view(doc) != .Ok { // a view for one caret: the main one
		all[0], main, n = all[main], 0, 1
	}
	m := &doc.more
	if resize(&m.list, n - 1) != nil {
		doc.no_memory = true
		clear(&m.list)
	} else {
		copy(m.list[:], all[:main])
		copy(m.list[main:], all[main + 1:])
	}
	caret_in(doc, all[main])
	m.nr = all[main].nr
	carets_mark(doc)
}

// One caret for both. It looks the way of the later one that has something selected.
@(private = "file")
carets_join :: proc(a, b: Caret) -> (c: Caret) {
	late, old := b, a
	if a.nr > b.nr {late, old = a, b}
	alo, ahi := caret_span(a)
	blo, bhi := caret_span(b)
	lo, hi := min(alo, blo), max(ahi, bhi)
	if llo, lhi := caret_span(late); llo == lo && lhi == hi {return late}
	way := late if late.cursor != late.anchor else old
	c = {cursor = hi, anchor = lo, nr = late.nr}
	if way.cursor < way.anchor {c.cursor, c.anchor = lo, hi}
	return
}

// --- one more, one less -------------------------------------------------------------------

Carets_Added :: enum u8 {
	Added,
	There_Already, // nothing changed
	Too_Many,
}

// One more caret, with the selection from `anchor` to `cursor`, and it is the main one now.
carets_add :: proc(doc: ^Document, cursor, anchor: int, goal := i32(0)) -> Carets_Added {
	n := carets_count(doc)
	if n >= carets_max {return .Too_Many}
	all := carets_all(doc, room = 1)
	if all == nil {return .There_Already}
	nr := doc.more.nr if n > 1 else 0
	all[n] = {cursor = cursor, anchor = anchor, nr = nr + 1, goal = goal}
	carets_put(doc, all)
	doc.last_edit = .None
	if carets_count(doc) <= n {return .There_Already}
	doc.more.second = n == 1
	return .Added
}

// Is something selected, at any of them?
carets_have_sel :: proc(doc: ^Document) -> bool {
	if doc_has_sel(doc) {return true}
	if carets_on(doc) {for c in doc.more.list {if c.cursor != c.anchor {return true}}}
	return false
}

// A right press at `pos` in the selection of one of them: that one is the main one now, and all
// of them stay for what is picked from the menu. False when it is in none.
carets_lead_at :: proc(doc: ^Document, pos: int) -> bool {
	all := carets_all(doc)
	for &c in all {
		lo, hi := caret_span(c)
		if lo == hi || pos < lo || pos > hi {continue}
		if carets_on(doc) {
			c.nr = doc.more.nr + 1
			carets_put(doc, all)
		}
		return true
	}
	return false
}

// The caret at `pos`, or whose selection holds it, goes. False when there is none, or no other.
carets_remove_at :: proc(doc: ^Document, pos: int) -> bool {
	if !carets_on(doc) {return false}
	all := carets_all(doc)
	for c, i in all {
		lo, hi := caret_span(c)
		if pos < lo || pos > hi || pos == hi && lo < hi {continue}
		return carets_without(doc, all, i)
	}
	return false
}

// The caret that was added last goes, and the one before it is the main one again.
carets_remove_last :: proc(doc: ^Document) -> bool {
	if !carets_on(doc) {return false}
	all := carets_all(doc)
	for c, i in all {if c.nr == doc.more.nr {return carets_without(doc, all, i)}}
	return false
}

@(private = "file")
carets_without :: proc(doc: ^Document, all: []Caret, i: int) -> bool {
	copy(all[i:], all[i + 1:])
	carets_put(doc, all[:len(all) - 1])
	doc.last_edit = .None
	return true
}

// One more caret in the row above the first one (`dir` -1) or below the last one (1), in the
// column that Up and Down would keep.
carets_add_row :: proc(doc: ^Document, t: ^plat.Text, dir: int) -> Carets_Added {
	all := carets_all(doc)
	if all == nil {return .There_Already}
	was := caret_out(doc, doc.more.nr)
	from := all[0] if dir < 0 else all[len(all) - 1]
	from.anchor = from.cursor
	caret_in(doc, from)
	if dir < 0 {doc_cursor_up(doc, t, false)} else {doc_cursor_down(doc, t, false)}
	to := caret_out(doc, 0)
	caret_in(doc, was)
	// On the first row Up goes to its start, and that is no other row.
	if eff_row_start(doc, t, to.cursor, doc.view_cols) == eff_row_start(doc, t, from.cursor, doc.view_cols) {return .There_Already}
	return carets_add(doc, to.cursor, to.cursor, to.goal)
}

// --- moves ----------------------------------------------------------------------------------

// Run `move` for each caret. The view is moved for the main one alone. When a part of the file
// cannot be read, none of them moves.
carets_move :: proc(doc: ^Document, t: ^plat.Text, move: proc(doc: ^Document, t: ^plat.Text, m: Caret_Move), m: Caret_Move) {
	all := carets_all(doc)
	if all == nil {return}
	was, nr := caret_out(doc, doc.more.nr), doc.more.nr
	top, main_top := doc.top, doc.top
	memo := make(Row_Memo, context.temp_allocator)
	doc.more.memo = &memo
	defer doc.more.memo = nil
	for &c in all {
		doc.top = top
		caret_in(doc, c)
		move(doc, t, m)
		if c.nr == nr {main_top = doc.top}
		c = caret_out(doc, c.nr)
	}
	doc.top = main_top
	doc.last_edit = .None
	if base.pt_faulted(&doc.pt) {
		doc.top = top
		caret_in(doc, was)
		return
	}
	carets_put(doc, all)
}

Caret_Move :: struct {
	cmd:    Command_Id,
	select: bool,
	rows:   int,
}

// --- edits ----------------------------------------------------------------------------------

// What changes at one caret: the `n` bytes at `at` become `text`.
Caret_Edit :: struct {
	at, n:   int,
	text:    []u8,
	lines:   int, // the '\n's among the `n` bytes, when `counted`
	counted: bool,
	sure:    bool, // a character begins behind it in the new text, whatever is there: no need to look
}

Carets_Write :: struct {
	step:  Many_Step,
	each:  bool, // the edits are those of the carets, one for each, in their order
	same:  bool, // every edit has the text of the first one
	typed: bool, // what is typed next goes right behind it (Document.typed)
}

// base.whole_land. In ASCII the two bytes beside `pos` settle it: every place but the middle of
// a CRLF is one where a character begins. `plain` as in Caret.
@(private = "file")
carets_land :: proc(doc: ^Document, pos: int) -> (at: int, plain: bool) {
	if pos > 0 && pos < doc.pt.length {
		two: [2]u8
		base.pt_read(&doc.pt, pos - 1, two[:])
		if two[0] < 0x80 && two[1] < 0x80 && !(two[0] == '\r' && two[1] == '\n') {return pos, true}
	}
	return base.whole_land(&doc.pt, pos), false
}

// Make all the edits, or none of them: false, with the text and the carets as they were. `all`
// are the carets as they stand in the new text.
carets_write :: proc(doc: ^Document, all: []Caret, edits: []Caret_Edit, how: Carets_Write) -> bool {
	end, some := 0, false
	for e in edits {
		// The new text is written down from start to end, so the edits have to be in that
		// order and none may lie over another one. No caller makes such a list.
		if e.at < end || e.n < 0 || e.at + e.n > doc.pt.length {
			when NEWTPAD_TESTS {g_carets_overlap += 1}
			return false
		}
		end = e.at + e.n
		if e.n > 0 || len(e.text) > 0 {some = true}
	}
	if !some {return true}

	m := many_begin(doc, 0, {})
	span := base.pt_build_share(&m.b, edits[0].text) if how.same else base.Span{}
	// The view stays on the text that it shows, also when something changes above it.
	top, grow := doc.top, 0
	for e in edits {
		if e.n == 0 && len(e.text) == 0 {continue}
		if e.at < doc.top {top = e.at + grow if e.at + e.n > doc.top else doc.top + grow + len(e.text) - e.n}
		many_edit(&m, e.at, e.n, e.text, e.lines if e.counted else count_newlines(doc, e.at, e.n) if e.n > 0 else 0, span)
		grow += len(e.text) - e.n
		if !many_ok(&m) {break}
	}
	// What could not be read came back as zeros, and the edits were worked out from them.
	// Peeked: the frame recovers.
	if base.pt_faulted(&doc.pt) {
		many_drop(&m)
		return false
	}
	if ok, _ := many_end(&m, how.step); !ok {return false}
	doc.top = top
	for &c, i in all {
		bare, at := c.cursor == c.anchor, c.cursor
		c.goal, c.tail = 0, 0
		if how.each && edits[i].sure {
			c.plain = true
			continue
		}
		c.cursor, c.plain = carets_land(doc, at)
		if bare {c.anchor = c.cursor} else {c.anchor, _ = carets_land(doc, c.anchor)}
		if bare && how.typed {c.tail = i32(c.cursor - at)}
	}
	carets_put(doc, all)
	doc.last_edit_at = doc.cursor
	return true
}

// A text at every caret, in the place of what is selected there. With one text it is the same
// for all, else there is one for each caret in the order of the text.
carets_insert :: proc(doc: ^Document, texts: [][]u8, kind: Edit_Kind) -> bool {
	all := carets_all(doc)
	edits := make([]Caret_Edit, len(all), context.temp_allocator)
	if all == nil || len(edits) != len(all) {
		doc.no_memory = true
		return false
	}
	selected, grow := false, 0
	for &c, i in all {
		text := texts[0] if len(texts) == 1 else texts[i]
		lo, hi := caret_place(c)
		if lo < hi {selected = true}
		edits[i] = {at = lo, n = hi - lo, text = text}
		if n := len(text); c.plain && lo == hi && n > 0 {edits[i].sure = text[n - 1] < 0x80 && text[n - 1] != '\r'}
		grow += len(text) - (hi - lo)
		c.cursor = hi + grow
		c.anchor = c.cursor
	}
	step := Many_Step{kind = kind}
	#partial switch kind {
	case .Type:
		step.run = .Many_Type
	case .Newline:
		step.run = .Many_Newline
	}
	// A selection begins a step, and what is typed after it goes on with that one: as with one caret.
	if selected {doc.last_edit = .None}
	return carets_write(doc, all, edits, {step = step, each = true, same = len(texts) == 1 && len(texts[0]) > 0, typed = true})
}

// What goes at a caret with nothing selected. Where something is selected, that goes.
Caret_Take :: enum u8 {
	Selected, // nothing else
	Back,
	Forward,
	Word_Back,
	Word_Forward,
}

carets_delete :: proc(doc: ^Document, take: Caret_Take) -> bool {
	all := carets_all(doc)
	edits := make([]Caret_Edit, len(all), context.temp_allocator)
	if all == nil || len(edits) != len(all) {
		doc.no_memory = true
		return false
	}
	step := Many_Step{kind = .Delete}
	#partial switch take {
	case .Back:
		step.run = .Many_Back
	case .Forward:
		step.run = .Many_Forward
	}
	end, grow := 0, 0
	for &c, i in all {
		lo, hi := caret_span(c)
		e: Caret_Edit
		if lo < hi {
			step.run = .None // as with one caret (del_sel_edit)
		} else if e = caret_takes_plain(doc, c.cursor, take); e.sure {
			lo, hi = e.at, e.at + e.n
		} else {
			lo, hi = caret_takes(doc, c.cursor, take)
		}
		if i > 0 && lo <= end {
			// Two carets in one word: the one before has taken the first part of it. Or side by
			// side: what each one saw beside its own part goes with the part of the other.
			edits[i - 1].sure, e.sure = false, false
			lo = max(lo, end)
			hi = max(hi, lo)
		}
		end = hi
		if !e.sure {e = {lines = count_newlines(doc, lo, hi - lo) if hi > lo else 0}}
		e.at, e.n, e.counted = lo, hi - lo, true
		edits[i] = e
		if step.run != .None && e.lines > 0 {step.line_break = true}
		grow -= hi - lo
		c.cursor = hi + grow
		c.anchor = c.cursor
	}
	return carets_write(doc, all, edits, {step = step, each = true})
}

// Backspace or Delete among ASCII and without a CR near: one byte goes, and what is on both sides
// of it stays two characters. One read, where the rules for all characters take several. Not
// `sure`: those rules have to be asked.
@(private = "file")
caret_takes_plain :: proc(doc: ^Document, at: int, take: Caret_Take) -> (e: Caret_Edit) {
	if take != .Back && take != .Forward || at < 2 || at + 2 > doc.pt.length {return}
	b: [4]u8
	base.pt_read(&doc.pt, at - 2, b[:])
	for c in b {if c >= 0x80 || c == '\r' {return}}
	e = {at = at - 1, n = 1, sure = true}
	gone := b[1]
	if take == .Forward {e.at, gone = at, b[2]}
	if gone == '\n' {e.lines = 1}
	return
}

// The bytes that a key deletes at a caret: the ones of doc_backspace, doc_delete_fwd,
// doc_delete_word_back and doc_delete_word_fwd. caretstest holds each of them against its own.
@(private = "file")
caret_takes :: proc(doc: ^Document, cursor: int, take: Caret_Take) -> (lo, hi: int) {
	at := cursor
	switch take {
	case .Selected:
	case .Back:
		at, _ = carets_land(doc, at)
		return base.whole_back(&doc.pt, at), at
	case .Forward:
		at, _ = carets_land(doc, at)
		return at, base.whole_next(&doc.pt, at)
	case .Word_Back:
		return base.pt_word_left(&doc.pt, at), at
	case .Word_Forward:
		return at, word_delete_end(doc, at)
	}
	return at, at
}
