// Layer: program -- PAINT, press and pointer of the find surface: the card and the filter bar (filter bar design, 2026-12-23).
//
// Geometry is not computed here. It comes from find_card (find.odin), in either shape,
// and every procedure below reads those rects: the draw, the press, the pointer shape.
// This file decides what they look like and what a press on them does.
package main

import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

@(private = "file")
fc_switch_draw :: proc(dl: ^rd.Draw_List, r: ui.Rect, on: bool, on_fill := false) {
	rad := r.h * 0.5
	k := r.h - 2 * sx(3)
	kx := r.x + r.w - sx(3) - k if on else r.x + sx(3)
	if on_fill && g_high_contrast {
		// On the row's hover fill, which is COLOR_HIGHLIGHT: the switch is
		// drawn in HighlightText. Off: an outline and a knob. On: a filled track
		// with the knob cut out of it.
		ht := g_theme[.On_Accent]
		if on {
			fc_rrect(dl, r, ht, rad)
		} else {
			rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = ht, radius = {rad, rad, rad, rad}, stroke = hairline()})
		}
		fc_rrect(dl, {kx, r.y + sx(3), k, k}, g_theme[.Bg_Hover] if on else ht, k * 0.5)
		return
	}
	if on {
		fc_rrect(dl, r, g_theme[.Accent], rad)
	} else {
		fc_rrect(dl, r, g_theme[.Bg_Sunk], rad)
		rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Control_Border], radius = {rad, rad, rad, rad}, stroke = hairline()})
	}
	fc_rrect(dl, {kx, r.y + sx(3), k, k}, g_theme[.On_Accent] if on else g_theme[.Text_Muted], k * 0.5)
}

@(private = "file")
R6 :: proc() -> f32 {return sx(6)}

@(private = "file")
@(optimization_mode = "favor_size")
fc_rrect :: #force_no_inline proc(dl: ^rd.Draw_List, r: ui.Rect, col: [4]f32, radius: f32) {
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = col, radius = {radius, radius, radius, radius}})
}

// Is the selection the match find last stepped to? Then it is drawn as the
// CURRENT hit (main.odin's selection pass): the selection the view SHOWS, the list's
// own in the filter, so "3 of 160" is the one that looks different there too.
@(optimization_mode = "favor_size")
find_sel_is_current :: proc(doc: ^Document) -> bool {
	f := &doc.find
	if !f.active {return false}
	m, n, ok := find_current_match(doc)
	if !ok {return false}
	lo, hi := doc_view_sel_range(doc)
	return lo == m && hi == lo + n
}

// The find hits on the row of bytes [start, end), as spans for the text on them: the plain
// text color, because the fill takes the contrast of a syntax color. Not where the selection
// [sel_lo, sel_hi) lies over them. Row-relative, going up; temp-allocated.
find_row_marks :: proc(doc: ^Document, start, end, sel_lo, sel_hi: int, col: [4]f32) -> [dynamic]plat.Text_Span {
	out := make([dynamic]plat.Text_Span, context.temp_allocator)
	if !doc.find.active || find_total(doc) == 0 {return out}
	// Where the plain text cannot be read on the fill (high contrast, a theme file with a pale
	// one), the color of the current hit's text can.
	col := col
	if theme_contrast(col, g_theme[.Find_Match_Bg]) < 4.5 {col = g_theme[.On_Match_Current]}
	add :: proc(out: ^[dynamic]plat.Text_Span, start, a, b: int, col: [4]f32) {
		if b > a {append(out, plat.Text_Span{start = a - start, len = b - a, color = col})}
	}
	// The first hit that ends after the row begins, as range_rects has it.
	for k := range_from(doc, {find = true}, start); ; k += 1 {
		m, n, ok := find_match(doc, k)
		if !ok || m >= end {break}
		a, b := max(m, start), min(m + n, end)
		if sel_hi <= sel_lo || sel_hi <= a || sel_lo >= b {
			add(&out, start, a, b, col)
			continue
		}
		add(&out, start, a, sel_lo, col)
		add(&out, start, max(a, sel_hi), b, col)
	}
	return out
}

