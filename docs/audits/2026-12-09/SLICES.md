# Audit 2026-12-09 — slice briefs

Read `BRIEF.md` first. Then read ONLY your own slice below. Your report file is
`docs/audits/2026-12-09/<slice-name>.md`.

---

## 02-competitors  (research, web)

Newtpad is "Notepad-first, not an IDE": tabs, session restore, find/replace, a filter-lines view
(Ctrl+L), command palette, markdown preview, CSV table view (Ctrl+T), syntax colouring, multi-GB
files. Read `docs/features.md`, `docs/requested-features.md`,
`research/demand-side-feature-research.md`, `docs/audits/2026-08-04/08-market-research.md` so you
extend that work and do not repeat it. Use web search/fetch on primary sources (official docs,
release notes, source repos, issue trackers). Cite URLs. Separate what you read from what you recall.

**Part A — features other apps have that Newtpad should include.** Survey: Windows 11 Notepad
(current), Notepad++, Sublime Text, VS Code (lightweight-editor aspects only), Zed, EmEditor,
EditPad, Kate, CudaText, Notepad3/Notepad4, klogg/glogg, lnav, BareTail/SnakeTail, LogExpert,
Tad/Modern CSV/Rainbow CSV, Obsidian, Typora, File Pilot (UX philosophy). For each candidate: which
apps have it, how it works mechanically (one paragraph), evidence of demand, fit (in-scope / edge /
out), rough cost. Rank the top 20 by value-for-cost. Exclude what Newtpad already has.

**Part B — deep dives on what Wyatt asked for.** For each: how the best 3–4 apps do it,
mechanically, and what Newtpad should copy.
1. **Context (right-click) menus**: the items in editor / tab / gutter / preview / table contexts
   in Notepad++, Sublime, VS Code, Win11 Notepad, Obsidian. Recommend an item list per Newtpad surface.
2. **Seeing surrounding lines from a filtered view without losing the filter**: klogg/glogg split
   main+filtered view, lnav, LogExpert, VS Code search peek/context lines, Sublime Find Results
   context, Notepad++ search-results panel. Which interaction models exist (split pane, inline ±N
   expansion, peek popup, jump-and-return)? Recommend one or two.
3. **Tail-follow of growing logs**: how klogg, lnav, BareTail, Notepad++ (Monitoring), VS Code,
   EmEditor detect growth and decide to auto-scroll (stick-to-bottom, pause on scroll-up,
   indicator); the watch mechanism each uses (polling vs ReadDirectoryChangesW) and how they avoid
   locking the file.
4. **Content-type detection and manual override**: Notepad++, Sublime (`first_line_match`), VS Code
   (`files.associations`, auto-detect, "Change Language Mode"), Kate (mime/magic), Vim (ftdetect).
   How CSV-in-.txt and log-in-.txt get recognised; the override UI; is it remembered per file.
5. **User-definable syntax colouring**: Notepad++ UDL, `.sublime-syntax`, TextMate grammars,
   Tree-sitter queries, Kate XML, Vim syntax, lnav log formats (JSON), klogg highlighter sets,
   EmEditor. Compare: author effort, power, performance on huge files and long lines,
   implementation cost for a handmade editor with hand-written lexers and no dependencies, security.
   Newtpad's lock: "plugins post-V1; narrow C-ABI; never generic scripting" — a declarative data
   format is allowed. Recommend a format; sketch a user file for (a) a log format with
   timestamp/level/thread colouring and (b) a simple keyword language.
6. **Obsidian reading-view fidelity**: list what Obsidian's default theme renders that a CommonMark
   renderer misses (callouts, wikilinks, embeds, tags, `==highlight==`, footnotes, task lists,
   table alignment, math, mermaid, frontmatter/properties, `%%comments%%`, code-block syntax
   highlighting — which highlighter (Prism) and which token colours the default theme assigns,
   heading sizes/spacing/weights, list bullets and indent guides, blockquote, hr, link and inline
   code styles). Give concrete CSS values from Obsidian's default theme where you can find them.
   `docs/preview-compare.md` and HANDOFF §6de say what v0.91.0 already matched; list what remains.

End with a prioritised recommendation list.

---

## 03-language  (is Odin the right language?)

