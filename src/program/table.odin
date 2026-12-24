// Layer: program — the table view of a CSV/TSV, toggled per document (View menu /
// command palette / the Toggle Table View command): rows, columns, the sort, the
// filter, the draw, and the one write of an open cell (table_edit_commit). The
// current cell and the keys are in table_cell.odin, blocks and the clipboard in
// table_write.odin. Bounded like every other viewport pass — only the visible rows
// are parsed and only their fields set the column widths, so a multi-GB CSV opens
// and scrolls the same as in text view.
//
// Scope (v1): fields quoted with " (with "" escaping) are parsed within a line;
// a quoted field that spans a newline is not (each visible line is one row).
package main

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import base "src:base"
import plat "src:platform"

// --- the design's column-width rule, reconciled with what this file already did ----
//
// "measure the first 200 rows, clamp each column to 8-40 characters,
// distribute leftover width proportionally." Three numbers, and the code
// disagreed with the spec on all three. Settled deliberately, and recorded here
// so the next audit does not "fix" the surviving divergence back:
//
//   sample    the design says 200, this says 500 -- KEPT AT 500. The design's 200 is a budget,
//             not a result: it is there to bound the work, and 500 bounded rows
//             is the same bounded cost for strictly better information about a
//             file whose first 200 rows happen to be short. Nothing about the
//             rule changes at 500; only the sample's confidence does.
//   min       the design says 8, this said 3 -- MOVED TO 8, and this is the one that
//             actually showed. A 3-cell column cannot hold its own header, so
//             every short column drew a truncated heading over data that fit.
//   leftover  the design says distribute proportionally -- IMPLEMENTED, then DELIBERATELY
//             REVERSED on 2026-07-31 by the owner's decision on live evidence. See
//             table_cols_layout: a column is now laid out at its CONTENT width and
//             the spare width is left empty on the right. This is a deviation0's literal rule and is recorded as one -- the project rules gives the spec
//             the last word about what SHOULD exist, and the product owner
//             overruled it here after seeing the result. Do not "fix" it back.
//
// NOT shared with markdown's md_table_fit_cells, and that is a considered answer
// to "two implementations of one rule is the shape this project keeps getting
// bitten by" rather than an oversight. The two surfaces want opposite things
// from the same sentence. md_table_fit_cells SHRINKS natural widths into a fixed
// measure and, under real pressure, drops columns -- correct for the markdown
// preview, which has no horizontal scroll and would otherwise paint a table over
// the scrollbar. The grid does have horizontal scroll (doc.table_hscroll_px,
// table_scroll_x, the h-scrollbar), so a column too wide for the window is
// reached by scrolling, never by compression: shrinking a 40-cell column to 4
// because a CSV has thirty of them would make the data unreadable and the
// h-scrollbar pointless, and dropping one outright is the same instinct the design
// forbids for malformed rows. What the grid needs from that sentence is the
// EXPANSION case -- the one md_table_fit_cells returns early on ("if the clamped
// widths plus the gutters already fit, use them"). They are also mechanically
// incompatible: md_table_fit_cells is bounded to MD_TABLE_MAX_COLS (32) fixed
// arrays where a CSV routinely has more, its MD_TABLE_PAD is two cells of gap
// BETWEEN columns where the grid's padding is inside each cell in pixels, and
// its soft floor is 4 rather than the design's 8. Recorded in the project notes entry too,
// not only here.
TABLE_COL_MAX :: 40 // widest a column grows to (cells); longer fields truncate
TABLE_COL_MIN :: 8 // The design's floor: narrower than this and a column loses its header
TABLE_SAMPLE :: 500 // rows scanned once to fix the column widths (the design budgets 200)

// Which edge a column's cells are drawn against. The design: "Numeric and date columns
// right-align. Right-aligned numbers with tnum is the difference between a table
// and a text dump." Set once by table_compute_widths from the same bounded
// sample the widths come from, and carried on Table_Col so the draw and the link
// layout read it from the geometry rather than looking it up separately.
Table_Align :: enum u8 {
	Left,
	Right,
}

// An empty cell reads as broken parsing (the UI design: "in the screenshot the
// blank first column reads as broken parsing; a dash says 'empty, and we know
// it'"). Drawn in Text_Muted, not the Text_Dim the design names: Text_Dim is
// theme.odin's disabled-only tier (2.9:1 Dark / 2.8:1 Light, below the AA
// floor), justified by WCAG's disabled-control exemption because a disabled
// control's dimness is "redundant with the control not responding". The
// dash is not that. Its entire job is to distinguish "empty, and we parsed
// it" from "missing / short row" -- the distinction group C's warning bar
// exists to give the OTHER case -- so a reader who cannot resolve the dash at
// 2.8:1 loses exactly the information it was added to convey. That is live
// content, not a disabled control, and it is a deviation0's literal
// text-dim call-out, recorded in the project notes. Text_Muted (4.9:1 / 5.4:1,
// the design's "accelerators, help lines, hints" tier) clears AA and is still
// quieter than every cell that holds real data, which is the property the
// dash actually needs.
//
// An EMPTY cell only. A row with FEWER fields than the table has columns is a
// different thing -- malformed, not empty -- and the design gives that a warning bar on
// the row's left edge instead. The draw's `c >= len(row.fields)` skip is what
// keeps the two apart, so it stays.
TABLE_EMPTY_CELL :: "—"

// --- the grid's metrics (the UI design: "header 30px, rows 26px, cell padding
// 0 10") ------------------------------------------------------------------
//
// 96-DPI design values plus a live DPI-scaled global, the same shape every other
// metric in this file's neighbors uses (see doc.odin's block and
// metrics_recompute, which is their sole writer). The initializers here must
// stay in step with metrics_recompute, since the headless test modes never call
// it -- the same caveat CONTENT_TOP carries.
TABLE_HEADER_H_96 :: f32(30)
TABLE_ROW_H_96 :: f32(26)
TABLE_CELL_PAD_X_96 :: f32(10)
TABLE_GUTTER_W_96 :: f32(56) // The design's row-number gutter, right-aligned, from x = 0

// The design's "a row with the wrong field count gets a 2px warning bar on its left
// edge". Through sx() at its one use site rather than as a scaled global beside
// TABLE_GUTTER_W, and the distinction is TABLE_RESIZE_HIT_96's: the gutter is
// LAYOUT -- five consumers of the x axis have to agree on it to the pixel -- while
// this is a decoration nothing hit-tests, wanted by the draw alone. sx() rounds
// to whole device pixels, so the bar is 2/3/3 at 100/125/150% rather than
// straddling two and rasterizing as a smear.
TABLE_WARN_W_96 :: f32(2)

TABLE_HEADER_H := TABLE_HEADER_H_96
TABLE_ROW_H := TABLE_ROW_H_96
TABLE_CELL_PAD_X := TABLE_CELL_PAD_X_96
TABLE_GUTTER_W := TABLE_GUTTER_W_96

// Width of the row-number gutter. A procedure, not the global read directly, for
// the same reason table_row_h is one: it is an input to table_cols_layout -- the
// grid's single x-axis producer -- and every consumer of the x axis therefore
// picks it up without knowing it exists. A draw that offset by 56px while the
// hit-test did not would write a cell edit into the wrong column, which is the
// exact divergence table_cols_layout's block comment was written about.
//
// FIXED, not sized to the widest visible number. A content-sized gutter would
// move every column sideways the moment the view scrolled from row 9,999 to row
// 10,000, and "columns don't shift as you scroll" is the property
// table_compute_widths' one-time sample exists to hold. The cost is that a row
// number past ~5 digits does not fit inside 56px minus its padding; see the
// gutter pass in table_draw for what happens then, which is emphatically not
// truncation.
table_gutter_w :: #force_inline proc() -> f32 {return TABLE_GUTTER_W}

// --- the grid's vertical geometry: ONE producer ---------------------------
//
// table_cell_at maps a pixel to a field's BYTE RANGE and table_edit_commit
// writes that range, so this surface's pixel->row mapping is a data-loss seam,
// not a cosmetic one. Every consumer -- the
// draw, the hit-test, the link hit-test, the cell edit, the row budget and the
// wheel -- goes through the procedures below and none of them recomputes a row
// position or a row count of its own.
//
// The row height is max(design, line_height(px)) rather than the design value
// flat. 26px at 96 DPI holds a 16px font's 24px line box with 2px to spare, but
// the document font is the user's (BASE_PX from Settings, times zoom): at 150%
// zoom the line box is 36px and a fixed 26px row would draw every cell over its
// neighbors. Taking the max means the spec's number governs at the sizes it was
// drawn for and the grid degrades into a plain line-height grid past that,
// rather than into overlap. Same for the header.
table_row_h :: #force_inline proc(px: f32) -> f32 {return max(TABLE_ROW_H, line_height(px))}
table_header_h :: #force_inline proc(px: f32) -> f32 {return max(TABLE_HEADER_H, line_height(px))}

// Top of the header band -- the grid's origin. Shares CONTENT_TOP + TOP_INSET
// with the text view, so the find bar and the filter banner push the grid down
// by exactly what they push the text rows down by.
table_grid_top :: #force_inline proc() -> f32 {return CONTENT_TOP + TOP_INSET}

// Top of data row 0. The header is STICKY: it is not a scrolling row, it owns
// this band permanently, and the data rows begin below it.
table_rows_top :: #force_inline proc(px: f32) -> f32 {return table_grid_top() + table_header_h(px)}

// Top y of the full-width band for data row r.
table_row_rect_y :: #force_inline proc(px: f32, r: int) -> f32 {
	return table_rows_top(px) + f32(r) * table_row_h(px)
}

// Text baseline for data row r. `px` from the top of the row's LINE BOX, which
// is the editor's own baseline relationship (row_baseline_y), plus half of
// whatever slack the taller table row adds -- so the line box is centered in the
// row and the glyphs sit exactly where they would in text view when the row has
// no slack left (a zoomed font, where table_row_h == line_height).
table_row_baseline_y :: #force_inline proc(px: f32, r: int) -> f32 {
	return table_row_rect_y(px, r) + px + f32(int((table_row_h(px) - line_height(px)) * 0.5))
}
table_header_baseline_y :: #force_inline proc(px: f32) -> f32 {
	return table_grid_top() + px + f32(int((table_header_h(px) - line_height(px)) * 0.5))
}

// The INVERSE, and the only one: a client-space y to a data row index. ok=false
// for anything at or above the first data row -- the header band and the chrome
// above it -- so a press on the sticky header can never resolve to row 0 and
// start editing the first data row's cell. That is the specific way a sticky
// header breaks an editing grid, and refusing here (rather than in the caller)
// is what makes it impossible for one caller to forget.
//
// Deliberately NOT bounded above: the caller knows its own row budget
// (table_visible_rows) and both callers already check `r < rows`. A second bound
// here would be a second opinion about how many rows exist.
table_row_at_y :: #force_inline proc(px, my: f32) -> (r: int, ok: bool) {
	ty := table_rows_top(px)
	if my < ty {return 0, false}
	return int((my - ty) / table_row_h(px)), true
}

// Height0's summary row -- "row count, column count, active sort" -- which
// owns the bottom of the grid the way the header owns the top.
//
// The data row's height, not a number of its own. The design gives the summary no metric,
// and reusing table_row_h keeps the band on the grid's own rhythm at every zoom and
// DPI without a second constant to keep in step with it. It is chrome rather than
// data, which the fill and the rule below it say (table_draw); the height is only
// asked to be the same size as a row, and it is.
table_summary_h :: #force_inline proc(px: f32) -> f32 {return table_row_h(px)}

// EVERYTHING the grid reserves along its bottom edge: the summary row AND the
// horizontal scrollbar's strip. THE producer -- the row budget subtracts it, the
// summary's own y is measured off it, and the tests size their windows with it.
//
// The two used to be laid out independently and they collided: hscrollbar_geo
// pins the bar to `winh - doc_bottom_bar_h - h` and table_summary_y pinned the
// summary to `doc_content_box's bot - summary_h`, which is the same bottom edge,
// so the bar was painted across the bottom 8px of the summary text (the owner, live
// use, v0.34.0, with a screenshot). Neither band is optional -- a grid wider than
// its window has to be pannable, and the design's summary answers the questions a reader
// has about a CSV -- so the newer arrival yields and the summary sits ABOVE the
// bar.
//
// FIXED IN THE ONE PRODUCER, not by nudging the summary's y in the draw. The
// h-scrollbar's drag hit-test reads hscrollbar_geo, so a draw-side nudge would
// leave the painted summary and the clickable bar disagreeing about which strip
// is which -- the project rules "one layout per widget" in its most expensive form,
// since the disagreement is invisible until somebody drags.
//
// The bar's strip is reserved UNCONDITIONALLY, even on a table narrow enough that
// hscrollbar_geo returns shown = false (one column, or a window too narrow for a
// 30px track). Making the reservation conditional would mean asking hscroll_model
// -- which needs a ^plat.Text and a char_w that neither this procedure nor
// doc_scroll_rows has -- and would make the grid's ROW COUNT change when a column
// is dragged wide enough to need panning, i.e. the number of visible rows would
// depend on a horizontal gesture. A permanently empty 8px strip under a
// single-column CSV is the cheaper answer by a wide margin.
table_bottom_band_h :: #force_inline proc(px: f32) -> f32 {
	return table_summary_h(px) + hscrollbar_h()
}

// Top y of the summary band: pinned to the bottom of the content box less the
// h-scrollbar's strip, not to the last row. Anchored to the row grid it would
// jitter up and down by the viewport's remainder as the window is resized, and a
// strip whose position depends on how the rows happened to divide is not a bar.
table_summary_y :: #force_inline proc(doc: ^Document, height, px: f32) -> f32 {
	_, bot := doc_content_box(doc, height)
	return bot - table_bottom_band_h(px)
}

// Data rows that fit below the sticky header. The grid's answer to
// doc_visible_rows, which cannot serve here: it divides the content box by the
// editor's line_height and knows nothing about the header band, so it over-counts
// the grid's rows by roughly the header's height plus the row-height difference.
// Feeds the draw, both hit-tests and -- through doc_scroll -- the scroll clamp,
// which is why it exists rather than each of them trimming `rows` by eye.
//
// The bottom band -- the summary row AND the h-scrollbar's strip -- is subtracted
// HERE, in the one producer, for exactly that reason. Trimming it in the draw
// alone would leave the hit-test resolving a click on the summary strip to a data
// row underneath it -- and in this view that is a cell edit started on a row the
// user cannot see, which is the data-loss shape the whole file is arranged
// against.
table_visible_rows :: proc(doc: ^Document, height, px: f32) -> int {
	_, bot := doc_content_box(doc, height)
	return max(0, int((bot - table_bottom_band_h(px) - table_rows_top(px)) / table_row_h(px)))
}

// --- the design's summary row: "row count, column count, active sort" ------------

// Data rows in the FILE, and whether that number is settled.
//
// exact = false means Line_Index is still counting, and the design's summary must then
// read as approximate ("~4.2M rows") rather than as a number that silently changes
// while the reader is looking at it. That is the same two-result contract
// doc_line_no_at has and for the same reason (the project notes, Shape A): a
// partial count is not a small error, it is a confident wrong answer.
//
// Two subtractions from the line count, and both are about what a "line" is:
//   - the HEADER is line 0 and is not a data row (table_first_data_row);
//   - a file ending in '\n' leaves a zero-length final line, which is the file's
//     terminator and not a row (table_is_row_start) -- the rule the draw, the
//     gutter and the sort step by, so this count is the number of rows drawn.
table_row_count :: proc(doc: ^Document) -> (n: int, exact: bool) {
	if doc == nil || doc.pt.length == 0 {return 0, true}
	// The -1 is the HEADER, so a headerless document does not pay it: its line 0 is
	// a data row and the summary row must say so, or the count under the grid
	// disagrees with the row numbers beside it by one.
	n = doc_line_count(doc) if doc.table_headerless else doc_line_count(doc) - 1
	last: [1]u8
	if got := base.pt_read(&doc.pt, doc.pt.length - 1, last[:]); got == 1 && last[0] == '\n' {n -= 1}
	exact = doc_index_done(doc) && !doc_index_faulted(doc) && !base.pt_faulted(&doc.pt)
	return max(0, n), exact
}

// Thousands-grouped decimal, for the settled count. `12438201` -> `12,438,201`.
// Hand-rolled because fmt has no grouping verb and a CSV's row count is the one
// number in this app a reader compares against another tool's.
@(private = "file")
group_int :: proc(v: int, allocator := context.temp_allocator) -> string {
	if v < 1000 {return fmt.tprintf("%d", v)}
	digits := fmt.tprintf("%d", v)
	sb := strings.builder_make(allocator)
	for i in 0 ..< len(digits) {
		if i > 0 && (len(digits) - i) % 3 == 0 {strings.write_byte(&sb, ',')}
		strings.write_byte(&sb, digits[i])
	}
	return strings.to_string(sb)
}

// The design's summary line.
//
// THE APPROXIMATE COUNT IS THE POINT OF THIS PROCEDURE. While Line_Index is still
// scanning, the row count is whatever the worker has reached so far -- a number
// that grows every frame. Printing it grouped and exact ("2,113,904 rows") is a
// settled-looking fact that is wrong and will be different in a moment, and a
// reader who glances at it once carries the wrong number away. `~4.2M rows` cannot
// be mistaken for a total, and the tilde is doing the work: it is rounded on
// purpose so that it does not appear to change either.
//
// The COLUMN count is the grid's (doc.table_cols), not the header's, and they can
// differ -- table_compute_widths takes the maximum column index over its sample, so
// one row with a stray delimiter adds a column the header never declared. The
// summary describes what is on screen, and the disagreement itself is already being
// reported by the warning bars on the rows that cause it (table_row_malformed).
//
// The REFUSAL is here rather than left silent, and that is the honest half of
// "a file too large to index refuses the sort". A header that does nothing when
// clicked is indistinguishable from a broken build; a summary that says
// "12,438,201 rows - too large to sort" is a product decision the reader can see.
// THE SORT CLAUSE SAYS THE UNDO IN WORDS, and that is the second half of the
// answer to "there is no discoverable way to reset the sort" (the owner, live use,
// v0.34.0). table_sort_cycle has cycled ascending -> descending -> the file's own
// order since the sort shipped; nothing anywhere said so, and the owner rejected three
// proposals that added another unlabeled target with *"how will the person know
// what to click and where to reset."* He is right, and the principle generalizes:
// **a bare three-click cycle cannot be made discoverable, only labeled.** So the
// sentence reads `sorted by Date desc  ·  click to clear`, and the run of text
// that says it is itself the target (table_summary_layout).
//
// The WORDS are the point. Not an icon, not an ×, not a tooltip: the two questions
// a first-time reader has are "can I click this?" -- answered by the header's
// hover state (table_header_hover_col) -- and "how do I undo it?", which is this,
// and only prose answers the second one without the reader already knowing.
//
// `clear_s`/`clear_e` bound that run inside the returned string so the layout can
// measure it. They are a byte span into `text`, zero-length when there is no sort,
// and they are produced HERE, beside the sbprintf that writes the words, because a
// second procedure computing "where does the sort clause start" from the finished
// string would be re-deriving what this one already knows -- and would silently
// name the wrong bytes the first time the wording changed.
//
// THE LINE DOES NOT FIT A NARROW WINDOW, and that is recorded here as a decision
// rather than left to be found. Measured by tablesorttest C16, which pins the
// cell counts so a reworded line has to re-measure instead of drifting: the
// longest realistic two-key line -- `120,000 rows  ·  8 columns  ·  sorted by
// Department asc, Last Name desc  ·  click to clear  ·  2 keys max` -- is 105
// cells, which at px 16 / char_w 8 drawn from TABLE_CELL_PAD_X ends at 850px,
// and its CLICKABLE RUN ends at cell 90 (730px). The window's minimum TRACK
// width is 318px at 96 DPI (plat.window_min_size), and the client area is
// narrower again by the frame. No wording closes that: the sort clause and its
// target alone are 59 cells (482px), still well past 318.
//
// THE OVERFLOW IS OLDER THAN THE KEY LIST. The same line with one key ends its
// run at cell 74 (602px) -- measured in the same case -- so this row has never
// fitted a minimum-width window. Printing every key moves the threshold from
// 602px to 730px; it did not create it.
//
// IT IS NOT A CORRECTNESS BUG. The run's hit rectangle is measured from the same
// x the glyphs are drawn at (table_summary_layout), so nothing invisible is
// clickable and nothing clickable is invisible -- at a narrow window the target
// is simply off screen along with the words that name it, and Clear Sort in the
// header's own menu reaches the same outcome at any width.
//
// The fixes that WOULD make it fit are all structural -- eliding the row and
// column facts to keep the control, putting the sort clause first, or giving the
// band a scroll of its own -- and every one of them changes what a ONE-key line
// looks like, on a condition that predates this batch. That is a product call,
// not one to take inside a task about wording, so it is the owner's: raised in batch
// 19 Task 7's report. Until it is decided the line overflows, and the counts
// above are pinned by a test so the next change to this wording cannot be quiet.
table_summary_parts :: proc(doc: ^Document, allocator := context.temp_allocator) -> (text: string, clear_s, clear_e: int) {
	n, exact := table_row_count(doc)
	sb := strings.builder_make(allocator)
	if exact {
		fmt.sbprintf(&sb, "%s row%s", group_int(n, allocator), "" if n == 1 else "s")
	} else if n <= 0 {
		// The worker has published nothing yet, which is the FIRST frame of every
		// large file -- exactly when this row is most looked at. "~0 rows" is a
		// number, and a wrong one; naming the state instead is the only reading that
		// is true at the moment it is drawn.
		fmt.sbprint(&sb, "counting rows…")
	} else if n >= 1_000_000 {
		fmt.sbprintf(&sb, "~%.1fM rows", f64(n) / 1_000_000)
	} else if n >= 1_000 {
		fmt.sbprintf(&sb, "~%.1fK rows", f64(n) / 1_000)
	} else {
		fmt.sbprintf(&sb, "~%d rows", n)
	}
	c := doc.table_cols
	fmt.sbprintf(&sb, "  ·  %d column%s", c, "" if c == 1 else "s")
	switch {
	case doc.table_sort.refused:
		fmt.sbprintf(&sb, "  ·  too large to sort (over %s rows)", group_int(TABLE_SORT_MAX, allocator))
	case table_sorted(doc):
		// The separator stays OUTSIDE the clickable run: it is punctuation between
		// two facts, not part of the sentence that offers the action, and a target
		// that starts on a middle dot would extend three characters left of the
		// first word that explains it.
		fmt.sbprint(&sb, "  ·  ")
		clear_s = strings.builder_len(sb)
		s := &doc.table_sort
		fmt.sbprint(&sb, "sorted by ")
		// EVERY key, in precedence order, because precedence is the one thing a
		// two-key sort has that a one-key sort does not and the header's own marks
		// can only say it in a digit. Comma-separated prose rather than a list of
		// glyphs: the row is a sentence (the block comment above), and "sorted by
		// Department asc, Last Name desc" is the sentence a reader can act on
		// without having learned what a superscript 2 beside an arrow means.
		for i in 0 ..< s.nkeys {
			if i > 0 {fmt.sbprint(&sb, ", ")}
			fmt.sbprintf(&sb, "%s %s", table_col_label(doc, s.keys[i].col, allocator), "desc" if s.keys[i].desc else "asc")
		}
		fmt.sbprint(&sb, "  ·  click to clear")
		clear_e = strings.builder_len(sb)
		// THE CAP REFUSAL, and it is outside [clear_s, clear_e) deliberately: the run
		// is a control -- clicking it clears the sort -- and this is a fact about the
		// sort, not part of the action being offered. Extending the target over it
		// would make a click on the words "keys max" clear the sort.
		//
		// It is here for the same reason the ceiling refusal above is: at
		// TABLE_SORT_KEYS_MAX a Ctrl+click on a third column does nothing at all, and
		// this file argues twice that a header that does nothing when clicked is
		// indistinguishable from a broken build. The menu's grayed "Then by" rows
		// already answer it for anyone who opens the menu; this answers it for the
		// gesture that has no menu in it.
		//
		// A FACT, NOT AN ERROR. The user has a working two-key sort and simply cannot
		// add a third; wording it as a failure ("cannot add", "refused") would report
		// a problem where there is only a limit.
		//
		// DERIVED FROM nkeys, NOT STORED. `s.nkeys == TABLE_SORT_KEYS_MAX` already is
		// the condition, and a second flag on Table_Sort would need clearing from
		// every path that changes the vector -- the maintenance shape
		// command_mutates_doc has been patched for three times.
		if s.nkeys >= TABLE_SORT_KEYS_MAX {
			fmt.sbprintf(&sb, "  ·  %d keys max", TABLE_SORT_KEYS_MAX)
		}
	}
	// THE FILTER, after the sort and outside the clickable run.
	//
	// It says how many rows are HIDDEN rather than restating the count, because the
	// count above is the FILE's -- table_row_count walks lines and knows nothing
	// about a filter. A grid showing 12 of 4,000 rows under a line that says "4,000
	// rows" and nothing else is the worst state this row can be in: it reports a
	// different file from the one on screen. "4,000 rows · filtered by status
	// (3,988 hidden)" is two true facts that reconcile.
	//
	// Outside [clear_s, clear_e) because that run already means "clear the sort",
	// and one target cannot mean two things. Clearing the filter is the header
	// menu's `Clear Filter` row, which is where the filter was turned on.
	if doc.table_filter.refused {
		fmt.sbprintf(&sb, "  ·  too large to filter (over %s rows)", group_int(TABLE_SORT_MAX, allocator))
	} else if table_filtered(doc) {
		hidden := len(doc.table_sort.offs) - len(doc.table_filter.view)
		// Every column a condition is on, the dropdown's first, then the pins Filter
		// to This Value added -- a grid narrowed by two columns that named one would
		// misreport which columns hide rows.
		by := table_col_label(doc, doc.table_filter.col, allocator)
		for p in doc.table_filter.pins {by = fmt.aprintf("%s, %s", by, table_col_label(doc, p.col, allocator), allocator = allocator)}
		if hidden > 0 {
			fmt.sbprintf(&sb, "  ·  filtered by %s (%s hidden)", by, group_int(hidden, allocator))
		} else {
			fmt.sbprintf(&sb, "  ·  filtered by %s", by)
		}
	}
	return strings.to_string(sb), clear_s, clear_e
}

// The line alone, for every reader that only wants the words.
table_summary_text :: proc(doc: ^Document, allocator := context.temp_allocator) -> string {
	t, _, _ := table_summary_parts(doc, allocator)
	return t
}

// --- the summary band's geometry: ONE producer ----------------------------
//
// The band's rect, the text's origin, and the rect of the `sorted by ... · click
// to clear` run -- produced once, consumed by the draw AND by the press
// (main.odin). The run is a NEW HIT REGION at the bottom of the grid, immediately
// above the horizontal scrollbar's strip, so the two are laid out from the one
// bottom-band producer (table_bottom_band_h) and cannot overlap the way the
// summary and the bar themselves did.
//
// Measured in CELLS and multiplied by char_w, which is exact rather than
// approximate: the summary draws in the document face on the same fixed cell grid
// every other measurement in this file uses, so the x this returns is the x the
// glyphs land on and not an estimate of it.
//
// `clearable` is false whenever there is no sort, and then the rect is zero -- a
// dead region cannot be clicked into by a caller that forgets to check, because
// there is nothing there to hit.
Table_Summary :: struct {
	text:             string, // the whole line
	head:             string, // everything before the clickable run (== text when there is none)
	clear_text:       string, // the run itself, empty when nothing is sorted
	x, y, h:          f32, // the band: y/h, and the text's left origin
	clear_x, clear_w: f32, // the clickable run's rect, empty when nothing is sorted
	clearable:        bool,
}

@(optimization_mode = "favor_size")
table_summary_layout :: proc(doc: ^Document, t: ^plat.Text, height, px, char_w: f32, allocator := context.temp_allocator) -> (sm: Table_Summary) {
	text, cs, ce := table_summary_parts(doc, allocator)
	sm.text, sm.head = text, text
	sm.x = TABLE_CELL_PAD_X
	sm.y = table_summary_y(doc, height, px)
	sm.h = table_summary_h(px)
	if ce <= cs || char_w <= 0 {return}
	sm.head, sm.clear_text = text[:cs], text[cs:ce]
	hcells := plat.text_cells(t, transmute([]u8)sm.head, 0, .Doc)
	run := plat.text_cells(t, transmute([]u8)sm.clear_text, hcells, .Doc)
	sm.clear_x = sm.x + f32(hcells) * char_w
	sm.clear_w = f32(run) * char_w
	sm.clearable = true
	return
}

// Is this point on the run that says `click to clear`? The hit-test half of the
// producer above, so the pixels that carry the words are the pixels that clear the
// sort -- and no others. The whole band is deliberately NOT the target: at the
// left end it reads `30 rows`, which promises nothing and should do nothing.
table_summary_clear_hit :: proc(sm: Table_Summary, mx, my: f32) -> bool {
	if !sm.clearable {return false}
	return my >= sm.y && my < sm.y + sm.h && mx >= sm.clear_x && mx < sm.clear_x + sm.clear_w
}

// A column's POSITIONAL name: A, B, ... Z, AA, AB, ... Spreadsheet convention, and
// chosen over the `column %d` this used to produce for two reasons.
//
// It has to fit the 30px header band on an 8-cell column, which "column 12" does
// not. And a bare NUMBER in that band would collide with the PRECEDENCE DIGITS
// v0.36.0 draws there: a column labeled `1` beside a sort arrow is ambiguous with
// the mark that means "this is the first sort key", and they can appear on the
// same cell at the same time.
//
// Base-26 with no zero, which is why the loop subtracts one each time round --
// A..Z then AA, not A..Z then BA.
table_col_pos_name :: proc(c: int, allocator := context.temp_allocator) -> string {
	if c < 0 {return ""}
	buf: [8]u8 // 8 letters is 26^8 columns; TABLE_COL_MAX_COUNT is far below it
	n := 0
	v := c
	for n < len(buf) {
		buf[n] = 'A' + u8(v % 26)
		n += 1
		v = v / 26 - 1
		if v < 0 {break}
	}
	out := make([]u8, n, allocator)
	for i in 0 ..< n {out[i] = buf[n - 1 - i]} // written least-significant first
	return string(out)
}

// A column's name, for the summary row's prose AND for a headerless header band.
// ONE producer, so "sorted by C asc" and the `C` drawn above that column are the
// same string rather than two conventions for the same job.
//
// Does NOT consult table_header_fields when the document is headerless, and that is
// load-bearing rather than an optimization: table_header_fields builds its labels by
// calling THIS, so consulting it back would be unbounded recursion. The headerless
// branch is the base case.
table_col_label :: proc(doc: ^Document, c: int, allocator := context.temp_allocator) -> string {
	if doc != nil && !doc.table_headerless {
		head := table_header_fields(doc, allocator)
		if c >= 0 && c < len(head) && len(strings.trim_space(head[c])) > 0 {return head[c]}
	}
	return table_col_pos_name(c, allocator)
}

// --- the grid's row set: ONE producer ------------------------------------
//
// The header is line 0 and it is sticky, so line 0 is NOT a data row. The data
// rows are lines 1..N, and doc.top -- shared with text view, written by the
// wheel, the page keys, Ctrl+Home, session restore and find -- indexes into
// them. That makes doc.top == 0 and doc.top == <start of line 1> the SAME scroll
// position expressed two ways, and this proc is where they become one number.
//
// ok=false when the document has no data row at all (empty, or a header with no
// newline after it). Callers draw the header and no rows rather than treating
// the header as row 0, which would put the same line on screen twice.
table_data_start :: proc(doc: ^Document) -> (start: int, ok: bool) {
	f, fok := table_first_data_row(doc)
	if !fok {return 0, false}
	s := max(doc.top, f)
	// doc.top is shared with text view, where the terminator line is a line you
	// can scroll to. In the grid it is not a row, so a top parked there shows the
	// last real row instead of nothing at all.
	if !table_is_row_start(doc, s) {s = max(f, base.pt_line_start(&doc.pt, doc.pt.length - 1))}
	return s, true
}

// Byte offset of the FILE's first data row -- line 1, whatever doc.top is.
//
// Split out of table_data_start because the sort needs the file's own starting
// point and table_data_start answers a different question (where the VIEW starts,
// which is doc.top normalized against it). Two callers, one definition of "the
// header owns line 0 and is not a data row"; deriving it a second time inside the
// sort is how the sort would come to disagree with the grid about which line is
// row 0, and every offset in the permutation would be one row out.
table_first_data_row :: proc(doc: ^Document) -> (start: int, ok: bool) {
	if doc == nil || doc.pt.length == 0 {return 0, false}
	// No header: line 0 IS the first data row, and a single-line file therefore has
	// one row rather than none. The "nothing below it" refusal below is about a
	// header with no data under it, which is not a state this branch can be in.
	if doc.table_headerless {return 0, true}
	e0 := base.pt_line_end_cap(&doc.pt, 0, RENDER_LINE_CAP)
	// Header only: nothing below it -- including a header and its newline, whose
	// "line 1" is the terminator (table_is_row_start).
	if !table_is_row_start(doc, e0 + 1) {return 0, false}
	return e0 + 1, true
}

// --- does line 0 hold column titles, or data? ------------------------------
//
// Three-valued, and it has to be: `Auto` is not a third answer about the file, it
// is the absence of an answer FROM A PERSON. A plain bool could not tell "this
// user said the file has a header" from "nobody has said anything and the guess
// came out that way", and those two must persist differently -- the first is worth
// remembering and teaching a default from, the second is worth re-deciding when
// the file changes.
Table_Header_Mode :: enum u8 {
	Auto   = 0, // nobody has said; table_detect_headerless decides
	Header = 1, // a person said line 0 is column titles
	Data   = 2, // a person said line 0 is data
}

// Does line 0 look like DATA rather than column titles?
//
// CONSERVATIVE BY CONSTRUCTION: it answers "yes" only on positive evidence and
// says "no" whenever it cannot tell, so an ordinary CSV with text titles is never
// touched and the failure mode is the behavior that shipped for a year.
//
// THE EVIDENCE IS A TYPE DISAGREEMENT, per column, and nothing else. A column is
// numeric-consistent when every non-empty cell BELOW line 0 parses as a number and
// there is at least one such cell -- the same `nonempty > 0 && all` shape
// table_compute_widths uses, and for the same reason its comment gives: a column of
// entirely empty cells satisfies "every non-empty cell is a number" vacuously, and
// treating that as evidence is a bounded scan reporting an answer it did not see.
// If ANY numeric-consistent column also has a NUMBER on line 0, line 0 is data: a
// header cell is a name, and a name is not a number.
//
// WHAT IT DELIBERATELY CANNOT DO is recognize an all-text headerless file --
// `alice,london` over `bob,paris` has no signal in the bytes distinguishing a title
// row from another data row, and any rule that claimed otherwise would be guessing
// about the majority of real CSVs to serve a minority. That case is what the
// override exists for, which is why there is an override.
//
// Bounded by TABLE_SAMPLE, the budget the width pass already runs on, so turning
// the grid on costs one more pass over 500 rows and not a walk to EOF.
table_detect_headerless :: proc(doc: ^Document) -> bool {
	if doc == nil || doc.pt.length == 0 {return false}
	delim := doc.table_delim if doc.table_delim != 0 else ','
	buf: [RENDER_LINE_CAP]u8

	// Line 0's own cells, copied out: `buf` is reused by every row below.
	e0 := base.pt_line_end_cap(&doc.pt, 0, RENDER_LINE_CAP)
	n0 := base.pt_read(&doc.pt, 0, buf[:min(e0, len(buf))])
	if n0 > 0 && buf[n0 - 1] == '\r' {n0 -= 1}
	first := csv_fields(strings.clone(string(buf[:n0]), context.temp_allocator), delim, context.temp_allocator)
	if len(first) == 0 {return false}
	if e0 >= doc.pt.length {return false} // one line only: nothing to compare it against

	nonempty := make([]int, len(first), context.temp_allocator)
	num_all := make([]bool, len(first), context.temp_allocator)
	for i in 0 ..< len(num_all) {num_all[i] = true}

	p := e0 + 1
	rows := 0
	for rows < TABLE_SAMPLE {
		if p > doc.pt.length {break}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		if len(strings.trim_space(string(buf[:n]))) > 0 {
			rows += 1
			for f, c in csv_fields(string(buf[:n]), delim) {
				if c >= len(first) {break} // a stray delimiter: no line-0 cell to compare
				t := strings.trim_space(f)
				if len(t) == 0 {continue}
				nonempty[c] += 1
				if !table_is_number(t) {num_all[c] = false}
			}
		}
		if end >= doc.pt.length {break}
		p = end + 1
	}
	if rows == 0 {return false}

	for c in 0 ..< len(first) {
		if nonempty[c] == 0 || !num_all[c] {continue} // not numeric-consistent: says nothing
		t := strings.trim_space(first[c])
		if len(t) > 0 && table_is_number(t) {return true}
	}
	return false
}

