// Layer: program — incremental find & replace. Literal (case-insensitive,
// fold.odin) or regex (find_pattern.odin, find_machine.odin), scanned over the
// piece table. Small buffers scan inline; larger ones scan on a
// worker thread that publishes results incrementally, so a keystroke never waits
// on the file size. Replace reuses the doc's public edit path (undo + nl-delta
// handled). In regex mode the replacement understands .NET/JavaScript capture
// substitution ($1, ${12}, $&, $$) — see find_subst_wanted.
package main

import "base:intrinsics"
import fmt "src:say"
import "core:mem"
import "core:strings"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

// Bytes read at a time, and between two publications of what was found. The
// literal scan looks at its cancel once a block, which is under a millisecond;
// the regex machine looks at it as it goes (MACHINE_POLL).
SEARCH_BLOCK :: 256 << 10

// At or below this, scan inline and finish before returning: a worker would cost
// a thread spawn and a pt_view (a tree clone) per keystroke to save well under a
// frame. Above it, the worker earns its keep.
SEARCH_SYNC_MAX :: 256 << 10

// ...and how much of a LARGER buffer the calling thread scans before handing the
// rest to that worker, so the frame a keystroke produces already holds whatever
// the head of the file contains. The worker resumes from the byte this stopped
// on (Scan_State), so nothing is scanned or emitted twice.
//
// This is the project notes' owed "pass 1" and the last thing owed against the project rules
// "no frame ever shows emptiness". The filter view is what needs it: it renders
// the matching lines, so it has nothing at all to show until the search publishes, and
// a viewport-scoped pass cannot help it because the filtered list is not
// viewport-relative.
//
// THE BUDGET IS IN BYTES SCANNED AND IT IS SPENT WHETHER OR NOT ANYTHING WAS
// FOUND. "Scan until the screen is full" is the unbounded main-thread scan that
// roadmap item 1 removed -- a sparse query would walk a multi-GB file looking
// for a sixtieth row. A partly filled first frame is the accepted outcome; a
// frozen one is not.
//
// `newtpad findtest`, section "--- the synchronous first-paint pass ---", times
// find_recompute over two 8 MB buffers -- 60-byte lines, and the same filler with
// no newline in it at all -- and fails the suite if any case exceeds a frame.
// What it prints at this budget, -o:speed (the debug build takes 2 to 3 times as
// long for a regex):
//
//	                              60 B lines   no newlines
//	literal, ordinary                0.09 ms       0.09 ms
//	literal, matches constantly      0.13 ms       0.13 ms
//	regex, ordinary                  0.13 ms       0.10 ms
//	regex, scans every byte          0.90 ms       0.88 ms   <- [A-Za-z]+@[a-z]+
//	regex, backtracks hard           0.61 ms       0.34 ms   <- (the|fox|dog)+x
//	regex, empty alternative         2.20 ms       2.21 ms   <- NEEDLE|
//	regex, square of the line        1.03 ms       3.73 ms   <- q.*#z|o
//
// It was chosen when a regex cost up to 11 ms here, and nothing asks for more.
//
// What this is NOT is a bound on regex time: a pattern can follow hundreds of ways at
// every byte, and look to the end of its line for every match. That is REGEX_WORK's.
//
// The handoff loses nothing. The literal path reads its block with the len(query)-1
// overlap, and the worker resumes at exactly the byte this pass stopped issuing from
// (findtest plants a straddler at SEARCH_FIRST_PAINT - 4). The regex path stops where
// no match can have started before, and the worker goes on from there, in the middle of
// a line too: a line is never cut (find_machine.odin).
SEARCH_FIRST_PAINT :: 64 << 10
#assert(SEARCH_FIRST_PAINT <= SEARCH_SYNC_MAX) // or a "small" buffer would be split

// What a regex scan on the CALLING thread may cost, in ops of the machine
// (Machine.work), whatever the size of the file. Past it a worker goes on. So a pattern
// that follows many ways at once ([^,]{1,300};), or one that looks to the end of the
// line for each match (x.*y|,), does not hold the window for longer than an ordinary
// one. An ordinary pattern on SEARCH_SYNC_MAX bytes stays below it and is finished in
// the call.
REGEX_WORK :: 1 << 21

// How much of it can pass before what was found is published.
REGEX_PUBLISH_WORK :: 1 << 22

// A background search over a private view of the buffer.
//
// Mirrors Line_Index's lifecycle (done/cancel/fault as atomics, cancel-store +
// join + destroy on teardown) but differs in one way that matters: the line
// indexer scans the immutable `original`, while search must see edits, so it
// reads a pt_view — a cloned tree over aliased, never-moving bytes.
//
// What it finds goes into a Match_Store (find_store.odin), which it is the only one to
// write to, and which never moves what it has published: it publishes after each block, and
// the main thread takes what is there once a frame (find_merge).

// Where a bounded pass stopped, so the next one continues instead of starting
// over. The inline first-paint pass and the worker are two passes over one scan:
// no byte is read twice and no match is emitted twice, which is why the budget
// costs nothing but the handoff. Both halves are asserted, and they need
// different instruments: the emitted-twice half by the match counts in findtest,
// the read-twice half by Search.swept -- a worker that starts over writes the
// same values to the same indices and is invisible in the results.
//
// Both scans count newlines over exactly the bytes they advance `pos` past, so
// `last_nl` and `nlines` are complete for everything below `pos`. Plain fields, not
// atomics: the inline pass has returned before the worker is created, and
// nothing on the main thread reads these while the worker runs.
Scan_State :: struct {
	pos:     int, // first byte not yet scanned
	n:       int, // matches emitted so far (the worker's private count)
	last_nl: int, // offset of the last newline before pos, -1 if there is none
	nlines:  int, // newlines passed before pos
	// Literal only: the byte immediately before `pos`, carried across blocks.
	//
	// Whole-word needs the character on EITHER side of a match, and the one
	// before a match at a block's first byte lives in the previous block -- the
	// read buffer only overlaps forward (len(q)-1 bytes, so a match spanning the
	// boundary is found), never backward. Carrying one byte is cheaper than
	// re-reading and cannot be got wrong by a budget that ends mid-block.
	prev:    u8,
	// Regex only: where the match before `pos` ended, -1 if there is none in this line.
	// An empty match there is not a match. (`pos` can be inside a line: the machine
	// goes on from there.)
	last:    int,
}

// Word characters, for whole-word matching. ASCII only, deliberately: the
// literal scanner compares bytes (fold.odin), so pretending to know
// where a word boundary falls in UTF-8 would be a promise the rest of the path
// does not keep. A non-ASCII byte is treated as a word character, which makes
// "cafe" not match inside "café" -- the conservative direction. So the one byte on
// either side of a match is enough, whichever byte of its character it is.
@(private = "file")
is_word_byte :: proc(c: u8) -> bool {
	return c == '_' || (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c >= 0x80
}

Search :: struct {
	view:       base.Piece_Table, // worker's private read view (worker only)
	at:         Scan_State, // resume point (see Scan_State)
	using spec: Scan_Spec, // `query` is a private copy; the find bar's buffer keeps mutating
	// Where the matches go. nil: they are only counted (Find_Count).
	store:      ^Match_Store,
	again:      ^Scan_Again, // one piece of a store is searched again (scan_again)
	look:       Line_Look, // the answer for the line in hand (line_look)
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
	cost:       int, // ops the calling thread's regex scan took (REGEX_WORK)
	done:       bool, // atomic
	cancel:     bool, // atomic
	fault:      bool, // atomic: a read came back short (the file changed underneath a file source)
	truncated:  bool, // atomic: there was no memory for more matches
	th:         ^thread.Thread,
	// The file source the worker's view reads, or nil: the worker registers as a
	// background job on it (a SLICED hold, plat.file_source_hold), so a scan of a
	// multi-GB file reopens by ID every 50 ms instead of keeping one handle -- and
	// another program's rename-over blocked -- for the whole scan. Set with the
	// thread; doc_close joins the worker (search_release) before the source closes.
	fsrc:       ^plat.File_Source,
}

// `no_jump`: start the search with the auto-select spent, so its first merge --
// which runs inside this call on a file at or below SEARCH_SYNC_MAX -- cannot
// move the caret. `.Filter_Open` needs that (09-10): setting `jumped` after this
// returned was too late for every file small enough to be searched in-line.
find_open :: proc(doc: ^Document, replace_mode: bool, no_jump := false) {
	seed, has := find_seed(doc)
	find_open_seeded(doc, replace_mode, seed, has, no_jump)
}

// What Ctrl+F puts in the field (the UI design, "Selection seeds the search"): the
// selection the user can SEE, through doc_view_sel_text -- in the filter view the
// filter selection's visible text, never the hidden document selection (which
// sits wherever it was when the filter engaged). Under FIND_SEED_MAX bytes only.
FIND_SEED_MAX :: 255
//
// Only a selection the person made: not while the keyboard is in the field (the text
// there is what they are working on), and not the match Find itself selected.
@(optimization_mode = "favor_size")
find_seed :: proc(doc: ^Document) -> (string, bool) {
	if doc.find.all.on {return "", false} // the text and its selection are not on the screen
	if find_field_has_keys(doc) || find_sel_is_own(doc) {return "", false}
	return doc_view_sel_text(doc, FIND_SEED_MAX)
}

// find_open with the seed already taken -- for a caller that must read it BEFORE
// it changes the view (.Find_Open leaves the filter first).
find_open_seeded :: proc(doc: ^Document, replace_mode: bool, seed: string, has_seed: bool, no_jump := false) {
	hide_row_close(doc) // its row is the replace row's
	doc.find.active = true
	doc.find.replace_mode = replace_mode
	find_give_field_keys(doc, 0)
	if has_seed {
		find_edit_begin(doc, .Seed) // Ctrl+Z brings back what the seed replaced
		clear(&doc.find.query)
		append(&doc.find.query, ..transmute([]u8)seed)
		find_edit_end(doc)
	}
	doc.find.last_total = 0
	doc.find.last_current = -1
	find_recompute_core(doc, no_jump)
}

find_close :: proc(doc: ^Document) {
	find_own_keep(doc)
	hide_row_close(doc)
	doc.find.active = false
	doc.find.all = {}
	doc.find.text_keys = false
	doc.find.headroom = 0
	doc.filter = false
	doc.fsel.focus, doc.fsel.drag, doc.fsel.dragging = false, false, false // no list, no keys, no held press
	doc.filter_return.pending = false // a pending restore waits for no search; Ctrl+L re-arms it
	search_release(doc)
}

// --- the find surface: a card, or the filter bar ------------------------------
//
// Find shows in one of two shapes (the UI design; filter bar design, 2026-12-23): a
// card over the top right of the editor, or, while the filter is on, the bar above
// the lines. ONE producer for both, find_card below: it feeds ui.find_card_layout or
// ui.find_bar_layout measured widths and a box, and every consumer reads what it
// returns: the draw (find_card.odin), the press and the drag in the fields, the hover,
// the pointer shape, the tooltip, the Tab walk, the driver's `layout`, and the
// ensure-visible obstruction (find_card_clear).
//
// The card does NOT push the document down: it takes exactly its own box from the
// editor -- a press there is the card's, one pixel outside is the text's -- and a match
// scrolled into view is scrolled clear of it. The bar does push it down
// (filter_banner_band), so it covers nothing.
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
	act:    string, // over the list of all tabs: what the one button of the replace row says...
	ready:  bool, // ...and whether a press does it now
}

