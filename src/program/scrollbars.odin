// Layer: program -- the overlay scrollbars and the Split divider: what they look
// like, and which of them a point is on (UI spec §8, §9.4; Hearth batch 9c).
//
// WHERE they are is ui's: ui.scrollbar_layout (the lane and the thumb) and
// ui.split_layout (the panes, the line, the hit band). main.odin's
// vscrollbar_geo / md_vscrollbar_geo / hscrollbar_geo feed the first with a
// lane and two fractions; md_split feeds the second. This file holds the rest:
//
//   - bar_at: THE ONE HIT-TEST. The press (frame loop), the pointer shape and
//     the hover colour (render_frame) all ask it, with the same lanes the
//     layouts were given, so a bar cannot be drawn hot where a press would
//     miss it;
//   - bar_thumb_quad / split_line_quad: the paint.
package main

import plat "src:platform"
import ui "src:ui"

SCROLLBAR_INSET_96 :: f32(3) // from the pane's edge to the thumb (spec §2.3)
SCROLLBAR_MIN_THUMB_96 :: f32(24)

scrollbar_metrics :: proc() -> ui.Scrollbar_Metrics {
	// `ends`: the run stops the same 3 px short of the title row and the footer
	// (H15), so the thumb never sits on the header's border.
	return {thumb = SCROLLBAR_TRACK_W, inset = sx(SCROLLBAR_INSET_96), min_thumb = sx(SCROLLBAR_MIN_THUMB_96), ends = sx(SCROLLBAR_INSET_96)}
}

split_metrics :: proc() -> ui.Split_Metrics {
	return {min_pane = sx(MD_PANE_MIN_96), hit = sx(MD_DIVIDER_W), line = hairline(), line_hot = 2 * hairline()}
}

// A vertical bar's lane: the 14 px at the pane's right `edge`, the height of
// the scrollbar track. The EDITOR's bar in Split gives the divider's band up
// (editor_scrollbar_hit_x), so the two never own one pixel.
vbar_lane :: proc(doc: ^Document, edge, winh: f32, editor: bool) -> ui.Rect {
	ty, th := scrollbar_track(doc, winh)
	lo, hi := edge - SCROLLBAR_W, edge
	if editor {lo, hi = editor_scrollbar_hit_x(doc, edge)}
	return {lo, ty, hi - lo, th}
}

// A vertical bar from its lane and two fractions, through the one producer.
// The legacy fields (x, track_*, thumb_*) are the same numbers under the names
// the drag code and the tests have always read.
vbar_make :: proc(doc: ^Document, edge, winh, size, frac: f32, editor: bool) -> (b: Vbar) {
	lane := vbar_lane(doc, edge, winh, editor)
	m := scrollbar_metrics()
	// The thumb is inset from the pane's edge -- or from the lane's own end when
	// that is nearer in (Split: the divider's 8 px band starts 4 px before the
	// edge, and a thumb 3 px from the edge would be drawn 1 px inside a band
	// that does not grab it; bartest found it).
	b.S = ui.scrollbar_layout({lane = lane, edge = min(edge, lane.x + lane.w + m.inset), size = size, frac = frac}, m)
	b.x = edge - SCROLLBAR_W
	b.track_y, b.track_h, b.thumb_y, b.thumb_h = b.track_lo, b.track_len, b.thumb_lo, b.thumb_len
	return
}

// The Split view's layout, or shown = false outside Split. The area is the
// content box: below the chrome, above the footer.
md_split :: proc(doc: ^Document, winw, winh, split_frac: f32, hot := false) -> ui.Split {
	if doc == nil || doc.kind != .Text || doc.md_mode != .Split {return {}}
	bot := winh - doc_bottom_bar_h(doc)
	return ui.split_layout({0, CHROME_TOP, winw, max(0, bot - CHROME_TOP)}, split_frac, hot, split_metrics())
}

Bar_Id :: enum u8 {
	None,
	V_Editor, // the editor's (or the grid's) vertical bar
	V_Preview, // the preview's, at the window edge
	Divider,
	H, // the horizontal bar
}

// Which bar is being dragged: written by the frame loop, read by the draw (the
// dragged colour, and the divider's 2 px line).
g_bar_drag: Bar_Id

// THE HIT-TEST. In the frame loop's order: the editor's bar, the preview's,
// the divider, the horizontal bar.
bar_at :: proc(doc: ^Document, t: ^plat.Text, W, H, split_frac, char_w, x, y: f32) -> Bar_Id {
	if doc == nil {return .None}
	er := doc_editor_right(doc, W, split_frac)
	// No bar where none is drawn: an empty buffer, the filter view. (The lane
	// would otherwise swallow last-column clicks.)
	shown := doc.pt.length > 0 && !doc.filter
	// In full Preview there is no editor pane: the one bar at the window edge is
	// the preview's.
	// D12: a bar the last frame did not draw (the document fits its pane) is not a
	// target either -- the latch render_frame wrote is the "was it drawn" answer,
	// the same one-frame staleness the press already runs on (g_vbar_editor).
	if shown && doc.md_mode != .Preview && g_vbar_editor.shown && ui.rect_hit(vbar_lane(doc, er, H, true), x, y) {return .V_Editor}
	if shown && doc.md_mode != .Off && g_vbar_preview.shown && ui.rect_hit(vbar_lane(doc, W, H, false), x, y) {return .V_Preview}
	if ui.split_hit(md_split(doc, W, H, split_frac), x, y) {return .Divider}
	if hb := hscrollbar_geo(doc, er, H, hscroll_model(doc, t, er, char_w)); hb.shown && ui.rect_hit(hb.lane, x, y) {return .H}
	return .None
}

// The bar the pointer is on now, for the hover colour: none under a menu, the
// palette, the sheet or a question, and none while another bar is dragged.
bar_hover :: proc(app: ^App, doc: ^Document, t: ^plat.Text, win: ^plat.Window, char_w: f32) -> Bar_Id {
	if g_bar_drag != .None {return g_bar_drag}
	if win == nil || menu_is_active(app) || app.palette.active || sheet_is_open(app) || question_active(app) || app.tab_drag || win.mouse_down {return .None}
	cx, cy := plat.window_cursor_client(win)
	if cx < 0 || cy < 0 {return .None}
	return bar_at(doc, t, f32(win.width), f32(win.height), app.settings.split_frac, char_w, f32(cx), f32(cy))
}

// The thumb's paint (spec §8): Scrollbar_Thumb; hover Text_Muted; dragged
// Text_Secondary. Rounded, no track under it.
bar_thumb_quad :: proc(S: ui.Scrollbar, id, hot: Bar_Id) -> plat.Quad {
	col := g_theme[.Scrollbar_Thumb]
	if hot == id {col = g_theme[.Text_Secondary] if g_bar_drag == id else g_theme[.Text_Muted]}
	r := S.radius
	return {pos = {S.thumb.x, S.thumb.y}, size = {S.thumb.w, S.thumb.h}, color = col, radius = {r, r, r, r}}
}

// The divider's line: 1 px Border_Subtle; hovered or dragged, 2 px Border_Strong.
split_line_quad :: proc(S: ui.Split, hot: bool) -> plat.Quad {
	return {pos = {S.line.x, S.line.y}, size = {S.line.w, S.line.h}, color = g_theme[.Border_Strong] if hot else g_theme[.Border_Subtle]}
}
