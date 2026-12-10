package base

import "core:strings"
import "core:testing"

// Golden spans for the 2026-12-09 hand-lexer improvements (HANDOFF §6dq):
// realistic PowerShell, cmd and C# lines, each asserted by the KIND covering a
// named substring -- so a test reads like the line it checks, and a lexer that
// shifts a boundary by one byte fails it.

@(private = "file")
Golden :: struct {
	sub:  string,
	kind: Token_Kind, // .None: no token may cover any byte of it
}

// The kind covering every byte of the `nth` occurrence of `sub` (1-based), or
// .None when nothing does, or a sentinel when it is covered only in part.
@(private = "file")
kind_at :: proc(toks: []Token, at, l: int) -> (Token_Kind, bool) {
	for tk in toks {
		if tk.start <= at && at + l <= tk.start + tk.len {return tk.kind, true}
		if tk.start < at + l && at < tk.start + tk.len {return .None, false} // partial
	}
	return .None, true
}

@(private = "file")
golden_line :: proc(t: ^testing.T, lex: proc(line: []u8, st: Lex_State, out: []Token) -> (int, Lex_State), line: string, want: []Golden, state_in := Lex_State.Normal) -> Lex_State {
	toks: [256]Token
	n, st := lex(transmute([]u8)line, state_in, toks[:])
	// The goldens are the pre-6du kinds: asserted against what a legacy theme
	// sees (lex_legacy_test.odin). The Prism kinds have their own tests.
	n = legacy_view(toks[:n])
	from := 0
	for g in want {
		rel := strings.index(line[from:], g.sub)
		if rel < 0 {
			testing.expectf(t, false, "%q: %q not found after %d", line, g.sub, from)
			continue
		}
		at := from + rel
		k, whole := kind_at(toks[:n], at, len(g.sub))
		testing.expectf(t, whole && k == g.kind, "%q: %q is %v (whole %v), want %v", line, g.sub, k, whole, g.kind)
		from = at + len(g.sub)
	}
	return st
}

@(private = "file")
ps :: proc(line: []u8, st: Lex_State, out: []Token) -> (int, Lex_State) {return lex_shell(line, st, &POWERSHELL, out)}
@(private = "file")
bat :: proc(line: []u8, st: Lex_State, out: []Token) -> (int, Lex_State) {return lex_shell(line, st, &BATCH, out)}
@(private = "file")
cs :: proc(line: []u8, st: Lex_State, out: []Token) -> (int, Lex_State) {return lex_c(line, st, &CS_KW, out)}

