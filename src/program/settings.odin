// Layer: program — user settings and the page that edits them.
//
// The page replaces the document view rather than opening a dialog, which is how
// Windows 11 Notepad does it: no second HWND, no modal loop, no dialog DPI
// handling, and Esc closes it like any other mode.
//
// Scope is deliberately narrow (CLAUDE.md principle 4: personalization only at
// the edges). Every option here has to earn its place — options are a signal of
// leakage in the core design.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "base:intrinsics"
import "core:thread"
import plat "src:platform"
import rd "src:renderer"

FONT_SIZE_MIN :: 8
FONT_SIZE_MAX :: 72

// Markdown Split's divider position. A fraction of window width, clamped well
// short of 0/1 so neither pane can be dragged to nothing.
SPLIT_DEFAULT :: f32(0.5)
SPLIT_MIN :: f32(0.15)
SPLIT_MAX :: f32(0.85)

// Zoom is a separate multiplier on top of the font size, so the two compose:
// font size is the preference, zoom is the transient adjustment. Discrete steps
// rather than a percentage counter, so repeated presses land on round numbers.
ZOOM_STEPS := []int{50, 67, 75, 80, 90, 100, 110, 125, 150, 175, 200, 250, 300, 400}
ZOOM_DEFAULT :: 100

zoom_step_index :: proc(pct: int) -> int {
	best, bd := 0, max(int)
	for z, i in ZOOM_STEPS {
		d := abs(z - pct)
		if d < bd {best, bd = i, d}
	}
	return best
}

Settings :: struct {
	restore_session: bool, // reopen last session's tabs on launch
	wrap_default:    bool, // new documents start word-wrapped
	font_size:       int, // document text size at 96 DPI
	zoom_pct:        int, // viewport zoom, applied on top of font_size
	// Tab-stop spacing in cells: a tab advances to the next multiple of this.
	// Bounds live in platform (plat.TAB_WIDTH_MIN/MAX) because that is where the
	// value is consumed and where a 0 would hang a measuring loop -- duplicating
	// them here is how the two ends drift apart.
	tab_width:       int,
	reflow_col:      int,
	font_family:     string, // family NAME, not a path — paths differ per machine
	font_style:      plat.Font_Style,
	// The chrome's family, separate from the document's. plat.Font_Set has had
	// .UI and .Doc since the atlas was written -- "the document's font is the
	// user's choice; the chrome's is fixed, so choosing a document font cannot
	// make the menus unreadable" -- and text_load_faces loaded Consolas into
	// both "until settings say otherwise". This is settings saying otherwise.
	//
	// Defaults to Cascadia Mono, which ships on Windows 11 and is already in
	// FONT_FAMILIES. The UI spec asks for Monaspace Argon here; embedding a font
	// needs an in-memory DirectWrite loader that does not exist yet, so that
	// lands as one more row in that table later rather than holding this up.
	ui_font_family:  string,
	// UI spec 11's `Show menu bar`. Ships ON -- a locked decision ("menu bar
	// ships visible": Wyatt lives in the menus, buyers may live in the palette,
	// and both are first-class). When off, Alt reveals it temporarily and the
	// tab rail's button becomes a hamburger onto the same menus.
	show_menu_bar:   bool,
	link_style:      Link_Style, // when/how clickable links are shown
	split_frac:      f32, // Markdown Split divider position; a global preference (not per-file/per-tab)
	// Remembered per-FAMILY view (not per-extension, not per-file — Wyatt's call:
	// one default for "markdown-ish" and one for "tabular", learned from the last
	// view used). Applied only on a fresh open (app_apply_view_defaults); session
	// restore carries its own per-tab state and must never be overridden by this.
	md_default:      Md_Mode,
	table_default:   bool,
	// Whether tabular files tend to have a header row, learned the same way and on
	// the same terms as table_default above: written only while remember_views is
	// on, and only from a file with a path. `Auto` -- the default -- means nothing
	// has been learned and each file is judged on its own bytes
	// (table_detect_headerless). A user whose exports are all headerless answers
	// once instead of once per file.
	table_header_mode: Table_Header_Mode,
	// Where the markdown preview puts its readable column (C7 / W3). Full is the
	// default and means no column at all -- see Md_Column, and §1.1 of the design
	// doc for why that is the state matching Obsidian as Wyatt actually runs it.
	md_column:         Md_Column,
	// When on, toggling a view updates the defaults above; off turns them into a
	// pin instead of a running average of what you last did.
	remember_views:  bool,
	// Field wrap, remembered per TYPE (not per family like the two above): the
	// FILE_TYPES store keys -- "log", "syslog", "lang:<id>" -- that open
	// field-wrapped, comma-joined, most recently set first, at most
	// FIELD_WRAP_TYPES_MAX. Learned and applied only for a type someone named
	// (fields.odin, field_wrap_learn). Kept as written: an unknown key is a
	// removed .lang that may come back, as filetypes.txt keeps them. No settings
	// row (spec §4.4).
	field_wrap_types: string,
	// Does the caret blink? UI spec §8 asks for a 500ms blink and this ships it on,
	// but it gets a setting rather than being unconditional: a steady caret is a
	// real accessibility need, and §12's own Reduce-motion row already names the
	// caret as a thing that stops moving when motion is reduced. One of the few
	// options that earns its place against principle 3.
	caret_blink:     bool,
	// The current line's background tint (UI spec §8: "3% when on"). OFF by
	// default, which is the spec's own choice and principle 1's -- content owns the
	// screen, and a tint on every line the caret visits is chrome that follows you.
	current_line:    bool,
	// The line-number gutter (UI spec §8: "44px right-aligned + 12px gap, off by
	// default"). Off by default per the spec, and REACHABLE -- it has a settings
	// row and a command, unlike caret_blink and current_line above, which shipped
	// in v0.42.0 with no UI at all and are therefore settable only by hand-editing
	// this file. That is owed work, not a precedent worth copying: a default-off
	// option nobody can turn on has not shipped.
	gutter:          bool,
	// The markdown preview's proportional body face (UI spec §9.3). Empty means
	// "no preference" -- text_load_body_face then walks its curated order, which
	// is what every install did before this existed, so an old settings.txt and a
	// fresh one behave the same. May also name the EDITOR's mono family: §9.3 asks
	// for that option explicitly, "for people who want the preview to match the
	// source", and platform/text.odin's find_family already allows a mono family
	// into the .Body chain (never the reverse, which would put proportional
	// glyphs on the editor's cell grid).
	preview_font:    string,
	// "Dark", "Light", or a custom *.theme file's stem (see theme_resolve).
	// Stored as-is on load, the same as font_family above -- NOT validated
	// against theme_available_names. That was tried and reverted: available
	// names come from a directory read (themes_dir()/os.read_all_directory_by_path)
	// that degrades to just the two built-ins on any failure, transient or
	// not (a OneDrive/enterprise-roaming lock on the Roaming %APPDATA% tree,
	// a momentary AV hold), so validating here meant a passing custom theme
	// name could be silently and PERMANENTLY discarded by the next
	// settings_save -- any zoom step, any split-divider drag. theme_resolve
	// already falls back to Dark for whatever it can't resolve, by design;
	// that is where an unresolvable name degrades, not here.
	theme_name:      string,
}

