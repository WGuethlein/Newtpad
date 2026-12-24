// Layer: program — the menu bar: a row below the tab strip holding File / Edit /
// View, ending in a right-aligned `│ Commands  Ctrl+P`.
//
// That right-hand slot held a settings gear until 2026-08-04, on the argument
// that it matched Windows 11 Notepad's chrome. The UI design mockup puts the
// palette entry point there instead and shows no gear anywhere, and the owner chose
// the mockup — Settings is still one row down in View, and the palette is the
// thing worth a permanent, labeled affordance. Recorded because it reverses a
// deliberate decision rather than fixing an oversight.
//
// Newtpad has no Format or Help menu either — Word Wrap lives in View.
//
// It is a discoverability surface, not a second command system: every item names
// a Command_Id and dispatches through command_dispatch, so behavior lives in one
// place and the shortcut shown beside each item is read from the keymap.
//
// The command palette (Ctrl+P) is unchanged and remains the fast path; every
// shipped editor with a palette also keeps a menu.
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

MENU_BAR_H_96 :: f32(30) // The UI design 2.1 (was 26)
MENU_ITEM_H_96 :: f32(30) // dropdown row height, the UI design (28 until Hearth batch 4)
// Hearth batch 4: the panel's shape and the submenu's timing.
MENU_SEP_H_96 :: f32(11) // 5 above, the 1 px rule, 5 below
MENU_HEAD_H_96 :: f32(28) // a group heading inside a submenu ("Reopen as")
MENU_RADIUS_96 :: f32(12)
MENU_ROW_RADIUS_96 :: f32(6)
// A submenu opens -- or gives way to another row's -- after the pointer RESTS
// this long on a row. The rest is what lets the pointer cross the parent
// diagonally into the submenu without the rows it crosses taking over.
MENU_SUB_DELAY_MS :: 120
// The deepest chain: a bar menu or context menu and one submenu (spec: depth 1),
// or ☰'s root list, a menu, and that menu's submenu.
MENU_LEVELS :: 3
MENU_PAD_96 :: f32(12) // horizontal padding around a top-level title

// The UI design 6's panel budget, as named constants rather than literals scattered
// through the draw and the width. The spec states it as one sum: "widest label +
// 26 check gutter + 24 gap + widest accelerator + 20 padding", where the 20 is
// the two content edges (10 a side).
//
// These exist so dropdown_w and menu_draw_dropdown cannot disagree. They used to:
// the draw hardcoded a 28px label origin and a 12px right inset while the width
// budgeted "+8 character cells" for the lot, which happened to land close enough
// at the default interface font and drifted with any other one.
MENU_CHECK_GUTTER_96 :: f32(26) // reserved ONLY on menus that have a checkable row
MENU_ACCEL_GAP_96 :: f32(24) // label to accelerator, minimum
MENU_CONTENT_PAD_96 :: f32(10) // each content edge; 2 * this is the spec's "20 padding"
// The highlight is inset from the panel edge by this much on each side. The UI design 6
// calls a highlight that touches the edge "the single biggest reason the menus
// read as unfinished in the screenshots".
MENU_PANEL_PAD_96 :: f32(5)
MENU_BAR_GAP_96 :: f32(2) // gap between the menu bar and a dropdown's top edge
// Tallest a GENERATED dropdown gets, in rows. Twelve is about a third of a 1080p
// window: small enough that a list of two hundred column values reads as a list
// you scroll rather than as a panel that swallowed the screen.
//
// It does NOT apply to the hand-written menus. Edit is fourteen rows' worth and
// would be clipped by this, and it needs no cap anyway -- a person typed every row
// of it, so it cannot run away. Only the window-height clamp applies there, as it
// always did. See menu_dropdown_rect.
MENU_MAX_ROWS :: f32(12)
// The dropdown's scrollbar: the bar that is DRAWN, and the LANE that grabs it.
//
// Two numbers for the same reason doc.odin splits SCROLLBAR_W_96 (14) from
// SCROLLBAR_TRACK_W_96 (8): a bar you can see and a band you can hit are not the
// same width, and collapsing them means choosing between an ugly bar and an
// unhittable one. The bar is drawn at the lane's left edge, so lane - track falls
// out as an inset from the panel's border rather than a bar jammed against it.
//
// It used to be 4 wide and drawn only, on the argument that it "is an indicator
// that there is more, not a control -- the wheel and the arrow keys are how you
// move". The owner, live use of v0.51.0: *"scroll wheel works, scrollbar doesn't in
// that modal"*. The argument had a second half -- that a draggable thumb "would
// need its own hit-test inside a surface whose every other pixel already means
// 'pick this row'" -- and that half stopped being true in v0.51.0, when the strip
// was excluded from the row hit-test to stop it ticking checkboxes. The objection
// removed itself; this is the control it was blocking.
MENU_SCROLLBAR_W_96 :: f32(8)
MENU_SCROLLBAR_LANE_96 :: f32(12)
MENU_BAR_H := MENU_BAR_H_96
MENU_ITEM_H := MENU_ITEM_H_96
MENU_PAD := MENU_PAD_96

// An item is either a command row or a separator (cmd == .None).
Menu_Item :: struct {
	cmd:     Command_Id,
	// Non-nil only for toggles; draws a check mark. Takes the app because state
	// lives on the active document, which may be nil.
	// Takes the ITEM as well as the app, so a row can answer about itself. Every
	// bar toggle ignores it; the column filter's value rows are the reason it
	// exists -- each is one distinct value and the tick has to come from `payload`,
	// not from anything reachable via the app alone.
	checked: proc(app: ^App, it: Menu_Item) -> bool,
	// Non-nil when the item can be unavailable. Grayed out and unclickable —
	// several commands silently no-op (Copy with no selection, Undo with no
	// history), and a menu that offers them anyway is lying about what it does.
	enabled: proc(app: ^App) -> bool,
	// Which of a generated row set this row is. Zero and unread on every hand-
	// written menu; the column filter builds its rows at runtime, one per distinct
	// value, and this is how a row says which value it is to both the tick and the
	// command.
	payload: int,
	// A row that is TEXT AND NOTHING ELSE: cmd stays .None, so it is un-pickable and
	// un-highlightable through the machinery that already makes separators both --
	// item_enabled refuses .None, menu_item_at returns -1 for it, menu_step walks
	// past it. Only the height and the draw need to know it is a label rather than a
	// rule.
	//
	// The filter's search box is the only user, and this is why it is a synthetic
	// ITEM rather than a band above the rows: a band would need its own height
	// threaded through menu_dropdown_rect, the draw, the hit-test, rows_fitting,
	// menu_wheel and menu_scroll_to_item, and six consumers of one coordinate is the
	// exact shape of every seam bug in this file. As an item it costs nothing --
	// scrolling, clipping and hit-testing already handle it, correctly, today.
	//
	// The string must outlive the frame (menu_open_target's rule); the search row's
	// points into App-owned Menu_State.query.
	//
	// On a COMMAND row (cmd != .None) it is the row's label instead of the
	// command's palette title: the menus use the spec's sentence-
	// case wording ("Show in File Explorer", "Back to 100 %") and the palette keeps
	// its titles. menu_item_label is the one reader.
	text:    string,
	// A submenu row (cmd == .Menu_Sub): which list it opens (menu_sub_items).
	sub:     Menu_Sub_Id,
	// The leading 16 px icon (spec's bracketed names). nil on most rows; the
	// column is reserved on every row so labels align either way.
	icon:    Maybe(ui.Icon_Id),
	// A muted group heading (cmd .None, `text` the caption). Inert like a rule.
	heading: bool,
	// A flyout's note row (spec: 12 px Text_Muted, Border_Subtle above): a
	// Label row drawn as plain words instead of the column filter's sunk field.
	note:    bool,
	// An x at the row's end, a target of its own: the row's text goes (hide_list_items).
	cross:   bool,
}

// Where that x takes a press, in the row's rect: the draw and the hit test.
menu_cross_rect :: proc(r: ui.Rect) -> ui.Rect {return {r.x + r.w - sx(30), r.y, sx(30), r.h}}

// The lists a submenu row can open. An id rather than a slice on the row: a
// package-level table cannot name another package-level slice in its initializer,
// and two of these (Theme, the ☰ root's menus) are not fixed lists at all.
Menu_Sub_Id :: enum u8 {
	None,
	File, // the ☰ root's three rows
	Edit,
	View,
	Lines,
	Change_Case,
	Md_View,
	File_Type,
	Encoding,
	Line_Endings,
	Zoom,
	Theme,
}

Menu :: struct {
	title:    string,
	mnemonic: rune, // Alt+this opens the menu
	items:    []Menu_Item,
}

@(private = "file")
has_doc :: proc(app: ^App) -> bool {return app_active(app) != nil}

// A text document is in front: Settings and the font page have no file type.
@(private = "file")
has_text_doc :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && d.kind == .Text
}

// Reload needs a file on disk to reload from; an untitled buffer has none.
@(private = "file")
has_file :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && d.path != ""
}

@(private = "file")
has_sel :: proc(app: ^App) -> bool {
	d := app_active(app)
	if d != nil && d.table {_, ok := table_block(d);return ok} // the cells it acts on
	return d != nil && carets_have_sel(d)
}

@(private = "file")
@(optimization_mode = "favor_size")
can_undo :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && (len(d.undo) > 0 || find_can_undo(d, false))
}

@(private = "file")
@(optimization_mode = "favor_size")
can_redo :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && (len(d.redo) > 0 || find_can_undo(d, true))
}

@(private = "file")
is_wrapped :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	// Field wrap keeps `wrap` underneath; the two checks never both show.
	return d != nil && d.wrap && !d.field_wrap
}

@(private = "file")
is_field_wrapped :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.field_wrap
}

@(private = "file")
is_filtered :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.filter
}

@(private = "file")
is_table :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.table
}

@(private = "file")
is_full_screen :: proc(_: ^App, _: Menu_Item) -> bool {
	rc := active_render_ctx
	return rc != nil && rc.window != nil && rc.window.full.on
}

// Gray the toggles out on a file whose type doesn't fit the view (a new/untitled
// buffer always fits — see doc_can_*).
@(private = "file")
can_table :: proc(app: ^App) -> bool {return doc_can_table(app_active(app))}
@(private = "file")
@(optimization_mode = "favor_size")
can_md_view :: proc(app: ^App) -> bool {return doc_can_markdown(app_active(app))}
@(private = "file")
can_json :: proc(app: ^App) -> bool {return doc_can_json(app_active(app))}

// The filter view's context lines.
is_show_context :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.find.show_context
}

// The encoding rows are the first menu items whose check mark tracks a VALUE
// rather than a bool, so each gets its own predicate rather than one proc with
// a parameter -- Menu_Item.checked takes only the app.
@(private = "file")
is_enc_utf8 :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.enc == .UTF8}
@(private = "file")
is_enc_utf16le :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.enc == .UTF16LE}
@(private = "file")
is_enc_cp1252 :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.enc == .CP1252}
@(private = "file")
is_eol_lf :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && doc_eol_shown(d) == .LF}
@(private = "file")
is_eol_crlf :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && doc_eol_shown(d) == .CRLF}

// The header context menu's predicates. All of them read the target column off
// menu_target_col rather than taking a parameter -- Menu_Item.enabled takes
// only the app -- which is why this menu's rows are checked against a context
// column and the bar's never are. A stale target has no column, so its rows gray.
//
// Every one of them has to agree with command_dispatch's own `doc != nil &&
// doc.table` guard on the six commands, or a row paints live and no-ops: the
// divergence between what is drawn and what runs that Menu_Item.enabled exists
// to prevent. table_sorted already carries the doc.table term itself (table.odin
// documents why), so has_live_sort and can_then_by inherit the agreement;
// in_table_view is what the two plain Sort rows and is_sort_key_col need,
// because table_sort_key answers about the key vector alone and would say yes
// on a document that has left the grid with keys still set.
@(private = "file")
in_table_view :: proc(app: ^App) -> bool {d := app_active(app);return d != nil && d.table}

@(private = "file")
has_live_sort :: proc(app: ^App) -> bool {return table_sorted(app_active(app))}

@(private = "file")
@(optimization_mode = "favor_size")
is_sort_key_col :: proc(app: ^App) -> bool {
	if !in_table_view(app) {return false}
	col, cok := menu_target_col(app)
	if !cok {return false}
	_, ok := table_sort_key(app_active(app), col)
	return ok
}

// "Then by" needs a sort to add a tie-breaker TO, and then either this column
// is already one of its keys (in which case table_sort_add flips its direction
// in place, per its own comment) or there is still room to append a new one.
@(private = "file")
@(optimization_mode = "favor_size")
can_then_by :: proc(app: ^App) -> bool {
	d := app_active(app)
	if !table_sorted(d) {return false}
	col, cok := menu_target_col(app)
	if !cok {return false}
	if _, ok := table_sort_key(d, col); ok {return true}
	return table_sort_can_add(d, col)
}

@(private = "file")
can_hide :: proc(app: ^App) -> bool {d := app_active(app);return d != nil && d.kind == .Text && !doc_read_only_view(d)}

@(private = "file")
has_live_filter :: proc(app: ^App) -> bool {return table_filtered(app_active(app))}

// --- the column filter's generated dropdown --------------------------------
//
// One row per distinct value, each a checkbox, plus (Select All) -- Excel and
// PowerBI, which is what the owner asked for. It reuses the CONTEXT MENU wholesale:
// the same draw, hit-test, scroll, keyboard and edge clamp the header menu and the
// tab menu already go through. That is what `Menu_Item.payload` bought -- a
// generated row set instead of a second widget with its own scrolling list, its
// own hit-test and its own bugs.
//
// The rows are built into an App-owned buffer, NOT the frame's temp allocator:
// menu_open_target stores the slice and a menu by definition survives into the next
// frame's draw, so a temp-built slice would dangle at the first free_all. Its own
// comment says exactly this and it is the trap this generator would have walked
// straight into.
@(optimization_mode = "favor_size")
menu_filter_items :: proc(app: ^App) -> []Menu_Item {
	d := app_active(app)
	clear(&app.filter_items)
	if d == nil {return app.filter_items[:]}
	f := table_filter_list(d)
	q := string(app.menu.query[:app.menu.query_len])
	// The search box first, then (Select All), then the values. *"there should also
	// be a search bar of sorts in this menu of the column choices... it's annoying
	// to scroll to find the one you need"*. It is the first row
	// because a search box below the thing it searches reads as a footer.
	//
	// (Select All) stays above the values under a search too, and then it means those that
	// were found (App.filter_found): "type three letters, Select All" is what the search is
	// for. The words of both rows are menu_filter_more's, which knows how many values there are.
	append(&app.filter_items, Menu_Item{})
	append(&app.filter_items, Menu_Item{cmd = .Table_Filter_All, checked = filter_all_on, enabled = can_select_all})
	append(&app.filter_items, sep)
	app.menu.find_at, app.menu.found_n, app.menu.filter_made = 0, 0, f.made
	clear(&app.filter_found)
	resize(&app.filter_found, (table_filter_count(f) + 63) / 64)
	if len(app.filter_found) * 64 < table_filter_count(f) {
		d.no_memory = true
		return app.filter_items[:]
	}
	// The rows are appended while the menu is open, and it holds a slice of them: so the
	// array must not move.
	reserve(&app.filter_items, len(app.filter_items) + min(table_filter_count(f), MENU_VALUES_MAX) + 1)
	menu_filter_more(app)
	return app.filter_items[:]
}

// More rows than this are no list any more: what is looked for is typed.
MENU_VALUES_MAX :: 10_000
MENU_FIND_MS :: 8 // one frame's part of the search in the values

// The next values that have what was typed: a million of them take some frames
// (table_run_frame). True while there are more to look at.
@(optimization_mode = "favor_size")
menu_filter_more :: proc(app: ^App) -> bool {
	d := app_active(app)
	if d == nil || len(app.filter_items) < 3 {return false}
	f := table_filter_list(d)
	n := table_filter_count(f)
	if len(app.filter_found) * 64 < n {return false}
	q := string(app.menu.query[:app.menu.query_len])
	qt, _ := base.fold_text_make(transmute([]u8)q, true, context.temp_allocator)
	t0 := time.tick_now()
	i := app.menu.find_at
	for ; i < n; i += 1 {
		if i & 1023 == 1023 && time.duration_milliseconds(time.tick_since(t0)) > MENU_FIND_MS {break}
		listed := len(app.filter_items) - 3
		if q == "" {
			if listed >= MENU_VALUES_MAX {break}
		} else {
			if !base.fold_has(&qt, table_filter_value(f, i)) {continue}
			app.menu.found_n += 1
			app.filter_found[i >> 6] |= 1 << uint(i & 63)
			if listed >= MENU_VALUES_MAX {continue} // found, and too many to list
		}
		// THE PAYLOAD IS THE TRUE VALUE INDEX, not the row's position, so a search
		// that hides rows cannot make a click tick the wrong value.
		append(&app.filter_items, Menu_Item{cmd = .Table_Filter_Toggle, checked = filter_value_on, payload = i})
	}
	shown := len(app.filter_items) - 3
	cut := q == "" && i < n && shown >= MENU_VALUES_MAX
	going := i < n && !cut
	app.menu.find_at = n if cut else i
	// The empty value is the last one: nobody can type it.
	if cut && table_filter_value(f, n - 1) == "" {
		append(&app.filter_items, Menu_Item{cmd = .Table_Filter_Toggle, checked = filter_value_on, payload = n - 1})
	}
	// HOW MANY VALUES THERE ARE, in the row that is there already.
	all, found := group_int(n), group_int(app.menu.found_n)
	label := app.menu.query_label[:]
	switch {
	case cut:
		app.filter_items[0].text = fmt.bprintf(label, "Type to search… (the first %s of %s values)", group_int(shown), all)
	case q == "":
		app.filter_items[0].text = fmt.bprintf(label, "Type to search… (%s values)", all)
	case going:
		app.filter_items[0].text = fmt.bprintf(label, "Search: %s_ (searching…)", q)
	case app.menu.found_n > shown:
		app.filter_items[0].text = fmt.bprintf(label, "Search: %s_ (%s of %s, the first %s are here)", q, found, all, group_int(shown))
	case:
		app.filter_items[0].text = fmt.bprintf(label, "Search: %s_ (%s of %s)", q, found, all)
	}
	// The row above the values means those that were found, once they all are.
	r := &app.filter_items[1]
	r.text, r.payload = "", 0
	if q != "" {
		r.text, r.payload = "(Select All Found)", MENU_ALL_FOUND
		if !going && app.menu.found_n > 0 {r.text = fmt.bprintf(app.menu.found_label[:], "(Select All %s Found)", found)}
	}
	return going
}

// Menu_Item.payload of the row that means the values that were found, and not all of them.
MENU_ALL_FOUND :: -2

