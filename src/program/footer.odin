// Layer: program -- the footer.
//
// What used to be the status bar. ui.footer_layout places the cells; this file
// decides WHICH cells there are, what they say, what a click on each does, and
// owns the footer's hover, keyboard focus and flyouts. One producer,
// doc_footer_layout, is read by the draw (render_frame), the click and the
// pointer cursor (main.odin), the keyboard (footer_key_*), the flyouts' anchor
// and the driver's `status.cell[k]`.
//
// THE OWNER'S RULE (Q4 = A). Position (and the selection, when there is one) and
// the file type are always shown. Encoding, line endings and tab size show only
// when they are UNUSUAL, or while the footer is revealed -- the pointer over it,
// keyboard focus in it, a flyout open from it, or one second after the pointer
// leaves. "Unusual" (footer_cell_unusual):
//   - encoding: anything but UTF-8;
//   - line endings: Mixed (in Warning);
//   - tab size: the head of the file is indented with tabs (the tab size then
//     decides what the file looks like) or with both tabs and spaces (Warning).
// Revealed cells sit LEFT of every cell shown at rest, so nothing on screen moves
// when they appear (ui.footer_layout states and tests the rule).
package main

import fmt "src:say"
import "core:time"
import base "src:base"
import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

Footer_Kind :: enum u8 {
	// The left side, left to right.
	Message, // what is wrong and not on the screen (tab_note_waiting): "Changed on disk". It never gives way
	Saved,
	Selection,
	Following,
	Field_Wrap, // "Field wrap" / "Field wrap: no fields found" while it is on (the old bar's view name)
	Info, // "340 lines · 12.4 KB": revealed only (the old line-count and size cells)
	// The right side, from the right edge (spec's order).
	Position,
	Type,
	Enc,
	Eol,
	Tab,
	Zoom,
	Md_View,
	Table_View,
}

// What the head of a file is indented with (doc_indent).
Indent_Kind :: enum u8 {
	None,
	Spaces,
	Tabs,
	Mixed,
}

FOOTER_LINGER_MS :: 1000 // spec: the hover cells stay 1 s after the pointer leaves
FOOTER_MIN_REVEAL_H_96 :: f32(300) // spec: below this the hover cells stay hidden
FOOTER_FLYOUT_W_96 :: f32(290)
FOOTER_FLYOUT_GAP_96 :: f32(6)
FOOTER_INDENT_SCAN :: 64 * 1024

Footer_State :: struct {
	over:      bool, // the pointer is over the footer
	left_at:   time.Tick, // when it last left
	left_ok:   bool,
	// Keyboard focus (F6): which stop has it. By KIND and segment, not by index,
	// so a cell appearing or dropping does not move the focus to its neighbor.
	focus:     bool,
	focus_k:   Footer_Kind,
	focus_seg: int,
	// The cell whose flyout is open (a menu or the file-type list).
	fly:       Footer_Kind,
	// The pointer as the input phase last saw it: the draw's hover fill reads this
	// rather than asking the window (-1 headless, so a render draws no hover).
	px, py:    f32,
}

Footer_Cell :: struct {
	kind:   Footer_Kind,
	label:  string,
	role:   Color_Role,
	cmd:    Command_Id, // what a click runs, when it is a plain command
	flyout: bool, // a click opens a flyout instead
	segs:   [ui.FOOTER_SEGS_MAX]string,
	nseg:   int,
	seg_on: int,
	// The cell's width comes from this string instead of the label, and the label
	// is drawn right-aligned inside it: the position cell sizes itself to its
	// widest figures (so a caret move never resizes it) without drawing the
	// figure-space gaps that read as `Ln    1, Col   1`.
	slot:   string,
	o:      ui.Footer_Cell_Out,
}

Footer :: struct {
	cells:    []Footer_Cell, // shown, the left side then the right side (right to left)
	nleft:    int,
	bar:      ui.Rect,
	free:     ui.Rect, // between the sides: the message run and the notice
	msg:      string,
	msg_x:    f32,
	revealed: bool,
	base_y:   f32, // the caption baseline every footer text sits on
}

footer_metrics :: proc() -> ui.Footer_Metrics {
	w :: proc(v: f32) -> f32 {return f32(int(sx(v) + 0.5))}
	return {
		h = STATUS_BAR_H, cell_h = w(22), pad_l = w(10), pad_r = w(8), cell_pad = w(8), gap = w(2),
		seg_h = w(20), seg_pad = w(10), seg_gap = w(2), track_pad = w(2), min_left = w(120), min_label = w(24),
	}
}

