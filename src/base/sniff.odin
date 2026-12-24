// Layer: base (pure) -- what kind of text is this? The content sniff behind a
// document's file type (program/filetype.odin), for files whose extension says
// nothing: `.txt`, no extension, `.dat`, `.out` and the other generic ones.
//
// EVERY VERDICT HERE IS A SHAPE A SITE: a bounded
// scan of the head of a file that must not report a confident wrong answer. The
// rules that follow from that, all of them load-bearing:
//
//   - The scan is bounded: at most SNIFF_TYPE_BYTES of the head, at most
//     SNIFF_TYPE_LINES records per verdict. A 10 GB file costs what a 64 KiB one
//     does.
//   - Every verdict needs a minimum amount of supporting evidence, stated as a
//     constant next to the rule, and when the evidence is short the answer is
//     Unknown -- which the program shows as Plain Text. Unknown is always safe;
//     a wrong CSV verdict costs coloring and an offered Ctrl+T, and a wrong
//     Markdown verdict would cost much more (which is why Markdown is never
//     sniffed at all -- see the program side).
//   - A sample that is NOT the whole file and holds too few lines to judge says
//     so (`undecided`) rather than guessing, so the caller can look again when
//     the file grows -- 2026-12-09 audit is the cautionary example: a 4 KB
//     sniff that returned a confident wrong encoding.
//   - Out-of-sample truncation is explicit: when `whole` is false the last
//     partial line is dropped, and a quoted CSV record still open at the end of
//     the sample is dropped with it.
//
// The CSV verdict reads fields through csv_next_field, the grid's own grammar
// (csv.odin): what the sniffer counts as a column is what the grid will draw.
// The log verdict reads timestamps and level words through lex_log's scanners,
// so a file the sniffer calls a log is one the log lexer colors.
package base

import "core:slice"

Sniff_Kind :: enum u8 {
	Unknown,
	Delimited,
	Log,
	Json,
	Xml,
	Html,
	Yaml,
	Ini,
	Shell,
	PowerShell,
	Python,
	Batch,
	JavaScript, // `#!/usr/bin/env node`
}

Sniff_Result :: struct {
	kind:      Sniff_Kind,
	delim:     u8, // Delimited only: ',', '\t', ';', '|'
	cols:      int, // Delimited: the modal field count
	lines:     int, // records (non-blank, non-continuation lines) examined by the verdict
	hits:      int, // records that supported the verdict (the picker shows "hits of lines")
	undecided: bool, // too little evidence AND the sample was not the whole buffer
}

// How much of the head is read, and how many records a verdict examines.
SNIFF_TYPE_BYTES :: 64 * 1024
SNIFF_TYPE_LINES :: 50

// Physical lines kept from the sample. More than SNIFF_TYPE_LINES because a
// quoted CSV record can span several, and blank lines are kept (they can sit
// inside a quoted field).
@(private = "file")
SNIFF_PHYS_MAX :: 512

// Thresholds, each named so the project notes entry and the tests can point at it.
SNIFF_MIN_RECORDS :: 5 // records a non-whole sample needs before any line-based verdict
SNIFF_MIN_RECORDS_WHOLE :: 3 // ...and a whole (small) file
SNIFF_LOG_PCT :: 70 // a log: at least this % of records carry a timestamp or level AT THE LINE START
SNIFF_DELIM_PCT :: 90 // delimited: at least this % of records have exactly the modal field count
SNIFF_ARBITRATE_PCT :: 98 // log vs delimited: delimited wins only at this consistency or above

// sniff_type: the verdict on `head`, the first bytes of a decoded (UTF-8, no BOM)
// buffer. `whole` says head is the entire buffer.
sniff_type :: proc(head: []u8, whole: bool) -> (r: Sniff_Result) {
	if sniff_binaryish(head) {return}

	lines_buf: [SNIFF_PHYS_MAX]string
	L := lines_buf[:sniff_split(head, whole, lines_buf[:])]
	nonblank := 0
	for l in L {if !sniff_blank(l) {nonblank += 1}}

	// 1. Shebang and `@echo off`: unambiguous, one line is enough.
	if k := sniff_first_line(L); k != .Unknown {
		r.kind, r.lines, r.hits = k, 1, 1
		return
	}

	// 2. JSON, by structure over the raw bytes (a minified file is one line).
	if sniff_json(head, whole) {
		r.kind, r.lines, r.hits = .Json, nonblank, nonblank
		return
	}

	// 3. XML / HTML, by the first tag.
	if k := sniff_xml(head, whole); k != .Unknown {
		r.kind, r.lines, r.hits = k, nonblank, nonblank
		return
	}

	// Every rule below judges LINES, and a non-whole sample with few of them --
	// a file of very long lines -- is too little evidence to judge either way.
	if !whole && nonblank < SNIFF_MIN_RECORDS {
		r.lines = nonblank
		r.undecided = true
		return
	}

	// 4. Log and delimited, evaluated together and arbitrated.
	lg := sniff_log(L, whole)
	dl := sniff_delimited(L, whole)
	if dl.kind == .Delimited && lg.kind == .Log {
		if dl.hits * 100 >= SNIFF_ARBITRATE_PCT * dl.lines && dl.cols >= 3 && sniff_ts_is_first_field(L, dl.delim) {
			return dl
		}
		return lg
	}
	if dl.kind == .Delimited {return dl}
	if lg.kind == .Log {return lg}

	// 5. YAML, only with a marker.
	if sniff_yaml(L) {
		r.kind, r.lines, r.hits = .Yaml, nonblank, nonblank
		return
	}

	// 6. INI / TOML.
	if n, ok := sniff_ini(L); ok {
		r.kind, r.lines, r.hits = .Ini, n, n
		return
	}

	// 7. Unknown.
	r.lines = min(nonblank, SNIFF_TYPE_LINES)
	r.undecided = !whole && nonblank < SNIFF_MIN_RECORDS
	return
}

// ---------------------------------------------------------------------------
// The sample