// Are they all known, and is there one?
@(private = "file")
can_select_all :: proc(app: ^App) -> bool {
	d := app_active(app)
	if d == nil {return false}
	return app.menu.query_len == 0 || app.menu.found_n > 0 && app.menu.find_at >= table_filter_count(table_filter_list(d))
}

// Once per frame while the list is open.
menu_filter_frame :: proc(app: ^App) {
	if !menu_filter_waits(app) {return}
	menu_filter_more(app)
	app.menu.ctx_items = app.filter_items[:]
	for it, i in app.menu.ctx_items {
		if app.menu.item >= 0 {break}
		if item_enabled(app, it) {app.menu.item = i}
	}
}
menu_filter_waits :: proc(app: ^App) -> bool {
	if !menu_dropdown_active(app) || !menu_is_filter_dropdown(app) {return false}
	d := app_active(app)
	return d != nil && app.menu.find_at < table_filter_count(table_filter_list(d))
}

// Feed one typed character to the filter dropdown's search box. Returns true when
// it was taken, so the caller stops looking for another consumer.
//
// Only while the dropdown carrying the FILTER's rows is open -- typing over a bar
// menu still means whatever it meant before, and a document keystroke must never
// be swallowed by a menu that happens to be up.
menu_filter_query_rune :: proc(app: ^App, r: rune) -> bool {
	if !menu_dropdown_active(app) || !menu_is_filter_dropdown(app) {return false}
	if r < 32 || r == 127 {return false} // control characters are not a query
	b, n := utf8.encode_rune(r)
	if app.menu.query_len + n > len(app.menu.query) {return true} // full: swallow, don't wrap
	copy(app.menu.query[app.menu.query_len:], b[:n])
	app.menu.query_len += n
	menu_filter_requery(app)
	return true
}

// Backspace in the search box. Same contract as above.
@(optimization_mode = "favor_size")
menu_filter_query_back :: proc(app: ^App) -> bool {
	if !menu_dropdown_active(app) || !menu_is_filter_dropdown(app) {return false}
	if app.menu.query_len == 0 {return false} // nothing to delete: let Backspace mean what it means
	app.menu.query_len = base.whole_back(app.menu.query[:app.menu.query_len], app.menu.query_len)
	menu_filter_requery(app)
	return true
}

// Rebuild the visible rows and put the highlight somewhere real. The row set just
// changed under `menu.item`, and an index into the old list points at a different
// value -- or past the end -- in the new one.
@(private = "file")
@(optimization_mode = "favor_size")
menu_filter_requery :: proc(app: ^App) {
	items := menu_filter_items(app)
	app.menu.ctx_items = items
	app.menu.top = 0
	app.menu.item_scrolled = -2 // the row set changed under it: let menu_settle resolve once
	app.menu.item = -1
	app.menu.hover = -1 // an index into the OLD row set points at a different row now
	for it, i in items {
		if item_enabled(app, it) {
			app.menu.item = i
			break
		}
	}
}

// The filter behind an open list was made again, for another text: the rows are its values now.
// The search, the highlighted value and the place in the list stay.
menu_filter_refresh :: proc(app: ^App) {
	d := app_active(app)
	if d == nil || !menu_dropdown_active(app) || !menu_is_filter_dropdown(app) {return}
	f := table_filter_list(d)
	m := &app.menu
	if m.filter_made == f.made {
		m.value_n = -1 // no value is highlighted
		if m.item >= 0 && m.item < len(m.ctx_items) && m.ctx_items[m.item].cmd == .Table_Filter_Toggle {
			v := table_filter_value(f, m.ctx_items[m.item].payload)
			m.value_n = copy(m.value[:], v)
		}
		return
	}
	h, is := m.target.v.(Header_Target)
	if !f.active || !is || f.col != h.col {
		menu_close(app)
		return
	}
	top := m.top
	menu_filter_requery(app)
	t0 := time.tick_now()
	for menu_filter_waits(app) && m.value_n >= 0 && time.duration_milliseconds(time.tick_since(t0)) < 30 {menu_filter_frame(app)} // (the value can be far down)
	m.top = top
	if m.value_n < 0 {return}
	i, _ := table_value_find(f, string(m.value[:m.value_n]))
	for it, k in m.ctx_items {
		if it.cmd != .Table_Filter_Toggle || it.payload < i {continue}
		m.item = k // it, or the next one when it is gone
		break
	}
}

// Is the open dropdown the column filter's? The query only applies to that one,
// and asking by CONTENT rather than by a flag means a dropdown cannot claim to be
// the filter's while holding somebody else's rows.
menu_is_filter_dropdown :: proc(app: ^App) -> bool {
	if !app.menu.ctx {return false}
	for it in app.menu.ctx_items {
		if it.cmd == .Table_Filter_All || it.cmd == .Table_Filter_Toggle {return true}
	}
	return false
}

// Every value ticked? The (Select All) row's own state, and what makes it a
// three-way control rather than a button: ticked means "everything is showing",
// and clicking it when it is ticked hides everything instead.
@(private = "file")
@(optimization_mode = "favor_size")
filter_all_on :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	if it.payload == MENU_ALL_FOUND {return app.menu.found_n > 0 && table_filter_all_on(table_filter_list(d), app.filter_found[:])}
	return table_filter_count(table_filter_list(d)) > 0 && table_filter_list(d).n_off == 0
}

@(private = "file")
filter_value_on :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	f := table_filter_list(d)
	return it.payload >= 0 && it.payload < table_filter_count(f) && table_filter_on(f, it.payload)
}

// A filter row's LABEL is the value it stands for, not the command's title. The
// draw asks this for every row and gets "" for an ordinary one, which is what
// keeps the generated rows inside the same draw rather than beside it.
menu_item_label :: proc(app: ^App, it: Menu_Item) -> string {
	// The three text operations say WHICH LINES they will act on, live. They act
	// on the selection expanded to whole lines, or on the whole document when
	// there is no selection -- and a user cannot know which from a bare verb.
	//
	// This replaces stating the scope in the static title ("Sort Lines (selection,
	// or whole file)"), which sortlinestest rightly required while the palette was
	// the only route and the title was the only text. Those titles were 37-53
	// characters, which set the palette's width floor at ~700px against the UI design 7's
	// 560 and would have made this menu wider than the whole menu bar. Saying it
	// dynamically is strictly more informative than saying it statically -- the row
	// now names the case you are actually in rather than listing both.
	// The UI design 6: "Live values in labels: Reset Zoom (125%), Tab Width (4) -- state
	// without opening Settings."
	// The row's own wording when it has one, else the title; the
	// live suffixes below go on whichever it is.
	base := it.text if it.cmd != .None && it.text != "" else ""
	named := base if base != "" else command_table[it.cmd].title
	#partial switch it.cmd {
	case .Zoom_Reset:
		// The UI design: "Back to 100 % (now 125 %)".
		return fmt.tprintf("Back to 100 %% (now %d %%)", app.settings.zoom_pct)
	case .Font_Open:
		return fmt.tprintf("%s (tab width %d)", named, app.settings.tab_width)
	case .Set_File_Type:
		// View > File type > More file types…: when the file's type is not one of
		// the six rows above it, the row names it, so the submenu always says what
		// the file is.
		d := app_active(app)
		if d == nil || d.kind != .Text {return base}
		ft := doc_file_type(d)
		for c in MENU_COMMON_TYPES {if c == ft {return base}}
		return fmt.tprintf("%s (now %s)", named, FILE_TYPES[ft].name)
	case .File_Type_Set:
		if it.payload < 0 {return base}
		return FILE_TYPES[File_Type(clamp(it.payload, 0, len(File_Type) - 1))].name
	case .Theme_Set:
		return menu_theme_name(app, it.payload)
	case .Copy_Cell:
		if d := app_active(app); d != nil {
			if b, ok := table_block(d); ok && b.many {return "Copy cells"}
		}
	case .Table_Filter_Open:
		// On a CELL's menu it sits beside "Filter to This Value", and a bare
		// "Filter…" there does not say which of the cell's two things it filters
		// by. The header's menu IS the column, so it keeps the short title.
		if app.menu.ctx && app.menu.target.surface == .Table_Cell {return "Filter Column…"}
	case .Hide_Lines:
		if text, ok := hide_ctx_text(app); ok && app.menu.ctx {return fmt.tprintf("Hide lines with \"%s\"", menu_quote_24(hide_shown(text)))}
	case .Hide_Edit:
		if d := app_active(app); d != nil && it.cross && it.payload >= 0 && it.payload < len(d.find.hide.texts) {return hide_shown(d.find.hide.texts[it.payload])}
	case .Find_Open, .Filter_Open:
		// The UI design, "name the word": on the editor's context menu, the
		// selection or the word under the pointer, in straight quotes, cut to 24
		// characters with an end ellipsis.
		if app.menu.ctx && app.menu.target.surface == .Editor {
			if w, ok := menu_ctx_word(app); ok {
				q := menu_quote_24(w)
				return fmt.tprintf("Find \"%s\"", q) if it.cmd == .Find_Open else fmt.tprintf("Show only lines with \"%s\"", q)
			}
		}
	}
	#partial switch it.cmd {
	case .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines:
		d := app_active(app)
		if d == nil || !doc_has_sel(d) {return base} // whole document: the plain title
		return fmt.tprintf("%s (selection)", named)
	case .Unwrap_Lines, .Reflow_Paragraph:
		// The mirror of the three above, and the suffix has to differ because the
		// no-selection SCOPE differs: those default to the whole document, these to
		// the paragraph at the caret. A shared "(selection)" would have implied the
		// same fallback for both.
		d := app_active(app)
		if d == nil || !doc_has_sel(d) {
			// "Reflow paragraph (paragraph)" says it twice: its title already names
			// the scope.
			if it.cmd == .Reflow_Paragraph {return base}
			return fmt.tprintf("%s (paragraph)", named)
		}
		return fmt.tprintf("%s (selection)", named)
	}
	if dir, then, sort := sort_row(it.cmd); sort {
		col, ok := menu_target_col(app)
		if !ok {return named}
		return fmt.tprintf("%s %s", "Then by" if then else "Sort", table_order_words(table_col_number(app_active(app), col), dir, title = true))
	}
	if it.cmd != .Table_Filter_Toggle {return base}
	d := app_active(app)
	if d == nil {return ""}
	f := table_filter_list(d)
	if it.payload < 0 || it.payload >= table_filter_count(f) {return ""}
	v := table_filter_value(f, it.payload)
	// An EMPTY cell needs a name, or its row is a checkbox with nothing beside it
	// and no way to tell what it would hide. The grid draws an em dash for the same
	// reason (TABLE_EMPTY_CELL).
	return "(blank)" if v == "" else v
}

@(private = "file")
sort_row :: proc(c: Command_Id) -> (desc, then, ok: bool) {
	#partial switch c {
	case .Table_Sort_Asc:
		return false, false, true
	case .Table_Sort_Desc:
		return true, false, true
	case .Table_Sort_Then_Asc:
		return false, true, true
	case .Table_Sort_Then_Desc:
		return true, true, true
	}
	return
}

@(private = "file")
sep :: Menu_Item{}

// --- the three menus --------------------------
//
// File / Edit / View, in groups of at most four rows, and no menu taller than
// fifteen rows plus separators -- it has to fit a 720 px window without
// scrolling (menutest asserts both, and that every row is live). Anything more
// goes into a submenu: the widget batch 4 built, which is why Encoding and Help
// are no longer menus of their own (View > Encoding ▸ and the palette, and
// Settings ▸ About for Check for Updates).
//
// The rows that LEFT the menus are still commands, each with a palette entry:
// Replace All (the find card's button), Font… (Settings), Regex and All Tabs
// (find options), Edit Current Theme…, Edit Keybindings…, Edit Color Rules…,
// the two folders, and Check for Updates. menutest's reachability walk holds
// every command to "a menu row or the palette".
//
// Labels are the spec's sentence case, on the row (`text`); the palette keeps
// the command titles.
menus := []Menu {
	{
		"File",
		'f',
		[]Menu_Item {
			{cmd = .Tab_New, text = "New tab", icon = ui.Icon_Id.Plus},
			{cmd = .New_Window, text = "New window"},
			sep,
			{cmd = .Tab_Open, text = "Open…", icon = ui.Icon_Id.Open},
			// Opens the palette's Recent Files list, not a 30-row submenu.
			{cmd = .Open_Recent, text = "Open recent…"},
			{cmd = .Reopen_Closed_Tab, text = "Reopen closed tab"},
			sep,
			// Both are dead on the Settings and Font pseudo-tabs, but not from
			// here: `enabled` says only "there is a document". The kind rule is
			// command_allowed_on (commands.odin), consulted by item_enabled below
			// AND by command_dispatch, because the palette reaches a command
			// without ever looking at a menu row.
			{cmd = .Save, text = "Save", enabled = has_doc, icon = ui.Icon_Id.Save},
			{cmd = .Save_As, text = "Save as…", enabled = has_doc},
			{cmd = .Reload, text = "Reload from disk", enabled = has_file},
			sep,
			// The tab menu's two file rows, from the bar. Their commands
			// act on a TAB target; menu_open_at aims it at the active tab, so the
			// predicate, the disabled reason and the command read one answer.
			{cmd = .Tab_Reveal, text = "Show in File Explorer", enabled = tab_has_path},
			{cmd = .Tab_Copy_Path, text = "Copy file path", enabled = tab_has_path},
			{cmd = .Open_Link, text = "Open link", enabled = has_doc},
			sep,
			// Tab_Close must stay live on a pseudo-tab, and this is why the rule
			// is per-command rather than "nothing runs on a Settings tab": closing
			// one is the only thing on this menu that means anything there.
			// (Escape and the strip's × close a pseudo-tab too; Ctrl+W does not --
			// it is an Editor-context chord.)
			{cmd = .Tab_Close, text = "Close tab", enabled = has_doc},
			{cmd = .Exit, text = "Exit"},
		},
	},
	{
		"Edit",
		'e',
		[]Menu_Item {
			{cmd = .Undo, text = "Undo", enabled = can_undo, icon = ui.Icon_Id.Undo},
			{cmd = .Redo, text = "Redo", enabled = can_redo, icon = ui.Icon_Id.Redo},
			{cmd = .History_Open, text = "Undo history…", enabled = has_doc},
			sep,
			{cmd = .Cut, text = "Cut", enabled = has_sel, icon = ui.Icon_Id.Cut},
			{cmd = .Copy, text = "Copy", enabled = has_sel, icon = ui.Icon_Id.Copy},
			// Dead on a pseudo-tab for the same reason File > Save is, and by the
			// same shared predicate: a paste there inserted the clipboard into a
			// document nothing draws and left it .modified.
			{cmd = .Paste, text = "Paste", enabled = has_doc, icon = ui.Icon_Id.Paste},
			// Live on a pseudo-tab: its buffer is empty, so there is nothing to
			// select, and Cut is refused there by command_allowed_on anyway.
			{cmd = .Select_All, text = "Select all", enabled = has_doc},
			sep,
			{cmd = .Find_Open, text = "Find…", enabled = has_doc, icon = ui.Icon_Id.Search},
			{cmd = .Replace_Open, text = "Replace…", enabled = has_doc, icon = ui.Icon_Id.Replace},
			{cmd = .Filter_Open, text = "Show only matching lines", checked = is_filtered, enabled = has_doc, icon = ui.Icon_Id.Lines},
			{cmd = .All_Tabs_List, text = "Find in all tabs…", enabled = has_doc},
			sep,
			// The text operations, a submenu each -- what "Convert Case
			// was asked for as a submenu" was waiting for.
			{cmd = .Menu_Sub, text = "Lines", sub = .Lines, enabled = has_doc},
			{cmd = .Menu_Sub, text = "Change case", sub = .Change_Case, enabled = has_doc},
			{cmd = .Toggle_Line_Comment, text = "Toggle line comment", enabled = has_doc},
			// Live on any text document, not just a .json: the request was
			// illustrated with a .log file, and an extension gate excluded it. See
			// doc_can_json. (The spec grays it "JSON files only"; this is the earlier,
			// deliberate decision, kept.)
			{cmd = .Format_Document, text = "Format document", enabled = can_json},
		},
	},
	{
		"View",
		'v',
		[]Menu_Item {
			{cmd = .Palette_Open, text = "Search commands…", icon = ui.Icon_Id.Search},
			{cmd = .Keyboard_Shortcuts, text = "Keyboard shortcuts"},
			sep,
			{cmd = .Toggle_Wrap, text = "Word wrap", checked = is_wrapped, enabled = has_doc, icon = ui.Icon_Id.Wrap},
			// Field wrap splits ANY file at its delimiters (fields.odin), so it is not
			// grayed "Log files only" as the spec draws it.
			{cmd = .Toggle_Field_Wrap, text = "Wrap log lines at fields", checked = is_field_wrapped, enabled = has_doc},
			{cmd = .Menu_Sub, text = "Markdown view", sub = .Md_View, enabled = can_md_view},
			{cmd = .Toggle_Table, text = "Table view", checked = is_table, enabled = can_table},
			sep,
			{cmd = .Menu_Sub, text = "File type", sub = .File_Type, enabled = has_text_doc},
			{cmd = .Menu_Sub, text = "Encoding", sub = .Encoding, enabled = has_doc},
			{cmd = .Menu_Sub, text = "Line endings", sub = .Line_Endings, enabled = has_doc},
			sep,
			{cmd = .Menu_Sub, text = "Zoom", sub = .Zoom},
			{cmd = .Toggle_Full_Screen, text = "Full screen", checked = is_full_screen},
			sep,
			{cmd = .Menu_Sub, text = "Theme", sub = .Theme, icon = ui.Icon_Id.Theme},
			{cmd = .Settings_Open, text = "Settings", icon = ui.Icon_Id.Settings},
		},
	},
}

// The ☰ root (the titles folded into one button at a narrow width): one row per
// menu, each opening it as a submenu, so ☰ reaches every top-level menu and the
// keyboard walks it as it walks the bar (spec, batch 3's owed item).
menu_root_items := []Menu_Item {
	{cmd = .Menu_Sub, text = "File", sub = .File},
	{cmd = .Menu_Sub, text = "Edit", sub = .Edit},
	{cmd = .Menu_Sub, text = "View", sub = .View},
}