// Is the footer revealed this frame? Read off state the input phase wrote.
footer_revealed :: proc(app: ^App, winh: f32) -> bool {
	if app == nil || winh < sx(FOOTER_MIN_REVEAL_H_96) {return false}
	f := &app.footer
	if f.over || f.focus || footer_flyout_open(app) {return true}
	return f.left_ok && time.duration_milliseconds(app_since(f.left_at)) < FOOTER_LINGER_MS
}

// A flyout from the footer is open.
footer_flyout_open :: proc(app: ^App) -> bool {
	return (app.menu.ctx && app.menu.fly) || (app.palette.active && app.palette.fly)
}

// Milliseconds until the linger ends, for the idle wait (a resting pointer sends
// no messages, so the frame that hides the cells has to be woken for).
footer_wait_ms :: proc(app: ^App) -> (int, bool) {
	f := &app.footer
	if f.over || !f.left_ok {return 0, false}
	left := FOOTER_LINGER_MS - int(time.duration_milliseconds(app_since(f.left_at)))
	if left <= 0 {
		f.left_ok = false // spent: the wait is no longer owed
		return 0, false
	}
	return left + 1, true
}

// Input phase: is the pointer over the footer? Live cursor, not win.mouse_y.
footer_hover_update :: proc(app: ^App, win: ^plat.Window) {
	cx, cy := plat.window_cursor_client(win)
	H := f32(win.height)
	over := cy >= 0 && f32(cy) >= H - STATUS_BAR_H && f32(cy) < H && cx >= 0 && cx < win.width
	f := &app.footer
	if f.over && !over {f.left_at, f.left_ok = app_now(), true}
	f.over = over
	f.px, f.py = f32(cx), f32(cy)
}

// What the head of the file is indented with: the first 64 KB, cached on the
// revision and length so a still document costs nothing.
doc_indent :: proc(doc: ^Document) -> Indent_Kind {
	if doc.indent_rev == doc.revision + 1 && doc.indent_len == doc.pt.length {return doc.indent}
	n := min(doc.pt.length, FOOTER_INDENT_SCAN)
	buf := make([]u8, n, context.temp_allocator)
	got := base.pt_read(&doc.pt, 0, buf)
	tabs, spaces := 0, 0
	bol := true
	for i in 0 ..< got {
		c := buf[i]
		if bol {
			if c == '\t' {
				tabs += 1
			} else if c == ' ' && i + 1 < got && buf[i + 1] == ' ' {
				spaces += 1
			}
		}
		bol = c == '\n'
	}
	k := Indent_Kind.None
	switch {
	case tabs > 0 && spaces > 0:
		k = .Mixed
	case tabs > 0:
		k = .Tabs
	case spaces > 0:
		k = .Spaces
	}
	doc.indent, doc.indent_rev, doc.indent_len = k, doc.revision + 1, doc.pt.length
	return k
}

// Is this cell shown at rest because what it says is unusual? THE RULE, in one
// place: the layout reads it and the tests sabotage it.
footer_cell_unusual :: proc(doc: ^Document, k: Footer_Kind) -> bool {
	#partial switch k {
	case .Enc:
		return doc.enc != .UTF8
	case .Eol:
		return doc_eol_shown(doc) == .Mixed
	case .Tab:
		ik := doc_indent(doc)
		return ik == .Tabs || ik == .Mixed
	}
	return false
}

@(private = "file")
fdigits :: proc(n: int) -> int {
	d, v := 1, n
	for v >= 10 {v /= 10;d += 1}
	return d
}

@(private = "file")
ffig :: proc(k: int) -> string {
	s := ""
	for _ in 0 ..< min(k, 16) {s = fmt.tprintf("%s%s", s, STATUS_FIGURE_SPACE)}
	return s
}

@(private = "file")
frpad :: proc(s: string, w: int) -> string {
	if len(s) >= w {return s}
	return fmt.tprintf("%s%s", ffig(w - len(s)), s)
}

// Where a cell's label starts: its layout origin, or -- for a cell with a slot
// (the position) -- right-aligned in the slot's width, on a whole pixel.
footer_label_x :: proc(text: ^plat.Text, c: ^Footer_Cell) -> f32 {
	if c.slot == "" {return c.o.tx}
	if c.kind == .Selection {return c.o.tx} // on the left side: the room is at its end
	return f32(int(c.o.tx + max(0, c.o.label_w - chrome_text_w(text, c.label, UI_SMALL_PX)) + 0.5))
}