// Families present on this machine, in the curated order. Recomputed when the
// settings page opens rather than at startup: it is a handful of file-exists
// checks, but none of them are needed to draw the first frame.
font_choices: [dynamic]string

// Whether font_choices already includes the scan. Without it, the two call
// sites above would rebuild the list every frame once the worker landed --
// cheap, but it would also reset the list while someone is stepping it.
font_choices_scanned: bool

// The system scan, off the main thread.
//
// Wyatt chose: the curated list shows immediately and the scanned families join
// it when the worker lands (2026-08-04). So this is deliberately NOT waited on
// anywhere -- font_choices_refresh reports whatever is ready, and the list grows
// once. Nothing blocks, and the first open of the font page is as fast as it was
// before enumeration existed.
//
// `done` is the only cross-thread state and has a single writer, matching the
// pattern find.odin's search worker already uses (see its comment on why an
// atomic bool needs no lock here). `results` is written BEFORE done is set and
// read only after, so the store-release/load-acquire pair orders it.
@(private = "file")
Font_Scan :: struct {
	th:      ^thread.Thread,
	results: []plat.Scanned_Family,
	done:    bool,
	started: bool,
}
@(private = "file")
g_font_scan: Font_Scan

@(private = "file")
font_scan_worker :: proc() {
	g_font_scan.results = plat.font_scan(context.allocator)
	intrinsics.atomic_store(&g_font_scan.done, true)
}

// Start the scan if it has not run. Called from the surfaces that offer a font
// list, so a session that never opens one never pays for it.
font_scan_kick :: proc() {
	if g_font_scan.started {return}
	g_font_scan.started = true
	g_font_scan.th = thread.create_and_start(font_scan_worker)
}

// Has the list grown since the last refresh? The font page polls this so it can
// rebuild once rather than every frame.
font_scan_landed :: proc() -> bool {
	return intrinsics.atomic_load(&g_font_scan.done)
}

font_choices_refresh :: proc() {
	clear(&font_choices)
	font_choices_scanned = font_scan_landed()
	for f in plat.FONT_FAMILIES {
		if plat.font_family_available(f) {append(&font_choices, f.name)}
	}
	// Then anything the scan found that the curated table does not already name.
	// CURATED FIRST AND CURATED WINS: those entries carry exact bold/italic/
	// bolditalic files, which is what lets text_load_family use a real face
	// instead of synthesising emphasis. A scanned duplicate would offer the same
	// family with whatever the name table happened to say -- the same choice, with
	// less behind it.
	if font_scan_landed() {
		// Hand the results to platform on THIS thread, so find_family can turn a
		// scanned name into files when one is picked. Without it the name appears
		// in the list and loading it silently falls back to Consolas.
		plat.font_scan_publish(g_font_scan.results)
		for sf in g_font_scan.results {
			dup := false
			for existing in font_choices {
				if strings.equal_fold(existing, sf.name) {dup = true;break}
			}
			if !dup {append(&font_choices, sf.name)}
		}
	}
	if len(font_choices) == 0 {append(&font_choices, "Consolas")}
}

// The Font_Family a name resolves to, curated entry preferred. Returns ok=false
// for a name from neither source, which is how an unresolvable settings.txt value
// degrades -- text_load_family's own find_family fallback then applies.
font_family_for :: proc(name: string) -> (plat.Font_Family, bool) {
	for f in plat.FONT_FAMILIES {
		if strings.equal_fold(f.name, name) {return f, true}
	}
	if font_scan_landed() {
		for sf in g_font_scan.results {
			if strings.equal_fold(sf.name, name) {
				return plat.Font_Family {
						name = sf.name,
						regular = sf.regular,
						bold = sf.bold,
						italic = sf.italic,
						bolditalic = sf.bolditalic,
						idx = sf.idx,
					},
					true
			}
		}
	}
	return {}, false
}

// What the Preview font row offers: every INSTALLED proportional face, then the
// editor's own family last.
//
// Built fresh rather than cached like font_choices, because it is short (four
// entries at most) and is only walked when the row is stepped -- a cache would
// be a second thing to invalidate for no measurable gain.
//
// The editor's family is offered because §9.3 asks for it in as many words --
// "for people who want the preview to match the source" -- and it is LAST
// because it is the deliberate-departure option, not the default.
preview_font_choices :: proc(allocator := context.allocator) -> []string {
	out := make([dynamic]string, 0, 8, allocator)
	for f in plat.BODY_FAMILIES {
		if plat.font_family_available(f) {append(&out, f.name)}
	}
	// The mono family the document is using, whatever it is right now -- not a
	// hardcoded "Consolas", or picking it would silently change the preview when
	// the editor font changed.
	append(&out, g_editor_font_name)
	return out[:]
}

