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

// The same, for the other lexers whose pre-6du tests assert kinds.
@(private = "file")
legacy_into :: proc(buf: []Token, n: int, out: []Token) -> int {
	m := min(legacy_view(buf[:n]), len(out))
	copy(out, buf[:m])
	return m
}

lex_json_legacy :: proc(line: []u8, out: []Token) -> int {
	buf: [2048]Token
	return legacy_into(buf[:], lex_json(line, buf[:]), out)
}

lex_yaml_legacy :: proc(line: []u8, state_in: Lex_State, out: []Token) -> (int, Lex_State) {
	buf: [2048]Token
	n, st := lex_yaml(line, state_in, buf[:])
	return legacy_into(buf[:], n, out), st
}

lex_markdown_legacy :: proc(line: []u8, state_in: Lex_State, out: []Token) -> (int, Lex_State) {
	buf: [2048]Token
	n, st := lex_markdown(line, state_in, buf[:])
	return legacy_into(buf[:], n, out), st
}

lex_shell_legacy :: proc(line: []u8, state_in: Lex_State, sh: ^Shell_Set, out: []Token) -> (int, Lex_State) {
	buf: [2048]Token
	n, st := lex_shell(line, state_in, sh, buf[:])
	return legacy_into(buf[:], n, out), st
}

// Every byte draws the same under a legacy theme: got's legacy kind at each
// byte (none for .Unstyled) against ase's kind. Bytes, not tokens, because
// that is the claim -- and two old tokens that touch, both split, join in
// legacy_view's token list without changing a pixel.
@(private = "file")
same_legacy_bytes :: proc(got, base: []Token, n: int) -> bool {
	a, b: [512]Token_Kind
	for tk in got {
		lk := token_legacy(tk)
		if lk == .Unstyled {continue}
		for k in tk.start ..< min(tk.start + tk.len, n) {a[k] = lk}
	}
	for tk in base {
		lk := token_legacy(tk)
		if lk == .Unstyled {continue}
		for k in tk.start ..< min(tk.start + tk.len, n) {b[k] = lk}
	}
	return a == b
}

// An overlay lexer's legacy colours ARE its base lexer's, byte for byte:
// lex_overlay's guarantee, checked over lines that exercise every branch.
@(test)
test_overlay_lexers_are_their_base_under_legacy :: proc(t: ^testing.T) {
	lines := []string {
		`# comment`, `[package]`, `[[bin]]`, `name = "newtpad"`, `debug = true`, `ratio = 1.5`,
		`released = 2026-12-10T08:00:00Z`, `serde = { version = "1.0", features = ["derive"] }`,
		`'quoted key' = 'literal \n'`, `name=Newtpad`, `theme = Obsidian Dark ; trailing`, `root = "C:\Program Files"`,
		`  indented.key: value # c`, `*.log`, `!keep.log`, `KEY=http://x#y`, ``, `   `, `=`, `[unclosed`,
	}
	for s in lines {
		line := transmute([]u8)s
		want: [64]Token
		wn := lex_config(line, want[:])
		for which in 0 ..< 2 {
			got: [256]Token
			gn := lex_ini(line, got[:]) if which == 0 else lex_toml(line, got[:])
			testing.expectf(t, same_legacy_bytes(got[:gn], want[:wn], len(line)), "%q (%s): legacy view %v, base %v", s, which == 0 ? "ini" : "toml", got[:gn], want[:wn])
		}
	}
	css := []string {
		`/* Layout */`, `@media (max-width: 600px) {`, `  .card > h2::before,`, `  #main a:hover {`,
		`    color: #fa99cd;`, `    margin: 0 auto !important;`, `    font-family: "Segoe UI", sans-serif;`,
		`    width: calc(100% - 2rem);`, `    background: url(https://example.com/bg.png);`, `:root { --accent: rgb(138, 92, 245); }`,
	}
	xml := []string {
		`<?xml version="1.0" encoding="UTF-8"?>`, `<!-- settings -->`, `<config xmlns:x="urn:example" version="2">`,
		`  <item key="name" x:type="string">Newtpad &lt;fast&gt;</item>`, `  <![CDATA[ raw <text> ]]>`, `  <empty/>`,
		`<!DOCTYPE html>`, `<body class="dark" data-id='42'>`, `  <a href="https://example.com" target=_blank>Link</a>`,
		`  <input type="checkbox" checked disabled />`, `<!-- open`, `still --> <b>x</b>`, `<a b="unterminated`, `a < b && c`,
	}
	st_base, st_new: Lex_State
	for s in xml {
		line := transmute([]u8)s
		want: [64]Token
		wn: int
		wn, st_base = lex_xml_base(line, st_base, want[:])
		got: [256]Token
		gn: int
		gn, st_new = lex_xml(line, st_new, got[:])
		testing.expectf(t, same_legacy_bytes(got[:gn], want[:wn], len(line)) && st_base == st_new, "xml %q: %v, base %v", s, got[:gn], want[:wn])
	}
	shells := [3]^Shell_Set{&BASH_SH, &POWERSHELL, &BATCH}
	shell_lines := []string {
		`#!/usr/bin/env bash`, `set -euo pipefail`, `NAME="world"`, `greet() {`, `  echo "Hello, ${who}! (\$HOME=$HOME)"`,
		`for f in *.txt; do`, `  if [[ -f "$f" && $count -lt 10 ]]; then`, `    greet "$f" | tr 'a-z' 'A-Z' > /dev/null 2>&1`,
		`    count=$((count + 1))`, `param(`, `    [string]$Target = "C:\deploy",`, `<# block`, `   comment #>`,
		`    $files = Get-ChildItem -Path $Target -Filter *.exe`, `        if ($f.Length -gt 1MB -and $Force) {`,
		"            Write-Host \"Copying $($f.Name)`n\" -ForegroundColor Green", `$env:PATH += ";$Target"`,
		`@echo off`, `REM Build script`, `set "TARGET=%~dp0build"`, `:: another comment`, `for %%f in (*.txt) do (`,
		`    echo Copying %%f to !TARGET!`, `    copy /Y "%%f" "%TARGET%\" > nul`, `:done`, `goto :eof`, `@"`, `"@`,
	}
	for sh in shells {
		sb, sn: Lex_State
		for s in shell_lines {
			line := transmute([]u8)s
			want: [64]Token
			wn: int
			wn, sb = lex_shell_base(line, sb, sh, want[:])
			got: [256]Token
			gn: int
			gn, sn = lex_shell(line, sn, sh, got[:])
			testing.expectf(t, same_legacy_bytes(got[:gn], want[:wn], len(line)) && sb == sn, "shell %q: %v, base %v", s, got[:gn], want[:wn])
		}
	}
	plain := CSS_KW
	plain.css_prism = false
	for s in css {
		line := transmute([]u8)s
		want: [64]Token
		wn, _ := lex_c(line, .Normal, &plain, want[:])
		got: [256]Token
		gn, _ := lex_c(line, .Normal, &CSS_KW, got[:])
		testing.expectf(t, same_legacy_bytes(got[:gn], want[:wn], len(line)), "css %q: legacy view %v, base %v", s, got[:gn], want[:wn])
	}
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
