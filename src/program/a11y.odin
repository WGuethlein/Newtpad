// Layer: program -- what a screen reader is told (platform/uia.odin has the COM part).
//
// Design: the design notes. Built: the window, the
// text of the tab in front, its caret and selection, every control but those of the table and
// the Read view, where the keyboard is, and what is spoken by itself.
//
// WHAT THERE IS comes from controls.odin, the list that the test driver clicks by. WHERE THE
// KEYBOARD IS comes from the owners of the keys, in the order in which frame_event asks them
// (a11y_focus_name). A client can press a control, and gets one click on its place.
//
// Everything here runs on the main thread between frames, asks for the tab again by its
// number, and reads only the tab in front. Selecting, scrolling and moving the focus are
// kept for the next frame, where they come after the keys that were typed before them.
package main

import "base:intrinsics"
import "base:runtime"
import fmt "src:say"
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
	press:      u64, // the control that gets a click
	// What is on the screen since the last frame, made when somebody asks.
	arena:      runtime.Arena,
	fresh:      bool,
	list:       []Control,
	nodes:      []plat.Uia_Node,
	// What the last events said.
	told:       bool,
	last:       A11y_Seen,
	last_path:  string,
	last_name:  string, // of the control with the keyboard, and its value
	last_value: string,
	last_count: string,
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
	key:           plat.Uia_Key, // where the keyboard is
	is:            plat.Uia_Flags,
	active:        bool,
	shape:         u64, // which parts there are
	// The text that is typed in: the tab's, or a field's.
	text:          plat.Uia_Key,
	revision:      u64,
	epoch:         u64,
	length:        int,
	lo, hi, caret: int,
	// What was spoken.
	notice:        u64,
	question:      int,
	doc:           u64,
	notes:         bit_set[Tab_Note_Kind],
	saved:         bool,
	carets:        int,
}

// Called once, when the window is ready. A client's first question finds this.
a11y_start :: proc(rc: ^Render_Ctx) {
	g_a11y.rc = rc
	when NEWTPAD_TESTS { // a disk so slow that the time of a call is over after the first read
		if ms, ok := strconv.parse_int(plat.env_text("NEWTPAD_TEST_READER_MS")); ok {plat.uia_budget = time.Duration(ms) * time.Millisecond}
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
		press = a11y_press,
	})
}