// Edit > Lines: reorder -- edit -- rewrap, the groups the flat Edit menu used.
menu_lines_items := []Menu_Item {
	{cmd = .Sort_Lines, text = "Sort lines", enabled = has_doc},
	{cmd = .Sort_Lines_Desc, text = "Sort lines Z to A", enabled = has_doc},
	{cmd = .Remove_Duplicate_Lines, text = "Remove duplicate lines", enabled = has_doc},
	sep,
	{cmd = .Duplicate_Line, text = "Duplicate line", enabled = has_doc},
	{cmd = .Delete_Line, text = "Delete line", enabled = has_doc},
	{cmd = .Join_Lines, text = "Join lines", enabled = has_doc},
	// The spec's middle group is five rows; split by kind (edit / move) to keep
	// the four-row rule, which menutest holds every table to.
	sep,
	{cmd = .Goto_Line, text = "Go to line…", enabled = has_doc},
	{cmd = .Move_Line_Up, text = "Move line up", enabled = has_doc},
	{cmd = .Move_Line_Down, text = "Move line down", enabled = has_doc},
	sep,
	{cmd = .Unwrap_Lines, text = "Unwrap lines", enabled = has_doc},
	{cmd = .Reflow_Paragraph, text = "Reflow paragraph", enabled = has_doc},
	{cmd = .Trim_Trailing_Whitespace, text = "Trim trailing whitespace", enabled = has_doc},
}

menu_case_items := []Menu_Item {
	{cmd = .Upper_Case, text = "UPPER CASE", enabled = has_doc},
	{cmd = .Lower_Case, text = "lower case", enabled = has_doc},
	{cmd = .Title_Case, text = "Title Case", enabled = has_doc},
}

// View > Markdown view: Write / Split / Read (Md_Mode Off / Split / Preview),
// the three states Ctrl+M cycles, as a radio set.
menu_md_items := []Menu_Item {
	{cmd = .Md_View_Set, text = "Write", payload = int(Md_Mode.Off), checked = is_md_mode, enabled = can_md_view},
	{cmd = .Md_View_Set, text = "Split", payload = int(Md_Mode.Split), checked = is_md_mode, enabled = can_md_view},
	{cmd = .Md_View_Set, text = "Read", payload = int(Md_Mode.Preview), checked = is_md_mode, enabled = can_md_view},
}

// The six types View > File type lists by name; the rest are one row away in
// the palette's list (More file types…), which names the current type when it
// is not one of these.
MENU_COMMON_TYPES :: [6]File_Type{.Plain, .Markdown, .Json, .Csv, .Log, .Xml}

menu_type_items := []Menu_Item {
	{cmd = .File_Type_Set, text = "Detect automatically", payload = -1, checked = is_type_row, enabled = has_text_doc},
	sep,
	{cmd = .File_Type_Set, payload = int(File_Type.Plain), checked = is_type_row, enabled = has_text_doc},
	{cmd = .File_Type_Set, payload = int(File_Type.Markdown), checked = is_type_row, enabled = has_text_doc},
	{cmd = .File_Type_Set, payload = int(File_Type.Json), checked = is_type_row, enabled = has_text_doc},
	{cmd = .File_Type_Set, payload = int(File_Type.Csv), checked = is_type_row, enabled = has_text_doc},
	{cmd = .File_Type_Set, payload = int(File_Type.Log), checked = is_type_row, enabled = has_text_doc},
	{cmd = .File_Type_Set, payload = int(File_Type.Xml), checked = is_type_row, enabled = has_text_doc},
	sep,
	{cmd = .Set_File_Type, text = "More file types…", enabled = has_text_doc},
}

// View > Encoding: what the Encoding menu was, under two headings. Same shape
// as before: Reopen_* re-decode the file, Enc_* set what Save writes (and are
// refused on a pseudo-tab by command_allowed_on, not by anything here).
menu_enc_items := []Menu_Item {
	{heading = true, text = "Reopen as"},
	{cmd = .Reopen_UTF8, text = "UTF-8", enabled = has_file},
	{cmd = .Reopen_UTF16LE, text = "UTF-16 LE", enabled = has_file},
	{cmd = .Reopen_CP1252, text = "Windows-1252", enabled = has_file},
	sep,
	{heading = true, text = "Save as"},
	{cmd = .Enc_UTF8, text = "UTF-8", checked = is_enc_utf8, enabled = has_doc},
	{cmd = .Enc_UTF16LE, text = "UTF-16 LE", checked = is_enc_utf16le, enabled = has_doc},
	{cmd = .Enc_CP1252, text = "Windows-1252", checked = is_enc_cp1252, enabled = has_doc},
}

menu_eol_items := []Menu_Item {
	{cmd = .Eol_CRLF, text = "Windows (CRLF)", checked = is_eol_crlf, enabled = has_doc},
	{cmd = .Eol_LF, text = "Unix (LF)", checked = is_eol_lf, enabled = has_doc},
}

menu_zoom_items := []Menu_Item {
	{cmd = .Zoom_In, text = "Zoom in"},
	{cmd = .Zoom_Out, text = "Zoom out"},
	{cmd = .Zoom_Reset}, // "Back to 100 % (now N %)", menu_item_label
}

// The rows a submenu row opens. Theme is generated (the themes folder can hold
// any number of files) into App-owned rows, the column filter's rule: a menu
// outlives the frame that opened it.
// Every row table in the product, by name: the bar menus, ☰'s root, every
// submenu (Theme generated now) and every context menu. menutest's reachability
// walk and the row checks read this, so a table added without being listed here
// is a table no check covers -- which is why it sits beside the tables.
Menu_Table :: struct {
	name:  string,
	items: []Menu_Item,
	ctx:   bool, // a context menu (its rows act on a captured target)
}

menu_tables :: proc(app: ^App) -> []Menu_Table {
	out := make([dynamic]Menu_Table, context.temp_allocator)
	for m in menus {append(&out, Menu_Table{m.title, m.items, false})}
	append(&out, Menu_Table{"☰", menu_root_items, false})
	for id in Menu_Sub_Id {
		if id == .None || id == .File || id == .Edit || id == .View {continue}
		append(&out, Menu_Table{fmt.tprintf("%v ▸", id), menu_sub_items(app, id), false})
	}
	ctx := [?]Menu_Table {
		{"editor", editor_ctx_items, true},
		{"editor (link)", editor_link_ctx_items, true},
		{"editor (Markdown)", editor_md_ctx_items, true},
		{"editor (Markdown, link)", editor_md_link_ctx_items, true},
		{"gutter", gutter_ctx_items, true},
		{"filter view", filter_ctx_items, true},
		{"filter view (link)", filter_link_ctx_items, true},
		{"table cell", table_cell_ctx_items, true},
		{"table header", table_header_menu_items, true},
		{"tab", tab_menu_items, true},
		{"preview", preview_menu_items, true},
		{"preview (link)", preview_link_menu_items, true},
		// The footer's flyouts. Context menus by machinery, but
		// they act on the active document like a bar menu (no captured target).
		{"footer encoding", footer_enc_items, false},
		{"footer line endings", footer_eol_items, false},
		{"footer line endings (mixed)", footer_eol_items_mixed, false},
		{"footer tab size", footer_tab_items, false},
	}
	for c in ctx {append(&out, c)}
	return out[:]
}

menu_sub_items :: proc(app: ^App, id: Menu_Sub_Id) -> []Menu_Item {
	switch id {
	case .None:
		return nil
	case .File:
		return menus[0].items
	case .Edit:
		return menus[1].items
	case .View:
		return menus[2].items
	case .Lines:
		return menu_lines_items
	case .Change_Case:
		return menu_case_items
	case .Md_View:
		return menu_md_items
	case .File_Type:
		return menu_type_items
	case .Encoding:
		return menu_enc_items
	case .Line_Endings:
		return menu_eol_items
	case .Zoom:
		return menu_zoom_items
	case .Theme:
		return menu_theme_items(app)
	}
	return nil
}

// --- View > Theme: generated ----------------------------------------------
MENU_THEME_MAX :: 24
MENU_THEME_NAME_MAX :: 64

// Follow Windows, the built-ins, then every .theme file, as the Settings row
// cycles them (theme_available_names), each a radio row; then what Follow
// Windows resolves to right now, as an information row. Rebuilt on every open,
// so a theme file saved while the app runs shows up the next time.
menu_theme_items :: proc(app: ^App) -> []Menu_Item {
	m := &app.menu
	names := theme_available_names(context.temp_allocator)
	n := 0
	for name in names {
		if n >= MENU_THEME_MAX {break}
		k := min(len(name), MENU_THEME_NAME_MAX)
		copy(m.theme_names[n][:], name[:k])
		m.theme_name_len[n] = k
		m.theme_items[n] = Menu_Item{cmd = .Theme_Set, payload = n, checked = is_theme_row}
		n += 1
	}
	m.theme_items[n] = sep
	n += 1
	info := fmt.bprintf(m.theme_info[:], "Windows is set to %s now", "Light" if g_system_light else "Dark")
	m.theme_items[n] = Menu_Item{text = info}
	n += 1
	return m.theme_items[:n]
}

menu_theme_name :: proc(app: ^App, i: int) -> string {
	if i < 0 || i >= MENU_THEME_MAX {return ""}
	return string(app.menu.theme_names[i][:app.menu.theme_name_len[i]])
}

// View > Theme > a name: what the Settings page's Theme row does, by name.
@(optimization_mode = "favor_size")
menu_theme_apply :: proc(app: ^App, i: int) {
	name := menu_theme_name(app, i)
	if name == "" {return}
	app.settings.theme_name = strings.clone(name)
	g_theme = theme_resolve(name)
	if rc := active_render_ctx; rc != nil {settings_apply(rc)}
	settings_save(app.settings)
}

@(private = "file")
@(optimization_mode = "favor_size")
is_theme_row :: proc(app: ^App, it: Menu_Item) -> bool {return menu_theme_name(app, it.payload) == app.settings.theme_name}

@(private = "file")
@(optimization_mode = "favor_size")
is_md_mode :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && doc_can_markdown(d) && int(d.md_mode) == it.payload
}

@(private = "file")
is_type_row :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil || d.kind != .Text {return false}
	// "Detect automatically" is ticked while nobody has named the type, beside the
	// type that was detected: the pair reads "detected, as CSV".
	if it.payload < 0 {return d.type_src != .User}
	return int(doc_file_type(d)) == it.payload
}

// The markdown preview's context menu (right click anywhere in the pane).
//
// the owner, live use 2026-08-06: *"i can't drag, right-click, etc, copy, anything
// on the preview"*. Three rows, and deliberately only three. The design says
// "read-only does not mean inert"; it does not mean a full editor menu, and
// every row here is something a reader of a rendered document actually does.
//
// The view row is the Markdown view ▸ submenu since Hearth batch 4,
// where it was Ctrl+M's cycle.
preview_menu_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Menu_Sub, text = "Markdown view", sub = .Md_View, enabled = can_md_view},
}

// The table header's context menu: its contents only. Nothing here opens it --
// the gesture that does must go through menu_open_target with a Header_Target
// (menu_header_target), which is the only thing that can aim these rows at a
// column. menu_open_target is the OTHER caller of the dropdown machinery `menus`
// above feeds, and its own
// comment explains why this has to be a package-level slice rather than
// something built per-open: a menu survives into the frame after the one that
// opened it, and main.odin's free_all(context.temp_allocator) runs once every
// frame, so a temp-allocated table would dangle by the time the next draw or
// hit-test read it.
//
// Six rows, three pairs, matching table.odin's Table_Sort operations one for
// one: table_sort_set (replace with a single key) for the first two,
// table_sort_add (compose a tie-breaker, or flip an existing key's direction
// in place) for "Then by", table_sort_drop for "Remove", table_sort_clear for
// "Clear". Nothing here writes doc.table_sort itself -- every row calls one of
// those four, which is the only thing allowed to.
table_header_menu_items := []Menu_Item {
	{cmd = .Table_Sort_Asc, enabled = in_table_view},
	{cmd = .Table_Sort_Desc, enabled = in_table_view},
	sep,
	{cmd = .Table_Sort_Then_Asc, enabled = can_then_by},
	{cmd = .Table_Sort_Then_Desc, enabled = can_then_by},
	{cmd = .Table_Sort_Remove, enabled = is_sort_key_col},
	sep,
	{cmd = .Table_Sort_Clear, enabled = has_live_sort},
	sep,
	{cmd = .Table_Filter_Open, enabled = in_table_view},
	{cmd = .Table_Filter_Clear, enabled = has_live_filter},
	sep,
	// Not a sort row, which is why it is behind its own separator. It is here
	// rather than in a top-level menu because it is a property of THIS TABLE and
	// this menu is already the per-table surface; a View-menu entry would be a
	// document-wide-looking control for a per-document answer.
	//
	// Checkable rather than a pair of rows: it is one yes/no about one file, and
	// the tick says which way it is currently answered -- including when the answer
	// came from the heuristic and the user has said nothing, which is the state
	// they most need to be able to see and disagree with.
	{cmd = .Table_First_Row_Is_Data, enabled = in_table_view, checked = first_row_is_data},
}

// Is line 0 currently being treated as data? Reads the RESOLVED flag, not the
// mode, so the tick reflects what is on screen whether the answer came from the
// user, from the family default or from table_detect_headerless.
@(private = "file")
first_row_is_data :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.table && d.table_headerless
}

// --- the tab strip's context menu ------------------------------------------
//
// Requested by a user, relayed by the owner: *"if you could right click the tabs to
// open the folder it's located in."* The action already existed --
// `plat.shell_reveal` is what a non-text link resolves to -- and the surface did
// not: there was no right-click on the strip at all.
//
// FOUR ROWS, DECIDED ONCE. `the project notes` warned that a tab menu invites
// every other per-tab command (close others, close to the right, copy path, pin)
// and that principle 3 says fight options, so the contents were settled with
// the owner before it was built rather than grown a row at a time. Reveal answers the
// request; Copy Path is the other thing anyone actually wants from a tab; the two
// closes are what every editor's tab menu has. Pin and Close to the Right were
// considered and left out -- pin is real state with its own ordering rules, not
// another row.
//
// The two file rows are GRAYED with a reason on a tab that has no file on disk,
// rather than hidden: a menu that changes shape per tab defeats muscle memory,
// and the disabled-reason column already exists for exactly this (it is what the
// table's sort menu uses to explain a dead row).
@(private = "file")
tab_has_path :: proc(app: ^App) -> bool {
	d, _, ok := menu_target_tab(app)
	return ok && d.path != ""
}

// More than one tab open? Close Others is dead on a single tab -- there are no
// others -- and saying so is better than a row that appears to do nothing.
@(private = "file")
tab_has_others :: proc(app: ^App) -> bool {
	return app != nil && app_live_count(app) > 1
}

// The document the tab menu targets and its CURRENT slot, found by gen. One
// producer, so the enabled predicates, the disabled reasons and the four commands
// cannot disagree about which tab is being acted on. It replaced a stored slot
// index (`ctx_tab`), which a close-then-open between the open and the pick
// silently re-aimed at whatever document landed in that slot.
menu_target_tab :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool) {
	if app == nil || app.menu.target.surface != .Tab {return nil, -1, false}
	return menu_target_doc(app)
}

// The column a header or column-filter menu targets. ok=false when the target is
// not a column, or is stale (menu_target_valid), so a .Menu command never acts on
// a column of a document other than the one right-clicked.
menu_target_col :: proc(app: ^App) -> (col: int, ok: bool) {
	if app == nil {return 0, false}
	s := app.menu.target.surface
	// A grid CELL's menu aims its sort and filter rows at the cell's column.
	if s == .Table_Cell {
		c, is_c := app.menu.target.v.(Cell_Target)
		if !is_c || !menu_target_valid(app) {return 0, false}
		return c.col, true
	}
	if s != .Table_Header && s != .Table_Filter {return 0, false}
	h, is_h := app.menu.target.v.(Header_Target)
	if !is_h || !menu_target_valid(app) {return 0, false}
	return h.col, true
}

// The cell a grid cell's menu targets, and its document; ok=false when the target
// is not a cell or is stale (menu_target_valid: the row moved, the bytes moved,
// the tab is not in front).
menu_target_cell :: proc(app: ^App) -> (doc: ^Document, c: Cell_Target, ok: bool) {
	if app == nil || app.menu.target.surface != .Table_Cell {return}
	cc, is_c := app.menu.target.v.(Cell_Target)
	if !is_c || !menu_target_valid(app) {return}
	d, _, _ := menu_target_doc(app)
	return d, cc, true
}

// menu_target_cell for command_dispatch: with the notice when stale.
@(optimization_mode = "favor_size")
menu_cmd_cell :: proc(app: ^App) -> (doc: ^Document, c: Cell_Target, ok: bool) {
	doc, c, ok = menu_target_cell(app)
	if !ok {app_note(app, MENU_TARGET_STALE_NOTE)}
	return
}

// The target of a press on grid cell (r, col) of the active document, as
// frame_context_press and the keyboard opener capture it. ok=false when row r
// does not exist. The cell's editing span comes from table_field_at's own
// answer (-1 when it refuses the cell); the row's line from table_row_start, the
// producer the draw and the hit-test step through.
@(optimization_mode = "favor_size")
menu_cell_target :: proc(d: ^Document, r, col: int) -> (tg: Menu_Target, ok: bool) {
	if d == nil || !d.table || r < 0 || col < 0 {return}
	p, pok := table_row_start(d, r)
	if !pok {return}
	c := Cell_Target{row = r, col = col, fs = -1, fe = -1, line = p, line_start = table_row_is_line_start(d, p)}
	if fok, fs, fe, _ := table_cell_span(d, r, col); fok {c.fs, c.fe = fs, fe}
	return {surface = .Table_Cell, doc_gen = d.gen, epoch = d.offset_epoch, v = c}, true
}

// The filter view's target from filter_target_at / filter_target_caret's answer,
// after the press rule has run (the live filter selection is what is captured).
menu_filter_target :: proc(d: ^Document, ft: Filter_Target) -> Menu_Target {
	f := Filter_Row_Target {
		off        = ft.off,
		line_start = ft.row.line_start,
		anchor     = d.fsel.anchor,
		caret      = d.fsel.caret,
		on         = filter_sel_live(d),
		all        = d.fsel.all,
		focus      = d.fsel.focus,
		filter_gen = d.filter_gen,
	}
	return {surface = .Filter, doc_gen = d.gen, epoch = d.offset_epoch, v = f}
}

// The column a .Menu table command acts on, for command_dispatch: nothing on a
// document that is not a grid (the arms' old `doc.table` guard), and a refusal
// WITH the notice when the target has gone stale -- a reload, an edit or a tab
// switch since the menu opened -- rather than a sort of whatever column 0 is now.
@(optimization_mode = "favor_size")
menu_cmd_col :: proc(app: ^App, doc: ^Document) -> (col: int, ok: bool) {
	if doc == nil || !doc.table {return 0, false}
	col, ok = menu_target_col(app)
	if !ok {app_note(app, MENU_TARGET_STALE_NOTE)}
	return
}

// menu_target_tab for command_dispatch: the same answer, with the notice when the
// tab the menu was opened on has gone.
@(optimization_mode = "favor_size")
menu_cmd_tab :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool) {
	doc, slot, ok = menu_target_tab(app)
	if !ok {app_note(app, MENU_TARGET_STALE_NOTE)}
	return
}

