// Layer: program -- wires the base logger and the platform crash handler to the
// rest of the app. Owns the on-disk log file (append, size-capped), the crash
// directory, the save-on-fatal hook, and the routing of Odin panics/asserts into
// the same crash path. Breadcrumb helpers (diag_cmd, etc.) drop compact lines
// into the log ring so a crash report shows what the user was doing.
//
// Everything degrades quietly: if the session dir can't be found, logging is
// in-memory only and the crash handler still writes what it can.
package main

import "base:intrinsics"
import "base:runtime"
import fmt "src:say"
import filepath "src:pathname"
import "core:sync"
import "core:time"
import base "src:base"
import plat "src:platform"

@(private = "file")
@(optimization_mode = "favor_size")
djoin :: #force_no_inline proc(a, b: string) -> string {
	s, _ := filepath.join({a, b}, context.temp_allocator)
	return s
}

// DEBUG BEHAVIOR, separate from DEBUG SYMBOLS. Odin's `-debug` does both: it
// writes a PDB and sets ODIN_DEBUG. The release build needs the PDB (crash
// reports must resolve, the project notes) and must not get the behavior: log level
// Debug, warnings echoed to stderr, the debug-only asserts. So the release passes
// `-debug -define:NEWTPAD_DEBUG=false`, and nothing in src/ reads ODIN_DEBUG
// except this line and its twin in platform/file.odin. Same name, same default,
// so one -define sets both packages.
NEWTPAD_DEBUG :: #config(NEWTPAD_DEBUG, ODIN_DEBUG)

LOG_FILE_MAX :: 2 * 1024 * 1024 // roll the log when it passes this (bytes)

@(private = "file")
g_diag: struct {
	logf:    rawptr, // plat.append_open
	logf_ok: bool,
	mu:      sync.Mutex, // the sink runs on worker threads too
	app:     ^App, // for the save-on-crash hook
	primary: bool,
	sweep:   bool,
	written: bool, // atomic: the crash save is on disk, whole (diag_on_fatal)
}

// Set up logging + crash handling. Call once at startup, after session_dir is
// usable. `context.assertion_failure_proc` is set by the caller (in main), not
// here, because the Odin context propagates down the call tree, not up.
diag_init :: proc() {
	level := base.Log_Level.Info
	when NEWTPAD_DEBUG {level = .Debug}
	base.log_init(level)
	// See diag_preview_press. Read once, so the frame loop's check is a bool
	// rather than an environment lookup per click.
	if v, state := plat.env_read("NEWTPAD_PREVIEW_DIAG"); state == .Set && v != "0" {
		DIAG_PREVIEW = true
	}

	dir, ok := session_dir()
	if ok {
		logs := djoin(dir, "logs")
		plat.dir_create(logs)
		crashes := djoin(dir, "crashes")
		plat.dir_create(crashes)
		diag_open_log(djoin(logs, "newtpad.log"))
		plat.crash_install(crashes, NEWTPAD_VERSION, diag_on_fatal, diag_crash_work)
		diag_sweep_crashes(crashes)
	}

	base.log_set_sink(diag_sink)
	base.log_info("Newtpad %s starting (debug=%v)", NEWTPAD_VERSION, NEWTPAD_DEBUG)

	// Hand-maintained table whose failure mode is silent mis-coloring. Checked
	// here, not in an @(init), so its complaint reaches the log file -- see
	// file_types_check (highlight.odin).
	file_types_check()
}

// Delete the crash reports that are old (base.crash_files_old has the rule: the
// newest always stays, and only files with our own names count). At each start:
// one listing of a folder that is almost always empty.
@(private = "file")
diag_sweep_crashes :: proc(dir: string) {
	// Regular files only, and nothing at all when the folder is a link.
	found, ok := plat.dir_files(dir, "crash-*")
	if !ok || len(found) < 2 {return}
	files := make([]base.Crash_File, len(found), context.temp_allocator)
	for e, i in found {files[i] = {e.name, i64(e.mtime / 10_000_000) - 11_644_473_600}} // FILETIME to Unix
	n := 0
	for f in base.crash_files_old(files, time.to_unix_seconds(time.now())) {
		if plat.file_delete(djoin(dir, f)) {n += 1}
	}
	if n > 0 {base.log_info("removed %d old crash report file(s)", n)}
}

