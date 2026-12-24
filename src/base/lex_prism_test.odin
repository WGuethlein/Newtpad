#+build-project-name !product
package base

import "core:testing"

// The data formats' Prism kinds, read off
// tools/obsidian-ref/ref/*/code-{json,yaml,toml,ini,css}.json. Their pre-6du
// kinds are asserted by each lexer's own tests through legacy_view.

@(test)
test_prism_json :: proc(t: ^testing.T) {
	line := `{"a": true, "b": null, "c": -4.5}`
	toks: [64]Token
	n := lex_json(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{`"a"`, .Json_Key}, {":", .Operator}, {"true", .Number}, {",", .Punct}, {":", .Operator}, {"null", .Keyword}, {"-4.5", .Number}})
}

@(test)
test_prism_yaml :: proc(t: ^testing.T) {
	toks: [64]Token
	line := `  DEBUG: false`
	n, _ := lex_yaml(transmute([]u8)line, .Normal, toks[:])
	prism_check(t, line, toks[:n], {{"DEBUG", .Function}, {":", .Punct}, {"false", .Important}})
	line = `ref: *base`
	n, _ = lex_yaml(transmute([]u8)line, .Normal, toks[:])
	prism_check(t, line, toks[:n], {{"ref", .Function}, {"*base", .Important}})
	line = `anchors: &base { a: 1, b: yes, c: ~ }`
	n, _ = lex_yaml(transmute([]u8)line, .Normal, toks[:])
	prism_check(t, line, toks[:n], {{"&base", .Important}, {"a", .Function}, {":", .Punct}, {"1", .Number}, {"yes", .None}, {"~", .Important}})
	// A block scalar's body is one string.
	st: Lex_State
	_, st = lex_yaml(transmute([]u8)string(`run: |`), .Normal, toks[:])
	line = `    echo "multi"`
	n, _ = lex_yaml(transmute([]u8)line, st, toks[:])
	prism_check(t, line, toks[:n], {{`echo "multi"`, .String}})
}

@(test)
test_prism_toml_ini :: proc(t: ^testing.T) {
	toks: [64]Token
	line := `[[bin]]`
	n := lex_toml(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{"[[", .Punct}, {"bin", .Type}, {"]]", .Punct}})
	line = `serde = { version = "1.0", ok = true }`
	n = lex_toml(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{"serde", .Property}, {"=", .Punct}, {"{", .Punct}, {"version", .Property}, {`"1.0"`, .String}, {",", .Punct}, {"true", .Number}})
	line = `'quoted key' = 2026-12-10T08:00:00Z`
	n = lex_toml(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{"'quoted key'", .Property}, {"2026-12-10T08:00:00Z", .Number}})
	line = `[paths]`
	n = lex_ini(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{"[", .Punct}, {"paths", .String}, {"]", .Punct}})
	line = `root = "C:\Program Files"`
	n = lex_ini(transmute([]u8)line, toks[:])
	prism_check(t, line, toks[:n], {{"root", .String}, {"=", .Punct}, {`"C:\Program Files"`, .Function}})
}

@(test)
test_prism_css :: proc(t: ^testing.T) {
	toks: [64]Token
	check :: proc(t: ^testing.T, line: string, want: []Prism_Golden, loc := #caller_location) {
		toks: [64]Token
		n, _ := lex_c(transmute([]u8)line, .Normal, &CSS_KW, toks[:])
		prism_check(t, line, toks[:n], want, loc)
	}
	check(t, `@media (max-width: 600px) {`, {{"@media", .Function}, {"(", .Punct}, {"max-width", .Property}, {"600", .Number}, {"px", .Function}})
	check(t, `  .card > h2::before,`, {{".card > h2::before", .String}, {",", .Punct}})
	check(t, `    margin: 0 auto !important;`, {{"margin", .Property}, {":", .Punct}, {"0", .Number}, {"auto", .None}, {"!important", .Important}, {";", .Punct}})
	check(t, `    width: calc(100% - 2rem);`, {{"calc", .Function}, {"100", .Number}, {"%", .None}, {"-", .Operator}, {"2", .Number}})
	check(t, `:root { --accent: url(a.png); }`, {{":root", .String}, {"{", .Punct}, {"--accent", .Property}, {"url", .Function}, {"(", .Punct}, {"a.png", .Property}, {")", .Punct}})
	_ = toks
}