// The editor's current document family, for the Preview font row above. Mirrored
// here on every settings_apply so the row does not have to reach into a
// Render_Ctx it is not given.
@(private = "file")
g_editor_font_name := "Consolas"

// Load the chosen preview face. Its own proc because the Body chain has to be
// reloaded (four faces) and the atlas reset, which is exactly what
// settings_apply_font does for the document face -- and for the same reason it
// must not run mid-layout.
settings_apply_preview_font :: proc(rc: ^Render_Ctx) {
	s := rc.app.settings
	// "Editor font" is stored as the family's own name, so an unknown name here
	// is a settings file from a machine with a font this one lacks --
	// text_load_body_face falls through to the curated order rather than failing,
	// which is the same degradation find_family already documents.
	rc.text.body_pref = s.preview_font
	plat.text_load_body_face(rc.text)
	plat.text_reset_atlas(rc.text) // px-sized glyphs from the OLD face are wrong now
	// No explicit preview invalidation: the layout cache keys on
	// plat.text_face_gen (markdown.odin), which text_load_family bumps whenever a
	// chain is replaced -- so every cached advance measured against the previous
	// face misses on the next frame by construction. Calling something here as
	// well would be a second mechanism for one invariant.
}

font_choice_index :: proc(name: string) -> int {
	for n, i in font_choices {
		if n == name {return i}
	}
	return 0
}

settings_default :: proc() -> Settings {
	return Settings {
		restore_session = true,
		show_menu_bar = true,
		wrap_default = false,
		font_size = int(BASE_PX_96),
		zoom_pct = ZOOM_DEFAULT,
		tab_width = plat.TAB_WIDTH_DEFAULT,
		reflow_col = REFLOW_COL_DEFAULT,
		font_family = "Consolas",
		font_style = .Regular,
		ui_font_family = "Cascadia Mono",
		link_style = .Hover,
		split_frac = SPLIT_DEFAULT,
		md_default = .Off,
		table_default = false,
		table_header_mode = .Auto, // judge each file on its own bytes until told otherwise
		md_column = .Centre, // Obsidian's own default: a centred 700px column (6dr)
		remember_views = true, // remembering is on by default; the toggle pins it
		caret_blink = true, // spec §8's 500ms blink; the setting exists to turn it OFF
		current_line = false, // spec §8: "off by default"
		gutter = false, // spec §8: "off by default"
		preview_font = "", // no preference: BODY_FAMILIES' order decides (Segoe UI, then the serifs)
		// A NEW settings file follows Windows (UI spec 1.6). An existing one
		// keeps the theme it names, and one written before this default existed
		// (no theme_name line) keeps the Dark it always meant: settings_load.
		theme_name = THEME_FOLLOW_WINDOWS,
	}
}

@(private = "file")
settings_path :: proc() -> (string, bool) {
	dir, ok := session_dir() // honours NEWTPAD_SESSION_DIR, so tests stay isolated
	if !ok {
		return "", false
	}
	return fmt.tprintf("%s%csettings.txt", dir, '\\'), true
}

// The single reading of `tab_width`, called by BOTH settings_load and
// settings_save so the two ends cannot disagree about what a value means.
//
// 0 is "never set" -- a struct built before the field existed, a truncated
// settings.txt, a hand edit -- and resolves to the DEFAULT, not to
// TAB_WIDTH_MIN. Same reasoning as zoom_pct's `if == 0` one line above the save
// call, with teeth: a 0 clamped up to 1 makes every tab in every document one
// cell wide, which reads as the app silently changing a setting rather than as
// a default being applied. Anything else is a real choice and is clamped into
// range.
//
// Two sides normalising the same value differently is exactly the bug this
// replaces: save wrote 4 for a struct 0 while load turned a disk 0 into 1, so a
// file the save side would never have produced still had to be read, and was
// read the other way.
@(private = "file")
tab_width_normalise :: proc(n: int) -> int {
	if n == 0 {return plat.TAB_WIDTH_DEFAULT}
	return clamp(n, plat.TAB_WIDTH_MIN, plat.TAB_WIDTH_MAX)
}

