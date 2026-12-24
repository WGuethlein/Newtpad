// Layer: program — the color model. One role per semantic slot; a Theme is a
// TOTAL array over the enum, so adding a role forces every theme to supply a
// value rather than silently inheriting a zero (which is transparent black, an
// invisible hole rather than an obvious error).
//
// Dark is a *consolidation* of the 107 color literals previously hand-picked
// per call site across src/program, not a literal transcription of all of
// them: a faithful one-role-per-literal model came to 66 roles
// and was rejected as a theme nobody would author. Clustering the 61 distinct
// values by chroma and luminance found the real structure -- ten neutral tiers
// absorbing 42 near-duplicate grays/blues across 81 call sites, and fifteen
// accents that carry real meaning and stay separate. That table is the single
// source of truth for both this file and themetest; do not re-derive it.
//
// Consequence: Dark is deliberately no longer pixel-identical to the
// pre-migration UI -- roughly 50 of the 107 call sites will shift by a small
// amount once Tasks 2/3 migrate onto these roles. The mechanical guard for
// that migration isn't "nothing changed", it's "every changed pixel was one
// of the literals this role's comment lists below" -- themetest checks
// exactly that, role by role.
package main

import fmt "src:say"
import "core:math"
import base "src:base"
import plat "src:platform"
import "core:strconv"
import "core:strings"

Color_Role :: enum u8 {
	// --- neutrals: 10 roles absorbing 42 values across 81 sites ---

	// #171C29 (3: main.odin:903,942 gutter/preview bg + main.odin:842 the frame
	// clear behind the plain-text/table/markdown-preview canvas, found only
	// after the fact -- see doc_canvas_clear's comment) + #1A1F29 (3:
	// ui_tabs.odin:27 tab strip, settings.odin:293 + fontpage.odin:45 full-page
	// bg) + #1C212B (1: palette.odin:277 body bg). Tied at 3 sites (#171C29 vs
	// #1A1F29); chose #1A1F29 since its three sites span three separate files
	// (ui_tabs, settings, fontpage) vs #171C29's three, which all live in
	// main.odin.
	Bg_Base,
	// #1F242E (2: menu.odin bar + markdown.odin MD_CODEBG) + #1F2430 (1:
	// history.odin:113) + #212633 (1: menu.odin drop) + #242933 (1:
	// main.odin:1022 find bar bg) + #242936 (1: ui_tabs.odin:28 inactive tab) +
	// #262B38 (1: palette.odin:278 query bg). Winner: #1F242E (2 sites).
	Bg_Panel,
	// #292E38 (3: main.odin:923,959,972 scrollbar track) + #293345 (1:
	// table.odin:205 header row band). Winner: #292E38 (3 sites).
	Bg_Raised,
	// Hover fill for any tab, menu row, settings row or palette row.
	//
	// Implicit today: every hover surface reaches for Selection_List or
	// Border_Subtle, so an author cannot make hover quieter than the keyboard
	// cursor -- which is the one distinction two-weight selection needs (spec, "mouse hover uses bg_hover; keyboard cursor uses the accent fill").
	// A themer cannot change what has no name.
	Bg_Hover,
	// #333B4C (3: ui_tabs.odin:29,231,239 active-tab/overflow/plus fill) +
	// #3D4554 (1: table.odin:204 column separator). Winner: #333B4C (3 sites).
	Border_Subtle,
	// #475266 (2: ui_tabs.odin:172,193 caption/menu hover) + #4C576B (5:
	// history.odin:112, palette.odin:276, menu.odin border, markdown.odin
	// MD_RULE, main.odin:947 split divider). Winner: #4C576B (5 sites).
	Border_Strong,
	// #6B758A (1: menu.odin dim) + #6B788F (2: settings.odin:334,
	// doc.odin:2196 gutter numbers) + #6B7A99 (3: main.odin:924,960,973
	// scrollbar thumb) + #737D91 (4: history.odin:136, palette.odin:285,
	// fontpage.odin:97, main.odin:1122) + #7A8599 (1: history.odin:128) +
	// #808A9E (1: palette.odin:310) + #808CA3 (6: settings.odin:298,308,
	// history.odin:117, fontpage.odin:50,67,75). Winner: #808CA3 (6 sites).
	//
	// Second candidate role split (found in the final review, alongside
	// Border_Subtle's -- see theme_light's comment): this role is both a text
	// color (gutter numbers, every hint line) AND a fill (the scrollbar
	// thumb, main.odin:924,960,973). An author darkening it for gutter
	// legibility unavoidably darkens the thumb too; Light already shows this
	// as a heavy near-black bar on a pale track. Not split here -- the project rules
	// principle 3 (fight options) and the same "the author decides, not this
	// batch" call Border_Subtle got -- but recorded so the next batch finds
	// both candidates together instead of re-discovering this one alone.
	Text_Muted,
	// #8C99B2 (3: settings.odin:327 off, markdown.odin MD_MUTED,
	// main.odin:1109 default status) + #94A3C2 (1: menu.odin chord) +
	// #99A3B8 (2: ui_tabs.odin:222, palette.odin:290) + #9EADCC (1:
	// palette.odin:315) + #A8B2C7 (1: ui_tabs.odin:220 inactive tab fg).
	// Winner: #8C99B2 (3 sites).
	Text_Dim,
	// #B8C2D6 (1: ui_tabs.odin:175 default caption fg) + #B8C7E0 (1:
	// palette.odin:295) + #BFC9DB (2: ui_tabs.odin:233,241) + #BFCCE0 (1:
	// fontpage.odin:85) + #CCD6E6 (2: ui_tabs.odin:195, palette.odin:306
	// default). Tied at 2 sites (#BFC9DB vs #CCD6E6); chose #CCD6E6 since its
	// two sites span two different widgets (hamburger icon, palette result
	// text) vs #BFC9DB's two sites both within ui_tabs.odin.
	Text_Secondary,
	// #DBE6F5 (3: table.odin:203, doc.odin:2172, markdown.odin MD_TEXT) +
	// #E0E8F5 (2: history.odin:127, fontpage.odin:83) + #E6EBF7 (1: menu.odin
	// fg) + #EBF0FA (5: ui_tabs.odin:220 active, settings.odin:307,
	// history.odin:115, palette.odin:282, fontpage.odin:64) + #F0F5FC (3:
	// table.odin:230, settings.odin:297, fontpage.odin:49) + #F2F5FC (1:
	// palette.odin:306 selected). Winner: #EBF0FA (5 sites).
	Text_Primary,
	// #F5F5FA (1: ui_tabs.odin:175 hot) + #FAFCFF (1: markdown.odin MD_BOLD) +
	// #FFFFFF (2: table.odin:249,252) + #D1E6FA (1: main.odin:1052 replace
	// text). Winner: #FFFFFF (2 sites).
	Text_Bright,

	// --- Hearth: D's surfaces and states that had no
	// name. Every one DERIVES (THEME_DERIVATIONS) when a theme file changes the
	// roles it is made from, so a file written for v0.117.0 still loads and gets
	// D's surfaces in its own colors.
	//
	// Text fields, segmented tracks, inline code in the editor. `sunk` in D.
	Bg_Sunk,
	// The pressed fill of rows, buttons, tabs and footer cells.
	Bg_Press,
	// The selected segment of a segmented control.
	Segment_On,
	// The outline of a switch's off-track and a checkbox: the controls whose
	// shape is the only cue, held to WCAG 1.4.11's 3:1, which a hairline is not.
	Control_Border,

	// --- accents: 15 roles, each carrying real meaning ---

	// #334C7A (1: doc.odin:1989 in-document text selection).
	Selection_Doc,
	// #33476B (2: history.odin:123, palette.odin:303 selected list row) +
	// #334C73 (1: table.odin:246 cell being edited) + #3D4C6B (1: menu.odin
	// hover) + #2E3D57 (2: settings.odin:305, fontpage.odin:62 selected
	// settings row). Tied at 2 sites (#33476B vs #2E3D57); chose #33476B for
	// tighter fit with the role's name -- history/palette are literal
	// scrollable selection lists, settings/fontpage a single focus row.
	Selection_List,
	// #F2D959 (1: main.odin:927 editor caret).
	Caret,
	// #F2E08C (3: main.odin:1050,1055,1121 find-bar accent) + #CCC280 (1:
	// settings.odin:345 warning note). Winner: #F2E08C (3 sites).
	Accent,
	// Fill behind a selected settings row and the filter band.
	//
	// A role and not "12% Accent over the surface", deliberately: an alpha wash
	// inverts on a light theme, where it must be DARKER than the page rather
	// than lighter. Storing the resolved surface color is the only form that
	// survives an author replacing Accent in either direction.
	Accent_Wash,
	// The keyboard focus ring. Both built-ins give it the same value as Accent,
	// and it is still its own role: an author may want the accent quiet and
	// focus loud, and focus is the one cue that must never be tuned away for
	// aesthetics (spec, "if a thing can be reached with Tab, it draws the
	// ring"). Consumed by batch 13 through the pipeline this batch adds.
	Focus_Ring,
	// The scrollbar thumb. THE role this file has already asked for -- see the
	// second-candidate note on Text_Muted above, which records that Text_Muted
	// is both a text color (gutter numbers, every hint line) AND this fill, so
	// "an author darkening it for gutter legibility unavoidably darkens the
	// thumb too; Light already shows this as a heavy near-black bar on a pale
	// track." That note ends "recorded so the next batch finds both candidates
	// together instead of re-discovering this one alone." This is that batch,
	// and the UI design arrived at the same split independently.
	//
	// Border_Subtle, the other candidate recorded there, is NOT split here: its
	// two jobs (table hairline, active-tab fill) are both chrome on chrome,
	// while this one is a fill on the document canvas judged at 3:1 for
	// non-text contrast. Still open.
	Scrollbar_Thumb,
	// The alternating row fill in the table view. A new role and not
	// a reuse: the design's central claim is "Column rules are gone -- table_zebra
	// carries the eye instead", so the banding is now the ONLY thing separating
	// one CSV row from the next, and the value it needs is a hair off Bg_Base in
	// the direction of the surface. Nothing existing sits there. Bg_Panel and
	// Bg_Raised are the two candidates and both are wrong by a factor: they are
	// CHROME tiers (the tab rail, the menu drop, and -- in this very view -- the
	// header band), sized to read as a separate plane, and a band that loud is
	// exactly the "grid louder than the data" failure the design removed the column
	// rules to avoid. Judged against Bg_Base, not for contrast but for the LACK
	// of it: themetest asserts an upper bound on this pair, which is the only
	// contrast assertion in the palette that runs that direction.
	Table_Zebra,
	// #6B6129 (1: find.odin:581 "muted amber" match highlight).
	Find_Match_Bg,
	// #73B2FA (1: doc.odin:2158 LINK_COL).
	Link,
	// #F28C59 (1: main.odin:1109 warn branch of the status bar).
	Warning,
	// #BF2929 (1: ui_tabs.odin:172 close-caption hover).
	Danger,
	// #8CD999 (4: settings.odin:327 on, history.odin:129 current,
	// fontpage.odin:65, menu.odin check).
	Success,
	// #B8D9FF (1: markdown.odin MD_HEAD).
	Md_Heading,
	// #F2CCA6 (1: markdown.odin MD_CODE).
	Md_Code,
	// Fill behind a code span and a fenced block. Md_Code is a foreground and
	// there is no matching background, so a code span renders as colored text
	// on the page rather than as a block -- the one markdown construct whose
	// whole visual job is to be a container.
	Md_Code_Bg,
	// #CCDBC7 (1: markdown.odin MD_ITALIC).
	Md_Italic,
	// #A8B89E (1: markdown.odin MD_QUOTE).
	Md_Quote,
	// Thematic breaks, table borders, and the h1/h2 underline in the preview.
	// All three draw with Border_Strong today (markdown.odin:559,694) -- a
	// CHROME role, shared with dropdown borders and the split divider -- so an
	// author tuning menu borders moves every markdown rule with them.
	Md_Rule,
	// --- preview roles added for the Obsidian themes ---
	// Each exists because Obsidian's default theme draws that thing in a color
	// no other role holds, and each is DERIVED in Dark and Light (theme_derive)
	// so those two, and every file theme based on them, draw exactly what they
	// drew before the role existed.
	//
	// A done task's prose. Obsidian: --checklist-done-color (= --text-muted),
	// one tier ABOVE the list marker's --text-faint. Derived: Text_Primary
	// muted MD_DONE_MUTE toward Bg_Base, the value md_task_prose_style computed.
	Md_Done,
	// ~~struck~~ text. Obsidian keeps it at --text-normal (only the line marks
	// it); Newtpad's own themes drop it to Text_Muted. Derived: Text_Muted.
	Md_Strike,
	// The preview table's header-row fill. Obsidian: --table-header-background,
	// transparent. Derived: Bg_Raised, the chrome tier it borrowed until now.
	Md_Table_Head,
	// The preview table's alternate-row band. Obsidian:
	// --table-row-alt-background, transparent. Not Table_Zebra itself because
	// the CSV grid's banding is the only thing separating its rows (Table_Zebra's
	// note) and must survive a theme whose preview has none. Derived: Table_Zebra.
	Md_Table_Zebra,
	// The preview's CALLOUT colors, one per Obsidian color family (13 callout
	// types share 7: Md_Callout_Of maps them). Obsidian: --callout-* = the
	// --color-*-rgb of its theme, so they differ between Obsidian Dark and Light.
	// A callout's title is drawn in them on a tenth of themselves, so each theme has the
	// lightness that reads at 4.5 to 1 there, with the same hues (seencallouttest).
	Md_Callout_Blue,
	Md_Callout_Cyan,
	Md_Callout_Green,
	Md_Callout_Orange,
	Md_Callout_Red,
	Md_Callout_Purple,
	Md_Callout_Gray,
	// The external-link icon after a web link. Obsidian draws it as a
	// fixed #888 SVG in BOTH of its themes (measured: peak 136 on 30 and on 255),
	// a color no other role holds. Derived in Dark and Light: Text_Muted.
	Md_Link_Icon,
	// --- the preview's own copies of the chrome roles it used to read. D changes the chrome's text, accent, wash, border
	// and match colors; the rendered document must not move by one pixel. So
	// every markdown*.odin read of a chrome role reads its twin instead, and
	// Dark and Light STATE each twin at exactly the value its chrome role held at
	// v0.117.0. A theme FILE that sets the chrome role (every v0.117.0 export
	// does) gets the twin derived from it, so a file theme's preview does not
	// move either. The Obsidian themes derive them from their own chrome roles,
	// which they state unchanged. The spec expected five; the preview's reads
	// needed eight (bold text, ==highlight== and the property pill's border are
	// the three it did not list).
	Md_Text, // was Text_Primary: prose, headings' base, properties' values
	Md_Bold, // was Text_Bright: **bold**
	Md_Secondary, // was Text_Secondary: property keys, embed notes
	Md_Muted, // was Text_Muted: list markers, checkbox border, labels, html source
	Md_Accent, // was Accent: the quote bar, a checked box, the embed bar
	Md_Accent_Wash, // was Accent_Wash: the #tag pill
	Md_Mark, // was Find_Match_Bg: ==highlight==
	Md_Border, // was Border_Subtle: the property pill's outline
	// Filter_Bg and Filter_Text are GONE. They existed for one band, and the UI design
	// 12 folds that band into the same Accent_Wash a selected settings row uses:
	// "a mode must be obvious; it does not have to be the loudest thing on
	// screen", and one fill meaning "something is active" everywhere is worth
	// more than a bespoke green. Two fewer roles for a themer to reason about,
	// which is the direction 6v set when it took 66 down to 25.
	// The bookmark mark in the left margin (doc_bookmark_rects). A new role
	// rather than a reuse: the nearest existing candidates are Accent (the find
	// bar) and Caret, and a mark that changes color when an author retunes the
	// find bar is the kind of coupling these roles exist to prevent. It is also
	// the one mark on the canvas that must read against the document
	// background, which is a different constraint from any chrome accent.
	Bookmark,
	// The find-match ticks on the vertical scrollbar (find_mark_rects). A new
	// role for the same reason Bookmark is one, plus a constraint no existing
	// role carries: this is the only accent drawn as a solid fill on the
	// scrollbar TRACK (Bg_Raised), so it is judged against that surface and not
	// against Bg_Base. Find_Match_Bg is the obvious candidate and is the wrong
	// one -- it is a wash tuned to sit *behind unchanged text* on the canvas
	// (deliberately dim, 1.64:1 in Light), and a 2px tick with that contrast is
	// not there at all. Same amber family as Find_Match_Bg on purpose, since
	// the tick and the in-document highlight are one feature; the value differs
	// because the job does.
	Match_Mark,

	// --- Hearth's accent and state roles ---
	Accent_Hover, // a primary button under the pointer
	Accent_Pressed, // a primary button held down
	On_Accent, // text and icons ON an accent fill (a lit find chip, a primary button)
	// The accent as 12-13 px TEXT (matched letters, chips, link buttons): light's
	// Accent is 4.1:1 on a hovered row, below AA, so text takes this darker one.
	Accent_Text,
	Find_Match_Current, // the current find hit's fill (with a 1px Accent ring)
	On_Match_Current, // text on the current hit
	On_Selection, // text on a selection. Text_Primary: everything keeps its own color (theme_selection_keeps)
	Find_Match_Edge, // the line round every find hit: a pale fill alone does not show on a pale page
	Log_Error_Row, // the full-width tint behind an ERROR line in a log (batch 9 draws it)
	// The flat 3px offset rect under a floating surface. Stored WITH its
	// alpha (#rrggbbaa) and composited by the GPU.
	Lift,
	// The full-window dim behind a modal surface. Alpha, like Lift.
	Scrim,

	// --- syntax highlighting ---
	// Declared in batch 3 so batch 4's lexers could emit role names from their
	// first line instead of RGB literals needing migration right after landing.
	// That worked; what did not is that theme_dark kept the loud-magenta
	// "missing texture" placeholder these were given, through the entire batch 4
	// release -- every highlighted file rendered identically magenta in Dark in
	// v0.13.0. Both built-ins now hold real values and themetest fails if either
	// ever holds {1,0,1,1} again.
	Syn_Keyword,
	Syn_String,
	Syn_Number,
	Syn_Comment,
	Syn_Type,
	Syn_Punct,
	Syn_Json_Key,
	Syn_Xml_Tag,
	Syn_Xml_Attr,
	// --- the EXTENDED syntax roles ---
	// The three colors Obsidian's code palette has that no role above holds:
	// --code-function (function names, Prism function/builtin/attr-value),
	// --code-operator, and --code-important (regex, !important, a shebang).
	// Everything else Prism draws already has a role (highlight.odin's table).
	//
	// UNSET (alpha 0) in Dark and Light, and that is the switch: a theme that
	// leaves all three unset draws every token exactly as before 6du (the
	// legacy kind table in highlight.odin), so neither built-in moved a pixel; a
	// theme that sets any of them draws Prism's classes, and an unset one of the
	// three then draws as plain text. A file theme may set them (`syn_function
	// #rrggbb`); Dark and Light never will, because then function names and
	// operators in every C-family file would start changing color.
	Syn_Function,
	Syn_Operator,
	Syn_Important,
}

