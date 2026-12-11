// Layer: program — the command palette (Ctrl+P): the universal access point. One
// overlay widget, three modes chosen by a leading prefix:
//   (none) fuzzy-switch open tabs
//   >      fuzzy-run a command from the command table
//   :      go to a line number
// Filter-as-you-type, Up/Down to move, Enter to run, Esc to close. A fourth,
// Pick, is opened by a command rather than a prefix (palette_open_pick): a list
// of choices for one pinned document -- today, its file type.
package main

import "core:fmt"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"

Palette_Mode :: enum {
	Tabs,
	Commands,
	Goto,
	Help,
	Pick, // a list of choices for one target (palette_open_pick); prefixes do not apply
}

// What a Pick-mode palette is choosing. None = the ordinary palette.
Pick_Kind :: enum u8 {
	None,
	File_Type,
	// File > Open Recent (recent.odin): the Recent Files list. Its rows index
	// Palette.recent, a snapshot taken when the list opened.
	Recent_Files,
}

// `?` lists the prefixes. One reserved character is the cheapest way for a modal
// to teach its own grammar — otherwise the only way to discover `>` and `:` is
// to already know them.
@(private = "file")
PALETTE_HELP := []string {
	"(type)   switch between open tabs",
	">        run a command  (shows its shortcut)",
	":        go to a line number",
	"?        this list",
}

Palette_Result :: struct {
	score: int,
	used:  u32, // app.cmd_used at the time of the search; the tie-break
	cmd:   Command_Id, // Commands mode
	slot:  int, // Tabs mode
	item:  int, // Pick mode: PICK_DETECT, else int(File_Type)
}

// The File Type picker's first row: forget the user's answer, look again.
PICK_DETECT :: -1

Palette :: struct {
	active:   bool,
	mode:     Palette_Mode,
	query:    [dynamic]u8,
	results:  [dynamic]Palette_Result,
	// THE KEYBOARD CURSOR. What Enter runs, and the only thing that does. Moves on
	// a key, on a click, and on a query change -- never on mouse movement.
	selected: int,
	// First result drawn, so a selection past the twelfth row scrolls into view
	// instead of disappearing. Resolved by palette_resolve_top through the layout,
	// which is the only place that decides it -- the draw and the hit-test read
	// l.top and never compute their own.
	top:      int,
	// WHERE THE POINTER IS, and nothing else: purely visual, -1 when the pointer is
	// off the list. Split from `selected` on 2026-08-04 because palette_hover runs
	// every frame off the LIVE cursor and used to write `selected` directly, so a
	// pointer resting anywhere over the list overwrote the keyboard cursor before
	// the next frame could draw it -- arrow keys did nothing at all, and Enter ran
	// whatever the mouse was lying on. UI spec 6's "two selection colours, two
	// states, two weights" is the same split, stated as appearance.
	hover:    int,
	// Pick mode. `pick_gen` pins the document the picker was opened FOR: the
	// palette's command path runs against whatever is active at Enter, which
	// is how a tab command ended up closing a tab nobody chose (audit U-04).
	// palette_execute finds the target by generation and does nothing if it is
	// gone. `pick_sniff` is the content verdict taken when it opened -- the
	// evidence the Detect row shows.
	pick:       Pick_Kind,
	pick_gen:   u64,
	pick_sniff: base.Sniff_Result,
	// Recent Files: the list as it stood when the palette opened (heap copies, so
	// another window rewriting recent.txt cannot move a row under the cursor), and
	// whether each path existed then. A missing one is drawn dimmed.
	recent:         [dynamic]string,
	recent_missing: [dynamic]bool,
	// The query field's caret and selection (Hearth batch 2, chrome_field.odin).
	fstate:         Field_State,
}

// Case-insensitive subsequence match with fzf-style bonuses (consecutive run,
// word-boundary start). Greedy (good enough for tabs + a small command set); a
// non-match returns ok=false. Empty pattern matches everything at score 0.
@(private = "file")
fuzzy_score :: proc(pattern, text: string) -> (score: int, ok: bool) {
	if len(pattern) == 0 {return 0, true}
	// An exact prefix outranks anything a subsequence can accumulate. UI spec 7:
	// "Exact prefix > word-start subsequence > anywhere." Typing "sav" should put
	// Save first rather than whichever longer command collects more
	// consecutive-run bonuses, which is what a pure fzf score does.
	if len(pattern) <= len(text) {
		pre := true
		for i in 0 ..< len(pattern) {
			if lower_ascii(pattern[i]) != lower_ascii(text[i]) {
				pre = false
				break
			}
		}
		if pre {score += 1000}
	}
	pi := 0
	prev := -2
	for ti := 0; ti < len(text) && pi < len(pattern); ti += 1 {
		if lower_ascii(pattern[pi]) == lower_ascii(text[ti]) {
			s := 16
			if ti == prev + 1 {s += 8} // consecutive
			if ti == 0 || is_sep_ascii(text[ti - 1]) {s += 12} // word boundary
			score += s
			prev = ti
			pi += 1
		}
	}
	ok = pi == len(pattern)
	if !ok {score = 0}
	return
}

@(private = "file")
lower_ascii :: proc(b: u8) -> u8 {return b + 32 if b >= 'A' && b <= 'Z' else b}

@(private = "file")
is_sep_ascii :: proc(b: u8) -> bool {
	switch b {
	case ' ', '_', '-', '/', '.', '\\', ':':
		return true
	}
	return false
}