// Give the crash handler what it needs to save the user's work. Called from main
// once the App exists.
//
// A process that owns a store also opens that store's crash journal here: the
// handle the crash filter writes through (emergency.odin). After the start's
// restore, which adopted any journal a crash left.
diag_bind_app :: proc(app: ^App, primary, sweep: bool) {
	g_diag.app = app
	g_diag.primary = primary
	g_diag.sweep = sweep
	if primary {emergency_prepare(app)}
	// Where the crash message reads back what the save kept.
	journal := ""
	if dir, ok := session_dir(); ok && primary {journal = djoin(dir, EMERG_FILE)}
	plat.crash_journal_path(journal)
	plat.crash_window_store(session_owns_window_store())
}

@(private = "file")
diag_open_log :: proc(path: string) {
	// Roll when the file gets large: keep one .old, start fresh. Bounded, no
	// unbounded growth on a long-lived daily driver.
	if st := plat.file_stamp(path); st.ok && st.size > LOG_FILE_MAX {
		plat.file_rename_over(path, fmt.tprintf("%s.old", path))
	}
	g_diag.logf, g_diag.logf_ok = plat.append_open(path)
}

when NEWTPAD_TESTS {
	// One start's log at `path`: opened, one line, closed. The real one goes on after it.
	diag_log_for_test :: proc(path, line: string) {
		was, was_ok := g_diag.logf, g_diag.logf_ok
		diag_open_log(path)
		if g_diag.logf_ok {
			plat.journal_write(g_diag.logf, transmute([]u8)line)
			plat.append_close(g_diag.logf)
		}
		g_diag.logf, g_diag.logf_ok = was, was_ok
	}
}

// The log sink: append every line to the file, and echo warnings+ to the console
// on debug builds. Thread-safe. Formats into a stack buffer -- no heap on the
// path a worker thread hits constantly.
@(private = "file")
@(optimization_mode = "favor_size")
diag_sink :: proc(level: base.Log_Level, seq: u64, t_ms: f64, msg: string) {
	buf: [base.LOG_LINE_MAX + 48]u8
	line := fmt.bprintf(buf[:], "[%9.1f] %s %s\n", t_ms, base.log_level_name(level), msg)
	sync.mutex_lock(&g_diag.mu)
	if g_diag.logf_ok {plat.journal_write(g_diag.logf, transmute([]u8)line)}
	sync.mutex_unlock(&g_diag.mu)
	when NEWTPAD_DEBUG {
		if level >= .Warn {fmt.eprint(line)}
	}
}

// Save-the-user's-work hook, run from the crash handler before the process dies.
// Never sweeps backups (a half-corrupt App must not delete files). It no longer
// flushes or closes the log: that took g_diag.mu, which the faulting thread may
// hold (the sink), and the file's writes are already in the OS's cache, which
// outlives the process.
//
// The save is the crash journal, not session_save: session_save allocates, opens
// paths and was measured waiting for a heap another thread held.
// emergency_write takes no lock and allocates nothing; the next start converts
// the journal into backups and session.txt (emergency_adopt).
@(private = "file")
@(optimization_mode = "favor_size")
diag_on_fatal :: proc() {
	start_crashed()
	if g_diag.primary && g_diag.app != nil {
		if emergency_write(g_diag.app) {intrinsics.atomic_store(&g_diag.written, true)}
	}
}

// --- what the crash message says about the user's work ---------------------------
//
// Run by the crash reporter's helper thread, after the report is on disk and just
// before the box: the main thread is stopped or is the one that faulted. The
// save's own rules hold here too: no heap, no fmt, no log, no lock, no path made.

