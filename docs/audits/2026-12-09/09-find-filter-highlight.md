# Audit 09 — find, filter view, colouring, file type

Read-only pass, 2026-12-09, against HEAD `47bd825` (v0.91.0). Debug exe:
`%TEMP%\newtpad-audit\newtpad-debug.exe`. Scratch, fixtures and every command's output:
`%TEMP%\newtpad-audit\09\` (`anch.txt`, `g.txt`, `zero.txt`, `fold.txt`, `wb.txt`).

## Verdict

The literal search engine is in good shape: the two 2026-08-04 HIGHs it owned (whole-word at a block
edge, a match that spans two rows highlighted on the first row only) are fixed, the worker/publication
protocol is sound, and the capture-substitution workaround is still needed and still correct. **The
regex path is not.** It hands `core:text/regex` a 256 KB block as one string, so `.` crosses newlines,
`^`/`$` mean start and end of the block, and a zero-width first match ends the block's iteration.
`ERROR.*` is one match that runs to the end of the block, and in the Ctrl+L filter view that is one
line. `^ERROR` finds 1 of 2. `ERROR$` finds 0 of 1. All of these were reproduced on the shipped exe.
Separately, the find bar and the filter view are why tail-follow breaks (known bug #5): every append
restarts the search. That restart re-selects the first match and yanks the view to the top of the file
when the caret is at EOF, and in the filter view it snaps the list back to row 0. Known bug #7 (filter
half) is not a bug in a copy path. **The filter view has no selection model at all:** every press
leaves the view, and Ctrl+C copies the document's selection, which is hidden. Known bug #6 is
mechanically simple. Five independent extension tables exist, there is no override, and the only
content sniffing in the program is Format Document's and the table's delimiter choice.

Counts (new): **HIGH 3, MEDIUM 6, LOW 4, NIT 1.**

---

## Known-bug root causes

### #6 — features keyed on file extension (complete map)

Every place in `src/program` where file TYPE is decided. The path is the only input. There is **no
per-document type field, no override command, and no persistence of a type**. The only manual lever
is the per-tab *view* (`md_mode`, `table`), and it is gated by the same extension checks.

| Feature | Gate (file:line) | Expression | Untitled buffer | Content sniff |
|---|---|---|---|---|
| Lexer (syntax colour), all languages | `highlight.odin:367-376` `highlight_lexer_for(path)`, table `EXT_LEXERS` `highlight.odin:233-278` | last `.` of the **whole path**, `equal_fold` against 40 entries | no lexer | none |
| ...callers of the same | `doc.odin:5345` (doc_draw), `highlight.odin:692` (per row), `lex_index.odin:135,168,356` (state index + resync), `markdown.odin:2212` (fence tag via pseudo-path `"x."+tag`) | | | |
| Log colouring | `EXT_LEXERS` row `{".log", lex_log_adapt}` `highlight.odin:240` | `.log` only. `app.log.1`, `app.log.2026-12-09`, `x.txt` and extensionless files get nothing | none | none |
| Table view (Ctrl+T) allowed | `doc.odin:455-457` `doc_is_tabular` → `doc_can_table` `doc.odin:600-602` | `path_has_ext(path, {".csv",".tsv",".tab",".psv"})` (lower-cased suffix) | **allowed** (`path_has_ext` returns true for `""`, `doc.odin:444`) | none |
| ...menu / palette / restore | `menu.odin:198,1176`, `palette.odin:242`, `view.odin:63`, `commands.odin:1946,2007` (remember_views) | same predicate | | |
| Table delimiter | `table.odin:3645-3661` `table_choose_delim` | `has_suffix(doc.path, ".tsv")` (**case-sensitive**), else tab-vs-comma count on line 1 | sniff | **yes**: tab vs comma only. Never `;` or `\|`, so `.psv` enters the grid as one column |
| Markdown preview / split (Ctrl+M) | `doc.odin:465-468` `MARKDOWN_EXTS` → `doc_can_markdown` `doc.odin:603-605` | 8 extensions | allowed | none |
| ...menu / palette / restore | `menu.odin:200,1178`, `palette.odin:243`, `view.odin:56`, `commands.odin:2129,2163` | same | | |
| Format Document | `doc.odin:538-568` `format_kind_for` | extension first (`.json`; `.css/.scss/.sass`; 11 XML exts; 5 HTML exts) | sniff | **yes**: the first non-space byte of 64 is `{`/`[` → JSON, `<` → XML |
| Format JSON row enabled | `doc.odin:596-598` `doc_can_json` | any `.Text` doc (deliberately ungated, §6bm) | yes | n/a |
| Status-bar language cell | `highlight.odin:393-443` `LANG_NAMES` + uppercase fallback; drawn `doc.odin:1356` | basename extension. Click → `.Settings_Open`, not a type picker | "Plain Text" | none |
| Colour rules (`rules.txt`) | `doc.odin:5537` | **not gated**: applies to every file | yes | n/a |
| Link "is this a text file" | `links.odin:180` `link_is_text_ext` via `text_exts.txt` | about the link *target*, not the document | | |

**The tables disagree with each other**, and that is a finding in its own right (09-12): `.svg`,
`.xaml`, `.csproj`, `.props`, `.targets`, `.resx`, `.plist` and `.xsd` are formatted as XML but get
no XML colouring. `.htm`, `.xhtml`, `.cc` and `.cmd` have a language name but no lexer. `.tab` and
`.psv` open the grid but get no delimited colouring. `.jsonc`, `.ndjson` and `.jsonl` get nothing.

**Design input: the smallest change that gives (a), (b) and (c)**

1. **(a) A per-document type separate from the extension.** Add `doc.file_type: File_Type` to
   `Document` (zero value `.Auto` = "derive it", so zero-is-initialization keeps every existing
   document correct). Add one resolver, `doc_effective_type(doc) -> File_Type`: override, then sniff
   cache, then extension. Then make every row of the table above ask it:
   - replace `highlight_lexer_for(doc.path)` with `highlight_lexer_for_doc(doc)` at the six callers.
     Keep the path form for the markdown fence pseudo-path;
   - `doc_is_tabular` / `doc_is_markdownish` / `format_kind_for` / `table_choose_delim` /
     `highlight_language_name` read the effective type instead of `doc.path`.
   One table should drive all of them: fold `EXT_LEXERS`, `MARKDOWN_EXTS`, `LANG_NAMES`, the tabular
   list and the formatter lists into one `[File_Type]Type_Info` enumerated array (lexer, stateful,
   anchor, validator, name, can_table, can_markdown, formatter, default delimiter) plus an
   `ext → File_Type` list. That is the house pattern (`[Command_Id]Command`, `TOKEN_KIND_ROLE`). It
   makes 09-12's drift structurally impossible and retires `highlight_markdown_exts_ok`.
2. **(b) "Set File Type…".** A palette prefix mode or a `Command_Id` that opens a list of
   `File_Type` names, writing `doc.file_type`. The natural click target already exists: the status
   bar's language cell dispatches `.Settings_Open` today (`doc.odin:1356`). Point it at the picker.
   Persist the type in `session.txt` as a format-6 field ahead of the path (the ladder at
   `session.odin:15-18` exists for exactly this), and carry it through `Doc_View` (`view.odin:14`) so
   `doc_reload` keeps it. Do **not** add a remembered per-path map. A session field covers the
   daily-driver case without new state.
3. **(c) Conservative sniffing, only when the extension says nothing** (`.txt`, none, `.log.N`,
   `.out`). Run it once at `doc_open`/`doc_reload` over a bounded head read (`table_choose_delim`
   already reads `RENDER_LINE_CAP` bytes and is the model). Cache the result in the doc and never
   re-sniff on edit. The comment at `doc.odin:472-477` explains why: a gate that follows edits
   flickers.
   - Log: in at least 60% of the first 20 non-empty lines, `base.lg_scan_iso` at column 0, or
     `lg_scan_bracketed`, or `lg_scan_level` within the first ~40 bytes. These scanners already exist
     in `src/base/lex_log.odin:26,64,90`.
   - CSV/TSV/PSV/SSV: the same non-zero count of one candidate delimiter (`,` `\t` `;` `|`) on at
     least 5 of the first 10 lines, quotes honoured. The *same* function should then supply the
     table delimiter, which also fixes `.psv` and semicolon CSVs (09-11).
   - JSON/XML: reuse `format_kind_for`'s first-byte rule. JSON should additionally require that the
     head parses up to the read boundary, or a `[INFO]` log line sniffs as JSON.
4. **What can regress.**
   - `lex_index_valid` (`lex_index.odin:168-169`) compares the current lexer against the one the
     index was built with. A type change mid-session therefore invalidates the index **permanently**,
     because it is never rebuilt (the registered 2026-08-04 HIGH). Changing the type must
     `lex_index_stop` + clear + `lex_index_start`.
   - `md_fence_seed` needs a markdown lexer for every markdown-able doc. The startup guard
     `highlight_check_ext_tables` (`highlight.odin:308`) must move to the new table.
   - `lexcoveragetest`/`DELIBERATELY_PLAIN_EXTS` assert against `text_exts.txt` and need re-pointing.
   - A sniffed `.txt` that becomes `.Log` loses nothing to colour rules: rules sit below the lexer only
     where both match (`rules.odin:22-29`). But the seeded `rules.txt` text tells users the log
     keywords only show on `.txt` (`rules.odin:525-569`), and that would become wrong.
   - `remember_views` currently persists a table/markdown view only for tabular/markdownish
     *extensions* (`commands.odin:2007,2163`) and must use the effective type.
   - Untitled buffers: keep `path_has_ext("") == true` semantics. A sniff must widen what is allowed,
     never narrow it.

### #7 (filter half) — cannot copy in the Ctrl+L view

**The filter view is draw-only. It has no selection state of its own and drops every pointer gesture
that would build one.**

- **A press exits the view.** `main.odin:1351-1355` sends every left press while `doc_filtering(doc)`
  to `find_filter_click` (`find.odin:1991-2001`). That sets the caret to the row's line start, calls
  `find_set_filter(doc, false)`, and clears `mouse_pressed` **and** `mouse_down`. A drag or a
  double-click therefore never reaches the selection code at `main.odin:1358`. The view is gone
  before a second frame.
- **Nothing selected is ever drawn.** `main.odin:2371` skips both `find_match_rects` and
  `doc_selection_rects` when `doc.filter` is set, and `doc.odin:5383` skips the editing gutter. Even
  the matched term is not highlighted (09-14).
- **Ctrl+C copies the wrong thing.** With the find bar active, `.Copy` falls back from the `.Find`
  context to `.Editor` (it is not in `command_mutates_doc`). It then runs `commands.odin:1631`,
  `doc_selected_text(doc)`: the document's `anchor..cursor` in **document** space. That is the hidden
  selection from before Ctrl+L, usually the auto-selected find match, so Ctrl+C silently copies the
  word `ERROR` or nothing. Ctrl+A selects the whole unfiltered document, invisibly, and a following
  Ctrl+C copies the entire file, not the filtered lines. HANDOFF §5 already records that
  Ctrl+C/Ctrl+A act on the document from the find bar. It does not record the filter consequence.
- **Long lines cannot even be read** (09-09). There is no h-scroll and no wrap in the filter view, so
  a log line wider than the window is truncated and unreachable.

**Why no test caught it:** `findtest`'s filter sections assert that a click *jumps* (the designed
behaviour, HANDOFF §6h item 2). No test asserts anything about copy in the filter view.

**What is needed** (not a one-liner): a filter-space selection, `{row_index, byte_in_row}` × 2, built
by drag/shift-click/shift-arrows through `doc_filter_line_at`'s walk (one producer, `doc.odin:1549`)
and drawn by a filter branch of `doc_selection_rects`. `.Copy` and `.Select_All` then need a
`doc_filtering` arm: copy = the selected parts of `filter_lines[i]` joined with `\n` (bounded, like
`MD_COPY_MAX`), and Select All = every filtered line. Moving click-to-jump to **double-click** or
Enter frees the single press for selection. That is a behaviour decision for Wyatt, because today a
single click is the jump.

### #5 (filter/find half) — refresh and tail-follow with the find bar or filter open

The append path itself is sound for find: `doc_absorb_append` → `find_invalidate`
(`doc.odin:3500`) → the next `find_merge` restarts (`find.odin:681`). Nothing keeps a stale offset
across an append, and a shrink goes through `doc_reload`, which replaces the whole `Document`. **No
stale-offset crash path was found.** The restart itself is the bug. See **09-02** (find bar: the view
is yanked to the first match on every poll), **09-03** (filter: the list snaps to row 0 on every
poll and flickers unfiltered on large files) and **09-04** (a non-append change closes the find bar
and loses the query and filter). Outside this slice but seen while tracing: `doc_reload_forced`
(`doc.odin:3543`) clamps the caret to its old offset and has no `at_end` follow. A UTF-8-with-BOM or
UTF-16 log, which `doc_absorb_append` refuses at `doc.odin:3470`, therefore never tail-follows. Slice
06/08 should confirm this.

---

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 09-01 | HIGH | VERIFIED | Regex runs over 256 KB blocks, not lines: `.` crosses newlines, `^`/`$` are block anchors. `ERROR.*` = 1 match, `^ERROR` 1 of 2, `ERROR$` 0 of 1 |
| 09-02 | HIGH | VERIFIED (trace) | Find bar open + caret at EOF: every log append re-selects the FIRST match and scrolls to the top of the file |
| 09-03 | HIGH | VERIFIED (trace) | Filter view + growing file: every append resets `filter_top` to 0 and clears `filter_lines` (the view flickers unfiltered on >256 KB files) |
| 09-04 | MEDIUM | VERIFIED (trace) | Any non-append disk change (and every change to a BOM/UTF-16 file) closes the find bar and drops the query, toggles and filter |
| 09-05 | MEDIUM | VERIFIED | A zero-width regex match ends iteration for the rest of the block: `b*` finds 1 (empty) match and misses `bbb` |
| 09-06 | MEDIUM | VERIFIED | Regex runs in byte mode: `caf.` matches half of `É`, so the selection splits a codepoint and Replace writes invalid UTF-8 |
| 09-07 | MEDIUM | VERIFIED (trace) | Shape A: the filter banner says "N matching lines" with no "+" after MAX_MATCHES truncation |
| 09-08 | MEDIUM | VERIFIED (trace) | Shape A: the auto-select's SEARCH_BLOCK cap fires before the scan reaches the caret and selects match 0, the top of the file |
| 09-09 | MEDIUM | VERIFIED (trace) | The filter view has no horizontal scroll and no wrap: a matching line's tail past the window is unreadable |
| 09-10 | LOW | VERIFIED (trace) | `.Filter_Open` spends the jump AFTER `find_open` has already fired it, so the caret moves invisibly to a match |
| 09-11 | LOW | VERIFIED (trace) | `.psv` and semicolon CSVs enter the grid as one column, and the `.tsv` delimiter check is case-sensitive |
| 09-12 | LOW | VERIFIED (trace) | Five extension tables disagree (XML formatted but uncoloured, `.htm` named but uncoloured, `.tab` grid but uncoloured) |
| 09-13 | LOW | VERIFIED (trace) | `find_select_current` in filter mode does an uncapped `pt_line_start` and a linear `filter_lines` scan per Enter |
| 09-14 | LOW | SUSPECTED | `links_layout`'s whole-line path treats `LINK_SCAN_CAP` as end of line: a URL straddling byte 4096 of a wrapped line underlines truncated |
| 09-15 | NIT | VERIFIED (trace) | The filter view never highlights the matched term in its rows |

Prior audit (2026-08-04, `03-find-lex.md`), status today:

- **Fixed:** whole-word at a block edge (`find.odin:877`), and the match spanning rows
  (`find.odin:1769-1792`).
- **Open and REGISTERED** (`docs/reported-bugs.md:86`): one edit permanently kills the lex-state
  index (`lex_index.odin:162-171` is unchanged). It is not re-counted here.
- **Still present, not in HANDOFF §5:**
  - find-next wraps at the *published* prefix (`find.odin:1545`);
  - a 256 KB+ block allocation per keystroke on any file size (`find.odin:877,969`);
  - the YAML resync cost.
- The number-scanner, tab and quoting items live in `src/base` and belong to slice 05.

---

## Finding details

### 09-01 [HIGH, VERIFIED] Regex is block-scoped, not line-scoped

**Where:** `find.odin:1049-1051` (`regex.create_iterator(string(buf[:got]), query, flags)` with
`flags` = at most `{.Case_Insensitive}`). The subst re-match at `find.odin:1356` uses the same flags.

**Mechanism:** the scan hands the engine a whole block (up to 256 KB + run-on) as one string. Odin's
`.` (`Wildcard`) matches `\n`. Without `.Multiline`, `^` compiles to `Assert_Start` (`sp == 0` of the
block) and `$` to `Assert_End` (end of the block). `find.odin:1428` documents the `^` half, but only
as a capture-substitution caveat. Nothing on the search side, in HANDOFF or in the UI says it.

**Trigger (run on the shipped exe):**

```
anch.txt = "ERROR a\nINFO b\nERROR c\nx ERROR\n"
<anch.txt> findtest ^ERROR rx     -> matches=1 offsets: 0          (want 0, 15)
<anch.txt> findtest ERROR$ rx     -> matches=0                     (want 1)
<anch.txt> findtest ERROR.* rx    -> matches=1, next -> cursor 31  (one match = the whole file)
<g.txt>    findtest alpha.row rx  -> 29 matches, each spanning "\n"
```

In Ctrl+L, `ERROR.*` and `^ERROR` therefore show one line, which is the commonest way to filter a
log with regex. Replace All with `foo.*` → `bar` replaces from the first `foo` to the end of each
256 KB block. It is undoable (one undo entry, `find.odin:1730`), but it is a wholesale rewrite the user
did not ask for.

**Fix direction:** match **per line**. Walk the block's lines, which the scan already counts, and run
the compiled program over each line *without* its `\n`. Compile once and drive `rx_vm` directly as
`find_subst_one` already does, or `regex.create` once and `create_iterator` per line. That gives
line-local `.`, `^` and `$` for free, matches the re-match window `find_subst_one` already builds, and
contains 09-05 to one line. **Do not just add `.Multiline`.** Odin's multiline `$` is `Multiline_Open`,
which *consumes* the `\n`/`\r\n` (`virtual_machine/doc.odin`, opcode 0x0F). `foo$` would then
publish a span that includes the newline, and Replace would delete line breaks.

**Test that fails today:** findtest cases on `anch.txt`: `^ERROR` == {0,15}, `ERROR$` == {24}, and
`ERROR.*` == 3 matches, each of whose `match_len` stops before `\n`. Also one on a >SEARCH_SYNC_MAX
fixture, so the worker path is covered.

### 09-02 [HIGH, VERIFIED by trace] Find bar open + tail-follow: every append yanks the view to the first match

**Where:**

- `doc.odin:3491-3500` (`doc_absorb_append`): `cursor = anchor = length` when at end, then
  `find_invalidate`;
- `find.odin:681-683` (restart), `find.odin:615-617` (`search_reset`: `jumped = false`,
  `current = -1`);
- `find.odin:754-766` (the jump);
- `main.odin:1584-1589` (merge, then `doc_ensure_cursor_visible` because the cursor moved).

**Mechanism:** an append restarts the search exactly like a new query, so the once-per-query
auto-select fires again. `from = min(cursor, anchor) = pt.length`. No match is `>= from`, so `current`
stays 0 and `find_select_current` selects the **first match in the file**. The cursor moved this
frame, so `main.odin:1588` scrolls to it. The watcher polls about once a second, so the view jumps to
the top on every poll for as long as the log grows and the bar is open. If the caret is parked mid-file
with no selection, each append instead selects the next match below it.

**Trigger:** open a growing `.log`, press Ctrl+End, press Ctrl+F, type `ERROR`, and leave the bar open
while a writer appends. The view leaves the tail and lands on the first `ERROR` near byte 0.

**Fix direction:** an invalidation that is not a query change must not re-arm the jump. Either
`find_invalidate` sets a flag that `search_reset` honours (keep `jumped`), or `find_recompute` takes a
`requery: bool`. `find_query_changed` already exists as the query-change entry point, so the split is
natural.

**Test:** a findtest case: doc with matches, caret at `pt.length`, `find_wait`, then
`doc_absorb_append` equivalent (`pt_edit_insert` at end + `find_invalidate`), `find_wait`. Assert
`cursor == pt.length` and `anchor == cursor`.

### 09-03 [HIGH, VERIFIED by trace] Filter view + growing file: snaps to the top and flickers unfiltered every poll

**Where:** `find.odin:618-620` (`search_reset`: `clear(filter_lines)`, `filter_top = 0`), reached
through the same restart as 09-02. Also `doc.odin:1530-1532` (`doc_filtering` is false while
`filter_lines` is empty).

**Mechanism:** every append rebuilds the filter list from scratch and resets the scroll index.

- **≤256 KB:** the inline pass refills `filter_lines` in the same frame, so the visible effect is the
  list jumping to row 0.
- **Larger files:** only the first 64 KB is rescanned inline (`SEARCH_FIRST_PAINT`). If the first
  match is past that, `filter_lines` is empty until the worker's first block lands, and
  `visible_next` (`doc.odin:1569`) falls back to the **unfiltered** document for those frames.
- **Every poll** also rescans the whole file on the worker, an O(file) cost per append for an O(append)
  change.

A user tailing a filtered log scrolled to its last matching lines is sent to the first one every
second. This is the filter half of known bug #5.

**Fix direction:** on an append-only invalidation, resume the scan instead of restarting it. The
`Scan_State` resume machinery already exists (`find.odin:144-157`), and `doc_absorb_append` knows the
old length. Resume from the last line start before the old end, drop matches at or past it, and keep
`filter_top`. Add an explicit "follow" rule: if `filter_top == doc_filter_max_top` before the append,
keep it pinned to the new max.

**Test:** filtertest-style. Filter a fixture, set `filter_top = doc_filter_max_top`, append matching
lines, then `find_wait`. Assert `filter_top` is the new max and `len(filter_lines)` grew by the
appended matches. Then, on a >256 KB fixture with its first match past 64 KB, assert `doc_filtering`
stays true across the restart.

### 09-04 [MEDIUM, VERIFIED by trace] A reload closes the find bar and loses the query

**Where:** `doc.odin:3535-3536` (`doc_close(doc); doc^ = fresh`); `view.odin:14-36` (`Doc_View`
carries wrap/markdown/table, not find); `main.odin:1556-1561`.

**Mechanism:** any change that is not a pure append goes through `doc_reload`, which zero-initialises
`doc.find`: active, query, replace, toggles and `doc.filter`. Examples are a rotated or truncated log,
an in-place rewrite, and *every* change to a BOM or UTF-16 file (`doc.odin:3470`). The bar vanishes
mid-use, and the filtered view drops back to the whole file. Not a crash: no stale offsets survive.

**Fix direction:** capture `{active, query, replace, regex, case_sens, whole_word, replace_mode,
filter}` before `doc_close` and re-apply after, then `find_recompute`. Alternatively, move those fields
into `Doc_View`'s capture/apply pair.

**Test:** open a fixture, set the find state, `doc_reload`, and assert the fields survive and
`find_wait` repopulates the matches.

### 09-05 [MEDIUM, VERIFIED] A zero-width regex match ends the block's iteration

**Where:** `find.odin:1067-1069`; stdlib `core/text/regex/regex.odin:486-492` (`match_iterator` sets
`it.done` when the string pointer did not move).

**Trigger:** `zero.txt = "aaa bbb aaa 123 bbb"`, `findtest b* rx` → `matches=1 offsets: 0` (one empty
match). `bbb` at 4 and 16 are never found. Any pattern that can match empty at its first opportunity
(`\d*`, `x?`, `^$` once 09-01 is fixed) silently returns at most one match per block. In the filter
view, that is one line per 256 KB.

**Fix direction:** per-line matching (09-01) bounds it to a line. Within a line, on an empty match,
advance one byte (or one rune) and restart. That is the standard global-match rule `find_keep_set`
already assumes.

**Test:** `b*` on `zero.txt` publishes the non-empty matches at 4 and 16.

### 09-06 [MEDIUM, VERIFIED] Regex `.` splits UTF-8 codepoints

**Where:** `find.odin:1049-1051` (no `.Unicode`); `find_subst_one` deliberately runs byte mode too
(`find.odin:1503`).

**Trigger:** `fold.txt = "Café CAFÉ cafe"` (bytes `C3 A9`, `C3 89`). `findtest caf. rx` → offsets
0 6 12, and `next -> cursor 10`, which sits between `C3` and `89`. The selection ends mid-rune.
Replace All `caf.` → `X` would leave orphan continuation bytes `A9`/`89`, which is invalid UTF-8
written into the document and then to disk on save.

**Fix direction:** set `.Unicode` in both the scan and `find_subst_begin`, and run the VM with
`UNICODE_MODE = true` in `find_subst_one`. Measure first: rune mode costs decoding on the hot path,
and `SEARCH_FIRST_PAINT`'s regex numbers would need re-taking.

**Test:** `caf.` on `fold.txt` must give match lengths 5, 5, 4.

### 09-07 [MEDIUM, VERIFIED by trace] Shape A: the filter banner hides truncation

**Where:** `find.odin:1924-1938` (`filter_banner_text`) never reads `f.truncated`. `find_status_info`
(`find.odin:2026`) does append `+`.

**Mechanism:** at `MAX_MATCHES` (100,000 *matches*, not lines) the scan stops. A 2 GB log filtered for
`INFO` shows at most 100k lines, and the banner reads "100000 matching lines", or fewer when lines hold
several matches. It is confident and complete-sounding. Scrolling to the end of the list ends silently
at the cap. The find-bar count does say `+`, but the bar is the row above the banner, and in filter
view the banner is the thing being read.

**Fix:** `"%d+ matching lines (match limit reached)"` when `f.truncated`. **Test:** a findtest case
with `MAX_MATCHES + 1` matches, filter on, asserting that the banner contains `+`.

### 09-08 [MEDIUM, VERIFIED by trace] Shape A: the auto-select's SEARCH_BLOCK cap jumps to the top

**Where:** `find.odin:754-766`: `reached := scanned >= min(from, SEARCH_BLOCK) || done`, then
`f.current = 0` when no published match is `>= from`.

**Mechanism:** with the caret past 256 KB, the jump becomes eligible once 256 KB is scanned, whether
or not the scan has reached the caret. If no match at or after the caret has been published yet, it
selects match 0 and locks (`jumped = true`). The comment at `find.odin:740-747` describes this exact
symptom ("the viewport yanked to the top of a file the user had scrolled into") as fixed. The fix only
moved it to carets beyond 256 KB.

**Trigger:**

- **Literal mode:** a caret more than one frame's scan ahead of the worker.
- **Regex mode:** about 1 MB at 16-19 ms/MB (§6d). For example, scroll to 40% of a 200 MB log, press
  Ctrl+F, and type `ERROR` with the `.*` chip on. The view jumps to the first `ERROR` at the top,
  though one sits a screen below the caret.

`findtest_autoselect` (`test_modes.odin:8826`) only places the caret below 256 KB, or past every
match.

**Fix direction:** when the cap fires and nothing `>= from` has been published, do not fall back to
match 0. Leave `jumped` false (or set a "deferred" state) until a match `>= from` arrives or `done`.

**Test:** caret at 5 MB, matches at 20 KB and 5.1 MB, regex mode. Assert the settled selection is the
5.1 MB match.

### 09-09 [MEDIUM, VERIFIED by trace] The filter view cannot show a long line's tail

**Where:** `doc.odin:259` (`H_SCROLL = 0` whenever `doc.filter`); `doc.odin:1574` (the filter rows
are "never force-wrapped"); `doc.odin:5326,5434` (the draw reads at most `VISIBLE_COLS` bytes from
the row start).

**Mechanism:** with no pan, no wrap and no selection (bug #7), anything past the right edge of a
matching line is unreachable from the filter view. The only way to read it is to click, which leaves
the view.

**Fix direction:** honour `doc.h_scroll` in filter mode (the iterator is row-local, so `col_x`'s pan
works), or honour word wrap per filtered row. **Test:** `hscrolltest`-style. Filter view with a
3000-column match, `h_scroll = 2500`, and assert that `H_SCROLL` is 2500 after
`doc_update_hscroll`.

### 09-10 [LOW, VERIFIED by trace] `.Filter_Open` moves the caret before arming the filter

**Where:** `commands.odin:1707-1717`. `find_open` runs `find_query_changed` → `find_recompute` →
`find_merge` while `doc.filter` is still false. For a file ≤256 KB with a retained query (the query
survives `find_close`), the jump fires there and moves the caret to a match. `doc.find.jumped = true`
is set *after*. The comment "Suppress the jump" is therefore true only for files whose first merge is
not yet `reached`. Effect: Ctrl+L, then Ctrl+L again, lands on a match, not where the user was.

**Fix:** set `doc.filter = true` before `find_open`. **Test:** caret at X, retained query, run
`.Filter_Open`, and assert the cursor is still X.

### 09-11 [LOW, VERIFIED by trace] The table delimiter chooser knows only tab and comma

**Where:** `table.odin:3645-3661`. `.psv` is admitted by `doc_is_tabular` (`doc.odin:456`), but `|`
is never chosen, so the grid is one column. A semicolon CSV (Excel in comma-decimal locales) is the
same. `has_suffix(doc.path, ".tsv")` is case-sensitive while `doc_is_tabular` lower-cases. This
overlaps slice 11. It is listed here because it is the delimiter half of the type sniff in §#6.

### 09-12 [LOW, VERIFIED by trace] The extension tables disagree

**Where:** `EXT_LEXERS` (`highlight.odin:233`), `MARKDOWN_EXTS` (`doc.odin:465`), `LANG_NAMES`
(`highlight.odin:393`), the tabular list (`doc.odin:456`) and the formatter lists
(`doc.odin:540-549`). Examples are in §#6. Rotated logs (`app.log.1`) and `.env.local` get no
colouring, because `highlight_lexer_for` takes the last dot of the path. **Fix:** the single
`[File_Type]` table proposed in §#6.

### 09-13 [LOW, VERIFIED by trace] Uncapped main-thread scan on Enter in filter mode

**Where:** `find.odin:1528-1538`. `base.pt_line_start(&doc.pt, m)` has no cap
(`piecetable.odin:335`), and the loop over `filter_lines` is linear (up to 100k). On a multi-GB
single-line file each Enter walks back to the match's line start. The value is already known:
`doc.search.line_start[f.current]`. Binary-search `filter_lines` for it.

### 09-14 [LOW, SUSPECTED] `links_layout` whole-line path: Shape A at `LINK_SCAN_CAP`

**Where:** `links.odin:680-686, 716-724`. With wrap on, a row whose `end <= lend` reads
`[lls, lls+4096)` and scans it as the whole line. `pt_line_end_cap` returns `lls+4096` when no newline
is found, and nothing checks for that. A URL starting at, say, byte 4080 of a long wrapped line is
therefore scanned truncated at 4096 and underlined that way on the rows before the cap. Ctrl+click on
those rows opens the truncated URL, possibly a different host (`https://example.c`). The row
containing the cap takes the row-local path and scans differently, so two rows of one link resolve to
different targets. The 2026-08-04 fix (`row_local = end > lend`) covers rows *past* the cap, not links
*straddling* it.

**Confirm:** a linktest fixture with a 5000-byte wrapped line whose URL starts at 4080. Assert that
every row's `Link_Hit.link` has the full length. **Fix:** treat `lend == lls + LINK_SCAN_CAP` as
inexact (`row_local = true`), or drop links whose end touches the cap.

### 09-15 [NIT, VERIFIED by trace] The filter view does not mark the match

`main.odin:2371` skips `find_match_rects` under `doc.filter`. `find_match_rects` walks
`visible_begin/visible_next`, which already handles filter rows, and `f.matches` is ascending in
the same order as `filter_lines`, so it would mostly work as-is. Its `doc.top` pre-skip
(`find.odin:1760`) would need a filter branch.

---

## Feature input — inspect context from a filtered row without losing the filter

- **Mapping:**
  - row `r` → `filter_lines[filter_top + r]`, the byte offset of the line start;
  - `filter_line_nos[...]` holds its 1-based number, exact from the scan's own newline count
    (`find.odin:716-722`);
  - the row's match(es): the `f.matches` entries whose `s.line_start[i]` equals that offset, which are
    contiguous because both arrays are sorted.
- **Today:**
  - a single press, double-click or drag → `find_filter_click` jumps to the line and **leaves** the
    view (`main.odin:1351`);
  - Enter / Shift+Enter → `find_next`/`find_prev`, which stay filtered and scroll `filter_top` to the
    match's line (`find.odin:1528`);
  - right-click → nothing: only the table header and the preview read `mouse_right_pressed`
    (`main.odin:969,995`), and it is then cleared (`main.odin:1015`);
  - coming back with Ctrl+L resets `filter_top = 0` (`find.odin:1973`), so **the place in the list is
    lost** too.
- **State to keep for a ±N peek:**
  - the anchor row's line start and line number;
  - the saved `filter_top` (and `f.current`) to restore on exit;
  - N.
  Context lines need no index: walk `pt_line_start_cap` back N lines and `pt_line_end_cap` forward N
  lines from the anchor, both bounded. An inline expansion has to change `visible_next`'s filter
  branch, so that it can emit "context" rows between `filter_lines[i]` and `[i+1]`, and every
  consumer of that iterator would see them. That is one producer, so the draw/hit-test seam holds. A
  peek overlay avoids touching the iterator entirely and is the smaller change. The right-click hook
  belongs beside `main.odin:995`, using `doc_filter_line_at`.

## Checked and clean (one line each)

- **Worker thread safety.** Inputs are copied (`s.query`), the worker reads only `pt_view`, cancel is
  polled per block and per regex match, fixed-capacity arrays give count-publish ordering, and
  `search_release` runs before `pt_destroy` in `doc_close`. No read of the live tree was found off
  the main thread.
- **Regex engine.** `core:text/regex` is a thread-list (Pike) VM, so there is no exponential
  backtracking. The cost is O(input × program), as `SEARCH_FIRST_PAINT`'s numbers show.
- **`docs/odin-regex-capture-bug.md` workaround.** Still needed: stdlib `regex.odin:508-512` still
  compacts unset groups. `find_subst_one` is still correct.
- **Replace All.** Captures and zero-width matches are handled, and the operation is one undo entry
  (`find_keep_set`, the last→first apply, expansions taken before the first splice).
- **Rules.** `rules_row_spans_of` bounds are fine (`row[i+1]` is guarded, length is checked before
  the compare, output saturates), and the rules are not extension-gated.
- **`find_paste` cap.** Rune-safe.

## Not covered

- `src/base` lexers (slice 05).
- The highlight window-edge and stale-span behaviour beyond re-reading `doc_draw`'s bootstrap. The
  registered lex-index HIGH dominates it.
- Non-ASCII case folding. It is unchanged since 2026-08-04 (ASCII-only by design), and command-line
  arguments mangled `é`, so it was not re-run.
- More than 4 GB: by reading only, since all offsets are `int` (64-bit).
- **Flaky test, environmental:** `findtest`'s first-paint timing gate failed once at 27.2 ms against a
  23.4 ms budget while ~13 agents shared the machine, and passed on re-run. This is a note for slice
  12, not a product bug.
