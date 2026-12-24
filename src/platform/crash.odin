// Layer: platform -- the last line of defense. Arms an unhandled-exception
// filter so a hard crash (access violation, illegal instruction -- which is
// also what an Odin panic/assert traps to) does three things before the process
// dies: save the user's unsaved work, drop a .dmp minidump for offline analysis,
// and write a human-readable .txt report that folds in the log breadcrumb trail
// so a "random" crash arrives with the sequence that led to it. Then it tells
// the user what was saved, what was not, and where the report is.
//
// THE FILTER RUNS IN A BROKEN PROCESS, and is split in two for that reason. The SAVE runs on the faulting thread and must succeed whatever
// state the process is in: it takes no lock, calls no allocator (neither the
// heap nor the temp allocator), formats nothing with fmt, and opens no path --
// everything it needs (the journal's handle, buffers, the main thread's handle)
// was prepared at arm time. The REPORT (dump, .txt, message box) runs on a
// helper thread created at arm time, and may fail or hang: the filter gives it
// 20 s and then ends the process, because the work is already on disk. Before
// this split the filter took the log lock first and waited forever when the
// faulting thread held it, and the save waited for the heap (reproduced).
package platform

import "base:intrinsics"
import "base:runtime"
import base "src:base"
import win "core:sys/windows"

// GetTickCount64 and GetSystemTime aren't in the Odin bindings. (drive.odin
// uses GetTickCount64 too.)
foreign import kernel32 "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32 {
	GetTickCount64 :: proc() -> u64 ---
	GetSystemTime :: proc(st: ^win.SYSTEMTIME) ---
	// Windows 8.1 and later.
	PssCaptureSnapshot :: proc(process: win.HANDLE, flags, context_flags: win.DWORD, snapshot: ^win.HANDLE) -> win.DWORD ---
	PssFreeSnapshot :: proc(process, snapshot: win.HANDLE) -> win.DWORD ---
}
foreign import dbghelp_crash "system:Dbghelp.lib"
@(default_calling_convention = "system")
foreign dbghelp_crash {
	SymInitializeW :: proc(process: win.HANDLE, search_path: win.wstring, invade: win.BOOL) -> win.BOOL ---
}
foreign import user32_crash "system:User32.lib"
@(default_calling_convention = "system")
foreign user32_crash {
	EnumThreadWindows :: proc(tid: win.DWORD, fn: proc "system" (hwnd: win.HWND, lp: win.LPARAM) -> win.BOOL, lp: win.LPARAM) -> win.BOOL ---
}

// The longest crash directory the filter can name a file in, in UTF-16 units.
@(private = "file")
CRASH_PATH_MAX :: 1024

// What the crash save kept, in the words the box needs. `on_work` (diag.odin)
// fills it on the helper thread, after the report is on disk.
Crash_Work_State :: enum u8 {
	Unknown, // it could not be read back
	Starting, // no tabs yet: nothing was typed
	Written, // the save is on disk; `lost` names what is not in it
	Not_Written, // no save; `lost` names every tab with unsaved changes
}

Crash_Lost_Why :: enum u8 {
	Unsaved,
	Too_Large, // over the size a crash save holds
	Old_Backup, // the last automatic backup of it is on disk
}

// Lines the box shows before "and N more tabs".
CRASH_LOST_SHOWN :: 5
CRASH_NAME_MAX :: 80 // bytes of a file name

Crash_Lost :: struct {
	name: [CRASH_NAME_MAX]u8, // "" for a tab that never had a file
	n:    int,
	why:  Crash_Lost_Why,
}

Crash_Work :: struct {
	state:     Crash_Work_State,
	tabs_back: bool, // the open tabs come back too, not only their unsaved text
	later:     bool, // a torn-off window: its store is only read by a start with no Newtpad open
	lost:      [CRASH_LOST_SHOWN]Crash_Lost,
	n_lost:    int, // all of them, also past the shown ones
	n_backup:  int, // how many of them have an automatic backup
}

// Name one tab whose newest changes were not saved. A long name is cut between
// two characters.
@(optimization_mode = "favor_size")
crash_lost_add :: proc "contextless" (w: ^Crash_Work, name: string, why: Crash_Lost_Why) {
	if why == .Old_Backup {w.n_backup += 1}
	if w.n_lost < CRASH_LOST_SHOWN {
		l := &w.lost[w.n_lost]
		l.why = why
		n := len(name)
		cut := n > CRASH_NAME_MAX
		if cut {
			n = CRASH_NAME_MAX - 3
			for n > 0 && name[n] & 0xC0 == 0x80 {n -= 1}
		}
		for i in 0 ..< n {l.name[i] = name[i]}
		if cut {
			for _ in 0 ..< 3 {l.name[n] = '.';n += 1}
		}
		l.n = n
	}
	w.n_lost += 1
}

@(private = "file")
Crash_State :: struct {
	dir:      string, // where .dmp/.txt land (heap-cloned, lives for the process)
	version:  string,
	on_fatal: proc(), // save-the-user's-work hook: must not allocate or lock
	on_work:  proc(w: ^Crash_Work), // what that save kept, for the box; the same rules, on the helper
	installed: bool,
	// CRASH-08: the thread id that handles the crash, 0 while none does. Taken
	// with a compare-and-swap; a plain bool let two threads that faulted at once
	// both pass the check, and the second one's EXECUTE_HANDLER ended the process
	// under the first one's save.
	owner:     u32,
	silent:    bool, // suppress the message box (headless crash tests)
	// Everything the issue URL needs that is knowable BEFORE the fault, captured
	// at arm time so the filter does not have to ask the OS anything. `ver` is
	// `version` reduced to URL-safe characters, in fixed storage -- the filter
	// must not allocate to build a string it is about to hand to the shell.
	os_major:  u32,
	os_minor:  u32,
	os_build:  u32,
	ver:       [32]u8,
	ver_len:   int,
	// The exe's own image, so a release report can be resolved against the
	// archived PDB (CRASH-02): ASLR moves the base every run, and an absolute
	// address without it is a puzzle. `stamp` is the PE header's TimeDateStamp,
	// which says which build's PDB to use.
	mod_base:  uintptr,
	mod_size:  uintptr,
	mod_stamp: u32,
	// %USERPROFILE%, captured at arm time, so the report can write the account's
	// folder as the literal "%USERPROFILE%" (CRASH-06). Fixed storage: the
	// filter must not allocate to redact.
	home:      [260]u8,
	home_len:  int,
	// The crash directory twice, as UTF-16, prepared at arm time: `dir_w` in the
	// long-path form the file opens use, `dir_show` as the user wrote it, for the
	// message box. The helper appends the file name in place.
	dir_w:     [CRASH_PATH_MAX]u16,
	dir_w_len: int,
	dir_show:  [CRASH_PATH_MAX]u16,
	dir_show_len: int,
	// The crash save's own file, in the form an open uses: read back for the box.
	journal_w: [CRASH_PATH_MAX]u16,
	journal_w_len: int,
	// The main thread, so a worker that faults can stop it before the save reads
	// the documents it edits.
	main_tid:    u32,
	main_thread: win.HANDLE,
	window_store: bool, // Crash_Work.later, for every message this process shows
	named:     bool, // the report's two files are open under a name (crash_open_pair)
	saving:    bool, // the filter is inside on_fatal (crash_save_fault)
	helper_fault: bool, // the helper has gone wrong once already
	// The helper thread and its two events: `go` wakes it, `reported` says the
	// dump and the report are written.
	helper:     win.HANDLE,
	helper_tid: u32,
	go:         win.HANDLE,
	reported:   win.HANDLE,
	// The fault, as the filter saw it, for the helper.
	code:      u32,
	addr:      uintptr,
	info:      ^win.EXCEPTION_POINTERS,
	fault_tid: u32,
	frames:    [48]uintptr, // captured on the faulting thread; the helper's own stack says nothing
	nframes:   int,
	// What a panic or an assert said (diag_assert_fail), copied byte by byte.
	note:      [512]u8,
	note_len:  int,
	// What became of the dump, for the report.
	dump_done: bool,
	dump_err:  u32, // 0: written
	// The report's full path, as the helper named it, for the message box.
	txt_w:     [CRASH_PATH_MAX + 64]u16,
	box_dump:  bool, // crashboxtest: write the box's text to <crashes>\box.txt
}

