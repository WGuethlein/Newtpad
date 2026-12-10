// Layer: base -- the pattern language of a language definition (`languages\*.lang`,
// docs/languages.md). NOT a regular expression engine, on purpose
// (docs/superpowers/specs/2026-12-09-user-colouring-design.md §1.3.4):
//
//   - core:text/regex renumbers captures when a group does not participate, and
//     a definition's `roles = [...]` list is keyed by group number;
//   - it is a Pike VM, O(input x program) per attempt, and these patterns run on
//     the frame path, per visible row, per rule;
//   - its semantics are block-scoped rather than line-scoped.
//
// So this is a small hand-rolled PEG: every quantifier is POSSESSIVE (greedy, it
// never gives anything back) and `|` is ORDERED CHOICE (the first alternative
// that matches is committed). There is no backtracking at all, which is what
// makes every attempt linear in the line and what lets one step counter bound a
// whole row's work (LANG_ROW_STEPS, lex_lang.odin). The cost for authors, stated
// in docs/languages.md: `\w+x` never matches (the `\w+` eats the x), and longer
// alternatives go first -- `(ms|m)\b`, not `(m|ms)\b`.
//
// Grammar (complete):
//
//   pattern := '^'? seq
//   seq     := item*
//   item    := atom quant?
//   atom    := lit | class | '(' alt ')' | '\b'
//   alt     := seq ( '|' seq )*
//   lit     := <byte not in metachars> | '\' <ASCII punctuation> | '\t'
//   class   := '.' | '\d' '\D' '\w' '\W' '\s' '\S' '\h' '\H' '\a' '\u' '\l'
//            | '[' '^'? ( ch ( '-' ch )? )+ ']'      -- ch: lit, or \d \w \s \h \a \u \l in a set
//   quant   := '?' | '*' | '+' | '{n}' | '{n,}' | '{n,m}'   -- n, m <= 255
//
// Groups are numbered by the position of their '('. A group that does not take
// part in a match reports an EMPTY capture -- its number is never reused or
// compacted, which is the bug in Odin's engine this language exists to avoid.
// `.` and the negated classes consume one whole UTF-8 sequence, never half of
// one. Case-insensitivity (a rule's `case = "insensitive"`) is ASCII-only and is
// compiled in, so matching never asks about case.
package base

PAT_MAX_SRC :: 200
PAT_MAX_NODES :: 128 // i8 node links: at most 127
PAT_MAX_GROUPS :: 9
PAT_MAX_DEPTH :: 4 // group nesting
PAT_MAX_REPEAT :: 255
PAT_UNBOUNDED :: 0xFFFF

Pat_Kind :: enum u8 {
	Lit,
	Class,
	Word_B,
	Seq,
	Alt,
	Group,
}

Pat_Node :: struct {
	set:      [4]u64, // Class: the bytes it accepts (a Lit compiled case-insensitively is a Class)
	max:      u16, // quantifier upper bound; PAT_UNBOUNDED for * and +
	min:      u8,
	kind:     Pat_Kind,
	ch:       u8, // Lit
	group:    u8, // Group: capture number 1..PAT_MAX_GROUPS
	first:    i8, // first child (Seq, Alt, Group), -1 none
	next:     i8, // next sibling, -1 none
	g_lo:     u8, // the groups inside this node, inclusive; g_lo > g_hi when none
	g_hi:     u8,
}

Pat_Prog :: struct {
	nodes:    [PAT_MAX_NODES]Pat_Node,
	n:        u8,
	root:     i8,
	groups:   u8,
	anchored: bool,
	// The bytes a match can start with. A pattern that can match the empty string
	// at its start (`\s*x`) has every byte here: there is no byte it cannot start at.
	first:    [4]u64,
}

Pat_Caps :: [PAT_MAX_GROUPS + 1][2]i32

@(private = "file")
pc_set :: #force_inline proc(s: ^[4]u64, b: u8) {s[b >> 6] |= u64(1) << (b & 63)}

