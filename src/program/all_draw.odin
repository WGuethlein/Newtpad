// Layer: program -- the list of all tabs on the screen: where its rows are, what a press on them
// does, and how they are painted (all_list.odin has what is in it).
//
// ONE PRODUCER, all_layout: the draw, the press, the pointer, the driver and a screen reader
// read its rects. The scroll position is not decided here (all_list_frame).
//
// All rows are of one height. A heading that is scrolled away stays as the first row, over the
// row that is there, so the tab of the lines below it is always named.
//
// A LINE IS SHOWN WHERE ITS MATCH IS. One that would lie right of the window begins with "…"
// and a little of the text before it (all_text): there is no sideways scroll in this list.
package main

import fmt "src:say"
import "core:strings"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

All_Slot :: struct {
	i:           int, // the row of the list
	seg:         int, // whose tab it is of (All_Layout.segs)
	head:        bool,
	pinned:      bool, // the heading of the rows below it, which is itself scrolled away
	r:           Filter_Row,
	box:         ui.Rect,
	check:       ui.Rect, // the box to leave it out, while a replace is shown
	mark:        All_Mark,
	at:          bool, // the row with the keyboard
}

All_Layout :: struct {
	area:        ui.Rect, // the list's own part of the window
	rh:          f32,
	segs:        []All_Seg,
	total:       int,
	rows:        []All_Slot,
	bar:         ui.Scrollbar,
	check_x:     f32,
	num_r:       f32, // the right end of the line numbers
	text_x:      f32,
	right:       f32, // where the text ends
}

@(private = "file")
all_row_h :: proc(px: f32) -> f32 {return max(line_height(px), sx(24))}

@(private = "file")
all_area :: proc(doc: ^Document, W, H: f32) -> ui.Rect {
	top := CHROME_TOP + doc_top_inset(doc)
	return {0, top, W, max(0, H - doc_bottom_bar_h(doc) - top)}
}

@(private = "file")
all_pad :: proc() -> f32 {return sx(6)}

// How many rows fit whole.
all_fit :: proc(doc: ^Document, H: f32) -> int {
	rc := active_render_ctx
	return max(1, int((all_area(doc, 0, H).h - all_pad()) / all_row_h(rc.px if rc != nil && rc.px > 0 else 16)))
}

all_layout :: proc(app: ^App, doc: ^Document, W, H, px, char_w: f32) -> (L: All_Layout) {
	L.area = all_area(doc, W, H)
	L.rh = all_row_h(px)
	L.segs, L.total = all_segs(app, doc)
	fit := all_fit(doc, H)
	rep := all_replacing(doc)
	lane := ui.Rect{W - SCROLLBAR_W, L.area.y, SCROLLBAR_W, L.area.h}
	if L.total > fit {
		L.bar = ui.scrollbar_layout({lane = lane, edge = W, size = f32(fit) / f32(L.total), frac = f32(f64(app.all.top_i) / f64(L.total - fit))}, scrollbar_metrics())
	}
	left := sx(8)
	L.right = lane.x - sx(2)
	L.check_x = left + sx(8)
	num_l := left + sx(12)
	if rep {num_l = L.check_x + sx(16) + sx(8)}

	top := clamp(app.all.top_i, 0, max(0, L.total - 1))
	n := min(int((L.area.h - all_pad()) / L.rh) + 1, L.total - top)
	rows := make([dynamic]All_Slot, 0, max(n, 0), context.temp_allocator)
	digits := app.all.digits
	at := -1
	if app.all.at.gen != 0 {at, _ = all_place_row(app, doc, L.segs, app.all.at)}
	for k in 0 ..< n {
		s := All_Slot{i = top + k, box = {left, L.area.y + all_pad() + f32(k) * L.rh, L.right - left, L.rh}}
		ok: bool
		s.seg, s.r, s.head, ok = all_row(doc, L.segs, s.i)
		if !ok {continue}
		if k == 0 && !s.head {s.i, s.r, s.head, s.pinned = L.segs[s.seg].first, {}, true, true}
		s.at = s.i == at
		if rep {
			s.mark = all_mark(app, doc, L.segs[s.seg], s.r, s.head)
			if s.mark != .None {s.check = {L.check_x, s.box.y + f32(int((L.rh - sx(16)) * 0.5)), sx(16), sx(16)}}
		}
		if !s.head && s.r.kind != .Gap {digits = max(digits, len(fmt.tprintf("%d", s.r.line_no)))}
		append(&rows, s)
	}
	app.all.digits = max(digits, 3)
	L.rows = rows[:]
	L.num_r = num_l + f32(app.all.digits) * char_w
	L.text_x = f32(int(L.num_r + sx(14)))
	return
}

