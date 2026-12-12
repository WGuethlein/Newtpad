// Layer: program -- the find card's and the matching-lines band's PAINT, press,
// pointer and hover (UI spec §12.1, §12.2; Hearth batch 6).
//
// Geometry is not computed here. The card's comes from find_card (find.odin) over
// ui.find_card_layout, the band's from filter_band over ui.filter_band_layout,
// and every procedure below reads those rects: the draw, the press, the pointer
// shape. This file decides what they look like and what a press on them does.
package main

import "core:fmt"
import "core:strings"
import rd "src:renderer"
import plat "src:platform"
import ui "src:ui"

// --- the band ------------------------------------------------------------------

Filter_Band_View :: struct {
	using L:   ui.Filter_Band,
	runs:      [10]Band_Run,
	n_runs:    int,
	sw_label:  string,
	link_label: string,
}

// One piece of the band's sentence: the numbers are semibold Text_Primary, the
// rest Text_Secondary (spec §12.2). `query` marks the quoted query, the one run
// that ellipsises (at FILTER_BAND_QUERY_MAX of the band) when the sentence is long.
Band_Run :: struct {
	s:      string,
	strong: bool,
	query:  bool,
}

FILTER_BAND_SWITCH :: "Show nearby lines"
FILTER_BAND_LINK :: "Show all lines"
FILTER_BAND_QUERY_MAX :: f32(0.4)

filter_band_metrics :: proc() -> ui.Filter_Band_Metrics {
	return {
		h = sx(FILTER_BANNER_H_96), pad_l = sx(20), pad_r = sx(10), icon = sx(16), icon_gap = sx(10),
		sw_w = sx(32), sw_h = sx(18), sw_gap = sx(8), gap = sx(16), btn = sx(28), link_pad = sx(4),
		bar = max(1, sx(2)), text_max = FILTER_BAND_QUERY_MAX,
	}
}

// The band's sentence, as runs. ONE producer of the wording: filter_banner_text
// flattens these, and the draw paints them. The states it keeps apart are the ones
// the 22 px banner already kept apart (HANDOFF §6dx; the first-paint tests): still
// searching is never "no lines", and a list stopped at the match limit says so.
filter_band_runs :: proc(doc: ^Document) -> (runs: [10]Band_Run, n: int) {
	add :: proc(runs: ^[10]Band_Run, n: ^int, s: string, strong := false, query := false) {
		if n^ < len(runs) {runs[n^] = {s, strong, query};n^ += 1}
	}
	q := fmt.tprintf("\"%s\"", string(doc.find.query[:]))
	nl := len(doc.filter_lines)
	switch {
	case doc_filtering(doc) && doc.find.truncated:
		add(&runs, &n, "Showing ")
		add(&runs, &n, fmt.tprintf("%d+", nl), true)
		add(&runs, &n, " lines with ")
		add(&runs, &n, q, false, true)
		add(&runs, &n, " · stopped at the match limit")
	case doc_filtering(doc) && filter_searching(doc):
		add(&runs, &n, fmt.tprintf("%d", nl), true)
		add(&runs, &n, " lines so far with ")
		add(&runs, &n, q, false, true)
		add(&runs, &n, "…")
	case doc_filtering(doc):
		add(&runs, &n, "Showing ")
		add(&runs, &n, fmt.tprintf("%d", nl), true)
		// "of 340" only once the line index knows the total; a large file still
		// indexing says how many it shows and no total it cannot back.
		if doc_index_done(doc) {
			add(&runs, &n, " of ")
			add(&runs, &n, fmt.tprintf("%d", doc_line_count(doc)), true)
		}
		add(&runs, &n, " lines with ")
		add(&runs, &n, q, false, true)
	case len(doc.find.query) == 0:
		// Ctrl+L arms the filter before anything is typed; nothing is missing.
		add(&runs, &n, "Type to show only the lines with your text")
	case filter_searching(doc):
		add(&runs, &n, "Searching for ")
		add(&runs, &n, q, false, true)
		add(&runs, &n, "…")
	case:
		add(&runs, &n, "No lines with ")
		add(&runs, &n, q, false, true)
	}
	// Context lines say so in words (HANDOFF §6dx), beside the switch that sets them.
	if doc.find.show_context {add(&runs, &n, fmt.tprintf(" · context ±%d", FILTER_CONTEXT_LINES))}
	if doc.find.regex && len(doc.find.query) > 0 {add(&runs, &n, " · pattern")}
	return
}

