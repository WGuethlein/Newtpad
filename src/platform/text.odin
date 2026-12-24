// Layer: platform — glyph atlas + grayscale text pipeline (D3D11 + DirectWrite).
// Rasterizes glyphs via the hand-declared DirectWrite bindings (dwrite.odin) into
// a shared coverage atlas, caches them, and draws cached glyphs as instanced
// quads. Coverage is DirectWrite's antialiased ClearType 3x1 with the three
// subpixels averaged to grayscale (see glyph_get) — no color fringe, which is
// what read as "blur" once a glyph was magnified. COM stays in platform.
//
// Current scope (milestone): single font face, ASCII via GetGlyphIndices (a cmap
// lookup, NOT shaping). Shaping + font fallback (IDWriteTextAnalyzer) are the
// next milestone; keep the glyph-run construction fed by an explicit index list
// so shaping can replace the cmap path without reworking the raster/atlas.
// Atlas sizing: starts at ATLAS_START, doubles on demand to ATLAS_MAX, then
// recycles wholesale at a frame boundary (atlas_relieve / text_frame_begin).
// This comment used to say "grow-only for now; eviction is required before
// ship" — it outlived the an earlier change fix by seven months and, being a claim of
// ABSENCE, was never re-tested, so it propagated into the project notes, the project rules
// roadmap and the 2026-07-25 feature audit, which ranked it a ship blocker
// whose failure mode was "your text silently vanishes." Measured 2026-07-26
// (`newtpad atlastest`, `newtpad atlasgrowtest`): at 4096² the atlas holds
// 61,425 glyphs at 16px and 9,768 at 48px (300% DPI); growth 1024→4096 is
// observed against a real device and `atlas_full` does not latch. One screen
// of text is far fewer distinct glyphs than that, so exhaustion is not
// reachable by a real document. LRU/generational eviction was consequently
// dropped from batch 7.
package platform

import fmt "src:say"
import "core:math"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"
import d3d "vendor:directx/d3d11"
import win "core:sys/windows"
import chars "src:base"

// Starting atlas size. It grows on demand up to ATLAS_MAX and, once there,
// recycles — see atlas_relieve. A fixed 1024 was not enough: glyph area grows
// with the square of the pixel size, so a CJK document (thousands of distinct
// characters) overflows it at ordinary sizes, and each additional font style
// multiplies the working set again.
ATLAS_START :: 1024
ATLAS_MAX :: 4096
MAX_TEXT_INSTANCES :: 4096
MAX_FACES :: 8

// Which typeface a piece of text belongs to. The document's font is the user's
// choice; the chrome's is fixed, so choosing a document font cannot make the
// menus unreadable.
//
// .Body is the markdown preview's proportional face (the UI design: "Serif over
// sans, deliberately -- it is what separates 'document' from 'UI'"). It is a
// third chain rather than a mode on .Doc because the preview and the editor are
// on screen at the same time in split view, and because every cached glyph is
// keyed by its set (Glyph_Key.set), so sharing a chain would mean sharing the
// cell_cache and the atlas entries of a face with completely different metrics.
//
// STYLE IS A MEMBER, NOT A PARAMETER. Every heading row is drawn at weight 700,
// so the preview needs a real BOLD FACE rather than the synthetic
// hairline-offset double-draw (at a heading size that is a smear, not weight
// 700). Named Georgia Bold and the design's 1.85 S when this was written; C7 moved the
// body face to Segoe UI and the scale to Obsidian's 1.618, and the argument is
// unchanged -- it was never about which family. The
// two shapes considered were (a) a `style` parameter alongside every existing
// `set` parameter, making Text.chains two-dimensional, and (b) more members.
//
// (b), for a reason that is about call sites rather than taste: `set` appears in
// ten public signatures here (text_draw, text_draw_spans, text_cells,
// text_cell_width_at, text_bytes_for_cells, text_span_cells, text_char_width,
// text_vmetrics, text_advance, shape_run) and roughly a hundred call sites in
// src/program. A parallel `style` parameter would have to be threaded through
// every one of them, and every site that forgot would silently keep drawing
// regular text. As members, a caller asks for bold by naming .Body_Bold, the
// atlas key (Glyph_Key.set) already separates the faces, and nothing else moves.
//
// It also makes the NEXT face cheap, which was the deciding argument: Monaspace
// Neon is four members and four rows of FONT_SETS below, with no
// signature touched anywhere. The cost is that (role x style) is enumerated by
// hand -- which is why FONT_SETS is a single table and `fonttest` asserts its
// (base, style) pairs are unique, so a copy-pasted row cannot go unnoticed.
Font_Set :: enum u8 {
	UI,
	Doc,
	Body,
	Body_Bold,
	Body_Italic,
	Body_Bold_Italic,
	// The markdown preview's own faces, standalone like .UI/.Doc:
	// .Heading is the body family at its HEAVY bold, for h1-h3 (Obsidian asks for
	// 700/680/660, which Chromium resolves to Segoe UI Bold) now that .Body_Bold is
	// Segoe UI SEMIBOLD, Obsidian's 600 for <strong> and h4-h6. .Code is Cascadia
	// Mono, then Consolas -- Obsidian's --font-monospace on Windows -- independent of
	// the editor's font setting.
	Heading,
	Code,
	// The chrome's emphasis face: Segoe UI Variable Text at 600, or
	// Segoe UI Semibold where the variable font is absent (Windows 10). Appended,
	// not placed beside .UI, so no existing member's value -- which Glyph_Key.set
	// stores -- moves.
	UI_Semibold,
	// NOT A FONT. The reserved Glyph_Key.set under which the line icons live in the shared atlas: `index` is the icon's id and `px` its size,
	// so an icon at 16 px and at 20 px are two entries and a DPI change drops both
	// with every glyph (text_reset_atlas). Its chain stays empty for life; every
	// entry that indexes chains guards an empty one already (loaded_set).
	Icon,
}

// Whether `set` is drawn PROPORTIONALLY -- each glyph advancing by its own
// measured width -- rather than on the cell grid. The chrome since Hearth batch 2; the grid stays for the document (.Doc), whose caret, column
// selection and hit-test are O(1) arithmetic on one advance. The preview's faces
// are proportional too, but they are laid out by shape_spans and never walk here.
text_set_proportional :: proc(set: Font_Set) -> bool {
	return FONT_SETS[set].base == .UI
}

// Which regular set a member is a style of, and which style. The SINGLE table
// describing the (role, style) grid: text_load_faces loads exactly the rows it
// names, text_styled_set reads it back to answer "give me this face in bold",
// and find_family uses `base` to decide which family list a set draws from.
//
// A member whose base is itself and whose style is .Regular has no styled
// companions, which is deliberate for .UI and .Doc: those drive the cell grid,
// whose premise is one advance for every character, and a bold face's different
// advance would slide glyphs out from under the caret.
Font_Set_Def :: struct {
	base:  Font_Set, // the .Regular member of the same family
	style: Font_Style, // which style of it this member is
}

@(private)
FONT_SETS := [Font_Set]Font_Set_Def {
	.UI               = {.UI, .Regular},
	.Doc              = {.Doc, .Regular},
	.Body             = {.Body, .Regular},
	.Body_Bold        = {.Body, .Bold},
	.Body_Italic      = {.Body, .Italic},
	.Body_Bold_Italic = {.Body, .Bold_Italic},
	.Heading          = {.Heading, .Regular},
	.Code             = {.Code, .Regular},
	.UI_Semibold      = {.UI, .Bold},
	.Icon             = {.Icon, .Regular},
}

// The (base, style) of `set`. Exposed so a test can assert the table above is a
// bijection -- a duplicated row would otherwise make one member unreachable
// from text_styled_set and silently draw regular text where bold was asked for.
font_set_def :: proc(set: Font_Set) -> (base: Font_Set, style: Font_Style) {
	d := FONT_SETS[set]
	return d.base, d.style
}

// A primary face plus its per-codepoint fallbacks.
Face_Chain :: struct {
	faces:   [MAX_FACES]^IFontFace,
	units:   [MAX_FACES]f32, // designUnitsPerEm per face
	n:       int,
	char_em: f32, // primary 'x' advance as a fraction of em == one cell's width
	// Primary-face vertical metrics as fractions of em. The shaper's line box is
	// built from these (see text_vmetrics / shape_run in shape.odin) so that the
	// height a run reports and the height its glyphs occupy come from one place.
	ascent_em:   f32,
	descent_em:  f32,
	line_gap_em: f32,
	// The style whose FILE actually loaded, which is not always the style that
	// was asked for: a family with no italic file falls back to its regular one
	// (see font_style_file), and a chain that did so must not claim to be
	// italic. text_styled_set reads this rather than the request, so a caller
	// that asks for bold and gets regular finds out (text_has_style) and can
	// keep its synthetic emphasis instead of drawing regular text believing it
	// is bold.
	style:       Font_Style,
	// The family the primary face came from, as its table named it. Read by the
	// preview parity dump to compare against Chromium's resolved
	// platform font; nothing draws with it.
	family:      string,
}

// The family name of `set`'s primary face, or "" when the chain is empty.
text_set_family :: proc(t: ^Text, set: Font_Set) -> string {
	if t == nil || t.chains[set].n == 0 {return ""}
	return t.chains[set].family
}

Font_Style :: enum u8 {
	Regular,
	Bold,
	Italic,
	Bold_Italic,
}

// A selectable family, with the file for each style. Empty means the family has
// no such style and the regular file is used instead.
//
// A curated list of known code fonts, resolved by filename. It is no longer the
// ONLY source — fontscan.odin enumerates the system now — but it stays, and the
// division is worth stating because it is not "curated because enumeration is
// impossible" any more.
//
// WHAT THE CURATED TABLE IS FOR NOW: exact style files. An entry here names the
// bold, italic and bold-italic files by hand, which is what lets text_load_family
// load a real face instead of letting DirectWrite synthesize one — and synthetic
// emphasis changes the advance, which the editor's cell grid cannot take. A
// scanned family only knows what its files' name tables said, so where both
// describe a family, find_family prefers this one.
//
// THIS COMMENT USED TO ARGUE AGAINST ENUMERATION, on three grounds. Recorded
// with what happened to each, because two are answered and one was simply wrong:
//
//   - "costs over a second, on the main thread, before the first frame" —
//     answered by moving it OFF the main thread and starting it lazily, when a
//     font list is first shown. No frame waits for it. (settings.odin's
//     font_scan_kick.)
//   - "needs filtering, because monospaced by the font's own metrics includes
//     Marlett, Wingdings, AutoCAD shape fonts and CJK faces" — half right.
//     fontscan's probe excludes the symbol fonts by measurement rather than by
//     charset, and they fail it twice over (varying advances AND missing glyphs).
//     But CJK faces belong in the list: text_cell_width_at already returns width
//     2 for full-width cells, so the grid handles them, and excluding them would
//     have been the bug rather than the filter. AutoCAD's TrueType technical
//     fonts (ISOCT*, Monotxt) DO pass, and are offered — they genuinely are
//     monospaced text faces, however odd a choice.
//   - "avoids six COM interfaces and the localized-family-name problem" — the
//     COM count was the real objection and it was an undercount (eight). Avoided
//     entirely by reading the name table directly; see base/sfnt.odin. The
//     localized-name problem is answered by reading en-US ONLY, because the
//     chosen family is stored in settings.txt as a plain string.
Font_Family :: struct {
	name:                              string,
	regular, bold, italic, bolditalic: string,
	// Face index within the file, per slot above. Zero for every curated entry --
	// they all name single-font .ttf files. A SCANNED family may point into a .ttc
	// collection (simsun.ttc holds SimSun and NSimSun; msgothic.ttc holds three),
	// where the path alone does not say which font is meant. Offering such a family
	// without this loaded face 0 of the collection, which returns a face and errors
	// nothing -- you simply got a different font than the one you picked.
	idx: [4]u32,
}

FONT_FAMILIES := [?]Font_Family {
	{"Consolas", "consola.ttf", "consolab.ttf", "consolai.ttf", "consolaz.ttf", {}},
	{"Cascadia Mono", "CascadiaMono.ttf", "", "", "", {}},
	{"Cascadia Code", "CascadiaCode.ttf", "", "", "", {}},
	{"Courier New", "cour.ttf", "courbd.ttf", "couri.ttf", "courbi.ttf", {}},
	{"Lucida Console", "lucon.ttf", "", "", "", {}},
	{"Lucida Sans Typewriter", "LTYPE.TTF", "LTYPEB.TTF", "LTYPEO.TTF", "", {}},
	{"DejaVu Sans Mono", "DejaVuSansMono.ttf", "DejaVuSansMono-Bold.ttf", "DejaVuSansMono-Oblique.ttf", "", {}},
	{"JetBrains Mono", "JetBrainsMono-Regular.ttf", "JetBrainsMono-Bold.ttf", "JetBrainsMono-Italic.ttf", "", {}},
	{"Fira Code", "FiraCode-Regular.ttf", "FiraCode-Bold.ttf", "", "", {}},
	{"Source Code Pro", "SourceCodePro-Regular.ttf", "SourceCodePro-Bold.ttf", "SourceCodePro-It.ttf", "", {}},
	{"IBM Plex Mono", "IBMPlexMono-Regular.ttf", "IBMPlexMono-Bold.ttf", "IBMPlexMono-Italic.ttf", "", {}},
	{"Hack", "Hack-Regular.ttf", "Hack-Bold.ttf", "Hack-Italic.ttf", "", {}},
	{"Iosevka", "iosevka-regular.ttf", "iosevka-bold.ttf", "iosevka-italic.ttf", "", {}},
	{"Ubuntu Mono", "UbuntuMono-R.ttf", "UbuntuMono-B.ttf", "UbuntuMono-RI.ttf", "", {}},
}

