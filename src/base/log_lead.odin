// Layer: base -- THE LEAD OF A LOG LINE: the short parts at its start (the time, the
// level, `[client 1.2.3.4]`, `worker 3`), and where the long last part begins.
//
// ONE PROCEDURE DECIDES IT, log_lead. Field wrap hangs the last part under itself with it
// (fields.odin, Field_Auto_Kind.Log), the lexer finds the level word in any letter case with
// it (lex_log.odin), and the file-type sniffer knows a `key=value` log by it. Each line is
// read for itself, so a file may mix the shapes:
//
//   2026-12-24T10:00:01.166Z WARN  [gateway] text
//   [2026-12-24 10:00:01] [error] [client 1.2.3.4] text
//   2026-12-24 10:00:01 | ERROR | worker 3 | text
//   2026-12-24 10:00:01,123 - orders - ERROR - text
//   time=2026-12-24T10:00:01Z level=error msg="disk is slow" path=/x
//
// A line is a log line only with a time or a level in its lead. Everything else (a stack
// trace, a heading, prose) has no lead, and wraps and colors as before.
//
// Pure, allocation-free, and it reads at most LOG_LEAD_MAX bytes of a line.
package base

import "core:strings"

LOG_LEAD_MAX :: 512
LOG_PART_MAX :: 128 // a part longer than this is text, not a part of the lead

Log_Lead :: struct {
	n:        int, // parts in the lead
	lo, hi:   [FIELD_MAX]i32,
	text:     int, // the last part's first byte; the line's length when there is none
	level_lo: int, // the level word, without its brackets or quotes; -1 = none
	level_hi: int,
	level:    int, // the part that has the level, or -1
	stamp_lo: int, // the time, without `time=`; -1 = none
	stamp_hi: int,
}

LOG_ERROR_LEVELS :: [?]string{"error", "err", "fatal", "ftl", "critical", "crit", "alert", "emerg", "emergency", "severe", "panic"}
LOG_WARN_LEVELS :: [?]string{"warn", "warning", "wrn"}
LOG_OTHER_LEVELS :: [?]string{"info", "inf", "information", "debug", "dbg", "trace", "trc", "notice", "verbose", "vrb"}

log_level_is_error :: proc(w: []u8) -> bool {
	for x in LOG_ERROR_LEVELS {if strings.equal_fold(string(w), x) {return true}}
	return false
}

log_level_is_warning :: proc(w: []u8) -> bool {
	for x in LOG_WARN_LEVELS {if strings.equal_fold(string(w), x) {return true}}
	return false
}

log_is_level :: proc(w: []u8) -> bool {
	if len(w) < 3 || len(w) > 11 {return false}
	if log_level_is_error(w) || log_level_is_warning(w) {return true}
	for x in LOG_OTHER_LEVELS {if strings.equal_fold(string(w), x) {return true}}
	return false
}

// The length of a time at b[0], and whether it has a time of day.
@(private = "file")
ll_stamp :: proc(b: []u8) -> (n: int, clock: bool) {
	if n = lg_scan_iso(b); n > 0 {
		// log4j and Python write the fraction after a comma.
		if n == 19 && n + 3 < len(b) && b[n] == ',' && lg_is_digit(b[n + 1]) && lg_is_digit(b[n + 2]) && lg_is_digit(b[n + 3]) {n += 4}
		return n, n > 10
	}
	// 2026/12/24 10:00:01 (nginx, Go)
	if len(b) >= 19 && b[4] == '/' && b[7] == '/' && b[10] == ' ' && lg_is_digit(b[0]) && lg_is_digit(b[1]) && lg_is_digit(b[2]) && lg_is_digit(b[3]) && lg_is_digit(b[5]) && lg_is_digit(b[6]) && lg_is_digit(b[8]) && lg_is_digit(b[9]) {
		if h := sniff_hms(string(b[11:])); h > 0 {return 11 + h, true}
	}
	if n = sniff_syslog(string(b)); n > 0 {return n, true}
	if n = sniff_hms(string(b)); n > 0 {return n, true}
	return 0, false
}

@(private = "file")
ll_blank :: #force_inline proc(c: u8) -> bool {return c == ' ' || c == '\t'}

@(private = "file")
ll_skip :: proc(b: []u8, i: int) -> int {
	i := i
	for i < len(b) && ll_blank(b[i]) {i += 1}
	return i
}

// The end of the bracket that opens at b[i], brackets inside it included; 0 = none near.
@(private = "file")
ll_bracket :: proc(b: []u8, i: int) -> int {
	deep := 0
	for j in i ..< min(len(b), i + LOG_PART_MAX) {
		if b[j] == '[' {deep += 1}
		if b[j] == ']' {
			deep -= 1
			if deep == 0 {return j + 1}
		}
	}
	return 0
}