// A NUL anywhere, or more than 1 in 10 bytes a control character other than the
// whitespace ones, and this is not text any sniffer should have an opinion on.
@(private = "file")
sniff_binaryish :: proc(head: []u8) -> bool {
	ctl := 0
	for b in head {
		if b == 0 {return true}
		if b < 0x20 && b != '\t' && b != '\n' && b != '\r' && b != '\f' && b != 0x1b {ctl += 1}
	}
	return ctl * 10 > len(head)
}

// Split into physical lines, '\r' stripped from each (05-05: CRLF breaks a rule
// that keeps it). When the sample is not the whole buffer its last line may be
// cut mid-way, so it is dropped unless the sample ended exactly on a '\n'.
@(private = "file")
sniff_split :: proc(head: []u8, whole: bool, out: []string) -> int {
	n := 0
	s := 0
	for i := 0; i < len(head) && n < len(out); i += 1 {
		if head[i] != '\n' {continue}
		out[n] = sniff_strip_cr(string(head[s:i]))
		n += 1
		s = i + 1
	}
	if whole && s < len(head) && n < len(out) {
		out[n] = sniff_strip_cr(string(head[s:]))
		n += 1
	}
	return n
}

@(private = "file")
sniff_strip_cr :: #force_inline proc(l: string) -> string {
	return l[:len(l) - 1] if len(l) > 0 && l[len(l) - 1] == '\r' else l
}

@(private = "file")
sniff_blank :: proc(l: string) -> bool {
	for i in 0 ..< len(l) {if l[i] != ' ' && l[i] != '\t' {return false}}
	return true
}

@(private = "file")
sniff_trim :: proc(l: string) -> string {
	a, b := 0, len(l)
	for a < b && (l[a] == ' ' || l[a] == '\t') {a += 1}
	for b > a && (l[b - 1] == ' ' || l[b - 1] == '\t') {b -= 1}
	return l[a:b]
}

@(private = "file")
sniff_lower :: #force_inline proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}

@(private = "file")
sniff_prefix_fold :: proc(s, p: string) -> bool {
	if len(s) < len(p) {return false}
	for i in 0 ..< len(p) {if sniff_lower(s[i]) != sniff_lower(p[i]) {return false}}
	return true
}

@(private = "file")
sniff_has_prefix :: #force_inline proc(s, p: string) -> bool {return len(s) >= len(p) && s[:len(p)] == p}

@(private = "file")
sniff_is_alpha :: #force_inline proc(c: u8) -> bool {return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')}

// ---------------------------------------------------------------------------
// 1. Shebang / @echo off

@(private = "file")
sniff_first_line :: proc(L: []string) -> Sniff_Kind {
	if len(L) > 0 && sniff_has_prefix(L[0], "#!") {return sniff_shebang(L[0][2:])}
	for l in L {
		if sniff_blank(l) {continue}
		t := sniff_trim(l)
		if sniff_prefix_fold(t, "@echo off") && (len(t) == 9 || t[9] == ' ' || t[9] == '\t') {return .Batch}
		break
	}
	return .Unknown
}

@(private = "file")
sniff_shebang :: proc(rest: string) -> Sniff_Kind {
	// Tokens of the interpreter line.
	toks: [8]string
	nt := 0
	i := 0
	for i < len(rest) && nt < len(toks) {
		for i < len(rest) && (rest[i] == ' ' || rest[i] == '\t') {i += 1}
		s := i
		for i < len(rest) && rest[i] != ' ' && rest[i] != '\t' {i += 1}
		if i > s {toks[nt] = rest[s:i];nt += 1}
	}
	if nt == 0 {return .Unknown}
	interp := sniff_basename(toks[0])
	if interp == "env" {
		// `env -S bash -e`, `env bash`: the first token that is not an option.
		interp = ""
		for k in 1 ..< nt {
			if len(toks[k]) > 0 && toks[k][0] == '-' {continue}
			interp = sniff_basename(toks[k])
			break
		}
	}
	if len(interp) > 4 && sniff_prefix_fold(interp[len(interp) - 4:], ".exe") {interp = interp[:len(interp) - 4]}
	switch interp {
	case "sh", "bash", "zsh", "ksh", "dash", "ash":
		return .Shell
	case "pwsh", "powershell":
		return .PowerShell
	case "node", "nodejs":
		return .JavaScript
	}
	if sniff_has_prefix(interp, "python") {return .Python}
	return .Unknown
}

@(private = "file")
sniff_basename :: proc(p: string) -> string {
	for i := len(p) - 1; i >= 0; i -= 1 {
		if p[i] == '/' || p[i] == '\\' {return p[i + 1:]}
	}
	return p
}

// ---------------------------------------------------------------------------
// 2. JSON: a bounded structural tokenizer.
//
// Accepts when no grammar error occurs before the sample ends -- either balanced
// (only whitespace after, or a newline-separated run of top-level objects/arrays:
// NDJSON) or, when the sample is not whole, truncated mid-structure. What this
// is for is the REJECTIONS: `[INFO] x` (after `[`, `INFO` is not a value) and
// `[2026-01-01 ...]` (`2026` followed by `-`) are logs, and a first-byte check
// alone -- which is all format_kind_for has -- calls them JSON.

@(private = "file")
SNIFF_JSON_DEPTH :: 256

@(private = "file")
Json_Exp :: enum u8 {Top, After_Top, Value, Value_Or_Close, Key, Key_Or_Close, Colon, Comma_Or_Close}

