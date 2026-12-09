# 02 - Competitors and feature research (2026-12-09, v0.91.0)

**Method and honesty.** Tags: **[READ]** = fetched this session from the cited URL (or, for Obsidian,
extracted from the `app.css` inside the locally installed `obsidian.asar` into the scratch dir
`...\newtpad-audit\02-competitors\app.css`; read-only, nothing in the repo or in Obsidian was touched).
**[RECALL]** = from memory of the product, not re-checked today; treat as a lead. Several fetches
returned thin summaries (WebFetch runs a small model over the page), so "page does not say X" means
"not in the summary", not "the product lacks X". Existing work is not repeated: `docs/features.md`,
`docs/requested-features.md` (incl. the 2026-08-04 cuts: archive tree, Monaspace, folding, diff,
spellcheck, theme-contrast warnings, Explorer preview), `research/demand-side-feature-research.md`,
`docs/audits/2026-08-04/08-market-research.md`, `docs/preview-compare.md`, HANDOFF 6de.

## Verdict

Newtpad's feature set is already wider than its wedge needs; the gaps that matter are (1) the
**plain-text line-editing basics every competitor has** and Newtpad lacks (duplicate/delete line,
toggle comment, outdent, trim trailing whitespace, case change, select-next-occurrence, show
whitespace, bracket match), (2) **log-reader behaviours** that klogg/lnav/BareTail made the standard
(reliable follow with stick-to-bottom/pause, context around a filtered line, content-based format
detection with a manual override), and (3) **a declarative user format for colouring**, which none of
the hand-lexer approach can currently give users. Of Wyatt's asks, right-click menus and the
filter-context interaction are cheap given what already exists (a menu system with tab and
table-header menus; a filter view that already maps filtered lines to document lines). The Obsidian
fidelity gap is now mostly *what is not rendered at all* (callouts, wikilinks, `==highlight==`,
tags, footnotes, math, mermaid, embeds, properties) and *code token colours*; v0.91.0 already
matched the geometry. The recommended user colouring format is a small TOML/INI-style
rule file with anchored regexes and role names (section B5), not Sublime-syntax or Tree-sitter.

---

## Part A - Features to add, ranked by value for cost

Already in Newtpad and therefore excluded: tabs, hot exit, find/replace/regex, filter lines, column
selection, sort/dedupe lines, unwrap/reflow, format JSON/XML/CSS/HTML, bookmarks, markdown
preview/split, CSV grid, link ctrl-click, themes, colour rules, undo-history panel, command palette,
rebindable keys, encoding menu, atomic save, tab and table-header context menus.

Fit: **in** = Notepad-first core, **edge** = fits only if cheap/opt-in, **out** = IDE/other product.
Cost: S (days), M (about a week), L (weeks). "Who" lists the apps I believe have it [RECALL unless a
URL is given].

