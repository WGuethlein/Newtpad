# Audit 11 — table view and chrome surfaces (2026-12-09, v0.91.0)

Scope: `src/program/table.odin`, `menu.odin`, `palette.odin`, `settings.odin`, `keymap.odin`,
`theme.odin`, `src/ui/`, plus the table call sites in `main.odin`, `commands.odin`, `doc.odin`,
`view.odin`. Read-only; nothing under `src/` was touched. This report replaces a partial one left by
an earlier agent. Every finding kept from it was re-checked against HEAD (`47bd825`), and two
findings are new in this pass: T-13 and U-04.

## Verdict

The grid's *geometry* is in good shape. Each axis has one producer, and `tablegridtest`,
`tablesorttest` and `gridlinktest` test the draw-vs-hit seam properly. **The grid's one write path is
not in good shape.** Cell editing gets a cell's *value* from one CSV grammar (`csv_fields`) and its
*byte range* from a different one (`csv_field_ranges`). It also commits on every click-away, whether
or not anything was typed. Take a row with a stray quote (`5" pipe,steel,3`): click that cell, then
click anywhere else, and the rest of the row is replaced by that one cell (T-01, reproduced on
verbatim copies of the parsers). Even in well-formed files, clicking through cells marks the document
modified and silently strips quoting (T-02). The previous audit's CRITICAL (a filter with no sort
desynchronises row offsets) is **still unfixed at HEAD** (T-03). In the chrome, one real bug is new.
The palette offers the tab-context-menu commands with no tab to act on. At startup that makes
"Close Other Tabs" close everything except slot 0, and makes the second "Close Tab" row close slot 0
(U-04). The previous audit fixed this for `keys.txt` but not for the palette. Menus, settings, keymap,
theme and `src/ui` are otherwise clean apart from LOW and NIT items. All 15 headless modes and
`odin test src/ui` (20/20) pass.

## Known-bug root causes

### #6 — table view (Ctrl+T) gated on file extension

- **The gate:** `doc_is_tabular`, `src/program/doc.odin:455-457` —
  `path_has_ext(doc.path, {".csv", ".tsv", ".tab", ".psv"})`. Untitled buffers pass
  (`doc.odin:444`). It is wrapped by `doc_can_table`, `doc.odin:600-602`.
- **Consumers:**
  - `.Toggle_Table` (`commands.odin:1946`): the command silently does nothing.
  - View-menu enablement (`menu.odin:198`, `:1176`).
  - The palette hides the row (`palette.odin:242`).
  - Session restore and the family default (`view.odin:63`).
  - Family-default learning (`commands.odin:2007`).
- **Why tests miss it:** this is the specified behaviour, and `menutest`/`palettetest` assert the
  gate.
- **Minimal fix:** make `doc_can_table` true for any `.Text` document (the manual toggle). Keep
  `doc_is_tabular` (extension, or a content sniff) for the *automatic* paths only.
- **What breaks if any text can enter, most important first:**
  1. **T-01/T-02 get far more exposure.** Logs and prose contain stray quotes, so one click then
     rewrites a line. Fix those first.
  2. `doc_view_apply` (`view.odin:63`) applies the learned `table_default` to anything
     `doc_can_table` accepts. Widen the gate naively and every new `.txt` opens as a grid once a CSV
     has been toggled. The default must stay keyed on `doc_is_tabular`.
  3. `doc_view_apply` clears `doc.table` *before* it asks the gate (`view.odin:47`, `:63`). A `.txt`
     left in the grid will therefore not restore into it unless that gate is the widened one.
  4. `table_choose_delim` (`table.odin:3645`) only ever answers tab or comma, and only from the first
     line (T-04). A `;` or `|` file becomes one column.
  5. `commands.odin:2007` must not learn a family default from a non-tabular file.
  6. Highlighting has its own separate extension table (`highlight.odin`). That is slice 09's.

### "Links do not open in table view" (`docs/reported-bugs.md:249`) — NOT root-caused

`gridlinktest` is green at HEAD (re-run today). Both views require Ctrl:
- The grid's handler is `main.odin:856-866`.
- The document's handler is `main.odin:1321-1337`.
- Both call the same `link_follow`.

