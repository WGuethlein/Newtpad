// Layer: base -- THE DAYS NEWTPAD WAS USED, and when the license reminder is due. Pure:
// no disk, no clock. src/program/license.odin keeps the file and asks at a calm moment.
//
// A DAY OF USE is a day on which you type, click or scroll in Newtpad for at least five
// minutes. Time counts while the window is in front and gets keys, clicks or the wheel
// (License_Use_Clock). A window that is only open does not count, and neither does a log
// that is followed and not touched.
//
// THE RULE: 14 days of use are quiet. After them the reminder is due on each day of use,
// at most once a day. A clock or a file that is wrong makes it later, with two exceptions
// that are accepted: a damaged number can end the quiet days early, but not before 14 days
// after quiet_from; and a clock put back by days and then right again, with a start at each,
// can show it twice on one day.
//
// license-state.txt holds a number of days, a number of seconds and three dates, and
// nothing else:
//
//     newtpad-license-state 1
//     quiet_from 2027-03-01      the first start of a version that sells
//     last_reminder 2027-03-20
//     days_used 15
//     day 2027-03-20             the newest day with some use
//     day_seconds 300            ...and how much: LICENSE_DAY_SECONDS is a day of use
package base

import "core:fmt"
import "core:strings"
import "core:time"

LICENSE_DAY_SECONDS :: 5 * 60
LICENSE_USE_MAX :: 100_000 // days: more is a damaged file

// Days are day numbers (license_day_number) of the PC's calendar; 0 is never.
License_Use :: struct {
	first:   int,
	shown:   int,
	days:    int,
	day:     int,
	seconds: int,
}

// A line that does not parse is not there. Any text gives a record that is safe to use.
license_use_parse :: proc(text: string) -> (u: License_Use) {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		sp := strings.index_byte(line, ' ')
		if sp < 0 {continue}
		value := strings.trim_space(line[sp + 1:])
		day := 0
		if d, ok := license_date_parse(value); ok {day = license_day_number(d)}
		switch line[:sp] {
		case "quiet_from":
			u.first = day
		case "last_reminder":
			u.shown = day
		case "days_used":
			u.days = use_number(value, LICENSE_USE_MAX)
		case "day":
			u.day = day
		case "day_seconds":
			u.seconds = use_number(value, LICENSE_DAY_SECONDS)
		}
	}
	return
}

@(private = "file")
use_number :: proc(s: string, most: int) -> (n: int) {
	if len(s) < 1 || len(s) > 6 {return 0}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {return 0}
		n = n * 10 + int(s[i] - '0')
	}
	return n if n <= most else 0
}

license_use_text :: proc(u: License_Use, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "newtpad-license-state 1\n")
	date :: proc(b: ^strings.Builder, name: string, day: int) {
		buf: [10]u8
		if day > 0 {fmt.sbprintf(b, "%s %s\n", name, license_date_text(license_day_date(day), buf[:]))}
	}
	date(&b, "quiet_from", u.first)
	date(&b, "last_reminder", u.shown)
	if u.day > 0 {
		fmt.sbprintf(&b, "days_used %d\n", u.days)
		date(&b, "day", u.day)
		fmt.sbprintf(&b, "day_seconds %d\n", u.seconds)
	}
	return strings.to_string(b)
}

// What this window knows and what the file says: another window can have written it, and
// it can be gone, damaged or an old copy. The record that is further on is kept, so no
// day is counted twice and none is lost.
license_use_join :: proc(mine, file: License_Use) -> License_Use {
	u := mine
	if file.days > mine.days || (file.days == mine.days && (file.day > mine.day || (file.day == mine.day && file.seconds > mine.seconds))) {
		u.days, u.day, u.seconds = file.days, file.day, file.seconds
	}
	if file.first > 0 {u.first = file.first}
	u.shown = max(mine.shown, file.shown)
	return u
}

