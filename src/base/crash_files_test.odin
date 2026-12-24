#+build-project-name !product
package base

import "core:fmt"
import "core:strings"
import "core:testing"

@(test)
crash_file_names :: proc(t: ^testing.T) {
	// 2026-12-20 03:04:05 UTC.
	at := i64(license_day_number({2026, 12, 20})) * 86400 + 3 * 3600 + 4 * 60 + 5
	Case :: struct {
		name, stem: string,
		when_:      i64,
		dated:      bool,
	}
	for c in ([]Case {
			{"crash-20261220-030405-1234.txt", "crash-20261220-030405-1234", at, true},
			{"crash-20261220-030405-1234.dmp", "crash-20261220-030405-1234", at, true},
			{"crash-20261220-030405-1234-2.dmp", "crash-20261220-030405-1234-2", at, true},
			{"crash-20261220-030405-4294967295-9.txt", "crash-20261220-030405-4294967295-9", at, true},
			{"crash-839412.dmp", "crash-839412", 0, false},
		}) {
		stem, w, dated, ok := crash_file_parse(c.name)
		testing.expectf(t, ok && stem == c.stem && w == c.when_ && dated == c.dated, "%s -> %q %d %v %v", c.name, stem, w, dated, ok)
	}
	for n in ([]string {
			"", ".txt", "crash-.txt", "crash.txt", "crash-notes.txt", "crash-20261220.log", "crash-839412.dmp.bak", "crash-839412", "my crash-839412.txt",
			"Crash-839412.txt", "crash-20261320-030405-1234.txt", "crash-20261220-250405-1234.txt", "crash-20261220-030405-.txt", "crash-20261220-030405-1234-1.txt",
			"crash-20261220-030405-1234-22.txt", "crash-20261220-030405-12a4.txt", "crash-20261220-030405.txt", "crash-123456789012345678901.txt", "box.txt",
			// Before 0.143 the number was the milliseconds since the PC started.
			"crash-7.dmp", "crash-9999.txt", "crash-0839412.dmp", "crash-839412839412.dmp", "crash-20261220-030405-01234.txt",
			 "crash-20261220-030405-1234.TXT",
		}) {
		_, _, _, ok := crash_file_parse(n)
		testing.expectf(t, !ok, "%q is not ours", n)
	}
}

@(private = "file")
cf_day :: proc(d: int) -> i64 {return i64(license_day_number({2026, 6, 1}) + d) * 86400}

@(private = "file")
cf_name :: proc(d, pid: int, ext: string) -> string {
	n := license_day_number({2026, 6, 1}) + d
	// Days inside June only: the tests use 0 to 29.
	return fmt.tprintf("crash-202606%02d-120000-%d.%s", n - license_day_number({2026, 6, 1}) + 1, pid, ext)
}

@(private = "file")
cf_run :: proc(names: []string, now: i64, mtime: i64 = 0) -> string {
	files := make([]Crash_File, len(names), context.temp_allocator)
	for n, i in names {files[i] = {n, mtime}}
	return strings.join(crash_files_old(files, now), " ", context.temp_allocator)
}

@(test)
crash_files_old_rules :: proc(t: ^testing.T) {
	testing.expect_value(t, cf_run({}, cf_day(100)), "")
	// One report, years old: the newest stays.
	testing.expect_value(t, cf_run({cf_name(0, 1, "txt"), cf_name(0, 1, "dmp")}, cf_day(1000)), "")
	// Two: the older one goes when it is over 30 days old, both of its files.
	two := []string{cf_name(20, 2, "txt"), cf_name(20, 2, "dmp"), cf_name(0, 1, "dmp"), cf_name(0, 1, "txt")}
	testing.expect_value(t, cf_run(two, cf_day(30)), "") // 29.5 days
	testing.expect_value(t, cf_run(two, cf_day(31)), fmt.tprintf("%s %s", cf_name(0, 1, "dmp"), cf_name(0, 1, "txt")))
	// Twelve on one day: ten stay, the two with the lowest names of that second go.
	many := make([dynamic]string, 0, 32, context.temp_allocator)
	for p in 10 ..< 22 {append(&many, cf_name(5, p, "txt"))}
	testing.expect_value(t, cf_run(many[:], cf_day(6)), fmt.tprintf("%s %s", cf_name(5, 11, "txt"), cf_name(5, 10, "txt")))
	// Other files are never named, whatever the count and the age.
	append(&many, "crash-notes.txt", "important.dmp", "crash-20260605-120000-10.txt.bak")
	r := cf_run(many[:], cf_day(900))
	testing.expect(t, !strings.contains(r, "notes") && !strings.contains(r, "important") && !strings.contains(r, ".bak"), r)
	testing.expect_value(t, strings.count(r, "crash-"), 11) // all but the newest
	testing.expect(t, !strings.contains(r, "-21.txt"), "the newest stays")
	// The old form takes its time from the file.
	testing.expect_value(t, cf_run({cf_name(20, 2, "txt"), "crash-77012.dmp"}, cf_day(40), cf_day(0)), "crash-77012.dmp")
	testing.expect_value(t, cf_run({cf_name(20, 2, "txt"), "crash-77012.dmp"}, cf_day(40), cf_day(25)), "")
	// A clock that went back: a report from the future is not old.
	testing.expect_value(t, cf_run({cf_name(29, 3, "txt"), cf_name(28, 2, "txt")}, cf_day(0)), "")
}
