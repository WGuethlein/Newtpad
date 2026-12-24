#+build-project-name !product
package base

import "core:math/rand"
import "core:strings"
import "core:testing"

@(private = "file")
rows_of :: proc(s: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	pos := 0
	for {
		c, end, ok := clip_cell_next(s, &pos)
		if !ok {break}
		strings.write_byte(&sb, '[')
		strings.write_string(&sb, c)
		strings.write_byte(&sb, ']')
		if end {strings.write_byte(&sb, '/')}
	}
	return strings.to_string(sb)
}

@(test)
clip_table_reads_what_spreadsheets_write :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	Case :: struct {
		text, want: string,
	}
	for c in ([]Case {
		{"", "[]/"},
		{"a", "[a]/"},
		{"a\r\n", "[a]/"}, // Excel ends every row, the last one too
		{"a\tb\r\nc\td\r\n", "[a][b]/[c][d]/"},
		{"a\tb\nc", "[a][b]/[c]/"},
		{"a\t", "[a][]/"},
		{"a\t\r\n", "[a][]/"},
		{"\t", "[][]/"},
		{"a\n\nb", "[a]/[]/[b]/"},
		{"\n", "[]/"},
		{"\"a\nb\"\tc", "[a\nb][c]/"},
		{"\"a\tb\"\r\nc", "[a\tb]/[c]/"},
		{"\"he \"\"x\"\" me\"", "[he \"x\" me]/"},
		{"5\" pipe\tx", "[5\" pipe][x]/"},
		{"\"Alien\" (1979)\tx", "[\"Alien\" (1979)][x]/"}, // no cell in quotes: text
		{"\"open\tx\ny", "[\"open][x]/[y]/"}, // a quote that nobody closed takes nothing with it
		{"\"", "[\"]/"},
		{"\"\"", "[]/"},
		{"a\rb", "[a]/[b]/"},
	}) {
		got := rows_of(c.text)
		testing.expectf(t, got == c.want, "%q reads as %q, want %q", c.text, got, c.want)
	}
}

@(test)
clip_table_round_trip :: proc(t: ^testing.T) {
	alphabet := "ab\"\"\t\n\r,; "
	rand.reset(20261223)
	for _ in 0 ..< 20000 {
		defer free_all(context.temp_allocator)
		rows, cols := 1 + rand.int_max(3), 1 + rand.int_max(3)
		cells := make([]string, rows * cols, context.temp_allocator)
		sb := strings.builder_make(context.temp_allocator)
		for &c, i in cells {
			b := make([]u8, rand.int_max(5), context.temp_allocator)
			for &x in b {x = alphabet[rand.int_max(len(alphabet))]}
			c = string(b)
			if i > 0 {strings.write_string(&sb, "\r\n" if i % cols == 0 else "\t")}
			clip_cell_write(&sb, c)
		}
		// One line break at the end begins no row, so a last row that is one empty cell
		// needs its own.
		if cols == 1 && rows > 1 && cells[rows - 1] == "" {strings.write_string(&sb, "\r\n")}
		s := strings.to_string(sb)
		pos, n := 0, 0
		for {
			c, end, ok := clip_cell_next(s, &pos)
			if !ok {break}
			if n >= len(cells) || c != cells[n] || end != (n % cols == cols - 1) {
				testing.expectf(t, false, "%q: cell %d is %q", s, n, c)
				return
			}
			n += 1
		}
		if n != len(cells) {
			testing.expectf(t, false, "%q: %d cells, want %d", s, n, len(cells))
			return
		}
	}
}