// Commands that make sense to run from the palette (not movement/typing/internal).
command_in_palette :: proc(cmd: Command_Id) -> bool {
	// Movement, typing and pure plumbing are noise in a command list. The find
	// *toggles* are deliberately NOT excluded any more: hiding them meant regex
	// and filter-view appeared in no menu, no palette and no hint anywhere, so
	// the only way to learn Ctrl+L existed was to be told.
	//
	// U-04: a command that acts on a context menu's TARGET (command_table's
	// `.Menu` column) has nothing to act on from here -- the palette names no
	// column, no tab, no row. Refused by the column, ahead of any list, so a new
	// menu command cannot reach Ctrl+P by someone forgetting to add it below. This
	// used to be the six sort rows listed by name, and the four tab rows and four
	// filter rows were in the palette, acting on whatever the last menu left.
	if command_needs_menu_target(cmd) {return false}
	#partial switch cmd {
	case .None,
	     .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End,
	     .Word_Left, .Word_Right, .Page_Up, .Page_Down, .Backspace, .Delete_Fwd, .Delete_Word_Back,
	     .Insert_Newline, .Insert_Tab, .Clear_Selection,
	     .Palette_Open, .Palette_Close, .Palette_Confirm, .Palette_Next, .Palette_Prev, .Palette_Backspace,
	     .Find_Close, .Find_Backspace, .Find_Paste, .Find_Confirm, .Find_Field_Toggle,
	     .Field_Left, .Field_Right, .Field_Home, .Field_End, .Field_Delete,
	     .Find_Filter_Page_Up, .Find_Filter_Page_Down, .Filter_Jump, .Filter_Focus_List, .Filter_Focus_Field,
	     // Menu navigation verbs are plumbing, not commands a user runs.
	     .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back,
	     .Menu_First, .Menu_Last,
	     // The Apps key's verb: opens a menu at the caret, which from the palette
	     // would be a menu opened where the user is not looking.
	     .Context_Menu,
	     // Settings navigation likewise. Settings_Open stays — a real destination.
	     .Settings_Close, .Settings_Next, .Settings_Prev, .Settings_Toggle, .Settings_Inc, .Settings_Dec,
	     // Font page navigation; Font_Open stays listed.
	     .Font_Close, .Font_Next, .Font_Prev, .Font_Inc, .Font_Dec,
	     // History navigation likewise; History_Open stays.
	     .History_Close, .History_Next, .History_Prev, .History_Jump,
	     // Filter_Open supersedes it here: same key, but it opens find first
	     // instead of silently toggling a mode with no visible UI.
	     .Find_Toggle_Filter:
		return false
	}
	return true
}

palette_open :: proc(app: ^App) {
	app.palette.active = true
	app.palette.pick = .None
	clear(&app.palette.query)
	palette_recompute(app)
}

// Open the palette as a list of choices for the ACTIVE document. A no-op with no
// text document in front -- there is nothing to choose a type for.
palette_open_pick :: proc(app: ^App, kind: Pick_Kind) {
	d := app_active(app)
	if d == nil || d.kind != .Text || kind == .None {return}
	p := &app.palette
	p.active = true
	p.pick = kind
	p.pick_gen = d.gen
	// The evidence for the Detect row: a fresh look, whatever the type's source.
	// One bounded read (doc_type_sniff), once per opening, never per frame.
	p.pick_sniff = doc_type_sniff(d)
	clear(&p.query)
	palette_recompute(app)
	// With nothing typed, the cursor starts on the type the document HAS, so the
	// list opens showing where you are and Enter changes nothing.
	for r, i in p.results {
		if r.item == int(d.file_type) {
			p.selected = i
			p.top = palette_resolve_top(0, i, len(p.results), PALETTE_MAX_ROWS)
			break
		}
	}
}

// Open the palette as the Recent Files list. With nothing recorded it says so
// instead of opening an empty list. One existence check per entry (at most
// RECENT_MAX) per opening, never per frame.
palette_open_recent :: proc(app: ^App) -> bool {
	list := recent_list()
	if len(list) == 0 {return false}
	p := &app.palette
	palette_recent_free(p)
	for path in list {
		append(&p.recent, strings.clone(path))
		ex, _ := plat.path_exists(path)
		append(&p.recent_missing, !ex)
	}
	p.active = true
	p.pick = .Recent_Files
	p.pick_gen = 0
	clear(&p.query)
	palette_recompute(app)
	return true
}

palette_recent_free :: proc(p: ^Palette) {
	for s in p.recent {delete(s)}
	delete(p.recent)
	delete(p.recent_missing)
	p.recent = nil
	p.recent_missing = nil
}

palette_close :: proc(app: ^App) {
	app.palette.active = false
	app.palette.pick = .None
	clear(&app.palette.query)
	clear(&app.palette.results)
	palette_recent_free(&app.palette)
}

// The document a Pick palette was opened for, or nil if it has gone.
palette_pick_target :: proc(app: ^App) -> ^Document {
	for d in app.docs {
		if d != nil && d.gen == app.palette.pick_gen {return d}
	}
	return nil
}

// The Detect row's evidence: what the content says, and how strongly.
palette_pick_evidence :: proc(r: base.Sniff_Result) -> string {
	t, ok := file_type_from_sniff(r)
	if !ok {
		if r.undecided {return "too little to tell"}
		return "nothing recognised"
	}
	#partial switch r.kind {
	case .Delimited:
		return fmt.tprintf("%s · %d columns, %d of %d lines", FILE_TYPES[t].name, r.cols, r.hits, r.lines)
	case .Log:
		return fmt.tprintf("%s · %d of %d lines", FILE_TYPES[t].name, r.hits, r.lines)
	}
	return FILE_TYPES[t].name
}

