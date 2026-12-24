// Layer: program -- what a screen reader is told (platform/uia.odin has the COM part).
//
// Design: the design notes. Built: the window, the
// text of the tab in front, its caret and selection, where the keyboard is, and the notices.
// A control joins as a row of a11y_nodes with a key of its own, from its layout procedure.
//
// Everything here runs on the main thread between frames, asks for the tab again by its
// number, and reads only the tab in front. Selecting, scrolling and moving the focus are
// kept for the next frame, where they come after the keys that were typed before them.
package main

import "base:intrinsics"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

@(private = "file")
A11y :: struct {
	rc:         ^Render_Ctx,
	// Asked for by a client, for the next frame.
	sel, show:  A11y_Ask,
	show_top:   bool,
	focus:      u64, // the tab whose text gets the keyboard
	// What the last events said.
	told:       bool,
	last:       A11y_Seen,
	last_path:  string,
}
@(private = "file")
g_a11y: A11y

@(private = "file")
A11y_Ask :: struct {
	id:     u64, // 0: nothing
	lo, hi: int,
}

@(private = "file")
A11y_Seen :: struct {
	id:            u64, // Document.gen
	focused:       bool,
	active:        bool,
	revision:      u64,
	epoch:         u64,
	length:        int,
	lo, hi, caret: int,
	notice:        u64,
}

// Called once, when the window is ready. A client's first question finds this.
a11y_start :: proc(rc: ^Render_Ctx) {
	g_a11y.rc = rc
	when NEWTPAD_TESTS { // a disk so slow that the time of a call is over after the first read
		if ms, ok := strconv.parse_int(os.get_env("NEWTPAD_TEST_READER_MS", context.temp_allocator)); ok {plat.uia_budget = time.Duration(ms) * time.Millisecond}
	}
	plat.uia_host_set(rc.window, {
		nodes = a11y_nodes,
		focus = a11y_focus,
		text = a11y_text,
		fix = a11y_fix,
		unit = a11y_unit,
		step = a11y_step,
		read = a11y_read,
		find = a11y_find,
		rects = a11y_rects,
		at = a11y_at,
		shown = a11y_shown,
		select = a11y_select,
		reveal = a11y_reveal,
	})
}

// The tab in front, and only that one: a client sees what a person sees. Not in the middle
// of an edit (a Windows dialog in a command brings calls too).
@(private = "file")
a11y_doc :: proc(id: u64) -> ^Document {
	d := app_active(g_a11y.rc.app)
	if d == nil || d.gen != id || d.batch || intrinsics.atomic_load(&d.editing) != 0 {return nil}
	return d
}

// A look at the text that says whether every byte could be read, and leaves a refused read
// for the frame, which answers it (doc_recover_from_fault).
@(private = "file")
look_begin :: proc(d: ^Document) -> (had: bool) {
	had = d.pt.fault
	d.pt.fault = false
	return
}
@(private = "file")
look_end :: proc(d: ^Document, had: bool) -> (clean: bool) {
	clean = !d.pt.fault
	d.pt.fault ||= had
	return
}

// Does typed text go into the tab's text?
@(private = "file")
a11y_text_focused :: proc(app: ^App, d: ^Document) -> bool {
	return !app.palette.active && !menu_is_active(app) && focus_current(app, d) == .Editor
}

@(private = "file")
a11y_modal :: proc(app: ^App) -> bool {return question_active(app) || sheet_is_open(app) || app.palette.active}

@(private = "file")
a11y_nodes :: proc(user: rawptr) -> []plat.Uia_Node {
	rc := g_a11y.rc
	d := app_active(rc.app)
	if d == nil {return nil}
	top, bot := doc_content_box(d, f32(rc.window.height))
	out := make([]plat.Uia_Node, 1, context.temp_allocator)
	if len(out) == 0 {return nil}
	out[0] = {
		key     = {.Text, d.gen},
		parent  = {kind = .Window},
		name    = doc_display_name(d),
		rect    = {0, top, doc_editor_right(d, f32(rc.window.width), rc.app.settings.split_frac), max(bot - top, 0)},
		focused = rc.window.active && a11y_text_focused(rc.app, d),
		enabled = !a11y_modal(rc.app),
	}
	return out
}

