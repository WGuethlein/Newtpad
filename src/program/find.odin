// Layer: program — incremental find & replace. Literal (case-insensitive,
// ASCII-fold) or regex (core:text/regex over line-aligned blocks), scanned in
// blocks over the piece table. Small buffers scan inline; larger ones scan on a
// worker thread that publishes results incrementally, so a keystroke never waits
// on the file size. Replace reuses the doc's public edit path (undo + nl-delta
// handled). In regex mode the replacement understands .NET/JavaScript capture
// substitution ($1, ${12}, $&, $$) — see find_subst_wanted.
package main

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:text/regex"
import rx_common "core:text/regex/common"
import rx_parser "core:text/regex/parser"
import rx_vm "core:text/regex/virtual_machine"
import "core:strings"
import "core:thread"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

MAX_MATCHES :: 100_000

// Bytes read per block. Cancel is polled per block (and, for regex, per match),
// so this also sets how long a cancel takes to land — which is paid on any edit
// made while a search is running. 256 KB is ~5 ms of regex at the measured
// 16-19 ms/MB, comfortably inside a frame.
SEARCH_BLOCK :: 256 << 10
REGEX_LINE_SLACK :: 1 << 16 // extra bytes allowed to reach the block's line end

// At or below this, scan inline and finish before returning: a worker would cost
// a thread spawn and a pt_view (a tree clone) per keystroke to save well under a
// frame. Above it, the worker earns its keep.
SEARCH_SYNC_MAX :: 256 << 10

// ...and how much of a LARGER buffer the calling thread scans before handing the
// rest to that worker, so the frame a keystroke produces already holds whatever
// the head of the file contains. The worker resumes from the byte this stopped
// on (Scan_State), so nothing is scanned or emitted twice.
//
// This is HANDOFF §6e's owed "pass 1" and the last thing owed against the project rules's
// "no frame ever shows emptiness". The filter view is what needs it: it renders
// filter_lines, so it has nothing at all to show until the search publishes, and
// a viewport-scoped pass cannot help it because the filtered list is not
// viewport-relative.
//
// THE BUDGET IS IN BYTES SCANNED AND IT IS SPENT WHETHER OR NOT ANYTHING WAS
// FOUND. "Scan until the screen is full" is the unbounded main-thread scan that
// roadmap item 1 removed -- a sparse query would walk a multi-GB file looking
// for a sixtieth row. A partly filled first frame is the accepted outcome; a
// frozen one is not.
//
// Bytes SCANNED, not bytes offered: a regex block runs on to the next newline,
// and that run-on is scanned too, so on this bounded pass it is reserved out of
// the budget rather than added on top of it (see scan_regex). It used to be added
// on top, which made "64 KB" mean 131073 bytes on a file with no newline in it.
// The regex path therefore covers ~48 KB of a first paint where the literal path
// covers the whole 64 KB; the number is the cost, not the reach.
//
// **The number came from the measurement below, and the first number was wrong.**
// `newtpad findtest`, section "--- the synchronous first-paint pass ---", times
// find_recompute over two 8 MB buffers -- 60-byte lines, and the same filler with
// no newline in it at all -- and fails the suite if any case exceeds a frame.
// What it prints at this budget, -o:speed (the debug build is ~1.4x worse and
// prints its own numbers from the same run):
//
//	                              60 B lines   no newlines
//	literal, ordinary                0.10 ms       0.10 ms
//	literal, matches constantly      0.11 ms       0.11 ms
//	regex, ordinary                  0.29 ms       0.36 ms
//	regex, scans every byte          2.39 ms       3.17 ms   <- [A-Za-z]+@[a-z]+
//	regex, backtracks hard           7.80 ms      10.98 ms   <- (the|fox|dog)+x
//
// The rejected candidate was 256 KB -- the tidy answer, and the one this was
// first written with, since it makes SEARCH_SYNC_MAX the only number in the file.
// Set the constant to 256 KB and the same test reprints itself as (worst
// fixture, -o:speed then debug):
//
//	regex, scans every byte         14.05 ms   /  20.89 ms
//	regex, backtracks hard          47.19 ms   /  63.47 ms
//
// i.e. 84% of a frame for a pattern a person might plausibly type to find email
// addresses, and nearly three frames for one that backtracks -- on every find
// keystroke, on every file over 256 KB, and a held key delivers two or three
// keystrokes into one frame.
//
// 64 KB is comfortable for the literal path (0.17 ms, 1% of a frame) and AT THE
// EDGE for the regex one: a deliberately backtracking pattern is ~11 ms -o:speed
// and ~15.5 ms in the debug build. If a first screen ever looks too thin in live
// use, the two moves are opposite and both defensible -- raise the LITERAL budget
// (it is nowhere near its own share), or cut the REGEX one (it is what sizes the
// single number). Either one makes this a second, kind-dependent bound to keep
// honest, which is why neither is here yet.
//
// What this is NOT is a bound on regex time in general: core:text/regex
// backtracks, so a pathological pattern is slow per byte at any budget. That
// exposure is pre-existing -- every buffer at or below SEARCH_SYNC_MAX is scanned
// inline whole, and each of the worker's blocks costs the same per byte -- and
// this deliberately does not widen it: below SEARCH_SYNC_MAX nothing changes, and
// above it the inline share is a fraction of one block.
//
// The handoff is also one more BLOCK BOUNDARY per file, so HANDOFF 6d's "a
// pattern spanning a block boundary won't match" gains one more instance. The
// literal path cannot lose a match across it: the block is read with the
// len(query)-1 overlap and the worker resumes at exactly the byte this pass
// stopped issuing from (findtest plants a straddler at SEARCH_FIRST_PAINT - 4).
// The regex path's boundary is a line end, so it carries the same caveat every
// other block already does -- except on the no-newline shape above, where the
// clamp puts it mid-line, which is what REGEX_LINE_SLACK has always meant on a
// file whose lines are longer than the slack.
SEARCH_FIRST_PAINT :: 64 << 10
#assert(SEARCH_FIRST_PAINT <= SEARCH_SYNC_MAX) // or a "small" buffer would be split

// A background search over a private view of the buffer.
//
// Mirrors Line_Index's lifecycle (done/cancel/fault as atomics, cancel-store +
// join + destroy on teardown) but differs in one way that matters: the line
// indexer scans the immutable `original`, while search must see edits, so it
// reads a pt_view — a cloned tree over aliased, never-moving bytes.
//
// The result arrays are allocated once at MAX_MATCHES and never grown. That is
// load-bearing, not a micro-optimization: appending to a [dynamic] moves the
// base pointer and frees the old block, so a main thread reading match i while
// the worker appended would read freed memory. Fixed capacity makes the
// publication protocol — worker writes by index, then stores `count`; reader
// loads `count` and touches only indices below it — actually sound, with a
// single writer and no lock. (Odin's intrinsics.atomic_store/load are
// sequentially consistent, so the release/acquire pairing this needs is
// implied; the entries are written before the count that publishes them.)
// Where a bounded pass stopped, so the next one continues instead of starting
// over. The inline first-paint pass and the worker are two passes over one scan:
// no byte is read twice and no match is emitted twice, which is why the budget
// costs nothing but the handoff. Both halves are asserted, and they need
// different instruments: the emitted-twice half by the match counts in findtest,
// the read-twice half by Search.swept -- a worker that starts over writes the
// same values to the same indices and is invisible in the results.
//
// Both scans advance `pos` a whole block at a time and count newlines over
// exactly the bytes they advance past, so `last_nl` and `nlines` are complete
// for everything below `pos` and a resume needs nothing else. Plain fields, not
// atomics: the inline pass has returned before the worker is created, and
// nothing on the main thread reads these while the worker runs.
Scan_State :: struct {
	pos:     int, // first byte not yet scanned
	n:       int, // matches emitted so far (the worker's private count)
	last_nl: int, // offset of the last newline before pos, -1 if there is none
	nlines:  int, // newlines passed before pos
	// The byte immediately before `pos`, carried across blocks.
	//
	// Whole-word needs the character on EITHER side of a match, and the one
	// before a match at a block's first byte lives in the previous block -- the
	// read buffer only overlaps forward (len(q)-1 bytes, so a match spanning the
	// boundary is found), never backward. Carrying one byte is cheaper than
	// re-reading and cannot be got wrong by a budget that ends mid-block.
	prev:    u8,
}

// Word characters, for whole-word matching. ASCII only, deliberately: the
// literal scanner works on bytes and folds with `lower`, so pretending to know
// where a word boundary falls in UTF-8 would be a promise the rest of the path
// does not keep. A non-ASCII byte is treated as a word character, which makes
// "cafe" not match inside "café" -- the conservative direction.
@(private = "file")
is_word_byte :: proc(c: u8) -> bool {
	return c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 0x80
}

Search :: struct {
	view:       base.Piece_Table, // worker's private read view (worker only)
	at:         Scan_State, // resume point (see Scan_State)
	query:      []u8, // private copy; the find bar's buffer keeps mutating
	regex:      bool,
	case_sens:  bool,
	whole_word: bool,
	matches:    []int, // fixed MAX_MATCHES capacity, written by index
	match_len:  []int,
	line_start: []int, // line start of each match, computed here (see below)
	line_no:    []int, // 1-based line number of each match, counted in the same pass
	count:      int, // atomic: how many entries are published
	// The pattern would not compile. Atomic because the worker sets it and the
	// UI thread reads it once a frame, exactly like `fault`.
	bad_pattern: bool,
	scanned:    int, // atomic: how far the scan has reached, for progress
	// atomic: bytes the scans actually advanced over, ACCUMULATED across both
	// passes. scanned is a position and a resume-from-zero would simply retrace
	// it, so it cannot see one; this can, and "no byte is scanned twice" is
	// otherwise a performance claim with nothing checking it (findtest asserts
	// swept == pt.length once the search is done). One atomic add per 256 KB
	// block is the whole cost.
	swept:      int,
	total:      int,
	done:       bool, // atomic
	cancel:     bool, // atomic
	fault:      bool, // atomic: a read came back short (the file changed underneath a file source)
	truncated:  bool, // atomic: hit MAX_MATCHES
	th:         ^thread.Thread,
	// The file source the worker's view reads, or nil: the worker registers as a
	// background job on it (a SLICED hold, plat.file_source_hold), so a scan of a
	// multi-GB file reopens by ID every 50 ms instead of keeping one handle -- and
	// another program's rename-over blocked -- for the whole scan. Set with the
	// thread; doc_close joins the worker (search_release) before the source closes.
	fsrc:       ^plat.File_Source,
}

@(private = "file")
lower :: proc(b: u8) -> u8 {return b + 32 if b >= 'A' && b <= 'Z' else b}

// `no_jump`: start the search with the auto-select spent, so its first merge --
// which runs inside this call on a file at or below SEARCH_SYNC_MAX -- cannot
// move the caret. `.Filter_Open` needs that (09-10): setting `jumped` after this
// returned was too late for every file small enough to be searched in-line.
find_open :: proc(doc: ^Document, replace_mode: bool, no_jump := false) {
	seed, has := find_seed(doc)
	find_open_seeded(doc, replace_mode, seed, has, no_jump)
}

// What Ctrl+F puts in the field (ui-spec §12, "Selection seeds the search"): the
// selection the user can SEE, through doc_view_sel_text -- in the filter view the
// filter selection's visible text, never the hidden document selection (which
// sits wherever it was when the filter engaged). Under FIND_SEED_MAX bytes only.
FIND_SEED_MAX :: 255
find_seed :: proc(doc: ^Document) -> (string, bool) {
	return doc_view_sel_text(doc, FIND_SEED_MAX)
}

// find_open with the seed already taken -- for a caller that must read it BEFORE
// it changes the view (.Find_Open leaves the filter first).
find_open_seeded :: proc(doc: ^Document, replace_mode: bool, seed: string, has_seed: bool, no_jump := false) {
	doc.find.active = true
	doc.find.replace_mode = replace_mode
	doc.find.field = 0
	if has_seed {
		clear(&doc.find.query)
		append(&doc.find.query, ..transmute([]u8)seed)
	}
	doc.find.last_total = 0
	doc.find.last_current = -1
	find_recompute_core(doc, no_jump)
}

find_close :: proc(doc: ^Document) {
	doc.find.active = false
	doc.find.headroom = 0
	doc.filter = false
	doc.fsel.focus, doc.fsel.drag, doc.fsel.dragging = false, false, false // no list, no keys, no held press
	doc.filter_return.pending = false // a pending restore waits for no search; Ctrl+L re-arms it
	search_release(doc)
}

find_toggle_field :: proc(doc: ^Document) {doc.find.field = 1 - doc.find.field}
// --- the find card (UI spec §12.1, Hearth batch 6) ---------------------------
//
// A floating card over the top right of the editor replaces the full-width find
// bar. ONE producer for its geometry, ui.find_card_layout; find_card below feeds
// it measured widths and the editor's box, and every consumer reads what it
// returns: the draw (main.odin's find_card_draw), the press and the drag in the
// fields, the hover, the pointer shape, the driver's `layout`, and the
// ensure-visible obstruction (find_card_clear). The bar's producers it replaces --
// find_controls, find_actions, find_input_box, find_count_right -- are gone.
//
// The card does NOT push the document down. The bar did (doc_top_bar_h, which
// a dozen readers took as the row grid's origin); the card instead takes exactly
// its own box from the editor -- a press there is the card's, one pixel outside is
// the text's -- and a match scrolled into view is scrolled clear of it.
//
// Options (owner's S2 = A): an Options button opens a menu through the menu
// panel producer (find_option_items, four checked rows with their Alt chords), and
// each option that is ON shows a chip whose × turns it off, so an active regex is
// never invisible. A chip's body opens the menu too; when the chips cannot fit one
// row they fold into one ("3 options") that does.

// Find in All Tabs as the card sees it (find_scope, find_all.odin): `offered`
// when more than one text tab is open -- the option is in the menu only then --
// and `on` when it is also engaged.
Find_Scope :: struct {
	offered, on: bool,
}

// Everything about the card that is not the document, computed ONCE by the caller
// and handed to every procedure that places it (find_env): the draw and the click
// cannot disagree about the scope, the count or the split.
Find_Env :: struct {
	scope:  Find_Scope,
	split:  f32, // app.settings.split_frac: the editor pane's right edge in Split
	count:  string, // find_bar_count's text ("3 of 26", "No matches", an error)
	danger: bool, // no matches, or the pattern does not compile
}

find_env :: proc(app: ^App, doc: ^Document) -> (e: Find_Env) {
	e.scope = find_scope(app)
	e.split = app.settings.split_frac if app != nil else 0.5
	if doc != nil && doc.find.active {e.count, e.danger = find_bar_count(app, doc)}
	return
}

find_card_metrics :: proc() -> ui.Find_Card_Metrics {
	return {
		w_max = sx(452), min_w = sx(200), side = sx(16), top = sx(12), right = sx(24), pad = sx(6),
		row_h = sx(36), field_h = sx(30), field_pad = sx(10), icon = sx(16), icon_gap = sx(8),
		count_min = sx(64), count_gap = sx(8), btn = sx(28), btn_gap = sx(2), field_gap = sx(6),
		chip_h = sx(24), chip_row_h = sx(30), chip_pad_l = sx(8), text_min = sx(48), chip_x = sx(22), chip_gap_x = sx(4), chip_gap = sx(6),
		act_h = sx(30), act_pad = sx(14), act_gap = sx(6), act_min_field = sx(96),
		link_h = sx(26), link_pad = sx(4),
	}
}

// The four options, in the menu's and the chips' order. The chip says the short
// name (spec §12.1); the menu row says the sentence (owner's S2 picture).
Find_Option :: struct {
	chip, row: string,
	cmd:       Command_Id,
}
FIND_OPTIONS := [ui.FIND_CHIP_MAX]Find_Option {
	{"Match case", "Match case", .Find_Toggle_Case},
	{"Whole word", "Match whole words", .Find_Toggle_Word},
	{"Regex", "Use a pattern (regex)", .Find_Toggle_Regex},
	{"All tabs", "Search all open tabs", .Find_Toggle_All_Tabs},
}