// A File Type row's score: the better of its name and its extensions, so `yml`
// finds YAML and `semi` finds CSV (semicolon).
pick_type_score :: proc(pat: string, t: File_Type) -> (best: int, ok: bool) {
	// An empty language slot (langs.odin) is not a type: fuzzy_score("", "")
	// would otherwise list it as a blank row.
	if FILE_TYPES[t].name == "" {return 0, false}
	best, ok = fuzzy_score(pat, FILE_TYPES[t].name)
	// A language definition's own extensions find it too ("py" -> Python).
	if k := lang_slot_of(t); k >= 0 && g_langs[k].loaded {
		for e in g_langs[k].def.extensions {
			if s, eok := fuzzy_score(pat, e[1:]); eok && (!ok || s > best) {best, ok = s, true}
		}
	}
	for e in EXT_TYPES {
		if e.type != t {continue}
		ext := e.ext[1:] if len(e.ext) > 1 && e.ext[0] == '.' else e.ext
		if s, eok := fuzzy_score(pat, ext); eok && (!ok || s > best) {
			best, ok = s, true
		}
	}
	return
}

palette_input_rune :: proc(app: ^App, r: rune) {
	bytes, n := utf8.encode_rune(r)
	// At the caret, replacing any selection (chrome_field.odin). It appended.
	field_insert(&app.palette.fstate, &app.palette.query, string(bytes[:n]))
	palette_recompute(app)
}

palette_field_move :: proc(app: ^App, mv: Field_Move, extend: bool) {
	field_move(&app.palette.fstate, app.palette.query[:], mv, extend)
}

palette_field_delete :: proc(app: ^App) {
	if field_delete(&app.palette.fstate, &app.palette.query) {palette_recompute(app)}
}

palette_backspace :: proc(app: ^App) {
	if !field_backspace(&app.palette.fstate, &app.palette.query) {return}
	palette_recompute(app)
}

palette_move :: proc(app: ^App, delta: int) {
	p := &app.palette
	n := len(p.results)
	if n == 0 {return}
	p.selected = clamp(p.selected + delta, 0, n - 1)
	// Scroll follows the selection HERE, in the input phase, so the draw only ever
	// reads a settled offset. This is the fix for the audit's open HIGH: selected
	// clamped to n-1 while the draw emitted at most PALETTE_MAX_ROWS rows, so with
	// 62 commands the twelfth Down put the highlight on a row nobody could see --
	// and Enter still ran it.
	p.top = palette_resolve_top(p.top, p.selected, n, PALETTE_MAX_ROWS)
}

@(private = "file")
// Score first, then RECENCY. Two commands matching a short query equally well
// is the common case, not the exotic one -- "Save" and "Save As..." both score
// identically on "sav" -- and which of them you want is a question about you,
// not about the strings. UI spec 7: "a palette that learns beats a clever
// scorer."
by_score :: proc(a, b: Palette_Result) -> bool {
	if a.score != b.score {return a.score > b.score}
	return a.used > b.used
}

palette_recompute :: proc(app: ^App) {
	p := &app.palette
	clear(&p.results)
	p.selected = 0
	// Back to the top with it. A `top` left from a longer result set would strand
	// the narrowed list scrolled past its own end.
	p.top = 0
	// The row set is about to change under it, so an index into the OLD list points
	// at a different row now. palette_hover re-establishes it next frame if the
	// pointer is still over the list; leaving it stale draws a hover on a row the
	// pointer is not on. (menu_set_items has the same rule for menu.item.)
	p.hover = -1
	q := string(p.query[:])
	pat := q
	p.mode = .Tabs
	if p.pick != .None {
		// A pick list owns the whole query: `>` or `:` typed here is text to match,
		// not a way out into another mode with a different target.
		p.mode = .Pick
	} else if len(q) > 0 && q[0] == '>' {
		p.mode = .Commands
		pat = q[1:]
	} else if len(q) > 0 && q[0] == ':' {
		p.mode = .Goto
		pat = q[1:]
	} else if len(q) > 0 && q[0] == '?' {
		p.mode = .Help
		pat = q[1:]
	}

	switch p.mode {
	case .Commands:
		for cmd in Command_Id {
			if !command_in_palette(cmd) {continue}
			// Don't offer a view the active file can't enter (an untitled buffer can
			// enter any; toggling OFF stays offered so you can always get back out).
			d := app_active(app)
			if cmd == .Toggle_Table && !doc_can_table(d) {continue}
			if cmd == .Toggle_Preview && !doc_can_markdown(d) {continue}
			if s, ok := fuzzy_score(pat, command_table[cmd].title); ok {
				append(&p.results, Palette_Result{score = s, used = app.cmd_used[cmd], cmd = cmd})
			}
		}
		slice.sort_by(p.results[:], by_score)
	case .Tabs:
		for d, slot in app.docs {
			if d == nil {continue}
			if s, ok := fuzzy_score(pat, doc_display_name(d)); ok {
				append(&p.results, Palette_Result{score = s, slot = slot})
			}
		}
		slice.sort_by(p.results[:], by_score)
	case .Goto:
	// no list; Enter parses the number
	case .Help:
	// static text; nothing to match
	case .Pick:
		switch p.pick {
		case .None:
		case .File_Type:
			// Detect first, then the types in table order. Sorted by score only
			// when something is typed: with an empty query every score is 0, and
			// the table's order (Plain Text, Log, the delimited family...) is the
			// one to read.
			if s, ok := fuzzy_score(pat, "Detect from content"); ok {
				append(&p.results, Palette_Result{score = s, item = PICK_DETECT})
			}
			for t in File_Type {
				if s, ok := pick_type_score(pat, t); ok {
					append(&p.results, Palette_Result{score = s, item = int(t)})
				}
			}
			if pat != "" {slice.stable_sort_by(p.results[:], by_score)}
		case .Recent_Files:
			// The file name first, then the whole path, so `cfg` finds config.json
			// and a folder name finds what is in it. Most recent first until
			// something is typed.
			for path, i in p.recent {
				s, ok := fuzzy_score(pat, filepath.base(path))
				if ps, pok := fuzzy_score(pat, path); pok && (!ok || ps > s) {s, ok = ps, true}
				if ok {append(&p.results, Palette_Result{score = s, item = i})}
			}
			if pat != "" {slice.stable_sort_by(p.results[:], by_score)}
		}
	}
}