@(optimization_mode = "favor_size")
find_env :: proc(app: ^App, doc: ^Document) -> (e: Find_Env) {
	e.scope = find_scope(app)
	e.split = app.settings.split_frac if app != nil else 0.5
	if doc != nil && doc.find.active {
		if doc.find.all.on {all_sum(app, doc)}
		e.count, e.danger = find_bar_count(app, doc)
		if all_replacing(doc) {e.act, e.ready = all_replace_label(doc)}
	}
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
// name; the menu row says the sentence (owner's S2 picture).
Find_Option :: struct {
	chip, row: string,
	cmd:       Command_Id,
}
FIND_OPTIONS := [ui.FIND_CHIP_MAX]Find_Option {
	{"Match case", "Match case", .Find_Toggle_Case},
	{"Whole word", "Match whole words", .Find_Toggle_Word},
	{"Regex", "Use a regex", .Find_Toggle_Regex},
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

FIND_LINK_FILTER :: "Show only lines with this text" // spec / the owner's picture
FIND_LINK_ALL :: "Show the lines of all tabs" // ...with All tabs on
// The bar's one way out of the filter. "Show all lines" says what comes; where all
// lines show already (nothing typed yet, a table, the reader) that would be no change.
FIND_BAR_ENDS := [3]string{"Show all lines", "Close filter", "Close list"} // (the last: of all tabs)
FIND_BAR_SWITCH := [2]string{"Show nearby lines", "Nearby"} // the second for want of room
FIND_BAR_AS_TEXT :: "Show as text"

Find_Card_View :: struct {
	using L:    ui.Find_Card,
	chip_cmd:   [ui.FIND_CHIP_MAX]Command_Id, // .None on a folded chip (it opens the menu)
	chip_label: [ui.FIND_CHIP_MAX]string,
	link_label: string,
	end_label:  string, // the bar's end button
	hide_typed: bool, // the second row is a hidden text's, not the replacement's
	lines_text: string, // the bar: the number of lines, in the form that fits
	lines_full: string, // ...and its long form (the tooltip, when the short one shows)
	env:        Find_Env,
}

find_bar_metrics :: proc() -> ui.Find_Bar_Metrics {
	return {
		row = sx(40), row_repl = sx(36), row_lines = sx(32), row_hide = sx(32), hide_min = sx(120), pad_l = sx(14), pad_r = sx(10),
		field_min = sx(260), field_max = sx(440), share = 0.28, gap = sx(12), group = sx(16),
		sw_w = sx(32), sw_h = sx(18), sw_gap = sx(8), end_pad = sx(8), end_gap = sx(6), progress = max(1, sx(2)),
	}
}

// The width under which the bar puts the lines and the switch on a row of their own.
FILTER_BAR_NARROW_96 :: f32(900)

// Is the window that narrow? A flag, as MENU_ROW_SHOWN is, set for the frame by the
// same call (menu_bar_apply), because the bar's height is part of the row grid's
// origin and the procedures that ask for it have no window.
FILTER_BAR_TWO_ROWS := false

// The editor box the card floats over: below the chrome, from the window's left to the
// editor pane's right edge -- the divider in Split, so the card never covers the
// preview.
find_card_editor :: proc(doc: ^Document, winw, split: f32) -> ui.Rect {
	return {0, view_top(doc), doc_editor_right(doc, winw, split), 1 << 20}
}

// THE SURFACE, laid out in the shape it has now. Empty (shown false) when find is
// closed.
@(optimization_mode = "favor_size")
find_card :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env) -> (V: Find_Card_View) {
	if doc == nil || !doc.find.active {return}
	V.env = env
	in_: ui.Find_Bar_In
	by, bh := filter_banner_band(doc)
	bar := bh > 0
	in_.editor = ui.Rect{0, by, winw, bh} if bar else find_card_editor(doc, winw, env.split)
	in_.replace = find_replace_row(doc)
	if env.count != "" {in_.count_w = chrome_text_w(text, env.count, UI_SMALL_PX)}
	for o, k in FIND_OPTIONS {
		if !find_option_on(doc, env.scope, k) {continue}
		V.chip_cmd[in_.n_chips] = o.cmd
		V.chip_label[in_.n_chips] = o.chip
		in_.chip_w[in_.n_chips] = chrome_text_w(text, o.chip, UI_SMALL_PX)
		in_.n_chips += 1
	}
	fold := count_noun(in_.n_chips, "option", "options")
	in_.fold_w = chrome_text_w(text, fold, UI_SMALL_PX)
	V.hide_typed = doc.find.hide.row
	in_.act_w = {chrome_text_w(text, "Replace", UI_PX), chrome_text_w(text, "Replace all", UI_PX)}
	if V.hide_typed {in_.act_w = {chrome_text_w(text, HIDE_BUTTON, UI_PX), 0}}
	if env.act != "" {in_.act_w = {chrome_text_w(text, env.act, UI_PX, .UI_Semibold), 0}}
	if bar {
		in_.two_rows = FILTER_BAR_TWO_ROWS
		widths: [ui.FIND_HIDE_MAX]f32
		in_.hides = len(doc.find.hide.texts)
		in_.hide_row = hide_row_shown(doc)
		in_.hide_w = widths[:hide_label_widths(doc, text, widths[:])]
		if in_.hides > 1 {in_.more_w = chrome_text_w(text, hide_more_label(in_.hides), UI_SMALL_PX)}
		// The room for the line text is that of its widest number, so that what gives
		// way does not change while the number grows.
		long, short := filter_lines_text(doc)
		wl, ws := filter_lines_text(doc, widest = true)
		in_.lines_w = {max(find_lines_w(text, long), find_lines_w(text, wl)), max(find_lines_w(text, short), find_lines_w(text, ws))}
		for s, i in FIND_BAR_SWITCH {in_.sw_lbl_w[i] = chrome_text_w(text, s, UI_SMALL_PX)}
		hides := doc_filtering(doc) && !doc_read_only_view(doc)
		V.end_label = FIND_BAR_ENDS[2 if doc.find.all.on else 0 if hides else 1]
		in_.end_w = chrome_text_w(text, V.end_label, UI_SMALL_PX)
		for s in FIND_BAR_ENDS {in_.end_wide = max(in_.end_wide, chrome_text_w(text, s, UI_SMALL_PX))}
		if doc_read_only_view(doc) && !about_tab(doc) && !doc.find.all.on {
			in_.show_w = chrome_text_w(text, FIND_BAR_AS_TEXT, UI_SMALL_PX)
			in_.line_w = {find_lines_w(text, long), find_lines_w(text, short)}
		}
		in_.scan = -1
		if doc.find.all.on {
			if !doc.find.all.final && !doc.find.bad {in_.scan = doc.find.all.scan}
		} else if !find_settled(doc) && doc.search.total > 0 {
			in_.scan = f32(f64(find_scanned(doc)) / f64(doc.search.total))
		}
		V.L = ui.find_bar_layout(in_, find_card_metrics(), find_bar_metrics())
		V.lines_full = long
		V.lines_text = long if V.lines_long else short
	} else {
		V.link_label = FIND_LINK_ALL if env.scope.on else FIND_LINK_FILTER
		in_.link_w = chrome_text_w(text, V.link_label, UI_SMALL_PX)
		V.L = ui.find_card_layout(in_.c, find_card_metrics())
	}
	if V.folded {
		V.chip_cmd[0] = .None
		V.chip_label[0] = fold
	}
	// A read-only view (table grid, full Preview) takes no edit: the replace row
	// keeps its field (the query and replacement persist) but loses its buttons,
	// so a control that looks live and does nothing is never drawn. Split is NOT
	// read-only -- its left half is the editor.
	if doc_read_only_view(doc) && !doc.find.all.on {V.acts = {}}
	return
}

// The command a hit runs, or .None. Options and a chip's body open the menu
// (find_card_opens_menu) rather than run a command.
find_hit_cmd :: proc(V: Find_Card_View, h: ui.Find_Hit) -> Command_Id {
	#partial switch h.kind {
	case .Hide:
		return .Hide_Edit
	case .Hide_X:
		return .Hide_Remove
	case .Hide_More:
		return .Hide_List
	case .Prev:
		return .Find_Step_Prev
	case .Next:
		return .Find_Step_Next
	case .Close:
		return .Find_Close
	case .Chip_X:
		return V.chip_cmd[h.index]
	case .Replace:
		return .Hide_Confirm if V.hide_typed else .Find_Replace_All if V.env.act != "" else .Find_Replace_One
	case .Replace_All:
		return .Find_Replace_All
	case .Link:
		return .Find_Toggle_Filter
	case .Switch:
		return .Filter_Context_Toggle
	case .Show_Text:
		return .Show_As_Text
	}
	return .None
}

// The line text's width as it is drawn: its number is semibold (find_lines_split).
find_lines_w :: proc(text: ^plat.Text, s: string) -> f32 {
	head, rest := find_lines_split(s)
	return chrome_text_w(text, head, UI_PX, .UI_Semibold) + chrome_text_w(text, rest, UI_PX)
}

// "160 of 401 lines" -> "160", " of 401 lines". No head when the text starts with a word.
find_lines_split :: proc(s: string) -> (head, rest: string) {
	i := 0
	for i < len(s) && (s[i] >= '0' && s[i] <= '9' || s[i] == ',' || s[i] == '+') {i += 1}
	return s[:i], s[i:]
}

find_card_opens_menu :: proc(h: ui.Find_Hit) -> bool {return h.kind == .Options || h.kind == .Chip}

// The control a click at (mx, my) runs, or .None (the driver and the tests).
find_control_at :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, mx, my: f32) -> Command_Id {
	V := find_card(doc, text, winw, env)
	return find_hit_cmd(V, ui.find_card_hit(V.L, mx, my))
}

// The Options menu (S2 = A), through the menu panel producer like every popup.
// Hangs under the Options button: in the card its right edge on the button's (the
// Point anchor flips left at the window edge, which is where the card always is), in
// the bar its left edge on the button's.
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
@(private = "file")
fo_can_hide :: proc(app: ^App) -> bool {return fo_has_doc(app) && !doc_read_only_view(app_active(app))}

find_option_items := []Menu_Item {
	{cmd = .Find_Toggle_Case, text = "Match case", checked = fo_case, enabled = fo_has_doc},
	{cmd = .Find_Toggle_Word, text = "Match whole words", checked = fo_word, enabled = fo_has_doc},
	{cmd = .Find_Toggle_Regex, text = "Use a regex", checked = fo_regex, enabled = fo_has_doc},
	{},
	{cmd = .Find_Toggle_All_Tabs, text = "Search all open tabs", checked = fo_all, enabled = fo_can_all},
	{},
	{cmd = .Hide_Type, text = "Hide lines with…", enabled = fo_can_hide},
}

