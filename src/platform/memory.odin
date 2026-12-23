// Layer: platform -- how much memory the PC has left.
package platform

import win "core:sys/windows"

when NEWTPAD_TESTS {
	// Not negative: what memory_free answers, out of memory_total_test. For the limits of
	// the undo history (textstatetest, savedstatetest).
	memory_free_test := i64(-1)
	memory_total_test := i64(100)
}

// Bytes that Windows can still give out, and the size of the PC's memory. The smaller
// of free RAM and what is left of the commit limit: past either one, everything slows
// down or allocations fail. 0 and 0 when it cannot be asked.
memory_free :: proc() -> (free, total: i64) {
	when NEWTPAD_TESTS {if memory_free_test >= 0 {return memory_free_test, memory_total_test}}
	m: win.MEMORYSTATUSEX
	m.dwLength = size_of(m)
	if !win.GlobalMemoryStatusEx(&m) {return}
	return i64(min(m.ullAvailPhys, m.ullAvailPageFile)), i64(m.ullTotalPhys)
}
