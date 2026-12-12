// Layer: program -- log error rows (UI spec §8; Hearth batch 9c).
//
// In the Log file type, a line whose level token is ERROR, FATAL or CRITICAL
// gets a full-width Log_Error_Row tint under the text and the selection, and
// that token is drawn in Danger.
//
// "Its level token" has ONE definition, base.log_error_level: the first level
// word lex_log finds on the line, and whether it is one of the three. The tint
// (log_error_rects) and the token's colour (highlight_row_spans) both ask it,
// so a line cannot be tinted for a word that is not coloured, or the reverse.
//
// Every visual row of a wrapped line is tinted: the unit is the line.
//
// NOT BUILT: the spec's weight 700 on the token. The editor's grid has one
// weight per face (a bold face has other advances, and the grid is what makes
// the caret arithmetic O(1)).
package main

import base "src:base"
import plat "src:platform"

// The level sits at the head of a log line (after a timestamp, a thread, a
// logger). The line's first LOG_LEVEL_SCAN bytes are read and no more; a level
// word past them tints nothing. That is a decision, not a truncation that
// answers wrongly: "no tint" is what a line with no level gets too.
LOG_LEVEL_SCAN :: 256

// Does the log line starting at `line_start` carry an error level?
log_line_is_error :: proc(doc: ^Document, line_start: int) -> bool {
	buf: [LOG_LEVEL_SCAN]u8
	n := base.pt_read(&doc.pt, line_start, buf[:min(len(buf), doc.pt.length - line_start)])
	// Stop at the line's end: the bytes after it are the next line's.
	for i in 0 ..< n {
		if buf[i] == '\n' {
			n = i
			break
		}
	}
	_, _, ok := base.log_error_level(buf[:n])
	return ok
}

// Is this a document whose rows can be error rows?
log_rows_on :: proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && doc.file_type == .Log && !doc.table && doc.md_mode == .Off
}

// One quad per visible row of an error line, from x = 0 to `width` (the editor
// pane's right edge). Returns the count written to `out`.
log_error_rects :: proc(doc: ^Document, t: ^plat.Text, px, width: f32, rows: int, out: []plat.Quad) -> (n: int) {
	if !log_rows_on(doc) {return}
	col := g_theme[.Log_Error_Row]
	lh := line_height(px)
	it := visible_begin(doc, t, rows)
	// The line the previous row belonged to, so a wrapped line is read once.
	// The row's logical line start is the iterator's own (Visible_Iter.line_st:
	// the wrap producer's origin for the row), not a second walk back from here.
	last_ls, cur_err := -1, false
	for n < len(out) {
		row, _, _, _, _, _, ok := visible_next(&it)
		if !ok {break}
		if it.kind == .Gap {continue}
		if it.line_st != last_ls {
			last_ls = it.line_st
			cur_err = log_line_is_error(doc, last_ls)
		}
		if cur_err {
			out[n] = {pos = {0, row_rect_y(px, row)}, size = {max(0, width), lh}, color = col}
			n += 1
		}
	}
	return
}