// Proportional body faces for the markdown preview, in preference order.
//
// DELIBERATELY a separate table from FONT_FAMILIES rather than more rows in it:
// FONT_FAMILIES is the curated list of MONOSPACE families the font page offers
// (font_choices_refresh walks exactly that array), and a proportional serif in
// it would appear as a choice for the editor grid, where its varying advances
// would wreck column arithmetic. Same struct, same loader, different menu.
//
// SEGOE UI FIRST, AND THAT OVERRULES the design's SERIF. Decision C7
// (the project notes): the preview is measured against Obsidian, and
// Obsidian wins where it and the design conflict, with the design's serif named explicitly in
// scope. This is the largest single reason a screenshot of ours did not look
// like a screenshot of theirs.
//
// Not "a sans" chosen for being sans. Obsidian's --font-default is
// `ui-sans-serif, -apple-system, …, "Segoe UI", …`, and on Windows that
// resolves to Segoe UI -- so this is literally the face the owner's Obsidian is
// drawing the document he compared us against. His vault sets no font override
// (.obsidian/appearance.json names only a theme), so the default is what he saw.
//
// The serifs stay, in order, as the fallbacks: Settings > Preview font still
// offers them, and the design's argument for Georgia -- "on every Windows install" --
// is exactly why it remains the first fallback rather than being deleted.
// Newtpad embeds no fonts until batch 20, so everything here has to already be
// on the machine.
BODY_FAMILIES := [?]Font_Family {
	// Bold is SEMIBOLD (seguisb): Obsidian's --bold-weight is 600, which Chromium
	// draws with Segoe UI Semibold. The 700 file is the .Heading face (6dr).
	{"Segoe UI", "segoeui.ttf", "seguisb.ttf", "segoeuii.ttf", "seguisbi.ttf", {}},
	{"Georgia", "georgia.ttf", "georgiab.ttf", "georgiai.ttf", "georgiaz.ttf", {}},
	{"Constantia", "constan.ttf", "constanb.ttf", "constani.ttf", "constanz.ttf", {}},
	{"Times New Roman", "times.ttf", "timesbd.ttf", "timesi.ttf", "timesbi.ttf", {}},
}

// The Windows font directory. Read from the environment rather than hardcoded:
// %SystemRoot% is not C:\Windows on every machine (imaged corporate builds,
// multi-boot), and a wrong path meant no faces loaded at all and the app failed
// to start.
//
// Package-visible, not file-private: fontscan.odin walks the same directory, and
// a second copy of "where fonts live" is the thing this comment already explains
// the cost of getting wrong.
@(private)
fonts_dir :: proc(allocator := context.temp_allocator) -> string {
	root := env_text("SystemRoot")
	if root == "" {root = "C:\\Windows"}
	return strings.concatenate({root, "\\Fonts\\"}, allocator)
}

// The user's own font directory. "Install for me only" is the DEFAULT in the
// Windows font installer, and it puts nothing in %SystemRoot%\Fonts -- which is
// where most developer fonts actually land, since installing them does not
// require admin. A scan that looked only at the system directory would miss
// exactly the fonts the person who wanted enumeration went and installed.
fonts_dir_user :: proc(allocator := context.temp_allocator) -> string {
	local := env_text("LOCALAPPDATA")
	if local == "" {return ""}
	return strings.concatenate({local, "\\Microsoft\\Windows\\Fonts\\"}, allocator)
}

// Resolve a Font_Family's file reference to a path.
//
// The curated table names BARE FILENAMES ("consola.ttf") and always meant
// %SystemRoot%\Fonts. Enumerated families carry ABSOLUTE paths, because a
// per-user font is not in that directory at all. Both go through here, so the
// two kinds of entry coexist rather than the table having to be rewritten.
//
// "Absolute" is decided by a drive letter or a leading separator -- crude, and
// sufficient: every path on either side of this is machine-generated.
font_file_path :: proc(file: string, allocator := context.temp_allocator) -> string {
	if len(file) >= 2 && file[1] == ':' {return strings.clone(file, allocator)}
	if len(file) >= 1 && (file[0] == '\\' || file[0] == '/') {return strings.clone(file, allocator)}
	return strings.concatenate({fonts_dir(), file}, allocator)
}

font_family_available :: proc(f: Font_Family) -> bool {
	there, _ := path_exists(font_file_path(f.regular))
	return there
}

// Fallbacks appended after the chosen family, for codepoints it lacks.
@(private)
FALLBACK_FONTS := [?]struct {
	file: string,
	kind: FONT_FACE_TYPE,
	face: u32,
}{
	{"seguisym.ttf", .TRUETYPE, 0}, // symbols
	{"msyh.ttc", .OPENTYPE_COLLECTION, 0}, // CJK (Microsoft YaHei)
	{"malgun.ttf", .TRUETYPE, 0}, // Korean, which YaHei does not have
	{"Nirmala.ttc", .OPENTYPE_COLLECTION, 0}, // the scripts of India: the letters, not joined
	{"Nirmala.ttf", .TRUETYPE, 0}, // ...its file until Windows 11 24H2
	{"LeelawUI.ttf", .TRUETYPE, 0}, // Thai, Lao, Khmer
	{"segoeui.ttf", .TRUETYPE, 0}, // general Latin / misc
}

Glyph_Key :: struct {
	set:   u8, // which chain the face index belongs to
	face:  u8,
	index: u16,
	// The size in 1/64 px (glyph_key_px), not truncated to whole pixels. It was
	// u16(px), so two fractional sizes that truncated alike shared an entry, and
	// with it whichever advance and bitmap arrived first -- which is why the
	// preview rounded every size to an integer. Obsidian's heading sizes are not
	// integers (25.888 px for an h1), and the preview matches them since 6dr.
	px:    u32,
}

// A size as Glyph_Key stores it. Sizes closer than 1/64 px share an entry, which
// rasterizes and advances identically to within that.
glyph_key_px :: #force_inline proc(px: f32) -> u32 {return u32(max(px, 0) * 64 + 0.5)}

Glyph :: struct {
	uv_min, uv_max: [2]f32,
	w, h:           i32, // bitmap size, pixels
	left, top:      i32, // bearings from the pen's baseline origin (top is negative above baseline)
	advance:        f32, // pixels to advance the pen
}

Text_Instance :: struct {
	pos:    [2]f32,
	size:   [2]f32,
	color:  [4]f32,
	uv_min: [2]f32,
	uv_max: [2]f32,
}

Text :: struct {
	// The preferred .Body family (the Preview font setting, the design). Empty means
	// "no preference": text_load_body_face then walks BODY_FAMILIES in its
	// curated order exactly as it always has. Held here rather than passed to
	// text_load_body_face because text_load_faces is the single door every Text
	// goes through -- product and headless test alike -- and threading it as a
	// parameter would mean every caller of that door choosing a value.
	//
	// A NAME, not a path, for the same reason Settings.font_family is: paths
	// differ per machine. Not owned -- it points at the settings string, which
	// outlives any load.
	body_pref:  string,
	// The chrome family to ask the system collection for. Empty means
	// UI_FAMILY_VARIABLE. Exists so a test can request a family that is NOT
	// installed and watch the Segoe UI fallback take over -- which is the only way
	// to exercise Windows 10's path on a Windows 11 machine (the UI design marks
	// the lookup unverified there). Not a setting: the chrome face is not a choice.
	ui_pref:    string,
	// What the chrome chains resolved to, for the tests and the project notes record:
	// the family the .UI / .UI_Semibold primaries came from and whether it came
	// through the system collection (a named instance) or the fallback FILE.
	ui_family:  string,
	ui_variable: bool,
	// Per-glyph ADVANCES, keyed exactly like the atlas but holding only the
	// design-metric advance -- no raster. The proportional chrome measures every
	// label it lays out, often before it is drawn and sometimes when it never is
	// (a tab pushed into overflow), and glyph_get rasterizes on a miss. Same key,
	// same formula (advanceWidth * px / units) as Glyph.advance, so the width a
	// layout measured and the pen the draw advances are one number. Cleared with
	// the atlas (text_reset_atlas): a DPI or face change makes every entry wrong.
	adv_cache:  map[Glyph_Key]f32,
	// DirectWrite fonts: [0] primary, [1..] fallbacks
	factory:    ^IFactory,
	// Two independent face chains. The chrome must not change typeface when the
	// user picks a font for their text: menus, tabs and the status bar are the
	// application, not the document.
	chains:     [Font_Set]Face_Chain,
	// Bumped every time ANY chain is replaced. The identity of "which faces are
	// loaded right now", for a caller that caches geometry derived from glyph
	// advances -- read it through text_face_gen, never directly.
	//
	// A counter rather than a hash of the chains, and that is the opposite choice
	// from md_theme_gen deliberately. The theme global is assigned from a dozen
	// sites, so a counter there would need every one of them to remember to bump
	// it; `chains` is assigned from exactly ONE place, four lines below, which is
	// what makes a counter here a single producer rather than a promise. The
	// alternative -- hashing char_em and the primary face POINTER -- would be
	// identity by coincidence: a freed face's address is reusable, and two
	// monospace families can share an 'x' advance ratio.
	face_gen:   u64,
	cell_cache: [Font_Set]map[rune]u8, // codepoint -> cells; depends on char_em, so per chain
	// Tab-stop spacing. NOT per font set: a tab stop is a property of the text,
	// not of the typeface it happens to be drawn in, and the chrome and the
	// document disagreeing about it would put a tab in a tab title on a
	// different grid from the same tab in the document. Read it through
	// text_tab_width, never directly -- 0 means "never initialized" and hangs.
	tab_width:  int,

	// atlas + cache
	atlas:     ^d3d.ITexture2D,
	atlas_srv: ^d3d.IShaderResourceView,
	atlas_gen: u64, // bumped by every atlas texture made (text_atlas_gen)
	atlas_w:   i32, // current atlas dimensions (grows; see atlas_relieve)
	atlas_h:   i32,
	pack_x:    i32,
	pack_y:    i32,
	shelf_h:   i32,
	cache:     map[Glyph_Key]Glyph,
	// A glyph was dropped for want of space even after growing and recycling —
	// i.e. one screen of text genuinely does not fit. Surfaced to the user.
	atlas_full: bool,
	// Guards against recycling more than once per frame: if a single frame's
	// glyphs cannot all fit, clearing again mid-frame would evict the glyphs
	// drawn moments ago and thrash without ever making progress.
	relieved_this_frame: bool,
	// A pack failed while drawing, so relief is owed at the next frame boundary.
	// The atlas cannot be touched mid-string (see atlas_relieve), and asking for
	// it from inside the draw is how the atlas ended up never growing at all.
	want_relief:         bool,
	// True while text_draw is accumulating instances. The atlas must not move
	// under UVs that are already queued — see atlas_relieve.
	drawing:             bool,

	// pipeline
	vs:        ^d3d.IVertexShader,
	ps:        ^d3d.IPixelShader,
	layout:    ^d3d.IInputLayout,
	blend:     ^d3d.IBlendState,
	sampler:   ^d3d.ISamplerState,
	instances: ^d3d.IBuffer,
	constants: ^d3d.IBuffer,

	// Diagnostic capture of the glyph positions text_draw_spans would emit, so a
	// headless test can assert on placement without a device. Off unless armed;
	// costs one branch in the emit loop.
	probe: Text_Probe,
}

Text_Probe :: struct {
	armed: bool,
	n:     int,
	pos:   [256][2]f32,
	// The pre-snap position for the same glyph at the same index, i.e.
	// glyph_x + g.left / y + g.top before floor(v + 0.5) is applied. Recorded
	// so a test can check pos == floor(raw + 0.5) -- the actual relationship
	// -- rather than only that pos happens to be a whole number, which both
	// floor(v+0.5) and the buggy trunc(v+0.5) satisfy for every v.
	raw:   [256][2]f32,
}

text_probe_reset :: proc(t: ^Text) {t.probe.armed = true; t.probe.n = 0}
text_probe_positions :: proc(t: ^Text) -> [][2]f32 {return t.probe.pos[:t.probe.n]}
text_probe_raw :: proc(t: ^Text) -> [][2]f32 {return t.probe.raw[:t.probe.n]}

