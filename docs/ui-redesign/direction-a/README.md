# Direction A — Paper

Open `index.html` in a browser. Click **Screens** (bottom right) to jump to each of the 12 screens.
Ctrl+P or Ctrl+K opens the palette. Ctrl+F finds, Ctrl+H replaces, Ctrl+L shows matching lines,
Alt+X shows nearby lines, Alt+Z wraps, Ctrl+Alt+Z wraps logs at fields, Ctrl+M changes the Markdown
view, Ctrl+, opens Settings. A lone Alt tap opens the More menu, as a lone Alt opens a Windows menu
bar. The browser keeps Ctrl+N, Ctrl+W and Ctrl+Tab, so the prototype uses the **+** button and the
tab **×** for them.

## The idea in five sentences

Paper makes Newtpad feel like a sheet of paper that happens to open any file, in the line of iA
Writer and Typora. The page owns the window: one 40 px title bar holds the tabs, one **More** button
and the caption buttons, and there is no menu bar. Everything a menu bar did is in the More menu (one
short, grouped list) and in the command palette, which also switches tabs and goes to a line. The
footer is one quiet line that says only what a person needs (words or lines, file type, position)
and shows encoding and line endings only on hover or when they are unusual. Prose files sit in a
centred 76-column measure, the Markdown reading view is set in a serif, and colour is kept for state
(error, warning, found, selected), so code colouring is present but never sets the look.

## Type scale

| Use | Face | Size / weight | Colour |
|---|---|---|---|
| Chrome: tabs, menus, buttons, dialogs | Segoe UI Variable Text (Segoe UI fallback) | 13 px / 400; active tab 600 | text, text-2 |
| Footer, menu shortcuts, descriptions | Segoe UI Variable Text | 12 px / 400 | text-3 |
| Palette query | Segoe UI Variable Text | 15 px / 400 | text |
| Dialog and settings titles | Segoe UI Variable Display | 16–18 px / 600 | text |
| Document (all files) | Cascadia Mono (Consolas fallback) | 15 px, line height 1.75 | text |
| Markdown reading view: body | Cambria (Georgia fallback) | 17 px, line height 1.65 | text |
| Reading view h1 / h2 / h3 | Cambria | 2.0 / 1.45 / 1.2 em, 700 | text |
| Reading view code | Cascadia Mono | 0.85 em | text on hover fill |

Nothing in the chrome is monospace. Numbers in the footer use tabular figures so `Ln 9` → `Ln 10`
does not shift the row. The editor stays monospace in every direction: the editor is a fixed cell
grid (CLAUDE.md, ui-spec §9.1), and A does not change that. The serif lives where the grid does not:
the reading view.

## Colour tokens

| Token | Light (default) | Dark | Use |
|---|---|---|---|
| page | `#FBF9F4` | `#1D1B19` | the whole window: title bar, document, footer |
| raised | `#FFFFFF` | `#262320` | menus, palette, find card, dialogs |
| hover | `#F0ECE3` | `#2C2925` | hover fill, active tab, fields |
| press | `#E7E1D5` | `#35312C` | pressed fill |
| line | `#E6E0D4` | `#2F2B27` | the one hairline under the title bar; menu separators |
| line-2 | `#D6CEBF` | `#3E3833` | control borders |
| text | `#2B2722` | `#E4DDD2` | body |
| text-2 | `#665F55` | `#A69D90` | inactive tabs, secondary |
| text-3 | `#968D80` | `#7A7268` | footer, timestamps, hints, line numbers |
| accent | `#B0501C` | `#E38C5B` | caret, list marks, switches, primary button, matched letters |
| accent-wash | `#F5E6DA` | `#352A22` | the matching-lines band, the selected settings section |
| selection | `#E9DCCB` | `#3A332B` | text selection |
| danger | `#B3261E` | `#F08A7E` | log ERROR (plus a faint row tint), pattern errors |
| warn | `#8C6200` | `#E0B45C` | log WARN, an unusual encoding |
| find match / current | `#F6E3B4` / `#E8A64A` | `#4A3A22` / `#B9782F` | other hits / the current hit |
| json key / string / number | `#2B2722` 600 / `#4C7046` / `#A04F1E` | `#EDE6DB` 600 / `#A9C99C` / `#E3A579` | config files |