// The exe's image base, size and PE timestamp, read from its own headers.
@(private = "file")
crash_module_info :: proc() -> (base_addr, size: uintptr, stamp: u32) {
	m := uintptr(win.GetModuleHandleW(nil))
	if m == 0 {return}
	if (^u16)(m)^ != 0x5A4D {return} // "MZ"
	pe := m + uintptr((^i32)(m + 0x3C)^)
	if (^u32)(pe)^ != 0x0000_4550 {return} // "PE\0\0"
	stamp = (^u32)(pe + 8)^ // COFF TimeDateStamp
	size = uintptr((^u32)(pe + 24 + 56)^) // optional header SizeOfImage
	return m, size, stamp
}

// `addr` as an offset into the exe's image, if it is inside it.
crash_rva :: proc "contextless" (addr: uintptr) -> (rva: uintptr, ok: bool) {
	if g_crash.mod_base == 0 || addr < g_crash.mod_base || addr - g_crash.mod_base >= g_crash.mod_size {return}
	return addr - g_crash.mod_base, true
}

// `s` with every case-insensitive occurrence of the captured %USERPROFILE%
// written as the literal "%USERPROFILE%", into `out` (allocation-free). The
// report's log lines carry paths -- the crash directory, a session directory --
// and the account name in them is the user's, not ours to publish.
@(optimization_mode = "favor_size")
crash_redact :: proc "contextless" (s: string, out: []u8) -> string {
	home := string(g_crash.home[:g_crash.home_len])
	REPL := "%USERPROFILE%"
	n := 0
	i := 0
	for i < len(s) {
		if len(home) > 0 && i + len(home) <= len(s) && crash_eq_fold(s[i:i + len(home)], home) {
			for j in 0 ..< len(REPL) {if n < len(out) {out[n] = REPL[j];n += 1}}
			i += len(home)
			continue
		}
		if n < len(out) {out[n] = s[i];n += 1}
		i += 1
	}
	return string(out[:n])
}

@(private = "file")
crash_eq_fold :: proc "contextless" (a, b: string) -> bool {
	if len(a) != len(b) {return false}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x >= 'A' && x <= 'Z' {x += 32}
		if y >= 'A' && y <= 'Z' {y += 32}
		if x == '/' {x = '\\'}
		if y == '/' {y = '\\'}
		if x != y {return false}
	}
	return true
}

// Suppress the crash message box (for headless tests that trigger a real fault
// and then inspect the .dmp/.txt from outside the process).
crash_set_silent :: proc(v: bool) {g_crash.silent = v}

@(private = "file")
g_crash: Crash_State

// A crash is being handled: the documents may be broken, and nobody else reads them.
crash_started :: proc "contextless" () -> bool {return intrinsics.atomic_load(&g_crash.owner) != 0}

// --- the report's appender: no heap, no fmt ---------------------------------
//
// The report is written by hand into a fixed buffer. fmt was the last thing in
// the crash path that could allocate (a width or a type it does not format in
// place) and it is not needed for a dozen numbers. Overflow is remembered, not
// written past.

Crash_Buf :: struct {
	b:    []u8,
	n:    int,
	full: bool, // something did not fit
}

@(optimization_mode = "favor_size")
crash_buf_str :: #force_no_inline proc "contextless" (c: ^Crash_Buf, s: string) {
	for i in 0 ..< len(s) {
		if c.n >= len(c.b) {c.full = true;return}
		c.b[c.n] = s[i]
		c.n += 1
	}
}

@(optimization_mode = "favor_size")
crash_buf_byte :: #force_no_inline proc "contextless" (c: ^Crash_Buf, x: u8) {
	if c.n >= len(c.b) {c.full = true;return}
	c.b[c.n] = x
	c.n += 1
}

// `v` in decimal, at least `width` wide, padded on the left with spaces.
@(optimization_mode = "favor_size")
crash_buf_dec :: proc "contextless" (c: ^Crash_Buf, v: i64, width := 0) {
	tmp: [24]u8
	n := 0
	neg := v < 0
	u := u64(-v) if neg else u64(v)
	for {
		tmp[n] = u8('0' + u % 10)
		n += 1
		u /= 10
		if u == 0 {break}
	}
	if neg {tmp[n] = '-';n += 1}
	for _ in n ..< width {crash_buf_byte(c, ' ')}
	for i := n - 1; i >= 0; i -= 1 {crash_buf_byte(c, tmp[i])}
}

// `v` in lowercase hex, at least `width` digits, padded with zeros (fmt's %x
// and %0Nx).
@(optimization_mode = "favor_size")
crash_buf_hex :: proc "contextless" (c: ^Crash_Buf, v: u64, width := 0) {
	DIG := "0123456789abcdef"
	tmp: [16]u8
	n := 0
	u := v
	for {
		tmp[n] = DIG[u & 15]
		n += 1
		u >>= 4
		if u == 0 {break}
	}
	for _ in n ..< width {crash_buf_byte(c, '0')}
	for i := n - 1; i >= 0; i -= 1 {crash_buf_byte(c, tmp[i])}
}

// `v` with one decimal, right-aligned in `width` (fmt's %N.1f for the log's
// millisecond stamps).
crash_buf_f1 :: proc "contextless" (c: ^Crash_Buf, v: f64, width: int) {
	x := v if v > 0 else 0
	if x > 1e15 {x = 1e15}
	t := u64(x * 10 + 0.5)
	tmp: [24]u8
	n := 0
	tmp[n] = u8('0' + t % 10)
	n += 1
	tmp[n] = '.'
	n += 1
	t /= 10
	for {
		tmp[n] = u8('0' + t % 10)
		n += 1
		t /= 10
		if t == 0 {break}
	}
	for _ in n ..< width {crash_buf_byte(c, ' ')}
	for i := n - 1; i >= 0; i -= 1 {crash_buf_byte(c, tmp[i])}
}

@(optimization_mode = "favor_size")
crash_buf_string :: #force_no_inline proc "contextless" (c: ^Crash_Buf) -> string {return string(c.b[:c.n])}

// Append an ASCII or UTF-8 string to a UTF-16 buffer (ASCII only is widened
// exactly; the texts here are ours and ASCII).
@(private = "file")
@(optimization_mode = "favor_size")
wbuf_ascii :: #force_no_inline proc "contextless" (b: []u16, n: ^int, s: string) {
	for i in 0 ..< len(s) {
		if n^ >= len(b) - 1 {return}
		b[n^] = u16(s[i])
		n^ += 1
	}
}

@(private = "file")
wbuf_wide :: proc "contextless" (b: []u16, n: ^int, w: []u16) {
	for x in w {
		if x == 0 {return}
		if n^ >= len(b) - 1 {return}
		b[n^] = x
		n^ += 1
	}
}

// Append UTF-8 text (it holds file names). All of it or, when it does not fit,
// nothing; no heap.
@(private = "file")
wbuf_utf8 :: proc "contextless" (b: []u16, n: ^int, s: string) {
	room := len(b) - 1 - n^
	if len(s) == 0 || room <= 0 {return}
	k := win.MultiByteToWideChar(win.CP_UTF8, 0, raw_data(s), i32(len(s)), raw_data(b[n^:]), i32(room))
	if k > 0 {n^ += int(k)}
}

// Copy a NUL-terminated wide string into fixed storage; its length, or -1 if it
// did not fit.
@(private = "file")
wcopy_fixed :: proc(dst: []u16, src: win.wstring) -> int {
	if src == nil {return -1}
	p := ([^]u16)(src)
	n := 0
	for p[n] != 0 {
		if n >= len(dst) - 1 {return -1}
		dst[n] = p[n]
		n += 1
	}
	dst[n] = 0
	return n
}

