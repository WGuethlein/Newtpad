// Layer: base -- FIELD SPLITS for field wrap (docs/superpowers/specs/
// 2026-12-10-field-wrap-design.md, HANDOFF §6dy): where a log line's structured
// fields begin, so the editor can break its visual rows at them with a hanging
// indent. Pure, budgeted, allocation-free.
//
// A split is a set of BYTE OFFSETS into one logical line. Nothing is inserted:
// the program's one row producer (wrap_row_end) ends a row at the next break the
// way it ends one at a word-wrap point, so every consumer of rows -- draw,
// hit-test, caret, selection, copy, gutter, scroll -- follows with no edit.
//
// NEVER PARTIAL (development-loop §4, Shape A). A split that ran out of budget,
// or whose captures are out of order, is no split at all: the line word-wraps.
// A partial split would file the later fields into "the message" with
// confidence, which is the confident wrong answer this codebase keeps meeting.
package base

import "base:intrinsics"
import "core:fmt"
import "core:strings"

FIELD_MAX :: PAT_MAX_GROUPS // 9 fields, + the message
FIELD_SPLIT_STEPS :: LANG_ROW_STEPS // one budget per line, the same as a row's colouring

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
field_level_key :: proc(b: []u8) -> []u8 {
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
	if d == nil || !d.has_fields {return}
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	caps: Pat_Caps
	end, matched, oos := pat_match(&d.fields, ln, 0, &d.word, steps, steps^ + FIELD_SPLIT_STEPS, &caps)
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
			// [levels] (case-insensitively, as [levels] is). Not found = uncoloured.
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
// mismatch, like the colour expectations (a sample is documentation that can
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

// F1's fixed splitter: comma-joined <...> tokens from column 0, the first three
// on the first row. Replaced by [fields] and the automatic fallback in F3.
fields_angle_split :: proc(line: []u8) -> (s: Field_Split, ok: bool) {
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	for k in 0 ..< FIELD_MAX {s.lo[k], s.hi[k] = -1, -1}
	s.msg = -1
	i := 0
	for int(s.n) < FIELD_MAX && i < len(ln) && ln[i] == '<' {
		j := i + 1
		for j < len(ln) && ln[j] != '>' && ln[j] != '<' {j += 1}
		// An unclosed or nested token (`<Foo<int>::Bar>`): no split, never a
		// partial one.
		if j >= len(ln) || ln[j] != '>' {return {}, false}
		s.lo[s.n], s.hi[s.n] = i32(i), i32(j + 1)
		s.n += 1
		i = j + 1
		if i < len(ln) && ln[i] == ',' {i += 1} else {break}
		for i < len(ln) && ln[i] == ' ' {i += 1}
	}
	if s.n < 2 {return {}, false}
	s.header = min(3, s.n)
	if i < len(ln) {s.msg = i32(i)}
	for k in 0 ..< int(s.n) {s.role[k] = LANG_ROLE_NONE}
	if !fields_breaks(&s, len(ln)) {return {}, false}
	return s, true
}
