// Layer: program -- FIELD WRAP: a log line's visual rows break at its field
// boundaries, with a hanging indent (the design notes, the project notes).
//
// THE ROW MODEL. There is no second wrap producer. wrap_row_end (doc.odin) is
// still the one place a row ends; under field wrap it also ends one at the next
// field break of its logical line (field_next_break), and returns it as a
// mid-line break exactly like a word-wrap point. So the draw, the hit-test, the
// caret, the selection rects, the find rects, the link hits, the gutter (a
// continuation row is never numbered), the scroll range, the filter view and its
// context rows all follow with no edit -- they already ask wrap_row_end.
//
// The hang moves into ONE producer, row_hang_cells, which both wrap_row_end's
// budget and row_indent_cells (draw, caret, click, selection, find, links) call.
// That is an earlier change's seam: a row broken at one width and painted at another is the
// drawn-vs-clicked bug an earlier change counts sixteen of.
//
// THE SHAPE A TRAP. eff_wrap_at may hand wrap_row_end a FAKE line
// start 8 KiB back from a deep row of a long line. A split of that fake line
// would be confident and wrong, so field_line_split first checks the one-byte
// predicate "the byte before ls is a newline"; failing it is no split, cached.
package main

import base "src:base"
import plat "src:platform"
import "core:strings"

FIELD_INDENT :: 4 // cells; a definition may say 2..8 ([fields] indent)
FIELD_CACHE_N :: 64 // direct-mapped by line start
// A line longer than this gets plain word wrap. Equal to WRAP_START_CAP so that
// for every line within it, every row's capped line start is exact: visible_next
// (with the real line start) and eff_* (with eff_wrap_at's) ask about the same
// line and get the same answer.
FIELD_LINE_CAP :: WRAP_START_CAP
#assert(FIELD_LINE_CAP <= RENDER_LINE_CAP)

Field_Cache_Entry :: struct {
	ls:    int, // key
	rev:   u64, // doc.revision when filled
	gen:   u64, // the field source's gen when filled
	valid: bool, // a zeroed slot is not a hit for ls 0 at revision 0
	ok:    bool,
	msg_cells: i32, // where the last part starts, in cells of `msg_tab`-wide tabs; 0 = not measured
	msg_tab:   i32,
	split: base.Field_Split, // offsets relative to ls
}

// The split cache: ONE, process-wide, not one per Document (audit 2026-12-09
// release-size note, the project notes). It used to be an inline
// [FIELD_CACHE_N]Field_Cache_Entry in Document -- ~11 KB -- and every place that
// copies a Document by value (doc_open's and doc_from_content's returns into
// `d^`, session restore, the reload) is compiled by LLVM into a per-field copy
// of it: main, app_open_path and session_restore each grew ~100 KB, and v0.111.0
// shipped 320 KB bigger for a cache of 64 entries.
//
// Sharing it is safe because the key already says whose entry it is: `gen` is the
// field source's gen, which is fresh on every resolve and never reused across
// documents (field_source_gen), so another document's entry can only miss. Main
// thread only, as before. Two documents drawn in one frame share 64 slots; the
// cost is a refill, never a wrong answer.
g_field_cache: [FIELD_CACHE_N]Field_Cache_Entry

// How many splits were computed (cache misses that read the line): the perf test
// proves the cost tracks the viewport, like hl_bytes_examined.
field_split_fills: int
// Every byte field_line_split read, the one-byte predicate included: the perf
// test bounds it per frame (a fake start costs one byte, a split at most
// FIELD_LINE_CAP + 1).
field_split_bytes: int

// The one-byte predicate: is `ls` a real logical line start?
@(private = "file")
field_is_line_start :: proc(doc: ^Document, ls: int) -> bool {
	if ls == 0 {return true}
	one: [1]u8
	field_split_bytes += 1
	if base.pt_read(&doc.pt, ls - 1, one[:]) != 1 {return false}
	return one[0] == '\n'
}