@(private)
TEXT_HLSL := `
cbuffer Constants : register(b0) {
	float2 screen_size;
	float2 _pad;
};
Texture2D    atlas : register(t0);
SamplerState samp  : register(s0);

struct VSIn {
	float2 ipos   : IPOS;
	float2 isize  : ISIZE;
	float4 icolor : ICOLOR;
	float2 iuvmin : IUVMIN;
	float2 iuvmax : IUVMAX;
	uint   vid    : SV_VertexID;
};
struct VSOut {
	float4 pos   : SV_POSITION;
	float4 color : COLOR;
	float2 uv    : TEXCOORD;
};
VSOut vs_main(VSIn i) {
	float2 c = float2(i.vid & 1, (i.vid >> 1) & 1);
	float2 px = i.ipos + c * i.isize;
	float2 ndc = float2(px.x / screen_size.x * 2.0 - 1.0,
	                    1.0 - px.y / screen_size.y * 2.0);
	VSOut o;
	o.pos = float4(ndc, 0.0, 1.0);
	o.color = i.icolor;
	o.uv = lerp(i.iuvmin, i.iuvmax, c);
	return o;
}

` +
// Grayscale antialiasing: a single coverage value per pixel, alpha-blended.
// This replaced ClearType's 3-channel subpixel coverage, whose color fringes
// read as soft/blurry when a glyph is magnified (viewport zoom). Grayscale has
// no fringe and stays crisp at any size — what most editors use for scaled text.
// sRGB -> linear. The render target is sRGB-TYPED, so whatever this shader
// returns is treated as linear light and encoded on write. Colors arrive
// authored in sRGB (a theme file says #CDC3B4), so they have to be decoded here
// or every opaque fill would land a stop too bright.
//
// The round trip is the identity for an opaque pixel -- decode, then the
// hardware encodes -- so solid quads and solid glyph interiors are byte for byte
// what they were. What changes is BLENDING, which now happens in linear light,
// which is the entire point.
`float3 srgb_to_linear(float3 c) {
	return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4);
}

` +
// DARK TEXT GETS ITS STROKES BACK. In linear light a pixel that a dark stroke covers by
// half is far lighter to the eye than half way, so dark text on a white page looks thin and
// pale, while light text on a dark page looks right (measured 2026-12-22: the darker
// quarter of the drawn pixels reached 5.7:1 in Light against 13.3:1 in Dark). So the
// coverage of a dark color goes up on a curve, as DirectWrite's own text contrast does it.
// Full and no coverage stay what they are, and so does every light color.
`float4 ps_main(VSOut i) : SV_Target {
	float cov = atlas.Sample(samp, i.uv).r;
	float3 c = srgb_to_linear(i.color.rgb);
	float y = dot(c, float3(0.2126, 0.7152, 0.0722));
	cov = pow(cov, lerp(0.6, 1.0, smoothstep(0.08, 0.30, y)));
	return float4(c, cov * i.color.a);
}
`

// Load the DirectWrite factory + font faces and compute the cell width. No D3D,
// so this can run headless (see the `celltest` mode). text_init calls it before
// building the GPU pipeline.
text_load_faces :: proc(t: ^Text) -> (ok: bool) {
	// The one place every Text -- product and headless test alike -- passes
	// through, so it is where the tab spacing gets its default. Settings
	// overwrite it later via text_set_tab_width; text_tab_width clamps anyway,
	// so this is for the field reading truthfully, not for safety.
	t.tab_width = TAB_WIDTH_DEFAULT
	// The document starts on Consolas until settings say otherwise. Loaded FIRST
	// because it is the floor: the chrome falls back to it when neither Segoe UI
	// face loads, and a machine with no Consolas has no starting point at all.
	if !text_load_family(t, "Consolas", .Regular, .Doc) {return false}
	// The chrome's typeface: fixed, proportional, not a setting.
	text_load_ui_faces(t)
	// The preview's code face. Consolas is already loaded above, so the fallback
	// cannot fail on a machine that started at all.
	if !text_load_family(t, "Cascadia Mono", .Regular, .Code) {text_load_family(t, "Consolas", .Regular, .Code)}
	// The preview's proportional face. Not fatal if it fails: text_load_body_face
	// degrades to the mono family rather than leaving .Body faceless, and a
	// missing serif must never stop the app from starting.
	text_load_body_face(t)
	return true
}

// Load the markdown preview's proportional body face — regular AND every styled
// member FONT_SETS gives it — and report which family won. `ok` is false when no
// proportional face could be loaded and the mono fallback was used instead: the
// preview then looks like the editor, which is a cosmetic loss, not a failure to
// start.
//
// The styled chains are loaded EAGERLY, all four, rather than on first use. Lazy
// loading would mean text_load_family running mid-layout, and text_load_family
// calls text_reset_atlas, which drops every cached glyph — including ones a
// text_draw in flight has already handed UVs to. The whole family is loaded from
// files that are already in the page cache next to the regular one. Measured
// (2026-07-29, three runs of `fonttest` with the styled loads on and off):
// text_load_faces is 0.80-0.88 ms with all six chains against 0.68-0.77 ms with
// three, i.e. ~0.13 ms for twelve extra DirectWrite faces. Nothing here is worth
// a lazy path's hazards.
//
// A family that ships no italic (or no bold) is not an error: text_load_family
// falls back to the regular file and records that it did, so text_has_style says
// no and the caller keeps its synthetic emphasis.
//
// Every Text — product and headless test alike — reaches this through
// text_load_faces, so there is one body face and one place it is chosen.
@(optimization_mode = "favor_size")
text_load_body_face :: proc(t: ^Text) -> (family: string, ok: bool) {
	// The styled members of .Body, driven off FONT_SETS rather than a second
	// hand-written list: adding .Body_Small_Caps one day must not need an edit
	// here as well as there.
	styles :: proc(t: ^Text, name: string) {
		for s in Font_Set {
			d := FONT_SETS[s]
			if d.base != .Body || d.style == .Regular {continue}
			text_load_family(t, name, d.style, s)
		}
		// The heading face: the family's bold, or for Segoe UI -- whose table row
		// names Semibold as its bold -- the real 700 file.
		fam, _ := find_family(name, .Body)
		if fam.name == "Segoe UI" {
			fam.bold = "segoeuib.ttf"
			// Chromium reports Windows' Semibold as its own legacy family; the parity
			// dump compares that name, and nothing draws with it.
			for b in ([]Font_Set{.Body_Bold, .Body_Bold_Italic}) {
				if t.chains[b].n > 0 && t.chains[b].style != .Regular {t.chains[b].family = "Segoe UI Semibold"}
			}
		}
		if !text_load_family_def(t, fam, .Bold, .Heading) {text_load_family_def(t, fam, .Regular, .Heading)}
	}
	// A named preference first (the Preview font setting, the design). Empty means "no
	// preference", which falls through to the curated order below -- so a fresh
	// install and a settings.txt written before this existed behave identically.
	// A name that is not installed also falls through rather than failing: a
	// settings file copied from another machine is the ordinary case here, the
	// same reasoning find_family already applies.
	if t.body_pref != "" {
		if text_load_family(t, t.body_pref, .Regular, .Body) {
			styles(t, t.body_pref)
			return t.body_pref, true
		}
	}
	for f in BODY_FAMILIES {
		if text_load_family(t, f.name, .Regular, .Body) {
			styles(t, f.name)
			return f.name, true
		}
	}
	// Nothing proportional is installed (or DirectWrite refused all of them).
	// text_load_family falls back to FONT_FAMILIES[0] for an unknown name, so
	// this is the mono face the editor already uses.
	if text_load_family(t, "", .Regular, .Body) {
		styles(t, FONT_FAMILIES[0].name)
		return FONT_FAMILIES[0].name, false
	}
	return "", false
}

// The curated family named `name`, for the chain it is destined for. Unknown
// names resolve to FONT_FAMILIES[0] with found=false: a settings file copied from
// another machine can name a font that is not here, and that must fall back
// rather than fail.
//
// BODY_FAMILIES is searched ONLY for the .Body family, and that asymmetry is
// deliberate.
// .UI and .Doc drive the cell grid, whose whole premise is one advance for every
// character; letting a settings.txt that says `font_family Georgia` actually
// load Georgia there would put proportional glyphs on a monospace grid. It has
// always fallen back to Consolas and it still does. The reverse direction is
// allowed, because the design asks for a "Preview font" setting offering the editor's
// face "for people who want the preview to match the source".
@(private = "file")
@(optimization_mode = "favor_size")
find_family :: proc(name: string, set: Font_Set) -> (fam: Font_Family, found: bool) {
	// FONT_SETS[set].base, not `set == .Body`: .Body_Bold and friends draw from
	// the same family list as .Body, and testing the member itself would send
	// them to FONT_FAMILIES, where "Georgia" is absent, so every styled body
	// chain would have silently loaded Consolas.
	if FONT_SETS[set].base == .Body {
		for f in BODY_FAMILIES {
			if f.name == name {return f, true}
		}
	}
	for f in FONT_FAMILIES {
		if f.name == name {return f, true}
	}
	// Then the system scan. Curated LAST-resort order is deliberate: a curated
	// entry names exact bold/italic files, and a scanned one only knows what the
	// name table said, so where both describe a family the curated one wins.
	for sf in g_scanned {
		if sf.name == name {
			return Font_Family{name = sf.name, regular = sf.regular, bold = sf.bold, italic = sf.italic, bolditalic = sf.bolditalic, idx = sf.idx}, true
		}
	}
	return FONT_FAMILIES[0], false
}

// Does this name resolve to a real family, curated or scanned?
//
// find_family returns FONT_FAMILIES[0] with found=false for an unknown name, and
// text_load_family then loads that fallback and returns TRUE -- correctly, since
// a face did load. So neither of those can tell a caller "the family you asked
// for exists". This can, and it is the only honest way to assert that a scanned
// family is reachable rather than silently becoming Consolas.
font_family_known :: proc(name: string, set := Font_Set.Doc) -> bool {
	_, found := find_family(name, set)
	return found
}

// The file `fam` ships for `style`, and the style that file ACTUALLY is.
//
// A style the family doesn't ship falls back rather than letting DirectWrite
// synthesize one: algorithmic bold/oblique changes the advance, and the editor's
// pen steps by a single cell width, so glyphs would bleed into the next column.
// Bold-italic degrades to bold before regular — a real weight with no slant is
// closer to what was asked for than neither.
//
// Pure, and exported, so `fonttest` can drive it with a Font_Family that ships
// no bold at all. That case is not otherwise reachable on a machine where every
// installed family happens to be complete, which is exactly when the "keep the
// caller's synthetic bold" path would go untested and rot.
font_style_file :: proc(fam: Font_Family, style: Font_Style) -> (file: string, got: Font_Style, index: u32) {
	file, got, index = fam.regular, .Regular, fam.idx[0]
	switch style {
	case .Bold:
		if fam.bold != "" {file, got, index = fam.bold, .Bold, fam.idx[1]}
	case .Italic:
		if fam.italic != "" {file, got, index = fam.italic, .Italic, fam.idx[2]}
	case .Bold_Italic:
		if fam.bolditalic != "" {
			file, got, index = fam.bolditalic, .Bold_Italic, fam.idx[3]
		} else if fam.bold != "" {
			file, got, index = fam.bold, .Bold, fam.idx[1]
		}
	case .Regular:
	}
	return
}

// The set that draws `set`'s family in `style` — the one thing a caller wanting
// bold body text asks. Returns the REGULAR set when no real face for that style
// is loaded, so a caller can compare the answer to what it asked for (or call
// text_has_style) and fall back to synthetic emphasis rather than quietly
// drawing regular text at weight 700's size.
//
// Requesting a style of a set that has no styled members (.UI, .Doc — the cell
// grid) always yields the set itself, which is what keeps the editor's synthetic
// bold working unchanged.
text_styled_set :: proc(t: ^Text, set: Font_Set, style: Font_Style) -> Font_Set {
	base := FONT_SETS[set].base
	if style == .Regular {return base}
	// Degradation order, most-wanted first. Regular is the caller's problem, not
	// a member to search for: it is `base`.
	want: [3]Font_Style
	n := 1
	want[0] = style
	if style == .Bold_Italic {
		want[1], want[2] = .Bold, .Italic
		n = 3
	}
	for k in 0 ..< n {
		for s in Font_Set {
			d := FONT_SETS[s]
			// d.style is the style this MEMBER is for; t.chains[s].style is the
			// style whose file actually loaded into it. Both must match, or a
			// family missing an italic file would hand back .Body_Italic holding
			// Georgia Regular.
			if d.base == base && d.style == want[k] && t.chains[s].n > 0 && t.chains[s].style == want[k] {
				return s
			}
		}
	}
	return base
}

// Whether a REAL face for `style` is loaded for `set`'s family, i.e. whether
// text_styled_set will give the caller something other than the regular face.
// The question markdown.odin has to answer before choosing between a real bold
// and its hairline double-draw.
text_has_style :: proc(t: ^Text, set: Font_Set, style: Font_Style) -> bool {
	base := FONT_SETS[set].base
	if style == .Regular {return t.chains[base].n > 0}
	return text_styled_set(t, set, style) != base
}

// The 'x' advance of a face as a fraction of em — one cell's width.
@(private = "file")
face_char_em :: proc(face: ^IFontFace, units: f32) -> f32 {
	cp := u32('x')
	gi: u16
	face->GetGlyphIndices(&cp, 1, &gi)
	gm: GLYPH_METRICS
	idx := gi
	face->GetDesignGlyphMetrics(&idx, 1, &gm, win.BOOL(false))
	return f32(gm.advanceWidth) / units
}

