#+build-project-name !product
package base

import "core:strings"
import "core:testing"

// lex_c's Prism kinds: what an extended theme (Obsidian Dark and
// Light) draws, each case read off the reference dumps in
// tools/obsidian-ref/ref/*/code-*.json. The pre-6du kinds stay asserted in
// lex_c_test.odin through legacy_view; these are the other half.

Prism_Golden :: struct {
	sub:  string,
	kind: Token_Kind,
}

// Every `want` substring, in order, must be exactly one token of that kind
// (.None: no token touches it).
prism_golden :: proc(t: ^testing.T, kw: ^Keyword_Set, line: string, want: []Prism_Golden, loc := #caller_location) {
	toks: [256]Token
	n, _ := lex_c(transmute([]u8)line, .Normal, kw, toks[:])
	prism_check(t, line, toks[:n], want, loc)
}

// The check itself, for any lexer's tokens.
prism_check :: proc(t: ^testing.T, line: string, toks: []Token, want: []Prism_Golden, loc := #caller_location) {
	n := len(toks)
	from := 0
	for g in want {
		rel := strings.index(line[from:], g.sub)
		if rel < 0 {
			testing.expectf(t, false, "%q: %q not found", line, g.sub, loc = loc)
			continue
		}
		at := from + rel
		// The tokens touching the range must tile it exactly, all of one kind
		// (an overlay may cut one Prism span at an old token's edge).
		got := Token_Kind.None
		exact := g.kind == .None
		pos := at
		for tk in toks[:n] {
			// .Unstyled is plain: as good as no token (want .None).
			if tk.kind == .Unstyled || !(tk.start < at + len(g.sub) && at < tk.start + tk.len) {continue}
			if pos == at {got, exact = tk.kind, true}
			exact = exact && tk.start == pos && tk.kind == got && tk.start + tk.len <= at + len(g.sub)
			pos = tk.start + tk.len
		}
		if got != .None {exact = exact && pos == at + len(g.sub)}
		testing.expectf(t, got == g.kind && exact, "%q: %q is %v (exact %v), want %v", line, g.sub, got, exact, g.kind, loc = loc)
		from = at + len(g.sub)
	}
}

@(test)
test_lex_c_prism_c :: proc(t: ^testing.T) {
	kw := C_KW
	prism_golden(t, &kw, `#include <stdio.h>`, {{"#", .Property}, {"include", .Keyword}, {"<stdio.h>", .String}})
	prism_golden(t, &kw, `#define MAX(a, b) ((a) > (b) ? (a) : (b))`, {{"define", .Keyword}, {"MAX", .Function}, {"a", .Property}, {">", .Operator}, {"?", .Operator}, {":", .Operator}})
	prism_golden(t, &kw, `static int bump(counter_t *c, int by) {`, {{"static", .Keyword}, {"int", .Keyword}, {"bump", .Function}, {"counter_t", .Type}, {"*", .Operator}, {"c", .None}})
	prism_golden(t, &kw, `c->count += by; return c == 0 && true;`, {{"->", .Operator}, {"+=", .Operator}, {"==", .Operator}, {"&&", .Operator}, {"true", .Number}})
	prism_golden(t, &kw, `printf ("x"); s.len = 1;`, {{"printf", .Function}, {".", .Punct}, {"len", .None}, {"=", .Operator}})
}

@(test)
test_lex_c_prism_js_ts :: proc(t: ^testing.T) {
	js := JS_KW
	prism_golden(t, &js, `const re = /a\/b/g; if (x === undefined) MAX_N.push(y)`, {{"re", .None}, {"=", .Operator}, {`/a\/b/g`, .Important}, {"===", .Operator}, {"undefined", .Keyword}, {"MAX_N", .Constant}, {"push", .Function}})
	prism_golden(t, &js, `a.b // c`, {{"b", .Function}, {"// c", .Comment}})
	ts := TS_KW
	prism_golden(t, &ts, `let n: number = console.log(1)`, {{":", .Operator}, {"number", .Function}, {"console", .Function}})
}

@(test)
test_lex_c_prism_other_languages :: proc(t: ^testing.T) {
	g := GO_KW
	prism_golden(t, &g, `type Shape struct { x, _ := iota, nil }`, {{"Shape", .None}, {":", .Operator}, {"=", .Operator}, {"iota", .Number}, {"nil", .Number}})
	r := RUST_KW
	prism_golden(t, &r, `fn add(&mut self) -> usize { println!("x"); HashMap::new() }`, {{"add", .Function}, {"&", .Operator}, {"->", .Punct}, {"usize", .Keyword}, {"println!", .Property}, {"HashMap", .Type}})
	j := JAVA_KW
	prism_golden(t, &j, `@FunctionalInterface static final int LIMIT = x ? 1 : 2;`, {{"@FunctionalInterface", .Punct}, {"int", .Keyword}, {"LIMIT", .Constant}, {"?", .Operator}, {":", .Operator}})
	cpp := CPP_KW
	prism_golden(t, &cpp, `std::string s; x ? a : b`, {{":", .Punct}, {":", .Punct}, {"?", .Operator}, {":", .Operator}}) // `::` stays punctuation
	s := SQL_KW
	prism_golden(t, &s, `SELECT COUNT(*) FROM t WHERE a IS NOT NULL AND b LIKE 'x'`, {{"SELECT", .Keyword}, {"COUNT", .Function}, {"*", .Operator}, {"IS", .Operator}, {"NOT", .Operator}, {"NULL", .Number}, {"AND", .Operator}, {"LIKE", .Operator}})
}