// The cached split of the logical line at `ls`, or ok=false: no field wrap, no
// source, not a real line start, longer than FIELD_LINE_CAP, a pattern miss, or
// the budget ran out. Main thread only (it needs nothing from a worker, and the
// cache is unsynchronized).
field_line_split :: proc(doc: ^Document, ls: int) -> (s: ^base.Field_Split, ok: bool) {
	if doc == nil || !doc.field_wrap || doc.kind != .Text {return nil, false}
	if ls < 0 || ls >= doc.pt.length {return nil, false}
	gen := field_source_gen(doc)
	slot := &g_field_cache[(ls >> 4) % FIELD_CACHE_N]
	if slot.valid && slot.ls == ls && slot.rev == doc.revision && slot.gen == gen {
		return &slot.split, slot.ok
	}
	slot^ = {ls = ls, rev = doc.revision, gen = gen, valid = true}
	// Shape A: a fake start (eff_wrap_at's cap) answers no, for one byte read.
	if !field_is_line_start(doc, ls) {return &slot.split, false}
	buf: [FIELD_LINE_CAP + 1]u8
	got := base.pt_read(&doc.pt, ls, buf[:min(len(buf), doc.pt.length - ls)])
	field_split_fills += 1
	field_split_bytes += got
	end := -1
	for i in 0 ..< got {
		if buf[i] == '\n' {end = i;break}
	}
	if end < 0 {
		// No newline in the window: the line runs to EOF within it, or it is too
		// long to split (plain word wrap, as today).
		if ls + got < doc.pt.length {return &slot.split, false}
		end = got
	}
	sp, sok := field_split_line(doc, buf[:end])
	slot.split = sp
	slot.ok = sok
	return &slot.split, sok
}

// The first field break strictly after `p` on the line starting at `line_start`,
// or -1. None in columns: there the line breaks only where the row is full.
field_next_break :: proc(doc: ^Document, line_start, p, cols: int) -> int {
	if line_start < 0 {return -1}
	s, ok := field_line_split(doc, line_start)
	if !ok || field_columns(doc, cols) {return -1}
	for k in 0 ..< int(s.nb) {
		if b := line_start + int(s.breaks[k]); b > p {return b}
	}
	return -1
}

// COLUMNS: with room for it, a log line of the automatic source keeps its short parts on
// one row, and its long last part goes on under its own start and not under the date
// (base.fields_columns). A definition's [fields] says its own rows, so it never does.
field_columns :: proc(doc: ^Document, cols: int) -> bool {
	src := doc_field_source(doc)
	return src.kind == .Auto && base.fields_columns(src.auto, cols)
}

// The cell where the last part of the line starts. Kept with its split.
@(private = "file")
field_msg_cells :: proc(doc: ^Document, t: ^plat.Text, ls: int, s: ^base.Field_Split) -> int {
	e := &g_field_cache[(ls >> 4) % FIELD_CACHE_N] // field_line_split just filled or found it
	tab := i32(plat.text_tab_width(t))
	if e.msg_cells > 0 && e.msg_tab == tab {return int(e.msg_cells)}
	buf: [base.LOG_LEAD_MAX]u8
	n := base.pt_read(&doc.pt, ls, buf[:min(len(buf), int(s.msg))])
	col := 0
	for i := 0; i < n; {
		ch := base.char_at(buf[i:n])
		col += plat.text_cell_width_at(t, ch.r, col, .Doc)
		i += max(ch.size, 1)
	}
	e.msg_cells, e.msg_tab = i32(col), tab
	return col
}

