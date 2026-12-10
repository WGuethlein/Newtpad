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
