# Newtpad UI redesign — three directions

Brief (the owner, 2026-12-10): *"change the UI, i somewhat like it overall but it's too coder-y, do
some research and give me some mockups, it needs to be a full change, menus, interactions, etc."*
Audience: general Windows users who replace Notepad. References: Obsidian / Typora / iA Writer and
Zed / Linear / Raycast. Deliverable: three clickable directions; the owner picks one or mixes.

## What is here

| Path | What |
|---|---|
| `today/` | 36 screenshots of v0.115.0 (dark and light) and `today/README.md`: what reads as coder-y, screen by screen. |
| `research.md` | How the reference apps and Windows 11 solve frame, menu, status, find, settings, palette, type, colour, icons, spacing; what users dislike in Notepad++ and the new Notepad. 68 cited URLs. |
| `direction-a/` | **Paper** — writing-first (iA Writer, Typora). `index.html` + `README.md`. |
| `direction-b/` | **Studio** — product tool (Zed, Linear, Raycast). `index.html` + `README.md`. |
| `direction-c/` | **Native** — Windows 11 Notepad done right, File Pilot density. `index.html` + `README.md`. |

## How to open the prototypes

Double-click any `direction-*/index.html`, or open it in a browser pane. Each file is self-contained:
no network, no fonts to download (Segoe UI Variable, Cambria, Cascadia Mono are Windows fonts).
Size the window to 1280×800 or 1920×1080.

- **Screens** button (bottom right in A and C, bottom left in B): jumps to each of the 12 screens.
  All three use the same content: `notes.md`, a 340-line `server.log` with 18 ERROR lines,
  `config.json`, and a modified Untitled tab.
- Real keys work: Ctrl+P (and Ctrl+K), Ctrl+F, Ctrl+H, Ctrl+L, Alt+X, Alt+Z, Ctrl+Alt+Z, Ctrl+M,
  Ctrl+G, Ctrl+, , Ctrl+= / Ctrl+- / Ctrl+0, Esc, and a lone Alt.
- The browser keeps Ctrl+N, Ctrl+W and Ctrl+Tab. Use the **+** button and the tab **×** instead.
- Click a tab, the menus, the palette rows, the footer / status items, the switches. Right-click
  the document. Close the Untitled tab to see the save question.

## One-page comparison

