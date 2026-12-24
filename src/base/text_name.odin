// Layer: base -- THE NAME OF A TEXT THAT HAS NO FILE: its first words.
//
// A tab that was never saved is called after what is in it, so ten notes are ten names
// and not ten times "Untitled" (the owner's decision of 2026-12-22; Windows Notepad does
// it too). text_name makes the name from the head of the text, file_name_safe makes a
// file name of it.
package base

import "core:strings"
import "core:unicode"

TEXT_NAME_MAX :: 40 // characters
TEXT_NAME_BYTES :: TEXT_NAME_MAX * CHAR_MAX
TEXT_NAME_SCAN :: 4096 // bytes of the text that are looked at

// The name for the text that starts with `head`, written into `buf`; "" when no line of
// it has a letter or a digit.
//
// The first line with a word in it, without what marks it as a heading, a list item, a
// task or a quote, on one line and at most TEXT_NAME_MAX characters: whole words where
// that keeps at least half of the room, else cut.
@(optimization_mode = "favor_size")
text_name :: proc(head: []u8, buf: ^[TEXT_NAME_BYTES]u8) -> string {
	rest := string(head[:min(len(head), TEXT_NAME_SCAN)])
	for len(rest) > 0 {
		i := strings.index_any(rest, "\r\n")
		line := rest if i < 0 else rest[:i]
		rest = "" if i < 0 else rest[i + 1:]
		if !name_has_word(line) {continue}
		if n := name_write(name_strip(line), buf); n > 0 {return string(buf[:n])}
	}
	return ""
}

@(private = "file")
name_word_rune :: proc(r: rune) -> bool {return !name_hidden(r) && (unicode.is_letter(r) || unicode.is_number(r))}

@(private = "file")
@(optimization_mode = "favor_size")
name_has_word :: proc(s: string) -> bool {
	it := char_iter(s)
	for r in char_next(&it) {if name_word_rune(r) {return true}}
	return false
}

// A line without its marks. A mark goes only when words follow it: "1." while the item is
// still being typed is all there is to show.
@(private = "file")
name_strip :: proc(line: string) -> string {
	s := strings.trim_space(line)
	for {
		n := name_mark_len(s)
		if n == 0 || !name_has_word(s[n:]) {break}
		s = strings.trim_left_space(s[n:])
	}
	// **Bold**, _slanted_, `code`, and a heading that is closed with #.
	for len(s) > 0 && find_byte("*_`", s[0]) >= 0 {s = s[1:]}
	return strings.trim_right(s, "*_`# \t,;:")
}

// The length of the heading, list, task or quote mark that `s` begins with, 0 for none.
@(private = "file")
name_mark_len :: proc(s: string) -> int {
	gap :: proc(s: string, at: int) -> bool {return at < len(s) && (s[at] == ' ' || s[at] == '\t')}
	if s == "" {return 0}
	n := 0
	switch s[0] {
	case '>':
		return 1
	case '#':
		for n < len(s) && s[n] == '#' {n += 1}
		return n if n <= 6 && gap(s, n) else 0
	case '-', '*', '+':
		return 1 if gap(s, 1) else 0
	case '[':
		return 3 if len(s) > 3 && (s[1] == ' ' || s[1] == 'x' || s[1] == 'X') && s[2] == ']' && gap(s, 3) else 0
	case '0' ..= '9':
		for n < len(s) && n < 9 && s[n] >= '0' && s[n] <= '9' {n += 1}
		return n + 1 if n < len(s) && (s[n] == '.' || s[n] == ')') && gap(s, n + 1) else 0
	}
	if strings.has_prefix(s, "•") {return len("•")}
	return 0
}

// Not drawn, and able to turn round the text beside it in a window title.
@(private = "file")
name_hidden :: proc(r: rune) -> bool {
	switch r {
	case 0 ..< 0x20, 0x7F ..< 0xA0, 0xAD, 0x61C, 0x200B, 0x200E, 0x200F, 0x2028 ..= 0x202E, 0x2060 ..= 0x206F, 0xFEFF:
		return true
	case 0x115F, 0x1160, 0x2800, 0x3164, 0xFFA0: // letters to Unicode, and nothing to the eye
		return true
	}
	return false
}

// Whether `r` belongs to the character before it: a name is not cut in between.
@(private = "file")
name_joins :: proc(r: rune) -> bool {
	switch r {
	case 0x200C, 0x200D, 0xFE00 ..= 0xFE0F, 0x1F3FB ..= 0x1F3FF:
		return true
	}
	return unicode.is_combining(r) || unicode.is_nonspacing_mark(r) || unicode.is_spacing_mark(r)
}

@(private = "file")
name_write :: proc(s: string, buf: ^[TEXT_NAME_BYTES]u8) -> int {
	n, chars := 0, 0
	space, space_chars := -1, 0 // the last gap between two words, and the characters before it
	start := 0 // of the last character that nothing joins to the one before it
	pending := false
	joined := false
	it := char_iter(s)
	for r, off in char_next(&it) {
		if char_at(transmute([]u8)s[off:]).bad {continue}
		if r == '\t' || r == ' ' || r == 0xA0 || unicode.is_space(r) {
			pending = n > 0
			continue
		}
		if name_hidden(r) {continue}
		if pending {
			if chars + 1 >= TEXT_NAME_MAX {return n}
			space, space_chars = n, chars
			buf[n] = ' '
			n += 1
			chars += 1
			pending = false
		}
		joins := joined || name_joins(r)
		joined = r == 0x200D
		if !joins {start = n}
		if chars == TEXT_NAME_MAX {
			if space_chars * 2 >= TEXT_NAME_MAX {return space}
			return start if start > 0 else n
		}
		n += copy(buf[n:], s[off:it.at])
		chars += 1
	}
	return n
}

// `name` as a file name that Windows takes, without an extension; "" when nothing is left.
// What stands between two parts becomes a dash, what only marks a word goes.
@(optimization_mode = "favor_size")
file_name_safe :: proc(name: string, allocator := context.temp_allocator) -> string {
	sb := strings.builder_make(allocator)
	for r, i in name {
		switch r {
		case '/', '\\', '|':
			strings.write_byte(&sb, '-')
		case ':':
			if i + 1 < len(name) && name[i + 1] != ' ' {strings.write_byte(&sb, '-')}
		case '?', '*', '"', '<', '>':
		case '%': // a file dialog can take %TEMP% for the folder
		case:
			if r >= 0x20 && r != 0x7F {strings.write_rune(&sb, r)}
		}
	}
	s := strings.trim_right(strings.trim_left_space(strings.to_string(sb)), " .")
	stem := s
	if dot := find_byte(s, '.'); dot >= 0 {stem = s[:dot]}
	if file_name_reserved(strings.trim_right_space(stem)) {return strings.concatenate({"_", s}, allocator)}
	return s
}

// The names of devices, which are no file names with or without an extension.
@(private = "file")
file_name_reserved :: proc(stem: string) -> bool {
	for d in ([?]string{"con", "prn", "aux", "nul", "conin$", "conout$"}) {if strings.equal_fold(stem, d) {return true}}
	if len(stem) < 4 || !(strings.equal_fold(stem[:3], "com") || strings.equal_fold(stem[:3], "lpt")) {return false}
	switch stem[3:] {
	case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "¹", "²", "³":
		return true
	}
	return false
}
