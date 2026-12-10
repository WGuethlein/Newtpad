package base

// Prism overlays (HANDOFF 6du).
//
// Obsidian colours a code fence with Prism, whose classes are finer than the
// kinds the editor's lexers had: a CSS selector, a YAML key, an XML attribute
// value's quotes. Where a lexer's job did not change -- the same strings, the
// same comments, the same multi-line state -- its Prism classes are produced
// HERE, as a list of byte spans read off the line and off the old lexer's own
// tokens, and lex_overlay splices them over those tokens.
//
// That gives the zero-change guarantee by construction rather than by care:
// every output token's `legacy` is the old token that covered its bytes (or
// .Unstyled where none did), so a theme without the extended roles draws
// exactly the old tokens, whatever the spans say. A split old token carries an
// explicit legacy on every piece, which is how legacy_view (the tests) joins it
// back into the token the pre-6du goldens name.

Prism_Span :: struct {
	start: int,
	len:   int,
	kind:  Token_Kind,
}

// Spans per line an overlay classifies before it stops (the rest of the line
// keeps its old tokens' colours under every theme). Same order as
// HL_MAX_ROW_TOKENS, the bound that matters downstream.
PRISM_MAX_SPANS :: 512

// Splice `spans` (sorted, non-overlapping) over `old` (an old lexer's tokens,
// sorted, non-overlapping) into `out`. A byte under a span takes the span's
// kind; a byte under only an old token is .Unstyled (Prism leaves it plain).
lex_overlay :: proc(old: []Token, spans: []Prism_Span, out: []Token) -> int {
	src: [2 * PRISM_MAX_SPANS]i32 // the old token each out token came from; -1 none
	cap := min(len(out), len(src))
	n := 0
	oi, si := 0, 0
	pos := 0
	for oi < len(old) || si < len(spans) {
		if oi < len(old) && old[oi].len <= 0 {oi += 1;continue}
		if si < len(spans) && spans[si].len <= 0 {si += 1;continue}
		o_start := old[oi].start if oi < len(old) else max(int)
		s_start := spans[si].start if si < len(spans) else max(int)
		pos = max(pos, min(o_start, s_start))
		in_o := oi < len(old) && old[oi].start <= pos
		in_s := si < len(spans) && spans[si].start <= pos
		end := max(int)
		if in_o {end = min(end, old[oi].start + old[oi].len)} else if oi < len(old) {end = min(end, old[oi].start)}
		if in_s {end = min(end, spans[si].start + spans[si].len)} else if si < len(spans) {end = min(end, spans[si].start)}
		kind := spans[si].kind if in_s else Token_Kind.Unstyled
		oidx := i32(oi) if in_o else -1
		if n > 0 && src[n - 1] == oidx && out[n - 1].kind == kind && out[n - 1].start + out[n - 1].len == pos {
			out[n - 1].len = end - out[n - 1].start
		} else if n < cap {
			out[n] = Token{pos, end - pos, kind, old[oi].role if in_o else 0, .None}
			src[n] = oidx
			n += 1
		} else {
			break
		}
		pos = end
		if in_o && pos >= old[oi].start + old[oi].len {oi += 1}
		if in_s && pos >= spans[si].start + spans[si].len {si += 1}
	}
	for k in 0 ..< n {
		if src[k] < 0 {
			out[k].legacy = .Unstyled
			continue
		}
		o := old[src[k]]
		ol := token_legacy(o)
		whole := out[k].start == o.start && out[k].len == o.len
		if k > 0 && src[k - 1] == src[k] {out[k].role = TOKEN_PIECE}
		out[k].legacy = .None if whole && out[k].kind == ol else ol
	}
	return n
}

@(private = "file")
ps_add :: #force_inline proc(sp: []Prism_Span, n: ^int, start, l: int, kind: Token_Kind) {
	if l <= 0 || n^ >= len(sp) {return}
	sp[n^] = {start, l, kind}
	n^ += 1
}

@(private = "file")
ps_is_word :: #force_inline proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_' || b == '-' || b >= 0x80
}

@(private = "file")
ps_is_digit :: #force_inline proc(b: u8) -> bool {return b >= '0' && b <= '9'}

