// Layer: program — Unwrap Selected Lines and Reflow Paragraph at Wrap Column.
//
// the UI design 7's palette mockup lists both by name and neither existed. They are one
// operation with two settings of the same dial: unwrap joins a paragraph's lines
// into one, reflow joins them and then breaks the result at a column.
//
// THE COLUMN IS A SETTING, NOT THE VIEW. An earlier change removed the editor's 100-column wrap
// cap so wrap follows the window — which makes the window a bad target for an
// EDIT: the same paragraph would reflow differently after a resize, and the
// command would not be repeatable. `reflow_col` (settings.odin, default 80) gives
// it a stable number the user can see and change. The owner's call, 2026-08-06.
package main

import fmt "src:say"
import base "src:base"
import plat "src:platform"

REFLOW_COL_DEFAULT :: 80
REFLOW_COL_MIN :: 20
REFLOW_COL_MAX :: 200

// Same shape as tab_width_normalize: one reading of the value, shared by the
// loader and the saver, so a 0 (or a settings.txt from a build that predates this
// setting, which has no such line) means the default in both directions rather
// than a paragraph reflowed onto one column.
reflow_col_normalize :: proc(n: int) -> int {
	if n <= 0 {return REFLOW_COL_DEFAULT}
	return clamp(n, REFLOW_COL_MIN, REFLOW_COL_MAX)
}

// The same byte ceiling the sort commands use, and for the same reason: the whole
// region is read into one buffer, rewritten, and written back as a single edit, so
// the cost is bounded by refusing rather than by streaming.
REFLOW_MAX_BYTES :: SORT_MAX_BYTES

Reflow_Result :: enum u8 {
	Ok,
	Unchanged, // nothing to join or break; no undo entry pushed
	No_Paragraph, // the caret is on a blank line and nothing is selected
	Too_Big,
	Unresolved, // a line runs longer than the scan can resolve
	Faulted, // the file changed on disk mid-read
	No_Memory, // refused, nothing changed; notice_tick says it
}

// Does this line START a block, rather than continue the one above?
//
// DELIBERATELY NOT md_para_bounds, and this is the one design call in the file
// worth arguing. That proc answers the PREVIEW's question: it works from a byte
// position, carries RENDER_LINE_CAP budget guards, reports `capped`, and resolves
// setext underlines and lazy continuation because CommonMark says a rendered
// paragraph swallows them. This is an EDIT over a region already read into a
// buffer, and it needs the opposite bias: never silently merge two things the user
// sees as separate. A lazy-continuation line under a list item renders as part of
// that item and is still, on screen, its own line that someone may have meant to
// keep.
//
// So: a blank line ends a paragraph, and any line whose own leading marker starts
// something ends it too. Reflowing one list item leaves the next alone; reflowing
// a paragraph under a heading does not eat the heading.
@(private = "file")
reflow_block_start :: proc(line: string) -> bool {
	i := 0
	for i < len(line) && (line[i] == ' ' || line[i] == '\t') {i += 1}
	if i >= len(line) {return true} // blank (or whitespace-only): ends the run
	// Four spaces or a tab of indent is an indented code block in every markdown
	// dialect, and in plain text it is a deliberate hang. Either way, not prose to
	// be rewrapped.
	if i >= 4 || (i > 0 && line[0] == '\t') {return true}
	c := line[i]
	switch c {
	case '#', '>', '=', '-', '*', '+', '|', '`', '~', '_':
		// `-`, `*`, `+` are bullets AND thematic breaks AND (for `-`/`=`) setext
		// underlines; `|` is a table row; backtick/tilde a fence; `_` a break.
		// Every one of them means "this line is structural", which is the only
		// question being asked here.
		return true
	}
	// `1. ` / `1) ` — an ordered list item.
	j := i
	for j < len(line) && line[j] >= '0' && line[j] <= '9' {j += 1}
	if j > i && j < len(line) && (line[j] == '.' || line[j] == ')') {return true}
	return false
}

// The leading whitespace of a line, as a slice of it. Reflow gives every line it
// produces the FIRST line's indent, so an indented paragraph stays indented
// instead of being flattened to column 0.
@(private = "file")
reflow_indent :: proc(line: string) -> string {
	i := 0
	for i < len(line) && (line[i] == ' ' || line[i] == '\t') {i += 1}
	return line[:i]
}

// One line of the region: its content, and the terminator that followed it.
//
// The terminator is carried WITH the line, byte for byte, because reflow is the
// one rewrite that both keeps lines (copy-through) and invents them (breaking at
// the column), and the two need different answers about line endings (audit
// 2026-12-09, 07-05: every rewritten paragraph in a CRLF file came back LF):
//
//   - a copied-through line gets its own terminator back;
//   - a reflowed run ends with the terminator of its LAST line, so the seam with
//     whatever follows is exactly what it was;
//   - a break reflow invents takes the run's first terminator (reflow_break).
//
// The region's last line has term == "": the region ends at that line's content
// end (line_span_cap), so its terminator is outside the edit and never touched.
@(private = "file")
Reflow_Line :: struct {
	text: string,
	term: string,
}