find_option_on :: proc(doc: ^Document, scope: Find_Scope, k: int) -> bool {
	switch k {
	case 0:
		return doc.find.case_sens
	case 1:
		return doc.find.whole_word
	case 2:
		return doc.find.regex
	case 3:
		return scope.on
	}
	return false
}

FIND_LINK_FILTER :: "Show only lines with this text" // spec §12.1 / the owner's picture
FIND_LINK_ALL :: "Show all lines" // while the filter is on: the way back

Find_Card_View :: struct {
	using L:    ui.Find_Card,
	chip_cmd:   [ui.FIND_CHIP_MAX]Command_Id, // .None on a folded chip (it opens the menu)
	chip_label: [ui.FIND_CHIP_MAX]string,
	link_label: string,
	env:        Find_Env,
}

// The editor box the card floats over: below the chrome and the filter band (the
// band is a row; the card is not), from the window's left to the editor pane's
// right edge -- the divider in Split, so the card never covers the preview.
find_card_editor :: proc(doc: ^Document, winw, split: f32) -> ui.Rect {
	_, bh := filter_banner_band(doc)
	return {0, CHROME_TOP + bh, doc_editor_right(doc, winw, split), 1 << 20}
}

// THE CARD, laid out. Empty (shown false) when find is closed.
@(optimization_mode = "favor_size")
find_card :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env) -> (V: Find_Card_View) {
	if doc == nil || !doc.find.active {return}
	V.env = env
	in_: ui.Find_Card_In
	in_.editor = find_card_editor(doc, winw, env.split)
	in_.replace = doc.find.replace_mode
	if env.count != "" {in_.count_w = chrome_text_w(text, env.count, UI_SMALL_PX)}
	for o, k in FIND_OPTIONS {
		if !find_option_on(doc, env.scope, k) {continue}
		V.chip_cmd[in_.n_chips] = o.cmd
		V.chip_label[in_.n_chips] = o.chip
		in_.chip_w[in_.n_chips] = chrome_text_w(text, o.chip, UI_SMALL_PX)
		in_.n_chips += 1
	}
	fold := fmt.tprintf("%d options", in_.n_chips)
	in_.fold_w = chrome_text_w(text, fold, UI_SMALL_PX)
	V.link_label = FIND_LINK_ALL if doc.filter else FIND_LINK_FILTER
	in_.link_w = chrome_text_w(text, V.link_label, UI_SMALL_PX)
	in_.act_w = {chrome_text_w(text, "Replace", UI_PX), chrome_text_w(text, "Replace all", UI_PX)}
	V.L = ui.find_card_layout(in_, find_card_metrics())
	if V.folded {
		V.chip_cmd[0] = .None
		V.chip_label[0] = fold
	}
	// A read-only view (table grid, full Preview) takes no edit: the replace row
	// keeps its field (the query and replacement persist) but loses its buttons,
	// so a control that looks live and does nothing is never drawn. Split is NOT
	// read-only -- its left half is the editor.
	if doc_read_only_view(doc) {V.acts = {}}
	return
}

// The command a hit runs, or .None. Options and a chip's body open the menu
// (find_card_opens_menu) rather than run a command.
find_hit_cmd :: proc(V: Find_Card_View, h: ui.Find_Hit) -> Command_Id {
	#partial switch h.kind {
	case .Prev:
		return .Find_Step_Prev
	case .Next:
		return .Find_Step_Next
	case .Close:
		return .Find_Close
	case .Chip_X:
		return V.chip_cmd[h.index]
	case .Replace:
		return .Find_Replace_One
	case .Replace_All:
		return .Find_Replace_All
	case .Link:
		return .Find_Toggle_Filter
	}
	return .None
}

find_card_opens_menu :: proc(h: ui.Find_Hit) -> bool {return h.kind == .Options || h.kind == .Chip}

// The control a click at (mx, my) runs, or .None (the driver and the tests).
find_control_at :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, mx, my: f32) -> Command_Id {
	V := find_card(doc, text, winw, env)
	return find_hit_cmd(V, ui.find_card_hit(V.L, mx, my))
}

// The Options menu (S2 = A), through the menu panel producer like every popup.
// Hangs under the Options button, its right edge on the button's (the Point
// anchor flips left at the window edge, which is where the card always is).
@(private = "file")
fo_has_doc :: proc(app: ^App) -> bool {d := app_active(app);return d != nil && d.kind == .Text}
@(private = "file")
fo_case :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.find.case_sens}
@(private = "file")
fo_word :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.find.whole_word}
@(private = "file")
fo_regex :: proc(app: ^App, _: Menu_Item) -> bool {d := app_active(app);return d != nil && d.find.regex}
@(private = "file")
fo_all :: proc(app: ^App, _: Menu_Item) -> bool {return find_scope(app).on}
@(private = "file")
fo_can_all :: proc(app: ^App) -> bool {return find_scope(app).offered}

find_option_items := []Menu_Item {
	{cmd = .Find_Toggle_Case, text = "Match case", checked = fo_case, enabled = fo_has_doc},
	{cmd = .Find_Toggle_Word, text = "Match whole words", checked = fo_word, enabled = fo_has_doc},
	{cmd = .Find_Toggle_Regex, text = "Use a pattern (regex)", checked = fo_regex, enabled = fo_has_doc},
	{},
	{cmd = .Find_Toggle_All_Tabs, text = "Search all open tabs", checked = fo_all, enabled = fo_can_all},
}

find_options_open :: proc(app: ^App, V: Find_Card_View, keyboard := false) {
	o := V.options
	menu_open_target(app, find_option_items, o.x + o.w, o.y + o.h + sx(4), {}, keyboard)
}

// A find card field -- row 0 the query, row 1 the replace field -- as one
// geometry: its text box, its glyph stops, the caret and the selection. The draw,
// the click, the drag and the I-beam all read this (chrome_field.odin). The box
// handed to the field layout is the card's TEXT area (after the icon, before the
// count), with no padding of its own: the card's layout already placed it.
find_field :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, row: int) -> Chrome_Field {
	V := find_card(doc, text, winw, env)
	return find_field_of(doc, text, V, row)
}

find_field_of :: proc(doc: ^Document, text: ^plat.Text, V: Find_Card_View, row: int) -> Chrome_Field {
	r := V.text if row == 0 else V.r_text
	buf := doc.find.query[:] if row == 0 else doc.find.replace[:]
	st := doc.find.fstate[0 if row == 0 else 1]
	field_sync(&st, buf) // on a copy: a layout does not write state
	return chrome_field_layout(text, buf, st, r.x, r.y, r.w, r.h, 0, UI_PX)
}

// The find field row (0 or 1) under a point, or -1: the whole FIELD box (icon
// and count included) is the field's, as it is drawn.
find_field_at :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, mx, my: f32) -> int {
	if doc == nil || !doc.find.active {return -1}
	V := find_card(doc, text, winw, env)
	#partial switch ui.find_card_hit(V.L, mx, my).kind {
	case .Field:
		return 0
	case .Replace_Field:
		return 1
	}
	return -1
}

// A press (or, while dragging, a move) at mx in find field `row`: focus that
// field and put the caret at the nearest glyph stop. `extend` keeps the anchor
// (Shift+click, and every frame of a drag after the press).
find_field_press :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, row: int, mx: f32, extend: bool) {
	if doc == nil || !doc.find.active || row < 0 || row > 1 {return}
	doc.find.field = row
	doc.fsel.focus = false // a click in the field gives it the keyboard back
	cf := find_field(doc, text, winw, env, row)
	st := &doc.find.fstate[row]
	field_sync(st, (doc.find.query[:] if row == 0 else doc.find.replace[:]))
	st.caret = chrome_field_offset_at(cf, mx)
	if !extend {st.anchor = st.caret}
}

// --- the obstruction: a match is never scrolled under the card -----------------
//
// The card covers the editor's top right. After the update phase has scrolled
// the current match into view (doc_ensure_cursor_visible, or the filter view's
// filter_ensure_caret_visible), this moves the view so the match is not under
// it: the view scrolls UP (the match row moves down) until the match's first
// row starts below the card. When the view is already at its first row and
// cannot scroll up, the card gets HEADROOM instead -- extra space above the first
// row while the view is at the top (VS Code's editor.find.addExtraSpaceOnTop) --
// so a match on line 1 is cleared too. Only the rows the match is ON move; a
// match beside the card (left of it) moves nothing.
//
// Run when the match moved (the caret, a reveal) or the card changed height --
// never every frame, or a match could not be scrolled under the card by hand.
//
// `rows` / `drawn` as doc_ensure_cursor_visible takes them. Returns true when it
// moved the view.

// The current match's rects on screen (the selection's, in either view), and the
// row index of the first one. 0 rects when there is no selection on screen.
@(private = "file")
fc_match_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, drawn: int, out: []plat.Quad) -> int {
	return doc_selection_rects(doc, t, px, char_w, drawn, out)
}

// Is any rect of the current match under the card's box?
find_card_covers_match :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, drawn: int, card: ui.Rect) -> bool {
	q: [64]plat.Quad
	n := fc_match_rects(doc, t, px, char_w, drawn, q[:])
	for r in q[:n] {
		if r.pos.x < card.x + card.w && card.x < r.pos.x + r.size.x && r.pos.y < card.y + card.h && card.y < r.pos.y + r.size.y {return true}
	}
	return false
}

// The headroom the card asks for, in pixels, and whether the view is at the
// position that shows it (the first row). Part of the row grid's origin
// (doc_top_inset), so the draw, the hit test and the row count move together.
find_headroom :: proc(doc: ^Document) -> f32 {
	if doc == nil || !doc.find.active || doc.find.headroom <= 0 {return 0}
	if doc_filtering(doc) {
		if doc.filter_top != 0 || doc.filter_top_off != 0 {return 0}
	} else if doc.top != 0 {
		return 0
	}
	return doc.find.headroom
}

find_card_clear :: proc(doc: ^Document, t: ^plat.Text, card: ui.Rect, px, char_w: f32, winh: f32) -> bool {
	if doc == nil || !doc.find.active || card.w <= 0 || doc.kind != .Text || doc.table {return false}
	if doc.md_mode == .Preview {return false}
	lh := line_height(px)
	bottom := card.y + card.h + sx(4) // a little air below the card
	moved := false
	// Headroom is sized for the hit being shown NOW: start from none, and the
	// loop gives back exactly what this hit needs. Kept instead, it only ever
	// grew -- an early hit under the card while typing left the whole view
	// pushed down for a later hit far from it.
	if doc.find.headroom > 0 {
		doc.find.headroom = 0
		moved = true
	}
	// At most two passes: scroll up, then (at the first row) headroom.
	for pass in 0 ..< 3 {
		doc_update_top_inset(doc)
		doc_update_hscroll(doc) // ensure-visible may just have panned: the rects read H_SCROLL
		drawn := doc_drawn_rows(doc, winh, lh)
		rows := doc_visible_rows(doc, winh, lh)
		q: [64]plat.Quad
		n := fc_match_rects(doc, t, px, char_w, drawn, q[:])
		hit := -1
		for r, i in q[:n] {
			if r.pos.x < card.x + card.w && card.x < r.pos.x + r.size.x && r.pos.y < card.y + card.h && card.y < r.pos.y + r.size.y {hit = i;break}
		}
		if hit < 0 {return moved}
		// Move from the match's FIRST rect, so every row of it ends below the card.
		need := bottom - q[0].pos.y
		if need <= 0 {return moved}
		k := int((need + lh - 1) / lh)
		at_top := doc.top == 0 if !doc_filtering(doc) else (doc.filter_top == 0 && doc.filter_top_off == 0)
		if !at_top {
			if pass >= 2 {break}
			if doc_filtering(doc) {filter_scroll(doc, t, -k, rows)} else {doc_scroll(doc, t, -k, rows)}
			moved = true
			continue
		}
		// At the first row: headroom, in whole rows so the grid stays on its pitch.
		doc.find.headroom += f32(k) * lh
		moved = true
	}
	doc_update_top_inset(doc)
	return moved
}

find_toggle_regex :: proc(doc: ^Document) {doc.find.regex = !doc.find.regex;find_query_changed(doc)}
find_toggle_case :: proc(doc: ^Document) {doc.find.case_sens = !doc.find.case_sens;find_query_changed(doc)}
find_toggle_word :: proc(doc: ^Document) {doc.find.whole_word = !doc.find.whole_word;find_query_changed(doc)}

@(private = "file")
active_buf :: proc(doc: ^Document) -> ^[dynamic]u8 {
	return &doc.find.query if doc.find.field == 0 else &doc.find.replace
}

find_input_rune :: proc(doc: ^Document, r: rune) {
	// Typing with the filter list focused goes to the query and gives it the
	// keyboard back (filter-selection spec, owner decision: typing refocuses).
	doc.fsel.focus = false
	bytes, n := utf8.encode_rune(r)
	// At the caret, replacing any selection (chrome_field.odin). It appended.
	field_insert(active_state(doc), active_buf(doc), string(bytes[:n]))
	if doc.find.field == 0 {find_query_changed(doc)}
}

@(private = "file")
active_state :: proc(doc: ^Document) -> ^Field_State {
	return &doc.find.fstate[0 if doc.find.field == 0 else 1]
}

// Caret motion inside the focused find field (Left/Right/Home/End, Shift
// extends). No search restart: the query's bytes do not change.
find_field_move :: proc(doc: ^Document, mv: Field_Move, extend: bool) {
	if doc == nil || !doc.find.active {return}
	field_move(active_state(doc), active_buf(doc)[:], mv, extend)
}

find_field_delete :: proc(doc: ^Document) {
	if doc == nil || !doc.find.active {return}
	if field_delete(active_state(doc), active_buf(doc)) && doc.find.field == 0 {find_query_changed(doc)}
}

find_field_select_all :: proc(doc: ^Document) {
	if doc == nil || !doc.find.active {return}
	field_select_all(active_state(doc), active_buf(doc)[:])
}

// Ctrl+V into whichever field has focus. Pure over the clipboard's text so the
// decision below can be driven headlessly -- the HWND read lives in the dispatch.
//
// ONE LINE ONLY, and this is a decision rather than a limitation. Both fields are
// a single row of the find bar: there is no second row to draw a newline onto, so
// pasting a multi-line clipboard would leave a query whose tail is invisible and,
// in the search field, one that matches nothing on a line-oriented scan. The
// first line is what a user copying a word out of the document meant, and it is
// what VS Code's find box takes too.
//
// THE SPLIT IS ON EITHER TERMINATOR, not on LF. It was `index_byte('\n')` plus a
// trailing-\r trim, which handles LF and CRLF and quietly fails on CR alone: a
// classic-Mac or old-Excel clipboard ("one\rtwo") has no LF at all, so the whole
// thing became one field value with a raw control byte inside it -- drawn as
// whatever the font has for U+000D and carried into the search pattern. Whichever
// terminator comes first ends the line; the \r trim stays for the CRLF case, where
// the split lands after the \r.
//
// AND IT IS CAPPED. find_input_rune is bounded by how fast a human types; a paste
// is bounded by the clipboard, and a copied log file is megabytes. Every byte
// appended to field 0 goes through find_query_changed, which restarts the search
// worker with the new pattern, so an uncapped paste hands a multi-megabyte pattern
// to the scan in one keystroke. Latency, not data loss -- but the cap costs a
// comparison, and the field cannot display a hundredth of what it admits anyway.
// Truncation backs off to a rune boundary so a clipped multi-byte character is
// never appended as a fragment.
FIND_PASTE_CAP :: 1024 // ~10x what the widest find bar can ever show

find_paste :: proc(doc: ^Document, s: string) {
	if doc == nil || !doc.find.active {return}
	line := s
	if i := strings.index_any(line, "\n\r"); i >= 0 {line = line[:i]}
	line = strings.trim_right(line, "\r")
	if len(line) > FIND_PASTE_CAP {
		n := FIND_PASTE_CAP
		for n > 0 && (line[n] & 0xC0) == 0x80 {n -= 1} // don't split a rune
		line = line[:n]
	}
	if len(line) == 0 {return}
	field_insert(active_state(doc), active_buf(doc), line)
	if doc.find.field == 0 {find_query_changed(doc)}
}

