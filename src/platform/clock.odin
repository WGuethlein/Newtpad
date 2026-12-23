// Layer: platform -- the time and the date as text, in the user's Windows format (F5,
// as in Notepad).
package platform

import win "core:sys/windows"

foreign import kernel32_clock "system:Kernel32.lib"

@(default_calling_convention = "system")
foreign kernel32_clock {
	@(link_name = "GetTimeFormatEx")
	clock_GetTimeFormatEx :: proc(locale: win.wstring, flags: u32, time: ^win.SYSTEMTIME, format: win.wstring, out: [^]u16, n: i32) -> i32 ---
	@(link_name = "GetDateFormatEx")
	clock_GetDateFormatEx :: proc(locale: win.wstring, flags: u32, date: ^win.SYSTEMTIME, format: win.wstring, out: [^]u16, n: i32, calendar: win.wstring) -> i32 ---
	@(link_name = "GetLocalTime")
	clock_GetLocalTime :: proc(time: ^win.SYSTEMTIME) ---
}

// "3:45 PM 12/23/2026": the time without seconds, a space, the short date. Both in the
// format of `locale` ("en-US"), or of the user when it is empty.
clock_format :: proc(year, month, day, hour, minute: int, locale: string, allocator := context.temp_allocator) -> string {
	st := win.SYSTEMTIME{year = win.WORD(year), month = win.WORD(month), day = win.WORD(day), hour = win.WORD(hour), minute = win.WORD(minute)}
	loc: win.wstring
	if locale != "" {loc = win.utf8_to_wstring(locale, context.temp_allocator)} // nil: the user's
	TIME_NOSECONDS :: 0x2
	DATE_SHORTDATE :: 0x1
	buf: [160]u16
	n := clock_GetTimeFormatEx(loc, TIME_NOSECONDS, &st, nil, raw_data(buf[:]), 80)
	if n <= 0 {return ""}
	buf[n - 1] = ' ' // over the terminator, which the count includes
	m := clock_GetDateFormatEx(loc, DATE_SHORTDATE, &st, nil, raw_data(buf[n:]), 80, nil)
	if m <= 0 {return ""}
	s, err := win.wstring_to_utf8(win.wstring(&buf[0]), int(n + m - 1), allocator)
	return "" if err != nil else s
}

// Now. A driven instance has one fixed moment and format, so that a test knows the text.
clock_text :: proc(allocator := context.temp_allocator) -> string {
	when NEWTPAD_TESTS {
		if g_drive.on {return clock_format(2026, 12, 23, 15, 45, "en-US", allocator)}
	}
	st: win.SYSTEMTIME
	clock_GetLocalTime(&st)
	return clock_format(int(st.year), int(st.month), int(st.day), int(st.hour), int(st.minute), "", allocator)
}
