#+build-project-name !product
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

// Every field of `line`, as raw spans and values, through the one iterator.
@(private = "file")
csv_split_all :: proc(line: string, delim: u8) -> (fields: [dynamic]Csv_Field, values: [dynamic]string) {
	fields = make([dynamic]Csv_Field, context.temp_allocator)
	values = make([dynamic]string, context.temp_allocator)
	pos := 0
	for f in csv_next_field(line, delim, &pos) {
		append(&fields, f)
		append(&values, csv_field_value(line, f))
	}
	return
}

@(private = "file")
Csv_Case :: struct {
	line:   string,
	delim:  u8,
	values: []string, // expected values
	raw:    []string, // expected raw spans
}

@(private = "file")
csv_expect :: proc(t: ^testing.T, c: Csv_Case, label: string) -> (fields: [dynamic]Csv_Field) {
	fs, vs := csv_split_all(c.line, c.delim)
	if !testing.expectf(t, len(fs) == len(c.values), "%s %q: %d fields, want %d (%v)", label, c.line, len(fs), len(c.values), vs[:]) {
		return fs
	}
	for v, i in c.values {
		testing.expectf(t, vs[i] == v, "%s %q: field %d value %q, want %q", label, c.line, i, vs[i], v)
		if c.raw != nil {
			testing.expectf(t, c.line[fs[i].s:fs[i].e] == c.raw[i], "%s %q: field %d raw %q, want %q", label, c.line, i, c.line[fs[i].s:fs[i].e], c.raw[i])
		}
		// value_into agrees with value, through a buffer exactly the line's size.
		buf := make([]u8, len(c.line), context.temp_allocator)
		testing.expectf(t, csv_field_value_into(c.line, fs[i], buf) == v, "%s %q: field %d value_into disagrees", label, c.line, i)
	}
	return fs
}

@(test)
test_csv_basic :: proc(t: ^testing.T) {
	csv_expect(t, {"a,b,c", ',', {"a", "b", "c"}, {"a", "b", "c"}}, "plain")
	csv_expect(t, {"a,,c", ',', {"a", "", "c"}, {"a", "", "c"}}, "empty middle")
	csv_expect(t, {`"a,b",c`, ',', {"a,b", "c"}, {`"a,b"`, "c"}}, "quoted delimiter")
	csv_expect(t, {`"a""b",c`, ',', {`a"b`, "c"}, {`"a""b"`, "c"}}, `"" escape`)
	csv_expect(t, {",b", ',', {"", "b"}, {"", "b"}}, "leading empty")
}

@(test)
test_csv_trailing_delimiter :: proc(t: ^testing.T) {
	fs := csv_expect(t, {"a,", ',', {"a", ""}, {"a", ""}}, "trailing delim")
	if len(fs) == 2 {
		testing.expect_value(t, fs[1].s, 2)
		testing.expect_value(t, fs[1].e, 2)
	}
	csv_expect(t, {"a,b,,", ',', {"a", "b", "", ""}, nil}, "two trailing delims")
	csv_expect(t, {`"x",`, ',', {"x", ""}, {`"x"`, ""}}, "quoted then trailing delim")
}

@(test)
test_csv_empty_line :: proc(t: ^testing.T) {
	fs := csv_expect(t, {"", ',', {""}, {""}}, "empty line")
	if len(fs) == 1 {testing.expect(t, !fs[0].quoted && !fs[0].open && fs[0].s == 0 && fs[0].e == 0)}
}

