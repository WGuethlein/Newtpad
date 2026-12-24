// Layer: base -- FIELD SPLITS for field wrap (the design notes, the project notes): where a log line's structured
// fields begin, so the editor can break its visual rows at them with a hanging
// indent. Pure, budgeted, allocation-free.
//
// A split is a set of BYTE OFFSETS into one logical line. Nothing is inserted:
// the program's one row producer (wrap_row_end) ends a row at the next break the
// way it ends one at a word-wrap point, so every consumer of rows -- draw,
// hit-test, caret, selection, copy, gutter, scroll -- follows with no edit.
//
// NEVER PARTIAL (the project notes, Shape A). A split that ran out of budget,
// or whose captures are out of order, is no split at all: the line word-wraps.
// A partial split would file the later fields into "the message" with
// confidence, which is the confident wrong answer this codebase keeps meeting.
package base

import "base:intrinsics"
import fmt "src:say"
import "core:slice"
import "core:strings"

FIELD_MAX :: PAT_MAX_GROUPS // 9 fields, + the message
FIELD_SPLIT_STEPS :: LANG_ROW_STEPS // one budget per line, the same as a row's coloring

Field_Split :: struct {
	n:      u8, // fields found
	header: u8, // fields 0..header-1 sit on the first row
	indent: u8, // the definition's hang in cells; 0 = the caller's default
	lo, hi: [FIELD_MAX]i32, // field k's bytes, relative to the line; -1 = absent
	msg:    i32, // the message's first byte, or -1 (none / empty)
	role:   [FIELD_MAX]u8, // LANG_ROLE_NONE / LANG_ROLE_LEVEL / an fg index
	breaks: [FIELD_MAX + 1]i32, // ascending break offsets (fields_breaks)
	nb:     u8,
}

// A field is present when it has bytes: a group that took no part in the match
// is {-1, -1}, and an empty capture breaks nothing either.
field_present :: #force_inline proc(s: ^Field_Split, k: int) -> bool {
	return k < int(s.n) && s.lo[k] >= 0 && s.hi[k] > s.lo[k]
}

// Fill breaks/nb from lo/msg/header, and validate. `line_len` is the line's
// length WITHOUT its newline and without a trailing CR. ok=false -- no split --
// when a present field is out of order or overlaps the one before it, or runs
// past the line: the caller must then word-wrap the line, never use a partial.
//
// A break is the first byte of each present field at index >= header, and the
// message's first byte when it is strictly inside the line. A break at 0 or
// equal to the previous one is dropped. The bytes between fields are
// delimiters and stay on the row before the break.
fields_breaks :: proc(s: ^Field_Split, line_len: int) -> (ok: bool) {
	s.nb = 0
	prev_hi := i32(0)
	for k in 0 ..< int(s.n) {
		if !field_present(s, k) {continue}
		if s.lo[k] < prev_hi || int(s.hi[k]) > line_len {return false}
		prev_hi = s.hi[k]
	}
	if s.msg >= 0 && (s.msg < prev_hi || int(s.msg) > line_len) {return false}
	last := i32(0)
	add :: proc(s: ^Field_Split, b: i32, last: ^i32) {
		if b <= 0 || b <= last^ {return}
		s.breaks[s.nb] = b
		s.nb += 1
		last^ = b
	}
	for k in int(s.header) ..< int(s.n) {
		if field_present(s, k) {add(s, s.lo[k], &last)}
	}
	if s.msg > 0 && int(s.msg) < line_len {add(s, s.msg, &last)}
	return true
}

// The capture trimmed of blanks and ONE enclosing pair of <>, [], (), "" or
// '' -- the lookup key of an `@level` field, so `<debug>` finds `debug`.
@(optimization_mode = "favor_size")
field_level_key :: #force_no_inline proc(b: []u8) -> []u8 {
	s := b
	for len(s) > 0 && (s[0] == ' ' || s[0] == '\t') {s = s[1:]}
	for len(s) > 0 && (s[len(s) - 1] == ' ' || s[len(s) - 1] == '\t' || s[len(s) - 1] == '\r') {s = s[:len(s) - 1]}
	if len(s) >= 2 {
		o, c := s[0], s[len(s) - 1]
		if (o == '<' && c == '>') || (o == '[' && c == ']') || (o == '(' && c == ')') || (o == '"' && c == '"') || (o == '\'' && c == '\'') {
			s = s[1:len(s) - 1]
		}
	}
	return s
}