@(test)
test_handlex_powershell_script :: proc(t: ^testing.T) {
	golden_line(t, ps, `Get-ChildItem -Path $env:TEMP -Filter *.log -Recurse | Remove-Item -WhatIf`, {
		{"Get-ChildItem", .Function}, {"-Path", .Param}, {"$env:TEMP", .Type}, {"-Filter", .Param},
		{"-Recurse", .Param}, {"|", .Punct}, {"Remove-Item", .Function}, {"-WhatIf", .Param},
	})
	golden_line(t, ps, `if ($count -gt 0 -and -not $quiet) { Write-Host "Found $count in C:\temp\" -ForegroundColor Green }`, {
		{"if", .Keyword}, {"$count", .Type}, {"-gt", .Keyword}, {"0", .Number}, {"-and", .Keyword}, {"-not", .Keyword},
		{"Write-Host", .Function}, {`"Found $count in C:\temp\"`, .String}, {"-ForegroundColor", .Param}, {"Green", .None},
	})
	golden_line(t, ps, "$msg = \"say `\"hi`\" and \"\"bye\"\"\"; ${my var} = $script:total + $using:x - 1", {
		{"$msg", .Type}, {"\"say `\"hi`\" and \"\"bye\"\"\"", .String}, {"${my var}", .Type}, {"$script:total", .Type}, {"$using:x", .Type},
	})
	golden_line(t, ps, `ls | where Length -gt 1kb | select Name`, {{"ls", .Function}, {"where", .Function}, {"-gt", .Keyword}, {"select", .Function}, {"Name", .None}})
	golden_line(t, ps, `Select-Object -Property dir`, {{"Select-Object", .Function}, {"dir", .None}})
	golden_line(t, ps, `$a = $b-$c  # arithmetic, not a parameter`, {{"$b", .Type}, {"-", .None}, {"$c", .Type}, {"# arithmetic, not a parameter", .Comment}})

	// A hyphenated bareword is a cmdlet only in command position, and only with
	// an approved verb or a -Parameter after it (review round 2).
	golden_line(t, ps, `npm run build-prod`, {{"build-prod", .None}})
	golden_line(t, ps, `$stamp = $(Get-Date -Format yyyy-MM-dd)`, {{"Get-Date", .Function}, {"-Format", .Param}, {"yyyy-MM-dd", .None}})
	golden_line(t, ps, `$(yyyy-MM-dd)`, {{"yyyy-MM-dd", .None}})
	golden_line(t, ps, `$d = Get-Date; Sync-Mailbox -Force`, {{"Get-Date", .Function}, {"Sync-Mailbox", .Function}, {"-Force", .Param}})
	golden_line(t, ps, `Do-Thing -Name x`, {{"Do-Thing", .Function}, {"-Name", .Param}})
	golden_line(t, ps, `Do-Thing x`, {{"Do-Thing", .None}})
	golden_line(t, ps, `docker compose up my-service -d`, {{"my-service", .None}, {"-d", .Param}})
	golden_line(t, ps, `<# note #> Write-Output ok`, {{"<# note #>", .Comment}, {"Write-Output", .Function}})

	// A here-string: opens at the end of its line, closes only at column 0.
	st := golden_line(t, ps, `$body = @"`, {{"$body", .Type}, {`@"`, .String}})
	testing.expect(t, st == PS_HERE_DQ, "@\" at the end of a line opens a here-string")
	st = golden_line(t, ps, `  Dear $name, # not a comment`, {{"  Dear $name, # not a comment", .String}}, st)
	testing.expect(t, st == PS_HERE_DQ)
	st = golden_line(t, ps, `  "@ indented is still text`, {{`  "@ indented is still text`, .String}}, st)
	testing.expect(t, st == PS_HERE_DQ, "an indented \"@ does not close it")
	st = golden_line(t, ps, `"@ | Out-File x.txt`, {{`"@`, .String}, {"Out-File", .Function}}, st)
	testing.expect(t, st == .Normal, "\"@ at column 0 closes it")
	st = golden_line(t, ps, `$s = @'`, {{`@'`, .String}})
	testing.expect(t, st == PS_HERE_SQ)
	st = golden_line(t, ps, `'@`, {{`'@`, .String}}, st)
	testing.expect(t, st == .Normal)
	// @" mid-line followed by text is a splat-ish expression, not a here-string.
	st = golden_line(t, ps, `$x = @"inline"`, {})
	testing.expect(t, st == .Normal, "@\" followed by text on its line does not open a here-string")

	// <# #> still works, and a here-string inside a block comment is comment.
	st = golden_line(t, ps, `<# .SYNOPSIS @"`, {{`<# .SYNOPSIS @"`, .Comment}})
	testing.expect(t, st == .In_Comment)
	st = golden_line(t, ps, `#> Get-Date`, {{"#>", .Comment}, {"Get-Date", .Function}}, st)
	testing.expect(t, st == .Normal)
}

