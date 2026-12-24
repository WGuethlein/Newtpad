// Layer: program -- the Settings sheet.
//
// Settings is a centered sheet over the dimmed editor, not a tab. It is modal to
// the editor (it takes every key, character and press while it shows) but it is
// NOT a question: a question raised while it is open draws over it, and the
// question's input guard runs first (frame_input), so the sheet sees nothing while
// one shows.
//
// ONE PRODUCER: ui.settings_sheet_layout (src/ui/sheet.odin). sheet_layout_for
// builds its input from the settings -- one row per setting, each with its
// controls -- and every consumer here reads the rects it returns: sheet_draw,
// sheet_mouse (hit, hover, scroll, thumb drag), sheet_pointer, the keyboard focus
// ring and the scroll-into-view, and the driver's `layout` (drive.odin). A
// control is a Sheet_Ctl; the model maps every (row, part) of the layout to one,
// so a click, a key and the driver all name the same thing.
//
// Everything applies at once (no OK / Cancel) and is saved as it changes,
// through sheet_commit.
package main

import fmt "src:say"
import "core:strings"
import "core:unicode/utf8"
import "src:base"
import plat "src:platform"
import rd "src:renderer"
import "src:ui"

// The Font screen's code sample, at package scope so fonttest asserts on the
// bytes the screen draws (it moved here from the old Font page, fontpage.odin).
FONT_PREVIEW_SAMPLE := []string{`"sqlReaderQuery": "SELECT TOP (1000)",`, `"retry": 0, // comment`}
FONT_PREVIEW_PANGRAM :: "The quick brown fox jumps over the lazy dog"
FONT_PREVIEW_GLYPHS :: "0123456789  {}[]()<>  il1| oO0  ->  ==  !="

Sheet_Section :: enum u8 {
	General,
	Appearance,
	Editor,
	Advanced,
	About,
}

SHEET_SEARCH_FONTS :: "Search fonts"
SHEET_SECTION_NAMES := [?]string{"General", "Appearance", "Editor", "Advanced", "About"}
#assert(len(SHEET_SECTION_NAMES) == len(Sheet_Section))

// Every control the sheet has. Nav, Close and Crumb are the sheet's own; the
// rest are settings (or the buttons and links of Advanced and About).
Sheet_Ctl :: enum u8 {
	None,
	Nav,
	Close,
	Crumb,
	// General
	Restore_Session,
	Remember_Views,
	Md_Default,
	Table_Default,
	Remote_Images,
	// Appearance
	Theme,
	More_Themes,
	Menu_Bar,
	Text_Font,
	Font_Options,
	Reading_Font,
	Zoom,
	// Editor
	Wrap_Default,
	Tab_Width,
	Reflow_Col,
	Gutter,
	Caret_Blink,
	Current_Line,
	Links,
	// Advanced
	Theme_File,
	Keys_File,
	Rules_File,
	Folder_Themes,
	Folder_Logs,
	Folder_Languages,
	Settings_File,
	// The safe list's Remove buttons, one per server in list order. A
	// control per row, because focus and the driver name a control, not a row.
	Trusted_Remove_0,
	Trusted_Remove_1,
	Trusted_Remove_2,
	Trusted_Remove_3,
	Trusted_Remove_4,
	Trusted_Remove_5,
	Trusted_Remove_6,
	Trusted_Remove_7,
	Trusted_Remove_8,
	Trusted_Remove_9,
	Trusted_Remove_10,
	Trusted_Remove_11,
	Trusted_Remove_12,
	Trusted_Remove_13,
	Trusted_Remove_14,
	Trusted_Remove_15,
	// About
	Check_Updates,
	Update_Auto,
	Install_Here,
	License_Buy,
	License_Paste,
	License_Remove,
	About_License,
	About_Notices,
	About_Logs,
	// The Font screen
	Font_Search,
	Font_List,
	Font_Style,
	Font_Size,
	Font_Preview,
}

SHEET_MENU_MAX :: 64
SHEET_MENU_TEXT :: 64
SHEET_FONT_SEARCH_MAX :: 64
SHEET_FONT_VIS :: 7 // the family list's rows, when the first screen has room for them

Sheet_State :: struct {
	open:        bool,
	section:     Sheet_Section, // kept across closes: the sheet opens on the group it was closed on
	font:        bool, // the Font screen is shown in the body
	scroll:      f32, // the body's offset (clamped by the producer)
	focus:       Sheet_Ctl, // the keyboard's control; .None = none yet
	kbd:         bool, // the focus ring shows (keyboard focus only, spec)
	// The pointer has moved since the last key. A key hides the hover (the ring
	// is the cue then); the hover comes back when the pointer moves, not only on
	// a press. Until Hearth 9c a key after Ctrl+, left the sheet with no hover
	// until the first press.
	ptr_moved:   bool,
	ptr_known:   bool,
	ptr_x:       i32,
	ptr_y:       i32,
	hover:       ui.Sheet_Hit,
	thumb_drag:  bool,
	drag_y0:     f32,
	drag_s0:     f32,
	field_drag:  bool,
	// The select whose panel is open, and the panel's rows. App-owned because a
	// menu keeps its item slice into the next frame (menu_open_target's rule).
	menu_ctl:    Sheet_Ctl,
	menu_items:  [SHEET_MENU_MAX]Menu_Item,
	menu_text:   [SHEET_MENU_MAX][SHEET_MENU_TEXT]u8,
	menu_n:      int,
	// The Font screen's search field and list.
	search:      [dynamic]u8,
	search_st:   Field_State,
	font_first:  int,
	about_doc:   About_Doc, // a text of About's to open at this frame's point for it (about_doc_frame)
	// The last update check's answer, for About's row (update_poll writes it).
	update_note: [128]u8,
	update_len:  int,
}

// --- the model: rows, and which control each part is ------------------------

Sheet_Model :: struct {
	rows:  [ui.SHEET_ROWS_MAX]ui.Sheet_Row_In,
	ctl:   [ui.SHEET_ROWS_MAX][ui.SHEET_PARTS_MAX]Sheet_Ctl,
	sel:   [ui.SHEET_ROWS_MAX][ui.SHEET_PARTS_MAX]int, // segments / list: the selected item, -1 none
	lo:    [ui.SHEET_ROWS_MAX][ui.SHEET_PARTS_MAX]bool, // stepper: at its minimum
	hi:    [ui.SHEET_ROWS_MAX][ui.SHEET_PARTS_MAX]bool, // stepper: at its maximum
	n:     int,
	fonts: []int, // the Font screen: font_choices indices matching the search
}

@(private = "file")
SEG_MD := [?]string{"Write", "Split", "Read"}
@(private = "file")
SEG_TABLE := [?]string{"Text", "Table"}
@(private = "file")
SEG_REMOTE := [?]string{"Ask", "Load"}
@(private = "file")
SEG_THEME :=[?]string{THEME_FOLLOW_WINDOWS, "Light", "Dark"}
@(private = "file")
SEG_MENU := [?]string{"In title bar", "Own row"}
@(private = "file")
SEG_STYLE := [?]string{"Regular", "Bold", "Italic", "Bold Italic"}
// The Links select's three values, in Link_Style order (spec's words).
SHEET_LINK_NAMES := [?]string{"On Ctrl", "Always underlined", "Always tinted"}
#assert(len(SHEET_LINK_NAMES) == len(Link_Style))
// The Reading font's Serif face (spec: on every Windows install).
SHEET_SERIF :: "Georgia"

@(private = "file")
@(optimization_mode = "favor_size")
one :: proc(s: string) -> []string {
	out := make([]string, 1, context.temp_allocator)
	out[0] = s
	return out
}

@(private = "file")
@(optimization_mode = "favor_size")
sm_row :: proc(m: ^Sheet_Model, label: string, desc := "") {
	if m.n >= ui.SHEET_ROWS_MAX {return}
	m.rows[m.n] = {label = label, desc = desc}
	for k in 0 ..< ui.SHEET_PARTS_MAX {m.sel[m.n][k] = -1}
	m.n += 1
}

@(private = "file")
@(optimization_mode = "favor_size")
sm_part :: proc(m: ^Sheet_Model, ctl: Sheet_Ctl, p: ui.Sheet_Part_In, sel := -1, lo := false, hi := false) {
	if m.n == 0 {return}
	r := m.n - 1
	k := m.rows[r].n
	if k >= ui.SHEET_PARTS_MAX {return}
	m.rows[r].parts[k] = p
	m.ctl[r][k] = ctl
	m.sel[r][k] = sel
	m.lo[r][k] = lo
	m.hi[r][k] = hi
	m.rows[r].n += 1
}

// The theme segments' lit cell, or -1 when the theme is one from the list.
@(optimization_mode = "favor_size")
sheet_theme_seg :: proc(name: string) -> int {
	for s, i in SEG_THEME {if s == name {return i}}
	return -1
}

// The themes "More themes" lists: every available one but the three segments.
@(optimization_mode = "favor_size")
sheet_more_themes :: proc(allocator := context.temp_allocator) -> []string {
	out := make([dynamic]string, 0, 8, allocator)
	for n in theme_available_names(context.temp_allocator) {
		if sheet_theme_seg(n) < 0 {append(&out, n)}
	}
	return out[:]
}

// The Reading font's lit segment: Sans for no preference (or Segoe UI, Sans's
// own first face), Serif for Georgia, and a third segment naming any other
// family an older build saved (spec: honored until Sans or Serif is picked).
sheet_reading_seg :: proc(pf: string) -> (sel: int, third: string) {
	if pf == "" || strings.equal_fold(pf, "Segoe UI") {return 0, ""}
	if strings.equal_fold(pf, SHEET_SERIF) {return 1, ""}
	return 2, pf
}

@(private = "file")
md_seg :: proc(m: Md_Mode) -> int {
	switch m {
	case .Off:
		return 0
	case .Split:
		return 1
	case .Preview:
		return 2
	}
	return 0
}