// Split `buf` at every '\n'. A '\r' directly before the '\n' is part of the
// terminator, not the content; a '\r' anywhere else (a lone-CR file, which the
// piece table does not treat as a line break) is content and is preserved.
@(private = "file")
reflow_split :: proc(buf: []u8, out: ^[dynamic]Reflow_Line) {
	start := 0
	for i := 0; i < len(buf); i += 1 {
		if buf[i] != '\n' {continue}
		end := i
		term := "\n"
		if end > start && buf[end - 1] == '\r' {
			end -= 1
			term = "\r\n"
		}
		append(out, Reflow_Line{text = string(buf[start:end]), term = term})
		start = i + 1
	}
	append(out, Reflow_Line{text = string(buf[start:]), term = ""})
}

// The terminator for a break reflow invents inside a run: the run's own first
// terminator, so a CRLF paragraph is broken with CRLF. A run that is the region's
// single last line has none to copy and falls back to the document's style.
@(private = "file")
reflow_break :: proc(run: []Reflow_Line, eol: base.Line_Ending) -> string {
	for ln in run {if ln.term != "" {return ln.term}}
	return "\r\n" if eol == .CRLF else "\n"
}

// Trim the trailing spaces and tabs the join would otherwise double up.
//
// NOT '\r' any more. It used to strip it here, which was this file's whole CRLF
// story: the '\r' was dropped and every line rejoined with a bare '\n'. A CRLF
// terminator is now split off by reflow_split before anything sees the line, so
// a '\r' that reaches this proc is a lone CR -- content, as far as the piece
// table is concerned -- and is kept.
@(private = "file")
reflow_trim :: proc(s: string) -> string {
	e := len(s)
	for e > 0 && (s[e - 1] == ' ' || s[e - 1] == '\t') {e -= 1}
	return s[:e]
}

// Join a run of lines into words separated by single spaces, then optionally break
// at `cols` cells. `cols <= 0` means unwrap: one line, no breaking.
//
// Measured in CELLS via plat.text_cells, not bytes and not runes: a reflow column
// is a visual width, and a document with CJK or emoji in it would otherwise wrap
// at roughly half the requested column. This is the only reason the operation
// needs a ^plat.Text at all.
@(private = "file")
reflow_join :: proc(t: ^plat.Text, lines: []Reflow_Line, indent: string, cols: int, brk: string, out: ^[dynamic]u8) {
	ind_cells := 0
	if t != nil {ind_cells = plat.text_cells(t, transmute([]u8)indent, 0)}
	append(out, ..transmute([]u8)indent)
	line_cells := ind_cells
	first := true
	for ln in lines {
		s := reflow_trim(ln.text)
		// Words, split on runs of spaces and tabs.
		i := 0
		for i < len(s) {
			for i < len(s) && (s[i] == ' ' || s[i] == '\t') {i += 1}
			if i >= len(s) {break}
			j := i
			for j < len(s) && s[j] != ' ' && s[j] != '\t' {j += 1}
			word := s[i:j]
			i = j
			wc := len(word)
			if t != nil {wc = plat.text_cells(t, transmute([]u8)word, 0)}
			if first {
				append(out, ..transmute([]u8)word)
				line_cells += wc
				first = false
				continue
			}
			// The break decision, and NO GUARD AGAINST AN OVER-LONG WORD, because
			// none is reachable. This carried `&& line_cells > ind_cells`, with a
			// comment claiming it stopped a word wider than the column from breaking
			// onto an empty line forever. Deleting it left every assertion green --
			// and the reason is structural, not a gap in the test: the word is
			// appended AFTER this branch unconditionally, so a continuation line
			// always holds at least one word by the time the next word is checked,
			// and `line_cells > ind_cells` is invariantly true here. A dead check, of
			// the shape the project notes lists among the defects that got through
			// plan review. The sabotage found it; reasoning is what put it there.
			//
			// An over-long word therefore overhangs the column, which is what every
			// reflow implementation does and what the user wants for a URL. There is
			// no loop to guard against either way: `i` advances over the word.
			if cols > 0 && line_cells + 1 + wc > cols {
				append(out, ..transmute([]u8)brk)
				append(out, ..transmute([]u8)indent)
				line_cells = ind_cells
			} else {
				append(out, ' ')
				line_cells += 1
			}
			append(out, ..transmute([]u8)word)
			line_cells += wc
		}
	}
}