// Settle `doc.table_headerless` from the user's answer, then the family default,
// then the file itself -- in that order, because a person's answer outranks a
// default and a default outranks a guess.
//
// `family` is app.settings.table_header_mode, passed in rather than reached for:
// table.odin knows nothing about App and this is the only place the grid needs a
// setting, so threading it through one parameter is cheaper than the dependency.
//
// Callers must clear the sort themselves when this CHANGES the answer. It is not
// done here because two of the three callers are opening the view, where there is
// no sort to clear, and a clear buried in a resolver is the kind of side effect
// the one that matters -- the menu toggle -- should state at its own call site.
table_headerless_resolve :: proc(doc: ^Document, family: Table_Header_Mode) {
	if doc == nil {return}
	// THE FAMILY DEFAULT IS ADOPTED, not merely consulted: a document with no
	// answer of its own takes the family's and now HAS one. That is what makes the
	// answer survive a session round trip without doc_view_apply needing to know
	// about App -- the mode it restores is already the folded answer, so it can
	// resolve with no family at all.
	//
	// The cost, stated: a document that adopted a default is afterwards
	// indistinguishable from one the user answered directly, so changing the
	// family default does not retroactively change tabs that already adopted it.
	// That is the same behavior table_default has and the same one a person would
	// expect -- a default applies when a thing is opened, not backwards.
	if doc.table_header_mode == .Auto && family != .Auto {
		doc.table_header_mode = family
	}
	switch doc.table_header_mode {
	case .Header:
		doc.table_headerless = false
	case .Data:
		doc.table_headerless = true
	case .Auto:
		doc.table_headerless = table_detect_headerless(doc)
	}
}

// Byte offset of the start of visible data row r. The row-index -> byte half of
// the seam; table_row_at_y is the pixel -> row-index half, and between them they
// are the whole pixel -> byte mapping the edit path writes through.
//
// UNDER A SORT THIS IS NO LONGER A WALK, and that is the whole of group C's risk.
// The r-th visible row is not the r-th line after table_data_start any more; it is
// whatever the permutation puts at sorted position pos+r. table_cell_at resolves a
// pixel through here and table_edit_commit writes the byte range that comes out,
// so a version of this that ignored the permutation would splice the user's typed
// value onto a line they never clicked. Changed HERE and nowhere else: the
// hit-test, the Tab step, the link layout, the edit anchor and the draw all read
// through this one procedure.
//
// The draw does NOT call this per row. It takes row 0 from here and steps with
// table_row_next -- which is the same procedure this loop below calls, so the
// draw's step and this producer's step are one piece of code rather than two that
// have to agree. See table_row_next for why that mattered enough to restructure.
table_row_start :: proc(doc: ^Document, r: int) -> (p: int, ok: bool) {
	if r < 0 {return 0, false}
	s, sok := table_data_start(doc)
	if !sok {return 0, false}
	// Sorted: one binary search for where the top row sits in the sorted order,
	// then a lookup. O(log n) and no line walking at all, which is why the draw can
	// afford to ask per row in this mode.
	// table_indexed, not table_sorted: a FILTER also resolves visible rows through
	// the index, and leaving this walking lines while a filter was live would
	// resolve a visible row to a hidden one -- the cell editor writing to a row the
	// user cannot see, which is the whole risk this feature carries.
	if table_indexed(doc) {
		pos, pok := table_sort_pos(doc, s)
		if !pok {return 0, false}
		return table_sort_row_at(doc, pos + r)
	}
	p = s
	for i in 0 ..< r {
		np, more, _ := table_row_next(doc, p, i + 1)
		if !more {return 0, false} // no such row
		p = np
	}
	if !table_is_row_start(doc, p) {return 0, false}
	return p, true
}

// The start of the row AFTER the one starting at `p`, where `r` is the NEXT row's
// visible index.
//
// THE STEP, shared by table_row_start's loop and by every sequential pass over the
// visible rows (the draw's parse, the link layout). It exists because those passes
// used to advance with their own `p = pt_line_end_cap(p) + 1`, which was *the same
// walk* table_row_start performed -- true, stated in this file's comments, and
// false the moment a sort landed. Rather than leave the draw and the hit-test to
// agree by argument under a permutation, they now step through one procedure.
//
// `p` is ignored in the sorted case and `r` in the unsorted one, deliberately:
// each mode's answer is a function of the coordinate that mode actually has, and a
// caller that passes both cannot silently be right in one mode and wrong in the
// other.
//
// `line_end` is the third result and it is the one table_abs_rows rests on: false
// means the step landed on a SYNTHETIC cap break rather than on a real newline, so
// the row starting at `np` is the SAME logical line continued. pt_line_end_cap
// cannot say which of the two happened -- it returns min(length, p+cap) for both
// -- and a data row longer than RENDER_LINE_CAP is split across several visible
// rows for that reason. One byte read tells them apart exactly, the same
// disambiguation next_row_start_capped (doc.odin) and block_step_lines
// (block.odin) already make. Always true under a sort: every offset the
// permutation hands back comes out of `offs`, which holds real line starts only.
table_row_next :: proc(doc: ^Document, p, r: int) -> (np: int, ok: bool, line_end: bool) {
	if table_indexed(doc) {
		np, ok = table_row_start(doc, r)
		return np, ok, true
	}
	e := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	if e >= doc.pt.length {return 0, false, false}
	// A real newline is stepped PAST; a synthetic break is content, so the next row
	// starts ON it. This used to return e+1 either way, which dropped one byte per
	// 8 KiB of an over-long row out of the grid and put this step half a byte away
	// from next_row_start_capped -- the one doc_scroll writes doc.top with.
	if table_byte_at(doc, e) == '\n' {
		// The zero-length line after a file's LAST newline is the file's
		// terminator, not a row (table_is_row_start). It used to be stepped onto,
		// so the grid drew a numbered row of dashes under "6 rows".
		if e + 1 >= doc.pt.length {return 0, false, false}
		return e + 1, true, true
	}
	return e, true, false
}

// Is a line starting at `p` a ROW? Every line start is, except the zero-length
// line after the file's final newline: that is the terminator, and
// table_row_count has never counted it. The rule the grid, its gutter and its
// footer all share -- the draw stepped onto it while the count subtracted it,
// which is how a 6-row CSV came to draw 7.
table_is_row_start :: #force_inline proc(doc: ^Document, p: int) -> bool {
	return p < doc.pt.length
}

// One byte, by absolute offset: an O(log n) tree lookup, not a scan. doc.odin's
// byte_at and block.odin's block_byte_at are the same three lines, both file-
// private; this is the third copy and they want one home in base.
table_byte_at :: proc(doc: ^Document, i: int) -> u8 {
	one: [1]u8
	base.pt_read(&doc.pt, i, one[:])
	return one[0]
}

// Absolute data-row index of each visible row -- the row's position in the FILE
// rather than in the viewport. THE producer for the grid's row numbering: the design's
// row-number gutter draws it and the zebra's parity rides on it, and neither
// derives it a second way.
//
// Entry r is TABLE_ABS_NONE when the file's numbering cannot answer for that row.
// doc_line_no_at refuses when the background index has not reached the offset,
// when an edit raced that initial scan and left the buffer diverged at or below
// it, when a huge paste left the nearest checkpoint further than CKPT_SCAN_CAP
// away, and after a refused read of a file-backed original; all of them arrive here as
// the same refusal. An ordinary edit is NOT one of them any more -- the
// checkpoints are repaired across it (Line_Index.ckpt_doc). A caller draws
// NOTHING for a refused row (the project notes, Shape A) -- not a zero, not
// a guess. The zebra is the single exception and only because a band carries no
// information; see table_draw.
//
// The header is line 0 and is not a data row, so data row 0 is line 1 and the
// answer is doc_line_no_at(<the first data row's byte>) - 1, WALKED forward one
// real newline at a time from there. It used to be a run -- `- 1 + r`, on the
// claim that "visible rows are consecutive lines by construction" -- and that
// claim was false: table_row_next steps with pt_line_end_cap, so a data row
// longer than RENDER_LINE_CAP (a description, JSON or log column: 8 KiB is not
// exotic) becomes several visible rows, and the run then numbered every row below
// it one too high per split, with exact = true. Shape A
// in the procedure whose second result exists to prevent it.
//
// So the line number advances only where table_row_next reports a real line end,
// and a CONTINUATION row lands as TABLE_ABS_NONE. Its head's number would be true
// -- it is the same logical line -- but the gutter would then print the same
// number on two adjacent rows, and a reader counting rows down the screen cannot
// tell that from two data rows sharing an index. One number per data row, on the
// row where that data row starts, nothing on its tail. Visible row 0 is itself a
// continuation whenever doc.top sits mid-line, which is exactly where scrolling
// through an over-long row leaves it (next_row_start_capped, doc.odin), so it is
// tested the same way rather than assumed to be a line start.
//
// ONE doc_line_no_at CALL for the whole screen, and that is a MEASURED cost
// decision, not a style one. It is bounded but not cheap: it counts newlines
// forward from the checkpoint at or below the offset, up to LINE_CKPT_STRIDE
// (64 KiB) of it. Measured on a 1.16 MB fixture whose first visible row sat
// 65,482 bytes past its checkpoint -- the worst case at that stride -- one call
// costs 153.3 us in a debug build, so a per-row producer spends 6.1 ms of a
// full 40-row screen's repaint on it. Every one of those calls would scan the
// SAME bytes, because `at` is table_data_start for all of them.
//
// The walk that replaced the run does NOT undo that. It is `rows` bounded steps
// -- the same pt_line_end_cap the draw's own pass already makes for every row it
// draws -- and still exactly one line-number lookup, so what the walk added is
// the cheap term and what the batching removed is the expensive one. tg_abs_cost
// measures both halves.
//
// One call per frame rather than a memo, deliberately. A cache would have to key
// on every input doc_line_no_at reads -- the offset, edit_floor, ckpt_doc, the
// CONTENTS of the ckpts array (every edit rewrites them now), ckpt_n, done,
// pt.fault, idx.fault, and the identity of the array doc_index_start swaps
// out from under it -- and a key that misses one of those is a stale row number
// presented to the reader as fact. That is the failure this whole two-result
// contract exists to prevent.
//
// NOT bounded above, deliberately, exactly as table_row_at_y is not: the caller
// owns its row budget (table_visible_rows) and a second opinion here about how
// many rows exist would be a second producer. The walk does stop at the last row
// -- entries past the end of the file stay TABLE_ABS_NONE now, where the run used
// to carry confident numbers off the end of the buffer -- but that is a side
// effect of stepping, not a row count, and a caller must still read only the
// entries it has rows for.
TABLE_ABS_NONE :: -1

table_abs_rows :: proc(doc: ^Document, rows: int, allocator := context.temp_allocator) -> []int {
	out := make([]int, max(0, rows), allocator)
	for i in 0 ..< len(out) {out[i] = TABLE_ABS_NONE}
	if doc == nil || len(out) == 0 {return out}
	s, sok := table_data_start(doc)
	if !sok {return out}
	// UNDER A SORT THE WALK BELOW IS WRONG, and it is wrong in the one way this
	// procedure exists to prevent. Counting newlines forward rests on visible rows
	// being successive lines; a permutation breaks that, so the gutter would count
	// 1, 2, 3 down a screen showing lines 4,113, 12 and 900 -- a confident number
	// naming the wrong line, which is what TABLE_ABS_NONE is for.
	//
	// The sort already knows the answer exactly, and for nothing: perm[pos] IS the
	// file-order data-row index of the row at sorted position pos. No line counting,
	// no checkpoint, no refusal -- and no doc_line_no_at call at all, so the sorted
	// path is cheaper than the unsorted one rather than costing the 153 us/row this
	// procedure's batching exists to avoid.
	if table_indexed(doc) {
		pos, pok := table_sort_pos(doc, s)
		if !pok {return out}
		for i in 0 ..< len(out) {
			if p, ok := table_sort_perm_row(doc, pos + i); ok {out[i] = p}
		}
		return out
	}
	ln, exact := doc_line_no_at(doc, s)
	// ln == 0 would mean the first data row IS line 0, which table_data_start
	// exists to make impossible; refuse rather than hand back -1 and have it read
	// as the refusal sentinel by accident.
	if !exact || ln < 1 {return out}
	// `head` is "this visible row begins a logical line", which is the whole of
	// what makes an entry a number rather than a refusal. It starts as a real test
	// of the byte before s rather than as `true`: doc.top lands mid-line whenever
	// the view has scrolled into a row longer than RENDER_LINE_CAP.
	line := ln
	head := s == 0 || table_byte_at(doc, s - 1) == '\n'
	p := s
	for i in 0 ..< len(out) {
		if head {out[i] = line - 1}
		np, more, line_end := table_row_next(doc, p, i + 1)
		if !more {break} // ran out of document: the rest stay refused
		p, head = np, line_end
		if line_end {line += 1}
	}
	return out
}

// Which zebra band visible row `r` belongs to: 1 = banded, 0 = on the page.
//
// ONE producer, because two passes now ask. The zebra pass paints the band and
// the gutter pass paints a COVER STRIP over the first 56px of the same row (the
// cells scroll under the sticky gutter and there is no scissor rect here), so
// the strip has to come back the same color as what it covers. Two copies of
// `absn[r] % 2 if ... else r % 2` would be two chances for the gutter to end up
// a shade off the row it sits in, on alternating rows, which reads as a
// rendering fault rather than as a color bug.
//
// The FALLBACK to `r % 2` on a refused row is the one place this draw is allowed
// to guess: a band carries no information, so a wrong band is a cosmetic hiccup,
// where a wrong row NUMBER is a lie about which line the reader is looking at.
// The gutter draws no number on the same refusal this papers over.
table_row_band :: #force_inline proc(absn: []int, r: int) -> int {
	return absn[r] % 2 if absn[r] != TABLE_ABS_NONE else r % 2
}

// --- the design's view-only sort: ONE producer for the row order -----------------
//
// "Header is a real header: ... click to sort with an accent arrow. Sorting is
// view-only and never rewrites the file."
//
// A PERMUTATION OVER ROW OFFSETS. The bytes never move, no line is rewritten, the
// document is not marked modified, and cell editing keeps working through it --
// the owner's decision, taken before this was planned. What the sort produces is a new
// answer to "which line is visible row r", and table_row_start is the single place
// that answers it, so the sort lands there and nowhere else.
//
// THE RISK IS DATA LOSS, NOT LAYOUT. table_cell_at maps a pixel through
// table_row_start to a field's byte range and table_edit_commit splices that range.
// A permutation that the hit-test honored and the draw did not (or the reverse)
// would put the user's typed value on a line they never clicked, silently, with the
// right value in the wrong row -- which is worse than a crash because nothing says
// so. table_edit_line_intact is the backstop for the case where a reorder happens
// UNDER an open edit; the structure here is what stops the ordinary case needing
// one.
//
// THREE ARRAYS, and each answers a direction the grid actually asks for:
//
//   offs[j]   file order, ascending: the byte offset of data row j's line. The
//             search space for "which row is this offset", which is how doc.top --
//             a byte offset the wheel, the page keys, the scrollbar, Ctrl+Home and
//             a find jump all write in FILE terms -- is turned into a position in
//             the sorted order.
//   perm[pos] sorted position -> file-order row index. The draw and the hit-test
//             read this: offs[perm[pos]] is visible row pos's line.
//   rank[j]   file-order row index -> sorted position. perm's inverse, needed
//             because the offset->position direction has no other route.
//
// perm and rank are i32 because TABLE_SORT_MAX bounds the row count well below
// 2^31 (#assert-ed below), and at the ceiling the difference is 8 MB of resident
// memory rather than 16. offs stays `int`: a byte offset in a multi-GB file does
// not fit in 32 bits and the whole point of the ceiling is that the FILE may be
// huge even when the row count is not.
//
// DOC.TOP STAYS A REAL BYTE OFFSET at all times, and that is deliberate rather than
// incidental. It is what lets the edit anchor (table_edit_line), leaving the view,
// a session write and a find jump keep working with no knowledge that a sort
// exists: every one of them sees a genuine line start, because every value the
// sorted scroll writes into doc.top comes out of offs. The three procedures that
// MOVE doc.top by rows -- doc_scroll, doc_max_top, doc_scroll_to_fraction, which
// doc_scroll_rows' comment already names as the three that must hold the same
// number -- delegate to the four helpers at the bottom of this block, and the
// scrollbar's thumb reads the fourth.
//
// LIFETIME, which is the part that can lose data if it is wrong. Every offset in
// `offs` describes bytes that an edit can move. Two hooks outside this file keep
// that honest, and they are placed where every path has to pass rather than on the
// paths themselves:
//
//   pt_edit_replace  -> table_sort_shift. The one procedure every buffer write
//                       goes through (it already hosts ckpt_repair and
//                       bookmarks_shift_replace for exactly this reason). An edit
//                       that adds or removes a newline changes the ROW SET, which
//                       a shift cannot express, so that case drops the sort
//                       outright -- fail-closed, and unreachable from table view
//                       anyway since a cell edit cannot contain a newline.
//   doc_index_start,
//   apply_snapshot   -> table_sort_clear. Both replace the buffer wholesale (a
//                       reload, an encoding or line-ending change, fault recovery,
//                       undo/redo), after which no offset here describes anything.
//
// NOT a generation counter. The project notes rejected one for the edit anchor because
// it depends on the author of the sort remembering to bump it; the same argument
// applies to the sort's own validity, and the answer is the same -- hook the one
// procedure nothing can avoid.
TABLE_SORT_NONE :: -1

// The most data rows this will sort. Past it the click is REFUSED and the summary
// row says so (table_summary_text).
//
// Refusing is the point, and the alternative it rules out is the one this codebase
// keeps producing: sorting whatever happens to be sampled or visible and presenting
// it as "sorted" is the project notes Shape A -- a bounded scan reporting a
// confident wrong answer -- and there are seven instances of that shape on record.
// A partial sort is worse than no sort here because the reader cannot see that it
// is partial: the rows are in order, so it looks right.
//
// The right long-term answer is a background sort index, which is queued rather
// than built (the batch-18 plan's "out of scope").
//
// THE NUMBER IS SET FROM A MEASUREMENT, not from a round figure. The build is a
// single synchronous pass on the main thread, so the ceiling is a freeze budget:
// at 1,000,000 rows it measured **2,046 ms at -o:speed** (3,075 ms debug), and a
// two-second stall on a header click is not a slow feature, it is a hung window.
// Product principle 1 is "speed everywhere -- clicking, tabs, find, open:
// instant", and nothing about a click on a column header exempts it. 100,000 rows
// is the most that can be sorted without breaking the promise the product is sold
// on: still the slowest thing in the app by a wide margin, but recoverable rather
// than alarming. This was 1,000,000 for exactly as long as it took to measure it.
//
// THIS PARAGRAPH USED TO END "the cost is near-linear in rows, so 100,000 lands
// near 205 ms". That 205 was never measured -- it was the 2,046 ms release figure
// above divided by ten. Batch 19 measured the same quantity DIRECTLY at 100,000
// rows (tablesorttest's C6): 370-395 ms debug over seven runs, ~258 ms release
// converted at the x0.665 ratio the two figures above establish (~246-263 ms across
// the spread). So the single-key sort at the ceiling costs about a quarter more than
// this comment claimed. Trust the 258: it is a direct measurement of this build,
// where the 205 was an extrapolation across a factor of ten from a different
// fixture. The ceiling does not move on it -- 258 ms is the same side of
// "recoverable rather than alarming" as 205 was -- and neither does the argument.
// What moved is the evidence. TABLE_SORT_KEYS_MAX's last paragraph below calls this
// the comment-outran-the-evidence shape, and this is what it looks like.
//
// AT THE KEY CAP the same 100,000 rows cost more again -- TABLE_SORT_KEYS_MAX's
// comment carries the numbers, what took the cap from three to two, and what the
// measurement does and does not settle. The ceiling is unchanged by it: the bound
// is a row count for the reason the paragraph below gives, and the key count
// multiplies the constant rather than the shape.
//
// It is a row count, not a file size: the bound that matters is the memory the
// permutation costs and the time the single pass takes, neither of which cares
// how wide the rows are.
//
// Raising it is a decision about how long a freeze is acceptable, so raise it
// only with a fresh measurement -- and prefer building the background index,
// which removes the trade rather than repricing it.
TABLE_SORT_MAX :: 100_000
#assert(TABLE_SORT_MAX < int(max(i32)))

// The most keys a sort can carry. Batch 19's "first column selected wins":
// PRECEDENCE IS ARRAY ORDER, and array order is append order, so first-wins is a
// property of the data structure and not a rule anything has to enforce -- there is
// no separate priority field to keep in step with it.
//
// TWO, AND IT WAS THREE UNTIL IT WAS MEASURED. The original cap was a spec-given
// three: Excel's classic sort dialog offers three, and the summary row
// (table_summary_parts) has to stay a sentence a reader takes in rather than a list
// they scan. Neither of those is a timing argument, and the timing is now measured:
//
//   100,000 rows, same file, same run (tablesorttest's C6), DEBUG build:
//   1 key 382-395 ms; 3 keys 690-702 ms, about 1.8x. Three recorded runs gave
//   1.78-1.80x and an independent run during review gave 1.86x. Read it as "about
//   1.8": four runs on one machine cannot carry a range to two decimal places, and
//   the reason this says so is that the same comment first claimed "five runs" with
//   three written down -- which is the shape this file has now corrected three times
//   in one batch.
//
// Debug because build.bat release is -subsystem:windows and a headless mode cannot
// print from it at all. CONVERTED, NOT MEASURED, with the ratio TABLE_SORT_MAX's own
// comment establishes (3,075 ms debug to 2,046 ms release at 1,000,000 rows, x0.665):
// three keys land near 460 ms of release-build freeze against roughly 258 ms for one
// key on the same fixture. A measured ratio on one machine and a converted absolute
// -- do not quote the 460 as though it were a release measurement.
//
// the owner's decision, 2026-07-31: two. And the honest shape of that decision, because
// the number does not make it obvious --
//
//   THE COST IS A CONSTANT FACTOR, NOT A NEW SHAPE. The line is read once and every
//   key is cut from that one read, so k multiplies the field extraction and the
//   comparator's depth, not the number of passes: 3x the keys buys 1.8x the time.
//   That also makes the cap a WEAK LEVER, and the cap it landed on was measured too
//   -- at two keys C6 reads 550-564 ms debug against 370-377 ms for one key over
//   four runs, 1.47-1.52x, so about 370 ms of release freeze converted against about
//   250 ms. Two keys is most of the way to three. Dropping the cap did not buy a
//   fast sort; it declined to pay for a key nobody asked for. "Sort by department,
//   then by name" is the query people actually have.
//
// What the measurement does NOT settle is whether even ~370 ms is an acceptable
// freeze. Product principle 1 is "speed everywhere -- clicking, tabs, find, open:
// instant". If that answer is ever no, THIS constant is the variable --
// TABLE_SORT_MAX does not rise and a longer freeze is not accepted -- and past that,
// the real answer is the background sort index TABLE_SORT_MAX's comment names, which
// removes the trade rather than repricing it.
//
// CHANGING IT -- in either direction -- takes two things, not one: a fresh
// measurement at the new count, AND a decision about how the summary row reads with
// that many keys in it. Whoever changes it should record both. A cap moved on only
// one of them is exactly the comment-outran-the-evidence shape this one used to be.
TABLE_SORT_KEYS_MAX :: 2

// One column's part of the sort. TABLE_SORT_NONE is what an unset key's `col` is --
// Odin zero-inits `col` to 0, a valid column index, so a slot that has never been
// written must be told to say TABLE_SORT_NONE rather than be trusted to.
Sort_Key :: struct {
	col:     int,
	desc:    bool,
	// Decided over every row the sort orders, same argument as table_sort_build's
	// numeric detection below -- now per key because one key can be numeric while
	// another in the same sort is text.
	numeric: bool,
}

Table_Sort :: struct {
	// keys[0] is the primary; every key after it is a tie-breaker, in the order it
	// was added. nkeys is the count that's live -- entries at or past it are
	// leftover from a previous sort and must not be read (table_sort_key stops at
	// nkeys for exactly this reason).
	keys:    [TABLE_SORT_KEYS_MAX]Sort_Key,
	nkeys:   int, // 0 == unsorted
	offs:    [dynamic]int,
	perm:    [dynamic]i32,
	rank:    [dynamic]i32,
	// A click that was refused because the file has more than TABLE_SORT_MAX data
	// rows. Kept so the summary row can SAY so rather than leaving the click
	// looking broken -- a header that does nothing when pressed is exactly the
	// "palette dispatch that silently does nothing" shape this batch already fixed
	// once. Cleared by the next click and by table_sort_clear.
	refused: bool,
}

// Is `col` part of the live sort, and at what precedence? Linear over at most
// TABLE_SORT_KEYS_MAX -- a binary search over that many entries would be slower AND
// would imply the array is ordered by column, which it is not: it is ordered by
// PRECEDENCE, which is the whole point (see TABLE_SORT_KEYS_MAX above).
table_sort_key :: proc(doc: ^Document, col: int) -> (k: int, ok: bool) {
	if doc == nil {return 0, false}
	s := &doc.table_sort
	for i in 0 ..< s.nkeys {
		if s.keys[i].col == col {return i, true}
	}
	return 0, false
}

// Is a sort live on this document? The predicate every consumer branches on.
//
// `doc.table` is part of it deliberately. doc_scroll and doc_max_top ask this on
// EVERY document, including ones that have never been a table, and a permutation
// left behind by a view that has since been switched off must not steer the text
// view's scroll. It used to be called a belt on the grounds that table_sort_clear
// runs whenever the view is left -- which was not true of .Toggle_Table's own
// off-branch, the primary way to leave, so for a Ctrl+T'd document this term was
// the only thing holding. All three leave paths clear now (leave_table_view,
// .Toggle_Table, doc_view_apply) and it is a belt again, but it stays: the cost is
// one field compare and what it guards is the text view's scroll model.
//
// `s.nkeys > 0` is REDUNDANT against `len(s.perm) > 0` in the code as it stands
// today -- the two are in exact lockstep, because there are only two places `nkeys`
// is ever written. table_sort_clear sets it to 0 in the same breath it clears
// `perm`. table_sort_build sets it to the key count it just built -- 1 to
// TABLE_SORT_KEYS_MAX -- exactly once, at its last line, only after
// `perm` has already been resized to a non-empty length on the success path above
// it (every earlier return leaves `nkeys` untouched at whatever table_sort_clear
// left it). Nothing else assigns `nkeys`, so there is no state the current code can
// construct where the two disagree. The term is kept anyway, not because it guards
// a reachable state that `len(perm) > 0` misses, but because it names the actual
// invariant this predicate is about -- "is a sort live" -- rather than a proxy for
// it; `len(perm)` is a size that happens to correlate with liveness today, and
// reading through it would be one more thing a future change to `perm`'s lifecycle
// could quietly break without anything here saying so. Same spirit as the
// `doc.table` belt above: cheap, and it names its own reason rather than someone
// else's.
table_sorted :: #force_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.table && doc.table_sort.nkeys > 0 && len(doc.table_sort.perm) > 0
}

// Data rows the live VIEW covers -- the filter's row set when one is on, the
// sort's otherwise.
//
// The filter is asked first because it is the narrower answer: with both live,
// `view` is `perm` with the hidden rows removed, so it is the sort's order and the
// filter's membership at once.
table_sort_rows :: #force_inline proc(doc: ^Document) -> int {
	if table_filtered(doc) {return len(doc.table_filter.view)}
	return len(doc.table_sort.perm) if table_sorted(doc) else 0
}

// The FILE-ORDER data-row index at sorted position `pos` -- what the row-number
// gutter and the zebra's parity ride on (table_abs_rows). It is the permutation's
// own entry, so under a sort the absolute row index costs nothing at all and needs
// neither Line_Index nor a refusal path.
table_sort_perm_row :: proc(doc: ^Document, pos: int) -> (j: int, ok: bool) {
	if table_filtered(doc) {
		v := &doc.table_filter.view
		if pos < 0 || pos >= len(v) {return 0, false}
		return int(v[pos]), true
	}
	s := &doc.table_sort
	if pos < 0 || pos >= len(s.perm) {return 0, false}
	return int(s.perm[pos]), true
}

// The line offset at sorted position `pos`. The lookup the draw and the hit-test
// both resolve through table_row_start to reach.
table_sort_row_at :: proc(doc: ^Document, pos: int) -> (off: int, ok: bool) {
	s := &doc.table_sort
	// One indirection more when a filter is on, and nothing else changes: `view`
	// holds the same data-row indices `perm` does, minus the hidden ones.
	j, jok := table_sort_perm_row(doc, pos)
	if !jok {return 0, false}
	if j < 0 || j >= len(s.offs) {return 0, false}
	return s.offs[j], true
}

// The sorted position of the row whose line starts at `off` -- the direction the
// scroll model needs, since doc.top is written in file terms by six different
// routes and read here in sorted terms.
//
// Lower bound over `offs`, the same shape doc.odin's ckpt_at_or_below uses rather
// than a second idiom for the same job. An offset BETWEEN two row starts resolves
// to the row containing it, which is the forgiving answer and the right one: a
// find jump lands on a match's line start, but a session restore or a clamp can
// leave doc.top mid-line, and refusing there would blank the whole grid.
table_sort_pos :: proc(doc: ^Document, off: int) -> (pos: int, ok: bool) {
	s := &doc.table_sort
	filtered := table_filtered(doc)
	if len(s.offs) == 0 {return 0, false}
	if !filtered && len(s.rank) != len(s.offs) {return 0, false}
	lo, hi := 0, len(s.offs)
	for lo < hi {
		mid := (lo + hi) / 2
		if s.offs[mid] <= off {lo = mid + 1} else {hi = mid}
	}
	j := lo - 1
	if j < 0 {return 0, false}
	if !filtered {return int(s.rank[j]), true}
	// FILTERED: the row containing `off` may be HIDDEN, which the sort never had to
	// answer for. Walk forward to the next visible row rather than refusing -- the
	// same forgiveness this proc already extends to an offset landing mid-line, and
	// for the same reason: doc.top is written by six routes (a find jump, a session
	// restore, a clamp) and refusing here would blank the whole grid.
	f := &doc.table_filter
	if j < len(f.vrank) && f.vrank[j] >= 0 {return int(f.vrank[j]), true}
	for k := j + 1; k < len(f.vrank); k += 1 {
		if f.vrank[k] >= 0 {return int(f.vrank[k]), true}
	}
	// Everything from here down is hidden: park on the last visible row.
	if len(f.view) > 0 {return len(f.view) - 1, true}
	return 0, false
}

// Drop the sort. Idempotent, and safe on a zero-value Table_Sort (Odin's dynamic
// arrays delete cleanly when nil), which matters because doc_index_start calls it
// on documents that have never been a table.
//
// `offs` IS SHARED WITH THE FILTER, and this used to clear it regardless. A filter
// on an unsorted document resolves its rows through the same array
// (table_filter_open builds it for exactly that case), so clearing the sort under
// a live filter -- the third header click, Clear Sort, the summary row's clear,
// First Row Is Data -- left `view` indexing an empty array and the grid blank, with
// nothing editable, until the filter was reopened. Now the offsets stay while the
// filter does, and the filter is re-applied in FILE order (its `view` was the old
// permutation narrowed). Found tracing who rebuilds `offs` for T-03.
table_sort_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	sort_drop_keys(doc)
	if doc.table_filter.active {table_filter_apply(doc)}
}

// Drop the sort AND the filter, with no filter pass. For the paths that leave the
// view or replace the buffer -- leaving the grid, applying a view, an undo, a
// wholesale reload, a moved newline -- which all used to call table_sort_clear and
// then table_filter_clear. Since table_sort_clear re-applies a live filter, that
// pair paid one pass over up to TABLE_SORT_MAX rows for a view the very next line
// discarded; on an undo in a filtered grid, every time. The filter goes FIRST, so
// the sort clear finds nothing to re-apply and takes the row index with it.
// csvedittest counts table_filter_passes across every such path and wants zero.
table_view_reset :: proc(doc: ^Document) {
	if doc == nil {return}
	table_filter_clear(doc)
	table_sort_clear(doc)
}

// Filter passes run, for the tests: table_filter_apply bumps it once per pass that
// walks rows. Process-wide and never read by the product.
table_filter_passes: int

// The sort's own state, gone; `offs` kept exactly when the filter still owns it.
// table_sort_clear without the filter re-apply, for table_sort_build, which is
// about to rebuild both and must not pay a pass over every row to get there.
@(private = "file")
sort_drop_keys :: proc(doc: ^Document) {
	s := &doc.table_sort
	s.nkeys, s.refused = 0, false
	// A zeroed Sort_Key.col is 0, a valid column -- Odin's zero-is-init gives an
	// UNSET key the same shape as "sorted by column 0". nkeys already stops every
	// reader at the live prefix (table_sort_key, the build below), so this can't be
	// read as live, but leaving `col` at 0 would still be a slot lying about what it
	// is the moment anyone reads the array directly instead of through nkeys.
	for &k in s.keys {k.col = TABLE_SORT_NONE}
	if !doc.table_filter.active {clear(&s.offs)}
	clear(&s.perm)
	clear(&s.rank)
}

// ...and give the backing store back. doc_close only.
table_sort_free :: proc(doc: ^Document) {
	delete(doc.table_sort.offs)
	delete(doc.table_sort.perm)
	delete(doc.table_sort.rank)
}

// One row's value for ONE key, during the build only.
//
// `ks`/`kl` index the key arena rather than `key` being filled as the arena grows:
// a [dynamic]u8 REALLOCATES, and a string captured before a growth points into
// freed memory. Every key is spanned first and materialized in one pass once the
// arena has stopped moving. That bug is silent -- the comparator reads plausible
// garbage and produces a plausible ORDER -- and with TABLE_SORT_KEYS_MAX keys per
// row there are that many times as many chances to make it, so the shape is worth
// stating. It is also the one risk in this procedure that no small fixture can see
// from the outside: the arena is created with 64 KB of capacity and a five-row table
// never makes it move, so the sabotage that pins this rule has to run against the
// 100,000-row one (tablesorttest's C6).
@(private = "file")
Sort_Field :: struct {
	key:    string,
	num:    f64,
	ks, kl: i32,
	// Empty cells sort FIRST ascending and LAST descending -- they follow the
	// arrow, like a value -- which is why this is a field rather than falling out
	// of an empty key or a zero value.
	//
	// AMENDED 2026-08-01, the owner's decision from the v0.36.0 live pass: "it should be
	// at the top if sorting ascending". This comment used to argue for last in BOTH
	// directions, on the grounds that "no value" is not the smallest value and a
	// blank should never claim a position among real data. That argument answers a
	// question nobody asks of a spreadsheet: a reader who sorts ascending and finds
	// the blanks at the bottom reads it as the sort being wrong, not as the blanks
	// being principled. Following the direction is what every tool they have used
	// does, and it costs nothing this file needs.
	//
	// WHAT THE FLAG IS STILL FOR, and it is the half of the old argument that was
	// always the real one: an empty cell must not be COMPARED as a value. A text
	// key would sort "" before every letter by byte order, which happens to agree
	// with the new rule ascending and disagrees with nothing anyone would notice --
	// but a NUMERIC key would parse an empty cell as 0.0 and drop it into the middle
	// of the real data, presenting a blank as a zero, which is a wrong number rather
	// than a missing one. The flag keeps blanks out of both comparisons and puts
	// them at one end by fiat; only which end has changed.
	empty:  bool,
}

// One row's sort keys, during the build only. `f[i]` belongs to key i, so the
// comparator's precedence walk is an index walk and there is no second ordering to
// keep in step with the key vector's.
@(private = "file")
Sort_Item :: struct {
	f:   [TABLE_SORT_KEYS_MAX]Sort_Field,
	row: i32,
}

// The key metadata the comparator needs, passed through slice.sort_by_with_data's
// user_data rather than sitting at file scope. A global read by a comparator is
// invisible state that outlives the call that set it, and this file already carries
// one hard-won lesson (Sort_Field's arena, just above) about state that is valid
// only inside one procedure.
@(private = "file")
Sort_Ctx :: struct {
	keys:  [TABLE_SORT_KEYS_MAX]Sort_Key,
	nkeys: int,
}

