// Layer: program -- starts that crash, one after the other.
//
// A file or a tab that crashes Newtpad at the start crashes every start, and the person cannot
// reach their texts. So failed starts are counted, in `starts.txt` of the main store.
//
// WHICH START COUNTS: one that CRASHED (the crash handler ran) before its window had been on the
// screen for START_GOOD_S. The handler itself writes the number, through a file that was opened
// before. Nothing else that ends a process runs the handler, so nothing else can count: the
// person, Windows, a sign-out, a power cut, a restart for an update, a launch that hands its
// file over. The other side of it: a process that Windows ends without the handler (its own
// check for a damaged heap) is not counted either, nor is a start that hangs.
//
// WHAT THE NEXT START DOES:
//   Usual    fewer than START_CAREFUL_AFTER failed starts.
//   Careful  the tabs of the last session, as plain text: every type is Plain
//            (doc_type_resolve), so there are no colors, no Read view, no pictures and no table.
//            Only the tab in front is read; the files of the others are read when a person goes
//            to them (later_paused).
//   Bare     the careful start crashed too. The last session is not even looked at: this window
//            keeps its own store, as a second one does, and the main store stays as it is, for
//            the start after "Try again".
//
//
// The number is zero again after START_GOOD_S, or after an ordinary close. After a careful start it
// is one, with the word `again`: the tabs as they are have not lived yet, and a tab that crashes
// every usual start costs one crash each time, not two. After a bare start it stays: that one has
// not opened the tabs.
//
// WHAT IS TYPED IN A BARE WINDOW is in its own store, and the next bare window takes that over
// (start_bare_adopt).
package main

import "base:intrinsics"
import fmt "src:say"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

START_GOOD_S :: 20.0
START_CAREFUL_AFTER :: 2
START_BARE_AFTER :: 3

Start_Mode :: enum u8 {
	Usual,
	Careful,
	Bare,
}

@(private = "file")
g_start: struct {
	mode:    Start_Mode,
	failed:  int, // the number in the file
	again:   bool, // a careful start lived since the first of them
	h:       rawptr, // the file, while a crash would count
	shown:   bool, // the first picture has been on the screen since `since`
	since:   time.Tick,
	restart: bool, // "Try again" was pressed
}

start_mode :: proc "contextless" () -> Start_Mode {return g_start.mode}
start_careful :: proc "contextless" () -> bool {return g_start.mode == .Careful}

// The first line of starts.txt is `failed <n>` or `failed <n> again`. Anything else is no
// number: zero.
start_failed_parse :: proc(data: string) -> (n: int, again: bool) {
	nl := strings.index_byte(data, '\n')
	if nl < 0 || !strings.has_prefix(data, "failed ") {return}
	s := data[len("failed "):nl]
	again = strings.has_suffix(s, START_AGAIN)
	v, ok := strconv.parse_int(strings.trim_suffix(s, START_AGAIN), 10)
	if !ok || v <= 0 || v >= 1000 {return 0, false}
	return v, again
}

@(private = "file")
START_AGAIN :: " again"

start_mode_after :: proc "contextless" (failed: int) -> Start_Mode {
	switch {
	case failed >= START_BARE_AFTER:
		return .Bare
	case failed >= START_CAREFUL_AFTER:
		return .Careful
	}
	return .Usual
}

// No allocation, no lock, no fmt: the crash handler calls it.
@(private = "file")
@(optimization_mode = "favor_size")
start_put :: proc "contextless" (n: int) -> bool {
	if g_start.h == nil {return false}
	b: [32]u8
	copy(b[:], "failed ")
	k := len("failed ")
	div := 100
	for div > 1 && n / div == 0 {div /= 10}
	for ; div > 0; div /= 10 {
		b[k] = u8('0' + (n / div) % 10)
		k += 1
	}
	if g_start.again && n > 0 {k += copy(b[k:], START_AGAIN)}
	b[k] = '\n'
	return plat.journal_rewind(g_start.h) && plat.journal_write(g_start.h, b[:k + 1]) && plat.journal_finish(g_start.h)
}

@(private = "file")
start_file :: proc() -> (path: string, ok: bool) {
	root := session_root() or_return
	return fmt.tprintf("%s\\starts.txt", root), true
}

// From here on a crash counts. Called by main once the store is this process's, before
// anything of the last session is read. Returns whether this process still writes the main
// store: a bare start does not.
start_begin :: proc(main_store: bool) -> bool {
	if !main_store {return false}
	when NEWTPAD_TESTS {
		g_start_crash = plat.env_text("NEWTPAD_TEST_START_CRASH", context.allocator)
		if g_driver.on && plat.env_text("NEWTPAD_TEST_COUNT_STARTS") == "" {return true}
	}
	path, ok := start_file()
	if !ok {return true}
	data, read := plat.file_read_all(path, context.temp_allocator)
	if read {g_start.failed, g_start.again = start_failed_parse(string(data))}
	g_start.mode = start_mode_after(g_start.failed)
	g_start.h, _ = plat.journal_open(path, cut = false)
	if g_start.mode != .Usual {base.log_warn("start: %d start(s) before this one crashed; this one is %v", g_start.failed, g_start.mode)}
	if g_start.mode != .Bare {return true}
	session_use_window_store()
	return false
}

