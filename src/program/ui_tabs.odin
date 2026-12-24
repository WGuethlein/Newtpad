// Layer: program — the title bar:
//
//   12 · mark · 6 · [File][Edit][View]… · │ · [tab][tab]…[+N ▾] · + · drag · search · [–][□][×]
//
// The OS frame is removed (see window.odin); this row IS the title bar. Its
// geometry comes from ONE producer, ui.title_bar_layout, through `title_bar`
// below, and everything here reads that: the draw, the client hit-test, the
// hover, the reorder, the menu dropdown's anchor, the driver's `layout` dump --
// and, through `title_publish`, the platform's WM_NCHITTEST, which answers
// HTCLIENT exactly over the rects the draw paints as controls and HTCAPTION over
// every other pixel of the row (the mark, the gaps, the divider, the drag area).
//
// Before batch 3 the row was three geometries -- `tabs_layout`, the menu bar's
// `menu_title_rect` and one `win.tabs_right` x for the hit-test -- each correct
// alone and wrong at their seams often enough to fill the project notes. One x cannot
// describe a row whose drag holes sit BETWEEN controls, which is what putting
// File / Edit / View in the tab row makes it.
package main

import fmt "src:say"
import "core:unicode/utf8"
import plat "src:platform"
import rd "src:renderer"
import "src:ui"

// 96-DPI design values, the UI design. Scaled through sx() (whole pixels) when the
// metrics are built, so nothing here needs a live global per value.
TITLE_PAD_L_96 :: f32(12)
MARK_96 :: f32(16)
MARK_GAP_96 :: f32(6)
MENU_TITLE_H_96 :: f32(26)
MENU_TITLE_PAD_96 :: f32(8)
MENU_TITLE_RADIUS_96 :: f32(6)
MENU_ROW_PAD_96 :: f32(8)
MENU_BTN_96 :: f32(28) // ☰, when the titles fold (narrow rule step 4)
DIVIDER_ML_96 :: f32(6)
DIVIDER_MR_96 :: f32(10)
DIVIDER_H_96 :: f32(16)
TAB_H_96 :: f32(30) // the card, inside the 40 px row: 5 above and below
TAB_MIN_W_96 :: f32(96)
TAB_MAX_W_96 :: f32(280) // while the row has room for it
TAB_GAP_96 :: f32(4)
TAB_PAD_L_96 :: f32(12)
TAB_PAD_R_96 :: f32(4)
TAB_SLOT_96 :: f32(22) // the close slot; the dirty dot sits in it
TAB_SLOT_GAP_96 :: f32(6)
TAB_CLOSE_W_96 :: f32(24) // the close HIT area, the card's full height
TAB_DOT_96 :: f32(7)
TAB_RADIUS_96 :: f32(8)
OVER_H_96 :: f32(26)
OVER_PAD_96 :: f32(6)
OVER_CHEV_96 :: f32(12)
OVER_CHEV_GAP_96 :: f32(2)
PLUS_W_96 :: f32(28)
PLUS_ML_96 :: f32(2)
DRAG_MIN_96 :: f32(40) // the drag area never goes below this ...
DRAG_MIN_FLOOR_96 :: f32(24) // ... until the mark drops
SEARCH_W_96 :: f32(32)
SEARCH_H_96 :: f32(28)
SEARCH_MR_96 :: f32(4)
TITLE_ICON_96 :: f32(16) // ☰, +, search
TAB_CLOSE_ICON_96 :: f32(12) // × in the slot
CAPTION_GLYPH_96 :: f32(10)
// The drag distance that makes a held tab a reorder.
TAB_DRAG_THRESHOLD_96 :: f32(4)

// The keyboard focus ring: 2px in Focus_Ring, 2px outside the element, its
// radius + 2 (the UI design; the offset was 1px until Hearth batch 9b). "One
// implementation, everywhere… drawn as one SDF instance with an annular
// parameter". It was four edge quads until Hearth batch 1 added Quad.stroke; it
// is that one instance now. focus_ring_rect (focus.odin) is its geometry.
//
// Drawn OUTSIDE the element, so it never eats into the
// element's own content box and cannot shift what is inside it.
// `bound_lo`/`bound_hi` clamp the ring vertically to the surface it sits in.
//
// It is drawn OUTSIDE the element, so an element flush against its container's
// edge pushes the ring past it -- which is exactly what shipped in v0.22.0: the
// tab was 36 tall starting 4px down a 40px rail, so the ring's bottom edge
// landed at y=43 and drew a bar across the menu bar below. The owner saw it and
// took it for a highlighting bug, which is a fair reading of an accent line
// appearing where nothing was focused.
focus_ring_draw :: proc(dl: ^rd.Draw_List, x, y, w, h, radius: f32, bound_lo: f32 = 0, bound_hi: f32 = 1e9) {
	r, t, rad, ok := focus_ring_rect(x, y, w, h, radius, bound_lo, bound_hi)
	if !ok {return}
	// ONE instance since Hearth batch 1: the rect pipeline's stroke term draws
	// the ring, where it used to take four edge quads.
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Focus_Ring], radius = {rad, rad, rad, rad}, stroke = t})
}