// THE hang for the row starting at `row_start` of the logical line at
// `line_start`. 0 on a first row. Under field wrap with a split for this line:
// the field indent on a row that starts at a field break, and the field indent +
// WRAP_INDENT_EXTRA on a continuation inside a field (the design's rule, D8). Otherwise
// wrap_indent_cells (today's rule). Clamped to cols / WRAP_INDENT_MAX_FRAC in
// both cases.
row_hang_cells :: proc(doc: ^Document, t: ^plat.Text, line_start, row_start, cols: int) -> int {
	if row_start <= line_start {return 0}
	if s, ok := field_line_split(doc, line_start); ok {
		ind := int(s.indent) if s.indent > 0 else FIELD_INDENT
		rel := i32(row_start - line_start)
		if field_columns(doc, cols) {
			// A line whose lead is much longer than its file's keeps a third of the row at least.
			if s.msg > 0 && rel > s.msg {
				if c := field_msg_cells(doc, t, line_start, s); c * 3 <= cols * 2 {return c}
			}
			return min(ind, max(0, cols / WRAP_INDENT_MAX_FRAC))
		}
		at_break := false
		for k in 0 ..< int(s.nb) {
			if s.breaks[k] == rel {at_break = true;break}
		}
		// A level that the first row had no room for stands with the parts below it.
		if doc_field_source(doc).kind == .Auto && s.nb > 0 && rel < s.breaks[0] {at_break = true}
		h := ind if at_break else ind + WRAP_INDENT_EXTRA
		return min(h, max(0, cols / WRAP_INDENT_MAX_FRAC))
	}
	return wrap_indent_cells(doc, t, line_start, cols)
}

// The split of one line's bytes (no newline), from the document's source.
@(private = "file")
field_split_line :: proc(doc: ^Document, line: []u8) -> (base.Field_Split, bool) {
	src := doc_field_source(doc)
	switch src.kind {
	case .None:
		return {}, false
	case .Definition:
		if src.slot < 0 || src.slot >= LANG_SLOTS || !g_langs[src.slot].loaded {return {}, false}
		steps := 0
		return base.lang_fields_split(&g_langs[src.slot].def, line, &steps)
	case .Auto:
		return base.fields_auto_split(src.auto, line)
	}
	return {}, false
}

// --- color ----------------------------------------------------------------

// The lexer slot's spans for one row under field wrap: a span per COLORED field
// (role set; an `@level` that [levels] did not know is uncolored), clipped to
// the row [start, end) and made row-relative, plus each lexer span that touches
// no colored field, merged by start. So the message and any uncolored field
// keep the document's own lexer (lex_log for a .log), and rules.txt -- still the
// lowest producer in highlight_merge_row -- colors inside them and loses to a
// colored field whole, exactly as it loses to a lexer token (decision D3). Both
// inputs are sorted and non-overlapping, so the output is too: the merge's
// precondition. The caller skips Context and Gap rows (C1).
doc_row_field_spans :: proc(s: ^base.Field_Split, ls, start, end: int, lex: []plat.Text_Span, out: []plat.Text_Span) -> int {
	fs: [base.FIELD_MAX]plat.Text_Span
	nf := 0
	for k in 0 ..< int(s.n) {
		r := s.role[k]
		if r == base.LANG_ROLE_NONE || !base.field_present(s, k) {continue}
		lo := max(ls + int(s.lo[k]), start)
		hi := min(ls + int(s.hi[k]), end)
		if hi <= lo {continue}
		role, ok := token_role(base.Token{kind = .Lang, role = r})
		if !ok {continue}
		fs[nf] = {start = lo - start, len = hi - lo, color = g_theme[role]}
		nf += 1
	}
	if nf == 0 {
		n := min(len(lex), len(out))
		copy(out, lex[:n])
		return n
	}
	n, i, j := 0, 0, 0
	for (i < nf || j < len(lex)) && n < len(out) {
		if j < len(lex) {
			l := lex[j]
			hit := false
			for f in fs[:nf] {
				if l.start < f.start + f.len && f.start < l.start + l.len {hit = true;break}
			}
			if hit {j += 1;continue}
		}
		if j >= len(lex) || (i < nf && fs[i].start <= lex[j].start) {
			out[n] = fs[i]
			i += 1
		} else {
			out[n] = lex[j]
			j += 1
		}
		n += 1
	}
	return n
}

