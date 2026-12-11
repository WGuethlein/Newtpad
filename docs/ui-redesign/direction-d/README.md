# Direction D — "Hearth"

C's structure with A's character, made after the owner's verdict on A, B and C. Open
`index.html` from disk. The **Screens** button (bottom right) jumps to the 13 screens and also
toggles light / dark, the accent and the menu row. Keys work as in A and C (Ctrl+P, Ctrl+F,
Ctrl+H, Ctrl+L, Alt+X, Alt+Z, Ctrl+Alt+Z, Ctrl+M, Ctrl+G, Ctrl+, , Ctrl+= / - / 0, Esc, a lone
Alt). With no parameters the prototype follows the Windows light / dark setting.

**Pictures for a phone** are in `shots/`: every screen in light and dark
(`<nn>-<screen>-<theme>.png`), four boards (`board-1-editor.png`, `board-2-menus.png`,
`board-3-settings-find.png`, `board-4-vs-c-and-a.png`) and one picture per question
(`q1-…` to `q4-…`).

**URL parameters** (for scripted screenshots):
`index.html?screen=<id>&theme=<light|dark>` opens that screen with its overlay already open.
Ids: `editor menu palette find filter fieldwrap md-split md-read settings filetype context notice
theme tokens`. Extra: `accent=clay|teal|amber`, `menu=merged|separate`, `tabs=card|underline`,
`status=quiet|hover|all`, `tab=0..3`. `theme` stands in for the Windows setting; the app's own
Theme setting stays "Follow Windows".

## The idea in five sentences

Newtpad keeps the shape a Notepad user knows from C: tabs at the top, File / Edit / View
always visible, a lone Alt opens the menus, and every fact in the footer is a button. It drops
what made C look like a copy of Windows: no Windows blue, no Fluent card settings, no tabs fused
to the bar, no Segoe Fluent glyphs and no Notepad dialog text. It takes A's calm in their place:
warm neutrals, one clay accent, Settings as a sheet over the dimmed editor, a footer that says
only the position and the file type until something is unusual. File / Edit / View move into the
title-bar row, so D has one row of chrome above the text, like A, but a visible menu, like C. The
Markdown preview is today's Obsidian-matched preview, unchanged, and nothing is in a serif unless
the user picks "Reading font: Serif".

## What came from where

| From C | From A | New in D |
|---|---|---|
| Tabs at the top, File / Edit / View visible, Alt opens File | Warm neutral palette, calm spacing, 13 px chrome text | Menus merged into the title-bar row (separate row is option B of Q2) |
| Menus with a few icons, submenus for Encoding, Line endings, File type, Theme | Settings as a centred sheet over the dimmed editor, nav on the left | Card tabs: a small raised card, detached from the bar, rounded on all four corners |
| Every footer fact is a button with a flyout | Footer with no border and no fill, text-3 | Footer rule between C and A: Ln/Col and file type always; indent, line endings, encoding on hover or when unusual |
| Dark palette (near-neutral `#1C1C1C` family), warmed a few points | Matching-lines band in the accent wash, sentence + switch + "Show all lines" | Clay accent `#B0542A` / `#E5946A`, Teal and Amber as alternates |
| Find card at the top right, Options as a menu of words | Find card's "Show only lines with this text" link | Own icon set: 20 line icons, 1.5 px stroke, round ends |
| Command search with icons and sections | Write · Split · Read switch in the footer for Markdown | Flat 3 px offset rect under floating surfaces instead of a soft shadow |
| | 76-column centred measure for prose source | Theme setting "Follow Windows / Light / Dark", default Follow Windows |
| | In-app save dialog, notice card | Own dialog text: "Save changes to Untitled?" · Save… / Close without saving / Cancel |

Nothing is taken from B.

### What "less like a native Windows app" means here, decision by decision