// The answer comes from the journal itself, read back: the records that hold no
// text are exactly the tabs whose changes were not saved, whatever the reason was.
@(private = "file")
@(optimization_mode = "favor_size")
diag_crash_work :: proc(w: ^plat.Crash_Work) {
	a := g_diag.app
	if a == nil {
		w.state = .Starting
		return
	}
	if !plat.mem_peek(&a.settings.restore_session, &w.tabs_back, size_of(bool)) {return}
	if intrinsics.atomic_load(&g_diag.written) {
		w.state = .Written
		if !diag_work_from_journal(w) {w^ = {}}
		return
	}
	w.state = .Not_Written
	if !diag_work_from_tabs(w, a) {w^ = {}}
}

// Walk the journal's records by their fixed heads; the texts are stepped over.
// False when the file is not what emergency_write leaves.
@(private = "file")
diag_work_from_journal :: proc(w: ^plat.Crash_Work) -> bool {
	h := plat.crash_journal_open()
	if h == nil {return false}
	defer plat.crash_journal_close(h)
	tr: Emerg_Trailer
	end := plat.crash_journal_size(h) - size_of(tr)
	if !plat.crash_journal_read(h, end, &tr, size_of(tr)) || i64(tr.total) != end {return false}
	off := i64(size_of(Emerg_Header))
	for _ in 0 ..< tr.count {
		r: Emerg_Rec
		if !plat.crash_journal_read(h, off, &r, size_of(r)) {return false}
		if r.nbook > SESSION_BOOKMARKS_MAX || r.text_len < 0 || r.text_len > BACKUP_MAX {return false}
		path_at := off + size_of(r) + i64(r.nbook) * 8
		off = path_at + i64(r.path_len) + r.text_len + 8 // and the record's own hash
		if off > end {return false}
		if r.flags & (EMERG_TEXT | EMERG_CLEAN) != 0 {continue}
		// The end of the path holds the file's name.
		buf: [512]u8
		n := min(int(r.path_len), len(buf))
		if !plat.crash_journal_read(h, path_at + i64(r.path_len) - i64(n), &buf, n) {return false}
		why := plat.Crash_Lost_Why.Unsaved
		switch {
		case r.flags & EMERG_BACKUP_GOOD != 0:
			why = .Old_Backup
		case r.flags & EMERG_UNAVAILABLE == 0:
			why = .Too_Large // needed, and past the size a backup holds
		}
		plat.crash_lost_add(w, diag_file_name(string(buf[:n])), why)
	}
	return off == end
}

// No save: every tab with unsaved changes, from the tabs themselves.
@(private = "file")
diag_work_from_tabs :: proc(w: ^plat.Crash_Work, a: ^App) -> bool {
	docs: runtime.Raw_Dynamic_Array
	if !plat.mem_peek(&a.docs, &docs, size_of(docs)) || docs.len < 0 || docs.len > docs.cap {return false}
	for i in 0 ..< docs.len {
		at: rawptr
		if !plat.mem_peek(rawptr(uintptr(docs.data) + uintptr(i * size_of(rawptr))), &at, size_of(at)) {return false}
		if at == nil {continue}
		d := &g_diag_tab
		if !plat.mem_peek(at, d, size_of(Document)) {return false}
		if !diag_has_unsaved(d) {continue}
		// The end of the path holds the file's name.
		p := transmute(runtime.Raw_String)d.path
		if p.len < 0 || p.len > 1 << 20 {return false}
		buf: [512]u8
		n := min(p.len, len(buf))
		if n > 0 && !plat.mem_peek(rawptr(uintptr(p.data) + uintptr(p.len - n)), &buf, n) {return false}
		kept := g_diag.primary && d.backup_good && d.backup_slot > 0
		plat.crash_lost_add(w, diag_file_name(string(buf[:n])), .Old_Backup if kept else .Unsaved)
	}
	return true
}

// One tab, copied out of what the crash may have damaged.
@(private = "file")
g_diag_tab: Document

