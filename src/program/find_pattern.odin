// Layer: program -- what a find pattern means. pattern_compile is the only way a
// pattern is compiled: for the scan, for Replace's groups and for the find card's
// reason text. find_machine.odin runs what it makes.
//
// The tree comes from core:text/regex's parser. The rest of that library is not used,
// because it reads an ordinary pattern differently from JavaScript, .NET, PCRE and
// Python, or cannot be stopped while it runs:
//
//   - its tokenizer starts a comment at `#`, stops without a word at a `)` that closes
//     nothing and at a last `\`, reads `\x41` as `x41`, and misreads several classes
//     ([^]], [\w-.], [!-\/]). pattern_text writes the pattern again in the form it
//     reads correctly, or refuses it with a reason;
//   - its compiler takes as few as it can for {n,m}, and ignoring case folds only the
//     two ends of a range ([À-ÿ] then holds č). pattern_node writes the program;
//   - its optimizer joins a negated class with its neighbor (`\W|_` becomes `\W`);
//   - its machine cannot be canceled, and takes memory for each character it reads.
package main

import fmt "src:say"
import "core:mem"
import "core:slice"
import "core:strings"
import rx_parser "src:regex/parser"
import "core:unicode/utf8"
import base "src:base"

// A compiled pattern: a program for find_machine.odin. Everything in it belongs to the
// allocator pattern_compile got.
Pattern :: struct {
	ops:     []Pattern_Op,
	classes: []Pattern_Class,
	groups:  int, // capture groups the pattern declares, NOT counting the whole match
	// The bytes a match can begin with. A search steps over the others without the
	// machine. Not used when the pattern can match nothing at all (`x*`, `^`).
	starts:  [256]bool,
	pass:    [256]bool, // what it steps over: not in `starts`, and not part of a line end
	skip:    bool,
	bol:     bool, // a match can begin at the start of a line only
}

Pattern_Op_Kind :: enum u8 {
	Match,
	Char, // r
	Class, // classes[x]
	Any,
	Jump, // x
	Split, // x, and y after it
	Save, // slot x: 2*g is group g's start, 2*g+1 its end
	Line_Start,
	Line_End,
	Word_Edge,
	No_Word_Edge,
}

Pattern_Op :: struct {
	kind: Pattern_Op_Kind,
	r:    rune,
	x, y: i32,
}

Pattern_Class :: struct {
	ascii:  [utf8.RUNE_SELF]bool,
	ranges: []rx_parser.Rune_Class_Range, // sorted and apart from each other, a negated class already turned round
}

// The longest program. A step of the machine can go over all of it for one character.
PATTERN_MAX_OPS :: 1 << 16
// Groups in groups. The library's parser calls itself for each one.
@(private = "file")
PATTERN_MAX_DEPTH :: 200

Pattern_Fault_Kind :: enum {
	None,
	Unclosed, // a ( with no )
	Unopened, // a ) with no (
	Ends_Early, // a [ with no ], or a \ at the end
	Escape, // \x, \u, \1, \p ...: a letter or digit that is no escape here
	Backward_Range, // [z-a]
	Repeat, // nothing to repeat, or a count of 0
	Unexpected,
	Groups, // more than nine, or too many in each other
	Too_Large,
	Text, // not UTF-8, or a NUL
	No_Memory, // nothing is wrong with the pattern
	Other,
}

Pattern_Fault :: struct {
	kind: Pattern_Fault_Kind,
	at:   int, // byte offset in what the user typed (Unopened, Escape, Backward_Range, Unexpected)
}

// The longest count of a {n,m}, in digits: more is over PATTERN_MAX_OPS
// whatever is repeated, and the library's own number would wrap around.
@(private = "file")
PATTERN_COUNT_DIGITS :: 5

// NO MEMORY IS A FAULT LIKE THE OTHERS, never the end of the program. What is built here
// asks once, at the end (Latch_Mem). The library's parser writes through every pointer it is
// given without a look at it, so all that it can take is there before it starts.
@(optimization_mode = "favor_size")
pattern_compile :: proc(query: []u8, case_sens: bool, allocator: mem.Allocator) -> (p: Pattern, fault: Pattern_Fault) {
	latch := Latch_Mem{backing = allocator}
	context.allocator = {latch_mem_proc, &latch}
	context.temp_allocator = context.allocator
	p, fault = pattern_make(query, case_sens, &latch)
	if latch.failed {return {}, {kind = .No_Memory}}
	return
}