// The position cell's text as DRAWN: `Ln 1, Col 1`, no padding. Until Hearth
// batch 6 the numbers were padded with figure spaces to a fixed slot, which kept
// the cell from resizing but drew `Ln    1, Col   1` -- gaps where no digit is.
// The slot (footer_position_slot) now sizes the cell and the text right-aligns in
// it, so the right edge -- the edge the cells to its left are laid out from --
// never moves, and nothing draws a gap.
//
// With several carets it says how many: "3 carets".
footer_position_text :: proc(doc: ^Document, text: ^plat.Text) -> string {
	if n := carets_count(doc); n > 1 {return fmt.tprintf("%s carets", count_text(n))}
	ln, cl, lex := footer_position_nums(doc, text)
	lns := fmt.tprintf("%d", ln) if lex else fmt.tprintf("~%d", ln)
	cls := fmt.tprintf("%d", cl)
	switch {
	case ln > 0 && cl > 0:
		return fmt.tprintf("Ln %s, Col %s", lns, cls)
	case cl > 0:
		return fmt.tprintf("Col %s", cls)
	case ln > 0:
		return fmt.tprintf("Ln %s", lns)
	}
	return "Ln -, Col -"
}

@(private = "file")
footer_position_nums :: proc(doc: ^Document, text: ^plat.Text) -> (ln, cl: int, lex: bool) {
	lex = true
	if doc.find.all.on {
		ln = doc.find.all.line
	} else if filter_list_owns(doc) {
		ln, cl = filter_status_pos(doc, text)
	} else {
		ln, lex = doc_cursor_line(doc)
		cl = doc_cursor_col(doc, text)
	}
	return
}

// The position cell's WIDTH: each number right-aligned in a slot of figure
// spaces, sized for the file's line count and three column digits, so moving the
// caret never resizes the cell (and so never moves the cells to its left).
footer_position_slot :: proc(doc: ^Document, text: ^plat.Text) -> string {
	ln, cl: int
	lex := true
	if filter_list_owns(doc) {
		ln, cl = filter_status_pos(doc, text)
	} else {
		ln, lex = doc_cursor_line(doc)
		cl = doc_cursor_col(doc, text)
	}
	lnw := max(4, fdigits(doc_line_count(doc)))
	lns := frpad(fmt.tprintf("%d", ln), lnw) if lex else frpad(fmt.tprintf("~%d", ln), lnw)
	cls := frpad(fmt.tprintf("%d", cl), 3)
	switch {
	case ln > 0 && cl > 0:
		return fmt.tprintf("Ln %s, Col %s", lns, cls)
	case cl > 0:
		return fmt.tprintf("Col %s", cls)
	case ln > 0:
		return fmt.tprintf("Ln %s", lns)
	}
	return "Ln -, Col -"
}

// The selection cell's text, or "" with no selection: `42 characters selected, 3 lines`.
// The number is CHARACTERS, line breaks counting none (doc_sel_measure), so a selection of
// only line breaks says its lines and no characters.
//
// `slot`: the same words with their widest numbers and the plural, which size the cell:
// a growing selection moves nothing beside it until it passes 9,999 characters or 99
// lines. The text itself starts at the cell's left edge (footer_label_x). `short`: for a
// footer with no room for the words.
footer_selection_text :: proc(doc: ^Document, slot := false, short := false) -> string {
	nc, nl: int
	exact: bool
	if doc.find.all.on {return ""}
	if filter_list_owns(doc) {
		listed: bool
		nc, nl, exact, listed = filter_sel_measure(doc)
		if !listed {return ""}
	} else {
		lo, hi := doc_sel_range(doc)
		if hi <= lo || carets_on(doc) {return ""} // the number of one of them would be no answer
		nc, nl, exact = doc_sel_measure(doc)
	}
	chars, lines := count_text(nc), count_text(nl)
	one := nc == 1 && exact
	if slot {
		if nc < 10_000 {chars, one = "0,000", false}
		if nc > 0 && nl < 100 {lines, nl = "00", 2} // room for the lines before there are two
	}
	if short {return fmt.tprintf("%s%s selected", chars, "" if exact else "+")}
	what := "character" if one else "characters"
	switch {
	case !exact:
		return fmt.tprintf("%s+ characters selected", chars)
	case nc == 0 && nl > 0:
		return fmt.tprintf("%s %s selected", lines, "line" if nl == 1 else "lines")
	case nl > 1:
		return fmt.tprintf("%s %s selected, %s lines", chars, what, lines)
	}
	return fmt.tprintf("%s %s selected", chars, what)
}

// The file's size as the Info cell says it, or "" for an empty buffer.
footer_size_text :: proc(doc: ^Document) -> string {
	l := doc.pt.length
	switch {
	case l <= 0:
		return ""
	case l >= 1024 * 1024 * 1024:
		return fmt.tprintf("%.1f GB", f64(l) / (1024 * 1024 * 1024))
	case l >= 1024 * 1024:
		return fmt.tprintf("%.1f MB", f64(l) / (1024 * 1024))
	case l >= 1024:
		return fmt.tprintf("%.1f KB", f64(l) / 1024)
	}
	return fmt.tprintf("%d B", l)
}