// THE AUDIT REPRO (T-01). A quote that is not a field's first byte is data, and
// the line still has three fields with exact spans.
@(test)
test_csv_stray_quote_mid_field :: proc(t: ^testing.T) {
	line := `5" pipe,steel,3`
	fs := csv_expect(t, {line, ',', {`5" pipe`, "steel", "3"}, {`5" pipe`, "steel", "3"}}, "stray quote")
	if len(fs) == 3 {
		testing.expect_value(t, fs[0], Csv_Field{s = 0, e = 7})
		testing.expect_value(t, fs[1], Csv_Field{s = 8, e = 13})
		testing.expect_value(t, fs[2], Csv_Field{s = 14, e = 15})
	}
	// The second audit line: the quote after a space is data, so `,y"` is a field.
	csv_expect(t, {`a, "x,y",c`, ',', {"a", ` "x`, `y"`, "c"}, {"a", ` "x`, `y"`, "c"}}, "quote after space")
}

@(test)
test_csv_quote_only_at_field_start :: proc(t: ^testing.T) {
	csv_expect(t, {`ab"c,d`, ',', {`ab"c`, "d"}, nil}, "quote mid-field")
	csv_expect(t, {`ab",d"`, ',', {`ab"`, `d"`}, nil}, "quotes mid-field never open")
	fs := csv_expect(t, {`"q",x`, ',', {"q", "x"}, nil}, "quote at start")
	if len(fs) == 2 {testing.expect(t, fs[0].quoted && !fs[1].quoted)}
}

// Trailing bytes after a closing quote are kept in the value -- nothing in a cell
// may be hidden.
@(test)
test_csv_trailing_after_close_quote :: proc(t: ^testing.T) {
	fs := csv_expect(t, {`a,"b"x,c`, ',', {"a", "bx", "c"}, {"a", `"b"x`, "c"}}, "trailing bytes")
	if len(fs) == 3 {
		testing.expect(t, fs[1].quoted && fs[1].trailing && !fs[1].open)
		testing.expect(t, !fs[0].trailing && !fs[2].trailing)
	}
	fs2 := csv_expect(t, {`"b"`, ',', {"b"}, nil}, "no trailing")
	if len(fs2) == 1 {testing.expect(t, !fs2[0].trailing)}
}

@(test)
test_csv_open_quote_at_end :: proc(t: ^testing.T) {
	fs := csv_expect(t, {`a,"unterminated`, ',', {"a", "unterminated"}, {"a", `"unterminated`}}, "open quote")
	if len(fs) == 2 {testing.expect(t, fs[1].open && fs[1].quoted && !fs[0].open)}
	// An open quote swallows later delimiters: the record continues on the next line.
	fs2 := csv_expect(t, {`a,"line1,more`, ',', {"a", "line1,more"}, nil}, "open quote swallows delimiter")
	if len(fs2) == 2 {testing.expect(t, fs2[1].open)}
	fs3 := csv_expect(t, {`"`, ',', {""}, {`"`}}, "lone quote")
	if len(fs3) == 1 {testing.expect(t, fs3[0].open)}
	fs4 := csv_expect(t, {`"ab""`, ',', {`ab"`}, nil}, "escape at end leaves it open")
	if len(fs4) == 1 {testing.expect(t, fs4[0].open)}
}

@(test)
test_csv_delimiters :: proc(t: ^testing.T) {
	csv_expect(t, {"a;b;\"c;d\"", ';', {"a", "b", "c;d"}, nil}, "semicolon")
	csv_expect(t, {"x\ty\tz", '\t', {"x", "y", "z"}, nil}, "tab")
	csv_expect(t, {"x|y|\"p|q\"", '|', {"x", "y", "p|q"}, nil}, "pipe")
	// A comma is not special under a tab delimiter, and vice versa.
	csv_expect(t, {"a,b\tc", '\t', {"a,b", "c"}, nil}, "comma under tab")
	csv_expect(t, {"a\tb,c", ',', {"a\tb", "c"}, nil}, "tab under comma")
}