@(private = "file")
sniff_json :: proc(head: []u8, whole: bool) -> bool {
	stack: [SNIFF_JSON_DEPTH]u8
	depth := 0
	exp := Json_Exp.Top
	saw_nl := false
	i, n := 0, len(head)

	for {
		for i < n && (head[i] == ' ' || head[i] == '\t' || head[i] == '\r' || head[i] == '\n') {
			if head[i] == '\n' {saw_nl = true}
			i += 1
		}
		if i >= n {break}
		c := head[i]

		// Close brackets, wherever one is allowed.
		if (c == '}' && (exp == .Key_Or_Close || exp == .Comma_Or_Close)) || (c == ']' && (exp == .Value_Or_Close || exp == .Comma_Or_Close)) {
			if depth == 0 {return false}
			want := u8('{') if c == '}' else u8('[')
			if stack[depth - 1] != want {return false}
			depth -= 1
			i += 1
			if depth == 0 {exp = .After_Top;saw_nl = false} else {exp = .Comma_Or_Close}
			continue
		}

		switch exp {
		case .Top, .After_Top:
			if c != '{' && c != '[' {return false}
			if exp == .After_Top && !saw_nl {return false} // NDJSON: one value per line
		case .Colon:
			if c != ':' {return false}
			i += 1
			exp = .Value
			continue
		case .Comma_Or_Close:
			if c != ',' {return false}
			i += 1
			exp = .Key if stack[depth - 1] == '{' else .Value
			continue
		case .Key, .Key_Or_Close:
			if c != '"' {return false}
			end, ok, trunc := sniff_json_string(head, i)
			if trunc {return !whole}
			if !ok {return false}
			i = end
			exp = .Colon
			continue
		case .Value, .Value_Or_Close:
		}

		// A value.
		switch {
		case c == '{' || c == '[':
			if depth >= SNIFF_JSON_DEPTH {return false}
			stack[depth] = c
			depth += 1
			i += 1
			exp = .Key_Or_Close if c == '{' else .Value_Or_Close
			continue
		case c == '"':
			end, ok, trunc := sniff_json_string(head, i)
			if trunc {return !whole}
			if !ok {return false}
			i = end
		case c == '-' || (c >= '0' && c <= '9'):
			end, ok, trunc := sniff_json_number(head, i)
			if trunc {return !whole}
			if !ok {return false}
			i = end
		case c == 't' || c == 'f' || c == 'n':
			lit := "true" if c == 't' else ("false" if c == 'f' else "null")
			for k in 0 ..< len(lit) {
				if i + k >= n {return !whole}
				if head[i + k] != lit[k] {return false}
			}
			i += len(lit)
		case:
			return false
		}
		exp = .Comma_Or_Close // depth > 0 here: a top-level value is only ever { or [
	}
	if exp == .Top {return false} // nothing at all
	return depth == 0 && exp == .After_Top || !whole
}

@(private = "file")
sniff_json_string :: proc(head: []u8, i: int) -> (end: int, ok, trunc: bool) {
	j := i + 1
	for j < len(head) {
		c := head[j]
		if c == '\\' {j += 2;continue}
		if c == '"' {return j + 1, true, false}
		if c < 0x20 {return j, false, false} // a raw newline or control byte: not a JSON string
		j += 1
	}
	return j, false, true
}

@(private = "file")
sniff_json_number :: proc(head: []u8, i: int) -> (end: int, ok, trunc: bool) {
	j := i
	n := len(head)
	if head[j] == '-' {j += 1}
	d0 := j
	for j < n && head[j] >= '0' && head[j] <= '9' {j += 1}
	if j == n {return j, false, true}
	if j == d0 {return j, false, false}
	if head[j] == '.' {
		j += 1
		f0 := j
		for j < n && head[j] >= '0' && head[j] <= '9' {j += 1}
		if j == n {return j, false, true}
		if j == f0 {return j, false, false}
	}
	if head[j] == 'e' || head[j] == 'E' {
		j += 1
		if j < n && (head[j] == '+' || head[j] == '-') {j += 1}
		e0 := j
		for j < n && head[j] >= '0' && head[j] <= '9' {j += 1}
		if j == n {return j, false, true}
		if j == e0 {return j, false, false}
	}
	return j, true, false
}

// ---------------------------------------------------------------------------
// 3. XML / HTML

// THE RULE, and it is about the DOCUMENT, not about a tag: a file is markup when
// it declares itself (an `<?xml` prolog or a `<!DOCTYPE`), or when its first tag
// is a ROOT ELEMENT that spans the document --
//
//   (a) an opening tag `<name ...>` (not self-closing) at the start, after any
//       comments and whitespace;
//   (b) followed, past whitespace, by more markup (`<`: a child element, a
//       comment, CDATA, or the root's own close) rather than by text; and
//   (c) when the sample is the whole file, closed: the last `</name>` in it is
//       followed by nothing but whitespace and comments.
//
// `<b>Note</b>: the office is closed` is prose that happens to open with a tag:
// text follows the first tag, so (b) refuses it. It used to be Xml -- the old rule
// asked only for a `</` or `/>` anywhere in the sample, which every inline tag
// supplies. A root named `html` is Html; any other is Xml, the conservative
// direction format_kind_for already takes for an untyped blob of tags.
@(private = "file")
sniff_xml :: proc(head: []u8, whole: bool) -> Sniff_Kind {
	s := string(head)
	i := sniff_skip_markup_space(s, 0)
	if i < 0 || i >= len(s) || s[i] != '<' {return .Unknown}
	rest := s[i:]
	if sniff_prefix_fold(rest, "<!doctype html") {return .Html}
	if sniff_has_prefix(rest, "<?xml") || sniff_prefix_fold(rest, "<!doctype") {return .Xml}
	if len(rest) < 2 || !(sniff_is_alpha(rest[1]) || rest[1] == '_') {return .Unknown}
	// (a) the root's name and the end of its start tag (quoted values skipped, so a
	// `>` inside an attribute does not end it).
	n := 1
	for n < len(rest) && sniff_xml_name_byte(rest[n]) {n += 1}
	name := rest[1:n]
	j := n
	q := u8(0)
	for j < len(rest) {
		c := rest[j]
		if q != 0 {
			if c == q {q = 0}
		} else if c == '"' || c == '\'' {
			q = c
		} else if c == '>' {
			break
		} else if c == '<' {
			return .Unknown // a `<` inside a tag: not markup
		}
		j += 1
	}
	if j >= len(rest) {return .Unknown} // the start tag does not close within the sample
	if rest[j - 1] == '/' {return .Unknown} // self-closing: a single tag is not a document
	// (b) more markup, not text, after the root's start tag.
	k := j + 1
	for k < len(rest) && (rest[k] == ' ' || rest[k] == '\t' || rest[k] == '\r' || rest[k] == '\n') {k += 1}
	if k < len(rest) && rest[k] != '<' {return .Unknown}
	if k >= len(rest) && whole {return .Unknown} // a start tag and nothing else
	// (c) a whole file ends with the root's close.
	if whole {
		close := sniff_last_close(rest, name, k)
		if close < 0 {return .Unknown}
		e := close + len(name)
		for e < len(rest) && (rest[e] == ' ' || rest[e] == '\t') {e += 1}
		if e >= len(rest) || rest[e] != '>' {return .Unknown}
		if t := sniff_skip_markup_space(rest, e + 1); t != len(rest) {return .Unknown}
	}
	if len(name) == 4 && sniff_prefix_fold(name, "html") {return .Html}
	return .Xml
}