// Hand-parsed `key value` lines, the same shape session.txt already uses.
// Unknown keys are ignored rather than fatal, so an older build reading a newer
// file degrades instead of failing.
settings_load :: proc() -> Settings {
	s := settings_default()
	path, ok := settings_path()
	if !ok {
		return s
	}
	data, err := plat.file_read_all(path, context.temp_allocator)
	if !err {
		return s
	}
	// The file exists, so this is not a new install: Follow Windows is the
	// default for a NEW settings file only (UI spec 1.6), and a file with no
	// theme_name line was written when the default was Dark.
	s.theme_name = "Dark"
	for line in strings.split_lines(string(data), context.temp_allocator) {
		parts := strings.split_n(strings.trim_space(line), " ", 2, context.temp_allocator)
		if len(parts) < 2 {continue}
		switch parts[0] {
		case "restore_session":
			s.restore_session = parts[1] == "1"
		case "wrap_default":
			s.wrap_default = parts[1] == "1"
		case "font_size":
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.font_size = clamp(n, FONT_SIZE_MIN, FONT_SIZE_MAX)
			}
		case "zoom_pct":
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.zoom_pct = clamp(n, ZOOM_STEPS[0], ZOOM_STEPS[len(ZOOM_STEPS) - 1])
			}
		case "tab_width":
			// Through the same normaliser the save side uses, deliberately: a 0
			// has to mean the same thing coming in as it does going out.
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.tab_width = tab_width_normalise(n)
			}
		case "reflow_col":
			// Same normaliser both ways, for the reason tab_width's comment above
			// gives: a 0 -- or a settings.txt written by an older build, which has
			// no such line at all -- has to mean the same thing coming in as it
			// does going out, and here that is the default rather than a paragraph
			// reflowed onto one column.
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.reflow_col = reflow_col_normalise(n)
			}
		case "font_family":
			s.font_family = strings.clone(parts[1])
		case "show_menu_bar":
			s.show_menu_bar = parts[1] != "0"
		case "ui_font_family":
			s.ui_font_family = strings.clone(parts[1])
		case "font_style":
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(plat.Font_Style)) {
				s.font_style = plat.Font_Style(n)
			}
		case "link_style":
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(Link_Style)) {
				s.link_style = Link_Style(n)
			}
		case "md_default":
			// Range-checked like font_style/link_style above: an out-of-range integer
			// (hand-edited, or a future build with more modes) degrades to the
			// default rather than becoming an invalid enum value every switch on
			// Md_Mode would then have to defend against.
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(Md_Mode)) {
				s.md_default = Md_Mode(n)
			}
		case "table_default":
			s.table_default = parts[1] == "1"
		case "table_header_mode":
			// Range-checked for the same reason md_default above is: a value from a
			// hand-edited or newer file degrades to Auto rather than becoming an
			// invalid enum every switch on it would have to defend against.
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(Table_Header_Mode)) {
				s.table_header_mode = Table_Header_Mode(n)
			}
		case "md_column":
			// Range-checked exactly as table_header_mode above is, and for the same
			// reason: a value from a hand-edited or newer settings file degrades to
			// Full rather than becoming an invalid enum that md_content_span's switch
			// would have to defend against.
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(Md_Column)) {
				s.md_column = Md_Column(n)
			}
		case "caret_blink":
			s.caret_blink = parts[1] == "1"
		case "current_line":
			s.current_line = parts[1] == "1"
		case "gutter":
			s.gutter = parts[1] == "1"
		case "preview_font":
			s.preview_font = strings.clone(parts[1])
		case "remember_views":
			s.remember_views = parts[1] == "1"
		case "field_wrap_types":
			s.field_wrap_types = field_wrap_types_normalise(parts[1])
		case "split_frac":
			// Clamp here too, not just on save: a hand-edited or corrupted file could
			// carry a value that never went through the drag's own clamp.
			if n, pok := strconv.parse_f32(parts[1]); pok {
				s.split_frac = clamp(n, SPLIT_MIN, SPLIT_MAX)
			}
		case "theme_name":
			// Cloned unconditionally, same as font_family above -- see the
			// Settings.theme_name field comment for why an availability check
			// here is actively harmful rather than merely redundant.
			s.theme_name = strings.clone(parts[1])
		}
	}
	return s
}

// The on-disk form, without the disk. Split out of settings_save so a test can
// ask WHICH key a row changed rather than only whether something did -- see
// settingstest's per-row identity check, which exists because an id-keyed switch
// makes reordering safe and therefore makes a mistyped id the new way to get a
// row wrong.
settings_serialize :: proc(s: Settings, allocator := context.temp_allocator) -> string {
	// Normalise on the way out as well as in. A zero-valued field reaching disk
	// would come back clamped to the minimum, which is a silent setting change
	// rather than the default it was meant to be.
	s := s
	s.font_size = clamp(s.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX)
	if s.zoom_pct == 0 {s.zoom_pct = ZOOM_DEFAULT}
	s.zoom_pct = clamp(s.zoom_pct, ZOOM_STEPS[0], ZOOM_STEPS[len(ZOOM_STEPS) - 1])
	s.tab_width = tab_width_normalise(s.tab_width)
	s.reflow_col = reflow_col_normalise(s.reflow_col)
	// Zero means "never set" (a literal built without this field, or a struct
	// that predates it) rather than a deliberate 0.0 fraction, which SPLIT_MIN
	// would silently misrepresent as a real user choice.
	if s.split_frac == 0 {s.split_frac = SPLIT_DEFAULT}
	s.split_frac = clamp(s.split_frac, SPLIT_MIN, SPLIT_MAX)
	body := fmt.tprintf(
		"newtpad-settings 1\nrestore_session %d\nshow_menu_bar %d\nwrap_default %d\nfont_size %d\nzoom_pct %d\ntab_width %d\nreflow_col %d\nfont_family %s\nfont_style %d\nui_font_family %s\nlink_style %d\nsplit_frac %.4f\nmd_default %d\ntable_default %d\ntable_header_mode %d\nmd_column %d\nremember_views %d\ncaret_blink %d\ncurrent_line %d\ngutter %d\npreview_font %s\ntheme_name %s\nfield_wrap_types %s\n",
		1 if s.restore_session else 0,
		1 if s.show_menu_bar else 0,
		1 if s.wrap_default else 0,
		s.font_size,
		s.zoom_pct,
		s.tab_width,
		s.reflow_col,
		s.font_family if s.font_family != "" else "Consolas",
		int(s.font_style),
		s.ui_font_family if s.ui_font_family != "" else "Cascadia Mono",
		int(s.link_style),
		s.split_frac,
		int(s.md_default),
		1 if s.table_default else 0,
		int(s.table_header_mode),
		int(s.md_column),
		1 if s.remember_views else 0,
		1 if s.caret_blink else 0,
		1 if s.current_line else 0,
		1 if s.gutter else 0,
		s.preview_font,
		s.theme_name if s.theme_name != "" else THEME_FOLLOW_WINDOWS,
		s.field_wrap_types,
	)
	return strings.clone(body, allocator)
}

settings_save :: proc(s: Settings) -> bool {
	path, ok := settings_path()
	if !ok {
		return false
	}
	body := settings_serialize(s)

	return plat.file_write_atomic(path, transmute([]u8)body)
}

// --- the page ---

