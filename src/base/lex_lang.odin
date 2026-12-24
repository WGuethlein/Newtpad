// Layer: base -- THE GENERIC ENGINE: one lexer for every language definition
// (lang.odin), built-in or user-written. Same contract as every hand lexer here
// (lex.odin): a line's bytes and the state the previous line ended in, to tokens
// and the state this line ends in. No allocation.
//
// Precedence at each byte, outside a region:
//   1. a line comment marker            -> the rest of the line, Syn_Comment
//   2. a region begin, longest first    -> through its end (or the line's end)
//   3. [[match]] rules, in file order   -> their spans; consumes the match
//   4. a number (the shared scanner)
//   5. a word (keyword lookup)
//   6. an operator / punctuation byte
//   7. otherwise advance
// Inside a region only its escape, its end and (with `nest`) its begin are seen,
// so a match can never start inside a string or a comment.
//
// THE STATE (one Lex_State byte, lex.odin's hard rule): 0 is Normal; otherwise
// the low four bits are the multiline region's number (1..15) and the high four
// the nesting depth minus one (saturating at 16). The small-file index and the
// bounded resync (program/lex_index.odin) work unchanged on it.
//
// Two passes in one walk: a SKELETON (lx_run) that sees only comment markers and
// region begins and steps over numbers and words whole, and lx_color, which
// colors each Normal gap between two structural events with steps 3-6 and can
// never color past the gap's end.
//
// THREE GUARANTEES the tests hold this to:
//   - MATCHES NEVER CHANGE STATE -- by construction: the skeleton's walk does not
//     consult them, so state is the same with every rule, none, or no budget.
//   - THE BUDGET BOUNDS THE ROW. Every match attempt's pattern steps, every
//     number and every keyword lookup draw on LANG_ROW_STEPS. When it runs out
//     nothing more on the line is colored (it is drawn uncolored, never
//     colored by a guess), and `budget_hits` is bumped so the program can say
//     so once. What is not charged is linear in the line with no per-definition
//     factor: the skeleton's region and comment tests are one shift-and step
//     (three word operations) per byte however many begins share a prefix, a
//     run of bytes where nothing can open is stepped over by one bit scan, and
//     a region body's end test is one word compare. langperftest holds the
//     whole 60-row frame of the worst 8 KB rows found to 1000 us at -o:speed.
//   - SCANNING PAST `out`. Emission stops at out's capacity; the scan for state
//     does not (an earlier change's lesson, shipped wrong twice by hand lexers).
package base

import "base:intrinsics"
import "core:strings"

// Steps per lexer call, shared by every [[match]] rule, number and keyword.
// Sized from a measurement, not a guess (langperftest): 2048 steps of the worst
// rule set cost ~14 us a row in a debug build, ~2.5 us at -o:speed. Real
// definitions spend a few hundred steps on a typical line;
// only a long line meets the budget, and then it is drawn partly uncolored and
// the definition is named in a notice -- never a slow frame.
LANG_ROW_STEPS :: 2048
// What a keyword lookup and a number scan are charged, in pattern steps: their
// measured cost relative to one (langperftest's keyword shape).
LANG_KEYWORD_STEPS :: 4
LANG_NUMBER_STEPS :: 2
LANG_DETECT_STEPS :: 65536 // pattern steps per file for [detect]
LANG_MAX_DEPTH :: 16

// For the tests and the fuzzer: steps spent by the last lex_lang call on this
// thread, and whether it hit the budget.
@(thread_local)
lang_last_steps: int
@(thread_local)
lang_last_budget_hit: bool

@(private = "file")
Lx :: struct {
	d:        ^Lang_Def,
	line:     []u8,
	out:      []Token,
	n:        int,
	quiet:    bool, // a to_eol match painted the rest of the line: emit nothing more
	op_end:   int, // end of the last operator token, for merging a run into one
	op_role:  u8,
	steps:    int,
	budget:   bool,
	limit:    int,
	rule_steps: [LANG_MATCHES_MAX]int,
	// Region spans, for lang_resync_valid only.
	spans:    ^[64][3]int,
	n_spans:  int,
	spans_overflow: bool,
	// The begin/marker matcher's answers for positions [blk, blk_end):
	// starts[p - blk] = the patterns (bits, see Lang_Def.ac_next) that start at p.
	blk:      int,
	blk_end:  int,
	starts:   [LX_BLOCK]u32,
	nz:       u64, // bit j: something starts at blk+j, +1 or +2
	nz0:      u64, // bit j: something starts at blk+j
	wm:       u64, // bit j: blk+j is a word byte
}