// --- CSS --------------------------------------------------------------------
// Prism's css + css-extras, line by line. Prism matches over the whole text, so
// a selector is "everything before a `{`"; here it is the text before the
// line's first `{`, or a whole line that ends in `,` with no `;` -- the shapes
// stylesheets are written in. A selector split some other way across lines
// draws its continuation as declarations: disclosed in 6du, class B.
//
// Obsidian's colours: selector green (--code-string), property and variable
// and string and url cyan (--code-property), function and @rule yellow,
// !important orange, units plain except inside an @rule.
lex_css_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	lead := 0
	for lead < len(line) && (line[lead] == ' ' || line[lead] == '\t') {lead += 1}
	atrule := lead < len(line) && line[lead] == '@'

	// The line's shape, outside the old lexer's strings and comments.
	brace, semi := -1, false
	last := -1 // last significant byte
	{
		oi := 0
		for i := 0; i < len(line); i += 1 {
			for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
			if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
				if old[oi].kind == .String {last = old[oi].start + old[oi].len - 1}
				i = old[oi].start + old[oi].len - 1
				continue
			}
			switch line[i] {
			case '{':
				if brace < 0 {brace = i}
			case ';':
				semi = true
			}
			if line[i] != ' ' && line[i] != '\t' {last = i}
		}
	}
	sel_end := -1
	if !atrule {
		if brace >= 0 {
			sel_end = brace
		} else if !semi && last >= 0 && line[last] == ',' {
			sel_end = last + 1
		}
	}

	oi := 0
	i := 0
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
			t := old[oi]
			kind := Token_Kind.Comment
			if t.kind == .String {kind = .String if i < sel_end else .Property}
			ps_add(sp, &n, i, t.start + t.len - i, kind)
			i = t.start + t.len
			continue
		}
		b := line[i]
		if b == ' ' || b == '\t' {
			i += 1
			continue
		}
		if i < sel_end {
			// A selector: green throughout, its commas punctuation.
			if b == ',' {
				ps_add(sp, &n, i, 1, .Punct)
				i += 1
				continue
			}
			j := i
			for j < sel_end && line[j] != ',' && !(oi < len(old) && old[oi].start <= j && old[oi].kind == .Comment) {
				if oi < len(old) && old[oi].start + old[oi].len <= j {oi += 1}
				j += 1
			}
			for j > i && (line[j - 1] == ' ' || line[j - 1] == '\t') {j -= 1}
			ps_add(sp, &n, i, j - i, .String)
			i = max(j, i + 1)
			continue
		}
		switch {
		case b == '@' && i + 1 < len(line) && ps_is_word(line[i + 1]):
			j := i + 1
			for j < len(line) && ps_is_word(line[j]) {j += 1}
			ps_add(sp, &n, i, j - i, .Function) // atrule>rule
			i = j
		case b == '!':
			j := i + 1
			for j < len(line) && line[j] == ' ' {j += 1}
			k := j
			for k < len(line) && ps_is_word(line[k]) {k += 1}
			if string(line[j:k]) == "important" {ps_add(sp, &n, i, k - i, .Important)}
			i = max(k, i + 1)
		case b == '{' || b == '}' || b == ':' || b == ';' || b == ',' || b == '(' || b == ')':
			ps_add(sp, &n, i, 1, .Punct)
			i += 1
		case (b == '+' || b == '-' || b == '*' || b == '/') && i > 0 && line[i - 1] == ' ' && i + 1 < len(line) && line[i + 1] == ' ':
			ps_add(sp, &n, i, 1, .Operator)
			i += 1
		case ps_is_digit(b) || ((b == '.' || b == '-') && i + 1 < len(line) && ps_is_digit(line[i + 1]) && (i == 0 || !ps_is_word(line[i - 1]))):
			j := i + 1
			for j < len(line) && (ps_is_digit(line[j]) || line[j] == '.') {j += 1}
			ps_add(sp, &n, i, j - i, .Number)
			k := j
			for k < len(line) && ((line[k] >= 'a' && line[k] <= 'z') || line[k] == '%') {k += 1}
			if atrule {ps_add(sp, &n, j, k - j, .Function)} // atrule>unit; plain elsewhere
			i = k
		case b == '#':
			// A hex colour: plain in Prism.
			j := i + 1
			for j < len(line) && ps_is_word(line[j]) {j += 1}
			i = j
		case ps_is_word(b):
			j := i
			for j < len(line) && ps_is_word(line[j]) {j += 1}
			k := j
			for k < len(line) && line[k] == ' ' {k += 1}
			switch {
			case k < len(line) && line[k] == ':':
				ps_add(sp, &n, i, j - i, .Property)
				i = j
			case j < len(line) && line[j] == '(' && string(line[i:j]) == "url":
				ps_add(sp, &n, i, 3, .Function)
				ps_add(sp, &n, j, 1, .Punct)
				e := j + 1
				for e < len(line) && line[e] != ')' {e += 1}
				// A quoted url keeps its string token; a bare one is the url's colour.
				if !(oi < len(old) && old[oi].start <= j + 1 && old[oi].kind == .String) {
					ps_add(sp, &n, j + 1, e - j - 1, .Property)
					i = e
				} else {
					i = j + 1
				}
			case j < len(line) && line[j] == '(':
				ps_add(sp, &n, i, j - i, .Function)
				i = j
			case:
				i = j
			}
		case:
			i += 1
		}
	}
	return n
}

