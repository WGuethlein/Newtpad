// Layer: base — reformatting minified CSS and SCSS into readable CSS.
//
// The same shape as json_format.odin and for the same reason: **whitespace is
// never significant in CSS**, so the file can be walked token by token and
// re-emitted with newlines and indentation between them, with no AST and no
// parser. That property is the whole reason this is ~200 lines rather than a
// project; it is also why JavaScript is not here.
//
// SCSS comes free rather than as a second mode. Nesting is just more `{}`, `$vars`
// and `&` are ordinary tokens, and the one real addition is the `//` line comment.
// Nothing else in SCSS's grammar changes how whitespace may be inserted.
//
// WHAT IT NEVER TOUCHES: the bytes inside a string, a comment, or a `url(...)`.
// Those are copied verbatim, exactly as json_format copies a string, because they
// are the three places in CSS where the file's own spacing is content.
package base

CSS_MAX_DEPTH :: 128

Css_Error :: enum {
	None,
	Unterminated, // a string or a /* comment that never closes
	Unbalanced, // a '}' with no '{'
	Too_Deep,
	Truncated, // ended inside a block
	Changes_Meaning, // the result would not re-parse to the same stylesheet (css_same)
	Output_Too_Large, // the result would pass the limit (format_mem.odin)
	No_Memory,
}

