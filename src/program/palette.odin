// Layer: program — the command palette (Ctrl+P): the universal access point. One
// overlay widget, three modes chosen by a leading prefix:
//   (none) fuzzy-switch open tabs
//   >      fuzzy-run a command from the command table
//   :      go to a line number
// Filter-as-you-type, Up/Down to move, Enter to run, Esc to close. A fourth,
// Pick, is opened by a command rather than a prefix (palette_open_pick): a list
// of choices for one pinned document -- today, its file type.
package main

import fmt "src:say"
import filepath "src:pathname"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"
import rd "src:renderer"
import ui "src:ui"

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
	// A COMMAND row in the unprefixed palette: a typed query searches open tabs
	// and commands together, and the empty one lists the recently used commands
	// above the tabs.
	is_cmd: bool,
}

// The File Type picker's first row: forget the user's answer, look again.
PICK_DETECT :: -1

Palette :: struct {
	active:   bool,
	// The file-type list opened from the footer: hung above its
	// cell as a 290 px flyout instead of centered, with no scrim. The cell is kept
	// as its right edge's distance from the window's right edge and its width.
	fly:      bool,
	fly_rx:   f32,
	fly_w:    f32,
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
	// whatever the mouse was lying on. The UI design 6's "two selection colors, two
	// states, two weights" is the same split, stated as appearance.
	hover:    int,
	// Pick mode. `pick_gen` pins the document the picker was opened FOR: the
	// palette's command path runs against whatever is active at Enter, which
	// is how a tab command ended up closing a tab nobody chose.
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
	// The list as drawn: headings, results and
	// messages in order. `top` indexes THIS, not `results`.
	disp:           [dynamic]Palette_Disp,
	// The window height the last frame's hover saw: the keyboard scroll resolves
	// against the list height it allows (palette_settle).
	work_h:         f32,
	// The last three commands run from the palette, most recent first: the empty
	// palette's "Recently used" section. Kept for the session only.
	recent_cmds:    [3]Command_Id,
	// The pointer's last position, and whether it has MOVED since the keyboard
	// last acted: only a moving pointer takes the highlight (spec, one row
	// highlighted at a time), so a pointer resting where a menu left it does not
	// light a second row under the keyboard's.
	ptr:            [2]i32,
	ptr_ok:         bool,
	ptr_moved:      bool,
}

// Case-insensitive subsequence match with fzf-style bonuses (consecutive run,
// word-boundary start). Greedy (good enough for tabs + a small command set); a
// non-match returns ok=false. Empty pattern matches everything at score 0.
@(private = "file")
fuzzy_score :: proc(pattern, text: string) -> (score: int, ok: bool) {
	if len(pattern) == 0 {return 0, true}
	// An exact prefix outranks anything a subsequence can accumulate. The UI design 7:
	// "Exact prefix > word-start subsequence > anywhere." Typing "sav" should put
	// Save first rather than whichever longer command collects more
	// consecutive-run bonuses, which is what a pure fzf score does.
	pi, run := 0, true // `run`: the character before was a match
	pre := true // ...and so was every one so far
	for ti := 0; ti < len(text) && pi < len(pattern); {
		p, c := base.char_at(transmute([]u8)pattern[pi:]), base.char_at(transmute([]u8)text[ti:])
		if base.fold_same(p.r, c.r) {
			s := 16
			if run && ti > 0 {s += 8} // consecutive
			if ti == 0 || is_sep_ascii(text[ti - 1]) {s += 12} // word boundary
			score += s
			run = true
			pi += p.size
		} else {
			run, pre = false, false
		}
		ti += c.size
	}
	ok = pi >= len(pattern)
	if ok && pre {score += 1000}
	if !ok {score = 0}
	return
}

@(private = "file")
is_sep_ascii :: proc(b: u8) -> bool {
	switch b {
	case ' ', '_', '-', '/', '.', '\\', ':':
		return true
	}
	return false
}