// Skip whitespace and complete `<!-- -->` comments from `i`. -1 for a comment
// that does not close within the sample.
@(private = "file")
sniff_skip_markup_space :: proc(s: string, i: int) -> int {
	i := i
	for {
		for i < len(s) && (s[i] == ' ' || s[i] == '\t' || s[i] == '\r' || s[i] == '\n') {i += 1}
		if !sniff_has_prefix(s[i:], "<!--") {return i}
		close := sniff_index(s[i + 4:], "-->")
		if close < 0 {return -1}
		i += 4 + close + 3
	}
}

@(private = "file")
sniff_xml_name_byte :: #force_inline proc(c: u8) -> bool {
	return sniff_is_alpha(c) || lg_is_digit(c) || c == '_' || c == '-' || c == '.' || c == ':'
}

// The LAST `</name` at or after `from` (name compared exactly; HTML's
// case-insensitivity is not worth a second path for a sniff), as the offset of the
// name itself so the caller can check what follows it, or -1.
@(private = "file")
sniff_last_close :: proc(s, name: string, from: int) -> int {
	for i := len(s) - len(name) - 2; i >= from; i -= 1 {
		if s[i] == '<' && s[i + 1] == '/' && s[i + 2:i + 2 + len(name)] == name {return i + 2}
	}
	return -1
}

@(private = "file")
sniff_index :: proc(s, sub: string) -> int {
	if len(sub) == 0 {return 0}
	for i := 0; i + len(sub) <= len(s); i += 1 {
		if s[i] == sub[0] && s[i:i + len(sub)] == sub {return i}
	}
	return -1
}

// ---------------------------------------------------------------------------
// 4a. Log

// Length of a timestamp at column 0 (ISO, ISO after `[`, bracketed, syslog, or a
// bare time of day), or 0.
@(private = "file")
sniff_ts_len :: proc(l: string) -> int {
	b := transmute([]u8)l
	if n := lg_scan_bracketed(b); n > 0 {return n}
	if n := lg_scan_iso(b); n > 0 {return n}
	if len(b) > 1 && b[0] == '[' {
		if n := lg_scan_iso(b[1:]); n > 0 {return n + 1}
	}
	if n := sniff_syslog(l); n > 0 {return n}
	return sniff_hms(l)
}

@(private = "file")
SNIFF_MONTHS := [12]string{"Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"}

// `Mmm dd HH:MM:SS` or `Mmm  d HH:MM:SS`.
@(private)
sniff_syslog :: proc(l: string) -> int {
	if len(l) < 15 {return 0}
	month := false
	for m in SNIFF_MONTHS {if l[:3] == m {month = true;break}}
	if !month || l[3] != ' ' {return 0}
	d := lg_is_digit
	if !((d(l[4]) || l[4] == ' ') && d(l[5]) && l[6] == ' ') {return 0}
	if n := sniff_hms(l[7:]); n > 0 {return 7 + n}
	return 0
}

// `HH:MM:SS`, optionally `.fff` / `,fff`.
@(private)
sniff_hms :: proc(l: string) -> int {
	if len(l) < 8 {return 0}
	d := lg_is_digit
	if !(d(l[0]) && d(l[1]) && l[2] == ':' && d(l[3]) && d(l[4]) && l[5] == ':' && d(l[6]) && d(l[7])) {return 0}
	n := 8
	if n + 1 < len(l) && (l[n] == '.' || l[n] == ',') && d(l[n + 1]) {
		n += 1
		for n < len(l) && d(l[n]) {n += 1}
	}
	return n
}

// A whole-word level at exactly l[i]: lex_log's words, plus FATAL and CRITICAL,
// which the lexer does not color but which mark a log line just as surely.
@(private = "file")
sniff_level_at :: proc(l: string, i: int) -> bool {
	if i >= len(l) || l[i] < 'A' || l[i] > 'Z' {return false}
	b := transmute([]u8)l
	if i > 0 && lg_is_word(b[i - 1]) {return false}
	if lg_scan_level(b, i) > 0 {return true}
	for w in ([]string{"FATAL", "CRITICAL"}) {
		if !sniff_has_prefix(l[i:], w) {continue}
		e := i + len(w)
		if e < len(b) && lg_is_word(b[e]) {continue}
		return true
	}
	return false
}

// Does a bracketed stamp hold a time of day (`[10:00:01]`,
// `[09/Dec/2026:10:00:01 +0000]`) or a date? lg_scan_bracketed alone accepts any
// digits and a separator -- `[1-2]`, `[TODO-7]` -- which is a list, not a log.
@(private)
sniff_bracket_has_time :: proc(inner: string) -> bool {
	for i in 0 ..< len(inner) {
		if lg_is_digit(inner[i]) && i + 5 <= len(inner) && lg_is_digit(inner[i + 1]) && inner[i + 2] == ':' && lg_is_digit(inner[i + 3]) && lg_is_digit(inner[i + 4]) {return true}
		if lg_scan_iso(transmute([]u8)inner[i:]) > 0 {return true}
	}
	return false
}