PALETTE_MAX_ROWS :: 12

// The footer's resting state: what you can type here. Replaced by a live form
// (palette_draw) the moment a prefix is typed. Named so the draw and any test
// read the same string.
PALETTE_LEGEND :: ">  command   ·   :  go to line   ·   ?  help"

// The palette's geometry, computed once and consumed by the draw, the hit-test
// and the hover. Two expressions in two procs is how every seam bug in this
// codebase has started.
Palette_Layout :: struct {
	x0, y0, w, h: f32,
	qh, rowh:     f32, // query field height, row height
	hint:         f32, // the dimmed prefix-legend footer
	nres:         int, // result rows actually drawn
	// First result drawn. The list SCROLLS: nres caps how many rows fit, and
	// without a first-row offset the selection could move past the last drawn row
	// and vanish -- palette_move clamps to len(results)-1, the draw emitted
	// min(len(results), PALETTE_MAX_ROWS), and with 62 commands pressing Down
	// twelve times put the highlight on a row nobody could see while Enter still
	// ran it. Running an unseen command is the failure; the missing highlight was
	// only the symptom.
	top:          int,
}

// Scroll the minimum needed to keep `sel` inside a window of `max_rows`.
//
// PURE, and separate from the layout, so palettetest can drive it without a
// device -- the same split settings_resolve_top and menu_resolve_top already use.
// Clamped both ways: a `top` left over from a longer result set must not strand
// the list past its own end when the query narrows.
palette_resolve_top :: proc(top, sel, n, max_rows: int) -> int {
	if n <= max_rows {return 0}
	t := clamp(top, 0, n - max_rows)
	if sel < t {t = sel}
	if sel >= t + max_rows {t = sel - max_rows + 1}
	return clamp(t, 0, n - max_rows)
}

palette_layout :: proc(app: ^App, width, height: f32) -> Palette_Layout {
	p := &app.palette
	l: Palette_Layout
	// UI spec 7: "560 wide". Reached 2026-08-04, and only reachable at all because
	// the three sentence-length command titles came down the same day -- at 53
	// characters "Remove Duplicate Lines (exact match, keeps the first)" put the
	// floor near 700, which is where the old 720 came from.
	//
	// MEASURED, not assumed: palettetest computes the widest Commands row from the
	// command table and asserts the box fits it. 514 needed against 560 at the time
	// of writing, so there is 46px of headroom -- and if a future title eats it the
	// assertion fails rather than the row clipping silently.
	l.w = min(sx(560), width - sx(80))
	// snap: a centred origin is a division by two, and half of an odd number is
	// a half pixel -- which every glyph in the panel is then drawn from. See
	// snap()'s own comment for what that looks like on screen.
	l.x0 = snap((width - l.w) / 2)
	// UI spec 7: "top edge 88px below the window top". Not arbitrary and not a
	// taste call -- CHROME_TOP is TAB_STRIP_H (40) + MENU_BAR_H (30) = 70, so 88
	// clears the chrome by 18. At the old 44 the palette's top edge was INSIDE the
	// menu bar and drew over it.
	//
	// The WIDTH is deliberately left at 720 against the same line's 560. The 560 was
	// unreachable while three command titles ran to 37-53 characters; those came
	// down on 2026-08-04, but a palette row carries a label PLUS a category column
	// PLUS an accelerator column, and nobody has measured the new worst case. Do
	// that before narrowing it -- a clipped palette is worse than a wide one.
	l.y0 = sx(88)
	l.qh = sx(34)
	l.rowh = sx(26)
	l.nres = min(len(p.results), PALETTE_MAX_ROWS)
	// READ, not resolved: p.top is settled in the input phase (palette_move,
	// palette_recompute). Resolving it here would be scroll resolution inside
	// the draw, which CLAUDE.md forbids outright -- and menu_scroll_to_item is
	// already carrying that violation with a HANDOFF note owed against it.
	l.top = clamp(p.top, 0, max(0, len(p.results) - PALETTE_MAX_ROWS))
	// Every mode contributes its own height. Help draws a fixed list and produces
	// no results, so sizing purely off nres left its text outside the box.
	body_rows := f32(l.nres)
	switch p.mode {
	case .Goto:
		body_rows = 1
	case .Help:
		body_rows = f32(len(PALETTE_HELP))
	case .Tabs, .Commands, .Pick:
	}
	// The prefix legend is a dimmed FOOTER row, per the 7 mockup, not a caption
	// inside the input. The mockup shows it while a query is being typed, so it is
	// permanent rather than an empty-state placeholder -- which is also what makes
	// it discoverable, since the caption it replaces vanished the moment you typed.
	l.hint = l.rowh
	l.h = l.qh + body_rows * l.rowh + l.hint
	return l
}

// Result row at client (x, y), or -1. Only the result list is clickable; the
// query field and the Goto/Help bodies are not rows.
palette_row_at :: proc(app: ^App, mx, my, width, height: f32) -> int {
	p := &app.palette
	if !p.active || (p.mode != .Tabs && p.mode != .Commands && p.mode != .Pick) {return -1}
	l := palette_layout(app, width, height)
	if mx < l.x0 || mx >= l.x0 + l.w {return -1}
	top := l.y0 + l.qh
	if my < top {return -1} // the query field, not a row
	i := int((my - top) / l.rowh)
	if i < 0 || i >= l.nres {return -1}
	// SCREEN row + scroll offset = RESULT index. Returning `i` alone meant a
	// click on the first visible row always picked result 0, whatever was
	// scrolled to -- the same divergence in the other direction.
	return l.top + i
}