Owner's question: "Is Odin the correct language, or did we choose wrong because it is niche / lacks
capabilities?" Odin is locked in CLAUDE.md with C as the named fallback; the lock says "do not
relitigate without new evidence". Gather the evidence for and against, honestly — do not defend the
lock and do not manufacture a reason to rewrite. ~57k lines of product Odin plus a 41k-line test
harness exist.

**From the repo:**
- Every place Odin itself cost time: `docs/odin-regex-capture-bug.md` and its dir; grep HANDOFF.md
  for "Odin", "compiler", "core:", "vendor:", "workaround", "miscompil", "STATUS_STACK_OVERFLOW",
  "odin test"; grep src/ for comments with "Odin" / "compiler bug" / "workaround". Catalogue each
  incident: what happened, cost, would another language have avoided it.
- What the standard library gave vs. what was hand-rolled (regex, unicode, json, http — see
  `src/platform/http.odin`, `src/base/*`). How painful is COM/DirectWrite/D3D11 from Odin (vtable
  calls, HRESULT) compared with C/C++/Rust (windows-rs)/Zig.
- The C SEH shim (`guarded_copy.c`) — why it exists, what else needs C.
- Tooling gaps actually felt: debugger, test framework limits (why is everything outside `src/base`
  tested by 60 headless modes in one 41k-line `package main` file and not `odin test`?), build time
  (measure `odin check src/program -collection:src=src`; HANDOFF §7 has build numbers), binary
  size, sanitizers on Windows, fuzzing, static analysis, LSP quality, crash symbolication.
- Pinned compiler `dev-2026-07a`: upgrade history and breakage (git log, HANDOFF).
- Bug-class census: count HANDOFF incidents that are memory-safety (use-after-free, OOB, leak)
  versus logic/seam bugs. Which class dominates? Would a borrow checker catch the dominant class?
- Signs of AI agents writing wrong Odin (plans citing procs that do not exist, syntax errors in
  development-loop.md §6) — weigh the niche-language training-data problem.

**From outside (web; cite URLs):** Odin's state in late 2026 (release cadence, 1.0 status, breaking
change policy, bus factor, shipped commercial software, known compiler bug classes). Compare for
THIS project (Windows-first native GUI editor, D3D11+DirectWrite, tiny exe, solo dev + AI agents
writing most code): Odin vs C (File Pilot is C) vs C++ (Sublime, Notepad++) vs Rust (Zed) vs Zig.
Axes: Win32/COM ergonomics, memory safety vs. the bug classes this repo actually hit, compile
speed, exe size, ecosystem needs (regex, unicode segmentation, shaping, signing, updater, crash
reporting), community, longevity risk, LLM proficiency. Rewrite economics: cost, risk, gain; is a
partial move sensible.

Deliver: a verdict (stay / stay-with-mitigations / migrate-to-X) with confidence, the 3 strongest
arguments against your own verdict, triggers that should reopen the question, concrete
mitigations. Mark each claim VERIFIED-in-repo, CITED, or JUDGMENT.

---

## 04-code-quality  (structure and maintainability; not a bug hunt)

If you trip over a bug, record it briefly and move on.
1. **Layer boundaries** (`base` → `platform` → `renderer` → `ui` → `program`): actual imports per
   file; any upward import; any Win32/COM type above `platform`. `src/renderer` is a stub with its
   work in `platform/{quads,text}.odin` — size the extraction.
2. **Size**: script a list of every proc > 200 lines in product code (name, file, lines). God
   procs, natural seams. Are `App` / `Document` god-structs (field count, who writes what)?
3. **One layout per widget**: a table of EVERY widget/surface (tabs, gutter, scrollbars, find bar,
   palette, menus, settings, status bar, table grid/header/filter dropdown, preview, split divider,
   links) → does one `*_layout()` feed draw + hit-test + hover + cursor, or where do they diverge.
4. **Events/state rule**: where input is acted on during draw; where draw mutates state.
5. **Duplication**: top 10 near-duplicate blocks with locations.
6. **Memory**: `context.temp_allocator` results stored in structs that outlive the frame (a real
   bug class — report as findings); alloc/free pairing in `doc_close` and friends; any arena not
   recorded in CLAUDE.md's Memory row.
7. **Error handling**: ignored results on file/COM calls.
8. **Caps**: EVERY `*_CAP` / `*_MAX` / `MAX_*` constant: file:line, value, behaviour at the cap,
   can the caller tell. This is the seed list for Shape A; make it complete.
