// Layer: platform -- writing into a file as it is, for the files that a new file must
// not or cannot replace: one with several names (hard links), one in a folder that
// takes no new files, one that may be written and not deleted.
//
// NOT SAFE ON ITS OWN. Between the first byte and the last the file is a mix of two
// texts. The caller has the whole new text in a file of its own first, and keeps
// that file until in_place_end says that all of it is here
// (doc_save_into, program/save.odin).
//
// Whatever can refuse the write is asked before the first byte: the room for a longer
// text, the cut of a shorter one (Windows cuts no file that a program has mapped), and
// a part that another program has locked. Until then the file is as it was.
//
// Other writers are refused while it lasts; readers are not. A program that writes
// to the file now makes the open fail, before anything is changed.
package platform

import base "src:base"
import win "core:sys/windows"

In_Place :: struct {
	h:        win.HANDLE,
	old_size: i64,
	at:       i64, // bytes written so far
	touched:  bool, // bytes of the old text are gone, or the end of it
	failed:   u32, // the first Windows error, 0 = none
	fails:    bool,
}

when NEWTPAD_TESTS {
	// Called before each step -- "open", "grow", "grown" (the room is there), "cut",
	// "write" (n counts the pieces), "flush" -- and "done" after the close. A Windows error returned from it is taken
	// as that step failing. A test ends the process in it to make a crash. nil outside
	// saveopentest.
	in_place_fault: proc(step: string, n: int) -> u32

	@(private = "file")
	fault_writes: int
}

@(private = "file")
fault :: proc(step: string) -> bool {
	when NEWTPAD_TESTS {
		if in_place_fault == nil {return false}
		n := 0
		if step == "open" {fault_writes = 0}
		if step == "write" {
			n = fault_writes
			fault_writes += 1
		}
		if e := in_place_fault(step, n); e != 0 {
			win.SetLastError(win.DWORD(e))
			return true
		}
	}
	return false
}

@(private = "file")
in_place_open :: proc(real: string) -> win.HANDLE {
	return win.CreateFileW(
		wide_path(real),
		win.FILE_WRITE_DATA | win.FILE_READ_ATTRIBUTES | win.SYNCHRONIZE,
		win.FILE_SHARE_READ | win.FILE_SHARE_DELETE,
		nil,
		win.OPEN_EXISTING,
		win.FILE_ATTRIBUTE_NORMAL,
		nil,
	)
}

// Would in_place_begin be let in now? Changes nothing. Asked before the caller
// writes its copy, which can be large.
in_place_check :: proc(real: string) -> (err: Write_Error, code: u32) {
	h := in_place_open(real)
	if h == win.INVALID_HANDLE_VALUE {
		code = u32(win.GetLastError())
		return write_error_of(code, .Replace), code
	}
	win.CloseHandle(h)
	return .None, 0
}

// Open the file to hold `new_size` bytes, and give it that length. A full disk says no
// here, and the file gets its old length back.
@(optimization_mode = "favor_size")
in_place_begin :: proc(real: string, new_size: i64, expect := Commit_Expect{}) -> (ip: In_Place, err: Write_Error, code: u32) {
	refuse :: proc() -> (In_Place, Write_Error, u32) {
		e := u32(win.GetLastError())
		return {}, write_error_of(e, .Replace), e
	}
	when NEWTPAD_TESTS {if atomic_look_hook != nil {atomic_look_hook(real)}}
	if fault("open") {return refuse()}
	h := in_place_open(real)
	if h == win.INVALID_HANDLE_VALUE {return refuse()}
	// No other program can write from here on, so this look is the last one there is.
	if expect.on && !commit_expect_is(expect, handle_stamp(h), .Other) {
		win.CloseHandle(h)
		if !commit_expect_holds(real, expect) {return {}, .Target_Changed, 0}
		h = in_place_open(real)
		if h == win.INVALID_HANDLE_VALUE {return refuse()}
	}
	size: win.LARGE_INTEGER
	if !win.GetFileSizeEx(h, &size) {
		win.CloseHandle(h)
		return refuse()
	}
	ip = {h = h, old_size = i64(size)}
	if e := range_locked(h, new_size); e != 0 {
		win.CloseHandle(h)
		return {}, write_error_of(e, .Replace), e
	}
	if new_size > ip.old_size && (fault("grow") || !set_size(h, new_size) || fault("grown")) {
		code = u32(win.GetLastError())
		set_size(h, ip.old_size)
		win.CloseHandle(h)
		return {}, write_error_of(code, .Write), code
	}
	// The cut comes before the first byte, not after the last: refused then, it would
	// leave a mix.
	if new_size < ip.old_size {
		if fault("cut") || !set_size(h, new_size) {
			code = u32(win.GetLastError())
			win.CloseHandle(h)
			return {}, write_error_of(code, .Replace), code
		}
		ip.touched = true
	}
	if !win.SetFilePointerEx(h, 0, nil, win.FILE_BEGIN) {
		code = u32(win.GetLastError())
		if ip.touched {return ip, .None, 0} // the writes say it, and in_place_end what is left
		set_size(h, ip.old_size)
		win.CloseHandle(h)
		return {}, .Write, code
	}
	return ip, .None, 0
}

