// Layer: program — user settings and the page that edits them.
//
// The page replaces the document view rather than opening a dialog, which is how
// Windows 11 Notepad does it: no second HWND, no modal loop, no dialog DPI
// handling, and Esc closes it like any other mode.
//
// Scope is deliberately narrow (the project rules principle 4: personalization only at
// the edges). Every option here has to earn its place — options are a signal of
// leakage in the core design.
package main

import fmt "src:say"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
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
	// There is no chrome font setting any more: the chrome is Segoe UI Variable Text, or Segoe UI. The old
	// `ui_font_family` key is read and ignored, and no longer written.
	//
	// the UI design / the design's `Menu bar: In title bar / Own row`.
	// false (the default) = File / Edit / View share the title-bar row with the
	// tabs -- the owner's choice, "I personally like the same row"; true = their
	// own 30 px row below it. Stored as `menu_bar_row`.
	//
	// It replaced `show_menu_bar` (v1's "Show menu bar: off" mode, removed): an old file's `show_menu_bar` line is read and ignored, so 0 and 1
	// both land on In title bar -- the menus take 121 px of a row the user already
	// has, and a narrow window folds them into ☰ anyway.
	menu_own_row:    bool,
	link_style:      Link_Style, // when/how clickable links are shown
	split_frac:      f32, // Markdown Split divider position; a global preference (not per-file/per-tab)
	// Remembered per-FAMILY view (not per-extension, not per-file — the owner's call:
	// one default for "markdown-ish" and one for "tabular", learned from the last
	// view used). Applied only on a fresh open (app_apply_view_defaults); session
	// restore carries its own per-tab state and must never be overridden by this.
	md_default:      Md_Mode,
	// The HTML reader's family default: learned and applied on the same
	// terms as md_default, but its own value, so reading Markdown in Read does not
	// open every .html in Read. Zero = .Off = Write. No Settings row (Q1).
	html_default:    Md_Mode,
	table_default:   bool,
	// "Images from the internet": false = Ask (the
	// default: a placeholder, and one click allows a tab for the session), true =
	// Load (every HTML tab in Read or Split loads them as they come into view).
	html_remote_images: bool,
	// settings.txt has a line about the HTML view. A build without it (html_switch.odin)
	// writes such lines back as they were, and never into a new file.
	html_lines:         bool,
	// Whether tabular files tend to have a header row, learned the same way and on
	// the same terms as table_default above: written only while remember_views is
	// on, and only from a file with a path. `Auto` -- the default -- means nothing
	// has been learned and each file is judged on its own bytes
	// (table_detect_headerless). A user whose exports are all headerless answers
	// once instead of once per file.
	table_header_mode: Table_Header_Mode,
	// Where the markdown preview puts its readable column (C7 / W3). Full is the
	// default and means no column at all -- see Md_Column, and the design of the design
	// doc for why that is the state matching Obsidian as the owner actually runs it.
	md_column:         Md_Column,
	// When on, toggling a view updates the defaults above; off turns them into a
	// pin instead of a running average of what you last did.
	remember_views:  bool,
	// About > "Check once a day": at a start, or when the window becomes active,
	// ask GitHub for the latest version. On by default; the manual "Check for updates" works either way.
	update_auto:     bool,
	// The one-time "drawing without graphics acceleration" note has been shown
	// (owner decision D1, gfx_software_note). No settings row: over Remote Desktop
	// every start is software, and a note at each one would be noise.
	gfx_note_shown:  bool,
	// The hint about the filter was shown in a long log, or was not needed (log_hint.odin).
	log_hint_shown:  bool,
	// Field wrap, remembered per TYPE (not per family like the two above): the
	// FILE_TYPES store keys -- "log", "syslog", "lang:<id>" -- that open
	// field-wrapped, comma-joined, most recently set first, at most
	// FIELD_WRAP_TYPES_MAX. Learned and applied only for a type someone named
	// (fields.odin, field_wrap_learn). Kept as written: an unknown key is a
	// removed .lang that may come back, as filetypes.txt keeps them. No settings
	// row.
	field_wrap_types: string,
	// Does the caret blink? The UI design asks for a 500ms blink and this ships it on,
	// but it gets a setting rather than being unconditional: a steady caret is a
	// real accessibility need, and the design's own Reduce-motion row already names the
	// caret as a thing that stops moving when motion is reduced. One of the few
	// options that earns its place against principle 3.
	caret_blink:     bool,
	// The current line's background tint (the UI design: "3% when on"). OFF by
	// default, which is the spec's own choice and principle 1's -- content owns the
	// screen, and a tint on every line the caret visits is chrome that follows you.
	current_line:    bool,
	// The line-number gutter (the UI design: "44px right-aligned + 12px gap, off by
	// default"). Off by default per the spec, and REACHABLE -- it has a settings
	// row and a command, unlike caret_blink and current_line above, which shipped
	// in v0.42.0 with no UI at all and are therefore settable only by hand-editing
	// this file. That is owed work, not a precedent worth copying: a default-off
	// option nobody can turn on has not shipped.
	gutter:          bool,
	// The markdown preview's proportional body face. Empty means
	// "no preference" -- text_load_body_face then walks its curated order, which
	// is what every install did before this existed, so an old settings.txt and a
	// fresh one behave the same. May also name the EDITOR's mono family: the design asks
	// for that option explicitly, "for people who want the preview to match the
	// source", and platform/text.odin's find_family already allows a mono family
	// into the .Body chain (never the reverse, which would put proportional
	// glyphs on the editor's cell grid).
	preview_font:    string,
	// "Dark", "Light", or a custom *.theme file's stem (see theme_resolve).
	// Stored as-is on load, the same as font_family above -- NOT validated
	// against theme_available_names. That was tried and reverted: available
	// names come from a directory read (themes_dir()/plat.folder_entries)
	// that degrades to just the two built-ins on any failure, transient or
	// not (a OneDrive/enterprise-roaming lock on the Roaming %APPDATA% tree,
	// a momentary AV hold), so validating here meant a passing custom theme
	// name could be silently and PERMANENTLY discarded by the next
	// settings_save -- any zoom step, any split-divider drag. theme_resolve
	// already falls back to Dark for whatever it can't resolve, by design;
	// that is where an unresolvable name degrades, not here.
	theme_name:      string,
	// The safe list: servers whose pictures show and whose links open
	// with no question, comma-joined in their normal form (plat.server_normalize),
	// at most TRUSTED_SERVERS_MAX. Added only by the link question's "Always open";
	// removed in Settings ▸ Advanced. Pushed to the platform by trusted_sync.
	trusted_servers: string,
}