THEME_EXTENDED_ROLES :: bit_set[Color_Role]{.Syn_Function, .Syn_Operator, .Syn_Important}

// Does this theme draw Prism's token classes (6du)? Read per token on the row
// path: three loads and compares.
theme_extended :: #force_inline proc(t: ^Theme) -> bool {
	return t[.Syn_Function].a > 0 || t[.Syn_Operator].a > 0 || t[.Syn_Important].a > 0
}

Theme :: [Color_Role][4]f32

// This is NOT what forces theme_dark() to supply every role when one is
// added -- that guarantee is the language's: Odin rejects an incomplete
// keyed enumerated-array composite literal at compile time, so a role
// missing from the Theme{...} literal below is a compile error, not a
// silent zero (and #partial has no effect here -- it only applies to
// switch, never to composite literals). What this #assert actually guards
// is narrower: that Theme stays defined as [Color_Role][4]f32 two lines up
// rather than being hand-rolled to some fixed-size array that happens to
// match today's role count but silently decouples from the enum in a
// future refactor. Cheap to keep, but read it as guarding that decoupling,
// not as the reason adding a role can't be forgotten -- the same role
// command_table's [Command_Id]Command array plays for the command list.
#assert(len(Theme) == len(Color_Role))

// Read per visible row and per chrome element every frame: an array index on a
// global, never a lookup that can allocate or fail.
g_theme: Theme

// The document-canvas clear color. The plain-text, table, and markdown-preview
// paths draw no full-content background quad of their own (only the H_SCROLL
// margin strip, the split-mode right half, and the Settings/Font pages do) --
// so whatever render_frame clears the backbuffer to before drawing IS the
// canvas underneath the document text. This proc is the one place that answer
// comes from: render_frame calls it instead of holding its own copy, and
// themetest reads it too, so the two cannot independently drift the way
// main.odin:842's `gfx_begin_frame(gfx, 0.09, 0.11, 0.16)` once did -- a loose
// three-scalar literal that matched none of this batch's `{r, g, b, a}` greps
// and quietly left the canvas on Dark's old value after Light shipped, making
// Light's Text_Primary (#1E2430, near-black) draw on a near-black canvas.
doc_canvas_clear :: proc() -> [4]f32 {
	return g_theme[.Bg_Base]
}

// An sRGB hex color as a role value: 0xRRGGBB, opaque. The Hearth values are
// written in the spec's own hex so the two read side by side.
hx :: proc(v: u32) -> [4]f32 {
	return {f32((v >> 16) & 0xFF) / 255, f32((v >> 8) & 0xFF) / 255, f32(v & 0xFF) / 255, 1}
}

// 0xRRGGBBAA, for the two roles stored with alpha (Lift, Scrim).
hxa :: proc(v: u32) -> [4]f32 {
	return {f32((v >> 24) & 0xFF) / 255, f32((v >> 16) & 0xFF) / 255, f32((v >> 8) & 0xFF) / 255, f32(v & 0xFF) / 255}
}

// THE QUIET GRAY -- the UI design open question S1, kept as ONE constant per
// theme so the answer is a one-line change. Text_Muted (footer, shortcuts, hints,
// descriptions, line numbers) is this and nothing else. The default is the spec's
// AA gray: 6.8:1 / 6.2:1 on `editor` and >= 4.5 on frame, raised and hover. (Light was
// 5.4:1 until 2026-12-23: thin dark strokes on a white page look paler than the number.) The
// prototype's #8F877B / #959088 measure 3.4:1 on light `editor` and fail the AA
// lock; the contrast check in themetest fails if this goes back to them.
HEARTH_QUIET_LIGHT :: 0x5F584E
HEARTH_QUIET_DARK :: 0xA09B93

// v0.117.0's preview values, which the Md_* twins freeze. The
// literals are the v0.117.0 Dark / Light role values, unchanged to the last
// digit; themetest holds each twin against tools/theme-fixtures/*-v0117.theme.
@(private = "file")
V117_DARK_TEXT :: [4]f32{0.804, 0.765, 0.706, 1}
@(private = "file")
V117_DARK_PAGE :: [4]f32{0.133, 0.122, 0.110, 1}
@(private = "file")
V117_LIGHT_TEXT :: [4]f32{0.239, 0.216, 0.184, 1}
@(private = "file")
V117_LIGHT_PAGE :: [4]f32{0.980, 0.973, 0.953, 1}