@(private = "file")
a11y_focus :: proc(user: rawptr, key: plat.Uia_Key) -> bool {
	if key.kind != .Text || a11y_doc(key.id) == nil || a11y_modal(g_a11y.rc.app) {return false}
	g_a11y.focus = key.id
	return true
}

@(private = "file")
a11y_text :: proc(user: rawptr, id: u64) -> (t: plat.Uia_Text, ok: bool) {
	rc := g_a11y.rc
	d := a11y_doc(id)
	if d == nil {return}
	t.length = d.pt.length
	t.lo, t.hi, t.caret = a11y_selection(d)
	if s := g_a11y.sel; s.id == id {
		// Asked for and not done yet: a client reads back what it has set.
		t.lo, t.hi, _ = a11y_fix(user, id, s.lo, s.hi)
		t.caret = t.hi
	}
	t.read_only = doc_read_only_view(d) || !tab_has_text(d)
	t.font = rc.app.settings.font_family
	t.font_pt = f64(BASE_PX) * 72 / 96
	return t, true
}

// The selection and the caret of the view. A rectangle has no such range: its caret.
@(private = "file")
a11y_selection :: proc(d: ^Document) -> (lo, hi, caret: int) {
	caret, _ = doc_view_point(d)
	lo, hi = doc_view_sel_range(d)
	if lo == hi || block_active(d) {lo, hi = caret, caret}
	return
}

// --- places -------------------------------------------------------------------------------

// `pos`, or the start of the character around it: the whole characters of the arrows
// (base/whole.odin), so that a client and the caret count the same ones.
@(private = "file")
char_start :: proc(d: ^Document, pos: int) -> int {return base.whole_floor(&d.pt, pos)}

@(private = "file")
char_end :: proc(d: ^Document, pos: int) -> int {return base.whole_next(&d.pt, pos)}

@(private = "file")
a11y_fix :: proc(user: rawptr, id: u64, lo, hi: int) -> (int, int, bool) {
	d := a11y_doc(id)
	if d == nil {return 0, 0, false}
	had := look_begin(d)
	a := char_start(d, lo)
	b := a if hi <= lo else max(a, char_start(d, hi))
	return a, b, look_end(d, had)
}

// THE UNITS CUT THE TEXT INTO PIECES WITHOUT A GAP AND WITHOUT AN OVERLAP: a piece's end is the
// next one's start, whatever place in it was asked about. Everything a reader does follows
// from that: the stops to the right are the stops to the left, and growing twice is growing
// once. Only the page is another thing: it starts at the row that was asked about.
//
// A piece without an end in sight (a line of 100 MB, a word of a megabyte) must not be read
// to its start. There the pieces are `first` bytes, and after that cuts at whole multiples of
// `seg` in the text, which any place in it can find.
@(private = "file")
Long :: struct {
	first, seg: int,
}
@(private = "file") LONG_WORD :: Long{1024, 1024}
@(private = "file") LONG_ROW :: Long{RENDER_LINE_CAP, 4096}
@(private = "file") LONG_LINE :: Long{128 * 1024, 64 * 1024}

// The piece around `pos` when it may be a long one. `start` with `known` is where the word or
// line starts, looked for over first + seg bytes. False: `pos` is in its first piece.
@(private = "file")
long_piece :: proc(d: ^Document, l: Long, pos, start: int, known: bool) -> (lo, hi: int, long: bool) {
	if known && (start + l.first >= d.pt.length || pos < char_start(d, start + l.first)) {return}
	lo = char_start(d, pos / l.seg * l.seg)
	hi = char_start(d, (pos / l.seg + 1) * l.seg)
	if hi <= pos {lo, hi = hi, char_start(d, (pos / l.seg + 2) * l.seg)} // `pos` is where the cut was moved to
	if known {lo = max(lo, char_start(d, start + l.first))}
	return lo, hi, true
}

