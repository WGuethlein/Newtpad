#+build-project-name !product
package base

import "core:strings"
import "core:testing"
import "core:time"

@(private = "file")
D0 :: [3]int{2027, 3, 1}
@(private = "file")
day :: proc(n: int) -> int {return license_day_number(D0) + n}

// A day with `n` minutes of use, as the program does it: settle, then add.
@(private = "file")
use :: proc(u: ^License_Use, today: int, n := 5) {
	u^ = license_use_settle(u^, today)
	for _ in 0 ..< n {u^ = license_use_add(u^, today, 60)}
}

@(private = "file")
used :: proc(days: int) -> (u: License_Use) {
	for d in 0 ..< days {use(&u, day(d))}
	return
}

@(test)
use_counts_days :: proc(t: ^testing.T) {
	u: License_Use
	for d in 0 ..< 14 {
		use(&u, day(d))
		testing.expectf(t, license_use_days(u) == d + 1 && !license_use_due(u, day(d), false), "day of use %d: counted, quiet", d + 1)
	}
	u = license_use_settle(u, day(14))
	testing.expect(t, !license_use_due(u, day(14), false), "the 15th day, before it is a day of use: not yet")
	use(&u, day(14), 4)
	testing.expect(t, !license_use_due(u, day(14), false) && license_use_days(u) == 14, "four minutes: not a day of use")
	use(&u, day(14), 1)
	testing.expect(t, license_use_due(u, day(14), false) && license_use_days(u) == 15, "the fifth minute of the 15th day of use: due")
	use(&u, day(14), 50)
	testing.expect(t, license_use_days(u) == 15, "more minutes: the same day")
	u.shown = day(14)
	testing.expect(t, !license_use_due(u, day(14), false), "shown today: not again")
	testing.expect(t, !license_use_due(license_use_settle(u, day(15)), day(15), false), "the next day, not used: no reminder")
	use(&u, day(15))
	testing.expect(t, license_use_due(u, day(15), false), "the next day of use: due")
}

// Twice a week: the reminder waits for the 15th day of use, not for the 15th day.
@(test)
use_is_not_the_calendar :: proc(t: ^testing.T) {
	u: License_Use
	n := 0
	for d := 0; d < 400; d += 7 {
		for e in ([2]int{0, 3}) {
			use(&u, day(d + e))
			n += 1
			testing.expectf(t, license_use_due(u, day(d + e), false) == (n > 14), "use %d on day %d", n, d + e)
			if license_use_due(u, day(d + e), false) {u.shown = day(d + e)}
		}
	}
	// Started every day for a year, never used.
	idle := license_use_settle({}, day(0))
	for d in 0 ..< 365 {idle = license_use_settle(idle, day(d))}
	testing.expect(t, license_use_days(idle) == 0 && !license_use_due(idle, day(365), false), "open and not used: never")
}

@(test)
use_renewal_has_no_quiet_days :: proc(t: ^testing.T) {
	u: License_Use
	use(&u, day(0), 4)
	testing.expect(t, !license_use_due(u, day(0), true), "four minutes: not yet")
	use(&u, day(0), 1)
	testing.expect(t, license_use_due(u, day(0), true) && !license_use_due(u, day(0), false), "the first day of use: due for a renewal only")
	u.shown = day(0)
	testing.expect(t, !license_use_due(u, day(0), true), "once a day")
	u.shown = day(1)
	testing.expect(t, !license_use_due(license_use_settle(u, day(0)), day(0), true), "shown on the day that comes again after a flight: not once more")
}

// Every clock: never early, never twice on one day.
@(test)
use_clock_moves :: proc(t: ^testing.T) {
	// A flight to the west: the day that was counted and shown comes again.
	u := used(20)
	u.shown = day(19)
	use(&u, day(18))
	testing.expect(t, license_use_days(u) == 20 && !license_use_due(u, day(18), false), "one day back: nothing counted, no reminder")
	use(&u, day(19))
	testing.expect(t, license_use_days(u) == 20 && !license_use_due(u, day(19), false), "that day again: not counted twice, not shown twice")
	use(&u, day(20))
	testing.expect(t, license_use_days(u) == 21 && license_use_due(u, day(20), false), "the day after: as always")
	// Wrong by years, then put right.
	v := used(5)
	use(&v, day(5000))
	testing.expect(t, v.days == 6, "a clock far ahead: that day of use counts once")
	v.shown = day(5000)
	use(&v, day(5))
	testing.expect(t, v.days == 6 && v.day == day(5) && v.shown == day(5) && !license_use_due(v, day(5), true), "put right: today is not counted again and says nothing")
	use(&v, day(6))
	testing.expect(t, v.days == 7 && !license_use_due(v, day(6), false) && license_use_due(v, day(6), true), "the next day counts; it is not silent for years")
	// A first day that is still to come: kept, and nothing before 14 days after it.
	f := license_use_settle({first = day(40)}, day(0))
	testing.expect(t, f.first == day(40), "a first day in the future is kept")
	for d in 0 ..< 54 {
		use(&f, day(d))
		testing.expectf(t, !license_use_due(f, day(d), false), "first day in the future: day %d is quiet", d)
	}
	use(&f, day(54))
	testing.expect(t, license_use_due(f, day(54), false), "and then it is due")
	// No clock.
	testing.expect(t, license_use_settle({}, 0) == {} && license_use_add(u, 0, 60) == u && !license_use_due(u, 0, false), "no date: nothing changes, nothing is due")
	// Moved over and over on one real day: each real day of use at most once back and forth by one.
	w := used(3)
	for _ in 0 ..< 50 {
		use(&w, day(1))
		use(&w, day(2))
	}
	testing.expect(t, license_use_days(w) == 3, "to and fro over one day: nothing added")
}