find_options_open :: proc(app: ^App, V: Find_Card_View, keyboard := false) {
	o := V.options
	menu_open_target(app, find_option_items, o.x if V.bar else o.x + o.w, o.y + o.h + sx(4), {}, keyboard)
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

@(optimization_mode = "favor_size")
find_field_of :: proc(doc: ^Document, text: ^plat.Text, V: Find_Card_View, row: int) -> Chrome_Field {
	r := V.text if row == 0 else V.r_text
	b, s := find_row_field(doc, row)
	buf, st := b[:], s^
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
@(optimization_mode = "favor_size")
find_field_press :: proc(doc: ^Document, text: ^plat.Text, winw: f32, env: Find_Env, row: int, mx: f32, extend: bool) {
	if doc == nil || !doc.find.active || row < 0 || row > 1 {return}
	find_give_field_keys(doc, row) // a click in the field gives it the keyboard back
	cf := find_field(doc, text, winw, env, row)
	buf, st := find_row_field(doc, row)
	field_sync(st, buf[:])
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
	q := row_quads(drawn)
	n := fc_match_rects(doc, t, px, char_w, drawn, q)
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
	if doc.filter { // the bar is a row above the lines: nothing to clear, no headroom
		doc.find.headroom = 0
		return false
	}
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
		q := row_quads(drawn)
		n := fc_match_rects(doc, t, px, char_w, drawn, q)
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

// What a row of the surface edits: 0 the search text; 1 the replacement, or, while its row is
// open, a hidden text.
@(optimization_mode = "favor_size")
find_row_field :: #force_no_inline proc(doc: ^Document, row: int) -> (buf: ^[dynamic]u8, st: ^Field_State) {
	f := &doc.find
	if row == 0 {return &f.query, &f.fstate[0]}
	if f.hide.row {return &f.hide.buf, &f.fstate[2]}
	return &f.replace, &f.fstate[1]
}

@(private = "file")
active_buf :: proc(doc: ^Document) -> ^[dynamic]u8 {
	buf, _ := find_row_field(doc, doc.find.field)
	return buf
}

find_input_rune :: proc(doc: ^Document, r: rune) {
	// Typing with the filter list focused goes to the query and gives it the
	// keyboard back (filter-selection spec, owner decision: typing refocuses).
	find_list_to_field(doc)
	bytes, n := utf8.encode_rune(r)
	// At the caret, replacing any selection (chrome_field.odin). It appended.
	find_edit_begin(doc, .Type)
	field_insert(active_state(doc), active_buf(doc), string(bytes[:n]))
	find_edit_end(doc)
	if doc.find.field == 0 {find_query_changed(doc)}
}

@(private = "file")
@(optimization_mode = "favor_size")
active_state :: #force_no_inline proc(doc: ^Document) -> ^Field_State {
	_, st := find_row_field(doc, doc.find.field)
	return st
}

// Caret motion inside the focused find field (Left/Right/Home/End, Shift
// extends). No search restart: the query's bytes do not change.
find_field_move :: proc(doc: ^Document, mv: Field_Move, extend: bool) {
	if doc == nil || !doc.find.active {return}
	field_move(active_state(doc), active_buf(doc)[:], mv, extend)
}

find_field_delete :: proc(doc: ^Document) {
	if doc == nil || !doc.find.active {return}
	find_edit_begin(doc, .Delete)
	changed := field_delete(active_state(doc), active_buf(doc))
	find_edit_end(doc)
	if changed && doc.find.field == 0 {find_query_changed(doc)}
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
	find_edit_begin(doc, .Paste)
	field_insert(active_state(doc), active_buf(doc), line)
	find_edit_end(doc)
	if doc.find.field == 0 {find_query_changed(doc)}
}

// The selection, else the whole rune before the caret (it was always the last
// rune, the field being append-only until Hearth batch 2).
find_backspace :: proc(doc: ^Document) {
	find_edit_begin(doc, .Delete)
	changed := field_backspace(active_state(doc), active_buf(doc))
	find_edit_end(doc)
	if changed && doc.find.field == 0 {find_query_changed(doc)}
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
	find_count_append(doc)
	// Nothing live to keep: closed, already owed a restart, or never run.
	if !f.active || f.dirty || s.store == nil {
		search_stop(doc)
		f.dirty = true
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

// Rescan from the start of the last line the finished scan had walked into, or from a
// little before it (store_trim), to the new end. The matches from there on are dropped
// first and found again in the same order, so every index below them -- `current`
// included -- keeps meaning the same match. The result is the result a fresh search over
// the grown buffer gives (tailfollowtest asserts exactly that, list and count, at the
// seam):
//
//   - no match can span a line's end, so one that was not found before the append lies
//     wholly in the old last line, at or past `ls`, or in the new bytes;
//   - what a match, or a whole word, asks of the characters beside it is asked of its own
//     line and of the line's end, so every answer that the append can change is for a match
//     at or past `ls`;
//   - the literal scan's matches do not depend on where its blocks fall, and the regex
//     machine starts at a line's start with nothing left over from the line before.
//
// A literal query that contains a '\n' (find_open seeds the query from a selection) is the
// one that can span a line's end. It RE-RUNS from the top instead, behind a hold that keeps
// the current result set on screen until the new one is complete (find_rerun_held).
@(private = "file")
find_extend :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	// An append never selects. The first match of a query that was typed while the scan
	// still ran is not the append's: that one is still waited for.
	first := f.tail_owed && !f.jumped && !doc.filter
	f.tail_owed = false
	search_join(doc)
	// A faulted or invalid search has nothing to extend, nor one without memory for more.
	// The published results are still true as far as they go.
	if intrinsics.atomic_load(&s.fault) || intrinsics.atomic_load(&s.bad_pattern) || intrinsics.atomic_load(&s.truncated) {return}
	resumable := true
	if !s.regex {for b in s.query {if b == '\n' {resumable = false}}}
	if !resumable {
		find_rerun_held(doc, !first)
		return
	}

	ls := clamp(s.at.last_nl + 1, 0, doc.pt.length)
	k := find_first_from(doc, ls)
	// A current match that is about to be re-found is asked for again by offset:
	// at the seam the re-found set can differ (a whole-word match the append
	// extended into a longer word is gone), and an index past `k` could then name
	// a different match.
	if at, _, ok := find_current_match(doc); ok && f.current >= k {
		f.reselect = at + 1
		f.current = -1
	}
	// A filter selection on a line that is dropped here would stay live -- and the rescan
	// may not list that line again (the append grew
	// `d ERROR` into `d ERRORX more`, which a whole-word ERROR no longer matches).
	// Owed, not done here: the rescan may re-find the line, and dropping the
	// selection now would lose it on every append to a file with no final
	// newline. find_merge settles it once the extension is merged to the end
	// (find_sel_recheck_owed).
	f.sel_recheck = true
	// The jump exists for a query being typed; here it would move the selection and
	// the view on a file the user is watching.
	f.jumped = !first

	// nlines counts every newline up to and including last_nl, which is exactly
	// the newlines before `ls`.
	s.at = store_trim(s.store, ls, {pos = ls, n = find_total(doc), last_nl = ls - 1, nlines = s.at.nlines, prev = '\n' if ls > 0 else 0, last = -1})
	find_scan_on(doc, ls)
	find_merge(doc)
}

// Go on with the scan from s.at, over a store that store_trim cut at the line `ls`.
@(private = "file")
find_scan_on :: proc(doc: ^Document, ls: int) {
	f, s := &doc.find, &doc.search
	s.store.total = doc.pt.length
	f.view = store_view(s.store)
	intrinsics.atomic_store(&s.count, s.at.n)
	intrinsics.atomic_store(&s.scanned, s.at.pos)
	intrinsics.atomic_store(&s.swept, s.at.pos) // so swept == length again once this is done
	intrinsics.atomic_store(&s.done, false)
	intrinsics.atomic_store(&s.cancel, false)
	s.total = doc.pt.length
	// The same split find_recompute makes, measured from `ls`: an ordinary tail is
	// finished inline, in this frame; a big one gets a first paint and a worker.
	scan_all(s, &doc.pt, max(int) if doc.pt.length - s.at.pos <= SEARCH_SYNC_MAX else ls + SEARCH_FIRST_PAINT)
	if !intrinsics.atomic_load(&s.done) {
		if intrinsics.atomic_load(&s.fault) {
			intrinsics.atomic_store(&s.done, true)
		} else {
			search_go(doc, s)
		}
	}
}

// The match at `m`, which the view named, was replaced and nothing else: search again from
// its line on. What find_extend says of an append is as true here: every match below that
// line is still what it was. So the list keeps its rows, where a search from the top left it
// empty until it came back to them: 0.5 s in 50 MB. False: it has to start from the top.
@(private = "file")
find_search_from :: proc(doc: ^Document, m: int) -> bool {
	f, s := &doc.find, &doc.search
	if !f.active || f.hold.on || s.store == nil || f.view.st != s.store || s.lines || hide_on(doc) || find_text_bad(doc) {return false}
	if intrinsics.atomic_load(&s.fault) || intrinsics.atomic_load(&s.bad_pattern) || intrinsics.atomic_load(&s.truncated) {return false}
	was := &s.store.spec
	if was.regex != f.regex || was.case_sens != f.case_sens || was.whole_word != f.whole_word || string(was.query) != string(f.query[:]) {return false}
	if !was.regex {for b in was.query {if b == '\n' {return false}}}
	ls, exact := base.pt_line_start_cap(&doc.pt, m, STORE_SPAN)
	if !exact {return false}
	query := make([]u8, len(f.query))
	if len(query) != len(f.query) {return false}
	copy(query, f.query[:])
	search_stop(doc)
	s.query = query
	// `m` is in a piece, so one is taken away, and it gives the state (store_trim).
	s.at = store_trim(s.store, ls, {pos = ls, last_nl = ls - 1, prev = '\n' if ls > 0 else 0, last = -1})
	f.dirty, f.tail_owed, f.jumped, f.ended = false, false, true, false
	f.current, f.reselect, f.aim = -1, 0, 0
	doc.filter_gen += 1 // other rows, as after every new search (search_reset)
	last := f.last_current
	find_scan_on(doc, ls)
	find_merge(doc)
	if f.current < 0 {f.last_current = last} // the count says it until the step to the next match is made
	return true
}

// What the find bar keeps showing while a re-run it does not trust yet scans
// (find_rerun_held): the store of the search before, which Find.view goes on naming.
Find_Hold :: struct {
	on:         bool,
	store:      ^Match_Store,
	current_at: int, // offset of the match that was current, -1 = none
	top_line:   int, // the filter view's top row, as that row's line start; -1 = none
	top_back:   int, // ...and the Gap rows above the real row there (filter_top_ref)
}

@(private = "file")
find_hold_drop :: proc(f: ^Find) {
	if f.view.st == f.hold.store {f.view = {}}
	store_free(f.hold.store)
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
find_rerun_held :: proc(doc: ^Document, no_jump: bool) {
	find_recompute_core(doc, no_jump, true)
}

// A held re-run finished: publish it in place of the set the hold kept on
// screen.
@(private = "file")
find_hold_release :: proc(doc: ^Document) {
	f, s := &doc.find, &doc.search
	want, top_line, top_back := f.hold.current_at, f.hold.top_line, f.hold.top_back
	find_hold_drop(f)
	f.truncated = intrinsics.atomic_load(&s.truncated)
	f.view = store_view(s.store)
	n := f.view.n
	f.current = -1
	if want >= 0 {
		k := find_first_from(doc, want)
		if at, _, ok := find_match(doc, k); ok && at == want {f.current = k}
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
	if !find_merged(doc) {return}
	f.sel_recheck = false
	filter_sel_recheck(doc)
}

// Re-run the search on a document a reload just rebuilt, keeping what the user
// was looking at: no auto-jump, and the match that was current made current
// again if it is still there (by offset -- a new result set's indices mean
// nothing).
find_rerun_after_reload :: proc(doc: ^Document, current_at: int) {
	if !doc.find.active || !find_asks(doc) {return}
	find_recompute_core(doc, true)
	if current_at >= 0 {
		doc.find.reselect = current_at + 1
		find_merge(doc)
	}
}

// Stop the worker and free the results. Only on find close / doc close: an edit does
// not free what the view still shows.
search_release :: proc(doc: ^Document) {
	search_stop(doc)
	find_count_stop(doc) // the count-only twin reads the same view (doc_close)
	s := &doc.search
	find_hold_drop(&doc.find)
	store_free(s.store)
	s.store = nil
	doc.find.view = {}
}

// An edit invalidates every match offset. Stop the worker but defer the restart
// to the next frame, so a column edit costs one restart and not one for each row.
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
	store_free(s.store)
	s.store = nil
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
	s.at = {pos = 0, n = 0, last_nl = -1, nlines = 0, prev = 0, last = -1} // scan from the top again
	s.total = doc.pt.length
	s.regex = doc.find.regex
	s.case_sens = doc.find.case_sens
	s.whole_word = doc.find.whole_word
	s.hidden, s.lines = nil, false // find_recompute_core says what is hidden

	f := &doc.find
	find_hold_drop(f) // a restart supersedes a held re-run (find_recompute_core re-takes one if asked)
	f.view = {}
	f.truncated = false
	f.jumped = false
	f.dirty = false
	f.current = -1
	f.tail_owed = false // a restart scans the tail anyway
	f.reselect = 0
	f.aim, f.aim_reveal = 0, false // a new query is not the step that waited here
	f.aim_stop, f.aim_tabs, f.ended, f.hop = false, false, false, 0
	f.aim_cursor, f.aim_anchor = doc.cursor, doc.anchor
	doc.filter_top, doc.filter_top_off = 0, 0
	// Every restart makes the filter rows mean something new, so a filter
	// selection taken over the old ones is stale (filter_sel_live). The held
	// re-run puts the old generation back -- see find_recompute_core.
	doc.filter_gen += 1
}

// A query change invalidates the previous count; a buffer change (replace) does
// not. Deliberately not folded into find_recompute, which both call: keeping the
// last count across a replace is exactly what stops the flicker to zero.
find_query_changed :: proc(doc: ^Document) {
	// A regex that does not compile starts nothing: what is on screen stays, and the
	// field says why (find_text.odin).
	doc.find.bad = find_text_bad(doc)
	if doc.find.bad && len(doc.find.good.query) > 0 {return}
	doc.find.last_total = 0
	doc.find.last_current = -1
	find_recompute(doc)
}

//
// An edit made with the keyboard in the TEXT searches again and selects nothing: the
// jump to the nearest match would take the caret from under the person's hands, and
// the next letter would replace that match.
find_recompute :: proc(doc: ^Document) {
	find_recompute_core(doc, find_text_has_keys(doc))
}

// `no_jump`: start the new search with the auto-select already spent, so its
// first merge (below, in this very call) cannot move the selection. A reload's
// re-run needs that; a query the user is typing must not have it.
//
// `hold`: keep what is published on screen until this run completes (Find_Hold,
// find_rerun_held). Taken BEFORE search_reset, which frees and clears all of it.
@(private = "file")
find_recompute_core :: proc(doc: ^Document, no_jump: bool, hold := false) {
	// The search that runs is always of a text that compiles (find_text.odin).
	bad := find_text_bad(doc)
	doc.find.bad = bad
	if bad {find_good_swap(&doc.find)} else {find_good_keep(&doc.find)}
	defer if bad {find_good_swap(&doc.find)}
	h: Find_Hold
	cur, view, short := -1, doc.find.view, doc.find.truncated
	top, top_off := doc.filter_top, doc.filter_top_off
	if hold {
		f0 := &doc.find
		h.on = true
		h.current_at = -1
		if at, _, ok := find_current_match(doc); ok {
			cur = f0.current
			h.current_at = at
		}
		h.top_line, h.top_back, _ = filter_top_ref(doc) // a ROW index, through the row model (-1 = none)
		// The store on the screen moves aside, and search_reset below finds nothing of it
		// to free. It is the search's own, or the one that an earlier hold kept.
		h.store = view.st
		if f0.hold.store == h.store {f0.hold.store = nil}
		if doc.search.store == h.store {
			search_stop(doc)
			doc.search.store = nil
		}
	}
	gen, was := doc.filter_gen, doc.find
	hidden, hidden_ok := hide_set_ready(doc)
	search_reset(doc)
	hide_set_settle(doc, hold)
	// A held re-run is an append's, not a new query's: the rows it will publish
	// are the same rows plus new ones, so the filter selection survives it.
	// find_hold_release re-checks that the selection's ends are still listed
	// (filter_sel_recheck), as find_merge does after an extension's trim.
	if hold {doc.filter_gen = gen}
	f := &doc.find
	s := &doc.search
	if hold {
		doc.filter_top, doc.filter_top_off = top, top_off
		f.hold = h
		f.view = view
		f.current = cur
		f.truncated = short
		// A step that waits for its match goes on waiting: the text only got longer.
		f.aim, f.aim_at, f.aim_reveal, f.aim_stop, f.aim_tabs = was.aim, was.aim_at, was.aim_reveal, was.aim_stop, was.aim_tabs
		f.aim_cursor, f.aim_anchor = was.aim_cursor, was.aim_anchor
	}
	if no_jump {f.jumped = true}
	s.hidden, s.lines = hidden, hidden != nil && len(f.query) == 0
	if len(f.query) == 0 && !s.lines && hidden_ok {
		intrinsics.atomic_store(&s.done, true)
		return
	}
	s.query = make([]u8, len(f.query))
	copy(s.query, f.query[:])
	if hidden_ok {s.store = store_new(s.spec, s.total)} // without the set the hidden lines would show
	if s.store == nil || len(s.query) != len(f.query) {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.done, true)
		find_merge(doc)
		return
	}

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
			search_go(doc, s)
		}
	}
	find_merge(doc)
}