// A hit is a little lower than its row, so hits on lines under each other stay apart.
find_match_shape :: proc(q: ^plat.Quad) {
	in_, r := sx(2), sx(2)
	q.pos.y += in_
	q.size.y = max(q.size.y - 2 * in_, 1)
	q.radius = {r, r, r, r}
}

// The hits' rects (find_match_quads): the fill, then a line round each.
find_match_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, rects: []plat.Quad) {
	for &q in rects {find_match_shape(&q)}
	quads_draw_all(gfx, qp, rects)
	for &q in rects {q.color, q.stroke = g_theme[.Find_Match_Edge], hairline()}
	quads_draw_all(gfx, qp, rects)
}

// The Options menu is the one open.
find_options_menu_open :: proc(app: ^App) -> bool {
	return app.menu.ctx && len(app.menu.ctx_items) > 0 && raw_data(app.menu.ctx_items) == raw_data(find_option_items)
}

// What a field of Find is called: the words in it while it is empty.
find_field_name :: proc(doc: ^Document, V: Find_Card_View, row: int) -> string {
	if row == 0 {return "Find in all tabs" if doc.find.all.on else "Show lines with…" if doc.filter else "Find"}
	return HIDE_PLACEHOLDER if V.hide_typed else "Replace with"
}

// The card or the bar at the frame's press, before every content handler
// (main.odin). A press anywhere in its box is its own: on a control it
// runs it, on a field it places the caret (the drag continues in main.odin's
// field-drag block), elsewhere it is simply eaten. Middle presses inside are
// eaten too. A right press is frame_context_press's, which also stops at the card.
frame_find_press :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text, doc: ^^Document, srows: int) {
	d := doc^
	if d == nil || d.kind != .Text || !d.find.active {return}
	W := f32(window.width)
	mx, my := f32(window.mouse_x), f32(window.mouse_y)
	V := find_card(d, text, W, find_env(app, d))
	if window.mouse_middle_pressed && ui.find_card_eats(V.L, mx, my) {window.mouse_middle_pressed = false}
	if !window.mouse_pressed {return}
	if h := ui.find_card_hit(V.L, mx, my); h.kind != .None {
		#partial switch h.kind {
		case .Field, .Replace_Field:
			// A press in a find FIELD puts the caret at the nearest glyph stop.
			// The press is consumed but mouse_down is KEPT, which is what lets the
			// drag extend the selection -- zeroing it is what kills a drag (see
			// Drag_Latches). g_field_drag keeps the editor's drag-select off it.
			row := 0 if h.kind == .Field else 1
			find_field_press(d, text, W, V.env, row, mx, window.mouse_shift)
			g_field_drag = .Find_Query if row == 0 else .Find_Replace
			window.mouse_pressed = false
			return
		case .Options, .Chip:
			find_options_open(app, V)
		case:
			c := find_hit_cmd(V, h)
			app.menu.ctx_payload = h.index // which label (Hide_Edit, Hide_Remove)
			// A Replace button pressed while the list has the keyboard. The list refuses a
			// replace (it is read-only), but this press is not made in the list: the replace
			// field takes the keyboard with it.
			if (h.kind == .Replace || h.kind == .Replace_All) && find_list_has_keys(d) {find_give_field_keys(d, 1)}
			// The second click of a double click is no second replace.
			if c == .Find_Replace_All && window.mouse_count > 1 {c = .None}
			if c != .None {doc^ = frame_command(c, {}, app, window, text, srows)}
		}
		window.mouse_pressed = false
		window.mouse_down = false
	}
}

// The pointer over the card or the bar: from the same producer as the press.
find_pointer :: proc(app: ^App, doc: ^Document, text: ^plat.Text, W, x, y: f32) -> (k: plat.Cursor_Kind, over: bool) {
	if doc == nil || doc.kind != .Text || !doc.find.active {return}
	V := find_card(doc, text, W, find_env(app, doc))
	if h := ui.find_card_hit(V.L, x, y); h.kind != .None {
		#partial switch h.kind {
		case .Field, .Replace_Field:
			return .IBeam, true
		case .Card:
			return .Arrow, true
		}
		return .Hand, true
	}
	return
}

