// Layer: program -- the line editing commands (the project notes, competitors-2026-12
// gap 1): Duplicate Line, Delete Line, Join Lines, Toggle Line Comment, the three
// case changes and Trim Trailing Whitespace. Move Line Up/Down predate this file
// (doc_move_lines, doc.odin) and share its region rule.
//
// ONE SHAPE FOR ALL OF THEM, and it is doc_sort_lines': resolve a whole-line
// region, read it ONCE into private memory, build the replacement, and write it
// back with ONE doc_replace_range inside a batch. So each command is one undo
// step by construction, a refusal (a cap, a fault) changes nothing, and a
// command that would change nothing pushes no undo entry.
//
// THE REGION RULE (line_cmd_region): the caret's line, or every line the
// selection touches -- except that a selection ENDING at column 0 of a line does
// not include that line, as in VS Code. Terminators are positional: the region
// stops at its last line's content end, so whether the file ends with a newline
// is never read and never written, and a CRLF file stays CRLF.
//
// THE CAPS: every scan is bounded by LINE_CMD_MAX_BYTES, and a region larger
// than that is refused whole with a notice. A 100 MB single-line file therefore
// costs one capped backward scan and a refusal, never a hang.
package main

import fmt "src:say"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import base "src:base"

// The largest region a line command reads, rewrites and pushes through undo in
// one go on the input thread. SORT_MAX_BYTES' value and reasoning: a deliberate
// command, not a held key, so more than MOVE_LINE_BUDGET, but never an unbounded
// copy of a multi-GB file.
LINE_CMD_MAX_BYTES :: SORT_MAX_BYTES

Line_Result :: enum u8 {
	Ok, // the document changed
	Unchanged, // nothing to do: NO undo entry was pushed
	Too_Big, // the region is over LINE_CMD_MAX_BYTES: refused, nothing changed
	Unresolved, // a line start or end further than the cap away: refused
	Faulted, // the file source refused the read: refused, nothing changed
	No_Comment, // Toggle Line Comment on a type with no line comment token
	No_Line_Below, // Join Lines on the last line
	No_Memory, // refused, nothing changed; notice_tick says it
}

Case_Mode :: enum u8 {
	Upper,
	Lower,
	Title,
}

// One edit in ORIGINAL document coordinates: `del` bytes at `at` became `ins`
// bytes. The list is ascending and non-overlapping; line_map_offset carries a
// caret or a selection end across it.
Line_Edit :: struct {
	at, del, ins: int,
}

// Where offset `p` lands after `edits`. An insertion AT p pushes p past it (a
// caret at a line start ends up after an inserted comment token); a p inside a
// deleted span lands at the span's start (a caret in trimmed whitespace ends at
// the trimmed line's end).
//
// `sticky` keeps a selection's START before an insertion at it, so a selection
// from a line start still starts at that line start after a token goes in there.
line_map_offset :: proc(edits: []Line_Edit, p: int, sticky := false) -> int {
	d := 0
	for e in edits {
		if e.at > p {break}
		if sticky && e.at == p && e.del == 0 {break}
		if e.del > 0 && p < e.at + e.del {return e.at + d}
		d += e.ins - e.del
	}
	return p + d
}

// A line scan that could not resolve: too long, or a read was refused. The
// scanners report both as "not exact"; the note must say which, because "a line
// is too long" is false when the file changed on disk mid-read.
@(private = "file")
line_unresolved :: proc(doc: ^Document) -> Line_Result {
	return .Faulted if base.pt_faulted(&doc.pt) else .Unresolved
}

// The region a line command acts on: [lo, hi) from the first line's start to the
// last line's CONTENT end (terminator excluded), and that terminator's length.
line_cmd_region :: proc(doc: ^Document) -> (lo, hi, term: int, res: Line_Result) {
	sel_lo, sel_hi := doc_sel_range(doc)
	return line_region(doc, sel_lo, sel_hi)
}