// The row's sizes at this window's DPI. The caption buttons' width is the
// PLATFORM's (window_caption_btn_w): it hit-tests them itself, before the
// program has drawn anything, so the layout must use its number, not a copy.
title_metrics :: proc(win: ^plat.Window) -> ui.Title_Metrics {
	return {
		row_h          = TAB_STRIP_H,
		menu_row_h     = MENU_BAR_H,
		pad_l          = sx(TITLE_PAD_L_96),
		mark           = sx(MARK_96),
		mark_gap       = sx(MARK_GAP_96),
		title_h        = sx(MENU_TITLE_H_96),
		title_pad      = sx(MENU_TITLE_PAD_96),
		own_pad        = sx(MENU_ROW_PAD_96),
		menu_btn       = sx(MENU_BTN_96),
		div_ml         = sx(DIVIDER_ML_96),
		div_mr         = sx(DIVIDER_MR_96),
		div_w          = hairline(),
		div_h          = sx(DIVIDER_H_96),
		tab_h          = sx(TAB_H_96),
		tab_min        = sx(TAB_MIN_W_96),
		tab_max        = sx(TAB_MAX_W_96),
		tab_gap        = sx(TAB_GAP_96),
		tab            = {pad_l = sx(TAB_PAD_L_96), pad_r = sx(TAB_PAD_R_96), slot = sx(TAB_SLOT_96), slot_gap = sx(TAB_SLOT_GAP_96), close_w = sx(TAB_CLOSE_W_96), dot = sx(TAB_DOT_96)},
		over_h         = sx(OVER_H_96),
		over_pad       = sx(OVER_PAD_96),
		over_chev      = sx(OVER_CHEV_96),
		over_chev_gap  = sx(OVER_CHEV_GAP_96),
		plus           = sx(PLUS_W_96),
		plus_ml        = sx(PLUS_ML_96),
		drag_min       = sx(DRAG_MIN_96),
		drag_min_floor = sx(DRAG_MIN_FLOOR_96),
		search_w       = sx(SEARCH_W_96),
		search_h       = sx(SEARCH_H_96),
		search_mr      = sx(SEARCH_MR_96),
		cap_w          = f32(plat.window_caption_btn_w(win)) if win != nil else f32(plat.caption_btn_w_at(u32(UI_SCALE * 96 + 0.5))),
	}
}

// One shown tab, with what program adds to the ui layout: which document, and
// its label fitted to the label box (middle ellipsis) and measured.
Tab_View :: struct {
	slot:  int, // index into app.docs
	card:  ui.Rect,
	parts: ui.Tab_Parts,
	title: string, // the label AS DRAWN
	tx:    f32, // its origin
	tw:    f32, // its measured width
	rest:  string, // ...and as drawn while nothing is in the close slot (tabs_draw)
}

Title_Bar :: struct {
	using lay: ui.Title_Layout,
	views:     []Tab_View, // L.tabs, with their documents and labels
}

// THE row, for this frame. Produced fresh per call (a handful of arithmetic and
// cached measurements per tab) rather than cached: a cache would need
// invalidating on open, close, reorder, rename, resize, DPI change and the
// setting -- seven chances to be stale for nothing measurable.
@(optimization_mode = "favor_size")
title_bar :: proc(app: ^App, win: ^plat.Window, t: ^plat.Text, width: f32) -> (B: Title_Bar) {
	n := 0
	for d in app.docs {if d != nil {n += 1}}
	slots := make([]int, n, context.temp_allocator)
	labels := make([]string, n, context.temp_allocator)
	active := -1
	k := 0
	for d, s in app.docs {
		if d == nil {continue}
		slots[k] = s
		if s == app.active {active = k}
		k += 1
	}
	tab_labels(app, slots, labels)
	titles := make([]string, len(menus), context.temp_allocator)
	for m, i in menus {titles[i] = m.title}
	in_ := ui.Title_In {
		width  = width,
		mode   = .Own_Row if MENU_ROW_SHOWN else .Merged,
		titles = titles,
		tabs   = labels,
		active = active,
		hold   = tab_hold_now(app, width, n),
	}
	buf := make([]ui.Title_Tab, min(n, ui.TITLE_TABS_MAX), context.temp_allocator)
	B.lay = ui.title_bar_layout(in_, title_metrics(win), ui.Metrics{measure = chrome_measure, measure_ctx = t}, buf)
	B.views = make([]Tab_View, len(B.lay.tabs), context.temp_allocator)
	for tt, i in B.lay.tabs {
		v := &B.views[i]
		v.slot, v.card, v.parts = slots[tt.index], tt.card, tt.parts
		// Elide the MIDDLE, not the end: `the project notes` cut at the
		// end loses the extension -- the part that says what the file IS -- and
		// leaves a run of tabs whose visible halves are identical.
		// The first words of a text have no extension: they lose their end.
		how := Fit_Mode.End if doc_text_name(app.docs[v.slot]) != "" else Fit_Mode.Middle
		v.title = chrome_text_fit(t, labels[tt.index], tt.parts.label.w, UI_PX, .UI, how)
		v.rest = v.title
		if v.title != labels[tt.index] {v.rest = chrome_text_fit(t, labels[tt.index], tt.parts.rest.w, UI_PX, .UI, how)}
		v.tx = tt.parts.label.x
		v.tw = chrome_text_w(t, v.title, UI_PX)
	}
	return
}