// Families present on this machine, in the curated order. Recomputed when the
// settings page opens rather than at startup: it is a handful of file-exists
// checks, but none of them are needed to draw the first frame.
font_choices: [dynamic]string

// The system scan, off the main thread.
//
// the owner chose: the curated list shows immediately and the scanned families join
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
@(optimization_mode = "favor_size")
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
	if font_scan_landed() {
		// Hand the results to platform on THIS thread, so find_family can turn a
		// scanned name into files when one is picked. Without it the name appears
		// in the list and loading it silently falls back to Consolas.
		plat.font_scan_publish(g_font_scan.results)
		font_choices_refresh_from(g_font_scan.results)
	} else {
		font_choices_refresh_from(nil)
	}
}

// The list from the curated table plus `scanned` (a scan's results; sheettest
// passes a second scan of its own).
font_choices_refresh_from :: proc(scanned: []plat.Scanned_Family) {
	clear(&font_choices)
	for f in plat.FONT_FAMILIES {
		if plat.font_family_available(f) {append(&font_choices, f.name)}
	}
	// Then anything the scan found that the curated table does not already name.
	// CURATED WINS: those entries carry exact bold/italic/bolditalic files, which
	// is what lets text_load_family use a real face instead of synthesizing
	// emphasis. A scanned duplicate would offer the same family with whatever the
	// name table happened to say -- the same choice, with less behind it.
	for sf in scanned {
		dup := false
		for existing in font_choices {
			if strings.equal_fold(existing, sf.name) {dup = true;break}
		}
		if !dup {append(&font_choices, sf.name)}
	}
	if len(font_choices) == 0 {append(&font_choices, "Consolas")}
	// ONE ORDER, whatever the scan's: plat.font_scan returns its families in a
	// map's iteration order, which changes from one start to the next (the map's
	// seed is its address). Unsorted, row 6 of the Text font list was MingLiU in one
	// instance and MS Gothic in the next. Case-insensitive, and
	// stable so two names that differ only in case keep the curated one first.
	slice.stable_sort_by(font_choices[:], proc(a, b: string) -> bool {
		return font_name_less(a, b)
	})
}

// a < b, case-folded byte by byte (font family names are ASCII in practice; a
// non-ASCII byte sorts by its value).
font_name_less :: proc(a, b: string) -> bool {
	low :: proc(c: u8) -> u8 {return c + 32 if c >= 'A' && c <= 'Z' else c}
	for i in 0 ..< min(len(a), len(b)) {
		x, y := low(a[i]), low(b[i])
		if x != y {return x < y}
	}
	return len(a) < len(b)
}