pat_in_set :: #force_inline proc(s: ^[4]u64, b: u8) -> bool {return s[b >> 6] & (u64(1) << (b & 63)) != 0}

@(private = "file")
pc_set_range :: proc(s: ^[4]u64, lo, hi: u8) {
	for c := int(lo); c <= int(hi); c += 1 {pc_set(s, u8(c))}
}

@(private = "file")
pc_is_meta :: proc(c: u8) -> bool {
	switch c {
	case '\\', '.', '[', ']', '(', ')', '|', '?', '*', '+', '{', '}', '^':
		return true
	}
	return false
}

@(private = "file")
pc_is_punct :: proc(c: u8) -> bool {
	return (c >= 0x21 && c <= 0x2F) || (c >= 0x3A && c <= 0x40) || (c >= 0x5B && c <= 0x60) || (c >= 0x7B && c <= 0x7E)
}

// The named class for `\x`, added to `s`. ok=false when `x` names none.
@(private = "file")
pc_named_class :: proc(s: ^[4]u64, x: u8) -> (negated: bool, ok: bool) {
	t: [4]u64
	switch x {
	case 'd', 'D':
		pc_set_range(&t, '0', '9')
	case 'w', 'W':
		pc_set_range(&t, '0', '9');pc_set_range(&t, 'a', 'z');pc_set_range(&t, 'A', 'Z');pc_set(&t, '_')
		pc_set_range(&t, 0x80, 0xFF) // every non-ASCII character is a word character
	case 's', 'S':
		pc_set(&t, ' ');pc_set(&t, '\t');pc_set(&t, '\r');pc_set(&t, '\v');pc_set(&t, '\f')
	case 'h', 'H':
		pc_set_range(&t, '0', '9');pc_set_range(&t, 'a', 'f');pc_set_range(&t, 'A', 'F')
	case 'a':
		pc_set_range(&t, 'a', 'z');pc_set_range(&t, 'A', 'Z')
	case 'u':
		pc_set_range(&t, 'A', 'Z')
	case 'l':
		pc_set_range(&t, 'a', 'z')
	case:
		return false, false
	}
	negated = x == 'D' || x == 'W' || x == 'S' || x == 'H'
	if negated {for k in 0 ..< 4 {t[k] = ~t[k]}}
	for k in 0 ..< 4 {s[k] |= t[k]}
	return negated, true
}

@(private = "file")
Pat_Compiler :: struct {
	src:    string,
	i:      int,
	prog:   ^Pat_Prog,
	ci:     bool,
	err:    string,
	groups: int,
}

@(private = "file")
pc_new :: proc(c: ^Pat_Compiler, kind: Pat_Kind) -> i8 {
	if c.err != "" {return -1}
	if int(c.prog.n) >= PAT_MAX_NODES {
		c.err = "pattern is too complex (more than 128 parts)"
		return -1
	}
	k := c.prog.n
	c.prog.n += 1
	c.prog.nodes[k] = Pat_Node {
		kind  = kind,
		min   = 1,
		max   = 1,
		first = -1,
		next  = -1,
		g_lo  = 1,
		g_hi  = 0,
	}
	return i8(k)
}

// Compile `src` into `p`. err is "" on success; otherwise a short sentence a
// user can act on, which the definition parser prefixes with file:line.
pat_compile :: proc(src: string, ci: bool, p: ^Pat_Prog) -> (err: string) {
	p^ = {}
	if len(src) == 0 {return "empty pattern"}
	if len(src) > PAT_MAX_SRC {return "pattern is longer than 200 bytes"}
	c := Pat_Compiler {
		src  = src,
		prog = p,
		ci   = ci,
	}
	if src[0] == '^' {
		p.anchored = true
		c.i = 1
	}
	root := pc_alt(&c, 0)
	if c.err == "" && c.i < len(src) {
		if src[c.i] == ')' {
			c.err = "unbalanced ')'"
		} else {
			c.err = "unexpected character in pattern"
		}
	}
	if c.err != "" {
		p^ = {}
		return c.err
	}
	p.root = root
	p.groups = u8(c.groups)
	nullable: bool
	p.first, nullable = pc_first(p, root)
	if nullable {p.first = {~u64(0), ~u64(0), ~u64(0), ~u64(0)}}
	return ""
}