#assert(ui.TITLE_CONTROLS_MAX <= plat.CAPTION_CONTROLS_MAX)

// Hand the row to the platform's WM_NCHITTEST: the title area's height, the
// caption-button row's height, and every HTCLIENT rect. Called wherever the row
// is drawn (render_frame, which also runs inside on_resize's WM_SIZE) and from
// metrics_recompute on a DPI change -- so the hit-test never answers from a
// layout the screen is not showing. The ONLY writer of these fields.
title_publish :: proc(win: ^plat.Window, B: Title_Bar) {
	if win == nil {return}
	buf: [ui.TITLE_CONTROLS_MAX]ui.Rect
	n := ui.title_controls(B.lay, buf[:])
	for i in 0 ..< n {
		r := buf[i]
		// Whole pixels already (the layout snaps), so this is exact, not rounded.
		win.caption_controls[i] = {i32(r.x), i32(r.y), i32(r.x + r.w), i32(r.y + r.h)}
	}
	win.caption_count = i32(n)
	win.caption_row_h = i32(B.row.h)
	win.titlebar_h = i32(B.height)
}

// The display index a pointer x falls on, for the reorder: the shown tab whose
// card it is over, or the nearest one at either end. Over a gap, the tab to its
// right. Returns an index into B.views.
title_tab_index_at :: proc(B: Title_Bar, mx: f32) -> int {
	if len(B.views) == 0 {return -1}
	for v, i in B.views {
		if mx < v.card.x + v.card.w {return i}
	}
	return len(B.views) - 1
}

// The widths of the row while tabs are closed one after another with the mouse
// (ui.Title_Hold). It ends when the pointer leaves the row, or anything else changes it.
Tab_Hold :: struct {
	ws:    [ui.TITLE_TABS_MAX]f32,
	n:     int, // how many of them; 0: nothing is held
	of:    int, // the tabs there are
	width: f32, // the window's
	scale: f32,
	taken: bit_set[ui.Title_Step],
}

tab_hold_now :: proc(app: ^App, width: f32, tabs: int) -> ui.Title_Hold {
	h := &app.tab_hold
	if h.n == 0 || h.of != tabs || h.width != width || h.scale != UI_SCALE || app.tab_drag_moved {return {}}
	return {ws = h.ws[:h.n], taken = h.taken}
}

// The tab at `at` of the row `B` was closed with a click. The last one of the row leaves
// nothing to come under the pointer, so the row is laid out anew.
@(private = "file")
tab_hold_closed :: proc(app: ^App, B: Title_Bar, at: int, width: f32) {
	h := &app.tab_hold
	h.n = 0
	if B.hidden == 0 && at == len(B.views) - 1 {return}
	for v, i in B.views {
		if i == at + 1 {continue} // it has the width of the closed one now
		h.ws[h.n] = v.card.w
		h.n += 1
	}
	h.of, h.width, h.scale, h.taken = len(B.views) + B.hidden - 1, width, UI_SCALE, B.taken
}

// Every frame: the pointer is somewhere else, so the tabs may take their room.
tab_hold_settle :: proc(app: ^App, win: ^plat.Window) {
	if app.tab_hold.n == 0 {return}
	if x, y := title_pointer(win); x < 0 || y < 0 || f32(y) >= TAB_STRIP_H || x >= win.width {app.tab_hold.n = 0}
}

