// Layer: base — the log-file pattern lexer.
//
// A log line has no grammar: coloring one means recognizing *patterns* — a
// timestamp, a level word, a quoted string, a bare number — not tokens of a
// language. That makes it entirely line-local: nothing here carries state
// from one line to the next, which is exactly why the log lexer ships first — it proves the span pipeline
// without needing the multi-line state index later lexers require.
package base

// The scanners below are package-private, not file-private: sniff.odin's log
// verdict asks the same questions of a line ("does it start with a timestamp,
// is there a level word"), and two definitions of "a timestamp" would drift --
// the sniffer would call a file a log that the lexer then would not color.
@(private)
lg_is_digit :: #force_inline proc(b: u8) -> bool {return b >= '0' && b <= '9'}

@(private)
lg_is_word :: #force_inline proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || (b >= '0' && b <= '9') || b == '_'
}

// Length of an ISO-8601-ish timestamp starting at line[0], or 0 if none.
// Recognizes YYYY-MM-DD, optionally followed by ('T' or ' ') HH:MM:SS,
// optionally ".fff" fractional seconds, optionally a "Z" or "+HH:MM"/"-HH:MM"
// offset. Deliberately not a full ISO-8601 parser — a pattern lexer only
// needs to recognize the shapes that actually show up in logs, not validate
// them against the spec.
@(private)
lg_scan_iso :: proc(line: []u8) -> int {
	if len(line) < 10 {return 0}
	d := lg_is_digit
	if !(d(line[0]) && d(line[1]) && d(line[2]) && d(line[3]) && line[4] == '-' &&
		d(line[5]) && d(line[6]) && line[7] == '-' && d(line[8]) && d(line[9])) {
		return 0
	}
	n := 10
	if n < len(line) && (line[n] == 'T' || line[n] == ' ') {
		m := n + 1
		if m + 8 <= len(line) &&
			d(line[m]) && d(line[m + 1]) && line[m + 2] == ':' &&
			d(line[m + 3]) && d(line[m + 4]) && line[m + 5] == ':' &&
			d(line[m + 6]) && d(line[m + 7]) {
			n = m + 8
			if n < len(line) && line[n] == '.' {
				k := n + 1
				for k < len(line) && d(line[k]) {k += 1}
				if k > n + 1 {n = k}
			}
			if n < len(line) && (line[n] == 'Z' || line[n] == 'z') {
				n += 1
			} else if n + 5 < len(line) &&
				(line[n] == '+' || line[n] == '-') &&
				d(line[n + 1]) && d(line[n + 2]) && line[n + 3] == ':' &&
				d(line[n + 4]) && d(line[n + 5]) {
				n += 6
			}
		}
	}
	return n
}

// Length of a bracketed timestamp like "[2026-07-25 10:23:45]" starting at
// line[0], or 0 if none. Bounded scan for the closing ']' (at most 64 bytes)
// so a line missing it can't run the match past the line — the same shape
// as the unterminated-quote guard below.
@(private)
lg_scan_bracketed :: proc(line: []u8) -> int {
	if len(line) == 0 || line[0] != '[' {return 0}
	cap := min(len(line), 64)
	saw_digit, saw_sep := false, false
	for j := 1; j < cap; j += 1 {
		b := line[j]
		if b == ']' {
			if saw_digit && saw_sep {return j + 1}
			return 0
		}
		if lg_is_digit(b) {saw_digit = true}
		if b == ':' || b == '-' {saw_sep = true}
	}
	return 0
}

@(private = "file")
LEVEL_WORDS :: []string{"ERROR", "WARNING", "WARN", "INFO", "DEBUG", "TRACE", "FATAL", "CRITICAL"}

// Is `word` (a level token's bytes) one of the error levels, or a warning? A line with an
// ERROR level gets a tint and its word the danger color. In any letter case:
// lex_log says which words are level tokens.
log_word_is_error :: proc(word: []u8) -> bool {return log_level_is_error(word)}

log_word_is_warning :: proc(word: []u8) -> bool {return log_level_is_warning(word)}

// A log line's LEVEL TOKEN: the first level word lex_log finds on it (so a
// word inside a quoted string, or inside a larger word, is not one). ok is true
// when that token is ERROR, FATAL or CRITICAL. One definition, asked by the
// row tint and by the token's color.
log_error_level :: proc(line: []u8) -> (start, n: int, ok: bool) {
	toks: [32]Token
	tn := lex_log(line, toks[:])
	for t in toks[:tn] {
		if t.kind != .Keyword {continue}
		return t.start, t.len, log_word_is_error(line[t.start:t.start + t.len])
	}
	return
}