// ...of any selection: several carets have several (carets_lines.odin).
line_region :: proc(doc: ^Document, sel_lo, sel_hi: int) -> (lo, hi, term: int, res: Line_Result) {
	l, lo_exact := base.pt_line_start_cap(&doc.pt, sel_lo, LINE_CMD_MAX_BYTES)
	if !lo_exact {return 0, 0, 0, line_unresolved(doc)}
	// Column 0 of the next line is not that line (VS Code's rule).
	end_pos := sel_hi
	if sel_hi > sel_lo && end_pos > l && doc_byte(doc, end_pos - 1) == '\n' {end_pos -= 1}
	last, last_exact := base.pt_line_start_cap(&doc.pt, end_pos, LINE_CMD_MAX_BYTES)
	if !last_exact {return 0, 0, 0, line_unresolved(doc)}
	h, tl, ok := line_span_cap(&doc.pt, last, LINE_CMD_MAX_BYTES)
	if !ok {return 0, 0, 0, line_unresolved(doc)}
	if h - l > LINE_CMD_MAX_BYTES {return 0, 0, 0, .Too_Big}
	return l, h, tl, .Ok
}

// One byte of the buffer (doc.odin's byte_at is file-private).
doc_byte :: proc(doc: ^Document, i: int) -> u8 {
	one: [1]u8
	base.pt_read(&doc.pt, i, one[:])
	return one[0]
}

// pt[lo:hi) on the heap, or .Faulted. Peeked, not taken, like doc_sort_lines: the
// frame's doc_fault_pending recovery still has to see the flag.
@(private = "file")
line_read :: proc(doc: ^Document, lo, hi: int) -> (buf: []u8, res: Line_Result) {
	buf = make([]u8, hi - lo)
	if len(buf) != hi - lo {
		doc.no_memory = true
		return nil, .No_Memory
	}
	if base.pt_read(&doc.pt, lo, buf) != len(buf) || base.pt_faulted(&doc.pt) {
		delete(buf)
		return nil, .Faulted
	}
	return buf, .Ok
}

// The document's own terminator, for a line that has none to copy.
doc_eol_bytes :: proc(doc: ^Document) -> string {return "\r\n" if doc.eol == .CRLF else "\n"}

// One write, one undo step. `edits` (original coordinates, relative to nothing --
// absolute) carry the selection across; `region_lo/hi` are what is replaced.
@(private = "file")
line_write :: proc(doc: ^Document, region_lo, region_hi: int, out: []u8, edits: []Line_Edit) -> Line_Result {
	if edit_mem_failed(doc) {return .No_Memory}
	a, c := doc.anchor, doc.cursor
	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, region_lo, region_hi - region_lo, out)
	if !doc_batch_end(doc, 1) {return .No_Memory}
	// What was on both sides of an edit can be one character now.
	doc.anchor = base.whole_land(&doc.pt, line_map_offset(edits, a, a < c))
	doc.cursor = base.whole_land(&doc.pt, line_map_offset(edits, c, c < a))
	doc.last_edit_at = doc.cursor
	return .Ok
}

// --- Duplicate Line -----------------------------------------------------------

// A copy of the region goes BELOW it, and the selection (or caret) moves onto the
// copy, so pressing it again stacks copies downwards (VS Code's Shift+Alt+Down,
// Sublime's Ctrl+Shift+D). The separator is the region's own terminator, or the
// document's when the region is the unterminated last line -- so a file with no
// final newline still has none.
@(optimization_mode = "favor_size")
doc_duplicate_lines :: proc(doc: ^Document) -> Line_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	lo, hi, term, res := line_cmd_region(doc)
	if res != .Ok {return res}
	if 2 * (hi - lo) > LINE_CMD_MAX_BYTES {return .Too_Big}
	buf, rr := line_read(doc, lo, hi)
	if rr != .Ok {return rr}
	defer delete(buf)
	sep := doc_eol_bytes(doc)
	if term == 2 {sep = "\r\n"} else if term == 1 {sep = "\n"}
	out := make([]u8, len(sep) + len(buf))
	defer delete(out)
	if edit_mem_failed(doc) {return .No_Memory}
	copy(out, sep)
	copy(out[len(sep):], buf)
	a, c := doc.anchor, doc.cursor
	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, hi, 0, out)
	if !doc_batch_end(doc, 1) {return .No_Memory}
	shift := len(out)
	doc.anchor, doc.cursor = a + shift, c + shift
	doc.last_edit_at = doc.cursor
	return .Ok
}

// --- Delete Line --------------------------------------------------------------

