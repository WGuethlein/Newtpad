// Layer: base -- reading `[label](address "title")` in Markdown. Pure.
//
// THE ONE READER, for the Read view's links and pictures and for the editor's
// Ctrl+click: they must agree about where an address ends.
//
// The rules are CommonMark's (0.31, "Links"): an address in `<...>` or without
// spaces, balanced parentheses in it, an optional title in "", '' or (), and a
// backslash that takes the meaning away from the punctuation after it. Two things
// differ, on purpose:
//
//   - A BACKSLASH IN A WINDOWS PATH IS A FOLDER SEPARATOR. `C:\dir\_x.txt` and
//     `app\[slug].md` name files here; CommonMark would drop their backslashes
//     (md_address_escapes has the rule).
//   - TEXT THAT IS NO LINK IN COMMONMARK CAN STILL BE ONE: an address with spaces
//     (`C:\my docs\x.txt`), a label with a loose bracket. Then the label ends at the
//     first `]` and the address at the first `)`, less a quoted title.
//
// The HTML view does not come here: its converter writes labels as they are, for
// the simple reading (md_inline's `plain_links`).
package base

import "core:strings"

Md_Link :: struct {
	label:   [2]int, // the label as written, [from, to) in the text
	addr:    [2]int, // the address as written, without its angle brackets
	escaped: bool, // the address has backslash escapes: read it with md_link_address
	strict:  bool, // the address is one by CommonMark's rules, not by the fallback
	next:    int, // just past the `)`
}

// The last `]` and `)` of a text, for a caller that asks from many brackets of one
// long paragraph: past the last one there is no link, and nothing is searched.
Md_Link_Ends :: struct {
	bracket, paren: int,
}

md_link_ends :: proc(s: string) -> Md_Link_Ends {
	return {strings.last_index_byte(s, ']'), strings.last_index_byte(s, ')')}
}

// How far the label's brackets are matched. A longer label ends at its first `]`.
MD_LINK_LABEL_MAX :: 2048
// Brackets or parentheses inside each other. Past it the text is not a link of
// anybody's, and a search must not run on from every bracket of it.
MD_LINK_NEST_MAX :: 32

when ODIN_TEST {
	@(thread_local)
	md_link_steps_for_test: int
}
@(private = "file")
step :: #force_inline proc() {
	when ODIN_TEST {md_link_steps_for_test += 1}
}

@(private = "file")
is_ws :: #force_inline proc(c: u8) -> bool {return c == ' ' || c >= 0x09 && c <= 0x0D}

@(private = "file")
is_letter :: #force_inline proc(c: u8) -> bool {return c | 32 >= 'a' && c | 32 <= 'z'}

// CommonMark's ASCII punctuation: what a backslash can escape in an address or a
// title. (Wider than md_escapable, which leaves out `%`, `&` and `/` in text.)
@(private = "file")
is_punct :: #force_inline proc(c: u8) -> bool {
	return c >= '!' && c <= '/' || c >= ':' && c <= '@' || c >= '[' && c <= '`' || c >= '{' && c <= '~'
}

@(private = "file")
skip_ws :: proc(s: string, at: int) -> int {
	i := at
	for i < len(s) && is_ws(s[i]) {
		step()
		i += 1
	}
	return i
}

// Does a path start here that begins at a drive or a server?
@(private = "file")
windows_root :: proc(s: string) -> bool {
	if len(s) >= 2 && s[0] == '\\' && s[1] == '\\' {return true}
	return len(s) >= 3 && is_letter(s[0]) && s[1] == ':' && (s[2] == '\\' || s[2] == '/')
}

// `scheme:`, two letters or more (one is a drive).
@(private = "file")
has_scheme_prefix :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		c := s[i]
		if c == ':' {return i >= 2}
		if !(is_letter(c) || i > 0 && (c >= '0' && c <= '9' || c == '+' || c == '.' || c == '-')) {return false}
	}
	return false
}

// Are the backslashes before punctuation in this address escapes, or folder
// separators? (Not asked for a path from a drive or a server: there they are always
// separators, md_tail.) In a web address they are escapes. In a relative path that
// has a backslash before anything else they are separators. What is left looks like
// `the project notes`: a separator, unless a CLOSING bracket is escaped, which no separator
// would stand before.
@(private = "file")
md_address_escapes :: proc(a: string) -> bool {
	any, closing, other := false, false, false
	for i := 0; i < len(a); i += 1 {
		if a[i] != '\\' {continue}
		if i + 1 < len(a) && is_punct(a[i + 1]) {
			any = true
			closing ||= a[i + 1] == ')' || a[i + 1] == ']' || a[i + 1] == '>'
			i += 1
		} else {
			other = true
		}
	}
	return any && (has_scheme_prefix(a) || closing && !other)
}