@(test)
use_file_round_trip :: proc(t: ^testing.T) {
	u := used(15)
	u.shown = day(14)
	text := license_use_text(u)
	testing.expect_value(t, text, "newtpad-license-state 1\nquiet_from 2027-03-01\nlast_reminder 2027-03-15\ndays_used 15\nday 2027-03-15\nday_seconds 300\n")
	testing.expect(t, license_use_parse(text) == u, "read back as written")
	crlf, _ := strings.replace_all(text, "\n", "\r\n", context.temp_allocator)
	testing.expect(t, license_use_parse(crlf) == u, "with CRLF")
	for n in -40000 ..< 1000 {
		d := day(n)
		if got := license_day_number(license_day_date(d)); got != d {testing.expectf(t, false, "day %d comes back as %d", d, got);break}
	}
}

// What versions before this one wrote: the first day and the last reminder are kept.
@(test)
use_older_file :: proc(t: ^testing.T) {
	u := license_use_parse("newtpad-license-state 1\nquiet_from 2027-01-01\nlast_reminder 2027-02-28\n")
	testing.expect(t, u.first == license_day_number({2027, 1, 1}) && u.shown == day(-1) && u.days == 0, "both dates are read, no day was counted")
	use(&u, day(0))
	testing.expect(t, u.first == license_day_number({2027, 1, 1}) && license_use_days(u) == 1 && !license_use_due(u, day(0), false), "the count starts now: never a number that is not true")
	testing.expect(t, license_use_parse("newtpad-license-state 1\nfirst_run 2026-12-14\n") == {}, "first_run of 0.141 is still not read")
}

@(test)
use_damaged_file :: proc(t: ^testing.T) {
	good := license_use_text({first = day(0), shown = day(20), days = 21, day = day(20), seconds = 300})
	// Cut anywhere, or with any byte changed: no crash, and never due before 14 days
	// after the first day in the file, or with more days than there were.
	for cut in 0 ..= len(good) {
		for change in 0 ..< 3 {
			b := transmute([]u8)strings.clone(good, context.temp_allocator)
			if change > 0 {
				if cut == len(good) {continue}
				b[cut] = 0 if change == 1 else '9'
			}
			text := string(b if change > 0 else b[:cut])
			u := license_use_settle(license_use_parse(text), day(21))
			testing.expectf(t, license_use_days(u) <= max(u.day - u.first + 1, 0) && u.seconds <= 300 && u.days >= 0, "cut or changed at %d: %v", cut, u)
			if u.first == day(21) {
				use(&u, day(21))
				testing.expectf(t, !license_use_due(u, day(21), false), "no first day (%d): it starts again", cut)
			}
		}
		free_all(context.temp_allocator)
	}
	for bad in ([]string{"", " ", "days_used", "days_used \n", "days_used -5", "days_used 99999999999999999999", "days_used 1e3", "day_seconds 301", "\x00\x00\x00", "day 2027-02-30"}) {
		testing.expectf(t, license_use_parse(bad) == {}, "%q is nothing", bad)
	}
	// A number too big for its dates.
	u := license_use_parse("quiet_from 2027-02-15\ndays_used 5000\nday 2027-02-20\nday_seconds 300\n")
	testing.expect(t, license_use_days(u) == 6, "not more days than there were")
}

