// Layer: program -- the line commands and the case commands at several carets (linecmd.odin has
// them for one).
//
// EACH TOUCHED LINE ONCE. Every caret or selection names a region of whole lines, by the rule
// of the one caret (line_region). Regions that have a line in common are one, and for every
// command but Duplicate so are regions right under each other: two lines side by side move,
// go and join as the block that the person sees.
//
// All regions are read first, then every edit is worked out, then all of them are made at once
// (carets_write). So a region that is too large or cannot be read refuses the whole command.
package main

import "core:strings"
import base "src:base"

@(private = "file")
Lines_Region :: struct {
	lo, hi, term: int, // as line_region
	at:           int, // where its bytes are in Lines_Plan.src
	nr:           i32, // the highest number of its carets
	picked:       bool, // one of them has something selected
}

@(private = "file")
Lines_Plan :: struct {
	doc:     ^Document,
	all:     []Caret,
	regions: [dynamic]Lines_Region, // in the order of the text
	src:     [dynamic]u8, // their bytes, one after the other
	out:     [dynamic]u8, // what the edits put in; `edits` names it when it is complete
	edits:   [dynamic]Caret_Edit,
	puts:    [dynamic][2]int, // for each edit its part of `out`
	cased:   [dynamic]int, // Change case: for each edit its region, for plan_map
	mode:    Case_Mode,
	res:     Line_Result,
}

@(private = "file")
plan_free :: proc(p: ^Lines_Plan) {
	delete(p.regions)
	delete(p.src)
	delete(p.out)
	delete(p.edits)
	delete(p.puts)
	delete(p.cased)
}

@(private = "file")
plan_bytes :: proc(p: ^Lines_Plan, r: Lines_Region) -> []u8 {return p.src[r.at:r.at + r.hi - r.lo]}

// The regions of all carets. `blocks`: ones right under each other are one.
@(private = "file")
plan_begin :: proc(doc: ^Document, blocks: bool) -> (p: Lines_Plan) {
	p.doc = doc
	p.all = carets_all(doc)
	for c in p.all {
		sel_lo, sel_hi := caret_span(c)
		if n := len(p.regions); n > 0 && sel_lo >= p.regions[n - 1].lo && sel_hi <= p.regions[n - 1].hi {
			// In the lines of the one before: no need to look for their ends again.
			r := &p.regions[n - 1]
			r.nr, r.picked = max(r.nr, c.nr), r.picked || sel_lo < sel_hi
			continue
		}
		lo, hi, term, res := line_region(doc, sel_lo, sel_hi)
		if res != .Ok {
			p.res = res
			return
		}
		if n := len(p.regions); n > 0 {
			r := &p.regions[n - 1]
			if lo <= r.hi || blocks && r.term > 0 && lo == r.hi + r.term {
				if hi >= r.hi {r.hi, r.term = hi, term}
				r.nr, r.picked = max(r.nr, c.nr), r.picked || sel_lo < sel_hi
				continue
			}
		}
		append(&p.regions, Lines_Region{lo, hi, term, 0, c.nr, sel_lo < sel_hi})
	}
	return
}

@(private = "file")
plan_read :: proc(p: ^Lines_Plan) -> bool {
	if p.res != .Ok {return false}
	total := 0
	for &r in p.regions {
		r.at = total
		total += r.hi - r.lo
	}
	if total > LINE_CMD_MAX_BYTES {
		p.res = .Too_Big
		return false
	}
	resize(&p.src, total)
	if edit_mem_failed(p.doc) {
		p.res = .No_Memory
		return false
	}
	for r in p.regions {base.pt_read(&p.doc.pt, r.lo, plan_bytes(p, r))}
	if base.pt_faulted(&p.doc.pt) {p.res = .Faulted}
	return p.res == .Ok
}

@(private = "file")
plan_put :: proc(p: ^Lines_Plan, at, n: int, parts: ..[]u8) {
	from := len(p.out)
	for s in parts {append(&p.out, ..s)}
	append(&p.edits, Caret_Edit{at = at, n = n})
	append(&p.puts, [2]int{from, len(p.out)})
}

// Make the edits. The carets are where p.all has them by now.
@(private = "file")
plan_write :: proc(p: ^Lines_Plan, kind := Edit_Kind.Replace) -> Line_Result {
	if p.res != .Ok {return p.res}
	if edit_mem_failed(p.doc) {return .No_Memory}
	some := false
	for &e, i in p.edits {
		e.text = p.out[p.puts[i][0]:p.puts[i][1]]
		if e.n > 0 || len(e.text) > 0 {some = true}
	}
	if !some {return .Unchanged}
	if !carets_write(p.doc, p.all, p.edits[:], {step = {kind = kind}}) {return .No_Memory if p.doc.no_memory else .Faulted}
	return .Ok
}