The neutrals are warm, as in ui-spec §1.2. Light is the default; dark is the same design.

## Spacing and radius

- 4 px base unit. Title bar 40, tab 28, footer 28, menu row 30, palette row 34, find card 34-px rows.
- Document padding 28 top, 32 sides. Prose files (Markdown, plain text) cap at 76 columns, centred.
  Logs, JSON and code use the full width.
- Radii: 5 for rows and small buttons, 7 for tabs, fields and segmented controls, 10 for floating
  surfaces (menus, palette, find card, dialogs, settings). Nothing larger.
- One hairline in the frame (under the title bar). The footer has no border; it is just quieter text.
- One soft shadow, only on things that float (menu, palette, find card, picker, dialog, toast).

## What happens to each existing control

| Today | In Paper |
|---|---|
| Menu bar File / Edit / View / Encoding / Help | **Dropped.** The **More** button (⋯, top right) opens one grouped menu: search field → New/Open/Save/Save as → Find/Replace/Matching lines/Go to line → Wrap, Field wrap, Markdown view, Text size − 100% + → Theme, Settings, Help. A lone Alt opens it. Every command is also in the palette. |
| "Commands Ctrl+P" item | **Dropped as a menu-bar item.** It becomes the search row at the top of the More menu. |
| `>_` tab-rail glyph | **Dropped.** The rail holds only tabs and **+**. |
| Seven status cells | **Replaced by a footer** of three to five quiet words: `340 lines` (or `135 words` for prose), `Not saved` when dirty, the file type, `Ln 1, Col 1`. Encoding and line endings appear on hover. A non-UTF-8 encoding shows always, in the warning colour. `Tab 4` and `50.4 KB` go (tab width lives in Settings; the size is in the tab tooltip). |
| Key hints everywhere | **Only where you learn keys:** right-aligned in menus and the palette, and in tooltips. None in the find card, none in the footer, none in banners. |
| Find bar buttons `Aa` `ab|` `.*` `↑` `↓` `Filter Ctrl+L` `✕` | A floating find card at the top right. Field with icon and `3 of 18`; up, down, an **Options** button, close. Options shows three labelled checkboxes: Match case, Whole words, Pattern (regex). A link under the field: *Show only lines with this text*. Replace adds one row: field, **Replace**, **All**. |
| Filter banner `FILTER 18 matching lines · context ±3 — Ctrl+L …` | A band in the accent wash: *Showing **18** of 340 lines that contain “**ERROR**”*, a **Show nearby lines** switch, and a **Show all lines** link. Original line numbers stay. Gaps read *21 lines hidden* on a hairline, not `-- 21 lines --`. |
| Markdown preview toggle (Ctrl+M only, mode in the status bar) | A visible three-way switch in the footer for Markdown files: **Write · Split · Read**. Ctrl+M still cycles. |
| Settings tab (keyboard only, mono, `< >`) | A settings **sheet** over the window, Typora-style: sections on the left (General, Appearance, Editor, Files, Advanced, About), rows with real switches, segmented buttons, selects and steppers. Mouse works everywhere. Changes apply at once. |
| Edit Theme / Keybindings / Colour Rules, Open … Folder (View menu) | Moved to **Settings → Advanced**. They still open as tabs. |
| File Type picker (palette-shaped, mono) | A small popover over the footer's file-type word: search field, *Detect automatically* (showing what it detects), then the list with a check on the current type. |
| Encoding menu | Click the encoding in the footer (hover shows it) → the same popover with the encodings. Line endings the same way. |
| Right-click menu | Same items, Paper style; when the click is on a word, *Find “ERROR”* and *Show only lines with “ERROR”* name it. |
| Save/discard question (Win32 message box) | An in-app dialog: *Save changes to Untitled?* — **Save…**, **Don’t save**, **Cancel**. |
| Status-bar notices | A toast at the bottom centre, with one action and a close button, for six seconds. |