// Reformat `src`. `indent` is spaces per level.
//
// On failure `out` is nil and `at` is the byte offset -- the caller must not write
// a partial result over the user's file.
@(optimization_mode = "favor_size")
css_format :: proc(src: []u8, indent: int, allocator := context.allocator, max_out := FORMAT_OUT_MAX) -> (out: []u8, err: Css_Error, at: int) {
	mem := Format_Mem{inner = allocator}
	buf := make([dynamic]u8, 0, len(src) + len(src) / 2 + 64, format_mem_allocator(&mem))
	depth := 0
	// Parenthesis depth. It is what tells a `,` inside `rgba(1,2,3)` from a `,`
	// between two selectors, and a `:` inside `(min-width: 600px)` from a
	// pseudo-class -- the two places CSS reuses a character for both jobs.
	paren := 0
	// Has anything been written on the current output line? Cheaper and more honest
	// than looking backwards through `buf` for a '\n', and it is what stops a
	// leading newline, a doubled newline, or an indent on an empty line.
	line_open := false

	nl :: proc(buf: ^[dynamic]u8, line_open: ^bool, depth, indent: int) {
		if !line_open^ {return} // never two newlines in a row from structure alone
		append(buf, '\n')
		line_open^ = false
	}
	pad :: proc(buf: ^[dynamic]u8, line_open: ^bool, depth, indent: int) {
		if line_open^ {return}
		for _ in 0 ..< depth * indent {append(buf, ' ')}
		line_open^ = true
	}
	// Trailing spaces are never wanted: `sel {` must not become `sel  {`.
	trim_trailing :: proc(buf: ^[dynamic]u8) {
		for len(buf) > 0 && buf[len(buf) - 1] == ' ' {pop(buf)}
	}

	// Is the ':' at `i` a DECLARATION colon (`color: red`) or part of a selector
	// (`a:hover`)? Scan forward at paren depth 0: a declaration ends at ';' or the
	// block's '}', a selector ends at '{'. Whichever comes first decides.
	//
	// This is the one lookahead in the file and it is not optional. Without it
	// either every `a:hover` becomes `a: hover` (breaking the selector) or every
	// `color:red` stays jammed together. SCSS makes it sharper, because there a
	// selector and a declaration can sit in the same block.
	decl_colon :: proc(src: []u8, i: int) -> bool {
		p := i + 1
		d := 0
		for p < len(src) {
			switch src[p] {
			case '/':
				// A comment is not structure: `a:hover /* ; */ {` is a selector.
				if p + 1 < len(src) && src[p + 1] == '*' {
					p += 2
					for p + 1 < len(src) && !(src[p] == '*' && src[p + 1] == '/') {p += 1}
					p += 1
				}
			case '#':
				// SCSS `#{...}` is a value, not a block.
				if p + 1 < len(src) && src[p + 1] == '{' {
					e := css_brace_end(src, p + 1)
					if e < 0 {return true}
					p = e
				}
			case '(':
				d += 1
			case ')':
				if d > 0 {d -= 1}
			case '"', '\'':
				q := src[p]
				p += 1
				for p < len(src) && src[p] != q {
					if src[p] == '\\' {p += 1}
					p += 1
				}
			case ';', '}':
				if d == 0 {return true}
			case '{':
				if d == 0 {return false}
			}
			p += 1
		}
		return true // ran out: treat as a declaration, which only affects spacing
	}

	// Was there a newline in the whitespace just consumed? ONLY COMMENTS READ IT.
	//
	// Every other token is deliberately reflowed -- that is what formatting is --
	// but a comment's placement is authorship, not layout: a license header or a
	// section marker sits on its own line because someone put it there, while
	// `color: /* was blue */ red` is inline for the same reason. Honoring the
	// source's newline around a comment, and nowhere else, keeps both.
	saw_nl := false
	// The statement being read: does it start with `@` (an at-rule prelude, whose
	// colons are never declaration colons -- `@extend a:hover;`), and has it had
	// its first paren-0 colon yet (only that one is the declaration colon --
	// `filter:progid:DX...` keeps its second as written).
	stmt_open, stmt_at, stmt_colon := false, false, false

	i := 0
	for i < len(src) {
		// The limit and a failed allocation, before every token (format_mem.odin).
		if s := format_stop(&mem, len(buf), max_out); s != .None {
			delete(buf)
			return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, i
		}
		b := src[i]
		if !stmt_open && !css_is_ws(b) && b != '{' && b != '}' && b != ';' && !(b == '/' && i + 1 < len(src) && (src[i + 1] == '*' || src[i + 1] == '/')) {
			stmt_open, stmt_at = true, b == '@'
		}
		switch b {
		case ' ', '\t', '\r', '\n':
			// Collapse a run of whitespace to at most one space, and only where
			// something is already on the line -- so indentation is this
			// procedure's, never the input's.
			if b == '\n' {saw_nl = true}
			if line_open && len(buf) > 0 && buf[len(buf) - 1] != ' ' {append(&buf, ' ')}
			i += 1
			continue
		case '/':
			if i + 1 < len(src) && src[i + 1] == '*' {
				// A block comment, verbatim. It may span lines and its own layout is
				// content -- a license header is the obvious case.
				j := i + 2
				for j + 1 < len(src) && !(src[j] == '*' && src[j + 1] == '/') {j += 1}
				if j + 1 >= len(src) {
					delete(buf)
					return nil, .Unterminated, i
				}
				// On its own line if it was on its own line.
				if saw_nl {
					trim_trailing(&buf)
					nl(&buf, &line_open, depth, indent)
				}
				pad(&buf, &line_open, depth, indent)
				append(&buf, ..src[i:j + 2])
				i = j + 2
				// ...and it ends the line if a newline followed it, so the next rule
				// does not ride up beside a header comment.
				k := i
				for k < len(src) && (src[k] == ' ' || src[k] == '\t' || src[k] == '\r' || src[k] == '\n') {
					if src[k] == '\n' {
						nl(&buf, &line_open, depth, indent)
						break
					}
					k += 1
				}
				saw_nl = false
				continue
			}
			if i + 1 < len(src) && src[i + 1] == '/' {
				// SCSS line comment, to the end of the line, verbatim.
				j := i
				for j < len(src) && src[j] != '\n' {j += 1}
				if saw_nl {
					trim_trailing(&buf)
					nl(&buf, &line_open, depth, indent)
				}
				pad(&buf, &line_open, depth, indent)
				append(&buf, ..src[i:j])
				trim_trailing(&buf)
				nl(&buf, &line_open, depth, indent)
				i = j
				saw_nl = false
				continue
			}
			pad(&buf, &line_open, depth, indent)
			append(&buf, b)
			i += 1
		case '"', '\'':
			// A string, verbatim -- content, not layout.
			q := b
			j := i + 1
			for j < len(src) && src[j] != q {
				if src[j] == '\\' {j += 1}
				j += 1
			}
			if j >= len(src) {
				delete(buf)
				return nil, .Unterminated, i
			}
			pad(&buf, &line_open, depth, indent)
			append(&buf, ..src[i:j + 1])
			i = j + 1
		case '{':
			if depth >= CSS_MAX_DEPTH {
				delete(buf)
				return nil, .Too_Deep, i
			}
			trim_trailing(&buf)
			pad(&buf, &line_open, depth, indent)
			append(&buf, ..transmute([]u8)string(" {"))
			stmt_open, stmt_colon = false, false
			depth += 1
			nl(&buf, &line_open, depth, indent)
			i += 1
		case '}':
			if depth == 0 {
				delete(buf)
				return nil, .Unbalanced, i
			}
			depth -= 1
			stmt_open, stmt_colon = false, false
			trim_trailing(&buf)
			nl(&buf, &line_open, depth, indent)
			pad(&buf, &line_open, depth, indent)
			append(&buf, '}')
			nl(&buf, &line_open, depth, indent)
			// A blank line between top-level rules, and only there: inside a block
			// it would separate every nested rule from its siblings and undo the
			// grouping the indentation just created.
			if depth == 0 {append(&buf, '\n')}
			i += 1
		case ';':
			trim_trailing(&buf)
			pad(&buf, &line_open, depth, indent)
			append(&buf, ';')
			if paren == 0 {stmt_open, stmt_colon = false, false}
			nl(&buf, &line_open, depth, indent)
			i += 1
		case ':':
			pad(&buf, &line_open, depth, indent)
			append(&buf, ':')
			// A space after a declaration colon, none after a pseudo-class one.
			//
			// Inside parens it is NOT "always a value" (05-01): `:not(:last-child)`
			// and `:has(> img:first-child)` hold selectors, and `: last-child` is
			// not a pseudo-class, so the rule stopped applying in every browser. A
			// pseudo-class colon is always followed by a name, so inside parens the
			// space goes in only when something else follows -- `(min-width:600px)`
			// gets one, `(hover:hover)` keeps its own spacing. Never wrong, and
			// cosmetic at worst.
			if paren > 0 {
				if i + 1 < len(src) && !css_ident_start(src[i + 1]) {append(&buf, ' ')}
			} else {
				if !stmt_at && !stmt_colon && decl_colon(src, i) {append(&buf, ' ')}
				stmt_colon = true
			}
			i += 1
		case ',':
			trim_trailing(&buf)
			pad(&buf, &line_open, depth, indent)
			append(&buf, ',')
			if paren > 0 {
				append(&buf, ' ') // inside a value: `rgba(0, 0, 0, .5)`
			} else {
				nl(&buf, &line_open, depth, indent) // a selector list: one per line
			}
			i += 1
		case '(':
			if css_word_before(src, i, "url") {
				// `url(...)`, verbatim to its `)`: an unquoted URL is content, and
				// `url(http://x)` must not grow a space after its colon (nor
				// `url(data:...;base64,...)` a line break at its `;`).
				j := css_paren_end(src, i)
				if j < 0 {
					delete(buf)
					return nil, .Unterminated, i
				}
				pad(&buf, &line_open, depth, indent)
				append(&buf, ..src[i:j + 1])
				i = j + 1
				break
			}
			paren += 1
			pad(&buf, &line_open, depth, indent)
			append(&buf, b)
			i += 1
		case '#':
			if i + 1 < len(src) && src[i + 1] == '{' {
				// SCSS interpolation `#{...}`, verbatim: its braces are not a block
				// (05-08 -- `.a-#{$n}` became `.a-# {` and a nested rule).
				j := css_brace_end(src, i + 1)
				if j < 0 {
					delete(buf)
					return nil, .Unterminated, i
				}
				pad(&buf, &line_open, depth, indent)
				append(&buf, ..src[i:j + 1])
				i = j + 1
				break
			}
			pad(&buf, &line_open, depth, indent)
			append(&buf, b)
			i += 1
		case ')':
			if paren > 0 {paren -= 1}
			trim_trailing(&buf)
			pad(&buf, &line_open, depth, indent)
			append(&buf, b)
			i += 1
		case:
			pad(&buf, &line_open, depth, indent)
			append(&buf, b)
			i += 1
		}
		// Any real token consumes the pending newline: only a comment reads it, and
		// only the one directly after the whitespace that carried it.
		saw_nl = false
	}
	if depth != 0 {
		delete(buf)
		return nil, .Truncated, len(src)
	}
	trim_trailing(&buf)
	// Exactly one trailing newline: the blank line after the last top-level rule
	// is trimmed back rather than left as a gap at the end of the file.
	for len(buf) > 0 && buf[len(buf) - 1] == '\n' {pop(&buf)}
	if len(buf) == 0 {
		delete(buf)
		return nil, .Truncated, 0 // nothing but whitespace: no file to write
	}
	append(&buf, '\n')
	if s := format_stop(&mem, len(buf), max_out); s != .None {
		delete(buf)
		return nil, .Output_Too_Large if s == .Too_Large else .No_Memory, 0
	}
	// THE BACKSTOP: the formatter must PROVE its output is the same stylesheet, or
	// refuse. A rule above can be wrong (05-01 was) -- this is what stops a wrong
	// rule from reaching the user's file as `[FORMATTED]`.
	if same, ok := css_same(src, buf[:]); !same {
		delete(buf)
		return nil, .Changes_Meaning if ok else .No_Memory, 0
	}
	return buf[:], .None, 0
}

