// Layer: program -- tooltips.
//
// A tooltip names a control that has no words of its own (an icon button), gives a
// control's key, or
// says the part of a label that did not fit (a tab's full path, a pattern error
// cut by the count's box). It shows after the pointer has rested on the control
// for TOOLTIP_DELAY_MS, and goes on a press, a key, the wheel, or when the
// pointer leaves. It takes no input and never moves the keyboard focus.
//
// ONE TARGET PRODUCER, tooltip_target: which control the pointer is on, the rect
// that control's own layout gave it (the ANCHOR) and the words. It reads the same
// producers the frame hit-tests with (title_bar, doc_footer_layout, find_card),
// so a tooltip cannot name a control the click would not reach.
// ONE GEOMETRY PRODUCER, ui.tooltip_layout: the box against the anchor.
// tooltip_view joins them; the draw and tooltiptest both read tooltip_view.
package main

import fmt "src:say"
import "core:time"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

TOOLTIP_DELAY_MS :: 500
// The tooltip appears over 50 ms, opacity only, and goes at once. With Windows' "show animations" off (g_motion false) it is there
// at once.
TOOLTIP_FADE_MS :: 50

// Windows' SPI_GETCLIENTAREAANIMATION, read once at start (main). A driven or
// headless instance keeps the default.
g_motion := true

Tip_Kind :: enum u8 {
	None,
	Tab, // index = the slot: the full path
	Tab_Close, // index = the slot
	Search,
	Menu_Button,
	Plus,
	Overflow,
	Footer_Cell, // index = the Footer_Kind
	Find_Count, // the count's text when its box cut it
	Find_Step, // index 0 = previous, 1 = next: what it does, or WHY it is disabled
	Find_Ctl, // another control of Find: index = its ui.Find_Hit_Kind and chip (find_tip_index)
	Find_Lines, // the filter bar's line text, when it is not whole
	Link, // index = Link_Tip.key: the address that a Ctrl+click opens (link_click.odin)
}

Tip_Id :: struct {
	kind:  Tip_Kind,
	index: int,
}

// What the pointer rests on, since when, and whether an input has dismissed it.
Tip_State :: struct {
	id:     Tip_Id,
	since:  time.Tick,
	killed: bool, // hidden by a press, a key or the wheel until the pointer moves to another control
}

Tip :: struct {
	id:     Tip_Id,
	anchor: ui.Rect,
	text:   string,
}

tooltip_metrics :: proc() -> ui.Tooltip_Metrics {
	return {h = sx(24), pad_x = sx(8), gap = sx(6), edge = sx(8)}
}

// The words of the controls that show only a picture. A screen reader gets the same ones
// (controls.odin).
TIP_CLOSE_TAB :: "Close tab"
TIP_SEARCH :: "Search commands and tabs"
TIP_NEW_TAB :: "New tab"
TIP_OPTIONS :: "Search options"
TIP_NEXT :: "Next match"
TIP_PREVIOUS :: "Previous match"
TIP_HIDE :: "Change this text"
TIP_HIDE_X :: "Show these lines again"
TIP_HIDE_MORE :: "Show all the hidden texts"

@(optimization_mode = "favor_size")
tip_more_tabs :: proc(n: int) -> string {return fmt.tprintf("%d more %s", n, "tab" if n == 1 else "tabs")}

// "Label (Chord)", or the label alone when the command has no chord now.
@(private = "file")
@(optimization_mode = "favor_size")
tip_with_chord :: proc(label: string, cmd: Command_Id) -> string {
	if ch := command_chord(cmd); ch != "" {return fmt.tprintf("%s (%s)", label, ch)}
	return label
}