All_Hit :: enum u8 {
	None,
	List, // the list, and no row
	Row,
	Check,
	Bar,
}

all_hit :: proc(L: ^All_Layout, x, y: f32) -> (h: All_Hit, row: int) {
	if !ui.rect_hit(L.area, x, y) {return .None, -1}
	if L.bar.shown && ui.scrollbar_hit(L.bar, x, y) != .None {return .Bar, -1}
	for s, k in L.rows {
		if !ui.rect_hit(s.box, x, y) {continue}
		c := s.check
		// The whole height of the row and a little beside the box: it is small to aim at.
		if c.w > 0 && x < c.x + c.w + sx(6) {return .Check, k}
		return .Row, k
	}
	return .List, -1
}

// --- the mouse ---------------------------------------------------------------------------------

// The frame's press, the drag of the scroll bar, and the end of a click. After the parts that lie
// over the list (the menus, a message, the bar) and before all that reads the text under it:
// for them there is no button and no press (all_list_frame gives the held button back).
all_list_press :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, doc: ^Document, px, char_w: f32) -> ^Document {
	if doc == nil || !doc.find.all.on {return doc}
	if !(window.mouse_pressed || window.mouse_down || window.mouse_middle_pressed) {
		app.all.drag = false
		return doc
	}
	W, H := f32(window.width), f32(window.height)
	x, y := f32(window.mouse_x), f32(window.mouse_y)
	L := all_layout(app, doc, W, H, px, char_w)
	h, k := all_hit(&L, x, y)
	if window.mouse_middle_pressed && h != .None {window.mouse_middle_pressed = false}
	pressed := window.mouse_pressed && h != .None
	if pressed {
		window.mouse_pressed = false
		focus_chrome_leave(app)
		#partial switch h {
		case .Bar:
			app.all.drag = true
			app.all.grab = ui.scrollbar_grab(L.bar, y, 0)
		case .Check:
			s := L.rows[k]
			doc.find.all.keys, doc.find.text_keys = true, false
			all_select(app, doc, s.i)
			app.all.reveal = false
			all_out_toggle(app, doc, L.segs, s.i)
		case .Row:
			s := L.rows[k]
			doc.find.all.keys, doc.find.text_keys = true, false
			if s.pinned {
				all_select(app, doc, s.i) // to the heading that stands here
				break
			}
			all_select(app, doc, s.i)
			app.all.reveal = false // it is on the screen
			if s.head {
				if window.mouse_count == 1 {all_fold(app, doc, L.segs[s.seg].d.gen, !L.segs[s.seg].folded)}
			} else if window.mouse_count == 2 {
				all_go(app, doc)
				window.mouse_down = false // the text must not take it for the start of a selection
				return app_active(app)
			}
		}
	}
	if app.all.drag {
		if !window.mouse_down || !L.bar.shown {
			app.all.drag = false
		} else {
			all_top_set(app, doc, L.segs, L.total, int(f64(ui.scrollbar_frac_at(L.bar, y, app.all.grab)) * f64(L.total - app.all.fit) + 0.5))
		}
	}
	if window.mouse_down && (h != .None || app.all.drag) && g_field_drag == .None { // (else it selects in a field)
		window.mouse_down, app.all.held = false, true
	}
	return doc
}