// --- the source -------------------------------------------------------

Field_Source_Kind :: enum u8 {None, Definition, Auto}

Field_Source :: struct {
	kind:      Field_Source_Kind,
	slot:      int, // lang slot for .Definition
	auto:      base.Field_Auto, // for .Auto
	resolved:  bool, // a zeroed source (a fresh document, a reload) resolves on first use
	key_type:  File_Type, // resolved for this type...
	key_lgen:  u64, // ...and this g_lang_gen
	key_len:   int, // ...and, while undecided, this length (an append re-asks)
	undecided: bool, // the sample was whole and too short to judge
	gen:       u64, // fresh on every re-resolve; the split cache's key
}

// A process-wide counter, so a gen is never reused -- not across documents, and
// not after a reload zeroes the source.
@(private = "file")
g_field_src_gen: u64

// How many times a source was resolved (a re-resolve reads the head; the test
// proves it happens on the triggers and not every frame).
field_source_resolves: int

// The document's field source, re-resolved when its key moved: a type change, a
// .lang reload (g_lang_gen), or an append while undecided. Nothing is pushed.
doc_field_source :: proc(doc: ^Document) -> ^Field_Source {
	src := &doc.field_src
	if src.resolved && src.key_type == doc.file_type && src.key_lgen == g_lang_gen && (!src.undecided || src.key_len == doc.pt.length) {
		return src
	}
	field_source_resolve(doc)
	return src
}

@(private = "file")
field_source_resolve :: proc(doc: ^Document) {
	langs_ensure()
	field_source_resolves += 1
	g_field_src_gen += 1
	src := &doc.field_src
	src^ = {
		resolved = true,
		key_type = doc.file_type,
		key_lgen = g_lang_gen,
		key_len  = doc.pt.length,
		gen      = g_field_src_gen,
		slot     = -1,
	}
	// 1. The type IS a definition with [fields] (picked, claimed, or by extension).
	if k := lang_slot_of(doc.file_type); k >= 0 && g_langs[k].loaded && g_langs[k].def.has_fields {
		src.kind, src.slot = .Definition, k
		return
	}
	// Steps 2 and 3 only for text that could be a log. A CSV row has the grid,
	// Markdown its views, and code has no "fields".
	if doc.file_type != .Plain && doc.file_type != .Log {return}
	n := min(base.SNIFF_TYPE_BYTES, doc.pt.length)
	if n == 0 {
		src.undecided = true
		return
	}
	buf := make([]u8, n, context.temp_allocator)
	got := base.pt_read(&doc.pt, 0, buf)
	// 2. A definition whose [detect] matches lends its [fields]; the TYPE stays.
	if k, ok := langs_detect_fields(buf[:got]); ok {
		src.kind, src.slot = .Definition, k
		return
	}
	// 3. The automatic fallback, honest about doubt.
	a, und := base.fields_auto_detect(buf[:got], doc.pt.length <= base.SNIFF_TYPE_BYTES)
	src.undecided = und
	if a.kind != .None {src.kind, src.auto = .Auto, a}
}

// [detect] of every loaded definition that HAS [fields], over a document's head:
// user definitions first, then built-ins, sharing one LANG_DETECT_STEPS budget,
// as langs_detect does. The type is not touched.
langs_detect_fields :: proc(head: []u8) -> (slot: int, ok: bool) {
	langs_ensure()
	steps := 0
	for pass in 0 ..< 2 {
		for k in 0 ..< LANG_SLOTS {
			s := &g_langs[k]
			if !s.loaded || s.user != (pass == 0) || !s.def.has_fields {continue}
			if base.lang_detect(&s.def, head, &steps) {return k, true}
		}
	}
	return -1, false
}

// The cache key's source generation.
field_source_gen :: proc(doc: ^Document) -> u64 {
	return doc_field_source(doc).gen
}