// A header (or its filter dropdown's) target on column `col` of the active
// document. The chevron, the header right-press and the tests all build it here.
@(optimization_mode = "favor_size")
menu_header_target :: #force_no_inline proc(app: ^App, col: int, surface := Menu_Surface.Table_Header) -> Menu_Target {
	d := app_active(app)
	if d == nil {return {}}
	return {surface = surface, doc_gen = d.gen, epoch = d.offset_epoch, v = Header_Target{col = col}}
}

tab_menu_items := []Menu_Item {
	{cmd = .Tab_Reveal, text = "Show in File Explorer", enabled = tab_has_path},
	{cmd = .Tab_Copy_Path, text = "Copy file path", enabled = tab_has_path},
	sep,
	{cmd = .Tab_Close_This, text = "Close tab"},
	{cmd = .Tab_Close_Others, text = "Close other tabs", enabled = tab_has_others},
}

// --- context menus: the target model -----------------
//
// A context menu acts on a Menu_Target CAPTURED WHEN IT OPENS -- never on "the
// active document's caret, later". The caret is the wrong thing to act on: the
// find worker's first merge can move the selection under an open menu, and a tab
// switch, a reload or a close can replace the document outright. The target
// names its document BY GEN (palette_pick_target's precedent), never by pointer:
// a stored ^Document is the v0.92.0 use-after-free class, and a gen that no live
// document carries is simply a stale target, which every reader refuses.
Menu_Surface :: enum u8 {
	None,
	Tab,
	Table_Header,
	Table_Filter, // the column filter's dropdown, opened from the header menu
	Editor,
	Gutter,
	Preview,
	Table_Cell,
	Filter,
}

// The editor's: the press offset and the selection the press left (kept when the
// press landed inside it, collapsed to the press otherwise). `block`: a live
// column rectangle was kept, and anchor/cursor are not the selection -- the
// rectangle's corners are, and they are captured so a pick can put the
// RECTANGLE back (find's first merge clears a block without moving an offset).
Text_Target :: struct {
	off:            int,
	anchor, cursor: int,
	block:          bool,
	block_anchor_line_start, block_anchor_cell: int,
	block_cursor_line_start, block_cursor_cell: int,
}

// The gutter's: the line the press selected.
Gutter_Target :: struct {
	line_start:     int,
	anchor, cursor: int,
}

// The preview's selection as the press left it.
Preview_Target :: struct {
	a, b:     Md_Pos,
	on:       bool,
	// The HTML reader's shadow generation (html_gen) at the press: a, b name spans
	// of THAT shadow, so a target from before a rebuild is refused after it.
	html_gen: u64,
}

Header_Target :: struct {
	col: int,
}

Tab_Target :: struct {
	slot: int,
}

// A grid cell (table_cell_under's row and column). `line` is the row's start as
// table_row_start answered at capture: a sort, a filter change or an edit that
// moves a different line into that visible row refuses the pick
// (menu_target_valid) instead of copying or filtering by the row now there.
// fs/fe are table_field_at's span, -1 when the cell is refused for editing (a
// continuation row, a capped row, an open quote) -- Copy Cell and Copy Row still
// act on what the row SHOWS there. `line_start`: the row begins a real line
// rather than a capped line's continuation segment, which the column filter's
// row model (real line starts only) can name.
Cell_Target :: struct {
	row, col:   int,
	fs, fe:     int,
	line:       int,
	line_start: bool,
}

// The filter view's: the row under the press (or the filter caret's, from the
// keyboard), and the filter selection as the press left it -- kept when the press
// landed inside it, collapsed to the press otherwise. filter_gen at capture: a
// query change restarts the search and refuses the pick. The hidden DOCUMENT
// caret is nowhere in here, by design: nothing this menu runs may move it.
Filter_Row_Target :: struct {
	off, line_start:  int,
	anchor, caret:    int,
	on, all, focus:   bool,
	filter_gen:       u64,
}

Menu_Target :: struct {
	surface:  Menu_Surface,
	doc_gen:  u64, // the target document, found BY GEN; never a stored pointer
	epoch:    u64, // doc.offset_epoch at capture
	v:        union {
		Text_Target,
		Gutter_Target,
		Preview_Target,
		Header_Target,
		Tab_Target,
		Cell_Target,
		Filter_Row_Target,
	},
	// The link under the pointer when the menu opened (links_hit over
	// links_layout, or md_preview_link_at -- the producers the underline and the
	// Ctrl+click read; never a second detection). `link` is rebased onto the copy
	// of its own text in Menu_State.link_buf (link_len bytes, start 0), so Open
	// Link opens THAT link however the caret or the view moves after the open.
	has_link: bool,
	link:     Link,
	link_len: int,
}

// What a pick says when its target has gone: a reload, an edit, a close or a
// query change since the menu opened. Never a silent no-op, and never "act on
// whatever is there now".
MENU_TARGET_STALE_NOTE :: "The text under the menu changed. Right-click again."

// The editor text's menu. Fixed skeleton: Cut and Copy gray without a
// selection rather than disappearing. Cut from the list on purpose (principle 3):
// Undo/Redo, Delete, the text operations, Word Wrap, bookmarks -- each has a chord
// and a menu-bar home.
editor_ctx_items := []Menu_Item {
	{cmd = .Undo, enabled = can_undo, icon = ui.Icon_Id.Undo},
	sep,
	{cmd = .Cut, enabled = target_has_sel, icon = ui.Icon_Id.Cut},
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Paste, enabled = has_doc, icon = ui.Icon_Id.Paste},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Insert_Time_Date, text = "Time and date", enabled = has_doc},
	sep,
	// Both seed their query from the selection the target carries (find_seed reads
	// the selection menu_target_apply has just put back) -- or, with none, from
	// the word under the pointer, which the label names (menu_ctx_word).
	{cmd = .Find_Open, text = "Find…", enabled = has_doc, icon = ui.Icon_Id.Search},
	{cmd = .Filter_Open, text = "Show only matching lines", enabled = has_doc, icon = ui.Icon_Id.Lines},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
}

// The editor's menus on a Markdown tab: Markdown view ▸ joins them.
// Separate slices, not a row hidden by a predicate, for the reason the link
// variant below gives; menu_open_target picks them (menu_ctx_variant).
editor_md_ctx_items := []Menu_Item {
	{cmd = .Undo, enabled = can_undo, icon = ui.Icon_Id.Undo},
	sep,
	{cmd = .Cut, enabled = target_has_sel, icon = ui.Icon_Id.Cut},
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Paste, enabled = has_doc, icon = ui.Icon_Id.Paste},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Insert_Time_Date, text = "Time and date", enabled = has_doc},
	sep,
	{cmd = .Find_Open, text = "Find…", enabled = has_doc, icon = ui.Icon_Id.Search},
	{cmd = .Filter_Open, text = "Show only matching lines", enabled = has_doc, icon = ui.Icon_Id.Lines},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
	sep,
	{cmd = .Menu_Sub, text = "Markdown view", sub = .Md_View, enabled = can_md_view},
}

editor_md_link_ctx_items := []Menu_Item {
	{cmd = .Undo, enabled = can_undo, icon = ui.Icon_Id.Undo},
	sep,
	{cmd = .Cut, enabled = target_has_sel, icon = ui.Icon_Id.Cut},
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Paste, enabled = has_doc, icon = ui.Icon_Id.Paste},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Insert_Time_Date, text = "Time and date", enabled = has_doc},
	sep,
	{cmd = .Find_Open, text = "Find…", enabled = has_doc, icon = ui.Icon_Id.Search},
	{cmd = .Filter_Open, text = "Show only matching lines", enabled = has_doc, icon = ui.Icon_Id.Lines},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
	sep,
	{cmd = .Menu_Sub, text = "Markdown view", sub = .Md_View, enabled = can_md_view},
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// The same menu when the press landed on a link or a file path (spec: only
// rows about what is under the pointer appear or disappear). A second slice
// rather than a row hidden by a predicate, so every row index of a shown menu is
// a row on screen -- the driver's `ctxmenu.item[k]` and the keyboard walk both
// index the slice.
editor_link_ctx_items := []Menu_Item {
	{cmd = .Undo, enabled = can_undo, icon = ui.Icon_Id.Undo},
	sep,
	{cmd = .Cut, enabled = target_has_sel, icon = ui.Icon_Id.Cut},
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Paste, enabled = has_doc, icon = ui.Icon_Id.Paste},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Insert_Time_Date, text = "Time and date", enabled = has_doc},
	sep,
	{cmd = .Find_Open, text = "Find…", enabled = has_doc, icon = ui.Icon_Id.Search},
	{cmd = .Filter_Open, text = "Show only matching lines", enabled = has_doc, icon = ui.Icon_Id.Lines},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
	sep,
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// The gutter's menu. The press selected the line, so these act on it.
gutter_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Cut, enabled = target_has_sel, icon = ui.Icon_Id.Cut},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
}

// The filter view's menu. Every row acts on the FILTER caret and
// selection the target carries, or leaves the filter on purpose (Go to Line in
// Document is Enter's .Filter_Jump): the hidden document caret never moves --
// filter_cmd_class holds each command to that and filterkeytest runs every row
// from list focus. Show Context sits between the two separators, where the
// context-lines spec reserved it: checkable, and it anchors on the row that was
// pressed (menu_run_pick) so that row stays where it is on screen.
filter_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Filter_Jump, enabled = has_doc},
	{cmd = .Filter_Context_Toggle, checked = is_show_context, enabled = has_doc},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
}

filter_link_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Filter_Jump, enabled = has_doc},
	{cmd = .Filter_Context_Toggle, checked = is_show_context, enabled = has_doc},
	{cmd = .Hide_Lines, text = "Hide lines with…", enabled = can_hide},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// The grid cell's menu (spec, C7, with the owner's 2026-12-09 change: Filter
// to This Value is in). Every row is aimed at the CELL the press landed on
// through its Cell_Target -- the sorts at its column (menu_target_col), the
// copies at its row and field, the value filter at both -- never at a cell that
// is open for editing (the press settled it) or at a live caret, which the grid
// does not have.
table_cell_ctx_items := []Menu_Item {
	{cmd = .Copy_Cell, enabled = target_is_cell},
	{cmd = .Copy_Row, enabled = target_is_cell},
	sep,
	{cmd = .Table_Sort_Asc, enabled = in_table_view},
	{cmd = .Table_Sort_Desc, enabled = in_table_view},
	sep,
	{cmd = .Table_Filter_Open, enabled = in_table_view},
	{cmd = .Table_Filter_To_Value, enabled = can_filter_to_value},
	{cmd = .Table_Filter_Clear, enabled = has_live_filter},
}

// The preview's menu with the press on a link.
preview_link_menu_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel, icon = ui.Icon_Id.Copy},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Menu_Sub, text = "Markdown view", sub = .Md_View, enabled = can_md_view},
	sep,
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// Does the TARGET carry a selection? Not the active document's live one: the
// rows describe what the pick will act on, and that is the captured selection
// menu_target_apply re-imposes.
@(private = "file")
@(optimization_mode = "favor_size")
target_has_sel :: proc(app: ^App) -> bool {
	switch v in app.menu.target.v {
	case Text_Target:
		return v.block || v.anchor != v.cursor
	case Gutter_Target:
		return v.anchor != v.cursor
	case Preview_Target:
		return v.on && !md_pos_eq(v.a, v.b)
	case Filter_Row_Target:
		return v.on && (v.all || v.anchor != v.caret)
	case Header_Target, Tab_Target, Cell_Target:
	}
	return false
}

@(private = "file")
target_has_link :: proc(app: ^App) -> bool {return app.menu.target.has_link}

@(private = "file")
target_is_cell :: proc(app: ^App) -> bool {
	_, is_c := app.menu.target.v.(Cell_Target)
	return is_c && in_table_view(app)
}

// Filter to This Value names the value through the column filter's own row
// model, whose rows are REAL line starts: a capped line's continuation segment
// is not one of its rows and has no value it could tick.
@(private = "file")
can_filter_to_value :: proc(app: ^App) -> bool {
	c, is_c := app.menu.target.v.(Cell_Target)
	return is_c && c.line_start && in_table_view(app)
}

// Copy `text` (the link text a press found) into the menu's own buffer and point
// the target at it, rebased to start 0. The hit's text is temp-allocated and the
// menu outlives the frame.
@(optimization_mode = "favor_size")
menu_target_link :: proc(app: ^App, tg: ^Menu_Target, text: string, l: Link) {
	if l.start < 0 || l.len <= 0 || l.start + l.len > len(text) || l.len > len(app.menu.link_buf) {return}
	copy(app.menu.link_buf[:], text[l.start:l.start + l.len])
	tg.has_link = true
	tg.link = l
	tg.link.start = 0
	tg.link_len = l.len
}

// The captured link's text, for Open_Link_At.
menu_target_link_text :: proc(app: ^App) -> string {
	return string(app.menu.link_buf[:clamp(app.menu.target.link_len, 0, len(app.menu.link_buf))])
}

// A target on a DOCUMENT surface must be the active document; a tab menu's need
// not be (it names its tab, and the strip activates it anyway).
@(private = "file")
menu_surface_on_doc :: proc(s: Menu_Surface) -> bool {
	#partial switch s {
	case .None, .Tab:
		return false
	}
	return true
}

// The target's document, by gen over app.docs, or ok=false when none carries it.
@(optimization_mode = "favor_size")
menu_target_doc :: #force_no_inline proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool) {
	if app == nil || app.menu.target.surface == .None {return nil, -1, false}
	for d, i in app.docs {
		if d != nil && d.gen == app.menu.target.doc_gen {return d, i, true}
	}
	return nil, -1, false
}

// Is the target still the thing that was right-clicked? Its document is live by
// gen; on a document surface it is the ACTIVE document; and no write that can move
// a byte offset has happened since (offset_epoch -- an append does not count).
@(optimization_mode = "favor_size")
menu_target_valid :: proc(app: ^App) -> bool {
	d, slot, ok := menu_target_doc(app)
	if !ok {return false}
	if menu_surface_on_doc(app.menu.target.surface) {
		if slot != app.active {return false}
		if d.offset_epoch != app.menu.target.epoch {return false}
	}
	#partial switch v in app.menu.target.v {
	case Filter_Row_Target:
		// A query change restarts the search (filter_gen): the rows the press
		// named are not the rows on screen any more. An append keeps gen.
		if !filter_list_owns(d) || d.filter_gen != v.filter_gen {return false}
	case Cell_Target:
		// The visible row still holds the line that was right-clicked. A sort, a
		// filter change or a commit that reorders puts another line there without
		// moving any byte, so offset_epoch alone cannot see it.
		if !d.table {return false}
		p, ok := table_row_start(d, v.row)
		if !ok || p != v.line {return false}
	case Preview_Target:
		if v.html_gen != html_gen(d) {return false}
	}
	return true
}

// Put the captured selection back on the target document before an .Active
// command runs, so the existing command reads exactly what was right-clicked.
// Refuses -- with the notice, and returns false -- when the target is stale.
menu_target_apply :: proc(app: ^App) -> bool {
	if !menu_target_valid(app) {
		app_note(app, MENU_TARGET_STALE_NOTE)
		return false
	}
	d, _, _ := menu_target_doc(app)
	switch v in app.menu.target.v {
	case Text_Target:
		if v.block {
			// The RECTANGLE goes back, corners and all, not a collapsed caret: find's
			// first merge (find_select_current) clears a block without bumping
			// offset_epoch, and re-imposing anchor/cursor alone made Cut and Copy do
			// nothing and Paste insert at a point. The epoch check above says the
			// corners' byte offsets still mean what they meant; a view the rectangle
			// cannot live in (filter, wrap) means it cannot be restored -- refuse.
			if d.filter || doc_wraps(d) {
				app_note(app, MENU_TARGET_STALE_NOTE)
				return false
			}
			md_sel_clear(md_pdoc(d))
			d.anchor, d.cursor = v.anchor, v.cursor
			d.block = true
			d.block_anchor_line_start, d.block_anchor_cell = v.block_anchor_line_start, v.block_anchor_cell
			d.block_cursor_line_start, d.block_cursor_cell = v.block_cursor_line_start, v.block_cursor_cell
			break
		}
		if block_active(d) {block_clear(d)}
		md_sel_clear(md_pdoc(d)) // one live selection per window
		d.anchor, d.cursor = v.anchor, v.cursor
	case Gutter_Target:
		if block_active(d) {block_clear(d)}
		md_sel_clear(md_pdoc(d))
		d.anchor, d.cursor = v.anchor, v.cursor
	case Preview_Target:
		pd := md_pdoc(d)
		pd.md_sel_a, pd.md_sel_b, pd.md_sel_on = v.a, v.b, v.on
		if v.on {d.anchor = d.cursor} // the editor's goes, per the one-selection rule
	case Filter_Row_Target:
		// The FILTER caret and selection go back, exactly as captured (the
		// filter_return_apply shape: a direct restore, valid because the gen check
		// above says the list is the one they were written against). The document
		// caret is not touched -- it is hidden, and nothing here may move it.
		d.fsel.on, d.fsel.all, d.fsel.focus = v.on, v.all, v.focus
		d.fsel.anchor, d.fsel.caret = v.anchor, v.caret
		d.fsel.gen = d.filter_gen
		md_sel_clear(md_pdoc(d))
	case Header_Target, Tab_Target, Cell_Target:
	}
	return true
}