// The band's sentence as one string (the tests and the driver read this).
filter_banner_text :: proc(doc: ^Document) -> string {
	runs, n := filter_band_runs(doc)
	b := strings.builder_make(context.temp_allocator)
	for r in runs[:n] {strings.write_string(&b, r.s)}
	return strings.to_string(b)
}

// THE BAND, laid out. Empty (shown false) when the filter view is not engaged.
@(optimization_mode = "favor_size")
filter_band :: proc(doc: ^Document, text: ^plat.Text, winw: f32) -> (V: Filter_Band_View) {
	by, bh := filter_banner_band(doc)
	if bh <= 0 {return}
	V.sw_label = FILTER_BAND_SWITCH
	V.link_label = FILTER_BAND_LINK
	in_ := ui.Filter_Band_In {
		band     = {0, by, winw, bh},
		sw_lbl_w = chrome_text_w(text, V.sw_label, UI_SMALL_PX),
		link_w   = chrome_text_w(text, V.link_label, UI_SMALL_PX),
		progress = -1,
	}
	if filter_searching(doc) && doc.search.total > 0 {
		in_.progress = f32(f64(doc.search.scanned) / f64(doc.search.total))
	}
	V.L = ui.filter_band_layout(in_, filter_band_metrics())
	V.runs, V.n_runs = filter_band_runs(doc)
	return
}

filter_band_cmd :: proc(h: ui.Band_Hit) -> Command_Id {
	#partial switch h {
	case .Switch:
		return .Filter_Context_Toggle
	case .Show_All:
		return .Find_Toggle_Filter
	case .Close:
		return .Find_Close
	}
	return .None
}

@(private = "file")
fc_switch_draw :: proc(dl: ^rd.Draw_List, r: ui.Rect, on: bool, on_fill := false) {
	rad := r.h * 0.5
	k := r.h - 2 * sx(3)
	kx := r.x + r.w - sx(3) - k if on else r.x + sx(3)
	if on_fill && g_high_contrast {
		// On the row's hover fill, which is COLOR_HIGHLIGHT (§17.2): the switch is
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

filter_band_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, doc: ^Document, window: ^plat.Window, w: f32) {
	B := filter_band(doc, text, w)
	if !B.shown {return}
	b := B.band
	rd.rects(dl, []plat.Quad {
			{pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Accent_Wash]},
			{pos = {b.x, b.y + b.h - hairline()}, size = {b.w, hairline()}, color = g_theme[.Border_Subtle]},
		},
	)
	if B.bar.w > 0 {rd.rect(dl, {pos = {B.bar.x, B.bar.y}, size = {B.bar.w, B.bar.h}, color = g_theme[.Accent]})}
	icon_draw(dl, .Lines, B.icon.x, B.icon.y, B.icon.w, g_theme[.Accent_Text])
	mx, my := plat.window_cursor_client(window)
	hov := ui.filter_band_hit(B.L, f32(mx), f32(my))

	// The sentence: measure, then ellipsise the query run (and only it) when the
	// whole does not fit; anything still over is cut at the box.
	base_y := chrome_baseline(text, b.y, b.h, UI_PX)
	set :: proc(r: Band_Run) -> plat.Font_Set {return .UI_Semibold if r.strong else .UI}
	total := f32(0)
	for r in B.runs[:B.n_runs] {total += chrome_text_w(text, r.s, UI_PX, set(r))}
	runs := B.runs
	if total > B.text.w {
		for &r in runs[:B.n_runs] {
			if !r.query {continue}
			rw := chrome_text_w(text, r.s, UI_PX)
			room := max(sx(24), min(b.w * FILTER_BAND_QUERY_MAX, rw - (total - B.text.w)))
			r.s = chrome_text_fit(text, r.s, room, UI_PX)
		}
	}
	x := B.text.x
	for r in runs[:B.n_runs] {
		left := B.text.x + B.text.w - x
		if left <= 0 {break}
		s := chrome_text_fit(text, r.s, left, UI_PX, set(r))
		col := g_theme[.Text_Primary] if r.strong else g_theme[.Text_Secondary]
		chrome_text(dl, s, x, base_y, UI_PX, col, set(r))
		x += chrome_text_w(text, s, UI_PX, set(r))
	}

	small_y := chrome_baseline(text, b.y, b.h, UI_SMALL_PX)
	if B.sw.w > 0 {
		if hov == .Switch {fc_rrect(dl, B.sw, g_theme[.Bg_Hover], R6())}
		fc_switch_draw(dl, B.sw_track, doc.find.show_context, hov == .Switch)
		if B.sw_tx >= 0 {chrome_text(dl, B.sw_label, B.sw_tx, small_y, UI_SMALL_PX, on_hover(hov == .Switch, g_theme[.Text_Primary] if hov == .Switch else g_theme[.Text_Secondary]))}
	}
	if B.link.w > 0 {
		chrome_text(dl, B.link_label, B.link_tx, small_y, UI_SMALL_PX, g_theme[.Accent_Text])
		if hov == .Show_All {
			lw := chrome_text_w(text, B.link_label, UI_SMALL_PX)
			rd.rect(dl, {pos = {B.link_tx, small_y + sx(2)}, size = {lw, hairline()}, color = g_theme[.Accent_Text]})
		}
	}
	if hov == .Close {fc_rrect(dl, B.close, g_theme[.Bg_Hover], R6())}
	ic := sx(16)
	icon_draw(dl, .Close, B.close.x + (B.close.w - ic) * 0.5, B.close.y + (B.close.h - ic) * 0.5, ic, on_hover(hov == .Close, g_theme[.Text_Secondary]))
}

