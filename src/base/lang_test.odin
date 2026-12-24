#+build-project-name !product
package base

import "core:fmt"
import "core:math/rand"
import "core:strings"
import "core:testing"

@(private = "file")
detect_once :: proc(d: ^Lang_Def, s: []u8) -> bool {
	n := 0
	return lang_detect(d, s, &n)
}

// The role list the tests parse against: the program's real list is longer and
// in a different order, which is the point -- nothing here may depend on an index.
@(private = "file")
T_FG := []string{"Text_Primary", "Text_Muted", "Accent", "Warning", "Danger", "Success", "Syn_Keyword", "Syn_String", "Syn_Number", "Syn_Comment", "Syn_Type", "Syn_Punct", "Syn_Json_Key"}
@(private = "file")
T_FILL := []string{"Bg_Base", "Selection_Doc", "Md_Code_Bg"}
@(private = "file")
T_ROLES := Lang_Roles{T_FG, T_FILL}

@(private = "file")
role :: proc(name: string) -> u8 {
	r, ok := lang_role_index(T_ROLES, name)
	assert(ok, name)
	return r
}

@(private = "file")
parse_ok :: proc(t: ^testing.T, src: string) -> (Lang_Def, bool) {
	d, errs, _, ok := lang_parse(src, T_ROLES)
	if !ok {
		for e in errs {testing.expectf(t, false, "unexpected error line %d: %s", e.line, e.msg)}
	}
	return d, ok
}

// The FIRST error must be on `line` and contain `frag`.
@(private = "file")
parse_err :: proc(t: ^testing.T, src: string, line: int, frag: string) {
	d, errs, _, ok := lang_parse(src, T_ROLES)
	if ok {
		testing.expectf(t, false, "want an error containing %q on line %d, the definition loaded", frag, line)
		lang_destroy(&d)
		return
	}
	if len(errs) == 0 {
		testing.expectf(t, false, "ok=false with no error")
		return
	}
	e := errs[0]
	testing.expectf(t, e.line == line && strings.contains(e.msg, frag), "want line %d %q, got line %d %q", line, frag, e.line, e.msg)
}

@(private = "file")
HEAD :: "format = 1\nid = \"t\"\nname = \"T\"\n"

// The role covering every byte of `sub` (first occurrence) in `line`.
@(private = "file")
role_of :: proc(d: ^Lang_Def, line: string, sub: string, state: Lex_State = .Normal) -> u8 {
	toks: [512]Token
	n, _ := lex_lang(d, transmute([]u8)line, state, toks[:])
	at := strings.index(line, sub)
	assert(at >= 0, sub)
	return lang_role_at(toks[:n], at, len(sub))
}

@(private = "file")
toks_valid :: proc(toks: []Token, line_len: int) -> bool {
	prev := 0
	for t in toks {
		if t.start < prev || t.len <= 0 || t.start + t.len > line_len || t.kind != .Lang {return false}
		prev = t.start + t.len
	}
	return true
}

// --- the file grammar ----------------------------------------------------------

@(test)
test_lang_minimal_and_files :: proc(t: ^testing.T) {
	src := "\xEF\xBB\xBF# a comment\r\nformat = 1  # trailing\r\nid = \"my-lang\"\r\nname = \"My Lang\"\r\n\r\n[files]\r\nextensions = [\".ML\", \".mll\",]\r\nfilenames = [\r\n  \"Mlfile\", # one\r\n  'Other'\r\n]\r\nfence = [\"ml\"]\r\n"
	d, ok := parse_ok(t, src)
	if !ok {return}
	defer lang_destroy(&d)
	testing.expect(t, d.id == "my-lang" && d.name == "My Lang" && d.format == 1)
	testing.expect(t, len(d.extensions) == 2 && d.extensions[0] == ".ml", "extensions lower-cased")
	testing.expect(t, len(d.filenames) == 2 && d.filenames[1] == "Other")
	testing.expect(t, len(d.fences) == 1 && d.fences[0] == "ml")
	testing.expect(t, !d.stateful)
}