9. **Commands table**: is `[Command_Id]Command` the single source for menus, palette, keymap? Dead
   or key-only commands?
10. Dead code; TODO/FIXME/HACK inventory; line-ending inventory (CRLF vs LF per file);
    `odin check src/program -collection:src=src -vet -strict-style` summary by warning type.
11. **Scripts**: `build.bat`, `install.ps1`, `release.ps1`, `build-installer.ps1`, `tools/` —
    fragility, anything that can ship a stale exe.
12. **Docs health**: HANDOFF.md is 9.4k lines. Propose a concrete restructure. Does CLAUDE.md match
    the code where you checked?

Rank the top 10 structural debts by (future-bug risk × cost), each with a first step that can ship alone.

---

## 05-base  (bug hunt: buffer, encoding, lexers)

Scope: all of `src/base/` and its tests; plus `src/program/lex_index.odin` and `highlight.odin`
where they consume the lexers.
- Piece tree: split/merge at piece boundaries, offsets at 0/len/chunk boundaries of the append
  arena, line counts, CRLF split across pieces, treap invariants, >4 GB overflow (every
  `int`/`i32`/`u32` cast), `pt_view` validity across edits, mapped original that shrinks/changes.
- Encoding: BOMs, UTF-16 surrogates split across chunks, invalid UTF-8, lossy detection, round-trip
  save fidelity for each encoding × line-ending mix (mixed endings, no trailing newline).
- Lexers: Shape A caps, cross-line state (block comments, strings, heredocs, YAML block scalars,
  markdown fences), resync, pathological input (1 MB line, unterminated string), any O(n²).
- Formatters (JSON/CSS/XML): data loss on malformed input, number/escape fidelity, comments.
- Tests: run `odin test src\base -collection:src=src`. For 5–8 key invariants judge whether a test
  could fail if the invariant broke. Write a randomized piece-tree test against a plain `[]u8`
  model in your scratch dir (copy the package; never edit the repo) if none exists; report seed
  and any divergence.
- Known bug #6: document exactly how a file gets its lexer (ext → lexer table, file:line) and what
  a content-sniff or manual override must touch. List formats with lexers today and the cost of
  adding one (lines per lexer, shared helpers) — input for user-definable highlighting.

---

## 06-platform  (bug hunt: Win32, file IO, locking, renderer back end)

Scope: all of `src/platform/` (`file.odin`, `path.odin`, `window.odin`, `text.odin`, `shape.odin`,
`quads.odin`, `gfx.odin`, `crash.odin`, `http.odin`), the C SEH shim, and program-side callers of
open/save/watch.

**Top priority — known bug #4, files are locked while open.** Rule: share-everything opens, no held
handles, mmap tolerates change.
- List EVERY CreateFileW / CreateFileMappingW / MapViewOfFile / ReplaceFileW / MoveFileExW / change
  notification call with its share mode and lifetime. Which handles or mappings stay open while a
  document is open? Note: an open file mapping (section) blocks delete, truncate and
  replace-by-rename by other programs EVEN WITH all FILE_SHARE_* flags (ERROR_USER_MAPPED_FILE).
  Is that the mechanism for large files? What is the small/large threshold; are small files truly
  copied and closed?
- Confirm by experiment: a small probe in your scratch dir (Odin or PowerShell) that makes the same
  open+map calls, then from a second process tries append, truncate, delete, rename,
  replace-by-rename. Report which operations fail for each open path.
- Give fix options with trade-offs.

**Known bug #5, detection side.** How is external change detected (poll interval; what is compared —
size, mtime)? Note that directory-entry size/mtime can lag while a logger holds its handle open;
a fresh handle + GetFileSizeEx sees the growth. For mapped files, how does a grown file get
remapped? Document the reload path and every place it can silently do nothing.

**Known bug #2 support.** List every read of mapped memory that does NOT go through the `safe_copy`
SEH guard (a file that shrinks under a mapping raises an access fault). Be exhaustive.