@(private = "file")
LX_BLOCK :: 64

// Make the block hold i, i+1 and i+2 (a visit and its two prefix bytes). A
// refill restarts the matcher at `i` -- only patterns starting at or after
// the visit matter -- and feeds it 7 bytes past the block, so a pattern that
// starts inside has ended. Every byte is fed about once: a skeleton visit moves
// forward, and a region body it jumps over is never fed at all.
@(private = "file")
lx_block :: #force_inline proc(x: ^Lx, i: int) {
	if i >= x.blk && (i + 2 < x.blk_end || x.blk_end == len(x.line)) {return}
	lx_block_fill(x, i)
}

@(private = "file")
lx_block_fill :: proc(x: ^Lx, i: int) #no_bounds_check {
	d, line := x.d, x.line
	x.blk = i
	x.blk_end = min(len(line), i + LX_BLOCK)
	x.nz = 0 // starts[j] is meaningful only where nz0 says so: no clearing
	hi := min(len(line), x.blk_end + LANG_DELIM_MAX - 1)
	// Shift-and, three words in lock step: no table chain, so bytes pipeline.
	b := &d.bp_b
	i0, i1, i2 := d.bp_init[0], d.bp_init[1], d.bp_init[2]
	f0, f1, f2 := d.bp_fin[0], d.bp_fin[1], d.bp_fin[2]
	s0, s1, s2: u64
	for p in i ..< hi {
		c := line[p]
		s0 = (s0 << 1 | i0) & b[0][c]
		s1 = (s1 << 1 | i1) & b[1][c]
		s2 = (s2 << 1 | i2) & b[2][c]
		if (s0 & f0) | (s1 & f1) | (s2 & f2) == 0 {continue}
		hits := [3]u64{s0 & f0, s1 & f1, s2 & f2}
		for w in 0 ..< 3 {
			for o := hits[w]; o != 0; o &= o - 1 {
				k := d.bp_pat[w][intrinsics.count_trailing_zeros(o)]
				st := p - int(d.bp_plen[k]) + 1 - i
				if st >= 0 && st < LX_BLOCK {
					bit := u64(1) << uint(st)
					if x.nz & bit == 0 {x.starts[st] = 0}
					x.starts[st] |= u32(1) << k
					x.nz |= bit
				}
			}
		}
	}
	// A visit at j can open something only if a pattern starts at j, j+1 or
	// j+2 (a prefix): everywhere else the skeleton just steps.
	x.nz0 = x.nz
	x.nz |= x.nz >> 1 | x.nz >> 2
	wm: u64
	for p in i ..< x.blk_end {wm |= u64((d.kind[line[p]] >> 1) & 1) << uint(p - i)}
	#assert(LANG_K_WORD == 2)
	x.wm = wm
}

// What starts at p; lx_block must already cover it.
@(private = "file")
lx_at :: #force_inline proc(x: ^Lx, p: int) -> u32 {
	if p >= x.blk_end || (x.nz0 >> uint(p - x.blk)) & 1 == 0 {return 0}
	return x.starts[p - x.blk]
}

@(private = "file")
lx_emit :: proc(x: ^Lx, start, length: int, role: u8) {
	if x.quiet || length <= 0 || role == LANG_ROLE_NONE {return}
	if x.n >= len(x.out) {return}
	x.out[x.n] = Token{start, length, .Lang, role, .None}
	x.n += 1
}

@(private = "file")
lx_word :: #force_inline proc(d: ^Lang_Def, b: u8) -> bool {return pat_in_set(&d.word, b)}

@(private = "file")
lx_has :: #force_inline proc(line: []u8, at: int, s: string) -> bool {
	if at + len(s) > len(line) {return false}
	for k in 0 ..< len(s) {if line[at + k] != s[k] {return false}}
	return true
}