// --- TOML -------------------------------------------------------------------
// Prism's toml: a table header's name is a class name (--code-function) inside
// punctuation brackets; a key (bare, dotted, quoted, or inside an inline table)
// is a property; `.,=[]{}` are punctuation; true/false and dates are values.
lex_toml_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	lead := 0
	for lead < len(line) && (line[lead] == ' ' || line[lead] == '\t') {lead += 1}
	header := false
	for t in old {
		if t.start == lead && t.kind == .Type {header = true}
	}
	oi := 0
	i := lead
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
			t := old[oi]
			kind := t.kind
			if t.kind == .String && ps_key_follows(line, t.start + t.len) {kind = .Property}
			ps_add(sp, &n, i, t.start + t.len - i, kind)
			i = t.start + t.len
			continue
		}
		b := line[i]
		switch {
		case b == ' ' || b == '\t':
			i += 1
		case b == '.' || b == ',' || b == '=' || b == '[' || b == ']' || b == '{' || b == '}':
			ps_add(sp, &n, i, 1, .Punct)
			i += 1
		case ps_is_word(b) || b == '+':
			// A word, or a value: a number, a date (2026-12-10T08:00:00Z), a float.
			value := ps_is_digit(b) || ((b == '-' || b == '+') && i + 1 < len(line) && ps_is_digit(line[i + 1]))
			j := i + 1
			for j < len(line) && (ps_is_word(line[j]) || (value && (line[j] == ':' || line[j] == '+' || line[j] == '.'))) {j += 1}
			w := string(line[i:j])
			switch {
			case header:
				ps_add(sp, &n, i, j - i, .Type)
			case !value && (ps_key_follows(line, j) || (j < len(line) && line[j] == '.')):
				ps_add(sp, &n, i, j - i, .Property)
			case value || w == "true" || w == "false":
				ps_add(sp, &n, i, j - i, .Number)
			}
			i = j
		case:
			i += 1
		}
	}
	return n
}

// Only whitespace, then `=`, from `j`: the run before it is a TOML key.
@(private = "file")
ps_key_follows :: proc(line: []u8, j: int) -> bool {
	k := j
	for k < len(line) && (line[k] == ' ' || line[k] == '\t') {k += 1}
	return k < len(line) && line[k] == '='
}

// --- INI --------------------------------------------------------------------
// Prism's ini: a section's name is a selector (--code-string) inside
// punctuation brackets; a key is an attr-name (--code-string), the `=` is
// punctuation, and the whole value to the line's end an attr-value
// (--code-function), quotes included. Comments only at a line's start.
lex_ini_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	lead := 0
	for lead < len(line) && (line[lead] == ' ' || line[lead] == '\t') {lead += 1}
	if lead >= len(line) {return 0}
	end := len(line)
	for end > lead && (line[end - 1] == ' ' || line[end - 1] == '\t' || line[end - 1] == '\r') {end -= 1}
	switch line[lead] {
	case '#', ';':
		ps_add(sp, &n, lead, end - lead, .Comment)
	case '[':
		close := lead
		for close < end && line[close] != ']' {close += 1}
		ps_add(sp, &n, lead, 1, .Punct)
		ps_add(sp, &n, lead + 1, close - lead - 1, .String)
		if close < end {ps_add(sp, &n, close, 1, .Punct)}
	case:
		eq := lead
		for eq < end && line[eq] != '=' {eq += 1}
		if eq >= end {return 0}
		k := eq
		for k > lead && (line[k - 1] == ' ' || line[k - 1] == '\t') {k -= 1}
		ps_add(sp, &n, lead, k - lead, .String)
		ps_add(sp, &n, eq, 1, .Punct)
		v := eq + 1
		for v < end && (line[v] == ' ' || line[v] == '\t') {v += 1}
		ps_add(sp, &n, v, end - v, .Function)
	}
	return n
}

// The overlay lexers' entry points: the old lexer's tokens, then Prism's spans
// over them. The same (line, out) shape as lex_config, which they wrap.
lex_toml :: proc(line: []u8, out: []Token) -> int {
	old: [PRISM_MAX_SPANS]Token
	m := lex_config(line, old[:])
	spans: [PRISM_MAX_SPANS]Prism_Span
	k := lex_toml_prism(line, old[:m], spans[:])
	return lex_overlay(old[:m], spans[:k], out)
}

lex_ini :: proc(line: []u8, out: []Token) -> int {
	old: [PRISM_MAX_SPANS]Token
	m := lex_config(line, old[:])
	spans: [PRISM_MAX_SPANS]Prism_Span
	k := lex_ini_prism(line, old[:m], spans[:])
	return lex_overlay(old[:m], spans[:k], out)
}