@(private = "file")
pc_alt :: proc(c: ^Pat_Compiler, depth: int) -> i8 {
	first := pc_seq(c, depth)
	if c.err != "" {return -1}
	if c.i >= len(c.src) || c.src[c.i] != '|' {return first}
	alt := pc_new(c, .Alt)
	if alt < 0 {return -1}
	c.prog.nodes[alt].first = first
	last := first
	for c.i < len(c.src) && c.src[c.i] == '|' {
		c.i += 1
		s := pc_seq(c, depth)
		if c.err != "" {return -1}
		c.prog.nodes[last].next = s
		last = s
	}
	pc_span_groups(c.prog, alt)
	return alt
}

@(private = "file")
pc_seq :: proc(c: ^Pat_Compiler, depth: int) -> i8 {
	seq := pc_new(c, .Seq)
	if seq < 0 {return -1}
	last: i8 = -1
	for c.i < len(c.src) {
		ch := c.src[c.i]
		if ch == '|' || ch == ')' {break}
		item := pc_item(c, depth)
		if c.err != "" {return -1}
		if last < 0 {c.prog.nodes[seq].first = item} else {c.prog.nodes[last].next = item}
		last = item
	}
	pc_span_groups(c.prog, seq)
	return seq
}

// A node's g_lo..g_hi from its children's, so a failed attempt can clear exactly
// the captures it may have written.
@(private = "file")
pc_span_groups :: proc(p: ^Pat_Prog, n: i8) {
	nd := &p.nodes[n]
	for ch := nd.first; ch >= 0; ch = p.nodes[ch].next {
		cn := &p.nodes[ch]
		if cn.g_lo > cn.g_hi {continue}
		if nd.g_lo > nd.g_hi {
			nd.g_lo, nd.g_hi = cn.g_lo, cn.g_hi
		} else {
			nd.g_lo = min(nd.g_lo, cn.g_lo)
			nd.g_hi = max(nd.g_hi, cn.g_hi)
		}
	}
}