// The region's lines and their terminator go. On the unterminated last line the
// terminator BEFORE it goes instead, so the file keeps its "no final newline".
// The caret lands at the start of the line that took the deleted lines' place.
@(optimization_mode = "favor_size")
doc_delete_lines :: proc(doc: ^Document) -> Line_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	lo, hi, term, res := line_cmd_region(doc)
	if res != .Ok {return res}
	from, to := lo, hi + term
	if term == 0 && lo > 0 {
		// The last line: take the break before it.
		from = lo - 2 if lo >= 2 && base.pt_crlf_at(&doc.pt, lo - 2) else lo - 1
	}
	if to <= from {return .Unchanged}
	doc_batch_begin(doc, .Delete)
	doc_replace_range(doc, from, to - from, nil, .Delete)
	if !doc_batch_end(doc, 1) {return .No_Memory}
	at := from
	if from < lo {
		// Landed at the end of the previous line: go to its start.
		s, _ := base.pt_line_start_cap(&doc.pt, from, LINE_CMD_MAX_BYTES)
		at = s
	}
	doc.anchor, doc.cursor = at, at
	doc.last_edit_at = at
	return .Ok
}

// --- Join Lines ---------------------------------------------------------------

@(private = "file")
is_blank_byte :: proc(b: u8) -> bool {return b == ' ' || b == '\t'}

// Every break inside the region, with the next line's leading blanks, becomes one
// space; with no multi-line selection the caret's line joins the line below it.
// No space is added after a line that is empty or already ends in a blank, or
// before a next line that is empty once trimmed. A single join leaves the caret
// at the join; a joined selection stays selected.
doc_join_lines :: proc(doc: ^Document) -> Line_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	lo, hi, term, res := line_cmd_region(doc)
	if res != .Ok {return res}
	// One line in the region: extend it through the next line.
	last := hi
	{
		// Is the region one line? It is when no '\n' lies in [lo, hi).
		nl := false
		buf, rr := line_read(doc, lo, hi)
		if rr != .Ok {return rr}
		for b in buf {if b == '\n' {nl = true;break}}
		delete(buf)
		if !nl {
			if term == 0 {return .No_Line_Below}
			nxt := hi + term
			e, _, ok := line_span_cap(&doc.pt, nxt, LINE_CMD_MAX_BYTES)
			if !ok {return line_unresolved(doc)}
			last = e
		}
	}
	if last - lo > LINE_CMD_MAX_BYTES {return .Too_Big}
	buf, rr := line_read(doc, lo, last)
	if rr != .Ok {return rr}
	defer delete(buf)
	out := make([dynamic]u8, 0, len(buf))
	defer delete(out)
	edits := make([dynamic]Line_Edit, 0, 8, context.temp_allocator)
	i := 0
	for i < len(buf) {
		b := buf[i]
		if b != '\r' && b != '\n' {
			append(&out, b)
			i += 1
			continue
		}
		// A break: \r\n or \n (a lone \r is content).
		brk := 1
		if b == '\r' {
			if i + 1 < len(buf) && buf[i + 1] == '\n' {brk = 2} else {append(&out, b);i += 1;continue}
		}
		j := i + brk
		for j < len(buf) && is_blank_byte(buf[j]) {j += 1}
		prev_blank := len(out) == 0 || is_blank_byte(out[len(out) - 1]) || out[len(out) - 1] == '\n'
		next_empty := j >= len(buf) || buf[j] == '\r' || buf[j] == '\n'
		ins := 0
		if !prev_blank && !next_empty {
			append(&out, ' ')
			ins = 1
		}
		append(&edits, Line_Edit{at = lo + i, del = j - i, ins = ins})
		i = j
	}
	if edit_mem_failed(doc) {return .No_Memory}
	if len(edits) == 0 {return .Unchanged}
	had_sel := doc_has_sel(doc)
	if r := line_write(doc, lo, last, out[:], edits[:]); r != .Ok {return r}
	if !had_sel {
		// The caret goes to the (first) join point.
		p := edits[0].at + edits[0].ins
		p = base.whole_land(&doc.pt, p) // the joined line can begin with an accent
		doc.anchor, doc.cursor = p, p
		doc.last_edit_at = p
	} else {
		doc.anchor, doc.cursor = lo, lo + len(out)
	}
	return .Ok
}

// --- Toggle Line Comment ------------------------------------------------------

// The token for the document's type ("" = none).
doc_line_comment_token :: proc(doc: ^Document) -> string {
	return FILE_TYPES[doc_file_type(doc)].line_comment
}

