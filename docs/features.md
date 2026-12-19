# What Newtpad already does

The third of three lists, and the only one about the present tense:

| File | Holds |
|---|---|
| **features.md** (this file) | **what is built and working today** |
| [requested-features.md](requested-features.md) | what is owed, asked for, or still unbuilt |
| [reported-bugs.md](reported-bugs.md) | open defects from daily use |

Nothing here is aspirational. Where a feature has a real limit, the limit is stated in the same breath.
Anything in the UI spec that is not built is in `requested-features.md`, not here.

**Last verified 2026-12-18, at v0.142.0 (main `12ddb2a`), by reading the code, not by running it.**
That pass checked against the source: the command table and the default keys
(`src/program/commands.odin`), the menus and the context menus (`menu.odin`), the Settings sheet
(`settings_sheet.odin`), the file types (`highlight.odin`, `src/program/langs/`), and every
user-visible change from HANDOFF §6ea to §6fd (the file source, the line commands, Find in All Tabs,
the Hearth UI, the HTML reader, trusted servers, the installer and updater, the license). Sections
those did not touch (moving around, column editing, the table view's details) were carried over from
the v0.33.0–v0.66.0 checks. **A limit line is the part that goes stale**, because a shipped feature gets
a new section while the old limit sits untouched somewhere else: re-read the limits first next time.

The command table is the authority for what can be run — CLAUDE.md requires every command to be
declared exactly once — so the [keyboard reference](#keyboard-reference) at the end comes from it.

---

## Opening files

- **Any text-ish file opens natively.** The installer registers 34 extensions for Open with
  (`text_exts.txt`): `.txt .log .md .markdown .json .csv .tsv .xml .yaml .yml .toml .ini .cfg .conf
  .env .c .h .cpp .hpp .cs .odin .py .js .ts .go .rs .java .sql .sh .bat .ps1 .html .css .gitignore`.
  Any other file opens by hand.
- **Multi-GB files open instantly.** A UTF-8 file of **16 MB or more** on a local fixed NTFS or ReFS
  volume is read through the **file source**: 64 KB blocks on demand, a small cache, and nothing read
  that the screen does not need. Smaller files, other encodings and files on other drives are copied
  into private memory. The viewport walks lines on demand, so a scroll position never costs a scan
  from the start of the file. Nothing is memory-mapped (since v0.115.0, §6ea).
- **The file is never locked.** No handle is kept while Newtpad is idle. A large document opens the
  file share-read/write/delete only to read, and closes it 250 ms after the last read; background
  work (index, search) holds it in slices of at most 50 ms. Once you edit a large document, its
  original is copied to a private spool, so your edits never depend on bytes another program can
  change.
- **Encoding is detected**: UTF-8, UTF-16 LE and UTF-16 BE by BOM, BOM-less UTF-16 by NUL parity,
  otherwise UTF-8 if the bytes are valid UTF-8 and Windows-1252 if not. The check reads the first
  64 KB, then the whole file when it is in memory and 16 MB or less, else samples from the middle and
  the tail (§6eb).
- **Line endings are detected and preserved** — LF, CRLF, or `Mixed` when both appear.
- **File type.** Each tab has one file type: from the extension, or, for `.txt`, no extension and
  rotated logs, from the content. **View ▸ File type** sets it (six common types and *More file
  types…*, a picker in the palette); the footer's type cell opens the same picker. Your choice is
  kept for that file. Pasting Markdown into a new untitled tab makes it Markdown and says so.
- **Drag and drop.** Dropping files from Explorer opens them as tabs and focuses the *first* one. A file
  already open is focused, not opened twice. Directories are skipped with a note.
- **Double-click in Explorer, or `newtpad foo.txt`**, hands the path to the running window rather than
  starting a second process. `newtpad --version` prints the version and exits.
- **File ▸ Open recent…** lists the last 30 files opened, in the palette. **File ▸ Reopen closed tab**
  (`Ctrl+Shift+T`) brings back the last of up to 20 closed tabs.
- **A bare launch** gives an empty scratch buffer, or your restored session.
- **One exe, about 2.7 MB** (2,855,424 bytes at v0.142.0, §6fd). Its only runtime dependencies are DLLs
  Windows already has. It runs portable from any folder, and it is its own installer (see
  [Install, updates and the license](#install-updates-and-the-license)).

### External changes

A background worker checks each open file's time and size once a second (never a held handle). Once a
frame the main thread acts on what it saw:

- **A clean tab reloads silently**, keeping its view, wrap state and scroll position.
- **A file that only grew is taken in as an append** — `tail -f` behavior for live logs. Newtpad first
  proves it is an append: the same file (by its file ID) and the same bytes before the old end (all of
  them up to 16 MB, samples and stride hashes above). Anything else is a reload. The view follows the
  tail when its last row is on screen, and the footer says `Following`. Caret, selection, search
  results and bookmarks keep their meaning. (UTF-8, BOM-less buffers only.)
- **A dirty tab is not reloaded.** The status says
  `[CHANGED ON DISK - you have unsaved edits. File > Reload to discard yours]`, and the choice is
  yours (`File ▸ Reload from disk`, which asks first).
- **Save asks before it writes over a file another program changed.** `Ctrl+S` checks the file on disk
  at the moment it saves, on a clean tab or a dirty one, so a change made since the last poll counts
  too. (On a network share, Windows can report a change made from another machine some seconds late.) A
  file that exists but cannot be checked (access denied) is asked about too. The question is `<name>
  changed on disk`, with **Save as…** (focused) / **Save over it** / **Cancel**. If the file changes
  again while the question is open, Save over it asks again. A new timestamp over the same bytes (a
  sync tool, a `touch`) does not ask, for files below 16 MB, where Newtpad compares a hash of the
  bytes; above that, any change of time or size asks. A deleted file is written back without a
  question. Save As to another file does not ask.
- **A deleted file** says `[FILE DELETED ON DISK - your text is still here; Save to write it back]`.
- **A large file that changes while it is read** gives a refused read, never a crash. The tab becomes a
  copy flagged `[RECOVERED COPY - file changed on disk, not the original]`. If a large file's original
  changed before your edits secured it, Save asks before it writes over the file.
- Saving `theme.theme`, `keys.txt`, `rules.txt`, `settings.txt` or a `.lang` file in the languages
  folder — from inside Newtpad *or* another editor — re-reads it live.

### Saving

- **`Ctrl+S`** saves; an untitled buffer gets the native Save dialog. **`Ctrl+Shift+S`** is Save As.
- **Writes are atomic** — temp file, then rename — and streamed in 1 MB chunks, so a multi-GB save
  does not need a multi-GB allocation. A read that fails mid-save abandons the temp file and leaves the
  target untouched.
- **A save that would lose characters asks first.** Saving an em dash, a curly quote or an emoji into
  a Windows-1252 file counts the losses and offers *Save as UTF-8 / Save as Windows-1252 / Cancel*.
- **A failed save always says so**, in an error notice with *Save as…* and *Try again*.
- A successful save shows `Saved` in the footer for 1.5 s, and the tab's dot clears.

---

## Tabs and the session

- `Ctrl+N` new, `Ctrl+O` open, `Ctrl+W` close, `Ctrl+Tab` / `Ctrl+Shift+Tab` to cycle,
  `Ctrl+PgDn` / `Ctrl+PgUp` for next/previous. Cycling follows strip order, not most-recently-used.
  A new tab lands at the *end* of the strip.
  *Limits:* the session restores at most **64** tabs, and at most **64** open files are watched for
  outside changes.
- **The title row holds everything.** The OS frame is removed; one row carries the menu titles
  (*File · Edit · View*), the tabs, `+`, and the minimize/maximize/close buttons. When the tabs need
  the room, the titles fold into a `☰` button. Settings ▸ Appearance ▸ *Menu bar* puts the titles on
  their own row instead. Hovering maximize shows Windows' snap layouts; a right-click on the title row
  or `Alt+Space` opens the system menu.
  - **Middle-click closes a tab**; so does its `×`. **Tabs drag to reorder.**
  - **Drag a tab out of the window** to give it a window of its own (a separate process). The only tab
    of a window cannot be dragged out.
  - **Right-click a tab:** *Show in File Explorer*, *Copy file path*, *Close tab*, *Close other tabs*.
  - When the strip runs out of room, an overflow count appears; clicking it opens the palette's tab
    list.
- **Closing a dirty tab asks**: *Save / Close without saving / Cancel*. Cancel, or a failed save, keeps
  the tab.
- **Hot exit.** Closing the window — or `File ▸ Exit` — does *not* ask. Open tabs are recorded in
  `%APPDATA%\Newtpad\session.txt` and unsaved buffers go to per-tab backups, restored on the next
  launch with caret, scroll, wrap, encoding, view and bookmarks. The session is also saved about two
  seconds after input settles. A torn-off window keeps its own store, which the next main window
  takes in.
  - *Limit:* a dirty buffer over 128 MB is **not** backed up (the copy would freeze the app), and the
    status says `[LARGE FILE - unsaved edits are NOT auto-backed up; Save to keep them]`.
  - Turning *Restore session* off keeps the backups on disk; it only stops reopening them.
- Everything Newtpad stores lives under `%APPDATA%\Newtpad`, or under `NEWTPAD_SESSION_DIR` if set.

---

## Moving around

| | |
|---|---|
| Arrows | character / line |
| `Ctrl+←` `Ctrl+→` | word left / right |
| `Home` `End` | line start / end |
| `Ctrl+Home` `Ctrl+End` | start / end of file |
| `PgUp` `PgDn` | page |
| `Ctrl+G` | go to line (the palette in `:` mode) |
| `Ctrl+F2` | toggle a bookmark on the caret's line |
| `F2` / `Shift+F2` | next / previous bookmark, wrapping |
| `F6` / `Shift+F6` | move the keyboard to the next / previous part of the window (title row, text, find card, filter band, footer) |

- **Bookmarks** show in the left margin, survive edits above them, and persist in the session (up to
  256 per tab). With none set, `F2` says *No bookmarks. Press Ctrl+F2 to set one.*
  *Limit:* they are not shown on the scrollbar, and they are hidden in the grid and in Read.
- **Go to line** works at any size: past the line index it lands on an estimated line, shown as
  `Ln ~N`. The footer never leaves the line blank.
- **Scrolling**: the wheel, a byte-proportional scrollbar you can drag or click (hidden when the
  whole document fits), and `Shift+wheel` to pan when wrap is off.
- **Auto-scroll while selecting** — drag past the top or bottom edge and the view follows.
- **A background worker counts the lines**; while it runs the footer shows progress. Nothing waits on
  it.

---

## Editing

- Piece-tree buffer with full **undo (`Ctrl+Z`) / redo (`Ctrl+Y` or `Ctrl+Shift+Z`)**.
  `Ctrl+Shift+Z` is Redo since v0.137.1.
- **Selection**: `Shift`+any movement key, mouse drag, **double-click for a word**, **triple-click for
  a line**, `Ctrl+A` for all, `Esc` to clear.
- **`Ctrl+A` skips the blank tail, and a second press takes everything.** A run of blank rows after the
  last content is left out; a blank line between two paragraphs stays selected. This is a deliberate
  difference from VS Code, Notepad and Sublime. The backward scan is capped at 1 MiB.
- **Clipboard**: `Ctrl+C` / `Ctrl+X` / `Ctrl+V` via `CF_UNICODETEXT`. Pasted text takes the document's
  own line endings; copied text is not rewritten. A copy that cannot be converted (invalid UTF-8)
  refuses, and a Cut then deletes nothing.
- **The word under the caret is highlighted** where else it appears on screen; **`Ctrl+D` selects the
  next occurrence**.
- **Line commands** (Edit ▸ Lines and the chords): *Duplicate line* `Ctrl+Shift+D`, *Delete line*
  `Ctrl+Shift+K`, *Join lines* `Ctrl+J`, *Move line up/down* `Alt+↑`/`Alt+↓`, *Toggle line comment*
  `Ctrl+/` (the comment token comes from the file type or its `.lang` file), *Trim trailing whitespace*.
  Each acts on the caret's line or every line the selection touches (a selection that ends at column 0
  does not take that line), and each is one undo step.
- **Edit ▸ Change case**: UPPER CASE, lower case, Title Case.
- **Unwrap lines** and **Reflow paragraph** (at the *Reflow column*, Settings ▸ Editor, default 80);
  both keep CRLF files CRLF.
- **`Ctrl+Backspace`** deletes the previous word. (There is no delete-word-forward.)
- **Tab inserts a tab**, at a real tab stop; the size is in Settings ▸ Editor (1–16, default 4) and in
  the footer's tab-size cell.
- **Right-click in the text**: Cut, Copy, Paste, Select all, Find…, Show only matching lines, and
  *Open link* on a link. The Apps key or `Shift+F10` opens it at the caret. In Markdown, a task list's
  checkbox can be toggled (*Toggle Task Checkbox*).
- Every edit is refused, with a note, in a read-only view (Read, the filter view).

### Undo history panel

`Edit ▸ Undo history…` lists every recorded state, with `↑`/`↓` to move and `Enter` to jump straight
to one. Every past state is a cloned piece tree, so a jump is a tree swap, not a replay.

### Column / block editing

`Alt+drag`, or `Alt+Shift+arrows`, makes a **rectangular selection**.

- Typing replaces the rectangle on every row; at zero width it inserts at N carets.
- `Tab` indents every row. `Backspace` / `Delete` delete the rectangle (or one cell per row at zero
  width). `Ctrl+C` / `Ctrl+X` copy and cut it. All of it is one undo entry.
- Rows shorter than the rectangle's left edge are padded with virtual space.
- *Limits, each refused with a message:* at most **300 rows**; not with **word wrap** (`Alt+Z`) or
  **field wrap** (`Alt+Shift+Z`) on, not in **Split**, not in the **filter view**, and not on a row too
  far into a very large file. `Enter` clears the rectangle rather than splitting every row.

### Text operations

In **Edit ▸ Lines** and the palette. Each acts on the selected lines (whole lines), or on the whole
document when there is no selection.

- **Sort lines**, **Sort lines Z to A**, **Remove duplicate lines** (exact match, keeps the first; all
  duplicates, not only adjacent ones).
- *Limits:* the sort folds ASCII case only. Dedupe is exact (`Foo` and `foo` are two lines). The region
  must be under **16 MB and 1,000,000 lines**. A live column rectangle refuses. Nothing to do is
  reported too (*The lines are already sorted.*, *No duplicate lines.*).

### Format document — `Alt+Shift+F`

One command for five languages, picked from the file type first and then from the first non-space byte
of the buffer — so a `.log` that is one enormous JSON line reformats.

| Reads as | From |
|---|---|
| **JSON** | `.json`, or a buffer starting `{` / `[` |
| **CSS** | `.css .scss .sass` — by extension only |
| **XML** | `.xml .svg .xaml .xsd .xsl .xslt .plist .csproj .props .targets .resx`, or a buffer starting `<` |
| **HTML** | `.html .htm .xhtml .vue .svelte` — **by extension only** |

**It never changes what the file means.** XML and HTML lay out only elements whose content is purely
other elements; an element with text of its own is copied byte for byte. HTML adds one rule: an element
is laid out only when every element directly inside it is block-level, because a line break beside an
inline element renders as a space. `<pre>` and `<textarea>` stay verbatim. **The CSS and XML formatters
check their own output** (it must tokenize back to the input) and refuse rather than write a change of
meaning (§6eb). An unextensioned blob of tags reads as XML, the conservative choice.

*Limits:* **HTML with void elements written without `/>` (`<meta>`, `<br>`, `<img>`) is refused** — most
real pages (see `reported-bugs.md`). Minified JavaScript is not supported and will not be
(`requested-features.md` §1).

---

## Finding things

`Ctrl+F` find · `Ctrl+H` replace · `Ctrl+L` **show only matching lines**.

The **find card** sits at the top right of the text. `Enter` or `F3` finds the next match,
`Shift+Enter` or `Shift+F3` the previous, and both wrap. `Esc` closes. `Tab` moves between the search
and replace fields.

- **Incremental**: every match is highlighted as you type, and the nearest one is selected.
- **Options**, as chips on the card with keys:
  - `Alt+C` — match case
  - `Alt+W` — whole word
  - `Alt+R` — regular expression, via Odin's `core:text/regex`. `^` and `$` match per line. The
    replacement understands `$1`, `${12}`, `$&` and `$$`.
  - `Alt+A` — **all tabs** (shown when more than one text tab is open; off at launch). The count reads
    `3 of 41 in 4 tabs`, stepping past the last match moves to the next tab with matches, and Replace
    All asks once and makes one undo step per tab.
- **Replace match** is `Ctrl+Enter`, **Replace all** is `Ctrl+Alt+Enter`; both are buttons on the
  replace row and palette entries. From the text with the card shut, they open the replace row.
- **Match ticks on the scrollbar**, under the thumb.
- **Show only matching lines (`Ctrl+L`)** collapses the view to the matching lines, with a line-number
  gutter and a band that says how many lines match. **`Alt+X`** (*Show nearby lines*) adds context lines
  around each match. `Enter` on a line, or a click, jumps to it in the whole document; `Ctrl+L` again
  shows all lines. The filtered list is a read-only editor: you can select and copy in it, and
  right-click gives Copy, Select all, Go to line in document, Show nearby lines and a bookmark toggle.
  `PgUp`/`PgDn` page it. Searching runs on a worker, so the filter fills in as results arrive. The
  filter stays this tab's when *All tabs* is on.
- **Large files search on a background thread.** Up to 256 KB scans inline; larger files get a
  bounded first-paint pass and a worker for the rest, so a keystroke never waits on file size.
- *Limits:* at most **100,000** matches are tracked, and Replace All says so rather than silently
  replacing a prefix. A regex cannot span lines. A line longer than one search block can still be split.
- Pasting into the find field (`Ctrl+V`) lands in the field, never in the document.

---

## Views

Each is per-document, toggles both ways, and leaves the bytes alone. The footer shows the switches a
type has: `Write | Split | Read` on Markdown and HTML, `Text | Table` on delimited files. A tab that
is in a view keeps its switch, so the way back is on screen.

### Word wrap — `Alt+Z`

On/off per tab, with a default for new tabs in Settings ▸ Editor. Refused (with the key that gets you
out) in the table view and in Read; Split always wraps.

**A wrapped line keeps its indent**: continuation rows start at the line's indentation plus two
columns, clamped to a quarter of the text width. Wrapped text follows the window width (the
100-column cap was removed on 2026-08-05; `doc.odin`, `WRAP_COL_CAP`); the text stays left-aligned. An unwrapped document is unaffected.

### Field wrap — `Alt+Shift+Z` (View ▸ Wrap log lines at fields)

Breaks each line at its fields, one field per row, for structured logs (`key=value`, JSON-ish, pipe- or
tab-delimited). Works on any file type. Column select is refused while it is on.

### Line numbers — Settings ▸ Editor ▸ Line numbers

A gutter, **off by default**. The current line's number is bright, the rest muted. A wrapped line is
numbered once. The gutter widens only when the line count needs more digits. Numbers appear once the
line index reaches the view; until then the gutter is blank rather than wrong. The filter view always
has its own gutter.

### Selecting and copying from the preview

**Drag to select** in Read, **`Ctrl+A`** to select all of it, **`Ctrl+C`** to copy. You get the
**rendered text, not the Markdown** — `# Heading` copies as `Heading`. List items keep their bullet,
table cells are separated by tabs (so a table pastes into a spreadsheet's columns), and a link copies
as its label. A press in the air above a block starts at that block.

Only one selection is live at a time: selecting in the preview clears the editor's, and the other way
round.

*Limits:* plain text only — a paste into Word keeps no bold or headings. Double-click does not select a
word in the preview (the second click is Split's click-to-sync gesture). A selection over more than
4 MB of source refuses. A table row whose first cell is empty loses that leading tab.

### Markdown — `Ctrl+M`: Write, Split, Read

`Ctrl+M` cycles **Write → Read → Split → Write**; **View ▸ Markdown view** picks one. On `.md
.markdown .mkd .mdown .mdwn .mdtext .mdx .mtext`, and on any tab whose type is Markdown.

Read is built to match **Obsidian's reading view**, measured against a reference (HANDOFF §6dr–§6dv):
headings, bold, italic, strikethrough, highlights, inline code, fenced code colored the way Prism
colors it (by the language tag, aliases included), blockquotes and **callouts** (all 13 types, nested,
foldable markers), nested lists with indent guides, task lists (the checkbox toggles the source),
rules, tables, footnote references, front matter as Obsidian's **properties panel**, inline HTML, autolinks,
wikilinks, tags, and **images** (local files; see trusted servers under [Links](#links-and-paths)).
`$math$`, `$$math$$` and Mermaid show as labeled source blocks, not rendered. Two themes match
Obsidian's colors exactly: *Obsidian Dark* and *Obsidian Light*. The **Reading font** (Settings ▸
Appearance) is Sans or Serif; code stays fixed-width.

- **Split** shows the text and Read side by side, with a **draggable divider** (15–85%, saved).
  The panes scroll on their own and are re-synced by block once a frame; **double-clicking a block in
  Read scrolls the text to it**.
- Read scrolls in pixels and has its own scrollbar. It is bounded like every other viewport pass, so a
  huge Markdown file previews without being parsed whole.
- **Paragraphs follow CommonMark**: prose lines join, a line ending in two spaces or `\` keeps its
  break, lazy continuation works in lists and quotes, setext headings work.
- In the text, Markdown's marks (`#`, `**`, `_`) draw dimmed; nothing is hidden.
- *Limits:* Read is read-only as an input surface (select and copy only). Concealment of marks in the
  text is not built. The remaining differences from Obsidian are listed one per row in
  `tools/obsidian-ref/known-diffs.json`. Split's scroll sync is per block, so a long hard-wrapped
  paragraph syncs at its top.

### HTML reader — `Ctrl+M` (v0.134.0)

`.html .htm .xhtml` (and a file whose content sniffs as HTML, by `Ctrl+M`) get the same **Write /
Split / Read** views. An HTML file opens in Write. Read shows the page's structure through the Markdown
preview: headings, paragraphs, lists, quotes, code blocks, tables, links and images. It is a **reader,
not a browser**: no CSS, no scripts, no forms, no WebView2.

- **Notices at the top of Read:** a page built only by scripts says so; a page that keeps its text
  inside scripts (a bundled app) says *This page keeps its text inside scripts. Newtpad does not run
  scripts, so it shows only the page's fallback text.*
- **Remember last view** learns the HTML view apart from the Markdown one.
- Links work as in Markdown (Ctrl+click): `#id` goes to the anchor, a web link opens the browser and
  has the external-link icon, a relative link opens the file.
- **Images:** local and `data:` images show. A root-relative source (`/img/x.png`) is looked for in the
  page's folder and each folder above it. **Images from the internet do not load by default**
  (Settings ▸ General ▸ *Images from the internet*: **Ask** / Load). In Ask each one is a box with its
  host and alt text; *Show all images from the internet in this file* (also the palette's *Show Images
  from the Internet*) loads them for that tab. Only `https` on port 443, never a local or private
  address, no cookies, no referrer, nothing written to disk.
- A data table inside a list item or a quote is shown as a table after that item or quote.
- *Limits:* the whole page shows, navigation and footer included. A list item that starts with a
  heading, code or an image has its number on a line of its own. Find does not search Read.

### Table view (CSV/TSV) — `Ctrl+T`

A grid over delimited files (CSV, TSV, CSV with `;`, PSV), with a sticky header row, a delimiter chosen
on first open, and column widths fitted from a 500-row sample (8–40 characters); rows past the sample
that have more fields add columns. Only visible rows are parsed, so a multi-GB CSV opens and scrolls
like any other file. **Table ▸ First Row Is Data** (palette) is for a CSV with no header row.

- **Cells are editable in place.** Click a cell to start; `Enter` commits, `Esc` cancels, `Tab` commits
  and steps to the next cell, arrows/Home/End move inside the cell. The edit splices one field back
  into the buffer, undoably; a click-away with nothing typed changes nothing.
- **Click a header to sort**, again to reverse, again to clear. **The sort is a view, and the file is
  never rewritten.** Editing a sorted column moves the row to where its new value belongs. Over
  100,000 data rows the sort refuses and says why.
- **Sort by two columns.** `Ctrl+click` a second header to add a tie-break. **The header menu** (hover
  for a chevron, or right-click) has Sort ascending / descending, *Then by* ascending / descending,
  Remove from sort and Clear sort.
- **Filter a column by its values** (header menu ▸ *Filter…*): a checkbox list of the distinct values,
  Excel-style, sorted (numbers numerically, blanks last), with type-to-search, a 12-row list and a
  scrollbar that takes the wheel and drags. Filtering composes with the sort. Past 100,000 rows it
  refuses.
- **Right-click a cell:** Copy cell, Copy row, sort, Filter…, *Filter to this value*, Clear filter, and
  *Open link* on a link.
- **A row-number gutter**, with the current row brighter. A row whose number cannot be known yet draws
  none.
- **Numeric and date columns right-align.** **Drag a header edge to resize, double-click to fit.**
- **Malformed rows are marked, not hidden** (a 2 px warning bar).
- **A summary row**: row count (approximate, `~4.2M rows`, while the index runs), column count, the
  sort, and how many rows a filter hides.
- **`Shift+wheel` pans columns.** **Ctrl+click follows a link in a cell.** Empty cells draw an em dash.
- *Limits:* a quoted field that spans a newline is not one row — each line is a row, and an edit in a
  continuation line is refused (*This row continues a multi-line record. Edit it in the text view.*).
  The sort is not kept across sessions. Other commands that change the buffer are blocked while the
  grid is up.

### Zoom — `Ctrl+=` / `Ctrl+-` / `Ctrl+0`

Fourteen steps from 50% to 400%, saved, also in View ▸ Zoom and Settings ▸ Appearance. Zoom scales the
**document text only**. The footer shows the zoom when it is not 100% (click to reset).

---

## Syntax highlighting

Viewport-scoped: only visible rows are lexed, with state resynced from an anchor (and a lex-state
index, rebuilt 300 ms after the last edit), so it is instant at any size.

**48 file types.** Hand-written lexers: Plain Text, Log, CSV, TSV, CSV (semicolon), PSV, JSON, XML,
HTML, Markdown, YAML, INI, TOML, Env, Config, Shell, Batch, PowerShell, C, C++, C#, Java, JavaScript,
TypeScript, Go, Rust, Odin, CSS, SQL, Sass. **Language definitions** (`.lang` files, built in and
user-editable, `docs/languages.md`): Python, Dockerfile, Makefile, Registry, JSON with Comments, Diff,
IIS Log, Access Log, Syslog, Angle-Field Log, Lua, Ruby, PHP, Kotlin, Swift, Vue, Svelte, Handlebars.
**View ▸ Open languages folder** (palette, or Settings ▸ Advanced ▸ Folders) opens them; saving one
recolors every open tab.

- **Logs:** level words (`ERROR`, `FATAL`, `CRITICAL`, `WARN`, `INFO`, `DEBUG`, `TRACE`…) are colored,
  and an error line gets a tint across every row it wraps to.
- **`.txt` is deliberately plain** unless its content says otherwise.

### Color rules — Settings ▸ Advanced ▸ Color rules

`%APPDATA%\Newtpad\rules.txt`: one `pattern = Role_Name` per line, a **literal substring** matched on
every visible row. Rules name a theme color role, so the same file works in every theme. Up to 64 rules,
patterns up to 64 characters. Saving applies it on the next frame.

*Limits:* literal substrings only (`^ERROR` is six characters, not an anchor); case-sensitive; a
pattern cannot start with `#`; precedence is **links > lexer > rules**. Rules do not reach Read or the
grid.

---

## Links and paths

Build logs, stack traces and linter output are full of paths, so **Ctrl+click follows them**. Detection
is viewport-scoped, capped at 4096 bytes per line.

- **URLs**: `http://`, `https://`, `mailto:` open in the browser. `smb://` is read as its UNC form.
- **Paths**: absolute (`C:\...`), rooted, `./`, and relative to the document's folder. A **`:123` or
  `:123:45` suffix** jumps to that line and column.
- **A text-ish target opens as a tab**; anything else (or a directory) is *revealed* in Explorer, never
  run.
- **Ctrl+click works in the text, in table cells, in Read**, and from the context menu's *Open link*.
  The keyboard way is **File ▸ Open link** (*Open Link Under Cursor*), which scans the caret's line.
- **Settings ▸ Editor ▸ Links** chooses when the decoration shows: *On Ctrl* (default), *Always
  underlined*, *Always tinted*. A local link that does not resolve is not decorated.
- **Network links ask first (trusted servers, v0.137.0).** A link to `\\server\share\...`, `smb://` or
  a mapped network drive is decorated by its shape, with no network access. Ctrl+click on it opens it
  at once when the server is in Windows' *Local intranet* or *Trusted sites* zone or on Newtpad's own
  list; else a question explains that Windows will send your sign-in to that computer and offers *Open*,
  *Always open from {server}* and *Cancel* (Cancel has the focus). The list (at most 16 servers) is in
  Settings ▸ Advanced ▸ *Trusted computers*, with *Remove* on each row.
- **Pictures on a share** (Markdown and HTML Read) show only from a server on that list or a mapped
  drive, never because of the zone. They are read on a worker of their own, so a slow share cannot hold
  the window.
- *Limits:*
  - A text file on a share is revealed in Explorer, not opened as a tab.
  - A `..` parent walk is refused; the anchor is the document's folder.
  - A bare `/` or `\` between two words is not a path (`24/7`, `he/she`, `07/28/2026`).
  - `ms-msdt:` and other handler schemes are never links, and device paths (`\\.\pipe\x`) never reach
    the shell.

---

## Appearance

The **Hearth** UI (v0.118.0–v0.130.0): one title row, warm neutral colors with a clay accent, Segoe UI
for the chrome, line icons, a find card, a 28 px footer, and questions and notices instead of message
boxes.

- **An empty tab shows three hints**: `Ctrl+O` open a file, `Ctrl+P` commands, and that you can drop a
  file. They vanish on the first keystroke and come back if you delete everything. No welcome screen.
  *Limit:* no drag-over ring (it needs an OLE drop target).
- **Themes** (Settings ▸ Appearance ▸ Theme): **Follow Windows** (default; changes with your Windows
  light/dark setting), Light, Dark, and *More themes* — Obsidian Dark, Obsidian Light and any `*.theme`
  file in `%APPDATA%\Newtpad\themes\` (View ▸ Theme, or Settings ▸ Advanced ▸ Folders ▸ Themes).
- **High contrast**: when Windows high contrast is on, Newtpad draws with the system colors.
- **Edit the theme live** (Settings ▸ Advanced ▸ Theme file, or the palette's *Edit Current Theme…*):
  exports the active theme to a `.theme` file, opens it as a tab, and **re-applies it on every save**.
  The format is one `role #rrggbb` per line over a fixed set of roles, with a `base dark` or `base
  light` line to inherit from. A bad line is skipped and logged, never fatal.
- **Text font** (Settings ▸ Appearance, and *Font options…* for the Font screen): family, style and size
  (8–72 pt), with a preview. Only fixed-width fonts installed on the PC are offered (a search field
  filters them), because a proportional font would break the cell grid.
- **Multilingual text** renders via per-codepoint font fallback (CJK, symbols, accents). Wide characters
  take two cells, and the caret, hit-test, selection and find rectangles agree with the draw. Emoji
  draw monochrome, by choice.
  *Limit:* no complex-script shaping (Arabic, RTL, Indic) — a consequence of the locked cell grid.
- **Tooltips** on the chrome's buttons.
- **Per-monitor DPI v2.** Drag the window between monitors and everything rescales; DPI is clamped to
  96–960.

---

## Settings — `Ctrl+,` or View ▸ Settings

A **sheet** over the window with five pages; `Esc` closes it.

| Page | Rows |
|---|---|
| **General** | Restore session · Remember last view · Markdown files open in (Write / Split / Read) · CSV and TSV files open in (Text / Table) · Images from the internet (Ask / Load) |
| **Appearance** | Theme (Follow Windows / Light / Dark, More themes) · Menu bar (In title bar / Own row) · Text font (and *Font options…*) · Reading font (Sans / Serif) · Zoom |
| **Editor** | Word wrap for new tabs · Tab size (1–16) · Reflow column (20–200, default 80) · Line numbers · Blink the caret · Highlight the current line · Links (On Ctrl / Always underlined / Always tinted) |
| **Advanced** | Theme file · Keyboard shortcuts (`keys.txt`) · Color rules (`rules.txt`) · Folders (Themes, Logs, Languages) · Settings file (`settings.txt`) · Trusted computers |
| **About** | Version and build date · Updates (Check / Update to x / Restart now) · Check at start · Install (on a copy that is not installed) · License · License terms · Logs |

Settings live in `%APPDATA%\Newtpad\settings.txt` as plain `key value` lines; saving that file
re-applies it. Unknown keys are ignored, so an older build reading a newer file degrades rather than
fails.

---

## The command palette and the keyboard

**`Ctrl+P`** (View ▸ Search commands…) — the universal access point. A leading character picks the
mode:

| Prefix | Mode |
|---|---|
| *(none)* | open tabs and commands together; empty, it lists your recent commands above the tabs |
| `>` | commands only, with their shortcut and category |
| `:` | go to a line number |
| `?` | list these prefixes |

The palette also hosts two pickers: **Open recent…** and the **file type** list. Fuzzy matching with
fzf-style bonuses, an exact-prefix boost and a **recency tie-break** (a command run from a menu counts
too). Matched characters light up. Rows are clickable; the list scrolls with the keys; clicking outside
closes it. Commands that act on a context menu's target (a tab, a column) are not in the palette.

### Menus

**File · Edit · View**, in the title row (or `☰`), opened by a click, by tapping `Alt`, or by `Alt+F` /
`Alt+E` / `Alt+V`. Arrows, `Home`/`End` and `Enter` walk them; `Esc` goes back one level. Submenus:
Edit ▸ Lines, Edit ▸ Change case; View ▸ Markdown view, File type, Encoding, Line endings, Zoom, Theme.
Rows show their shortcut and a check mark for toggles, a row that does not apply is grayed (with a
reason where one helps), and a menu too tall for the window scrolls. **Context menus** exist on the
text, the gutter, the filter view, the grid's cells and header, a tab, Read, and the footer's cells.
Commands that left the menus are still in the palette: Replace all, Font…, the find options, the three
*Edit …* files, the folders, Check for updates.

### Rebindable keys — Settings ▸ Advanced ▸ Keyboard shortcuts

`%APPDATA%\Newtpad\keys.txt`, one `chord = Command` per line (`ctrl+k = Undo`), seeded with every
default binding commented out plus every command that has no default chord. **Saving it re-reads it**,
and a refused line is reported and logged.

**A chord may name Shift**: `ctrl+shift+k = Delete_Line` binds `Ctrl+Shift+K` only. When nothing binds a
Shift chord, `Shift`+chord does what the chord does (shift+arrow extends, `Shift+Enter` searches back,
`Shift+F2` goes to the previous bookmark). Two are never reached that way: `Ctrl+Shift+Z` is not Undo
and `Ctrl+Shift+S` is never a plain Save.

Three things it will not let you do, each for a stated reason:

1. **It binds the editor only.** Find, the palette, the menus and the Settings sheet keep their own
   keys, so nothing you write can trap you in one of them.
2. **`Esc` (with or without `Shift`), `Ctrl+S` and `Ctrl+P` are reserved.** `Ctrl+Shift+S` and
   `Ctrl+Shift+P` can be bound.
3. **No letters, digits, `+` or `-` without `Ctrl` or `Alt`** — they type a character.

Chords Windows owns (`Alt+F4`, `F10`) are refused too. An empty right-hand side unbinds a chord; the
last matching line wins. Deleting the file restores the defaults. An `alt+<letter>` binding takes over
that menu's `Alt` letter — said in the seeded header, not refused.

---

## Encoding and line endings

In **View ▸ Encoding**, **View ▸ Line endings**, and the footer's cells (which show when the pointer is
over the footer, or at rest when the value is unusual: not UTF-8, or Mixed line endings).

- **Reopen as UTF-8 / UTF-16 LE / Windows-1252** re-reads the file under a forced encoding. Asks first
  if there are unsaved changes; a failed read leaves the document as it was. *Limit:* re-decoding as
  anything but UTF-8 reads the whole file at once, so it refuses above **64 MB**.
- **Save as UTF-8 / UTF-16 LE / Windows-1252** changes what the *next save* writes.
- **Line endings: Windows (CRLF) / Unix (LF)** rewrites the whole buffer, undoably.
- *Limit:* a BOM-less UTF-16 file gains a BOM on save (see `reported-bugs.md`).

---

## The footer (status bar)

28 px, no fill. **Left:** `Ln N, Col N` (or `Ln ~N` when estimated), a selection count while there is a
selection, `Saved` after a save, the filter count, `Following` while a growing file is followed, and on
hover the line count and size. **Right:** the file type (always; click for the picker), and on hover, on
`F6`, or at rest when unusual: encoding, line endings and tab size (`Tab size: 4 · mixed indent` in
warning color). The zoom shows when it is not 100%. The view switches (`Write | Split | Read`,
`Text | Table`) sit at the right end.

- Cells never jump: the hover cells appear further left of the rest cells, and cells drop from the
  left as the window narrows.
- **Notices** (a card with actions) say what happened: errors such as a failed save stay until
  answered; information goes after a few seconds and pauses under the pointer.
- **Questions** (close a dirty tab, reload, a lossy save, a network link, Replace in all tabs) are one
  dialog with named buttons and `Alt`+letter keys; the destructive choice never has the focus first.

---

## Install, updates and the license

- **The exe is its own installer** (v0.138.0). Started from anywhere but its install folder, it asks
  once: *Install Newtpad on this PC?* [Install] [Don't ask again] (also Settings ▸ About ▸ Install, and
  the palette's *Install Newtpad on This PC*). It installs per user, with no admin rights, to
  `%LOCALAPPDATA%\Newtpad\newtpad.exe`: a Start menu shortcut, Open with for the 34 extensions, the user
  PATH, and an entry in Settings ▸ Apps. `newtpad.exe --install` does the same with no window.
  **`newtpad.exe --uninstall`** (what Settings ▸ Apps runs) removes it after a question; a second
  question, *No* by default, sends your settings, themes and unsaved tabs to the Recycle Bin. It refuses
  while a Newtpad window is open. You can say no and run portable.
- **Updates** (v0.138.0). At most **once a day**, at start, a worker asks GitHub for the latest version
  number, and nothing else is sent (Settings ▸ About ▸ *Check at start* turns it off; *Check for updates*
  still works). A newer release is a quiet notice: *Newtpad x is available* [Update] [Not now]. One
  click downloads it, **checks its Ed25519 signature** against a key compiled into the exe (an unsigned,
  wrongly signed or not-newer file is refused), swaps the exe, and offers *Restart now*, which goes
  through the normal hot-exit close. Every failure puts the old exe back and says so.
- **The license** (v0.141.0). Every feature works with or without a key. After **14 quiet days** from
  the first run, the first save of each day shows one quiet notice: *A Newtpad license is $30.*
  [Buy license] [Enter key]. It never blocks, never repeats that day, and a licensed copy never sees it.
  - **Buy license** opens `https://newtpad.com/buy` (only on a click).
  - **Enter a key:** copy it, then Settings ▸ About ▸ *Paste license key*, or the palette's *Enter
    License Key (pastes from the clipboard)*. The key is checked offline (an Ed25519 signature, then a
    revocation list compiled into the release) and the result is one line.
  - About then says *Licensed to {name}. Updates until {date}.*, with *Remove license key*.
  - A key covers updates released for 3 years from its date. An update released after that is refused
    with *Renew license*; the version you have keeps working. Without a key you get every update.

---

## Diagnostics and crashes

- **Logging is on by default**, to `%APPDATA%\Newtpad\logs\newtpad.log` (append, rolled at 2 MB), with
  breadcrumbs of which command ran. Settings ▸ About ▸ *Open logs folder* opens it.
- **Crash handling.** An unhandled exception (an Odin panic or assert too) writes a `.dmp` minidump,
  **saves your unsaved work**, then writes a `.txt` report with the newest 160 breadcrumbs, the fault
  address and registers, and each frame as `newtpad+0x…` (every release keeps a PDB, so a report can be
  symbolized, §6fa). Your user folder is written as `%USERPROFILE%`, and file paths are not logged. A
  box then offers a **prefilled GitHub issue**, the crashes folder, or close, and warns that the
  `.dmp` can hold text from your files and must not be posted. Nothing is sent automatically.
- **GPU loss** (driver update, TDR, RDP change) writes the session, says what happened, and exits
  cleanly.
- **Network use, all of it:** the update check and download (GitHub only), images from the internet in
  HTML Read only when you allow them, and Windows' sign-in to a share only after the question or from
  your list. No telemetry.

---

## Keyboard reference

Everything with a default chord, from `default_bindings` in `commands.odin`. Contexts other than the
editor are noted.

### Editor

| Chord | Command |
|---|---|
| `←` `→` `↑` `↓` | Move caret (with `Shift`: extend selection) |
| `Ctrl+←` `Ctrl+→` | Move word left / right |
| `Home` `End` | Line start / end |
| `Ctrl+Home` `Ctrl+End` | Start / end of file |
| `PgUp` `PgDn` | Page up / down |
| `Backspace` `Delete` | Delete backward / forward |
| `Ctrl+Backspace` | Delete word backward |
| `Enter` | Insert newline |
| `Tab` | Insert tab (indents a live column rectangle) |
| `Ctrl+Z` / `Ctrl+Y` (or `Ctrl+Shift+Z`) | Undo / Redo |
| `Ctrl+A` | Select all |
| `Ctrl+C` `Ctrl+X` `Ctrl+V` | Copy / Cut / Paste |
| `Esc` | Clear selection (and any column rectangle) |
| `Ctrl+S` | Save |
| `Ctrl+Shift+S` | Save as… |
| `Ctrl+N` `Ctrl+O` `Ctrl+W` | New tab / Open… / Close tab |
| `Ctrl+Shift+T` | Reopen closed tab |
| `Ctrl+Tab` (`Shift+`) | Next / previous tab |
| `Ctrl+PgDn` `Ctrl+PgUp` | Next / previous tab |
| `Ctrl+F` | Find |
| `Ctrl+H` | Replace |
| `Ctrl+L` | Show only matching lines |
| `Ctrl+Enter` | Replace match |
| `Ctrl+Alt+Enter` | Replace all |
| `Ctrl+G` | Go to line… |
| `Ctrl+P` | Command palette |
| `Ctrl+,` | Settings |
| `Alt+↑` `Alt+↓` | Move line up / down |
| `Ctrl+Shift+D` | Duplicate line |
| `Ctrl+Shift+K` | Delete line |
| `Ctrl+J` | Join lines |
| `Ctrl+/` | Toggle line comment |
| `Ctrl+D` | Select next occurrence |
| `Alt+Shift+↑` `Alt+Shift+↓` | Extend column selection up / down |
| `Alt+Shift+←` `Alt+Shift+→` | Extend column selection left / right |
| `Alt+Z` | Word wrap |
| `Alt+Shift+Z` | Wrap log lines at fields |
| `Alt+Shift+F` | Format document |
| `Ctrl+T` | Table view |
| `Ctrl+M` | Markdown view: Write → Read → Split |
| `Ctrl+=` / `Ctrl+-` / `Ctrl+0` | Zoom in / out / reset (numpad `+`/`-` too) |
| `Ctrl+F2` | Toggle bookmark on this line |
| `F2` / `Shift+F2` | Next / previous bookmark |
| `F6` / `Shift+F6` | Next / previous part of the window |
| Apps key / `Shift+F10` | Context menu at the caret |
| `Alt` (tap) | Menu keyboard mode |
| `Alt+F` `Alt+E` `Alt+V` | Open the File / Edit / View menu |

### Find card

| Chord | Command |
|---|---|
| `Enter` / `Shift+Enter` | Next / previous match (in the replace field: replace and advance) |
| `F3` / `Shift+F3` | Next / previous match |
| `Tab` | Switch between the search and replace fields |
| `Esc` | Close find |
| `Ctrl+F` | Leave the filter view, back to search |
| `Ctrl+H` | Toggle the replace row |
| `Ctrl+L` | Toggle the filter view |
| `Ctrl+V` | Paste into the field |
| `Alt+C` `Alt+W` `Alt+R` `Alt+A` | Match case / whole word / regular expression / all tabs |
| `Alt+X` | Show nearby lines (filter view) |
| `↓` | Give the keyboard to the filtered list (`Enter` jumps, `Esc` or `Tab` goes back) |
| `PgUp` `PgDn` | Page the filtered list |

### Table cell edit

`Enter` commit · `Esc` cancel · `Tab` commit and move to the next cell · `←` `→` `Home` `End` within the
cell · `Backspace` `Delete`.

### The Settings sheet, the undo-history panel, the palette, menus, the footer

`Esc` closes or goes back · `↑`/`↓` move (menus, palette, history) · `←`/`→` or `Tab` move along the
footer and the focused part of the window · `Enter` activates.

### Commands with no default chord

Reachable from the palette (`Ctrl+P`, then `>`), from a menu, or by binding them in `keys.txt`:

- **Menu + palette:** Open recent… · Reload from disk · Open link · Exit · Undo history… · Sort lines · Sort lines Z to A · Remove duplicate lines · Unwrap lines ·
  Reflow paragraph · Trim trailing whitespace · UPPER / lower / Title Case · File type… · Reopen as
  UTF-8 / UTF-16 LE / Windows-1252 · Save as UTF-8 / UTF-16 LE / Windows-1252 · Line endings CRLF / LF.
- **Palette (and Settings), no menu row:** Edit Current Theme… · Edit Keybindings… · Edit Color Rules… ·
  Open Settings File · Open Logs / Themes / Languages Folder · Font... · Check for Updates · Install
  Update · Restart to Finish Update · Install Newtpad on This PC · Enter License Key · Remove License
  Key · Buy a License · First Row Is Data · Show Context Lines · Show Images from the Internet · Toggle
  Task Checkbox · Focus the Status Bar.
- **Menu only** (they act on the tab or column the menu was opened on): Show in File Explorer · Copy
  file path · Close other tabs · the table header's sort and filter rows · Copy cell / row.

*Known dead entries (not re-verified 2026-12-18):* **Extend Column Selection Left** and **Right** appear
in the palette but do nothing from it — they read the `Shift` state of the key event that ran them,
and the palette supplies none. `Up`/`Down` work.