// --- the card ------------------------------------------------------------------

@(private = "file")
R6 :: proc() -> f32 {return sx(6)}

@(private = "file")
fc_rrect :: proc(dl: ^rd.Draw_List, r: ui.Rect, col: [4]f32, radius: f32) {
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = col, radius = {radius, radius, radius, radius}})
}

// Is the selection the match find last stepped to? Then it is drawn as the
// CURRENT hit (main.odin's selection pass). Never in the filter view, whose
// selection is a different thing.
find_sel_is_current :: proc(doc: ^Document) -> bool {
	f := &doc.find
	if !f.active || doc_filtering(doc) || f.current < 0 || f.current >= len(f.matches) || f.current >= len(f.match_len) {return false}
	lo, hi := doc_sel_range(doc)
	return lo == f.matches[f.current] && hi == lo + f.match_len[f.current]
}

// The Options menu is the one open.
find_options_menu_open :: proc(app: ^App) -> bool {
	return app.menu.ctx && len(app.menu.ctx_items) > 0 && raw_data(app.menu.ctx_items) == raw_data(find_option_items)
}

// The card (and the band) at the frame's press, before every content handler
// (main.odin). A press anywhere in the card's box is the card's: on a control it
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
			if c := find_hit_cmd(V, h); c != .None {doc^ = frame_command(c, {}, app, window, text, srows)}
		}
		window.mouse_pressed = false
		window.mouse_down = false
		return
	}
	B := filter_band(d, text, W)
	if bh := ui.filter_band_hit(B.L, mx, my); bh != .None {
		if c := filter_band_cmd(bh); c != .None {doc^ = frame_command(c, {}, app, window, text, srows)}
		window.mouse_pressed = false
		window.mouse_down = false
	}
}

// The pointer over the card and the band: from the same producers as the press.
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
	B := filter_band(doc, text, W)
	if bh := ui.filter_band_hit(B.L, x, y); bh != .None {
		return .Arrow if bh == .Band else .Hand, true
	}
	return
}

// Can Previous / Next go anywhere? The draw dims the two buttons when not, and
// the tooltip says why (tooltip.odin): one predicate for both.
find_can_step :: proc(doc: ^Document, env: Find_Env) -> bool {
	return len(doc.find.matches) > 0 || (env.scope.on && env.count != "" && !env.danger)
}