FOOTER_MD_SEGS :: [3]string{"Write", "Split", "Read"}
FOOTER_MD_MODES :: [3]Md_Mode{.Off, .Split, .Preview}
FOOTER_TABLE_SEGS :: [2]string{"Text", "Table"}

// WHICH TABS SHOW THE VIEW SWITCHES. Only a tab whose TYPE has the views: Write | Split | Read
// on a type with a reader (Markdown, and HTML since v0.134.0), Text | Table on
// delimited data (CSV, TSV, CSV with semicolons, PSV). An untitled or plain tab
// shows neither -- on it the switches were of little use, and on an untitled tab
// Text | Table dropped out below about 480 px.
//
// The COMMANDS are not gated here. doc_can_markdown and doc_can_table still let
// an untitled buffer into any view (you do not know what it will become), so
// Ctrl+M, Ctrl+T, the View menu and the palette work where they did. And a tab
// that is IN a view keeps its switch whatever its type: an untitled tab put in
// Split by Ctrl+M shows Write | Split | Read, so the way back is on screen.
footer_offers_md_views :: proc(doc: ^Document) -> bool {
	if about_tab(doc) || !doc_can_markdown(doc) {return false}
	return doc.md_mode != .Off || FILE_TYPES[doc_file_type(doc)].reader != .None
}
footer_offers_table :: proc(doc: ^Document) -> bool {
	if about_tab(doc) || !doc_can_table(doc) {return false}
	return doc.table || FILE_TYPES[doc_file_type(doc)].delim != 0
}