// Keys in PRECEDENCE order; the first that separates two rows decides.
//
// EMPTY IS PER KEY AND FOLLOWS THAT KEY'S OWN DIRECTION -- first ascending, last
// descending -- for the reason Sort_Field.empty gives. Per key means per key: with
// a descending primary and an ascending tie-breaker, the primary's blanks go last
// and the tie-breaker's blanks go first, because each key is answering about its
// own column and its own arrow.
//
// Two rows both blank on a key are still not ordered by it at all -- they fall
// through to the next key rather than returning, because "both have no value here"
// says nothing about which comes first, and stopping there would leave the
// remaining keys unread for exactly the rows a tie-breaker exists to separate.
//
// The final tie-break is the row's FILE position, ascending, in every direction, so
// the order is total and does not depend on slice.sort_by_with_data's stability --
// which this file cannot see.
@(private = "file")
sort_less_keys :: proc(a, b: Sort_Item, user_data: rawptr) -> bool {
	ctx := (^Sort_Ctx)(user_data)
	for i in 0 ..< ctx.nkeys {
		k := ctx.keys[i]
		af, bf := a.f[i], b.f[i]
		// The blank goes to whichever end this key's arrow points away from: `a`
		// wins when it is the blank one and the key ascends, loses when it is the
		// blank one and the key descends. Reads off k.desc rather than off the
		// value comparison below, because there is no value to compare.
		if af.empty != bf.empty {return af.empty != k.desc}
		if af.empty {continue} // both empty on this key: fall through to the next
		if k.numeric {
			if af.num != bf.num {return af.num > bf.num if k.desc else af.num < bf.num}
		} else {
			if af.key != bf.key {return af.key > bf.key if k.desc else af.key < bf.key}
		}
	}
	return a.row < b.row
}

// --- the column filter -----------------------------------------------------
//
// *"would also be nice to filter columns, and have a dropdown list of all items
// in the column to filter like powerbi/excel has."*. The
// multi-column sort half of that request shipped as v0.36.0; this is the rest.
//
// `view` IS THE WHOLE TRICK. It is the sort's `perm` with the hidden rows removed
// -- data-row indices in DISPLAY order -- so every consumer that already resolves
// a visible row through table_sort_row_at keeps working by reading one more
// indirection, and the filter composes with the sort for free rather than being a
// second row model beside it. With no sort it is the same array built from file
// order, which is what lets a filter exist without one.
//
// THE RISK THIS CARRIES is the one the sort carried: table_row_start is what the
// cell editor resolves a byte range through, and a filter changes which data row a
// visible row index means. table_edit_line_intact -- which compares the edited
// line's own BYTES, captured at edit start -- is the backstop, and the test that
// drives an edit across a filter change is the one that matters in this file.
Table_Filter :: struct {
	// IS A FILTER LIVE. An explicit flag rather than a sentinel in `col`, because
	// Odin's zero value for an int is 0 and 0 IS A VALID COLUMN -- so a fresh
	// document read as "filtered by column 0", built a view over every row, and
	// every consumer of the row set then went through the filter's path instead of
	// the sort's. Sort_Key.col records this exact trap for the exact same reason
	// and pays for it with an explicit TABLE_SORT_NONE reset; a bool costs nothing
	// and cannot be got wrong.
	active:  bool,
	col:     int,
	// Distinct values in ASCENDING order -- see filter_sort_values, which is the
	// only thing that ever orders them. Owned.
	//
	// This used to be FIRST-SEEN order, on the argument that "the list is a picture
	// of the column, and sorting it hides whether the data is grouped". The owner
	// overruled it from live use (2026-08-02): a picture of the column is not what
	// anyone is doing with a 536-row checkbox list, they are looking for one name in
	// it. The argument was not wrong about what first-seen order shows; it was wrong
	// about what the list is for.
	values:  [dynamic]string,
	on:      [dynamic]bool, // parallel to `values`
	// value -> its slot in `values`/`on`. The keys BORROW the clones `values` owns,
	// so this holds no memory of its own and must be cleared before they are freed.
	//
	// It is what paid for removing the value cap. BOTH scans over `values` were
	// linear: the distinct collection in table_filter_open, which is O(rows x
	// values), and -- worse, because it runs on every checkbox click rather than
	// once per open -- keep() in table_filter_apply. At the old 512-value ceiling
	// both were 512-deep and invisible; without a ceiling they are quadratic against
	// TABLE_SORT_MAX and are exactly what would have made the removal untenable. The
	// cap was never buying headroom, it was buying an escape from these two loops.
	index:   map[string]int,
	view:    [dynamic]i32, // data-row indices, display order
	vrank:   [dynamic]i32, // data row -> display position, -1 when hidden
	// The column had more rows than TABLE_SORT_MAX, so the distinct list was
	// refused. Kept so the summary row can say so -- the same reason
	// Table_Sort.refused exists, and the same limit, because a partial list of
	// distinct values reads as complete once you are scrolling it.
	refused: bool,
	// EXACT-VALUE CONDITIONS ON OTHER COLUMNS, ANDed with the checkbox set above.
	// Filter to This Value (the grid cell's menu) on a column OTHER than `col`
	// adds one here rather than replacing the filter -- the owner's rule for that
	// row: "a second use on another column adds that filter". `col`, `values` and
	// `on` stay the one column the dropdown edits; a pin is not editable there, so
	// it has no checkbox list of its own to fall out of step with. Cleared by
	// table_filter_clear with everything else (Clear Filter removes it), and
	// re-applied by table_undo after its re-derive. `val` is owned.
	pins:    [dynamic]Table_Pin,
}

Table_Pin :: struct {
	col: int,
	val: string,
}

// One field of one line as the filter reads it: the unquoted value, trimmed.
// THE one key expression, shared by the distinct-value scan, the per-row keep and
// Filter to This Value -- so the value a cell's menu names is, by construction, a
// value the checkbox list holds.
@(private = "file")
table_filter_key :: proc(line: string, delim: u8, col: int, key: []u8) -> string {
	return strings.trim_space(csv_field_into(line, delim, col, key))
}

// Is a filter live on this document? Same shape as table_sorted, including the
// doc.table term and for the same reason: a filter left behind by a view that has
// been switched off must not steer the text view's row model.
table_filtered :: #force_inline proc(doc: ^Document) -> bool {
	return doc != nil && doc.table && doc.table_filter.active
}

// Does this document resolve visible rows through an INDEX (offs + view/perm)
// rather than by walking lines? True for a sort, a filter, or both.
//
// One predicate, because table_row_start branches on it and so does every producer
// below -- and a filter that narrowed the row set while table_row_start still
// walked lines would resolve a visible row to a hidden one, which is the cell
// editor writing to a row the user cannot see.
table_indexed :: #force_inline proc(doc: ^Document) -> bool {
	return table_sorted(doc) || table_filtered(doc)
}

// Drop the filter. Idempotent, and safe on a zero value.
table_filter_clear :: proc(doc: ^Document) {
	if doc == nil {return}
	f := &doc.table_filter
	f.active, f.col, f.refused = false, TABLE_SORT_NONE, false
	for p in f.pins {delete(p.val)}
	clear(&f.pins)
	// The map FIRST: its keys point into the clones the next line frees, so any
	// order that leaves entries alive past the delete leaves the map holding
	// dangling keys. Nothing reads it in between today; the ordering is written
	// down so that stays true by construction rather than by luck.
	clear(&f.index)
	for v in f.values {delete(v)}
	clear(&f.values)
	clear(&f.on)
	clear(&f.view)
	clear(&f.vrank)
	// ...and the row index, when the filter was its only owner. Left behind it was
	// harmless only by luck: table_sort_shift stops maintaining `offs` once neither
	// owner is live, so it went stale on the next edit while still non-empty.
	if doc.table_sort.nkeys == 0 {clear(&doc.table_sort.offs)}
}

// Release everything the filter OWNS, for doc_close.
//
// The counterpart table_sort_free sat beside without one. `offs`, `perm` and
// `rank` were freed when a document closed and the filter's clones, ticks, view,
// rank and map were not -- a leak bounded at 512 small strings per closed table
// document while the value cap existed, and bounded only by TABLE_SORT_MAX once it
// did not. Found while removing the cap, which is why it is fixed here rather than
// filed: this batch is what made it matter.
//
// delete(), not clear(): doc_close is the end of the document's life, so the
// backing storage goes too. table_filter_clear is the one that has to leave the
// arrays reusable.
table_filter_free :: proc(doc: ^Document) {
	f := &doc.table_filter
	for v in f.values {delete(v)}
	delete(f.values)
	delete(f.on)
	delete(f.view)
	delete(f.vrank)
	delete(f.index)
	for p in f.pins {delete(p.val)}
	delete(f.pins)
}

// Collect the DISTINCT values of `col`, in first-seen order, and start with all of
// them selected.
//
// BOUNDED AND REFUSING, exactly as table_sort_build is and at the same limit. A
// distinct list is a whole-file scan by definition -- there is no viewport-bounded
// version of "what values does this column contain" -- so it hits the same wall
// the sort hit, and gives the same answer: past TABLE_SORT_MAX rows it refuses and
// says so. A truncated list is worse than none, because it reads as complete the
// moment you start scrolling it.
//
// It also rebuilds `offs`, because a filter needs the row index whether or not a
// sort exists -- table_sort_build is the only other thing that fills it, and a
// filter on an unsorted document would otherwise have no row index at all.
//
// `hidden` re-applies a selection by VALUE -- table_undo's re-derivation over the
// restored bytes. Unticked after filter_sort_values has fixed the order, so no
// tick ever exists across that reorder, and before the one apply pass.
//
// A COLUMN NO ROW HAS is refused, with `gone` set. Every row then reads "" there,
// so the filter would offer one checkbox standing for nothing -- and if that value
// was unticked when table_undo re-derives a filter over a restored file that lost
// the column, every row is hidden and the grid comes up empty with no reason
// given. A header click cannot ask for such a column; an undo can.
table_filter_open :: proc(doc: ^Document, col: int, hidden: []string = nil, gone: ^bool = nil) -> bool {
	if gone != nil {gone^ = false}
	if doc == nil || col < 0 {return false}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	table_filter_clear(doc)
	f := &doc.table_filter

	if n, exact := table_row_count(doc); exact && n > TABLE_SORT_MAX {
		f.col, f.refused = col, true
		return false
	}
	first, fok := table_first_data_row(doc)
	if !fok {return false}
	delim := doc.table_delim if doc.table_delim != 0 else ','

	// offs is rebuilt here rather than reused: a sort may not exist, and one that
	// does was built against the same bytes, so re-walking costs one pass and
	// removes a "was it built?" question from every caller.
	clear(&doc.table_sort.offs)
	buf: [RENDER_LINE_CAP]u8
	key: [RENDER_LINE_CAP]u8
	has_col := false
	p := first
	for {
		if p >= doc.pt.length {break}
		if len(doc.table_sort.offs) >= TABLE_SORT_MAX {
			table_filter_clear(doc)
			f.col, f.refused = col, true
			return false
		}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		append(&doc.table_sort.offs, p)
		// table_filter_key's expression, with the has-the-field answer kept: the
		// same csv_field_into_ok walk, trimmed the same way, in one pass.
		raw, has := csv_field_into_ok(string(buf[:n]), delim, col, key[:])
		if has {has_col = true}
		t := strings.trim_space(raw)
		// One map probe, where this used to be a linear walk of the distinct set
		// under a 512-value cap that existed to bound the resulting quadratic. Every
		// distinct value in a filterable file now gets a checkbox -- see the batch
		// note below for why there is no ceiling of its own left.
		if _, seen := f.index[t]; !seen {
			// THE CLONE IS THE KEY, never `t`. `t` spans `key`, the stack buffer this
			// loop overwrites on the very next row, so a map keyed on it would be
			// keyed on bytes that mean something else one iteration later -- and the
			// symptom is not a crash but a distinct list with phantom duplicates and
			// misses, which reads as the filter simply not working.
			v := strings.clone(t)
			f.index[v] = len(f.values)
			append(&f.values, v)
			append(&f.on, true) // everything ticked: you untick what you don't want
		}
		if end >= doc.pt.length {break}
		p = end + 1
	}
	if base.pt_faulted(&doc.pt) || len(doc.table_sort.offs) == 0 {
		table_filter_clear(doc)
		return false
	}
	if !has_col {
		table_filter_clear(doc)
		if gone != nil {gone^ = true}
		return false
	}
	// BEFORE `active`, and that ordering is load-bearing -- see filter_sort_values.
	filter_sort_values(f)
	for h in hidden {if i, ok := f.index[h]; ok {f.on[i] = false}}
	f.col, f.active = col, true
	table_filter_apply(doc)
	return true
}

// THERE IS NO CAP ON THE DISTINCT SET, and `TABLE_FILTER_VALUES_MAX` (512) is gone
// rather than raised. The owner, live use on a 1,000-row CSV, 2026-08-02: *"when you
// filter, and deselect all it shows rows still"*. Its First Name column holds 536
// distinct values; collection stopped at 512, and keep() below deliberately KEPT
// every value the list never saw -- so the 27 rows carrying the 513th value onward
// could not be hidden by any combination of checkboxes, including none of them.
// Because values are collected in first-seen order the survivors were always the
// file's tail (rows 925-1000 in his file), which is why it read as the grid
// failing to filter below a certain row rather than as a membership bug.
//
// The ceiling that remains is the one that was always doing the real work:
// TABLE_SORT_MAX refuses to filter a file over 100,000 rows at all, and a file of
// 100,000 rows has at most 100,000 distinct values. There is no unbounded case to
// defend against, and the search box is what makes a long list usable -- a
// deliberate choice against PowerBI's "load more" paging, which would have
// reintroduced this exact defect (a value with no checkbox) as a design feature
// and made (Select All) ambiguous about which values it meant. See
// the design notes the design.
//
// Both linear scans this removal exposed are now map probes; `Table_Filter.index`
// carries that argument in full.

// Rebuild `view` and `vrank` from the current selection.
//
// DISPLAY ORDER COMES FROM THE SORT when there is one: the filter walks `perm` and
// keeps what passes, so composition is "narrow the sorted list" rather than a
// second ordering. Without a sort it walks file order. That is the whole of
// "filter then sort", and it is why there is no third row model.
table_filter_apply :: proc(doc: ^Document) {
	if doc == nil {return}
	f := &doc.table_filter
	s := &doc.table_sort
	clear(&f.view)
	resize(&f.vrank, len(s.offs))
	for i in 0 ..< len(f.vrank) {f.vrank[i] = -1}
	if !f.active {return}
	table_filter_passes += 1

	delim := doc.table_delim if doc.table_delim != 0 else ','
	buf: [RENDER_LINE_CAP]u8
	key: [RENDER_LINE_CAP]u8
	keep :: proc(f: ^Table_Filter, val: string) -> bool {
		if i, ok := f.index[val]; ok {return f.on[i]}
		// A VALUE THE LIST NEVER SAW is kept. This branch used to be the value
		// cap's escape hatch and reached on ordinary files, which is what made
		// rows past the 512th distinct value unhideable; with the cap gone the
		// distinct set covers every row the scan saw, so getting here now means
		// the document's BYTES CHANGED between the open and this apply.
		//
		// It still fails OPEN, and for a sharper reason than before: showing a row
		// nobody ticked is a visible surprise the user can clear, and hiding one
		// nobody was offered a checkbox for is data disappearing with no control
		// that brings it back. This procedure feeds `view`, which table_row_start
		// resolves visible rows through and the cell editor writes through -- the
		// direction that errs toward showing too much is the only safe one here.
		return true
	}
	add :: proc(doc: ^Document, f: ^Table_Filter, row: int, delim: u8, buf, key: []u8) {
		off := f_off(doc, row)
		if off < 0 {return}
		end := base.pt_line_end_cap(&doc.pt, off, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, off, buf[:min(end - off, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		t := table_filter_key(string(buf[:n]), delim, f.col, key)
		if !keep(f, t) {return}
		// Each pin is one more exact-value condition, ANDed. `key` is reused: `t`
		// is not read past the keep above.
		for p in f.pins {
			if table_filter_key(string(buf[:n]), delim, p.col, key) != p.val {return}
		}
		f.vrank[row] = i32(len(f.view))
		append(&f.view, i32(row))
	}
	if table_sorted(doc) {
		for r in s.perm {add(doc, f, int(r), delim, buf[:], key[:])}
	} else {
		for r in 0 ..< len(s.offs) {add(doc, f, r, delim, buf[:], key[:])}
	}
}

// Filter column `col` to exactly the value the row starting at `line` has there
// -- the grid cell menu's Filter to This Value. Through the column filter's own
// machinery and its one key expression (table_filter_key), so the value is one
// the checkbox list holds and the dropdown shows the result as ticks:
//
//   - no filter live: open one on `col` (table_filter_open, the header's path)
//     and tick only this value;
//   - the live filter IS on `col`: re-tick to only this value;
//   - the live filter is on ANOTHER column: ADD this value as a pin (an exact
//     condition ANDed in), replacing an earlier pin on the same column.
//
// false when nothing was applied: the file is past TABLE_SORT_MAX (refused, as
// the header's Filter… is), the column is in no row, or the row's value is not
// one the scan saw (the bytes changed since the menu opened -- the caller's
// target check makes that unreachable from the menu).
table_filter_to_value :: proc(doc: ^Document, col, line: int) -> bool {
	if doc == nil || !doc.table || col < 0 || line < 0 || line >= doc.pt.length {return false}
	delim := doc.table_delim if doc.table_delim != 0 else ','
	buf: [RENDER_LINE_CAP]u8
	key: [RENDER_LINE_CAP]u8
	end := base.pt_line_end_cap(&doc.pt, line, RENDER_LINE_CAP)
	n := base.pt_read(&doc.pt, line, buf[:min(end - line, len(buf))])
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	val := strings.clone(table_filter_key(string(buf[:n]), delim, col, key[:]), context.temp_allocator)
	f := &doc.table_filter
	if table_filtered(doc) && f.col != col {
		for &p in f.pins {
			if p.col != col {continue}
			delete(p.val)
			p.val = strings.clone(val)
			table_filter_apply(doc)
			return true
		}
		append(&f.pins, Table_Pin{col = col, val = strings.clone(val)})
		table_filter_apply(doc)
		return true
	}
	if !table_filtered(doc) && !table_filter_open(doc, col) {return false}
	i, ok := f.index[val]
	if !ok {return false}
	for k in 0 ..< len(f.on) {f.on[k] = k == i}
	table_filter_apply(doc)
	return true
}

// Put the distinct values in ASCENDING order, and rebuild `index` and `on` over
// the new positions. *"i think the names/numbers in the modal should be
// alphabetical/numerical ascending"* (the owner, live use, 2026-08-02).
//
// TYPE-AWARE, FROM THE SORT'S OWN EVIDENCE. A column is numeric iff every
// non-empty distinct value satisfies table_is_number -- the same predicate
// table_sort_build settles each of its keys with, deliberately, so the filter and
// the sort cannot come to disagree about which column is a number column. Byte
// order would put `10` before `2`, which in a column of numbers is not a different
// opinion about ordering, it is wrong.
//
// BLANKS LAST, unconditionally. An empty cell is the ABSENCE of a value rather
// than a small one, so it belongs at neither end of the data's own range; Excel
// puts it last and so does this. Note this is deliberately NOT the sort's
// empty-follows-the-arrow rule (see Sort_Field) -- that rule exists because a sort
// has a direction to follow, and this list has none to follow.
//
// CALLED EXACTLY ONCE, from table_filter_open, BEFORE `f.active` is set and
// therefore before any tick can exist. That ordering is the whole of why
// reordering these arrays is safe: Menu_Item.payload is an index into
// `values`/`on`, so a reorder performed after a tick existed would silently
// re-point every checkbox in the dropdown at a different value -- ticking `Alvin`
// and hiding `Andrew`. The other half of the same guarantee lives in commands.odin:
// reopening a column that is already filtered deliberately does NOT rescan, so a
// live selection never reaches this procedure. Either of those two facts changing
// alone breaks the other, which is why both are written down in both places.
@(private = "file")
filter_sort_values :: proc(f: ^Table_Filter) {
	// Numeric only if EVERY non-empty value is a number: one "N/A" among the
	// distinct values makes the column text, exactly as one non-numeric cell
	// settles a sort key as text. The empty string is excluded from the evidence
	// because it is pinned last either way and would otherwise veto every numeric
	// column that has a blank cell in it.
	numeric, nonempty := true, 0
	for v in f.values {
		if v == "" {continue}
		nonempty += 1
		if !table_is_number(v) {numeric = false;break}
	}
	numeric = numeric && nonempty > 0

	// rawptr, not ^bool: slice.sort_by_with_data's comparator takes the payload
	// untyped, the same shape sort_less_keys above already uses for its Sort_Ctx.
	less :: proc(a, b: string, user_data: rawptr) -> bool {
		numeric := (^bool)(user_data)
		// Blanks last, settled before anything else looks at the bytes. Both blank
		// yields false in each direction, which is what keeps the order TOTAL.
		if a == "" || b == "" {return b == "" && a != ""}
		if numeric^ {
			sa, sb: [64]u8
			na, nb := sort_number(a, &sa), sort_number(b, &sb)
			if na != nb {return na < nb}
			// Equal as numbers, distinct as text -- `1.0` against `1.00`, or `1,000`
			// against `1000`. They are separate checkbox rows and must still have an
			// order, so this falls through to the byte compare rather than declaring
			// them equal and leaving their positions to the partitioning.
		}
		// Case-insensitive, with a case-SENSITIVE tiebreak. Without the tiebreak
		// "ABC" and "abc" are mutually not-less, their relative order is whatever
		// slice.sort_by_with_data's partitioning happens to produce, and the list
		// reshuffles between two opens of the same column for no reason the reader
		// can see.
		lower :: proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}
		n := min(len(a), len(b))
		for i in 0 ..< n {
			ca, cb := lower(a[i]), lower(b[i])
			if ca != cb {return ca < cb}
		}
		if len(a) != len(b) {return len(a) < len(b)}
		return a < b
	}
	slice.sort_by_with_data(f.values[:], less, &numeric)

	// `index` and `on` are REBUILT over the new positions rather than permuted
	// alongside the sort. Every value is ticked at this point -- table_filter_open
	// appends `true` with each one and nothing has had a chance to change that yet
	// -- so re-establishing that invariant here is both correct and cheaper than
	// carrying a permutation, and it means this procedure states the postcondition
	// instead of depending on a caller to have maintained it.
	clear(&f.index)
	resize(&f.on, len(f.values))
	for v, i in f.values {
		f.index[v] = i
		f.on[i] = true
	}
}

@(private = "file")
f_off :: proc(doc: ^Document, row: int) -> int {
	if row < 0 || row >= len(doc.table_sort.offs) {return -1}
	return doc.table_sort.offs[row]
}

// Parse a cell that table_is_number has already accepted. Group separators are
// stripped first because strconv does not know about them and table_is_number
// does -- the two have to agree about what a number is, and this is the seam
// between them.
@(private = "file")
sort_number :: proc(s: string, scratch: ^[64]u8) -> f64 {
	n := 0
	for i in 0 ..< len(s) {
		if s[i] == ',' {continue}
		if n >= len(scratch) {break}
		scratch[n] = s[i]
		n += 1
	}
	v, _ := strconv.parse_f64(string(scratch[:n]))
	return v
}

// Build the permutation for `keys` -- 1..TABLE_SORT_KEYS_MAX columns in PRECEDENCE
// order, keys[0] first. Returns false and leaves the document unsorted when it
// refuses; `refused` distinguishes "too large" from "there is nothing to sort".
//
// Each key's `numeric` is IGNORED on the way in and SETTLED here, over the rows this
// sort orders. A caller cannot know a column's type -- the only place that evidence
// exists is the pass below -- so accepting the caller's guess would be an input this
// procedure has to distrust anyway. The settled vector is what lands in s.keys.
//
// ONE BOUNDED PASS over the data rows, on the main thread, because a sort the user
// asked for by clicking has to be there when they look up. Still one pass at the key
// cap: the line is read once and every key's field is cut from that one read, so
// the row count -- not the key count -- is what the ceiling has to bound. The bound
// is TABLE_SORT_MAX rows, checked as the rows are counted rather than afterwards, so
// a 12M-row file pays for 100,000 rows of scanning and then stops -- not for twelve
// million followed by a refusal.
//
// EACH COLUMN'S TYPE IS DECIDED HERE, over the rows being sorted, and NOT read from
// doc.table_align. That is the difference between a bounded scan that knows its own
// bound and one that does not. table_compute_widths decides alignment from the
// first TABLE_SAMPLE (500) rows, which is the right scope for a cosmetic
// right-align: being wrong costs a column drawn against the wrong edge. Sorting a
// column numerically because its first 500 cells were numbers, when row 900 holds
// "N/A", would put that row wherever 0.0 happens to fall and present it as sorted.
// The evidence for a NUMERIC sort has to cover every row the sort orders, so it is
// gathered from every row the sort orders -- and per key, because one key can be
// numeric while another in the same sort is text.
//
// Dates deliberately sort as BYTES, not as a third key type. An ISO date sorts
// correctly as text, which is most of what the design's date detection matches; the
// d/m/Y masks do not sort correctly under any byte order, and parsing them would
// need a calendar this file explicitly refuses to grow (see table_is_date). Text
// is the honest answer for a shape whose ordering is not knowable from the shape.
table_sort_build :: proc(doc: ^Document, keys: []Sort_Key) -> bool {
	if doc == nil {return false}
	// The caller's vector is copied out BEFORE table_sort_clear runs, and the order
	// is load-bearing: `keys` is allowed to alias s.keys -- a caller cycling the live
	// sort holds the current vector and hands back a modified one -- and the clear
	// rewrites every `col` in that array to TABLE_SORT_NONE. Reading `keys` afterwards
	// would read the reset, not the request.
	//
	// Trailing slots get TABLE_SORT_NONE rather than Odin's zero: 0 is a valid column
	// index, and kv is written into s.keys wholesale on success, so a zeroed tail
	// would undo exactly the reset table_sort_clear performs (see its comment).
	kv: [TABLE_SORT_KEYS_MAX]Sort_Key
	for &k in kv {k.col = TABLE_SORT_NONE}
	nk := len(keys)
	usable := nk > 0 && nk <= TABLE_SORT_KEYS_MAX
	if usable {
		for i in 0 ..< nk {
			// `numeric` is dropped on the floor here, not copied: it is settled below.
			if keys[i].col < 0 {usable = false;break}
			kv[i] = {keys[i].col, keys[i].desc, false}
		}
	}
	s := &doc.table_sort
	// Cleared before the first refusal rather than after the last, so that every
	// `return false` below -- including the two the caller can provoke with a bad
	// vector -- leaves the document genuinely unsorted rather than half-sorted.
	//
	// sort_drop_keys rather than table_sort_clear: under a live filter the latter
	// re-applies it, a pass over every row this build is about to repeat. Each
	// refusal below goes through table_sort_clear instead, so a refused sort still
	// leaves a live filter showing its rows in file order.
	sort_drop_keys(doc)
	if !usable {table_sort_clear(doc);return false}
	first, fok := table_first_data_row(doc)
	if !fok {table_sort_clear(doc);return false}
	// Refuse before scanning when the row count is already SETTLED and over the
	// ceiling. Without this every click on a 12M-row file pays for a full
	// TABLE_SORT_MAX-row pass -- 285 ms in a debug build, which tablegridtest's
	// sort_ceiling subcase prints ("sort cost: ... ms for ... rows") -- to arrive
	// at the same refusal, so the header would cost a visible hitch on every press
	// and never do anything. Only on an EXACT count: a partial one is smaller than
	// the truth
	// by construction, so refusing off it would refuse files that fit.
	if n, exact := table_row_count(doc); exact && n > TABLE_SORT_MAX {
		table_sort_clear(doc)
		s.refused = true
		return false
	}
	delim := doc.table_delim if doc.table_delim != 0 else ','

	// The row offsets are built into their own array and swapped in only on
	// success. `s.offs` may belong to a live filter (see table_sort_clear), and a
	// refusal part-way through the scan must hand it back whole rather than half
	// rebuilt.
	noffs := make([dynamic]int, 0, 1024)

	// The key bytes, and one item per row. Heap, with explicit frees, rather than
	// the frame's temp allocator: at the ceiling this is tens of megabytes and the
	// temp arena would keep the high-water mark for the process's life, while a
	// sort's scratch is wanted for exactly the length of this procedure.
	arena := make([dynamic]u8, 0, 64 * 1024)
	defer delete(arena)
	items := make([dynamic]Sort_Item, 0, 1024)
	defer delete(items)

	// Two line-sized buffers rather than one, and the second is not a convenience:
	// the key has to be extracted somewhere, and every alternative was worse. A
	// SMALLER key buffer would truncate a long field and hand back a confident wrong
	// ORDER -- the project notes Shape A with the key rather than the scan
	// truncated -- and a field cannot exceed the line, which RENDER_LINE_CAP already
	// bounds. 16 KB on the stack of a procedure the input phase calls once per click.
	//
	// ONE key buffer, reused by every key, NOT one per key. A
	// [TABLE_SORT_KEYS_MAX][RENDER_LINE_CAP]u8 is 16 KB of its own at today's cap of 2,
	// and it would REPLACE the 8 KB `key` below rather than sit beside it, so the extra
	// cost is 8 KB and it grows by another RENDER_LINE_CAP (8 KB) per key the cap ever
	// gains. This line used to say "24 KB more", which was the whole array at a cap of
	// three rather than the difference it costs. On a stack frame
	// that test_mode_dispatch already enters deep, and `blocktest` has hit a real
	// STATUS_STACK_OVERFLOW twice in this tree from exactly that kind of growth. Reuse
	// is safe because each field is appended to the arena immediately, before the next
	// extraction overwrites the buffer.
	buf: [RENDER_LINE_CAP]u8
	key: [RENDER_LINE_CAP]u8
	p := first
	// Per key, because the numeric decision is per key. num_all[i] starts true and
	// only ever falls: one non-numeric cell anywhere in the sorted rows settles that
	// key as text.
	num_all: [TABLE_SORT_KEYS_MAX]bool
	nonempty: [TABLE_SORT_KEYS_MAX]int
	for i in 0 ..< nk {num_all[i] = true}
	for {
		// The file's TERMINATOR is not a row. A file ending in '\n' leaves a
		// zero-length line after the last real one (table_is_row_start). Sorting it in
		// would move a blank into the middle of the data, where it reads as a hole in
		// the file rather than as the end of it -- so the sorted row set is the file's
		// data rows and nothing else, the same set the unsorted walk now steps.
		if !table_is_row_start(doc, p) {break}
		if len(items) >= TABLE_SORT_MAX {
			delete(noffs)
			table_sort_clear(doc)
			s.refused = true
			return false
		}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		// ONE line read, k fields cut from it -- the reason the key count does not
		// multiply the pass. Each field is spanned into the arena and appended before
		// the next extraction, because `key` is the same buffer every time round.
		line := string(buf[:n])
		it := Sort_Item {
			row = i32(len(items)),
		}
		for i in 0 ..< nk {
			t := strings.trim_space(csv_field_into(line, delim, kv[i].col, key[:]))
			it.f[i] = {ks = i32(len(arena)), kl = i32(len(t)), empty = len(t) == 0}
			append(&arena, ..transmute([]u8)t)
			if !it.f[i].empty {
				nonempty[i] += 1
				if !table_is_number(t) {num_all[i] = false}
			}
		}
		append(&items, it)
		append(&noffs, p)
		if end >= doc.pt.length {break}
		p = end + 1
	}
	// A short read (a file source whose file changed underneath it)
	// zero-fills what it could not read and says so on the piece tree, so the keys
	// above may describe bytes the file no longer has. Refusing is the same
	// fail-closed answer doc_line_no_at gives for the same event -- an order derived
	// from zeroes is not a partial answer, it is a wrong one.
	if base.pt_faulted(&doc.pt) || len(items) == 0 {
		delete(noffs)
		table_sort_clear(doc)
		return false
	}
	// Past the last refusal: the new offsets replace the old. The filter, if one is
	// live, is re-applied against them at the end of this procedure.
	delete(s.offs)
	s.offs = noffs
	// The arena has stopped growing: materialize every key now, never before.
	//
	// SABOTAGED AND WATCHED TO FAIL, because this rule's violation is invisible at any
	// fixture small enough to read: moving these two lines up into the row loop took
	// tablesorttest's 100,000-row case from a pinned order to an ACCESS VIOLATION
	// (0xC0000005) mid-sort, and every case before it still passed unchanged. By then
	// the arena has grown past its 64 KB capacity many times over, so most keys point
	// into blocks that have been freed. At that size the heap gives the read back a
	// fault; at a size where it does not, the same bug is a plausible wrong order that
	// nothing in the output would flag.
	for &it in items {
		for i in 0 ..< nk {it.f[i].key = string(arena[it.f[i].ks:it.f[i].ks + it.f[i].kl])}
	}
	// Each key's type settles against ITS OWN accumulators. A key that is numeric in
	// this sort tells the next key nothing, which is why these are not one flag.
	for i in 0 ..< nk {kv[i].numeric = nonempty[i] > 0 && num_all[i]}
	scratch: [64]u8
	for &it in items {
		for i in 0 ..< nk {
			if kv[i].numeric && !it.f[i].empty {it.f[i].num = sort_number(it.f[i].key, &scratch)}
		}
	}
	// One comparator for every direction and every key count: the four it replaced
	// were four copies of the same empty-last and file-order rules, and a fifth would
	// have been a fifth chance for them to drift apart.
	ctx := Sort_Ctx {
		keys  = kv,
		nkeys = nk,
	}
	slice.sort_by_with_data(items[:], sort_less_keys, &ctx)
	resize(&s.perm, len(items))
	resize(&s.rank, len(items))
	for it, pos in items {
		s.perm[pos] = it.row
		s.rank[it.row] = i32(pos)
	}
	// The SETTLED vector lands, and only now -- after the last refusal, in the same
	// place `s.keys[0]` used to be written -- so that `nkeys > 0` and a non-empty
	// `perm` become true together and table_sorted cannot see a half-built sort.
	s.keys = kv
	s.nkeys = nk
	// A LIVE FILTER IS RE-APPLIED against the order just built. `view` is `perm`
	// with the hidden rows removed, so a re-sort that left it alone would leave the
	// grid showing the right rows in the OLD order -- and `offs` was rebuilt above,
	// so `vrank` would be indexing a different array than the one it was made for.
	//
	// Here rather than in each of table_sort_set/add/drop/cycle: this is the one
	// place `perm` is produced, and four call sites is four chances to miss the
	// fifth -- the argument this file has already made twice.
	if doc.table_filter.active {table_filter_apply(doc)}
	return true
}

// Is there room for `col` in the live sort? Already-a-key columns are always
// "yes" -- changing a key's direction costs no slot, only appending a NEW one
// does -- so this is not simply `nkeys < TABLE_SORT_KEYS_MAX`. The one predicate
// table_sort_add, table_sort_toggle and the header menu's enabled state (Task 5)
// all branch on, so the cap has exactly one definition rather than three that
// could drift apart.
//
// table_sort_toggle and the menu (menu.odin's can_then_by and its "Then by" row)
// both pre-check membership with table_sort_key before ever calling this, so the
// already-a-key branch below never fires from them. table_sort_add is the one
// caller that calls this unconditionally, key or not -- its own direction-flip
// path (col already live, only `desc` changing) is what keeps that branch
// reachable and exercised by tablesorttest rather than untested dead code.
table_sort_can_add :: proc(doc: ^Document, col: int) -> bool {
	if doc == nil {return false}
	if _, ok := table_sort_key(doc, col); ok {return true}
	return doc.table_sort.nkeys < TABLE_SORT_KEYS_MAX
}

// Replace the live sort with exactly this one key, discarding whatever else was
// live. Where table_sort_add composes onto the existing vector, this is for a
// caller that means "this column and only this column" regardless of what came
// before -- table_sort_cycle below, and Task 5's header-menu "Sort Ascending" /
// "Sort Descending" rows, which name a single column and a single direction and
// have no reason to inherit a tie-breaker the menu never mentioned.
//
// THE OPEN CELL EDIT IS COMMITTED FIRST, and this is the project notes' "keystrokes are
// dropped on a reorder" turned from an inherited constraint into a decision.
// Committing here happens while the anchor is still intact -- nothing has moved
// yet, so table_edit_line_intact passes and the value lands on the row the user
// typed it into. The drop path in table_edit_commit survives as the fail-closed
// guard for a reorder this code did not initiate; it is no longer what happens when
// a user types into a cell and then clicks a header, which was the case that made
// the constraint worth deciding. table_sort_add, table_sort_drop and
// table_sort_toggle below commit the same way, for the same reason: a Ctrl+click
// that reorders while a cell edit is open would drop the keystrokes exactly as a
// plain click would. table_sort_cycle below reaches this commit by delegating to
// this procedure for its ascending/descending transitions; the commit call at the
// top of table_sort_cycle itself is only needed for the branch that does NOT
// delegate here (its own descending -> clear).
//
// The scroll goes to the TOP of the new order rather than trying to keep the row
// that was under the pointer. Following a row through a re-sort sounds friendlier
// and is not: the row the reader is looking for after sorting by Name is at the
// name they are looking for, which is at the top or found by scrolling, while
// "keep row 4,113 on screen" leaves them somewhere arbitrary in an order they have
// not seen yet. It also guarantees doc.top is an offset the permutation contains,
// which table_sort_pos then never has to be forgiving about. table_sort_add and
// table_sort_drop below apply the same rule to every reorder they make, including
// a drop that merely shortens the vector.
//
// AND SO DOES CLEARING, as of 2026-08-01 (live pass the design, table_sort_first_row
// below). This comment used to argue the opposite -- that the two paths which
// clear the sort entirely, table_sort_cycle's descending -> clear branch and
// table_sort_drop's last key, should leave doc.top alone because it "is already a
// real byte offset in the file's own order". It is a real offset. It is the offset
// of whichever row happened to be sitting at the TOP OF THE SORTED ORDER at the
// moment of the clear, and in the file's own order that row is nowhere in
// particular: "on cycling through sorts, it will take you to the bottom of the
// table on reset sometimes, others it'll be the middle" (the owner, live use,
// v0.36.0). Being a valid offset was never the property that mattered; being a
// PREDICTABLE one is. Every transition in this section now lands on the first data
// row of the order it just produced, and for a clear that order is the file's.
// Put the view on the first data row of whatever order is live RIGHT NOW -- the
// permutation's row 0 under a sort, the file's own first data row without one.
//
// ONE producer for "scroll to the top", asked after the sort state has already
// been written, so no caller has to know which of the two it just produced. That
// is what the clear paths got wrong: they were the only transitions with no call
// like this, on the reasoning that an unsorted document has no permutation to be
// an offset into -- true, and not the question. The question is which row the
// reader ends up looking at, and every other transition answers it the same way.
table_sort_scroll_top :: proc(doc: ^Document) {
	if doc == nil {return}
	off, ok := table_sort_row_at(doc, 0)
	if !ok {off, ok = table_first_data_row(doc)}
	if !ok {return}
	doc.top = off
	// The current cell stays in its column and goes along to the top: left behind, the
	// next key would throw the view to wherever its row is in the new order.
	doc.table_cur.owed = false
	if c, cok := table_cur(doc); cok && !c.head && (doc.cursor > 0 || doc.table_headerless) {table_cur_put(doc, {p = off, col = c.col})}
	// A header-only file has no data row to land on; doc.top stays where it is,
	// which for such a file is already the only place it can be.
}

table_sort_set :: proc(doc: ^Document, col: int, desc: bool) {
	if doc == nil || col < 0 {return}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	doc.table_cur.resume = false
	kv := [1]Sort_Key{{col = col, desc = desc}}
	if !table_sort_build(doc, kv[:]) {return}
	table_sort_scroll_top(doc)
}

// A click on the sorted column's header. The design's cycle: ascending, then descending,
// then back to the file's own order -- so the gesture that turned the sort on is
// the gesture that turns it off, and there is no second control to find. Always a
// SINGLE key, replacing whatever was live -- table_sort_toggle below is the
// gesture that composes a tie-breaker onto an existing sort instead of replacing
// it.
//
// The ascending and descending transitions delegate to table_sort_set above,
// whose own comment carries the argument for why the open cell edit is committed
// first and why the scroll lands on the top of the new order rather than
// following a row. The commit call directly below runs unconditionally -- ahead
// of the branch below it -- because it is the only commit on the path that clears
// the sort instead of delegating to table_sort_set; on the other path it is a
// harmless repeat of the commit table_sort_set performs itself.
table_sort_cycle :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	// table_sort_key already stops at nkeys, so a zero-value Document (keys[0].col
	// == 0, Odin's zero-is-initialization, which the project rules says not to fight)
	// cannot read as "column 0 already sorted" the way a raw `s.keys[0].col == col`
	// compare could. table_sorted is still composed in rather than dropped: its
	// other two terms, doc.table and len(perm) > 0, are not things table_sort_key
	// checks, and this is the gesture that has to tell "sorted, click again" from
	// "not sorted, first click" apart correctly for every one of them.
	//
	// Reads `s.keys[k].desc`, not `s.keys[0]`. A plain click can now land on a
	// column that is a Ctrl+click tie-breaker rather than the primary -- Task 3 is
	// what made a multi-key sort reachable at all -- and keys[0] would then read a
	// DIFFERENT column's direction to decide this one's next state.
	s := &doc.table_sort
	k, is_key := table_sort_key(doc, col)
	live := table_sorted(doc) && is_key
	if live && s.keys[k].desc {
		table_sort_clear(doc) // descending -> the file's own order
		table_sort_scroll_top(doc) // ...and its first row, like every other transition
		return
	}
	table_sort_set(doc, col, live) // ascending -> descending; anything else -> ascending
}

// Append `col` to the live sort, or -- if it is already a key -- change ITS
// direction and leave every key's precedence exactly where it was.
//
// REMOVE-AND-RE-APPEND WAS THE TRAP this task's brief carried in from Task 2's
// review: precedence is array order, first-wins by construction
// (TABLE_SORT_KEYS_MAX's comment), so popping an existing key out and pushing it
// back on at the end would silently demote a primary key to a tie-breaker on
// every direction flip, with nothing on screen saying it happened. Composing the
// next vector with the key rewritten AT ITS OWN INDEX is what keeps precedence
// where the user put it.
//
// THE CAP IS CHECKED HERE, before table_sort_build ever sees the vector -- by
// CALLING table_sort_can_add, not by re-deriving its answer inline. This
// procedure used to compare `nk` to TABLE_SORT_KEYS_MAX itself, which gave the
// cap two definitions rather than table_sort_can_add's one -- exactly the drift
// its comment claimed could not happen. table_sort_build clears the live sort
// before it validates (documented on table_sort_build's own comment, and pinned
// there by Task 2's tests), so refusing here, before table_sort_build is ever
// called, is what keeps an oversized request from erasing every key already live
// just to learn it should have been refused.
table_sort_add :: proc(doc: ^Document, col: int, desc: bool) {
	if doc == nil || col < 0 {return}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	if !table_sort_can_add(doc, col) {return} // full and not already a key: refused, live sort untouched
	s := &doc.table_sort
	kv: [TABLE_SORT_KEYS_MAX]Sort_Key
	nk := s.nkeys
	for i in 0 ..< nk {kv[i] = s.keys[i]}
	if k, ok := table_sort_key(doc, col); ok {
		kv[k].desc = desc // in place -- k, its precedence, does not move
	} else {
		kv[nk] = {col = col, desc = desc} // room guaranteed by table_sort_can_add above
		nk += 1
	}
	if !table_sort_build(doc, kv[:nk]) {return}
	table_sort_scroll_top(doc)
}

// Remove `col`'s key and rebuild with what is left, preserving the relative
// precedence of every other live key -- the loop below copies them in their
// existing order, skipping only the dropped one.
//
// Removing the LAST key rebuilds from an empty slice, which is table_sort_build's
// own "nothing to sort" refusal (`usable := nk > 0 ...` on its first lines) -- the
// same clear-and-stay-unsorted outcome table_sort_clear performs, reached without
// a separate branch for it here. That build call returns false, so the
// scroll-to-top below does not run for it either, matching table_sort_cycle's own
// descending-to-clear branch: doc.top is left alone because there is no
// permutation left for it to be an offset into.
table_sort_drop :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	s := &doc.table_sort
	k, ok := table_sort_key(doc, col)
	if !ok {return} // not a key -- nothing to drop
	kv: [TABLE_SORT_KEYS_MAX]Sort_Key
	nk := 0
	for i in 0 ..< s.nkeys {
		if i == k {continue}
		kv[nk] = s.keys[i]
		nk += 1
	}
	// The build's result is deliberately not branched on. nk == 0 -- the last key
	// was just dropped -- is table_sort_build's own "nothing to sort" refusal, and
	// the row-cap refusal reaches here too; both leave the document UNSORTED rather
	// than unchanged, because the build clears before it validates. So all three
	// outcomes have the same answer for the scroll, and table_sort_scroll_top reads
	// the state that was actually produced rather than being told which one it was.
	table_sort_build(doc, kv[:nk])
	table_sort_scroll_top(doc)
}