// The Font screen's list: font_choices filtered by the search, case-folded.
@(optimization_mode = "favor_size")
sheet_font_matches :: proc(app: ^App, allocator := context.temp_allocator) -> []int {
	q := strings.to_lower(string(app.sheet.search[:]), context.temp_allocator)
	out := make([dynamic]int, 0, len(font_choices), allocator)
	for name, i in font_choices {
		if q == "" || strings.contains(strings.to_lower(name, context.temp_allocator), q) {append(&out, i)}
	}
	return out[:]
}

// The rows of the section shown (or of the Font screen).
@(optimization_mode = "favor_size")
sheet_model :: proc(app: ^App, m: ^Sheet_Model) {
	s := &app.settings
	st := &app.sheet
	if st.font {
		m.fonts = sheet_font_matches(app)
		cur := -1
		for fi, j in m.fonts {if font_choices[fi] == s.font_family {cur = j}}
		// The preview FIRST, under the breadcrumb (spec's order): it is what
		// every control on this screen changes, and at 1280 x 800 it was below the
		// fold, under the list. The list then gives rows up so that it ends on the
		// first screen too (ui.settings_sheet_layout); Style and Size follow.
		sm_row(m, "Preview")
		sm_part(m, .Font_Preview, {kind = .Box, full = true, h = sheet_preview_h()})
		sm_row(m, "Family", fmt.tprintf("%d fixed-width fonts on this PC. Proportional fonts are not offered: the columns would not line up.", len(font_choices)))
		sm_part(m, .Font_Search, {kind = .Field, full = true})
		sm_part(m, .Font_List, {kind = .List, full = true, rows = len(m.fonts), vis = SHEET_FONT_VIS, first = st.font_first}, cur)
		sm_row(m, "Style")
		sm_part(m, .Font_Style, {kind = .Segments, labels = SEG_STYLE[:]}, int(s.font_style))
		sm_row(m, "Size", "The size before zoom. Zoom is on the Appearance page.")
		sm_part(m, .Font_Size, {kind = .Stepper, labels = one(fmt.tprintf("%d", s.font_size))}, lo = s.font_size <= FONT_SIZE_MIN, hi = s.font_size >= FONT_SIZE_MAX)
		return
	}
	switch st.section {
	case .General:
		sm_row(m, "Restore session", "Reopen your tabs when Newtpad starts, with text that is not saved.")
		sm_part(m, .Restore_Session, {kind = .Switch, on = s.restore_session})
		sm_row(m, "Remember last view", "When you change the view of a Markdown, HTML or CSV file, use that view for the next one." when HTML_VIEW else "When you change the view of a Markdown or CSV file, use that view for the next one.")
		sm_part(m, .Remember_Views, {kind = .Switch, on = s.remember_views})
		sm_row(m, "Markdown files open in", "Write shows the text. Read shows it formatted. Split shows both.")
		sm_part(m, .Md_Default, {kind = .Segments, labels = SEG_MD[:]}, md_seg(s.md_default))
		sm_row(m, "CSV and TSV files open in", "Table lines the columns up.")
		sm_part(m, .Table_Default, {kind = .Segments, labels = SEG_TABLE[:]}, 1 if s.table_default else 0)
		// HTML reader spec. Shown only while a file type has the HTML reader: else the
		// row would set something nothing reads.
		when HTML_VIEW {
			if html_reader_shipped() {
				sm_row(m, "Images from the internet", "For HTML files in Read and Split. Ask shows a box you click to load them. The sites can see that you opened the file.")
				sm_part(m, .Remote_Images, {kind = .Segments, labels = SEG_REMOTE[:]}, 1 if s.html_remote_images else 0)
			}
		}
	case .Appearance:
		ts := sheet_theme_seg(s.theme_name)
		more := sheet_more_themes()
		sm_row(m, "Theme", "Follow Windows changes with your Windows light or dark setting.")
		sm_part(m, .Theme, {kind = .Segments, labels = SEG_THEME[:]}, ts)
		sm_part(m, .More_Themes, {kind = .Select, labels = one("More themes" if ts >= 0 else s.theme_name), options = more})
		sm_row(m, "Menu bar", "Where File, Edit and View go.")
		sm_part(m, .Menu_Bar, {kind = .Segments, labels = SEG_MENU[:]}, 1 if s.menu_own_row else 0)
		sm_row(m, "Text font", "The font for the text you edit. Always fixed-width, so columns line up.")
		sm_part(m, .Text_Font, {kind = .Select, labels = one(s.font_family), options = font_choices[:]})
		sm_part(m, .Font_Options, {kind = .Link, labels = one("Font options…")})
		rsel, third := sheet_reading_seg(s.preview_font)
		rl := SEG_READING_2[:]
		if third != "" {
			l3 := make([]string, 3, context.temp_allocator)
			l3[0], l3[1], l3[2] = "Sans", "Serif", third
			rl = l3
		}
		sm_row(m, "Reading font", "For Markdown and HTML in Read and Split views. Code stays fixed-width." when HTML_VIEW else "For Markdown in Read and Split views. Code stays fixed-width.")
		sm_part(m, .Reading_Font, {kind = .Segments, labels = rl}, rsel)
		sm_row(m, "Zoom", "Ctrl + plus and Ctrl + minus also work anywhere.")
		sm_part(m, .Zoom, {kind = .Stepper, labels = one(fmt.tprintf("%d%%", s.zoom_pct))}, lo = s.zoom_pct <= ZOOM_STEPS[0], hi = s.zoom_pct >= ZOOM_STEPS[len(ZOOM_STEPS) - 1])
	case .Editor:
		sm_row(m, "Word wrap for new tabs", "Long lines fold to the window. Alt+Z changes one tab.")
		sm_part(m, .Wrap_Default, {kind = .Switch, on = s.wrap_default})
		sm_row(m, "Tab size", "The columns a Tab moves to.")
		sm_part(m, .Tab_Width, {kind = .Stepper, labels = one(fmt.tprintf("%d", s.tab_width))}, lo = s.tab_width <= plat.TAB_WIDTH_MIN, hi = s.tab_width >= plat.TAB_WIDTH_MAX)
		sm_row(m, "Line width for Reflow paragraph", "The number of characters in a line. The command is in Edit > Lines.")
		sm_part(m, .Reflow_Col, {kind = .Stepper, labels = one(fmt.tprintf("%d", s.reflow_col))}, lo = s.reflow_col <= REFLOW_COL_MIN, hi = s.reflow_col >= REFLOW_COL_MAX)
		sm_row(m, "Line numbers")
		sm_part(m, .Gutter, {kind = .Switch, on = s.gutter})
		sm_row(m, "Blink the caret")
		sm_part(m, .Caret_Blink, {kind = .Switch, on = s.caret_blink})
		sm_row(m, "Highlight the current line")
		sm_part(m, .Current_Line, {kind = .Switch, on = s.current_line})
		sm_row(m, "Links", "How links in text look. Ctrl+click opens one.")
		sm_part(m, .Links, {kind = .Select, labels = one(SHEET_LINK_NAMES[int(s.link_style)]), options = SHEET_LINK_NAMES[:]})
	case .Advanced:
		sm_row(m, "Theme file", "The colors of the theme in use, as a file you can change. A built-in theme is copied first.")
		sm_part(m, .Theme_File, {kind = .Button, labels = one("Edit…")})
		sm_row(m, "Keyboard shortcuts", "keys.txt: your own key bindings.")
		sm_part(m, .Keys_File, {kind = .Button, labels = one("Edit…")})
		sm_row(m, "Color rules", "rules.txt: colors for lines that match a pattern.")
		sm_part(m, .Rules_File, {kind = .Button, labels = one("Edit…")})
		sm_row(m, "Folders", "Where theme files, logs and language files are kept.")
		sm_part(m, .Folder_Themes, {kind = .Button, labels = one("Themes")})
		sm_part(m, .Folder_Logs, {kind = .Button, labels = one("Logs")})
		sm_part(m, .Folder_Languages, {kind = .Button, labels = one("Languages")})
		sm_row(m, "Settings file", "settings.txt: every setting on this sheet, and some that change as you work.")
		sm_part(m, .Settings_File, {kind = .Link, labels = one("Open settings file")})
		// The safe list: one row per server, each with Remove. No add field:
		// a server is added only by the link question, which says what it means.
		servers := trusted_list(s.trusted_servers)
		if len(servers) == 0 {
			sm_row(m, "Trusted computers", "None yet. When you open a link to another computer, Newtpad asks first. Choose “Always open from …” to add the computer here.")
		} else {
			sm_row(m, "Trusted computers", "Links and pictures on these computers open with no question. Links to computers in Local intranet or Trusted sites also open with no question, but their pictures show only if they are on this list.")
			for h, i in servers {
				if i >= TRUSTED_SERVERS_MAX {break}
				sm_row(m, h)
				sm_part(m, trusted_remove_ctl(i), {kind = .Button, labels = one("Remove")})
			}
		}
	case .About:
		sm_row(m, "Newtpad " + NEWTPAD_VERSION, fmt.tprintf("A fast text editor for Windows. Built %s.", build_date()))
		// The adapter Newtpad draws with, and "software" when it is: what a support answer asks first.
		if g := gfx_about_text(app); g != "" {sm_row(m, "Graphics", g)}
		// The Updates row says where the updater is (update_about): checking,
		// available, downloading, installed and waiting for a restart.
		note, label, _ := update_about(app)
		sm_row(m, "Updates", note)
		if label != "" {sm_part(m, .Check_Updates, {kind = .Primary, labels = one(label)})}
		sm_row(m, "Check once a day", "When Newtpad starts, or when you come back to its window. It asks GitHub for the newest version number. Nothing about you or your files is sent.")
		sm_part(m, .Update_Auto, {kind = .Switch, on = s.update_auto})
		// Only on a copy that is not the installed one (a portable copy, a download).
		if install_offerable() {
			sm_row(m, "Install", "Adds Newtpad to the Start menu and to Open with. Your settings stay where they are.")
			sm_part(m, .Install_Here, {kind = .Button, labels = one("Install Newtpad on this PC")})
		}
		// The license line: who it is licensed to,
		// or how to buy and enter a key. Nothing here is ever locked. A build that
		// trusts no license key (license_pubkey.txt says none) sells nothing: no
		// row at all. A 0.x build takes a key and sells nothing: no Buy, no price.
		if app.license.have && !license_covered(&app.license) && license_selling() {
			// A key this build is newer than: as no key, worded for a renewal.
			sm_row(m, "License", license_about(app))
			sm_part(m, .License_Buy, {kind = .Primary, labels = one("Renew license")})
			sm_part(m, .License_Paste, {kind = .Button, labels = one("Paste license key")})
		} else if app.license.have {
			sm_row(m, "License", license_about(app))
			sm_part(m, .License_Remove, {kind = .Button, labels = one("Remove license key")})
		} else if license_selling() {
			sm_row(m, "License", license_about(app))
			sm_part(m, .License_Buy, {kind = .Primary, labels = one("Buy license")})
			sm_part(m, .License_Paste, {kind = .Button, labels = one("Paste license key")})
			label := license_days_text(base.license_use_days(app.license.use))
			sm_row(m, label, LICENSE_DAY_OF_USE)
		} else if license_accepting() {
			// 0.x: a key can be entered, nothing is sold.
			sm_row(m, "License", license_about(app))
			sm_part(m, .License_Paste, {kind = .Button, labels = one("Paste license key")})
		}
		sm_row(m, "License terms", "Sustainable Use License 1.0. Copyright 2026 Wyatt Guethlein.")
		sm_part(m, .About_License, {kind = .Link, labels = one("Read the terms")})
		sm_row(m, "Third-party notices", "Code and data from others that Newtpad uses, and their licenses.")
		sm_part(m, .About_Notices, {kind = .Link, labels = one("Read the notices")})
		sm_row(m, "Logs", "What Newtpad wrote about problems it found.")
		sm_part(m, .About_Logs, {kind = .Link, labels = one("Open logs folder")})
	}
}