// `hi` past the end of a first piece that is too long.
@(private = "file")
long_cut :: proc(d: ^Document, l: Long, start, hi: int) -> int {
	return hi if hi <= start + l.first else char_start(d, start + l.first)
}

@(private = "file")
unit_word :: proc(d: ^Document, pos: int) -> (lo, hi: int) {
	L := d.pt.length
	if pos >= L {return L, L}
	l := LONG_WORD
	from := max(0, pos - l.first - l.seg - 1)
	buf: [2 * (1024 + 1024) + 2]u8
	b := buf[:min(len(buf), L - from)]
	b = b[:base.pt_read(&d.pt, from, b)]
	// A word starts where a run of letters or of signs starts, and takes the spaces after it.
	// Every line starts one.
	starts :: proc(b: []u8, i: int) -> bool {
		if b[i - 1] == '\n' {return true}
		c := base.char_class(b[i])
		return c != .Space && c != base.char_class(b[i - 1])
	}
	at := pos - from
	if at >= len(b) {return pos, pos}
	i := at
	for i > 0 && !starts(b, i) {i -= 1}
	start, known := from + i, i > 0 || from == 0
	e := at + 1
	for e < len(b) && !starts(b, e) {e += 1}
	plo, phi, long := long_piece(d, l, pos, start, known)
	if long {return plo, min(phi, from + e)}
	return start, long_cut(d, l, start, from + e)
}

@(private = "file")
unit_line :: proc(d: ^Document, pos: int) -> (lo, hi: int) {
	l := LONG_LINE
	start, known := base.pt_line_start_cap(&d.pt, pos, l.first + l.seg)
	plo, phi, long := long_piece(d, l, pos, start, known)
	from := plo if long else start
	e, exact := base.pt_line_end_cap_ex(&d.pt, from, l.first + l.seg)
	end := e + 1 if exact && e < d.pt.length else e
	if long {return plo, min(phi, end)}
	return start, long_cut(d, l, start, end)
}

// A row on the screen. With wrap off it is the line.
@(private = "file")
unit_row :: proc(d: ^Document, pos: int) -> (lo, hi: int) {
	t := g_a11y.rc.text
	l := LONG_ROW
	start, known := base.pt_line_start_cap(&d.pt, pos, l.first + l.seg)
	if plo, phi, long := long_piece(d, l, pos, start, known); long {
		e, exact := base.pt_line_end_cap_ex(&d.pt, plo, l.seg + base.CHAR_MAX)
		return plo, min(phi, e + 1 if exact && e < d.pt.length else phi)
	}
	lo = eff_row_start(d, t, pos, d.view_cols)
	next, more := eff_next_row(d, t, lo, d.view_cols)
	hi = next if more else d.pt.length
	return lo, long_cut(d, l, start, hi)
}

@(private = "file")
page_rows :: proc(d: ^Document) -> int {
	return max(doc_visible_rows(d, f32(g_a11y.rc.window.height), g_a11y.rc.line_h), 1)
}

@(private = "file")
unit_at :: proc(d: ^Document, pos: int, unit: plat.Uia_Unit) -> (lo, hi: int) {
	switch unit {
	case .Character:
		if pos >= d.pt.length {return d.pt.length, d.pt.length}
		return pos, char_end(d, pos)
	case .Word:
		return unit_word(d, pos)
	case .Line:
		return unit_row(d, pos)
	case .Paragraph:
		return unit_line(d, pos)
	case .Page:
		lo, hi = unit_row(d, pos)
		for _ in 1 ..< page_rows(d) {
			if hi >= d.pt.length || plat.uia_time_up() {break}
			_, hi = unit_row(d, hi)
		}
		return
	case .Format, .Document: // the whole text has one font
	}
	return 0, d.pt.length
}