// Commands that make sense to run from the palette (not movement/typing/internal).
@(optimization_mode = "favor_size")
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
	if command_needs_menu_target(cmd) || command_absent(cmd) {return false}
	#partial switch cmd {
	case .None,
	     .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End,
	     .Word_Left, .Word_Right, .Page_Up, .Page_Down, .Backspace, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd,
	     .Insert_Newline, .Insert_Tab, .Clear_Selection,
	     .Palette_Open, .Palette_Close, .Palette_Confirm, .Palette_Next, .Palette_Prev, .Palette_Backspace,
	     .Find_Close, .Find_Backspace, .Find_Paste, .Find_Confirm, .Find_Field_Toggle,
	     .Field_Left, .Field_Right, .Field_Home, .Field_End, .Field_Delete,
	     .Find_Filter_Page_Up, .Find_Filter_Page_Down, .Filter_Jump, .Filter_Focus_List, .Filter_Focus_Field,
	     // Menu navigation verbs are plumbing, not commands a user runs.
	     .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back,
	     .Menu_First, .Menu_Last,
	     // The footer's keyboard verbs, likewise; Footer_Focus stays listed.
	     .Footer_Prev, .Footer_Next, .Footer_Activate, .Footer_Leave,
	     // The focus regions' verbs, likewise; Region_Next (F6) stays listed.
	     .Region_Leave, .Region_Item_Prev, .Region_Item_Next, .Region_Activate,
	     // The Apps key's verb: opens a menu at the caret, which from the palette
	     // would be a menu opened where the user is not looking.
	     .Context_Menu,
	     // History navigation likewise; History_Open stays.
	     .History_Close, .History_Next, .History_Prev, .History_Jump,
	     // Filter_Open supersedes it here: same key, but it opens find first
	     // instead of silently toggling a mode with no visible UI.
	     .Find_Toggle_Filter,
	     // The footer cell's: it is there only while a file is followed.
	     .Stop_Following,
	     // The keys of the list of all tabs.
	     .List_Leave_Out, .List_Prev_Tab, .List_Next_Tab,
	     // The install offer's answer, not a command anyone looks for.
	     .Install_Decline,
	     // The button of the "Replaced" notice, likewise; Undo is the command. And the
	     // filter bar's; the view commands have rows of their own.
	     .Replace_Undo, .Show_As_Text,
	     // The button of the row above a waited file, likewise.
	     .Wait_Save_Close:
		return false
	}
	return true
}

palette_open :: proc(app: ^App) {
	app.palette.active = true
	app.palette.fly = false
	app.palette.pick = .None
	clear(&app.palette.query)
	palette_recompute(app)
}

// Open the palette as a list of choices for the ACTIVE document. A no-op with no
// text document in front -- there is nothing to choose a type for.
@(optimization_mode = "favor_size")
palette_open_pick :: proc(app: ^App, kind: Pick_Kind) {
	d := app_active(app)
	if d == nil || d.kind != .Text || kind == .None {return}
	p := &app.palette
	p.active = true
	p.fly = false // footer_open_flyout sets it after this returns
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
			p.top = 0
			palette_settle(app)
			break
		}
	}
}

// Open the palette as the Recent Files list. With nothing recorded it says so
// instead of opening an empty list. One existence check per entry (at most
// RECENT_MAX) per opening, never per frame.
@(optimization_mode = "favor_size")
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

@(optimization_mode = "favor_size")
palette_recent_free :: proc(p: ^Palette) {
	for s in p.recent {delete(s)}
	delete(p.recent)
	delete(p.recent_missing)
	p.recent = nil
	p.recent_missing = nil
}

@(optimization_mode = "favor_size")
palette_close :: #force_no_inline proc(app: ^App) {
	app.palette.active = false
	app.palette.fly = false
	app.palette.ptr_ok, app.palette.ptr_moved = false, false
	app.palette.pick = .None
	clear(&app.palette.query)
	clear(&app.palette.results)
	clear(&app.palette.disp)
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
		return "nothing recognized"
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

@(optimization_mode = "favor_size")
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
	p.ptr_moved = false
	p.hover = -1
	palette_settle(app)
}

@(private = "file")
// Score first, then RECENCY. Two commands matching a short query equally well
// is the common case, not the exotic one -- "Save" and "Save As..." both score
// identically on "sav" -- and which of them you want is a question about you,
// not about the strings. The UI design 7: "a palette that learns beats a clever
// scorer."
by_score :: proc(a, b: Palette_Result) -> bool {
	if a.score != b.score {return a.score > b.score}
	return a.used > b.used
}