@(private = "file")
SEG_READING_2 := [?]string{"Sans", "Serif"}

#assert(int(Sheet_Ctl.Trusted_Remove_15) - int(Sheet_Ctl.Trusted_Remove_0) + 1 == TRUSTED_SERVERS_MAX)

// The Remove control of the i-th trusted server, and back (-1: not one).
trusted_remove_ctl :: proc(i: int) -> Sheet_Ctl {return Sheet_Ctl(int(Sheet_Ctl.Trusted_Remove_0) + i)}
trusted_remove_index :: proc(c: Sheet_Ctl) -> int {
	if c < .Trusted_Remove_0 || c > .Trusted_Remove_15 {return -1}
	return int(c) - int(Sheet_Ctl.Trusted_Remove_0)
}

// The Font screen's preview box: a pangram, the glyph line and the two-line code
// panel, at the document's real size.
sheet_preview_h :: proc() -> f32 {
	px := sheet_doc_px()
	return f32(int(px * (1.6 + 1.9 + 1.5 * f32(len(FONT_PREVIEW_SAMPLE)) + 1.0) + sx(16)))
}

// The document's real size, DPI and zoom included (the preview must show the
// face at the size the text will use).
sheet_doc_px :: proc() -> f32 {
	if active_render_ctx != nil && active_render_ctx.px > 0 {return active_render_ctx.px}
	return sx(16)
}

sheet_metrics :: proc() -> ui.Sheet_Metrics {
	return {
		w_max = sx(800), h_max = sx(560), margin = sx(24), narrow_w = sx(640), narrow_margin = sx(16),
		nav_w = sx(200), nav_pad_y = sx(16), nav_pad_x = sx(8), title_h = sx(22), title_pad_t = sx(4), title_pad_b = sx(12), title_pad_x = sx(12),
		nav_row_h = sx(32), nav_row_gap = sx(2), bar_h = sx(44),
		seg = {h = sx(26), track_pad = sx(2), gap = sx(2), pad = sx(12), pad_min = sx(6), size = .Body_Strong},
		pad_t = sx(24), pad_x = sx(32), pad_b = sx(24), narrow_pad = sx(16), close = sx(28), close_in = sx(12),
		head_h = sx(24), sub_gap = sx(4), sub_h = sx(16), rows_gap = sx(12), row_pad = sx(14), label_h = sx(20), desc_h = sx(16),
		label_min = sx(200), col_gap = sx(24), part_gap = sx(8), line_gap = sx(8), ctl_h = sx(30),
		sw = {w = sx(32), h = sx(18), hit_h = sx(24), knob = sx(12), inset = sx(3)},
		step_btn_w = sx(30), step_val_w = sx(52), select_min = sx(150), select_max = sx(260), select_pad_l = sx(12), select_pad_r = sx(10), chev = sx(12),
		btn_pad = sx(14), list_row_h = sx(28), bar_w = sx(8), bar_in = sx(3), bar_min = sx(24),
	}
}

// Where the sheet may go: the client area below the title row, so it never sits
// under the caption buttons (Windows hit-tests those before the app sees a click).
sheet_area :: proc(W, H: f32) -> ui.Rect {
	top := TAB_STRIP_H
	return {0, top, W, max(0, H - top)}
}

// The line under the heading. About has nothing to change.
@(private = "file")
sheet_sub_text :: proc(s: Sheet_Section) -> string {return "" if s == .About else "Changes apply at once."}

// THE SHEET, LAID OUT: the one producer every consumer reads.
@(optimization_mode = "favor_size")
sheet_layout_for :: proc(app: ^App, text: ^plat.Text, W, H: f32) -> (L: ui.Sheet_Layout, m: ^Sheet_Model) {
	m = new(Sheet_Model, context.temp_allocator)
	st := &app.sheet
	if !st.open {return}
	sheet_model(app, m)
	in_ := ui.Sheet_In {
		win      = sheet_area(W, H),
		title    = "Settings",
		sections = SHEET_SECTION_NAMES[:],
		section  = int(st.section),
		heading  = SHEET_SECTION_NAMES[int(st.section)],
		sub      = sheet_sub_text(st.section),
		rows     = m.rows[:m.n],
		scroll   = st.scroll,
	}
	if st.font {
		in_.crumb = "Appearance"
		in_.heading = "Appearance › Text font"
	}
	L = ui.settings_sheet_layout(in_, sheet_metrics(), chrome_metrics(text, 0, 0, 0, 0))
	return
}

// Where a control is in the layout: its row and part, or (-1, -1).
@(optimization_mode = "favor_size")
sheet_find :: #force_no_inline proc(m: ^Sheet_Model, ctl: Sheet_Ctl) -> (row, part: int) {
	for r in 0 ..< m.n {
		for k in 0 ..< m.rows[r].n {if m.ctl[r][k] == ctl {return r, k}}
	}
	return -1, -1
}

// The label of the row that the control is in.
sheet_row_name :: proc(app: ^App, ctl: Sheet_Ctl) -> string {
	m := new(Sheet_Model, context.temp_allocator)
	if m == nil {return ""}
	sheet_model(app, m)
	r, _ := sheet_find(m, ctl)
	return m.rows[r].label if r >= 0 else ""
}

// --- opening, closing, sections --------------------------------------------

sheet_is_open :: proc(app: ^App) -> bool {return app != nil && app.sheet.open}

@(optimization_mode = "favor_size")
sheet_open :: proc(app: ^App, font: bool) {
	st := &app.sheet
	st.open = true
	st.font = font
	if font {st.section = .Appearance}
	st.scroll = 0
	st.focus = .Font_Search if font else .None
	st.kbd = false
	st.ptr_moved, st.ptr_known = false, false
	st.hover = {}
	st.thumb_drag, st.field_drag = false, false
	font_scan_kick()
	// The family list is built HERE, once per open, and nowhere else: a row the
	// user sees must set the family it names. It used to be rebuilt at the top of
	// the sheet's input the frame the scan landed, BEFORE that frame's press was
	// resolved, so a press on the Font screen's row k set whatever row k had
	// become. Families the scan finds after this show at the
	// next open.
	font_choices_refresh()
	if font {sheet_font_reveal(app)}
}

@(optimization_mode = "favor_size")
sheet_close :: proc(app: ^App) {
	st := &app.sheet
	if !st.open {return}
	if app.menu.ctx && app.menu.sel {menu_close(app)}
	st.open = false
	st.font = false
	st.thumb_drag, st.field_drag = false, false
	if g_field_drag == .Sheet {g_field_drag = .None}
	st.hover = {}
}

sheet_section_set :: proc(app: ^App, s: Sheet_Section) {
	st := &app.sheet
	st.section = s
	st.font = false
	st.scroll = 0
}

// The breadcrumb's link back: Appearance, with the keyboard on Font options.
sheet_font_back :: proc(app: ^App) {
	st := &app.sheet
	st.font = false
	st.section = .Appearance
	st.scroll = 0
	st.focus = .Font_Options
}

// --- changing a setting -------------------------------------------------------

// Apply the settings to the live state and save them: the one tail every change
// here goes through. `font`: the document face changed (family or style);
// `preview`: the reading face changed.
@(optimization_mode = "favor_size")
sheet_commit :: proc(app: ^App, font := false, preview := false) {
	if rc := active_render_ctx; rc != nil && rc.app == app {
		if font {settings_apply_font(rc)}
		if preview {settings_apply_preview_font(rc)}
		settings_apply(rc)
	}
	settings_save(app.settings)
}

@(optimization_mode = "favor_size")
sheet_theme_set :: proc(app: ^App, name: string) {
	app.settings.theme_name = strings.clone(name)
	g_theme = theme_resolve(name)
	sheet_commit(app)
}