// A done task's prose: md_mute's lerp, toward the page.
theme_mute :: proc(c, bg: [4]f32, k: f32) -> [4]f32 {
	return {c.r + k * (bg.r - c.r), c.g + k * (bg.g - c.g), c.b + k * (bg.b - c.b), c.a}
}

// Direction D "Hearth", dark. C's
// near-neutral dark, warmed: chroma stays under 0.02. Every text pair is
// computed and asserted by themetest's contrast check (WCAG AA 4.5:1 for text,
// 3:1 for Control_Border, the thumb and the caret).
//
// What did NOT change, on purpose: every Syn_* role, Link and Bookmark,
// and the preview's own roles (Md_*), which keep their v0.117.0 values so the
// rendered Markdown document does not move.
@(optimization_mode = "favor_size")
theme_dark :: proc() -> Theme {
	return Theme {
		.Bg_Base         = hx(0x1C1B1A), // editor: document, footer, preview page
		.Bg_Panel        = hx(0x201F1E), // frame: title bar, menu row, settings nav
		.Bg_Raised       = hx(0x2A2927), // raised: tabs, menus, palette, cards
		.Bg_Hover        = hx(0x302F2D),
		.Border_Subtle   = hx(0x33312F), // line: the one frame hairline, separators
		.Border_Strong   = hx(0x43413E), // line-2: floating surfaces, controls
		.Text_Muted      = hx(HEARTH_QUIET_DARK), // text-3, 6.2 on editor
		.Text_Dim        = hx(0x76726C), // DISABLED ONLY; 3.0 on raised
		.Text_Secondary  = hx(0xC3BEB6), // text-2, 9.3
		.Text_Primary    = hx(0xF1EEE9), // text, 14.9
		.Text_Bright     = hx(0xF1EEE9), // D has one strong text color
		.Bg_Sunk         = hx(0x242322),
		.Bg_Press        = hx(0x393735),
		.Segment_On      = hx(0x43413D),
		.Control_Border  = hx(0x807B74), // 3.5 on raised
		.Selection_Doc   = hx(0x6B4A36), // 2.1 on the page; what is on it keeps its color (theme_selection_keeps)
		.Selection_List  = hx(0x302F2D), // = hover: one fill for mouse and keyboard
		.Caret           = hx(0xE5946A),
		.Accent          = hx(0xE5946A), // Clay, dark
		.Accent_Wash     = hx(0x3A2A21),
		.Focus_Ring      = hx(0xE5946A),
		.Scrollbar_Thumb = hx(0x746B61), // unchanged; 3.1 on the new editor
		.Table_Zebra     = hx(0x211F1E),
		.Find_Match_Bg   = hx(0x665020), // text on it 6.6
		.Link            = {0.592, 0.765, 0.847, 1}, // #97C3D8, v0.117.0's
		.Warning         = hx(0xF5B73D), // 9.6; clear of the amber of numbers (WARN in a log)
		.Danger          = hx(0xF08A7E),
		.Success         = hx(0x9DC9A0),
		.Md_Heading      = {0.898, 0.710, 0.498, 1}, // #E5B57F  -- the preview's roles keep v0.117.0's values
		.Md_Code         = {0.592, 0.765, 0.847, 1}, // #97C3D8
		.Md_Code_Bg      = {0.165, 0.153, 0.137, 1}, // #2A2723
		.Md_Italic       = {0.769, 0.718, 0.624, 1}, // #C4B79F
		.Md_Quote        = {0.651, 0.608, 0.545, 1}, // #A69B8B
		.Md_Rule         = {0.227, 0.204, 0.180, 1}, // #3A342E
		.Md_Done         = theme_mute(V117_DARK_TEXT, V117_DARK_PAGE, MD_DONE_MUTE),
		.Md_Strike       = {0.616, 0.573, 0.518, 1}, // = Md_Muted
		.Md_Table_Head   = {0.169, 0.153, 0.141, 1}, // v0.117.0's Bg_Raised
		.Md_Table_Zebra  = {0.149, 0.137, 0.125, 1}, // v0.117.0's Table_Zebra
		.Md_Callout_Blue   = theme_rgb(53, 138, 254), // Obsidian Dark's, blue and red a little lighter: titles have 4.5
		.Md_Callout_Cyan   = theme_rgb(83, 223, 221),
		.Md_Callout_Green  = theme_rgb(68, 207, 110),
		.Md_Callout_Orange = theme_rgb(233, 151, 63),
		.Md_Callout_Red    = theme_rgb(252, 71, 77),
		.Md_Callout_Purple = theme_rgb(168, 130, 255),
		.Md_Callout_Gray   = theme_rgb(158, 158, 158),
		.Md_Link_Icon      = {0.616, 0.573, 0.518, 1}, // = Md_Muted
		.Md_Text         = V117_DARK_TEXT, // #CDC3B4
		.Md_Bold         = {0.949, 0.922, 0.878, 1}, // #F2EBE0
		.Md_Secondary    = {0.702, 0.659, 0.592, 1}, // #B3A897
		.Md_Muted        = {0.616, 0.573, 0.518, 1}, // #9D9284
		.Md_Accent       = {0.851, 0.608, 0.384, 1}, // #D99B62
		.Md_Accent_Wash  = {0.188, 0.157, 0.137, 1}, // #302823
		.Md_Mark         = {0.290, 0.220, 0.149, 1}, // #4A3826
		.Md_Border       = {0.196, 0.176, 0.157, 1}, // #322D28
		.Bookmark        = {0.592, 0.765, 0.847, 1}, // #97C3D8, v0.117.0's
		.Match_Mark      = hx(0xE5946A), // the accent, on the scrollbar track
		.Accent_Hover    = hx(0xEDA883),
		.Accent_Pressed  = hx(0xD8865C),
		.On_Accent       = hx(0x1C1B1A), // 7.2 on Accent
		.Accent_Text     = hx(0xE5946A),
		.Find_Match_Current = hx(0xC08A2E),
		.On_Match_Current = hx(0x1C1B1A), // 5.7
		.On_Selection    = hx(0xF1EEE9), // Text_Primary: what is selected keeps its colors
		.Find_Match_Edge = hx(0x96752C), // 4.0 on the page
		.Log_Error_Row   = hx(0x2B201D),
		// Owner decisions D06 and D07, 2026-12-13: stronger than
		// the spec's #00000047 / #00000080, which separated a surface from the
		// dark editor very little.
		.Lift            = hxa(0x0000008C),
		.Scrim           = hxa(0x000000B3),
		// Five hues, one job each, v0.117.0's values: tuned in
		// the project notes, and they measure at or above their old ratios on D's darker
		// page. Syn_Comment stays clear of Text_Muted (the gutter numbers sit
		// beside comments; themetest asserts the separation).
		.Syn_Keyword     = {0.820, 0.576, 0.820, 1}, // #D193D1  violet
		.Syn_String      = {0.404, 0.635, 0.635, 1}, // #67A2A2  teal
		.Syn_Number      = {0.894, 0.714, 0.490, 1}, // #E4B67D  amber
		.Syn_Comment     = {0.369, 0.561, 0.337, 1}, // #5E8F56  green, dim
		.Syn_Type        = {0.408, 0.529, 0.910, 1}, // #6887E8  blue
		.Syn_Punct       = hx(0x918A7E), // 5.0
		.Syn_Json_Key    = {0.937, 0.906, 0.859, 1}, // #EFE7DB  brightest
		.Syn_Xml_Tag     = {0.820, 0.576, 0.820, 1}, // #D193D1
		.Syn_Xml_Attr    = {0.894, 0.714, 0.490, 1}, // #E4B67D
		.Syn_Function    = {}, // unset: Dark draws the pre-6du classes (theme_extended)
		.Syn_Operator    = {},
		.Syn_Important   = {},
	}
}

// Direction D "Hearth", light. Same rules as theme_dark. Bg_Raised is LIGHTER
// than Bg_Base: "raised" means nearer the light in a light theme.
@(optimization_mode = "favor_size")
theme_light :: proc() -> Theme {
	return Theme {
		.Bg_Base         = hx(0xFCFBF8), // editor
		.Bg_Panel        = hx(0xF3F0EA), // frame
		.Bg_Raised       = hx(0xFFFFFF), // raised
		.Bg_Hover        = hx(0xECE7DE),
		.Border_Subtle   = hx(0xE5E0D6),
		.Border_Strong   = hx(0xD5CEC1),
		.Text_Muted      = hx(HEARTH_QUIET_LIGHT), // text-3, 6.8 on editor
		.Text_Dim        = hx(0x91897D), // DISABLED ONLY; 3.0 on the frame
		.Text_Secondary  = hx(0x484239), // 9.6
		.Text_Primary    = hx(0x2A2621), // 14.5
		.Text_Bright     = hx(0x2A2621),
		.Bg_Sunk         = hx(0xF1EDE6),
		.Bg_Press        = hx(0xE3DDD1),
		.Segment_On      = hx(0xFFFFFF),
		.Control_Border  = hx(0x8F877B), // 3.5 on raised
		.Selection_Doc   = hx(0xF5C7A3), // 1.5 on the page; what is on it keeps its color (theme_selection_keeps)
		.Selection_List  = hx(0xECE7DE), // = hover
		.Caret           = hx(0xB0542A),
		.Accent          = hx(0xB0542A), // Clay, light
		.Accent_Wash     = hx(0xF6E8DE),
		.Focus_Ring      = hx(0xB0542A),
		.Scrollbar_Thumb = hx(0x948D80), // unchanged; 3.1 on the new editor
		.Table_Zebra     = hx(0xF6F3EE),
		.Find_Match_Bg   = hx(0xF5D88A), // text on it 10.8
		.Link            = {0.122, 0.373, 0.471, 1}, // #1F5F78, v0.117.0's
		.Warning         = hx(0xAD4F00), // 5.2; orange, clear of the brown of numbers
		.Danger          = hx(0xB3261E),
		.Success         = hx(0x2F6B47),
		.Md_Heading      = {0.541, 0.329, 0.086, 1}, // #8A5416 -- the preview keeps v0.117.0's values
		.Md_Code         = {0.122, 0.373, 0.471, 1}, // #1F5F78
		.Md_Code_Bg      = {0.941, 0.929, 0.894, 1}, // #F0EDE4
		.Md_Italic       = {0.361, 0.322, 0.251, 1}, // #5C5240
		.Md_Quote        = {0.420, 0.380, 0.337, 1}, // #6B6156
		.Md_Rule         = {0.871, 0.847, 0.800, 1}, // #DED8CC
		.Md_Done         = theme_mute(V117_LIGHT_TEXT, V117_LIGHT_PAGE, MD_DONE_MUTE),
		.Md_Strike       = {0.420, 0.380, 0.337, 1}, // = Md_Muted
		.Md_Table_Head   = {1, 1, 1, 1}, // v0.117.0's Bg_Raised
		.Md_Table_Zebra  = {0.957, 0.945, 0.918, 1}, // v0.117.0's Table_Zebra
		.Md_Callout_Blue   = theme_rgb(0, 102, 217), // Obsidian Dark's hues, dark enough for a title on this page: 4.5
		.Md_Callout_Cyan   = theme_rgb(2, 119, 118),
		.Md_Callout_Green  = theme_rgb(0, 123, 53),
		.Md_Callout_Orange = theme_rgb(157, 91, 0),
		.Md_Callout_Red    = theme_rgb(209, 11, 41),
		.Md_Callout_Purple = theme_rgb(123, 83, 203),
		.Md_Callout_Gray   = theme_rgb(107, 107, 107),
		.Md_Link_Icon      = {0.420, 0.380, 0.337, 1}, // = Md_Muted
		.Md_Text         = V117_LIGHT_TEXT, // #3D372F
		.Md_Bold         = {0.173, 0.149, 0.125, 1}, // #2C2620
		.Md_Secondary    = {0.373, 0.341, 0.302, 1}, // #5F574D
		.Md_Muted        = {0.420, 0.380, 0.337, 1}, // #6B6156
		.Md_Accent       = {0.627, 0.353, 0.118, 1}, // #A05A1E
		.Md_Accent_Wash  = {0.949, 0.902, 0.847, 1}, // #F2E6D8
		.Md_Mark         = {0.941, 0.875, 0.745, 1}, // #F0DFBE
		.Md_Border       = {0.871, 0.847, 0.800, 1}, // #DED8CC
		.Bookmark        = {0.122, 0.373, 0.471, 1}, // #1F5F78, v0.117.0's
		.Match_Mark      = hx(0xB0542A),
		.Accent_Hover    = hx(0x97451F),
		.Accent_Pressed  = hx(0x823F1C),
		.On_Accent       = hx(0xFFFFFF), // 5.1 on Accent
		.Accent_Text     = hx(0x97451F), // 5.4 on hover, 5.5 on wash
		.Find_Match_Current = hx(0xE5A245),
		.On_Match_Current = hx(0x1C1B1A), // 7.9
		.On_Selection    = hx(0x2A2621), // Text_Primary: what is selected keeps its colors
		.Find_Match_Edge = hx(0xA87414), // 3.9 on the page
		.Log_Error_Row   = hx(0xFBEDE9),
		// Owner decisions D06 and D08, 2026-12-13: the spec's
		// #3C2C1C12 Lift was almost not visible, and its #3B2A1A33 Scrim hardly
		// separated the Settings sheet from the editor.
		.Lift            = hxa(0x3C2C1C2E),
		.Scrim           = hxa(0x30241845),
		.Syn_Keyword     = {0.494, 0.306, 0.494, 1}, // #7E4E7E  violet
		.Syn_String      = {0.231, 0.408, 0.408, 1}, // #3B6868  teal
		.Syn_Number      = {0.565, 0.416, 0.231, 1}, // #906A3B  amber
		.Syn_Comment     = {0.227, 0.325, 0.212, 1}, // #3A5336  green, dim
		.Syn_Type        = {0.275, 0.353, 0.600, 1}, // #465A99  blue
		.Syn_Punct       = {0.416, 0.388, 0.349, 1}, // #6A6359
		.Syn_Json_Key    = {0.173, 0.149, 0.125, 1}, // #2C2620  darkest
		.Syn_Xml_Tag     = {0.494, 0.306, 0.494, 1}, // #7E4E7E
		.Syn_Xml_Attr    = {0.565, 0.416, 0.231, 1}, // #906A3B
		.Syn_Function    = {}, // unset, as in Dark
		.Syn_Operator    = {},
		.Syn_Important   = {},
	}
}