@(private = "file")
@(optimization_mode = "favor_size")
add_face :: proc(t: ^Text, c: ^Face_Chain, file_name: string, kind: FONT_FACE_TYPE, index: u32) -> bool {
	if c.n >= MAX_FACES {return false}
	path := font_file_path(file_name)
	// The container kind comes from the EXTENSION, not the caller. Every caller
	// passed .TRUETYPE, which is right for a .ttf and wrong for a .ttc --
	// CreateFontFace refuses a collection asked for as a single font, so a scanned
	// family living in one could not load at all.
	container := kind
	if len(path) > 4 {
		switch path[len(path) - 4:] {
			case ".ttc", ".TTC":
				container = .OPENTYPE_COLLECTION
			case ".otf", ".OTF":
				container = .CFF
		}
	}
	// NOT wide_path: a font file lives under %SystemRoot%\Fonts and is always far
	// short of MAX_PATH, and DirectWrite's CreateFontFileReference is not one of
	// the APIs \\?\ is documented to work with.
	wpath := win.utf8_to_wstring(path, context.temp_allocator)
	file: ^IFontFile
	if hr := t.factory->CreateFontFileReference(wpath, nil, &file); !win.SUCCEEDED(hr) {
		return false // not present on this machine
	}
	face: ^IFontFace
	if hr := t.factory->CreateFontFace(container, 1, &file, index, .NONE, &face); !win.SUCCEEDED(hr) {
		file->Release()
		return false
	}
	file->Release() // the face keeps its own reference
	fm: FONT_METRICS
	face->GetMetrics(&fm)
	c.faces[c.n] = face
	c.units[c.n] = f32(fm.designUnitsPerEm)
	c.n += 1
	return true
}

// Load `family` in `style` as the primary face, then the fallback chain.
// Returns false and leaves the previous faces in place if the family cannot be
// loaded, so a missing font never leaves the app with nothing to draw with.
text_load_family :: proc(t: ^Text, family: string, style: Font_Style, set := Font_Set.Doc) -> bool {
	if t.factory == nil {
		if hr := DWriteCreateFactory(.SHARED, &IID_IFactory, &t.factory); !win.SUCCEEDED(hr) {
			fmt.eprintfln("DWriteCreateFactory failed: 0x%X", u32(hr))
			return false
		}
	}

	chosen, _ := find_family(family, set)
	return text_load_family_def(t, chosen, style, set)
}

// text_load_family with the family already resolved -- for the preview's own
// faces (.Heading, .Code), which name families that are not in the Settings
// lists and must not be offered there.
@(optimization_mode = "favor_size")
text_load_family_def :: proc(t: ^Text, chosen: Font_Family, style: Font_Style, set: Font_Set) -> bool {
	if t.factory == nil {
		if hr := DWriteCreateFactory(.SHARED, &IID_IFactory, &t.factory); !win.SUCCEEDED(hr) {
			fmt.eprintfln("DWriteCreateFactory failed: 0x%X", u32(hr))
			return false
		}
	}
	file, got, fidx := font_style_file(chosen, style)

	// Build into a scratch chain so a failure can't strand us faceless.
	fresh: Face_Chain
	if !add_face(t, &fresh, file, .TRUETYPE, fidx) {
		if file == chosen.regular || !add_face(t, &fresh, chosen.regular, .TRUETYPE, chosen.idx[0]) {
			for i in 0 ..< fresh.n {fresh.faces[i]->Release()}
			return false
		}
		// The styled file named by the family is not actually on this machine.
		// The chain is regular now, and must say so.
		got = .Regular
	}
	fresh.style = got
	fresh.family = chosen.name
	chain_adopt(t, &fresh, set)
	return true
}

// Finish a chain whose primary face is in place -- the fallbacks, the 'x' advance,
// the vertical metrics -- and make it `set`'s. Split out of text_load_family_def
// so the chrome's system-collection faces (text_load_ui_faces) become a chain by
// exactly the same steps as every file-loaded one.
@(private = "file")
chain_adopt :: proc(t: ^Text, fresh: ^Face_Chain, set: Font_Set) {
	for fdef in FALLBACK_FONTS {
		add_face(t, fresh, fdef.file, fdef.kind, fdef.face)
	}
	fresh.char_em = face_char_em(fresh.faces[0], fresh.units[0])
	// Vertical metrics of the primary face, in em. Read here rather than at every
	// shape_run so the line box cannot be built from one face's ascent while the
	// glyphs come from another's.
	fm: FONT_METRICS
	fresh.faces[0]->GetMetrics(&fm)
	fresh.ascent_em = f32(fm.ascent) / fresh.units[0]
	fresh.descent_em = f32(fm.descent) / fresh.units[0]
	fresh.line_gap_em = f32(fm.lineGap) / fresh.units[0]

	// Release the faces we are replacing, then adopt the new ones.
	old := &t.chains[set]
	for i in 0 ..< old.n {
		if old.faces[i] != nil {old.faces[i]->Release()}
	}
	t.chains[set] = fresh^
	// The ONE place a chain is replaced, so the ONE place face_gen is bumped.
	t.face_gen += 1
	// Every cached glyph and cell width belongs to the old face.
	text_reset_atlas(t)
}

// The chrome family. Windows 11 ships it; Windows 10 does not.
UI_FAMILY_VARIABLE :: "Segoe UI Variable Text"
// Its named fallback, by FILE like every other family here: Segoe UI and Segoe
// UI Semibold, on every Windows since Vista.
UI_FAMILY_FALLBACK :: Font_Family{"Segoe UI", "segoeui.ttf", "seguisb.ttf", "segoeuii.ttf", "seguisbi.ttf", {}}

// One named instance of `family` at `weight` from the system collection, or nil.
//
// The variable font is ONE file (SegUIVar.ttf) holding every optical size and
// weight; loading it by file gives its default instance, which is neither "Text"
// nor a chosen weight. DirectWrite's system collection exposes each named
// instance as a font of a WWS family ("Segoe UI Variable Text" at 400, 600...),
// and a face created from that font carries the instance's axis values.
//
// STRICT about what came back: GetFirstMatchingFont returns the NEAREST font, and
// on a family with no 600 it hands back the 400 with a simulated bold. That is not
// the face the spec asks for, and synthetic emphasis changes the advance after it
// was measured -- so a near match is a miss, and the caller takes the fallback.
@(private = "file")
system_face :: proc(t: ^Text, family: string, weight: u32) -> ^IFontFace {
	if t.factory == nil {return nil}
	coll: ^IFontCollection
	if hr := t.factory->GetSystemFontCollection(&coll, win.BOOL(false)); !win.SUCCEEDED(hr) || coll == nil {return nil}
	defer coll->Release()
	idx: u32
	exists: win.BOOL
	if hr := coll->FindFamilyName(win.utf8_to_wstring(family, context.temp_allocator), &idx, &exists); !win.SUCCEEDED(hr) || !bool(exists) {
		return nil
	}
	fam: ^IFontFamily
	if hr := coll->GetFontFamily(idx, &fam); !win.SUCCEEDED(hr) || fam == nil {return nil}
	defer fam->Release()
	font: ^IFont
	// stretch 5 = NORMAL, style 0 = NORMAL.
	if hr := fam->GetFirstMatchingFont(weight, 5, 0, &font); !win.SUCCEEDED(hr) || font == nil {return nil}
	defer font->Release()
	if font->GetWeight() != weight || font->GetSimulations() != .NONE {return nil}
	face: ^IFontFace
	if hr := font->CreateFontFace(&face); !win.SUCCEEDED(hr) || face == nil {return nil}
	return face
}

// Load the chrome's two chains, .UI (400) and .UI_Semibold (600).
//
// Segoe UI Variable Text through the system collection first; Segoe UI / Segoe UI
// Semibold by file when the collection has no such family (Windows 10) or no
// exact instance; Consolas -- the .Doc floor text_load_faces loaded first -- when
// even that fails, so the chrome is never faceless. `ui_pref` replaces the family
// asked for, which is how a test forces the Windows 10 path on Windows 11.
//
// The two chains resolve TOGETHER: a regular from the variable font beside a
// semibold from Segoe UI would draw one label in two families' metrics.
text_load_ui_faces :: proc(t: ^Text) -> (family: string, variable: bool) {
	if t.factory == nil {
		if hr := DWriteCreateFactory(.SHARED, &IID_IFactory, &t.factory); !win.SUCCEEDED(hr) {return}
	}
	want := t.ui_pref if t.ui_pref != "" else UI_FAMILY_VARIABLE
	f400 := system_face(t, want, 400)
	f600 := system_face(t, want, 600) if f400 != nil else nil
	if f400 != nil && f600 != nil {
		for pair in ([2]struct {
				face: ^IFontFace,
				set:  Font_Set,
				st:   Font_Style,
			}{{f400, .UI, .Regular}, {f600, .UI_Semibold, .Bold}}) {
			fresh: Face_Chain
			fm: FONT_METRICS
			pair.face->GetMetrics(&fm)
			fresh.faces[0] = pair.face
			fresh.units[0] = f32(fm.designUnitsPerEm)
			fresh.n = 1
			fresh.style = pair.st
			fresh.family = want
			chain_adopt(t, &fresh, pair.set)
		}
		t.ui_family, t.ui_variable = want, true
		return want, true
	}
	if f400 != nil {f400->Release()}
	if f600 != nil {f600->Release()}
	fb := UI_FAMILY_FALLBACK
	if text_load_family_def(t, fb, .Regular, .UI) {
		if !text_load_family_def(t, fb, .Bold, .UI_Semibold) {text_load_family_def(t, fb, .Regular, .UI_Semibold)}
		t.ui_family, t.ui_variable = fb.name, false
		return fb.name, false
	}
	// No Segoe UI at all. The editor's face, so the app still starts and reads.
	text_load_family(t, "Consolas", .Regular, .UI)
	text_load_family(t, "Consolas", .Regular, .UI_Semibold)
	t.ui_family, t.ui_variable = "Consolas", false
	return "Consolas", false
}

// What the chrome face resolved to (see text_load_ui_faces).
text_ui_face :: proc(t: ^Text) -> (family: string, variable: bool) {return t.ui_family, t.ui_variable}

// The design-metric advance of glyph `gi` of `set`'s face `face` at `px`, from
// adv_cache. The ONE number the proportional chrome measures with and the
// proportional walk advances by. Works with no device (it never rasterizes).
@(private)
advance_get :: proc(t: ^Text, set: Font_Set, face: int, gi: u16, px: f32) -> f32 {
	key := Glyph_Key{u8(set), u8(face), gi, glyph_key_px(px)}
	if a, ok := t.adv_cache[key]; ok {return a}
	c := &t.chains[set]
	if c.n == 0 || face >= c.n {return 0}
	gm: GLYPH_METRICS
	idx := gi
	c.faces[face]->GetDesignGlyphMetrics(&idx, 1, &gm, win.BOOL(false))
	a := f32(gm.advanceWidth) * px / c.units[face]
	t.adv_cache[key] = a
	return a
}

// The pen advance of rune `r` in a proportional set: zero for combining marks and
// control characters (is_zero_width, the grid's own table), the tab-stop spacing
// in spaces for a tab, else the glyph's advance.
@(private)
prop_advance :: proc(t: ^Text, r: rune, px: f32, set: Font_Set) -> f32 {
	if r == '\t' {return f32(text_tab_width(t)) * prop_advance(t, ' ', px, set)}
	if is_zero_width(r) {return 0}
	if is_figure(r) {return fig_width(t, px, set)}
	fset, face, gi := rune_face(t, r, set)
	return advance_get(t, fset, face, gi, px)
}

// TABULAR FIGURES, emulated. The UI design assumed Segoe UI's default figures are
// tabular ("Ln 9 -> Ln 10 does not shift the row") and said to request `tnum` if
// a face proved otherwise. Segoe UI Variable Text's are PROPORTIONAL -- measured
// in Hearth batch 2: '1' is narrower than '0' -- and `tnum` is a GSUB feature,
// which needs the text analyzer this walk does not use. So a digit (and U+2007
// FIGURE SPACE, which is defined as one) advances by the widest digit's advance,
// with its glyph centered in that width (fig_offset): what a tnum glyph is, give
// or take its designer's sidebearings. Every chrome number holds still as it
// counts, and the status bar's figure-space slots hold their width.
@(private)
is_figure :: #force_inline proc(r: rune) -> bool {return (r >= '0' && r <= '9') || r == 0x2007}

@(private)
fig_width :: proc(t: ^Text, px: f32, set: Font_Set) -> f32 {
	w := f32(0)
	for d in '0' ..= '9' {
		fset, face, gi := rune_face(t, d, set)
		w = max(w, advance_get(t, fset, face, gi, px))
	}
	return w
}

// How far right of the pen a figure's glyph is drawn: centered in fig_width.
@(private)
fig_offset :: proc(t: ^Text, r: rune, px: f32, set: Font_Set) -> f32 {
	if r == 0x2007 {return 0}
	fset, face, gi := rune_face(t, r, set)
	return (fig_width(t, px, set) - advance_get(t, fset, face, gi, px)) * 0.5
}

