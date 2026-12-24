// Layer: program — an editable document: a piece-table buffer over the file's
// (immutable) original bytes, a caret, undo/redo via piece snapshots, and a
// background line index over the original for the scrollbar. The viewport reads
// through the piece table on demand, so it stays instant regardless of size.
// Every screen pass shares one capped line iterator (visible_begin/next) and the
// layout helpers below, so geometry stays consistent and bounded.
package main

import "base:intrinsics"
import "base:runtime"
import fmt "src:say"
import "core:math"
import "core:slice"
import "core:strings"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

// Max bytes scanned per visible line for its end (bounds per-frame work).
RENDER_LINE_CAP :: 8192
// Max columns any screen pass computes geometry for; caret/selection/text are
// all clipped to this so a long line can't produce off-screen quads or place the
// caret past the rendered glyphs. Real horizontal scroll is a later feature.
VISIBLE_COLS :: 2048

// --- shared screen layout (one home for the margins/spacing every pass used to
// hardcode as 12 / 10 / 1.5) ---

// Chrome text comes in exactly two sizes. Every distinct px is an independent
// set of rasterized glyphs in the atlas, and glyph area grows with the square of
// the DPI scale — six chrome sizes (15/17/14/13/12 plus the body's 16) meant six
// copies of ASCII, which at 300% is most of a 1024^2 atlas before a single CJK
// character. Two is also simply less to keep consistent.
BASE_PX_96 :: f32(16) // default document text size at 96 DPI
BASE_PX := BASE_PX_96 // current, from settings (see settings.odin)
// The chrome's body and caption sizes: Segoe UI at 13 and 12 since
// Hearth batch 2, where they were Consolas at 15 and 13. The other chrome roles
// (query 15, row 14, title 16, heading 18) are in chrome_text.odin.
UI_PX_96 :: f32(13) // chrome body: menu titles, tabs, menu rows, buttons, palette rows, the find field
UI_SMALL_PX_96 :: f32(12) // caption: footer, key hints, descriptions, counts, chips
TEXT_MARGIN_X_96 :: f32(24) // side padding (the UI design 2.3; was 12)
// 20 since Hearth batch 9c (the UI design, the design: "D draws 20, the text no longer
// meets a menu bar"); it was 16. The editor's rows and the table grid start
// here. THE PREVIEW DOES NOT: its page is frozen against Obsidian, so
// md_pane_box takes the difference back out (MD_PANE_TOP_96) and no preview
// pixel moves.
TEXT_MARGIN_Y_96 :: f32(20) // top padding -- "never 0, the first line needs air"
MD_PANE_TOP_96 :: f32(16) // the preview pane's own top padding: what TEXT_MARGIN_Y was when it was measured
TAB_STRIP_H_96 :: f32(40) // the tab rail (the UI design 2.1; was 36)

LINE_SPACING :: f32(1.5) // line height = font px * this (a ratio; DPI-independent)

// --- the same values at the current DPI ---
//
// These are variables, not constants, because every one of them is a pixel
// measurement and the window's DPI is only known at runtime — and can change
// while running, when the window is dragged to another monitor. They are written
// in exactly one place (metrics_recompute, main.odin) before any frame is drawn,
// and read everywhere else. Newtpad is a single-window app, so there is exactly
// one DPI in play at a time and no need to thread a context object through every
// draw call.
// One width for the scrollbar. It used to be three disagreeing numbers — the
// hit-test gutter, the drawn track, and the width reserved when wrapping — which
// merely looked sloppy at 96 DPI but would have rendered wrapped text underneath
// the bar once they scaled independently.
SCROLLBAR_W_96 :: f32(14) // the reserved LANE: track width + inset from the edge
// The drawn bar inside that lane. The UI design 2.3 asks for 8 wide, 6 inset from the
// right edge; 8 + 6 is the 14 above, so the bar is drawn at
// `right - SCROLLBAR_W` with this width and the inset falls out.
//
// Two names because SCROLLBAR_W had two jobs: every "right edge of the content"
// computation subtracts it (doc_view_cols, the markdown panes, four table
// widths), AND the track quad used it as its width. Those were the same number
// only because the bar used to fill its lane. Same shape as the Border_Subtle
// role split recorded in theme.odin -- one value serving a boundary and a fill.
SCROLLBAR_TRACK_W_96 :: f32(8)

// The status line along the bottom (the UI design 2.1; was an inline sx(20)).
//
// The find bar's own heights are deliberately NOT changed here even though UI
// spec 12 gives them (38, and 76 in replace mode): 12 MOVES that bar to the top
// of the editor, which is batch 15, and retuning a bar's height in the batch
// before the one that relocates it is churn. doc_bottom_bar_h still owns both
// numbers.
//
// 28 since Hearth batch 5: the footer row, footer.odin.
STATUS_BAR_H_96 :: f32(28)

// Corner radii -- the whole list from the UI design 2.4, nothing above 8. Consumed by
// the rounded-rect pipeline; no caller passes a radius until the tab rail and
// menus are rebuilt in batch 13, so these are declared here (beside every other
// metric) rather than invented per widget then.
RADIUS_MENU_BAR_ITEM_96 :: f32(4)
RADIUS_ROW_96 :: f32(5) // menu rows, palette rows, close button, tooltips
RADIUS_TAB_96 :: f32(6) // tabs, find bar, commands control
RADIUS_PANEL_96 :: f32(7) // menu and palette panels
RADIUS_CARD_96 :: f32(8) // settings cards, the window itself

UI_PX := UI_PX_96
UI_SMALL_PX := UI_SMALL_PX_96
TEXT_MARGIN_X := TEXT_MARGIN_X_96
TEXT_MARGIN_Y := TEXT_MARGIN_Y_96
TAB_STRIP_H := TAB_STRIP_H_96
SCROLLBAR_W := SCROLLBAR_W_96
SCROLLBAR_TRACK_W := SCROLLBAR_TRACK_W_96
STATUS_BAR_H := STATUS_BAR_H_96
RADIUS_MENU_BAR_ITEM := RADIUS_MENU_BAR_ITEM_96
RADIUS_ROW := RADIUS_ROW_96
RADIUS_TAB := RADIUS_TAB_96
RADIUS_PANEL := RADIUS_PANEL_96
RADIUS_CARD := RADIUS_CARD_96

// Do the menus occupy a row of their OWN right now? Hearth batch 3: by default
// File / Edit / View share the title-bar row with the tabs, and the setting
// `Menu bar: Own row` gives them a 30 px row below it. The v1
// "Show menu bar: off" mode -- the bar hidden, Alt revealing it -- is gone, and with it the reveal.
//
// A FLAG, and chrome_apply below is the only thing that turns it into a
// coordinate. `CHROME_TOP = TAB_STRIP_H + MENU_BAR_H` used to be written out at
// seven sites — metrics_recompute plus six test modes — which is exactly the
// shape every seam bug in the project notes has: a formula with more than one author.
// Adding a term to it in one place and not the other six would have left the
// headless modes laying the window out as though the bar were always there.
MENU_ROW_SHOWN := false

// Bottom edge of the chrome: below the title-bar row AND the own menu row when
// there is one. Anything positioned against the top of the content area (the
// scrollbar, its drag mapping) must use this, not TAB_STRIP_H — using the strip
// alone let the scrollbar gutter extend up into the menu row and swallow clicks
// meant for it.
CHROME_TOP := TAB_STRIP_H_96

// THE ONE PRODUCER of both. Call it after anything that changes the DPI metrics
// or the menu row; everything below the chrome reads the globals.
chrome_apply :: proc() {
	CHROME_TOP = TAB_STRIP_H + (MENU_BAR_H if MENU_ROW_SHOWN else 0)
	CONTENT_TOP = CHROME_TOP + TEXT_MARGIN_Y
}

// Content-area top edge. Derived, so it is recomputed with the rest; the
// initializer here must stay in step with metrics_recompute, since the headless
// test modes never call that.
CONTENT_TOP := TAB_STRIP_H_96 + TEXT_MARGIN_Y_96

// window DPI / 96, written by metrics_recompute. Lets the small one-off offsets
// inside a widget scale without every draw proc taking a context parameter.
UI_SCALE: f32 = 1

// Extra top inset, below the menu, for the FILTER banner (Ctrl+L). It names the
// active filter and how to leave it. Only nonzero while filtering; set once per
// frame by doc_update_top_inset and added by the row math below, so the drawn
// rows, the hit-test and the row count all shift together. Without the shift the
// banner (taller than the 10px menu/content gap) was drawn half under the menu
// bar, cut off and unreadable.
FILTER_BANNER_H: f32 = 0

// Everything between the chrome and the first document row: the filter banner
// plus the find bar. ONE value, because it is the row grid's origin and every
// pass that positions against a row -- the draw, the caret, the selection, the
// find highlights, the hit-test and the frame loop's row count -- has to agree
// on it exactly. Two separate addends is how a hit-test ends up one bar out of
// step with the draw.
TOP_INSET: f32 = 0
// The banner shows exactly when the filter view is engaged (see render_frame).
doc_update_top_inset :: proc(doc: ^Document) {
	_, FILTER_BANNER_H = filter_banner_band(doc)
	TOP_INSET = doc_top_inset(doc)
}

// THE ONE FORMULA for the row grid's origin below the chrome: the row of a waited file, the band, plus the
// find card's headroom while the view is at its top (find_headroom). Hearth
// batch 6 took the find bar's height (doc_top_bar_h) out of it: the card floats
// over the editor instead of pushing it down. frame_doc_resync keys its cache on
// this same number, so the two cannot disagree about what the inset is.
doc_top_inset :: proc(doc: ^Document) -> f32 {
	_, bh := filter_banner_band(doc)
	return wait_row_h(doc) + bh + find_headroom(doc)
}

// The filter bar, as (y, height): directly below the chrome, above the first row. ONE
// producer -- doc_update_top_inset reserves this height in TOP_INSET, find_card lays
// the bar out in it, and render_frame paints it. The height is a matter of the window's
// width and of Ctrl+H (ui.find_bar_height); no text or number changes it, so the lines
// never move while the search runs.
filter_banner_band :: proc(doc: ^Document) -> (y, h: f32) {
	if doc == nil || !doc.filter || !doc.find.active {return view_top(doc), 0}
	return view_top(doc), ui.find_bar_height(FILTER_BAR_TWO_ROWS, find_replace_row(doc), hide_row_shown(doc), find_bar_metrics())
}

// Scale a 96-DPI offset. Sign-preserving, and never rounds a non-zero value away
// to nothing (a 1px gap must stay visible).
sx :: #force_inline proc(v: f32) -> f32 {
	if v == 0 {return 0}
	r := f32(int(v * UI_SCALE + (0.5 if v > 0 else -0.5)))
	return r if r != 0 else (1 if v > 0 else -1)
}

// A one-device-pixel line at the current scale.
//
// FLOOR, never round -- and that is the whole point of it existing separately
// from sx(1). At 125% `sx(1)` rounds 1.25 up to 2, and at 150% to 2, so a
// hairline that should stay a hairline thickens; worse, at scales where the
// rounded width and the (unrounded) position disagree, the line lands straddling
// two device pixels and the rasterizer splits it into two half-alpha lines. That
// is the "the menu separator looks blurry at 125%" class of defect, and it is
// the one thing about hairlines the UI design calls a hard rule.
//
// Minimum 1: a hairline that scales away is a missing boundary, not a subtle
// one. Same reasoning as sx()'s own never-round-to-nothing clamp.
//
// Callers should also SNAP THE POSITION to a whole pixel. This returns a width;
// it cannot fix an x that arrives fractional.
hairline :: #force_inline proc() -> f32 {return max(1, f32(int(UI_SCALE)))}

// The flat lift's offset under a floating surface, the UI design 19.1: max(1, round(3 s)),
// which is what sx already rounds to.
lift_px :: #force_inline proc() -> f32 {return sx(3)}

// Snap a coordinate to a whole pixel.
//
// For anything TEXT is positioned from. Glyphs come out of an alpha atlas, and
// drawing one at a half-pixel x samples between texels: every stem picks up a
// ghost on one side and the run reads as smeared or doubled. It is not subtle
// and it is not obviously a coordinate problem when you see it.
//
// The palette shipped exactly this. Its origin is `(width - w) / 2`, so at the
// panel's maximum width an ODD window width put x0 on a half pixel and an even
// one did not -- which is why it looked intermittent and why dragging the window
// edge one pixel toggled it. The owner, live use: "if i move the left edge of the
// window 1 pixel it goes to look normal, when i expand 1 more pixel it goes
// wonky again."
//
// Rounds rather than floors: a panel one pixel narrower on odd widths is
// invisible, whereas floor would bias every centered thing left by half a pixel
// at every size.
snap :: #force_inline proc(v: f32) -> f32 {return f32(int(v + 0.5))}

// A chrome font size rounded to an even whole pixel.
//
// Even, not merely whole: line_height multiplies by LINE_SPACING and truncates,
// and vertical centering inside a row divides by two. An odd px therefore puts
// the centered baseline of a menu row or a tab label on a half pixel, which is
// the difference between crisp chrome text and slightly soft chrome text at
// 125% and 175%. The document's own px is deliberately NOT
// forced even -- it is the user's chosen size and line_height already rounds it
// for the row grid.
ui_px_even :: #force_inline proc(v: f32) -> f32 {
	n := int(v + 0.5)
	if n % 2 != 0 {n -= 1}
	return f32(max(n, 2))
}

// Rounded to a whole pixel for the same reason cell width is (see
// plat.text_char_width): row r's top is r*line_height, and every pass that
// positions against rows — draw, caret, selection, find rects, hit-testing, and
// the `rows` count in the frame loop — must agree exactly. At an odd px (105%
// scale gives px=17) an unrounded px*1.5 is fractional, drifting half a pixel
// per row: a full row off by row 40.
line_height :: #force_inline proc(px: f32) -> f32 {return f32(int(px * LINE_SPACING + 0.5))}
// Text baseline y for visible row r (what text_draw wants).
row_baseline_y :: #force_inline proc(px: f32, r: int) -> f32 {return px + CONTENT_TOP + TOP_INSET + f32(r) * line_height(px)}
// Top y of a line-height-tall highlight box for row r.
row_rect_y :: #force_inline proc(px: f32, r: int) -> f32 {return CONTENT_TOP + TOP_INSET + f32(r) * line_height(px)}

// Horizontal scroll offset, in cells (non-wrap only). col_x subtracts it and
// col_at_x/cell_at_x add it, so the caret, selection, find highlights, links,
// the drawn text and every hit-test shift together through the one column-
// geometry primitive — the same single-source discipline the gutter uses. Zero
// while wrapping or filtering (no horizontal scroll there). Mirrored from
// doc.h_scroll once per frame by doc_update_hscroll.
H_SCROLL: int = 0

// Mirror the active doc's horizontal scroll into H_SCROLL for this frame, off
// unless the document is in the plain view -- non-wrap, non-filter, and not one
// of the two rendered views. Set alongside the gutter/top-inset so the whole
// frame agrees.
//
// Zero in the views that REPLACE the text pass (doc_read_only_view: the grid and
// full Markdown Preview), not just in the wrapped/filtered ones. Neither of those
// two reads H_SCROLL -- table_draw pans doc.table_hscroll_px instead and Preview lays out
// to the pane -- but doc.h_scroll survives a view toggle, so a document panned in
// text view and then switched to the grid left H_SCROLL non-zero with nothing
// honoring it. The visible consequence was render_frame's left-margin cover strip
// (drawn whenever H_SCROLL > 0, to hide glyphs panned off the left edge) painting
// Bg_Base over the first TEXT_MARGIN_X of a view that had not panned anything.
// That was latent while the grid's first column started at TEXT_MARGIN_X and went
// live the moment the design's zebra bands and header reached x = 0.
doc_update_hscroll :: proc(doc: ^Document) {
	// The filter view pans too: its rows are row-local, so
	// col_x's pan applies to them exactly as to the editor's.
	H_SCROLL = doc.h_scroll if (doc != nil && !doc_wraps(doc) && !doc_read_only_view(doc)) else 0
}

// The editing gutter's number box, the UI design: "44px right-aligned + 12px gap".
// The 44 is a MINIMUM rather than the width, because the design opens 10 GB logs and a
// 100-million-line file needs nine digits where 44px at 96 DPI holds about four.
// Truncating the number, or letting it run under the text, are both worse than a
// wider gutter on the one file that needs it.
GUTTER_MIN_W :: 44
GUTTER_GAP :: 12

// Digits needed to write `n` (at least 1, so an empty document still reserves a
// column rather than collapsing the gutter to the gap alone).
@(private = "file")
gutter_digits :: proc(n: int) -> int {
	d := 1
	for v := n; v >= 10; v /= 10 {d += 1}
	return d
}

// Recompute the gutter for the active document. Two rules, deliberately:
//
//   - The FILTER view has always had one, and keeps its own character-based
//     width. Its whole purpose is showing lines out of context, which is
//     meaningless without saying which lines they are, so it is not optional and
//     not governed by the setting.
//   - Normal editing gets the design's gutter when `settings.gutter` is on. It is sized
//     from doc_line_count, NOT from the largest number currently on screen: a
//     width that tracked the viewport would change as you scrolled, and since
//     col_x starts at GUTTER.clip_x, the whole text column would shift under the caret
//     while the wheel turned.
//
// It widens once while a huge file finishes indexing (doc_line_count grows until
// idx.done), then settles. That is one reflow on open rather than one per scroll.
//
// Call before doc_view_cols -- wrap breaks at a width this narrows.
doc_update_gutter :: proc(doc: ^Document, char_w: f32, gutter_on := false) {
	GUTTER = gutter_layout(doc, char_w, gutter_on)
}

// The line-number gutter's geometry for one frame, from ONE producer. Every consumer reads this and none
// re-derives it:
//
//   - the number pass (doc_draw_gutter) right-aligns against x + box_w;
//   - col_x / col_at_x / cell_at_x and doc_view_cols read `clip_x` itself -- not
//     the margin plus a width, which would be a second derivation of it -- so the
//     drawn text, the clicked text and the wrap width all start at the same edge;
//   - render_frame's horizontal-scroll cover strip spans [0, clip_x), so a glyph,
//     a selection or a find quad panned left of the text column is hidden under
//     the margin AND the gutter rather than drawn over the numbers.
//
// The last one is the bug this struct exists for: the
// strip was TEXT_MARGIN_X wide, a width that predates the editing gutter and never
// grew `+ GUTTER_W`, so panned text overlaid the numbers. A strip that reads
// clip_x cannot fall behind the gutter again.
Gutter_Layout :: struct {
	on:     bool, // a gutter is reserved this frame
	x:      f32, // left edge of the number box (the left margin's right edge)
	box_w:  f32, // the number box; digits right-align against x + box_w
	w:      f32, // box + gap: what the text column is pushed right by
	clip_x: f32, // where the text column starts at H_SCROLL 0: x + w
	filter: bool, // the filter view's gutter (real line numbers of filtered rows)
}
// Set once per frame by doc_update_gutter. Starts as "no gutter at the 96-DPI
// margin" rather than zero, so a column computed before the first frame -- or by
// a headless mode that never runs one -- is not shifted left onto the margin.
GUTTER := Gutter_Layout{x = TEXT_MARGIN_X_96, clip_x = TEXT_MARGIN_X_96}

gutter_layout :: proc(doc: ^Document, char_w: f32, gutter_on := false) -> (g: Gutter_Layout) {
	g.x = TEXT_MARGIN_X
	g.clip_x = TEXT_MARGIN_X
	if doc == nil {return}
	if doc_filtering(doc) {
		// The LAST ROW's number, not the last match's: under context lines the
		// last match's after-lines can add a digit.
		last, lok := filter_row_at(doc, filter_row_count(doc) - 1)
		if !lok {return}
		biggest := last.line_no
		// The filter view's own character-based width, unchanged: one cell of
		// leading room and one of gap around the digits.
		g.box_w = f32(gutter_digits(biggest) + 1) * char_w
		g.w = g.box_w + char_w
		g.on, g.filter = true, true
		g.clip_x = g.x + g.w
		return
	}
	// The two rendered views replace the text pass entirely and lay out to their
	// own measure (the grid pans table_hscroll_px; Preview fits the pane), so a
	// gutter there would reserve width nothing draws into -- the same shape as the
	// H_SCROLL bug doc_update_hscroll's comment records.
	if !gutter_on || doc.kind != .Text || doc_read_only_view(doc) {return}
	g.box_w = gutter_box_w(doc, char_w)
	g.w = g.box_w + sx(GUTTER_GAP)
	g.on = true
	g.clip_x = g.x + g.w
	return
}

// Width of the number box alone, without the gap -- where the right-aligned
// digits end. The draw needs this and so does any hit-test that wants to know
// whether a click landed on the gutter rather than the text, so it is derived
// once here rather than recomputed from GUTTER.w minus a gap at each site.
gutter_box_w :: proc(doc: ^Document, char_w: f32) -> f32 {
	return max(sx(GUTTER_MIN_W), f32(gutter_digits(doc_line_count(doc))) * char_w)
}

// REMOVED (the owner, live use 2026-08-05): wrap follows the window width.
//
// This was the design's rule -- "in wrap mode cap the text column at 100 characters and
// left-align. On a maximized 1440p window an uncapped wrap gives 200-character
// lines" -- and the reasoning is sound in the abstract. What it looked like in
// practice was a bug: "word wrap doesn't wrap on every width, it wraps to an
// extent then stops, it should be reflective of the width". On a split-pane
// window of ~120 columns the text stopped at 100 and left a band of dead space
// that reads as broken layout, not as a typographic choice.
//
// The spec is a target state, not scripture, and the owner decides. Kept as a named
// constant with this note rather than deleted, so the next person to read the design and
// wonder why the code disagrees finds the answer here instead of reinstating it.
WRAP_COL_CAP :: 100 // not applied; see above

// Usable content width in cells -- what word wrap breaks at. One definition,
// like col_x/col_at_x above: the main loop subtracted GUTTER_W and the resize
// repaint in render_frame did not, so the two frames wrapped to different
// widths.
//
// The cap lives HERE rather than at the two assignment sites for exactly that
// reason -- a rule applied at one call site and not the other is the bug that
// comment records, and there are still two call sites.
//
// `wrapping` gates it because the cap is the design's *wrap* rule. In a non-wrapped
// document view_cols is the usable width, which the horizontal scroll and the
// h-scroll extent read; clamping that to 100 would tell them the window is
// narrower than it is.
// Call after doc_update_gutter -- it reads GUTTER.clip_x.
doc_view_cols :: #force_inline proc(width, char_w: f32, wrapping := false) -> int {
	n := max(1, int((width - GUTTER.clip_x - SCROLLBAR_W) / char_w))
	// No cap: `wrapping` no longer changes the answer. Kept as a parameter because
	// the non-wrapped path's callers (horizontal scroll, h-scroll extent) read this
	// too, and a signature change would touch every one of them to say nothing.
	return n
}

// Right edge of the editor's content area. The full window normally; the split
// point in Markdown Split, where the preview owns the right half. Everything that
// bounds the editor (wrap width, its scrollbar, its click region) uses this.
// split_frac comes from Settings (a global preference, not per-file) -- the
// caller passes its own copy rather than this reading an App/Settings pointer,
// since every call site already has one in scope.
doc_editor_right :: proc(doc: ^Document, winw, split_frac: f32) -> f32 {
	if doc != nil && doc.kind == .Text && doc.md_mode == .Split {
		return ui.split_x(winw, split_frac, sx(MD_PANE_MIN_96))
	}
	return winw
}

// The UI design **320px minimum pane**, applied to the split BOUNDARY in pixels.
//
// It has to be pixels and it has to be here. SPLIT_MIN/SPLIT_MAX are fractions
// (0.15/0.85) and a fraction cannot express "320px": on a 3440px monitor 0.15 is
// 516px and the minimum never bites, while on a 900px window it is 135px and the
// preview is a column two words wide. The fraction clamp stays where it is as a
// sanity bound on a value read off disk -- settings_load has no window to measure
// against -- and this is the rule that actually governs the geometry.
//
// ONE producer, called by doc_editor_right, which every pane boundary in the app
// already resolves through (md_pane_box, md_pane_owns, md_divider_rect, the
// scrollbar's hit x). So the minimum is enforced for the draw, the hit-test, the
// wrap width and the drag at once rather than at four call sites.
//
// A window too narrow for two minimum panes splits down the middle instead. That
// is the only answer that keeps both halves the same size as each other, and at
// that width neither is usable anyway -- refusing to split at all would be worse,
// because the user asked for a split and would get no visible response.
MD_PANE_MIN_96 :: f32(320)

// (The clamp itself is ui.split_x since Hearth batch 9c: split_layout, the
// divider's producer, calls the same procedure.)

// The draggable divider between the editor and the preview. Produced here and
// consumed by the draw, the hover cursor and the drag hit-test -- one layout per
// widget, so what is drawn is exactly what is grabbable. Zero-size when the
// document is not in Split, so callers need no second condition. Centered on
// doc_editor_right's x -- never computed independently, or the grab band could
// drift from the pane it is supposed to divide. Stops above the find/status bar
// (doc_bottom_bar_h) -- that strip owns its own presses (main.odin), and before
// this the divider's full-window-height hit band would steal one out from under
// it whenever the divider's x column happened to cross the bar.
//
// Hearth batch 9c: the producer is ui.split_layout (md_split, scrollbars.odin),
// which returns the panes, the line and this band together. This procedure is
// the band under its old name and type, for the readers that only want it. 8 px, was 6.
MD_DIVIDER_W :: 8 // logical px; the visible line is thinner than the grab band
md_divider_rect :: proc(doc: ^Document, winw, winh, split_frac: f32) -> plat.Quad {
	S := md_split(doc, winw, winh, split_frac)
	if !S.shown {return {}}
	return {pos = {S.hit.x, S.hit.y}, size = {S.hit.w, S.hit.h}}
}

// The editor scrollbar's clickable x-range at the current doc_editor_right.
// In Markdown Split it stops MD_DIVIDER_W/2 short of ed_right, ceding
// md_divider_rect's grab band (which straddles ed_right) instead of competing
// with it for the same pixels -- the full window edge otherwise. One proc so
// main.odin's hit-test and splittest's assertion on it agree on the same
// boundary rather than the test re-deriving a second copy.
editor_scrollbar_hit_x :: proc(doc: ^Document, ed_right: f32) -> (lo, hi: f32) {
	hi = ed_right
	if doc.md_mode == .Split {hi, _ = ui.split_band(ed_right, split_metrics())}
	return ed_right - SCROLLBAR_W, hi
}

// The drag fraction for a divider-drag mouse x at window width winw -- the
// same expression main.odin's WM_MOUSEMOVE handler evaluates while
// divider_drag is live, factored out so splittest calls the real computation
// instead of a second copy of it. A test that re-evaluates its own copy of an
// expression and asserts on the copy tests the language's clamp, not this
// code (see the report on this finding). max(1, winw) matches main.odin's own
// guard against a zero-width window.
split_frac_at :: proc(mx, winw: f32) -> f32 {
	// Clamped in PIXELS first, through the same producer the geometry uses, then
	// converted. Clamping only the fraction would let a drag store a value the
	// draw then ignores -- the divider stopping while the number behind it kept
	// moving, so releasing and re-grabbing would jump.
	return ui.split_frac_at(mx, winw, sx(MD_PANE_MIN_96), SPLIT_MIN, SPLIT_MAX)
}

// Table view fits delimited data; markdown views fit markdown: doc_is_tabular and
// doc_is_markdownish (filetype.odin) read the document's TYPE, never its path.
// Toggling a mode OFF is always allowed (see the command guards) so a file can
// never get stuck in a view -- these only gate turning a mode ON.

// May the active document enter (or leave) each view? Already being in the view
// keeps it toggleable so you can always get back out.
// Files Format JSON will act on. Extension-based, like doc_is_tabular above and
// for the same reason: it decides whether a MENU ROW is live, and a row whose
// availability depended on sniffing the buffer would flicker as the file was
// edited. `.jsonc` is deliberately absent -- it permits comments, which
// base.json_format refuses, so offering the row there would promise a reformat
// that then refuses with "unexpected character" pointing at a legal comment.
// Largest buffer Format JSON will act on.
//
// 256 MB, and this number is MEASURED rather than argued. It was 64 MB, picked by
// reasoning about allocation, and the owner said the reasoning was wrong for his
// files: *"how realistic is the 64MB limit... i feel like we often have double
// that size as average"*. `newtpad jsonperf <file>` exists to answer that, and on
// a realistic 128 MB minified export it reports:
//
//     input 128.0 MB -> output 264.5 MB (2.07x), format 2126 ms, peak 529 MB
//
// So a 128 MB file -- his stated average -- costs about two seconds and half a
// gigabyte. That is a real pause and an acceptable one for a deliberate action on
// a file that size; it is not a reason to refuse. 256 MB gives that average 2x
// headroom and puts the worst case at roughly four seconds and a gigabyte, which
// a 64-bit machine takes without drama.
//
// THE CEILING IS ABOUT THE PEAK, NOT THE FILE. Output is ~2x input on minified
// JSON (indentation is what this adds), and the piece tree makes its own copy of
// the output, so the live bytes are src + 2*out until the source is freed -- which
// is why command_dispatch frees it the instant the format returns rather than
// deferring. Re-measure with jsonperf before moving this number again.
//
// Refusing loudly rather than freezing is the house style.
FORMAT_MAX :: 256 * 1024 * 1024

// Is `n` bytes too much to format? Split out so the boundary is testable without
// allocating a quarter-gigabyte fixture on every sweep -- which is what the test
// that drove the command end to end had to do, and at 256 MB that is roughly
// three quarters of a gigabyte of transient allocation per run.
format_too_large :: proc(n: int) -> bool {return n > FORMAT_MAX}

// Which formatter Format Document will run.
Format_Kind :: enum {
	None,
	Json,
	Css,
	Xml,
	Html,
}

// format_kind_for, which picks the formatter, lives in filetype.odin: it reads
// the document's type, and falls back to the first non-space byte.

// Documents Format JSON will act on: ANY text document, whatever its extension.
//
// It was `.json` only, and that was wrong for the reason the request itself gives.
// The owner asked for this on 2026-07-30 illustrating it with **a `.log` file that is
// one enormous unreadable line** -- so the extension gate excluded the motivating
// example. An extension is a good gate for a VIEW, where entering the wrong one
// wastes a keystroke and nothing else; it is the wrong gate for a command whose
// failure is already informative. JSON turns up in `.log`, in `.txt`, in a scratch
// buffer pasted from a terminal, and in files with no extension at all.
//
// The cost of being permissive is one live menu row on a file that is not JSON --
// and pressing it says "not valid JSON" and puts the caret on the first byte that
// is not, which is an answer rather than a failure. The cost of the gate was that
// the feature did not work on the file it was built for.
//
// Pseudo-tabs (Settings, Font) are still excluded: they are not documents.
doc_can_json :: proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text
}

@(optimization_mode = "favor_size")
doc_can_table :: #force_no_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && (doc.table || doc_is_tabular(doc))
}
doc_can_markdown :: proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && (doc.md_mode != .Off || doc_is_markdownish(doc))
}

// Column geometry. `hs` is the row's effective horizontal offset in cells; the
// HS_GLOBAL sentinel means "use the frame-wide H_SCROLL". A force-wrapped row
// passes 0 (it fits the window, so the pan does not apply to it) while the
// non-wrapped rows around it still pan — the coexistence the mixed layout needs.
HS_GLOBAL :: min(int)
@(private = "file")
eff_hs :: #force_inline proc(hs: int) -> int {return H_SCROLL if hs == HS_GLOBAL else hs}
// The text column's left edge is GUTTER.clip_x -- gutter_layout's answer, read,
// never re-derived here as margin + width (a second derivation is how the cover
// strip fell behind the gutter).
col_x :: #force_inline proc(char_w: f32, col: int, hs := HS_GLOBAL) -> f32 {return GUTTER.clip_x + f32(col - eff_hs(hs)) * char_w}
// Inverse mappings for hit-testing a client-space pixel.
row_at_y :: #force_inline proc(px, my: f32) -> int {return int((my - CONTENT_TOP - TOP_INSET) / line_height(px))}
col_at_x :: #force_inline proc(char_w, mx: f32, hs := HS_GLOBAL) -> int {return eff_hs(hs) + max(0, int((mx - GUTTER.clip_x) / char_w + 0.5))}
// Which cell a point is INSIDE, as opposed to col_at_x, which rounds to the
// nearest caret boundary because that is what click-to-place-caret wants.
// Hit-testing a drawn span needs this one: with col_at_x the boundary sits half
// a cell to the left, so a link's first cell was clickable from outside it and
// its last cell was not clickable at all. Same function, wrong space — the
// an earlier change bug class, caught here by asserting the drawn span against the clickable
// span at both edges.
cell_at_x :: #force_inline proc(char_w, mx: f32, hs := HS_GLOBAL) -> int {return eff_hs(hs) + max(0, int((mx - GUTTER.clip_x) / char_w))}

// --- word wrap: break a logical line into visual rows at doc.view_cols cells ---

// A line longer than this force-wraps even with global word wrap off, so a
// minified JSON or a long log/CSV row is readable without horizontal scrolling
// (which only reaches VISIBLE_COLS anyway). The owner, 2026-07-20.
//
// NOTE for anyone editing line_wrap_decision below: it must answer the SAME
// question eff_wrap_at answers, because visible_next asks eff_wrap_at for the
// first visible row and line_wrap_decision for every logical line after it. It
// used to open with `if doc.wrap` rather than `if doc_wraps(doc)`, so Markdown
// Split's forced wrap was invisible to it -- see the comment on doc_wraps.
WRAP_LONG_CELLS :: 1024

// How far back a force-wrap line-start scan will go, and how far forward the
// wrap decision scans. A line longer than this stays a capped, horizontally-
// scrollable row rather than wrapping. It equals RENDER_LINE_CAP deliberately:
// every viewport/navigation step decides wrap by scanning at most this far, so
// the hot path costs no more than the capped no-wrap stepping the huge-file fix
// established — the perf guarantee holds — and a line past the cap is already
// drawn as capped segments, so leaving it unwrapped is consistent, not a loss.
// (Lines from 1024 up to this wrap; longer single lines still use h-scroll.)
WRAP_START_CAP :: RENDER_LINE_CAP

// Should the logical line starting at `ls` force-wrap? True when it exceeds
// WRAP_LONG_CELLS cells AND its newline (or EOF) is within WRAP_START_CAP bytes.
// One bounded scan: stops at the newline (short line, cheap), at the threshold +
// a found newline (wrap), or at the cap (too long to locate for wrapping → stays
// a capped, horizontally-scrollable row, so a multi-GB single line never wraps
// and never triggers an unbounded walk). Called once per visible logical line.
@(private = "file")
line_wrap_decision :: proc(doc: ^Document, t: ^plat.Text, ls: int) -> bool {
	// doc_wraps, not doc.wrap: Markdown Split force-wraps the editor half
	// whether or not Alt+Z is on, and this proc is one of the two answers
	// visible_next uses to lay out a row. Reading the raw field here gave the
	// draw and the hit-test a DIFFERENT row grid from the one doc_scroll /
	// eff_row_start / doc_ensure_cursor_visible walk (those go through
	// eff_wrap_at, which does ask doc_wraps) whenever Split was on with wrap
	// off. Everything after the first visible row rendered unwrapped, so a
	// click low in the pane resolved to an offset the scroll machinery
	// believed was below the viewport -- it scrolled to "reveal" a line that
	// was already on screen, and the still-held button then dragged a
	// selection across the whole page from the freshly moved view. Reported by
	// the owner in live use, 2026-07-28. The bug is the project rules shape B exactly:
	// one widget, two layouts.
	if doc_wraps(doc) {return true}
	buf: [4096]u8
	L := doc.pt.length
	limit := min(L, ls + WRAP_START_CAP)
	p, cells := ls, 0
	long := false
	for p < limit {
		n := base.pt_read(&doc.pt, p, buf[:min(len(buf), limit - p)])
		if n == 0 {break}
		i := 0
		for i < n {
			if buf[i] == '\n' {return long} // newline within the cap: wrap iff long
			if n - i < base.CHAR_MAX && i > 0 && p + n < limit {break} // may go on in the next piece
			ch := base.char_at(buf[i:n])
			r, sz := ch.r, ch.size
			// `cells` is this line's running cell column, counted from the
			// LOGICAL line start `ls`. wrap_row_end below counts from the
			// VISUAL row start, and the two origins are deliberately different
			// rather than one of them being an oversight: this proc answers
			// "is this whole logical line long enough to need wrapping at
			// all", a question about the line, so the line is its origin;
			// wrap_row_end answers "where does THIS visual row break", a
			// question about a row that is drawn from its own x, so the row is
			// its origin. They can only disagree about a tab on a continuation
			// row, and only about the wrap threshold, never about a drawn
			// column -- see wrap_row_end's own note.
			cells += plat.text_cell_width_at(t, r, cells, .Doc)
			if cells > WRAP_LONG_CELLS {long = true}
			i += sz
		}
		if i == 0 {break}
		p += i
	}
	return long if p >= L else false // EOF ends the line: wrap iff long; else too long
}

// Effective wrapping for the line containing `off`: global wrap, or the line
// force-wraps. Returns the (capped) line start too, for callers that then walk
// visual rows. The one predicate the mixed layout rests on; bounded, which is
// what preserves the "never freeze on a huge file" rule.
// Whether the editor wraps at all: the user's word-wrap, or Markdown Split, where
// the editor lives in the left half and must fold rather than run under the
// preview.
doc_wraps :: proc(doc: ^Document) -> bool {
	// Field wrap is a kind of wrap (fields.odin): every consumer that asks
	// "is the view wrapping" -- H_SCROLL, the column count, column selection's
	// refusal, the filter view's rows -- follows with no edit of its own.
	return doc != nil && (doc.wrap || doc.field_wrap || (doc.kind == .Text && doc.md_mode == .Split))
}

// The views that RENDER the document instead of editing it: the CSV/TSV grid
// and the full-window Markdown Preview. Both replace the text pass entirely
// (table_draw, markdown_draw), so neither draws a caret, and both must refuse
// every buffer write -- a caret left over from text view would otherwise edit
// at an offset the user cannot see.
//
// Markdown Split is deliberately NOT here: its left half is the real editor and
// is meant to be typed in. The preview half takes no caret either, but that is
// a MOUSE question (which pane a press landed in) and belongs to
// ro_surface_swallows; the keyboard always belongs to the editor half.
//
// One predicate rather than the condition open-coded per site, because that is
// how Preview came to be editable at all: `doc.table` was spelled out at each
// guard, so adding a second read-only view meant finding every one of them, and
// nobody did. Consumed by the typed-character loop (main.odin) and the
// mutating-command guard plus the Replace All arm (commands.odin).
@(optimization_mode = "favor_size")
doc_read_only_view :: #force_no_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && (doc.table || doc.md_mode == .Preview || about_tab(doc))
}

//
// With a memo (Row_Memo) what was asked before is not worked out again.
eff_wrap_at :: proc(doc: ^Document, t: ^plat.Text, off: int) -> (wrap: bool, ls: int) {
	memo := doc.more.memo
	if a, known := row_memo_get(memo, off, ROW_MEMO_LINE); known {return a[1] != 0, a[0]}
	defer row_memo_set(memo, off, ROW_MEMO_LINE, {ls, int(wrap)})
	s, exact := base.pt_line_start_cap(&doc.pt, off, WRAP_START_CAP)
	if doc_wraps(doc) {return true, s}
	if !exact {return false, s} // line start beyond the cap: too long to wrap
	a, known := row_memo_get(memo, s, ROW_MEMO_WRAPS)
	if !known {
		a = {int(line_wrap_decision(doc, t, s)), 0}
		row_memo_set(memo, s, ROW_MEMO_WRAPS, a)
	}
	return a[0] != 0, s
}

// End of the visual row starting at `p` (which must be a visual-row start).
// Returns the break offset and whether it's the logical line end. Breaks after
// the last word boundary that fits; a single word wider than the row char-breaks.
// When wrap is off, callers use pt_line_end_cap instead.
// The UI design: "a wrapped line continues at the original indent + 2 columns, so
// wrapped prose stays visually distinct from a new line."
WRAP_INDENT_EXTRA :: 2

// How much of the measure a hanging indent may take. A deeply indented line --
// a nested list, a pasted stack trace -- would otherwise leave a continuation row
// almost no width: at a 100-column measure (WRAP_COL_CAP) a 90-column indent
// leaves 8 usable columns, which is worse than not indenting at all.
//
// A quarter, so a continuation row always keeps at least three quarters of the
// text width. Chosen rather than measured, and said so; the design gives the rule but not
// the guard rail, and the guard rail is what a real file needs.
WRAP_INDENT_MAX_FRAC :: 4

// The hanging indent for CONTINUATION rows of the logical line starting at
// `line_start`, in cells.
//
// ONE PRODUCER, and that is the whole point of it being a named procedure: the
// wrap decision (wrap_row_end), the draw's row origin, the caret's x and the
// click hit-test all read this. A continuation row broken at one width and
// painted at another is the drawn-column-vs-byte-column seam an earlier change records sixteen
// bugs against, which is exactly the shape this feature has.
//
// Measured in CELLS with real tab expansion, from the line's own start, so a
// tab-indented line hangs at the tab stop it actually occupies rather than at one
// character per tab.
wrap_indent_cells :: proc(doc: ^Document, t: ^plat.Text, line_start, cols: int) -> int {
	if doc == nil || t == nil || line_start < 0 || line_start >= doc.pt.length {return 0}
	// Bounded: only the leading whitespace can contribute, and a line that is
	// ALL whitespace past this is not indented prose, it is padding.
	buf: [128]u8
	n := base.pt_read(&doc.pt, line_start, buf[:min(len(buf), doc.pt.length - line_start)])
	col := 0
	for i in 0 ..< n {
		b := buf[i]
		if b != ' ' && b != '\t' {break}
		col += plat.text_cell_width_at(t, rune(b), col, .Doc)
	}
	return min(col + WRAP_INDENT_EXTRA, max(0, cols / WRAP_INDENT_MAX_FRAC))
}

// The hanging indent for the visual row starting at `row_start`, in cells, or 0
// when it is a first row (or the document is not wrapping).
//
// THE producer the draw and the hit-test share. Both know a row's start and
// neither wants to track which logical line it belongs to, so this answers from
// the row alone -- and because both ask the same procedure the same question, the
// column a glyph is painted in and the column a click resolves to cannot drift.
// That is the an earlier change seam, and it is the whole risk in this feature.
row_indent_cells :: proc(doc: ^Document, t: ^plat.Text, row_start, cols: int) -> int {
	if doc == nil || t == nil || !doc_wraps(doc) {return 0}
	// CAPPED, like every other backward scan on this path: an unbounded
	// pt_line_start on a multi-megabyte single line is the perf bug
	// eff_prev_row's comment already records.
	ls, exact := base.pt_line_start_cap(&doc.pt, row_start, RENDER_LINE_CAP)
	if !exact || ls >= row_start {return 0} // a first row hangs at nothing
	// row_hang_cells, the producer wrap_row_end's budget also reads: under field
	// wrap a row's hang depends on whether it starts at a field break.
	return row_hang_cells(doc, t, ls, row_start, cols)
}

// `line_start` is the LOGICAL line's start, so this can tell a continuation row
// from a first one and shorten the budget by the hanging indent. -1 means "the
// caller does not know", which is the pre-indent behavior and is what every
// non-wrapping consumer wants.
wrap_row_end :: proc(doc: ^Document, t: ^plat.Text, p, cols: int, line_start := -1) -> (end: int, line_end: bool) {
	c := max(cols, 1)
	memo := doc.more.memo
	// A continuation row starts at the hanging indent, so it has that many fewer
	// cells to break in. Taken here rather than by the caller because the break
	// decision and the indent must come from one number -- see wrap_indent_cells.
	if line_start >= 0 && p > line_start {
		a, known := row_memo_get(memo, line_start, ROW_MEMO_HANG)
		if !known {
			a = {row_hang_cells(doc, t, line_start, p, cols), 0}
			row_memo_set(memo, line_start, ROW_MEMO_HANG, a)
		}
		c = max(1, c - a[0])
	}
	if a, known := row_memo_get(memo, p, c); known {return a[0], a[1] != 0}
	defer row_memo_set(memo, p, c, {end, int(line_end)})
	// Field wrap: the row also ends at the line's next field break, returned as a
	// mid-line break exactly like a wrap point (fields.odin). -1 when field wrap
	// is off, the line has no split, or the caller does not know the line start.
	brk := field_next_break(doc, line_start, p, cols) if line_start >= 0 else -1
	L := doc.pt.length
	buf: [512]u8
	pos := p
	col := 0
	last_break := -1 // offset just after the most recent space/tab that fit
	walk: base.Whole_Walk
	whole := p // where the whole character begins that the walk is in
	for pos < L {
		n := base.pt_read(&doc.pt, pos, buf[:min(len(buf), L - pos)])
		if n == 0 {break}
		i := 0
		for i < n {
			// A break is always before the line's '\n' (base.fields_breaks), so
			// this never shadows the newline test below.
			if brk >= 0 && pos + i >= brk {return brk, false}
			if buf[i] == '\n' {return pos + i, true}
			// A CRLF's CR costs zero wrap-budget cells by construction
			// (plat.is_zero_width), so it falls straight through the ordinary path
			// below like any other zero-width character -- no special-casing needed
			// to keep it out of the column count.
			if n - i < base.CHAR_MAX && i > 0 && pos + n < L {break} // may go on in the next piece
			ch := base.char_at(buf[i:n])
			r, sz := ch.r, ch.size
			// `col` is the column within this VISUAL row, which is the origin
			// tab stops are measured from here. With wrap off -- the normal
			// case, the only case for .tsv, and the only case column editing
			// permits -- a visual row is its logical line, so it is exactly
			// right. With wrap on, a tab on a continuation row aligns to that
			// row rather than to the logical line; that is a deliberate,
			// bounded deviation, and what matters more is that the draw and the
			// hit-test share this convention, which they do because both measure
			// from the row start.
			//
			// The old wording here said the deviation was safe because "leading
			// indentation lives on the first visual row, where the origin is
			// right". The hanging indent made that false -- a continuation
			// row now starts at a non-zero x -- so the reason has been dropped
			// rather than left standing as a claim the code no longer supports.
			// The convention itself is unchanged and still shared. Guarded by wraptest's
			// continuation-row case, which is the ONLY check in the tree that
			// can see this choice -- every other tab fixture sits on a first
			// visual row, where the two origins are the same number.
			cw := plat.text_cell_width_at(t, r, col, .Doc)
			at := pos + i
			if base.whole_step(&walk, r) {whole = at} else if last_break == at {last_break = at + sz} // a mark on the space
			if col + cw > c && col > 0 {
				if last_break > p && last_break <= whole {return last_break, false}
				// Char-break an over-long word, before a whole character. One that is wider than
				// the row is cut, or the rest of it would never show.
				return whole if whole > p else at, false
			}
			col += cw
			if buf[i] == ' ' || buf[i] == '\t' {last_break = at + sz}
			i += sz
		}
		if i == 0 {break}
		pos += i
	}
	return L, true
}

// Start of the visual row after the one starting at `p`. `ok` is false when `p`'s
// row was the last one: an end at EOF has no successor, while a real newline
// leaves a row after it — possibly the empty final one. Same distinction
// next_row_start_capped draws, and for the same reason.
next_visual_row :: proc(doc: ^Document, t: ^plat.Text, p, cols: int, line_start := -1) -> (start: int, ok: bool) {
	e, le := wrap_row_end(doc, t, p, cols, line_start)
	if le {
		if e >= doc.pt.length {return doc.pt.length, false}
		return e + 1, true
	}
	return e, e > p // a mid-line wrap point: the next visual row starts there
}

// --- mixed layout: per-line wrap (global wrap, or a long line force-wrapping)
// laid over the capped no-wrap rows. These are what the viewport and the caret
// navigation step through, so a short line stays one (horizontally-scrollable)
// row while a long line beside it wraps. All bounded (eff_wrap_at is; wrap_row_end
// is bounded by a row; a force-wrappable line is <= WRAP_START_CAP), so the
// huge-file guarantee holds. ---

// Next visual row start, wrap-aware. `ok` is false when `p`'s row was the last —
// see next_row_start_capped for why that is distinct from "starts at length".
//
// WITH THE LINE START, as the draw passes it (visible_next's it.line_st, which is
// eff_wrap_at's answer for the first row). Without it wrap_row_end cannot tell a
// continuation row from a first one, breaks it at the full width instead of the
// width minus the hanging indent, and returns a row start the draw never drew:
// Down and the wheel then landed mid-row in indented prose (audit; 3 of 10
// Down presses in its probe). The filter view's walk always passed it.
eff_next_row :: proc(doc: ^Document, t: ^plat.Text, p, cols: int) -> (start: int, ok: bool) {
	if wrap, ls := eff_wrap_at(doc, t, p); wrap {
		return next_visual_row(doc, t, p, cols, ls)
	}
	return next_row_start_capped(doc, p)
}

// Start of the visual row containing byte `off`.
eff_row_start :: proc(doc: ^Document, t: ^plat.Text, off, cols: int) -> int {
	wrap, ls := eff_wrap_at(doc, t, off)
	if !wrap {return row_start_capped(doc, off)}
	s := ls
	for {
		e, le := wrap_row_end(doc, t, s, cols, ls)
		if le || off < e {return s}
		s = e
	}
}

// Start of the visual row before the one starting at `p`.
eff_prev_row :: proc(doc: ^Document, t: ^plat.Text, p, cols: int) -> int {
	if p <= 0 {return 0}
	if !(p == 0 || byte_at(doc, p - 1) == '\n') { // p is mid a line
		// Only a wrapping line has mid-line row boundaries to walk forward to; a
		// huge no-wrap line's mid-line segments step by the capped boundary (and
		// must, or this walks a quarter-megabyte per row — the perf/correctness bug).
		if wrap, ls := eff_wrap_at(doc, t, p); wrap {
			s := ls
			for {
				ns, _ := next_visual_row(doc, t, s, cols, ls)
				if ns >= p {return s}
				s = ns
			}
		}
		return prev_row_start_capped(doc, p)
	}
	// p is a logical line start: the last visual row of the previous line.
	wrapPrev, pls := eff_wrap_at(doc, t, p - 1)
	if !wrapPrev {return prev_row_start_capped(doc, p)}
	s := pls
	for {
		e, le := wrap_row_end(doc, t, s, cols, pls)
		if le {return s}
		s = e
	}
}

// End (exclusive) of the visual row starting at `p`, minus a CRLF's CR: this
// feeds line_offset_at_cell through up/down navigation, so it must land where
// the caret is actually allowed to sit, not one phantom cell past it.
eff_row_end :: proc(doc: ^Document, t: ^plat.Text, p, cols: int) -> int {
	if wrap, ls := eff_wrap_at(doc, t, p); wrap {
		e, le := wrap_row_end(doc, t, p, cols, ls)
		return base.pt_row_vis_end(&doc.pt, p, e, le)
	}
	e := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	return base.pt_row_vis_end(&doc.pt, p, e, true)
}

// Walks the visible rows (filter view, wrapped, or consecutive) yielding each
// row's [start, end) byte range, its vis_end (end minus a CRLF's CR, when
// line_end is true — the one definition every consumer reads instead of each
// stripping the CR itself), and whether it ends a logical line. Wrap-aware, so
// every screen pass (draw, selection, find highlights) sharing it stays
// consistent; `end` is capped to RENDER_LINE_CAP when not wrapping so no pass
// scans a pathological long line.
Visible_Iter :: struct {
	doc:      ^Document,
	t:        ^plat.Text,
	rows:     int,
	r:        int,
	pos:      int,
	done:     bool,
	// Mixed layout: whether the current logical line is wrapping, and whether the
	// next row begins a fresh logical line (so the wrap decision is re-made only at
	// real line boundaries, not per capped segment of a huge line).
	cur_wrap: bool,
	fresh:    bool,
	// The LOGICAL line the current row belongs to. Tracked because the hanging
	// indent makes a continuation row narrower than a first row, so the wrap
	// decision needs to know which it is -- `fresh` says whether the NEXT row
	// starts a line, which is one row too late to answer it.
	line_st:  int,
	// Filter view only, for the row visible_next JUST returned: its index in the
	// row model, its kind, and its real 1-based line number. The 7-value return
	// is unchanged, so no other caller moves; the gutter, the copy and the
	// context target read these instead of re-deriving filter_top + row.
	ri:       int,
	kind:     Filter_Row_Kind,
	line_no:  int,
	gap:      Filter_Gap, // .Gap rows: why, and how many lines it stands for
	hidden:   int,
}

visible_begin :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> Visible_Iter {
	return {doc = doc, t = t, rows = rows, pos = doc.top}
}

// Filter view only actually filters once there are matching lines. With the
// filter armed but nothing matched yet — an empty query, or a worker that hasn't
// published — the document renders normally instead of showing a blank screen.
// That is what lets Ctrl+L arm the filter first and narrow as the user types.
// (doc_top_bar_h, the full-width find bar's inset, is gone since Hearth batch 6:
// the find card floats over the editor and takes no row. The project notes lists what
// each of its readers became.)

// `Saved` shows for 1.5s,: "Saved for 1.5s in success, then gone. No
// toast, no dialog, no sound." Its own constant rather than NOTICE_SECONDS (4.0)
// -- a confirmation you asked for wants less time on screen than a warning you
// did not.
SAVED_SECONDS :: 1.5

// Figure space (U+2007): one digit's width in Segoe UI, whose space is about
// half a digit -- the footer pads its numbers with it so a caret move does not
// resize the position cell (footer.odin; statusbartest measures it equal to '0').
STATUS_FIGURE_SPACE :: " "

// The words between the footer's two sides: what Newtpad is busy with for this tab. What is
// wrong with it is a message row above the footer (tab_note.odin).
status_busy_text :: proc(doc: ^Document) -> string {
	if running, done, total := doc_pin_progress(doc); running && !doc.src_damaged {
		return fmt.tprintf("Making a safe copy… %d%%", done * 100 / max(total, 1))
	}
	if !doc_index_done(doc) {return fmt.tprintf("Counting the lines… %.0f%%", doc_index_progress(doc) * 100)}
	return ""
}

// Height of the footer along the bottom (footer.odin) and of the tab's messages on it
// (tab_note.odin). Document rows must stop above it, or text is drawn behind it and clicks in that strip land on rows the
// user cannot see.
doc_bottom_bar_h :: proc(doc: ^Document) -> f32 {
	return STATUS_BAR_H + (doc.note_h if doc != nil else 0)
}

// Visible document rows, excluding both bars and the filter banner inset.
//
// FULLY visible: a row that only partly fits is not counted. That is the right
// question for every consumer reasoning about REACHABILITY -- the scroll clamp
// (doc_scroll, doc_max_top), the page keys, doc_filter_max_top -- and it must
// stay that question. doc_ensure_cursor_visible takes this too, but only to
// decide where to land the caret after an actual scroll; see its own comment
// for why the on-screen check itself has to ask doc_drawn_rows instead. See
// doc_drawn_rows for the other question.
doc_visible_rows :: proc(doc: ^Document, height, line_h: f32) -> int {
	top, bot := doc_content_box(doc, height)
	return max(0, int((bot - top) / line_h))
}

// The content box the document draws into: everything between the chrome (plus
// the find bar / filter banner inset) and the bottom status strip. One
// definition, so the draw's clip, the row budget and the tests cannot each
// grow their own.
doc_content_box :: proc(doc: ^Document, height: f32) -> (top, bot: f32) {
	return CONTENT_TOP + TOP_INSET, height - doc_bottom_bar_h(doc)
}

// The row count the VERTICAL SCROLL MODEL runs on: the grid's own budget when
// this is a grid, the editor's otherwise.
//
// One producer because three things have to hold the same number or the view
// scrolls to different places depending on how you asked. vscrollbar_geo maps
// doc.top through doc_max_top(rows) and vbar_drag_to maps the pointer back
// through doc_scroll_to_fraction(rows) -- vscrollbar_geo's comment records that
// those two being exact inverses is what makes "grab the thumb and it does not
// move" true rather than approximately true -- and the wheel calls doc_scroll
// with a third copy. While the grid shared the editor's line grid all three were
// the same by accident. The design's 26px rows under a 30px header end that, and the
// failure is not subtle: the wheel would reach a doc.top past the bar's own
// maximum, so the thumb would sit pinned at the bottom of the track while the
// file kept scrolling, and the next press on it would jump the view backwards.
doc_scroll_rows :: proc(doc: ^Document, height, line_h, px: f32) -> int {
	if doc != nil && doc.kind == .Text && doc.table {return table_visible_rows(doc, height, px)}
	return doc_visible_rows(doc, height, line_h)
}

// Rows the DRAW emits: the fully visible ones, plus a partial row when the
// remainder can show any useful part of it. The bottom strip is repainted over
// the content afterwards (render_frame), so a partial row cannot leave glyphs
// on top of the status bar.
//
// Deliberately separate from doc_visible_rows rather than replacing it.
// doc_visible_rows answers "how many rows are WHOLLY on screen", which is the
// right question for the scroll clamp and the page keys -- paging by a count
// that includes a sliver would scroll a hair further each press. The draw and
// the HIT-TEST ask this one instead: a half-visible line is clickable, because
// it is on screen. Two questions, two procedures; conflating them is the project rules / the project notes shape that has cost sixteen bugs in one session.
//
// doc_ensure_cursor_visible takes BOTH, and this comment used to cite "it would
// call a half-hidden caret visible" as a hazard. That is now exactly what it
// deliberately does, and on purpose: it asks `drawn` whether the caret counts as
// on screen, because doc_pos_at hit-tests against `drawn` too -- judging a
// clicked row "below the viewport" scrolled the file out from under the click.
// It still asks `rows` for WHERE to land after an actual scroll. Do not
// "correct" that call site back to `rows` on both sides; see its own comment.
//
// PARTIAL_ROW_MIN is the policy: below it the sliver is not worth a row, and
// drawing one would put its whole line height under the status strip for no
// visible gain. It also keeps an exactly-flush viewport from gaining a phantom
// row on floating-point noise.
PARTIAL_ROW_MIN :: f32(0.5)
doc_drawn_rows :: proc(doc: ^Document, height, line_h: f32) -> int {
	full := doc_visible_rows(doc, height, line_h)
	top, bot := doc_content_box(doc, height)
	if bot - top - f32(full) * line_h > PARTIAL_ROW_MIN {return full + 1}
	return full
}

// Highest filter_top that still fills the screen. One definition: the wheel, the
// page keys and the match auto-scroll each had their own, so Page-Down could
// scroll to a single line above a screen of empty rows while the wheel refused
// to move at all.
//
// The ROW-INDEX bound, for the callers that hold no ^plat.Text (the match
// auto-scroll, the return, the reload carry). Exact without wrap. With wrap a
// line can take several screen rows, so the real bound is a (row, sub-row) pair
// only filter_max_top can measure; this answers the loose count-1 and the frame's
// filter_clamp_top tightens it before anything is drawn.
doc_filter_max_top :: proc(doc: ^Document, rows: int) -> int {
	if doc_wraps(doc) {return max(0, filter_row_count(doc) - 1)}
	return max(0, filter_row_count(doc) - max(1, rows))
}

// --- wrap in the filter view ------------------------------------
//
// With wrap on, each listed line wraps through wrap_row_end with ITS OWN start as
// the logical line start, so the hanging indent, the draw and the hit-test agree
// with the editor's. The scroll position is (filter_top, filter_top_off): the row
// index and the visual-row start within that line, relative to its start (0 = the
// line start), like doc.top's mid-line rows. A line longer than WRAP_START_CAP
// stays a capped row, as in the editor's mixed layout; without wrap everything is
// line-granular and filter_top_off is always 0.

// Does listed line `ls` wrap? Bounded: one scan of at most WRAP_START_CAP bytes.
filter_line_wraps :: proc(doc: ^Document, ls: int) -> bool {
	if !doc_wraps(doc) {return false}
	return base.pt_line_end_cap(&doc.pt, ls, WRAP_START_CAP + 1) - ls <= WRAP_START_CAP
}

// Every visual-row start of filter row `ri`, in order (one element when it does
// not wrap). Temp-allocated; one forward pass, so walking back over a long line
// costs its rows once rather than once per step. A Gap is one row with no bytes:
// its line start is the NEXT row's, so asking whether that wraps would read
// another row's line.
filter_line_rows :: proc(doc: ^Document, t: ^plat.Text, ri: int) -> []int {
	r, ok := filter_row_at(doc, ri)
	if !ok {return nil}
	out := make([dynamic]int, 0, 4, context.temp_allocator)
	append(&out, r.line_start)
	if r.kind == .Gap || !filter_line_wraps(doc, r.line_start) {return out[:]}
	s := r.line_start
	for {
		e, le := wrap_row_end(doc, t, s, doc.view_cols, r.line_start)
		if le || e <= s {break}
		append(&out, e)
		s = e
	}
	return out[:]
}

// The visual row containing `off` (on a listed line): the last row start <= off.
// A caret exactly at a wrap point belongs to the row after it, as in
// eff_row_start.
filter_vrow_of :: proc(doc: ^Document, t: ^plat.Text, off: int) -> (ri, idx: int, starts: []int) {
	ri, _ = filter_row_of(doc, off)
	starts = filter_line_rows(doc, t, ri)
	idx = filter_vpos_idx(starts, off)
	return
}

filter_vrow_start :: proc(doc: ^Document, t: ^plat.Text, off: int) -> int {
	_, idx, starts := filter_vrow_of(doc, t, off)
	return starts[idx] if len(starts) > 0 else 0
}

// [vs, vis_end) of the visual row starting at `vs` -- where a caret may sit.
filter_vrow_end :: proc(doc: ^Document, t: ^plat.Text, vs: int) -> int {
	ri, _ := filter_row_of(doc, vs)
	r, _ := filter_row_at(doc, ri)
	if filter_line_wraps(doc, r.line_start) {
		e, le := wrap_row_end(doc, t, vs, doc.view_cols, r.line_start)
		return base.pt_row_vis_end(&doc.pt, vs, e, le)
	}
	e := base.pt_line_end_cap(&doc.pt, r.line_start, RENDER_LINE_CAP)
	return base.pt_row_vis_end(&doc.pt, r.line_start, e, true)
}

// A SCREEN position in the filter view: a row index and a visual-row start within
// that row. Scrolling steps these, not bare offsets: a Gap row (context lines,
// the project notes) has the same line start as the row after it, so an offset alone
// cannot say whether the gap or that row is on top -- stepping by offsets skipped
// the gap going down and stuck on it going up.
Filter_VPos :: struct {
	ri, vs: int,
}

@(private = "file")
filter_vpos_idx :: proc(starts: []int, vs: int) -> int {
	idx := 0
	for idx + 1 < len(starts) && starts[idx + 1] <= vs {idx += 1}
	return idx
}

filter_vpos_less :: proc(a, b: Filter_VPos) -> bool {return a.ri < b.ri || (a.ri == b.ri && a.vs < b.vs)}

// The visual row after `p`: the next sub-row of its line, else the next row.
filter_vpos_next :: proc(doc: ^Document, t: ^plat.Text, p: Filter_VPos) -> (Filter_VPos, bool) {
	starts := filter_line_rows(doc, t, p.ri)
	if idx := filter_vpos_idx(starts, p.vs); idx + 1 < len(starts) {return {p.ri, starts[idx + 1]}, true}
	nr, ok := filter_row_at(doc, p.ri + 1)
	if !ok {return p, false}
	return {p.ri + 1, nr.line_start}, true
}

// `n` visual rows before `p`, stopping at the first row. `skip_gaps`: a Gap row is
// crossed without counting -- the caret's step (it never lands on one); a scroll
// counts it, because it takes a screen row.
filter_vpos_back :: proc(doc: ^Document, t: ^plat.Text, p: Filter_VPos, n: int, skip_gaps := false) -> Filter_VPos {
	starts := filter_line_rows(doc, t, p.ri)
	if len(starts) == 0 {return p}
	ri, idx := p.ri, filter_vpos_idx(starts, p.vs)
	left := n
	for left > 0 {
		if idx > 0 {
			step := min(left, idx)
			idx -= step
			left -= step
			continue
		}
		pri := ri - 1
		if skip_gaps {
			for pri >= 0 {
				if r, _ := filter_row_at(doc, pri); r.kind != .Gap {break}
				pri -= 1
			}
		}
		if pri < 0 {break}
		ri = pri
		starts = filter_line_rows(doc, t, ri)
		idx = len(starts) - 1
		left -= 1
	}
	return {ri, starts[idx]}
}

// The screen position on top.
filter_top_vpos :: proc(doc: ^Document, t: ^plat.Text) -> Filter_VPos {return {doc.filter_top, filter_top_start(doc, t)}}

filter_set_top_vpos :: proc(doc: ^Document, p: Filter_VPos) {
	r, _ := filter_row_at(doc, p.ri)
	doc.filter_top = p.ri
	doc.filter_top_off = 0 if r.kind == .Gap else max(0, p.vs - r.line_start)
}

// The visual row after the one starting at `vs`: the next sub-row of its line,
// else the next row's start (for a Gap, the row after it -- the same offset).
// ok is false on the last row. A caret step; scrolling uses filter_vpos_next.
filter_next_row :: proc(doc: ^Document, t: ^plat.Text, vs: int) -> (int, bool) {
	ri, _ := filter_row_of(doc, vs)
	p, ok := filter_vpos_next(doc, t, {ri, vs})
	return p.vs, ok
}

// The caret's step up: crosses a Gap, never lands on one.
filter_prev_row :: proc(doc: ^Document, t: ^plat.Text, vs: int) -> int {
	ri, _ := filter_row_of(doc, vs)
	return filter_vpos_back(doc, t, {ri, vs}, 1, true).vs
}

// The first visual row on screen, snapped onto a real row start of filter_top's
// line -- so a filter_top_off left stale by a writer that moved only filter_top
// can never start a row mid-word.
filter_top_start :: proc(doc: ^Document, t: ^plat.Text) -> int {
	r, ok := filter_row_at(doc, doc.filter_top)
	if !ok {return 0}
	if r.kind == .Gap || doc.filter_top_off <= 0 || !filter_line_wraps(doc, r.line_start) {return r.line_start}
	return filter_vrow_start(doc, t, r.line_start + doc.filter_top_off)
}

filter_set_top :: proc(doc: ^Document, vs: int) {
	ri, _ := filter_row_of(doc, vs)
	r, _ := filter_row_at(doc, ri)
	doc.filter_top, doc.filter_top_off = ri, max(0, vs - r.line_start)
}

@(private = "file")
filter_max_vpos :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> Filter_VPos {
	n := filter_row_count(doc)
	last := filter_line_rows(doc, t, n - 1)
	return filter_vpos_back(doc, t, {n - 1, last[len(last) - 1]}, max(1, rows) - 1)
}

// The highest scroll position that still fills `rows` screen rows. Replaces
// doc_filter_max_top for every caller that can measure.
filter_max_top :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> (ri, off: int) {
	n := filter_row_count(doc)
	if n == 0 {return 0, 0}
	if !doc_wraps(doc) {return max(0, n - max(1, rows)), 0}
	p := filter_max_vpos(doc, t, rows)
	r, _ := filter_row_at(doc, p.ri)
	return p.ri, 0 if r.kind == .Gap else p.vs - r.line_start
}

// Scroll the filter view by `delta` visual rows, clamped to [first row,
// filter_max_top]. The wheel, the page keys and the drag's edge scroll.
filter_scroll :: proc(doc: ^Document, t: ^plat.Text, delta, rows: int) {
	if filter_row_count(doc) == 0 {return}
	if !doc_wraps(doc) {
		doc.filter_top = clamp(doc.filter_top + delta, 0, doc_filter_max_top(doc, rows))
		doc.filter_top_off = 0
		return
	}
	p := filter_top_vpos(doc, t)
	maxp := filter_max_vpos(doc, t, rows)
	if delta > 0 {
		for _ in 0 ..< delta {
			if !filter_vpos_less(p, maxp) {break}
			np, ok := filter_vpos_next(doc, t, p)
			if !ok {break}
			p = np
		}
		if filter_vpos_less(maxp, p) {p = maxp}
	} else if delta < 0 {
		p = filter_vpos_back(doc, t, p, -delta)
	}
	filter_set_top_vpos(doc, p)
}

// The screen row (0 = top) the real row holding `off` is drawn on, counting Gap
// rows and wrapped sub-rows, or -1 when it is not within the first `rows`.
filter_screen_row_of :: proc(doc: ^Document, t: ^plat.Text, off, rows: int) -> int {
	ri, ok := filter_row_of(doc, off)
	if !ok {return -1}
	cv := Filter_VPos{ri, filter_vrow_start(doc, t, off)}
	p := filter_top_vpos(doc, t)
	for k in 0 ..< max(1, rows) {
		if p == cv {return k}
		np, more := filter_vpos_next(doc, t, p)
		if !more {break}
		p = np
	}
	return -1
}

// Context lines on or off, keeping `anchor_off`'s row at screen
// row `anchor_screen_row`: the owner's "right-click and inspect the surrounding
// lines" is met by the clicked row staying put while its neighbors open around
// it. Turning context off re-checks the filter selection, which drops one whose
// end sat on a context row (the line is no longer listed).
filter_context_set :: proc(doc: ^Document, t: ^plat.Text, on: bool, anchor_off, anchor_screen_row: int) {
	if doc.find.show_context == on {return}
	doc.find.show_context = on
	if !doc_filtering(doc) {return}
	if !on {filter_sel_recheck(doc)}
	ri, ok := filter_row_of(doc, anchor_off)
	if !ok {
		doc.filter_top, doc.filter_top_off = 0, 0
	} else {
		p := filter_vpos_back(doc, t, {ri, filter_vrow_start(doc, t, anchor_off)}, max(0, anchor_screen_row))
		filter_set_top_vpos(doc, p)
	}
	filter_clamp_top(doc, t, max(1, doc.view_rows))
}

// The toggle's anchor: the filter caret when it is live and on screen (a
// right-click or a key has just put it there), else the top row. `anchor` >= 0
// names a row instead (the context menu's pressed row).
@(optimization_mode = "favor_size")
filter_context_toggle :: proc(doc: ^Document, t: ^plat.Text, rows: int, anchor := -1) {
	if doc == nil {return}
	off, srow := -1, -1
	if anchor >= 0 {
		off = anchor
	} else if filter_sel_live(doc) {
		off = doc.fsel.caret
	}
	if off >= 0 && doc_filtering(doc) {srow = filter_screen_row_of(doc, t, off, rows)}
	if srow < 0 && doc_filtering(doc) {
		off, srow = filter_top_start(doc, t), 0
	}
	filter_context_set(doc, t, !doc.find.show_context, off, srow)
}

// Once per frame, before anything is drawn: pull a top that a t-less writer left
// past the bottom (doc_filter_max_top's loose bound under wrap) back to
// filter_max_top, and drop a sub-row offset the layout no longer has.
filter_clamp_top :: proc(doc: ^Document, t: ^plat.Text, rows: int) {
	if !doc_filtering(doc) {return}
	n := filter_row_count(doc)
	if n == 0 {
		doc.filter_top, doc.filter_top_off = 0, 0 // an empty list has one position
		return
	}
	doc.filter_top = clamp(doc.filter_top, 0, n - 1)
	if y := doc.filter_y; y > 0 {
		doc.filter_y = 0
		if rc := active_render_ctx; rc != nil && rc.px > 0 {
			// From where the first row will be, not from where it was: the bar can have another
			// height now.
			k := int((y - CONTENT_TOP - doc_top_inset(doc)) / line_height(rc.px) + 0.5)
			filter_set_top_vpos(doc, filter_vpos_back(doc, t, filter_top_vpos(doc, t), clamp(k, 0, max(0, rows - 1))))
		}
	}
	if !doc_wraps(doc) {
		doc.filter_top = min(doc.filter_top, doc_filter_max_top(doc, rows))
		doc.filter_top_off = 0
		return
	}
	p := filter_top_vpos(doc, t)
	if maxp := filter_max_vpos(doc, t, rows); filter_vpos_less(maxp, p) {p = maxp}
	filter_set_top_vpos(doc, p)
}

// --- the filter view's row model ---------------------------------------------
//
// The filter view is a read-only editor over a SUBSET of the document's lines. Every consumer that needs "the rows the
// filter view shows" asks these three procedures rather than the store of the
// search (find_store.odin): the iterator (visible_next), the gutter, the scroll
// clamps, the match auto-scroll, the copy, the context target and the return.
//
// Rows have a KIND so that inline context lines can be added later without a
// change to selection, hit-test or copy, which all work in byte offsets and walk
// rows. This batch produces only .Match. Reserved semantics:
//   - a .Context row is a real line near a match; its line_no is derived (match
//     plus or minus k, exact because the lines are contiguous);
//   - a .Gap row has zero bytes (start = end = vis_end = the next row's line
//     start), draws a dimmed `--`, and takes no caret: a press on it resolves to
//     the next row.
// Adding a radius later changes only filter_row_* and the draw's per-kind style.
Filter_Row_Kind :: enum u8 {
	Match,
	Context,
	Gap,
}

// Why a Gap row is there: lines between two groups the radius does not reach
// (`hidden` of them), or ONE context line whose start a bounded walk could not
// find (the project notes Shape A, answered honestly: "line too long to
// show", never a guessed offset).
Filter_Gap :: enum u8 {
	Hidden,
	Unread,
}

Filter_Row :: struct {
	kind:       Filter_Row_Kind,
	line_start: int, // byte offset of the row's line start (a Gap: the next real row's)
	line_no:    int, // 1-based, the REAL line number in the document (a Hidden gap: its first hidden line)
	fi:         int, // the line's place among the lines with a match (find_line)
	gap:        Filter_Gap, // .Gap only
	hidden:     int, // .Gap only: the lines it stands for (1 for .Unread)
}

// --- context lines --------
//
// ONE global switch (Find.show_context) at a fixed radius, like `grep -C3`. The
// rows are ARITHMETIC over the matches' line numbers, which the search worker
// counted exactly: for match i at line L_i,
//   prev_hi = L_{i-1} + after_{i-1}   (0 for the first match)
//   lo_i    = max(L_i - N, prev_hi + 1, 1);  before_i = L_i - lo_i
//   gap_i   = 1 when i > 0 and lo_i > prev_hi + 1 (hiding lo_i - prev_hi - 1 lines)
//   after_i = min(N, L_{i+1} - 1 - L_i), or for the last match the lines that
//             exist past it (tail_after, one bounded walk per buffer length)
// A line inside two radii belongs to the earlier match's after-context; a line
// that is itself a match is always a Match row; no leading or trailing gap. So
// counting needs no byte: the search counts match i's row as it goes
// (Store_Line.row), and a row index maps to (match, offset) by binary search. Only the
// line STARTS of drawn context rows are read, by bounded walks from the match, cached
// by line number.
//
// A HIDDEN LINE (find_hide.odin) IS NO ROW. The lines near a match are the same ones, less
// those that hold a hidden text, so here a line near a match has to be read to know whether
// it is a row. The scan counts them (near_gone) and the rows below ask the same question
// (near_line); both walk with near_fwd and near_back, so they cannot come to two answers.
FILTER_CONTEXT_LINES :: 3
// Per context line, each direction: a walk that finds no line break within this
// many bytes stops, and that line and every line beyond it in that direction are
// .Unread gaps. Measured in filterctxperf.
FILTER_CTX_SCAN_CAP :: 64 * 1024
FILTER_CTX_LC :: 256 // slots of the line cache below, direct-mapped

// Where the lines near the matches start. ONE table for the process and not one in each
// Document, as g_field_cache (fields.odin): it was 4,352 bytes of every tab, for a list that
// hardly any tab shows. `key` says whose line it is and in which state of its text: a number
// that is never given out twice (ctx_line_key), so another tab's line can only miss. The list
// of all tabs shows many documents in one frame; they share the slots. Main thread only.
Ctx_Line :: struct {
	key:  u64, // Filter_Ctx.lc_key; 0 = empty
	no:   int, // line number
	off:  int, // its line start, or -1 = not found within the cap
	near: Near, // whether it holds a hidden text
}
g_ctx_lines: [FILTER_CTX_LC]Ctx_Line

@(private = "file")
ctx_line_key :: proc() -> u64 {
	@(static) last: u64
	last += 1
	return last
}

@(private = "file")
ctx_line_slot :: proc(c: ^Filter_Ctx, no: int) -> ^Ctx_Line {
	return &g_ctx_lines[(u64(no) + c.lc_key * 61) % FILTER_CTX_LC] // a document's own lines stay side by side
}

Filter_Ctx :: struct {
	n:          int, // the radius in effect; 0 = the rows ARE the matches
	gen:        u64, // the doc.filter_gen it describes
	view:       Match_View, // ...and the lines
	store_gen:  u64,
	last_row:   int, // the row of the last of them
	last_no:    int, // ...and its line number
	hidden:     ^base.Text_Set, // the texts whose lines are no rows, nil: none
	count:      int, // rows in all
	tail_after: int, // lines that exist past the last match, hidden ones too...
	tail_rows:  int, // ...and how many of them are rows
	tail_len:   int, // ...measured at this pt.length (-1 = not yet)
	tail_ls:    int, // ...from this last match line start
	lc_epoch:   u64, // the doc.offset_epoch its lines in g_ctx_lines were found at
	lc_key:     u64, // ...and what they are known by; a new number forgets them all
}

// The radius the user asked for. None when nothing is searched for: the list is every line
// that is not hidden then, so there is no line to add.
filter_ctx_radius :: proc(doc: ^Document) -> int {
	if st := doc.find.view.st; st != nil && st.spec.lines {return 0}
	return FILTER_CONTEXT_LINES if doc.find.show_context else 0
}

// Bring the row count up to date with the lines that the search shows. Called
// at the entry of filter_row_count/at/of, so no consumer can read a stale count.
filter_ctx_sync :: proc(doc: ^Document) {
	c := &doc.filter_ctx
	n := filter_ctx_radius(doc)
	v := doc.find.view
	if n != c.n || c.gen != doc.filter_gen {
		c.n, c.gen, c.view = n, doc.filter_gen, {}
		c.tail_len = -1
		c.lc_key = ctx_line_key()
	}
	if c.lc_epoch != doc.offset_epoch {
		// A write that moved existing offsets: every cached line start is suspect.
		c.lc_epoch = doc.offset_epoch
		c.lc_key = ctx_line_key()
		c.tail_len = -1
	}
	if n == 0 {
		c.count = v.lines
		return
	}
	if v.lines == 0 {
		c.view, c.count = v, 0
		return
	}
	gen := v.st.gen
	if v != c.view || gen != c.store_gen {
		last, ok := find_line(doc, v.lines - 1)
		if !ok {return} // it could not be read: the count of the frame before
		// The lines after the old last match can have become others.
		filter_ctx_forget(c, 0 if v.st != c.view.st || gen != c.store_gen else c.last_no)
		c.view, c.store_gen, c.last_row, c.last_no = v, gen, last.row, last.no
		c.hidden = v.st.spec.hidden
		c.tail_len, c.tail_ls = -1, last.ls
	}
	if c.tail_len != doc.pt.length {
		filter_ctx_forget(c, c.last_no) // the last line of the text can have got longer
		c.tail_after = filter_ctx_tail_walk(doc, c.tail_ls, n)
		c.tail_len = doc.pt.length
		c.tail_rows = c.tail_after
		if c.hidden != nil {c.tail_rows = filter_ctx_group(doc, v.lines - 1).after}
	}
	c.count = c.last_row + 1 + c.tail_rows
}

// What is known of line `no` and the ones after it is not so any more.
@(private = "file")
filter_ctx_forget :: proc(c: ^Filter_Ctx, no: int) {
	for &l in g_ctx_lines {if l.key == c.lc_key && l.no >= no {l = {}}}
}

// How many of the `n` lines after the one starting at `ls` exist. Bounded: a
// line with no break within FILTER_CTX_SCAN_CAP stops the count there (we cannot
// tell whether a line follows it, so none is claimed). The empty "line" after a
// final newline is not counted -- grep's convention, and nothing to read.
@(private = "file")
filter_ctx_tail_walk :: proc(doc: ^Document, ls, n: int) -> int {
	p, cnt := ls, 0
	for cnt < n {
		nx, ok := near_fwd(&doc.pt, p)
		if !ok || nx >= doc.pt.length {break}
		cnt += 1
		p = nx
	}
	return cnt
}

// The line start after the line starting at `s`, or ok=false when no '\n' is
// found within FILTER_CTX_SCAN_CAP (or the buffer ends first). The byte AT the
// cap is checked, so a line of exactly the cap is found, not refused.
near_fwd :: proc(pt: ^base.Piece_Table, s: int) -> (int, bool) {
	e := base.pt_line_end_cap(pt, s, FILTER_CTX_SCAN_CAP)
	b: [1]u8
	if e >= pt.length || base.pt_read(pt, e, b[:]) != 1 || b[0] != '\n' {return -1, false}
	return e + 1, true
}

// The start of the line before the one starting at `s`, bounded the same way;
// pt_line_start_cap's `exact` is the honesty bit.
near_back :: proc(pt: ^base.Piece_Table, s: int) -> (int, bool) {
	if s <= 0 {return -1, false}
	ls, exact := base.pt_line_start_cap(pt, s - 1, FILTER_CTX_SCAN_CAP)
	if !exact {return -1, false}
	return ls, true
}

Near :: enum u8 {
	Unasked,
	Shown,
	Hidden, // it holds a hidden text
	Long, // none within the cap, and the line goes on: its row says that it is too long to show
}

// Does the line at `ls` hold a hidden text?
near_line :: proc(pt: ^base.Piece_Table, set: ^base.Text_Set, ls: int) -> Near {
	buf: [1 << 10]u8
	state: i32
	for p := ls; p < min(pt.length, ls + FILTER_CTX_SCAN_CAP); {
		n := base.pt_read(pt, p, buf[:])
		if n == 0 {return .Long}
		_, why := base.text_set_read(set, &state, buf[:n])
		if why != 0 {return .Hidden if why == base.TEXT_SET_HIT else .Shown}
		p += n
	}
	return .Shown if pt.length <= ls + FILTER_CTX_SCAN_CAP else .Long
}

// How many of the lines that the rows between two matches are for hold a hidden text: those
// after the match in line `prev`, and those before the one in line `no`, which starts at
// `ls`. `first`: there is no match before this one. It asks what filter_ctx_group asks.
near_gone :: proc(pt: ^base.Piece_Table, set: ^base.Text_Set, prev: Store_Line, first: bool, ls, no: int) -> (gone: int) {
	between := no - 1 if first else no - prev.no - 1
	after := 0 if first else min(FILTER_CONTEXT_LINES, between)
	at, ok := prev.ls, true
	for _ in 0 ..< after {
		at, ok = near_fwd(pt, at)
		if !ok {break}
		if near_line(pt, set, at) == .Hidden {gone += 1}
	}
	at = ls
	for _ in 0 ..< min(FILTER_CONTEXT_LINES, between - after) {
		at, ok = near_back(pt, at)
		if !ok {break}
		if near_line(pt, set, at) == .Hidden {gone += 1}
	}
	return
}

// Match i's row counts, by arithmetic on line numbers (the block comment above), and its
// own row. The k-th row before it (from 1) is the line `back[k - 1]` lines above it, and the
// k-th one after it `fwd[k - 1]` below: k, but for hidden lines.
Filter_Group :: struct {
	line:                       Store_Line,
	gap, hidden, before, after: int,
	lines_before:               int, // near it, hidden ones too
	back, fwd:                  [FILTER_CONTEXT_LINES]int,
	ok:                         bool,
}

@(optimization_mode = "favor_size")
filter_ctx_group :: proc(doc: ^Document, i: int) -> (g: Filter_Group) {
	N := doc.filter_ctx.n
	after := 0
	g.line, g.ok = find_line(doc, i)
	if !g.ok {return}
	L := g.line.no
	prev_hi := 0
	if i > 0 {
		p, ok := find_line(doc, i - 1)
		if !ok {return {}}
		prev_hi = p.no + clamp(L - 1 - p.no, 0, N)
	}
	lo := min(max(L - N, prev_hi + 1, 1), L)
	g.lines_before = max(0, L - lo)
	if i > 0 && lo > prev_hi + 1 {
		g.gap, g.hidden = 1, lo - prev_hi - 1
	}
	if i + 1 < find_line_count(doc) {
		q, ok := find_line(doc, i + 1)
		if !ok {return {}}
		after = clamp(q.no - 1 - L, 0, N)
	} else {
		after = doc.filter_ctx.tail_after
	}
	for d in 1 ..= g.lines_before {
		if doc.filter_ctx.hidden != nil {if _, near := filter_ctx_near(doc, g.line, -d); near == .Hidden {continue}}
		g.back[g.before] = d
		g.before += 1
	}
	for d in 1 ..= after {
		if doc.filter_ctx.hidden != nil {if _, near := filter_ctx_near(doc, g.line, d); near == .Hidden {continue}}
		g.fwd[g.after] = d
		g.after += 1
	}
	return
}

// The line start of the line at distance `d` (d < 0 before, d > 0
// after) of match line `m`: one bounded step from its neighbor toward
// the match, which is itself cached, so a drawn group costs each line once.
// ok=false = .Unread: that line, or one between it and the match, has no break
// within the cap.
filter_ctx_line_start :: proc(doc: ^Document, m: Store_Line, d: int) -> (ls: int, ok: bool) {
	if d == 0 {return m.ls, true}
	c := &doc.filter_ctx
	no := m.no + d
	if l := ctx_line_slot(c, no); l.key == c.lc_key && l.no == no {return l.off, l.off >= 0}
	from: int
	fok: bool
	if d < 0 {
		from, fok = filter_ctx_line_start(doc, m, d + 1)
		if fok {ls, ok = near_back(&doc.pt, from)}
	} else {
		from, fok = filter_ctx_line_start(doc, m, d - 1)
		if fok {ls, ok = near_fwd(&doc.pt, from)}
	}
	ctx_line_slot(c, no)^ = {c.lc_key, no, ls if ok else -1, .Unasked}
	return ls if ok else -1, ok
}

// What that line is. One whose start cannot be found within the cap is .Long too.
@(private = "file")
filter_ctx_near :: proc(doc: ^Document, m: Store_Line, d: int) -> (ls: int, near: Near) {
	c := &doc.filter_ctx
	at, ok := filter_ctx_line_start(doc, m, d)
	if !ok {return -1, .Long}
	if c.hidden == nil || d == 0 {return at, .Shown}
	l := ctx_line_slot(c, m.no + d) // the call above left this line in it
	if l.near == .Unasked {l.near = near_line(&doc.pt, c.hidden, at)}
	return at, l.near
}

// The start of a line that is a row and can be shown.
@(private = "file")
filter_ctx_row_start :: proc(doc: ^Document, m: Store_Line, d: int) -> (ls: int, ok: bool) {
	at, near := filter_ctx_near(doc, m, d)
	return at, near == .Shown
}

// The start of match i's first READABLE row: its deepest readable before-line,
// else the match itself. What a Gap in front of that row (or an Unread
// after-line of match i-1) uses as its line start.
@(private = "file")
filter_ctx_group_start :: proc(doc: ^Document, i: int) -> int {
	g := filter_ctx_group(doc, i)
	for k := g.before; k > 0; k -= 1 {
		if ls, ok := filter_ctx_row_start(doc, g.line, -g.back[k - 1]); ok {return ls}
	}
	return g.line.ls
}

filter_row_count :: proc(doc: ^Document) -> int {
	if doc == nil {return 0}
	filter_ctx_sync(doc)
	return doc.filter_ctx.count
}

filter_row_at :: proc(doc: ^Document, ri: int) -> (r: Filter_Row, ok: bool) {
	if doc == nil || ri < 0 || ri >= filter_row_count(doc) {return} // count syncs the index
	c := &doc.filter_ctx
	if c.n == 0 {
		l, lok := find_line(doc, ri)
		if !lok {return}
		return {kind = .Match, line_start = l.ls, line_no = l.no, fi = ri}, true
	}
	// The match whose group holds ri: the last one at or before it, or the next one, when
	// ri is among the rows before that.
	i := find_line_by_row(doc, ri)
	g: Filter_Group
	if i + 1 < find_line_count(doc) {g = filter_ctx_group(doc, i + 1)}
	if g.ok && ri >= g.line.row - g.before - g.gap {i += 1} else {g = filter_ctx_group(doc, i)}
	if !g.ok {return}
	d := ri - g.line.row // -before..-1 before-lines, 0 the match, 1.. after-lines
	r.fi = i
	if d < -g.before {
		r.kind, r.gap, r.hidden = .Gap, .Hidden, g.hidden
		r.line_no = g.line.no - g.lines_before - g.hidden
		r.line_start = filter_ctx_group_start(doc, i)
		return r, true
	}
	if d == 0 {
		r.kind, r.line_start, r.line_no = .Match, g.line.ls, g.line.no
		return r, true
	}
	if d > g.after {return {}, false} // (the counts and the text are of two moments)
	dist := -g.back[-d - 1] if d < 0 else g.fwd[d - 1]
	r.line_no = g.line.no + dist
	if ls, lok := filter_ctx_row_start(doc, g.line, dist); lok {
		r.kind, r.line_start = .Context, ls
		return r, true
	}
	// Unread: a Gap whose line start is the next REAL row's, as every Gap's is.
	r.kind, r.gap, r.hidden = .Gap, .Unread, 1
	if d < 0 {
		r.line_start = g.line.ls
		for k := -d - 1; k > 0; k -= 1 {
			if ls, lok := filter_ctx_row_start(doc, g.line, -g.back[k - 1]); lok {
				r.line_start = ls
				break
			}
		}
	} else if i + 1 < find_line_count(doc) {
		r.line_start = filter_ctx_group_start(doc, i + 1)
	} else {
		r.line_start = doc.pt.length // unreachable: the tail walk never counts an unread line
	}
	return r, true
}

// The row whose line holds byte `off`: the last row whose line start is at or
// before it. ok is false only when `off` lies before the first row. It does NOT
// prove `off` is on that row's line rather than on a hidden line after it --
// filter_off_listed answers that, at the cost of a bounded scan.
//
// A Gap row shares its line start with the row after it, and this returns the
// LAST real row at or before `off` -- so an offset never resolves to a Gap, it
// resolves to the real row the gap precedes.
//
// By MATCH, not by row: a binary search over the lines for the last match at
// or before `off`, then at most N cached walks over that match's after-lines and
// the next match's before-lines. Searching rows by filter_row_at would make every
// probe a walk under context.
filter_row_of :: proc(doc: ^Document, off: int) -> (ri: int, ok: bool) {
	n := filter_row_count(doc)
	if n == 0 {return 0, false}
	// i = the last match whose line starts at or before off, -1 if none.
	i := find_line_from(doc, off)
	if doc.filter_ctx.n == 0 {return max(i, 0), i >= 0}
	// The next match's before-lines come after everything of match i's: the
	// deepest-numbered (closest to the match) one at or before off wins.
	if j := i + 1; j < find_line_count(doc) {
		g := filter_ctx_group(doc, j)
		for k in 1 ..= g.before {
			ls, lok := filter_ctx_row_start(doc, g.line, -g.back[k - 1])
			if !lok {continue}
			if ls <= off {return g.line.row - k, true}
		}
	}
	if i < 0 {return 0, false}
	g := filter_ctx_group(doc, i)
	if !g.ok {return 0, false}
	mri, after := g.line.row, g.after
	best := 0
	for k in 1 ..= after {
		ls, lok := filter_ctx_row_start(doc, g.line, g.fwd[k - 1])
		if !lok {continue}
		if ls > off {break}
		best = k
	}
	return mri + best, true
}

// The top row as something that survives a rebuild of the rows (a reload's
// re-run, a held re-run, jump-and-return): its line start, and how many Gap rows
// above the real row it is -- a Gap shares its line start with the row after it,
// so the line start alone would land one row low. ok is false with no rows.
filter_top_ref :: proc(doc: ^Document) -> (line, back: int, ok: bool) {
	r, rok := filter_row_at(doc, doc.filter_top)
	if !rok {return -1, 0, false}
	ri, _ := filter_row_of(doc, r.line_start)
	return r.line_start, max(0, ri - doc.filter_top), true
}

// The first row at or after line start `line`, stepped back over up to `back`
// Gap rows that share it (filter_top_ref's pair). 0 when the list is empty or
// `line` precedes it. The caller clamps against the bottom.
filter_top_resolve :: proc(doc: ^Document, line, back: int) -> int {
	i, ok := filter_row_of(doc, line)
	if !ok {return 0}
	if r, _ := filter_row_at(doc, i); r.line_start < line {return i + 1}
	for _ in 0 ..< back {
		p, pok := filter_row_at(doc, i - 1)
		if !pok || p.kind != .Gap || p.line_start != line {break}
		i -= 1
	}
	return i
}

// Does row `ri`'s line hold byte `off` -- is there no line break in
// [line_start, off)? Exact, not capped: the scan stops at the row's own line
// end, so it costs at most that line (or the distance to `off`, if shorter).
// `off` at the line's end (on its '\n') counts as on the line: that is where
// End puts a caret.
filter_row_holds :: proc(doc: ^Document, ri, off: int) -> bool {
	r, ok := filter_row_at(doc, ri)
	if !ok || off < r.line_start || r.kind == .Gap {return false}
	return base.pt_line_end_cap(&doc.pt, r.line_start, off - r.line_start) >= off
}

// The next row at or after `ri` (dir = +1) or at or before it (dir = -1) that a
// caret may sit on: every kind but .Gap, which has no bytes. ok is
// false past either end. Caret moves step through this, so a Gap row is crossed,
// never landed on.
filter_caret_row :: proc(doc: ^Document, ri, dir: int) -> (int, bool) {
	for i := ri; i >= 0 && i < filter_row_count(doc); i += dir {
		if r, _ := filter_row_at(doc, i); r.kind != .Gap {return i, true}
	}
	return ri, false
}

// --- the filter view's selection -------------------------------------
//
// DOCUMENT BYTE OFFSETS, each on a listed row -- not (row, column). Filtered rows
// are an ascending subset of document lines, so [lo, hi) in document space read
// through the row set is exactly "the visible filtered lines, partial first and
// last", and doc_selection_rects' per-row overlap test draws that unchanged.
// Offsets survive the list growing (an append adds rows after the end) and are
// what jump-and-return consumes.
//
// The document's own caret and selection (doc.cursor / doc.anchor) are NOT this:
// they stay where they were when the filter engaged, hidden, and nothing in the
// filter view moves them (the hidden-caret rule).
Filter_Sel :: struct {
	on:               bool, // a filter caret exists
	focus:            bool, // the LIST owns the keyboard, not the query field
	all:              bool, // Ctrl+A: every listed row, resolved at use time (tracks growth)
	moved:            bool, // a click, a key or a step put it there: the filter ends at that line (filter_end)
	anchor:           int, // document byte offsets, each on a listed row
	caret:            int,
	gen:              u64, // doc.filter_gen when written; a mismatch discards it
	drag, dragging:   bool, // the press is held (Drag_Latches.filter_sel) / past the slop
	press_x, press_y: i32,
	// One-shot: the next update phase scrolls the caret into view even if its offset
	// did not change (a click on the row it already sat on, a restore, a caret command).
	// Read for the document's caret too.
	reveal:           bool,
	goal:             Goal_Col, // the filter caret's, as Document.goal
}

// The cell column that the vertical moves keep while they cross shorter rows: from
// column 40 over an empty line, the next row is at column 40 again. It holds only while
// the caret is where such a move left it, in the same text and the same row layout; any
// other move, a click or an edit ends it.
Goal_Col :: struct {
	on, wraps: bool,
	col, at:   int,
	rev:       u64,
	cols:      int,
}

@(private = "file")
goal_col :: proc(doc: ^Document, t: ^plat.Text, g: ^Goal_Col, row_start, caret: int) -> int {
	if g.on && g.at == caret && g.rev == doc.revision && g.cols == doc.view_cols && g.wraps == doc_wraps(doc) {return g.col}
	return line_cell_col(doc, t, row_start, caret)
}

@(private = "file")
goal_keep :: proc(doc: ^Document, g: ^Goal_Col, col, caret: int) {
	g^ = {on = true, wraps = doc_wraps(doc), col = col, at = caret, rev = doc.revision, cols = doc.view_cols}
}

// The filter view is a live, selectable list: filtering, with the find bar up,
// in a view whose text pass draws (not the grid, not full Preview).
@(optimization_mode = "favor_size")
filter_list_owns :: #force_no_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.kind == .Text && !doc.find.all.on && doc_filtering(doc) && doc.find.active && !doc_read_only_view(doc)
}

// The LIST has the keyboard, not the query field: one predicate for the key
// route (.Filter_List), the field's focus ring and caret (render_frame draws one
// focus at a time) and the driver's state. fsel.focus alone is not enough -- a
// stale flag on a view the list no longer owns must route nothing anywhere, and a
// list with no line has no place for a caret, so the field has the keys then.
find_list_has_keys :: proc(doc: ^Document) -> bool {
	if doc != nil && doc.find.all.on {return doc.find.all.keys && doc.find.all.rows > 0}
	return doc != nil && doc.fsel.focus && filter_list_takes_keys(doc)
}

// The list owns the view AND shows a line, so a press or a key can put a caret in it.
@(optimization_mode = "favor_size")
filter_list_takes_keys :: #force_no_inline proc(doc: ^Document) -> bool {
	if doc != nil && doc.find.all.on {return doc.find.all.rows > 0}
	return filter_list_owns(doc) && find_line_count(doc) > 0
}

// The selection exists, is current (no search restart since it was written), and
// the list is up to show it.
@(optimization_mode = "favor_size")
filter_sel_live :: #force_no_inline proc(doc: ^Document) -> bool {
	return filter_list_owns(doc) && doc.fsel.on && doc.fsel.gen == doc.filter_gen
}

// [lo, hi) of the live selection. `all` resolves at USE time, from the first
// listed row to the end of the document, so rows appended after Ctrl+A are in it.
@(optimization_mode = "favor_size")
filter_sel_range :: #force_no_inline proc(doc: ^Document) -> (lo, hi: int, ok: bool) {
	if !filter_sel_live(doc) {return}
	if doc.fsel.all {
		r, rok := filter_row_at(doc, 0)
		if !rok {return}
		return r.line_start, doc.pt.length, true
	}
	return min(doc.fsel.anchor, doc.fsel.caret), max(doc.fsel.anchor, doc.fsel.caret), true
}

// THE one writer of the filter caret. `extend` keeps the anchor (a stale or absent
// selection has no anchor worth keeping, so it starts fresh). Clears `all`, and
// clears the preview selection: one live selection per window (2026-08-02 rule).
filter_sel_set :: #force_no_inline proc(doc: ^Document, off: int, extend: bool) {
	if doc == nil {return}
	off := clamp(off, 0, doc.pt.length)
	live := filter_sel_live(doc)
	if live && doc.fsel.all {
		// Materialize `all` before a move extends from it.
		lo, hi, _ := filter_sel_range(doc)
		doc.fsel.anchor, doc.fsel.caret = lo, hi
	}
	if !extend || !live {doc.fsel.anchor = off}
	doc.fsel.goal = {}
	doc.fsel.caret = off
	doc.fsel.on, doc.fsel.all, doc.fsel.moved = true, false, true
	doc.fsel.gen = doc.filter_gen
	md_sel_clear(md_pdoc(doc))
}

filter_sel_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	doc.fsel = {}
}

// The selection the view SHOWS: the filter's while the list owns the view, the
// document's otherwise. doc_selection_rects reads this, never doc_sel_range, so the
// hidden document selection is not drawn over filter rows.
@(optimization_mode = "favor_size")
doc_view_sel_range :: #force_no_inline proc(doc: ^Document) -> (lo, hi: int) {
	if filter_list_owns(doc) {
		l, h, ok := filter_sel_range(doc)
		if !ok {return 0, 0}
		return l, h
	}
	return doc_sel_range(doc)
}

// The caret the view SHOWS. In the filter view, the filter caret and only with
// list focus; the document caret never (it is hidden, and drawing it on a filter
// row it happened to share was the hidden-caret leak). Outside, doc.cursor.
doc_view_caret :: proc(doc: ^Document) -> (off: int, show: bool) {
	if doc == nil {return 0, false}
	if doc_filtering(doc) {
		if filter_list_owns(doc) && doc.fsel.focus && filter_sel_live(doc) {return doc.fsel.caret, true}
		return 0, false
	}
	return doc.cursor, true
}

// --- the view accessors every COMMAND reads ----------------------
//
// While the filter list owns the view, the document's caret and selection are
// HIDDEN: they sit wherever they were when the filter engaged, and acting on them
// acts on text the user cannot see. doc_view_caret / doc_view_sel_range answer
// "what is drawn"; these answer "what a command acts on", and a command that
// reads doc.cursor or doc.anchor directly is a filter-view bug by construction --
// filter_cmd_class (commands.odin) is where each command is held to that.

// The caret a command acts on: the filter caret while the list owns the view
// (ok only when one exists -- no caret, nothing to act on), doc.cursor otherwise.
// Unlike doc_view_caret this does not care which part has the keys: a palette or
// menu command with the field focused still means the list's caret.
doc_view_point :: proc(doc: ^Document) -> (off: int, ok: bool) {
	if doc == nil {return 0, false}
	if filter_list_owns(doc) {return doc.fsel.caret, filter_sel_live(doc)}
	return doc.cursor, true
}

// The selected TEXT a command reads (Find's seed), capped at `cap` bytes; ok is
// false when there is no selection or it is longer. In the filter view this is
// the VISIBLE text -- filter_sel_text's rows joined -- never the raw bytes of
// [lo, hi), which would carry the hidden lines between the selected rows.
doc_view_sel_text :: proc(doc: ^Document, cap: int, allocator := context.temp_allocator) -> (s: string, ok: bool) {
	if doc == nil {return "", false}
	if filter_list_owns(doc) {
		t, res, _ := filter_sel_text(doc, cap, allocator)
		return t, res == .Ok && len(t) > 0
	}
	if !doc_has_sel(doc) {return "", false}
	lo, hi := doc_sel_range(doc)
	if hi - lo > cap {return "", false}
	buf := make([]u8, hi - lo, allocator)
	n := base.pt_read(&doc.pt, lo, buf)
	return string(buf[:n]), n > 0
}

// Ctrl+G / the palette's `:N` while the list owns the view. The line numbers the
// filter shows ARE the document's (the UI design: "Filter keeps original line
// numbers. That is the whole value of the feature"), so `:N` means document line
// N either way:
//   - listed: the filter caret goes there, the list keeps the view (no reason to
//     leave a view that already shows the line);
//   - not listed: leave the filter for the full document at that line, the way
//     Enter does (filter_jump_to) -- remembered, so Ctrl+L comes back.
// Outside the filter view it is doc_goto_line.
doc_view_goto_line :: proc(doc: ^Document, n: int) {
	if doc == nil {return}
	if doc.find.all.on { // the number is a line of this tab
		find_set_filter(doc, false)
		doc.find.all = {}
		find_give_text_keys(doc)
		doc.fsel.reveal = true
	}
	if !filter_list_owns(doc) {
		doc_goto_line(doc, n)
		return
	}
	p, known := doc_line_offset(doc, n)
	if !known {return}
	if ri, ok := filter_row_of(doc, p); ok && filter_row_holds(doc, ri, p) {
		filter_sel_set(doc, p, false)
		doc.fsel.focus = true
		doc.fsel.reveal = true
		return
	}
	filter_jump_to(doc, p)
}

// F2 / Shift+F2 in the filter view: the next (previous) bookmark on a LISTED line,
// after (before) the filter caret, wrapping; the filter caret moves there. Marks on
// hidden lines are skipped -- going to one would mean showing a line the filter
// hides. false when no listed line carries a mark.
filter_bookmark_cycle :: proc(doc: ^Document, back: bool) -> bool {
	if !filter_list_owns(doc) || len(doc.bookmarks) == 0 {return false}
	from := doc.fsel.caret if filter_sel_live(doc) else -1
	if back && from < 0 {from = max(int)}
	best, wrap := -1, -1
	for b in doc.bookmarks {
		if !filter_off_listed(doc, b) {continue}
		if back {
			if b < from {best = b} // ascending: the last one before `from`
			wrap = b // ...else the last listed mark overall
		} else {
			if b > from && best < 0 {best = b}
			if wrap < 0 {wrap = b}
		}
	}
	target := best if best >= 0 else wrap
	if target < 0 {return false}
	filter_sel_set(doc, target, false)
	doc.fsel.focus = true
	doc.fsel.reveal = true
	return true
}

// Keep the filter caret on screen: the update phase's filter branch of
// doc_ensure_cursor_visible (never called from the draw). Vertically by row
// index, landing a caret below the view on the last WHOLLY visible row; then
// horizontally, the same pan as the editor's.
filter_ensure_caret_visible :: proc(doc: ^Document, t: ^plat.Text, rows, drawn: int) {
	if !filter_sel_live(doc) {return}
	off := doc.fsel.caret
	ri, ok := filter_row_of(doc, off)
	if !ok {return}
	if doc_wraps(doc) {
		// By VISUAL rows (F7): the caret's sub-row within [top, top + drawn),
		// landing below the view on the last wholly visible row.
		// Screen positions (Filter_VPos), so a Gap row on screen counts as the
		// row it takes.
		cv := Filter_VPos{ri, filter_vrow_start(doc, t, off)}
		tv := filter_top_vpos(doc, t)
		if filter_vpos_less(cv, tv) {
			filter_set_top_vpos(doc, cv)
		} else {
			p, seen := tv, false
			for _ in 0 ..< max(1, drawn) {
				if p == cv {seen = true;break}
				np, more := filter_vpos_next(doc, t, p)
				if !more {break}
				p = np
			}
			if !seen {filter_set_top_vpos(doc, filter_vpos_back(doc, t, cv, max(1, rows) - 1))}
		}
		filter_clamp_top(doc, t, rows)
		return
	}
	if ri < doc.filter_top {
		doc.filter_top = ri
	} else if ri >= doc.filter_top + max(1, drawn) {
		doc.filter_top = ri - max(1, rows) + 1
	}
	doc.filter_top = clamp(doc.filter_top, 0, doc_filter_max_top(doc, rows))
	doc.filter_top_off = 0
	{
		r, _ := filter_row_at(doc, ri)
		end := base.pt_line_end_cap(&doc.pt, r.line_start, RENDER_LINE_CAP)
		if off <= end {
			ccol := line_cell_col(doc, t, r.line_start, off)
			vc := max(1, doc.view_cols)
			if ccol < doc.h_scroll {
				doc.h_scroll = ccol
			} else if ccol >= doc.h_scroll + vc {
				doc.h_scroll = ccol - vc + 1
			}
		}
	}
}

// What is under a point in the filter view, for a context menu to come (spec;
// exposed now, consumed later). Built from the same producers the draw and the
// press read -- doc_filter_line_at for the row, doc_pos_at for the byte,
// links_hit over links_layout for a link -- so a menu can only ever name what
// was drawn there. ok is false off the rows (banner, past the last row).
Filter_Target :: struct {
	ok:             bool,
	row:            Filter_Row, // kind, line start, real line number
	off:            int, // doc_pos_at's byte under the pointer
	in_sel:         bool, // inside the live filter selection
	sel_lo, sel_hi: int,
	link:           Link_Hit,
	has_link:       bool,
}

//
// THE PRESS READS THIS TOO (frame_filter_select), so the byte a click places the
// caret on and the byte a context menu would act on are one producer's answer.
// `off` is filled even when `ok` is false: a press below the last row still
// places, at that row's end (doc_pos_at's clamp, the editor's convention), while
// a menu asks `ok` and offers nothing there.
filter_target_at :: proc(doc: ^Document, t: ^plat.Text, mx, my, px, char_w: f32, rows: int) -> (tg: Filter_Target) {
	if !filter_list_owns(doc) {return}
	tg.off = doc_pos_at(doc, t, i32(mx), i32(my), px, char_w, rows)
	ls, ok := doc_filter_line_at(doc, t, my, px, rows)
	if !ok {return}
	ri, rok := filter_row_of(doc, ls)
	if !rok {return}
	tg.row, _ = filter_row_at(doc, ri)
	filter_target_sel(doc, &tg)
	tg.link, tg.has_link = links_hit(links_layout(doc, t, rows), px, char_w, mx, my)
	tg.ok = true
	return
}

// The same target at the filter caret (the Menu key / Shift+F10 path).
filter_target_caret :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int) -> (tg: Filter_Target) {
	if !filter_sel_live(doc) {return}
	ri, ok := filter_row_of(doc, doc.fsel.caret)
	if !ok {return}
	tg.row, _ = filter_row_at(doc, ri)
	tg.off = doc.fsel.caret
	filter_target_sel(doc, &tg)
	tg.ok = true
	return
}

@(private = "file")
filter_target_sel :: proc(doc: ^Document, tg: ^Filter_Target) {
	if lo, hi, ok := filter_sel_range(doc); ok && lo < hi {
		tg.sel_lo, tg.sel_hi = lo, hi
		tg.in_sel = tg.off >= lo && tg.off < hi
	}
}

// Is `off` on a LISTED line? Through the row model (filter_row_of, then
// filter_row_holds), so a Context row counts as listed the day one exists. Exact:
// the scan is the candidate row's own line, up to `off`.
filter_off_listed :: proc(doc: ^Document, off: int) -> bool {
	if doc == nil || off < 0 || off > doc.pt.length {return false}
	ri, ok := filter_row_of(doc, off)
	return ok && filter_row_holds(doc, ri, off)
}

// After the list changed under a live selection without a restart (an append
// trimmed and re-scanned the last line, or a held re-run replaced the list), the
// selection survives only if both its ends are still on listed lines. `all`
// resolves at use time and needs no check. Clears the selection, not the focus:
// the list still has the keys, the next arrow shows a caret again at the top row.
// Copy does not rely on this alone -- filter_sel_text walks listed rows only.
filter_sel_recheck :: proc(doc: ^Document) {
	if !doc.fsel.on || doc.fsel.all || doc.fsel.gen != doc.filter_gen {return}
	if filter_off_listed(doc, doc.fsel.anchor) && filter_off_listed(doc, doc.fsel.caret) {return}
	doc.fsel.on = false
	doc.fsel.anchor, doc.fsel.caret = 0, 0
}

// The view shows the LIST and not the document: the filter is on and there is a text
// to filter by. True with no line to list, too: a search that found nothing, has not
// found anything yet, or is a regex that does not compile shows an empty list with one
// line of text (filter_empty_text), never the whole file under words that say "no
// lines". So every reader of the rows must accept zero of them.
doc_filtering :: proc(doc: ^Document) -> bool {
	return doc.filter && (doc.find.all.on || find_line_count(doc) > 0 || (doc.find.active && find_asks(doc)))
}

// The line the filter view drew at client-space y, as a byte offset, if any.
//
// Walks the same visible_begin/visible_next walk the filter draw walks, so the
// row a press lands on is by construction the row the user sees: filter_top, the
// row height and the end of the list each keep their single definition and this
// asks them rather than repeating any of them. In the filter view `start` is already the byte
// offset of a line start -- which is exactly what the jump wants, so no row
// index is derived here and none can drift by one against the draw's.
//
// ok is false for a y above the first row, at or past the last row on screen, or
// on a drawn row past the end of the list. Deliberately unlike doc_pos_at,
// which CLAMPS a y off either end onto the nearest row: right for placing a
// caret, wrong here, where it would turn a press on the empty area below the
// last match into a jump to the last match.
doc_filter_line_at :: proc(doc: ^Document, t: ^plat.Text, my, px: f32, rows: int) -> (start: int, ok: bool) {
	if doc == nil || !doc_filtering(doc) {return 0, false}
	// row_rect_y(px, 0) is the top of the first row -- the same producer
	// row_at_y subtracts -- so a press on the filter banner, which sits in the
	// inset above it, is refused rather than truncating to row 0.
	if my < row_rect_y(px, 0) {return 0, false}
	target := row_at_y(px, my)
	if target >= rows {return 0, false}
	it := visible_begin(doc, t, rows)
	for {
		row, s, _, _, _, _, more := visible_next(&it)
		if !more {break}
		if row == target {return s, true}
	}
	return 0, false
}

visible_next :: proc(it: ^Visible_Iter) -> (row, start, end, vis_end: int, line_end, wrapped, ok: bool) {
	if it.done || it.r >= it.rows {return}
	d := it.doc
	if doc_filtering(d) {
		// Through the row model, never the search's lines directly. A
		// new listed line begins on the first row and after a row that ended its
		// line (`fresh`); with wrap, the rows between are its sub-rows (F7).
		if it.r == 0 || it.fresh {
			ri := d.filter_top if it.r == 0 else it.ri + 1
			frow, fok := filter_row_at(d, ri)
			if !fok {return}
			it.ri, it.kind, it.line_no, it.line_st = ri, frow.kind, frow.line_no, frow.line_start
			it.gap, it.hidden = frow.gap, frow.hidden
			// A Gap has no bytes: one row, never wrapped -- and its line start is the
			// NEXT row's, so asking whether that line wraps would read the next row.
			it.cur_wrap = frow.kind != .Gap && filter_line_wraps(d, frow.line_start)
			it.pos = filter_top_start(d, it.t) if it.r == 0 else frow.line_start
		}
		start = it.pos
		if it.kind == .Gap {
			// start = end = vis_end = the next row's line start, no byte read: a press on it resolves to the next row by construction.
			end, line_end = start, true
			it.fresh = true
		} else if it.cur_wrap {
			wrapped = true
			end, line_end = wrap_row_end(d, it.t, start, d.view_cols, it.line_st)
			it.fresh = line_end || end <= start
			it.pos = end
		} else {
			end = base.pt_line_end_cap(&d.pt, start, RENDER_LINE_CAP)
			line_end = true // a capped row: one per listed line
			it.fresh = true
		}
	} else {
		if it.pos > d.pt.length {return}
		start = it.pos
		// Decide wrap for this row's logical line. The first visible row (doc.top may
		// be mid-line) is located and classified; after that the decision is re-made
		// only when a fresh logical line begins, so a huge line's many capped rows
		// don't each re-scan.
		if it.r == 0 {
			it.cur_wrap, it.line_st = eff_wrap_at(d, it.t, start)
		} else if it.fresh {
			it.cur_wrap = line_wrap_decision(d, it.t, start)
			it.line_st = start // a fresh row IS its logical line's start
		}
		wrapped = it.cur_wrap
		if it.cur_wrap {
			end, line_end = wrap_row_end(d, it.t, start, d.view_cols, it.line_st)
			if line_end {
				it.fresh = true
				if end >= d.pt.length {it.done = true} else {it.pos = end + 1}
			} else {
				it.fresh = false // next visual row continues the same logical line
				it.pos = end
			}
		} else {
			end = base.pt_line_end_cap(&d.pt, start, RENDER_LINE_CAP)
			line_end = true
			// A fresh logical line follows only if this capped row ended at a real
			// newline; a synthetic cap boundary keeps us in the same (non-wrapping,
			// too-long) line, so we don't re-classify and don't start wrapping it.
			it.fresh = end >= d.pt.length || (end < d.pt.length && byte_at(d, end) == '\n')
			nxt, more := next_row_start_capped(d, start)
			if !more {it.done = true} else {it.pos = nxt}
		}
	}
	// One definition of the row's content end for every consumer: the draw, the
	// caret, the hit-test, the selection, the link scan and the h-scroll width.
	vis_end = base.pt_row_vis_end(&d.pt, start, end, line_end)
	row = it.r
	it.r += 1
	ok = true
	return
}

// Bytes between line-offset checkpoints, and the index worker's scan step.
//
// A BYTE stride, not the line stride the batch-18 plan sketched, and the swap is
// the whole reason the lookup below can promise anything. A checkpoint every N
// LINES bounds the lookup's scan in lines, which is not the unit the scan costs
// anything in: 4096 lines of a 100-byte-per-row CSV is 400 KB of byte scanning
// per call, and the first caller (the table view's row-number gutter) wants one
// call per visible row. A byte stride bounds the thing that is actually spent.
//
// It also makes the checkpoint array's size known before the scan starts --
// exactly len(content)/LINE_CKPT_STRIDE + 1 entries -- so it is allocated once on
// the main thread and never grows. That is what keeps the publish race trivial:
// a [dynamic] appended by the worker would reallocate and free the backing store
// under a reader mid-lookup, which no amount of ordering the COUNT fixes.
//
// Equal to the worker's scan chunk so a checkpoint costs no extra scanning: the
// worker already knows its running line total at each chunk boundary.
LINE_CKPT_STRIDE :: 64 * 1024
// Block k of a file source is stride k (base/source.odin): what lets a stride
// hash the index records verify a cache fill without extra bookkeeping.
#assert(base.SRC_BLOCK == LINE_CKPT_STRIDE)

// How far doc_line_no_at will scan forward from a checkpoint before refusing.
//
// While the checkpoints sit on the stride grid this is the same thing as the
// stride, and the guard in doc_line_no_at says so. Once the array has been
// repaired into document coordinates (Line_Index.ckpt_doc) it is NOT: an insert
// widens the gap between two surviving checkpoints by exactly the inserted
// length, and a delete that swallows whole strides removes the entries between
// them, so a large paste or a large cut can leave two neighbors arbitrarily far
// apart. The grid is what USED to make "bounded" true for free; with the grid
// gone the bound has to be stated, and this is it.
//
// Two strides rather than one, so an ordinary edit -- a typed character, a table
// cell rewritten, a pasted line -- never pushes a neighboring row over the edge
// and blanks it. Beyond this the answer is refused, which degrades a huge paste
// to a blank number for the rows near it rather than for the whole file. That is
// the trade the whole repair exists to make: bounded work per call, and a refusal
// that is narrow instead of total.
CKPT_SCAN_CAP :: 2 * LINE_CKPT_STRIDE

// One sparse offset->line checkpoint. `offset` is k*LINE_CKPT_STRIDE for entry k
// as the worker writes it -- deliberately NOT a line start, which is what bounds
// the scan: a checkpoint that had to land on a line start could not be placed at
// all inside a single 500 MB line, and the lookup would fall back to walking from
// byte 0.
//
// The grid property holds only until the array is repaired into document
// coordinates (Line_Index.ckpt_doc); after that the entries are still SORTED and
// still unique, but their offsets are wherever the edits left them. Anything that
// derived an index from an offset by division has to become a search -- see
// ckpt_at_or_below.
Line_Ckpt :: struct {
	offset:  int, // byte offset in `content` this checkpoint describes
	line_no: int, // 0-based line number containing `offset` (= newlines before it)
}

// Background job that counts total lines over the immutable original bytes (no
// race with edits, which only touch the add arena). The status bar shows this
// plus nl_delta (net newlines from edits). Published via atomics.
Line_Index :: struct {
	// The original the worker scans: doc.pt.src, by value. Private memory is
	// scanned in place; a file source is copied through src_read in stream mode
	// (index_worker).
	src:        base.Source,
	line_count: int, // atomic
	eols:       base.Eol_Kinds, // atomic (eol_note): the kinds of line break met so far
	indexed:    int, // atomic (bytes scanned, for progress)
	total:      int, // == src.len
	done:       bool, // atomic
	cancel:     bool, // atomic
	fault:      bool, // atomic: a read came back short (the original changed underneath)
	th:         ^thread.Thread,
	// The file source the worker reads, so it can register as a job (a sliced
	// hold) and, once the line count is published, hash every stride of it into
	// the source (index_worker's second pass); nil for a memory original.
	fsrc:       ^plat.File_Source,
	// The hash pass (atomics). `hashing` is true from the worker's start until
	// the pass has published every stride or stopped; `hashed` once every stride
	// is published. doc_hashes_pending reads them: a growth waits for the pass
	// rather than reloading a log whose hashes are still coming.
	hashing:    bool,
	hashed:     bool,

	// Sparse offset->line checkpoints over `content`, for doc_line_no_at.
	//
	// Sized and allocated by doc_index_start BEFORE the worker exists, and never
	// resized while it runs, so the base pointer is stable for the whole scan and
	// a reader can index it without a lock. The worker owns entries [0, ckpt_n)
	// exclusively while it writes them and publishes each one by storing the new
	// count -- see index_worker for why that order is the correct one.
	ckpts:      []Line_Ckpt,
	ckpt_n:     int, // atomic: entries fully written; a reader must not look past this

	// Lowest DOCUMENT offset any edit has touched since this index was built,
	// max(int) for an untouched buffer. Main thread only (every writer and the
	// only reader are on it), so no atomic.
	//
	// The index scans `original`; edits live in the add arena. Below this offset
	// document bytes and original bytes are still the same bytes, so a line number
	// derived from the index is exact; at or above it the two have diverged and
	// doc_line_no_at refuses rather than answering off stale offsets. A floor
	// rather than a plain "has been edited" bit because the case that matters --
	// a log growing at its tail, or a table cell edited on screen -- moves only
	// the end of the buffer, and blanking every row number for it would be a
	// self-inflicted regression.
	//
	// Still maintained exactly as before even when ckpt_doc is true and nothing
	// reads it, because doc_index_start can throw the repaired array away and
	// re-scan `content` at any time. The moment it does, the surviving state has to
	// be able to say where the document and the original diverge, and this is the
	// only field that knows.
	edit_floor: int,

	// True once this array has been taken over by the main thread and is being
	// maintained in DOCUMENT coordinates rather than `content`'s.
	//
	// This is the fix for "editing one cell blanks every row number below it, and
	// saving does not bring them back". The worker scans `content`, the immutable
	// original, so its checkpoints are in the ORIGINAL's coordinate space; the
	// lookup is asked in DOCUMENT offsets. Those two spaces coincide only while
	// the document is unedited, which is precisely what edit_floor detects -- and
	// a save writes the buffer to disk without touching either the piece tree or
	// `content`, so it reconciles nothing and the floor stays where the edit put
	// it. Only a reopen ever cleared it.
	//
	// So instead of detecting the divergence, remove it: once the worker is done
	// the array is stable and main-thread-owned, and every subsequent edit shifts
	// the entries above it (ckpt_repair). From then on the array IS in document
	// coordinates and edit_floor is not consulted at all.
	//
	// It is a one-way promotion, taken in pt_edit_replace at the first edit that
	// finds a finished index and an untouched buffer. It can never be taken later:
	// an edit made WHILE the worker was still scanning shifted document offsets
	// under an array that was concurrently being written in original coordinates,
	// and nothing recorded what to shift by. That case keeps the old edit_floor
	// gate, which is the honest answer for it -- see doc_line_no_at.
	//
	// Reset by doc_index_start (the array it describes is about to be freed and
	// re-scanned in `content` coordinates) and carried on the undo Snapshot, since
	// undo/redo replace the whole piece tree without going through any edit path.
	ckpt_doc:   bool,
}

// What produced an edit. Used to decide whether the next one continues it (so a
// typing run is one undo step, not one per character) and to label the entry in
// the history list.
Edit_Kind :: enum u8 {
	None,
	Type, // consecutive character inserts
	Delete,
	Paste,
	Replace, // find & replace
	Newline,
}

// One key, held or pressed again: what a step of the history can grow by. An edit
// goes on with the newest step when it is of the same run, at the place the last one
// left the caret, with no selection. So a step ends where the key or the direction
// changes, where the caret moves (also when it comes back), at a selection, and at a
// save, an undo or any other command. No pause ends one: Notepad, VS Code and Sublime
// Text have no such rule either.
//
// A deleted line break starts a step, as in VS Code: a Backspace held over ten lines
// is undone line by line. Breaks right after each other are one step.
Edit_Run :: enum u8 {
	None, // a step of its own
	Type,
	Newline,
	Back, // Backspace
	Forward, // Delete
	// The same four at several carets (carets.odin). A run with one caret does not go on with
	// one of these, nor the other way round: undo has to bring the right carets back.
	Many_Type,
	Many_Newline,
	Many_Back,
	Many_Forward,
}

// THE LIMITS OF ONE TAB'S HISTORY. The oldest step goes when there are more than
// UNDO_MAX, or when all of them together take more than UNDO_BYTES_MAX.
//
// A step is a copy of the piece tree, of the bookmarks and of the line checkpoints. In
// a text typed from the start, that is a few hundred bytes, and UNDO_MAX is the limit.
// Every edit at a place of its own adds two nodes to the tree, and so to every later
// copy: about 2,500 such edits fill UNDO_BYTES_MAX. The checkpoints follow the size of
// the FILE (0.024 % of it for each step): 1,000 steps in a 1 GB log.
//
// After a Replace All in many places every step is large (47,000 places: 7.5 MB), and
// the byte limit alone would keep fewer steps than a person expects to have. So the
// newest UNDO_KEEP stay past it, unless the PC is short of memory (memory_short).
UNDO_MAX :: 10_000
UNDO_BYTES_MAX :: 256 * 1024 * 1024
UNDO_KEEP :: 200

// THE TEXT THAT ONLY THE HISTORY NEEDS has a limit of its own. A step that wrote much new text
// (a Replace All in many places, a large paste, another line ending) keeps it for as long as
// it can be undone or redone, and the bytes above do not count it: a Replace All in a file of
// 80 MB kept 80 MB each time, twelve of them 1 GB, and nothing ever ended that. Past this many
// bytes the oldest steps go (history_trim_text), a quarter of it when memory is short.
//
// The newest step stays, whatever it takes, and so does the newest one that holds such text,
// while there is memory: the last Replace All can be undone, also after some typing.
UNDO_TEXT_MAX :: 1024 * 1024 * 1024
// One tree node on the heap, as measured (undomemtest).
UNDO_NODE_BYTES :: 80

when NEWTPAD_TESTS {
	undo_max := UNDO_MAX
	undo_bytes_max := UNDO_BYTES_MAX
	undo_text_max := UNDO_TEXT_MAX
} else {
	undo_max :: UNDO_MAX
	undo_bytes_max :: UNDO_BYTES_MAX
	undo_text_max :: UNDO_TEXT_MAX
}

Snapshot :: struct {
	root:      ^base.Node, // cloned piece tree
	length:    int,
	cursor:    int,
	anchor:    int,
	nl_delta:  int,
	// The bookmark set belonging to this state, cloned. Owned by the snapshot
	// exactly like `root` is, and freed wherever `root` is freed.
	//
	// A snapshot rather than a replay: undo restores a whole tree (pt_restore),
	// so there is no edit to run the shift rules backwards against, and the
	// shift rules are lossy in one direction anyway -- a delete DROPS the
	// bookmarks it spanned, and nothing in the forward direction remembers what
	// they were. Carrying the set is what makes undo restore them.
	bookmarks: []int,
	// The line-offset checkpoints belonging to this state, cloned, and whether
	// they were in document coordinates when it was taken. Owned by the snapshot
	// exactly like `root` and `bookmarks` are, and freed wherever they are.
	//
	// Here for the same reason the bookmarks are, one level worse. Undo and redo
	// restore a whole piece tree through pt_restore and do NOT go through
	// pt_edit_replace, so ckpt_repair never sees them: without this the array
	// would go on describing a buffer that no longer exists, and doc_line_no_at
	// would answer from it with `exact = true`. That is not a blank row number,
	// it is a confident wrong one -- the project notes Shape A, and the worst
	// available outcome for a procedure whose second result exists to prevent
	// exactly that.
	//
	// A snapshot rather than a replay, and here there is no choice about it: the
	// repair DESTROYS the checkpoints a delete swallowed, so the forward rules are
	// lossy and cannot be run backwards. Cloned only when ckpt_doc is set, which
	// also means only when the worker has finished -- while it is still scanning
	// the array is being written by another thread and is not ours to copy.
	//
	// Cost: 16 bytes per 64 KB of ORIGINAL content, per undo entry (UNDO_MAX).
	ckpts:     []Line_Ckpt,
	ckpt_doc:  bool,
	kind:      Edit_Kind, // the edit that PRODUCED this state (.None = as opened)
	count:     int, // characters/edits involved, for the label
	cell:      [2]int, // Document.state_cell of that edit
	// The line-ending mode (Document.eol) belongs to the text: with the mode of a
	// later state, Enter would write the other kind of break into this one. The
	// encoding and the BOM do not: they say how the file is written.
	eol:       base.Line_Ending,
	eol_one:   bool, // Document.eol_one, for the same reason
	bytes:     int, // what all of this takes (Document.hist_bytes)
	state_id:  u64, // the number of this state (Document.state_id)
	// How many of Document.absorbed this text holds. The ones after are put at its
	// end when an undo, a redo or a jump ends on it.
	absorbed_n: int,
	// The other carets of this state (Document.more), owned as the bookmarks are.
	carets:     []Caret,
	caret_nr:   i32,
}

// "The file holds no state of this document": text rebuilt from a backup, the
// crash journal, the Recovered folder or another window (doc_from_content_into).
// No state is ever given this number.
STATE_NONE :: max(u64)

// WOULD CLOSING THIS TAB LOSE TEXT? The one answer, for everything that asks it:
// the close question, the backup, the crash journal, a tear-off, an update's
// restart, the "Not saved" mark. Not `modified` alone: when another program deleted
// or moved the file, an unedited tab may hold the last copy of its text.
//
// Except an empty text, and the text of a large file that is not here
// (doc_text_here): that went with the file. There is nothing here to keep.
//
// "Empty" is asked of the text the FILE held (saved_len), never of the text now. For
// an unmodified document they are the same, except in the middle of an undo: the
// filter then keeps the text before the undo, and the one in place may be empty.
//
// `modified` stays the answer to "did the user change the text?": the pin, the
// merge of another program's change, a reload's confirmation.
//
// Contextless and without a lock or an allocation: the crash filter calls it.
doc_unsaved :: proc "contextless" (d: ^Document) -> bool {
	if d.modified {return true}
	return d.disk_gone && d.saved_len > 0 && doc_text_here(d)
}

// Is the text in Newtpad's own hands? Not for a large file that is read in blocks
// (Document.fsrc) until its original is secured in the spool: another program that
// replaces, rewrites or deletes the file takes the text with it.
doc_text_here :: proc "contextless" (d: ^Document) -> bool {
	return d.fsrc == nil || plat.file_source_pinned(d.fsrc)
}

// Every tab is a text document. Settings and Font were tabs (kinds of their own)
// until Hearth batch 8 made them the Settings sheet, a modal overlay
// (settings_sheet.odin); the kind is kept, with one member, so the ~100
// `doc.kind != .Text` guards still compile. Removing the field and those
// guards is owed cleanup.
Tab_Kind :: enum u8 {
	Text,
}

Document :: struct {
	kind:       Tab_Kind,
	fv:         plat.File_View,
	original:   []u8,
	owned_orig: bool,
	enc:        base.Encoding,
	pt:         base.Piece_Table,
	path:       string, // "" for an unnamed scratch buffer
	path_owned: bool, // doc.path is heap-owned (freed on close/re-save)
	// The file is not read yet (tab_later.odin): the text is empty, and says nothing.
	later:      ^Later_Job,
	had_bom:    bool, // whether the file opened with a BOM (preserved on save)
	// WHAT THE FILE HOLDS THAT IS NO TEXT (encoding.odin, base). Bytes that are not
	// UTF-8 and unpaired surrogates are in the text as they are; how many there were at
	// the open is only for the note (damaged_open_text). `damaged_least`: at least that
	// many, because a large file is only sampled.
	damaged:       int,
	damaged_least: bool,
	// The last byte of a UTF-16 file with an odd number of them: half a unit, which no
	// text can hold. A save as UTF-16 writes it at the end again. A tab built from kept
	// text does not know it, and asks its file before the first save (doc_form_settle).
	odd:           bool,
	odd_byte:      u8,
	form_unknown:   bool,
	// What Enter and a paste write: the kind in the first 4 KB of the file, until a command
	// changes it. A save writes every line break as it is. doc_eol_shown is what the file has.
	eol:        base.Line_Ending,
	eol_one:    bool, // a command made every line break `eol`, whatever the file had
	top:        int, // byte offset of the top visible (visual) row
	cursor:     int, // caret byte offset
	anchor:     int, // other end of the selection (== cursor when none)
	more:       Carets, // the other carets, when there are several (carets.odin)
	// --- rectangular (column) selection ---
	// Four integers, not a byte range: a rectangle is a (row, cell column)
	// region and cannot be expressed as cursor/anchor offsets.
	//
	// The vertical coordinate is the BYTE OFFSET of the row's own first byte,
	// not a line NUMBER. Newtpad has no line index, so a line number is not a
	// cheap coordinate here: turning one back into an offset means walking from
	// byte 0, which costs O(depth in the file) and has to be paid again by
	// every consumer. Storing the offset the caret already had (pt_line_start_cap
	// hands it over on the way to computing the cell column) makes every
	// consumer's cost proportional to the RECTANGLE, never to how far into the
	// file it sits. Rows are LOGICAL line starts, never visual rows -- column
	// select requires word wrap off (see the design doc's wrap fork), and
	// turning wrap on clears the block rather than silently changing what the
	// rectangle means.
	//
	// Cells, not bytes and not codepoints, on the horizontal axis: the renderer
	// is a monospace cell grid (plat.text_cell_width classifies a rune as 0, 1
	// or 2 cells), so a tab or a CJK character makes a row's byte range differ
	// from its cell range. Every conversion goes through block_row_range and
	// nowhere else.
	block:                   bool,
	block_anchor_line_start: int,
	block_anchor_cell:       int,
	block_cursor_line_start: int,
	block_cursor_cell:       int,
	wrap:       bool, // word-wrap this document at view_cols
	// Field wrap (fields.odin, the project notes): rows also break at a log line's
	// field boundaries. Implies wrapping (doc_wraps); `wrap` keeps the user's
	// word-wrap choice underneath so turning field wrap off returns to it.
	field_wrap:  bool,
	// (The split cache is g_field_cache in fields.odin, NOT a field here: 64
	// inline entries made Document ~11 KB bigger, and every by-value Document
	// copy grew with it -- 320 KB of release .text, an earlier change.)
	field_src:   Field_Source, // where the splits come from (fields.odin); lazy
	// Read-only table view of a CSV/TSV (see table.odin), toggled per document.
	table:       bool,
	table_delim: u8, // ',' or '\t'; chosen when the view is turned on
	// The first line is DATA, not column titles.
	//
	// Zero-is-init means false -- "there is a header" -- which is what every CSV
	// this app has ever opened was assumed to be, and is right for most of them.
	// It is the exception that had no way to be expressed: a headerless file showed
	// its first row of real data in the sticky band, where it could not be edited,
	// sorted, found or counted, which is the design's "silently dropping data in a data
	// viewer is the worst possible failure" happening to exactly one row.
	//
	// Three producers branch on it and NOTHING else may: table_first_data_row (where
	// the data starts), table_header_fields (what the band says) and table_row_count
	// (how many rows there are). Every other consumer in the grid already resolves
	// through one of those three, which is the property that made this a small change
	// rather than a sweep -- see their comments.
	//
	// Set from the session, then a family default, then table_detect_headerless, in
	// that order (table_headerless_resolve). Changing it CHANGES THE ROW SET, so
	// every caller that writes it must clear the sort: a permutation built when line
	// 0 was a header resolves every visible row to the line above the one now drawn,
	// and the cell editor writes through that resolution.
	table_headerless: bool,
	// The column filter (see Table_Filter). Beside the sort rather than inside it
	// because the two compose: the filter decides WHICH rows, the sort decides
	// their order, and one row set has one owner for each question.
	table_filter: Table_Filter,
	// The person's answer, or Auto when nobody has given one. Distinct from the
	// resolved bool above for the reason Table_Header_Mode's own comment gives: the
	// answer is what persists and teaches a default, the bool is what the grid
	// reads every frame. table_headerless_resolve is the only thing that turns one
	// into the other.
	table_header_mode: Table_Header_Mode,
	// The grid's horizontal scroll, in PIXELS from the left edge of the first
	// column -- the same kind of number doc.h_scroll is for the text view, which
	// is why the name says its unit out loud.
	//
	// It was `table_col`, a COLUMN INDEX, until 2026-07-31. That made the grid the
	// one surface in the app that panned in a different unit from every other, so
	// a drag moved by a whole column at a time -- a jump of wildly varying size
	// once columns were laid out at their content width -- and the scrollbar's
	// thumb sized itself from a column COUNT while positioning itself from a
	// column INDEX, so it changed size as it moved. The owner, live use, v0.34.1:
	// *"it's like it's trying to snap to two different things."* Renamed rather
	// than repurposed, deliberately: every consumer of the old field had to be
	// visited (table_cols_layout and everything downstream of it resolves a pixel
	// to a byte range that table_edit_commit WRITES), and a field that kept its
	// name while changing its meaning is the one shape that lets a consumer be
	// missed silently.
	//
	// The row-number gutter is NOT part of this axis -- it is sticky, so the
	// pannable width is table_view_w, not table_right.
	table_hscroll_px: int,
	table_cols:   int, // column count seen this frame (set by table_draw)
	// The (char_w, px) the widths were last fitted at. The header's sort marks
	// reserve PIXELS, so the cells they take depend on both; table_draw refits
	// when either moves (zoom, a monitor change). {0,0}: fitted without metrics.
	table_widths_at: [2]f32,
	table_widths: [dynamic]int, // per-column cell widths, computed once from a
	// sample when the view opens — so columns don't shift as different rows scroll
	// into view.
	// Per-column alignment (the UI design: numeric and date columns right-align),
	// decided from the SAME sample pass as the widths. Always the same length as
	// table_widths — table_compute_widths writes both and nothing else appends to
	// either, which is what lets table_cols_layout index them together.
	table_align:  [dynamic]Table_Align,
	table_numbers: [dynamic]bool, // ...and whether those cells are all numbers (a date is none)
	// The digits that the largest row number has, and the width of the numbers' column with
	// them (table_num_settle); 0 before the first frame.
	table_num_digits: int,
	table_num_w:      f32,
	// Widths the USER set by dragging a header edge, in cells; 0
	// means "not set, use the sample". Separate from table_widths because that
	// array is CLEARED to force a refit after every cell edit, so a manual width
	// stored only there would snap back the next time any cell was edited.
	// table_compute_widths reapplies these at the end of its pass, and
	// table_col_fit (double-click) clears one entry to hand the column back to
	// the sample. May be shorter than table_widths; index it defensively.
	table_user_w: [dynamic]int,
	// In-cell editing (table view). While editing, keystrokes go to table_edit_buf,
	// not the document; on commit the source field range [s,e) is replaced.
	table_editing:     bool,
	table_edit_s:      int, // source byte range of the field being edited
	table_edit_e:      int,
	table_edit_row:    int, // visual row / column of the cell, for rendering
	table_edit_col:    int,
	table_edit_buf:    [dynamic]u8,
	table_edit_caret:  int, // byte offset within table_edit_buf
	table_edit_typed:  int, // Field_State.typed
	// The value table_edit_buf was opened with. table_edit_commit compares the two
	// and writes nothing when they match: a click and a click-away is a read, not
	// an edit.
	table_edit_orig:   [dynamic]u8,
	// The byte offset of the LINE table_edit_row named when the edit began. The
	// two coordinates above are in different spaces -- table_edit_row is a
	// VISIBLE row index and table_edit_s/e are ABSOLUTE byte offsets -- so a
	// scroll silently breaks the correspondence between them: the box and the
	// caret stay drawn at row N while [s,e) still names the line that USED to be
	// row N, and Enter then writes into a row the user is not looking at.
	// table_edit_anchored (table.odin) is the one check that keeps them together,
	// and this is what it compares against.
	table_edit_line:   int,
	// The BYTES of that line, capped at RENDER_LINE_CAP, copied at edit start.
	// The offset above answers "has the VIEW moved"; this answers "are the bytes
	// under [s,e) still the bytes the user was looking at", which is a different
	// question and the one a buffer REWRITE breaks. A permutation of equal-length
	// lines (a sort of a fixed-width export: zero-padded ids, ISO dates, fixed
	// status codes) leaves the r-th line starting at the same offset, so the
	// offset compare alone reads a sort as "nothing moved" while [s,e) has come
	// to span a different row's field. See table_edit_line_intact (table.odin).
	table_edit_snap:   [dynamic]u8,
	cell_out:          Cell_Out, // the open cell's text for the backup and the crash journal
	table_edit_pad:    int, // separators in front of the value: a cell that a short row does not have
	table_edit_quote:  bool, // ...and such a cell's quotes: those of the one before it
	table_edit_below:  bool, // it is in the empty row after the last one
	table_edit_new:    bool, // ...or was, until table_edit_flush made it a row
	table_edit_flushed:   int, // undo steps that table_edit_flush made of this edit...
	table_edit_flush_rev: u64, // ...and the revision after the last of them
	table_edit_sel:    int, // the other end of the selection in the text, counted from the caret
	table_cur:         Table_Cur, // the current cell (table_cell.odin)
	// Which rows begin INSIDE a multi-line quoted record -- a quote opened on an
	// earlier line -- carried from byte 0 and cached (table.odin, Table_Quote_Scan).
	// The cell editor refuses those rows. Kept honest across writes by the same
	// three hooks the sort uses: pt_edit_replace pulls it back to the write,
	// apply_snapshot and doc_index_start drop it.
	table_q:           Table_Quote_Scan,
	// The design's view-only sort (table.odin). A permutation over the data rows; the
	// bytes never move and cell editing keeps working through it. Everything
	// about its lifetime is in Table_Sort's own comment -- including the two
	// places outside table.odin that must touch it (pt_edit_replace shifts its
	// offsets across an edit, doc_index_start and apply_snapshot drop it when the
	// buffer is replaced wholesale), because an offset table that outlives the
	// bytes it describes is a write to the wrong row.
	table_sort:        Table_Sort,
	// Markdown view (see markdown.odin): Off / Preview (full) / Split (editor +
	// live preview).
	md_mode:     Md_Mode,
	// The HTML reader (html_view.odin, HTML reader spec). `html` is on the REAL
	// tab: the hidden shadow Document the preview draws, and its generation. Freed
	// by doc_close (html_view_free), the one free site. `html_out` is set ONLY on a
	// shadow: the converter's side tables, owned by the shadow and freed with it. It
	// is the gate of every hook in markdown*.odin -- every Markdown document has it
	// nil, and runs today's code.
	html:        ^Html_View,
	html_out:    ^base.Html_Out,
	// The view that a session of a version with the HTML view gave this tab, when this build
	// has none (html_switch.odin). Never used, only stored again (doc_md_stored).
	md_kept:     Md_Mode,
	// The preview pane's own scroll position, in PIXELS.
	//
	// doc.top stays the EDITOR's and is untouched by this: the editor pane keeps
	// the row grid, the byte anchor and its own scrollbar. The preview does not,
	// because it has no grid to anchor to -- a blank run is one zero-height block,
	// so a preview screen covers about three times the source an editor screen
	// does, and sharing one byte offset made the last stretch of the preview's
	// scroll travel show nothing new (2b's measurement: bottom=194 against the
	// editor's ceiling).
	//
	// Kept in step with doc.top by md_sync_top, which records the doc.top the
	// preview last mirrored: they differ => the editor moved => the preview
	// re-anchors by BLOCK (9.4). Not persisted -- see session.odin's format
	// comment: a session records doc.top, and the preview is derived from it on
	// restore, so there is no format change and no saved position to lose.
	md_top:      Md_Anchor,
	// The preview's selection. Separate from `cursor`/`anchor`
	// because the preview has neither: it is a read-only rendered view, and its
	// positions name rendered spans rather than source bytes (see Md_Pos).
	//
	// Only ONE of the two selections in the window is ever live -- taking a
	// preview selection clears the editor's and vice versa (the owner's call,
	// 2026-08-02). That is why this can be plain state rather than needing a
	// focus model: whichever one is on is the one Ctrl+C copies.
	md_sel_a:    Md_Pos,
	md_sel_b:    Md_Pos,
	md_sel_on:   bool,
	md_sel_drag: bool, // a press is down and extending md_sel_b
	md_sync_top: int,
	// md_max_anchor's answer and the key it was computed under. See Md_Max_Key:
	// a scroll moves no term of the key, which is the case that has to be free.
	md_max:      Md_Anchor,
	md_max_key:  Md_Max_Key,
	// md_scroll_frac's DENOMINATOR -- md_scroll_scalar at md_max -- under the same
	// key. Cached with the anchor rather than recomputed from it because deriving
	// the scalar costs a walk of its own, and the fraction is asked for once per
	// frame by the scrollbar. See md_scroll_frac.
	md_max_scalar: f32,
	// One block's slot height and extent: md_slot_at's answer, warmed by whichever
	// pass last walked that block. See Md_Slot_Key and md_pass -- the point is that
	// the walk the DRAW makes is the one the scrollbar's fraction then reads,
	// instead of the fraction making a second walk over the same blocks inside
	// render_frame.
	md_slot_key:  Md_Slot_Key,
	md_slot_next: int,
	md_slot_h:    f32,
	// Per-block column measure (markdown.odin). Four slots, not one, so two table
	// blocks on screen at once don't thrash a single slot every frame; no
	// allocation, so nothing to free on doc close.
	md_table:      [MD_TABLE_SLOTS]Md_Table_Cache,
	md_table_next: int, // round-robin replacement cursor
	// Remembered md_para_bounds answers, keyed by BYTE WINDOW (markdown.odin).
	// Same shape and same reasoning as md_table above -- fixed array, no
	// allocation, nothing to free on doc close -- and keyed on doc.revision for
	// the same reason. See md_para_run for why a window rather than a byte.
	md_para:      [MD_PARA_SLOTS]Md_Para_Cache,
	md_para_next: int, // round-robin replacement cursor
	// Remembered container-context seeds per walk entry (markdown_containers.odin,
	// md_ctx_seed_cached). Same shape as md_para: fixed, keyed on doc.revision.
	md_seed:      [MD_SEED_SLOTS]Md_Seed_Cache,
	md_seed_next: int,
	// Folded-callout view state (markdown_containers.odin, md_fold_toggle): title
	// offsets + 1 the user flipped, valid while md_fold_epoch == offset_epoch; and
	// the walk's memo of where each collapsed body ends.
	md_fold_flips:     [MD_FOLD_FLIPS]int,
	md_fold_epoch:     u64,
	md_fold_skip:      [MD_FOLD_SKIP_SLOTS]Md_Fold_Skip,
	md_fold_skip_next: int,
	// Per-block laid-out glyph positions (the UI design 9.1's layout cache). Keyed on
	// the block's start byte and its own source text -- see MD_LAYOUT_SLOTS.
	//
	// A SLICE, allocated lazily on the first preview pass, not a fixed array
	// like md_table above it. Md_Layout is ~300 bytes and there are 256 slots
	// (MD_LAYOUT_SLOTS) -- doubled since batch 17's pixel anchor, see that
	// constant's comment -- so inline it would put ~75 KB into every Document.
	// The argument holds a fortiori now that the slot count is bigger; only
	// the numbers below moved. And a Document is created BY VALUE in several
	// places (doc_from_content returns one; test_mode_dispatch holds them as
	// locals in an already-enormous frame).
	// Measured: making it inline turned every headless mode into an immediate
	// STATUS_STACK_OVERFLOW (0xC00000FD), including modes that never open a
	// document, which is the third time this frame has done that. Freed
	// explicitly by md_layout_reset, which doc_close calls.
	md_layout: []Md_Layout,
	view_cols:  int, // usable content width in cells (set per frame when wrapping)
	snap_cols:  int, // the view_cols doc.top was last anchored on (doc_reanchor_view)
	view_rows:  int, // visible row count (set per frame; filter scrolling clamps to it)
	h_scroll:   int, // horizontal scroll offset in cells (non-wrap only; 0 otherwise)
	// High-water mark for doc_update_max_hscroll: the widest line MEASURED
	// since max_cells_rev (below) was last set, not the widest currently on
	// screen. See that proc's comment for the scan that raises it.
	//
	// The two whole-buffer-replacement paths both bump doc.revision, so the
	// revision check below covers them for free: doc_reload_forced (an actual
	// reload/reopen-as swap in different file content) replaces the WHOLE
	// Document struct (`doc^ = fresh`), so a reloaded document's mark is zero
	// regardless; doc_set_line_ending rewrites the whole buffer in place but
	// only touches line-TERMINATOR bytes -- line_cell_col never measures past a
	// line's content into its terminator -- so no line's measured width
	// actually changes even though revision moves.
	//
	// ORDINARY EDITING (fixed 2026-07-29): this used to survive every edit,
	// keyed on nothing. Delete the file's longest line through doc_replace_sel
	// (or any other edit path) and the mark stayed at the deleted line's width
	// for the rest of the session -- measured, a 400-cell line plus 50 short
	// ones gave doc_max_hscroll = 323, and it was still 323 after the long
	// line was gone, offering pan into content that no longer existed. Now
	// keyed on max_cells_rev: an edit bumps doc.revision (push_undo does, and
	// every edit path routes through it), and doc_update_max_hscroll drops the
	// mark back to 0 the next time it runs, letting it re-grow from whatever
	// is on screen. A mere SCROLL does not bump doc.revision, so the mark
	// still survives that -- the property the owner chose the high-water design
	// for in the first place (2026-07-28): a background full-document rescan
	// on every edit would defeat the point of not doing one on every scroll.
	max_cells_seen: int,
	// doc.revision the mark above was last measured against. See the field
	// comment; read and written only by doc_update_max_hscroll.
	max_cells_rev: u64,
	status_cursor: int, // cursor pos the cached status line was computed for
	status_line:   int, // 1-based line of the cursor (0 = unknown)
	// The cache above holds only an EXACT answer, keyed on the caret and on
	// offset_epoch (any write that can move a byte under an offset). An estimate
	// is recomputed every call, so it turns exact the frame the index passes it.
	status_epoch:  u64,
	status_exact:  bool,
	// The same cache for the SELECTION's line span (doc_sel_line_count). The bar is
	// produced by the draw every frame and by the hit-test on a press, and the scan
	// behind it is capped rather than free -- see SEL_LINE_CAP.
	// One walk fills both numbers (doc_sel_measure). Keyed on the range, the
	// length and offset_epoch: a same-length Replace All or an undo that restores
	// both endpoints moves no endpoint and no length, but bumps the epoch.
	sel_lines_lo:    int,
	sel_lines_hi:    int, // past the cap, lo + SEL_LINE_CAP + 1: the count then reads only the first cap bytes
	sel_lines_len:   int, // pt.length the count was taken at; an edit invalidates it
	sel_lines_epoch: u64,
	sel_lines_valid: bool,
	sel_lines:       int, // 0 = beyond the cap
	sel_chars:       int, // characters, line breaks counting none; past the cap, those of the first SEL_LINE_CAP bytes
	// Same for the column, which was neither cached nor capped and cost an
	// uncapped backward scan per frame. Keyed on length too, so an edit that
	// leaves the caret where it is still invalidates.
	status_col_cursor: int,
	status_col_len:    int,
	status_col:        int, // 1-based column (0 = beyond the cap / unknown)
	status_col_valid:  bool,
	goal:              Goal_Col, // the column that Up, Down and the page keys keep
	// The text is not what the file holds. Set by every edit, cleared by a save and
	// a load, and computed by doc_modified_settle when the document moves to a state
	// it was in before (undo, redo, a history jump). Read by about 40 places, one of
	// them the crash filter. "Would closing lose text?" is NOT this: doc_unsaved.
	modified:   bool,
	// EVERY CONTENT STATE HAS A NUMBER, AND NO NUMBER IS USED TWICE. `state_id` is
	// the text now, `state_last` the highest number given, `saved_id` the state the
	// file holds (STATE_NONE: none). An undo or a redo brings a state back with its
	// number (Snapshot.state_id), so `state_id == saved_id` says that the text is
	// the file's, whatever happened between. A place in the undo list could not say
	// it: the list is trimmed (history_trim), a redo is lost to a new edit, and one entry
	// stands for a whole typing run. A number given twice would be a false "saved",
	// which loses text; a number too many is only a false "unsaved".
	//
	// Zero is a freshly loaded document: state 0, and the file holds state 0.
	state_id:   u64,
	state_last: u64,
	saved_id:   u64,
	// How that state was read or written. The same text in another encoding, or
	// with a BOM more or less, is other bytes.
	saved_enc:  base.Encoding,
	// A save put U+FFFD in place of half pairs (doc_halves_replace). An undo brings them back,
	// and the next save asks again.
	halves_out: bool,
	saved_bom:  bool,
	saved_len:  int, // and how long that text is; an unmodified document's own length
	// The bytes of every append absorbed from the file (doc_absorb_append), in
	// order, where they lie in the add arena. They belong to another program: an
	// undo restores the user's older text and puts back what that text is missing
	// (absorbed_put_back). Emptied by a reload, with the undo history.
	absorbed:   [dynamic]base.Span,
	// How many of them the text holds: all, except on the way through a history jump.
	absorbed_n: int,
	// Monotonic mutation counter, for caches that must not outlive an edit (the
	// markdown table column measure). Bumped in push_undo, which every edit path
	// routes through.
	revision:   u64,
	// The footer's indentation fact (footer.odin, doc_indent): what the head of
	// the file is indented with, and the revision (+1, so zero means never) and
	// length it was measured at.
	indent:      Indent_Kind,
	indent_rev:  u64,
	indent_len:  int,
	// The height of the tab's message rows above the footer (tab_note_settle).
	note_h:      f32,
	note_seen:   f32, // ...when the caret was last kept clear of them (tab_note_clear_caret)
	// How many other programs wait for this tab to close (waited.odin): it has a row above it.
	waited:      int,
	// The name of a text with no file (app.odin, doc_text_name): its first words, for the
	// same revision and length.
	name_buf:    [base.TEXT_NAME_BYTES]u8,
	name_n:      int,
	name_rev:    u64,
	name_len:    int,
	// Bumped by every write that can make a byte offset name a DIFFERENT byte: an
	// edit at or before the end of existing text, an undo/redo snapshot, a reload,
	// a fault recovery. NOT by a pure append at the end (a tailed log growing),
	// which moves no existing offset. A context menu captures it with its target
	// (Menu_Target.epoch) and refuses a pick once it has moved, so a menu opened on
	// one text never acts on offsets into another. Carried across doc_reload_forced's
	// `doc^ = fresh`, like `revision`, so a reload cannot reset it to a value an
	// old target still holds.
	offset_epoch: u64,
	recovered:  bool, // a clean file-source document could not be reloaded after its file changed: cached text with gaps
	// External-change detection (watch.odin). `gen` distinguishes this document
	// from a later one reusing the same tab slot, so a stat result that arrives
	// after a close is discarded instead of applied to a stranger.
	gen:          u64,
	disk_stamp:   plat.File_Stamp, // the file as we last saw it
	disk_changed: bool, // changed underneath us and we have not reconciled
	disk_kept:    bool, // ...and the person said "Keep mine" to it (tab_note.odin)
	// The byte witness (save_request's changed-on-disk stage, the project notes): a
	// base.disk_hash of the RAW file bytes (BOM included, before any decode) as
	// Newtpad last read or wrote them, and their length. A changed stamp alone
	// does not prove changed bytes (a sync tool, a `touch`, a save of identical
	// text); this does, for files below FILE_SOURCE_THRESHOLD. Zero is unknown,
	// and unknown means "ask": a file-source document, a restored session tab,
	// doc_from_content, a log that absorbed an append.
	disk_hash:      u64,
	disk_hash_size: i64,
	disk_hash_ok:   bool,
	// The disk version the user agreed to overwrite ("Save over it"): the stage
	// passes while the file still matches it. Zeroed by a successful save and by
	// a reload (doc_reload_forced takes a fresh document's zero); kept across a
	// failed save, so a retry does not ask again about what was already answered.
	save_over:      plat.File_Stamp,
	// The user agreed to overwrite a file that EXISTS BUT COULD NOT BE STAT'D
	// (access denied, delete pending, a share error): save_over is then not ok,
	// and this says the agreement holds while the stat still fails that way. A
	// file that became readable is a new question. Zeroed with save_over.
	save_over_unreadable: bool,
	disk_gone:    bool, // it stopped existing
	appended:     int, // bytes absorbed from the file's tail since it was opened
	// The file is large enough for a file source, and has none (doc_growth_reads_again).
	no_source:    bool,
	// The last look at a file that grew took a part of it (ABSORB_STEP): the next frame goes
	// on (grow_frame, tail.odin).
	grows:        bool,
	// Bytes of the file captured at open, for doc_absorb_append to verify a
	// growth against when the buffer's own bytes cannot be the witness: a file
	// source reads the file itself, so comparing it with the disk compares the
	// file with itself (tail.odin, doc_verify_prefix). nil for every
	// memory-backed document.
	vsnap:        ^Verify_Snap,
	// The stride hashes of the original as first read (T6), the other half of
	// that witness: doc_verify_prefix hashes the disk's strides and compares.
	// The file source's own (plat.file_source_hashes), which its reads verify
	// against too; the index worker's second pass fills them. nil for every
	// memory-backed document, and once a save has put the buffer at the path
	// (the file is no longer the original).
	shash:        ^base.Stride_Hashes,
	// Growths verified so far: which share of the strides (and of the absorbed
	// bytes) the next growth checks (tail.odin, the sweep).
	verify_sweep: int,
	// The original as a file source (block-read spec-T8): every UTF-8 file of
	// doc_source_threshold or more on a local NTFS/ReFS volume. nil otherwise.
	fsrc:         ^plat.File_Source,
	// The original changed on disk under unsaved edits before the pin finished
	// (or with the pin unavailable): the source is frozen, uncached ranges read
	// as gaps, and a save to the same path asks first. Spec section 4.
	// Ends with a save of the whole text: the document is then read again from what it
	// wrote (doc_save_reread).
	src_damaged:  bool,
	// ...and then what was typed is in this file in the Recovered folder (pieces.odin).
	pieces_file:  string, // heap
	pieces_stamp: plat.File_Stamp,
	pieces_rev:   u64, // the revision it was written at, if `pieces_seen`
	pieces_seen:  bool,
	pieces_at:    time.Tick, // the last try
	// The last save of this tab failed with the old file gone, and its text stayed in
	// this file beside it (Write_Error.Kept). The next save that has the text in a
	// file takes it away, while it is still what that save wrote.
	save_kept:       string, // heap
	save_kept_stamp: plat.File_Stamp,
	// A pin refused for no space or a spool error is retried (doc_pin_retry):
	// when it was first seen to fail, the revision then, and how many retries ran.
	pin_failed_at:  time.Tick,
	pin_failed_rev: u64,
	pin_retries:    int,
	// This document's backup file number + 1 (0 = none taken yet). Taken once and
	// kept for the document's life: backup files follow documents, not tab
	// positions (session.odin, "backup numbers").
	backup_slot:  int,
	// Non-zero while the buffer is half-way through one edit: pt_edit_replace
	// between its delete and its insert (only a replace has two halves), or an
	// undo/redo swapping its tree. With `batch` (between the edits of Replace
	// All, a column edit) it tells the crash journal the live text is not one a
	// person made: the journal writes `pre_root` instead (emergency.odin).
	editing:      i32,
	// The state before the command now running: the undo snapshot its push_undo
	// took (or, for an undo, the snapshot of the state it leaves), whole and owned
	// by the undo or redo stack. Valid only between that push and the end of the
	// edit or batch; `pre_ok` false when there is none (a typing run or a column
	// run that continues without a new snapshot).
	pre_root:     ^base.Node,
	pre_len:      int,
	pre_ok:       bool,
	// A column-run continuation press adds no undo step (the run's first press did),
	// so the state before THIS press is here: for the journal, and for a press that
	// runs out of memory. Freed at doc_batch_end_run, after pre_ok is false.
	run_pre:      Snapshot,
	// That file holds a good backup of this buffer -- as of `backup_rev`. A save
	// whose write fails or whose collect faults keeps naming it (older edits beat
	// none); a clean buffer clears it (the sweep takes the file).
	backup_good:  bool,
	backup_rev:   u64,
	// The byte count written to (or read back from) that file. A save that would
	// write nothing new first checks the file still has it: another program may
	// have deleted, emptied or replaced it.
	backup_size:  i64,
	// The open cell that is in it beside the text of that revision (Cell_Out.id); 0: none.
	backup_cell:  u64,
	// The last session_save needed a backup of this buffer and could not write it: the footer warns and the autosave retries. False after a good
	// backup and for a buffer that needs none (clean, or over BACKUP_MAX).
	backup_failed: bool,
	// Per-document backoff: after a failed write this tab is
	// not written again before `backup_retry_at`; the wait doubles from
	// BACKUP_RETRY_S up to BACKUP_RETRY_MAX_S, and a good write resets it. Every
	// other tab keeps the normal autosave cadence.
	backup_retry_at: time.Tick,
	backup_retry_s:  f64,
	// A tab reopened from the Recovered folder: the file it came
	// from (heap), deleted by session_save once this tab's own backup is on disk
	// and named by session.txt, then cleared. And its title, "Recovered - <name>"
	// (heap), which doc_display_name shows while the tab has no path.
	recovered_file:  string,
	recovered_title: string,
	about:           About_Doc, // a text of the exe's own, in a tab with no file (about_docs.odin)
	// The Recovered file as it was read (size, mtime, file ID): it is deleted only
	// while it is still that exact file (recovered_release).
	recovered_stamp: plat.File_Stamp,
	// `revision` when the tab was opened: until it moves, the Recovered file holds
	// this text and the tab needs no backup of its own.
	recovered_rev:   u64,
	// The view that its session line has, while a careful start shows it as plain text
	// (start_watch.odin).
	plain_view: Doc_View,
	plain_kept: bool,
	nl_delta:   int,
	// Tail-follow (tail.odin). `tail_grown`: the file has grown on disk at least
	// once while open, which is what makes the FOLLOWING cell mean something.
	// `tail_follow`: a growth just re-pinned this view and the search is still
	// publishing, so the filter list keeps following its bottom until it is done.
	tail_grown:   bool,
	tail_follow:  bool,
	// Bookmarked lines, as the BYTE OFFSET of each line's first byte, kept
	// sorted ascending and never holding a duplicate.
	//
	// Byte offsets, not line numbers, for the same reason the column rectangle
	// above stores them: Newtpad has no line index, so turning a line number
	// back into an offset means walking from byte 0 -- an earlier change measured 48 ms per
	// frame at line 28,000 of a 500 KiB log. Every consumer here (the gutter
	// mark, the cycle, the session writer) wants an offset, so a line number
	// would be converted at every one of them.
	//
	// The invariant, maintained by bookmarks_shift_insert/_delete and worth
	// stating because everything else leans on it: every entry is a real line
	// start (offset 0, or preceded by '\n'). See those two procs for how each
	// edit case preserves it.
	bookmarks:  [dynamic]int,
	undo:       [dynamic]Snapshot,
	redo:       [dynamic]Snapshot,
	hist_bytes: int, // what the snapshots in both take together (history_trim)
	// Coalescing state: what the last edit was and where it left the caret. A
	// run of typing continues only while both still match.
	last_edit:    Edit_Kind,
	last_edit_at: int,
	typed:        Typed_End, // zero: nothing typed since the caret moved
	last_run:     Edit_Run, // what the newest step can grow by, while last_edit is not .None
	last_break:   bool, // ...and whether the last edit of it deleted a line break
	// Column-edit run identity. A held key over a rectangle issues one batch per
	// press; without this each press was its own undo entry, so a 300-row prefix
	// held for two seconds was dozens of Ctrl+Z. `block_run` is
	// bumped whenever a gesture creates or reshapes a rectangle; `last_block_run`
	// is the run the current undo entry belongs to, and 0 means "not a run".
	block_run:      int,
	last_block_run: int,
	block_typed:    Block_Typed, // where the text typed into the rectangle ends (block.odin)
	// What produced the CURRENT state, and how much of it. Each Snapshot carries
	// the same for the state it holds, so the description travels with a state as
	// it moves between the undo and redo stacks — otherwise a state that came
	// back via undo would lose its label.
	state_kind:  Edit_Kind,
	state_count: int,
	// The cell of the table that this edit changed: where it begins, plus one, and its
	// column. 0: not an edit of the table. The place is the same before and after it.
	state_cell:  [2]int,
	// Inside a batch every edit still applies, but only the first takes a
	// snapshot, so a multi-edit operation is one undo entry. See doc_batch_begin.
	batch:       bool,
	// An edit of this batch was refused for want of memory: the later ones do nothing,
	// and the end puts back the state before the batch.
	batch_failed: bool,
	batch_before: Batch_Before,
	// An edit was refused for want of memory: notice_tick says it and clears this.
	no_memory:   bool,
	idx:        Line_Index,
	lex_idx:    Lex_State_Index, // background per-line syntax-lexer state (see lex_index.odin)
	find:       Find,
	search:     Search, // background find worker (see find.odin)
	fcount:     Find_Count, // Find in All Tabs' count of this tab (find_all.odin)
	all_at:     int, // where its All_Tab was found last, plus one (all_tab_of)
	// filter-to-matching-lines view (only while find is active)
	filter:       bool,
	// Its rows (Filter_Ctx, the project notes). The lines themselves are in Find.view.
	filter_ctx:   Filter_Ctx,
	// A state that a replace made is gone from the history: the new text that it brought can
	// be of no use any more (doc_arena_tick).
	arena_loose:  bool,
	arena_seen:   int, // the arena's size when history_trim_text last looked
	filter_top:   int, // index into the row model (filter_row_at)
	// Bumped by every search restart (search_reset): a query change, a toggle,
	// an edit-driven re-run. The filter selection records the generation it was
	// made in and is discarded lazily on a mismatch, because after a restart the
	// rows mean something else. An APPEND that extends the list (find_extend) and
	// a held re-run (find_rerun_held) must NOT bump it: the rows they keep are
	// the same rows, and the selection survives growth by construction.
	filter_gen:   u64,
	// The filter view's own caret and selection (Filter_Sel). Never doc.cursor:
	// the document caret stays hidden and unmoved while the list owns the view.
	fsel:         Filter_Sel,
	// Where Ctrl+L goes back to after a jump out of the filter view (find.odin,
	// Filter_Return). Shifted by edits in pt_edit_replace.
	filter_return: Filter_Return,
	filter_y:      f32, // > 0: the row at filter_top is to be at this height of the window (filter_return_apply)
	// Wrap only: the first visual row's start within filter_top's line, relative
	// to the line start (0 = the line start). See filter_top_start.
	filter_top_off: int,
	// What this document IS (filetype.odin): resolved at open, reload, Save As and
	// a few growth events, never on an edit. Read through doc_file_type, written
	// only by doc_type_set. `type_sniff` is the last content verdict, kept for the
	// picker's evidence row and for an untitled grid's delimiter.
	file_type:  File_Type,
	type_src:   Type_Source,
	type_sniff: base.Sniff_Result,
}

// Incremental find/replace state (see find.odin).
Find :: struct {
	active:       bool,
	replace_mode: bool, // Ctrl+H shows the replace field
	field:        int, // 0 = query field, 1 = replace field (Tab toggles)
	regex:        bool, // regex vs literal substring
	// Search has always been case-FOLDED with no way to ask for exact case, and
	// has never had a whole-word mode at all. The UI design 12 wants all three shown as
	// labeled toggles, which only means anything once all three exist.
	case_sens:    bool, // match case exactly
	whole_word:   bool, // the match must not be flanked by word characters
	// The filter view shows FILTER_CONTEXT_LINES around each match.
	// A view setting with the toggles' lifetime: it survives a query change,
	// growth, jump-and-return and a reload (doc_reload_carry_take copies it).
	// `context` is an Odin keyword, hence the name.
	show_context: bool,
	// Extra space above the first row while the find card is up and the view is
	// at its top (find_card_clear, find_headroom): what lets a match on line 1 be
	// shown clear of the card. Pixels, a whole number of rows; 0 when not needed,
	// and dropped when find closes.
	headroom:     f32,
	query:        [dynamic]u8, // UTF-8
	replace:      [dynamic]u8,
	// Caret and selection of each field, [0] query and [1] replace (Hearth batch
	// 2, chrome_field.odin). Zero is fine: field_sync adopts whatever the buffer
	// holds with the caret at its end.
	fstate:       [3]Field_State, // [2]: a hidden text's row (find_row_field)
	// `bad`: the text in the field is a regex that does not compile. The results on
	// screen are then `good`'s, the last search text that did (find_query_changed).
	bad:          bool,
	good:         Find_Good,
	// The TEXT has the keyboard while Find is open (find_keys.odin), and the selection
	// that was in it when Find closed.
	text_keys:    bool,
	own:          Find_Own,
	history:      Find_History, // Ctrl+Z in the fields (find_undo.odin)
	// What the search has found, as far as it is shown: taken once a frame from the store
	// that the worker writes to (find_merge). Read through find_match and find_line.
	view:         Match_View,
	current:      int, // the current match's number, or -1
	jumped:       bool, // already auto-selected a match for this query
	dirty:        bool, // an edit invalidated the results; restart next frame
	truncated:    bool, // there was no memory for more matches; results are partial
	// Replace All was pressed while the search still ran: it is done when the search is
	// (replace_all_tick).
	owed:         Replace_Owed,
	hide:         Find_Hide, // the texts whose lines the filter does not show
	all:          All_Here, // the list of all tabs is on the screen, over this tab (all_list.odin)
	// The most recently published result, kept so the status text does not read
	// "(no matches)" during the frames between an edit clearing the matches and
	// the worker republishing. A rapid replace otherwise flickers to zero.
	last_total:   int,
	last_current: int, // -1 when nothing has been published for this query
	// An append landed while the scan was still running over the old bytes;
	// find_merge extends the results once it finishes (find_absorb_append).
	tail_owed:    bool,
	// An extension trimmed the filter list: once its rescan is merged, drop a
	// filter selection whose line is no longer listed (find_sel_recheck_owed).
	sel_recheck:  bool,
	// The match to make current again after a reload re-ran the search, as its
	// offset + 1 (0 = none): the old index means nothing in a new result set.
	reselect:     int,
	// A from-the-top re-run an append started (find_extend, a search text
	// with a line break) is still scanning; until it finishes, `view` keeps showing the
	// previous result set. See Find_Hold.
	hold:         Find_Hold,
	// A step whose match is not published yet (find_aim): +1 waits for the first
	// match at or after aim_at, -1 for the last one before it. 0 = none. Cleared by
	// any restart (search_reset), so typing cancels it.
	aim:          int,
	aim_at:       int,
	aim_reveal:   bool, // bring it on screen though no key moved the caret (another tab's step)
	// The aim of a replace: it does not go round to the first match, and the list keeps
	// its place (find_search_again). `ended`: it found none (find_ended).
	aim_stop:     bool,
	aim_tabs:     bool, // past the last match comes the next tab (find_aim)
	hop:          int, // a step came to this tab's last match (1) or its first (-1): find_hop
	ended:        bool,
	// The caret and the anchor when the wait began, for the aim and for the
	// auto-select: a caret that moved since then is the user's, and ends the wait.
	aim_cursor:   int,
	aim_anchor:   int,
}

// A new empty scratch document (no file). This is what opens when Newtpad is
// launched with no argument — never fail to a closed window.
//
// The constructors fill a Document IN PLACE (`doc` must be zero) and never
// return one by value: LLVM compiles every by-value Document copy as one load
// and store per field, so each `d^ = doc_open(...)` cost about 10 KB of .text
// at every call site (the project notes' size table; an earlier change found the same shape for
// the field-split cache). The by-value forms live on for the tests only.
doc_new_into :: proc(doc: ^Document) {
	doc.enc = .UTF8
	doc.pt = base.pt_init(nil)
	doc.idx.edit_floor = max(int)
}

// Move a whole Document from `src` into `dst` as one memory copy (the per-field
// copy above is what an assignment compiles to). `src` is left as it was; the
// caller owns what it points to through `dst` from now on.
doc_move :: proc(dst, src: ^Document) {
	intrinsics.mem_copy_non_overlapping(dst, src, size_of(Document))
}

when NEWTPAD_TESTS {
	doc_new :: proc() -> (doc: Document) {
		doc_new_into(&doc)
		return
	}
	doc_open :: proc(path: string, force_enc: Maybe(base.Encoding) = nil) -> (doc: Document, ok: bool) {
		ok = doc_open_into(&doc, path, force_enc)
		return
	}
	doc_from_content :: proc(content: []u8, path: string, enc: base.Encoding) -> (doc: Document) {
		doc_from_content_into(&doc, content, path, enc)
		return
	}
}

// Is this document's original read from the user's FILE rather than from
// private memory? The one predicate for "large, and the bytes can change
// underneath us": a file source. A transcoded or copied
// large file is private memory and answers no.
doc_is_file_backed :: proc(doc: ^Document) -> bool {
	return doc.fsrc != nil
}

// A UTF-8 file of at least this many bytes, on a volume plat.file_source_open
// accepts, opens through a plat.File_Source: read in blocks on demand, no
// mapping, no handle while idle. A variable
// rather than the constant so the tests can lower it, in the style of
// reopen_transcode_max_bytes: srctest, pintest and extmutatetest run the file
// source end to end on small fixtures.
doc_source_threshold := plat.FILE_SOURCE_THRESHOLD

when NEWTPAD_TESTS {
	// Makes doc_pin_poll never start a pin: the "pin unavailable" row, which
	// must end in src_damaged and never serve a byte of the new file.
	doc_pin_disabled: bool
	// Every doc_reload_forced, counted: a tail loop's "0 reloads" is read here,
	// not inferred from a length.
	doc_reload_count: int
}

// `force_enc` overrides what detect_encoding decided -- the Reopen As commands.
// The sniff still runs, because a BOM is also how many bytes to skip.
//
// `why` gets the reason of a failure. A file that cannot be read whole is one: a
// document never shows a part of a file as if it were all of it.
//
// `typed` false: on a worker (tab_later.odin). What the document is, is asked later, on the
// main thread, whose tables the answer comes from.
@(optimization_mode = "favor_size")
doc_open_into :: proc(doc: ^Document, path: string, force_enc: Maybe(base.Encoding) = nil, why: ^plat.Open_Why = nil, typed := true) -> (ok: bool) {
	if dok, took := doc_open_source(doc, path, force_enc, why, typed); took {return dok}
	// Everything else is a private copy: under the threshold, a volume the file
	// source refuses (network, removable, FAT, no file IDs), or an encoding that
	// is transcoded (which reads every byte into private memory anyway).
	fv, fok := plat.file_open_readonly(path, why)
	if !fok {
		return
	}
	// The encoding is judged over more than the head (05-04), through src_read.
	sniff := base.src_from_bytes(fv.bytes)
	look := base.detect_text(&sniff)
	enc, bom := look.enc, look.bom_len
	if fe, has := force_enc.?; has {
		// The BOM belonged to the encoding it announced. Under a different
		// reading those bytes are content, so the skip goes with the detection
		// it came from -- otherwise a forced reopen quietly eats the first two
		// or three bytes of the file every time.
		if fe != enc {bom = 0}
		enc = fe
	}
	doc.fv = fv
	doc.path = strings.clone(path)
	doc.path_owned = true
	doc.enc = enc
	doc.had_bom = bom > 0
	// UTF-8 hands back the same bytes (owned by fv, freed by file_close); every
	// other encoding allocates its transcode.
	d, dok := base.decode_to_utf8(fv.bytes, enc, bom)
	doc.original, doc.owned_orig = d.text, d.allocated
	doc.odd, doc.odd_byte = d.odd, d.odd_byte
	doc.damaged = d.surrogates + (1 if d.odd else 0)
	if enc == .UTF8 {doc_count_bad(doc, look, &sniff, bom)}
	pok: bool
	doc.pt, pok = base.pt_init_src(base.src_from_bytes(doc.original))
	if !dok || !pok || len(doc.path) != len(path) {
		// No memory for the text: the file does not open. An empty or a short tab in its
		// place would be saved over it.
		doc_close(doc)
		doc^ = {}
		if why != nil {why^ = {err = .No_Memory}}
		return false
	}
	doc_saved_mark(doc)
	doc.idx.src = doc.pt.src
	doc.idx.total = doc.idx.src.len
	// Nothing has been edited yet, so every document offset is an original offset.
	// Set at construction rather than at doc_index_start: see that procedure.
	doc.idx.edit_floor = max(int)
	doc.eol = base.detect_line_ending(doc.original)
	// The baseline for change detection is the stamp the read took BEFORE it read, not a fresh stat now: a stat after the read can already count
	// bytes a writer appended meanwhile, which this buffer does not have, and the
	// watcher would then see nothing new and never show them.
	doc.disk_stamp = fv.stamp
	// The byte witness, over exactly what the read took (BOM and all, before the
	// decode): doc_save_err hashes what it writes the same way, so an unedited
	// round trip agrees in every encoding. Only where save_disk_same_bytes can
	// use it: a larger file is never re-read to compare.
	if len(fv.bytes) < plat.FILE_SOURCE_THRESHOLD {
		doc.disk_hash = base.disk_hash_bytes(fv.bytes)
		doc.disk_hash_size = i64(len(fv.bytes))
		doc.disk_hash_ok = true
	}
	// The text of any other encoding than UTF-8 is a copy, and the file's bytes are of no
	// more use: a log of 1 GB kept 1 GB of them.
	if d.allocated {plat.file_close(&doc.fv)}
	if typed {doc_type_resolve(doc, .Open)}
	return true
}

// doc_open through a file source. `took` is false -- and the caller takes a
// private copy -- when the file is below doc_source_threshold, when
// plat.file_source_open refuses it (not a local fixed NTFS/ReFS volume, no file
// ID), or when it is not UTF-8: a transcode reads every byte into private memory
// anyway. The sniff, the line ending and the verify witness all come
// from the source's own reads; doc.original stays nil.
//
// The size is asked with the CHEAP stat first, so a small file is opened once
// (by file_open_readonly), not twice: every data-access open can cost an AV scan
// (an earlier change measured 36-44 ms for the first one after another program wrote the
// file). file_source_open then takes the real stamp through its handle.
//
// It cannot promise that the whole file can be read, because it does not read it. It
// refuses what it does see: the beginning and a place that failed before
// (plat.file_source_ready), and the end and the samples that the verify witness is
// made from. What only a later read finds is said then (open_fails_say).
@(private = "file")
doc_open_source :: proc(doc: ^Document, path: string, force_enc: Maybe(base.Encoding), why: ^plat.Open_Why, typed: bool) -> (ok, took: bool) {
	// The drive first, which costs nothing: a share gets no source, and on a server that
	// does not answer the look at the file waits as long as the open after it.
	if !plat.drive_is_fixed_live(path) {return}
	if pre := plat.file_stamp(path); !pre.ok || pre.size < i64(doc_source_threshold) {return}
	fs, st, fok := plat.file_source_open(path)
	if !fok {return}
	if st.size < i64(doc_source_threshold) {
		plat.file_source_close(fs)
		return
	}
	refuse :: proc(fs: ^plat.File_Source, code: u32, why: ^plat.Open_Why) -> (ok, took: bool) {
		if why != nil {why^ = {plat.open_error_of(code, true), code}}
		plat.file_source_close(fs)
		return false, true
	}
	head: [base.SNIFF + 3]u8
	n, bad := plat.file_source_ready(fs, head[:])
	if bad != 0 {return refuse(fs, bad, why)}
	// The sniff reads through the source (05-04: head, middle and tail).
	sniff := plat.file_source_as_source(fs)
	look := base.detect_text(&sniff)
	enc, bom := look.enc, look.bom_len
	if fe, has := force_enc.?; has {
		if fe != enc {bom = 0}
		enc = fe
	}
	if enc != .UTF8 {
		plat.file_source_close(fs)
		return
	}
	doc_count_bad(doc, look, &sniff, bom)
	plat.file_source_set_skip(fs, bom)
	src := plat.file_source_as_source(fs)
	// The witness doc_absorb_append verifies a growth against: UTF-8 with no BOM
	// only, since absorb refuses everything else (only then are document offsets
	// file offsets).
	if bom == 0 {
		snap := verify_snap_capture(&src)
		if c := plat.file_source_failure(fs); snap.len < 0 && c != 0 {
			verify_snap_free(&snap)
			return refuse(fs, c, why)
		}
		doc.vsnap = snap
	}
	took, ok = true, true
	doc.fsrc = fs
	doc.path = strings.clone(path)
	doc.path_owned = true
	doc.enc = .UTF8
	doc.had_bom = bom > 0
	pok: bool
	doc.pt, pok = base.pt_init_src(plat.file_source_as_source(fs))
	// The witness doc_absorb_append verifies a growth against: UTF-8 with no BOM
	// only, since absorb refuses everything else (only then are document offsets
	// file offsets).
	if bom == 0 {doc.vsnap = verify_snap_capture(&doc.pt.src)}
	if !pok || len(doc.path) != len(path) || (bom == 0 && doc.vsnap == nil) { // no memory: see doc_open_into
		doc_close(doc)
		doc^ = {}
		return false, true
	}
	doc_saved_mark(doc)
	doc.idx.src = doc.pt.src
	doc.idx.total = doc.idx.src.len
	doc.idx.edit_floor = max(int)
	doc.idx.fsrc = fs
	doc.shash = plat.file_source_hashes(fs) // the source owns them
	doc.eol = base.detect_line_ending(head[min(bom, n):n])
	doc.disk_stamp = st
	if typed {doc_type_resolve(doc, .Open)}
	return
}

// How many bytes of a file that is read as UTF-8 are none. The look that chose the
// encoding has counted them, unless the user chose it.
@(private = "file")
doc_count_bad :: proc(doc: ^Document, look: base.Detected, s: ^base.Source, bom: int) {
	bad, exact := look.bad, look.exact
	if look.enc != .UTF8 || look.bom_len != bom {bad, exact = base.utf8_bad_bytes(s, bom)}
	doc.damaged, doc.damaged_least = bad, !exact
}

// Build an in-memory document from `content` (internal UTF-8, ownership taken)
// for session restore of a dirty/untitled buffer. `path` is the origin file
// ("" for untitled); the document is marked modified since it differs from disk.
doc_from_content_into :: proc(doc: ^Document, content: []u8, path: string, enc: base.Encoding) -> bool {
	pt, ok := base.pt_init(content)
	name := strings.clone(path) if path != "" else ""
	if !ok || len(name) != len(path) {
		base.pt_destroy(&pt)
		delete(name)
		return false
	}
	doc.original = content
	doc.owned_orig = true
	doc.enc = enc
	doc.pt = pt
	doc.path, doc.path_owned = name, path != ""
	doc.modified = true
	doc.form_unknown = path != ""
	doc.saved_id = STATE_NONE // the file holds none of its states, this one included
	doc.idx.src = doc.pt.src
	doc.idx.total = len(content)
	// `modified` is about disk, not about this index: the restored bytes ARE the
	// buffer, so line numbers over them are exact until the next edit.
	doc.idx.edit_floor = max(int)
	doc_type_resolve(doc, .Restored)
	return true
}

// Cancel and join the line indexer. Must happen before anything the worker's
// `content` slice points into is freed or unmapped.
doc_index_stop :: proc(doc: ^Document) {
	if doc.idx.th == nil {return}
	intrinsics.atomic_store(&doc.idx.cancel, true)
	thread.join(doc.idx.th)
	thread.destroy(doc.idx.th)
	doc.idx.th = nil
}

// Start, or restart, the background line index over whatever doc.idx.src
// currently names. The caller sets src/total first; everything else about the
// index's state is this procedure's job.
//
// One place for the reset, because a restart that forgets a part of it is quietly
// wrong: with `done` still true from the previous run, doc_line_count adds nl_delta
// to a count that is mid-rebuild. It also means the one thing that
// MUST be re-done on every restart and is easy to miss -- resizing the checkpoint
// array to the new content -- cannot be missed: a reused Document would otherwise
// answer doc_line_no_at from the previous file's offsets.
doc_index_start :: proc(doc: ^Document) {
	doc_index_stop(doc) // no-op when there is no worker; never leave one on old content
	delete(doc.idx.ckpts)
	// Exactly the number of stride boundaries in `content`, so the worker never
	// grows or moves this. +1 covers the boundary at offset 0 of an empty file.
	doc.idx.ckpts = make([]Line_Ckpt, doc.idx.src.len / LINE_CKPT_STRIDE + 1)
	intrinsics.atomic_store(&doc.idx.ckpt_n, 0)
	intrinsics.atomic_store(&doc.idx.line_count, 0)
	doc.idx.eols = {} // no worker runs
	intrinsics.atomic_store(&doc.idx.indexed, 0)
	intrinsics.atomic_store(&doc.idx.done, false)
	intrinsics.atomic_store(&doc.idx.fault, false)
	intrinsics.atomic_store(&doc.idx.cancel, false)
	intrinsics.atomic_store(&doc.idx.hashed, false)
	// Set here as well as by the worker, so a growth in the frames before the
	// thread runs already waits for the pass instead of reloading.
	intrinsics.atomic_store(&doc.idx.hashing, doc.idx.fsrc != nil)
	// edit_floor is deliberately NOT reset here. A restart re-scans the same
	// original bytes; it does not undo the edits that made the buffer differ from
	// them. Resetting it would claim exact line numbers off offsets that those
	// edits have moved. The floor is established where a document is CONSTRUCTED
	// and only ever falls from there.
	//
	// ckpt_doc, unlike edit_floor, MUST be cleared: the array below is a fresh one
	// the worker is about to fill in `content` coordinates, and leaving the flag
	// set would tell doc_line_no_at to read it as document offsets and ignore the
	// floor.
	doc.idx.ckpt_doc = false
	// The table view's sort goes too. Every restart site here is a wholesale
	// content change -- a reload, an encoding change, fault
	// recovery -- after which the sort's line offsets describe
	// a buffer that no longer exists. table_sort_shift can carry a permutation
	// across an EDIT; nothing can carry it across a replacement, and a stale one
	// resolves visible rows to whatever now occupies those bytes. One reset, not a
	// sort clear (which re-applies a live filter) followed by a filter clear.
	table_view_reset(doc, text = true)
	// Same wholesale replacement, same reason. NOT redundant with pt_edit_replace's
	// invalidation: doc_recover_from_fault changes bytes (faulted pages come back as
	// zeros) without any edit, and csvedittest's fault case fails without this line.
	table_quote_invalidate(doc, 0)
	doc.idx.th = thread.create_and_start_with_data(&doc.idx, index_worker)
}

@(optimization_mode = "favor_size")
doc_close :: proc(doc: ^Document) {
	perf_mark("  doc_close: enter")
	tab_later_let_go(doc)
	intrinsics.atomic_store(&doc.pre_ok, false)
	snapshot_free(doc.run_pre) // never left set, but owned
	doc.run_pre = {}
	// The HTML reader's shadow first: it owns nothing of this document's, but its
	// images are owned BY this document (md_img_owner), and md_layout_reset below
	// forgets them.
	if doc.html != nil {html_view_free(doc)}
	if doc.idx.th != nil {
		intrinsics.atomic_store(&doc.idx.cancel, true)
		thread.join(doc.idx.th)
		thread.destroy(doc.idx.th)
		doc.idx.th = nil
	}
	perf_mark("  doc_close: line index joined")
	save_run_stop(doc) // a save of it never lands now
	eol_run_stop(doc)
	table_run_stop(doc)
	// After the join, never before: the worker writes into this array.
	delete(doc.idx.ckpts)
	doc.idx.ckpts = nil // same freed-but-live header hazard as lex_idx below
	intrinsics.atomic_store(&doc.idx.ckpt_n, 0)
	doc.idx.ckpt_doc = false // the array it claims to describe has just been freed
	lex_index_stop(doc) // joins before the arrays below are freed
	delete(doc.lex_idx.line_starts)
	delete(doc.lex_idx.states)
	delete(doc.lex_idx.opens)
	// delete() frees the backing storage but leaves the [dynamic] header
	// (len/cap/data) pointing at now-freed memory -- harmless here only
	// because doc_reload immediately overwrites doc^ with a fresh zero value
	// right after calling this. Zero explicitly so a caller that ever closes
	// a document without an immediate doc_reload doesn't inherit a
	// freed-but-live array header (append/len on it would be heap corruption,
	// not just a stale read).
	doc.lex_idx.line_starts = nil
	doc.lex_idx.states = nil
	doc.lex_idx.opens = nil
	// Before pt_destroy: the worker's view aliases the add chunks it frees.
	search_release(doc)
	perf_mark("  doc_close: lex+search released")
	for s in doc.undo {snapshot_free(s)}
	for s in doc.redo {snapshot_free(s)}
	delete(doc.undo)
	delete(doc.redo)
	delete(doc.absorbed)
	doc.absorbed = nil // same freed-but-live header hazard as lex_idx above
	perf_mark("  doc_close: snapshots freed")
	delete(doc.bookmarks)
	doc.bookmarks = nil // same freed-but-live header hazard as lex_idx above
	delete(doc.more.list)
	doc.more = {}
	delete(doc.block_typed.at)
	doc.block_typed = {}
	find_fields_free(&doc.find)
	delete(doc.table_widths)
	delete(doc.table_align)
	delete(doc.table_numbers)
	delete(doc.table_user_w)
	delete(doc.table_edit_buf)
	delete(doc.table_edit_orig)
	delete(doc.table_edit_snap)
	delete(doc.cell_out.text)
	doc.cell_out = {}
	delete(doc.table_q.ckpts)
	doc.table_q = {} // a reload zeroes the struct anyway; a bare close must not keep a dangling header
	table_sort_free(doc)
	table_filter_free(doc)
	// The markdown preview's per-block layout cache owns heap storage (a source
	// copy, a span text store, the shaper's glyph and line-box arrays, and the
	// span boxes) for every filled slot. Freed here rather than left to the
	// process because a session that opens and closes many markdown files would
	// otherwise leak a screenful of shaped glyphs per file.
	md_layout_reset(doc)
	verify_snap_free(&doc.vsnap)
	doc.shash = nil // the source's own; file_source_close frees it
	save_run_keep(doc) // a save that Windows does not give back reads what goes below: it gets it
	base.pt_destroy(&doc.pt)
	if doc.owned_orig {
		delete(doc.original)
	}
	if doc.path_owned {
		delete(doc.path)
	}
	// Freed, never deleted from disk here: a close at exit is not a decision
	// about the text (session_save deletes it once a backup holds the text).
	delete(doc.recovered_file)
	delete(doc.recovered_title)
	doc.recovered_file, doc.recovered_title = "", ""
	delete(doc.pieces_file) // the name: the file is all that is left of what was typed
	doc.pieces_file = ""
	delete(doc.save_kept) // the name; the file is the user's to find, and the card named it
	doc.save_kept = ""
	plat.file_close(&doc.fv)
	// Last: every worker that reads it is joined above (index, search), and
	// file_source_close cancels and joins the pin itself before it lets go.
	if doc.fsrc != nil {
		plat.file_source_close(doc.fsrc)
		doc.fsrc = nil
	}
	perf_mark("  doc_close: done")
}

// The index worker's reads: this many strides per backend call. A file source
// pays an open check, a positioned read and a two-call stamp per call, so 64 KB
// calls cost ~16x the syscalls of 1 MB ones over a multi-GB file; a whole number
// of strides, so every checkpoint and every hash still falls on a read's grid.
INDEX_READ_STRIDES :: 16

when NEWTPAD_TESTS {
	// Called before each read window of the hash pass (the stride it starts at):
	// extmutatetest stalls the pass here to hold a document in "hashes not ready".
	index_hash_hook: proc(k: int)
}

eol_note :: proc(idx: ^Line_Index, k: base.Eol_Kinds) {
	intrinsics.atomic_or((^u8)(&idx.eols), transmute(u8)k)
}

// The line endings of the text, for everything that names them: both kinds when the file
// has both anywhere, not only in its first 4 KB. The worker that counts the lines finds
// them, so for a large file this can change a moment after it opened.
doc_eol_shown :: proc(doc: ^Document) -> base.Line_Ending {
	k := transmute(base.Eol_Kinds)intrinsics.atomic_load((^u8)(&doc.idx.eols))
	if !doc.eol_one && k == {.LF, .CRLF} {return .Mixed}
	return doc.eol
}

// The first line break of the file came after its first 4 KB, which said LF for want of
// any. Every one is CRLF, so that is what Enter writes too.
doc_eol_settle :: proc(doc: ^Document) {
	if doc.eol != .LF || doc.eol_one || !doc_index_done(doc) || doc.idx.eols != {.CRLF} {return}
	doc.eol = .CRLF
	for l in ([]^[dynamic]Snapshot{&doc.undo, &doc.redo}) {
		for &s in l {if s.eol == .LF && !s.eol_one {s.eol = .CRLF}}
	}
}

// Lines that another program wrote came to the end of the text: how many.
@(private = "file")
doc_eol_grown :: proc(doc: ^Document, prev: u8, text: []u8) -> (breaks: int) {
	k: base.Eol_Kinds
	k, breaks = base.eol_kinds(prev, text)
	if doc.eol_one && k - {doc.eol} != {} {
		doc.eol_one = false
		k += {doc.eol}
	}
	eol_note(&doc.idx, k)
	return
}

@(private = "file")
index_worker :: proc(data: rawptr) {
	idx := (^Line_Index)(data)
	s := idx.src // by value: a slice, or a backend pointer and a length
	total := s.len
	// Private memory is scanned in place. Anything else -- a file source -- is
	// COPIED a window at a time into this thread's own buffer with a stream read
	// (never through the main thread's block cache), and a short copy is the
	// backend saying the bytes are gone: stop, and let the main thread see
	// idx.fault.
	direct := base.src_is_memory(&s)
	CHUNK :: LINE_CKPT_STRIDE
	WINDOW :: INDEX_READ_STRIDES * CHUNK
	buf: []u8
	if !direct {buf = make([]u8, WINDOW)}
	defer delete(buf)
	fs := idx.fsrc
	if fs != nil {
		plat.file_source_hold(fs)
		intrinsics.atomic_store(&idx.hashing, true)
	}
	defer if fs != nil {
		intrinsics.atomic_store(&idx.hashing, false)
		plat.file_source_release(fs)
	}
	line, i, k := 0, 0, 0
	kinds: base.Eol_Kinds
	prev: u8 // the byte before the stride
	for i < total {
		if intrinsics.atomic_load(&idx.cancel) {return}
		wend := min(i + WINDOW, total)
		window: []u8
		if direct {
			window = s.bytes[i:wend]
		} else {
			// A file source refuses once the file changed; the main thread sees
			// idx.fault and recovers.
			if base.src_read(&s, i, buf[:wend - i], stream = true) != wend - i {
				intrinsics.atomic_store(&idx.fault, true)
				return
			}
			window = buf[:wend - i]
		}
		for j := 0; j < len(window); j += CHUNK {
			at := i + j
			// Checkpoint the state at `at` BEFORE scanning the stride that starts
			// there: `line` is still the number of newlines strictly before `at`,
			// which is what the entry means. Written first, counted second.
			//
			// The publish order is the whole correctness argument for the reader. The
			// entry is a plain store into an array whose base pointer has not moved
			// since before this thread existed; the count is a sequentially-consistent
			// store that happens after it. A reader loads ckpt_n first and only ever
			// touches entries below what it loaded, so it either does not see this
			// entry at all or sees it complete -- there is no interleaving that shows
			// half of one. Publishing the count first, or growing a [dynamic] here,
			// both break that.
			if k < len(idx.ckpts) {
				idx.ckpts[k] = Line_Ckpt{offset = at, line_no = line}
				intrinsics.atomic_store(&idx.ckpt_n, k + 1)
				k += 1
			}
			scan := window[j:min(j + CHUNK, len(window))]
			found, breaks := base.eol_kinds(prev, scan)
			line += breaks
			prev = scan[len(scan) - 1]
			if found - kinds != {} {
				kinds += found
				eol_note(idx, kinds)
			}
			intrinsics.atomic_store(&idx.indexed, at + len(scan))
			intrinsics.atomic_store(&idx.line_count, line + 1)
		}
		i = wend
	}
	// EMPTY content still has a line, and it has a number. The loop above writes
	// its checkpoints only inside `for i < total`, so an empty buffer -- every new
	// tab, every empty file -- published ckpt_n = 0, and doc_line_no_at refuses
	// everything when there is no checkpoint. ckpt_adopt then promoted that empty
	// array on the first keystroke, so the refusal was permanent: a reserved,
	// blank gutter on every untitled tab for its whole life. doc_index_start sizes the array len/STRIDE + 1, so entry 0 exists.
	if k == 0 && len(idx.ckpts) > 0 {
		idx.ckpts[0] = Line_Ckpt{offset = 0, line_no = 0}
		intrinsics.atomic_store(&idx.ckpt_n, 1)
	}
	intrinsics.atomic_store(&idx.line_count, line + 1)
	intrinsics.atomic_store(&idx.indexed, total)
	intrinsics.atomic_store(&idx.done, true)
	if fs != nil {index_hash_pass(idx, &s, buf)}
}

// THE HASH PASS (block-read spec, moved off the index's critical path in T8).
// The stride hashes used to be computed inside the line count's scan, and on a
// quiet disk that put the 1 GB one-line file's cold index at +11.1 % -- AT its
// T8 gate. The line count does not need them: they are the
// witness a later read, absorb or pin is held to. So the count is published
// first (`done`), and the same worker then re-reads the source -- warm now, the
// count just read it -- and hashes every stride, checked against the first read
// anyone made of it (a block the main thread cached, the pin's copy) and
// published in order.
//
// What that costs, and where: no time to the count; a second read of the file
// (from the cache) plus the hash, on this background thread, after the count.
// What it moves: the window in which a stride nobody has hashed can change in
// place undetected now lasts until this pass reaches the stride, not
// until the count does. A growth that arrives before the pass is done WAITS for
// it (doc_hashes_pending, tail.odin) rather than absorbing against half a
// witness; one that arrives when no pass is coming reloads.
@(private = "file")
index_hash_pass :: proc(idx: ^Line_Index, s: ^base.Source, buf: []u8) {
	CHUNK :: LINE_CKPT_STRIDE
	total := s.len
	for i := 0; i < total; {
		if intrinsics.atomic_load(&idx.cancel) {return}
		when NEWTPAD_TESTS {if index_hash_hook != nil {index_hash_hook(i / CHUNK)}}
		wend := min(i + len(buf), total)
		if base.src_read(s, i, buf[:wend - i], stream = true) != wend - i {return}
		for j := 0; j < wend - i; j += CHUNK {
			b := buf[j:min(j + CHUNK, wend - i)]
			// False: two reads of the stride disagree; the source is hard now and
			// the frame loop reacts (doc_fault_pending).
			if !plat.file_source_note_hash(idx.fsrc, (i + j) / CHUNK, base.stride_hash(b)) {return}
		}
		i = wend
	}
	intrinsics.atomic_store(&idx.hashed, true)
}

// The next key begins a step of its own in the history.
doc_run_end :: proc(doc: ^Document) {
	doc.last_edit = .None
	doc.last_block_run = 0
}

// The tab stopped being the active one (app_activate): a file source releases
// its block cache, up to 8 MB per document. Refills come from the OS
// cache at ~15 us a block when the tab is shown again. NOT a hard source's: a
// frozen document (src_damaged, or a clean one whose file is gone) can never
// refill, and its cached blocks are the only copy of those bytes it has.
doc_deactivate :: proc(doc: ^Document) {
	doc_run_end(doc) // what is typed after a look at another tab is another step
	if doc.fsrc != nil && plat.file_source_state(doc.fsrc) < .Changed {plat.file_source_trim(doc.fsrc)}
}

// Every stride hash of a file source is published: a growth can be verified.
// True for a memory document, which has none to wait for.
doc_hashes_ready :: proc(doc: ^Document) -> bool {
	if doc.fsrc == nil || doc.shash == nil {return true}
	return base.stride_hash_published(doc.shash) >= base.stride_count(doc.pt.src.len)
}

// The hashes are not all published, and the index worker's hash pass is still
// running to publish them: a growth should wait for it (tail.odin).
doc_hashes_pending :: proc(doc: ^Document) -> bool {
	return !doc_hashes_ready(doc) && doc.idx.th != nil && intrinsics.atomic_load(&doc.idx.hashing)
}

// A file-source document's reaction to a hard source (Amendment 2b), once:
//   - clean: reload -- the buffer is the file again;
//   - dirty and pinned: nothing; the source no longer reads the original (and
//     cannot go hard from it);
//   - dirty and not pinned: src_damaged. The source is frozen: what it cached
//     is still served (the old bytes), everything else reads as a gap, and no
//     byte of the new file is ever served. A save to the same path asks first.
// A refusal that left the source NOT hard was a transient sharing violation:
// nothing to do, the next read asks again.
@(private = "file")
doc_source_fault :: proc(doc: ^Document) {
	fs := doc.fsrc
	st := plat.file_source_state(fs)
	if st < .Changed || st == .Frozen || plat.file_source_pinned(fs) {return}
	if !doc.modified {
		if doc_reload(doc) {return}
		// Gone from the path (deleted, renamed and replaced): nothing to reload.
		// Owed: the "file is gone, N MB not available" state. Until then
		// it is a recovered copy -- the cached text, with gaps.
		doc.recovered = true
		doc.disk_gone = !plat.file_stamp(doc.path).ok
	} else {
		doc.src_damaged = true
	}
	find_invalidate(doc)
	plat.file_source_freeze(fs)
}

// --- the first edit of a clean large document -------------------------------------
//
// A document of FILE_SOURCE_THRESHOLD or more that nobody edited reads its text from
// the file, by the file's ID. That file can be gone at any time: replaced, rewritten,
// deleted. While the document is clean this costs nothing, its text is in the file at
// its path. An edit changes that: it needs every byte the user did not type, and a
// document that is edited first and finds out then is one of gaps, which no save and
// no backup can take, with the typed text in it.
//
// The watcher cannot be the answer. It looks once a second, and it looks at the path.
//
// So every edit asks first, before it takes one offset (edit_may_begin,
// table_edit_commit). Never in push_undo: by then the command has read a caret, a
// selection, a line, and a text that is read again under it is another one.
//
// Nothing is asked while the text is Newtpad's own (doc_text_here), nor once the
// document is modified: then the copy that secures the original is under way.
Source_Fresh :: enum u8 {
	Ready, // every byte can be read, and every offset names what it did
	Reread, // the text was read again from the path, and it is or may be another one
	Gone, // nothing at the path either: what is left is the cache
}

when NEWTPAD_TESTS {
	// The document and revision asked about last, and how often an edit of an
	// unsecured text began without asking (push_undo, doc_set_encoding).
	g_edit_asked:     struct {
		d:   ^Document,
		rev: u64,
	}
	g_edit_unchecked: int
	edit_check_asked :: proc(doc: ^Document) {
		if !doc.modified && !doc_text_here(doc) && (g_edit_asked.d != doc || g_edit_asked.rev != doc.revision) {g_edit_unchecked += 1}
	}
}

@(optimization_mode = "favor_size")
doc_source_fresh :: proc(d: ^Document) -> (r: Source_Fresh) {
	if d == nil || d.modified || doc_text_here(d) {return .Ready}
	when NEWTPAD_TESTS {defer g_edit_asked = {d, d.revision}}
	was, column := d.disk_stamp, block_active(d)
	switch plat.file_source_look(d.fsrc) {
	case .Same:
		return .Ready
	case .Grown:
		// A log. Lines that the document has already, and new ones, change nothing the
		// user sees; anything else that grew is another text. A path that names another
		// file now (a log that was rotated by a rename) says nothing about this one, and
		// the copy checks what it reads. So does it while the hashes are not all there.
		if !plat.file_source_same_volume(d.fsrc, d.disk_stamp) {return .Ready}
		now := plat.file_stamp_id(d.path)
		if !now.ok || !plat.file_stamp_same_file(now, d.disk_stamp) || plat.file_stamp_same(now, d.disk_stamp) {return .Ready}
		if doc_hashes_pending(d) {return .Ready}
		// All of it, if that is quick: the edit makes the tab a changed one, and those take
		// no new lines any more.
		for t := base.tick(); doc_absorb_append(d, now); {
			if !d.grows || time.duration_milliseconds(time.tick_since(t)) > 30 {return .Ready}
		}
	case .Gone:
	}
	cell := table_cell_take(d)
	defer table_cell_put(d, &cell)
	// A program that saves by deleting first has no file there for a moment.
	for i in 0 ..< 3 {
		if i > 0 {time.sleep(30 * time.Millisecond)}
		if doc_reload(d) {
			// The very file the tab last read or wrote: the same bytes, and only the one it
			// read them from was gone. A column selection does not survive a reload.
			return .Ready if plat.file_stamp_same(was, d.disk_stamp) && !column else .Reread
		}
		if d.disk_gone {break} // the watcher has said so, after a second look of its own
	}
	return .Gone
}

// A read of the original came back short (the file changed underneath a file
// source). Main thread only; idempotent. A memory original cannot refuse a read,
// so there is nothing to do for one.
doc_recover_from_fault :: proc(doc: ^Document) {
	if doc.fsrc != nil {doc_source_fault(doc)}
}

// True if a read of the original came back short on the main thread, the index
// worker or the search worker. The buffer flag is this document's own, so a
// fault on a background tab never recovers whichever document happens to be
// active.
doc_fault_pending :: proc(doc: ^Document) -> bool {
	// A file source that went hard and has not been reacted to (frozen) counts
	// even when no read faulted yet: a pin that saw the change, or a check after
	// a read whose bytes were then discarded (Amendment 2e).
	if doc.fsrc != nil {
		st := plat.file_source_state(doc.fsrc)
		if (st == .Changed || st == .Io_Error) && !plat.file_source_pinned(doc.fsrc) {return true}
	}
	return base.pt_take_fault(&doc.pt) || intrinsics.atomic_load(&doc.idx.fault) || search_faulted(doc)
}

// --- the pin ----------------------------------
//
// THE RULE: a document with unsaved edits never depends on bytes another
// program can change. A file-source document that becomes modified starts
// copying its original into a private spool (plat.file_source_pin_start); when
// the copy completes the source reads only the spool. Driven from the frame
// loop, once per frame for every tab, not from push_undo: every path that sets
// `modified` is then caught, and nothing about an edit waits on disk.
//
// Until the copy completes the document is protected by detection only: a
// change the source sees makes it src_damaged (doc_source_fault), never a mix.
// A pin that could not start for want of space leaves the document unprotected
// and says so in the status bar; one that saw the source change is src_damaged.
// A no-op for every document that is not a file source -- which, until T8, is
// every real one.
doc_pin_poll :: proc(d: ^Document) {
	fs := d.fsrc
	if fs == nil {return}
	st, _, _, why := plat.file_source_pin_poll(fs)
	switch st {
	case .None:
		if !d.modified || d.src_damaged {return}
		when NEWTPAD_TESTS {if doc_pin_disabled {return}}
		spool, ok := spool_path_new()
		if !ok {return}
		plat.file_source_pin_start(fs, spool)
	case .Failed:
		switch why {
		case .Source_Changed:
			if d.modified && !d.src_damaged {
				d.src_damaged = true
				find_invalidate(d)
				plat.file_source_freeze(fs)
			}
		case .No_Space, .Spool, .Write:
			doc_pin_retry(d, why)
		case .None, .Canceled:
		}
	case .Running, .Done:
	}
}

// A SAVE MUST NEVER COST THE UNDO HISTORY. Every undo and redo snapshot is a
// piece tree whose original pieces are offsets into the file as it was opened,
// and a save over that file replaces it: no handle can reach those bytes again.
// So before a save to the document's own file, the original is secured in the
// spool -- started now if it never was, waited for if it is copying -- and the
// source reads the spool from then on; the save then changes nothing the history
// can see. Blocks the main thread for the rest of the copy, which the save itself
// (a full write of the document) would cost about the same again.
//
// False when it could not be secured: the pin is off (the test switch), failed
// for a reason that does not go away (the original changed), or failed again on
// a retry. The save still goes ahead -- the user's bytes matter more than their
// history -- and the document is read again at its end (doc_save_reread).
doc_pin_settle :: proc(d: ^Document) -> bool {
	fs := d.fsrc
	if fs == nil {return true}
	if !doc_pin_ask(d) {return false}
	for {
		st, _, _, _ := plat.file_source_pin_poll(fs)
		if st != .Running {break}
		time.sleep(time.Millisecond)
	}
	return plat.file_source_pinned(fs)
}

// The copy is done, or it runs now: started when it never was, or when it failed for a
// reason that can go away. Does not wait.
doc_pin_ask :: proc(d: ^Document) -> bool {
	fs := d.fsrc
	if plat.file_source_pinned(fs) {return true}
	when NEWTPAD_TESTS {if doc_pin_disabled {return false}}
	st, _, _, _ := plat.file_source_pin_poll(fs)
	if st == .Failed && !plat.file_source_pin_reset(fs) {return false}
	if st == .None || st == .Failed {
		spool, ok := spool_path_new()
		if !ok || !plat.file_source_pin_start(fs, spool) {return false}
	}
	return true
}

// A pin refused for a reason that can go away -- the volume was full, the spool
// could not be made or written -- is tried again rather than left unprotected
// for the rest of the session. Bounded: at most once per PIN_RETRY_MS. A full
// volume is retried every interval (pin_start's free-space check is one call
// and writes nothing, so "space was freed" is exactly that check passing); a
// spool failure only after another edit, since each try may write gigabytes
// before failing the same way again.
PIN_RETRY_MS :: 60_000
when NEWTPAD_TESTS {
	// pintest shortens the interval instead of waiting a minute.
	pin_retry_ms := PIN_RETRY_MS
} else {
	pin_retry_ms :: PIN_RETRY_MS
}

@(private = "file")
doc_pin_retry :: proc(d: ^Document, why: plat.Pin_Fail) {
	if !d.modified || d.src_damaged {return}
	if d.pin_failed_at == {} {
		// First sight of this failure: the interval starts now.
		d.pin_failed_at = base.tick()
		d.pin_failed_rev = d.revision
		return
	}
	if time.duration_milliseconds(time.tick_since(d.pin_failed_at)) < f64(pin_retry_ms) {return}
	if why != .No_Space && d.revision == d.pin_failed_rev {return}
	d.pin_failed_at = {}
	d.pin_retries += 1
	if plat.file_source_pin_reset(fs = d.fsrc) {doc_pin_poll(d)}
}

// Start the copy, if it was never started, and do not wait for it.
doc_pin_begin :: proc(d: ^Document) {
	when NEWTPAD_TESTS {if doc_pin_disabled {return}}
	if st, _, _, _ := plat.file_source_pin_poll(d.fsrc); st != .None {return}
	if spool, ok := spool_path_new(); ok {plat.file_source_pin_start(d.fsrc, spool)}
}

// Is the pin copying? (done, total) for the status bar's progress.
doc_pin_progress :: proc(d: ^Document) -> (running: bool, done, total: i64) {
	if d.fsrc == nil {return}
	st, dn, tot, _ := plat.file_source_pin_poll(d.fsrc)
	return st == .Running, dn, tot
}

// A dirty file-source document that could not be secured for a reason other
// than the source changing: no space, or the spool could not be made. Not
// damaged -- the original is intact -- but not protected either.
doc_pin_refused :: proc(d: ^Document) -> (refused: bool, why: plat.Pin_Fail) {
	if d.fsrc == nil || !d.modified || d.src_damaged {return}
	st, _, _, w := plat.file_source_pin_poll(d.fsrc)
	return st == .Failed && w != .Source_Changed && w != .Canceled, w
}

// Save the buffer to `path`, re-encoded to the file's original encoding
// (UTF-16 and UTF-8 alike keep or omit their BOM as opened). Atomic write.
doc_save :: proc(doc: ^Document, path: string) -> bool {
	return doc_save_err(doc, path) == .None
}

// Returns why the save failed so the caller can tell the user. A save that fails
// silently is a data-loss bug: the user believes the file is written.
//
// Streamed in rune-aligned chunks rather than collect-whole + encode-whole: those
// were two full-buffer allocations on the main thread (~4-6 GB transient for a
// 2 GB doc, a real OOM). Now the peak is one chunk. UTF-8 writes the buffer bytes
// directly; other encodings transcode a chunk at a time and free it immediately.
SAVE_CHUNK :: 1 << 20

when NEWTPAD_TESTS {
	// Runs between the commit and the stamp in doc_save_err, so a test can make
	// "another program appended in that gap" happen every time. nil outside the
	// one test that sets it.
	save_commit_hook: proc(path: string)
}

// The odd last byte of the file a tab was built for, read before the first save goes over
// it. A file that is away or cannot be read has not answered: it is asked again. Only from the version the tab came from: another program's file has an
// end of its own, and a tab that is marked changed has the stamp of that other version.
// And only when the file itself is UTF-16, of either kind: the user may have set it for a
// file that is not, and the last byte of a UTF-8 file is a character.
@(private = "file")
doc_form_settle :: proc(doc: ^Document) {
	if !doc.form_unknown || doc.disk_changed || doc.path == "" {return}
	r, st, ok := plat.file_reader_open(doc.path)
	if !ok {return}
	defer plat.file_reader_close(&r)
	if !plat.file_stamp_same(st, doc.disk_stamp) {return}
	head: [base.SNIFF]u8
	b: [1]u8
	n := plat.file_reader_read(&r, 0, head[:])
	if n <= 0 || plat.file_reader_read(&r, st.size - 1, b[:]) != 1 {return}
	doc.form_unknown = false
	is, mark := base.detect_encoding(head[:n])
	doc.saved_enc, doc.saved_bom = is, mark > 0
	if st.size % 2 != 0 && (is == .UTF16LE || is == .UTF16BE) {doc.odd, doc.odd_byte = true, b[0]}
}

// Would a save leave the odd last byte of a UTF-16 file out? Only UTF-16 has a place for it.
doc_odd_lost :: proc(doc: ^Document) -> bool {return doc.odd && doc.enc != .UTF16LE && doc.enc != .UTF16BE}

// How many characters a save in the tab's encoding would lose: the ones that
// Windows-1252 does not have; for UTF-16 the bytes that are no text; for UTF-8 the halves
// of a surrogate pair, when the file on disk is not UTF-8 with them in it already; for any
// but UTF-16 the odd last byte of a UTF-16 file. Not zero: ask before the save.
doc_save_lost :: proc(doc: ^Document) -> (lost: int) {
	doc_form_settle(doc)
	if doc_odd_lost(doc) {lost = 1}
	if doc.enc == .UTF8 {return lost + (doc_halves(doc) if doc.saved_enc != .UTF8 || doc.halves_out else 0)}
	buf: [16 * 1024]u8
	for pos := 0; pos < doc.pt.length; {
		n := base.pt_read_ex(&doc.pt, pos, buf[:], true)
		if n == 0 {break}
		if pos + n < doc.pt.length { // keep a character whole
			if a := base.utf8_complete_len(buf[:n]); a > 0 {n = a}
		}
		lost += base.encode_lossy_count(buf[:n], doc.enc)
		pos += n
	}
	return
}

// How many halves of a surrogate pair the text has (encoding.odin, base: three bytes each,
// ED A0..BF xx). UTF-8 has no form for them: a program that reads such a file sees other
// letters, and so does Newtpad, when little else in it says that it is UTF-8. `at` gets
// their places.
@(private = "file")
doc_halves :: proc(doc: ^Document, at: ^[dynamic]int = nil) -> (n: int) {
	buf: [16 * 1024]u8
	for pos := 0; pos < doc.pt.length; {
		got := base.pt_read_ex(&doc.pt, pos, buf[:], true)
		if got == 0 {break}
		for i := 0; i + 2 < got; i += 1 {
			if buf[i] != 0xED || buf[i + 1] & 0xE0 != 0xA0 || buf[i + 2] & 0xC0 != 0x80 {continue}
			n += 1
			if at != nil {append(at, pos + i)}
		}
		if pos + got >= doc.pt.length {break}
		pos += max(got - 2, 1) // one can lie across the end; two bytes are never a whole one
	}
	return
}

// Each half becomes U+FFFD, as the question before the save said: one undo step. Both have
// three bytes, so nothing else moves. False without memory: nothing changed.
doc_halves_replace :: proc(doc: ^Document) -> bool {
	_, temp := edit_mem_begin()
	at := make([dynamic]int, 0, 16, temp)
	n := doc_halves(doc, &at)
	if edit_mem_refused() || len(at) != n {return false}
	if n == 0 {return true}
	cursor, anchor := doc.cursor, doc.anchor
	if !doc_batch_begin(doc, .Replace) {return false}
	for p in at {doc_replace_range(doc, p, 3, {0xEF, 0xBF, 0xBD})}
	if !doc_batch_end(doc, n) {return false}
	doc.cursor, doc.anchor = cursor, anchor
	doc.halves_out = true
	return true
}

// THE FIRST STEP OF EVERY SAVE. A large file is read in blocks from the file itself
// (Document.fsrc), and a save to that very file replaces it: from then on nothing
// can read the old one, and every block that is not in memory is a gap. So:
//
//   nothing  The document is not edited and the file is still exactly the one it
//            read or wrote: a save would put the same bytes back. Nothing is written,
//            and the save has succeeded. (Securing the original first instead would
//            copy the whole file, 4 GB of a 4 GB log, to write what is there
//            already. The file keeps its old time. A small file is in memory, needs
//            none of this, and is written.)
//   reread   The original could not be secured before the write (doc_pin_settle: no
//            room for the copy), or was lost before it: the save must end with
//            doc_save_reread.
//
// With neither, the document reads its private copy and the save changes nothing for
// it. That holds with no undo history too: the text itself is in the file.
//
// "Another file" (Save As) by identity, not spelling (save_same_file): an alias is
// this file.
doc_save_before :: proc(doc: ^Document, path: string, t: plat.Save_Target) -> (nothing, reread: bool) {
	if doc.fsrc == nil {return}
	if doc.src_damaged || doc.recovered {return false, true}
	if doc_save_nothing(doc, path) {return true, false}
	if save_same_file(doc, path) == .Different {
		// The new file is the tab's from now on, and the old one is nobody's: a program
		// may empty or delete it an hour later, and the watcher looks at the new path. So
		// the text must not hang on it. Untouched, the tab reads the new file, which holds
		// the same bytes. With a history that needs the old one, that is secured, as for
		// a save over it.
		if doc.modified || len(doc.undo) > 0 || len(doc.redo) > 0 {return false, !doc_pin_settle(doc)}
		if plat.save_target_near(t) {return false, true}
		// From any other drive the new file would be read into memory whole, now. The
		// old one is near: copy that, on the side.
		doc_pin_begin(doc)
		return
	}
	return false, !doc_pin_settle(doc)
}

// Only while the text is not in Newtpad's hands: there is nothing to copy for one
// that is, and a stamp that looks right is no proof of what the file holds.
doc_save_nothing :: proc(doc: ^Document, path: string) -> bool {
	if doc_text_here(doc) || doc.src_damaged || doc.recovered || doc.modified || doc.disk_changed || !doc.disk_stamp.ok || !save_same_path(path, doc.path) {return false}
	return plat.file_stamp_same(plat.file_stamp_id(path), doc.disk_stamp)
}

// THE LAST STEP of a save that doc_save_before said `reread` about: the file holds the
// text now, and the document's source reads a file that is gone. Read it again, as
// any file, before anything else can touch the document: one key typed first would
// make it a modified document full of gaps, which no save and no backup can take.
// The undo history goes; its older states name bytes that are nowhere any more.
//
// The new file can be held for a moment (a scanner), so this tries for a fifth of a
// second. If it cannot be read even then, the tab is unsaved and damaged, and says so.
doc_save_reread :: proc(doc: ^Document) {
	for i in 0 ..< 5 {
		if i > 0 {time.sleep(40 * time.Millisecond)}
		if doc_reload(doc) {return}
	}
	doc.recovered = false
	doc.src_damaged, doc.modified = true, true
	doc.pieces_rev, doc.pieces_seen = doc.revision, true // the file has it all until the next edit
}

doc_save_err :: proc(doc: ^Document, path: string) -> plat.Write_Error {
	return doc_save_to(doc, path, plat.save_target(path)).err
}

// Save the document as `path`: the name the tab has from then on. The bytes go to
// `t.real` (plat.save_target), which is another file when `path` is a link, and the
// stamp the tab keeps is that file's -- what the watcher and the next start read
// through the link.
@(optimization_mode = "favor_size")
doc_save_to :: proc(doc: ^Document, path: string, t: plat.Save_Target, app: ^App = nil, expect := plat.Commit_Expect{}) -> (out: Save_Outcome) {
	if t.err != .None {return {err = t.err, code = t.code}}
	if doc_unread(doc) {return {err = .Incomplete}}
	// What an earlier save left behind for this file, whichever way it is written now.
	half := half_saved_of(t)
	nothing, reread := doc_save_before(doc, path, t)
	if nothing {return {}}
	doc_save_form(doc)
	what := save_text(doc)
	// The path first: without it the tab would lose the name of the file it has just
	// written. (`path` may alias doc.path, so it is copied before that one is freed.)
	newpath := strings.clone(path)
	if len(newpath) != len(path) {return {err = .Incomplete}}

	// `sum`: how many bytes the file holds the instant the save lands, and so what
	// its stamp must say, and their hash (below).
	sum: Save_Sum
	into := t.in_place
	if !into {
		sum, out = doc_save_beside(doc, path, t, expect)
		into = out.err == .Create_Temp && t.exists && plat.save_beside_refused(t.real, out.code)
	}
	if into {sum, out = doc_save_into(doc, path, t, &half, expect)}
	doc_save_failed(doc, path, t, &out)
	if out.err != .None {
		delete(newpath)
		return
	}
	doc_save_landed(doc, app, newpath, t, what, sum, half, reread)
	return {}
}

// The text and its form as a save writes them: which state of the tab it is.
Save_Text :: struct {
	form:               Save_Form,
	state_id, revision: u64,
	length:             int,
}

save_text :: proc(d: ^Document) -> Save_Text {return {save_form(d), d.state_id, d.revision, d.pt.length}}

// Is it still what the tab has?
save_text_same :: proc(d: ^Document, s: Save_Text) -> bool {
	return d.state_id == s.state_id && d.pt.length == s.length && save_form(d) == s.form
}

// Before the first byte: how the file is to be written.
doc_save_form :: proc(doc: ^Document) {
	doc_form_settle(doc)
	// A BOM-less UTF-16 document keeps its bytes only when the next open will
	// read them as the same encoding. When it would not (a short file, a start
	// in Cyrillic, Greek or CJK, often one the user reopened as UTF-16 by hand),
	// the BOM goes in, or the next open shows mojibake and a save then damages it.
	if !doc.had_bom && (doc.enc == .UTF16LE || doc.enc == .UTF16BE) {
		probe: [base.UTF16_BOM_PROBE]u8
		pn := base.pt_read(&doc.pt, 0, probe[:min(len(probe), doc.pt.length)])
		if pn < doc.pt.length {if a := base.utf8_complete_len(probe[:pn]); a > 0 {pn = a}}
		if base.utf16_needs_bom(probe[:pn], doc.enc) {doc.had_bom = true}
	}
}

// After the write, with whatever it came to: the reason in the words that a person can use,
// and the file that a commit left behind (.Kept).
@(optimization_mode = "favor_size")
doc_save_failed :: proc(doc: ^Document, path: string, t: plat.Save_Target, out: ^Save_Outcome) {
	if out.err == .Create_Temp {out.err = plat.write_begin_error(t.real, out.code)}
	if out.err == .Write || (out.err == .Flush && plat.write_error_of(out.code, .Flush) == .Disk_Full) {out.err = plat.write_error_of(out.code, out.err)}
	if (out.err == .None || out.err == .Kept) && doc.save_kept != "" {
		if plat.file_stamp_same(plat.file_stamp_id(doc.save_kept), doc.save_kept_stamp) {plat.file_delete(doc.save_kept)}
		delete(doc.save_kept)
		doc.save_kept = ""
	}
	if out.err == .Kept {
		doc.save_kept, doc.save_kept_stamp = strings.clone(out.kept), plat.file_stamp_id(out.kept)
		// The tab's file is gone: no undo makes the tab clean.
		if save_same_path(path, doc.path) {doc.saved_id, doc.modified = STATE_NONE, true}
	}
}

// THE FILE HOLDS THE TEXT `what`: everything that follows from it, in one step. `newpath` is
// the tab's from now on. The tab's own text can be a newer one (save_run.odin): then it is
// unsaved, and nothing of what was made since is touched.
@(optimization_mode = "favor_size")
doc_save_landed :: proc(doc: ^Document, app: ^App, newpath: string, t: plat.Save_Target, what: Save_Text, sum: Save_Sum, half: Half_Saved, reread: bool) {
	same := save_text_same(doc, what)
	doc.form_unknown = false // the file is the tab's own now
	if what.form.enc != .UTF16LE && what.form.enc != .UTF16BE {doc.odd = false} // ...and does not have the byte any more
	path_changed := doc.path != newpath
	// The old name goes last: `t.real` can be that very memory, when the caller saves to
	// doc.path, and the stamp below is asked by it.
	old_path := doc.path if doc.path_owned else {}
	defer delete(old_path)
	doc.path = newpath
	doc.path_owned = true
	doc.saved_id = what.state_id
	doc.saved_enc, doc.saved_bom = what.form.enc, what.form.bom
	doc.saved_len = what.length
	doc.modified = !same
	// The saved text is a state an undo can stop at: a run of typing or of column
	// presses that went on over it would undo past it in one step. (With a newer text the
	// run ended when the save began.)
	if same {doc_run_end(doc)}
	// The backup holds an older text than the file now does: nothing may name it
	// (session_save's failed-write path, the crash journal) as this tab's text. One that
	// was written since the save began is newer.
	if same || doc.backup_rev <= what.revision {doc.backup_good = false}
	backup_run_void(doc)
	// Its file goes too: a process that ends before the next session.txt would start again
	// with that older text, as unsaved.
	if same {backup_drop(doc.backup_slot)}
	when NEWTPAD_TESTS {if save_commit_hook != nil {save_commit_hook(t.real)}}
	// Record the file as we just left it, or the watcher reports our own write
	// as an external change on its next pass. The mtime and the ID are read
	// back (the ID once per save, through a handle: plat.file_stamp_id), but the
	// SIZE is the one we wrote. The read-back happens after the commit, and a
	// line another program appends in between would otherwise be counted by the
	// stamp and missing from the buffer: the watcher sees no difference, the
	// line is never shown, and the next save erases it -- the 06-03 shape, on
	// the save side. With the written size, the next poll sees a larger file and
	// the merge absorbs exactly [written, now).
	st := plat.file_stamp_id(t.real)
	if st.ok {st.size = sum.written}
	doc.disk_stamp = st
	doc.disk_changed = false
	doc.disk_gone = false
	doc.appended = 0
	doc.disk_hash = sum.hash
	doc.disk_hash_size = sum.written
	doc.disk_hash_ok = true
	// Whatever the user agreed to overwrite is overwritten now.
	doc.save_over = {}
	doc.save_over_unreadable = false
	// The file is a new file object now (ReplaceFileW or the rename), or the original
	// is in the spool (doc_save_into): so the buffer's original no longer aliases it
	// and pt_read is a real witness for the next growth. The open-time snapshot
	// describes a file that is not there any more, and so do the stride hashes: that
	// witness goes (the memory stays until doc_close -- a worker may still be
	// publishing into it).
	verify_snap_free(&doc.vsnap)
	doc.shash = nil
	if path_changed {doc_type_resolve(doc, .Path_Changed)} // Save As: the name may say something new
	if same {pieces_done(doc)}
	if reread {doc_save_reread(doc)}
	half_saved_drop(app, half) // last: the document can have read its text from the copy
}

// Materialize the buffer as a string (debug/test only; leaks).
doc_debug_string :: proc(doc: ^Document) -> string {return string(base.pt_collect(&doc.pt))}

// The text of the line starting at `start` (no trailing newline). ok = false,
// and no text, when a read was refused: zeros are not the line's text.
doc_line_text :: proc(doc: ^Document, start: int, allocator := context.allocator) -> (text: string, ok: bool) {
	end, known := base.pt_line_end_ex(&doc.pt, start)
	if !known {return "", false}
	buf := make([]u8, end - start, allocator)
	base.pt_read(&doc.pt, start, buf)
	return string(buf), true
}

doc_line_count :: proc(doc: ^Document) -> int {
	lc := intrinsics.atomic_load(&doc.idx.line_count)
	// nl_delta is only meaningful once the base count over the original is done.
	return lc + doc.nl_delta if intrinsics.atomic_load(&doc.idx.done) else lc
}

// Index of the last checkpoint whose offset is <= `at`, or -1 if there is none.
//
// A search, not a division, because the repaired array (Line_Index.ckpt_doc) is
// no longer on the stride grid: every insert below an entry moves it and every
// delete that swallows one removes it. Sortedness is what survives, and it
// survives by construction -- ckpt_repair's three cases are each monotone in
// `offset`, exactly as bookmarks_shift_replace's are, so no entry can overtake
// its neighbor and no re-sort is needed.
//
// Deliberately the same lower-bound shape as bookmark_find rather than a second
// idiom for the same job.
@(private = "file")
ckpt_at_or_below :: proc(ck: []Line_Ckpt, at: int) -> int {
	lo, hi := 0, len(ck)
	for lo < hi {
		mid := (lo + hi) / 2
		if ck[mid].offset <= at {lo = mid + 1} else {hi = mid}
	}
	return lo - 1
}

// 0-based line number containing byte `at` (a DOCUMENT offset, the same space
// doc.cursor and doc.top live in).
//
// Bounded, and that is the point of it. The checkpoint at or before `at` is found
// without touching the buffer, and the forward newline count from it reads at
// most CKPT_SCAN_CAP bytes. It never walks from byte 0 -- which is what the table
// view's row-number gutter, the zebra parity and the sort each needed and none of
// them could have.
//
// TWO MODES, and which one is running is the whole subtlety of this procedure:
//
//   - `ckpt_doc` set: the array has been repaired into DOCUMENT coordinates by
//     every edit since the index finished (ckpt_repair). Offsets are no longer on
//     the stride grid, so the entry is found by search; the bound is the explicit
//     CKPT_SCAN_CAP rather than the stride; and edit_floor is not consulted at
//     all, because there is no divergence left for it to describe. This is the
//     mode an edited-and-saved buffer runs in, and it is the whole point of the
//     repair: editing one cell used to blank every row number below it, and
//     saving did not bring them back.
//
//   - `ckpt_doc` clear: the original scheme unchanged. Entries are on the grid in
//     `content`'s coordinates, so the index is a division, and edit_floor gates
//     everything at or above the lowest edit. This is the mode a document is in
//     while the worker is still scanning -- and permanently, for a document that
//     was edited DURING that scan, since nothing recorded what to repair by.
//
// `exact = false` means "the index cannot answer this", and every caller must
// draw NOTHING rather than a plausible number. This is the project notes
// Shape A -- a bounded scan reporting a confident wrong answer -- and returning
// the flag is the whole reason this signature has two results. The ways to get it:
//
//   - the worker has not reached `at` (no checkpoint covers it, or none exist);
//   - `at` is past the end of the buffer (of `content`, in the unrepaired mode);
//   - unrepaired only: the buffer has been edited at or below `at`, so document
//     offsets and the indexed original's offsets no longer describe the same
//     bytes. Edits below an untouched prefix (a log growing at its tail, a table
//     cell edited further down) leave that prefix exact -- see edit_floor;
//   - repaired only: the nearest checkpoint below `at` is further than
//     CKPT_SCAN_CAP away, which is what a huge paste or a huge cut leaves behind;
//   - a read of the file-backed original was refused, so the bytes counted are not the
//     file's (see the fault check below the scan).
//
// MAIN THREAD ONLY. Not merely because of edit_floor: this reads the `ckpts`
// SLICE HEADER, which doc_index_start swaps and frees. A worker calling it would
// race the header rather than the entries, which the publishing scheme does not
// defend against and could not.
//
// Note what it is NOT: it does not add nl_delta the way doc_line_count does. A
// total can be corrected forward by a net newline count; a position cannot,
// because which side of the edit `at` falls on decides whether the correction
// applies at all. Refusing is the honest answer and the two mechanisms above keep
// the refusal narrow.
doc_line_no_at :: proc(doc: ^Document, at: int) -> (line_no: int, exact: bool) {
	idx := &doc.idx
	if at < 0 {return 0, false}
	// Loaded before the entry is touched: everything below index `n` is complete
	// and will not be rewritten, so the plain reads that follow are ordered behind
	// this load. See index_worker for the publishing side. In the repaired mode
	// the worker is long gone and this is ckpt_repair's own compacted count, stored
	// through the same atomic so there is one field rather than two.
	n := intrinsics.atomic_load(&idx.ckpt_n)
	if n == 0 {return 0, false}
	ck: Line_Ckpt
	scan_cap: int
	if idx.ckpt_doc {
		// The document's own length, not idx.total: a buffer that has grown
		// past the original it was opened from is exactly the case this mode
		// exists for, and refusing on the original's length would blank every row
		// a log or a paste added.
		if at > doc.pt.length {return 0, false}
		j := ckpt_at_or_below(idx.ckpts[:n], at)
		// Entry 0 sits at offset 0 and no repair rule can move it (`offset <= at`
		// is the untouched case and 0 <= at for every edit), so this cannot trip
		// while the array behaves -- checked anyway, for the same reason the bound
		// below is checked rather than argued.
		if j < 0 {return 0, false}
		ck = idx.ckpts[j]
		scan_cap = CKPT_SCAN_CAP
	} else {
		if at > idx.total || at > idx.edit_floor {return 0, false}
		k := at / LINE_CKPT_STRIDE
		if k >= n {
			// `at` is past the last published checkpoint. One case is legitimate: a
			// query at exactly len(content) on a finished index rounds up into a
			// stride that holds no bytes and so never got a checkpoint of its own.
			// Answer that from the last one -- still under a stride of scanning,
			// since the final checkpoint is at most one stride below the end. Refuse
			// everything else, which is the worker simply not being there yet.
			if !intrinsics.atomic_load(&idx.done) {return 0, false}
			k = n - 1
		}
		ck = idx.ckpts[k]
		scan_cap = LINE_CKPT_STRIDE
	}
	// What actually bounds the scan below, checked here rather than argued from
	// the worker's invariants. In the unrepaired mode it cannot trip while the
	// index behaves (entry k sits at k*LINE_CKPT_STRIDE and `done` is published
	// after every entry); in the repaired mode it is the ONLY thing standing
	// between a large paste and an unbounded walk. Either way, a bounded scan
	// whose bound lives in another procedure is the design's Shape A waiting to happen --
	// the last four instances were all a scan that could not tell it had been
	// handed the wrong floor.
	if at < ck.offset || at - ck.offset > scan_cap {return 0, false}
	// Through the piece tree rather than idx.content directly: a file-backed
	// original is read through its source, and pt_read is where that lives. It
	// is also the read that matches `at`'s space -- exact against document offsets
	// by the edit_floor gate above.
	c := count_newlines(doc, ck.offset, at - ck.offset)
	// ...and that read can come back SHORT AND SILENT. A file source refuses a
	// read once the file changed underneath it, read_rec zero-fills and sets
	// pt.fault (base/piecetable.odin) -- so a file truncated underneath us yields a
	// too-low newline count with nothing in `c` to say so. Returning it as exact
	// is the project notes Shape A in the one procedure whose second result
	// exists to prevent it. PEEKED via pt_faulted, never taken: doc_fault_pending
	// is what arms the recovery, and consuming the flag here would leave the
	// document unrecovered.
	//
	// This is deliberately stricter than the rest of the tree, and the difference
	// is worth naming because doc_apply_region's comment argues the other way:
	// every OTHER reader of a faulted region only DISPLAYS it, for the one frame
	// before recovery runs, so a stale glyph is the whole cost. `exact` is not a
	// pixel -- it is an explicit promise the caller ACTS on, and the row-number
	// gutter draws that number as fact with no way to know it is wrong.
	//
	// idx.fault is the worker's own copy of the same event: it aborted mid-chunk
	// on a page it could not read, so its published checkpoints describe bytes
	// that have since changed. Both flags clear when the document is re-indexed
	// over recovered private memory (doc_recover_from_fault).
	if base.pt_faulted(&doc.pt) || intrinsics.atomic_load(&idx.fault) {return 0, false}
	return ck.line_no + c, true
}

doc_index_done :: proc(doc: ^Document) -> bool {return intrinsics.atomic_load(&doc.idx.done)}
doc_index_faulted :: proc(doc: ^Document) -> bool {return intrinsics.atomic_load(&doc.idx.fault)}
doc_index_progress :: proc(doc: ^Document) -> f32 {
	if doc.idx.total == 0 {return 1}
	return f32(intrinsics.atomic_load(&doc.idx.indexed)) / f32(doc.idx.total)
}

// --- small buffer helpers ---

@(private = "file")
byte_at :: proc(doc: ^Document, i: int) -> u8 {
	one: [1]u8
	base.pt_read(&doc.pt, i, one[:])
	return one[0]
}

count_newlines :: proc(doc: ^Document, pos, count: int) -> (c: int) {
	buf: [4096]u8
	p, remaining := pos, count
	for remaining > 0 {
		n := base.pt_read(&doc.pt, p, buf[:min(len(buf), remaining)])
		if n == 0 {break}
		for k in 0 ..< n {if buf[k] == '\n' {c += 1}}
		p += n
		remaining -= n
	}
	return
}

// The status bar's character count over [pos, pos+count), and the newlines in the
// same pass. One character is one Right-arrow step (base.whole_step); one that starts on \r or
// \n counts none, which covers LF, CRLF (doc_cursor_right's two-byte step lands on both)
// and a lone CR. One that starts before the end and runs past it counts, as the arrow
// press that crosses the end would.
@(private = "file")
count_sel_chars :: proc(doc: ^Document, pos, count: int) -> (chars, newlines: int) {
	buf: [4096]u8
	end := min(pos + count, doc.pt.length)
	walk: base.Whole_Walk
	for p := pos; p < end; {
		n := base.pt_read(&doc.pt, p, buf[:min(len(buf), doc.pt.length - p)])
		if n == 0 {break}
		i := 0
		for i < n && p + i < end {
			if n - i < base.CHAR_MAX && i > 0 && p + n < doc.pt.length {break} // read on from here
			b := buf[i]
			if walk.plain && b >= 0x20 && b < 0x7F { 	// the ordinary letter
				chars += 1
				i += 1
				continue
			}
			if b == '\n' {newlines += 1}
			ch := base.char_at(buf[i:n])
			if base.whole_step(&walk, ch.r) && b != '\n' && b != '\r' {chars += 1}
			i += ch.size
		}
		p += i
	}
	return
}

// --- bookmarks ---
//
// Stored on the Document as sorted byte offsets of line starts (see the field's
// comment for why offsets). Everything below exists to keep two properties true:
// the list stays sorted with no duplicates, and every entry is still a real line
// start after any edit.
//
// The edit half of that is the whole difficulty of the feature, and it is solved
// the way find_invalidate and apply_snapshot solve the same shape for the match
// list and the column rectangle: ONE seam that every edit already passes through
// (here, pt_edit_replace, which wraps every piece-table mutation in this file),
// plus a cloned set carried on the undo Snapshot. No third mechanism, and in
// particular no per-command bookkeeping -- a command that forgets is exactly how
// the column rectangle went stale before an earlier change.
//
// "One seam" also means one RULE. It was briefly a shift-for-insert and a
// shift-for-delete, and a replace calls both at the same offset -- where the two
// correct halves produced a wrong answer that no invariant could see. See
// bookmarks_shift_replace.

// A bookmark's index in doc.bookmarks, and whether the offset is bookmarked.
// Binary search: the list is sorted by construction.
@(private = "file")
bookmark_find :: proc(doc: ^Document, off: int) -> (idx: int, found: bool) {
	lo, hi := 0, len(doc.bookmarks)
	for lo < hi {
		mid := (lo + hi) / 2
		if doc.bookmarks[mid] < off {lo = mid + 1} else {hi = mid}
	}
	return lo, lo < len(doc.bookmarks) && doc.bookmarks[lo] == off
}

// ONE edit, ONE shift. The range [at, at+n) is about to be replaced by `text`.
// An insert is n == 0, a delete is an empty `text`, and a real replace is both
// AT THE SAME OFFSET -- which is the entire reason this is a single procedure
// and not two.
//
// It WAS two, and the composition was wrong in a way that neither half could be
// blamed for. The delete rule correctly collapses a bookmark sitting at `at + n`
// down onto `at` (the "the line above me was deleted, my line starts there now"
// case); the insert rule then correctly declines to move an offset equal to `at`
// (the "you typed at my line start, that is still my line start" case). Compose
// them at one offset and the bookmark stops on the REPLACEMENT text: Alt+Down
// over a bookmarked line below, a paste over a Shift+Down/triple-click line
// selection, Replace All on any pattern ending in '\n'. The structural invariant
// held throughout -- every entry was still a real line start -- so nothing that
// checked the invariant could see it. The project rules an earlier change's shape exactly: two correct
// functions, wrong result.
//
// The rules, with `m` = len(text):
//
//   b < at            untouched; nothing before it moved.
//   at <= b < at+n    DROPPED. The line start itself is inside the replaced
//                     text, so afterwards the offset would name whatever bytes
//                     moved up into it -- a bookmark silently pointing at a
//                     different line, which is the one outcome worse than losing
//                     it. This is also what makes "delete the bookmarked line"
//                     drop it: that selection runs from the line start, so
//                     b == at.
//   b == at+n (n > 0) The edge the replacement butts against. The bookmarked
//                     line's text now begins at `at + m`, and the entry survives
//                     only if THAT is a line start:
//                       m > 0  -> `text` must END in '\n'. "bravo\n" -> "XX\n"
//                                 keeps the bookmark on the line below; the same
//                                 replace with "XX" merges that line onto the
//                                 replacement's tail, and it is DROPPED.
//                       m == 0 -> `at` must have been a line start. Deleting the
//                                 whole line ABOVE keeps the bookmark (its line
//                                 genuinely begins where the deleted one did);
//                                 Backspace at a bookmarked line start deletes
//                                 just the '\n' from mid-line, joins the two
//                                 lines, and DROPS it. One byte read out of the
//                                 LIVE buffer tells them apart -- which is why
//                                 this must run before the mutation.
//   b == at (n == 0)  A pure insert AT a bookmarked line start leaves it alone.
//                     The byte before `at` is untouched, so `at` is still a line
//                     start afterwards -- whether what was typed was "x" (the
//                     bookmark keeps naming the same line, now one character
//                     longer) or "abc\n" (it names the new line beginning
//                     there). Shifting instead would leave the "x" case one byte
//                     inside its own line, which no row's line start matches, so
//                     the mark would vanish while the entry stayed in the list.
//   otherwise         b += m - n.
//
// Every rule is monotone in `b`, so the list stays sorted and duplicate-free
// without a re-sort: entries before `at` do not move, the one at `at+n` lands on
// `at+m`, and everything past it lands strictly beyond that.
@(private = "file")
bookmarks_shift_replace :: proc(doc: ^Document, at, n: int, text: []u8) {
	m := len(text)
	if (n == 0 && m == 0) || len(doc.bookmarks) == 0 {return}
	// Asked by exactly one case, and only when n > 0, so a plain insert pays for
	// no byte read at all.
	end_is_line_start := false
	if n > 0 {
		end_is_line_start =
			text[m - 1] == '\n' if m > 0 else (at == 0 || (at <= doc.pt.length && byte_at(doc, at - 1) == '\n'))
	}
	keep := 0
	for b in doc.bookmarks {
		switch {
		case b < at:
			doc.bookmarks[keep] = b
			keep += 1
		case n == 0: // pure insert: `b == at` stays put, everything after shifts
			doc.bookmarks[keep] = b if b == at else b + m
			keep += 1
		case b < at + n: // the line start was inside the replaced text -- dropped
		case b == at + n:
			if end_is_line_start {
				doc.bookmarks[keep] = at + m
				keep += 1
			}
		case:
			doc.bookmarks[keep] = b + m - n
			keep += 1
		}
	}
	resize(&doc.bookmarks, keep)
}

// Every piece-table mutation in this file goes through these, so the bookmark
// shift cannot be forgotten at a call site. That is deliberate: the alternative
// -- a bookmarks_shift_* call next to each of the ten base.pt_* calls -- is
// the project rules shape B (a correct function fed the wrong input, or forgotten at
// the eleventh site), and this feature's whole risk is exactly that. Nothing
// outside doc.odin calls base.pt_insert/base.pt_delete; block.odin and
// find.odin's replace both route through doc_replace_range.
//
// pt_edit_replace is the primitive and pt_edit_delete is named sugar over it,
// rather than the other way round: a caller that deletes and then inserts at the
// same offset through two thin wrappers is exactly the bug
// bookmarks_shift_replace's comment describes, so there is no pair of calls that
// can express it.
// Move the line-offset checkpoints across the edit that is ABOUT TO BE APPLIED:
// the document range [at, at+n) is being replaced by `text`.
//
// Only runs once the array is in document coordinates (Line_Index.ckpt_doc); see
// that field for why the promotion happens where it does and why it can never
// happen after an edit has already raced the worker.
//
// MUST run BEFORE the mutation. The line delta needs the newline count of the
// bytes being REMOVED, and after pt_delete those bytes are gone -- counting after
// the fact counts the replacement instead, which is silently right for a pure
// insert and silently wrong for everything else. Same constraint, same reason, as
// bookmarks_shift_replace's byte_at(at-1) read directly below the call site.
//
// The three cases, with m = len(text):
//
//   offset <= at        untouched. Nothing at or before `at` moved, and the
//                       entry's line_no counts newlines STRICTLY BEFORE its
//                       offset -- so an insert exactly AT a checkpoint leaves
//                       both halves of it correct.
//   at < offset < at+n  DESTROYED, and compacted out. The byte the entry names
//                       is being deleted; afterwards the offset would name
//                       whatever moved up into it, which is a checkpoint quietly
//                       describing a different line -- the same outcome
//                       bookmarks_shift_replace drops a bookmark to avoid, and
//                       worse here because nothing downstream would notice.
//   offset >= at+n      offset += m - n, line_no += (newlines in text) -
//                       (newlines removed). The entry lands at at+m for
//                       offset == at+n, which is exactly where those bytes now
//                       begin.
//
// Every case is monotone in `offset`, so the array stays sorted and unique
// without a re-sort and ckpt_at_or_below's binary search stays valid.
@(private = "file")
ckpt_repair :: proc(doc: ^Document, at, n: int, text: []u8) {
	idx := &doc.idx
	if !idx.ckpt_doc {return}
	cnt := intrinsics.atomic_load(&idx.ckpt_n)
	if cnt == 0 {return}
	// The everyday case, and the reason a log tailing at 60 Hz pays nothing: an
	// edit at or past the last checkpoint moves no entry and destroys none. Taken
	// BEFORE the newline counting below, which is the expensive half -- a
	// doc_absorb_append of a 1 MB chunk would otherwise re-scan it for a delta
	// that could not apply to anything.
	if idx.ckpts[cnt - 1].offset <= at {return}
	d_bytes := len(text) - n
	d_lines := 0
	for b in text {if b == '\n' {d_lines += 1}}
	// The bytes on their way out, read from the LIVE buffer. Bounded by the size
	// of the edit, not by the file: a huge cut pays for its own size here, which
	// is what doc_replace_range and replace_sel_raw already pay for nl_delta.
	if n > 0 {d_lines -= count_newlines(doc, at, n)}
	keep := 0
	for k in 0 ..< cnt {
		c := idx.ckpts[k]
		switch {
		case c.offset <= at:
			idx.ckpts[keep] = c
			keep += 1
		case c.offset < at + n: // named a byte inside the replaced range: destroyed
		case:
			idx.ckpts[keep] = Line_Ckpt{offset = c.offset + d_bytes, line_no = c.line_no + d_lines}
			keep += 1
		}
	}
	// Stored through the worker's atomic even though the worker is finished and
	// gone: one field for "entries a reader may look at" rather than two that can
	// disagree. `done` was published before this thread could ever have set
	// ckpt_doc, so there is no writer left to race.
	intrinsics.atomic_store(&idx.ckpt_n, keep)
}

// Give inserted text checkpoints of its own, once the array is in document
// coordinates. Runs right after ckpt_repair, which has already moved every entry
// past the edit to where it will be.
//
// ckpt_repair only ever moves and removes entries, so an insert WIDENS the gap it
// lands in by its own length -- and a gap wider than CKPT_SCAN_CAP is a refusal.
// That made the refusal the comment on CKPT_SCAN_CAP calls "narrow" total for a
// small document: one checkpoint at 0, then a paste or 128 KB of typing, and every
// row number past that point was blank for good. The
// same shape hit a tailed log: doc_absorb_append inserts at the end, so every
// row more than 128 KB past the last checkpoint the opening scan wrote lost its
// number -- exactly the rows a pinned tail view shows.
//
// New entries land at most one stride apart inside [at, at + len(text)), each
// numbered by counting the inserted bytes themselves -- and, when the GAP the
// insert sits in (checkpoint below `at` to the next surviving one, or the new
// end) has grown past CKPT_SCAN_CAP, across the old bytes after the insert as
// well, counted from the buffer at their pre-edit offsets (this runs before the
// mutation: `n` removed, `text` not yet inserted). The first version measured
// only to the end of the INSERT, so repeated inserts at one spot -- three 60 KB
// pastes at the top of a file -- each passed the early-out while together
// widening the gap past the cap, and every number in it went blank. The old-byte
// walk is bounded by the cap too, so the cost is the insert's own length plus at
// most two bounded counts, and only on an insert that needs it.
//
// Every new entry sits strictly between ckpts[j] and the next surviving entry
// (which ckpt_repair placed at or past at + len(text)), so the array stays sorted
// and unique without a re-sort.
@(private = "file")
ckpt_extend :: proc(doc: ^Document, at, n: int, text: []u8) {
	idx := &doc.idx
	if !idx.ckpt_doc || len(text) == 0 {return}
	cnt := intrinsics.atomic_load(&idx.ckpt_n)
	if cnt == 0 {return}
	j := ckpt_at_or_below(idx.ckpts[:cnt], at)
	if j < 0 {return}
	below := idx.ckpts[j]
	end := at + len(text)
	// Post-edit coordinates: ckpt_repair has already moved the entries past the edit.
	next := idx.ckpts[j + 1].offset if j + 1 < cnt else doc.pt.length - n + len(text)
	// The everyday case, and why a keystroke pays nothing: no position inside the
	// insert is a stride past the checkpoint below it, and the gap is still one
	// the lookup can scan.
	wide := next - below.offset > CKPT_SCAN_CAP
	if end - below.offset <= LINE_CKPT_STRIDE && !wide {return}
	// `at` itself is already unnumberable; adding entries above it would answer
	// with a line number this procedure could not have counted.
	if at - below.offset > CKPT_SCAN_CAP {return}
	ln := below.line_no + count_newlines(doc, below.offset, at - below.offset)
	adds := make([dynamic]Line_Ckpt, 0, 8, context.temp_allocator)
	last := below.offset
	for i := 0; i < len(text); {
		p := at + i
		if p - last >= LINE_CKPT_STRIDE {
			append(&adds, Line_Ckpt{offset = p, line_no = ln}) // newlines strictly before p
			last = p
		}
		step := min(len(text) - i, LINE_CKPT_STRIDE - (p - last))
		for b in text[i:i + step] {if b == '\n' {ln += 1}}
		i += step
	}
	// The old bytes after the insert, up to `next`, only once the gap is too wide
	// to scan. A tail itself wider than the cap was already unnumberable before
	// this edit, and counting it would make this insert pay for an arbitrarily
	// large region.
	if wide && next - end <= CKPT_SCAN_CAP {
		shift := n - len(text) // post-edit offset + shift = where the byte is now
		for p := end; p < next; {
			if p - last >= LINE_CKPT_STRIDE {
				append(&adds, Line_Ckpt{offset = p, line_no = ln})
				last = p
			}
			step := min(next - p, LINE_CKPT_STRIDE - (p - last))
			ln += count_newlines(doc, p + shift, step)
			p += step
		}
	}
	k := len(adds)
	if k == 0 {return}
	if cnt + k > len(idx.ckpts) {
		// Main-thread-owned in this mode (the worker finished before ckpt_doc could
		// be set), so the slice can move. Doubling keeps a long tail-follow session
		// from reallocating on every append.
		grown := make([]Line_Ckpt, max(2 * len(idx.ckpts), cnt + k))
		if len(grown) == 0 {return} // no memory: the numbers in this gap stay unknown
		copy(grown, idx.ckpts[:cnt])
		delete(idx.ckpts)
		idx.ckpts = grown
	}
	copy(idx.ckpts[j + 1 + k:cnt + k], idx.ckpts[j + 1:cnt])
	copy(idx.ckpts[j + 1:j + 1 + k], adds[:])
	intrinsics.atomic_store(&idx.ckpt_n, cnt + k)
}

// Take the checkpoint array over from the worker, if it is there to take.
//
// The three conditions are the whole promotion rule. `edit_floor == max(int)` is
// exactly "no edit has ever touched this buffer", so together with a finished
// worker it means the published checkpoints already ARE document offsets and the
// array can be adopted as-is, with nothing to reconcile. Miss either and the
// array describes `content` at some offset the document has already moved, and
// nothing recorded by how much.
//
// Called from the two places that can be the FIRST thing to happen to a clean
// buffer: an edit (pt_edit_replace), and the undo snapshot taken just before one
// (snapshot). Both, not just the edit -- push_undo runs first, so a promotion
// only in pt_edit_replace would let the very first snapshot record "no usable
// index" and undoing all the way back to the opened state would then refuse for
// a document that had never had anything wrong with it.
//
// `whole`: the edit replaces the whole text. Then nothing recorded is needed, because
// nothing of the old text stays: the entry at offset 0 is right in any text, and
// ckpt_extend counts the others from the new bytes. A document edited while the worker
// counted, which has no line numbers above that edit, gets them back here.
ckpt_adopt :: proc(doc: ^Document, whole := false) {
	if doc.idx.ckpt_doc || !intrinsics.atomic_load(&doc.idx.done) {return}
	if doc.idx.edit_floor != max(int) {
		if !whole {return}
		if len(doc.idx.ckpts) == 0 {doc.idx.ckpts = make([]Line_Ckpt, 1)} // an undo took the array along
		if len(doc.idx.ckpts) == 0 {return}
		doc.idx.ckpts[0] = {}
		intrinsics.atomic_store(&doc.idx.ckpt_n, 1)
	}
	doc.idx.ckpt_doc = true
}

// `text` lies in the add arena already, at `span`: edit_begin put it there, with the
// nodes this takes, so nothing here can fail for want of memory. What it asks for on the
// side (more checkpoints) only costs line numbers when it is refused.
@(private = "file")
pt_edit_replace :: proc(doc: ^Document, at, n: int, text: []u8, span: base.Span) {
	// The one place every edit passes through, so the one place the line index's
	// checkpoints can be kept honest across an edit.
	//
	// The promotion first, and it reads edit_floor BEFORE the line below lowers
	// it -- see ckpt_adopt.
	// Any write that is not a pure append at the end can move an offset a context
	// menu captured -- see offset_epoch. Measured against the length BEFORE this
	// write, so an append (at == length, nothing removed) leaves it alone.
	fold_valid := doc.md_fold_epoch == doc.offset_epoch
	if n > 0 || (len(text) > 0 && at < doc.pt.length) {doc.offset_epoch += 1}
	// The preview's folded-callout flips are offsets too: shifted, not dropped.
	md_fold_shift(doc, fold_valid, at, n, text)
	if n > 0 || len(text) > 0 {
		ckpt_adopt(doc, whole = at == 0 && n == doc.pt.length)
		ckpt_repair(doc, at, n, text) // before the mutation: it counts the removed bytes
		ckpt_extend(doc, at, n, text) // after the repair: the entries past the edit have moved
		// ...and the table view's sort, for exactly the same reason and with the
		// same before-the-mutation constraint: its permutation is a table of line
		// OFFSETS, and an edit that shifts bytes under them makes visible row r
		// resolve to a line the user is not looking at -- which the cell editor
		// then writes to. See Table_Sort (table.odin) for the whole lifetime.
		table_sort_shift(doc, at, n, text)
		// ...and the grid's multi-line-record scan: the open-quote state at every
		// offset past `at` may change, the state at or before it cannot (it is a
		// function of the bytes before it). See table_quote_invalidate.
		table_quote_invalidate(doc, at)
		// Still maintained even when ckpt_doc makes nobody read it. Below `at` the
		// document and the indexed original are byte-for-byte the same, and if
		// doc_index_start ever throws the repaired array away and re-scans
		// `content`, this is the only record of where the two part company.
		doc.idx.edit_floor = min(doc.idx.edit_floor, at)
	}
	bookmarks_shift_replace(doc, at, n, text) // before the mutation: it reads byte_at(at-1)
	filter_return_shift(doc, at, n, text) // the filter view's saved place (find.odin)
	// The HTML reader's edit record: the next swap carries the reader's place across it.
	if doc.html != nil && (n > 0 || len(text) > 0) {html_view_note_edit(doc, at, n, len(text))}
	// Two halves only when both are there: a pure insert or a pure delete is one
	// step, and its tree is never half of anything.
	halves := n > 0 && len(text) > 0
	if halves {intrinsics.atomic_add(&doc.editing, 1)} // read by the crash filter (emergency.odin)
	// journalmatrixtest M3: the crash filter inside a pure insert or delete.
	when NEWTPAD_TESTS {if g_edit_pure_hook != nil && !halves {g_edit_pure_hook(doc)}}
	if n > 0 {base.pt_delete(&doc.pt, at, n)}
	when NEWTPAD_TESTS {if g_edit_mid_hook != nil && halves {g_edit_mid_hook(doc)}}
	if len(text) > 0 {base.pt_insert_span(&doc.pt, at, span)}
	if halves {intrinsics.atomic_sub(&doc.editing, 1)}
	// The command is over -- unless this edit is a step of an undo or a redo
	// (absorbed_put_back): history_walk holds `editing` until its last step, and the
	// journal must find the state before the walk until then.
	if !doc.batch && intrinsics.atomic_load(&doc.editing) == 0 {intrinsics.atomic_store(&doc.pre_ok, false)}
}

when NEWTPAD_TESTS {
	// journalmatrixtest E8: the crash filter, between the halves of a replace.
	g_edit_mid_hook: proc(doc: ^Document)
	g_batch_step_hook: proc(doc: ^Document)
	g_edit_pure_hook: proc(doc: ^Document)
	g_undo_mid_hook: proc(doc: ^Document, root: ^base.Node, length: int)
	// savedstatetest: the crash filter after a tree was swapped, before the walk ends.
	g_walk_step_hook: proc(doc: ^Document)
}

// The second and last place where the text changes, for many edits at once
// (replace_many.odin): the whole new tree in the place of the old one. The edits lie in
// [first, old_end) of the old text, which is [first, new_end) in the new one. The caller
// has moved every offset that it knows of, and is inside a batch, so this cannot fail.
doc_put_many :: proc(doc: ^Document, root: ^base.Node, length, first, old_end, new_end: int) {
	push_undo(doc, .Replace)
	when NEWTPAD_TESTS {if g_batch_step_hook != nil {g_batch_step_hook(doc)}}
	doc.offset_epoch += 1
	table_view_reset(doc, text = true)
	table_quote_invalidate(doc, first)
	doc.idx.edit_floor = min(doc.idx.edit_floor, first)
	if doc.html != nil {html_view_note_edit(doc, first, old_end - first, new_end - first)}
	old, _ := base.pt_swap(&doc.pt, root, length)
	if doc.pre_root == old { // doc_many_begin: from here on the new text is the one to keep
		intrinsics.atomic_store(&doc.pre_ok, false)
		doc.pre_root, doc.pre_len = root, length
		intrinsics.atomic_store(&doc.pre_ok, true)
	}
	base.pt_free_node_tree(old)
	when NEWTPAD_TESTS {if g_batch_step_hook != nil {g_batch_step_hook(doc)}}
	doc.last_edit_at = doc.cursor
}

@(private = "file")
pt_edit_delete :: proc(doc: ^Document, at, n: int) {
	pt_edit_replace(doc, at, n, nil, {})
}

// Toggle the bookmark on the line the caret is on. Returns the resulting state
// (true = now bookmarked) and false in `ok` when the caret's line start could not
// be resolved within the cap -- the same refusal block_extend makes, and for the
// same reason: guessing would silently bookmark the wrong line.
doc_bookmark_toggle :: proc(doc: ^Document) -> (on, ok: bool) {
	if doc == nil {return false, false}
	return doc_bookmark_toggle_at(doc, doc.cursor)
}

// The same toggle, on the line holding `at` -- the filter view passes its own
// caret (doc_view_point) rather than borrowing doc.cursor for the call.
doc_bookmark_toggle_at :: proc(doc: ^Document, at: int) -> (on, ok: bool) {
	if doc == nil || doc.kind != .Text {return false, false}
	ls, exact := base.pt_line_start_cap(&doc.pt, at, BOOKMARK_LINE_CAP)
	if !exact {return false, false}
	idx, found := bookmark_find(doc, ls)
	if found {
		ordered_remove(&doc.bookmarks, idx)
		return false, true
	}
	inject_at(&doc.bookmarks, idx, ls)
	return true, true
}

// Bytes scanned backwards to find the caret's line start when toggling. Same
// budget MOVE_LINE_BUDGET uses and for the same reason: this is a keypress, not
// a frame pass, so it can afford more than RENDER_LINE_CAP -- but it still must
// not become an unbounded walk of a multi-GB single-line file.
BOOKMARK_LINE_CAP :: MOVE_LINE_BUDGET

// Move the caret to the next (or previous) bookmark, wrapping. A no-op with an
// empty set. Returns false when there was nothing to go to, so the caller can
// say so rather than leaving the keypress looking dead.
//
// Strictly after / strictly before the CARET, not the current bookmark index:
// there is no "current" bookmark to hold, the caret moves for a hundred other
// reasons, and an index would be one more thing every edit path has to fix.
doc_bookmark_cycle :: proc(doc: ^Document, back: bool) -> bool {
	if doc == nil || len(doc.bookmarks) == 0 {return false}
	idx, found := bookmark_find(doc, doc.cursor)
	target: int
	if back {
		// bookmark_find gives the first entry >= cursor, so the first one
		// strictly before it is idx-1 either way (found or not).
		target = doc.bookmarks[idx - 1] if idx > 0 else doc.bookmarks[len(doc.bookmarks) - 1]
	} else {
		nxt := idx + 1 if found else idx
		target = doc.bookmarks[nxt] if nxt < len(doc.bookmarks) else doc.bookmarks[0]
	}
	doc.cursor = target
	doc.anchor = target
	// Same reasoning as doc_select_all: this writes doc.cursor directly rather
	// than through set_cursor, so a live rectangle would otherwise survive a jump
	// to a line it no longer describes.
	if block_active(doc) {block_clear(doc)}
	return true
}

// --- undo/redo ---

// AN EDIT HAPPENS COMPLETELY, OR NOT AT ALL: also when there is no memory for it.
//
//   - One edit asks for everything it needs before it changes anything (edit_begin): the
//     nodes, the room for its text, its undo step. Refused, it leaves the text, the
//     caret, the history and the saved state as they were.
//   - A batch (Replace All, a column edit) goes back to the text before it when one of
//     its edits is refused (batch_roll_back).
//   - An undo, a redo and a jump move the states instead of copying them, and ask for
//     the little they need first (history_walk).
//
// No memory for the undo step refuses the edit as well. An edit that cannot be undone
// would make the next Ctrl+Z take back something else than the last thing done, or
// nothing; a key that did nothing, with a note that says why, loses one key press.
@(private = "file")
doc_refuse :: proc(doc: ^Document) {doc.no_memory = true} // said by notice_tick

@(private = "file")
room_for :: proc(a: ^[dynamic]$T, n: int) -> bool {
	if len(a) + n <= cap(a) {return true}
	return reserve(a, max(len(a) + n, 2 * cap(a), 8)) == nil
}

// Every edit starts here. `text` goes into the arena now, so nothing after this can
// fail; pt_edit_replace puts it in the tree.
@(private = "file")
edit_begin :: proc(doc: ^Document, kind: Edit_Kind, text: []u8, run := Edit_Run.None, line_break := false) -> (span: base.Span, ok: bool) {
	if doc.batch && doc.batch_failed {return}
	room := base.pt_ready(&doc.pt)
	if room && len(text) > 0 {
		bytes: []u8
		span, bytes, room = base.pt_reserve(&doc.pt, len(text))
		copy(bytes, text)
	}
	if room {
		if push_undo(doc, kind, run, line_break) {return span, true}
		base.pt_unreserve(&doc.pt, span)
	}
	doc_refuse(doc)
	doc.batch_failed = doc.batch
	return {}, false
}

@(private = "file")
snapshot_bytes :: proc(s: ^Snapshot, nodes: int) -> int {
	return size_of(Snapshot) + nodes * UNDO_NODE_BYTES + len(s.bookmarks) * size_of(int) + len(s.ckpts) * size_of(Line_Ckpt) + len(s.carets) * size_of(Caret)
}

// A copy of the state, for an edit that is about to change it. Not ok, and nothing
// kept, when there is no memory.
@(private = "file")
snapshot :: proc(doc: ^Document) -> (s: Snapshot, ok: bool) {
	// The checkpoints are cloned only in the repaired mode. Unrepaired, the array is the
	// worker's -- it may be mid-write, and copying entries the publishing scheme has not
	// published yet is exactly the torn read that scheme exists to prevent.
	// Restoring one over a live worker would be worse still: doc_index_start
	// promises the base pointer does not move for the duration of a scan.
	//
	// The adopt runs here as well as in pt_edit_replace because push_undo takes
	// this snapshot BEFORE the edit reaches pt_edit_replace: without it the first
	// snapshot of every session records "no usable index", and undoing back to the
	// opened state refuses on a buffer that is byte-for-byte the file.
	ckpt_adopt(doc)
	s = state_facts(doc)
	nodes: int
	s.root, nodes, ok = base.pt_snapshot_counted(&doc.pt)
	if !ok {return {}, false}
	n := intrinsics.atomic_load(&doc.idx.ckpt_n) if s.ckpt_doc else 0
	if len(doc.bookmarks) > 0 {s.bookmarks = slice.clone(doc.bookmarks[:])}
	if n > 0 {s.ckpts = slice.clone(doc.idx.ckpts[:n])}
	more := len(doc.more.list) if carets_on(doc) else 0
	if more > 0 {s.carets, s.caret_nr = slice.clone(doc.more.list[:]), doc.more.nr}
	if len(s.bookmarks) != len(doc.bookmarks) || len(s.ckpts) != n || len(s.carets) != more {
		snapshot_free(s)
		return {}, false
	}
	s.bytes = snapshot_bytes(&s, nodes)
	return s, true
}

// What a state holds beside its arrays.
@(private = "file")
state_facts :: proc(doc: ^Document) -> Snapshot {
	return {
		length = doc.pt.length,
		cursor = doc.cursor,
		anchor = doc.anchor,
		nl_delta = doc.nl_delta,
		eol = doc.eol,
		eol_one = doc.eol_one,
		ckpt_doc = doc.idx.ckpt_doc,
		state_id = doc.state_id,
		absorbed_n = doc.absorbed_n,
	}
}

// The state itself, taken out of the document: for a caller that puts another one in
// with state_put right after. Nothing is copied, so this cannot fail. The tree stays
// readable at doc.pt.root until then (the crash journal).
@(private = "file")
state_take :: proc(doc: ^Document) -> (s: Snapshot) {
	ckpt_adopt(doc)
	s = state_facts(doc)
	s.root = doc.pt.root
	if len(doc.bookmarks) > 0 {s.bookmarks = doc.bookmarks[:]} else {delete(doc.bookmarks)}
	doc.bookmarks = nil
	if s.ckpt_doc { // the main thread's array, not the worker's
		s.ckpts = doc.idx.ckpts[:intrinsics.atomic_load(&doc.idx.ckpt_n)]
		intrinsics.atomic_store(&doc.idx.ckpt_n, 0)
		doc.idx.ckpts = nil
	}
	if carets_on(doc) {
		s.carets, s.caret_nr = doc.more.list[:], doc.more.nr
		doc.more.list = nil
	}
	s.bytes = snapshot_bytes(&s, base.pt_node_count(s.root))
	return
}

// The text just changed, or is about to: it is a state of its own.
@(private = "file")
doc_state_new :: proc(doc: ^Document) {
	doc.state_last += 1
	doc.state_id = doc.state_last
}

// The file holds exactly this text, in this encoding, with this BOM: a load (once
// the text is there), a save, an absorbed append, a file found equal to the text.
doc_saved_mark :: proc(doc: ^Document) {
	doc.saved_id = doc.state_id
	doc.saved_enc, doc.saved_bom = doc.enc, doc.had_bom
	doc.saved_len = doc.pt.length
	doc.modified = false
}

// Did the USER change the text, or how it is written, since it was last read or
// saved? Unlike `modified` it says nothing about the file: a tab can be unsaved only
// because its file changed, and then a reload discards no edit of theirs.
doc_edited :: proc(doc: ^Document) -> bool {
	return doc.state_id != doc.saved_id || doc.enc != doc.saved_enc || doc.had_bom != doc.saved_bom
}

// THE ONE PLACE THAT DECIDES `modified` for a state the document was in before.
// Clean only when the file is known to hold this state, written this way. While
// the file is known to differ from what Newtpad last read or wrote (another
// program changed it, it is gone, the original was damaged, the text is a
// salvaged copy), no state of the text is the file's. Gone counts for a text only:
// a file that was empty when it went leaves nothing to save.
doc_modified_settle :: proc(doc: ^Document) {
	doc.modified =
		doc_edited(doc) ||
		doc.disk_changed ||
		(doc.disk_gone && doc.saved_len > 0) ||
		doc.src_damaged ||
		doc.recovered
}

// Free everything a Snapshot owns. Every site that drops one calls this rather
// than pt_free_node_tree alone, so a new owned field cannot leak at one of them.
@(private = "file")
snapshot_free :: proc(s: Snapshot) {
	base.pt_free_node_tree(s.root)
	delete(s.bookmarks)
	delete(s.ckpts)
	delete(s.carets)
}

// The restored text is older than some lines another program appended to the file:
// put them at its end, in order. An undo takes back what the user did, and a save
// of a text without them would erase them from the file.
//
// Through pt_edit_replace, like any edit: the line count, the checkpoints, the
// bookmarks (one on the empty last line stays, and names the first line put back),
// the grid and the HTML reader all follow. With no undo entry, and as one new
// state: a text nobody saved. Spans that lie side by side in the arena (appends
// with no edit between them, a tailed log's everyday case) go back as one piece.
//
// Afterwards the text holds every span again (absorbed_n), which is what a snapshot
// taken of it says, so the next undo or redo compares right. history_walk made the
// nodes ready.
@(private = "file")
absorbed_put_back :: proc(doc: ^Document) {
	have, n := doc.absorbed_n, len(doc.absorbed)
	if have >= n {return}
	doc.absorbed_n = n
	// The filter view's saved place was made in a text that had these lines: the
	// edits below would push it down by lines it already counts.
	place := doc.filter_return
	defer doc.filter_return = place
	for i := have; i < n; {
		s := doc.absorbed[i]
		i += 1
		for i < n && doc.absorbed[i].chunk == s.chunk && doc.absorbed[i].start == s.start + s.len {
			s.len += doc.absorbed[i].len
			i += 1
		}
		text := base.pt_span_bytes(&doc.pt, s)
		pt_edit_replace(doc, doc.pt.length, 0, text, s)
		for b in text {if b == '\n' {doc.nl_delta += 1}}
	}
	was := doc.state_id
	doc_state_new(doc)
	find_state_moved(doc, was)
}

// Put the state `s` in the document, in place of the one state_take took. It owns what
// `s` held from now on. `keep_block`: the text is the one a live rectangle was drawn on.
@(private = "file")
state_put :: proc(doc: ^Document, s: Snapshot, keep_block := false) {
	find_invalidate(doc) // undo/redo don't go through push_undo
	doc.revision += 1 // ...so neither does its bump; the buffer content still moved
	doc.offset_epoch += 1 // the whole buffer is another one: every offset may move
	// The table view's sort, for the same reason the checkpoints are handled below
	// and with the same "no edit path ran" cause: the whole buffer is replaced, so
	// table_sort_shift never saw the transition and every line offset in
	// the permutation now names a byte in a different document. Dropped rather than
	// snapshotted -- unlike the checkpoints there is nothing to preserve, since the
	// sort is a view state the user re-applies with one click, and unlike the
	// checkpoints a wrong entry here is a cell edit written to the wrong row.
	//
	// table_view_reset rather than the two clears in a row: table_sort_clear on its
	// own counts a live filter's rows again, which
	// the filter clear then threw away, on every undo in a filtered grid.
	table_view_reset(doc, text = true)
	// The multi-line-record scan describes the old bytes from byte 0 on; nothing
	// recorded where the restored tree first differs, so it starts again.
	table_quote_invalidate(doc, 0)
	// The HTML reader cannot carry its place across a wholesale replacement either.
	if doc.html != nil {html_view_note_edit(doc, 0, 0, 0, whole = true)}
	// journalmatrixtest: the crash filter in the middle of an undo or a redo.
	when NEWTPAD_TESTS {if g_undo_mid_hook != nil {g_undo_mid_hook(doc, s.root, s.length)}}
	base.pt_swap(&doc.pt, s.root, s.length)
	doc.state_id = s.state_id
	doc.absorbed_n = s.absorbed_n
	doc.cursor = s.cursor
	doc.anchor = s.anchor
	doc.nl_delta = s.nl_delta
	doc.eol, doc.eol_one = s.eol, s.eol_one
	// The bookmark set belonging to the restored state, exactly as the tree is.
	delete(doc.bookmarks)
	doc.bookmarks = transmute([dynamic]int)runtime.Raw_Dynamic_Array{raw_data(s.bookmarks), len(s.bookmarks), len(s.bookmarks), context.allocator}
	// ...and its carets: undo brings back all of them, where they were.
	delete(doc.more.list)
	doc.more = {nr = s.caret_nr}
	doc.more.list = transmute([dynamic]Caret)runtime.Raw_Dynamic_Array{raw_data(s.carets), len(s.carets), len(s.carets), context.allocator}
	carets_mark(doc)
	// ...and the checkpoints belonging to it, for the same reason and with more at
	// stake. The whole buffer was replaced without any edit path
	// running, so ckpt_repair never saw this transition: leaving the live array
	// alone would leave it describing a document that no longer exists, and
	// doc_line_no_at would keep answering from it with `exact = true`. A blank row
	// number is a nuisance; a confident wrong one is the project notes
	// Shape A, which is what this restore exists to prevent.
	//
	// Two conditions, both required, and the fall-through is the SAME refusal the
	// unrepaired mode already runs on rather than a new path:
	//
	//   s.ckpt_doc  -- the snapshot was taken in the repaired mode, so it has
	//                  a complete array in that state's document coordinates.
	//   done        -- no worker is writing the live array right now. One started
	//                  between the snapshot and this restore would be, and
	//                  taking its array mid-scan is the exact hazard
	//                  doc_index_start's stable-base-pointer promise rules out.
	if s.ckpt_doc && intrinsics.atomic_load(&doc.idx.done) {
		delete(doc.idx.ckpts)
		doc.idx.ckpts = s.ckpts
		intrinsics.atomic_store(&doc.idx.ckpt_n, len(s.ckpts))
		doc.idx.ckpt_doc = true
	} else {
		// Refuse from here on rather than answer from an array that describes the
		// wrong buffer -- the same narrow refusal a document edited mid-scan lives
		// with, not a new one.
		//
		// The unrepaired mode still answers everything at or below edit_floor, and
		// that stays SOUND over a repaired array even though it indexes by
		// division: every repair rule leaves entries whose offset is <= the edit's
		// offset completely alone, and edit_floor is the minimum over every edit,
		// so an entry at or below it was never moved and never compacted out --
		// its array index is still offset/LINE_CKPT_STRIDE and its line_no is still
		// `content`'s, which is still the document's down there. Above the floor
		// the gate refuses before any of it is read. (The array is empty when
		// state_take gave it to the state that was left: then nothing is answered.)
		delete(s.ckpts)
		doc.idx.ckpt_doc = false
	}
	// This bypasses set_cursor, so a live rectangle would otherwise survive
	// undo/redo describing line/cell offsets a just-restored tree may no
	// longer have.
	if block_active(doc) && !keep_block {block_clear(doc)}
	doc.last_block_run = 0 // undo/redo/history jump always ends a run
}

@(private = "file")
// Record the state BEFORE an edit of `kind`. False, with nothing changed, when there is
// no memory for it (doc_refuse says why the edit is then refused).
//
// An edit that goes on with a run (Edit_Run) takes no snapshot: the newest one still
// describes the state before the whole run. Without this, "hello" is five undo steps
// and the history list is unreadable. `line_break`: this edit of a run deletes one.
push_undo :: proc(doc: ^Document, kind: Edit_Kind, run := Edit_Run.None, line_break := false, trim := true) -> bool {
	when NEWTPAD_TESTS {edit_check_asked(doc)}
	continues := run != .None &&
		run == doc.last_run &&
		kind == doc.last_edit &&
		doc.cursor == doc.last_edit_at &&
		(!line_break || doc.last_break) &&
		len(doc.undo) > 0 &&
		!doc_has_sel(doc)
	s: Snapshot
	if !doc.batch && !continues {
		if !room_for(&doc.undo, 1) {return false}
		ok: bool
		s, ok = snapshot(doc)
		if !ok {return false}
	}
	find_invalidate(doc) // most edit paths route through here; match offsets shift
	doc.revision += 1 // ...and so must anything caching a measure of the buffer --
	// except state_put and doc_absorb_append, which bypass this by design and
	// bump revision themselves, and doc_reload, which replaces the struct wholesale.
	doc.modified = true
	// On every way out, and after the snapshot above has taken the number of the
	// state being left: a run that goes on and an edit inside a batch are new texts
	// too, and a save or an autosave may follow any of them.
	defer doc_state_new(doc)
	// Any edit that is not part of the current column run ends it. Set here, on
	// the path every ordinary edit takes, so a missed break is impossible rather
	// than enumerated: doc_batch_begin_run re-sets it after calling through.
	doc.last_block_run = 0
	// One entry for the whole batch; doc_batch_begin already took the snapshot of
	// the state being left. Without this, Replace All pushed one snapshot per
	// match, and undoing the one command took as many steps.
	if doc.batch {return true}
	redo_drop(doc, &doc.redo)

	doc.last_run, doc.last_break = run, line_break
	if continues {
		doc.state_count += 1 // the run grows the state we are about to reach
		// The top snapshot is from before the whole run, not this edit.
		intrinsics.atomic_store(&doc.pre_ok, false)
		return true
	}

	// The snapshot holds the state we are leaving, labeled with whatever
	// produced it. The edit now happening labels the state we are moving to.
	s.kind = doc.state_kind
	s.count = doc.state_count
	s.cell = doc.state_cell
	doc.state_kind = kind
	doc.state_count = 1
	doc.state_cell = {}
	append(&doc.undo, s)
	doc.hist_bytes += s.bytes
	// The crash journal's "before this command" (Document.pre_root). The undo
	// stack owns it; the trim below takes the OLDEST entries, never this one.
	doc.pre_root, doc.pre_len = s.root, s.length
	intrinsics.atomic_store(&doc.pre_ok, true)
	if trim {history_trim(doc)}
	doc.last_edit = kind
	return true
}

@(private = "file")
redo_drop :: proc(doc: ^Document, redo: ^[dynamic]Snapshot) {
	for s in redo {
		if s.kind == .Replace {doc.arena_loose = true}
		doc.hist_bytes -= s.bytes
		snapshot_free(s)
	}
	clear(redo)
}

// Drop the oldest steps while the history is over its limits (UNDO_MAX). Never the
// newest one: it is the state before the edit now running, and the crash journal reads
// it. Only here, after a new step: undo and redo move steps between the two lists and
// drop none, whatever they cost.
@(private = "file")
history_trim :: proc(doc: ^Document) {
	drop := 0
	for len(doc.undo) - drop > 1 {
		n := len(doc.undo) - drop
		if n <= undo_max && (doc.hist_bytes <= undo_bytes_max || (n <= UNDO_KEEP && !memory_short())) {break}
		if doc.undo[drop].kind == .Replace {doc.arena_loose = true}
		doc.hist_bytes -= doc.undo[drop].bytes
		snapshot_free(doc.undo[drop])
		drop += 1
	}
	if drop > 0 {remove_range(&doc.undo, 0, drop)}
}

// Drop the oldest steps while the text that nothing but the history names is over its limit
// (UNDO_TEXT_MAX). Never the newest step, and never one whose going gives nothing back. The
// memory itself goes with the next look for text without an owner (doc_arena_tick).
//
// Once per frame from there, and it looks only when the arena has grown past the limit since
// the last time: finding out who names what is a walk through every step.
history_trim_text :: proc(doc: ^Document) {
	bytes := base.pt_arena_bytes(&doc.pt)
	if bytes <= undo_text_max / 4 || bytes == doc.arena_seen || doc.batch {return}
	short := memory_short()
	limit := undo_text_max / 4 if short else undo_text_max
	if bytes <= limit {return}
	n := len(doc.undo)
	// The newest step that needs each chunk; `n`: the text now, or a redo.
	last := make([]int, len(doc.pt.add_chunks), context.temp_allocator)
	gives := make([]int, n + 1, context.temp_allocator)
	if len(last) != len(doc.pt.add_chunks) || len(gives) != n + 1 {return} // no memory to find out: later
	doc.arena_seen = bytes
	mark :: proc(t: ^base.Node, last: []int, step: int) {
		if t == nil {return}
		if t.piece.from_add {last[t.piece.chunk] = step + 1}
		mark(t.left, last, step)
		mark(t.right, last, step)
	}
	for s, i in doc.undo {mark(s.root, last, i)}
	for s in doc.redo {mark(s.root, last, n)}
	mark(doc.run_pre.root, last, n)
	mark(doc.pt.root, last, n)
	for s in doc.absorbed {last[s.chunk] = n + 1}
	held := 0
	for l, i in last {
		if l == 0 || l > n {continue}
		gives[l - 1] += len(doc.pt.add_chunks[i])
		held += len(doc.pt.add_chunks[i])
	}
	stay := n - 1
	if !short {for stay > 0 && gives[stay] == 0 {stay -= 1}}
	drop := 0
	for i := 0; i < stay && held > limit; i += 1 {
		if gives[i] == 0 {continue}
		held -= gives[i]
		drop = i + 1
	}
	if drop == 0 {return}
	for s in doc.undo[:drop] {
		doc.hist_bytes -= s.bytes
		snapshot_free(s)
	}
	remove_range(&doc.undo, 0, drop)
	doc.arena_loose = true
}

// Less than 2 GB free, and less than a quarter of the PC's memory: 15 GB free on a PC
// with 64 is plenty, and so is 1 GB on one with 2.
MEMORY_SHORT :: 2 * 1024 * 1024 * 1024
@(optimization_mode = "favor_size")
memory_short :: #force_no_inline proc() -> bool {
	free, total := plat.memory_free()
	return free < min(total / 4, MEMORY_SHORT)
}

// What a batch needs to go back to the text before it (batch_roll_back): the history
// and the marks as they were. The text itself is the snapshot the batch pushed, or
// Document.run_pre for a press of a column run.
Batch_Before :: struct {
	pushed, run:    bool, // which of the two; neither when there was no memory for it
	cursor, anchor: int,
	redo:           [dynamic]Snapshot, // freed when the batch ends well
	modified:       bool,
	state_kind:     Edit_Kind,
	state_count:    int,
	state_cell:     [2]int,
	last_edit:      Edit_Kind,
	last_edit_at:   int,
	last_run:       Edit_Run,
	last_break:     bool,
	last_block_run: int,
}

@(private = "file")
batch_open :: proc(doc: ^Document) {
	doc.batch_before = {
		redo = doc.redo,
		cursor = doc.cursor,
		anchor = doc.anchor,
		modified = doc.modified,
		state_kind = doc.state_kind,
		state_count = doc.state_count,
		state_cell = doc.state_cell,
		last_edit = doc.last_edit,
		last_edit_at = doc.last_edit_at,
		last_run = doc.last_run,
		last_break = doc.last_break,
		last_block_run = doc.last_block_run,
	}
	doc.redo = nil
}

// No memory for the state before the batch: it runs with every edit refused, so that
// its caller needs no second way out, and its end says so.
@(private = "file")
batch_refuse :: proc(doc: ^Document) {
	doc_refuse(doc)
	doc.batch_failed = true
	doc.pre_root, doc.pre_len = doc.pt.root, doc.pt.length // whole, and it stays as it is
	intrinsics.atomic_store(&doc.pre_ok, true)
}

@(private = "file")
@(optimization_mode = "favor_size")
batch_roll_back :: proc(doc: ^Document) {
	b := doc.batch_before
	if b.pushed || b.run {
		s := doc.run_pre
		if b.pushed {
			s = pop(&doc.undo)
			doc.hist_bytes -= s.bytes
		}
		doc.run_pre = {}
		half := state_take(doc)
		state_put(doc, s, keep_block = true)
		snapshot_free(half)
	}
	delete(doc.redo)
	doc.redo = b.redo
	doc.cursor, doc.anchor = b.cursor, b.anchor
	doc.state_kind, doc.state_count, doc.state_cell = b.state_kind, b.state_count, b.state_cell
	doc.last_edit, doc.last_edit_at, doc.last_run, doc.last_break, doc.last_block_run = b.last_edit, b.last_edit_at, b.last_run, b.last_break, b.last_block_run
	doc.modified = b.modified
	doc.batch_before = {}
	intrinsics.atomic_store(&doc.pre_ok, false)
	doc.batch, doc.batch_failed = false, false
}

@(private = "file")
@(optimization_mode = "favor_size")
batch_done :: #force_no_inline proc(doc: ^Document) {
	redo_drop(doc, &doc.batch_before.redo)
	delete(doc.batch_before.redo)
	doc.batch_before = {}
	history_trim(doc)
}

// Group a multi-edit operation into a single undo entry. Every editor treats
// Replace All as one step.
//
// False when there is no memory for the undo entry. The caller can go on as usual: its
// edits do nothing, and doc_batch_end returns false.
doc_batch_begin :: proc(doc: ^Document, kind: Edit_Kind) -> bool {
	if doc.batch {return !doc.batch_failed}
	batch_open(doc)
	pushed := push_undo(doc, kind, trim = false) // snapshots the state being left, exactly once
	doc.batch_before.pushed = pushed
	doc.batch = true
	if !pushed {batch_refuse(doc)}
	return pushed
}

// `count` labels the resulting state in the history list ("Replace x37"). False when an
// edit of the batch was refused: the document is as it was before the batch.
@(optimization_mode = "favor_size")
doc_batch_end :: #force_no_inline proc(doc: ^Document, count: int) -> bool {
	if !doc.batch {return true}
	if doc.batch_failed {
		batch_roll_back(doc)
		return false
	}
	doc.batch = false
	intrinsics.atomic_store(&doc.pre_ok, false)
	batch_done(doc)
	doc.state_count = max(count, 1)
	doc.last_edit = .None // a later keystroke must not coalesce into the batch
	return true
}

// Like doc_batch_begin, but CONTINUES the previous entry when this batch belongs
// to the same column-edit run and is the same kind of edit. `run` is doc.block_run;
// 0 behaves exactly like doc_batch_begin.
doc_batch_begin_run :: proc(doc: ^Document, kind: Edit_Kind, run: int) -> bool {
	if doc.batch {return !doc.batch_failed}
	if run != 0 && run == doc.last_block_run && kind == doc.last_edit {
		// No snapshot -- the entry the first press pushed already describes the
		// state before the whole run. Everything ELSE push_undo does still must
		// happen: the buffer really is changing.
		//
		// That entry is not "before this press": a crash journal written from it
		// would drop every press since, and any autosave or save made between
		// presses. So this press takes its own, for the
		// journal and for a press that runs out of memory (Document.run_pre).
		batch_open(doc)
		s, ok := snapshot(doc)
		doc.batch = true
		if !ok {
			batch_refuse(doc)
			return false
		}
		doc.batch_before.run = true
		doc.run_pre = s
		doc.pre_root, doc.pre_len = s.root, s.length
		intrinsics.atomic_store(&doc.pre_ok, true)
		find_invalidate(doc)
		doc.revision += 1
		doc.modified = true
		doc_state_new(doc)
		return true
	}
	ok := doc_batch_begin(doc, kind)
	if ok {doc.last_block_run = run} // after push_undo, which clears it
	return ok
}

// `count` labels the resulting state with the rows THIS press edited. It cannot
// accumulate across the run: push_undo unconditionally zeroes last_block_run
// before this runs (see push_undo's comment -- that ordering is what makes the
// break condition complete), so by the time we get here the token this batch
// began with never survives to be compared against. A coalesced run is
// therefore labeled by its last press -- "x3" for a held key over a 3-row
// rectangle, not an accumulated "x60" -- which is also the more truthful
// number: the entry restores three columns, not sixty rows.
//
// False as for doc_batch_end.
doc_batch_end_run :: proc(doc: ^Document, count, run: int) -> bool {
	if !doc.batch {return true}
	if doc.batch_failed {
		batch_roll_back(doc)
		return false
	}
	doc.batch = false
	// The press is over: its "before" must not be read for the next one, which
	// may follow an autosave newer than it.
	intrinsics.atomic_store(&doc.pre_ok, false)
	// The journal no longer reads it (pre_ok is false first): free it.
	snapshot_free(doc.run_pre)
	doc.run_pre = {}
	batch_done(doc)
	doc.state_count = max(count, 1)
	// doc_batch_end sets last_edit = .None so a later keystroke cannot coalesce
	// into a batch. A column run is the one case where the next press must, so
	// the kind is left alone and the run token is what gates it.
	doc.last_block_run = run
	return true
}

// What the undo step of many edits at once (many_end) is.
Many_Step :: struct {
	kind:       Edit_Kind,
	run:        Edit_Run, // what it can go on with, and what can go on with it
	line_break: bool, // it deletes one (push_undo)
}

// The beginning and the end of such an edit. One that goes on with a run is no step of its own,
// and needs no copy of the text for the crash journal either, as doc_batch_begin_run does: the
// old tree is whole until the new one takes its place in one piece (doc_put_many).
//
// Only for a caller that cannot fail between the two. False: no memory, and nothing began.
doc_many_begin :: proc(doc: ^Document, step: Many_Step) -> bool {
	continues := step.run != .None &&
		step.run == doc.last_run &&
		step.kind == doc.last_edit &&
		doc.cursor == doc.last_edit_at &&
		(!step.line_break || doc.last_break) &&
		len(doc.undo) > 0
	if !continues {
		if doc_batch_begin(doc, step.kind) {return true}
		doc_batch_end(doc, 1)
		return false
	}
	batch_open(doc)
	doc.batch = true
	doc.pre_root, doc.pre_len = doc.pt.root, doc.pt.length
	intrinsics.atomic_store(&doc.pre_ok, true)
	return true
}

doc_many_end :: proc(doc: ^Document, step: Many_Step, count: int) {
	grows := !doc.batch_before.pushed
	n := doc.state_count
	doc_batch_end(doc, n + 1 if grows else (1 if step.run != .None else count))
	if step.run != .None {doc.last_edit, doc.last_run, doc.last_break = step.kind, step.run, step.line_break}
}

doc_undo :: proc(doc: ^Document) {history_walk(doc, true, 1)}
doc_redo :: proc(doc: ^Document) {history_walk(doc, false, 1)}

// Go `n` states back (undo) or forward (redo). An undo, a redo and a jump in the
// history list are all this one walk, and a walk is ONE command:
//
//   - The states move between the two lists and the document; none is copied. What the
//     walk does need is asked for before its first step.
//   - The lines of another program go back once, into the text the walk ends on
//     (absorbed_put_back). At every state on the way they cost the length of the
//     lines each time: 10 s for a jump over 198 states and 100 MB. The states on the
//     way are pushed as they are, with the number of spans they hold, and get the
//     rest when a walk ends on one of them.
//   - The crash journal's "state before" is the text before the first step, for the
//     whole walk: every text on the way may lack such lines. It is the first
//     state pushed below, owned by a stack that only grows until the walk ends.
//     `modified` describes that same text until the last line, where it is judged
//     for the new one; the filter reads both.
@(private = "file")
@(optimization_mode = "favor_size")
history_walk :: proc(doc: ^Document, back: bool, n: int) {
	from, to := &doc.undo, &doc.redo
	if !back {from, to = to, from}
	steps := min(n, len(from))
	if steps <= 0 {return}
	owed := max(0, len(doc.absorbed) - from[len(from) - steps].absorbed_n)
	if !room_for(to, steps) || !base.pt_ready(&doc.pt, base.NODES_PER_INSERT + owed) {
		doc_refuse(doc)
		return
	}
	doc.pre_root, doc.pre_len = doc.pt.root, doc.pt.length
	intrinsics.atomic_store(&doc.pre_ok, true)
	intrinsics.atomic_add(&doc.editing, 1)
	c, in_table := table_cur(doc)
	for _ in 0 ..< steps {
		cur := state_take(doc) // the state we leave keeps its own description
		cur.kind, cur.count, cur.cell = doc.state_kind, doc.state_count, doc.state_cell
		append(to, cur)
		s := pop(from)
		doc.hist_bytes += cur.bytes - s.bytes
		doc.state_kind, doc.state_count, doc.state_cell = s.kind, s.count, s.cell
		state_put(doc, s)
		when NEWTPAD_TESTS {if g_walk_step_hook != nil {g_walk_step_hook(doc)}}
	}
	absorbed_put_back(doc) // at the end of the text, behind every caret
	doc_modified_settle(doc)
	intrinsics.atomic_sub(&doc.editing, 1)
	intrinsics.atomic_store(&doc.pre_ok, false)
	doc.last_edit = .None
	if in_table && !c.head {table_off_header(doc)} // the table changes no header itself
}

// Change the encoding the document will be SAVED as. The buffer is already
// internal UTF-8, so nothing is re-decoded — only the target changes.
doc_set_encoding :: proc(doc: ^Document, enc: base.Encoding) {
	if doc.enc == enc {return}
	when NEWTPAD_TESTS {edit_check_asked(doc)}
	doc_form_settle(doc)
	doc.enc = enc
	// THE MARK. Back in the encoding of the file, it is the file's own: with or without.
	// UTF-8 takes that too, so the way there does not matter; Windows-1252 has none, and
	// UTF-16 gets one, because without it the next open can only guess.
	#partial switch enc {
	case .UTF8:
		doc.had_bom = doc.saved_bom
	case:
		doc.had_bom = doc.saved_bom if enc == doc.saved_enc else enc != .CP1252
	}
	doc_run_end(doc)
	doc_modified_settle(doc) // other bytes than the file's -- or its own again, when changed back
}

// --- external changes ---

// Bytes appended to the file since we last looked, pulled in through the add arena.
// Returns false whenever the change cannot be PROVEN to be an append -- the
// caller then reloads, which is always correct, only slower.
//
// A larger file is not an append. This used to
// check only that the file grew and the buffer was its old length, then read
// [old, new) and append it. Another editor inserting "beta\n" into
// "alpha\ngamma\n" grows it too, and the tab silently became
// "alpha\ngamma\namma\n" -- not marked modified, so the next edit and save wrote
// the splice over the other program's file. `git checkout`, `git pull`, and any
// tool that rewrites and grows a status or JSON file all take this path. So:
//
//   1. IDENTITY. If both stamps carry a file ID and they differ, the path names a
//      different file (an atomic-rename save, a checkout, rotate-by-rename then
//      recreate): never an append, whatever its bytes look like. Checked again
//      through the handle the bytes are read with.
//   2. PREFIX. The disk's [0, old) must still be the buffer's, checked against a
//      witness that is NOT the file itself (doc_verify_prefix): in full up to
//      VERIFY_FULL_MAX (= FILE_SOURCE_THRESHOLD, so every copied document),
//      otherwise the head, the tail, VERIFY_SAMPLES sampled regions and a
//      rotating sweep of the stride hashes (tail.odin).
//      HONEST LIMIT, for documents over VERIFY_FULL_MAX only (a file source, or
//      a copy off a non-fixed drive or of a transcoded file): a same-ID rewrite that
//      grows the file and changes only bytes this growth's sweep did not reach is
//      absorbed as an append, until a later growth's sweep reaches them and
//      reloads. tail.odin spells out what that costs per class.
//   3. One handle for the verify AND the read, stamped before and after, so the
//      bytes absorbed come from the file that was verified.
//
// Appending through the add arena rather than remapping is what makes this safe
// against the search worker: arena chunks never move, so a pt_view stays valid
// by construction. No cancel, no join, no unmap window.
//
// On success the document's disk_stamp is set HERE, to the stamp taken before
// the read with the size of exactly what was taken: if more arrived meanwhile,
// the next poll sees a larger file and absorbs again (the 06-03 shape).
//
// AT MOST ABSORB_STEP IN ONE CALL (absorb_until). After it the tab shows a shorter
// version of the file, as it would have been read a moment earlier: its text, its
// line count, its stamp and what was found in it all speak of that one. Every call
// asks all of the above again, so a file that is cut or replaced between two of them
// is found out as at any other time.
@(optimization_mode = "favor_size")
doc_absorb_append :: proc(doc: ^Document, now: plat.File_Stamp) -> bool {
	// Only for documents whose bytes correspond 1:1 with file bytes. A BOM
	// shifts every offset by 3 and UTF-16 is transcoded, so "file grew by N"
	// says nothing about how many document bytes to add. Such a file is read whole
	// instead: it grew if what it reads as now starts with exactly this text. That
	// costs what a reload costs, so it is only done for what a reload would lose.
	whole := doc.enc != .UTF8 || doc.had_bom
	if whole && len(doc.redo) == 0 {return false}
	// The real precondition is that the buffer IS the file's first `old` bytes.
	// Deriving `old` from len(original)+appended broke after a save: saving
	// writes pt.length bytes and clears `appended`, but leaves `original` at its
	// opening length, so the next append re-read the user's own saved edits and
	// inserted them a second time — silently duplicating text in their file.
	if !whole && i64(doc.pt.length) != doc.disk_stamp.size {return false}
	old := doc.disk_stamp.size
	if !now.ok || now.size <= old {return false}
	// A file source verifies a growth against its stride hashes, and until the
	// index's hash pass has published all of them there are strides nothing can
	// vouch for -- the head/tail/sample witness alone would absorb a same-ID
	// rewrite between its samples, and the source would then serve cached old
	// blocks beside new ones. The merge WAITS while the pass is running
	// (doc_hashes_pending); a pass that is not coming falls back to the reload.
	if !doc_hashes_ready(doc) {return false}

	r, s0, rok := plat.file_reader_open(doc.path)
	if !rok {return false}
	defer plat.file_reader_close(&r)
	if !s0.ok || s0.size < now.size {return false}
	// 1. Identity: the file the watcher saw, the file this handle has, and the
	// file the buffer came from are one file (or say nothing about it).
	same := plat.file_stamp_same_file(now, doc.disk_stamp) && plat.file_stamp_same_file(s0, doc.disk_stamp) && plat.file_stamp_same_file(s0, now)
	if !same {return false}
	// 2. Prefix.
	if !whole && !doc_verify_prefix(doc, &r, int(old)) {return false}
	// 3. The new bytes, from the same handle: a file that is read in blocks gets longer
	// (doc_grow), any other text gets a copy.
	to := now.size if whole else absorb_until(&r, old, now.size)
	defer doc.grows = to < now.size && doc.disk_stamp.size > old
	if grown, any := doc_grow(doc, &r, s0, to); any {
		doc_absorbed(doc, s0, grown)
		return true
	}
	// Read into the arena they stay in. Without memory for them, or for the note of
	// where they lie (undo puts them back from it), nothing is absorbed, and the caller
	// reloads.
	size, seen, all := int(to - old), "", base.Decoded{}
	if whole {
		tok: bool
		_, all, tok = doc_disk_text(doc, now)
		if !tok || len(all.text) <= doc.pt.length || !doc_text_equal(doc, 0, all.text[:doc.pt.length]) {return false}
		seen = string(all.text[doc.pt.length:])
		size = len(seen)
	}
	if !room_for(&doc.absorbed, 1) || !base.pt_ready(&doc.pt) {return false}
	span, chunk, room := base.pt_reserve(&doc.pt, size)
	if !room {return false}
	s1: plat.File_Stamp
	if whole {
		copy(chunk, seen)
		s1 = plat.file_reader_stamp(&r)
	} else if plat.file_reader_read(&r, old, chunk) == len(chunk) {s1 = plat.file_reader_stamp(&r)}
	if !s1.ok || s1.size < s0.size || !plat.file_stamp_same_file(s1, s0) {
		base.pt_unreserve(&doc.pt, span)
		return false
	}

	// Appending at the end never disturbs earlier offsets, so the caret,
	// selection, search results and bookmarks all stay meaningful. A bookmark on
	// the TRAILING EMPTY LINE is at offset == length, i.e. exactly at the
	// insertion point, and bookmarks_shift_replace's pure-insert rule leaves it
	// there -- correctly: that offset is still preceded by '\n', so it is still a
	// line start, and it now names the first line that arrived from disk, which
	// is the same line the mark was on, grown some content.
	prev := doc_byte(doc, doc.pt.length - 1) if doc.pt.length > 0 else 0
	pt_edit_replace(doc, doc.pt.length, 0, chunk, span)
	if whole {doc.odd, doc.odd_byte = all.odd, all.odd_byte} // an odd byte got its other half, or is new
	append(&doc.absorbed, span)
	doc.absorbed_n = len(doc.absorbed)
	doc.nl_delta += doc_eol_grown(doc, prev, chunk)
	doc.appended += len(chunk)
	verify_snap_absorbed(doc, chunk)
	doc_absorbed(doc, s0, to)
	return true
}

// The text has what the file grew by: it is the file again, `size` bytes of the version `s`.
@(private = "file")
doc_absorbed :: proc(doc: ^Document, s: plat.File_Stamp, size: i64) {
	if doc.more.rev == doc.revision {doc.more.rev += 1} // new lines at the end move no caret
	doc.revision += 1 // content changed; this path deliberately skips push_undo
	// A new text, and the file's: the buffer is the file again.
	was := doc.state_id
	doc_state_new(doc)
	find_state_moved(doc, was)
	doc_saved_mark(doc)
	// Following the tail is the caller's decision now (doc_tail_follow): it is a
	// property of the VIEW -- is its last row on screen -- not of the caret.
	// Offsets below the old end are unchanged, so live results are extended
	// rather than thrown away (a restart re-selected the first match).
	find_absorb_append(doc)
	// This bypasses push_undo, so a live column run's token would otherwise
	// survive an append. The next press would then coalesce onto a snapshot
	// taken before the appended tail, and one Ctrl+Z would discard bytes that
	// came from disk, not from the user's edit.
	doc.last_block_run = 0
	doc.disk_stamp = s
	doc.disk_stamp.size = size
	// The witness described the file before the growth. Extending it would need
	// the old hash state, which is not kept: unknown instead, so a save of this
	// tab asks on a stamp change rather than trusting a stale hash.
	doc.disk_hash_ok = false
	// An empty .txt log that has just started filling: the open saw too little
	// to judge, so this append gets a look. Bounded by doc_type_append_resniffs
	// to files the last look read WHOLE and found too short.
	doc_type_resolve(doc, .Appended)
}

// How much of a growth is in memory at once, on its way through the hashes and the line
// count. A whole number of strides.
GROW_WINDOW :: 4 * 1024 * 1024
#assert(GROW_WINDOW % base.SRC_BLOCK == 0)

// A followed log: the document's source gets as long as the file, and its text one longer
// piece. Nothing of it stays in memory. `size`: how much of the file the text has now; `any`
// false, with nothing changed: this document cannot grow like that (now), so it copies.
//
// Not with a history. A step of it is a text without the new lines, and an undo puts them
// back at its end from the copies in the arena (absorbed_put_back). And not while a search
// reads the source: the next growth, a second later, is taken like this again. After such a
// copy the source still gets all of the file, and the text only the part it does not have.
//
// A read that fails on the way, or a file that is another one by then: the text has the
// windows before that one, and the watcher reports the rest again.
@(private = "file")
doc_grow :: proc(doc: ^Document, r: ^plat.File_Reader, s0: plat.File_Stamp, to: i64) -> (size: i64, any: bool) {
	fs := doc.fsrc
	if fs == nil || len(doc.undo) > 0 || len(doc.redo) > 0 || doc.html != nil || !doc_index_done(doc) || !plat.file_source_can_grow(fs) {return}
	busy :: proc(s: ^Search) -> bool {return s.th != nil && !intrinsics.atomic_load(&s.done)}
	if busy(&doc.search) || busy(&doc.fcount.s) {return}
	buf := make([]u8, min(GROW_WINDOW, int(to) - doc.pt.src.len / base.SRC_BLOCK * base.SRC_BLOCK))
	if len(buf) == 0 {return}
	defer delete(buf)
	size = i64(doc.pt.length)
	for doc.pt.src.len < int(to) {
		from := doc.pt.src.len / base.SRC_BLOCK * base.SRC_BLOCK
		end := min(int(to), from + GROW_WINDOW)
		b := buf[:end - from]
		if plat.file_reader_read(r, i64(from), b) != len(b) {return}
		now := plat.file_reader_stamp(r)
		if !now.ok || now.size < s0.size || !plat.file_stamp_same_file(now, s0) {return}
		at := doc.pt.length
		if !base.pt_ready(&doc.pt) || !plat.file_source_grow(fs, from, b) {return}
		base.pt_grow_src(&doc.pt, end)
		if end <= at {continue} // the text has these, from a copy
		text := b[at - from:]
		prev := doc_byte(doc, at - 1) if at > 0 else 0
		floor := doc.idx.edit_floor
		pt_edit_replace(doc, at, 0, text, {base.SPAN_ORIGINAL, at, end - at})
		// The line index is about the original, and that has these lines now. So it is the
		// index that counts them, and not nl_delta, and no edit has touched it.
		n := doc_eol_grown(doc, prev, text)
		doc.idx.src, doc.idx.total, doc.idx.edit_floor = doc.pt.src, end, floor
		intrinsics.atomic_store(&doc.idx.indexed, end)
		intrinsics.atomic_add(&doc.idx.line_count, n)
		doc.appended += len(text)
		verify_snap_absorbed(doc, text)
		size, any = i64(end), true
	}
	if any {plat.file_source_grown(fs, size, s0.mtime)}
	return
}

// Re-open from disk, discarding the buffer. Used when the change was not a
// simple append. Undo states describe a document that no longer exists, so they
// go; keeping them would let Ctrl+Z resurrect a file that was never on disk.
doc_reload :: proc(doc: ^Document) -> bool {
	return doc_reload_forced(doc, nil)
}

// Re-open from disk, discarding the buffer. `force_enc` re-decodes under an
// encoding the user picked instead of the detected one (the Reopen As commands);
// nil is an ordinary reload. Undo states describe a document that no longer
// exists, so they go; keeping them would let Ctrl+Z resurrect a file that was
// never on disk.
@(optimization_mode = "favor_size")
doc_reload_forced :: proc(doc: ^Document, force_enc: Maybe(base.Encoding)) -> bool {
	if doc.path == "" {return false}
	fresh := new(Document)
	defer free(fresh) // the box only: its contents move into doc below
	if !doc_open_into(fresh, doc.path, force_enc) {return false}
	when NEWTPAD_TESTS {doc_reload_count += 1}

	cursor, anchor, top := doc.cursor, doc.anchor, doc.top
	view := doc_view_capture(doc)
	path := strings.clone(doc.path)
	// fresh is a brand-new Document and so starts at revision 0; carried forward
	// and bumped rather than left at 0, or revision would go backwards on a tab
	// that had already advanced past 0 -- breaking the "monotonic" contract a
	// cache relies on to tell reload apart from "nothing happened since I looked".
	rev := doc.revision
	epoch := doc.offset_epoch // carried and bumped for the same reason as rev
	// Everything else a reload can honestly keep (doc_reload_carry_take). Taken
	// before doc_close, which would free the arrays it moves out.
	carry := doc_reload_carry_take(doc)
	wish, wishes := table_wish_take(doc)
	cell := doc.table_cur
	cell.block, cell.shown = false, false
	prev_type, prev_src := doc.file_type, doc.type_src

	doc_close(doc) // stops both workers, frees the trees and the old original
	doc_move(doc, fresh)
	if doc.path_owned {delete(doc.path)}
	doc.path = path
	doc.path_owned = true
	doc.revision = rev + 1
	doc.offset_epoch = epoch + 1
	// The type: doc_open resolved `fresh` as a stranger. A choice the user made
	// (or one remembered) survives a reload, and a sniffed verdict survives a
	// reload with too little to judge. Handed back RAW, before doc_view_apply, so
	// the view's gates read the carried type and the view comes back as it was;
	// the re-resolution runs AFTER the view (below), so it can see the grid it
	// must not take away -- a guess never changes the view (doc_type_resolve).
	carried := prev_src == .User || prev_src == .Remembered || prev_src == .Sniffed
	if carried {doc.file_type, doc.type_src = prev_type, prev_src}
	// Preserve position by byte offset, clamped — the file may have shrunk.
	L := doc.pt.length
	doc.cursor = base.whole_land(&doc.pt, cursor)
	doc.anchor = base.whole_land(&doc.pt, anchor)
	doc.top = clamp(top, 0, L)
	doc.table_cur = cell // it counts only while the caret is where it was
	// Applied after the position clamps, not before: doc_view_apply re-anchors
	// doc.top to a line start when a line-scrolled view is on, and the clamp above
	// would overwrite that. (An earlier draft of this comment claimed the ordering
	// was about doc.path being empty until line 1381 -- it never is: doc_open
	// clones the path into `fresh`, so doc.path is valid the instant doc^ = fresh
	// runs. Sabotaging the order fails through `top`, not through the gates.)
	doc_view_apply(doc, view)
	// Now the content may speak: a sniffed type is re-sniffed against the new
	// bytes, with the view on screen to protect. Before the indexes start, so a
	// lexer change costs no restart (lex_index_restart finds nothing running).
	if carried {doc_type_resolve(doc, .Reload)}
	// doc.disk_stamp is fresh's: doc_open took it before reading (06-03). A stat
	// here, after the read, is what used to lose an append that landed between.
	doc.disk_changed = false
	doc.disk_gone = false
	// The byte witness is fresh's too (doc_move copied it), and save_over is
	// fresh's zero: an agreement to overwrite one version does not survive
	// reading another. Restated so no later carry can bring the old one back.
	doc.save_over = {}
	doc.save_over_unreadable = false
	doc.recovered = false // freshly read; no longer a salvaged copy
	// doc_close stopped the index and nil'd idx.th, and only app_activate starts
	// one lazily -- which never fires again for a tab that is already active. So
	// a reload left the status bar reading "0 lines, indexing 0%" for good, on the
	// log-tailing path this feature exists for.
	doc_index_start(doc)
	lex_index_start(doc) // same reasoning: doc_close nil'd lex_idx.th too
	table_wish_put(doc, wish, wishes)
	// After the view and the index: the find re-run reads the new tree.
	doc_reload_carry_put(doc, &carry)
	// No block_clear needed: doc^ = fresh above already zeroed every
	// block_* field (zero-is-initialization), so a live rectangle cannot
	// survive a reload -- unlike apply_snapshot/doc_select_all/etc, which
	// mutate doc.cursor/anchor in place and so need an explicit clear.
	return true
}

// --- history list ---

// Total states the history can show: every undo entry, the current state, and
// everything on the redo stack (which is stored newest-last, so it reads
// backwards relative to the timeline).
doc_history_len :: proc(doc: ^Document) -> int {
	return len(doc.undo) + 1 + len(doc.redo)
}

// Index of the state the document is currently at.
doc_history_current :: proc(doc: ^Document) -> int {return len(doc.undo)}

// Label for history entry `i`: what produced that state. Every entry carries its
// own description, so a state keeps its label as it moves between the undo and
// redo stacks — deriving it from a neighbor made states rename themselves to
// "Opened" the moment you jumped to one.
doc_history_label :: proc(doc: ^Document, i: int) -> string {
	kind: Edit_Kind
	count := 0
	switch {
	case i < len(doc.undo):
		kind, count = doc.undo[i].kind, doc.undo[i].count
	case i == len(doc.undo):
		kind, count = doc.state_kind, doc.state_count
	case:
		// redo is stored newest-last, so it reads backwards against the timeline
		j := len(doc.redo) - 1 - (i - len(doc.undo) - 1)
		if j < 0 || j >= len(doc.redo) {return "?"}
		kind, count = doc.redo[j].kind, doc.redo[j].count
	}
	switch kind {
	case .Type:
		return fmt.tprintf("Typed %d character%s", count, "" if count == 1 else "s")
	case .Newline:
		return "New line" if count == 1 else fmt.tprintf("%d new lines", count)
	case .Delete:
		return fmt.tprintf("Deleted %d time%s", count, "" if count == 1 else "s")
	case .Paste:
		return "Inserted text"
	case .Replace:
		return "Replaced"
	case .None:
		return "As opened"
	}
	return "Edit"
}

// Move the document to history state `target` by walking undo/redo (history_walk).
// Walking rather than jumping directly keeps both stacks consistent, and each step
// is a tree swap, not a copy of the text.
doc_history_goto :: proc(doc: ^Document, target: int) {
	t := clamp(target, 0, doc_history_len(doc) - 1)
	at := doc_history_current(doc)
	history_walk(doc, t < at, abs(t - at))
	doc.last_edit = .None // a jump always breaks a typing run
}

// --- selection ---
// Selection is [min(anchor,cursor), max(anchor,cursor)); active when anchor != cursor.

doc_sel_range :: proc(doc: ^Document) -> (lo, hi: int) {
	if doc.anchor <= doc.cursor {
		return doc.anchor, doc.cursor
	}
	return doc.cursor, doc.anchor
}

doc_has_sel :: proc(doc: ^Document) -> bool {return doc.anchor != doc.cursor}

@(private = "file")
@(optimization_mode = "favor_size")
set_cursor :: #force_no_inline proc(doc: ^Document, pos: int, select: bool) {
	// A caret move ends a live column rectangle, extending or not: only one of the
	// two selections is drawn, so the other must not exist. With Shift the new
	// selection begins at the caret, which was the rectangle's moving corner.
	// (block_extend writes its own fields and does not come through here.)
	if block_active(doc) {
		doc.anchor = doc.cursor
		block_clear(doc)
	}
	doc.goal = {}
	if pos != doc.cursor {doc.last_edit, doc.typed = .None, {}} // the caret moved: a run is over, also when it comes back
	doc.cursor = pos
	if !select {doc.anchor = pos}
}

// `lo` to `hi`, with the caret at `hi`. Equal: only the caret.
doc_select_range :: proc(doc: ^Document, lo, hi: int) {
	set_cursor(doc, lo, false)
	if hi != lo {set_cursor(doc, hi, true)}
}

// Replace the selection (possibly empty) with `text` (possibly empty) as ONE
// piece-table operation, leaving the caret just past what was written.
//
// One operation, not a delete followed by an insert at the same offset: see
// bookmarks_shift_replace. Pasting over a whole-line selection is the everyday
// way to hit that, so this is the seam it has to be fixed at rather than in
// doc_insert_text alone.
@(private = "file")
replace_sel_raw :: proc(doc: ^Document, text: []u8, span: base.Span) {
	lo, hi := doc_sel_range(doc)
	doc.nl_delta -= count_newlines(doc, lo, hi - lo)
	pt_edit_replace(doc, lo, hi - lo, text, span)
	for b in text {if b == '\n' {doc.nl_delta += 1}}
	doc.cursor = lo + len(text)
	doc.anchor = doc.cursor
}

@(private = "file")
del_sel_raw :: proc(doc: ^Document) {
	replace_sel_raw(doc, nil, {})
}

// Selected text as a freshly-allocated UTF-8 string (empty if no selection, or without
// memory for it).
doc_selected_text :: proc(doc: ^Document, allocator := context.allocator) -> string {
	lo, hi := doc_sel_range(doc)
	if lo == hi {
		return ""
	}
	buf := make([]u8, hi - lo, allocator)
	if len(buf) != hi - lo {
		doc_refuse(doc)
		return ""
	}
	base.pt_read(&doc.pt, lo, buf)
	return string(buf)
}

// --- edits (an active selection is replaced/deleted first, as one undo step) ---
//
// Each returns false when it was refused for want of memory (edit_begin): then nothing
// changed. A caller that goes on to move the caret or to say what it did must ask.

// `kind` labels the entry in the history and decides coalescing: a typed character
// or a newline continues a run of its own kind, a paste always starts a new entry.
doc_insert_text :: proc(doc: ^Document, text: []u8, kind: Edit_Kind = .Paste) -> bool {
	if len(text) == 0 {return true}
	run := Edit_Run.None
	#partial switch kind {
	case .Type:
		run = .Type
	case .Newline:
		run = .Newline
	}
	span, ok := edit_begin(doc, kind, text, run)
	if !ok {return false}
	if w := doc.typed; w.rev + 1 == doc.revision && doc.cursor == w.caret && doc.anchor == w.caret {doc.cursor, doc.anchor = w.end, w.end}
	// With no selection doc_sel_range is (cursor, cursor), so this is a plain
	// insert at the caret; with one it is a single replace rather than a delete
	// and an insert at the same offset (bookmarks_shift_replace explains why the
	// difference is not cosmetic).
	replace_sel_raw(doc, text, span)
	if kind != .Replace && !doc.batch {
		// An accent after the caret has joined what was typed. The caret goes after both, but
		// what is typed next goes right behind this text: an emoji comes as several characters.
		doc.typed = {end = doc.cursor, caret = base.whole_land(&doc.pt, doc.cursor), rev = doc.revision}
		doc.cursor, doc.anchor = doc.typed.caret, doc.typed.caret
	}
	doc.last_edit_at = doc.cursor
	return true
}

// Where the last typed or pasted text ends, and where the caret stands since: after the whole
// character there. It holds while `rev` is the document's, so until the next edit.
Typed_End :: struct {
	end, caret: int,
	rev:        u64,
}

// Replace the selection with `text`, which is allowed to be empty. Find and
// replace routed this through doc_insert_text, which returns early on empty
// input -- before it deletes the selection -- so "replace X with nothing", a
// first-class use of the feature, silently did nothing and said nothing.
doc_replace_sel :: proc(doc: ^Document, text: []u8, kind: Edit_Kind = .Replace) -> bool {
	ok := replace_sel_edit(doc, text, kind)
	// journalmatrixtest: the crash filter between two edits of a batch (Replace
	// All, a column edit).
	when NEWTPAD_TESTS {if g_batch_step_hook != nil && doc.batch {g_batch_step_hook(doc)}}
	return ok
}

@(private = "file")
replace_sel_edit :: proc(doc: ^Document, text: []u8, kind: Edit_Kind) -> bool {
	if len(text) > 0 {return doc_insert_text(doc, text, kind)}
	if !doc_has_sel(doc) {return true}
	return del_sel_edit(doc, key = false)
}

// The selection goes, as a step of its own. Not a `key`: Replace, which goes on finding from
// the caret, by code points.
@(private = "file")
del_sel_edit :: proc(doc: ^Document, key := true) -> bool {
	if _, ok := edit_begin(doc, .Delete, nil); !ok {return false}
	del_sel_raw(doc)
	doc.cursor = base.whole_land(&doc.pt, doc.cursor) if key && !doc.batch else base.pt_char_floor(&doc.pt, doc.cursor)
	doc.anchor = doc.cursor
	doc.last_edit_at = doc.cursor
	return true
}

// Replace the raw byte range [at, at+count) with `text`, as one undo step,
// leaving the cursor just past the inserted text. Used by table cell editing,
// which addresses the source directly rather than via the selection.
doc_replace_range :: proc(doc: ^Document, at, count: int, text: []u8, kind: Edit_Kind = .Replace) -> bool {
	// Clamp to the buffer: a caller's range may have been captured before some
	// other edit shrank the document (a table cell edit holds byte offsets), and
	// an out-of-range pt_delete would fault. Defense in depth -- table view also
	// blocks the commands that could shrink it mid-edit.
	at := clamp(at, 0, doc.pt.length)
	count := clamp(count, 0, doc.pt.length - at)
	if count == 0 && len(text) == 0 {return true}
	span, ok := edit_begin(doc, kind, text)
	if !ok {return false}
	if count > 0 {doc.nl_delta -= count_newlines(doc, at, count)}
	// One pt_edit_replace, not a delete plus an insert at the same offset. This
	// is the path Alt+Up/Alt+Down, Replace All and a column edit all take, and
	// splitting it silently moved a bookmark onto the replacement text --
	// see bookmarks_shift_replace.
	pt_edit_replace(doc, at, count, text, span)
	for b in text {if b == '\n' {doc.nl_delta += 1}}
	doc.cursor = at + len(text)
	doc.anchor = doc.cursor
	doc.last_edit_at = doc.cursor
	doc.last_edit = .None // don't coalesce a later keystroke into this
	return true
}

// A single typed character. A newline is a run of its own kind, so undo stops at line
// boundaries, which is what people expect.
doc_insert_rune :: proc(doc: ^Document, r: rune) {
	bytes, n := utf8.encode_rune(r)
	doc_insert_text(doc, bytes[:n], .Newline if r == '\n' else .Type)
}

// Enter. Writes the document's own terminator rather than a bare LF: on a CRLF
// file a lone '\n' mixes line endings for good, and doc.eol is detected once at
// open, so nothing downstream notices or reports it.
doc_insert_newline :: proc(doc: ^Document) {
	if doc.eol == .CRLF {
		// kind: .Newline (not the doc_insert_text default of .Paste) so undo
		// history still reads "New line" and a following keystroke still
		// breaks the typing run, exactly as the LF path below does.
		doc_insert_text(doc, transmute([]u8)string("\r\n"), .Newline)
		return
	}
	// .LF and .Mixed both land here: .Mixed means the file already disagrees
	// with itself, so there is no right terminator to pick, and LF is the same
	// harmless default detect_line_ending falls back to.
	doc_insert_rune(doc, '\n')
}

doc_backspace :: proc(doc: ^Document) {
	if doc_has_sel(doc) {
		del_sel_edit(doc)
		return
	}
	if doc.cursor <= 0 {return}
	doc.cursor = base.whole_land(&doc.pt, doc.cursor) // Find can leave it inside a character
	doc.anchor = doc.cursor
	// An emoji, a flag or a CRLF as a whole, of a letter the last accent (base.whole_back).
	p := base.whole_back(&doc.pt, doc.cursor)
	breaks := count_newlines(doc, p, doc.cursor - p)
	if _, ok := edit_begin(doc, .Delete, nil, .Back, breaks > 0); !ok {return}
	doc.nl_delta -= breaks
	pt_edit_delete(doc, p, doc.cursor - p)
	p = base.whole_land(&doc.pt, p) // what was on both sides can be one character now
	doc.cursor, doc.anchor = p, p
	if block_active(doc) {block_clear(doc)}
	doc.last_edit_at = p
}

doc_delete_fwd :: proc(doc: ^Document) {
	if doc_has_sel(doc) {
		del_sel_edit(doc)
		return
	}
	doc.cursor = base.whole_land(&doc.pt, doc.cursor) // as in doc_backspace
	doc.anchor = doc.cursor
	if doc.cursor >= doc.pt.length {return}
	// A CRLF break is one unit: deleting forward from the content end (the CR;
	// see doc_cursor_end) must take the LF with it, or the buffer still renders
	// two lines -- the keystroke looks dead -- and the stray LF corrupts an
	// otherwise-CRLF file on save.
	n := base.whole_next(&doc.pt, doc.cursor) - doc.cursor
	breaks := count_newlines(doc, doc.cursor, n)
	if _, ok := edit_begin(doc, .Delete, nil, .Forward, breaks > 0); !ok {return}
	doc.nl_delta -= breaks
	pt_edit_delete(doc, doc.cursor, n)
	doc.cursor = base.whole_land(&doc.pt, doc.cursor) // as in doc_backspace
	doc.anchor = doc.cursor
	doc.last_edit_at = doc.cursor
}

// Bytes scanned/allocated/copied per line-move press. This path is not
// navigation -- it scans, then allocates, then copies, then inserts -- so it
// needs its own budget well above RENDER_LINE_CAP's per-frame render bound.
// 2 MiB comfortably covers any real line (minified JSON lines run to a few
// hundred KB in practice) while keeping the worst case a bounded, synchronous
// blip on the input thread rather than an open-ended scan of a multi-GB file.
MOVE_LINE_BUDGET :: 2 * 1024 * 1024

// The end of a line's content (excluding its terminator) and the terminator's
// length in bytes: 0 if `line_start` begins the buffer's final, unterminated
// line, 1 for a bare LF, 2 for CRLF. pt_line_end stops at the '\n', which for
// a CRLF line leaves the '\r' looking like content -- doc_cursor_end peels the
// same byte off for the same reason. doc_move_lines needs this split to
// reason about "line plus its following terminator" as one unit, so a swap
// never cuts a CRLF pair in half.
//
// Capped: `ok` is false when no terminator (or buffer end) was found within
// `cap` bytes of `line_start`, meaning the line is longer than the move
// budget, or when a read was refused (a file source whose file changed on disk:
// the scan stops at the zeros rather than walking past them to a newline that
// is not the line's). The caller must bail rather than trust
// content_end/term_len, or a pathologically long line gets split instead of
// refused.
//
// NOT file-private since 2026-08-06: reflow.odin needs the same line-span
// contract, and reimplementing it there would put the cap's "bail rather than
// trust the result" rule in two places -- which is the one thing this proc exists
// to keep in one.
line_span_cap :: proc(pt: ^base.Piece_Table, line_start, cap: int) -> (content_end, term_len: int, ok: bool) {
	nl, exact := base.pt_line_end_cap_ex(pt, line_start, cap)
	if !exact {
		return 0, 0, false // the budget ran out or a read was refused before the line's own terminator
	}
	if nl >= pt.length {
		return pt.length, 0, true
	}
	if nl > 0 && base.pt_crlf_at(pt, nl - 1) {
		return nl - 1, 2, true
	}
	return nl, 1, true
}

// A defensive copy of pt[pos:pos+n) on the frame arena, for assembling
// doc_move_lines' replacement text out of relocated pieces. nil for n <= 0 so
// appending it is a no-op rather than an out-of-range read.
@(private = "file")
read_range :: proc(pt: ^base.Piece_Table, pos, n: int) -> []u8 {
	if n <= 0 {return nil}
	buf := make([]u8, n, context.temp_allocator)
	base.pt_read(pt, pos, buf)
	return buf
}

// Alt+Up / Alt+Down: move every logical line the selection touches up or down
// past its neighbor, keeping the selection so the key can be held and the
// move repeated. One undo entry per press; no wraparound -- the first line
// has nothing above it and the last has nothing below, so those are a no-op
// rather than a rotation. (Declined: duplicating the line instead of moving
// it -- a different command, not this one.)
//
// The hazard is terminators: they live BETWEEN lines, and the buffer's last
// line usually has none. Terminators keep their positions -- only the two
// lines swap between them. The separator between A and `other` is always the
// one that already separated them before the swap (physically A's own, when A
// sat first and moved down past `other`; physically `other`'s own, when
// `other` sat first and A moved up past it) -- and it always exists, by the
// same reasoning that makes the no-neighbor cases below a bail rather than
// an edit. The separator after the pair is whichever one already followed the
// physically-second piece, carried over unchanged -- so it is empty exactly
// when that piece was the buffer's true unterminated last line, with no
// separate case needed for it. No synthesis, ever: a line move relocates
// bytes, it never invents or discards a terminator, so a `.Mixed` document's
// line endings are untouched anywhere the user didn't touch them. Everything
// else -- both lines' own text -- is untouched bytes, just relocated. One
// doc_replace_range over the whole region, so no intermediate state ever
// exists and no offset can drift mid-edit.
doc_move_lines :: proc(doc: ^Document, delta: int) {
	context.allocator, context.temp_allocator = edit_mem_begin()
	orig_anchor, orig_cursor := doc.anchor, doc.cursor

	// Both line-start scans run before any bail below, so an uncapped scan here
	// would make the no-op case (e.g. the cursor sitting on a single giant line)
	// the expensive one. A cap hit means the real line start is more than the
	// budget away -- bail rather than guess.
	lo, lo_exact := base.pt_line_start_cap(&doc.pt, min(orig_anchor, orig_cursor), MOVE_LINE_BUDGET)
	if !lo_exact {return}
	// A selection ending at column 0 of a line does not take that line along --
	// the line commands' rule (line_cmd_region, linecmd.odin), and VS Code's. The
	// selection is restored by a shift of A's displacement either way, and an end
	// just past A's terminator moves with A, so it stays just past it.
	sel_end := max(orig_anchor, orig_cursor)
	if sel_end > min(orig_anchor, orig_cursor) && sel_end > lo && byte_at(doc, sel_end - 1) == '\n' {sel_end -= 1}
	last_start, last_exact := base.pt_line_start_cap(&doc.pt, sel_end, MOVE_LINE_BUDGET)
	if !last_exact {return}
	end_a, term_a, a_ok := line_span_cap(&doc.pt, last_start, MOVE_LINE_BUDGET)
	if !a_ok {return}

	if delta < 0 && lo == 0 {return} // first line: no line above to swap with
	// `end_a + term_a` (not the brief's raw pt_line_end) is A's true span end,
	// terminator included: a last line WITH a trailing newline has term_a > 0
	// but still has no next line to swap with, since the terminator is the
	// last byte in the buffer. Using the raw, un-peeled pt_line_end here
	// under-counts a CRLF terminator by one byte and would fail to bail on
	// exactly that case (see the report's arithmetic on "last line down").
	if delta > 0 && end_a + term_a >= doc.pt.length {return} // last line: no line below

	// `other` is the neighbor A swaps with -- the next line moving down, the
	// previous line moving up -- and `a_first` says which of A/other lands
	// first in the new byte order.
	other_start, other_end, other_term: int
	region_lo, region_hi: int
	a_first: bool
	if delta > 0 {
		other_start = end_a + term_a
		ok: bool
		other_end, other_term, ok = line_span_cap(&doc.pt, other_start, MOVE_LINE_BUDGET)
		if !ok {return}
		region_lo, region_hi = lo, other_end + other_term
		a_first = false
	} else {
		exact: bool
		other_start, exact = base.pt_line_start_cap(&doc.pt, lo - 1, MOVE_LINE_BUDGET)
		if !exact {return}
		ok: bool
		other_end, other_term, ok = line_span_cap(&doc.pt, other_start, MOVE_LINE_BUDGET)
		if !ok {return}
		region_lo, region_hi = other_start, end_a + term_a
		a_first = true
	}

	// MOVE_LINE_BUDGET only bounded the individual scans above -- it said
	// nothing about region_hi - region_lo, the span that's about to be read,
	// copied and pushed through doc_replace_range (delete + insert + an undo
	// tree clone). A short last line with a multi-GB selection above it (click
	// line 2, Ctrl+Shift+End, Alt+Up) sailed through every _cap check while
	// read_range below allocated and copied the whole remainder of the file on
	// the input thread. Bail here, once both region ends are known, so the
	// neighbor's size counts against the budget too, not just the selection's.
	if region_hi - region_lo > MOVE_LINE_BUDGET {return}

	a_bytes := read_range(&doc.pt, lo, end_a - lo)
	other_bytes := read_range(&doc.pt, other_start, other_end - other_start)
	a_term_bytes := read_range(&doc.pt, end_a, term_a)
	other_term_bytes := read_range(&doc.pt, other_end, other_term)
	// A refused read left zeros in these copies; writing them back would splice
	// NULs into the document as a real edit (doc_sort_lines has the same guard).
	// Peeked: the frame's doc_fault_pending still recovers.
	if base.pt_faulted(&doc.pt) {return}

	// sep_mid is whichever piece sat PHYSICALLY first before the swap: A when
	// moving down (A preceded other), other when moving up (other preceded A).
	// sep_end is the other one's own terminator, carried over unchanged as the
	// separator after the pair -- see the doc comment above for why this needs
	// no synthesis and no unterminated-tail special case.
	sep_mid := a_term_bytes if delta > 0 else other_term_bytes
	sep_end := other_term_bytes if delta > 0 else a_term_bytes

	first_bytes := a_bytes if a_first else other_bytes
	second_bytes := other_bytes if a_first else a_bytes

	out := make(
		[dynamic]u8,
		0,
		len(first_bytes) + len(sep_mid) + len(second_bytes) + len(sep_end),
		context.temp_allocator,
	)
	append(&out, ..first_bytes)
	append(&out, ..sep_mid)
	append(&out, ..second_bytes)
	append(&out, ..sep_end)
	if edit_mem_failed(doc) {return}

	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, region_lo, region_hi - region_lo, out[:])
	if !doc_batch_end(doc, 1) {return}

	// doc_replace_range collapses to a single caret past the inserted text;
	// restore the selection so Alt+Up/Down can be held and the move repeated.
	// A's internal bytes kept their relative layout, so shifting both ends by
	// A's net displacement reproduces the original selection exactly. Except its last break:
	// a selection of whole lines that is now the end of a text without one would end behind
	// the text, and a copy of it had a NUL there. And two pieces that meet can make one
	// character (a CR and its LF): the ends are never inside (whole_land does both).
	new_a_start := region_lo if a_first else region_lo + len(first_bytes) + len(sep_mid)
	shift := new_a_start - lo
	doc.anchor = base.whole_land(&doc.pt, orig_anchor + shift)
	doc.cursor = base.whole_land(&doc.pt, orig_cursor + shift)
	doc.last_edit_at = doc.cursor
}

// --- sort lines / remove duplicate lines ---
//
// Three commands over one procedure, because the only thing that differs is what
// happens to the line list in the middle: the scope resolution, the cap, the
// terminator handling, the single write and the bookmark consequence are shared
// and each of them is a place a second copy would drift.
//
// The shape is doc_move_lines': resolve a whole-line region, read it ONCE, build
// the replacement in a private buffer, and write it back with ONE
// doc_replace_range inside a doc_batch_begin/end pair. Not a per-line edit loop
// -- the design's measurement is 2,000 per-row splices at 64 ms with the tree left
// fragmented so every later read pays, where one region replace costs what a
// single edit costs.

// The region a sort will read, allocate and copy in one go, on the input thread.
// 16 MiB is eight times MOVE_LINE_BUDGET: a sort is a deliberate, once-in-a-while
// action rather than a held key, so it can afford more than a line move, but it
// still must not turn "Ctrl+A, sort" on a multi-GB log into an unbounded copy.
SORT_MAX_BYTES :: 16 * 1024 * 1024
// ...and the line count, which the byte cap does not bound on its own: 16 MiB of
// "a\n" is eight million lines, and the sort's own bookkeeping (a Sort_Line per
// line, plus a map entry per line for dedupe) is what costs there, not the bytes.
// Whichever binds first refuses.
SORT_MAX_LINES :: 1_000_000

// What a sort did, so the caller can post the note. doc.odin has no ^App (the
// same layering block_extend keeps), so the refusal text lives in commands.odin
// beside every other refusal note.
Sort_Result :: enum u8 {
	Ok, // the region was rewritten
	Unchanged, // already sorted / no duplicates -- nothing written, NO undo entry
	Too_Big, // over SORT_MAX_BYTES or SORT_MAX_LINES: refused, nothing changed
	Unresolved, // a line start or line end further than the cap away: refused
	Faulted, // the region's read was refused by the file source: refused, nothing changed
}

Sort_Mode :: enum u8 {
	Ascending,
	Descending,
	Dedupe,
}

// One line of the region: a slice INTO the read-once buffer (which does not move
// while the sort runs) plus where the line started out.
//
// `idx` is not decoration -- it is the final tie-break in both comparators, and
// it is what makes the sort STABLE. slice.sort_by is smoothsort and explicitly
// "not guaranteed to be stable", so without a tie-break the order of `Foo` and
// `foo` -- equal under a case-insensitive compare -- would be whatever the heap
// happened to do. With it the comparator is a total order and the result is the
// stable one by construction, independent of the algorithm underneath.
@(private = "file")
Sort_Line :: struct {
	text: []u8,
	idx:  int,
}

// Ascending and descending as two procs rather than one plus a flag: slice.sort_by
// takes a plain proc with no closure, and a package-level "which direction is this
// sort" variable is exactly the kind of hidden state that makes two call sites
// disagree. Note both tie-break on `idx` ASCENDING: descending reverses the ORDER,
// not the ties, so equal lines keep their original relative order either way --
// which is also why this cannot be reverse_sort over the ascending comparator.
@(private = "file")
sort_less_asc :: proc(a, b: Sort_Line) -> bool {
	c := sort_cmp_ci(a.text, b.text)
	return c < 0 if c != 0 else a.idx < b.idx
}

@(private = "file")
sort_less_desc :: proc(a, b: Sort_Line) -> bool {
	c := sort_cmp_ci(a.text, b.text)
	return c > 0 if c != 0 else a.idx < b.idx
}

@(private = "file")
sort_lower :: proc(b: u8) -> u8 {return b + 32 if b >= 'A' && b <= 'Z' else b}

// Case-insensitive (ASCII) byte order, ties broken by length. Not a locale
// collation and not Unicode case folding: this is the "no options" sort of
// principle 3, and the audience is log lines and identifiers.
//
// The limitation, stated rather than left to be discovered: sort_lower folds
// A-Z and nothing else, so a-umlaut and A-umlaut do NOT fold and a mixed-case
// German list is not alphabetized the way a German speaker would write it.
// Carried deliberately -- a Unicode case-folding table is a dependency and a
// size cost a notepad's sort does not earn. It has one property worth knowing
// though: comparing UTF-8 BYTEWISE is codepoint order, so non-ASCII lines still
// sort deterministically and sensibly WITHIN a script. What is missing is case
// pairing, not ordering.
@(private = "file")
sort_cmp_ci :: proc(a, b: []u8) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		ca, cb := sort_lower(a[i]), sort_lower(b[i])
		if ca != cb {return -1 if ca < cb else 1}
	}
	if len(a) != len(b) {return -1 if len(a) < len(b) else 1}
	return 0
}

// Split [0,len(buf)) into lines and their terminators, producing exactly
// (newlines + 1) lines and (newlines) terminators — because the final line is
// appended unconditionally, whether or not it is empty.
//
// A previous version of this comment justified that by claiming `buf` never
// ends with a terminator. **That is false**, and the batch-10 whole-branch
// review caught it: when the region's last line is empty, `line_span_cap`
// returns `content_end == line_start`, so `hi` lands just past the preceding
// '\n' and `buf` does end with one. Worked example — `"b\na\n\n"` with no
// selection gives `lo=0, hi=4, buf="b\na\n"`. The count identity survives
// anyway (that trailing '\n' contributes a newline AND an empty final line),
// which is why nothing was broken; but the reason had to be right, because
// doc_sort_lines' line cap is written against it.
//
// `terms[i]` is the LENGTH of the terminator that followed input line i -- 2 for
// CRLF, 1 for LF. A 2 is always exactly "\r\n" by construction, which is what
// lets the join re-emit it from the length alone.
//
// Terminators are indexed by POSITION, not carried with their line, and that is
// the whole line-ending story here. doc_move_lines takes the same view ("only
// the two lines swap between them"), and it is stronger than re-emitting
// doc.eol: a CRLF file comes back CRLF and an LF file LF, but so does a region
// that disagrees with doc.eol -- which is reachable, because detect_line_ending
// only sniffs the head of the file while the region can be anywhere in
// it. Nothing is normalized, invented or discarded; the same terminator bytes
// come back in the same places.
@(private = "file")
sort_split_lines :: proc(buf: []u8, lines: ^[dynamic]Sort_Line, terms: ^[dynamic]u8) {
	start := 0
	for i := 0; i < len(buf); i += 1 {
		if buf[i] != '\n' {continue}
		end := i
		tl := 1
		if end > start && buf[end - 1] == '\r' {
			end -= 1
			tl = 2
		}
		append(lines, Sort_Line{text = buf[start:end], idx = len(lines)})
		append(terms, u8(tl))
		start = i + 1
	}
	append(lines, Sort_Line{text = buf[start:], idx = len(lines)})
}

// See line_unresolved (linecmd.odin): a refused read is .Faulted, not "too long".
@(private = "file")
sort_unresolved :: proc(doc: ^Document) -> Sort_Result {
	return .Faulted if base.pt_faulted(&doc.pt) else .Unresolved
}

// Sort, or dedupe, the selected lines expanded to whole lines at both ends --
// the whole document when there is no selection.
//
// Expanding is not optional: a selection almost never lands exactly on line
// boundaries, and sorting a partial first or last line corrupts it.
//
// Bookmarks: every bookmark INSIDE the region is dropped, every one outside is
// kept, and neither is coded here. The single write goes through
// doc_replace_range -> pt_edit_replace, whose one rule already says exactly
// that (bookmarks_shift_replace: `at <= b < at+n` is dropped; `b < at` is
// untouched; `b >= at+n` shifts). That is deliberate and it is the pointd's one-seam collapse -- a sort reorders lines, so no shift can express
// where a bookmark went, and leaving one pointing at whatever line landed on
// its offset is the Alt+Down bug that shipped. `Reload from Disk` drops for the
// same reason.
//
// A bookmark exactly AT the region's far edge (b == hi) is DROPPED, and that is
// correct -- but not for the reason this comment used to give. It claimed the
// replacement ends in '\n' whenever hi is not the buffer end, which is backwards:
// the region stops at a line's CONTENT end, so the replacement ends with the
// last output line's CONTENT and ends in '\n' only when that line is empty.
// bookmarks_shift_replace's `b == at+n` rule therefore almost never keeps such a
// bookmark. Both directions verified: "a\n\n\n" with a bookmark at 3, ascending,
// drops it; "\nb\n\n" descending keeps it.
//
// It stays dropped because b == hi is only REACHABLE when the region's last line
// is empty -- anywhere else hi sits at a content end, and the byte after it is a
// terminator, so no bookmark (which is always a line start) can be there at all.
// So a bookmark at hi always names an empty line: there is no content for it to
// be silently re-pointed at, and losing it errs in the same direction as every
// other bookmark inside the region. Undo restores the whole set.
doc_sort_lines :: proc(doc: ^Document, mode: Sort_Mode) -> Sort_Result {
	if doc == nil || doc.kind != .Text || doc.pt.length == 0 {return .Unchanged}
	context.allocator, context.temp_allocator = edit_mem_begin()

	sel_lo, sel_hi := doc_sel_range(doc)
	if !doc_has_sel(doc) {sel_lo, sel_hi = 0, doc.pt.length}

	lo, lo_exact := base.pt_line_start_cap(&doc.pt, sel_lo, SORT_MAX_BYTES)
	if !lo_exact {return sort_unresolved(doc)}

	// A range that ends exactly ON a line start does not include that line --
	// the convention every editor with this command uses, and here it is also
	// what stops "no selection" (sel_hi == pt.length) from feeding the trailing
	// empty line of a newline-terminated file into the sort, where it would
	// float to the top and turn "a\nb\n" into "\na\nb".
	end_pos := sel_hi
	if end_pos > lo && end_pos > 0 && byte_at(doc, end_pos - 1) == '\n' {end_pos -= 1}

	last_start, last_exact := base.pt_line_start_cap(&doc.pt, end_pos, SORT_MAX_BYTES)
	if !last_exact {return sort_unresolved(doc)}
	// The region stops at the last line's CONTENT end, terminator excluded, so
	// the document's trailing terminator (or its absence) is never part of what
	// is rewritten. That is what makes "does this file end with a newline"
	// survive by construction rather than by an end-of-join special case -- the
	// bytes are simply never read and never written.
	hi, _, span_ok := line_span_cap(&doc.pt, last_start, SORT_MAX_BYTES)
	if !span_ok {return sort_unresolved(doc)}
	if hi <= lo {return .Unchanged}
	if hi - lo > SORT_MAX_BYTES {return .Too_Big}

	buf := make([]u8, hi - lo)
	defer delete(buf)
	// A read out of a FILE-BACKED original can fail: another process truncates
	// the file underneath us, the file source refuses the read, read_rec
	// (piecetable.odin) sets pt.fault and leaves the uncopied tail ZEROED. Every
	// other reader of a faulted region only DISPLAYS it for one frame; this one
	// would write it back as a real edit, splicing a run of NULs into the
	// document and marking it modified. main.odin's doc_fault_pending recovery
	// runs after the command and only reacts to the source -- it cannot un-write
	// them, and the undo entry it would leave behind restores a tree read out of
	// the same broken source.
	//
	// Peeked, not taken: doc_fault_pending must still see the flag this frame and
	// recover. A short return from pt_read is checked too, because a truncation
	// that lands exactly on a piece boundary can end the copy without any
	// individual copy faulting.
	if base.pt_read(&doc.pt, lo, buf) != len(buf) || base.pt_faulted(&doc.pt) {return .Faulted}

	// The line cap, checked BEFORE the split rather than after it. The byte cap
	// is correctly ahead of its own allocation (the make above); this one was
	// not, and the constant's comment names the very cost it failed to bound --
	// "a Sort_Line per line ... is what costs there". 16 MiB of bare '\n' is 16
	// million Sort_Lines at 24 bytes each, plus the two dynamic arrays doubling
	// their way up to it: several hundred megabytes allocated, on the input
	// thread, only to be thrown away by a refusal one line later.
	//
	// sort_split_lines appends one line per '\n' plus one final line — appended
	// unconditionally, whether or not it is empty — so newlines+1 IS len(lines),
	// the same test rather than an approximation of it. (An earlier version of
	// this comment reached the same identity via "buf never ends with a
	// terminator", which is not true when the region's last line is empty; see
	// sort_split_lines. Right answer, wrong reason.) One pass over a buffer that
	// is already in cache is the whole price of knowing first.
	//
	// After the READ, though, and that part is unchanged: the byte cap already
	// bounds the read, and the line count is not knowable without it. Nothing has
	// been written either way, which is what makes both caps refusals rather than
	// partial edits.
	nl := 0
	for b in buf {if b == '\n' {nl += 1}}
	if nl + 1 > SORT_MAX_LINES {return .Too_Big}

	lines := make([dynamic]Sort_Line, 0, 64)
	defer delete(lines)
	terms := make([dynamic]u8, 0, 64)
	defer delete(terms)
	sort_split_lines(buf, &lines, &terms)
	if edit_mem_failed(doc) {return .Unchanged} // before `terms` is read: it may be short
	if len(lines) < 2 {return .Unchanged}

	out_lines := lines[:]
	switch mode {
	case .Ascending:
		slice.sort_by(out_lines, sort_less_asc)
	case .Descending:
		slice.sort_by(out_lines, sort_less_desc)
	case .Dedupe:
		// Exact bytes, not the sort's case-insensitive key: `Foo` and `foo` are
		// different lines. Keep the FIRST occurrence and drop every later one
		// regardless of distance -- not uniq's adjacent-only collapse, which
		// silently leaves duplicates on unsorted input and reads as broken.
		seen := make(map[string]bool, 1 << 8)
		defer delete(seen)
		keep := 0
		for l in lines {
			s := string(l.text)
			if s in seen {continue}
			seen[s] = true
			lines[keep] = l
			keep += 1
		}
		out_lines = lines[:keep]
	}

	out := make([dynamic]u8, 0, len(buf))
	defer delete(out)
	for l, i in out_lines {
		append(&out, ..l.text)
		// Positional terminators (see sort_split_lines). len(out_lines) <=
		// len(lines) always, so terms[i] exists for every i < len(out_lines)-1.
		if i < len(out_lines) - 1 {
			if terms[i] == 2 {append(&out, '\r')}
			append(&out, '\n')
		}
	}

	// Nothing to write. Crucially this is checked BEFORE doc_batch_begin, whose
	// push_undo would otherwise mark the document modified and push an entry
	// that restores the state it is already in -- an undo step that does
	// nothing is worse than no undo step, and it evicts a real one from
	// UNDO_MAX. block_delete's own no-op guard exists for the same reason.
	if edit_mem_failed(doc) || slice.equal(out[:], buf) {return .Unchanged}

	had_sel := doc_has_sel(doc)
	// The batch pair is CURRENTLY INERT, and kept anyway. Verified by deletion:
	// with a SINGLE doc_replace_range the entry count is 1 either way --
	// doc_batch_begin's push_undo takes the one snapshot and doc_replace_range's
	// own then returns early on doc.batch, so removing the pair just moves which
	// call takes it. doc_batch_end's state_count = max(1,1) equals push_undo's 1,
	// and both paths end at last_edit = .None. Deleting these two lines leaves
	// sortlinestest, bookmarktest, historytest, replacetest and blocktest all at
	// zero failures, and no test can be written that it would fail.
	//
	// What actually delivers the one-undo-entry property is the single write, and
	// that is what sl_undo asserts against (12 lines -> 1 entry; a per-line loop
	// reads 24). This pair is the guard the moment a second write appears beside
	// it, it costs nothing, and it is the documented idiom -- but it is not the
	// mechanism, and the plan was wrong to treat it as one.
	doc_batch_begin(doc, .Replace)
	doc_replace_range(doc, lo, hi - lo, out[:])
	if !doc_batch_end(doc, 1) {return .Unchanged}

	// Keep the affected region selected when the user had a selection, so a
	// second command (sort, then dedupe) can follow without re-selecting;
	// collapse to the region start when they did not, because doc_replace_range
	// leaves the caret past the inserted text and the end of a just-sorted whole
	// document is nowhere the user asked to be. Either way the ORIGINAL offsets
	// are gone on purpose: the lines moved, so preserving the caret's byte offset
	// would put it in the middle of an unrelated line.
	if had_sel {
		doc.anchor, doc.cursor = lo, lo + len(out)
	} else {
		// `lo`, not 0 -- though with no selection lo IS always 0 (sel_lo is 0 and
		// the line start of 0 is 0), so no test can tell the two apart and saying
		// so here is worth more than a check that cannot fail. It is written as lo
		// because the statement is "collapse to the start of what was sorted"; if
		// the no-selection scope ever stops being the whole document, this line is
		// already right.
		doc.anchor, doc.cursor = lo, lo
	}
	doc.last_edit_at = doc.cursor
	return .Ok
}

// --- cursor movement (select=true extends the selection) ---

doc_cursor_left :: proc(doc: ^Document, select: bool) {
	if !select && doc_has_sel(doc) {
		lo, _ := doc_sel_range(doc)
		set_cursor(doc, base.whole_floor(&doc.pt, lo), false) // collapse to selection start
		return
	}
	// One whole character, and a CRLF break is one: the caret never lands between
	// CR and LF, the phantom cell at end of line, from the other side.
	set_cursor(doc, base.whole_prev(&doc.pt, doc.cursor), select)
}

doc_cursor_right :: proc(doc: ^Document, select: bool) {
	if !select && doc_has_sel(doc) {
		_, hi := doc_sel_range(doc)
		set_cursor(doc, base.whole_land(&doc.pt, hi), false) // collapse to selection end
		return
	}
	set_cursor(doc, base.whole_next(&doc.pt, doc.cursor), select)
}

enc_name :: proc(e: base.Encoding) -> string {return base.encoding_name(e)}

// The 1-based line of the caret and whether it is exact (doc_line_at). An exact
// answer is cached on the caret and offset_epoch, so a still caret costs nothing;
// an estimate is recomputed every call (it is a binary search, no scan), so the
// cell turns exact on the first frame after the line index passes the caret.
STATUS_LINE_CAP :: 4 * 1024 * 1024
doc_cursor_line :: proc(doc: ^Document) -> (line: int, exact: bool) {
	if doc.status_exact && doc.cursor == doc.status_cursor && doc.offset_epoch == doc.status_epoch {
		return doc.status_line, true
	}
	line, exact = doc_line_at(doc, doc.cursor)
	doc.status_cursor, doc.status_epoch = doc.cursor, doc.offset_epoch
	doc.status_line, doc.status_exact = line, exact
	return
}

// THE ONE PRODUCER of "which line is byte `off` on": the status cell, Go To
// Line's agreement check, the live driver's `state` and its by-line targeting
// all read it. 1-based; `line == 0` means there is nothing to say yet.
//
// It used to be `1 + count_newlines(doc, 0, off)` under STATUS_LINE_CAP and 0
// past it -- so past 4 MiB the bar showed no `Ln` at all, even with the line
// index finished and exact (a 200 MB log at Ctrl+End read `Col 1`). The index
// was the right source all along; the gutter has read it since an earlier change.
//
// In order:
//   1. the line index (doc_line_no_at): exact and bounded, the normal answer;
//   2. a count from the newest exact anchor at or below `off` -- byte 0, or the
//      edit floor of a buffer edited while its index was still building --
//      when that is within STATUS_LINE_CAP: exact;
//   3. otherwise an ESTIMATE from the published checkpoints' line density,
//      `exact = false`. Shown as `Ln ~N`, never as a plain number: development-
//      loop the design's Shape A is a bounded look printed as though it saw everything.
doc_line_at :: proc(doc: ^Document, off: int) -> (line: int, exact: bool) {
	if off < 0 || off > doc.pt.length {return 0, false}
	if ln, ok := doc_line_no_at(doc, off); ok {return ln + 1, true}
	if off <= STATUS_LINE_CAP {return 1 + count_newlines(doc, 0, off), true}
	if f := doc.idx.edit_floor; f < off && off - f <= STATUS_LINE_CAP {
		if fl, ok := doc_line_no_at(doc, f); ok {return fl + 1 + count_newlines(doc, f, off - f), true}
	}
	return doc_line_estimate(doc, off), false
}

// An estimate of the 1-based line of `off` from the index's published
// checkpoints, 0 when nothing has been published. Never exact, and never read
// as exact: doc_line_at returns it with `exact = false`.
//
// From the nearest checkpoint at or below `off`, plus the bytes after it at the
// density of everything indexed so far. In the unrepaired mode the checkpoints
// are in the original's coordinates, which an edit has moved -- that is what an
// estimate is for.
doc_line_estimate :: proc(doc: ^Document, off: int) -> int {
	idx := &doc.idx
	n := intrinsics.atomic_load(&idx.ckpt_n)
	if n == 0 {
		// Nothing published yet (the first moments of an open): the head's own
		// density, from one bounded read, so the cell is never blank.
		head := min(doc.pt.length, LINE_CKPT_STRIDE)
		if head <= 0 {return 0}
		return max(1, 1 + int(f64(off) * f64(count_newlines(doc, 0, head)) / f64(head)))
	}
	last := idx.ckpts[n - 1]
	if last.offset <= 0 {
		// One checkpoint at byte 0: the running count is the only density there is.
		ind, lc := intrinsics.atomic_load(&idx.indexed), intrinsics.atomic_load(&idx.line_count)
		if ind <= 0 {return 0}
		return 1 + int(f64(off) * f64(lc) / f64(ind))
	}
	density := f64(last.line_no) / f64(last.offset)
	lo, hi := 0, n
	for lo < hi {
		mid := (lo + hi) / 2
		if idx.ckpts[mid].offset <= off {lo = mid + 1} else {hi = mid}
	}
	ck := idx.ckpts[max(lo - 1, 0)]
	return max(1, ck.line_no + 1 + int(f64(off - ck.offset) * density))
}

// The byte offset of the start of 1-based line `n`, or of the last line when the
// buffer has fewer. Go To Line's producer, and doc_line_at's inverse: it starts
// from the line index's checkpoint below the target and walks the few lines
// after it, so `:2026826` on a 200 MB log is a stride's walk, not two million
// line steps from byte 0. A checkpoint is used only when doc_line_at's own
// source (doc_line_no_at) confirms it describes the document's bytes -- an
// unrepaired index past an edit does not -- else the walk starts at byte 0.
//
// ok = false when the walk met a refused read: the offset would be a line
// counted over zeros, so Go to Line refuses rather than land somewhere wrong.
doc_line_offset :: proc(doc: ^Document, n: int) -> (off: int, ok: bool) {
	t := max(n, 1) - 1 // 0-based target
	p, at := 0, 0 // a line start and its 0-based line... or a checkpoint inside line `at`
	idx := &doc.idx
	if cnt := intrinsics.atomic_load(&idx.ckpt_n); t > 0 && cnt > 0 {
		lo, hi := 0, cnt
		for lo < hi {
			mid := (lo + hi) / 2
			if idx.ckpts[mid].line_no < t {lo = mid + 1} else {hi = mid}
		}
		if lo > 0 {
			ck := idx.ckpts[lo - 1]
			if ln, ok := doc_line_no_at(doc, ck.offset); ok && ln == ck.line_no {
				p, at = ck.offset, ck.line_no
			}
		}
	}
	// From `p` inside line `at`, each step lands on the next line's start.
	for at < t {
		np, known := base.pt_next_line_start_ex(&doc.pt, p)
		if !known {return p, false}
		if np == p {break}
		p = np
		at += 1
	}
	return p, true
}

// Lines spanned by the selection, for the design's `42 selected, 3 lines`. 0 means "too
// far to state", which is doc_cursor_line's contract above and for the same
// reason: the status bar omits whichever number it cannot honestly produce
// rather than printing a bounded scan's answer as though it saw everything --
// the project notes Shape A, which has cost this codebase seven bugs.
//
// ITS OWN CAP, far below STATUS_LINE_CAP's 4 MiB, and the reason is a measurement
// this project already paid for. block.odin:709 records replacing a doc_cursor_line
// that counted newlines from byte 0 "(up to STATUS_LINE_CAP = 4 MiB, MEASURED
// ~3ms) on every mouse-move frame". This runs from status_bar_layout, i.e. from
// the DRAW -- and the memo below keys on the range, so a drag-select misses it on
// every single frame as `hi` grows. At 4 MiB that is ~3ms a frame (18% of a 60 Hz
// budget) rising with the selection, which makes the drag O(n^2) overall and puts
// back the exact scan block.odin removed.
//
// 256 KiB is ~1/16th of that. A selection past it counts the characters of its
// first SEL_LINE_CAP bytes and no lines, and the bar says `N+ selected`: a lower
// bound that says it is one (the filter view's convention), never a number that
// looks exact and is not (the project notes, Shape A). Its byte length would be
// free, but it is a different unit, so showing it there would change the meaning
// of the number at the cap.
SEL_LINE_CAP :: 256 * 1024

// The selection's size for the design's `42 selected, 3 lines`: CHARACTERS, a line
// break counting none (the owner's decision, 2026-12-19; it printed hi - lo, so
// a CRLF counted 2 and an emoji 4). `exact` is false past SEL_LINE_CAP, and then
// `chars` covers only the first SEL_LINE_CAP bytes and `lines` is 0.
//
// MEMOIZED ON THE RANGE, THE BUFFER LENGTH AND offset_epoch. The length alone
// missed a same-length Replace All, or an undo that restores both endpoints.
// Past the cap the key's hi is clamped, so a drag that grows a huge selection
// does not rescan on every frame: the answer then depends only on lo.
doc_sel_measure :: proc(doc: ^Document) -> (chars, lines: int, exact: bool) {
	lo, hi := doc_sel_range(doc)
	if hi <= lo {return 0, 0, true}
	exact = hi - lo <= SEL_LINE_CAP
	key_hi := hi if exact else lo + SEL_LINE_CAP + 1
	if !doc.sel_lines_valid || lo != doc.sel_lines_lo || key_hi != doc.sel_lines_hi || doc.sel_lines_len != doc.pt.length || doc.sel_lines_epoch != doc.offset_epoch {
		doc.sel_lines_valid = true
		doc.sel_lines_lo, doc.sel_lines_hi = lo, key_hi
		doc.sel_lines_len, doc.sel_lines_epoch = doc.pt.length, doc.offset_epoch
		c, n := count_sel_chars(doc, lo, min(hi - lo, SEL_LINE_CAP))
		doc.sel_chars = c
		doc.sel_lines = 0
		if exact {
			// A selection ending exactly on a newline spans the lines it covers, not
			// one more: `abc\n` selected whole is ONE line, and the trailing \n is
			// that line's terminator rather than evidence of a second.
			if byte_at(doc, hi - 1) == '\n' {n -= 1}
			doc.sel_lines = 1 + max(0, n)
		}
	}
	return doc.sel_chars, doc.sel_lines, exact
}

// 1-based cell column of the caret within its line, or 0 when the line start is
// further back than the cap -- same contract as doc_cursor_line above, and the
// status bar omits whichever it cannot state.
//
// This ran unconditionally every frame and pt_line_start is an uncapped
// backward scan, so on a single-line file with the caret near the end it walked
// the whole document per frame: measured at 27.9 ms on 100 MB, i.e. a core
// pinned at ~35 fps for as long as the file is open. Cached on the caret
// position and the buffer length, so a still caret costs nothing.
STATUS_COL_CAP :: 1 * 1024 * 1024

// The status bar's `Ln, Col` while the filter list owns the view: the FILTER
// caret's document line and cell column. The line is the row model's own number
// (the scan counted it -- exact, and the same number the gutter draws beside the
// row), not a newline count from byte 0; the column is measured from the row's
// line start, which the row model knows exactly. 0, 0 -- `Ln -, Col -` -- when the
// list has no caret yet: the hidden document caret's position is not an answer.
filter_status_pos :: proc(doc: ^Document, t: ^plat.Text) -> (ln, col: int) {
	at, ok := doc_view_point(doc)
	if !ok {return 0, 0}
	ri, rok := filter_row_of(doc, at)
	if !rok || !filter_row_holds(doc, ri, at) {return 0, 0}
	r, _ := filter_row_at(doc, ri)
	if at - r.line_start > STATUS_COL_CAP {return r.line_no, 0}
	return r.line_no, line_cell_col(doc, t, r.line_start, at) + 1
}

doc_cursor_col :: proc(doc: ^Document, t: ^plat.Text) -> int {
	// The valid flag matters: a fresh Document is all zeroes, and so is a caret at
	// offset 0 in an empty buffer, which would otherwise return a cached 0.
	if doc.status_col_valid && doc.cursor == doc.status_col_cursor && doc.pt.length == doc.status_col_len {
		return doc.status_col
	}
	doc.status_col_valid = true
	doc.status_col_cursor = doc.cursor
	doc.status_col_len = doc.pt.length
	ls, exact := base.pt_line_start_cap(&doc.pt, doc.cursor, STATUS_COL_CAP)
	doc.status_col = line_cell_col(doc, t, ls, doc.cursor) + 1 if exact else 0
	return doc.status_col
}

// Scroll so the top of the view is the line start at fraction `frac` of the
// SCROLLABLE RANGE (0 = doc.top's minimum, 1 = doc_max_top) -- used by the
// draggable scrollbar, whose thumb travels the same range (vscrollbar_geo).
//
// This used to be a fraction of the raw buffer length, which was the exact
// mirror of the bug vscrollbar_geo had: it made the two consistent with each
// other (so a press-and-hold round trip landed back where it started) but
// both wrong against the track, since the true 1.0 point -- doc_max_top -- is
// short of pt.length by one screenful. Fixing only one side would have kept
// the round trip passing while making the drag land somewhere other than
// where the thumb visibly was.
//
// `+ 0.5` before truncating, matching hscrollbar_pos_at's rounding: a floor
// here is not a harmless rounding choice, it is a coin flip on which LINE you
// land on. vscrollbar_geo's forward map and this inverse recover the same
// frac up to f32 noise, and when that noise lands target a fraction of a byte
// under the real row start, `eff_row_start` reads it as the trailing '\n' of
// the PREVIOUS row and snaps a whole line short -- caught by scrollgrabtest's
// existing mid-document hold case once max_top (a smaller, differently-valued
// denominator than the old pt.length) shifted which side of the byte the
// truncation fell on.
doc_scroll_to_fraction :: proc(doc: ^Document, t: ^plat.Text, frac: f32, rows: int) {
	// The third of the three, and the one where the difference is not just
	// correctness but meaning: under a permutation the bytes are in no order at
	// all, so "half way through the file's bytes" names nothing a reader could aim
	// at. The sorted bar is ROW-proportional, and table_sort_thumb is its exact
	// inverse -- see vscrollbar_geo for what a mismatched pair costs.
	if table_sort_scroll_frac(doc, clamp(frac, 0, 1), rows) {return}
	if filter_list_owns(doc) {
		filter_scroll_to(doc, t, frac, rows)
		return
	}
	max_top := doc_max_top(doc, t, rows)
	target := int(clamp(frac, 0, 1) * f32(max_top) + 0.5)
	doc.top = min(eff_row_start(doc, t, target, doc.view_cols), max_top)
}

// Move the caret to the start of 1-based line `n` (doc_line_offset). false, and
// the caret where it was, when the line could not be found (a refused read).
doc_goto_line :: proc(doc: ^Document, n: int) -> bool {
	p, ok := doc_line_offset(doc, n)
	if !ok {return false}
	doc.cursor = p
	doc.anchor = p
	return true
}

// Home and End do not move on a refused read: the line's start or end is not
// known, and the scan's floor is not a place the user asked for.
doc_cursor_home :: proc(doc: ^Document, select: bool) {
	ls, known := base.pt_line_start_ex(&doc.pt, doc.cursor)
	if !known {return}
	set_cursor(doc, ls, select)
}
// End lands on the row's content end, not on the CR of a CRLF break: the caret
// can never sit between CR and LF.
doc_cursor_end :: proc(doc: ^Document, select: bool) {
	e, known := base.pt_line_end_ex(&doc.pt, doc.cursor)
	if !known {return}
	// max(0, e - 1), not the line start: pt_row_vis_end only inspects the two bytes
	// around `e`, and pt_line_start is an UNCAPPED backward scan. Passing the real
	// line start walked the whole document on every End press on a single-line
	// multi-GB file — the pattern pt_line_start_cap exists to prevent.
	set_cursor(doc, base.pt_row_vis_end(&doc.pt, max(0, e - 1), e, true), select)
}
// Ctrl+Home / Ctrl+End. Without these there is no keyboard way to reach the end
// of a large file at all.
doc_start :: proc(doc: ^Document, select: bool) {set_cursor(doc, 0, select)}
doc_end :: proc(doc: ^Document, select: bool) {set_cursor(doc, doc.pt.length, select)}

// Up/down move by VISUAL rows through the mixed layout, so they step wrapped
// sub-rows of a long line and whole short lines alike, keeping the caret's cell
// column. Bounded via the eff_* steppers.
doc_cursor_up :: proc(doc: ^Document, t: ^plat.Text, select: bool) {
	vs := eff_row_start(doc, t, doc.cursor, doc.view_cols)
	if vs == 0 {
		set_cursor(doc, 0, select) // already the first row: clamp to the start
		return
	}
	col := goal_col(doc, t, &doc.goal, vs, doc.cursor)
	cursor_to_row(doc, t, eff_prev_row(doc, t, vs, doc.view_cols), col, select)
}

// The caret on the row that starts at `row`, in cell column `col` or at the row's end
// when it is shorter, with the column kept for the next vertical move.
@(private = "file")
cursor_to_row :: proc(doc: ^Document, t: ^plat.Text, row, col: int, select: bool) {
	off := line_offset_at_cell(doc, t, row, eff_row_end(doc, t, row, doc.view_cols), col)
	// The end of a softly wrapped row IS the start of the next one, so a column past a
	// short row stops one character before it. Otherwise Down skips a row, and Up lands
	// on the row it left and never gets away.
	if off > row && eff_row_start(doc, t, off, doc.view_cols) != row {off = row_last_place(doc, off, row, doc.cursor)}
	set_cursor(doc, off, select)
	goal_keep(doc, &doc.goal, col, off)
}

// The last place on the row at `row`, when the next row begins at `off` or inside the character
// before it. A character that is longer than a row has no place on it: Down goes on to its end.
@(private = "file")
row_last_place :: proc(doc: ^Document, off, row, caret: int) -> int {
	p := base.whole_prev(&doc.pt, off)
	return off if row > caret && p <= caret else p
}

// Page Up (`dir` -1) and Page Down (1): the caret moves by a page of rows, one less than
// the `rows` that fit, and the view with it, so the caret keeps its place on the screen.
// Where the view cannot go on, only the caret moves, to the first or last row; from
// there to the start or the end of the text, as Up and Down do. A caret that is off
// the screen moves from where it is, and the frame then shows it.
doc_cursor_page :: proc(doc: ^Document, t: ^plat.Text, dir, rows: int, select: bool) {
	n := max(rows - 1, 1)
	vs := eff_row_start(doc, t, doc.cursor, doc.view_cols)
	col := goal_col(doc, t, &doc.goal, vs, doc.cursor)
	row := vs
	for _ in 0 ..< n {
		to, more := row, row > 0
		if dir > 0 {to, more = eff_next_row(doc, t, row, doc.view_cols)} else if more {to = eff_prev_row(doc, t, row, doc.view_cols)}
		if !more || to == row {break}
		row = to
	}
	if row == vs {
		set_cursor(doc, 0 if dir < 0 else doc.pt.length, select)
		return
	}
	// On screen: its row is one of the `rows` from the top.
	p := doc.top
	for _ in 0 ..< rows {
		if p >= vs {break}
		np, more := eff_next_row(doc, t, p, doc.view_cols)
		if !more {break}
		p = np
	}
	if p == vs {doc_scroll(doc, t, dir * n, rows)}
	cursor_to_row(doc, t, row, col, select)
}

doc_cursor_down :: proc(doc: ^Document, t: ^plat.Text, select: bool) {
	vs := eff_row_start(doc, t, doc.cursor, doc.view_cols)
	e := eff_row_end(doc, t, vs, doc.view_cols)
	if e >= doc.pt.length { // already the last visual row
		set_cursor(doc, doc.pt.length, select) // clamp to the doc end, mirroring Up
		return
	}
	col := goal_col(doc, t, &doc.goal, vs, doc.cursor)
	nv, more := eff_next_row(doc, t, vs, doc.view_cols)
	if !more {
		set_cursor(doc, doc.pt.length, select)
		return
	}
	was := doc.cursor
	cursor_to_row(doc, t, nv, col, select)
	if doc.cursor != was {return}
	// It stood where a cut row of accents ends, and that is the start of the next row.
	if nv, more = eff_next_row(doc, t, nv, doc.view_cols); more {
		cursor_to_row(doc, t, nv, col, select)
	} else {
		set_cursor(doc, doc.pt.length, select)
	}
}

// --- word boundaries, word nav, click selection, hit-test ---

// Word boundaries live in base (three-class, direction-symmetric) so they are
// unit-testable; these are the document-level adapters.
@(private = "file")
word_left_of :: proc(doc: ^Document, pos: int) -> int {
	return base.pt_word_left(&doc.pt, pos)
}

@(private = "file")
word_right_of :: proc(doc: ^Document, pos: int) -> int {
	return base.pt_word_right(&doc.pt, pos)
}

doc_word_left :: proc(doc: ^Document, select: bool) {set_cursor(doc, word_left_of(doc, doc.cursor), select)}
doc_word_right :: proc(doc: ^Document, select: bool) {set_cursor(doc, word_right_of(doc, doc.cursor), select)}

// --- the filter caret's movement --------------------
//
// The editor's keys over the filter ROWS: the same steps as doc_cursor_*, written
// over the row model so that a step never lands on a hidden line. With every line
// listed (an identity filter) each one answers exactly what its editor twin does,
// which is what filterkeytest holds them to; with a sparse list, Up/Down step to
// the next LISTED line at the same cell column, Left/Right cross from one listed
// row's visible end to the next one's start, and End never lands on the CR.
// In this file for word_*_of, which are file-private here.
// Lines are capped rows (RENDER_LINE_CAP), as the filter draw caps them.

// [start, vis_end] of filter row `ri`: the bytes a caret may sit on.
@(private = "file")
filter_row_span :: proc(doc: ^Document, ri: int) -> (ls, ve: int) {
	r, _ := filter_row_at(doc, ri)
	le := base.pt_line_end_cap(&doc.pt, r.line_start, RENDER_LINE_CAP)
	return r.line_start, base.pt_row_vis_end(&doc.pt, r.line_start, le, true)
}

// cursor_to_row's place in the filter list: column `col` of the visual row at `vs`, and
// never past the end of a softly wrapped one.
@(private = "file")
filter_row_offset :: proc(doc: ^Document, t: ^plat.Text, vs, col, caret: int) -> int {
	off := line_offset_at_cell(doc, t, vs, filter_vrow_end(doc, t, vs), col)
	if off > vs && filter_vrow_start(doc, t, off) != vs {off = row_last_place(doc, off, vs, caret)}
	return off
}

filter_caret_move :: proc(doc: ^Document, t: ^plat.Text, cmd: Command_Id, select: bool) {
	n := filter_row_count(doc)
	if n == 0 {return}
	// The first and last rows a caret may sit on: Gap rows (reserved, spec) are
	// crossed, never landed on -- filter_caret_row is every step's row source.
	first, _ := filter_caret_row(doc, 0, 1)
	last, _ := filter_caret_row(doc, n - 1, -1)
	if !filter_sel_live(doc) {
		// No caret yet: the first key shows one at the top visible row.
		tr, _ := filter_caret_row(doc, clamp(doc.filter_top, 0, n - 1), 1)
		ls, _ := filter_row_span(doc, tr)
		filter_sel_set(doc, ls, false)
		return
	}
	if doc.fsel.all {
		// Materialize Ctrl+A before a key moves from it: first row start to the
		// last row's visible end, the caret at the end like doc_select_all's.
		f, _ := filter_row_span(doc, first)
		_, l := filter_row_span(doc, last)
		doc.fsel.anchor, doc.fsel.caret, doc.fsel.all = f, l, false
	}
	c := doc.fsel.caret
	ri, _ := filter_row_of(doc, c)
	ls, ve := filter_row_span(doc, ri)
	c = clamp(c, ls, ve)
	lo, hi := min(doc.fsel.anchor, doc.fsel.caret), max(doc.fsel.anchor, doc.fsel.caret)
	target := c
	keep := -1 // the column that a vertical step keeps
	#partial switch cmd {
	case .Cursor_Left:
		if !select && lo != hi {
			target = lo // collapse, as doc_cursor_left does
		} else if c > ls {
			target = max(ls, base.whole_prev(&doc.pt, c))
		} else if pr, pok := filter_caret_row(doc, ri - 1, -1); pok {
			_, target = filter_row_span(doc, pr)
		}
	case .Cursor_Right:
		if !select && lo != hi {
			target = hi
		} else if c < ve {
			target = base.whole_next(&doc.pt, c)
		} else if nr, nok := filter_caret_row(doc, ri + 1, 1); nok {
			target, _ = filter_row_span(doc, nr)
		}
	case .Cursor_Home:
		target = ls
	case .Cursor_End:
		target = ve
	case .Doc_Start:
		target, _ = filter_row_span(doc, first)
	case .Doc_End:
		_, target = filter_row_span(doc, last)
	case .Word_Left:
		w := word_left_of(doc, c)
		if w >= ls {
			target = w
		} else if pr, pok := filter_caret_row(doc, ri - 1, -1); pok {
			pls, pve := filter_row_span(doc, pr)
			// Onto the previous LISTED row only when the word step lands on it;
			// a step into a hidden line stops at that row's end instead.
			target = w if w >= pls && w <= pve else (ls if c > ls else pve)
		} else {
			target = ls
		}
	case .Word_Right:
		w := word_right_of(doc, c)
		if w <= ve {
			target = w
		} else if nr, nok := filter_caret_row(doc, ri + 1, 1); nok {
			nls, nve := filter_row_span(doc, nr)
			target = w if w >= nls && w <= nve else (ve if c < ve else nls)
		} else {
			target = ve
		}
	case .Cursor_Up, .Cursor_Down:
		up := cmd == .Cursor_Up
		if doc_wraps(doc) {
			// By VISUAL rows, keeping the cell column measured from the row start
			// -- doc_cursor_up/down's exact steps over the filter's rows (F7).
			vs := filter_vrow_start(doc, t, c)
			col := goal_col(doc, t, &doc.fsel.goal, vs, c)
			keep = col
			if up {
				pv := filter_prev_row(doc, t, vs)
				if pv == vs {
					target, keep = ls, -1 // the first row: clamp to its start
				} else {
					target = filter_row_offset(doc, t, pv, col, c)
				}
			} else {
				nv, more := filter_next_row(doc, t, vs)
				if !more {
					_, target = filter_row_span(doc, last) // the last row: its visible end
					keep = -1
				} else {
					target = filter_row_offset(doc, t, nv, col, c)
				}
			}
		} else if up && ri <= first {
			target = ls // already the first row: clamp to its start, mirroring the editor
		} else if !up && ri >= last {
			target = ve // already the last row: clamp to its visible end
		} else {
			col := goal_col(doc, t, &doc.fsel.goal, ls, c)
			keep = col
			step, _ := filter_caret_row(doc, ri - 1 if up else ri + 1, -1 if up else 1)
			nls, nve := filter_row_span(doc, step)
			target = line_offset_at_cell(doc, t, nls, nve, col)
		}
	case:
		return
	}
	filter_sel_set(doc, target, select)
	if keep >= 0 {goal_keep(doc, &doc.fsel.goal, keep, target)}
}

// Page Up and Page Down in the filter list: doc_cursor_page's rule over the listed
// rows, in single steps, because a step is what crosses a Gap and keeps the column.
filter_caret_page :: proc(doc: ^Document, t: ^plat.Text, dir, rows: int, select: bool) {
	n := max(rows - 1, 1)
	if !filter_sel_live(doc) {
		filter_scroll(doc, t, dir * n, rows)
		filter_caret_move(doc, t, .Cursor_Down, false) // the first key shows a caret
		return
	}
	on_screen := filter_screen_row_of(doc, t, doc.fsel.caret, rows) >= 0
	cmd := Command_Id.Cursor_Down if dir > 0 else .Cursor_Up
	for k in 0 ..< n {
		was := doc.fsel
		filter_caret_move(doc, t, cmd, select)
		if doc.fsel.goal.on {continue}
		// That step was the clamp on the last row. A page ends ON the row; only a page
		// that began there goes to its end.
		if k > 0 {doc.fsel = was}
		break
	}
	if on_screen {filter_scroll(doc, t, dir * n, rows)}
}

// --- copying the filter selection -------------------------------------

// Refuse, whole, a copy bigger than this: a partial clipboard reported as a
// copy is the dangerous case. Not yet measured against a 100k-line
// Ctrl+A -- owed.
FILTER_COPY_MAX :: 32 * 1024 * 1024

Filter_Copy :: enum u8 {
	Ok,
	Empty, // nothing selected: a silent no-op (the MD-03 precedent)
	Too_Large, // over `limit`: refused whole, nothing returned
	Unreadable, // a file source's read came back short
}

// The visible filtered lines in the selection, partial first and last, each
// pair joined by the FIRST line's own terminator bytes (\n or \r\n -- "the
// document's line ending" for LF and CRLF files, and the honest answer for a
// Mixed one), with no terminator after the last.
//
// Line ends are the REAL ones, scanned from the segment's start with the copy's
// remaining budget as the cap -- never the display row's RENDER_LINE_CAP, which
// would silently truncate a long line (Shape A). A line longer than the budget
// is over the limit by definition and refuses the copy.
//
// Across a Gap (context lines, the project notes) it emits `--` and the terminator,
// grep's separator, when the selection has bytes on both sides of it -- a
// silently joined excerpt reads as contiguous text. `unread`, when given, counts
// the .Unread gaps crossed: lines the copy could not include, which the notice
// names.
filter_sel_text :: proc(doc: ^Document, limit := FILTER_COPY_MAX, allocator := context.allocator, unread: ^int = nil) -> (s: string, res: Filter_Copy, lines: int) {
	lo, hi, ok := filter_sel_range(doc)
	if !ok || lo >= hi {return "", .Empty, 0}
	buf := make([dynamic]u8, 0, min(hi - lo, limit, 1 << 20), allocator)
	_, res, lines = filter_sel_walk(doc, lo, hi, limit, &buf, unread)
	if res != .Ok {
		delete(buf)
		return "", res, 0
	}
	return string(buf[:]), .Ok, lines
}

// The filter selection's size for the status bar's `42 selected, 3 lines`:
// the same rule as doc_sel_measure, CHARACTERS with line breaks counting none,
// over the listed rows only. The SAME walk as filter_sel_text, so the rows counted
// are the rows Ctrl+C copies; what the copy adds between them (each row's
// terminator, and the `--` line over a gap) is not text the user selected and
// counts none. `exact` is false past `limit` bytes of the copy -- the walk stops
// there rather than scan a Ctrl+A over a huge list every frame -- and the bar then
// says `N+`, N the characters seen so far. `listed` is false when no listed row
// is in the selection (the bar then shows no cell).
filter_sel_measure :: proc(doc: ^Document, limit := SEL_LINE_CAP) -> (chars, lines: int, exact, listed: bool) {
	lo, hi, ok := filter_sel_range(doc)
	if !ok || lo >= hi {return 0, 0, true, false}
	n, res, l := filter_sel_walk(doc, lo, hi, limit, nil, nil, &chars)
	if res == .Too_Large {return chars, 0, false, true}
	return chars, l, res == .Ok, n > 0 || l > 0
}

// The one walk behind the copy and the count. Appends to `out` when it is not
// nil; either way returns the bytes produced, so far as `limit` allows. `chars`,
// when not nil, receives the characters of the selected row segments (see
// filter_sel_measure), including the part of a row that crossed `limit`.
@(private = "file")
filter_sel_walk :: proc(doc: ^Document, lo, hi, limit: int, out: ^[dynamic]u8, unread: ^int = nil, chars: ^int = nil) -> (total: int, res: Filter_Copy, lines: int) {
	// ONLY LISTED ROWS are ever emitted. The walk starts at the row whose line
	// holds `lo` -- or, when `lo` is not on a listed line (a stale selection whose
	// line left the list: an append that grew it past the match, a re-run that
	// dropped it), at the NEXT listed row, from its start. filter_row_of alone is
	// the row at or BEFORE `lo`, and starting there at max(lo, line_start) copied
	// the unlisted line `lo` sat on (the 2026-12-09 review's repro: select the last
	// row, the log grows it into a non-match, Ctrl+C still wrote it). So a stale
	// selection can at worst copy less, never a line the view does not show.
	ri, rok := filter_row_of(doc, lo)
	if !rok {
		ri = 0
	} else if !filter_row_holds(doc, ri, lo) {
		ri += 1
	}
	term: [2]u8
	nterm := 0
	first := true
	gap_pending, unread_pending := false, 0
	if unread != nil {unread^ = 0}
	// A refused read shows as pt.fault, also inside the scans: zeros, or a row cut where the
	// refusal starts, are not the text. Set aside what an earlier read left (the frame needs it).
	had := doc.pt.fault
	doc.pt.fault = false
	defer doc.pt.fault |= had
	// Through the row that CONTAINS hi, inclusive (spec: "to filter_row_of(hi)").
	// A selection that ends at the start of a row -- Shift+Down from column 0 --
	// takes that row's empty segment, so the join before it is copied: three
	// whole lines come with their terminators, as they do in the editor. The
	// live walk-through caught an earlier `>= hi` that dropped it.
	for ; ri < filter_row_count(doc); ri += 1 {
		r, _ := filter_row_at(doc, ri)
		if r.line_start > hi {break}
		if r.kind == .Gap {
			// Owed to the next row: a separator if the selection carries bytes past it.
			if !first {
				gap_pending = true
				if r.gap == .Unread {unread_pending += 1}
			}
			continue
		}
		start := max(lo, r.line_start)
		budget := limit - total - nterm
		if budget < 0 {return total, .Too_Large, 0}
		le := base.pt_line_end_cap(&doc.pt, start, budget + 2)
		ve := base.pt_row_vis_end(&doc.pt, start, le, true)
		end := max(start, min(hi, ve))
		if doc.pt.fault {return total, .Unreadable, 0}
		if !first {
			if out != nil {append(out, ..term[:nterm])}
			total += nterm
			// Bytes on both sides: everything before (the walk has emitted a row)
			// and this row is inside the selection, not merely touched at its
			// start (a selection ending at column 0 after a gap copies no `--`).
			if gap_pending && r.line_start < hi {
				sep := "--\n" if nterm < 2 else "--\r\n"
				if total + len(sep) > limit {return total, .Too_Large, 0}
				if out != nil {append(out, sep)}
				total += len(sep)
				if unread != nil {unread^ += unread_pending}
			}
		}
		gap_pending, unread_pending = false, 0
		first = false
		if n := end - start; n > 0 {
			if total + n > limit {
				if chars != nil && limit > total {
					c, _ := count_sel_chars(doc, start, limit - total)
					chars^ += c
				}
				return total, .Too_Large, 0
			}
			if chars != nil {
				c, _ := count_sel_chars(doc, start, n)
				chars^ += c
			}
			if out != nil {
				at := len(out)
				resize(out, at + n)
				if base.pt_read(&doc.pt, start, out[at:]) != n || doc.pt.fault {return total, .Unreadable, 0}
			}
			total += n
		}
		// Lines counted for the notice: an empty final segment is a terminator,
		// not a line.
		if end > start || r.line_start < hi {lines += 1}
		// This line's own terminator, for the join before the NEXT row.
		nterm = 0
		if le < doc.pt.length && le > ve {
			term[0], term[1], nterm = '\r', '\n', 2
		} else if le < doc.pt.length {
			term[0], nterm = '\n', 1
		}
	}
	if total > limit {return total, .Too_Large, 0}
	return total, .Ok, lines
}

// Ctrl+A in the filter view: every listed row, resolved at use time so rows
// appended afterwards are in it.
filter_select_all :: proc(doc: ^Document) {
	if filter_row_count(doc) == 0 {return}
	r0, _ := filter_caret_row(doc, 0, 1)
	f, _ := filter_row_span(doc, r0)
	filter_sel_set(doc, f, false)
	doc.fsel.all, doc.fsel.moved = true, false
}

// Give the list the keyboard. With no live caret, one appears at the start of
// the top visible row, so the first arrow has somewhere to move from.
filter_focus_list :: proc(doc: ^Document) -> bool {
	if !filter_list_takes_keys(doc) {return false}
	if doc.find.all.on {
		doc.find.all.keys, doc.find.text_keys = true, false
		return true
	}
	if !filter_sel_live(doc) {
		tr, _ := filter_caret_row(doc, clamp(doc.filter_top, 0, filter_row_count(doc) - 1), 1)
		ls, _ := filter_row_span(doc, tr)
		filter_sel_set(doc, ls, false)
		doc.fsel.moved = false // the person did not go there
	}
	doc.fsel.focus = true
	doc.fsel.reveal = true
	return true
}

doc_delete_word_back :: proc(doc: ^Document) {
	if doc_has_sel(doc) {
		doc_backspace(doc)
		return
	}
	p := word_left_of(doc, doc.cursor)
	if p == doc.cursor {return}
	if _, ok := edit_begin(doc, .Delete, nil); !ok {return}
	doc.nl_delta -= count_newlines(doc, p, doc.cursor - p)
	pt_edit_delete(doc, p, doc.cursor - p)
	set_cursor(doc, base.whole_land(&doc.pt, p), false)
	doc.last_edit_at = doc.cursor
}

word_delete_end :: proc(doc: ^Document, at: int) -> int {
	p := word_right_of(doc, at)
	if p == at {return at}
	if e := base.pt_line_end_cap(&doc.pt, at, p - at); e < p {
		end := base.pt_row_vis_end(&doc.pt, at, e, true) // before the CR of a CRLF
		p = end if end > at else e + 1
	}
	return p
}

// Ctrl+Delete: to where Ctrl+Right goes, so a word and the space after it -- but not
// over a line break, which is a delete of its own. Otherwise deleting the last word of
// a line would join the next line to it.
doc_delete_word_fwd :: proc(doc: ^Document) {
	if doc_has_sel(doc) {
		doc_backspace(doc)
		return
	}
	p := word_delete_end(doc, doc.cursor)
	if p == doc.cursor {return}
	if _, ok := edit_begin(doc, .Delete, nil); !ok {return}
	doc.nl_delta -= count_newlines(doc, doc.cursor, p - doc.cursor)
	pt_edit_delete(doc, doc.cursor, p - doc.cursor)
	doc.cursor = base.whole_land(&doc.pt, doc.cursor) // as in doc_backspace
	doc.anchor = doc.cursor
	doc.last_edit_at = doc.cursor
}

// How far back Ctrl+A will look for the last content row before giving up and
// selecting the whole buffer. 1 MiB, matching STATUS_COL_CAP: the same order as
// the other per-keystroke backward scans in this file, and four hundred times
// the largest trailing blank run anyone has ever reported. Past it the scan
// reports exact=false and doc_select_all falls back to pt.length -- so the
// failure mode of a pathological file is "Ctrl+A does what it always did", not
// "Ctrl+A stalls the input thread" and not "Ctrl+A stops somewhere arbitrary in
// the blank tail".
SELECT_ALL_TRIM_CAP :: 1 * 1024 * 1024

// Ctrl+A. Selects to the end of the last row that holds content, leaving a run
// of trailing blank rows out (the owner, 2026-07-29: *"if you ctrl+A on a document
// with a lot of blank rows at the end, it captures those rows... one failure
// spot for this though is spaces between paragraphs, those should be
// captured"*). A blank line BETWEEN paragraphs is content and stays selected;
// pt_content_end_cap owns that distinction and its comment owns the reasoning.
//
// This is a deliberate divergence from VS Code, Notepad and Sublime, which all
// select the entire buffer. Recorded as a decision rather than left to be
// rediscovered: the annoyance is real and daily, and the second press below is
// what keeps the whole buffer one keystroke away.
//
// THE SECOND PRESS IS DERIVED, NOT LATCHED. Pressing Ctrl+A again selects
// everything including the trailing blanks -- which is how "select all, delete"
// stays reachable -- and the obvious way to build that is a doc.select_all_trimmed
// flag. It is not built that way on purpose. doc_select_all bypasses set_cursor
// (see below), so a stored flag would have to be cleared by hand from every
// path that moves the caret, edits, replaces the buffer, undoes, reloads, or
// switches tabs; miss one and Ctrl+A extends on a press where the user expected
// a trim, which is silent and only reproducible after some unrelated action.
// So the state is READ OFF THE SELECTION ITSELF: if the selection is already
// exactly what a trimming select-all leaves -- anchor at 0, cursor at the
// trimmed end, in that orientation -- then this press is the second one.
//
// What that buys is that the reset rule is simply "anything that changes the
// selection", with no list to keep in sync. A caret move, a click, a typed
// character, an edit, an undo, a reload, a Find hit, a switch to another
// document (which has its own anchor/cursor and its own trimmed end) all break
// the equality on their own. Two consequences worth stating out loud:
//
//   - Switching tabs away and back does NOT reset it. The trimmed selection is
//     still on screen, so extending is what the user is looking at; a flag would
//     have had to pick an answer here and either one would surprise someone.
//   - A third press trims again, so Ctrl+A toggles rather than latching on the
//     whole buffer. Also what the screen says: after the second press the
//     selection is the whole buffer, which is not the trim, so the next press
//     trims.
//
// The one case this is wrong about is a user who hand-selects from offset 0 to
// exactly the trimmed end and then presses Ctrl+A: they get the whole buffer
// instead of a no-op. Selecting to that precise byte by hand and then asking for
// select-all is not a gesture with a right answer to lose.
doc_select_all :: proc(doc: ^Document) {
	end, exact := base.pt_content_end_cap(&doc.pt, SELECT_ALL_TRIM_CAP)
	// Not exact means the cap ran out before any content byte -- a blank tail
	// bigger than 1 MiB. pt_content_end_cap already hands back pt.length in that
	// case; this is the explicit statement that the fallback is deliberate and
	// not an accident of the return value.
	if !exact {end = doc.pt.length}
	if doc.anchor == 0 && doc.cursor == end {end = doc.pt.length} // the second press
	doc.anchor = 0
	doc.cursor = end
	// Bypasses set_cursor, so a live rectangle must be dropped explicitly --
	// otherwise Ctrl+A leaves a stale block describing a rectangle that no
	// longer relates to the (now linear) selection.
	if block_active(doc) {block_clear(doc)}
}

doc_select_word_at :: proc(doc: ^Document, pos: int) {
	pos := base.whole_floor(&doc.pt, pos)
	if pos < doc.pt.length && base.char_class(byte_at(doc, pos)) == .Word {
		doc.anchor, doc.cursor = base.pt_run_start(&doc.pt, pos, .Word), base.pt_run_end(&doc.pt, pos, .Word)
	} else if base.pt_crlf_at(&doc.pt, pos) {
		// pos is the CR that begins a CRLF break -- doc_pos_at clamps a click past
		// EOL here, so this is the ordinary "double-click past end of line" case,
		// not a deliberate click on the break. The pair isn't selectable content:
		// selecting the CR (the else branch below) leaves cursor == vis_end + 1,
		// which no row's [start, vis_end] claims, so the caret vanishes until the
		// next keypress and typing then replaces the CR, corrupting the line
		// ending. Land the caret at the content end instead, with no selection.
		doc.anchor = pos
		doc.cursor = pos
	} else {
		doc.anchor = pos
		doc.cursor = base.whole_next(&doc.pt, pos)
	}
	// Bypasses set_cursor -- a double-click word-select must drop a stale
	// rectangle the same way a plain caret move does.
	if block_active(doc) {block_clear(doc)}
}

doc_select_line_at :: proc(doc: ^Document, pos: int) {
	// A refused read: the line's span is not known, so the selection stays.
	ls, lk := base.pt_line_start_ex(&doc.pt, pos)
	ns, nk := base.pt_next_line_start_ex(&doc.pt, pos) // include the newline
	if !lk || !nk {return}
	doc.anchor = ls
	doc.cursor = ns
	// Bypasses set_cursor -- a triple-click line-select must drop a stale
	// rectangle the same way a plain caret move does.
	if block_active(doc) {block_clear(doc)}
}

// Cell column of byte offset `off` measured from line start `ls` (off >= ls),
// via the text layer's per-codepoint cell widths. Bounded to the drawn extent.
line_cell_col :: proc(doc: ^Document, t: ^plat.Text, ls, off: int) -> int {
	if off <= ls {return 0}
	buf: [VISIBLE_COLS * 4]u8 // <=4 bytes per cell, <=VISIBLE_COLS cells
	n := min(off - ls, len(buf))
	got := base.pt_read(&doc.pt, ls, buf[:n])
	// col0 = 0 by this proc's own contract: the answer is defined as the column
	// measured FROM `ls`, so `ls` is the origin. Choosing what `ls` means -- a
	// logical line start or a visual row start -- is the caller's job, and the
	// callers inside the draw loop pass the visual row start so that this and
	// wrap_row_end agree.
	return plat.text_cells(t, buf[:got], 0, .Doc)
}

// Inverse: byte offset within line [ls, le] at cell column `col`, before the whole character
// that covers it. Past `le` only when a character goes on over the end of a cut row.
// Not file-private: this and line_cell_col are a seam — the drawn column and the
// hit-tested column — and the project rules rule is to test the seam, not the unit, so
// hscrolltest round-trips the pair on a tabbed line. With tabs the two are no
// longer inverses by construction the way they were when a cell was a byte.
line_offset_at_cell :: proc(doc: ^Document, t: ^plat.Text, ls, le, col: int) -> int {
	buf: [VISIBLE_COLS * 4]u8
	n := min(le - ls, len(buf))
	got := base.pt_read(&doc.pt, ls, buf[:n])
	// col0 = 0, matching line_cell_col above exactly -- these two are inverses
	// and a different origin in either would break the round-trip on any line
	// containing a tab.
	return base.whole_land(&doc.pt, min(ls + plat.text_bytes_for_cells(t, buf[:got], col, 0, .Doc), le))
}

// Byte offset under a client-space pixel (cell-grid column mapping). The column
// is resolved with the target row's own offset — a wrapped row ignores the pan,
// so a click on it maps by its own cells, not the panned ones.
doc_pos_at :: proc(doc: ^Document, t: ^plat.Text, mx, my: i32, px, char_w: f32, rows: int) -> int {
	target := clamp(row_at_y(px, f32(my)), 0, rows - 1)
	it := visible_begin(doc, t, rows)
	last_start, last_vis_end, last_wrap := doc.top, doc.top, false
	for {
		row, start, _, vis_end, _, wrapped, ok := visible_next(&it)
		if !ok {break}
		last_start, last_vis_end, last_wrap = start, vis_end, wrapped
		if row == target {
			// The hanging indent shifts a continuation row's glyphs right, so the
			// click has to be shifted LEFT by the same number of cells before it is
			// read as a column -- row_indent_cells is the one producer both this
			// and the draw ask.
			ind := f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
			col := col_at_x(char_w, f32(mx) - ind, 0 if wrapped else H_SCROLL)
			return line_offset_at_cell(doc, t, start, vis_end, col)
		}
	}
	ind := f32(row_indent_cells(doc, t, last_start, doc.view_cols)) * char_w
	col := col_at_x(char_w, f32(mx) - ind, 0 if last_wrap else H_SCROLL)
	return line_offset_at_cell(doc, t, last_start, last_vis_end, col) // click below last row
}

// Selection highlight rectangles for the visible lines (opaque; drawn behind
// text). Fills `out`, returns the count.
// Does a row whose visible text ends at `vis_end` end at a line break (the byte
// there is `\n`, or the `\r` of a CRLF)? False at the end of the file and at a
// soft wrap, where the next row continues the same line.
doc_row_ends_at_break :: proc(doc: ^Document, vis_end: int) -> bool {
	if vis_end < 0 || vis_end >= doc.pt.length {return false}
	b := doc_byte(doc, vis_end)
	return b == '\n' || b == '\r'
}

// Is a range that starts at `at` on the row that ends at `end`, or below it? At a soft wrap
// `end` is the next row's first byte: marked on both rows, it left a sliver at the right end
// of this one. At a line break or the end of the text it is this row's.
row_has_start :: proc(doc: ^Document, at, end, vis_end: int) -> bool {
	return at < end || at == end && (end >= doc.pt.length || doc_row_ends_at_break(doc, vis_end))
}

// The part of a cell by which a selection goes past a row whose line break is in it.
SEL_BREAK_HINT :: f32(0.4)

doc_selection_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, out: []plat.Quad) -> int {
	lo, hi := doc_view_sel_range(doc) // the filter's selection over filter rows, never the hidden one
	return doc_range_rects(doc, t, px, char_w, rows, lo, hi, out)
}

// The same for any part of the text: a screen reader asks where it is (a11y.odin).
doc_range_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows, lo, hi: int, out: []plat.Quad) -> int {
	if lo == hi {return 0}
	col := g_theme[.Selection_Doc]
	lh := line_height(px)
	it := visible_begin(doc, t, rows)
	n := 0
	for n < len(out) {
		row, start, end, vis_end, _, wrapped, ok := visible_next(&it)
		if !ok {break}
		// A Gap is never selectable: it shares its offset with the next row, so the
		// overlap test alone would paint it.
		if it.kind == .Gap {continue}
		if row_has_start(doc, lo, end, vis_end) && hi > start { // selection overlaps [start, end]
			rhs := 0 if wrapped else H_SCROLL
			startcol := min(line_cell_col(doc, t, start, max(start, lo)), VISIBLE_COLS)
			endcol := min(line_cell_col(doc, t, start, min(vis_end, hi)), VISIBLE_COLS)
			// The hanging indent shifts a continuation row's glyphs right, so
			// its highlight has to move with them -- row_indent_cells is the same
			// producer the draw and the click hit-test read.
			ind := f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
			sx := col_x(char_w, startcol, rhs) + ind
			ex := col_x(char_w, endcol, rhs) + ind
			// Continues past a LINE BREAK: hint the newline. Only where the row ends
			// at one -- a soft-wrapped row (word or field wrap) ends mid-line, and the
			// hint there drew a newline that is not in the text.
			if hi > vis_end && doc_row_ends_at_break(doc, vis_end) {ex += char_w * SEL_BREAK_HINT}
			out[n] = {pos = {sx, row_rect_y(px, row)}, size = {max(ex - sx, 2), lh}, color = col}
			n += 1
		}
	}
	return n
}

// The current line's tint (the UI design: *"Current-line tint off by default; 3% when
// on"*), or ok=false when there is nothing to tint.
//
// THE CARET'S VISUAL ROW, not its logical line. The design's own warning -- *"more turns a
// wrapped paragraph into a stripe"* -- is about the opacity, but the same argument
// settles the extent: tinting every row of a wrapped paragraph paints a block
// wherever the caret happens to be inside a long line, which is the stripe it
// warns about arriving by a different route. One row is also what the caret itself
// occupies, so the two marks agree about where "here" is.
//
// Walked with visible_begin/visible_next -- the same iterator the draw, the
// selection and the bookmark marks use -- so a tint can only land on a row the
// document actually drew.
//
// Text_Primary at 3% rather than a theme role of its own. A role would have to be
// authored in every theme file that exists, for a surface whose whole definition
// is "the text color, nearly invisible"; deriving it means it follows the theme's
// own foreground into Light, where a white-ish tint would be invisible and a
// dark one is correct.
CURRENT_LINE_ALPHA :: f32(0.03)

doc_current_line_rect :: proc(doc: ^Document, t: ^plat.Text, px, width: f32, rows: int) -> (q: plat.Quad, ok: bool) {
	if doc == nil {return {}, false}
	col := g_theme[.Text_Primary]
	col.a = CURRENT_LINE_ALPHA
	lh := line_height(px)
	it := visible_begin(doc, t, rows)
	for {
		row, start, end, _, _, _, more := visible_next(&it)
		if !more {break}
		// `end` is inclusive of the row's last byte, so a caret sitting exactly at
		// a row end belongs to that row -- which is what puts the tint on the row
		// the caret is drawn on rather than the one after it.
		if doc.cursor >= start && doc.cursor <= end {
			return plat.Quad{pos = {0, row_rect_y(px, row)}, size = {max(0, width), lh}, color = col}, true
		}
	}
	return {}, false
}

// Bookmark mark geometry, in the LEFT MARGIN. Two numbers, used only here.
//
// The margin and not the gutter, deliberately: GUTTER.w was nonzero only in the
// filter view (doc_update_gutter), so there is no gutter to draw in while
// editing, and turning one on for every document is the owner's toggle and belongs
// to the batching work -- not a side effect of adding bookmarks. Nothing here
// adds a second width: TEXT_MARGIN_X and GUTTER.w both keep their single
// definitions, and the mark sits entirely to the LEFT of col_x(char_w, 0), so
// it cannot overlap the filter view's line numbers when a gutter IS present.
BOOKMARK_MARK_X_96 :: f32(3)
BOOKMARK_MARK_W_96 :: f32(4)

// One quad per visible row whose LINE START is bookmarked, produced from the
// same visible_begin/visible_next walk the draw and the selection use -- so a
// mark can only appear on a row the document actually drew, and a wrapped
// line's continuation rows (whose `start` is not the logical line start) are
// excluded by construction rather than by a second rule.
//
// Works in the filter view too: there `start` comes from the search's lines, which is
// already a line start, so a bookmarked line that survives the filter is marked
// with no extra case.
doc_bookmark_rects :: proc(doc: ^Document, t: ^plat.Text, px: f32, rows: int, out: []plat.Quad) -> int {
	if doc == nil || len(doc.bookmarks) == 0 {return 0}
	col := g_theme[.Bookmark]
	lh := line_height(px)
	x, w := sx(BOOKMARK_MARK_X_96), sx(BOOKMARK_MARK_W_96)
	it := visible_begin(doc, t, rows)
	n := 0
	for n < len(out) {
		row, start, _, _, _, _, ok := visible_next(&it)
		if !ok {break}
		if it.kind == .Gap {continue} // shares the next row's start, not its mark
		if _, found := bookmark_find(doc, start); !found {continue}
		out[n] = {pos = {x, row_rect_y(px, row)}, size = {w, lh}, color = col}
		n += 1
	}
	return n
}

// --- viewport ---

// Non-wrap row stepping, capped to RENDER_LINE_CAP exactly like the renderer
// (visible_next / doc_draw). A line longer than the cap is treated as successive
// capped rows — which is already how doc_draw shows it — so scrolling and drawing
// agree on where the rows fall. For any normal line (< cap) these are identical
// to base.pt_line_start / pt_next_line_start / pt_prev_line_start.
//
// This is the fix for the multi-GB single-line freeze: doc_scroll, doc_max_top,
// doc_ensure_cursor_visible and doc_scroll_to_fraction called the UNCAPPED
// base.pt_* scans (O(line length), ~350 ms/GB) on the UI thread on every wheel
// tick / page / scrollbar drag, so a long-line file locked the whole app on any
// interaction. These bound each step to one cap's worth of bytes.
@(private = "file")
row_start_capped :: proc(doc: ^Document, pos: int) -> int {
	s, _ := base.pt_line_start_cap(&doc.pt, pos, RENDER_LINE_CAP)
	return s
}

// Start of the row after the one beginning at `pos`. `ok` is false when that row
// was the last one.
//
// The two facts this used to conflate: "the next row starts at length" is true
// when the buffer ends with a newline, where that final empty row exists and
// must render; "there is no next row" is true when the last line runs to EOF
// with no newline to step past. Returning length for both emitted a phantom row
// at [length, length] on every buffer without a trailing newline — which is
// every scratch buffer — and the caret, matching it, was drawn on it.
@(private = "file")
next_row_start_capped :: proc(doc: ^Document, pos: int) -> (start: int, ok: bool) {
	e := base.pt_line_end_cap(&doc.pt, pos, RENDER_LINE_CAP)
	if e >= doc.pt.length {return doc.pt.length, false}
	// A real newline is stepped past; a synthetic cap boundary starts at e.
	if byte_at(doc, e) == '\n' {return e + 1, true}
	return e, true
}

@(private = "file")
prev_row_start_capped :: proc(doc: ^Document, pos: int) -> int {
	if pos <= 0 {return 0}
	s, _ := base.pt_line_start_cap(&doc.pt, pos - 1, RENDER_LINE_CAP)
	return s
}

// The largest doc.top that still fills the viewport (keeps the last line at the
// bottom row); 0 if the whole document fits. Bounds scrolling to real content.
doc_max_top :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> int {
	// A sorted grid's last screenful is the last `rows` SORTED positions, which are
	// not the last `rows` lines of the file. Delegated rather than branched on here,
	// so the permutation stays entirely inside table.odin; see that file's
	// Table_Sort block for why doc.top is still a real byte offset on the way out.
	if off, ok := table_sort_max_top(doc, rows); ok {return off}
	p := eff_row_start(doc, t, doc.pt.length, doc.view_cols)
	for _ in 0 ..< max(rows - 1, 0) {
		if p == 0 {break}
		p = eff_prev_row(doc, t, p, doc.view_cols)
	}
	return p
}

// A few cells of slack past the longest line's end, so the last character isn't
// jammed against the right edge — but only a few, not a screen of blank.
HSCROLL_PAD :: 3

// Largest horizontal scroll (cells) that still shows content: the widest
// currently-visible line, plus a little slack, minus the viewport width. Scoped
// to the visible rows, never the whole file, so it costs about what a frame's
// draw does. 0 while wrapping/filtering (no horizontal scroll there).
//
// Takes `rows` (doc_visible_rows), not the partial-row-inclusive `drawn`
// (doc_drawn_rows): if the partial last row happens to hold the widest line
// on screen, its tail is one h-scroll step out of reach. That is a real, small
// inconsistency, not a hazard, and it is not needed for agreement with the
// bar's other two readers (hscroll_model at main.odin:561 and :1446) -- both
// just read whatever this returns, so they would still agree with each other
// if this scanned `drawn` instead. The reason to leave it on `rows` is only
// that the sliver is not worth the extra row's scan.
//
// Capped at VISIBLE_COLS because that is all doc_draw renders of a line — without
// the cap the bar ran far past the drawn text into blank space on a long line
// (a minified JSON, a long log/CSV row), since the width was measured up to the
// scan cap while only VISIBLE_COLS cells are ever drawn. (Panning the tail of a
// line longer than VISIBLE_COLS needs the draw to window on h_scroll — a separate
// follow-up; this just makes the bar stop where the text does.)
//
// The widest line SEEN SO FAR since the mark was last dropped (see
// max_cells_rev), not the widest currently on screen. This used to walk only
// the visible rows and derive `reach` from that scan alone, so scrolling the
// wide line off the top collapsed the range and the bar vanished -- the owner,
// live use: the horizontal scrollbar only allows expanding if the large row
// is on screen. Viewport-first still holds: nothing here scans off-screen
// content, the measurement just stops throwing itself away once something
// wider has actually been looked at.
//
// Chosen over a background full-document scan because it
// needs no job, no invalidation and no rule bent. The accepted cost: on first
// open the range is only as wide as what has been looked at, so it grows as the
// user scrolls rather than being right from frame one.
//
// MUTATING: raises max_cells_seen, and first drops it if an edit has moved
// doc.revision since it was last measured (2026-07-29 fix -- see the field
// comment). Call exactly once per frame, from the frame's UPDATE phase in
// main.odin -- never from render_frame. Not safe to call from a job, and not
// idempotent with respect to the struct. doc_max_hscroll (below) is the pure
// read that render_frame and everything else should use instead; splitting
// the two is what makes the draw idempotent again.
doc_update_max_hscroll :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> int {
	if doc == nil || doc_wraps(doc) {return 0} // the filter view measures its own rows by the same walk
	if doc.max_cells_rev != doc.revision {
		// An edit happened since this was last measured. It may have SHRUNK
		// the content (deleted the line that set the mark), so the mark
		// cannot simply be trusted forward -- drop it and let the scan below
		// re-grow it from whatever is on screen right now. A mere scroll
		// never reaches this branch, because a scroll never bumps revision.
		doc.max_cells_seen = 0
		doc.max_cells_rev = doc.revision
	}
	widest := 0
	it := visible_begin(doc, t, rows)
	for {
		_, start, _, vis_end, _, wrapped, ok := visible_next(&it)
		if !ok {break}
		if wrapped {continue} // wrapped rows fit the window; they don't pan
		if w := line_cell_col(doc, t, start, vis_end); w > widest {widest = w}
	}
	if widest > doc.max_cells_seen {doc.max_cells_seen = widest}
	return doc_max_hscroll(doc)
}

// Pure read of the range doc_update_max_hscroll last computed: no scan, no
// mutation. Safe to call from render_frame (hscroll_model) or anywhere else
// that only wants the number for this frame, since the update above already
// ran once before the draw.
doc_max_hscroll :: proc(doc: ^Document) -> int {
	if doc == nil || doc_wraps(doc) {return 0}
	reach := min(doc.max_cells_seen + HSCROLL_PAD, VISIBLE_COLS)
	return max(0, reach - max(1, doc.view_cols))
}

// Scroll the viewport by `delta` visual rows (up when negative), clamped so the
// last line can't scroll above the bottom row.
doc_scroll :: proc(doc: ^Document, t: ^plat.Text, delta, rows: int) {
	// A sorted grid steps by SORTED position: the next row down is not the next
	// line in the file, so eff_next_row's walk would land the view somewhere
	// arbitrary on every notch of the wheel. One of the three procedures
	// doc_scroll_rows' comment names as having to hold the same number, and all
	// three delegate to the same producer in table.odin.
	if table_sort_scroll(doc, delta, rows) {return}
	if delta > 0 {
		for _ in 0 ..< delta {
			nt, more := eff_next_row(doc, t, doc.top, doc.view_cols)
			if !more || nt == doc.top {break}
			doc.top = nt
		}
	} else if delta < 0 {
		for _ in 0 ..< -delta {
			if doc.top == 0 {break}
			doc.top = eff_prev_row(doc, t, doc.top, doc.view_cols)
		}
	}
	doc.top = min(doc.top, doc_max_top(doc, t, rows))
}

// --- the caret blink -------------------------------------------------------
//
// the UI design: *"Caret 2px, `caret` role, 500ms blink. Stop blinking while typing
// and for 500ms after."* There was no blink of any kind before 2026-08-01 -- the
// caret was simply always drawn.
//
// TWO PURE PROCEDURES, and the second is what makes the first affordable. The
// frame loop does not spin: it blocks on the message queue (main.odin) and wakes
// on input, so a blinking caret is the one thing in the app that needs a frame
// with no message behind it. The design of the spec names that exact cost -- *"the caret
// blink is the one timer -- its own 500ms tick, redraw only on phase change"* --
// so the loop asks caret_blink_wait_ms how long it may sleep and wakes for the
// phase change and nothing else. A fixed 500ms poll would wake twice per phase and
// a naive redraw-every-frame would undo "idle cost zero" entirely.
//
// `elapsed` is milliseconds since the last input, which is where "stop while
// typing" comes from for free: every keystroke resets it, so the caret is solid
// through a burst of typing and for CARET_BLINK_MS after the last one.
CARET_BLINK_MS :: 500.0

// Is the caret drawn this frame?
//
// `blink` false -- the setting off, or an inactive window -- means SOLID, never
// hidden. A caret that is invisible at the moment someone turns blinking off would
// be the setting appearing to break the caret.
caret_blink_visible :: proc(elapsed_ms: f64, blink: bool) -> bool {
	if !blink || elapsed_ms < CARET_BLINK_MS {return true}
	// Phase 0 is the first OFF: the solid stretch above already covered the first
	// ON, so the cycle after it starts hidden.
	n := int((elapsed_ms - CARET_BLINK_MS) / CARET_BLINK_MS)
	return n % 2 == 1
}

// Milliseconds until caret_blink_visible would answer differently, for the frame
// loop's sleep. Returns `idle` -- the caller's own no-caret timeout -- when
// nothing is blinking, so a document with no caret, an inactive window or the
// setting turned off all cost exactly what they did before this existed.
caret_blink_wait_ms :: proc(elapsed_ms: f64, blink: bool, idle: int) -> int {
	if !blink {return idle}
	remain := CARET_BLINK_MS - elapsed_ms if elapsed_ms < CARET_BLINK_MS else CARET_BLINK_MS - math.mod(elapsed_ms - CARET_BLINK_MS, CARET_BLINK_MS)
	// At least 1: a 0 timeout is a spin, and the caller passes this straight to a
	// wait that treats 0 as "do not block".
	return clamp(int(remain + 0.5), 1, idle)
}

// Keep the caret on screen: scroll so its visual row is within [top, top+drawn).
//
// `drawn` (doc_drawn_rows), not `rows` (doc_visible_rows), decides whether the
// caret already counts as on screen: doc_pos_at hit-tests against `drawn`
// too, since a half-visible last row is clickable. Judging the same row
// "below the viewport" here scrolled the file out from under a click or drag
// landing on that row -- one line per click, one line per drag frame. `rows`
// still decides WHERE to land after an actual scroll (below): the caret is
// parked on the last WHOLLY visible row, not the partial one, so the very
// next move down doesn't have to scroll again immediately.
// Re-anchor the view after the wrap width changed under it: the line-number
// gutter toggled (it narrows the text by 56px at 96 DPI), the window or the
// split resized, the zoom moved. Call once per frame from the update phase, after
// view_cols is current.
//
// doc.top is a byte offset that was a ROW START on the old grid; on the new one it
// is usually mid-row, and the screen is then laid out from a byte no row begins
// at, so scrolling up and back down lands on different breaks. Snapping it to the row that contains it on the new grid keeps the same
// text at the top -- the scroll anchor -- and nothing else moves. If the caret was
// on screen before, it is kept on screen: a rewrap can push it below the last row,
// and with wrap off a narrower column can push it past the right edge.
//
// `snap_cols` remembers the width the anchor was last laid out on. render_frame
// writes view_cols too (a live resize repaints through it) but deliberately not
// this, so the re-anchor -- which is scroll resolution -- happens here in the
// update phase and never inside the draw.
doc_reanchor_view :: proc(doc: ^Document, t: ^plat.Text, rows, drawn: int) {
	if doc == nil {return}
	defer doc.snap_cols = doc.view_cols
	old := doc.snap_cols
	if old == 0 || old == doc.view_cols || doc.kind != .Text || doc.filter || doc_read_only_view(doc) {return}
	// Was the caret on screen, on the grid the user was looking at?
	caret_on := false
	if cls := eff_row_start(doc, t, doc.cursor, old); cls >= doc.top {
		p := doc.top
		for _ in 0 ..< drawn {
			if p >= cls {
				caret_on = p == cls
				break
			}
			np, more := eff_next_row(doc, t, p, old)
			if !more {break}
			p = np
		}
	}
	doc.top = eff_row_start(doc, t, doc.top, doc.view_cols)
	doc.top = min(doc.top, doc_max_top(doc, t, rows))
	if caret_on {doc_ensure_cursor_visible(doc, t, rows, drawn)}
}

doc_ensure_cursor_visible :: proc(doc: ^Document, t: ^plat.Text, rows, drawn: int) {
	// The table has rows and columns of its own: table_frame brings its cell on screen.
	if doc.table && doc.kind == .Text {doc.table_cur.reveal = true;return}
	// Horizontal follow first (plain view only; wrap/filter have no h-scroll):
	// keep the caret's column inside [h_scroll, h_scroll+view_cols) so typing or
	// arrowing off the right edge pans instead of hiding the caret.
	//
	// Only when the caret's real line start is found within the cap. On a line
	// longer than RENDER_LINE_CAP the capped scan stops at a synthetic offset one
	// cap back, so the column measured from it was ~8000 -- and a mere click flung
	// h_scroll to the far right. A line that long is rendered as capped segments
	// anyway (its column relative to the logical start is not what the draw uses),
	// so leaving h_scroll put is the right behavior, not a compromise.
	// Skip it when the caret sits on a wrapped line (its rows fit the window, so
	// h_scroll never hides it) or a too-long line (start past the cap) — leaving
	// h_scroll put for whatever non-wrapped lines are being panned.
	if !doc_wraps(doc) && !doc.filter {
		if lstart, exact := base.pt_line_start_cap(&doc.pt, doc.cursor, RENDER_LINE_CAP); exact && !line_wrap_decision(doc, t, lstart) {
			ccol := line_cell_col(doc, t, lstart, doc.cursor)
			// A column rectangle's moving corner can lie past the end of its row.
			if block_active(doc) {ccol = doc.block_cursor_cell}
			vc := max(1, doc.view_cols)
			if ccol < doc.h_scroll {
				doc.h_scroll = ccol
			} else if ccol >= doc.h_scroll + vc {
				doc.h_scroll = ccol - vc + 1
			}
		}
	}
	cls := eff_row_start(doc, t, doc.cursor, doc.view_cols)
	if cls < doc.top {
		doc.top = cls
		return
	}
	// walk `drawn` visual rows from top; if we pass the caret's row, it's on
	// screen (see doc_pos_at, which hit-tests the same budget)
	p := doc.top
	for _ in 0 ..< drawn {
		if p >= cls {return}
		np, more := eff_next_row(doc, t, p, doc.view_cols)
		if !more {break}
		p = np
	}
	// caret is below the viewport: put its row at the bottom of the WHOLLY
	// visible rows (rows, not drawn) -- landing it on the partial row would
	// leave the very next down-move needing to scroll again right away
	doc.top = cls
	doc_scroll(doc, t, -(rows - 1), rows)
}

// Per-viewport-pass state for the wrapped side of syntax highlighting.
// Mirrors links_layout's cur_lls/cur_line/cur_links cache exactly — a wrapped
// row is only a segment of its logical line, but the log lexer's line-start
// timestamp pattern is anchored to the true line start, and any token can
// straddle the wrap point, so the whole (capped) logical line is lexed once
// and its spans rebased onto each visual row in turn, rather than re-lexing
// a partial, possibly-truncated segment per row. The zero value IS a usable
// empty cache — cur_whole false means "holds nothing," so the first row of a
// pass always misses. (It used to need cur_lls seeded to -1, a value no real
// line start can equal; cur_whole subsumes that sentinel.)
//
// cur_state_out is the Lex_State the WHOLE cached logical line ends in —
// computed once, the same call that fills cur_buf — and handed back
// unchanged on every visual row of that line, wrapped or not. Only the row
// that actually starts a new logical line needs a fresh, caller-supplied
// state_in; every other visual row of an already-wrapped line reuses the
// cached tokens and the cached state_out, both fixed once the line is lexed.
//
// cur_whole is what makes that claim conditional rather than assumed: the
// cache can only speak for a whole logical line when doc_row_lex_extent said
// so (its comment has the two ways that fails). When it is false the cache
// holds nothing and every row of that line lexes its own extent instead —
// see doc_row_lex_spans.
//
// cur_line_buf is the cached line's bytes, a fixed array rather than a
// per-row make(): the whole point of the cache is that a wrapped row costs
// nothing extra, and RENDER_LINE_CAP bounds the read by construction (a line
// that doesn't fit in it is exactly the cur_whole=false case). Its live
// length is cur_len, kept as an int rather than a string field so the struct
// never holds a pointer into itself.
Highlight_Row_Cache :: struct {
	cur_lls:       int,
	cur_line_buf:  [RENDER_LINE_CAP]u8,
	cur_len:       int,
	cur_buf:       [HL_MAX_ROW_TOKENS]plat.Text_Span,
	cur_n:         int,
	cur_whole:     bool,
	cur_state_out: base.Lex_State,
}

// The byte range a row's syntax spans are lexed from, and whether that range
// is the row's WHOLE logical line (so the result is cacheable and shared by
// every visual row of it) or just this row's own extent.
//
// ONE decision, two consumers — doc_row_lex_spans and doc_draw's first-row
// state bootstrap — because they must agree about where `state_in` belongs.
// The bootstrap resolves the state at `from`; doc_row_lex_spans begins lexing
// at `from`. Split across two sites they diverged: the bootstrap resolved at
// a line start the row loop then didn't lex from.
//
// A wrapped row uses its whole logical line UNLESS either bound fails, and
// both failures have the same shape — a bounded scan that cannot see far
// enough must not pretend it did:
//
// (There is a THIRD bound on this path that this proc does not decide and
// does not guard: cur_buf holds HL_MAX_ROW_TOKENS spans, a budget sized for
// a ROW, while the whole-line path fills it from a LINE of up to
// RENDER_LINE_CAP bytes. A line dense enough to saturate it colors its
// first rows and leaves the rest bare. state_out stays correct — every lexer
// keeps scanning for state after its token slice fills — so this is a visual
// limit, not a state bug, and it is recorded in the project notes rather than fixed
// here: the naive `saturated -> whole_line = false` is WRONG, because the
// fall-through would then lex [start,end) with a state_in that was resolved
// at lls.)
//
//   - pt_line_start_cap reports exact=false: no newline within WRAP_START_CAP
//     behind `start`, so what came back is a scan FLOOR that slides with
//     `start`, not a line start. Applying `state_in` (the state at the
//     PREVIOUS logical line's end) there is a confident wrong answer, and
//     since the floor moves with every visual row it also defeats the cache
//     it feeds — every row past 8 KiB into the line would re-read and re-lex.
//   - pt_line_end_cap hit its cap: the line is longer than RENDER_LINE_CAP,
//     so a read from `lls` cannot reach its end and the state it produces is
//     the state at a truncated read's end, not at the line's end — which is
//     what the cache hands out as "what this WHOLE line ends in."
//
// Falling back to the row's own extent is correct for the caller's state
// threading because successive visual rows of one logical line are a
// contiguous byte stream: visible_next sets the next row's `pos` to exactly
// this row's `end` at a wrap point (doc.odin's wrap branch; "a wrap point
// belongs to the next visual row's start"), so row-to-row threading of the
// state at `end` is the same thing the !wrapped path already relies on.
//
// The `exact` guard below cannot be sabotage-tested on its own, and that is a
// consequence of the two caps being equal rather than of the guard being
// pointless: when exact is false the floor is exactly start - WRAP_START_CAP,
// so pt_line_end_cap can only reach `start` and the truncation guard fires
// instead. Drop WRAP_START_CAP below RENDER_LINE_CAP and that stops holding —
// the end scan would run PAST `start`, could find a real newline, and would
// return whole_line=true on a floor that is not a line start, with no test to
// catch it. Hence the assert: it is what keeps the untested guard redundant.
#assert(WRAP_START_CAP >= RENDER_LINE_CAP)
doc_row_lex_extent :: proc(doc: ^Document, start, end: int, wrapped: bool) -> (from, to: int, whole_line: bool) {
	if wrapped {
		lls, exact := base.pt_line_start_cap(&doc.pt, start, WRAP_START_CAP)
		if exact {
			lend := base.pt_line_end_cap(&doc.pt, lls, RENDER_LINE_CAP)
			// pt_line_end_cap returns min(length, lls+cap) when it finds no
			// newline, so "stopped short of the cap, or ran out of document"
			// is exactly "this is a real line end." A line of precisely
			// RENDER_LINE_CAP bytes is indistinguishable from a truncated one
			// here and is treated as truncated: conservative, and it only
			// costs that one line the shared cache.
			if lend < lls + RENDER_LINE_CAP || lend >= doc.pt.length {
				return lls, lend, true
			}
		}
	}
	return start, min(end, start + RENDER_LINE_CAP), false
}

// Row-relative syntax spans for one visible row, handling the wrap rebase
// when needed. Factored out of doc_draw so highlighttest (test_modes.odin)
// can exercise the exact wrap-rebase path doc_draw draws with, rather than a
// second implementation that could quietly diverge from it — "test the
// seam, not the unit".
//
// Filter rows are never `wrapped` (visible_next only ever sets it in the
// non-filter branch), so a filtered row's bytes ARE its whole logical line
// already — this line-local lexer handles the filter view for free FOR A
// LINE-LOCAL LEXER. A stateful lexer's filter row still needs its OWN
// state_in resolved independently (the row above it in the filter view can
// be an unrelated logical line 10,000 lines away) — that resolution is the
// caller's job (doc_lex_state_at, program/lex_index.odin), not this proc's;
// this proc only threads whatever state_in it is given through to the lexer
// and reports what it ends in.
//
// `state_in` is the Lex_State in effect at doc_row_lex_extent's `from` for
// this row — its logical line's start on the whole-line path, this row's own
// `start` otherwise. doc_draw's bootstrap resolves it through that same proc,
// so the two cannot disagree about which one it is.
//
// `state_out` follows the same split. On the whole-line path it is what the
// WHOLE logical line ends in — identical across every visual row of that
// line, so the caller can hold it and only advance once `line_end` is
// reached (doc_draw does exactly this). On the row-extent path it is what
// THIS ROW's bytes end in, which is what the next visual row starts in:
// successive rows of one logical line are contiguous (see
// doc_row_lex_extent), so threading it forward row to row is correct, and is
// what the !wrapped path has always done.
doc_row_lex_spans :: proc(
	doc: ^Document,
	cache: ^Highlight_Row_Cache,
	start, end: int,
	wrapped: bool,
	row_bytes: []u8,
	state_in: base.Lex_State,
	out: []plat.Text_Span,
) -> (n: int, state_out: base.Lex_State) {
	if wrapped {
		// The cache serves any row whose bytes lie inside the logical line it
		// already holds — checked directly against that line's extent rather
		// than by re-deriving `lls` per row, so the common case (every visual
		// row after the first of a wrapped line) costs nothing but this
		// comparison.
		if !(cache.cur_whole && start >= cache.cur_lls && end <= cache.cur_lls + cache.cur_len) {
			from, to, whole := doc_row_lex_extent(doc, start, end, true)
			cache.cur_lls = from
			cache.cur_len = 0
			cache.cur_n = 0
			cache.cur_whole = whole
			cache.cur_state_out = state_in // nothing to lex: state passes through
			if whole && to > from {
				// `to - from` is bounded by RENDER_LINE_CAP by construction
				// (doc_row_lex_extent only returns whole_line when the line
				// end came back inside that cap); the min mirrors the
				// !wrapped path's own read below rather than trusting that
				// invariant from a distance.
				cache.cur_len = base.pt_read(&doc.pt, from, cache.cur_line_buf[:min(to - from, len(cache.cur_line_buf))])
				cache.cur_n, cache.cur_state_out = highlight_row_spans(
					doc,
					cache.cur_line_buf[:cache.cur_len],
					state_in,
					cache.cur_buf[:],
				)
			}
		}
		if cache.cur_whole {
			row_off := start - cache.cur_lls
			row_end_off := min(end - cache.cur_lls, cache.cur_len)
			n = 0
			for k in 0 ..< cache.cur_n {
				sp := cache.cur_buf[k]
				lo := max(sp.start, row_off)
				hi := min(sp.start + sp.len, row_end_off)
				if lo >= hi {continue} // this token doesn't touch this row
				if n >= len(out) {break}
				// Rebased onto this row: "a wrapped link only colors its part here"
				// (links.odin) applies identically to a syntax span.
				out[n] = plat.Text_Span{start = lo - row_off, len = hi - lo, color = sp.color}
				n += 1
			}
			state_out = cache.cur_state_out
			return
		}
		// Not a whole line we can speak for (doc_row_lex_extent said so): this
		// row lexes its OWN extent, exactly like the !wrapped path below, and
		// reports the state at the end of THAT extent. Falls through.
	}
	{
		// `row_bytes` is whatever the caller already read for DRAWING —
		// doc_draw's line_buf is VISIBLE_COLS (2048) wide, but this row's real
		// extent (`end`) can be up to RENDER_LINE_CAP (8192, 4x more): a long
		// unwrapped line only shows its first 2048 bytes on screen but is still
		// one row for lexing purposes. Trusting the caller's buffer here used to
		// mean a `<!--` past byte 2048 was invisible to the lexer, so state_out
		// silently reported the wrong thing — and every following row inherits
		// it, since state threads row to row. So: re-read the row's OWN full
		// extent directly (bounded to RENDER_LINE_CAP, same cap `end` already
		// respects), lex THAT for spans/state, and let text_draw_spans's own
		// tolerance for spans past the drawn string (platform/text.odin: the
		// rune loop simply never reaches them) discard whatever falls outside
		// what's actually shown. `full` is a fixed stack array, not a heap
		// allocation — the per-row path stays allocation-free; this only adds
		// a second bounded pt_read, not a second per-row alloc.
		if end <= start {return highlight_row_spans(doc, row_bytes, state_in, out)}
		full: [RENDER_LINE_CAP]u8
		got := base.pt_read(&doc.pt, start, full[:min(end - start, len(full))])
		return highlight_row_spans(doc, full[:got], state_in, out)
	}
}

// What doc_draw actually drew, row by row, for a seam test to hold the hit-test
// against. nil in every real frame;
// a headless mode passes one to read the draw's own walk rather than a second
// walk beside it that could agree with the hit-test and disagree with the pixels.
Draw_Trace_Row :: struct {
	row, start, vis_end: int,
	ri, line_no:         int, // filter view: the row model's index and real line number
	x0:                  f32, // where the row's first glyph was drawn
	hl:                  []plat.Text_Span, // the row's syntax spans as drawn (temp-allocated)
	kind:                Filter_Row_Kind, // filter view: the row's kind as drawn
}
Draw_Trace :: struct {
	rows: [dynamic]Draw_Trace_Row, // temp-allocated by doc_draw
}

// Draw visible lines; return the caret's screen rect (if visible) and the byte
// offset just past the last visible line (for the scrollbar).
doc_draw :: proc(
	gfx: ^plat.Gfx,
	t: ^plat.Text,
	doc: ^Document,
	px, char_w: f32,
	rows: int,
	links: []Link_Hit = nil,
	trace: ^Draw_Trace = nil,
) -> (
	cx, cy: f32,
	caret: bool,
	bottom: int,
) {
	fg := g_theme[.Text_Primary]
	// The text on the current find hit is On_Match_Current, and each color on a selection what
	// theme_on_selection makes of it: a syntax color made for the page is hard to read on a
	// fill that shows. The same range and the same guard as the selection's
	// rects (doc_selection_rects, main.odin's selection pass), so the recolored run is
	// the painted one.
	sel_lo, sel_hi := 0, 0
	sel_hit := false // the selection is the current find hit
	if !block_active(doc) && (!doc_filtering(doc) || filter_list_owns(doc)) {
		sel_lo, sel_hi = doc_view_sel_range(doc)
		if find_sel_is_current(doc) && !carets_on(doc) {sel_hit = true}
	}
	// ...and the column (block) selection: each row has its own byte range, from the
	// producer its rects come from (block_row_sel).
	blk := block_drawn(doc)
	blk_off_lo, blk_off_hi, blk_cell_lo, blk_cell_hi := 0, 0, 0, 0
	if blk {blk_off_lo, blk_off_hi, blk_cell_lo, blk_cell_hi = block_bounds(doc)}
	// A line longer than the cap renders as successive capped rows and columns
	// past VISIBLE_COLS aren't drawn (crude long-line handling; proper horizontal
	// scroll is a follow-up).
	line_buf: [VISIBLE_COLS]u8
	// Span buffers for the row being drawn: syntax spans (highlight.odin) and
	// color-rule spans (rules.odin). Declared HERE rather than inside the row
	// loop: Odin zero-initializes a declared array, so a per-row declaration is
	// a 16 KB memset for hl_buf plus an 8 KB one for rules_buf EVERY row -- 960
	// KB a frame on a 40-row viewport, spent to clear buffers that are written
	// before they are read. Each row consumes only the [:hl_n] / [:rules_n]
	// prefix its own producer just wrote that row (doc_row_lex_spans and
	// rules_row_spans both report what they wrote, and neither reads what was
	// there before), so one buffer for the whole pass is equivalent and free.
	// The counts stay per row; only the storage is shared.
	hl_buf: [HL_MAX_ROW_TOKENS]plat.Text_Span
	rules_buf: [RULES_MAX_ROW_SPANS]plat.Text_Span
	bottom = doc.top
	// Syntax highlighting: nil lexer for a type with no grammar (Plain Text,
	// Python) skips the whole pass below at zero cost. hl_cache's zero value is an
	// empty cache (see its comment), so the first wrapped row this pass sees
	// always misses and lexes its logical line fresh.
	hl_lexer, _, _, _ := doc_lexer(doc)
	hl_cache: Highlight_Row_Cache
	// The Lex_State carried into the row about to be drawn. In the filter
	// view every row is a non-contiguous logical line (row N+1 can be 10,000
	// lines below row N), so each one resolves its own state independently
	// below. Outside the filter view the viewport is one contiguous stream:
	// bytes flow from one row straight into the next regardless of whether a
	// row boundary happens to be a wrap point, a RENDER_LINE_CAP split, or a
	// genuine new logical line, so a single running state threaded forward
	// row to row is correct throughout — only the FIRST row needs an actual
	// lookup (hl_state_ready gates that), because it may be lexing a
	// document byte range whose preceding state is otherwise unknown.
	hl_state: base.Lex_State
	hl_state_ready := false
	// The state could not be known (the resync found no trustworthy anchor in
	// its window and no index covers it yet): draw NO syntax color rather than
	// color from a guess, which for a toggle like Python's """ is exactly
	// inverted -- the docstring as code, the code between as string. In the
	// contiguous viewport one unknown top row leaves every row below it unknown
	// too (their state flows from it). main's loop keeps polling while an
	// index is still building, so the frame after it lands repaints colored.
	hl_unknown := false
	// The line-number gutter is NOT drawn here any more -- see doc_draw_gutter.
	// It was, before the row's text, and that ordering is what let horizontally
	// panned text paint over the numbers.
	it := visible_begin(doc, t, rows)
	for {
		row, start, end, vis_end, line_end, wrapped, ok := visible_next(&it)
		if !ok {break}
		bottom = end
		row_y := row_baseline_y(px, row)
		rhs := 0 if wrapped else H_SCROLL // a wrapped row ignores the horizontal pan
		// the design's hanging indent: a continuation row starts at the original indent + 2
		// columns so wrapped prose stays visually distinct from a new line. Zero on
		// a first row and with wrap off. The SAME producer the click hit-test reads
		// (row_indent_cells), which is what keeps the glyph and the click in one
		// column space.
		ind_x := f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
		if trace != nil {
			if trace.rows == nil {trace.rows = make([dynamic]Draw_Trace_Row, 0, rows, context.temp_allocator)}
			append(&trace.rows, Draw_Trace_Row{row, start, vis_end, it.ri, it.line_no, col_x(char_w, 0, rhs) + ind_x, nil, it.kind})
		}

		// The filter view's context lines: a Gap is a label and no
		// bytes, drawn at the text's left edge and NOT panned -- it says what is
		// missing, which does not move with the columns -- and a context row is
		// muted text with no lexer, no rules and no lex-state resync (it is there
		// for its neighborhood; coloring it would make it compete with the hit).
		if it.kind == .Gap {
			// Hearth batch 6: the quiet style -- a Bg_Sunk band with
			// hairlines (filter_gap_rects, drawn with the selection pass) and the
			// label in the 12 px chrome face, centered on the row.
			gy := row_rect_y(px, row) + chrome_baseline_off(t, line_height(px), UI_SMALL_PX)
			plat.text_draw(gfx, t, filter_gap_label(it.gap, it.hidden), col_x(char_w, 0, 0), gy, UI_SMALL_PX, g_theme[.Text_Muted], .UI)
			continue
		}
		row_fg := g_theme[.Text_Muted] if it.kind == .Context else fg
		plain := it.kind == .Context

		draw_len := min(vis_end - start, len(line_buf))
		n := base.pt_read(&doc.pt, start, line_buf[:draw_len])
		// An EMPTY row skips this whole block, syntax highlighting included, so
		// hl_state does not advance across a blank line — while the background
		// index (lex_index_worker, lex_index.odin) lexes every line including
		// the empty ones. The two only agree because a blank line is
		// state-preserving in all five stateful grammars: lex_xml and lex_c
		// carry an open comment through it untouched, and lex_markdown and
		// lex_yaml each handle "blank line inside my construct" explicitly
		// (a fenced block, a block scalar), as does lex_shell's <# #>. One
		// exception, unreachable today: lex_yaml drops .In_Comment on a bare
		// "\r", which only matters if a YAML block scalar could open on a CRLF
		// line, and ym_match_block_scalar rejects `|\r` so it cannot. That is a
		// pre-existing CRLF gap in the grammar, not in this guard. A sixth
		// stateful lexer whose state a blank line can CHANGE — an
		// indentation-sensitive grammar where a blank line closes a block,
		// say — breaks that agreement here rather than in itself, and would
		// need this guard restructured so the lexer still sees the row.
		if n > 0 {
			// Links on this row, if Ctrl is held. Color comes from the same
			// Link_Hit list the hover and the click consume, so what is highlighted
			// is exactly what is clickable. The underlines are drawn by
			// render_frame, which owns the quad pipeline — from this same list.
			link_spans: [dynamic]plat.Text_Span
			for h in links {
				if h.row != row {continue}
				link_spans = link_spans if link_spans != nil else make([dynamic]plat.Text_Span, 0, 4, context.temp_allocator)
				// The row-relative segment (a wrapped link only colors its part here).
				append(&link_spans, plat.Text_Span{start = h.span_start, len = h.span_len, color = g_theme[.Link]})
			}
			if blk {
				sel_lo, sel_hi = 0, 0
				if lo, hi, ok := block_row_sel(doc, t, start, blk_off_lo, blk_off_hi, blk_cell_lo, blk_cell_hi); ok {sel_lo, sel_hi = lo, hi}
			}
			// What lies on a fill of its own on this row: the find hits, then the selection
			// over them.
			marks := find_row_marks(doc, start, start + n, sel_lo, sel_hi, row_fg)
			s0, s1 := max(sel_lo, start) - start, min(sel_hi, start + n) - start
			if sel_hit && s1 > s0 {append(&marks, plat.Text_Span{start = s0, len = s1 - s0, color = g_theme[.On_Match_Current]})}

			// Syntax spans on this row (nil hl_lexer -> zero cost). A URL inside a
			// log line can be both a link and a lexer span on the same bytes, and
			// text_draw_spans has no defined behavior for overlapping input (see
			// its own doc comment in platform/text.odin) — so the drop-then-merge
			// precedence that resolves this lives in highlight_merge_spans
			// (highlight.odin), not inlined here, so highlighttest can exercise
			// the exact proc this draws with rather than a duplicate that could
			// quietly diverge from it.
			hl_n := 0 // hl_buf is hoisted above the loop -- see its comment there
			if hl_lexer != nil && !plain {
				if doc_filtering(doc) {
					// Non-contiguous row: can't inherit state from the row
					// above (see hl_state's comment), so resolve it here,
					// bounded by the smaller filter-view window.
					known: bool
					hl_state, known = doc_lex_state_known(doc, start, LEX_FILTER_RESYNC_WINDOW)
					hl_unknown = !known
				} else if !hl_state_ready {
					// Contiguous viewport: only the very first row needs a
					// real lookup, and it must be resolved at exactly the
					// offset doc_row_lex_spans is about to start lexing from —
					// which is doc_row_lex_extent's `from`, the SAME proc
					// doc_row_lex_spans asks. Two sites deciding this
					// separately is how they came apart before:
					//
					// - Wrapped whole-line rows: the top row may be a wrap
					//   CONTINUATION, not its logical line's true start, and
					//   doc_row_lex_spans re-lexes the whole cached line from
					//   that true start, so state_in must be resolved there
					//   too or the whole-line lex begins from the wrong state.
					// - Row-extent rows (never wrapped, or wrapped but past
					//   one of doc_row_lex_extent's two bounds): the row lexes
					//   its OWN [start,end) extent, so state must be resolved
					//   at `start`. Resolving at pt_line_start_cap's
					//   WRAP_START_CAP-bounded guess instead — which for a
					//   line longer than that cap lands neither at the true
					//   line start nor at `start`, but partway between — meant
					//   the bytes in between were never lexed at all.
					//
					// Resolving directly AT a mid-logical-line offset is fine:
					// lex_resync_state's forward walk is chunk-relative to
					// wherever it finds the anchor, not dependent on `target`
					// being a real line start (see its comment).
					from, _, _ := doc_row_lex_extent(doc, start, end, wrapped)
					known: bool
					hl_state, known = doc_lex_state_known(doc, from, LEX_RESYNC_WINDOW)
					hl_unknown = !known
					hl_state_ready = true
				}
				if !hl_unknown {
					hl_n, hl_state = doc_row_lex_spans(doc, &hl_cache, start, end, wrapped, line_buf[:n], hl_state, hl_buf[:])
				}
				hl_rows_unknown += int(hl_unknown)
				if trace != nil && len(trace.rows) > 0 && hl_n > 0 {
					trace.rows[len(trace.rows) - 1].hl = slice.clone(hl_buf[:hl_n], context.temp_allocator)
				}
			}
			// Field wrap's field colors (fields.odin) go into the lexer's slot, so
			// highlight_merge_row's three producers stay links > lexer > rules. Not
			// on a Context row (`plain`: muted, no lexer -- C1); a Gap never gets
			// here. Outside the hl_lexer block: a Plain document borrowing a
			// definition's [fields] has no lexer and still gets the field roles.
			if doc.field_wrap && !plain && it.line_st >= 0 {
				if fsplit, fok := field_line_split(doc, it.line_st); fok {
					merged: [HL_MAX_ROW_TOKENS]plat.Text_Span
					hl_n = doc_row_field_spans(fsplit, it.line_st, start, start + n, hl_buf[:hl_n], merged[:])
					copy(hl_buf[:], merged[:hl_n])
					if trace != nil && len(trace.rows) > 0 {
						trace.rows[len(trace.rows) - 1].hl = slice.clone(hl_buf[:hl_n], context.temp_allocator)
					}
				}
			}

			// Color rules (rules.odin) are the THIRD span producer and the
			// lowest-priority one: links > lexer > rules, fixed here and
			// nowhere else. They are independent of hl_lexer on purpose —
			// their whole audience is the .txt and .log files that have no
			// lexer at all — so this sits outside the `hl_lexer != nil` block
			// above. rules_active() is a length check, so a machine with no
			// rules.txt pays one compare per row for the feature.
			rules_n := 0
			if rules_active() && !plain {
				rules_n = rules_row_spans(line_buf[:n], rules_buf[:])
			}

			spans: []plat.Text_Span
			if hl_n > 0 || rules_n > 0 || link_spans != nil {
				merged := make([]plat.Text_Span, hl_n + len(link_spans) + rules_n, context.temp_allocator)
				spans = merged[:highlight_merge_row(link_spans[:], hl_buf[:hl_n], rules_buf[:rules_n], merged)]
			}
			if len(marks) > 0 {spans = highlight_marks_over(spans, marks[:])}
			if s1 > s0 && !sel_hit {spans = highlight_selected(spans, s0, s1, row_fg)}
			spans = carets_row_text(doc, spans, start, start + n, row_fg)
			if spans != nil {
				plat.text_draw_spans(gfx, t, string(line_buf[:n]), col_x(char_w, 0, rhs) + ind_x, row_y, px, row_fg, spans, .Doc)
			} else {
				// + ind_x, exactly as the spans branch above. A row with no syntax,
				// link or rule spans takes this path, so missing it here meant plain
				// prose -- the common case -- drew at the wrong origin on a
				// continuation row while highlighted text drew at the right one.
				plat.text_draw(gfx, t, string(line_buf[:n]), col_x(char_w, 0, rhs) + ind_x, row_y, px, row_fg, .Doc)
			}
		}

		// Caret on this row: [start, vis_end], but a wrap point (non-line-end
		// vis_end) belongs to the next visual row's start, so exclude it here.
		// doc_view_caret, not doc.cursor: in the filter view the caret drawn is the
		// filter caret (list focus only), and the hidden document caret never is.
		// Through row_caret_point, the one producer doc_caret_point also walks with.
		if x, y, on := row_caret_point(doc, t, line_buf[:n], start, vis_end, line_end, char_w, rhs, ind_x, row_y); on {
			cx, cy, caret = x, y, true
		}
	}
	return
}

// A Gap row's text: the exact hidden count with thousands
// grouped, or the Unread wording. Temp-allocated.
// Spec the design's wording since Hearth batch 6 ("41 lines hidden"); it was
// "-- 41 lines --" in the document face.
filter_gap_label :: proc(gap: Filter_Gap, hidden: int) -> string {
	if gap == .Unread {return "Line too long to show"}
	return fmt.tprintf("%s hidden", count_lines(hidden))
}

// The Gap rows' quiet band: Bg_Sunk across the row from x0 to x1,
// a Border_Subtle hairline above and below. Walks the same visible rows the
// draw does (visible_begin), so a band and its label cannot be on different
// rows. Returns how many quads it wrote.
filter_gap_rects :: proc(doc: ^Document, t: ^plat.Text, px: f32, rows: int, x0, x1: f32, out: []plat.Quad) -> int {
	if !doc_filtering(doc) {return 0}
	n := 0
	lh := line_height(px)
	it := visible_begin(doc, t, rows)
	for {
		row, _, _, _, _, _, ok := visible_next(&it)
		if !ok {break}
		if it.kind != .Gap {continue}
		if n + 3 > len(out) {break}
		y := row_rect_y(px, row)
		out[n] = {pos = {x0, y}, size = {x1 - x0, lh}, color = g_theme[.Bg_Sunk]}
		out[n + 1] = {pos = {x0, y}, size = {x1 - x0, hairline()}, color = g_theme[.Border_Subtle]}
		out[n + 2] = {pos = {x0, y + lh - hairline()}, size = {x1 - x0, hairline()}, color = g_theme[.Border_Subtle]}
		n += 3
	}
	return n
}

// The caret's point on ONE visual row, or ok=false when it is not on that row.
// Shared by doc_draw's caret and doc_caret_point (the keyboard context menu's
// anchor), so the menu opens where the caret is DRAWN, not where a second
// derivation thinks it is.
//
// `row_bytes` is the row read from `start`, the visual row start, clipped to the
// drawn extent. col0 = 0: the glyphs were drawn from col_x(char_w, 0, rhs) with
// the same bytes, so the caret is measured in exactly the space the text was
// drawn in -- the draw/caret seam; a different origin drifts along a tabbed line.
// + ind_x for the same reason the glyphs take it: on a continuation row that space
// begins at the hanging indent. A wrap point (a non-line-end vis_end) belongs to
// the next visual row's start, so it is excluded here.
row_caret_point :: proc(doc: ^Document, t: ^plat.Text, row_bytes: []u8, start, vis_end: int, line_end: bool, char_w: f32, rhs: int, ind_x, row_y: f32) -> (x, y: f32, ok: bool) {
	vc, vshow := doc_view_caret(doc)
	if !vshow || vc < start || vc > vis_end || (!line_end && vc >= vis_end) {return}
	cprefix := min(vc - start, len(row_bytes)) // cells before caret, clipped to drawn text
	return col_x(char_w, plat.text_cells(t, row_bytes[:cprefix], 0, .Doc), rhs) + ind_x, row_y, true
}

// Where doc_draw would draw the caret this frame: the same visible_begin walk and
// the same row_caret_point per row. ok=false when the caret is off screen. The
// keyboard context menu anchors here; ctxmenuseamtest holds it against doc_draw.
doc_caret_point :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, drawn: int) -> (x, y: f32, ok: bool) {
	line_buf: [VISIBLE_COLS]u8
	it := visible_begin(doc, t, drawn)
	for {
		row, start, _, vis_end, line_end, wrapped, more := visible_next(&it)
		if !more {break}
		if it.kind == .Gap {continue} // doc_draw draws no caret on a Gap (it shares the next row's start)
		rhs := 0 if wrapped else H_SCROLL
		ind_x := f32(row_indent_cells(doc, t, start, doc.view_cols)) * char_w
		n := base.pt_read(&doc.pt, start, line_buf[:min(vis_end - start, len(line_buf))])
		if cx, cy, on := row_caret_point(doc, t, line_buf[:n], start, vis_end, line_end, char_w, rhs, ind_x, row_baseline_y(px, row)); on {
			return cx, cy, true
		}
	}
	return
}

// One visible row's line number, as the gutter will draw it.
Gutter_Row :: struct {
	row:     int,
	line:    int, // 1-based line number of the row's logical line
	current: bool, // the caret's line: Text_Primary rather than Text_Muted
}

// The numbers the gutter draws, one entry per visible row that begins a logical
// line. The draw (doc_draw_gutter) consumes exactly this and nothing else, so a
// test that asserts on it is asserting on what reaches the screen -- and the
// pixel test in `gutterdrawtest` checks the other half, that the draw puts it
// there.
//
// ONE doc_line_no_at call for the whole screen, seeded on the first visible row
// and then walked. That is table_abs_rows' shape and it is copied for its
// measured reason: that procedure's comment puts the call at 153.3 us in a debug
// build, so a per-row lookup would spend 6.1 ms of a 40-row repaint re-counting
// the same bytes.
//
// doc_line_no_at is 0-BASED ("newlines strictly before"), so the seed is +1. It
// used to be guarded `exact && ln >= 1` -- a guard copied from table_abs_rows,
// where line 0 is the header -- without that procedure's matching `- 1`. The
// result was two bugs from one line: no numbers at all
// whenever line 1 was on screen, and every number it did draw one too low.
//
// A row is a HEAD (gets a number) when the byte before it is '\n' or it starts the
// buffer. That is asked of the bytes, per row, rather than inferred from the
// previous row's `line_end`: visible_next reports line_end = true for every capped
// segment of a non-wrapped line longer than RENDER_LINE_CAP, so trusting it numbered
// each segment as a new line and every number below such a line ran high. Rows are
// contiguous, so each head after the first is exactly one more newline.
//
// REFUSES THE WHOLE SCREEN when the top row's number is not exact (the line index
// is still climbing through a huge file, or an edit raced it). A confident wrong
// number beside every row is the project notes Shape A; a blank gutter for
// the moment it takes the index to arrive is the honest answer, and the width is
// already reserved, so nothing shifts when the numbers appear.
//
// The filter view's gutter shows each filtered row's REAL line number, counted by
// the search worker in the same pass that found the match (Store_Line).
gutter_rows :: proc(doc: ^Document, t: ^plat.Text, rows: int, allocator := context.temp_allocator) -> []Gutter_Row {
	if doc == nil || !GUTTER.on || rows <= 0 {return nil}
	out := make([dynamic]Gutter_Row, 0, rows, allocator)
	it := visible_begin(doc, t, rows)
	if GUTTER.filter {
		// The number comes from the row the iterator just returned (it.line_no),
		// not from filter_top + row: under wrap and context rows a screen row is
		// not a line index. Only a row that STARTS its line is numbered, like the
		// editor's continuation rows; a Gap is never numbered. The filter caret's
		// line is `current`, as the editor's is.
		cur_ls := -1
		if vc, show := doc_view_caret(doc); show {
			if ri, rok := filter_row_of(doc, vc); rok {
				if r, _ := filter_row_at(doc, ri); r.kind != .Gap {cur_ls = r.line_start}
			}
		}
		for {
			row, start, _, _, _, _, ok := visible_next(&it)
			if !ok {break}
			if start == it.line_st && it.line_no > 0 && it.kind != .Gap {
				append(&out, Gutter_Row{row = row, line = it.line_no, current = start == cur_ls})
			}
		}
		return out[:]
	}
	line := 0
	caret_start := -1
	for {
		row, start, _, _, _, _, ok := visible_next(&it)
		if !ok {break}
		head := start == 0 || byte_at(doc, start - 1) == '\n'
		if row == 0 {
			ln, exact := doc_line_no_at(doc, start)
			if !exact {return nil}
			line = ln + 1
			if cs, cok := base.pt_line_start_cap(&doc.pt, doc.cursor, RENDER_LINE_CAP); cok {caret_start = cs}
		} else if head {
			line += 1
		}
		if head {append(&out, Gutter_Row{row = row, line = line, current = start == caret_start})}
	}
	return out[:]
}

// Draw the gutter's numbers. Called by render_frame AFTER the horizontal-scroll
// cover strip, so nothing the text pass drew -- panned glyphs, selection or find
// quads -- can sit on top of them.
//
// .Doc, EXPLICITLY. text_draw defaults to the UI font, but `nx` is computed from
// char_w -- the DOCUMENT's cell width -- so drawing these digits in the UI face
// right-aligns them against a measure they are not drawn in, and they creep as
// soon as the two families differ (which is the default: Cascadia Mono UI,
// Consolas doc).
doc_draw_gutter :: proc(gfx: ^plat.Gfx, t: ^plat.Text, doc: ^Document, px, char_w: f32, rows: int) {
	for r in gutter_rows(doc, t, rows) {
		num := fmt.tprintf("%d", r.line)
		// Right-aligned against the number box's right edge, where the box ends and
		// the gap begins; the text column starts at GUTTER.clip_x, past the gap.
		nx := GUTTER.x + GUTTER.box_w - f32(len(num)) * char_w
		nc := g_theme[.Text_Primary] if r.current else g_theme[.Text_Muted]
		plat.text_draw(gfx, t, num, nx, row_baseline_y(px, r.row), px, nc, .Doc)
	}
}