// --- count-only searches (Find in All Tabs, find_all.odin) ---------------------
//
// A tab that is not in front needs one number from the find bar's query: how many
// matches it holds. Not the matches themselves, not the filter list, not the caret jump -- so not doc.search. The SAME scan,
// though: scan_all over a pt_view on the same worker, holding a file source in
// the same 50 ms slices (search_worker), so a count cannot disagree with what the
// tab's own find bar will find when a step lands there. Owned by the Document,
// so doc_close, a reload and fault recovery stop it where they stop doc.search
// (search_release, find_invalidate).
//
// THE LIST OF ALL TABS (all_list.odin) needs the matches too. Then the count keeps a store,
// as doc.search does, and `view` is what of it shows. A log that grows is searched on from
// its old end (find_count_on), so its rows stay where they are.
Find_Count :: struct {
	s:      Search, // count-only: store == nil (emit)
	key:    u64, // find_all_key of the query it counts
	rev:    u64, // doc.revision it was started at
	length: int, // ...and doc.pt.length
	live:   bool, // `s` holds a count started for (key, rev, length)
	view:   Match_View, // the matches of `s.store`, for the main thread. Taken by find_count_look
	serial: u64, // another number for each count (all_peek)
	set:    ^base.Text_Set, // the texts whose lines are left out, its own copy; nil: none
	owed:   bool, // the file got longer since: search on when this scan has ended
}

// Does `c` describe this document now, for this query?
find_count_current :: proc(doc: ^Document, key: u64) -> bool {
	c := &doc.fcount
	return c.live && c.key == key && c.rev == doc.revision && (c.owed || c.length == doc.pt.length)
}

// What a tab in the background is searched for.
Count_Ask :: struct {
	query:                        []u8,
	regex, case_sens, whole_word: bool,
	keep:                         bool, // the matches too, not only their number
	hide:                         []string, // texts whose lines are left out
}

// Start counting `query` in `doc`. A buffer at or below SEARCH_SYNC_MAX is
// counted here, inline, exactly as find_recompute scans one; a larger one gets
// a worker and nothing inline (the count is not on screen until it is a number).
// Returns whether a worker was started. `spawn` false: no worker is free. What is left to
// count then waits for one (find_count_waiting, find_count_go).
find_count_start :: proc(doc: ^Document, key: u64, query: []u8, regex, case_sens, whole_word: bool, spawn := true) -> (worker: bool) {
	return find_count_ask(doc, key, {query = query, regex = regex, case_sens = case_sens, whole_word = whole_word}, spawn)
}

find_count_ask :: proc(doc: ^Document, key: u64, ask: Count_Ask, spawn := true) -> (worker: bool) {
	query := ask.query
	find_count_stop(doc)
	c := &doc.fcount
	@(static) serial: u64
	serial += 1
	c.serial = serial
	s := &c.s
	s^ = {}
	s.at = {pos = 0, n = 0, last_nl = -1, nlines = 0, prev = 0, last = -1}
	s.total = doc.pt.length
	s.regex, s.case_sens, s.whole_word = ask.regex, ask.case_sens, ask.whole_word
	s.query = make([]u8, len(query))
	copy(s.query, query)
	c.key, c.rev, c.length, c.live = key, doc.revision, doc.pt.length, true
	made := true
	if len(ask.hide) > 0 {c.set, made = base.text_set_make(ask.hide, !ask.case_sens)}
	s.hidden, s.lines = c.set, c.set != nil && len(query) == 0
	if made && ask.keep {
		s.store = store_new(s.spec, s.total)
		made = s.store != nil
	}
	if !made || len(s.query) != len(query) {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.done, true)
		return false
	}
	if doc.pt.length <= SEARCH_SYNC_MAX {
		defer c.view = store_view(s.store)
		scan_all(s, &doc.pt, max(int))
		// A fault ends it: nothing more is coming (find_recompute_core's rule). A
		// pattern that used up REGEX_WORK goes on in a worker.
		if intrinsics.atomic_load(&s.fault) {intrinsics.atomic_store(&s.done, true)}
		if intrinsics.atomic_load(&s.done) {return false}
	}
	if !spawn {return false}
	find_count_go(doc)
	return true
}

// A count that is for this document as it is now, and has no worker to finish it.
find_count_waiting :: proc(doc: ^Document) -> bool {
	c := &doc.fcount
	return c.live && c.s.th == nil && !intrinsics.atomic_load(&c.s.done)
}

// Start the worker of a count, from where the calling thread left it.
find_count_go :: proc(doc: ^Document) {
	s := &doc.fcount.s
	search_go(doc, s)
}

// Start the worker that goes on with `s`. With no memory for it the search ends here, and
// says that it is short.
@(private = "file")
search_go :: proc(doc: ^Document, s: ^Search) {
	ok: bool
	if s.view, ok = base.pt_view(&doc.pt); ok {
		s.fsrc = doc.fsrc
		s.th = thread.create_and_start_with_data(s, search_worker)
		if s.th != nil {return}
		base.pt_view_destroy(&s.view)
	}
	intrinsics.atomic_store(&s.truncated, true)
	intrinsics.atomic_store(&s.done, true)
}

// Take what its worker has published. Once per frame (find_all_tick).
find_count_look :: proc(doc: ^Document) {
	c := &doc.fcount
	if c.s.store != nil {c.view = store_view(c.s.store)}
}

// The file got longer (find_absorb_append, right after the revision moved). The matches that
// were found stay, and the scan goes on behind them. A count without its matches starts again.
@(private = "file")
find_count_append :: proc(doc: ^Document) {
	c := &doc.fcount
	if !c.live || c.s.store == nil || c.rev != doc.revision - 1 {
		find_count_stop(doc)
		return
	}
	c.rev, c.owed = doc.revision, true
}

// Search on over what the file got: find_extend, for a tab in the background. True: a worker
// does it. The scan before it has ended.
find_count_on :: proc(doc: ^Document) -> (worker: bool) {
	c := &doc.fcount
	s := &c.s
	find_count_reap(doc)
	again := intrinsics.atomic_load(&s.fault) || intrinsics.atomic_load(&s.bad_pattern) || intrinsics.atomic_load(&s.truncated)
	if !s.regex {for b in s.query {if b == '\n' {again = true}}} // such a match can lie over the old end
	if again {
		c.live = false // find_all_tick starts it from the top
		return false
	}
	c.owed = false
	ls := clamp(s.at.last_nl + 1, 0, doc.pt.length)
	s.at = store_trim(s.store, ls, {pos = ls, n = store_view(s.store).n, last_nl = ls - 1, nlines = s.at.nlines, prev = '\n' if ls > 0 else 0, last = -1})
	s.store.total, s.total, c.length = doc.pt.length, doc.pt.length, doc.pt.length
	c.view = store_view(s.store)
	intrinsics.atomic_store(&s.count, s.at.n)
	intrinsics.atomic_store(&s.scanned, s.at.pos)
	intrinsics.atomic_store(&s.done, false)
	intrinsics.atomic_store(&s.cancel, false)
	if doc.pt.length - s.at.pos <= SEARCH_SYNC_MAX {
		scan_all(s, &doc.pt, max(int))
		c.view = store_view(s.store)
		if intrinsics.atomic_load(&s.fault) {intrinsics.atomic_store(&s.done, true)}
		if intrinsics.atomic_load(&s.done) {return false}
	}
	search_go(doc, s)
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
	store_free(s.store)
	base.text_set_free(c.set) // after the store, whose spec names it
	s.store, s.hidden, c.set, c.view = nil, nil, nil, {}
	c.live, c.owed = false, false
}

// The count as published so far. `done` once the scan has ended.
find_count_read :: proc(doc: ^Document) -> (n: int, done: bool) {
	s := &doc.fcount.s
	done = intrinsics.atomic_load(&s.done)
	n = intrinsics.atomic_load(&s.count)
	return
}

// This tab's part of the search, its own or its count, ended at bytes that could not be
// read: its number is a floor, and no more is coming.
find_tab_unread :: proc(doc: ^Document, front: bool, key: u64) -> bool {
	if front {return search_faulted(doc)}
	return find_count_current(doc, key) && intrinsics.atomic_load(&doc.fcount.s.fault)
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
	scan_all(s, &s.view, max(int), worker = true)
	// A refused read ends the scan for good: nothing more is coming, and whoever waits
	// for a match must not wait on.
	if intrinsics.atomic_load(&s.fault) {intrinsics.atomic_store(&s.done, true)}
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
	if s.store == nil && !intrinsics.atomic_load(&s.truncated) {return}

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
	v := store_view(s.store)
	n := v.n
	f.truncated = intrinsics.atomic_load(&s.truncated)
	// Nothing new AND nothing owed. The auto-select below can be waiting on the
	// SCAN rather than on a result (see there), and the merge that finally makes
	// it eligible may carry no new matches at all — a single match above the
	// caret is published once and never again — so "no progress" is not on its
	// own a reason to return while the jump is still pending.
	if v == f.view && f.jumped && f.reselect == 0 && f.aim == 0 {return}
	f.view = v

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
	// And not until the answer is known (find_aimed): the match below the caret is
	// published, or the scan is done. Matches publish in the order of the text, so a
	// list that stops short of the caret says nothing about the match below it. Taking
	// the first of all then put the selection on a match ABOVE the caret, and the next
	// Replace Match wrote over one the user had stepped past. There is no time limit
	// on the wait: a caret that moves ends it, and until then nothing on screen moves.
	if f.aim != 0 || !f.jumped && !doc.filter {
		if doc.cursor != f.aim_cursor || doc.anchor != f.aim_anchor {
			f.aim, f.jumped = 0, true
		} else {
			dir, at := f.aim, f.aim_at
			if dir == 0 {dir, at = 1, min(doc.cursor, doc.anchor)}
			find_aim_try(doc, dir, at, scanned, done)
		}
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
		k := find_first_from(doc, want)
		if at, _, ok := find_match(doc, k); ok {
			if at == want {f.current = k}
			f.reselect = 0
		}
		if done {f.reselect = 0}
	}

	if n > 0 {
		f.last_total = n
		if f.current >= 0 || f.aim == 0 {f.last_current = f.current}
	}
}

// Which match a step comes to. dir > 0: the first at or after `at`, and past the last
// one the first of all. dir < 0: the last before `at`, and past the first one the last
// of all. `scanned` and `done` are the search's. Not ok: a match that is not published
// yet can be the answer. i = -1: there is no match at all.
find_aimed :: proc(doc: ^Document, dir, at, scanned: int, done: bool) -> (i: int, ok: bool) {
	n := find_total(doc)
	k := find_first_from(doc, at)
	if dir > 0 {
		if k < n {return k, true}
		return 0 if n > 0 else -1, done
	}
	if k > 0 && (k < n || scanned >= at) {return k - 1, true}
	return k - 1 if k > 0 else n - 1, done
}

// Select the match find_aimed names, now or as soon as it is published (find_merge).
//
// `stop`: it is not the person's step but what comes after a replace. It does not go
// round to the first match (find_ended), and in the filter the list keeps its place.
//
// `tabs`: past the last match comes the next tab (Find.hop), and not this tab's first one.
@(optimization_mode = "favor_size")
find_aim :: #force_no_inline proc(doc: ^Document, dir, at: int, reveal := false, stop := false, tabs := false) {
	f := &doc.find
	f.aim, f.aim_at, f.aim_reveal, f.aim_stop, f.aim_tabs, f.ended, f.hop = dir, at, reveal, stop, tabs, false, 0
	f.aim_cursor, f.aim_anchor = doc.cursor, doc.anchor
	// What is merged is all there is only if the scan is done and merged to its end.
	done := find_merged(doc) && !f.hold.on
	find_aim_try(doc, dir, at, 0, done)
}

@(private = "file")
find_aim_try :: proc(doc: ^Document, dir, at, scanned: int, done: bool) {
	f := &doc.find
	i, ok := find_aimed(doc, dir, at, scanned, done)
	if !ok {return}
	reveal := f.aim != 0 && f.aim_reveal
	stop := f.aim != 0 && f.aim_stop
	m, _, mok := find_match(doc, i)
	if stop && mok && m < at {i = -1} // find_aimed went round
	tabs := f.aim != 0 && f.aim_tabs && (!mok || (m < at) == (dir > 0))
	f.aim, f.jumped = 0, true
	if tabs {
		// This tab's edge, as find_all_step knows it.
		f.hop = dir
		f.current = -1 if !mok else find_total(doc) - 1 if dir > 0 else 0
		return
	}
	f.current = i
	f.ended = stop && i < 0
	if i < 0 {return}
	f.last_current = i
	cursor, anchor := doc.cursor, doc.anchor
	find_select_current(doc, stay = stop)
	// The main loop's ensure-visible otherwise skips the frame a tab switch happened
	// in: a small tab resolves a step between tabs inside that frame, and so does a
	// tab that the person comes back to when its search has ended meanwhile.
	if reveal || doc.cursor != cursor || doc.anchor != anchor {doc.fsel.reveal = true}
}