// The ONE route from a picked row to its command, for the click and for Enter
// alike: close (unless the row is a checkbox that stays open), re-impose the
// target for an .Active command picked on a document surface, dispatch. A bar
// dropdown's target is .None, so its rows dispatch exactly as they always did.
@(optimization_mode = "favor_size")
menu_run_pick :: proc(app: ^App, it: Menu_Item, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) {
	// Asked BEFORE the close: `target` outlives menu_close on purpose (the .Menu
	// commands read it after), so only `ctx` says whether THIS pick came off a
	// context menu. A bar row's pick -- or the bar's Commands item, which arrives
	// here with the menu already closed -- must never re-impose a stale target.
	from_ctx := app.menu.ctx
	if !command_keeps_menu_open(it.cmd) {menu_close(app)}
	app.menu.ctx_payload = it.payload
	if it.cmd == .None {return}
	// A command picked off a menu that a focused title opened: the keys go where
	// the command leaves them (the text, a new tab), not back to the title row.
	// Esc out of the menu runs nothing and keeps the title's focus.
	if it.cmd != .Menu_Sub && !command_keeps_menu_open(it.cmd) {app.focus = {}}
	if from_ctx && command_table[it.cmd].target == .Active && menu_surface_on_doc(app.menu.target.surface) {
		// "Name the word": with no selection, Find and Show only
		// matching lines act on the word their label names -- the target's
		// selection becomes that word before it is put back.
		if it.cmd == .Find_Open || it.cmd == .Filter_Open {
			if tt, is_t := app.menu.target.v.(Text_Target); is_t && !tt.block && tt.anchor == tt.cursor {
				if d, _, ok := menu_target_doc(app); ok {
					if lo, hi, wok := word_range_at(d, tt.off); wok {
						tt.anchor, tt.cursor = lo, hi
						app.menu.target.v = tt
					}
				}
			}
		}
		if !menu_target_apply(app) {return}
		// The gutter's Toggle Bookmark acts on the LINE whose number was clicked,
		// not on the caret's line: with a multi-line selection kept (the gutter
		// press rule), the caret sits at one end of it, and the command's own
		// caret-line rule would mark a line the user did not point at.
		if g, is_g := app.menu.target.v.(Gutter_Target); is_g && it.cmd == .Bookmark_Toggle {
			d, _, _ := menu_target_doc(app)
			if _, ok := doc_bookmark_toggle_at(d, g.line_start); !ok {
				app_note(app, "Bookmarks are not available here. The line is too far into a very large file.")
			}
			return
		}
		// The filter view's the same way: a press inside a kept multi-row selection
		// leaves the filter caret at one END of it, and the mark belongs on the row
		// that was pointed at. Still the filter's row, never the hidden caret's.
		if f, is_f := app.menu.target.v.(Filter_Row_Target); is_f && it.cmd == .Bookmark_Toggle {
			d, _, _ := menu_target_doc(app)
			if _, ok := doc_bookmark_toggle_at(d, f.line_start); !ok {
				app_note(app, "Bookmarks are not available here. The line is too far into a very large file.")
			}
			return
		}
		// Show Context anchors on that same pressed row: "right-click
		// and inspect the surrounding lines" means the row under the pointer stays
		// put while its neighbors open around it.
		if f, is_f := app.menu.target.v.(Filter_Row_Target); is_f && it.cmd == .Filter_Context_Toggle {
			d, _, _ := menu_target_doc(app)
			filter_context_toggle(d, t, rows, f.line_start)
			return
		}
	}
	command_dispatch(it.cmd, ev, app, w, t, rows)
}

// A RIGHT press while a menu or the palette is up, before anything else reads it
// (main.odin calls this ahead of menu_hit_test). Over the palette: it dismisses
// the palette and is consumed -- no menu opens over a dismissed modal. Inside an
// open dropdown: ignored. Anywhere else: the menu closes and the press is LEFT for
// frame_context_press, so a right-click elsewhere reopens the menu at the new
// point in one gesture, the way native context menus behave.
menu_right_press_overlays :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window, w, h: f32) {
	if !win.mouse_right_pressed {return}
	if app.palette.active {
		palette_close(app)
		win.mouse_right_pressed = false
		return
	}
	if !menu_is_active(app) {return}
	if menu_dropdown_active(app) && menu_dropdown_hit(t, app, f32(win.mouse_x), f32(win.mouse_y), w, h) {
		win.mouse_right_pressed = false
		return
	}
	menu_close(app)
}

// Open a context menu on `tg` at (x, y), the point before menu_layout's edge
// rules. Only a KEYBOARD open pre-arms a row (the `item` field's contract): a
// mouse-opened menu has no accent row until an arrow key gives it one.
//
// `items` is not copied, so it must outlive the menu: a package-level slice or
// one App owns, never a temp_allocator build -- free_all runs once per frame and
// a menu by definition survives into the next frame's draw and hit-test.
@(optimization_mode = "favor_size")
menu_open_target :: proc(app: ^App, items: []Menu_Item, x, y: f32, tg: Menu_Target, keyboard := false) {
	items := menu_ctx_variant(app, items, tg)
	app.menu.root = false
	app.menu.depth = 0
	app.menu.pend = false
	app.menu.mode = false
	app.menu.open = -1
	app.menu.query_len = 0 // a search box starts empty on every open
	app.menu.ctx = true
	app.menu.fly = false // footer_open_flyout sets it after this returns
	app.menu.sel = false // sheet_select_open sets it after this returns
	app.menu.ctx_items = items
	app.menu.ctx_x = x
	app.menu.ctx_y = y
	app.menu.target = tg
	app.menu.ctx_kbd = keyboard
	app.menu.item = menu_step_items(app, items, -1, 1) if keyboard else -1
	app.menu.hover = -1
	app.menu.top = 0
	app.menu.item_scrolled = -2
	app.menu.rows = 0
}

// The editor's menu on a Markdown or HTML tab carries Markdown view ▸ (spec; the HTML reader's views are the Markdown views, HTML reader spec, and
// the title stays "Markdown view", Q5). The callers name the plain tables; the
// variant is chosen here, by the target's document's TYPE (an untitled buffer
// gets the plain menu), so the four opening sites cannot disagree.
@(private = "file")
menu_ctx_variant :: proc(app: ^App, items: []Menu_Item, tg: Menu_Target) -> []Menu_Item {
	if tg.surface != .Editor || len(items) == 0 {return items}
	d: ^Document
	for x in app.docs {if x != nil && x.gen == tg.doc_gen {d = x;break}}
	if d == nil || d.kind != .Text || FILE_TYPES[doc_file_type(d)].reader == .None {return items}
	if raw_data(items) == raw_data(editor_ctx_items) {return editor_md_ctx_items}
	if raw_data(items) == raw_data(editor_link_ctx_items) {return editor_md_link_ctx_items}
	return items
}

// The word an editor context menu names: the target's selection
// when it is one line, else the word under the press. ok=false with neither --
// then the rows read "Find…" and "Show only matching lines".
@(optimization_mode = "favor_size")
menu_ctx_word :: proc(app: ^App) -> (word: string, ok: bool) {
	tt, is_t := app.menu.target.v.(Text_Target)
	if !is_t || tt.block {return}
	d, _, dok := menu_target_doc(app)
	if !dok || d.kind != .Text {return}
	lo, hi := min(tt.anchor, tt.cursor), max(tt.anchor, tt.cursor)
	if lo == hi {
		wlo, whi, wok := word_range_at(d, tt.off)
		if !wok {return}
		lo, hi = wlo, whi
	}
	if hi - lo > FIND_SEED_MAX || hi > d.pt.length {return}
	buf := make([]u8, hi - lo, context.temp_allocator)
	if base.pt_read(&d.pt, lo, buf) != len(buf) {return}
	for c in buf {if c == '\n' || c == '\r' {return}} // a multi-line selection names nothing
	return string(buf), true
}

// Cut to 24 characters with an end ellipsis.
@(optimization_mode = "favor_size")
menu_quote_24 :: proc(s: string) -> string {
	n := 0
	for _, i in s {
		if n == 24 {return fmt.tprintf("%s…", s[:i])}
		n += 1
	}
	return s
}

// The target of an EDITOR press at `off`, as frame_context_press leaves it.
menu_editor_target :: proc(d: ^Document, off: int) -> Menu_Target {
	tt := Text_Target{off = off, anchor = d.anchor, cursor = d.cursor, block = block_active(d)}
	if tt.block {
		tt.block_anchor_line_start, tt.block_anchor_cell = d.block_anchor_line_start, d.block_anchor_cell
		tt.block_cursor_line_start, tt.block_cursor_cell = d.block_cursor_line_start, d.block_cursor_cell
	}
	return {surface = .Editor, doc_gen = d.gen, epoch = d.offset_epoch, v = tt}
}

// Menu bar / dropdown state. `mode` is menu-bar keyboard mode with nothing open
// (what a bare Alt tap gives you); `open` is the index of the open dropdown.
Menu_State :: struct {
	mode: bool,
	// (`revealed` -- the hidden menu bar shown by an Alt tap -- went with Hearth
	// batch 3: the menus are always in the title bar or their own row now.)
	open: int, // -1 = no dropdown
	// THE KEYBOARD CURSOR within the open dropdown, and what Enter runs. -1 when
	// there is none, which is the normal state of a MOUSE-opened menu -- only the
	// keyboard-open path (menu_open_at, `mode = true`) pre-arms it, so an accent
	// row never appears on a menu you opened by clicking.
	item: int,
	// WHERE THE POINTER IS, and nothing else: purely visual, -1 when off the rows.
	// Split from `item` on 2026-08-04. menu_hover_item runs every frame off the
	// live cursor and used to write `item` directly, which conflated "the mouse is
	// over this" with "Enter will run this" -- the same defect the palette had, and
	// the UI design 6 asks for them to be two colors precisely because they are two
	// states. **Not zero-initialized to a valid row**: every place that sets
	// `item = -1` sets this too, or row 0 draws as hovered before the pointer has
	// been anywhere near it.
	hover: int,
	// A key was pressed and the pointer has not moved since. A pointer at rest must not
	// take back what the key did: the title it lies on would open its menu again, and
	// the row it lies on its submenu.
	keyed: bool,
	// First visible row when the dropdown is taller than the window. Without
	// scrolling, items past the clip were simply unreachable — on a short window
	// the last entries of the Edit menu could not be seen or selected at all.
	top:  int,
	rows: int, // rows drawn last frame; the hit-test must use the same count

	// Context-menu mode: the same draw/hit-test/scroll machinery as the bar
	// dropdown, anchored to a point instead of a bar title (a right-click on a
	// table column header — Task 5). Kept as its own bool + slice rather than
	// repurposing `open` as an index into ctx_items, because `open` also
	// selects which bar title lights up in menu_draw, and a context menu has
	// no bar title to light.
	ctx:       bool,
	ctx_items: []Menu_Item,
	ctx_x:     f32, // anchor, top-left, before menu_layout's edge rules
	ctx_y:     f32,
	// What the context menu acts on (Menu_Target, above). Written by
	// menu_open_target, zeroed by menu_open_at, and read by the .Menu commands in
	// command_dispatch, which run AFTER the menu that picked them has closed --
	// which is why menu_close must not clear it; see menu_close. It replaced
	// ctx_col (a column) and ctx_tab (a slot index), both of which survived the
	// document they described.
	target:    Menu_Target,
	// The picked row's Menu_Item.payload, left here by menu_run_pick for the same
	// reason `target` is: the command runs after the menu has closed, so anything
	// it needs from the row has to outlive the menu.
	ctx_payload: int,
	// The captured link's text (Menu_Target.link_len bytes; menu_target_link).
	// Here rather than in the target so a Menu_Target stays small to pass by
	// value; it outlives the menu's close for the same reason `target` does.
	link_buf:    [LINK_SCAN_CAP]u8,
	// The context menu was opened from the keyboard. Only that open pre-arms a
	// row; kept so a reopen of the same menu (the filter's) can honor it.
	ctx_kbd:   bool,
	// A FOOTER FLYOUT: this context menu hangs above a footer
	// cell (ui .Above) instead of at a point. The cell is kept as its right edge's
	// distance from the window's right edge and its width, which is how the footer
	// places it, so menu_chain rebuilds the anchor at any window size.
	fly:       bool,
	fly_rx:    f32,
	fly_w:     f32,
	// A SETTINGS SELECT's panel: this context menu hangs under
	// the select box it was opened from (ui .Below), as spec asks. The box
	// is kept in window pixels; settings_sheet.odin reopens nothing on a resize --
	// the sheet's own layout moves, and the panel follows the stored box until
	// it closes, which is the next click anywhere outside it.
	sel:       bool,
	sel_box:   ui.Rect,

	// The column filter dropdown's search box. A fixed buffer, not a [dynamic]u8:
	// it lives on the App for the life of the process and this is a filter over a
	// list of column values, where a query past a line's worth of text has already
	// stopped narrowing anything.
	//
	// UNLIKE target and ctx_payload, this IS cleared on close -- it is read only
	// while the dropdown is open (menu_filter_items), so a stale query would
	// silently pre-filter the next column's values.
	query:       [128]u8,
	query_len:   int,
	find_at:     int, // the first value of the column that was not looked at (menu_filter_more)
	found_n:     int, // ...and how many before it have the query
	found_label: [64]u8,
	filter_made: int, // which filter the rows are of (Table_Filter.made), and the highlighted value
	value:       [RENDER_LINE_CAP]u8,
	value_n:     int,
	// Where the search row's label is BUILT. Its own buffer because Menu_Item.text
	// is a borrowed string that has to outlive the frame, and the obvious way to
	// write it -- format into the temp allocator -- dangles at the next free_all,
	// which is the trap menu_open_target's comment already describes for the slice.
	//
	// 224, not 160: the label now carries the distinct-value count as well as the
	// query, and "Search: " + a full 128-byte query + "_ (99999 of 99999)" is 154
	// bytes. bprintf TRUNCATES rather than overflowing, so at 160 the failure would
	// have been the count silently disappearing off the end of a long query -- a
	// missing number rather than a crash, which is the kind nobody reports.
	query_label: [224]u8,

	// The dropdown scrollbar's drag, latched across frames -- a drag is by
	// definition longer than the press that starts it. On Menu_State rather than
	// as a main.odin local like scrollbar_drag/hscrollbar_drag because menu_close
	// has to be able to end it: a menu dismissed by Escape mid-drag would
	// otherwise leave the latch set, and the next press anywhere would resume
	// scrolling a dropdown that is no longer open.
	scroll_drag: bool,
	scroll_lv:   int, // the chain level whose bar is dragged (a submenu can scroll too)
	// Where inside the thumb the press landed, so the thumb keeps its offset under
	// the pointer instead of teleporting its top there. Zero for a press on the
	// bare track, which is what makes such a press a jump -- see vbar_grab_at.
	scroll_grab: f32,
	// The highlight that `top` was last resolved against, so menu_scroll_to_item
	// can fire when the HIGHLIGHT MOVES rather than on every frame that happens to
	// draw. -2 is the "not yet resolved" sentinel; `item` is only ever -1 or a real
	// index, so it can never collide.
	//
	// Without this, keeping the highlight visible is a LEVEL-triggered rule that
	// re-asserts itself forever, and any scroll the highlight did not cause is
	// undone on the next frame. That is what made the v0.52.0 scrollbar drag
	// visibly do nothing while every headless assertion about it passed.
	item_scrolled: int,

	// --- Hearth batch 4 ------------------------------------------------------
	// ☰'s root list is level 0 (File ▸ Edit ▸ View ▸) rather than a bar menu.
	root:  bool,
	// The open submenus, levels 1..depth. Level 0 is everything above (`open`,
	// `ctx`, `item`, `hover`, `top`); each submenu keeps its own of those.
	subs:  [MENU_LEVELS - 1]Menu_Sub_Level,
	depth: int,
	// The submenu timer: the row the pointer came to rest on, and
	// since when. Fires MENU_SUB_DELAY_MS later if the pointer is still on it --
	// opening that row's submenu, or closing the submenu of the row it left.
	pend:       bool,
	pend_level: int,
	pend_row:   int,
	pend_since: time.Tick,
	// Where the pointer was last seen, and the last point it was on the parent
	// row of the open submenu: the apex of the safe triangle (menu_pointer).
	ptr:      [2]f32,
	ptr_seen: bool,
	apex:     [2]f32,
	// The title the pointer was over when a menu closed under it: its hover fill
	// stays off until the pointer moves (the project notes' owed item -- a title kept
	// its highlight after its menu closed under a still pointer).
	quiet_title:  bool,
	quiet_at:     [2]i32,
	// View > Theme's generated rows (menu_theme_items).
	theme_items:    [MENU_THEME_MAX + 2]Menu_Item,
	theme_names:    [MENU_THEME_MAX][MENU_THEME_NAME_MAX]u8,
	theme_name_len: [MENU_THEME_MAX]int,
	theme_info:     [64]u8,
}

// One open submenu: its rows, the parent row it hangs from (an index into the
// level above), and its own keyboard row, hover and scroll.
Menu_Sub_Level :: struct {
	id:            Menu_Sub_Id,
	items:         []Menu_Item,
	parent:        int,
	item, hover:   int,
	top:           int,
	item_scrolled: int,
}

// Must be called before the first frame: the zero value of `open` is 0, which
// means "the File dropdown is open", so an uninitialized Menu_State starts the
// app with a menu hanging down.
menu_init :: proc(m: ^Menu_State) {
	m.open = -1
	m.item = -1
	m.mode = false
	m.top = 0
	m.rows = 0
	m.item_scrolled = -2 // never resolved yet; see menu_scroll_to_item
	// Zero value (false/nil/0) is already "no context menu"; set explicitly so
	// a reader doesn't have to re-derive that from Odin's zero-init rule.
	m.ctx = false
	m.ctx_items = nil
	m.ctx_x = 0
	m.ctx_y = 0
	m.target = {}
	m.root = false
	m.depth = 0
	m.pend = false
}

// Deliberately does NOT clear `target`, and this is the whole of why: the one
// route from a picked row to its command, menu_run_pick, closes the menu FIRST and
// dispatches second (the item may open the palette, or reopen a menu). Clearing
// here aimed every one of the six Table_Sort commands at column 0 when this was
// ctx_col -- the draw-disagrees-with-effect divergence Menu_Item.enabled exists
// to prevent.
//
// Leaving it set is safe because a stale value cannot be ACTED on: every accessor
// (menu_target_col, menu_target_tab, menu_target_apply) re-finds the document by
// gen and checks its offset_epoch, menu_open_target overwrites the target on every
// open, menu_open_at zeroes it, and the .Menu commands are reachable from no other
// route -- no bar row carries them, the palette excludes them (palette.odin), and
// a hand-written keymap chord cannot reach them either: command_from_name
// (keymap.odin) refuses any name for which command_needs_menu_target holds.
// Do the menus have a row of their own this frame, and what that makes
// CHROME_TOP.
//
// Applied ONCE per frame and BEFORE anything reads CHROME_TOP. The input pass
// and the draw run at different points in the frame and must agree about the
// same 30px: if the row appeared for the draw but not for the hit-test, every
// click in the document would land one row off -- the project notes' bug class with
// the whole window as its subject rather than one widget.
//
// Hearth batch 3: the setting alone decides. The width no longer
// does -- a narrow window folds the titles into ☰ inside the title row instead
// (ui.title_bar_layout), and the own row never folds -- and Alt no longer
// reveals anything. `winw` decides the filter bar's number of rows, which is part of
// the same vertical layout and must be the same for the draw and the hit test.
menu_bar_apply :: proc(app: ^App, winw: f32) {
	MENU_ROW_SHOWN = app.settings.menu_own_row
	FILTER_BAR_TWO_ROWS = winw < sx(FILTER_BAR_NARROW_96)
	chrome_apply()
}

@(optimization_mode = "favor_size")
menu_close :: #force_no_inline proc(app: ^App) {
	// A bar menu closing under a still pointer leaves its title quiet until the
	// pointer moves (menu_title_quiet).
	if app.menu.open >= 0 && !app.menu.ctx && app.menu.ptr_seen {
		app.menu.quiet_title, app.menu.quiet_at = true, {i32(app.menu.ptr.x), i32(app.menu.ptr.y)}
	}
	app.menu.root = false
	app.menu.depth = 0
	app.menu.pend = false
	app.menu.mode = false
	app.menu.open = -1
	app.menu.item = -1
	app.menu.hover = -1
	app.menu.ctx = false
	app.menu.fly = false
	app.menu.sel = false
	app.menu.ctx_items = nil
	app.menu.query_len = 0
	// A drag cannot outlive the list it scrolls. Escape mid-drag would otherwise
	// leave the latch set with no dropdown under it, and the next press anywhere
	// on screen would resume scrolling nothing.
	app.menu.scroll_drag = false
	app.menu.scroll_grab = 0
}