@(private = "file")
pattern_make :: proc(query: []u8, case_sens: bool, latch: ^Latch_Mem) -> (p: Pattern, fault: Pattern_Fault) {
	t := Pattern_Text{src = string(query)}
	if fault = pattern_text(&t); fault.kind != .None || latch.failed {return}
	if len(t.out) > PATTERN_MAX_TEXT {return p, {kind = .Too_Large}}
	room, _ := mem.alloc_bytes_non_zeroed(len(t.out) * PATTERN_TREE_BYTES + 4 << 10)
	if room == nil {return}
	tree_arena: mem.Arena
	mem.arena_init(&tree_arena, room)
	tree: rx_parser.Node
	perr: rx_parser.Error
	{
		context.allocator = mem.arena_allocator(&tree_arena)
		tree, perr = rx_parser.parse(string(t.out[:]), {.Unicode})
	}
	when NEWTPAD_TESTS {pattern_tree_most = max(pattern_tree_most, (tree_arena.peak_used - 4 << 10) / max(len(t.out), 1))}
	if perr != nil {return p, pattern_parse_fault(&t, perr)}

	w := Pattern_Writer{fold = !case_sens}
	pattern_op(&w, .Save, 0)
	pattern_node(&w, tree)
	pattern_op(&w, .Save, 1)
	pattern_op(&w, .Match)
	if w.fault != .None || latch.failed {return p, {kind = w.fault}}
	p.ops, p.classes, p.groups = w.ops[:], w.classes[:], w.groups
	pattern_starts(&p)
	return
}

// The longest text of a pattern, as the library reads it, and the most memory that its tree
// takes for each byte of it: a `\\W` in a class is five ranges in an array that is made
// twice as large each time, and what it leaves behind is not used again.
@(private = "file")
PATTERN_MAX_TEXT :: 1 << 18
PATTERN_TREE_BYTES :: 512
when NEWTPAD_TESTS {
	pattern_tree_most: int // nomemorytest: the most that was taken
}

// An allocator that gives nothing more after the first refusal, and says that there was one.
// (A dynamic arena that got no block hands out bad pointers afterwards.) What was made with
// it must not outlive it.
Latch_Mem :: struct {
	backing: mem.Allocator,
	failed:  bool,
}

latch_mem_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	l := (^Latch_Mem)(data)
	takes := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if takes && size > 0 && l.failed {return nil, .Out_Of_Memory}
	b, err := l.backing.procedure(l.backing.data, mode, size, alignment, old, old_size, loc)
	if takes && size > 0 && (err != nil || raw_data(b) == nil) {
		l.failed = true
		return nil, .Out_Of_Memory
	}
	return b, err
}

// The reason a pattern was refused, in words. `query` is what the user typed.
pattern_fault_text :: proc(query: []u8, f: Pattern_Fault) -> string {
	// Characters, counted from 1: what the user sees in the field.
	col := utf8.rune_count(query[:min(f.at, len(query))]) + 1
	at :: proc(query: []u8, i: int) -> rune {
		if i >= len(query) {return ' '}
		r, _ := utf8.decode_rune(query[i:])
		return r
	}
	switch f.kind {
	case .None:
		return ""
	case .Unclosed:
		return "A ( or [ is not closed"
	case .Unopened:
		return fmt.tprintf("The ) at %d closes nothing", col)
	case .Ends_Early:
		return "The regex is not complete"
	case .Escape:
		return fmt.tprintf("\\%v at %d is not supported", at(query, f.at + 1), col)
	case .Backward_Range:
		return fmt.tprintf("The range at %d is backward", col)
	case .Repeat:
		return "Nothing to repeat"
	case .Unexpected:
		return fmt.tprintf("Unexpected character at %d", col)
	case .Groups:
		return "Too many groups"
	case .Too_Large:
		return "The regex is too large"
	case .Text:
		return "The regex is not valid text"
	case .No_Memory:
		return "There is not enough memory for this search"
	case .Other:
	}
	return "The regex is not valid"
}

// --- the text ---------------------------------------------------------------------

@(private = "file")
Pattern_Text :: struct {
	src: string, // what the user typed
	out: [dynamic]u8, // the same pattern, as the library reads it
	at:  [dynamic]int, // for each byte of `out`, its place in `src`
}

