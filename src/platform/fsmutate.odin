// Layer: platform -- the second-process half of the lock probe: `fsmutate`
// performs one filesystem operation the way another program would, and
// `lockprobe` (program/test_modes.odin) holds the file in each of the ways the
// product can while a child process runs it. Gated with the harness, like
// probe.odin, and on this side of the seam because every call is Win32.
package platform

import "core:time"
import win "core:sys/windows"

when NEWTPAD_TESTS {

	// A handle held on a file for the duration of a lock probe, with no mapping.
	// `exclusive` holds it with share mode 0 -- the control row, against which
	// every mutation must FAIL, or the probe is not measuring what it claims to.
	Held_File :: struct {
		h: win.HANDLE,
	}

	file_hold :: proc(path: string, exclusive: bool) -> (hf: Held_File, ok: bool) {
		share := win.DWORD(0) if exclusive else win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE
		h := win.CreateFileW(wide_path(path), win.GENERIC_READ, share, nil, win.OPEN_EXISTING, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return}
		return Held_File{h}, true
	}

	file_hold_release :: proc(hf: ^Held_File) {
		if hf.h != nil && hf.h != win.INVALID_HANDLE_VALUE {win.CloseHandle(hf.h)}
		hf^ = {}
	}

	// The filesystem operations `fsmutate` performs, by name -- the rows of the
	// lock matrix in docs/audits/2026-12-09/06-platform.md. `lockprobe` iterates
	// this list, so a new operation is measured the moment it is added here.
	FSMUTATE_OPS := [?]string {
		"truncate",
		"trunc_existing",
		"create_always_smaller",
		"create_always_same",
		"create_always_larger",
		"overwrite_inplace",
		"extend",
		"append",
		"delete",
		"rename_away",
		"move_over",
		"replacefile_over",
		"delete_recreate",
		"copytruncate",
	}

	// What `append` adds, so a caller can check the size it should have left.
	FSMUTATE_APPEND_LINE :: "appended by fsmutate\n"

	// Side files some operations create next to `path`; the caller cleans them up.
	FSMUTATE_SUFFIXES := [?]string{".away", ".new", ".1"}

	// A failure whose GetLastError() came back 0. Without this a failed call with
	// no error recorded would exit 0 and read as success. Bit 29: application
	// defined, so no Win32 code collides with it.
	FSMUTATE_NO_ERROR_CODE :: u32(0x2000_0E00)
	// Unknown operation name.
	FSMUTATE_BAD_OP :: u32(87) // ERROR_INVALID_PARAMETER

	@(private = "file")
	last_err :: proc() -> u32 {
		e := u32(win.GetLastError())
		return e if e != 0 else FSMUTATE_NO_ERROR_CODE
	}

	@(private = "file")
	SHARE_ALL :: win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE

	// `n` bytes of 'B' lines (a newline every 64th byte) at the handle's position.
	// Different bytes from any fixture the probe writes, so a mutation is visible.
	@(private = "file")
	write_fill :: proc(h: win.HANDLE, n: i64) -> u32 {
		buf: [64 * 1024]u8
		for i in 0 ..< len(buf) {buf[i] = '\n' if i % 64 == 63 else 'B'}
		left := n
		for left > 0 {
			k := win.DWORD(min(left, i64(len(buf))))
			w: win.DWORD
			if !win.WriteFile(h, &buf[0], k, &w, nil) {return last_err()}
			if w != k {return FSMUTATE_NO_ERROR_CODE}
			left -= i64(k)
		}
		return 0
	}

	@(private = "file")
	open_write :: proc(path: string, access, disposition: win.DWORD) -> (h: win.HANDLE, err: u32) {
		h = win.CreateFileW(wide_path(path), access, SHARE_ALL, nil, disposition, win.FILE_ATTRIBUTE_NORMAL, nil)
		if h == win.INVALID_HANDLE_VALUE {return nil, last_err()}
		return h, 0
	}

	@(private = "file")
	truncate_to_zero :: proc(path: string) -> u32 {
		h, err := open_write(path, win.GENERIC_WRITE, win.OPEN_EXISTING)
		if err != 0 {return err}
		defer win.CloseHandle(h)
		if !win.SetFilePointerEx(h, 0, nil, win.FILE_BEGIN) {return last_err()}
		if !win.SetEndOfFile(h) {return last_err()}
		return 0
	}

	// Create `path` fresh (CREATE_ALWAYS) holding `n` fill bytes.
	@(private = "file")
	create_filled :: proc(path: string, disposition: win.DWORD, n: i64) -> u32 {
		h, err := open_write(path, win.GENERIC_WRITE, disposition)
		if err != 0 {return err}
		defer win.CloseHandle(h)
		return write_fill(h, n)
	}

	// Perform ONE filesystem operation on `path` with raw Win32 calls, the way a
	// log rotator or another editor would, and return 0 or the Win32 error of the
	// first call that failed. `known` is false for an unrecognised operation.
	//
	// `sleep` is the harness's own: it sleeps `arg` milliseconds (default 60 s)
	// and THEN creates `path`. A run that was killed on timeout therefore leaves
	// no file behind, which is how `lockprobe` proves the kill happened rather
	// than trusting process_run_wait's word for it.
	fsmutate_run :: proc(op, path, arg: string) -> (err: u32, known: bool) {
		size := file_stamp(path).size // 0 when missing; the size-relative ops then write a little
		other :: proc(path, suffix: string) -> string {
			return string_concat(path, suffix)
		}
		known = true
		switch op {
		case "truncate":
			err = truncate_to_zero(path)
		case "trunc_existing":
			h, e := open_write(path, win.GENERIC_WRITE, win.TRUNCATE_EXISTING)
			if e == 0 {win.CloseHandle(h)}
			err = e
		case "create_always_smaller":
			err = create_filled(path, win.CREATE_ALWAYS, max(size / 2, 1))
		case "create_always_same":
			err = create_filled(path, win.CREATE_ALWAYS, max(size, 1))
		case "create_always_larger":
			err = create_filled(path, win.CREATE_ALWAYS, size + 1024 * 1024)
		case "overwrite_inplace":
			h, e := open_write(path, win.GENERIC_WRITE, win.OPEN_EXISTING)
			if e != 0 {return e, true}
			err = write_fill(h, min(max(size, 1), 64 * 1024))
			win.CloseHandle(h)
		case "extend":
			h, e := open_write(path, win.GENERIC_WRITE, win.OPEN_EXISTING)
			if e != 0 {return e, true}
			if !win.SetFilePointerEx(h, win.LARGE_INTEGER(size + 1024 * 1024), nil, win.FILE_BEGIN) || !win.SetEndOfFile(h) {
				err = last_err()
			}
			win.CloseHandle(h)
		case "append":
			h, e := open_write(path, win.FILE_APPEND_DATA, win.OPEN_EXISTING)
			if e != 0 {return e, true}
			line := FSMUTATE_APPEND_LINE
			w: win.DWORD
			if !win.WriteFile(h, raw_data(line), win.DWORD(len(line)), &w, nil) {err = last_err()}
			win.CloseHandle(h)
		case "delete":
			if !win.DeleteFileW(wide_path(path)) {err = last_err()}
		case "rename_away":
			if !win.MoveFileExW(wide_path(path), wide_path(other(path, ".away")), 0) {err = last_err()}
		case "move_over":
			src := other(path, ".new")
			if e := create_filled(src, win.CREATE_ALWAYS, max(size, 1)); e != 0 {return e, true}
			if !win.MoveFileExW(wide_path(src), wide_path(path), win.MOVEFILE_REPLACE_EXISTING) {err = last_err()}
		case "replacefile_over":
			src := other(path, ".new")
			if e := create_filled(src, win.CREATE_ALWAYS, max(size, 1)); e != 0 {return e, true}
			if !ReplaceFileW(wide_path(path), wide_path(src), nil, 0, nil, nil) {err = last_err()}
		case "delete_recreate":
			if !win.DeleteFileW(wide_path(path)) {return last_err(), true}
			err = create_filled(path, win.CREATE_NEW, max(size, 1))
		case "copytruncate":
			if !win.CopyFileW(wide_path(path), wide_path(other(path, ".1")), win.BOOL(false)) {return last_err(), true}
			err = truncate_to_zero(path)
		// The two operations below take a SOURCE file in `arg` and are not in
		// FSMUTATE_OPS (lockprobe passes no arg). They exist for the disk-merge
		// tests, which need another program's save of chosen bytes rather than
		// fill: `move_from` is an atomic-rename save (a NEW file ID at the path),
		// `rewrite_from` an in-place one (the SAME ID, rewritten and resized).
		case "move_from":
			if arg == "" {return FSMUTATE_BAD_OP, true}
			if !win.MoveFileExW(wide_path(arg), wide_path(path), win.MOVEFILE_REPLACE_EXISTING) {err = last_err()}
		case "rewrite_from":
			if arg == "" {return FSMUTATE_BAD_OP, true}
			src, ok := file_read_all(arg, context.temp_allocator)
			if !ok {return last_err(), true}
			h, e := open_write(path, win.GENERIC_WRITE, win.OPEN_EXISTING)
			if e != 0 {return e, true}
			defer win.CloseHandle(h)
			total := 0
			for total < len(src) {
				w: win.DWORD
				if !win.WriteFile(h, raw_data(src[total:]), win.DWORD(min(len(src) - total, 1 << 30)), &w, nil) {return last_err(), true}
				if w == 0 {return FSMUTATE_NO_ERROR_CODE, true}
				total += int(w)
			}
			if !win.SetEndOfFile(h) {err = last_err()}
		// `move_loop <path> <n>`: n rename-overs of the file by a copy of itself
		// (CopyFileW keeps the size and the mtime, so a size+mtime poll sees no
		// change; only the file ID moves). For `stamplockprobe`, which polls the
		// path in a tight loop meanwhile. THE EXIT CODE IS THE NUMBER OF RENAMES
		// THAT FAILED, not a Win32 error -- the one op of this helper whose answer
		// is a count. Not in FSMUTATE_OPS.
		case "move_loop":
			n := 0
			for c in arg {
				if c < '0' || c > '9' {return FSMUTATE_BAD_OP, true}
				n = n * 10 + int(c - '0')
			}
			src := other(path, ".new")
			wsrc, wdst := wide_path(src), wide_path(path)
			fails := u32(0)
			for _ in 0 ..< n {
				if !win.CopyFileW(wdst, wsrc, win.BOOL(false)) {return last_err(), true}
				if !win.MoveFileExW(wsrc, wdst, win.MOVEFILE_REPLACE_EXISTING) {fails += 1}
			}
			win.DeleteFileW(wsrc)
			err = fails
		// `move_over_retry <path> <ms>`: move_over, retried back to back for up to
		// `ms` milliseconds -- what a program that retries a refused save does, at its
		// most persistent. srctest runs it against a source a job is streaming: with
		// sliced holds it lands in a gap between two slices. Exits with the last
		// error (0 = it landed). Not in FSMUTATE_OPS.
		case "move_over_retry":
			ms := 0
			for c in arg {
				if c < '0' || c > '9' {return FSMUTATE_BAD_OP, true}
				ms = ms * 10 + int(c - '0')
			}
			src := other(path, ".new")
			if e := create_filled(src, win.CREATE_ALWAYS, max(size, 1)); e != 0 {return e, true}
			wsrc, wdst := wide_path(src), wide_path(path)
			start := time.tick_now()
			for {
				if win.MoveFileExW(wsrc, wdst, win.MOVEFILE_REPLACE_EXISTING) {
					err = 0
					break
				}
				err = last_err()
				if time.duration_milliseconds(time.tick_since(start)) >= f64(ms) {break}
			}
		case "sleep":
			ms := 60_000
			if arg != "" {
				ms = 0
				for c in arg {
					if c < '0' || c > '9' {return FSMUTATE_BAD_OP, true}
					ms = ms * 10 + int(c - '0')
				}
			}
			win.Sleep(win.DWORD(ms))
			err = create_filled(path, win.CREATE_ALWAYS, 1)
		case:
			return FSMUTATE_BAD_OP, false
		}
		return
	}

	// A file symlink `link` -> `target`, or the Win32 error that refused it.
	// Unprivileged creation needs Developer Mode; without it this answers
	// ERROR_PRIVILEGE_NOT_HELD (1314) and the caller says so rather than passing.
	file_symlink_create :: proc(link, target: string) -> u32 {
		if win.CreateSymbolicLinkW(wide_path(link), wide_path(target), win.SYMBOLIC_LINK_FLAG_ALLOW_UNPRIVILEGED_CREATE) == false {
			return last_err()
		}
		return 0
	}

	@(private = "file")
	string_concat :: proc(a, b: string) -> string {
		buf := make([]u8, len(a) + len(b), context.temp_allocator)
		copy(buf, a)
		copy(buf[len(a):], b)
		return string(buf)
	}
}