// Covers `ctx` as well as the bar: without it, a click outside a context menu
// would not be recognized as "dismiss", because the only other doorway to
// dismissal (main.odin's alt_tapped toggle and the Ctx.Menu key-routing
// branch) both gate on this proc, not on `open`.
menu_is_active :: proc(app: ^App) -> bool {return app.menu.mode || app.menu.open >= 0 || app.menu.ctx}

// Whether an open dropdown exists to draw or hit-test, bar or context.
// Deliberately not the same question as menu_is_active: bare Alt-tap keyboard
// mode (mode == true, open == -1, ctx == false) is "active" for key routing
// but has no dropdown here, so reusing menu_is_active as this guard would
// fall through to menus[-1] in menu_items.
menu_dropdown_active :: proc(app: ^App) -> bool {return app.menu.open >= 0 || app.menu.ctx}

// The menus' keyboard mode on and off, as a tap of Alt or F10 does in every Windows
// program.
menu_mode_toggle :: proc(app: ^App) {
	if menu_is_active(app) {menu_close(app)} else {app.menu.mode = true}
}

is_menu_cmd :: proc(c: Command_Id) -> bool {
	#partial switch c {
	case .Menu_Mode, .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back, .Menu_First, .Menu_Last, .Hide_Delete:
		return true
	}
	return false
}

lower_rune :: proc(r: rune) -> rune {return r + 32 if r >= 'A' && r <= 'Z' else r}

// Map a character back to a Key so an Alt+<char> press can be checked against
// the explicit Alt bindings before it is treated as a mnemonic.
char_key :: proc(r: rune) -> plat.Key {
	c := lower_rune(r)
	if c >= 'a' && c <= 'z' {return plat.Key(int(plat.Key.A) + int(c - 'a'))}
	if c >= '0' && c <= '9' {return plat.Key(int(plat.Key.Num0) + int(c - '0'))}
	return .None
}

// Open the bar menu whose access letter is `r` (Alt+F, or F after a tap of Alt).
menu_open_mnemonic :: proc(app: ^App, r: rune) -> bool {
	for m, mi in menus {
		if lower_rune(r) == m.mnemonic {
			menu_open_at(app, mi)
			return true
		}
	}
	return false
}

// Once a dropdown is open, moving the pointer across the bar switches to the
// menu under it -- how every native menu behaves. Without it the bar feels dead:
// you open File, slide to Edit, and nothing happens until you click again.
//
// Only while something is open. Hovering the bar with everything closed must not
// open anything, or the menu drops down whenever the pointer crosses the row.
menu_hover_update :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window) {
	cx, cy := title_pointer(win)
	// The quiet title wakes when the pointer moves off the point it closed at.
	if app.menu.quiet_title && (cx != app.menu.quiet_at.x || cy != app.menu.quiet_at.y) {app.menu.quiet_title = false}
	if app.menu.ptr != {f32(cx), f32(cy)} {app.menu.keyed = false} // before menu_hover_item records it
	if app.menu.open < 0 || app.menu.ctx || app.menu.root || app.menu.keyed {return}
	B := title_bar(app, win, t, f32(win.width))
	if h := ui.title_hit(B.lay, f32(cx), f32(cy)); h.kind == .Title && h.index != app.menu.open {
		menu_open_at(app, h.index)
	}
}

// Is title `i`'s hover fill held off? (menu_close records the point.)
menu_title_quiet :: proc(app: ^App, cx, cy: i32) -> bool {
	return app.menu.quiet_title && cx == app.menu.quiet_at.x && cy == app.menu.quiet_at.y
}

// The pointer over the open chain, once per frame: the hover row of each level
// and the submenu timer.
//
// Queries the cursor rather than reading win.mouse_y: WM_MOUSEMOVE only records
// a position while a button is held (it exists for drag-select), so mouse_y is
// wherever the last click landed and never moves during a plain hover.
menu_hover_item :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window) {
	cx, cy := title_pointer(win)
	if !menu_dropdown_active(app) {
		app.menu.ptr, app.menu.ptr_seen = {f32(cx), f32(cy)}, true
		return
	}
	menu_pointer(app, t, f32(cx), f32(cy), f32(win.width), f32(win.height), app_now())
}

// THE POINTER RULE for an open chain, pure over its inputs so
// submenutest can walk a pointer path with a synthetic clock:
//
//   - The row under the pointer is its level's hover (a disabled row is not).
//   - A row with a submenu, rested on for MENU_SUB_DELAY_MS, opens it.
//   - Resting that long on ANOTHER row of a level whose submenu is open closes
//     that submenu (or swaps it for the new row's).
//   - THE SAFE TRIANGLE: while the pointer moves inside the triangle from the
//     last point it had on the open submenu's parent row to the submenu's near
//     edge, the rows it crosses take no hover and the timer restarts on every
//     move -- so a diagonal path from the parent row into the submenu never
//     closes it, however slowly it crosses its neighbors. Resting inside the
//     triangle still counts as resting (the timer runs), so a pointer that
//     stops on another row gets that row after the same 120 ms.
//
// The parent row of an open submenu stays highlighted (the draw), so the chain
// always shows the path to the panel the keyboard is in.
menu_pointer :: proc(app: ^App, t: ^plat.Text, x, y, W, H: f32, now: time.Tick) {
	m := &app.menu
	moved := !m.ptr_seen || x != m.ptr.x || y != m.ptr.y
	m.ptr, m.ptr_seen = {x, y}, true
	C := menu_chain(t, app, W, H)
	lv, row := menu_chain_at(&C, x, y)
	for k in 0 ..< C.n {menu_level_hover(app, k)^ = -1}
	// The triangle, from the parent level of the deepest open submenu.
	in_tri := false
	if m.depth > 0 {
		pl := m.depth - 1
		par := m.subs[m.depth - 1].parent
		S := C.L[m.depth]
		if lv == pl && row == par {
			m.apex = {x, y}
		} else if lv == pl || lv < 0 {
			near := S.x0 if !S.P.flip_x else S.x0 + S.w
			// (A dropped submenu, ui.Menu_Panel.drop, touches its row: the pointer
			// goes straight in, and the triangle to its left edge covers the few
			// pixels of indent.)
			a, b := [2]f32{near, S.y0}, [2]f32{near, S.y0 + S.h}
			in_tri = ui.point_in_triangle({x, y}, m.apex, a, b)
		}
	}
	if lv >= 0 && row >= 0 {
		items := C.L[lv].items
		if item_enabled(app, items[row]) && !in_tri {menu_level_hover(app, lv)^ = row}
		// The timer: a new rest point (or any move inside the triangle) restarts
		// it on the row under the pointer.
		if !m.pend || m.pend_level != lv || m.pend_row != row || (in_tri && moved) {
			m.pend, m.pend_level, m.pend_row, m.pend_since = true, lv, row, now
		}
	} else if lv < 0 && !in_tri {
		m.pend = false
	}
	if m.keyed {m.pend = false}
	if m.pend && time.duration_milliseconds(time.tick_diff(m.pend_since, now)) >= MENU_SUB_DELAY_MS {
		m.pend = false
		if m.pend_level < C.n && m.pend_level == lv && m.pend_row == row {
			it := C.L[lv].items[row]
			open_here := m.depth > lv && m.subs[lv].parent == row
			if it.cmd == .Menu_Sub && item_enabled(app, it) {
				if !open_here {menu_sub_open(app, lv, row, false)}
			} else if m.depth > lv {
				m.depth = lv // rested on another row: its level's submenu goes
			}
		}
	}
}

// How long until the submenu timer fires, for the frame loop's sleep: a rest is
// a pointer that sends no messages, so nothing else would wake the loop.
menu_sub_wait_ms :: proc(app: ^App) -> (ms: int, ok: bool) {
	if !app.menu.pend || !menu_dropdown_active(app) {return 0, false}
	el := int(time.duration_milliseconds(app_since(app.menu.pend_since)))
	return max(1, MENU_SUB_DELAY_MS - el + 1), true
}

// Returns the ROW a click picked (cmd .None if it picked nothing) and whether the
// click was consumed. The caller hands a picked row to frame_menu_command, which
// runs menu_run_pick -- the one route from a row to its command, shared with
// Enter -- so the menu never has to know how commands run, and a row's payload
// and target travel with it rather than being left on the menu as side effects.
//
// A PICKED row leaves the menu open here: menu_run_pick closes it (or keeps it,
// for a checkbox row), so the close-then-dispatch order has one owner.
menu_hit_test :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window, w, h: f32) -> (it: Menu_Item, consumed: bool) {
	// A middle press while a dropdown is open is the menu's too: the tab strip
	// reads it as "close this tab", and a click meant to dismiss a menu must not
	// close a tab behind it.
	if !win.mouse_pressed && !(win.mouse_middle_pressed && menu_dropdown_active(app)) {return {}, false}
	mx, my := f32(win.mouse_x), f32(win.mouse_y)
	if !win.mouse_pressed {
		if !menu_dropdown_hit(t, app, mx, my, w, h) {menu_close(app)}
		consume_click(win)
		return {}, true
	}

	// An open panel is on top of everything, the title row included (a bar
	// menu's top edge overlaps the row by spec, the design), so it is asked first.
	if menu_dropdown_active(app) {
		C := menu_chain(t, app, w, h)
		lv, row := menu_chain_at(&C, mx, my)
		if lv >= 0 {
			if row >= 0 {
				r := C.L[lv].items[row]
				if item_enabled(app, r) {
					if r.cmd == .Menu_Sub {
						// A click opens a submenu at once; a click on the open one's
						// parent row leaves it open.
						if !(app.menu.depth > lv && app.menu.subs[lv].parent == row) {menu_sub_open(app, lv, row, false)}
					} else {
						it = r
						if r.cross {
							for o in C.L[lv].P.rows {if o.i == row && ui.rect_hit(menu_cross_rect(o.r), mx, my) {it.cmd = .Hide_Remove}}
						}
					}
				}
			}
			// Inside a panel: a row runs (menu_run_pick closes or keeps), dead
			// space -- a rule, a heading, a disabled row, the lane -- does nothing.
			consume_click(win)
			return it, true
		}
	}

	// The menu titles, ☰ and the own menu row: read off the ONE title-row layout
	// the draw and WM_NCHITTEST use (ui_tabs.odin). A title toggles its menu; ☰
	// toggles the root list (File ▸ Edit ▸ View ▸); the own row's strip between
	// titles swallows the press. Anything else in the title area (a tab, +,
	// search) is the tab strip's, which runs next -- unless a dropdown is open,
	// in which case the press below dismisses it first, as native menus do.
	B := title_bar(app, win, t, w)
	switch h := ui.title_hit(B.lay, mx, my); h.kind {
	case .Title:
		if app.menu.open == h.index && !app.menu.ctx && !app.menu.root {menu_close(app)} else {menu_open_at(app, h.index)}
		consume_click(win)
		return {}, true
	case .Menu_Button:
		if app.menu.root {menu_close(app)} else {menu_open_root(app, false)}
		consume_click(win)
		return {}, true
	case .Menu_Row:
		menu_close(app) // empty menu-row area: swallow, don't move the caret
		consume_click(win)
		return {}, true
	case .None, .Caption, .Tab, .Tab_Close, .Overflow, .Plus, .Search, .Cap_Min, .Cap_Max, .Cap_Close:
	}

	if menu_dropdown_active(app) {
		// Any click outside an open dropdown closes it and is consumed, as native
		// menus do -- clicking away closes it rather than also moving the caret.
		menu_close(app)
		consume_click(win)
		return {}, true
	}
	return {}, false
}

// Take the click entirely. Clearing mouse_down matters as much as mouse_pressed:
// the caret's drag-to-extend branch runs off mouse_down alone, so leaving it set
// meant clicking a menu also dragged a selection through the document behind it,
// and kept highlighting for as long as the button stayed down.
@(private = "file")
consume_click :: proc(win: ^plat.Window) {
	win.mouse_pressed = false
	win.mouse_middle_pressed = false
	win.mouse_down = false
}

// A row is live when the command may run against the active document AND the
// row's own predicate agrees. Two halves, deliberately: the first is
// command_allowed_on (commands.odin), the shared rule about what KIND of
// document is under the cursor, which command_dispatch enforces too so a row
// cannot be gray here and still run from the palette; the second is this row's
// local availability -- a selection to cut, a file to reload, history to undo --
// which only the menu has any reason to know.
// Why a row is grayed out, in the accelerator's column.
//
// the UI design 6: "Table View grays out on a .md file with no explanation. Show the
// reason in text_muted where the accelerator would be." A disabled row with no
// reason is indistinguishable from a broken one, and the two commands this
// mostly affects are gated on the FILE TYPE -- which the user can see, once
// someone says that is what matters.
//
// Returns "" when there is nothing useful to say, in which case the accelerator
// is drawn as usual. Deliberately not a general mechanism: only the gates whose
// reason is both stable and actionable get wording, because "unavailable" in
// the accelerator column is worse than an empty one.
// The wording, as a pure function of the command. Separate from the decision
// below so dropdown_w can budget for it: the panel is sized from the widest
// TRAILING text, and a reason is longer than the accelerator it replaces --
// "Markdown files only" against "Ctrl+M". Without this the reason would be
// clipped by exactly the width the shortcut used to need.
@(optimization_mode = "favor_size")
command_disabled_hint :: proc(cmd: Command_Id) -> string {
	#partial switch cmd {
	case .Toggle_Table:
		// Actionable: the grid follows the file's TYPE, and the type is one menu
		// row away when the guess (or the extension) is wrong.
		// The spec's wording (the design's table); the File type submenu is one row down.
		return "CSV and TSV files only"
	case .Toggle_Preview, .Md_View_Set:
		return "Markdown files only"
	case .Reopen_UTF8, .Reopen_UTF16LE, .Reopen_CP1252:
		return "unsaved file"
	case .Table_Sort_Then_Asc, .Table_Sort_Then_Desc:
		return fmt.tprintf("%d-column sort limit", TABLE_SORT_KEYS_MAX)
	case .Tab_Reveal, .Tab_Copy_Path:
		// Both are dead for the same reason and it is one the user can act on:
		// save the tab and they light up.
		return "unsaved file"
	case .Tab_Close_Others:
		return "only tab"
	}
	return ""
}

item_disabled_reason :: proc(app: ^App, it: Menu_Item) -> string {
	d := app_active(app)
	#partial switch it.cmd {
	case .Toggle_Table:
		if d != nil && d.kind == .Text && !doc_can_table(d) {return command_disabled_hint(it.cmd)}
	case .Toggle_Preview, .Md_View_Set:
		if d != nil && d.kind == .Text && !doc_can_markdown(d) {return command_disabled_hint(it.cmd)}
	case .Menu_Sub:
		if it.sub == .Md_View && d != nil && d.kind == .Text && !doc_can_markdown(d) {return command_disabled_hint(.Md_View_Set)}
	case .Reopen_UTF8, .Reopen_UTF16LE, .Reopen_CP1252:
		if d != nil && d.path == "" {return command_disabled_hint(it.cmd)}
	case .Tab_Reveal, .Tab_Copy_Path:
		// The TARGET tab, not the active one: the menu may be open on a tab that
		// is not in front, and explaining the active tab's state there would be a
		// reason for the wrong file.
		if t, _, ok := menu_target_tab(app); ok && t.path == "" {return command_disabled_hint(it.cmd)}
	case .Tab_Close_Others:
		if app_live_count(app) <= 1 {return command_disabled_hint(it.cmd)}
	case .Table_Sort_Then_Asc, .Table_Sort_Then_Desc:
		// Only the AT-THE-CAP reason: a sort that isn't live yet needs no
		// explanation for "there is nothing to add a tie-breaker to" -- the row
		// being dead is its own explanation there. This is the one state that
		// isn't, per the brief: two keys already live, neither of them this
		// column, so the row reads as broken without saying why.
		if col, cok := menu_target_col(app); cok && table_sorted(d) {
			if _, ok := table_sort_key(d, col); !ok && !table_sort_can_add(d, col) {
				return command_disabled_hint(it.cmd)
			}
		}
	}
	return ""
}

@(optimization_mode = "favor_size")
item_enabled :: proc(app: ^App, it: Menu_Item) -> bool {
	if it.cmd == .None {return false} // separator
	if !command_allowed_on(it.cmd, app_active(app)) {return false}
	// command_allowed_on only knows about pseudo-tabs (doc.kind != .Text); it
	// says nothing about table view or Preview, which ARE .Text documents that
	// merely refuse writes. Without this, Replace All (and .Paste, which had
	// the identical pre-existing hole) painted live, hovered live, and no-oped
	// on click there -- the refusal happened later, in command_dispatch. This
	// is the same fix find_actions already got for the find-bar buttons: one
	// predicate change so the draw, hover and hit-test all agree.
	// Undo/Redo in the grid are the one exception, through the same predicate the
	// dispatch guard reads (table_undo_allowed), so the row and the chord agree.
	if command_mutates_doc(it.cmd) && doc_read_only_view(app_active(app)) && !table_undo_allowed(app_active(app), it.cmd) && !table_takes(app_active(app), it.cmd) {return false}
	return it.enabled == nil || it.enabled(app)
}

// First selectable item at or after `from`, walking `dir`. Skips separators and
// disabled rows so keyboard navigation never parks on something inert.
menu_step :: proc(app: ^App, mi, from, dir: int) -> int {
	return menu_step_walk(app, menus[mi].items, from, dir)
}

// The same walk over ANY row set -- a context menu's or a submenu's included.
// Starts at the row AFTER `from` in `dir` (from = -1 with dir = 1 is "the first
// selectable row"), and wraps. -1 when nothing is selectable.
@(optimization_mode = "favor_size")
menu_step_items :: proc(app: ^App, items: []Menu_Item, from, dir: int) -> int {
	if len(items) == 0 {return -1}
	start := from + dir
	if from < 0 && dir < 0 {start = len(items) - 1}
	return menu_step_walk(app, items, start, dir)
}

@(private = "file")
menu_step_walk :: proc(app: ^App, items: []Menu_Item, from, dir: int) -> int {
	i := from
	for _ in 0 ..< len(items) {
		if i < 0 {i = len(items) - 1}
		if i >= len(items) {i = 0}
		if item_enabled(app, items[i]) {return i}
		i += dir
	}
	return -1
}