// The selection, else the whole rune before the caret (it was always the last
// rune, the field being append-only until Hearth batch 2).
find_backspace :: proc(doc: ^Document) {
	if field_backspace(active_state(doc), active_buf(doc)) && doc.find.field == 0 {find_query_changed(doc)}
}

// --- search lifecycle ---

// Stop the worker and wait for it. Must complete before anything the worker's
// view points into goes away (pt_destroy's chunks, or a file source being
// detached), and before results are consumed as final.
@(private = "file")
search_stop :: proc(doc: ^Document) {
	s := &doc.search
	if s.th != nil {
		intrinsics.atomic_store(&s.cancel, true)
		thread.join(s.th)
		thread.destroy(s.th)
		s.th = nil
		base.pt_view_destroy(&s.view)
	}
	if s.query != nil {
		delete(s.query)
		s.query = nil
	}
}

// Reclaim a worker that has FINISHED: join it and drop its view, and nothing
// else. search_stop also frees s.query, which is what a restart wants and what
// an extension (find_extend) cannot have.
@(private = "file")
search_join :: proc(doc: ^Document) {
	s := &doc.search
	if s.th == nil {return}
	thread.join(s.th)
	thread.destroy(s.th)
	s.th = nil
	base.pt_view_destroy(&s.view)
}

// Let go of the worker's view when the search has finished; restart one that is
// still scanning. (Its caller was doc_detach_mapping, which the block-read swap
// deleted; tailfollowtest still drives it.)
//
// `done` alone decides it. It used to also require a live thread, so a finished
// search whose worker had already been joined -- or that never needed one --
// was restarted for nothing, re-selecting its first match on the first growth.
find_detach_view :: proc(doc: ^Document) {
	if intrinsics.atomic_load(&doc.search.done) {
		search_join(doc) // a no-op when there is no thread
		return
	}
	find_invalidate(doc)
}

// Bytes were appended at the end of the buffer (doc_absorb_append). Every match
// below the old end is still exactly where it was, so a live search is EXTENDED
// over the new tail instead of restarted. A restart is what tail-following with
// the find bar open used to cost: search_reset clears `jumped` and `current`, so
// the next merge re-selected the caret-nearest match and scrolled to it, and it
// emptied the filter list -- which, on a file over SEARCH_SYNC_MAX, put the
// unfiltered document on screen until the worker caught up.
find_absorb_append :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	// Nothing live to keep: closed, already owed a restart, or never run.
	if !f.active || f.dirty || s.matches == nil || s.query == nil || len(f.query) == 0 {
		find_invalidate(doc)
		return
	}
	// Still scanning the old bytes (over a view, which the append does not
	// disturb). Extend once it finishes; find_merge checks.
	if !intrinsics.atomic_load(&s.done) {
		f.tail_owed = true
		return
	}
	find_extend(doc)
}

// Rescan from the start of the last line the finished scan had walked into, to
// the new end. The matches already published at or past that line are dropped
// first and re-found in the same order, so every index below them -- `current`
// included -- keeps meaning the same match. The result is the result a fresh
// search over the grown buffer gives (tailfollowtest asserts exactly that, list
// and count, at the seam), and the argument is short only for the LITERAL scan:
//
//   - its matches do not depend on where blocks fall (it overlaps every block by
//     the query's length), so resuming anywhere loses nothing;
//   - a query with no '\n' cannot span one, so a match not found before the
//     append lies wholly on the old last line, at or past `ls`;
//   - whole-word judges the byte before a match (on the old last line, or the
//     '\n' before it) and the byte after (on that line too, or in the new bytes),
//     so every judgment the append can change is for a match at or past `ls`.
//
// The REGEX scan has none of those properties. A pattern can match across a '\n'
// (`o\nb`), so a match can start lines before `ls`; and its matches depend on
// where its blocks fall (findings 09-01), which a resumed scan cannot reproduce
// -- a buffer that crosses SEARCH_SYNC_MAX by growing is even split differently
// from its first byte. So regex mode, and a literal query that contains a '\n'
// (find_open seeds the query from a selection), RE-RUN from the top instead,
// behind a hold that keeps the current result set on screen until the new one is
// complete (find_rerun_held). Slower on a big file, and equal by construction.
@(private = "file")
find_extend :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	f.tail_owed = false
	search_join(doc)
	// A faulted or invalid search has nothing to extend. Either way the published
	// results are still true as far as they go.
	if intrinsics.atomic_load(&s.fault) || intrinsics.atomic_load(&s.bad_pattern) {return}
	resumable := !s.regex
	for b in s.query {if b == '\n' {resumable = false}}
	if !resumable {
		find_rerun_held(doc)
		return
	}

	ls := clamp(s.at.last_nl + 1, 0, doc.pt.length)
	k := intrinsics.atomic_load(&s.count)
	for k > 0 && s.matches[k - 1] >= ls {k -= 1}
	// A current match that is about to be re-found is asked for again by offset:
	// at the seam the re-found set can differ (a whole-word match the append
	// extended into a longer word is gone), and an index past `k` could then name
	// a different match.
	if f.current >= k && f.current < len(f.matches) {
		f.reselect = f.matches[f.current] + 1
		f.current = -1
	}
	// A filter line at or past `ls` came only from matches at or past it (lines
	// are disjoint and `ls` is a line start), so the list trims to exactly the
	// lines of the surviving matches.
	filter_lines_trim_at(doc, ls)
	// The trim keeps filter_gen, so a filter selection on a trimmed line would
	// stay live -- and the rescan may not list that line again (the append grew
	// `d ERROR` into `d ERRORX more`, which a whole-word ERROR no longer matches).
	// Owed, not done here: the rescan may re-find the line, and dropping the
	// selection now would lose it on every append to a file with no final
	// newline. find_merge settles it once the extension is merged to the end
	// (find_sel_recheck_owed).
	f.sel_recheck = true
	f.merged = min(f.merged, k)
	f.matches, f.match_len = s.matches[:f.merged], s.match_len[:f.merged]
	// An append never auto-selects. The jump exists for a query being typed; here
	// it would move the selection and the view on a file the user is watching.
	f.jumped = true

	// nlines counts every newline up to and including last_nl, which is exactly
	// the newlines before `ls`.
	s.at = {pos = ls, n = k, last_nl = ls - 1, nlines = s.at.nlines, prev = '\n' if ls > 0 else 0}
	intrinsics.atomic_store(&s.count, k)
	intrinsics.atomic_store(&s.scanned, ls)
	intrinsics.atomic_store(&s.swept, ls) // so swept == length again once this is done
	intrinsics.atomic_store(&s.done, false)
	intrinsics.atomic_store(&s.cancel, false)
	// A full array that is now holding fewer (the trim above) has room again; if
	// the rescan reaches MAX_MATCHES, emit sets this back, so the flag says what
	// a fresh search's would.
	intrinsics.atomic_store(&s.truncated, false)
	s.total = doc.pt.length
	// The same split find_recompute makes, measured from `ls`: an ordinary tail is
	// finished inline, in this frame; a big one gets a first paint and a worker.
	scan_all(s, &doc.pt, max(int) if doc.pt.length - ls <= SEARCH_SYNC_MAX else ls + SEARCH_FIRST_PAINT)
	if !intrinsics.atomic_load(&s.done) {
		if intrinsics.atomic_load(&s.fault) {
			intrinsics.atomic_store(&s.done, true)
		} else {
			s.view = base.pt_view(&doc.pt)
			s.fsrc = doc.fsrc
			s.th = thread.create_and_start_with_data(s, search_worker)
		}
	}
	find_merge(doc)
}

// What the find bar keeps showing while a re-run it does not trust yet scans
// (find_rerun_held). Copies, because the re-run writes the result arrays from
// index 0 and `matches` used to be a slice of them.
Find_Hold :: struct {
	on:         bool,
	matches:    []int,
	lens:       []int,
	current_at: int, // offset of the match that was current, -1 = none
	top_line:   int, // the filter view's top row, as that row's line start; -1 = none
	top_back:   int, // ...and the Gap rows above the real row there (filter_top_ref)
	truncated:  bool,
}

@(private = "file")
find_hold_drop :: proc(f: ^Find) {
	delete(f.hold.matches)
	delete(f.hold.lens)
	f.hold = {}
}

// Re-run the search from the top over the whole buffer -- so its answer is a
// fresh search's, by construction -- WITHOUT anything on screen moving while it
// runs: the published matches, the current one, the filter list and its top row
// all stay as they are until the new result set is complete, and are then
// replaced in one merge (find_hold_release) that keeps the current match and the
// filter list's top row by OFFSET. No auto-jump, and the selection and doc.top
// are never touched. The reload path's carry-over, without the reload.
//
// On a buffer at or below SEARCH_SYNC_MAX the re-run finishes inside this call,
// so the hold is taken and released in the same merge and nothing is ever drawn
// from it.
@(private = "file")
find_rerun_held :: proc(doc: ^Document) {
	find_recompute_core(doc, true, true)
}

// A held re-run finished: publish it in place of the set the hold kept on
// screen.
@(private = "file")
find_hold_release :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	want, top_line, top_back := f.hold.current_at, f.hold.top_line, f.hold.top_back
	find_hold_drop(f)
	n := intrinsics.atomic_load(&s.count)
	f.truncated = intrinsics.atomic_load(&s.truncated)
	f.matches, f.match_len = s.matches[:n], s.match_len[:n]
	filter_lines_reset(doc)
	for i in 0 ..< n {filter_lines_push(doc, s.line_start[i], s.line_no[i])}
	f.merged = n
	f.current = -1
	if want >= 0 {
		for m, i in f.matches {
			if m < want {continue}
			if m == want {f.current = i}
			break
		}
	}
	if top_line >= 0 {
		// The first row at or after the held top line, through the row model.
		i := filter_top_resolve(doc, top_line, top_back)
		doc.filter_top = clamp(i, 0, doc_filter_max_top(doc, max(1, doc.view_rows)))
		doc.filter_top_off = 0
	}
	if n > 0 {
		f.last_total = n
		f.last_current = f.current
	}
	// The released list is complete, and it replaced the old one under the SAME
	// filter_gen (find_recompute_core puts it back), so a selection whose line the
	// re-run no longer lists would otherwise stay live. Settle it now.
	filter_sel_recheck(doc)
}

// An extension (find_extend) trimmed the list; once the rescan is merged to the
// end, drop a filter selection whose ends are no longer on listed lines. Deferred
// from find_merge, so it runs after whichever merge completes the scan -- inside
// find_extend for an ordinary tail, frames later for a big one.
@(private = "file")
find_sel_recheck_owed :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	if !f.sel_recheck || f.hold.on || f.dirty {return}
	if !intrinsics.atomic_load(&s.done) || f.merged != intrinsics.atomic_load(&s.count) {return}
	f.sel_recheck = false
	filter_sel_recheck(doc)
}

// Re-run the search on a document a reload just rebuilt, keeping what the user
// was looking at: no auto-jump, and the match that was current made current
// again if it is still there (by offset -- a new result set's indices mean
// nothing).
find_rerun_after_reload :: proc(doc: ^Document, current_at: int) {
	if !doc.find.active || len(doc.find.query) == 0 {return}
	find_recompute_core(doc, true)
	if current_at >= 0 {
		doc.find.reselect = current_at + 1
		find_merge(doc)
	}
}

// Stop the worker and free the result arrays. Only on find close / doc close —
// an edit must not free arrays that f.matches still slices.
search_release :: proc(doc: ^Document) {
	search_stop(doc)
	find_count_stop(doc) // the count-only twin reads the same view (doc_close)
	s := &doc.search
	delete(s.matches)
	delete(s.match_len)
	delete(s.line_start)
	delete(s.line_no)
	s.matches, s.match_len, s.line_start, s.line_no = nil, nil, nil, nil
	find_hold_drop(&doc.find)
	doc.find.matches, doc.find.match_len = nil, nil
	doc.find.merged = 0
}

// An edit invalidates every match offset. Stop the worker but defer the restart
// to the next frame, so find_replace_all's edit-per-match loop costs one restart
// instead of one per match.
// Deliberately not gated on find.active: doc_recover_from_fault calls this to
// guarantee the worker is joined before the source is reloaded or frozen, and that must
// hold regardless of what the find bar is doing.
find_invalidate :: proc(doc: ^Document) {
	search_stop(doc)
	// A count of the other tabs' kind is just as stale, and joined here for the
	// same reason (fault recovery). find_all_tick restarts it from the revision.
	find_count_stop(doc)
	doc.find.dirty = true
}

@(private = "file")
search_reset :: proc(doc: ^Document) {
	s := &doc.search
	search_stop(doc)
	if s.matches == nil {
		s.matches = make([]int, MAX_MATCHES)
		s.match_len = make([]int, MAX_MATCHES)
		s.line_start = make([]int, MAX_MATCHES)
		s.line_no = make([]int, MAX_MATCHES)
	}
	intrinsics.atomic_store(&s.count, 0)
	intrinsics.atomic_store(&s.scanned, 0)
	intrinsics.atomic_store(&s.swept, 0)
	intrinsics.atomic_store(&s.done, false)
	intrinsics.atomic_store(&s.cancel, false)
	intrinsics.atomic_store(&s.fault, false)
	// Cleared with every other per-search flag. Left set, one bad pattern would
	// mark every later search invalid -- including the corrected one the user
	// just typed, which is the moment it matters most.
	intrinsics.atomic_store(&s.bad_pattern, false)
	intrinsics.atomic_store(&s.truncated, false)
	s.at = {pos = 0, n = 0, last_nl = -1, nlines = 0, prev = 0} // scan from the top again
	s.total = doc.pt.length
	s.regex = doc.find.regex
	s.case_sens = doc.find.case_sens
	s.whole_word = doc.find.whole_word

	f := &doc.find
	find_hold_drop(f) // a restart supersedes a held re-run (find_recompute_core re-takes one if asked)
	f.matches, f.match_len = s.matches[:0], s.match_len[:0]
	f.merged = 0
	f.jumped = false
	f.dirty = false
	f.current = -1
	f.tail_owed = false // a restart scans the tail anyway
	f.reselect = 0
	f.hop = 0 // a new query is not the step that landed here
	filter_lines_reset(doc)
	doc.filter_top, doc.filter_top_off = 0, 0
	// Every restart makes the filter rows mean something new, so a filter
	// selection taken over the old ones is stale (filter_sel_live). The held
	// re-run puts the old generation back -- see find_recompute_core.
	doc.filter_gen += 1
}

// A query change invalidates the previous count; a buffer change (replace) does
// not. Deliberately not folded into find_recompute, which both call: keeping the
// last count across a replace is exactly what stops the flicker to zero.
@(private = "file")
find_query_changed :: proc(doc: ^Document) {
	doc.find.last_total = 0
	doc.find.last_current = -1
	find_recompute(doc)
}

find_recompute :: proc(doc: ^Document) {
	find_recompute_core(doc, false)
}

