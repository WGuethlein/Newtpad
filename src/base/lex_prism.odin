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