// The same words for the other way Newtpad ends by itself: the graphics device is
// lost for good, no question can be drawn, and the window closes after a last save
// (main.odin). `saved` is that session_save's own answer, which is only about
// session.txt: it is true also when a tab was over the limit or its backup could
// not be written. So each tab with unsaved text is looked at, and it counts as kept
// only when the next start shows it: its Recovered file holds it, or the
// session.txt on disk names a backup of exactly this text and the next start reads
// it. Temp-allocated.
device_lost_text :: proc(a: ^App, owns, saved: bool) -> string {
	w: plat.Crash_Work
	kept := 0
	reads := owns && a.settings.restore_session // the next start reads this store's session.txt
	for d in a.docs {
		if !diag_has_unsaved(d) {continue}
		if recovered_holds(d) {kept += 1;continue}
		backup := false
		if reads && d.backup_good && d.backup_slot > 0 {
			for n in session_store().committed {if n == d.backup_slot - 1 {backup = true}}
		}
		if backup && d.backup_rev == d.revision {kept += 1;continue}
		why := plat.Crash_Lost_Why.Unsaved
		if d.pt.length > BACKUP_MAX {why = .Too_Large} else if backup {why = .Old_Backup}
		plat.crash_lost_add(&w, diag_file_name(d.path), why)
	}
	session := reads && saved
	w.later = session_owns_window_store()
	w.state = .Written if session || kept > 0 || (owns && saved && w.n_lost == 0) else .Not_Written
	w.tabs_back = session
	return plat.crash_work_text(&w, make([]u8, plat.CRASH_WORK_MAX, context.temp_allocator))
}

// Whether a tab holds text that is in no file of the user's. An untitled tab that
// was typed into and emptied again holds nothing.
@(private = "file")
diag_has_unsaved :: proc "contextless" (d: ^Document) -> bool {
	if d == nil || about_tab(d) || (d.path == "" && d.pt.length == 0) {return false}
	return doc_unsaved(d) || d.path == ""
}

@(private = "file")
diag_file_name :: proc "contextless" (path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '\\' || path[i] == '/' {return path[i + 1:]}
	}
	return path
}

when NEWTPAD_TESTS {
	// Take and keep the log sink's lock, for crashsavetest's child (`crashtest
	// diaglock`): a fault while it is held is a case the filter must survive.
	diag_hold_lock_for_test :: proc() {sync.mutex_lock(&g_diag.mu)}
}

// An Odin context with the crash-reporter assertion hook installed, for the
// contextless callbacks the window procedure invokes.
//
// runtime.default_context() resets context.assertion_failure_proc to the runtime
// default, so a panic, assert or bounds check inside on_resize or on_dpi skipped
// the crash path the rest of the app gets -- on the two callbacks that run while
// the window is being manipulated. Every place that needs a fresh context uses
// this, so the hook is named in exactly one place.
diag_context :: proc "contextless" () -> runtime.Context {
	c := runtime.default_context()
	c.assertion_failure_proc = diag_assert_fail
	return c
}

// Route Odin panics/asserts (`assert`, `panic`, bounds checks) through the crash
// path: record the reason in the log ring, then trap. The trap raises an illegal
// instruction, which the platform unhandled-exception filter catches and turns
// into a full dump + report + save + message -- the same path as a hardware
// fault, so panics and access violations get identical treatment.
//
// The reason goes into the crash report's own fixed buffer FIRST, by byte copy:
// an assertion inside the logger, the allocator or the temp arena must not need
// any of them to be reported. The log line follows with log_try, which drops
// the line rather than wait on a lock this thread may already hold.
@(optimization_mode = "favor_size")
diag_assert_fail :: proc(prefix, message: string, loc: runtime.Source_Code_Location) -> ! {
	plat.crash_note(prefix, reset = true)
	plat.crash_note(": ")
	plat.crash_note(message)
	plat.crash_note(" (")
	plat.crash_note(loc.file_path)
	plat.crash_note(":")
	plat.crash_note_int(int(loc.line))
	plat.crash_note(")")
	base.log_try(.Error, "%s: %s (%s:%d:%d)", prefix, message, loc.file_path, loc.line, loc.column)
	intrinsics.trap()
}