// `no_jump`: start the new search with the auto-select already spent, so its
// first merge (below, in this very call) cannot move the selection. A reload's
// re-run needs that; a query the user is typing must not have it.
//
// `hold`: keep what is published on screen until this run completes (Find_Hold,
// find_rerun_held). Taken BEFORE search_reset, which frees and clears all of it.
@(private = "file")
find_recompute_core :: proc(doc: ^Document, no_jump: bool, hold := false) {
	h: Find_Hold
	cur := -1
	lines, nos: [dynamic]int
	top, top_off := doc.filter_top, doc.filter_top_off
	if hold {
		f0 := &doc.find
		h.on = true
		h.matches = make([]int, len(f0.matches))
		copy(h.matches, f0.matches)
		h.lens = make([]int, len(f0.match_len))
		copy(h.lens, f0.match_len)
		h.current_at = -1
		if f0.current >= 0 && f0.current < len(f0.matches) {
			cur = f0.current
			h.current_at = f0.matches[cur]
		}
		h.top_line, h.top_back, _ = filter_top_ref(doc) // a ROW index, through the row model (-1 = none)
		h.truncated = f0.truncated
		// The filter list itself moves aside untouched; search_reset clears the
		// (now empty) fields and the release rebuilds them.
		lines, nos = filter_lines_take(doc)
	}
	gen := doc.filter_gen
	search_reset(doc)
	// A held re-run is an append's, not a new query's: the rows it will publish
	// are the same rows plus new ones, so the filter selection survives it.
	// find_hold_release re-checks that the selection's ends are still listed
	// (filter_sel_recheck), as find_merge does after an extension's trim.
	if hold {doc.filter_gen = gen}
	f := &doc.find
	s := &doc.search
	if hold {
		filter_lines_put(doc, lines, nos)
		doc.filter_top, doc.filter_top_off = top, top_off
		f.hold = h
		f.matches, f.match_len = h.matches, h.lens
		f.current = cur
		f.truncated = h.truncated
	}
	if no_jump {f.jumped = true}
	if len(f.query) == 0 {
		intrinsics.atomic_store(&s.done, true)
		return
	}
	s.query = make([]u8, len(f.query))
	copy(s.query, f.query[:])

	// One pass on this thread first, always, over the live tree — no view, no
	// thread. A buffer at or below SEARCH_SYNC_MAX is finished outright by it,
	// exactly as before; a larger one gets SEARCH_FIRST_PAINT bytes and leaves
	// s.at at the byte the worker picks up from. Either way the find_merge below
	// publishes what it found into this very frame. See SEARCH_FIRST_PAINT for
	// the budget and the measurement behind it.
	scan_all(s, &doc.pt, max(int) if doc.pt.length <= SEARCH_SYNC_MAX else SEARCH_FIRST_PAINT)
	if !intrinsics.atomic_load(&s.done) {
		if intrinsics.atomic_load(&s.fault) {
			// The file changed underneath the inline pass. doc_fault_pending
			// picks the flag up and recovers the document; handing the same
			// buffer to a worker would only fault it again. Nothing further is
			// coming, so say so rather than leave the UI polling (and find_wait
			// spinning) for a search that will never publish.
			intrinsics.atomic_store(&s.done, true)
		} else {
			s.view = base.pt_view(&doc.pt)
			s.fsrc = doc.fsrc
			s.th = thread.create_and_start_with_data(s, search_worker)
		}
	}
	find_merge(doc)
}

// --- count-only searches (Find in All Tabs, find_all.odin) ---------------------
//
// A tab that is not in front needs one number from the find bar's query: how many
// matches it holds. Not the result arrays (4 x MAX_MATCHES ints, 3.2 MB a tab),
// not the filter list, not the caret jump -- so not doc.search. The SAME scan,
// though: scan_all over a pt_view on the same worker, holding a file source in
// the same 50 ms slices (search_worker), so a count cannot disagree with what the
// tab's own find bar will find when a step lands there. Owned by the Document,
// so doc_close, a reload and fault recovery stop it where they stop doc.search
// (search_release, find_invalidate).
Find_Count :: struct {
	s:      Search, // count-only: matches == nil (emit)
	key:    u64, // find_query_key of the query it counts
	rev:    u64, // doc.revision it was started at
	length: int, // ...and doc.pt.length (an append moves no revision)
	live:   bool, // `s` holds a count started for (key, rev, length)
}

// Does `c` describe this document now, for this query?
find_count_current :: proc(doc: ^Document, key: u64) -> bool {
	c := &doc.fcount
	return c.live && c.key == key && c.rev == doc.revision && c.length == doc.pt.length
}

// Start counting `query` in `doc`. A buffer at or below SEARCH_SYNC_MAX is
// counted here, inline, exactly as find_recompute scans one; a larger one gets
// a worker and nothing inline (the count is not on screen until it is a number).
// Returns whether a worker was started.
find_count_start :: proc(doc: ^Document, key: u64, query: []u8, regex, case_sens, whole_word: bool) -> (worker: bool) {
	find_count_stop(doc)
	c := &doc.fcount
	s := &c.s
	s^ = {}
	s.at = {pos = 0, n = 0, last_nl = -1, nlines = 0, prev = 0}
	s.total = doc.pt.length
	s.regex, s.case_sens, s.whole_word = regex, case_sens, whole_word
	s.query = make([]u8, len(query))
	copy(s.query, query)
	c.key, c.rev, c.length, c.live = key, doc.revision, doc.pt.length, true
	if doc.pt.length <= SEARCH_SYNC_MAX {
		scan_all(s, &doc.pt, max(int))
		// A fault ends it: nothing more is coming (find_recompute_core's rule).
		if !intrinsics.atomic_load(&s.done) {intrinsics.atomic_store(&s.done, true)}
		return false
	}
	s.view = base.pt_view(&doc.pt)
	s.fsrc = doc.fsrc
	s.th = thread.create_and_start_with_data(s, search_worker)
	return true
}

// Stop and forget the count: join the worker, drop its view and its query.
find_count_stop :: proc(doc: ^Document) {
	c := &doc.fcount
	s := &c.s
	if s.th != nil {
		intrinsics.atomic_store(&s.cancel, true)
		thread.join(s.th)
		thread.destroy(s.th)
		s.th = nil
		base.pt_view_destroy(&s.view)
	}
	if s.query != nil {
		delete(s.query)
		s.query = nil
	}
	c.live = false
}

// The count as published so far. `done` once the scan has ended; `truncated` at
// MAX_MATCHES (the same cap a tab's own search stops at).
find_count_read :: proc(doc: ^Document) -> (n: int, done, truncated: bool) {
	s := &doc.fcount.s
	done = intrinsics.atomic_load(&s.done)
	n = intrinsics.atomic_load(&s.count)
	truncated = intrinsics.atomic_load(&s.truncated)
	return
}

// A finished worker is joined (its view dropped) once per frame, so a large tab
// holds no clone of its tree after its count is in.
find_count_reap :: proc(doc: ^Document) {
	s := &doc.fcount.s
	if s.th == nil || !intrinsics.atomic_load(&s.done) {return}
	thread.join(s.th)
	thread.destroy(s.th)
	s.th = nil
	base.pt_view_destroy(&s.view)
}

@(private = "file")
search_worker :: proc(data: rawptr) {
	s := (^Search)(data)
	if s.fsrc != nil {plat.file_source_hold(s.fsrc)}
	defer if s.fsrc != nil {plat.file_source_release(s.fsrc)}
	// Unbounded: resumes at s.at.pos and runs to the end of the buffer.
	scan_all(s, &s.view, max(int))
}

// Take whatever the worker has published into the document's view of the
// results. Runs once per frame; single reader, and it only ever reads indices
// the worker has released.
find_merge :: proc(doc: ^Document) {
	f := &doc.find
	s := &doc.search
	if !f.active {return}
	// A return to the filter view waiting for its top line to be published
	// (filter_return_apply) retries after every merge, whichever way it exits.
	defer if doc.filter_return.pending {filter_return_apply(doc)}
	defer find_sel_recheck_owed(doc)
	if f.dirty && s.th == nil {
		find_recompute(doc) // an edit landed; restart once, here
		return
	}
	// A held re-run (find_rerun_held) has finished: its results replace the held
	// ones in one step. Before the tail_owed check, so an append that arrived
	// during the re-run is applied to the NEW set rather than restarting the
	// re-run forever on a file that grows faster than it can be scanned.
	if f.hold.on && !f.dirty && intrinsics.atomic_load(&s.done) {find_hold_release(doc)}
	// An append arrived mid-scan and the scan has now finished: extend it
	// (find_absorb_append). find_extend merges what it finds itself.
	if f.tail_owed && !f.dirty && intrinsics.atomic_load(&s.done) {
		find_extend(doc)
		return
	}
	// Still re-running behind a hold: the held set is what is on screen.
	if f.hold.on {return}
	if s.matches == nil {return}

	// `scanned` and `done` are read BEFORE `count`, and the order is load-bearing.
	// A scan stores count first and scanned/done after it, so a scanned read
	// taken first is always covered by the count read that follows. Taken the
	// other way round — or with `scanned` read where it is USED, with the whole
	// merge body in between — a merge sees a count from before a block and a
	// scanned from after it: a short prefix the jump below then treats as
	// complete up to the caret, so it picks the match above instead of the one
	// below. Measured, not theorized: reading them at the point of use put
	// findtest's auto-select section red in 3 runs out of 10.
	scanned := intrinsics.atomic_load(&s.scanned)
	done := intrinsics.atomic_load(&s.done)
	n := intrinsics.atomic_load(&s.count)
	f.truncated = intrinsics.atomic_load(&s.truncated)
	// Nothing new AND nothing owed. The auto-select below can be waiting on the
	// SCAN rather than on a result (see there), and the merge that finally makes
	// it eligible may carry no new matches at all — a single match above the
	// caret is published once and never again — so "no progress" is not on its
	// own a reason to return while the jump is still pending.
	if n == f.merged && f.jumped && f.reselect == 0 && f.hop == 0 {return}

	if n != f.merged {
		f.matches = s.matches[:n]
		f.match_len = s.match_len[:n]

		// Filter view: one entry per matching line. Built from line starts the
		// worker computed during its linear pass — deriving them here would mean
		// pt_line_start per match, an uncapped backward scan on the main thread.
		// Matches are sorted, so same-line matches are adjacent and dedupe is a
		// comparison against the last line appended.
		for i in f.merged ..< n {filter_lines_push(doc, s.line_start[i], s.line_no[i])} // line_no: for the filter gutter
		f.merged = n
	}

	// Select the caret-nearest match exactly once per query. Re-running this on
	// every merge would yank the viewport around as later results arrive while
	// the user is still typing.
	// Never in filter view. The jump exists to bring the caret-nearest match on
	// screen while stepping through matches; in a filtered list the point is to
	// see all of them, so it must start and stay at the top. Setting `jumped` at
	// open was not enough — every keystroke restarts the search, and the restart
	// clears it.
	//
	// Reference the START of any selection, not the caret. Selecting a match
	// leaves the caret at its end, so re-running this after a toggle (Alt+R,
	// Ctrl+L) would pick the *next* match every time — the selection walked
	// forward one match per keypress.
	//
	// And not until the scan has actually reached the caret. Matches publish in
	// order, so a prefix that stops short of the caret CANNOT contain the match
	// below it: firing there picks the last match above the caret and locks it
	// in, which on screen is the viewport yanked to the top of a file the user
	// had scrolled into. That used to be masked rather than handled — the first
	// non-empty publication came from the worker's first 256 KB block — and the
	// bounded first-paint pass (SEARCH_FIRST_PAINT) exposed it by publishing a
	// 64 KB prefix first. So the wait is now explicit.
	//
	// Capped at SEARCH_BLOCK: a caret 200 MB down would otherwise hold the jump
	// until the whole file had been scanned, and a jump that lands seconds after
	// the keystroke is the very thing "once per query" exists to prevent. `done`
	// is the other way out, for a scan that ended early (a fault): pick from
	// whatever it managed to publish rather than never pick at all.
	// A step from another tab landed here (Find in All Tabs): its first match as
	// soon as one is published (matches publish in order), its last once the scan
	// is done. Instead of the caret-nearest jump, which find_all_adopt spent.
	// fsel.reveal: the main loop's ensure-visible otherwise skips the frame a tab
	// switch happened in, and a small tab resolves the hop inside that frame.
	if f.hop > 0 && n > 0 {
		f.hop = 0
		f.current = 0
		find_select_current(doc)
		doc.fsel.reveal = true
	} else if f.hop < 0 && done {
		f.hop = 0
		if n > 0 {
			f.current = n - 1
			find_select_current(doc)
			doc.fsel.reveal = true
		}
	} else if f.hop > 0 && done {
		f.hop = 0 // the scan ended with nothing (its count was stale)
	}
	from := min(doc.cursor, doc.anchor)
	reached := scanned >= min(from, SEARCH_BLOCK) || done
	if !f.jumped && n > 0 && !doc.filter && reached {
		f.jumped = true
		f.current = 0
		for m, i in f.matches {
			if m >= from {
				f.current = i
				break
			}
		}
		find_select_current(doc)
	}

	// Sticky copy for the status text. Guarded on n > 0, so a cleared array
	// during a restart cannot overwrite these with zero — the guard, not the
	// early return above, is what carries that: this is now also reached on a
	// merge with no new results while the jump is still pending.
	//
	// After the jump block, not before it: search_reset clears f.current to -1
	// and f.jumped to false on every restart, so at the slice assignments above
	// f.current is still -1. When the whole result set publishes in one merge —
	// always true on the synchronous path — copying there froze last_current at
	// -1 and the bar read "(0/N)" for the rest of the busy window.
	// A reload asked for its current match back (find_rerun_after_reload).
	// Matches are sorted, so once one at or past the offset is merged the answer
	// is settled either way; a scan that ends without reaching it gives up.
	if f.reselect > 0 && f.current < 0 {
		want := f.reselect - 1
		for m, i in f.matches {
			if m < want {continue}
			if m == want {f.current = i}
			f.reselect = 0
			break
		}
		if done && f.merged == n {f.reselect = 0}
	}

	if n > 0 {
		f.last_total = n
		f.last_current = f.current
	}
}

// Block until the running search finishes, merging as it goes. Headless-test
// support only — the app never waits, it merges once per frame.
find_wait :: proc(doc: ^Document) {
	for !intrinsics.atomic_load(&doc.search.done) || doc.find.dirty {
		find_merge(doc)
	}
	find_merge(doc)
}

// Bytes scanned so far, for progress reporting.
find_scanned :: proc(doc: ^Document) -> int {
	return intrinsics.atomic_load(&doc.search.scanned)
}

// Bytes the two passes actually swept, which equals the buffer length exactly
// when the handoff worked. Test instrument; see Search.swept.
find_swept :: proc(doc: ^Document) -> int {
	return intrinsics.atomic_load(&doc.search.swept)
}

search_faulted :: proc(doc: ^Document) -> bool {
	return intrinsics.atomic_load(&doc.search.fault)
}

// The regex would not compile. Only meaningful in regex mode, and only once
// something has been typed -- a half-finished pattern is invalid on the way to
// being valid, and calling that an error while the user is still typing would
// paint the field red on almost every keystroke.
search_bad_pattern :: proc(doc: ^Document) -> bool {
	return doc.find.regex && len(doc.find.query) > 0 && intrinsics.atomic_load(&doc.search.bad_pattern)
}

// A background search worker is alive (or a restart is pending), so the main loop
// should keep polling for results rather than sleeping.
search_running :: proc(doc: ^Document) -> bool {
	return doc.search.th != nil || doc.find.dirty || doc.find.tail_owed
}

// Every result the search will produce has been merged. Not !search_running:
// a finished worker's thread is only joined at the next restart, so `th` stays
// set long after the last result is published.
find_settled :: proc(doc: ^Document) -> bool {
	f, s := &doc.find, &doc.search
	return !f.active || (intrinsics.atomic_load(&s.done) && !f.dirty && !f.tail_owed && !f.hold.on && f.merged == intrinsics.atomic_load(&s.count))
}

// --- the scan itself (shared by the inline and worker paths) ---

// Scan `pt` for s.query from s.at, publishing after each block, and stop once
// `upto` bytes of the buffer have been covered — `max(int)` for "all of it".
// Tracks the most recent newline as it goes so every match carries its line
// start; that costs nothing here (the bytes are already in hand) and saves the
// main thread an unbounded backward scan per match at merge time.
//
// `done` is set only when the buffer really ran out, never when the budget did:
// find_recompute reads it to decide whether a worker is still needed, and
// find_wait spins on it.
@(optimization_mode = "favor_size")
@(private = "file")
scan_all :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int) {
	if pt.length == 0 || len(s.query) == 0 {
		intrinsics.atomic_store(&s.done, true)
		return
	}
	if s.regex {
		scan_regex(s, pt, upto)
	} else {
		scan_literal(s, pt, upto)
	}
}