all_pointer :: proc(app: ^App, doc: ^Document, window: ^plat.Window, text: ^plat.Text, px, char_w, x, y: f32) -> (k: plat.Cursor_Kind, over: bool) {
	if doc == nil || !doc.find.all.on || app_content_overlay_active(app) {return}
	if _, on_card := notice_pointer(app, window, text); on_card {return}
	L := all_layout(app, doc, f32(window.width), f32(window.height), px, char_w)
	h, row := all_hit(&L, x, y)
	if h == .None {return}
	return .Hand if h == .Check || h == .Row && L.rows[row].head else .Arrow, true
}

// --- a line of text -------------------------------------------------------------------------------

All_Fill_Kind :: enum u8 {
	Hit,
	Current, // the match that the keyboard is at
	Old, // what a replace takes away
	New, // what it writes
}

All_Fill :: struct {
	a, b: int, // bytes of All_Text.s
	kind: All_Fill_Kind,
}

// A row as it is drawn: one string, the colors of its text, and what lies on a fill of its own.
All_Text :: struct {
	s:     string,
	spans: []plat.Text_Span,
	fills: []All_Fill,
	cut:   bool, // the line begins left of it
}

// Bytes before the line's match that are looked at for its place in the row.
@(private = "file")
ALL_HEAD_BYTES :: 16 << 10
// A match that is longer than this is not taken apart for a picture (`$1`).
@(private = "file")
ALL_SUBST_MAX :: 2 << 10

// What a replace makes of the lines of one tab, for the picture.
All_Preview :: struct {
	on:   bool,
	repl: []u8,
	sub:  Subst,
	use:  bool, // the replacement has groups in it
}

all_preview_begin :: proc(P: ^All_Preview, src, d: ^Document, v: Match_View) {
	P^ = {on = true, repl = src.find.replace[:]}
	if v.st == nil || !v.st.spec.regex || len(v.st.spec.query) == 0 || !find_subst_wanted(P.repl) {return}
	find_subst_begin(&P.sub, v.st.spec.query, v.st.spec.case_sens)
	P.sub.quick = true
	P.use = P.sub.ok
}

all_preview_end :: proc(P: ^All_Preview) {find_subst_end(&P.sub)}