// Is this theme light? Decides the derivations that differ by base and
// DWMWA_USE_IMMERSIVE_DARK_MODE. The page's luminance, not a name: a file
// theme on `base dark` that paints a white page is a light theme to the eye.
theme_is_light :: proc(t: ^Theme) -> bool {
	return theme_luminance(t[.Bg_Base]) > 0.5
}

// WCAG relative luminance of an sRGB color (alpha ignored).
@(optimization_mode = "favor_size")
theme_luminance :: #force_no_inline proc(c: [4]f32) -> f32 {
	lin :: #force_no_inline proc(v: f32) -> f32 {
		return v / 12.92 if v <= 0.04045 else math.pow((v + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * lin(c.r) + 0.7152 * lin(c.g) + 0.0722 * lin(c.b)
}

// WCAG contrast of two colors.
@(optimization_mode = "favor_size")
theme_contrast :: proc(a, b: [4]f32) -> f32 {
	x, y := theme_luminance(a), theme_luminance(b)
	return (max(x, y) + 0.05) / (min(x, y) + 0.05)
}

@(private = "file")
theme_mix :: proc(a, b: [4]f32, k: f32) -> [4]f32 {
	return {a.r + k * (b.r - a.r), a.g + k * (b.g - a.g), a.b + k * (b.b - a.b), 1}
}

// THE DERIVE RULE (the UI design "derived" column, the design, the design). A role in this
// table is computed from the roles in `from` WHEN A THEME FILE CHANGES ANY OF
// THEM and does not set the role itself; otherwise it keeps its base's value,
// which is what `base dark` inheritance means. So:
//   * a v0.117.0 file (every v0.117.0 export names all 56 old roles) gets every
//     new role derived from its own neutrals and accent -- D's surfaces in its
//     colors -- and every Md_* twin equal to its own text and accent, so its
//     preview draws exactly what v0.117.0 drew;
//   * `base dark` + `accent #00ff00` gets the accent family (hover, pressed,
//     on-accent, accent text, current hit) and the preview's accent in green,
//     and keeps D's dark everything else.
// The Obsidian themes run the whole table (theme_derive_all), because their
// values for D's new roles are functions of the neutrals they state.
//
// ORDER IS DEPENDENCY ORDER: a role derived here counts as changed for the rows
// below it (Accent_Text reads Accent_Hover, Md_Done reads Md_Text).
Theme_Derivation :: struct {
	role: Color_Role,
	from: bit_set[Color_Role],
}

THEME_DERIVATIONS := [?]Theme_Derivation {
	{.Bg_Sunk, {.Bg_Panel}},
	{.Bg_Press, {.Bg_Hover, .Text_Primary}},
	{.Segment_On, {.Bg_Raised, .Border_Strong, .Bg_Base}},
	{.Control_Border, {.Text_Muted, .Border_Strong}},
	{.Accent_Hover, {.Accent, .Text_Primary}},
	{.Accent_Pressed, {.Accent, .Text_Primary, .Bg_Base}},
	{.On_Accent, {.Accent, .Bg_Base}},
	{.Accent_Text, {.Accent, .Accent_Hover, .Bg_Base}},
	{.Find_Match_Current, {.Find_Match_Bg, .Accent}},
	// The three constants re-derive when a file repaints the page: a file
	// that changes only the accent keeps its base's lift and scrim.
	{.On_Match_Current, {.Bg_Base}},
	{.On_Selection, {.Selection_Doc, .Text_Primary}},
	{.Find_Match_Edge, {.Find_Match_Bg, .Bg_Base, .Text_Primary}},
	{.Log_Error_Row, {.Danger, .Bg_Base}},
	{.Lift, {.Bg_Base}},
	{.Scrim, {.Bg_Base}},
	{.Md_Text, {.Text_Primary}},
	{.Md_Bold, {.Text_Bright}},
	{.Md_Secondary, {.Text_Secondary}},
	{.Md_Muted, {.Text_Muted}},
	{.Md_Accent, {.Accent}},
	{.Md_Accent_Wash, {.Accent_Wash}},
	{.Md_Mark, {.Find_Match_Bg}},
	{.Md_Border, {.Border_Subtle}},
	{.Md_Done, {.Md_Text, .Bg_Base}},
	{.Md_Strike, {.Md_Muted}},
	{.Md_Link_Icon, {.Md_Muted}},
	{.Md_Table_Head, {.Bg_Raised}},
	{.Md_Table_Zebra, {.Table_Zebra}},
}

// The roles stored WITH an alpha below 1: composited over what they cover.
// Every other role is opaque; themetest holds both sides of that.
THEME_ALPHA_ROLES :: bit_set[Color_Role]{.Lift, .Scrim}

// The roles this file adds for Hearth (13 chrome + 8 preview twins).
THEME_HEARTH_ROLES :: bit_set[Color_Role] {
	.Bg_Sunk, .Bg_Press, .Segment_On, .Control_Border, .Accent_Hover, .Accent_Pressed, .On_Accent,
	.Accent_Text, .Find_Match_Current, .On_Match_Current, .On_Selection, .Find_Match_Edge, .Log_Error_Row, .Lift, .Scrim,
	.Md_Text, .Md_Bold, .Md_Secondary, .Md_Muted, .Md_Accent, .Md_Accent_Wash, .Md_Mark, .Md_Border,
}

// A color as it is drawn on a selection: its own where that can be read (4.5:1), else moved
// toward the text's color until it can. THE ONE PROCEDURE for the editor, the fields and
// Read view. With a fill too strong for colors it is On_Selection for everything.
//
// Asked for each selected token of each row, so the last answers are kept: a theme has some
// thirty colors, and an answer is good while the fill and the text color stay.
@(optimization_mode = "favor_size")
theme_on_selection :: proc(c: [4]f32) -> [4]f32 {
	if !theme_selection_keeps() {return g_theme[.On_Selection]}
	bg, to := g_theme[.Selection_Doc], g_theme[.On_Selection]
	Known :: struct {c, bg, to, out: [4]f32}
	@(static) known: [64]Known
	h := u32(c.r * 255) * 31 + u32(c.g * 255) * 17 + u32(c.b * 255) * 7
	k := &known[h % len(known)]
	if k.out.a > 0 && k.c == c && k.bg == bg && k.to == to {return k.out}
	out := c
	for i in 1 ..= 32 {
		if theme_contrast(out, bg) >= SELECTION_TEXT_MIN {break}
		out = theme_mix(c, to, f32(i) / 32)
		out.a = c.a
	}
	k^ = {c, bg, to, out}
	return out
}

SELECTION_TEXT_MIN :: 4.5

// Does the text on a selection keep its own colors? Yes when the theme's ordinary text can be
// read on the fill. No in high contrast, and in a theme file with a fill too strong for that:
// then all of it is On_Selection. (the owner chose from pictures, 2026-12-23: a fill that shows at
// once, and code that stays colored.)
theme_selection_keeps :: proc() -> bool {return g_theme[.On_Selection] == g_theme[.Text_Primary]}

// One derived role's value from the roles it reads.
@(optimization_mode = "favor_size")
theme_derive_role :: proc(t: ^Theme, r: Color_Role) {
	light := theme_is_light(t)
	#partial switch r {
	case .Bg_Sunk:
		t[r] = t[.Bg_Panel]
	case .Bg_Press:
		t[r] = theme_mix(t[.Bg_Hover], t[.Text_Primary], 0.06)
	case .Segment_On:
		t[r] = t[.Bg_Raised] if light else t[.Border_Strong]
	case .Control_Border:
		t[r] = theme_mix(t[.Text_Muted], t[.Border_Strong], 0.5)
	case .Accent_Hover:
		t[r] = theme_mix(t[.Accent], t[.Text_Primary], 0.15)
	case .Accent_Pressed:
		t[r] = theme_mix(t[.Accent], t[.Text_Primary], 0.25) if light else theme_mix(t[.Accent], t[.Bg_Base], 0.10)
	case .On_Accent:
		t[r] = {1, 1, 1, 1} if theme_luminance(t[.Accent]) < 0.4 else t[.Bg_Base]
	case .Accent_Text:
		t[r] = t[.Accent_Hover] if light else t[.Accent]
	case .Find_Match_Current:
		t[r] = theme_mix(t[.Find_Match_Bg], t[.Accent], 0.4)
	case .On_Match_Current:
		t[r] = hx(0x1C1B1A)
	case .On_Selection:
		// The theme's own text color where it can be read, else black or white.
		t[r] = t[.Text_Primary]
		if theme_contrast(t[r], t[.Selection_Doc]) < 4.5 {t[r] = {1, 1, 1, 1} if theme_luminance(t[.Selection_Doc]) < 0.18 else {0, 0, 0, 1}}
	case .Find_Match_Edge:
		// From the fill toward the text, as far as a line needs to show on the page.
		for k := f32(0); k <= 1; k += 0.05 {
			t[r] = theme_mix(t[.Find_Match_Bg], t[.Text_Primary], k)
			if theme_contrast(t[r], t[.Bg_Base]) >= 3 {break}
		}
	case .Log_Error_Row:
		t[r] = theme_mix(t[.Bg_Base], t[.Danger], 0.08)
	case .Lift:
		t[r] = hxa(0x00000018)
	case .Scrim:
		t[r] = hxa(0x00000066)
	case .Md_Text:
		t[r] = t[.Text_Primary]
	case .Md_Bold:
		t[r] = t[.Text_Bright]
	case .Md_Secondary:
		t[r] = t[.Text_Secondary]
	case .Md_Muted:
		t[r] = t[.Text_Muted]
	case .Md_Accent:
		t[r] = t[.Accent]
	case .Md_Accent_Wash:
		t[r] = t[.Accent_Wash]
	case .Md_Mark:
		t[r] = t[.Find_Match_Bg]
	case .Md_Border:
		t[r] = t[.Border_Subtle]
	case .Md_Done:
		t[r] = theme_mute(t[.Md_Text], t[.Bg_Base], MD_DONE_MUTE)
	case .Md_Strike, .Md_Link_Icon:
		t[r] = t[.Md_Muted]
	case .Md_Table_Head:
		t[r] = t[.Bg_Raised]
	case .Md_Table_Zebra:
		t[r] = t[.Table_Zebra]
	}
}