// What a click on a footer cell does, in a few words. "" = no tooltip (a cell
// that does nothing on a click has nothing to say that its label does not).
@(optimization_mode = "favor_size")
footer_cell_tip :: proc(c: ^Footer_Cell) -> string {
	if c == nil {return ""}
	switch c.kind {
	case .Position:
		return tip_with_chord("Go to line", footer_tip_cmd(c.kind))
	case .Type:
		return "Change the file type"
	case .Enc:
		return "Change the encoding"
	case .Eol:
		return "Change the line endings"
	case .Tab:
		return "Change the tab size"
	case .Zoom:
		return tip_with_chord("Back to 100 %", footer_tip_cmd(c.kind))
	case .Md_View:
		return tip_with_chord("Markdown view", footer_tip_cmd(c.kind))
	case .Table_View:
		return tip_with_chord("Table view", footer_tip_cmd(c.kind))
	case .Message:
		return "Show what this is about"
	case .Following:
		return "Stop following the file"
	case .Field_Wrap:
		return tip_with_chord("One field per row", footer_tip_cmd(c.kind))
	case .Saved, .Selection, .Info:
	}
	return ""
}

// The command whose key footer_cell_tip names.
footer_tip_cmd :: proc(k: Footer_Kind) -> Command_Id {
	#partial switch k {
	case .Position:
		return .Goto_Line
	case .Zoom:
		return .Zoom_Reset
	case .Md_View:
		return .Toggle_Preview
	case .Table_View:
		return .Toggle_Table
	case .Field_Wrap:
		return .Toggle_Field_Wrap
	}
	return .None
}

// Previous and Next: what they do and their key; dimmed, why.
// find_can_step is the draw's own "is it dimmed" predicate.
@(optimization_mode = "favor_size")
find_step_tip :: proc(doc: ^Document, V: Find_Card_View, next: bool) -> string {
	if !find_can_step(doc, V.env) {
		if len(doc.find.query) == 0 {return "Type the text to find"}
		return V.env.count if search_bad_pattern(doc) else "No matches"
	}
	label := TIP_NEXT if next else TIP_PREVIOUS
	ch := command_chord(.Find_Step_Next)
	if ch == "" {return label}
	return fmt.tprintf("%s (%s%s)", label, "" if next else "Shift+", ch)
}

// The other controls of Find that have no words, or whose words do not say all: "" for
// one that needs none (a field, the link).
@(private = "file")
@(optimization_mode = "favor_size")
find_tip :: proc(doc: ^Document, t: ^plat.Text, V: Find_Card_View, h: ui.Find_Hit) -> (s: string, r: ui.Rect) {
	#partial switch h.kind {
	case .Options:
		return TIP_OPTIONS, V.options
	case .Close:
		return tip_with_chord(V.end_label if V.bar else "Close", .Find_Close), V.close
	case .Switch:
		return tip_with_chord(fmt.tprintf("Show %d lines above and below each match", FILTER_CONTEXT_LINES), .Filter_Context_Toggle), V.sw
	case .Chip:
		return TIP_OPTIONS, V.chips[h.index].box
	case .Chip_X:
		return tip_with_chord(fmt.tprintf("Turn off %s", V.chip_label[h.index]), V.chip_cmd[h.index]), V.chips[h.index].x
	case .Hide:
		// A label that is cut says all of it: two texts can begin the same.
		b := V.hides[h.index]
		if full := hide_label(doc.find.hide.texts[h.index]); chrome_text_w(t, full, UI_SMALL_PX) > b.x.x - b.tx {return full, b.box}
		return TIP_HIDE, b.box
	case .Hide_X:
		return TIP_HIDE_X, V.hides[h.index].x
	case .Hide_More:
		return TIP_HIDE_MORE, V.more.box
	case .Replace:
		if V.hide_typed {break}
		return tip_with_chord("Replace this match", .Find_Replace_One), V.acts[0]
	case .Replace_All:
		return tip_with_chord("Replace every match", .Find_Replace_All), V.acts[1]
	}
	return "", {}
}