@(test)
use_two_windows :: proc(t: ^testing.T) {
	file: License_Use
	a, b: License_Use
	// Each window reads the file, adds its minute and writes.
	turn :: proc(mine, file: ^License_Use, today: int) {
		mine^ = license_use_add(license_use_settle(license_use_join(mine^, file^), today), today, 60)
		file^ = mine^
	}
	for d in 0 ..< 10 {
		for _ in 0 ..< 4 {
			turn(&a, &file, day(d))
			turn(&b, &file, day(d))
		}
	}
	testing.expect(t, license_use_days(file) == 10 && license_use_days(a) == 10, "two windows on ten days: ten days")
	// The file is deleted, or an old copy comes back, under a window that knows better.
	old := license_use_text(used(3))
	for text in ([]string{"", old}) {
		u := license_use_join(a, license_use_parse(text))
		testing.expect(t, license_use_days(u) == 10 && u.first == day(0), "a file that went back under an open window: nothing is lost or counted again")
	}
	// Another window showed it.
	c := used(16)
	d := c
	d.shown = day(15)
	testing.expect(t, license_use_due(c, day(15), false) && !license_use_due(license_use_join(c, d), day(15), false), "shown in the other window: not here")
	testing.expect(t, license_use_join(d, c).shown == day(15), "a file that did not take the date: this window still knows")
}

@(test)
use_time :: proc(t: ^testing.T) {
	at :: proc(s: f64) -> time.Tick {return time.tick_add({_nsec = 1_000_000_000}, time.Duration(s * f64(time.Second)))}
	// Seconds of use in `total` seconds of frames, with the window in front and an input
	// every so many frames (0: never).
	run :: proc(total, front, input: int) -> int {
		c: License_Use_Clock
		for s in 0 ..= total {license_clock_frame(&c, at(f64(s)), front > 0 && s % front == 0, input > 0 && s % input == 0)}
		return license_clock_seconds(&c)
	}
	testing.expect(t, run(3600, 1, 0) == 0, "open for an hour, or a log that is only followed: nothing")
	testing.expect(t, run(600, 1, 20) == 600, "ten minutes with a turn of the wheel every 20 s: ten minutes")
	testing.expect(t, run(600, 30, 30) == 0, "a click now and then in a window that goes behind again: nothing")
	testing.expect(t, run(600, 0, 1) == 0, "not in front: nothing")
	c: License_Use_Clock
	for s in ([]f64{0, 3000, 3001, 3002}) {license_clock_frame(&c, at(s), true, true)}
	testing.expect(t, license_clock_seconds(&c) == 62, "50 minutes with no input count as one")
	// What is not a whole second stays for the next write.
	c = {}
	for s in ([]f64{0, 0.7}) {license_clock_frame(&c, at(s), true, true)}
	testing.expect(t, license_clock_seconds(&c) == 0, "0.7 s")
	license_clock_written(&c)
	license_clock_frame(&c, at(1.4), true, true)
	testing.expect(t, license_clock_seconds(&c) == 1, "and 0.7 s more: one second")
	license_clock_written(&c)
	testing.expect(t, license_clock_seconds(&c) == 0 && c.used > 0, "written: only the rest is left")
}

// Short visits add up, to the second.
@(test)
use_short_visits :: proc(t: ^testing.T) {
	u := license_use_settle({}, day(0))
	for _ in 0 ..< 5 {u = license_use_add(u, day(0), 55)}
	testing.expect(t, license_use_days(u) == 0 && u.seconds == 275, "5 visits of 55 s: not yet")
	u = license_use_add(u, day(0), 24)
	testing.expect(t, license_use_days(u) == 0, "299 s: not yet")
	u = license_use_add(u, day(0), 1)
	testing.expect(t, license_use_days(u) == 1 && license_use_today(u, day(0)), "300 s: a day of use")
	u = license_use_add(u, day(1), 299)
	testing.expect(t, license_use_days(u) == 1, "the next day starts at 0")
}

@(test)
use_calm :: proc(t: ^testing.T) {
	at :: proc(s: f64) -> time.Tick {return time.tick_add({_nsec = 1_000_000_000}, time.Duration(s * f64(time.Second)))}
	c: License_Use_Clock
	testing.expect(t, !license_clock_calm(&c, at(0)), "nothing happened yet")
	license_clock_frame(&c, at(0), true, true)
	testing.expect(t, !license_clock_calm(&c, at(30)), "the first two minutes: never")
	license_clock_frame(&c, at(200), true, true)
	for s in ([]f64{0, 1, 9.9}) {testing.expectf(t, !license_clock_calm(&c, at(200 + s)), "%v s after a key", s)}
	for s in ([]f64{10, 30, 60}) {testing.expectf(t, license_clock_calm(&c, at(200 + s)), "%v s after a key: calm", s)}
	testing.expect(t, !license_clock_calm(&c, at(261)), "after a minute with nothing: the person can be away")
	c.shown = at(210)
	license_clock_frame(&c, at(7000), true, true)
	testing.expect(t, !license_clock_calm(&c, at(7020)), "shown less than 12 hours ago in this window")
	license_clock_frame(&c, at(50000), true, true)
	testing.expect(t, license_clock_calm(&c, at(50020)), "and after that again")
	license_clock_frame(&c, at(50021), false, false)
	testing.expect(t, !license_clock_calm(&c, at(50022)), "another program is in front")
}
