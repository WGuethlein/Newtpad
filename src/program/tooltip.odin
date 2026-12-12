// Layer: program -- tooltips (UI spec §2.2, §4.2, §4.4, §5, §12.1; Hearth batch 9b).
//
// A tooltip names a control that has no words of its own (an icon button), or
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

import "core:fmt"
import "core:time"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

TOOLTIP_DELAY_MS :: 500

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

// "Label (Chord)", or the label alone when the command has no chord now.
@(private = "file")
tip_with_chord :: proc(label: string, cmd: Command_Id) -> string {
	if ch := command_chord(cmd); ch != "" {return fmt.tprintf("%s (%s)", label, ch)}
	return label
}

// What a click on a footer cell does, in a few words. "" = no tooltip (a cell
// that does nothing on a click has nothing to say that its label does not).
footer_cell_tip :: proc(c: ^Footer_Cell) -> string {
	if c == nil {return ""}
	switch c.kind {
	case .Position:
		return tip_with_chord("Go to line", .Goto_Line)
	case .Type:
		return "Change the file type"
	case .Enc:
		return "Change the encoding"
	case .Eol:
		return "Change the line endings"
	case .Tab:
		return "Change the tab size"
	case .Zoom:
		return tip_with_chord("Back to 100 %", .Zoom_Reset)
	case .Md_View:
		return tip_with_chord("Markdown view", .Toggle_Preview)
	case .Table_View:
		return tip_with_chord("Table view", .Toggle_Table)
	case .Filter:
		return "Go to the list of lines"
	case .Following:
		return "Stop following the file"
	case .Field_Wrap:
		return tip_with_chord("One field per row", .Toggle_Field_Wrap)
	case .Saved, .Selection, .Info:
	}
	return ""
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
			// The full path (spec §4.4). An untitled tab has none, and its label
			// already says all there is.
			if d == nil || d.path == "" {return}
			return {{.Tab, v.slot}, v.card, d.path}, true
		case .Tab_Close:
			v := B.views[h.index]
			d := app.docs[v.slot]
			if d == nil {return}
			return {{.Tab_Close, v.slot}, v.parts.slot, "Not saved. Close tab" if d.modified else tip_with_chord("Close tab", .Tab_Close)}, true
		case .Search:
			return {{.Search, 0}, B.search, tip_with_chord("Search commands and tabs", .Palette_Open)}, true
		case .Menu_Button:
			return {{.Menu_Button, 0}, B.menu_btn, "Menu (Alt)"}, true
		case .Plus:
			return {{.Plus, 0}, B.plus, tip_with_chord("New tab", .Tab_New)}, true
		case .Overflow:
			return {{.Overflow, 0}, B.over, fmt.tprintf("%d more %s", B.hidden, "tab" if B.hidden == 1 else "tabs")}, true
		}
		return
	}
	if doc.kind != .Text {return}

	// The find card's count, when its box cut it (spec §12.1: a pattern's reason
	// is end-ellipsised, "full text in the tooltip").
	if doc.find.active {
		V := find_card(doc, t, W, find_env(app, doc))
		if V.shown && V.count.w > 0 && V.env.count != "" && ui.rect_hit(V.count, x, y) {
			if chrome_text_w(t, V.env.count, UI_SMALL_PX) > V.count.w {
				return {{.Find_Count, 0}, V.count, V.env.count}, true
			}
		}
		if ui.find_card_eats(V.L, x, y) {return}
	}

	F := doc_footer_layout(app, doc, t, W, H)
	if c, _ := footer_cell_at(&F, x, y); c != nil {
		if s := footer_cell_tip(c); s != "" {
			return {{.Footer_Cell, int(c.kind)}, c.o.box, s}, true
		}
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
	if left <= 0 {return 0, false}
	return left + 1, true
}

// Is the tooltip due?
tooltip_due :: proc(app: ^App) -> bool {
	s := &app.tip
	return s.id.kind != .None && !s.killed && time.duration_milliseconds(app_since(s.since)) >= TOOLTIP_DELAY_MS
}

Tooltip_View :: struct {
	using T: ui.Tooltip,
	tip:     Tip,
	label:   string, // the text AS DRAWN (ellipsised to T.text.w)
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

// The paint: Bg_Raised, a Border_Strong ring, radius 6, 12 px (spec §2.2). Drawn
// last, over everything.
tooltip_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, doc: ^Document, win: ^plat.Window) {
	if win == nil {return}
	V := tooltip_view(app, doc, text, win)
	if !V.shown {return}
	b := V.box
	R6 := sx(6)
	rad := [4]f32{R6, R6, R6, R6}
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})
	chrome_text(dl, V.label, V.text.x, chrome_baseline(text, b.y, b.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Primary])
}