@(private = "file")
css_is_ws :: proc(b: u8) -> bool {return b == ' ' || b == '\t' || b == '\r' || b == '\n' || b == '\f'}

// Can `b` start a name (an identifier, a pseudo-class, a vendor prefix)?
@(private = "file")
css_ident_start :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || b == '_' || b == '-' || b == '\\' || b == ':' || b >= 0x80
}

@(private = "file")
css_ident_byte :: proc(b: u8) -> bool {
	return css_ident_start(b) && b != ':' || (b >= '0' && b <= '9')
}

// Is the name directly before `i` (no space) `word`, case-insensitively, and not
// the tail of a longer name?
@(private = "file")
css_word_before :: proc(src: []u8, i: int, word: string) -> bool {
	s := i - len(word)
	if s < 0 {return false}
	for k in 0 ..< len(word) {
		c := src[s + k]
		if c >= 'A' && c <= 'Z' {c += 32}
		if c != word[k] {return false}
	}
	return s == 0 || !css_ident_byte(src[s - 1])
}

// Skip a quoted string starting at `i` (the quote); returns the index of the
// closing quote, or -1.
@(private = "file")
css_string_end :: proc(src: []u8, i: int) -> int {
	q := src[i]
	j := i + 1
	for j < len(src) && src[j] != q {
		if src[j] == '\\' {j += 1}
		j += 1
	}
	return j if j < len(src) else -1
}