// The next ` <sep> ` at or after `i`, within a part's length: where it starts and ends.
@(private = "file")
ll_sep :: proc(b: []u8, i: int, sep: u8) -> (lo, hi: int, ok: bool) {
	for j in i ..< min(len(b), i + LOG_PART_MAX) {
		if b[j] != sep || j == 0 || !ll_blank(b[j - 1]) || (j + 1 < len(b) && !ll_blank(b[j + 1])) {continue}
		lo = j
		for lo > i && ll_blank(b[lo - 1]) {lo -= 1}
		return lo, ll_skip(b, j + 1), true
	}
	return
}

@(private = "file")
ll_part :: proc(L: ^Log_Lead, lo, hi: int) {
	L.lo[L.n], L.hi[L.n] = i32(lo), i32(hi)
	L.n += 1
}

@(private = "file")
ll_level :: proc(L: ^Log_Lead, lo, hi: int) {
	if L.level_lo >= 0 {return}
	L.level_lo, L.level_hi, L.level = lo, hi, L.n
}

// `key=value` at b[i]: the key, the value with its quotes, and the end of the pair.
@(private = "file")
ll_pair :: proc(b: []u8, i: int) -> (key: string, vlo, end: int, ok: bool) {
	j := i
	for j < len(b) && j - i < 40 && (lg_is_word(b[j]) || b[j] == '.' || b[j] == '-' || b[j] == '@') {j += 1}
	if j == i || j >= len(b) || b[j] != '=' {return}
	key, vlo = string(b[i:j]), j + 1
	end = vlo
	if end < len(b) && b[end] == '"' {
		end += 1
		for end < len(b) && b[end] != '"' {end += 2 if b[end] == '\\' else 1}
		end = min(end + 1, len(b))
	} else {
		for end < len(b) && !ll_blank(b[end]) {end += 1}
	}
	return key, vlo, end, true
}

@(private = "file")
ll_key :: proc(key: string, names: ..string) -> bool {
	for n in names {if strings.equal_fold(key, n) {return true}}
	return false
}

// The pairs from b[i]. The lead ends before `msg=`, or behind the time and the level when
// there is no such pair. The level counts wherever it is.
@(private = "file")
ll_pairs :: proc(L: ^Log_Lead, b: []u8, i: int) -> (text: int, ok: bool) {
	p, pairs, found := i, 0, false
	kept, kept_end := L.n, i // the parts up to the last time or level
	open := true // still before `msg=`
	for pairs < FIELD_MAX {
		key, vlo, end, is := ll_pair(b, p)
		if !is {break}
		lo, hi := vlo, end
		if hi - lo >= 2 && b[lo] == '"' && b[hi - 1] == '"' {lo, hi = lo + 1, hi - 1}
		if open && ll_key(key, "msg", "message") {
			open, found = false, true
			kept, kept_end = L.n, p
		}
		next := ll_skip(b, end)
		mark := false
		if ll_key(key, "level", "lvl", "severity", "loglevel", "log.level", "at") && log_is_level(b[lo:hi]) {
			if L.level_lo < 0 {
				ll_level(L, lo, hi)
				if !open {L.level = -1}
			}
			mark = true
		} else if L.stamp_lo < 0 && ll_key(key, "time", "ts", "timestamp", "@timestamp", "t", "date", "datetime") && hi - lo >= 8 && lg_is_digit(b[lo]) {
			L.stamp_lo, L.stamp_hi = lo, hi
			mark = true
		}
		if open && L.n < FIELD_MAX && end - p <= LOG_PART_MAX {
			ll_part(L, p, end)
			if mark {kept, kept_end = L.n, next}
		} else {open = false}
		pairs += 1
		if next >= len(b) {break}
		p = next
	}
	L.n = kept
	text = kept_end
	return text, pairs >= 2 && (L.level_lo >= 0 || L.stamp_lo >= 0) || found && L.level_lo >= 0
}