// Between all_peek and all_unpeek. `cur`: where the current match starts, -1: it is not in this
// line. `cols`: the cells that the row has.
all_text :: proc(t: ^plat.Text, d: ^Document, r: Filter_Row, cols, cur: int, P: ^All_Preview) -> (T: All_Text) {
	ls := r.line_start
	cols := clamp(cols, 8, VISIBLE_COLS)
	plain := r.kind != .Match
	k := find_first_from(d, ls) if !plain else 0
	at, n, found := find_match(d, k)
	if plain {found = false}
	if d.find.view.st != nil && d.find.view.st.spec.lines {found = false} // a line is no match
	focus, fn := at, n
	if cur >= 0 {
		if a, an, ok := find_match(d, find_first_from(d, cur)); ok && a == cur {focus, fn = a, an}
	}

	// Where the row starts in the line: at its start, if the match then has room.
	start := ls
	if found && focus > ls {
		far := focus - ls > ALL_HEAD_BYTES
		if !far {
			head := make([]u8, focus - ls, context.temp_allocator)
			head = head[:base.pt_read(&d.pt, ls, head)]
			far = plat.text_cells(t, head, 0) + min(fn + (len(P.repl) if P.on else 0), cols / 2) > cols - 1
		}
		if far {
			lead := cols / 6 if P.on else cols / 4
			from := max(ls, focus - 4 * lead)
			b := make([]u8, focus - from, context.temp_allocator)
			b = b[:base.pt_read(&d.pt, from, b)]
			for len(b) > 0 && from > ls && b[0] & 0xC0 == 0x80 {b, from = b[1:], from + 1}
			skip := plat.text_cells(t, b, 0) - lead
			if skip > 0 {from += min(plat.text_bytes_for_cells(t, b, skip, 0), len(b))}
			start, T.cut = from, from > ls
		}
	}

	raw := make([]u8, min(4 * cols, max(0, d.pt.length - start)), context.temp_allocator)
	raw = raw[:base.pt_read(&d.pt, start, raw)]
	if i := base.find_byte(string(raw), '\n'); i >= 0 {raw = raw[:i]}
	if len(raw) > 0 && raw[len(raw) - 1] == '\r' {raw = raw[:len(raw) - 1]}

	// The colors of the tab's own type, when the line can be read from its start.
	lex: [HL_MAX_ROW_TOKENS]plat.Text_Span
	nl := 0
	if lexer, _, _, _ := doc_lexer(d); lexer != nil && !plain && start - ls <= 4 << 10 {
		if state, known := doc_lex_state_known(d, ls, LEX_FILTER_RESYNC_WINDOW); known {
			line := raw
			if start > ls {
				line = make([]u8, start - ls + len(raw), context.temp_allocator)
				line = line[:base.pt_read(&d.pt, ls, line)]
			}
			nl, _ = highlight_row_spans(d, line, state, lex[:])
		}
	}

	out := strings.builder_make(context.temp_allocator)
	spans := make([dynamic]plat.Text_Span, context.temp_allocator)
	fills := make([dynamic]All_Fill, context.temp_allocator)
	fg := g_theme[.Text_Muted] if plain else g_theme[.Text_Primary]
	if T.cut {
		strings.write_string(&out, "…")
		append(&spans, plat.Text_Span{0, strings.builder_len(out), g_theme[.Text_Muted]})
	}
	// A piece [a, b) of the raw text, with its colors, or with one.
	Put :: struct {
		out:   ^strings.Builder,
		spans: ^[dynamic]plat.Text_Span,
		raw:   []u8,
		lex:   []plat.Text_Span,
		skew:  int, // where `raw` starts in what the lexer read
		fg:    [4]f32,
	}
	put :: proc(p: ^Put, a, b: int, one: [4]f32 = {}) {
		if b <= a {return}
		o := strings.builder_len(p.out^)
		strings.write_bytes(p.out, p.raw[a:b])
		if one.a > 0 {
			append(p.spans, plat.Text_Span{o, b - a, one})
			return
		}
		x := a
		for s in p.lex {
			lo, hi := max(s.start - p.skew, x), min(s.start - p.skew + s.len, b)
			if hi <= lo {continue}
			if lo > x {append(p.spans, plat.Text_Span{o + x - a, lo - x, p.fg})}
			append(p.spans, plat.Text_Span{o + lo - a, hi - lo, s.color})
			x = hi
		}
		if x < b {append(p.spans, plat.Text_Span{o + x - a, b - x, p.fg})}
	}
	p := Put{&out, &spans, raw, lex[:nl], start - ls, fg}
	x, next := 0, 0
	stop := start + len(raw)
	if found {
		// The first match that shows in the row: one before `start` can reach into it.
		rep := make([dynamic]u8, context.temp_allocator)
		for {
			m, mn, ok := find_match(d, k)
			if !ok || m > stop || m == stop && mn > 0 {break}
			k += 1
			if P.on && !find_keep(&next, m, mn) {continue} // it overlaps the one before it: a replace steps over it
			a, b := clamp(m - start, x, len(raw)), clamp(m + mn - start, x, len(raw))
			if m + mn < start || m + mn == start && mn > 0 {continue}
			put(&p, x, a)
			o := strings.builder_len(out)
			kind := All_Fill_Kind.Old if P.on else .Current if m == cur else .Hit
			put(&p, a, b, all_fill_text(kind, false))
			if b > a {append(&fills, All_Fill{o, strings.builder_len(out), kind})}
			x = b
			if P.on && m + mn <= stop {
				text := P.repl
				if P.use && mn <= ALL_SUBST_MAX {
					clear(&rep)
					find_subst_one(&P.sub, &d.pt, m, mn, P.repl, &rep)
					text = rep[:]
				}
				o = strings.builder_len(out)
				strings.write_bytes(&out, text[:base.char_floor(text, min(len(text), 4 * cols))])
				if e := strings.builder_len(out); e > o {
					append(&spans, plat.Text_Span{o, e - o, all_fill_text(.New, true)})
					append(&fills, All_Fill{o, e, .New})
				}
			}
			if strings.builder_len(out) > 8 * cols {break}
		}
	}
	put(&p, x, len(raw))

	s := strings.to_string(out)
	// Whole characters that have room.
	end := plat.text_bytes_for_cells(t, transmute([]u8)s, cols, 0)
	T.s = s[:end]
	for i := len(spans) - 1; i >= 0; i -= 1 {
		if spans[i].start >= end {ordered_remove(&spans, i)} else {spans[i].len = min(spans[i].len, end - spans[i].start)}
	}
	for i := len(fills) - 1; i >= 0; i -= 1 {
		if fills[i].a >= end {ordered_remove(&fills, i)} else {fills[i].b = min(fills[i].b, end)}
	}
	T.spans, T.fills = spans[:], fills[:]
	return
}