// Derive, in table order, every role in `roles` -- unconditionally. For a
// built-in that states its neutrals and leaves D's roles to them (Obsidian).
@(optimization_mode = "favor_size")
theme_derive_all :: proc(t: ^Theme, roles: bit_set[Color_Role]) {
	for d in THEME_DERIVATIONS {
		if d.role in roles {theme_derive_role(t, d.role)}
	}
}

// The file rule: `set` is what the file named (plus any roles the base pins,
// which are then never re-derived). Returns what was derived.
theme_derive_follow :: proc(t: ^Theme, set: bit_set[Color_Role]) -> (derived: bit_set[Color_Role]) {
	changed := set
	for d in THEME_DERIVATIONS {
		if d.role in set || d.from & changed == {} {continue}
		theme_derive_role(t, d.role)
		changed += {d.role}
		derived += {d.role}
	}
	return
}

// Obsidian's default dark theme (1.12.7), for the preview's color parity. Every value is
// one of Obsidian's own: read from the reference dumps where the reading view
// draws it (tools/obsidian-ref/ref/dark-r700/*.json, head.vars and computed
// styles), and from the isolated instance's app.css variables over CDP for the
// rest. A translucent Obsidian color is stored composited over the surface it
// sits on there, since a role is opaque. The project notes' table maps each role to
// its variable. Obsidian's palette fails some of the contrast rules Dark and
// Light are held to (themetest lists them): those are Obsidian's choices and
// are kept, not "fixed", because the point of this theme is to match. The callout colors are
// the exception (2026-12-24): a callout's title is drawn in them, on a fill of a tenth of
// the same color, and has 4.5 to 1 there. The hue is Obsidian's, the lightness is as near
// as that allows, and the value in brackets is Obsidian's (seencallouttest).
// So are the texts of the window itself (footer, placeholders, hints, shortcuts, "Saved"):
// 4.5 to 1 where they stand, 3 to 1 for what is switched off (seentexttest).
@(optimization_mode = "favor_size")
theme_obsidian_dark :: proc() -> Theme {
	h :: theme_rgb
	t := Theme {
		.Bg_Base         = h(30, 30, 30), // --background-primary
		.Bg_Panel        = h(38, 38, 38), // --background-secondary (titlebar, tab container)
		.Bg_Raised       = h(42, 42, 42), // --background-modifier-form-field
		.Bg_Hover        = h(53, 53, 53), // --background-modifier-hover (white 0.067) over --background-secondary
		.Border_Subtle   = h(54, 54, 54), // --background-modifier-border
		.Border_Strong   = h(85, 85, 85), // --background-modifier-border-focus
		.Text_Muted      = h(157, 157, 157), // --text-faint, 102 there; 4.5 on a highlighted row
		.Text_Dim        = h(115, 115, 115), // --color-base-40, 85 there (disabled only); 3.0 on raised
		.Text_Secondary  = h(179, 179, 179), // --text-muted
		.Text_Primary    = h(218, 218, 218), // --text-normal
		.Text_Bright     = h(218, 218, 218), // --text-normal (--bold-color inherits it; nothing is brighter)
		.Selection_Doc   = h(66, 50, 101), // --text-selection (accent 0.33) over --background-primary
		.Selection_List  = h(48, 43, 59), // --background-modifier-active-hover (accent 0.1) over --background-secondary
		.Caret           = h(218, 218, 218), // --caret-color
		.Accent          = h(138, 92, 245), // --interactive-accent (= --checkbox-color, --blockquote-border-color)
		.Accent_Wash     = h(41, 36, 52), // --background-modifier-active-hover over --background-primary
		.Focus_Ring      = h(138, 92, 245), // --interactive-accent
		.Scrollbar_Thumb = h(53, 53, 53), // --scrollbar-thumb-bg (white 0.1) over --background-primary
		.Table_Zebra     = h(36, 36, 36), // --background-primary-alt (the CSV grid keeps a band; see Md_Table_Zebra)
		.Find_Match_Bg   = h(120, 101, 18), // --text-highlight-bg (rgba(255,208,0,0.4)) over --background-primary
		.Link            = h(166, 138, 249), // --link-color (= --link-external-color)
		.Warning         = h(233, 151, 63), // --text-warning
		.Danger          = h(255, 83, 85), // --background-modifier-error
		.Success         = h(68, 207, 110), // --text-success
		.Md_Heading      = h(218, 218, 218), // --h1..h6-color are unset: headings inherit --text-normal
		.Md_Code         = h(218, 218, 218), // --code-normal
		.Md_Code_Bg      = h(36, 36, 36), // --code-background (inline code AND code blocks)
		.Md_Italic       = h(218, 218, 218), // --italic-color unset: inherits --text-normal
		.Md_Quote        = h(218, 218, 218), // blockquote text is --text-normal (ref dump)
		.Md_Rule         = h(54, 54, 54), // --hr-color (= --table-border-color)
		.Md_Done         = h(179, 179, 179), // --checklist-done-color
		.Md_Strike       = h(218, 218, 218), // del keeps --text-normal (ref dump)
		.Md_Table_Head   = h(30, 30, 30), // --table-header-background: transparent, i.e. the page
		.Md_Table_Zebra  = h(30, 30, 30), // --table-row-alt-background: transparent, i.e. the page
		.Md_Callout_Blue   = h(61, 142, 255), // --callout-info/note/todo, lighter (2, 122, 255)
		.Md_Callout_Cyan   = h(83, 223, 221), // --callout-summary/tip
		.Md_Callout_Green  = h(68, 207, 110), // --callout-success
		.Md_Callout_Orange = h(233, 151, 63), // --callout-question/warning
		.Md_Callout_Red    = h(255, 76, 80), // --callout-fail/error/bug, lighter (251, 70, 76)
		.Md_Callout_Purple = h(168, 130, 255), // --callout-example
		.Md_Callout_Gray   = h(158, 158, 158), // --callout-quote
		.Md_Link_Icon      = h(136, 136, 136), // the external-link SVG's #888 (links reference PNG)
		.Bookmark        = h(166, 138, 249), // --text-accent
		.Match_Mark      = h(233, 151, 63), // --color-orange
		.Syn_Keyword     = h(250, 153, 205), // --code-keyword
		.Syn_String      = h(68, 207, 110), // --code-string
		.Syn_Number      = h(168, 130, 255), // --code-value
		.Syn_Comment     = h(102, 102, 102), // --code-comment
		.Syn_Type        = h(224, 222, 113), // --code-function (Prism class-name)
		.Syn_Punct       = h(179, 179, 179), // --code-punctuation
		.Syn_Json_Key    = h(83, 223, 221), // --code-property
		.Syn_Xml_Tag     = h(251, 70, 76), // --code-tag
		.Syn_Xml_Attr    = h(68, 207, 110), // --code-string (Prism attr-name)
		.Syn_Function    = h(224, 222, 113), // --code-function
		.Syn_Operator    = h(251, 70, 76), // --code-operator
		.Syn_Important   = h(233, 151, 63), // --code-important
		.Bg_Sunk = {}, // derived: theme_derive_all
		.Bg_Press = {}, // derived: theme_derive_all
		.Segment_On = {}, // derived: theme_derive_all
		.Control_Border = {}, // derived: theme_derive_all
		.Accent_Hover = {}, // derived: theme_derive_all
		.Accent_Pressed = {}, // derived: theme_derive_all
		.On_Accent = {}, // derived: theme_derive_all
		.Accent_Text = {}, // derived: theme_derive_all
		.Find_Match_Current = {}, // derived: theme_derive_all
		.On_Match_Current = {}, // derived: theme_derive_all
		.On_Selection = {}, // derived
		.Find_Match_Edge = {}, // derived
		.Log_Error_Row = {}, // derived: theme_derive_all
		.Lift = {}, // derived: theme_derive_all
		.Scrim = {}, // derived: theme_derive_all
		.Md_Text = {}, // derived: theme_derive_all
		.Md_Bold = {}, // derived: theme_derive_all
		.Md_Secondary = {}, // derived: theme_derive_all
		.Md_Muted = {}, // derived: theme_derive_all
		.Md_Accent = {}, // derived: theme_derive_all
		.Md_Accent_Wash = {}, // derived: theme_derive_all
		.Md_Mark = {}, // derived: theme_derive_all
		.Md_Border = {}, // derived: theme_derive_all
	}
	// D's new roles from Obsidian's own neutrals and accent; the Md_* twins equal
	// the chrome roles this theme states unchanged, so its preview is unchanged
	// by construction.
	theme_derive_all(&t, THEME_HEARTH_ROLES)
	t[.Md_Muted] = h(102, 102, 102) // --text-faint: the page keeps Obsidian's
	t[.Accent_Text] = h(166, 139, 255) // the accent, light enough for text on every surface
	return t
}