// A LOG LINE carries its marker at the START OF THE LINE -- the one position every
// log format agrees on, and the one that separates a log from notes that merely
// mention a time or a level word:
//
//   - a DATED stamp at column 0 (ISO, or ISO after `[`), a syslog stamp, or a
//     bracketed stamp holding a time;
//   - a level word at column 0, optionally bracketed: `INFO x`, `[WARN] y`,
//     `ERROR: z`;
//   - a bare time of day `HH:MM:SS` ONLY when a level follows it (`10:00:01 INFO`):
//     alone it is a diary or a meeting note.
//
// What this refuses that the first version accepted: a level word ANYWHERE in the
// first 40 bytes (`- check the ERROR in the tax form` is a to-do item), a bare
// `HH:MM:SS` at column 0 (`09:15:00 standup ran long` is a note), and a bracket of
// digits and a dash (`[1-2] pick up`).
@(private = "file")
sniff_log_line :: proc(l: string) -> bool {
	b := transmute([]u8)l
	if lg_scan_iso(b) > 0 {return true}
	if len(b) > 1 && b[0] == '[' && lg_scan_iso(b[1:]) > 0 {return true}
	if sniff_syslog(l) > 0 {return true}
	if n := lg_scan_bracketed(b); n > 0 && sniff_bracket_has_time(l[1:n - 1]) {return true}
	if sniff_level_at(l, 0) {return true}
	if sniff_log_pairs(b) {return true}
	if len(l) > 1 && (l[0] == '[' || l[0] == '<') && sniff_level_at(l, 1) {return true}
	if n := sniff_hms(l); n > 0 {
		i := n
		for i < len(l) && (l[i] == ' ' || l[i] == '\t' || l[i] == '|' || l[i] == '[' || l[i] == '-') {i += 1}
		if sniff_level_at(l, i) {return true}
	}
	return false
}

// `time=... level=info msg=...`: a time or a level among two pairs or more on one line. A
// settings file has one pair on a line.
@(private = "file")
sniff_log_pairs :: proc(b: []u8) -> bool {
	if len(b) == 0 || lg_is_digit(b[0]) {return false}
	i := 0
	for i < len(b) && i < 40 && (lg_is_word(b[i]) || b[i] == '.' || b[i] == '-' || b[i] == '@') {i += 1}
	if i == 0 || i >= len(b) || b[i] != '=' {return false}
	_, ok := log_lead(b)
	return ok
}

// A stack-trace or wrapped continuation: indented, or a Java `at ` frame. Leaves
// the denominator rather than counting against the verdict.
@(private = "file")
sniff_continuation :: proc(l: string) -> bool {
	return len(l) > 0 && (l[0] == ' ' || l[0] == '\t') || sniff_has_prefix(l, "at ")
}

@(private = "file")
sniff_log :: proc(L: []string, whole: bool) -> (r: Sniff_Result) {
	den, q := 0, 0
	for l in L {
		if den >= SNIFF_TYPE_LINES {break}
		if sniff_blank(l) || sniff_continuation(l) {continue}
		den += 1
		if sniff_log_line(l) {q += 1}
	}
	r.lines, r.hits = den, q
	// At least SNIFF_LOG_PCT of the records, and at least three, carry their marker
	// at the line start (sniff_log_line).
	ok := q >= SNIFF_MIN_RECORDS_WHOLE && q * 100 >= SNIFF_LOG_PCT * den
	// A small whole file: two lines, both log lines, is enough.
	if whole && den >= 2 && q == den {ok = true}
	if ok {r.kind = .Log}
	return
}

// ---------------------------------------------------------------------------
// 4b. Delimited

@(private = "file")
SNIFF_DELIMS := [4]u8{'\t', ',', ';', '|'}

@(private = "file")
SNIFF_FIELD_LENS_MAX :: 2048

@(private = "file")
Delim_Stats :: struct {
	recs:         int, // records counted
	counts:       [SNIFF_TYPE_LINES]int, // fields per record
	k:            int, // modal field count
	exact:        int, // records with exactly k fields
	fields:       int, // total fields
	space_start:  int, // fields whose first byte is a space
	empty_last:   int, // records whose last field is empty
	sentence_end: int, // records ending in . ! ?
	pipe_framed:  int, // records that start AND end with '|'
	lens:         [SNIFF_FIELD_LENS_MAX]int,
	nlens:        int,
	comma_digits: bool, // every ',' in the counted records sits between two digits
	comma_groups: bool, // ...and every one is a THOUSANDS separator: `1,234`, `12,345,678.9`
	md_rule:      int, // records that are a Markdown table's delimiter row: `---|:--:|---`
}

// A thousands separator: a digit before, exactly three digits after, and then
// something that is not a digit (or the end).
@(private = "file")
sniff_comma_is_group :: proc(line: string, i: int) -> bool {
	if !(i > 0 && lg_is_digit(line[i - 1])) {return false}
	for k in 1 ..= 3 {
		if i + k >= len(line) || !lg_is_digit(line[i + k]) {return false}
	}
	return i + 4 >= len(line) || !lg_is_digit(line[i + 4])
}

// `---|---`, `| :-- | --: |`: only pipes, dashes, colons and blanks, with at least
// one pipe and one dash. The second line of every Markdown table, framed or not.
@(private = "file")
sniff_md_rule :: proc(line: string) -> bool {
	pipe, dash := false, false
	for i in 0 ..< len(line) {
		switch line[i] {
		case '|':
			pipe = true
		case '-':
			dash = true
		case ':', ' ', '\t':
		case:
			return false
		}
	}
	return pipe && dash
}

