package base

import "core:testing"

// The token stream a theme WITHOUT the extended roles sees (HANDOFF 6du): each
// token's kind replaced by its legacy kind, the ones that were plain text
// before 6du dropped, and a token 6du split for colouring (`#include` into `#`
// and `include`) joined back -- every piece of a split carries an explicit
// legacy, which is what tells a split apart from two tokens that merely touch.
//
// The pre-6du goldens are asserted against THIS view, unchanged: that is the
// proof Dark and Light lex exactly as they did. Compacts `toks` in place.
legacy_view :: proc(toks: []Token) -> int {
	n := 0
	prev_explicit := false
	for tok in toks {
		lk := token_legacy(tok)
		if lk == .Unstyled {continue}
		explicit := tok.legacy != .None
		if n > 0 && explicit && prev_explicit && toks[n - 1].kind == lk && toks[n - 1].start + toks[n - 1].len == tok.start {
			toks[n - 1].len += tok.len
			continue
		}
		toks[n] = Token{tok.start, tok.len, lk, tok.role, .None}
		n += 1
		prev_explicit = explicit
	}
	return n
}

// lex_c as a legacy theme sees it: the pre-6du lex_c tests call this, so every
// golden they held still holds, byte for byte. A capacity smaller than the line
// needs behaves as lex_c's own did (stops emitting, keeps scanning: the state
// comes from the full lex).
lex_c_legacy :: proc(line: []u8, state_in: Lex_State, kw: ^Keyword_Set, out: []Token) -> (int, Lex_State) {
	buf: [2048]Token
	n, st := lex_c(line, state_in, kw, buf[:])
	n = legacy_view(buf[:n])
	n = min(n, len(out))
	copy(out, buf[:n])
	return n, st
}

@(test)
test_legacy_view_joins_splits_and_drops_new_tokens :: proc(t: ^testing.T) {
	toks := []Token {
		{0, 1, .Property, 0, .Keyword}, // `#`
		{1, 7, .Keyword, 0, .Keyword}, // `include`
		{9, 9, .String, 0, .Unstyled}, // `<stdio.h>`: plain before 6du
		{20, 1, .Punct, 0, .None},
		{21, 1, .Punct, 0, .None}, // touches the last, but neither is a split
	}
	n := legacy_view(toks)
	testing.expectf(t, n == 3, "want 3 tokens, got %d", n)
	testing.expectf(t, toks[0] == Token{0, 8, .Keyword, 0, .None}, "the split `#include` is one Keyword again: %v", toks[0])
	testing.expectf(t, toks[1].start == 20 && toks[2].start == 21, "two touching ordinary tokens stay two")
}