// The `)` closing the `(` at `i`, skipping strings; -1 if none.
@(private = "file")
css_paren_end :: proc(src: []u8, i: int) -> int {
	for j := i + 1; j < len(src); j += 1 {
		switch src[j] {
		case '"', '\'':
			j = css_string_end(src, j)
			if j < 0 {return -1}
		case ')':
			return j
		}
	}
	return -1
}

// The `}` closing the `{` at `i`, nested, skipping strings; -1 if none.
@(private = "file")
css_brace_end :: proc(src: []u8, i: int) -> int {
	d := 0
	for j := i; j < len(src); j += 1 {
		switch src[j] {
		case '"', '\'':
			j = css_string_end(src, j)
			if j < 0 {return -1}
		case '{':
			d += 1
		case '}':
			d -= 1
			if d == 0 {return j}
		}
	}
	return -1
}

// --- the round-trip check -------------------------------------------------
//
// css_same answers "do these two texts parse to the same stylesheet?" for the
// only differences css_format may make: WHITESPACE, where CSS says whitespace is
// not significant. It tokenizes both independently of the formatter's walk and
// compares a canonical form in which every whitespace run is either one space
// (significant) or nothing (not). It is deliberately conservative -- whitespace
// is significant unless one of these says otherwise:
//
//   - next to `{` `}` `;` `,`, after `(` or before `)`;
//   - after a DECLARATION colon: the first paren-0 colon of a statement that is
//     not an at-rule and ends at `;`/`}` (not `{`, which makes it a selector);
//   - after a colon inside parens that is followed by something other than a
//     name (`(min-width: 600px)`) -- a pseudo-class colon is always followed by
//     a name, so `:not(: last-child)` stays a difference.
//
// Strings, comments, `url(...)` and `#{...}` are single tokens compared byte
// for byte. Anything the rules above do not license is a difference, so a
// formatter bug comes out as a refusal, never as a quiet rewrite.