// Ctrl+click: the three-state cycle PER KEY that composes onto a live sort
// instead of replacing it -- table_sort_cycle's job -- because "sort by
// department, then by name" (TABLE_SORT_KEYS_MAX's comment) needs a gesture that
// adds a tie-breaker without disturbing the key already there.
//
// NOT A KEY -> append ascending, through table_sort_add -- but only when
// table_sort_can_add says there is room. At the cap this does nothing at all,
// silently, and the two live keys and their order are exactly what they were:
// the trap this task's brief named by name, delegating the cap check to
// table_sort_build here would clear the live sort just to learn it should have
// stayed clear. ASCENDING -> DESCENDING flips in place through table_sort_add,
// which is what keeps a Ctrl+click on the primary key from demoting it
// (table_sort_add's own comment carries that argument). DESCENDING -> REMOVED
// drops just this key through table_sort_drop; removing the last live key leaves
// the document unsorted.
table_sort_toggle :: proc(doc: ^Document, col: int) {
	if doc == nil || col < 0 {return}
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	k, is_key := table_sort_key(doc, col)
	switch {
	case !is_key:
		if table_sort_can_add(doc, col) {table_sort_add(doc, col, false)}
	case !doc.table_sort.keys[k].desc:
		table_sort_add(doc, col, true)
	case:
		table_sort_drop(doc, col)
	}
}

// --- keeping the ORDER true across a cell edit -----------------------------
//
// table_sort_shift, below, keeps the permutation's OFFSETS describing the bytes
// they were built from. It cannot keep the ORDER true, and nothing did until
// 2026-08-01: a commit changes a cell's value, and a row's position in the sort is
// a function of that value, so editing a sorted column left the row sitting where
// its OLD value had put it -- "I'm sorting alphabetically, I swap G to F, it
// doesn't update the sort so that the row is moved up" (the owner, live pass v0.36.0
// the design).
//
// ONE ROW MOVES; THE FILE IS NOT RE-SCANNED. table_sort_build costs a full pass
// over every sorted row -- ~250 ms at the 100,000-row ceiling, ~360 ms with two
// keys (live pass the design) -- and paying that on every Enter would make editing a large
// sorted CSV unusable. Repositioning one row is a binary search over the
// permutation, about seventeen line reads at that ceiling, plus two array moves.
//
// THE COMPARATOR IS NOT RESTATED HERE. The search calls sort_less_keys -- the same
// procedure slice.sort_by_with_data calls -- with a Sort_Ctx built from the live
// key vector, so "where does this row go now" is answered by the thing that
// decided where every other row went. A comparison written out again in this
// section would be the fifth copy of the empty-and-direction rules that
// sort_less_keys' own comment exists to prevent.

// One row's sort fields, read from the LIVE buffer at `off`.
//
// KEY STRINGS COME FROM THE FRAME'S TEMP ALLOCATOR rather than from a growing
// arena, and that is not a convenience. table_sort_build materializes every key
// only after its arena has stopped growing, because a [dynamic]u8 that reallocs
// leaves every earlier key pointing into a freed block -- moving those two lines
// up into its row loop turned the 100,000-row case into an ACCESS VIOLATION while
// every smaller fixture still passed. A binary search reads one row at a time and
// compares it immediately, so a shared arena would meet that hazard on every
// probe. Temp allocations do not move, and a whole search is a few dozen short
// strings inside one frame.
//
// `numeric` is READ from the live key vector, never re-decided. Whether a column
// sorts as numbers was settled over every sorted row when the sort was built
// (table_sort_build's own comment on why that scope is the only honest one), and
// one row cannot re-settle it. table_sort_reposition refuses the edit that would
// invalidate that decision rather than quietly sorting against a stale one.
@(private = "file")
sort_item_read :: proc(doc: ^Document, off: int, row: i32, keys: []Sort_Key, delim: u8, buf, key: []u8) -> (it: Sort_Item, ok: bool) {
	if off < 0 || off >= doc.pt.length {return {}, false}
	end := base.pt_line_end_cap(&doc.pt, off, RENDER_LINE_CAP)
	n := base.pt_read(&doc.pt, off, buf[:min(end - off, len(buf))])
	if n < 0 {return {}, false}
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	line := string(buf[:n])
	it.row = row
	scratch: [64]u8
	for k, i in keys {
		t := strings.trim_space(csv_field_into(line, delim, k.col, key))
		it.f[i].empty = len(t) == 0
		// Cloned out before the next field's extraction overwrites `key`, which is
		// one buffer reused by every key exactly as the build reuses its own.
		it.f[i].key = strings.clone(t, context.temp_allocator)
		if k.numeric && !it.f[i].empty {it.f[i].num = sort_number(it.f[i].key, &scratch)}
	}
	return it, true
}

// Move the row whose line starts at `off` to the position its CURRENT value gives
// it. Returns false when it will not do that safely, and the caller is expected to
// fall back to a full rebuild rather than to leave the order stale.
//
// It refuses in three cases, and only the third is interesting:
//
//   - no live sort, or the three parallel arrays disagree about their length.
//   - `off` is not a row start, or a line read fails. Both mean this procedure was
//     handed something that is not the row the caller thinks it edited.
//   - THE EDIT INVALIDATED THE KEY'S TYPE. A numeric key whose new value is
//     neither empty nor a number cannot be placed: sort_number would give it 0.0
//     and drop it into the middle of the real data, presenting a typo as a number,
//     which is exactly the failure Sort_Field.empty exists to prevent for blanks.
//     The column is no longer numeric and only a rebuild can decide that, because
//     the decision is over every sorted row and this procedure reads one.
//
// The reverse -- a text column whose last non-number was just edited away, which
// would make it numeric -- is NOT detected, and cannot be by reading one row. The
// order stays valid under the type it was built with; the next explicit sort
// re-decides it. Said plainly here because the asymmetry is deliberate: getting it
// wrong in that direction costs a text sort of numbers, and getting it wrong in
// the other direction costs a wrong number.
table_sort_reposition :: proc(doc: ^Document, off: int) -> bool {
	if !table_sorted(doc) {return false}
	s := &doc.table_sort
	if len(s.perm) != len(s.offs) || len(s.rank) != len(s.offs) {return false}

	// The edited row's own data-row index, from its line start. `offs` is ascending
	// and a commit cannot move the line it wrote into (table_sort_shift leaves an
	// offset EQUAL to the edit's start alone, and a field's start is never before
	// its line's), so this is an EXACT lookup rather than table_sort_pos' forgiving
	// one: an offset that is not a row start is a caller error, not a scroll.
	j := -1
	{
		lo, hi := 0, len(s.offs)
		for lo < hi {
			mid := (lo + hi) / 2
			if s.offs[mid] < off {lo = mid + 1} else {hi = mid}
		}
		if lo < len(s.offs) && s.offs[lo] == off {j = lo}
	}
	if j < 0 {return false}

	delim := doc.table_delim if doc.table_delim != 0 else ','
	keys := s.keys[:s.nkeys]
	// One pair of line-sized scratch buffers for the whole search, from temp rather
	// than the stack: two RENDER_LINE_CAP arrays is 16 KB, and this runs from the
	// input phase on a frame whose callers are already deep. Reused by every probe,
	// which is safe precisely because sort_item_read clones its keys out.
	buf := make([]u8, RENDER_LINE_CAP, context.temp_allocator)
	key := make([]u8, RENDER_LINE_CAP, context.temp_allocator)

	edited, eok := sort_item_read(doc, off, i32(j), keys, delim, buf, key)
	if !eok {return false}
	for k, i in keys {
		if k.numeric && !edited.f[i].empty && !table_is_number(edited.f[i].key) {return false}
	}

	old := int(s.rank[j])
	if old < 0 || old >= len(s.perm) || int(s.perm[old]) != j {return false}
	ordered_remove(&s.perm, old)

	// LOWER BOUND over what is left: the first position whose row does not sort
	// BEFORE the edited one. sort_less_keys ends on a file-order tie-break over
	// distinct row indices, so the order it defines is total and this bound is a
	// single exact position rather than a range.
	ctx := Sort_Ctx {
		keys  = s.keys,
		nkeys = s.nkeys,
	}
	lo, hi := 0, len(s.perm)
	for lo < hi {
		mid := (lo + hi) / 2
		r := int(s.perm[mid])
		probe, pok := sort_item_read(doc, s.offs[r], i32(r), keys, delim, buf, key)
		if !pok {
			inject_at(&s.perm, old, i32(j)) // put it back exactly where it was
			return false
		}
		if sort_less_keys(probe, edited, &ctx) {lo = mid + 1} else {hi = mid}
	}
	inject_at(&s.perm, lo, i32(j))

	// `rank` is rebuilt whole rather than over the moved span. Every position
	// between the two ends shifted by one, so the span is O(n) in the worst case
	// anyway, and a full pass cannot leave one stale entry the way an off-by-one on
	// the bounds could -- and a stale rank is what table_sort_pos reads to decide
	// which row the scroll is on.
	for r, pos in s.perm {s.rank[int(r)] = i32(pos)}
	return true
}

// Keep the offsets describing the bytes they were built from, across an edit of
// [at, at+n) with `text`. Called from pt_edit_replace, BEFORE the mutation, beside
// ckpt_repair and bookmarks_shift_replace for the same reason all three are there:
// it is the one procedure every buffer write passes through.
//
// A NEWLINE ON EITHER SIDE DROPS THE SORT. A row start is the byte after a '\n', so
// removing a newline destroys a row and inserting one creates a row -- either
// changes the row SET, which a shift over a fixed-length array cannot express, and
// a permutation with a stale row count resolves visible rows to lines that are no
// longer there. Dropping is the fail-closed answer and it costs nothing in
// practice: the only buffer write table view has is table_edit_commit's
// single-field splice, and a cell's value can never contain a newline (table_edit_rune
// refuses every rune below 32 and csv_serialize only ever wraps what is there).
//
// Otherwise every offset strictly after `at` moves by len(text) - n. An offset
// EQUAL to `at` does not: an insert at a line's first byte pushes that line's old
// bytes right, and the line still begins where it began. Same rule, same reason, as
// ckpt_repair's `offset <= at` case.
// Do the bytes about to be removed contain a newline? Read from the LIVE buffer,
// which is why table_sort_shift has to run before the mutation. doc.odin's own
// count_newlines is file-private there and this needs a predicate rather than a
// count, so it is stated here; 512-byte chunks for the same reason
// table_edit_line_intact uses them (nothing on the frame loop's stack that a
// RENDER_LINE_CAP buffer would put there). A SHORT read is treated as "yes":
// having failed to see the bytes, the only safe conclusion is the one that drops
// the sort.
@(private = "file")
sort_range_has_newline :: proc(doc: ^Document, at, n: int) -> bool {
	buf: [512]u8
	off := 0
	for off < n {
		c := min(len(buf), n - off)
		got := base.pt_read(&doc.pt, at + off, buf[:c])
		for b in buf[:got] {if b == '\n' {return true}}
		if got != c {return true}
		off += c
	}
	return false
}

// NOT gated on doc.table, and that is a decision rather than an omission. The
// whole-branch review found this pass running per keystroke in the plain text
// editor for any document that had once been in the grid, and the tempting fix
// was a `!doc.table` early return. It would be the wrong one: this procedure's
// job is to keep `offs` describing the bytes it was built from, and skipping it
// while the grid is off would leave a permutation that resolves visible rows to
// lines that have moved -- and the next Ctrl+T would commit a cell edit onto one
// of them. That is the data-loss failure this whole block exists to prevent,
// traded for a saved pass. table_sorted gates the VIEW on doc.table; this gates
// the DATA, and the data has to stay honest for exactly as long as it exists. The
// real fix was to stop it existing: every leave path clears the sort now, so
// there is nothing here to shift.
table_sort_shift :: proc(doc: ^Document, at, n: int, text: []u8) {
	s := &doc.table_sort
	// `offs` has TWO owners, the sort and the filter (table_filter_open builds it
	// for an unsorted document, because a filter needs a row index either way), so
	// the guard asks whether either is live -- not `nkeys == 0` alone. It used to,
	// and a filter with no sort then kept its offsets through every cell edit: one
	// length-changing commit left each row below it starting mid-line, the grid
	// drew a fragment row and lost its last one, and the next edit landed in the
	// middle of a real line.
	if (s.nkeys == 0 && !doc.table_filter.active) || len(s.offs) == 0 {return}
	// A moved newline drops both through table_view_reset, which does not re-apply
	// the filter first: this runs BEFORE the mutation, so a re-apply here would be a
	// pass over every row of the old bytes, thrown away one line later.
	for b in text {
		if b == '\n' {table_view_reset(doc);return}
	}
	if n > 0 && sort_range_has_newline(doc, at, n) {table_view_reset(doc);return}
	d := len(text) - n
	if d == 0 {return}
	// The everyday case first, for the same reason ckpt_repair takes it first: an
	// edit past the last row moves nothing, and a tailing log would otherwise pay a
	// full pass per append.
	if s.offs[len(s.offs) - 1] <= at {return}
	for &o in s.offs {
		if o > at {o += d}
	}
}

// --- the sorted grid's scroll model ---------------------------------------
//
// doc.top is a BYTE OFFSET in every mode, sorted or not (see this block's opening
// comment for why that is the invariant worth paying for). What changes under a
// sort is what "the next row" means, so these four are the sorted answers to the
// four questions the scroll model asks, and each has exactly one call site in
// doc.odin / main.odin. They return `ok = false` when there is no sort, which is
// what makes each of those call sites a single guarded line rather than a branch.

// Highest sorted position that still fills the screen.
@(private = "file")
sort_max_pos :: #force_inline proc(doc: ^Document, rows: int) -> int {
	return max(0, table_sort_rows(doc) + table_extra_rows(doc) - max(1, rows))
}

// Put doc.top back on a row the permutation contains, and inside the scrollable
// range. ONE GUARD, once per frame, from main.odin's update phase beside
// table_edit_hold -- the same argument that put that one there rather than a
// commit in each of seven scroll handlers.
//
// The four helpers above cover the routes that move doc.top BY ROWS. They do not
// cover the routes that write it as a plain byte offset without any idea a grid is
// on screen: doc_ensure_cursor_visible (which is how Ctrl+Home reaches doc.top --
// it sets the cursor to 0 and the view follows), a find jump, a session restore,
// and any clamp. Branching inside each of those would be four more places to miss
// the fifth, and the failure is not cosmetic: doc.top between two rows leaves
// table_sort_pos naming the row that CONTAINS it, so the whole screen would be one
// row out and a cell edit would commit there.
//
// Ctrl+Home comes out CORRECT rather than merely safe, and by construction:
// doc.top = 0 is below every row offset, table_sort_pos finds no checkpoint at or
// below it and refuses, and the refusal lands on sorted position 0 -- which is
// exactly what "go to the top" means in a sorted view. Ctrl+End does not: it puts
// doc.top near the end of the FILE, whose sorted position is wherever the file's
// last row happens to have gone. It is clamped into range here and it is a known
// gap, recorded rather than papered over.
table_sort_snap :: proc(doc: ^Document, rows: int) {
	if !table_indexed(doc) {return}
	pos, ok := table_sort_pos(doc, doc.top)
	if !ok {pos = 0}
	if off, ok2 := table_sort_row_at(doc, clamp(pos, 0, sort_max_pos(doc, rows))); ok2 {doc.top = off}
}

// The wheel and the page keys: move by `delta` SORTED rows.
table_sort_scroll :: proc(doc: ^Document, delta, rows: int) -> bool {
	if !table_indexed(doc) {return false}
	pos, pok := table_sort_pos(doc, doc.top)
	if !pok {pos = 0}
	if off, ok := table_sort_row_at(doc, clamp(pos + delta, 0, sort_max_pos(doc, rows))); ok {doc.top = off}
	return true
}

// Ctrl+End, and the clamp every other scroll ends with.
table_sort_max_top :: proc(doc: ^Document, rows: int) -> (off: int, ok: bool) {
	if !table_indexed(doc) {return 0, false}
	return table_sort_row_at(doc, sort_max_pos(doc, rows))
}

// The scrollbar drag's inverse. ROW-proportional rather than the editor's
// byte-proportional, and that is not a compromise: under a permutation the bytes
// are in no order at all, so a byte fraction names nothing a reader could aim at.
table_sort_scroll_frac :: proc(doc: ^Document, frac: f32, rows: int) -> bool {
	if !table_indexed(doc) {return false}
	mx := sort_max_pos(doc, rows)
	if off, ok := table_sort_row_at(doc, clamp(int(frac * f32(mx) + 0.5), 0, mx)); ok {doc.top = off}
	return true
}

// ...and the forward direction, for the thumb. `frac` positions it, `size` is the
// visible fraction of the row count. Must stay the exact inverse of the proc above
// -- vscrollbar_geo's comment records what a mismatched pair costs (the document
// creeping while the thumb is held perfectly still).
table_sort_thumb :: proc(doc: ^Document, rows: int) -> (frac, size: f32, ok: bool) {
	if !table_indexed(doc) {return 0, 0, false}
	n := table_sort_rows(doc)
	mx := sort_max_pos(doc, rows)
	pos, pok := table_sort_pos(doc, doc.top)
	if !pok {pos = 0}
	return f32(pos) / f32(max(1, mx)), f32(max(1, rows)) / f32(max(1, n)), true
}

// The header's fields: line 0, always, whatever doc.top is. That last clause IS
// the sticky-header rule, stated as a procedure so it can be asserted rather than
// only looked at -- the band drew "the first line if it happens to be on screen"
// before, which is a different function of the same inputs and looks identical
// until the view is scrolled.
table_header_fields :: proc(doc: ^Document, allocator := context.temp_allocator) -> []string {
	if doc == nil || doc.pt.length == 0 {return nil}
	// No header row: the band still exists -- it carries the sort, the resize edges
	// and the column menu -- but it is labeled positionally rather than from a line
	// of the file, because that line is data and is being drawn as row 1.
	if doc.table_headerless {
		out := make([]string, max(0, doc.table_cols), allocator)
		for i in 0 ..< len(out) {out[i] = table_col_label(doc, i, allocator)}
		return out
	}
	delim := doc.table_delim if doc.table_delim != 0 else ','
	buf: [RENDER_LINE_CAP]u8
	e0 := base.pt_line_end_cap(&doc.pt, 0, RENDER_LINE_CAP)
	n := base.pt_read(&doc.pt, 0, buf[:min(e0, len(buf))])
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	return csv_fields(strings.clone(string(buf[:n]), allocator), delim, allocator)
}

// Does this row disagree with the header about how many fields a row has?
//
// "Malformed rows are marked, not hidden. A row with the wrong field count
// gets a 2px warning bar on its left edge and stays in place. Silently dropping
// data in a data viewer is the worst possible failure."
//
// The reference is the HEADER's field count, not len(doc.table_widths). Those two
// are different numbers and the difference is the whole reason this takes an
// argument rather than reading the widths: table_compute_widths takes the MAXIMUM
// column index over its whole 500-row sample, so one row with an extra comma adds
// a column to the grid that the header does not have. Judged against the widths,
// every well-formed row in that file would be "missing" the phantom column and the
// entire table would be striped with warnings -- the mark would name the majority
// and stay silent about the one row that is actually wrong.
//
// AND THIS MUST AGREE WITH THE DRAW'S MISSING-FIELD SKIP BY CONSTRUCTION, which is
// the property to hold onto rather than the two rules separately. The draw skips a
// cell when `col.c >= len(row.fields)` (a MISSING field -- distinct from an EMPTY
// one, which gets TABLE_EMPTY_CELL's dash). Take any skipped cell whose column the
// header has, i.e. col.c < ncols: then len(row.fields) <= col.c < ncols, so
// nfields != ncols and the row is marked. So *every row with a hole inside the
// header's columns carries the bar*, with no second rule to keep in step. A skip at
// col.c >= ncols is a column the header never declared -- it exists only because
// some OTHER row had extra fields, and the rows lacking it are the well-formed
// ones. tablegridtest asserts the implication by enumerating columns rather than by
// re-deriving this expression.
//
// ncols == 0 (an empty document, or a header line that would not read) marks
// nothing: with no header there is nothing to disagree with, and marking every row
// on screen would be a confident answer from no evidence.
table_row_malformed :: #force_inline proc(nfields, ncols: int) -> bool {
	return ncols > 0 && nfields != ncols
}

// --- the grid's horizontal geometry: ONE producer ------------------------

// A visible column's cell rectangle. `x` is the LEFT EDGE of the cell (the band
// the zebra and the edit highlight fill), `w` its full width including both
// paddings; the text inside starts at table_cell_text_x and is clipped to
// `cells`.
Table_Col :: struct {
	c:     int, // column index into doc.table_widths
	x, w:  f32,
	// The width the cell is LAID OUT at, in cells. Equal to doc.table_widths[c]
	// now that the leftover distribution is gone (see table_cols_layout), and
	// still carried here rather than read back out of doc.table_widths by each
	// consumer: `w` and this are two views of one number, and every consumer that
	// truncates, clips or nudges asks the LAYOUT rather than the sample, so a
	// future change to how a column's width is chosen reaches all of them at once.
	// That is not hypothetical -- while the distribution existed, a consumer
	// reading the sample inside a widened rectangle clipped short of where the
	// draw put its glyphs, and this field is what fixed it.
	cells: int,
	align: Table_Align,
}

// The furthest right anything in this view may be DRAWN: the window minus the
// vertical scrollbar. Not where the table ends -- that is table_content_right,
// and conflating the two is what left the bands running into empty space.
table_right :: #force_inline proc(width: f32) -> f32 {return width - SCROLLBAR_W}

// The width the horizontal scroll actually pans: everything between the sticky
// row-number gutter and the grid's right edge.
//
// The gutter is EXCLUDED because it does not scroll. It carries the row's
// identity rather than its content (table_gutter_w), so it stays put while the
// cells slide under it, and a pannable width that included it would let the last
// column stop 56px short of the right edge at full scroll.
table_view_w :: #force_inline proc(width: f32) -> f32 {
	return max(0, table_right(width) - table_gutter_w())
}

// One column's laid-out width in pixels: its cells plus the design's padding on both
// sides. THE definition, so table_cols_layout (which places the columns) and
// table_content_w (which measures all of them for the scroll range) cannot come
// to disagree about how wide a column is -- the scroll range would then either
// refuse to reach the last column or pan past the end of the table.
table_col_w :: #force_inline proc(cells: int, char_w: f32) -> f32 {
	return f32(cells) * char_w + TABLE_CELL_PAD_X * 2
}

// Every column's width added up -- the full extent of the pannable axis.
//
// A SUM, and it has to be: table_cols_layout only knows about the columns that
// are on screen, so it cannot answer "how much is there in total". That is the
// one thing the layout is not the producer of, and the two are kept honest by
// both going through table_col_w rather than by both spelling out the same
// expression.
table_content_w :: proc(doc: ^Document, char_w: f32) -> f32 {
	w := f32(0)
	for cells in doc.table_widths {w += table_col_w(cells, char_w)}
	return w
}

// The furthest right the grid may be panned, in PIXELS. Zero when the whole
// table fits, which is also what makes the h-scrollbar hide itself
// (hscrollbar_geo refuses on max <= 0).
//
// Rounded UP (the +0.5 is a round-to-nearest on a value that is then used as an
// inclusive bound) so that full scroll puts the last column's right edge AT the
// grid's right edge rather than a fraction of a pixel short of it -- char_w is
// fractional, so a truncated bound leaves a sliver of the last column
// permanently unreachable.
table_max_scroll_x :: proc(doc: ^Document, char_w, width: f32) -> int {
	over := table_content_w(doc, char_w) - table_view_w(width)
	if over <= 0 {return 0}
	return int(over + 0.5)
}

// The grid's horizontal scroll offset, clamped. One expression, because the
// draw, all three hit-tests and the horizontal scrollbar need the same answer
// and doc.table_hscroll_px can be stale by a frame after a resize widens the
// grid or after a column is dragged narrower.
//
// This is table_start_col's replacement and it answers in PIXELS. The old one
// answered with a column INDEX, which is why panning jumped a whole column at a
// time; see doc.table_hscroll_px for the report and the decision.
table_scroll_x :: proc(doc: ^Document, char_w, width: f32) -> f32 {
	return f32(clamp(doc.table_hscroll_px, 0, table_max_scroll_x(doc, char_w, width)))
}

// Every visible column's cell rectangle, left to right. THE producer for the
// grid's x axis: consumed by the draw, the cell hit-test, the header hit-test,
// the resize-edge hit-test, the link layout, the in-cell edit box and the
// horizontal scrollbar. Four of those used to advance their own copy of
// `cx += (colw[c] + TABLE_COL_PAD) * char_w` from their own origin, which is
// precisely the divergence that writes an edit into the wrong column.
//
// THE SCROLL OFFSET IS NOT A PARAMETER, as of 2026-07-31. It used to take a
// `start_col` and every caller passed `table_start_col(doc)`; taking the pixel
// offset from doc directly (through table_scroll_x, which clamps) removes the
// last way a caller could lay out one x axis while the hit-test beside it laid
// out another. There is no caller that wants a scroll position other than the
// document's own.
//
// Cells tile from table_gutter_w() MINUS the scroll, not from x = 0 and not
// from TEXT_MARGIN_X.
// The design's "cell padding 0 10" is the grid's own left inset, and the design's row-number
// gutter takes its 56px from the origin ahead of the first cell. The gutter is
// added HERE, inside the one producer, precisely so that the draw, the cell
// hit-test, the link layout, the in-cell edit box and the horizontal scrollbar
// all move by it together -- four of those five once advanced their own copy of
// this axis, and a gutter added to the draw alone would have re-created that
// divergence in its worst form (a click resolving to the column to its left, and
// an edit committing there).
//
// The zebra band and the header band still span from x = 0 and cover the gutter:
// a band has to reach the LEFT window edge to read as a row at all -- one
// starting 56px in reads as a box around the data.
//
// **That argument is about the LEFT edge only, and the opposite holds on the
// right.** A band drawn to table_right on a table narrower than its window is
// hundreds of pixels of banded emptiness, and the table reads as broken rather
// than as narrow (the owner, live use, v0.34.1: *"table doesn't end on the right"*).
// So the bands stop at table_content_right and plain canvas follows. The two
// rules are not in tension: on the left the band ends where the WINDOW does, and
// on the right it ends where the DATA does, because that is the edge the reader
// is looking for in each case.
//
// A column that STARTS before the right edge is included even if it runs past
// it, so a partly-visible column is drawn and clickable rather than dead; the
// text inside it is clipped to the edge by the draw. Symmetrically, a column
// whose right edge is still past the gutter is included even though its left
// edge has scrolled under it -- pixel scrolling means the leftmost column is
// usually partly hidden, and dropping it would blank a column the reader can
// see most of. The gutter re-covers it: see the gutter pass in table_draw.
//
// --- the design's "distribute leftover width proportionally" IS DELIBERATELY NOT DONE
//
// A column is laid out at its CONTENT width -- doc.table_widths[c], the widest
// sampled cell clamped to 8-40, or the user's own width if they dragged one --
// and any spare window width is left EMPTY on the right.
//
// **This is a deviation0's literal rule, decided by the owner on 2026-07-31
// from live evidence, and it must not be "fixed" back.** the project rules says the spec
// wins about what should exist; this is the product owner overruling it after
// seeing the result, the same way TABLE_EMPTY_CELL's dash color deviates0's `text_dim` call-out and records why above. The design's sentence reads perfectly
// sensibly and only looks wrong once it runs: three narrow columns on a wide
// display gave a 10-character date column ~400px, because proportional
// distribution has nothing to divide BY except the columns that exist, so a table
// with few columns hands each of them an enormous share. A column stretched five
// times past anything in it is not using the space, it is hiding the data at the
// two ends of a mostly-empty rectangle.
//
// The distribution's implementation (table_leftover_cells) was DELETED rather
// than left unused. It was file-private with exactly one caller, so keeping it
// would have meant an untestable, uncalled procedure whose comments describe a
// rule the file no longer follows -- which is worse than absent, because the next
// reader has to work out that it is dead before they can trust anything it says.
// The rule it implemented is recorded here, where the decision lives, and in git.
//
// WHAT DID NOT CHANGE, and the owner asked for this explicitly: drag-a-header-edge to
// resize and double-click-to-fit both still work exactly as they did.
// table_col_resize measures against the LAID-OUT rectangle, which is still the
// rectangle on screen; it is simply no longer wider than the sample. The design's other
// two column rules -- the 8-40 clamp and the bounded sample -- are untouched.
table_cols_layout :: proc(doc: ^Document, char_w, width: f32, allocator := context.temp_allocator) -> []Table_Col {
	out := make([dynamic]Table_Col, 0, 16, allocator)
	colw := doc.table_widths
	if len(colw) == 0 {return out[:]}
	right := table_right(width)
	gw := table_gutter_w()
	x := gw - table_scroll_x(doc, char_w, width)
	for c in 0 ..< len(colw) {
		if x >= right {break}
		cells := colw[c]
		w := table_col_w(cells, char_w)
		// Scrolled entirely under the sticky gutter: stepped over, not laid out.
		// At most ONE column can straddle the gutter's edge, so the columns this
		// skips are behind the reader and the walk is the cheapest way to reach
		// the first visible one -- an add per column, no allocation.
		if x + w > gw {
			al := doc.table_align[c] if c < len(doc.table_align) else Table_Align.Left
			append(&out, Table_Col{c = c, x = x, w = w, cells = cells, align = al})
		}
		x += w
	}
	return out[:]
}