@(private = "file")
pattern_put :: proc(t: ^Pattern_Text, s: string, at: int) {
	for i in 0 ..< len(s) {
		append(&t.out, s[i])
		append(&t.at, at)
	}
}

@(private = "file")
pattern_text :: proc(t: ^Pattern_Text) -> (fault: Pattern_Fault) {
	s := t.src
	open: [dynamic]int
	empty := false // the last thing written was `(`, `(?:` or `|`
	nothing := false // the choice before this one was empty, and `|` came right after it
	for i := 0; i < len(s); {
		was_empty := empty
		empty = false
		defer if !empty {nothing = false}
		switch s[i] {
		case '\\':
			n: int
			_, _, n, fault = pattern_escape(s, i, false)
			if fault.kind != .None {return}
			pattern_put(t, s[i:i + n], i)
			i += n
		case '#': // the library's comment sign
			pattern_put(t, `\#`, i)
			i += 1
		case '[':
			i, fault = pattern_class(t, i)
			if fault.kind != .None {return}
		case '{':
			// Only {n}, {n,}, {n,m} and {,m} repeat. Any other { is a character, as in the
			// other engines; the library would take it for the pattern's end.
			n, long := pattern_count(s[i:])
			if long {return {kind = .Too_Large}}
			if n == 0 {pattern_put(t, `\{`, i)} else {pattern_put(t, s[i:i + n], i)}
			i += max(n, 1)
		case '(':
			append(&open, i)
			if len(open) > PATTERN_MAX_DEPTH {return {kind = .Groups}}
			n := 3 if strings.has_prefix(s[i:], "(?:") else 1
			pattern_put(t, s[i:i + n], i)
			i += n
			empty, nothing = true, false
		case ')':
			if len(open) == 0 {return {kind = .Unopened, at = i}}
			pop(&open)
			// `()` and `(a|)`: the library wants something before the `)`. A boundary or
			// no boundary is true everywhere and takes no character.
			if was_empty {pattern_put(t, `\b|\B`, i)}
			pattern_put(t, ")", i)
			i += 1
		case '|':
			// Empty choices in a row are one: the second is never taken. The library calls
			// itself for each of them, and 20,000 ended the program.
			choice_empty := was_empty || i == 0
			if !(choice_empty && nothing) {pattern_put(t, "|", i)}
			nothing = choice_empty
			i += 1
			empty = true
		case 0:
			return {kind = .Text}
		case:
			pattern_put(t, s[i:i + 1], i)
			i += 1
		}
	}
	if len(open) > 0 {return {kind = .Unclosed}}
	return {}
}

// The escape at s[i]: `set` for a shorthand (\d), else the character `r` it stands for.
// The library reads any other letter or digit as itself, so \x41 would search for
// "x41" and \1 for "1"; those are refused.
@(private = "file")
pattern_escape :: proc(s: string, i: int, in_class: bool) -> (r: rune, set: bool, n: int, fault: Pattern_Fault) {
	if i + 1 >= len(s) {return 0, false, 0, {kind = .Ends_Early}}
	c, size := utf8.decode_rune_in_string(s[i + 1:])
	switch c {
	case 'd', 's', 'w', 'D', 'S', 'W':
		return c, true, 2, {}
	case 'f':
		return '\f', false, 2, {}
	case 'n':
		return '\n', false, 2, {}
	case 'r':
		return '\r', false, 2, {}
	case 't':
		return '\t', false, 2, {}
	case 'b', 'B':
		if !in_class {return c, true, 2, {}} // in a class it is a backspace elsewhere
		return 0, false, 0, {kind = .Escape, at = i}
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9':
		return 0, false, 0, {kind = .Escape, at = i}
	}
	return c, false, 1 + size, {}
}