@(private = "file")
a11y_unit :: proc(user: rawptr, id: u64, pos: int, unit: plat.Uia_Unit) -> (lo, hi: int, ok: bool) {
	d := a11y_doc(id)
	if d == nil {return}
	had := look_begin(d)
	lo, hi = unit_at(d, pos, unit)
	return lo, hi, look_end(d, had)
}

// One boundary further. `pos` itself: there is none.
@(private = "file")
unit_step :: proc(d: ^Document, pos: int, unit: plat.Uia_Unit, forward: bool) -> int {
	if unit == .Page {
		p := pos
		for _ in 0 ..< page_rows(d) {
			q := unit_step(d, p, .Line, forward)
			if q == p || plat.uia_time_up() {break}
			p = q
		}
		return p
	}
	lo, hi := unit_at(d, pos, unit)
	if forward {return max(hi, pos)}
	if lo < pos || pos == 0 {return lo}
	lo, _ = unit_at(d, char_start(d, pos - 1), unit)
	return min(lo, pos)
}

@(private = "file")
a11y_step :: proc(user: rawptr, id: u64, pos: int, unit: plat.Uia_Unit, n: int) -> (to, moved: int, ok: bool) {
	d := a11y_doc(id)
	if d == nil {return}
	had := look_begin(d)
	to = pos
	for _ in 0 ..< abs(n) {
		p := unit_step(d, to, unit, n > 0)
		if p == to || d.pt.fault {break}
		to = p
		moved += 1 if n > 0 else -1
		if plat.uia_time_up() {break}
	}
	return to, moved, look_end(d, had)
}

// --- the text -----------------------------------------------------------------------------

@(private = "file")
a11y_read :: proc(user: rawptr, id: u64, lo, hi: int) -> (out: []u8, whole, ok: bool) {
	d := a11y_doc(id)
	if d == nil {return}
	a := clamp(lo, 0, d.pt.length)
	b := make([]u8, clamp(hi, a, d.pt.length) - a, context.temp_allocator)
	if b == nil && hi > a && a < d.pt.length {return} // no memory
	had := look_begin(d)
	n := 0
	for n < len(b) && !d.pt.fault {
		part := b[n:min(len(b), n + base.SRC_BULK)]
		got := base.pt_read(&d.pt, a + n, part)
		if got == 0 {break}
		n += got
		if plat.uia_time_up() {break}
	}
	return b[:n], n == len(b), look_end(d, had)
}

@(private = "file") PART :: 64 * 1024

@(private = "file")
a11y_find :: proc(user: rawptr, id: u64, lo, hi: int, what: []u8, back, fold: bool) -> (at, n: int, ok: bool) {
	d := a11y_doc(id)
	if d == nil || len(what) == 0 {return}
	ft, made := base.fold_text_make(what, fold, context.temp_allocator)
	if !made {return}
	buf := make([]u8, PART + ft.most, context.temp_allocator)
	if len(buf) != PART + ft.most {return}
	had := look_begin(d)
	at, n, ok = find_scan(d, &ft, buf, lo, hi, back)
	return at, n, look_end(d, had) && ok
}

@(private = "file")
find_scan :: proc(d: ^Document, ft: ^base.Fold_Text, buf: []u8, lo, hi: int, back: bool) -> (at, n: int, ok: bool) {
	// Parts of the range, each read on by the length of a match. In a part the first match is
	// taken, or the last one when it goes back.
	p := hi if back else lo
	for back ? p > lo : p < hi {
		from := max(lo, p - PART) if back else p
		to := p if back else min(hi, p + PART)
		b := buf[:min(hi, to + ft.most) - from]
		if base.pt_read(&d.pt, from, b) != len(b) || d.pt.fault {return}
		n = -1
		for i in 0 ..< to - from {
			if !ft.first[b[i]] {continue}
			if m := base.fold_match(ft, b[i:]); m >= 0 {
				at, n = from + i, m
				if !back {break}
			}
		}
		if n >= 0 {return at, n, true}
		p = from if back else to
		if (back ? p > lo : p < hi) && plat.uia_time_up() {return} // not known
	}
	return 0, -1, true
}