@(private = "file")
Css_Tok :: struct {
	kind: u8, // 'w' space, 'p' punctuation, 'v' verbatim (string/comment/url/interp), 'x' anything else
	text: string,
}

@(private = "file")
css_tokens :: proc(src: []u8, toks: ^[dynamic]Css_Tok) -> bool {
	i := 0
	for i < len(src) {
		b := src[i]
		s := i
		switch {
		case css_is_ws(b):
			for i < len(src) && css_is_ws(src[i]) {i += 1}
			append(toks, Css_Tok{'w', string(src[s:i])})
		case b == '/' && i + 1 < len(src) && src[i + 1] == '*':
			j := i + 2
			for j + 1 < len(src) && !(src[j] == '*' && src[j + 1] == '/') {j += 1}
			if j + 1 >= len(src) {return false}
			i = j + 2
			append(toks, Css_Tok{'v', string(src[s:i])})
		case b == '/' && i + 1 < len(src) && src[i + 1] == '/':
			for i < len(src) && src[i] != '\n' {i += 1}
			e := i
			for e > s && (src[e - 1] == ' ' || src[e - 1] == '\t' || src[e - 1] == '\r') {e -= 1}
			append(toks, Css_Tok{'v', string(src[s:e])})
			// A line comment ends the line. The newline is required, not
			// whitespace that may go: mark it so "// x\n}" != "// x }".
			if i < len(src) {append(toks, Css_Tok{'p', "\n"})}
		case b == '"' || b == '\'':
			j := css_string_end(src, i)
			if j < 0 {return false}
			i = j + 1
			append(toks, Css_Tok{'v', string(src[s:i])})
		case b == '#' && i + 1 < len(src) && src[i + 1] == '{':
			j := css_brace_end(src, i + 1)
			if j < 0 {return false}
			i = j + 1
			append(toks, Css_Tok{'v', string(src[s:i])})
		case b == '(' && css_word_before(src, i, "url"):
			j := css_paren_end(src, i)
			if j < 0 {return false}
			i = j + 1
			append(toks, Css_Tok{'v', string(src[s:i])})
		case b == '{' || b == '}' || b == '(' || b == ')' || b == ';' || b == ':' || b == ',':
			i += 1
			append(toks, Css_Tok{'p', string(src[s:i])})
		case:
			for i < len(src) {
				c := src[i]
				if css_is_ws(c) || c == '{' || c == '}' || c == '(' || c == ')' || c == ';' || c == ':' || c == ',' || c == '"' || c == '\'' {break}
				if c == '/' && i + 1 < len(src) && (src[i + 1] == '*' || src[i + 1] == '/') {break}
				if c == '#' && i + 1 < len(src) && src[i + 1] == '{' {break}
				i += 1
			}
			if i == s {i += 1} // cannot happen; never loop forever
			append(toks, Css_Tok{'x', string(src[s:i])})
		}
	}
	return true
}