// CR is an ordinary byte at this layer; callers strip a line's trailing '\r'
// before calling. Pinned so the raw spans still tile a CRLF line exactly.
@(test)
test_csv_cr_at_end :: proc(t: ^testing.T) {
	csv_expect(t, {"a,b\r", ',', {"a", "b\r"}, {"a", "b\r"}}, "CR is data")
	fs := csv_expect(t, {"a,\"b\"\r", ',', {"a", "b\r"}, nil}, "CR after a close quote is trailing data")
	if len(fs) == 2 {testing.expect(t, fs[1].trailing)}
	// ...and stripping it, as every caller does, gives the LF reading.
	csv_expect(t, {strings.trim_suffix("a,\"b\"\r", "\r"), ',', {"a", "b"}, nil}, "after the caller's strip")
}

// A line that begins inside a quote opened on an earlier line: the first field's
// body starts at byte 0 with no opening quote, and the rest of the line parses as
// usual once it closes.
@(test)
test_csv_in_quote_start :: proc(t: ^testing.T) {
	line := `line2",c`
	pos := 0
	f, ok := csv_next_field(line, ',', &pos, true)
	testing.expect(t, ok && f.cont && !f.quoted && !f.open && f.s == 0 && f.e == 6, "continued field closes at its quote")
	testing.expect_value(t, csv_field_value(line, f), "line2")
	g, gok := csv_next_field(line, ',', &pos)
	testing.expect(t, gok && !g.cont && line[g.s:g.e] == "c", "the field after it is ordinary")
	// Still open at the end: the record runs on to a third line.
	pos = 0
	m, _ := csv_next_field("mid,dle", ',', &pos, true)
	testing.expect(t, m.open && m.cont && m.e == 7, "a continued field that never closes swallows the delimiter")
	// "" inside the continued body is an escape, not a close.
	pos = 0
	e, _ := csv_next_field(`a""b",x`, ',', &pos, true)
	testing.expect(t, !e.open && e.e == 5, "an escaped quote does not close a continued body")
	testing.expect_value(t, csv_field_value(`a""b",x`, e), `a"b`)

	testing.expect(t, csv_line_ends_in_quote(`a,"line1`, ',', false), "opens")
	testing.expect(t, !csv_line_ends_in_quote(`line2",c`, ',', true), "closes")
	testing.expect(t, csv_line_ends_in_quote(`mid`, ',', true), "stays open")
	testing.expect(t, csv_line_ends_in_quote(``, ',', true), "a blank line inside a record stays open")
	testing.expect(t, !csv_line_ends_in_quote(`5" pipe,steel`, ',', false), "a mid-field quote opens nothing")
	testing.expect(t, !csv_line_ends_in_quote(`"x"`, ',', true), "a continued line's first quote closes it, and the rest is trailing data")
	testing.expect(t, csv_line_ends_in_quote(`",x,"y`, ',', true), "...closed, then a new quoted field opens and runs on")
}

// The streaming scan on hand-written input, state checked at each line start.
@(test)
test_csv_scan_line_starts :: proc(t: ^testing.T) {
	src := "h0,h1\na,\"line1\nmid\nl3\",c\nx,y\n"
	// line starts: 0 h0, 6 a, 15 mid, 19 l3, 25 x
	Want :: struct {
		off: int,
		inq: bool,
	}
	wants := []Want{{0, false}, {6, false}, {15, true}, {19, true}, {25, false}}
	for w in wants {
		st := csv_scan(.Field_Start, transmute([]u8)src[:w.off], ',')
		testing.expectf(t, csv_scan_in_quote(st) == w.inq, "offset %d (%q): in quote %v, want %v", w.off, src[w.off:], csv_scan_in_quote(st), w.inq)
	}
	// A quote is not special under a delimiter that is not the field boundary.
	st := csv_scan(.Field_Start, transmute([]u8)string("a;\"x\n"), ',')
	testing.expect(t, !csv_scan_in_quote(st), "under ',' the quote after ';' is mid-field")
	st = csv_scan(.Field_Start, transmute([]u8)string("a;\"x\n"), ';')
	testing.expect(t, csv_scan_in_quote(st), "under ';' it opens a field")
}