@(test)
test_lang_every_error_has_its_line :: proc(t: ^testing.T) {
	parse_err(t, "id = \"x\"\nformat = 1\nname = \"x\"\n", 1, "first setting must be format")
	parse_err(t, "format = 2\nid = \"x\"\nname = \"x\"\n", 1, "newer Newtpad (format 2")
	parse_err(t, "format = 1\nname = \"x\"\n", 1, "id is missing")
	parse_err(t, "format = 1\nid = \"x\"\n", 1, "name is missing")
	parse_err(t, "format = 1\nid = \"Bad Id\"\nname = \"x\"\n", 2, "id may only hold")
	parse_err(t, HEAD + "name = \"again\"\n", 4, "name is set twice")
	parse_err(t, HEAD + "[files]\n[files]\n", 5, "appears twice")
	parse_err(t, HEAD + "[region]\n", 4, "write [[region]]")
	parse_err(t, HEAD + "[[files]]\n", 4, "write [files]")
	parse_err(t, HEAD + "[files]\nextensions = { a = 1 }\n", 5, "inline tables")
	parse_err(t, HEAD + "[files]\na.b = 1\n", 5, "dotted keys")
	parse_err(t, HEAD + "[detect]\nmin_matches = 1.5\n", 5, "whole numbers")
	parse_err(t, HEAD + "[[match]]\npattern = 'abc\nrole = \"Accent\"\n", 5, "unterminated")
	parse_err(t, HEAD + "[[match]]\npattern = \"\\d+\"\nrole = \"Accent\"\n", 5, "unknown escape")
	parse_err(t, HEAD + "[syntax]\nnumbers = \"yes\"\n", 5, "numbers takes true or false")
	parse_err(t, HEAD + "[syntax]\nnumbers = true false\n", 5, "unexpected text after")
	parse_err(t, HEAD + "[files]\nextensions = [1]\n", 5, "only hold strings")
	parse_err(t, HEAD + "[files]\nextensions = [\"py\"]\n", 5, "start with a dot")
	parse_err(t, HEAD + "[[keywords]]\nrole = \"Syn_Keywrd\"\nwords = [\"a\"]\n", 5, "unknown role \"Syn_Keywrd\"")
	parse_err(t, HEAD + "[[keywords]]\nrole = \"Bg_Base\"\nwords = [\"a\"]\n", 5, "background role")
	parse_err(t, HEAD + "[[keywords]]\nrole = \"#ff0000\"\nwords = [\"a\"]\n", 5, "roles, not colors")
	parse_err(t, HEAD + "[[keywords]]\nrole = \"Syn_Keyword\"\nwords = [\"a-b\"]\n", 4, "not a word character")
	parse_err(t, HEAD + "[[keywords]]\nrole = \"Syn_Keyword\"\n", 4, "needs words")
	parse_err(t, HEAD + "[[region]]\nrole = \"Syn_String\"\nbegin = '\"'\nmultiline = true\n", 4, "multiline region needs an end")
	parse_err(t, HEAD + "[[region]]\nrole = \"Syn_String\"\nbegin = '/*'\nend = '*/'\nnest = true\n", 4, "nest = true needs multiline")
	parse_err(t, HEAD + "[[region]]\nrole = \"Syn_String\"\nbegin = '\"'\nend = '\"'\nmultiline = true\nnest = true\n", 4, "different from begin")
	parse_err(t, HEAD + "[[region]]\nrole = \"Syn_String\"\nbegin = '123456789'\n", 6, "begin must be 1 to 8")
	parse_err(t, HEAD + "[[match]]\npattern = '(a)(b)'\nroles = [\"\", \"Accent\", \"Accent\", \"Accent\"]\n", 6, "only 2 group")
	parse_err(t, HEAD + "[[match]]\npattern = 'a'\n", 4, "exactly one of role or roles")
	parse_err(t, HEAD + "[[match]]\npattern = 'a^'\nrole = \"Accent\"\n", 5, "'^' is only allowed")
	parse_err(t, HEAD + "[[match]]\npattern = 'a{256}'\nrole = \"Accent\"\n", 5, "larger than 255")
	parse_err(t, HEAD + "[detect]\nmin_matches = 2\n", 5, "min_matches needs sample_line")
	parse_err(t, HEAD + "[[sample]]\nline = 'x'\nexpect = [\"x\"]\n", 6, "text=Role")
	parse_err(t, HEAD + "[[match]]\npattern = 'x'\nrole = \"Accent\"\nto_eol = true\n[[match]]\npattern = 'y'\nroles = [\"\", \"Accent\"]\n", 10, "only 0 group")
	// Caps.
	{
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, HEAD)
		for k in 0 ..< LANG_MATCHES_MAX + 1 {fmt.sbprintf(&b, "[[match]]\npattern = 'a%d'\nrole = \"Accent\"\n", k)}
		parse_err(t, strings.to_string(b), 4 + 3 * LANG_MATCHES_MAX, "more than 32 [[match]]")
	}
	{
		big := strings.repeat("# padding padding padding padding padding padding padding\n", 1200, context.temp_allocator)
		parse_err(t, strings.concatenate({HEAD, big}, context.temp_allocator), 0, "larger than 64 KB")
	}
}