// --- XML / HTML -------------------------------------------------------------
// Prism's markup: a tag's `<`, `</`, `>` and `/>` are punctuation and its name
// a tag (--code-tag); an attribute value is --code-function with its quotes
// and `=` punctuation; an entity is a property; a prolog (<?xml ?>), a CDATA
// section and a doctype's words are comment-coloured. A tag whose attributes
// continue on the next line is plain there (Prism matches the whole tag; this
// is line-local, as lex_xml_base is): 6du, class B.
lex_xml_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	oi := 0
	i := 0
	in_tag := false
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && old[oi].kind == .Comment {
			ps_add(sp, &n, i, old[oi].start + old[oi].len - i, .Comment)
			i = old[oi].start + old[oi].len
			continue
		}
		b := line[i]
		rest := string(line[i:])
		switch {
		case b == '<' && len(rest) >= 2 && rest[1] == '?':
			// A prolog / processing instruction, to its `?>`.
			e := i + 2
			for e + 1 < len(line) && !(line[e] == '?' && line[e + 1] == '>') {e += 1}
			e = min(e + 2, len(line))
			ps_add(sp, &n, i, e - i, .Comment)
			i = e
		case b == '<' && len(rest) >= 9 && rest[:9] == "<![CDATA[":
			e := i + 9
			for e + 2 < len(line) && !(line[e] == ']' && line[e + 1] == ']' && line[e + 2] == '>') {e += 1}
			e = min(e + 3, len(line))
			ps_add(sp, &n, i, e - i, .Comment)
			i = e
		case b == '<' && len(rest) >= 2 && rest[1] == '!':
			// A doctype: punctuation around comment-coloured words.
			ps_add(sp, &n, i, 2, .Punct)
			e := i + 2
			for e < len(line) && line[e] != '>' {e += 1}
			k := i + 2
			for k < e {
				for k < e && (line[k] == ' ' || line[k] == '\t') {k += 1}
				w := k
				for w < e && line[w] != ' ' && line[w] != '\t' {w += 1}
				ps_add(sp, &n, k, w - k, .Comment)
				k = w
			}
			if e < len(line) {ps_add(sp, &n, e, 1, .Punct)}
			i = e + 1
		case b == '<' && len(rest) >= 2 && (rest[1] == '/' || ps_is_name(rest[1])):
			p := 2 if rest[1] == '/' else 1
			ps_add(sp, &n, i, p, .Punct)
			e := i + p
			for e < len(line) && (ps_is_name(line[e]) || line[e] == '.' || line[e] == ':') {e += 1}
			ps_add(sp, &n, i + p, e - i - p, .Xml_Tag)
			i = e
			in_tag = true
		case in_tag && (b == '>' || (b == '/' && len(rest) >= 2 && rest[1] == '>')):
			l := 1 if b == '>' else 2
			ps_add(sp, &n, i, l, .Punct)
			i += l
			in_tag = false
		case in_tag && b == '=':
			ps_add(sp, &n, i, 1, .Punct)
			i += 1
			for i < len(line) && (line[i] == ' ' || line[i] == '\t') {i += 1}
			if i >= len(line) {break}
			q := line[i]
			if q == '"' || q == '\'' {
				e := i + 1
				for e < len(line) && line[e] != q {e += 1}
				ps_add(sp, &n, i, 1, .Punct)
				ps_add(sp, &n, i + 1, e - i - 1, .Function)
				if e < len(line) {ps_add(sp, &n, e, 1, .Punct)}
				i = e + 1
			} else {
				e := i
				for e < len(line) && line[e] != ' ' && line[e] != '\t' && line[e] != '>' && !(line[e] == '/' && e + 1 < len(line) && line[e + 1] == '>') {e += 1}
				ps_add(sp, &n, i, e - i, .Function)
				i = max(e, i + 1)
			}
		case in_tag && ps_is_name(b):
			e := i
			for e < len(line) && (ps_is_name(line[e]) || line[e] == '.' || line[e] == ':') {e += 1}
			ps_add(sp, &n, i, e - i, .Xml_Attr)
			i = e
		case b == '&':
			// An entity: exactly the old lexer's token, when it saw one.
			if oi < len(old) && old[oi].start == i && old[oi].kind == .Keyword {
				ps_add(sp, &n, i, old[oi].len, .Property)
				i += old[oi].len
			} else {
				i += 1
			}
		case:
			i += 1
		}
	}
	return n
}

@(private = "file")
ps_is_name :: #force_inline proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_' || b == '-' || b >= 0x80
}

// XML and HTML: lex_xml_base's tokens and state, with Prism's markup spans laid
// over them (the editor's .xml/.html/.svg rows and those fences alike).
lex_xml :: proc(line: []u8, state_in: Lex_State, out: []Token) -> (n: int, state_out: Lex_State) {
	old: [PRISM_MAX_SPANS]Token
	m, st := lex_xml_base(line, state_in, old[:])
	spans: [PRISM_MAX_SPANS]Prism_Span
	k := lex_xml_prism(line, old[:m], spans[:])
	return lex_overlay(old[:m], spans[:k], out), st
}

// --- Shells -----------------------------------------------------------------
// One base lexer (lex_shell_base) serves bash, PowerShell and batch; Prism has a
// grammar per dialect, so each gets its own classifier. All three read the old
// tokens only for comments and strings (which they keep), and the line itself
// for everything else.