// Handle a press on the title area during the input phase: the tabs, "+N", +
// and search. (The menu titles, ☰ and the own menu row are menu_hit_test's,
// which runs first.) Returns true when it consumed the press.
//
// In a real window a press on the drag area, the mark or a gap never reaches
// here -- WM_NCHITTEST made it HTCAPTION and Windows took it. A headless or
// driven press can: it is consumed and does nothing, as before.
tabs_hit_test :: proc(app: ^App, win: ^plat.Window, t: ^plat.Text) -> bool {
	if !(win.mouse_pressed || win.mouse_middle_pressed || win.mouse_right_pressed) {return false}
	B := title_bar(app, win, t, f32(win.width))
	mx, my := f32(win.mouse_x), f32(win.mouse_y)
	if my < 0 || my >= B.height {return false}
	h := ui.title_hit(B.lay, mx, my)

	// RIGHT-CLICK: the tab's own context menu, handled before everything below so
	// a right press can never fall through to activate, close or start a drag.
	//
	// IT ACTIVATES THE TAB IT OPENS ON, at the owner's request after using it: *"if you
	// right click a different, non-active tab i think it should swap to that tab
	// as a visual queue"*. The menu's TARGET still names the document by gen
	// (menu_target_tab), so the four commands stay honest about which tab they act
	// on if it is closed and another lands in its slot before the pick.
	if win.mouse_right_pressed {
		win.mouse_right_pressed = false
		if h.kind == .Tab || h.kind == .Tab_Close {
			v := B.views[h.index]
			app_activate(app, v.slot)
			menu_open_tab_ctx(app, v.card.x, v.slot)
		}
		// Anywhere else in the title area: nothing to target, but consumed, so a
		// right press up here never reaches the document.
		return true
	}

	#partial switch h.kind {
	case .Overflow:
		// Opens the palette, which lists every tab whether or not the row has room
		// to show it (the UI design: today's tabs.overflow behavior).
		if win.mouse_pressed {palette_open(app)}
	case .Search:
		// The row's search button. It replaced the bar's
		// "Commands Ctrl+P" item and the rail's `>_`; Ctrl+P and View > Search
		// commands still reach the same palette.
		if win.mouse_pressed {palette_open(app)}
	case .Plus:
		if win.mouse_pressed {app_new_scratch(app)} // app_add appends after the last live tab
	case .Tab, .Tab_Close:
		v := B.views[h.index]
		gen := app.docs[v.slot].gen
		if win.mouse_middle_pressed || h.kind == .Tab_Close {
			request_close_tab(app, v.slot, win)
			if v.slot >= len(app.docs) || app.docs[v.slot] == nil || app.docs[v.slot].gen != gen {tab_hold_closed(app, B, h.index, f32(win.width))}
		} else {
			app_activate(app, v.slot)
			// Begin a reorder: keep the button "held" so a drag can follow. A plain
			// click just activates and ends the drag on release (no swap).
			app.tab_drag = true
			app.tab_drag_slot = v.slot
			app.tab_drag_x0, app.tab_drag_y0 = win.mouse_x, win.mouse_y
			app.tab_drag_moved = false
		}
	}
	win.mouse_pressed = false
	win.mouse_middle_pressed = false
	if !app.tab_drag {win.mouse_down = false} // a tab drag needs the held state
	return true
}

// Reorder the dragged tab as the pointer moves along the row. Called each frame
// while the drag is held. The tab bubbles past its neighbors (adjacent swaps),
// so the card follows the cursor -- no floating render needed.
//
// Only SHOWN tabs are reorder targets: a tab behind "+N" has no card to drop
// beside. The index comes from the same title_bar the row is drawn with.
tabs_drag_update :: proc(app: ^App, win: ^plat.Window, t: ^plat.Text) {
	if f32(win.mouse_y) < 0 {return}
	if !app.tab_drag_moved {
		dx := abs(f32(win.mouse_x - app.tab_drag_x0))
		dy := abs(f32(win.mouse_y - app.tab_drag_y0))
		if max(dx, dy) < sx(TAB_DRAG_THRESHOLD_96) {return}
		app.tab_drag_moved = true
	}
	B := title_bar(app, win, t, f32(win.width))
	di := -1
	for v, i in B.views {
		if v.slot == app.tab_drag_slot {di = i;break}
	}
	if di < 0 || len(B.views) < 2 {return}
	target := title_tab_index_at(B, f32(win.mouse_x))
	if target < 0 {return}
	// A slot is a POSITION: app_swap_tabs moves the documents, the slots stay
	// put, so the dragged document follows into the neighbor's slot. Shown tabs
	// are in display order but need not be ADJACENT slots (the active tab can
	// stand in the last shown slot with tabs hidden before it), so the swap walks
	// shown neighbors, not slot + 1.
	for di < target {
		app_swap_tabs(app, B.views[di].slot, B.views[di + 1].slot)
		app.tab_drag_slot = B.views[di + 1].slot
		di += 1
	}
	for di > target {
		app_swap_tabs(app, B.views[di].slot, B.views[di - 1].slot)
		app.tab_drag_slot = B.views[di - 1].slot
		di -= 1
	}
}

// --- tearing a tab off into its own window ---------------------------------
//
// Does releasing here tear the tab off? Two ways, and the second was added after
// live use.
//
// v0.41.0 shipped with ONLY "the pointer left the window", which was the option
// chosen at scoping over "drag below the strip by a clear margin". In use it is
// the wrong one: *"if you drag the tab into the viewport it doesn't open a new
// tab"*. Dragging a tab down into the document is what every
// browser treats as a tear-off, and on a maximized window there is barely anywhere
// to go that IS outside. Both rules are live now -- the window one still catches a
// drag onto another monitor.
//
// On release rather than live, and that is a real difference from Chrome: a
// window cannot be created and dragged mid-gesture here, so the tab stays in the
// strip until the button comes up. Dropping it back on the strip is therefore an
// ordinary reorder, which is the whole of the "changed my mind" story.
//
// The client-coordinate test survives mouse CAPTURE, which is what makes it work
// at all: SetCapture on mouse-down (platform/window.odin) keeps WM_MOUSEMOVE
// arriving after the pointer leaves, and a point outside reads as negative or as
// past the edge. Both are caught here.
tabs_drag_outside :: proc(win: ^plat.Window) -> bool {
	if win == nil || win.hwnd == nil {return false} // headless: no window to leave
	return tabs_pointer_detaches(win.mouse_x, win.mouse_y, win.width, win.height)
}