@(optimization_mode = "favor_size")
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
	p.ptr_moved = false // the keyboard acted: its row takes the highlight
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

	clear(&p.disp)
	// The rows a section adds: its heading, then its results from `from` on.
	section :: proc(p: ^Palette, heading: string, from: int) {
		if len(p.results) == from {return}
		if heading != "" {append(&p.disp, Palette_Disp{kind = .Heading, res = -1, text = heading})}
		for i in from ..< len(p.results) {append(&p.disp, Palette_Disp{kind = .Item, res = i})}
	}
	message :: proc(p: ^Palette, s: string) {append(&p.disp, Palette_Disp{kind = .Message, res = -1, text = s})}
	cmd_offered :: proc(app: ^App, cmd: Command_Id) -> bool {
		if !command_in_palette(cmd) {return false}
		// Don't offer a view the active file can't enter (an untitled buffer can
		// enter any; toggling OFF stays offered so you can always get back out).
		d := app_active(app)
		if cmd == .Toggle_Table && !doc_can_table(d) {return false}
		if cmd == .Toggle_Preview && !doc_can_markdown(d) {return false}
		if cmd == .Html_Show_Remote_Images && !html_remote_offer(d) {return false}
		// A build that trusts no license key sells nothing, and a 0.x build sells
		// nothing but still takes a key (license.odin).
		if cmd == .License_Buy && !license_selling() {return false}
		if cmd == .License_Enter && !license_accepting() {return false}
		return true
	}
	commands :: proc(app: ^App, p: ^Palette, pat: string, flag: bool) {
		from := len(p.results)
		// The titles are American English since v0.142.0; a typed "colour"
		// still finds "Edit Color Rules…" (base/spelling.odin).
		us, _ := base.us_spelling(pat)
		for cmd in Command_Id {
			if !cmd_offered(app, cmd) {continue}
			s, ok := fuzzy_score(pat, command_table[cmd].title)
			if us != pat {
				if s2, ok2 := fuzzy_score(us, command_table[cmd].title); ok2 && (!ok || s2 > s) {s, ok = s2, true}
			}
			if ok {
				append(&p.results, Palette_Result{score = s, used = app.cmd_used[cmd], cmd = cmd, is_cmd = flag})
			}
		}
		slice.sort_by(p.results[from:], by_score)
	}
	tabs :: proc(app: ^App, p: ^Palette, pat: string, skip_active: bool) {
		from := len(p.results)
		// Most recently active first (app.mru), then any slot it does not list.
		seen := make(map[int]bool, context.temp_allocator)
		order := make([dynamic]int, context.temp_allocator)
		for s in app.mru {if s >= 0 && s < len(app.docs) && app.docs[s] != nil && !seen[s] {seen[s] = true;append(&order, s)}}
		for d, s in app.docs {if d != nil && !seen[s] {append(&order, s)}}
		for slot in order {
			if skip_active && slot == app.active {continue}
			if s, ok := fuzzy_score(pat, doc_display_name(app.docs[slot])); ok {
				append(&p.results, Palette_Result{score = s, slot = slot})
			}
		}
		if pat != "" {slice.stable_sort_by(p.results[from:], by_score)}
	}

	// PAL_NOTHING: drawn as Nothing matches "x". with the query of the frame
	// it is drawn in -- disp outlives the frame, so it holds no temp string.
	switch p.mode {
	case .Commands:
		commands(app, p, pat, false)
		section(p, "Commands", 0)
		if len(p.results) == 0 {message(p, PAL_NOTHING)}
	case .Tabs:
		if pat == "" {
			// Spec the design, empty query: "Recently used" (the last three commands run
			// from the palette) then "Open tabs" (the other tabs, most recent first).
			for c in p.recent_cmds {
				if c != .None && cmd_offered(app, c) {append(&p.results, Palette_Result{cmd = c, is_cmd = true})}
			}
			section(p, "Recently used", 0)
			from := len(p.results)
			tabs(app, p, pat, true)
			section(p, "Open tabs", from)
			if len(p.results) == 0 {message(p, "Type to search commands and tabs.")}
		} else {
			// Typed: "Open tabs" then "Commands", each fuzzy-ranked.
			tabs(app, p, pat, false)
			section(p, "Open tabs", 0)
			from := len(p.results)
			commands(app, p, pat, true)
			section(p, "Commands", from)
			if len(p.results) == 0 {message(p, PAL_NOTHING)}
		}
	case .Goto:
		// One row, "Go to line N", once N is a number; Enter parses the query.
		if n, ok := strconv.parse_int(pat); ok && n > 0 {
			append(&p.results, Palette_Result{})
			section(p, "", 0)
		} else if pat != "" {
			message(p, "Type a line number.")
		}
	case .Help:
		for h in PALETTE_HELP {append(&p.disp, Palette_Disp{kind = .Item, res = -1, text = h})}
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
			section(p, "", 0)
			if len(p.results) == 0 {message(p, PAL_NOTHING)}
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
			section(p, "Recent files", 0)
			if len(p.recent) == 0 {
				message(p, "No recent files yet.")
			} else if len(p.results) == 0 {
				message(p, PAL_NOTHING)
			}
		}
	}
}
// The old count cap, kept for the callers that still ask for "about a screen"
// (the File Type picker's first scroll). The list itself is capped in PIXELS by
// ui.palette_panel_layout (spec: "max 400 tall, then scroll").
PALETTE_MAX_ROWS :: 12

// The hint row with nothing typed. Named so the draw and the tests
// read one string.
PALETTE_LEGEND :: "Type : and a number to go to a line"

// A Message row's text meaning "Nothing matches <the query>".
PAL_NOTHING :: "\x01"

// One line of the list as drawn: a section heading, a result, or a message.
// `res` indexes Palette.results (-1 for a heading, a message, or a help line).
Palette_Disp :: struct {
	kind: ui.Palette_Row_Kind,
	res:  int,
	text: string, // a heading's or a message's text (static or temp)
}

// The palette's geometry: ui.palette_panel_layout's panel plus the old names the
// callers read. Computed once a frame, consumed by the draw, the hit test, the
// hover and the driver.
Palette_Layout :: struct {
	x0, y0, w, h: f32,
	qh, rowh:     f32, // the input row's height, an item row's height
	hint:         f32, // the hint row's height
	nres:         int, // display rows shown
	top:          int, // the first display row shown
	P:            ui.Palette_Panel,
}

// Scroll the minimum needed to keep `sel` inside a window of `max_rows` equal
// rows. PURE; kept for palettetest's arithmetic checks (the list itself now
// resolves through ui.palette_resolve_top, rows not being one height).
palette_resolve_top :: proc(top, sel, n, max_rows: int) -> int {
	if n <= max_rows {return 0}
	t := clamp(top, 0, n - max_rows)
	if sel < t {t = sel}
	if sel >= t + max_rows {t = sel - max_rows + 1}
	return clamp(t, 0, n - max_rows)
}