// The fill under a part of a line, and the color of the text on it that can be read there.
@(private = "file")
all_fill :: proc(kind: All_Fill_Kind) -> [4]f32 {
	switch kind {
	case .Hit, .Old:
		return g_theme[.Find_Match_Bg]
	case .Current:
		return g_theme[.Find_Match_Current]
	case .New:
		if g_high_contrast {return g_theme[.Bg_Base]}
		c, b := g_theme[.Success], g_theme[.Bg_Base]
		return {b.r + 0.18 * (c.r - b.r), b.g + 0.18 * (c.g - b.g), b.b + 0.18 * (c.b - b.b), 1}
	}
	return {}
}

@(private = "file")
all_fill_text :: proc(kind: All_Fill_Kind, new: bool) -> [4]f32 {
	bg := all_fill(kind)
	want := g_theme[.Text_Primary]
	#partial switch kind {
	case .Current:
		return g_theme[.On_Match_Current]
	case .New:
		want = g_theme[.Success]
	}
	if theme_contrast(want, bg) >= 4.5 {return want}
	a, b := g_theme[.Text_Primary], g_theme[.On_Match_Current]
	return a if theme_contrast(a, bg) >= theme_contrast(b, bg) else b
}

// --- the words of a heading ------------------------------------------------------------------------

// What stands behind the name of the tab: "3 lines · not saved".
all_head_text :: proc(app: ^App, src: ^Document, s: All_Seg) -> string {
	v := all_view(src, s.d, app.all.key)
	t := count_lines(v.lines)
	if !all_final(src, s.d, app.all.key) {t = fmt.tprintf("%s so far", t)}
	if s.trouble == .Unread {t = ""}
	add :: proc(t: ^string, more: string) {t^ = more if t^ == "" else fmt.tprintf("%s · %s", t^, more)}
	if doc_unsaved(s.d) {add(&t, "not saved")}
	why := all_tab_stays(src, s.d, app.all.key)
	if all_replacing(src) && why != "" {add(&t, fmt.tprintf("not changed, because %s", why))} else if s.trouble != .None {add(&t, why)}
	if all_replacing(src) && why == "" {if note := all_out_note(app, src, s.d); note != "" {add(&t, note)}}
	return t
}

// What a screen reader says of a row.
all_row_words :: proc(app: ^App, src: ^Document, t: ^plat.Text, L: ^All_Layout, s: All_Slot) -> string {
	d := L.segs[s.seg].d
	if s.head {return fmt.tprintf("%s, %s", tab_label(app, d), all_head_text(app, src, L.segs[s.seg]))}
	if s.r.kind == .Gap {return filter_gap_label(s.r.gap, s.r.hidden)}
	p := all_peek(src, d)
	defer all_unpeek(d, p)
	T := all_text(t, d, s.r, 200, -1, &All_Preview{})
	return fmt.tprintf("Line %d: %s", s.r.line_no, strings.trim_space(T.s))
}

// --- the paint -----------------------------------------------------------------------------------------