// See line_unresolved (linecmd.odin): a refused read is .Faulted, not "too long".
@(private = "file")
reflow_unresolved :: proc(doc: ^Document) -> Reflow_Result {
	return .Faulted if base.pt_faulted(&doc.pt) else .Unresolved
}

// Unwrap (cols <= 0) or reflow (cols > 0) the paragraph at the caret, or every
// paragraph the selection touches.
//
// One doc_replace_range for the whole region, so the operation is ONE undo entry
// however many paragraphs it rewrites -- the property doc_sort_lines' own comment
// identifies as coming from the single write rather than from the batch pair.
doc_reflow :: proc(doc: ^Document, t: ^plat.Text, cols: int) -> Reflow_Result {
	if doc == nil || doc.kind != .Text {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()
	// An empty document has no paragraph to be "already like that".
	if doc.pt.length == 0 {return .No_Paragraph}

	sel_lo, sel_hi := doc_sel_range(doc)
	if !doc_has_sel(doc) {sel_lo, sel_hi = doc.cursor, doc.cursor}

	// Line-align the region, exactly as doc_sort_lines does.
	lo, lo_exact := base.pt_line_start_cap(&doc.pt, sel_lo, REFLOW_MAX_BYTES)
	if !lo_exact {return reflow_unresolved(doc)}
	end_pos := sel_hi
	{
		// byte_at is file-private to doc.odin and this is its only use here, so the
		// one byte is read directly rather than widening that helper too.
		one: [1]u8
		if end_pos > lo && end_pos > 0 && base.pt_read(&doc.pt, end_pos - 1, one[:]) == 1 && one[0] == '\n' {
			end_pos -= 1
		}
	}
	last_start, last_exact := base.pt_line_start_cap(&doc.pt, end_pos, REFLOW_MAX_BYTES)
	if !last_exact {return reflow_unresolved(doc)}
	// `hi` is the last line's CONTENT end: a CRLF line's '\r' is terminator, not
	// content (line_span_cap), and `hi_term` is how many bytes that terminator is.
	hi, hi_term, span_ok := line_span_cap(&doc.pt, last_start, REFLOW_MAX_BYTES)
	if !span_ok {return reflow_unresolved(doc)}

	// The caret's own line, when it is blank or structural, is not "in a
	// paragraph" and must not grow into its neighbors: the walk below asks only
	// whether the NEXT line starts a block, so from a blank line between two
	// paragraphs it used to take in both and rewrite them.
	// Answered as No_Paragraph rather than by acting on the line alone: a
	// whitespace-only line would otherwise be "reflowed" into an empty one, an
	// edit the user never asked for.
	if !doc_has_sel(doc) {
		own := make([]u8, hi - lo, context.temp_allocator)
		if edit_mem_failed(doc) {return .No_Memory}
		if base.pt_read(&doc.pt, lo, own) != len(own) {return .Faulted}
		if reflow_block_start(string(own)) {return .No_Paragraph}
	}

	// WITH NO SELECTION, GROW THE REGION TO THE WHOLE PARAGRAPH (the owner, 2026-08-06:
	// "the paragraph at the caret"). Bounded by REFLOW_MAX_BYTES in both
	// directions, so a caret inside a 40 MB single-line file refuses rather than
	// walking it.
	if !doc_has_sel(doc) {
		for lo > 0 {
			ps, pe := base.pt_line_start_cap(&doc.pt, lo - 1, REFLOW_MAX_BYTES)
			if !pe {return reflow_unresolved(doc)}
			pl, _, pok := line_span_cap(&doc.pt, ps, REFLOW_MAX_BYTES)
			if !pok {return reflow_unresolved(doc)}
			prev := make([]u8, pl - ps, context.temp_allocator)
			if base.pt_read(&doc.pt, ps, prev) != len(prev) {return .Faulted}
			if reflow_block_start(string(prev)) {break}
			lo = ps
			if hi - lo > REFLOW_MAX_BYTES {return .Too_Big}
		}
		// Past the terminator by ITS length. This was `hi + 1`, which for a CRLF
		// line lands on the '\n' -- line_span_cap from there reports content end
		// `ns - 1`, and `make` was handed a length of -1: Reflow and Unwrap crashed
		// the editor on the first CRLF paragraph with a line after it. hi_term == 0 is the document's last line.
		for hi_term > 0 {
			ns := hi + hi_term
			nl, nterm, nok := line_span_cap(&doc.pt, ns, REFLOW_MAX_BYTES)
			if !nok {return reflow_unresolved(doc)}
			next := make([]u8, nl - ns, context.temp_allocator)
			if base.pt_read(&doc.pt, ns, next) != len(next) {return .Faulted}
			if reflow_block_start(string(next)) {break}
			hi, hi_term = nl, nterm
			if hi - lo > REFLOW_MAX_BYTES {return .Too_Big}
		}
	}

	if hi <= lo {return .No_Paragraph}
	if hi - lo > REFLOW_MAX_BYTES {return .Too_Big}

	buf := make([]u8, hi - lo)
	defer delete(buf)
	// The same refusal doc_sort_lines carries, for the same reason: a faulted read
	// out of a file-backed original leaves the tail ZEROED, and this proc would write
	// those NULs back as a real edit.
	if edit_mem_failed(doc) {return .No_Memory} // the loops above too: a paragraph found by a short read is a wrong one
	if base.pt_read(&doc.pt, lo, buf) != len(buf) || base.pt_faulted(&doc.pt) {return .Faulted}

	// Split into lines, then into runs at every block start. Every line carries
	// its terminator (Reflow_Line), and every line or run is emitted followed by
	// the terminator it came with -- the region's last has "" -- so the output
	// has exactly the input's line endings wherever a line survives.
	lines := make([dynamic]Reflow_Line, 0, 64, context.temp_allocator)
	reflow_split(buf, &lines)

	out := make([dynamic]u8, 0, len(buf))
	defer delete(out)
	run := make([dynamic]Reflow_Line, 0, 32, context.temp_allocator)
	flush :: proc(t: ^plat.Text, run: ^[dynamic]Reflow_Line, cols: int, eol: base.Line_Ending, out: ^[dynamic]u8) {
		if len(run) == 0 {return}
		reflow_join(t, run[:], reflow_indent(run[0].text), cols, reflow_break(run[:], eol), out)
		append(out, ..transmute([]u8)run[len(run) - 1].term)
		clear(run)
	}
	for ln in lines {
		if reflow_block_start(ln.text) {
			// A structural or blank line ends the run and is COPIED THROUGH
			// UNCHANGED. That is what keeps a selection spanning a list, a heading
			// and two paragraphs from being flattened into one block: only the prose
			// runs between them are rewritten.
			flush(t, &run, cols, doc.eol, &out)
			append(&out, ..transmute([]u8)reflow_trim(ln.text))
			append(&out, ..transmute([]u8)ln.term)
			continue
		}
		append(&run, ln)
	}
	flush(t, &run, cols, doc.eol, &out)

	if edit_mem_failed(doc) {return .No_Memory}
	// Checked BEFORE doc_batch_begin, whose push_undo would otherwise mark the
	// document modified and push an entry restoring the state it is already in.
	if len(out) == len(buf) {
		same := true
		for b, i in out {
			if buf[i] != b {
				same = false
				break
			}
		}
		if same {return .Unchanged}
	}

	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, lo, hi - lo, out[:]) // a COUNT, not an end offset
	if !doc_batch_end(doc, 1) {return .No_Memory} // one write, so one undo entry
	// The caret lands at the end of what was rewritten, and the selection is
	// dropped: the old range's offsets do not survive a rewrite that changes the
	// region's length, and leaving an anchor pointing into moved bytes is the
	// stale-index shape the project notes calls Shape B.
	doc.cursor = min(lo + len(out), doc.pt.length)
	doc.anchor = doc.cursor
	return .Ok
}