// A row's STABLE identity, independent of where it sits in the list.
//
// settings_draw and settings_toggle_row both used to switch on the row's INDEX,
// which is why SETTINGS_ROWS carried a comment forbidding insertion -- appending
// was safe, inserting silently gave every later row someone else's value and
// someone else's toggle. That made the list un-groupable: UI spec 11 wants rows
// under SESSION / APPEARANCE / EDITOR / VIEWS, and grouping means reordering.
//
// Switching on this instead makes the order free. A row can move anywhere and
// its behaviour follows it, and the compiler now checks the switches are total.
Setting_Id :: enum u8 {
	Restore_Session,
	Wrap_Default,
	Zoom,
	Show_Links,
	Md_Default,
	Table_Default,
	Remember_Views,
	Theme,
	Tab_Width,
	Ui_Font,
	Gutter,
	Caret_Blink,
	Current_Line,
	Preview_Font,
	Show_Menu_Bar,
	Reflow_Col,
}

Setting_Row :: struct {
	id:    Setting_Id,
	// The group header drawn ABOVE this row, or "" to continue the group above.
	// UI spec 11: 11.5px, uppercase, 0.1em tracking, text_muted.
	group: string,
	label: string,
	help:  string,
}

// Font lives under Edit > Font, not here: it is something you reach for while
// working, not a preference you set once. These are the set-and-forget ones.
SETTINGS_ROWS := []Setting_Row {
	// GROUPED, not appended. Reordering was impossible while the switches keyed on
	// the index -- see Setting_Id. The groups are UI spec 11's, plus EDITOR, which
	// the mockup does not have because it does not carry Newtpad's editor rows.
	{.Restore_Session, "Session", "Restore session on launch", "Reopen the tabs you had open, including unsaved ones"},
	{.Remember_Views, "", "Remember last view used", "Toggling a view updates the two defaults below; off pins them"},

	{.Theme, "Appearance", "Theme", "Dark, Light, or a custom .theme file placed in the themes folder"},
	{.Ui_Font, "", "Interface font", "Tabs, menus, settings and the status bar; the document keeps its own font"},
	{.Preview_Font, "", "Preview font", "The markdown preview's body face; Editor font makes it match the source"},
	{.Zoom, "", "Zoom", "Ctrl+= / Ctrl+- / Ctrl+0 anywhere"},
	{.Show_Menu_Bar, "", "Show menu bar", "When off, Alt reveals it and the rail's button opens the same menus"},

	{.Wrap_Default, "Editor", "Word wrap new documents", "Long lines fold to the window width instead of running off"},
	{.Tab_Width, "", "Tab width", "Columns a Tab advances to; Left/Right adjust, Enter resets to 4"},
	{.Reflow_Col, "", "Reflow column", "Width Reflow Paragraph wraps to; the editor's own wrap follows the window"},
	{.Gutter, "", "Line numbers", "A gutter down the left; the current line's number stands out"},
	{.Caret_Blink, "", "Blink the caret", "A steady caret is easier on some eyes; the blink is 500ms"},
	{.Current_Line, "", "Highlight the current line", "A 3% tint on the line the caret is on"},
	{.Show_Links, "", "Show links", "When URLs and paths are highlighted (Ctrl+click always opens)"},

	{.Md_Default, "Views", "Markdown default view", "Applied when a .md/.markdown file opens fresh (Ctrl+M cycles)"},
	{.Table_Default, "", "Table default view", "Applied when a .csv/.tsv file opens fresh (Ctrl+T toggles)"},
}

settings_row_count :: proc() -> int {return len(SETTINGS_ROWS)}

// Where a row currently sits. For callers that need to DRIVE a specific row --
// tests, and any future command that jumps to one -- so they name the row they
// mean instead of its position. settingstest used to assert "row 8 is Tab
// width" and then drive index 8; after the regrouping that stayed true by
// coincidence, which is the least useful way for an assertion to pass.
settings_row_index :: proc(id: Setting_Id) -> int {
	for r, i in SETTINGS_ROWS {
		if r.id == id {return i}
	}
	return -1
}

// Rows that fit in height `h` starting at row `from`, given the fixed row
// height `rowh` -- the settings-page analogue of menu.odin's rows_fitting.
// Reused rather than reinvented (IMPORTANT 3 in the final review named this
// explicitly): all settings rows are the same height, so this collapses to a
// bound division, but keeping the same accumulate-until-it-doesn't-fit shape
// as the dropdown's version means a future row of different height costs
// nothing extra here, and settings_draw and this proc can never disagree
// about what fits because there is only the one computation.
// The header strip above a row that opens a group, or 0. UI spec 11's
// `padding 2px 28px 6px` plus the cap-height line itself.
SETTINGS_GROUP_H_96 :: f32(26)

// A row's FULL height, its group header included. ONE producer -- the fitting
// walk, the scroll resolver and the draw all ask it, so a header cannot take
// space in one and not the others. Without that, a scrolled list would place its
// rows a header's worth off from where the selection thought they were.
settings_row_h :: proc(i: int, rowh: f32) -> f32 {
	if i < 0 || i >= len(SETTINGS_ROWS) {return rowh}
	return rowh + (sx(SETTINGS_GROUP_H_96) if SETTINGS_ROWS[i].group != "" else 0)
}

settings_rows_fitting :: proc(from: int, h, rowh: f32) -> (count: int) {
	used := f32(0)
	for i := from; i < settings_row_count(); i += 1 {
		rh := settings_row_h(i, rowh)
		if used + rh > h {return}
		used += rh
		count += 1
	}
	return
}

// Scroll `top` the minimum needed to keep `row` visible. Mirrors
// menu_resolve_top exactly -- grow `top` one row at a time until the
// selected row falls inside the run settings_rows_fitting says is visible.
settings_resolve_top :: proc(top, row: int, h, rowh: f32) -> int {
	t := top
	if row < t {t = row}
	for {
		n := settings_rows_fitting(t, h, rowh)
		if n == 0 {break}
		if row < t + n {break}
		t += 1
	}
	return clamp(t, 0, max(0, settings_row_count() - 1))
}