// Highlight the row under the pointer. Live cursor, not win.mouse_y, which only
// updates while a button is held.
palette_hover :: proc(app: ^App, win: ^plat.Window, width, height: f32) {
	if !app.palette.active {return}
	cx, cy := plat.window_cursor_client(win)
	// Writes `hover` ONLY. It used to write `selected`, which is why arrow keys
	// were inert: this runs every frame from the live cursor.
	app.palette.hover = palette_row_at(app, f32(cx), f32(cy), width, height)
}

// Click inside the palette. Returns whether the click was consumed and whether
// it chose a result (the caller runs it, so the palette needn't know how).
palette_click :: proc(app: ^App, mx, my, width, height: f32) -> (chose: bool, consumed: bool) {
	if !app.palette.active {return false, false}
	l := palette_layout(app, width, height)
	inside := mx >= l.x0 && mx < l.x0 + l.w && my >= l.y0 && my < l.y0 + l.h
	if !inside {
		palette_close(app) // click-away dismisses, as it always did
		return false, true
	}
	if r := palette_row_at(app, mx, my, width, height); r >= 0 {
		app.palette.selected = r
		return true, true
	}
	return false, true // inside the box but not on a row: swallow, stay open
}

// The widest category and accelerator in the whole command table, in PIXELS at
// the caption size (they were cells of the monospace chrome until Hearth batch 2).
//
// Measured across the table rather than per row so the two right-hand columns
// are FIXED: they must not shift as the result list changes under the caret,
// and the accelerators have to line up vertically at their right edges. Cached
// against the size and the face generation, which is everything that can move a
// measured width (the table itself is a compile-time constant).
@(private = "file")
Palette_Cols :: struct {
	px:        f32,
	gen:       u64,
	cat, chrd: f32,
}
@(private = "file")
g_pal_cols: Palette_Cols

palette_widest_category :: proc(t: ^plat.Text) -> f32 {
	palette_cols_refresh(t)
	return g_pal_cols.cat
}

palette_widest_chord :: proc(t: ^plat.Text) -> f32 {
	palette_cols_refresh(t)
	return g_pal_cols.chrd
}

@(private = "file")
palette_cols_refresh :: proc(t: ^plat.Text) {
	c := &g_pal_cols
	if c.px == UI_SMALL_PX && c.gen == plat.text_face_gen(t) && c.cat > 0 {return}
	c.px, c.gen, c.cat, c.chrd = UI_SMALL_PX, plat.text_face_gen(t), 0, 0
	for cmd in Command_Id {
		c.cat = max(c.cat, plat.text_measure(t, command_table[cmd].category, UI_SMALL_PX))
		c.chrd = max(c.chrd, plat.text_measure(t, command_chord(cmd), UI_SMALL_PX))
	}
}

// The palette's query field: after the prompt glyph, up to the result count.
// The ONE geometry the draw, the click and the drag read (chrome_field.odin).
// Text at the palette query size, 15 (spec §2.5).
palette_query_field :: proc(app: ^App, t: ^plat.Text, width, height: f32) -> Chrome_Field {
	p := &app.palette
	l := palette_layout(app, width, height)
	glyph, _ := palette_prompt(p)
	qx := l.x0 + sx(12)
	if glyph != "" {qx += f32(int(chrome_text_w(t, glyph, UI_QUERY_PX) + sx(8) + 0.5))}
	right := l.x0 + l.w - sx(16)
	if n := palette_count_text(app); n != "" {right -= chrome_text_w(t, n, UI_SMALL_PX) + sx(12)}
	st := p.fstate
	field_sync(&st, p.query[:]) // on a copy: a layout does not write state
	return chrome_field_layout(t, p.query[:], st, qx, l.y0, max(sx(40), right - qx), l.qh, 0, UI_QUERY_PX)
}

// The "N of M" count beside the query, or "" when the mode shows none.
palette_count_text :: proc(app: ^App) -> string {
	p := &app.palette
	if len(p.query) > 0 && (p.mode == .Commands || p.mode == .Tabs || p.mode == .Pick) {
		return fmt.tprintf("%d of %d", len(p.results), palette_total(app))
	}
	return ""
}

// A press (or a drag move) in the query field at mx: the caret to the nearest
// glyph stop; `extend` keeps the anchor.
palette_field_press :: proc(app: ^App, t: ^plat.Text, width, height, mx: f32, extend: bool) {
	if !app.palette.active {return}
	cf := palette_query_field(app, t, width, height)
	st := &app.palette.fstate
	field_sync(st, app.palette.query[:])
	st.caret = chrome_field_offset_at(cf, mx)
	if !extend {st.anchor = st.caret}
}

// The denominator of the mockup's "4 of 62": how many candidates the CURRENT mode
// could offer before the query narrowed them. Commands counts what the palette is
// willing to show (command_in_palette, not the whole table -- offering a number
// that includes rows you can never reach would be a lie); Tabs counts live tabs.
palette_total :: proc(app: ^App) -> int {
	n := 0
	switch app.palette.mode {
	case .Commands:
		for c in Command_Id {
			if command_in_palette(c) {n += 1}
		}
	case .Tabs:
		n = app_live_count(app)
	case .Pick:
		n = len(app.palette.recent) if app.palette.pick == .Recent_Files else len(File_Type) + 1 // every type, plus Detect
	case .Goto, .Help:
	}
	return n
}