// Arm crash handling. `crash_dir` is where reports are written (created by the
// caller); `version` is stamped into every report; `on_fatal` saves open work
// and must follow the filter's rules (no allocation, no lock). Call once, early,
// ON THE MAIN THREAD -- before the window exists is fine. A second call updates
// the directory, the version and the hooks (tests re-arm). `on_work` says what
// on_fatal's save kept (Crash_Work); with none the box says that it cannot tell.
crash_install :: proc(crash_dir: string, version: string, on_fatal: proc(), on_work: proc(w: ^Crash_Work) = nil) {
	delete(g_crash.dir)
	delete(g_crash.version)
	g_crash.dir = clone_str(crash_dir) // must outlive every frame's temp arena
	g_crash.version = clone_str(version)
	g_crash.on_fatal = on_fatal
	g_crash.on_work = on_work

	// The two things the issue URL needs that the filter should not have to go
	// and get: the OS version, and a URL-safe copy of the product version. Doing
	// this here rather than in the filter is the design's own instruction -- the
	// version and OS are known at arm time and only the exception code is not.
	//
	// RtlGetVersion rather than GetVersionExW: it reports the real build whether
	// or not a compatibility manifest is present, so the number in a report is
	// the machine's, not a shim's.
	osvi: win.OSVERSIONINFOEXW
	osvi.dwOSVersionInfoSize = size_of(osvi)
	if win.RtlGetVersion(&osvi) == 0 {
		g_crash.os_major, g_crash.os_minor, g_crash.os_build = osvi.dwMajorVersion, osvi.dwMinorVersion, osvi.dwBuildNumber
	}
	// Reduced to [A-Za-z0-9.-]. `version` is a compile-time constant today, but
	// this is the one caller-supplied string that reaches a URL, and "today's
	// caller passes something safe" is not a property the URL builder can rely
	// on. Anything else is dropped rather than escaped: there is no percent
	// encoder here on purpose (see crash_issue_url).
	g_crash.ver_len = 0 // re-arming must replace the version, not append to it
	for i in 0 ..< len(version) {
		if g_crash.ver_len >= len(g_crash.ver) {break}
		c := version[i]
		safe :=
			(c >= 'a' && c <= 'z') ||
			(c >= 'A' && c <= 'Z') ||
			(c >= '0' && c <= '9') ||
			c == '.' ||
			c == '-'
		if safe {
			g_crash.ver[g_crash.ver_len] = c
			g_crash.ver_len += 1
		}
	}

	g_crash.mod_base, g_crash.mod_size, g_crash.mod_stamp = crash_module_info()
	g_crash.home_len = 0
	{
		hb: [260]u16
		n := win.GetEnvironmentVariableW(win.L("USERPROFILE"), &hb[0], u32(len(hb)))
		// Under 4 characters ("C:\") would redact far more than a home folder.
		if n > 3 && int(n) < len(hb) {
			hs := win.wstring_to_utf8(g_crash.home[:], cast(win.wstring)&hb[0], int(n))
			g_crash.home_len = len(hs)
		}
	}

	// The paths, now: the filter may not convert one (path parsing allocates).
	g_crash.dir_w_len = max(wcopy_fixed(g_crash.dir_w[:], wide_path(crash_dir)), 0)
	g_crash.dir_show_len = max(wcopy_fixed(g_crash.dir_show[:], win.utf8_to_wstring(crash_dir, context.temp_allocator)), 0)

	if !g_crash.installed {
		g_crash.installed = true
		g_crash.main_tid = u32(win.GetCurrentThreadId())
		self := win.GetCurrentProcess()
		win.DuplicateHandle(self, win.GetCurrentThread(), self, &g_crash.main_thread, 0, win.FALSE, win.DUPLICATE_SAME_ACCESS)
		g_crash.go = win.CreateEventW(nil, win.FALSE, win.FALSE, nil)
		g_crash.reported = win.CreateEventW(nil, win.TRUE, win.FALSE, nil)
		if g_crash.go != nil && g_crash.reported != nil {
			tid: win.DWORD
			g_crash.helper = win.CreateThread(nil, 0, crash_helper, nil, 0, &tid)
			g_crash.helper_tid = u32(tid)
		}
		win.SetUnhandledExceptionFilter(crash_filter)
		win.AddVectoredExceptionHandler(1, crash_save_fault)
	}
	base.log_info("crash handler armed; reports -> %s", crash_dir)
}

// The file the crash save writes, set while the process is healthy: the box's
// text is made from what is IN it, and a crashed process converts no path. "":
// this process has none.
crash_journal_path :: proc(path: string) {
	g_crash.journal_w_len = 0
	if path != "" {g_crash.journal_w_len = max(wcopy_fixed(g_crash.journal_w[:], wide_path(path)), 0)}
}

