// Asking a person for a passphrase. It is read from the console only, with no echo:
// never from an argument (other programs can read those), a variable or a pipe.
//
// The question goes to the console itself, not to standard output: release.ps1 and
// `newtpad-sign license > file` redirect that.
package main

import "base:intrinsics"
import "base:runtime"
import "core:crypto"
import "core:os"
import win "core:sys/windows"
import "core:thread"
import "core:time"

PASS_MIN :: 16
PASS_MAX :: 200
PASS_DIFFERENT :: 8 // sixteen times "a" is long, and the first guess
// A hidden console looks like a real one, and nobody sees the question there.
ASK_SECONDS :: 300
ASK_SECONDS_TEST :: 8

@(private = "file")
g_in: win.HANDLE // the console, while its echo is off
@(private = "file")
g_mode: win.DWORD // what to put back

// Can somebody type here? The console must be this program's input: with a pipe, a file
// or nothing there, an agent or a scheduled task started it.
console_can_ask :: proc() -> bool {
	mode: win.DWORD
	return bool(win.GetConsoleMode(win.GetStdHandle(win.STD_INPUT_HANDLE), &mode))
}

@(private = "file")
console_open :: proc(name: cstring16) -> win.HANDLE {
	return win.CreateFileW(name, win.GENERIC_READ | win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE, nil, win.OPEN_EXISTING, 0, nil)
}

console_say :: proc(text: string) {
	h := console_open("CONOUT$")
	if h == win.INVALID_HANDLE_VALUE {return}
	defer win.CloseHandle(h)
	w := win.utf8_to_utf16(text, context.temp_allocator)
	n: win.DWORD
	win.WriteConsoleW(h, raw_data(w), u32(len(w)), &n, nil)
}

@(private = "file")
echo_back :: proc "contextless" () {
	if g_in != nil {win.SetConsoleMode(g_in, g_mode)}
}

// Ctrl+C at the question: the shell that is left must show what is typed into it.
@(private = "file")
on_break :: proc "system" (kind: win.DWORD) -> win.BOOL {
	echo_back()
	return false // and end, as usual
}

@(private = "file")
Ask :: struct {
	done: bool,
}

// One line typed with no echo, into `out`. Ends the program when nobody can type, when
// nobody does, or at Ctrl+C.
ask_passphrase :: proc(question: string, out: []u8) -> (n: int) {
	if !console_can_ask() {die("newtpad-sign: a passphrase is needed, and nobody can type it here.")}
	g_in = console_open("CONIN$")
	if g_in == win.INVALID_HANDLE_VALUE || !win.GetConsoleMode(g_in, &g_mode) {
		g_in = nil
		die("newtpad-sign: a passphrase is needed, and there is no console to type it into.")
	}
	defer {
		win.CloseHandle(g_in)
		g_in = nil
	}
	win.SetConsoleCtrlHandler(on_break, true)
	win.SetConsoleMode(g_in, (g_mode | win.ENABLE_LINE_INPUT | win.ENABLE_PROCESSED_INPUT) & ~win.DWORD(win.ENABLE_ECHO_INPUT))
	defer {
		echo_back()
		win.SetConsoleCtrlHandler(on_break, false)
	}
	win.FlushConsoleInputBuffer(g_in) // keys from before the question are no answer
	console_say(question)

	ask := new(Ask) // the watcher outlives this call
	thread.create_and_start_with_data(ask, proc(data: rawptr) {
		ask := (^Ask)(data)
		s := ASK_SECONDS_TEST if in_test() else ASK_SECONDS
		for _ in 0 ..< s * 10 {
			time.sleep(100 * time.Millisecond)
			if intrinsics.atomic_load(&ask.done) {return}
		}
		echo_back()
		console_say("\r\n")
		die("newtpad-sign: a passphrase is needed, and nobody typed it for %d seconds.", s)
	}, runtime.default_context(), .Normal, true)

	buf: [PASS_MAX + 60]u16
	defer crypto.zero_explicit(&buf, size_of(buf))
	got: win.DWORD
	ok := win.ReadConsoleW(g_in, &buf, len(buf), &got, nil)
	intrinsics.atomic_store(&ask.done, true)
	console_say("\r\n")
	if !ok || got == 0 {
		echo_back()
		os.exit(1) // Ctrl+C or Ctrl+Z
	}
	for i in 0 ..< int(got) {
		c := buf[i]
		if c == '\r' || c == '\n' {break}
		// The same letter can be stored in two ways outside this range, and the file
		// would then never open again. Too long is refused, never cut.
		if c < 0x20 || c > 0x7E || n >= len(out) {
			crypto.zero_explicit(raw_data(out), len(out))
			return -1
		}
		out[n] = u8(c)
		n += 1
	}
	return n
}

// A new passphrase, typed twice.
ask_new_passphrase :: proc(path: string, out: []u8) -> (n: int) {
	console_say("Choose a passphrase for ")
	console_say(path)
	console_say(".\r\nAt least 16 characters; six words that you pick at random are good. Nobody can open the\r\nfile without it, and nobody can reset it. Write it on paper.\r\n")
	n = ask_passphrase("New passphrase (you do not see it): ", out)
	if n < 0 {die("newtpad-sign: use the letters, digits and signs of a US keyboard, at most %d. Nothing was written.", len(out))}
	if n < PASS_MIN {
		crypto.zero_explicit(raw_data(out), len(out))
		die("newtpad-sign: %d characters is too short: at least %d. Nothing was written.", n, PASS_MIN)
	}
	seen: [128]bool
	different := 0
	for c in out[:n] {
		if !seen[c] {different += 1}
		seen[c] = true
	}
	if different < PASS_DIFFERENT {
		crypto.zero_explicit(raw_data(out), len(out))
		die("newtpad-sign: that is too easy to guess: at least %d different characters. Nothing was written.", PASS_DIFFERENT)
	}
	again: [PASS_MAX]u8
	defer crypto.zero_explicit(&again, size_of(again))
	m := ask_passphrase("The same again: ", again[:])
	if m != n || string(again[:max(m, 0)]) != string(out[:n]) {
		crypto.zero_explicit(raw_data(out), len(out))
		die("newtpad-sign: the two are not the same. Nothing was written.")
	}
	return n
}