@(private = "file")
pc_lit :: proc(c: ^Pat_Compiler, b: u8) -> i8 {
	if c.ci && ((b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z')) {
		n := pc_new(c, .Class)
		if n < 0 {return -1}
		pc_set(&c.prog.nodes[n].set, b | 0x20)
		pc_set(&c.prog.nodes[n].set, b & ~u8(0x20))
		return n
	}
	n := pc_new(c, .Lit)
	if n < 0 {return -1}
	c.prog.nodes[n].ch = b
	return n
}

@(private = "file")
pc_fold_set :: proc(s: ^[4]u64) {
	for ch := u8('a'); ch <= 'z'; ch += 1 {
		up := ch - 32
		if pat_in_set(s, ch) || pat_in_set(s, up) {
			pc_set(s, ch)
			pc_set(s, up)
		}
	}
}

@(private = "file")
pc_item :: proc(c: ^Pat_Compiler, depth: int) -> i8 {
	src := c.src
	ch := src[c.i]
	node: i8 = -1
	zero_width := false
	switch ch {
	case '(':
		if depth >= PAT_MAX_DEPTH {
			c.err = "groups are nested more than 4 deep"
			return -1
		}
		c.groups += 1
		if c.groups > PAT_MAX_GROUPS {
			c.err = "more than 9 groups"
			return -1
		}
		gnum := u8(c.groups)
		c.i += 1
		node = pc_new(c, .Group)
		if node < 0 {return -1}
		inner := pc_alt(c, depth + 1)
		if c.err != "" {return -1}
		if c.i >= len(src) || src[c.i] != ')' {
			c.err = "missing ')'"
			return -1
		}
		c.i += 1
		nd := &c.prog.nodes[node]
		nd.first = inner
		nd.group = gnum
		pc_span_groups(c.prog, node)
		nd.g_lo = gnum if nd.g_lo > nd.g_hi else min(nd.g_lo, gnum)
		nd.g_hi = max(nd.g_hi, gnum)
	case '[':
		node = pc_class(c)
		if c.err != "" {return -1}
	case '.':
		c.i += 1
		node = pc_new(c, .Class)
		if node < 0 {return -1}
		c.prog.nodes[node].set = {~u64(0), ~u64(0), ~u64(0), ~u64(0)}
	case '\\':
		if c.i + 1 >= len(src) {
			c.err = "pattern ends with a lone '\\'"
			return -1
		}
		x := src[c.i + 1]
		c.i += 2
		if x == 'b' {
			node = pc_new(c, .Word_B)
			zero_width = true
		} else if x == 't' {
			node = pc_lit(c, '\t')
		} else if pc_is_punct(x) {
			node = pc_lit(c, x)
		} else {
			node = pc_new(c, .Class)
			if node < 0 {return -1}
			if _, ok := pc_named_class(&c.prog.nodes[node].set, x); !ok {
				c.err = "unknown escape (see the list of \\ classes in docs/languages.md)"
				return -1
			}
			if c.ci {pc_fold_set(&c.prog.nodes[node].set)}
		}
	case '^':
		c.err = "'^' is only allowed as the first character"
		return -1
	case '?', '*', '+', '{':
		c.err = "a quantifier with nothing to repeat"
		return -1
	case ']', '}':
		c.err = "unescaped ']' or '}' (write \\] or \\})"
		return -1
	case:
		c.i += 1
		node = pc_lit(c, ch)
	}
	if c.err != "" || node < 0 {return -1}
	// Quantifier.
	if c.i < len(src) {
		q := src[c.i]
		lo, hi := 1, 1
		has := true
		switch q {
		case '?':
			lo, hi = 0, 1
			c.i += 1
		case '*':
			lo, hi = 0, PAT_UNBOUNDED
			c.i += 1
		case '+':
			lo, hi = 1, PAT_UNBOUNDED
			c.i += 1
		case '{':
			ok: bool
			lo, hi, ok = pc_braces(c)
			if !ok {return -1}
		case:
			has = false
		}
		if has {
			if zero_width {
				c.err = "\\b cannot be repeated"
				return -1
			}
			if c.i < len(src) && (src[c.i] == '?' || src[c.i] == '*' || src[c.i] == '+' || src[c.i] == '{') {
				c.err = "two quantifiers in a row (every quantifier is already possessive)"
				return -1
			}
			nd := &c.prog.nodes[node]
			nd.min = u8(lo)
			nd.max = u16(hi)
		}
	}
	return node
}

@(private = "file")
pc_braces :: proc(c: ^Pat_Compiler) -> (lo, hi: int, ok: bool) {
	src := c.src
	c.i += 1 // '{'
	num :: proc(c: ^Pat_Compiler) -> (v: int, got: bool) {
		for c.i < len(c.src) && c.src[c.i] >= '0' && c.src[c.i] <= '9' {
			v = v * 10 + int(c.src[c.i] - '0')
			if v > 100000 {v = 100000}
			c.i += 1
			got = true
		}
		return
	}
	n, has_n := num(c)
	if !has_n {
		c.err = "'{' must be followed by a number"
		return
	}
	lo, hi = n, n
	if c.i < len(src) && src[c.i] == ',' {
		c.i += 1
		m, has_m := num(c)
		hi = m if has_m else PAT_UNBOUNDED
	}
	if c.i >= len(src) || src[c.i] != '}' {
		c.err = "missing '}'"
		return
	}
	c.i += 1
	if lo > PAT_MAX_REPEAT || (hi != PAT_UNBOUNDED && hi > PAT_MAX_REPEAT) {
		c.err = "a {n,m} count is larger than 255"
		return
	}
	if hi != PAT_UNBOUNDED && hi < lo {
		c.err = "in {n,m}, m is smaller than n"
		return
	}
	if hi == 0 {
		c.err = "{0} matches nothing"
		return
	}
	return lo, hi, true
}

@(private = "file")
pc_class :: proc(c: ^Pat_Compiler) -> i8 {
	src := c.src
	c.i += 1 // '['
	node := pc_new(c, .Class)
	if node < 0 {return -1}
	s: [4]u64
	neg := false
	if c.i < len(src) && src[c.i] == '^' {
		neg = true
		c.i += 1
	}
	items := 0
	for {
		if c.i >= len(src) {
			c.err = "missing ']'"
			return -1
		}
		ch := src[c.i]
		if ch == ']' {break}
		lo: u8
		if ch == '\\' {
			if c.i + 1 >= len(src) {
				c.err = "pattern ends with a lone '\\'"
				return -1
			}
			x := src[c.i + 1]
			c.i += 2
			if x == 't' {
				lo = '\t'
			} else if pc_is_punct(x) {
				lo = x
			} else {
				if _, ok := pc_named_class(&s, x); !ok {
					c.err = "unknown escape in a [...] set"
					return -1
				}
				items += 1
				continue
			}
		} else {
			if ch >= 0x80 {
				c.err = "a [...] set may only list ASCII characters (use . or \\w for others)"
				return -1
			}
			lo = ch
			c.i += 1
		}
		hi := lo
		if c.i + 1 < len(src) && src[c.i] == '-' && src[c.i + 1] != ']' {
			c.i += 1
			h := src[c.i]
			if h == '\\' {
				if c.i + 1 >= len(src) || !pc_is_punct(src[c.i + 1]) {
					c.err = "a range must end in a single character"
					return -1
				}
				h = src[c.i + 1]
				c.i += 2
			} else {
				if h >= 0x80 {
					c.err = "a [...] set may only list ASCII characters (use . or \\w for others)"
					return -1
				}
				c.i += 1
			}
			if h < lo {
				c.err = "a range in a [...] set runs backwards"
				return -1
			}
			hi = h
		}
		pc_set_range(&s, lo, hi)
		items += 1
	}
	c.i += 1 // ']'
	if items == 0 {
		c.err = "empty [] set"
		return -1
	}
	if c.ci {pc_fold_set(&s)}
	if neg {for k in 0 ..< 4 {s[k] = ~s[k]}}
	c.prog.nodes[node].set = s
	return node
}

// FIRST set and nullability of node `n` including its quantifier.
@(private = "file")
pc_first :: proc(p: ^Pat_Prog, n: i8) -> (f: [4]u64, nullable: bool) {
	if n < 0 {return {}, true}
	nd := &p.nodes[n]
	switch nd.kind {
	case .Lit:
		pc_set(&f, nd.ch)
	case .Class:
		f = nd.set
	case .Word_B:
		nullable = true
	case .Seq:
		nullable = true
		for ch := nd.first; ch >= 0; ch = p.nodes[ch].next {
			cf, cn := pc_first(p, ch)
			for k in 0 ..< 4 {f[k] |= cf[k]}
			if !cn {
				nullable = false
				break
			}
		}
	case .Alt:
		for ch := nd.first; ch >= 0; ch = p.nodes[ch].next {
			cf, cn := pc_first(p, ch)
			for k in 0 ..< 4 {f[k] |= cf[k]}
			if cn {nullable = true}
		}
	case .Group:
		f, nullable = pc_first(p, nd.first)
	}
	if nd.min == 0 {nullable = true}
	return
}

// --- matching ---------------------------------------------------------------

Pat_Ctx :: struct {
	prog:         ^Pat_Prog,
	line:         []u8,
	word:         ^[4]u64, // the definition's word bytes, for \b
	steps:        ^int, // shared across every rule on one lexer call
	limit:        int,
	caps:         ^Pat_Caps,
	out_of_steps: bool,
}

@(private = "file")
pm_clear :: #force_inline proc(c: ^Pat_Ctx, nd: ^Pat_Node) {
	if nd.g_lo > nd.g_hi {return}
	for g in nd.g_lo ..= nd.g_hi {c.caps[g] = {-1, -1}}
}