// Comments every non-blank line of the region at their COMMON indent with
// `token` and one space -- unless every non-blank line is already commented at
// its own indent, in which case the token (and one space after it) comes off
// each. Blank lines are never touched. VS Code's rule, both halves.
@(optimization_mode = "favor_size")
doc_toggle_line_comment :: proc(doc: ^Document) -> Line_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	token := doc_line_comment_token(doc)
	if token == "" {return .No_Comment}
	lo, hi, _, res := line_cmd_region(doc)
	if res != .Ok {return res}
	buf, rr := line_read(doc, lo, hi)
	if rr != .Ok {return rr}
	defer delete(buf)

	// Pass 1: the common indent and whether every non-blank line is commented.
	common := max(int)
	all := true
	any := false
	{
		s := 0
		for s <= len(buf) {
			e := s
			for e < len(buf) && buf[e] != '\n' {e += 1}
			ce := e
			if ce > s && buf[ce - 1] == '\r' {ce -= 1}
			ind := s
			for ind < ce && is_blank_byte(buf[ind]) {ind += 1}
			if ind < ce {
				any = true
				common = min(common, ind - s)
				if !strings.has_prefix(string(buf[ind:ce]), token) {all = false}
			}
			if e >= len(buf) {break}
			s = e + 1
		}
	}
	if !any {return .Unchanged}

	// Pass 2: the edits.
	out := make([dynamic]u8, 0, len(buf) + 64)
	defer delete(out)
	edits := make([dynamic]Line_Edit, 0, 16, context.temp_allocator)
	ins := strings.concatenate({token, " "}, context.temp_allocator)
	prev := 0
	s := 0
	for s <= len(buf) {
		e := s
		for e < len(buf) && buf[e] != '\n' {e += 1}
		ce := e
		if ce > s && buf[ce - 1] == '\r' {ce -= 1}
		ind := s
		for ind < ce && is_blank_byte(buf[ind]) {ind += 1}
		if ind < ce {
			if all {
				n := len(token)
				if ind + n < ce && buf[ind + n] == ' ' {n += 1}
				append(&out, ..buf[prev:ind])
				append(&edits, Line_Edit{at = lo + ind, del = n, ins = 0})
				prev = ind + n
			} else {
				at := s + common
				append(&out, ..buf[prev:at])
				append(&out, ..transmute([]u8)ins)
				append(&edits, Line_Edit{at = lo + at, del = 0, ins = len(ins)})
				prev = at
			}
		}
		if e >= len(buf) {break}
		s = e + 1
	}
	append(&out, ..buf[prev:])
	if edit_mem_failed(doc) {return .No_Memory}
	if len(edits) == 0 {return .Unchanged}
	return line_write(doc, lo, hi, out[:], edits[:])
}

// --- Trim Trailing Whitespace -------------------------------------------------