// (preview_font_choices, the old Preview font row's cycle through every body
// face and then the editor's own, went with Hearth batch 8: the Reading font
// is Sans / Serif now, spec and the design, and an older saved family is kept
// as a third segment -- settings_sheet.odin's sheet_reading_seg.)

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
		wrap_default = false,
		font_size = int(BASE_PX_96),
		zoom_pct = ZOOM_DEFAULT,
		tab_width = plat.TAB_WIDTH_DEFAULT,
		reflow_col = REFLOW_COL_DEFAULT,
		font_family = "Consolas",
		font_style = .Regular,
		link_style = .Hover,
		split_frac = SPLIT_DEFAULT,
		md_default = .Off,
		table_default = false,
		table_header_mode = .Auto, // judge each file on its own bytes until told otherwise
		md_column = .Center, // Obsidian's own default: a centered 700px column (6dr)
		remember_views = true, // remembering is on by default; the toggle pins it
		update_auto = true, // owner decision 2: check at start, then ask
		caret_blink = true, // spec's 500ms blink; the setting exists to turn it OFF
		current_line = false, // spec: "off by default"
		gutter = false, // spec: "off by default"
		preview_font = "", // no preference: BODY_FAMILIES' order decides (Segoe UI, then the serifs)
		// A NEW settings file follows Windows. An existing one
		// keeps the theme it names, and one written before this default existed
		// (no theme_name line) keeps the Dark it always meant: settings_load.
		theme_name = THEME_FOLLOW_WINDOWS,
	}
}