// Where the TABLE ends on screen -- the last laid-out column's right edge, never
// past the grid's own right edge.
//
// THE producer for the bands' right edge, and it takes the LAYOUT rather than
// the document, deliberately: re-summing the widths here would be a second
// expression for a number table_cols_layout has already produced, and a draw
// that sums while a hit-test lays out is exactly the divergence this file is
// arranged against. Every caller already has the layout in hand.
//
// With no columns at all (an empty document, or the frame before
// table_compute_widths has run) the table is just its gutter, so that is where
// it ends. A band the full width of the window at that moment would be a
// promise of content that is not there.
table_content_right :: proc(cols: []Table_Col, width: f32) -> f32 {
	if len(cols) == 0 {return min(table_gutter_w(), table_right(width))}
	last := cols[len(cols) - 1]
	return min(last.x + last.w, table_right(width))
}

// --- the design's "drag a header edge to resize; double-click to fit content" ------
//
// Half-width of the grab zone straddling a header edge, at 96 DPI. Through sx()
// at each use rather than as a scaled global beside TABLE_GUTTER_W, and the
// difference is the point: the gutter is LAYOUT -- every consumer of the x axis
// has to agree on it to the pixel, so it lives with the other metrics and is set
// once by metrics_recompute -- while this is a TOLERANCE on a hit-test, wanted
// by one producer. A global for it would be six more places to forget to scale
// for no shared reader.
TABLE_RESIZE_HIT_96 :: f32(4)

// Upper bound on a column width the user dragged to, in cells.
//
// NOT TABLE_COL_MAX, and the difference is a real defect rather than a
// preference. The design's 40 bounds the AUTOMATIC sizing: it stops one 300-character
// cell claiming the whole window before anybody has asked for it. A drag is the
// gesture whose entire purpose is to override that bound, so clamping it at 40
// would mean a user with a wide window and a long field simply cannot see the
// field -- the automatic guard reaching back through the manual escape from it.
//
// This used to be argued from the leftover distribution as well ("the design's own
// distribution routinely lays a column out past 40, so a drag clamped at 40 would
// snap the column twenty cells narrower the moment it was grabbed"). That half of
// the argument retired with the distribution on 2026-07-31 -- automatic widths are
// now never above 40 -- and the number stays where it is on the first half alone.
// What is left is a guard against absurdity, not a design opinion; the pointer
// cannot leave the window, so a real drag never approaches it.
TABLE_COL_DRAG_MAX :: 500

// The header edge under a point, and the column that edge RESIZES (its left
// neighbor, which is the one whose width the drag changes).
//
// THE producer for that zone. The press, the double-click and the resize cursor
// all ask this one procedure, so the pixel that shows a resize cursor is exactly
// the pixel that starts a drag -- a hover zone and a press zone derived
// separately is the project rules "one layout per widget" broken in its most annoying
// form, where the affordance appears somewhere the gesture does not work.
//
// Gated to the header band, because that is where the design puts the affordance and
// because the same x inside the ROWS must keep starting a cell edit. Edges are
// taken from table_cols_layout, so they move with the gutter, with a user's
// dragged width, and with any future change to how a column's width is chosen,
// without this knowing any of them exists.
table_edge_at :: proc(doc: ^Document, char_w, width, mx, my, px: f32) -> (c: int, ok: bool) {
	if doc == nil || len(doc.table_widths) == 0 {return 0, false}
	top := table_grid_top()
	if my < top || my >= top + table_header_h(px) {return 0, false}
	tol := sx(TABLE_RESIZE_HIT_96)
	right := table_right(width)
	gw := table_gutter_w()
	if mx < gw {return 0, false} // the sticky gutter is not the table's x axis
	for col in table_cols_layout(doc, char_w, width) {
		e := col.x + col.w
		if e > right {break} // an edge past the grid's right edge is not on screen
		// ...and an edge scrolled under the gutter is not on screen either. The
		// gutter covers it (table_draw's gutter pass), so grabbing it would be a
		// drag on a divider the user cannot see -- the "affordance where the
		// gesture is not" failure in reverse.
		if e <= gw {continue}
		if mx >= e - tol && mx <= e + tol {return col.c, true}
	}
	return 0, false
}

// The column whose HEADER CELL is under a point -- the design's "click to sort".
//
// Through table_cols_layout, so the cell a click sorts is the cell the header text
// was drawn in, and through the same header-band gate table_edge_at uses, so the
// same x inside the rows keeps starting a cell edit. The gutter is not a column
// and this refuses inside it, so a press on a row number resolves to nothing and
// sorts nothing -- which is the wanted answer: the numbering is not data and has
// no order of its own. That refusal is EXPLICIT now rather than falling out of
// the layout starting at the gutter's edge: with pixel scrolling a column's
// rectangle genuinely extends under the gutter, and the pixels the gutter covers
// must not sort the column hiding behind them.
//
// The EDGE zone wins where the two overlap, and the caller (main.odin) tests it
// first for that reason: within ±4px of a boundary the user is aiming at the
// divider, and a sort fired by a slightly-off resize grab would reorder the whole
// file on a gesture meant to widen a column.
table_header_col_at :: proc(doc: ^Document, char_w, width, mx, my, px: f32) -> (c: int, ok: bool) {
	if doc == nil || len(doc.table_widths) == 0 {return 0, false}
	top := table_grid_top()
	if my < top || my >= top + table_header_h(px) {return 0, false}
	if mx < table_gutter_w() {return 0, false}
	for col in table_cols_layout(doc, char_w, width) {
		if mx >= col.x && mx < col.x + col.w {return col.c, true}
	}
	return 0, false
}

// The header cell the pointer is hovering FOR THE SORT GESTURE, or ok = false.
//
// the design gives the header a click-to-sort and gives no discoverable sign of it.
// The owner, rejecting three proposals that added a second control: *"how will the
// person know what to click and where to reset."* The answer is not another hidden
// target, it is to LABEL the one that exists -- so the header lifts under the
// pointer and shows the arrow it would gain, and the summary row says the undo in
// words (table_summary_layout). This is the producer for the first half.
//
// PRECEDENCE, stated once here rather than left to each consumer:
//
//   the ±4px RESIZE EDGE ZONE WINS. Inside it this returns nothing -- no lift, no
//   ghost arrow, AND NO CHEVRON -- because that is exactly where the press does
//   not sort either (main.odin tests table_edge_at first, and its own comment
//   records why: reordering a whole file on a slightly-off resize grab is not a
//   recoverable surprise). The cursor there is already .SizeWE. Showing a sort
//   affordance over a pixel that resizes would be the "affordance appears where
//   the gesture does not work" failure table_edge_at's comment was written about,
//   with the added insult that the gesture it advertises is the destructive-looking
//   one.
//
//   The chevron inherits that refusal rather than restating it: it exists only on
//   the column this returns (table_header_layout takes the answer as its
//   hover_col) and is only ever hit-tested through table_header_at, which asks
//   this first. So there is still ONE expression excluding the edge zone from
//   every header affordance, and adding a second hit region did not add a second
//   place to keep the tolerance in step. The edge keeps winning because it is the
//   narrower target and the older gesture. The two rectangles do not in fact
//   overlap at the shipped metrics -- the chevron stops a whole cell pad (10px at
//   96 DPI) short of the cell's right edge and the zone reaches only 4px in -- but
//   the ordering is asserted (tablesorttest C15) rather than left to that
//   arithmetic, because nothing anywhere states that 4 must stay below 10.
//
// FOUR BEHAVIORS ON ONE RECT -- sort click, resize drag, hover, and the menu
// chevron -- and all four resolve through table_cols_layout and this file's two
// band gates, so the ordering above is the whole of the interaction. Note the DATA
// rows are unaffected in every case: table_edge_at and table_header_col_at both
// refuse outside the header band, which is what keeps the same x one row down a
// cell edit.
table_header_hover_col :: proc(doc: ^Document, char_w, width, mx, my, px: f32) -> (c: int, ok: bool) {
	if _, on_edge := table_edge_at(doc, char_w, width, mx, my, px); on_edge {return 0, false}
	return table_header_col_at(doc, char_w, width, mx, my, px)
}

// The boolean form, for the hover cursor -- which wants "is there an edge here"
// and has no use for which column it is. Through table_edge_at rather than
// beside it, so there is still exactly one definition of the zone.
table_edge_at_cursor :: #force_inline proc(doc: ^Document, char_w, width, mx, my, px: f32) -> bool {
	_, ok := table_edge_at(doc, char_w, width, mx, my, px)
	return ok
}

// The same, for the chevron: the cursor wants "is the pointer on a menu chevron"
// and has no use for the column. Through table_header_at for the reason above --
// one definition of the rectangle, shared with the press and with the draw.
table_chevron_at_cursor :: #force_inline proc(doc: ^Document, char_w, width, mx, my, px: f32) -> bool {
	_, hit := table_header_at(doc, char_w, width, mx, my, px)
	return hit == .Chevron
}

// Set column `c`'s width from a dragged edge position, in the same cells the
// layout speaks. The floor is the design's 8, the same one the sample obeys, so a
// dragged column can never end up narrower than one table_compute_widths would
// produce; the ceiling is TABLE_COL_DRAG_MAX rather than the design's 40, for the
// reason recorded there.
//
// The edge is measured against the column's LAID-OUT rectangle -- whatever that
// rectangle is made of -- because it is what the user grabbed. Drag the visible
// edge five cells right and the column becomes five cells wider than it looked,
// which is the only reading under which the edge follows the pointer. The layout
// and the sample used to be different numbers (the leftover distribution widened
// the one but not the other) and measuring against the sample put the edge a
// hand's width from the pointer; they coincide again since 2026-07-31, and this
// still asks the layout so that it stays right if they ever diverge a second time.
//
// Recorded in table_user_w, NOT only in table_widths, and that is the whole
// difficulty of this feature. table_compute_widths reruns whenever the widths
// are cleared -- which table_edit_commit does after every cell edit, so that the
// columns re-fit the new value -- and a width written only into table_widths is
// gone the next time the user edits any cell in the table. table_user_w survives
// that, and table_compute_widths reapplies it at the end of its own pass.
table_col_resize :: proc(doc: ^Document, c: int, edge_x, char_w, width: f32) {
	if doc == nil || c < 0 || c >= len(doc.table_widths) || char_w <= 0 {return}
	col, found := Table_Col{}, false
	for k in table_cols_layout(doc, char_w, width) {
		if k.c == c {col, found = k, true;break}
	}
	if !found {return} // scrolled out from under the drag
	cells := int((edge_x - col.x - TABLE_CELL_PAD_X * 2) / char_w + 0.5)
	table_col_set_width(doc, c, clamp(cells, TABLE_COL_MIN, TABLE_COL_DRAG_MAX))
}

table_col_set_width :: proc(doc: ^Document, c, cells: int) {
	if c < 0 || c >= len(doc.table_widths) {return}
	for c >= len(doc.table_user_w) {append(&doc.table_user_w, 0)}
	doc.table_user_w[c] = cells
	doc.table_widths[c] = cells
}

// The design's "double-click to fit content": drop the user's width and go back to the
// measured one.
//
// Clearing the override IS the fit, rather than a second measurement pass that
// would have to re-derive what table_compute_widths already knows. Clearing the
// widths makes table_draw re-sample on the next frame (its own "refit when
// empty" line), and with the override gone this column comes back at its widest
// sampled cell clamped to 8-40 -- which is the definition of fitting the
// content, taken from the one procedure that defines it.
table_col_fit :: proc(doc: ^Document, c: int) {
	if doc == nil || c < 0 {return}
	if c < len(doc.table_user_w) {doc.table_user_w[c] = 0}
	clear(&doc.table_widths)
	clear(&doc.table_align)
}

// Drop every manual width -- called where the grid re-samples from scratch (the
// view being turned off, a session restore), so a column the user narrowed in
// one file does not narrow a different column in the next.
table_user_widths_clear :: proc(doc: ^Document) {
	clear(&doc.table_user_w)
}

// Left x of a cell's TEXT -- the LEFT inner edge, whatever the column's
// alignment. Split out so the draw, the link layout and the edit box cannot each
// apply the padding differently.
table_cell_text_x :: #force_inline proc(col: Table_Col) -> f32 {return col.x + TABLE_CELL_PAD_X}

// How far right a string of `cells` columns is nudged inside its cell by the
// column's alignment (the design: "Numeric and date columns right-align").
//
// A NUDGE added to table_cell_text_x rather than a second x producer, and it is
// zero for a left-aligned column -- so every consumer adds it unconditionally,
// a left column is laid out exactly as it was before this existed, and there is
// still only one procedure that decides where a cell's left inner edge is.
//
// Clamped at zero, which is what keeps TRUNCATION LEFT-ANCHORED. A field wider
// than its column is cut from the RIGHT by the draw and then measures exactly
// col.cells, so the nudge collapses to zero and the surviving text starts at the
// left inner edge. Cutting a right-aligned number from the LEFT instead would
// not shorten a label, it would change the value -- 10432 becoming 432 -- and no
// ellipsis can rescue that.
table_cell_align_dx :: #force_inline proc(col: Table_Col, cells: int, char_w: f32) -> f32 {
	if col.align != .Right {return 0}
	return max(0, col.w - TABLE_CELL_PAD_X * 2 - f32(cells) * char_w)
}

// --- the header's sort arrow: ONE producer for its rect AND its slot --------
//
// "click to sort with an accent arrow." The arrow is drawn twice from two
// different states -- solid on the sorted column, dimmed on a HOVERED one, which
// is the affordance that says the header is clickable at all -- and it was
// positioned by an expression inlined in the draw. Two call sites deriving one
// rectangle is the divergence the project rules "one layout per widget" names, and the
// dimmed preview has to land in EXACTLY the slot the solid one will occupy or it
// is a lie about what the click does.
//
// The width tracks the text (px * 0.6) and lands on whole pixels, so the stacked
// bars table_sort_arrow builds do not straddle two device pixels at 125%/150%.
// Height is half the width: the proportion that reads as an arrowhead rather than
// as a wedge at the sizes a header uses.
Table_Arrow :: struct {
	x, y, w, h: f32,
}

table_arrow_w :: #force_inline proc(px: f32) -> f32 {return f32(int(px * 0.6))}

// The gap between two adjacent things in the header's right-hand run --
// label | arrow | chevron -- in pixels. Half a cell pad: enough that they read as
// separate marks, small enough that reserving it costs a narrow column no more
// than one extra character of its name.
//
// Named for MARKS rather than for the arrow (it was table_arrow_gap until the
// chevron arrived) because it is now the single spacing metric of that run and a
// name that claims one of its three consumers would invite a second constant for
// the others.
table_mark_gap :: #force_inline proc() -> f32 {return f32(int(TABLE_CELL_PAD_X * 0.5))}

// --- the header's menu chevron ---------------------------------------------
//
// The batch-19 design gives the header cell a context menu with two ways in: a
// right-click anywhere in the cell, and this chevron on the HOVERED column. The
// mark is built from quads for the reason table_sort_arrow records (the document
// face is the user's and nothing guarantees it has a chevron glyph): a stack of
// TABLE_CHEV_STEPS square bars descending from each end, meeting in the middle.
//
// DPI-SCALED (sx), where the arrow beside it is FONT-scaled (px * 0.6), and the
// difference is not an oversight. The arrow labels the DATA -- it says which way
// this column is ordered -- so it tracks the text it labels. The chevron is a
// CONTROL, in the same family as the design's 30px header band and 10px cell padding,
// and those are metrics of the chrome. A chevron that grew with the document font
// would be a thumbnail at 200% zoom inside a band that barely moved.
TABLE_CHEV_STEPS :: 3
table_chev_th :: #force_inline proc() -> f32 {return max(hairline(), sx(2))}
table_chev_w :: #force_inline proc() -> f32 {return table_chev_th() * f32(2 * TABLE_CHEV_STEPS - 1)}
table_chev_h :: #force_inline proc() -> f32 {return table_chev_th() * f32(TABLE_CHEV_STEPS)}

// The x every header mark is measured back from: the cell's right INNER edge,
// clipped to the grid's right edge.
//
// ONE expression for that anchor, because the arrow and the chevron are laid out
// end to end from it and have to agree on it to the pixel, and because the clip
// and the padding used to be two separate opinions -- the arrow clamped to
// `right - w`, hard against the scrollbar with no padding at all, while every
// other column kept its 10px.
//
// `right` may be given as the grid's right edge or as table_content_right and the
// answer does not change: columns tile left to right, so the last laid-out
// column's own right edge is the largest col.x + col.w there is, and
// min(col.x + col.w, right) is the same number under either clip.
table_header_marks_right :: #force_inline proc(col: Table_Col, right: f32) -> f32 {
	return min(col.x + col.w, right) - TABLE_CELL_PAD_X
}

// The arrow's rectangle inside a column's header cell: vertically centered in the
// header band, and hard against the CHEVRON's slot rather than against the cell's
// right inner edge, on every column, sorted or not, hovered or not.
//
// Reserving the chevron's slot here is what keeps the arrow STILL. The chevron
// appears and disappears as the pointer crosses the header; an arrow that shuffled
// left to make room for it would be a mark moving under the mouse on the one
// surface whose whole problem is that a click on it does something surprising --
// the same argument table_header_label_col makes for reserving the slot in the
// label, applied to the mark next to it.
table_sort_arrow_rect :: proc(col: Table_Col, px, right: f32) -> Table_Arrow {
	w := table_arrow_w(px)
	h := w * 0.5
	return Table_Arrow {
		x = table_header_marks_right(col, right) - table_chev_w() - table_mark_gap() - w,
		y = table_grid_top() + f32(int((table_header_h(px) - h) * 0.5)),
		w = w,
		h = h,
	}
}

// Does this document's header show PRECEDENCE DIGITS beside its arrows?
//
// Only above one key: a lone "1" next to a single sort is noise, and the arrow
// alone already says everything a one-key sort has to say. ONE
// definition, because three things branch on it -- the mark producer below, the
// slot the label reserves, and the width at which table_header_layout suppresses
// the chevron -- and a digit drawn in a slot the label did not reserve is the
// "smear below Date" bug (the owner, live use, v0.34.0) with a different glyph in it.
table_sort_digits_shown :: #force_inline proc(doc: ^Document) -> bool {
	return table_sorted(doc) && doc.table_sort.nkeys > 1
}

// Does THIS column show a precedence digit -- and therefore reserve its slot?
//
// PER COLUMN, and that is the whole point. The digit is drawn on the live keys
// alone (table_sort_mark gives rank > 0 only where table_sort_key says so), at
// most TABLE_SORT_KEYS_MAX of them, but the reserve used to be paid by every
// column in the header: table_draw asked table_sort_digits_shown once outside its
// loop and handed that one document-wide answer to table_header_label_col for all
// of them. So adding a second key took a cell off EVERY header name that filled
// its column, for a digit those columns would never draw -- "the column headers
// truncate and don't show the rest of the text until you expand the columns, but
// the column doesn't change horizontal size" (the owner, live use, v0.36.0). The
// column really does not change width; the label's box inside it does.
//
// The chevron's half of the reserve stays uniform and this does not touch it.
// The two marks differ in what moves them: the chevron follows the POINTER, so
// reserving it only where it is drawn would re-truncate a header as the mouse
// crossed it -- text moving under the cursor, which is the argument
// table_header_label_col's comment makes and it is still right. A digit appears
// on a column only when that column becomes a KEY, which is a deliberate gesture
// on that column that already re-sorts the whole grid. Nothing about hovering can
// change this answer, so a per-column reserve costs no stillness at all.
table_sort_digit_col :: proc(doc: ^Document, col: int) -> bool {
	if !table_sort_digits_shown(doc) {return false}
	_, is_key := table_sort_key(doc, col)
	return is_key
}

// The digit's own slot, in pixels: one cell of the document face plus the gap
// that separates it from the arrow, or nothing when no digit is drawn.
//
// ONE CELL, and that is not an estimate: the digit is drawn in the document face
// on the same fixed cell grid every other measurement in this file uses, and
// the #assert(TABLE_SORT_KEYS_MAX <= 9) beside the digit's draw in table_draw's
// header pass -- some 900 lines from here, not "below" in any local sense --
// keeps it to a single character.
table_sort_digit_w :: #force_inline proc(char_w: f32, digit: bool) -> f32 {
	return char_w + table_mark_gap() if digit else 0
}

// The pixels the header's marks reserve at the right end of every cell:
// [digit, gap,] gap, arrow, gap, chevron, ending at table_header_marks_right.
//
// `digit` is a parameter rather than read from the document here because this is
// a metric, and the two call sites that pass `true` both get it from
// table_sort_digits_shown -- one predicate, passed down, rather than a second
// place that decides when a digit exists.
table_header_marks_w :: #force_inline proc(px, char_w: f32, digit: bool) -> f32 {
	return table_mark_gap() * 2 + table_arrow_w(px) + table_chev_w() + table_sort_digit_w(char_w, digit)
}

// The cells that run takes out of a header cell, rounded UP to a whole cell
// because the label is truncated in cells and half a cell of overlap is still
// overlap.
table_header_marks_cells :: proc(char_w, px: f32, digit: bool) -> int {
	if char_w <= 0 {return 0}
	need := table_header_marks_w(px, char_w, digit)
	n := int(need / char_w)
	if f32(n) * char_w < need {n += 1}
	return n
}

// Does this column have room for the marks' whole run -- table_header_marks_w,
// plus one cell left over for the label -- or is it too narrow to hold what it
// is being asked to reserve?
//
// THE test both the chevron's suppression (table_header_layout) and the
// digit's (table_sort_mark) read, rather than two copies of the same
// arithmetic drifting apart. table_header_label_col does not consult this: its
// clamp at `col.cells - 1` is cells-rounded and always leaves the label
// something, which is exactly why it can under-deliver relative to `need`
// here without either of those two callers using this predicate first -- see
// table_sort_mark's comment on the digit's own gate.
table_header_marks_fit :: #force_inline proc(col: Table_Col, char_w, px: f32, digit: bool) -> bool {
	return col.w - TABLE_CELL_PAD_X * 2 >= table_header_marks_w(px, char_w, digit) + char_w
}

// --- the sort mark: ONE producer for the arrow AND its precedence digit -----
//
// What the header draws for a column's sort, decided in one place: whether there
// is a mark at all, which way the arrow points, whether a digit goes beside it
// and which digit, and where both land. The draw consumes this and computes no
// coordinate and no direction of its own.
//
// PER KEY. `up` comes from THIS column's key, not from keys[0] -- with two keys
// live the primary can be ascending while the tie-breaker is descending, and a
// shared flag would draw both columns the same way while the summary row said
// otherwise. That disagreement is the one failure a reader could not diagnose
// from the screen, because both marks would look deliberate.
//
// THE ARROW DOES NOT MOVE when a second key appears: table_sort_arrow_rect's x is
// unchanged and the digit takes the cell to its LEFT, out of the slot the label
// already reserved (table_header_label_col). What does change is how much name a
// full-width header keeps -- one cell less, and only while a second key is live.
// That is a state the user reaches by Ctrl+clicking, which already re-sorts the
// whole grid; it is not the header re-truncating under the pointer, which is what
// the uniform-reservation rule above exists to prevent.
Table_Sort_Mark :: struct {
	arrow:                     Table_Arrow,
	digit_x, digit_y, digit_w: f32, // the digit's cell; zero-width when rank == 0
	rank:                      int, // 1-based precedence, or 0 for "draw no digit"
	up:                        bool, // ascending -- this key's own direction
	ghost:                     bool, // the hover preview on an unsorted column, not a live sort
}

// The mark for one visible column, or ok=false when the column draws none.
//
// The sorted column WINS where the two would coincide: hovering a column that is
// already sorted shows its real arrow at full strength rather than a preview of
// itself. On an unsorted hovered column `up` is what the NEXT click produces,
// which is ascending (table_sort_cycle), so the ghost is a prediction rather than
// a decoration -- and it carries no digit, because a preview of a key that does
// not exist yet has no precedence to name.
//
// The digit gets the SAME table_header_marks_fit gate the chevron gets
// (table_header_layout's `fits`), for the same reason: table_header_label_col
// clamps its reserve at `col.cells - 1`, so on a column where the marks' whole
// run needs more cells than that, the reserve under-delivers and an
// unconditional digit paints into the label -- the "smear below Date" bug
// (the owner, live use, v0.34.0) in its digit-shaped form. The arrow keeps
// drawing either way; it is what the clamped reserve does still cover, and
// only the digit is narrow enough a hazard to need its own gate. Exactly how
// narrow a column has to be to trip this is not stated here because it has
// not been measured -- char_w comes from DirectWrite, not a fixed fraction of
// px, so the crossing point is font- and DPI-dependent; the direction (a
// narrower column is closer to losing the digit) is certain, the threshold is
// not.
table_sort_mark :: proc(doc: ^Document, col: Table_Col, char_w, px, right: f32, hover_col: int) -> (m: Table_Sort_Mark, ok: bool) {
	if doc == nil {return {}, false}
	s := &doc.table_sort
	// This column's own answer, not the document's -- the same predicate the label
	// reserve reads, so the digit cannot be drawn in a slot the label did not give
	// up (that pairing is what table_sort_digits_shown's comment is about; it is
	// now table_sort_digit_col that both sides ask).
	dg := table_sort_digit_col(doc, col.c)
	if k, is_key := table_sort_key(doc, col.c); is_key && table_sorted(doc) {
		m.up = !s.keys[k].desc
		if dg {m.rank = k + 1}
	} else if col.c == hover_col {
		m.ghost, m.up = true, true
	} else {
		return {}, false
	}
	m.arrow = table_sort_arrow_rect(col, px, right)
	if m.rank > 0 && !table_header_marks_fit(col, char_w, px, dg) {
		m.rank = 0
	}
	if m.rank > 0 {
		m.digit_w = char_w
		m.digit_x = m.arrow.x - table_mark_gap() - char_w
		// The header's own text baseline, not a coordinate of the arrow's: the
		// digit is text and sits where every other header label sits, not
		// where the arrow's quads are vertically centered. Named here, on the
		// mark, rather than left for the draw to supply, so the producer
		// still names every one of the mark's coordinates and the draw still
		// computes none of its own.
		m.digit_y = table_header_baseline_y(px)
	}
	return m, true
}

// The header LABEL's own box: the column's cell with the MARKS' slot -- the arrow
// and the chevron together -- taken off its right end. THE producer for where a
// header name is truncated AND for how far a right-aligned one is nudged -- both,
// because doing only the first is the bug this exists to fix in its other half.
//
// The arrow used to be drawn after the header text and on top of it, with the
// label truncated to the FULL cell width, so any name that filled its column had
// the triangle painted through it ("a smear below Date", the owner, live use,
// v0.34.0). Reserving the slot before the truncation is the fix, and the
// alignment nudge has to read the same narrowed box or a right-aligned header --
// which the design pushes hard against the cell's right inner edge, precisely where the
// arrow lives -- would sit under the arrow however short it was.
//
// RESERVED ON EVERY COLUMN, sorted or not, hovered or not, and that now covers
// the chevron as well as the arrow. The alternative is to reserve each slot only
// where its mark is actually drawn, and that makes the header label re-truncate as
// the pointer crosses it: text that changes under the mouse, on the surface whose
// whole problem is that a click on it does something surprising. Every column is
// sortable and every column has a menu, so every column is one both marks can
// appear in; paying the slot once, uniformly, keeps the header row still. The cost
// is at most a few characters of a header name, and only for a name that already
// filled its column.
//
// x is unchanged, so table_cell_text_x still answers for the label; only the
// width narrows.
// What of a header name the draw SHOWS in its label box, and its width in cells:
// the name cut to `lab.cells`. The producer the header draw reads and the seam
// test asks, so "the header fits" is asserted about the drawn string.
table_header_label_text :: proc(text: ^plat.Text, field: string, lab: Table_Col) -> (shown: string, cells: int) {
	fb := transmute([]u8)field
	cells = plat.text_cells(text, fb, 0, .Doc)
	if cells <= lab.cells {return field, cells}
	return field[:plat.text_bytes_for_cells(text, fb, lab.cells, 0, .Doc)], lab.cells
}

table_header_label_col :: proc(col: Table_Col, char_w, px: f32, digit: bool) -> Table_Col {
	lab := col
	n := min(table_header_marks_cells(char_w, px, digit), max(0, col.cells - 1)) // never below one cell of name
	lab.cells = col.cells - n
	lab.w = col.w - f32(n) * char_w
	return lab
}

// --- ONE layout for the header cell, and its two hit regions ---------------
//
// The header cell used to have exactly one hit region and one gesture. It now has
// two -- the cell body sorts, and a chevron opens the column's menu -- and
// the project notes names that transition: Shape B, *a correct, tested
// function fed the wrong input, or its result read in the wrong space*, which
// accounted for sixteen bugs in one session. The project rules countermeasure is one
// layout per widget, and this procedure is it: the draw, the press, the hover lift
// and the pointer shape all read these rectangles and NONE of them re-derives
// "where is the chevron" from col.x + col.w.
//
// A shared shape rather than a third ad-hoc struct. table_sort_arrow_rect already
// answers in Table_Arrow and the tab strip has its own Tab_Rect; a third private
// quadruple here would have made "which x/y/w/h am I holding" a question a reader
// has to answer per call site.
Table_Rect :: struct {
	x, y, w, h: f32,
}

// `body` is the WHOLE visible cell and `chevron` sits inside it, rather than the
// body being the cell with the chevron's slot cut out of it. Two rectangles that
// tile the cell would leave the 10px of cell padding to the chevron's right in
// neither one -- a dead strip, per column, on pixels that sort today. So they
// OVERLAP and the precedence is stated once, here, rather than left to each
// consumer: the chevron wins, and table_header_at tests it first.
//
// `chevron` is the drawn mark's own rectangle, not a padded target around it. A
// click region larger than the mark would be "clickable where nothing is drawn" --
// the mirror of the failure table_edge_at's comment was written about -- and the
// large target for this command already exists: a right-click anywhere in the
// cell, which is also the route that survives has_chev = false.
Table_Header_Cell :: struct {
	c:        int,
	body:     Table_Rect, // the cell, clipped to what the gutter and the grid's right edge leave visible
	chevron:  Table_Rect, // zero-size when suppressed
	has_chev: bool,
}

Table_Header_Hit :: enum {
	None,
	Body,
	Chevron,
}

// Every visible header cell's geometry, left to right.
//
// `hover_col` is the column the pointer is on (table_header_hover_col) or
// TABLE_SORT_NONE. THE CHEVRON EXISTS ONLY THERE: the design deleted the per-column rules
// because they made "the grid louder than the data", and a chevron painted on
// every column is that same chrome coming back through a different door.
//
// Both refusals below are about pixels that are covered rather than about widths:
//
//   - the STICKY GUTTER covers the left 56px (table_draw's gutter pass), so a
//     chevron that would land under it is suppressed rather than drawn where the
//     user cannot see it, and the body starts at the gutter's edge so the pixels
//     the gutter covers cannot sort the column hiding behind them.
//   - a column too NARROW to hold the marks' run plus one cell of its own name
//     suppresses the chevron, because a mark drawn over the label is the "smear
//     below Date" bug (the owner, live use, v0.34.0) in its other half. Say plainly
//     what this one is worth: with TABLE_COL_MIN at 8 cells, no width the sampler
//     produces or a drag can reach falls below it at the shipped font sizes, so it
//     is a guard against a width some later caller lays out by hand, not a state a
//     user meets. The gutter clause above is the one that fires in ordinary use.
//
// Right-click does NOT consult has_chev (main.odin routes it through
// table_header_cell_at, which reads `body` alone), so a suppressed chevron never
// makes the menu unreachable.
table_header_layout :: proc(
	doc: ^Document,
	char_w, width, px: f32,
	hover_col: int,
	allocator := context.temp_allocator,
) -> []Table_Header_Cell {
	out := make([dynamic]Table_Header_Cell, 0, 16, allocator)
	if doc == nil {return out[:]}
	top := table_grid_top()
	hh := table_header_h(px)
	right := table_right(width)
	gw := table_gutter_w()
	cw := table_chev_w()
	ch := table_chev_h()
	// The marks' run is a cell wider on a column that carries a precedence digit, so
	// the width this refuses at moves with it -- asked PER COLUMN, inside the loop,
	// because since table_sort_digit_col it is a property of the column's own key
	// and not of the document's sort. A key column can suppress its chevron at a
	// width an unsorted neighbor still fits in, which is right: the neighbor is
	// not reserving the digit's cell.
	for col in table_cols_layout(doc, char_w, width) {
		dg := table_sort_digit_col(doc, col.c)
		x0 := max(col.x, gw)
		x1 := min(col.x + col.w, right)
		hc := Table_Header_Cell {
			c    = col.c,
			body = {x = x0, y = top, w = max(0, x1 - x0), h = hh},
		}
		chx := table_header_marks_right(col, right) - cw
		fits := table_header_marks_fit(col, char_w, px, dg)
		if col.c == hover_col && fits && chx >= gw {
			hc.has_chev = true
			hc.chevron = {x = chx, y = top + f32(int((hh - ch) * 0.5)), w = cw, h = ch}
		}
		append(&out, hc)
	}
	return out[:]
}

table_rect_hit :: #force_inline proc(r: Table_Rect, mx, my: f32) -> bool {
	return r.w > 0 && r.h > 0 && mx >= r.x && mx < r.x + r.w && my >= r.y && my < r.y + r.h
}

// The header cell under a point, from the LAYOUT's body rectangle -- the whole
// cell, edge zone included, whether or not it has a chevron.
//
// THE producer for the right-click, which is the always-available route to a
// column's menu, and it differs from table_header_col_at in exactly one way that
// matters: it is clipped to the drawn band on both sides, so a press past the
// grid's right edge (the vertical scrollbar's strip sits over the header band's y)
// resolves to nothing rather than to the last column. `hover_col` is
// TABLE_SORT_NONE because this question has nothing to do with the chevron; a
// caller that passed a real column would get the same answer, since the chevron
// never leaves its own body.
table_header_cell_at :: proc(doc: ^Document, char_w, width, mx, my, px: f32) -> (c: int, ok: bool) {
	for hc in table_header_layout(doc, char_w, width, px, TABLE_SORT_NONE) {
		if table_rect_hit(hc.body, mx, my) {return hc.c, true}
	}
	return 0, false
}

// The header cell under a point AND which of its two regions the point is in.
//
// THE producer for the left-button press and for the pointer shape, so the pixel
// that shows a hand is the pixel that opens the menu, and the pixels that sort are
// exactly the ones that lift. Both answers come out of table_header_layout above;
// nothing here computes a coordinate of its own.
//
// Through table_header_hover_col, which is what makes the RESIZE EDGE win over
// both regions: it refuses inside the ±4px zone, so this returns .None there and
// the caller's edge branch has already claimed the press. The hovered column is
// resolved from the point itself rather than passed in, because at a press the
// column under the pointer IS the hovered one, and taking it as a parameter would
// let a caller ask about a chevron on a column that has none.
table_header_at :: proc(doc: ^Document, char_w, width, mx, my, px: f32) -> (c: int, hit: Table_Header_Hit) {
	col, ok := table_header_hover_col(doc, char_w, width, mx, my, px)
	if !ok {return 0, .None}
	for hc in table_header_layout(doc, char_w, width, px, col) {
		if hc.c != col {continue}
		if hc.has_chev && table_rect_hit(hc.chevron, mx, my) {return col, .Chevron}
		if table_rect_hit(hc.body, mx, my) {return col, .Body}
		break
	}
	return 0, .None
}