// Read that file back, on the helper thread: no heap of ours, no lock. nil when
// there is none or it does not open.
crash_journal_open :: proc "contextless" () -> rawptr {
	if g_crash.journal_w_len == 0 {return nil}
	h := win.CreateFileW(cast(win.wstring)&g_crash.journal_w[0], win.GENERIC_READ, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
	return nil if h == win.INVALID_HANDLE_VALUE else rawptr(h)
}

crash_journal_size :: proc "contextless" (h: rawptr) -> i64 {
	n: win.LARGE_INTEGER
	return i64(n) if win.GetFileSizeEx(win.HANDLE(h), &n) else 0
}

// All of `size` bytes at `off`, into `p`. False when they are not there.
crash_journal_read :: proc "contextless" (h: rawptr, off: i64, p: rawptr, size: int) -> bool {
	if off < 0 || size < 0 {return false}
	if size == 0 {return true}
	if !win.SetFilePointerEx(win.HANDLE(h), win.LARGE_INTEGER(off), nil, win.FILE_BEGIN) {return false}
	got: win.DWORD
	return bool(win.ReadFile(win.HANDLE(h), p, u32(size), &got, nil)) && int(got) == size
}

crash_journal_close :: proc "contextless" (h: rawptr) {
	if h != nil {win.CloseHandle(win.HANDLE(h))}
}

@(private = "file")
clone_str :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

// Where "Report it" sends the browser. A constant: the URL's host and path are
// never assembled from anything observed at runtime.
CRASH_ISSUE_BASE :: "https://github.com/WGuethlein/Newtpad/issues/new"

// The prefilled GitHub issue for `code` at `addr`, written into `out`. Returns
// the slice of `out` that holds it, or "" if it would not fit.
//
// **Nothing in this URL comes from the user's data.** Not the crashed file's
// path, not its name, not a byte of its contents, not the crash report's own
// path. A crash while editing resignation-letter.txt must not put that in a
// public issue, and the guarantee here is structural rather than a filter:
// every variable substituted below is either a number we formatted ourselves or
// `exception_name`'s return value, which comes from a compile-time set of
// A-Z_ literals. That is also why there is no percent-encoder in this file --
// there is nothing here that could need escaping, and a hand-rolled encoder
// running inside an exception filter would be new machinery guarding against a
// case that cannot arise.
//
// Allocation-free: it appends into the caller's buffer exactly the way the
// report does, so a corrupt heap does not stop the user being able to report
// the crash that corrupted it.
crash_issue_url :: proc "contextless" (code: u32, addr: uintptr, out: []u8) -> string {
	ver := string(g_crash.ver[:g_crash.ver_len])
	if ver == "" {ver = "unknown"}
	c := Crash_Buf{b = out}
	crash_buf_str(&c, CRASH_ISSUE_BASE)
	crash_buf_str(&c, "?title=Crash%3A%20")
	crash_buf_str(&c, exception_name(code))
	crash_buf_str(&c, "&body=Newtpad%20")
	crash_buf_str(&c, ver)
	crash_buf_str(&c, "%20crashed.%0A%0AException%3A%20")
	crash_buf_str(&c, exception_name(code))
	crash_buf_str(&c, "%20(0x")
	crash_buf_hex(&c, u64(code))
	crash_buf_str(&c, ")%0AAddress%3A%200x")
	crash_buf_hex(&c, u64(addr))
	crash_buf_str(&c, "%0AWindows%3A%20")
	crash_buf_dec(&c, i64(g_crash.os_major))
	crash_buf_str(&c, ".")
	crash_buf_dec(&c, i64(g_crash.os_minor))
	crash_buf_str(&c, "%20build%20")
	crash_buf_dec(&c, i64(g_crash.os_build))
	crash_buf_str(&c, "%0A%0AWhat%20I%20was%20doing%3A%20%0A%0A")
	crash_buf_str(&c, "A%20text%20report%20and%20a%20crash%20dump%20are%20in%20the%20Newtpad%20crashes%20folder%20")
	crash_buf_str(&c, "on%20my%20machine.%20Nothing%20was%20sent%20automatically.%20")
	// CRASH-05/06: the dump holds heap memory -- document text -- and is too
	// big for an issue anyway. Say so instead of asking for it.
	crash_buf_str(&c, "Attach%20the%20text%20report%20here%20if%20you%20want.%20")
	crash_buf_str(&c, "The%20dump%20can%20hold%20text%20from%20open%20files%3A%20do%20not%20post%20it%20publicly.")
	// A truncated URL is a URL that means something other than what it says.
	// Refuse instead (and leave room, as the fmt version did, for no terminator).
	if c.full || c.n >= len(out) {return ""}
	return crash_buf_string(&c)
}

// Record what a panic or an assert said, so the report's header carries it.
// Called by diag_assert_fail before it traps: a byte copy into fixed storage,
// no lock and no allocation, so an assertion inside the logger or the
// allocator still reaches the report. Parts are appended; `reset` starts over.
@(optimization_mode = "favor_size")
crash_note :: proc "contextless" (part: string, reset := false) {
	if reset {g_crash.note_len = 0}
	for i in 0 ..< len(part) {
		if g_crash.note_len >= len(g_crash.note) {return}
		g_crash.note[g_crash.note_len] = part[i]
		g_crash.note_len += 1
	}
}

@(optimization_mode = "favor_size")
crash_note_int :: proc "contextless" (v: int) {
	tmp: [24]u8
	c := Crash_Buf{b = tmp[:]}
	crash_buf_dec(&c, i64(v))
	crash_note(crash_buf_string(&c))
}

// How long the filter waits for the helper's dump and report before it ends the
// process. The work is in the journal by then; this only bounds a hang in
// dbghelp, the loader or the heap.
CRASH_HELPER_BUDGET_MS :: 20_000
// How long, after the report, the message box has to appear. A box that does
// not (MessageBoxW needs the heap too) is not waited for.
@(private = "file")
CRASH_BOX_APPEAR_MS :: 10_000

@(optimization_mode = "favor_size")
@(private = "file")
crash_filter :: proc "system" (info: ^win.EXCEPTION_POINTERS) -> win.LONG {
	// 1. One handler at a time (CRASH-08). Another thread already handling it:
	//    this one sleeps for good -- returning would end the process under the
	//    first one's save. This thread already handling it: a fault inside the
	//    filter; die, and the journal's trailer (written last) says whether the
	//    save got that far.
	//
	//    A second fault while a crash is handled must not cost the user the report
	//    and the message, because the crash may have damaged the very tabs that both
	//    read. In the save: crash_save_fault goes on without it. In the helper: it
	//    gives the message itself, without the part it was reading.
	me := u32(win.GetCurrentThreadId())
	if prev, won := intrinsics.atomic_compare_exchange_strong(&g_crash.owner, 0, me); !won {
		if prev == me {return win.EXCEPTION_EXECUTE_HANDLER}
		if me == g_crash.helper_tid && !g_crash.helper_fault {
			g_crash.helper_fault = true
			context = runtime.default_context()
			g_crash.on_work = nil
			crash_helper_tell()
			win.TerminateProcess(win.GetCurrentProcess(), g_crash.code) // what the filter does next
		}
		for {win.Sleep(win.INFINITE)}
	}
	context = runtime.default_context()

	g_crash.info = info
	g_crash.fault_tid = me
	if info != nil && info.ExceptionRecord != nil {
		g_crash.code = u32(info.ExceptionRecord.ExceptionCode)
		g_crash.addr = uintptr(info.ExceptionRecord.ExceptionAddress)
	}
	// The handler-side backtrace, here and not in the helper: only this thread's
	// stack runs through the fault.
	{
		fr: [48]win.PVOID
		n := win.RtlCaptureStackBackTrace(0, 48, &fr[0], nil)
		for i in 0 ..< int(n) {g_crash.frames[i] = uintptr(fr[i])}
		g_crash.nframes = int(n)
	}

	// 2. A worker faulted: stop the main thread before the save reads the
	//    documents it edits. Workers are not stopped: they read views.
	if me != g_crash.main_tid && g_crash.main_thread != nil {win.SuspendThread(g_crash.main_thread)}

	// 3. Save the user's work (the journal). Bounded, no lock, no heap.
	if g_crash.on_fatal != nil {
		g_crash.saving = true
		g_crash.on_fatal()
		g_crash.saving = false
	}

	crash_report_and_tell()
	// 6. Windows ends the process next (NtTerminateProcess: no lock, no DLL code).
	return win.EXCEPTION_EXECUTE_HANDLER
}

// A fault inside the save. Windows does not call the filter again for a thread that
// is already in it: the process would end there, with no report and no message. A
// vectored handler does see the fault. Registered at arm time, because that
// allocates; it answers for nothing but an error of the crashed thread while the
// filter saves.
@(private = "file")
@(optimization_mode = "favor_size")
crash_save_fault :: proc "system" (info: ^win.EXCEPTION_POINTERS) -> win.LONG {
	if !g_crash.saving || win.GetCurrentThreadId() != win.DWORD(g_crash.owner) || info == nil || info.ExceptionRecord == nil {return win.EXCEPTION_CONTINUE_SEARCH}
	if u32(info.ExceptionRecord.ExceptionCode) >> 30 != 3 {return win.EXCEPTION_CONTINUE_SEARCH}
	g_crash.saving = false
	crash_report_and_tell()
	win.TerminateProcess(win.GetCurrentProcess(), g_crash.code) // as after the filter
	return win.EXCEPTION_CONTINUE_SEARCH
}

// 4. The dump, the report and the message, on the helper, time-boxed.
@(private = "file")
@(optimization_mode = "favor_size")
crash_report_and_tell :: proc "contextless" () {
	if g_crash.helper == nil {return}
	win.SetEvent(g_crash.go)
	if win.WaitForSingleObject(g_crash.reported, CRASH_HELPER_BUDGET_MS) != win.WAIT_OBJECT_0 {
		// 5. The helper hangs (dbghelp, the loader, the heap). The user sees
		//    nothing, but the work is on disk and the next start says so.
		win.TerminateProcess(win.GetCurrentProcess(), g_crash.code)
	}
	if !crash_silent() {
		// The box: waited for as long as the user reads it, but only once it
		// is really up -- a box stuck before it appears is a hang, not a
		// question.
		waited := 0
		for {
			if win.WaitForSingleObject(g_crash.helper, 100) == win.WAIT_OBJECT_0 {break}
			waited += 100
			if crash_helper_has_window() {
				win.WaitForSingleObject(g_crash.helper, win.INFINITE)
				break
			}
			if waited >= CRASH_BOX_APPEAR_MS {
				win.TerminateProcess(win.GetCurrentProcess(), g_crash.code)
			}
		}
	}
}

// A driven process never shows the box -- and so never reaches the browser or
// Explorer behind its buttons -- whatever crash_set_silent was told: structural
// here rather than an event, because this is an exception filter and the
// process is ending. The client sees the pipe close (`crashed`).
@(private = "file")
crash_silent :: proc "contextless" () -> bool {
	when NEWTPAD_TESTS {
		if g_drive.on {return true}
	}
	return g_crash.silent
}

@(private = "file")
crash_helper_has_window :: proc "contextless" () -> bool {
	found := false
	EnumThreadWindows(win.DWORD(g_crash.helper_tid), proc "system" (hwnd: win.HWND, lp: win.LPARAM) -> win.BOOL {
		if win.IsWindowVisible(hwnd) {
			(^bool)(uintptr(lp))^ = true
			return win.FALSE
		}
		return win.TRUE
	}, win.LPARAM(uintptr(&found)))
	return found
}

// The helper thread: parked from arm time on `go`, it runs once, after a fault.
@(private = "file")
@(optimization_mode = "favor_size")
crash_helper :: proc "system" (_: rawptr) -> win.DWORD {
	win.WaitForSingleObject(g_crash.go, win.INFINITE)
	context = runtime.default_context()
	crash_helper_run()
	return 0
}

@(private = "file")
crash_helper_run :: proc() {
	code, addr, info := g_crash.code, g_crash.addr, g_crash.info
	txt, dmp, named := crash_open_pair()
	g_crash.named = named
	if named {
		// The report without symbol names first: dbghelp is the part most likely
		// to hang (it allocates and is not thread-safe), so it runs last, over a
		// report that is already on disk.
		crash_write_report(txt, code, addr, info, false)
		g_crash.dump_err = crash_write_minidump(dmp, info)
		g_crash.dump_done = true
		crash_write_report(txt, code, addr, info, true)
		win.CloseHandle(txt)
		win.CloseHandle(dmp)
	}
	crash_helper_tell()
}

// The message, after the report. Again, without the tabs, when the first try
// faulted (crash_filter).
@(private = "file")
@(optimization_mode = "favor_size")
crash_helper_tell :: proc() {
	code, addr, named := g_crash.code, g_crash.addr, g_crash.named
	when NEWTPAD_TESTS {if g_crash.box_dump {crash_box_dump(named)}}
	win.SetEvent(g_crash.reported)
	if crash_silent() {return}

	// Tell the user, and give them something to do about it. The old MB_OK
	// named a path and stopped there, which meant the report existed and
	// nothing ever reached us.
	//
	// MessageBoxW rather than TaskDialogIndirect, which would have real button
	// labels: the task dialog needs a comctl32 v6 activation context and a
	// 30-field struct, and this is an exception filter. The three buttons are
	// labeled in the body text instead.
	msg: [CRASH_BOX_MAX]u16
	crash_box_text(msg[:], named)
	switch win.MessageBoxW(nil, cast(win.wstring)&msg[0], win.L("Newtpad"), MB_YESNOCANCEL | win.MB_ICONERROR) {
	case ID_YES:
		// The URL carries the version, the OS build and the exception -- and
		// nothing else. See crash_issue_url: the report's path is deliberately
		// not among its arguments.
		ubuf: [1024]u8
		if url := crash_issue_url(code, addr, ubuf[:]); url != "" {
			shell_open_url(url)
		}
	case ID_NO:
		shell_open_folder(g_crash.dir)
	}
}

// The message box's text, NUL-terminated, into `msg`: its length. No heap, as
// everything the helper does before the box.
@(private = "file")
CRASH_BOX_MAX :: CRASH_PATH_MAX + 2048

@(private = "file")
crash_box_text :: proc(msg: []u16, named: bool) -> int {
	n := 0
	wbuf_ascii(msg[:], &n, "Newtpad hit a problem and has to close.\n\n")
	crash_box_work(msg, &n)
	wbuf_ascii(msg[:], &n, "\n\nA crash report was written to:\n")
	if named {wbuf_wide(msg[:], &n, g_crash.txt_w[:])} else {wbuf_ascii(msg[:], &n, "(the report could not be written)")}
	wbuf_ascii(msg[:], &n, "\n\n" +
		"The .txt report can be attached to an issue (your user folder is written as %USERPROFILE%). The .dmp file next to it can hold text from your open files: do not attach it to a public issue.\n\n" +
		"Yes\t- report this on GitHub (opens your browser; nothing is sent automatically)\n" +
		"No\t- open the folder containing the report\n" +
		"Cancel\t- just close")
	msg[n] = 0
	return n
}

// MessageBoxW constants; file.odin's copies are @(private="file").
@(private = "file")
MB_YESNOCANCEL :: 0x0000_0003
@(private = "file")
ID_YES :: 6
@(private = "file")
ID_NO :: 7

// The report's and the dump's files, named crash-YYYYMMDD-HHMMSS-<pid> from the
// UTC clock (CRASH-10: the tick count named nothing a person could place, and
// CREATE_ALWAYS let a second crash in the same tick overwrite the first). Both
// are opened CREATE_NEW; a name that is taken gets -2 .. -9. No allocation: the
// name is stamped into the wide directory prepared at arm time.
@(private = "file")
crash_open_pair :: proc "contextless" () -> (txt, dmp: win.HANDLE, ok: bool) {
	if g_crash.dir_w_len == 0 {return}
	st: win.SYSTEMTIME
	GetSystemTime(&st)
	stem: [64]u8
	c := Crash_Buf{b = stem[:]}
	crash_buf_str(&c, "\\crash-")
	crash_buf_dec_zero(&c, int(st.year), 4)
	crash_buf_dec_zero(&c, int(st.month), 2)
	crash_buf_dec_zero(&c, int(st.day), 2)
	crash_buf_str(&c, "-")
	crash_buf_dec_zero(&c, int(st.hour), 2)
	crash_buf_dec_zero(&c, int(st.minute), 2)
	crash_buf_dec_zero(&c, int(st.second), 2)
	crash_buf_str(&c, "-")
	crash_buf_dec(&c, i64(win.GetCurrentProcessId()))
	base_len := c.n
	for k in 1 ..= 9 {
		c.n = base_len
		if k > 1 {crash_buf_str(&c, "-");crash_buf_dec(&c, i64(k))}
		stem_s := crash_buf_string(&c)
		tw, dw: [CRASH_PATH_MAX + 64]u16
		tn, dn := 0, 0
		wbuf_wide(tw[:], &tn, g_crash.dir_w[:g_crash.dir_w_len])
		wbuf_ascii(tw[:], &tn, stem_s)
		wbuf_ascii(tw[:], &tn, ".txt")
		tw[tn] = 0
		wbuf_wide(dw[:], &dn, g_crash.dir_w[:g_crash.dir_w_len])
		wbuf_ascii(dw[:], &dn, stem_s)
		wbuf_ascii(dw[:], &dn, ".dmp")
		dw[dn] = 0
		t := win.CreateFileW(cast(win.wstring)&tw[0], win.GENERIC_WRITE, 0, nil, win.CREATE_NEW, win.FILE_ATTRIBUTE_NORMAL, nil)
		if t == win.INVALID_HANDLE_VALUE {
			if win.GetLastError() == win.ERROR_FILE_EXISTS {continue}
			return
		}
		d := win.CreateFileW(cast(win.wstring)&dw[0], win.GENERIC_WRITE, 0, nil, win.CREATE_NEW, win.FILE_ATTRIBUTE_NORMAL, nil)
		if d == win.INVALID_HANDLE_VALUE {
			e := win.GetLastError()
			win.CloseHandle(t)
			win.DeleteFileW(cast(win.wstring)&tw[0])
			if e == win.ERROR_FILE_EXISTS {continue}
			return
		}
		// The message names the report as the user wrote the folder.
		sn := 0
		wbuf_wide(g_crash.txt_w[:], &sn, g_crash.dir_show[:g_crash.dir_show_len])
		wbuf_ascii(g_crash.txt_w[:], &sn, stem_s)
		wbuf_ascii(g_crash.txt_w[:], &sn, ".txt")
		g_crash.txt_w[sn] = 0
		return t, d, true
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
crash_buf_dec_zero :: proc "contextless" (c: ^Crash_Buf, v, width: int) {
	tmp: [24]u8
	t := Crash_Buf{b = tmp[:]}
	crash_buf_dec(&t, i64(v))
	for _ in t.n ..< width {crash_buf_byte(c, '0')}
	crash_buf_str(c, crash_buf_string(&t))
}

// The dump is taken of a SNAPSHOT of this process, never of the process itself.
// MiniDumpWriteDump on a live process suspends every other thread, and then loads
// a DLL. When a suspended thread held the heap, that load waited for good, and the
// filter thread with the time limit was suspended too: the crashed process never
// ended (5 of 8 runs with a held heap). A snapshot has no thread to suspend, so
// the filter's limit always works. If there is no snapshot there is no dump, and
// the report says why: the old way is not a fallback.
//
// Returns 0, or the error.
@(private = "file")
crash_write_minidump :: proc "contextless" (h: win.HANDLE, info: ^win.EXCEPTION_POINTERS) -> u32 {
	// A copy-on-write clone of the memory, and the threads with their registers.
	// No handles: naming one can hang. USE_VM_ALLOCATIONS keeps the capture off the
	// heap; RELEASE_SECTION lets the clone go of the exe file.
	PSS_FLAGS :: 0x1 | 0x80 | 0x100 | 0x200 | 0x2000_0000 | 0x8000_0000 // VA_CLONE | THREADS | THREAD_CONTEXT | .._EXTENDED | USE_VM_ALLOCATIONS | RELEASE_SECTION
	CONTEXT_ALL :: 0x0010_001F // AMD64
	self := win.GetCurrentProcess()
	snap: win.HANDLE
	if e := PssCaptureSnapshot(self, PSS_FLAGS, CONTEXT_ALL, &snap); e != 0 {return u32(e)}
	defer PssFreeSnapshot(self, snap)

	mei := win.MINIDUMP_EXCEPTION_INFORMATION {
		// The FAULTING thread: this runs on the helper, and the dump must say
		// whose stack the exception record belongs to.
		ThreadId          = win.DWORD(g_crash.fault_tid),
		ExceptionPointers = info,
		ClientPointers    = win.FALSE,
	}
	// Threads + stacks + referenced memory + data segments: enough to inspect the
	// fault and nearby state, without a full-memory dump's size.
	dump_type := transmute(win.MINIDUMP_TYPE)(u32(0x1) | u32(0x40) | u32(0x1000)) // DataSegs | IndirectlyReferencedMemory | WithThreadInfo
	mei_ptr := &mei if info != nil else nil
	cb := win.MINIDUMP_CALLBACK_INFORMATION{CallbackRoutine = crash_dump_callback}
	if !win.MiniDumpWriteDump(snap, win.GetCurrentProcessId(), h, dump_type, mei_ptr, nil, &cb) {
		return max(u32(win.GetLastError()), 1)
	}
	return 0
}

// Tells MiniDumpWriteDump that the handle is a snapshot (S_FALSE), and lets it
// do the usual thing for the rest.
@(private = "file")
crash_dump_callback :: proc "system" (_: win.PVOID, input: ^win.MINIDUMP_CALLBACK_INPUT, output: ^win.MINIDUMP_CALLBACK_OUTPUT) -> win.BOOL {
	// The C struct is packed to 4 bytes: ProcessId, ProcessHandle, CallbackType at
	// 12. Odin's binding is not packed, and puts it at 16.
	kind := (^win.MINIDUMP_CALLBACK_TYPE)(uintptr(input) + 12)^
	if kind == .IsProcessSnapshotCallback {output.Status = 1}
	return win.TRUE
}

// The .txt report, written over `h` from its start. `symbols` adds dbghelp's
// names to the addresses (see crash_helper_run for why that is a second pass).
@(private = "file")
@(optimization_mode = "favor_size")
crash_write_report :: proc(h: win.HANDLE, code: u32, addr: uintptr, info: ^win.EXCEPTION_POINTERS, symbols: bool) {
	// Fixed backing store: no heap allocation, so a corrupt heap can't stop the
	// report. Big enough for the header + the whole log ring at LOG_LINE_MAX.
	backing: [64 * 1024]u8
	b := Crash_Buf{b = backing[:]}

	crash_buf_str(&b, "Newtpad crash report\n")
	crash_buf_str(&b, "version:   ");crash_buf_str(&b, g_crash.version);crash_buf_str(&b, "\n")
	// CRASH-02: what a release report needs to be resolved against its PDB --
	// the image base (ASLR), its size, and the PE timestamp that names the build.
	crash_buf_str(&b, "module:    base 0x");crash_buf_hex(&b, u64(g_crash.mod_base))
	crash_buf_str(&b, " size 0x");crash_buf_hex(&b, u64(g_crash.mod_size))
	crash_buf_str(&b, " timestamp 0x");crash_buf_hex(&b, u64(g_crash.mod_stamp), 8)
	crash_buf_str(&b, "\n")
	crash_buf_str(&b, "exception: ");crash_buf_str(&b, exception_name(code))
	crash_buf_str(&b, " (0x");crash_buf_hex(&b, u64(code));crash_buf_str(&b, ")\n")
	if g_crash.note_len > 0 {
		red: [512 + 64]u8
		crash_buf_str(&b, "assertion: ");crash_buf_str(&b, crash_redact(string(g_crash.note[:g_crash.note_len]), red[:]));crash_buf_str(&b, "\n")
	}
	crash_buf_str(&b, "thread:    ");crash_buf_dec(&b, i64(g_crash.fault_tid))
	crash_buf_str(&b, " (main " if g_crash.fault_tid == g_crash.main_tid else " (worker; main ")
	crash_buf_dec(&b, i64(g_crash.main_tid));crash_buf_str(&b, ")\n")
	crash_buf_str(&b, "address:   0x");crash_buf_hex(&b, u64(addr))
	if rva, in_exe := crash_rva(addr); in_exe {crash_buf_str(&b, "  rva 0x");crash_buf_hex(&b, u64(rva))}
	nb: [512]u8
	if symbols {
		if name, off, ok := symbolize(addr, nb[:]); ok {
			crash_buf_str(&b, "  ");crash_buf_str(&b, name);crash_buf_str(&b, " +0x");crash_buf_hex(&b, off)
		}
	}
	crash_buf_str(&b, "\n")
	// The first pass says "not finished", which stays true if the helper hangs.
	crash_buf_str(&b, "dump:      ")
	if !g_crash.dump_done {
		crash_buf_str(&b, "not finished\n")
	} else if g_crash.dump_err != 0 {
		crash_buf_str(&b, "failed (error 0x");crash_buf_hex(&b, u64(g_crash.dump_err));crash_buf_str(&b, ")\n")
	} else {
		crash_buf_str(&b, "written\n")
	}

	// CRASH-03: for an access violation (or an in-page error), the operation and
	// the DATA address -- poison, a small integer and a stale heap pointer each
	// say something different -- then the faulting thread's registers.
	if info != nil && info.ExceptionRecord != nil {
		er := info.ExceptionRecord
		if (code == 0xC0000005 || code == 0xC0000006) && er.NumberParameters >= 2 {
			op := "read"
			switch uintptr(er.ExceptionInformation[0]) {
			case 1:
				op = "write"
			case 8:
				op = "execute"
			}
			crash_buf_str(&b, "access:    ");crash_buf_str(&b, op);crash_buf_str(&b, " at 0x")
			crash_buf_hex(&b, u64(uintptr(er.ExceptionInformation[1])));crash_buf_str(&b, "\n")
		} else if er.NumberParameters > 0 {
			crash_buf_str(&b, "params:   ")
			for i in 0 ..< min(int(er.NumberParameters), len(er.ExceptionInformation)) {
				crash_buf_str(&b, " 0x");crash_buf_hex(&b, u64(uintptr(er.ExceptionInformation[i])))
			}
			crash_buf_str(&b, "\n")
		}
	}
	if info != nil && info.ContextRecord != nil {
		c := info.ContextRecord
		reg :: proc(b: ^Crash_Buf, name: string, v: u64) {
			crash_buf_str(b, name);crash_buf_str(b, " 0x");crash_buf_hex(b, v, 16)
		}
		crash_buf_str(&b, "\nregisters:\n")
		crash_buf_str(&b, "  ");reg(&b, "rax", c.Rax);reg(&b, "  rbx", c.Rbx);reg(&b, "  rcx", c.Rcx);reg(&b, "  rdx", c.Rdx);crash_buf_str(&b, "\n")
		crash_buf_str(&b, "  ");reg(&b, "rsi", c.Rsi);reg(&b, "  rdi", c.Rdi);reg(&b, "  rbp", c.Rbp);reg(&b, "  rsp", c.Rsp);crash_buf_str(&b, "\n")
		crash_buf_str(&b, "  ");reg(&b, "r8 ", c.R8);reg(&b, "  r9 ", c.R9);reg(&b, "  r10", c.R10);reg(&b, "  r11", c.R11);crash_buf_str(&b, "\n")
		crash_buf_str(&b, "  ");reg(&b, "r12", c.R12);reg(&b, "  r13", c.R13);reg(&b, "  r14", c.R14);reg(&b, "  r15", c.R15);crash_buf_str(&b, "\n")
		crash_buf_str(&b, "  ");reg(&b, "rip", c.Rip)
		crash_buf_str(&b, "  eflags 0x");crash_buf_hex(&b, u64(c.EFlags), 8)
		if rva, in_exe := crash_rva(uintptr(c.Rip)); in_exe {crash_buf_str(&b, "  rip rva 0x");crash_buf_hex(&b, u64(rva))}
		crash_buf_str(&b, "\n")
	}

	// Handler-side backtrace, captured on the faulting thread. The fault stack
	// proper is in the .dmp; this at least names nearby frames when symbols are
	// present.
	crash_buf_str(&b, "\nbacktrace (handler; see .dmp for the fault stack):\n")
	fnb: [512]u8
	for i in 0 ..< g_crash.nframes {
		a := g_crash.frames[i]
		crash_buf_str(&b, "  0x");crash_buf_hex(&b, u64(a))
		if rva, in_exe := crash_rva(a); in_exe {crash_buf_str(&b, "  newtpad+0x");crash_buf_hex(&b, u64(rva))}
		if symbols {
			if name, off, ok := symbolize(a, fnb[:]); ok {
				crash_buf_str(&b, "  ");crash_buf_str(&b, name);crash_buf_str(&b, " +0x");crash_buf_hex(&b, off)
			}
		}
		crash_buf_str(&b, "\n")
	}

	// The breadcrumb trail: the NEWEST lines, not the oldest: the ring holds
	// LOG_RING entries and 64 KB does not, and the old oldest-first fill stopped
	// when the buffer did -- so a busy session's report kept the start-up lines
	// and dropped the ones just before the fault (CRASH-04). Read without
	// waiting on the ring's lock: the faulting thread may hold it.
	REPORT_LINES :: 160
	retained, total := base.log_counts_try()
	ex := Report_Emit{b = &b, skip = max(retained - REPORT_LINES, 0)}
	crash_buf_str(&b, "\nlog (last ");crash_buf_dec(&b, i64(retained - ex.skip))
	crash_buf_str(&b, " of ");crash_buf_dec(&b, i64(retained))
	crash_buf_str(&b, " retained, ");crash_buf_dec(&b, i64(total));crash_buf_str(&b, " total):\n")
	if !base.log_each_try(report_emit_line, &ex) {crash_buf_str(&b, "  (the log was locked at the crash; read without the lock)\n")}

	// One write, from the start of the file.
	s := crash_buf_string(&b)
	zero: win.LARGE_INTEGER
	win.SetFilePointerEx(h, zero, nil, win.FILE_BEGIN)
	written: win.DWORD
	win.WriteFile(h, raw_data(s), u32(len(s)), &written, nil)
	win.SetEndOfFile(h)
}

@(private = "file")
Report_Emit :: struct {
	b:    ^Crash_Buf,
	skip: int,
}

@(private = "file")
report_emit_line :: proc(user: rawptr, e: ^base.Log_Entry) {
	ex := (^Report_Emit)(user)
	if ex.skip > 0 {ex.skip -= 1;return}
	b := ex.b
	// Once the fixed backing is nearly full, stop appending. Leave room for the
	// closing.
	if b.n >= len(b.b) - 300 {return}
	red: [base.LOG_LINE_MAX * 2]u8
	crash_buf_str(b, "  [");crash_buf_f1(b, e.t_ms, 9);crash_buf_str(b, "ms] ")
	crash_buf_str(b, base.log_level_name(e.level));crash_buf_str(b, " ")
	crash_buf_str(b, crash_redact(string(e.text[:e.len]), red[:]));crash_buf_str(b, "\n")
}

// --- symbolization (best-effort; needs a PDB alongside the exe) -------------

@(private = "file")
g_sym_ready: bool

@(private = "file")
sym_init :: proc() {
	if g_sym_ready {return}
	dir: [CRASH_PATH_MAX]u16
	if crash_sym_dir(dir[:]) == 0 {return} // a report without names
	win.SymSetOptions(win.SYMOPT_LOAD_LINES | 0x2) // LOAD_LINES | UNDNAME
	if SymInitializeW(win.GetCurrentProcess(), cast(win.wstring)&dir[0], win.TRUE) == win.TRUE {
		g_sym_ready = true
	}
}

// Where dbghelp looks for symbols: this exe's own folder, where the build puts
// the PDB, and nowhere else. With no path given it looks in the current folder,
// which is whatever folder Newtpad was started from, and at the symbol servers
// the environment names. Writes the folder and its terminator into `out` and
// returns the length; 0 when it does not fit, or holds the `;` that would split
// it into two. No allocation: a crashed process calls this.
crash_sym_dir :: proc "contextless" (out: []u16) -> int {
	n := int(win.GetModuleFileNameW(nil, raw_data(out), u32(len(out))))
	if n <= 0 || n >= len(out) {return 0}
	for n > 0 && out[n - 1] != '\\' {n -= 1}
	if n == 0 {return 0}
	out[n] = 0
	for c in out[:n] {if c == ';' {return 0}}
	return n
}

// Resolve an address to `name +offset`, writing the name into `out` (which must
// outlive the returned string -- callers pass a stack buffer used immediately).
@(private = "file")
@(optimization_mode = "favor_size")
symbolize :: proc(addr: uintptr, out: []u8) -> (name: string, offset: u64, ok: bool) {
	if addr == 0 {return}
	sym_init()
	if !g_sym_ready {return}
	MAXN :: 256
	// SYMBOL_INFOW has a flexible Name tail; over-allocate on the stack.
	buf: [size_of(win.SYMBOL_INFOW) + MAXN * size_of(u16)]u8
	si := (^win.SYMBOL_INFOW)(raw_data(buf[:]))
	si.SizeOfStruct = size_of(win.SYMBOL_INFOW)
	si.MaxNameLen = MAXN
	disp: win.DWORD64
	if win.SymFromAddrW(win.GetCurrentProcess(), win.DWORD64(addr), &disp, si) != win.TRUE {return}
	nm := win.wstring_to_utf8(out, cast(win.wstring)&si.Name[0], int(si.NameLen))
	return nm, u64(disp), true
}

// The name of an exception code, from a fixed set of A-Z_ literals (the issue
// URL depends on that). CRASH-10 added the bounds and float codes and the
// delay-load failure.
@(optimization_mode = "favor_size")
exception_name :: #force_no_inline proc "contextless" (code: u32) -> string {
	switch code {
	case 0xC0000005:
		return "ACCESS_VIOLATION"
	case 0xC0000006:
		return "IN_PAGE_ERROR"
	case 0xC000001D:
		return "ILLEGAL_INSTRUCTION"
	case 0xC000008C:
		return "ARRAY_BOUNDS_EXCEEDED"
	case 0xC000008E:
		return "FLT_DIVIDE_BY_ZERO"
	case 0xC0000090:
		return "FLT_INVALID_OPERATION"
	case 0xC0000094:
		return "INT_DIVIDE_BY_ZERO"
	case 0xC0000095:
		return "INT_OVERFLOW"
	case 0xC00000FD:
		return "STACK_OVERFLOW"
	case 0xC0000025:
		return "NONCONTINUABLE_EXCEPTION"
	case 0x80000003:
		return "BREAKPOINT"
	case 0xC0000374:
		return "HEAP_CORRUPTION"
	case 0xC0000409:
		return "STACK_BUFFER_OVERRUN"
	case 0xC06D007E:
		return "DELAYLOAD_MODULE_NOT_FOUND"
	}
	return "EXCEPTION"
}

// Copy `n` bytes from `from`, which may be any number at all: false when it is not
// readable memory, where a plain read would fault. For what a crash may have
// damaged. No heap, no lock.
mem_peek :: proc "contextless" (from: rawptr, to: rawptr, n: int) -> bool {
	got: win.SIZE_T
	if n < 0 {return false}
	if n == 0 {return true}
	return win.ReadProcessMemory(win.GetCurrentProcess(), from, to, win.SIZE_T(n), &got) != win.FALSE && int(got) == n
}

// This process owns a torn-off window's store: Crash_Work.later in every message.
crash_window_store :: proc "contextless" (on: bool) {g_crash.window_store = on}

// Ask what the save kept, and put the words into the box's text.
@(private = "file")
crash_box_work :: proc(msg: []u16, n: ^int) {
	w: Crash_Work
	if g_crash.on_work != nil {g_crash.on_work(&w)}
	w.later = g_crash.window_store
	buf: [CRASH_WORK_MAX]u8
	wbuf_utf8(msg, n, crash_work_text(&w, buf[:]))
}

// THE WORDS about the user's work, for the crash box and for the message of a
// graphics device that is lost for good (diag.odin device_lost_text). They must be
// true in every state, because a person acts on them: "all saved" is why someone
// does not look for the one copy of a change that was not. Into `out`, UTF-8; no
// heap and no lock, as the crash box needs it. CRASH_WORK_MAX bytes always do.
CRASH_WORK_MAX :: 1024

@(optimization_mode = "favor_size")
crash_work_text :: proc "contextless" (w: ^Crash_Work, out: []u8) -> string {
	c := Crash_Buf{b = out}
	// A torn-off window has a store of its own, and a start reads such stores only
	// when no other Newtpad runs. "The next time you start" would be false there: a
	// second start only brings the window that is open to the front.
	back := " when you close every Newtpad window and start Newtpad again." if w.later else " the next time you start Newtpad."
	switch w.state {
	case .Unknown:
		crash_buf_str(&c, "Newtpad could not check which of your unsaved changes were saved. What was saved comes back")
		crash_buf_str(&c, back)
		return crash_buf_string(&c)
	case .Starting:
		crash_buf_str(&c, "Newtpad was still starting, so there were no changes to save.")
		return crash_buf_string(&c)
	case .Written:
		crash_buf_str(&c, "Your open tabs and your unsaved changes were saved" if w.tabs_back else "Your unsaved changes were saved")
		if w.n_lost == 0 {
			crash_buf_str(&c, ". They come back")
			crash_buf_str(&c, back)
			return crash_buf_string(&c)
		}
		crash_buf_str(&c, ", except the changes in:")
	case .Not_Written:
		if w.n_lost == 0 {
			crash_buf_str(&c, "No tab had unsaved changes.")
			return crash_buf_string(&c)
		}
		crash_buf_str(&c, "Newtpad could not save the changes in:")
	}
	for i in 0 ..< min(w.n_lost, CRASH_LOST_SHOWN) {
		l := &w.lost[i]
		crash_buf_str(&c, "\n    ")
		crash_buf_str(&c, string(l.name[:l.n]) if l.n > 0 else "an untitled tab")
		switch l.why {
		case .Unsaved:
		case .Too_Large:
			crash_buf_str(&c, " (too large to save this way)")
		case .Old_Backup:
			crash_buf_str(&c, " (its last automatic backup is kept)")
		}
	}
	if more := w.n_lost - CRASH_LOST_SHOWN; more > 0 {
		crash_buf_str(&c, "\n    and ")
		crash_buf_dec(&c, i64(more))
		crash_buf_str(&c, " more tab" if more == 1 else " more tabs")
	}
	if w.state == .Written {
		crash_buf_str(&c, "\nThe rest comes back")
		crash_buf_str(&c, back)
	} else if w.n_backup > 0 {
		crash_buf_str(&c, "\nThe automatic backup comes back" if w.n_backup == 1 else "\nThe automatic backups come back")
		crash_buf_str(&c, back)
	}
	return crash_buf_string(&c)
}

when NEWTPAD_TESTS {
	// crashboxtest: the box itself never shows in a test, so its text goes to a file
	// (UTF-16) the parent reads.
	crash_box_dump_for_test :: proc(on: bool) {g_crash.box_dump = on}
	// crashboxtest: the hook that reads the tabs goes wrong itself.
	crash_on_work_for_test :: proc(on_work: proc(w: ^Crash_Work)) {g_crash.on_work = on_work}

	@(private = "file")
	crash_box_dump :: proc(named: bool) {
		msg: [CRASH_BOX_MAX]u16
		n := crash_box_text(msg[:], named)
		p: [CRASH_PATH_MAX + 64]u16
		pn := 0
		wbuf_wide(p[:], &pn, g_crash.dir_w[:g_crash.dir_w_len])
		wbuf_ascii(p[:], &pn, "\\box.txt")
		p[pn] = 0
		h := win.CreateFileW(cast(win.wstring)&p[0], win.GENERIC_WRITE, 0, nil, win.CREATE_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return}
		wrote: win.DWORD
		win.WriteFile(h, &msg[0], u32(n * 2), &wrote, nil)
		if g_crash.helper_fault {win.WriteFile(h, &([1]u16{0xFFFF}), 2, &wrote, nil)} // made in a second try
		win.CloseHandle(h)
	}

	// crashsavetest: two report pairs opened at once must get two names, and
	// neither may overwrite the other (CRASH-10). Returns each pair's report
	// path as the message would show it; the handles are closed.
	crash_open_pair_for_test :: proc(allocator := context.temp_allocator) -> (txt_name: string, ok: bool) {
		t, d, named := crash_open_pair()
		if !named {return "", false}
		win.CloseHandle(t)
		win.CloseHandle(d)
		n := 0
		for g_crash.txt_w[n] != 0 {n += 1}
		s, err := win.wstring_to_utf8(cast(win.wstring)&g_crash.txt_w[0], n, allocator)
		return s, err == nil
	}
	// The crash note as the report will print it.
	crash_note_for_test :: proc() -> string {return string(g_crash.note[:g_crash.note_len])}

	// Wait for a child started by process_start_for_test: its exit code and
	// whether it exited inside `ms`. A child that did not is ended (it is the
	// test's own). Closes the handle either way.
	process_wait_code_for_test :: proc(h: rawptr, ms: u32) -> (code: u32, exited: bool) {
		if h == nil {return}
		defer win.CloseHandle(win.HANDLE(h))
		if win.WaitForSingleObject(win.HANDLE(h), ms) != win.WAIT_OBJECT_0 {
			win.TerminateProcess(win.HANDLE(h), PROCESS_KILLED_CODE)
			win.WaitForSingleObject(win.HANDLE(h), 5000)
			return PROCESS_KILLED_CODE, false
		}
		c: win.DWORD
		win.GetExitCodeProcess(win.HANDLE(h), &c)
		return u32(c), true
	}
	// Whether the child is still running (no wait).
	process_running_for_test :: proc(h: rawptr) -> bool {
		return h != nil && win.WaitForSingleObject(win.HANDLE(h), 0) == win.WAIT_TIMEOUT
	}

	// `crashtest heaplock`: hold the process heap's lock, the way a thread inside
	// HeapAlloc does, so the crash filter's save can be shown not to need it.
	heap_lock_for_test :: proc() -> bool {return bool(HeapLock(win.GetProcessHeap()))}
	heap_unlock_for_test :: proc() {HeapUnlock(win.GetProcessHeap())}

	// `crashtest`: no Windows error box for a crash child, whatever happens to
	// the filter (SEM_FAILCRITICALERRORS | SEM_NOGPFAULTERRORBOX).
	crash_no_error_box_for_test :: proc() {SetErrorMode(0x0001 | 0x0002)}
}

@(default_calling_convention = "system")
foreign kernel32 {
	HeapLock :: proc(heap: win.HANDLE) -> win.BOOL ---
	HeapUnlock :: proc(heap: win.HANDLE) -> win.BOOL ---
	SetErrorMode :: proc(mode: win.UINT) -> win.UINT ---
}