@(private = "file")
pm_is_word :: #force_inline proc(c: ^Pat_Ctx, pos: int) -> bool {
	if pos < 0 || pos >= len(c.line) {return false}
	return pat_in_set(c.word, c.line[pos])
}

// One iteration of node `n` at `pos`, ignoring its quantifier.
@(private = "file")
pm_once :: proc(c: ^Pat_Ctx, n: i8, pos: int) -> (int, bool) {
	c.steps^ += 1
	if c.steps^ > c.limit {
		c.out_of_steps = true
		return pos, false
	}
	nd := &c.prog.nodes[n]
	line := c.line
	switch nd.kind {
	case .Lit:
		if pos < len(line) && line[pos] == nd.ch {return pos + 1, true}
		return pos, false
	case .Class:
		if pos >= len(line) || !pat_in_set(&nd.set, line[pos]) {return pos, false}
		b := line[pos]
		q := pos + 1
		// A whole UTF-8 sequence, never half of one (audit 09-06's codepoint split).
		if b >= 0xC0 {
			more := 1 if b < 0xE0 else (2 if b < 0xF0 else 3)
			for k := 0; k < more && q < len(line) && line[q] & 0xC0 == 0x80; k += 1 {q += 1}
		}
		return q, true
	case .Word_B:
		return pos, pm_is_word(c, pos - 1) != pm_is_word(c, pos)
	case .Seq:
		p := pos
		for ch := nd.first; ch >= 0; ch = c.prog.nodes[ch].next {
			q, ok := pm_node(c, ch, p)
			if !ok {
				pm_clear(c, nd)
				return pos, false
			}
			p = q
		}
		return p, true
	case .Alt:
		// ORDERED CHOICE: the first alternative that matches is committed.
		for ch := nd.first; ch >= 0; ch = c.prog.nodes[ch].next {
			q, ok := pm_node(c, ch, pos)
			if ok {return q, true}
			if c.out_of_steps {return pos, false}
		}
		return pos, false
	case .Group:
		q, ok := pm_node(c, nd.first, pos)
		if ok {c.caps[nd.group] = {i32(pos), i32(q)}}
		return q, ok
	}
	return pos, false
}