| Windows / C | D | Why |
|---|---|---|
| Windows blue `#005FB8` | Clay `#B0542A` | It is the colour of today's icon caret and close to the Markdown heading brown, so chrome and preview agree. Blue is the strongest "this is a Windows applet" signal. |
| Fluent menu: 14 px text, 32 px rows, 8 px corner, soft shadow | 13 px text, 30 px rows, 12 px corner, 1 px border + flat 3 px offset rect | Quieter and rounder. The flat lift is also what the quad renderer can draw without a blur. |
| Tabs fused to the bar with inverted corners (Notepad, Terminal) | A detached raised card, 8 px on all corners, 30 px | Distinct shape at a glance; two rects per tab, no corner-cut SDF. |
| Separate 36 px command bar | Menus in the 40 px title bar, 13 px `text-2` | Saves a row and makes the menu quieter. Trade-off: about 160 px less room for tabs, and a smaller drag area (Q2). |
| Settings as a tab of WinUI cards with icons | A's sheet: nav + plain rows, real controls, no icons | The owner liked A's settings modal. |
| Fluent InfoBar for matching lines | A's wash band, one sentence | InfoBar is a WinUI control and reads as a warning. |
| Segoe Fluent Icons | 20 own line icons, used only on ~14 menu rows and buttons | Works on Windows 10 too, and is ours. |
| Notepad's "Do you want to save changes to Untitled?" | "Save changes to Untitled?" with one plain sentence and a button that says what it does | Own words; "Close without saving" cannot be misread. |
| Every status cell always visible | Position and file type always; the rest on hover or when unusual | The owner called dense status cells coder-y. |

Kept on purpose because users rely on them: caption buttons at the top right with the red close
hover, Snap (HTMAXBUTTON, ui-spec §4.1), standard shortcuts, Alt and the access-key underlines,
right-click menus on the document, Ctrl+P for search.

## Colour tokens

Neutrals:

| Token | Light | Dark | Use |
|---|---|---|---|
| `frame` | `#F3F0EA` | `#201F1E` | Title bar, menu row, settings nav |
| `editor` | `#FCFBF8` | `#1C1B1A` | Document, footer |
| `raised` | `#FFFFFF` | `#2A2927` | Menus, palette, find card, sheet, dialog, active tab |
| `sunk` | `#F1EDE6` | `#242322` | Fields, segmented track, code |
| `hover` | `#ECE7DE` | `#302F2D` | Hover fill, open menu title |
| `press` | `#E3DDD1` | `#393735` | Pressed fill |
| `seg-on` | `#FFFFFF` | `#43413D` | Selected segment |
| `line` | `#E5E0D6` | `#33312F` | The one hairline under the title bar; separators |
| `line-2` | `#D5CEC1` | `#43413E` | Borders of floating surfaces and controls |
| `text` | `#2A2621` | `#F1EEE9` | Body |
| `text-2` | `#5F584E` | `#C3BEB6` | Menu titles, inactive tabs, secondary |
| `text-3` | `#8F877B` | `#959088` | Footer, hints, shortcuts, line numbers |
| `sel` | `#E8DECF` | `#3D372F` | Selection |
| `danger` | `#B3261E` | `#F08A7E` | ERROR, pattern error |
| `warn` | `#8A5D00` | `#E3B65E` | WARN, unusual footer fact |
| `mark` / `mark-cur` | `#F6E3B4` / `#E5A245` | `#54431F` / `#C08A2E` | Find hits / current hit |
| `log-row` | `#FBEDE9` | `#2B201D` | Flat tint on ERROR lines |
| `lift` | `rgba(60,44,28,.07)` 3 px down | `rgba(0,0,0,.28)` 3 px down | Flat offset rect under floating surfaces |
| `scrim` | `rgba(38,30,22,.34)` | `rgba(0,0,0,.50)` | Behind the sheet and dialogs |

Accent (one at a time; Q1):

| Accent | Light | Light wash | Dark | Dark wash |
|---|---|---|---|---|
| **Clay (proposed)** | `#B0542A` | `#F6E8DE` | `#E5946A` | `#3A2A21` |
| Teal | `#2B7A73` | `#E0EFEC` | `#6FC2B9` | `#1E3331` |
| Amber | `#94600A` | `#F7ECD5` | `#E9B457` | `#3A2F1C` |

Accent marks state only: caret, dirty dot, selected nav row, switches, primary button, matched
letters in the palette, the matching-lines wash, focus.