@(optimization_mode = "favor_size")
settings_path :: proc() -> (string, bool) {
	// The root, not this process's store: settings are shared by every window,
	// a torn-off one or another Windows session's.
	dir, ok := session_root() // honors NEWTPAD_SESSION_DIR, so tests stay isolated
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
// Two sides normalizing the same value differently is exactly the bug this
// replaces: save wrote 4 for a struct 0 while load turned a disk 0 into 1, so a
// file the save side would never have produced still had to be read, and was
// read the other way.
@(private = "file")
tab_width_normalize :: proc(n: int) -> int {
	if n == 0 {return plat.TAB_WIDTH_DEFAULT}
	return clamp(n, plat.TAB_WIDTH_MIN, plat.TAB_WIDTH_MAX)
}

// Hand-parsed `key value` lines, the same shape session.txt already uses.
// Unknown keys are ignored rather than fatal, so an older build reading a newer
// file degrades instead of failing.
@(optimization_mode = "favor_size")
settings_load :: proc() -> Settings {
	path, ok := settings_path()
	if !ok {return settings_default()}
	data, read := plat.file_read_all(path, context.temp_allocator)
	if !read {return settings_default()}
	return settings_parse(string(data))
}

// Will the NEXT start restore the session? Read from the file, now: another window of
// this user can have changed it since this one read it, and so can any editor. `known`
// is false when the file is there and cannot be read. No file, or one without the line, is
// an answer too, the default -- but only after the last look: a save of the settings takes
// the name away for up to 3 ms, and an editor can empty the file before it writes it.
settings_restore_next :: proc() -> (restore, known: bool) {
	path, ok := settings_path()
	if !ok {return false, false}
	context.allocator = context.temp_allocator // settings_parse clones the font names
	for try in 0 ..< 3 {
		if try > 0 {time.sleep(20 * time.Millisecond)} // a scanner's open is brief
		last := try == 2
		if data, read := plat.file_read_all(path); read {
			s := string(data)
			said := strings.contains(s, "restore_session 0") || strings.contains(s, "restore_session 1")
			if said || last {return settings_parse(s).restore_session, true}
		} else if st, why := plat.file_stamp_why(path); last && !st.ok && why == .Not_Found {
			return settings_default().restore_session, true
		}
	}
	return false, false
}

@(private = "file")
@(optimization_mode = "favor_size")
settings_parse :: proc(data: string) -> Settings {
	s := settings_default()
	// The file exists, so this is not a new install: Follow Windows is the
	// default for a NEW settings file only, and a file with no
	// theme_name line was written when the default was Dark.
	s.theme_name = "Dark"
	for line in strings.split_lines(data, context.temp_allocator) {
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
			// Through the same normalizer the save side uses, deliberately: a 0
			// has to mean the same thing coming in as it does going out.
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.tab_width = tab_width_normalize(n)
			}
		case "reflow_col":
			// Same normalizer both ways, for the reason tab_width's comment above
			// gives: a 0 -- or a settings.txt written by an older build, which has
			// no such line at all -- has to mean the same thing coming in as it
			// does going out, and here that is the default rather than a paragraph
			// reflowed onto one column.
			if n, pok := strconv.parse_int(parts[1]); pok {
				s.reflow_col = reflow_col_normalize(n)
			}
		case "font_family":
			s.font_family = strings.clone(parts[1])
		case "menu_bar_row":
			s.menu_own_row = parts[1] == "1"
		case "show_menu_bar":
		// The v1 setting: read and ignored. Both
		// values migrate to In title bar, the default; it is not written back.
		case "ui_font_family":
		// Ignored on load: the Interface font setting is gone and
		// the chrome face is fixed. Named here so the key reads as known, not lost.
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
		case "html_default":
			s.html_lines = true
			// Range-checked like md_default above.
			if n, pok := strconv.parse_int(parts[1]); pok && n >= 0 && n <= int(max(Md_Mode)) {
				s.html_default = Md_Mode(n)
			}
		case "table_default":
			s.table_default = parts[1] == "1"
		case "html_remote_images":
			s.html_lines = true
			s.html_remote_images = parts[1] == "1"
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
		case "update_auto":
			s.update_auto = parts[1] == "1"
		case "gfx_note_shown":
			s.gfx_note_shown = parts[1] == "1"
		case "log_hint_shown":
			s.log_hint_shown = parts[1] == "1"
		case "field_wrap_types":
			s.field_wrap_types = field_wrap_types_normalize(parts[1])
		case "trusted_servers":
			// Every entry through the server normalizer: a hand-edited name in another
			// case, a duplicate or something that is not a name is dropped or folded.
			s.trusted_servers = trusted_normalize(parts[1])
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
			s.theme_name = strings.clone(theme_name_now(parts[1]))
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
	// Normalize on the way out as well as in. A zero-valued field reaching disk
	// would come back clamped to the minimum, which is a silent setting change
	// rather than the default it was meant to be.
	s := s
	s.font_size = clamp(s.font_size, FONT_SIZE_MIN, FONT_SIZE_MAX)
	if s.zoom_pct == 0 {s.zoom_pct = ZOOM_DEFAULT}
	s.zoom_pct = clamp(s.zoom_pct, ZOOM_STEPS[0], ZOOM_STEPS[len(ZOOM_STEPS) - 1])
	s.tab_width = tab_width_normalize(s.tab_width)
	s.reflow_col = reflow_col_normalize(s.reflow_col)
	// Zero means "never set" (a literal built without this field, or a struct
	// that predates it) rather than a deliberate 0.0 fraction, which SPLIT_MIN
	// would silently misrepresent as a real user choice.
	if s.split_frac == 0 {s.split_frac = SPLIT_DEFAULT}
	s.split_frac = clamp(s.split_frac, SPLIT_MIN, SPLIT_MAX)
	body := fmt.tprintf(
		"newtpad-settings 1\nrestore_session %d\nmenu_bar_row %d\nwrap_default %d\nfont_size %d\nzoom_pct %d\ntab_width %d\nreflow_col %d\nfont_family %s\nfont_style %d\nlink_style %d\nsplit_frac %.4f\nmd_default %d\ntable_default %d\ntable_header_mode %d\nmd_column %d\nremember_views %d\ncaret_blink %d\ncurrent_line %d\ngutter %d\npreview_font %s\ntheme_name %s\nfield_wrap_types %s\n%strusted_servers %s\nupdate_auto %d\ngfx_note_shown %d\nlog_hint_shown %d\n",
		1 if s.restore_session else 0,
		1 if s.menu_own_row else 0,
		1 if s.wrap_default else 0,
		s.font_size,
		s.zoom_pct,
		s.tab_width,
		s.reflow_col,
		s.font_family if s.font_family != "" else "Consolas",
		int(s.font_style),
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
		fmt.tprintf("html_remote_images %d\nhtml_default %d\n", 1 if s.html_remote_images else 0, int(s.html_default)) if HTML_VIEW || s.html_lines else "",
		s.trusted_servers,
		1 if s.update_auto else 0,
		1 if s.gfx_note_shown else 0,
		1 if s.log_hint_shown else 0,
	)
	return strings.clone(body, allocator)
}

@(optimization_mode = "favor_size")
settings_save :: proc(s: Settings) -> bool {
	path, ok := settings_path()
	if !ok {
		return false
	}
	body := settings_serialize(s)

	return plat.file_write_atomic(path, transmute([]u8)body)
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
@(optimization_mode = "favor_size")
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
@(optimization_mode = "favor_size")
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
	metrics_recompute(rc)
}