@(private = "file")
ps_fold_in :: proc(w: string, list: []string) -> bool {
	for s in list {
		if len(s) != len(w) {continue}
		ok := true
		for k in 0 ..< len(w) {
			a, b := w[k], s[k]
			if a >= 'A' && a <= 'Z' {a += 32}
			if b >= 'A' && b <= 'Z' {b += 32}
			if a != b {ok = false;break}
		}
		if ok {return true}
	}
	return false
}

@(private = "file")
ps_is_alnum :: #force_inline proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
}

// Prism's powershell keyword and dash-operator lists (case-insensitive).
@(private = "file")
PS_KEYWORDS := []string {
	"begin", "break", "catch", "class", "continue", "data", "define", "do", "dynamicparam", "else", "elseif", "end",
	"exit", "filter", "finally", "for", "foreach", "from", "function", "if", "inlinescript", "parallel", "param",
	"process", "return", "sequence", "switch", "throw", "trap", "try", "until", "using", "var", "while", "workflow",
}
@(private = "file")
PS_DASH_OPS := []string {
	"and", "or", "xor", "band", "bor", "bxor", "as", "contains", "notcontains", "in", "notin", "like", "notlike",
	"match", "notmatch", "eq", "ge", "gt", "is", "isnot", "join", "le", "lt", "ne", "not", "replace", "shl", "shr",
}

// Inside a double-quoted PowerShell string: `$name` is a variable and `$( )` a
// subexpression (Prism: string>function, its punctuation and variables).
@(private = "file")
ps_ps_string :: proc(line: []u8, start, end: int, sp: []Prism_Span, n: ^int) {
	i := start
	run := start
	for i < end {
		b := line[i]
		if b == '`' {
			i += 2
			continue
		}
		if b == '$' && i + 1 < end && line[i + 1] == '(' {
			ps_add(sp, n, run, i - run, .String)
			ps_add(sp, n, i, 1, .Function)
			depth := 0
			k := i + 1
			for k < end {
				c := line[k]
				switch {
				case c == '(':
					depth += 1
					ps_add(sp, n, k, 1, .Punct)
					k += 1
				case c == ')':
					depth -= 1
					ps_add(sp, n, k, 1, .Punct)
					k += 1
				case c == '.':
					ps_add(sp, n, k, 1, .Punct)
					k += 1
				case c == '$' && k + 1 < end && ps_is_alnum(line[k + 1]):
					e := k + 1
					for e < end && ps_is_alnum(line[e]) {e += 1}
					ps_add(sp, n, k, e - k, .Property)
					k = e
				case ps_is_alnum(c):
					e := k
					for e < end && ps_is_alnum(line[e]) {e += 1}
					ps_add(sp, n, k, e - k, .Function)
					k = e
				case:
					k += 1
				}
				if depth == 0 {break}
			}
			i = k
			run = i
			continue
		}
		if b == '$' && i + 1 < end && (ps_is_alnum(line[i + 1]) || line[i + 1] == '{') {
			ps_add(sp, n, run, i - run, .String)
			e := i + 1
			if line[e] == '{' {
				for e < end && line[e] != '}' {e += 1}
				e = min(e + 1, end)
			} else {
				for e < end && (ps_is_alnum(line[e]) || line[e] == ':') {e += 1}
			}
			ps_add(sp, n, i, e - i, .Property)
			i = e
			run = i
			continue
		}
		i += 1
	}
	ps_add(sp, n, run, end - run, .String)
}