@(private = "file")
all_check_draw :: proc(dl: ^rd.Draw_List, b: ui.Rect, mark: All_Mark) {
	r := sx(3)
	rad := [4]f32{r, r, r, r}
	if mark == .Off {
		rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Control_Border], radius = rad, stroke = hairline()})
		return
	}
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Accent], radius = rad})
	if mark == .Some {
		h := max(2, sx(2))
		rd.rect(dl, {pos = {b.x + sx(4), b.y + f32(int((b.h - h) * 0.5))}, size = {b.w - 2 * sx(4), h}, color = g_theme[.On_Accent]})
		return
	}
	icon_draw(dl, .Check, b.x + sx(1), b.y + sx(1), b.w - 2 * sx(1), g_theme[.On_Accent])
}

all_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, t: ^plat.Text, app: ^App, doc: ^Document, window: ^plat.Window, W, H, px, char_w: f32) {
	L := all_layout(app, doc, W, H, px, char_w)
	store: rd.Draw_List
	dl := &store
	rd.begin(dl, gfx, qp, t)
	rd.rect(dl, {pos = {L.area.x, L.area.y}, size = {L.area.w, L.area.h}, color = g_theme[.Bg_Base]})
	r6 := sx(6)
	R := [4]f32{r6, r6, r6, r6}
	keys := find_list_has_keys(doc) && !focus_in_chrome(app)
	cx, cy := plat.window_cursor_client(window)
	hot, hot_row := all_hit(&L, f32(cx), f32(cy))
	if app_content_overlay_active(app) {hot = .None}
	cols := int((L.right - L.text_x) / max(char_w, 1))

	texts := make([]All_Text, len(L.rows), context.temp_allocator)
	base_y :: proc(L: ^All_Layout, y, px: f32) -> f32 {return f32(int(y + (L.rh - line_height(px)) * 0.5)) + px}
	strikes := make([dynamic]plat.Quad, context.temp_allocator)

	// The lines of one tab are read in one go.
	P: All_Preview
	for s, k in L.rows {
		seg := L.segs[s.seg]
		if s.at {
			// High contrast has one fill, and the colors of the text could not be read on it.
			if !g_high_contrast {rd.rect(dl, {pos = {s.box.x, s.box.y}, size = {s.box.w, s.box.h}, color = g_theme[.Bg_Hover], radius = R})}
		}
		if s.head {
			if !s.at {rd.rect(dl, {pos = {s.box.x, s.box.y + sx(1)}, size = {s.box.w, s.box.h - sx(2)}, color = g_theme[.Bg_Sunk], radius = R})}
			x := s.box.x + sx(8)
			if all_replacing(doc) {x = L.check_x + sx(16) + sx(8)}
			icon_draw(dl, .Chevron_Right if seg.folded else .Chevron, x, s.box.y + f32(int((L.rh - sx(14)) * 0.5)), sx(14), g_theme[.Text_Muted])
			x += sx(14) + sx(6)
			more := all_head_text(app, doc, seg)
			room := s.box.x + s.box.w - sx(10) - x
			mw := min(chrome_text_w(t, more, UI_SMALL_PX), room * 0.6)
			name := chrome_text_fit(t, tab_label(app, seg.d), max(room - mw - sx(12), room * 0.4 - sx(12)), UI_PX, .UI_Semibold, .Middle)
			end := chrome_text(dl, name, x, chrome_baseline(t, s.box.y, L.rh, UI_PX), UI_PX, g_theme[.Text_Primary], .UI_Semibold)
			x = end + sx(12)
			chrome_text(dl, chrome_text_fit(t, more, s.box.x + s.box.w - sx(10) - x, UI_SMALL_PX), x, chrome_baseline(t, s.box.y, L.rh, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		} else if s.r.kind == .Gap {
			chrome_text(dl, filter_gap_label(s.r.gap, s.r.hidden), L.text_x, chrome_baseline(t, s.box.y, L.rh, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		} else {
			d := seg.d
			pk := all_peek(doc, d)
			if k == 0 || L.rows[k - 1].seg != s.seg || L.rows[k - 1].head {
				all_preview_end(&P)
				P = {}
				if all_replacing(doc) && all_tab_stays(doc, d, app.all.key) == "" {all_preview_begin(&P, doc, d, d.find.view)}
			}
			on := P.on
			P.on = on && s.mark == .On
			T := all_text(t, d, s.r, cols, app.all.at.m if s.at else -1, &P)
			P.on = on
			all_unpeek(d, pk)
			if s.mark == .Off { // it stays as it is
				for &sp in T.spans {sp.color = g_theme[.Text_Muted]}
				T.fills = nil
			}
			texts[k] = T
			for f in T.fills {
				a := f32(plat.text_cells(t, transmute([]u8)T.s[:f.a], 0)) * char_w
				b := f32(plat.text_cells(t, transmute([]u8)T.s[:f.b], 0)) * char_w
				q := plat.Quad{pos = {L.text_x + a, s.box.y + sx(1)}, size = {b - a, s.box.h - 2 * sx(1)}, color = all_fill(f.kind)}
				find_match_shape(&q)
				rd.rect(dl, q)
				line := q
				line.stroke = hairline()
				#partial switch f.kind {
				case .Hit:
					line.color = g_theme[.Find_Match_Edge]
				case .Current:
					line.color = g_theme[.Accent]
				case .Old:
					line.color = g_theme[.Find_Match_Edge]
					h := max(1, sx(1))
					append(&strikes, plat.Quad{pos = {q.pos.x, base_y(&L, s.box.y, px) - f32(int(px * 0.3))}, size = {q.size.x, h}, color = all_fill_text(.Old, false)})
				case .New:
					line.color = g_theme[.Success]
				}
				rd.rect(dl, line)
			}
			num := fmt.tprintf("%d", s.r.line_no)
			rd.text(dl, num, L.num_r - f32(len(num)) * char_w, base_y(&L, s.box.y, px), px, g_theme[.Text_Primary] if s.at else g_theme[.Text_Muted], .Doc)
		}
		if s.check.w > 0 {
			all_check_draw(dl, s.check, s.mark)
			if hot == .Check && hot_row == k {rd.rect(dl, {pos = {s.check.x - sx(3), s.check.y - sx(3)}, size = {s.check.w + 2 * sx(3), s.check.h + 2 * sx(3)}, color = g_theme[.Accent_Text], radius = {sx(4), sx(4), sx(4), sx(4)}, stroke = hairline()})}
		}
		if s.at && (keys || g_high_contrast) {rd.rect(dl, {pos = {s.box.x, s.box.y}, size = {s.box.w, s.box.h}, color = g_theme[.Accent] if keys else g_theme[.Text_Muted], radius = R, stroke = hairline()})}
	}
	all_preview_end(&P)
	for line, k in all_empty_text(doc) {
		if line == "" {continue}
		y := L.area.y + all_pad() + f32(k) * sx(24)
		chrome_text(dl, chrome_text_fit(t, line, L.right - TEXT_MARGIN_X, UI_PX), TEXT_MARGIN_X, chrome_baseline(t, y, sx(24), UI_PX), UI_PX, g_theme[.Text_Secondary])
	}
	if L.bar.shown {
		S := L.bar
		col := g_theme[.Scrollbar_Thumb]
		if app.all.drag {col = g_theme[.Text_Secondary]} else if hot == .Bar {col = g_theme[.Text_Muted]}
		rd.rect(dl, {pos = {S.thumb.x, S.thumb.y}, size = {S.thumb.w, S.thumb.h}, color = col, radius = {S.radius, S.radius, S.radius, S.radius}})
	}
	rd.flush(dl)
	for T, k in texts {
		if T.s == "" {continue}
		plat.text_draw_spans(gfx, t, T.s, L.text_x, base_y(&L, L.rows[k].box.y, px), px, g_theme[.Text_Primary], T.spans, .Doc)
	}
	quads_draw_all(gfx, qp, strikes[:])
	// The last row can be cut: what of it lies under the messages and the footer goes.
	bot := L.area.y + L.area.h
	plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, bot}, size = {W, H - bot}, color = doc_canvas_clear()}})
}