// Obsidian's default light theme (1.12.7). Same sources and rules as
// theme_obsidian_dark, from ref/light-r700 and the theme-light variables.
@(optimization_mode = "favor_size")
theme_obsidian_light :: proc() -> Theme {
	h :: theme_rgb
	t := Theme {
		.Bg_Base         = h(255, 255, 255), // --background-primary
		.Bg_Panel        = h(246, 246, 246), // --background-secondary
		.Bg_Raised       = h(255, 255, 255), // --background-modifier-form-field
		.Bg_Hover        = h(230, 230, 230), // --background-modifier-hover (black 0.067) over --background-secondary
		.Border_Subtle   = h(224, 224, 224), // --background-modifier-border
		.Border_Strong   = h(189, 189, 189), // --background-modifier-border-focus
		.Text_Muted      = h(103, 103, 103), // --text-faint, 171 there; 4.5 on a highlighted row
		.Text_Dim        = h(142, 142, 142), // --color-base-40, 189 there (disabled only); 3.0 on the frame
		.Text_Secondary  = h(92, 92, 92), // --text-muted
		.Text_Primary    = h(34, 34, 34), // --text-normal
		.Text_Bright     = h(34, 34, 34), // --text-normal
		.Selection_Doc   = h(232, 222, 253), // --text-selection (accent 0.2) over --background-primary
		.Selection_List  = h(235, 231, 246), // --background-modifier-active-hover over --background-secondary
		.Caret           = h(34, 34, 34), // --caret-color
		.Accent          = h(152, 115, 247), // --interactive-accent
		.Accent_Wash     = h(243, 239, 254), // --background-modifier-active-hover over --background-primary
		.Focus_Ring      = h(152, 115, 247), // --interactive-accent
		.Scrollbar_Thumb = h(230, 230, 230), // --scrollbar-thumb-bg (black 0.1) over --background-primary
		.Table_Zebra     = h(250, 250, 250), // --background-primary-alt
		.Find_Match_Bg   = h(255, 236, 153), // --text-highlight-bg over --background-primary
		.Link            = h(138, 92, 245), // --link-color
		.Warning         = h(179, 87, 1), // --text-warning, darker (236, 117, 0)
		.Danger          = h(219, 30, 60), // --background-modifier-error, darker (233, 49, 71)
		.Success         = h(0, 137, 55), // --text-success, darker (8, 185, 78)
		.Md_Heading      = h(34, 34, 34), // inherits --text-normal
		.Md_Code         = h(34, 34, 34), // --code-normal
		.Md_Code_Bg      = h(250, 250, 250), // --code-background
		.Md_Italic       = h(34, 34, 34), // inherits --text-normal
		.Md_Quote        = h(34, 34, 34), // --text-normal
		.Md_Rule         = h(224, 224, 224), // --hr-color (= --table-border-color)
		.Md_Done         = h(92, 92, 92), // --checklist-done-color
		.Md_Strike       = h(34, 34, 34), // --text-normal
		.Md_Table_Head   = h(255, 255, 255), // transparent: the page
		.Md_Table_Zebra  = h(255, 255, 255), // transparent: the page
		.Md_Callout_Blue   = h(0, 105, 217), // --callout-info/note/todo, darker (8, 109, 221)
		.Md_Callout_Cyan   = h(0, 121, 119), // --callout-summary/tip, darker (0, 191, 188)
		.Md_Callout_Green  = h(0, 126, 50), // --callout-success, darker (8, 185, 78)
		.Md_Callout_Orange = h(173, 84, 0), // --callout-question/warning, darker (236, 117, 0)
		.Md_Callout_Red    = h(211, 14, 54), // --callout-fail/error/bug, darker (233, 49, 71)
		.Md_Callout_Purple = h(117, 78, 234), // --callout-example, darker (120, 82, 238)
		.Md_Callout_Gray   = h(109, 109, 109), // --callout-quote, darker (158, 158, 158)
		.Md_Link_Icon      = h(136, 136, 136), // the external-link SVG's #888 (links reference PNG)
		.Bookmark        = h(138, 92, 245), // --text-accent
		.Match_Mark      = h(236, 117, 0), // --color-orange
		.Syn_Keyword     = h(213, 57, 132), // --code-keyword
		.Syn_String      = h(8, 185, 78), // --code-string
		.Syn_Number      = h(120, 82, 238), // --code-value
		.Syn_Comment     = h(171, 171, 171), // --code-comment
		.Syn_Type        = h(224, 172, 0), // --code-function
		.Syn_Punct       = h(92, 92, 92), // --code-punctuation
		.Syn_Json_Key    = h(0, 191, 188), // --code-property
		.Syn_Xml_Tag     = h(233, 49, 71), // --code-tag
		.Syn_Xml_Attr    = h(8, 185, 78), // --code-string
		.Syn_Function    = h(224, 172, 0), // --code-function
		.Syn_Operator    = h(233, 49, 71), // --code-operator
		.Syn_Important   = h(236, 117, 0), // --code-important
		.Bg_Sunk = {}, // derived: theme_derive_all
		.Bg_Press = {}, // derived: theme_derive_all
		.Segment_On = {}, // derived: theme_derive_all
		.Control_Border = {}, // derived: theme_derive_all
		.Accent_Hover = {}, // derived: theme_derive_all
		.Accent_Pressed = {}, // derived: theme_derive_all
		.On_Accent = {}, // derived: theme_derive_all
		.Accent_Text = {}, // derived: theme_derive_all
		.Find_Match_Current = {}, // derived: theme_derive_all
		.On_Match_Current = {}, // derived: theme_derive_all
		.On_Selection = {}, // derived
		.Find_Match_Edge = {}, // derived
		.Log_Error_Row = {}, // derived: theme_derive_all
		.Lift = {}, // derived: theme_derive_all
		.Scrim = {}, // derived: theme_derive_all
		.Md_Text = {}, // derived: theme_derive_all
		.Md_Bold = {}, // derived: theme_derive_all
		.Md_Secondary = {}, // derived: theme_derive_all
		.Md_Muted = {}, // derived: theme_derive_all
		.Md_Accent = {}, // derived: theme_derive_all
		.Md_Accent_Wash = {}, // derived: theme_derive_all
		.Md_Mark = {}, // derived: theme_derive_all
		.Md_Border = {}, // derived: theme_derive_all
	}
	// D's new roles from Obsidian's own neutrals and accent; the Md_* twins equal
	// the chrome roles this theme states unchanged, so its preview is unchanged
	// by construction.
	theme_derive_all(&t, THEME_HEARTH_ROLES)
	t[.Md_Muted] = h(171, 171, 171) // --text-faint: the page keeps Obsidian's
	t[.Accent_Text] = h(115, 82, 193) // the accent, dark enough for text on every surface
	return t
}

// An 8-bit color as a role value. The Obsidian themes are written in Obsidian's
// own 8-bit values so the comparer (which reads rgb() back at 8 bits) sees them
// exactly; a 3-decimal float would round to a neighbor on some channels.
theme_rgb :: proc(r, g, b: int) -> [4]f32 {
	return {f32(r) / 255, f32(g) / 255, f32(b) / 255, 1}
}

// The compiled-in themes, by name: one table, so theme_resolve,
// theme_available_names, theme_active_file_path and theme_export_target cannot
// disagree about which names are built in -- they used to spell "Dark"/"Light"
// out four times. (Each used to carry the set of roles it derived; since Hearth
// every built-in states or derives its own roles inside its proc, and a FILE's
// derivations follow THEME_DERIVATIONS' rule whatever its base.)
Theme_Builtin :: struct {
	name, base_key: string,
	make:           proc() -> Theme,
	// Derived roles a file on this base never re-derives. Obsidian's preview
	// roles are Obsidian's own values, not functions of its text colors, so a
	// file that retunes text_primary on `base graphite-dark` keeps them (as it
	// did before Hearth). The twins are NOT pinned: the preview read the chrome
	// roles directly until batch 1, so a retuned text_primary always moved it.
	pinned:         bit_set[Color_Role],
}
THEME_OBSIDIAN_PINNED :: bit_set[Color_Role]{.Md_Done, .Md_Strike, .Md_Table_Head, .Md_Table_Zebra, .Md_Link_Icon}
THEME_BUILTINS := [4]Theme_Builtin {
	{"Dark", "dark", theme_dark, {}},
	{"Light", "light", theme_light, {}},
	{"Graphite Dark", "graphite-dark", theme_obsidian_dark, THEME_OBSIDIAN_PINNED},
	{"Graphite Light", "graphite-light", theme_obsidian_light, THEME_OBSIDIAN_PINNED},
}

// These two had the name of another program until v0.143.7. A settings file and a theme file
// from before keep working: the old name and the old base are read as the new ones.
@(optimization_mode = "favor_size")
theme_name_now :: proc(name: string) -> string {
	switch name {
	case "Obsidian Dark":
		return "Graphite Dark"
	case "Obsidian Light":
		return "Graphite Light"
	case "obsidian-dark":
		return "graphite-dark"
	case "obsidian-light":
		return "graphite-light"
	}
	return name
}

// The UI design 1.6: a reserved theme name that pairs the two built-ins with Windows'
// "app mode". Not Obsidian, not file themes. It resolves through theme_builtin, so
// every place that asks "is this a built-in, and which?" -- resolve, the file
// path, the export target and base, the Settings list's file filter -- answers
// for the theme on screen without a case of its own.
THEME_FOLLOW_WINDOWS :: "Follow Windows"

// Does Windows want light apps? The cached answer Follow Windows resolves with.
// ZERO (dark) unless main() read the registry (plat.system_apps_use_light) or the
// driver set it: a headless or driven instance never reads the machine's setting,
// so no test depends on it. Re-read only on WM_SETTINGCHANGE "ImmersiveColorSet".
g_system_light: bool

// The built-in a name stands for: Follow Windows is Light or Dark by g_system_light.
@(optimization_mode = "favor_size")
theme_follow_name :: #force_no_inline proc(name: string) -> string {
	if name != THEME_FOLLOW_WINDOWS {return name}
	return "Light" if g_system_light else "Dark"
}

@(optimization_mode = "favor_size")
theme_builtin :: #force_no_inline proc(name: string) -> (b: Theme_Builtin, ok: bool) {
	n := theme_follow_name(name)
	for x in THEME_BUILTINS {
		if x.name == n {return x, true}
	}
	return {}, false
}

// --- theme files ---
//
// %APPDATA%\Newtpad\themes\*.theme, one `role #rrggbb` per line, plus one
// optional `base dark`/`base light` line anywhere in the file (see
// theme_load_file). Deliberately the same key/value shape as settings.txt
// (see settings_load's comment): unknown keys/roles are ignored so an older
// build reading a newer file degrades instead of failing, and a malformed
// value leaves that field at whatever it already was -- here, the base
// built-in's value for that role, rather than the zero value, which is
// transparent black and would render as an invisible hole instead of an
// obvious error.
//
// Built-in themes ("Dark", "Light") are never loaded from a file -- they are
// theme_dark()/theme_light() directly. A name that isn't one of those two is
// looked up as themes_dir()/<name>.theme, overlaid onto whichever built-in
// the file's own `base` key names (see theme_resolve). Per-role color
// pickers are deliberately out of scope (the project rules principle 3, and the
// spec's "Out of scope" section) -- editing a .theme file by hand is the
// power-user path; the Settings row only ever picks a name.

// %APPDATA%\Newtpad\themes -- the path, with no side effects. Sibling of
// settings.txt and session.txt under the same session_dir(), so
// NEWTPAD_SESSION_DIR redirects this too and headless tests stay isolated
// from the real store.
//
// Deliberately does NOT create the directory: this is reachable from
// settings_load (theme_resolve -> themes_dir) at every startup, so a bare
// read of settings.txt was mkdir'ing a themes/ folder for every user who has
// never placed a custom theme -- harmless, but a read path with a write
// side effect nobody asked for. Both callers here are reads
// (plat.folder_entries in theme_available_names,
// plat.file_read_all via theme_load_file in theme_resolve) and both already
// degrade correctly when the directory doesn't exist. See themes_dir_ensure
// for the one place that genuinely needs the directory to be there.
@(optimization_mode = "favor_size")
themes_dir :: proc() -> (string, bool) {
	dir, ok := session_root()
	if !ok {
		return "", false
	}
	return fmt.tprintf("%s%cthemes", dir, '\\'), true
}

// themes_dir(), guaranteed to exist on disk. Call this only at the point
// that actually needs to WRITE a theme file there -- never from a read path
// (see themes_dir's comment for why that distinction matters).
@(optimization_mode = "favor_size")
themes_dir_ensure :: proc() -> (string, bool) {
	dir, ok := themes_dir()
	if !ok {
		return "", false
	}
	plat.dir_create(dir) // ignore "already exists"
	return dir, true
}

// Parses "#rrggbb" into a fully-opaque color. Anything else -- wrong
// length, a missing '#', non-hex digits -- is malformed; the caller keeps
// whatever value the role already had rather than accepting this result, so
// a typo'd digit can never produce transparent black.
@(private = "file")
theme_parse_hex :: proc(s: string) -> (col: [4]f32, ok: bool) {
	// "#rrggbbaa" too since Hearth batch 1: Lift and Scrim are
	// stored with their alpha. Any role may carry one; the seven-digit form is
	// opaque, exactly as before.
	if (len(s) != 7 && len(s) != 9) || s[0] != '#' {
		return {}, false
	}
	r, rok := strconv.parse_int(s[1:3], 16)
	g, gok := strconv.parse_int(s[3:5], 16)
	b, bok := strconv.parse_int(s[5:7], 16)
	a, aok := 255, true
	if len(s) == 9 {a, aok = strconv.parse_int(s[7:9], 16)}
	if !rok || !gok || !bok || !aok {
		return {}, false
	}
	return {f32(r) / 255, f32(g) / 255, f32(b) / 255, f32(a) / 255}, true
}