// THE PRODUCER.
@(optimization_mode = "favor_size")
doc_footer_layout :: proc(app: ^App, doc: ^Document, text: ^plat.Text, winw, winh: f32) -> (F: Footer) {
	m := footer_metrics()
	F.bar = {0, winh - m.h, winw, m.h}
	F.base_y = chrome_baseline(text, F.bar.y, m.h, UI_SMALL_PX)
	// Errors and notes are the notice card's since Hearth batch 7 (notice.odin);
	// the bar keeps only "Saved" (spec: a plain save shows no card).
	if doc == nil || doc.kind != .Text {return}
	F.revealed = footer_revealed(app, winh)

	cells := make([dynamic]Footer_Cell, 0, 13, context.temp_allocator)
	ins := make([dynamic]ui.Footer_Cell_In, 0, 13, context.temp_allocator)
	add :: proc(cells: ^[dynamic]Footer_Cell, ins: ^[dynamic]ui.Footer_Cell_In, text: ^plat.Text, c: Footer_Cell, side: ui.Footer_Side, reveal, keep: bool) {
		in_ := ui.Footer_Cell_In{side = side, reveal = reveal, keep = keep}
		if c.nseg > 0 {
			ws := make([]f32, c.nseg, context.temp_allocator)
			for k in 0 ..< c.nseg {ws[k] = chrome_text_w(text, c.segs[k], UI_SMALL_PX)}
			in_.segs = ws
		} else {
			in_.w = chrome_text_w(text, c.slot if c.slot != "" else c.label, UI_SMALL_PX)
		}
		append(cells, c)
		append(ins, in_)
	}

	// ---- the left side ----
	if s := tab_note_waiting(app, doc, text, winw, winh); s != "" {
		add(&cells, &ins, text, {kind = .Message, label = s, role = .Warning}, .Left, false, false)
		ins[len(ins) - 1].must = true
	}
	if app != nil && app_saved_active(app) {
		add(&cells, &ins, text, {kind = .Saved, label = "Saved", role = .Success}, .Left, false, false)
	}
	if s := footer_selection_text(doc); s != "" {
		add(&cells, &ins, text, {kind = .Selection, label = s, slot = footer_selection_text(doc, true), role = .Accent_Text}, .Left, false, false)
	}
	// `Following`: the view is pinned to the bottom of a file that grew while open.
	// A click scrolls a page up, which is what stops following.
	if doc.tail_grown && doc_tail_pinned(doc, text) && doc_tail_scrollable(doc, text) {
		add(&cells, &ins, text, {kind = .Following, label = "Following", role = .Text_Muted, cmd = .Stop_Following}, .Left, false, false)
	}
	// Field wrap names itself while it is on, and says when it found no fields to
	// break at -- the old bar's view name, which was the only place that said so.
	// A click turns it off.
	if doc.field_wrap && doc.kind == .Text {
		lbl := "Field wrap: no fields found" if doc_field_source(doc).kind == .None else "Field wrap"
		add(&cells, &ins, text, {kind = .Field_Wrap, label = lbl, role = .Text_Muted, cmd = .Toggle_Field_Wrap}, .Left, false, false)
	}
	{
		info := count_lines(doc_line_count(doc))
		if sz := footer_size_text(doc); sz != "" {info = fmt.tprintf("%s · %s", info, sz)}
		add(&cells, &ins, text, {kind = .Info, label = info, role = .Text_Muted}, .Left, true, false)
	}

	// ---- the right side, from the right edge ----
	add(&cells, &ins, text, {kind = .Position, label = footer_position_text(doc, text), slot = footer_position_slot(doc, text), role = .Text_Muted, cmd = .Goto_Line}, .Right, false, true)
	add(&cells, &ins, text, {kind = .Type, label = FILE_TYPES[doc_file_type(doc)].name, role = .Text_Muted, flyout = true}, .Right, false, true)
	{
		u := footer_cell_unusual(doc, .Enc)
		add(&cells, &ins, text, {kind = .Enc, label = enc_name(doc.enc), role = .Text_Muted, flyout = true}, .Right, !u, false)
	}
	{
		u := footer_cell_unusual(doc, .Eol)
		add(&cells, &ins, text, {kind = .Eol, label = base.line_ending_name(doc_eol_shown(doc)), role = .Warning if u else .Text_Muted, flyout = true}, .Right, !u, false)
	}
	{
		u := footer_cell_unusual(doc, .Tab)
		lab := fmt.tprintf("Tab size: %d", plat.text_tab_width(text))
		mixed := doc_indent(doc) == .Mixed
		if mixed {lab = fmt.tprintf("%s · mixed indent", lab)}
		add(&cells, &ins, text, {kind = .Tab, label = lab, role = .Warning if mixed else .Text_Muted, flyout = true}, .Right, !u, false)
	}
	if app != nil && app.settings.zoom_pct > 0 && app.settings.zoom_pct != ZOOM_DEFAULT {
		add(&cells, &ins, text, {kind = .Zoom, label = fmt.tprintf("%d %%", app.settings.zoom_pct), role = .Text_Muted, cmd = .Zoom_Reset}, .Right, false, false)
	}
	if footer_offers_md_views(doc) {
		c := Footer_Cell{kind = .Md_View, role = .Text_Muted, nseg = 3}
		segs, modes := FOOTER_MD_SEGS, FOOTER_MD_MODES
		for k in 0 ..< 3 {
			c.segs[k] = segs[k]
			if modes[k] == doc.md_mode {c.seg_on = k}
		}
		add(&cells, &ins, text, c, .Right, false, true)
	}
	if footer_offers_table(doc) {
		c := Footer_Cell{kind = .Table_View, role = .Text_Muted, nseg = 2, seg_on = 1 if doc.table else 0}
		segs := FOOTER_TABLE_SEGS
		c.segs[0], c.segs[1] = segs[0], segs[1]
		add(&cells, &ins, text, c, .Right, false, true)
	}

	out := make([]ui.Footer_Cell_Out, len(ins), context.temp_allocator)
	L := ui.footer_layout(ins[:], F.bar, F.revealed, m, out)
	shown := make([]Footer_Cell, len(L.cells), context.temp_allocator)
	for o, k in L.cells {
		shown[k] = cells[o.i]
		shown[k].o = o
		if shown[k].nseg == 0 && o.label_w < ins[o.i].w {
			// The left side gave way: the label is ellipsized to its box.
			if shown[k].kind == .Selection && chrome_text_w(text, shown[k].label, UI_SMALL_PX) > o.label_w {shown[k].label = footer_selection_text(doc, short = true)}
			shown[k].label = chrome_text_fit(text, shown[k].label, o.label_w, UI_SMALL_PX)
		}
	}
	F.cells = shown
	F.nleft = L.nleft
	F.free = L.free
	F.msg = status_busy_text(doc)
	F.msg_x = F.free.x + sx(8)
	return
}

// The shown cell of this kind, or nil.
footer_cell_of :: proc(F: ^Footer, k: Footer_Kind) -> ^Footer_Cell {
	for &c in F.cells {if c.kind == k {return &c}}
	return nil
}

// The shown cells in screen order, left to right (F.cells keeps the right side
// right to left, the order it was placed in).
footer_cells_by_x :: proc(F: ^Footer) -> []^Footer_Cell {
	out := make([]^Footer_Cell, len(F.cells), context.temp_allocator)
	for &c, i in F.cells {out[i] = &c}
	for i in 1 ..< len(out) {
		for j := i; j > 0 && out[j].o.hit.x < out[j - 1].o.hit.x; j -= 1 {out[j], out[j - 1] = out[j - 1], out[j]}
	}
	return out
}