// THE TARGET at a point. ok = false when the pointer is on nothing that has a
// tooltip, or when a surface that owns the window is up.
tooltip_target :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, x, y: f32) -> (tip: Tip, ok: bool) {
	if app == nil || win == nil || doc == nil {return}
	// A menu, the palette, the sheet or a question is over the controls; a drag
	// is a gesture in progress.
	if menu_is_active(app) || app.palette.active || sheet_is_open(app) || question_active(app) || app.tab_drag || win.mouse_down {return}
	W, H := f32(win.width), f32(win.height)
	if x < 0 || y < 0 || x >= W || y >= H {return}

	B := title_bar(app, win, t, W)
	if y < B.height {
		h := ui.title_hit(B.lay, x, y)
		#partial switch h.kind {
		case .Tab:
			v := B.views[h.index]
			d := app.docs[v.slot]
			// The full path. A text with no file has none: its whole name, and
			// that it is not the name of a file.
			if n := doc_text_name(d); n != "" {return {{.Tab, v.slot}, v.card, fmt.tprintf("“%s” is not saved in a file", n)}, true}
			if d == nil || d.path == "" {return}
			return {{.Tab, v.slot}, v.card, d.path}, true
		case .Tab_Close:
			v := B.views[h.index]
			d := app.docs[v.slot]
			if d == nil {return}
			return {{.Tab_Close, v.slot}, v.parts.slot, "Not saved. Close tab" if doc_unsaved(d) else tip_with_chord(TIP_CLOSE_TAB, .Tab_Close)}, true
		case .Search:
			return {{.Search, 0}, B.search, tip_with_chord(TIP_SEARCH, .Palette_Open)}, true
		case .Menu_Button:
			return {{.Menu_Button, 0}, B.menu_btn, "Menu (Alt)"}, true
		case .Plus:
			return {{.Plus, 0}, B.plus, tip_with_chord(TIP_NEW_TAB, .Tab_New)}, true
		case .Overflow:
			return {{.Overflow, 0}, B.over, tip_more_tabs(B.hidden)}, true
		}
		return
	}
	if doc.kind != .Text {return}

	// The find card's count, when its box cut it (spec: a pattern's reason
	// is end-ellipsized, "full text in the tooltip").
	if doc.find.active {
		V := find_card(doc, t, W, find_env(app, doc))
		if V.shown && V.count.w > 0 && V.env.count != "" && ui.rect_hit(V.count, x, y) {
			if chrome_text_w(t, V.env.count, UI_SMALL_PX) > V.count.w {
				return {{.Find_Count, 0}, V.count, V.env.count}, true
			}
		}
		if V.lines.w > 0 && ui.rect_hit(V.lines, x, y) && (V.lines_text != V.lines_full || find_lines_w(t, V.lines_text) > V.lines.w) {
			return {{.Find_Lines, 0}, V.lines, V.lines_full}, true
		}
		hit := ui.find_card_hit(V.L, x, y)
		if hit.kind == .Prev || hit.kind == .Next {
			return {{.Find_Step, 0 if hit.kind == .Prev else 1}, V.prev if hit.kind == .Prev else V.next, find_step_tip(doc, V, hit.kind == .Next)}, true
		}
		if s, r := find_tip(doc, t, V, hit); s != "" {
			return {{.Find_Ctl, int(hit.kind) * 8 + hit.index}, r, s}, true
		}
		if ui.find_card_eats(V.L, x, y) {return}
	}

	F := doc_footer_layout(app, doc, t, W, H)
	if c, _ := footer_cell_at(&F, x, y); c != nil {
		if s := footer_cell_tip(c); s != "" {
			return {{.Footer_Cell, int(c.kind)}, c.o.box, s}, true
		}
	}
	if l := &app.link_tip; l.n > 0 && ui.rect_hit(l.rect, x, y) {
		return {{.Link, l.key}, l.rect, string(l.buf[:l.n])}, true
	}
	return
}