// Record a match; returns false when the result arrays are full.
@(private = "file")
emit :: proc(s: ^Search, n: ^int, at, length, line_start, line_no: int) -> bool {
	// A COUNT-ONLY search (Find_Count, the other tabs of Find in All Tabs) has no
	// result arrays: it publishes `count` and nothing else, at the same cap.
	if s.matches != nil {
		s.matches[n^] = at
		s.match_len[n^] = length
		s.line_start[n^] = line_start
		s.line_no[n^] = line_no
	}
	n^ += 1
	if n^ >= MAX_MATCHES {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.count, n^)
		intrinsics.atomic_store(&s.done, true)
		return false
	}
	return true
}

@(private = "file")
scan_literal :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int) {
	q := s.query
	L := pt.length
	// Folded copy, or the query as typed when the search is case-sensitive.
	ql := make([]u8, len(q))
	defer delete(ql)
	for i in 0 ..< len(q) {ql[i] = q[i] if s.case_sens else lower(q[i])}

	// Overlap by len(q) so a match spanning a block boundary is still found AND
	// whole-word can still judge it. len(q)-1 is enough to FIND the last candidate
	// in a block (it ends on the block's final overlapped byte) but leaves the byte
	// AFTER it unread, and `after` defaulting to 0 reads as a word boundary -- so
	// `cat` inside `cats` was accepted as a whole word at every block edge.
	buf := make([]u8, SEARCH_BLOCK + len(q))
	defer delete(buf)

	// Resume where the last pass stopped. nlines counts newlines passed, so the
	// 1-based line number of a match is nlines+1. Counted here because the scan
	// is already walking every byte — deriving it later would mean re-scanning
	// the file per match.
	n, last_nl, nlines := s.at.n, s.at.last_nl, s.at.nlines
	prev := s.at.prev
	pos := s.at.pos
	halted := false // cancel / fault / MAX_MATCHES: nothing more to publish here
	ended := false // a read returned nothing: treat the buffer as exhausted
	scan: for pos < L && pos < upto {
		if intrinsics.atomic_load(&s.cancel) {
			halted = true
			break scan
		}
		// This pass's block, shortened when the budget ends inside one — so a
		// budget that isn't a multiple of SEARCH_BLOCK is the budget and not the
		// next multiple up.
		bs := min(SEARCH_BLOCK, upto - pos)
		got := base.pt_read(pt, pos, buf[:min(bs + len(q), L - pos)])
		if got == 0 {
			ended = true
			break scan
		}
		if pt.fault {
			pt.fault = false
			intrinsics.atomic_store(&s.fault, true)
			halted = true
			break scan
		}
		last := pos + bs >= L
		limit := got - len(q) + 1
		if !last {limit = min(bs, limit)}
		for k := 0; k < limit; k += 1 {
			hit := true
			for j in 0 ..< len(q) {
				c := buf[k + j] if s.case_sens else lower(buf[k + j])
				if c != ql[j] {
					hit = false
					break
				}
			}
			// Whole word: neither side may be a word character. The byte BEFORE
			// the match is buf[k-1] within this block, or the carried `prev` at
			// the block's first byte. The byte after is inside the forward
			// overlap; past what was read counts as a boundary, which is right
			// at end-of-file.
			if hit && s.whole_word {
				before := prev if k == 0 else buf[k - 1]
				after: u8 = 0
				if k + len(q) < got {after = buf[k + len(q)]}
				if is_word_byte(before) || is_word_byte(after) {hit = false}
			}
			// Check before updating last_nl: a match starting on a '\n' belongs
			// to the line that newline terminates, not the one it begins.
			if hit && !emit(s, &n, pos + k, len(q), last_nl + 1, nlines + 1) {
				halted = true // emit published count/done/truncated itself
				break scan
			}
			if buf[k] == '\n' {
				last_nl = pos + k
				nlines += 1
			}
		}
		// Carry the last byte this block covered, for the next block's k == 0.
		if bs > 0 && bs - 1 < got {prev = buf[bs - 1]}
		was := pos
		pos += bs
		intrinsics.atomic_add(&s.swept, min(pos, L) - was) // see Search.swept
		intrinsics.atomic_store(&s.count, n)
		intrinsics.atomic_store(&s.scanned, min(pos, L))
	}
	s.at = {pos = pos, n = n, last_nl = last_nl, nlines = nlines, prev = prev}
	if halted {return}
	intrinsics.atomic_store(&s.count, n)
	if ended || pos >= L {
		intrinsics.atomic_store(&s.scanned, L)
		intrinsics.atomic_store(&s.done, true)
	} else {
		intrinsics.atomic_store(&s.scanned, pos) // budget spent; a worker resumes
	}
}

@(private = "file")
scan_regex :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int) {
	L := pt.length
	heap := context.allocator
	// One reusable block buffer: captures are slices into it, but the offsets are
	// copied out before the next block overwrites it. Deliberately NOT from the
	// arena below — it has to survive that arena's per-block reset.
	buf := make([]u8, SEARCH_BLOCK + REGEX_LINE_SLACK + 1, heap)
	defer delete(buf, heap)

	// core:text/regex allocates its per-match `saved` arrays from the ambient
	// context.allocator and never frees them. Give the scan a private arena and
	// reset it per block, so that churn neither leaks nor hammers the process
	// heap lock while the UI thread is trying to allocate. A private arena
	// rather than context.temp_allocator because the inline path runs on the
	// main thread, where temp holds other live allocations for the frame.
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	ctx := context
	ctx.allocator = mem.dynamic_arena_allocator(&arena)
	ctx.temp_allocator = ctx.allocator
	context = ctx

	// Resume where the last pass stopped; see scan_literal for the same fields.
	n, last_nl, nlines := s.at.n, s.at.last_nl, s.at.nlines
	pos := s.at.pos
	halted := false // cancel / fault / MAX_MATCHES: nothing more to publish here
	ended := false // no bytes read, or an unusable pattern: the scan is over

	// A block runs on past its end to the next newline so that a line is never
	// split -- and THOSE BYTES ARE SCANNED TOO. On a bounded pass they therefore
	// have to come OUT of the budget rather than sit on top of it: pt_line_end_cap
	// returns pos+cap when it finds no '\n', so a file with no newline in its
	// first 128 KB (minified JSON, a single-line log dump) made a 65536-byte
	// budget read 131073 bytes -- twice the work the number was chosen against,
	// and on a backtracking pattern twice a frame. The reservation is taken once,
	// up front, so the loop keeps its whole-block shape instead of growing a tail
	// of ever-smaller blocks at the budget's edge.
	//
	// A quarter of the budget, capped at REGEX_LINE_SLACK: enough for any line a
	// log or a CSV has, and it scales if the budget is ever changed. The unbounded
	// worker pass is untouched -- it has no budget to overrun, and leaving its
	// block boundaries exactly where they were keeps every existing test's premise
	// about them true.
	slack := REGEX_LINE_SLACK
	target := upto // where blocks stop being issued
	if upto < L {
		slack = min(REGEX_LINE_SLACK, (upto - pos) / 4)
		target = upto - slack
	}
	scan: for pos < L && pos < target {
		if intrinsics.atomic_load(&s.cancel) {
			halted = true
			break scan
		}
		// Shortened when the budget ends inside a block (scan_literal has the
		// same line and the same reason). min(target, L) so max(int) can't
		// overflow the addition below.
		end := pos + min(SEARCH_BLOCK, min(target, L) - pos)
		if end < L {
			// Never split a line: run on to the next newline (bounded by the
			// slack reserved above), and keep that newline with its line so
			// end-of-line patterns still match. A partial line would give this
			// block's pattern a different answer than the resumed one.
			//
			// The clamp to `upto` is what makes the budget exact, and it bites
			// only on the no-newline shape -- where the block was ending mid-line
			// whatever we did, because there is no line end to find.
			end = min(base.pt_line_end_cap(pt, end, slack) + 1, L, upto)
		}
		got := base.pt_read(pt, pos, buf[:end - pos])
		if got == 0 {
			ended = true
			break scan
		}
		if pt.fault {
			pt.fault = false
			intrinsics.atomic_store(&s.fault, true)
			halted = true
			break scan
		}

		// Recompiled per block: compilation scales with the pattern, not the
		// file, so it stays negligible next to the scan itself.
		// Case-insensitivity used to be hardcoded here, so the Aa toggle did
		// nothing in regex mode -- a toggle that is drawn, labeled and inert.
		flags: regex.Flags
		if !s.case_sens {flags += {.Case_Insensitive}}
		// The pattern runs PER LINE, never over the block (09-01). Odin's `.`
		// matches '\n', and without .Multiline `^`/`$` are start/end of the
		// string the VM is given -- so over a whole block `^ERROR` found only the
		// block's first line, `ERROR$` only its last, and `ERROR.*` was one match
		// to the end of the block (which Replace All then rewrote wholesale).
		// .Multiline is NOT the fix: its `$` consumes the newline, so a match
		// would include the line break and Replace would delete it. Instead the
		// VM's memory is each line's text WITHOUT its '\n' (and without a '\r'
		// before it, so `$` holds before a CRLF too and `.*` never eats the '\r'),
		// compiled once per block and reset per line. find_subst_one builds the
		// same line-local window, so find, filter and replace see one answer.
		it, err := regex.create_iterator(string(buf[:0]), string(s.query), flags, context.temp_allocator, context.temp_allocator)
		if err != nil {
			// Say so, rather than reporting "no matches" for a pattern that never
			// compiled. Those two look identical from the find bar and mean
			// completely different things: one is "your search found nothing",
			// the other is "your search is not a search yet".
			intrinsics.atomic_store(&s.bad_pattern, true)
			ended = true // invalid pattern -> no matches, and none are coming
			break scan
		}
		ls := 0 // start of the current line within buf
		for {
			if intrinsics.atomic_load(&s.cancel) {
				halted = true
				break scan
			}
			le := ls // the line's '\n', or got when the block ends mid-line
			for le < got && buf[le] != '\n' {le += 1}
			if ls == got && got > 0 && buf[got - 1] == '\n' && pos + got < L {
				break // nothing after the block's last newline: the next block owns it
			}
			te := le // end of the line's TEXT: a '\r' before the '\n' is not text
			if te > ls && te < got && buf[te - 1] == '\r' {te -= 1}
			regex.reset(&it)
			it.vm.memory = string(buf[ls:te])
			// reset() leaves next_rune alone, and run() refreshes it only for a
			// non-empty string, so an empty line would otherwise start with the
			// previous line's first byte as its "next" rune.
			it.vm.next_rune, it.vm.next_rune_size = 0, 0
			for {
				if intrinsics.atomic_load(&s.cancel) {
					halted = true
					break scan
				}
				cap, _, ok := regex.match_iterator(&it)
				if !ok || len(cap.pos) == 0 {
					break
				}
				ms, me := ls + cap.pos[0][0], ls + cap.pos[0][1]
				// Whole word, applied to the regex path as a post-filter rather than
				// by wrapping the pattern in : the user's pattern is their own, and
				// splicing anchors into it changes what alternation and anchoring mean
				// ("a|b" becomes "a|b", which is not what anyone typed). Filtering
				// the RESULT asks the same question the literal path asks, with the
				// same is_word_byte, so both modes agree by construction.
				if s.whole_word {
					before: u8 = 0
					if ms > 0 {before = buf[ms - 1]} else if pos > 0 {before = s.at.prev}
					after: u8 = 0
					if me < got {after = buf[me]}
					if is_word_byte(before) || is_word_byte(after) {continue}
				}
				if !emit(s, &n, pos + ms, me - ms, last_nl + 1, nlines + 1) {
					halted = true // emit published count/done/truncated itself
					break scan
				}
			}
			if le >= got {break}
			last_nl = pos + le
			nlines += 1
			ls = le + 1
		}
		if got > 0 {s.at.prev = buf[got - 1]} // carried for whole-word at a block's first byte
		was := pos
		pos += got
		intrinsics.atomic_add(&s.swept, min(pos, L) - was) // see Search.swept
		intrinsics.atomic_store(&s.count, n)
		intrinsics.atomic_store(&s.scanned, min(pos, L))
		mem.dynamic_arena_free_all(&arena)
	}
	s.at = {pos = pos, n = n, last_nl = last_nl, nlines = nlines, prev = s.at.prev}
	if halted {return}
	intrinsics.atomic_store(&s.count, n)
	if ended || pos >= L {
		intrinsics.atomic_store(&s.scanned, L)
		intrinsics.atomic_store(&s.done, true)
	} else {
		intrinsics.atomic_store(&s.scanned, pos) // budget spent; a worker resumes
	}
}

// --- capture-group substitution in the replacement ---
//
// THE STANDARD IS .NET / JAVASCRIPT `String.replace`, which is what VS Code's
// find widget implements — the same reference the find bar's chips and its
// all-Alt toggles were built against, so a user who knows one knows the other.
// PCRE's `\1` was the other candidate and is rejected: backslash already means
// escape inside the PATTERN, and giving it a second meaning in the REPLACEMENT
// invites exactly the confusion this feature exists to remove.
//
//	$1 … $9   capture group n
//	$12       group 12 where the pattern has one, else group 1 then a literal 2
//	${12}     group 12, unambiguously — the escape hatch for the line above
//	$0, $&    the whole match
//	$$        a literal $
//	$x        literal, emitted as typed (and so is a trailing $)
//
// AN OUT-OF-RANGE OR UNSET GROUP SUBSTITUTES EMPTY, not an error. A pattern
// with an optional group legitimately produces an unset capture, and refusing
// the whole replace over one would be worse than the alternative — the same
// call .NET makes.
//
// How the captures are recovered, and why not by storing them: `Search` keeps
// matches as parallel arrays with no capture data, and adding some would cost
// MAX_MATCHES x groups x 2 ints on EVERY search whether or not a replacement
// ever reads one. Instead the pattern is re-matched at replace time, and only
// when the replacement actually references a group — find_subst_wanted decides
// that once, before the loop, so a plain replacement takes the byte-for-byte
// path it took before any of this existed.

// How far past a match the re-match window may reach. Bounds the per-match cost
// on a pathologically long line (a multi-GB single-line JSON dump); ordinary
// text stops at the line end long before this.
//
// 64, NOT 4096, AND THE DIFFERENCE IS A SECOND AND A HALF OF FROZEN UI. This is
// a per-match ceiling on a main-thread loop, and rx_vm.run walks the WHOLE window
// for every match, not just up to the match end: the injected opening (a `.*?`
// or a self-requeueing `Wait_For_*`) keeps a thread alive to the last byte, and
// `case .Match` breaks the thread loop rather than returning. So the cost of one
// substitution is O(window), and on a single-line file the window is always the
// full cap. Measured on the debug build, 100k matches on one 480 KB line
// (findtest's own fixture): 1423 ms at 4096, 362 ms at 64. The cap is the only
// term that moves, because everything else is per-match.
//
// Nothing reads past the match end except `$` and the trailing `\b`/`\B`, and
// both need exactly one byte — the newline the window now includes (see
// find_subst_one (3)). 64 leaves that an order of magnitude of slack for a line
// end that lands just past the match, at 1/64th of the ceiling.
REGEX_SUBST_TAIL :: 64

// Does this replacement reference a capture group at all?
//
// Deliberately over-inclusive rather than exact: every token starts with `$`
// followed by one of these four, so a false positive costs one regex run on a
// path the user explicitly invoked, while a false negative would silently write
// `$1` into the file. `$$` is in the set because it too expands (to one `$`).
find_subst_wanted :: proc(repl: []u8) -> bool {
	for i := 0; i + 1 < len(repl); i += 1 {
		if repl[i] != '$' {continue}
		c := repl[i + 1]
		if c == '$' || c == '&' || c == '{' || (c >= '0' && c <= '9') {return true}
	}
	return false
}