// Has another program locked a part of the first `n` bytes? 0, or Windows' error when
// it still has after the short waits of every commit. Only asked: held for the whole
// write, the lock would refuse the programs that just read. A file system that has no
// locks refuses the question, and that is a no.
@(private = "file")
range_locked :: proc(h: win.HANDLE, n: i64) -> u32 {
	if n <= 0 {return 0}
	for i := 0;; i += 1 {
		ov: win.OVERLAPPED
		if win.LockFileEx(h, win.LOCKFILE_EXCLUSIVE_LOCK | win.LOCKFILE_FAIL_IMMEDIATELY, 0, win.DWORD(n & 0xFFFF_FFFF), win.DWORD(n >> 32), &ov) {
			win.UnlockFileEx(h, 0, win.DWORD(n & 0xFFFF_FFFF), win.DWORD(n >> 32), &ov)
			return 0
		}
		e := win.GetLastError()
		if e != win.ERROR_LOCK_VIOLATION {return 0}
		if i >= len(COMMIT_RETRY_MS) {return u32(e)}
		win.Sleep(COMMIT_RETRY_MS[i])
	}
}

@(private = "file")
set_size :: proc(h: win.HANDLE, size: i64) -> bool {
	return bool(win.SetFilePointerEx(h, win.LARGE_INTEGER(size), nil, win.FILE_BEGIN)) && bool(win.SetEndOfFile(h))
}

// The next bytes of the file. After a false every further call is one too.
in_place_write :: proc(ip: ^In_Place, data: []u8) -> bool {
	if ip.fails {return false}
	done, tries := 0, 0
	for done < len(data) {
		n: win.DWORD
		ok := !fault("write") && bool(win.WriteFile(ip.h, raw_data(data[done:]), u32(min(len(data) - done, 1 << 30)), &n, nil)) && n > 0
		if ok {
			done += int(n)
			ip.at += i64(n)
			if ip.old_size > 0 {ip.touched = true}
			continue
		}
		e := win.GetLastError()
		if e == win.ERROR_LOCK_VIOLATION && tries < len(COMMIT_RETRY_MS) {
			// Another program has this part locked, often only for a moment.
			win.Sleep(COMMIT_RETRY_MS[tries])
			tries += 1
			continue
		}
		// A refused write wrote nothing. What a failed one left, nobody says.
		if e != win.ERROR_LOCK_VIOLATION && ip.old_size > 0 {ip.touched = true}
		ip.failed, ip.fails = u32(e), true
		return false
	}
	return true
}

// All the bytes are here (`whole`), or they will not come. Flushes and closes. .None:
// the file holds the new text and nothing else. .Half_Written: it holds a mix. Anything
// else: it is as it was.
@(optimization_mode = "favor_size")
in_place_end :: proc(ip: ^In_Place, whole: bool) -> (err: Write_Error, code: u32) {
	ok := whole && !ip.fails
	if ok {
		ok = !fault("flush") && bool(win.FlushFileBuffers(ip.h))
		if !ok {
			ip.failed = u32(win.GetLastError())
			if flush_unsupported(win.DWORD(ip.failed)) {
				base.log_info("flush not supported (error %d) for a write in place", ip.failed)
				ok = true
			}
		}
	}
	code = ip.failed
	// An old text that is whole gets its length back; so does an empty old file.
	restored := !ok && !ip.touched && set_size(ip.h, ip.old_size)
	closed := bool(win.CloseHandle(ip.h))
	ip.h = nil
	when NEWTPAD_TESTS {if in_place_fault != nil {in_place_fault("done", 0)}}
	if ok && closed {return .None, 0}
	if restored {return write_error_of(code, .Write), code}
	return .Half_Written, code
}
