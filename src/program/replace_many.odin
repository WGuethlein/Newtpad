// Layer: program -- many edits of one text, made at once: Replace All, and one key at several
// carets (carets.odin).
//
// Each edit used to be one of its own: a cut and an insert in the tree, and a walk over the
// line index, the bookmarks and the rest to move them. That is nothing for one key press,
// and seconds for a hundred thousand matches; ten million would never have ended. Here the
// edits come in the order of the text and the new text is written down once from start to
// end (base.Pt_Build), while everything that names a place in the text moves along in the
// same pass.
//
// NOTHING CHANGES BEFORE THE LAST STEP (doc_put_many). A build that finds no memory, or a
// part of the file that cannot be read, is dropped, and the text is as it was.
//
// WHAT THE NEW TEXT IS MADE OF. The text between two matches stays where it is, as a part of
// the old text, or is written again into the new bytes when it is short: a part costs two
// nodes, and every later undo step and every search copies all nodes. With 1.1 million of
// them the first key after the replace took 109 ms, and so did every key in the search
// field. So with many matches nearly all of the text between them is written again, and
// editing it afterwards is as fast as before. Where memory is short, less of it is.
package main

import "base:intrinsics"
import "core:slice"
import fmt "src:say"
import base "src:base"
import plat "src:platform"

// Up to here every part may be one of its own: the undo steps after it stay short anyway.
MANY_FEW :: 50_000
// Text between two matches that is no longer than this is written again: as long as it takes
// no more than half of the memory there is, a block; else 1 KB; and with few matches, or
// where memory is short, only what takes no more than its two nodes would.
MANY_GAPS :: [3]int{64 << 10, 1 << 10, 64}
MANY_NODE_BYTES :: 80 // a node and the heap's own bytes for it

@(private = "file")
Many_Kind :: enum u8 {
	Place, // a caret, a selection's end, the top row
	Bookmark, // a line's start: gone when it is none any more
	Fold, // a callout's flip in Read view
}

@(private = "file")
Many_Mark :: struct {
	at:   int,
	kind: Many_Kind,
	to:   ^int, // .Place: where the new offset goes; .Fold: that plus 1, or 0
	new:  int, // what goes there, in the last step (many_end)
}

@(private = "file")
Many_Edit :: struct {
	at, n, m: int, // the `n` bytes at `at` became `m`
	line:     int, // the place after the last '\n' of the new ones, 0: none
	before:   int, // what the edits before it added to the length
	starts:   bool, // a line starts right behind them in the new text (asked for bookmarks)
}

Many :: struct {
	doc:       ^Document,
	b:         base.Pt_Build,
	gap:       int,
	count:     int,
	end:       int, // the old text up to here is in the new one
	first:     int, // where the first edit starts
	caret:     int, // where the text's caret goes: behind the first match
	grow:      int, // bytes that the edits added so far
	lines:     int, // ...and '\n's
	last:      Many_Edit,
	marks:     [dynamic]Many_Mark, // ascending
	mark:      int, // those before it are done
	bookmarks: [dynamic]int,
	ckpts:     []Line_Ckpt,
	ck, ck_n:  int, // checkpoints looked at, and kept
	ck_on:     bool,
}

// `places`: offsets that the caller has, to be moved with the text.
many_begin :: proc(doc: ^Document, gap: int, places: []^int) -> (m: Many) {
	m.doc, m.gap = doc, gap
	m.b = base.pt_build_begin(&doc.pt)
	for p in places {append(&m.marks, Many_Mark{at = p^, kind = .Place, to = p})}
	if r := &doc.filter_return; r.valid {
		for p in ([]^int{&r.top_line, &r.anchor, &r.caret, &r.cur}) {append(&m.marks, Many_Mark{at = p^, kind = .Place, to = p})}
	}
	for b in doc.bookmarks {append(&m.marks, Many_Mark{at = b, kind = .Bookmark})}
	if doc.md_fold_epoch == doc.offset_epoch {
		for &f in doc.md_fold_flips {if f != 0 {append(&m.marks, Many_Mark{at = f - 1, kind = .Fold, to = &f})}}
	}
	slice.sort_by(m.marks[:], proc(a, b: Many_Mark) -> bool {return a.at < b.at})
	reserve(&m.bookmarks, len(doc.bookmarks))
	ckpt_adopt(doc)
	if doc.idx.ckpt_doc {
		n := intrinsics.atomic_load(&doc.idx.ckpt_n)
		m.ckpts = make([]Line_Ckpt, n)
		if len(m.ckpts) != n {m.b.failed = true} // and nothing is replaced
		m.ck_on = true
	}
	return
}

// Where a mark goes across one edit that starts at or before it. The rules are those of
// bookmarks_shift_replace, offset_shift and md_fold_shift, which do the same for one edit
// at a time (replacemanytest holds the two against each other).
@(private = "file")
many_across :: proc(k: Many_Mark, e: Many_Edit) -> (to: int, ok: bool) {
	p := k.at
	if p > e.at + e.n {return p + e.m - e.n, true}
	switch k.kind {
	case .Place:
		return p + e.m - e.n if p >= e.at + e.n else e.at, true
	case .Bookmark:
		if e.n == 0 {return p, true}
		if p < e.at + e.n {return}
		return e.at + e.m, e.starts
	case .Fold:
		if e.n == 0 {return p + e.line, true}
		return p + e.m - e.n, p >= e.at + e.n
	}
	return
}