// Write `repl` into `out` with its `$` tokens expanded.
//
// `pos[g]` is group g's {start, end} within `src`, or a negative start when the
// group exists and did not capture. LEN(POS) IS LOAD-BEARING: it is the number of
// groups the pattern declares, plus one for the whole match, and it is the whole
// of how a group that did not capture is told apart from a group that does not
// exist. The two are NOT the same thing and the standards are explicit about it:
//
//   - .NET: "If number doesn't specify a valid capturing group in the pattern
//     ... $number is interpreted as a literal character sequence."
//   - ECMA-262 GetSubstitution: for `$n` with n greater than the group count, no
//     replacement is performed and the token stays literal; for a declared group
//     that is `undefined`, the empty String is used.
//
// So: INSIDE the range and unset -> empty; OUTSIDE it -> the characters as typed.
// The design doc originally specified empty for both, which was simply wrong
// about both standards it named, and meant `$5` against a two-group pattern
// deleted two bytes the user had typed instead of writing them.
//
// Pure: no document, no regex, no allocation beyond `out` — which is what lets
// findtest drive it directly with hand-written capture positions and check the
// token grammar on its own, separately from the re-match that produces those
// positions. Hand-written positions are also the only way to express an UNSET
// MIDDLE group: the engine's own `regex.Capture` compacts the -1 entries out and
// silently renumbers everything after them, which is why find_subst_one drives
// the VM directly rather than calling regex.match.
//
// A group's own text is copied out verbatim and never re-scanned, so a capture
// containing a `$` cannot introduce a second round of substitution.
find_subst_expand :: proc(repl: []u8, src: []u8, pos: [][2]int, out: ^[dynamic]u8) {
	// The pattern HAS this group (whether or not it captured). This, not `set`,
	// is what decides literal-versus-substitution.
	exists :: proc(pos: [][2]int, g: int) -> bool {
		return g >= 0 && g < len(pos)
	}
	set :: proc(pos: [][2]int, g: int) -> bool {
		return exists(pos, g) && pos[g][0] >= 0 && pos[g][1] >= pos[g][0]
	}
	emit :: proc(src: []u8, pos: [][2]int, g: int, out: ^[dynamic]u8) {
		if !set(pos, g) || pos[g][1] > len(src) {return} // declared but unset -> empty
		append(out, ..src[pos[g][0]:pos[g][1]])
	}
	i := 0
	for i < len(repl) {
		if repl[i] != '$' || i + 1 >= len(repl) {
			append(out, repl[i])
			i += 1
			continue
		}
		n := repl[i + 1]
		switch {
		case n == '$':
			append(out, '$')
			i += 2
		case n == '&':
			emit(src, pos, 0, out)
			i += 2
		case n == '{':
			// ${digits}. Anything else — no digits, a non-digit inside, no
			// closing brace, or digits naming a group the pattern does not have
			// — is not a group reference and is emitted as typed.
			j, v := i + 2, 0
			for j < len(repl) && repl[j] >= '0' && repl[j] <= '9' && j - i <= 8 {
				v = v * 10 + int(repl[j] - '0')
				j += 1
			}
			if j > i + 2 && j < len(repl) && repl[j] == '}' && exists(pos, v) {
				emit(src, pos, v, out)
				i = j + 1
			} else {
				append(out, '$')
				i += 1
			}
		case n >= '0' && n <= '9':
			// The longest run of digits that names a group THE PATTERN HAS,
			// falling back to fewer digits — .NET's and JavaScript's rule, and
			// the whole reason `${n}` exists. "$12" is group 12 in a pattern that
			// has one and group 1 followed by a literal 2 in a pattern that does
			// not. Existence, not capturedness: an optional group that did not
			// participate still consumes its digits and expands to nothing, or
			// `x(y)?z` with "[$1]" would emit "[$1]" on the lines where the
			// group is absent and "[y]" on the ones where it is not.
			j, v, best, best_end := i + 1, 0, -1, i + 2
			for j < len(repl) && repl[j] >= '0' && repl[j] <= '9' && j - i <= 8 {
				v = v * 10 + int(repl[j] - '0')
				j += 1
				if exists(pos, v) {best, best_end = v, j}
			}
			if best >= 0 {
				emit(src, pos, best, out)
				i = best_end
			} else {
				// No prefix names a group the pattern has. The whole token is
				// literal (.NET/ECMA-262 both), and emitting just the '$' gets
				// there: the digits fall through as ordinary bytes next pass.
				append(out, '$')
				i += 1
			}
		case:
			append(out, '$') // "$x" is literal
			i += 1
		}
	}
}

// A compiled pattern plus the memory the re-matches run in, held across one
// replace operation.
//
// TWO arenas, and the split is the point. core:text/regex allocates its
// per-match `saved` arrays from the ambient allocator and NEVER frees them
// (scan_regex carries the same note and the same fix), so every re-match must
// be able to drop its garbage — but the compiled program has to outlive all of
// them, or the pattern would be recompiled once per match. `pat` owns the
// program for the whole operation; `run` is reset before each match.
//
// Private arenas rather than context.temp_allocator because this runs on the
// main thread, where temp holds other live allocations for the frame — and in
// find_replace_all the expansions themselves live in temp across the whole loop.
Subst :: struct {
	live:    bool, // arenas initialized (find_subst_end is safe on a zero value)
	pat:     mem.Dynamic_Arena, // owns `re` for the whole operation
	run:     mem.Dynamic_Arena, // reset per match
	re:      regex.Regular_Expression,
	ok:      bool, // the pattern compiled; false means fall back to a literal splice
	ngroups: int, // capture groups the pattern declares, NOT counting the whole match
}

// How many capture groups the compiled pattern declares.
//
// This is the number find_subst_expand needs to tell `$2` against a two-group
// pattern (a group that exists and happens not to have captured -> empty) from
// `$5` against the same pattern (no such group -> the characters `$5`, literally,
// which is what .NET and ECMA-262 both specify). Collapsing the two was a real
// defect: a user typing `$5` had those two bytes silently deleted where VS Code,
// .NET and JavaScript would all have written them.
//
// Read off the PROGRAM rather than counted from the query text, and the
// difference matters: `\(` is not a group, `(?:` is not a group, and a query
// scanner would have to reimplement the tokenizer to agree with the thing that
// actually compiled. `compile` emits `Save 2*id` / `Save 2*id+1` per capturing
// group (compiler.odin), wrapping the whole match as group 0, so the highest Save
// operand halved IS the group count. `iterate_opcodes` is the engine's own walker
// and knows every operand width, so an operand byte can never be mistaken for an
// opcode.
find_subst_groups :: proc(program: []rx_vm.Opcode) -> int {
	hi := 0
	iter := rx_vm.Opcode_Iterator{program, 0}
	for op, pc in rx_vm.iterate_opcodes(&iter) {
		if op != .Save || pc + 1 >= len(program) {continue}
		if g := int(program[pc + 1]) / 2; g > hi {hi = g}
	}
	return min(hi, rx_common.MAX_CAPTURE_GROUPS - 1)
}

// `query` must be search.query — the pattern the published matches were found
// with, not whatever is in the find bar now.
find_subst_begin :: proc(sub: ^Subst, query: []u8, case_sens: bool) {
	mem.dynamic_arena_init(&sub.pat)
	mem.dynamic_arena_init(&sub.run)
	sub.live = true
	flags: regex.Flags
	if !case_sens {flags += {.Case_Insensitive}} // exactly scan_regex's flags
	a := mem.dynamic_arena_allocator(&sub.pat)
	re, err := regex.create(string(query), flags, a, a)
	if err != nil {return} // cannot happen with matches published; falls back to literal
	sub.re = re
	sub.ngroups = find_subst_groups(re.program)
	sub.ok = true
}

find_subst_end :: proc(sub: ^Subst) {
	if !sub.live {return}
	mem.dynamic_arena_destroy(&sub.run)
	mem.dynamic_arena_destroy(&sub.pat)
	sub^ = {}
}

// Expand `repl` for the match at [m, m+mlen) of `pt`, appending to `out`.
//
// THE ANCHOR TRAP, AND WHAT IS ACTUALLY DONE ABOUT IT. Re-matching a freshly
// copied slice of the matched bytes changes what `^`, `$` and `\b` can see, so
// a pattern like `\Bcat` would behave differently at replace time than it did
// at search time and the user would get a replacement for a match that was
// never really there. core:text/regex has no way to say "match starting exactly
// at this offset": every compiled program is a forward SCAN from wherever the VM
// is started, and the VM's `Assert_Start` is literally `sp == 0` of
// `Machine.memory` — there is no notion of text before the string. (The scan is
// spelled two ways, and it is worth being exact because the earlier version of
// this comment was not: `compile` first tries `optimize_opening`, and a pattern
// beginning with a literal byte/rune/class gets a `Wait_For_*` opcode instead —
// which re-queues itself on a mismatch and so scans forward too. Only when the
// opening is unpredictable, e.g. an alternation, is an unconditional `.*?`
// injected; a pattern opening with `^` gets neither.)
// So four things are done here instead, in descending order of how much they
// matter:
//
//  1. The window is read FROM THE PIECE TABLE and runs on to the end of the
//     match's line, so everything to the right of the match — which is what
//     greedy quantifiers, `$` and the trailing `\b` read — is the real document,
//     not a truncation at the match's last byte.
//  2. The window STARTS ONE BYTE BEFORE the match (whenever there is one) and
//     the VM is started at offset 1 inside it, with `current_rune` seeded to
//     that byte and `current_rune_size` left at 0 — exactly the state add_thread
//     reads when it seeds the first thread. That is what makes the LEADING `\b`
//     / `\B` see the real preceding byte. Seeding `current_rune` alone is NOT
//     enough and the test for it caught that: the VM's boundary check is
//     `sp > 0 && is_word_class(current_rune)`, so at offset 0 it decides there
//     is no left context whatever `current_rune` says. The byte has to actually
//     be in the string. (The scan runs the VM in byte mode — no .Unicode flag —
//     so the previous byte is the previous rune by construction.)
//  3. The window RUNS ONE BYTE PAST the line's last text byte whenever there is
//     one, i.e. it INCLUDES the '\n'. `$` compiles to `Assert_End`, which is
//     `sp == len(memory)` — a pure window-relative test — so a window ending at
//     the newline makes `$` TRUE at every ordinary line end, where the scan
//     (reading a 256 KB block that runs on past that newline) had it FALSE.
//     That is not the conservative direction and it is not rare: it fires on
//     every line. See the residual note below for what this does and does not
//     buy.
//  4. The result is VERIFIED: the captures are used only if the re-match lands
//     on exactly [at, at+mlen) of the window, i.e. reproduces the span the scan
//     published. If it does not, every group substitutes empty and `$0`/`$&`
//     still give the real matched bytes, which are known without matching
//     anything. Nothing is ever spliced from a match that was not reproduced.
//
// WHAT REMAINS, stated rather than glossed — and stated carefully, because the
// version of this comment that shipped claimed a safety property the code did
// not have. (4) alone is NOT enough: a span check accepts any route to the same
// span, so an alternation whose branches cover the same bytes — `(a)$|(a)` —
// can be resolved differently by the scan and by the re-match and hand back a
// DIFFERENT GROUP for a span that verified. (3) is what closes that for `$`;
// nothing closes it for `^`.
//
//   - `^` agrees with the scan since 09-01: both are start-of-LINE, because the
//     scan hands the VM one line at a time and this window starts at the match
//     when the match starts a line. (Before, the scan's `^` was start-of-BLOCK.)
//   - `$` is fixed for every line SHORT ENOUGH to reach its newline inside
//     REGEX_SUBST_TAIL. On a longer line the window still ends at a synthetic
//     cap break, so `$` is true there and the scan had it false. That cannot
//     write a wrong group — reaching the false end costs REGEX_SUBST_TAIL more
//     bytes than the published span, so (4) rejects it — but it does cost the
//     groups (they all come out empty while `$0`/`$&` stay right). Ordinary
//     text, source and config never see it; a minified single-line JSON with a
//     `$` in the pattern can.
//   - The engine has no lookaround at all, so that side of the trap does not
//     arise.
find_subst_one :: proc(sub: ^Subst, pt: ^base.Piece_Table, m, mlen: int, repl: []u8, out: ^[dynamic]u8) {
	ctx := context
	ctx.allocator = mem.dynamic_arena_allocator(&sub.run)
	ctx.temp_allocator = ctx.allocator
	context = ctx
	defer mem.dynamic_arena_free_all(&sub.run)

	// [w0, w1): one byte of left context (see (2)) and everything up to and
	// INCLUDING the newline that ends the match's line (see (3)), bounded by
	// REGEX_SUBST_TAIL so a multi-GB single-line file cannot turn one replacement
	// into a whole-file scan.
	//
	// 09-01: the scan now matches each LINE's text (no '\n', no CR before it),
	// so this window is that line's text too. At a line start the window starts
	// AT the match and `^` is true, exactly as in the scan; anywhere else it keeps
	// its one byte of left context and `^` is false, as in the scan.
	at := 0
	if m > 0 {
		prev: [1]u8
		if base.pt_read(pt, m - 1, prev[:]) == 1 && prev[0] != '\n' {at = 1}
	}
	w0 := m - at
	e := base.pt_line_end_cap(pt, m + mlen, REGEX_SUBST_TAIL)
	w1 := max(e, m + mlen)
	nlb: [1]u8
	real_end := e >= pt.length || (base.pt_read(pt, e, nlb[:]) == 1 && nlb[0] == '\n')
	if real_end {
		// The window ends where the line's TEXT ends, so `$` is true there and
		// nowhere else, as in the scan. A CR before the '\n' is not text.
		cr: [1]u8
		if e > m + mlen && e < pt.length && base.pt_read(pt, e - 1, cr[:]) == 1 && cr[0] == '\r' {w1 = e - 1}
	} else if w1 < pt.length {
		// A synthetic cap break: the line goes on, so `$` must be FALSE at the
		// window's end. One byte past it does that (see (3)).
		w1 += 1
	}
	win := make([]u8, max(w1 - w0, 0))
	win = win[:base.pt_read(pt, w0, win)]

	// `pos` is sized to the groups the pattern ACTUALLY DECLARES, not to the
	// engine's ceiling, because its length is what tells find_subst_expand a group
	// apart from a typo: an index inside it that never captured expands empty, one
	// past the end is not a group reference at all and stays literal. See
	// find_subst_groups.
	//
	// Group 0 is seeded from the offsets the scan published, so `$&` and `$0`
	// are right whatever the re-match does. Everything else starts unset.
	pos := make([][2]int, sub.ngroups + 1)
	for i in 0 ..< len(pos) {pos[i] = {-1, -1}}
	pos[0] = {at, min(at + mlen, len(win))}

	// `at < len(win)` is not belt and braces: rx_vm.run reads memory[sp] with
	// bounds checking off, so starting it at the very end of the window would
	// read past it. Only reachable from a zero-length match at end of buffer.
	if sub.ok && at < len(win) && len(win) >= at + mlen {
		vm := rx_vm.create(sub.re.program, string(win))
		vm.class_data = sub.re.class_data
		vm.string_pointer = at
		if at > 0 {
			vm.current_rune = rune(win[at - 1]) // see (2)
			// The SECOND thing add_thread's seed carries, and free to get right
			// while we are here. `Assert_Start_Multiline` is `sp == 0 ||
			// last_rune == '\n' || last_rune == '\r'`, so leaving last_rune at
			// zero would make `^` silently stop matching in the re-match the day
			// anyone adds .Multiline to scan_regex's flags. It never fires today
			// (the flag is never set, so the compiler emits Assert_Start), which
			// is exactly why it is worth one line now rather than a bug later.
			vm.last_rune = rune(win[at - 1])
		}
		// `false`, not a flag test: scan_regex never sets .Unicode, so the scan
		// itself runs in byte mode and matching in rune mode here would be the
		// divergence this whole procedure exists to avoid. UNICODE_MODE is a
		// compile-time parameter, so this has to be a literal either way.
		saved, ok := rx_vm.run(&vm, false)
		if ok && saved != nil && saved[0] == at && saved[1] == at + mlen { // (4)
			for g in 1 ..< len(pos) {
				a, b := saved[2 * g], saved[2 * g + 1]
				if a >= 0 && b >= a && b <= len(win) {pos[g] = {a, b}}
			}
		}
	}
	find_subst_expand(repl, win, pos, out)
}

// --- navigation & replace ---

