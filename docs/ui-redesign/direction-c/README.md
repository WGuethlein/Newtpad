# Direction C — "Native"

Open `index.html` from disk in any browser. Use the **Screens** button (bottom right) to jump
to each of the 12 screens. Press Ctrl+P, Ctrl+F, Ctrl+H, Ctrl+L, Alt+X, Ctrl+M, Alt+Z,
Ctrl+Alt+Z, Ctrl+, and a lone Alt as you would in the product. The browser keeps Ctrl+N, Ctrl+W
and Ctrl+Tab, so the prototype uses the `+` button, the tab `×` and clicks for those.

## The idea in five sentences

Newtpad looks like the Notepad that ships with Windows 11, so a Notepad user knows every control
on the first day. The tabs sit in the title bar, the menu is File, Edit and View, and the status
bar at the bottom tells you the position, the file type, the zoom, the line endings and the
encoding. Every one of those status cells is a button that opens a small flyout, so the facts
are also the controls. Everything is denser and faster than Notepad: 32 px rows, no animation
beyond a 50 ms fade, no Copilot, no account, no ribbon. The extra power (matching lines, field
wrap, the Markdown views, the command search) lives inside these familiar places, not in new
chrome.

## Type scale

| Role | Face | Size / line | Weight |
|---|---|---|---|
| Page title (Settings) | Segoe UI Variable Text | 28 / 36 | 600 |
| Dialog title | Segoe UI Variable Text | 20 / 28 | 600 |
| Body: menus, dialogs, settings rows, find box | Segoe UI Variable Text | 14 / 20 | 400 |
| Group header (Settings) | Segoe UI Variable Text | 14 / 20 | 600 |
| Caption: tab labels, status bar, accelerators, descriptions | Segoe UI Variable Text | 12 / 16 | 400 |
| Editor | Cascadia Mono (fallback Consolas) | 14 / 21 | 400 |
| Markdown preview body | Segoe UI Variable Text | 15 / 24 | 400 |
| Preview h1 / h2 / h3 | Segoe UI Variable Text | 28 / 20 / 16 | 600 |

Nothing in the chrome is monospace. Numbers in the status bar use tabular figures so `Ln 9`
to `Ln 10` does not shift the row.

## Colour tokens

| Token | Light | Dark | Use |
|---|---|---|---|
| `frame` | `#F3F3F3` | `#202020` | Title bar, dialog footer, settings page |
| `surface` | `#F9F9F9` | `#272727` | Active tab, command bar, status bar |
| `editor` | `#FFFFFF` | `#1C1C1C` | Document surface |
| `card` | `#FFFFFF` | `#2B2B2B` | Menus, flyouts, settings cards, dialogs |
| `hover` | `#F0F0F0` | `#2F2F2F` | Hover fill on surface and card |
| `hover-frame` | `#E9E9E9` | `#2D2D2D` | Hover fill on the title bar |
| `stroke` | `#E5E5E5` | `#333333` | The 1 px separator everywhere |
| `stroke-2` | `#D1D1D1` | `#3D3D3D` | Control and flyout borders |
| `text` | `#1A1A1A` | `#FFFFFF` | Primary text |
| `text-2` | `#5D5D5D` | `#C5C5C5` | Secondary text, accelerators |
| `text-3` | `#8A8A8A` | `#9A9A9A` | Timestamps, hints, disabled |
| `accent` | `#005FB8` | `#60CDFF` | Focus underline, toggles, primary button, selected row bar |
| `on-accent` | `#FFFFFF` | `#003049` | Text on accent |
| `info-bg` / `info-stroke` | `#EFF6FC` / `#C7DDF2` | `#1A2A35` / `#24425A` | Matching-lines InfoBar |
| `sel` | `#CCE4F7` | `#264F78` | Text selection |
| `danger` | `#C42B1C` | `#FF99A4` | ERROR level, close-button hover (`#C42B1C` both) |
| `warn` | `#9D5D00` | `#FCE100` | WARN level, unusual-encoding cell |
| `mark` / `mark-cur` | `#FFF1B8` / `#F7C948` | `#5C4A12` / `#C79A1E` | Find matches / current match |

The accent is fixed Windows blue. Reading the user's system accent colour is possible later
(one registry value), but a fixed value keeps the contrast checked.

## Spacing and radius rules