// Geometry of the row list: where it starts (below the page header), and how
// much vertical room it has before the version string. The one place both
// numbers come from, so settings_draw and a test asking "does everything fit"
// read the same values instead of each hardcoding its own copy of the header
// height and footer reservation -- which is exactly how the 8th row's help
// text ended up overprinting the version string: the row loop grew but
// nothing that used height - sx(24) as a bottom bound ever heard about it.
settings_list_bounds :: proc(height: f32) -> (y0, avail_h: f32) {
	y0 = CHROME_TOP + sx(40) + sx(56) // header title + subtitle, then the gap before row 0
	// The version string's baseline sits at height - sx(24); reserve its own
	// line height plus a gap above that, so the last visible row's help text
	// (drawn sx(16) below its label, still inside its rowh slot) can never
	// reach far enough down to touch it.
	avail_h = max(0, (height - sx(24) - sx(20)) - y0)
	return
}

// Caches holding measurements denominated in CELLS, on every open document.
//
// metrics_recompute and text_reset_atlas between them cover everything measured
// in PIXELS -- that is what a font or zoom change moves, and it is why those two
// were enough until tab width became configurable. A tab-width change moves the
// cell counts themselves, and neither of these two caches is keyed on anything
// that notices:
//
//   - doc.md_table is keyed on doc.revision, which only an edit bumps.
//   - doc.table_widths is cleared only by edits and by entering/leaving the grid.
//
// So without this, changing Tab width from 4 to 8 with a markdown preview or a
// CSV grid open leaves the columns sized against the old tab stops until the
// next edit: text overhangs its column, and the alignment padding is computed
// against a width the column was never sized for.
@(private = "file")
cell_caches_invalidate :: proc(app: ^App) {
	for d in app.docs { 	// slot array: nil is a closed tab
		if d == nil {continue}
		clear(&d.table_widths) // table_draw refits when it is empty
		for &c in d.md_table {c.valid = false}
		// The third cell-denominated cache, and the one two earlier passes
		// missed: doc_cursor_col keys only on (cursor, pt.length), so with the
		// caret sitting after a mid-line tab the status bar keeps reporting the
		// old Col N until the caret moves. Cosmetic and self-correcting, but it
		// is the same class as the two above and belongs in the same place.
		d.status_col_valid = false
	}
}

// Apply a setting change that affects live state.
settings_apply :: proc(rc: ^Render_Ctx) {
	s := rc.app.settings
	// Zoom multiplies the preferred size; the DPI scale is applied on top of the
	// result inside metrics_recompute.
	BASE_PX = f32(clamp(s.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX)) * f32(s.zoom_pct) / 100
	// Before the invalidation below, not after: every cached cell measurement on
	// a line with a tab is wrong once the spacing moves, so the reset has to be
	// the last thing that happens. text_set_tab_width clamps, so a 0 arriving
	// from a struct that predates the field cannot reach the measuring loops.
	//
	// Read the effective width on both sides of the write rather than comparing
	// s.tab_width to itself: text_set_tab_width clamps, so 0, -5 and 99 are all
	// no-ops against an already-clamped value and must not cost a walk of every
	// open document on every zoom step.
	tab_before := plat.text_tab_width(rc.text)
	plat.text_set_tab_width(rc.text, s.tab_width)
	if plat.text_tab_width(rc.text) != tab_before {cell_caches_invalidate(rc.app)}
	metrics_recompute(rc)
	plat.text_reset_atlas(rc.text) // px changed: cached glyphs are the wrong size
}

// Step the zoom. dir 0 resets to 100%.
zoom_adjust :: proc(rc: ^Render_Ctx, dir: int) {
	s := &rc.app.settings
	if dir == 0 {
		s.zoom_pct = ZOOM_DEFAULT
	} else {
		i := clamp(zoom_step_index(s.zoom_pct) + dir, 0, len(ZOOM_STEPS) - 1)
		s.zoom_pct = ZOOM_STEPS[i]
	}
	settings_apply(rc)
	settings_save(s^)
}

