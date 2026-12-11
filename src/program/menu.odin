// Layer: program — the menu bar: a row below the tab strip holding File / Edit /
// View, ending in a right-aligned `│ Commands  Ctrl+P`.
//
// That right-hand slot held a settings gear until 2026-08-04, on the argument
// that it matched Windows 11 Notepad's chrome. UI spec §4's mockup puts the
// palette entry point there instead and shows no gear anywhere, and Wyatt chose
// the mockup — Settings is still one row down in View, and the palette is the
// thing worth a permanent, labelled affordance. Recorded because it reverses a
// deliberate decision rather than fixing an oversight.
//
// Newtpad has no Format or Help menu either — Word Wrap lives in View.
//
// It is a discoverability surface, not a second command system: every item names
// a Command_Id and dispatches through command_dispatch, so behaviour lives in one
// place and the shortcut shown beside each item is read from the keymap.
//
// The command palette (Ctrl+P) is unchanged and remains the fast path; every
// shipped editor with a palette also keeps a menu.
package main

import "core:fmt"
import "core:unicode/utf8"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

MENU_BAR_H_96 :: f32(30) // UI spec 2.1 (was 26)
MENU_ITEM_H_96 :: f32(28) // dropdown row height, UI spec 2.2 (was 24)
MENU_PAD_96 :: f32(12) // horizontal padding around a top-level title

// UI spec 6's panel budget, as named constants rather than literals scattered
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
// The highlight is inset from the panel edge by this much on each side. UI spec 6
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
// move". Wyatt, live use of v0.51.0: *"scroll wheel works, scrollbar doesn't in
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
	// Non-nil when the item can be unavailable. Greyed out and unclickable —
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
	text:    string,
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
	return d != nil && doc_has_sel(d)
}

// Either kind of selection: the editor's, or the PREVIEW's.
//
// The two are mutually exclusive by construction -- taking one clears the other,
// so Ctrl+C is never ambiguous about which highlight it means (Wyatt,
// 2026-08-02) -- and .Copy already handles both (commands.odin's .Copy arm tries
// the preview first). `has_sel` alone does not: it asks doc_has_sel, which is the
// editor's, so a preview menu using it would grey out Copy over a live preview
// highlight -- the exact case the menu exists for.
@(private = "file")
has_sel_any :: proc(app: ^App) -> bool {
	d := app_active(app)
	if d == nil {return false}
	if doc_has_sel(d) {return true}
	// md_sel_ok, NOT the bare md_sel_on flag. A single click in the preview sets
	// `on` with both ends at the same position, and md_sel_range refuses that ("a
	// bare click selects nothing") -- so a menu keyed on the flag offered Copy
	// after every click and then failed with "the selection is too large for the
	// clipboard", which is the wrong sentence for an empty one. The flag says a
	// selection EXISTS; this asks whether it has any width.
	return md_sel_ok(d)
}

@(private = "file")
can_undo :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && len(d.undo) > 0
}

@(private = "file")
can_redo :: proc(app: ^App) -> bool {
	d := app_active(app)
	return d != nil && len(d.redo) > 0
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
is_md_view :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.md_mode != .Off
}

// Grey the toggles out on a file whose type doesn't fit the view (a new/untitled
// buffer always fits — see doc_can_*).
@(private = "file")
can_table :: proc(app: ^App) -> bool {return doc_can_table(app_active(app))}
@(private = "file")
can_md_view :: proc(app: ^App) -> bool {return doc_can_markdown(app_active(app))}
@(private = "file")
can_json :: proc(app: ^App) -> bool {return doc_can_json(app_active(app))}

@(private = "file")
is_regex :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	return d != nil && d.find.regex
}

// The filter view's context lines (HANDOFF §6dx).
@(private = "file")
is_find_all :: proc(app: ^App, _: Menu_Item) -> bool {return find_scope(app).on}
can_find_all :: proc(app: ^App) -> bool {return find_scope(app).offered}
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
is_eol_lf :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.eol == .LF}
@(private = "file")
is_eol_crlf :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.eol == .CRLF}

// The header context menu's predicates. All of them read the target column off
// menu_target_col rather than taking a parameter -- Menu_Item.enabled takes
// only the app -- which is why this menu's rows are checked against a context
// column and the bar's never are. A stale target has no column, so its rows grey.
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
can_then_by :: proc(app: ^App) -> bool {
	d := app_active(app)
	if !table_sorted(d) {return false}
	col, cok := menu_target_col(app)
	if !cok {return false}
	if _, ok := table_sort_key(d, col); ok {return true}
	return table_sort_can_add(d, col)
}

@(private = "file")
has_live_filter :: proc(app: ^App) -> bool {return table_filtered(app_active(app))}

// --- the column filter's generated dropdown --------------------------------
//
// One row per distinct value, each a checkbox, plus (Select All) -- Excel and
// PowerBI, which is what Wyatt asked for. It reuses the CONTEXT MENU wholesale:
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
menu_filter_items :: proc(app: ^App) -> []Menu_Item {
	d := app_active(app)
	clear(&app.filter_items)
	if d == nil {return app.filter_items[:]}
	f := &d.table_filter
	q := string(app.menu.query[:app.menu.query_len])
	// The search box first, then (Select All), then the values. *"there should also
	// be a search bar of sorts in this menu of the column choices... it's annoying
	// to scroll to find the one you need"* (Wyatt, v0.49.0). It is the first row
	// because a search box below the thing it searches reads as a footer.
	//
	// (Select All) is NOT filtered out by the query and stays above the values, so
	// "type three letters, Select All" means all of THE MATCHES -- which is the
	// operation the search exists to make possible. table_filter_apply reads the
	// ticks, not the rows, so this is a property of the row set alone.
	// A PLACEHOLDER, filled in at the bottom of this procedure. The label reports
	// how many values the loop below kept, and computing that up front would mean a
	// second menu_contains_fold pass over every distinct value on every keystroke --
	// affordable at the old 512-value cap and not at a list that is now allowed to
	// run to TABLE_SORT_MAX. Index 0 is fixed by these three appends, so the write
	// at the end cannot land on the wrong row.
	append(&app.filter_items, Menu_Item{})
	append(&app.filter_items, Menu_Item{cmd = .Table_Filter_All, checked = filter_all_on})
	append(&app.filter_items, sep)
	shown := 0
	for v, i in f.values {
		// THE PAYLOAD IS THE TRUE VALUE INDEX, not the row's position, so a search
		// that hides rows cannot make a click tick the wrong value. That separation
		// is the whole reason the filter survives being typed into.
		if q != "" && !menu_contains_fold(v, q) {continue}
		append(&app.filter_items, Menu_Item{cmd = .Table_Filter_Toggle, checked = filter_value_on, payload = i})
		shown += 1
	}
	// HOW MANY VALUES THERE ARE, in the row that already exists. The distinct list
	// lost its cap in this batch (see table_filter_open), so a column can now put
	// tens of thousands of checkboxes behind a scrollbar whose thumb is one pixel
	// tall -- and a list that large should say so rather than let the reader infer
	// it from the thumb. Folded into the search box rather than given a row of its
	// own: a new row is a new index, and Menu_Item.payload, menu_item_at and the
	// keyboard highlight all read indices into this slice, so a row costs four
	// seams to buy a number.
	if q == "" {
		app.filter_items[0].text = fmt.bprintf(app.menu.query_label[:], "Type to search… (%d values)", len(f.values))
	} else {
		app.filter_items[0].text = fmt.bprintf(app.menu.query_label[:], "Search: %s_ (%d of %d)", q, shown, len(f.values))
	}
	return app.filter_items[:]
}

// Is `q` in `s`, ignoring ASCII case? Hand-rolled and ASCII-only on purpose: a
// full Unicode case fold is a table this layer has no business carrying, and the
// values being searched are the column's own text, where matching `active`
// against `ACTIVE` is the whole of what anyone wants.
@(private = "file")
menu_contains_fold :: proc(s, q: string) -> bool {
	if len(q) > len(s) {return false}
	lower :: proc(b: u8) -> u8 {return b + 32 if b >= 'A' && b <= 'Z' else b}
	for i in 0 ..= len(s) - len(q) {
		ok := true
		for j in 0 ..< len(q) {
			if lower(s[i + j]) != lower(q[j]) {ok = false;break}
		}
		if ok {return true}
	}
	return false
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
menu_filter_query_back :: proc(app: ^App) -> bool {
	if !menu_dropdown_active(app) || !menu_is_filter_dropdown(app) {return false}
	if app.menu.query_len == 0 {return false} // nothing to delete: let Backspace mean what it means
	p := app.menu.query_len - 1
	for p > 0 && (app.menu.query[p] & 0xC0) == 0x80 {p -= 1}
	app.menu.query_len = p
	menu_filter_requery(app)
	return true
}

// Rebuild the visible rows and put the highlight somewhere real. The row set just
// changed under `menu.item`, and an index into the old list points at a different
// value -- or past the end -- in the new one.
@(private = "file")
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
filter_all_on :: proc(app: ^App, _: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	for on in d.table_filter.on {if !on {return false}}
	return len(d.table_filter.on) > 0
}

@(private = "file")
filter_value_on :: proc(app: ^App, it: Menu_Item) -> bool {
	d := app_active(app)
	if d == nil {return false}
	f := &d.table_filter
	return it.payload >= 0 && it.payload < len(f.on) && f.on[it.payload]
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
	// characters, which set the palette's width floor at ~700px against ui-spec 7's
	// 560 and would have made this menu wider than the whole menu bar. Saying it
	// dynamically is strictly more informative than saying it statically -- the row
	// now names the case you are actually in rather than listing both.
	// UI spec 6: "Live values in labels: Reset Zoom (125%), Tab Width (4) -- state
	// without opening Settings."
	#partial switch it.cmd {
	case .Zoom_Reset:
		return fmt.tprintf("%s (%d%%)", command_table[it.cmd].title, app.settings.zoom_pct)
	case .Font_Open:
		return fmt.tprintf("%s (tab width %d)", command_table[it.cmd].title, app.settings.tab_width)
	case .Set_File_Type:
		// "File Type: CSV…": the type the active file has, before you open the list.
		// A colon, not parentheses: three type names carry their own -- "CSV
		// (semicolon)" -- and "File Type (CSV (semicolon))…" read as a typo.
		// dropdown_w sizes from this same procedure, so the longer label widens
		// the dropdown and its hit rect together (menutest's seam check).
		d := app_active(app)
		if d == nil || d.kind != .Text {return ""}
		return fmt.tprintf("File Type: %s…", FILE_TYPES[doc_file_type(d)].name)
	case .Table_Filter_Open:
		// On a CELL's menu it sits beside "Filter to This Value", and a bare
		// "Filter…" there does not say which of the cell's two things it filters
		// by. The header's menu IS the column, so it keeps the short title.
		if app.menu.ctx && app.menu.target.surface == .Table_Cell {return "Filter Column…"}
	}
	#partial switch it.cmd {
	case .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines:
		d := app_active(app)
		if d == nil || !doc_has_sel(d) {return ""} // whole document: the plain title
		return fmt.tprintf("%s (Selection)", command_table[it.cmd].title)
	case .Unwrap_Lines, .Reflow_Paragraph:
		// The mirror of the three above, and the suffix has to differ because the
		// no-selection SCOPE differs: those default to the whole document, these to
		// the paragraph at the caret. A shared "(Selection)" would have implied the
		// same fallback for both.
		d := app_active(app)
		if d == nil || !doc_has_sel(d) {return fmt.tprintf("%s (Paragraph)", command_table[it.cmd].title)}
		return fmt.tprintf("%s (Selection)", command_table[it.cmd].title)
	}
	if it.cmd != .Table_Filter_Toggle {return ""}
	d := app_active(app)
	if d == nil {return ""}
	f := &d.table_filter
	if it.payload < 0 || it.payload >= len(f.values) {return ""}
	v := f.values[it.payload]
	// An EMPTY cell needs a name, or its row is a checkbox with nothing beside it
	// and no way to tell what it would hide. The grid draws an em dash for the same
	// reason (TABLE_EMPTY_CELL).
	return "(blank)" if v == "" else v
}