// The status bar's view name (main.odin's mode slot, between the groups; not a
// cell -- the menus own the view, decision D6). "" when field wrap is off. The
// second form is the fallback's honesty made visible: the rows did not break
// because nothing said where the fields are.
field_wrap_label :: proc(doc: ^Document) -> string {
	if doc == nil || !doc.field_wrap || doc.kind != .Text {return ""}
	if doc_field_source(doc).kind == .None {return "    Field Wrap - no fields found (Alt+Shift+Z)"}
	return "    Field Wrap (Alt+Shift+Z)"
}

// --- per-type memory ----------------------------------------------------

FIELD_WRAP_TYPES_MAX :: 64

// A list as read from settings.txt: trimmed, empty entries and duplicates
// dropped, capped. Unknown keys are KEPT (a removed .lang may come back).
field_wrap_types_normalize :: proc(s: string) -> string {
	out := make([dynamic]string, context.temp_allocator)
	for k in strings.split(s, ",", context.temp_allocator) {
		key := strings.trim_space(k)
		if key == "" || strings.contains_any(key, " \t") || len(out) >= FIELD_WRAP_TYPES_MAX {continue}
		dup := false
		for e in out {if e == key {dup = true}}
		if !dup {append(&out, key)}
	}
	return strings.join(out[:], ",")
}

field_wrap_types_has :: proc(list, key: string) -> bool {
	if key == "" {return false}
	for k in strings.split(list, ",", context.temp_allocator) {if k == key {return true}}
	return false
}

// `list` with `key` added at the front (on) or removed (off). Temp-allocated.
field_wrap_types_set :: proc(list, key: string, on: bool) -> string {
	out := make([dynamic]string, context.temp_allocator)
	if on {append(&out, key)}
	for k in strings.split(list, ",", context.temp_allocator) {
		if k == "" || k == key || len(out) >= FIELD_WRAP_TYPES_MAX {continue}
		append(&out, k)
	}
	return strings.join(out[:], ",", context.temp_allocator)
}

// Learn the toggle for the document's type -- only a type someone NAMED (the
// extension, the user, the user's remembered choice): a type the content
// suggested never teaches, as it never applies (v0.98.0's rule). Per type, so a
// User/Remembered type teaches too: unlike the family table default, which is
// applied to every file of a family, this is exactly the type the user chose.
field_wrap_learn :: proc(app: ^App, doc: ^Document) {
	if !app.settings.remember_views || !doc_type_is_named(doc) {return}
	key := FILE_TYPES[doc_file_type(doc)].key
	if key == "" || field_wrap_types_has(app.settings.field_wrap_types, key) == doc.field_wrap {return}
	app.settings.field_wrap_types = strings.clone(field_wrap_types_set(app.settings.field_wrap_types, key, doc.field_wrap))
	_ = settings_save(app.settings)
}

// A fresh open: field wrap if the named type was learned (app_apply_view_defaults,
// which has already returned for an unnamed type).
field_wrap_default :: proc(app: ^App, doc: ^Document) -> bool {
	if doc == nil || doc.kind != .Text || !doc_type_is_named(doc) {return false}
	return field_wrap_types_has(app.settings.field_wrap_types, FILE_TYPES[doc_file_type(doc)].key)
}

// The source's name for the driver's state and the tests: "" (none),
// "auto-log" / "auto-bracketed" / "auto-tab" / "auto-pipe", or the definition's id.
field_source_name :: proc(doc: ^Document) -> string {
	if doc == nil || !doc.field_wrap {return ""}
	src := doc_field_source(doc)
	switch src.kind {
	case .None:
		return ""
	case .Definition:
		if src.slot >= 0 && src.slot < LANG_SLOTS && g_langs[src.slot].loaded {return g_langs[src.slot].def.id}
		return ""
	case .Auto:
		switch src.auto.kind {
		case .Bracketed:
			return "auto-bracketed"
		case .Tab:
			return "auto-tab"
		case .Pipe:
			return "auto-pipe"
		case .Log:
			return "auto-log"
		case .None:
		}
	}
	return ""
}
