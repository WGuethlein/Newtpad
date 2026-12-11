# Newtpad v0.115.0 as it is today

Captured 2026-12-10 from a debug build of `d94c73d` through the live driver (`tools/drive`,
namespace `uix`, hidden window, 1280×800 at 96 DPI, scratch session). Fixtures: `notes.md`,
`server.log` (340 generated lines, 18 ERROR, 42 WARN), `config.json`, and an untitled tab with one
typed line. Each screen has a `-dark` and a `-light` file. Dark is the shipped default.

One difference between the two sets: the light set was made by switching the theme in Settings
first, so its fourth tab is **Settings** and not the untitled tab. Nothing else differs.

Interface font in every shot: **Cascadia Mono** (the shipped default for `ui_font_family`). Document
font: Consolas 16 px.

## What reads as "coder-y", screen by screen

**01 Editor (`01-editor-*.png`).** The first thing the eye finds is the `>_` glyph at the top left: a
shell prompt, which tells a Notepad user "this is a terminal tool" before they read a word. Every
piece of chrome (tab labels, menu titles, status bar) is set in Cascadia Mono, so the frame has the
same voice as the log inside it and there is no line between "app" and "document". The tabs are
flat grey slabs with no file-type cue. The status bar is seven fixed-width cells (`Ln 1, Col 1 |
341 lines | 50.4 KB | … | Log | UTF-8 | LF | Tab 4`) with numbers padded with spaces so they do not
jitter; that padding reads as a terminal column. `LF` and `Tab 4` are facts a general user has no
model for, and they are always visible. The dark warm-brown surface with amber accent is pleasant
but is the colour of a code editor theme, and it is the default.

**02 Menus (`02-menu-{file,edit,view,encoding,help}-*.png`).** A five-title bar — File, Edit, View,
Encoding, Help — under a separate tab rail, plus "Commands Ctrl+P" at the right: two rows of chrome
before any text. The dropdowns are long (Edit has 18 rows, View 16) and mix kinds: View holds Zoom,
the palette, Settings, *Edit Current Theme…*, *Edit Keybindings…*, *Edit Colour Rules…* and *Open
Logs Folder* — developer surface area in the menu a Notepad user opens to find Word Wrap. Disabled
rows explain themselves in a monospace sentence (*delimited text only — File Type…*), which is
honest but reads like a compiler message. Encoding is a top-level menu: the only Windows editor
where it is that prominent is Notepad++. The keyboard highlight is a solid amber/orange slab that
is louder than the text. Every row carries its accelerator, including `Ctrl+Alt+Enter`.

**03 Command palette (`03-palette-*.png`, `03-palette-tabs-*.png`).** The palette opens as a "tabs"
switcher and only becomes a command list after you type `>` — a VS Code convention a Notepad user
will not know. The input shows `> >wrap` (the prefix glyph plus the typed prefix), the footer is
`> wrap  command · type to filter`, the empty state lists the prefixes `> command · : go to line ·
? help`. The rows show a category column (`View`, `Edit`) and an accelerator column — three columns
of mono text in a 560 px box. It works well; it looks like a developer tool's palette.

**04 Find and replace (`04-find-replace-*.png`).** A full-width bar with a label (`Find`), an
outlined field, a count (`3 / 24`), then a row of glyph toggles — `Aa`, `ab|`, `.*`, `↑`, `↓`,
`Filter Ctrl+L`, `✕`. `.*` is regex notation; `ab|` is a cursor-on-a-word pun. The replace row adds
three key hints as plain text (`Alt+R regex`, `Ctrl+L filter`, `Tab field`) and two buttons whose
labels include their shortcuts (`Replace Ctrl+Enter`, `Replace All Ctrl+Alt+Enter`). It is the
densest strip of key hints in the app.

**05 Filter view (`05-filter-*.png`, `05-filter-context-*.png`).** The banner reads `FILTER  18
matching lines · context ±3 — Ctrl+L shows the whole file` in caps and mono. With context on, gaps
are drawn as `-- 63 lines --`, which is diff/grep output syntax. The original line numbers are the
best thing on the screen and should stay. The feature is powerful; the presentation is `grep -C3`.

**06 Field wrap (`06-field-wrap-*.png`).** Long log lines wrap with a two-column hanging indent.
The status bar says `Field Wrap — no fields found (Ctrl+Alt+Z)`: a mode name, a diagnostic and a
chord in one cell. (On this log the field detector found no fields, so it fell back to word wrap.)

**07 Markdown (`07-md-{source,preview,split}-*.png`).** The preview is the least coder-y screen in
the product: Segoe UI body, amber headings, real checkboxes, a quote bar. The source side is
Consolas with mauve `#` headings and a blue italic — the colours of a syntax theme. The status bar
names the mode with its key: `Markdown Preview (Ctrl+M)`, `Markdown Split (Ctrl+M)`. There is no
visible control to switch views; you must know Ctrl+M or find it in View.

**08 Settings (`08-settings-*.png`).** A tab with a mono title, a key-help line (`Esc closes
Up/Down choose Enter toggles Left/Right adjust`), caps group headers and two-line rows whose values
are green/amber mono words with `< >` arrows. It is keyboard-first: the driver confirms the product
takes no mouse on the rows. "Interface font: Cascadia Mono", "Reflow column 80", "Line numbers"
— it reads like an editor's config file rendered as a list.

**09 File Type picker (`09-file-type-*.png`).** A palette-shaped list (`Detect from content —
Log · 50 of 50 lines`, Plain Text, Log, CSV, TSV, CSV (semicolon), PSV, JSON, XML, HTML, Markdown,
YAML…) with a footer of key hints (`file type for server.log · Enter sets it · Esc leaves it`).
Calling it "File Type" is already friendlier than "Language"; the detection evidence line ("50 of
50 lines") is a debug read-out.

**10 Right-click menu (`10-context-menu-*.png`).** Short and correct (Cut, Copy, Paste, Select All |
Find, Filter to Matching Lines), but it is the same mono panel as the menu bar: no icons, square-ish
corners, accelerators in the same weight as the labels. Next to Explorer's or Notepad's Fluent menu
it looks foreign.

**Light (`*-light.png`).** The light theme is the same design on warm paper (`#FAF8F3`-ish) with a
rust accent. It is calmer, but every coder-y element above survives, because they come from the
type and the controls, not the colour. That is the main finding of this pass: **changing the theme
does not fix it; the chrome's font, the key hints, the `>_`, the five-title menu bar and the
seven-cell status bar do.**