| | **A · Paper** | **B · Studio** | **C · Native** |
|---|---|---|---|
| Feels like | iA Writer, Typora | Zed, Linear, Raycast | Windows 11 Notepad, Terminal |
| Default theme | Light, warm paper `#FBF9F4` | Light, cool near-white `#FCFCFD` | Light, Fluent `#F3F3F3` frame / white page |
| Accent | Rust `#B0501C` (today's family) | Indigo `#5B5BD6` | Windows blue `#005FB8` |
| Chrome type | Segoe UI Variable 13 | Segoe UI Variable 13 / 12 | Segoe UI Variable 14 / 12 (Fluent ramp) |
| Reading view | **Serif** (Cambria 17) | Sans (Segoe UI 16) | Sans (Segoe UI 15) |
| Rows of chrome above the text | 1 (title bar with tabs) | 1 (top bar with tabs + search field) | 2 (title bar with tabs + File/Edit/View bar) |
| Menu | No menu bar. One **More (⋯)** menu + palette | No menu bar. **App mark** menu with File/Edit/View submenus + palette | **File / Edit / View** (Notepad's three) |
| Palette role | Fast route; search row in More | **The hub**: centre search field; file type, encoding, go-to-line are palette modes | Fast route ("command search") |
| Status | Quiet footer: words or lines, type, Ln/Col; encoding/EOL on hover or when unusual | Button row: Ln/Col, type; encoding/EOL on hover or when unusual | Full Notepad-style cells, each a flyout button |
| Key hints | Menus, palette, tooltips only | Menus, palette (key chips), tooltips | Menus, palette, tooltips |
| Icons | ~8 strokes, none in menus | ~35, in tabs, menus, palette, status | ~25 Fluent-style, in common menu rows and cards |
| Find | Floating card, Options checkboxes | Docked bar, icon toggles, Find \| Matching lines segment | Floating Notepad box, Options menu |
| Matching lines | Wash band, sentence + switch | Wash strip under the find bar + switch, gap pill | Fluent InfoBar + toggle switch |
| Settings | Sheet over the window (Typora) | Tab with nav + cards (Linear) | Tab with Fluent cards (Notepad) |
| Markdown views | Write · Split · Read switch in the footer | Icon toggle in the top bar | Three icon buttons in the menu bar |
| Developer surface (theme/keys/rules files, folders) | Settings → Advanced | Settings → Advanced | Settings → Advanced (expander) |
| Distance from today | Large (menu bar goes) | Largest (menu bar goes, palette becomes the hub, icons everywhere) | **Smallest** (same structure, restyled, two menus folded) |
| Rough build cost | ~3–4 weeks | ~4–5 weeks | ~3 weeks |
| Biggest risk | Menu-bar users cannot find things; the serif splits the type | Icon set and its size; feels like a dev tool again if overdone | Looks like a Notepad clone; less of its own character |

Costs are judgment, from each direction's README table (S ≤ 1 day, M 2–4 days, L ≥ 1 week), and
assume §19's SDF rect pipeline is built first. **All three share the two L items:** a settings page
that takes the mouse (today's takes none) and an in-app modal dialog (today's questions are Win32
message boxes).

## Recommendation: C · Native as the base, with two parts of A

**Build C's frame and menus, take A's footer rule and A's reading view.** The reasons, against the
five product principles:

1. **Speed everywhere.** All three are equally fast to draw. C wins on *speed to find things* for
   the stated user: a Notepad switcher already knows tabs-in-title-bar, File/Edit/View, the status
   bar and Notepad's save question (research §1–3, §12). A and B ask that user to learn a ⋯ menu or
   a palette first.
2. **Minimal modern UI.** C keeps one more row of chrome than A and B. That is the price of a
   visible menu, and ui-spec §0 locked "menu bar ships visible" because the owner lives in menus.
   A and B reverse that lock; C does not need to.
3. **Simplicity — fight options.** C *removes* the most: Encoding and Help leave the menu bar,
   developer files move to Settings → Advanced, the `>_` and "Commands Ctrl+P" go. It adds no new
   concept (no app mark, no mode pills).
4. **Personalisation at the edges.** Same in all three: theme, fonts, text size. A's serif reading
   view is the one edge option worth keeping, because it is what makes Markdown read as a document
   (ui-spec §9.3 original text).
5. **Small exe.** C and A need no font files (Segoe UI Variable, Cambria and Cascadia ship with
   Windows 11). C's icons are its weak point: Segoe Fluent Icons is Windows 11 only, so either ship
   ~25 hand-drawn stroke icons or show no icons on Windows 10. A needs ~8 icons; B needs ~35.

What to take from A: (a) **show the exception** in the status bar — C's always-on `UTF-8` and
`Unix (LF)` cells are exactly the "dense status cells" the owner called coder-y, and Zed and
research §3 support hiding the default; (b) **the serif reading view** and the 76-column prose
measure. What to take from B, if anything: its palette rows (sections, key chips, `:` and file-type
modes) are the best of the three palettes.

Uncertainty: this is judgment, not measurement. The real test is to show C and A to one or two
non-developer Notepad users for five minutes each. I did not do that.

## ui-spec, section by section

`docs/ui-spec/newtpad-ui-spec-v1.md` is the current target state. This is what the redesign keeps,
changes or drops, for all three directions unless a letter says otherwise.

| § | Section | Verdict | Why |
|---|---|---|---|
| 0 | How to use / locked decisions | **Change one lock** (A, B): "menu bar ships visible". C keeps it. "Conventions beat cleverness", motion 50 ms, WCAG AA: **keep**. | The owner's brief asks for a full change of menus; the lock was his. He must decide (question 1). |
| 1 | Theme files, new roles | **Keep** the role system and the nine new roles; **change values** per direction. A keeps §1's warm palette almost as is; B and C replace it with cool / Fluent neutrals. **Change the default** to light in all three. | Roles are what make a theme change cheap; the brief is about values and defaults. |
| 1.3 | Palette rules (one accent, five syntax hues, type does hierarchy) | **Keep.** All three use colour for state only and quiet syntax colours. | This is the rule that stops code colouring from setting the look. |
| 2.1–2.2 | Chrome and surface metrics | **Change.** 40 px title bar with tabs in all three; menu bar 30 → gone (A, B) or 36 (C); status 26 → 28 footer (A), 26 (B), 28 (C). Menu rows 28 → 30–32. | Fluent spacing (research §11) and fewer rows. |
| 2.3 | Editor metrics | **Keep** 16 px top padding (A uses 28), caret 2 px, scrollbar 8 px. | Already right. |
| 2.4 | Radii, max 8 | **Keep** in B and C (8 max). **Change** in A to 10 for floating surfaces. | A wants a softer, paper-like feel; still no 16 px "slop" radii (§21). |
| 2.5 | Type: Monaspace Argon chrome, Neon document | **Drop Argon; keep a mono document font.** Chrome becomes Segoe UI Variable in all three. Document stays Cascadia Mono / Consolas (grid). | Argon is still a monospace-family voice in the chrome — the single most coder-y thing in today's shots. Segoe UI Variable is free on Windows 11 and reads as "an app". The grid rule (§9.1) keeps the editor mono. |
| 3 | DPI checklist | **Keep** in full. | Unchanged by any direction. |
| 4.1 | Owning the caption area | **Keep** in full (HTMAXBUTTON for snap layouts, system menu, DWM corners). | Research §1 confirms it is what Windows users notice first. |
| 4.2 | Tabs | **Keep** reserved dirty slot, middle-ellipsis, close on hover, middle-click, no tear-off. **Change** the dirty marker from an asterisk to a **dot that turns into ×** on hover (all three). **Change** inline Save · Discard · Cancel in the rail to an in-app dialog. | The dot is Notepad's and Zed's convention (research §1, §3). The inline rail prompt is clever, not conventional. |
| 5 | Narrow-window drop order | **Keep** the idea and the 318 × 240 floor; **re-derive** the steps per direction (A drops footer words, then More stays; C collapses File/Edit/View to ☰ last). | Same logic, different controls. |
| 6 | Menus | **Keep** the check gutter, no "Toggle" verb, disabled-reason text, Alt underlines, live values in labels, 5 px highlight inset. **Change** structure: A one More menu; B app-mark menu with submenus; C File/Edit/View with Encoding as a View submenu. **Change** the keyboard highlight from a solid accent slab to the hover fill + accent text. | Today's orange keyboard slab is louder than the text (today/02). |
| 7 | Command palette | **Keep** fuzzy ranking, recency, `:` for go-to-line, open tabs as results, "every command is also in a menu". **Drop** the `>` prefix and the tabs-first default: bare text searches tabs *and* commands; empty shows Recent + Open tabs. **Change** the row: no category column in A and C; key hint right. | The `>` prefix is a VS Code habit a Notepad user lacks (today/03). |
| 7.1 | `>_` entry point and "Commands Ctrl+P" item | **Drop** both. A: search row in the More menu. B: the centre search field. C: Ctrl+P plus the command search in Edit / a search icon. | `>_` is a shell prompt — the first coder-y signal in every screenshot. |
| 8 | Editor surface | **Keep.** **Add** A's 76-column centred measure for prose files (§8's 100-column wrap cap becomes 76 and centred for .md/.txt). | Typora/iA-style comfort for notes; logs stay full width. |
| 9.1–9.2 | Preview grid and support list | **Keep.** | Behaviour, not look. |
| 9.3 | Preview type scale (amended 2026-12-10 to Segoe UI) | **A: change back to serif** (Cambria). B, C: keep the amended sans. | Owner's question 5. |
| 9.4 | Split rules | **Keep.** **Change** Ctrl+M's only visible cue (a status-bar label) to a visible three-way control in each direction. | A general user will not discover Ctrl+M. |
| 10 | Table view | **Keep** values; restyle with each direction's tokens. Not prototyped. | Out of the brief's screens. |
| 11 | Settings and tab-screens | **Keep** the grouping, live apply, "rows pad", breadcrumb for sub-screens. **Change** the interaction to mouse-first real controls (switch, segmented, select, stepper) in all three, and the help line of keys goes. **Change** container: A a sheet; B, C a tab. **Move** theme/keys/rules files and folders to an *Advanced* group. **Drop** the Interface font setting (fight options; Segoe UI Variable is the product's voice). | Today's settings look like a config file (today/08). |
| 11.1 | Font screen | **Keep**, re-styled; it is reached from Settings → Text font. | It already says why proportional fonts are not offered. |
| 12 | Find, Replace, Filter | **Keep** count next to the field, current vs other hits, invalid regex inline, original line numbers, selection seeds the search, Esc behaviour. **Change** the toggles from glyphs (`Aa` `ab|` `.*`) to **words** in A and C (Options), icons with tooltips in B. **Change** the filter band text from `FILTER … ±3` caps to a sentence, and gaps from `-- 63 lines --` to "63 lines hidden". | Glyph toggles and grep syntax are the find bar's coder-y part (today/04, 05). |
| 13 | Status bar | **Change.** A, B: show the exception (encoding and line endings only on hover or when unusual); C: full cells. All: every item is a button; save confirmation and errors move to a toast/notice. **Drop** `Tab 4` and the file size from the bar. | Research §3 (Zed, Notepad); today/01. |
| 14 | 10 GB filter | **Keep** in full; the progress hairline sits at the bottom of each direction's filter band. | Behaviour. |
| 15 | Empty tab | **Keep**, but the three hints drop their key names except one: "Type, or drop a file here · Ctrl+O to open". | Fewer key hints. |
| 16 | Icon | **Keep 16a, caret on paper.** C draws it in the title bar. Re-colour per direction's accent (rust A, indigo B, blue C). | It already says "type here" with no letter. |
| 17 | Themes and colour rules | **Keep.** The contrast warning becomes a notice/toast instead of a status-bar takeover. | Behaviour. |
| 18 | Motion, focus, accessibility | **Keep** in full (50 ms, focus ring on keyboard only, AA, 24 px targets). | Unchanged. |
| 19 | Rendering pipeline | **Keep, and build it first.** Every direction needs §19's rounded rects, per-corner radii, hairlines and the one soft shadow. | It is the prerequisite for all three. |
| 20 | Build order | **Change** steps 3, 5, 8, 9 to the chosen direction; insert "icon atlas" before menus for B and C, and "in-app modal" before settings for all. | Dependencies change. |
| 21 | Anti-slop constraints | **Keep** in full. All three obey it: one accent, no gradients, no blur, no glow, shadows on floating surfaces only. | It is the guard rail for this redesign. |

## Five questions for the owner

1. **The menu bar.** Keep a visible File / Edit / View bar (C), or replace it with one menu button
   plus the palette (A's ⋯, B's app mark)? This reverses your own ui-spec §0 lock if you pick A or B.
2. **The status bar.** Always show every fact (C: position, type, zoom, line endings, encoding), or
   show only what is unusual and reveal the rest on hover (A, B)?
3. **Character.** Which accent and default do you want the product to be known by: warm paper and
   rust (A, today's family), cool neutral and indigo (B), or Windows grey and Windows blue (C)?
   Light by default in all three — is that right, or should the default follow Windows?
4. **Icons.** Are icons in tabs, menus and the palette worth an icon set and its cost (B ~35, C ~25,
   A ~8), given Segoe Fluent Icons is Windows 11 only?
5. **Reading and settings.** Should the Markdown reading view be a serif (A) or stay Segoe UI (B, C,
   today), and should Settings be a sheet over the window (A) or a tab (B, C)?

## Direction D · Hearth (after the owner's verdict)

The owner's verdict on A, B and C: C and A look best, but C looks too much like Windows; take C's
menus and top, A's settings sheet and overall feel, C's dark mode; dark/light should follow
Windows; nothing from B; no serif by default; keep today's Obsidian-matched Markdown preview.

`direction-d/` is that mix: C's structure (tabs at the top, a visible File / Edit / View, menus
with a few icons, footer facts that are buttons) with A's character (warm neutrals, a clay
accent, Settings as a sheet over the dimmed editor, a quiet footer). File / Edit / View move into
the title-bar row, so there is one row of chrome. It is not Windows-native: no Windows blue,
detached card tabs, its own 20 line icons, 12 px menu corners with a flat lift instead of a
shadow, its own dialog text. The theme defaults to Follow Windows; the reading font defaults to
Sans; the preview is today's, unchanged.

- Prototype: `direction-d/index.html` (13 screens, the 13th is Tokens; URL parameters for
  screenshots).
- Pictures: `direction-d/shots/` — each screen light and dark, four boards
  (`board-1-editor.png`, `board-2-menus.png`, `board-3-settings-find.png`,
  `board-4-vs-c-and-a.png`), and `q1`–`q4` for the four open questions (accent, menu row, tab
  shape, footer).
- Rough build cost: about 3–4 weeks, the same order as C; the settings sheet and the in-app
  dialog need ui-spec §19's rect pipeline first.