@(optimization_mode = "favor_size")
palette_metrics :: proc(app: ^App = nil, width: f32 = 0, height: f32 = 0) -> ui.Palette_Metrics {
	mm := menu_metrics()
	if app != nil && app.palette.fly {
		// The footer's file-type flyout: 290 wide, a 34 query field,
		// menu-height rows, the list at most 330, the note row, 8 from the edges.
		return {
			w = sx(FOOTER_FLYOUT_W_96), input_h = sx(34) + 2 * sx(6), row_h = sx(MENU_ITEM_H_96), head_h = sx(28), msg_h = sx(40),
			pad = sx(6), list_max = sx(330), hint_h = sx(44), border = float_border(), edge = sx(8),
			lane = mm.lane, bar_w = mm.bar_w, bar_in = mm.bar_in, thumb_min = mm.thumb_min,
			anchor = footer_fly_anchor(app.palette.fly_rx, app.palette.fly_w, width, height),
			gap = sx(FOOTER_FLYOUT_GAP_96),
		}
	}
	return {
		w = sx(620), top = sx(64), input_h = sx(48), row_h = sx(34), head_h = sx(28), msg_h = sx(64),
		pad = sx(6), list_max = sx(400), hint_h = sx(32), border = float_border(), edge = sx(16),
		lane = mm.lane, bar_w = mm.bar_w, bar_in = mm.bar_in, thumb_min = mm.thumb_min,
	}
}

@(optimization_mode = "favor_size")
palette_kinds :: proc(p: ^Palette) -> []ui.Palette_Row_Kind {
	k := make([]ui.Palette_Row_Kind, len(p.disp), context.temp_allocator)
	for d, i in p.disp {k[i] = d.kind}
	return k
}

@(optimization_mode = "favor_size")
palette_layout :: proc(app: ^App, width, height: f32) -> Palette_Layout {
	p := &app.palette
	m := palette_metrics(app, width, height)
	kinds := palette_kinds(p)
	out := make([]ui.Palette_Row_Out, len(kinds), context.temp_allocator)
	// READ, not resolved: p.top is settled in the input phase (palette_settle).
	P := ui.palette_panel_layout(kinds, p.top, width, height, true, m, out)
	return {
		x0 = P.box.x, y0 = P.box.y, w = P.box.w, h = P.box.h,
		qh = m.input_h, rowh = m.row_h, hint = P.hint.h,
		nres = P.count, top = P.top, P = P,
	}
}

// Bring the selected result's row (and its heading) into view. Input phase only:
// palette_move, palette_recompute and palette_open_pick call it; the list's
// height is the one palette_hover measured on the last frame.
@(optimization_mode = "favor_size")
palette_settle :: proc(app: ^App) {
	p := &app.palette
	row := -1
	for d, i in p.disp {if d.kind == .Item && d.res == p.selected && d.res >= 0 {row = i;break}}
	kinds := palette_kinds(p)
	wh := p.work_h if p.work_h > 0 else 2000
	pm := palette_metrics(app, 2000, wh)
	vh := ui.palette_view_h(kinds, wh, true, pm)
	p.top = ui.palette_resolve_top(p.top, row, kinds, vh, pm)
}

// Result row at client (x, y), or -1. Only result rows are clickable: the input,
// a heading, a message, a help line and the hint row are not.
palette_row_at :: proc(app: ^App, mx, my, width, height: f32) -> int {
	p := &app.palette
	if !p.active {return -1}
	l := palette_layout(app, width, height)
	i := ui.palette_panel_row_at(l.P, mx, my)
	if i < 0 || i >= len(p.disp) {return -1}
	return p.disp[i].res
}

// Highlight the row under the pointer. Live cursor, not win.mouse_y, which only
// updates while a button is held. Also records the window's height, which the
// keyboard scroll resolves against.
palette_hover :: proc(app: ^App, win: ^plat.Window, width, height: f32) {
	if !app.palette.active {return}
	p := &app.palette
	p.work_h = height
	cx, cy := plat.window_cursor_client(win)
	c := [2]i32{cx, cy}
	if !p.ptr_ok {
		p.ptr, p.ptr_ok = c, true
	} else if c != p.ptr {
		p.ptr, p.ptr_moved = c, true
	}
	// Writes `hover` ONLY: the keyboard cursor is `selected`.
	p.hover = palette_row_at(app, f32(cx), f32(cy), width, height) if p.ptr_moved else -1
}

// Click inside the palette. Returns whether the click was consumed and whether
// it chose a result (the caller runs it, so the palette needn't know how).
palette_click :: proc(app: ^App, mx, my, width, height: f32) -> (chose: bool, consumed: bool) {
	if !app.palette.active {return false, false}
	l := palette_layout(app, width, height)
	if !ui.palette_panel_hit(l.P, mx, my) {
		palette_close(app) // click-away dismisses, as it always did
		return false, true
	}
	if r := palette_row_at(app, mx, my, width, height); r >= 0 {
		app.palette.selected = r
		return true, true
	}
	return false, true // inside the box but not on a row: swallow, stay open
}