// The card's paint. Drawn before the menus, so the Options menu lies over it.
find_card_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, doc: ^Document, window: ^plat.Window, w: f32) {
	if doc == nil || doc.kind != .Text || !doc.find.active {return}
	f := &doc.find
	env := find_env(app, doc)
	V := find_card(doc, text, w, env)
	if !V.shown {return}
	c := V.card
	R8 := sx(8)
	rad := [4]f32{R8, R8, R8, R8}
	// A floating surface (§19.1): a flat Lift under it, Bg_Raised, a 1 px ring.
	rd.rect(dl, {pos = {c.x, c.y + lift_px()}, size = {c.w, c.h}, color = g_theme[.Lift], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})

	mx, my := plat.window_cursor_client(window)
	hov := ui.find_card_hit(V.L, f32(mx), f32(my))
	if menu_is_active(app) && !find_options_menu_open(app) {hov = {}}

	// ONE focus at a time: with the filter LIST holding the keys, the list draws
	// the caret and the field must not.
	// ...and with a button or a chip of the card focused (Tab), neither field.
	field_keys := !find_list_has_keys(doc) && app.focus.region != .Find
	for row in 0 ..= (1 if f.replace_mode else 0) {
		box := V.field if row == 0 else V.r_field
		focused := field_keys && f.field == row
		danger := row == 0 && env.danger
		fc_rrect(dl, box, g_theme[.Bg_Sunk], R6())
		switch {
		case danger:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = g_theme[.Danger], radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		case focused:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = g_theme[.Accent], radius = {R6(), R6(), R6(), R6()}, stroke = max(1, sx(2))})
		case:
			rd.rect(dl, {pos = {box.x, box.y}, size = {box.w, box.h}, color = g_theme[.Border_Subtle], radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		}
		ic := V.icon if row == 0 else V.r_icon
		icon_draw(dl, .Search if row == 0 else .Replace, ic.x, ic.y, ic.w, g_theme[.Text_Muted])
		cf := find_field_of(doc, text, V, row)
		s := string(f.query[:]) if row == 0 else string(f.replace[:])
		if s == "" {
			ph := ("Show lines with…" if doc.filter else "Find") if row == 0 else "Replace with"
			chrome_text(dl, chrome_text_fit(text, ph, cf.w, UI_PX), cf.x, cf.ty, UI_PX, g_theme[.Text_Muted])
		}
		chrome_field_draw(dl, cf, s, UI_PX, g_theme[.Text_Bright], g_theme[.Selection_Doc], g_theme[.Caret], focused)
	}

	// The count (or the reason a pattern does not compile), right-aligned inside
	// the field: "the number you stare at while you type" sits where you type.
	if env.count != "" && V.count.w > 0 {
		s := chrome_text_fit(text, env.count, V.count.w, UI_SMALL_PX)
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
	btn(dl, V.close, .Close, hov.kind == .Close, false, g_theme[.Text_Secondary])

	// The chips: one per option that is ON (S2 = A), each with its ×.
	for k in 0 ..< V.n_chips {
		ch := V.chips[k]
		on_body := hov.kind == .Chip && hov.index == k
		fc_rrect(dl, ch.box, g_theme[.Accent_Wash], sx(4))
		if on_body {rd.rect(dl, {pos = {ch.box.x, ch.box.y}, size = {ch.box.w, ch.box.h}, color = g_theme[.Accent_Text], radius = {sx(4), sx(4), sx(4), sx(4)}, stroke = hairline()})}
		cy := chrome_baseline(text, ch.box.y, ch.box.h, UI_SMALL_PX)
		chrome_text(dl, V.chip_label[k], ch.tx, cy, UI_SMALL_PX, g_theme[.Accent_Text])
		if ch.x.w > 0 {
			if hov.kind == .Chip_X && hov.index == k {fc_rrect(dl, {ch.x.x + sx(2), ch.x.y + sx(3), ch.x.w - sx(5), ch.x.h - sx(6)}, g_theme[.Bg_Hover], sx(3))}
			xi := sx(12)
			icon_draw(dl, .Close, ch.x.x + (ch.x.w - xi) * 0.5 - sx(1), ch.x.y + (ch.x.h - xi) * 0.5, xi, on_hover(hov.kind == .Chip_X && hov.index == k, g_theme[.Accent_Text]))
		}
	}

	// Replace / Replace all: secondary buttons.
	labels := [2]string{"Replace", "Replace all"}
	for k in 0 ..< 2 {
		a := V.acts[k]
		if a.w <= 0 {continue}
		hk := ui.Find_Hit_Kind.Replace if k == 0 else .Replace_All
		fc_rrect(dl, a, g_theme[.Bg_Hover] if hov.kind == hk else g_theme[.Bg_Raised], R6())
		rd.rect(dl, {pos = {a.x, a.y}, size = {a.w, a.h}, color = g_theme[.Control_Border], radius = {R6(), R6(), R6(), R6()}, stroke = hairline()})
		lw := chrome_text_w(text, labels[k], UI_PX)
		chrome_text(dl, labels[k], f32(int(a.x + (a.w - lw) * 0.5 + 0.5)), chrome_baseline(text, a.y, a.h, UI_PX), UI_PX, on_hover(hov.kind == hk, g_theme[.Text_Primary]))
	}

	// The filter link (Ctrl+L): "Show only lines with this text", or the way back.
	{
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

// The card's box last frame, so the obstruction pass runs when it changes size
// (a chip, the replace row) and not on every frame.
g_find_card_seen: ui.Rect
