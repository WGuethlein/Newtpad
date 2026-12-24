#+build-project-name !product
// Layer: program -- `caretstest`: several carets (carets.odin, carets_cmd.odin).
//
// THE FIRST PART IS RANDOM SESSIONS AGAINST A MODEL. The model's text is a list of whole
// characters, and its carets are places in that list. An edit goes through the carets one by
// one, from the last to the first, and does there what the key does with one caret: the
// slowest way there is, and nothing in it is shared with the program. After every step the
// text, every caret with its direction, the main one and the number of undo steps are
// compared, and at the end the whole history is walked back to the start and forward again.
//
// Where a move is a question of rows and columns (Up, Down, Page Up, Page Down), the model
// asks the program's own code for ONE caret, in a second document: several carets must go
// where each of them would go alone.
//
// CT_SEED moves the seeds, CT_RUNS is their number. The dispatch arm is in test_modes.odin.
package main

import "core:fmt"
import "core:math/rand"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

when NEWTPAD_TESTS {

	@(private = "file")
	ct_chk :: proc(bad: ^int, ok: bool, label: string) {
		if !ok {bad^ += 1}
		fmt.printfln("  %-4s %s", "ok" if ok else "FAIL", label)
	}

	@(private = "file")
	CT_FAMILY :: "\U0001F469\u200d\U0001F469\u200d\U0001F467"
	@(private = "file")
	CT_FLAG :: "\U0001F1E9\U0001F1EA"
	@(private = "file")
	CT_ACCENT :: "e\u0301"
	@(private = "file")
	CT_ACCENT_UP :: "E\u0301"

	// --- the model ---------------------------------------------------------------------------

	@(private = "file")
	Cm_Caret :: struct {
		c, a: int, // places in the list of characters: the caret, and the other end
		nr:   int,
		goal: int, // -1: none
	}

	@(private = "file")
	Cm_State :: struct {
		text:   []string,
		carets: []Cm_Caret, // in the order of the text
	}

	@(private = "file")
	Cm_Run :: enum {
		None,
		Type,
		Newline,
		Back,
		Forward,
	}

	@(private = "file")
	Cm :: struct {
		using now:  Cm_State,
		undo, redo: [dynamic]Cm_State,
		run:        Cm_Run,
		run_many:   bool,
		run_break:  bool,
		eol:        string,
	}

	@(private = "file")
	cm_span :: proc(c: Cm_Caret) -> (lo, hi: int) {return min(c.c, c.a), max(c.c, c.a)}

	@(private = "file")
	cm_copy :: proc(s: Cm_State) -> Cm_State {return {slice.clone(s.text), slice.clone(s.carets)}}

	@(private = "file")
	cm_free :: proc(s: Cm_State) {
		delete(s.text)
		delete(s.carets)
	}

	@(private = "file")
	cm_text :: proc(m: ^Cm) -> string {return strings.concatenate(m.text, context.temp_allocator)}

	@(private = "file")
	cm_main :: proc(m: ^Cm) -> (at: int) {
		for c, i in m.carets {if c.nr > m.carets[at].nr {at = i}}
		return
	}

	// The class of a character for the word keys: blanks, words, signs (base/words.odin's words).
	@(private = "file")
	cm_class :: proc(s: string) -> int {
		b := s[0]
		switch {
		case b == ' ', b == '\t', b == '\r', b == '\n':
			return 0
		case b >= '0' && b <= '9', b >= 'a' && b <= 'z', b >= 'A' && b <= 'Z', b == '_', b >= 0x80:
			return 1
		}
		return 2
	}

	@(private = "file")
	cm_is_break :: proc(s: string) -> bool {return s == "\n" || s == "\r\n"}

	@(private = "file")
	cm_word_left :: proc(t: []string, p: int) -> int {
		p := p
		for p > 0 && cm_class(t[p - 1]) == 0 {p -= 1}
		if p == 0 {return 0}
		k := cm_class(t[p - 1])
		for p > 0 && cm_class(t[p - 1]) == k {p -= 1}
		return p
	}

	@(private = "file")
	cm_word_right :: proc(t: []string, p: int) -> int {
		p := p
		if p >= len(t) {return len(t)}
		if k := cm_class(t[p]); k != 0 {for p < len(t) && cm_class(t[p]) == k {p += 1}}
		for p < len(t) && cm_class(t[p]) == 0 {p += 1}
		return p
	}

	// Two carets meet when they have a character in common, or touch while one of them has
	// nothing selected. Done two at a time, until no two meet.
	@(private = "file")
	cm_put :: proc(m: ^Cm, carets: []Cm_Caret) {
		list := make([dynamic]Cm_Caret, context.temp_allocator)
		append(&list, ..carets)
		for {
			slice.sort_by(list[:], proc(a, b: Cm_Caret) -> bool {
				alo, ahi := cm_span(a)
				blo, bhi := cm_span(b)
				return alo < blo || alo == blo && ahi < bhi
			})
			met := -1
			for i in 1 ..< len(list) {
				alo, ahi := cm_span(list[i - 1])
				blo, bhi := cm_span(list[i])
				if blo < ahi || blo == ahi && (alo == ahi || blo == bhi) {
					met = i
					break
				}
			}
			if met < 0 {break}
			a, b := list[met - 1], list[met]
			late, old := b, a
			if a.nr > b.nr {late, old = a, b}
			alo, ahi := cm_span(a)
			blo, bhi := cm_span(b)
			lo, hi := min(alo, blo), max(ahi, bhi)
			j := late
			if llo, lhi := cm_span(late); llo != lo || lhi != hi {
				way := late if late.c != late.a else old
				j = {c = hi, a = lo, nr = late.nr, goal = -1}
				if way.c < way.a {j.c, j.a = lo, hi}
			}
			list[met - 1] = j
			ordered_remove(&list, met)
		}
		delete(m.carets)
		m.carets = slice.clone(list[:])
	}

	// The text is about to change: a step of the history, or a part of the last one.
	@(private = "file")
	cm_step :: proc(m: ^Cm, run: Cm_Run, breaks: bool) {
		many := len(m.carets) > 1
		some := false
		for c in m.carets {if c.c != c.a {some = true}}
		goes_on := run != .None && run == m.run && many == m.run_many && (!breaks || m.run_break) && !some && len(m.undo) > 0
		if !goes_on {append(&m.undo, cm_copy(m.now))}
		for s in m.redo {cm_free(s)}
		clear(&m.redo)
		m.run, m.run_many, m.run_break = run, many, breaks
	}

	// At each caret, from the last to the first: the characters [lo, hi) become `ins`.
	@(private = "file")
	Cm_Change :: struct {
		lo, hi: int,
		ins:    []string,
	}

	@(private = "file")
	cm_edit :: proc(m: ^Cm, ch: []Cm_Change, run: Cm_Run) {
		any, breaks := false, false
		for c in ch {
			if c.hi > c.lo || len(c.ins) > 0 {any = true}
			if len(c.ins) == 0 {for s in m.text[c.lo:c.hi] {if cm_is_break(s) {breaks = true}}}
		}
		if !any {return}
		run := run
		if run == .Back || run == .Forward {for c in m.carets {if c.c != c.a {run = .None}}}
		cm_step(m, run, breaks)
		carets := slice.clone(m.carets, context.temp_allocator)
		text := make([dynamic]string, context.temp_allocator)
		append(&text, ..m.text)
		#reverse for c, i in ch {
			lo := c.lo
			hi := max(c.hi, lo)
			remove_range(&text, lo, hi)
			inject_at(&text, lo, ..c.ins)
			carets[i].c = lo + len(c.ins)
			carets[i].a, carets[i].goal = carets[i].c, -1
			for &d in carets[i + 1:] {
				d.c += len(c.ins) - (hi - lo)
				d.a = d.c
			}
		}
		delete(m.text)
		m.text = slice.clone(text[:])
		cm_put(m, carets)
	}

	@(private = "file")
	cm_insert :: proc(m: ^Cm, ins: []string, run: Cm_Run) {
		ch := make([]Cm_Change, len(m.carets), context.temp_allocator)
		for c, i in m.carets {
			lo, hi := cm_span(c)
			ch[i] = {lo, hi, ins}
		}
		cm_edit(m, ch, run)
	}

	@(private = "file")
	cm_delete :: proc(m: ^Cm, cmd: Command_Id) {
		ch := make([]Cm_Change, len(m.carets), context.temp_allocator)
		done := 0
		run := Cm_Run.None
		for c, i in m.carets {
			lo, hi := cm_span(c)
			ins: []string
			if lo == hi {
				#partial switch cmd {
				case .Backspace:
					run = .Back
					if lo > 0 {
						lo -= 1
						if m.text[lo] == CT_ACCENT || m.text[lo] == CT_ACCENT_UP { // a letter loses its accent first
							ins = make([]string, 1, context.temp_allocator)
							ins[0] = "e" if m.text[lo] == CT_ACCENT else "E"
						}
					}
				case .Delete_Fwd:
					run = .Forward
					if hi < len(m.text) {hi += 1}
				case .Delete_Word_Back:
					lo = cm_word_left(m.text, lo)
				case .Delete_Word_Fwd:
					hi = cm_word_right(m.text, hi)
					for k in lo ..< hi {
						if cm_is_break(m.text[k]) {
							hi = k if k > lo else k + 1
							break
						}
					}
				}
			}
			lo = max(lo, done)
			hi = max(hi, lo)
			done = hi
			ch[i] = {lo, hi, ins}
		}
		cm_edit(m, ch, run)
	}

	// --- the session -------------------------------------------------------------------------

	@(private = "file")
	Cs :: struct {
		m:    Cm,
		app:  App,
		d:    ^Document,
		w:    plat.Window,
		t:    ^plat.Text,
		log:  [dynamic]string,
		why:  string,
		clip: [][]string, // what the last Copy or Cut took at each caret; nil when something else is on the clipboard
	}

	@(private = "file")
	cs_byte :: proc(m: ^Cm, i: int) -> (n: int) {
		for s in m.text[:i] {n += len(s)}
		return
	}

	@(private = "file")
	cs_place :: proc(m: ^Cm, off: int) -> int {
		n := 0
		for s, i in m.text {
			if n >= off {return i}
			n += len(s)
		}
		return len(m.text)
	}

	@(private = "file")
	cs_same :: proc(s: ^Cs, what: string) -> bool {
		m, d := &s.m, s.d
		got, want := doc_debug_string(d), cm_text(m)
		all := carets_all(d)
		ok := got == want && len(all) == len(m.carets) && len(d.undo) == len(m.undo) && len(d.redo) == len(m.redo)
		if ok {
			at, k := 0, 0
			main := cm_main(m)
			for c, i in m.carets {
				for k < min(c.c, c.a) {at += len(m.text[k]);k += 1}
				lo, hi := cm_span(c)
				to := at
				for q in lo ..< hi {to += len(m.text[q])}
				wc, wa := (to if c.c == hi else at), (to if c.a == hi else at)
				if all[i].cursor != wc || all[i].anchor != wa || (i == main) != (all[i].cursor == d.cursor && all[i].anchor == d.anchor) {ok = false}
			}
		}
		if !ok && s.why == "" {
			b := strings.builder_make()
			fmt.sbprintfln(&b, "%s:", what)
			fmt.sbprintfln(&b, "    text   %q\n    wanted %q", got, want)
			fmt.sbprint(&b, "    carets")
			for c in all {fmt.sbprintf(&b, " %d:%d", c.anchor, c.cursor)}
			fmt.sbprint(&b, "\n    wanted")
			for c in m.carets {fmt.sbprintf(&b, " %d:%d", cs_byte(m, c.a), cs_byte(m, c.c))}
			fmt.sbprintf(&b, "\n    undo %d (wanted %d), redo %d (wanted %d)", len(d.undo), len(m.undo), len(d.redo), len(m.redo))
			s.why = strings.to_string(b)
		}
		return ok
	}

	@(private = "file")
	cs_cmd :: proc(s: ^Cs, cmd: Command_Id, shift := false) {command_dispatch(cmd, {key = .Up, shift = shift}, &s.app, &s.w, s.t, 8)}

	// Where one caret alone goes, by the program's own code for one caret.
	@(private = "file")
	cs_alone :: proc(s: ^Cs, twin: ^Document, c: Cm_Caret, cmd: Command_Id, shift: bool) -> Cm_Caret {
		m := &s.m
		twin.cursor, twin.anchor = cs_byte(m, c.c), cs_byte(m, c.a)
		twin.goal = {}
		if c.goal >= 0 {twin.goal = {on = true, wraps = doc_wraps(twin), col = c.goal, at = twin.cursor, rev = twin.revision, cols = twin.view_cols}}
		#partial switch cmd {
		case .Cursor_Up:
			doc_cursor_up(twin, s.t, shift)
		case .Cursor_Down:
			doc_cursor_down(twin, s.t, shift)
		case .Page_Up:
			doc_cursor_page(twin, s.t, -1, 8, shift)
		case .Page_Down:
			doc_cursor_page(twin, s.t, 1, 8, shift)
		}
		return {c = cs_place(m, twin.cursor), a = cs_place(m, twin.anchor), nr = c.nr, goal = twin.goal.col if twin.goal.on else -1}
	}

	@(private = "file")
	cs_twin :: proc(s: ^Cs) -> ^Document {
		twin := new(Document)
		twin^ = doc_from_content(transmute([]u8)strings.clone(cm_text(&s.m)), "", .UTF8)
		twin.wrap, twin.view_cols, twin.view_rows = s.d.wrap, s.d.view_cols, s.d.view_rows
		return twin
	}

	@(private = "file")
	cs_twin_free :: proc(twin: ^Document) {
		doc_close(twin)
		free(twin)
	}

	@(private = "file")
	CS_CELLS := [?]string{"a", "b", "e", " ", " ", "\t", ".", "(", "1", "\u00e9", "\u65e5", CT_ACCENT, CT_FAMILY, CT_FLAG, "a", "o", "\u00df", "\n", "\n", "\n"}

	@(private = "file")
	cs_step :: proc(s: ^Cs) {
		m, d := &s.m, s.d
		many := len(m.carets) > 1
		what := ""
		was := slice.clone(m.carets, context.temp_allocator)
		moved := false // the main caret went somewhere: with one caret, that ends a run
		pick := rand.int_max(100)
		moves := [?]Command_Id{.Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Word_Left, .Word_Right, .Page_Up, .Page_Down, .Doc_Start, .Doc_End}
		switch {
		case rand.int_max(14) == 0:
			what = cs_clip(s)
		case rand.int_max(40) == 0:
			up := rand.int_max(3) > 0
			what = "Upper Case" if up else "Lower Case"
			cs_cmd(s, .Upper_Case if up else .Lower_Case)
			next := slice.clone(m.text)
			for c in m.carets {
				lo, hi := cm_span(c)
				if lo == hi {lo, hi, _ = cm_word_at(m.text, c.c)}
				for &x in next[lo:hi] {
					small, large := [?]string{"a", "b", "e", "o", "\u00e9", "\u00df", CT_ACCENT}, [?]string{"A", "B", "E", "O", "\u00c9", "\u1e9e", CT_ACCENT_UP}
					for k in 0 ..< len(small) {if x == (small[k] if up else large[k]) {x = large[k] if up else small[k];break}}
				}
			}
			if slice.equal(next, m.text) {
				delete(next)
				break
			}
			cm_step(m, .None, false)
			delete(m.text)
			m.text = next
			for &c in m.carets {c.goal = -1}
		case pick < 22:
			// A letter: each of its code points comes alone, as from the keyboard.
			cell := CS_CELLS[rand.int_max(len(CS_CELLS) - 3)]
			what = fmt.tprintf("type %q", cell)
			if cell == "\t" {
				cs_cmd(s, .Insert_Tab)
				cm_insert(m, {cell}, .Type)
			} else {
				for r in cell {editor_input_rune(&s.app, d, s.t, r)}
				cm_insert(m, {cell}, .Type)
			}
		case pick < 26:
			what = "Enter"
			cs_cmd(s, .Insert_Newline)
			cm_insert(m, {m.eol}, .Newline)
		case pick < 42:
			cmds := [?]Command_Id{.Backspace, .Backspace, .Backspace, .Delete_Fwd, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd}
			cmd := rand.choice(cmds[:])
			what = fmt.tprintf("%v", cmd)
			cs_cmd(s, cmd)
			cm_delete(m, cmd)
		case pick < 64:
			cmd := rand.choice(moves[:])
			shift := rand.int_max(3) == 0
			if (cmd == .Doc_Start || cmd == .Doc_End) && rand.int_max(4) > 0 {cmd = .Cursor_Left} // they end the fun
			what = fmt.tprintf("%v%s", cmd, " with Shift" if shift else "")
			cs_cmd(s, cmd, shift)
			next := slice.clone(m.carets, context.temp_allocator)
			twin: ^Document
			#partial switch cmd {
			case .Cursor_Up, .Cursor_Down, .Page_Up, .Page_Down:
				twin = cs_twin(s)
			}
			for &c in next {
				lo, hi := cm_span(c)
				#partial switch cmd {
				case .Cursor_Left:
					c.c = lo if lo < hi && !shift else max(c.c - 1, 0)
				case .Cursor_Right:
					c.c = hi if lo < hi && !shift else min(c.c + 1, len(m.text))
				case .Cursor_Home:
					for c.c > 0 && !cm_is_break(m.text[c.c - 1]) {c.c -= 1}
				case .Cursor_End:
					for c.c < len(m.text) && !cm_is_break(m.text[c.c]) {c.c += 1}
				case .Word_Left:
					c.c = cm_word_left(m.text, c.c)
				case .Word_Right:
					c.c = cm_word_right(m.text, c.c)
				case .Doc_Start:
					c.c = 0
				case .Doc_End:
					c.c = len(m.text)
				case:
					c = cs_alone(s, twin, c, cmd, shift)
					continue
				}
				c.goal = -1
				if !shift {c.a = c.c}
			}
			if twin != nil {cs_twin_free(twin)}
			moved = many || next[0].c != m.carets[0].c
			cm_put(m, next)
		case pick < 76:
			clicks := 1 if rand.int_max(4) > 0 else rand.int_max(45) + 1
			what = fmt.tprintf("%d x Alt+click", clicks)
			for _ in 0 ..< clicks {
				at := rand.int_max(len(m.text) + 1)
				if clicks == 1 {what = fmt.tprintf("Alt+click at %d", cs_byte(m, at))}
				carets_press(&s.app, d, cs_byte(m, at), 1, false, true)
				hit := -1
				if len(m.carets) > 1 {
					for c, i in m.carets {
						lo, hi := cm_span(c)
						if at >= lo && (at < hi || lo == hi && at == lo) {hit = i;break}
					}
				}
				next := make([dynamic]Cm_Caret, context.temp_allocator)
				append(&next, ..m.carets)
				if hit >= 0 {ordered_remove(&next, hit)} else {append(&next, Cm_Caret{c = at, a = at, nr = m.carets[cm_main(m)].nr + 1, goal = -1})}
				cm_put(m, next[:])
			}
			moved = true
		case pick < 80:
			dir := rand.choice([]int{-1, 1})
			what = "Ctrl+Alt+Up" if dir < 0 else "Ctrl+Alt+Down"
			cs_cmd(s, .Add_Caret_Above if dir < 0 else .Add_Caret_Below)
			moved = true
			from := m.carets[0] if dir < 0 else m.carets[len(m.carets) - 1]
			from.a = from.c
			twin := cs_twin(s)
			to := cs_alone(s, twin, from, .Cursor_Up if dir < 0 else .Cursor_Down, false)
			row :: proc(s: ^Cs, twin: ^Document, at: int) -> int {return eff_row_start(twin, s.t, cs_byte(&s.m, at), twin.view_cols)}
			if row(s, twin, to.c) != row(s, twin, from.c) {
				next := make([dynamic]Cm_Caret, context.temp_allocator)
				append(&next, ..m.carets)
				to.nr = m.carets[cm_main(m)].nr + 1
				append(&next, to)
				cm_put(m, next[:])
			}
			cs_twin_free(twin)
		case pick < 86:
			what = "Ctrl+D"
			cs_cmd(s, .Select_Next_Occurrence)
			moved = true
			cs_next_word(m)
		case pick < 88:
			what = "Ctrl+U"
			cs_cmd(s, .Remove_Last_Caret)
			moved = true
			if many {
				next := make([dynamic]Cm_Caret, context.temp_allocator)
				append(&next, ..m.carets)
				ordered_remove(&next, cm_main(m))
				cm_put(m, next[:])
			}
		case pick < 89:
			what = "Esc"
			cs_cmd(s, .Clear_Selection)
			c := m.carets[cm_main(m)]
			moved = many
			if !many {c.a = c.c}
			cm_put(m, {c})
		case pick < 91:
			at := rand.int_max(len(m.text) + 1)
			what = fmt.tprintf("click at %d", cs_byte(m, at))
			carets_press(&s.app, d, cs_byte(m, at), 1, false, false)
			doc_run_end(d)
			moved = true
			cm_put(m, {{c = at, a = at, goal = -1}})
		case pick < 96:
			what = "undo"
			cs_cmd(s, .Undo)
			moved = cs_history(m, true)
		case:
			what = "redo"
			cs_cmd(s, .Redo)
			moved = cs_history(m, false)
		}
		if moved {m.run = .None}
		goals := strings.builder_make(context.temp_allocator)
		for c in m.carets {fmt.sbprintf(&goals, " %d", c.goal)}
		fmt.sbprint(&goals, " |")
		for c in carets_all(d) {fmt.sbprintf(&goals, " %d", c.goal - 1)}
		append(&s.log, strings.clone(fmt.tprintf("%s (%d carets), columns kept%s", what, len(was), strings.to_string(goals))))
		cs_same(s, what)
	}

	@(private = "file")
	cs_clip_drop :: proc(s: ^Cs) {
		for part in s.clip {delete(part)}
		delete(s.clip)
		s.clip = nil
	}

	// A paste: a caret gets its own part or its own line when there are as many as carets. A line
	// break at the end begins no line.
	@(private = "file")
	cs_paste :: proc(m: ^Cm, all: []string, parts: [][]string) {
		n, own := len(m.carets), parts
		if len(own) != n {
			lines := make([dynamic][]string, context.temp_allocator)
			from := 0
			for c, i in all {
				if c == m.eol {append(&lines, all[from:i]);from = i + 1}
			}
			if from < len(all) {append(&lines, all[from:])}
			own = lines[:]
		}
		if n == 1 || len(own) != n {
			cm_insert(m, all, .None)
			return
		}
		ch := make([]Cm_Change, n, context.temp_allocator)
		for c, i in m.carets {
			lo, hi := cm_span(c)
			ch[i] = {lo, hi, own[i]}
		}
		cm_edit(m, ch, .None)
	}

	// Copy, Cut or Paste. The clipboard has the line breaks of Windows.
	@(private = "file")
	cs_clip :: proc(s: ^Cs) -> (what: string) {
		m := &s.m
		n := len(m.carets)
		if s.clip != nil && rand.int_max(3) > 0 {
			all := make([dynamic]string, context.temp_allocator)
			for part, i in s.clip {
				if i > 0 {append(&all, m.eol)}
				append(&all, ..part)
			}
			cs_cmd(s, .Paste)
			cs_paste(m, all[:], s.clip)
			return fmt.tprintf("Paste of the %d parts copied", len(s.clip))
		}
		if rand.int_max(2) == 0 {
			cut := rand.int_max(3) > 0
			what = "Cut" if cut else "Copy"
			some := false
			sb := strings.builder_make(context.temp_allocator)
			for c, i in m.carets {
				lo, hi := cm_span(c)
				if lo < hi {some = true}
				if i > 0 {strings.write_string(&sb, m.eol)}
				for x in m.text[lo:hi] {strings.write_string(&sb, x)}
			}
			plat.clipboard_set_text(nil, "what was there")
			cs_cmd(s, .Cut if cut else .Copy)
			got := plat.clipboard_read(nil, context.temp_allocator).text
			if want := strings.to_string(sb) if some else "what was there"; got != want && s.why == "" {s.why = fmt.aprintf("%s: %q is on the clipboard, wanted %q", what, got, want)}
			cs_clip_drop(s)
			if some && n > 1 {
				s.clip = make([][]string, n)
				for c, i in m.carets {
					lo, hi := cm_span(c)
					s.clip[i] = slice.clone(m.text[lo:hi])
				}
			}
			if cut && some {cm_delete(m, .None)}
			return
		}
		cs_clip_drop(s)
		// As many lines as carets, now and then with a line break at the end, or some other number.
		k := n if rand.int_max(2) == 0 else 1 + rand.int_max(4)
		end := rand.int_max(3) == 0
		lines := make([][]string, k, context.temp_allocator)
		all := make([dynamic]string, context.temp_allocator)
		sb := strings.builder_make(context.temp_allocator)
		for &l, i in lines {
			l = make([]string, rand.int_max(4), context.temp_allocator)
			for &c in l {c = CS_CELLS[rand.int_max(len(CS_CELLS) - 3)]}
			if i > 0 {append(&all, m.eol);strings.write_string(&sb, "\r\n")}
			append(&all, ..l)
			for c in l {strings.write_string(&sb, c)}
		}
		if end {append(&all, m.eol);strings.write_string(&sb, "\r\n")}
		text := strings.to_string(sb)
		what = fmt.tprintf("Paste of %q", text)
		plat.clipboard_set_text(nil, text)
		cs_cmd(s, .Paste)
		if text != "" {cs_paste(m, all[:], nil)}
		return
	}

	// One step back or forward, and whether there was one.
	@(private = "file")
	cs_history :: proc(m: ^Cm, back: bool) -> bool {
		from, to := &m.undo, &m.redo
		if !back {from, to = to, from}
		if len(from) == 0 {return false}
		append(to, m.now)
		m.now = pop(from)
		for &c in m.carets {c.goal = -1}
		return true
	}

	// Ctrl+D: a word of the model is a run of word characters, and the next one is looked for
	// character by character.
	@(private = "file")
	cm_word_at :: proc(t: []string, p: int) -> (lo, hi: int, ok: bool) {
		p := p
		if p >= len(t) || cm_class(t[p]) != 1 {
			if p > 0 && cm_class(t[p - 1]) == 1 {p -= 1} else {return}
		}
		lo, hi = p, p
		for lo > 0 && cm_class(t[lo - 1]) == 1 {lo -= 1}
		for hi < len(t) && cm_class(t[hi]) == 1 {hi += 1}
		return lo, hi, true
	}

	@(private = "file")
	cs_next_word :: proc(m: ^Cm) {
		main := m.carets[cm_main(m)]
		lo, hi := cm_span(main)
		if lo == hi {
			if _, _, ok := cm_word_at(m.text, main.c); !ok {return}
			next := slice.clone(m.carets, context.temp_allocator)
			for &c in next {
				if c.c != c.a {continue}
				if l, h, ok := cm_word_at(m.text, c.c); ok {c = {c = h, a = l, nr = c.nr, goal = -1}}
			}
			cm_put(m, next)
			return
		}
		n := hi - lo
		needle := strings.concatenate(m.text[lo:hi], context.temp_allocator)
		whole := true
		for t in m.text[lo:hi] {if cm_class(t) != 1 {whole = false}}
		edge :: proc(t: []string, at: int) -> bool {return at < 0 || at >= len(t) || cm_class(t[at]) != 1}
		if whole && !(edge(m.text, lo - 1) && edge(m.text, hi)) {whole = false}
		// Found in the bytes, as the program finds: "e" is in an "e" with an accent, too.
		text := strings.concatenate(m.text, context.temp_allocator)
		from := cs_byte(m, hi)
		best := -1
		for turn in 0 ..< 2 {
			a, b := (from if turn == 0 else 0), (len(text) if turn == 0 else from)
			look: for i in a ..< b {
				if !strings.has_prefix(text[i:], needle) || i + len(needle) > b {continue}
				if i < len(text) && !utf8.rune_start(text[i]) {continue}
				p, q := cs_floor(m, i), cs_place(m, i + len(needle))
				if whole {
					l := i > 0 && cm_class(text[i - 1:i]) == 1
					r := i + len(needle) < len(text) && cm_class(text[i + len(needle):][:1]) == 1
					if l || r {continue}
				}
				for c in m.carets {
					clo, chi := cm_span(c)
					if clo < chi && p < chi && clo < q {continue look}
				}
				best = p
				n = q - p
				break
			}
			if best >= 0 {break}
		}
		if best < 0 {return}
		next := make([dynamic]Cm_Caret, context.temp_allocator)
		append(&next, ..m.carets)
		append(&next, Cm_Caret{c = best + n, a = best, nr = main.nr + 1, goal = -1})
		cm_put(m, next[:])
	}

	@(private = "file")
	cs_floor :: proc(m: ^Cm, off: int) -> int {
		n := 0
		for s, i in m.text {
			if n + len(s) > off {return i}
			n += len(s)
		}
		return len(m.text)
	}

	@(private = "file")
	cs_run :: proc(t: ^plat.Text, seed: u64, steps: int) -> (why: string, log: []string, most: int) {
		context.random_generator = rand.default_random_generator()
		rand.reset(seed)
		s := new(Cs)
		s.t = t
		s.m.eol = "\r\n" if rand.int_max(3) == 0 else "\n"
		n := rand.int_max(90) if rand.int_max(4) > 0 else rand.int_max(500)
		cells := make([]string, n)
		for &c in cells {
			c = rand.choice(CS_CELLS[:])
			if c == "\n" {c = s.m.eol}
		}
		s.m.text = cells
		s.m.carets = make([]Cm_Caret, 1)
		s.m.carets[0].goal = -1
		s.app.settings = settings_default()
		app_new_scratch(&s.app)
		s.d = app_active(&s.app)
		doc_close(s.d)
		s.d^ = doc_from_content(transmute([]u8)strings.clone(cm_text(&s.m)), "", .UTF8)
		s.d.eol = .CRLF if s.m.eol == "\r\n" else .LF
		s.d.view_rows = 8
		s.d.wrap = rand.int_max(2) == 0
		s.d.view_cols = rand.int_max(30) + 8
		first := cm_text(&s.m)
		first = strings.clone(first)
		defer delete(first)
		for _ in 0 ..< steps {
			cs_step(s)
			most = max(most, len(s.m.carets))
			free_all(context.temp_allocator)
			if s.why != "" {break}
		}
		// All the way back, and all the way forward again.
		for _ in 0 ..< 2 {
			for s.why == "" && len(s.m.undo) > 0 {
				cs_cmd(s, .Undo)
				cs_history(&s.m, true)
				cs_same(s, "undo to the start")
				free_all(context.temp_allocator)
			}
			if s.why == "" && doc_debug_string(s.d) != first {s.why = strings.clone("the first text did not come back")}
			for s.why == "" && len(s.m.redo) > 0 {
				cs_cmd(s, .Redo)
				cs_history(&s.m, false)
				cs_same(s, "redo to the end")
				free_all(context.temp_allocator)
			}
		}
		if s.why == "" && g_carets_overlap > 0 {s.why = strings.clone("an edit was refused, because two parts of it lay over each other")}
		why, log = s.why, s.log[:]
		cs_clip_drop(s)
		app_destroy(&s.app)
		for x in s.m.undo {cm_free(x)}
		for x in s.m.redo {cm_free(x)}
		delete(s.m.undo)
		delete(s.m.redo)
		cm_free(s.m.now)
		free(s)
		return
	}

	@(private = "file")
	ct_env :: proc(name: string, or: int) -> int {
		if v := os.get_env(name, context.temp_allocator); v != "" {if n, ok := strconv.parse_int(v); ok {return n}}
		return or
	}

	@(private = "file")
	ct_model :: proc(bad: ^int, t: ^plat.Text) {
		runs, seed0 := ct_env("CT_RUNS", 300), ct_env("CT_SEED", 1)
		STEPS :: 220
		t0 := time.tick_now()
		most, done := 0, 0
		for k in 0 ..< runs {
			why, log, m := cs_run(t, u64(seed0 + k), STEPS)
			most = max(most, m)
			done += len(log)
			if why != "" {
				fmt.printfln("  seed %d, step %d, %s", seed0 + k, len(log), why)
				for l in log[max(0, len(log) - 12):] {fmt.printfln("      %s", l)}
				ct_chk(bad, false, "random sessions against the model")
				return
			}
			for l in log {delete(l)}
			delete(log)
		}
		ct_chk(bad, most > 15, fmt.tprintf("%d random sessions with %d steps, up to %d carets: text, carets and undo steps are the model's (%.0f s)", runs, done, most, time.duration_seconds(time.tick_since(t0))))
	}

	// --- the rules, one by one ----------------------------------------------------------------

	@(private = "file")
	ct_app :: proc(text: string) -> (a: ^App, d: ^Document) {
		a = new(App)
		menu_init(&a.menu)
		a.settings = settings_default()
		app_new_scratch(a)
		d = app_active(a)
		doc_close(d)
		d^ = doc_from_content(transmute([]u8)strings.clone(text), "", .UTF8)
		d.eol = .CRLF if strings.contains(text, "\r\n") else .LF
		d.wrap, d.view_rows, d.view_cols = false, 10, 80
		return
	}

	@(private = "file")
	ct_done :: proc(a: ^App) {
		app_destroy(a)
		free(a)
	}

	@(private = "file")
	ct_at :: proc(d: ^Document, places: ..int) {
		doc_select_range(d, places[0], places[0])
		for p in places[1:] {carets_add(d, p, p)}
	}

	@(private = "file")
	ct_type :: proc(a: ^App, d: ^Document, t: ^plat.Text, s: string) {for r in s {editor_input_rune(a, d, t, r)}}

	@(private = "file")
	ct_text :: proc(d: ^Document) -> string {return strings.clone(doc_debug_string(d), context.temp_allocator)}

	@(private = "file")
	ct_cmd :: proc(a: ^App, t: ^plat.Text, cmd: Command_Id, shift := false) {
		w: plat.Window
		command_dispatch(cmd, {key = .Up, shift = shift}, a, &w, t, 10)
	}

	// A list of carets counts for the text and the main caret it was made for, and for nothing else.
	@(private = "file")
	ct_stale :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a list that is not of this text any more --")
		Way :: struct {
			name: string,
			run:  proc(a: ^App, d: ^Document, t: ^plat.Text),
		}
		for way in ([]Way {
				{"text put in above them by somebody else", proc(a: ^App, d: ^Document, t: ^plat.Text) {
						was, anchor := d.cursor, d.anchor
						doc_replace_range(d, 0, 0, transmute([]u8)string("NEW "))
						d.cursor, d.anchor = was, anchor
					}},
				{"the main caret moved by somebody else", proc(a: ^App, d: ^Document, t: ^plat.Text) {d.cursor, d.anchor = 1, 1}},
				{"a step of Find", proc(a: ^App, d: ^Document, t: ^plat.Text) {
						append(&d.find.query, "two")
						find_open(d, false, true)
						find_wait(d)
						find_step(a, d, true)
					}},
				{"Replace All", proc(a: ^App, d: ^Document, t: ^plat.Text) {
						append(&d.find.query, "o")
						append(&d.find.replace, "0")
						find_open(d, true, true)
						find_wait(d)
						find_replace_all(d)
					}},
				{"the filter", proc(a: ^App, d: ^Document, t: ^plat.Text) {d.filter = true}},
				{"Read view", proc(a: ^App, d: ^Document, t: ^plat.Text) {d.md_mode = .Preview}},
				{"the table", proc(a: ^App, d: ^Document, t: ^plat.Text) {d.table = true}},
				{"field wrap", proc(a: ^App, d: ^Document, t: ^plat.Text) {d.field_wrap = true}},
				{"a column rectangle", proc(a: ^App, d: ^Document, t: ^plat.Text) {block_set_from_points(d, t, 0, 1, 4, 2)}},
				{"Select All", proc(a: ^App, d: ^Document, t: ^plat.Text) {ct_cmd(a, t, .Select_All)}},
				{"a click", proc(a: ^App, d: ^Document, t: ^plat.Text) {carets_press(a, d, 2, 1, false, false)}},
				{"a click on the main caret", proc(a: ^App, d: ^Document, t: ^plat.Text) {carets_press(a, d, d.cursor, 1, false, false)}},
				{"a click with Shift", proc(a: ^App, d: ^Document, t: ^plat.Text) {carets_press(a, d, 2, 1, true, false)}},
				{"Esc", proc(a: ^App, d: ^Document, t: ^plat.Text) {ct_cmd(a, t, .Clear_Selection)}},
				{"a screen reader's selection", proc(a: ^App, d: ^Document, t: ^plat.Text) {doc_select_range(d, 0, 3)}},
				{"another line ending", proc(a: ^App, d: ^Document, t: ^plat.Text) {doc_set_line_ending(d, .CRLF)}},
			}) {
			a, d := ct_app("one\ntwo\nthree\nfour\n")
			ct_at(d, 5, 9, 15)
			had := carets_count(d)
			way.run(a, d, t)
			ct_chk(bad, had == 3 && !carets_on(d) && carets_count(d) == 1, fmt.tprintf("%s: one caret (%d before, %d after)", way.name, had, carets_count(d)))
			ct_done(a)
			free_all(context.temp_allocator)
		}
	}

	// Once they are over they stay over, also when the main caret comes back to its place.
	@(private = "file")
	ct_no_return :: proc(bad: ^int, t: ^plat.Text) {
		a, d := ct_app("cat dog cat cat cat\n")
		defer ct_done(a)
		append(&d.find.query, "cat")
		find_open(d, false, true)
		find_wait(d)
		focus_region_set(a, d, .Editor)
		doc_select_range(d, 0, 3)
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_cmd(a, t, .Select_Next_Occurrence)
		had, at := carets_count(d), d.cursor
		ct_cmd(a, t, .Find_Step_Next)
		away := d.cursor
		ct_cmd(a, t, .Find_Step_Prev)
		ct_type(a, d, t, "x")
		ct_chk(bad, had == 3 && at == 15 && away == 19 && ct_text(d) == "cat dog cat x cat\n", fmt.tprintf("a step of Find and one back: %d carets before, and a letter goes to one place: %q", had, ct_text(d)))
	}

	@(private = "file")
	ct_undo :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- undo steps --")
		a, d := ct_app("one\ntwo\nthree\n")
		defer ct_done(a)
		first := ct_text(d)
		ct_at(d, 3, 7, 13)
		ct_type(a, d, t, "abc")
		ct_chk(bad, ct_text(d) == "oneabc\ntwoabc\nthreeabc\n" && len(d.undo) == 1, fmt.tprintf("three letters at three carets are one step: %q, %d steps", ct_text(d), len(d.undo)))
		ct_chk(bad, d.state_count == 3, fmt.tprintf("...and the history counts three keys (%d)", d.state_count))
		ct_type(a, d, t, "e")
		pieces := base.pt_piece_count(&d.pt)
		for _ in 0 ..< 200 {ct_type(a, d, t, "x")}
		ct_chk(bad, base.pt_piece_count(&d.pt) == pieces, fmt.tprintf("...and 200 more add no part to the tree (%d, %d)", pieces, base.pt_piece_count(&d.pt)))
		ct_cmd(a, t, .Clear_Selection)
		ct_type(a, d, t, "Z")
		ct_chk(bad, len(d.undo) == 2, fmt.tprintf("a letter after Esc is a step of its own (%d)", len(d.undo)))
		ct_cmd(a, t, .Undo)
		ct_cmd(a, t, .Undo)
		ct_chk(bad, ct_text(d) == first && carets_count(d) == 3 && d.cursor == 13, fmt.tprintf("undo brings the text and the three carets back (%d, main at %d)", carets_count(d), d.cursor))
		ct_type(a, d, t, "!")
		ct_chk(bad, ct_text(d) == "one!\ntwo!\nthree!\n", fmt.tprintf("...and they work: %q", ct_text(d)))
	}

	@(private = "file")
	ct_limit :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the limit --")
		a, d := ct_app(strings.repeat("ab ", 40, context.temp_allocator))
		defer ct_done(a)
		carets_max = 5
		defer carets_max = CARETS_MAX
		doc_select_range(d, 0, 2)
		for _ in 0 ..< 4 {ct_cmd(a, t, .Select_Next_Occurrence)}
		ct_chk(bad, carets_count(d) == 5 && a.notice == "", fmt.tprintf("five carets (%d), and nothing is said (%q)", carets_count(d), a.notice))
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_chk(bad, carets_count(d) == 5 && a.notice == "There can be no more than 5 carets.", fmt.tprintf("the sixth is refused: %d, %q", carets_count(d), a.notice))
		a.notice = ""
		carets_press(a, d, 100, 1, false, true)
		ct_chk(bad, carets_count(d) == 5 && a.notice == "There can be no more than 5 carets.", fmt.tprintf("...with Alt+click too: %d, %q", carets_count(d), a.notice))
		ct_type(a, d, t, "x")
		ct_chk(bad, ct_text(d) == strings.concatenate({"x x x x x ", strings.repeat("ab ", 35, context.temp_allocator)}, context.temp_allocator), fmt.tprintf("...and the five go on working: %q", ct_text(d)[:20]))
	}

	@(private = "file")
	ct_refused :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- what cannot be done is not done by halves --")
		{
			a, d := ct_app("one\ntwo\nthree\n")
			ct_at(d, 3, 7, 13)
			was := ct_text(d)
			for cmd in ([]Command_Id{.Backspace, .Delete_Fwd, .Delete_Word_Back, .Insert_Newline, .Insert_Tab, .Cursor_Left, .Cursor_End}) {
				d.pt.fault = true // a part of the file came back as zeros
				ct_cmd(a, t, cmd)
				ct_chk(bad, ct_text(d) == was && carets_count(d) == 3 && d.cursor == 13 && len(d.undo) == 0, fmt.tprintf("a part of the file cannot be read, %v: nothing changed", cmd))
				d.pt.fault = false
			}
			ct_done(a)
		}
		{
			a, d := ct_app("b\na\nc\n")
			ct_at(d, 0, 2)
			was := ct_text(d)
			ct_cmd(a, t, .Sort_Lines)
			ct_chk(bad, ct_text(d) == was && carets_count(d) == 2 && a.notice == "Sort Lines works with one caret only. Press Escape first.", fmt.tprintf("Sort Lines says why not: %q", a.notice))
			ct_done(a)
		}
		for v in ([]struct {name: string, view: Carets_View, set: proc(d: ^Document)}{
			{"the filter view", .Filter, proc(d: ^Document) {d.filter = true}},
			{"Read view", .Read_Only, proc(d: ^Document) {d.md_mode = .Preview}},
		}) {
			a, d := ct_app("a a a a\n")
			doc_select_range(d, 0, 1)
			v.set(d)
			carets_make_command(a, d, t, .Select_Next_Occurrence)
			ct_chk(bad, carets_count(d) == 1 && len(d.more.list) == 0 && a.notice == carets_view_note(d) && a.notice != "", fmt.tprintf("Ctrl+D in %s: %q", v.name, a.notice))
			ct_done(a)
		}
	}

	@(private = "file")
	ct_field_wrap :: proc(bad: ^int, t: ^plat.Text) {
		a, d := ct_app("a b a b a\n")
		defer ct_done(a)
		d.field_wrap = true
		doc_select_range(d, 0, 1)
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_chk(bad, d.anchor == 4 && d.cursor == 5 && len(d.more.list) == 0 && a.notice == "", fmt.tprintf("with field wrap Ctrl+D moves its one selection on, as before (%d:%d, %q)", d.anchor, d.cursor, a.notice))
		carets_press(a, d, 2, 1, false, true)
		ct_cmd(a, t, .Add_Caret_Below)
		ct_chk(bad, d.cursor == 2 && len(d.more.list) == 0 && a.notice == "Several carets need field wrap off. Press Alt+Shift+Z.", fmt.tprintf("...a click with Alt puts the caret there, and Ctrl+Alt+Down says %q", a.notice))
	}

	// The first row of the view stays on its text when lines above it change.
	@(private = "file")
	ct_view :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the view --")
		text := strings.repeat("line of text\n", 60, context.temp_allocator)
		a, d := ct_app(text)
		defer ct_done(a)
		L :: 13
		ct_at(d, 0, 5 * L + 3, 40 * L)
		d.top = 35 * L
		ct_cmd(a, t, .Insert_Newline)
		ct_chk(bad, d.top == 35 * L + 2, fmt.tprintf("two lines more above the view: its first row is still line 35's text (%d, want %d)", d.top, 35 * L + 2))
		ct_cmd(a, t, .Undo)
		d.top = 40 * L // the row that the last caret is at the start of
		ct_type(a, d, t, "x")
		ct_chk(bad, d.top == 40 * L + 2, fmt.tprintf("a letter at the start of the first row does not push it out (%d, want %d)", d.top, 40 * L + 2))
		ct_cmd(a, t, .Undo)
		ct_at(d, 39 * L + L - 1, 40 * L, 50 * L)
		d.top = 40 * L
		ct_cmd(a, t, .Backspace)
		row := eff_row_start(d, t, d.top, d.view_cols)
		ct_chk(bad, d.top == row, fmt.tprintf("the line break above the first row goes: the view begins at a row (%d, row %d)", d.top, row))
	}

	// What the carets of one move remember of the rows for each other (Row_Memo) is what each finds
	// alone: in lines longer than a scan goes, with indents, tabs and wide letters, with and
	// without word wrap.
	@(private = "file")
	ct_rows :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the rows that many carets share --")
		context.random_generator = rand.default_random_generator()
		rand.reset(91)
		wrong, done, far := "", 0, 0
		for run in 0 ..< 60 {
			sb := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< 12 {
				strings.write_string(&sb, rand.choice([]string{"", "", "    ", "\t\t", "                    "}))
				words := rand.choice([]int{0, 3, 40, 400, 3000}) // the bound of a loop is asked each time
				for _ in 0 ..< words {
					strings.write_string(&sb, rand.choice([]string{"word ", "word ", "a ", "longer_word_with_no_space ", "\t", "\u65e5\u672c", "e\u0301 ", CT_FAMILY}))
				}
				strings.write_string(&sb, "\r\n" if run % 3 == 0 else "\n")
			}
			a, d := ct_app(strings.to_string(sb))
			b, e := ct_app(strings.to_string(sb))
			for x in ([]^Document{d, e}) {x.wrap, x.view_cols, x.view_rows = run % 2 == 0, 30 + run, 10}
			at: [40]int
			for &p in at {p = base.whole_land(&d.pt, rand.int_max(d.pt.length + 1))}
			top := eff_row_start(d, t, rand.int_max(d.pt.length + 1), d.view_cols)
			for cmd in ([]Command_Id{.Cursor_Up, .Cursor_Down, .Page_Up, .Page_Down}) {
				doc_select_range(d, at[0], at[0])
				for p in at[1:] {carets_add(d, p, p)}
				all := carets_all(d)
				d.top = top
				ct_cmd(a, t, cmd, shift = true) // with a selection two carets in one place stay apart
				want := make([dynamic]Caret, context.temp_allocator)
				for c in all {
					doc_select_range(e, c.cursor, c.cursor)
					e.top = top
					ct_cmd(b, t, cmd, shift = true)
					append(&want, Caret{cursor = e.cursor, anchor = e.anchor, nr = c.nr})
					if e.cursor - base.pt_line_start(&e.pt, e.cursor) > WRAP_START_CAP {far += 1}
				}
				carets_put(e, want[:])
				got := carets_all(d)
				same := len(got) == carets_count(e)
				if same {for c, i in carets_all(e) {if c.cursor != got[i].cursor || c.anchor != got[i].anchor {same = false}}}
				if !same || d.more.memo != nil {wrong = fmt.tprintf("run %d, %v, %d columns, wrap %v", run, cmd, d.view_cols, d.wrap)}
				done += len(all)
				carets_end(d)
				carets_end(e)
			}
			ct_done(a)
			ct_done(b)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "" && done > 8000 && far > 500, fmt.tprintf("%d carets went up or down as one alone does, %d of them far into a long line%s%s", done, far, ": " if wrong != "" else "", wrong))
	}

	// Bookmarks, line numbers and the number of lines, after the edits at once and after the same
	// edits one by one in another document.
	@(private = "file")
	ct_marks :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- bookmarks and line numbers --")
		context.random_generator = rand.default_random_generator()
		rand.reset(77)
		wrong, done := "", 0
		for run in 0 ..< 60 {
			sb := strings.builder_make(context.temp_allocator)
			for i in 0 ..< 400 + rand.int_max(3000) {fmt.sbprintf(&sb, "%s%d\n", strings.repeat("w ", rand.int_max(60), context.temp_allocator), i)}
			a, d := ct_app(strings.to_string(sb))
			b, e := ct_app(strings.to_string(sb))
			doc_index_start(d)
			doc_index_start(e)
			for !doc_index_done(d) || !doc_index_done(e) {time.sleep(50 * time.Microsecond)}
			for _ in 0 ..< 12 {
				at := rand.int_max(d.pt.length)
				doc_bookmark_toggle_at(d, at)
				doc_bookmark_toggle_at(e, at)
			}
			doc_select_range(d, 0, 0)
			for _ in 0 ..< 30 {
				at := rand.int_max(d.pt.length)
				if rand.int_max(3) == 0 {at = base.pt_line_start(&d.pt, at)}
				to := at if rand.int_max(3) > 0 else min(at + rand.int_max(300), d.pt.length)
				carets_add(d, to, at)
			}
			for _ in 0 ..< 6 {
				cmd := rand.choice([]Command_Id{.None, .Insert_Newline, .Backspace, .Delete_Fwd, .Cursor_Home})
				all := slice.clone(carets_all(d), context.temp_allocator)
				#reverse for c in all {
					if cmd == .Cursor_Home {break}
					e.cursor, e.anchor = c.cursor, c.anchor
					if cmd == .None {editor_input_rune(b, e, t, 'q')} else {ct_cmd(b, t, cmd)}
				}
				if cmd == .None {editor_input_rune(a, d, t, 'q')} else {ct_cmd(a, t, cmd)}
				done += 1
				if ct_text(d) != ct_text(e) {wrong = fmt.tprintf("run %d, %v: another text", run, cmd)}
				if !slice.equal(d.bookmarks[:], e.bookmarks[:]) {wrong = fmt.tprintf("run %d, %v: bookmarks %v, one by one %v", run, cmd, d.bookmarks[:], e.bookmarks[:])}
				if doc_line_count(d) != doc_line_count(e) {wrong = fmt.tprintf("run %d, %v: %d lines, one by one %d", run, cmd, doc_line_count(d), doc_line_count(e))}
				text := ct_text(d)
				for _ in 0 ..< 10 {
					at := rand.int_max(len(text) + 1)
					n, exact := doc_line_no_at(d, at)
					if !exact || n != strings.count(text[:at], "\n") {wrong = fmt.tprintf("run %d, %v: line %d (exact %v) at %d", run, cmd, n, exact, at)}
				}
				if wrong != "" {break}
			}
			ct_done(a)
			ct_done(b)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "", fmt.tprintf("%d edits at up to 31 carets move bookmarks and line numbers as the same edits one by one do%s%s", done, ": " if wrong != "" else "", wrong))
	}

	// Texts in which anything can join its neighbor: accents, joiners and halves of flags alone. One
	// caret in each line, so none reaches the next one, and each has to end where one caret alone
	// does.
	@(private = "file")
	ct_joins :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- characters that join their neighbor --")
		context.random_generator = rand.default_random_generator()
		rand.reset(9)
		parts := [?]rune{'e', 'a', ' ', '.', 0x301, 0x301, 0x200d, 0x1F469, 0x1F467, 0x1F1E9, 0x1F1EA, 0xFE0F, 0x0915, 0x094D, 0x1100, 0x1161, 0x11A8, 0x0600}
		cmds := [?]Command_Id{.None, .None, .None, .Backspace, .Backspace, .Delete_Fwd, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd, .Cursor_Left, .Cursor_Right}
		wrong, done := "", 0
		for run in 0 ..< 1500 {
			LINES :: 4
			sb := strings.builder_make(context.temp_allocator)
			at: [LINES]int
			for k in 0 ..< LINES {
				from := strings.builder_len(sb)
				for _ in 0 ..< 1 + rand.int_max(8) {strings.write_rune(&sb, rand.choice(parts[:]))}
				to := strings.builder_len(sb)
				strings.write_string(&sb, "x\n") // a letter, so that no caret takes the line break
				at[k] = from + rand.int_max(to - from + 1)
			}
			a, d := ct_app(strings.to_string(sb))
			b, e := ct_app(strings.to_string(sb))
			for &p in at {p = base.whole_land(&d.pt, p)}
			ct_at(d, at[0], at[1], at[2], at[3])
			alone := at
			typed: [LINES]Typed_End
			for _ in 0 ..< 5 {
				cmd := rand.choice(cmds[:])
				r := rand.choice(parts[:])
				if cmd == .None {editor_input_rune(a, d, t, r)} else {ct_cmd(a, t, cmd)}
				#reverse for p, k in alone {
					n := e.pt.length
					e.cursor, e.anchor, e.typed, e.goal = p, p, typed[k], {}
					if e.typed.caret == p && e.typed.end > 0 {e.typed.rev = e.revision}
					if cmd == .None {editor_input_rune(b, e, t, r)} else {ct_cmd(b, t, cmd)}
					alone[k], typed[k] = e.cursor, {}
					if cmd == .None {typed[k] = e.typed}
					for q in k + 1 ..< LINES {
						alone[q] += e.pt.length - n
						typed[q].end += e.pt.length - n
						typed[q].caret += e.pt.length - n
					}
				}
				done += 1
				got: [LINES]int
				for c, i in carets_all(d) {if i < LINES {got[i] = c.cursor}}
				four := carets_count(d) == LINES && strings.count(ct_text(e), "\n") == LINES
				if !four {break} // a line break went: they reach each other, which is the model's part
				if ct_text(d) != ct_text(e) || got != alone {wrong = fmt.tprintf("run %d, %v %r: %q %v, one by one %q %v", run, cmd, r, ct_text(d), got, ct_text(e), alone)}
				if wrong != "" {break}
			}
			ct_done(a)
			ct_done(b)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "", fmt.tprintf("%d keys at four carets in such texts do what they do at one%s%s", done, ": " if wrong != "" else "", wrong))
	}

	// --- the line commands against a list of lines ----------------------------------------------

	// The commands as a person would explain them, on a list of lines: which lines are touched, and
	// what becomes of them.
	@(private = "file")
	ct_lines_model :: proc(lines: []string, touched: []bool, cmd: Command_Id) -> []string {
		out := make([dynamic]string, context.temp_allocator)
		n := len(lines)
		trail :: proc(s: string) -> string {return strings.trim_right(s, " \t")}
		lead :: proc(s: string) -> string {return strings.trim_left(s, " \t")}
		block :: proc(touched: []bool, i: int) -> (end: int) {
			end = i
			for end < len(touched) && touched[end] {end += 1}
			return
		}
		#partial switch cmd {
		case .Delete_Line:
			for l, i in lines {if !touched[i] {append(&out, l)}}
		case .Trim_Trailing_Whitespace:
			for l, i in lines {append(&out, trail(l) if touched[i] else l)}
		case .Move_Line_Up, .Move_Line_Down:
			append(&out, ..lines)
			last := n - 1
			if cmd == .Move_Line_Down && lines[n - 1] == "" && n > 1 && !touched[n - 1] {last = n - 2} // what is after the last line break is no line to change places with
			if cmd == .Move_Line_Up && touched[0] || cmd == .Move_Line_Down && (touched[last] || touched[n - 1]) {return out[:]}
			for i := 0; i < n; {
				if !touched[i] {i += 1;continue}
				e := block(touched, i)
				if cmd == .Move_Line_Up {
					l := out[i - 1]
					copy(out[i - 1:], out[i:e])
					out[e - 1] = l
				} else {
					l := out[e]
					copy(out[i + 1:], slice.clone(out[i:e], context.temp_allocator))
					out[i] = l
				}
				i = e
			}
		case .Toggle_Line_Comment:
			all, some := true, false
			for l, i in lines {
				if !touched[i] || lead(l) == "" {continue}
				some = true
				if !strings.has_prefix(lead(l), "#") {all = false}
			}
			for i := 0; i < n; {
				if !touched[i] {append(&out, lines[i]);i += 1;continue}
				e := block(touched, i)
				common := max(int)
				for l in lines[i:e] {if lead(l) != "" {common = min(common, len(l) - len(lead(l)))}}
				for l in lines[i:e] {
					switch {
					case lead(l) == "":
						append(&out, l)
					case all && some:
						k := len(l) - len(lead(l))
						rest := l[k + 1:]
						if strings.has_prefix(rest, " ") {rest = rest[1:]}
						append(&out, strings.concatenate({l[:k], rest}, context.temp_allocator))
					case:
						append(&out, strings.concatenate({l[:common], "# ", l[common:]}, context.temp_allocator))
					}
				}
				i = e
			}
		case .Join_Lines:
			for i := 0; i < n; {
				if !touched[i] {append(&out, lines[i]);i += 1;continue}
				e := block(touched, i)
				if e == i + 1 {e = min(e + 1, n)}
				l := lines[i]
				for x in lines[i + 1:e] {
					x := lead(x)
					l = strings.concatenate({l, x if x == "" || l == "" || l != trail(l) else strings.concatenate({" ", x}, context.temp_allocator)}, context.temp_allocator)
				}
				append(&out, l)
				i = e
			}
		}
		return out[:]
	}

	@(private = "file")
	ct_lines :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the line commands --")
		context.random_generator = rand.default_random_generator()
		rand.reset(21)
		cmds := [?]Command_Id{.Delete_Line, .Trim_Trailing_Whitespace, .Move_Line_Up, .Move_Line_Down, .Toggle_Line_Comment, .Join_Lines}
		some := [?]string{"", "", "a", "bb c", "  in", "\tx", "# done", "  # x", "#y", "end  ", "z \t", "   ", "caf\u00e9"}
		counts: [Command_Id]int
		wrong := ""
		for run in 0 ..< 20_000 {
			brk := "\r\n" if run % 4 == 0 else "\n"
			lines := make([]string, 1 + rand.int_max(9), context.temp_allocator)
			for &l in lines {l = rand.choice(some[:])}
			text := strings.join(lines, brk, context.temp_allocator)
			a, d := ct_app(text)
			d.eol = .CRLF if brk == "\r\n" else .LF
			d.file_type = .Python
			touched := make([]bool, len(lines), context.temp_allocator)
			first := true
			for _ in 0 ..< 2 + rand.int_max(4) {
				p := base.whole_land(&d.pt, rand.int_max(len(text) + 1))
				q := p if rand.int_max(3) > 0 else base.whole_land(&d.pt, rand.int_max(len(text) + 1))
				if first {doc_select_range(d, p, q)} else {carets_add(d, q, p)}
				first = false
			}
			if !carets_on(d) {
				ct_done(a)
				free_all(context.temp_allocator)
				continue
			}
			line_at :: proc(text: string, p: int) -> int {return strings.count(text[:p], "\n")}
			lines_alike :: proc(cmd: Command_Id) -> bool {return cmd == .Move_Line_Up || cmd == .Move_Line_Down} // two equal lines change places
			for c in carets_all(d) {
				lo, hi := caret_span(c)
				if hi > lo && text[hi - 1] == '\n' {hi -= 1} // the line that it only reaches the start of is not taken
				for l in line_at(text, lo) ..= line_at(text, hi) {touched[l] = true}
			}
			cmd := rand.choice(cmds[:])
			before := slice.clone(carets_all(d), context.temp_allocator)
			ct_cmd(a, t, cmd)
			want := strings.join(ct_lines_model(lines, touched, cmd), brk, context.temp_allocator)
			got := ct_text(d)
			steps := 0 if got == text else 1
			if got != want {wrong = fmt.tprintf("run %d, %v of %q at %v: %q, wanted %q", run, cmd, text, before, got, want)}
			if len(d.undo) != steps && !(len(d.undo) == 1 && lines_alike(cmd)) {wrong = fmt.tprintf("run %d, %v: %d undo steps", run, cmd, len(d.undo))}
			for c in carets_all(d) {
				for p in ([]int{c.cursor, c.anchor}) {
					if p < 0 || p > d.pt.length || base.whole_land(&d.pt, p) != p {wrong = fmt.tprintf("run %d, %v: a caret at %d of %q", run, cmd, p, got)}
				}
			}
			if steps == 1 {
				ct_cmd(a, t, .Undo)
				if ct_text(d) != text || !slice.equal(carets_all(d), before) {wrong = fmt.tprintf("run %d, %v: undo gives %q", run, cmd, ct_text(d))}
				counts[cmd] += 1
			}
			ct_done(a)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		least := max(int)
		for c in cmds {least = min(least, counts[c])}
		ct_chk(bad, wrong == "" && least > 900, fmt.tprintf("six line commands at several carets do what they do to a list of lines (each more than %d times)%s%s", least, ": " if wrong != "" else "", wrong))
	}

	// Where the carets do not reach each other, a command does what it does at each of them alone,
	// and leaves each caret where it leaves the one.
	@(private = "file")
	ct_alone :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- each as if it were alone --")
		context.random_generator = rand.default_random_generator()
		rand.reset(33)
		cmds := [?]Command_Id{.Duplicate_Line, .Delete_Line, .Join_Lines, .Trim_Trailing_Whitespace, .Move_Line_Up, .Move_Line_Down, .Upper_Case, .Lower_Case, .Title_Case, .Toggle_Line_Comment}
		some := [?]string{"", "word", "Two words", "  in  ", "caf\u00e9 STRASSE", "\tx", "a.b c"}
		wrong, done := "", 0
		for run in 0 ..< 6000 {
			brk := "\r\n" if run % 3 == 0 else "\n"
			PARTS :: 3
			sb := strings.builder_make(context.temp_allocator)
			at: [PARTS][2]int
			for k in 0 ..< PARTS {
				strings.write_string(&sb, strings.concatenate({"above", brk}, context.temp_allocator))
				from := strings.builder_len(sb)
				strings.write_string(&sb, rand.choice(some[:]))
				to := strings.builder_len(sb)
				strings.write_string(&sb, strings.concatenate({brk, "below ", brk, "far", brk}, context.temp_allocator))
				at[k] = {from + rand.int_max(to - from + 1), from + rand.int_max(to - from + 1)}
				if rand.int_max(2) == 0 {at[k][1] = at[k][0]}
			}
			a, d := ct_app(strings.to_string(sb))
			b, e := ct_app(strings.to_string(sb))
			d.file_type, e.file_type = .Python, .Python
			for &p in at {p = {base.whole_land(&d.pt, p[0]), base.whole_land(&d.pt, p[1])}}
			cmd := rand.choice(cmds[:])
			if cmd == .Toggle_Line_Comment || cmd == .Trim_Trailing_Whitespace {for &p in at {if p[0] == p[1] && cmd == .Trim_Trailing_Whitespace {p = {p[0], p[0]}}}}
			doc_select_range(d, at[0][1], at[0][0])
			for p in at[1:] {carets_add(d, p[0], p[1])}
			want: [PARTS][2]int
			bare := false
			#reverse for p, k in at {
				e.cursor, e.anchor = p[0], p[1]
				if p[0] == p[1] {bare = true}
				n := e.pt.length
				ct_cmd(b, t, cmd)
				want[k] = {e.cursor, e.anchor}
				for q in k + 1 ..< PARTS {want[q] += e.pt.length - n}
			}
			// With nothing selected the one caret trims the whole text.
			if cmd == .Trim_Trailing_Whitespace && bare {ct_done(a);ct_done(b);free_all(context.temp_allocator);continue}
			ct_cmd(a, t, cmd)
			got: [PARTS][2]int
			for c, i in carets_all(d) {if i < PARTS {got[i] = {c.cursor, c.anchor}}}
			done += 1
			if ct_text(d) != ct_text(e) || got != want || carets_count(d) != PARTS {wrong = fmt.tprintf("run %d, %v of %q at %v: %q %v, one by one %q %v", run, cmd, strings.to_string(sb), at, ct_text(d), got, ct_text(e), want)}
			ct_done(a)
			ct_done(b)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "" && done > 5000, fmt.tprintf("%d line and case commands at three carets do what they do at each one alone%s%s", done, ": " if wrong != "" else "", wrong))
	}

	@(private = "file")
	ct_clip :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the clipboard --")
		{
			a, d := ct_app("one two\nthree four\nfive six\n")
			for p, i in ([][2]int{{3, 0}, {13, 8}, {23, 19}}) {if i == 0 {doc_select_range(d, p[1], p[0])} else {carets_add(d, p[0], p[1])}}
			ct_cmd(a, t, .Cut)
			clip := plat.clipboard_read(nil, context.temp_allocator).text
			ct_chk(bad, ct_text(d) == " two\n four\n six\n" && clip == "one\nthree\nfive" && len(d.undo) == 1, fmt.tprintf("Cut: %q, and on the clipboard %q", ct_text(d), clip))
			ct_cmd(a, t, .Cursor_End)
			ct_cmd(a, t, .Paste)
			ct_chk(bad, ct_text(d) == " twoone\n fourthree\n sixfive\n" && len(d.undo) == 2, fmt.tprintf("...and pasted: a line for each: %q", ct_text(d)))
			plat.clipboard_set_text(nil, "A\r\nB")
			ct_cmd(a, t, .Paste)
			ct_chk(bad, strings.has_prefix(ct_text(d), " twooneA\nB\n fourthreeA\nB\n"), fmt.tprintf("two lines at three carets: all of it at each: %q", ct_text(d)))
			ct_done(a)
		}
		{
			// A cell copied in Excel comes with a line break. It begins no line, or the last caret lost
			// what was selected and got nothing for it.
			a, d := ct_app("a = PRICE\nb = PRICE;\n")
			doc_select_range(d, 4, 9)
			carets_add(d, 19, 14)
			plat.drive_clip_set("42\r\n")
			ct_cmd(a, t, .Paste)
			ct_chk(bad, ct_text(d) == "a = 42\n\nb = 42\n;\n", fmt.tprintf("one line with its line break at two selections: all of it at each: %q", ct_text(d)))
			ct_cmd(a, t, .Undo)
			plat.drive_clip_set("42\r\n43\r\n")
			ct_cmd(a, t, .Paste)
			ct_chk(bad, ct_text(d) == "a = 42\nb = 43;\n", fmt.tprintf("two lines with their line breaks: one for each: %q", ct_text(d)))
			ct_done(a)
		}
		{
			// Each caret gets back what it gave, also whole lines and nothing at all.
			TEXT :: "one\ntwo\nthree\nfour\nfive\n"
			a, d := ct_app(TEXT)
			lines :: proc(d: ^Document) {
				doc_select_range(d, 0, 4)
				carets_add(d, 14, 8)
				carets_add(d, 19, 19)
			}
			lines(d)
			ct_cmd(a, t, .Cut)
			cut := ct_text(d)
			ct_cmd(a, t, .Paste)
			ct_chk(bad, cut == "two\nfour\nfive\n" && ct_text(d) == TEXT && carets_count(d) == 3, fmt.tprintf("whole lines cut at three carets and pasted: %q", ct_text(d)))
			b, e := ct_app("x\r\ny\r\nz")
			e.eol = .CRLF
			ct_at(e, 0, 3, 6)
			ct_cmd(b, t, .Paste)
			ct_chk(bad, ct_text(e) == "one\r\nx\r\nthree\r\ny\r\nz", fmt.tprintf("...in a file with the other line breaks: %q", ct_text(e)))
			ct_done(b)
			// Only while the clipboard is what these carets gave.
			clip := strings.clone(plat.clipboard_read(nil, context.temp_allocator).text, context.temp_allocator)
			paste :: proc(a: ^App, d: ^Document, t: ^plat.Text) -> string {
				doc_select_range(d, 0, 0)
				carets_add(d, 4, 4)
				carets_add(d, 8, 8)
				ct_cmd(a, t, .Paste)
				text := strings.clone(ct_text(d), context.temp_allocator)
				ct_cmd(a, t, .Undo)
				return text
			}
			own := paste(a, d, t)
			plat.drive_clip_set("One\n\nthree\n\n") // as long as the other
			other := paste(a, d, t)
			ct_chk(bad, len(clip) == 12 && own == "one\none\nthree\ntwo\nthree\nfour\nfive\n" && other == "One\n\nthree\n\none\nOne\n\nthree\n\ntwo\nOne\n\nthree\n\nthree\nfour\nfive\n", fmt.tprintf("another program's text of the same length: all of it at each: %q, %q, %q", clip, own, other))
			lines(d)
			ct_cmd(a, t, .Copy)
			b, e = ct_app(clip)
			doc_select_range(e, 0, len(clip))
			ct_cmd(b, t, .Copy) // the same text, and it is one piece now
			ct_done(b)
			same := paste(a, d, t)
			ct_chk(bad, strings.has_prefix(same, "one\n\nthree\n\none\none\n\nthree"), fmt.tprintf("the same text copied at one caret: all of it at each: %q", same))
			ct_done(a)
		}
		{
			// Nothing selected: Copy and Cut leave the clipboard and the text alone.
			a, d := ct_app("one\ntwo\n")
			ct_at(d, 1, 5)
			plat.clipboard_set_text(nil, "kept")
			ct_cmd(a, t, .Copy)
			ct_cmd(a, t, .Cut)
			clip := plat.clipboard_read(nil, context.temp_allocator).text
			ct_chk(bad, clip == "kept" && ct_text(d) == "one\ntwo\n" && len(d.undo) == 0, fmt.tprintf("nothing selected: the clipboard keeps %q", clip))
			// Too long for all of them: refused whole.
			plat.clipboard_set_text(nil, strings.repeat("x", CARETS_PASTE_MAX / 2 + 1, context.temp_allocator))
			ct_cmd(a, t, .Paste)
			ct_chk(bad, ct_text(d) == "one\ntwo\n" && a.notice == "The text was not pasted. At 2 carets it is longer than 256 MB.", fmt.tprintf("128 MB at two carets: %q", a.notice))
			ct_done(a)
		}
		{
			// A copy that does not reach the clipboard cuts nothing.
			a, d := ct_app("one two\n")
			doc_select_range(d, 0, 3)
			carets_add(d, 7, 4)
			d.pt.fault = true
			ct_cmd(a, t, .Cut)
			d.pt.fault = false
			ct_chk(bad, ct_text(d) == "one two\n" && carets_count(d) == 2 && a.notice != "", fmt.tprintf("Cut of a part that cannot be read: %q", a.notice))
			plat.clip_test_max_bytes = 5
			ct_cmd(a, t, .Cut)
			plat.clip_test_max_bytes = 0
			ct_chk(bad, ct_text(d) == "one two\n" && carets_count(d) == 2 && len(d.undo) == 0, fmt.tprintf("Cut of more than the clipboard takes: %q", ct_text(d)))
			ct_done(a)
		}
	}

	// What goes at one caret brings an accent from further on to the caret before it.
	@(private = "file")
	ct_neighbor :: proc(bad: ^int, t: ^plat.Text) {
		a, d := ct_app("wxyz\n\u0301k\n")
		defer ct_done(a)
		doc_select_range(d, 2, 2)
		carets_add(d, 5, 3)
		had := carets_count(d)
		ct_cmd(a, t, .Delete_Fwd)
		ct_chk(bad, had == 2 && ct_text(d) == "wx\u0301k\n" && carets_count(d) == 1 && d.cursor == 4, fmt.tprintf("an accent comes to a letter from behind the next selection: %q, the caret at %d", ct_text(d), d.cursor))
	}

	// Drawn is what an edit uses: each caret and each selection is where one caret alone is drawn.
	@(private = "file")
	ct_drawn :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- what is drawn --")
		context.random_generator = rand.default_random_generator()
		rand.reset(5)
		px := f32(16)
		cw := plat.text_char_width(t, px)
		hs := H_SCROLL
		defer H_SCROLL = hs
		wrong, carets, sels := "", 0, 0
		near :: proc(a, b: plat.Quad) -> bool {return abs(a.pos.x - b.pos.x) < 0.01 && abs(a.pos.y - b.pos.y) < 0.01 && abs(a.size.x - b.size.x) < 0.01 && a.size.y == b.size.y}
		for run in 0 ..< 200 {
			sb := strings.builder_make(context.temp_allocator)
			for _ in 0 ..< 30 {
				for _ in 0 ..< rand.int_max(60) {strings.write_string(&sb, rand.choice(CS_CELLS[:len(CS_CELLS) - 3]))}
				strings.write_string(&sb, "\r\n" if run % 3 == 0 else "\n")
			}
			a, d := ct_app(strings.to_string(sb))
			d.wrap = run % 2 == 0
			d.view_cols = 12 + rand.int_max(60)
			H_SCROLL = 0 if d.wrap else rand.int_max(20)
			d.top = eff_row_start(d, t, rand.int_max(d.pt.length), d.view_cols)
			ROWS :: 12
			at := base.whole_land(&d.pt, rand.int_max(d.pt.length))
			doc_select_range(d, at, at)
			for _ in 0 ..< 60 {
				p := base.whole_land(&d.pt, clamp(d.top + rand.int_max(900) - 200, 0, d.pt.length))
				q := p if rand.int_max(2) == 0 else base.whole_land(&d.pt, clamp(p + rand.int_max(120) - 60, 0, d.pt.length))
				carets_add(d, p, q)
			}
			got_c := carets_quads(d, t, px, cw, ROWS, false)
			got_s := carets_quads(d, t, px, cw, ROWS, true)
			want_c, want_s := make([dynamic]plat.Quad, context.temp_allocator), make([dynamic]plat.Quad, context.temp_allocator)
			list := slice.clone(d.more.list[:], context.temp_allocator)
			for c in list {
				d.cursor, d.anchor = c.cursor, c.anchor
				if x, y, ok := doc_caret_point(d, t, px, cw, ROWS); ok {append(&want_c, plat.Quad{pos = {x, y - px}, size = {sx(2), line_height(px)}})}
				out: [64]plat.Quad
				n := doc_selection_rects(d, t, px, cw, ROWS, out[:])
				append(&want_s, ..out[:n])
			}
			by_place :: proc(q: []plat.Quad) {slice.sort_by(q, proc(a, b: plat.Quad) -> bool {return a.pos.y < b.pos.y || a.pos.y == b.pos.y && a.pos.x < b.pos.x})}
			by_place(want_s[:])
			by_place(got_s)
			same := len(got_c) == len(want_c) && len(got_s) == len(want_s)
			if same {
				for q, i in got_c {same &&= near(q, want_c[i])}
				for q, i in got_s {same &&= near(q, want_s[i])}
			}
			if !same && wrong == "" {wrong = fmt.tprintf("run %d (wrap %v): %d carets drawn, %d alone; %d selections, %d alone", run, d.wrap, len(got_c), len(want_c), len(got_s), len(want_s))}
			carets += len(want_c)
			sels += len(want_s)
			ct_done(a)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "" && carets > 500 && sels > 500, fmt.tprintf("%d carets and %d rows of selections are drawn where one alone is%s%s", carets, sels, ": " if wrong != "" else "", wrong))
	}

	// A column rectangle that becomes carets: what was shown as selected is what is selected, row by
	// row, and nothing else.
	@(private = "file")
	ct_block :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a column selection becomes carets --")
		context.random_generator = rand.default_random_generator()
		rand.reset(13)
		px := f32(16)
		cw := plat.text_char_width(t, px)
		hs := H_SCROLL
		H_SCROLL = 0
		defer H_SCROLL = hs
		wrong, rows, skipped := "", 0, 0
		for run in 0 ..< 3000 {
			sb := strings.builder_make(context.temp_allocator)
			LINES :: 9
			for _ in 0 ..< LINES {
				for _ in 0 ..< rand.int_max(14) {strings.write_string(&sb, rand.choice(CS_CELLS[:len(CS_CELLS) - 3]))}
				strings.write_string(&sb, "\r\n" if run % 3 == 0 else "\n")
			}
			text := strings.to_string(sb)
			a, d := ct_app(text)
			line :: proc(text: string, k: int) -> (at: int) {
				for _ in 0 ..< k {at += strings.index_byte(text[at:], '\n') + 1}
				return
			}
			from, to := line(text, rand.int_max(LINES)), line(text, rand.int_max(LINES))
			c0 := rand.int_max(12)
			c1 := c0 if rand.int_max(3) == 0 else rand.int_max(12)
			block_set_from_points(d, t, from, c0, to, c1)
			shown: [32]plat.Quad
			n := block_selection_rects(d, t, px, cw, 20, shown[:])
			made := block_to_carets(d, t)
			if (made == .Made) != (n > 0) {wrong = fmt.tprintf("run %d: %d rows shown, and %v", run, n, made)}
			if made == .Made {
				all := carets_all(d)
				if len(all) != n || block_active(d) {wrong = fmt.tprintf("run %d: %d rows shown, %d carets", run, n, len(all))}
				rows += n
				skipped += abs(strings.count(text[min(from, to):max(from, to)], "\n")) + 1 - n
				main := caret_span
				_ = main
				if wrong == "" {
					cur, anc := d.cursor, d.anchor
					for c, i in all {
						d.cursor, d.anchor = c.cursor, c.anchor
						one: [4]plat.Quad
						k := doc_selection_rects(d, t, px, cw, 20, one[:])
						if k == 0 { // nothing selected: a caret where the bar was
							x, y, ok := doc_caret_point(d, t, px, cw, 20)
							one[0] = {pos = {x, y - px}, size = shown[i].size}
							k = 1 if ok else 0
						}
						if k != 1 || abs(one[0].pos.x - shown[i].pos.x) > 0.01 || abs(one[0].pos.y - shown[i].pos.y) > 0.01 || abs(one[0].size.x - shown[i].size.x) > 0.01 {wrong = fmt.tprintf("run %d, row %d: shown at %v %v, selected at %v %v", run, i, shown[i].pos, shown[i].size, one[0].pos, one[0].size)}
						if c.cursor != c.anchor && (c.cursor > c.anchor) != (c1 >= c0) {wrong = fmt.tprintf("run %d, row %d: the caret is at the other end", run, i)}
					}
					// The main one is the row where the gesture ended, or the nearest one shown.
					if (cur == all[len(all) - 1].cursor && anc == all[len(all) - 1].anchor) != (to >= from) && len(all) > 1 {wrong = fmt.tprintf("run %d: the main caret is at the wrong end", run)}
				}
			}
			ct_done(a)
			if wrong != "" {break}
			free_all(context.temp_allocator)
		}
		ct_chk(bad, wrong == "" && rows > 5000 && skipped > 1000, fmt.tprintf("%d rows are selected as they were shown, and %d too short ones are not%s%s", rows, skipped, ": " if wrong != "" else "", wrong))
		{
			a, d := ct_app("one,1\ntwo,2\n\nthree,3\n")
			block_set_from_points(d, t, 0, 0, 13, 0)
			ct_type(a, d, t, "- ")
			ct_cmd(a, t, .Cursor_End)
			ct_type(a, d, t, ";")
			ct_chk(bad, ct_text(d) == "- one,1;\n- two,2;\n- ;\n- three,3;\n" && carets_count(d) == 4 && len(d.undo) == 2, fmt.tprintf("typed down a column, End, typed on: %q", ct_text(d)))
			ct_done(a)
		}
		{
			a, d := ct_app("a:\nb:\nc:\n")
			plat.clipboard_set_text(nil, "1\r\n2\r\n3")
			block_set_from_points(d, t, 0, 2, 6, 2)
			ct_cmd(a, t, .Paste)
			ct_chk(bad, ct_text(d) == "a:1\nb:2\nc:3\n", fmt.tprintf("three lines pasted into a column of three rows: %q", ct_text(d)))
			ct_done(a)
		}
		{
			// Rows that are too short for the column get spaces up to it, as when something is typed.
			TEXT :: "aaaa\nb\ncccc\n\n"
			a, d := ct_app(TEXT)
			column :: proc(d: ^Document, t: ^plat.Text, wide := 0) {block_set_from_points(d, t, 0, 3, 12, 3 + wide)}
			paste :: proc(a: ^App, d: ^Document, t: ^plat.Text, clip: string, wide := 0) -> string {
				column(d, t, wide)
				if clip != "" {plat.drive_clip_set(clip)}
				ct_cmd(a, t, .Paste)
				text := strings.clone(ct_text(d), context.temp_allocator)
				for len(d.undo) > 0 {ct_cmd(a, t, .Undo)}
				return text
			}
			got := paste(a, d, t, "1\r\n2\r\n3\r\n4")
			ct_chk(bad, got == "aaa1a\nb  2\nccc3c\n   4\n", fmt.tprintf("a line for each row, and two rows are too short: %q", got))
			got = paste(a, d, t, "1\r\n\r\n3\r\n4\r\n", 1)
			ct_chk(bad, got == "aaa1\nb\nccc3\n   4\n", fmt.tprintf("...no spaces where there is nothing to paste: %q", got))
			got = paste(a, d, t, "1\r\n2")
			ct_chk(bad, got == "aaa1a\nb\nccc2c\n\n", fmt.tprintf("a line for each row that reaches the column: %q", got))
			got = paste(a, d, t, "x")
			ct_chk(bad, got == "aaaxa\nb\ncccxc\n\n", fmt.tprintf("one word: in these rows: %q", got))
			// The column's own copy has an empty line for a short row, the last one too.
			column(d, t, 1)
			ct_cmd(a, t, .Copy)
			got = paste(a, d, t, "", 1)
			ct_chk(bad, got == TEXT, fmt.tprintf("a column copied and pasted where it was: %q", got))
			column(d, t, 1)
			plat.drive_clip_set(strings.repeat("x", CARETS_PASTE_MAX / 2 + 1, context.temp_allocator))
			ct_cmd(a, t, .Paste)
			ct_chk(bad, block_active(d) && d.block_cursor_cell == 4 && carets_count(d) == 1 && ct_text(d) == TEXT && a.notice != "", fmt.tprintf("too long for all of the rows: the column selection stays, and %q", a.notice))
			column(d, t, 1)
			ct_cmd(a, t, .Cut)
			got = strings.clone(ct_text(d), context.temp_allocator)
			block_set_from_points(d, t, 0, 3, 10, 3)
			ct_cmd(a, t, .Paste)
			ct_chk(bad, got == "aaa\nb\nccc\n\n" && ct_text(d) == TEXT, fmt.tprintf("...cut, and pasted: %q", ct_text(d)))
			ct_done(a)
			// No row reaches the column: once, at the caret, as with one line for each caret.
			a, d = ct_app("a\nb\n")
			doc_select_range(d, 3, 3)
			block_set_from_points(d, t, 0, 9, 2, 9)
			got = paste_far(a, d, t)
			ct_chk(bad, got == "a\nbx\n", fmt.tprintf("no row reaches the column: once: %q", got))
			paste_far :: proc(a: ^App, d: ^Document, t: ^plat.Text) -> string {
				plat.drive_clip_set("x")
				ct_cmd(a, t, .Paste)
				return ct_text(d)
			}
			ct_done(a)
		}
		{
			a, d := ct_app(strings.repeat("ab\n", 8, context.temp_allocator))
			carets_max = 5
			block_set_from_points(d, t, 0, 1, 21, 1)
			block_collapse_linear(d)
			ct_cmd(a, t, .Cursor_Right)
			carets_max = CARETS_MAX
			ct_chk(bad, !block_active(d) && carets_count(d) == 1 && a.notice == "There can be no more than 5 carets.", fmt.tprintf("more rows than there can be carets: one caret, and %q", a.notice))
			ct_done(a)
		}
		for cmd in ([]Command_Id{.Delete_Line, .Upper_Case, .Sort_Lines}) {
			a, d := ct_app("ab\ncd\n")
			block_set_from_points(d, t, 0, 0, 3, 1)
			ct_cmd(a, t, cmd)
			ct_chk(bad, ct_text(d) == "ab\ncd\n" && block_active(d) && strings.contains(a.notice, "column selection"), fmt.tprintf("%v on a column selection is refused as before: %q", cmd, a.notice))
			ct_done(a)
		}
	}

	@(private = "file")
	ct_find :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a caret at every match --")
		alt_enter := plat.Key_Event{key = .Enter, alt = true}
		find :: proc(d: ^Document, q: string, regex := false) {
			clear(&d.find.query)
			append(&d.find.query, q)
			d.find.regex = regex
			find_open(d, false, true)
			find_wait(d)
		}
		run :: proc(a: ^App, d: ^Document, t: ^plat.Text, ev: plat.Key_Event) -> Command_Id {
			r := key_route(a, d, ev, 10)
			w: plat.Window
			command_dispatch(r.cmd, ev, a, &w, t, 10)
			return r.cmd
		}
		{
			a, d := ct_app("cat dog\nCat cat\ncaf\u00e9 cate\n")
			find(d, "cat")
			cmd := run(a, d, t, alt_enter)
			ct_chk(bad, cmd == .Select_All_Occurrences && carets_count(d) == 4 && find_text_has_keys(d), fmt.tprintf("Alt+Enter in Find: %d carets, and the keyboard is in the text (%v)", carets_count(d), find_text_has_keys(d)))
			ct_type(a, d, t, "cow")
			ct_chk(bad, ct_text(d) == "cow dog\ncow cow\ncaf\u00e9 cowe\n", fmt.tprintf("...and typing replaces them all: %q", ct_text(d)))
			find(d, "[a-z]+$", true)
			find_give_field_keys(d, 0)
			run(a, d, t, alt_enter)
			ct_type(a, d, t, "!")
			ct_chk(bad, ct_text(d) == "cow !\ncow !\ncaf\u00e9 !\n", fmt.tprintf("a regular expression: %q", ct_text(d)))
			a.notice = ""
			carets_end(d)
			find(d, "nothing like it")
			find_give_field_keys(d, 0)
			run(a, d, t, alt_enter)
			ct_chk(bad, carets_count(d) == 1 && a.notice == "There is nothing to select.", fmt.tprintf("no match: %q", a.notice))
			for most in 1 ..= 2 {
				carets_max = most
				a.notice = ""
				find(d, "cow")
				find_give_field_keys(d, 0)
				run(a, d, t, alt_enter)
				if most == 1 {ct_chk(bad, carets_count(d) == 1 && a.notice == "There are 2 matches, and there can be no more than 1 carets. Replace All can change all of them.", fmt.tprintf("one too many: %q", a.notice))}
				if most == 2 {ct_chk(bad, carets_count(d) == 2 && a.notice == "", fmt.tprintf("as many as there can be: %d", carets_count(d)))}
			}
			carets_max = CARETS_MAX
			ct_done(a)
		}
		{
			a, d := ct_app("one a\ntwo\none b\n")
			find(d, "one")
			find_set_filter(d, true)
			find_wait(d)
			run(a, d, t, alt_enter)
			ct_chk(bad, len(d.more.list) == 0 && a.notice == "Several carets do not work in the filter view. Press Enter first.", fmt.tprintf("in the filter view: %q", a.notice))
			ct_done(a)
		}
		{
			context.random_generator = rand.default_random_generator()
			rand.reset(3)
			wrong := ""
			for r in 0 ..< 400 {
				sb := strings.builder_make(context.temp_allocator)
				for _ in 0 ..< 1 + rand.int_max(40) {strings.write_string(&sb, rand.choice([]string{"cat", "dog", "catalog", "cat", " ", " ", "\n", ".", "caf\u00e9"}))}
				text := strings.to_string(sb)
				a, d := ct_app(text)
				p := rand.int_max(len(text))
				p = base.whole_land(&d.pt, p)
				doc_select_range(d, p, p)
				lo, hi, ok := word_range_at(d, p)
				ct_cmd(a, t, .Select_All_Occurrences)
				if ok {
					// The same, one Ctrl+D after the other.
					b, e := ct_app(text)
					doc_select_range(e, lo, hi)
					for k := 0; k < 100; k += 1 {if n := doc_select_next(e); n != .Found && n != .Wrapped {break}}
					x, y := carets_all(d), carets_all(e)
					same := len(x) == len(y)
					if same {for c, i in x {if c.cursor != y[i].cursor || c.anchor != y[i].anchor {same = false}}}
					if !same || d.anchor != lo || d.cursor != hi {wrong = fmt.tprintf("run %d: %q at %d: %d carets, one by one %d", r, text, p, len(x), len(y))}
					ct_done(b)
				}
				ct_done(a)
				if wrong != "" {break}
				free_all(context.temp_allocator)
			}
			ct_chk(bad, wrong == "", fmt.tprintf("Ctrl+Shift+L is Ctrl+D until there are no more%s%s", ": " if wrong != "" else "", wrong))
		}
	}

	@(private = "file")
	ct_mouse :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the mouse --")
		a, d := ct_app("one two\nthree four\nfive\n")
		defer ct_done(a)
		doc_select_range(d, 1, 1)
		drag: Block_Drag
		press :: proc(a: ^App, d: ^Document, drag: ^Block_Drag, at, clicks: int, alt: bool) { // as the frame loop has it
			carets_press(a, d, at, clicks, false, alt)
			if clicks == 1 {block_drag_press(drag, d, alt, 0, at)}
		}
		press(a, d, &drag, 9, 1, true)
		press(a, d, &drag, 20, 1, true)
		ct_chk(bad, carets_count(d) == 3 && d.cursor == 20, fmt.tprintf("two clicks with Alt: %d carets, the last one is the main one (%d)", carets_count(d), d.cursor))
		press(a, d, &drag, 9, 1, true)
		ct_chk(bad, carets_count(d) == 2 && d.cursor == 20, fmt.tprintf("...on one of them: it goes (%d left)", carets_count(d)))
		press(a, d, &drag, 20, 1, true)
		ct_chk(bad, carets_count(d) == 1 && d.cursor == 1, fmt.tprintf("...on the main one: the one before it is the main one (%d, at %d)", carets_count(d), d.cursor))
		press(a, d, &drag, 1, 1, true)
		ct_chk(bad, carets_count(d) == 1 && d.cursor == 1, "...on the only one: it stays")
		press(a, d, &drag, 10, 1, true)
		press(a, d, &drag, 10, 2, true)
		ct_chk(bad, carets_count(d) == 2 && d.anchor == 8 && d.cursor == 13, fmt.tprintf("a double click with Alt: one more, with the word (%d:%d, %d carets)", d.anchor, d.cursor, carets_count(d)))
		press(a, d, &drag, 9, 1, true)
		press(a, d, &drag, 0, 1, true)
		refusal, _ := block_drag_update(&drag, d, t, 21, 2)
		ct_chk(bad, refusal == .None && block_active(d) && !carets_on(d), "Alt and a drag is the column selection, and the carets end")
		block_clear(d)
		ct_chk(bad, !carets_on(d) && len(d.more.list) == 0, "...and do not come back with its end")
	}

	// A second caret, and the first one is not on the screen: that is said, once.
	@(private = "file")
	ct_second :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a second caret --")
		a, d := ct_app(strings.repeat("line of text\n", 60, context.temp_allocator))
		defer ct_done(a)
		L :: 13
		look :: proc(a: ^App, d: ^Document, t: ^plat.Text, first, second, top: int, held := false) -> string {
			a.notice = ""
			doc_select_range(d, first, first)
			d.top = top
			carets_press(a, d, second, 1, false, true)
			carets_second_frame(a, d, t, 10, held)
			return a.notice
		}
		NOTE :: "2 carets. Esc goes back to one."
		off := look(a, d, t, 2 * L, 35 * L, 30 * L)
		a.notice = ""
		carets_second_frame(a, d, t, 10, false)
		ct_chk(bad, off == NOTE && a.notice == "", fmt.tprintf("Alt+click with the caret above the view: %q, and %q in the next frame", off, a.notice))
		off = look(a, d, t, 40 * L, 35 * L, 30 * L)
		on := look(a, d, t, 39 * L, 35 * L, 30 * L)
		ct_chk(bad, off == NOTE && on == "", fmt.tprintf("...in the row below the view: %q, in its last row: %q", off, on))
		d.h_scroll = 5
		off = look(a, d, t, 31 * L + 4, 35 * L + 8, 30 * L)
		on = look(a, d, t, 31 * L + 5, 35 * L + 8, 30 * L)
		d.h_scroll = 0
		ct_chk(bad, off == NOTE && on == "", fmt.tprintf("...left of the view: %q, in its first column: %q", off, on))
		// The press can become a column selection: nothing is said before the button goes up.
		on = look(a, d, t, 2 * L, 35 * L, 30 * L, held = true)
		block_set_from_points(d, t, 35 * L, 0, 36 * L, 2)
		carets_second_frame(a, d, t, 10, false)
		ct_chk(bad, on == "" && a.notice == "", fmt.tprintf("...and a drag: %q", a.notice))
		block_clear(d)
		look(a, d, t, 2 * L, 35 * L, 30 * L)
		a.notice = ""
		carets_press(a, d, 36 * L, 1, false, true)
		carets_second_frame(a, d, t, 10, false)
		ct_chk(bad, carets_count(d) == 3 && a.notice == "", fmt.tprintf("a third one says nothing: %q", a.notice))
	}

	// The repeats of a held key that waited while thousands of carets moved.
	@(private = "file")
	ct_late :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a held key that has waited --")
		a, d := ct_app("one\ntwo\nthree\n")
		defer ct_done(a)
		ct_at(d, 0, 4)
		old := time.tick_add(time.tick_now(), -2 * CARETS_LATE)
		dropped := 0
		for cmd in Command_Id {
			if !carets_late_repeat(d, {repeat = true, at = old}, cmd) {continue}
			dropped += 1
			if carets_class(cmd, false) != .Each || command_mutates_doc(cmd) {ct_chk(bad, false, fmt.tprintf("a repeat of %v is lost", cmd))}
		}
		ct_chk(bad, dropped == 12, fmt.tprintf("old repeats of the %d keys that move the carets are dropped, and no other", dropped))
		ct_chk(bad, !carets_late_repeat(d, {repeat = true, at = time.tick_now()}, .Cursor_Down) && !carets_late_repeat(d, {at = old}, .Cursor_Down) && !carets_late_repeat(d, {repeat = true}, .Cursor_Down), "not a new one, not a key that was pressed again, not one of unknown age")
		carets_end(d)
		ct_chk(bad, !carets_late_repeat(d, {repeat = true, at = old}, .Cursor_Down), "with one caret none is dropped")
	}

	@(private = "file")
	ct_keys :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- the keys --")
		key :: proc(bad: ^int, k: plat.Key, ctrl, alt, shift: bool, want: Command_Id) {
			got := resolve_key(k, ctrl, alt, .Editor, shift)
			ct_chk(bad, got == want, fmt.tprintf("%s is %v (want %v)", command_chord(want), got, want))
		}
		key(bad, .D, true, false, false, .Select_Next_Occurrence)
		key(bad, .Up, true, true, false, .Add_Caret_Above)
		key(bad, .Down, true, true, false, .Add_Caret_Below)
		key(bad, .U, true, false, false, .Remove_Last_Caret)
		key(bad, .L, true, false, true, .Select_All_Occurrences)
		key(bad, .L, true, false, false, .Filter_Open)
		key(bad, .F3, false, false, false, .Find_Step_Next)
		// Esc goes to the carets before it closes Find.
		a, d := ct_app("x x x\n")
		defer ct_done(a)
		append(&d.find.query, "zz")
		find_open(d, false, true)
		find_wait(d)
		focus_region_set(a, d, .Editor)
		doc_select_range(d, 0, 1)
		ct_cmd(a, t, .Select_Next_Occurrence)
		esc := plat.Key_Event{key = .Escape}
		r1 := key_route(a, d, esc, 10)
		ct_cmd(a, t, r1.cmd)
		r2 := key_route(a, d, esc, 10)
		ct_chk(bad, r1.cmd == .Clear_Selection && carets_count(d) == 1 && d.anchor == 2 && r2.cmd == .Find_Close, fmt.tprintf("with Find open, Esc ends the carets (%v), and the next one closes Find (%v)", r1.cmd, r2.cmd))
	}

	// --- the crash save, and a file that another program changes ---------------------------------

	@(private = "file")
	ct_crash_app: ^App
	@(private = "file")
	ct_crash_at, ct_crash_n: int
	@(private = "file")
	ct_crash_ok, ct_crash_gone: bool

	// A crash in the middle of an edit at three carets: the text comes back as it was before the
	// key or after it, and with every caret's part of it or none.
	@(private = "file")
	ct_journal :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a crash in the middle of an edit --")
		home := os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator)
		defer os.set_env("NEWTPAD_SESSION_DIR", home)
		for run in 0 ..< 8 {
			second, saved, hit := run & 1 != 0, run & 2 != 0, 1 + run >> 2
			store := fmt.tprintf("%s\\ct-%d-%d", home, int(time.now()._nsec), run)
			plat.dir_create(store)
			os.set_env("NEWTPAD_SESSION_DIR", store)
			a := new(App)
			menu_init(&a.menu)
			app_new_scratch(a)
			d := app_active(a)
			doc_insert_text(d, transmute([]u8)string("one\ntwo\nthree\n"))
			ct_at(d, 3, 7, 13)
			if second {ct_type(a, d, t, "x")} // then the key goes on with a run, and has no undo step of its own
			if saved {
				session_save(a, false)
				ct_at(d, 0)
				ct_type(a, d, t, "typed after the backup ")
				ct_at(d, 0, 3, 7)
				if second {ct_type(a, d, t, "x")}
			}
			before := ct_text(d)
			emergency_prepare(a)
			ct_crash_app, ct_crash_at, ct_crash_n, ct_crash_ok, ct_crash_gone = a, hit, 0, false, false
			g_batch_step_hook = proc(doc: ^Document) {
				ct_crash_n += 1
				// The text that the journal would write must be one that somebody still has.
				if doc.pre_root != doc.pt.root && doc.pre_root != doc.undo[len(doc.undo) - 1].root {ct_crash_gone = true}
				if ct_crash_n == ct_crash_at {ct_crash_ok = emergency_write(ct_crash_app)}
			}
			ct_type(a, d, t, "y")
			g_batch_step_hook = nil
			after := ct_text(d)
			emergency_close()
			ct_done(a)
			b := new(App)
			menu_init(&b.menu)
			app_new_scratch(b)
			session_start_restore(b, true)
			got := ""
			n := 0
			for x in b.docs {if x != nil && x.modified {got = ct_text(x);n += 1}}
			one := carets_count(app_active(b)) == 1
			ct_done(b)
			ct_chk(bad, ct_crash_ok && !ct_crash_gone && n == 1 && one && before != after && (got == before || got == after), fmt.tprintf("the %s key, %s, %s the new text is there: %q comes back", "second" if second else "first", "after a backup" if saved else "never saved", "before" if hit == 1 else "just after", got))
		}
	}

	@(private = "file")
	ct_file :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- a file that another program writes to --")
		p := fmt.tprintf("%s\\ct-grow.log", os.get_env("NEWTPAD_SESSION_DIR", context.temp_allocator))
		_ = os.write_entire_file(p, transmute([]u8)string("one\ntwo\nthree\n"))
		a := new(App)
		defer ct_done(a)
		menu_init(&a.menu)
		app_new_scratch(a)
		app_open_path(a, p)
		d := app_active(a)
		d.view_rows, d.view_cols = 20, 80
		for !doc_index_done(d) {time.sleep(50 * time.Microsecond)}
		grow :: proc(d: ^Document, t: ^plat.Text, p, s: string) {
			f, _ := os.open(p, os.O_WRONLY | os.O_APPEND)
			os.write(f, transmute([]u8)s)
			os.close(f)
			doc_take_disk_report(d, plat.file_stamp(p), t)
		}
		ct_at(d, 3, 7, 14)
		grow(d, t, p, "four\n")
		ct_chk(bad, ct_text(d) == "one\ntwo\nthree\nfour\n" && carets_count(d) == 3 && d.cursor == 14, fmt.tprintf("a line more at the end: %d carets, the main one at %d", carets_count(d), d.cursor))
		ct_type(a, d, t, "!")
		ct_chk(bad, ct_text(d) == "one!\ntwo!\nthree\n!four\n", fmt.tprintf("...and they type where they were: %q", ct_text(d)))
		ct_cmd(a, t, .Undo)
		ct_chk(bad, ct_text(d) == "one\ntwo\nthree\nfour\n" && carets_count(d) == 3, fmt.tprintf("...and undo: %q, %d carets", ct_text(d), carets_count(d)))
		ct_type(a, d, t, "?")
		doc_save(d, d.path)
		grow(d, t, p, "five\n")
		ct_cmd(a, t, .Undo)
		ct_chk(bad, ct_text(d) == "one\ntwo\nthree\nfour\nfive\n" && carets_count(d) == 3, fmt.tprintf("an undo past a line of the other program keeps that line: %q, %d carets", ct_text(d), carets_count(d)))
		ct_type(a, d, t, "+")
		ct_chk(bad, ct_text(d) == "one+\ntwo+\nthree\n+four\nfive\n", fmt.tprintf("...and the carets work: %q", ct_text(d)))
		doc_save(d, d.path)
		time.sleep(20 * time.Millisecond)
		_ = os.write_entire_file(p, transmute([]u8)string("another file\n"))
		doc_take_disk_report(d, plat.file_stamp(p), t)
		if d.pt.length != 13 {doc_reload(d)}
		ct_chk(bad, ct_text(d) == "another file\n" && carets_count(d) == 1 && len(d.more.list) == 0, fmt.tprintf("another text in the file: %q, %d caret", ct_text(d), carets_count(d)))
	}

	@(private = "file")
	ct_words :: proc(bad: ^int, t: ^plat.Text) {
		fmt.println("-- what is said --")
		a, d := ct_app("cat dog cat\ncat\n")
		defer ct_done(a)
		ct_at(d, 1, 9)
		ct_chk(bad, footer_position_text(d, t) == "2 carets" && footer_selection_text(d) == "", fmt.tprintf("the footer: %q", footer_position_text(d, t)))
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_chk(bad, carets_count(d) == 2 && d.anchor == 8 && d.cursor == 11 && footer_selection_text(d) == "", "Ctrl+D with nothing selected: each caret selects its word")
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_chk(bad, carets_count(d) == 3 && d.anchor == 12 && a.notice == "", fmt.tprintf("...again: the next one, and the view follows it (%d:%d)", d.anchor, d.cursor))
		ct_cmd(a, t, .Select_Next_Occurrence)
		ct_chk(bad, carets_count(d) == 3 && a.notice == "There are no more of them in the text.", fmt.tprintf("...again: %q", a.notice))
		ct_type(a, d, t, "hen")
		ct_chk(bad, ct_text(d) == "hen dog hen\nhen\n", fmt.tprintf("...and typing renames all three: %q", ct_text(d)))
		ct_cmd(a, t, .Clear_Selection)
		ct_chk(bad, footer_position_text(d, t) == "Ln 2, Col 4", fmt.tprintf("the footer after Esc: %q", footer_position_text(d, t)))
	}

	carets_test :: proc() -> int {
		bad := 0
		t: plat.Text
		if !plat.text_load_faces(&t) {
			fmt.println("  FAIL no fonts loaded")
			return 1
		}
		parts := [?]proc(bad: ^int, t: ^plat.Text){ct_stale, ct_no_return, ct_undo, ct_limit, ct_refused, ct_field_wrap, ct_view, ct_rows, ct_marks, ct_lines, ct_alone, ct_clip, ct_joins, ct_neighbor, ct_drawn, ct_block, ct_find, ct_mouse, ct_second, ct_late, ct_keys, ct_journal, ct_file, ct_words}
		for p in parts {
			p(&bad, &t)
			free_all(context.temp_allocator)
		}
		fmt.println("-- random sessions --")
		ct_model(&bad, &t)
		return bad
	}
}