// How far below the title area the pointer must go before a drag means "tear
// off" rather than "reorder": the UI design, "more than 24 px below the row". It
// was one tab's height (30) below the 40 px rail; the spec's number is the
// same idea, and measured from the bottom of the whole title area so an own
// menu row counts as part of the row a tab is dropped back onto.
TAB_TEAR_DROP_96 :: f32(24)

// The geometry, split out so a test can reach it: tabs_drag_outside needs a real
// hwnd (a headless Window has no client area to leave and must never report that
// the pointer left it), and the arithmetic is the part worth pinning.
//
// Half-open on the window edges, matching every other hit-test in the tree: the
// pixel at `width` is the first one outside.
tabs_pointer_detaches :: proc(mx, my, w, h: i32) -> bool {
	if mx < 0 || my < 0 || mx >= w || my >= h {return true} // left the window
	return f32(my) > CHROME_TOP + sx(TAB_TEAR_DROP_96) // dropped into the document
}

// May this tab be torn off? ANY TAB, dirty or untitled, with one exception.
//
// It was saved-and-unmodified-only when the tear-off shipped in v0.40.0, on the
// reasoning that a torn-off window is a second process and therefore not the
// primary instance, so handing it unsaved work would move that work somewhere with
// no crash protection. The owner, from live use: *"i can only drag tabs that don't have
// edits, you should be able to drag all tabs."* He is right, and the restriction
// was solving the problem the wrong way round -- the answer is to give the new
// window a backup store of its own (session_dir), not to refuse the gesture.
// Unsaved bytes now travel with the tab (handover_write).
//
// THE ONE EXCEPTION is a dirty buffer past BACKUP_MAX. The handover is a full
// in-memory copy plus a full write on the main thread, which is the same operation
// session_save already refuses at that size for a measured reason: at multi-GB it
// is a multi-second freeze and a real OOM risk. Such a buffer is already excluded
// from crash backups and the status bar already says so; this is the same limit
// reached by the same argument, not a new one.
tab_can_detach :: proc(doc: ^Document) -> bool {
	// About's texts are no document either: every window has its own (about_docs.odin).
	if doc == nil || about_tab(doc) || save_run_of(doc) != nil || eol_run_on(doc) || table_run_reads(doc) {return false}
	// An empty untitled scratch is not a document anybody means to move, and
	// session_save skips it for the same reason.
	if doc.path == "" && !doc.modified && doc.pt.length == 0 {return false}
	if doc_unsaved(doc) && doc.pt.length > BACKUP_MAX {return false}
	return true
}

// Ctrl+Shift+N: a window of its own, with one empty tab. It is started as a torn-off tab's
// is, with no document to hand over, so it is a process with a store of its own: its
// unsaved text is backed up, and the next start brings it back (session.odin).
new_window :: proc(app: ^App, win: ^plat.Window) {
	if win == nil || win.hwnd == nil {return} // headless: a test opens no window on the desktop
	x, y, w, h := plat.window_next_place(win)
	args := []string{"--detach", fmt.tprintf("%d", x), fmt.tprintf("%d", y), fmt.tprintf("%d", w), fmt.tprintf("%d", h), ""}
	exe := plat.exe_path()
	if exe == "" || !plat.process_spawn(exe, args) {app_note(app, "Could not open a new window.")}
}

// Write the tab in `slot` to `path` for another window. THE WHOLE DOCUMENT TRAVELS, not just
// its path: the tab may be dirty, or untitled and have no path at all. Before the new window
// is started, so that a failure here leaves the tab untouched.
//
// A tab whose file is not read yet reads it first: a file that is gone is found out here, and
// the tab does not go to a window that shows an empty text under the file's name.
tab_hand_over :: proc(app: ^App, slot: int, path: string) -> bool {
	if path == "" || !tab_load_now(app, slot, asked = true) {return false}
	doc := app.docs[slot]
	// The handover carries the buffer, so an open grid cell goes into it first --
	// and before tab_can_detach, which asks doc_unsaved (table_edit_settle).
	table_edit_settle(doc)
	return tab_can_detach(doc) && handover_write(doc, path)
}