// --- the picture --------------------------------------------------------------------------

@(private = "file")
drawn_rows :: proc(d: ^Document) -> int {return doc_drawn_rows(d, f32(g_a11y.rc.window.height), g_a11y.rc.line_h)}

// Is the text itself on the screen? In a table and in the Read view its places are not.
@(private = "file")
a11y_text_drawn :: proc(d: ^Document) -> bool {return !d.table && d.md_mode != .Preview}

@(private = "file")
a11y_rects :: proc(user: rawptr, id: u64, lo, hi: int) -> (out: [][4]f32, ok: bool) {
	rc := g_a11y.rc
	d := a11y_doc(id)
	if d == nil {return}
	if !a11y_text_drawn(d) || lo == hi {return nil, true}
	rows := drawn_rows(d)
	q := make([]plat.Quad, rows, context.temp_allocator)
	n := doc_range_rects(d, rc.text, rc.px, rc.char_w, len(q), lo, hi, q)
	out = make([][4]f32, n, context.temp_allocator)
	top, bot := doc_content_box(d, f32(rc.window.height))
	left, right := GUTTER.clip_x, doc_editor_right(d, f32(rc.window.width), rc.app.settings.split_frac)
	k := 0
	for i in 0 ..< len(out) {
		x0, x1 := max(q[i].pos.x, left), min(q[i].pos.x + q[i].size.x, right)
		y0, y1 := max(q[i].pos.y, top), min(q[i].pos.y + q[i].size.y, bot)
		if x1 <= x0 || y1 <= y0 {continue}
		out[k] = {x0, y0, x1 - x0, y1 - y0}
		k += 1
	}
	return out[:k], true
}

@(private = "file")
a11y_at :: proc(user: rawptr, id: u64, x, y: i32) -> (int, bool) {
	rc := g_a11y.rc
	d := a11y_doc(id)
	if d == nil {return 0, false}
	if !a11y_text_drawn(d) {
		p, _ := doc_view_point(d)
		return p, true
	}
	return char_start(d, doc_pos_at(d, rc.text, x, y, rc.px, rc.char_w, max(drawn_rows(d), 1))), true
}

@(private = "file")
a11y_shown :: proc(user: rawptr, id: u64) -> (out: [][2]int, ok: bool) {
	d := a11y_doc(id)
	if d == nil {return}
	it := visible_begin(d, g_a11y.rc.text, drawn_rows(d))
	rs := make([dynamic][2]int, context.temp_allocator)
	for {
		_, start, end, _, line_end, _, more := visible_next(&it)
		if !more {break}
		if it.kind == .Gap {continue} // it stands for hidden lines and has no text
		hi := end + 1 if line_end && end < d.pt.length && doc_byte(d, end) == '\n' else end
		// The rows of one piece of the text are one range. In the filter a hidden line ends it.
		if n := len(rs); n > 0 && rs[n - 1][1] == start {rs[n - 1][1] = hi} else {append(&rs, [2]int{start, hi})}
	}
	if len(rs) == 0 {append(&rs, [2]int{d.top, d.top})}
	return rs[:], true
}

// --- what a client asks to change: never the text ------------------------------------------

@(private = "file")
a11y_may_move :: proc(d: ^Document) -> bool {
	return d != nil && !a11y_modal(g_a11y.rc.app) && a11y_text_drawn(d) && !doc_filtering(d)
}

@(private = "file")
a11y_select :: proc(user: rawptr, id: u64, lo, hi: int) -> bool {
	if !a11y_may_move(a11y_doc(id)) {return false}
	g_a11y.sel = {id, lo, hi}
	return true
}