// Node `n` with its quantifier: POSSESSIVE -- as many iterations as match, none
// given back.
@(private = "file")
pm_node :: proc(c: ^Pat_Ctx, n: i8, pos: int) -> (int, bool) {
	nd := &c.prog.nodes[n]
	count := 0
	p := pos
	for count < int(nd.max) {
		q, ok := pm_once(c, n, p)
		if !ok {break}
		count += 1
		if q == p {
			// An iteration that consumed nothing would succeed forever: the
			// repetition stops, and the minimum is met.
			count = max(count, int(nd.min))
			break
		}
		p = q
	}
	if c.out_of_steps || count < int(nd.min) {
		pm_clear(c, nd)
		return pos, false
	}
	return p, true
}

// Match `p` at `at`. Captures land in `caps` (group 0 = the whole match); an
// unset group is {-1, -1}. `out_of_steps` reports that the shared budget ran
// out during this attempt, which is a failure the caller must not read as "no
// match here" for anything but colouring (see lex_lang's budget).
pat_match :: proc(p: ^Pat_Prog, line: []u8, at: int, word: ^[4]u64, steps: ^int, limit: int, caps: ^Pat_Caps) -> (end: int, ok: bool, out_of_steps: bool) {
	for g in 0 ..= PAT_MAX_GROUPS {caps[g] = {-1, -1}}
	if p.n == 0 {return at, false, false}
	if p.anchored && at != 0 {return at, false, false}
	c := Pat_Ctx {
		prog  = p,
		line  = line,
		word  = word,
		steps = steps,
		limit = limit,
		caps  = caps,
	}
	end, ok = pm_node(&c, p.root, at)
	if c.out_of_steps {
		for g in 0 ..= PAT_MAX_GROUPS {caps[g] = {-1, -1}}
		return at, false, true
	}
	if ok {caps[0] = {i32(at), i32(end)}}
	return end, ok, false
}
