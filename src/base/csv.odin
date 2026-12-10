// Layer: base (pure) -- the ONE CSV grammar.
//
// Every consumer of a delimited line -- the grid's draw, its column widths, the
// sort, the filter, the header band and the cell editor -- reads fields through
// csv_next_field. There used to be two grammars, and that was the bug: the cell's
// VALUE came from one parser (quotes open only at a field's first byte) and its
// BYTE RANGE from another (a quote anywhere toggled quoting), so on a line like
// `5" pipe,steel,3` the two disagreed about where fields end, and clicking a
// cell and clicking away replaced the whole rest of the row with that one cell
// (2026-12-09 audit, 11-table-ui T-01). Value and span now come out of the same
// walk, so they cannot disagree by construction.
//
// Here rather than in program/table.odin so `odin test src\base` reaches it.
//
// THE GRAMMAR (unchanged from the grid's old csv_fields, which is what was drawn):
//   - A `"` opens a quoted field ONLY as the field's first byte. Anywhere else it
//     is an ordinary byte: `5" pipe` is a five-byte unquoted value.
//   - Inside a quoted field `""` is a literal quote and a lone `"` closes it.
//   - Bytes after the closing quote and before the delimiter (`"b"x`) are KEPT:
//     the value is the unquoted body followed by those raw bytes. The old parser
//     dropped them, and nothing in a cell may be hidden -- a byte the grid does
//     not show is a byte the user cannot know an edit will rewrite.
//   - A quote still open at the end of the line marks the field `open`: the
//     record continues on the next physical line, which the grid does not model.
//   - A trailing delimiter means a final EMPTY field, and an empty line is one
//     empty field.
//
// `line` excludes its terminator. A trailing '\r' is the CALLER's to strip (every
// caller reads the line through the same `if buf[n-1] == '\r'` trim); here it is
// an ordinary byte, so the raw spans always tile the line exactly.
package base

Csv_Field :: struct {
	s, e:     int, // raw span in the record, quotes included, delimiter excluded
	quoted:   bool, // first byte was '"'
	open:     bool, // quote still open at end of input: the record continues on the next physical line
	trailing: bool, // bytes after the closing quote before the delimiter ("b"x)
}

// The next field of `line` starting at pos^, and advance pos^ past its delimiter.
// Start with pos^ = 0 and call until ok is false. ALLOCATION-FREE: the sort calls
// this once per field per row at TABLE_SORT_MAX rows.
//
// Concatenating line[f.s:f.e] over every field with `delim` between them
// reproduces `line` byte for byte -- the property csv_test.odin checks on random
// input, and the one the cell editor's splice depends on.
csv_next_field :: proc(line: string, delim: u8, pos: ^int) -> (f: Csv_Field, ok: bool) {
	n := len(line)
	i := pos^
	// pos == n is a real field: the empty one after a trailing delimiter (or the
	// whole of an empty line). Only past n is the line exhausted.
	if i < 0 || i > n {return}
	f.s = i
	if i < n && line[i] == '"' {
		f.quoted = true
		i += 1
		closed := false
		for i < n {
			if line[i] == '"' {
				if i + 1 < n && line[i + 1] == '"' {i += 2;continue}
				i += 1
				closed = true
				break
			}
			i += 1
		}
		f.open = !closed
		if closed && i < n && line[i] != delim {f.trailing = true}
		for i < n && line[i] != delim {i += 1}
	} else {
		for i < n && line[i] != delim {i += 1}
	}
	f.e = i
	pos^ = i + 1 // past the delimiter; past n when this was the last field
	ok = true
	return
}

// The cell's value: the raw span for an unquoted field (aliasing `line`, no
// allocation), else the unquoted body with "" unescaped plus any trailing bytes.
csv_field_value :: proc(line: string, f: Csv_Field, allocator := context.temp_allocator) -> string {
	if !f.quoted {return line[f.s:f.e]}
	// A quoted value is never longer than its raw span.
	out := make([]u8, f.e - f.s, allocator)
	return csv_field_value_into(line, f, out)
}

// The same value written into `out`, for the sort and the filter, which must not
// allocate per row. Truncated at len(out); a buffer as long as the line always
// holds the whole value.
csv_field_value_into :: proc(line: string, f: Csv_Field, out: []u8) -> string {
	w := 0
	if !f.quoted {
		w = min(f.e - f.s, len(out))
		copy(out[:w], line[f.s:f.s + w])
		return string(out[:w])
	}
	i := f.s + 1
	for i < f.e {
		c := line[i]
		if c == '"' {
			if i + 1 < f.e && line[i + 1] == '"' {
				if w < len(out) {out[w] = '"';w += 1}
				i += 2
				continue
			}
			i += 1 // the closing quote; what follows it up to f.e is trailing data
			break
		}
		if w < len(out) {out[w] = c;w += 1}
		i += 1
	}
	for i < f.e {
		if w < len(out) {out[w] = line[i];w += 1}
		i += 1
	}
	return string(out[:w])
}
