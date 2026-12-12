// Layer: program -- `cmdlinetest` (Hearth batch 8, part 0): the command line
// arrives in UTF-8.
//
// The bug: `os.args` is the C runtime's narrow argv, built through the ANSI code
// page, so `newtpad.exe "C:\тест.txt"` arrived as `C:\????.txt` and did not
// open (HANDOFF §6el). `main` now replaces it with `plat.command_line_args()`.
//
//   1. `plat.command_line_split` on raw UTF-16 lines: Cyrillic, CJK, an emoji
//      (a surrogate pair), a combining sequence, quotes, spaces, a trailing
//      backslash, an empty argument, a 300-character path, `--detach`;
//   2. `command_line_quote` (the spawner's quoting) round-trips through it;
//   3. this process's own `os.args` is what the wide command line says;
//   4. a real child: this exe is started as `cmdlinechild "<temp>\тест 文件 😀.txt"
//      <hex>`; the child compares the path it received with the hex of the bytes
//      the parent meant, byte for byte, then opens the file through
//      `app_open_path` and checks its text. Its exit code is the verdict.
//
// The dispatch arms are in test_modes.odin (modeguardtest reads them there).
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:unicode/utf16"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	cl_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	cl_wide :: proc(s: string) -> []u16 {
		buf := make([]u16, len(s) * 2 + 2, context.temp_allocator)
		n := utf16.encode_string(buf, s)
		return buf[:n]
	}

	@(private = "file")
	cl_hex :: proc(s: string) -> string {
		sb := strings.builder_make(context.temp_allocator)
		for i in 0 ..< len(s) {fmt.sbprintf(&sb, "%02x", s[i])}
		return strings.to_string(sb)
	}

	@(private = "file")
	cl_same :: proc(got, want: []string) -> bool {
		if len(got) != len(want) {return false}
		for g, i in got {if g != want[i] {return false}}
		return true
	}

	// The text the child expects in the file it opens.
	@(private = "file")
	CL_BODY :: "cmdline round trip\n"

	cmdline_test :: proc() -> int {
		bad := 0
		fmt.println("cmdlinetest:")
		fmt.printfln("  (ANSI code page %d: what os.args would have been decoded through)", plat.ansi_code_page())

		LONG_DIR :: "C:\\Пользователи\\длинный каталог с пробелами\\"
		long := strings.concatenate({LONG_DIR, strings.repeat("文件夹\\", 40, context.temp_allocator), "конец 😀.txt"}, context.temp_allocator)

		Case :: struct {
			line: string,
			want: []string,
			what: string,
		}
		cases := []Case {
			{`newtpad.exe "C:\Users\тест\文件 😀.txt"`, {"newtpad.exe", `C:\Users\тест\文件 😀.txt`}, "Cyrillic, CJK and an emoji (surrogate pair) in a quoted path"},
			{"x.exe \"Cafe\u0301 notes.md\"", {"x.exe", "Cafe\u0301 notes.md"}, "a combining sequence (e + U+0301) stays two code points"},
			{`x.exe C:\no\quotes\тест.txt`, {"x.exe", `C:\no\quotes\тест.txt`}, "an unquoted non-ASCII path"},
			{`x.exe a b`, {"x.exe", "a", "b"}, "spaces split unquoted arguments"},
			{`x.exe "a b"`, {"x.exe", "a b"}, "quotes keep a space"},
			{`x.exe "C:\dir with space\\"`, {"x.exe", `C:\dir with space\`}, "a doubled backslash before the closing quote is one trailing backslash"},
			{`x.exe "a\"b"`, {"x.exe", `a"b`}, `\" inside quotes is a literal quote`},
			{`x.exe a\\\"b`, {"x.exe", `a\"b`}, `\\\" is a backslash and a quote`},
			{`x.exe C:\a\b\`, {"x.exe", `C:\a\b\`}, "an unquoted trailing backslash stays"},
			{`x.exe ""`, {"x.exe", ""}, "an empty quoted argument"},
			{fmt.tprintf(`x.exe "%s"`, long), {"x.exe", long}, fmt.tprintf("a %d-byte path (past MAX_PATH) arrives whole", len(long))},
			{`"C:\Program Files\Newtpad\newtpad.exe" --detach 10 20 800 600 "D:\文件\é.txt"`, {`C:\Program Files\Newtpad\newtpad.exe`, "--detach", "10", "20", "800", "600", `D:\文件\é.txt`}, "a tear-off's --detach line"},
		}
		for c in cases {
			got := plat.command_line_split(cl_wide(c.line), context.temp_allocator)
			same := cl_same(got, c.want)
			cl_chk(&bad, same, c.what if same else fmt.tprintf("%s -- got %q", c.what, got))
		}
		cl_chk(&bad, len(plat.command_line_split(nil, context.temp_allocator)) == 0, "an empty line is no arguments")

		// parse_args on the split line: the path the window opens.
		{
			got := plat.command_line_split(cl_wide(cases[11].line), context.temp_allocator)
			path, detach, x, y, w, h := parse_args(got)
			cl_chk(&bad, detach && path == `D:\文件\é.txt` && x == 10 && y == 20 && w == 800 && h == 600, fmt.tprintf("parse_args reads --detach's path whole (%q)", path))
			got = plat.command_line_split(cl_wide(cases[0].line), context.temp_allocator)
			path, detach, _, _, _, _ = parse_args(got)
			cl_chk(&bad, !detach && path == `C:\Users\тест\文件 😀.txt`, fmt.tprintf("parse_args reads a plain path whole (%q)", path))
		}

		// The spawner's quoting comes back exactly.
		{
			args := []string{`C:\тест\文件 😀.txt`, `C:\dir with space\`, `say "hi"`, `a\\"b\`, "", "Cafe\u0301", long}
			line := plat.command_line_quote(`C:\Program Files\Newtpad\newtpad.exe`, args)
			got := plat.command_line_split(cl_wide(line), context.temp_allocator)
			ok := len(got) == len(args) + 1
			if ok {for a, i in args {if got[i + 1] != a {ok = false}}}
			cl_chk(&bad, ok, fmt.tprintf("command_line_quote round-trips %d awkward arguments", len(args)))
		}

		// This process: os.args is the wide command line.
		cl_chk(&bad, cl_same(os.args, plat.command_line_args(context.temp_allocator)), "os.args is the UTF-16 command line, in UTF-8")

		// A real child process.
		{
			tmp := os.get_env("TEMP", context.temp_allocator)
			dir := fmt.tprintf(`%s\newtpad-cmdlinetest-%d`, tmp, os.get_pid())
			os.make_directory(dir)
			name := "тест 文件 😀.txt"
			path := fmt.tprintf(`%s\%s`, dir, name)
			wrote := os.write_entire_file(path, transmute([]u8)string(CL_BODY)) == nil
			cl_chk(&bad, wrote, "the fixture file is written under its UTF-8 name")
			exe := plat.exe_path()
			code, ran := plat.process_run_wait(exe, {"cmdlinechild", path, cl_hex(path)}, 20_000)
			why := "ok"
			switch code {
			case 3: why = "the path arrived with different bytes"
			case 4: why = "the path arrived whole but the file did not open"
			case 5: why = "the file opened with the wrong text"
			}
			cl_chk(&bad, ran && code == 0, fmt.tprintf("a child started with %q gets it byte-exact and opens it (exit %d: %s)", name, code, why))
			os.remove(path)
			os.remove(dir)
		}
		return bad
	}

	// `newtpad cmdlinechild <path> <hex>`: the child half. Exit 0 when os.args[2]
	// is exactly the bytes `hex` names AND the file opens with CL_BODY; 3 when the
	// bytes differ; 4 when it does not open; 5 when the text is wrong.
	cmdline_child :: proc(path, hex: string) -> u32 {
		if cl_hex(path) != hex {
			fmt.printfln("cmdlinechild: got %q (%s), want %s", path, cl_hex(path), hex)
			return 3
		}
		app: App
		defer app_destroy(&app)
		if !app_open_path(&app, path) {return 4}
		d := app_active(&app)
		if d == nil || string(base.pt_collect(&d.pt, context.temp_allocator)) != CL_BODY {return 5}
		return 0
	}
}