// The widest accelerator in the whole command table, in PIXELS at the caption
// size, so the key hints line up at their right edges and do not shift as the
// list changes under the caret. Cached against the size and the face generation.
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

// The search icon's box in the input row: 16 px, 16 from the panel's left.
palette_icon_x :: proc(l: Palette_Layout) -> f32 {return l.P.input.x + sx(16)}

// The palette's query field: after the search icon, up to the right-hand count.
// The ONE geometry the draw, the click and the drag read (chrome_field.odin).
// Text at the palette query size, 15.
@(optimization_mode = "favor_size")
palette_query_field :: proc(app: ^App, t: ^plat.Text, width, height: f32) -> Chrome_Field {
	p := &app.palette
	l := palette_layout(app, width, height)
	qx := palette_icon_x(l) + sx(16) + sx(10)
	right := l.P.input.x + l.P.input.w - sx(16)
	if n := palette_count_text(app); n != "" {right -= chrome_text_w(t, n, UI_SMALL_PX) + sx(12)}
	st := p.fstate
	field_sync(&st, p.query[:]) // on a copy: a layout does not write state
	return chrome_field_layout(t, p.query[:], st, qx, l.P.input.y, max(sx(40), right - qx), l.P.input.h, 0, UI_QUERY_PX)
}

// The input row's right-hand text: "N of M" once something is typed, and Go to
// line's range ("Lines 1 to 340"), or "".
@(optimization_mode = "favor_size")
palette_count_text :: proc(app: ^App) -> string {
	p := &app.palette
	if p.mode == .Goto {
		if d := app_active(app); d != nil {return fmt.tprintf("Lines 1 to %d", doc_line_count(d))}
		return ""
	}
	if len(p.query) > 0 && (p.mode == .Commands || p.mode == .Tabs || p.mode == .Pick) {
		return fmt.tprintf("%d of %d", len(p.results), palette_total(app))
	}
	return ""
}

// A press (or a drag move) in the query field at mx: the caret to the nearest
// glyph stop; `extend` keeps the anchor.
@(optimization_mode = "favor_size")
palette_field_press :: proc(app: ^App, t: ^plat.Text, width, height, mx: f32, extend: bool) {
	if !app.palette.active {return}
	cf := palette_query_field(app, t, width, height)
	st := &app.palette.fstate
	field_sync(st, app.palette.query[:])
	st.caret = chrome_field_offset_at(cf, mx)
	if !extend {st.anchor = st.caret}
}

// The denominator of "4 of 62": how many candidates the CURRENT mode could offer
// before the query narrowed them. A typed query with no prefix searches tabs AND
// commands, so it counts both.
palette_total :: proc(app: ^App) -> int {
	n := 0
	switch app.palette.mode {
	case .Commands:
		for c in Command_Id {
			if command_in_palette(c) {n += 1}
		}
	case .Tabs:
		n = app_live_count(app)
		if len(app.palette.query) > 0 {
			for c in Command_Id {
				if command_in_palette(c) {n += 1}
			}
		}
	case .Pick:
		n = len(app.palette.recent) if app.palette.pick == .Recent_Files else len(File_Type) + 1 // every type, plus Detect
	case .Goto, .Help:
	}
	return n
}