// The class at s[i] == '['. Written again item by item, because the library
//   - closes it at a first `]` ([^]] means "not ]" everywhere but in JavaScript);
//   - takes a `-` after a shorthand or a range for a range from the last single
//     character ([\w-.], [_a-z-.]);
//   - reads an escaped end of a range as the backslash ([!-\/]), and stops the program
//     on [+-\\].
@(private = "file")
pattern_class :: proc(t: ^Pattern_Text, start: int) -> (i: int, fault: Pattern_Fault) {
	s := t.src
	i = start + 1
	pattern_put(t, "[", start)
	if i < len(s) && s[i] == '^' {
		pattern_put(t, "^", i)
		i += 1
	}
	for first := true; ; first = false {
		if i >= len(s) {return i, {kind = .Ends_Early}}
		if s[i] == ']' && !first {
			pattern_put(t, "]", i)
			return i + 1, {}
		}
		lo, set, n, f := pattern_item(s, i)
		if f.kind != .None {return i, f}
		if set {
			pattern_put(t, s[i:i + n], i)
			i += n
			continue
		}
		// `lo-hi`. A `-` before the closing `]` or a shorthand is a character.
		if j := i + n; j + 1 < len(s) && s[j] == '-' && s[j + 1] != ']' {
			hi, hi_set, hn, hf := pattern_item(s, j + 1)
			if hf.kind != .None {return i, hf}
			if !hi_set {
				if hi < lo {return i, {kind = .Backward_Range, at = i}}
				pattern_put_range(t, lo, hi, i)
				i = j + 1 + hn
				continue
			}
		}
		pattern_put_char(t, lo, i)
		i += n
	}
}

@(private = "file")
pattern_item :: proc(s: string, i: int) -> (r: rune, set: bool, n: int, fault: Pattern_Fault) {
	if s[i] == '\\' {return pattern_escape(s, i, true)}
	r, n = utf8.decode_rune_in_string(s[i:])
	if r == 0 || r == utf8.RUNE_ERROR && n == 1 {fault.kind = .Text}
	return
}