// A definition's [fields] split of one line (no newline; a trailing CR is
// trimmed). `steps` is the caller's counter, normally zeroed per line; the
// budget is FIELD_SPLIT_STEPS on top of it. Out of steps is NO split (never a
// partial one) and is counted on the definition's own budget_hits / hot_rule
// (LANG_HOT_FIELDS), so the program's existing notice names [fields]' line.
lang_fields_split :: proc(d: ^Lang_Def, line: []u8, steps: ^int) -> (s: Field_Split, ok: bool) {
	if d == nil || !d.has_fields || d.fields == nil {return}
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	caps: Pat_Caps
	end, matched, oos := pat_match(d.fields, ln, 0, &d.word, steps, steps^ + FIELD_SPLIT_STEPS, &caps)
	if oos {
		intrinsics.atomic_add(&d.budget_hits, 1)
		intrinsics.atomic_store(&d.hot_rule, LANG_HOT_FIELDS)
		return {}, false
	}
	if !matched {return {}, false}
	s.n = d.fields.groups
	s.header = min(d.field_header, s.n)
	s.indent = d.field_indent
	for k in 0 ..< FIELD_MAX {s.lo[k], s.hi[k] = -1, -1}
	for k in 0 ..< int(s.n) {
		s.lo[k], s.hi[k] = caps[k + 1][0], caps[k + 1][1]
		s.role[k] = d.field_roles[k]
		if s.role[k] == LANG_ROLE_LEVEL {
			// `@level`: the capture, trimmed of one enclosing pair, looked up in
			// [levels] (case-insensitively, as [levels] is). Not found = uncolored.
			s.role[k] = LANG_ROLE_NONE
			if field_present(&s, k) {
				key := string(field_level_key(ln[s.lo[k]:s.hi[k]]))
				for &lv in d.levels {
					if strings.equal_fold(lv.word, key) {s.role[k] = lv.role;break}
				}
			}
		}
	}
	s.msg = i32(end) if end < len(ln) else -1
	if !fields_breaks(&s, len(ln)) {return {}, false}
	return s, true
}

// [[sample]] fields = [...]: split each sample line with [fields] and WARN on a
// mismatch, like the color expectations (a sample is documentation that can
// rot). "" = the field is absent.
lang_check_field_samples :: proc(d: ^Lang_Def, warns: ^[dynamic]Lang_Error) -> (failed: int) {
	for &smp in d.samples {
		if smp.fields == nil {continue}
		line := transmute([]u8)smp.text
		steps := 0
		s, ok := lang_fields_split(d, line, &steps)
		if !ok {
			append(warns, Lang_Error{smp.line, "sample: [fields] does not split this line"})
			failed += 1
			continue
		}
		for want, k in smp.fields {
			got := ""
			if field_present(&s, k) {got = smp.text[s.lo[k]:s.hi[k]]}
			if k >= int(s.n) || got != want {
				append(warns, Lang_Error{smp.line, strings.concatenate({"sample: field ", fmt.tprintf("%d", k + 1), " is \"", got, "\", expected \"", want, "\""}, context.temp_allocator)})
				failed += 1
				break
			}
		}
		if len(smp.fields) != int(s.n) {
			append(warns, Lang_Error{smp.line, fmt.tprintf("sample: fields lists %d entries, the pattern has %d", len(smp.fields), s.n)})
			failed += 1
		}
	}
	return
}

// --- the automatic fallback ----------------------------------------
// (F1's hard-coded angle-comma splitter is gone: the vendor format is now the
// built-in angle-field-log definition's [fields].)
//
// For a Plain or Log document no definition claims: look at the head the way the
// sniffer does and say "these lines have N leading fields" only when the lines
// AGREE. Anything less is None, and the status bar says "no fields found"
// (Shape A honest: a guess is never a split).

Field_Auto_Kind :: enum u8 {None, Bracketed, Tab, Pipe, Log} // Log: each line for itself (log_lead)