@(optimization_mode = "favor_size")
sheet_toggle :: proc(app: ^App, ctl: Sheet_Ctl) {
	s := &app.settings
	#partial switch ctl {
	case .Restore_Session:
		s.restore_session = !s.restore_session
	case .Update_Auto:
		s.update_auto = !s.update_auto
	case .Remember_Views:
		s.remember_views = !s.remember_views
	case .Wrap_Default:
		s.wrap_default = !s.wrap_default
	case .Gutter:
		s.gutter = !s.gutter
	case .Caret_Blink:
		s.caret_blink = !s.caret_blink
	case .Current_Line:
		s.current_line = !s.current_line
	case:
		return
	}
	sheet_commit(app)
}

// A segment picked (a click, or the arrows).
@(optimization_mode = "favor_size")
sheet_seg_pick :: proc(app: ^App, ctl: Sheet_Ctl, i: int) {
	s := &app.settings
	#partial switch ctl {
	case .Md_Default:
		modes := [3]Md_Mode{.Off, .Split, .Preview}
		s.md_default = modes[clamp(i, 0, 2)]
	case .Table_Default:
		s.table_default = i == 1
	case .Remote_Images:
		s.html_remote_images = i == 1
	case .Theme:
		if i >= 0 && i < len(SEG_THEME) {sheet_theme_set(app, SEG_THEME[i])}
		return
	case .Menu_Bar:
		s.menu_own_row = i == 1
	case .Reading_Font:
		// Sans is "no preference" (the curated body order, Segoe UI first); a third
		// segment is the older value itself, kept as it is.
		switch i {
		case 0:
			s.preview_font = ""
		case 1:
			s.preview_font = SHEET_SERIF
		case:
			return
		}
		sheet_commit(app, preview = true)
		return
	case .Font_Style:
		s.font_style = plat.Font_Style(clamp(i, 0, len(plat.Font_Style) - 1))
		sheet_commit(app, font = true)
		return
	case:
		return
	}
	sheet_commit(app)
}

// A stepper's − (dir -1) or + (dir 1).
@(optimization_mode = "favor_size")
sheet_step :: #force_no_inline proc(app: ^App, ctl: Sheet_Ctl, dir: int) {
	s := &app.settings
	#partial switch ctl {
	case .Zoom:
		s.zoom_pct = ZOOM_STEPS[clamp(zoom_step_index(s.zoom_pct) + dir, 0, len(ZOOM_STEPS) - 1)]
	case .Tab_Width:
		s.tab_width = clamp(s.tab_width + dir, plat.TAB_WIDTH_MIN, plat.TAB_WIDTH_MAX)
	case .Reflow_Col:
		// In fours: the useful range is 60-120 (the old page's rule).
		s.reflow_col = clamp(s.reflow_col + dir * 4, REFLOW_COL_MIN, REFLOW_COL_MAX)
	case .Font_Size:
		s.font_size = clamp(s.font_size + dir, FONT_SIZE_MIN, FONT_SIZE_MAX)
	case:
		return
	}
	sheet_commit(app)
}

// The font family, by its index in font_choices.
@(optimization_mode = "favor_size")
sheet_font_set :: proc(app: ^App, fi: int) {
	if fi < 0 || fi >= len(font_choices) {return}
	// A copy: font_choices_refresh frees the list's strings when a scan lands.
	app.settings.font_family = strings.clone(font_choices[fi])
	sheet_commit(app, font = true)
}

// What a button or link runs. Edit… and the settings file open a text tab, so
// the sheet closes first (the tab is what was asked for); the folders open in
// Explorer and the sheet stays. The command runs through the frame's dispatch
// (main.odin's frame_command), never from here: it can change the active tab.
@(optimization_mode = "favor_size")
sheet_button :: proc(app: ^App, ctl: Sheet_Ctl) -> Command_Id {
	if i := trusted_remove_index(ctl); i >= 0 {
		// The keyboard stays on the row now there (the next server), or the last.
		trusted_remove(app, i)
		n := len(trusted_list(app.settings.trusted_servers))
		app.sheet.focus = trusted_remove_ctl(min(i, n - 1)) if n > 0 else .Settings_File
		return .None
	}
	#partial switch ctl {
	case .Theme_File:
		sheet_close(app)
		return .Theme_Edit
	case .Keys_File:
		sheet_close(app)
		return .Keys_Edit
	case .Rules_File:
		sheet_close(app)
		return .Rules_Edit
	case .Settings_File:
		sheet_close(app)
		return .Settings_File_Edit
	case .Folder_Themes:
		return .Open_Themes_Folder
	case .Folder_Logs, .About_Logs:
		return .Open_Logs_Folder
	case .Folder_Languages:
		return .Open_Languages_Folder
	case .Check_Updates:
		// One button, three verbs: check, update, restart (update_about).
		_, _, cmd := update_about(app)
		if cmd == .Check_For_Updates {app.sheet.update_len = 0}
		return cmd
	case .Install_Here:
		return .Install_Newtpad
	case .License_Buy:
		return .License_Buy
	case .License_Paste:
		return .License_Enter
	case .License_Remove:
		// The keyboard moves to the row's new control (Paste license key).
		app.sheet.focus = .License_Paste
		return .License_Remove
	case .About_License, .About_Notices:
		// Each opens a tab, so the sheet closes first (as the Edit buttons do); the
		// tab opens at the frame's own point for it (about_doc_frame).
		app.sheet.about_doc = .License if ctl == .About_License else .Notices
		sheet_close(app)
	case .Font_Options:
		app.sheet.font = true
		app.sheet.scroll = 0
		app.sheet.focus = .Font_Search
		sheet_font_reveal(app)
	case .Crumb:
		sheet_font_back(app)
	case .Close:
		sheet_close(app)
	}
	return .None
}

// Open a select's panel under its box (spec: a the design menu panel, a check on
// the current item). The rows are the options, by text.
@(optimization_mode = "favor_size")
sheet_select_open :: proc(app: ^App, ctl: Sheet_Ctl, box: ui.Rect, keyboard: bool) {
	st := &app.sheet
	opts: []string
	#partial switch ctl {
	case .More_Themes:
		opts = sheet_more_themes()
	case .Text_Font:
		opts = font_choices[:]
	case .Links:
		opts = SHEET_LINK_NAMES[:]
	case:
		return
	}
	n := 0
	for o in opts {
		if n >= SHEET_MENU_MAX {break}
		k := copy(st.menu_text[n][:], o)
		st.menu_items[n] = Menu_Item{cmd = .Settings_Pick, payload = n, text = string(st.menu_text[n][:k]), checked = sheet_item_checked}
		n += 1
	}
	if n == 0 {
		st.menu_text[0] = {}
		k := copy(st.menu_text[0][:], "No other themes. Put .theme files in the themes folder.")
		st.menu_items[0] = Menu_Item{text = string(st.menu_text[0][:k]), note = true}
		n = 1
	}
	st.menu_n = n
	st.menu_ctl = ctl
	menu_open_target(app, st.menu_items[:n], box.x, box.y + box.h, Menu_Target{}, keyboard)
	app.menu.sel = true
	app.menu.sel_box = box
}

sheet_menu_open :: proc(app: ^App) -> bool {return app.menu.ctx && app.menu.sel}

@(private = "file")
@(optimization_mode = "favor_size")
sheet_item_checked :: proc(app: ^App, it: Menu_Item) -> bool {
	s := &app.settings
	#partial switch app.sheet.menu_ctl {
	case .More_Themes:
		return it.text == s.theme_name
	case .Text_Font:
		return it.text == s.font_family
	case .Links:
		return it.text == SHEET_LINK_NAMES[int(s.link_style)]
	}
	return false
}

// A select's row picked (Settings_Pick; payload = the row).
@(optimization_mode = "favor_size")
sheet_pick :: proc(app: ^App, payload: int) {
	st := &app.sheet
	if payload < 0 || payload >= st.menu_n {return}
	name := st.menu_items[payload].text
	#partial switch st.menu_ctl {
	case .More_Themes:
		sheet_theme_set(app, name)
	case .Text_Font:
		for f, i in font_choices {if f == name {sheet_font_set(app, i);break}}
	case .Links:
		for l, i in SHEET_LINK_NAMES {
			if l == name {
				app.settings.link_style = Link_Style(i)
				sheet_commit(app)
			}
		}
	}
}

// --- the keyboard -------------------------------------------------------------

// The Tab order: the nav, the breadcrumb (Font screen), every control in row
// order, the close button. (Not file-private: focustest counts them.)
sheet_stops :: proc(app: ^App, m: ^Sheet_Model) -> []Sheet_Ctl {
	out := make([dynamic]Sheet_Ctl, 0, 40, context.temp_allocator)
	append(&out, Sheet_Ctl.Nav)
	if app.sheet.font {append(&out, Sheet_Ctl.Crumb)}
	for r in 0 ..< m.n {
		for k in 0 ..< m.rows[r].n {
			c := m.ctl[r][k]
			if c == .Font_Preview {continue} // a picture, not a control
			append(&out, c)
		}
	}
	append(&out, Sheet_Ctl.Close)
	return out[:]
}

// Scroll the body the least that shows the focused control whole (the input
// phase's job: the draw never resolves a scroll).
sheet_reveal :: proc(app: ^App, text: ^plat.Text, W, H: f32) {
	st := &app.sheet
	L, m := sheet_layout_for(app, text, W, H)
	r := ui.Rect{}
	if st.focus == .Crumb {
		r = L.crumb
	} else {
		ri, k := sheet_find(m, st.focus)
		if ri < 0 {return}
		r = L.rows[ri].parts[k].r
		// The row's label too, when it fits: a control shown without its label
		// is a control without a name.
		lr := L.rows[ri].r
		if lr.h <= L.body.h {r = lr}
	}
	if r.h <= 0 {return}
	if r.y < L.body.y {
		st.scroll = L.scroll - (L.body.y - r.y)
	} else if r.y + r.h > L.body.y + L.body.h {
		st.scroll = L.scroll + (r.y + r.h - (L.body.y + L.body.h))
	}
	st.scroll = clamp(st.scroll, 0, L.max_scroll)
}