// The lead of one line (no newline; a CR at its end is not text). `pipes` is how many parts
// a line with ` | ` has in this file: more of them belong to the text.
log_lead :: proc(line: []u8, pipes := FIELD_MAX) -> (L: Log_Lead, ok: bool) {
	b := line
	if len(b) > 0 && b[len(b) - 1] == '\r' {b = b[:len(b) - 1]}
	length := len(b)
	b = b[:min(len(b), LOG_LEAD_MAX)]
	L.level_lo, L.level_hi, L.level, L.stamp_lo, L.stamp_hi = -1, -1, -1, -1, -1
	i, after := 0, 0 // the next part; the end of the last one
	clock := false
	scan: for L.n < FIELD_MAX && i < len(b) {
		c := b[i]
		// --- a separator: the parts are the texts between it from here on
		if L.n > 0 && (c == '|' || c == '-') && i > after && i + 1 < len(b) && ll_blank(b[i + 1]) {
			sep := c
			q := ll_skip(b, i + 1)
			if sep == '-' {
				// `time - name - LEVEL - text`: a dash is common in a text, so only up to the level.
				p, m := q, L.n
				parts: [3][2]int
				for k in 0 ..< len(parts) {
					lo, hi, is := ll_sep(b, p, sep)
					if !is || m + k >= FIELD_MAX {break}
					parts[k] = {p, lo}
					if log_is_level(b[p:lo]) {
						for x in parts[:k] {ll_part(&L, x[0], x[1])}
						ll_level(&L, p, lo)
						ll_part(&L, p, lo)
						q = hi
						break
					}
					p = hi
				}
				i = q
				break scan
			}
			for L.n < min(pipes, FIELD_MAX) {
				lo, hi, is := ll_sep(b, q, sep)
				if !is {break}
				if log_is_level(b[q:lo]) {ll_level(&L, q, lo)}
				ll_part(&L, q, lo)
				q = hi
			}
			i = q
			break scan
		}
		if L.n > 0 && i == after && c != '[' {break} // the parts are words of their own
		// --- the time
		if L.stamp_lo < 0 && (lg_is_digit(c) || (c >= 'A' && c <= 'Z')) && L.n == 0 {
			if n, cl := ll_stamp(b[i:]); n > 0 && (i + n >= len(b) || !lg_is_word(b[i + n])) {
				L.stamp_lo, L.stamp_hi, clock = i, i + n, cl
				ll_part(&L, i, i + n)
				after = i + n
				i = ll_skip(b, after)
				continue
			}
		}
		// --- [a part in brackets]
		if c == '[' {
			e := ll_bracket(b, i)
			if e == 0 {break}
			lo, hi := i + 1, e - 1
			if L.stamp_lo < 0 && L.n == 0 {
				if sniff_bracket_has_time(string(b[lo:hi])) || lg_scan_iso(b[lo:hi]) > 0 {L.stamp_lo, L.stamp_hi, clock = i, e, true}
			}
			// `[error]`, `[core:error]`, `[10:00:01 ERR]`: the last word in it.
			w := hi
			for w > lo && lg_is_word(b[w - 1]) {w -= 1}
			if log_is_level(b[w:hi]) && (w == lo || b[w - 1] == ':' || L.stamp_lo == i) {
				ll_level(&L, w, hi)
				if L.stamp_lo == i {L.stamp_hi = w}
			}
			ll_part(&L, i, e)
			after = e
			if e < len(b) && b[e] == ':' {after = e + 1}
			i = ll_skip(b, after)
			continue
		}
		// --- the level as a word: in any letter case behind a time, in capitals at the start
		if L.level_lo < 0 && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')) {
			e := i
			for e < len(b) && e - i < 12 && lg_is_word(b[e]) {e += 1}
			w := b[i:e]
			ends := e >= len(b) || ll_blank(b[e]) || (b[e] == ':' && (e + 1 >= len(b) || ll_blank(b[e + 1])))
			if ends && log_is_level(w) && (clock || lg_scan_level(b, i) == e - i) {
				ll_level(&L, i, e)
				ll_part(&L, i, e)
				after = e
				if e < len(b) && b[e] == ':' {after = e + 1}
				i = ll_skip(b, after)
				continue
			}
		}
		// --- key=value
		if L.n == 0 || clock {
			had := L
			if t, is := ll_pairs(&L, b, i); is {i = t} else {L = had}
		}
		break
	}
	ok = L.stamp_lo >= 0 || L.level_lo >= 0
	L.text = i if i < len(b) || length == len(b) else length
	return
}

// The lead as a split, for a line of a log (Field_Auto_Kind.Log).
@(private)
log_lead_split :: proc(line: []u8, pipes: int) -> (s: Field_Split, ok: bool) {
	L, is := log_lead(line, pipes)
	if !is || L.n == 0 {return}
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	for k in 0 ..< FIELD_MAX {s.lo[k], s.hi[k], s.role[k] = -1, -1, LANG_ROLE_NONE}
	for k in 0 ..< L.n {s.lo[k], s.hi[k] = L.lo[k], L.hi[k]}
	s.n = u8(L.n)
	// The time and the level next to it share the first row.
	s.header = 2 if L.n >= 2 && L.level == 1 && L.stamp_lo >= 0 && L.stamp_lo < int(L.hi[0]) else 1
	s.msg = i32(L.text) if L.text < len(ln) else -1
	if !fields_breaks(&s, len(ln)) {return {}, false}
	return s, true
}
