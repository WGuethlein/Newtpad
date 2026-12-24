// Layer: program -- runs a find pattern (find_pattern.odin) on a document.
//
// A Pike machine: all the ways a match can go are followed at once, one character at a
// time, in the order the pattern prefers them. So the time for a line grows with its
// length and not with a power of it, and nothing is ever gone back over.
//
// It reads the document itself, through a window that moves (Text_Window), and not a
// piece of it that somebody cut out. A line is what the document says a line is, 20
// bytes or 20 GB: `^` is true at its first character only, `$` at its end only, and
// `\b` sees the real characters on both sides. It can be stopped at any character: by a
// cancel, by a limit on its work, or at an offset, and it then says from where a later
// search has to go on (Machine.resume).
package main

import "base:intrinsics"
import "core:mem"
import "core:unicode/utf8"
import base "src:base"

// --- the text -----------------------------------------------------------------------------

// The bytes of `pt` from `lo` to `hi`, in `buf`.
Text_Window :: struct {
	pt:     ^base.Piece_Table,
	buf:    []u8,
	lo, hi: int,
	fault:  bool, // a read was refused or came back short: nothing read since is true
}

// How far before the asked offset a window starts, so that a small step back (the
// character before a match) does not read everything again.
@(private = "file")
WINDOW_BACK :: 1 << 10

@(private = "file")
window_fill :: proc(t: ^Text_Window, i: int) {
	t.lo = max(i - WINDOW_BACK, 0)
	t.hi = t.lo + base.pt_read(t.pt, t.lo, t.buf)
	if t.pt.fault || t.hi <= i && i < t.pt.length {t.fault = true}
}

// The byte at `i`, or 0 outside the document.
window_byte :: proc(t: ^Text_Window, i: int) -> u8 {
	if i < 0 || i >= t.pt.length {return 0}
	if i < t.lo || i >= t.hi {window_fill(t, i)}
	return t.buf[i - t.lo] if i < t.hi else 0
}

// The character at `i` and its length: 0 at the end of the line's TEXT, which is a
// "\n", the "\r" of a "\r\n", or the end of the document. Any other CR is text. A byte
// that is not UTF-8 is a character of its own, as in the rest of the program (base.char_at).
window_rune :: proc(t: ^Text_Window, i: int) -> (r: rune, n: int) {
	// The character, the one before it, and the "\n" after a CR.
	if i < t.lo || i == t.lo && t.lo > 0 || i + utf8.UTF_MAX > t.hi && t.hi < t.pt.length {
		window_fill(t, i)
		if t.fault {return 0, 0}
	}
	if i >= t.hi {return 0, 0}
	b := t.buf[i - t.lo]
	if b < utf8.RUNE_SELF {
		if b == '\n' || b == '\r' && i + 1 < t.hi && t.buf[i + 1 - t.lo] == '\n' {return 0, 0}
		return rune(b), 1
	}
	c := base.char_at(t.buf[i - t.lo:t.hi - t.lo])
	return c.r, c.size
}

// window_rune for the machine's inner loop: a plain ASCII character in the middle of the
// window, which is nearly every one, takes no call. Anything else asks window_rune.
@(private = "file")
window_char :: #force_inline proc(t: ^Text_Window, i: int) -> (r: rune, n: int) #no_bounds_check {
	if i > t.lo && i + utf8.UTF_MAX <= t.hi {
		b := t.buf[i - t.lo]
		if b < utf8.RUNE_SELF && b != '\n' && b != '\r' {return rune(b), 1}
	}
	return window_rune(t, i)
}

// Is `i` inside a character: after its first byte and before its end?
window_inside_rune :: proc(t: ^Text_Window, i: int) -> bool {
	if i <= 0 || i >= t.pt.length || utf8.rune_start(window_byte(t, i)) {return false}
	b: [utf8.UTF_MAX]u8
	for k in 1 ..= min(i, utf8.UTF_MAX - 1) {
		if !utf8.rune_start(window_byte(t, i - k)) {continue}
		have := 0
		for have < len(b) && i - k + have < t.pt.length {
			b[have] = window_byte(t, i - k + have)
			have += 1
		}
		return base.char_at(b[:have]).size > k
	}
	return false
}

// --- the machine --------------------------------------------------------------------------

@(private = "file")
Machine_Threads :: struct {
	at:  []i32, // each one's op: a .Match, or one that takes a character
	cap: []int, // Machine.slots of them for each thread
	n:   int,
}

// A place still to go to while threads are added, or (at < 0) a slot to put back.
@(private = "file")
Machine_Todo :: struct {
	at:   i32,
	slot: i32,
	was:  int,
}

Machine_Stop :: enum {
	None,
	Until, // nothing is alive, and the search has come to `until`
	Work, // Machine.work_max is used up
	Cancel,
	Fault, // the text could not be read (Text_Window.fault)
}