@(private = "file")
pattern_put_char :: proc(t: ^Pattern_Text, r: rune, at: int) {
	switch r {
	case '\\', ']', '^', '-':
		pattern_put(t, `\`, at)
	}
	b, n := utf8.encode_rune(r)
	pattern_put(t, string(b[:n]), at)
}

@(private = "file")
pattern_put_range :: proc(t: ^Pattern_Text, lo, hi: rune, at: int) {
	// The end of a range is read as one plain character, so it cannot be `]` or `\`:
	// those two go in on their own.
	hi := hi
	for hi >= lo && (hi == ']' || hi == '\\') {
		pattern_put_char(t, hi, at)
		hi -= 1
	}
	if hi < lo {return}
	pattern_put_char(t, lo, at)
	b, n := utf8.encode_rune(hi)
	pattern_put(t, "-", at)
	pattern_put(t, string(b[:n]), at)
}

// The length of a {n}, {n,}, {n,m} or {,m} at the start of `s`, or 0. `long`: it is one,
// with a count no pattern can hold.
@(private = "file")
pattern_count :: proc(s: string) -> (n: int, long: bool) {
	digits, run := 0, 0
	comma := false
	for i in 1 ..< len(s) {
		switch s[i] {
		case '0' ..= '9':
			digits += 1
			run += 1
			if run > PATTERN_COUNT_DIGITS {long = true}
		case ',':
			if comma {return 0, false}
			comma = true
			run = 0
		case '}':
			if digits == 0 {return 0, false}
			return i + 1, long
		case:
			return 0, false
		}
	}
	return 0, false
}

@(private = "file")
pattern_parse_fault :: proc(t: ^Pattern_Text, err: rx_parser.Error) -> Pattern_Fault {
	place :: proc(t: ^Pattern_Text, pos: int) -> int {return t.at[pos] if pos < len(t.at) else len(t.src)}
	switch e in err {
	case rx_parser.Expected_Token:
		return {kind = .Unclosed}
	case rx_parser.Invalid_Repetition:
		return {kind = .Repeat}
	case rx_parser.Invalid_Token:
		return {kind = .Unexpected, at = place(t, e.pos)}
	case rx_parser.Invalid_Unicode:
		return {kind = .Text}
	case rx_parser.Too_Many_Capture_Groups:
		return {kind = .Groups}
	case rx_parser.Unexpected_EOF:
		return {kind = .Ends_Early}
	}
	return {kind = .Other}
}

// --- the program --------------------------------------------------------------------

@(private = "file")
Pattern_Writer :: struct {
	ops:       [dynamic]Pattern_Op,
	classes:   [dynamic]Pattern_Class,
	// A repeated part is written once per count, but its classes only once.
	of_node:   map[rawptr]i32,
	of_letter: map[rune]i32,
	groups:    int,
	fold:      bool, // ignore case
	fault:     Pattern_Fault_Kind,
}

@(private = "file")
pattern_op :: proc(w: ^Pattern_Writer, kind: Pattern_Op_Kind, x := 0, y := 0, r := rune(0)) -> (at: int) {
	at = len(w.ops)
	if at >= PATTERN_MAX_OPS {
		w.fault = .Too_Large
		return at - 1
	}
	if n, _ := append(&w.ops, Pattern_Op{kind = kind, r = r, x = i32(x), y = i32(y)}); n != 1 {
		w.fault = .No_Memory
		return max(at - 1, 0)
	}
	return at
}

// Write the program of `n`. A repeat of a repeat (a**, a{2}{3}) is refused: it is an
// error in the other engines, or a kind of repeat this one does not have (a++).
@(private = "file")
@(optimization_mode = "favor_size")
pattern_node :: proc(w: ^Pattern_Writer, n: rx_parser.Node) {
	if w.fault != .None {return}
	switch v in n {
	case ^rx_parser.Node_Rune:
		forms: [base.FOLD_FORMS]rune
		n := base.fold_forms(v.data, &forms) if w.fold else 1
		if n == 1 {
			pattern_op(w, .Char, r = v.data)
			return
		}
		at, ok := w.of_letter[v.data]
		if !ok {
			set: [base.FOLD_FORMS]rx_parser.Rune_Class_Range
			for r, i in forms[:n] {set[i] = {r, r}}
			at = pattern_class_add(w, set[:n], false)
			w.of_letter[v.data] = at
		}
		pattern_op(w, .Class, int(at))
	case ^rx_parser.Node_Rune_Class:
		at, ok := w.of_node[v]
		if !ok {
			set: rx_parser.Rune_Class_Data // a copy: the tree's own memory has no room for more
			append(&set.runes, ..v.runes[:])
			append(&set.ranges, ..v.ranges[:])
			if w.fold {pattern_fold(&set)}
			for r in set.runes {append(&set.ranges, rx_parser.Rune_Class_Range{r, r})}
			at = pattern_class_add(w, set.ranges[:], v.negating)
			w.of_node[v] = at
		}
		pattern_op(w, .Class, int(at))
	case ^rx_parser.Node_Wildcard:
		pattern_op(w, .Any)
	case ^rx_parser.Node_Anchor:
		pattern_op(w, .Line_Start if v.start else .Line_End)
	case ^rx_parser.Node_Word_Boundary:
		pattern_op(w, .No_Word_Edge if v.non_word else .Word_Edge)
	case ^rx_parser.Node_Concatenation:
		for sub in v.nodes {pattern_node(w, sub)}
	case ^rx_parser.Node_Alternation:
		// The tree of a|b|c is ((a|b)|c). A loop: a list of thousands is not a depth of
		// thousands.
		alts := make([dynamic]rx_parser.Node)
		at: rx_parser.Node = v
		for {
			a, more := at.(^rx_parser.Node_Alternation)
			if !more {break}
			append(&alts, a.right)
			at = a.left
		}
		append(&alts, at)
		if len(alts) == 0 {return} // no memory: pattern_compile says so
		ends := make([dynamic]int)
		for k := len(alts) - 1; k > 0; k -= 1 {
			split := pattern_op(w, .Split)
			pattern_node(w, alts[k])
			append(&ends, pattern_op(w, .Jump))
			w.ops[split].x, w.ops[split].y = i32(split + 1), i32(len(w.ops))
		}
		pattern_node(w, alts[0])
		for e in ends {w.ops[e].x = i32(len(w.ops))}
	case ^rx_parser.Node_Group:
		if !v.capture {
			pattern_node(w, v.inner)
			return
		}
		w.groups = max(w.groups, v.capture_id)
		pattern_op(w, .Save, 2 * v.capture_id)
		pattern_node(w, v.inner)
		pattern_op(w, .Save, 2 * v.capture_id + 1)
	case ^rx_parser.Node_Repeat_Zero:
		pattern_repeat(w, v.inner, 0, -1, false)
	case ^rx_parser.Node_Repeat_Zero_Non_Greedy:
		pattern_repeat(w, v.inner, 0, -1, true)
	case ^rx_parser.Node_Repeat_One:
		pattern_repeat(w, v.inner, 1, -1, false)
	case ^rx_parser.Node_Repeat_One_Non_Greedy:
		pattern_repeat(w, v.inner, 1, -1, true)
	case ^rx_parser.Node_Repeat_N:
		pattern_repeat(w, v.inner, max(v.lower, 0), v.upper, false) // -1 is "none"
	case ^rx_parser.Node_Optional:
		// The parser has no {n,m}?: it is an optional {n,m} there. In (?:a{2})? a group
		// stands between the two.
		if rep, ok := v.inner.(^rx_parser.Node_Repeat_N); ok {
			pattern_repeat(w, rep.inner, max(rep.lower, 0), rep.upper, true)
		} else {
			pattern_repeat(w, v.inner, 0, 1, false)
		}
	case ^rx_parser.Node_Optional_Non_Greedy:
		pattern_repeat(w, v.inner, 0, 1, true)
	case ^rx_parser.Node_Match_All_And_Escape: // the library's optimizer makes it
	}
}

// `n`, `lo` to `hi` times (hi < 0: no end). (n(n)?)? and not n?n?: with the second a
// skipped n could still be followed by one, which matters when it is lazy.
@(private = "file")
@(optimization_mode = "favor_size")
pattern_repeat :: proc(w: ^Pattern_Writer, n: rx_parser.Node, lo, hi: int, lazy: bool) {
	#partial switch _ in n {
	case ^rx_parser.Node_Repeat_Zero, ^rx_parser.Node_Repeat_Zero_Non_Greedy, ^rx_parser.Node_Repeat_One, ^rx_parser.Node_Repeat_One_Non_Greedy, ^rx_parser.Node_Repeat_N, ^rx_parser.Node_Optional, ^rx_parser.Node_Optional_Non_Greedy:
		w.fault = .Repeat
		return
	}
	// The choice at op `at` between going on, at the next op, and `out`.
	choice :: proc(w: ^Pattern_Writer, at, out: int, lazy: bool) {
		op := &w.ops[at]
		op.x, op.y = i32(at + 1), i32(out)
		if lazy {op.x, op.y = op.y, op.x}
	}
	back := len(w.ops)
	for _ in 0 ..< lo {
		back = len(w.ops)
		pattern_node(w, n)
		if w.fault != .None {return}
	}
	if hi < 0 && lo > 0 {
		at := pattern_op(w, .Split)
		w.ops[at].x, w.ops[at].y = i32(back), i32(at + 1)
		if lazy {w.ops[at].x, w.ops[at].y = w.ops[at].y, w.ops[at].x}
		return
	}
	if hi < 0 {
		at := pattern_op(w, .Split)
		pattern_node(w, n)
		pattern_op(w, .Jump, at)
		choice(w, at, len(w.ops), lazy)
		return
	}
	skips := make([dynamic]int)
	for _ in lo ..< hi {
		append(&skips, pattern_op(w, .Split))
		pattern_node(w, n)
		if w.fault != .None {return}
	}
	for at in skips {choice(w, at, len(w.ops), lazy)}
}

// --- classes --------------------------------------------------------------------------

@(private = "file")
@(optimization_mode = "favor_size")
pattern_class_add :: proc(w: ^Pattern_Writer, set: []rx_parser.Rune_Class_Range, negate: bool) -> i32 {
	Range :: rx_parser.Rune_Class_Range
	slice.sort_by(set, proc(a, b: Range) -> bool {return a.lower < b.lower})
	joined := make([dynamic]Range)
	for x in set {
		if k := len(joined); k > 0 && x.lower - 1 <= joined[k - 1].upper { 	// no +1: a range can end at max(rune)
			joined[k - 1].upper = max(joined[k - 1].upper, x.upper)
		} else {
			append(&joined, x)
		}
	}
	if negate {
		others := make([dynamic]Range)
		from := rune(0)
		for x in joined {
			if x.lower > from {append(&others, Range{from, x.lower - 1})}
			from = max(from, x.upper + 1) if x.upper < max(rune) else max(rune)
		}
		if from < max(rune) {append(&others, Range{from, max(rune)})}
		joined = others
	}
	c := Pattern_Class{ranges = joined[:]}
	for x in joined {
		for r := x.lower; r <= min(x.upper, utf8.RUNE_SELF - 1); r += 1 {c.ascii[r] = true}
	}
	append(&w.classes, c)
	return i32(len(w.classes) - 1)
}

// Is `r`, a character past ASCII, in the class?
pattern_class_has :: proc(c: ^Pattern_Class, r: rune) -> bool {
	lo, hi := 0, len(c.ranges)
	for lo < hi {
		mid := (lo + hi) / 2
		x := c.ranges[mid]
		switch {
		case r < x.lower:
			hi = mid
		case r > x.upper:
			lo = mid + 1
		case:
			return true
		}
	}
	return false
}

// Add the other forms of every character in a class (base/fold.odin, as in the plain
// search). A range takes them from its own half only, ASCII or past it: K (the Kelvin sign)
// and ſ are forms of `k` and `s`, and [\W] would then hold these two.
@(private = "file")
@(optimization_mode = "favor_size")
pattern_fold :: proc(c: ^rx_parser.Rune_Class_Data) {
	Range :: rx_parser.Rune_Class_Range
	forms: [base.FOLD_FORMS]rune
	for r in c.runes[:len(c.runes)] {append(&c.runes, ..forms[1:base.fold_forms(r, &forms)])}
	count := len(c.ranges) // the ones added below are not folded back
	for i in 0 ..< count {
		x := c.ranges[i]
		at: base.Fold_At
		for l, to in base.fold_next(&at) {
			has_l, has_to := x.lower <= l && l <= x.upper, x.lower <= to && to <= x.upper
			if has_l == has_to {continue}
			if has_to {
				if (l < utf8.RUNE_SELF) == (to < utf8.RUNE_SELF) {append(&c.ranges, Range{l, l})}
				continue
			}
			for r in forms[:base.fold_forms(to, &forms)] {
				if (l < utf8.RUNE_SELF) == (r < utf8.RUNE_SELF) {append(&c.ranges, Range{r, r})}
			}
		}
	}
}

// --- where a match can begin -----------------------------------------------------------

// The first byte of a character past ASCII in UTF-8.
@(private = "file")
pattern_lead :: proc(r: rune) -> int {
	switch {
	case r < 0x800:
		return 0xC0 | int(r >> 6)
	case r < 0x10000:
		return 0xE0 | int(r >> 12)
	}
	return 0xF0 | int(r >> 18)
}

@(private = "file")
pattern_starts :: proc(p: ^Pattern) {
	seen := make([]bool, len(p.ops))
	if len(seen) != len(p.ops) {return} // no memory (pattern_compile)
	todo := make([dynamic]i32)
	// What can be the first character, past every test that takes none. `from_bol`: is
	// anything reached without passing a `^`?
	reach :: proc(p: ^Pattern, seen: []bool, todo: ^[dynamic]i32, through_bol: bool) -> (empty, any: bool) {
		slice.zero(seen)
		append(todo, 0)
		for len(todo) > 0 {
			at := pop(todo)
			if seen[at] {continue}
			seen[at] = true
			op := p.ops[at]
			switch op.kind {
			case .Match:
				empty = true
			case .Jump:
				append(todo, op.x)
			case .Split:
				append(todo, op.x, op.y)
			case .Line_Start:
				if through_bol {append(todo, at + 1)}
			case .Save, .Line_End, .Word_Edge, .No_Word_Edge:
				append(todo, at + 1)
			case .Char, .Class, .Any:
				any = true
			}
		}
		return
	}
	empty, any := reach(p, seen, &todo, false)
	p.bol = !empty && !any
	empty, _ = reach(p, seen, &todo, true)
	p.skip = !empty
	past_ascii := false
	for op, at in p.ops {
		if !seen[at] {continue}
		#partial switch op.kind {
		case .Char:
			b, _ := utf8.encode_rune(op.r)
			p.starts[b[0]] = true
			if op.r == utf8.RUNE_ERROR {past_ascii = true} // a byte that is not UTF-8 reads as this
		case .Class:
			c := &p.classes[op.x]
			for in_it, b in c.ascii {if in_it {p.starts[b] = true}}
			// The first bytes of the characters go up with them.
			for x in c.ranges {
				if x.upper < utf8.RUNE_SELF {continue}
				if x.lower <= utf8.RUNE_ERROR && utf8.RUNE_ERROR <= x.upper {past_ascii = true}
				for b in pattern_lead(max(x.lower, utf8.RUNE_SELF)) ..= pattern_lead(min(x.upper, utf8.MAX_RUNE)) {p.starts[b] = true}
			}
		case .Any:
			p.starts = true
		}
	}
	for b in 0 ..< 256 {
		if past_ascii && b >= utf8.RUNE_SELF {p.starts[b] = true}
		p.pass[b] = b != '\n' && b != '\r' && (p.bol || !p.starts[b])
	}
}