// The file key for every role, as a TOTAL array over Color_Role: Odin rejects
// an incomplete keyed enumerated-array composite literal at compile time, so a
// role added without a key is a compile error, not a role that silently cannot
// be set from a file. That is exactly what went wrong before -- the nine Syn_*
// roles were absent from the 25-case switch this replaces, so a theme file
// could not touch them, and Dark's placeholders could not be worked around by
// the very file mechanism meant to allow it.
//
// One array serves both directions: theme_key_from_role writes files
// (theme_export), theme_role_from_key reads them (theme_load_file). Two
// hand-maintained mappings would drift, and a drift here is silent.
//
// Keys are the lowercase enum name. "base" is deliberately not a key: it
// selects which built-in theme_load_file overlays onto, it is not a role, and
// it must never be counted or logged as an unrecognized one.
theme_role_keys := [Color_Role]string {
	.Bg_Base        = "bg_base",
	.Bg_Panel       = "bg_panel",
	.Bg_Raised      = "bg_raised",
	.Bg_Hover       = "bg_hover",
	.Border_Subtle  = "border_subtle",
	.Border_Strong  = "border_strong",
	.Text_Muted     = "text_muted",
	.Text_Dim       = "text_dim",
	.Text_Secondary = "text_secondary",
	.Text_Primary   = "text_primary",
	.Text_Bright    = "text_bright",
	.Bg_Sunk        = "bg_sunk",
	.Bg_Press       = "bg_press",
	.Segment_On     = "segment_on",
	.Control_Border = "control_border",
	.Selection_Doc  = "selection_doc",
	.Selection_List = "selection_list",
	.Caret          = "caret",
	.Accent         = "accent",
	.Accent_Wash    = "accent_wash",
	.Focus_Ring     = "focus_ring",
	.Scrollbar_Thumb = "scrollbar_thumb",
	.Table_Zebra    = "table_zebra",
	.Find_Match_Bg  = "find_match_bg",
	.Link           = "link",
	.Warning        = "warning",
	.Danger         = "danger",
	.Success        = "success",
	.Md_Heading     = "md_heading",
	.Md_Code        = "md_code",
	.Md_Code_Bg     = "md_code_bg",
	.Md_Italic      = "md_italic",
	.Md_Quote       = "md_quote",
	.Md_Rule        = "md_rule",
	.Md_Done        = "md_done",
	.Md_Strike      = "md_strike",
	.Md_Table_Head  = "md_table_head",
	.Md_Table_Zebra = "md_table_zebra",
	.Md_Callout_Blue = "md_callout_blue",
	.Md_Callout_Cyan = "md_callout_cyan",
	.Md_Callout_Green = "md_callout_green",
	.Md_Callout_Orange = "md_callout_orange",
	.Md_Callout_Red = "md_callout_red",
	.Md_Callout_Purple = "md_callout_purple",
	.Md_Callout_Gray = "md_callout_gray",
	.Md_Link_Icon    = "md_link_icon",
	.Md_Text        = "md_text",
	.Md_Bold        = "md_bold",
	.Md_Secondary   = "md_secondary",
	.Md_Muted       = "md_muted",
	.Md_Accent      = "md_accent",
	.Md_Accent_Wash = "md_accent_wash",
	.Md_Mark        = "md_mark",
	.Md_Border      = "md_border",
	.Bookmark       = "bookmark",
	.Match_Mark     = "match_mark",
	.Accent_Hover   = "accent_hover",
	.Accent_Pressed = "accent_pressed",
	.On_Accent      = "on_accent",
	.Accent_Text    = "accent_text",
	.Find_Match_Current = "find_match_current",
	.On_Match_Current = "on_match_current",
	.On_Selection   = "on_selection",
	.Find_Match_Edge = "find_match_edge",
	.Log_Error_Row  = "log_error_row",
	.Lift           = "lift",
	.Scrim          = "scrim",
	.Syn_Keyword    = "syn_keyword",
	.Syn_String     = "syn_string",
	.Syn_Number     = "syn_number",
	.Syn_Comment    = "syn_comment",
	.Syn_Type       = "syn_type",
	.Syn_Punct      = "syn_punct",
	.Syn_Json_Key   = "syn_json_key",
	.Syn_Xml_Tag    = "syn_xml_tag",
	.Syn_Xml_Attr   = "syn_xml_attr",
	.Syn_Function   = "syn_function",
	.Syn_Operator   = "syn_operator",
	.Syn_Important  = "syn_important",
}

// The file key for a role. Used by theme_export to write a file.
theme_key_from_role :: proc(role: Color_Role) -> string {
	return theme_role_keys[role]
}

// Role name -> Color_Role. An unrecognized name returns ok=false so the caller
// skips that line instead of failing the whole file -- the same "unknown key
// ignored" contract settings_load uses, which is what lets an older build read
// a newer file. A linear scan of the whole role list, run once per line at load
// time; the switch this replaces bought nothing measurable and cost the second
// mapping. (The count used to be written out here and was stale by six roles
// within two batches, which is why it no longer is.)
theme_role_from_key :: proc(key: string) -> (role: Color_Role, ok: bool) {
	for k, r in theme_role_keys {
		if k == key {
			return r, true
		}
	}
	// A theme file written before v0.142.0 says `md_callout_grey`: it still
	// loads (base/spelling.odin). theme_export writes the new key.
	if us, changed := base.us_spelling(key); changed {
		for k, r in theme_role_keys {
			if k == us {return r, true}
		}
	}
	return {}, false
}

// Hand-parsed `key value` lines, the same shape settings_load uses. Starts
// from a built-in -- Dark by default, or whichever one the file's own `base`
// line names -- and overlays only what the file supplies, so a file naming
// three roles is a valid theme: the other roles simply keep the base's
// value. Never returns a lower-quality result than that base -- an
// unreadable file, an unknown role, or a malformed color each just skip
// that one line rather than touching the rest.
//
// `base` exists because a fixed "always overlay Dark" base made a
// light-based custom theme inexpressible: a user on Light who picked a
// custom theme naming even one role got every *other* role reset to Dark's
// values -- backgrounds, text, all of it flipping dark, a much bigger
// surprise than "a partial file is valid" implies. Overlaying whichever
// built-in was active before the switch was considered and rejected too --
// that would make a custom theme's appearance depend on Dark/Light history
// instead of the file itself, which is worse (non-deterministic from the
// file's point of view). Letting the file declare its own base fixes both:
// the file alone determines the theme's appearance, independent of what was
// selected before, and a light-based custom theme finally becomes
// expressible.
//
// `base` is recognized anywhere in the file, not just the first line -- this
// format has no ordering rules (settings.txt doesn't either), so resolving
// it is a first pass over every line before any role overlay is applied,
// rather than a single-pass fold that would only see a `base` line if it
// happened to come first. An absent or unrecognized value (`base solarized`,
// a typo, no `base` line at all) falls back to Dark, the same "malformed
// input degrades, never fails" contract theme_parse_hex/theme_role_from_key
// already use.
theme_load_file :: proc(path: string, base: Theme) -> Theme {
	data, err := plat.file_read_all(path, context.temp_allocator)
	if !err {
		return base
	}
	lines := strings.split_lines(string(data), context.temp_allocator)

	// Pass 1: resolve the base built-in from a `base` line, wherever it
	// falls. Starts at Dark so an absent or unrecognized value already
	// lands on the required fallback without a separate branch.
	t := theme_dark()
	pinned: bit_set[Color_Role]
	for line in lines {
		parts := strings.split_n(strings.trim_space(line), " ", 2, context.temp_allocator)
		if len(parts) < 2 {continue}
		if strings.trim_space(parts[0]) != "base" {continue}
		// "dark", "light", "graphite-dark", "graphite-light", and the two old names of
		// those (theme_name_now). Anything else is
		// malformed: leave t at whatever a prior valid `base` line set it to, or
		// Dark if none has appeared yet -- never black, same fallback contract
		// every other malformed value here has.
		key := theme_name_now(strings.trim_space(parts[1]))
		for b in THEME_BUILTINS {
			if b.base_key == key {t, pinned = b.make(), b.pinned}
		}
	}
	set: bit_set[Color_Role]

	// Pass 2: overlay named roles onto the base resolved above. `base`
	// itself is skipped explicitly rather than falling through to
	// theme_role_from_key's unknown-role branch -- it is not a role, and
	// must never be mistaken for one (theme_role_from_key has no "base"
	// case, so this is also independently enforced there).
	for line in lines {
		parts := strings.split_n(strings.trim_space(line), " ", 2, context.temp_allocator)
		if len(parts) < 2 {continue}
		key := strings.trim_space(parts[0])
		if key == "base" {continue}
		role, rok := theme_role_from_key(key)
		if !rok {continue}
		col, cok := theme_parse_hex(strings.trim_space(parts[1]))
		if !cok {continue} // malformed color: role keeps base's value, never black
		t[role] = col
		set += {role}
	}
	// A derived role the file did not name follows the roles it derives from --
	// but only when the file changed one of them (THEME_DERIVATIONS' rule), so a
	// role the file never touched keeps its base's value. Retuning Text_Primary on
	// a Dark base still moves a done item's prose with it (Text_Primary ->
	// Md_Text -> Md_Done); a v0.117.0 export gets every Hearth role from its own
	// colors; `base dark` + one accent line keeps D's dark and recolors the
	// accent family.
	theme_derive_follow(&t, set + pinned)
	return t
}

// Names of every theme the Settings row can cycle to: the two built-ins
// first, then one entry per *.theme file under themes_dir() (its stem, the
// filename minus ".theme"). Directory-read order isn't guaranteed, so the
// tail may reorder between calls if files are added/removed -- only the two
// built-ins are stable. temp-allocated by default; pass a longer-lived
// allocator if the result must outlive the current frame/call.
@(optimization_mode = "favor_size")
theme_available_names :: proc(allocator := context.temp_allocator) -> []string {
	names := make([dynamic]string, allocator)
	append(&names, THEME_FOLLOW_WINDOWS) // the default for a new install comes first
	for b in THEME_BUILTINS {append(&names, b.name)}
	dir, ok := themes_dir()
	if !ok {
		return names[:]
	}
	infos, read := plat.folder_entries(dir, allocator)
	if !read {
		return names[:]
	}
	for info in infos {
		if !info.plain {continue}
		if !strings.has_suffix(info.name, ".theme") {continue}
		stem := strings.trim_suffix(info.name, ".theme")
		// A file named Dark.theme or Light.theme can never load -- theme_resolve
		// answers those two names from the compiled-in themes before it looks at
		// disk. Listing it would offer a Settings entry that silently does
		// nothing, and a duplicate of a name already in this list.
		if _, builtin := theme_builtin(stem); builtin {continue}
		append(&names, stem)
	}
	return names[:]
}

// Resolves a theme by name for both startup and the Settings row. "Dark"
// and "Light" are theme_dark()/theme_light() directly; anything else is
// looked up as themes_dir()/<name>.theme, overlaid onto whichever built-in
// the file's own `base` line names (theme_load_file), defaulting to Dark
// when the file has none. A name that resolves to nothing -- no themes dir,
// no such file, a stale settings.txt entry left over after the file was
// renamed or deleted -- falls back to Dark: theme_load_file already returns
// its `base` argument unchanged when the file can't be read, so this never
// needs a separate existence check.
@(optimization_mode = "favor_size")
theme_resolve :: proc(name: string) -> Theme {
	if g_high_contrast {return theme_high_contrast(g_hc_colors)}
	if b, ok := theme_builtin(name); ok {
		return b.make()
	}
	dir, ok := themes_dir()
	if !ok {
		return theme_dark()
	}
	path := fmt.tprintf("%s%c%s.theme", dir, '\\', name)
	return theme_load_file(path, theme_dark())
}

// The .theme file backing a theme name, or ok=false when there is none. The
// two built-ins are compiled in and have NO file -- theme_resolve returns
// theme_dark()/theme_light() without consulting disk -- so they are the early
// out here, and the reason "reload the theme file" needs an export step before
// it can mean anything.
theme_active_file_path :: proc(name: string) -> (path: string, ok: bool) {
	if _, builtin := theme_builtin(name); builtin {
		return "", false
	}
	dir, dok := themes_dir()
	if !dok {
		return "", false
	}
	return fmt.tprintf("%s%c%s.theme", dir, '\\', name), true
}