// Whole-word match of a level keyword at line[i] (line[i] is already known
// uppercase-alpha), or 0 if none. Checks a word-boundary on both sides, so
// "PREINFO" and "ERRORCODE" don't match despite containing "INFO"/"ERROR" as
// substrings. "WARNING" is listed before "WARN" — it is a superstring of
// "WARN", so checking it first lets a genuine "WARNING" consume all 7 bytes
// instead of matching "WARN" and leaving "ING" an orphaned non-token.
@(private)
lg_scan_level :: proc(line: []u8, i: int) -> int {
	if i > 0 && lg_is_word(line[i - 1]) {return 0}
	for w in LEVEL_WORDS {
		wl := len(w)
		if i + wl > len(line) {continue}
		match := true
		for k in 0 ..< wl {
			if line[i + k] != w[k] {
				match = false
				break
			}
		}
		if !match {continue}
		if i + wl < len(line) && lg_is_word(line[i + wl]) {continue} // e.g. ERRORCODE
		return wl
	}
	return 0
}

// Length of a quoted string starting at line[i] (line[i] is '"' or '\''), or
// 0 if the closing quote never appears before the line ends. An unterminated
// quote is simply not a match — never a token whose length would read past
// len(line) — because the scan only ever advances `j` while `j < len(line)`.
@(private = "file")
lg_scan_string :: proc(line: []u8, i: int) -> int {
	q := line[i]
	j := i + 1
	for j < len(line) {
		if line[j] == '\\' && j + 1 < len(line) {
			j += 2
			continue
		}
		if line[j] == q {return j + 1 - i}
		j += 1
	}
	return 0 // unterminated
}

// Length of a bare number starting at line[i] (line[i] is a digit), or 0.
// Accepts one embedded '.' followed by another digit, so "3.14" lexes as one
// token instead of two separated by a Punct gap.
@(private = "file")
lg_scan_number :: proc(line: []u8, i: int) -> int {
	j := i
	saw_dot := false
	for j < len(line) {
		b := line[j]
		if lg_is_digit(b) {
			j += 1
			continue
		}
		if b == '.' && !saw_dot && j + 1 < len(line) && lg_is_digit(line[j + 1]) {
			saw_dot = true
			j += 1
			continue
		}
		break
	}
	return j - i
}

// Pattern-lex one line: a leading timestamp (ISO or bracketed) -> Number, a
// whole-word level -> Keyword, a quoted string -> String, a bare number ->
// Number. No allocation and no state carried between calls — this runs per
// visible row per frame (see program/highlight.odin's highlight_row_spans).
// Stops at `out`'s capacity rather than writing past it; a line producing
// more matches than `out` holds simply loses the tail, which is fine for a
// display-only span list — there is no "the rest of the line is wrong"
// consequence, just fewer colored tokens on an already-pathological line.
lex_log :: proc(line: []u8, out: []Token) -> int {
	n := 0
	i := 0
	// The level of the line's lead, in any letter case (`[error]`, `level=warn`), and a time
	// that is not at the start (`time=...`).
	lead, led := log_lead(line)
	if !led {lead.level_lo, lead.stamp_lo = -1, -1}
	for i < len(line) && n < len(out) {
		b := line[i]

		if i == lead.level_lo {
			out[n] = Token{i, lead.level_hi - i, .Keyword, 0, .None}
			n += 1
			i = lead.level_hi
			continue
		}
		if i == lead.stamp_lo {
			out[n] = Token{i, lead.stamp_hi - i, .Number, 0, .None}
			n += 1
			i = lead.stamp_hi
			continue
		}

		if i == 0 {
			if l := lg_scan_bracketed(line); l > 0 {
				out[n] = Token{0, l, .Number, 0, .None}
				n += 1
				i += l
				continue
			}
			if l := lg_scan_iso(line); l > 0 {
				out[n] = Token{0, l, .Number, 0, .None}
				n += 1
				i += l
				continue
			}
		}

		if b >= 'A' && b <= 'Z' {
			if l := lg_scan_level(line, i); l > 0 {
				out[n] = Token{i, l, .Keyword, 0, .None}
				n += 1
				i += l
				continue
			}
		}

		if b == '"' || b == '\'' {
			if l := lg_scan_string(line, i); l > 0 && i + 1 != lead.level_lo && i + 1 != lead.stamp_lo {
				out[n] = Token{i, l, .String, 0, .None}
				n += 1
				i += l
				continue
			}
			i += 1
			continue
		}

		if lg_is_digit(b) {
			if l := lg_scan_number(line, i); l > 0 {
				out[n] = Token{i, l, .Number, 0, .None}
				n += 1
				i += l
				continue
			}
		}

		i += 1
	}
	return n
}