Field_Auto :: struct {
	kind:   Field_Auto_Kind,
	open:   u8, // Bracketed: '<' '[' or '"'
	sep:    u8, // Bracketed: ',' ';' or ' '
	count:  int, // structured fields before the message (the modal count)
	header: int, // fields on the first row
	lead:   int, // bytes before the last part, in nine of ten sampled lines (fields_columns)
}

// Does the last part hang under its own start in rows of `cols` cells? Only while what
// stands before it leaves it half of the row. In a narrower window each part has a row of
// its own. One answer for the whole file, so that its lines do not change shape one by one.
fields_columns :: proc(a: Field_Auto, cols: int) -> bool {return a.lead > 0 && a.lead * 2 <= cols}

FIELD_AUTO_LINES :: 50 // the sniffer's record count
FIELD_AUTO_MIN :: 5 // fewer sampled lines than this decides nothing
FIELD_AUTO_PCT :: 90 // the share of sampled lines that must agree
FIELD_LOG_PCT :: 50 // ...and that must be log lines, in any mix of shapes
FIELD_AUTO_TOKEN_MAX :: 512 // a bracketed token's closer must come within this

@(private = "file")
auto_close :: proc(open: u8) -> u8 {
	switch open {
	case '<':
		return '>'
	case '[':
		return ']'
	case '"':
		return '"'
	}
	return 0
}

// Bracketed tokens from column 0: lo/hi of each, and `after` = where the text
// after the k-th token's separator begins. `sep` 0 = take it from the line.
@(private = "file")
Auto_Toks :: struct {
	n:     int,
	lo:    [FIELD_MAX]int,
	hi:    [FIELD_MAX]int,
	after: [FIELD_MAX]int,
	open:  u8,
	sep:   u8,
}

@(private = "file")
auto_bracket_scan :: proc(ln: []u8, want_open, want_sep: u8) -> (t: Auto_Toks) {
	if len(ln) == 0 {return}
	open := ln[0]
	if want_open != 0 && open != want_open {return}
	close := auto_close(open)
	if close == 0 {return}
	t.open, t.sep = open, want_sep
	i := 0
	for t.n < FIELD_MAX && i < len(ln) && ln[i] == open {
		j := i + 1
		lim := min(len(ln), i + FIELD_AUTO_TOKEN_MAX)
		for j < lim && ln[j] != close && (open == close || ln[j] != open) {j += 1}
		if j >= lim || ln[j] != close {break} // unclosed or nested: not a token
		t.lo[t.n], t.hi[t.n] = i, j + 1
		k := j + 1
		// The separator: `sep`, optionally with spaces around it; for ' ' at
		// least one space.
		s := k
		for s < len(ln) && ln[s] == ' ' {s += 1}
		if t.sep == 0 {
			if s < len(ln) && (ln[s] == ',' || ln[s] == ';') {t.sep = ln[s]} else if s > k {t.sep = ' '}
		}
		joined := false
		if t.sep == ' ' {
			joined = s > k
		} else if t.sep != 0 && s < len(ln) && ln[s] == t.sep {
			s += 1
			for s < len(ln) && ln[s] == ' ' {s += 1}
			joined = true
		}
		t.after[t.n] = s if joined else k
		t.n += 1
		if !joined {break}
		i = s
	}
	return
}

@(private = "file")
auto_count_sep :: proc(ln: []u8, kind: Field_Auto_Kind) -> int {
	n := 0
	if kind == .Tab {
		for b in ln {if b == '\t' {n += 1}}
		return n
	}
	for i := 0; i + 3 <= len(ln); i += 1 {
		if ln[i] == ' ' && ln[i + 1] == '|' && ln[i + 2] == ' ' {n += 1;i += 2}
	}
	return n
}

// The k-th separator's [start, end) for Tab / Pipe, or (-1, -1).
@(private = "file")
auto_nth_sep :: proc(ln: []u8, kind: Field_Auto_Kind, k: int) -> (int, int) {
	seen := 0
	for i := 0; i < len(ln); i += 1 {
		if kind == .Tab {
			if ln[i] == '\t' {
				if seen == k {return i, i + 1}
				seen += 1
			}
		} else if i + 3 <= len(ln) && ln[i] == ' ' && ln[i + 1] == '|' && ln[i + 2] == ' ' {
			if seen == k {return i, i + 3}
			seen += 1
			i += 2
		}
	}
	return -1, -1
}