// The text was changed from Find, by a replace or by its undo: search again, and go on at
// the first match at or after `at`. In the filter the list goes back to the place that
// filter_return holds, or, when its line is gone, to the line after it. `at` < 0: no
// match becomes the current one. `one`: where the only match that changed was, or -1.
@(optimization_mode = "favor_size")
find_search_again :: proc(doc: ^Document, at: int, one := -1) {
	if one < 0 || !find_search_from(doc, one) {find_recompute_core(doc, true)}
	if doc.filter {filter_return_apply(doc)}
	if at >= 0 {find_aim(doc, 1, at, stop = true)}
}

// The filter went on or off, and texts are hidden: they belong to the filter, so the search is
// another one now. The current match stays the current one.
@(private = "file")
hide_switched :: proc(doc: ^Document) {
	if len(doc.find.hide.texts) == 0 || !doc.find.active {return}
	at, _, ok := find_current_match(doc)
	find_recompute_core(doc, true)
	if !ok {return}
	doc.find.reselect = at + 1
	find_merge(doc)
}

// The hidden texts changed: search again, and keep the list where it is.
//
// `line`, at the height `y` of the window, is the line that must not move: what the person
// points at. When it is hidden now, the next one that shows comes there. By default it is the
// first line of the list, which moves too when the bar gets another height.
hide_changed :: proc(doc: ^Document, line := -1, y: f32 = 0) {
	doc.find.hide.stale = true
	if !doc.find.active {return}
	line, y, back, list := line, y, 0, doc.fsel.focus
	if line < 0 {
		line, back, _ = filter_top_ref(doc)
		y = hide_row_y(back)
	}
	at, _, ok := find_current_match(doc)
	find_recompute_core(doc, true)
	if ok {
		doc.find.reselect = at + 1
		find_merge(doc)
	}
	hide_place(doc, line, back, y)
	if list {_ = filter_focus_list(doc)} // the list keeps the keyboard
}

// The top of row `k` of the screen, as it is now. 0: there is no window.
hide_row_y :: proc(k: int) -> f32 {
	rc := active_render_ctx
	return row_rect_y(rc.px, k) if rc != nil && rc.px > 0 else 0
}

// Put `line` at the height `y`, at once or when the search has come to it. `y` 0: at the top,
// under `back` rows that stand for lines.
hide_place :: proc(doc: ^Document, line, back: int, y: f32) {
	if !doc.filter || line < 0 {return}
	doc.filter_return = {valid = true, key = filter_key(doc), top_line = line, top_back = back if y <= 0 else 0, anchor = -1, caret = -1, cur = -1, gen = doc.filter_gen, rev = doc.revision, focus = doc.fsel.focus, next = true, y = y}
	filter_return_apply(doc)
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
	return doc.find.bad || (doc.find.regex && len(doc.find.query) > 0 && intrinsics.atomic_load(&doc.search.bad_pattern))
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
	f := &doc.find
	return !f.active || (find_merged(doc) && !f.dirty && !f.tail_owed && !f.hold.on)
}

// The scan has ended, and all it published is in the view. `done` is read first, so what
// is read after it is final.
find_merged :: proc(doc: ^Document) -> bool {
	s := &doc.search
	return intrinsics.atomic_load(&s.done) && (s.store == nil || doc.find.view.st == s.store && doc.find.view.np == intrinsics.atomic_load(&s.store.np))
}

// --- the scan itself (shared by the inline and worker paths) ---

// Scan `pt` for s.query from s.at, publishing after each block, and stop once
// `upto` bytes of the buffer have been covered — `max(int)` for "all of it".
// Tracks the most recent newline as it goes so every match carries its line
// start; that costs nothing here (the bytes are already in hand) and saves the
// main thread an unbounded backward scan per match at merge time.
//
// `worker`: this is the search's own thread, so REGEX_WORK does not bound it.
//
// `done` is set only when the buffer really ran out, never when the budget did:
// find_recompute reads it to decide whether a worker is still needed, and
// find_wait spins on it.
@(optimization_mode = "favor_size")
@(private = "file")
scan_all :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int, worker := false) {
	if s.lines {
		scan_lines(s, pt, upto)
		return
	}
	if pt.length == 0 || len(s.query) == 0 {
		intrinsics.atomic_store(&s.done, true)
		return
	}
	s.look = {ls = -1, sure = -1}
	defer {
		delete(s.look.buf)
		s.look = {}
	}
	// The calling thread reads no line that is longer than it may scan at once.
	s.look.max = max(int) if worker || pt.length <= SEARCH_SYNC_MAX else SEARCH_SYNC_MAX
	if s.again != nil {s.look.ls, s.look.shown, s.look.sure = s.at.last_nl + 1, true, upto - 1}
	if s.regex {
		scan_regex(s, pt, upto, max(int) if worker else REGEX_WORK)
	} else {
		scan_literal(s, pt, upto)
	}
}

// --- hidden lines: what the filter's hidden texts do to a scan -----------------------------

Look :: enum {
	Shown,
	Hidden, // the line holds one of the texts
	Later, // it is longer than the calling thread may read
	Stop, // canceled, or it could not be read
}

// The line in hand. Its matches come one after the other, and one answer is for them all.
Line_Look :: struct {
	ls:    int, // where it starts, -1 at first
	shown: bool,
	sure:  int, // a line that comes to this place is shown: it holds the last match of the piece that is searched again. -1: none
	max:   int, // bytes that may be read for one line
	buf:   []u8,
}

LINE_LOOK_BLOCK :: 64 << 10

// Is the line at `ls` one that shows? `win`: what the scan has in hand, from `win_at` on. A
// line that lies in it is not read again, and a line without a match is not looked at.
@(private = "file")
line_look :: proc(s: ^Search, pt: ^base.Piece_Table, ls: int, win: []u8, win_at: int) -> Look {
	l := &s.look
	if l.ls == ls {return .Shown if l.shown else .Hidden}
	state: i32
	shown := true
	look: for p := ls; p < pt.length; {
		if l.sure >= 0 && p > l.sure {break}
		if p - ls > l.max {return .Later}
		b: []u8
		if p >= win_at && p < win_at + len(win) {
			b = win[p - win_at:]
		} else {
			if intrinsics.atomic_load(&s.cancel) {return .Stop}
			if l.buf == nil {l.buf = make([]u8, LINE_LOOK_BLOCK)}
			n := base.pt_read(pt, p, l.buf)
			if pt.fault || n == 0 {
				pt.fault = false
				intrinsics.atomic_store(&s.fault, true)
				return .Stop
			}
			b = l.buf[:n]
		}
		if l.sure >= 0 {b = b[:min(len(b), l.sure - p + 1)]}
		_, why := base.text_set_read(s.hidden, &state, b)
		switch why {
		case base.TEXT_SET_HIT:
			shown = false
			break look
		case base.TEXT_SET_END:
			break look
		}
		p += len(b)
	}
	l.ls, l.shown = ls, shown
	return .Shown if shown else .Hidden
}

// The same for a match of `n` bytes at `m`, in the line at `ls`. One with line breaks in it is
// in more lines than one, and it is out when any of them is hidden: a replace of it would
// change that line, or join another one to it.
@(private = "file")
match_look :: proc(s: ^Search, pt: ^base.Piece_Table, ls, m, n: int, win: []u8, win_at: int) -> Look {
	r := line_look(s, pt, ls, win, win_at)
	for i := m; i < m + n && r == .Shown; i += 1 {
		if win[i - win_at] == '\n' {r = line_look(s, pt, i + 1, win, win_at)}
	}
	return r
}

// Nothing is searched for: every line that is not hidden is listed, the empty last one too --
// but not when it would be the only one: then all that the text has is hidden.
// It stops at the start of a line only.
@(private = "file")
scan_lines :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int) {
	L := pt.length
	last := upto - 1 if s.again != nil else -1 // the last line of a piece: it shows, and is not read
	buf := make([]u8, SEARCH_BLOCK if s.again == nil else STORE_SPAN)
	defer delete(buf)
	if len(buf) == 0 {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.done, true)
		return
	}
	at := s.at // at.pos is where the line in hand starts
	at.last = -1
	defer s.at = at
	state: i32
	hidden := false
	swept := at.pos
	line_ends :: proc(s: ^Search, pt: ^base.Piece_Table, at: ^Scan_State, hidden: bool) -> bool {
		if hidden {return true}
		if !emit(s, pt, at^, 0, at.pos, at.nlines + 1) {return false}
		at.n += 1
		return true
	}
	pos := at.pos
	for {
		if at.pos == last {
			_ = line_ends(s, pt, &at, false)
			return
		}
		if intrinsics.atomic_load(&s.cancel) {return}
		if pos >= L {
			if at.n == 0 && at.pos == L && L > 0 {hidden = true}
			if !line_ends(s, pt, &at, hidden) {return}
			intrinsics.atomic_add(&s.swept, L - swept)
			if publish(s, at.n, L) {intrinsics.atomic_store(&s.done, true)}
			return
		}
		if pos >= upto {return}
		got := base.pt_read(pt, pos, buf[:min(len(buf), L - pos, upto - pos)])
		if pt.fault || got == 0 {
			pt.fault = false
			intrinsics.atomic_store(&s.fault, true)
			return
		}
		for k := 0; k < got; {
			if hidden { // nothing more is asked of this line but its end
				for k < got && buf[k] != '\n' {k += 1}
				if k == got {break}
			} else {
				i, why := base.text_set_read(s.hidden, &state, buf[k:got])
				k += i
				if why == 0 {break}
				if why == base.TEXT_SET_HIT {
					hidden = true
					k += 1
					continue
				}
			}
			if !line_ends(s, pt, &at, hidden) {return}
			at.last_nl = pos + k
			at.pos = at.last_nl + 1
			at.nlines += 1
			state, hidden = 0, false
			k += 1
			if at.pos == last {
				_ = line_ends(s, pt, &at, false)
				return
			}
		}
		pos += got
		intrinsics.atomic_add(&s.swept, at.pos - swept)
		swept = at.pos
		if !publish(s, at.n, at.pos) {return}
	}
}

// Record the match at `at.pos`: `at` is the state from which the scan finds it as the next
// one. `find` and `work` are what it cost a regex (store_put). False: stop here.
@(private = "file")
emit :: proc(s: ^Search, pt: ^base.Piece_Table, at: Scan_State, length, line_start, line_no: int, find := 0, work := 0) -> bool {
	a, st := s.again, s.store
	if a == nil && st == nil {return true} // a COUNT-ONLY search (Find_Count) publishes `count` and nothing else
	gone := 0
	if s.hidden != nil && !s.lines {
		prev, first, new_line := st.line if st != nil else {}, st != nil && st.lines == 0, st != nil && line_start != st.line.ls
		if a != nil {prev, first, new_line = store_slot_line(a.slot, a.line, a.line0, line_start)}
		if first || new_line {
			gone = near_gone(pt, s.hidden, prev, first, line_start, line_no)
			if pt.fault { // the file changed
				if a == nil {
					pt.fault = false
					intrinsics.atomic_store(&s.fault, true)
				}
				return false
			}
		}
	}
	if a != nil {return store_slot_add(a.slot, a.line, a.line0, a.want, at.pos, length, line_start, line_no, gone)}
	if store_put(st, at, length, line_start, line_no, find, work, gone) {return true}
	intrinsics.atomic_store(&s.truncated, true)
	intrinsics.atomic_store(&s.count, store_view(st).n)
	intrinsics.atomic_store(&s.done, true)
	return false
}

// Publish what was found so far: the matches, their number, and how far the scan has come,
// in this order (find_merge).
@(private = "file")
publish :: proc(s: ^Search, n, scanned: int) -> bool {
	if s.again != nil {return true}
	if s.store != nil && !store_flush(s.store) {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.count, store_view(s.store).n)
		intrinsics.atomic_store(&s.done, true)
		return false
	}
	intrinsics.atomic_store(&s.count, n)
	intrinsics.atomic_store(&s.scanned, scanned)
	return true
}

// A piece of a store that is searched again.
Scan_Again :: struct {
	slot:  ^Store_Slot,
	want:  int,
	line:  Store_Line, // the last line with a match before the piece
	line0: int,
}

// Find the `want` matches again that the scan found from the state `at` on, the last one at
// `last`, and put them in `slot`. The caller compares their number: a text that changed
// since then can give another one.
scan_again :: proc(spec: ^Scan_Spec, pt: ^base.Piece_Table, at: Scan_State, last, want: int, slot: ^Store_Slot, line: Store_Line, line0: int) {
	a := Scan_Again{slot, want, line, line0}
	s := Search{at = at, spec = spec^, again = &a, total = pt.length}
	scan_all(&s, pt, last + 1, worker = true)
}