// The width of `s` drawn proportionally at `px` in `set`: the sum of the advances
// text_walk_glyphs steps by, in the same order, so a label measured here and the
// same label drawn end at the same x. No rounding along the way (the UI design:
// "glyphs inside a run keep fractional advances"); the caller rounds the run's
// ORIGIN, not its width.
text_measure :: proc(t: ^Text, s: string, px: f32, set := Font_Set.UI) -> f32 {
	if t == nil {return 0}
	w := f32(0)
	it := chars.char_iter(s)
	for r in chars.char_next(&it) {w += prop_advance(t, r, px, set)}
	return w
}

// The pen x at every rune boundary of `s`, relative to its start: out[0] = 0 and
// out[k] is the x after the k-th rune, so a string of n runes has n + 1 stops.
// Returns how many were written (at most len(out)). THE source for a caret, a
// selection and a click inside a chrome text field (the UI design "glyph
// x-stops"), and the same walk text_measure sums, so the last stop is the width.
text_x_stops :: proc(t: ^Text, s: string, px: f32, set: Font_Set, out: []f32) -> int {
	if len(out) == 0 {return 0}
	out[0] = 0
	n := 1
	x := f32(0)
	it := chars.char_iter(s)
	for r in chars.char_next(&it) {
		if n >= len(out) {break}
		x += prop_advance(t, r, px, set)
		out[n] = x
		n += 1
	}
	return n
}

// Which faces are loaded, as one number. Changes whenever any chain is replaced.
//
// For callers that cache LAID-OUT geometry rather than glyphs. text_reset_atlas
// drops the rasterized bitmaps, which is enough for anything that re-measures
// every frame -- but a cache of shaped positions, wrap points and block heights
// keeps the previous family's advances while the atlas fills with the new
// family's ink. That is a Settings > Font change in the markdown preview, where
// inline code and fenced blocks draw on the .Doc chain: see md_metrics.
text_face_gen :: proc(t: ^Text) -> u64 {return t.face_gen if t != nil else 0}

text_init :: proc(gfx: ^Gfx) -> (t: Text, ok: bool) {
	if !text_load_faces(&t) {
		return
	}
	if !text_device_init(gfx, &t, ATLAS_START) {
		return
	}
	return t, true
}

// Release every DEVICE object the text pipeline holds -- the atlas and its view,
// shaders, layout, blend, sampler, buffers -- and nothing else: the DirectWrite
// faces, the metrics and every cache of advances and cells are not device objects
// and survive a lost device (gfx_recover). Idempotent. Returns how many it released.
text_device_release :: proc(t: ^Text) -> (n: int) {
	rel :: proc(p: ^^$T, n: ^int) {
		if p^ != nil {
			p^->Release()
			p^ = nil
			n^ += 1
		}
	}
	rel(&t.atlas_srv, &n)
	rel(&t.atlas, &n)
	rel(&t.vs, &n)
	rel(&t.ps, &n)
	rel(&t.layout, &n)
	rel(&t.blend, &n)
	rel(&t.sampler, &n)
	rel(&t.instances, &n)
	rel(&t.constants, &n)
	return
}

// The device objects again, on a new device, at the size the atlas had (it
// had grown for a reason). The glyph cache held UVs into the old atlas, so it
// is emptied: every glyph is rasterized again on demand.
@(optimization_mode = "favor_size")
text_device_restore :: proc(gfx: ^Gfx, t: ^Text) -> bool {
	dim := t.atlas_w if t.atlas_w > 0 else ATLAS_START
	clear(&t.cache) // atlas_create resets the packer
	t.atlas_full = false
	t.drawing, t.want_relief, t.relieved_this_frame = false, false, false
	return text_device_init(gfx, t, dim)
}

when NEWTPAD_TESTS {
	// Fill the whole atlas with half coverage (devicelosttest). A texture made
	// with no data holds whatever memory it got: on the RTX 4090 here a new
	// atlas came back holding the old one's glyphs, so a recovery that kept the
	// glyph cache's stale UVs drew the right frame by luck. Poisoned, a stale UV
	// draws a gray box; every glyph rasterized after this overwrites its own rect.
	text_test_poison_atlas :: proc(gfx: ^Gfx, t: ^Text) {
		n := int(t.atlas_w) * int(t.atlas_h) * 4
		buf := make([]u8, n, context.temp_allocator)
		for i in 0 ..< n {buf[i] = 0x80}
		gfx.ctx->UpdateSubresource((^d3d.IResource)(t.atlas), 0, nil, raw_data(buf), u32(t.atlas_w * 4), 0)
	}
}

// The atlas generation: bumped by every atlas texture made. A test reads it to
// see that a recovery made a new one.
text_atlas_gen :: proc(t: ^Text) -> u64 {return t.atlas_gen}

@(private = "file")
text_device_init :: proc(gfx: ^Gfx, t: ^Text, atlas_dim: i32) -> bool {
	ok := text_device_init_inner(gfx, t, atlas_dim)
	if !ok {text_device_release(t)} // nothing half-made survives a failure
	return ok
}

@(private = "file")
text_device_init_inner :: proc(gfx: ^Gfx, t: ^Text, atlas_dim: i32) -> bool {
	// --- atlas texture + SRV ---
	if !atlas_create(gfx, t, atlas_dim) {
		return false
	}

	// --- shaders + input layout ---
	vs_blob, vs_ok := compile_shader(TEXT_HLSL, "vs_main", "vs_5_0")
	if !vs_ok {
		return false
	}
	defer vs_blob->Release()
	ps_blob, ps_ok := compile_shader(TEXT_HLSL, "ps_main", "ps_5_0")
	if !ps_ok {
		return false
	}
	defer ps_blob->Release()

	if hr := gfx.device->CreateVertexShader(vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), nil, &t.vs); !win.SUCCEEDED(hr) {
		return false
	}
	if hr := gfx.device->CreatePixelShader(ps_blob->GetBufferPointer(), ps_blob->GetBufferSize(), nil, &t.ps); !win.SUCCEEDED(hr) {
		return false
	}

	layout := [?]d3d.INPUT_ELEMENT_DESC {
		{"IPOS", 0, .R32G32_FLOAT, 0, 0, .INSTANCE_DATA, 1},
		{"ISIZE", 0, .R32G32_FLOAT, 0, 8, .INSTANCE_DATA, 1},
		{"ICOLOR", 0, .R32G32B32A32_FLOAT, 0, 16, .INSTANCE_DATA, 1},
		{"IUVMIN", 0, .R32G32_FLOAT, 0, 32, .INSTANCE_DATA, 1},
		{"IUVMAX", 0, .R32G32_FLOAT, 0, 40, .INSTANCE_DATA, 1},
	}
	if hr := gfx.device->CreateInputLayout(raw_data(layout[:]), u32(len(layout)), vs_blob->GetBufferPointer(), vs_blob->GetBufferSize(), &t.layout); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateInputLayout(text) failed: 0x%X", u32(hr))
		return false
	}

	// --- straight alpha blend for grayscale glyphs: final = text*cov + dst*(1-cov) ---
	blend_desc: d3d.BLEND_DESC
	rt := &blend_desc.RenderTarget[0]
	rt.BlendEnable = win.BOOL(true)
	rt.SrcBlend = .SRC_ALPHA
	rt.DestBlend = .INV_SRC_ALPHA
	rt.BlendOp = .ADD
	rt.SrcBlendAlpha = .ONE
	rt.DestBlendAlpha = .INV_SRC_ALPHA
	rt.BlendOpAlpha = .ADD
	rt.RenderTargetWriteMask = 0x0F
	if hr := gfx.device->CreateBlendState(&blend_desc, &t.blend); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateBlendState failed: 0x%X", u32(hr))
		return false
	}

	// --- point sampler (glyphs blit 1:1; clamp) ---
	samp_desc := d3d.SAMPLER_DESC {
		Filter   = .MIN_MAG_MIP_POINT,
		AddressU = .CLAMP,
		AddressV = .CLAMP,
		AddressW = .CLAMP,
		MaxLOD   = 3.402823466e+38,
	}
	if hr := gfx.device->CreateSamplerState(&samp_desc, &t.sampler); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateSamplerState failed: 0x%X", u32(hr))
		return false
	}

	// --- instance + constant buffers ---
	inst_desc := d3d.BUFFER_DESC {
		ByteWidth      = MAX_TEXT_INSTANCES * size_of(Text_Instance),
		Usage          = .DYNAMIC,
		BindFlags      = {.VERTEX_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if hr := gfx.device->CreateBuffer(&inst_desc, nil, &t.instances); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateBuffer(text instances) failed: 0x%X", u32(hr))
		return false
	}
	const_desc := d3d.BUFFER_DESC {
		ByteWidth      = 16,
		Usage          = .DYNAMIC,
		BindFlags      = {.CONSTANT_BUFFER},
		CPUAccessFlags = {.WRITE},
	}
	if hr := gfx.device->CreateBuffer(&const_desc, nil, &t.constants); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateBuffer(text constants) failed: 0x%X", u32(hr))
		return false
	}

	return true
}

// Width of one grid cell at size px (the primary monospace 'x' advance), rounded
// to a whole pixel.
//
// Rounding here rather than in the caller is load-bearing. text_draw advances its
// pen by this same value, so column n's left edge is exactly n*cell_w for both
// the glyphs and everything the program positions against the grid — caret,
// selection rects, find highlights, hit-testing. A rounded cell width computed
// program-side while text_draw kept advancing by the raw fraction would drift the
// two apart by (cell_w - raw) per column: ~0.2px/col for Consolas at 16px, which
// is 400px of divergence by VISIBLE_COLS. Both sides must call this one proc.
// Guarded by `newtpad dpitest`.
text_char_width :: proc(t: ^Text, px: f32, set := Font_Set.UI) -> f32 {
	return max(1, f32(int(t.chains[loaded_set(t, set)].char_em * px + 0.5)))
}

// Nonspacing combining marks and zero-width format characters. These need a
// codepoint check, not measured advance: monospace fonts (Consolas) give
// combining marks a FULL advance so they're visible standalone, so measuring
// can't detect them. Covers the common unambiguous blocks (decomposed accents,
// Hebrew niqqud, Arabic harakat, variation selectors, zero-width format); Indic
// spacing/nonspacing ambiguity is left to the deferred shaping work.
// Package-private, not file-private: the proportional shaper (shape.odin) has to
// make the same zero-advance decision the grid does, and a second copy of this
// table is exactly how the two would drift.
@(private)
is_zero_width :: proc(r: rune) -> bool {
	switch r {
	case 0x0000 ..= 0x001F: // C0 controls, including CR/LF: no glyph, no advance.
		// True by construction rather than a font accident -- text_cell_width's
		// glyph-metrics fallback below happened to also measure CR as ~0 on the
		// loaded font, which let wrap_row_end's CR handling go untested (see
		// task-7 Important 2). \t is intercepted earlier in text_cell_width and
		// never reaches here, so it's unaffected by being in this range.
		return true
	case 0x00AD: // soft hyphen
		return true
	case 0x0300 ..= 0x036F, 0x0483 ..= 0x0489: // combining diacritical, Cyrillic
		return true
	case 0x0591 ..= 0x05BD, 0x05BF, 0x05C1, 0x05C2, 0x05C4, 0x05C5, 0x05C7: // Hebrew
		return true
	case 0x0610 ..= 0x061A, 0x064B ..= 0x065F, 0x0670: // Arabic harakat
		return true
	case 0x06D6 ..= 0x06DC, 0x06DF ..= 0x06E4, 0x06E7, 0x06E8, 0x06EA ..= 0x06ED: // Arabic
		return true
	case 0x0711, 0x0730 ..= 0x074A, 0x07A6 ..= 0x07B0: // Syriac, Thaana
		return true
	case 0x1AB0 ..= 0x1AFF, 0x1DC0 ..= 0x1DFF, 0x20D0 ..= 0x20FF: // combining supplements
		return true
	case 0x200B ..= 0x200F, 0x202A ..= 0x202E, 0x2060 ..= 0x206F: // zero-width / bidi format
		return true
	case 0xFE00 ..= 0xFE0F, 0xFE20 ..= 0xFE2F, 0xFEFF: // variation selectors, half marks, ZWNBSP
		return true
	}
	return false
}

// Tab-stop spacing: a tab advances to the next multiple of Text.tab_width, so
// the number is the stop SPACING, not a fixed advance.
//
// The floor is 1, not 0, and that bound is load-bearing rather than cosmetic. A
// spacing of 0 makes the advance 0, and every loop that measures text here
// (text_cells, text_bytes_for_cells, text_draw_spans) and in the program layer
// (line_wrap_decision, wrap_row_end, block_row_range) advances by exactly that
// value -- so a 0 is not a wrong number on screen, it is a non-terminating loop
// on the main thread, i.e. a hang on the one property Newtpad advertises.
TAB_WIDTH_DEFAULT :: 4
TAB_WIDTH_MIN :: 1
TAB_WIDTH_MAX :: 16