// The rows the family list SHOWS: the producer's answer (a list gives rows up
// to fit the first screen), not the number asked for. The reveal and the page
// keys read it, so the selection is never parked on a row that is not drawn.
// With no frame context (a test that never drew) it is the number asked for.
@(optimization_mode = "favor_size")
sheet_font_vis :: proc(app: ^App) -> int {
	rc := active_render_ctx
	if rc == nil || rc.window == nil || !app.sheet.open || !app.sheet.font {return SHEET_FONT_VIS}
	L, m := sheet_layout_for(app, rc.text, f32(rc.window.width), f32(rc.window.height))
	if ri, k := sheet_find(m, .Font_List); ri >= 0 && L.shown && L.rows[ri].parts[k].vis > 0 {return L.rows[ri].parts[k].vis}
	return SHEET_FONT_VIS
}

// Keep the selected family in the list's window.
@(optimization_mode = "favor_size")
sheet_font_reveal :: proc(app: ^App) {
	st := &app.sheet
	fonts := sheet_font_matches(app)
	cur := -1
	for fi, j in fonts {if font_choices[fi] == app.settings.font_family {cur = j}}
	VIS := sheet_font_vis(app)
	if cur < 0 {return}
	if cur < st.font_first {st.font_first = cur}
	if cur >= st.font_first + VIS {st.font_first = cur - VIS + 1}
}

// Move the family selection by `d` in the filtered list (the arrows, the pages).
@(private = "file")
@(optimization_mode = "favor_size")
sheet_font_move :: proc(app: ^App, d: int) {
	fonts := sheet_font_matches(app)
	if len(fonts) == 0 {return}
	cur := -1
	for fi, j in fonts {if font_choices[fi] == app.settings.font_family {cur = j}}
	nxt := clamp(cur + d, 0, len(fonts) - 1) if cur >= 0 else (0 if d > 0 else len(fonts) - 1)
	sheet_font_set(app, fonts[nxt])
	sheet_font_reveal(app)
}

// One key while the sheet shows (and no select panel is open). Returns a command
// for the frame to run, or .None.
sheet_key :: proc(app: ^App, text: ^plat.Text, W, H: f32, ev: plat.Key_Event, repeat: bool) -> Command_Id {
	st := &app.sheet
	if ev.ctrl {
		// Ctrl+, closes; the zoom chords work anywhere (the Zoom row says so);
		// Ctrl+A selects the search field. Every other chord is eaten: the sheet
		// is modal, and Ctrl+S behind it would save a tab nobody is looking at.
		#partial switch resolve_key(ev.key, true, ev.alt, .Editor, ev.shift) {
		case .Settings_Open:
			if !repeat {sheet_close(app)}
		case .Zoom_In:
			return .Zoom_In
		case .Zoom_Out:
			return .Zoom_Out
		case .Zoom_Reset:
			return .Zoom_Reset
		case .Select_All:
			if st.focus == .Font_Search {field_select_all(&st.search_st, st.search[:])}
		}
		return .None
	}
	if ev.alt {return .None}
	L, m := sheet_layout_for(app, text, W, H)
	#partial switch ev.key {
	case .Escape:
		if repeat {return .None}
		if st.font {sheet_font_back(app)} else {sheet_close(app)}
		return .None
	case .Tab:
		stops := sheet_stops(app, m)
		cur := -1
		for c, i in stops {if c == st.focus {cur = i}}
		n := len(stops)
		if cur < 0 {
			cur = 0 if !ev.shift else n - 1
		} else {
			cur = (cur + (n - 1 if ev.shift else 1)) % n
		}
		st.focus = stops[cur]
		st.kbd, st.ptr_moved = true, false
		sheet_reveal(app, text, W, H)
		return .None
	case .Page_Up, .Page_Down:
		if st.focus == .Font_List || st.focus == .Font_Search {
			page := sheet_font_vis(app)
			sheet_font_move(app, -page if ev.key == .Page_Up else page)
		} else {
			st.scroll = clamp(L.scroll + (L.body.h * 0.9) * (-1 if ev.key == .Page_Up else 1), 0, L.max_scroll)
		}
		return .None
	}
	st.kbd, st.ptr_moved = true, false
	ri, k := sheet_find(m, st.focus)
	kind := ui.Sheet_Part_Kind.None
	if ri >= 0 {kind = m.rows[ri].parts[k].kind}
	if st.focus == .Nav {
		#partial switch ev.key {
		case .Up, .Left:
			if st.section > min(Sheet_Section) {sheet_section_set(app, Sheet_Section(int(st.section) - 1))}
		case .Down, .Right:
			if st.section < max(Sheet_Section) {sheet_section_set(app, Sheet_Section(int(st.section) + 1))}
		}
		return .None
	}
	if st.focus == .Close || st.focus == .Crumb {
		if ev.key == .Enter {return sheet_button(app, st.focus)}
		return .None
	}
	#partial switch kind {
	case .Switch:
		#partial switch ev.key {
		case .Enter, .Left, .Right:
			if !repeat {sheet_toggle(app, st.focus)}
		}
	case .Segments:
		n := len(m.rows[ri].parts[k].labels)
		cur := m.sel[ri][k]
		#partial switch ev.key {
		case .Left, .Up:
			sheet_seg_pick(app, st.focus, max(0, cur - 1) if cur >= 0 else 0)
		case .Right, .Down:
			sheet_seg_pick(app, st.focus, min(n - 1, cur + 1) if cur >= 0 else 0)
		case .Home:
			sheet_seg_pick(app, st.focus, 0)
		case .End:
			sheet_seg_pick(app, st.focus, n - 1)
		}
	case .Stepper:
		#partial switch ev.key {
		case .Left, .Down:
			sheet_step(app, st.focus, -1)
		case .Right, .Up:
			sheet_step(app, st.focus, 1)
		}
	case .Select:
		#partial switch ev.key {
		case .Enter, .Down, .Up:
			if !repeat {sheet_select_open(app, st.focus, L.rows[ri].parts[k].r, true)}
		}
	case .Button, .Primary, .Link:
		if ev.key == .Enter && !repeat {return sheet_button(app, st.focus)}
	case .List:
		#partial switch ev.key {
		case .Up:
			sheet_font_move(app, -1)
		case .Down:
			sheet_font_move(app, 1)
		case .Home:
			sheet_font_move(app, -1 << 20)
		case .End:
			sheet_font_move(app, 1 << 20)
		}
	case .Field:
		buf := &st.search
		field_sync(&st.search_st, buf[:])
		#partial switch ev.key {
		case .Left:
			field_move(&st.search_st, buf[:], .Left, ev.shift)
		case .Right:
			field_move(&st.search_st, buf[:], .Right, ev.shift)
		case .Home:
			field_move(&st.search_st, buf[:], .Home, ev.shift)
		case .End:
			field_move(&st.search_st, buf[:], .End, ev.shift)
		case .Backspace:
			if field_backspace(&st.search_st, buf) {sheet_search_changed(app)}
		case .Delete:
			if field_delete(&st.search_st, buf) {sheet_search_changed(app)}
		case .Up:
			sheet_font_move(app, -1)
		case .Down:
			sheet_font_move(app, 1)
		}
	}
	return .None
}

// The search changed: the list starts again from its top, and the selection is
// shown if it still matches.
@(private = "file")
sheet_search_changed :: proc(app: ^App) {
	app.sheet.font_first = 0
	sheet_font_reveal(app)
}

// A typed character: Space activates the focused control (as Enter does for a
// button, and toggles a switch); in the font search it types.
sheet_char :: proc(app: ^App, r: rune) -> Command_Id {
	st := &app.sheet
	if st.focus == .Font_Search {
		if r < 32 || len(st.search) >= SHEET_FONT_SEARCH_MAX {return .None}
		field_sync(&st.search_st, st.search[:])
		b, n := utf8.encode_rune(r)
		field_insert(&st.search_st, &st.search, string(b[:n]))
		sheet_search_changed(app)
		return .None
	}
	if r != ' ' {return .None}
	st.kbd, st.ptr_moved = true, false
	#partial switch st.focus {
	case .Restore_Session, .Remember_Views, .Wrap_Default, .Gutter, .Caret_Blink, .Current_Line, .Update_Auto:
		sheet_toggle(app, st.focus)
	case .Theme_File, .Keys_File, .Rules_File, .Settings_File, .Folder_Themes, .Folder_Logs, .Folder_Languages, .Check_Updates, .Install_Here, .License_Buy, .License_Paste, .License_Remove, .About_License, .About_Notices, .About_Logs, .Font_Options, .Close, .Crumb:
		return sheet_button(app, st.focus)
	}
	return .None
}

// --- the pointer --------------------------------------------------------------

// A press on a control (h.kind == .Part).
@(private = "file")
sheet_click :: proc(app: ^App, text: ^plat.Text, L: ui.Sheet_Layout, m: ^Sheet_Model, h: ui.Sheet_Hit, mx: f32, shift: bool, W, H: f32) -> Command_Id {
	st := &app.sheet
	ctl := m.ctl[h.row][h.part]
	p := L.rows[h.row].parts[h.part]
	st.focus = ctl
	#partial switch p.kind {
	case .Switch:
		sheet_toggle(app, ctl)
	case .Segments:
		if h.cell >= 0 {sheet_seg_pick(app, ctl, h.cell)}
	case .Stepper:
		if h.cell == 0 {sheet_step(app, ctl, -1)}
		if h.cell == 2 {sheet_step(app, ctl, 1)}
	case .Select:
		sheet_select_open(app, ctl, p.r, false)
	case .Button, .Primary, .Link:
		return sheet_button(app, ctl)
	case .List:
		if h.cell >= 0 {
			j := p.first + h.cell
			if j >= 0 && j < len(m.fonts) {sheet_font_set(app, m.fonts[j])}
		}
	case .Field:
		cf := sheet_search_field(app, text, p.r)
		field_sync(&st.search_st, st.search[:])
		off := chrome_field_offset_at(cf, mx)
		st.search_st.caret = off
		if !shift {st.search_st.anchor = off}
		st.field_drag = true
		g_field_drag = .Sheet
	}
	return .None
}