// Open the dragged tab in a window of its own and close it here.
//
// ORDER IS LOAD-BEARING: the process is spawned FIRST and the tab is closed only
// if that succeeded. A close-then-spawn would lose the tab outright whenever
// CreateProcessW failed -- a locked exe, a policy block, an exhausted desktop heap
// -- and the tab is the only record of where the user was in that file.
//
// Returns false when nothing happened, so the caller can leave the drag alone.
tab_detach :: proc(app: ^App, win: ^plat.Window) -> bool {
	if app == nil || win == nil {return false}
	slot := app.tab_drag_slot
	if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {return false}
	// THE ONLY TAB GOES NOWHERE. Tearing it off spawns a second window holding
	// this document and then closes the only tab here: an empty window is left
	// behind, or, with a third window open, this one goes (close_now) and the user
	// has the same window again, after a start: *"when you also only
	// have one tab open and you drag it it spawns a new instance... this shouldn't
	// be the case"*. Every browser treats dragging a window's only
	// tab as moving the window, which is to say as nothing.
	//
	// Asked here rather than in tab_can_detach because it is a question about the
	// STRIP, not about the document -- and it has to be asked BEFORE the spawn,
	// alongside the other refusals, so the "spawn before you close" ordering is
	// undisturbed.
	if app_live_count(app) <= 1 {return false}
	// Another program waits for the file, and for THIS window (waited.odin).
	if app.docs[slot].waited > 0 {
		app_note(app, wait_stays_text(app, app.docs[slot]))
		return false
	}

	// At the pointer, sized like the window it came from -- so the new window
	// appears where the tab was dropped rather than wherever the shell would have
	// put it. Screen pixels, from the cursor directly: by now the point is outside
	// this window, where its own client-space answer is a negative number.
	sx, sy := plat.cursor_screen()
	exe := plat.exe_path()
	if exe == "" {return false}

	hpath := handover_path()
	if !tab_hand_over(app, slot, hpath) {return false}
	doc := app.docs[slot]

	args := []string {
		"--detach",
		fmt.tprintf("%d", sx),
		fmt.tprintf("%d", sy),
		fmt.tprintf("%d", win.width),
		fmt.tprintf("%d", win.height),
		hpath,
	}
	if !plat.process_spawn(exe, args) {
		// The child never started, so nothing will ever read the handover. Delete
		// it rather than leaving a full copy of the buffer lying in the session
		// directory for a reader that does not exist.
		plat.file_delete(hpath)
		return false
	}
	// Closed directly rather than through request_close_tab: that path exists to
	// ASK about unsaved work, and tab_can_detach has already established there is
	// none. Going through it would put a dialog in the middle of a drag.
	diag_tab("detach", slot, app.active == slot, app_live_count(app))
	// The text went along, and the file that it goes in holds it now: a copy in the Recovered
	// folder would come back beside it at the next start.
	recovered_release(app, doc)
	app_close(app, slot)
	return true
}

// --- drawing ---------------------------------------------------------------

@(private = "file")
Caption_Kind :: enum {
	Minimize,
	Maximize,
	Close,
}

// The close button's red is NOT a role (the UI design 1.2 / the design): Windows' own
// #C42B1C with a white glyph (5.7:1), the same in every theme -- a themer
// recoloring it is the bug.
CAPTION_CLOSE_HOVER :: [4]f32{0xC4 / 255.0, 0x2B / 255.0, 0x1C / 255.0, 1}

caption_btn :: proc(dl: ^rd.Draw_List, r: ui.Rect, kind: Caption_Kind, hovered, win_active: bool, restored := false) {
	is_close := kind == .Close
	if hovered {
		// High contrast: COLOR_HIGHLIGHT for the close button too, not the red.
		col := CAPTION_CLOSE_HOVER if is_close && !g_high_contrast else g_theme[.Bg_Hover]
		rd.rects(dl, []plat.Quad{{pos = {r.x, r.y}, size = {r.w, r.h}, color = col}})
	}
	// Inactive window: the glyphs recede to Text_Muted.
	fg := g_theme[.Text_Secondary] if win_active else g_theme[.Text_Muted]
	if hovered && is_close {fg = {1, 1, 1, 1}}
	fg = on_hover(hovered, fg)
	// LINE ICONS, a 10 px box at stroke max(1, round(s)).
	box := sx(CAPTION_GLYPH_96)
	id: ui.Icon_Id
	switch kind {
	case .Minimize:
		id = .Caption_Min
	case .Maximize:
		id = .Caption_Restore if restored else .Caption_Max
	case .Close:
		id = .Caption_Close
	}
	icon_draw(dl, id, r.x + f32(int((r.w - box) * 0.5)), r.y + f32(int((r.h - box) * 0.5)), box, fg)
}

// The app mark: caret on paper, from rects, in a 16 px box.
// The paper, its border and the two lines are constants -- it is the product's
// mark -- and only the caret follows the theme's Accent. Coordinates are the
// icon's 16-unit drawing scaled to the box: ui.app_mark_layout, the producer
// tools/gen_icon draws the application icon from too.
mark_draw :: proc(dl: ^rd.Draw_List, r: ui.Rect) {
	c :: proc(v: [3]u8) -> [4]f32 {return {f32(v.r) / 255, f32(v.g) / 255, f32(v.b) / 255, 1}}
	M := ui.app_mark_layout(r, hairline())
	p, e, rad := M.paper, M.border, M.radius
	rd.rect(dl, {pos = {p.x, p.y}, size = {p.w, p.h}, color = c(ui.APP_MARK_EDGE), radius = {rad, rad, rad, rad}})
	rd.rect(dl, {pos = {p.x + e, p.y + e}, size = {p.w - 2 * e, p.h - 2 * e}, color = c(ui.APP_MARK_PAPER), radius = {rad - e, rad - e, rad - e, rad - e}})
	rd.rect(dl, {pos = {M.line1.x, M.line1.y}, size = {M.line1.w, M.line1.h}, color = c(ui.APP_MARK_INK)})
	rd.rect(dl, {pos = {M.line2.x, M.line2.y}, size = {M.line2.w, M.line2.h}, color = c(ui.APP_MARK_INK)})
	rd.rect(dl, {pos = {M.caret.x, M.caret.y}, size = {M.caret.w, M.caret.h}, color = g_theme[.Accent]})
}