// The marks and the checkpoints up to `at`, where the next edit starts, are behind all edits
// that can touch them.
@(private = "file")
@(optimization_mode = "favor_size")
many_move :: proc(m: ^Many, at: int, all := false) {
	for m.mark < len(m.marks) && (all || m.marks[m.mark].at < at) {
		k := &m.marks[m.mark]
		m.mark += 1
		// Only the last edit that starts before it can touch it: they do not overlap, and none
		// of no length starts where another one ends.
		to, ok := k.at, true
		if m.count > 0 {
			to, ok = many_across(k^, m.last)
			to += m.last.before
		}
		switch k.kind {
		case .Place:
			k.new = to
		case .Bookmark:
			if ok {append(&m.bookmarks, to)}
		case .Fold:
			k.new = to + 1 if ok else 0
		}
	}
	if !m.ck_on {return}
	old := m.doc.idx.ckpts
	for m.ck < len(m.ckpts) && (all || old[m.ck].offset <= at) {
		c := old[m.ck]
		m.ck += 1
		if m.count > 0 && c.offset < m.last.at + m.last.n {continue} // its byte is gone
		m.ckpts[m.ck_n] = {offset = c.offset + m.grow, line_no = c.line_no + m.lines}
		m.ck_n += 1
	}
}

// The `n` bytes at `at` become `text`. In the order of the text, and no two may overlap.
// `old_lines`: how many '\n's the old ones hold. `span`: where the text is in the arena, when it
// is there already (many_share).
many_edit :: proc(m: ^Many, at, n: int, text: []u8, old_lines: int, span := base.Span{}) {
	many_move(m, at)
	gap := at - m.end
	if gap <= m.gap {base.pt_build_copy(&m.b, m.end, gap)} else {base.pt_build_old(&m.b, m.end, gap)}
	if span.len > 0 {base.pt_build_span(&m.b, span)} else {base.pt_build_new(&m.b, text)}
	m.end = at + n
	line := 0
	m.lines -= old_lines
	for c, i in text {if c == '\n' {line = i + 1;m.lines += 1}}
	if m.count == 0 {m.first = at}
	starts := line == len(text)
	if len(text) == 0 && len(m.doc.bookmarks) > 0 {
		// What is before it in the new text: old text, or what the last edit put there.
		starts = doc_byte(m.doc, at - 1) == '\n' if gap > 0 else m.count == 0 || m.last.starts
	}
	m.last = {at, n, len(text), line, m.grow, starts}
	m.count += 1
	m.grow += len(text) - n
}

many_ok :: proc(m: ^Many) -> bool {return !m.b.failed && !m.b.fault}

@(optimization_mode = "favor_size")
many_drop :: proc(m: ^Many) {
	base.pt_build_drop(&m.b)
	delete(m.marks)
	delete(m.bookmarks)
	delete(m.ckpts)
	m^ = {}
}

// Put the new text in, as one undo step, or as a part of the last one (doc_many_begin). False: the text is as it was, because there was
// no memory (Document.no_memory says so) or the file could not be read (`faulted`).
@(optimization_mode = "favor_size")
many_end :: proc(m: ^Many, step := Many_Step{kind = .Replace}) -> (ok, faulted: bool) {
	doc := m.doc
	defer many_drop(m)
	base.pt_build_old(&m.b, m.end, doc.pt.length - m.end)
	if m.b.fault {return false, true}
	if !many_ok(m) {
		doc.no_memory = true
		return false, false
	}
	if !doc_many_begin(doc, step) {return false, false} // no memory for the undo step: it says so
	root, length, _ := base.pt_build_take(&m.b) // nothing failed, so this does not
	many_move(m, 0, all = true)
	if doc.md_fold_epoch != doc.offset_epoch {doc.md_fold_flips = {}}
	for k in m.marks {if k.to != nil {k.to^ = k.new}}
	// The line index can have been finished since many_begin, and doc_batch_begin takes it
	// over then: its places are those of the old text.
	if !m.ck_on {doc.idx.ckpt_doc = false}
	doc.cursor = m.caret
	doc.anchor = doc.cursor
	doc_put_many(doc, root, length, m.first, m.end, m.end + m.grow)
	doc.md_fold_epoch = doc.offset_epoch
	doc.nl_delta += m.lines
	delete(doc.bookmarks)
	doc.bookmarks = m.bookmarks
	m.bookmarks = nil
	if m.ck_on {
		delete(doc.idx.ckpts)
		doc.idx.ckpts = m.ckpts
		m.ckpts = nil
		intrinsics.atomic_store(&doc.idx.ckpt_n, m.ck_n)
		ckpts_fill(doc)
	}
	doc_many_end(doc, step, m.count)
	return true, false
}

