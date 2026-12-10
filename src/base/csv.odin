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
	// The field began INSIDE a quote opened on an earlier physical line (the caller
	// passed `in_quote`): there is no opening quote in this span, and its body runs
	// from f.s. Only ever true of a line's first field.
	cont:     bool,
}

// The next field of `line` starting at pos^, and advance pos^ past its delimiter.
// Start with pos^ = 0 and call until ok is false. ALLOCATION-FREE: the sort calls
// this once per field per row at TABLE_SORT_MAX rows.
//
// `in_quote` is the STATE THE LINE STARTS IN, and it means something only on the
// first call for a line: true says an earlier physical line left a quoted field
// open, so this field's body is already inside the quote (see Csv_Field.cont).
// A line's open-quote state is a function of every byte before it in the file, so
// only a caller that has carried the state from the file's start may pass it --
// csv_line_ends_in_quote below is the reference definition of that carry, and
// csv_scan is the streaming form the grid uses.
//
// Concatenating line[f.s:f.e] over every field with `delim` between them
// reproduces `line` byte for byte -- the property csv_test.odin checks on random
// input, and the one the cell editor's splice depends on.
csv_next_field :: proc(line: string, delim: u8, pos: ^int, in_quote := false) -> (f: Csv_Field, ok: bool) {
	n := len(line)
	i := pos^
	// pos == n is a real field: the empty one after a trailing delimiter (or the
	// whole of an empty line). Only past n is the line exhausted.
	if i < 0 || i > n {return}
	f.s = i
	body := in_quote
	f.cont = in_quote
	if !body && i < n && line[i] == '"' {
		f.quoted = true
		i += 1
		body = true
	}
	if body {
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
	}
	for i < n && line[i] != delim {i += 1}
	f.e = i
	pos^ = i + 1 // past the delimiter; past n when this was the last field
	ok = true
	return
}

// Does `line` END inside an open quote, given the state it STARTED in? The
// reference definition of the multi-line record: line k+1 begins inside a quote
// exactly when this is true of line k, carried from line 0 with in_quote = false.
// Built on csv_next_field so it is the grid's own grammar and not a second one;
// csv_scan is checked against it (csv_test.odin's property test).
csv_line_ends_in_quote :: proc(line: string, delim: u8, in_quote: bool) -> bool {
	pos := 0
	last: Csv_Field
	first := true
	for {
		f, ok := csv_next_field(line, delim, &pos, in_quote && first)
		if !ok {break}
		first = false
		last = f
	}
	return last.open
}

// THE STREAMING FORM of the same carry, for a whole buffer read in chunks: the
// state after any byte prefix, so a scan can stop at any offset and resume there.
// The grid caches these (table.odin, Table_Quote_Scan) to answer "does the row at
// this offset begin inside a multi-line record?" without re-reading the file from
// byte 0 per click.
//
// It is a SECOND ENCODING of the quote rules, and that is a debt stated rather
// than hidden: the two-parser disagreement is exactly what T-01 was. It exists
// because csv_next_field needs a whole line in memory and a line can be any
// length, while this needs one byte at a time. What keeps the two from drifting
// is csv_test.odin's property test, which compares this state at every line start
// of random multi-line input against csv_line_ends_in_quote carried line by line,
// and against itself resumed from random chunk boundaries.
Csv_Scan :: enum u8 {
	Field_Start, // at a field's first byte, outside any quote (zero: the file's start)
	Unquoted, // mid-field, outside any quote -- including after a closed quote's trailing bytes
	Quoted, // inside a quoted body
	Quote_Seen, // inside a quoted body, just past a '"' that is either a close or half of ""
}

// Advance `st` over `data`. Pure and allocation-free; resumable at any byte.
csv_scan :: proc(st: Csv_Scan, data: []u8, delim: u8) -> Csv_Scan {
	s := st
	i, n := 0, len(data)
	for i < n {
		switch s {
		case .Quoted:
			for i < n && data[i] != '"' {i += 1}
			if i < n {s = .Quote_Seen;i += 1}
		case .Quote_Seen:
			c := data[i]
			i += 1
			if c == '"' {s = .Quoted} else if c == delim || c == '\n' {s = .Field_Start} else {s = .Unquoted}
		case .Field_Start:
			c := data[i]
			i += 1
			if c == '"' {s = .Quoted} else if c == delim || c == '\n' {s = .Field_Start} else {s = .Unquoted}
		case .Unquoted:
			for i < n && data[i] != delim && data[i] != '\n' {i += 1}
			if i < n {s = .Field_Start;i += 1}
		}
	}
	return s
}

// The question the grid asks of a LINE START: does the record there continue an
// open quote? At a line start the state is Field_Start or Quoted -- a '\n' moves
// every other state to Field_Start -- so this is exact there and meaningless
// anywhere else.
csv_scan_in_quote :: #force_inline proc(st: Csv_Scan) -> bool {return st == .Quoted}

// The cell's value: the raw span for an unquoted field (aliasing `line`, no
// allocation), else the unquoted body with "" unescaped plus any trailing bytes.
csv_field_value :: proc(line: string, f: Csv_Field, allocator := context.temp_allocator) -> string {
	if !f.quoted && !f.cont {return line[f.s:f.e]}
	// A quoted value is never longer than its raw span.
	out := make([]u8, f.e - f.s, allocator)
	return csv_field_value_into(line, f, out)
}

// The same value written into `out`, for the sort and the filter, which must not
// allocate per row. Truncated at len(out); a buffer as long as the line always
// holds the whole value.
csv_field_value_into :: proc(line: string, f: Csv_Field, out: []u8) -> string {
	w := 0
	if !f.quoted && !f.cont {
		w = min(f.e - f.s, len(out))
		copy(out[:w], line[f.s:f.s + w])
		return string(out[:w])
	}
	i := f.s if f.cont else f.s + 1 // a continued body has no opening quote to skip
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