@(private = "file")
sep :: Menu_Item{}

menus := []Menu {
	{
		"File",
		'f',
		[]Menu_Item {
			{cmd = .Tab_New},
			{cmd = .Tab_Open},
			// Opens the palette's Recent Files list (§6ed), not a 30-row submenu.
			{cmd = .Open_Recent},
			// Palette-only until 2026-08-04, for the reason the text operations in
			// Edit were (ui-spec 7). It belongs here rather than with them because
			// it is not a text operation -- it does not touch the buffer; it opens
			// what the caret's line points at, which is this menu's subject and its
			// declared category. Sits with Open File for the same reason.
			{cmd = .Open_Link, enabled = has_doc},
			sep,
			// Both are dead on the Settings and Font pseudo-tabs, but not from
			// here: `enabled` says only "there is a document". The kind rule is
			// command_allowed_on (commands.odin), consulted by item_enabled below
			// AND by command_dispatch, because the palette reaches a command
			// without ever looking at a menu row.
			{cmd = .Save, enabled = has_doc},
			{cmd = .Save_As, enabled = has_doc},
			{cmd = .Reload, enabled = has_file},
			sep,
			// Tab_Close must stay live on a pseudo-tab, and this is why the rule
			// is per-command rather than "nothing runs on a Settings tab": closing
			// one is the only thing on this menu that means anything there.
			//
			// Ctrl+W does NOT do it, which an earlier version of this comment
			// claimed as the reason the row could safely go dead. The binding is
			// {.W, true, false, .Editor, .Tab_Close} (commands.odin) -- Editor
			// context -- and on a pseudo-tab main.odin sets ctx to .Settings or
			// .Font, from which resolve_key falls back to .Editor for nothing but
			// Find, Menu and History. What actually closes a pseudo-tab is Escape
			// (Settings_Close / Font_Close, both request_close_tab), the tab
			// strip's X, and this row.
			{cmd = .Tab_Close, enabled = has_doc},
			{cmd = .Reopen_Closed_Tab},
			{cmd = .Exit},
		},
	},
	{
		"Edit",
		'e',
		[]Menu_Item {
			{cmd = .Undo, enabled = can_undo},
			{cmd = .Redo, enabled = can_redo},
			{cmd = .History_Open, enabled = has_doc},
			sep,
			{cmd = .Cut, enabled = has_sel},
			{cmd = .Copy, enabled = has_sel},
			// Dead on a pseudo-tab for the same reason File > Save is, and by the
			// same shared predicate: a paste there inserted the clipboard into a
			// document nothing draws and left it .modified, so the tab-strip X or
			// File > Close Tab then asked whether to save a page with no file.
			// Cut and Copy carry no kind predicate of their own -- command_mutates_doc
			// covers Cut, and Copy off a pseudo-document is a no-op reading an
			// empty buffer.
			{cmd = .Paste, enabled = has_doc},
			sep,
			// Live on a pseudo-tab, and the precondition for that being harmless is
			// worth writing down because nothing else states it: app_open_special
			// (app.odin) builds the Settings and Font documents from a bare
			// doc_new() with no content and nothing ever writes to them, so
			// doc_select_all leaves anchor == cursor == 0 and there is no selection
			// for Cut or Copy to act on.
			//
			// That held by luck until a palette paste could put text in the
			// pseudo-buffer -- select it, and Cut went live and mutated. Cut is now
			// refused outright there by command_allowed_on (via command_mutates_doc),
			// so the invariant no longer rests on the buffer happening to be empty;
			// this row is merely a no-op rather than a harmless-for-now one.
			{cmd = .Select_All, enabled = has_doc},
			sep,
			{cmd = .Find_Open, enabled = has_doc},
			{cmd = .Replace_Open, enabled = has_doc},
			{cmd = .Find_Replace_All, enabled = has_doc},
			{cmd = .Goto_Line, enabled = has_doc},
			sep,
			// Text operations. These three were palette-only until 2026-08-04,
			// against ui-spec 7's "every command in it is also in a menu -- the
			// palette is a faster route, never the only route", and nothing in the
			// product surfaced them: someone who did not already know the names
			// could not find them at all.
			//
			// They join Format Document rather than forming a group of their own,
			// which is what makes this exactly FOUR rows and keeps ui-spec 6's
			// "nothing longer than four rows". The grouping is honest as well as
			// convenient -- all four rewrite the whole document (or the selection
			// expanded to whole lines) in one undoable batch, which is the property
			// that separates them from the editing rows above.
			//
			// Deliberately NOT a submenu. Menu_Item has no `sub` field and nothing
			// here opens a second dropdown from a row, so Edit > Text would have
			// been Newtpad's first nested widget -- child placement, its own flip,
			// its own hit-test, hover-to-open and arrow traversal, every one a new
			// producer of a coordinate in the file whose own comments call six
			// consumers of one coordinate the shape of every seam bug here. A flat
			// group satisfies the spec line for one line of data.
			{cmd = .Sort_Lines, enabled = has_doc},
			{cmd = .Sort_Lines_Desc, enabled = has_doc},
			{cmd = .Remove_Duplicate_Lines, enabled = has_doc},
			// A DIVIDER, because appending these two made Edit's longest unbroken
			// run six rows and UI spec 6 caps it at four -- caught by menutest, which
			// is the assertion doing exactly its job. They earn their own group
			// anyway: sort and dedupe REORDER lines, these two REWRAP them.
			//
			// UI spec 7's palette mockup lists both by name, and 7's own rule is that
			// every command in the palette is also in a menu.
			{cmd = .None},
			{cmd = .Unwrap_Lines, enabled = has_doc},
			{cmd = .Reflow_Paragraph, enabled = has_doc},
			// Live on any text document, not just a .json: the request was
			// illustrated with a .log file, and an extension gate excluded it. See
			// doc_can_json. Pressing it on something that is not JSON says so and
			// puts the caret on the first byte that is not.
			{cmd = .Format_Document, enabled = can_json},
			// Toggle Line Comment (§6ed) joins this group rather than starting one: at
			// 720 px the Edit dropdown had room for ONE more row before it ran under
			// the status bar (driver walk, 2026-12-11), and a new group costs a divider
			// too. Duplicate, Delete and Join Lines, Trim Trailing Whitespace and the
			// three case changes are chord-and-palette only, as Move Line Up/Down
			// always were. Convert Case was asked for as a submenu; there is no submenu
			// widget (see the text operations' comment above).
			{cmd = .Toggle_Line_Comment, enabled = has_doc},
			sep,
			{cmd = .Font_Open},
		},
	},
	{
		"View",
		'v',
		[]Menu_Item {
			{cmd = .Toggle_Wrap, checked = is_wrapped, enabled = has_doc},
			{cmd = .Toggle_Field_Wrap, checked = is_field_wrapped, enabled = has_doc},
			// File Type stays in the first group (spec 2026-12-09 §5) and the two
			// type-gated views move under a divider: five rows in one run broke the
			// four-row rule (menutest). Field wrap's split follows the type, so the
			// type sits beside it.
			{cmd = .Set_File_Type, enabled = has_text_doc},
			sep,
			{cmd = .Toggle_Table, checked = is_table, enabled = can_table},
			{cmd = .Toggle_Preview, checked = is_md_view, enabled = can_md_view},
			sep,
			{cmd = .Filter_Open, checked = is_filtered, enabled = has_doc},
			{cmd = .Find_Toggle_Regex, checked = is_regex, enabled = has_doc},
			// Find in All Tabs (HANDOFF §6ee): live only with a second tab to search.
			{cmd = .Find_Toggle_All_Tabs, checked = is_find_all, enabled = can_find_all},
			sep,
			{cmd = .Zoom_In},
			{cmd = .Zoom_Out},
			{cmd = .Zoom_Reset},
			sep,
			// Split from the four below. UI spec 6: five groups, "nothing longer
			// than four rows" -- this was one run of six mixing two different
			// kinds of thing. Opening the palette or Settings is something you do
			// while working; editing the theme, the keymap or the colour rules is
			// customisation, and the log folder belongs with those because it is
			// where you go when one of them misbehaves.
			{cmd = .Palette_Open},
			{cmd = .Settings_Open},
			sep,
			{cmd = .Theme_Edit},
			{cmd = .Keys_Edit},
			{cmd = .Rules_Edit},
			sep,
			// SPLIT 2026-08-04, and the reason is worth more than the split. These
			// five were one group with a note above it quoting ui-spec 6.2's
			// "nothing longer than four rows" -- and Open_Themes_Folder was then
			// added directly underneath that note, taking it to five. menutest
			// asserts the rule now, because the comment lost.
			//
			// The cut is by KIND rather than by count: the three above edit a config
			// file, these two open a folder. Open_Themes_Folder still sits beside
			// Theme_Edit's group for the reason it always did -- someone who has just
			// edited a theme is who needs to know where theme files live, and this
			// row is the only thing in the app that says -- and Open_Logs_Folder
			// keeps its place next to the three it diagnoses.
			//
			// That makes View six groups where 6.2 says five. Taken deliberately:
			// 6.2's numbered complaint was "eighteen items, THREE dividers, one
			// rhythm", so the durable rules are group-by-kind and the four-row cap,
			// and the count of five was a description of the item set it was written
			// against. The menu has gained rows since. The cap is the one with a test.
			{cmd = .Open_Themes_Folder},
			{cmd = .Open_Logs_Folder},
		},
	},
	{
		"Encoding",
		'n',
		[]Menu_Item {
			{cmd = .Reopen_UTF8, enabled = has_file},
			{cmd = .Reopen_UTF16LE, enabled = has_file},
			{cmd = .Reopen_CP1252, enabled = has_file},
			sep,
			// Same shape again: these set doc.modified (Enc_*) or rewrite the whole
			// buffer (Eol_*), and both are refused on a pseudo-tab by
			// command_allowed_on, not by anything in this table.
			{cmd = .Enc_UTF8, checked = is_enc_utf8, enabled = has_doc},
			{cmd = .Enc_UTF16LE, checked = is_enc_utf16le, enabled = has_doc},
			{cmd = .Enc_CP1252, checked = is_enc_cp1252, enabled = has_doc},
			sep,
			{cmd = .Eol_LF, checked = is_eol_lf, enabled = has_doc},
			{cmd = .Eol_CRLF, checked = is_eol_crlf, enabled = has_doc},
		},
	},
	{
		// The header above notes that Windows 11 Notepad has no Help menu. It also
		// does not ship outside the Store, so it has nothing to check for. A
		// standalone exe a stranger downloaded needs one reachable place to ask
		// whether it is current, and burying the product's only network command in
		// View would be worse than a short menu.
		//
		// No `enabled` predicate: this is the one row that means the same thing on
		// a Settings or Font pseudo-tab as it does on a document.
		"Help",
		'h',
		[]Menu_Item{{cmd = .Check_For_Updates}},
	},
}