// The name to export the current theme AS. A built-in cannot be its own
// target: a file called Dark.theme is unreachable, because theme_resolve
// short-circuits on that name before looking at disk -- it would list in the
// Settings cycle and then change nothing when picked. A custom theme exports
// as itself, which combined with theme_export's no-overwrite rule means
// "export" on an already-exported theme is just "open it".
theme_export_target :: proc(name: string) -> string {
	if _, builtin := theme_builtin(name); builtin {
		// Follow Windows exports the theme on screen: "Light Custom" or "Dark Custom".
		return fmt.tprintf("%s Custom", theme_follow_name(name))
	}
	return name
}

// Convert one channel to its 8-bit file form. Rounds to nearest rather than
// truncating: the theme is f32 and the file is 8 bits per channel, so a trip
// through a file cannot be exact (0.10 * 255 = 25.5). Rounding reaches a fixed
// point after one trip; truncation drifts further on the first and can ratchet
// down across repeated exports. themetest asserts the fixed point.
@(private = "file")
theme_chan_hex :: proc(c: f32) -> int {
	v := int(c * 255 + 0.5)
	if v < 0 {v = 0}
	if v > 255 {v = 255}
	return v
}

// Write the current theme to themes_dir()/<target>.theme and return the target
// name and path. Writes every role, so the file is a complete, editable
// starting point rather than something the user must know the format to build.
//
// NEVER overwrites: on an existing target this succeeds and returns the path
// having written nothing. The file is the user's tuning work and the command
// calling this is reachable at any time; silently replacing it with the
// built-in's values would destroy exactly the thing this feature exists to
// let them make.
theme_export :: proc(from_name: string, t: Theme) -> (target: string, path: string, ok: bool) {
	target = theme_export_target(from_name)
	dir, dok := themes_dir_ensure()
	if !dok {
		return target, "", false
	}
	path = fmt.tprintf("%s%c%s.theme", dir, '\\', target)
	if ex, _ := plat.path_exists(path); ex {
		return target, path, true // never clobber the user's edits
	}

	// The built-in the file overlays: its own name's when it is one, else Dark --
	// an exported custom theme already holds every role, so its base only
	// decides what a deleted line falls back to.
	base_name := "dark"
	if b, ok := theme_builtin(from_name); ok {base_name = b.base_key}
	b := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&b, "# Newtpad theme -- %s\n", target)
	fmt.sbprint(&b, "#\n")
	fmt.sbprint(&b, "# Edit a color and save (Ctrl+S). The window updates immediately.\n")
	fmt.sbprint(&b, "# Each line is `role #rrggbb` (or #rrggbbaa). Lines starting with # are comments.\n")
	fmt.sbprint(&b, "# Delete a line to fall back to the base theme's value for that role.\n")
	fmt.sbprint(&b, "# An unknown role or a malformed color is skipped, never fatal.\n")
	fmt.sbprint(&b, "#\n")
	fmt.sbprintf(&b, "base %s\n\n", base_name)

	sections := []struct {
		title: string,
		first: Color_Role,
	}{{"neutrals", .Bg_Base}, {"accents", .Selection_Doc}, {"syntax", .Syn_Keyword}}
	si := 0
	for role in Color_Role {
		if si < len(sections) && role == sections[si].first {
			fmt.sbprintf(&b, "# --- %s ---\n", sections[si].title)
			si += 1
		}
		c := t[role]
		// An UNSET role (6du: the extended syntax roles in Dark and Light) is
		// written commented out: as `#000000` it would load as SET, switch the
		// exported theme to Prism's classes, and draw function names black.
		if c.a == 0 {
			fmt.sbprintf(&b, "# %s #rrggbb  (unset: set it to color these tokens)\n", theme_key_from_role(role))
			continue
		}
		fmt.sbprintf(
			&b,
			"%s #%02X%02X%02X",
			theme_key_from_role(role),
			theme_chan_hex(c.r),
			theme_chan_hex(c.g),
			theme_chan_hex(c.b),
		)
		// A translucent role (Lift, Scrim) keeps its alpha: #rrggbbaa.
		if c.a < 1 {fmt.sbprintf(&b, "%02X", theme_chan_hex(c.a))}
		fmt.sbprint(&b, "\n")
	}

	if !plat.file_write_atomic(path, transmute([]u8)strings.to_string(b)) {
		return target, path, false
	}
	return target, path, true
}

// Edit Current Theme: the one command that turns "themes are files" from a
// documented format nobody has a file for into a loop. Exports the active
// theme if it has no file yet, switches to it, and opens it as a tab -- so the
// editor becomes the editor of its own theme, and saving re-applies (see
// theme_reapply_if_active).
//
// Order matters on the failure path: settings.theme_name is updated only after
// the file exists, so a failed write leaves the app on the theme it was
// already using rather than pointing at a theme file that isn't there.
//
// No delete() before the clone below: settings_default leaves theme_name as
// the static literal "Dark" until settings.txt actually supplies a
// theme_name line (settings_load only clones then), so on a fresh install,
// or a settings.txt written before that key existed, this field can be a
// pointer into .rdata rather than heap memory -- freeing it would be
// HeapFree on read-only static memory. This leaks one short name string per
// theme switch -- the same leak the Settings theme cycle at
// settings.odin:353 already has, so the two sites are consistent rather
// than newly divergent.
@(optimization_mode = "favor_size")
theme_edit_current :: proc(app: ^App) -> bool {
	target, path, ok := theme_export(app.settings.theme_name, g_theme)
	if !ok {
		app_error(app, "Could not save the theme: the themes folder is not writable")
		return false
	}
	if app.settings.theme_name != target {
		app.settings.theme_name = strings.clone(target)
		g_theme = theme_resolve(target)
		settings_save(app.settings)
	}
	app_open_path(app, path)
	return true
}

// Re-resolve g_theme if `path` is the active theme's file. Called after a
// successful save and after the external-change watcher reloads a document, so
// editing the theme file inside Newtpad (or in another editor while it is open
// here) updates the window without a restart.
//
// The comparison is the whole procedure, and its two inputs come from different
// places: doc.path can arrive from the Save dialog, from argv, or from an
// Explorer drop, while the theme path is constructed from themes_dir(). Those
// can name the same file in different case and with different separators, so
// the compare normalizes both. A built-in theme has no file at all, which
// theme_active_file_path reports as ok=false -- without that early out, every
// save on Dark would fall through to a string compare against nothing.
@(optimization_mode = "favor_size")
theme_reapply_if_active :: proc(app: ^App, path: string) -> bool {
	theme_path, ok := theme_active_file_path(app.settings.theme_name)
	if !ok || path == "" {
		return false
	}
	norm :: proc(s: string) -> string {
		fwd, _ := strings.replace_all(s, "\\", "/", context.temp_allocator)
		return strings.to_lower(fwd, context.temp_allocator)
	}
	if norm(path) != norm(theme_path) {
		return false
	}
	g_theme = theme_resolve(app.settings.theme_name)
	return true
}

// The frame's half of Follow Windows, out of the main loop so
// follow_windows_test runs the exact code. On WM_SETTINGCHANGE "ImmersiveColorSet"
// (Window.theme_changed): re-read Windows' answer when `live` (never in a driven or
// headless instance), and re-resolve the theme if it follows Windows -- at once,
// with no restart. An explicit Dark, Light or file theme ignores the system.
theme_follow_system :: proc(app: ^App, w: ^plat.Window, live: bool) -> (rethemed: bool) {
	if !w.theme_changed {return false}
	w.theme_changed = false
	if live {g_system_light = plat.system_apps_use_light()}
	if app.settings.theme_name != THEME_FOLLOW_WINDOWS {return false}
	g_theme = theme_resolve(app.settings.theme_name)
	return true
}

// --- high contrast ---------------------------------------------
//
// With Windows' high contrast on, the chosen theme is set aside and one is built
// from the system colors: the user has already chosen them. ZERO (off) unless
// main() read the system (plat.system_high_contrast) or the driver set it, so no
// test depends on the machine's setting.
g_high_contrast: bool
g_hc_colors: plat.Sys_Colors

// Every role from the six system colors,.2's table. Roles the table does
// not name follow the nearest kind: a background (code, table head, wash) is
// Window, a text-like accent (callouts, the preview's accent) is WindowText.
theme_high_contrast :: proc(c: plat.Sys_Colors) -> (t: Theme) {
	for r in Color_Role {
		v := c.window_text
		#partial switch r {
		case .Bg_Base, .Bg_Panel, .Bg_Raised, .Bg_Sunk, .Segment_On, .Table_Zebra, .Accent_Wash, .Log_Error_Row, .Md_Code_Bg, .Md_Table_Head, .Md_Table_Zebra, .Md_Accent_Wash, .Md_Mark:
			v = c.window
		case .Text_Dim:
			v = c.gray_text
		case .Bg_Hover, .Bg_Press, .Selection_Doc, .Selection_List, .Accent, .Accent_Hover, .Accent_Pressed, .Find_Match_Bg, .Find_Match_Current, .Focus_Ring, .Caret, .Find_Match_Edge, .Match_Mark, .Bookmark:
			v = c.highlight
		case .On_Accent, .On_Match_Current, .On_Selection:
			v = c.highlight_text
		case .Link, .Accent_Text, .Md_Link_Icon:
			v = c.hotlight
		case .Lift, .Scrim:
			v = {}
		}
		t[r] = v
	}
	return
}

// The frame's half of high contrast, as theme_follow_system is Follow Windows':
// on Window.contrast_changed re-read the system when `live` (never driven or
// headless: there the driver's `high_contrast` request has already set the
// answer) and re-resolve the theme.
theme_contrast_sync :: proc(app: ^App, w: ^plat.Window, live: bool) -> (rethemed: bool) {
	if !w.contrast_changed {return false}
	w.contrast_changed = false
	if live {
		on, c := plat.system_high_contrast()
		if on == g_high_contrast && (!on || c == g_hc_colors) {return false}
		g_high_contrast, g_hc_colors = on, c
	}
	g_theme = theme_resolve(app.settings.theme_name)
	return true
}

// Windows 11's "Night sky" high-contrast colors: the driver's and hctest's.
HC_NIGHT_SKY :: plat.Sys_Colors {
	window         = {0, 0, 0, 1},
	window_text    = {1, 1, 1, 1},
	gray_text      = {0xA6 / 255.0, 0xA6 / 255.0, 0xA6 / 255.0, 1},
	highlight      = {0xD6 / 255.0, 0xB4 / 255.0, 0xFD / 255.0, 1},
	highlight_text = {0x2B / 255.0, 0x2B / 255.0, 0x2B / 255.0, 1},
	hotlight       = {0x75 / 255.0, 0xE9 / 255.0, 0xFC / 255.0, 1},
}

// Text on a hovered or selected row (Bg_Hover / Selection_List): as drawn, except
// in high contrast, where the row is COLOR_HIGHLIGHT and its text must be
// COLOR_HIGHLIGHTTEXT -- WindowText on Highlight can be 1.9:1.
@(optimization_mode = "favor_size")
on_hover :: #force_no_inline proc(hl: bool, c: [4]f32) -> [4]f32 {
	return g_theme[.On_Accent] if hl && g_high_contrast else c
}

// A floating surface's border: 1 px (a hairline), 2 in high contrast, where the
// Lift and the Scrim are gone and the border is all that separates it.
float_border :: proc() -> f32 {return hairline() * (2 if g_high_contrast else 1)}

// DWMWA_USE_IMMERSIVE_DARK_MODE follows the theme on screen: set when its base
// (the page's luminance) differs from what the frame was last given.
theme_frame_sync :: proc(w: ^plat.Window, dark_frame: ^bool) {
	if dk := !theme_is_light(&g_theme); dk != dark_frame^ {
		dark_frame^ = dk
		plat.window_set_dark_frame(w, dk)
	}
}