// Where region `r` opens at `i` (with up to two prefix bytes), as the offset just
// past its begin; -1 when it does not. A prefix only counts at a word start.
// Asked once per skeleton visit: the begins at i, i+1 and i+2 come from three
// block reads, then each region (longest first) is a bit test.
@(private = "file")
lx_region_open :: #force_inline proc(x: ^Lx, i: int) -> (ri: int, p: int) {
	d, line := x.d, x.line
	m0 := lx_at(x, i)
	m1, m2: u32
	if d.has_prefixed && pat_in_set(&d.prefix_any, line[i]) && (i == 0 || !lx_word(d, line[i - 1])) {
		m1 = lx_at(x, i + 1)
		m2 = lx_at(x, i + 2)
	}
	if (m0 | m1 | m2) & LANG_REGION_BITS == 0 {return -1, -1}
	for o in 0 ..< d.n_regions {
		k := int(d.region_order[o])
		r := &d.regions[k]
		bit := u32(1) << u32(k)
		if m0 & bit != 0 {return k, i + len(r.begin)}
		if !r.has_prefix || !pat_in_set(&r.prefix, line[i]) {continue}
		if m1 & bit != 0 {return k, i + 1 + len(r.begin)}
		if i + 1 < len(line) && pat_in_set(&r.prefix, line[i + 1]) && m2 & bit != 0 {return k, i + 2 + len(r.begin)}
	}
	return -1, -1
}

// Does a line comment marker start at `i`? A marker that begins or ends with a
// word character needs a word boundary on that side (`REM` is not in `REMOVE`).
@(private = "file")
lx_comment_at :: proc(x: ^Lx, i: int) -> bool {
	d, line := x.d, x.line
	set := lx_at(x, i) >> LANG_REGIONS_MAX
	if set == 0 {return false}
	for ; set != 0; set &= set - 1 {
		m := d.line_comments[intrinsics.count_trailing_zeros(set)]
		if lx_word(d, m[0]) && i > 0 && lx_word(d, line[i - 1]) {continue}
		e := i + len(m)
		if lx_word(d, m[len(m) - 1]) && e < len(line) && lx_word(d, line[e]) {continue}
		return true
	}
	return false
}

// Does `s` (as `w` under mask `m`, at most 8 bytes) occur at `at`? One compare.
@(private = "file")
lx_has8 :: #force_inline proc(line: []u8, at: int, n: int, w, m: u64) -> bool {
	if at + n > len(line) {return false}
	v: u64
	if at + 8 <= len(line) {
		v = intrinsics.unaligned_load((^u64)(&line[at]))
	} else {
		for k in 0 ..< n {v |= u64(line[at + k]) << (8 * u64(k))}
	}
	return v & m == w
}

// Scan region `r`'s body from `from` with `depth` open: the offset just past its
// close, or len(line) and closed=false. Bytes that start nothing are stepped over
// by a set test; the rest cost one word compare each.
@(private = "file")
lx_region_scan :: proc(r: ^Lang_Region, line: []u8, from: int, depth_in: int) -> (end: int, depth: int, closed: bool) {
	depth = depth_in
	if r.end == "" {return len(line), 0, true}
	doubled := r.escape != 0 && r.escape == r.end[0] // '' inside '...': an escape that is the end's first byte
	e0 := r.end[0]
	b0 := r.begin[0] if r.nest else e0
	esc := r.escape if r.escape != 0 && !doubled else e0
	nb, ne := len(r.begin), len(r.end)
	j := from
	for j < len(line) {
		c := line[j]
		if c != e0 && c != b0 && c != esc {
			j += 1
			continue
		}
		if r.escape != 0 && !doubled && c == r.escape {
			j += 2
			continue
		}
		if r.nest && c == b0 && lx_has8(line, j, nb, r.begin_w, r.begin_m) {
			if depth < LANG_MAX_DEPTH {depth += 1}
			j += nb
			continue
		}
		if c == e0 && lx_has8(line, j, ne, r.end_w, r.end_m) {
			if doubled && lx_has8(line, j + ne, ne, r.end_w, r.end_m) {
				j += 2 * len(r.end)
				continue
			}
			j += len(r.end)
			depth -= 1
			if depth <= 0 {return j, 0, true}
			continue
		}
		j += 1
	}
	return len(line), depth, false
}

@(private = "file")
lx_span :: proc(x: ^Lx, start, end, region: int) {
	if x.spans == nil {return}
	if x.n_spans >= len(x.spans) {
		x.spans_overflow = true
		return
	}
	x.spans[x.n_spans] = {start, end, region}
	x.n_spans += 1
}

lang_state_encode :: #force_inline proc(ml: int, depth: int) -> Lex_State {
	return Lex_State(u8(ml) | u8(min(max(depth, 1), LANG_MAX_DEPTH) - 1) << 4)
}

lang_state_decode :: #force_inline proc(s: Lex_State) -> (ml: int, depth: int) {
	return int(u8(s) & 0x0F), int(u8(s) >> 4) + 1
}