// --- breadcrumbs ------------------------------------------------------------
// Compact, cheap lines that make a crash report readable. Kept out of the hot
// per-frame path; these mark user-visible events.

// Commands at INFO, so a release report keeps them (CRASH-04: the 0.91.0 report
// retained 3 lines over 23 minutes, because this was debug-only). Except the
// keystroke-rate ones -- caret moves, typing's edits, block extends -- which a
// held key would repeat until they pushed everything else out of the ring.
diag_cmd :: proc(cmd: Command_Id) {
	if diag_cmd_retained(cmd) {
		base.log_info("cmd %v", cmd)
	} else {
		base.log_debug("cmd %v", cmd)
	}
}

diag_cmd_retained :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .None, .Cursor_Left ..= .Insert_Tab, .Block_Extend_Left ..= .Block_Extend_Down:
		return false
	}
	return true
}

// Tab lifecycle at INFO (CRASH-04): which slot, whether it was the active one,
// how many are open -- and never a path (CRASH-06). A retained "tab close slot=2
// active=true" would have settled issue #1 from the .txt alone.
@(optimization_mode = "favor_size")
diag_tab :: proc(what: string, slot: int, active: bool, open: int) {
	base.log_info("tab %s slot=%d active=%v open=%d", what, slot, active, open)
}

// PRESS-ROUTING DIAGNOSTIC, off unless NEWTPAD_PREVIEW_DIAG is set.
//
// the owner, live use 2026-08-06: *"i can't drag, right-click, etc, copy, anything on
// the preview"*. The preview's hit-test and its selection-to-text path both pass
// headlessly (`mdhittest`, with a real offscreen device), so the defect is in the
// frame loop's ROUTING of the press -- and the frame loop is the one thing this
// environment cannot execute. Three bugs have now hidden
// there for exactly that reason.
//
// So the app reports instead. One line per press over a markdown pane, naming
// every gate between the press arriving and the selection starting, so the FIRST
// `false` in the line is the bug. Behind an env var because it writes a line per
// click and nobody wants that by default.
diag_preview_press :: proc(
	mx, my, chrome_top, ed_right, x_gate: f32,
	mode: Md_Mode,
	clicks: int,
	ctrl, outer_gate, ro, x_ok, count_ok, resolved, sel_on: bool,
	latch_scroll, latch_hscroll, latch_preview, latch_divider, latch_col, latch_menu: bool,
) {
	if !DIAG_PREVIEW {return}
	base.log_info(
		"press mode=%v at=(%.0f,%.0f) clicks=%d ctrl=%v | outer=%v chrome_top=%.0f | ro=%v latches[v=%v h=%v prev=%v div=%v col=%v menu=%v] | x_ok=%v (x>=%.0f ed_right=%.0f) count_ok=%v | resolved=%v -> sel_on=%v",
		mode, mx, my, clicks, ctrl,
		outer_gate, chrome_top,
		ro, latch_scroll, latch_hscroll, latch_preview, latch_divider, latch_col, latch_menu,
		x_ok, x_gate, ed_right, count_ok,
		resolved, sel_on,
	)
}

// Set once at startup from the environment.
DIAG_PREVIEW := false

// The size, not the path (CRASH-06): the log ring goes into a crash report the
// user is invited to attach to a public issue, and a path names the account and
// the document. Not the extension either: reading one outside filetype.odin is a
// type decision (filetypeseamtest).
diag_open :: proc(path: string, size: int, ok: bool) {
	_ = path
	if ok {
		base.log_info("open file (%d bytes)", size)
	} else {
		base.log_warn("open failed")
	}
}

// Flush the log on a clean exit too, so a normal shutdown's tail is on disk.
@(optimization_mode = "favor_size")
diag_shutdown :: proc() {
	base.log_info("Newtpad exiting")
	sync.mutex_lock(&g_diag.mu)
	if g_diag.logf_ok {
		plat.append_close(g_diag.logf)
		g_diag.logf_ok = false
	}
	sync.mutex_unlock(&g_diag.mu)
}