// New text can put two checkpoints further apart than a look-up scans (CKPT_SCAN_CAP): put
// others between them. Without memory for it the line numbers there stay unknown.
@(private = "file")
ckpts_fill :: proc(doc: ^Document) {
	idx := &doc.idx
	n := intrinsics.atomic_load(&idx.ckpt_n)
	end_of :: proc(doc: ^Document, i, n: int) -> int {return doc.idx.ckpts[i + 1].offset if i + 1 < n else doc.pt.length}
	more := 0
	for i in 0 ..< n {if d := end_of(doc, i, n) - idx.ckpts[i].offset; d > CKPT_SCAN_CAP {more += (d - 1) / LINE_CKPT_STRIDE}}
	if more == 0 {return}
	out := make([]Line_Ckpt, n + more)
	if len(out) != n + more {return}
	k := 0
	for i in 0 ..< n {
		c := idx.ckpts[i]
		out[k] = c
		k += 1
		end := end_of(doc, i, n)
		if end - c.offset <= CKPT_SCAN_CAP {continue}
		for c.offset + LINE_CKPT_STRIDE < end {
			c.line_no += count_newlines(doc, c.offset, LINE_CKPT_STRIDE)
			c.offset += LINE_CKPT_STRIDE
			out[k] = c
			k += 1
		}
	}
	delete(idx.ckpts)
	idx.ckpts = out
	intrinsics.atomic_store(&idx.ckpt_n, k)
}

// --- giving memory back -----------------------------------------------------------------------

// A text shorter than this is not worth the look through the whole history.
ARENA_SWEEP_MIN :: 16 << 20
when NEWTPAD_TESTS {
	arena_sweep_min := ARENA_SWEEP_MIN // undobytestest
} else {
	arena_sweep_min :: ARENA_SWEEP_MIN
}

// Once per frame, for each tab (find_all_tick). A Replace all can write the whole text again.
// When it was undone and its redo is gone, or its state is the oldest one and was dropped,
// nothing names that text any more, and it goes: else each Replace all of a large file that is
// undone keeps the size of the file until the tab closes.
doc_arena_tick :: proc(doc: ^Document) {
	history_trim_text(doc)
	if !doc.arena_loose || doc.batch {return}
	if base.pt_arena_bytes(&doc.pt) < arena_sweep_min {
		doc.arena_loose = false
		return
	}
	// The workers read views, and a view names the arena too. One that has ended reads no more.
	reads :: proc(th: rawptr, done: ^bool) -> bool {return th != nil && !intrinsics.atomic_load(done)}
	if reads(doc.search.th, &doc.search.done) || reads(doc.fcount.s.th, &doc.fcount.s.done) || reads(doc.lex_idx.th, &doc.lex_idx.done) || html_reads(doc) || save_run_reads(doc) || eol_run_on(doc) || table_run_reads(doc) {return}
	roots := make([dynamic]^base.Node, context.temp_allocator)
	for s in doc.undo {append(&roots, s.root)}
	for s in doc.redo {append(&roots, s.root)}
	if doc.run_pre.root != nil {append(&roots, doc.run_pre.root)}
	if len(roots) < len(doc.undo) + len(doc.redo) {return} // no memory for the list: later
	doc.arena_loose = false
	base.pt_arena_sweep(&doc.pt, roots[:], doc.absorbed[:])
}

// --- is there room? -------------------------------------------------------------------------

// Bytes that a replace of the shown matches takes at most, with `text` bytes for the new
// text of all of them.
@(private = "file")
many_need :: proc(v: Match_View, gap, text: int) -> int {
	return text + store_replace_cost(v, gap, 2 * MANY_NODE_BYTES)
}

// How a replace of all the shown matches is to be made. Not ok: there is no room for it, and
// `need` says what it can take. Asked before the first match is looked at.
many_plan :: proc(v: Match_View, text: int) -> (gap, need: int, ok: bool) {
	gaps := MANY_GAPS
	free, total := plat.memory_free()
	// What Windows and the other programs keep: a gigabyte, or an eighth of a small PC.
	// A replace that takes little is always tried.
	room := max(int(free - min(total / 8, 1 << 30)), 32 << 20)
	if total == 0 {room = max(int)} // it cannot be asked: the build itself finds out
	for g, i in gaps {
		if i < len(gaps) - 1 && v.n <= MANY_FEW {continue}
		gap, need = g, many_need(v, g, text)
		if need <= (room / 2 if i == 0 else room) {return gap, need, true}
	}
	return gap, need, false
}

// "There is not enough memory to replace 48,000,000 matches. It can take 5.2 GB."
many_refused_text :: proc(n, need: int) -> string {
	mb := f64(need) / (1 << 20)
	size := fmt.tprintf("%.1f GB", mb / 1024) if mb >= 1000 else fmt.tprintf("%.0f MB", max(mb, 1))
	return fmt.tprintf("There is not enough memory to replace %s. It can take %s. Nothing was changed.", count_noun(n, "match", "matches"), size)
}