// The number scanner: 0x / 0b / 0o, decimals with a fraction and an exponent,
// the definition's separator, and a short suffix (10ms, 2f, 3u8). A digit run
// followed by a long word is not a number (an identifier like 404handler).
@(private = "file")
lx_number :: proc(d: ^Lang_Def, line: []u8, i: int) -> int {
	is_d :: #force_inline proc(b: u8) -> bool {return b >= '0' && b <= '9'}
	is_h :: #force_inline proc(b: u8) -> bool {return is_d(b) || (b | 0x20 >= 'a' && b | 0x20 <= 'f')}
	sep := d.num_sep
	j := i
	if line[j] == '0' && j + 2 < len(line) && (line[j + 1] | 0x20 == 'x') && is_h(line[j + 2]) {
		j += 2
		for j < len(line) && (is_h(line[j]) || (sep != 0 && line[j] == sep)) {j += 1}
	} else if line[j] == '0' && j + 2 < len(line) && (line[j + 1] | 0x20 == 'b') && (line[j + 2] == '0' || line[j + 2] == '1') {
		j += 2
		for j < len(line) && (line[j] == '0' || line[j] == '1' || (sep != 0 && line[j] == sep)) {j += 1}
	} else {
		for j < len(line) && (is_d(line[j]) || (sep != 0 && line[j] == sep && j > i)) {j += 1}
		if j + 1 < len(line) && line[j] == '.' && is_d(line[j + 1]) {
			j += 1
			for j < len(line) && (is_d(line[j]) || (sep != 0 && line[j] == sep)) {j += 1}
		}
		if j + 1 < len(line) && (line[j] | 0x20 == 'e') {
			k := j + 1
			if k < len(line) && (line[k] == '+' || line[k] == '-') {k += 1}
			if k < len(line) && is_d(line[k]) {
				for k < len(line) && is_d(line[k]) {k += 1}
				j = k
			}
		}
	}
	k := j
	for k < len(line) && k - j < 8 && lx_word(d, line[k]) {k += 1}
	if k < len(line) && lx_word(d, line[k]) {return 0}
	return k - i
}

// One [[match]] rule's spans for a match over [i, end): groups painted innermost
// (highest number) last, cut to `end`, emitted in order, merged where they meet.
@(private = "file")
lx_emit_match :: proc(x: ^Lx, m: ^Lang_Match, caps: ^Pat_Caps, groups: int, end: int) {
	d := x.d
	role_of :: proc(d: ^Lang_Def, m: ^Lang_Match, caps: ^Pat_Caps, line: []u8, g: int) -> u8 {
		r := m.roles[g]
		if r != LANG_ROLE_LEVEL {return r}
		s, e := int(caps[g][0]), int(caps[g][1])
		if s < 0 || e <= s {return LANG_ROLE_NONE}
		w := string(line[s:e])
		for &lv in d.levels {
			if strings.equal_fold(lv.word, w) {return lv.role}
		}
		return LANG_ROLE_NONE
	}
	// Boundaries of every colored group, then paint each elementary segment.
	pts: [2 * (PAT_MAX_GROUPS + 1) + 2]int
	np := 0
	start := int(caps[0][0])
	for g in 0 ..= groups {
		s, e := int(caps[g][0]), int(caps[g][1])
		if s < 0 || e <= s || m.roles[g] == LANG_ROLE_NONE {continue}
		// Clamped to [start, end) on BOTH sides: a match cut short before a
		// structural byte (lx_run) still has groups that ran past the cut, and
		// a group lying wholly beyond it must contribute no boundary at all --
		// the fuzzer found a segment painted over a following line comment.
		cs, ce := clamp(s, start, end), clamp(e, start, end)
		if ce <= cs {continue}
		pts[np] = cs;np += 1
		pts[np] = ce;np += 1
	}
	if np == 0 {return}
	// Insertion sort, at most 20 points.
	for a in 1 ..< np {
		v := pts[a]
		b := a - 1
		for b >= 0 && pts[b] > v {
			pts[b + 1] = pts[b]
			b -= 1
		}
		pts[b + 1] = v
	}
	cur_s, cur_e := -1, -1
	cur_r: u8 = LANG_ROLE_NONE
	for a in 0 ..< np - 1 {
		s, e := pts[a], pts[a + 1]
		if e <= s {continue}
		r: u8 = LANG_ROLE_NONE
		for g := groups; g >= 0; g -= 1 {
			gs, ge := int(caps[g][0]), int(caps[g][1])
			if gs < 0 || m.roles[g] == LANG_ROLE_NONE {continue}
			if gs <= s && e <= ge {
				r = role_of(d, m, caps, x.line, g)
				break
			}
		}
		if r == cur_r && s == cur_e {
			cur_e = e
			continue
		}
		if cur_r != LANG_ROLE_NONE {lx_emit(x, cur_s, cur_e - cur_s, cur_r)}
		cur_s, cur_e, cur_r = s, e, r
	}
	if cur_r != LANG_ROLE_NONE {lx_emit(x, cur_s, cur_e - cur_s, cur_r)}
}