@(private = "file")
find_select_current :: proc(doc: ^Document) {
	f := &doc.find
	if f.current < 0 || f.current >= len(f.matches) {
		return
	}
	m := f.matches[f.current]
	// With the filter LIST focused (F3 from the list), the hidden document caret
	// stays where it is; the step selects in the list below. From the query
	// field it moves as it always has -- Replace Match picks up from it.
	if !(doc.fsel.focus && filter_list_owns(doc)) {
		doc.anchor = m // select the match: highlights it + scrolls it into view
		doc.cursor = m + f.match_len[f.current]
	}
	// Bypasses set_cursor -- jumping to a find match must drop a stale
	// rectangle the same way a plain caret move does.
	if block_active(doc) {block_clear(doc)}
	if doc.filter { // keep the current match's line in the filtered view
		// By binary search over the row model (audit 09-13). This used to take an
		// UNCAPPED pt_line_start of the match -- a backward scan of a whole
		// multi-GB single line on the main thread -- and then walk filter_lines
		// linearly to find it. The match's own line is listed by construction,
		// so the floor row IS its row; no line start needs computing at all.
		if ri, ok := filter_row_of(doc, m); ok {
			// Clamp so the screen stays full. Scrolling to the match's index
			// directly meant a match near the end left the view showing the
			// last two or three lines with empty rows beneath.
			doc.filter_top = clamp(ri, 0, doc_filter_max_top(doc, doc.view_rows))
			doc.filter_top_off = 0
			// Stepping matches in the filter view selects the match in the LIST
			// too (spec §8), focus unchanged, so Ctrl+C or Enter-to-jump after
			// F3/Enter acts on what is highlighted there.
			focus := doc.fsel.focus
			filter_sel_set(doc, m, false)
			filter_sel_set(doc, m + f.match_len[f.current], true)
			doc.fsel.focus = focus
		}
	}
}

find_next :: proc(doc: ^Document) {
	f := &doc.find
	if len(f.matches) == 0 {return}
	f.current = (f.current + 1) % len(f.matches)
	find_select_current(doc)
}

find_prev :: proc(doc: ^Document) {
	f := &doc.find
	if len(f.matches) == 0 {return}
	f.current = (f.current - 1 + len(f.matches)) % len(f.matches)
	find_select_current(doc)
}

// Replace the current match with the replace text, then re-find.
//
// block_clear first: this mutates the buffer at the match's own offsets, not
// at a rectangle's, so a live column selection is describing rows this edit
// is about to shift underneath it. `.Find_Confirm` (commands.odin) is NOT in
// command_mutates_doc -- the dispatcher's own stale-rectangle guard never
// runs for it -- and command_dispatch is not this proc's only caller anyway
// (test_modes.odin calls find_replace_current directly, bypassing dispatch
// entirely). The genuine choke point is here, not the dispatcher: every path
// that can reach a buffer mutation through find must go through one of these
// two procs, so clearing here is the one place that actually guarantees it.
//
// `faulted`: the `$` expansion's read was refused (a file source whose file
// changed on disk). Nothing was changed; the caller says so.
find_replace_current :: proc(doc: ^Document) -> (faulted: bool) {
	if block_active(doc) {block_clear(doc)}
	f := &doc.find
	if f.current < 0 || f.current >= len(f.matches) {
		return
	}
	m := f.matches[f.current]
	// BEFORE the edit, not inside doc_replace_sel's wake: doc_replace_sel ends in
	// find_invalidate -> search_stop, which frees search.query -- the pattern the
	// expansion has to be re-matched with.
	had := subst_fault_begin(doc)
	rep := find_replacement_for(doc, m, f.match_len[f.current])
	if subst_fault_end(doc, had) {return true}
	doc.anchor = m
	doc.cursor = m + f.match_len[f.current]
	doc_replace_sel(doc, rep) // handles an empty replacement as a delete
	find_recompute(doc)
	return false
}

// The bytes to splice in for the match at [m, m+mlen): f.replace as typed, or
// its `$` expansion when the search was a regex and the replacement references a
// group. The expansion is allocated from context.temp_allocator, so it outlives
// the Subst arenas it was copied out of and dies with the frame.
//
// The gate reads doc.search, not doc.find: the published matches were produced
// by search.query with search.case_sens, and the find bar's fields can already
// have moved on.
@(private = "file")
find_replacement_for :: proc(doc: ^Document, m, mlen: int) -> []u8 {
	f := &doc.find
	s := &doc.search
	if !s.regex || len(s.query) == 0 || !find_subst_wanted(f.replace[:]) {
		return f.replace[:] // the cheap path: byte-for-byte what it always was
	}
	sub: Subst
	find_subst_begin(&sub, s.query, s.case_sens)
	defer find_subst_end(&sub)
	if !sub.ok {return f.replace[:]}
	out := make([dynamic]u8, 0, len(f.replace) + 16, context.temp_allocator)
	find_subst_one(&sub, &doc.pt, m, mlen, f.replace[:], &out)
	return out[:]
}

// The indices of `matches` that Replace All will actually replace: the leftmost
// non-overlapping subset. `out` must be at least len(matches) long; returns how
// many entries were written.
//
// Its own procedure rather than a loop inside find_replace_all so the rule can
// be tested on inputs the scanner cannot easily be made to produce -- above all
// two ZERO-LENGTH matches at one offset, which regex mode can publish and which
// would otherwise insert the replacement there twice. The barrier advances by
// max(len, 1) for exactly that, which is the same rule a global regex replace
// uses everywhere else.
//
// `matches` is sorted ascending (both scans emit in order), which is what makes
// one forward pass with a single barrier sufficient.
find_keep_set :: proc(matches, lens: []int, out: []int) -> int {
	kept, next := 0, 0
	for m, i in matches {
		if i >= len(lens) || kept >= len(out) {break}
		if m < next {continue}
		out[kept] = i
		kept += 1
		next = m + max(lens[i], 1)
	}
	return kept
}

// Replace every match. Applied last->first so earlier offsets stay valid.
// Each edit invalidates the search, but find_invalidate only marks it dirty, so
// this costs one restart at the end rather than one per match.
//
// One undo entry for the whole operation, which is both what every other editor
// does and a correctness requirement here: per-match entries overflowed
// UNDO_MAX on any large replace and took the pre-replace state with them.
// `complete` is false when this pass could not have seen every match: the worker
// publishes incrementally and stops at MAX_MATCHES, so the list may be a prefix.
// Replacing a prefix is legitimate -- running it again continues -- but doing it
// silently was indistinguishable from replacing everything, which is how a user
// ends up believing a rename is finished when it is not.
//
// block_clear first, unconditionally, before even the n==0 check -- see
// find_replace_current's own comment for why this proc (not the dispatcher)
// is the genuine choke point. This one matters more: find_merge's own
// jump-to-match logic (find.odin, find_select_current) happens to clear a
// live block as a side effect of selecting the caret-nearest match after
// find_recompute below -- but ONLY when matches remain. Replace All is the
// one operation guaranteed to remove the very matches it just replaced, so
// the case that most needs the drop is exactly the case the incidental path
// does not cover: a Replace All that leaves zero matches never calls
// find_select_current at all, and the rectangle -- still naming rows the
// replacement has since moved -- survives to eat whatever Ctrl+X or the next
// keystroke touches next.
find_replace_all :: proc(doc: ^Document) -> (replaced: int, complete: bool) {
	replaced, complete, _ = find_replace_all_ex(doc)
	return
}

// A refused read zero-fills what it could not get and still returns the full
// count, so a `$1` expanded from a refused range would splice zeros into the
// document as a real edit. The replacements are built with any earlier fault set
// aside; if a read raised it, the replace refuses and changes nothing. The earlier
// flag is put back either way, so the frame's recovery still sees it.
@(private = "file")
subst_fault_begin :: proc(doc: ^Document) -> (had: bool) {
	had = doc.pt.fault
	doc.pt.fault = false
	return
}

// true when a read since subst_fault_begin was refused.
@(private = "file")
subst_fault_end :: proc(doc: ^Document, had: bool) -> (refused: bool) {
	refused = doc.pt.fault
	doc.pt.fault = refused || had
	return
}

// find_replace_all plus `faulted`: a `$` expansion's read was refused and nothing
// was replaced (see subst_fault_begin).
find_replace_all_ex :: proc(doc: ^Document) -> (replaced: int, complete: bool, faulted: bool) {
	if block_active(doc) {block_clear(doc)}
	f := &doc.find
	s := &doc.search
	n := len(f.matches)
	complete = intrinsics.atomic_load(&doc.search.done) && !f.truncated
	if n == 0 {return 0, complete, false}

	// OVERLAPPING MATCHES ARE DROPPED BEFORE ANYTHING IS WRITTEN.
	//
	// The literal scanner steps one byte at a time, so it publishes overlapping
	// hits: "aa" over "aaaa" is three matches (0, 1, 2) covering four bytes, and
	// three replacements cannot fit in them. Applying all three last->first
	// spliced each one into the text the previous one had just written --
	// "aaaa" with "aa" -> "b" came out "b" where it should be "bb". The count
	// this proc returned was 3 and the document was wrong, which is the worst
	// available combination: the report agreed with the user's expectation while
	// the buffer did not.
	//
	// The kept set is chosen LEFT TO RIGHT, which is the order find_next steps
	// through matches and therefore the order the user would have watched them
	// being replaced one at a time -- so Replace All and repeated Enter produce
	// the same document. (Choosing right-to-left instead would be equally
	// "non-overlapping" and would disagree with the button next to it.)
	//
	// max(len, 1) advances the barrier past a ZERO-LENGTH match, which regex
	// mode can produce ("x*", an empty alternative). Without it, two empty
	// matches at the same offset both pass `>= next` and the replacement is
	// inserted there twice. This is the same rule a global regex replace uses
	// everywhere else for the same reason.
	keep := make([]int, n, context.temp_allocator)
	kept := find_keep_set(f.matches, f.match_len, keep)
	if kept == 0 {return 0, complete, false}

	// EVERY EXPANSION IS COMPUTED BEFORE THE FIRST SPLICE, IN MATCH ORDER,
	// AGAINST THE UNTOUCHED BUFFER. Two independent reasons, either one on its
	// own sufficient:
	//
	//   - the apply loop below runs last->first, so by the time it reaches match
	//     j every later match has already been rewritten -- and the re-match
	//     window runs on to the end of the match's line, so a window read down
	//     there would be reading text this very operation had just changed;
	//   - doc_replace_sel ends in find_invalidate -> search_stop, which FREES
	//     search.query. The pattern is gone after the first edit.
	//
	// One `blob` with one end offset per match, rather than a slice per match:
	// at MAX_MATCHES that is one allocation instead of a hundred thousand, and
	// the apply loop indexes it with the same j it already has.
	sub: Subst
	defer find_subst_end(&sub)
	blob: [dynamic]u8
	ends: []int
	use_sub := s.regex && len(s.query) > 0 && find_subst_wanted(f.replace[:])
	if use_sub {
		find_subst_begin(&sub, s.query, s.case_sens)
		use_sub = sub.ok
	}
	if use_sub {
		blob = make([dynamic]u8, 0, kept * (len(f.replace) + 8), context.temp_allocator)
		ends = make([]int, kept, context.temp_allocator)
		had := subst_fault_begin(doc)
		for j in 0 ..< kept {
			i := keep[j]
			find_subst_one(&sub, &doc.pt, f.matches[i], f.match_len[i], f.replace[:], &blob)
			ends[j] = len(blob)
		}
		if subst_fault_end(doc, had) {return 0, complete, true}
	}

	// Applied last->first so the offsets ahead of each edit are still the ones
	// the scan measured. Nothing is re-scanned in this pass, which is what makes
	// a replacement CONTAINING the search term terminate: "cat" -> "cat cat"
	// replaces the matches that existed when the button was pressed and stops,
	// rather than finding the ones it just wrote.
	doc_batch_begin(doc, .Replace)
	for j := kept - 1; j >= 0; j -= 1 {
		i := keep[j]
		m := f.matches[i]
		rep := f.replace[:]
		if use_sub {
			lo := 0 if j == 0 else ends[j - 1]
			rep = blob[lo:ends[j]]
		}
		doc.anchor = m
		doc.cursor = m + f.match_len[i]
		doc_replace_sel(doc, rep)
	}
	doc_batch_end(doc, kept)
	find_recompute(doc)
	return kept, complete, false
}

// Highlight rectangles for visible matches (dim; behind text and the selection).
find_match_rects :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int, out: []plat.Quad) -> int {
	f := &doc.find
	if !f.active || len(f.matches) == 0 {
		return 0
	}
	// The one range-to-rects producer (wordhi.odin), shared with the word
	// highlight so the two cannot disagree about where a byte range is drawn.
	return range_rects(doc, t, px, char_w, rows, f.matches[:], f.match_len[:], g_theme[.Find_Match_Bg], out)
}

// --- scrollbar match marks ---

// Tick height, at 96 DPI. Two pixels, not one: sx() rounds and a one-pixel mark
// on a 150% display stays one pixel, which reads as a rendering artifact rather
// than as a mark.
MATCH_MARK_H_96 :: f32(2)

// The y of the tick for a match at byte `offset`, in window pixels.
//
// One producer for the mapping, and deliberately the SAME arithmetic the
// scrollbar thumb uses (render_frame: CHROME_TOP + doc.top/total * sb_h),
// including the same shape of clamp that keeps the thumb from running off the
// bottom of the track. That is the whole reason this feature is cheap: the bar
// is byte-proportional (HANDOFF 6b), so no line index is involved and a mark's
// position is a division. If the thumb's mapping ever changes, this must change
// with it or a tick will sit somewhere the thumb never travels.
//
// `total` is pt.length, so `offset == total` is a legal input and lands flush
// with the bottom of the track rather than one mark-height past it. Offsets
// outside [0, total] are clamped rather than trusted: between an edit and the
// next find_merge, f.matches still holds offsets measured against the buffer as
// it was, and one of them can exceed the buffer as it now is.
find_mark_y :: proc(offset, total: int, track_top, track_h, mark_h: f32) -> f32 {
	if total <= 0 {return track_top}
	frac := clamp(f64(offset) / f64(total), 0, 1)
	return clamp(track_top + f32(frac * f64(track_h)), track_top, track_top + track_h - mark_h)
}

// How many quads find_mark_rects can possibly emit for this track, and 0 when
// it would emit none.
//
// Both halves are load-bearing. The 0 lets the caller skip the per-frame
// allocation entirely when the find bar is shut or the query found nothing --
// which is almost every frame. The bound is what makes the buffer safe: marks
// are bucketed and the y is clamped into [track_top, track_top + track_h -
// mark_h], so the number of DISTINCT buckets cannot exceed the number of
// buckets in the track however many matches there are. A 200 MB log at
// MAX_MATCHES emits one quad per occupied bucket, not 100,000 quads. The +2
// covers the two truncations (track_top and the clamped bottom both rounding
// into their own bucket).
find_mark_cap :: proc(doc: ^Document, track_h: f32) -> int {
	if doc == nil || !doc.find.active || len(doc.find.matches) == 0 || doc.pt.length <= 0 {return 0}
	if track_h <= 0 {return 0}
	return min(int(track_h) + 2, plat.MAX_QUADS)
}

// Height of one bucket, in pixels.
//
// One pixel on every display that exists: quads_draw clamps a call to
// plat.MAX_QUADS (4096) instances, so a track taller than that would have its
// last marks silently dropped -- a bounded pass reporting a confident wrong
// answer, the shape that keeps recurring here (docs/development-loop.md 4).
// Rather than leave that as a comment about how tall a window can be, the
// bucket grows so the count cannot: at any real height this returns 1 and the
// bucketing is exactly per-pixel-row, and past ~4000 px of track it coarsens
// instead of losing marks off the bottom.
@(private = "file")
mark_bucket_h :: proc(track_h: f32) -> f32 {
	return f32(int(max(track_h, 0)) / (plat.MAX_QUADS - 2) + 1)
}