// Where the place `at` of the old text is in the new one: line_map_offset for a long list. `grow`
// is what the edits before each one add.
@(private = "file")
plan_map :: proc(p: ^Lines_Plan, grow: []int, at: int, sticky: bool) -> int {
	lo, hi := 0, len(p.edits) // the first edit that begins after `at`
	for lo < hi {
		mid := (lo + hi) / 2
		if p.edits[mid].at <= at {lo = mid + 1} else {hi = mid}
	}
	if lo == 0 {return at}
	e, m := p.edits[lo - 1], p.puts[lo - 1][1] - p.puts[lo - 1][0]
	switch {
	case e.n == 0:
		return at + grow[lo - 1] + (0 if sticky && e.at == at else m)
	case at < e.at + e.n && len(p.cased) > 0:
		// As far into the word as before, also when a letter in it has become longer.
		head := case_convert(plan_bytes(p, p.regions[p.cased[lo - 1]])[:at - e.at], p.mode, context.temp_allocator)
		return e.at + grow[lo - 1] + len(head)
	case at < e.at + e.n:
		return e.at + grow[lo - 1] + min(at - e.at, m)
	}
	return at + grow[lo - 1] + m - e.n
}

@(private = "file")
plan_move_carets :: proc(p: ^Lines_Plan) {
	grow := make([]int, len(p.edits), context.temp_allocator)
	if edit_mem_refused() {return} // a list is short: the command is refused
	n := 0
	for e, i in p.edits {
		grow[i] = n
		n += p.puts[i][1] - p.puts[i][0] - e.n
	}
	for &c in p.all {
		cursor, anchor := c.cursor, c.anchor
		c.cursor = plan_map(p, grow, cursor, cursor < anchor)
		c.anchor = plan_map(p, grow, anchor, anchor < cursor)
	}
}

// One caret for each region is left.
@(private = "file")
plan_carets_of_regions :: proc(p: ^Lines_Plan, place: proc(p: ^Lines_Plan, r: Lines_Region, i, grow: int) -> (cursor, anchor: int)) {
	if edit_mem_refused() {return}
	grow := 0
	for r, i in p.regions {
		c := Caret{nr = r.nr}
		c.cursor, c.anchor = place(p, r, i, grow)
		p.all[i] = c
		grow += p.puts[i][1] - p.puts[i][0] - p.edits[i].n
	}
	p.all = p.all[:len(p.regions)]
}

// --- the commands ----------------------------------------------------------------------------

carets_line_command :: proc(doc: ^Document, cmd: Command_Id) -> Line_Result {
	#partial switch cmd {
	case .Upper_Case:
		return carets_case(doc, .Upper)
	case .Lower_Case:
		return carets_case(doc, .Lower)
	case .Title_Case:
		return carets_case(doc, .Title)
	}
	token := ""
	if cmd == .Toggle_Line_Comment {
		token = doc_line_comment_token(doc)
		if token == "" {return .No_Comment}
	}
	p: Lines_Plan
	defer plan_free(&p)
	{
		// The carets are put in place outside of this: their list stays, and must not belong
		// to the watch over this command's memory.
		context.allocator, context.temp_allocator = edit_mem_begin()
		p = plan_begin(doc, blocks = cmd != .Duplicate_Line)
		#partial switch cmd {
		case .Duplicate_Line:
			plan_duplicate(&p)
		case .Delete_Line:
			plan_delete(&p)
		case .Move_Line_Up:
			plan_move(&p, -1)
		case .Move_Line_Down:
			plan_move(&p, 1)
		case .Toggle_Line_Comment:
			plan_comment(&p, token)
		case .Trim_Trailing_Whitespace:
			plan_trim(&p)
		case .Join_Lines:
			plan_join(&p)
		}
		if edit_mem_failed(doc) {return .No_Memory}
	}
	return plan_write(&p, .Delete if cmd == .Delete_Line else .Replace)
}