@(optimization_mode = "favor_size")
@(private = "file")
css_canon :: proc(src: []u8, sb: ^[dynamic]u8, mem: ^Format_Mem) -> bool {
	toks := make([dynamic]Css_Tok, format_mem_allocator(mem))
	if !css_tokens(src, &toks) || mem.failed {return false}
	n := len(toks)
	// Pass 1: which colons are declaration colons. A statement runs between
	// paren-0 `{` `}` `;`; its first paren-0 colon is the candidate.
	decl := make([]bool, n, format_mem_allocator(mem))
	if mem.failed {return false}
	{
		paren := 0
		first := -1 // the statement's first token, -1 before it
		cand := -1
		for t, k in toks {
			if t.kind == 'w' || (t.kind == 'v' && (strings_has_prefix(t.text, "/*") || strings_has_prefix(t.text, "//"))) {continue}
			if t.kind == 'p' && t.text == "\n" {continue}
			if t.kind == 'p' && paren == 0 && (t.text == "{" || t.text == "}" || t.text == ";") {
				if cand >= 0 && t.text != "{" {decl[cand] = true}
				first, cand = -1, -1
				continue
			}
			if first < 0 {first = k}
			if t.kind == 'p' && t.text == "(" {paren += 1}
			if t.kind == 'p' && t.text == ")" && paren > 0 {paren -= 1}
			if t.kind == 'p' && t.text == ":" && paren == 0 && cand < 0 && !(toks[first].kind == 'x' && toks[first].text[0] == '@') {cand = k}
		}
		if cand >= 0 {decl[cand] = true} // ran out mid-statement: as css_format's decl_colon
	}
	// Pass 2: emit, with a space only where it is significant.
	paren := 0
	prev := -1
	ws := false
	for t, k in toks {
		if t.kind == 'w' {
			ws = true
			continue
		}
		if ws && prev >= 0 {
			pt, ct := toks[prev], t
			insignificant :=
				(pt.kind == 'p' && (pt.text == "{" || pt.text == "}" || pt.text == ";" || pt.text == "," || pt.text == "(" || pt.text == "\n")) ||
				(ct.kind == 'p' && (ct.text == "{" || ct.text == "}" || ct.text == ";" || ct.text == "," || ct.text == ")" || ct.text == "\n"))
			if !insignificant && pt.kind == 'p' && pt.text == ":" {
				if decl[prev] {
					insignificant = true
				} else if paren > 0 && !css_ident_start(ct.text[0]) {
					insignificant = true
				}
			}
			if !insignificant {append(sb, ' ')}
		}
		ws = false
		if t.kind == 'p' && t.text == "(" {paren += 1}
		if t.kind == 'p' && t.text == ")" && paren > 0 {paren -= 1}
		append(sb, ..transmute([]u8)t.text)
		// A separator byte no token can contain, so "a" "b" never equals "ab".
		append(sb, 0)
		prev = k
	}
	return true
}

@(private = "file")
strings_has_prefix :: proc(s, p: string) -> bool {return len(s) >= len(p) && s[:len(p)] == p}

// Do `a` and `b` parse to the same stylesheet, up to insignificant whitespace?
// False if either does not tokenize. `ok` is false when memory ran out: two
// halves cut short at the same place would be equal, so that is never "the same".
css_same :: proc(a, b: []u8) -> (same: bool, ok: bool) #optional_ok {
	mem := Format_Mem{inner = context.temp_allocator}
	ca := make([dynamic]u8, format_mem_allocator(&mem))
	cb := make([dynamic]u8, format_mem_allocator(&mem))
	same = css_canon(a, &ca, &mem) && css_canon(b, &cb, &mem) && string(ca[:]) == string(cb[:])
	return same && !mem.failed, !mem.failed
}

css_error_text :: proc(e: Css_Error) -> string {
	switch e {
	case .None:
		return ""
	case .Unterminated:
		return "this comment or text in quotation marks does not end"
	case .Unbalanced:
		return "this } has no {"
	case .Too_Deep:
		return "there are too many { inside each other"
	case .Truncated:
		return "the text ends too soon"
	case .Changes_Meaning:
		return "formatting would change what it means"
	case .Output_Too_Large:
		return "the result is too large"
	case .No_Memory:
		return "not enough memory"
	}
	return "invalid CSS"
}