// Draw `label`, accenting the characters the query matched.
//
// The match is recomputed here rather than carried on the result, because the
// ranking already walks the same subsequence and storing per-character flags
// would make Palette_Result variable-sized for a purely visual concern. Same
// left-to-right subsequence walk the filter uses, so what lights up is exactly
// what matched.
palette_draw_match :: proc(dl: ^rd.Draw_List, text: ^plat.Text, label, query: string, x, y: f32, fg: [4]f32) {
	if query == "" {
		chrome_text(dl, label, x, y, UI_PX, fg)
		return
	}
	// RUNES, not bytes. This walked `0 ..< len(label)` and drew `label[i:i+1]`,
	// which is one BYTE -- so a multi-byte rune became several invalid one-byte
	// draws and rendered as that many replacement boxes. It went unnoticed while
	// every command title was ASCII, and appeared the moment six of them took a
	// real ellipsis in v0.74.0: "Save As…" drew as "Save As???" in the palette
	// while the menus, which draw the label in one call, were fine.
	//
	// The MATCH stays byte-wise over ASCII, which is correct rather than a
	// shortcut: `query` is ascii_lower'd, so only an ASCII rune can ever match,
	// and a multi-byte rune simply never lights up.
	//
	// Positions come from the label's glyph STOPS (Hearth batch 2) -- the same walk
	// that draws it whole -- and each run of one colour is drawn from its stop, so
	// a lit letter sits exactly where it would in the unlit label. It stepped by
	// cells of the monospace chrome before.
	n := utf8.rune_count_in_string(label)
	stops := make([]f32, n + 1, context.temp_allocator)
	plat.text_x_stops(text, label, UI_PX, .UI, stops)
	ox := f32(int(x + 0.5))
	qi := 0
	k := 0
	run_k, run_b := 0, 0
	run_hit := false
	for r, bi in label {
		hit := false
		if r < 0x80 && qi < len(query) && ascii_lower(u8(r)) == ascii_lower(query[qi]) {
			hit = true
			qi += 1
		}
		if k > 0 && hit != run_hit {
			rd.text(dl, label[run_b:bi], ox + stops[run_k], y, UI_PX, g_theme[.Accent_Text] if run_hit else fg)
			run_k, run_b = k, bi
		}
		run_hit = hit
		k += 1
	}
	rd.text(dl, label[run_b:], ox + stops[run_k], y, UI_PX, g_theme[.Accent_Text] if run_hit else fg)
}

@(private = "file")
ascii_lower :: proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}

// What the input row shows before the query: the prompt glyph, and -- with
// nothing typed -- a dimmed placeholder.
//
// The ordinary palette's prompt is `>`, the 7 mockup's. A PICK list gets no
// glyph: `>` is this palette's own grammar for "commands", and showing it over a
// list of file types promises a command search that typing does not do (`>` typed
// there is matched as text). It gets a placeholder instead, naming what typing
// does -- §7's "dimmed hint row when empty", for the one mode with no prefixes to
// hint at.
palette_prompt :: proc(p: ^Palette) -> (glyph, placeholder: string) {
	if p.mode != .Pick {return ">", ""}
	if len(p.query) > 0 {return "", ""}
	switch p.pick {
	case .File_Type:
		return "", "Type to filter file types"
	case .Recent_Files:
		return "", "Type to filter recent files"
	case .None:
	}
	return "", ""
}

