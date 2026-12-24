// Layer: platform — the `\\?\` ("extended-length") path form, and the wide
// conversion every file-I/O call goes through.
//
// Why this file exists: a normalized Win32 path is capped at MAX_PATH, 260
// *including* the terminating NUL, so 259 usable characters. Past that,
// CreateFileW / GetFileAttributesExW / MoveFileExW simply fail — a file inside a
// deep node_modules, a synced OneDrive tree or nested build output cannot be
// opened at all. The `\\?\` prefix lifts the cap to ~32767 wide characters and is
// the only mechanism available to us: the alternative opt-in (HKLM
// LongPathsEnabled *plus* a `longPathAware` manifest entry) is per-machine and
// the project rules forbids depending on the registry for it.
//
// **The prefix is not free, and a blanket prefix is worse than the bug.** `\\?\`
// tells the object manager to skip path normalization entirely, so:
//
//   - It is absolute-only. `\\?\sub\f.txt` is not a path at all.
//   - `/` is no longer a separator, `.` and `..` are no longer resolved — they
//     become literal directory names that do not exist.
//   - A UNC path takes a different shape: `\\server\share\x` must be written
//     `\\?\UNC\server\share\x`, not `\\?\\\server\share\x`.
//
// So canonicalization happens **before** the prefix goes on, never after, and the
// prefix goes on only where it is needed. Everything else is returned untouched,
// which also keeps ordinary paths ordinary in a debugger and in an error message.
//
// Known divergence, deliberate: Win32's normalizer strips trailing dots and
// spaces from each component, and `\\?\` does not. A 248+-character path whose
// last component ends in `.` or ` ` therefore resolves differently through this
// helper than a short one would. Replicating the stripping was considered and
// rejected — it is an extra transformation on every long path to serve a case
// that is already unreachable through Explorer, and getting `...` right is its
// own trap. If it ever bites, this comment is the place it was weighed.
package platform

import fmt "src:say"
import "core:strings"
import win "core:sys/windows"

// Prefix at this length or above. 248 is `MAX_PATH - 12`, and it is the number
// core:os uses (`_fix_long_path_internal`, core/os/path_windows.odin) — for a
// reason worth stating, because it is not the 259-character file limit and it is
// not a safety margin against one.
//
// **Directories cap lower than files.** Win32 reserves twelve characters inside a
// directory for an 8.3 name it may have to generate there, so a *plain*
// `CreateDirectoryW` refuses at 248 while a plain `CreateFileW` is content to 259.
// Measured on this machine, one component under a short parent:
//
//   plain CreateDirectoryW  247 ok, 248 fails ERROR_FILENAME_EXCED_RANGE (206)
//   plain CreateFileW       259 ok, 260 fails ERROR_PATH_NOT_FOUND (3)
//   the `\\?\` form         succeeds at every length, both calls
//
// `dir_create` is therefore what pins the threshold here. **Raising it breaks
// directory creation for the eleven lengths 248-258 and nothing else complains**
// — files keep working, so the damage stays invisible until a mkdir at exactly
// the wrong depth fails. The `#assert` below and `longpathtest`'s "dir_create at
// exactly 248 chars" row are what turn that into a build error and a red test.
//
// The threshold applies to *each string handed to a syscall*, not to a logical
// file: `atomic_write_begin` appends ".newtpad~" and calls `wide_path` on the temp
// string, which is thresholded on its own length. Those nine characters play no
// part in choosing 248, and no slack here is reserved for them.
LONG_PATH_THRESHOLD :: 248

// The plain-form cap Win32 puts on a directory path, measured above. The
// threshold may sit at or below it and nowhere else, so the compiler says so
// rather than leaving the next reader to rediscover the 206 the hard way.
@(private = "file")
DIR_PATH_MAX_PLAIN :: 248
#assert(LONG_PATH_THRESHOLD <= DIR_PATH_MAX_PLAIN)

@(private = "file")
is_sep :: proc(c: u8) -> bool {
	return c == '\\' || c == '/'
}

@(private = "file")
Path_Kind :: enum {
	Relative, // "sub\f.txt", "C:f.txt" (drive-relative), "\f.txt" (rooted, no volume)
	Drive, // "C:\..."
	UNC, // "\\server\share\..."
}