// The active tab as a Tab target: what File > Show in File Explorer and Copy
// file path act on from the bar (their commands read menu_target_tab).
@(private = "file")
menu_active_tab_target :: proc(app: ^App) -> Menu_Target {
	if app.active < 0 || app.active >= len(app.docs) || app.docs[app.active] == nil {return {}}
	d := app.docs[app.active]
	return {surface = .Tab, doc_gen = d.gen, epoch = d.offset_epoch, v = Tab_Target{slot = app.active}}
}

@(optimization_mode = "favor_size")
menu_open_at :: proc(app: ^App, mi: int) {
	// A bar dropdown and the context menu must never both be "open" at once:
	// menu_items tests `ctx` before `open`, so leaving ctx set here left
	// open==0 && ctx==true reachable, and a stray key while a context menu was
	// up silently swapped it for File's dropdown while still reading ctx_items.
	app.menu.ctx = false
	app.menu.ctx_items = nil
	// The bar's target is the ACTIVE TAB: File's two tab rows
	// act on a Tab target, and this is the one they get from the bar.
	app.menu.target = menu_active_tab_target(app)
	app.menu.query_len = 0
	app.menu.root = false
	app.menu.depth = 0
	app.menu.pend = false
	app.menu.mode = true
	app.menu.open = clamp(mi, 0, len(menus) - 1)
	app.menu.item = menu_step(app, app.menu.open, 0, 1)
	app.menu.hover = -1
	app.menu.top = 0 // menu_settle scrolls this ONCE, to bring the highlight into view
	app.menu.item_scrolled = -2
	app.menu.rows = 0
}

// ☰'s root list: File ▸ Edit ▸ View ▸, each opening its menu as a submenu.
// `open` is 0 so everything that asks "is a bar dropdown up" (☰'s lit state, the
// key routing) says yes; `root` says what level 0 holds.
menu_open_root :: proc(app: ^App, keyboard: bool) {
	menu_open_at(app, 0)
	app.menu.root = true
	app.menu.item = 0 if keyboard else -1
}

// Open the TAB context menu on `slot`, at the point the caller measured. The
// target names the tab's DOCUMENT by gen (menu_target_tab), not the slot: a
// close-then-open between the open and the pick puts a different document in
// that slot, and a slot-addressed Close Tab would close it.
//
// THE Y IS THIS PROCEDURE'S, not the caller's: below the WHOLE title area
// (CHROME_TOP), in both menu-bar modes. menu_hit_test asks the open panels
// before the title row now, but the title area is still where WM_NCHITTEST
// answers HTCAPTION between controls, and a tab menu has no reason to be there.
menu_open_tab_ctx :: proc(app: ^App, x: f32, slot: int) {
	if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {return}
	d := app.docs[slot]
	tg := Menu_Target{surface = .Tab, doc_gen = d.gen, epoch = d.offset_epoch, v = Tab_Target{slot = slot}}
	menu_open_target(app, tab_menu_items, x, CHROME_TOP, tg)
}

// Open the submenu of row `row` of level `lv`, closing anything deeper. From
// the keyboard its first live row is armed; from the pointer none is.
@(optimization_mode = "favor_size")
menu_sub_open :: proc(app: ^App, lv, row: int, keyboard: bool) {
	m := &app.menu
	if lv < 0 || lv >= MENU_LEVELS - 1 {return}
	items := menu_level_items(app, lv)
	if row < 0 || row >= len(items) || items[row].cmd != .Menu_Sub {return}
	sub := menu_sub_items(app, items[row].sub)
	m.depth = lv + 1
	m.subs[lv] = {
		id            = items[row].sub,
		items         = sub,
		parent        = row,
		item          = menu_step_items(app, sub, -1, 1) if keyboard else -1,
		hover         = -1,
		top           = 0,
		item_scrolled = -2,
	}
	// The parent row is where the keyboard came from: Left lands back on it.
	menu_level_item(app, lv)^ = row
	m.apex = m.ptr
	m.pend = false
}

// Level `lv` of the open chain: 0 is the bar menu, ☰'s root or the context
// menu; 1.. are submenus.
@(optimization_mode = "favor_size")
menu_level_items :: proc(app: ^App, lv: int) -> []Menu_Item {
	if lv <= 0 {return menu_items(app)}
	if lv > app.menu.depth {return nil}
	return app.menu.subs[lv - 1].items
}
menu_level_item :: proc(app: ^App, lv: int) -> ^int {
	if lv <= 0 {return &app.menu.item}
	return &app.menu.subs[lv - 1].item
}
menu_level_hover :: proc(app: ^App, lv: int) -> ^int {
	if lv <= 0 {return &app.menu.hover}
	return &app.menu.subs[lv - 1].hover
}
menu_level_top :: proc(app: ^App, lv: int) -> ^int {
	if lv <= 0 {return &app.menu.top}
	return &app.menu.subs[lv - 1].top
}
@(private = "file")
menu_level_scrolled :: proc(app: ^App, lv: int) -> ^int {
	if lv <= 0 {return &app.menu.item_scrolled}
	return &app.menu.subs[lv - 1].item_scrolled
}

// THE MENU'S KEYS, always on the deepest open level:
//   Down/Up, Home/End  move in it;
//   Right / Enter      open the row's submenu (Enter runs any other row);
//                      Right on a plain row of a bar menu goes to the next menu;
//   Left               closes the submenu, or goes to the previous bar menu;
//   Esc                closes one level: a submenu, then the dropdown (Alt's
//                      bar mode stays), then the mode.
@(optimization_mode = "favor_size")
menu_key :: proc(app: ^App, cmd: Command_Id, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) {
	m := &app.menu
	lv := m.depth
	bar := !m.ctx && !m.root
	#partial switch cmd {
	case .Menu_Close:
		if m.depth > 0 {
			m.depth -= 1
			m.pend = false
		} else if m.open >= 0 {
			if m.ctx {menu_close(app);break}
			m.open = -1
			m.item = -1
			m.root = false
		} else {
			menu_close(app)
		}
	case .Menu_Item_Next, .Menu_Item_Prev:
		d := 1 if cmd == .Menu_Item_Next else -1
		if !m.ctx && m.open < 0 {
			menu_open_at(app, 0) // Down on the bar opens the first menu
			break
		}
		it := menu_level_item(app, lv)
		it^ = menu_step_items(app, menu_level_items(app, lv), it^, d)
	case .Menu_First, .Menu_Last:
		if !menu_dropdown_active(app) {break}
		it := menu_level_item(app, lv)
		it^ = menu_step_items(app, menu_level_items(app, lv), -1, 1 if cmd == .Menu_First else -1)
	case .Menu_Next, .Menu_Prev:
		items := menu_level_items(app, lv)
		k := menu_level_item(app, lv)^
		if cmd == .Menu_Next && menu_dropdown_active(app) && k >= 0 && k < len(items) && items[k].cmd == .Menu_Sub && item_enabled(app, items[k]) {
			menu_sub_open(app, lv, k, true)
			break
		}
		if cmd == .Menu_Prev && m.depth > 0 {
			m.depth -= 1
			m.pend = false
			break
		}
		// A context menu and ☰'s list have no neighbors on a bar.
		if m.ctx || m.root {break}
		d := 1 if cmd == .Menu_Next else -1
		if m.open >= 0 {
			menu_open_at(app, (m.open + d + len(menus)) % len(menus))
		} else {
			menu_open_at(app, 0 if d > 0 else len(menus) - 1)
		}
	case .Menu_Activate:
		if !menu_dropdown_active(app) {break}
		items := menu_level_items(app, lv)
		k := menu_level_item(app, lv)^
		if k < 0 || k >= len(items) || !item_enabled(app, items[k]) {break}
		if items[k].cmd == .Menu_Sub {
			menu_sub_open(app, lv, k, true)
			break
		}
		// Through menu_run_pick, the SAME route a click takes: it closes first
		// (the item may open the palette) and re-imposes a context menu's target.
		menu_run_pick(app, items[k], ev, w, t, rows)
	}
	_ = bar
}

// TYPE-AHEAD: a letter typed at an open menu moves the keyboard row to the next
// live row whose label starts with it (wrapping). Swallows the character either
// way -- a key typed at a menu must not edit the document behind it. The column
// filter's search box takes its typing first (menu_filter_query_rune).
menu_type_ahead :: proc(app: ^App, r: rune) -> bool {
	if !menu_dropdown_active(app) {return false}
	if r < 32 || r == 127 {return true}
	lv := app.menu.depth
	items := menu_level_items(app, lv)
	cur := menu_level_item(app, lv)
	want := lower_rune(r)
	for k in 1 ..= len(items) {
		i := (cur^ + k + len(items)) % len(items) if cur^ >= 0 else k - 1
		it := items[i]
		if !item_enabled(app, it) {continue}
		label := menu_row_label(app, it)
		if len(label) == 0 {continue}
		first, _ := utf8.decode_rune_in_string(label)
		if lower_rune(first) == want {
			cur^ = i
			break
		}
	}
	return true
}

// --- layout ---

// The open dropdown's rows: a bar dropdown's own Menu.items, ☰'s root list, or
// ctx_items for a context menu. Callers must already know a dropdown is open
// (menu_dropdown_active) -- app.menu.open == -1 with ctx == false is not a
// valid index into `menus`.
menu_items :: proc(app: ^App) -> []Menu_Item {
	if app.menu.ctx {return app.menu.ctx_items}
	if app.menu.root {return menu_root_items}
	// No menu open: no rows. A menu verb dispatched with nothing open (filterkeytest
	// runs every command, Menu_First and Menu_Last included) lands here.
	if app.menu.open < 0 || app.menu.open >= len(menus) {return nil}
	return menus[app.menu.open].items
}

// A row's label as drawn: its live or own wording, else its command's title.
// What the row stands for, as the program holds it. The words can be the same for two of them:
// an empty value is drawn as "(blank)", and a tab as a space.
@(optimization_mode = "favor_size")
menu_row_raw :: proc(app: ^App, it: Menu_Item) -> string {
	d := app_active(app)
	#partial switch it.cmd {
	case .Table_Filter_Toggle:
		if d != nil && it.payload >= 0 && it.payload < table_filter_count(table_filter_list(d)) {return table_filter_value(table_filter_list(d), it.payload)}
	case .Hide_Edit:
		if d != nil && it.cross && it.payload >= 0 && it.payload < len(d.find.hide.texts) {return d.find.hide.texts[it.payload]}
	}
	return menu_row_label(app, it)
}

// What stands at the row's end: its key, or why it cannot be used now.
@(optimization_mode = "favor_size")
menu_row_trailing :: proc(app: ^App, it: Menu_Item) -> string {
	if !item_enabled(app, it) {
		if why := item_disabled_reason(app, it); why != "" {return why}
	}
	return command_chord(it.cmd)
}

@(optimization_mode = "favor_size")
menu_row_label :: proc(app: ^App, it: Menu_Item) -> string {
	if it.cmd == .None {return it.text}
	if l := menu_item_label(app, it); l != "" {return l}
	return menu_sentence_case(command_table[it.cmd].title)
}

// A command title in the menus' sentence case (spec, "sentence case"): every
// word after the first that is Capitalized-then-lowercase loses its capital.
// Acronyms (CSV, UTF-8), words with digits and proper names keep theirs. The
// palette keeps the table's titles.
@(optimization_mode = "favor_size")
menu_sentence_case :: proc(title: string) -> string {
	KEEP :: []string{"Markdown", "Windows", "JSON", "CSV", "TSV", "UTF", "I", "Newtpad", "Explorer"}
	buf := make([]u8, len(title), context.temp_allocator)
	copy(buf, title)
	start := 0
	first := true
	changed := false
	for i := 0; i <= len(buf); i += 1 {
		if i < len(buf) && buf[i] != ' ' {continue}
		w := buf[start:i]
		if len(w) >= 2 && !first && w[0] >= 'A' && w[0] <= 'Z' {
			lower := true
			for c in w[1:] {if !(c >= 'a' && c <= 'z') {lower = false;break}}
			keep := false
			for k in KEEP {if string(w) == k {keep = true}}
			if lower && !keep {w[0] += 32;changed = true}
		}
		if len(w) > 0 {first = false}
		start = i + 1
	}
	return string(buf) if changed else title
}

menu_row_kind :: proc(it: Menu_Item) -> ui.Menu_Row_Kind {
	if it.cmd != .None {return .Item}
	if it.heading {return .Heading}
	if it.text != "" {return .Label}
	return .Separator
}

// Spec the design's numbers at the current scale (whole pixels, sx).
@(optimization_mode = "favor_size")
menu_metrics :: proc() -> ui.Menu_Metrics {
	return {
		row_h     = MENU_ITEM_H,
		sep_h     = sx(MENU_SEP_H_96),
		head_h    = sx(MENU_HEAD_H_96),
		border    = float_border(),
		pad       = sx(6),
		row_pl    = sx(8),
		row_pr    = sx(10),
		icon      = sx(16),
		icon_gap  = sx(10),
		hint_gap  = sx(28),
		sub_w     = sx(28),
		min_w     = sx(220),
		max_w     = sx(480),
		edge      = sx(8),
		drop_gap  = sx(4),
		drop_dx   = sx(-2),
		sub_gap   = sx(4),
		sub_keep  = sx(96), // the icon column and 64 px of label
		lane     = max(sx(MENU_SCROLLBAR_LANE_96), 3),
		bar_w     = max(sx(MENU_SCROLLBAR_W_96), 2),
		bar_in    = sx(3),
		thumb_min = sx(SCROLLBAR_MIN_THUMB_96), // spec: the one least thumb
	}
}

// The text that can sit in a row's hint column: its chord, or the reason it is
// grayed. Budgeted as the wider of the two so a row going dead does not clip.
@(private = "file")
menu_hint_budget :: proc(t: ^plat.Text, it: Menu_Item) -> f32 {
	why := command_disabled_hint(it.cmd)
	if it.cmd == .Menu_Sub && it.sub == .Md_View {why = "Markdown files only"}
	return max(menu_text_w(t, command_chord(it.cmd), UI_SMALL_PX), menu_text_w(t, why, UI_SMALL_PX))
}

// The rows as menu_panel_layout takes them: kinds, and the measured widths.
// `t` nil measures nothing (the heights do not need it).
@(optimization_mode = "favor_size")
menu_rows_in :: proc(t: ^plat.Text, app: ^App, items: []Menu_Item) -> []ui.Menu_Row_In {
	out := make([]ui.Menu_Row_In, len(items), context.temp_allocator)
	for it, i in items {
		k := menu_row_kind(it)
		out[i].kind = k
		if t == nil {continue}
		switch k {
		case .Item:
			out[i].label_w = menu_text_w(t, menu_row_label(app, it), UI_PX)
			out[i].hint_w = sx(12) if it.cross else menu_hint_budget(t, it)
			out[i].has_sub = it.cmd == .Menu_Sub
		case .Label:
			out[i].label_w = menu_text_w(t, it.text, UI_PX)
		case .Heading:
			out[i].label_w = menu_text_w(t, it.text, UI_SMALL_PX)
		case .Separator:
		}
	}
	return out
}

// One panel of the open chain: the ui producer's answer plus what this layer's
// consumers read off it. x0/y0/w/h is the panel's box, border included;
// items_y0 is where the rows begin.
Menu_Row_Rect :: struct {
	i:    int, // index into the level's items, separators included
	y, h: f32,
}

Menu_Layout :: struct {
	x0, y0, w, h, items_y0: f32,
	top, count:             int,
	rows:                   []Menu_Row_Rect, // context.temp_allocator, rebuilt per call
	vbar:                   Vbar,
	lane:                   f32,
	level:                  int,
	items:                  []Menu_Item,
	P:                      ui.Menu_Panel,
}

// THE OPEN CHAIN, from ONE producer per panel (ui.menu_panel_layout): the bar
// menu (or ☰'s root, or the context menu) and its open submenus, each anchored
// on the row it hangs from. The draw, the hit-test, the hover, the wheel, the
// scrollbar, the submenu timer and the driver's `menu.item[k]` all read this.
Menu_Chain :: struct {
	n: int,
	L: [MENU_LEVELS]Menu_Layout,
}

@(optimization_mode = "favor_size")
menu_chain :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (C: Menu_Chain) {
	if !menu_dropdown_active(app) {return}
	mm := menu_metrics()
	work := ui.Rect{0, 0, width, height}
	in_: ui.Menu_Panel_In
	in_.work = work
	if app.menu.ctx && app.menu.fly {
		// A footer flyout: hung above its cell, 290 wide.
		in_.kind = .Above
		in_.anchor = footer_fly_anchor(app.menu.fly_rx, app.menu.fly_w, width, height)
		in_.fixed_w = sx(FOOTER_FLYOUT_W_96)
		in_.gap = sx(FOOTER_FLYOUT_GAP_96)
	} else if app.menu.ctx && app.menu.sel {
		// A Settings select: under its box. A long list (the
		// font families) scrolls past twelve rows, as the column filter does.
		in_.kind = .Below
		in_.anchor = app.menu.sel_box
		in_.cap_h = MENU_MAX_ROWS * MENU_ITEM_H
		// The panel stays in the sheet. It is at least 220 wide, wider than most
		// select boxes, and a box at the body's right edge (Editor > Links) put
		// its panel past the sheet's edge. Where it does not fit from the box's
		// left, its right edge goes to the box's right edge.
		if SL, _ := sheet_layout_for(app, t, width, height); SL.shown {
			S, b := SL.sheet, app.menu.sel_box
			in_.work = {S.x, 0, min(S.x + S.w, b.x + b.w + mm.edge) - S.x, height}
		}
	} else if app.menu.ctx {
		in_.kind = .Point
		in_.anchor = {app.menu.ctx_x, app.menu.ctx_y, 0, 0}
		// The column filter GENERATES a row per distinct value; twelve rows' worth
		// is a list you scroll rather than a wall. Hand-written
		// menus are never capped -- a person typed every row of them.
		if menu_is_filter_dropdown(app) {in_.cap_h = MENU_MAX_ROWS * MENU_ITEM_H}
	} else {
		B := title_bar(app, nil, t, width)
		in_.kind = .Below
		in_.no_flip_up = true
		if !app.menu.root && B.titles_on && app.menu.open < B.n_titles {
			in_.anchor = B.titles[app.menu.open]
		} else if B.menu_btn_on {
			in_.anchor = B.menu_btn
		} else {
			in_.anchor = {0, 0, 0, B.height}
		}
	}
	for lv in 0 ..= app.menu.depth {
		if lv >= MENU_LEVELS {break}
		items := menu_level_items(app, lv)
		if lv > 0 {
			// Anchored on the parent row as the panel above laid it out. A parent
			// scrolled out of its panel has nothing to hang from: the chain ends.
			pr, ok := ui.menu_panel_row_rect(C.L[lv - 1].P, app.menu.subs[lv - 1].parent)
			if !ok {break}
			in_ = {kind = .Side, anchor = pr, work = work}
		}
		rows := menu_rows_in(t, app, items)
		in_.rows = rows
		in_.top = menu_level_top(app, lv)^
		out := make([]ui.Menu_Row_Out, len(rows), context.temp_allocator)
		P := ui.menu_panel_layout(in_, mm, out)
		L := &C.L[lv]
		L.P = P
		L.level = lv
		L.items = items
		L.x0, L.y0, L.w, L.h = P.box.x, P.box.y, P.box.w, P.box.h
		L.items_y0 = P.view.y
		L.top, L.count = P.top, P.count
		L.rows = make([]Menu_Row_Rect, len(P.rows), context.temp_allocator)
		for o, k in P.rows {L.rows[k] = {i = o.i, y = o.r.y, h = o.r.h}}
		if P.vbar.shown {
			// The panel's bar IS ui.scrollbar_layout's (through ui.panel_scrollbar):
			// the draw, the press, the hover and the drag read L.vbar.S. The other
			// fields are the same numbers under the names the tests have always
			// read; x is the lane's left, as the editor's Vbar.x is.
			b := P.vbar
			L.vbar = {S = b, x = b.lane.x, track_y = b.track_lo, track_h = b.track_len, thumb_y = b.thumb_lo, thumb_h = b.thumb_len}
			L.lane = b.lane.w
		}
		C.n = lv + 1
	}
	return
}