@(private = "file")
sniff_delim_stats :: proc(L: []string, delim: u8, whole: bool, st: ^Delim_Stats) {
	st.comma_digits = true
	st.comma_groups = true
	li := 0
	for li < len(L) && st.recs < SNIFF_TYPE_LINES {
		l := L[li]
		li += 1
		if sniff_blank(l) {continue}
		fields := 0
		in_q := false
		line := l
		last_line := l
		last_empty := false
		truncated := false
		for {
			pos := 0
			first := true
			last: Csv_Field
			for f in csv_next_field(line, delim, &pos, in_q && first) {
				if !(first && in_q) {
					fields += 1
					st.fields += 1
					if f.e > f.s && line[f.s] == ' ' {st.space_start += 1}
					if st.nlens < SNIFF_FIELD_LENS_MAX {st.lens[st.nlens] = f.e - f.s;st.nlens += 1}
				}
				first = false
				last = f
			}
			for i in 0 ..< len(line) {
				if line[i] != ',' {continue}
				if !(i > 0 && lg_is_digit(line[i - 1]) && i + 1 < len(line) && lg_is_digit(line[i + 1])) {st.comma_digits = false}
				if !sniff_comma_is_group(line, i) {st.comma_groups = false}
			}
			if sniff_md_rule(line) {st.md_rule += 1}
			last_line = line
			last_empty = last.e == last.s
			in_q = last.open
			if !in_q {break}
			if li >= len(L) {truncated = true;break}
			line = L[li]
			li += 1
		}
		// A record whose quote is still open where the sample ends continues past
		// it: its field count is unknown, so it is not counted.
		if truncated && !whole {break}
		st.counts[st.recs] = fields
		st.recs += 1
		if last_empty {st.empty_last += 1}
		t := sniff_trim(last_line)
		if len(t) > 0 {
			e := t[len(t) - 1]
			if e == '.' || e == '!' || e == '?' {st.sentence_end += 1}
			if t[0] == '|' && e == '|' {st.pipe_framed += 1}
		}
	}
	// The modal field count; a tie goes to the larger count.
	best, best_n := 0, 0
	for i in 0 ..< st.recs {
		k := st.counts[i]
		c := 0
		for j in 0 ..< st.recs {if st.counts[j] == k {c += 1}}
		if c > best_n || (c == best_n && k > best) {best, best_n = k, c}
	}
	st.k, st.exact = best, best_n
}

// Does `delim` describe this sample? The verdict and every guard, in one place.
@(private = "file")
sniff_delim_ok :: proc(st: ^Delim_Stats, delim: u8, whole: bool) -> bool {
	if st.k < 2 {return false}
	min_recs := SNIFF_MIN_RECORDS_WHOLE if whole else SNIFF_MIN_RECORDS
	if st.recs < min_recs {return false}
	if st.exact * 100 < SNIFF_DELIM_PCT * st.recs {return false}
	if st.counts[0] != st.k {return false} // the first record (the header, usually) has k fields

	// A delimiter that ENDS every line is a terminator, not a separator: `x = 1;`
	// in source code, `item,` in a list. Two fields with the second empty is that.
	if st.k == 2 && st.empty_last * 2 >= st.recs {return false}

	// The prose guard. Prose has commas at a steady-ish rate, so on ',' a k of 2
	// needs perfect consistency, and fields that begin with a space (", and"),
	// run long, or records that end like sentences all say "this is writing".
	// Applied to ';' too -- not in the spec: source code and prose put a space
	// after a semicolon exactly as they do after a comma, and a 2-field
	// `a; b` file is far likelier to be text than an export.
	if delim == ',' || delim == ';' {
		if st.k < 3 && st.exact != st.recs {return false}
		if st.space_start * 4 > st.fields {return false}
		if st.nlens > 0 {
			slice.sort(st.lens[:st.nlens])
			if st.lens[st.nlens / 2] > 40 {return false}
		}
		if st.sentence_end * 10 > st.recs * 3 {return false}
	}
	// Numbers, not fields. A comma that is only ever a thousands separator
	// (`1,234`, `12,345,678`) or, two fields to a line, only ever between digits
	// (`1,5` -- a decimal comma) is part of a number: a list of amounts, not a
	// table. Costs a headerless CSV whose every field is exactly three digits.
	if delim == ',' && (st.comma_groups || (st.k == 2 && st.comma_digits)) {return false}
	// `| a | b |` is a Markdown or ASCII-art table, not pipe-separated values --
	// and so is `a | b` over `---|---`: the delimiter row gives it away, framed or not.
	if delim == '|' && (st.pipe_framed * 2 >= st.recs || st.md_rule > 0) {return false}
	return true
}

@(private = "file")
sniff_delimited :: proc(L: []string, whole: bool) -> (r: Sniff_Result) {
	stats: [len(SNIFF_DELIMS)]Delim_Stats
	ok: [len(SNIFF_DELIMS)]bool
	for d, i in SNIFF_DELIMS {
		sniff_delim_stats(L, d, whole, &stats[i])
		ok[i] = sniff_delim_ok(&stats[i], d, whole)
	}
	// EU spreadsheet exports: `1,5;2,3` is consistent on both delimiters. When
	// every comma is a decimal comma, the semicolon is the separator.
	if ok[1] && ok[2] && stats[1].comma_digits {ok[1] = false}

	best := -1
	for i in 0 ..< len(SNIFF_DELIMS) {
		if !ok[i] {continue}
		if best < 0 {best = i;continue}
		a, b := &stats[i], &stats[best]
		// Higher consistency, then more fields; the earlier candidate (tab before
		// comma) keeps a tie.
		ca, cb := a.exact * b.recs, b.exact * a.recs
		if ca > cb || (ca == cb && a.k > b.k) {best = i}
	}
	if best < 0 {return}
	st := &stats[best]
	r.kind = .Delimited
	r.delim = SNIFF_DELIMS[best]
	r.cols = st.k
	r.lines = st.recs
	r.hits = st.exact
	return
}

// The sensor-CSV shape `2026-01-01 10:00,temp,42`: the timestamp is a whole field,
// directly followed by the delimiter. The scanners stop at the date when the time
// has no seconds, so what may sit between the recognized stamp and the delimiter
// is more of a time -- digits and `:.+-TZ ` -- but never a trailing space:
// `2026-01-01 10:00:01 | INFO | x` is a log that happens to use pipes.
// True when at least 90% of the timestamped records are that shape.
@(private = "file")
sniff_ts_is_first_field :: proc(L: []string, delim: u8) -> bool {
	stamped, whole_field := 0, 0
	seen := 0
	for l in L {
		if seen >= SNIFF_TYPE_LINES {break}
		if sniff_blank(l) {continue}
		seen += 1
		n := sniff_ts_len(l)
		if n == 0 {continue}
		stamped += 1
		d := n
		for d < len(l) && l[d] != delim {
			c := l[d]
			if !(lg_is_digit(c) || c == ':' || c == '.' || c == '+' || c == '-' || c == 'T' || c == 'Z' || c == 'z' || c == ' ') {break}
			d += 1
		}
		if d < len(l) && l[d] == delim && l[d - 1] != ' ' {whole_field += 1}
	}
	return stamped > 0 && whole_field * 10 >= stamped * 9
}

