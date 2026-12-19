// Layer: platform — measurement and lock-probe primitives for the headless
// harness (`bigfileperf` in program/test_modes.odin; the lock probe's half is
// fsmutate.odin).
//
// Everything here exists to MEASURE the product, never to be the product, so it
// is gated with the harness: a release build without `tests` contains none of it.
// It lives in platform for the usual reason -- the Win32 calls stay on this side
// of the seam, and the program layer sees strings, bools and integers.
package platform

import win "core:sys/windows"

foreign import kernel32_probe "system:Kernel32.lib"
@(default_calling_convention = "system")
foreign kernel32_probe {
	K32GetProcessMemoryInfo :: proc(Process: win.HANDLE, ppsmemCounters: ^PROCESS_MEMORY_COUNTERS_EX, cb: win.DWORD) -> win.BOOL ---
	GetVolumePathNameW :: proc(lpszFileName: win.LPCWSTR, lpszVolumePathName: win.LPWSTR, cchBufferLength: win.DWORD) -> win.BOOL ---
	GetVolumeInformationW :: proc(lpRootPathName: win.LPCWSTR, lpVolumeNameBuffer: win.LPWSTR, nVolumeNameSize: win.DWORD, lpVolumeSerialNumber, lpMaximumComponentLength, lpFileSystemFlags: win.LPDWORD, lpFileSystemNameBuffer: win.LPWSTR, nFileSystemNameSize: win.DWORD) -> win.BOOL ---
}

PROCESS_MEMORY_COUNTERS_EX :: struct {
	cb:                         win.DWORD,
	PageFaultCount:             win.DWORD,
	PeakWorkingSetSize:         win.SIZE_T,
	WorkingSetSize:             win.SIZE_T,
	QuotaPeakPagedPoolUsage:    win.SIZE_T,
	QuotaPagedPoolUsage:        win.SIZE_T,
	QuotaPeakNonPagedPoolUsage: win.SIZE_T,
	QuotaNonPagedPoolUsage:     win.SIZE_T,
	PagefileUsage:              win.SIZE_T,
	PeakPagefileUsage:          win.SIZE_T,
	PrivateUsage:               win.SIZE_T,
}

when NEWTPAD_TESTS {

	// This process's memory, in bytes. `private_bytes` is the commit charge
	// (PrivateUsage): what a mapped file's pages do NOT count towards and a private
	// copy does. `working_set` counts resident pages of both kinds, which is why the
	// spec reports it and does not gate on it.
	Mem_Stats :: struct {
		private_bytes, working_set, peak_working_set: int,
	}

	process_memory :: proc() -> (m: Mem_Stats, ok: bool) {
		c: PROCESS_MEMORY_COUNTERS_EX
		c.cb = size_of(c)
		if !K32GetProcessMemoryInfo(win.GetCurrentProcess(), &c, size_of(c)) {return}
		return Mem_Stats{int(c.PrivateUsage), int(c.WorkingSetSize), int(c.PeakWorkingSetSize)}, true
	}

	// The file system of the volume `path` lives on ("NTFS", "ReFS", "exFAT", ...),
	// or "" if it cannot be asked. The lock matrix is per file system (spec D8).
	volume_fs_name :: proc(path: string, allocator := context.temp_allocator) -> string {
		root: [win.MAX_PATH_WIDE]u16
		if !GetVolumePathNameW(wide_path(path), &root[0], u32(len(root))) {return ""}
		fs: [64]u16
		if !GetVolumeInformationW(win.wstring(&root[0]), nil, 0, nil, nil, nil, &fs[0], u32(len(fs))) {return ""}
		n := 0
		for n < len(fs) && fs[n] != 0 {n += 1}
		s, err := win.wstring_to_utf8(win.wstring(&fs[0]), n, allocator)
		return s if err == nil else ""
	}

	// Ask the cache manager to drop `path`'s cached pages: open it unbuffered and
	// close it again. Whether that actually purges anything is exactly what
	// `bigfileperf --purgeprobe` measures -- this proc only reports that the open
	// succeeded, which says nothing about the cache.
	file_cache_purge :: proc(path: string) -> bool {
		h := win.CreateFileW(
			wide_path(path),
			win.GENERIC_READ,
			win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
			nil,
			win.OPEN_EXISTING,
			win.FILE_FLAG_NO_BUFFERING,
			nil,
		)
		if h == win.INVALID_HANDLE_VALUE {return false}
		win.CloseHandle(h)
		return true
	}

	// Read the whole file front to back, 1 MB at a time, and return how many bytes
	// came back. The timing is the caller's. `unbuffered` bypasses the cache
	// entirely (FILE_FLAG_NO_BUFFERING), which makes it the disk-speed REFERENCE
	// a read after a purge is compared against: a purge that worked reads at
	// about this speed, one that did not reads at memory speed.
	file_read_sequential :: proc(path: string, unbuffered := false) -> (total: i64, ok: bool) {
		CHUNK :: 1 << 20 // a multiple of every sector size, as NO_BUFFERING requires
		// VirtualAlloc, not make: NO_BUFFERING also needs a sector-aligned buffer,
		// and a page is aligned for every sector size there is.
		buf := win.VirtualAlloc(nil, CHUNK, win.MEM_COMMIT | win.MEM_RESERVE, win.PAGE_READWRITE)
		if buf == nil {return}
		defer win.VirtualFree(buf, 0, win.MEM_RELEASE)
		flags := win.FILE_FLAG_NO_BUFFERING if unbuffered else win.FILE_FLAG_SEQUENTIAL_SCAN
		h := win.CreateFileW(
			wide_path(path),
			win.GENERIC_READ,
			win.FILE_SHARE_READ | win.FILE_SHARE_WRITE | win.FILE_SHARE_DELETE,
			nil,
			win.OPEN_EXISTING,
			flags,
			nil,
		)
		if h == win.INVALID_HANDLE_VALUE {return}
		defer win.CloseHandle(h)
		for {
			got: win.DWORD
			if !win.ReadFile(h, buf, CHUNK, &got, nil) {return total, false}
			if got == 0 {break}
			total += i64(got)
		}
		return total, true
	}

}