// The search field's geometry inside its box (the box is the producer's).
@(optimization_mode = "favor_size")
sheet_search_field :: #force_no_inline proc(app: ^App, text: ^plat.Text, r: ui.Rect) -> Chrome_Field {
	st := &app.sheet
	field_sync(&st.search_st, st.search[:])
	return chrome_field_layout(text, st.search[:], st.search_st, r.x + sx(32), r.y, max(sx(20), r.w - sx(40)), r.h, 0, UI_PX)
}

// Hover, the wheel, the thumb and the presses. Every press is the sheet's: a
// press outside it (on the scrim) closes it, as Esc does.
sheet_mouse :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text) -> (cmd: Command_Id) {
	st := &app.sheet
	W, H := f32(window.width), f32(window.height)
	mx, my := f32(window.mouse_x), f32(window.mouse_y)
	L, m := sheet_layout_for(app, text, W, H)
	// `h` is where the last press (or the drag) is: Window.mouse_x moves only then.
	// The hover and the wheel are where the pointer is NOW. Until Hearth batch 9b
	// the hover read `h`, so a row lit only where the last press had been.
	h := ui.sheet_hit(L, mx, my)
	cx, cy := plat.window_cursor_client(window)
	hov := ui.sheet_hit(L, f32(cx), f32(cy))
	st.hover = hov
	if st.ptr_known && (cx != st.ptr_x || cy != st.ptr_y) {st.ptr_moved = true}
	st.ptr_known, st.ptr_x, st.ptr_y = true, cx, cy
	if st.thumb_drag {
		if !window.mouse_down || !L.bar_on {
			st.thumb_drag = false
		} else if travel := L.track.h - L.thumb.h; travel > 0 {
			st.scroll = clamp(st.drag_s0 + (my - st.drag_y0) * L.max_scroll / travel, 0, L.max_scroll)
		}
	}
	if st.field_drag {
		ri, k := sheet_find(m, .Font_Search)
		if !window.mouse_down || ri < 0 {
			st.field_drag = false
		} else {
			cf := sheet_search_field(app, text, L.rows[ri].parts[k].r)
			st.search_st.caret = chrome_field_offset_at(cf, mx)
		}
	}
	if !st.thumb_drag && !st.field_drag && g_field_drag == .Sheet {g_field_drag = .None}
	if window.scroll_delta != 0 {
		on_list := false
		if hov.kind == .Part && m.ctl[hov.row][hov.part] == .Font_List {
			p := L.rows[hov.row].parts[hov.part]
			if len(m.fonts) > p.n_items {
				on_list = true
				st.font_first = clamp(p.first + window.scroll_delta * 3, 0, len(m.fonts) - p.n_items)
			}
		}
		if !on_list {st.scroll = clamp(L.scroll + f32(window.scroll_delta) * sx(40), 0, L.max_scroll)}
	}
	if window.mouse_pressed {
		st.kbd = false
		switch h.kind {
		case .None:
			sheet_close(app)
		case .Sheet:
		case .Close:
			sheet_close(app)
		case .Nav:
			sheet_section_set(app, Sheet_Section(clamp(h.index, 0, len(Sheet_Section) - 1)))
			st.focus = .Nav
		case .Crumb:
			sheet_font_back(app)
		case .Thumb:
			st.thumb_drag = true
			st.drag_y0, st.drag_s0 = my, L.scroll
			g_field_drag = .Sheet
		case .Track:
			st.scroll = clamp(L.scroll + (L.body.h * 0.9) * (-1 if my < L.thumb.y else 1), 0, L.max_scroll)
		case .Part:
			cmd = sheet_click(app, text, L, m, h, mx, window.mouse_shift, W, H)
		}
	}
	window.mouse_pressed = false
	window.mouse_middle_pressed = false
	window.mouse_right_pressed = false
	window.scroll_delta = 0
	if !st.thumb_drag && !st.field_drag {window.mouse_down = false}
	return
}

// One input event while the sheet shows (frame_input asks the question first). A button
// that opens a tab (Edit…) comes back as `cmd`. Not `taken`: it is for a select's open
// panel, which the menu code handles -- its keys, and characters for its type-ahead.
@(optimization_mode = "favor_size")
sheet_event :: #force_no_inline proc(app: ^App, text: ^plat.Text, W, H: f32, ev: plat.Input_Event) -> (cmd: Command_Id, taken: bool) {
	if !app.sheet.open {return}
	if sheet_menu_open(app) {
		#partial switch ev.kind {
		case .Key:
			c := resolve_key(ev.key, ev.ctrl, ev.alt, .Menu, ev.shift)
			return .None, c == .None || !is_menu_cmd(c)
		case .Char:
			return .None, false
		}
		return .None, true
	}
	#partial switch ev.kind {
	case .Key:
		cmd = sheet_key(app, text, W, H, ev.ev, ev.repeat)
	case .Char:
		cmd = sheet_char(app, ev.r)
	}
	return cmd, true
}

// This frame's mouse, taken by the sheet: called after the frame's events, and not
// while a question shows. With a select's panel open, a press on the panel is left for
// the menu code and the rest are eaten; a press outside the panel closes it.
sheet_take_mouse :: proc(app: ^App, window: ^plat.Window, text: ^plat.Text) -> (cmd: Command_Id) {
	st := &app.sheet
	if !st.open || question_active(app) {return}
	W, H := f32(window.width), f32(window.height)
	if sheet_menu_open(app) {
		mx, my := f32(window.mouse_x), f32(window.mouse_y)
		on_menu := menu_dropdown_hit(text, app, mx, my, W, H)
		if (window.mouse_pressed || window.mouse_right_pressed || window.mouse_middle_pressed) && !on_menu {
			menu_close(app)
			window.mouse_pressed = false
			window.mouse_right_pressed = false
			window.mouse_middle_pressed = false
			window.mouse_down = false
		}
		if !on_menu {window.scroll_delta = 0}
		return
	}
	return sheet_mouse(app, window, text)
}

// After the menus' hit-test (main.odin): while the sheet shows, nothing under it
// takes a press, the wheel or a held button.
sheet_after_menus :: proc(app: ^App, window: ^plat.Window) {
	if !sheet_is_open(app) {return}
	window.mouse_pressed = false
	window.mouse_middle_pressed = false
	window.mouse_right_pressed = false
	window.scroll_delta = 0
	if g_field_drag != .Sheet {window.mouse_down = false}
}

// The pointer over the sheet: a hand on what a click acts on, an I-beam in the
// search field, the arrow everywhere else (the scrim included).
sheet_pointer :: proc(app: ^App, text: ^plat.Text, W, H, x, y: f32) -> (k: plat.Cursor_Kind, over: bool) {
	if !sheet_is_open(app) {return}
	L, m := sheet_layout_for(app, text, W, H)
	h := ui.sheet_hit(L, x, y)
	#partial switch h.kind {
	case .Close, .Nav, .Crumb:
		return .Hand, true
	case .Part:
		#partial switch L.rows[h.row].parts[h.part].kind {
		case .Field:
			return .IBeam, true
		case .Box:
			return .Arrow, true
		case .List:
			return (.Hand if h.cell >= 0 else .Arrow), true
		}
		_ = m
		return .Hand, true
	}
	return .Arrow, true
}

// --- the draw -------------------------------------------------------------------

@(private = "file")
rr :: #force_no_inline proc(dl: ^rd.Draw_List, r: ui.Rect, col: [4]f32, radius: f32, stroke: f32 = 0) {
	rd.rect(dl, {pos = {r.x, r.y}, size = {r.w, r.h}, color = col, radius = {radius, radius, radius, radius}, stroke = stroke})
}

@(private = "file")
text_c :: proc(dl: ^rd.Draw_List, t: ^plat.Text, s: string, r: ui.Rect, px: f32, col: [4]f32, set := plat.Font_Set.UI) {
	fs := chrome_text_fit(t, s, r.w - sx(4), px, set)
	w := chrome_text_w(t, fs, px, set)
	chrome_text(dl, fs, f32(int(r.x + (r.w - w) * 0.5 + 0.5)), chrome_baseline(t, r.y, r.h, px, set), px, col, set)
}