Machine :: struct {
	p:         ^Pattern,
	text:      Text_Window,
	slots:     int, // 1: the start of the match. Else two for each group and the match
	now, next: Machine_Threads,
	mark:      []u32, // the last list (`gen`) an op was put in: it is put in once
	gen:       u32,
	todo:      []Machine_Todo,
	cap:       []int,
	// What a search costs and who can stop it. `work` counts ops: the thread steps, the
	// ops gone over to add threads, and 1 for 16 bytes stepped over.
	work:      int,
	work_max:  int,
	poll:      int, // the work at which to look at `cancel` and `work_max` again
	cancel:    ^bool, // atomic; may be nil
	ask:       proc() -> bool, // machine_groups: has the person stopped it? may be nil
	// The last search's answer.
	best:      []int, // .Match: best[0] is the start, best[1] the end
	end:       int, // .None: the end of the line's text
	resume:    int, // .Stopped: no match starts before this
	stop:      Machine_Stop,
}

// Often enough that a cancel is seen in far less than a frame.
@(private = "file")
MACHINE_POLL :: 1 << 12

// `groups`: machine_groups will ask for them; a machine for machine_find only needs the
// ends of the match. All of it is taken from `allocator`, here and once. Not ok: no memory,
// and it must not run.
machine_make :: proc(p: ^Pattern, pt: ^base.Piece_Table, window: int, groups: bool, allocator: mem.Allocator) -> (m: Machine, ok: bool) #optional_ok {
	latch := Latch_Mem{backing = allocator}
	context.allocator = {latch_mem_proc, &latch}
	k := len(p.ops)
	m.p = p
	m.text = {pt = pt, buf = make([]u8, max(window, 4 * WINDOW_BACK))}
	m.slots = 2 * (p.groups + 1) if groups else 1
	m.now = {at = make([]i32, k), cap = make([]int, k * m.slots)}
	m.next = {at = make([]i32, k), cap = make([]int, k * m.slots)}
	m.mark = make([]u32, k)
	m.todo = make([]Machine_Todo, 2 * k + 2) // each op is gone over once a list: a Split adds one place, a Save one slot
	m.cap = make([]int, m.slots)
	m.best = make([]int, max(m.slots, 2))
	m.work_max = max(int)
	return m, !latch.failed
}

// Can the search go on?
@(private = "file")
machine_check :: proc(m: ^Machine) -> bool {
	if m.cancel != nil && intrinsics.atomic_load(m.cancel) {
		m.stop = .Cancel
		return false
	}
	if m.work > m.work_max {
		m.stop = .Work
		return false
	}
	m.poll = m.work + MACHINE_POLL
	return true
}

// A new list of threads: nothing is marked as put in.
@(private = "file")
machine_list :: #force_inline proc(m: ^Machine) {
	m.gen += 1
	if m.gen == 0 { 	// four billion characters later the marks of the first ones would count again
		mem.zero_slice(m.mark)
		m.gen = 1
	}
}

@(private = "file")
word_rune :: #force_inline proc(r: rune) -> bool {
	switch r {
	case '0' ..= '9', 'A' ..= 'Z', '_', 'a' ..= 'z':
		return true
	}
	return false
}

// Put the thread that goes on from op `from` into `l`, with everything it can get to
// without taking a character, in the pattern's order of preference. m.cap holds its
// slots. The place is `i`; `first` and `last`: the line's text starts or ends there;
// `edge`: a word starts or ends there.
@(private = "file")
machine_add :: proc(m: ^Machine, l: ^Machine_Threads, from: i32, i: int, first, last, edge: bool, $GROUPS: bool) #no_bounds_check {
	ops := m.p.ops
	m.todo[0] = {at = from}
	for k := 1; k > 0; {
		k -= 1
		t := m.todo[k]
		when GROUPS {
			if t.at < 0 {
				m.cap[t.slot] = t.was
				continue
			}
		}
		at := t.at
		for m.mark[at] != m.gen {
			m.mark[at] = m.gen
			m.work += 1
			op := &ops[at]
			switch op.kind {
			case .Jump:
				at = op.x
				continue
			case .Split:
				m.todo[k] = {at = op.y}
				k += 1
				at = op.x
				continue
			case .Save:
				when GROUPS {
					m.todo[k] = {at = -1, slot = op.x, was = m.cap[op.x]}
					k += 1
					m.cap[op.x] = i
				} else {
					if op.x == 0 {m.cap[0] = i}
				}
				at += 1
				continue
			case .Line_Start:
				if first {at += 1;continue}
			case .Line_End:
				if last {at += 1;continue}
			case .Word_Edge:
				if edge {at += 1;continue}
			case .No_Word_Edge:
				if !edge {at += 1;continue}
			case .Match, .Char, .Class, .Any:
				l.at[l.n] = at
				when GROUPS {copy(l.cap[l.n * m.slots:][:m.slots], m.cap)} else {l.cap[l.n] = m.cap[0]}
				l.n += 1
			}
			break
		}
	}
}

@(private = "file")
machine_takes :: #force_inline proc(p: ^Pattern, op: ^Pattern_Op, r: rune) -> bool #no_bounds_check {
	#partial switch op.kind {
	case .Char:
		return op.r == r
	case .Class:
		c := &p.classes[op.x]
		return c.ascii[r] if r < utf8.RUNE_SELF else pattern_class_has(c, r)
	case .Any:
		return true
	}
	return false
}