## Interactions

- **Open a file:** drag it in, Ctrl+O, More → Open, or the palette. Nothing else changes.
- **Switch a tab:** click it, Ctrl+Tab, or type its name in the palette (open tabs are results).
- **Find:** Ctrl+F opens the card with the selection or the last term; Enter / Shift+Enter step;
  Esc closes and keeps the caret on the hit. Ctrl+L, or the link in the card, turns the same text
  into the matching-lines view.
- **Change the file type:** click the type in the footer → popover → pick. Or the palette: *Change
  file type*.
- **See the encoding:** hover the footer. If it is not UTF-8, it is always shown. Click it to reopen
  with another encoding.
- **Close a dirty tab:** the tab shows a dot instead of ×; hover turns it back into ×; a click asks
  the question in an in-app dialog. A clean tab closes at once with an *Undo* toast.

## Against docs/ui-spec (where Paper differs)

The full per-section table is in `../README.md`. Paper-specific points:

- **§0 "Menu bar ships visible"** — Paper reverses this. It is the main bet of this direction and the
  first question for the owner.
- **§2.5 Monaspace Argon for chrome** — replaced by Segoe UI Variable: it is on every Windows 11
  machine, costs 0 bytes, and is what a Windows user reads as "an app".
- **§9.3 serif body** — Paper brings the serif back for the reading view (the 2026-12-10 amendment
  moved it to Segoe UI for Obsidian parity). The owner must choose.
- **§13 status bar** — replaced by the footer rule *show the exception*.
- **§7.1 the `>_` entry point** — dropped; the More menu's search row and Ctrl+P replace it.

## Cost to build on the existing renderer

S = a day or less, M = 2–4 days, L = a week or more. Estimates subtract what exists.

| Screen / piece | Cost | Notes |
|---|---|---|
| Theme values, light default | S | Two theme files; §1's warm neutrals are already close. |
| Segoe UI Variable in the chrome | S | `ui_font_family` already selects a second atlas family. |
| Title bar: tabs + More + captions | S | Remove the menu-bar row and the `>_`; add one button. The dot-for-× swap is one circle quad. |
| More menu (one grouped dropdown, inline zoom row) | M | `menu_layout` draws one dropdown today; it needs a search row and an inline − / + row, each a new hit region through the same producer. |
| Footer with hover reveal | S | `status_bar_layout` with fewer cells and a visibility rule. The hover reveal is an opacity change on two cells. |
| Write / Split / Read switch | S | Three rects and text that call the existing Ctrl+M states. |
| Find card with Options | M | New floating geometry and its layout producer; checkboxes are small rects. |
| Matching-lines band, switch, gap rows | S | Text and rects; the §6dx row model does not change. |
| Prose measure (76 columns, centred) | S | A left offset on the grid; wrap column cap is already §8. |
| Reading view in a serif | S–M | The preview already shapes proportional text; it needs a third font family (Cambria is on every Windows install) and the size values. |
| Settings sheet with real controls | L | The settings tab takes no mouse today. Switches, segments, selects and steppers are new widgets, each needing a hit-test from one layout producer (§6j). A modal surface over the window is new. |
| Popover pickers (file type, encoding, line endings) | S | The File Type picker exists; anchor it to the footer word. |
| In-app dialog, toast | M | Questions are Win32 message boxes today. An in-app modal needs a modal state in the frame loop and focus between three buttons. |
| Shadows | S–M | §19's `softness` instance; without it, the 1 px ring alone still reads. |
| Icons | S | About eight, all simple strokes (×, +, ⋯, search, up, down, sliders, check). Drawable as line quads or baked once into the atlas. Paper needs the fewest icons of the three. |

What the renderer cannot do, and Paper does not ask for: blur, translucency over text, gradients,
real typographic features in the editor (ligatures, kerning on the grid), and animation beyond the
50 ms fade. The faint row tint on ERROR lines in the prototype is a gradient; in the product it is a
flat 6 % rect, or nothing.