// doc_duplicate_lines: a copy below, and the carets go onto it.
@(private = "file")
plan_duplicate :: proc(p: ^Lines_Plan) {
	if !plan_read(p) {return}
	if 2 * len(p.src) > LINE_CMD_MAX_BYTES {
		p.res = .Too_Big
		return
	}
	k, grow := 0, 0
	for r in p.regions {
		sep := "\r\n" if r.term == 2 else "\n" if r.term == 1 else doc_eol_bytes(p.doc)
		plan_put(p, r.hi, 0, transmute([]u8)sep, plan_bytes(p, r))
		grow += len(sep) + r.hi - r.lo
		for ; k < len(p.all); k += 1 {
			c := &p.all[k]
			if lo, _ := caret_span(c^); lo > r.hi {break}
			c.cursor += grow
			c.anchor += grow
		}
	}
}

// doc_delete_lines: a region and its line break go; on the last line of the text the break before it.
@(private = "file")
plan_delete :: proc(p: ^Lines_Plan) {
	if p.res != .Ok {return}
	for r in p.regions {
		from := r.lo
		if r.term == 0 && r.lo > 0 {from = r.lo - 2 if r.lo >= 2 && base.pt_crlf_at(&p.doc.pt, r.lo - 2) else r.lo - 1}
		plan_put(p, from, r.hi + r.term - from)
	}
	plan_carets_of_regions(p, proc(p: ^Lines_Plan, r: Lines_Region, i, grow: int) -> (cursor, anchor: int) {
		at := p.edits[i].at
		if at < r.lo {
			// It is at the end of the line before now: to the start of that one.
			s, exact := base.pt_line_start_cap(&p.doc.pt, at, LINE_CMD_MAX_BYTES)
			if exact {at = s}
		}
		return at + grow, at + grow
	})
}

// doc_move_lines: each block changes places with the line above or below it. When one of them
// has no such line, none moves, and the lines keep their distance.
@(private = "file")
plan_move :: proc(p: ^Lines_Plan, dir: int) {
	if len(p.regions) == 0 {return}
	doc := p.doc
	last := p.regions[len(p.regions) - 1]
	if dir < 0 && p.regions[0].lo == 0 || dir > 0 && last.hi + last.term >= doc.pt.length {return}
	if !plan_read(p) {return}
	k, total := 0, len(p.src)
	line: [dynamic]u8
	defer delete(line)
	for r in p.regions {
		at := r.hi + r.term if dir > 0 else r.lo - 1
		o_lo, o_hi, o_term, res := line_region(doc, at, at)
		total += o_hi - o_lo
		if res == .Ok && total > LINE_CMD_MAX_BYTES {res = .Too_Big}
		if res != .Ok {
			p.res = res
			return
		}
		resize(&line, o_hi - o_lo)
		if edit_mem_refused() {return}
		base.pt_read(&doc.pt, o_lo, line[:])
		brk :: proc(term: int) -> []u8 {
			crlf := "\r\n"
			return transmute([]u8)crlf[2 - term:]
		}
		shift := o_hi - o_lo
		if dir > 0 {
			plan_put(p, r.lo, o_hi + o_term - r.lo, line[:], brk(r.term), plan_bytes(p, r), brk(o_term))
			shift += r.term
		} else {
			plan_put(p, o_lo, r.hi + r.term - o_lo, plan_bytes(p, r), brk(o_term), line[:], brk(r.term))
			shift = -(shift + o_term)
		}
		for ; k < len(p.all); k += 1 {
			c := &p.all[k]
			if lo, _ := caret_span(c^); lo > r.hi {break}
			c.cursor += shift
			c.anchor += shift
		}
	}
	if base.pt_faulted(&doc.pt) {p.res = .Faulted}
}

// The lines of `buf`: the next one that begins at `s`, its content end, and where the one after it
// begins (past the end of `buf` after the last one).
@(private = "file")
line_next :: proc(buf: []u8, s: int) -> (end, next: int) {
	e := s
	for e < len(buf) && buf[e] != '\n' {e += 1}
	end, next = e, e + 1
	if e < len(buf) && e > s && buf[e - 1] == '\r' {end -= 1}
	return
}

@(private = "file")
line_indent :: proc(buf: []u8, s, end: int) -> int {
	i := s
	for i < end && (buf[i] == ' ' || buf[i] == '\t') {i += 1}
	return i
}