// Before anything is counted or asked: the first day, and dates that are still to come.
// One day ahead is a flight to the west, and that day is over already. More is a clock
// that was wrong: today takes that date's place, and today neither counts nor reminds.
license_use_settle :: proc(use: License_Use, today: int) -> License_Use {
	u := use
	if today <= 0 {return u}
	if u.first <= 0 {u.first = today}
	if u.shown > today + 1 {u.shown = today}
	if u.day > today + 1 {u.day, u.seconds = today, LICENSE_DAY_SECONDS}
	return u
}

// More use on `day`.
license_use_add :: proc(use: License_Use, day, seconds: int) -> License_Use {
	u := use
	if day <= 0 || seconds <= 0 || day < u.day {return u}
	if day > u.day {u.day, u.seconds = day, 0}
	if u.seconds >= LICENSE_DAY_SECONDS {return u}
	u.seconds = min(u.seconds + seconds, LICENSE_DAY_SECONDS)
	if u.seconds == LICENSE_DAY_SECONDS {u.days += 1}
	return u
}

// Today is a day of use, and nothing more can be counted on it.
license_use_today :: proc(u: License_Use, today: int) -> bool {
	return today > 0 && u.day == today && u.seconds >= LICENSE_DAY_SECONDS
}

// How many days Newtpad was used. Never more than there were since the first one, so a
// damaged number cannot make the reminder early.
license_use_days :: proc(u: License_Use) -> int {
	if u.first <= 0 {return 0}
	return clamp(u.days, 0, max(u.day - u.first + 1, 0))
}

// Whether the reminder may show today. A renewal has no quiet days: that key was paid for.
license_use_due :: proc(u: License_Use, today: int, renewal: bool) -> bool {
	if !license_use_today(u, today) || u.shown >= today {return false}
	return renewal || license_use_days(u) > LICENSE_QUIET_DAYS
}

// --- the time of use, and the calm moment ----------------------------------------

// After a key, a click or the wheel, the time until the next one counts, up to this.
LICENSE_READING :: 60 * time.Second
// Calm: this long after the last key, click or wheel...
LICENSE_CALM :: 10 * time.Second
// ...and not longer, or the person has gone and would not see it.
LICENSE_GONE :: 60 * time.Second
LICENSE_AFTER_START :: 2 * time.Minute
// Between two reminders of one window, whatever the calendar says: 11 p.m. and 1 a.m.
LICENSE_APART :: 12 * time.Hour
// So much use is worth a write, so a day of use takes five writes at most.
LICENSE_WRITE :: 60

License_Use_Clock :: struct {
	start:       time.Tick, // the first frame
	input:       time.Tick, // the last key, click or wheel; zero when the window is not in front
	shown:       time.Tick, // this window's last reminder
	used:        time.Duration, // on `day`, and not in the file yet
	day:         int,
	// One try to write and one to show for each quiet moment: until the next input.
	tried_write: bool,
	tried_show:  bool,
}

// Once per frame.
license_clock_frame :: proc(c: ^License_Use_Clock, now: time.Tick, front, input: bool) {
	if c.start == {} {c.start = now}
	if !front {
		c.input = {}
		return
	}
	if !input {return}
	if c.input != {} {c.used += clamp(time.tick_diff(c.input, now), 0, LICENSE_READING)}
	c.input = now
	c.tried_write, c.tried_show = false, false
}

license_clock_seconds :: proc(c: ^License_Use_Clock) -> int {return int(c.used / time.Second)}

// The whole seconds are in the file; the rest stays.
license_clock_written :: proc(c: ^License_Use_Clock) {c.used %= time.Second}

// Nothing is being typed: a write would not hold up a key.
license_clock_quiet :: proc(c: ^License_Use_Clock, now: time.Tick) -> bool {
	return c.input == {} || time.tick_diff(c.input, now) >= LICENSE_CALM
}

license_clock_calm :: proc(c: ^License_Use_Clock, now: time.Tick) -> bool {
	if c.input == {} || time.tick_diff(c.start, now) < LICENSE_AFTER_START {return false}
	if c.shown != {} && time.tick_diff(c.shown, now) < LICENSE_APART {return false}
	return license_clock_quiet(c, now) && time.tick_diff(c.input, now) <= LICENSE_GONE
}