@(test)
test_handlex_batch_file :: proc(t: ^testing.T) {
	golden_line(t, bat, `@echo off`, {{"echo", .Function}, {"off", .None}})
	golden_line(t, bat, `setlocal EnableDelayedExpansion`, {{"setlocal", .Keyword}})
	golden_line(t, bat, `:build`, {{":build", .Json_Key}})
	golden_line(t, bat, `  :: a comment`, {{":: a comment", .Comment}})
	golden_line(t, bat, `REM another`, {{"REM another", .Comment}})
	golden_line(t, bat, `set "OUT=%~dp0bin"`, {{"set", .Function}, {`"OUT=%~dp0bin"`, .String}})
	golden_line(t, bat, `cd /d %~dp0`, {{"cd", .Function}, {"/d", .Param}, {"%~dp0", .Type}})
	golden_line(t, bat, `for %%f in (*.txt) do copy /Y "%%f" C:/backup/ >nul`, {
		{"for", .Keyword}, {"%%f", .Type}, {"in", .Keyword}, {"do", .Keyword}, {"copy", .Function}, {"/Y", .Param}, {`"%%f"`, .String}, {"C:/backup/", .None},
	})
	golden_line(t, bat, `if errorlevel 1 goto :fail`, {{"if", .Keyword}, {"errorlevel", .Keyword}, {"1", .Number}, {"goto", .Keyword}})
	golden_line(t, bat, `echo if you do this, %USERNAME% gets !count! & dir /b`, {
		{"echo", .Function}, {"if", .None}, {"do", .None}, {"%USERNAME%", .Type}, {"!count!", .Type}, {"&", .Punct}, {"dir", .Function}, {"/b", .Param},
	})
	golden_line(t, bat, `echo "a & b" > out.txt`, {{"echo", .Function}, {`"a & b"`, .None}, {">", .Punct}, {"out.txt", .None}})
	golden_line(t, bat, `echo "unclosed & b`, {{"echo", .Function}, {`"unclosed & b`, .None}})
	golden_line(t, bat, `    echo compiling %%~nxf for !TARGET!`,{{"echo", .Function}, {"%%~nxf", .Type}, {"for", .None}, {"!TARGET!", .Type}})
	golden_line(t, bat, `xcopy src dst /s /e /?`, {{"xcopy", .Function}, {"/s", .Param}, {"/e", .Param}, {"/?", .Param}})
	golden_line(t, bat, `call :sub %1 %*`, {{"call", .Keyword}, {"%1", .Type}, {"%*", .Type}})
}

@(test)
test_handlex_csharp_file :: proc(t: ^testing.T) {
	golden_line(t, cs, `[Obsolete("use V2"), Serializable]`, {{"Obsolete", .Type}, {`"use V2"`, .String}, {"Serializable", .Type}})
	golden_line(t, cs, `    [return: NotNull]`, {{"return", .Keyword}, {"NotNull", .Type}})
	golden_line(t, cs, `[System.Diagnostics.Conditional("DEBUG")]`, {{"System.Diagnostics.Conditional", .Type}})
	golden_line(t, cs, `var a = arr[i, j];`, {{"arr", .None}, {"i", .None}, {"j", .None}})
	golden_line(t, cs, `public record Person(string Name, int Age) { public required string Id { get; init; } }`, {
		{"public", .Keyword}, {"record", .Keyword}, {"Person", .Type}, {"string", .Type}, {"required", .Keyword}, {"init", .Keyword},
	})
	golden_line(t, cs, `var path = @"C:\temp\"; var n = 1;`, {{`@"C:\temp\"`, .String}, {"var", .Keyword}, {"1", .Number}})
	golden_line(t, cs, `var q = @"say ""hi""";`, {{`@"say ""hi"""`, .String}})
	golden_line(t, cs, `log($"{user.Name} has {items.Count(x => x.Tag == "new")} new; {{literal}}");`, {
		{`$"{user.Name} has {items.Count(x => x.Tag == "new")} new; {{literal}}"`, .String},
	})
	golden_line(t, cs, `var re = $@"^{prefix}\d+$";`, {{`$@"^{prefix}\d+$"`, .String}})
	golden_line(t, cs, `var raw = """He said "hi" and left""";`, {{`"""He said "hi" and left"""`, .String}})
	golden_line(t, cs, `var e = "";  // empty`, {{`""`, .String}, {"// empty", .Comment}})
	golden_line(t, cs, `var s = shape switch { Circle { Radius: > 0 } c when c.Radius < 10 => "small", _ => "other" };`, {
		{"switch", .Keyword}, {"when", .Keyword}, {`"small"`, .String},
	})
	golden_line(t, cs, `if (o is not null and { Length: > 0 }) return;`, {{"is", .Keyword}, {"not", .Keyword}, {"null", .Keyword}, {"and", .Keyword}})
	golden_line(t, cs, `#region Public API`, {{"#region", .Keyword}, {"Public API", .Comment}})
	golden_line(t, cs, `#nullable enable`, {{"#nullable", .Keyword}})
	golden_line(t, cs, `#pragma warning disable CS1591`, {{"#pragma", .Keyword}})
	golden_line(t, cs, `var id = @class + @event;`, {{"@class", .None}})
	// The resync validator still rejects a "*/" inside a verbatim string.
	line := `var g = @"a\*/b";`
	testing.expect(t, !lex_c_resync_valid(&CS_KW, transmute([]u8)line, strings.index(line, "*/") + 2), "a */ inside @\"...\" is not a comment close")
}