@(optimization_mode = "favor_size")
sheet_draw :: proc(dl: ^rd.Draw_List, text: ^plat.Text, app: ^App, W, H: f32) {
	st := &app.sheet
	if !st.open {return}
	caret_drawn_under()
	L, m := sheet_layout_for(app, text, W, H)
	if !L.shown {return}
	rd.rect(dl, {pos = {0, 0}, size = {W, H}, color = g_theme[.Scrim]})
	S := L.sheet
	R12, R6 := sx(12), sx(6)
	rd.rect(dl, {pos = {S.x, S.y + lift_px()}, size = {S.w, S.h}, color = g_theme[.Lift], radius = {R12, R12, R12, R12}})
	rr(dl, S, g_theme[.Bg_Raised], R12)
	hover_on := !st.kbd || st.ptr_moved
	hv := st.hover

	// --- the nav
	if L.narrow {
		rd.rect(dl, {pos = {S.x, S.y + L.nav.h}, size = {S.w, hairline()}, color = g_theme[.Border_Subtle]})
		sheet_seg_draw(dl, text, L.nav_seg, SHEET_SECTION_NAMES[:], int(st.section), hv.kind == .Nav && hover_on ? hv.index : -1, UI_PX)
	} else {
		rd.rect(dl, {pos = {S.x, S.y}, size = {L.nav.w, S.h}, color = g_theme[.Bg_Panel], radius = {R12, 0, 0, R12}})
		rd.rect(dl, {pos = {S.x + L.nav.w - hairline(), S.y}, size = {hairline(), S.h}, color = g_theme[.Border_Subtle]})
		chrome_text(dl, "Settings", L.title.x, chrome_baseline(text, L.title.y, L.title.h, UI_TITLE_PX, .UI_Semibold), UI_TITLE_PX, g_theme[.Text_Primary], .UI_Semibold)
		for i in 0 ..< L.n_nav {
			r := L.nav_items[i]
			sel := i == int(st.section)
			hot := hover_on && hv.kind == .Nav && hv.index == i
			if sel || hot {rr(dl, r, g_theme[.Bg_Hover], R6)}
			if sel {rd.rect(dl, {pos = {r.x, r.y + (r.h - sx(16)) * 0.5}, size = {sx(3), sx(16)}, color = g_theme[.Accent], radius = {sx(2), sx(2), sx(2), sx(2)}})}
			col := on_hover(sel || hot, g_theme[.Text_Primary] if sel || hot else g_theme[.Text_Secondary])
			chrome_text(dl, SHEET_SECTION_NAMES[i], r.x + sx(12), chrome_baseline(text, r.y, r.h, UI_PX), UI_PX, col)
		}
	}
	// --- the close button (top right of the body; in the bar when narrow)
	{
		c := L.close
		if hover_on && hv.kind == .Close {rr(dl, c, g_theme[.Bg_Hover], R6)}
		ic := sx(16)
		icon_draw(dl, .Close, c.x + (c.w - ic) * 0.5, c.y + (c.h - ic) * 0.5, ic, on_hover(hover_on && hv.kind == .Close, g_theme[.Text_Secondary]))	}
	// --- the heading
	if L.heading_in {
		hb := chrome_baseline(text, L.heading.y, L.heading.h, UI_HEAD_PX, .UI_Semibold)
		if st.font {
			cw := chrome_text(dl, "Appearance", L.heading.x, hb, UI_HEAD_PX, g_theme[.Accent_Text], .UI_Semibold)
			if hover_on && hv.kind == .Crumb {rd.rect(dl, {pos = {L.heading.x, hb + sx(2)}, size = {cw - L.heading.x, hairline()}, color = g_theme[.Accent_Text]})}
			chrome_text(dl, " › Text font", cw, hb, UI_HEAD_PX, g_theme[.Text_Primary], .UI_Semibold)
		} else {
			chrome_text(dl, chrome_text_fit(text, SHEET_SECTION_NAMES[int(st.section)], L.heading.w, UI_HEAD_PX, .UI_Semibold), L.heading.x, hb, UI_HEAD_PX, g_theme[.Text_Primary], .UI_Semibold)
		}
	}
	if L.sub_in {
		chrome_text(dl, sheet_sub_text(st.section), L.sub.x, chrome_baseline(text, L.sub.y, L.sub.h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
	}
	// --- the rows
	for ri in 0 ..< L.n_rows {
		row := &L.rows[ri]
		rin := &m.rows[ri]
		if row.label_in {
			chrome_text(dl, chrome_text_fit(text, rin.label, row.label.w, UI_ROW_PX), row.label.x, chrome_baseline(text, row.label.y, row.label.h, UI_ROW_PX), UI_ROW_PX, g_theme[.Text_Primary])
		}
		for k in 0 ..< row.n_desc {
			if !row.desc_in[k] {continue}
			ln := row.lines[k]
			s := strings.trim_space(rin.desc[ln.lo:ln.hi])
			if row.cut && k == row.n_desc - 1 {s = chrome_text_fit(text, strings.trim_space(rin.desc[ln.lo:]), row.desc[k].w, UI_SMALL_PX)}
			chrome_text(dl, s, row.desc[k].x, chrome_baseline(text, row.desc[k].y, row.desc[k].h, UI_SMALL_PX), UI_SMALL_PX, g_theme[.Text_Muted])
		}
		if row.rule_in {rd.rect(dl, {pos = {row.rule.x, row.rule.y}, size = {row.rule.w, hairline()}, color = g_theme[.Border_Subtle]})}
		for k in 0 ..< row.n {
			p := &row.parts[k]
			if !p.inside {continue}
			ctl := m.ctl[ri][k]
			hot := hover_on && hv.kind == .Part && hv.row == ri && hv.part == k
			sheet_part_draw(dl, text, app, p, &rin.parts[k], m, ri, k, ctl, hot, hot ? hv.cell : -1)
		}
	}
	// --- the scrollbar (the design's thumb)
	if L.bar_on {
		t := L.thumb
		col := g_theme[.Scrollbar_Thumb]
		rd.rect(dl, {pos = {t.x + sx(2), t.y}, size = {t.w - sx(4), t.h}, color = col, radius = {sx(2), sx(2), sx(2), sx(2)}})
	}
	rr(dl, S, g_theme[.Border_Strong], R12, float_border())
}

// THE SHEET'S FOCUSED CONTROL as a Focus_Stop: its rect from the sheet's one
// layout and the radius it is drawn with. focus_ring (focus.odin) asks it; the
// sheet draws no ring of its own. ok = false when nothing has the focus, or the
// control is scrolled out of the body: a control that is not drawn has no ring.
sheet_focus_stop :: proc(app: ^App, L: ^ui.Sheet_Layout, m: ^Sheet_Model) -> (s: Focus_Stop, ok: bool) {
	st := &app.sheet
	if !L.shown || st.focus == .None {return}
	R6 := sx(6)
	s.kind, s.index, s.radius = .Sheet, int(st.focus), R6
	#partial switch st.focus {
	case .Nav:
		// The selected section's row; in a narrow sheet, its segment.
		i := int(st.section)
		if L.narrow {
			if i >= L.nav_seg.n {return}
			s.rect = L.nav_seg.cells[i]
		} else {
			if i >= L.n_nav {return}
			s.rect = L.nav_items[i]
		}
		return s, true
	case .Close:
		s.rect = L.close
		return s, true
	case .Crumb:
		if !st.font || !L.heading_in {return}
		s.rect, s.radius = L.crumb, sx(4)
		return s, true
	}
	ri, k := sheet_find(m, st.focus)
	if ri < 0 {return}
	p := &L.rows[ri].parts[k]
	if !p.inside {return}
	s.rect = p.r
	#partial switch p.kind {
	case .Switch:
		s.rect, s.radius = p.sw.track, p.sw.track.h * 0.5
	case .Segments:
		// The segment that is on; the first one when none is.
		sel := m.sel[ri][k]
		if p.seg.n <= 0 || sel >= p.seg.n {return}
		s.rect = p.seg.cells[max(sel, 0)]
	case .Stepper:
		s.rect = p.st.box
	case .Select:
		s.rect = p.sel.box
	case .Link:
		s.radius = sx(4)
	case .Box, .None:
		return
	}
	return s, true
}

// A segmented control: the track, the selected segment raised, the labels.
@(private = "file")
@(optimization_mode = "favor_size")
sheet_seg_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, g: ui.Seg_Geo, labels: []string, sel, hot: int, px: f32) {
	R6 := sx(6)
	rr(dl, g.track, g_theme[.Bg_Sunk], R6 + sx(2))
	for i in 0 ..< g.n {
		c := g.cells[i]
		on := i == sel
		if on {
			rr(dl, c, g_theme[.Segment_On], R6)
			segment_on_mark(dl, c, R6)
		} else if i == hot {
			rr(dl, c, g_theme[.Bg_Hover], R6)
		}
		set := plat.Font_Set.UI_Semibold if on else plat.Font_Set.UI
		col := on_hover(!on && i == hot, g_theme[.Text_Primary] if on || i == hot else g_theme[.Text_Secondary])
		text_c(dl, t, labels[i] if i < len(labels) else "", c, px, col, set)
	}
}