// The cell at (x, y), and the switch segment under it (-1 for a plain cell).
footer_cell_at :: proc(F: ^Footer, x, y: f32) -> (c: ^Footer_Cell, seg: int) {
	for &cc in F.cells {
		if !ui.rect_hit(cc.o.hit, x, y) {continue}
		if cc.nseg > 0 {return &cc, ui.footer_seg_at(cc.o, x, y)}
		return &cc, -1
	}
	return nil, -1
}

// THE FOOTER'S PRESS, in the frame loop right after the overlays and the find
// card and BEFORE every content handler. A click on a cell runs it (the UI design 13:
// "Every cell is clickable"); then the strip swallows any fresh press, so none
// places the caret (doc_pos_at would clamp the row onto the last one) or starts
// anything under the bar. An in-progress drag that reaches the strip is NOT
// canceled -- only a fresh press is taken -- so a selection can still be dragged
// below the last visible line.
//
// It used to run after the content handlers, and the read-only swallow of a table
// grid, a full Preview and Split's preview half (press_route) has no bottom bound:
// it took every press on the footer first, so once a tab was in Table, Read or
// Split every footer cell was dead -- the Write segment that would have got the
// user out included. Returns the active document afterwards.
//
// (A click on the cell whose flyout is open never gets here: the menu's and the
// palette's click-away consume it, so the second click closes.)
@(require_results)
frame_footer_press :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, doc: ^Document, srows: int) -> ^Document {
	doc := doc
	// The row above the text, of a file that another program waits for (waited.odin).
	if cmd, taken := wait_row_press(app, window, text, doc); taken {
		if cmd == .None {return doc}
		return frame_command(cmd, {}, app, window, text, srows)
	}
	// What was shown over the text on request goes at a press beside it.
	if window.mouse_pressed && f32(window.mouse_y) < f32(window.height) - doc_bottom_bar_h(doc) {app.note_more = false}
	if y := f32(window.mouse_y); window.mouse_pressed && y >= f32(window.height) - doc_bottom_bar_h(doc) && y < f32(window.height) - STATUS_BAR_H {
		if next := tab_note_press(app, doc, text, f32(window.width), f32(window.height), f32(window.mouse_x), y); next != .None {
			doc = frame_command(next, {}, app, window, text, srows)
		}
		window.mouse_pressed, window.mouse_down = false, false
	}
	if window.mouse_pressed {
		F := doc_footer_layout(app, doc, text, f32(window.width), f32(window.height))
		if c, seg := footer_cell_at(&F, f32(window.mouse_x), f32(window.mouse_y)); footer_cell_acts(c, seg) {
			if next := footer_activate(app, doc, c, seg, f32(window.width), false); next != .None {
				doc = frame_command(next, {}, app, window, text, srows)
			}
		}
	}
	if f32(window.mouse_y) >= f32(window.height) - doc_bottom_bar_h(doc) {
		if window.mouse_pressed || window.mouse_middle_pressed {
			window.mouse_pressed = false
			window.mouse_middle_pressed = false
			window.mouse_down = false
		}
	}
	return doc
}

// Does a click on this cell (and segment) do anything? The pointer cursor asks.
footer_cell_acts :: proc(c: ^Footer_Cell, seg: int) -> bool {
	if c == nil {return false}
	if c.nseg > 0 {return seg >= 0}
	return c.flyout || c.cmd != .None || c.kind == .Message
}

// THE ONE ACTION for a cell, from a click and from Enter alike. Opens a flyout
// itself; returns the command to run otherwise (.None for nothing).
footer_activate :: proc(app: ^App, doc: ^Document, c: ^Footer_Cell, seg: int, winw: f32, keyboard: bool) -> Command_Id {
	if c == nil || doc == nil {return .None}
	if c.nseg > 0 {
		if seg < 0 || seg >= c.nseg {return .None}
		#partial switch c.kind {
		case .Md_View:
			modes := FOOTER_MD_MODES
			app.menu.ctx_payload = int(modes[seg])
			return .Md_View_Set
		case .Table_View:
			if (seg == 1) != doc.table {return .Toggle_Table}
		}
		return .None
	}
	if c.kind == .Message {
		tab_note_show_waiting(app, doc)
		if keyboard {focus_region_set(app, doc, .Notice)}
		return .None
	}
	if c.flyout {
		footer_open_flyout(app, c.kind, c.o.hit, winw, keyboard)
		return .None
	}
	return c.cmd
}