settings_toggle_row :: proc(rc: ^Render_Ctx, row, dir: int) {
	s := &rc.app.settings
	// A BOOLEAN ROW FLIPS ON ENTER *AND* ON LEFT/RIGHT. It used to answer only
	// Enter (`if dir == 0`), while the page advertises both -- features.md says
	// "Enter activates, Left/Right step a value" -- so pressing an arrow on
	// "Line numbers" did nothing at all and the setting stayed Off. Reported by
	// Wyatt on the newest row, but it was true of all five booleans since the
	// page was written; the new row is only what made someone try.
	//
	// Stepping a two-valued setting in either direction lands on the other value,
	// so direction carries no information here and is deliberately ignored rather
	// than being turned into an Off-is-left/On-is-right rule nothing else follows.
	switch SETTINGS_ROWS[row].id {
	case .Restore_Session:
		s.restore_session = !s.restore_session
	case .Wrap_Default:
		s.wrap_default = !s.wrap_default
	case .Zoom:
		zoom_adjust(rc, dir if dir != 0 else 0) // Enter on this row resets
		return // zoom_adjust already applied and saved
	case .Show_Links:
		n := int(max(Link_Style)) + 1
		step := dir if dir != 0 else 1 // Enter cycles forward; Left/Right step
		s.link_style = Link_Style((int(s.link_style) + step + n) % n)
	case .Md_Default:
		n := int(max(Md_Mode)) + 1
		step := dir if dir != 0 else 1 // Enter cycles forward; Left/Right step
		s.md_default = Md_Mode((int(s.md_default) + step + n) % n)
	case .Table_Default:
		s.table_default = !s.table_default
	case .Remember_Views:
		s.remember_views = !s.remember_views
	case .Theme:
		names := theme_available_names(context.temp_allocator)
		cur := 0
		for n, i in names {
			if n == s.theme_name {
				cur = i
				break
			}
		}
		step := dir if dir != 0 else 1 // Enter cycles forward; Left/Right step
		nn := len(names)
		s.theme_name = strings.clone(names[((cur + step) % nn + nn) % nn])
		g_theme = theme_resolve(s.theme_name)
	case .Ui_Font:
		// Cycled through the same curated, installed-only list the Font screen
		// offers, so the chrome can never land on a family that is not there.
		// The document's font stays on Edit > Font: it is reached while working,
		// where this is set once.
		//
		// FILLED LAZILY HERE, exactly as fontpage.odin does. The list is built by
		// font_choices_refresh, which only ran when the Font PAGE opened -- so
		// opening Settings without ever visiting Font left this row cycling an
		// empty slice and doing nothing, silently, for both Enter and the arrows.
		// The guard below then read as "no fonts installed" when it really meant
		// "nobody has looked yet". Found by the every-row check in settingstest.
		// Start the system scan the first time a font list is shown, and rebuild
		// once when it lands. `scan_merged` is what stops that being every frame.
		font_scan_kick()
		if len(font_choices) == 0 || (font_scan_landed() && !font_choices_scanned) {font_choices_refresh()}
		if len(font_choices) > 0 {
			cur := 0
			for n, i in font_choices {
				if n == s.ui_font_family {
					cur = i
					break
				}
			}
			step := dir if dir != 0 else 1
			s.ui_font_family = font_choices[(cur + step + len(font_choices)) % len(font_choices)]
		}
	case .Reflow_Col:
		// Stepped in FOURS, not ones. The useful range is 60-120 and a user who
		// wants 72 from 80 should not press Left eight times; Enter resets to the
		// default, the affordance Zoom and Tab width already share.
		if dir == 0 {
			s.reflow_col = REFLOW_COL_DEFAULT
		} else {
			s.reflow_col = clamp(s.reflow_col + dir * 4, REFLOW_COL_MIN, REFLOW_COL_MAX)
		}
	case .Tab_Width:
		// Stepped, not cycled: 16 values is too many to reach by pressing Enter,
		// and the useful ones (2, 4, 8) are all within a few Rights of each
		// other. Enter resets to the default instead -- the same affordance the
		// Zoom row already uses.
		if dir == 0 {
			s.tab_width = plat.TAB_WIDTH_DEFAULT
		} else {
			s.tab_width = clamp(s.tab_width + dir, plat.TAB_WIDTH_MIN, plat.TAB_WIDTH_MAX)
		}
	case .Gutter:
		s.gutter = !s.gutter
	case .Caret_Blink:
		s.caret_blink = !s.caret_blink
	case .Show_Menu_Bar:
		s.show_menu_bar = !s.show_menu_bar
	case .Current_Line:
		s.current_line = !s.current_line
	case .Preview_Font:
		// Cycles the installed proportional faces, then the editor's own family.
		// "" is not offered as a choice -- it is the pre-setting state, and a user
		// who has opened this row has expressed a preference, so landing back on
		// "no preference" would read as a font that never appears in the list.
		names := preview_font_choices(context.temp_allocator)
		if len(names) > 0 {
			cur := 0
			for n, i in names {
				if n == s.preview_font {cur = i;break}
			}
			step := dir if dir != 0 else 1
			s.preview_font = strings.clone(names[(cur + step + len(names)) % len(names)])
			settings_apply_preview_font(rc)
		}
	}
	settings_apply(rc)
	settings_save(s^)
}

// Load the chosen family/style. The cell width comes from the new face, so the
// layout metrics and the glyph cache both have to follow.
settings_apply_font :: proc(rc: ^Render_Ctx) {
	s := rc.app.settings
	// .Doc only — the chrome keeps its own typeface, so choosing a font for your
	// text can never make the menus unreadable.
	if !plat.text_load_family(rc.text, s.font_family, s.font_style, .Doc) {
		// Keep the previous face rather than leaving nothing to draw with.
		return
	}
	// The Preview font row offers "the editor's family" as a choice, so it has to
	// know what that is right now rather than assuming Consolas -- otherwise
	// changing the document font would silently leave the preview naming a family
	// nobody is using.
	g_editor_font_name = s.font_family
	metrics_recompute(rc)
}