@(private = "file")
lx_run :: proc(x: ^Lx, state_in: Lex_State) -> Lex_State {
	d := x.d
	line := x.line
	i := 0
	lead := 0
	for lead < len(line) && (line[lead] == ' ' || line[lead] == '\t') {lead += 1}

	if state_in != .Normal {
		ml, depth := lang_state_decode(state_in)
		if ml >= 1 && ml <= d.n_ml {
			ri := int(d.ml_region[ml])
			r := &d.regions[ri]
			end, dout, closed := lx_region_scan(r, line, 0, depth)
			lx_emit(x, 0, end, r.role)
			lx_span(x, 0, end, ri)
			if !closed {return lang_state_encode(ml, dout)}
			i = end
		}
		// A state this definition cannot have (an older definition's, before a
		// reload re-indexed the document) reads as Normal rather than as a crash.
	}
	carried := i > 0

	// THE SKELETON: the walk that decides state. It sees only comment markers and
	// region begins, and steps over numbers and words exactly as it would with no
	// rules at all -- so state is a function of the bytes and the definition's
	// structure, never of the rules or the budget. The Normal text between two
	// structural events (a "gap") is colored by lx_color, which cannot see past
	// the gap's end.
	gap := i
	n := len(line)
	for i < n {
		k := d.kind[line[i]]
		if k & (LANG_K_COMMENT | LANG_K_REGION | LANG_K_WORD) == 0 {
			// Space, an operator, anything else: nothing starts here.
			i += 1
			continue
		}
		if k & (LANG_K_COMMENT | LANG_K_REGION) != 0 {
			lx_block(x, i)
			if (x.nz >> uint(i - x.blk)) & 1 == 0 {
				// Nothing can open here: drop to the word step, or step over this
				// and every following non-word byte that nothing opens at.
				k &~= LANG_K_COMMENT | LANG_K_REGION
				if k & LANG_K_WORD == 0 {
					i += 1
					lim := x.blk_end if x.blk_end == n else x.blk_end - 2
					if i < lim {
						m := (x.nz | x.wm) >> uint(i - x.blk)
						adv := int(intrinsics.count_trailing_zeros(m)) if m != 0 else LX_BLOCK
						i = min(i + adv, lim)
					}
					continue
				}
			}
		}

		// 1. Line comment.
		if k & LANG_K_COMMENT != 0 && (!d.lc_at_start || (i == lead && !carried)) && lx_comment_at(x, i) {
			lx_color(x, gap, i)
			lx_emit(x, i, len(line) - i, d.role_comment)
			lx_span(x, i, len(line), -1)
			return .Normal
		}

		// 2. Region begin, longest first.
		if k & LANG_K_REGION != 0 {
			if ri, p := lx_region_open(x, i); ri >= 0 {
				r := &d.regions[ri]
				lx_color(x, gap, i)
				end, depth, closed := lx_region_scan(r, line, p, 1)
				lx_emit(x, i, end - i, r.role)
				lx_span(x, i, end, ri)
				if !closed && r.multiline {return lang_state_encode(int(r.ml), depth)}
				i = end
				gap = i
				continue
			}
		}

		// 3. Step over a word -- or a number, which can hold `.`, `+`, `-` and a
		// separator -- whole, so a begin inside one is never seen.
		if k & LANG_K_WORD != 0 {
			s := i
			for i < n && d.kind[line[i]] & LANG_K_WORD != 0 {i += 1}
			if k & LANG_K_DIGIT != 0 && d.numbers && i < n && (s == 0 || d.kind[line[s - 1]] & LANG_K_WORD == 0) {
				// Only these can carry a number past its word run (lx_number).
				c := line[i]
				if c == '.' || c == '+' || c == '-' || (d.num_sep != 0 && c == d.num_sep) {
					if l := lx_number(d, line, s); l > 0 {i = max(i, s + l)}
				}
			}
			continue
		}
		i += 1
	}
	lx_color(x, gap, len(line))
	return .Normal
}