// A title that starts at s[at]: just past its closing mark, or ok=false.
@(private = "file")
md_title_end :: proc(s: string, at: int, parens := true) -> (end: int, ok: bool) {
	if at >= len(s) {return}
	open, close := s[at], s[at]
	switch open {
	case '"', '\'':
	case '(':
		if !parens {return}
		close = ')'
	case:
		return
	}
	for i := at + 1; i < len(s); i += 1 {
		step()
		switch {
		case s[i] == '\\' && i + 1 < len(s) && is_punct(s[i + 1]):
			i += 1
		case s[i] == close:
			return i + 1, true
		case s[i] == '(' && open == '(':
			return
		}
	}
	return
}

// What stands between `](` and `)`, by CommonMark's rules, from s[at]. `escapes`:
// does a backslash take the meaning from the punctuation after it?
@(private = "file")
md_tail_strict :: proc(s: string, at: int, escapes: bool) -> (addr: [2]int, next: int, ok: bool) {
	i := skip_ws(s, at)
	if i < len(s) && s[i] == '<' {
		i += 1
		addr[0] = i
		angle: for {
			if i >= len(s) {return}
			step()
			switch {
			case s[i] == '\\' && escapes && i + 1 < len(s) && is_punct(s[i + 1]):
				i += 1
			case s[i] == '>':
				break angle
			case s[i] == '<', s[i] == '\n', s[i] == '\r':
				return
			}
			i += 1
		}
		addr[1] = i
		i += 1
	} else {
		addr[0] = i
		depth := 0
		plain: for i < len(s) {
			step()
			c := s[i]
			switch {
			case c == '\\' && escapes && i + 1 < len(s) && is_punct(s[i + 1]):
				i += 1
			case c <= ' ' || c == 0x7F:
				break plain
			case c == '(':
				depth += 1
				if depth > MD_LINK_NEST_MAX {return}
			case c == ')':
				if depth == 0 {break plain}
				depth -= 1
			}
			i += 1
		}
		if depth != 0 {return}
		addr[1] = i
	}
	j := skip_ws(s, i)
	if j > i && j < len(s) && s[j] != ')' {
		e := md_title_end(s, j) or_return
		j = skip_ws(s, e)
	}
	if j >= len(s) || s[j] != ')' {return}
	return addr, j + 1, true
}

// The same when CommonMark finds no address: up to the first `)`, as it stands.
// A quoted title at its end is not part of it. In a path from a root, or from
// `.\`, parentheses balance first (`C:\Program Files (x86)\x.txt`).
@(private = "file")
md_tail_loose :: proc(s: string, at: int) -> (addr: [2]int, next: int, ok: bool) {
	first := strings.index_byte(s[at:], ')')
	if first < 0 {return}
	first += at
	a := s[at:]
	balance := windows_root(a) || len(a) >= 2 && a[0] == '.' && (a[1] == '\\' || a[1] == '/')
	depth := 0
	scan: for i := at; i < len(s); i += 1 {
		step()
		switch {
		case s[i] == '(':
			depth += 1
			if depth > MD_LINK_NEST_MAX {break scan}
		case s[i] == ')':
			if depth == 0 {return {at, i}, i + 1, true}
			if !balance {break scan}
			depth -= 1
		case is_ws(s[i]) && i > at:
			j := skip_ws(s, i)
			if e, tok := md_title_end(s, j, parens = false); tok {
				if k := skip_ws(s, e); k > at && k < len(s) && s[k] == ')' {return {at, i}, k + 1, true}
			}
			i = j - 1
		}
	}
	return {at, first}, first + 1, true
}

@(private = "file")
md_tail :: proc(s: string, at: int) -> (l: Md_Link, ok: bool) {
	i := skip_ws(s, at)
	rooted := windows_root(s[i:]) || i < len(s) && s[i] == '<' && windows_root(s[i + 1:])
	if !rooted {
		if addr, next, sok := md_tail_strict(s, at, true); sok {
			a := s[addr[0]:addr[1]]
			escaped := md_address_escapes(a)
			if escaped || strings.index_byte(a, '\\') < 0 {return {addr = addr, escaped = escaped, strict = true, next = next}, true}
		}
	}
	// No escapes in it, or none that are read as such: every backslash stands for
	// itself, and that can move the end (`C:\dir\)`).
	if addr, next, sok := md_tail_strict(s, at, false); sok {return {addr = addr, strict = true, next = next}, true}
	addr, next := md_tail_loose(s, at) or_return
	return {addr = addr, next = next}, true
}