// One quad per occupied pixel row of the scrollbar track (see mark_bucket_h for
// the one case where a bucket is taller than a pixel), from however many matches
// are published right now.
//
// The bucketing is the point, not a nicety: quads_draw takes a slice per call
// and a 200 MB log with 50,000 matches would otherwise put 50,000 instances on
// a bar a few hundred pixels tall, every frame, to draw a few hundred distinct
// pixels. f.matches is sorted ascending and find_mark_y is monotonic in the
// offset, so the rows come out in order and collapsing them costs one integer
// compare against the last row emitted -- no set, no allocation.
//
// `partial` reports that the published set is a prefix (MAX_MATCHES saturated;
// HANDOFF 6e). Nothing is drawn differently for it and that is a decision, not
// an omission: the find bar's counter already appends "+" for exactly this
// state (find_status_info), the bar is on screen whenever these marks are --
// both require find.active -- and a second, wordless convention on the track
// would be the same sentence in a language the user has not been taught. It is
// returned so the caller and matchmarkstest can see the state rather than
// having to infer it from the mark count.
find_mark_rects :: proc(doc: ^Document, x, w, track_top, track_h: f32, out: []plat.Quad) -> (n: int, partial: bool) {
	if doc == nil {return 0, false}
	f := &doc.find
	partial = f.truncated
	if !f.active || len(f.matches) == 0 || doc.pt.length <= 0 || track_h <= 0 {return 0, partial}

	col := g_theme[.Match_Mark]
	mark_h := sx(MATCH_MARK_H_96)
	bucket := mark_bucket_h(track_h)
	last_row := min(i32)
	for m in f.matches {
		if n >= len(out) {break} // unreachable at find_mark_cap's size; see its comment
		y := find_mark_y(m, doc.pt.length, track_top, track_h, mark_h)
		row := i32((y - track_top) / bucket)
		if row == last_row {continue}
		last_row = row
		out[n] = {pos = {x, y}, size = {w, mark_h}, color = col}
		n += 1
	}
	return n, partial
}

// --- the filter view ---

// The search that fills filter_lines has not finished: either the scan itself is
// still going, or an edit invalidated the results and the restart is pending.
//
// Deliberately NOT search_running: s.th stays non-nil after a worker finishes on
// its own (only search_stop nils it), so that one answers "should the main loop
// keep polling", which stays true for a while after the last result has landed.
// This one has to be able to say the search is over.
filter_searching :: proc(doc: ^Document) -> bool {
	return doc.find.dirty || !intrinsics.atomic_load(&doc.search.done)
}

// What the filter banner says. One producer, so the states it has to keep apart
// are something a test can hold rather than a format string inside render_frame.
//
// The middle state is the whole point. Filter view renders filter_lines, and an
// EMPTY filter_lines is two different facts: the search has not reached a match
// yet, or the file has none. This said "0 matching lines (searching...)" for
// both — so a query that genuinely matched nothing claimed to be searching
// forever, and a query whose first match sits 200 MB in looked exactly like one
// with no matches at all. The bounded first-paint pass (SEARCH_FIRST_PAINT)
// makes the second state far rarer; it cannot make it impossible, which is why
// the wording has to be honest rather than hopeful.
//
// (Since Hearth batch 6 the band's sentence is filter_band_runs, find_card.odin,
// and filter_banner_text flattens it there; the states above are kept apart the
// same way.)

// Turn the filter view on or off.
//
// One path, so "leaving filter mode" means exactly one thing wherever it is
// reached from -- the Ctrl+L command and filter_jump below. A second
// teardown beside this one is how the two drift apart on what has to be reset.
//
// The block_clear is the half that is easy to leave out. A rectangle made before
// the toggle names rows by the buffer's own logical lines (block.odin never
// walks the filtered view), which is a different, non-contiguous set of rows the
// instant filter view turns on -- and, coming back the other way, a rectangle
// built while filtered would name rows the unfiltered document interleaves with
// everything between them. block_extend already refuses to CREATE a rectangle
// while doc.filter is set; this is the other half: drop one that already exists
// rather than let it silently edit rows the user can no longer see. block.odin's
// own edit paths refuse under doc.filter too (belt and braces), but this is the
// one place that actually removes the stale selection the user would otherwise
// still see highlighted. Gated on the state actually changing so that setting
// the filter to what it already is stays a no-op.
//
// Leaving filter view also SPENDS the once-per-query auto-select, and that half
// is the one with a bug attached. find_merge gates the jump on !doc.filter, so a search
// that STARTED filtered (Ctrl+L, then type) has never fired it -- and the first
// merge after doc.filter goes false fires it, replacing the caret with a
// selection of a match somewhere else. main.odin runs that merge later in the
// very frame the click ran in, so the jump's post-condition did not
// survive its own frame: click a filtered row while the search is still
// publishing, type one character, and it overwrites the matched word.
// Leaving filter view is itself a caret placement -- by the click, or by the
// user's own caret that Ctrl+L returns to -- so the jump is spent, not pending.
// (`.Filter_Open` already does this on the way in, for the same reason.)
// `restore`: come back to the place an Enter jump left (filter_return_apply).
// `.Filter_Open` passes false and restores itself, after its find_open.
find_set_filter :: proc(doc: ^Document, on: bool, restore := true) {
	was := doc.filter
	doc.filter = on
	doc.filter_top, doc.filter_top_off = 0, 0
	if was != on && block_active(doc) {block_clear(doc)}
	if was && !on {doc.find.jumped = true}
	if was != on {
		// The two views pan over different rows, so neither's widest-row mark is
		// the other's range; let the next frame's walk re-measure it.
		doc.max_cells_seen = 0
	}
	if !on {
		// Leaving the list: it no longer owns the keyboard or a held press. The
		// selection itself is kept (it is the return's to restore, spec §5).
		doc.fsel.focus, doc.fsel.drag, doc.fsel.dragging = false, false, false
	}
	if on && !was && restore {filter_return_apply(doc)} // Ctrl+L back after a jump: the same place
}

// --- jump and return (filter-selection spec §5) ---------------------------------
//
// Enter (or a double-click) leaves the filter for the full document; Ctrl+L
// comes back to the same place. The place is saved at the jump as BYTE OFFSETS
// -- the top row's line start and the selection -- shifted by every edit made
// in between (filter_return_shift, in pt_edit_replace), and restored once the
// list contains the top line again.
//
// The selection comes back when the rows still mean what they meant: the same
// search generation, or -- because closing and reopening the bar re-runs the
// search and so bumps the generation without changing a byte -- the same buffer
// revision. An edit changes the revision AND re-runs the search, so after an
// edit the place is kept and the selection is dropped, as the spec asks. A
// DIFFERENT query is a fresh start at the top. doc_reload zeroes all of it with
// the rest of the find state.
Filter_Return :: struct {
	valid:         bool,
	key:           u64, // find_query_key at the jump
	top_line:      int, // line start of the first visible row (shifted by edits)
	top_off:       int, // wrap's sub-row within top_line (F7); filter_top_start snaps it
	top_back:      int, // Gap rows above top_line's row that were on top (filter_top_ref)
	anchor, caret: int, // the selection (shifted by edits)
	all, focus:    bool,
	gen:           u64, // doc.filter_gen at the jump
	rev:           u64, // doc.revision at the jump
	pending:       bool, // waiting for the list to contain top_line, or the search to finish
}

// The query and every toggle that changes what it matches, as one number.
find_query_key :: proc(doc: ^Document) -> u64 {
	h := u64(14695981039346656037) // FNV-1a
	mix :: proc(h: ^u64, b: u8) {h^ = (h^ ~ u64(b)) * 1099511628211}
	for b in doc.find.query {mix(&h, b)}
	mix(&h, 0xff)
	mix(&h, u8(doc.find.regex))
	mix(&h, u8(doc.find.case_sens))
	mix(&h, u8(doc.find.whole_word))
	return h
}

// An edit replaced [at, at+n) with `text`: move the saved place with it, the way
// bookmarks_shift_replace moves the bookmarks. Offsets inside the replaced span
// collapse to its start (the bytes they named are gone).
filter_return_shift :: proc(doc: ^Document, at, n: int, text: []u8) {
	r := &doc.filter_return
	if !r.valid {return}
	d := len(text) - n
	shift :: proc(p: ^int, at, n, d: int) {
		if p^ >= at + n {
			p^ += d
		} else if p^ > at {
			p^ = at
		}
	}
	shift(&r.top_line, at, n, d)
	shift(&r.anchor, at, n, d)
	shift(&r.caret, at, n, d)
}

// Restore the saved place if the filter view is back on the same query. Called
// from find_set_filter(on) and Filter_Open, and retried by find_merge while
// `pending` -- the list is rebuilt by a search, and on a file over
// SEARCH_SYNC_MAX the top line is published by the worker frames later.
filter_return_apply :: proc(doc: ^Document) {
	r := &doc.filter_return
	if !r.valid || !doc.filter {return}
	if r.key != find_query_key(doc) {
		r^ = {} // a different query: today's fresh start at the top
		return
	}
	n := filter_row_count(doc)
	// Through filter_top_resolve, so a Gap that was on top (it shares the next
	// row's line start) comes back on top rather than the row under it.
	_, ok := filter_row_of(doc, r.top_line)
	ri := filter_top_resolve(doc, r.top_line, r.top_back)
	tls, _ := base.pt_line_start_cap(&doc.pt, r.top_line, RENDER_LINE_CAP)
	trow, _ := filter_row_at(doc, ri)
	found := ok && trow.line_start == tls
	// "Finished" means MERGED to the end, not that the worker is done: `done` can
	// turn true between a merge's read of the count and this call, with the last
	// rows still unpublished -- which restored to whatever row happened to be
	// listed (filterreturntest, the over-SEARCH_SYNC_MAX case). `done` is read
	// first, so the count read after it is final.
	done := intrinsics.atomic_load(&doc.search.done)
	merged := done && !doc.find.dirty && doc.find.merged == intrinsics.atomic_load(&doc.search.count)
	if !found && (!merged || !doc.find.active) {
		r.pending = true // not published yet; find_merge comes back
		return
	}
	if n > 0 {
		// Bounded by the row count only. doc.view_rows is the FULL document's here --
		// Ctrl+L runs before any frame has laid the filter view out, and the filter
		// view is a row shorter (its banner) -- so clamping against it pulled a top
		// saved at the bottom one row up (the off-by-one, also in v0.109.0). The
		// frame's filter_clamp_top bounds it against the rows actually drawn.
		doc.filter_top = clamp(ri if ok else 0, 0, n - 1)
		// The sub-row too, when the saved top was mid-line under wrap (F7).
		doc.filter_top_off = r.top_off if found else 0
	}
	if (r.gen == doc.filter_gen || r.rev == doc.revision) && filter_off_listed(doc, r.anchor) && filter_off_listed(doc, r.caret) {
		doc.fsel.anchor, doc.fsel.caret, doc.fsel.all = r.anchor, r.caret, r.all
		doc.fsel.on, doc.fsel.gen = true, doc.filter_gen
		doc.fsel.focus = r.focus
		md_sel_clear(md_pdoc(doc))
	} else {
		filter_sel_clear(doc)
	}
	r^ = {}
}

// .Filter_Jump's body: leave the filter view for the full document, with the
// document caret on the filter caret's byte -- the same byte, so the column is
// kept, not just the line (filter-selection spec §5). Enter with list focus and
// a double-click both arrive here through command_dispatch.
//
// This REPLACES the single-click jump (HANDOFF 6h item 2, find_filter_click):
// a single press now places the filter caret, and it is the double press that
// jumps -- a behavior change Wyatt chose (owner decisions, 2026-12-09), not a
// fix. The find bar stays open. The main loop's ensure-visible brings the line
// on screen: it fires on the caret moving OR on fsel.reveal, which is set here
// because a jump to the byte the hidden caret already sat on moves nothing.
filter_jump :: proc(doc: ^Document) -> bool {
	if !filter_sel_live(doc) {return false}
	filter_jump_to(doc, doc.fsel.caret)
	return true
}

// Leave the filter for the full document with the document caret at `at`, the
// place remembered for Ctrl+L: Enter's body, and also how Go To Line leaves for a
// line the filter does not list, and Ctrl+F for the plain search. With no live
// selection the return keeps the place and restores no selection (-1 is never a
// listed offset).
filter_jump_to :: proc(doc: ^Document, at: int) {
	live := filter_sel_live(doc)
	// Remember the place for Ctrl+L to come back to (spec §5).
	top_line, top_back, tok := filter_top_ref(doc)
	if !tok {top_line = 0}
	doc.filter_return = {
		valid    = true,
		key      = find_query_key(doc),
		top_line = top_line,
		top_off  = doc.filter_top_off,
		top_back = top_back,
		anchor   = doc.fsel.anchor if live else -1,
		caret    = doc.fsel.caret if live else -1,
		all      = doc.fsel.all && live,
		focus    = doc.fsel.focus,
		gen      = doc.filter_gen,
		rev      = doc.revision,
	}
	at := clamp(at, 0, doc.pt.length)
	doc.cursor, doc.anchor = at, at
	// Through the one path out of the filter (it also drops a live rectangle
	// and the list's focus and drag).
	find_set_filter(doc, false)
	doc.fsel.reveal = true
}

// --- the find bar's status text ---

// The trailing "(current/total)" the find bar draws after the query.
//
// Extracted from render_frame so the "+" that marks an incomplete result set
// has exactly one producer. The scrollbar match marks are drawn from the same
// partial list and deliberately add no second indicator of their own, so this
// string is the only thing on screen saying the set is a prefix -- which makes
// it something a test can hold the marks against instead of a comment.
find_status_info :: proc(doc: ^Document) -> string {
	f := &doc.find
	switch {
	case len(f.query) == 0:
		return ""
	case search_bad_pattern(doc):
		// UI spec 12: "Invalid regex is inline. The field's ring goes danger and
		// the reason replaces the count. Never a dialog, never silent." An
		// invalid pattern and a pattern with no matches look identical otherwise,
		// and they mean entirely different things. The card (Hearth batch 6, spec
		// §12.1) says WHY: find_pattern_reason.
		return find_pattern_reason(doc)
	case len(f.matches) > 0:
		// "+" marks a partial result: we stopped at the match limit, so there
		// may be more further down the file. "3 of 26" (spec §12.1): the card's
		// count sits inside the field, where "3 / 26" read as a fraction.
		return fmt.tprintf("%d of %d%s", f.current + 1, len(f.matches), "+" if f.truncated else "")
	case search_running(doc) && f.last_total > 0:
		// Mid-restart after an edit: the matches are cleared but the search is
		// still running, so the last published figure is the honest one. Saying
		// "(no matches)" here made every replace flicker to zero.
		return fmt.tprintf("%d of %d%s", f.last_current + 1, f.last_total, "+" if f.truncated else "")
	case search_running(doc):
		return ""
	}
	// Spec §12.1's no-results state: the words, in Danger, with a Danger edge on
	// the field. (It was "0 / 0" while the count sat in a column of its own.)
	return "No matches"
}

// Why the pattern does not compile, in words (spec §12.1: "the reason, in
// Danger"). The worker only says THAT it failed (search.bad_pattern); this
// compiles the same pattern with the same flags on the main thread, into the
// frame's scratch memory, and only while the bad flag is up -- a pattern is
// short and compiling it is microseconds, so there is nothing to cache.
find_pattern_reason :: proc(doc: ^Document) -> string {
	flags: regex.Flags
	if !doc.find.case_sens {flags += {.Case_Insensitive}}
	_, err := regex.create_iterator("", string(doc.find.query[:]), flags, context.temp_allocator, context.temp_allocator)
	#partial switch e in err {
	case regex.Parser_Error:
		switch p in e {
		case rx_parser.Expected_Token:
			return "Pattern: a ( or [ is not closed"
		case rx_parser.Invalid_Repetition:
			return "Pattern: nothing to repeat"
		case rx_parser.Invalid_Token:
			return fmt.tprintf("Pattern: unexpected character at %d", p.pos + 1)
		case rx_parser.Invalid_Unicode:
			return "Pattern: bad \\u escape"
		case rx_parser.Too_Many_Capture_Groups:
			return "Pattern: too many groups"
		case rx_parser.Unexpected_EOF:
			return "Pattern: ends too soon"
		}
	case regex.Compiler_Error:
		return "Pattern: too large"
	}
	return "Pattern: not valid"
}