@(private = "file")
scan_literal :: proc(s: ^Search, pt: ^base.Piece_Table, upto: int) {
	q := s.query
	L := pt.length
	text, text_ok := base.fold_text_make(q, !s.case_sens)
	defer base.fold_text_free(&text)
	// A stray byte at an end of the query can be a part of a good character in the text:
	// 0x94 is the last byte of a dash. Then both ends of a hit must be between two
	// characters, or Replace breaks every dash. A query of whole characters cuts none.
	edges := base.char_at(q).bad || base.char_at(q[len(q) - base.char_before(q):]).bad

	// Overlap by the longest match, so that one spanning a block boundary is still found
	// AND whole-word can still judge it. One less is enough to FIND the last candidate
	// in a block (it ends on the block's final overlapped byte) but leaves the byte
	// AFTER it unread, and `after` defaulting to 0 reads as a word boundary -- so
	// `cat` inside `cats` was accepted as a whole word at every block edge.
	most := text.most
	buf := make([]u8, max(0, min(SEARCH_BLOCK, upto - s.at.pos)) + most)
	defer delete(buf)
	if !text_ok || len(buf) == 0 {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.done, true)
		return
	}

	// Resume where the last pass stopped. nlines counts newlines passed, so the
	// 1-based line number of a match is nlines+1. Counted here because the scan
	// is already walking every byte — deriving it later would mean re-scanning
	// the file per match.
	n, last_nl, nlines := s.at.n, s.at.last_nl, s.at.nlines
	prev := s.at.prev
	pos := s.at.pos
	halted := false // cancel / fault / no memory: nothing more to publish here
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
		got := base.pt_read(pt, pos, buf[:min(bs + most, L - pos)])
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
		limit := min(bs, got)
		for k := 0; k < limit; k += 1 {
			b := buf[k]
			if !text.first[b] {
				if b == '\n' {
					last_nl = pos + k
					nlines += 1
				}
				continue
			}
			mlen := base.fold_match(&text, buf[k:got])
			hit := mlen >= 0
			if hit && edges && (base.pt_char_floor(pt, pos + k) != pos + k || base.pt_char_floor(pt, pos + k + mlen) != pos + k + mlen) {hit = false}
			// Whole word: neither side may be a word character. The byte BEFORE
			// the match is buf[k-1] within this block, or the carried `prev` at
			// the block's first byte. The byte after is inside the forward
			// overlap; past what was read counts as a boundary, which is right
			// at end-of-file.
			if hit && s.whole_word {
				before := prev if k == 0 else buf[k - 1]
				after: u8 = 0
				if k + mlen < got {after = buf[k + mlen]}
				if is_word_byte(before) || is_word_byte(after) {hit = false}
			}
			// Check before updating last_nl: a match starting on a '\n' belongs
			// to the line that newline terminates, not the one it begins.
			if hit && s.hidden != nil {
				switch match_look(s, pt, last_nl + 1, pos + k, mlen, buf[:got], pos) {
				case .Shown:
				case .Hidden:
					hit = false
				case .Later: // a worker goes on from this match
					if k > 0 {prev = buf[k - 1]}
					intrinsics.atomic_add(&s.swept, k)
					pos += k
					break scan
				case .Stop:
					halted = true
					break scan
				}
			}
			if hit {
				// (The byte before a match only matters where whole words are asked for,
				// and there it is none of a word: 0 says the same.)
				if !emit(s, pt, {pos + k, n, last_nl, nlines, 0, -1}, mlen, last_nl + 1, nlines + 1) {
					halted = true // emit published count/done/truncated itself
					break scan
				}
				n += 1
			}
			if b == '\n' {
				last_nl = pos + k
				nlines += 1
			}
		}
		// Carry the last byte this block covered, for the next block's k == 0.
		if bs > 0 && bs - 1 < got {prev = buf[bs - 1]}
		was := pos
		pos += bs
		intrinsics.atomic_add(&s.swept, min(pos, L) - was) // see Search.swept
		if !publish(s, n, min(pos, L)) {
			halted = true
			break scan
		}
	}
	s.at = {pos = pos, n = n, last_nl = last_nl, nlines = nlines, prev = prev, last = -1}
	if halted {return}
	intrinsics.atomic_store(&s.count, n)
	if ended || pos >= L {
		intrinsics.atomic_store(&s.scanned, L)
		intrinsics.atomic_store(&s.done, true)
	} else {
		intrinsics.atomic_store(&s.scanned, pos) // budget spent; a worker resumes
	}
}

when NEWTPAD_TESTS {
	// Added to each regex match's start and end before the scan's check that they are
	// between two characters, so a test can offer it an edge that the machine never gives.
	regex_edge_skew: [2]int
	// The searches of a regex scan, so a test can hold them against the text's length.
	regex_search_count: int
}

// Search the document for s.query's pattern from s.at on, line by line. `^` and `$` are
// the ends of a line's text (no '\n', no '\r' before it), and no match goes past it.
// find_subst_one asks the same machine for a match's groups, so find, filter and replace
// see one answer.
//
// The scan can stop anywhere: s.at.pos is where the next search has to start, in the
// middle of a line too, and every match before it is published.
@(private = "file")
scan_regex :: proc(s: ^Search, pt: ^base.Piece_Table, upto, work_max: int) {
	L := pt.length
	// One private arena, for the pattern and the machine: a scan takes nothing after
	// they are made. Not context.temp_allocator, because the inline path runs on the
	// main thread, where temp holds other live allocations for the frame.
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)

	no_memory :: proc(s: ^Search) {
		intrinsics.atomic_store(&s.truncated, true)
		intrinsics.atomic_store(&s.done, true)
	}
	pat, bad := pattern_compile(s.query, s.case_sens, mem.dynamic_arena_allocator(&arena))
	if bad.kind == .No_Memory {
		no_memory(s)
		return
	}
	if bad.kind != .None {
		// Say so, rather than reporting "no matches" for a pattern that never
		// compiled. Those two look identical from the find bar and mean
		// completely different things: one is "your search found nothing",
		// the other is "your search is not a search yet".
		intrinsics.atomic_store(&s.bad_pattern, true)
		intrinsics.atomic_store(&s.scanned, L)
		intrinsics.atomic_store(&s.done, true) // no matches, and none are coming
		return
	}
	m, made := machine_make(&pat, pt, min(SEARCH_BLOCK if s.again == nil else STORE_SPAN, L + 1), false, mem.dynamic_arena_allocator(&arena))
	if !made {
		no_memory(s)
		return
	}
	m.cancel = &s.cancel
	m.work_max = work_max
	defer if work_max != max(int) {s.cost = m.work}

	at := s.at
	// Everything before `at.pos` is final: publish it.
	show :: proc(s: ^Search, at: Scan_State, shown: ^int) -> bool {
		intrinsics.atomic_add(&s.swept, at.pos - shown^) // see Search.swept
		shown^ = at.pos
		return publish(s, at.n, at.pos)
	}
	// The line whose text ends at `end` is done. False at the end of the document.
	next_line :: proc(m: ^Machine, at: ^Scan_State, end: int) -> bool {
		if end >= m.text.pt.length {
			at.pos = end
			return false
		}
		at.last_nl = end if window_byte(&m.text, end) == '\n' else end + 1 // past a "\r\n"'s '\r'
		at.nlines += 1
		at.pos = at.last_nl + 1
		at.last = -1
		return true
	}
	shown, shown_work := at.pos, 0
	more := true
	scan: for more && at.pos < upto {
		line, work := at.last_nl + 1, m.work
		found := machine_find(&m, line, at.pos, min(upto, shown + SEARCH_BLOCK) if upto - shown > SEARCH_BLOCK else upto)
		when NEWTPAD_TESTS {regex_search_count += 1}
		switch found {
		case .Stopped:
			at.pos = m.resume
			if m.stop != .Until {break scan}
		case .None:
			more = next_line(&m, &at, m.end)
		case .Match:
			a, b := m.best[0], m.best[1]
			// Go on from the match's END. After an empty match, from one whole character
			// further, so every search starts later than the one before it and a line of
			// k characters takes at most k + 1 of them.
			_, n := window_rune(&m.text, b)
			// An empty match where the match before it ended is not a match, as in Go
			// and sed: `.*` is one match a line, and not one more at the line's end.
			if a != b || a != at.last {
				ms, me := a, b
				when NEWTPAD_TESTS {ms, me = ms + regex_edge_skew[0], me + regex_edge_skew[1]}
				// Never publish a match that cuts a character: Replace would write the
				// other half into the file, and nothing would say so. The machine takes
				// whole characters, so this is never true; it is here because the damage
				// is silent.
				ok := !window_inside_rune(&m.text, ms) && !window_inside_rune(&m.text, me)
				// Whole word, applied to the regex path as a post-filter rather than by
				// wrapping the pattern in \b: the user's pattern is their own, and splicing
				// anchors into it changes what alternation and anchoring mean ("a|b" becomes
				// "\ba|b\b", which is not what anyone typed). Filtering the RESULT asks the
				// same question the literal path asks, with the same is_word_byte, so both
				// modes agree by construction.
				if ok && s.whole_word {
					ok = !is_word_byte(window_byte(&m.text, ms - 1)) && !is_word_byte(window_byte(&m.text, me))
				}
				if ok && s.hidden != nil {
					switch line_look(s, pt, line, m.text.buf[:m.text.hi - m.text.lo], m.text.lo) {
					case .Shown:
					case .Hidden:
						ok = false
					case .Later: // a worker finds this match again
						at.pos = a
						break scan
					case .Stop:
						if intrinsics.atomic_load(&s.fault) {
							s.at = at
							return
						}
						m.stop = .Cancel
						break scan
					}
				}
				if ok {
					if !emit(s, pt, {ms, at.n, at.last_nl, at.nlines, 0, at.last}, me - ms, line, at.nlines + 1, m.work - work, m.work) {return} // emit published count/done/truncated itself
					at.n += 1
				}
			}
			at.last = b
			switch {
			case n == 0:
				more = next_line(&m, &at, b) // nothing is left in the line but an empty match
			case a == b:
				at.pos = b + n
			case:
				at.pos = b
			}
			if m.text.fault {
				m.stop = .Fault
				break scan
			}
		}
		if at.pos - shown >= SEARCH_BLOCK || m.work - shown_work >= REGEX_PUBLISH_WORK {
			if !show(s, at, &shown) {return}
			shown_work = m.work
		}
	}
	s.at = at
	if m.stop == .Cancel {return}
	if m.text.fault {
		pt.fault = false
		intrinsics.atomic_store(&s.fault, true)
		return
	}
	if !show(s, at, &shown) {return}
	if !more {intrinsics.atomic_store(&s.done, true)}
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
// How the captures are recovered, and why not by storing them: the store keeps
// matches with no capture data, and adding some would cost memory for every
// match of EVERY search whether or not a replacement ever reads one. Instead the machine goes over each match again at replace time
// (machine_groups), and only when the replacement actually references a group —
// find_subst_wanted decides that once, before the loop, so a plain replacement
// takes the byte-for-byte path it took before any of this existed.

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
// token grammar on its own, separately from the machine that produces those
// positions. Hand-written positions also express an UNSET MIDDLE group directly.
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

// A compiled pattern and its machine, held across one replace operation.
//
// A private arena rather than context.temp_allocator because this runs on the
// main thread, where temp holds other live allocations for the frame.
Subst :: struct {
	live:    bool, // the arena is initialized (find_subst_end is safe on a zero value)
	ok:      bool, // the pattern compiled; false means fall back to a literal splice
	arena:   mem.Dynamic_Arena, // owns all of the below
	re:      Pattern,
	m:       Machine,
	quick:   bool, // for a picture: nobody asks whether Esc was pressed
	src:     [dynamic]u8, // the text of the match in hand
	pos:     [][2]int, // its groups in `src`
	// Capture groups the pattern declares, NOT counting the whole match. This is what
	// find_subst_expand needs to tell `$2` against a two-group pattern (a group that
	// exists and happens not to have captured -> empty) from `$5` against the same
	// pattern (no such group -> the characters `$5`, literally, which is what .NET and
	// ECMA-262 both specify).
	ngroups: int,
}

// `query` must be search.query — the pattern the published matches were found
// with, not whatever is in the find bar now.
find_subst_begin :: proc(sub: ^Subst, query: []u8, case_sens: bool) {
	mem.dynamic_arena_init(&sub.arena)
	sub.live = true
	a := mem.dynamic_arena_allocator(&sub.arena)
	re, bad := pattern_compile(query, case_sens, a) // as the scan does
	if bad.kind != .None {return} // cannot happen with matches published; falls back to literal
	sub.re = re
	sub.ngroups = re.groups
	sub.src = make([dynamic]u8, a)
	sub.pos = make([][2]int, sub.ngroups + 1, a)
	sub.ok = true
}

find_subst_end :: proc(sub: ^Subst) {
	if !sub.live {return}
	mem.dynamic_arena_destroy(&sub.arena)
	sub^ = {}
}

// A replace works on the thread that draws, and one match of many MB can take it seconds:
// `(.{1,300})+` with `$1` took 13 s on a line of 5 MB. Esc stops it, and nothing is changed.
// Not in the first moment: an Esc right behind the press is meant for the card.
@(private = "file")
g_replace_look: time.Tick
@(private = "file")
g_replace_stopped: bool
when NEWTPAD_TESTS {
	g_test_replace_stop: bool // replacemanytest: Esc waits
}

@(private = "file")
replace_stop_begin :: proc() {
	g_replace_stopped = false
	g_replace_look = time.tick_add(base.tick(), 250 * time.Millisecond)
}

replace_stop_asked :: proc() -> bool {
	when NEWTPAD_TESTS {if g_test_replace_stop {g_replace_stopped = true}}
	now := base.tick()
	if !g_replace_stopped && time.tick_diff(g_replace_look, now) >= 0 {
		g_replace_look = time.tick_add(now, 50 * time.Millisecond)
		g_replace_stopped = plat.window_esc_take()
	}
	return g_replace_stopped
}