@(private = "file")
auto_is_level :: proc(field: []u8) -> bool {return log_is_level(field_level_key(field))}

@(private = "file")
auto_is_stamp :: proc(field: []u8) -> bool {
	if lg_scan_bracketed(field) > 0 {return true}
	return lg_scan_iso(field_level_key(field)) > 0
}

// The sampled lines: non-blank, not indented, not an `at ` continuation; a
// partial last line of a cut head is dropped. CR trimmed.
@(private = "file")
auto_sample :: proc(sample: []u8, whole: bool, out: ^[FIELD_AUTO_LINES][]u8) -> int {
	n, i := 0, 0
	for i < len(sample) && n < FIELD_AUTO_LINES {
		e := i
		for e < len(sample) && sample[e] != '\n' {e += 1}
		if e >= len(sample) && !whole {break}
		ln := sample[i:e]
		i = e + 1
		if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
		if len(ln) == 0 || ln[0] == ' ' || ln[0] == '\t' {continue}
		blank := true
		for b in ln {if b != ' ' && b != '\t' {blank = false;break}}
		if blank {continue}
		if len(ln) >= 3 && ln[0] == 'a' && ln[1] == 't' && ln[2] == ' ' {continue}
		out[n] = ln
		n += 1
	}
	return n
}

// The verdict over a document's head. `whole` = the sample is the entire file.
// `undecided` = a whole sample of fewer than FIELD_AUTO_MIN lines: re-ask on
// append; `a` is then the provisional answer when EVERY line (at least 2)
// agrees, so a three-line log still splits while it waits.
fields_auto_detect :: proc(sample: []u8, whole: bool) -> (a: Field_Auto, undecided: bool) {
	lines: [FIELD_AUTO_LINES][]u8
	n := auto_sample(sample, whole, &lines)
	if whole && n < FIELD_AUTO_MIN {undecided = true}
	if n < FIELD_AUTO_MIN && !(undecided && n >= 2) {return {}, undecided}
	need := (n * FIELD_AUTO_PCT + 99) / 100
	if undecided {need = n}
	a = auto_verdict(lines[:n], need)
	// A log, unless tabs agree: they say more about the parts than the look of a line does.
	if a.kind != .Tab {
		if l, is := auto_log(lines[:n], n if undecided else (n * FIELD_LOG_PCT + 99) / 100); is {a = l}
	}
	if a.kind != .None {a.lead = auto_lead(a, lines[:n])}
	return a, undecided
}

// Do enough of the lines start as a log line does? `count` is the parts of a ` | ` line.
@(private = "file")
auto_log :: proc(lines: [][]u8, need: int) -> (a: Field_Auto, ok: bool) {
	hits := 0
	tally: [FIELD_MAX + 1]int
	for l in lines {
		L, is := log_lead(l)
		if !is || L.n == 0 {continue}
		hits += 1
		if auto_count_sep(l, .Pipe) > 0 {tally[min(L.n, FIELD_MAX)] += 1}
	}
	if hits == 0 || hits < need {return}
	a = {kind = .Log, count = FIELD_MAX, header = 1}
	best := 0
	for c, k in tally {if c > best {a.count, best = k, c}}
	return a, true
}

// The lead of nine in ten of the sampled lines that split.
@(private = "file")
auto_lead :: proc(a: Field_Auto, lines: [][]u8) -> int {
	w: [FIELD_AUTO_LINES]int
	n := 0
	for l in lines {
		s, ok := fields_auto_split(a, l)
		if !ok || s.msg <= 0 {continue}
		cells := int(s.msg)
		for b in l[:s.msg] {if b == '\t' {cells += 3}}
		w[n] = cells
		n += 1
	}
	if n == 0 {return 0}
	slice.sort(w[:n])
	return w[(n - 1) * 9 / 10]
}