// The crash handler (diag_on_fatal), before the texts are saved.
start_crashed :: proc "contextless" () {
	if g_start.h != nil {start_put(min(g_start.failed + 1, 999))}
}

// It lived, or the window closes in the ordinary way. A crash does not count any more.
start_good :: proc() {
	if g_start.h == nil {return}
	if g_start.mode != .Bare && g_start.failed != 0 {
		g_start.again = g_start.mode == .Careful
		g_start.failed = START_CAREFUL_AFTER - 1 if g_start.again else 0
		start_put(g_start.failed)
	}
	plat.journal_close(g_start.h)
	g_start.h = nil
}

// Once per frame, after the picture.
start_frame :: proc(a: ^App, w: ^plat.Window) {
	if g_start.restart {
		g_start.restart = false
		plat.window_request_close(w)
	}
	if g_start.h == nil && g_start.mode == .Usual {return}
	if !g_start.shown {
		g_start.shown, g_start.since = true, app_now()
		start_say(a)
	} else if time.duration_seconds(app_since(g_start.since)) >= START_GOOD_S {
		start_good()
	}
}

// The card of a careful or a bare start.
start_say :: proc(a: ^App) {
	// "The last two times" would not be true with a start between them that lived.
	many := []string{"two", "three", "four", "five", "six", "seven", "eight", "nine"}
	head := "Newtpad closed unexpectedly many times when it started."
	if g_start.again {
		head = "Newtpad closed unexpectedly again when it started."
	} else if k := g_start.failed - 2; k >= 0 && k < len(many) {
		head = fmt.tprintf("Newtpad closed unexpectedly the last %s times it started.", many[k])
	}
	#partial switch g_start.mode {
	case .Careful:
		notice_post(a, fmt.tprintf("%s Now it shows your tabs as plain text. Your unsaved texts are here.", head), .Info, .Start_Careful, {{"Open as usual", .None, ""}})
	case .Bare:
		texts := ""
		if dir, ok := start_backups(); ok {
			if names, _ := plat.dir_entries(dir, context.temp_allocator); len(names) > 0 {
				texts = " To read a backup, press Open folder and drag a file here."
			}
		}
		notice_post(a, fmt.tprintf("%s Your last tabs are safe, but not open.%s", head, texts), .Info, .Start_Bare, {{"Try again", .None, ""}, {"Open folder", .None, ""}} if texts != "" else {{"Try again", .None, ""}})
	}
}

@(private = "file")
start_backups :: proc() -> (dir: string, ok: bool) {
	root := session_root() or_return
	return fmt.tprintf("%s\\backups", root), true
}

// What was typed in the bare windows before this one, and in torn-off ones: their stores. If it
// was one of these that crashed, the number is over START_BARE_AFTER, and then only the ones that
// were saved after that crash come: starts.txt was written by it. How many there were.
start_bare_adopt :: proc(a: ^App) -> int {
	since := u64(0)
	if path, ok := start_file(); ok && g_start.failed > START_BARE_AFTER {since = plat.file_stamp(path).mtime}
	return session_adopt_orphans(a, since = since)
}

// A button of that card (notice_run).
start_press :: proc(a: ^App, id: Notice_Id, label: string) {
	switch {
	case id == .Start_Careful:
		start_usual(a)
	case label == "Open folder":
		if dir, ok := start_backups(); !ok || !plat.shell_open_folder(dir) {app_error(a, "Could not open the folder.")}
	case:
		// The next start is a careful one, whatever happened before.
		g_start.failed, g_start.again = START_CAREFUL_AFTER, true
		if !start_put_again() || !plat.exit_restart_arm(plat.exe_path(context.temp_allocator)) {
			notice_error(a, "Newtpad could not start itself again. Close it, and then start it.", .Program)
			return
		}
		g_start.restart = true // the next frame has the window
	}
}

// Write `failed` also when the file was let go of already, and count crashes again.
@(private = "file")
@(optimization_mode = "favor_size")
start_put_again :: proc() -> bool {
	if g_start.h == nil {
		path := start_file() or_return
		g_start.h = plat.journal_open(path, cut = false) or_return
	}
	return start_put(g_start.failed)
}

// "Open as usual": the types and the views that the tabs had, and the files of the others are
// read. If that crashes, the next start is a careful one at once.
start_usual :: proc(a: ^App) {
	g_start.mode = .Usual
	g_start.failed, g_start.again = START_CAREFUL_AFTER - 1, true
	start_put_again()
	g_start.shown, g_start.since = true, app_now()
	for d in a.docs {
		if d == nil || d.kind != .Text || d.later != nil || d.type_src == .User {continue}
		doc_type_resolve(d, .Open)
		if d.plain_kept {
			v := d.plain_view
			v.wrap = d.wrap
			doc_view_apply(d, v)
			d.plain_kept = false
		} else {
			app_apply_view_defaults(a, d)
		}
	}
}

when NEWTPAD_TESTS {
	@(private = "file")
	g_start_crash: string

	// A crash that a test planted at this place of a start.
	start_crash_here :: proc(place: string) {
		if g_start_crash != "" && g_start_crash == place {intrinsics.trap()}
	}

	// A process that starts, over the store that session_root names now.
	start_forget_for_test :: proc() {
		if g_start.h != nil {plat.journal_close(g_start.h)}
		g_start = {}
	}
}