@(test)
test_lang_warnings_do_not_block :: proc(t: ^testing.T) {
	src := HEAD + "color = \"x\"\n[future]\nwhatever = 1\n[[match]]\npattern = 'ERROR'\nrole = \"Danger\"\n[[sample]]\nline = 'an ERROR here'\nexpect = [\"ERROR=Danger\", \"here=Accent\", \"zzz=Accent\"]\n"
	d, errs, warns, ok := lang_parse(src, T_ROLES)
	defer lang_destroy(&d)
	testing.expectf(t, ok && len(errs) == 0, "loads despite warnings (%v)", errs)
	lines: [dynamic]int
	defer delete(lines)
	for w in warns {append(&lines, w.line)}
	// unknown key (4), unknown table (5), two sample mismatches (10)
	testing.expectf(t, len(warns) == 4 && warns[0].line == 4 && warns[1].line == 5 && warns[2].line == 10, "warnings with lines, got %v", warns)
	testing.expect(t, strings.contains(warns[2].msg, "uncolored") || strings.contains(warns[3].msg, "uncolored"))
}

// --- the pattern language ---------------------------------------------------------

@(private = "file")
pm :: proc(pat, s: string, at := 0, ci := false) -> (end: int, ok: bool, caps: Pat_Caps) {
	p: Pat_Prog
	e := pat_compile(pat, ci, &p)
	assert(e == "", e)
	word: [4]u64
	for c in 0 ..< 256 {
		b := u8(c)
		if (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_' || b >= 0x80 {word[b >> 6] |= u64(1) << (b & 63)}
	}
	steps := 0
	end, ok, _ = pat_match(&p, transmute([]u8)s, at, &word, &steps, LANG_ROW_STEPS, &caps)
	return
}

@(test)
test_pat_semantics :: proc(t: ^testing.T) {
	e, ok, caps := pm(`\d{4}-\d\d`, "2026-12 x")
	testing.expect(t, ok && e == 7)
	// POSSESSIVE: \w+ eats the x and never gives it back.
	_, ok, _ = pm(`\w+x`, "abcx")
	testing.expect(t, !ok, `\w+x never matches (possessive)`)
	// ORDERED CHOICE: the first alternative that MATCHES is committed -- a later
	// failure never comes back to try the next one.
	e, ok, _ = pm(`\d+(s|ms)\b`, "30ms")
	testing.expect(t, ok && e == 4, "(s|ms): s fails at m, so ms is tried")
	_, ok, _ = pm(`\d+(m|ms)\b`, "30ms")
	testing.expect(t, !ok, "(m|ms)\\b: m matches and is committed; \\b then fails and ms is never tried")
	e, ok, _ = pm(`\d+(ms|s)\b`, "30ms")
	testing.expect(t, ok && e == 4, "(ms|s): longer first")
	// An unset group keeps its number: (a)|(b) on "b" -> group 1 empty, group 2 = b.
	e, ok, caps = pm(`(a)|(b)`, "b")
	testing.expectf(t, ok && caps[1][0] == -1 && caps[2][0] == 0 && caps[2][1] == 1, "unset group 1, set group 2 (%v)", caps)
	// A group that matched inside a branch that then FAILED is cleared, not left
	// holding the abandoned span: ((a)b|ac) on "ac" -> group 2 unset.
	_, ok, caps = pm(`((a)b|ac)`, "ac")
	testing.expectf(t, ok && caps[1] == {0, 2} && caps[2][0] == -1, "an abandoned branch's group is unset (%v)", caps)
	// Nested groups are numbered by '('.
	_, ok, caps = pm(`((\d+)-(\d+))`, "12-345")
	testing.expect(t, ok && caps[1] == {0, 6} && caps[2] == {0, 2} && caps[3] == {3, 6})
	// ^ only at the slice start.
	_, ok, _ = pm(`^a`, "ba", 1)
	testing.expect(t, !ok, "^ never matches mid-line")
	_, ok, _ = pm(`^a`, "ab", 0)
	testing.expect(t, ok)
	// Classes, ranges, negation, escapes.
	e, ok, _ = pm(`[^\]]+\]`, "worker-3] x")
	testing.expect(t, ok && e == 9)
	e, ok, _ = pm(`[a-c\d_]+`, "ab1_c-")
	testing.expect(t, ok && e == 5)
	e, ok, _ = pm(`\h{8}`, "deadBEEF!")
	testing.expect(t, ok && e == 8)
	e, ok, _ = pm(`\u\l+`, "Hello")
	testing.expect(t, ok && e == 5)
	// `.` consumes a whole UTF-8 sequence.
	e, ok, _ = pm(`.`, "é!")
	testing.expect(t, ok && e == 2, ". takes the whole UTF-8 sequence")
	// \b
	_, ok, _ = pm(`\bin\b`, "inside")
	testing.expect(t, !ok)
	e, ok, _ = pm(`\bin\b`, "in x")
	testing.expect(t, ok && e == 2)
	// Case folding is compiled in.
	e, ok, _ = pm(`error`, "ERROR", 0, true)
	testing.expect(t, ok && e == 5)
	// {n,m}, {n,}, ?
	e, ok, _ = pm(`a{2,3}`, "aaaa")
	testing.expect(t, ok && e == 3)
	e, ok, _ = pm(`a{2,}b?`, "aaaab")
	testing.expect(t, ok && e == 5)
	_, ok, _ = pm(`a{2}`, "a")
	testing.expect(t, !ok)
	// A repeated group stops when an iteration consumes nothing.
	e, ok, _ = pm(`(a?)*b`, "aab")
	testing.expect(t, ok && e == 3)
}

@(test)
test_pat_compile_caps :: proc(t: ^testing.T) {
	p: Pat_Prog
	testing.expect(t, strings.contains(pat_compile(strings.repeat("a", 201, context.temp_allocator), false, &p), "200"))
	testing.expect(t, strings.contains(pat_compile(strings.repeat("a", 129, context.temp_allocator), false, &p), "128 parts"))
	testing.expect(t, strings.contains(pat_compile("(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)", false, &p), "9 groups"))
	testing.expect(t, strings.contains(pat_compile("(((((a)))))", false, &p), "4 deep"))
	testing.expect(t, pat_compile("((((a))))", false, &p) == "")
	testing.expect(t, strings.contains(pat_compile("a{3,2}", false, &p), "smaller"))
	testing.expect(t, strings.contains(pat_compile("a++", false, &p), "two quantifiers"))
	testing.expect(t, strings.contains(pat_compile("*a", false, &p), "nothing to repeat"))
	testing.expect(t, strings.contains(pat_compile("(a", false, &p), "missing ')'"))
	testing.expect(t, strings.contains(pat_compile("a)", false, &p), "unbalanced"))
	testing.expect(t, strings.contains(pat_compile("[]", false, &p), "empty"))
	testing.expect(t, strings.contains(pat_compile("[é]", false, &p), "ASCII"))
	testing.expect(t, strings.contains(pat_compile(`\q`, false, &p), "unknown escape"))
	testing.expect(t, strings.contains(pat_compile(`\b+`, false, &p), "cannot be repeated"))
	testing.expect(t, strings.contains(pat_compile(`a\`, false, &p), "lone"))
}

// --- the engine -----------------------------------------------------------------

@(private = "file")
TOY :: HEAD + `
[files]
extensions = [".toy"]

[syntax]
line_comment = ["//"]
operators = "+-*/=<>!"
punctuation = "(){}[],;"

[[keywords]]
role = "Syn_Keyword"
words = ["let", "fn", "if", "else", "return", "while"]

[[keywords]]
role = "Syn_Type"
case = "insensitive"
words = ["int", "str"]

[[region]]
role = "Syn_Comment"
begin = "/*"
end = "*/"
multiline = true

[[region]]
role = "Syn_String"
begin = '"'
end = '"'
escape = '\'

[[match]]
pattern = '\b\u[\w]*'
role = "Syn_Type"
`

@(test)
test_lang_engine_toy :: proc(t: ^testing.T) {
	d, ok := parse_ok(t, TOY)
	if !ok {return}
	defer lang_destroy(&d)
	l := `let x = "a \" b" + 42 // let me`
	testing.expect(t, role_of(&d, l, "let") == role("Syn_Keyword"))
	testing.expect(t, role_of(&d, l, `"a \" b"`) == role("Syn_String"), "escape keeps the string open")
	testing.expect(t, role_of(&d, l, "42") == role("Syn_Number"))
	testing.expect(t, role_of(&d, l, "// let me") == role("Syn_Comment"), "a keyword inside a comment is comment")
	testing.expect(t, role_of(&d, l, "=") == role("Syn_Punct"))
	testing.expect(t, role_of(&d, "fn f(x: INT) -> Foo", "INT") == role("Syn_Type"), "case-insensitive group")
	testing.expect(t, role_of(&d, "fn f(x: INT) -> Foo", "Foo") == role("Syn_Type"), "a match")
	testing.expect(t, role_of(&d, "letter", "letter") == LANG_ROLE_NONE, "keywords are whole words")
	// An operator run is one token.
	toks: [64]Token
	n, _ := lex_lang(&d, transmute([]u8)string("a <= b"), .Normal, toks[:])
	testing.expect(t, n == 1 && toks[0].start == 2 && toks[0].len == 2)
	// Multi-line comment: open, carry, close.
	n1, s1 := lex_lang(&d, transmute([]u8)string("x /* open"), .Normal, toks[:])
	testing.expect(t, s1 != .Normal && n1 == 1 && toks[0].start == 2)
	n2, s2 := lex_lang(&d, transmute([]u8)string("still \"in\" it"), s1, toks[:])
	testing.expect(t, s2 == s1 && n2 == 1 && toks[0].len == 13, "a string inside a comment is comment")
	n3, s3 := lex_lang(&d, transmute([]u8)string("done */ let"), s2, toks[:])
	testing.expect(t, s3 == .Normal && n3 == 2 && toks[1].role == role("Syn_Keyword"))
	// A string does not cross a line: unterminated runs to the end and closes.
	_, s4 := lex_lang(&d, transmute([]u8)string(`"open`), .Normal, toks[:])
	testing.expect(t, s4 == .Normal)
}

@(test)
test_lang_engine_invariants :: proc(t: ^testing.T) {
	d, ok := parse_ok(t, TOY)
	if !ok {return}
	defer lang_destroy(&d)
	lines := []string{`let a = "x /* y" /* real`, `  still */ fn "s" 1.5e3 0x1F`, `a /* b */ c /* d`, `// x /* y`}
	// Zero-capacity out: the state is computed regardless of emission.
	st_full, st_zero := Lex_State.Normal, Lex_State.Normal
	toks: [512]Token
	for l in lines {
		n: int
		n, st_full = lex_lang(&d, transmute([]u8)l, st_full, toks[:])
		testing.expectf(t, toks_valid(toks[:n], len(l)), "tokens sorted and in bounds on %q", l)
		_, st_zero = lex_lang(&d, transmute([]u8)l, st_zero, nil)
		testing.expectf(t, st_full == st_zero, "state with no out matches state with out on %q", l)
		// And with no step budget at all: matches never move state.
		_, s0 := lex_lang_limit(&d, transmute([]u8)l, .Normal, toks[:], 0)
		_, s1 := lex_lang(&d, transmute([]u8)l, .Normal, toks[:])
		testing.expectf(t, s0 == s1, "state independent of the budget on %q", l)
	}
	// CRLF parity with LF.
	for l in lines {
		a: [64]Token
		b: [64]Token
		na, sa := lex_lang(&d, transmute([]u8)l, .Normal, a[:])
		crlf := strings.concatenate({l, "\r"}, context.temp_allocator)
		nb, sb := lex_lang(&d, transmute([]u8)crlf, .Normal, b[:])
		same := na == nb && sa == sb
		for k in 0 ..< min(na, nb) {if a[k] != b[k] {same = false}}
		testing.expectf(t, same, "CRLF lexes like LF: %q", l)
	}
}

@(test)
test_lang_regions_nest_toggle_prefix :: proc(t: ^testing.T) {
	src := HEAD + `
[[region]]
role = "Syn_Comment"
begin = "--[["
end = "]]"
multiline = true
nest = true
[[region]]
role = "Syn_Comment"
begin = "--"
[[region]]
role = "Syn_String"
begin = '"""'
end = '"""'
multiline = true
prefix = "rRbB"
[[region]]
role = "Syn_String"
begin = "'"
end = "'"
escape = "'"
`
	d, ok := parse_ok(t, src)
	if !ok {return}
	defer lang_destroy(&d)
	toks: [64]Token
	// Longest begin first: --[[ beats --.
	_, s := lex_lang(&d, transmute([]u8)string("x --[[ a --[[ b ]]"), .Normal, toks[:])
	ml, depth := lang_state_decode(s)
	testing.expectf(t, ml == 1 && depth == 1, "nested: one level still open (ml %d depth %d)", ml, depth)
	_, s = lex_lang(&d, transmute([]u8)string("]] code"), s, toks[:])
	testing.expect(t, s == .Normal)
	testing.expect(t, role_of(&d, "x -- comment", "-- comment") == role("Syn_Comment"))
	// Toggle with a prefix.
	n, s2 := lex_lang(&d, transmute([]u8)string(`v = rb"""doc`), .Normal, toks[:])
	testing.expect(t, s2 != .Normal && n == 1 && toks[0].start == 4, "the prefix is colored with the string")
	_, s3 := lex_lang(&d, transmute([]u8)string(`end"""`), s2, toks[:])
	testing.expect(t, s3 == .Normal)
	testing.expect(t, role_of(&d, `bar"""x"""`, "bar") == LANG_ROLE_NONE, "a prefix only counts at a word start")
	// Doubled-quote escape.
	testing.expect(t, role_of(&d, `'it''s' x`, `'it''s'`) == role("Syn_String"))
	testing.expect(t, role_of(&d, `'a' x`, "x") == LANG_ROLE_NONE)
	// Resync: a toggle and a nesting region make every anchor untrustworthy.
	testing.expect(t, d.stateful && d.resync_reject_all)
	testing.expect(t, !lang_resync_valid(&d, transmute([]u8)string("a ]] b"), 4))
}

// Each untrustworthy shape ALONE must make every anchor untrustworthy: with
// several regions the "different ends" rule fires too and would hide a missing
// toggle or nest rule.
@(test)
test_lang_resync_single_shapes :: proc(t: ^testing.T) {
	{
		d, ok := parse_ok(t, HEAD + "[[region]]\nrole = \"Syn_String\"\nbegin = '\"\"\"'\nend = '\"\"\"'\nmultiline = true\n")
		if !ok {return}
		defer lang_destroy(&d)
		testing.expect(t, d.stateful && d.resync_reject_all, "a lone toggle (begin == end) trusts no anchor: \"\"\" opens as often as it closes")
		testing.expect(t, !lang_resync_valid(&d, transmute([]u8)string(`x = """`), 7))
	}
	{
		d, ok := parse_ok(t, HEAD + "[[region]]\nrole = \"Syn_Comment\"\nbegin = '/*'\nend = '*/'\nmultiline = true\nnest = true\n")
		if !ok {return}
		defer lang_destroy(&d)
		testing.expect(t, d.stateful && d.resync_reject_all, "a lone nesting region trusts no anchor: the depth is the fact one line cannot see")
		testing.expect(t, !lang_resync_valid(&d, transmute([]u8)string("/* a */ b"), 7))
	}
}

@(test)
test_lang_resync_valid :: proc(t: ^testing.T) {
	d, ok := parse_ok(t, TOY)
	if !ok {return}
	defer lang_destroy(&d)
	testing.expect(t, d.stateful && !d.resync_reject_all && d.anchor == "*/")
	ok1 := lang_resync_valid(&d, transmute([]u8)string("still */ code"), 8)
	testing.expect(t, ok1, "a bare */ closes")
	ok2 := lang_resync_valid(&d, transmute([]u8)string(`s = "*/";`), 7)
	testing.expect(t, !ok2, "*/ inside a string is rejected")
	ok3 := lang_resync_valid(&d, transmute([]u8)string("x // */"), 7)
	testing.expect(t, !ok3, "*/ inside a line comment is rejected")
	ok4 := lang_resync_valid(&d, transmute([]u8)string("/* c */ x"), 7)
	testing.expect(t, ok4, "a same-line comment closing there is fine")
	ok5 := lang_resync_valid(&d, transmute([]u8)string("abc"), 2)
	testing.expect(t, !ok5, "not an anchor at all")
}

@(private = "file")
LOG :: HEAD + `
[detect]
sample_line = '^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d'
min_matches = 3

[syntax]
numbers = false

[[match]]
pattern = '^(\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d([.,]\d+)?)\s+(\w+)\s+\[([^\]]+)\]'
roles = ["", "Text_Muted", "", "@level", "Accent"]

[levels]
ERROR = "Danger"
WARN = "Warning"
INFO = "Success"

[[match]]
pattern = '\b\d+(\.\d+)?(ms|us|s)\b'
role = "Syn_Number"

[[match]]
pattern = 'Exception:'
role = "Danger"
to_eol = true

[[sample]]
line = '2026-12-09 14:03:22,481 ERROR [worker-3] connect timed out after 30.0s'
expect = ["ERROR=Danger", "worker-3=Accent", "30.0s=Syn_Number", "2026-12-09 14:03:22,481=Text_Muted"]
`

@(test)
test_lang_matches_levels_eol :: proc(t: ^testing.T) {
	d, errs, warns, ok := lang_parse(LOG, T_ROLES)
	defer lang_destroy(&d)
	testing.expectf(t, ok && len(warns) == 0, "the log definition loads and its sample passes (%v %v)", errs, warns)
	l := "2026-12-09 14:03:22 INFO [main] started in 120ms"
	testing.expect(t, role_of(&d, l, "INFO") == role("Success"))
	testing.expect(t, role_of(&d, l, "main") == role("Accent"))
	testing.expect(t, role_of(&d, l, "120ms") == role("Syn_Number"))
	testing.expect(t, role_of(&d, "2026-12-09 14:03:22 BOGUS [x] y", "BOGUS") == LANG_ROLE_NONE, "an unknown level stays uncolored")
	testing.expect(t, role_of(&d, "x 2026-12-09 14:03:22 INFO [x]", "INFO") == LANG_ROLE_NONE, "^ is the start of the line")
	testing.expect(t, role_of(&d, "boom Exception: bad 5s", "Exception: bad 5s") == role("Danger"), "to_eol paints the rest")
	// Detect: 3 of the first 8 non-blank lines.
	yes := "2026-12-09 14:03:22 INFO a\n\n2026-12-09 14:03:23 INFO b\n2026-12-09 14:03:24 WARN c\n"
	no := "2026-12-09 14:03:22 INFO a\nhello\n"
	testing.expect(t, detect_once(&d, transmute([]u8)string(yes)))
	testing.expect(t, !detect_once(&d, transmute([]u8)string(no)))
}

@(test)
test_lang_match_never_hides_structure :: proc(t: ^testing.T) {
	src := HEAD + `
[[region]]
role = "Syn_Comment"
begin = "/*"
end = "*/"
multiline = true
[[match]]
pattern = '.*'
role = "Accent"
`
	d, ok := parse_ok(t, src)
	if !ok {return}
	defer lang_destroy(&d)
	toks: [16]Token
	n, s := lex_lang(&d, transmute([]u8)string("abc /* x"), .Normal, toks[:])
	testing.expect(t, s != .Normal, "the comment opens even though .* would have eaten it")
	testing.expect(t, n == 2 && toks[0].len == 4 && toks[1].role == role("Syn_Comment"))
}

@(test)
test_lang_budget :: proc(t: ^testing.T) {
	// Every rule agrees up to its last node and fails there: the adversarial case.
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, HEAD)
	for k in 0 ..< LANG_MATCHES_MAX {fmt.sbprintf(&b, "[[match]]\npattern = 'a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b%d'\nrole = \"Accent\"\n", k)}
	d, ok := parse_ok(t, strings.to_string(b))
	if !ok {return}
	defer lang_destroy(&d)
	line := strings.repeat("a", 2048, context.temp_allocator)
	toks: [512]Token
	before := d.budget_hits
	lex_lang(&d, transmute([]u8)line, .Normal, toks[:])
	testing.expectf(t, lang_last_steps <= LANG_ROW_STEPS + 1, "steps bounded by the budget (%d)", lang_last_steps)
	testing.expect(t, lang_last_budget_hit && d.budget_hits == before + 1, "the hit is counted")
}

@(test)
test_lang_budget_rest_uncolored :: proc(t: ^testing.T) {
	// Once the budget is out NOTHING further on the row is colored -- not a
	// string, not a keyword, not a comment -- yet the state still comes out right.
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, HEAD + "[syntax]\nline_comment = [\"#\"]\n[[keywords]]\nrole = \"Syn_Keyword\"\nwords = [\"if\"]\n[[region]]\nrole = \"Syn_String\"\nbegin = '\"'\nend = '\"'\n[[region]]\nrole = \"Syn_Comment\"\nbegin = \"/*\"\nend = \"*/\"\nmultiline = true\n")
	for k in 0 ..< LANG_MATCHES_MAX {fmt.sbprintf(&b, "[[match]]\npattern = 'a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b%d'\nrole = \"Accent\"\n", k)}
	d, ok := parse_ok(t, strings.to_string(b))
	if !ok {return}
	defer lang_destroy(&d)
	line := strings.concatenate({"if ", strings.repeat("a", 2048, context.temp_allocator), " if \"s\" /* c"}, context.temp_allocator)
	cut := 3 + 2048
	toks: [64]Token
	n, st := lex_lang(&d, transmute([]u8)line, .Normal, toks[:])
	testing.expect(t, lang_last_budget_hit, "the row is flagged")
	testing.expect(t, n >= 1 && toks[0].start == 0 && toks[0].role == role("Syn_Keyword"), "what came before the budget ran out keeps its color")
	for k in 0 ..< n {testing.expectf(t, toks[k].start + toks[k].len <= cut, "token %d (%d+%d) is past the budget's end", k, toks[k].start, toks[k].len)}
	testing.expect(t, st != .Normal, "the comment still opens: the next line's state is right")
}

@(test)
test_lang_detect_shebang_first_line :: proc(t: ^testing.T) {
	d, ok := parse_ok(t, HEAD + "[detect]\nshebang = [\"python3\", \"python\"]\nfirst_line = '^<\\?php'\n")
	if !ok {return}
	defer lang_destroy(&d)
	testing.expect(t, detect_once(&d, transmute([]u8)string("#!/usr/bin/env python3\nprint(1)\n")))
	testing.expect(t, detect_once(&d, transmute([]u8)string("#!/usr/bin/python\n")))
	testing.expect(t, !detect_once(&d, transmute([]u8)string("#!/bin/sh\n")))
	testing.expect(t, detect_once(&d, transmute([]u8)string("\n\n<?php echo 1;\n")))
	testing.expect(t, !detect_once(&d, transmute([]u8)string("x <?php\n")))
}

@(test)
test_lang_detect_confirm_line :: proc(t: ^testing.T) {
	d, ok := parse_ok(t, HEAD + "[detect]\nfirst_line = '^--- '\nconfirm_line = '^(\\+\\+\\+ |@@ )'\n")
	if !ok {return}
	defer lang_destroy(&d)
	testing.expect(t, detect_once(&d, transmute([]u8)string("--- a/x\n+++ b/x\n@@ -1 +1 @@\n")), "first line and a second signal")
	testing.expect(t, !detect_once(&d, transmute([]u8)string("--- notes\nbuy milk\n")), "the first line alone is not enough")
	testing.expect(t, !detect_once(&d, transmute([]u8)string("+++ \n")), "the second signal alone is not enough")
	// The confirm must be ANOTHER line: a pattern both lines share does not confirm itself.
	e, eok := parse_ok(t, HEAD + "[detect]\nfirst_line = '^FROM '\nconfirm_line = '^(FROM|RUN) '\n")
	if !eok {return}
	defer lang_destroy(&e)
	testing.expect(t, !detect_once(&e, transmute([]u8)string("FROM the desk of Ann\nhello\n")))
	testing.expect(t, detect_once(&e, transmute([]u8)string("FROM alpine\nRUN true\n")))
	x, errs, _, xok := lang_parse(HEAD + "[detect]\nconfirm_line = 'x'\n", T_ROLES)
	if xok {lang_destroy(&x)}
	testing.expect(t, !xok && len(errs) == 1, "confirm_line alone is an error")
}

@(test)
test_lang_name_refuses_unprintable :: proc(t: ^testing.T) {
	for bad in ([?]string{"a\x00b", "a\xffb", "a\xc3", "a\x1bb", "a\x7fb"}) {
		src := strings.concatenate({"format = 1\nid = \"t\"\nname = '", bad, "'\n"}, context.temp_allocator)
		d, errs, _, ok := lang_parse(src, T_ROLES)
		if ok {lang_destroy(&d)}
		testing.expectf(t, !ok && len(errs) == 1 && errs[0].line == 3, "name %q is refused (%v)", bad, errs)
	}
	d, ok := parse_ok(t, "format = 1\nid = \"t\"\nname = 'Café Log'\n")
	if ok {lang_destroy(&d)}
}

@(test)
test_lang_detect_shared_budget :: proc(t: ^testing.T) {
	// One counter across definitions: once a pathological one spends it, the
	// next answers no instead of spending its own LANG_DETECT_STEPS.
	bad, ok := parse_ok(t, HEAD + "[detect]\nsample_line = 'a*a*a*a*a*a*a*a*a*a*a*a*a*a*a*b'\nmin_matches = 8\n")
	if !ok {return}
	defer lang_destroy(&bad)
	good, gok := parse_ok(t, HEAD + "[detect]\nfirst_line = '^a'\n")
	if !gok {return}
	defer lang_destroy(&good)
	b := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 8 {strings.write_string(&b, strings.repeat("a", 4000, context.temp_allocator));strings.write_byte(&b, '\n')}
	s := transmute([]u8)strings.to_string(b)
	n := 0
	testing.expect(t, !lang_detect(&bad, s, &n))
	testing.expectf(t, n >= LANG_DETECT_STEPS && n <= LANG_DETECT_STEPS + 64, "the first spends the shared budget (%d)", n)
	testing.expect(t, !lang_detect(&good, s, &n), "...and the next gets none of its own")
	m := 0
	testing.expect(t, lang_detect(&good, s, &m), "with a fresh counter it matches")
}

// Random definitions crossed with random lines: never a crash, a bad token, a
// budget overrun, or a state that depends on the budget or on `out`.
@(test)
test_lang_fuzz_small :: proc(t: ^testing.T) {
	r := rand.create(12345)
	context.random_generator = rand.default_random_generator(&r)
	bad := lang_fuzz(1500, 40, T_ROLES, proc(msg: string) {fmt.println("FUZZ:", msg)})
	testing.expectf(t, bad == 0, "%d fuzz failures", bad)
}

