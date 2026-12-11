# Direction B — Studio

Open `index.html` in a browser. Click **Screens** (bottom left) to jump to each of the 12 screens.
Ctrl+P or Ctrl+K opens the palette, Ctrl+F finds, Ctrl+H replaces, Ctrl+L shows matching lines,
Alt+X shows nearby lines, Ctrl+M changes the Markdown view, a lone Alt opens the app menu.
The browser keeps Ctrl+N, Ctrl+W and Ctrl+Tab, so the prototype uses the **+** button and the tab
**×** for them.

## The idea

Studio makes Newtpad look like a current product tool (Zed, Linear, Raycast), not a terminal.
All chrome fits in one 40 px top bar: an app mark, compact tabs with file-type icons, a search
field in the centre, and two icons. The search field is the command palette, and the palette is
the hub: commands, open tabs, go to line, file type and encoding all live in it. There is no menu
bar; the app mark opens one short menu with File, Edit and View as submenus for people who browse.
The status bar is a row of buttons that shows only what is unusual (Zed's rule).

## Type scale

| Use | Face | Size / weight | Colour |
|---|---|---|---|
| Chrome: tabs, menus, buttons | Segoe UI Variable Text (Segoe UI fallback) | 13 px / 400 | text, text-2 |
| Secondary: categories, descriptions, status bar | Segoe UI Variable Text | 12 px / 400 | text-2, text-3 |
| Group headers in menus and palette | Segoe UI Variable Text | 11.5 px / 600 | text-3 |
| Palette query | Segoe UI Variable Text | 15 px / 400 | text |
| Settings page title | Segoe UI Variable Display | 20 px / 600 | text |
| Key chips | Segoe UI | 11 px / 400 | text-2 on kbd |
| Document | Cascadia Mono (Consolas fallback) | 14 px, line 1.6 | text |
| Markdown preview body | Segoe UI | 16 px, line 1.65 | text |
| Preview h1 / h2 / h3 | Segoe UI | 1.85 / 1.4 / 1.15 em, 700 / 650 / 650 | text |
| Preview code | Cascadia Mono | 0.85 em | text on hover fill |

Nothing in the chrome is monospace. Mono is for the document and for code only.

## Colour tokens

| Token | Light (default) | Dark | Use |
|---|---|---|---|
| page | `#FCFCFD` | `#0F1012` | document, settings body |
| chrome | `#F5F6F8` | `#141518` | top bar, find bar, status bar |
| raised | `#FFFFFF` | `#1B1C20` | menus, palette, cards, active tab |
| hover | `#ECEDF1` | `#212328` | hover fill |
| press | `#E2E4EA` | `#2A2C32` | pressed fill |
| line | `#E4E6EB` | `#26282D` | hairlines, card borders |
| line-2 | `#D3D6DD` | `#33363D` | control borders |
| text | `#1C1E22` | `#E8E9EC` | body |
| text-2 | `#5B606B` | `#A0A4AD` | inactive tabs, secondary |
| text-3 | `#8A909C` | `#6B707A` | hints, timestamps, line numbers |
| accent | `#5B5BD6` | `#8B8CF6` | caret, selection state, primary button, dirty dot |
| accent-wash | `#EEEEFC` | `#23234A` | selected palette row, filter strip, active toggle |
| accent-text | `#4646B8` | `#A9AAFA` | accent text on page or wash |
| selection | `#DCDCF8` | `#2C2D58` | text selection |
| danger | `#D93036` | `#E5484D` | log ERROR, close hover is Windows red `#C42B1C` |
| warn | `#B07A12` | `#D9A23B` | log WARN, unusual encoding |
| json string | `#2F855A` | `#7CC79A` | strings |
| json number | `#B4531F` | `#E8A06E` | numbers, true/false/null |
| json key | `#4646B8` | `#A9AAFA` | keys |
| find match | `#FCE7A8` | `#4A3F1C` | other hits; current hit is accent |

One accent, and it marks state only. Neutrals are cool and low-chroma.

## Spacing and radius

- 4 px grid. Bars are 40 px (top, find), 32 px (filter strip), 26 px (status).
- Controls are 28 px tall; menu rows 30 px; palette rows 36 px; icon buttons 28 × 28.
- Radii: 4 px key chips, toggles, menu rows; 6 px tabs, fields, buttons; 8 px menus, palette,
  cards, modal; 10 px toast. Nothing larger.
- Floating surfaces (menus, palette, toast, modal) get one soft shadow plus a 1 px ring. Nothing
  else has a shadow. No blur, no transparency over text, no gradients.
- Icons: 16 px line icons, 1.5 px stroke, round caps (Lucide style, ui-spec §16 direction). Status
  bar icons 14 px.
- Motion: 50 ms opacity fade on menus and the palette. Nothing else moves.

## What happens to each existing control

| Today | In Studio |
|---|---|
| Menu bar File / Edit / View / Encoding / Help | Gone. The **N** app mark opens one menu: File ›, Edit ›, View › (cascading submenus), Search commands, Dark theme, Settings, Help. A lone Alt opens it. Encoding moves into View and the status bar. |
| "Commands Ctrl+P" menu-bar item | Becomes the centre search field "Search or run a command  Ctrl K". Ctrl+P also opens it. |
| `>_` glyph left of the tabs | Gone. The app mark takes its place; the search field takes its job. |
| Tabs | Compact 28 px tabs with a 16 px file-type icon (document, list for logs, braces for JSON). Dirty = accent dot in the close slot; × on hover. Active tab = raised fill + hairline ring. |
| Status cells (7 fixed cells) | A row of buttons. Always: Ln/Col (opens go to line), file type with icon (opens the file-type picker). Only when it matters: selection count, "Matching lines", "Unsaved", zoom when not 100 %, encoding when not UTF-8 (warn colour). Line endings and UTF-8 show on hover of the bar. |
| Key hints everywhere | Only in places that teach: menu rows and palette rows, as key chips on the right. Not in the find bar, not in the status bar, not in banners. Tooltips carry the rest. |
| Find bar `Aa ab\| .* ↑ ↓ Filter Ctrl+L ✕` | One docked bar under the top bar: field with live count (`3/26`), three icon toggles with tooltips (match case, whole word, pattern), previous / next, a segmented **Find \| Matching lines** control, Replace…, close. Replace adds a second row with Replace and Replace all. |
| Filter banner `FILTER 18 matching lines · context ±3 — Ctrl+L shows the whole file` | A 32 px strip in accent wash: "18 of 340 lines match", a **Nearby lines** switch, "Esc to show all lines". Gaps are a hairline with a small pill "21 hidden lines", not `-- 21 lines --`. Original line numbers stay. |
| Preview toggle (Ctrl+M only, mode named in the status bar) | Three icon buttons in the top bar (source, split, preview), shown only for Markdown files. Ctrl+M still cycles. |
| Settings tab (keyboard list) | Still a tab, with a sliders icon. Inside: a left nav (General, Appearance, Editor, Files, Advanced, About) and cards of rows with real controls: switches, segmented buttons, select buttons, steppers. Mouse works everywhere. |
| View menu developer items (Edit theme, keybindings, colour rules, folders) | Settings › Advanced, as a list of links that open the files as tabs. |
| File Type picker | The palette in a mode: a "File type" pill in the input, "Detect from content" first, the current type ticked. Typing `#` in the palette enters the same mode. Encoding and line endings use the same mode. |
| Right-click menus | Same items, new look: 16 px icons, key chips, 8 px radius, "Find “ERROR”" and "Only lines with “ERROR”" use the word under the click. |
| Notices and questions | Notices: a card at the bottom right with an icon, the text and one action. The save question is a small modal with Cancel, Don't save, Save (primary, default). |

## Interactions

- **Open a file:** app mark › File › Open file…, or Ctrl+O, or drop a file on the window.
- **Switch a tab:** click it; or Ctrl+K and type part of the name (open tabs rank above commands).
- **Find:** Ctrl+F. Type; the count updates live; Enter / Shift+Enter step. Click **Matching lines**
  (or Ctrl+L) and the same query shows only matching lines. Esc closes and keeps your place.
- **Change the file type:** click the file type in the status bar, or type `#` in the palette.
- **See the encoding:** hover the status bar. If it is not UTF-8 it is always shown, in warn colour.
- **Close a dirty tab:** click the dot. The modal asks Save / Don't save / Cancel. Enter saves.
- **Change the theme:** app mark › Dark theme, or Settings › Appearance.

## Against docs/ui-spec (only where Studio differs; the full table is in the top-level README)

- **§1 theme files:** keep the role list and the rules (one accent, state only; five syntax hues).
  Change the values: cool neutrals instead of warm, indigo instead of amber.
- **§2.5 type:** change. Segoe UI Variable for chrome instead of Monaspace Argon; Cascadia Mono
  for the document. One fewer bundled font, because Segoe ships with Windows.
- **§4 shell:** change. One 40 px bar, no 30 px menu bar; menu bar setting dropped.
- **§6 menus:** keep the rules (check gutter, no "Toggle", reason on disabled rows, live values);
  move them into the app menu's submenus.
- **§7 palette:** keep ranking, results count, open tabs as results, `:` for lines. Change: 640 px
  wide, sections (Recent, Open tabs, Commands), icons, key chips, footer. Drop the `>` prefix:
  the palette always searches commands and tabs together.
- **§7.1 entry point:** drop the `>_` glyph; the centre search field replaces both entry points.
- **§9.3 preview:** keep the type scale; Segoe UI body (matches the 2026-12-10 amendment).
- **§12 find:** keep the count, the three toggles, inline regex error. Change: icons with tooltips,
  and the filter is a segment of the same bar.
- **§13 status bar:** change. Buttons, not cells, and only exceptions are always visible.
- **§16 icons:** keep the Lucide-style 16 px line direction; Studio uses it the most of the three.

## Cost to build on the existing renderer

S = a day or less, M = 2–4 days, L = a week or more. Estimates subtract what exists.

| Screen / piece | Cost | Notes |
|---|---|---|
| Theme values (cool palette, light default) | S | Theme file values plus a few new roles (`accent_wash`, `accent_text`). |
| Segoe UI Variable in the chrome | S–M | A second atlas family exists already (`ui_font_family`); Segoe UI Variable is a variable font, so ask DirectWrite for the named instance (Text / Display). Fall back to Segoe UI. |
| Icons (about 35, 16 px) | M | The renderer has no vector path. Two honest options: bake an icon font (Segoe Fluent Icons ships with Windows 11, or a subset of Lucide as a font) into the glyph atlas — cheapest; or draw strokes as SDF line/circle instances — more code. The first is recommended. |
| Top bar with centre search field | S | Rects and text. The field is a button that opens the palette; it has no caret of its own. |
| Tabs with icons and dot | S | Existing tab strip plus one icon glyph and one circle. |
| App menu with cascading submenus | M | `menu_layout` handles one dropdown today; a submenu is a second dropdown anchored to a row, with hover intent. Needs its own seam test (§6j). |
| Palette: sections, icons, chips, modes | M | Rows exist; add section headers, key chip quads, a mode pill, and the File type / Encoding modes (the File Type picker already is a palette-shaped list). |
| Find bar redesign + segment | M | The bar exists; re-layout through `find_controls`, icons instead of glyph labels, a segmented control. |
| Filter strip and gap pill | S | Text and two rects; the row model (§6dx) does not change. |
| Field wrap | — | No change. |
| Markdown preview restyle | S | Values only (sans body already shipped). |
| Settings as cards with real controls | L | Today the settings tab takes no mouse. Switches, segmented buttons, selects and steppers are new widgets, each needing hit-tests through one layout producer. |
| Context menus | S | Same menu code; add icons and chips. |
| Toast card, modal | M | No in-app modal exists today (questions are Win32 message boxes). A modal is a new overlay with focus trapping. The toast replaces status-bar notices. |
| Shadows | S–M | Needs §19's `softness` instance (one blurred rounded rect). Without it, use the 1 px ring alone. |
| Status bar of buttons | S | `status_bar_layout` already produces clickable cells; change labels and visibility rules. |

What the renderer cannot do, and Studio does not ask for: blur, translucency over text, gradient
fills, shaped text beyond the DirectWrite glyph runs already used, and animation beyond a 50 ms
opacity fade. The prototype's key chips use a 2 px bottom border; in the product that is two rects.
