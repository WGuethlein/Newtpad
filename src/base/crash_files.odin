// Layer: base -- which old crash reports may go (pure: names and times in, names
// out). A report's dump can hold text from the documents that were open, so
// keeping every one forever is a privacy cost as well as a disk one.
//
// THE RULE: the newest report always stays, however old it is. The others go
// when they are older than CRASH_KEEP_DAYS, or when there are more than
// CRASH_KEEP_MAX of them. A report is its .txt and its .dmp together.
//
// ONLY OUR OWN NAMES. The two forms the crash reporter has ever written, matched
// whole: `crash-YYYYMMDD-HHMMSS-<pid>` with an optional `-2` to `-9`, and the
// `crash-<number>` of versions before 0.143, where the number is the milliseconds
// since the PC started: 10 seconds to 3 years. Anything else in the folder, a note
// of the user's or another program's file, is not looked at twice.
package base

import "core:slice"

CRASH_KEEP_DAYS :: 30
CRASH_KEEP_MAX :: 10

Crash_File :: struct {
	name:  string,
	mtime: i64, // Unix seconds: the time of an old-form name, which says none
}

// The report a file belongs to (its name without the extension) and when the
// crash was, in Unix seconds. `dated`: the name itself says when.
@(optimization_mode = "favor_size")
crash_file_parse :: proc(name: string) -> (stem: string, when_: i64, dated, ok: bool) {
	if len(name) < 5 {return}
	ext := name[len(name) - 4:]
	if ext != ".txt" && ext != ".dmp" {return}
	PRE :: "crash-"
	s := name[:len(name) - 4]
	if len(s) <= len(PRE) || s[:len(PRE)] != PRE {return}
	rest := s[len(PRE):]
	digits :: proc(s: string) -> bool {
		for i in 0 ..< len(s) {if s[i] < '0' || s[i] > '9' {return false}}
		return len(s) > 0
	}
	num :: proc(s: string) -> (n: int) {
		for i in 0 ..< len(s) {n = n * 10 + int(s[i] - '0')}
		return
	}
	if digits(rest) {return s, 0, false, len(rest) >= 5 && len(rest) <= 11 && rest[0] != '0'}
	// YYYYMMDD-HHMMSS-<pid>[-k]
	if len(rest) < 17 || rest[8] != '-' || rest[15] != '-' || !digits(rest[:8]) || !digits(rest[9:15]) {return}
	d := [3]int{num(rest[:4]), num(rest[4:6]), num(rest[6:8])}
	h, m, sec := num(rest[9:11]), num(rest[11:13]), num(rest[13:15])
	if !license_date_valid(d) || h > 23 || m > 59 || sec > 60 {return}
	pid := rest[16:]
	if n := len(pid); n > 2 && pid[n - 2] == '-' {
		if pid[n - 1] < '2' || pid[n - 1] > '9' {return}
		pid = pid[:n - 2]
	}
	if !digits(pid) || len(pid) > 10 || pid[0] == '0' {return}
	return s, i64(license_day_number(d)) * 86400 + i64(h * 3600 + m * 60 + sec), true, true
}

// The names to delete, out of the names in the crash folder. `now` is Unix
// seconds. Allocates the result (and nothing else that is kept).
crash_files_old :: proc(files: []Crash_File, now: i64, allocator := context.temp_allocator) -> []string {
	Report :: struct {
		stem:  string,
		when_: i64,
	}
	reports := make([dynamic]Report, 0, len(files), context.temp_allocator)
	outer: for f in files {
		stem, w, dated, ok := crash_file_parse(f.name)
		if !ok {continue}
		if !dated {w = f.mtime}
		for &r in reports {
			if r.stem == stem {
				r.when_ = max(r.when_, w)
				continue outer
			}
		}
		append(&reports, Report{stem, w})
	}
	// Newest first; two of the same second by name, so the answer has one order.
	slice.sort_by(reports[:], proc(a, b: Report) -> bool {
		return a.when_ > b.when_ if a.when_ != b.when_ else a.stem > b.stem
	})
	out := make([dynamic]string, 0, len(files), allocator)
	for r, i in reports {
		if i == 0 {continue} // the newest
		if i < CRASH_KEEP_MAX && now - r.when_ <= CRASH_KEEP_DAYS * 86400 {continue}
		for f in files {
			if stem, _, _, ok := crash_file_parse(f.name); ok && stem == r.stem {append(&out, f.name)}
		}
	}
	return out[:]
}