// Draw `label`, accenting the characters the query matched (spec: Accent_Text,
// "no other ranking display"). Runes, not bytes; positions from the label's glyph
// stops, each run of one color drawn from its stop.
palette_draw_match :: proc(dl: ^rd.Draw_List, text: ^plat.Text, label, query: string, x, y: f32, fg: [4]f32) {
	if query == "" {
		chrome_text(dl, label, x, y, UI_PX, fg)
		return
	}
	n := base.char_count(label)
	stops := make([]f32, n + 1, context.temp_allocator)
	plat.text_x_stops(text, label, UI_PX, .UI, stops)
	ox := f32(int(x + 0.5))
	qi := 0
	k := 0
	run_k, run_b := 0, 0
	run_hit := false
	it := base.char_iter(label)
	for r, bi in base.char_next(&it) {
		hit := false
		if qi < len(query) {
			if q := base.char_at(transmute([]u8)query[qi:]); base.fold_same(q.r, r) {
				hit = true
				qi += q.size
			}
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

// The input row's placeholder, with nothing typed (spec / the design). The search
// icon is the prompt now; the `>` glyph is gone (spec: "dropped: the
// advertised `>` prefix").
palette_prompt :: proc(p: ^Palette) -> (glyph, placeholder: string) {
	if len(p.query) > 0 {
		if p.mode == .Goto && len(p.query) == 1 {return "", "Go to line"}
		return "", ""
	}
	return "", palette_field_name(p)
}

// What the field is called: its prompt, which goes when something is typed.
palette_field_name :: proc(p: ^Palette) -> string {
	switch p.pick {
	case .File_Type:
		return "Search file types"
	case .Recent_Files:
		return "Search recent files"
	case .None:
	}
	return "Search commands and tabs"
}

// The hint row's text for the current mode.
@(optimization_mode = "favor_size")
palette_hint_text :: proc(app: ^App) -> string {
	p := &app.palette
	switch p.mode {
	case .Tabs:
		if len(p.query) == 0 {return PALETTE_LEGEND}
		return "Enter runs  ·  > commands only  ·  ? help"
	case .Commands:
		return "Enter runs the command  ·  Esc closes"
	case .Goto:
		return "Enter goes to the line  ·  Esc closes"
	case .Help:
		return "Esc closes"
	case .Pick:
		if p.pick == .Recent_Files {return "Enter opens  ·  a dimmed file is gone and leaves the list"}
		// Two lines: 290 px holds neither sentence beside the other (palette_draw).
		if p.fly {return "Changes how this tab is colored.\nThe file is not changed."}
		name := "this file"
		if d := palette_pick_target(app); d != nil {name = doc_display_name(d)}
		return fmt.tprintf("File type for %s  ·  Enter sets it", name)
	}
	return ""
}

// A command's icon, when a menu row gives it one (the palette shows the same
// picture the menus do; most commands have none and leave the column empty).
palette_cmd_icon :: proc(cmd: Command_Id) -> (ui.Icon_Id, bool) {
	for m in menus {
		for it in m.items {
			if it.cmd == cmd {
				if ic, ok := it.icon.?; ok {return ic, true}
			}
		}
	}
	for it in menu_lines_items {if it.cmd == cmd {if ic, ok := it.icon.?; ok {return ic, true}}}
	#partial switch cmd {
	case .Goto_Line:
		return .Goto_Line, true
	case .Settings_Open:
		return .Settings, true
	case .Find_Open, .Filter_Open:
		return .Search, true
	case .Replace_Open, .Find_Replace_All:
		return .Replace, true
	case .Tab_Open, .Open_Recent:
		return .Open, true
	case .Save, .Save_As:
		return .Save, true
	}
	return .Plus, false
}

// What a result's row says: the draw writes it, and a screen reader is told it.
Palette_Words :: struct {
	label, sub, hint: string,
	sub_front:        bool, // clip the sub text from the FRONT (a path keeps its tail)
	dim:              bool,
	icon:             ui.Icon_Id,
	has_icon:         bool,
}

@(optimization_mode = "favor_size")
palette_row_words :: proc(app: ^App, res: Palette_Result) -> (W: Palette_Words) {
	p := &app.palette
	q := string(p.query[:])
	switch p.mode {
	case .Commands, .Tabs:
		if p.mode == .Commands || res.is_cmd {
			W.label = menu_sentence_case(command_table[res.cmd].title)
			W.sub = command_table[res.cmd].category
			W.hint = command_chord(res.cmd)
			W.icon, W.has_icon = palette_cmd_icon(res.cmd)
		} else if res.slot >= 0 && res.slot < len(app.docs) && app.docs[res.slot] != nil {
			d := app.docs[res.slot]
			W.label = tab_label(app, d)
			W.sub = d.path if d.path != "" else "Not saved"
			W.sub_front = d.path != ""
			W.icon, W.has_icon = .Document, true
		}
	case .Goto:
		W.label = fmt.tprintf("Go to line %s", q[1:])
		if d := app_active(app); d != nil {
			// A number past the end goes to the last line, and the row says so.
			last := doc_line_count(d)
			W.sub = fmt.tprintf("of %s", count_text(last))
			if n, ok := strconv.parse_int(q[1:]); ok && n > last && doc_index_done(d) {W.label = fmt.tprintf("Go to line %d, the last one", last)}
		}
		W.icon, W.has_icon = .Goto_Line, true
	case .Help:
	case .Pick:
		if p.pick == .Recent_Files {
			if res.item < 0 || res.item >= len(p.recent) {return}
			path := p.recent[res.item]
			W.label = filepath.base(path)
			dir, _ := filepath.split(path)
			W.sub = strings.trim_right(dir, "\\/")
			W.sub_front = true
			if p.recent_missing[res.item] {W.dim, W.sub, W.sub_front = true, "Not found", false}
			W.icon, W.has_icon = .Document, true
		} else {
			W.label = "Detect from content" if res.item == PICK_DETECT else FILE_TYPES[File_Type(res.item)].name
			target := palette_pick_target(app)
			st, sok := file_type_from_sniff(p.pick_sniff)
			if res.item == PICK_DETECT {
				W.sub = palette_pick_evidence(p.pick_sniff)
			} else if target != nil && File_Type(res.item) == target.file_type {
				W.sub = "current"
				W.icon, W.has_icon = .Check, true
			} else if sok && File_Type(res.item) == st {
				W.sub = "detected"
			}
		}
	}
	return
}

// A message row's text: what it says when nothing matches has the typed words in it.
@(optimization_mode = "favor_size")
palette_message :: proc(p: ^Palette, text: string) -> string {
	q := string(p.query[:])
	if text == PAL_NOTHING {return fmt.tprintf("Nothing matches \"%s\".", q[1:] if p.mode == .Commands else q)}
	return text
}

palette_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, width, height: f32) {
	p := &app.palette
	l := palette_layout(app, width, height)
	P := l.P
	b := P.box
	m := palette_metrics(app, width, height)
	rad := sx(MENU_RADIUS_96)
	R4 := [4]f32{rad, rad, rad, rad}
	q := string(p.query[:])

	// Spec the design: the Scrim over the whole window (the palette is modal), a flat
	// Lift under the panel (no blur), the panel Bg_Raised with a Border_Strong
	// ring, radius 12. The input row is the panel; a hairline under it. A footer
	// flyout is a floating surface with no scrim.
	if !p.fly {rd.rect(dl, {pos = {0, 0}, size = {width, height}, color = g_theme[.Scrim]})}
	rd.rect(dl, {pos = {b.x, b.y + lift_px()}, size = {b.w, b.h}, color = g_theme[.Lift], radius = R4})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Bg_Raised], radius = R4})
	rd.rect(dl, {pos = {b.x, b.y}, size = {b.w, b.h}, color = g_theme[.Border_Strong], radius = R4, stroke = m.border})
	rd.rect(dl, {pos = {P.input.x, P.input.y + P.input.h - hairline()}, size = {P.input.w, hairline()}, color = g_theme[.Border_Subtle]})
	if P.hint.h > 0 {
		rd.rect(dl, {pos = {P.hint.x, P.hint.y}, size = {P.hint.w, hairline()}, color = g_theme[.Border_Subtle]})
	}

	// THE INPUT ROW: search icon (Text_Muted) · 10 · query 15 px · count, right.
	ICON := sx(16)
	icon_draw(dl, .Search, palette_icon_x(l), P.input.y + f32(int((P.input.h - ICON) * 0.5)), ICON, g_theme[.Text_Muted])
	_, placeholder := palette_prompt(p)
	cf := palette_query_field(app, text, width, height)
	chrome_field_draw_marks(dl, cf, g_theme[.Selection_Doc], g_theme[.Caret], true)
	if placeholder != "" {
		// After the typed `:` in Go to line; at the field's start otherwise.
		px := cf.inner_l
		if len(q) > 0 {px += chrome_text_w(text, q, UI_QUERY_PX) + sx(6)}
		chrome_text(dl, placeholder, px, cf.ty, UI_QUERY_PX, g_theme[.Text_Muted])
	}
	chrome_field_draw_text(dl, cf, q, UI_QUERY_PX, g_theme[.Text_Primary])
	if n := palette_count_text(app); n != "" {
		chrome_text(dl, n, f32(int(P.input.x + P.input.w - sx(16) - chrome_text_w(text, n, UI_SMALL_PX))), chrome_baseline(text, P.input.y, P.input.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
	}

	// THE HINT ROW: 12 px Text_Muted, padding 8 16.
	if P.hint.h > 0 {
		hs := palette_hint_text(app)
		if nl := base.find_byte(hs, '\n'); nl >= 0 {
			// The flyout's two-line note: each line in half the row.
			hh := P.hint.h * 0.5
			for line, k in ([2]string{hs[:nl], hs[nl + 1:]}) {
				lt := chrome_text_fit(text, line, P.hint.w - sx(20), UI_SMALL_PX)
				chrome_text(dl, lt, P.hint.x + sx(10), chrome_baseline(text, P.hint.y + f32(k) * hh + sx(2) * f32(1 - 2 * k), hh, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
			}
		} else {
			ht := chrome_text_fit(text, hs, P.hint.w - sx(32), UI_SMALL_PX)
			chrome_text(dl, ht, P.hint.x + sx(16), chrome_baseline(text, P.hint.y, P.hint.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		}
	}

	// THE LIST. Columns: [10 | icon 16 | 10 | label (flex) | sub 12 px, max 260 |
	// 28 | key hint 12 px | 10].
	chord_col := palette_widest_chord(text) if p.mode == .Commands || p.mode == .Tabs else 0
	matchq := q
	if p.mode == .Commands || p.mode == .Help {matchq = q[1:] if len(q) > 0 else q}
	RR := sx(MENU_ROW_RADIUS_96)
	for o in P.rows {
		r := o.r
		dsp := p.disp[o.i]
		switch o.kind {
		case .Heading:
			// 12 px Text_Muted, padding 8 10 4: the baseline sits 4 above the bottom.
			hy := chrome_baseline(text, r.y + sx(8), r.h - sx(12), UI_SMALL_PX)
			chrome_text(dl, dsp.text, r.x + sx(10), hy, UI_SMALL_PX, g_theme[.Text_Muted])
			continue
		case .Message:
			msg := chrome_text_fit(text, palette_message(p, dsp.text), r.w - sx(32), UI_PX)
			mw := chrome_text_w(text, msg, UI_PX)
			chrome_text(dl, msg, f32(int(r.x + (r.w - mw) * 0.5)), chrome_baseline(text, r.y, r.h, UI_PX), UI_PX, g_theme[.Text_Muted])
			continue
		case .Item:
		}
		i := dsp.res
		base_y := chrome_baseline(text, r.y, r.h, UI_PX)
		small_y := chrome_baseline(text, r.y, r.h, UI_SMALL_PX)
		ix := r.x + sx(10)
		lx := ix + ICON + sx(10)
		iy := r.y + f32(int((r.h - ICON) * 0.5))
		right := r.x + r.w - sx(10)
		if i < 0 {
			// A help line: not a result, not pickable.
			chrome_text(dl, chrome_text_fit(text, dsp.text, right - lx, UI_PX), lx, base_y, UI_PX, g_theme[.Text_Secondary])
			continue
		}
		// One fill for keyboard and pointer (spec "as menu rows", the design).
		// The pointer's row while it moves, else the keyboard's: never both.
		hl := (p.hover >= 0 && i == p.hover) || (p.hover < 0 && i == p.selected)
		if hl {
			rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = g_theme[.Bg_Hover], radius = {RR, RR, RR, RR}})
		}
		res := p.results[i]
		W := palette_row_words(app, res)
		label, sub, hint, sub_front, icon, has_icon := W.label, W.sub, W.hint, W.sub_front, W.icon, W.has_icon
		fg := g_theme[.Text_Dim] if W.dim else g_theme[.Text_Primary]
		if has_icon {
			col := g_theme[.Accent] if icon == .Check else g_theme[.Text_Muted]
			icon_draw(dl, icon, ix, iy, ICON, on_hover(hl, col))
		}
		// Right to left: the key hint, then the sub text, then the label's room.
		hr := right
		if hint != "" || chord_col > 0 {
			if hint != "" {chrome_text(dl, hint, f32(int(hr - chrome_text_w(text, hint, UI_SMALL_PX))), small_y, UI_SMALL_PX, on_hover(hl, g_theme[.Text_Muted]))}
			if chord_col > 0 && (p.mode == .Commands || res.is_cmd) {hr -= chord_col + sx(28)}
		}
		if sub != "" {
			// The LABEL is measured first and the sub text takes what it leaves (at
			// least a quarter of the row): a fixed half cut "Detect from content" to
			// "Detect from con…" in the 290 px file-type flyout (Hearth batch 5's
			// picture), while its evidence note had room to spare.
			room := hr - lx - (chrome_text_w(text, label, UI_PX) if label != "" else 0) - sx(16)
			sw_max := min(sx(260), max(0, max(room, (hr - lx) * 0.25)))
			s := chrome_text_fit(text, sub, sw_max, UI_SMALL_PX, .UI, .Start if sub_front else .End)
			sw := chrome_text_w(text, s, UI_SMALL_PX)
			chrome_text(dl, s, f32(int(hr - sw)), small_y, UI_SMALL_PX, on_hover(hl, g_theme[.Text_Muted]))
			hr -= sw + sx(16)
		}
		fg = on_hover(hl, fg)
		if label != "" {
			fit := chrome_text_fit(text, label, max(0, hr - lx), UI_PX)
			if fit == label {
				palette_draw_match(dl, text, label, matchq, lx, base_y, fg)
			} else {
				chrome_text(dl, fit, lx, base_y, UI_PX, fg)
			}
		}
	}
	// The scrollbar, when the list scrolls: the menus' thumb.
	if P.vbar.shown {rd.rect(dl, panel_thumb_quad(P.vbar, false, false))}
}

// Move cmd to the front of the palette's Recently used three.
palette_note_used :: proc(p: ^Palette, cmd: Command_Id) {
	k := len(p.recent_cmds) - 1
	for c, i in p.recent_cmds {if c == cmd {k = i;break}}
	for i := k; i > 0; i -= 1 {p.recent_cmds[i] = p.recent_cmds[i - 1]}
	p.recent_cmds[0] = cmd
}

// Run the selected result (or the goto target), then close.
@(optimization_mode = "favor_size")
palette_execute :: proc(app: ^App, w: ^plat.Window, t: ^plat.Text, rows: int) {
	p := &app.palette
	app.focus = {} // a result run from the palette leaves the title row's focus
	switch p.mode {
	case .Commands:
		if p.selected < len(p.results) {
			cmd := p.results[p.selected].cmd
			palette_note_used(p, cmd)
			palette_close(app)
			command_dispatch(cmd, {}, app, w, t, rows)
			return
		}
	case .Tabs:
		if p.selected < len(p.results) {
			if r := p.results[p.selected]; r.is_cmd {
				palette_note_used(p, r.cmd)
				palette_close(app)
				command_dispatch(r.cmd, {}, app, w, t, rows)
				return
			}
			slot := p.results[p.selected].slot
			palette_close(app)
			app_activate(app, slot)
			return
		}
	case .Goto:
		if n, ok := strconv.parse_int(string(p.query[1:])); ok && n > 0 {
			// Through the view: in the filter view `:N` is the filter caret on a
			// listed line, or the Enter-style jump out for a hidden one.
			if d := app_active(app); d != nil {
				doc_view_goto_line(d, n)
				d.fsel.reveal = true // also when the caret was on that line already
			}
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
				// An earlier change's .Error class: the user asked for something and part of it
				// did not happen. The type itself still applies.
				if !remembered {app_error(app, "Could not remember the file type: the settings folder is not writable")}
			}
			return
		}
	}
	palette_close(app)
}