lex_powershell_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	oi := 0
	i := 0
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
			t := old[oi]
			e := t.start + t.len
			if t.kind == .String && line[t.start] == '"' {
				ps_ps_string(line, i, e, sp, &n)
			} else {
				ps_add(sp, &n, i, e - i, t.kind)
			}
			i = e
			continue
		}
		b := line[i]
		switch {
		case b == '$' && i + 1 < len(line) && (ps_is_alnum(line[i + 1]) || line[i + 1] == '{'):
			e := i + 1
			if line[e] == '{' {
				for e < len(line) && line[e] != '}' {e += 1}
				e = min(e + 1, len(line))
			} else {
				for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			}
			w := string(line[i + 1:e])
			ps_add(sp, &n, i, e - i, .Number if ps_fold_in(w, {"true", "false"}) else .Property)
			i = e
		case b == '[' && i + 1 < len(line) && ps_is_alnum(line[i + 1]):
			// A type literal ([string]): Prism's namespace, plain.
			e := i + 1
			for e < len(line) && (ps_is_alnum(line[e]) || line[e] == '.') {e += 1}
			if e < len(line) && line[e] == ']' {
				i = e + 1
			} else {
				ps_add(sp, &n, i, 1, .Punct)
				i += 1
			}
		case b == '-' && i + 1 < len(line) && ((line[i + 1] >= 'a' && line[i + 1] <= 'z') || (line[i + 1] >= 'A' && line[i + 1] <= 'Z')) && (i == 0 || !ps_is_alnum(line[i - 1])):
			e := i + 1
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			w := string(line[i + 1:e])
			if ps_fold_in(w, PS_DASH_OPS) {
				ps_add(sp, &n, i, e - i, .Operator)
			} else {
				// A parameter: Prism has no class for it; the dash is an operator.
				ps_add(sp, &n, i, 1, .Operator)
				if ps_fold_in(w, PS_KEYWORDS) {ps_add(sp, &n, i + 1, e - i - 1, .Keyword)}
			}
			i = e
		case ps_is_alnum(b) && !(b >= '0' && b <= '9'):
			e := i
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			// Verb-Noun: a cmdlet or function name.
			if e + 1 < len(line) && line[e] == '-' && ps_is_alnum(line[e + 1]) {
				k := e + 1
				for k < len(line) && (ps_is_alnum(line[k]) || line[k] == '-') {k += 1}
				ps_add(sp, &n, i, k - i, .Function)
				i = k
				continue
			}
			if ps_fold_in(string(line[i:e]), PS_KEYWORDS) {ps_add(sp, &n, i, e - i, .Keyword)}
			i = e
		case b >= '0' && b <= '9':
			// Prism's powershell has no number class: plain.
			e := i
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			i = e
		case b == '+' || b == '-' || b == '*' || b == '/' || b == '%' || b == '!':
			e := i + 1
			if e < len(line) && (line[e] == '=' || (line[e] == b && (b == '+' || b == '-'))) {e += 1}
			ps_add(sp, &n, i, e - i, .Operator)
			i = e
		case b == '|' || b == '{' || b == '}' || b == '[' || b == ']' || b == ';' || b == '(' || b == ')' || b == ',' || b == '.':
			ps_add(sp, &n, i, 1, .Punct)
			i += 1
		case:
			i += 1
		}
	}
	return n
}

// Prism's bash builtins (builtin.class-name) and the commands it marks as
// functions -- the common ones; Prism's own list is longer.
@(private = "file")
BASH_BUILTINS := []string {
	"alias", "bind", "break", "builtin", "caller", "cd", "command", "continue", "declare", "echo", "enable", "eval",
	"exec", "exit", "export", "getopts", "hash", "help", "let", "local", "logout", "mapfile", "printf", "pwd", "read",
	"readarray", "readonly", "return", "set", "shift", "shopt", "source", "test", "times", "trap", "type", "typeset",
	"ulimit", "umask", "unalias", "unset",
}
@(private = "file")
BASH_COMMANDS := []string {
	"awk", "base64", "basename", "bash", "cat", "chmod", "chown", "clear", "cp", "curl", "cut", "date", "df", "diff",
	"dirname", "du", "env", "find", "git", "grep", "gzip", "head", "kill", "less", "ln", "ls", "make", "mkdir", "more",
	"mv", "nohup", "ping", "ps", "rm", "rmdir", "rsync", "scp", "sed", "seq", "sleep", "sort", "ssh", "sudo", "tail",
	"tar", "tee", "time", "touch", "tr", "uname", "uniq", "unzip", "wc", "wget", "which", "whoami", "xargs", "yes", "zip",
}
@(private = "file")
BASH_KEYWORDS := []string {
	"if", "then", "else", "elif", "fi", "for", "while", "in", "case", "esac", "function", "select", "do", "done", "until",
}
// Prism's environment-variable list (constant.environment): the common ones.
@(private = "file")
BASH_ENV := []string {
	"HOME", "PATH", "PWD", "OLDPWD", "USER", "SHELL", "LANG", "TERM", "EDITOR", "HOSTNAME", "UID", "EUID", "PPID",
	"RANDOM", "SECONDS", "LINENO", "IFS", "TMPDIR", "LOGNAME", "MAIL", "DISPLAY", "BASH", "BASH_VERSION",
}

@(private = "file")
ps_bash_var :: proc(line: []u8, i, end: int, sp: []Prism_Span, n: ^int) -> int {
	e := i + 1
	if e < end && line[e] == '{' {
		for e < end && line[e] != '}' {e += 1}
		e = min(e + 1, end)
	} else if e < end && (ps_is_alnum(line[e])) {
		if line[e] >= '0' && line[e] <= '9' {
			e += 1
		} else {
			for e < end && ps_is_alnum(line[e]) {e += 1}
		}
	} else if e < end && (line[e] == '@' || line[e] == '*' || line[e] == '#' || line[e] == '?' || line[e] == '!') {
		e += 1
	} else {
		return i
	}
	name := string(line[i + 1:e])
	ps_add(sp, n, i, e - i, .Constant if ps_fold_in(name, BASH_ENV) && name[0] >= 'A' && name[0] <= 'Z' else .Property)
	return e
}

