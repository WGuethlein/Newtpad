// Layer: program — the undo history panel: every recorded state, with the
// ability to jump to one, the way Photoshop's History palette works rather than
// only stepping with Ctrl+Z.
//
// The buffer already made this cheap: doc.undo holds cloned piece trees, so
// every past state is already materialized and a jump is a walk of tree swaps,
// not a re-application of edits. See doc_history_goto.
package main

import fmt "src:say"
import plat "src:platform"
import rd "src:renderer"

HISTORY_ROW_96 :: f32(22)
HISTORY_W_96 :: f32(300)
HISTORY_ROW := HISTORY_ROW_96
HISTORY_W := HISTORY_W_96

History_State :: struct {
	open: bool,
	sel:  int, // highlighted row
	// First visible row. A stored scroll offset, not derived from `sel`:
	// centering on the selection would make the list chase the pointer, since
	// hovering sets the selection. It moves only when the selection would
	// otherwise leave the view.
	top:  int,
	rows: int, // rows drawn last frame; hit-testing needs the same number
}

history_open :: proc(app: ^App) {
	d := app_active(app)
	app.history.open = true
	app.history.sel = doc_history_current(d) if d != nil else 0
	app.history.top = 0 // draw clamps this to bring the selection into view
	app.history.rows = 0
}

history_close :: proc(app: ^App) {app.history.open = false}

history_move :: proc(app: ^App, delta: int) {
	d := app_active(app)
	if d == nil {return}
	app.history.sel = clamp(app.history.sel + delta, 0, doc_history_len(d) - 1)
}

// Jump the document to the highlighted state. The panel stays open so you can
// keep scrubbing, which is the point of having a list rather than a stack.
@(optimization_mode = "favor_size")
history_activate :: proc(app: ^App) {
	d := app_active(app)
	if d == nil {return}
	// Clamp as well as re-seating on tab switch: this index belongs to whatever
	// document is active now, and jumping to a row that document does not have is
	// how the panel used to rewrite the wrong buffer.
	n := doc_history_len(d)
	if n == 0 {return}
	doc_history_goto(d, clamp(app.history.sel, 0, n - 1))
}

// Move the highlight to the row under the pointer. Uses the live cursor, not
// win.mouse_y: WM_MOUSEMOVE only records a position while a button is held, so
// the stored one is wherever the last click landed.
history_hover_update :: proc(app: ^App, win: ^plat.Window, width: f32) {
	if !app.history.open {return}
	cx, cy := plat.window_cursor_client(win)
	if r := history_row_at(app, f32(cx), f32(cy), width); r >= 0 {
		app.history.sel = r
	}
}

// History index at client (x, y), or -1. Accounts for the scroll offset: the
// row drawn k places down is entry top+k, not entry k.
@(optimization_mode = "favor_size")
history_row_at :: proc(app: ^App, mx, my, width: f32) -> int {
	d := app_active(app)
	if d == nil || !app.history.open {return -1}
	x0 := width - HISTORY_W - SCROLLBAR_W
	if mx < x0 || mx >= width - SCROLLBAR_W {return -1}
	y := CONTENT_TOP + wait_row_h(d) + sx(28)
	// Reject above the first row explicitly: integer division truncates toward
	// zero, so a small negative offset yields row 0 rather than -1.
	if my < y {return -1}
	k := int((my - y) / HISTORY_ROW)
	if k < 0 || k >= app.history.rows {return -1}
	i := app.history.top + k
	if i < 0 || i >= doc_history_len(d) {return -1}
	return i
}

history_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, width, height: f32) {
	d := app_active(app)
	if d == nil {return}
	n := doc_history_len(d)
	cur := doc_history_current(d)

	x0 := width - HISTORY_W - SCROLLBAR_W
	y0 := CONTENT_TOP + wait_row_h(d)
	// Clamp to the window: the panel is a client-space quad, not a popup, so a
	// long history must scroll rather than run off the bottom.
	max_rows := max(1, int((height - y0 - sx(36)) / HISTORY_ROW))
	// Scroll the minimum needed to keep the selection visible. Recentering on it
	// every frame would drag the list under the pointer while hovering.
	if app.history.sel < app.history.top {app.history.top = app.history.sel}
	if app.history.sel >= app.history.top + max_rows {app.history.top = app.history.sel - max_rows + 1}
	app.history.top = clamp(app.history.top, 0, max(0, n - max_rows))
	first := app.history.top
	shown := min(max_rows, n - first)
	app.history.rows = shown // hit-testing must use the count actually drawn
	// Height must include the hint line at the bottom, or it draws past the
	// panel and onto the document.
	hint_h := sx(22)
	h := sx(28) + f32(shown) * HISTORY_ROW + hint_h

	// A floating surface: raised, with a flat Lift.
	R12, R6 := sx(12), sx(6)
	rad := [4]f32{R12, R12, R12, R12}
	rd.rect(dl, {pos = {x0, y0 + lift_px()}, size = {HISTORY_W, h}, color = g_theme[.Lift], radius = rad})
	rd.rect(dl, {pos = {x0, y0}, size = {HISTORY_W, h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {x0, y0}, size = {HISTORY_W, h}, color = g_theme[.Border_Strong], radius = rad, stroke = float_border()})
	chrome_text(dl, "Undo history", x0 + sx(12), y0 + sx(19), UI_PX, g_theme[.Text_Primary], .UI_Semibold)
	if n > max_rows {
		// Right-aligned on its measured width.
		cnt := fmt.tprintf("%d of %d", app.history.sel + 1, n)
		chrome_text(dl, cnt, f32(int(x0 + HISTORY_W - sx(12) - chrome_text_w(t, cnt, UI_SMALL_PX))), y0 + sx(19), UI_SMALL_PX, g_theme[.Text_Muted])
	}

	y := y0 + sx(28)
	for i in first ..< first + shown {
		if i == app.history.sel {
			rd.rect(dl, {pos = {x0 + R6, y}, size = {HISTORY_W - 2 * R6, HISTORY_ROW}, color = g_theme[.Selection_List], radius = {R6, R6, R6, R6}})
		}
		// States after the current one are the redo stack: reachable, but not
		// where the document is. Dim them so the present is obvious.
		col := g_theme[.Text_Primary]
		if i > cur {col = g_theme[.Text_Muted]}
		if i == cur {col = g_theme[.Accent_Text]} // where the document is: state, so the accent
		col = on_hover(i == app.history.sel, col) // the selected row's fill is Highlight in high contrast
		// The marker in its own column (it was two monospace cells of "▸ " or
		// "  "), so the labels line up whether or not a row carries it.
		by := chrome_baseline(t, y, HISTORY_ROW, UI_SMALL_PX)
		if i == cur {chrome_text(dl, "▸", x0 + sx(10), by, UI_SMALL_PX, col)}
		chrome_text(dl, chrome_text_fit(t, doc_history_label(d, i), HISTORY_W - sx(34), UI_SMALL_PX), x0 + sx(24), by, UI_SMALL_PX, col)
		y += HISTORY_ROW
	}
	// Inside the panel: y is now the bottom of the last row, and the box was
	// sized with hint_h to spare.
	chrome_text(dl, "Enter goes to that state  ·  Esc closes", x0 + sx(12), y0 + h - sx(8), UI_SMALL_PX, g_theme[.Text_Muted])
}