// Expand `repl` for the match at [m, m+mlen) of `pt`, appending to `out`. `pt` must not
// change between two calls with the same `sub`: its machine reads through a window.
//
// The groups come from the machine that found the match, on the same text: the document,
// with the real line and the real characters around the match, and not a copy of a part
// of it. So `^`, `$`, `\b` and `\B` answer as they did in the scan, and the groups are
// that match's (machine_groups).
//
// If the machine does not find the match, its text stays as it is: empty groups in its
// place would delete it. That can only be a document that is not the one that was
// searched, or a read that was refused, and then nothing is replaced at all
// (subst_fault_end).
find_subst_one :: proc(sub: ^Subst, pt: ^base.Piece_Table, m, mlen: int, repl: []u8, out: ^[dynamic]u8) {
	if !sub.ok { 	// no pattern to match again: a literal splice, as the callers do
		append(out, ..repl)
		return
	}
	if sub.m.p == nil {
		made: bool
		if sub.m, made = machine_make(&sub.re, pt, SUBST_WINDOW, true, mem.dynamic_arena_allocator(&sub.arena)); !made {
			sub.ok = false // the callers ask for a refusal before they write (edit_mem_failed)
			return
		}
		if !sub.quick {sub.m.ask = replace_stop_asked}
	}
	resize(&sub.src, mlen)
	resize(&sub.src, base.pt_read(pt, m, sub.src[:]))
	line_start := m == 0 || window_byte(&sub.m.text, m - 1) == '\n'
	if len(sub.src) != mlen || !machine_groups(&sub.m, m, m + mlen, line_start) {
		append(out, ..sub.src[:])
		return
	}
	for &p, g in sub.pos {
		a, b := sub.m.best[2 * g], sub.m.best[2 * g + 1]
		p = {a - m, b - m} if a >= 0 && b >= a else {-1, -1}
	}
	find_subst_expand(repl, sub.src[:], sub.pos, out)
}

@(private = "file")
SUBST_WINDOW :: 64 << 10

// --- navigation & replace ---

// `stay`: in the filter, leave the list where it is and only ask for the line to be
// brought on the screen (the frame's ensure-visible).
@(private = "file")
@(optimization_mode = "favor_size")
find_select_current :: proc(doc: ^Document, stay := false) {
	f := &doc.find
	m, n, mok := find_current_match(doc)
	if !mok {return}
	// While the filter's list is up, the text's caret is hidden and stays where the
	// person left it: that is where the text is when the filter ends (filter_end). The
	// step selects in the list below.
	if !filter_list_owns(doc) {
		doc_run_end(doc) // the caret goes somewhere else: what is typed after it is another undo step
		doc.anchor = m // select the match: highlights it + scrolls it into view
		doc.cursor = m + n
	}
	// Bypasses set_cursor -- jumping to a find match must drop a stale
	// rectangle the same way a plain caret move does.
	if block_active(doc) {block_clear(doc)}
	if doc.filter { // keep the current match's line in the filtered view
		// By binary search over the row model. This used to take an
		// UNCAPPED pt_line_start of the match -- a backward scan of a whole
		// multi-GB single line on the main thread -- and then walk the list
		// linearly to find it. The match's own line is listed by construction,
		// so the floor row IS its row; no line start needs computing at all.
		if ri, ok := filter_row_of(doc, m); ok {
			// Clamp so the screen stays full. Scrolling to the match's index
			// directly meant a match near the end left the view showing the
			// last two or three lines with empty rows beneath.
			if stay {
				doc.fsel.reveal = true
			} else {
				doc.filter_top = clamp(ri, 0, doc_filter_max_top(doc, doc.view_rows))
				doc.filter_top_off = 0
			}
			// Stepping matches in the filter view selects the match in the LIST
			// too, focus unchanged, so Ctrl+C or Enter-to-jump after
			// F3/Enter acts on what is highlighted there.
			focus := doc.fsel.focus
			filter_sel_set(doc, m, false)
			filter_sel_set(doc, m + n, true)
			doc.fsel.focus = focus
		}
	}
}

// The end of the published list is the end of the matches only when the scan is done.
// So a step past it waits for the next match (find_aim) and does not turn round to the
// first one: that one is above the user, and Replace Match would write over it.
//
// `tabs`: Find in All Tabs is on (find_aim).
find_next :: proc(doc: ^Document, tabs := false) {
	f := &doc.find
	stale := f.dirty
	find_merge(doc) // what is published by now
	if stale {return} // an edit landed: the search began again, and selects the match after the caret itself
	f.ended = false
	if f.current >= 0 && f.current + 1 < find_total(doc) {
		f.aim = 0
		f.current += 1
		find_select_current(doc)
		return
	}
	at := find_from(doc)
	if m, _, ok := find_current_match(doc); ok {at = m + 1}
	find_aim(doc, 1, at, tabs = tabs)
}

find_prev :: proc(doc: ^Document, tabs := false) {
	f := &doc.find
	stale := f.dirty
	find_merge(doc)
	if stale {return}
	f.ended = false
	if f.current > 0 && f.current <= find_total(doc) {
		f.aim = 0
		f.current -= 1
		find_select_current(doc)
		return
	}
	find_aim(doc, -1, find_from(doc) if f.current < 0 else 0, tabs = tabs)
}

// Where a step starts when no match is the current one: at the caret that the view
// shows; in a list without one, at its first row.
@(private = "file")
find_from :: proc(doc: ^Document) -> int {
	if doc.filter && !filter_sel_live(doc) {return 0}
	lo, _ := doc_view_sel_range(doc)
	return lo
}

// Replace the current match with the replace text, then go on to the next one below it.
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
@(optimization_mode = "favor_size")
find_replace_current :: proc(doc: ^Document) -> (faulted: bool) {
	if block_active(doc) {block_clear(doc)}
	f := &doc.find
	if f.current < 0 {find_merge(doc)} // the last press's next match can be published by now
	m, n, mok := find_current_match(doc)
	if !mok {return}
	// BEFORE the edit, not inside doc_replace_sel's wake: doc_replace_sel ends in
	// find_invalidate -> search_stop, which frees search.query -- the pattern the
	// expansion has to be re-matched with.
	had := subst_fault_begin(doc)
	replace_stop_begin()
	rep: []u8
	{
		// An expansion that ran out of memory is short (editmem.odin).
		context.allocator, context.temp_allocator = edit_mem_begin()
		rep = find_replacement_for(doc, m, n)
		if edit_mem_failed(doc) || g_replace_stopped {
			subst_fault_end(doc, had)
			return false
		}
	}
	if subst_fault_end(doc, had) {return true}
	at := m + len(rep)
	if n > 0 || len(rep) > 0 {
		p := find_replace_begin(doc, m)
		// A batch of one, begun before the caret goes to the match: the step in the text's
		// history then remembers where the caret was.
		doc_batch_begin(doc, .Replace)
		doc.anchor = m
		doc.cursor = m + n
		doc_replace_sel(doc, rep) // handles an empty replacement as a delete
		done := doc_batch_end(doc, 1)
		if done {find_replace_moved(&p, m, n, len(rep))}
		find_replace_end(doc, &p)
		if !done {
			// No memory: the text is as it was, and this match is still the next one.
			find_search_again(doc, m)
			return false
		}
	}
	// On from the end of what was written, so that text is not searched again. A match
	// of no length is still there, right behind it (`$`): one further, as Replace All
	// steps over it (find_keep).
	find_search_again(doc, at + (1 if n == 0 else 0), m)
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

// Does Replace All replace this match? Only the leftmost ones that do not overlap, in
// the order in which Next steps through them, so it and pressing Replace again and again
// make the same text.
//
// The literal scanner steps one byte at a time, so it publishes overlapping hits: "aa" over
// "aaaa" is three matches (0, 1, 2) covering four bytes, and three replacements cannot fit
// in them.
//
// `next` is where the text that is not replaced yet begins; 0 at first. It goes past a
// match of no length, which a regex can publish, by one: without it two of them at one
// offset would put the replacement there twice.
find_keep :: proc(next: ^int, at, n: int) -> bool {
	if at < next^ {return false}
	next^ = at + max(n, 1)
	return true
}

Replace_All_Why :: enum u8 {
	Done,
	Faulted, // a part of the file could not be read
	No_Room, // there is not enough memory for it: `need` bytes
	No_Memory, // there was none on the way (Document.no_memory)
	Not_All, // the search had no memory for all matches
	Stopped, // the person pressed Esc
}

Replace_All :: struct {
	replaced: int,
	complete: bool, // no match can be left: the search had come to the end of the text
	why:      Replace_All_Why, // nothing is changed but for .Done
	need:     int,
}

// Replace every match, as one undo step, or none of them (replace_many.odin).
//
// Every other editor makes it one step. The replacements are found in the text as it
// was: a new text that contains the search text is not searched again ("cat" -> "cat cat"
// ends), and `$` and `\b` see the characters that the search saw.
//
// REFUSED, IT CHANGES NOTHING AT ALL: not the text, and not the caret, the folds, the list's
// place or a rectangle either.
//
// Else a live rectangle goes, also when there was no match: see
// find_replace_current. This one matters more. A search that selects its nearest match
// drops a live rectangle too, but only when a match is left, and this is the one operation
// that removes them all: the rectangle would stay, on rows that have moved.
//
// `with`: it is the list of all tabs that asks (all_replace.odin), for results that stand in
// Find.view for the moment. The tab's own Find, its field and its place in the text have
// nothing to do with it.
Replace_With :: struct {
	repl:   []u8,
	out:    ^All_Out, // the lines that are left alone, nil: none
	places: []^int, // offsets that move with the text
	held:   bool, // the tab's own search is the one that found them, and it goes on
}

find_replace_all_ex :: proc(doc: ^Document, with: ^Replace_With = nil) -> (r: Replace_All) {
	place := doc.filter_return // find_replace_begin saves it in the filter
	defer if r.why != .Done {doc.filter_return = place} else if block_active(doc) {block_clear(doc)}
	f := &doc.find
	s := &doc.search
	r.complete = with != nil || find_merged(doc) && !f.truncated && !search_faulted(doc)
	v := f.view
	if v.n == 0 {return}
	if with == nil && f.truncated {
		r.why = .Not_All
		return
	}

	// The pattern of the search that found them, and not what the field says now.
	regex, case_sens, query := s.regex, s.case_sens, s.query
	repl := f.replace[:]
	if with != nil {regex, case_sens, query, repl = v.st.spec.regex, v.st.spec.case_sens, v.st.spec.query, with.repl}
	use_sub := regex && len(query) > 0 && find_subst_wanted(repl)
	text_max := v.n * len(repl)
	if use_sub {text_max += min(v.st.total, v.n * 256)} // a guess: the groups are parts of the text
	gap: int
	room: bool
	gap, r.need, room = many_plan(v, text_max)
	if !room {
		r.why = .No_Room
		return
	}

	cur := -1
	if m, _, ok := find_current_match(doc); ok && with == nil {cur = m}
	p := find_replace_begin(doc, cur)
	if with != nil {p.filter = true} // nobody was in this text: the caret stays at its place in it
	// The list and the expansions: short ones, for want of memory, are not used.
	context.allocator, context.temp_allocator = edit_mem_begin()

	sub: Subst
	defer find_subst_end(&sub)
	if use_sub {
		find_subst_begin(&sub, query, case_sens)
		use_sub = sub.ok
	}
	old_lines := 0
	if !regex {for b in query {if b == '\n' {old_lines += 1}}}
	rep := make([dynamic]u8)
	defer delete(rep)

	had := subst_fault_begin(doc)
	places := make([dynamic]^int, context.temp_allocator)
	append(&places, &p.cursor, &p.anchor, &p.top)
	if with != nil {append(&places, ..with.places)}
	out_next := 0
	m := many_begin(doc, gap, places[:])
	w: Match_Walk
	defer match_walk_end(&w)
	next, same, seen := 0, 0, 0
	replace_stop_begin()
	for many_ok(&m) {
		at, n, ok := match_walk_next(doc, &w)
		if !ok {break}
		seen += 1
		if seen & (1 << 12 - 1) == 0 && replace_stop_asked() {break}
		if with != nil && all_match_out(with.out, at, &out_next) {continue}
		if !find_keep(&next, at, n) {continue}
		text := repl
		if use_sub {
			clear(&rep)
			find_subst_one(&sub, &doc.pt, at, n, repl, &rep)
			if doc.pt.fault || edit_mem_refused() || g_replace_stopped {break}
			text = rep[:]
		}
		if m.count + same == 0 {m.caret = at + len(text)}
		if n == 0 && len(text) == 0 { // a match of no length, and nothing for it: no edit
			same += 1
			continue
		}
		many_edit(&m, at, n, text, old_lines)
	}
	// A refused read gives zeros: nothing that was made of them may get into the text. The
	// flag from before is put back either way, for the frame's recovery.
	refused := w.failed && !edit_mem_refused()
	if subst_fault_end(doc, had) || refused {
		many_drop(&m)
		r.why = .Faulted
		return
	}
	if edit_mem_failed(doc) {
		many_drop(&m)
		r.why = .No_Memory
		return
	}
	if g_replace_stopped {
		many_drop(&m)
		r.why = .Stopped
		return
	}
	count := m.count + same
	if m.count == 0 {
		many_drop(&m)
		r.replaced = count
		return
	}
	done, faulted := many_end(&m)
	if faulted {
		r.why = .Faulted
		return
	}
	if !done {
		r.why = .No_Memory // notice_tick says so
		return
	}
	r.replaced = count
	find_replace_end(doc, &p)
	if with == nil || with.held {find_recompute(doc)}
	if doc.filter && with == nil {filter_return_apply(doc)}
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

when NEWTPAD_TESTS {
	find_replace_all :: proc(doc: ^Document) -> (replaced: int, complete: bool) {
		r := find_replace_all_ex(doc)
		return r.replaced, r.complete
	}
}

// Highlight rectangles for visible matches (dim; behind text and the selection).
find_match_quads :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int) -> []plat.Quad {
	f := &doc.find
	if !f.active || find_total(doc) == 0 || doc.search.lines {return nil} // a line is no match
	// The one range-to-rects producer (wordhi.odin), shared with the word
	// highlight so the two cannot disagree about where a byte range is drawn.
	return range_quads(doc, t, px, char_w, rows, {find = true}, g_theme[.Find_Match_Bg])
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
// is byte-proportional, so no line index is involved and a mark's
// position is a division. If the thumb's mapping ever changes, this must change
// with it or a tick will sit somewhere the thumb never travels.
//
// `total` is pt.length, so `offset == total` is a legal input and lands flush
// with the bottom of the track rather than one mark-height past it. Offsets
// outside [0, total] are clamped rather than trusted: between an edit and the
// next find_merge, the view still holds offsets measured against the buffer as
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
// buckets in the track however many matches there are. The +2
// covers the two truncations (track_top and the clamped bottom both rounding
// into their own bucket).
find_mark_cap :: proc(doc: ^Document, track_h: f32) -> int {
	if doc == nil || !doc.find.active || find_total(doc) == 0 || doc.pt.length <= 0 {return 0}
	if filter_list_owns(doc) {return 0} // the bar is the list's there, and every row of it has a match
	if track_h <= 0 {return 0}
	return min(int(track_h) + 2, plat.MAX_QUADS)
}

// Height of one bucket, in pixels.
//
// One pixel on every display that exists: quads_draw clamps a call to
// plat.MAX_QUADS (4096) instances, so a track taller than that would have its
// last marks silently dropped -- a bounded pass reporting a confident wrong
// answer, the shape that keeps recurring here.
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
// The matches are not gone over for it. From the row of one tick, the next one is the
// first match that is far enough below it, and the store finds that without reading any
// text (find_mark_from): so ten million matches cost what a thousand do.
//
// `partial` reports that the published set is a prefix (Find.truncated). Nothing is drawn
// differently for it and that is a decision, not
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
	if !f.active || find_total(doc) == 0 || doc.pt.length <= 0 || track_h <= 0 {return 0, partial}

	col := g_theme[.Match_Mark]
	mark_h := sx(MATCH_MARK_H_96)
	bucket := mark_bucket_h(track_h)
	last_row := min(i32)
	piece := 0
	for from := 0; n < len(out); { // len(out) is never reached at find_mark_cap's size; see its comment
		m, ok := find_mark_from(doc, from, &piece)
		if !ok {break}
		y := find_mark_y(m, doc.pt.length, track_top, track_h, mark_h)
		row := i32((y - track_top) / bucket)
		from = m + 1
		if row != last_row {
			last_row = row
			out[n] = {pos = {x, y}, size = {w, mark_h}, color = col}
			n += 1
		}
		// The offset where the next row begins, or a little before it: a match there that is
		// still in this row is one more turn. The last row takes all that is left.
		if y >= track_top + track_h - mark_h {break}
		next := f64(f32(row + 1) * bucket) / f64(track_h) * f64(doc.pt.length)
		from = max(from, int(next * (1 - 1e-7)))
	}
	return n, partial
}

// --- the filter view ---

// The search that fills the list has not finished: either the scan itself is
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
// The middle state is the whole point. The filter view renders the matching lines, and an
// EMPTY list is two different facts: the search has not reached a match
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
@(optimization_mode = "favor_size")
find_set_filter :: #force_no_inline proc(doc: ^Document, on: bool, restore := true) {
	was := doc.filter
	doc.filter = on
	if on {doc.find.headroom = 0} // the bar is a row of its own and covers no line
	doc.filter_top, doc.filter_top_off = 0, 0
	if was != on && block_active(doc) {block_clear(doc)}
	if was && !on {doc.find.jumped, doc.find.aim = true, 0}
	if was != on && (restore || !on) {hide_switched(doc)}
	if was != on {
		// The two views pan over different rows, so neither's widest-row mark is
		// the other's range; let the next frame's walk re-measure it.
		doc.max_cells_seen = 0
	}
	if !on {
		// Leaving the list: it no longer owns the keyboard or a held press. The
		// selection itself is kept (it is the return's to restore, spec).
		doc.fsel.focus, doc.fsel.drag, doc.fsel.dragging = false, false, false
		hide_row_close(doc)
	}
	if on && !was && restore {filter_return_apply(doc)} // Ctrl+L back after a jump: the same place
}