// Can Previous / Next go anywhere? The draw dims the two buttons when not, and
// the tooltip says why (tooltip.odin): one predicate for both.
find_can_step :: proc(doc: ^Document, env: Find_Env) -> bool {
	if len(doc.find.query) == 0 {return false} // a list of all lines but the hidden ones has no match
	if doc.find.all.on {return doc.find.all.matches > 0}
	return find_total(doc) > 0 || (env.scope.on && env.count != "" && !env.danger)
}

// A box with a hairline ring: the bar's chips and its end button. On the bar's wash
// they are raised, and high contrast, where every fill is the window's, shows the ring.
@(private = "file")
@(optimization_mode = "favor_size")
fc_pill :: proc(dl: ^rd.Draw_List, r: ui.Rect, hot: bool, radius: f32, ring: [4]f32) {
	fc_rrect(dl, r, g_theme[.Bg_Hover] if hot else g_theme[.Bg_Raised], radius)
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = ring, radius = {radius, radius, radius, radius}, stroke = hairline()})
}

// The paint of either shape. The bar is drawn under the title row and its menus, the
// card before the menus, so the Options menu lies over both (render_frame).
@(optimization_mode = "favor_size")
find_card_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, doc: ^Document, window: ^plat.Window, w: f32) {
	if doc == nil || doc.kind != .Text || !doc.find.active {return}
	f := &doc.find
	env := find_env(app, doc)
	V := find_card(doc, text, w, env)
	if !V.shown {return}
	c := V.card
	if V.bar {
		// A row of the window: the wash that says "this is not the whole file", a
		// hairline to the lines, and the scan's progress on it.
		rd.rects(dl, []plat.Quad {
				{pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Accent_Wash]},
				{pos = {c.x, c.y + c.h - hairline()}, size = {c.w, hairline()}, color = g_theme[.Border_Subtle]},
			},
		)
		if V.progress.w > 0 {rd.rect(dl, {pos = {V.progress.x, V.progress.y}, size = {V.progress.w, V.progress.h}, color = g_theme[.Accent]})}
	} else {
		R8 := sx(8)
		rad := [4]f32{R8, R8, R8, R8}
		// A floating surface: a flat Lift under it, Bg_Raised, a 1 px ring.
		rd.rect(dl, {pos = {c.x, c.y + lift_px()}, size = {c.w, c.h}, color = g_theme[.Lift], radius = rad})
		rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Bg_Raised], radius = rad})
		rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})
	}
	field_fill := g_theme[.Bg_Base] if V.bar else g_theme[.Bg_Sunk]
	field_edge := g_theme[.Control_Border] if V.bar else g_theme[.Border_Subtle]

	mx, my := plat.window_cursor_client(window)
	hov := ui.find_card_hit(V.L, f32(mx), f32(my))
	if menu_is_active(app) && !find_options_menu_open(app) && !hide_list_open_now(app) {hov = {}}

	// ONE focus at a time: with the filter LIST holding the keys, the list draws
	// the caret and the field must not.
	// ...and with a button or a chip of the card focused (Tab), or the footer or the
	// title row (F6), neither field.
	field_keys := focus_in_field(app, doc)
	for row in 0 ..= (1 if find_replace_row(doc) else 0) {
		box := V.field if row == 0 else V.r_field
		focused := field_keys && f.field == row
		danger := row == 0 && env.danger
		fc_rrect(dl, box, field_fill, R6())
		switch {
		case danger:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = g_theme[.Danger], radius = {R6(), R6(), R6(), R6()}, stroke = max(1, sx(2)) if focused else hairline()})
		case focused:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = g_theme[.Accent], radius = {R6(), R6(), R6(), R6()}, stroke = max(1, sx(2))})
		case:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = field_edge, radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		}
		ic := V.icon if row == 0 else V.r_icon
		icon_draw(dl, .Search if row == 0 else (.Lines if V.hide_typed else .Replace), ic.x, ic.y, ic.w, g_theme[.Text_Muted])
		cf := find_field_of(doc, text, V, row)
		buf, _ := find_row_field(doc, row)
		s := string(buf[:])
		if s == "" {
			chrome_text(dl, chrome_text_fit(text, find_field_name(doc, V, row), cf.w, UI_PX), cf.x, cf.ty, UI_PX, g_theme[.Text_Muted])
		}
		chrome_field_draw(dl, cf, s, UI_PX, g_theme[.Text_Bright], g_theme[.Selection_Doc], g_theme[.Caret], focused)
	}

	// The count (or the reason a pattern does not compile), right-aligned inside
	// the field: "the number you stare at while you type" sits where you type.
	if env.count != "" && V.count.w > 0 {
		s := env.count
		// "160 matches" with no room for the word is "160"; other texts are cut.
		if chrome_text_w(text, s, UI_SMALL_PX) > V.count.w && f.current < 0 && !env.danger {
			if head, _ := find_lines_split(s); head != "" {s = head}
		}
		s = chrome_text_fit(text, s, V.count.w, UI_SMALL_PX)
		cy := chrome_baseline(text, V.count.y, V.count.h, UI_SMALL_PX)
		chrome_text(dl, s, f32(int(V.count.x + V.count.w - chrome_text_w(text, s, UI_SMALL_PX))), cy, UI_SMALL_PX, g_theme[.Danger] if env.danger else g_theme[.Text_Muted])
	}

	// The icon buttons.
	btn :: proc(dl: ^rd.Draw_List, r: ui.Rect, id: ui.Icon_Id, hovered, pressed: bool, col: [4]f32) {
		if pressed {
			fc_rrect(dl, r, g_theme[.Bg_Press], sx(6))
		} else if hovered {
			fc_rrect(dl, r, g_theme[.Bg_Hover], sx(6))
		}
		ic := sx(16)
		icon_draw(dl, id, r.x + (r.w - ic) * 0.5, r.y + (r.h - ic) * 0.5, ic, on_hover(hovered || pressed, col))
	}
	step := g_theme[.Text_Secondary] if find_can_step(doc, env) else g_theme[.Text_Dim]
	btn(dl, V.prev, .Chevron_Up, hov.kind == .Prev, false, step)
	btn(dl, V.next, .Chevron, hov.kind == .Next, false, step)
	opts_open := find_options_menu_open(app)
	btn(dl, V.options, .Options, hov.kind == .Options, opts_open, g_theme[.Text_Primary] if opts_open else g_theme[.Text_Secondary])
	if V.close_tx < 0 || !V.bar {
		btn(dl, V.close, .Close, hov.kind == .Close, false, g_theme[.Text_Secondary])
	} else {
		// The bar's end button: its words and its x are one target.
		hot := hov.kind == .Close
		fc_pill(dl, V.close, hot, R6(), g_theme[.Border_Strong])
		chrome_text(dl, V.end_label, V.close_tx, chrome_baseline(text, V.close.y, V.close.h, UI_SMALL_PX), UI_SMALL_PX, on_hover(hot, g_theme[.Accent_Text]))
		icon_draw(dl, .Close, V.close_x.x, V.close_x.y, V.close_x.w, on_hover(hot, g_theme[.Accent_Text]))
	}

	// The chips: one per option that is ON (S2 = A), each with its ×.
	for k in 0 ..< V.n_chips {
		ch := V.chips[k]
		on_body := hov.kind == .Chip && hov.index == k
		if V.bar {fc_pill(dl, ch.box, false, sx(4), g_theme[.Border_Strong])} else {fc_rrect(dl, ch.box, g_theme[.Accent_Wash], sx(4))}
		if on_body {rd.rect(dl, {pos = {ch.box.x, ch.box.y}, size = {ch.box.w, ch.box.h}, color = g_theme[.Accent_Text], radius = {sx(4), sx(4), sx(4), sx(4)}, stroke = hairline()})}
		cy := chrome_baseline(text, ch.box.y, ch.box.h, UI_SMALL_PX)
		chrome_text(dl, V.chip_label[k], ch.tx, cy, UI_SMALL_PX, g_theme[.Accent_Text])
		if ch.x.w > 0 {
			if hov.kind == .Chip_X && hov.index == k {fc_rrect(dl, {ch.x.x + sx(2), ch.x.y + sx(3), ch.x.w - sx(5), ch.x.h - sx(6)}, g_theme[.Bg_Hover], sx(3))}
			xi := sx(12)
			icon_draw(dl, .Close, ch.x.x + (ch.x.w - xi) * 0.5 - sx(1), ch.x.y + (ch.x.h - xi) * 0.5, xi, on_hover(hov.kind == .Chip_X && hov.index == k, g_theme[.Accent_Text]))
		}
	}

	// The labels of the hidden texts, each with its x, and the one that opens the list.
	for k in 0 ..= V.n_hides {
		more := k == V.n_hides
		ch := V.more if more else V.hides[k]
		if ch.box.w <= 0 {continue}
		hot := hov.kind == .Hide_More if more else hov.kind == .Hide && hov.index == k
		fc_pill(dl, ch.box, false, sx(4), g_theme[.Accent_Text] if hot || more && hide_list_open_now(app) else g_theme[.Border_Strong])
		cy := chrome_baseline(text, ch.box.y, ch.box.h, UI_SMALL_PX)
		label := hide_more_label(len(f.hide.texts) - V.n_hides) if more else hide_label(f.hide.texts[k])
		room := ch.box.x + ch.box.w - ch.tx - (sx(8) if more else ch.x.w)
		chrome_text(dl, chrome_text_fit(text, label, room + 1, UI_SMALL_PX), ch.tx, cy, UI_SMALL_PX, g_theme[.Accent_Text])
		if more {continue}
		on_x := hov.kind == .Hide_X && hov.index == k
		if on_x {fc_rrect(dl, {ch.x.x + sx(2), ch.x.y + sx(3), ch.x.w - sx(5), ch.x.h - sx(6)}, g_theme[.Bg_Hover], sx(3))}
		xi := sx(12)
		icon_draw(dl, .Close, ch.x.x + (ch.x.w - xi) * 0.5 - sx(1), ch.x.y + (ch.x.h - xi) * 0.5, xi, on_hover(on_x, g_theme[.Accent_Text]))
	}

	// Replace / Replace all: secondary buttons.
	labels := [2]string{HIDE_BUTTON if V.hide_typed else "Replace", "Replace all"}
	if env.act != "" && V.acts[0].w > 0 {
		// Over the list of all tabs there is one, and it says what it does. The filled button
		// of a question: this one is the answer to what the lines below it ask.
		a, hot := V.acts[0], hov.kind == .Replace && env.ready
		if env.ready {
			fc_rrect(dl, a, g_theme[.Accent_Hover] if hot else g_theme[.Accent], R6())
		} else {
			rd.rect(dl, {pos = {a.x, a.y}, size = {a.w, a.h}, color = g_theme[.Control_Border], radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		}
		lw := chrome_text_w(text, env.act, UI_PX, .UI_Semibold)
		chrome_text(dl, env.act, f32(int(a.x + (a.w - lw) * 0.5 + 0.5)), chrome_baseline(text, a.y, a.h, UI_PX, .UI_Semibold), UI_PX, g_theme[.On_Accent] if env.ready else g_theme[.Text_Muted], .UI_Semibold)
		if x := a.x + a.w + sx(14); env.ready && x + chrome_text_w(text, ALL_OUT_HINT, UI_SMALL_PX) < c.x + c.w - sx(14) {
			chrome_text(dl, ALL_OUT_HINT, x, chrome_baseline(text, a.y, a.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		}
		V.acts = {}
	}
	for k in 0 ..< 2 {
		a := V.acts[k]
		if a.w <= 0 {continue}
		hk := ui.Find_Hit_Kind.Replace if k == 0 else .Replace_All
		fc_rrect(dl, a, g_theme[.Bg_Hover] if hov.kind == hk else g_theme[.Bg_Raised], R6())
		rd.rect(dl, {pos = {a.x, a.y}, size = {a.w, a.h}, color = g_theme[.Control_Border], radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		lw := chrome_text_w(text, labels[k], UI_PX)
		chrome_text(dl, labels[k], f32(int(a.x + (a.w - lw) * 0.5 + 0.5)), chrome_baseline(text, a.y, a.h, UI_PX), UI_PX, on_hover(hov.kind == hk, g_theme[.Text_Primary]))
	}

	if V.bar {
		// The number of lines, its number semibold; cut at its box, the end first.
		by := chrome_baseline(text, V.lines.y, V.lines.h, UI_PX)
		head, rest := find_lines_split(V.lines_text)
		head = chrome_text_fit(text, head, V.lines.w, UI_PX, .UI_Semibold)
		hw := chrome_text_w(text, head, UI_PX, .UI_Semibold)
		chrome_text(dl, head, V.lines.x, by, UI_PX, g_theme[.Text_Primary], .UI_Semibold)
		chrome_text(dl, chrome_text_fit(text, rest, V.lines.w - hw, UI_PX), V.lines.x + hw, by, UI_PX, g_theme[.Text_Secondary])
		if V.sw.w > 0 {
			hot := hov.kind == .Switch
			if hot {fc_rrect(dl, V.sw, g_theme[.Bg_Hover], R6())}
			fc_switch_draw(dl, V.sw_track, f.show_context, hot)
			chrome_text(dl, FIND_BAR_SWITCH[1 if V.sw_short else 0], V.sw_tx, chrome_baseline(text, V.sw.y, V.sw.h, UI_SMALL_PX), UI_SMALL_PX, on_hover(hot, g_theme[.Text_Primary] if hot else g_theme[.Text_Secondary]))
		}
		if V.show.w > 0 {
			hot := hov.kind == .Show_Text
			fc_pill(dl, V.show, hot, R6(), g_theme[.Border_Strong])
			chrome_text(dl, FIND_BAR_AS_TEXT, V.show_tx, chrome_baseline(text, V.show.y, V.show.h, UI_SMALL_PX), UI_SMALL_PX, on_hover(hot, g_theme[.Accent_Text]))
		}
	} else {
		// The filter link (Ctrl+L): "Show only lines with this text".
		l := V.link
		ly := chrome_baseline(text, l.y, l.h, UI_SMALL_PX)
		s := chrome_text_fit(text, V.link_label, l.w - sx(8), UI_SMALL_PX)
		chrome_text(dl, s, V.link_tx, ly, UI_SMALL_PX, g_theme[.Accent_Text])
		hint := "Ctrl+L"
		hw := chrome_text_w(text, hint, UI_SMALL_PX)
		hx := c.x + c.w - sx(6) - sx(10) - hw
		if hx > V.link_tx + chrome_text_w(text, s, UI_SMALL_PX) + sx(12) {chrome_text(dl, hint, hx, ly, UI_SMALL_PX, g_theme[.Text_Muted])}
		if hov.kind == .Link {rd.rect(dl, {pos = {V.link_tx, ly + sx(2)}, size = {chrome_text_w(text, s, UI_SMALL_PX), hairline()}, color = g_theme[.Accent_Text]})}
	}
}

// The one line of text of an empty list, on its first row (filter_empty_text).
filter_empty_box :: proc(app: ^App, doc: ^Document, t: ^plat.Text, W, px: f32) -> (r: ui.Rect, s: string) {
	if doc.find.all.on {return}
	s = filter_empty_text(doc)
	if s == "" || doc.kind != .Text || doc_read_only_view(doc) {return {}, ""}
	x := TEXT_MARGIN_X
	r = {x, row_rect_y(px, 0), max(0, doc_editor_right(doc, W, app.settings.split_frac if app != nil else 0.5) - sx(24) - x), line_height(px)}
	return r, chrome_text_fit(t, s, r.w, UI_PX)
}

filter_empty_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, doc: ^Document, W, px: f32) {
	r, s := filter_empty_box(app, doc, t, W, px)
	if s != "" {chrome_text(dl, s, r.x, chrome_baseline(t, r.y, r.h, UI_PX), UI_PX, g_theme[.Text_Secondary])}
}

// The card's box last frame, so the obstruction pass runs when it changes size
// (a chip, the replace row) and not on every frame.
g_find_card_seen: ui.Rect