settings_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, width, height: f32) {
	// Full-window page: cover the content area entirely so no document shows
	// through and it reads as a distinct place, not an overlay.
	rd.rects(dl, []plat.Quad{{pos = {0, CHROME_TOP}, size = {width, height - CHROME_TOP}, color = g_theme[.Bg_Base]}})

	// 28, matching the value column's right inset -- UI spec 11 asks for the same
	// margin on both sides, and the page indenting at 32 while the chrome pads at
	// 8-14 is what made the two halves look unrelated.
	x := sx(28)
	y := CHROME_TOP + sx(40)
	rd.text(dl, "Settings", x, y, UI_PX * 1.4, g_theme[.Text_Primary])
	// "Left/Right adjust" is the fourth hint the 11 mockup carries and this line
	// was missing: Theme, Zoom, Tab width and every other stepped row respond to
	// Left/Right, and nothing on the page said so. Spelled out rather than drawn
	// as the mockup's arrow glyphs, to match the font page's own hint line one
	// screen away ("Esc goes back  Up/Down choose  Left/Right change") -- two
	// screens disagreeing about how to name the same keys is worse than either
	// spelling.
	rd.text(dl, "Esc closes    Up/Down choose    Enter toggles    Left/Right adjust", x, y + sx(22), UI_SMALL_PX, g_theme[.Text_Muted])

	rowh := sx(46)
	y0, avail_h := settings_list_bounds(height)
	// Scroll the minimum needed to keep the selected row visible -- the same
	// pattern menu_draw_dropdown already uses via menu_scroll_to_item, reused
	// rather than reinvented (IMPORTANT 3 in the final review named this
	// explicitly as the preferred fix).
	app.settings_top = settings_resolve_top(app.settings_top, app.settings_row, avail_h, rowh)
	shown := settings_rows_fitting(app.settings_top, avail_h, rowh)
	last := app.settings_top + shown

	y = y0
	for i := app.settings_top; i < last; i += 1 {
		r := SETTINGS_ROWS[i]
		// The group header, in the strip settings_row_h reserved above this row.
		// Drawn even when the row is the first one VISIBLE after scrolling: a
		// header that vanished mid-scroll would leave the rows below it looking
		// like they belonged to whatever group happened to be off-screen.
		if r.group != "" {
			rd.text(dl, strings.to_upper(r.group, context.temp_allocator), x, y + sx(4), UI_SMALL_PX, g_theme[.Text_Muted])
			y += sx(SETTINGS_GROUP_H_96)
		}
		sel := i == app.settings_row
		if sel {
			// A wash PLUS a 2px accent bar, not a full-width band. UI spec 11:
			// "the full-width blue band in the screenshot is the loudest thing on
			// it; a wash plus a bar is unmistakable and quiet". The bar is also
			// what keeps the selection legible for anyone the wash alone is too
			// subtle for -- never colour alone (spec 18, 1.4.1).
			rx, ry := x - sx(12), y - sx(16)
			rw, rh := width - sx(52), rowh - sx(6)
			rd.rects(dl, []plat.Quad {
					{pos = {rx, ry}, size = {rw, rh}, color = g_theme[.Accent_Wash], radius = {RADIUS_ROW, RADIUS_ROW, RADIUS_ROW, RADIUS_ROW}},
					{pos = {rx, ry}, size = {max(2, sx(2)), rh}, color = g_theme[.Accent]},
				},
			)
		}
		rd.text(dl, r.label, x, y, UI_PX, g_theme[.Text_Primary])
		rd.text(dl, r.help, x, y + sx(16), UI_SMALL_PX, g_theme[.Text_Muted])

		val: string
		switch r.id {
		case .Restore_Session:
			val = "On" if app.settings.restore_session else "Off"
		case .Wrap_Default:
			val = "On" if app.settings.wrap_default else "Off"
		case .Zoom:
			val = fmt.tprintf("%d%%", app.settings.zoom_pct)
		case .Show_Links:
			val = link_style_name(app.settings.link_style)
		case .Md_Default:
			val = md_mode_name(app.settings.md_default)
		case .Table_Default:
			val = "Table" if app.settings.table_default else "Off"
		case .Remember_Views:
			val = "On" if app.settings.remember_views else "Off"
		case .Theme:
			val = app.settings.theme_name
		case .Tab_Width:
			val = fmt.tprintf("%d", app.settings.tab_width)
		case .Reflow_Col:
			val = fmt.tprintf("%d", app.settings.reflow_col)
		case .Ui_Font:
			val = app.settings.ui_font_family
		case .Gutter:
			val = "On" if app.settings.gutter else "Off"
		case .Caret_Blink:
			val = "On" if app.settings.caret_blink else "Off"
		case .Current_Line:
			val = "On" if app.settings.current_line else "Off"
		case .Preview_Font:
			val = app.settings.preview_font if app.settings.preview_font != "" else "Auto"
		case .Show_Menu_Bar:
			val = "On" if app.settings.show_menu_bar else "Off"
		}
		// "On" is state, so the accent (as text); any other value is a value, in
		// primary text; Off recedes. v0.117.0 drew every non-Off value in Success
		// green, which D would make a column of clay -- decoration (spec 1.3).
		vc := g_theme[.Text_Primary]
		if val == "On" {vc = g_theme[.Accent_Text]}
		if val == "Off" {vc = g_theme[.Text_Muted]}
		// The selected row's value brightens, per UI spec 11 -- the row you are
		// about to change should say which value you are about to change.
		if sel && val != "Off" {vc = g_theme[.Md_Heading]}
		vx := width - sx(220)
		rd.text(dl, val, vx, y, UI_PX, vc)
		// Show the affordance ON the row: a cycling value gets guillemets, so a
		// row you can step through looks different from one you cannot. Dimmed
		// on the rows that only toggle, which have nowhere to step to.
		if sel {
			cw := plat.text_char_width(t, UI_SMALL_PX)
			cyc := i == 2 || i == 4 || i == 5 || i == 7 || i == 8 || i == 9
			ac := g_theme[.Text_Muted] if cyc else g_theme[.Text_Dim]
			rd.text(dl, "<", vx - sx(18), y, UI_SMALL_PX, ac)
			rd.text(dl, ">", width - sx(40) - cw, y, UI_SMALL_PX, ac)
		}
		y += rowh
	}

	// Say there's more, the same affordance menu_draw_dropdown uses for a
	// clipped dropdown -- silently truncating a scrolled list is what hid
	// Edit > Font there, and a short window with the Theme row selected is
	// exactly the case that would otherwise recur here.
	if app.settings_top > 0 {
		rd.text(dl, "▲ more above", x, y0 - sx(14), UI_SMALL_PX, g_theme[.Text_Muted])
	}
	if last < settings_row_count() {
		rd.text(dl, "▼ more below", x, y0 + avail_h + sx(2), UI_SMALL_PX, g_theme[.Text_Muted])
	}

	// Version, bottom-left — the one always-visible surface for it in the GUI
	// build (there is no console for --version once -subsystem:windows).
	rd.text(dl, fmt.tprintf("Newtpad v%s", NEWTPAD_VERSION), x, height - sx(24), UI_SMALL_PX, g_theme[.Text_Muted])

	// The one setting with a consequence worth stating outright. Anchored off
	// the version string, not off `y` (the last VISIBLE row's bottom) --
	// Restore-session is row 0, so once the list scrolls it can read "off"
	// while off-screen, and this note is about that setting, not about
	// whichever row happens to be on screen right now.
	if !app.settings.restore_session {
		rd.text(dl, "With restore off, unsaved buffers are still kept on disk — they just aren't reopened.",
			x,
			height - sx(44),
			UI_SMALL_PX,
			g_theme[.Accent],
		)
	}
}