@(private = "file")
rrect :: #force_no_inline proc(dl: ^rd.Draw_List, r: ui.Rect, col: [4]f32, radius: f32) {
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = col, radius = {radius, radius, radius, radius}})
}

@(private = "file")
icon_in :: #force_no_inline proc(dl: ^rd.Draw_List, id: ui.Icon_Id, r: ui.Rect, px: f32, col: [4]f32) {
	icon_draw(dl, id, r.x + f32(int((r.w - px) * 0.5)), r.y + f32(int((r.h - px) * 0.5)), px, col)
}

// Where the pointer is, for the row's hover. A headless seam test (captionseamtest)
// sets the override to walk the pointer across every pixel column of the row and
// read the hover fill the draw paints there -- a headless window has no pointer.
when NEWTPAD_TESTS {
	g_title_pointer_test: Maybe([2]i32)
}

title_pointer :: proc(win: ^plat.Window) -> (x, y: i32) {
	when NEWTPAD_TESTS {
		if p, ok := g_title_pointer_test.?; ok {return p.x, p.y}
	}
	return plat.window_cursor_client(win)
}

// The whole title area: the row, the own menu row when there is one, and every
// control in them. Publishes the row to the platform first, so the hit-test and
// this draw are the same layout by construction.
tabs_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, win: ^plat.Window, width: f32) {
	B := title_bar(app, win, text, width)
	title_publish(win, B)
	menu_publish(win, app, text, width)

	cx, cy := title_pointer(win)
	// A menu that closed under a still pointer leaves its title quiet until the
	// pointer moves (menu_title_quiet), so the closed menu's title does not read
	// as still open.
	quiet := menu_title_quiet(app, cx, cy)
	hot := ui.title_hit(B.lay, f32(cx), f32(cy))
	// Mid-drag the pointer is wherever the drag took it: the card under it is not
	// "hovered", the dragged card is.
	if app.tab_drag {hot = {}}
	act := win.active
	sec := g_theme[.Text_Secondary] if act else g_theme[.Text_Muted]
	R_TITLE := sx(MENU_TITLE_RADIUS_96)
	R_TAB := sx(TAB_RADIUS_96)
	ICON := sx(TITLE_ICON_96)

	// The row: Bg_Panel, D's frame, with its 1 px hairline below --
	// or, in own-row mode, the menu row under it carries the one line instead.
	e := hairline()
	rd.rects(dl, []plat.Quad{{pos = {0, 0}, size = {width, B.row.h}, color = g_theme[.Bg_Panel]}})
	if B.mode == .Merged {
		rd.rects(dl, []plat.Quad{{pos = {0, B.row.h - e}, size = {width, e}, color = g_theme[.Border_Subtle]}})
	} else {
		mr := B.menu_row
		rd.rects(dl, []plat.Quad {
			{pos = {0, mr.y}, size = {width, mr.h}, color = g_theme[.Bg_Panel]},
			{pos = {0, mr.y + mr.h - e}, size = {width, e}, color = g_theme[.Border_Subtle]},
		})
	}

	if B.mark_on {mark_draw(dl, B.mark)}

	// Menu titles: 13 px Text_Secondary in a 26 px box, radius 6.
	// Hover: Bg_Hover and Text_Primary; open: the same fill while its menu is up.
	// The access-key underline after a lone Alt, as before.
	if B.titles_on {
		for i in 0 ..< B.n_titles {
			r := B.titles[i]
			open := !app.menu.ctx && app.menu.open == i
			lit := open || (app.menu.open < 0 && hot.kind == .Title && hot.index == i && !quiet)
			if lit {rrect(dl, r, g_theme[.Bg_Hover], R_TITLE)}
			col := on_hover(lit, g_theme[.Text_Primary] if lit else sec)
			by := chrome_baseline(text, r.y, r.h, UI_PX)
			chrome_text(dl, menus[i].title, B.title_tx[i], by, UI_PX, col)
			if app.menu.mode && len(menus[i].title) > 0 {
				_, fl := utf8.decode_rune_in_string(menus[i].title)
				uw := chrome_text_w(text, menus[i].title[:fl], UI_PX)
				rd.rects(dl, []plat.Quad{{pos = {B.title_tx[i], by + sx(2)}, size = {uw, e}, color = col}})
			}
		}
	}
	// ☰, the folded menus (narrow rule step 4). Lit while one of them is open.
	if B.menu_btn_on {
		lit := (!app.menu.ctx && app.menu.open >= 0) || (hot.kind == .Menu_Button && !quiet)
		if lit {rrect(dl, B.menu_btn, g_theme[.Bg_Hover], R_TITLE)}
		icon_in(dl, .Menu, B.menu_btn, ICON, on_hover(lit, g_theme[.Text_Primary] if lit else sec))
	}
	if B.divider_on {
		d := B.divider
		rd.rects(dl, []plat.Quad{{pos = {d.x, d.y}, size = {d.w, d.h}, color = g_theme[.Border_Strong]}})
	}

	// The tabs: raised cards.
	dragging := app.tab_drag && app.tab_drag_moved
	for v, i in B.views {
		d := app.docs[v.slot]
		active := v.slot == app.active
		dragged := dragging && v.slot == app.tab_drag_slot
		hovered := (hot.kind == .Tab || hot.kind == .Tab_Close) && hot.index == i
		slot_hot := hot.kind == .Tab_Close && hot.index == i
		c := v.card
		if active || dragged {
			// The active card: Bg_Raised, a 1 px border, and a 1 px flat Lift under it
			// at the same radius (the prototype's `0 1px 0`); dragged: Border_Strong.
			rrect(dl, {c.x, c.y + e, c.w, c.h}, g_theme[.Lift], R_TAB)
			rrect(dl, c, g_theme[.Border_Strong] if dragged else g_theme[.Border_Subtle], R_TAB)
			rrect(dl, {c.x + e, c.y + e, c.w - 2 * e, c.h - 2 * e}, g_theme[.Bg_Raised], max(0, R_TAB - e))
		} else if hovered {
			rrect(dl, c, g_theme[.Bg_Hover], R_TAB)
		}
		// (The keyboard ring on a card is focus_ring_pass's, not this draw's.)
		// Text_Secondary for the inactive label, NOT Text_Dim. Text_Dim is the
		// disabled-only tier, and an inactive tab is not disabled: it is a document
		// you can click, carrying the filename you are looking for.
		fg := g_theme[.Text_Primary] if (active || dragged) && act else sec
		if (active || dragged) && !act {fg = g_theme[.Text_Secondary]}
		// on_fill: the card under the label and the slot is the hover fill (Highlight
		// in high contrast), so what is drawn on it is HighlightText.
		on_fill := hovered && !active && !dragged
		// Nothing is in the slot of an idle tab, so a name that was cut may use its room. The
		// name starts at the same place in both cases. The tab in front does the same, and
		// shows its x while the pointer is on it: its neighbors' names were whole, and its own
		// was cut. No card changes its width for it, so no close button changes its place.
		cut := v.rest != v.title
		slot_empty := !doc_unsaved(d) && (!active || cut) && !hovered && !dragged
		chrome_text(dl, v.rest if slot_empty else v.title, v.tx, chrome_baseline(text, c.y, c.h, UI_PX), UI_PX, on_hover(on_fill, fg))

		// The close slot. Dirty: the 7 px Accent dot, on every dirty tab, active or
		// not -- and the × instead while the pointer is on the slot (Notepad's
		// convention). Clean: the × on the active tab (see `cut`) and on a hovered one only, so
		// a row of idle tabs is quiet. Middle-click closes any tab regardless.
		s := v.parts.slot
		show_x := slot_hot || (!doc_unsaved(d) && !slot_empty)
		if show_x {
			if slot_hot {rrect(dl, s, g_theme[.Bg_Press], sx(MENU_TITLE_RADIUS_96))}
			xc := g_theme[.Text_Muted]
			if slot_hot {xc = g_theme[.Text_Primary]} else if active && !act {xc = g_theme[.Text_Muted]} // inactive window; Text_Dim is disabled-only
			icon_in(dl, .Close, s, sx(TAB_CLOSE_ICON_96), on_hover(slot_hot || on_fill, xc))
		} else if doc_unsaved(d) {
			dot := v.parts.dot
			rrect(dl, dot, on_hover(on_fill, g_theme[.Accent]), dot.w * 0.5)
		}
	}

	// "+N ▾": 26 tall, radius 6, a Bg_Hover fill at rest (it is a button, not a
	// gap), 13 px Text_Secondary.
	if B.over_on {
		o := B.over
		rrect(dl, o, g_theme[.Bg_Press] if hot.kind == .Overflow else g_theme[.Bg_Hover], R_TITLE)
		chrome_text(dl, fmt.tprintf("+%d", B.hidden), B.over_tx, chrome_baseline(text, o.y, o.h, UI_PX), UI_PX, on_hover(true, sec))
		icon_in(dl, .Chevron, B.over_chev, B.over_chev.w, on_hover(true, sec))
	}
	if B.plus_on {
		if hot.kind == .Plus {rrect(dl, B.plus, g_theme[.Bg_Hover], R_TITLE)}
		icon_in(dl, .Plus, B.plus, ICON, on_hover(hot.kind == .Plus, g_theme[.Text_Primary] if hot.kind == .Plus else sec))
	}
	if B.search_on {
		if hot.kind == .Search {rrect(dl, B.search, g_theme[.Bg_Hover], R_TITLE)}
		icon_in(dl, .Search, B.search, ICON, on_hover(hot.kind == .Search, g_theme[.Text_Primary] if hot.kind == .Search else sec))
	}

	// The caption buttons: non-client, so drawn here and clicked by the platform.
	caption_btn(dl, B.caps[0], .Minimize, hot.kind == .Cap_Min, act)
	caption_btn(dl, B.caps[1], .Maximize, hot.kind == .Cap_Max, act, win.maximized || win.full.on)
	caption_btn(dl, B.caps[2], .Close, hot.kind == .Cap_Close, act)
}
