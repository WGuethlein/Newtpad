// Layer: platform -- the process's command line, as UTF-8.
//
// Why this file exists: `core:os`'s `os.args` is the C runtime's narrow `argv`
// (base/runtime/entry_windows.odin hands `main(argc, argv)` straight to
// `runtime.args__`). The CRT builds that `argv` from the wide command line
// through the ANSI code page (CP_ACP, 1252 on an English Windows), so every
// character the code page cannot hold arrives as `?`. A file called
// `тест.txt`, double-clicked in Explorer with no Newtpad running, arrived as
// `????.txt` and did not open (HANDOFF §6el, "found on the way").
//
// The fix is at this seam: read the command line in UTF-16 (`GetCommandLineW`),
// split it by the shell's own rules (`CommandLineToArgvW`), and convert each
// argument to UTF-8 once. `main` replaces `os.args` with the result before
// anything reads it, so the first instance, the hand-over to a running one, the
// tear-off's `--detach`, the driver and every test mode read the same strings.
// Paths stay UTF-8 inside the program (the project rules); UTF-16 exists only here.
package platform

import win "core:sys/windows"

// The command line of this process, one UTF-8 string per argument, allocated
// with `allocator` (the caller keeps them for the process's life).
command_line_args :: proc(allocator := context.allocator) -> []string {
	w := cast([^]u16)win.GetCommandLineW()
	if w == nil {return nil}
	n := 0
	for w[n] != 0 {n += 1}
	return command_line_split(w[:n], allocator)
}

// Split one wide command line (no terminating NUL) the way the shell does, into
// UTF-8. Its own proc so `cmdlinetest` can feed it a raw line that was never
// this process's. UTF-16 code units rather than a platform string type, so the
// test in `program` needs nothing from Win32.
//
// An empty line returns no arguments: `CommandLineToArgvW` answers an empty
// string with the path of the current exe, which is a different question.
command_line_split :: proc(line: []u16, allocator := context.allocator) -> []string {
	if len(line) == 0 {return nil}
	z := make([]u16, len(line) + 1, context.temp_allocator)
	copy(z, line)
	n: i32
	argv := win.CommandLineToArgvW(win.wstring(raw_data(z)), &n)
	if argv == nil || n <= 0 {return nil}
	defer win.LocalFree(rawptr(argv))
	out := make([]string, int(n), allocator)
	for i in 0 ..< int(n) {
		s, err := win.wstring_to_utf8(argv[i], -1, allocator)
		out[i] = s if err == nil else ""
	}
	return out
}

// `cmdline_quote` (file.odin) for the tests: the quoting a spawned child's
// command line gets, which `command_line_split` must undo exactly.
command_line_quote :: proc(exe: string, args: []string) -> string {
	return cmdline_quote(exe, args)
}

// The ANSI code page, for the test's report of why `os.args` cannot hold the line.
ansi_code_page :: proc() -> u32 {
	return u32(win.GetACP())
}