// The `]` that closes the label that s[at] opens: brackets balance, a backslash
// escapes one, and a code span hides them. ok=false when none does, or when the
// label holds a link itself (CommonMark: the inner one is the link).
@(private = "file")
md_label_end :: proc(s: string, at: int) -> (end: int, ok: bool) {
	lim := min(len(s), at + MD_LINK_LABEL_MAX)
	open: [MD_LINK_NEST_MAX]bool // is this one a picture's bracket?
	depth := 0
	for i := at; i < lim; i += 1 {
		step()
		switch s[i] {
		case '\\':
			if i + 1 < lim && is_punct(s[i + 1]) {i += 1}
		case '`':
			k := 1
			for i + k < lim && s[i + k] == '`' {k += 1}
			i += k - 1
			// The next run of exactly k; without one these are plain characters.
			for j := i + 1; j < lim; {
				step()
				if s[j] != '`' {j += 1;continue}
				r := 0
				for j + r < lim && s[j + r] == '`' {r += 1}
				j += r
				if r == k {
					i = j - 1
					break
				}
			}
		case '[':
			if depth >= len(open) {return}
			open[depth] = i > at && s[i - 1] == '!'
			depth += 1
		case ']':
			depth -= 1
			if depth == 0 {return i, true}
			if !open[depth] && i + 1 < lim && s[i + 1] == '(' {
				if _, _, link := md_tail_strict(s, i + 2, true); link {return}
			}
		}
	}
	return
}

// The link whose label s[at] opens (`[`), or ok=false. `ends`: md_link_ends(s).
md_link_read :: proc(s: string, at: int, ends: ^Md_Link_Ends = nil) -> (l: Md_Link, ok: bool) {
	if at < 0 || at >= len(s) || s[at] != '[' {return}
	if ends != nil && (at > ends.bracket || at > ends.paren) {return}
	first := strings.index_byte(s[at:], ']')
	if first < 0 {return}
	first += at
	close, cok := md_label_end(s, at)
	for rb in ([2]int{close if cok else first, first}) {
		if rb + 1 >= len(s) || s[rb + 1] != '(' {continue}
		if ends != nil && rb + 2 > ends.paren {continue}
		if t, tok := md_tail(s, rb + 2); tok {
			t.label = {at + 1, rb}
			return t, true
		}
	}
	return
}

// The address, with its escapes read. A slice of `s` when it has none.
md_link_address :: proc(s: string, l: Md_Link, allocator := context.temp_allocator) -> string {
	a := s[l.addr[0]:l.addr[1]]
	if !l.escaped {return a}
	b := strings.builder_make(0, len(a), allocator)
	for i := 0; i < len(a); i += 1 {
		if a[i] == '\\' && i + 1 < len(a) && is_punct(a[i + 1]) {i += 1}
		strings.write_byte(&b, a[i])
	}
	return strings.to_string(b)
}

// The label as it is drawn: escapes read, and a picture in it (a badge) as its own
// label. A label that is a Windows path keeps its separators, and one that would
// come out empty is drawn as it is written. A slice of `s` when nothing changes.
md_link_label :: proc(s: string, l: Md_Link, allocator := context.temp_allocator) -> string {
	raw := s[l.label[0]:l.label[1]]
	if windows_root(raw) || strings.index_byte(raw, '\\') < 0 && !strings.contains(raw, "![") {return raw}
	b := strings.builder_make(0, len(raw), allocator)
	md_label_text(&b, raw, 0)
	if strings.trim_space(strings.to_string(b)) == "" {return raw}
	return strings.to_string(b)
}

@(private = "file")
md_label_text :: proc(b: ^strings.Builder, raw: string, nest: int) {
	for i := 0; i < len(raw); i += 1 {
		if raw[i] == '\\' && i + 1 < len(raw) && md_escapable(raw[i + 1]) {
			i += 1
		} else if raw[i] == '!' && i + 1 < len(raw) && raw[i + 1] == '[' && nest < 4 {
			if p, ok := md_link_read(raw, i + 1); ok {
				md_label_text(b, raw[p.label[0]:p.label[1]], nest + 1)
				i = p.next - 1
				continue
			}
		}
		strings.write_byte(b, raw[i])
	}
}