// The one place both commands report from, so their refusals cannot drift apart.
@(optimization_mode = "favor_size")
reflow_dispatch :: proc(app: ^App, doc: ^Document, t: ^plat.Text, cols: int) {
	what := "Reflow" if cols > 0 else "Unwrap"
	// A rectangle is a COLUMN and these commands only speak paragraphs -- the same
	// refusal sort_lines_dispatch makes, and for the same reason: "reflow the
	// rectangle" has two honest readings and principle 3's answer is to offer
	// neither. Left live, so a refusal does not also destroy the gesture.
	if doc != nil && block_active(doc) {
		app_note(app, fmt.tprintf("%s does not work on a column selection. Press Escape first.", what))
		return
	}
	switch doc_reflow(doc, t, cols) {
	case .Ok, .No_Memory:
	// Visibly changed; a note would be noise.
	case .Unchanged:
		if doc != nil && doc.kind == .Text {
			app_note(app, fmt.tprintf("%s: nothing to change. The paragraph is already like that.", what))
		}
	case .No_Paragraph:
		app_note(app, fmt.tprintf("%s: nothing to change. The caret is not in a paragraph.", what))
	case .Too_Big:
		app_note(app, fmt.tprintf("%s was not done. The text is over the %d MB limit.", what, REFLOW_MAX_BYTES / (1024 * 1024)))
	case .Unresolved:
		app_note(app, fmt.tprintf("%s is not available here. A line is too long to scan.", what))
	case .Faulted:
		app_note(app, fmt.tprintf("%s was not done. The file changed on disk while it was read.", what))
	}
}