// The budget ran out at the current position: nothing more is colored on this
// line -- no match, keyword, number, operator, string or comment span -- so the
// row never shows a color that stops making sense partway.
@(private = "file")
lx_out_of_budget :: proc(x: ^Lx) {
	x.budget = true
	x.quiet = true
}

// Color the Normal gap [a, b): rules in file order, then a number, a keyword,
// an operator. Every iteration is charged to the budget before it does any work
// (a match attempt by its pattern steps, a number or keyword lookup one step),
// so a row's coloring costs at most LANG_ROW_STEPS of them; the byte walk
// between them is linear in the gap with no per-definition factor.
@(private = "file")
lx_color :: proc(x: ^Lx, a, b: int) {
	if x.quiet || a >= b {return}
	d := x.d
	line := x.line
	i := a
	for i < b {
		if x.steps >= x.limit {
			lx_out_of_budget(x)
			return
		}
		c := line[i]
		if c == ' ' || c == '\t' {
			i += 1
			continue
		}

		// 3. [[match]] rules. A match may look past `b` (\b, a class) but never
		// colors past it.
		if len(d.matches) > 0 {
			mask := d.match_first[c]
			if i == 0 {mask |= d.match_anchored[c]}
			matched := false
			for mask != 0 {
				k := int(intrinsics.count_trailing_zeros(mask))
				mask &= mask - 1
				m := &d.matches[k]
				caps: Pat_Caps
				before := x.steps
				end, ok, oos := pat_match(&m.prog, line, i, &d.word, &x.steps, x.limit, &caps)
				x.rule_steps[k] += x.steps - before
				if oos {
					lx_out_of_budget(x)
					return
				}
				if !ok || end <= i {continue}
				end = min(end, b)
				if m.to_eol {
					lx_emit(x, i, len(line) - i, m.roles[0])
					x.quiet = true
					return
				}
				lx_emit_match(x, m, &caps, int(m.prog.groups), end)
				i = end
				matched = true
				break
			}
			if matched {continue}
			if x.steps >= x.limit {
				lx_out_of_budget(x)
				return
			}
		}

		// 4. Number (at a word start only).
		if d.numbers && c >= '0' && c <= '9' && (i == 0 || !lx_word(d, line[i - 1])) {
			if x.steps + LANG_NUMBER_STEPS > x.limit {
				lx_out_of_budget(x)
				return
			}
			x.steps += LANG_NUMBER_STEPS
			if l := lx_number(d, line, i); l > 0 {
				l = min(l, b - i)
				lx_emit(x, i, l, d.role_number)
				i += l
				continue
			}
		}

		// 5. Word: looked up only when it lies wholly in the gap and could be a
		// keyword at all.
		if lx_word(d, c) {
			j := i
			for j < len(line) && lx_word(d, line[j]) {j += 1}
			if j <= b && j - i <= LANG_WORD_LEN_MAX {
				if x.steps + LANG_KEYWORD_STEPS > x.limit {
					lx_out_of_budget(x)
					return
				}
				x.steps += LANG_KEYWORD_STEPS
				if r := lang_keyword(d, line[i:j]); r != LANG_ROLE_NONE {lx_emit(x, i, j - i, r)}
			}
			i = min(j, b)
			continue
		}

		// 6. Operators and punctuation; a run of one role is one token.
		if pat_in_set(&d.ops, c) || pat_in_set(&d.punct, c) {
			// A byte in both sets is punctuation (the stricter reading); an operator
			// run and a punctuation run are separate tokens (6du).
			role := d.role_operator if pat_in_set(&d.ops, c) && !pat_in_set(&d.punct, c) else d.role_punct
			if x.op_end == i && x.n > 0 && x.op_role == role && !x.quiet && x.n <= len(x.out) && x.out[x.n - 1].start + x.out[x.n - 1].len == i {
				x.out[x.n - 1].len += 1
			} else {
				lx_emit(x, i, 1, role)
			}
			x.op_end, x.op_role = i + 1, role
			i += 1
			continue
		}
		i += 1
	}
}

// Lex one line through definition `d`. See the file header for the contract.
lex_lang :: proc(d: ^Lang_Def, line_in: []u8, state_in: Lex_State, out: []Token) -> (n: int, state_out: Lex_State) {
	return lex_lang_limit(d, line_in, state_in, out, LANG_ROW_STEPS)
}