palette_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, width, height: f32) {
	p := &app.palette
	l := palette_layout(app, width, height)
	PW, x0, y0, qh, rowh, nres := l.w, l.x0, l.y0, l.qh, l.rowh, l.nres
	boxh := l.h

	// Hearth batch 1 (UI spec 7.1, 19.1): the palette is modal, so the Scrim dims
	// the whole window under it, and it floats, so a flat Lift sits under the
	// panel. The panel is a raised surface; the input row is the panel itself,
	// with a hairline under it where the old field fill ended. The shape (620
	// wide, radius 12, rows 34) waits for batch 4.
	rd.rects(dl, []plat.Quad {
			{pos = {0, 0}, size = {width, height}, color = g_theme[.Scrim]},
			{pos = {x0 - sx(1), y0 - sx(1) + lift_px()}, size = {PW + sx(2), boxh + sx(2)}, color = g_theme[.Lift]},
			{pos = {x0 - sx(1), y0 - sx(1)}, size = {PW + sx(2), boxh + sx(2)}, color = g_theme[.Border_Strong]}, // border
			{pos = {x0, y0}, size = {PW, boxh}, color = g_theme[.Bg_Raised]}, // body, input row included
			{pos = {x0, y0 + qh - hairline()}, size = {PW, hairline()}, color = g_theme[.Border_Subtle]},
		})

	// THE PROMPT, then the query. The 7 mockup's input row is `> wrap |` -- a
	// prompt glyph in the accent and the query beside it. It used to hold a caption
	// ("Search tabs ( > command : go to line ? help )") which is not what an input
	// field is for and which vanished the moment you typed; the legend is a footer
	// row now, so it is there when you need it rather than only before you start.
	// The query is a FIELD (Hearth batch 2): caret, selection and click from
	// palette_query_field, at the query size (15). The prompt glyph sits on the
	// field's baseline, the same size.
	glyph, placeholder := palette_prompt(p)
	cf := palette_query_field(app, text, width, height)
	// The caret and selection first, with the panel's rects: one draw run, where
	// drawing them after the text cost two (chrome_field_draw_marks).
	chrome_field_draw_marks(dl, cf, g_theme[.Selection_Doc], g_theme[.Caret], true)
	if glyph != "" {
		chrome_text(dl, glyph, x0 + sx(12), cf.ty, UI_QUERY_PX, g_theme[.Accent_Text]) // accent as TEXT (spec 1.2)
	}
	if placeholder != "" {
		chrome_text(dl, placeholder, cf.inner_l, cf.ty, UI_QUERY_PX, g_theme[.Text_Muted])
	}
	chrome_field_draw_text(dl, cf, string(p.query[:]), UI_QUERY_PX, g_theme[.Text_Primary])
	// The result count, in the input row. UI spec 7: "it is feedback on what was
	// just typed and belongs next to the caret", not 700 pixels away in the
	// status bar.
	//
	// "N of M", not a bare N -- the mockup reads `4 of 62`, and the denominator is
	// what makes the numerator mean anything: 4 of 62 says the filter is working,
	// 4 alone could be the whole product. Right-aligned on its measured width.
	if n := palette_count_text(app); n != "" {
		col := g_theme[.Text_Muted] if len(p.results) > 0 else g_theme[.Danger]
		chrome_text(dl, n, f32(int(x0 + PW - sx(16) - chrome_text_w(text, n, UI_SMALL_PX))), cf.ty, UI_SMALL_PX, col)
	}
	// Every row's baseline: spec §2.5's centring in the row.
	row_base := chrome_baseline_off(text, rowh, UI_PX)
	// The footer. A LIVE FORM once a prefix is typed, not a static legend.
	//
	// §7's mockup renders it as three runs -- the prefix, what you have typed after
	// it, then the hint -- e.g. `: 124  go to line · type a number`. The legend
	// answers "what can I type here"; once you have answered that yourself it
	// should tell you what THIS is going to do, and echo the argument so a
	// mistyped number is visible without looking back up at the input.
	{
		fx := x0 + sx(12)
		fy := chrome_baseline(text, y0 + boxh - l.hint, l.hint, UI_SMALL_PX)
		fmax := PW - sx(24) // the footer never runs past the panel: END-elided
		q := string(p.query[:])
		if p.mode == .Pick && p.pick == .Recent_Files {
			chrome_text(dl, chrome_text_fit(text, "recent files · Enter opens · dimmed = gone, removed on Enter", fmax, UI_SMALL_PX), fx, fy, UI_SMALL_PX, g_theme[.Text_Muted])
		} else if p.mode == .Pick {
			// No prefix grammar here: say what Enter does, and to which file.
			name := "this file"
			if d := palette_pick_target(app); d != nil {name = doc_display_name(d)}
			chrome_text(dl, chrome_text_fit(text, fmt.tprintf("file type for %s · Enter sets it · Esc leaves it", name), fmax, UI_SMALL_PX), fx, fy, UI_SMALL_PX, g_theme[.Text_Muted])
		} else if p.mode != .Tabs && len(q) > 0 {
			// The prefix in the accent, the argument in primary text, the hint
			// dimmed -- the mockup's three colours, in its order.
			pre := q[:1]
			arg := q[1:]
			hint := ""
			switch p.mode {
			case .Goto:
				hint = "go to line · type a number"
			case .Commands:
				hint = "command · type to filter"
			case .Help:
				hint = "help"
			case .Tabs, .Pick:
			}
			// Each run starts where the last one MEASURED to end, plus a space's
			// worth (they were `len + 1` cells of the monospace face).
			sp := chrome_text_w(text, " ", UI_SMALL_PX)
			fx = chrome_text(dl, pre, fx, fy, UI_SMALL_PX, g_theme[.Accent_Text]) + sp
			if arg != "" {
				fx = chrome_text(dl, arg, fx, fy, UI_SMALL_PX, g_theme[.Text_Primary]) + 2 * sp
			}
			chrome_text(dl, hint, fx, fy, UI_SMALL_PX, g_theme[.Text_Muted])
		} else {
			chrome_text(dl, PALETTE_LEGEND, fx, fy, UI_SMALL_PX, g_theme[.Text_Muted])
		}
	}

	if p.mode == .Goto {
		chrome_text(dl, "type a line number, then Enter", x0 + sx(16), y0 + qh + row_base, UI_PX, g_theme[.Text_Muted])
		return
	}
	if p.mode == .Help {
		for h, i in PALETTE_HELP {
			chrome_text(dl, h, x0 + sx(16), y0 + qh + f32(i) * rowh + row_base, UI_PX, g_theme[.Text_Secondary])
		}
		return
	}

	for vis in 0 ..< nres {
		// `vis` is the row on screen; `i` is which result it is.
		i := l.top + vis
		if i >= len(p.results) {break}
		ry := y0 + qh + f32(vis) * rowh
		// Two states, two weights -- but NOT the menu's two weights.
		//
		// v0.68.0 gave this row the accent fill with bg_base text, which is UI spec
		// 6's rule for MENUS applied to a surface 7 never asks it of. The 7 mockup
		// shows the selected row as a subtle RAISED fill; the 6 mockup does show the
		// accent (its `Settings` row), so the rule is right where it came from and
		// was wrong where it was taken. Reverted 2026-08-04.
		//
		// The palette is a list you are reading while typing, and a full-strength
		// accent bar sweeping down it on every keystroke is a different thing from a
		// menu's one deliberate highlight.
		// Hearth (UI spec 7.1: "row states as menu rows"): the keyboard row takes
		// Selection_List, the pointer Bg_Hover -- one fill in D -- and every label
		// is Text_Primary.
		if i == p.selected {
			rd.rects(dl, []plat.Quad{{pos = {x0, ry}, size = {PW, rowh}, color = g_theme[.Selection_List]}})
		} else if i == p.hover {
			rd.rects(dl, []plat.Quad{{pos = {x0, ry}, size = {PW, rowh}, color = g_theme[.Bg_Hover]}})
		}
		r := p.results[i]
		fg := g_theme[.Text_Primary]
		if p.mode == .Commands {
			// The label, with the matched characters in the accent. UI spec 7:
			// "Matched characters carry the accent -- that is the whole ranking
			// display. No second colour, no bold, no score bar."
			title := command_table[r.cmd].title
			palette_draw_match(dl, text, title, string(p.query[:]), x0 + sx(16), ry + row_base, fg)

			// Category and accelerator, both RIGHT-aligned into fixed columns.
			//
			// The category used to be drawn left-aligned at a fixed 130px from the
			// right edge while the accelerator was right-aligned, so the gap
			// between them was whatever the category's length left over -- a long
			// one ran up against the shortcut and a short one floated. UI spec 7
			// names it: "the two columns are different sizes and neither aligns
			// with the label". Wyatt's screenshot has "CursorCtrl+Home".
			//
			// Both columns are sized from the WIDEST value in the table, not from
			// this row's, so neither column moves as you type and the accelerators
			// line up down the list at their right edges. Widths MEASURED in the
			// chrome face (spec §2.5 drops v1's mono accelerator column: "right
			// alignment already lines the Ctrl+ hints up at their end").
			chord_col := palette_widest_chord(text)
			cat_col := palette_widest_category(text)
			chord_x := x0 + PW - sx(16) - chord_col
			cat_x := chord_x - sx(16) - cat_col
			cat := command_table[r.cmd].category
			chrome_text(dl, cat, f32(int(cat_x + cat_col - chrome_text_w(text, cat, UI_SMALL_PX))), ry + row_base, UI_SMALL_PX, g_theme[.Text_Muted])
			if chord := command_chord(r.cmd); chord != "" {
				chrome_text(dl, chord, f32(int(chord_x + chord_col - chrome_text_w(text, chord, UI_SMALL_PX))), ry + row_base, UI_SMALL_PX, g_theme[.Text_Muted])
			}
		} else if p.mode == .Pick && p.pick == .Recent_Files {
			// The file name, and its folder right-aligned and muted (clipped from the
			// left, so the end of the path -- the part that tells two folders apart --
			// is what shows). A file that was gone when the list opened is dimmed.
			if r.item < 0 || r.item >= len(p.recent) {continue}
			path := p.recent[r.item]
			missing := p.recent_missing[r.item]
			rfg := g_theme[.Text_Muted] if missing else fg
			palette_draw_match(dl, text, filepath.base(path), string(p.query[:]), x0 + sx(16), ry + row_base, rfg)
			dir, _ := filepath.split(path)
			dir = strings.trim_right(dir, "\\/")
			if missing {dir = "missing"}
			// Keep the tail: elided from the FRONT to 55% of the panel, measured.
			dir = chrome_text_fit(text, dir, PW * 0.55, UI_SMALL_PX, .UI, .Start)
			w := chrome_text_w(text, dir, UI_SMALL_PX)
			chrome_text(dl, dir, f32(int(x0 + PW - sx(16) - w)), ry + row_base, UI_SMALL_PX, g_theme[.Text_Muted])
		} else if p.mode == .Pick {
			// The label, and one right-aligned muted column that marks the row:
			// the Detect row carries the content's verdict and its evidence, the
			// type the file has now says "current", and the type the content
			// suggests says "detected". UI spec 7: no second colour.
			label := "Detect from content" if r.item == PICK_DETECT else FILE_TYPES[File_Type(r.item)].name
			palette_draw_match(dl, text, label, string(p.query[:]), x0 + sx(16), ry + row_base, fg)
			mark := ""
			target := palette_pick_target(app)
			st, sok := file_type_from_sniff(p.pick_sniff)
			if r.item == PICK_DETECT {
				mark = palette_pick_evidence(p.pick_sniff)
			} else if target != nil && File_Type(r.item) == target.file_type {
				mark = "current"
			} else if sok && File_Type(r.item) == st {
				mark = "detected"
			}
			if mark != "" {
				w := chrome_text_w(text, mark, UI_SMALL_PX)
				chrome_text(dl, mark, f32(int(x0 + PW - sx(16) - w)), ry + row_base, UI_SMALL_PX, g_theme[.Text_Muted])
			}
		} else if r.slot >= 0 && r.slot < len(app.docs) && app.docs[r.slot] != nil {
			// A tab row: the name END-elided to the panel (a 300-character name
			// ran off the panel's right edge before).
			name := chrome_text_fit(text, doc_display_name(app.docs[r.slot]), PW - sx(32), UI_PX)
			chrome_text(dl, name, x0 + sx(16), ry + row_base, UI_PX, fg)
		}
	}
}