Markdown preview: **today's values, not D's** (measured from `today/07-md-preview-*.png`):
text `#3D372F` / `#D6CCBD` (dark is the anti-aliased peak, so approximate), headings `#8A5416` /
`#E5B57F`, muted `#6B6156` / `#A69B8B`, quote bar and task box `#A05A1E` / `#D99B62`, rules
`#DED8CC` / `#3A342E`. The prototype draws them on D's `editor` colour, which is within a few
points of today's page.

## Type scale

| Role | Face | Size / line | Weight |
|---|---|---|---|
| Settings section, dialog title | Segoe UI Variable Text | 18 / 24 (dialog 16 / 22) | 600 |
| Sheet nav title | Segoe UI Variable Text | 16 / 22 | 600 |
| Chrome body: menus, tabs, buttons, rows | Segoe UI Variable Text | 13 / 18 | 400 |
| Settings row label | Segoe UI Variable Text | 14 / 20 | 400 |
| Palette query | Segoe UI Variable Text | 15 / 20 | 400 |
| Caption: footer, shortcuts, descriptions | Segoe UI Variable Text | 12 / 16 | 400 |
| Editor | Cascadia Mono (Consolas) | 14 / 22.4 | 400 |
| Preview body (today's) | Segoe UI | 16 / 24 | 400 |
| Preview h1 / h2 / h3 (today's, Obsidian 1.618 / 1.462 / 1.318) | Segoe UI | 25.9 / 23.4 / 21.1 | 700 |

Sans everywhere. "Reading font: Sans / Serif" exists in Settings → Appearance, default Sans; Serif
switches only the preview body to Georgia. No default screen shows a serif. Footer numbers use
tabular figures.

## Spacing and radius

- 4 px base: 4, 8, 12, 16, 24, 32.
- Title bar 40 (with menus and tabs), tab 30, optional menu row 30, footer 28, menu row 30,
  palette row 34, find row 36, matching-lines band 40, settings sheet 800 × 560.
- Radius 4 (checkbox, chips), 6 (rows, buttons, fields), 8 (tabs, segmented), 12 (menus, palette,
  find card, pickers, sheet, dialog, notice). Nothing larger.
- One hairline in the frame (under the title bar). The footer has no border or fill.
- Floating surfaces: 1 px `line-2` border + the flat `lift` rect. No blur anywhere.

## Icons

20 icons on a 16 px grid, 1.5 px stroke, round caps and joins (the Tokens screen shows them):
plus, close (x), search, open, save, undo, redo, cut, copy, paste, replace, lines (matching
lines), go to line, wrap, options (sliders), settings (gear), theme, document, check, chevron
(down / up / right). They appear on: new tab, tab close, title-bar search, the find card, about
14 menu rows (New, Open, Save, Undo, Redo, Cut, Copy, Paste, Find, Replace, Show only matching
lines, Go to line, Word wrap, Search commands, Theme, Settings), the right-click menu and the
palette rows. Every other menu row has an empty icon column.

## What happens to each existing control

| Today | In D |
|---|---|
| `>_` glyph left of the tabs | Removed. The §16a icon (caret on paper, caret in the accent) takes its place. |
| Tab rail of pills + separate 30 px menu bar | One 40 px row: icon · File Edit View · tabs · + · search · captions. Option: menus on their own 30 px row (Q2). |
| Tab asterisk for dirty | An accent dot in the close slot; hover turns it into ×. |
| File / Edit / View / Encoding / Help | File / Edit / View (C's contents). Encoding → View ▸ Encoding and the footer. Help → Settings ▸ About. |
| "Commands Ctrl+P" | A search icon in the title bar and View ▸ Search commands…. |
| Seven mono status cells | Footer: Ln/Col and file type always; indent, line endings, encoding on hover; a non-UTF-8 encoding always, in `warn` with a dot; zoom only when not 100%; "Not saved" left when dirty; Write · Split · Read for Markdown. "Tab 4" and the file size go. |
| Find bar `Aa` `ab|` `.*` | Find card top right: field + count, up, down, Options (a menu of words), close; Replace row; "Show only lines with this text". |
| `FILTER … ±3` banner, `-- 63 lines --` | Wash band: "Showing 18 of 340 lines that contain "ERROR"", switch "Show nearby lines", "Show all lines", ×. Gaps read "21 lines hidden" on a hairline. |
| Markdown mode in the status bar, Ctrl+M only | Write · Split · Read segmented switch in the footer, View ▸ Markdown view, right-click. Ctrl+M still cycles. |
| Markdown preview | **Unchanged.** |
| Settings tab (keyboard only) | Sheet over the dimmed editor; General, Appearance, Editor, Files, Advanced, About; real switches, segments, selects, steppers. Theme: Follow Windows / Light / Dark. |
| File Type picker | Flyout above the footer's type: search, "Detect automatically", list with a check, one line on detection. Encoding, line endings, indent, zoom reuse it. |
| Right-click menu | Same items with icons on Cut/Copy/Paste/Find/Show only lines; names the word ("Find "ERROR""). |
| Win32 save message box | In-app dialog (see above). |
| Status-bar messages | Notice card at the bottom centre with a title, one line and one action. |

## Cost on the quad renderer

S ≤ 1 day, M 2–4 days, L ≥ 1 week. Assumes ui-spec §19's rect pipeline (per-corner radius,
1 px border, flat fill) exists; items marked **§19** cannot ship before it.

| Screen / piece | Size | Notes |
|---|---|---|
| Theme values, Follow Windows | S | Two theme files; Follow Windows reads `AppsUseLightTheme` and listens for `WM_SETTINGCHANGE`. |
| 1 · Title bar with menus + card tabs | M | Today's menu bar moves into the rail; card tab = rounded rect + border (**§19**); dirty dot = one circle. Hit-testing the merged row must keep HTCAPTION on the gaps (§4.1). |
| 2 · Menus with icons, 12 px corner, lift | M | `menu_layout` + an icon column; 20 icons baked into the atlas once; the lift is one extra flat rect (**§19** for the rounded corner). |
| 3 · Command search | S | The palette restyled: icon column, section heads, hint line. |
| 4 · Find card + Options menu | M | New floating layout producer; Options reuses the menu. |
| 5 · Matching-lines band + switch | S | Flat rects; the switch is two rounded rects (**§19**). |
| 6 · Field wrap | S | Unchanged behaviour. |
| 7 · Markdown split / read + footer switch | S | The preview is untouched; the segmented switch is three rects. |
| 8 · Settings sheet over dimmed editor | L | **§19 first**: a modal surface with a full-window scrim, and every control is new and mouse-driven (today's settings take no mouse). One layout producer per control (§6j). |
| 9 · Footer flyouts | S–M | The File Type picker exists; anchor it to footer items. Hover reveal is a per-frame visibility rule. **§19** for the rounded flyout. |
| 10 · Right-click menu | S | Same menu code as 2. |
| 11 · In-app dialog + notice | M | **§19** plus a modal state in the frame loop and focus between three buttons. Notice: one card, one timer. |
| 12 · Theme submenu | S | A submenu with three checks. |
| 13 · Tokens | — | Documentation only. |

Whole direction: about 3–4 weeks, the same order as C, because it is C's structure; the sheet
and the dialog are the two L/M items every direction shares.

## Questions for the owner

1. **Accent** — `shots/q1-accent-options.png`. A · Clay (proposed), B · Teal, C · Amber.
2. **Where File / Edit / View go** — `shots/q2-menu-row.png`. A · merged into the title bar,
   one row of chrome (proposed); B · their own quiet row under the tabs.
3. **Tab shape** — `shots/q3-tab-shape.png`. A · small raised card (proposed); B · no card, an
   accent line under the active tab.
4. **How much the footer shows** — `shots/q4-status-bar.png`. A · position and type, the rest on
   hover or when unusual (proposed); B · every fact, always, as in C.

## What I could not check

- The look of Segoe UI Variable at 13 px in the real D3D11 text path; the prototype uses the
  browser's text rendering.
- Today's dark preview text colour is the brightest anti-aliased pixel, not the theme value.
- No user test: like the README's other recommendations, this is judgment.