Machine_Found :: enum {
	None, // no match starts at or after `from` in this line
	Match,
	Stopped, // see Machine.stop and Machine.resume
}

// The first match that starts at or after `from`, in the line that starts at `line`.
// `from` is between two characters of the line's text, or at its end. The search stops
// at `until` as soon as no match can have started before it.
//
// Nothing is left over from the search before: each one starts with no threads.
machine_find :: proc(m: ^Machine, line, from, until: int) -> Machine_Found #no_bounds_check {
	p, t := m.p, &m.text
	now, next := &m.now, &m.next
	now.n = 0
	machine_list(m)
	m.resume = from
	i := from
	matched := false
	r, n := window_char(t, i)
	for {
		if now.n == 0 {
			if matched {return .Match}
			m.resume = i
			// Step over what no match can begin with.
			if n > 0 && (p.bol && i != line || p.skip && !p.bol) {
				// Another place, so a new list: a test that failed at the last one (`\b`)
				// is still marked as gone over.
				machine_list(m)
				for {
					stop := min(t.hi, max(until, i))
					j := i
					for j < stop && p.pass[t.buf[j - t.lo]] {j += 1}
					m.work += (j - i) >> 4
					i = j
					m.resume = i
					if i < stop || i >= t.pt.length || i >= until {break}
					if m.work >= m.poll && !machine_check(m) {return .Stopped}
					window_fill(t, i)
					if t.fault {break}
				}
				r, n = window_char(t, i)
			}
			if n > 0 && i >= until {
				m.stop = .Until
				return .Stopped
			}
		}
		if t.fault {
			m.stop = .Fault
			return .Stopped
		}
		if m.work >= m.poll && !machine_check(m) {return .Stopped}
		m.work += 1

		// A match can begin here too, but one that began before is preferred.
		if !matched && (!p.bol || i == line) && (!p.skip || n > 0 && p.starts[t.buf[i - t.lo]]) {
			left := i > line && word_rune(rune(window_byte(t, i - 1)))
			machine_add(m, now, 0, i, i == line, n == 0, left != (n > 0 && word_rune(r)), false)
		}

		// One character: every thread takes it or ends.
		r2: rune
		n2 := 0
		if n > 0 {r2, n2 = window_char(t, i + n)}
		edge := word_rune(r) != (n2 > 0 && word_rune(r2))
		next.n = 0
		machine_list(m)
		for k in 0 ..< now.n {
			at := now.at[k]
			op := &p.ops[at]
			if op.kind == .Match {
				// The threads after this one are less preferred. Those before it can
				// still find a match that is preferred to this one.
				m.best[0], m.best[1] = now.cap[k], i
				matched = true
				break
			}
			if n > 0 && machine_takes(p, op, r) {
				m.cap[0] = now.cap[k]
				machine_add(m, next, at + 1, i + n, false, n2 == 0, edge, false)
			}
		}
		m.work += now.n
		if n == 0 {
			if t.fault {
				m.stop = .Fault
				return .Stopped
			}
			m.end = i
			return .Match if matched else .None
		}
		now, next = next, now
		i += n
		r, n = r2, n2
	}
}

// The groups of the match that machine_find found at [a, b): m.best[2*g] and
// m.best[2*g + 1] are group g's ends, -1 when it took no part. `line_start`: the line's
// text starts at `a`.
//
// The match that was found is the most preferred one that starts at `a`. So of the ways
// to get from `a` to `b` it is the most preferred too: another one before it would have
// been the match. That is why nothing after `b` is read but the one character that `$`
// and `\b` look at, and a Replace All with groups costs the length of its matches.
machine_groups :: proc(m: ^Machine, a, b: int, line_start: bool) -> (ok: bool) #no_bounds_check {
	p, t := m.p, &m.text
	now, next := &m.now, &m.next
	now.n = 0
	machine_list(m)
	for &x in m.cap {x = -1}
	r, n := window_char(t, a)
	left := !line_start && word_rune(rune(window_byte(t, a - 1)))
	machine_add(m, now, 0, a, line_start, n == 0, left != (n > 0 && word_rune(r)), true)
	steps := 0
	for i := a; now.n > 0 && !t.fault; {
		steps += 1
		if steps & (1 << 10 - 1) == 0 && m.ask != nil && m.ask() {
			m.stop = .Cancel
			return false
		}
		if i >= b {
			for k in 0 ..< now.n {
				if i > b || p.ops[now.at[k]].kind != .Match {continue}
				copy(m.best, now.cap[k * m.slots:][:m.slots])
				return true
			}
			return false
		}
		if n == 0 {return false}
		r2, n2 := window_char(t, i + n)
		edge := word_rune(r) != (n2 > 0 && word_rune(r2))
		next.n = 0
		machine_list(m)
		for k in 0 ..< now.n {
			at := now.at[k]
			if !machine_takes(p, &p.ops[at], r) {continue}
			copy(m.cap, now.cap[k * m.slots:][:m.slots])
			machine_add(m, next, at + 1, i + n, false, n2 == 0, edge, true)
		}
		now, next = next, now
		i += n
		r, n = r2, n2
	}
	return false
}