// --- jump and return ---------------------------------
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
	cur:           int, // the current match (shifted by edits), -1: none
	all, focus:    bool,
	gen:           u64, // doc.filter_gen at the jump
	rev:           u64, // doc.revision at the jump
	next:          bool, // when top_line is not listed, the next line will do
	y:             f32, // > 0: top_line goes to this height of the window, and not to the top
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
	for o in ([]^int{&r.top_line, &r.anchor, &r.caret, &r.cur}) {offset_shift(o, at, n, len(text) - n)}
}

// The offset `p` after an edit put n + d bytes in the place of the n at `at`. One inside
// that range goes to its start.
offset_shift :: proc(p: ^int, at, n, d: int) {
	if p^ >= at + n {
		p^ += d
	} else if p^ > at {
		p^ = at
	}
}

// Restore the saved place if the filter view is back on the same query. Called
// from find_set_filter(on) and Filter_Open, and retried by find_merge while
// `pending` -- the list is rebuilt by a search, and on a file over
// SEARCH_SYNC_MAX the top line is published by the worker frames later.
@(optimization_mode = "favor_size")
filter_return_apply :: proc(doc: ^Document) {
	r := &doc.filter_return
	if !r.valid || !doc.filter {return}
	if r.key != filter_key(doc) {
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
	found := ok && trow.line_start == tls || r.next && ri < n && trow.line_start >= tls
	// "Finished" means MERGED to the end, not that the worker is done: `done` can
	// turn true between a merge's read of the count and this call, with the last
	// rows still unpublished -- which restored to whatever row happened to be
	// listed (filterreturntest, the over-SEARCH_SYNC_MAX case). `done` is read
	// first, so the count read after it is final.
	done := intrinsics.atomic_load(&doc.search.done)
	merged := done && !doc.find.dirty && find_merged(doc)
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
		doc.filter_y = r.y // the next frame moves the list, when the rows' heights are known (filter_clamp_top)
	}
	if (r.gen == doc.filter_gen || r.rev == doc.revision) && filter_off_listed(doc, r.anchor) && filter_off_listed(doc, r.caret) {
		doc.fsel.anchor, doc.fsel.caret, doc.fsel.all = r.anchor, r.caret, r.all
		doc.fsel.on, doc.fsel.gen = true, doc.filter_gen
		doc.fsel.focus = r.focus
		md_sel_clear(md_pdoc(doc))
	} else if !filter_sel_live(doc) {
		filter_sel_clear(doc) // of the rows before; one that a step has set since stays
	}
	r^ = {}
}

// .Filter_Jump's body: leave the filter view for the full document, with the
// document caret on the filter caret's byte -- the same byte, so the column is
// kept, not just the line. Enter with list focus and
// a double-click both arrive here through command_dispatch.
//
// This REPLACES the single-click jump (the project notes item 2, find_filter_click):
// a single press now places the filter caret, and it is the double press that
// jumps -- a behavior change the owner chose, not a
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
	filter_return_save(doc)
	at := clamp(at, 0, doc.pt.length)
	doc.cursor, doc.anchor = at, at
	// Through the one path out of the filter (it also drops a live rectangle
	// and the list's focus and drag).
	find_set_filter(doc, false)
	find_give_text_keys(doc) // the line was asked for to work on it
	doc.fsel.reveal = true
}

// THE END OF THE FILTER, whichever way: Esc in the list, the end button, Ctrl+L, Ctrl+F,
// the menu. The text shows the line that the person went to in the list, with a click, a
// key or a step to a match, and the caret on it. When they went nowhere the text is as
// they left it: caret, selection and view.
filter_end :: proc(doc: ^Document) {
	if !doc.filter {return}
	find_current_settle(doc)
	filter_return_save(doc)
	if s := doc.fsel; filter_sel_live(doc) && s.moved {
		// A match stays selected, as the card shows it. Another selection does not: in
		// the text it would hold the lines between the listed ones too.
		doc.cursor, doc.anchor = s.caret, s.anchor if find_sel_is_current(doc) else s.caret
		doc.fsel.reveal = true
	}
	find_set_filter(doc, false)
}

// The place in the list, for Ctrl+L to come back to: a jump, and the end of the
// filter (filter_end), save it.
@(optimization_mode = "favor_size")
filter_return_save :: proc(doc: ^Document) {
	if doc.find.all.on || !filter_list_takes_keys(doc) {return} // nothing listed: no place to come back to
	live := filter_sel_live(doc)
	cur, _, cok := find_current_match(doc)
	// Remember the place for Ctrl+L to come back to.
	top_line, top_back, tok := filter_top_ref(doc)
	if !tok {top_line = 0}
	doc.filter_return = {
		valid    = true,
		key      = filter_key(doc),
		top_line = top_line,
		top_off  = doc.filter_top_off,
		top_back = top_back,
		anchor   = doc.fsel.anchor if live else -1,
		caret    = doc.fsel.caret if live else -1,
		cur      = cur if cok else -1,
		all      = doc.fsel.all && live,
		focus    = doc.fsel.focus,
		gen      = doc.filter_gen,
		rev      = doc.revision,
	}
}

// --- the find bar's status text ---

// The trailing "(current/total)" the find bar draws after the query.
//
// Extracted from render_frame so the "+" that marks an incomplete result set
// has exactly one producer. The scrollbar match marks are drawn from the same
// partial list and deliberately add no second indicator of their own, so this
// string is the only thing on screen saying the set is a prefix -- which makes
// it something a test can hold the marks against instead of a comment.
@(optimization_mode = "favor_size")
find_status_info :: proc(doc: ^Document) -> string {
	f := &doc.find
	switch {
	case len(f.query) == 0:
		return ""
	case search_bad_pattern(doc):
		// The UI design 12: "Invalid regex is inline. The field's ring goes danger and
		// the reason replaces the count. Never a dialog, never silent." An
		// invalid pattern and a pattern with no matches look identical otherwise,
		// and they mean entirely different things. The card says WHY: find_pattern_reason.
		return find_pattern_reason(doc)
	case !find_settled(doc) && f.current < 0 && f.aim != 0 && f.last_current >= 0:
		// A step waits for its match, after a replace for one: the last figure until then.
		return find_count_words(f.last_current, max(f.last_total, find_total(doc)), true)
	case find_total(doc) > 0:
		// "+": the number is not final, because the scan is still running (in a small
		// file too, REGEX_WORK), stopped for want of memory, or met bytes that cannot be
		// read. The words are find_count_words'.
		// With the caret gone from the current match no match is marked, so none is counted.
		return find_count_words(-1 if find_current_left(doc) else f.current, find_total(doc), !find_settled(doc) || f.truncated || search_faulted(doc))
	case !find_settled(doc) && f.last_total > 0:
		// Mid-restart after an edit: the matches are cleared but the search is
		// still running, so the last published figure is the honest one. Saying
		// "(no matches)" here made every replace flicker to zero.
		return find_count_words(f.last_current, f.last_total, true)
	case !find_settled(doc):
		return FIND_SEARCHING
	case search_faulted(doc):
		return FIND_UNREADABLE // not "No matches": part of the text was never looked at
	case f.truncated:
		return FIND_NO_MEMORY // nor here
	}
	// Spec the design's no-results state: the words, in Danger, with a Danger edge on
	// the field. (It was "0 / 0" while the count sat in a column of its own.)
	return "No matches"
}

// Nothing is found yet and the scan is still running. Not blank: a card with no count
// looked like one whose search had found nothing.
FIND_SEARCHING :: "Searching…"

// The scan met a part of the file that cannot be read any more (another program
// replaced it), and found nothing before that.
FIND_UNREADABLE :: "Could not read the file"
// There was no memory for the search, and it found nothing before that.
FIND_NO_MEMORY :: "Not enough memory"

// Why the pattern does not compile, in words (spec: "the reason, in
// Danger"). The worker only says THAT it failed (search.bad_pattern); this
// compiles the same pattern with the same flags on the main thread, into the
// frame's scratch memory, and only while the bad flag is up -- a pattern is
// short and compiling it is microseconds, so there is nothing to cache.
//
// "" for a regex that compiles: the same question, asked before a search starts
// (find_query_changed).
@(optimization_mode = "favor_size")
find_pattern_reason :: proc(doc: ^Document) -> string {
	_, fault := pattern_compile(doc.find.query[:], doc.find.case_sens, context.temp_allocator)
	return pattern_fault_text(doc.find.query[:], fault)
}