// The markdown preview's context menu (right click anywhere in the pane).
//
// Wyatt, live use 2026-08-06: *"i can't drag, right-click, etc, copy, anything
// on the preview"*. The right-click half of that was not broken, it was never
// built -- main.odin reads `mouse_right_pressed` and then clears it whether or
// not anything wanted it, and the only reader was the table header's.
//
// Three rows, and deliberately only three. §9.4 says "read-only does not mean
// inert"; it does not mean a full editor menu, and every row here is something a
// reader of a rendered document actually does. Copy is the one that matters --
// the whole complaint is that a selection could be made and not taken anywhere.
preview_menu_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	// The way back to the source, from the surface you are looking at. Ctrl+M
	// already does it and the menu bar already carries it; a reader who has
	// right-clicked the preview is exactly the person who wants it.
	{cmd = .Toggle_Preview, enabled = can_md_view},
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
// Requested by a user, relayed by Wyatt: *"if you could right click the tabs to
// open the folder it's located in."* The action already existed --
// `plat.shell_reveal` is what a non-text link resolves to -- and the surface did
// not: there was no right-click on the strip at all.
//
// FOUR ROWS, DECIDED ONCE. `requested-features.md` warned that a tab menu invites
// every other per-tab command (close others, close to the right, copy path, pin)
// and that principle 3 says fight options, so the contents were settled with
// Wyatt before it was built rather than grown a row at a time. Reveal answers the
// request; Copy Path is the other thing anyone actually wants from a tab; the two
// closes are what every editor's tab menu has. Pin and Close to the Right were
// considered and left out -- pin is real state with its own ordering rules, not
// another row.
//
// The two file rows are GREYED with a reason on a tab that has no file on disk,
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
menu_cmd_col :: proc(app: ^App, doc: ^Document) -> (col: int, ok: bool) {
	if doc == nil || !doc.table {return 0, false}
	col, ok = menu_target_col(app)
	if !ok {app_note(app, MENU_TARGET_STALE_NOTE)}
	return
}

// menu_target_tab for command_dispatch: the same answer, with the notice when the
// tab the menu was opened on has gone.
menu_cmd_tab :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool) {
	doc, slot, ok = menu_target_tab(app)
	if !ok {app_note(app, MENU_TARGET_STALE_NOTE)}
	return
}

// A header (or its filter dropdown's) target on column `col` of the active
// document. The chevron, the header right-press and the tests all build it here.
menu_header_target :: proc(app: ^App, col: int, surface := Menu_Surface.Table_Header) -> Menu_Target {
	d := app_active(app)
	if d == nil {return {}}
	return {surface = surface, doc_gen = d.gen, epoch = d.offset_epoch, v = Header_Target{col = col}}
}

tab_menu_items := []Menu_Item {
	{cmd = .Tab_Reveal, enabled = tab_has_path},
	{cmd = .Tab_Copy_Path, enabled = tab_has_path},
	sep,
	{cmd = .Tab_Close_This},
	{cmd = .Tab_Close_Others, enabled = tab_has_others},
}

// --- context menus: the target model (context-menu spec §2) -----------------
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
	a, b: Md_Pos,
	on:   bool,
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
MENU_TARGET_STALE_NOTE :: "[THE MENU'S TARGET CHANGED - right-click again]"

// The editor text's menu (spec §4). Fixed skeleton: Cut and Copy grey without a
// selection rather than disappearing. Cut from the list on purpose (principle 3):
// Undo/Redo, Delete, the text operations, Word Wrap, bookmarks -- each has a chord
// and a menu-bar home.
editor_ctx_items := []Menu_Item {
	{cmd = .Cut, enabled = target_has_sel},
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Paste, enabled = has_doc},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	// Both seed their query from the selection the target carries (find_seed reads
	// the selection menu_target_apply has just put back).
	{cmd = .Find_Open, enabled = has_doc},
	{cmd = .Filter_Open, enabled = has_doc},
}

// The same menu when the press landed on a link or a file path (spec §4: only
// rows about what is under the pointer appear or disappear). A second slice
// rather than a row hidden by a predicate, so every row index of a shown menu is
// a row on screen -- the driver's `ctxmenu.item[k]` and the keyboard walk both
// index the slice.
editor_link_ctx_items := []Menu_Item {
	{cmd = .Cut, enabled = target_has_sel},
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Paste, enabled = has_doc},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Find_Open, enabled = has_doc},
	{cmd = .Filter_Open, enabled = has_doc},
	sep,
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// The gutter's menu (spec §4). The press selected the line, so these act on it.
gutter_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Cut, enabled = target_has_sel},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
}

// The filter view's menu (spec §4, C6). Every row acts on the FILTER caret and
// selection the target carries, or leaves the filter on purpose (Go to Line in
// Document is Enter's .Filter_Jump): the hidden document caret never moves --
// filter_cmd_class holds each command to that and filterkeytest runs every row
// from list focus. Show Context sits between the two separators, where the
// context-lines spec reserved it: checkable, and it anchors on the row that was
// pressed (menu_run_pick) so that row stays where it is on screen.
filter_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Filter_Jump, enabled = has_doc},
	{cmd = .Filter_Context_Toggle, checked = is_show_context, enabled = has_doc},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
}

filter_link_ctx_items := []Menu_Item {
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Filter_Jump, enabled = has_doc},
	{cmd = .Filter_Context_Toggle, checked = is_show_context, enabled = has_doc},
	sep,
	{cmd = .Bookmark_Toggle, enabled = has_doc},
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// The grid cell's menu (spec §4, C7, with the owner's 2026-12-09 change: Filter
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
	{cmd = .Copy, enabled = target_has_sel},
	{cmd = .Select_All, enabled = has_doc},
	sep,
	{cmd = .Toggle_Preview, enabled = can_md_view},
	sep,
	{cmd = .Open_Link_At, enabled = target_has_link},
}

// Does the TARGET carry a selection? Not the active document's live one: the
// rows describe what the pick will act on, and that is the captured selection
// menu_target_apply re-imposes.
@(private = "file")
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
menu_target_doc :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool) {
	if app == nil || app.menu.target.surface == .None {return nil, -1, false}
	for d, i in app.docs {
		if d != nil && d.gen == app.menu.target.doc_gen {return d, i, true}
	}
	return nil, -1, false
}

// Is the target still the thing that was right-clicked? Its document is live by
// gen; on a document surface it is the ACTIVE document; and no write that can move
// a byte offset has happened since (offset_epoch -- an append does not count).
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
			md_sel_clear(d)
			d.anchor, d.cursor = v.anchor, v.cursor
			d.block = true
			d.block_anchor_line_start, d.block_anchor_cell = v.block_anchor_line_start, v.block_anchor_cell
			d.block_cursor_line_start, d.block_cursor_cell = v.block_cursor_line_start, v.block_cursor_cell
			break
		}
		if block_active(d) {block_clear(d)}
		md_sel_clear(d) // one live selection per window
		d.anchor, d.cursor = v.anchor, v.cursor
	case Gutter_Target:
		if block_active(d) {block_clear(d)}
		md_sel_clear(d)
		d.anchor, d.cursor = v.anchor, v.cursor
	case Preview_Target:
		d.md_sel_a, d.md_sel_b, d.md_sel_on = v.a, v.b, v.on
		if v.on {d.anchor = d.cursor} // the editor's goes, per the one-selection rule
	case Filter_Row_Target:
		// The FILTER caret and selection go back, exactly as captured (the
		// filter_return_apply shape: a direct restore, valid because the gen check
		// above says the list is the one they were written against). The document
		// caret is not touched -- it is hidden, and nothing here may move it.
		d.fsel.on, d.fsel.all, d.fsel.focus = v.on, v.all, v.focus
		d.fsel.anchor, d.fsel.caret = v.anchor, v.caret
		d.fsel.gen = d.filter_gen
		md_sel_clear(d)
	case Header_Target, Tab_Target, Cell_Target:
	}
	return true
}