// Input phase, once per frame: follow the pointer. `input` = a press, a key or
// the wheel arrived this frame (it hides the tooltip until the pointer goes to
// another control).
tooltip_update :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, input: bool) {
	cx, cy := title_pointer(win) // the live pointer (a headless test's override)
	tip, ok := tooltip_target(app, doc, t, win, f32(cx), f32(cy))
	s := &app.tip
	if !ok {
		s^ = {}
		return
	}
	if tip.id != s.id {
		s^ = {id = tip.id, since = app_now()}
	}
	if input {s.killed = true}
}

// Milliseconds until the tooltip is due, for the idle wait: a resting pointer
// sends no messages, so the frame that shows it has to be woken for.
tooltip_wait_ms :: proc(app: ^App) -> (int, bool) {
	s := &app.tip
	if s.id.kind == .None || s.killed {return 0, false}
	left := TOOLTIP_DELAY_MS - int(time.duration_milliseconds(app_since(s.since)))
	if left <= 0 {
		// Due, and still fading in: a frame every few ms until it is opaque.
		if tooltip_alpha(app) < 1 {return 8, true}
		return 0, false
	}
	return left + 1, true
}

// The tooltip's opacity now: 0 when it becomes due, 1 from TOOLTIP_FADE_MS later.
tooltip_alpha :: proc(app: ^App) -> f32 {
	if !g_motion {return 1}
	ms := f32(time.duration_milliseconds(app_since(app.tip.since))) - TOOLTIP_DELAY_MS
	return clamp(ms / TOOLTIP_FADE_MS, 0, 1)
}

// Is the tooltip due?
tooltip_due :: proc(app: ^App) -> bool {
	s := &app.tip
	return s.id.kind != .None && !s.killed && time.duration_milliseconds(app_since(s.since)) >= TOOLTIP_DELAY_MS
}

Tooltip_View :: struct {
	using T: ui.Tooltip,
	tip:     Tip,
	label:   string, // the text AS DRAWN (ellipsized to T.text.w)
}

// THE TOOLTIP, for this frame: the target under the pointer if it is still the
// one the timer ran for, and its box. shown = false otherwise.
tooltip_view :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window) -> (V: Tooltip_View) {
	if !tooltip_due(app) {return}
	cx, cy := title_pointer(win)
	return tooltip_view_at(app, doc, t, win, f32(cx), f32(cy))
}

// tooltip_view with the pointer given (tooltiptest walks it over the controls).
tooltip_view_at :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, x, y: f32) -> (V: Tooltip_View) {
	tip, ok := tooltip_target(app, doc, t, win, x, y)
	if !ok || tip.id != app.tip.id {return}
	V.tip = tip
	// A tab's path keeps both ends (the folder's start and the file name).
	how := Fit_Mode.Middle if tip.id.kind == .Tab else Fit_Mode.End
	tw := chrome_text_w(t, tip.text, UI_SMALL_PX)
	V.T = ui.tooltip_layout({win = {0, 0, f32(win.width), f32(win.height)}, anchor = tip.anchor, text_w = tw}, tooltip_metrics())
	if !V.shown {return}
	V.label = chrome_text_fit(t, tip.text, V.text.w, UI_SMALL_PX, .UI, how)
	return
}

// The paint: Bg_Raised, a Border_Strong ring, radius 6, 12 px. Drawn
// last, over everything.
tooltip_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, doc: ^Document, win: ^plat.Window) {
	if win == nil {return}
	V := tooltip_view(app, doc, text, win)
	if !V.shown {return}
	b := V.box
	R6 := sx(6)
	rad := [4]f32{R6, R6, R6, R6}
	// Opacity only: the box and the words fade in together; nothing
	// moves or grows.
	a := tooltip_alpha(app)
	fade :: proc(c: [4]f32, a: f32) -> [4]f32 {return {c.r, c.g, c.b, c.a * a}}
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = fade(g_theme[.Bg_Raised], a), radius = rad})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = fade(g_theme[.Border_Strong], a), radius = rad, stroke = float_border()})
	chrome_text(dl, V.label, V.text.x, chrome_baseline(text, b.y, b.h, UI_SMALL_PX), UI_SMALL_PX, fade(g_theme[.Text_Primary], a))
}