// doc_toggle_line_comment. Whether they all are comments is asked of all lines together, so that
// the command never puts one in here and takes one out there. The column is each block's own.
@(private = "file")
plan_comment :: proc(p: ^Lines_Plan, token: string) {
	if !plan_read(p) {return}
	all, some := true, false
	for r in p.regions {
		buf := plan_bytes(p, r)
		for s := 0; s <= len(buf); {
			end, next := line_next(buf, s)
			if i := line_indent(buf, s, end); i < end {
				some = true
				if !strings.has_prefix(string(buf[i:end]), token) {all = false}
			}
			s = next
		}
	}
	if !some {return}
	for r in p.regions {
		buf := plan_bytes(p, r)
		common := max(int)
		for s := 0; s <= len(buf); {
			end, next := line_next(buf, s)
			if i := line_indent(buf, s, end); i < end {common = min(common, i - s)}
			s = next
		}
		for s := 0; s <= len(buf); {
			end, next := line_next(buf, s)
			i := line_indent(buf, s, end)
			switch {
			case i == end:
			case all:
				n := len(token)
				if i + n < end && buf[i + n] == ' ' {n += 1}
				plan_put(p, r.lo + i, n)
			case:
				plan_put(p, r.lo + s + common, 0, transmute([]u8)token, {' '})
			}
			s = next
		}
	}
	plan_move_carets(p)
}

// doc_trim_trailing, for the touched lines.
@(private = "file")
plan_trim :: proc(p: ^Lines_Plan) {
	if !plan_read(p) {return}
	for r in p.regions {
		buf := plan_bytes(p, r)
		for s := 0; s <= len(buf); {
			end, next := line_next(buf, s)
			t := end
			for t > s && (buf[t - 1] == ' ' || buf[t - 1] == '\t') {t -= 1}
			if t < end {plan_put(p, r.lo + t, end - t)}
			s = next
		}
	}
	plan_move_carets(p)
}

// doc_join_lines: the lines of a block are one line; a block of one line takes the one below it.
@(private = "file")
plan_join :: proc(p: ^Lines_Plan) {
	if p.res != .Ok {return}
	k := 0
	for &r in p.regions {
		if e := base.pt_line_end_cap(&p.doc.pt, r.lo, r.hi - r.lo + 2); e >= r.hi { // one line
			if r.term == 0 {continue} // the last one of the text: nothing is below it
			_, h, term, res := line_region(p.doc, r.hi + r.term, r.hi + r.term)
			if res != .Ok {
				p.res = res
				return
			}
			r.hi, r.term = h, term
		}
		p.regions[k] = r
		k += 1
	}
	if k == 0 {
		p.res = .No_Line_Below
		return
	}
	resize(&p.regions, k)
	if !plan_read(p) {return}
	carets := make([]Caret, k, context.temp_allocator)
	if len(carets) != k {return}
	grow := 0
	for r, n in p.regions {
		buf := plan_bytes(p, r)
		first, blank := -1, true // where the first join is; does the joined line end in a blank, or is it empty?
		from := grow
		for s := 0; s <= len(buf); {
			end, next := line_next(buf, s)
			if end > s {blank = buf[end - 1] == ' ' || buf[end - 1] == '\t'}
			if next > len(buf) {break}
			e2, _ := line_next(buf, next)
			i := line_indent(buf, next, e2)
			space := !blank && i < e2
			plan_put(p, r.lo + end, i - end, {' '} if space else {})
			if first < 0 {first = r.lo + from + end + int(space)}
			grow += int(space) - (i - end)
			blank = blank || space
			s = i
		}
		c := Caret{cursor = first, anchor = first, nr = r.nr}
		if r.picked {c.anchor, c.cursor = r.lo + from, r.hi + grow}
		carets[n] = c
	}
	p.all = carets
}

// doc_change_case: the selection of each caret, or the word it stands at.
@(private = "file")
carets_case :: proc(doc: ^Document, mode: Case_Mode) -> Line_Result {
	p: Lines_Plan
	defer plan_free(&p)
	{
		context.allocator, context.temp_allocator = edit_mem_begin()
		p.doc, p.all = doc, carets_all(doc)
		for c in p.all {
			lo, hi := caret_span(c)
			if lo == hi {
				ok: bool
				lo, hi, ok = word_range_at(doc, c.cursor)
				if !ok {continue}
			}
			if n := len(p.regions); n > 0 && lo < p.regions[n - 1].hi {
				// Two carets in one word, or a word that begins in the selection before it.
				lo = p.regions[n - 1].hi
				if hi <= lo {continue}
			}
			append(&p.regions, Lines_Region{lo = lo, hi = hi})
		}
		p.mode = mode
		if plan_read(&p) {
			for r, i in p.regions {
				out := case_convert(plan_bytes(&p, r), mode)
				if string(out) != string(plan_bytes(&p, r)) {
					plan_put(&p, r.lo, r.hi - r.lo, out)
					append(&p.cased, i)
				}
				delete(out)
			}
			plan_move_carets(&p)
		}
		if edit_mem_failed(doc) {return .No_Memory}
	}
	return plan_write(&p)
}