lex_bash_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	if len(line) >= 2 && line[0] == '#' && line[1] == '!' {
		ps_add(sp, &n, 0, len(line), .Important) // the shebang
		return n
	}
	oi := 0
	i := 0
	cmd := true // at a command's start
	after_for := false
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
			t := old[oi]
			e := t.start + t.len
			if t.kind == .String && line[t.start] == '"' {
				run := i
				k := i
				for k < e {
					if line[k] == '\\' && !(k + 1 < e && line[k + 1] == '$') {
						// (Prism reads `\C:\Users\Wyatt` as the variable too)
						k += 2
						continue
					}
					if line[k] == '$' && k + 1 < e && (ps_is_alnum(line[k + 1]) || line[k + 1] == '{') {
						ps_add(sp, &n, run, k - run, .String)
						k = max(ps_bash_var(line, k, e, sp, &n), k + 1)
						run = k
						continue
					}
					k += 1
				}
				ps_add(sp, &n, run, e - run, .String)
			} else {
				ps_add(sp, &n, i, e - i, t.kind)
			}
			i = e
			cmd = false
			continue
		}
		b := line[i]
		switch {
		case b == ' ' || b == '\t':
			i += 1
		case b == '$' && i + 2 < len(line) && line[i + 1] == '(' && line[i + 2] == '(':
			ps_add(sp, &n, i, 3, .Property)
			k := i + 3
			for k + 1 < len(line) && !(line[k] == ')' && line[k + 1] == ')') {
				c := line[k]
				switch {
				case c >= '0' && c <= '9':
					e := k
					for e < len(line) && line[e] >= '0' && line[e] <= '9' {e += 1}
					ps_add(sp, &n, k, e - k, .Number)
					k = e
				case ps_is_alnum(c):
					e := k
					for e < len(line) && ps_is_alnum(line[e]) {e += 1}
					ps_add(sp, &n, k, e - k, .Property)
					k = e
				case c == '+' || c == '-' || c == '*' || c == '/' || c == '%' || c == '<' || c == '>' || c == '=' || c == '!' || c == '&' || c == '|':
					ps_add(sp, &n, k, 1, .Operator)
					k += 1
				case:
					k += 1
				}
			}
			if k + 1 < len(line) {ps_add(sp, &n, k, 2, .Property)}
			i = min(k + 2, len(line))
			cmd = false
		case b == '$':
			v := ps_bash_var(line, i, len(line), sp, &n)
			i = max(v, i + 1)
			cmd = false
		case b >= '0' && b <= '9' && i + 1 < len(line) && (line[i + 1] == '>' || line[i + 1] == '<') && (i == 0 || line[i - 1] == ' '):
			ps_add(sp, &n, i, 1, .Important) // a file descriptor
			i += 1
		case b == '&' && i + 1 < len(line) && line[i + 1] >= '0' && line[i + 1] <= '9' && i > 0 && line[i - 1] == '>':
			ps_add(sp, &n, i, 2, .Important)
			i += 2
		case b == '-' && (i == 0 || line[i - 1] == ' ') && i + 1 < len(line) && (ps_is_alnum(line[i + 1]) || line[i + 1] == '-'):
			e := i + 1
			for e < len(line) && (ps_is_alnum(line[e]) || line[e] == '-' || line[e] == '.') {e += 1}
			if e >= len(line) || line[e] == ' ' || line[e] == '=' || line[e] == '\t' {
				ps_add(sp, &n, i, e - i, .Property) // parameter.variable
			}
			i = e
			cmd = false
		case ps_is_alnum(b) && !(b >= '0' && b <= '9'):
			e := i
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			w := string(line[i:e])
			switch {
			case e < len(line) && line[e] == '=':
				ps_add(sp, &n, i, e - i, .Property) // assign-left
				ps_add(sp, &n, e, 1, .Operator)
				e += 1
			case e + 1 < len(line) && line[e] == '(' && line[e + 1] == ')':
				ps_add(sp, &n, i, e - i, .Function) // a function definition
			case after_for:
				ps_add(sp, &n, i, e - i, .Property)
			case ps_fold_in(w, BASH_KEYWORDS) && w[0] >= 'a':
				ps_add(sp, &n, i, e - i, .Keyword)
				cmd = w != "in"
				after_for = w == "for" || w == "select"
				i = e
				continue
			case cmd && ps_fold_in(w, BASH_BUILTINS) && w[0] >= 'a':
				ps_add(sp, &n, i, e - i, .Function)
			case cmd && ps_fold_in(w, BASH_COMMANDS) && w[0] >= 'a':
				ps_add(sp, &n, i, e - i, .Function)
			}
			after_for = false
			cmd = false
			i = e
		case b >= '0' && b <= '9':
			e := i
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			if (i == 0 || !ps_is_alnum(line[i - 1]) && line[i - 1] != '.' && line[i - 1] != '/') && (e >= len(line) || !(line[e] == '.' || line[e] == '/')) {
				ps_add(sp, &n, i, e - i, .Number)
			}
			i = e
		case b == '&' || b == '|' || b == '>' || b == '<' || b == '=' || b == '!':
			e := i + 1
			for e < len(line) && (line[e] == '&' || line[e] == '|' || line[e] == '>' || line[e] == '=') && e - i < 2 {
				if line[e] == '&' && e + 1 < len(line) && line[e + 1] >= '0' && line[e + 1] <= '9' {break} // >&1
				e += 1
			}
			ps_add(sp, &n, i, e - i, .Operator)
			if b == '&' || b == '|' {cmd = true}
			i = e
		case b == ';' || b == '(' || b == ')' || b == '{' || b == '}' || b == '[' || b == ']' || b == ',':
			ps_add(sp, &n, i, 1, .Punct)
			if b == ';' || b == '{' || b == '(' {cmd = true}
			i += 1
		case:
			cmd = false
			i += 1
		}
	}
	return n
}