// lex_lang with an explicit step budget: the tests use 0 to prove that state
// never depends on what the rules did.
lex_lang_limit :: proc(d: ^Lang_Def, line_in: []u8, state_in: Lex_State, out: []Token, limit: int) -> (n: int, state_out: Lex_State) {
	if d == nil || d.format == 0 {return 0, .Normal}
	line := line_in
	// One trailing CR: a CRLF file must lex exactly like its LF twin (05-05).
	if len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
	x := Lx {
		d      = d,
		line   = line,
		out    = out,
		limit  = limit,
		op_end = -1,
	}
	state_out = lx_run(&x, state_in)
	lang_last_steps = x.steps
	// limit 0 is the tests' "no coloring at all", not a hit.
	lang_last_budget_hit = x.budget && limit > 0
	if lang_last_budget_hit {
		intrinsics.atomic_add(&d.budget_hits, 1)
		hot, best := 0, -1
		for s, k in x.rule_steps {if s > best {hot, best = k, s}}
		intrinsics.atomic_store(&d.hot_rule, hot)
	}
	return x.n, state_out
}

// The bounded resync's validator (program/lex_index.odin): is the position just
// past an occurrence of `d.anchor` ending at `candidate_end` unambiguously
// Normal? Mirrors base.lex_c_resync_valid, and rejects whenever the one-line
// view cannot know:
//   - the definition has no trustworthy anchor (a toggle region, a nesting
//     region, or two different multiline ends) -- `resync_reject_all`;
//   - the anchor is preceded by its region's escape byte;
//   - re-lexing the line from Normal puts the candidate strictly inside any
//     region span or line comment (`"*/"`, `// */`), or at the end of a span
//     that is not a multiline region closing there;
//   - the line had more region spans than this check can hold.
// Matches cannot change state (see the header), so they need no checking.
lang_resync_valid :: proc(d: ^Lang_Def, line: []u8, candidate_end: int) -> bool {
	if d == nil || d.resync_reject_all || !d.stateful || d.anchor == "" {return false}
	ln := line
	if len(ln) > 0 && ln[len(ln) - 1] == '\r' {ln = ln[:len(ln) - 1]}
	cs := candidate_end - len(d.anchor)
	if cs < 0 || candidate_end > len(ln) || !lx_has(ln, cs, d.anchor) {return false}
	if cs > 0 {
		for k in 1 ..= d.n_ml {
			r := &d.regions[d.ml_region[k]]
			if r.escape != 0 && ln[cs - 1] == r.escape {return false}
		}
	}
	spans: [64][3]int
	x := Lx {
		d      = d,
		line   = ln,
		out    = nil,
		limit  = 0, // no matches: they cannot move state
		op_end = -1,
		spans  = &spans,
	}
	lx_run(&x, .Normal)
	if x.spans_overflow {return false}
	for k in 0 ..< x.n_spans {
		s, e, ri := spans[k][0], spans[k][1], spans[k][2]
		if s < candidate_end && candidate_end < e {return false}
		if e == candidate_end && s < candidate_end {
			if ri < 0 {return false}
			r := &d.regions[ri]
			if !(r.multiline && r.end == d.anchor) {return false}
		}
	}
	return true
}