- 4 px grid. Rows are 32 px in menus and flyouts, 36 px in the command search, 40 px in the
  find box. Title bar 40 px, command bar 36 px, status bar 28 px.
- Radius 4 px on controls (buttons, fields, settings cards, InfoBar). Radius 8 px on surfaces
  that float (menus, flyouts, find box, dialog, notification) and on the top corners of a tab.
  Nothing larger.
- Floating surfaces have a 4 px inner padding, a 1 px `stroke-2` border and one soft shadow.
  Nothing else has a shadow.
- Caption buttons are 46 × 40. Close hover is `#C42B1C` with white glyph.
- Hit targets are 24 px minimum (tab close 24 × 24, icon buttons 32 × 28).

## What happens to each existing control

| Today | In C |
|---|---|
| Menu bar File / Edit / View / Encoding / Help, under a separate tab rail | One 36 px command bar under the tabs: **File, Edit, View** only. Encoding becomes View ▸ Encoding and the status cell. Help becomes Settings ▸ About and the "Check for updates" button there. |
| "Commands Ctrl+P" at the right of the menu bar | A search icon at the right of the command bar, and View ▸ Search commands… (Ctrl+P). |
| `>_` glyph left of the tabs | Removed. The 16 px app icon (ui-spec §16a, caret on paper) takes its place. |
| Seven status cells, mono, padded | Seven cells in Segoe UI 12 px with tabular figures: `Ln, Col` · lines · size on the left; file type · zoom · line endings · encoding on the right. Every right cell is a button that opens a flyout. A non-UTF-8 encoding shows in `warn`. "Tab 4" is gone from the bar (it is in Settings). Mode text such as "Markdown Split (Ctrl+M)" is gone: the mode shows as the pressed icon in the command bar. |
| Key hints in find bar, settings help line, palette footer, status bar | Only in menus, the command search and tooltips, right-aligned in `text-2`. No hint text anywhere else. |
| Find bar buttons `Aa` `ab|` `.*` `↑ ↓` `Filter Ctrl+L` `✕` | A floating find box at the top right (Notepad's place). Expand chevron, field, "3 of 18", up, down, an Options button (sliders icon) and close. Options is a small menu with words: Match case, Match whole word, Use regular expressions, and Show only matching lines. |
| Replace row with text hints | Second row of the find box: Replace field, "Replace", "Replace all". |
| `FILTER  18 matching lines · context ±3 — Ctrl+L shows the whole file` banner | A Fluent InfoBar: "Showing 18 of 340 lines that contain ERROR." + a toggle switch "Show nearby lines" + "Show all lines" + close. Original line numbers stay in a gutter. `-- 63 lines --` becomes a thin rule with "63 lines hidden". |
| Markdown preview toggle (Ctrl+M only, mode named in status bar) | Three icon buttons (Source, Split, Preview) on the command bar, shown only for Markdown files. Ctrl+M still cycles. Also View ▸ Markdown view and the right-click menu. |
| Settings tab with key-help line and `< >` values | Still a tab, but Windows 11 Settings-style: title, groups, one card per setting with an icon, a description and a real control (toggle switch, combo, stepper, radio list for the theme). Mouse works everywhere. Advanced files (theme, keys, colour rules, folders) are in one collapsed card. |
| File Type picker (palette-shaped, with a key-hint footer) | A flyout above the "Log" status cell: search box, "Detect automatically", the list with a check on the current type, one line that explains detection. Also View ▸ File type. |
| Right-click menus (mono, no icons) | Windows 11 context menu: 8 px radius, 16 px line icons, 32 px rows, accelerators right. Same commands as today, plus "Find "ERROR"" and "Show only lines with "ERROR"" for the word under the pointer. |
| Save/discard modal (OS message box) | A ContentDialog drawn by Newtpad, with Notepad's exact words: "Do you want to save changes to Untitled?" — Save / Don't save / Cancel. |
| Status-bar messages ("Saved", errors) | A notification card at the bottom right with an icon, a title, one line and an optional action. Errors stay until dismissed. |

## Interactions

- **Open a file:** File ▸ Open… (Ctrl+O), File ▸ Open recent ▸, or drop a file on the window.
- **Switch a tab:** click it; Ctrl+Tab and Ctrl+PgDn cycle; the command search lists open tabs
  first. Middle-click closes a tab. A dirty tab shows a dot where the close `×` is; hover shows
  the `×`.
- **Find:** Ctrl+F opens the box at the top right with the selection in it. Enter and Shift+Enter
  step. The chevron or Ctrl+H adds the Replace row. Options holds case, whole word and regular
  expressions. Ctrl+L or Options ▸ Show only matching lines turns the same search into the
  matching-lines view.
- **Change the file type:** click the type cell ("Log") in the status bar, type to filter, Enter.
  Or View ▸ File type ▸.
- **See the encoding:** it is always the last status cell. Click it to reopen the file with
  another encoding. Line endings are the cell beside it.
- **Close a dirty tab:** the ContentDialog asks. Esc is Cancel. Enter is Save.
- **Alt:** a lone Alt shows the mnemonic underlines and opens File. Alt+F, Alt+E, Alt+V open
  each menu; Left and Right move between them.

## Against docs/ui-spec

- **§2.1 / §4 shell (40 px rail with pills, 30 px menu bar, 26 px status bar):** changed. Tabs
  are Terminal/Notepad tabs that join the command bar, not pills. The menu bar is 36 px and has
  three menus plus icons. Status bar 28 px.
- **§2.5 type (Monaspace Argon chrome, Neon accelerators):** changed to Segoe UI Variable for all
  chrome, Cascadia Mono for the document. The "mono so Ctrl+ columns align" rule is dropped:
  accelerators are right-aligned, so they do not need to align on characters.
- **§1 palette (warm neutrals, amber accent):** changed to Fluent neutrals and Windows blue. The
  role names and the "one accent, state only" rule are kept.
- **§6 menus:** kept — check gutter on every row, no "Toggle" verbs, reasons on disabled rows,
  measured width, 4 px inset highlight. Changed: three menus instead of five, icons on common rows.
- **§7.1 `>_` entry point:** dropped. The search icon and Ctrl+P replace it.
- **§12 find bar at the top, full width:** changed to a floating box at the top right (Notepad's
  place); the "words, not glyphs" intent is kept by moving the toggles into a labelled menu.
- **§13 status bar:** kept as clickable cells; "Saved" moves to the notification.
- **§11 settings as a tab:** kept; the rows become cards.
- **§16a icon:** kept and used as the title-bar icon.
- **§2.4 radii, §18 motion, §19 one SDF rect pipeline:** kept.

## Cost on the existing renderer

| Screen | Size | Notes |
|---|---|---|
| Title bar with tabs | M | Rects with per-corner radii (top 8, bottom 0) are in §19's `Rect_Instance`. The small inverted corners where the active tab meets the bar need two extra quads per tab with a corner-cut SDF, or can be dropped (Notepad at 100% barely shows them). |
| Command bar (File / Edit / View + icons) | S | The current menu bar, with two menus removed and three icon buttons added. |
| Fluent menus and context menu | M | Today's `menu_layout` plus an icon column. Icons need an icon font in the glyph atlas: Segoe Fluent Icons ships with Windows 11 only, so Windows 10 needs Segoe MDL2 Assets (different glyphs) or a small set of hand-drawn stroke icons. That choice is the main risk of C. |
| Command search | S | The palette restyled: an icon column, section headers, accent underline on the field. |
| Find box | M | New floating geometry and a new layout producer; the Options menu reuses the menu code. |
| Matching-lines InfoBar + toggle switch | S | The banner as a rounded rect. A toggle switch is two rounded rects and a circle. |
| Field wrap, Markdown split | S | No change in behaviour. The view icons are three icon buttons. |
| Settings as cards | M | New layout for the rows (card, icon, two text lines, a control). Today's settings take no mouse; C needs hit-testing for every control. |
| Status bar flyouts | S | The File Type picker exists; the encoding, line-ending and zoom flyouts reuse it. |
| ContentDialog | M | Today the save question is an OS message box. Drawing our own means a modal state in the frame loop and keyboard focus between three buttons. |
| Notification | S | One card, one timer. |
| Light and dark | S | Two theme files. |

What the quad renderer cannot do, and what C does instead: no Mica or acrylic, so the frame is
flat `#F3F3F3` / `#202020` (Notepad without Mica looks the same). No real blur shadow: the menu
shadow is §19's single soft instance. No Windows system accent colour in v1. No reveal-highlight
or pointer-following effects.