// ---------------------------------------------------------------------------
// 5. YAML

// `key:` / `key: value` / `- item`, the two shapes a YAML document is built from.
@(private = "file")
sniff_yaml_like :: proc(l: string) -> bool {
	t := sniff_trim(l)
	if sniff_has_prefix(t, "- ") || t == "-" {return true}
	if len(t) == 0 || !(sniff_is_alpha(t[0]) || t[0] == '_') {return false}
	for i in 1 ..< len(t) {
		c := t[i]
		if c == ':' {return i + 1 == len(t) || t[i + 1] == ' ' || t[i + 1] == '\t'}
		if !(sniff_is_alpha(c) || lg_is_digit(c) || c == '_' || c == '.' || c == '-') {return false}
	}
	return false
}

@(private = "file")
sniff_yaml_comment :: proc(l: string) -> bool {
	t := sniff_trim(l)
	return len(t) > 0 && t[0] == '#'
}

// Only with a marker: a `%YAML` directive or a `---` document start, or the
// Kubernetes manifest head (`apiVersion:` with a `kind:` close by), then at
// least two YAML-shaped lines in the next ten. Without a marker YAML is
// indistinguishable from `Note: ...` prose and e-mail headers.
//
// And one refusal the marker needs: Markdown with front matter (`---`, a few
// keys, `---`, then prose) also starts with `---`. When a second `---` closes
// the block and what follows it is mostly not YAML-shaped, it is not YAML.
@(private = "file")
@(optimization_mode = "favor_size")
sniff_yaml :: proc(L: []string) -> bool {
	i := 0
	for i < len(L) && (sniff_blank(L[i]) || sniff_yaml_comment(L[i])) {i += 1}
	if i >= len(L) {return false}
	head := sniff_trim(L[i])
	k8s := false
	if sniff_has_prefix(head, "%YAML") || head == "---" || sniff_has_prefix(head, "--- ") {
		i += 1
	} else if sniff_has_prefix(head, "apiVersion:") {
		k8s = true
	} else {
		return false
	}
	like, seen, kind := 0, 0, false
	j := i
	for j < len(L) && seen < 10 {
		l := L[j]
		j += 1
		if sniff_blank(l) {continue}
		seen += 1
		if sniff_yaml_like(l) {like += 1}
		if sniff_has_prefix(l, "kind:") {kind = true}
	}
	if like < 2 {return false}
	if k8s && !kind {return false}

	// Front-matter guard.
	for j = i; j < len(L); j += 1 {
		t := sniff_trim(L[j])
		if t != "---" && t != "..." {continue}
		post, post_like := 0, 0
		for m := j + 1; m < len(L) && post < 10; m += 1 {
			if sniff_blank(L[m]) || sniff_trim(L[m]) == "---" {continue}
			post += 1
			if sniff_yaml_like(L[m]) {post_like += 1}
		}
		if post >= 3 && post_like * 2 < post {return false}
		break
	}
	return true
}

// ---------------------------------------------------------------------------
// 6. INI / TOML

@(private = "file")
sniff_ini_section :: proc(l: string) -> bool {
	t := sniff_trim(l)
	if len(t) < 3 || t[0] != '[' || t[len(t) - 1] != ']' {return false}
	inner := t[1:len(t) - 1]
	if len(inner) >= 2 && inner[0] == '[' && inner[len(inner) - 1] == ']' {inner = inner[1:len(inner) - 1]} // TOML [[array]]
	if len(inner) == 0 {return false}
	for i in 0 ..< len(inner) {if inner[i] == ']' || inner[i] == '[' {return false}}
	return true
}

@(private = "file")
sniff_ini_comment :: proc(l: string) -> bool {
	t := sniff_trim(l)
	return len(t) > 0 && (t[0] == ';' || t[0] == '#')
}

@(private = "file")
sniff_ini_kv :: proc(l: string) -> bool {
	t := sniff_trim(l)
	eq := -1
	for i in 0 ..< len(t) {if t[i] == '=' {eq = i;break}}
	if eq <= 0 {return false}
	key := sniff_trim(t[:eq])
	if len(key) == 0 {return false}
	for i in 0 ..< len(key) {
		c := key[i]
		if !(sniff_is_alpha(c) || lg_is_digit(c) || c == '_' || c == '.' || c == '-' || c == ' ' || c == '"') {return false}
	}
	return true
}

// The first content line is a `[section]` (with nothing after the `]`, which is
// what keeps `[INFO] started` out), and at least 60% of the following content
// lines are `key = value` or another section, with at least 3 such lines.
@(private = "file")
@(optimization_mode = "favor_size")
sniff_ini :: proc(L: []string) -> (hits: int, ok: bool) {
	i := 0
	for i < len(L) && (sniff_blank(L[i]) || sniff_ini_comment(L[i])) {i += 1}
	if i >= len(L) || !sniff_ini_section(L[i]) {return}
	den, good := 0, 0
	for j := i + 1; j < len(L) && den < SNIFF_TYPE_LINES; j += 1 {
		if sniff_blank(L[j]) || sniff_ini_comment(L[j]) {continue}
		den += 1
		if sniff_ini_kv(L[j]) || sniff_ini_section(L[j]) {good += 1}
	}
	return good + 1, good >= 3 && good * 100 >= 60 * den
}