@(private = "file")
auto_verdict :: proc(lines: [][]u8, need: int) -> (a: Field_Auto) {
	n := len(lines)

	cands: [3]Field_Auto
	// Bracketed: the modal (open, sep, count) triple.
	{
		keys: [FIELD_AUTO_LINES]Auto_Toks
		for k in 0 ..< n {keys[k] = auto_bracket_scan(lines[k], 0, 0)}
		best, best_n := -1, 0
		for k in 0 ..< n {
			if keys[k].n < 2 {continue}
			c := 0
			for j in 0 ..< n {if keys[j].n == keys[k].n && keys[j].open == keys[k].open && keys[j].sep == keys[k].sep {c += 1}}
			if c > best_n {best, best_n = k, c}
		}
		if best >= 0 && best_n >= need {
			t := keys[best]
			cands[0] = {kind = .Bracketed, open = t.open, sep = t.sep, count = t.n, header = 1}
			// Header: a stamp then a level share the first row, when the agreeing
			// lines (most of them) say so.
			both := 0
			for j in 0 ..< n {
				u := keys[j]
				if u.n != t.n || u.open != t.open || u.sep != t.sep {continue}
				l := lines[j]
				if auto_is_stamp(l[u.lo[0]:u.hi[0]]) && auto_is_level(l[u.lo[1]:u.hi[1]]) {both += 1}
			}
			if both * 2 > best_n {cands[0].header = 2}
		}
	}
	for kind, ci in ([2]Field_Auto_Kind{.Tab, .Pipe}) {
		counts: [FIELD_AUTO_LINES]int
		for k in 0 ..< n {counts[k] = auto_count_sep(lines[k], kind)}
		best, best_n := 0, 0
		for k in 0 ..< n {
			if counts[k] < 2 {continue}
			c := 0
			for j in 0 ..< n {if counts[j] == counts[k] {c += 1}}
			if c > best_n {best, best_n = counts[k], c}
		}
		if best >= 2 && best_n >= need {
			cands[ci + 1] = {kind = kind, count = min(best, FIELD_MAX), header = 1}
			both := 0
			for j in 0 ..< n {
				if counts[j] != best {continue}
				l := lines[j]
				s0, e0 := auto_nth_sep(l, kind, 0)
				s1, _ := auto_nth_sep(l, kind, 1)
				if auto_is_stamp(l[:s0]) && auto_is_level(l[e0:s1]) {both += 1}
			}
			if both * 2 > best_n {cands[ci + 1].header = 2}
		}
	}
	// Priority Bracketed > Tab > Pipe; two that qualify with different counts
	// are ambiguous, and ambiguity is not a split.
	for c in cands {
		if c.kind == .None {continue}
		if a.kind == .None {a = c;continue}
		if c.count != a.count {return {}}
	}
	return a
}

// One line under an Auto verdict. A line that does not reproduce the verdict's
// count (fewer fields) gets no split; extra separators belong to the message.
fields_auto_split :: proc(a: Field_Auto, line: []u8) -> (s: Field_Split, ok: bool) {
	if a.kind == .Log {return log_lead_split(line, a.count)}
	if a.kind == .None || a.count < 2 {return}
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	for k in 0 ..< FIELD_MAX {
		s.lo[k], s.hi[k] = -1, -1
		s.role[k] = LANG_ROLE_NONE
	}
	s.msg = -1
	cnt := min(a.count, FIELD_MAX)
	switch a.kind {
	case .None, .Log:
		return {}, false
	case .Bracketed:
		t := auto_bracket_scan(ln, a.open, a.sep)
		if t.n < cnt {return {}, false}
		for k in 0 ..< cnt {s.lo[k], s.hi[k] = i32(t.lo[k]), i32(t.hi[k])}
		m := t.after[cnt - 1]
		if m < len(ln) {s.msg = i32(m)}
	case .Tab, .Pipe:
		prev := 0
		for k in 0 ..< cnt {
			ss, se := auto_nth_sep(ln, a.kind, k)
			if ss < 0 {return {}, false}
			s.lo[k], s.hi[k] = i32(prev), i32(ss)
			prev = se
		}
		if prev < len(ln) {s.msg = i32(prev)}
	}
	s.n = u8(cnt)
	s.header = u8(clamp(a.header, 1, cnt))
	if !fields_breaks(&s, len(ln)) {return {}, false}
	return s, true
}