The earlier pass also ruled the following out by reading:
- Nothing between the frame's first press reader and `main.odin:856` consumes a Ctrl+left press in
  the grid.
- A URL longer than `TABLE_COL_MAX` (40 cells) is clipped, not dropped.

What is worth knowing:
- **`gridlinktest`'s fixture does not exercise the shapes real data has.** Its three URLs are
  21–22 characters long (`test_modes.odin:40551`). It never covers:
  - a URL wider than a column (most real URLs);
  - a quoted cell;
  - a right-aligned column;
  - `table_hscroll_px > 0`.
- **Leading hypothesis (SUSPECTED): a click mismatch, not a broken path.** Wyatt's words were that
  links *highlight on click* but don't open.
  - The only thing in the grid that highlights on a click is the cell-edit box, and a **plain**
    click starts it (`main.odin:1054-1058`).
  - With Link style other than "On Ctrl", the grid draws underlines permanently
    (`main.odin:2349`), which reads as "clickable". A plain click then selects the cell instead of
    opening the link.
  - To confirm: add one `base.log_info` in the `main.odin:856` branch that records
    `key_ctrl_down()`, the link count and the hit result, then do one live click.

### #7 (adjacent) — there is no copy from the grid at all

See T-07. It is not in the brief's list by name, but it is the same family as "cannot copy from the
preview or the filter view".

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| T-01 | CRITICAL | VERIFIED | A cell's value and its byte range come from two different quote grammars; click + click-away on `5" pipe,steel,3` deletes the rest of the row |
| T-02 | HIGH | VERIFIED | Every click-away commits even when nothing was typed: marks modified, strips `"quoted"` fields, drops the opening quote of a multi-line quoted record |
| T-03 | CRITICAL | VERIFIED, REGISTERED | A filter with no sort still disables `table_sort_shift`; previous audit's CRITICAL, unfixed |
| U-04 | HIGH | VERIFIED (reading) | The palette offers the tab-menu and filter-menu commands with no target; at startup "Close Other Tabs" closes everything but slot 0 |
| T-04 | MEDIUM | VERIFIED (reading) | `.psv` and `;`-delimited files open as one column: `table_choose_delim` can only return tab or comma |
| T-05 | MEDIUM | VERIFIED (reading) | Shape A: the column count is fixed from the first 500 lines; fields in later, wider rows are never drawn or editable |
| T-06 | MEDIUM | VERIFIED (reading) | Headerless detection fires on numeric column titles (`name,2023,2024`) and demotes the header to a data row |
| T-07 | MEDIUM | VERIFIED (reading) | Nothing can be copied out of the grid; inside a cell edit Ctrl+C/V/A/Z bypass the editor |
| T-08 | MEDIUM | VERIFIED (reading) | Undo is refused in table view, so a cell edit (including T-01's) cannot be undone without leaving the grid |
| T-13 | LOW | VERIFIED (reading) | Lines over 8 KiB: the cell crossing the cap is edited as if it ended there; a commit leaves the old tail glued on |
| T-09 | LOW | SUSPECTED | The edit box draws its text unclipped over neighbouring cells; no in-cell scroll |
| T-10 | LOW | VERIFIED (reading) | The sort, filter and width passes step `end + 1` on a cap-split line, while the grid steps `end`: two row models for lines over 8 KiB |
| T-11 | LOW | VERIFIED (reading) | Under filter + sort an edited row is not re-placed (`view` not rebuilt); text sort is case-sensitive while the filter list is not |
| U-01 | LOW | VERIFIED (reading) | A UTF-8 BOM on `keys.txt` or a theme file makes line 1 unparseable (a BOM'd `base light` loads the dark base) |
| T-12 | NIT | VERIFIED (reading) | Link style "Tint" still underlines in the grid, and the grid never tints |
| U-02 | NIT | VERIFIED (reading) | A right-click outside an open context menu does not dismiss it |
| U-03 | NIT | VERIFIED (reading) | Palette chord-column width is cached forever (prior audit LOW, unfixed); `ui.rnd` rounds negatives toward zero; `split_frac nan` and `#-1…` hex are accepted |

Counts (new): 1 CRITICAL, 2 HIGH, 5 MEDIUM, 5 LOW, 3 NIT. Registered and still open: 1 CRITICAL (T-03).

## Finding details

### T-01 — CRITICAL — the cell's value and its byte range are parsed by two different grammars

**Where:**
- `table_field_at`, `src/program/table.odin:4505-4523`: the range comes from `:4515`, the value from
  `:4519`.
- `csv_field_ranges`, `:4451-4479`.
- `csv_fields`, `:3665-3698`.
- The commit, `:4796-4798`.
- The click path, `main.odin:1054-1058`.

**Mechanism.** The two parsers disagree about quotes:
- `csv_fields` treats `"` as a quote **only when it is the first byte of a field**; anywhere else it
  is literal.
- `csv_field_ranges` toggles `in_q` on a `"` **anywhere**.

`table_field_at` takes `fs/fe` from the second and `val` from the first, indexed by the same `col`.
When they disagree about where fields end, the edit buffer holds field N's value while `[fs,fe)`
spans something else. `table_edit_commit` then replaces `[fs,fe)` with `csv_serialize(val)`.
`table_edit_line_intact` cannot catch this: the line is intact, and the range was wrong from the
start. This is Shape B in its purest form.

**Trigger (reproduced).** I used verbatim copies of the three procs, checked line by line against
HEAD (`%TEMP%\newtpad-audit\11-table-ui\csvprobe\`), and drove them the way `table_field_at` and
`table_edit_commit` drive them. "Commit UNCHANGED" means a click with no typing, then a click-away:

```
"5\" pipe,steel,3"     csv_fields=3 ["5\" pipe","steel","3"]   csv_field_ranges=1 [whole line]
  click col 0, commit UNCHANGED -> "\"5\"\" pipe\""        <- "steel" and "3" are gone
  col 1: table_field_at REFUSES (col >= len(ranges))       <- the other cells are dead
"a, \"x,y\",c"         csv_fields=4   csv_field_ranges=3
  click col 1, commit UNCHANGED -> "a,\" \"\"x\",c"        <- `,y"` deleted
```

Live: open a CSV with an inch mark or any stray quote mid-field and press Ctrl+T. Click that cell,
then click any other cell (or press Enter or Tab, scroll, or press Ctrl+T). No typing is needed
(see T-02). The row collapses, and Ctrl+Z is refused in the grid (T-08).

**Status caveat:** verified at function level on verbatim copies, and traced end to end by reading.
It was not run through the real `Document`, because no headless mode takes a fixture and building is
not allowed. It is rated CRITICAL because it is silent data loss on the grid's only write path. The
input (an unbalanced or mid-field quote) is uncommon in clean exports and ordinary in hand-made data.

**Fix direction.** Use one parser. A single `csv_split` should return, for each field, both the raw
span and the unquoted value; `csv_fields`, `csv_field_ranges` and `csv_field_into` then become views
of it. Until then, `table_field_at` should refuse when `len(ranges) != len(fields)`.

**Test that fails with the bug.**
- In `tablecellstest`: use a corpus including `5" pipe,steel,3`, `a, "x,y",c`, `a,"b"x,c` and
  `a,"unterminated`. Assert `len(csv_field_ranges) == len(csv_fields)`. Also assert that splicing
  `csv_serialize(csv_fields[i])` into `ranges[i]` leaves every *other* field's value unchanged.
- In `tablegridtest`: click cell 0 of that row, commit untouched, and assert the buffer is
  byte-identical.

**Why tests missed it.** `csvtest` checks 8 well-formed lines through `csv_fields` only.
`tablecellstest` (`table_selftest`, `table.odin:4857`) checks well-formed lines through
`csv_field_ranges` only. Nothing compares the two parsers.

### T-02 — HIGH — a commit with nothing typed still rewrites the field

**Where:**
- `table_edit_commit`, `table.odin:4761-4798`. Nothing checks for an unchanged value before
  `doc_replace_range` at `:4798`.
- The click-away commit, `main.odin:1056`.
- `doc_replace_range`, `doc.odin:3724-3732`, which calls `push_undo` unconditionally whenever the
  range is non-empty.

**Mechanism.** A plain click starts an edit, and the next click anywhere in the content area commits
it. The commit always splices `csv_serialize(buf)` over the raw span. The same probe reproduces all
of these:

| Raw field | After click + click-away | Effect |
|---|---|---|
| `b` | `b` | bytes equal, but the tab goes modified and an undo step is pushed |
| `"b"` (exporter quotes everything) | `b` | quoting stripped; the file changes on save |
| `a,"line1` (first physical line of a multi-line quoted field) | `a,line1` | opening quote dropped; the record is now malformed for every real CSV parser |
| `"b"x` | `b` | the trailing `x` is deleted |

So *reading* a CSV by clicking cells dirties it and prompts for save on close. For "quote-all"
exports, which are very common, it also rewrites every visited cell. The multi-line row case is real
corruption of a file that the header comment calls merely "not supported" (`table.odin:8-9`).

**Fix direction.** Record the original value in `table_edit_start`. In `table_edit_commit`, return
before the splice when `table_edit_buf == original`.

**Test that fails.** In `tablegridtest`: start an edit on `a,"b",c` col 1 and commit untouched.
Assert `doc.modified == false`, `doc.revision` unchanged, and the buffer byte-identical.

### T-03 — CRITICAL, REGISTERED — filter with no sort leaves row offsets unrepaired

**Where:** `table_sort_shift`, `table.odin:2430-2432`: `if s.nkeys == 0 || len(s.offs) == 0 {return}`.
It is reached from `doc.odin:3060` on every buffer write.

This is the finding from `docs/audits/2026-08-04/04-markdown-table.md:69`, indexed at
`docs/reported-bugs.md:56`. **The guard is unchanged at HEAD.** The chain, all re-read today:
1. `table_filter_open` (`:1537`) fills `table_sort.offs` (`:1554-1568`) and never sets `nkeys`.
2. `table_indexed` (`:1481`) is true for a filter alone, so `table_row_start` (`:764-767`) resolves
   rows through `offs`.
3. `table_edit_commit` re-sorts only `if resort && table_sorted(doc)` (`:4834`), which is false here.

So one length-changing cell edit leaves every offset after it stale by the delta. Rows below then
draw as fragments, and the next edit lands at the wrong bytes. `table_edit_line_intact` refuses
*that* commit only if the snapped bytes differ, and with fixed-width data they may not. The previous
audit's one-line fix still applies:
`if (s.nkeys == 0 && !doc.table_filter.active) || len(s.offs) == 0 {return}`.
Not counted as new.

### U-04 — HIGH — the palette runs tab-menu commands against a tab nobody chose

**Where:**
- `command_in_palette`, `palette.odin:113-156`. It excludes only the six `Table_Sort_*` commands.
- `command_needs_menu_target`, `commands.odin:1317-1330`. It lists the six sorts, **the four tab
  commands** (`.Tab_Reveal`, `.Tab_Copy_Path`, `.Tab_Close_This`, `.Tab_Close_Others`) and **the four
  filter commands**.
- That predicate is consulted only by `command_from_name` (`keymap.odin:291`), never by the palette.
- `palette_execute` dispatches whatever was picked (`palette.odin:639-641`).
- The dispatch arms are at `commands.odin:2327-2370`.

**Mechanism.** `app.menu.ctx_tab` is assigned in only two places: `menu_open_ctx` sets it to -1
(`menu.odin:1283`, header menu) and `menu_open_tab_ctx` sets it to the slot (`:1321`). The menu-state
reset (`menu.odin:915-925`) does not touch it, so at startup it is the zero value, **0**. It survives
`menu_close` by design. Ctrl+P → `>close` lists **two** rows titled "Close Tab": `.Tab_Close`
(Ctrl+W, the active tab) and `.Tab_Close_This` (`commands.odin:306` and `:316`). It also lists
"Close Other Tabs". The results:
- Pick the wrong "Close Tab", and slot 0 closes rather than the active tab.
- Pick "Close Other Tabs" before any tab context menu has been opened this session, and every tab
  except slot 0 is closed. The active tab is closed if it is not slot 0.
- After a tab context menu has been used, both act on whatever tab was last right-clicked.
- After a *header* context menu (`ctx_tab = -1`), they silently do nothing.

"Reveal in Explorer" and "Copy Full Path" likewise act on slot 0. Unsaved tabs still prompt
(`request_close_tab`), so this is wrong-tab closure, not data loss. That is HIGH, not CRITICAL.

This is the previous audit's HIGH ("Eight commands that require a menu target are reachable from the
command palette…", `2026-08-04/06-ui-shell.md:98`). It was **fixed for the six sorts and for
`keys.txt`, not for the palette route of the tab and filter commands.** It is not in HANDOFF §5.
HANDOFF line 5986 states the keymap half of the rule only.

**Fix.** Make `command_in_palette` return false when `command_needs_menu_target(cmd)`, so one
predicate closes both routes. Optionally, initialise `ctx_tab = -1` in the reset.

**Test that fails.** In `palettetest`: for every `Command_Id`, assert
`!(command_in_palette(c) && command_needs_menu_target(c))`. That fails today on 8 commands.

### T-04 — MEDIUM — `.psv` and semicolon files are one column

**Where:** `table_choose_delim`, `table.odin:3645-3661`. The gate is `doc.odin:456`;
`docs/features.md` advertises `.psv`.

The proc returns `'\t'` for a `.tsv` suffix. Otherwise it returns whichever of tab or comma line 1
has more of; `'|'` and `';'` are never candidates. A `.psv` passes the extension gate and opens as a
single wide column, and so does a European-locale Excel export (`a;b;c`). Three smaller defects:
- the count is quote-unaware;
- it reads only line 1;
- the `.tsv` test is case-sensitive, while the gate lower-cases (`DATA.TSV` with a comma in line 1
  picks comma).

**Fix:** consider `, \t ; |` and pick the one with the highest *consistent* per-line count over the
first few lines, ignoring delimiters inside quotes. **Test:** `csvtest`, where `a|b|c\n1|2|3`
chooses `|`.

### T-05 — MEDIUM — Shape A: the column count is a 500-line sample presented as the table

**Where:**
- `table_compute_widths`, `table.odin:3498-3536` (`for row in 0 ..< TABLE_SAMPLE`).
- `table_cols_layout`, `:2749-2771`, iterates `doc.table_widths`.
- `doc.table_cols = len(colw)`, `:3889`.
- `table_cell_at_index` bounds on `doc.table_cols`, `:4557`.

`doc.table_widths` grows only for columns seen in the first 500 physical lines. In a row at line 501
or later, any fields beyond the widest sampled row:
- are not drawn;
- cannot be hit-tested;
- cannot be reached by Tab.

The only signal is the 2px malformed-row bar. The table file itself quotes §10's rule: "silently
dropping data in a data viewer is the worst possible failure".

**Trigger:** 600 rows of `a,b,c`, then `a,b,c,d,e`. Columns D and E never appear.
**Fix:** when the draw parses a visible row with `len(fields) > len(table_widths)`, extend the widths
by appending at `TABLE_COL_MIN`. Columns then only ever grow, which never shifts existing ones.
**Test:** in `tablegridtest`, scroll to such a row and assert that `table_cols_layout` covers 5
columns.

### T-06 — MEDIUM — numeric column titles are taken for data

**Where:** `table_detect_headerless`, `table.odin:651-697` (the decision is at `:690-694`).

The rule: if any column's data is all-numeric **and** its line-0 cell is a number, the file is
treated as headerless. `name,2023,2024` over `alice,5,6` satisfies it. Years, quarter numbers, bin
edges and sensor ids are all ordinary column titles. The header is then demoted to data row 1,
sorted in with the data, counted, and replaced by "Column A/B/C". The header menu can override this,
but the default is wrong for a whole class of pivot-style files. `tablesorttest`'s headerless cases
do not include this shape.

**Fix direction:** require that line 0 is numeric in *every* numeric-consistent column, or that it
has no non-numeric cell in a text column. **Test:** add `name,2023,2024\nalice,5,6` with
`want = false`.

### T-07 — MEDIUM — nothing can be copied from the grid

**Where:**
- `.Copy`, `commands.odin:1600-1632`.
- The cell-edit key intercept, `commands.odin:976` (`!ev.ctrl && !ev.alt`).
- The read-only guard, `commands.odin:1449`.

The grid has no selection model. `.Copy` reads `doc_selected_text`, which is the *text view's*
linear selection. With no edit open, Ctrl+C copies nothing, or after Ctrl+A the raw file. While a
cell is being edited, every Ctrl chord skips the cell editor and goes to the document:
- Ctrl+C does not copy the cell.
- Ctrl+V is refused by the read-only guard, so nothing can be pasted into a cell.
- Ctrl+A selects the hidden document.

This is the same family as known bug #7.
**Fix direction:** in `key_route`, give the open cell edit Ctrl+C, Ctrl+V and Ctrl+A. With no edit
open, make Ctrl+C copy the last-clicked cell (or the row, tab-separated).

### T-08 — MEDIUM — a cell edit cannot be undone in the view it was made in

**Where:**
- `command_mutates_doc` lists `.Undo, .Redo` (`commands.odin:1239`).
- `doc_read_only_view` is true for `doc.table` (`doc.odin:734-736`).
- The guard returns early (`commands.odin:1449`).
- `tablereadonlytest` pins this behaviour.

`table_edit_commit`'s comment says the write goes through the document's undo, and it does. But
Ctrl+Z is refused while `doc.table` is set. The user must press Ctrl+T to leave the grid, Ctrl+Z,
then Ctrl+T to return, losing sort, filter and column widths. The guard exists to protect an *open*
edit's captured span. It could allow Undo and Redo when `!doc.table_editing`; `apply_snapshot`
already clears sort and filter. Fixing this greatly reduces the cost of T-01 and T-02.

### T-13 — LOW — the cell crossing `RENDER_LINE_CAP` is edited as if it ended at the cap (new)

**Where:**
- `table_field_at`, `table.odin:4509-4518`: `pt_line_end_cap(…, RENDER_LINE_CAP)`, then ranges over
  the capped bytes.
- `csv_field_ranges` closes the last range at `n` (`:4477`).
- `pt_line_end_cap`, `base/piecetable.odin:371`, returns `p + cap` when no newline is found.

On a line longer than 8 KiB, the field that straddles byte 8192 gets `fe = p + 8192`. The edit box
shows only the part before the cap, and the commit splices `[fs, p+8192)`. The rest of the original
field survives after the new value. If the cap falls inside a quoted field, the new value is
serialised with quotes, followed by the original's tail and closing quote, which makes the record
malformed. This is the same Shape A as T-10 seen from the write side: a capped read used as though it
were the whole field. Long lines are rare in CSV, but a JSON-blob column is a realistic trigger.

**Fix:** refuse to start an edit whose `fe` equals the cap boundary (`fe - p == RENDER_LINE_CAP`).
**Test:** a 9,000-byte line with col 1 straddling the cap, and assert `table_cell_at` refuses it.

### T-09 — LOW, SUSPECTED — the edit box does not clip or scroll its text

**Where:** `table.odin:4031-4036`. The box quad is `min(col.w, right - col.x)` wide, but the buffer
is drawn whole with `plat.text_draw`, and the caret at `tx + caret_cells*char_w`. A value wider than
its column paints over the neighbouring cells and can put the caret past the window edge. This was
not rendered here. Confirm it with an offscreen frame or by eye.

### T-10 — LOW — two row models for lines longer than `RENDER_LINE_CAP`

`table_row_next` (`table.odin:779`ff) steps to `e` on a synthetic cap break and to `e + 1` on a real
newline. These passes still step `end + 1` unconditionally:
- `table_filter_open` (`:1594`);
- `table_sort_build`;
- `table_compute_widths` (`:3535`);
- `table_detect_headerless` (`:686`).

For a row over 8 KiB, the index's `offs` are therefore not the grid's row starts. **Fix:** share
`table_row_next`'s step.

### T-11 — LOW — filter + sort + edit, and sort collation

- `table_sort_reposition` (`table.odin:2308`) rewrites `perm`/`rank` but not
  `table_filter.view`/`vrank`. With a filter and a sort both live, an edited row stays where it was
  until the next re-sort. There is no wrong-row write, just a stale order.
- `sort_less_keys` (`:1388`ff) compares text keys bytewise (`:1402`), so `Zebra` sorts before
  `apple`. `filter_sort_values` folds case. The same column reads in two different orders in the
  grid and in its own filter dropdown.

### U-01 — LOW — BOM on a hand-edited config file

None of the three loaders strips `EF BB BF`, and `strings.trim_space` does not remove U+FEFF:
- `keymap_load` reads with `os.read_entire_file` (`keymap.odin:488`).
- `theme_load_file` reads with `plat.file_read_all` (`theme.odin:673`), which is a raw range read
  (`platform/file.odin:337-341`).
- `settings_load` reads the same way (`settings.odin:361`).

The effects:
- `keys.txt`: line 1 does not start with `#`, so a BOM'd seed comment is counted as malformed. After
  a save, the reload note then reports a refused line.
- A theme file: `"﻿base"` is not equal to `"base"`, so a BOM'd `base light` loads the dark
  base.
- `settings.txt`: unaffected, because line 1 is the version header.

This matters only for files saved by an editor that writes a BOM. **Fix:** strip a leading BOM in
the three loaders.

### T-12 / U-02 / U-03 — NITs

- **T-12:** `main.odin:2349` underlines grid links for every style except `.Hover`, including
  `.Tint` ("always tint, no underline"). The grid has no tint path at all.
- **U-02:** `menu_hit_test` reads only `win.mouse_pressed` (`menu.odin:1059`). A right press outside
  an open context menu does not close it. This matters once a general context menu exists.
- **U-03:**
  - `palette_widest_chord` caches `g_chord_cells` forever (`palette.odin:439-445`), but
    `command_chord` reads the runtime keymap, which reloads mid-session. This is the previous
    audit's LOW, still unfixed.
  - `ui.rnd` (`src/ui/control.odin:91`) is `f32(int(v + 0.5))`, which rounds negatives toward zero.
    `x` and `w` are also snapped independently, so `rnd(x)+rnd(w)` can differ from the snapped right
    edge by 1px, and adjacent half-open boxes can overlap by a pixel.
  - `settings_load` accepts `split_frac nan`, because a clamp does not repair NaN.
  - `theme_parse_hex` accepts `#-1+2+3` via `parse_int`.

## The menu system, for whoever builds the context menu

**Confirmed: there is no right-click menu on the document body, on grid cells, or in the Ctrl+L
filter view.** Three context menus exist:
- tab (`ui_tabs.odin`, `menu_open_tab_ctx`, `menu.odin:1321`);
- table header (`main.odin:969`);
- markdown preview (`main.odin:995`).

- **Declare:** a package-level `[]Menu_Item` (`menu.odin:79`). Fields: `cmd`, optional
  `checked(app, item)`, optional `enabled(app)`, `payload: int`, and `text` (a label-only row).
  `cmd == .None` is a separator. Examples: `preview_menu_items` `:688`, `table_header_menu_items`
  `:715`, `tab_menu_items` `:792`. Labels come from `command_table`.
- **Open at a point:** `menu_open_ctx(app, items, x, y, col)` (`menu.odin:1274`). **The slice must
  outlive the frame,** because it is stored in `Menu_State.ctx_items`. Rows built at runtime must be
  owned by the App (see `menu_filter_items`, `:278`).
- **Target:** commands read `app.menu.ctx_col`, `ctx_tab` or `ctx_payload`: three ints and no
  general payload. A body menu that needs a byte offset or a row needs a new field. `enabled` takes
  only `app`, so context-dependent enablement must read those fields too. **Every new
  menu-targeted command must go into `command_needs_menu_target`, and after U-04's fix that will also
  keep it out of the palette.**
- **Size and position:** `menu_dropdown_rect` (`:1646`).
  - Width comes from `dropdown_w`.
  - Height is the sum of the rows, clamped to the space below the anchor, flipping above when there
    is more room there.
  - `x` is clamped to the window.
  - Only the filter dropdown is capped at `MENU_MAX_ROWS` (12).
- **Scroll:** `menu.top`, `menu_wheel` `:1846`, `menu_vbar` `:1777`, `menu_scroll_to_item` `:1952`.
  This works for any dropdown taller than its rect. HANDOFF §5 still registers that the draw writes
  `menu.top`.
- **Dismiss:** `menu_close` runs on Esc, on a left click outside (`menu_hit_test`), on focus loss,
  and after a pick unless `command_keeps_menu_open`. It does not run on a right click (U-02).
- **Assumptions to respect:**
  1. One-shot presses, including the right press, are cleared unconditionally by
     `plat.window_clear_oneshot_presses` at `main.odin:1015`. A new reader must sit above that line.
  2. Gate the hit-test on `!app_content_overlay_active(&app)`.
  3. While a menu is open, the keyboard goes to `Ctx.Menu`, but `.Font` and `.Settings` outrank it.
  4. `menu_open_tab_ctx` hard-codes its `y` to the bar. Do not copy that.
- **For "inspect surrounding lines in the filter view":** the filter view's press handler is at
  `main.odin:1339`ff. A right press never reaches it today because of the clear at `:1015`.

## Clean areas (one line each)

- **Sort:** deterministic (`a.row < b.row` tie-break). It refuses past `TABLE_SORT_MAX` (100k)
  rather than truncating, and the row count shows `~` while the index is running. No Shape A in the
  row-cap handling.
- **Unsorted grid:** walks lines, has no row cap, and gives an exact count once indexed.
- **Grid hit-test vs draw** at h-scroll, sticky header and gutter cover: one producer each, and
  `tablegridtest` is green.
- **BOM and CRLF in the grid:** the BOM is stripped at decode, and `\r` is trimmed per row.
- **Palette:**
  - Scroll is resolved in the input phase (`palette_move`) and clicks map to screen row + `top`.
  - Hover no longer overwrites the selection.
  - Backspace removes whole runes.
  - The highlighted-match draw is rune-correct.
  - The previous audit's three palette HIGHs are fixed. Its "commands with no target" HIGH is only
    half fixed (U-04).
- **Settings persistence:** unknown keys are ignored, enums are range-checked, numerics are clamped
  (except NaN).
- **Keymap parse:** every refusal is counted and logged; reserved and OS-owned chords are refused;
  the last line wins (`#reverse`, `keymap.odin:265`).
- **Theme parse:** unknown roles and malformed colours keep the base value.
- **`src/ui`:** `pack` terminates, its tie rule is tested, and the snapped segmented path is tested.
  The 20 tests assert values, not bounds.

## Mode results (prebuilt debug exe, HEAD)

These all exit 0 with zero `FAIL` lines: `csvtest`, `tablecellstest`, `tablereadonlytest`,
`tablegridtest`, `tablesorttest`, `gridlinktest`, `menutest`, `palettetest`, `settingstest`,
`fonttest`, `statusbartest`, `keymaptest` and `themetest`. `csvtest`, `tablecellstest`,
`tablereadonlytest` and `gridlinktest` were re-run in this pass.

Two modes need explanation:
- `menuseam`: 16 of 16 cases diverge. That is expected, because it is the falsifier.
- `celltest`: it only prints (already listed as owed).

`odin test src/ui -collection:src=src`: 20/20, re-run in this pass. Outputs are in
`%TEMP%\newtpad-audit\11-table-ui\out\`.

## Not covered

- T-01 and T-02 were not driven through a real `Document` and frame loop (building is not allowed).
  The verifier should do that first.
- There was no live GUI, so T-09 and the links report are unconfirmed visually.
- U-04 was verified by reading only; the `palettetest` assertion above would confirm it headlessly.
- `table_draw`'s header, arrow and chevron geometry and the summary row were skimmed, not audited.
  `tablegridtest` and `tablesorttest` cover them heavily.
- Filter-dropdown performance at ~100k distinct values, and grid behaviour on huge (multi-GB) files,
  were not measured.
- The pixel output of `settings_draw`, `fontpage.odin`, `palette_draw` and `menu_draw_dropdown` was
  not checked.
- The previous audit's markdown findings are slice 10's.