// ---------------------------------------------------------------------------
// 8. Markdown -- NOT part of sniff_type, and asked at one event only.
//
// sniff_type never says Markdown (the header says why: a wrong verdict costs far
// more than a wrong CSV). The ONE caller is the program's paste into an empty,
// untitled, never-typed tab, and only after sniff_type said
// Unknown. Even there one mark is not enough: `# note` is a shell comment, a
// `- ` line is a note, `[x](y)` is a regex. It takes SNIFF_MD_MIN_MARKS DISTINCT
// kinds of strong mark -- a heading AND a list, a fence AND a link -- because
// prose that is not Markdown seldom carries two of them by accident.
//
// What each kind needs, conservative throughout (a miss is Plain Text, which is
// what it was before; a false hit re-types someone's paste):
//   - Heading: `#`..`######`, a blank, then text, at most 3 spaces in.
//   - Fence: a ``` or ~~~ run of 3+ that a later run of the same char, at least
//     as long, CLOSES. Lines inside a fence give no other mark (a `#` in a code
//     block is a comment), and an unclosed fence gives none.
//   - List: two or more CONSECUTIVE items (`- `, `* `, `+ `, `1. `, `1) `), at
//     most 3 spaces in. An item whose text is `key: value` is not counted: that
//     is YAML (`- name: install`), not a list.
//   - Link: `[text](target)`, on a line not starting with `#` (so `# see
//     [docs](url)` in a script is not two marks on one line), the target without
//     blanks and shaped like an address: a `/`, `.`, `#` or `:` in it and no `|`.
//     The corpus caught `[a-z](foo|bar)` (a regex) and `# see [x](y)` (a
//     trailing shell comment) counting without that.
//   - Table: a line with a `|` over a delimiter row (sniff_md_rule).
//   - Front matter: `---` on line 1, closed by `---`/`...` within 40 lines, with
//     a `key: value` line between.
// And one veto: text where `key: value` lines at column 0 outside front matter
// are 3 or more and at least 30% of the lines is a YAML or config snippet with
// comments, whatever marks it carries.
Md_Mark :: enum u8 {
	Heading,
	Fence,
	List,
	Link,
	Table,
	Front_Matter,
}
Md_Marks :: bit_set[Md_Mark]

SNIFF_MD_MIN_MARKS :: 2 // distinct strong marks a paste needs to be called Markdown
@(private = "file")
SNIFF_MD_FM_LINES :: 40 // front matter closes within this many lines
@(private = "file")
SNIFF_MD_KV_VETO_PCT :: 30

sniff_markdown :: proc(head: []u8, whole: bool) -> (marks: Md_Marks) {
	if sniff_binaryish(head) {return}
	lines_buf: [SNIFF_PHYS_MAX]string
	L := lines_buf[:sniff_split(head, whole, lines_buf[:])]

	start := 0
	if len(L) > 0 && sniff_trim(L[0]) == "---" {
		for j in 1 ..< min(len(L), SNIFF_MD_FM_LINES + 1) {
			t := sniff_trim(L[j])
			if t != "---" && t != "..." {continue}
			for k in 1 ..< j {
				if sniff_yaml_like(L[k]) {
					marks += {.Front_Matter}
					start = j + 1
					break
				}
			}
			break
		}
	}

	content, kv := 0, 0
	run := 0 // consecutive list items so far
	fence_ch: u8
	fence_n := 0 // open fence run length; 0 = not in a fence
	for i := start; i < len(L); i += 1 {
		l := L[i]
		if sniff_blank(l) {
			run = 0
			continue
		}
		content += 1
		ind := 0
		for ind < len(l) && l[ind] == ' ' {ind += 1}
		t := l[ind:]
		// Fences first: inside one nothing else counts.
		if ind <= 3 && len(t) >= 3 && (t[0] == '`' || t[0] == '~') {
			c := t[0]
			n := 0
			for n < len(t) && t[n] == c {n += 1}
			if n >= 3 {
				if fence_n == 0 {
					fence_ch, fence_n = c, n
					run = 0
					continue
				}
				if c == fence_ch && n >= fence_n && sniff_blank(t[n:]) {
					marks += {.Fence}
					fence_n = 0
					continue
				}
			}
		}
		if fence_n > 0 {continue}
		if ind == 0 && sniff_yaml_like(l) && !sniff_has_prefix(l, "- ") {kv += 1}
		if ind <= 3 && sniff_md_heading(t) {marks += {.Heading}}
		if ind <= 3 && sniff_md_item(t) {
			run += 1
			if run >= 2 {marks += {.List}}
		} else {
			run = 0
		}
		if len(t) > 0 && t[0] != '#' && sniff_md_link(t) {marks += {.Link}}
		if i + 1 < len(L) && !sniff_md_rule(sniff_trim(l)) && sniff_index(l, "|") >= 0 && sniff_md_rule(sniff_trim(L[i + 1])) {
			marks += {.Table}
		}
	}
	if kv >= 3 && kv * 100 >= SNIFF_MD_KV_VETO_PCT * content {return {}}
	return
}

// `## Title`: 1-6 `#`, a blank, then something that is not blank.
@(private = "file")
sniff_md_heading :: proc(t: string) -> bool {
	n := 0
	for n < len(t) && t[n] == '#' {n += 1}
	if n < 1 || n > 6 || n >= len(t) || (t[n] != ' ' && t[n] != '\t') {return false}
	return !sniff_blank(t[n:])
}

// `- x`, `* x`, `+ x`, `12. x`, `3) x` -- with text, and not `key: value`.
@(private = "file")
sniff_md_item :: proc(t: string) -> bool {
	rest: string
	switch {
	case len(t) >= 2 && (t[0] == '-' || t[0] == '*' || t[0] == '+') && t[1] == ' ':
		rest = t[2:]
	case:
		n := 0
		for n < len(t) && n < 9 && lg_is_digit(t[n]) {n += 1}
		if n == 0 || n + 1 >= len(t) || (t[n] != '.' && t[n] != ')') || t[n + 1] != ' ' {return false}
		rest = t[n + 2:]
	}
	return !sniff_blank(rest) && !sniff_yaml_like(rest)
}

// `[text](target)` anywhere on the line: text not empty, target an address (see
// the section header).
@(private = "file")
sniff_md_link :: proc(t: string) -> bool {
	for i := 0; i < len(t); i += 1 {
		if t[i] != '[' {continue}
		j := i + 1
		for j < len(t) && t[j] != ']' && t[j] != '[' {j += 1}
		if j >= len(t) || t[j] != ']' || j == i + 1 {continue}
		if j + 1 >= len(t) || t[j + 1] != '(' {continue}
		k := j + 2
		addr, alt := false, false
		for k < len(t) && t[k] != ')' && t[k] != ' ' && t[k] != '\t' {
			switch t[k] {
			case '/', '.', '#', ':':
				addr = true
			case '|':
				alt = true
			}
			k += 1
		}
		if k < len(t) && t[k] == ')' && k > j + 2 && addr && !alt {return true}
	}
	return false
}
