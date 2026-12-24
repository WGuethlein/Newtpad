// Layer: program -- the per-document view mode as one value, plus the one place
// that decides whether a stored view is legal for the document it is landing on.
//
// Two callers restore a view onto a Document they did not create: session_restore
// (from session.txt) and doc_reload (across a rebuild). Both used to carry `wrap`
// open-coded and drop md_mode/table on the floor, which is why a restored .md
// always came back plain and an external-change reload silently reset the view.
// Giving them one procedure is the same move block_row_range and doc_row_lex_extent
// made: if the drawn view and the restored view can disagree, eventually they do.
package main

import base "src:base"

Doc_View :: struct {
	wrap:        bool,
	md_mode:     Md_Mode,
	table:       bool,
	table_delim: u8, // 0 = never chosen; doc_view_apply picks one
	// The user's answer about line 0, already folded with the family default by
	// whoever built this view (table_headerless_resolve adopts the family, so the
	// mode carried here is the settled one). Riding in Doc_View rather than being
	// restored beside it is what keeps session restore and a fresh open on one
	// path -- both build a Doc_View and neither has to know that the grid has a
	// second piece of state.
	table_header_mode: Table_Header_Mode,
	// Field wrap. Riding here is what keeps it across a reload and
	// a restore; `wrap` above is still the word-wrap choice underneath.
	field_wrap:        bool,
}

doc_view_capture :: proc(doc: ^Document) -> Doc_View {
	return Doc_View {
		wrap = doc.wrap,
		md_mode = doc_md_stored(doc),
		table = doc.table,
		table_delim = doc.table_delim,
		table_header_mode = doc.table_header_mode,
		field_wrap = doc.field_wrap,
	}
}

// Put `v` onto `doc`, keeping only what this document can actually hold.
//
// Both views are cleared BEFORE either gate is asked, deliberately: doc_can_markdown
// and doc_can_table both short-circuit true when the document is already in that
// view ("already in it keeps it toggleable, so a file can never get stuck"), so
// asking them without clearing first would let any stored value validate itself.
doc_view_apply :: proc(doc: ^Document, v: Doc_View) {
	doc.wrap = v.wrap
	doc.md_mode = .Off
	doc.table = false
	// The third place the grid is left, after leave_table_view and .Toggle_Table's
	// off-branch, and it clears the sort for the same reason they do: the sort is a
	// property of the view and nothing here restores one (Doc_View does not carry
	// it). Cleared unconditionally rather than only when the grid stays off -- a
	// view being applied means the view it describes, and this one describes no
	// sort.
	table_view_reset(doc)

	if doc.kind == .Text && v.md_mode != .Off && doc_can_markdown(doc) {
		doc.md_mode = v.md_mode
	}
	when !HTML_VIEW {doc.md_kept = v.md_mode if doc.md_mode == .Off && doc.file_type == .Html else .Off}
	// A markdown view and the grid are mutually exclusive: md_mode == .Split
	// force-wraps and the table guard in command_dispatch blocks every mutating
	// command, so a document in both is a document in an undefined state. The
	// markdown view is resolved first and the grid yields to it.
	if doc.kind == .Text && v.table && doc.md_mode == .Off && doc_can_table(doc) {
		doc.table = true
		// A grid with table_delim == 0 falls back to ',' in table_compute_widths
		// but nothing ever RECORDS a choice, so a .tsv restored this way would
		// draw one enormous column. Re-choosing costs one bounded line read and
		// is why the delimiter is not persisted in session.txt.
		//
		// The TYPE's delimiter wins over the one the view carried (one producer,
		// filetype.odin): a reload that re-resolved a sniffed `,` file as `;`, or a
		// user who set CSV (semicolon) on a file the grid had split on commas, must
		// not come back split the old way. The carried value is only for a document
		// whose type names no delimiter -- an untitled buffer.
		doc.table_delim = v.table_delim if v.table_delim != 0 && doc_type_info(doc).delim == 0 else table_choose_delim(doc)
		// The grid's horizontal scroll is NOT persisted (session.odin writes
		// doc.top and the caret, not this), so a restored grid always opens at the
		// left edge. That is also the answer to the 2026-07-31 unit change: there
		// is no stored column index anywhere on disk that could be read back as a
		// pixel offset, because the field was never written to disk in either unit.
		doc.table_hscroll_px = 0
		// The header answer, then the resolution, BEFORE the widths are cleared
		// below -- whoever recomputes them (table_draw, one frame later) reads
		// doc.table_headerless to decide whether line 0 counts toward a column's
		// type, so it has to be settled by then.
		//
		// Resolved with NO family default, and that is not an omission: `v`'s mode
		// is already the folded answer (table_headerless_resolve adopts the
		// family), so consulting it again here would be applying a default to a
		// document that has one. It is also what lets this proc stay ignorant of
		// App, which is what session_restore and doc_reload need.
		doc.table_header_mode = v.table_header_mode
		table_headerless_resolve(doc, .Auto)
		// Left empty on purpose: table_draw recomputes when the widths are empty
		// (table.odin:183), so this needs no ^plat.Text and can run from
		// session_restore and doc_reload, neither of which has one.
		clear(&doc.table_widths)
		// ...and the manual widths with them. A restored session re-samples the
		// file from scratch, and a width the user dragged in a previous run would
		// be applied to whatever column happens to sit at that index now.
		table_user_widths_clear(doc)
	}
	// Both markdown views and the grid scroll by whole lines, so a top that
	// landed mid-line would render a partial first row. The toggles re-anchor
	// for the same reason.
	if doc.md_mode != .Off || doc.table {
		doc_top_to_line_start(doc)
	}
	// Field wrap: only on text, and not under a view that refuses it (the grid,
	// either markdown view -- the toggle refuses there too).
	doc.field_wrap = v.field_wrap && doc.kind == .Text && !doc.table && doc.md_mode == .Off
}

// Move doc.top back to the start of its logical line, for the views that scroll
// by whole lines (both markdown views, the grid, a wrap toggle). On a refused
// read the line start is not known: the top stays where it was, rather than
// jumping to a scan floor or to the top of the file, and the frame's
// doc_fault_pending recovery reloads right after.
doc_top_to_line_start :: proc(doc: ^Document) {
	if ls, ok := base.pt_line_start_ex(&doc.pt, doc.top); ok {doc.top = ls}
}