// The tab in front, and only that one: a client sees what a person sees. Not in the middle
// of an edit (a Windows dialog in a command brings calls too).
@(private = "file")
a11y_doc :: proc(id: u64) -> ^Document {
	if id & CONTROL_ID != 0 {return a11y_field(id)}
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

// A field as a small document of its own, with its text, caret and selection: what reads a
// text for a client reads this one the same way. It lives as long as the call.
@(private = "file")
@(optimization_mode = "favor_size")
a11y_field :: proc(id: u64) -> ^Document {
	a11y_look()
	c := control_by_id(id)
	if c == nil || .Field not_in c.is {return nil}
	buf, st := control_field(g_a11y.rc.app, c)
	if buf == nil {return nil}
	context.allocator = context.temp_allocator
	d := new(Document)
	if d == nil {return nil}
	made: bool
	d.pt, made = base.pt_init(buf[:])
	if !made {return nil}
	d.gen, d.view_cols = id, 1 << 20 // one row
	d.cursor, d.anchor = clamp(st.caret, 0, len(buf)), clamp(st.anchor, 0, len(buf))
	return d
}

@(private = "file")
control_field :: proc(app: ^App, c: ^Control) -> (buf: ^[dynamic]u8, st: ^Field_State) {
	switch c.name {
	case "palette.query":
		return &app.palette.query, &app.palette.fstate
	case "find.field", "find.replace_field":
		if d := app_active(app); d != nil {return find_row_field(d, 0 if c.name == "find.field" else 1)}
	case:
		if c.role == .Edit && c.parent == "settings.sheet" {return &app.sheet.search, &app.sheet.search_st}
	}
	return
}

@(private = "file")
a11y_modal :: proc(app: ^App) -> bool {return question_active(app) || sheet_is_open(app) || app.palette.active}

// WHERE THE KEYBOARD IS: the name of the control in controls.odin's list, "" for the text of
// the tab. In the order in which a key looks for its place (frame_event, key_route). `or`: the
// part around it, for when the control itself is not on the screen.
//
// In a menu and in the palette the keys go on to a row, so the row has the keyboard and not
// the panel, and not the palette's field, whose letters a reader says by itself.
@(optimization_mode = "favor_size")
a11y_focus_name :: proc(rc: ^Render_Ctx) -> (name, or: string) {
	app, t := rc.app, rc.text
	W, H := f32(rc.window.width), f32(rc.window.height)
	doc := app_active(app)
	if doc == nil {return}
	menu := app.menu.open >= 0 || app.menu.ctx || app.menu.root
	switch {
	case question_active(app):
		return fmt.tprintf("question.button[%d]", app.question.focus), "question.card"
	case sheet_is_open(app) && !menu:
		return sheet_focus_name(app), "settings.sheet"
	case app.history.open:
		return fmt.tprintf("history.row[%d]", app.history.sel), "history"
	case menu:
		lv := clamp(app.menu.depth, 0, MENU_LEVELS - 1)
		root := "ctxmenu" if app.menu.ctx else "menu"
		pre := root if lv == 0 else fmt.tprintf("%s.sub[%d]", root, lv)
		or = pre if app.menu.ctx || lv > 0 else "menu.dropdown"
		it := menu_level_item(app, lv)^
		if it < 0 && lv > 0 {return fmt.tprintf("%s.item[%d]", root if lv == 1 else fmt.tprintf("%s.sub[%d]", root, lv - 1), app.menu.subs[lv - 1].parent), or}
		if it < 0 && lv == 0 && menu_is_filter_dropdown(app) {
			for x, i in app.menu.ctx_items {if x.cmd == .None && x.text != "" && !x.note && !x.heading {it = i;break}}
		}
		return fmt.tprintf("%s.item[%d]", pre, it), or
	case menu_is_active(app): // after a tap of Alt
		return "menubar", "titlebar.menu"
	case app.palette.active:
		return fmt.tprintf("palette.row[%d]", app.palette.selected), "palette.query"
	case app.footer.focus:
		F := doc_footer_layout(app, doc, t, W, H)
		c, seg := footer_focused(app, &F)
		for x, k in footer_cells_by_x(&F) {
			if x != c {continue}
			if seg >= 0 {return fmt.tprintf("status.cell[%d].seg[%d]", k, seg), "status"}
			return fmt.tprintf("status.cell[%d]", k), "status"
		}
		return "status", "status"
	case focus_chrome(app, doc):
		s, on := focus_stop_now(app, doc, t, rc.window, W)
		if !on {return "", ""}
		switch s.kind {
		case .Menu:
			return fmt.tprintf("menubar.%s", strings.to_lower(menus[s.index].title, context.temp_allocator)), "menubar"
		case .Menu_Button:
			return "titlebar.menu", ""
		case .Tab:
			for v, i in title_bar(app, rc.window, t, W).views {if v.slot == s.index {return fmt.tprintf("tab[%d]", i), "tabs"}}
			return "tabs", "tabs"
		case .Overflow:
			return "tabs.overflow", "tabs"
		case .Plus:
			return "tabs.plus", "tabs"
		case .Search:
			return "titlebar.search", ""
		case .Find:
			return find_hit_name(find_focus_hit(find_card(doc, t, W, find_env(app, doc)), s.index)), "band" if doc.filter else "find.card"
		case .Notice_Action:
			return fmt.tprintf("notice.action[%d]", s.index), "notice.card"
		case .Notice_Close:
			return "notice.close", "notice.card"
		case .Tab_Note:
			V := tab_note_view(app, doc, t, W, H)
			for N, r in V.notes[:V.n] {if N.kind == s.button.row {return fmt.tprintf("tabnote[%d].action[%d]", r, s.button.act), fmt.tprintf("tabnote[%d]", r)}}
		case .Wait_Close:
			return "wait.button", "wait"
		case .Sheet, .Question:
		}
	case doc.find.all.on && find_list_has_keys(doc):
		segs, _ := all_segs(app, doc)
		i, _ := all_at_row(app, doc, segs)
		return fmt.tprintf("alltabs.row[%d]", i), "alltabs"
	case find_field_has_keys(doc):
		return "find.replace_field" if doc.find.field == 1 && find_replace_row(doc) else "find.field", "band" if doc.filter else "find.card"
	}
	return "", ""
}

@(private = "file")
@(optimization_mode = "favor_size")
control_by_id :: proc(id: u64) -> ^Control {
	for &c in g_a11y.list {if c.role != .None && control_id(&c) == id {return &c}}
	return nil
}

// The name in the list of the part that was told to have the keyboard, for tests.
a11y_name_of :: proc(key: plat.Uia_Key) -> string {
	if key.kind == .Text {return ""}
	a11y_look()
	c := control_by_id(key.id) if key.kind == .Control else nil
	return c.name if c != nil else NOWHERE
}

// What is on the screen. Made once after a frame, however many questions there are.
@(private = "file")
@(optimization_mode = "favor_size")
a11y_look :: proc() {
	a := &g_a11y
	if a.fresh {return}
	rc := a.rc
	app := rc.app
	if a.arena.curr_block == nil && runtime.arena_init(&a.arena, 64 * 1024, runtime.heap_allocator()) != nil {return}
	a.list, a.nodes = nil, nil
	runtime.arena_free_all(&a.arena)
	context.temp_allocator = runtime.arena_allocator(&a.arena)
	a.fresh = true
	d := app_active(app)
	if d == nil {return}
	W, H := f32(rc.window.width), f32(rc.window.height)
	a.list = controls_shown(rc, 0, 0, reader = true)[:]
	// Copies: some of these are the program's own strings, and a client can ask while a
	// command that frees one waits in a Windows dialog.
	for &c in a.list {
		for t in ([6]^string{&c.name, &c.words, &c.help, &c.value, &c.chord, &c.parent}) {t^ = strings.clone(t^, context.temp_allocator)}
		c.label = "" // the driver's
		when NEWTPAD_TESTS {assert(c.role == .None || c.on.told, c.name)}
	}
	name, or := a11y_focus_name(rc)
	has, has_or := name == "", false
	for c in a.list {
		if c.role == .None {continue}
		has ||= c.name == name
		has_or ||= c.name == or
	}
	if !has {name = or if has_or else NOWHERE}

	out := make([dynamic]plat.Uia_Node, 0, len(a.list) + 1, context.temp_allocator)
	// In reading order: the title row, the text, and what lies round and over it.
	for title in ([2]bool{true, false}) {
		for &c in a.list {
			if c.role == .None || title != (strings.has_prefix(c.name, "tab[") || strings.has_prefix(c.name, "tabs") || strings.has_prefix(c.name, "menubar") || strings.has_prefix(c.name, "titlebar")) {continue}
			n := plat.Uia_Node {
				key     = {.Control, control_id(&c)},
				parent  = {kind = .Window},
				role    = c.role,
				is      = c.is,
				name    = c.words,
				auto_id = c.name,
				help    = c.help,
				value   = c.value,
				chord   = c.chord,
				pos     = c.pos,
				of      = c.of,
				rect    = {c.x, c.y, c.w, c.h},
				focused = rc.window.active && c.name == name,
				enabled = !c.dim && (c.enabled || c.role == .Text || c.role == .Edit),
			}
			if c.parent != "" {
				for &p in a.list {if p.role != .None && p.name == c.parent {n.parent = {.Control, control_id(&p)};break}}
			}
			append(&out, n)
		}
		if !title || d.find.all.on {continue} // the list of all tabs lies over the text
		top, bot := doc_content_box(d, H)
		append(&out, plat.Uia_Node {
			key     = {.Text, d.gen},
			parent  = {kind = .Window},
			name    = strings.clone(doc_display_name(d), context.temp_allocator),
			rect    = {0, top, doc_editor_right(d, W, app.settings.split_frac), max(bot - top, 0)},
			focused = rc.window.active && name == "",
			enabled = !a11y_modal(app),
		})
	}
	a.nodes = out[:]
}
@(private = "file") NOWHERE :: "?"

@(private = "file")
a11y_nodes :: proc(user: rawptr) -> []plat.Uia_Node {
	a11y_look()
	return g_a11y.nodes
}

@(private = "file")
@(optimization_mode = "favor_size")
a11y_focus :: proc(user: rawptr, key: plat.Uia_Key) -> bool {
	if key.kind == .Control {
		// A field gets the keyboard by a click in it. The others have it when keys bring it there.
		a11y_look()
		c := control_by_id(key.id)
		return c != nil && .Field in c.is && a11y_press(user, key.id) == .Taken
	}
	if key.kind != .Text || a11y_doc(key.id) == nil || a11y_modal(g_a11y.rc.app) {return false}
	g_a11y.focus = key.id
	return true
}

// Does a click on the control do what it says? With a menu open a click beside it only closes
// the menu, but for the menus' titles and for what opened the menu.
@(private = "file")
@(optimization_mode = "favor_size")
control_answers :: proc(app: ^App, c: ^Control) -> bool {
	if c.passive || c.dim || !c.enabled {return false}
	return !menu_dropdown_active(app) || c.on.thing == .Menu_Row || .Opened in c.is || strings.has_prefix(c.name, "menubar.") || c.name == "titlebar.menu"
}

// A client presses. What the control acts on is compared here with what is on the screen, and
// again in the frame that does it (a11y_apply): only the very same control gets the click.
@(private = "file")
@(optimization_mode = "favor_size")
a11y_press :: proc(user: rawptr, id: u64) -> plat.Uia_Press {
	app := g_a11y.rc.app
	a11y_look()
	c := control_by_id(id)
	if c == nil {return .Gone}
	if !control_answers(app, c) {return .Refused}
	// One press for one frame: the next one is asked for on what the first one left.
	if g_a11y.press != 0 {return .Refused}
	// The guard of a question: a click in its first moment does nothing either.
	if question_active(app) && app_since(app.question.opened_at) < QUESTION_GUARD {return .Refused}
	if _, _, ok := control_point(c); !ok {return .Refused}
	g_a11y.press = id
	return .Taken
}

@(private = "file")
control_within :: proc(c: ^Control, name: string) -> bool {
	parent := c.parent
	for _ in 0 ..< 4 {
		if parent == "" {return false}
		if parent == name {return true}
		up := ""
		for &p in g_a11y.list {if p.name == parent {up = p.parent;break}}
		parent = up
	}
	return false
}

// Where a click reaches the control: a point of it that no other one lies over. The list is
// in the order in which a click finds them.
@(private = "file")
@(optimization_mode = "favor_size")
control_point :: proc(c: ^Control) -> (x, y: i32, ok: bool) {
	for part in ([3]f32{0.5, 0.25, 0.75}) {
		px, py := c.x + c.w * part, c.y + c.h * 0.5
		for &o in g_a11y.list {
			if o.passive || px < o.x || px >= o.x + o.w || py < o.y || py >= o.y + o.h {continue}
			if o.name == c.name {return i32(px), i32(py), true}
			if !control_within(c, o.name) {break} // else the card that the control is on
		}
	}
	return
}

@(private = "file")
@(optimization_mode = "favor_size")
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
	t.read_only = doc_read_only_view(d) || !tab_has_text(d) // a field: neither
	t.font = rc.app.settings.font_family
	t.font_pt = f64(BASE_PX) * 72 / 96
	return t, true
}