@(private = "file")
path_kind :: proc(path: string) -> Path_Kind {
	if len(path) >= 3 && path[1] == ':' && is_sep(path[2]) {
		c := path[0]
		if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') {
			return .Drive
		}
	}
	if len(path) >= 2 && is_sep(path[0]) && is_sep(path[1]) {
		return .UNC
	}
	return .Relative
}

// Already an extended-length or device path (`\\?\...`, `\\.\...`)? Those are
// returned untouched: they are already normalization-free, and prefixing one
// again yields `\\?\\\?\C:\...`, which names nothing. Both separator spellings
// are recognized — we never produce `//?/`, but passing an unfamiliar string
// through unchanged is the only safe answer for one.
@(private = "file")
path_is_extended :: proc(path: string) -> bool {
	return len(path) >= 4 && is_sep(path[0]) && is_sep(path[1]) && (path[2] == '?' || path[2] == '.') && is_sep(path[3])
}

// The form of `path` to hand to a file-I/O API: `\\?\`-prefixed and canonicalized
// when the path is absolute and long enough to need it, byte-identical to the
// input otherwise.
//
// Pure: no Win32, no filesystem, so every row of its rule table is a plain string
// assertion (see `longpathtest`).
//
// Limitation worth knowing: a *relative* path is returned unchanged, because
// `\\?\` cannot be applied to one. Resolving it would need GetFullPathNameW,
// which would make this impure and put a syscall on every stat in the watch
// poll. A relative path that resolves past MAX_PATH therefore still fails —
// Newtpad's own paths are absolute everywhere except a command-line argument.
long_path_form :: proc(path: string, allocator := context.temp_allocator) -> string {
	if path_is_extended(path) {return path}

	kind := path_kind(path)
	if kind == .Relative {return path}
	// Decide on the input length, not the canonical length: canonicalization can
	// only shorten a path, so this can prefix one that did not strictly need it
	// and can never miss one that did.
	if len(path) < LONG_PATH_THRESHOLD {return path}

	// Split into components first. `..` is resolved here, while `\` is still just
	// a separator; once the prefix is on it is far too late.
	comps := make([dynamic]string, 0, 32, context.temp_allocator)
	defer delete(comps)

	start := 2 // both kinds consume two leading bytes: "C:" or "\\"
	// A UNC's server and share are part of the root, not components `..` may pop.
	floor := 2 if kind == .UNC else 0

	i := start
	for i < len(path) {
		for i < len(path) && is_sep(path[i]) {i += 1}
		j := i
		for j < len(path) && !is_sep(path[j]) {j += 1}
		if j > i {
			switch c := path[i:j]; c {
			case ".": // no-op
			case "..":
				// Never climbs out of the volume root; Win32's own normalizer
				// treats `C:\..\x` as `C:\x` rather than as an error.
				if len(comps) > floor {pop(&comps)}
			case:
				append(&comps, c)
			}
		}
		i = j
	}

	// Degenerate shapes we refuse to rewrite rather than guess at: a bare root, or
	// a UNC missing its share. Neither can occur at 248+ characters, but a helper
	// that silently emits `\\?\C:` would be a very quiet bug if one ever did.
	if len(comps) < floor + 1 {return path}

	b := strings.builder_make(allocator)
	switch kind {
	case .Drive:
		strings.write_string(&b, `\\?\`)
		strings.write_byte(&b, path[0])
		strings.write_byte(&b, ':')
	case .UNC:
		strings.write_string(&b, `\\?\UNC`)
	case .Relative:
		unreachable()
	}
	for c in comps {
		strings.write_byte(&b, '\\')
		strings.write_string(&b, c)
	}
	return strings.to_string(b)
}

// UTF-8 path -> null-terminated wide path, through long_path_form. This is the
// only conversion a file-I/O call should use; the shell, dialog and
// inter-process call sites keep win.utf8_to_wstring deliberately (see the
// comments on each in file.odin).
wide_path :: proc(path: string, allocator := context.temp_allocator) -> win.wstring {
	// The intermediate UTF-8 form is always temp-allocated even when the caller
	// wants the wide string somewhere else: it dies at the end of this expression,
	// and putting it in a caller-supplied heap allocator would leak it.
	return win.utf8_to_wstring(long_path_form(path, context.temp_allocator), allocator)
}

// The ordinary spelling of `path` with the two disguises a path can wear removed,
// for a caller that KEYS on paths (the per-file type store): the same file must
// produce the same string however it was named.
//
//   - The `\\?\` prefix comes off (`\\?\UNC\h\s` becomes `\\h\s`). The prefix is
//     an instruction to the object manager, not part of the name.
//   - Short (8.3) components are expanded through GetLongPathNameW, so
//     `C:\PROGRA~1\x.txt` and `C:\Program Files\x.txt` agree. GetLongPathNameW
//     fails outright when the file does not exist, so on failure the parent is
//     expanded and the missing tail re-attached: a path to a file not yet created
//     still has its directories spelled out.
//
// Case is left as given -- folding it is the caller's comparison, not identity.
// Temp-allocated. Falls back to the stripped input when nothing resolves.
@(optimization_mode = "favor_size")
path_identity :: proc(path: string) -> string {
	p := path
	if len(p) >= 8 && path_is_extended(p) && strings.equal_fold(p[4:8], `UNC\`) {
		p = strings.concatenate({`\\`, p[8:]}, context.temp_allocator)
	} else if path_is_extended(p) {
		p = p[4:]
	}
	if p == "" {return p}
	tail := ""
	cur := p
	for _ in 0 ..< 64 {
		if long, ok := path_long_name(cur); ok {
			return long if tail == "" else strings.concatenate({long, tail}, context.temp_allocator)
		}
		cut := strings.last_index_any(cur, `\/`)
		if cut <= 0 {break}
		tail = strings.concatenate({cur[cut:], tail}, context.temp_allocator)
		cur = cur[:cut]
		if len(cur) <= 2 {break} // `C:` or `\\`: nothing left to expand
	}
	return p
}

@(private = "file")
path_long_name :: proc(path: string) -> (string, bool) {
	wp := wide_path(path)
	n := win.GetLongPathNameW(wp, nil, 0)
	if n == 0 {return "", false}
	buf := make([]u16, n + 1, context.temp_allocator)
	if len(buf) == 0 {return "", false} // no memory
	got := win.GetLongPathNameW(wp, win.LPCWSTR(raw_data(buf)), n + 1)
	if got == 0 || got > n {return "", false}
	s, err := win.wstring_to_utf8(win.wstring(raw_data(buf)), int(got), context.temp_allocator)
	if err != nil {return "", false}
	// wide_path may have added `\\?\` for a long path; GetLongPathNameW echoes it.
	if path_is_extended(s) {
		if len(s) >= 8 && strings.equal_fold(s[4:8], `UNC\`) {return strings.concatenate({`\\`, s[8:]}, context.temp_allocator), true}
		return s[4:], true
	}
	return s, true
}

when NEWTPAD_TESTS {
	// The 8.3 spelling of an existing path, for typememtest to prove path_identity
	// expands it. Returns the input when the volume makes no short names (8.3
	// generation can be off per volume), which the test reports as a skip.
	path_short_form_for_test :: proc(path: string) -> string {
		wp := win.utf8_to_wstring(path)
		buf: [1024]u16
		n := win.GetShortPathNameW(wp, win.LPCWSTR(&buf[0]), u32(len(buf)))
		if n == 0 || int(n) >= len(buf) {return path}
		s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n), context.temp_allocator)
		return path if err != nil else s
	}
}

// --- directory primitives, long-path aware ---------------------------------
//
// core:os goes through its own _fix_long_path, which returns the path unchanged
// whenever HKLM LongPathsEnabled is set — the registry opt-in the project rules says not
// to depend on, and which does nothing without a `longPathAware` manifest entry
// we do not ship. So directory work that must survive a long path comes through
// here instead.

dir_create :: proc(path: string) -> bool {
	return bool(win.CreateDirectoryW(wide_path(path), nil))
}

dir_remove :: proc(path: string) -> bool {
	ok := bool(win.RemoveDirectoryW(wide_path(path)))
	when NEWTPAD_TESTS {if ok {disk_step(path)}}
	return ok
}

when NEWTPAD_TESTS {
	// Called after each change that this program makes to files: a commit, a move, a delete,
	// a cut, a removed folder. storeordertest copies the store there, which is what a process
	// that ends at that moment leaves.
	disk_step_hook: proc(path: string)
	disk_step :: proc(path: string) {if disk_step_hook != nil {disk_step_hook(path)}}
}

@(optimization_mode = "favor_size")
file_delete :: #force_no_inline proc(path: string) -> bool {
	ok := bool(win.DeleteFileW(wide_path(path)))
	when NEWTPAD_TESTS {if ok {disk_step(path)}}
	return ok
}

// The PC's local clock now: year, month, day, hour, minute, second. The UTC
// time if the conversion fails. Names a rescued backup in the Recovered folder.
@(optimization_mode = "favor_size")
local_clock :: proc() -> [6]int {
	ft: win.FILETIME
	win.GetSystemTimeAsFileTime(&ft)
	utc, loc: win.SYSTEMTIME
	if !win.FileTimeToSystemTime(&ft, &utc) {return {}}
	if !win.SystemTimeToTzSpecificLocalTime(nil, &utc, &loc) {loc = utc}
	return {int(loc.year), int(loc.month), int(loc.day), int(loc.hour), int(loc.minute), int(loc.second)}
}

when NEWTPAD_TESTS {
	// Hold `path` open the way another program does: with no sharing at all (an
	// exclusive open), or with share-delete only (reads refused, a rename or a
	// delete allowed). orphanbackuptest's locks; the program layer calls no Win32.
	file_hold_for_test :: proc(path: string, share_delete: bool) -> (h: rawptr, ok: bool) {
		share: u32 = win.FILE_SHARE_DELETE if share_delete else 0
		fh := win.CreateFileW(wide_path(path), win.GENERIC_READ, share, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if fh == win.INVALID_HANDLE_VALUE {return nil, false}
		return rawptr(fh), true
	}

	file_release_for_test :: proc(h: rawptr) {
		if h != nil {win.CloseHandle(win.HANDLE(h))}
	}
}

// The names (not paths) directly inside `path`, excluding "." and "..". Used by
// the torn-off-window store sweep, which has to enumerate a directory whose
// contents nothing else knows about.
@(optimization_mode = "favor_size")
dir_entries :: proc(path: string, allocator := context.temp_allocator) -> ([]string, bool) {
	fd: win.WIN32_FIND_DATAW
	pat := wide_path(fmt.tprintf("%s\\*", path))
	h := win.FindFirstFileW(pat, &fd)
	if h == win.INVALID_HANDLE_VALUE {return nil, false}
	defer win.FindClose(h)
	out := make([dynamic]string, 0, 8, allocator)
	for {
		name, err := win.wstring_to_utf8(win.wstring(&fd.cFileName[0]), -1, allocator)
		if err == nil && name != "." && name != ".." {append(&out, name)}
		if !win.FindNextFileW(h, &fd) {break}
	}
	return out[:], true
}

// Delete `path` and everything directly inside it. ONE level deep plus the
// well-known `backups` subdirectory, which is the whole shape of a session store
// -- deliberately not a general recursive delete, because a general recursive
// delete pointed at the wrong string is the most destructive procedure a program
// can contain and nothing here needs one.
dir_remove_all :: proc(path: string) -> bool {
	if subs, ok := dir_entries(pjoin_two(path, "backups"), context.temp_allocator); ok {
		for s in subs {file_delete(pjoin_two(pjoin_two(path, "backups"), s))}
		dir_remove(pjoin_two(path, "backups"))
	}
	if names, ok := dir_entries(path, context.temp_allocator); ok {
		for n in names {file_delete(pjoin_two(path, n))}
	}
	return dir_remove(path)
}

@(private = "file")
pjoin_two :: proc(a, b: string) -> string {
	return fmt.tprintf("%s\\%s", a, b)
}

// --- a lock this process holds for as long as it runs ----------------------
//
// One per process, which is all that is needed: the only holder is a torn-off
// window keeping its own session store, and a process has exactly one of those.
//
// The handle is deliberately never closed except by lock_release. That is the
// mechanism, not an oversight: Windows closes it when the process dies BY ANY
// MEANS, including a hard kill or a crash, and "can this file be opened
// exclusively" is therefore an exact test for "is the owning process gone". A pid
// cannot answer that -- pids are reused.
@(private = "file")
lock_handle: win.HANDLE = win.INVALID_HANDLE_VALUE

// This process's id. Used to name a torn-off window's own session store, where it
// is a convenient unique name and NOT a liveness test -- pids are reused, which is
// what the lock above is for.
process_id :: proc() -> u32 {
	return u32(win.GetCurrentProcessId())
}

// Whether a process with this id is running. A reused pid answers yes, so a
// caller may only use it to WAIT (keep a file for later), never to take
// something away from a live process.
process_alive :: proc(pid: u32) -> bool {
	SYNCHRONIZE :: 0x00100000
	h := win.OpenProcess(SYNCHRONIZE, false, pid)
	if h == nil {
		// Access denied means it exists (another user's process).
		return win.GetLastError() == win.ERROR_ACCESS_DENIED
	}
	defer win.CloseHandle(h)
	return win.WaitForSingleObject(h, 0) == win.WAIT_TIMEOUT
}

// When the running process `pid` started (FILETIME units), or ok = false when no
// such process runs (or this user cannot ask it). With the pid it names exactly
// one process: a reused pid has a later start.
@(optimization_mode = "favor_size")
process_start_time :: proc(pid: u32) -> (t: u64, ok: bool) {
	SYNCHRONIZE :: 0x00100000
	PROCESS_QUERY_LIMITED_INFORMATION :: 0x1000
	h := win.OpenProcess(SYNCHRONIZE | PROCESS_QUERY_LIMITED_INFORMATION, false, pid)
	if h == nil {return}
	defer win.CloseHandle(h)
	if win.WaitForSingleObject(h, 0) != win.WAIT_TIMEOUT {return} // exited
	c, e, k, u: win.FILETIME
	if !win.GetProcessTimes(h, &c, &e, &k, &u) {return}
	return (u64(c.dwHighDateTime) << 32) | u64(c.dwLowDateTime), true
}

foreign import kernel32_name "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32_name {
	GetComputerNameW :: proc(buf: win.LPWSTR, size: ^win.DWORD) -> win.BOOL ---
}

// This computer's NetBIOS name, or "" when Windows cannot say. Two computers can
// share one Newtpad folder (a roaming or redirected %APPDATA%): a pid in the
// main store's owner file means nothing on another one.
computer_name :: proc(allocator := context.temp_allocator) -> string {
	buf: [64]u16
	n := win.DWORD(len(buf))
	if !GetComputerNameW(&buf[0], &n) {return ""}
	s, err := win.utf16_to_utf8(buf[:n], allocator)
	return s if err == nil else ""
}

// The system clock now, in the units of File_Stamp.mtime (100 ns since 1601).
file_time_now :: proc() -> u64 {
	ft: win.FILETIME
	win.GetSystemTimeAsFileTime(&ft)
	return (u64(ft.dwHighDateTime) << 32) | u64(ft.dwLowDateTime)
}

lock_hold :: proc(path: string) -> bool {
	if lock_handle != win.INVALID_HANDLE_VALUE {return true}
	h := win.CreateFileW(
		wide_path(path),
		win.GENERIC_WRITE,
		0, // no sharing: this is the whole point
		nil,
		win.CREATE_ALWAYS,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
	if h == win.INVALID_HANDLE_VALUE {return false}
	lock_handle = h
	return true
}

lock_release :: proc() {
	if lock_handle == win.INVALID_HANDLE_VALUE {return}
	win.CloseHandle(lock_handle)
	lock_handle = win.INVALID_HANDLE_VALUE
}

// --- the main store's lock -----------------
//
// Held for the life of the process that owns the main session store, so that
// two live processes never write it. The single-instance mutex cannot say
// this: it is per Windows logon session (`Local\`), and one account can be
// logged on twice (the console and Remote Desktop) with Newtpad in each.
// Liveness is the handle, as with a window store's lock: it dies with its
// process, on a hard kill too, and a pid cannot say the same.
@(private = "file")
main_lock_handle: win.HANDLE = win.INVALID_HANDLE_VALUE

ERROR_SHARING_VIOLATION :: 32

// Take the main store's lock at `path`. `busy` is true when another live
// process holds it (the file is open without sharing); any other failure (no
// folder, no access) is neither ok nor busy.
main_lock_claim :: proc(path: string) -> (ok: bool, busy: bool) {
	if main_lock_handle != win.INVALID_HANDLE_VALUE {return true, false}
	h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, 0, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win.INVALID_HANDLE_VALUE {
		e := win.GetLastError()
		return false, e == ERROR_SHARING_VIOLATION
	}
	main_lock_handle = h
	return true, false
}

// Release it: at exit, with the hot-exit save (session_release_main_store), so
// the next start -- an update's successor too -- can take it.
main_lock_release :: proc "contextless" () {
	if main_lock_handle == win.INVALID_HANDLE_VALUE {return}
	win.CloseHandle(main_lock_handle)
	main_lock_handle = win.INVALID_HANDLE_VALUE
}

main_lock_held :: proc "contextless" () -> bool {return main_lock_handle != win.INVALID_HANDLE_VALUE}

// Take the lock at `path` and keep it until lock_drop: an adopter holds a dead
// window's store this way while it restores it. nil when it is held, or cannot
// be made.
lock_take :: proc(path: string) -> rawptr {
	h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, 0, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	return nil if h == win.INVALID_HANDLE_VALUE else rawptr(h)
}

lock_drop :: proc(h: rawptr) {
	if h != nil {win.CloseHandle(win.HANDLE(h))}
}

// Can this lock be taken? True means nobody holds it -- the owning process is
// gone -- and the handle is closed again immediately, because the caller wants
// the ANSWER and not the lock.
//
// A missing lock file also reads as free: a store written by a build before locks
// existed, or one whose lock never got created, must still be adoptable rather
// than stranded forever.
lock_try :: proc(path: string) -> bool {
	if ex, _ := path_exists(path); !ex {return true}
	h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, 0, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win.INVALID_HANDLE_VALUE {return false}
	win.CloseHandle(h)
	return true
}

// --- the crash journal's file (program/emergency.odin) ------------------------
//
// Opened once, while the process is healthy, and then written only through the
// handle: a crash filter may not convert a path (that allocates). Newtpad's own
// file in its own store, so "never lock the user's file" does not apply. It is
// shared for everything: an adopter reads and cuts it, and after an update's
// restart the successor opens it while the old process may still hold it (one
// owner at a time is the main store's lock, not this handle).

// Open `path` for writing, created if missing, cut to zero bytes.
journal_open :: proc(path: string, cut := true) -> (h: rawptr, ok: bool) {
	hh := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	if hh == win.INVALID_HANDLE_VALUE {return nil, false}
	if cut {win.SetEndOfFile(hh)}
	return rawptr(hh), true
}

journal_close :: proc(h: rawptr) {
	if h != nil {win.CloseHandle(win.HANDLE(h))}
}

// Back to the start of the file. No allocation, no lock.
journal_rewind :: proc "contextless" (h: rawptr) -> bool {
	zero: win.LARGE_INTEGER
	return bool(win.SetFilePointerEx(win.HANDLE(h), zero, nil, win.FILE_BEGIN))
}

// Write all of `b` at the file position. No allocation, no lock.
@(optimization_mode = "favor_size")
journal_write :: proc "contextless" (h: rawptr, b: []u8) -> bool {
	off := 0
	for off < len(b) {
		n: win.DWORD
		chunk := min(len(b) - off, 1 << 30)
		if !win.WriteFile(win.HANDLE(h), raw_data(b[off:]), u32(chunk), &n, nil) || n == 0 {return false}
		off += int(n)
	}
	return true
}

// End the file at the current position and flush it to the disk.
journal_finish :: proc "contextless" (h: rawptr) -> bool {
	ok := bool(win.SetEndOfFile(win.HANDLE(h)))
	return bool(win.FlushFileBuffers(win.HANDLE(h))) && ok
}

// --- the log (program/diag.odin) ----------------------------------------------
//
// core:os does not open these: see the directory primitives above.

// Open `path` to write at its end, created if missing. It holds nobody up: others can read
// it, move it and delete it.
append_open :: proc(path: string) -> (h: rawptr, ok: bool) {
	hh := win.CreateFileW(wide_path(path), win.FILE_APPEND_DATA, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_ALWAYS, win.FILE_ATTRIBUTE_NORMAL, nil)
	if hh == win.INVALID_HANDLE_VALUE {return nil, false}
	return rawptr(hh), true
}

append_close :: proc(h: rawptr) {
	if h == nil {return}
	win.FlushFileBuffers(win.HANDLE(h))
	win.CloseHandle(win.HANDLE(h))
}

// Give `from` the name `to`, in place of a file that has it.
file_rename_over :: proc(from, to: string) -> bool {
	ok := bool(win.MoveFileExW(wide_path(from), wide_path(to), win.MOVEFILE_REPLACE_EXISTING))
	when NEWTPAD_TESTS {if ok {disk_step(to)}}
	return ok
}

// Cut an existing file to zero bytes (an adopted journal). False if it could not
// be opened or cut; a missing file is true.
file_truncate :: proc(path: string) -> bool {
	if ex, _ := path_exists(path); !ex {return true}
	h := win.CreateFileW(wide_path(path), win.GENERIC_WRITE, win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
	if h == win.INVALID_HANDLE_VALUE {return false}
	defer win.CloseHandle(h)
	ok := bool(win.SetEndOfFile(h))
	win.FlushFileBuffers(h)
	when NEWTPAD_TESTS {if ok {disk_step(path)}}
	return ok
}

when NEWTPAD_TESTS {
	// Hold `path` open, readable by others, without sharing delete, so a rename
	// over it fails (a test's stand-in for a stop before that rename).
	// file_release_for_test releases it.
	// Set or clear the read-only attribute (storeclaimtest's lock that cannot
	// be taken for a reason other than another holder).
	file_readonly_for_test :: proc(path: string, on: bool) -> bool {
		FILE_ATTRIBUTE_READONLY :: 0x1
		return bool(win.SetFileAttributesW(wide_path(path), FILE_ATTRIBUTE_READONLY if on else win.FILE_ATTRIBUTE_NORMAL))
	}

	file_hold_readable_for_test :: proc(path: string) -> rawptr {
		h := win.CreateFileW(wide_path(path), win.GENERIC_READ, win.FILE_SHARE_READ, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		return nil if h == win.INVALID_HANDLE_VALUE else rawptr(h)
	}
}

// The last Win32 error, for a caller that wants to report *why* an operation
// failed rather than only that it did. Platform types don't leak upward, so this
// is a plain u32.
last_error :: proc() -> u32 {
	return u32(win.GetLastError())
}

// ...put back, for a caller whose own calls come between the failure and the report.
last_error_set :: proc(code: u32) {win.SetLastError(win.DWORD(code))}

// A folder's regular files whose names match `pattern` (as FindFirstFile reads one).
//
// For a clean-up, which must never reach what is not the caller's: folders and links
// of every kind are left out, and a folder that is itself a link (a junction to
// somebody's documents) answers false. `through_link` allows that last one, for a
// folder that a person may well have moved, %TEMP%, when the name alone says whose
// the file is.
Dir_File :: struct {
	name:  string,
	mtime: u64, // FILETIME
}

@(optimization_mode = "favor_size")
dir_files :: proc(path, pattern: string, through_link := false, allocator := context.temp_allocator) -> ([]Dir_File, bool) {
	attr := win.GetFileAttributesW(wide_path(path))
	if attr == win.INVALID_FILE_ATTRIBUTES || attr & win.FILE_ATTRIBUTE_DIRECTORY == 0 {return nil, false}
	if attr & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 && !through_link {return nil, false}
	full := strings.concatenate({path, "\\", pattern}, context.temp_allocator)
	fd: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(wide_path(full), &fd)
	if h == win.INVALID_HANDLE_VALUE {return nil, win.GetLastError() == 2} // ERROR_FILE_NOT_FOUND: none matches
	defer win.FindClose(h)
	out := make([dynamic]Dir_File, 0, 8, allocator)
	for {
		if fd.dwFileAttributes & (win.FILE_ATTRIBUTE_DIRECTORY | win.FILE_ATTRIBUTE_REPARSE_POINT) == 0 {
			if name, err := win.wstring_to_utf8(win.wstring(&fd.cFileName[0]), -1, allocator); err == nil && name != "" {
				append(&out, Dir_File{name, u64(fd.ftLastWriteTime.dwHighDateTime) << 32 | u64(fd.ftLastWriteTime.dwLowDateTime)})
			}
		}
		if !win.FindNextFileW(h, &fd) {break}
	}
	return out[:], true
}

// What a folder holds, without "." and "..", in the order Windows gives it. `plain` is
// a file that is no link to another one; a file that OneDrive keeps in the cloud is
// plain too. The folders of the program are read through this, not through core:os: that
// package opened every file on the way, had no long paths, and its error type alone
// put the names of all Windows errors into the exe.
Folder_Entry :: struct {
	name:  string,
	plain: bool,
}

@(optimization_mode = "favor_size")
folder_entries :: proc(path: string, allocator := context.temp_allocator) -> ([]Folder_Entry, bool) {
	full := strings.concatenate({strings.trim_right(path, "\\/"), "\\*"}, context.temp_allocator)
	fd: win.WIN32_FIND_DATAW
	h := win.FindFirstFileW(wide_path(full), &fd)
	if h == win.INVALID_HANDLE_VALUE {return nil, false}
	defer win.FindClose(h)
	out := make([dynamic]Folder_Entry, allocator)
	for {
		link := fd.dwFileAttributes & win.FILE_ATTRIBUTE_REPARSE_POINT != 0 && (fd.dwReserved0 == win.IO_REPARSE_TAG_SYMLINK || fd.dwReserved0 == win.IO_REPARSE_TAG_MOUNT_POINT)
		if name, err := win.wstring_to_utf8(win.wstring(&fd.cFileName[0]), -1, allocator); err == nil && name != "" && name != "." && name != ".." {
			append(&out, Folder_Entry{name, !link && fd.dwFileAttributes & win.FILE_ATTRIBUTE_DIRECTORY == 0})
		}
		if !win.FindNextFileW(h, &fd) {break}
	}
	return out[:], true
}

// An environment variable, "" when there is none.
env_text :: proc(name: string, allocator := context.temp_allocator) -> string {
	v, _ := env_read(name, allocator)
	return v
}

// An environment variable, with "not set" and "could not be read" kept apart. The
// caller that has a fallback needs to know which one it is. An empty value counts as
// not set, as Windows' own tools treat it. Reads into the stack; only the result is
// allocated.
Env_State :: enum u8 {
	Not_Set,
	Set,
	Failed, // set, but too long, not valid text, or no memory for the copy
}

@(optimization_mode = "favor_size")
env_read :: proc(name: string, allocator := context.temp_allocator) -> (value: string, state: Env_State) {
	wname: [64]u16
	if len(name) >= len(wname) {return "", .Failed}
	for i in 0 ..< len(name) {wname[i] = u16(name[i])} // ASCII names only
	wide: [4096]u16 = ---
	win.SetLastError(0)
	n := int(win.GetEnvironmentVariableW(cstring16(&wname[0]), &wide[0], u32(len(wide))))
	if n == 0 {
		e := win.GetLastError()
		return "", .Not_Set if e == 0 || e == win.ERROR_ENVVAR_NOT_FOUND else .Failed
	}
	if n >= len(wide) {return "", .Failed}
	text: [3 * 4096]u8 = ---
	m := int(win.WideCharToMultiByte(win.CP_UTF8, win.WC_ERR_INVALID_CHARS, cstring16(&wide[0]), win.c_int(n), &text[0], win.c_int(len(text)), nil, nil))
	if m <= 0 {return "", .Failed}
	s, err := strings.clone(string(text[:m]), allocator)
	if err != nil {return "", .Failed}
	return s, .Set
}

// --- the current folder ----------------------------------------------------------------
//
// Windows keeps the current folder of every process open: while it is that of a running
// Newtpad, nobody can rename it, delete it or eject its USB stick. So once the command line
// is read, the current folder becomes the user's own one, which nobody can take away.
//
// What still needs the one that Newtpad was started in: the Open and Save As dialogs, where
// it can be the first folder shown and is what a relative name is under. They get it back
// for as long as they are open (start_folder_enter).
@(private = "file")
g_start_folder: [1024]u16
@(private = "file")
g_start_folder_n: u32

// Before this: every relative path from outside has been made whole.
start_folder_leave :: proc() {
	if g_start_folder_n == 0 {
		n := win.GetCurrentDirectoryW(u32(len(g_start_folder)), &g_start_folder[0])
		if n == 0 || int(n) >= len(g_start_folder) {return} // too long to come back to: stay
		g_start_folder_n = n
	}
	home, _ := env_read("USERPROFILE")
	if home != "" && path_kind(home) != .Relative && bool(win.SetCurrentDirectoryW(win.utf8_to_wstring(home, context.temp_allocator))) {return}
	windows: [win.MAX_PATH]u16
	if n := win.GetSystemDirectoryW(&windows[0], u32(len(windows))); n > 0 && int(n) < len(windows) {win.SetCurrentDirectoryW(cstring16(&windows[0]))}
}

// A folder that is gone by now is simply not entered.
start_folder_enter :: proc() {
	if g_start_folder_n > 0 {win.SetCurrentDirectoryW(cstring16(&g_start_folder[0]))}
}

// A path in a variable that is read again later, made whole before the folder changes.
env_path_absolute :: proc(name: string) {
	v, _ := env_read(name)
	if v == "" {return}
	if whole := path_absolute(v); whole != v {
		win.SetEnvironmentVariableW(win.utf8_to_wstring(name, context.temp_allocator), win.utf8_to_wstring(whole, context.temp_allocator))
	}
}