| # | Feature | Who has it | Fit | Cost | Demand evidence |
|---|---|---|---|---|---|
| 1 | **Right-click context menus for every surface** (editor, gutter, filter view, preview, tab, table cell) | all of N++, Sublime, VS Code, Win11 Notepad, Obsidian | in | M | Wyatt asked; right-click "was never built, not broken" (HANDOFF 6de); every competitor has it. See B1 |
| 2 | **Reliable tail-follow**: stick-to-bottom, pause on scroll-up, "following" indicator, resume on End | klogg `f` + scroll-past-end [READ], BareTail [READ page: "follow tail"], lnav, EmEditor, N++ Monitoring | in | S-M | Wyatt's live bug #5; `demand-side` large-file lens; the log crowd is the stated wedge. See B3 |
| 3 | **Context lines around a filter hit** (+/-N inline expand, and jump-and-return) | lnav `z`/`Shift+Z` [READ]; klogg dual pane [READ]; Sublime/VS Code search context | in | S-M | Wyatt asked. See B2 |
| 4 | **Content-based type detection + manual "Language/View" override, remembered per file** | Sublime `first_line_match` [READ], Rainbow CSV delimiter sniff on Plain Text [READ], lnav format sniff [READ], VS Code status-bar language picker [READ], Kate | in | M | Wyatt's live bug #6 (.txt log/CSV). See B4 |
| 5 | **Line-editing basics**: duplicate line, delete line, join lines, toggle line comment, outdent (Shift+Tab on selection), indent selection | N++, Notepad3/4, Sublime, VS Code (all) | in | S | Verified absent in `commands.odin` (only Move_Line_Up/Down exist). Universal in every "power notepad" |
| 6 | **Trim trailing whitespace**, convert tabs<->spaces, UPPER/lower/Title case | N++, Notepad3/4 (text tools [READ: Notepad4 README]), Sublime, EmEditor | in | S | Config/log cleanup is the wedge; absent today (only sort/dedupe/unwrap/reflow) |
| 7 | **User-definable colouring format** (declarative file) | N++ UDL [READ], Sublime `.sublime-syntax` [READ], lnav JSON formats [READ], klogg highlighter sets [READ], BareTail custom highlights [READ] | in | M | Wyatt asked. See B5 |
| 8 | **Select next occurrence (Ctrl+D) / mark all occurrences of word**, with a match-count | Sublime, VS Code, Notepad3/4 "mark occurrences" [READ: Notepad4], N++ smart highlighting | in (highlight half), V2 (multi-caret half) | S (highlight) / L (multi-cursor) | Demand research's #1 gap (4 of 6 lenses); multi-cursor ruled V2, but "highlight other occurrences of the word under caret" needs no multi-cursor and is S |
| 9 | **Show whitespace / EOL / tab marks** toggle | N++, Notepad3/4, Sublime, VS Code, EmEditor | in | S | Needed to debug CRLF/tabs in config and CSV; fits the encoding/EOL status cells already there |
| 10 | **Matching bracket highlight + jump (Ctrl+M-style)**, auto-close optional | all code-capable editors; Notepad4 auto-insert braces [READ] | in | S | Cheap on a lexer-aware grid; JSON/YAML/config users |
| 11 | **Find in all open tabs** (and result list with click-to-jump) | N++, Sublime, EmEditor, VS Code | in | M | Closest thing to the "second window" scenario that does not need a project tree; Find-in-Files across a folder is **edge** |
| 12 | **Smart paste / paste-as-plain, paste history ring** | Win11 Notepad (plain), Sublime (Ctrl+Shift+V), Clipboard managers | edge | S | Scratchpad users; low cost, low risk |
| 13 | **Column statistics / per-column filter values in the grid** (counts, distinct, min/max) | Modern CSV "Column Analysis"/"Statistics" [READ], Tad | edge | M | Newtpad already has sort/filter in grid; stats is the next obvious ask from a CSV user, but do not become a spreadsheet |
| 14 | **Highlight/mark lines persistently ("Mark" with colours) and filter by mark** | klogg marks + `v` filtered-view visibility modes [READ], lnav `m`/`u` [READ], N++ Bookmark/Mark | in | M | Extends existing bookmarks; lets a filtered view "always show marked lines" (klogg default [READ]) |
| 15 | **Timestamp-aware features for logs** (time-range filter, jump to time, "N seconds gap" marker) | lnav, LogExpert (timestamp column) [RECALL], klogg (no) | edge | L | Great for the wedge but needs format detection first (#4, #7); defer |
| 16 | **Go to matching line in the other view / sync scroll** already exist in Split; add **"split the same file in two views"** | N++ (clone), Sublime (clone), VS Code | edge | L | Only if the filter-context UI chooses a split pane (B2 option C) |
| 17 | **Auto-save / session snapshots to a visible "Recover" list** | Win11 Notepad, Sublime hot exit | in (partly there) | S | Hot exit exists; a recent/closed-tab list ("Reopen closed tab" Ctrl+Shift+T) is the cheap adjacent piece |
| 18 | **Reopen closed tab** (Ctrl+Shift+T) and **recent files** list | browsers, Sublime, N++, VS Code | in | S | Not in features.md; trivially cheap with session code |
| 19 | **Hex-ish "show non-printing / invalid byte" view for binary-ish files** | EmEditor, N++ plugin, 010 Editor | edge | M | Needed when a "log" has NULs; at minimum render control chars visibly |
| 20 | **Compare two tabs (simple diff)** | N++ ComparePlus, Win11 no, EmEditor | **out** (cut 2026-08-04) | L | Listed so the audit does not re-raise it: already ruled out |

Notes on the table.
- Rank is value/cost for the "second window" buyer (logs, CSVs, configs), highest first, with #1-#3
  boosted because Wyatt asked and they unblock his reported bugs.
- Things competitors have that I deliberately do **not** list because already decided out: code
  folding, spellcheck, macros (still "never decided"), LSP, terminal, Explorer preview, AI features
  (Win11 Notepad now ships Copilot rewrite and Markdown tables [READ:
  https://www.windowscentral.com/microsoft/windows-11/how-to-use-markdown-table-support-in-notepad-on-windows-11 ,
  https://blogs.windows.com/windows-insider/2025/11/21/notepad-update-begins-rolling-out-to-windows-insiders/ ];
  the demand corpus says the audience rejects AI, which is a positioning asset).
- Win11 Notepad is moving *toward* Newtpad's territory (tabs, markdown, tables, spellcheck, autosave
  [secondary report]); the differentiators remain speed, huge files, no-account, no AI, grid/filter.

---

## Part B - Deep dives

### B1. Context (right-click) menus

Newtpad today: a tab-strip menu (Reveal, Copy Path, Close, Close Others) and a table-header menu
exist (`commands.odin` Tab_* / Table_*), the menu system exists (`menu.odin`), but the editor,
gutter, filter view, preview and table cell have no right-click (HANDOFF 6de: the one-shot press is
cleared by `window_clear_oneshot_presses` before anything reads it).

What the reference apps put in them [RECALL, from using them; item order approximate]:

- **Notepad++ editor**: Cut, Copy, Paste, Delete, Select All; Open File / Search on Internet
  (selection-aware); Toggle Single/Block Comment; Style All/One Token / Clear Style; Hide Lines;
  plugin commands. **Tab**: Close, Close All BUT This, Close to Left/Right, Close All Unchanged,
  Save, Save As, Open Containing Folder, Open in Default Viewer, Move/Clone to Other View, Rename,
  Move to Recycle Bin, Read-Only, Copy Full Path / Filename / Dir, Pin Tab. **Gutter** (margin):
  Bookmark toggle area; Fold commands.
- **Sublime**: editor menu is Cut/Copy/Paste, Select All, Expand Selection, Add Cursor to selection,
  Go to Definition, Reveal in Side Bar, Copy File Path, Open Containing Folder, Reveal in Explorer,
  plus Command Palette hook. **Tab**: Close, Close Other, Close Right, Copy Path, Reveal, Rename,
  Move, Pin.
- **VS Code**: editor: Go to Definition..., Cut, Copy, Paste, Command Palette; tab: Close, Close
  Others, Close to the Right, Close Saved, Copy Path, Copy Relative Path, Reveal in Explorer,
  Reopen With..., Pin, Keep Open. **Gutter/line-number**: breakpoint and folding items.
- **Win11 Notepad**: Undo, Cut, Copy, Paste, Delete, Select All, Right-to-left reading order, Show
  Unicode control characters, Insert Unicode control character, IME items, and (AI builds) Rewrite.
  Tab menu: Close tab, Close other tabs, Close tabs to the right, Copy path/Open file location.
  Tables (Markdown mode) add Insert/Delete row/column [READ via search summary above].
- **Obsidian**: editor: Cut/Copy/Paste, Select All, Add link, Add external link, Format (bold,
  italic, strike, highlight, code, math...), Paragraph, Insert; reading view: Copy, Select all, and
  link-specific Open/Open in new tab/Copy URL on a link.

**Recommendation (item lists, in order, separator groups with `|`).** Keep to what Newtpad can
already do; every item is an existing command or a trivial wrapper, which also satisfies "commands
declared once".

- **Editor**: Undo, Redo | Cut, Copy, Paste, Delete, Select All | *(selection only)* Find Selection
  (Ctrl+F seeded), Filter Lines Containing Selection, Sort Lines, Remove Duplicate Lines, Copy as
  Path-less Plain | *(on a link)* Open Link, Copy Link | Format Document | Bookmark Toggle | Word Wrap
  toggle. Hide anything inapplicable rather than greying more than two rows.
- **Gutter (line numbers)**: Toggle Bookmark, Copy Line Number, Copy Line, Select Line, Go to Line...
  Right-click on a line number should also select that line (VS Code/N++ convention).
- **Filter view (Ctrl+L)**: **Show in Context** (see B2) as the first item, then Copy Line(s), Copy
  Line Number, Open Line in Document (what a click does today), Select All, Filter by Selection
  (refine), Clear Filter. This is the one item set with no equivalent in editors; it is klogg/lnav's
  behaviour.
- **Preview**: Copy (enabled only with width), Select All, Copy as Markdown (source of the selected
  blocks, not rendered text; Obsidian/Typora both offer a "copy as markdown"), Open Link / Copy Link
  Address on a link, Scroll Editor to Here (existing double-click in Split), Preview Column Width
  (the v0.91.0 control). This also closes Wyatt's bug 7 from the menu side.
- **Tab**: existing four plus Close to the Right, Reopen Closed Tab, Save, Save As, Reveal in
  Explorer (exists), Copy Name, Pin (later).
- **Table cell**: Copy Cell, Copy Row, Copy Column, Edit Cell, Sort/Filter by this column (reuse the
  header-menu commands against the clicked column), Open Link.

Mechanics to copy: menu opens at the press, selection under the pointer is preserved if the press is
inside it and replaced by caret placement if outside (every editor above does this); keyboard
equivalents (`Menu` key / `Shift+F10`) open the same menu at the caret. The existing "one layout per
widget" rule applies: the menu items must be produced by one `*_menu_items(ctx)` per surface.

### B2. Seeing surrounding lines from a filtered view without losing the filter

Models that exist:

1. **Dual pane, main + filtered (klogg/glogg).** The filtered pane shows matches; the main pane
   shows the whole file; matches carry a marker in both. Marks are shown in the filtered view by
   default and `v` toggles marks/matches visibility [READ:
   https://raw.githubusercontent.com/variar/klogg/master/DOCUMENTATION.md]. The summary I fetched did not
   confirm that clicking a filtered line scrolls the main pane, but this is how glogg works [RECALL].
2. **Inline +/-N context (lnav).** `z` / `Shift+Z` add/remove one *message* of context around each
   filtered hit, in the same view, with context lines visually dimmed [READ:
   https://docs.lnav.org/en/latest/hotkeys.html]; the filter stays on. This is grep -C as a keystroke.
3. **Search context lines (Sublime Find Results, VS Code Search Editor).** Sublime's Find in Files
   has a "Show context" toggle that includes N lines around each hit in the results buffer; VS Code's
   Search Editor has `search.searchEditor.defaultNumberOfContextLines` (default around 1) and
   `Ctrl+Alt+Enter`-style context controls [RECALL, both].
4. **Peek popup (VS Code).** "Peek Definition/References" shows a small inline editor under the hit
   without leaving the list [RECALL]; no such thing in log tools.
5. **Jump-and-return.** Click a result, view jumps to the document; a "Back to filter" returns to the
   filtered view with scroll/selection preserved (N++ search-results panel is the weak form:
   double-click jumps in the editor, the result list stays) [RECALL].
6. **Notepad++ "Find result" panel** keeps a persistent list under the editor; clicking jumps in the
   main view with a highlighted line; no context lines unless the pattern includes them [RECALL].

Fit with Newtpad: the filter view already has a gutter of true line numbers and a click that jumps to
the whole document, but that click *loses the filter* (you land in the full view). That is the exact
complaint.

**Recommended (two layers, both cheap):**

- **Primary: inline context toggles in the filter view itself (lnav model, as `Ctrl+Up/Down`-style
  or `+` / `-` keys and a banner chip `+2`).** Add a per-filter context radius N (0..N, default 0)
  to the filtered list, with context lines drawn dimmed and match lines normal, separated by a thin
  `--` gap marker where non-adjacent groups meet (grep -C's convention). The model is just "matched
  line set grown by N on each side, merged"; the gutter already shows real line numbers. Right-click
  on a line gives **Show Context Here** (expands only that hit) and the banner shows the radius.
  This answers "inspect surrounding lines without losing the filter" literally.
- **Secondary: jump-and-return.** Make a filtered-line click or Enter open the document at that line
  while *remembering the active filter*; `Esc` or `Ctrl+L` returns to the same filtered scroll
  position (the filter text is already retained, so this is state, not new UI). Optionally a
  peek: a read-only inline excerpt of +/-5 lines beneath the clicked row (VS Code peek), which is
  a variation of the primary and not needed if radius works.
- **Not recommended now:** klogg-style permanent split (B2.1). It is the heaviest to build (two
  scroll/hit-test/hover pipelines, a splitter, cross-pane sync) and Newtpad has just paid the
  "one layout per widget" cost on Split markdown; spend it only if you also want #16.

### B3. Tail-follow of growing logs

How each decides things:

| App | Watch mechanism | Follow trigger / stop | Locking |
|---|---|---|---|
| **klogg** | OS native watcher by default, optional polling for network shares; follow needs a watcher; fast-modification detection checks only first/last parts of the file [READ DOCUMENTATION.md] | `f` toggles follow; "possible to enable follow by scrolling past the end of file" (configurable) [READ]; "Follow file on load" session setting [READ]. Auto-refresh of *search results* is a separate option [READ] | not stated in my fetch |
| **lnav** | Reads, detects growth, loads new data; `=` pauses/unpauses loading [READ hotkeys] | `End`/`G` jump to bottom; the view follows when at the bottom [RECALL]; the hotkey page did not document pause-on-scroll-up | not stated |
| **BareTail** | not stated in fetch | "follow tail mode" like `tail -f`; scroll anywhere in the file instantly [READ https://www.baremetalsoft.com/baretail/]; stops following when you scroll [RECALL] | not stated |
| **Notepad++ Monitoring (tail -f)** | polls and reloads; per forum reports it reloads the whole file and jumps to the last screen, is only reliable when the writer flushes/closes, and jumps the view away if you scrolled [READ via search summary of community.notepad-plus-plus.org posts 46476/46477/79146] | View > Monitoring: always scrolls to end while on; users ask for "preserve position when scrolled away" | reported to work without exclusive lock but disables editing [RECALL] |
| **VS Code** | file-watcher (parcel/ReadDirectoryChangesW class) reloads clean editors; no tail mode in the editor; Output panel/log files have a scroll-lock toggle [RECALL] | Output panel: auto-scroll unless Scroll Lock | no |
| **EmEditor** | the "Auto Reload"/"Always Scroll to End" options in Monitor features [RECALL; the feature page I fetched did not list them] | scrolls to end if you were at the end | opens share-all [RECALL] |

Common design, the one to copy:

1. **Stick-to-bottom is derived, not a mode:** if the view's last visible line is the last line
   *at the moment of the update*, keep it pinned after the append; otherwise leave scroll exactly
   where it is. Scrolling up un-pins implicitly; scrolling to the end (or `End` / `Ctrl+End`) re-pins.
2. **A visible state indicator:** klogg/BareTail show "following"; lnav shows a pause marker. Newtpad
   should show `FOLLOWING` (or an arrow chip) in the status bar, and a `NEW LINES v` hint when
   unpinned and growth arrives (the browser-chat convention).
3. **Detect growth by polling stat (size + mtime) at about 1 Hz** and treat shrink/truncation as a
   rotate: reload from the top and say so (klogg: "if the file is overwritten, search results are
   cleared" [READ]). Newtpad already polls once a second and has "absorb as append" for UTF-8,
   BOM-less, unmodified buffers; the missing parts are the pin logic, the indicator, and that the
   absorb path must also cover mmap-detach and the filter view (klogg's separate "Auto-refresh"
   shows filtered results are the usual miss).
4. **Never hold a handle:** open share-read/write/delete, read the tail, close. Mapping a growing file
   defeats this on Windows (the mapped-file truncation/delete restrictions documented in
   `features.md`), so the follow path should prefer small private reads of the appended range over
   remapping.

### B4. Content-type detection and manual override

- **Notepad++** [RECALL]: extension -> language (user-defined UDL extensions override built-ins
  [READ npp-user-manual UDL page]); Language menu sets the lexer manually for the session only; no
  content sniffing beyond shebang/`<?xml`/`<?php` for untitled/extensionless. Per-file memory only via
  the session.
- **Sublime** [READ https://www.sublimetext.com/docs/syntax.html]: `file_extensions` list and
  `first_line_match` regex tested "against the first line of a file with no recognized extension".
  Manual override via the syntax picker in the status bar; the choice is stored in the view's settings
  and persisted in the session/workspace [RECALL]; `Open all with current extension as...` makes it
  per-extension permanently.
- **VS Code** [READ via search summary of https://code.visualstudio.com/docs/languages/overview]:
  extension default; `files.associations` (glob -> language id, user settings override extensions);
  status-bar language indicator -> "Configure File Association for '.txt'"; `files.defaultLanguage`
  for new files. Shebang/`firstLine` regex is a language-contribution field and ML language detection
  (`workbench.editor.languageDetection`) applies only to untitled editors [RECALL].
- **Kate** [RECALL; the docs.kde.org page returned 404]: per-syntax-definition `extensions`,
  `mimetype`, and magic/first-line; priority number; modelines; a "Mode" menu (`Tools > Mode`) and
  Highlighting submenu for overrides; a file-type config dialog stores globs per mode.
- **Vim** [RECALL]: `ftdetect` scripts (glob patterns), shebang detection, modelines, `:set ft=`.
- **Rainbow CSV** [READ https://github.com/mechatroner/vscode_rainbow_csv]: delimiter auto-detection on
  "Plain Text" and `*.csv` files by analysing the first few lines; per-file override with a status-bar
  picker or `files.associations`.
- **lnav** [READ docs.lnav.org formats]: tries each format against the first lines (up to 15,000 by
  default); "quality" picks the winner; first match sticks for the file; `file-pattern` can scope a
  format.

How CSV-in-.txt and log-in-.txt actually get recognised: nowhere by default *except* Rainbow CSV and
lnav, which sniff content. Everything else needs the user to override.

**Recommendation.** One detection function `detect_kind(path, first 64 KB) -> {Log, CSV, TSV, JSON,
XML, ...}` run on open for any extension that has no strong lexer binding (`.txt`, no extension, `.dat`,
`.out`), with a **status-bar "type" cell (click -> menu)** next to Encoding/Line-ending to override.
Heuristics, cheap and conservative:
- *CSV/TSV*: the first up to 20 lines each contain the same count (>=1) of one delimiter among
  `, \t ; |`, count constant across at least 80% of lines, not in a code-like context; require 2+ lines.
- *Log*: at least 60% of the first 50 non-blank lines start with a timestamp pattern
  (`\d{4}-\d\d-\d\d[ T]\d\d:\d\d`, `\[?\w{3} \d+ \d\d:\d\d`, ISO `Z`) or contain a level token in the
  first 40 bytes.
- *JSON/XML*: first non-space byte `{`/`[`/`<` (the Format Document code already does this).
Remembering the override: store `kind=` per path in the session file (the same place caret/scroll are
stored) *and* offer "Always treat `.txt` files in this folder as ..." only if requested, as a
`rules`-style line (Principle #3: fight options). The auto-detected guess should be shown in the
status cell so a wrong guess is visible rather than silent. This also unblocks Wyatt's bug 6 for
Ctrl+T, which gates on the extension.

### B5. User-definable syntax colouring

| Approach | Author effort | Power | Huge files / long lines | Implementation cost for a hand-rolled, no-dependency editor | Security |
|---|---|---|---|---|---|
| **Notepad++ UDL** [READ npp-user-manual] | GUI dialog or XML; 8 keyword groups, 8 delimiter pairs, comments, numbers, operators | low-medium: no context stack beyond delimiters; no Unicode in operators/delimiters; colours not theme-tied | line-local scanner, fast | M: a fixed-shape scanner with groups and delimiters, no regex | declarative, safe |
| **`.sublime-syntax`** [READ sublime docs] | YAML, `match` regexes with push/pop context stack and scopes | high; regexes run one line at a time; `branch/fail` rewinds at most 128 lines | resumable per line with a stack; good; long lines can blow regex time | L: needs a regex engine with Oniguruma-ish features (lookbehind, backrefs) and a scope->theme mapping | safe-ish; regex DoS on long lines |
| **TextMate grammar** (`.tmLanguage`, VS Code) [RECALL] | JSON/plist, same model as Sublime; huge ecosystem of existing grammars | high | known to be slow on long lines; VS Code caps tokenization per line | L (Oniguruma dependency) | same |
| **Tree-sitter queries** [RECALL] | needs a compiled parser per language (C) plus `.scm` highlight queries | highest, incremental, accurate | very good incremental, excellent | L+ and breaks "no dependencies / small exe"; parsers are native code | native code per language |
| **Kate XML** [RECALL] | verbose XML with contexts, `RegExpr`, keyword lists, `lineEndContext` | high; very mature (about 300 definitions) | line-oriented, resumable | L (same as Sublime) | safe |
| **Vim syntax** [RECALL] | vimscript `syn match/region/keyword` | high but arcane | known slow without sync points | M-L; imperative language | script surface |
| **lnav formats** [READ docs.lnav.org] | JSON: `regex` or JSON-line `file-type`, `timestamp-format`, `level` map, `value` kinds, `highlights`, `sample` that must match | purpose-built for *logs*, with samples validated at load | line-oriented, bounded by first N lines for detection | M: regex on a line + field map; no stack | declarative |
| **klogg highlighter sets** [READ README] | GUI list of (regex or literal, fore/back colour), several sets switchable | small: just match->colour | one regex per rule per visible row | S | declarative |
| **EmEditor** [RECALL; page did not detail] | "Syntax Highlighting" with custom config property sets: keyword files, delimiters, comments | medium | fast | M | declarative |

Newtpad's constraints: hand-written lexers, viewport-only lexing, no new dependency, huge files, a
locked "no generic scripting" plugin rule, a role-name theme system, and the existing
`core:text/regex`-based find (Odin's regex, line-aligned). A declarative file is allowed.

**Recommendation: a small line-oriented rule file, in the style of lnav + klogg, with role names, not a
context-stack grammar.** Reasons: (1) every user complaint in scope is "colour this column/level/word
in a log or config", which is line-local; (2) a context stack adds the cost class of Sublime/Kate (and
the need for resync anchors that Newtpad's existing viewport lexing already approximates for hand
lexers); (3) the regex engine already exists; (4) colouring by theme role (not RGB) keeps Dark/Light
correct, which UDL notably does not [READ]. Add *one* extra primitive beyond rules, a **delimited
region** (`begin`/`end`, optional `escape`, optional `multiline`) so that strings and block comments
work without a stack: a region is a state carried in/out of a line, which the viewport resync can
rebuild from an anchor exactly like the C-family lexers do today. Safety: cap pattern length, cap
total rules, compile regexes once, and bound the work per row (the 4096-byte per-line cap already used
for links) so a hostile or sloppy pattern cannot stall a frame. Keep it per-file-type in
`%APPDATA%\Newtpad\syntax\*.syn`, hot-reloaded on save exactly like `rules.txt`/`theme`.

Sketch (TOML-flavoured, order = precedence, anchors allowed because matching is per visible row):

(a) **A log format** (`syntax\app-log.syn`):

```
name        = "App log"
match_ext   = [".log", ".txt"]
match_first = '^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d'   # content-detect rule: first non-blank line

[[rule]]   # whole-line timestamp prefix, with named captures coloured separately
re     = '^(\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d(?:[.,]\d+)?)\s+(\w+)\s+\[([^\]]+)\]'
colors = { 1 = "Text_Dim", 2 = "@level", 3 = "Accent_Alt" }   # @level = map below

[level]    # maps captured text -> theme role, case-insensitive
ERROR = "Syntax_Error" ; FATAL = "Syntax_Error"
WARN  = "Syntax_Warning" ; INFO = "Syntax_String" ; DEBUG = "Text_Dim" ; TRACE = "Text_Dim"

[[rule]]   # inline: durations and ids
re   = '\b\d+(?:\.\d+)?(?:ms|us|s)\b'
role = "Syntax_Number"
[[rule]]
re   = '\b[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\b'
role = "Syntax_Constant"

[[sample]]   # validated at load, as lnav does [READ]; a mismatch is reported, never fatal
line  = "2026-12-09 14:03:22,481 ERROR [worker-3] connect timed out after 30.0s"
level = "ERROR"
```

(b) **A simple keyword language** (`syntax\toy.syn`):

```
name      = "Toy"
match_ext = [".toy"]
keywords  = { Syntax_Keyword = ["let","fn","if","else","return","while"],
              Syntax_Type    = ["int","str","bool"] }
numbers   = true

[[region]]
role = "Syntax_Comment"  ; begin = "//"  ; end = "$"          # line comment
[[region]]
role = "Syntax_Comment"  ; begin = "/*"  ; end = "*/" ; multiline = true
[[region]]
role = "Syntax_String"   ; begin = '"'   ; end = '"'  ; escape = "\\"
[[rule]]
re = '\b[A-Z][A-Za-z0-9_]*\b' ; role = "Syntax_Type"
```

This is a design sketch, not a verified implementation; role names are placeholders for the theme's
real syntax roles. It extends, rather than replaces, `rules.txt` (which stays the quick literal
substring tool).

### B6. Obsidian reading-view fidelity

All "[READ app]" values below were extracted from `app.css` in the locally installed
`obsidian.asar` (version installed on Wyatt's machine, 600,413 bytes), by grepping custom-property
declarations. Where I note defaults from the public docs instead I cite the URL. Reading view uses
**Prism** for code blocks; the editor uses CodeMirror (forum answer [READ:
https://forum.obsidian.md/t/what-is-the-default-code-block-theme/64772]; docs say "Editing view and Reading view use
different syntax-highlighting libraries" [READ https://docs.obsidian.md/Reference/CSS+variables/Editor/Code]), so a
Newtpad token palette can match the *reading* view by mapping Prism token classes to the `--code-*`
roles. `app.css` contains the Prism token selectors `.token.string/property/important/entity/attr/
variable/url/tag/symbol/selector/regex/punctuation/parameter/operator/number/namespace/keyword/
italic/inserted/function/doctype/deleted/constant/comment/class/char/cdata/builtin/prolog` [READ app].

**What a CommonMark renderer misses in Obsidian's reading view** (Obsidian features I am sure of from
`app.css` having styling for them, or from use [RECALL]):

| Feature | Obsidian behaviour | In Newtpad preview today |
|---|---|---|
| **Callouts** `> [!note] Title` | 13 types with colour + Lucide icon: note default blue, tip/important/summary cyan, warning/question orange, error/fail/bug red, success green, example purple, quote grey `158,158,158`; foldable with `+`/`-`. `--callout-border-opacity: 0.25`, `--callout-border-width: 0px`, `--callout-padding: var(--size-4-3) var(--size-4-3) var(--size-4-3) var(--size-4-6)`, `--callout-radius: var(--radius-s)`, title weight = font-weight + `--bold-modifier` (200) [READ app] | not rendered (plain blockquote) |
| **Wikilinks** `[[Page]]`, `[[Page\|alias]]`, `[[Page#Heading]]` | styled as links; unresolved links use `--link-unresolved-opacity: 0.7`, `--link-unresolved-decoration-color: hsla(var(--interactive-accent-hsl), 0.3)` [READ app] | shown as literal text |
| **Embeds** `![[note]]`, `![[image.png]]`, `![[x.pdf]]` | transclusion with `--embed-border-start: 2px solid var(--interactive-accent)`, `--embed-padding: 0 0 0 var(--size-4-6)`, `--embed-max-height: 4000px` [READ app] | not supported (images not handled at all per preview-compare.md section 8) |
| **Tags** `#tag` | pill: `--tag-background: hsla(var(--interactive-accent-hsl), 0.1)` (0.2 in some themes), `--tag-color: var(--text-accent)`, `--tag-padding-x: 0.65em`, `--tag-radius: 2em` [READ app] | plain text |
| **`==highlight==`** | `<mark>` with `--text-highlight-bg: rgba(var(--text-highlight-bg-rgb), 0.4)` [READ app] | plain text |
| **Footnotes** `[^1]` + list | superscript ref + footer section with a top divider; `--footnote-size: var(--font-smaller)`, `--footnote-gap: var(--size-4-1)`, divider `--footnote-divider-width: var(--border-width)` [READ app] | explicitly "not supported yet" (preview-compare.md section 8) |
| **Task lists** | real checkbox: `--checkbox-radius: var(--radius-s)`, size from `--checkbox-size` (`var(--font-text-size)` in the default theme per `app.css`; other themes 17/18px), `--checkbox-color: var(--interactive-accent)`, `--checkbox-border-color: var(--text-faint)`, marker colour `--text-on-accent`; checked items may get strikethrough/dim | task lists exist (features.md) - check checkbox geometry against these |
| **Table alignment** | `:---:` alignment honoured; `--table-border-width: 1px`, `--table-header-weight: calc(var(--font-weight) + var(--bold-modifier))`, header bg = table bg, row hover bg = table bg [READ app] | alignment done (v0.91.0) |
| **Math** `$...$`, `$$...$$` | rendered with MathJax; `--math-*` vars exist [READ presence only] | not rendered - cost L (no TeX engine); render source in a mono chip instead |
| **Mermaid** ` ```mermaid ` | rendered diagram | deferred (add-on exists) per requested-features |
| **Properties / front matter** | YAML rendered as a *Properties* panel (key/value rows with type icons), not as a code card; `--metadata-display-reading: block`, `--metadata-border-width: 0`, `--metadata-divider-width: 0px` (1px in some contexts), `--metadata-gap: 3px`, `--metadata-input-font-size: var(--font-smaller)` [READ app] | rendered as a "front-matter card" (HANDOFF 6de); not Properties-styled |
| **`%%comment%%`** | hidden in reading view [RECALL] | shown as text |
| **Highlight in code** | Prism per language (Obsidian bundles a language set; unknown fence = plain) | highlighted by existing lexers only; many languages missing, e.g. Python (no lexer) |
| **Indent guides** | `--indentation-guide-color: rgba(var(--mono-rgb-100), 0.12)` (active 0.3), width `--border-width`, reading indent `-0.85em` [READ app] (reading view draws thin vertical lines for nested lists) | not drawn |
| **hr** | `--hr-color: var(--background-modifier-border)`, `--hr-thickness: 2px` [READ app] | matched in 6de (2px) |

**Concrete default-theme values [READ app] (read from the installed `app.css`):**

- Base: `--font-text-size: 16px`; `--line-height-normal: 1.5`; `--file-line-width: 700px` (Wyatt's vault
  turns readable line length off, per 6de); `--p-spacing: 1rem`; `--heading-spacing: calc(var(--p-spacing) * 2.5)`;
  `--indent-size: 4`; `--list-indent: calc(var(--indent-unit) * var(--indent-size))`.
- Headings (size / weight / line-height; also `--h5-letter-spacing: -0.002em`, `--h6-letter-spacing: 0`):
  h1 **1.618em / 700 / 1.2**; h2 **1.462em / 600 / 1.2**; h3 **1.318em / 600 / 1.3**;
  h4 **1.188em / 600 / 1.4**; h5 **1.076em / 600 / 1.5**; h6 **1em / 600 / 1.5**. `app.css` also
  contains alternates h2/h3/h4/h5 weights of 680/660/640/620 (a variable-font/optical weight path;
  not the stock value). `--inline-title-*` copies the h1 values. These match what 6de recorded.
- Bold: `--bold-modifier: 200` (weight = font-weight + 200); italic inherits.
- Lists: bullet `--list-bullet-size: 0.3em`, `--list-bullet-radius: 50%`, `--list-bullet-end-padding: 1.3rem`;
  `--list-spacing: 0.075em`; marker colour `--list-marker-color: var(--text-faint)` (hover `--text-muted`,
  collapsed `--text-accent`); numbered `decimal`.
- Blockquote: `--blockquote-border-thickness: 2px`, `--blockquote-border-color: var(--interactive-accent)`,
  background transparent, style normal.
- Links: internal and external `--link-color: var(--text-accent)`, `--link-decoration: none` internal
  (hover underline), `--link-external-decoration: underline`.
- Accent: `--accent-h: 258; --accent-s: 88%; --accent-l: 66%` (purple, `hsl(258,88%,66%)`).
- Greys (dark): `--color-base-100 #dadada` text, `70 #b3b3b3` muted, `50 #666666` faint, `00 #1c1c1c`;
  light: `100 #222222`, `70 #5c5c5c`, `50 #ababab`, `00 #ffffff` [READ
  https://docs.obsidian.md/Reference/CSS+variables/Foundations/Colors].
- Code block: `--code-background: var(--background-primary-alt)`, `--code-border-width: 0px`,
  `--code-radius: var(--radius-s)`, `--code-size: var(--font-smaller)` (0.875em), `--code-white-space:
  pre-wrap`, `--code-normal: var(--text-normal)`.
- **Code token colours** (`app.css`, resolved against the extended palette): comment `--text-faint`;
  function **yellow**; important/regex **orange**; keyword **pink**; operator **red**; property **cyan**;
  punctuation `--text-muted`; string **green**; tag/symbol/constant **red**; value/number **purple**.
  Palette (dark / light): red `#fb464c / #e93147`, orange `#e9973f / #ec7500`, yellow `#e0de71 / #e0ac00`,
  green `#44cf6e / #08b94e`, cyan `#53dfdd / #00bfbc`, blue `#027aff / #086ddd`, purple `#a882ff / #7852ee`,
  pink `#fa99cd / #d53984` [READ Colors page].
  So in the default dark theme: keywords `#fa99cd`, strings `#44cf6e`, functions `#e0de71`, numbers
  `#a882ff`, comments `#666666`, operators `#fb464c`, properties `#53dfdd`.
  (Note: a `publish.css` I also fetched from `publish-01.obsidian.md` is Obsidian *Publish's* palette
  and differs - blue keywords, green `#40c057` - and must not be used as the app default.)

**What remains for Newtpad, prioritised** (preview geometry is done in v0.91.0):
1. Map code token colours to the Obsidian roles above (comment/keyword/string/function/number/
   operator/property/punctuation) for fences, since Newtpad's theme has its own syntax roles; add a
   lexer fallback so *any* language fence gets at least strings/numbers/comments (a generic "C-like"
   or shell-like lexer) - the table above shows Obsidian/Prism covers far more languages than
   Newtpad's 7 families.
2. Callouts (+ icon-less title and colour bar), `==highlight==`, `#tags` pills, footnotes, `%%comments%%`
   hiding: all inline/block tokens, no new engine, S-M each.
3. Wikilinks: render as a link; resolution against the file's folder (`.md` sibling lookup) reuses the
   existing path-link code. `![[embed]]` and images need decode/layout work (images are a separate
   L item).
4. Properties panel for front matter (key/value rows).
5. Indent guides in nested lists.
6. Math and mermaid: the only L items; render as source in a styled mono block until/unless an add-on.

---

## Prioritised recommendation list

1. **Right-click menus on every surface** (B1), editor first, filter view second (it carries the new
   "Show in Context" item). It also fixes Wyatt's "cannot copy from preview" from a discoverability angle.
2. **Filter-view context radius + jump-and-return** (B2): inline +/-N dimmed context lines with `--` gap
   markers; keep the filter on click-through.
3. **Tail-follow done properly** (B3): derived stick-to-bottom, un-pin on scroll up, `FOLLOWING` chip,
   truncate/rotate handling, also in filter view and table view.
4. **Content-type detection + status-bar override remembered per file** (B4), starting with log/CSV in
   `.txt`; remove every extension gate that has a content equivalent.
5. **Line-edit basics bundle** (Part A #5/#6): duplicate/delete/join line, toggle comment, outdent,
   trim trailing whitespace, case change. All trivially one-undo-step commands on existing line
   machinery.
6. **User colouring format** (B5): the `.syn` rule+region file, hot-reloaded, role-based, with samples
   validated at load; ship two or three built-in `.syn` files (log, access-log, ini) to prove it.
7. **Mark/highlight occurrences of the word under caret**, then **show whitespace**, then **bracket
   match** (Part A #8-#10): all S, all viewport-only.
8. **Obsidian token colours + callouts + highlight + tags + footnotes** (B6) as the Obsidian-fidelity
   batch; defer math/mermaid/embeds.
9. **Find in all open tabs** and **reopen closed tab / recent files** (Part A #11, #17-#18).
10. Everything else in the table (column stats, timestamp features, split views, hex view) only after the
    above, and only if the second-window buyer asks.

## What I did NOT cover or could not verify

- Zed, CudaText, Notepad3 (separately from Notepad4), EditPad, LogExpert, SnakeTail, Tad, Typora and
  File Pilot were not fetched; I used the demand corpus and memory only, so none of their specifics
  above is [READ]. Kate's docs URL 404'd.
- klogg's click-to-jump behaviour and context-line options were not confirmed by the doc summary; the
  lnav `z`/`Shift+Z` finding is confirmed. Notepad++ Monitoring internals come from forum summaries,
  not source.
- Win11 Notepad's right-click items and VS Code's/Sublime's menu items are from memory.
- Obsidian: values come from the stylesheet bundled in the installed version on this machine; I did
  not look at JS behaviours (callout folding, embeds) or at the community-plugin ecosystem. The Prism
  language list bundled by Obsidian was not enumerated.
- No Newtpad source was changed or built; no headless modes were run. No search-volume numbers.
- Costs (S/M/L) are estimates from the existing code structure (command table, menu system, lexers,
  filter view) read in `docs/features.md`/`commands.odin`, not from a spike.