// Does the content `sample` (the head of a file; `whole` when it is all of it)
// look like this definition's language? [detect] only: shebang, first_line,
// sample_line + min_matches, and confirm_line as a second signal.
//
// `steps` is SHARED: the caller passes one counter to every definition it asks
// about one document (langs_detect), so a resolve costs at most
// LANG_DETECT_STEPS pattern steps however many definitions are loaded. Once it
// is spent every later definition answers no -- a definition late in the order
// can be starved by pathological earlier ones, which is the price of a bound.
@(optimization_mode = "favor_size")
lang_detect :: proc(d: ^Lang_Def, sample: []u8, steps: ^int) -> bool {
	if d == nil || steps^ >= LANG_DETECT_STEPS {return false}
	// The first LANG_CONFIRM_LINES non-blank lines; first_line and sample_line
	// look at the first LANG_MIN_MATCHES_MAX of them.
	lines: [LANG_CONFIRM_LINES][]u8
	nl := 0
	first_raw: []u8
	pos := 0
	for pos < len(sample) && nl < len(lines) {
		e := pos
		for e < len(sample) && sample[e] != '\n' {e += 1}
		l := sample[pos:e]
		if len(l) > 0 && l[len(l) - 1] == '\r' {l = l[:len(l) - 1]}
		if pos == 0 {first_raw = l}
		blank := true
		for c in l {if c != ' ' && c != '\t' {blank = false;break}}
		if !blank {
			lines[nl] = l
			nl += 1
		}
		pos = e + 1
	}
	if len(d.shebangs) > 0 && len(first_raw) > 2 && first_raw[0] == '#' && first_raw[1] == '!' {
		// The interpreter is the last path word, or `env`'s first argument.
		words: [4]string
		nw := 0
		s := string(first_raw[2:])
		for w in strings.fields_iterator(&s) {
			if nw < len(words) {words[nw] = w;nw += 1}
		}
		if nw > 0 {
			prog := words[0]
			if sl := strings.last_index_any(prog, "/\\"); sl >= 0 {prog = prog[sl + 1:]}
			if prog == "env" && nw > 1 {
				prog = words[1]
				if prog == "-S" && nw > 2 {prog = words[2]}
			}
			for sb in d.shebangs {if prog == sb {return true}}
		}
	}
	search :: proc(p: ^Pat_Prog, d: ^Lang_Def, l: []u8, steps: ^int) -> bool {
		caps: Pat_Caps
		last := 0 if p.anchored else len(l)
		for at := 0; at <= last; at += 1 {
			if at < len(l) && !pat_in_set(&p.first, l[at]) {continue}
			_, ok, oos := pat_match(p, l, at, &d.word, steps, LANG_DETECT_STEPS, &caps)
			if oos {return false}
			if ok {return true}
		}
		return false
	}
	// A second signal on a line other than `not`.
	confirmed :: proc(d: ^Lang_Def, lines: [][]u8, not: int, steps: ^int) -> bool {
		if !d.has_confirm_line {return true}
		for l, k in lines {
			if k != not && search(&d.confirm_line, d, l, steps) {return true}
		}
		return false
	}
	ns := min(nl, LANG_MIN_MATCHES_MAX)
	if d.has_first_line && nl > 0 {
		if search(&d.first_line, d, lines[0], steps) && confirmed(d, lines[:nl], 0, steps) {return true}
	}
	if d.has_sample_line && d.min_matches > 0 && ns >= d.min_matches {
		hits := 0
		for k in 0 ..< ns {
			if search(&d.sample_line, d, lines[k], steps) {hits += 1}
		}
		if hits >= d.min_matches && confirmed(d, lines[:nl], -1, steps) {return true}
	}
	return false
}

// [[sample]] checks: each `expect` substring's every byte must be drawn in its
// role. A mismatch is a warning -- a sample is documentation that can rot (lnav's
// precedent), not a syntax error.
lang_check_samples :: proc(d: ^Lang_Def, roles: Lang_Roles, warns: ^[dynamic]Lang_Error) -> (failed: int) {
	toks: [512]Token
	for &s in d.samples {
		n, _ := lex_lang(d, transmute([]u8)s.text, .Normal, toks[:])
		for e in s.expect {
			at := strings.index(s.text, e.sub)
			if at < 0 {
				append(warns, Lang_Error{s.line, strings.concatenate({"sample: \"", e.sub, "\" does not occur in its line"}, context.temp_allocator)})
				failed += 1
				continue
			}
			got := lang_role_at(toks[:n], at, len(e.sub))
			if got != e.role {
				name := "uncolored"
				if got != LANG_ROLE_NONE && int(got) < len(roles.fg) {name = roles.fg[got]}
				if got == 0xFD {name = "more than one color"}
				want := roles.fg[e.role] if int(e.role) < len(roles.fg) else "?"
				append(warns, Lang_Error{s.line, strings.concatenate({"sample: \"", e.sub, "\" is drawn as ", name, ", expected ", want}, context.temp_allocator)})
				failed += 1
			}
		}
	}
	return
}

// The single role covering every byte of [at, at+n) in `toks`: LANG_ROLE_NONE
// when some byte is uncolored, 0xFD when the bytes disagree.
lang_role_at :: proc(toks: []Token, at, n: int) -> u8 {
	role: u8 = LANG_ROLE_NONE
	for b in at ..< at + n {
		r: u8 = LANG_ROLE_NONE
		for t in toks {
			if t.start <= b && b < t.start + t.len {
				r = t.role if t.kind == .Lang else LANG_ROLE_NONE
				break
			}
		}
		if r == LANG_ROLE_NONE {return LANG_ROLE_NONE}
		if b == at {role = r} else if r != role {return 0xFD}
	}
	return role
}
