// Layer: base (pure) -- a block of cells as text, the way spreadsheets put it on the
// clipboard: a tab between two cells of a row, a line break between two rows. A cell
// that would be read as something else is in quotes, and "" is a quote inside them.
//
// Not base/csv.odin: a cell there never leaves its line, and here one can.
package base

import "core:strings"

// Does `cell` need quotes to come back as it is? A quote that is not the first
// character stays as it is, as Excel writes it.
clip_cell_quoted :: proc(cell: string) -> bool {
	if len(cell) > 0 && cell[0] == '"' {return true}
	for i in 0 ..< len(cell) {
		if cell[i] == '\t' || cell[i] == '\n' || cell[i] == '\r' {return true}
	}
	return false
}

clip_cell_write :: proc(sb: ^strings.Builder, cell: string) {
	if !clip_cell_quoted(cell) {
		strings.write_string(sb, cell)
		return
	}
	strings.write_byte(sb, '"')
	for i in 0 ..< len(cell) {
		if cell[i] == '"' {strings.write_byte(sb, '"')}
		strings.write_byte(sb, cell[i])
	}
	strings.write_byte(sb, '"')
}

// The next cell of `s` from pos^. `row_end`: it is the last one of its row. Not ok at
// the end of the text; one line break at the very end begins no row.
//
// Quotes count only when they close right before a tab, a line break or the end.
// Otherwise they are text: `"Alien" (1979)`, or a quote that somebody forgot, which
// must not swallow every row after it.
clip_cell_next :: proc(s: string, pos: ^int, allocator := context.temp_allocator) -> (cell: string, row_end, ok: bool) {
	i := pos^
	if i > len(s) {return}
	if i < len(s) && s[i] == '"' {
		k := i + 1
		doubled := false
		for k < len(s) {
			if s[k] != '"' {k += 1;continue}
			if k + 1 < len(s) && s[k + 1] == '"' {doubled = true;k += 2;continue}
			break
		}
		if k < len(s) {
			if end, brk := clip_cell_end(s, k + 1); end {
				cell = s[i + 1:k]
				if doubled {cell, _ = strings.replace_all(cell, `""`, `"`, allocator)}
				row_end, ok = clip_step(s, k + 1, brk, pos), true
				return
			}
		}
	}
	k := i
	for k < len(s) && s[k] != '\t' && s[k] != '\n' && s[k] != '\r' {k += 1}
	_, brk := clip_cell_end(s, k)
	return s[i:k], clip_step(s, k, brk, pos), true
}

// Is `at` the end of a cell, and how long is the line break there (0: a tab, or the end)?
@(private = "file")
clip_cell_end :: proc(s: string, at: int) -> (end: bool, brk: int) {
	if at >= len(s) || s[at] == '\t' {return true, 0}
	if s[at] == '\n' {return true, 1}
	if s[at] == '\r' {return true, 2 if at + 1 < len(s) && s[at + 1] == '\n' else 1}
	return false, 0
}

@(private = "file")
clip_step :: proc(s: string, at, brk: int, pos: ^int) -> (row_end: bool) {
	if at >= len(s) || at + brk == len(s) && brk > 0 {
		pos^ = len(s) + 1
		return true
	}
	pos^ = at + max(brk, 1)
	return brk > 0
}