@(test)
test_prism_xml :: proc(t: ^testing.T) {
	toks: [64]Token
	check :: proc(t: ^testing.T, line: string, want: []Prism_Golden, loc := #caller_location) {
		toks: [64]Token
		n, _ := lex_xml(transmute([]u8)line, .Normal, toks[:])
		prism_check(t, line, toks[:n], want, loc)
	}
	check(t, `<a href="x" target=_blank>Link &amp;</a>`, {{"<", .Punct}, {"a", .Xml_Tag}, {"href", .Xml_Attr}, {"=", .Punct}, {`"`, .Punct}, {"x", .Function}, {`"`, .Punct}, {"_blank", .Function}, {">", .Punct}, {"Link", .None}, {"&amp;", .Property}, {"</", .Punct}, {"a", .Xml_Tag}})
	check(t, `<?xml version="1.0"?><br/>`, {{`<?xml version="1.0"?>`, .Comment}, {"<", .Punct}, {"br", .Xml_Tag}, {"/>", .Punct}})
	check(t, `<!DOCTYPE html> <![CDATA[ <x> ]]>`, {{"<!", .Punct}, {"DOCTYPE", .Comment}, {"html", .Comment}, {">", .Punct}, {"<![CDATA[ <x> ]]>", .Comment}})
	_ = toks
}

@(test)
test_prism_shells :: proc(t: ^testing.T) {
	check :: proc(t: ^testing.T, sh: ^Shell_Set, line: string, want: []Prism_Golden, loc := #caller_location) {
		toks: [64]Token
		n, _ := lex_shell(transmute([]u8)line, .Normal, sh, toks[:])
		prism_check(t, line, toks[:n], want, loc)
	}
	check(t, &BASH_SH, `count=$((count + 1)) && echo "$HOME $who" 2>&1`, {{"count", .Property}, {"=", .Operator}, {"$((", .Property}, {"count", .Property}, {"+", .Operator}, {"1", .Number}, {"))", .Property}, {"&&", .Operator}, {"echo", .Function}, {`"`, .String}, {"$HOME", .Constant}, {"$who", .Property}, {"2", .Important}, {">", .Operator}, {"&1", .Important}})
	check(t, &BASH_SH, `for f in *.txt; do ls -la "$f"; done`, {{"for", .Keyword}, {"f", .Property}, {"in", .Keyword}, {";", .Punct}, {"do", .Keyword}, {"ls", .Function}, {"-la", .Property}, {"$f", .Property}})
	check(t, &POWERSHELL, `$files = Get-ChildItem -Filter *.exe -gt $true`, {{"$files", .Property}, {"=", .None}, {"Get-ChildItem", .Function}, {"-", .Operator}, {"Filter", .Keyword}, {"*", .Operator}, {"-gt", .Operator}, {"$true", .Number}})
	check(t, &POWERSHELL, `[int]$n = 3; "a $($f.Name) b"`, {{"[int]", .None}, {"$n", .Property}, {"3", .None}, {";", .Punct}, {`"a `, .String}, {"$", .Function}, {"(", .Punct}, {"$f", .Property}, {".", .Punct}, {"Name", .Function}, {")", .Punct}, {` b"`, .String}})
	check(t, &BATCH, `@if not exist "%T%" mkdir "%T%"`, {{"@", .Operator}, {"if", .Keyword}, {"not", .Keyword}, {"exist", .Keyword}, {`"%T%"`, .String}, {"mkdir", .Keyword}})
	check(t, &BATCH, `for %%f in (*.txt) do copy /Y %%f !T!`, {{"for", .Keyword}, {"%%f", .Property}, {"in", .Keyword}, {"(", .Punct}, {"txt", .None}, {"do", .Keyword}, {"copy", .Keyword}, {"/Y", .Property}, {"!T!", .Property}})
}