// Open the cell's flyout, anchored on its hit rect (kept as offsets from the
// window's right edge: the right side is laid out from there, so a resize keeps
// the flyout on its cell).
footer_open_flyout :: proc(app: ^App, k: Footer_Kind, cell: ui.Rect, winw: f32, keyboard: bool) {
	app.footer.fly = k
	rx, w := winw - (cell.x + cell.w), cell.w
	#partial switch k {
	case .Type:
		palette_open_pick(app, .File_Type)
		app.palette.fly, app.palette.fly_rx, app.palette.fly_w = true, rx, w
		palette_settle(app)
		return
	case .Enc:
		menu_open_target(app, footer_enc_items, 0, 0, {}, keyboard)
	case .Eol:
		menu_open_target(app, footer_eol_items_mixed if (app_active(app) != nil && doc_eol_shown(app_active(app)) == .Mixed) else footer_eol_items, 0, 0, {}, keyboard)
	case .Tab:
		menu_open_target(app, footer_tab_items, 0, 0, {}, keyboard)
	case:
		return
	}
	app.menu.fly, app.menu.fly_rx, app.menu.fly_w = true, rx, w
}

// The flyout's anchor, rebuilt from the offsets footer_open_flyout kept.
footer_fly_anchor :: proc(rx, w, width, height: f32) -> ui.Rect {
	return {width - rx - w, height - STATUS_BAR_H, w, STATUS_BAR_H}
}

// ---- the flyouts' rows ---------------------------------------

@(private = "file")
fl_has_file :: proc(app: ^App) -> bool {d := app_active(app);return d != nil && d.kind == .Text && d.path != ""}
@(private = "file")
fl_has_doc :: proc(app: ^App) -> bool {d := app_active(app);return d != nil && d.kind == .Text}
@(private = "file")
fl_enc_is :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	#partial switch it.cmd {
	case .Enc_UTF8:
		return d.enc == .UTF8
	case .Enc_UTF16LE:
		return d.enc == .UTF16LE
	case .Enc_CP1252:
		return d.enc == .CP1252
	}
	return false
}
@(private = "file")
fl_eol_is :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	e := doc_eol_shown(d)
	return (it.cmd == .Eol_CRLF && e == .CRLF) || (it.cmd == .Eol_LF && e == .LF)
}
@(private = "file")
fl_tab_is :: proc(app: ^App, it: Menu_Item) -> bool {return app.settings.tab_width == it.payload}

footer_enc_items := []Menu_Item {
	{heading = true, text = "Reopen with"},
	{cmd = .Reopen_UTF8, text = "UTF-8", enabled = fl_has_file},
	{cmd = .Reopen_UTF16LE, text = "UTF-16 LE", enabled = fl_has_file},
	{cmd = .Reopen_CP1252, text = "Windows-1252", enabled = fl_has_file},
	{heading = true, text = "Save with"},
	{cmd = .Enc_UTF8, text = "UTF-8", checked = fl_enc_is, enabled = fl_has_doc},
	{cmd = .Enc_UTF16LE, text = "UTF-16 LE", checked = fl_enc_is, enabled = fl_has_doc},
	{cmd = .Enc_CP1252, text = "Windows-1252", checked = fl_enc_is, enabled = fl_has_doc},
	{},
	{text = "Reopen reads the file again from disk.", note = true},
}

footer_eol_items := []Menu_Item {
	{cmd = .Eol_CRLF, text = "Windows (CRLF)", checked = fl_eol_is, enabled = fl_has_doc},
	{cmd = .Eol_LF, text = "Unix (LF)", checked = fl_eol_is, enabled = fl_has_doc},
}

footer_eol_items_mixed := []Menu_Item {
	{cmd = .Eol_CRLF, text = "Windows (CRLF)", checked = fl_eol_is, enabled = fl_has_doc},
	{cmd = .Eol_LF, text = "Unix (LF)", checked = fl_eol_is, enabled = fl_has_doc},
	{},
	{text = "This file has both.", note = true},
	{text = "Pick one to use for all lines.", note = true},
}

footer_tab_items := []Menu_Item {
	{cmd = .Tab_Width_Set, text = "2", payload = 2, checked = fl_tab_is},
	{cmd = .Tab_Width_Set, text = "4", payload = 4, checked = fl_tab_is},
	{cmd = .Tab_Width_Set, text = "8", payload = 8, checked = fl_tab_is},
	{},
	{cmd = .Settings_Open, text = "Other… (Settings)"},
	{},
	{text = "For all files.", note = true},
}

// ---- the keyboard (F6) -------------------------------------------------------

// One stop per plain cell and per switch segment, left to right on screen.
Footer_Stop :: struct {
	k:   Footer_Kind,
	seg: int,
	x:   f32,
}

footer_stops :: proc(F: ^Footer) -> []Footer_Stop {
	out := make([dynamic]Footer_Stop, context.temp_allocator)
	for c in F.cells {
		if c.nseg > 0 {
			for s in 0 ..< c.o.nseg {append(&out, Footer_Stop{c.kind, s, c.o.segs[s].x})}
		} else {
			append(&out, Footer_Stop{c.kind, -1, c.o.box.x})
		}
	}
	// Insertion sort by x: at most a dozen stops.
	for i in 1 ..< len(out) {
		for j := i; j > 0 && out[j].x < out[j - 1].x; j -= 1 {out[j], out[j - 1] = out[j - 1], out[j]}
	}
	return out[:]
}