// Compute the per-column widths AND alignments from the first TABLE_SAMPLE rows
// (bounded), so they stay fixed as the user scrolls. Recomputed when the view
// opens and after an edit; cheap relative to a frame.
//
// One pass produces both, because they are answers about the same sampled cells
// and two passes would be two chances to sample different rows.
//
// THE HEADER PAYS FOR ITS MARKS. Given the metrics (char_w, px), a header name's
// width includes the cells table_header_label_col takes off every header cell for
// the sort arrow and the chevron -- so a column sized by its header shows the whole
// name. Without them, "price" over short numbers fitted 8 cells, the marks took 4,
// and the header read "pric" (review round 1 of the file-type branch). Without
// metrics (a caller with no px to hand) the reserve is left out, and table_draw
// refits at its own metrics on the next frame (table_widths_at).
table_compute_widths :: proc(doc: ^Document, text: ^plat.Text, char_w: f32 = 0, px: f32 = 0) {
	clear(&doc.table_widths)
	clear(&doc.table_align)
	doc.table_widths_at = {char_w, px}
	marks := table_header_marks_cells(char_w, px, false) if char_w > 0 && px > 0 else 0
	delim := doc.table_delim if doc.table_delim != 0 else ','
	// Per-column evidence for the type decision, grown alongside the widths.
	// `nonempty` is what stops a vacuous all-true: a column whose sampled cells
	// are ALL empty satisfies "every non-empty cell is a number" trivially, and
	// calling it numeric on that basis is the project notes Shape A wearing
	// a different hat -- a bounded scan that saw no evidence reporting a
	// confident answer. Empty cells alone do not disqualify a column, though: a
	// sparse numeric column is still a numeric column.
	nonempty := make([dynamic]int, 0, 16, context.temp_allocator)
	num_all := make([dynamic]bool, 0, 16, context.temp_allocator)
	date_all := make([dynamic]bool, 0, 16, context.temp_allocator)
	buf: [RENDER_LINE_CAP]u8
	p := 0
	for row in 0 ..< TABLE_SAMPLE {
		if p > doc.pt.length {break}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		for f, c in csv_fields(string(buf[:n]), delim) {
			// col0 = 0: a grid field is measured from ITS OWN start, because
			// that is where table_draw draws it (text_draw's own column origin
			// is the string it is handed). A tab inside a field therefore
			// aligns to the field, not to the row -- the choice the batch-7
			// spec left open, settled this way because it is the only one where
			// the measured width and the drawn width are the same number.
			w := plat.text_cells(text, transmute([]u8)f, 0, .Doc)
			if row == 0 && !doc.table_headerless && w > 0 {w += marks}
			for c >= len(doc.table_widths) {
				append(&doc.table_widths, 0)
				append(&nonempty, 0)
				append(&num_all, true)
				append(&date_all, true)
			}
			if w > doc.table_widths[c] {doc.table_widths[c] = w}
			// Row 0 is the HEADER. It counts toward the width -- a column has to
			// be able to show its own name -- and not toward the type, or every
			// numeric column in every CSV ever written would be disqualified by
			// the word above it.
			//
			// Unless there is no header, in which case line 0 is an ordinary data
			// row and excluding it would decide a column's alignment from every
			// row but the first. table_headerless is resolved before this runs
			// (table_headerless_resolve, called at every point the grid opens).
			if row == 0 && !doc.table_headerless {continue}
			t := strings.trim_space(f)
			if len(t) == 0 {continue}
			nonempty[c] += 1
			if !table_is_number(t) {num_all[c] = false}
			if !table_is_date(t) {date_all[c] = false}
		}
		if end >= doc.pt.length {break}
		p = end + 1
	}
	for &w in doc.table_widths {w = clamp(w, TABLE_COL_MIN, TABLE_COL_MAX)}
	// A column the user dragged keeps the width they dragged it to, and this is
	// the line that makes drag-to-resize survive at all. This procedure reruns
	// whenever the widths are cleared, and table_edit_commit clears them after
	// every cell edit so the columns re-fit the new value -- so without this, a
	// resized column snaps back to its sampled width the next time any cell in
	// the table is edited. Applied AFTER the clamp because the override was
	// already clamped when it was set (table_col_resize); clamping it again here
	// would be a second opinion about the same bound.
	for c in 0 ..< len(doc.table_widths) {
		if c < len(doc.table_user_w) && doc.table_user_w[c] > 0 {doc.table_widths[c] = doc.table_user_w[c]}
	}
	// Same length as the widths, always: table_cols_layout indexes both by column
	// and a short align array would silently left-align the tail.
	for c in 0 ..< len(doc.table_widths) {
		right := c < len(nonempty) && nonempty[c] > 0 && (num_all[c] || date_all[c])
		append(&doc.table_align, Table_Align.Right if right else Table_Align.Left)
	}
}

// Give the grid a column for every field a VISIBLE row has.
//
// table_compute_widths fixes the columns from the first TABLE_SAMPLE rows, so a
// CSV whose rows grow fields past row 500 -- a log that gained columns, an export
// with a ragged tail -- drew only the sampled count, and the extra fields were
// unreachable: not drawn, not clickable, not editable. This appends columns ONLY
// (sized from the visible rows' cells, left-aligned), never resizes the existing
// ones, so the promise the sample makes -- columns do not shift as you scroll --
// still holds. Columns are kept once added; the next full recompute (an edit, a
// DPI change) starts again from the sample.
//
// Called by table_draw before it reads the widths, through the same row walk the
// draw uses, so what is drawn and what table_cols_layout hands the hit-test are
// the same columns on every frame after this one.
table_widths_cover_visible :: proc(doc: ^Document, text: ^plat.Text, rows: int) {
	if len(doc.table_widths) == 0 {return}
	delim := doc.table_delim if doc.table_delim != 0 else ','
	p, ok := table_row_start(doc, 0)
	if !ok {return}
	have := len(doc.table_widths)
	for r in 0 ..< rows {
		if !table_is_row_start(doc, p) {break}
		for f, c in csv_fields(table_row_shown_line(doc, p), delim) {
			if c < have {continue}
			for c >= len(doc.table_widths) {
				append(&doc.table_widths, TABLE_COL_MIN)
				append(&doc.table_align, Table_Align.Left)
			}
			w := clamp(plat.text_cells(text, transmute([]u8)f, 0, .Doc), TABLE_COL_MIN, TABLE_COL_MAX)
			if c < len(doc.table_user_w) && doc.table_user_w[c] > 0 {w = doc.table_user_w[c]}
			if w > doc.table_widths[c] {doc.table_widths[c] = w}
		}
		np, more, _ := table_row_next(doc, p, r + 1)
		if !more {break}
		p = np
	}
}

// Does this cell hold a number? Deliberately narrow, because the cost of a false
// positive is a whole column of prose shoved to the right: an optional sign,
// digits with optional ',' group separators in the integer part only, an
// optional fraction, and an optional exponent. No currency symbols, no trailing
// '%', no unit suffixes -- each of those is a column that is only sometimes a
// number, and the design asks for the columns that always are.
table_is_number :: proc(s: string) -> bool {
	if len(s) == 0 {return false}
	i := 0
	if s[i] == '+' || s[i] == '-' {i += 1}
	digits, frac_digits, exp_digits := 0, 0, 0
	dot, exp := false, false
	for ; i < len(s); i += 1 {
		c := s[i]
		switch {
		case c >= '0' && c <= '9':
			if exp {exp_digits += 1} else if dot {frac_digits += 1} else {digits += 1}
		case c == ',':
			// A group separator, and only where one can appear: never after the
			// decimal point, never inside an exponent, never leading.
			if dot || exp || digits == 0 {return false}
		case c == '.':
			if dot || exp {return false}
			dot = true
		case c == 'e' || c == 'E':
			if exp || (digits == 0 && frac_digits == 0) {return false}
			exp = true
			if i + 1 < len(s) && (s[i + 1] == '+' || s[i + 1] == '-') {i += 1}
		case:
			return false
		}
	}
	if exp && exp_digits == 0 {return false}
	return digits + frac_digits > 0
}

// Does this cell hold a date? Shape only -- 2026-13-45 passes, and that is the
// right trade: this decides an ALIGNMENT, not a validation, and a column of
// dates with one impossible day in it is still a column of dates. Calendar
// validation would reject real data (some exports write 0000-00-00 for "no
// date") and buy nothing the reader can see.
//
// An optional time tail is accepted after 'T' or a space so an ISO timestamp
// column right-aligns with a plain date column; the tail is only checked for
// looking like a clock, since the head has already proved the field is a date.
table_is_date :: proc(s: string) -> bool {
	MASKS :: [?]string{"dddd-dd-dd", "dddd/dd/dd", "dd/dd/dddd", "dd-dd-dddd", "dd.dd.dddd"}
	head, tail := s, ""
	// `sep` is tracked separately from `len(tail)`, because the two are different
	// states and conflating them said yes to "2026-01-01T" -- a separator with
	// nothing after it, which is a truncated field, not a timestamp.
	sep := false
	if i := strings.index_any(s, "T "); i >= 0 {
		head, tail, sep = s[:i], s[i + 1:], true
	}
	matched := false
	for m in MASKS {
		if len(head) != len(m) {continue}
		good := true
		for k in 0 ..< len(m) {
			if m[k] == 'd' {
				if head[k] < '0' || head[k] > '9' {good = false;break}
			} else if head[k] != m[k] {
				good = false
				break
			}
		}
		if good {matched = true;break}
	}
	if !matched {return false}
	if !sep {return true}
	if len(tail) == 0 {return false}
	colons := 0
	for k in 0 ..< len(tail) {
		c := tail[k]
		switch {
		case c == ':':
			colons += 1
		case c >= '0' && c <= '9', c == '.', c == '+', c == '-', c == 'Z', c == 'z':
		case:
			return false
		}
	}
	return colons > 0
}

// Pick the delimiter when the table view is turned on: the document's TYPE says
// (filetype.odin -- a `.TSV`, a sniffed `;` export and a `.psv` all get theirs);
// else, for an untitled buffer, the last content sniff's; else whichever of the
// four delimiters the first non-empty line has most of (tab, comma, semicolon,
// pipe win ties in that order). No path is read: the case-sensitive `.tsv` suffix
// test this used to start with gave a `.TSV` commas.
table_choose_delim :: proc(doc: ^Document) -> u8 {
	if d := doc_type_info(doc).delim; d != 0 {return d}
	if doc.type_sniff.delim != 0 {return doc.type_sniff.delim}
	buf: [RENDER_LINE_CAP]u8
	n := base.pt_read(&doc.pt, 0, buf[:min(len(buf), doc.pt.length)])
	DELIMS :: [4]u8{'\t', ',', ';', '|'}
	counts: [4]int
	pick :: proc(counts: [4]int) -> u8 {
		delims := DELIMS
		best := 0
		for i in 1 ..< 4 {if counts[i] > counts[best] {best = i}}
		return delims[best] if counts[best] > 0 else ','
	}
	for b in buf[:n] {
		if b == '\n' {
			if counts[0] + counts[1] + counts[2] + counts[3] > 0 {return pick(counts)}
			continue
		}
		for d, i in DELIMS {if b == d {counts[i] += 1}}
	}
	return pick(counts)
}

// Split one line into fields on `delim`: the VALUES, through base.csv_next_field,
// the one grammar (src/base/csv.odin carries it and why there is only one).
// Unquoted fields alias `line`; quoted ones are rebuilt. Temp-allocated.
//
// A thin view, deliberately. This, csv_field_into and csv_field_spans used to be
// three hand-written walks of two different grammars, and the cell editor took
// its value from one and its byte range from another -- 2026-12-09 audit T-01,
// where a click and a click-away on `5" pipe,steel,3` deleted `steel,3`.
csv_fields :: proc(line: string, delim: u8, allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, 0, 8, allocator)
	pos := 0
	for f in base.csv_next_field(line, delim, &pos) {
		append(&out, base.csv_field_value(line, f, allocator))
	}
	return out[:]
}

// The n-th field of `line`, unquoted, copied into `out`. ALLOCATION-FREE, and that
// is the whole reason it exists beside csv_fields rather than through it.
//
// The sort's pass runs over up to TABLE_SORT_MAX rows and wants exactly one field
// from each. csv_fields makes a [dynamic]string per line in the frame's temp
// arena, which nothing frees until the frame ends -- so at the ceiling one header
// click would leave well over a hundred megabytes of arena behind, permanently,
// since the temp allocator keeps its high-water mark. This walks the same grammar
// (quotes, "" escapes, a trailing delimiter meaning a final empty field) and writes
// one field -- through the same iterator, so it cannot come to read a different
// field than the draw shows.
//
// An absent field -- fewer fields on the line than `n` -- is EMPTY, matching what
// csv_fields' consumers see when they index past the end. For a sort key that is
// the right reading: a short row has no value in that column, and Sort_Item's
// `empty` then puts it at the end in both directions rather than sorting it as "".
//
// `out` must be able to hold a whole line; see table_sort_build's buffers for why
// a smaller one is not an option.
@(private = "file")
csv_field_into :: proc(line: string, delim: u8, n: int, out: []u8) -> string {
	s, _ := csv_field_into_ok(line, delim, n, out)
	return s
}

// csv_field_into, saying whether the line HAS field `n` at all -- an empty field
// and a missing one both read as "", and only table_filter_open needs to tell them
// apart (a filter on a column no row has).
csv_field_into_ok :: proc(line: string, delim: u8, n: int, out: []u8) -> (string, bool) {
	pos := 0
	for k := 0; ; k += 1 {
		f, ok := base.csv_next_field(line, delim, &pos)
		if !ok {return "", false} // no such field on this line
		if k == n {return base.csv_field_value_into(line, f, out), true}
	}
}

// table_max_col and table_cols_fitting used to live here, and both were DELETED
// on 2026-07-31 rather than adapted, because both were column COUNTS answering
// questions the grid no longer asks in columns:
//
//   table_max_col      the largest column index the view could start at. Its
//                      replacement is table_max_scroll_x, in pixels -- the
//                      scroll's bound is now a distance, not an index.
//   table_cols_fitting the h-scrollbar's thumb span, "how many columns fit".
//                      **This is the second of the two things the owner's report
//                      said the scroll was snapping to.** It was a column COUNT
//                      derived from a pixel measurement, paired with a pos that
//                      was a column INDEX; the two only agree when every column
//                      has the same width, so the thumb changed size as it moved.
//                      Its replacement is table_view_w -- the same unit as the
//                      pos and the max, which is the whole fix.
//
// Deleted rather than left unused for table_leftover_cells' reason, recorded at
// table_cols_layout: an uncalled procedure whose comments describe a rule the
// file no longer follows is worse than an absent one.

// A link inside a table cell, positioned in pixels (cells sit at arbitrary
// column x's, not the uniform text grid, so links here can't use Link_Hit).
Table_Link :: struct {
	x, y, w: f32, // underline rect; y is the text baseline
	text:    string, // the cell text the link offsets index (for resolution)
	link:    Link,
}

// Links in the visible cells, positioned to match table_draw's layout. Rebuilt
// per frame while Ctrl is held (or Show-links is on), like the editor's links.
table_links :: proc(doc: ^Document, text: ^plat.Text, px, char_w: f32, rows: int, width: f32, allocator := context.temp_allocator) -> []Table_Link {
	out := make([dynamic]Table_Link, 0, 8, allocator)
	if len(doc.table_widths) == 0 {return out[:]}
	// Data rows only. The sticky header's cells are not scanned: the design gives the
	// header click to sort, so a link there could never be reached anyway, and
	// producing one would put an underline in a band this proc's consumers
	// position by data-row index.
	p, pok := table_row_start(doc, 0)
	if !pok {return out[:]}
	delim := doc.table_delim if doc.table_delim != 0 else ','
	cols := table_cols_layout(doc, char_w, width, allocator)
	right := table_right(width)
	gw := table_gutter_w()
	buf: [RENDER_LINE_CAP]u8
	for r in 0 ..< rows {
		if !table_is_row_start(doc, p) {break}
		end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
		n := base.pt_read(&doc.pt, p, buf[:min(end - p, len(buf))])
		if n > 0 && buf[n - 1] == '\r' {n -= 1}
		fields := csv_fields(string(buf[:n]), delim, allocator)
		ry := table_row_baseline_y(px, r)
		for col in cols {
			if col.c >= len(fields) {continue}
			field := strings.clone(fields[col.c], allocator)
			// Both the cell's clip edge and the underline's origin come from
			// col.cells, the width the LAYOUT gave this column, rather than from
			// doc.table_widths[col.c] -- one producer for the x axis, as everywhere
			// else in this file. The two are the same number since the leftover
			// distribution was removed; while it existed the sample was the narrower
			// of the two, and reading it here left every link in a widened column
			// clipped short of where the draw put its glyphs.
			//
			// ...and the same alignment nudge the draw applies, so an underline in
			// a right-aligned column sits under its text rather than beside it.
			// Measured on the FULL field for both, which is what the draw draws
			// when the field fits; a field that does not fit is truncated by the
			// draw and the nudge collapses to zero for it either way.
			fcells := plat.text_cells(text, transmute([]u8)field, 0, .Doc)
			tx := table_cell_text_x(col) + table_cell_align_dx(col, fcells, char_w)
			cellright := min(table_cell_text_x(col) + f32(col.cells) * char_w, right)
			for l in links_scan(field, allocator) {
				// col0 = 0: `field` is the fragment, and `lcol` is used as an
				// offset from the field's own text x just below.
				lcol, lcells := plat.text_span_cells(text, field, l.start, l.len, 0, .Doc)
				lx := tx + f32(lcol) * char_w
				// Clipped at BOTH ends, and the left clip is new with pixel
				// scrolling: a cell scrolled under the sticky gutter is covered by
				// the gutter pass, but this rect is drawn by render_frame AFTER
				// table_draw returns, so an unclipped underline would be painted
				// over the row numbers -- and, worse, would still be clickable
				// there (table_link_hit reads exactly this rect). Clipping the rect
				// fixes the draw and the hit-test at once, which is why the rect is
				// clipped rather than the draw. `text`/`link` are untouched, so the
				// URL a partly-hidden link resolves to is still the whole URL.
				l0 := max(lx, gw)
				l1 := min(lx + f32(lcells) * char_w, cellright)
				if l1 > l0 {
					append(&out, Table_Link{x = l0, y = ry, w = l1 - l0, text = field, link = l})
				}
			}
		}
		// The same step the draw and table_row_start take, for the same reason: an
		// underline positioned by data-row index has to sit on the line that row
		// index resolves to, under a sort as much as without one.
		np, more, _ := table_row_next(doc, p, r + 1)
		if !more {break}
		p = np
	}
	return out[:]
}

// `row_h`, not the editor's line_h: the band a link is clickable in has to be the
// band its row was drawn in, and in the grid those are different numbers (26px
// design vs the font's line box). Passing line_h here made the top of a row's
// link band correct and the bottom of it short by the difference.
table_link_hit :: proc(links: []Table_Link, mx, my, px, row_h: f32) -> (Table_Link, bool) {
	for l in links {
		if mx >= l.x && mx < l.x + l.w && my >= l.y - px && my < l.y - px + row_h {
			return l, true
		}
	}
	return {}, false
}

// Draw the visible rows as a grid. `doc.table_cols` is set here (the column count
// this frame) so input can clamp horizontal scroll. Returns the byte offset just
// past the last visible row, for the byte-proportional scrollbar.
//
// `hover_col` is the header cell under the pointer, or TABLE_SORT_NONE. Passed in
// rather than resolved here because the live cursor position lives on the platform
// window and this file is one layer below it -- and because the caller has to ask
// table_header_hover_col anyway for the cursor shape, so asking twice would be two
// chances for the drawn affordance and the pointer to disagree about the same
// pixel.
table_draw :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, text: ^plat.Text, doc: ^Document, px, char_w: f32, rows: int, width, height: f32, hover_col := TABLE_SORT_NONE) -> (bottom: int) {
	delim := doc.table_delim if doc.table_delim != 0 else ','
	row_h := table_row_h(px)
	right := table_right(width)
	bottom = doc.top

	// Column widths come from a one-time sample (table_compute_widths), NOT from
	// the currently-visible rows, so columns don't shift as you scroll different
	// rows (a wider header, then narrower data) into view.
	if len(doc.table_widths) == 0 || doc.table_widths_at != {char_w, px} {table_compute_widths(doc, text, char_w, px)}
	table_widths_cover_visible(doc, text, rows)
	colw := doc.table_widths
	doc.table_cols = len(colw)
	cols := table_cols_layout(doc, char_w, width)
	// Where the table ENDS, from the one x-axis producer rather than by re-summing
	// the widths here. Every band below stops at it; beyond it is plain canvas.
	// See table_content_right, and table_cols_layout for why the left edge and the
	// right edge answer this question differently.
	cright := table_content_right(cols, width)

	// The header's fields, fetched HERE rather than at the sticky-header pass at
	// the bottom of this proc, because two passes now need them and one bounded
	// pt_read at offset 0 is what "sticky" already costs -- paying it twice would
	// be two chances for the malformed test and the drawn header to disagree about
	// how many columns the file declares.
	head := table_header_fields(doc)

	// Pass 1: parse the visible DATA rows. Starts at table_row_start(doc, 0), the
	// same producer the hit-test resolves through, so what is drawn at row r and
	// what a click at row r edits are the same line by construction rather than
	// by two walks agreeing.
	Row :: struct {
		fields: []string,
		marked: bool, // a row of the block (table_block)
		here:   int, // the column of the current cell in this row, or -1
	}
	cur, has_cur := table_cur(doc)
	blk, has_blk := table_block(doc)
	has_blk &&= blk.many && !doc.table_editing
	// The absolute data-row index of each visible row, from the one producer, for
	// the band's parity and (group B) the row-number gutter. Asked ONCE for the
	// whole screen -- see table_abs_rows for the measurement that made a per-row
	// call untenable. Indexed by visible row r, and len(absn) == rows >= len(vis)
	// by construction, so every row the passes below draw has an entry.
	absn := table_abs_rows(doc, rows)
	vis := make([dynamic]Row, 0, rows, context.temp_allocator)
	if p, pok := table_row_start(doc, 0); pok {
		bottom = p
		for r in 0 ..< rows {
			if !table_is_row_start(doc, p) {break}
			end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
			// table_row_shown_line: the read the cell menu's Copy Cell and Copy Row
			// make too, so what they copy is what this paints.
			line := table_row_shown_line(doc, p)
			append(&vis, Row{csv_fields(line, delim), has_blk && table_block_has(doc, blk, p, blk.c0), cur.col if has_cur && !cur.head && cur.p == p else -1})
			bottom = max(bottom, end)
			// Through table_row_next, which is table_row_start's own step. This
			// loop used to advance with `p = end + 1` and a comment saying it was
			// the same walk the hit-test performs -- true, and false the moment a
			// sort existed, since under a permutation the next visible row is not
			// the next line. Now the draw and the producer step through one
			// procedure and cannot disagree about it.
			np, more, _ := table_row_next(doc, p, r + 1)
			if !more {break}
			p = np
		}
	} else {
		bottom = doc.pt.length // a header with nothing under it: the whole file is on screen
	}

	// Zebra banding, in place of the per-column vertical rules this draw used to
	// emit (the design: a rule per column is "8 extra quads per screen and it makes the
	// grid louder than the data"). One quad per banded row, from the window's left
	// edge to the TABLE's right edge -- so the band reads as a row rather than as a
	// box around the text, and stops where the data does rather than trailing a few
	// hundred pixels of empty color to the scrollbar (the owner, live use, v0.34.1).
	// table_cols_layout's comment has the full argument for why those two edges
	// answer differently.
	//
	// Parity rides the row's ABSOLUTE position in the file (table_abs_rows), not
	// its visible index. It used to ride the visible index because the absolute
	// one could not be had without counting newlines from byte 0 -- unbounded on a
	// multi-GB CSV, and exactly what the viewport-first rule forbids. Line_Index's
	// sparse checkpoints removed that constraint, and the visible symptom they
	// removed with it is the bands inverting whenever the view scrolled by an odd
	// number of rows.
	//
	// The FALLBACK to `r % 2` is the one place in this draw allowed to guess at a
	// refused row, and only because a band carries no information: a wrong band is
	// a cosmetic hiccup, where a wrong row NUMBER is a lie about which line the
	// reader is looking at. The gutter below therefore draws nothing on the same
	// refusal this line papers over -- deliberately different answers to the same
	// question, for two things with very different costs of being wrong.
	//
	// Either way the unbanded rows are the EVEN ones, so data row 0 -- directly
	// under the header rule -- sits on the page, which is the parity the design's
	// screenshot shows and the one tg_appearance pins.
	zebra := g_theme[.Table_Zebra]
	for _, r in vis {
		if table_row_band(absn, r) == 0 {continue}
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, table_row_rect_y(px, r)}, size = {cright, row_h}, color = zebra}})
	}

	// The block of cells, over the bands and under the text. The current cell is a part
	// of it and stays on the page, so that the frame around it stands out.
	in_block :: proc(b: Table_Block, r: Row, c: int) -> bool {return r.marked && c >= b.c0 && c <= b.c1 && c != r.here}
	for col in cols {
		for row, r in vis {
			if !in_block(blk, row, col.c) {continue}
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {col.x, table_row_rect_y(px, r)}, size = {min(col.w, right - col.x), row_h}, color = g_theme[.Selection_Doc]}})
		}
	}

	// Pass 2: the cell text, column by column.
	fg := g_theme[.Text_Primary]
	dim := g_theme[.Text_Muted] // TABLE_EMPTY_CELL's comment records why not Text_Dim
	for col in cols {
		for row, r in vis {
			// A field this row does not have is MISSING, not empty -- a malformed
			// row, which the design marks with a warning bar on the row's left edge
			// (group C). Skipping it here is what keeps the em dash meaning
			// "empty, and we know it" instead of meaning "short row".
			if col.c >= len(row.fields) {continue}
			field := row.fields[col.c]
			color := fg
			// Measured after any truncation, never before: the alignment nudge
			// below is computed from what is actually DRAWN. Truncating first is
			// also what keeps the cut LEFT-anchored in a right-aligned column --
			// see table_cell_align_dx.
			cells := 0
			if len(field) == 0 {
				field, color = TABLE_EMPTY_CELL, dim
				cells = plat.text_cells(text, transmute([]u8)field, 0, .Doc)
			} else {
				fb := transmute([]u8)field
				// Both col0 = 0, and they must match each other: this is the
				// measure/inverse pair for the same field, and a tab inside it
				// would be cut at the wrong byte if the two disagreed.
				cells = plat.text_cells(text, fb, 0, .Doc)
				if cells > col.cells { // truncate an over-wide field
					cut := plat.text_bytes_for_cells(text, fb, col.cells, 0, .Doc)
					field = field[:cut]
					cells = col.cells
				}
			}
			tx := table_cell_text_x(col) + table_cell_align_dx(col, cells, char_w)
			plat.text_draw(gfx, text, field, tx, table_row_baseline_y(px, r), px, theme_on_selection(color) if in_block(blk, row, col.c) else color, .Doc)
		}
	}

	// The cell being edited: its text, a selection in it and a caret, in a box over the
	// value (table_edit_box; the press in it reads the same box). LEFT-aligned even in a
	// right-aligned column: right-aligning an input field would walk the whole text one
	// cell left on every keystroke. The committed value takes the column's alignment on
	// the next frame.
	if doc.table_editing {
		if b := table_edit_box(doc, text, px, char_w, width, rows); b.ok {
			buf := doc.table_edit_buf[:]
			at :: proc(text: ^plat.Text, buf: []u8, b: Table_Edit_Box, i: int, char_w: f32) -> f32 {
				return b.tx + f32(plat.text_cells(text, buf[b.off:clamp(i, b.off, b.end)], 0, .Doc)) * char_w
			}
			// The box is the page: on a fill of its own the selected text is hard to see, and
			// in high contrast both fills are the one highlight color.
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Bg_Base]}})
			plat.text_draw(gfx, text, string(buf[b.off:b.end]), b.tx, b.base_y, px, g_theme[.Text_Bright], .Doc)
			if doc.table_edit_sel != 0 {
				other := doc.table_edit_caret + doc.table_edit_sel
				lo, hi := clamp(min(doc.table_edit_caret, other), b.off, b.end), clamp(max(doc.table_edit_caret, other), b.off, b.end)
				x0, x1 := at(text, buf, b, lo, char_w), at(text, buf, b, hi, char_w)
				plat.quads_draw(gfx, qp, []plat.Quad{{pos = {x0, b.y}, size = {x1 - x0, b.h}, color = g_theme[.Selection_Doc]}})
				plat.text_draw(gfx, text, string(buf[lo:hi]), x0, b.base_y, px, theme_on_selection(g_theme[.Text_Bright]), .Doc)
			}
			caret := plat.Quad{pos = {at(text, buf, b, doc.table_edit_caret, char_w), b.y + sx(4)}, size = {sx(2), b.h - 2 * sx(4)}, color = g_theme[.Caret]}
			plat.quads_draw(gfx, qp, []plat.Quad{caret})
			caret_drawn(caret.pos.x, caret.pos.y, caret.size.x, caret.size.y)
			table_frame_draw(gfx, qp, {b.x, b.y, b.w, b.h})
		}
	}

	// The row-number gutter (the design: "56px right-aligned gutter"), LAST of the row
	// passes rather than first, and now a COVER STRIP.
	//
	// The reordering is what pixel scrolling costs. The gutter is sticky -- it
	// carries the row's identity, so it must not pan -- while the cells now slide
	// under it by any number of pixels (doc.table_hscroll_px), so the leftmost
	// column's glyphs genuinely land inside the gutter's 56px. There is no scissor
	// rect in this renderer (see md_preview_clip): clipping IS painting over, which
	// is the same convention the sticky header below rests on. Drawn first, as it
	// used to be, a scrolled cell's text was painted on top of the row numbers.
	//
	// Each row's strip is repainted in its OWN band color, through table_row_band
	// -- the parity producer the zebra pass reads -- so a cover can never come back
	// a different color from the band it covers. Bg_Base for an unbanded row is
	// the canvas the frame was cleared to (doc_canvas_clear), not a second opinion
	// about what the page color is.
	//
	// the design's MALFORMED-ROW MARK rides along here for a mechanical reason: it is a
	// 2px bar at x = 0, inside the strip, so a cover painted after it would erase
	// it. It is still over the band and under nothing, which is all its placement
	// ever required.
	//
	// "a row with the wrong field count gets a 2px warning bar on its left edge and
	// stays in place. Silently dropping data in a data viewer is the worst possible
	// failure." STAYS IN PLACE is the load-bearing half -- nothing above filters
	// `vis`, and nothing may start.
	//
	// AT x = 0, the row's own left edge, and not at the gutter's right edge where it
	// would sit between the numbers and the first cell. Three reasons, in order of
	// weight:
	//
	//   - x = 0 IS the row's left edge. The zebra band and the header band both span
	//     from 0 for the same reason (a band that starts 56px in reads as a box
	//     around the data, not as a row), so the row the mark belongs to begins
	//     there. The design says "on its left edge", and the gutter is part of the row.
	//   - a 2px vertical bar at the gutter/cell boundary, repeated down the screen,
	//     is a COLUMN RULE. The design deleted those in this very view ("8 extra quads per
	//     screen and it makes the grid louder than the data"), and re-introducing one
	//     as the malformed mark would read as grid furniture -- exactly the thing a
	//     warning must not look like.
	//   - it cannot collide with the row number. The number is right-aligned to
	//     gutter_w - TABLE_CELL_PAD_X, so at 56px and 10px padding a label would have
	//     to be ~44px wide before its left edge reached the bar. The gutter's own
	//     comment records what happens past that (a six-digit number runs left to the
	//     window edge rather than truncating, which would change which row it names);
	//     at that point it overlaps the bar. A cosmetic overlap at a million rows,
	//     against a mark that is either at the row's edge or in the middle of it at
	//     every row count.
	//
	// A REFUSED row draws NO NUMBER. table_abs_rows hands back TABLE_ABS_NONE
	// when the file's numbering cannot be answered -- the background index has not
	// reached the row, the buffer was edited at or below it, or a file source's read
	// faulted -- and a plausible-looking wrong row number is worse than a blank,
	// because the reader has no way to tell it apart from a right one. This is
	// the project notes Shape A, and blank is the honest answer.
	//
	// That refusal used to be MUCH wider than it is now, and the difference is
	// worth stating here because this gutter is what made it visible: nothing
	// raised Line_Index.edit_floor once an edit had lowered it, and doc_save does
	// not re-index, so editing one cell blanked every row number below it for the
	// life of the tab -- including after a save, the moment a user would most
	// expect them back. Fixed at the source rather than here: once the index is
	// finished the checkpoints are repaired into document coordinates on every
	// edit (Line_Index.ckpt_doc, doc.odin), so an edit and a save now leave the
	// numbering intact. What still refuses is genuinely unanswerable -- the worker
	// has not reached the row, the edit raced the initial scan, a huge paste left
	// two checkpoints further apart than CKPT_SCAN_CAP, or a file source's read was refused.
	// Guessing in any of those would be exactly the Shape A the flag exists to
	// prevent.
	//
	// Text_Muted, not the Text_Dim the design literally names, and the reasoning is
	// TABLE_EMPTY_CELL's applied to a second case. Text_Dim is theme.odin's
	// disabled-only tier (2.9:1 Dark / 2.8:1 Light, below the AA floor); the
	// exemption it rests on is that a disabled control's dimness is redundant with
	// the control not responding. A row number is not redundant with anything --
	// the design's own justification for the gutter is that "counting rows by hand is the
	// gap", so the number IS the information, and a reader who cannot resolve it
	// has lost the whole feature. themetest's Text_Dim allowlist already holds
	// table.odin at zero for precisely this argument (it was raised as a review
	// finding against the em dash and the dash was moved off Text_Dim), and the
	// editor's own line-number gutter has always drawn in Text_Muted. Three
	// precedents, one answer. Recorded here because the batch-18 plan recommended
	// Text_Dim and this deviates from it deliberately.
	//
	// Text_Secondary on the current row is the design's, kept as written: that role
	// clears AA in both themes, so it is a legitimate brightening rather than a
	// second dim tier. "Current" is the row of the current cell.
	cur_box, cur_ok := table_cur_rect(doc, px, char_w, width, rows)
	cur_row := -1
	if cur_ok && has_cur && !cur.head && !cur.below {cur_row, _ = table_row_at_y(px, cur_box.y + 1)}
	{
		num_fg := g_theme[.Text_Muted]
		cur_fg := g_theme[.Text_Secondary]
		warn := g_theme[.Warning]
		zeb := g_theme[.Table_Zebra]
		bg := doc_canvas_clear()
		ww := sx(TABLE_WARN_W_96)
		gw := min(table_gutter_w(), cright)
		for row, r in vis {
			ry := table_row_rect_y(px, r)
			plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, ry}, size = {gw, row_h}, color = zeb if table_row_band(absn, r) != 0 else bg}})
			if table_row_malformed(len(row.fields), len(head)) {
				plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, ry}, size = {ww, row_h}, color = warn}})
			}
			if absn[r] == TABLE_ABS_NONE {continue}
			// 1-based, because a reader counts from one. It coincides with the
			// FILE's line number (data row 0 is line 1, the header being line 0),
			// which is a convenience rather than a second meaning: both readings
			// name the same row.
			label := fmt.tprintf("%d", absn[r] + 1)
			w := f32(plat.text_cells(text, transmute([]u8)label, 0, .Doc)) * char_w
			// Right-aligned to the gutter's inner edge, and CLAMPED AT 0 rather
			// than truncated. Cutting digits off a row number silently changes
			// which row it names -- 10432 truncated to 1043 is not a shortened
			// label, it is a different row -- so a number too wide for 56px runs
			// left to the window edge and then keeps its full value, encroaching
			// on the first cell's left padding instead. That is a cosmetic
			// collision at six digits and up; a truncated number would be a lie at
			// every zoom level.
			gx := max(f32(0), table_gutter_w() - TABLE_CELL_PAD_X - w)
			color := num_fg
			if r == cur_row {color = cur_fg}
			plat.text_draw(gfx, text, label, gx, table_row_baseline_y(px, r), px, color, .Doc)
		}
	}

	// The sticky header, LAST -- after every content pass, which is what makes it
	// sticky. There is no scissor facility here (see md_preview_clip): clipping is
	// a cover strip painted over the content, so painting the band and its rule
	// after the rows is both the convention and the guarantee that no row's
	// ascenders can reach up into the header's band on a zoomed font.
	//
	// Line 0 is read every frame regardless of doc.top -- one bounded pt_read at
	// offset 0, which is what "sticky" costs. Fetched FIRST and checked before
	// anything is drawn (F9): table_header_fields returns nil for an empty
	// document, and the band + rule used to be emitted unconditionally ahead of
	// this check, so opening a zero-length .csv drew a bare 30px raised band with
	// a rule over a page that had nothing else on it. Nothing to be sticky ABOVE
	// is nothing to draw.
	if len(head) > 0 {
		// To cright, not to `right`: the header band is a band like the zebra's and
		// stops where the table does. See table_cols_layout.
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, table_grid_top()}, size = {cright, table_header_h(px)}, color = g_theme[.Bg_Raised]}})
		// The header's two hit regions, from the one producer. Read here for the
		// hover lift and again below for the chevron; the press and the pointer
		// shape read the same procedure through table_header_at, which is what
		// makes the drawn mark and the clickable one the same rectangle.
		hcells := table_header_layout(doc, char_w, width, px, hover_col)
		// The HOVER LIFT, over the band and under the rule, the text and the arrow.
		// Bg_Hover is the design's role for exactly this ("hover fill for any tab, menu
		// row, settings row or palette row"), so a hovered header reads as the same
		// kind of thing as every other hoverable row in the app -- which is the
		// whole point: the reader has met this signal elsewhere. The cell rect is
		// the layout's `body`, so the lift covers precisely the pixels that sort.
		if hover_col != TABLE_SORT_NONE {
			for hc in hcells {
				if hc.c != hover_col {continue}
				plat.quads_draw(gfx, qp, []plat.Quad{{pos = {hc.body.x, hc.body.y}, size = {hc.body.w, hc.body.h}, color = g_theme[.Bg_Hover]}})
				break
			}
		}
		hy := table_header_baseline_y(px)
		// Whether a precedence digit is live is asked PER COLUMN, below, inside the
		// loop. It used to be asked once for the whole pass, from
		// table_sort_digits_shown -- one document-wide answer handed to every
		// column's label reserve -- and that is what took a cell off every header
		// name in the grid the moment a second key appeared. table_sort_digit_col
		// carries the argument. The label's reserve and the mark producer further
		// down still read the SAME predicate, which is what keeps the digit out of
		// the label's own cells; they just read it per column now.
		for col in cols {
			if col.c >= len(head) {continue}
			field := head[col.c]
			if len(field) == 0 {continue} // a nameless column: leave it blank, don't dash a header
			// The LABEL's box, not the cell's: the arrow's slot is reserved off the
			// right end BEFORE the truncation, which is what stops a name that fills
			// its column having the triangle painted through it. See
			// table_header_label_col -- the nudge below reads the same narrowed box,
			// because a right-aligned header pushed to the cell's right inner edge
			// would otherwise land under the arrow no matter how short it was.
			lab := table_header_label_col(col, char_w, px, table_sort_digit_col(doc, col.c))
			// fcells, not hcells: that name is already the layout slice above (the
			// header's two hit regions), and this is an unrelated int -- the
			// field's own width in cells -- thirty lines inside its loop. Through
			// table_header_label_text, the producer the header-fit seam test asks.
			fcells: int
			field, fcells = table_header_label_text(text, field, lab)
			// The header takes its column's alignment, so a right-aligned numeric
			// column reads as ONE column rather than as a left-aligned label with
			// right-aligned numbers wandering away underneath it.
			// Text_Bright, the role the design gives to "active tab label, titles" --
			// the header is now a real header and the previous draw made no
			// distinction at all: both branches of its `hl` resolved to
			// Text_Primary, so the "highlighted" header row was a no-op.
			hx := table_cell_text_x(lab) + table_cell_align_dx(lab, fcells, char_w)
			// (on_hover: in high contrast the hover lift is COLOR_HIGHLIGHT, and the
			// label, the arrow and the chevron on it are COLOR_HIGHLIGHTTEXT.)
			plat.text_draw(gfx, text, field, hx, hy, px, on_hover(col.c == hover_col, g_theme[.Text_Bright]), .Doc)
		}
		// The design's "click to sort with an accent arrow", the precedence digit beside it,
		// and the DIMMED preview of the arrow on a hovered column. EVERY sorted
		// column draws its own arrow, at ITS OWN key's direction.
		//
		// All three come out of table_sort_mark, which is the producer: this loop
		// decides nothing about which columns are marked, which way an arrow points,
		// or where either mark lands. The ghost lands in exactly the slot the solid
		// arrow will occupy because it IS the same rectangle -- an affordance that
		// moved once the click landed would be worse than none.
		//
		// Drawn after the header text. It no longer overlaps it -- the slot above is
		// reserved, digit included -- but the ordering is free and a header whose
		// name somehow reached the slot would lose to the mark rather than hide it.
		{
			for col in cols {
				m, has := table_sort_mark(doc, col, char_w, px, right, hover_col)
				if !has {continue}
				color := on_hover(col.c == hover_col, g_theme[.Accent])
				if m.ghost {
					// Straight alpha over whatever is behind it (quads.odin binds a
					// SRC_ALPHA blend), so the ghost is the accent at reduced weight
					// rather than a second color role that would have to be added to
					// every theme and kept in step with Accent by hand.
					color[3] *= TABLE_ARROW_GHOST_A
				}
				// Quads, not a glyph. The document face is the user's monospace font
				// and nothing guarantees it has U+25B2/U+25BC -- a missing glyph is a
				// tofu box or nothing at all, and "nothing at all" would leave the
				// sorted column indistinguishable from the others, which is the one
				// thing this mark exists to prevent. Four stacked bars are a triangle
				// at any font, any DPI and any theme.
				table_sort_arrow(gfx, qp, m.arrow, m.up, color)
				if m.rank == 0 {continue}
				// The DIGIT is a glyph where the arrow is quads, and the difference is
				// the guarantee rather than a preference: '1' and '2' are ASCII, which
				// every face able to render a CSV at all can draw, while U+25B2 is
				// not. What the arrow's comment forbids is depending on a glyph
				// nothing guarantees -- not drawing text.
				//
				// One byte, formatted by hand rather than through tprintf, because
				// this runs once per sorted visible column per frame; the #assert is
				// what keeps that shortcut honest if the cap ever moves.
				#assert(TABLE_SORT_KEYS_MAX <= 9)
				d := [1]u8{'0' + u8(m.rank)}
				// Accent, the arrow's own color, and m.digit_y -- the header's own
				// text baseline, named on the mark rather than read off `hy` here,
				// so this draw computes no coordinate of its own either. The digit
				// is part of the mark rather than a second annotation, and it sits
				// on the line every other character in this band sits on.
				plat.text_draw(gfx, text, string(d[:]), m.digit_x, m.digit_y, px, color, .Doc)
			}
		}
		// The menu chevron, on the hovered column only (table_header_layout decides
		// which that is, and whether it fits). Drawn from `hc.chevron` with no
		// arithmetic of its own -- the whole point of this task is that the drawn
		// rectangle and the clickable one are the same numbers.
		//
		// Text_Muted rather than Accent: Accent is spoken for by the sort arrow
		// immediately to its left, and two accent marks side by side would say the
		// column was doing two things. The chevron is chrome that answers "there is
		// more here", so it takes the quiet text role and lets the arrow keep the
		// color that carries meaning.
		for hc in hcells {
			if !hc.has_chev {continue}
			table_chevron(gfx, qp, hc.chevron, on_hover(true, g_theme[.Text_Muted]))
		}
		// The gutter's cover strip, in the header band -- the same clip the row pass
		// applies, for the same reason. A column scrolled part-way under the gutter
		// has its NAME and its sort arrow in the header band at the same negative
		// offset its cells have in the rows, and leaving the header uncovered would
		// make the sticky 56px look sticky on the data and porous on the heading.
		// Bg_Raised because that is what the band under it is.
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, table_grid_top()}, size = {min(table_gutter_w(), cright), table_header_h(px)}, color = g_theme[.Bg_Raised]}})
		// A 1px Border_Strong rule beneath it, LAST so it survives both cover
		// strips and any descender from a tall header name. Border_Strong and not
		// Border_Subtle: this is the one boundary in the grid now that the column
		// rules are gone, and the design names "table header rule" as what Border_Strong is
		// for. hairline() so it stays one device pixel at 125%/150% instead of
		// straddling two and rasterizing blurry. To cright, with the band it underlines.
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, table_grid_top() + table_header_h(px) - hairline()}, size = {cright, hairline()}, color = g_theme[.Border_Strong]}})
	}

	// The current cell's frame, a header's name included. Over the header and the
	// numbers: table_cur_rect has clipped it to what shows of the cell.
	if cur_ok && !doc.table_editing {table_frame_draw(gfx, qp, cur_box)}

	// The design's summary row, LAST of all: "row count, column count, active sort -- the
	// questions you actually have about a CSV, in the place you already look for
	// file facts."
	//
	// A band of its own above the status bar rather than a cell IN the status bar.
	// The status bar is the document's (encoding, line ending, caret position) and
	// is the same in every view; these are the grid's, and they stop being true the
	// moment the view is toggled off. table_visible_rows already reserves this strip
	// out of the row budget, so nothing is drawn under it and nothing hit-tests into
	// it -- see that procedure for why the reservation is there and not here.
	//
	// It sits above the HORIZONTAL SCROLLBAR's strip now, not across it. Both bands
	// are pinned to the same bottom edge and both were laid out from it
	// independently, so the bar was painted through the summary's text (the owner, live
	// use, v0.34.0); table_bottom_band_h reserves the pair and table_summary_y is
	// measured off it.
	//
	// Bg_Raised and a rule ABOVE it, mirroring the sticky header's fill and its rule
	// BELOW: the two bands bracket the data, which is what makes a strip read as
	// chrome rather than as one more row of the table.
	//
	// THE ONE BAND THAT STILL SPANS THE FULL WIDTH, deliberately, while the zebra
	// and the header now stop at cright (2026-07-31). It is not a row of the table
	// -- it is a strip of chrome directly above the status bar, and it reads as one
	// only if it behaves like one. Two concrete consequences settle it: a
	// full-width strip matches the status bar it sits on top of, where a strip
	// clipped to the columns would read as a fourth row of a three-column table;
	// and its TEXT is not bounded by the columns at all (`1,000 rows · 1 column ·
	// sorted by Date desc · click to clear` is far wider than a one-column CSV), so
	// a band clipped to cright would leave its own words -- and the clickable run
	// among them -- hanging off the end of it.
	{
		sm := table_summary_layout(doc, text, height, px, char_w)
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, sm.y}, size = {right, sm.h}, color = g_theme[.Bg_Raised]}})
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {0, sm.y}, size = {right, hairline()}, color = g_theme[.Border_Strong]}})
		// Text_Muted, the same tier the row-number gutter and the em dash take, and
		// for the third time the same argument: this is live content that has to be
		// readable, not a disabled control, so Text_Dim's below-AA exemption does not
		// cover it.
		base_y := sm.y + px + f32(int((sm.h - line_height(px)) * 0.5))
		if !sm.clearable {
			plat.text_draw(gfx, text, sm.text, sm.x, base_y, px, g_theme[.Text_Muted], .Doc)
		} else {
			// The `sorted by ... · click to clear` run is a control, so it is drawn
			// as one: Text_Secondary against the muted rest of the line, the same
			// brightening the row-number gutter gives the current row, and a role
			// that clears AA in both themes.
			//
			// TWO DRAWS AT THE TWO x's THE LAYOUT PRODUCED, not one draw with the
			// bright run painted over it: glyph coverage alpha-blends, so overdrawing
			// would leave every antialiased edge carrying the muted color underneath
			// and the run would read as slightly bolder than it is. Both origins come
			// out of sm, so the split cannot land anywhere the hit-test does not
			// expect -- sm.clear_x IS where the bright text starts, by construction.
			plat.text_draw(gfx, text, sm.head, sm.x, base_y, px, g_theme[.Text_Muted], .Doc)
			plat.text_draw(gfx, text, sm.clear_text, sm.clear_x, base_y, px, g_theme[.Text_Secondary], .Doc)
		}
	}
	return
}