// The ONE route from a picked row to its command, for the click and for Enter
// alike: close (unless the row is a checkbox that stays open), re-impose the
// target for an .Active command picked on a document surface, dispatch. A bar
// dropdown's target is .None, so its rows dispatch exactly as they always did.
menu_run_pick :: proc(app: ^App, it: Menu_Item, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) {
	// Asked BEFORE the close: `target` outlives menu_close on purpose (the .Menu
	// commands read it after), so only `ctx` says whether THIS pick came off a
	// context menu. A bar row's pick -- or the bar's Commands item, which arrives
	// here with the menu already closed -- must never re-impose a stale target.
	from_ctx := app.menu.ctx
	if !command_keeps_menu_open(it.cmd) {menu_close(app)}
	app.menu.ctx_payload = it.payload
	if it.cmd == .None {return}
	if from_ctx && command_table[it.cmd].target == .Active && menu_surface_on_doc(app.menu.target.surface) {
		if !menu_target_apply(app) {return}
		// The gutter's Toggle Bookmark acts on the LINE whose number was clicked,
		// not on the caret's line: with a multi-line selection kept (the gutter
		// press rule), the caret sits at one end of it, and the command's own
		// caret-line rule would mark a line the user did not point at.
		if g, is_g := app.menu.target.v.(Gutter_Target); is_g && it.cmd == .Bookmark_Toggle {
			d, _, _ := menu_target_doc(app)
			if _, ok := doc_bookmark_toggle_at(d, g.line_start); !ok {
				app_note(app, "[BOOKMARK UNAVAILABLE HERE - the line is too far into a very large file]")
			}
			return
		}
		// The filter view's the same way: a press inside a kept multi-row selection
		// leaves the filter caret at one END of it, and the mark belongs on the row
		// that was pointed at. Still the filter's row, never the hidden caret's.
		if f, is_f := app.menu.target.v.(Filter_Row_Target); is_f && it.cmd == .Bookmark_Toggle {
			d, _, _ := menu_target_doc(app)
			if _, ok := doc_bookmark_toggle_at(d, f.line_start); !ok {
				app_note(app, "[BOOKMARK UNAVAILABLE HERE - the line is too far into a very large file]")
			}
			return
		}
		// Show Context anchors on that same pressed row (HANDOFF §6dx): "right-click
		// and inspect the surrounding lines" means the row under the pointer stays
		// put while its neighbours open around it.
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
// point in one gesture (owner's decision), the way native context menus behave.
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
menu_open_target :: proc(app: ^App, items: []Menu_Item, x, y: f32, tg: Menu_Target, keyboard := false) {
	app.menu.mode = false
	app.menu.open = -1
	app.menu.query_len = 0 // a search box starts empty on every open
	app.menu.ctx = true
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
	// The menu bar is hidden by settings but showing right now because Alt was
	// tapped. TRANSIENT and never persisted -- it is cleared by menu_close, so
	// Esc, a picked command and a click away all put the bar back automatically
	// rather than each having to remember to.
	//
	// Windows' own convention (Explorer, Office, Firefox): Alt reveals, the bar
	// goes again when you are done with it. Wyatt chose it over a latch on the
	// grounds that a latch makes Alt a second Settings toggle.
	revealed: bool,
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
	// UI spec 6 asks for them to be two colours precisely because they are two
	// states. **Not zero-initialised to a valid row**: every place that sets
	// `item = -1` sets this too, or row 0 draws as hovered before the pointer has
	// been anywhere near it.
	hover: int,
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
	// row; kept so a reopen of the same menu (the filter's) can honour it.
	ctx_kbd:   bool,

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
}

// Must be called before the first frame: the zero value of `open` is 0, which
// means "the File dropdown is open", so an uninitialised Menu_State starts the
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
// Does the menu bar occupy a row this frame, and what that makes CHROME_TOP.
//
// Applied ONCE per frame and BEFORE anything reads CHROME_TOP. The input pass
// and the draw run at different points in the frame and must agree about the
// same 30px: if the bar appeared for the draw but not for the hit-test, every
// click in the document would land one row off -- HANDOFF §6j's bug class with
// the whole window as its subject rather than one widget.
// UI spec 5: "360px -- the menu bar collapses to ☰". A hard floor on the
// window width, independent of the setting: five titles plus the Commands item
// do not fit, and a bar whose items run off the edge is worse than one that
// stood down cleanly.
MENU_BAR_MIN_W_96 :: f32(360)

menu_bar_apply :: proc(app: ^App, winw: f32) {
	// Below the floor the bar cannot appear AT ALL -- not by setting, and not by
	// Alt either. Letting Alt force it up at 330px would reveal a row whose own
	// titles are clipped, which is the state §5 collapses to avoid. The rail's
	// hamburger is the route at that width, and it is always there.
	fits := winw >= sx(MENU_BAR_MIN_W_96)
	MENU_BAR_SHOWN = fits && (app.settings.show_menu_bar || app.menu.revealed)
	chrome_apply()
}

menu_close :: proc(app: ^App) {
	// The Alt reveal ends with the interaction it was for. Every dismissal path
	// -- Esc, a picked command, a click away -- already funnels through here, so
	// none of them has to remember the bar separately.
	app.menu.revealed = false
	app.menu.mode = false
	app.menu.open = -1
	app.menu.item = -1
	app.menu.hover = -1
	app.menu.ctx = false
	app.menu.ctx_items = nil
	app.menu.query_len = 0
	// A drag cannot outlive the list it scrolls. Escape mid-drag would otherwise
	// leave the latch set with no dropdown under it, and the next press anywhere
	// on screen would resume scrolling nothing.
	app.menu.scroll_drag = false
	app.menu.scroll_grab = 0
}

// Covers `ctx` as well as the bar: without it, a click outside a context menu
// would not be recognised as "dismiss", because the only other doorway to
// dismissal (main.odin's alt_tapped toggle and the Ctx.Menu key-routing
// branch) both gate on this proc, not on `open`.
menu_is_active :: proc(app: ^App) -> bool {return app.menu.mode || app.menu.open >= 0 || app.menu.ctx}

// Whether an open dropdown exists to draw or hit-test, bar or context.
// Deliberately not the same question as menu_is_active: bare Alt-tap keyboard
// mode (mode == true, open == -1, ctx == false) is "active" for key routing
// but has no dropdown here, so reusing menu_is_active as this guard would
// fall through to menus[-1] in menu_items.
@(private = "file")
menu_dropdown_active :: proc(app: ^App) -> bool {return app.menu.open >= 0 || app.menu.ctx}

is_menu_cmd :: proc(c: Command_Id) -> bool {
	#partial switch c {
	case .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back:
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

// Click handling for the bar and any open dropdown. Returns true if the click
// was consumed. Must run before the tab strip and scrollbar handlers.
// Once a dropdown is open, moving the pointer across the bar switches to the
// menu under it — how every native menu behaves. Without it the bar feels dead:
// you open File, slide to Edit, and nothing happens until you click again.
//
// Only while something is open. Hovering the bar with everything closed must not
// open anything, or the menu drops down whenever the pointer crosses the row.
menu_hover_update :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window) {
	if app.menu.open < 0 {return}
	cx, cy := plat.window_cursor_client(win)
	if f32(cy) < TAB_STRIP_H || f32(cy) >= TAB_STRIP_H + MENU_BAR_H {return}
	if i := menu_title_at(t, f32(cx)); i >= 0 && i != app.menu.open {
		menu_open_at(app, i)
	}
}

// Highlight the dropdown row under the pointer, so the mouse and the keyboard
// agree about what is selected before a click lands.
//
// Queries the cursor rather than reading win.mouse_y: WM_MOUSEMOVE only records
// a position while a button is held (it exists for drag-select), so mouse_y is
// wherever the last click landed and never moves during a plain hover.
menu_hover_item :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window) {
	if !menu_dropdown_active(app) {return}
	cx, cy := plat.window_cursor_client(win)
	// Writes `hover` ONLY. It used to write `item`, the keyboard cursor, which
	// meant a pointer resting over the dropdown decided what Enter would run.
	// A disabled row is not hovered -- it cannot be picked, so highlighting it
	// would promise a click that does nothing.
	app.menu.hover = -1
	if r := menu_item_at(t, app, f32(cx), f32(cy), f32(win.width), f32(win.height)); r >= 0 {
		if item_enabled(app, menu_items(app)[r]) {app.menu.hover = r}
	}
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
	// close a tab behind it (spec §6).
	if !win.mouse_pressed && !(win.mouse_middle_pressed && menu_dropdown_active(app)) {return {}, false}
	mx, my := f32(win.mouse_x), f32(win.mouse_y)
	if !win.mouse_pressed {
		if !menu_dropdown_hit(t, app, mx, my, w, h) {menu_close(app)}
		consume_click(win)
		return {}, true
	}

	if MENU_BAR_SHOWN && my >= TAB_STRIP_H && my < TAB_STRIP_H + MENU_BAR_H {
		if cmd := menu_bar_command_at(t, w, mx); cmd != .None {
			menu_close(app)
			consume_click(win)
			return {cmd = cmd}, true
		}
		if i := menu_title_at(t, mx); i >= 0 {
			if app.menu.open == i {menu_close(app)} else {menu_open_at(app, i)}
		} else {
			menu_close(app) // empty bar area: swallow, don't move the caret
		}
		consume_click(win)
		return {}, true
	}

	if menu_dropdown_active(app) {
		picked := Command_Id.None
		inside := menu_dropdown_hit(t, app, mx, my, w, h)
		if idx := menu_item_at(t, app, mx, my, w, h); idx >= 0 {
			row := menu_items(app)[idx]
			if item_enabled(app, row) {picked = row.cmd;it = row}
		}
		// Any click while a dropdown is open is consumed, as native menus do —
		// clicking away closes it rather than also moving the caret.
		//
		// THREE outcomes, not two, and the third is the one that was missing:
		//
		//   - a row that ticks a checkbox   -> run it, STAY OPEN. A menu closing on
		//     every click is right for a command and wrong for a multi-select:
		//     ticking one value, having the list vanish, and reopening it to tick a
		//     second is not a gesture anyone would design, and it is what shipped in
		//     v0.49.0. command_keeps_menu_open names the rows that stay.
		//   - dead space INSIDE the box     -> do nothing, STAY OPEN. The separator,
		//     the search-box label, the scrollbar strip and a disabled row all reach
		//     here with picked == .None, and every one of them used to dismiss the
		//     menu (Wyatt, v0.50.0). Native menus swallow these; so does this now.
		//   - anything else                 -> close.
		//
		// `inside` has to come from menu_dropdown_hit rather than from
		// `menu_item_at(...) < 0`, because that is precisely the conflation that
		// caused the bug -- see menu_dropdown_hit's comment.
		// A picked row is menu_run_pick's to close or keep; only a pick of
		// NOTHING outside the box closes here.
		if picked == .None && !inside {menu_close(app)}
		consume_click(win)
		return it, true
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
// cannot be grey here and still run from the palette; the second is this row's
// local availability -- a selection to cut, a file to reload, history to undo --
// which only the menu has any reason to know.
// Why a row is greyed out, in the accelerator's column.
//
// UI spec 6: "Table View greys out on a .md file with no explanation. Show the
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
command_disabled_hint :: proc(cmd: Command_Id) -> string {
	#partial switch cmd {
	case .Toggle_Table:
		// Actionable: the grid follows the file's TYPE, and the type is one menu
		// row away when the guess (or the extension) is wrong.
		return "delimited text only — File Type…"
	case .Toggle_Preview:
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
	case .Toggle_Preview:
		if d != nil && d.kind == .Text && !doc_can_markdown(d) {return command_disabled_hint(it.cmd)}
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
	if command_mutates_doc(it.cmd) && doc_read_only_view(app_active(app)) && !table_undo_allowed(app_active(app), it.cmd) {return false}
	return it.enabled == nil || it.enabled(app)
}

// First selectable item at or after `from`, walking `dir`. Skips separators and
// disabled rows so keyboard navigation never parks on something inert.
menu_step :: proc(app: ^App, mi, from, dir: int) -> int {
	return menu_step_walk(app, menus[mi].items, from, dir)
}

// The same walk over ANY row set -- a context menu's included, which has no
// index into `menus` and which menu_step therefore could not serve. That gap is
// why Down on an open context menu used to replace it with the File menu.
//
// Starts at the row AFTER `from` in `dir` (from = -1 with dir = 1 is "the first
// selectable row"), and wraps. -1 when nothing is selectable.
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

menu_open_at :: proc(app: ^App, mi: int) {
	// A bar dropdown and the context menu must never both be "open" at once:
	// menu_items and menu_origin test `ctx` before `open`, so leaving ctx set
	// here left open==0 && ctx==true reachable -- commands.odin's Ctx.Menu
	// keyboard routing calls this with `open < 0` as its only test, which is
	// true for a context menu too (ctx never touches `open`), so a stray key
	// while a context menu was up silently swapped it for File's dropdown
	// while still reading ctx_items for the draw and hit-test. Clearing
	// ctx_items and the target alongside ctx matches menu_close, so no stale
	// slice or target survives into the bar menu.
	app.menu.ctx = false
	app.menu.ctx_items = nil
	app.menu.target = {}
	app.menu.query_len = 0
	app.menu.mode = true
	app.menu.open = clamp(mi, 0, len(menus) - 1)
	app.menu.item = menu_step(app, app.menu.open, 0, 1)
	app.menu.hover = -1
	app.menu.top = 0 // the draw scrolls this ONCE, to bring the highlight into view
	app.menu.item_scrolled = -2
	app.menu.rows = 0
}

// Open the TAB context menu on `slot`, at the point the caller measured. The
// target names the tab's DOCUMENT by gen (menu_target_tab), not the slot: a
// close-then-open between the open and the pick puts a different document in
// that slot, and a slot-addressed Close Tab would close it.
//
// THE Y IS THIS PROCEDURE'S, not the caller's, and that is where the bug was.
//
// menu_hit_test claims every click in the band [TAB_STRIP_H, TAB_STRIP_H +
// MENU_BAR_H) for the menu BAR before it looks at any open dropdown. A tab menu
// anchored at TAB_STRIP_H therefore puts its FIRST ROW inside that band, and
// clicking that row reads as "empty bar area": the menu closes and nothing runs.
// That shipped in v0.43.0 as "the right click on tab does not open explorer to
// the path" -- and it was always the first row, whichever row that was.
//
// The caller passed the y before. Now it cannot, so the rule cannot be got wrong
// at a second call site, and menutest can assert it.
menu_open_tab_ctx :: proc(app: ^App, x: f32, slot: int) {
	if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {return}
	d := app.docs[slot]
	tg := Menu_Target{surface = .Tab, doc_gen = d.gen, epoch = d.offset_epoch, v = Tab_Target{slot = slot}}
	menu_open_target(app, tab_menu_items, x, TAB_STRIP_H + MENU_BAR_H, tg)
}

// --- layout ---

@(private = "file")
title_w :: proc(t: ^plat.Text, s: string) -> f32 {
	// Measured (Hearth batch 2): `File` and `View` are different widths now.
	return chrome_text_w(t, s, UI_PX) + 2 * MENU_PAD
}

// x range of top-level menu `i` in the bar.
menu_title_rect :: proc(t: ^plat.Text, i: int) -> (x0, x1: f32) {
	x := f32(0)
	for m, k in menus {
		w := title_w(t, m.title)
		if k == i {return x, x + w}
		x += w
	}
	return 0, 0
}

// Which top-level title is at client x (in the bar row), or -1.
menu_title_at :: proc(t: ^plat.Text, mx: f32) -> int {
	for _, i in menus {
		x0, x1 := menu_title_rect(t, i)
		if mx >= x0 && mx < x1 {return i}
	}
	return -1
}

// The bar's right-hand `Commands  Ctrl+P` item, as a box with its label and its
// chord already placed. UI spec §4's mockup ends the bar with
// `File Edit View Encoding Help │ Commands Ctrl+P`; this replaces the settings
// gear that used to sit in that spot.
//
// ONE geometry, consumed by the draw, the hit-test AND the hover fill. The gear
// got away with computing its box in two places -- menu_hit_test and menu_draw
// held the same `width - SCROLLBAR_W - sx(GEAR_W_96)` arithmetic -- purely
// because its width was a CONSTANT, so the two copies could not drift. This
// item's width comes from a measured label plus a chord read out of the keymap,
// which means two sites would become two answers the first time either changes,
// and a click would land on a box the user cannot see. That is HANDOFF §6j's
// bug class, and CLAUDE.md's one-layout-per-widget rule is the countermeasure.
//
// ok=false when the bar is too narrow to hold the item clear of the last title:
// DROPPED, not clipped and not overlapped. Same call find_actions makes on the
// replace row, for the same reason -- a control sitting half under the Help
// menu is one the user can see and cannot press.
Menu_Bar_Command :: struct {
	using box: ui.Button, // label, chord, box, label origin, chord origin
	sep_x:     f32, // the 1px separator standing in the gap to its left
}

menu_bar_command :: proc(t: ^plat.Text, width: f32) -> (out: Menu_Bar_Command, ok: bool) {
	// BUILT ON ui.Button. The box, the label origin and the chord origin were
	// computed here by hand; that is ui.button_layout's whole job, and this was
	// the second copy of it. `snap` because the bar's glyphs want whole pixels for
	// the same reason the find bar's buttons do.
	h := sx(22) // UI spec 2: menu item 22 tall
	// The bar's SHARED baseline, not a fraction of this box -- every title on the
	// row sits on it, and a Commands item on its own baseline would read as a typo.
	// pad: UI spec 2, menu item padding 0 10.
	m := chrome_metrics(t, h, sx(10), sx(8), menu_bar_baseline(t) - (TAB_STRIP_H + (MENU_BAR_H - h) * 0.5), .Body, .Caption, snap = true)
	label, chord := "Commands", command_chord(.Palette_Open)
	w := ui.button_width(label, chord, m)
	out.box = ui.button_layout(width - SCROLLBAR_W - w, TAB_STRIP_H + (MENU_BAR_H - h) * 0.5, label, chord, m)
	out.sep_x = out.x - sx(7)
	_, last_title_right := menu_title_rect(t, len(menus) - 1)
	if out.sep_x <= last_title_right + sx(6) {return {}, false}
	return out, true
}

// The box a click at mx landed on, as a command. Reads menu_bar_command -- it
// does not re-derive the box.
menu_bar_command_at :: proc(t: ^plat.Text, width, mx: f32) -> Command_Id {
	c, ok := menu_bar_command(t, width)
	if !ok {return .None}
	// Y IS NOT CHECKED HERE, deliberately: menu_hit_test has already established
	// the click is inside the bar row before calling this, and ui.button_hit's
	// vertical bounds are the 22px item box inside a 30px row -- using it would
	// make the top and bottom 4px of the bar dead where they are currently live.
	if mx >= c.x && mx < c.x + c.w {return .Palette_Open}
	return .None
}

// The open dropdown's rows: a bar dropdown's own Menu.items, or ctx_items for
// a context menu. Every draw/hit-test/scroll proc below reads through here
// instead of indexing `menus` by the open index directly, so a context menu is
// a second ANCHOR onto the same machinery rather than a second copy of it.
// Callers must already know a dropdown is open (menu_dropdown_active) —
// app.menu.open == -1 with ctx == false is not a valid index into `menus`.
menu_items :: proc(app: ^App) -> []Menu_Item {
	if app.menu.ctx {return app.menu.ctx_items}
	return menus[app.menu.open].items
}

// Unclamped anchor of the open dropdown. A bar dropdown's x comes from its
// title's rect (menu_title_rect, hence `t` — title width is glyph metrics,
// not something this proc can know on its own); its y is always the row
// below the bar. A context menu's anchor is whatever menu_open_target was given.
// menu_dropdown_rect is what applies the window-edge clamp; this proc must
// return the pre-clamp point, or a menu anchored near the edge would be
// clamped once here and again there against a different reference width.
menu_origin :: proc(t: ^plat.Text, app: ^App) -> (x0, y0: f32) {
	if app.menu.ctx {return app.menu.ctx_x, app.menu.ctx_y}
	x0, _ = menu_title_rect(t, app.menu.open)
	// UI spec 6: "2px gap below the bar." The dropdown used to start flush against
	// the menu bar, so the panel border and the bar's bottom edge were one line.
	return x0, TAB_STRIP_H + MENU_BAR_H + sx(MENU_BAR_GAP_96)
}

// --- drawing ---

menu_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, win: ^plat.Window, width, height: f32, trace: ^Menu_Draw_Trace = nil) {
	// Hidden: no bar, no titles, no Commands item. A DROPDOWN can still be open
	// over the document -- the rail's hamburger opens one without the bar coming
	// back -- so that draw is below this return, not inside the branch.
	if !MENU_BAR_SHOWN {
		if menu_dropdown_active(app) {menu_draw_dropdown(dl, t, app, width, height, trace)}
		return
	}
	base_y := menu_bar_baseline(t)
	rd.rects(dl, []plat.Quad{{pos = {0, TAB_STRIP_H}, size = {width, MENU_BAR_H}, color = g_theme[.Bg_Panel]}})

	cx, cy := plat.window_cursor_client(win)
	in_bar := f32(cy) >= TAB_STRIP_H && f32(cy) < TAB_STRIP_H + MENU_BAR_H
	hover := menu_title_at(t, f32(cx)) if in_bar else -1

	for m, i in menus {
		x0, x1 := menu_title_rect(t, i)
		lit := i == app.menu.open || (app.menu.open < 0 && i == hover)
		if lit {
			rd.rects(dl, []plat.Quad{{pos = {x0, TAB_STRIP_H}, size = {x1 - x0, MENU_BAR_H}, color = g_theme[.Bg_Hover]}})
		}
		chrome_text(dl, m.title, x0 + MENU_PAD, base_y, UI_PX, g_theme[.Text_Secondary]) // menu titles are text-2 (spec 1.1)
		// Underline the mnemonic while in keyboard menu mode, the way Windows
		// reveals access keys only once Alt has been pressed. As wide as the first
		// letter MEASURED -- `F` and `V` are not one width any more.
		if app.menu.mode && len(m.title) > 0 {
			_, fl := utf8.decode_rune_in_string(m.title)
			uw := chrome_text_w(t, m.title[:fl], UI_PX)
			rd.rects(dl, []plat.Quad{{pos = {f32(int(x0 + MENU_PAD + 0.5)), base_y + sx(2)}, size = {uw, sx(1)}, color = g_theme[.Text_Primary]}})
		}
	}

	// The right-hand `│ Commands  Ctrl+P`, UI spec §4. Every coordinate below
	// comes out of menu_bar_command -- the box, the separator, the label origin,
	// the chord origin -- and menu_bar_command_at answers the click against the
	// same call. Nothing here computes a coordinate of its own.
	if c, ok := menu_bar_command(t, width); ok {
		if in_bar && f32(cx) >= c.x && f32(cx) < c.x + c.w {
			rd.rects(dl, []plat.Quad{{pos = {c.x, c.y}, size = {c.w, c.h}, color = g_theme[.Bg_Hover], radius = {RADIUS_MENU_BAR_ITEM, RADIUS_MENU_BAR_ITEM, RADIUS_MENU_BAR_ITEM, RADIUS_MENU_BAR_ITEM}}})
		}
		rd.rects(dl, []plat.Quad{{pos = {c.sep_x, TAB_STRIP_H + (MENU_BAR_H - sx(16)) * 0.5}, size = {hairline(), sx(16)}, color = g_theme[.Border_Subtle]}})
		chrome_text(dl, c.label, c.tx, c.ty, UI_PX, g_theme[.Text_Secondary])
		chrome_text(dl, c.chord, c.cx, c.ty, UI_SMALL_PX, g_theme[.Text_Muted])
	}

	if !menu_dropdown_active(app) {return}
	menu_draw_dropdown(dl, t, app, width, height, trace)
}

// What the dropdown draw actually painted, row by row: ctxmenuseamtest holds it
// against menu_layout().rows, so a draw that re-derives a coordinate instead of
// reading the layout fails there (the Draw_Trace pattern, for the menu).
Menu_Draw_Trace :: struct {
	x0, y0, w, h: f32,
	rows:         [dynamic]Menu_Row_Rect,
}

@(private = "file")
menu_draw_dropdown :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, width, height: f32, trace: ^Menu_Draw_Trace = nil) {
	items := menu_items(app)
	// EVERY coordinate below comes out of menu_layout -- the box, the rows, the
	// gutter, the bar -- and the hit-test, the hover, the wheel and the scrollbar
	// read the same call. Nothing here computes a coordinate of its own, and
	// nothing here resolves the scroll: that is menu_settle's, in the input phase.
	L := menu_layout(t, app, width, height)
	x0, y0, dw, h := L.x0, L.y0, L.w, L.h
	if trace != nil {clear(&trace.rows)}

	// The trace records the panel quad AS HANDED to the GPU, not the layout it
	// came from: a trace that copies the producer can never see the draw drift.
	// Hearth batch 1 (UI spec 6.2, 19.1): the panel is a raised surface with a
	// flat Lift under it, drawn first. The shape (square, today's size) waits for
	// batch 4.
	rd.rect(dl, {pos = {x0 - sx(1), y0 + lift_px()}, size = {dw + sx(2), h + sx(2)}, color = g_theme[.Lift]})
	box := []plat.Quad {
		{pos = {x0 - sx(1), y0}, size = {dw + sx(2), h + sx(2)}, color = g_theme[.Border_Strong]},
		{pos = {x0, y0 + sx(1)}, size = {dw, h}, color = g_theme[.Bg_Raised]},
	}
	rd.rects(dl, box)
	if trace != nil {trace.x0, trace.y0, trace.w, trace.h = box[1].pos.x, box[1].pos.y, box[1].size.x, box[1].size.y}

	gutter := L.gutter
	pad := L.pad
	for r in L.rows {
		i := r.i
		it := items[i]
		y := r.y
		if it.cmd == .None && it.text != "" { // a label row: the filter's search box
			rd.rects(dl, []plat.Quad{{pos = {x0 + sx(4), y + sx(3)}, size = {dw - sx(8), MENU_ITEM_H - sx(6)}, color = g_theme[.Bg_Sunk]}}) // a text field (spec 1.2)
			// Muted when it is showing the prompt, primary when it is showing what
			// was typed -- the same distinction the find bar draws, so an empty box
			// cannot be read as a query that matches nothing.
			typed := app.menu.query_len > 0
			chrome_text(dl, it.text, x0 + sx(12), menu_row_baseline(t, y), UI_PX, g_theme[.Text_Primary] if typed else g_theme[.Text_Muted])
			// The y and height the quad and text above were handed.
			if trace != nil {append(&trace.rows, Menu_Row_Rect{i, y, MENU_ITEM_H})}
			continue
		}
		if it.cmd == .None { // separator: its height is the layout's (item_h)
			rd.rects(dl, []plat.Quad{{pos = {x0 + sx(8), y + r.h * 0.5}, size = {dw - sx(16), sx(1)}, color = g_theme[.Border_Subtle]}})
			if trace != nil {append(&trace.rows, Menu_Row_Rect{i, y, r.h})}
			continue
		}
		// Recorded here, from the y every quad and text call below is handed (the
		// highlight at y, MENU_ITEM_H tall; the label at y + MENU_ITEM_H - sx(7)).
		if trace != nil {append(&trace.rows, Menu_Row_Rect{i, y, MENU_ITEM_H})}
		on := item_enabled(app, it)
		// ONE fill for mouse and keyboard since Hearth (UI spec 6.2): only one row
		// is highlighted at a time, so the two never need telling apart, and v0.117.0's
		// accent slab was louder than the text on it. The keyboard row takes
		// Selection_List (= Bg_Hover in D) so a theme can still split them.
		//
		// Inset from the panel edge on both sides. UI spec 6 names a highlight that
		// runs edge to edge as "the single biggest reason the menus read as
		// unfinished in the screenshots"; the filter dropdown's search row below has
		// always inset itself and the item highlight never did.
		if on && (i == app.menu.item || i == app.menu.hover) {
			hp := sx(MENU_PANEL_PAD_96)
			fill := g_theme[.Selection_List] if i == app.menu.item else g_theme[.Bg_Hover]
			rd.rects(dl, []plat.Quad{{pos = {x0 + hp, y}, size = {dw - 2 * hp, MENU_ITEM_H}, color = fill}})
		}
		ty := menu_row_baseline(t, y)
		if it.checked != nil && it.checked(app, it) {
			// Centred in the gutter menu_gutter reserved -- the same producer the
			// width budget read, so a menu with no checkable row reserves nothing
			// and this branch cannot run on one. Centred on its MEASURED width.
			chrome_text(dl, "✓", x0 + pad + (gutter - chrome_text_w(t, "✓", UI_PX)) * 0.5, ty, UI_PX, g_theme[.Accent]) // a check is state: the accent (spec 1.3, 6.2)
		}
		// A generated row shows its VALUE; every other row shows its command's
		// title. One lookup, so the width budget below and the draw cannot disagree
		// about how long a row is.
		label := menu_item_label(app, it)
		if label == "" {label = command_table[it.cmd].title}
		// Text_Primary on every enabled row, highlighted or not (spec 6.2); a
		// disabled label is Text_Dim, the one place WCAG exempts (its reason, in
		// the hint column, stays Text_Muted and readable).
		lab_col := g_theme[.Text_Primary] if on else g_theme[.Text_Dim]
		chrome_text(dl, label, x0 + pad + gutter, ty, UI_PX, lab_col)
		// The accelerator, or -- when the row is greyed out for a reason worth
		// giving -- that reason in its place.
		trailing := command_chord(it.cmd)
		if !on {
			if why := item_disabled_reason(app, it); why != "" {trailing = why}
		}
		if trailing != "" {
			// Right-aligned on its MEASURED width, at caption size (spec §2.5). The
			// origin is floored rather than rounded so the right edge never passes
			// the content edge by a rounding half-pixel.
			chrome_text(dl, trailing, f32(int(x0 + dw - pad - menu_text_w(t, trailing, UI_SMALL_PX))), ty, UI_SMALL_PX, g_theme[.Text_Muted])
		}
	}

	// THE ▲/▼ ARROWS ARE GONE, and the scrollbar below is their replacement rather
	// than their companion. *"it looks like the arrows are underneath it?"* (Wyatt,
	// v0.53.0) -- they were, literally: drawn at `dw - sx(16)` while the bar's lane
	// starts at `dw - sx(12)`, so a muted glyph sat across the thumb's travel.
	//
	// Moving them left would have put them back over row text, which is where they
	// already hit-tested to the row behind them (§6br's Owed). Removing them costs
	// NOTHING, and that is checkable rather than a matter of taste: they appeared
	// exactly when `top > 0` or `top + rows < len(items)`, and either of those makes
	// `len(items) > rows` true, which is precisely when the scrollbar draws. The
	// arrow set was a subset of the bar's, so the bar says everything they said and
	// adds how much and where. They existed because for one release there was
	// nothing else to say it -- see menu_wheel's comment on that gap.
	//
	// A SCROLLBAR, when there is more than fits. Proportional thumb, same shape as
	// the document's, and draggable through the same Vbar.
	//
	// Through the same producer menu_item_at excludes the lane with and
	// menu_scroll_press starts a drag from, so what is painted, what refuses a row
	// and what can be grabbed are one decision rather than three expressions that
	// agree today. The thumb's position in particular used to be derived here off
	// `total - app.menu.rows`, which is not the range a drag can reach -- rows are
	// not all one height, so the two disagreed wherever a separator was in play.
	if b := L.vbar; b.shown {
		track := max(sx(MENU_SCROLLBAR_W_96), 2)
		rd.rects(dl, []plat.Quad {
				{pos = {b.x, b.track_y}, size = {track, b.track_h}, color = g_theme[.Bg_Raised]},
				{pos = {b.x, b.thumb_y}, size = {track, b.thumb_h}, color = g_theme[.Scrollbar_Thumb]},
			},
		)
	}
}

// Geometry of the open dropdown. The single source both the draw and the
// hit-test consume, so they cannot disagree — every seam bug found so far has
// been a pair of expressions in two different procs.
// RETURNS y0 AS WELL AS x0, and that is the whole of the flip-up fix rather than
// a convenience. The draw and the hit-test used to each call menu_origin for
// their own y and only ask this proc for x/w/h, so a flip computed in one of them
// would be a menu drawn in one place and clickable in another — CLAUDE.md's one
// layout per widget, in the exact shape (draw and hit-test deriving the same
// coordinate separately) that this file's own comments say every seam bug here
// has taken. Both consumers read y0 from here now.
menu_dropdown_rect :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (x0, y0, w, h: f32) {
	if !menu_dropdown_active(app) {return 0, 0, 0, 0}
	items := menu_items(app)
	ox, oy := menu_origin(t, app)
	w = dropdown_w(app, t, items)
	// item_h, THE row-height rule the draw and the hit-test walk with. This sum
	// used to be its own expression -- `MENU_ITEM_H if cmd != .None else 0.4` --
	// which measured the filter dropdown's search row (a .None row WITH text, a
	// full row to item_h) at 0.4 of one: the box came up 0.6 rows short of its
	// own rows, and the last value row fell off the bottom of an unscrolled list.
	full := f32(0)
	for it in items {full += item_h(it)}

	// Clamped to the window, and the two axes still are not the same kind of
	// clamp. x0 REPOSITIONS: an anchor too close to the right edge slides the
	// whole dropdown left so it still fits. y0 FLIPS: when the room below the
	// anchor cannot hold the menu and there is more room above it, the menu's
	// BOTTOM edge goes at the anchor instead of its top.
	//
	// This used to cap downward only, and the comment here said a flip-up was
	// owed "if a context-menu anchor is ever near the bottom", then argued the
	// case was unreachable because column headers sit at the top of the grid.
	// The header does sit at the top of the grid; on a short enough window the
	// top of the grid IS near the bottom of the window, which is exactly how it
	// was reached — "it does not scroll, there is no scroll bar in this instance,
	// and the menu is behind the bottom of window menu items" (Wyatt, live use,
	// v0.36.0). What was reachable was never about the anchor being unusual.
	//
	// `above > below` is what keeps a BAR dropdown from flipping over the menu
	// bar that opened it: its anchor is TAB_STRIP_H + MENU_BAR_H from the top, so
	// there is almost never more room above than below, and no special case on
	// `ctx` is needed to say so. A window short enough to fail that test has no
	// good answer available in either direction.
	//
	// The downward cap still floors at MENU_ITEM_H, and the rows past the cap are
	// still not clickable (menu_item_at requires my < height), so the residual
	// case is a visibility one and not a safety one — as before.
	// A CEILING IN ROWS, not just in window height. A hand-written menu is a dozen
	// rows and never reaches it; the column filter GENERATES its rows -- one per
	// distinct value in the column, with no cap of its own since 2026-08-02, so up
	// to TABLE_SORT_MAX of them -- and without this the dropdown is as tall as the
	// window, which is not a menu, it is a wall. *"there's no scroll bar, it
	// shouldn't be the full vertical height of the window... something reasonable"*
	// (Wyatt, v0.49.0).
	//
	// The scroll machinery to go under it already existed (menu.top, rows_fitting,
	// and ▲/▼ arrows that no longer exist -- v0.54.0 removed them as a strict subset
	// of what the scrollbar says); what it never had was a reason to trigger or a
	// way to drive it with the mouse. Both arrived with this.
	// ...AND ONLY ON A GENERATED ROW SET. This first shipped unconditional, and the
	// Edit menu is 12 command rows and 5 separators -- fourteen rows' worth, past a
	// cap of twelve -- so Font became unreachable again, which is the exact bug the
	// ▲/▼ arrows (since removed, v0.54.0) were added for in the first place. menutest
	// caught it; the constant's own comment ("enough that no hand-written menu is
	// ever clipped") was simply wrong, and a menu nobody generated has never needed
	// this because a person typed every row of it.
	if menu_is_filter_dropdown(app) {full = min(full, MENU_MAX_ROWS * MENU_ITEM_H)}
	below := max(0, height - oy - sx(4))
	above := max(0, oy - sx(4))
	if full > below && above > below {
		h = min(full, max(MENU_ITEM_H, above))
		y0 = max(0, oy - h)
	} else {
		h = min(full, max(MENU_ITEM_H, below))
		y0 = oy
	}
	// x: a CONTEXT menu FLIPS LEFT when its top-left at the pointer would leave
	// the window -- UI spec §6, "flip left if it would leave the work area" -- so
	// its right edge lands at the pointer rather than the menu sliding under it to
	// wherever it happens to fit. A bar dropdown still slides: its anchor is a
	// title, and a dropdown hanging off the title's LEFT edge would belong to the
	// title beside it. Either way it never starts left of the window.
	if app.menu.ctx && ox + w > width {
		x0 = max(0, ox - w)
	} else {
		x0 = max(0, min(ox, width - w))
	}
	return
}

// The open dropdown's geometry, row by row, from ONE producer (CLAUDE.md, one
// layout per widget): the draw, menu_item_at, menu_dropdown_hit, the hover, the
// wheel and the scrollbar all read this and none re-derives a coordinate. The
// rows are the ones the draw will emit, starting at `top`, each at the y the
// draw paints it and the hit-test accepts it.
//
// Pure: reads `app.menu.top` and never writes it. Scroll resolution is
// menu_settle's, in the input phase -- it used to run inside the draw, which
// CLAUDE.md forbids, and which is how a drag could be undone by the next paint.
Menu_Row_Rect :: struct {
	i:    int, // index into menu_items(app), separators included
	y, h: f32,
}

Menu_Layout :: struct {
	x0, y0, w, h, items_y0: f32,
	top, count:             int,
	rows:                   []Menu_Row_Rect, // context.temp_allocator, rebuilt per call
	vbar:                   Vbar,
	lane:                   f32,
	gutter, pad:            f32,
}

menu_layout :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (L: Menu_Layout) {
	if !menu_dropdown_active(app) {return}
	items := menu_items(app)
	L.x0, L.y0, L.w, L.h = menu_dropdown_rect(t, app, width, height)
	// Items begin one pixel down, inside the border, and the bottom bound is
	// measured from THAT origin: measuring from y0 once dropped the last row on
	// screen while it stayed clickable (Edit > Font, an invisible live strip).
	L.items_y0 = L.y0 + sx(1)
	L.top = app.menu.top
	L.count = rows_fitting(items, L.top, L.h)
	L.rows = make([]Menu_Row_Rect, L.count, context.temp_allocator)
	y := L.items_y0
	for k in 0 ..< L.count {
		i := L.top + k
		ih := item_h(items[i])
		L.rows[k] = {i = i, y = y, h = ih}
		y += ih
	}
	L.vbar, L.lane = menu_vbar(app, items, L.x0, L.y0, L.w, L.h)
	L.gutter = menu_gutter(items)
	L.pad = sx(MENU_CONTENT_PAD_96)
	return
}

// The input phase's half of the dropdown: bring a MOVED keyboard highlight into
// view (edge-triggered, see menu_scroll_to_item) and record the drawn row count.
// main.odin calls it once per frame after the keys and before the draw, which is
// where CLAUDE.md puts scroll resolution -- not inside the draw.
menu_settle :: proc(t: ^plat.Text, app: ^App, width, height: f32) {
	if !menu_dropdown_active(app) {return}
	L := menu_layout(t, app, width, height)
	menu_scroll_to_item(app, menu_items(app), L.h)
	app.menu.rows = rows_fitting(menu_items(app), app.menu.top, L.h)
}

// Item height, separators included. A .None row carrying text is a label, not a
// rule, and gets a full row -- one expression, so the draw and the hit-test cannot
// disagree about how tall the search box is.
@(private = "file")
item_h :: proc(it: Menu_Item) -> f32 {
	if it.cmd != .None || it.text != "" {return MENU_ITEM_H}
	return MENU_ITEM_H * 0.4
}

// Rows that fit in `h` starting at item `from`, and whether everything from
// `from` onward fits. One walk, used by both the draw and the hit-test.
// How many items the draw will emit. Exposed so a test can compare what is
// drawn against what is hit-testable — the pair disagreeing is the bug class
// this codebase keeps producing.
menu_visible_rows :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> int {
	return menu_layout(t, app, width, height).count
}

// The largest `top` the list can settle on -- the first row after which
// everything remaining fits.
//
// ONE definition, because three things need it and they must agree exactly:
// menu_wheel clamps to it, menu_vbar positions the thumb against it, and
// menu_scroll_to maps a drag's fraction onto it. `len(items) - rows` is the
// obvious approximation and it is WRONG here, because rows are not all the same
// height -- a separator is 0.4 of one -- so the count that fits depends on where
// you start. The thumb reaching the bottom exactly when the last row is on screen
// is a property of the two ends using this same number, not of the arithmetic
// happening to line up.
@(private = "file")
menu_scroll_last :: proc(items: []Menu_Item, h: f32) -> int {
	last := 0
	for last < len(items) {
		if rows_fitting(items, last, h) >= len(items) - last {break}
		last += 1
	}
	return last
}

// The dropdown's scrollbar as a Vbar, plus the width of the lane that grabs it.
// Zero value (`shown == false`, `lane == 0`) when there is nothing to scroll.
//
// ONE PRODUCER for a bar with four consumers: the draw that paints it,
// menu_item_at which must not resolve a click on it to the row behind,
// menu_scroll_press which starts a drag on it, and menu_scroll_to which
// continues one. That is CLAUDE.md's one-layout-per-widget rule, and this strip
// is the reason the rule is written the way it is -- it shipped as pixels the
// draw invented and the hit-test knew nothing about, and the result was a click
// on the thumb ticking a checkbox.
//
// A Vbar rather than four loose floats SO THAT vbar_grab_at and vbar_frac_at can
// be reused verbatim. Their exact-inverse property -- press the thumb, hold
// perfectly still, and nothing moves -- was paid for once on the document's bar
// after an earlier version disagreed with its own inverse by
// track_h / (track_h - thumb_h). Re-deriving it here in row units would be
// re-buying it. main.odin's comment on vbar_frac_at asks for exactly this: the
// bars map onto different models, and the only thing keeping them honest is that
// the pointer-to-fraction half is identical.
//
// PURE, taking the rect rather than computing it: menu_dropdown_rect walks every
// item through dropdown_w to size itself, and the hit-test has already paid for
// that by the time it needs the lane. See menu_vbar_at for the callers that
// genuinely have nothing yet.
@(private = "file")
menu_vbar :: proc(app: ^App, items: []Menu_Item, x0, oy, w, h: f32) -> (b: Vbar, lane: f32) {
	total := len(items)
	rows := rows_fitting(items, app.menu.top, h)
	if rows <= 0 || total <= rows {return}
	lane = max(sx(MENU_SCROLLBAR_LANE_96), 3)
	b.shown = true
	b.x = x0 + w - lane
	// The track starts where the ITEMS start, not at the rect's own y. The panel
	// fill and every row are inset one pixel inside the border; the bar used to be
	// drawn at the raw y and so sat a pixel above the row it pointed at.
	b.track_y, b.track_h = oy + sx(1), h
	b.thumb_h = max(h * f32(rows) / f32(total), MENU_ITEM_H * 0.5)
	span := max(1, menu_scroll_last(items, h))
	b.thumb_y = b.track_y + (b.track_h - b.thumb_h) * f32(clamp(app.menu.top, 0, span)) / f32(span)
	return
}

// menu_vbar for the mouse handlers, which start with a pointer and nothing else.
//
// Not file-private, for the same reason menu_visible_rows and dropdown_w are not:
// the seam this widget keeps failing at is "what is drawn versus what responds",
// and a test cannot compare the two without being able to ask where the thumb is.
// tablesorttest presses exactly on it.
menu_vbar_at :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> (b: Vbar, lane: f32) {
	L := menu_layout(t, app, width, height)
	return L.vbar, L.lane
}

@(private = "file")
rows_fitting :: proc(items: []Menu_Item, from: int, h: f32) -> (count: int) {
	used := f32(0)
	for i := from; i < len(items); i += 1 {
		ih := item_h(items[i])
		if used + ih > h {return}
		used += ih
		count += 1
	}
	return
}

// The scroll resolution, as a pure function: which `top` does a dropdown of
// height `h` settle on when `item` must be visible? Takes `top` by value and
// returns the resolved offset instead of mutating, so the answer can be asked
// without performing a draw — which is what `menuseam` needs to compare the row
// set the draw would emit against the row set the hit-test would accept.
menu_resolve_top :: proc(top, item: int, items: []Menu_Item, h: f32) -> int {
	if item < 0 {return top}
	t := top
	if item < t {t = item}
	// Grow `top` until the highlighted item is within the visible run.
	for {
		n := rows_fitting(items, t, h)
		if n == 0 {break}
		if item < t + n {break}
		t += 1
	}
	return clamp(t, 0, max(0, len(items) - 1))
}

// The wheel over an open dropdown. Returns true when it consumed the notch, so
// the document behind it does not scroll too.
//
// The dropdown had scroll STATE (menu.top) and a scroll RESOLVER
// (menu_resolve_top) since the day a menu first outgrew a short window, and no way
// at all to drive either with the mouse -- the keyboard highlight was the only
// thing that ever moved it. That was survivable while every menu was a dozen
// hand-written rows and stopped being survivable the moment the column filter
// generated two hundred.
menu_wheel :: proc(app: ^App, t: ^plat.Text, delta: int, w, h: f32) -> bool {
	if !menu_dropdown_active(app) || delta == 0 {return false}
	items := menu_items(app)
	L := menu_layout(t, app, w, h)
	dh := L.h
	vis := L.count
	if vis >= len(items) && app.menu.top == 0 {return true} // nothing to scroll, still ours
	// Clamped so the last row can reach the bottom and no further: scrolling into
	// empty space below a list is the thing that makes a list feel broken.
	last := menu_scroll_last(items, dh)
	// PLUS delta, not minus. plat.Window.scroll_delta is documented "+down / -up"
	// and every other consumer in the tree ADDS it -- doc.filter_top, doc.h_scroll,
	// doc.table_hscroll_px and doc_scroll's row step. This was the one subtractor,
	// so the dropdown was the one list in the app that scrolled backwards under the
	// wheel (Wyatt, live use, v0.50.0: "scrollbar direction in the filter menu is
	// wrong"). The thumb was never wrong -- it tracks `top` faithfully, and `top`
	// was what ran the wrong way.
	app.menu.top = clamp(app.menu.top + delta, 0, last)
	return true
}

// The dropdown scrollbar's mouse, and the only entry point main.odin needs.
// Returns true when it took the event, so the caller does not go on to the row
// hit-test with a pointer that is on the bar.
//
// WHY THIS RUNS BEFORE menu_hit_test: a press in the lane must start a drag
// rather than be swallowed as "dead space inside the dropdown", which is what
// menu_hit_test would now correctly do with it.
//
// IT CLEARS mouse_pressed AND NEVER mouse_down. That distinction is the whole of
// why the grid's horizontal bar once moved on the press and then froze -- see
// Drag_Latches in main.odin. `mouse_down` is persistent platform state, set on
// WM_LBUTTONDOWN and cleared on WM_LBUTTONUP; zeroing it mid-gesture kills the
// drag twice over, because this latch sees `!mouse_down` on the next frame and
// clears itself, and WM_MOUSEMOVE only updates the pointer while the button is
// held, so the coordinate stops moving too.
menu_scroll_mouse :: proc(app: ^App, t: ^plat.Text, win: ^plat.Window, w, h: f32) -> bool {
	m := &app.menu
	if m.scroll_drag {
		if !win.mouse_down {m.scroll_drag = false;return false}
		b, _ := menu_vbar_at(t, app, w, h)
		// The list can stop being scrollable underneath a live drag -- typing in the
		// filter's search box narrows it to three rows while the button is held.
		if !b.shown {m.scroll_drag = false;return false}
		menu_scroll_to(app, b, f32(win.mouse_y))
		win.mouse_pressed = false
		return true
	}
	if !menu_dropdown_active(app) || !win.mouse_pressed {return false}
	b, lane := menu_vbar_at(t, app, w, h)
	if !b.shown {return false}
	mx, my := f32(win.mouse_x), f32(win.mouse_y)
	if mx < b.x || mx >= b.x + lane {return false}
	if my < b.track_y || my >= b.track_y + b.track_h {return false}
	m.scroll_drag = true
	// A press OFF the thumb grabs at zero, which vbar_frac_at reads as "put the
	// thumb's top here" -- the list jumps to that position and the drag carries on
	// from it, rather than paging. That is what the document's scrollbar does
	// through this same pair of procedures, and Wyatt asked for this one to "act
	// like the regular vertical scrollbar".
	m.scroll_grab = vbar_grab_at(b, my)
	menu_scroll_to(app, b, my)
	win.mouse_pressed = false
	return true
}

// A pointer position on the track -> menu.top. The one place the bar's
// continuous model meets the list's discrete one.
@(private = "file")
menu_scroll_to :: proc(app: ^App, b: Vbar, my: f32) {
	items := menu_items(app)
	last := menu_scroll_last(items, b.track_h)
	f := vbar_frac_at(b, my, app.menu.scroll_grab)
	// Rounded, not truncated: with truncation the last row is only reachable when
	// the fraction hits exactly 1.0, so the final row of a long list needs the
	// pointer on one specific pixel.
	app.menu.top = clamp(int(f * f32(last) + 0.5), 0, last)
}

// Scroll the dropdown the minimum needed to bring `app.menu.item` into view.
// Called from the draw, so the hit-test one frame later agrees with what is on
// screen.
// EDGE-TRIGGERED on the highlight moving, not level-triggered on being drawn.
//
// "Keep the highlighted row visible" is a rule about a TRANSITION -- the arrow
// keys moved the selection, so bring it into view. Applied unconditionally every
// frame it becomes a rule about steady state -- the selection must be visible at
// all times -- and those are not the same rule. The second one silently owns
// `top`, so any scroll the highlight did not cause is reverted before the next
// frame reaches the screen.
//
// That is exactly what shipped in v0.52.0: the scrollbar drag set `top` and the
// draw put it back, every frame, and the bar visibly did nothing. The wheel
// escaped only by luck -- wheeling holds the pointer over a row, and
// menu_hover_item retargets `item` to it each frame, so the pull happened to be a
// no-op. Dragging holds the pointer on the scrollbar's lane, which menu_item_at
// refuses by design, so `item` stayed on (Select All) and the pull was not.
//
// It no longer runs inside the draw (CLAUDE.md: "scroll resolution must not
// happen inside the draw"): menu_settle calls it in the input phase, after the
// keys and before the paint -- the move HANDOFF §6bt's Owed asked for.
//
// Not file-private: tablesorttest drives it directly, because the bug it pins is
// precisely that the DRAW disagreed with the input phase about who owns `top`,
// and a test that can only reach the pure resolver cannot see that disagreement
// -- menu_resolve_top still says "pull it back", correctly. The gate is here.
menu_scroll_to_item :: proc(app: ^App, items: []Menu_Item, h: f32) {
	m := &app.menu
	if m.item == m.item_scrolled {return}
	m.item_scrolled = m.item
	m.top = menu_resolve_top(m.top, m.item, items, h)
}

// Row index at client (x, y) within the open dropdown, or -1.
//
// Takes x: without it every point at the right height was a live menu row, so
// clicking into the document to dismiss a menu instead ran whatever command sat
// at that height — Save, Reload or Exit among them.
menu_item_at :: proc(t: ^plat.Text, app: ^App, mx, my, width, height: f32) -> int {
	if !menu_dropdown_active(app) {return -1}
	L := menu_layout(t, app, width, height)
	items := menu_items(app)
	// The SCROLLBAR is not a row. It is drawn inside `w` rather than beside it, so
	// its lane used to hit-test to whatever row sat at that height -- see
	// menu_vbar. Excluded here, in the hit-test, rather than by narrowing `w`: the
	// rect is what the draw fills and the border surrounds, and shrinking it would
	// move the bar rather than make it inert. The LANE is excluded, not the drawn
	// track, so the pixels that refuse a row and the pixels that start a drag are
	// the same pixels.
	if mx < L.x0 || mx >= L.x0 + L.w - L.lane {return -1}
	if my < L.items_y0 || my >= L.items_y0 + L.h {return -1} // below a clipped dropdown is not a row
	// The draw's own rows, so a row is clickable exactly when -- and exactly
	// where -- it is visible.
	for r in L.rows {
		if my >= r.y && my < r.y + r.h {
			return r.i if items[r.i].cmd != .None else -1
		}
	}
	return -1
}

// Is (mx, my) anywhere inside the open dropdown's box?
//
// THE QUESTION menu_item_at CANNOT ANSWER, and the gap between the two is what
// shipped as *"in the filter menu if you click in between options it closes the
// modal"* (Wyatt, live use, v0.50.0). menu_item_at returns -1 for two unrelated
// situations -- the point is outside the menu, and the point is on a row that
// cannot be picked (a separator, the search-box label, the scrollbar strip once
// scrollbar_w excludes it) -- and menu_hit_test had only that one sentinel to
// read, so it took a click on the separator for a click on the document and
// dismissed the menu. Textbook
// development-loop.md §4 Shape B: a correct, tested procedure whose result is
// read in the wrong space by its consumer.
//
// A second CONSUMER of menu_dropdown_rect rather than a second copy of the rect,
// which is CLAUDE.md's "one layout per widget" applied to the case it is most
// often skipped for: the new question is about the same geometry, so it has to
// come from the same producer or the two will disagree at exactly the boundary
// pixel where it matters. `y0` is derived here the way menu_item_at derives it --
// from the rect's own y plus the border inset, never from menu_origin, which
// differs by the whole height of the menu under a flip-up.
menu_dropdown_hit :: proc(t: ^plat.Text, app: ^App, mx, my, width, height: f32) -> bool {
	if !menu_dropdown_active(app) {return false}
	L := menu_layout(t, app, width, height)
	return mx >= L.x0 && mx < L.x0 + L.w && my >= L.items_y0 && my < L.items_y0 + L.h
}

// Not file-private: menutest asserts that every dropdown is wide enough for its
// own widest row, which is the seam this sizing exists to hold.
// Width of ONE dropdown's rows. UI spec 6: "widest label + check gutter + gap +
// widest accelerator + padding. Measure once on open; never a fixed width."
//
// Per dropdown, not across all of them. It used to take the widest row anywhere,
// so every dropdown was as wide as the longest item in the whole menu bar --
// File inherited its width from View's longest row and looked padded for no
// reason. Takes the item slice rather than a menu index so a context menu's
// ctx_items sizes the same way a bar menu's items do, through the one budget
// rule below rather than a second one keyed off ctx.
//
// The trailing budget is the larger of the accelerator and the disabled reason,
// because either can occupy that column.
// The check gutter this item set needs, in pixels: UI spec 6 reserves it "on every
// row of a menu that contains any checkable item, and none on menus that do not".
//
// ONE producer, read by dropdown_w and by menu_draw_dropdown. The draw used to
// hardcode a 28px label origin for every menu, so File and Help -- which have no
// checkable row between them -- paid an indent the spec says they should not, and
// the width budget knew nothing about it either way.
menu_gutter :: proc(items: []Menu_Item) -> f32 {
	for it in items {
		if it.checked != nil {return sx(MENU_CHECK_GUTTER_96)}
	}
	return 0
}

// Text width in pixels: the MEASURED width of the string in the chrome face
// (chrome_text_w), never a count times an advance. It was text_cells x a cell
// width until Hearth batch 2 -- right for a monospace chrome, and before that a
// byte count, which budgeted a wide CJK filter value half the width it drew.
@(private = "file")
menu_text_w :: proc(t: ^plat.Text, s: string, px: f32) -> f32 {
	return chrome_text_w(t, s, px)
}

// The bar's shared baseline: spec §2.5's centring in the bar row.
menu_bar_baseline :: proc(t: ^plat.Text) -> f32 {
	return chrome_baseline(t, TAB_STRIP_H, MENU_BAR_H, UI_PX)
}

// A dropdown row's baseline, the same centring in a MENU_ITEM_H row at `y`.
menu_row_baseline :: proc(t: ^plat.Text, y: f32) -> f32 {
	return chrome_baseline(t, y, MENU_ITEM_H, UI_PX)
}

dropdown_w :: proc(app: ^App, t: ^plat.Text, items: []Menu_Item) -> f32 {
	gutter := menu_gutter(items)
	pad := sx(MENU_CONTENT_PAD_96)
	gap := sx(MENU_ACCEL_GAP_96)
	widest := f32(0)
	for it in items {
		// A label row has no command and no accelerator, and still has to fit: the
		// search box showing "abcdefgh" in a dropdown sized for "(Select All)" would
		// print past its own border.
		if it.cmd == .None && it.text != "" {
			widest = max(widest, menu_text_w(t, it.text, UI_PX))
			continue
		}
		if it.cmd == .None {continue}
		// Either the accelerator or the disabled reason can occupy that column.
		// Key hints are caption text (spec §2.5: "caption 12 ... key hints").
		trailing := max(menu_text_w(t, command_chord(it.cmd), UI_SMALL_PX), menu_text_w(t, command_disabled_hint(it.cmd), UI_SMALL_PX))
		title := menu_item_label(app, it)
		if title == "" {title = command_table[it.cmd].title}
		row := menu_text_w(t, title, UI_PX)
		if trailing > 0 {row += gap + trailing}
		widest = max(widest, row)
	}
	// UI spec 6, stated as the spec states it: content edges + the check gutter +
	// the widest row (which already carries its own label-to-accelerator gap).
	return 2 * pad + gutter + widest
}