// The effective tab-stop spacing, always within [TAB_WIDTH_MIN, TAB_WIDTH_MAX].
// Zero-is-initialization means a `Text` that never went through text_load_faces
// -- a bare `t: plat.Text` in a test, a future deserialized one -- reads 0 here,
// and 0 is the one value that hangs (see above), so the read is clamped rather
// than trusted. Callers that want to display the setting should read this, not
// the field.
text_tab_width :: proc(t: ^Text) -> int {
	if t.tab_width < TAB_WIDTH_MIN {return TAB_WIDTH_DEFAULT}
	return min(t.tab_width, TAB_WIDTH_MAX)
}

// Set the tab-stop spacing, clamped. Every cached cell measurement downstream of
// a tab is now wrong, so the caller must invalidate whatever a font change
// invalidates (settings_apply does).
text_set_tab_width :: proc(t: ^Text, n: int) {
	t.tab_width = clamp(n, TAB_WIDTH_MIN, TAB_WIDTH_MAX)
}

// Cells a rune occupies when it begins at cell column `col` of its row.
// `col` matters only for '\t': a tab advances to the next tab stop, so its
// width depends on where it starts. Every other rune ignores it.
//
// `col` is required rather than defaulted on purpose. A defaulted `col := 0`
// compiles at every existing call site unchanged, which is precisely how a
// substring measurement would keep a silently wrong origin; making it required
// turns the sweep into a compiler error at every site that decides a tab's
// width.
//
// Monospace cells a non-tab codepoint occupies: 0 (combining / zero-width), 1
// (normal), or 2 (wide / full-width CJK). Width 2 is decided by the glyph's real
// advance relative to one cell, so it matches whatever font renders it (no width
// tables); width 0 is decided by is_zero_width. Cached; the ratio is
// px-independent.
// The default set is .Doc since Hearth batch 2: the document is the only cell
// grid left. .UI is proportional and has no cells (chrome text is measured with
// text_measure); a caller that wants another grid face names it.
text_cell_width_at :: proc(t: ^Text, r: rune, col: int, set := Font_Set.Doc) -> int {
	if r == '\t' {
		// This early return MUST stay above the cell_cache lookup below. The
		// cache is keyed by rune alone, which is sound for every other
		// codepoint because their width is a property of the glyph -- but a
		// tab's width is a property of WHERE IT IS. Caching it would freeze
		// whatever the first tab measured (4 at column 0, say) and hand that
		// same 4 to a tab at column 2, silently reintroducing fixed-width tabs
		// through the cache with the arithmetic below looking correct.
		//
		// No font has a glyph for U+0009 either, so a tab must never reach the
		// glyph-metrics path: it would measure as .notdef, not as whitespace.
		n := text_tab_width(t)
		return n - (col % n) // in [1, n]; never 0, so measuring loops advance
	}
	if c, found := t.cell_cache[set][r]; found {return int(c)}
	cells: u8 = 1
	if is_zero_width(r) {
		cells = 0
	} else {
		fset, face, gi := rune_face(t, r, set)
		c := &t.chains[fset]
		if gi != 0 {
			gm: GLYPH_METRICS
			idx := gi
			c.faces[face]->GetDesignGlyphMetrics(&idx, 1, &gm, win.BOOL(false))
			adv_em := f32(gm.advanceWidth) / c.units[face]
			if adv_em < 0.01 * c.char_em {
				cells = 0 // font reports zero advance
			} else if adv_em > 1.5 * c.char_em {
				cells = 2 // wide / full-width
			}
		}
	}
	t.cell_cache[set][r] = cells
	return int(cells)
}

// Total cells spanned by a UTF-8 slice (sum of per-rune cell widths), when the
// slice begins at cell column `col0` of its row.
//
// `col0` is REQUIRED, for the same reason text_cell_width_at's `col` is: this
// proc is the wrapper most of the program measures through, and a defaulted 0
// would compile every existing call site unchanged while silently measuring a
// mid-row fragment's tabs from the wrong origin. Two of those call sites are
// reachable from a keystroke (block_replace, block_delete), so the default would
// have shipped the bug this parameter exists to prevent.
//
// The RESULT stays relative -- the slice's own cell width, not the column it
// ends at -- so `col0` changes only what the tabs inside measure to, never the
// meaning of the return value.
text_cells :: proc(t: ^Text, s: []u8, col0: int, set := Font_Set.Doc) -> int {
	col := col0
	it := chars.char_iter(string(s))
	for r in chars.char_next(&it) {col += text_cell_width_at(t, r, col, set)}
	return col - col0
}

// Bytes of `s` that fill up to `target` cells, rounded down to where a whole character
// begins (chars.whole_step): a family is drawn as its people side by side, and a click on
// any of them is a click on the family. Maps a
// click's cell column back to a byte offset (inverse of text_cells). `target` is
// relative to the start of `s`; `col0` is where `s` starts on its row, and must
// be the same value the matching text_cells call was given or the two stop being
// inverses on any line containing a tab.
text_bytes_for_cells :: proc(t: ^Text, s: []u8, target: int, col0: int, set := Font_Set.Doc) -> int {
	col, whole := col0, 0
	walk: chars.Whole_Walk
	it := chars.char_iter(string(s))
	for r, off in chars.char_next(&it) {
		if chars.whole_step(&walk, r) {whole = off}
		cw := text_cell_width_at(t, r, col, set)
		if col + cw > col0 + target {return whole} // target lands within this character's cells
		col += cw
	}
	return len(s)
}

// The set whose chain is actually read for `set`: itself when it has faces, its
// base otherwise.
//
// A styled member whose family ships no file for it, on a machine where even the
// regular fallback would not load, leaves an EMPTY chain — and every read below
// then dereferences a nil faces[0]. Found by sabotage: disabling the styled
// loads in text_load_body_face turned `fonttest` from a set of red assertions
// into an access violation, which proves nothing about the code under test.
// Loading normally fills all six chains, so this is the guard for the machine
// where it did not, and it must be applied at every entry that indexes chains.
@(private)
loaded_set :: proc(t: ^Text, set: Font_Set) -> Font_Set {
	if t.chains[set].n > 0 {return set}
	return FONT_SETS[set].base
}

// Pick the first loaded face that has a glyph for r; fall back to the primary
// (which renders .notdef) if none does. Per-codepoint fallback, no shaping.
//
// Returns the SET it resolved as well as the face index within it. `face`
// indexes one specific chain, and every caller goes on to index a chain with it
// (glyph_get's cache key, glyph_rasterize's faces[face]) — so handing back the
// index without the chain it belongs to is the two-producer shape: caller and
// callee would each decide, separately, which set an empty chain falls back to.
@(private)
rune_face :: proc(t: ^Text, r: rune, set_in := Font_Set.UI) -> (set: Font_Set, face: int, gi: u16) {
	set = loaded_set(t, set_in)
	c := &t.chains[set]
	if c.n == 0 {return set, 0, 0} // faceless Text: no glyph, and no fault
	cp := u32(r)
	for fi in 0 ..< c.n {
		g: u16
		c.faces[fi]->GetGlyphIndices(&cp, 1, &g)
		if g != 0 {
			return set, fi, g
		}
	}
	g: u16
	c.faces[0]->GetGlyphIndices(&cp, 1, &g)
	return set, 0, g
}

// Draw a UTF-8 string with its baseline at (x, y), left-to-right.
// `set` selects the typeface: chrome text uses the fixed UI face, the document
// uses whichever family the user chose. Defaulting to UI means only the document
// draw has to say so.
text_draw :: proc(gfx: ^Gfx, t: ^Text, str: string, x, y, px: f32, color: [4]f32, set := Font_Set.UI) {
	text_draw_spans(gfx, t, str, x, y, px, color, nil, set)
}

// A byte range within the string that draws in its own color. Spans must be
// sorted by `start` and must not overlap; bytes outside every span use the base
// color. This is the primitive syntax highlighting and clickable links both
// need — text_draw took one flat color per call, so there was no way to
// recolor part of a line.
//
// Underlines are deliberately NOT drawn here. This proc knows glyphs; the
// caller owns the quad pipeline and the cell grid, and already draws selection
// and find highlights as quads. text_span_cells gives it the cell range.
Text_Span :: struct {
	start: int,
	len:   int,
	color: [4]f32,
}

// The measure-and-place walk shared by text_draw_spans (the real GPU draw,
// which passes `instances` to append to) and text_probe_capture (a headless
// test hook, which passes instances=nil and only wants the positions, via
// t.probe). Both call this SAME walk rather than each having their own copy,
// because a probe that measures something the draw does not is a test that
// cannot fail for the right reason.
//
// `gfx` may be nil: it is only touched inside glyph_get to upload a freshly
// rasterized glyph into the GPU atlas, which the probe has no device for and
// does not need -- it only reads back g.left/g.top/g.w/g.h, all computed from
// DirectWrite metrics before gfx is ever touched.
@(private = "file")
text_walk_glyphs :: proc(
	gfx: ^Gfx,
	t: ^Text,
	str: string,
	x, y, px: f32,
	base: [4]f32,
	spans: []Text_Span,
	set: Font_Set,
	instances: ^[dynamic]Text_Instance,
) {
	// THE CHROME IS NOT ON THE GRID. A proportional
	// set advances by each glyph's own measured width -- prop_advance, the walk
	// text_measure sums and text_x_stops records -- fractional along the run, and
	// every glyph is snapped once at emit below, exactly as the grid's are. `x` is
	// the run's origin; callers round it, never the advances.
	if text_set_proportional(set) {
		pen := x
		si := 0
		it := chars.char_iter(str)
		for r, off in chars.char_next(&it) {
			for si < len(spans) && off >= spans[si].start + spans[si].len {si += 1}
			color := base
			if si < len(spans) && off >= spans[si].start {color = spans[si].color}
			adv := prop_advance(t, r, px, set)
			if r == '\t' || is_zero_width(r) {
				pen += adv
				continue
			}
			fset, face, gi := rune_face(t, r, set)
			g := glyph_get(gfx, t, fset, face, gi, px)
			if g.w > 0 && g.h > 0 {
				gx := pen + (fig_offset(t, r, px, set) if is_figure(r) else 0) // tabular figures
				raw := [2]f32{gx + f32(g.left), y + f32(g.top)}
				pos := [2]f32{math.floor(raw.x + 0.5), math.floor(raw.y + 0.5)}
				if t.probe.armed && t.probe.n < len(t.probe.pos) {
					t.probe.pos[t.probe.n] = pos
					t.probe.raw[t.probe.n] = raw
					t.probe.n += 1
				}
				if instances != nil {
					append(instances, Text_Instance{pos = pos, size = {f32(g.w), f32(g.h)}, color = color, uv_min = g.uv_min, uv_max = g.uv_max})
				}
			}
			pen += adv
		}
		return
	}
	cell_w := text_char_width(t, px, set) // same rounded advance the program's grid uses
	pen := x
	// The cell column, tracked alongside the pen. `pen` is pixels and cannot
	// stand in for it: (pen - x) / cell_w only equals the column while every
	// rune is a whole number of fixed-width cells, which stops being true the
	// moment a tab's width depends on where it starts.
	//
	// 0 is the origin, and that is the convention rather than an accident: a
	// fragment is measured from its own start and drawn from its own start.
	// The document draw passes line_buf from the visual row start at
	// col_x(.., 0, ..); chrome callers pass whole labels; the markdown and
	// table draws pass one field/word/cell each, positioned by their own x.
	// Every measuring call site (text_cells, text_span_cells) passes the same
	// origin for the same fragment, so what is drawn and what is hit-tested
	// cannot disagree. There is deliberately no col0 parameter here: no caller
	// would pass anything but 0, and an always-0 parameter on the hottest proc
	// in the file is worse than none.
	col := 0
	si := 0 // spans are sorted, so this only ever moves forward
	it := chars.char_iter(str)
	for r, off in chars.char_next(&it) {
		// Advance past spans this rune is already beyond, then take the color of
		// the span containing it. One pass over both sequences, no search per rune.
		for si < len(spans) && off >= spans[si].start + spans[si].len {si += 1}
		color := base
		if si < len(spans) && off >= spans[si].start {
			color = spans[si].color
		}
		// `set`, not the default .UI: the pen advances by cells * cell_w, and cell_w
		// above is already this set's rounded advance. Classifying against the UI
		// chain instead made every wide/zero-width decision -- and the cell_cache
		// key -- belong to a different font than the one being drawn, so with any
		// document font other than Consolas the caret and selection drifted from
		// the glyphs, accumulating along the line.
		cells := text_cell_width_at(t, r, col, set)
		if r == '\t' {
			pen += f32(cells) * cell_w // whitespace: advance, draw nothing
			col += cells
			continue
		}
		fset, face, gi := rune_face(t, r, set)
		g := glyph_get(gfx, t, fset, face, gi, px)
		if g.w > 0 && g.h > 0 {
			// Combining marks (0 cells) sit over the previous cell, not after it.
			glyph_x := pen - cell_w if cells == 0 else pen
			// Snap to whole pixels. An integer-sized glyph quad at a fractional
			// position is resampled across texel boundaries, which puts a vertical
			// seam through every glyph -- the owner, live use: "all characters/glyphs
			// in the tabs and menus are split vertically".
			//
			// Fixed HERE and not in the callers, of which there are dozens.
			// Must be floor(v + 0.5), not trunc(v + 0.5): trunc rounds toward
			// zero, so for a negative integral v it lands on v + 1, a 1px
			// shift. Document text does land on integers today (text_char_width
			// rounds the advance so column n's left edge is exactly n*cell_w),
			// but under horizontal scroll col_x subtracts h_scroll*char_w and
			// goes deeply negative (src/program/doc.odin, col_x with rhs), so
			// trunc was not actually a no-op there -- it was only invisible
			// because the h_scroll>0 cover strip repaints [0, TEXT_MARGIN_X)
			// over it. round(v + 0.5) is not a fix either: it is the same
			// half-away-from-zero asymmetry under a different name. floor is
			// the one call that is a true round for every v, negative or not.
			raw := [2]f32{glyph_x + f32(g.left), y + f32(g.top)}
			pos := [2]f32{math.floor(raw.x + 0.5), math.floor(raw.y + 0.5)}
			if t.probe.armed && t.probe.n < len(t.probe.pos) {
				t.probe.pos[t.probe.n] = pos
				t.probe.raw[t.probe.n] = raw
				t.probe.n += 1
			}
			if instances != nil {
				append(instances, Text_Instance {
					pos    = pos,
					size   = {f32(g.w), f32(g.h)},
					color  = color,
					uv_min = g.uv_min,
					uv_max = g.uv_max,
				})
			}
		}
		pen += f32(cells) * cell_w // grid advance, not the glyph's natural advance
		col += cells
	}
}