// Spaces and tabs before each line's terminator go, over the selection's lines,
// or over the whole document with no selection. A CRLF's \r is the terminator,
// not whitespace.
doc_trim_trailing :: proc(doc: ^Document) -> Line_Result {
	if doc == nil || doc.kind != .Text || doc.pt.length == 0 {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	lo, hi: int
	if doc_has_sel(doc) {
		res: Line_Result
		lo, hi, _, res = line_cmd_region(doc)
		if res != .Ok {return res}
	} else {
		lo, hi = 0, doc.pt.length
		if hi > LINE_CMD_MAX_BYTES {return .Too_Big}
	}
	buf, rr := line_read(doc, lo, hi)
	if rr != .Ok {return rr}
	defer delete(buf)
	out := make([dynamic]u8, 0, len(buf))
	defer delete(out)
	edits := make([dynamic]Line_Edit, 0, 16, context.temp_allocator)
	prev := 0
	s := 0
	for s <= len(buf) {
		e := s
		for e < len(buf) && buf[e] != '\n' {e += 1}
		ce := e
		if ce > s && buf[ce - 1] == '\r' && e < len(buf) {ce -= 1}
		t := ce
		for t > s && is_blank_byte(buf[t - 1]) {t -= 1}
		if t < ce {
			append(&out, ..buf[prev:t])
			append(&edits, Line_Edit{at = lo + t, del = ce - t, ins = 0})
			prev = ce
		}
		if e >= len(buf) {break}
		s = e + 1
	}
	append(&out, ..buf[prev:])
	if edit_mem_failed(doc) {return .No_Memory}
	if len(edits) == 0 {return .Unchanged}
	return line_write(doc, lo, hi, out[:], edits[:])
}

// --- Change case --------------------------------------------------------------

// Convert `src` rune by rune through core:unicode's simple mappings. Bytes that
// are not valid UTF-8 are copied untouched; a rune whose mapping is itself (or
// that core:unicode cannot map) is copied as its own bytes.
case_convert :: proc(src: []u8, mode: Case_Mode, allocator := context.allocator) -> []u8 {
	out := make([dynamic]u8, 0, len(src) + len(src) / 8 + 4, allocator)
	in_word := false
	i := 0
	for i < len(src) {
		ch := base.char_at(src[i:])
		r, n := ch.r, ch.size
		if ch.bad {
			append(&out, ..src[i:i + n])
			i += n
			in_word = false
			continue
		}
		m := r
		switch mode {
		case .Upper:
			m = unicode.to_upper(r)
		case .Lower:
			m = unicode.to_lower(r)
		case .Title:
			letter := unicode.is_letter(r) || unicode.is_digit(r) || r == '\'' || r == '’'
			if letter && !in_word {
				// core:unicode's title table holds only the digraphs (ǅ and kin);
				// everything else title-cases as upper.
				m = unicode.to_title(r)
				if m == r {m = unicode.to_upper(r)}
			} else if letter {m = unicode.to_lower(r)}
			in_word = letter
		}
		if m == r {
			append(&out, ..src[i:i + n])
		} else {
			b, bn := utf8.encode_rune(m)
			append(&out, ..b[:bn])
		}
		i += n
	}
	return out[:]
}

// The selection, or with none the word at the caret, in `mode`. The selection
// stays selected over the converted text.
doc_change_case :: proc(doc: ^Document, mode: Case_Mode) -> Line_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	lo, hi := doc_sel_range(doc)
	if lo == hi {
		ws, we, ok := word_range_at(doc, doc.cursor)
		if !ok {return .Unchanged}
		lo, hi = ws, we
	}
	if hi - lo > LINE_CMD_MAX_BYTES {return .Too_Big}
	buf, rr := line_read(doc, lo, hi)
	if rr != .Ok {return rr}
	defer delete(buf)
	out := case_convert(buf, mode)
	defer delete(out)
	if edit_mem_failed(doc) {return .No_Memory}
	if string(out) == string(buf) {return .Unchanged}
	forward := doc.anchor <= doc.cursor
	had_sel := doc_has_sel(doc)
	caret := doc.cursor
	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, lo, hi - lo, out)
	if !doc_batch_end(doc, 1) {return .No_Memory}
	if had_sel {
		if forward {doc.anchor, doc.cursor = lo, lo + len(out)} else {doc.anchor, doc.cursor = lo + len(out), lo}
	} else {
		// The word changed under a bare caret: keep the caret where it was in it. Not at the same
		// byte: a letter can have become longer (ß and ẞ).
		head := case_convert(buf[:clamp(caret - lo, 0, len(buf))], mode)
		p := base.whole_land(&doc.pt, lo + len(head))
		delete(head)
		doc.anchor, doc.cursor = p, p
	}
	doc.last_edit_at = doc.cursor
	return .Ok
}

// --- The dispatch half (notes) -------------------------------------------------

// The status note for a line command's result, "" for none. `what` names the
// command in the note, as sort_lines_dispatch does.
line_result_note :: proc(doc: ^Document, r: Line_Result, what: string) -> string {
	switch r {
	case .Ok, .No_Memory:
	case .Unchanged:
		return fmt.tprintf("%s: nothing to change.", what)
	case .Too_Big:
		return fmt.tprintf("%s was not done. The text is over the %d MB limit.", what, LINE_CMD_MAX_BYTES / (1024 * 1024))
	case .Unresolved:
		return fmt.tprintf("%s is not available here. A line is too long to scan.", what)
	case .Faulted:
		return fmt.tprintf("%s was not done. The file changed on disk while it was read.", what)
	case .No_Comment:
		return fmt.tprintf("No line comment for %s.", FILE_TYPES[doc_file_type(doc)].name)
	case .No_Line_Below:
		return "Nothing to join. There is no line below."
	}
	return ""
}