// The sort direction mark: a solid triangle built from stacked bars, pointing up
// for ascending, drawn into the rectangle table_sort_arrow_rect produced.
//
// ARROW_STEPS bars rather than a real triangle because the renderer draws quads and
// only quads (the project rules layer boundary: "renderer -- quads only"). Four is enough
// that the staircase is invisible at 10-16px and few enough that a sorted header
// costs four quads, not a mesh.
//
// It takes the RECT rather than an x/y/w triple so that the one producer's answer
// is passed around whole -- a caller cannot hand it three of the four numbers from
// the layout and the fourth from somewhere else -- and it takes the COLOR because
// the hover ghost is the same triangle at a lower alpha, and a `dim: bool` here
// would put a second policy decision inside a drawing primitive.
@(private = "file")
TABLE_ARROW_STEPS :: 4

// The hover ghost's alpha, as a fraction of the solid arrow's. Low enough that it
// cannot be mistaken for a live sort at a glance -- the reader must be able to see
// which column IS sorted while hovering a different one -- and high enough to read
// against Bg_Hover in both themes.
TABLE_ARROW_GHOST_A :: f32(0.45)

@(private = "file")
table_sort_arrow :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, a: Table_Arrow, up: bool, col: [4]f32) {
	h := max(hairline(), f32(int(a.h / TABLE_ARROW_STEPS)))
	for i in 0 ..< TABLE_ARROW_STEPS {
		// Widest at the base, narrowest at the tip; `up` only decides which end the
		// tip is at, so one expression covers both directions.
		k := f32(i if up else TABLE_ARROW_STEPS - 1 - i)
		bw := a.w * (k + 1) / TABLE_ARROW_STEPS
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {a.x + (a.w - bw) * 0.5, a.y + f32(i) * h}, size = {bw, h}, color = col}})
	}
}

// The menu chevron: two stacks of square bars stepping inward from each end of
// the rect and meeting at the bottom middle -- a hollow "v".
//
// HOLLOW, where the sort arrow is solid, and that is the one thing this mark has
// to get right: it is drawn a few pixels from a solid triangle that means
// "descending", and a filled chevron would be a second solid triangle saying
// something else entirely. Quads only, for the reason table_sort_arrow records.
//
// Takes the RECT whole, like table_sort_arrow, and derives the bar size from it
// rather than calling table_chev_th() again -- so a rect that came from anywhere
// but table_header_layout would draw a visibly wrong mark instead of a correct one
// in the wrong place.
@(private = "file")
table_chevron :: proc(gfx: ^plat.Gfx, qp: ^plat.Quad_Pipeline, r: Table_Rect, col: [4]f32) {
	th := max(hairline(), f32(int(r.w / f32(2 * TABLE_CHEV_STEPS - 1))))
	for i in 0 ..< TABLE_CHEV_STEPS {
		y := r.y + f32(i) * th
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {r.x + f32(i) * th, y}, size = {th, th}, color = col}})
		plat.quads_draw(gfx, qp, []plat.Quad{{pos = {r.x + r.w - th - f32(i) * th, y}, size = {th, th}, color = col}})
	}
}

// --- in-cell editing -------------------------------------------------------

// Raw byte spans of each field in `line` (quotes included), so an edit can
// replace exactly one field's source text. The third view over
// base.csv_next_field, beside csv_fields and csv_field_into -- the span and the
// value of a field come out of ONE walk, which is the whole of the T-01 fix.
@(private = "file")
csv_field_spans :: proc(line: string, delim: u8, allocator := context.temp_allocator) -> []base.Csv_Field {
	out := make([dynamic]base.Csv_Field, 0, 8, allocator)
	pos := 0
	for f in base.csv_next_field(line, delim, &pos) {append(&out, f)}
	return out[:]
}

// Serialize a cell value back to CSV: quote (and "" -escape) only if it contains
// the delimiter, a quote, or a newline -- or when `force_quote`, which the commit
// passes for a field that WAS quoted, so a quote-all export keeps its style on
// the cells that are edited (T-02: an edit used to strip the quotes).
csv_serialize :: proc(value: string, delim: u8, force_quote := false, allocator := context.temp_allocator) -> string {
	needs := force_quote
	for i in 0 ..< len(value) {
		if needs {break}
		if value[i] == delim || value[i] == '"' || value[i] == '\n' || value[i] == '\r' {needs = true;break}
	}
	if !needs {return value}
	sb := strings.builder_make(allocator)
	strings.write_byte(&sb, '"')
	for i in 0 ..< len(value) {
		if value[i] == '"' {strings.write_byte(&sb, '"')}
		strings.write_byte(&sb, value[i])
	}
	strings.write_byte(&sb, '"')
	return strings.to_string(sb)
}

// Why a cell that exists on screen will not open for editing. `.None` covers
// both "it opened" and "there is no cell there" (a press on the gutter, past the
// last field, below the last row) -- those are silent, like any click on nothing.
// The other two are refusals the user has to be TOLD about, because the cell is
// right there and pressing it doing nothing reads as a broken grid.
Table_Cell_Refusal :: enum u8 {
	None,
	// The field opens a quote that does not close on this physical line: the
	// record continues on the next one, which the grid does not model. Editing it
	// used to rewrite the field without its opening quote (T-02), turning one
	// multi-line record into two malformed ones for every real CSV parser.
	Open_Field,
	// The line is longer than RENDER_LINE_CAP, so every read of it here is a
	// prefix. Shape A (the project notes): the field straddling the cap would be
	// edited as though the line ended there, and the commit would leave the old
	// tail glued on after the new value (T-13).
	Line_Too_Long,
	// The row BEGINS inside a quote opened on an earlier line: it is the second (or
	// later) physical line of one multi-line record, drawn as a row of its own.
	// Its "fields" are not fields -- the first one is the tail of a quoted value --
	// so a commit there spliced a re-quoted value into the middle of the record
	// (review of this batch: `line2"` edited to `line2X` left an unclosed quote that
	// swallowed the rest of the file in any CSV reader). See Table_Quote_Scan.
	Continuation,
	// Whether the row is a continuation is not known YET: reaching it means scanning
	// further than one click may (table_quote_step). The scan has moved on by that
	// much, so pressing again gets further; nothing is guessed meanwhile.
	Quote_Pending,
	// ...or cannot be known: the row is past table_quote_cap, or a file source's read
	// faulted during the scan. Refused for the life of the view, not guessed.
	Quote_Unknown,
}

// What the click path shows for a refusal. One place, so the wording and the
// enum cannot drift; "" for .None.
table_cell_refusal_note :: proc(why: Table_Cell_Refusal) -> string {
	switch why {
	case .None:
	case .Open_Field:
		return "This cell continues on the next line. Edit it in the text view."
	case .Line_Too_Long:
		return fmt.tprintf("This row is longer than %d bytes. Edit it in the text view.", RENDER_LINE_CAP)
	case .Continuation:
		return "This row continues a multi-line record. Edit it in the text view."
	case .Quote_Pending:
		return "Still checking earlier rows for multi-line records. Try again in a moment."
	case .Quote_Unknown:
		return "This row cannot be checked for multi-line records. Edit it in the text view."
	}
	return ""
}

// --- multi-line records: where does each row begin? -----------------------
//
// THE GRID DRAWS ONE ROW PER PHYSICAL LINE, and a quoted CSV value may contain a
// newline, so one record can be several rows. Whether a row begins inside such a
// record is not a property of the row: it is the open-quote state carried from
// the FIRST BYTE OF THE FILE, through every line before it. Parsing a row on its
// own -- what the cell editor did -- reads `line2",c` as a field `line2"` and a
// field `c`, and a commit to the first one wrote `line2X` with the closing quote
// gone. Nothing local to the row can see that; only the carry can.
//
// So the carry is a scan, from byte 0, with base.csv_scan -- and cached, because a
// click on row 90,000 must not re-read the file from the top:
//
//   front/mode  the furthest offset scanned and the state there.
//   ckpts       the state at every TABLE_QSCAN_STRIDE boundary below `front`, so a
//               question about an EARLIER row re-reads at most one stride.
//
// Invalidated where the sort's offsets are (table_quote_invalidate): a write at
// `at` cannot change the state at or before `at`, and can change it anywhere after,
// so everything past `at` is dropped and `front` falls back to the last checkpoint
// at or below it. That is "pull the cached point back to the write" made exact:
// the state at any offset is a function of the bytes before it, so a checkpoint
// between the write's line start and the write is as good as the line start. A
// restored snapshot and a wholesale reload drop it all.
//
// BOUNDED TWICE, and neither bound guesses (the project notes, Shape A):
//   table_quote_step  how far ONE question may extend `front`. Past it the answer
//                     is Pending -- the scan keeps what it did, so asking again
//                     gets further. This is the click-latency bound.
//   table_quote_cap   rows that begin past this offset are refused outright. A
//                     multi-gigabyte log viewed as a grid is not edited cell by
//                     cell, and stepping a click at a time to 4 GiB is not a
//                     feature.
// The values, and the measurement behind them, are at their declarations.
Table_Quote_Ckpt :: struct {
	off:  int,
	mode: base.Csv_Scan,
}

Table_Quote_Scan :: struct {
	ckpts:   [dynamic]Table_Quote_Ckpt, // ascending; ckpts[k].off == (k+1) * TABLE_QSCAN_STRIDE
	front:   int, // bytes [0, front) have been scanned...
	mode:    base.Csv_Scan, // ...and this is the state at `front`
	delim:   u8, // the delimiter the states were computed under; 0 when nothing is cached
	scanned: int, // bytes read by the scan, ever -- for csvedittest's cost and invalidation checks
	// The last line start behind `front` that was asked about, 0 for none, and the state
	// there: the rows of a block are asked one after the other.
	near:      int,
	near_mode: base.Csv_Scan,
}

Table_Quote_Verdict :: enum u8 {
	Known,
	Pending, // not reached within table_quote_step; ask again
	Unknown, // past table_quote_cap, or a read faulted
}

TABLE_QSCAN_STRIDE :: 256 * 1024
TABLE_QSCAN_CHUNK :: 64 * 1024
#assert(TABLE_QSCAN_STRIDE % TABLE_QSCAN_CHUNK == 0)

// MEASURED (csvedittest's cost line, a 32 MiB file, cold carry; the project notes):
// 755 MiB/s in an -o:speed build (`build.bat release tests`), 156 MiB/s in the
// debug build. So one 16 MiB step is ~21 ms of a click in what ships -- under the
// ~50 ms a click can spend with room for a cold page cache -- and ~103 ms in debug,
// which nobody runs a 16 MiB grid in. An ask BEHIND the front re-reads at most one
// stride: 0.33 ms release, 1.6 ms debug. The cap is 16 steps: past 256 MiB a row
// is refused rather than reached by a sixteenth click. Variables rather than
// constants only so csvedittest can lower them and drive the Pending and Unknown
// paths without a 256 MiB fixture.
TABLE_QSCAN_STEP :: 16 * 1024 * 1024
TABLE_QSCAN_CAP :: 256 * 1024 * 1024
table_quote_step := TABLE_QSCAN_STEP
table_quote_cap := TABLE_QSCAN_CAP

// A write at `at` is about to happen (or a wholesale replacement, at = 0).
table_quote_invalidate :: proc(doc: ^Document, at: int) {
	if doc == nil {return}
	q := &doc.table_q
	if q.near > at {q.near = 0}
	if q.front <= at {return} // nothing scanned past the write: every cached state still holds
	k := len(q.ckpts)
	for k > 0 && q.ckpts[k - 1].off > at {k -= 1}
	resize(&q.ckpts, k)
	if k > 0 {
		q.front, q.mode = q.ckpts[k - 1].off, q.ckpts[k - 1].mode
	} else {
		q.front, q.mode = 0, .Field_Start
	}
}

// Scan [from, to) starting in `mode`. With `record`, `from` is q.front and every
// stride boundary crossed gets a checkpoint. ok = false when a file source's read was refused:
// the bytes it returned are zeros, not the file, and no state derived from them is
// kept.
@(private = "file")
quote_scan_range :: proc(doc: ^Document, from: int, mode: base.Csv_Scan, to: int, delim: u8, record: bool) -> (st: base.Csv_Scan, ok: bool) {
	q := &doc.table_q
	buf: [TABLE_QSCAN_CHUNK]u8
	st = mode
	p := from
	for p < to {
		// Chunk ends fall on CHUNK multiples, so every stride boundary is one.
		e := min(to, (p / TABLE_QSCAN_CHUNK + 1) * TABLE_QSCAN_CHUNK)
		got := base.pt_read(&doc.pt, p, buf[:e - p])
		if got != e - p || base.pt_faulted(&doc.pt) {return st, false}
		st = base.csv_scan(st, buf[:got], delim)
		q.scanned += got
		p = e
		if record && p % TABLE_QSCAN_STRIDE == 0 && (len(q.ckpts) == 0 || q.ckpts[len(q.ckpts) - 1].off < p) {
			append(&q.ckpts, Table_Quote_Ckpt{p, st})
		}
	}
	return st, true
}

// Does the line starting at `p` begin inside a quote opened on an earlier line?
// `p` MUST be a line start; the answer anywhere else is meaningless (see
// base.csv_scan_in_quote). Main thread, bounded by table_quote_step per call.
table_quote_at :: proc(doc: ^Document, p: int) -> (in_quote: bool, v: Table_Quote_Verdict) {
	q := &doc.table_q
	delim := doc.table_delim if doc.table_delim != 0 else ','
	if q.delim != delim {
		// Every state was computed under the old delimiter, which decides where a
		// field -- and so where a quote may open -- begins.
		clear(&q.ckpts)
		q.front, q.mode, q.delim, q.near = 0, .Field_Start, delim, 0
	}
	if p <= 0 {return false, .Known}
	if p > table_quote_cap || p > doc.pt.length {return false, .Unknown}
	if p > q.front {
		target := min(p, q.front + max(table_quote_step, 1))
		st, ok := quote_scan_range(doc, q.front, q.mode, target, delim, true)
		if !ok {
			// Checkpoints recorded before the fault sit past `front`; drop them so the
			// cache never holds a state for an offset it does not claim to have reached.
			k := len(q.ckpts)
			for k > 0 && q.ckpts[k - 1].off > q.front {k -= 1}
			resize(&q.ckpts, k)
			return false, .Unknown
		}
		q.front, q.mode = target, st
		if target < p {return false, .Pending}
		return base.csv_scan_in_quote(st), .Known
	}
	if p == q.front {return base.csv_scan_in_quote(q.mode), .Known}
	// Behind the front: resume from the last checkpoint at or below p, at most one
	// stride back. Nothing cached changes -- this is a read of settled state.
	from, mode := 0, base.Csv_Scan.Field_Start
	lo, hi := 0, len(q.ckpts)
	for lo < hi {
		mid := (lo + hi) / 2
		if q.ckpts[mid].off <= p {lo = mid + 1} else {hi = mid}
	}
	if lo > 0 {from, mode = q.ckpts[lo - 1].off, q.ckpts[lo - 1].mode}
	if q.near > from && q.near <= p {from, mode = q.near, q.near_mode}
	st, ok := quote_scan_range(doc, from, mode, p, delim, false)
	if !ok {return false, .Unknown}
	q.near, q.near_mode = p, st
	return base.csv_scan_in_quote(st), .Known
}

// Did pt_line_end_cap stop at the CAP rather than at a newline or the end of the
// buffer? Its return value alone cannot say: `p + cap` is also where a line of
// exactly `cap` bytes ends. So the byte AT the stop is read -- a '\n' there means
// the line really ended, anything else means it was cut.
table_line_capped :: proc(doc: ^Document, p, end: int) -> bool {
	if end - p < RENDER_LINE_CAP || end >= doc.pt.length {return false}
	b: [1]u8
	if base.pt_read(&doc.pt, end, b[:]) != 1 {return true} // unreadable: fail closed
	return b[0] != '\n'
}

// The line of the row that begins at `p`, without its line break, when its cells can be
// written; "" and the reason when not. Every way to write a cell comes through here.
//
// `wait`: how long the check of the rows before this one may go on (table_quote_step is
// what one ask does). A click takes none and asks again; a typed letter would be lost.
table_line_open :: proc(doc: ^Document, p: int, wait: time.Duration = 0) -> (line: string, why: Table_Cell_Refusal) {
	why = table_row_whole(doc, p, wait)
	if why != .None {return}
	end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	buf := make([]u8, end - p, context.temp_allocator)
	n := base.pt_read(&doc.pt, p, buf)
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	return string(buf[:n]), .None
}

// Is the row that begins at `p` a whole line, and no part of a record of several lines? The
// reason when not. Its last cell can still go on in the next line (Csv_Field.open).
table_row_whole :: proc(doc: ^Document, p: int, wait: time.Duration = 0) -> Table_Cell_Refusal {
	end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	// Refused before the walk: on a capped line every span is measured against a
	// prefix, and the one crossing the cap is wrong in a way no check below can see.
	//
	// BOTH ENDS, because the cap cuts a long line into several visible rows
	// (table_row_next steps onto a synthetic break, not past it). The head row is
	// caught by its end; every CONTINUATION row begins mid-line, and its last
	// segment ends on a real newline, so only its START gives it away -- a field
	// parsed from there begins wherever the cap happened to fall.
	if table_line_capped(doc, p, end) || (p > 0 && table_byte_at(doc, p - 1) != '\n') {return .Line_Too_Long}
	// A row that begins inside a multi-line record is not a row of fields, and no
	// parse of the row alone can tell (see Table_Quote_Scan). Asked of the carried
	// state, and refused unless the answer is KNOWN and "no".
	t0 := time.tick_now()
	inq, qv := table_quote_at(doc, p)
	for qv == .Pending && time.tick_since(t0) < wait {inq, qv = table_quote_at(doc, p)}
	switch qv {
	case .Pending:
		return .Quote_Pending
	case .Unknown:
		return .Quote_Unknown
	case .Known:
	}
	return .Continuation if inq else .None
}

// A cell as the editor needs it: its source bytes and its unquoted value. `why` says why
// it cannot be edited. A cell that the row does not have yet -- a short row -- is empty,
// at the end of the line, and `pad` separators go in front of its value.
Table_Field :: struct {
	s, e: int,
	val:  string,
	pad:  int,
	quote: bool, // ...and it takes the quotes of the cell before it
	why:  Table_Cell_Refusal,
}

// The range and the value come out of ONE base.csv_next_field call -- the same
// grammar the draw splits the row with -- so the bytes a commit replaces are the
// bytes of the cell that was drawn, by construction (T-01).
table_field_on :: proc(doc: ^Document, p, col: int, wait: time.Duration = 0) -> (f: Table_Field) {
	line: string
	line, f.why = table_line_open(doc, p, wait)
	if f.why != .None {return}
	pos := 0
	for k := 0; ; k += 1 {
		c, ok := base.csv_next_field(line, table_delim_of(doc), &pos)
		if !ok {
			f.s, f.e, f.pad = p + len(line), p + len(line), col - k + 1
			return
		}
		f.quote = c.quoted
		// An open quote takes the rest of the line with it: nothing can go after it.
		if c.open {f.why = .Open_Field;return}
		if k < col {continue}
		f.s, f.e = p + c.s, p + c.e
		f.val = strings.clone(base.csv_field_value(line, c), context.temp_allocator)
		return
	}
}

// The field at (visible data row r, column col), when the row has it: the tail both
// hit-tests share, so a click and an index resolve one line through one walk. The row
// comes from table_row_start, never from a walk of this proc's own.
@(private = "file")
table_field_at :: proc(doc: ^Document, r, col: int) -> (ok: bool, fs, fe: int, val: string, why: Table_Cell_Refusal) {
	p, pok := table_row_start(doc, r)
	if !pok || col < 0 {return}
	f := table_field_on(doc, p, col)
	if f.why != .None || f.pad > 0 {return false, 0, 0, "", f.why}
	return true, f.s, f.e, f.val, .None
}

// The cell under a client-space point, and its source byte range + unquoted
// value. Resolves through table_row_at_y and table_cols_layout -- the same two
// producers table_draw positions with -- so the byte range this returns is the
// range under the pointer by construction. The edit path writes it, so a
// divergence here is a write to the wrong row, not a misplaced pixel.
//
// A press on the sticky header returns ok=false (table_row_at_y refuses it), so
// the header is inert for now rather than editing the first data row's cell.
// The design gives that click to sort, which is group C.
//
// `why`, when given, receives the reason a cell that IS under the point would not
// open -- see Table_Cell_Refusal. An out-parameter rather than a seventh result so
// the thirty-odd test call sites that only want the cell keep reading as they do.
table_cell_at :: proc(doc: ^Document, mx, my, px, char_w: f32, rows: int, width: f32, why: ^Table_Cell_Refusal = nil) -> (ok: bool, r, col, fs, fe: int, val: string) {
	if why != nil {why^ = .None}
	rr, cc, under := table_cell_under(doc, mx, my, px, char_w, rows, width)
	if !under {return}
	r, col = rr, cc
	w: Table_Cell_Refusal
	ok, fs, fe, val, w = table_field_at(doc, r, col)
	if why != nil {why^ = w}
	return
}

// WHICH cell is under a client-space point -- the visible row and the column,
// before any question of whether that cell can be edited. table_cell_at's first
// half, split out so the cell's context menu (which acts on refused cells too:
// Copy Cell of what is shown) and the editor's click ask one producer.
table_cell_under :: proc(doc: ^Document, mx, my, px, char_w: f32, rows: int, width: f32) -> (r, col: int, ok: bool) {
	if len(doc.table_widths) == 0 {return}
	rr, rok := table_row_at_y(px, my)
	if !rok || rr >= rows {return}
	// The sticky row-number gutter is not a cell, and it covers whatever cell has
	// scrolled under it. Without this an edit could be started -- and committed --
	// on a value the gutter is painted over, which is a write to a cell the user
	// cannot see. Explicit rather than implied by where the layout starts, for the
	// reason table_header_col_at's comment gives.
	if mx < table_gutter_w() {return}
	for c in table_cols_layout(doc, char_w, width) {
		if mx >= c.x && mx < c.x + c.w {return rr, c.c, true}
	}
	return
}

// table_field_at for the context menu: the editing span of (visible row r, col),
// ok=false when the editor would refuse the cell.
table_cell_span :: proc(doc: ^Document, r, col: int) -> (ok: bool, fs, fe: int, why: Table_Cell_Refusal) {
	ok, fs, fe, _, why = table_field_at(doc, r, col)
	return
}

// Does a row starting at `p` begin a real line, rather than a capped line's
// continuation segment (table_row_next's synthetic break)? One byte read.
table_row_is_line_start :: proc(doc: ^Document, p: int) -> bool {
	return p == 0 || (p > 0 && p <= doc.pt.length && table_byte_at(doc, p - 1) == '\n')
}

// What the grid SHOWS for the row starting at `p`: the bytes up to the line's end
// or the render cap, without a CR. The draw's own read (table_draw's pass 1 calls
// this), so a copy of the row and the drawn row are one read. Temp-allocated.
table_row_shown_line :: proc(doc: ^Document, p: int, allocator := context.temp_allocator) -> string {
	if doc == nil || p < 0 || p >= doc.pt.length {return ""}
	end := base.pt_line_end_cap(&doc.pt, p, RENDER_LINE_CAP)
	buf := make([]u8, end - p, allocator)
	n := base.pt_read(&doc.pt, p, buf)
	if n > 0 && buf[n - 1] == '\r' {n -= 1}
	return string(buf[:n])
}

// Field `col` of the row starting at `p`, as the draw shows it: csv_fields over
// table_row_shown_line, the split the draw paints, "" past the last field.
table_shown_cell :: proc(doc: ^Document, p, col: int, allocator := context.temp_allocator) -> string {
	delim := doc.table_delim if doc.table_delim != 0 else ','
	fields := csv_fields(table_row_shown_line(doc, p, allocator), delim, allocator)
	return fields[col] if col >= 0 && col < len(fields) else ""
}

// A cell by (visible row, column) rather than by point — for Tab stepping to
// the next cell. Returns the same source range + value as table_cell_at.
table_cell_at_index :: proc(doc: ^Document, r, col, rows: int, why: ^Table_Cell_Refusal = nil) -> (ok: bool, rr, cc, fs, fe: int, val: string) {
	if why != nil {why^ = .None}
	if r < 0 || r >= rows || col < 0 || col >= doc.table_cols {return}
	w: Table_Cell_Refusal
	ok, fs, fe, val, w = table_field_at(doc, r, col)
	if why != nil {why^ = w}
	if ok {rr, cc = r, col}
	return
}

table_edit_start :: proc(doc: ^Document, r, col, fs, fe: int, val: string) {
	// Through table_row_start, the same producer table_field_at derived fs from,
	// so the anchor is the line [fs,fe) lies on by construction rather than by
	// two walks agreeing.
	p, _ := table_row_start(doc, r)
	table_edit_begin(doc, {p = p, col = col}, fs, fe, val)
	doc.table_edit_row = r
}