// Runs text_walk_glyphs with `s` drawn at (x, y) in `set`, recording each
// glyph's placed position into t.probe (see text_probe_reset) without
// touching the device. Lets a headless test assert on where text_draw_spans
// would actually put pixels.
text_probe_capture :: proc(t: ^Text, s: string, x, y, px: f32, set: Font_Set = .UI) {
	text_walk_glyphs(nil, t, s, x, y, px, {1, 1, 1, 1}, nil, set, nil)
}

text_draw_spans :: proc(
	gfx: ^Gfx,
	t: ^Text,
	str: string,
	x, y, px: f32,
	base: [4]f32,
	spans: []Text_Span,
	set := Font_Set.UI,
) {
	g_draw.text_calls += 1 // see draw_trace.odin
	instances := make([dynamic]Text_Instance, 0, len(str))
	defer delete(instances)
	// The atlas must hold still while these UVs are being collected.
	t.drawing = true
	defer t.drawing = false

	text_walk_glyphs(gfx, t, str, x, y, px, base, spans, set, &instances)
	text_submit_instances(gfx, t, instances[:])
}

// The glyph walk text_draw_spans runs, appending to `out` instead of drawing:
// renderer.Draw_List collects the chrome's strings this way and submits them in
// runs (text_submit). Counted as a text call, like text_draw_spans, so drawcount's
// "strings drawn" figure means the same thing either way.
text_glyphs :: proc(
	gfx: ^Gfx,
	t: ^Text,
	str: string,
	x, y, px: f32,
	base: [4]f32,
	spans: []Text_Span,
	set: Font_Set,
	out: ^[dynamic]Text_Instance,
) {
	g_draw.text_calls += 1
	t.drawing = true
	defer t.drawing = false
	text_walk_glyphs(gfx, t, str, x, y, px, base, spans, set, out)
}

// text_submit_instances for a caller outside platform (renderer.flush). The
// caller keeps the slice within MAX_TEXT_INSTANCES; anything past it is clamped
// and counted, as for every other submit.
text_submit :: proc(gfx: ^Gfx, t: ^Text, instances: []Text_Instance) {
	text_submit_instances(gfx, t, instances)
}

// Upload a batch of placed glyph quads and issue the instanced draw.
//
// Split out of text_draw_spans so the SHAPER's draw (shaped_draw, shape.odin)
// reaches the GPU through the same path rather than a second copy of this
// plumbing. The grid walk and the proportional walk place glyphs differently —
// that is the whole point of the shaper — but there is exactly one place that
// maps, binds and draws them, so a pipeline-state change cannot land in one and
// miss the other.
//
// The caller owns `instances` and is responsible for the t.drawing guard around
// the walk that produced them: the UVs inside are only valid while the atlas
// holds still.
@(private)
text_submit_instances :: proc(gfx: ^Gfx, t: ^Text, instances: []Text_Instance) {
	if len(instances) == 0 {
		return
	}

	n := min(len(instances), MAX_TEXT_INSTANCES)
	if look_takes(raw_data(instances), n * size_of(Text_Instance)) {return}
	g_draw.text_clamped += len(instances) - n // see draw_trace.odin
	draw_note_text(instances[:n])
	if g_draw_capture != nil {append(g_draw_capture, ..instances[:n])}
	ctx := gfx.ctx

	mapped: d3d.MAPPED_SUBRESOURCE
	if win.SUCCEEDED(ctx->Map((^d3d.IResource)(t.instances), 0, .WRITE_DISCARD, {}, &mapped)) {
		mem.copy(mapped.pData, raw_data(instances), n * size_of(Text_Instance))
		ctx->Unmap((^d3d.IResource)(t.instances), 0)
	}
	if win.SUCCEEDED(ctx->Map((^d3d.IResource)(t.constants), 0, .WRITE_DISCARD, {}, &mapped)) {
		screen := [2]f32{f32(gfx.width), f32(gfx.height)}
		mem.copy(mapped.pData, &screen, size_of(screen))
		ctx->Unmap((^d3d.IResource)(t.constants), 0)
	}

	stride := u32(size_of(Text_Instance))
	offset := u32(0)
	blend_factor := [4]f32{1, 1, 1, 1}
	ctx->OMSetBlendState(t.blend, &blend_factor, 0xFFFFFFFF)
	ctx->IASetInputLayout(t.layout)
	ctx->IASetPrimitiveTopology(.TRIANGLESTRIP)
	ctx->IASetVertexBuffers(0, 1, &t.instances, &stride, &offset)
	ctx->VSSetShader(t.vs, nil, 0)
	ctx->VSSetConstantBuffers(0, 1, &t.constants)
	ctx->PSSetShader(t.ps, nil, 0)
	ctx->PSSetShaderResources(0, 1, &t.atlas_srv)
	ctx->PSSetSamplers(0, 1, &t.sampler)
	ctx->DrawInstanced(4, u32(n), 0, 0)
}

@(private)
glyph_get :: proc(gfx: ^Gfx, t: ^Text, set: Font_Set, face: int, index: u16, px: f32) -> Glyph {
	key := Glyph_Key{u8(set), u8(face), index, glyph_key_px(px)}
	if g, found := t.cache[key]; found {
		return g
	}

	g: Glyph
	// advance from design metrics
	gm: GLYPH_METRICS
	idx := index
	c := &t.chains[set]
	c.faces[face]->GetDesignGlyphMetrics(&idx, 1, &gm, win.BOOL(false))
	g.advance = f32(gm.advanceWidth) * px / c.units[face]

	cov, gw, gh, left, top := glyph_rasterize(t, set, face, index, px)
	g.w = gw
	g.h = gh
	g.left = left
	g.top = top
	// gfx is nil when called from text_probe_capture (no device, e.g.
	// glyphsnaptest): there is no atlas to pack into, since atlas_w/atlas_h are
	// only ever set by atlas_create, which text_init (not text_load_faces) runs.
	// Packing anyway would read atlas_w/atlas_h as 0, atlas_pack would report
	// every glyph too big to fit, and g.w/g.h would get zeroed below as if the
	// atlas were full -- silently breaking position math for a probe that never
	// asked for pixels, only placement. g.w/h/left/top above are already the
	// real DirectWrite metrics, which is everything position math needs, so
	// return before the atlas is ever touched. Not cached: this Glyph has no
	// valid uv, and a later real draw of the same key must still pack for real.
	if gfx == nil {
		if cov != nil {delete(cov)}
		return g
	}
	if cov != nil && gw > 0 && gh > 0 {
		rx, ry, packed := atlas_pack(t, gw, gh)
		if !packed {
			// Out of room. Do not relieve the atlas here. When this was written,
			// this branch really was reached only from inside text_draw, which
			// holds queued UVs normalized against the current atlas, and
			// atlas_relieve refuses while `drawing` for exactly that reason. That
			// premise no longer holds: shape_run (src/platform/shape.odin) can
			// call glyph_get with a real gfx directly, via text_advance, from
			// OUTSIDE any text_draw call -- so `t.drawing` can be false here too.
			// It is still correct not to relieve from inside glyph_get: this proc
			// has no way to know whether some other in-flight UV collection
			// elsewhere is relying on the atlas staying put, so it always defers
			// to the one place that does know, text_frame_begin, at the boundary
			// where the queue is empty, regardless of who the caller was. No
			// layout correctness breaks in the meantime: the Glyph returned here
			// still carries the real metrics computed above (advance, left, top,
			// w, h); only the atlas fields are left at zero, and the miss is not
			// cached (see below), so a shape_run that hits a full atlas still
			// lays out correctly -- the glyph just has no pixels until relief
			// runs.
			//
			// Asking anyway is what broke it -- this line was atlas_relieve's
			// only caller, so its guard was always true, so the atlas never grew
			// past ATLAS_START and never recycled. ATLAS_MAX was dead code and
			// atlas_full latched for the life of the process, which is glyphs
			// silently missing from the user's file.
			//
			// Record that relief is owed, skip this glyph for this frame, and let
			// text_frame_begin do it at the boundary where the queue is empty. The
			// glyph then appears next frame instead of never.
			t.want_relief = true
		}
		if packed {
			// Average the three ClearType subpixels into one grayscale coverage and
			// replicate across RGBA; the pixel shader samples .r and alpha-blends.
			// Averaging is what removes the color fringe that reads as blur at zoom.
			rgba := make([]u8, int(gw * gh) * 4)
			defer delete(rgba)
			for i in 0 ..< int(gw * gh) {
				c := u8((u32(cov[i * 3 + 0]) + u32(cov[i * 3 + 1]) + u32(cov[i * 3 + 2])) / 3)
				rgba[i * 4 + 0] = c
				rgba[i * 4 + 1] = c
				rgba[i * 4 + 2] = c
				rgba[i * 4 + 3] = c
			}
			box := d3d.BOX {
				left   = u32(rx),
				top    = u32(ry),
				front  = 0,
				right  = u32(rx + gw),
				bottom = u32(ry + gh),
				back   = 1,
			}
			gfx.ctx->UpdateSubresource((^d3d.IResource)(t.atlas), 0, &box, raw_data(rgba), u32(gw * 4), 0)
			g.uv_min = {f32(rx) / f32(t.atlas_w), f32(ry) / f32(t.atlas_h)}
			g.uv_max = {f32(rx + gw) / f32(t.atlas_w), f32(ry + gh) / f32(t.atlas_h)}
		} else {
			// Atlas full. Nothing to draw for this glyph, but do NOT cache that:
			// a cached miss makes the glyph invisible for the rest of the process
			// even after text_reset_atlas frees space. Flag it so the program can
			// say so — the pen still advances, so the silent failure looks like
			// holes punched in the user's file, with no way to tell why.
			t.atlas_full = true
			g.w, g.h = 0, 0
			if cov != nil {
				delete(cov)
			}
			return g
		}
	}
	if cov != nil {
		delete(cov)
	}
	t.cache[key] = g
	return g
}

// An icon's atlas entry, if it is cached: key
// {Font_Set.Icon, 0, id, px}. The raster itself is computed above platform (it is
// pure geometry, in `ui`), so a miss is the caller's to fill with text_icon_put.
text_icon_cached :: proc(t: ^Text, id: u16, px: f32) -> (Glyph, bool) {
	g, ok := t.cache[Glyph_Key{u8(Font_Set.Icon), 0, id, glyph_key_px(px)}]
	return g, ok
}

// Pack a CPU-rasterized icon (`alpha`, w*h coverage bytes, row-major) into the
// shared atlas under the reserved .Icon set, and return the Glyph that draws it.
// `left`/`top` place the bitmap relative to the pen, as a font glyph's bearings
// do (top negative = above). Same packer, same relief rule as glyph_get: a full
// atlas yields a zero-size Glyph that is NOT cached, relief is owed at the next
// text_frame_begin, and the icon appears next frame.
text_icon_put :: proc(gfx: ^Gfx, t: ^Text, id: u16, px: f32, alpha: []u8, w, h, left, top: i32) -> Glyph {
	key := Glyph_Key{u8(Font_Set.Icon), 0, id, glyph_key_px(px)}
	g := Glyph{w = w, h = h, left = left, top = top}
	if gfx == nil || w <= 0 || h <= 0 || len(alpha) < int(w * h) {return g}
	rx, ry, packed := atlas_pack(t, w, h)
	if !packed {
		t.want_relief = true
		g.w, g.h = 0, 0
		return g
	}
	rgba := make([]u8, int(w * h) * 4, context.temp_allocator)
	for i in 0 ..< int(w * h) {
		c := alpha[i]
		rgba[i * 4 + 0], rgba[i * 4 + 1], rgba[i * 4 + 2], rgba[i * 4 + 3] = c, c, c, c
	}
	box := d3d.BOX{left = u32(rx), top = u32(ry), front = 0, right = u32(rx + w), bottom = u32(ry + h), back = 1}
	gfx.ctx->UpdateSubresource((^d3d.IResource)(t.atlas), 0, &box, raw_data(rgba), u32(w * 4), 0)
	g.uv_min = {f32(rx) / f32(t.atlas_w), f32(ry) / f32(t.atlas_h)}
	g.uv_max = {f32(rx + w) / f32(t.atlas_w), f32(ry + h) / f32(t.atlas_h)}
	t.cache[key] = g
	return g
}