General hunt: save atomicity and failure handling (read-only target, network share, ADS, links,
disk full, attributes/ACL/creation time), >4 GB offsets, long paths (`\\?\`), wide-string buffer
sizes, handle/COM leaks on error paths, glyph atlas growth/eviction, device-lost recovery, DPI
change, clipboard (open/close pairing, size math), `http.odin` (updater: TLS validation, what is
downloaded and executed, signature checks), crash handler safety. Run with timeouts: `sehtest`,
`dpitest`, `atlastest`, `atlasgrowtest`, `devicelosttest`, `savepathtest <dir>`, `savestreamtest`,
`savefailtest <dir>`, `resavetest`, `diskstamptest`, `watchtest`.

---

## 07-doc-editing  (bug hunt: document view, editing, gutter)

Scope: `src/program/doc.odin`, `block.odin`, `reflow.odin`, editing commands in `commands.odin`,
undo/redo, editor clipboard use.

**Top priority — known bug #1, the line-number gutter.** Three symptoms from daily use:
 (a) with line numbers on, the numbers do not show at the top of the document — only after a scroll;
 (b) turning line numbers on shifts the text;
 (c) with horizontal scroll, the document text draws over the numbers.
Find the gutter layout proc and every consumer (draw, text origin, hit-test, caret, selection
rects, h-scroll range, wrap width, clip). Root-cause each symptom with file:line. Check: is the
gutter width or visibility computed from a value that is 0 or stale at scroll 0 / first frames
(visible range, lazy line index, a cache keyed on scroll)? Is there any clip/scissor for the text
area, or is the gutter drawn before the text with no fill after it? Does the toggle invalidate
wrap/layout caches and keep the scroll anchor? Differences between wrap on/off, split markdown
view, filter view? Read and run `gutterseamtest`; explain exactly why it stays green with these
bugs (which state it never exercises). Propose the minimal fix and the seam test that fails today.

General hunt: caret/selection at boundaries (empty doc, no trailing newline, CRLF, tabs,
combining/surrogate/emoji clusters, lines past `RENDER_LINE_CAP`/`WRAP_START_CAP` — Shape A);
wrap row↔offset round trips, wrap-indent, scroll anchor on resize/zoom/toggle, cache invalidation
on every edit path (undo, replace-all, reload, column edits); scroll clamps, scrollbar thumb vs
drag math; undo/redo grouping, selection restore, undo after save/reload/encoding change, memory
growth; column-edit undo atomicity; edit paths that scan a whole huge file on the main thread;
clipboard with huge selections, paste line-ending normalisation; state mutated inside draw procs.
Run with timeouts and correct argument order: `gutterseamtest`, `vnavtest`, `wraptest`,
`wraplongtest`, `hscrolltest`, `selalltest`, `blocktest`, `reflowtest`, `metricstest`,
`scrollgrabtest`, and `<file> edittest` / `<file> seltest` / `<file> keytest` on a small fixture.

---

## 08-session-shell  (bug hunt: session, tabs, windows, frame loop)

Scope: `src/program/session.odin`, `app.odin`, `main.odin`, `ui_tabs.odin`, `update.odin`,
program-side external-change/reload logic, tab lifecycle (`doc_close`, untitled tabs, tear-off —
HANDOFF §6bg, §6bh, §6bo).

**Top priority — known bug #3:** "when opening a new window with previously opened tabs, it creates
a new, undeleteable tab." List every way a second window comes to exist (New Window command,
second launch of the exe, open from Explorer while running, tear-off) and what each does with the
session store. Does the new window restore the session AND add its own untitled tab? Is the store
shared between live windows (who wins on exit; can two processes restore the same hot-exit
buffers)? Find every condition under which close-tab is refused or a tab is recreated at once
("never zero tabs" respawn, stale doc pointer/index so the close hits the wrong tab, a restored
entry with no backing doc, a close hit-rect from a different layout than the draw, a prompt that
cannot show). Root-cause with file:line; give the exact reproduction sequence; explain why
`sessiontest`, `sessionlosstest`, `teartest`, `tabseamtest`, `tabreordertest` miss it; propose the
minimal fix + failing test. You may hand-craft session store files in your private session dir.

**Known bug #5, program side:** "log refresh doesn't work; at the bottom of the file new lines do
not show." Find the poll call site in the frame loop (does it run when the window is idle or
unfocused — is the loop blocked in GetMessage/WaitMessage with no timer?), the reload decision
(clean vs modified; prompt vs auto), what reload does to scroll/caret (is "at bottom → stay at
bottom" implemented at all?), mapped files that grew (remap? line index extension? ignored because
size was captured at open?), and whether filter view / find results / lex index refresh after
reload. Is there a manual Reload command and does it work on an unmodified file? Root-cause with
file:line. Say why `watchtest` and `diskstamptest` pass.

General hunt: session format robustness (truncated/corrupt/old store; missing path; file changed
since hot-exit; crash vs clean exit; atomic write), data-loss windows (kill during write, two
instances), CLI args (relative, quoted, missing, directory, many, very long), single-instance IPC
validation, idle CPU (does the loop spin?), key routing (`key_route`, HANDOFF §6cz), tab overflow,
drag reorder, close-while-dragging, tear-off edges, updater safety. Run with timeouts:
`sessiontest`, `sessionlosstest <file>`, `teartest`, `tabseamtest`, `tabreordertest`, `watchtest`,
`diskstamptest`, `bookmarktest`, `historytest`, `pressroutetest`, `surfacetest`, `keytest`.

---

## 09-find-filter-highlight  (bug hunt: find, filter view, colouring, file type)

Scope: `src/program/find.odin` (find/replace, regex, search worker, the Ctrl+L **filter view**),
`rules.odin`, `highlight.odin`, `lex_index.odin`, `links.odin`, and every place file TYPE is
decided in program/ (grep extension checks: `".csv"`, `".md"`, `".log"`, `ext`, `text_exts`, `lang`).

**Known bug #6 — features keyed on extension.** Make the complete map: every feature gated on
extension (lexer choice, log rules, table view, markdown preview/split, Format Document, other),
the exact gating expression with file:line, any content sniffing, any manual override today, any
per-file persistence. Then design input: the smallest change that gives (a) a per-document file
type separate from the extension, (b) a "Set File Type…" command, (c) conservative sniffing for
.txt/extensionless files (log: timestamp/level patterns in the first N lines; CSV/TSV: stable
delimiter count over the first N lines; JSON/XML: first non-space byte). Say where each hook goes
and what can regress. Precedent: HANDOFF §6bm, §6bg.

**Known bug #7, filter half — cannot copy in the Ctrl+L view.** Is the filter view an input surface
with selection state, or draw-only? Trace mouse-down/drag/Ctrl+C/Ctrl+A/keyboard selection in
filter mode. What does Ctrl+C do there today? Root-cause with file:line; say what is needed.
Precedent: HANDOFF §6ag, §6cb.

**Known bug #5, filter half.** After a reload or growth of the file, do the filter result set, the
find match list, the rules colouring and the lex index refresh, or keep stale offsets (possible
crash on a shrunk document)? Trace it.

**Feature input — inspect surrounding lines from a filtered row without losing the filter.**
Document how a filtered row maps back to a document line/offset, what click/double-click/Enter do
today on a filtered row, and what state must be kept to show ±N context lines inline or in a peek.

General hunt: which regex engine; is the `docs/odin-regex-capture-bug.md` workaround still needed
and correct; catastrophic backtracking; search worker thread safety (inputs copied? abort polled?
merged once per frame? any read of the live tree without a `pt_view`? doc closed/edited mid-search
→ use-after-free?); match offsets after edits; replace-all with captures and zero-width matches,
undo atomicity; `SEARCH_SYNC_MAX` boundary; >4 GB; non-ASCII case folding; whole-word; match count
caps (Shape A); links (verify the 4096-byte cap fix; paths with spaces/quotes/line:col; wrapped
rows); highlight (stale spans after edit/undo/reload, window edges). Run with timeouts and correct
arity (HANDOFF §7 — four modes open the GUI and hang if an argument is missing): `findtest`,
`replacetest`, `regextest 8`, `rulestest`, `linktest`, `<file> findtest <query>`,
`<file> filtertest <query>`, `<file> repltest <query> <repl>`.

---

## 10-markdown  (bug hunt: markdown source view, split, preview)

Scope: `src/program/markdown.odin` (6.5k lines), `src/base/lex_markdown.odin`, the preview shaper
paths in `src/platform/shape.odin`/`text.odin` as the preview uses them. Read HANDOFF §6cb (preview
selection), §6de (Obsidian rebuild, v0.91.0), `docs/preview-compare.md`,
`docs/superpowers/specs/2026-09-03-preview-obsidian-design.md`.

**Known bug #7, preview half — "I can't copy from the .md preview side."** HANDOFF §6cb says the
preview became selectable and copyable in v0.62.0, and v0.91.0 then rebuilt the preview. Did the
rebuild break it? Trace mouse-down → selection → Ctrl+C / menu Copy in (i) full preview mode and
(ii) the preview pane of split view. Which pane has focus after a click in the preview; where does
Ctrl+C route (`key_route` in main.odin); does the copy read preview selection or the source
editor's selection; what text is produced (rendered text or source)? Does selection work across
block types added in v0.91.0 (callouts, code blocks, tables, lists)? Root-cause with file:line;
explain why the existing preview-selection tests stay green; propose the minimal fix + failing test.

**Feature input — Obsidian parity "in every situation, including highlighting".** Make an inventory
table: every markdown construct (CommonMark + GFM + Obsidian extensions: callouts, wikilinks,
embeds, tags, `==highlight==`, footnotes, task lists, `%%comments%%`, frontmatter, math, mermaid,
nested lists/quotes, tables with alignment, hr, html inline/blocks, images, code fences with
language) → Newtpad preview status (correct / approximate / raw / wrong) with file:line. For code
fences: is there syntax colouring inside the preview, and for which languages? Do not research
Obsidian's CSS — slice 02 does that.

General hunt: paragraph join (`md_para_bounds` budgets — Shape A), fence/table/list parsing at
window edges, layout cache invalidation across edits that grow/shrink blocks, scroll sync between
source and preview in split view, scroll round trips, preview hit-testing (links, checkboxes) vs
draw (one layout?), split divider drag and resize (the §6au crash class), very long paragraphs and
huge documents (main-thread cost), table editing data paths (§6aw "three data paths that wrote to
the wrong place" — any more?), zoom/DPI changes. Run with timeouts: `mdtest`, `mdviewtest`,
`splittest`, `mdjointest`, `mdfencetest`, `mdperftest`, `mdtabletest`, `mdhittest`.

---

## 11-table-ui  (bug hunt: table view and chrome surfaces)

Scope: `src/program/table.odin` (4.9k lines: CSV grid, sort, filter dropdown, cell edit),
`menu.odin`, `palette.odin`, `settings.odin`, `keymap.odin`, `theme.odin`, `src/ui/`.

- Table: CSV parse (quotes, embedded newlines/delimiters, BOM, CRLF, ragged rows, delimiter
  detection, headerless — §6bg), cell edit write-back fidelity (quoting rules, does an edit to one
  cell change any other byte?), sort stability and re-sort on edit (§6bf), filter + sort + edit
  interplay (edit a filtered row → right source row?), row/column ceilings (Shape A: what happens
  past the row cap — silent truncation shown as a complete table?), huge files, grid hit-test vs
  draw at h-scroll offsets, frozen header, links in cells (`gridlinktest`; `docs/reported-bugs.md`
  has an open "links do not open in table view" report — investigate it), copy from the grid.
- Known bug #6: where is table view availability gated on extension (file:line)? What would break
  if any delimited text could enter table view?
- Menus (there is NO right-click context menu today — confirm; document the menu system's API so a
  context menu can reuse it: how a menu is declared, opened at a point, sized, scrolled,
  dismissed; what `menu.odin` assumes about being anchored to the menu bar or a tab), palette
  (scroll, runes, fuzzy match), settings (row keys, persistence, invalid values in the file),
  keymap (conflicts, user overlay parse errors, chords), theme (parse errors, missing roles).
- `src/ui`: is `pack`/`Button` geometry correct at boundary sizes; are its tests meaningful?
Run with timeouts: `csvtest`, `tablecellstest`, `tablereadonlytest`, `tablegridtest`,
`tablesorttest`, `gridlinktest`, `menutest`, `menuseam`, `palettetest`, `settingstest`,
`fonttest`, `statusbartest`, `celltest`, and `odin test src\ui -collection:src=src`.

---

## 12-test-suite  (is the test suite real?)  — THE ONE AGENT ALLOWED TO BUILD

You may run `.\build.bat` (through PowerShell; check `$LASTEXITCODE` and that
`build\newtpad.exe`'s LastWriteTime moved). Do not run `build.bat release`. Do not edit the repo:
for sabotage runs, create a git worktree in your scratch area
(`git worktree add <scratch>\wt HEAD`), sabotage and build THERE, and remove the worktree when done
(`git worktree remove --force`). Never sabotage the main checkout.

1. **Baseline sweep.** `odin test src\base -collection:src=src`, `odin test src\ui
   -collection:src=src`, then EVERY headless mode in HANDOFF §7 (run `modeguardtest` first), each
   with a timeout, correct arity, private `NEWTPAD_SESSION_DIR`. Record per mode: exit code, the
   summary line, wall time, any case-sensitive `FAIL` or `WARN` line. Deliver the table and a
   reusable sweep script saved in your scratch dir (path in the report).
2. **Coverage map.** For each product source file: which modes exercise it. Name the files and
   feature areas with no test at all. Map Wyatt's 7 known bugs (BRIEF) to the mode that should
   have caught each and say why it did not.
3. **Vacuity sampling by sabotage.** Pick 12–15 high-value invariants across subsystems (piece
   tree split, save atomicity, session restore, gutter seam, wrap row mapping, find match offsets,
   replace-all, CSV quote round-trip, md paragraph join, tab close, scroll clamp, undo). For each,
   break the product code in the worktree in the smallest way, rebuild, run the mode that claims
   to cover it, and record whether a FAIL line appeared. Report every survivor (a sabotage no test
   noticed) as a finding with the exact diff.
4. **Structural problems.** `test_modes.odin` is 41k lines in `package main`. Assertion helpers
   that print without counting; modes that assert with slack; fixtures below thresholds; perf
   gates outside the exit code. What would a sane structure look like within Odin's limits (can
   `odin test` reach `program` if GUI entry is separated? what blocks it?).
5. **Missing kinds of test.** Fuzz/property tests (piece tree vs model, CSV round-trip, encoding
   round-trip, lexer never-crash), multi-step workflow tests (open → edit → filter → reload →
   undo), multi-window/session tests, external-process tests (file locking, growth). Propose a
   prioritised list of 15 tests to add, each one sentence + the bug class it kills.

---

## 13-crash-issue  (GitHub issue #1 and crash-safety)

Issue: https://github.com/WGuethlein/Newtpad/issues/1 — "Newtpad 0.91.0 crashed. Exception:
ACCESS_VIOLATION (0xc0000005) Address: 0x7ff7a2bbc234, Windows 10.0 build 26200", attachment
`crash-413204031.txt` at
https://github.com/user-attachments/files/32011887/crash-413204031.txt (the .dmp upload failed).

1. Get the attachment (`gh api` or `curl -L`; the repo may be private — use `gh auth token` only as
   an Authorization header to github.com, never print it). Read `src/platform/crash.odin` to learn
   what the .txt contains (module base? registers? stack? loaded modules?).
2. Resolve the address to a function. The release exe for v0.91.0: `gh release view v0.91.0` and
   download the asset into your scratch dir, or rebuild is NOT allowed — instead check whether a
   matching PDB exists (`build\newtpad.pdb` is today's DEBUG build and will not match a release
   address). If the .txt holds the module base, compute the RVA. Use `dumpbin /headers`,
   `llvm-objdump`, or `dbghelp` via a small script to map RVA → section → nearest symbol if any
   symbols exist; if release ships with no PDB, disassemble around the RVA and identify the
   function by its string/constant references and call targets against the source. State your
   confidence honestly. If the address cannot be resolved, say so and say what must change so the
   next crash can be (ship/archive PDBs per release, write module base + stack RVAs in the .txt,
   make the .dmp upload work).
3. Check Wyatt's local crash store ONLY by asking: do not read `%APPDATA%\Newtpad`. Instead say in
   your report that `%APPDATA%\Newtpad\crashes\crash-413204031.dmp` probably still exists and the
   orchestrator should ask Wyatt for permission to read it.
4. Candidate causes from source, ranked: unguarded reads of mapped memory when a file shrinks,
   use-after-free of documents on tab close/tear-off, stale offsets after reload, temp-allocator
   data kept across frames, worker-thread races, the Split-resize class (§6au), atlas growth.
   For each: the code site, what user action triggers it, how to test it.
5. Audit the crash pipeline itself: `crash.odin`, `crashtest` modes (run `crashtest null` etc.
   with a private session dir and inspect the output), the report-to-GitHub flow (what data leaves
   the machine — privacy: file paths, document content?), and whether hot-exit data survives a crash.