@(private = "file")
a11y_reveal :: proc(user: rawptr, id: u64, pos: int, top: bool) -> bool {
	if !a11y_may_move(a11y_doc(id)) {return false}
	g_a11y.show, g_a11y.show_top = {id, pos, pos}, top
	return true
}

// In the frame, after the keys: what was typed before the client asked is in the text by now.
// The places are fixed again for that reason.
a11y_apply :: proc(app: ^App, window: ^plat.Window, t: ^plat.Text, rows, drawn: int) {
	a := &g_a11y
	if a.sel.id == 0 && a.show.id == 0 && a.focus == 0 || plat.window_input_pending(window) {return}
	sel, show, focus := a.sel, a.show, a.focus
	a.sel, a.show, a.focus = {}, {}, 0
	d := app_active(app)
	if d == nil || a11y_modal(app) {return}
	if focus == d.gen {
		menu_close(app)
		focus_region_set(app, d, .Editor)
	}
	if !a11y_may_move(d) {return}
	if sel.id == d.gen {
		if lo, hi, ok := a11y_fix(nil, d.gen, sel.lo, sel.hi); ok {doc_select_range(d, lo, hi)}
	}
	if show.id == d.gen {
		if p, _, ok := a11y_fix(nil, d.gen, show.lo, show.lo); ok {
			row := eff_row_start(d, t, p, d.view_cols)
			if a.show_top {
				d.top = min(row, doc_max_top(d, t, rows))
			} else if row < d.top {
				d.top = row
			} else {
				at := d.top
				for _ in 0 ..< drawn {
					if at >= row {break}
					next, more := eff_next_row(d, t, at, d.view_cols)
					if !more {break}
					at = next
				}
				if at < row {
					d.top = row
					doc_scroll(d, t, -(rows - 1), rows)
				}
			}
		}
	}
}

// The end of a frame, after it is shown: what a client is told. The one place, because an
// event brings the client's next question at once.
a11y_frame :: proc(rc: ^Render_Ctx) {
	a := &g_a11y
	if a.rc != rc || !plat.uia_listening() {
		a.told = false
		return
	}
	app := rc.app
	d := app_active(app)
	if d == nil {return}
	now := A11y_Seen {
		id       = d.gen,
		focused  = a11y_text_focused(app, d),
		active   = rc.window.active,
		revision = d.revision,
		epoch    = d.offset_epoch,
		length   = d.pt.length,
		notice   = app.notice_serial if notice_shows(app) else a.last.notice,
	}
	now.lo, now.hi, now.caret = a11y_selection(d)
	was := a.last
	first := !a.told
	a.last, a.told = now, true
	renamed := d.path != a.last_path
	if renamed {
		delete(a.last_path)
		a.last_path = strings.clone(d.path)
	}
	key := plat.Uia_Key{.Text, d.gen}
	other := now.id != was.id
	if !first && other {plat.uia_raise(key, .Tree)}
	// Where the keyboard is. In a part that has no element yet (a menu, Find, Settings) it
	// is told to be on the window, and never on the text: keys do not go there.
	if now.active && (first || other || now.focused != was.focused || !was.active) {
		plat.uia_raise(key if now.focused else {kind = .Window}, .Focus)
	}
	if first {return}
	if !other {
		if now.revision != was.revision || now.epoch != was.epoch || now.length != was.length {plat.uia_raise(key, .Text)}
		if now.lo != was.lo || now.hi != was.hi || now.caret != was.caret {plat.uia_raise(key, .Selection)}
		// A saved text has a name now. Not the first words of an untitled one: they change
		// with each letter, and a reader would speak them each time.
		if renamed && d.path != "" {plat.uia_raise_name(key, doc_display_name(d))}
	}
	if now.notice != was.notice {plat.uia_say(app.notice, app.notice_kind == .Error)}
}