// How many atlas entries a set holds right now: the glyph-atlas use measurement
// for the chrome faces and the icons (Hearth batch 2's "measure atlas use after
// opening every chrome surface"). Also the atlas packer's high-water mark.
text_atlas_use :: proc(t: ^Text, set: Font_Set) -> (entries: int, shelf_y: i32) {
	for k in t.cache {
		if k.set == u8(set) {entries += 1}
	}
	return entries, t.pack_y + t.shelf_h
}

// Cell offset and cell width of a byte range within `str`, when `str` itself
// begins at cell column `col0` of its row. Decorations that sit under text — a
// link underline, later a squiggle — must be placed on the same grid the glyphs
// advance along, or they drift on CJK and tabs.
//
// `col0` is required (see text_cells). Both returns stay RELATIVE to `str`: the
// caller draws the decoration from `str`'s own x, so an absolute column would be
// the wrong space to hand back.
text_span_cells :: proc(t: ^Text, str: string, start, length: int, col0: int, set := Font_Set.UI) -> (col, cells: int) {
	it := chars.char_iter(str)
	for r, off in chars.char_next(&it) {
		// `col0 + col + cells`, not any one alone: this walk splits one running
		// column across two accumulators -- `col` holds the cells before
		// `start`, and `cells` holds the cells since -- on top of the origin
		// `col0` the whole fragment sits at. Neither accumulator is the rune's
		// column on its own; only the sum is, before `start` (when cells == 0)
		// and after it (when col has stopped moving) alike.
		w := text_cell_width_at(t, r, col0 + col + cells, set)
		if off < start {
			col += w
			continue
		}
		if off >= start + length {
			break
		}
		cells += w
	}
	return
}

// True once a glyph has been dropped for want of atlas space.
text_atlas_full :: proc(t: ^Text) -> bool {return t.atlas_full}

// (Re)create the atlas texture at `dim` and reset the packer. Any existing
// texture is released; the glyph cache holds UVs into it and must be cleared by
// the caller.
@(private = "file")
atlas_create :: proc(gfx: ^Gfx, t: ^Text, dim: i32) -> bool {
	tex_desc := d3d.TEXTURE2D_DESC {
		Width      = u32(dim),
		Height     = u32(dim),
		MipLevels  = 1,
		ArraySize  = 1,
		Format     = .R8G8B8A8_UNORM,
		SampleDesc = {Count = 1},
		Usage      = .DEFAULT,
		BindFlags  = {.SHADER_RESOURCE},
	}
	tex: ^d3d.ITexture2D
	if hr := gfx.device->CreateTexture2D(&tex_desc, nil, &tex); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateTexture2D(atlas %d) failed: 0x%X", dim, u32(hr))
		return false
	}
	srv: ^d3d.IShaderResourceView
	if hr := gfx.device->CreateShaderResourceView((^d3d.IResource)(tex), nil, &srv); !win.SUCCEEDED(hr) {
		fmt.eprintfln("CreateShaderResourceView(atlas) failed: 0x%X", u32(hr))
		tex->Release()
		return false
	}
	if t.atlas_srv != nil {t.atlas_srv->Release()}
	if t.atlas != nil {t.atlas->Release()}
	t.atlas, t.atlas_srv = tex, srv
	t.atlas_gen += 1
	g_textures_made += 1
	t.atlas_w, t.atlas_h = dim, dim
	t.pack_x, t.pack_y, t.shelf_h = 0, 0, 0
	return true
}

// The atlas is out of room. Grow it if there is headroom, otherwise recycle it.
//
// The packer is a shelf allocator, which cannot free an individual rectangle —
// so "eviction" here is wholesale. That is affordable because the viewport-first
// rule bounds what has to come back to roughly one screen of glyphs, which
// re-rasterizes in milliseconds. Growing first means the common case (a big
// document, a large font) stops recurring rather than thrashing.
//
// Returns false only when even a fresh, maximum-size atlas cannot help, which
// means one screen of text genuinely does not fit.
@(private = "file")
atlas_relieve :: proc(gfx: ^Gfx, t: ^Text) -> bool {
	// Never mid-string. Instances already queued by this text_draw hold UVs
	// normalized against the current atlas size and pointing at rects that a
	// grow would discard or a recycle would overwrite — they would all be drawn
	// against the new texture. Callers defer to text_frame_begin instead; this
	// stays as a guard, but it must no longer be the only thing anyone hits.
	if t.drawing {
		return false
	}
	if t.atlas_w < ATLAS_MAX {
		if atlas_create(gfx, t, min(t.atlas_w * 2, ATLAS_MAX)) {
			clear(&t.cache)
			return true
		}
		return false
	}
	// Already at the cap. Recycle, but only once per frame — clearing twice in
	// one frame would evict glyphs this same frame just drew.
	if t.relieved_this_frame {
		return false
	}
	t.relieved_this_frame = true
	clear(&t.cache)
	t.pack_x, t.pack_y, t.shelf_h = 0, 0, 0
	return true
}

// Called once per frame, from outside any text_draw — which makes it the only
// place the atlas may be grown or recycled, since no instance queue is live
// here. Relief owed by a pack failure during the previous frame happens now.
text_frame_begin :: proc(gfx: ^Gfx, t: ^Text) {
	t.relieved_this_frame = false
	if !t.want_relief {return}
	t.want_relief = false
	// Clear the flag on success so the status bar stops reporting a condition
	// that has been resolved. If even a fresh maximum-size atlas cannot help, it
	// stays set and the warning is accurate.
	if atlas_relieve(gfx, t) {t.atlas_full = false}
}

text_atlas_dim :: proc(t: ^Text) -> i32 {return t.atlas_w}

// The primary face's cell width as a fraction of em. Exposed so a test can check
// that a family's styles agree — the cell grid assumes one advance for all text.
text_char_em :: proc(t: ^Text, set := Font_Set.Doc) -> f32 {return t.chains[loaded_set(t, set)].char_em}

// The primary face's vertical metrics at `px`, in pixels. `ascent` is above the
// baseline and `descent` below, both positive; `line_gap` is the face's own
// recommended extra leading.
//
// The shaper is the only consumer today and it is the single producer of a run's
// height, so these must not be recomputed anywhere else — a block that positions
// itself from one ascent while the glyphs are placed from another is the
// two-producer shape this project has recorded sixteen instances of.
text_vmetrics :: proc(t: ^Text, px: f32, set := Font_Set.Body) -> (ascent, descent, line_gap: f32) {
	c := &t.chains[loaded_set(t, set)]
	return c.ascent_em * px, c.descent_em * px, c.line_gap_em * px
}

// How many `gw`x`gh` boxes the shelf packer fits in a `dim` square. Pure
// arithmetic mirroring atlas_pack, so capacity can be checked without a GPU.
text_atlas_fit_count :: proc(dim, gw, gh: i32) -> int {
	if gw > dim || gh > dim {return 0}
	PAD :: 1
	x, y, shelf, n := i32(0), i32(0), i32(0), 0
	for {
		if x + gw + PAD > dim {
			x = 0
			y += shelf + PAD
			shelf = 0
		}
		if y + gh > dim {return n}
		x += gw + PAD
		if gh > shelf {shelf = gh}
		n += 1
	}
}

// Empty the atlas. Every cached glyph holds UVs into it, so the cache goes too.
// Used when the rasterization size changes wholesale (a DPI change): keeping
// entries rasterized for the old size would both mis-render and permanently
// consume the space the new size needs.
text_reset_atlas :: proc(t: ^Text) {
	clear(&t.cache)
	clear(&t.adv_cache)
	// Cell widths depend on char_em and on which face serves a rune, so a font
	// change invalidates them too — a stale entry desyncs the column grid from
	// what text_draw actually advances.
	for set in Font_Set {clear(&t.cell_cache[set])}
	t.pack_x, t.pack_y, t.shelf_h = 0, 0, 0
	t.atlas_full = false
}

// Returns 3-channel coverage (one RGB triple per pixel; caller frees) and
// placement, baseline origin at (0,0) so left/top are pen-relative bearings.
// The texture stays CLEARTYPE_3x1 because the antialiased (NATURAL_SYMMETRIC)
// rendering mode only fills that type — asking for ALIASED_1x1 under it returns
// an empty glyph. glyph_get averages the three subpixels into one grayscale
// value, which is what kills ClearType's color fringe (the source of the
// zoomed-in "blur") while keeping the crisp antialiased edge. NATURAL_SYMMETRIC
// antialiases in both axes, steadier than NATURAL as the viewport zooms.
@(private)
glyph_rasterize :: proc(t: ^Text, set: Font_Set, face: int, index: u16, px: f32) -> (cov: []u8, gw, gh, left, top: i32) {
	idx := index
	run := GLYPH_RUN {
		fontFace     = t.chains[set].faces[face],
		fontEmSize   = px,
		glyphCount   = 1,
		glyphIndices = &idx,
		isSideways   = win.BOOL(false),
	}
	analysis: ^IGlyphRunAnalysis
	if hr := t.factory->CreateGlyphRunAnalysis(&run, 1.0, nil, .NATURAL_SYMMETRIC, .NATURAL, 0, 0, &analysis); !win.SUCCEEDED(hr) {
		return
	}
	defer analysis->Release()

	b: win.RECT
	if hr := analysis->GetAlphaTextureBounds(.CLEARTYPE_3x1, &b); !win.SUCCEEDED(hr) {
		return
	}
	gw = b.right - b.left
	gh = b.bottom - b.top
	left = b.left
	top = b.top
	if gw <= 0 || gh <= 0 {
		return nil, 0, 0, left, top // whitespace: advance only
	}

	cov = make([]u8, int(gw * gh) * 3)
	if hr := analysis->CreateAlphaTexture(.CLEARTYPE_3x1, &b, raw_data(cov), u32(len(cov))); !win.SUCCEEDED(hr) {
		delete(cov)
		return nil, 0, 0, left, top
	}
	return
}

// Test helper (no D3D device): compile the text shaders, so a headless run
// catches an HLSL error that would otherwise only surface as a failed text_init
// (a black window that never draws) at startup.
text_shaders_compile_ok :: proc() -> bool {
	vs, vok := compile_shader(TEXT_HLSL, "vs_main", "vs_5_0")
	if vs != nil {vs->Release()}
	ps, pok := compile_shader(TEXT_HLSL, "ps_main", "ps_5_0")
	if ps != nil {ps->Release()}
	return vok && pok
}

// Test probe (no D3D device needed): rasterize `r` at `px` and report the
// coverage size, whether any pixel is inked, and a checksum of the coverage
// itself. Verifies the glyph path produces real coverage — the pixels
// themselves still need a live eye.
//
// `sum` exists because the box alone is not a fingerprint of the FACE: Georgia
// Italic's 'W' at 24px rasterizes to the same 26x17 box as Georgia Regular's,
// so a test asserting "a different style has a different box" failed against a
// correctly-loaded italic. The position-weighted sum below differs whenever any
// pixel of coverage differs, which two different font files essentially always
// do — and unlike a plain byte sum it also separates two bitmaps that merely
// permute their coverage.
text_glyph_coverage_probe :: proc(t: ^Text, r: rune, px: f32, set := Font_Set.Doc) -> (w, h: int, inked: bool, sum: u64) {
	fset, face, gi := rune_face(t, r, set)
	cov, gw, gh, _, _ := glyph_rasterize(t, fset, face, gi, px)
	defer if cov != nil {delete(cov)}
	for b, i in cov {
		if b > 0 {inked = true}
		sum += u64(b) * u64(i + 1)
	}
	return int(gw), int(gh), inked, sum
}

// Shelf packer. Returns ok=false when the atlas is full; the caller then skips
// the glyph (rather than writing out of bounds) and asks for relief at the next
// frame boundary, which grows or recycles. A shelf allocator cannot free an
// individual rectangle, so relief is necessarily wholesale — affordable because
// the viewport-first rule bounds what has to come back to about one screen of
// glyphs. Per-glyph eviction would mean replacing the packer, and the measured
// capacity (see this file's header) says nothing is asking for that.
@(private)
atlas_pack :: proc(t: ^Text, w, h: i32) -> (x, y: i32, ok: bool) {
	PAD :: 1
	if w > t.atlas_w || h > t.atlas_h {
		return 0, 0, false // single glyph larger than the whole atlas
	}
	if t.pack_x + w + PAD > t.atlas_w {
		t.pack_x = 0
		t.pack_y += t.shelf_h + PAD
		t.shelf_h = 0
	}
	if t.pack_y + h > t.atlas_h {
		return 0, 0, false // atlas full
	}
	x = t.pack_x
	y = t.pack_y
	t.pack_x += w + PAD
	if h > t.shelf_h {
		t.shelf_h = h
	}
	return x, y, true
}