// THE CARRY PROPERTY. On random multi-line input:
//   1. csv_scan's state at every line start equals csv_line_ends_in_quote carried
//      line by line from the file's start -- the streaming form agrees with the
//      grammar the grid parses with;
//   2. a scan stopped at a random offset and resumed equals one from scratch -- the
//      checkpoints table.odin caches are as good as a re-read from byte 0.
@(test)
test_csv_scan_property_carry :: proc(t: ^testing.T) {
	rand.reset(0xc0ffee_51)
	for delim in ([]u8{',', ';', '\t'}) {
		alphabet := [6]u8{'a', '"', delim, '\n', ' ', '\r'}
		buf: [64]u8
		for iter in 0 ..< 20000 {
			n := int(rand.uint32() % u32(len(buf) + 1))
			for k in 0 ..< n {buf[k] = alphabet[rand.uint32() % len(alphabet)]}
			data := buf[:n]
			// 1. every line start, against the reference carry
			inq := false
			ls := 0
			for {
				st := csv_scan(.Field_Start, data[:ls], delim)
				if !testing.expectf(t, csv_scan_in_quote(st) == inq, "iter %d delim %q %q: line start %d scan says %v, reference %v", iter, delim, string(data), ls, csv_scan_in_quote(st), inq) {return}
				e := ls
				for e < n && data[e] != '\n' {e += 1}
				if e >= n {break}
				inq = csv_line_ends_in_quote(string(data[ls:e]), delim, inq)
				ls = e + 1
			}
			// 2. resumed at a random cut, against from scratch, at a random offset
			o := int(rand.uint32() % u32(n + 1))
			cut := int(rand.uint32() % u32(o + 1))
			whole := csv_scan(.Field_Start, data[:o], delim)
			resumed := csv_scan(csv_scan(.Field_Start, data[:cut], delim), data[cut:o], delim)
			if !testing.expectf(t, whole == resumed, "iter %d %q: state at %d is %v from scratch, %v resumed at %d", iter, string(data), o, whole, resumed, cut) {return}
		}
	}
}

// THE PROPERTY the cell editor's splice depends on: the raw spans tile the line
// (concatenated with the delimiter they reproduce it byte for byte), every field
// has a value, and the value never exceeds its span.
@(test)
test_csv_property_spans_tile_line :: proc(t: ^testing.T) {
	rand.reset(0x5eed_c5c)
	for delim in ([]u8{',', ';', '\t', '|'}) {
		alphabet := [4]u8{'a', '"', delim, ' '}
		buf: [24]u8
		for iter in 0 ..< 20000 {
			n := int(rand.uint32() % u32(len(buf) + 1))
			for k in 0 ..< n {buf[k] = alphabet[rand.uint32() % 4]}
			line := string(buf[:n])

			sb := strings.builder_make(context.temp_allocator)
			nf, nv := 0, 0
			prev_e := -1
			pos := 0
			for f in csv_next_field(line, delim, &pos) {
				if nf > 0 {strings.write_byte(&sb, delim)}
				strings.write_string(&sb, line[f.s:f.e])
				nf += 1
				v := csv_field_value(line, f)
				nv += 1
				if !testing.expectf(t, len(v) <= f.e - f.s, "iter %d %q: value %q longer than its span", iter, line, v) {return}
				if !testing.expectf(t, f.s > prev_e, "iter %d %q: spans overlap or go backwards", iter, line) {return}
				prev_e = f.e
				// A delimiter ends every field except an open one.
				if !f.open && f.e < n {
					if !testing.expectf(t, line[f.e] == delim, "iter %d %q: closed field ends on a non-delimiter", iter, line) {return}
				}
			}
			if !testing.expectf(t, strings.to_string(sb) == line, "iter %d delim %q: spans do not tile %q (got %q)", iter, delim, line, strings.to_string(sb)) {return}
			if !testing.expectf(t, nf == nv && nf >= 1, "iter %d %q: %d spans vs %d values", iter, line, nf, nv) {return}
			free_all(context.temp_allocator)
		}
	}
}