// The panel and row at (x, y): the deepest panel first (a submenu overlaps its
// parent's padding by spec). row -1 on a panel's dead space -- a rule, a
// heading, the search label, the scrollbar lane, the border. lv -1 off them all.
@(optimization_mode = "favor_size")
menu_chain_at :: proc(C: ^Menu_Chain, x, y: f32) -> (lv, row: int) {
	for k := C.n - 1; k >= 0; k -= 1 {
		P := C.L[k].P
		if !ui.menu_panel_hit(P, x, y) {continue}
		r := ui.menu_panel_row_at(P, x, y)
		if r >= 0 && menu_row_kind(C.L[k].items[r]) != .Item {r = -1}
		return k, r
	}
	return -1, -1
}

// Level 0 of the chain, the shape every pre-batch-4 consumer reads.
menu_layout :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (L: Menu_Layout) {
	C := menu_chain(t, app, width, height)
	if C.n == 0 {return}
	return C.L[0]
}

menu_dropdown_rect :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (x0, y0, w, h: f32) {
	L := menu_layout(t, app, width, height)
	return L.x0, L.y0, L.w, L.h
}

// The input phase's half of the chain: bring a MOVED keyboard row into view
// (edge-triggered, see menu_scroll_to_item) on every level, and record level 0's
// drawn row count. main.odin calls it once per frame after the keys and before
// the draw, which is where the project rules puts scroll resolution.
menu_settle :: proc(t: ^plat.Text, app: ^App, width, height: f32) {
	if !menu_dropdown_active(app) {return}
	C := menu_chain(t, app, width, height)
	mm := menu_metrics()
	for lv in 0 ..< C.n {
		item, done, top := menu_level_item(app, lv), menu_level_scrolled(app, lv), menu_level_top(app, lv)
		if item^ == done^ {continue}
		done^ = item^
		rows := menu_rows_in(nil, app, C.L[lv].items)
		top^ = ui.menu_resolve_top(top^, item^, rows, C.L[lv].P.view.h, mm)
	}
	if C.n > 0 {app.menu.rows = C.L[0].count}
}

// The rows' total height (no border or padding), at the current scale.
menu_items_h :: proc(items: []Menu_Item) -> (h: f32) {
	mm := menu_metrics()
	for it in items {h += ui.menu_row_h(menu_row_kind(it), mm)}
	return
}

// How many items the draw will emit at level 0.
menu_visible_rows :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> int {
	return menu_layout(t, app, width, height).count
}

// The scroll resolution as a pure function, over a level's item heights.
menu_resolve_top :: proc(top, item: int, items: []Menu_Item, h: f32) -> int {
	return ui.menu_resolve_top(top, item, menu_rows_in(nil, nil, items), h, menu_metrics())
}

// Level 0's scrollbar for the mouse handlers (and tablesorttest, which presses
// exactly on it).
menu_vbar_at :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (b: Vbar, lane: f32) {
	L := menu_layout(t, app, width, height)
	return L.vbar, L.lane
}

// The wheel over an open chain: the panel under the pointer scrolls (level 0
// when the pointer is on none). Returns true when it consumed the notch, so the
// document behind does not scroll too.
//
// PLUS delta: plat.Window.scroll_delta is "+down / -up" and every consumer in
// the tree adds it (the filter dropdown once subtracted it and scrolled
// backwards, v0.50.0).
menu_wheel :: proc(app: ^App, t: ^plat.Text, delta: int, w, h: f32) -> bool {
	if !menu_dropdown_active(app) || delta == 0 {return false}
	C := menu_chain(t, app, w, h)
	lv, _ := menu_chain_at(&C, app.menu.ptr.x, app.menu.ptr.y)
	if lv < 0 {lv = 0}
	if lv >= C.n {return true}
	L := C.L[lv]
	if L.count >= len(L.items) && menu_level_top(app, lv)^ == 0 {return true} // nothing to scroll, still ours
	top := menu_level_top(app, lv)
	top^ = clamp(top^ + delta, 0, L.P.last_top)
	return true
}

// The dropdown scrollbar's mouse (level 0's -- a hand-written submenu is never
// taller than the 720 px window, menutest's rule), and the only entry point
// main.odin needs. Returns true when it took the event.
//
// WHY THIS RUNS BEFORE menu_hit_test: a press in the lane must start a drag
// rather than be swallowed as dead space inside the dropdown.
//
// IT CLEARS mouse_pressed AND NEVER mouse_down -- see Drag_Latches in main.odin.
menu_scroll_mouse :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window, w, h: f32) -> bool {
	m := &app.menu
	if m.scroll_drag {
		if !win.mouse_down {m.scroll_drag = false;return false}
		C := menu_chain(t, app, w, h)
		// The list can stop being scrollable underneath a live drag -- typing in the
		// filter's search box narrows it to three rows while the button is held.
		if m.scroll_lv >= C.n || !C.L[m.scroll_lv].vbar.shown {m.scroll_drag = false;return false}
		menu_scroll_to(app, C.L[m.scroll_lv], f32(win.mouse_y))
		win.mouse_pressed = false
		return true
	}
	if !menu_dropdown_active(app) || !win.mouse_pressed {return false}
	C := menu_chain(t, app, w, h)
	mx, my := f32(win.mouse_x), f32(win.mouse_y)
	lv := menu_bar_at(&C, mx, my)
	if lv < 0 {return false}
	m.scroll_drag = true
	m.scroll_lv = lv
	// A press OFF the thumb grabs at zero, which vbar_frac_at reads as "put the
	// thumb's top here" -- the list jumps there and the drag carries on from it.
	m.scroll_grab = vbar_grab_at(C.L[lv].vbar, my)
	menu_scroll_to(app, C.L[lv], my)
	win.mouse_pressed = false
	return true
}

// THE HIT-TEST for a panel's scrollbar: the level whose LANE (x, y) is on, or
// -1. The press asks it, and the draw asks it for the hover color, with the
// lane the layout gave -- so a thumb is never drawn hot where a press would
// miss it. The topmost panel at the point decides: a submenu lying over its
// parent's lane keeps the press.
menu_bar_at :: proc(C: ^Menu_Chain, x, y: f32) -> int {
	lv, _ := menu_chain_at(C, x, y)
	if lv < 0 || ui.scrollbar_hit(C.L[lv].P.vbar, x, y) == .None {return -1}
	return lv
}

// A pointer position on the track -> menu.top. The one place the bar's
// continuous model meets the list's discrete one; rounded so the last row does
// not need the pointer on one exact pixel.
@(private = "file")
menu_scroll_to :: proc(app: ^App, L: Menu_Layout, my: f32) {
	last := L.P.last_top
	f := vbar_frac_at(L.vbar, my, app.menu.scroll_grab)
	menu_level_top(app, L.level)^ = clamp(int(f * f32(last) + 0.5), 0, last)
}

// Scroll level 0 the minimum needed to bring `app.menu.item` into view.
// EDGE-TRIGGERED on the highlight moving (item_scrolled), not level-triggered on
// being drawn: a level rule owns `top` and undoes every scroll the highlight
// did not cause -- the v0.52.0 scrollbar drag that visibly did nothing.
// Not file-private: tablesorttest drives it directly.
menu_scroll_to_item :: proc(app: ^App, items: []Menu_Item, h: f32) {
	m := &app.menu
	if m.item == m.item_scrolled {return}
	m.item_scrolled = m.item
	m.top = menu_resolve_top(m.top, m.item, items, h)
}

// Level-0 row index at client (x, y), or -1 -- also -1 where a submenu lies
// over level 0, since a click there is the submenu's.
menu_item_at :: proc(t: ^plat.Text, app: ^App, mx, my, width, height: f32) -> int {
	if !menu_dropdown_active(app) {return -1}
	C := menu_chain(t, app, width, height)
	lv, row := menu_chain_at(&C, mx, my)
	return row if lv == 0 else -1
}

// Is (mx, my) on any panel of the open chain? THE QUESTION menu_item_at CANNOT
// ANSWER: -1 there means both "outside" and "on a row that cannot be picked",
// and taking the second for the first dismissed the filter menu on every click
// between options.
@(optimization_mode = "favor_size")
menu_dropdown_hit :: #force_no_inline proc(t: ^plat.Text, app: ^App, mx, my, width, height: f32) -> bool {
	if !menu_dropdown_active(app) {return false}
	C := menu_chain(t, app, width, height)
	lv, _ := menu_chain_at(&C, mx, my)
	return lv >= 0
}

// The width one row set's panel takes (spec's sum), before the work area
// clamps it. Not file-private: menutest asserts every row fits it.
dropdown_w :: proc(app: ^App, t: ^plat.Text, items: []Menu_Item) -> f32 {
	return ui.menu_panel_width(menu_rows_in(t, app, items), menu_metrics(), 1e6)
}

// Text width in pixels: the MEASURED width in the chrome face.
@(private = "file")
menu_text_w :: proc(t: ^plat.Text, s: string, px: f32) -> f32 {
	if s == "" {return 0}
	return chrome_text_w(t, s, px)
}

// The open panels as HTCLIENT boxes for WM_NCHITTEST. A bar menu's top edge
// hangs 4 px below its title, which in the merged row is inside the
// title area, where the OS would otherwise answer HTCAPTION -- a press on the
// panel's first pixels would drag the window. Asked before the caption buttons.
menu_publish :: proc(win: ^plat.Window, app: ^App, t: ^plat.Text, width: f32) {
	if win == nil {return}
	win.popup_count = 0
	C := menu_chain(t, app, width, f32(win.height))
	for k in 0 ..< min(C.n, len(win.popup_controls)) {
		b := C.L[k].P.box
		win.popup_controls[k] = {i32(b.x), i32(b.y), i32(b.x + b.w), i32(b.y + b.h)}
		win.popup_count = i32(k + 1)
	}
}

// --- drawing ---

// What the draw actually painted, row by row, every level in order:
// ctxmenuseamtest and submenutest hold it against menu_chain's rows, so a draw
// that re-derives a coordinate fails there (the Draw_Trace pattern).
Menu_Draw_Trace :: struct {
	x0, y0, w, h: f32, // level 0's panel quad as handed to the GPU
	levels:       int,
	boxes:        [MENU_LEVELS]ui.Rect,
	rows:         [dynamic]Menu_Row_Rect,
}

// The open chain, if any. The menu TITLES (and ☰, and the own menu row) are
// drawn with the rest of the title row, by tabs_draw, from the one layout.
@(optimization_mode = "favor_size")
menu_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, win: ^plat.Window, width, height: f32, trace: ^Menu_Draw_Trace = nil) {
	if !menu_dropdown_active(app) {return}
	C := menu_chain(t, app, width, height)
	if trace != nil {clear(&trace.rows);trace.levels = C.n}
	pressed := win != nil && win.mouse_down
	for k in 0 ..< C.n {menu_draw_panel(dl, t, app, &C, k, pressed, trace)}
}

@(private = "file")
menu_draw_panel :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, C: ^Menu_Chain, lv: int, pressed: bool, trace: ^Menu_Draw_Trace) {
	L := &C.L[lv]
	P := L.P
	mm := menu_metrics()
	b := P.box
	R := sx(MENU_RADIUS_96)
	rad := [4]f32{R, R, R, R}
	// The panel: a flat Lift under it, Bg_Raised, a 1 px
	// Border_Strong ring, radius 12 -- every coordinate from the producer.
	rd.rect(dl, {pos = {b.x, b.y + lift_px()}, size = {b.w, b.h}, color = g_theme[.Lift], radius = rad})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Bg_Raised], radius = rad})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Border_Strong], radius = rad, stroke = mm.border})
	if trace != nil {
		trace.boxes[lv] = b
		if lv == 0 {trace.x0, trace.y0, trace.w, trace.h = b.x, b.y, b.w, b.h}
	}
	kbd := menu_level_item(app, lv)^
	hov := menu_level_hover(app, lv)^
	open_parent := app.menu.subs[lv].parent if app.menu.depth > lv else -1
	RR := sx(MENU_ROW_RADIUS_96)
	ICON := sx(16)
	for o in P.rows {
		it := L.items[o.i]
		r := o.r
		if trace != nil {append(&trace.rows, Menu_Row_Rect{i = o.i, y = r.y, h = r.h})}
		switch o.kind {
		case .Separator:
			e := hairline()
			rd.rects(dl, []plat.Quad{{pos = {r.x, r.y + f32(int((r.h - e) * 0.5))}, size = {r.w, e}, color = g_theme[.Border_Subtle]}})
		case .Heading:
			// 12 px Text_Muted, sitting on the row's bottom so it reads as the
			// caption of the rows under it.
			chrome_text(dl, it.text, P.icon_x, chrome_baseline(t, r.y + sx(4), r.h - sx(4), UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		case .Label:
			if it.note {
				// A flyout's note: 12 px Text_Muted at the row's left
				// padding, no fill -- the separator above it is the Border_Subtle.
				np := sx(8)
				chrome_text(dl, chrome_text_fit(t, it.text, r.w - 2 * np, UI_SMALL_PX), r.x + np, chrome_baseline(t, r.y, r.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
				break
			}
			// The column filter's search box: a sunk field. Muted while
			// it shows the prompt, primary once it shows what was typed, as the
			// find bar draws it -- an empty box must not read as a query.
			rrect_menu(dl, {r.x, r.y + sx(2), r.w, r.h - sx(4)}, g_theme[.Bg_Sunk], RR)
			typed := app.menu.query_len > 0
			chrome_text(dl, it.text, P.icon_x, chrome_baseline(t, r.y, r.h, UI_PX), UI_PX, g_theme[.Text_Primary] if typed else g_theme[.Text_Muted])
		case .Item:
			on := item_enabled(app, it)
			// ONE fill for mouse and keyboard, Bg_Press while the button
			// is held on the hovered row; the parent row of an open submenu keeps
			// it, so the chain shows the path to the panel the keyboard is in.
			hl := on && (o.i == kbd || o.i == hov || o.i == open_parent)
			if hl {rrect_menu(dl, r, g_theme[.Bg_Press] if pressed && o.i == hov else g_theme[.Bg_Hover], RR)}
			iy := r.y + f32(int((r.h - ICON) * 0.5))
			if it.checked != nil && it.checked(app, it) {
				icon_draw(dl, .Check, P.icon_x, iy, ICON, g_theme[.Accent] if on else g_theme[.Text_Dim])
			} else if id, has := it.icon.?; has {
				col := g_theme[.Text_Dim] if !on else (g_theme[.Text_Primary] if hl else g_theme[.Text_Secondary])
				icon_draw(dl, id, P.icon_x, iy, ICON, on_hover(hl, col))
			}
			ty := chrome_baseline(t, r.y, r.h, UI_PX)
			trailing := menu_row_trailing(app, it)
			tw := menu_text_w(t, trailing, UI_SMALL_PX)
			room := P.hint_r - P.label_x - (tw + mm.hint_gap if tw > 0 else 0)
			if it.cross {
				x := menu_cross_rect(r)
				room = x.x - P.label_x
				xi := sx(12)
				hot := o.i == hov && app.menu.ptr_seen && ui.rect_hit(x, app.menu.ptr.x, app.menu.ptr.y)
				icon_draw(dl, .Close, x.x + (x.w - xi) * 0.5, x.y + f32(int((x.h - xi) * 0.5)), xi, g_theme[.Text_Primary] if hot else on_hover(hl, g_theme[.Text_Muted]))
			}
			label := chrome_text_fit(t, menu_row_label(app, it), max(0, room), UI_PX)
			chrome_text(dl, label, P.label_x, ty, UI_PX, on_hover(hl, g_theme[.Text_Primary] if on else g_theme[.Text_Dim]))
			if tw > 0 {
				// Right-aligned on its MEASURED width, at caption size,
				// floored so the right edge never passes the column by a half pixel.
				chrome_text(dl, trailing, f32(int(P.hint_r - tw)), ty, UI_SMALL_PX, on_hover(hl, g_theme[.Text_Muted]))
			}
			if it.cmd == .Menu_Sub {
				CH := sx(12)
				icon_draw(dl, .Chevron_Right, P.chev_x, r.y + f32(int((r.h - CH) * 0.5)), CH, on_hover(hl, g_theme[.Text_Muted] if on else g_theme[.Text_Dim]))
			}
		}
	}
	// The scrollbar, when there is more than fits: the design's thumb (8 wide, radius 4,
	// Scrollbar_Thumb, no track), in the lane menu_panel_row_at refuses.
	if P.vbar.shown {
		rd.rect(dl, panel_thumb_quad(P.vbar, app.menu.scroll_drag && app.menu.scroll_lv == lv, !pressed && app.menu.ptr_seen && menu_bar_at(C, app.menu.ptr.x, app.menu.ptr.y) == lv))
	}
}

// A list panel's thumb (a menu's, the palette's): the layout's thumb rect in
// the design's colors -- Scrollbar_Thumb; hover Text_Muted; dragged Text_Secondary.
panel_thumb_quad :: proc(S: ui.Scrollbar, dragged, hot: bool) -> plat.Quad {
	col := g_theme[.Scrollbar_Thumb]
	if dragged {col = g_theme[.Text_Secondary]} else if hot {col = g_theme[.Text_Muted]}
	r := S.radius
	return {pos = {S.thumb.x, S.thumb.y}, size = {S.thumb.w, S.thumb.h}, color = col, radius = {r, r, r, r}}
}

@(private = "file")
rrect_menu :: proc(dl: ^rd.Draw_List, r: ui.Rect, col: [4]f32, radius: f32) {
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = col, radius = {radius, radius, radius, radius}})
}