// The current stop's index, or the position cell's when the focused one is gone.
footer_stop_index :: proc(app: ^App, stops: []Footer_Stop) -> int {
	for s, i in stops {if s.k == app.footer.focus_k && s.seg == app.footer.focus_seg {return i}}
	for s, i in stops {if s.k == .Position {return i}}
	return len(stops) - 1
}

footer_focus_enter :: proc(app: ^App) {
	app.footer.focus = true
	app.footer.focus_k, app.footer.focus_seg = .Position, -1
}

footer_focus_leave :: proc(app: ^App) {
	app.footer.focus = false
}

footer_focus_step :: proc(app: ^App, F: ^Footer, dir: int) {
	stops := footer_stops(F)
	if len(stops) == 0 {return}
	i := clamp(footer_stop_index(app, stops) + dir, 0, len(stops) - 1)
	app.footer.focus_k, app.footer.focus_seg = stops[i].k, stops[i].seg
}

// The focused stop's cell and segment.
footer_focused :: proc(app: ^App, F: ^Footer) -> (^Footer_Cell, int) {
	stops := footer_stops(F)
	if len(stops) == 0 {return nil, -1}
	s := stops[clamp(footer_stop_index(app, stops), 0, len(stops) - 1)]
	return footer_cell_of(F, s.k), s.seg
}

// ---- the draw -----------------------------------------------------------------

// (The keyboard ring on a cell is focus_ring_pass's: focus.odin.)
footer_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, doc: ^Document, w, h: f32) {
	F := doc_footer_layout(app, doc, text, w, h)
	// No fill and no border: the footer is the window's own Bg_Base.
	hc, hseg := footer_cell_at(&F, app.footer.px, app.footer.py)
	R6 := sx(6)
	for &c in F.cells {
		o := c.o
		if c.nseg > 0 {
			// The segmented track: Bg_Sunk, radius 8; the current segment raised.
			R8 := sx(8)
			rd.rect(dl, {pos = {o.box.x, o.box.y}, size = {o.box.w, o.box.h}, color = g_theme[.Bg_Sunk], radius = {R8, R8, R8, R8}})
			for s in 0 ..< o.nseg {
				r := o.segs[s]
				on := s == c.seg_on
				if on {
					rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Bg_Raised], radius = {R6, R6, R6, R6}})
				} else if hc == &c && hseg == s {
					rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Bg_Hover], radius = {R6, R6, R6, R6}})
				}
				if on {segment_on_mark(dl, r, R6)}
				lw := chrome_text_w(text, c.segs[s], UI_SMALL_PX)
				chrome_text(dl, c.segs[s], f32(int(r.x + (r.w - lw) * 0.5 + 0.5)), F.base_y, UI_SMALL_PX, on_hover(!on && hc == &c && hseg == s, g_theme[.Text_Primary] if on else g_theme[.Text_Muted]))
			}
			continue
		}
		open := footer_flyout_open(app) && app.footer.fly == c.kind
		lit := open || (hc == &c && footer_cell_acts(&c, -1))
		if open {
			rd.rect(dl, {pos = {o.box.x, o.box.y}, size = {o.box.w, o.box.h}, color = g_theme[.Bg_Press], radius = {R6, R6, R6, R6}})
		} else if lit {
			rd.rect(dl, {pos = {o.box.x, o.box.y}, size = {o.box.w, o.box.h}, color = g_theme[.Bg_Hover], radius = {R6, R6, R6, R6}})
		}
		col := g_theme[c.role]
		if (c.role == .Text_Muted || c.role == .Warning) && (hc == &c || open) {col = g_theme[.Text_Primary]}
		chrome_text(dl, c.label, footer_label_x(text, &c), F.base_y, UI_SMALL_PX, on_hover(lit, col))
	}
	// Between the sides: what the program is busy with. Not a cell, it does nothing.
	// Ellipsized to the free room rather than drawn under a cell.
	if F.msg != "" && F.free.w > sx(24) {
		chrome_text(dl, chrome_text_fit(text, F.msg, F.free.x + F.free.w - F.msg_x - sx(8), UI_SMALL_PX), F.msg_x, F.base_y, UI_SMALL_PX, g_theme[.Text_Muted])
	}
	tab_note_draw(dl, text, app, doc, w, h)
	// (The centered .Info note that lived here is the notice card's since Hearth
	// batch 7: notice.odin.)
}