// Prism's batch: a statement's command word is a keyword (so is `if not
// exist`, `for ... in ... do`), `%%f` / `!x!` / `%x%` are variables, a `/Y`
// switch a parameter, a `:label` a property, `@` an operator.
lex_batch_prism :: proc(line: []u8, old: []Token, sp: []Prism_Span) -> int {
	n := 0
	oi := 0
	i := 0
	for i < len(line) && (line[i] == ' ' || line[i] == '\t') {i += 1}
	if i < len(line) && line[i] == ':' && !(i + 1 < len(line) && line[i + 1] == ':') {
		ps_add(sp, &n, i, len(line) - i, .Property) // a label
		return n
	}
	cmd := true
	cond := false // the word or string after `exist` / `defined`; a command follows it
	for i < len(line) {
		for oi < len(old) && old[oi].start + old[oi].len <= i {oi += 1}
		if oi < len(old) && old[oi].start <= i && (old[oi].kind == .Comment || old[oi].kind == .String) {
			t := old[oi]
			ps_add(sp, &n, i, t.start + t.len - i, t.kind)
			i = t.start + t.len
			cmd, cond = cond, false
			continue
		}
		b := line[i]
		switch {
		case b == ' ' || b == '\t':
			i += 1
		case b == '@':
			ps_add(sp, &n, i, 1, .Operator)
			i += 1
		case b == '%' && i + 1 < len(line) && line[i + 1] == '%':
			e := i + 2
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			ps_add(sp, &n, i, e - i, .Property)
			i = e
		case b == '%' || b == '!':
			e := i + 1
			for e < len(line) && line[e] != b && line[e] != ' ' {e += 1}
			if e < len(line) && line[e] == b {
				ps_add(sp, &n, i, e + 1 - i, .Property)
				i = e + 1
			} else {
				i += 1
			}
		case b == '/' && i + 1 < len(line) && ps_is_alnum(line[i + 1]) && (i == 0 || line[i - 1] == ' '):
			e := i + 1
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			ps_add(sp, &n, i, e - i, .Property)
			i = e
		case b == ':' && i > 0 && line[i - 1] == ' ':
			e := i + 1
			for e < len(line) && ps_is_alnum(line[e]) {e += 1}
			ps_add(sp, &n, i, e - i, .Property)
			i = e
		case b == '(' || b == ')':
			ps_add(sp, &n, i, 1, .Punct)
			cmd = b == '('
			i += 1
		case ps_is_alnum(b):
			e := i
			for e < len(line) && (ps_is_alnum(line[e]) || line[e] == '.') {e += 1}
			w := string(line[i:e])
			if cmd || ps_fold_in(w, {"not", "exist", "in", "do", "defined", "errorlevel", "else"}) {
				ps_add(sp, &n, i, e - i, .Keyword)
			}
			was_cond := cond
			cmd = ps_fold_in(w, {"do", "else", "if", "not"}) || was_cond
			cond = ps_fold_in(w, {"exist", "defined"})
			i = e
		case:
			cmd = false
			i += 1
		}
	}
	return n
}

// Every shell dialect: lex_shell_base's tokens and state, with that dialect's
// Prism spans laid over them.
lex_shell :: proc(line: []u8, state_in: Lex_State, sh: ^Shell_Set, out: []Token) -> (n: int, state_out: Lex_State) {
	old: [PRISM_MAX_SPANS]Token
	m, st := lex_shell_base(line, state_in, sh, old[:])
	spans: [PRISM_MAX_SPANS]Prism_Span
	k: int
	switch {
	case sh.ps_extras:
		k = lex_powershell_prism(line, old[:m], spans[:])
	case sh.batch_extras:
		k = lex_batch_prism(line, old[:m], spans[:])
	case:
		k = lex_bash_prism(line, old[:m], spans[:])
	}
	return lex_overlay(old[:m], spans[:k], out), st
}