// The same for the row that begins at `at.p`, wherever it is, or for the empty row below
// the last. THE ONE PLACE an edit begins.
table_edit_begin :: proc(doc: ^Document, at: Table_Pos, fs, fe: int, val: string) {
	p := at.p
	doc.table_editing = true
	doc.table_edit_pad, doc.table_edit_quote, doc.table_edit_sel, doc.table_edit_typed, doc.table_edit_flushed = 0, false, 0, 0, 0
	doc.table_edit_below, doc.table_edit_new = at.below, false
	doc.table_cur.typed = false
	doc.table_edit_row = -1
	doc.table_edit_col = at.col
	doc.table_edit_s = fs
	doc.table_edit_e = fe
	doc.table_edit_line = p
	// ...and the line's BYTES, which is the identity a reordering cannot forge.
	// Same capped extent table_field_at derived fs/fe from, so [fs,fe) is a
	// sub-range of what is copied here by construction.
	//
	// A SHORT read (a file source that refused: the file changed underneath it)
	// leaves fewer bytes than the line's extent, and table_edit_line_intact then
	// refuses on the length compare for the rest of the edit's life. That is
	// deliberate and fail-closed: if the bytes could not be read at capture there
	// is no identity to check a commit against, and refusing to splice is the
	// only answer that cannot write over the wrong row.
	clear(&doc.table_edit_snap)
	{
		e := base.pt_line_end_cap(&doc.pt, doc.table_edit_line, RENDER_LINE_CAP)
		if n := e - doc.table_edit_line; n > 0 {
			resize(&doc.table_edit_snap, n)
			if got := base.pt_read(&doc.pt, doc.table_edit_line, doc.table_edit_snap[:]); got != n {
				resize(&doc.table_edit_snap, got)
			}
		}
	}
	clear(&doc.table_edit_buf)
	append(&doc.table_edit_buf, ..transmute([]u8)val)
	doc.table_edit_caret = len(doc.table_edit_buf)
	// The value as it was opened, so a commit with nothing typed can be told apart
	// from a real edit -- see the no-op return at the top of table_edit_commit.
	clear(&doc.table_edit_orig)
	append(&doc.table_edit_orig, ..transmute([]u8)val)
	// The cell that is edited is the current one, however the edit began.
	if doc.table {table_cur_put(doc, at)}
}

// Is the box of the open cell drawn on the row that a commit writes?
//
// doc.table_edit_row is a VISIBLE row index and doc.table_edit_s/e are ABSOLUTE byte
// offsets captured at edit start, so the two only agree while the view has not moved.
// table_edit_hold brings them together once per frame, and the draw and the press ask
// table_slot themselves. And the offset must still hold the SAME LINE: offsets are not
// identities, a buffer rewrite can leave the r-th line starting exactly where it started
// before while [s,e) spans a different row's field (table_edit_line_intact).
table_edit_anchored :: proc(doc: ^Document, rows: int) -> bool {
	if doc == nil || !doc.table_editing {return false}
	if doc.table_edit_row < 0 || doc.table_edit_row >= rows {return false}
	if !doc.table_edit_below {
		p, ok := table_row_start(doc, doc.table_edit_row)
		if !ok || p != doc.table_edit_line {return false}
	}
	return table_edit_line_intact(doc)
}

// Does doc.table_edit_line still hold the bytes it held when the edit began?
//
// THE ANCHOR'S FORGERY-PROOF HALF, and the reason the two offset compares above
// are not enough on their own. A byte offset is not a row identity: permute lines
// that all have the SAME BYTE LENGTH -- a fixed-width export, which is what
// exports look like: `00012,2026-01-14,ACTIVE`, zero-padded ids, ISO dates, fixed
// status codes -- and the r-th line still starts at the r-th offset. Edit row 11's
// first cell, sort, and rows 11 and 12 swap: table_row_start(doc, 11) still equals
// doc.table_edit_line, the offset compare reads "nothing moved", and a commit
// splices the user's typed value over row 12's id.
//
// So the identity is the line's OWN BYTES, copied at edit start (table_edit_start)
// and compared here. A reordering cannot forge that: any line whose bytes differ
// anywhere -- a different id, a different date, one different status code, a
// different length -- fails the compare and the edit is refused. What it CANNOT
// distinguish is a permutation that swaps two BYTE-IDENTICAL lines, and that is
// the one case where it does not need to: both rows held the same value, the
// commit writes the value the user typed into a row indistinguishable from the one
// they clicked, and no other row's data is touched. Nothing is lost, which is the
// property being defended.
//
// Chosen over the two alternatives on offer:
//   - a generation counter bumped by any reordering -- whoever writes the sort has
//     to remember to bump it, which is the exact class of miss this guard exists
//     to close (seven scroll routes, two of them handled). The bytes need nobody
//     to remember anything.
//   - a hash of the line -- smaller, but only probabilistically unforgeable, and
//     the line is already capped at RENDER_LINE_CAP so the exact bytes are cheap.
//
// Cost: one capped read per frame while a cell edit is open, in 512-byte chunks
// so nothing here puts an 8 KB buffer on the frame loop's stack. table_row_start
// already walks the same lines every frame; this walks one of them again.
table_edit_line_intact :: proc(doc: ^Document) -> bool {
	if doc.table_edit_below {return true} // it has no line yet
	if doc.table_edit_line < 0 || doc.table_edit_line > doc.pt.length {return false}
	// A refused read is not short: it comes back full length, zero-filled, and the
	// scan stops at the same floor every time while the refusal lasts. So a snapshot
	// taken at that floor matches it, and a cell crossing the floor would be spliced
	// as [s, floor), leaving the old tail. Any refused read in this check fails it.
	// An earlier fault is set aside and put back, so the frame's recovery sees it.
	had := doc.pt.fault
	doc.pt.fault = false
	intact := table_edit_line_matches(doc)
	refused := doc.pt.fault
	doc.pt.fault = refused || had
	return intact && !refused
}

@(private = "file")
table_edit_line_matches :: proc(doc: ^Document) -> bool {
	e := base.pt_line_end_cap(&doc.pt, doc.table_edit_line, RENDER_LINE_CAP)
	n := e - doc.table_edit_line
	if n != len(doc.table_edit_snap) {return false}
	buf: [512]u8
	off := 0
	for off < n {
		c := min(len(buf), n - off)
		if got := base.pt_read(&doc.pt, doc.table_edit_line + off, buf[:c]); got != c {return false}
		if string(buf[:c]) != string(doc.table_edit_snap[off:off + c]) {return false}
		off += c
	}
	return true
}

// The open cell and the view, once per frame from table_frame, after everything that can
// have moved either and before the draw.
//
// A SCROLL LEAVES THE CELL OPEN (since the review of the current cell). It used to be
// committed, for its box stayed on a row that was another one now; the next letter then
// opened it again and took the place of the value. The box is drawn where the row is, or
// not at all, and the next key brings the row back.
//
// Only bytes that moved under [s,e) end the edit here. With something typed the commit
// refuses it and shows the text (table_lose); with nothing typed there is nothing to say.
table_edit_hold :: proc(doc: ^Document, rows: int) {
	if doc == nil || !doc.table_editing {return}
	if doc.table_edit_below {
		doc.table_edit_line, doc.table_edit_s, doc.table_edit_e = doc.pt.length, doc.pt.length, doc.pt.length
	}
	if !table_edit_line_intact(doc) {
		table_edit_commit(doc)
		if !doc.table_editing {return}
	}
	doc.table_edit_row = table_slot(doc, {p = doc.table_edit_line, below = doc.table_edit_below}, rows)
}

// Write the edited value back into the source field and stop editing. Goes
// through the document's undo, and clears the width cache so the columns re-fit.
// `resort` is false for the callers that are ABOUT TO REORDER THE GRID THEMSELVES
// -- the five sort operations, which each commit first and then build, and the two
// paths that clear the sort outright -- so the row is not placed twice, and for
// Tab, which is a decision rather than an optimization. Tab means "the next cell in
// this row", and a row that jumped on every Tab would slide out from under the key
// the user is holding down; it commits, stays put, and the reorder happens when the
// row is left for good by Enter or by a click elsewhere. Everything else gets the
// default: Enter, clicking away, the wheel's commit, leaving the view.
Table_Commit :: enum u8 {
	Same, // nothing was typed (or no cell was open): nothing written
	Written,
	Open, // not written for now, and the cell stays open: the file is gone, or no memory
	Lost, // the row is not there any more: the text is in the error card (table_lose)
}

// The bytes that the open cell writes in place of [table_edit_s, table_edit_e). Only after
// table_edit_line_intact. `temp`: edit_mem_begin's, so a caller can ask if it is whole.
table_edit_ser :: proc(doc: ^Document, delim: u8, temp: mem.Allocator) -> string {
	at, n := doc.table_edit_s, doc.table_edit_e - doc.table_edit_s
	// A field that WAS quoted stays quoted. Read from the span itself rather than
	// carried from table_edit_start: table_edit_line_intact has just proved
	// these are the bytes the field was parsed from, and a quoted field's raw span
	// begins with its quote by the grammar's own definition (base.Csv_Field.quoted).
	quoted := false
	if n > 0 {
		q: [1]u8
		quoted = base.pt_read(&doc.pt, at, q[:]) == 1 && q[0] == '"'
	} else if doc.table_edit_pad > 0 {
		quoted = doc.table_edit_quote
	}
	ser := csv_serialize(string(doc.table_edit_buf[:]), delim, force_quote = quoted, allocator = temp)
	if pad := doc.table_edit_pad; pad > 0 {
		b := make([]u8, pad + len(ser), temp)
		for &c in b[:min(pad, len(b))] {c = delim}
		if len(b) == pad + len(ser) {copy(b[pad:], ser)}
		ser = string(b)
	}
	return ser
}

table_edit_commit :: proc(doc: ^Document, resort := true) -> Table_Commit {
	if !doc.table_editing {return .Same}
	doc.table_editing = false
	// Until a caller says that the user is done with the cell, by going to another one or by
	// clearing this: their next letter goes on with the value.
	doc.table_cur.resume = true
	// NOTHING TYPED, NOTHING WRITTEN. A plain click opens an
	// edit and the next click anywhere commits it, so READING a grid by clicking
	// cells came through here once per cell -- and every one of those commits
	// re-serialized the field, pushed an undo step, bumped the revision and marked
	// the tab modified. On a quote-all export it rewrote `"b"` as `b`, so merely
	// looking at a file changed it on save. Before everything below, so an untouched
	// cell costs no undo entry, no modified flag, no revision and not one byte.
	if string(doc.table_edit_buf[:]) == string(doc.table_edit_orig[:]) {return .Same}
	// THE FIRST EDIT OF A CLEAN LARGE FILE asks whether its text can still be read
	// (doc_source_fresh). Here and not at the keys: a cell is also committed by a
	// click, the wheel, a tab switch, a save and a change on disk. The cell goes along
	// over a reload, and the check below decides whether its line is still there. With
	// nothing to read the cell stays open: what was typed into it is nowhere else.
	{
		doc.table_editing = true
		fresh := doc_source_fresh(doc)
		if fresh == .Gone {return .Open}
		if !doc.table_editing { // the new text does not fit a table: the view went off
			table_lose(doc, doc.table_edit_buf[:])
			doc.table_cur.resume = false // the value that stands there now is not theirs
			return .Lost
		}
		doc.table_editing = false
	}
	// GUARD THE WRITE, NOT THE ROUTES TO IT. If the bytes under [s,e) are no
	// longer the bytes the edit was started on, this splice would land the user's
	// typed value on somebody else's field, and there is no offset to redirect it
	// to -- the line it belonged to has been moved by a rewrite this proc cannot
	// see. So it is not written, and the user gets it back in an error card
	// (table_lose): no value goes without a word.
	//
	// Here rather than only in table_edit_hold because the hold guard is not on
	// every path in: Enter dispatches here directly, and so do the wheel arm
	// (main.odin), leave_table_view and .Toggle_Table. Four more chances to miss
	// the fifth -- the same argument that put one guard in the frame loop instead
	// of seven commits in seven scroll handlers, applied to the write itself.
	if doc.table_edit_below {
		// The empty row below the last: the value makes it a row of the file.
		res, _, _, _ := table_write_cells(doc, {col = doc.table_edit_col, below = true}, {rows = 1, cols = 1, cells = {string(doc.table_edit_buf[:])}})
		#partial switch res {
		case .Done:
			doc.table_cur.resume = true
			return .Written
		case .Dropped:
			doc.table_editing = true
			return .Open
		}
		table_lose(doc, doc.table_edit_buf[:])
		doc.table_cur.resume = false
		return .Lost
	}
	if !table_edit_line_intact(doc) {
		table_lose(doc, doc.table_edit_buf[:])
		doc.table_cur.resume = false
		return .Lost
	}
	// The one buffer write table view has, and therefore the one place a
	// column rectangle can go stale without any command dispatch running.
	// command_dispatch's own block-clear branch is unreachable here twice
	// over: the table guard returns early for every mutating command while
	// doc.table is set, and cell editing is intercepted before dispatch
	// (main.odin) so no Command_Id is ever produced. The splice below shifts
	// every byte offset after the edited field, which is precisely what makes
	// a rectangle's row offsets stop naming the rows it was drawn over.
	// Clearing here rather than only at the .Toggle_Table seam is the same
	// argument that put the clear inside find.odin's replace procs: guard the
	// write, not the routes to it.
	//
	// Placed after the not-editing early return deliberately -- this proc is
	// called speculatively from several places (the wheel, the toggle) and
	// only the calls that actually splice may drop the user's selection.
	if block_active(doc) {block_clear(doc)}
	delim := table_delim_of(doc)
	line, col := doc.table_edit_line, doc.table_edit_col
	at, n := doc.table_edit_s, doc.table_edit_e - doc.table_edit_s
	// Without memory the cell stays open, with what was typed in it: closing it would
	// throw that away.
	_, temp := edit_mem_begin()
	ser := table_edit_ser(doc, delim, temp)
	if edit_mem_failed(doc) || !doc_replace_range(doc, at, n, transmute([]u8)ser) {
		doc.table_editing = true
		return .Open
	}
	doc.state_cell = {at + 1, col}
	// The edit left the caret behind the new value: back to the cell's beginning.
	if doc.table {table_cur_put(doc, {p = line, col = col})}
	doc.table_cur.resume = true
	clear(&doc.table_widths) // re-fit columns next frame

	// THE SCROLL IS AN OFFSET AND THE SPLICE MOVED BYTES UNDER IT. Same rule
	// table_sort_shift applies to every row start, applied to doc.top for the same
	// reason: an offset strictly after the edit moves by the delta, an offset equal
	// to it does not (an insert at a line's first byte pushes that line's old bytes
	// right and the line still begins where it began).
	//
	// Found while building the re-sort below, and it is older than that. It is
	// barely reachable in the TEXT view -- an edit happens at the caret, and a caret
	// off the top of the screen has already scrolled doc.top to itself -- but the
	// grid reaches it constantly once a sort is live, because sorted order is not
	// file order: editing any visible cell whose row sits ABOVE the top-of-screen
	// row IN THE FILE left doc.top pointing one byte short of a line start, and
	// table_sort_pos, which is deliberately forgiving about an offset mid-line,
	// resolved it to the row before. The grid slid up by one row on an edit that had
	// nothing to do with the scroll.
	if delta := len(ser) - n; delta != 0 && doc.top > at {
		doc.top = clamp(doc.top + delta, 0, doc.pt.length)
	}

	// THE ROW MOVES TO WHERE ITS NEW VALUE BELONGS. Last, after the splice, because
	// the value being sorted on is the one now in the buffer -- table_sort_shift has
	// already run inside doc_replace_range and left `offs` describing it.
	//
	// doc.table_edit_line is still this row's start: the splice begins at the
	// FIELD's offset, which is never before its line's, and table_sort_shift leaves
	// an offset equal to the edit's start where it is.
	//
	// The view is deliberately not moved with the row. doc.top is a byte offset, so
	// whatever row was at the top of the screen is still the row at the top of the
	// screen after the reorder -- including, when it happens to be this one, the
	// edited row itself. Chasing the row from here would scroll the grid on every
	// commit, which is the behavior table_sort_set's comment argues against for
	// re-sorts generally.
	if resort {table_resort(doc, line)}
	return .Written
}

// The row that begins at `off` goes to where its values belong in the live sort.
table_resort :: proc(doc: ^Document, off: int) {
	if !table_sorted(doc) {return}
	if !table_sort_reposition(doc, off) {
		// Refused -- the commonest reason being an edit that just made a
		// numeric key non-numeric, which only a full pass can re-decide. Costly
		// and rare, and leaving the order stale instead would be the bug this
		// whole path exists to fix. table_sort_build is called directly rather
		// than through table_sort_set so the scroll is left alone: this is not
		// a sort gesture, it is an edit.
		kv, nk := doc.table_sort.keys, doc.table_sort.nkeys
		table_sort_build(doc, kv[:nk])
	} else if doc.table_filter.active {
		// A live filter's `view` is `perm` narrowed, so it has to follow the row
		// that just moved -- table_sort_build re-applies it, the reposition did
		// not, and the filtered grid kept the edited row where it used to sort.
		table_filter_apply(doc)
	}
}

// Esc: the old value. What an event wrote meanwhile (table_edit_flush) is taken back; not
// after a save, which the user asked for.
table_edit_cancel :: proc(doc: ^Document) {
	doc.table_editing = false
	doc.table_cur.resume = false
	n := doc.table_edit_flushed
	doc.table_edit_flushed = 0
	if n == 0 || doc.revision != doc.table_edit_flush_rev {return}
	for _ in 0 ..< n {table_undo(doc, false)}
}

// Write what is typed so far and leave the cell OPEN, text and caret as they are: for a
// save, a sign-out that is only asked, a tab or a window that is asked to close. None of
// them is the user's "I am done", and they go on typing.
table_edit_flush :: proc(doc: ^Document) -> (r: Table_Commit) {
	if doc == nil || !doc.table_editing {return .Same}
	caret, sel, typed, n := doc.table_edit_caret, doc.table_edit_sel, doc.table_cur.typed, doc.table_edit_flushed
	made := doc.table_edit_below || doc.table_edit_new
	r = table_edit_commit(doc, resort = false)
	#partial switch r {
	case .Same:
		if doc.table {doc.table_editing = true}
		return
	case .Written:
	case:
		return
	}
	c, ok := table_cur(doc)
	if !ok || c.below || !doc.table {return}
	doc.table_cur.owed = table_sorted(doc)
	if c.head {return} // the first line of an empty file: names now
	f := table_field_on(doc, c.p, c.col)
	if f.why != .None || f.pad > 0 {return} // the next letter goes on with it (resume)
	table_edit_begin(doc, c, f.s, f.e, f.val)
	doc.table_edit_caret, doc.table_edit_sel, doc.table_cur.typed = caret, sel, typed
	doc.table_edit_flushed, doc.table_edit_flush_rev, doc.table_edit_new = n + 1, doc.revision, made
	return
}

// THE PENDING-EDIT RULE. Whatever reads or takes a document while a cell is open writes
// the cell first, so what is saved, asked about or carried is what the user saw on screen:
// the text is only in the field until then, and the tab of a clean file does not even
// count as unsaved.
//
//   - table_edit_flush writes it and leaves the cell OPEN: a save, a sign-out that is
//     asked, the question before a close, a change of the file on disk. None of them is
//     the user's "I am done". Closed there, the next letter began a new value, and what
//     was typed before was gone (review of the current cell).
//   - table_edit_settle closes it: the user goes to another tab, or tears this one off.
//     When they come back and type, they go on with the value (Table_Cur.resume).
//
// The session autosave does neither: it can come in the middle of a word. The backup gets
// the text with the cell in it, and the document stays as it is (cell_out.odin).
//
// An open cell, taken out of a document that is about to be read again, and put back.
Table_Cell :: struct {
	open:                       bool,
	quote, below, typed:        bool,
	s, e, row, col, caret, line, pad, sel: int,
	buf, orig, snap:            [dynamic]u8,
}
table_cell_take :: proc(d: ^Document) -> (c: Table_Cell) {
	if !d.table_editing {return}
	c = {true, d.table_edit_quote, d.table_edit_below, d.table_cur.typed, d.table_edit_s, d.table_edit_e, d.table_edit_row, d.table_edit_col, d.table_edit_caret, d.table_edit_line, d.table_edit_pad, d.table_edit_sel, d.table_edit_buf, d.table_edit_orig, d.table_edit_snap}
	d.table_editing = false
	d.table_edit_buf, d.table_edit_orig, d.table_edit_snap = nil, nil, nil
	return
}
table_cell_put :: proc(d: ^Document, c: ^Table_Cell) {
	if !c.open {return}
	delete(d.table_edit_buf)
	delete(d.table_edit_orig)
	delete(d.table_edit_snap)
	d.table_edit_s, d.table_edit_e, d.table_edit_row, d.table_edit_col = c.s, c.e, c.row, c.col
	d.table_edit_caret, d.table_edit_line, d.table_edit_pad, d.table_edit_sel, d.table_edit_quote, d.table_edit_below = c.caret, c.line, c.pad, c.sel, c.quote, c.below
	d.table_edit_buf, d.table_edit_orig, d.table_edit_snap = c.buf, c.orig, c.snap
	d.table_cur.typed = c.typed
	d.table_editing = d.table // the grid may not fit the new text
	c^ = {}
}

// The text was read again under a cell that was open and that had nothing unwritten in it,
// or could not write it (table_edit_flush). It stays open while its line is the same one.
table_edit_reread :: proc(doc: ^Document) {
	at := Table_Pos{p = doc.table_edit_line, col = doc.table_edit_col, below = doc.table_edit_below}
	if doc.table_editing && table_edit_line_intact(doc) {
		if at.below {at.p = doc.pt.length}
		table_cur_put(doc, at)
		return
	}
	if string(doc.table_edit_buf[:]) != string(doc.table_edit_orig[:]) {table_lose(doc, doc.table_edit_buf[:])}
	doc.table_editing = false
	doc.table_cur.at, doc.table_cur.resume = doc.cursor, false // another value: the next letter replaces it
}

table_edit_settle :: proc(doc: ^Document) {
	if doc != nil && doc.table_editing {table_edit_commit(doc)}
}

// Is this Undo or Redo allowed IN THE GRID?
//
// The grid is a read-only view and command_dispatch refuses every mutating
// command there, Undo and Redo included -- so a cell edit, the grid's one write,
// could only be undone by leaving the grid, pressing Ctrl+Z, and coming back
// without the sort, the filter or the column widths. These two are let through
// because they are not what the refusal guards against:
//
//   - The refusal keeps an INVISIBLE CARET from editing at an offset nobody can
//     see. Undo and Redo do not edit at the caret; they restore a whole snapshot.
//   - It also keeps a buffer rewrite from landing under an OPEN cell edit's
//     captured span, which is why an open edit still refuses (`!table_editing`).
//     The user commits or cancels first; an undo of the cell being typed into
//     is Backspace.
//   - The grid holds nothing derived from the bytes that survives the restore
//     wrongly: apply_snapshot drops the sort and the filter (their offsets name
//     bytes of a document that no longer exists) and table_undo below RE-DERIVES
//     them from the restored bytes, drops the column widths and puts doc.top back
//     on a line start. Everything else the grid draws -- rows, fields, the column
//     count -- is re-derived from the buffer every frame.
//
// One predicate, read by the dispatch guard and by menu.odin's item_enabled, so
// Ctrl+Z and Edit > Undo cannot disagree about whether the grid allows it. It is
// also the ONLY gate in front of table_undo, which has no guard of its own: a
// second copy of `!table_editing` there made this one untestable from the key
// path (deleting it here changed nothing a keystroke could see), so csvedittest
// drives Ctrl+Z through key_route with a cell open and checks the buffer.
table_undo_allowed :: proc(doc: ^Document, cmd: Command_Id) -> bool {
	return doc != nil && doc.kind == .Text && doc.table && !doc.table_editing && (cmd == .Undo || cmd == .Redo)
}

// Undo or Redo in the grid, and re-derive what the grid caches from the bytes.
// PRECONDITION: table_undo_allowed(doc, .Undo) -- see there for why that is the
// only gate.
//
// THE SORT AND THE FILTER COME BACK. apply_snapshot has to drop them -- their row
// offsets name the old bytes -- and the first version of this left them dropped,
// so one Ctrl+Z silently reset a grid the user had sorted by three keys and
// filtered down to forty rows. Re-deriving is correct for the same reason a header
// click is: the keys are column positions and the filter's selection is a set of
// VALUES, and both mean the same thing over the restored bytes. A value the
// restored column no longer has just has no checkbox; one it newly has starts
// ticked, which is the filter's fail-open rule (table_filter_apply's keep()). It
// costs what the user already paid to build them -- one bounded pass each, refused
// past TABLE_SORT_MAX exactly as the original click would be -- and reports which
// one refused and why, so the caller can say so rather than show an unsorted grid
// as though nothing had happened.
//
// Also drops the fitted widths and moves doc.top back onto a line start, since
// the restored buffer may be shorter, or differ before the top row, and the
// unsorted grid walks its rows from doc.top. A top it cannot place exactly within
// the cap is left on the scan floor, which only ever costs a fragment top row --
// and a cell on a row that does not begin at a line start refuses to open
// (table_field_at).
//
// What was dropped, and why, comes back per half so the notice can say which and
// say it accurately (table_undo_note). It used to be one bool, and the one notice
// blamed the file's size for every refusal -- including a filter whose column the
// undo had just removed.
Table_Undo_Drop :: enum u8 {
	Kept, // re-applied, or there was nothing to re-apply
	Too_Large, // past TABLE_SORT_MAX rows
	Column_Gone, // the filter's column is in no row of the restored file
	No_Rows, // no data rows to apply it to, or a read of them faulted
}

Table_Undo_Result :: struct {
	sort, filter: Table_Undo_Drop,
}

table_undo_kept :: proc(r: Table_Undo_Result) -> bool {return r.sort == .Kept && r.filter == .Kept}

// The notice for a table_undo that dropped something; "" when nothing was.
table_undo_note :: proc(r: Table_Undo_Result, done := "Undone.") -> string {
	why :: proc(d: Table_Undo_Drop) -> string {
		switch d {
		case .Kept:
		case .Too_Large:
			return fmt.tprintf("the file is over %d rows", TABLE_SORT_MAX)
		case .Column_Gone:
			return "its column is gone"
		case .No_Rows:
			return "there are no rows to apply it to"
		}
		return ""
	}
	switch {
	case r.sort != .Kept && r.filter != .Kept:
		if r.sort == r.filter {return fmt.tprintf("%s The sort and the filter were removed: %s.", done, why(r.sort))}
		return fmt.tprintf("%s The sort was removed: %s. The filter was removed: %s.", done, why(r.sort), why(r.filter))
	case r.sort != .Kept:
		return fmt.tprintf("%s The sort was removed: %s.", done, why(r.sort))
	case r.filter != .Kept:
		return fmt.tprintf("%s The filter was removed: %s.", done, why(r.filter))
	}
	return ""
}

table_undo :: proc(doc: ^Document, redo: bool) -> (res: Table_Undo_Result) {
	if doc == nil {return}
	v := table_view_take(doc)
	rev := doc.revision
	cell := doc.state_cell // an undo leaves the state that this edit made
	if redo {doc_redo(doc)} else {doc_undo(doc)}
	if doc.revision == rev {return} // nothing to undo: nothing was dropped either
	if redo {cell = doc.state_cell} // ...and a redo comes to it
	clear(&doc.table_widths)
	top := clamp(doc.top, 0, doc.pt.length)
	doc.top, _ = base.pt_line_start_cap(&doc.pt, top, RENDER_LINE_CAP)
	res = table_view_put(doc, &v)
	// The cell that changed is the current one, and on screen. For an edit made in the
	// text that is where the undo put the caret.
	if cell[0] > 0 && cell[0] - 1 <= doc.pt.length {
		at, col := cell[0] - 1, cell[1]
		c := Table_Pos{p = at, col = col}
		if col < 0 {
			// Rows that were added at the end (new_rows): the empty row again, or the first of them.
			c.col = -1 - col
			c.below = at == doc.pt.length
			if !c.below && at > 0 && table_byte_at(doc, at - 1) != '\n' {c.p = base.pt_line_end_cap(&doc.pt, at, RENDER_LINE_CAP) + 1}
			if at == 0 && !c.below && !doc.table_headerless {c.head = true}
		} else {
			c.p, _ = base.pt_line_start_cap(&doc.pt, at, RENDER_LINE_CAP)
		}
		table_cur_put(doc, c)
	}
	doc.table_cur.reveal = true
	return
}

// The sort and the filter as the user set them -- columns, directions and values, and no
// offset -- so that they can be put back over a text that changed. Temp memory.
Table_View :: struct {
	keys:   [TABLE_SORT_KEYS_MAX]Sort_Key,
	nk:     int,
	col:    int,
	filter: bool,
	hidden: [dynamic]string,
	pins:   [dynamic]Table_Pin, // Filter to This Value on other columns
}

table_view_take :: proc(doc: ^Document) -> (v: Table_View) {
	v.keys, v.nk = doc.table_sort.keys, doc.table_sort.nkeys
	f := &doc.table_filter
	v.col, v.filter = f.col, f.active
	v.hidden.allocator, v.pins.allocator = context.temp_allocator, context.temp_allocator
	if !v.filter {return}
	for val, i in f.values {if !f.on[i] {append(&v.hidden, strings.clone(val, context.temp_allocator))}}
	for p in f.pins {append(&v.pins, Table_Pin{col = p.col, val = strings.clone(p.val, context.temp_allocator)})}
	return
}

table_view_put :: proc(doc: ^Document, v: ^Table_View) -> (res: Table_Undo_Result) {
	if v.nk > 0 && !table_sort_build(doc, v.keys[:v.nk]) {
		res.sort = .Too_Large if doc.table_sort.refused else .No_Rows
	}
	gone: bool
	if v.filter && !table_filter_open(doc, v.col, v.hidden[:], &gone) {
		switch {
		case gone:
			res.filter = .Column_Gone
		case doc.table_filter.refused:
			res.filter = .Too_Large
		case:
			res.filter = .No_Rows
		}
	} else if v.filter && len(v.pins) > 0 {
		f := &doc.table_filter
		for p in v.pins {append(&f.pins, Table_Pin{col = p.col, val = strings.clone(p.val)})}
		table_filter_apply(doc)
	}
	return
}

// Exercises the byte-range parser and the serializer, and the edit as a whole:
// take a field's raw span, drop in a new (serialized) value, and check the
// resulting line. This is the exact splice table_edit_commit does through the
// piece tree, done here on a plain string so the round trip is unit-testable.
// Returns the failure count. Driven by `newtpad tablecellstest`.
table_selftest :: proc() -> (bad: int) {
	// 1. field ranges cover the raw fields exactly (quotes included).
	{
		line := `a,"b,c",d`
		r := csv_field_spans(line, ',')
		want := []string{"a", `"b,c"`, "d"}
		ok := len(r) == len(want)
		if ok {for f, i in want {if line[r[i].s:r[i].e] != f {ok = false;break}}}
		fmt.printfln("  ranges %-14q -> %v", line, "OK" if ok else "FAIL")
		if !ok {bad += 1}
	}
	// 2. serialize quotes only when it must, and "" -escapes quotes.
	{
		Case :: struct {
			in_, want: string,
		}
		cases := []Case {
			{"plain", "plain"},
			{"has,comma", `"has,comma"`},
			{`has"quote`, `"has""quote"`},
			{"", ""},
			{"tab\tsep", "tab\tsep"}, // comma delim: a tab is not special
		}
		for c in cases {
			got := csv_serialize(c.in_, ',')
			ok := got == c.want
			fmt.printfln("  serial %-14q -> %-16q %s", c.in_, got, "OK" if ok else fmt.tprintf("FAIL want %q", c.want))
			if !ok {bad += 1}
		}
	}
	// 3. full edit splice: replace one field's raw span with the serialized new
	//    value, matching what table_edit_commit writes back.
	{
		Case :: struct {
			line:      string,
			col:       int,
			new_val:   string,
			want_line: string,
		}
		cases := []Case {
			{"a,b,c", 1, "X", "a,X,c"},
			{"a,b,c", 1, "x,y", `a,"x,y",c`}, // new value needs quoting
			{`a,"b,c",d`, 1, "plain", "a,plain,d"}, // quoted -> unquoted
			{"a,b,c", 0, "", ",b,c"},
			{"a,b,c", 2, `he said "hi"`, `a,b,"he said ""hi"""`},
		}
		for c in cases {
			r := csv_field_spans(c.line, ',')
			ser := csv_serialize(c.new_val, ',')
			got := fmt.tprintf("%s%s%s", c.line[:r[c.col].s], ser, c.line[r[c.col].e:])
			ok := got == c.want_line
			fmt.printfln("  splice %-12q [%d]=%-10q -> %-16q %s", c.line, c.col, c.new_val, got, "OK" if ok else fmt.tprintf("FAIL want %q", c.want_line))
			if !ok {bad += 1}
		}
	}
	// 4. force_quote: a field that was quoted is written back quoted, even when the
	//    new value would not need it -- what table_edit_commit passes for a quoted
	//    field, so a quote-all export keeps its style.
	{
		got := csv_serialize("plain", ',', force_quote = true)
		ok := got == `"plain"`
		fmt.printfln("  serial %-14q force -> %-16q %s", "plain", got, "OK" if ok else `FAIL want "\"plain\""`)
		if !ok {bad += 1}
		got2 := csv_serialize(`a"b`, ',', force_quote = true)
		ok2 := got2 == `"a""b"`
		fmt.printfln("  serial %-14q force -> %-16q %s", `a"b`, got2, "OK" if ok2 else "FAIL")
		if !ok2 {bad += 1}
	}
	// 5. ONE GRAMMAR, against the FIXTURE. Each of the
	//    three views -- csv_fields (the draw, widths, header), csv_field_into (sort,
	//    filter) and the editor's csv_field_spans -- is compared with the values
	//    written down here, malformed lines above all: those are where two
	//    hand-written parsers disagreed and a click-away deleted the rest of the
	//    row. It used to compare the three with EACH OTHER, which cannot fail now
	//    that all three are one iterator (review of this batch): a grammar change
	//    moved them together and the check stayed green. And splicing a field's own
	//    value back into its span, serialized the way the commit serializes it,
	//    leaves every OTHER field's value unchanged.
	{
		Want :: struct {
			line: string,
			vals: []string,
		}
		corpus := []Want {
			{`5" pipe,steel,3`, {`5" pipe`, "steel", "3"}},
			{`a, "x,y",c`, {"a", ` "x`, `y"`, "c"}},
			{`a,"b"x,c`, {"a", "bx", "c"}}, // trailing bytes after the close are SHOWN
			{`a,"unterminated`, {"a", "unterminated"}},
			{`"q1","q2","q3"`, {"q1", "q2", "q3"}},
			{`a,b,`, {"a", "b", ""}},
			{`a,"b",c`, {"a", "b", "c"}},
			{`"he said ""hi""",x`, {`he said "hi"`, "x"}},
			{``, {""}},
			{`,`, {"", ""}},
			{`"a,b"c",d`, {`a,bc"`, "d"}},
		}
		for w in corpus {
			line := w.line
			vals := csv_fields(line, ',')
			spans := csv_field_spans(line, ',')
			ok := len(vals) == len(w.vals) && len(spans) == len(w.vals)
			key: [256]u8
			for i in 0 ..< len(w.vals) {
				if !ok {break}
				if vals[i] != w.vals[i] {ok = false;break}
				if base.csv_field_value(line, spans[i]) != w.vals[i] {ok = false;break}
				if csv_field_into(line, ',', i, key[:]) != w.vals[i] {ok = false;break}
			}
			if csv_field_into(line, ',', len(w.vals), key[:]) != "" {ok = false}
			fmt.printfln("  views  %-22q %v %s", line, w.vals, "OK" if ok else fmt.tprintf("FAIL a view disagrees with the fixture (fields %v, %d spans)", vals, len(spans)))
			if !ok {bad += 1;continue}
			for i in 0 ..< len(spans) {
				f := spans[i]
				if f.open {continue} // never editable: table_field_at refuses it
				ser := csv_serialize(vals[i], ',', force_quote = f.quoted)
				spliced := fmt.tprintf("%s%s%s", line[:f.s], ser, line[f.e:])
				after := csv_fields(spliced, ',')
				same := len(after) == len(vals)
				for j in 0 ..< len(vals) {
					if !same {break}
					if j != i && after[j] != vals[j] {same = false}
				}
				if !same || after[i] != vals[i] {
					fmt.printfln("  FAIL splice %q [%d] -> %q changed another field (%v -> %v)", line, i, spliced, vals, after)
					bad += 1
				}
			}
		}
	}
	return
}