// Run the selected result (or the goto target), then close.
palette_execute :: proc(app: ^App, w: ^plat.Window, t: ^plat.Text, rows: int) {
	p := &app.palette
	switch p.mode {
	case .Commands:
		if p.selected < len(p.results) {
			cmd := p.results[p.selected].cmd
			palette_close(app)
			command_dispatch(cmd, {}, app, w, t, rows)
			return
		}
	case .Tabs:
		if p.selected < len(p.results) {
			slot := p.results[p.selected].slot
			palette_close(app)
			app_activate(app, slot)
			return
		}
	case .Goto:
		if n, ok := strconv.parse_int(string(p.query[1:])); ok && n > 0 {
			// Through the view: in the filter view `:N` is the filter caret on a
			// listed line, or the Enter-style jump out for a hidden one.
			if d := app_active(app); d != nil {doc_view_goto_line(d, n)}
		}
	case .Help:
	// Enter just dismisses the help list.
	case .Pick:
		if p.pick == .Recent_Files {
			if p.selected < len(p.results) {
				item := p.results[p.selected].item
				if item < 0 || item >= len(p.recent) {break}
				path := strings.clone(p.recent[item], context.temp_allocator)
				missing := p.recent_missing[item]
				palette_close(app)
				recent_open(app, path, missing)
				return
			}
			break
		}
		if p.selected < len(p.results) {
			item := p.results[p.selected].item
			// The document it was opened FOR, never "whatever is active now".
			d := palette_pick_target(app)
			kind := p.pick
			palette_close(app)
			if d == nil {return}
			switch kind {
			case .None, .Recent_Files:
			case .File_Type:
				remembered := doc_type_detect(d) if item == PICK_DETECT else doc_type_set_user(d, File_Type(item))
				// §6db's .Error class: the user asked for something and part of it
				// did not happen. The type itself still applies.
				if !remembered {app_error(app, "Could not remember the file type: the settings folder is not writable")}
			}
			return
		}
	}
	palette_close(app)
}