@(private = "file")
sheet_part_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, p: ^ui.Sheet_Part, pin: ^ui.Sheet_Part_In, m: ^Sheet_Model, ri, k: int, ctl: Sheet_Ctl, hot: bool, cell: int) {
	R6 := sx(6)
	#partial switch p.kind {
	case .Switch:
		g := p.sw
		rad := g.track.h * 0.5
		if pin.on {
			col := g_theme[.Accent_Hover] if hot else g_theme[.Accent]
			rr(dl, g.track, col, rad)
			rr(dl, g.knob, g_theme[.On_Accent], g.knob.h * 0.5)
		} else {
			rr(dl, g.track, g_theme[.Bg_Hover] if hot else g_theme[.Bg_Sunk], rad)
			rr(dl, g.track, on_hover(hot, g_theme[.Control_Border]), rad, hairline())
			rr(dl, g.knob, on_hover(hot, g_theme[.Control_Border]), g.knob.h * 0.5)
		}
	case .Segments:
		sheet_seg_draw(dl, t, p.seg, pin.labels, m.sel[ri][k], cell if hot else -1, UI_PX)
	case .Stepper:
		g := p.st
		rr(dl, g.box, g_theme[.Bg_Raised], R6)
		if hot && cell == 0 && !m.lo[ri][k] {rd.rect(dl, {pos = {g.minus.x, g.minus.y}, size = {g.minus.w, g.minus.h}, color = g_theme[.Bg_Hover], radius = {R6, 0, 0, R6}})}
		if hot && cell == 2 && !m.hi[ri][k] {rd.rect(dl, {pos = {g.plus.x, g.plus.y}, size = {g.plus.w, g.plus.h}, color = g_theme[.Bg_Hover], radius = {0, R6, R6, 0}})}
		rr(dl, g.box, g_theme[.Border_Strong], R6, hairline())
		text_c(dl, t, "−", g.minus, UI_ROW_PX, g_theme[.Text_Dim] if m.lo[ri][k] else on_hover(hot && cell == 0, g_theme[.Text_Primary]))
		text_c(dl, t, "+", g.plus, UI_ROW_PX, g_theme[.Text_Dim] if m.hi[ri][k] else on_hover(hot && cell == 2, g_theme[.Text_Primary]))
		text_c(dl, t, pin.labels[0] if len(pin.labels) > 0 else "", g.value, UI_PX, g_theme[.Text_Primary], .UI_Semibold)
	case .Select:
		g := p.sel
		open := sheet_menu_open(app) && app.sheet.menu_ctl == ctl
		rr(dl, g.box, g_theme[.Bg_Hover] if hot || open else g_theme[.Bg_Raised], R6)
		rr(dl, g.box, g_theme[.Accent] if open else g_theme[.Border_Strong], R6, hairline())
		v := pin.labels[0] if len(pin.labels) > 0 else ""
		chrome_text(dl, chrome_text_fit(t, v, g.label.w, UI_PX), g.label.x, chrome_baseline(t, g.box.y, g.box.h, UI_PX), UI_PX, on_hover(hot || open, g_theme[.Text_Primary]))
		icon_draw(dl, .Chevron, g.chevron.x, g.chevron.y, g.chevron.w, on_hover(hot || open, g_theme[.Text_Secondary]))
	case .Button, .Primary:
		r := p.r
		primary := p.kind == .Primary
		fill := (g_theme[.Accent_Hover] if hot else g_theme[.Accent]) if primary else (g_theme[.Bg_Hover] if hot else g_theme[.Bg_Raised])
		rr(dl, r, fill, R6)
		if !primary {rr(dl, r, g_theme[.Border_Strong], R6, hairline())}
		set := plat.Font_Set.UI_Semibold if primary else plat.Font_Set.UI
		text_c(dl, t, pin.labels[0] if len(pin.labels) > 0 else "", r, UI_PX, g_theme[.On_Accent] if primary else on_hover(hot, g_theme[.Text_Primary]), set)
	case .Link:
		r := p.r
		s := pin.labels[0] if len(pin.labels) > 0 else ""
		x := r.x + sx(4)
		b := chrome_baseline(t, r.y, r.h, UI_PX)
		x1 := chrome_text(dl, s, x, b, UI_PX, g_theme[.Accent_Text])
		if hot {rd.rect(dl, {pos = {x, b + sx(2)}, size = {x1 - x, hairline()}, color = g_theme[.Accent_Text]})}
	case .Field:
		r := p.r
		rr(dl, r, g_theme[.Bg_Sunk], R6)
		on := app.sheet.focus == .Font_Search
		if on {rr(dl, r, g_theme[.Accent], R6, hairline())}
		ic := sx(16)
		icon_draw(dl, .Search, r.x + sx(10), r.y + (r.h - ic) * 0.5, ic, g_theme[.Text_Muted])
		cf := sheet_search_field(app, t, r)
		if len(app.sheet.search) == 0 {
			chrome_text(dl, SHEET_SEARCH_FONTS, cf.x, chrome_baseline(t, r.y, r.h, UI_PX), UI_PX, g_theme[.Text_Muted])
			chrome_field_draw_marks(dl, cf, g_theme[.Selection_Doc], g_theme[.Caret], on)
		} else {
			chrome_field_draw(dl, cf, string(app.sheet.search[:]), UI_PX, g_theme[.Text_Primary], g_theme[.Selection_Doc], g_theme[.Caret], on)
		}
	case .List:
		r := p.r
		rr(dl, r, g_theme[.Bg_Base], R6)
		rr(dl, r, g_theme[.Border_Subtle], R6, hairline())
		sel := m.sel[ri][k]
		if p.n_items == 0 {
			chrome_text(dl, "No font matches.", r.x + sx(12), chrome_baseline(t, r.y, m_list_h(p), UI_PX), UI_PX, g_theme[.Text_Muted])
		}
		for i in 0 ..< p.n_items {
			it := p.items[i]
			j := p.first + i
			if j < 0 || j >= len(m.fonts) {continue}
			name := font_choices[m.fonts[j]]
			on := j == sel
			if on {
				rr(dl, {it.x + sx(2), it.y + sx(1), it.w - sx(4), it.h - sx(2)}, g_theme[.Selection_List], sx(4))
			} else if hot && cell == i {
				rr(dl, {it.x + sx(2), it.y + sx(1), it.w - sx(4), it.h - sx(2)}, g_theme[.Bg_Hover], sx(4))
			}
			// Both fills are COLOR_HIGHLIGHT in high contrast: the name and the check
			// (Accent, the same color as the fill there) go to HighlightText.
			col := on_hover(on || (hot && cell == i), g_theme[.Text_Primary])
			if on {icon_draw(dl, .Check, it.x + sx(10), it.y + (it.h - sx(16)) * 0.5, sx(16), on_hover(true, g_theme[.Accent]))}
			chrome_text(dl, chrome_text_fit(t, name, it.w - sx(44), UI_PX), it.x + sx(34), chrome_baseline(t, it.y, it.h, UI_PX), UI_PX, col)
		}
		// How far through the list the window is, when it does not show it all.
		if len(m.fonts) > p.n_items && p.n_items > 0 {
			th := max(sx(16), r.h * f32(p.n_items) / f32(len(m.fonts)))
			ty := r.y + (r.h - th) * f32(p.first) / f32(len(m.fonts) - p.n_items)
			rd.rect(dl, {pos = {r.x + r.w - sx(7), ty + sx(2)}, size = {sx(4), th - sx(4)}, color = g_theme[.Scrollbar_Thumb], radius = {sx(2), sx(2), sx(2), sx(2)}})
		}
	case .Box:
		sheet_preview_draw(dl, t, app, p.r)
	}
}

@(private = "file")
m_list_h :: proc(p: ^ui.Sheet_Part) -> f32 {return min(p.r.h, sx(28))}

// The Font screen's preview: the real face at the real size (the old Font page's
// content, spec). Lines that do not fit the box are not drawn: there is no
// scissor, and a glyph past the box would sit on the next row.
@(private = "file")
sheet_preview_draw :: proc(dl: ^rd.Draw_List, t: ^plat.Text, app: ^App, r: ui.Rect) {
	px := sheet_doc_px()
	x := r.x + sx(12)
	bottom := r.y + r.h
	rr(dl, r, g_theme[.Bg_Base], sx(6))
	rr(dl, r, g_theme[.Border_Subtle], sx(6), hairline())
	y := r.y + sx(8) + px
	if y < bottom {rd.text(dl, fit_doc(t, FONT_PREVIEW_PANGRAM, r.w - sx(24), px), x, y, px, g_theme[.Text_Primary], .Doc)}
	y += px * 1.6
	if y < bottom {rd.text(dl, fit_doc(t, FONT_PREVIEW_GLYPHS, r.w - sx(24), px), x, y, px, g_theme[.Text_Secondary], .Doc)}
	y += px * 1.9
	// A real code sample, colored by the real JSON lexer (the old page's rule:
	// the sample cannot drift from what the editor would draw for the bytes).
	panh := px * 1.5 * f32(len(FONT_PREVIEW_SAMPLE)) + px * 0.6
	if y - px + panh <= bottom {
		rd.rect(dl, {pos = {r.x + sx(6), y - px}, size = {r.w - sx(12), panh}, color = g_theme[.Bg_Raised], radius = {sx(4), sx(4), sx(4), sx(4)}})
		cwd := plat.text_char_width(t, px, .Doc)
		maxc := int((r.w - sx(24)) / max(cwd, 1))
		for line in FONT_PREVIEW_SAMPLE {
			ln := line[:min(len(line), max(0, maxc))]
			toks: [64]base.Token
			nt := base.lex_json(transmute([]u8)ln, toks[:])
			rd.text(dl, ln, x, y, px, g_theme[.Text_Secondary], .Doc)
			for kk in 0 ..< nt {
				tk := toks[kk]
				if tk.start + tk.len > len(ln) {continue}
				role, ok := token_role(tk)
				if !ok {continue}
				rd.text(dl, ln[tk.start:tk.start + tk.len], x + f32(tk.start) * cwd, y, px, g_theme[role], .Doc)
			}
			y += px * 1.5
		}
	}
}

// A document-face line cut to whole cells that fit (the face is fixed-width).
@(private = "file")
fit_doc :: proc(t: ^plat.Text, s: string, w, px: f32) -> string {
	cw := plat.text_char_width(t, px, .Doc)
	n := int(w / max(cw, 1))
	if n >= len(s) {return s}
	return s[:max(0, n)]
}

// --- the settings file --------------------------------------------------------

// Advanced ▸ Settings file: settings.txt as a text tab (written first, so it
// exists and carries every value). Saving it re-reads it (settings_reload_if_active).
@(optimization_mode = "favor_size")
settings_file_edit :: proc(app: ^App) -> bool {
	path, ok := settings_path()
	if !ok {
		app_note(app, "settings.txt is not available. The settings folder could not be found.")
		return false
	}
	settings_save(app.settings)
	return app_open_path(app, path)
}

// Re-read settings.txt if `path` is it: after a save of the tab, and after the
// watcher reloads it. The mirror of keymap_reload_if_active.
@(optimization_mode = "favor_size")
settings_reload_if_active :: proc(app: ^App, path: string) -> bool {
	sp, ok := settings_path()
	if !ok || path == "" {return false}
	norm :: proc(s: string) -> string {
		fwd, _ := strings.replace_all(s, "\\", "/", context.temp_allocator)
		return strings.to_lower(fwd, context.temp_allocator)
	}
	if norm(path) != norm(sp) {return false}
	app.settings = settings_load()
	g_theme = theme_resolve(app.settings.theme_name)
	// Applied, NOT saved: the file is the source here, and a save would change
	// it on disk again -- which the watcher would read as another outside change
	// and reload, for ever.
	if rc := active_render_ctx; rc != nil && rc.app == app {
		settings_apply_font(rc)
		settings_apply_preview_font(rc)
		settings_apply(rc)
	}
	return true
}