// The selection and the caret of the view. A rectangle has no such range: its caret.
@(private = "file")
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
char_start :: proc(d: ^Document, pos: int) -> int {return base.whole_floor(&d.pt, pos)}

@(private = "file")
char_end :: proc(d: ^Document, pos: int) -> int {return base.whole_next(&d.pt, pos)}

@(private = "file")
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
a11y_rects :: proc(user: rawptr, id: u64, lo, hi: int) -> (out: [][4]f32, ok: bool) {
	rc := g_a11y.rc
	d := a11y_doc(id)
	if d == nil {return}
	if !a11y_text_drawn(d) || lo == hi || id & CONTROL_ID != 0 {return nil, true}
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
@(optimization_mode = "favor_size")
a11y_at :: proc(user: rawptr, id: u64, x, y: i32) -> (int, bool) {
	rc := g_a11y.rc
	d := a11y_doc(id)
	if d == nil {return 0, false}
	if !a11y_text_drawn(d) || id & CONTROL_ID != 0 {
		p, _ := doc_view_point(d)
		return p, true
	}
	return char_start(d, doc_pos_at(d, rc.text, x, y, rc.px, rc.char_w, max(drawn_rows(d), 1))), true
}

@(private = "file")
@(optimization_mode = "favor_size")
a11y_shown :: proc(user: rawptr, id: u64) -> (out: [][2]int, ok: bool) {
	d := a11y_doc(id)
	if d == nil {return}
	if id & CONTROL_ID != 0 {
		rs := make([][2]int, 1, context.temp_allocator)
		if len(rs) == 1 {rs[0] = {0, d.pt.length}}
		return rs, true
	}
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
@(optimization_mode = "favor_size")
a11y_may_move :: proc(d: ^Document) -> bool {
	return d != nil && d.gen & CONTROL_ID == 0 && !a11y_modal(g_a11y.rc.app) && a11y_text_drawn(d) && !doc_filtering(d)
}

@(private = "file")
@(optimization_mode = "favor_size")
a11y_select :: proc(user: rawptr, id: u64, lo, hi: int) -> bool {
	if !a11y_may_move(a11y_doc(id)) {return false}
	g_a11y.sel = {id, lo, hi}
	return true
}

@(private = "file")
@(optimization_mode = "favor_size")
a11y_reveal :: proc(user: rawptr, id: u64, pos: int, top: bool) -> bool {
	if !a11y_may_move(a11y_doc(id)) {return false}
	g_a11y.show, g_a11y.show_top = {id, pos, pos}, top
	return true
}

// A key or a change that came between a press and its frame took the control away.
A11Y_TOO_LATE :: "Nothing was pressed: the window changed."

// In the frame, after the keys: what was typed before the client asked is in the text by now.
// The places are fixed again for that reason.
a11y_apply :: proc(app: ^App, window: ^plat.Window, t: ^plat.Text, rows, drawn: int) {
	a := &g_a11y
	if plat.window_input_pending(window) {return}
	if a.press != 0 && !window.mouse_pressed && !window.mouse_down {
		// The keys before it can have changed the screen: it is looked for again.
		id := a.press
		a.press, a.fresh = 0, false
		a11y_look()
		done := false
		if c := control_by_id(id); c != nil && control_answers(app, c) {
			if x, y, ok := control_point(c); ok {
				app.menu.keyed = true // the real pointer is somewhere else, and must not open another menu
				plat.window_click(window, x, y)
				done = true
			}
		}
		// The client has its answer already, so the person is told.
		if !done {plat.uia_say(A11Y_TOO_LATE, true)}
		a.fresh = false
	}
	if a.sel.id == 0 && a.show.id == 0 && a.focus == 0 {return}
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

// The parts that there are, as one number: another number, other parts.
@(private = "file")
a11y_shape :: proc(rc: ^Render_Ctx, d: ^Document) -> u64 {
	app := rc.app
	h := u64(0xcbf29ce484222325)
	mix :: proc(h: ^u64, v: $T) {h^ = (h^ ~ u64(v)) * 0x9E3779B97F4A7C15;h^ ~= h^ >> 29}
	mix(&h, app.question.answered * 2 + int(question_active(app)))
	mix(&h, int(app.sheet.open) | int(app.sheet.font) << 1 | int(app.sheet.section) << 2 | int(app.history.open) << 8)
	mix(&h, int(app.sheet.scroll))
	mix(&h, app.menu.open + 2 | int(app.menu.ctx) << 8 | int(app.menu.root) << 9 | app.menu.depth << 10 | int(app.menu.mode) << 14 | app.menu.top << 16)
	mix(&h, int(app.palette.active) | int(app.palette.mode) << 1 | len(app.palette.results) << 8 | app.palette.top << 32)
	mix(&h, app.notice_serial if notice_shows(app) else 0)
	mix(&h, int(d.find.active) | int(d.filter) << 1 | int(find_replace_row(d)) << 2 | int(d.find.case_sens) << 3 | int(d.find.whole_word) << 4 | int(d.find.regex) << 5 | len(d.find.hide.texts) << 8)
	mix(&h, d.waited)
	mix(&h, int(d.note_h) | int(rc.window.width) << 16 | int(rc.window.height) << 32)
	for x, i in app.docs {if x != nil {mix(&h, x.gen * 2 + u64(i == app.active))}}
	return h
}

@(private = "file")
@(optimization_mode = "favor_size")
keep :: proc(to: ^string, s: string) -> (changed: bool) {
	if to^ == s {return false}
	delete(to^)
	to^ = strings.clone(s)
	return true
}

// The end of a frame, after it is shown: what a client is told. The one place, because an
// event brings the client's next question at once.
a11y_frame :: proc(rc: ^Render_Ctx) {
	a := &g_a11y
	a.fresh = false
	if a.rc != rc || !plat.uia_listening() {
		a.told = false
		return
	}
	app := rc.app
	d := app_active(app)
	if d == nil {return}
	was := a.last
	first := !a.told
	now := A11y_Seen{active = rc.window.active, shape = a11y_shape(rc, d), doc = d.gen, question = -1}

	// Where the keyboard is, and how that part is now.
	doc_key := plat.Uia_Key{.Text, d.gen}
	name, _ := a11y_focus_name(rc)
	now.key = doc_key
	at: plat.Uia_Node
	if name != "" {
		a11y_look()
		now.key = {kind = .Window}
		active := rc.window.active
		for n in a.nodes {if n.focused {at, now.key = n, n.key}}
		if !active {now.key = was.key}
	}
	now.is = at.is
	if !first && now.shape != was.shape {plat.uia_tell_tree()}
	named, valued := keep(&a.last_name, at.name), keep(&a.last_value, at.value)
	if now.active && (first || now.key != was.key || !was.active) {
		plat.uia_tell_focus(now.key)
	} else if now.active && now.key.kind == .Control {
		st := plat.Uia_State{name = at.name, value = at.value, on = .On in at.is, opened = .Opened in at.is}
		if named {st.set += {.Name}}
		if valued {st.set += {.Value}}
		moved := now.is ~ was.is
		if .On in moved {st.set += {.On}}
		if .Opened in moved {st.set += {.Opened}}
		if .Chosen in moved && .Chosen in now.is {st.set += {.Chosen}}
		plat.uia_tell_state(st)
	}

	// The text that is typed in.
	now.text = doc_key
	renamed := keep(&a.last_path, d.path)
	if .Field in at.is {
		now.text = now.key
		if f := a11y_field(now.key.id); f != nil {
			now.length, now.revision = f.pt.length, was.revision + u64(valued)
			now.lo, now.hi, now.caret = a11y_selection(f)
		}
	} else {
		now.revision, now.epoch, now.length = d.revision, d.offset_epoch, d.pt.length
		now.lo, now.hi, now.caret = a11y_selection(d)
	}
	if !first && now.text == was.text {
		plat.uia_tell_text(now.text, now.revision != was.revision || now.epoch != was.epoch || now.length != was.length, now.lo != was.lo || now.hi != was.hi || now.caret != was.caret)
		// A saved text has a name now. Not the first words of an untitled one: they change
		// with each letter, and a reader would speak them each time.
		if renamed && d.path != "" && now.text == doc_key {plat.uia_tell_name(doc_key, doc_display_name(d))}
	}
	a11y_speak(rc, d, &now, was, first)
	a.last, a.told = now, true
}

// What is said without a question: a question's sentence, the messages, "Saved", and the
// number of matches or of carets once it stands still.
@(private = "file")
a11y_speak :: proc(rc: ^Render_Ctx, d: ^Document, now: ^A11y_Seen, was: A11y_Seen, first: bool) {
	app := rc.app
	if question_active(app) {
		// Its title is the name of the dialog that the keyboard is in.
		now.question = app.question.answered
		if now.question != was.question || first {plat.uia_say(question_view(app, question_head(app)).body, true)}
	}
	now.notice = app.notice_serial if notice_shows(app) else was.notice
	now.saved = app_saved_active(app)
	now.carets = carets_count(d)
	V := tab_note_view(app, d, rc.text, f32(rc.window.width), f32(rc.window.height))
	for N in V.notes[:V.n] {now.notes += {N.kind}}
	count := ""
	if d.find.active {
		count = filter_banner_text(d) if d.filter else find_env(app, d).count
		// The match itself: the keyboard is in the field, so nothing else would read it.
		if !d.filter && d.find.current >= 0 && count != "" {
			ls, _ := base.pt_line_start_cap(&d.pt, d.cursor, 256)
			buf: [512]u8
			n := base.pt_read(&d.pt, ls, buf[:min(len(buf), base.pt_line_end_cap(&d.pt, d.cursor, 256) - ls)])
			count = fmt.tprintf("%s. %s", count, strings.trim_space(string(buf[:base.char_floor(buf[:n], n)])))
		}
	}
	counted := keep(&g_a11y.last_count, count)
	if first {return}
	if now.notice != was.notice {plat.uia_say(app.notice, app.notice_kind == .Error)}
	if now.saved && !was.saved {plat.uia_say("Saved", false)}
	for N in V.notes[:V.n] {if N.kind not_in was.notes || now.doc != was.doc {plat.uia_say(N.text, true)}}
	if counted {plat.uia_say_later(count)}
	// The selection that a client reads is the main caret's; that there are others it hears.
	if now.carets != was.carets && now.doc == was.doc {plat.uia_say_later(count_noun(now.carets, "caret", "carets"))}
}
