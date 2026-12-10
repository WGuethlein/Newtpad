# SPEC 2: Surrounding lines from the filter view, without losing the filter

## 0. How (A) and (B) relate

- **(B) jump-and-return** is built on [FS]: `filter_jump` (`find.odin:≈2503`), `Filter_Return` (`≈2406`), `filter_return_apply` (`≈2453`). Enter or a double-click leaves for the document; Ctrl+L returns.
- **(A) inline context** keeps you *in* the list.
- In the filter row's context menu (Spec 1 §4) both appear, (A) first:
  - **Show Context** (checkable) = (A), read in place, filter kept;
  - **Go to Line in Document** = `.Filter_Jump` = (B), to edit or read further than the radius.

## 1. Interaction (one primary model)

**Recommended: one global toggle, at a fixed radius.**
- `FILTER_CONTEXT_LINES :: 3`, the same N for every match, like `grep -C3`.
- One command, `Filter_Context_Toggle`, class `.Active`, palette-visible as "Show Context Lines".
- Bound to **Alt+X** in `.Find`, beside Alt+R/C/W (`commands.odin` bindings). It reaches `.Filter_List` through `resolve_key`'s `.Find` lookup (`commands.odin:974-979` [FS]).
- Also the checkable "Show Context" row in the filter context menu.
- The state is `Find.context: bool` (`find.odin:≈173`, beside `regex` / `whole_word`).
- The banner says so in words: `filter_banner_text` (`find.odin:≈2317`) appends `· context ±3`. No new clickable chip widget.

**Why not per-row expansion or a stepping radius (principle 3).**
- Per-row needs an expanded set that has to be invalidated per query, a second gesture to collapse each row, and a prefix structure updated on every toggle.
- A 0/1/3/5 control is an option the user must manage.
- Global plus one bit gives an arithmetic row model (§2).

**The owner's "right-click and inspect" is met by anchoring.** Toggling from the menu keeps the clicked row at the same screen row, so its neighbours open around it in place.

```odin
filter_context_set :: proc(doc: ^Document, t: ^plat.Text, on: bool, anchor_off: int, anchor_screen_row: int)
```
- Anchor = the filter caret if live (a right-click has just placed it), else the top row.
- After the rebuild: `filter_set_top(filter_back_rows(doc, t, row_start(anchor), anchor_screen_row))`, then `filter_clamp_top`.
- Turning it off runs `filter_sel_recheck` ([FS] `doc.odin:≈2250`), which drops a selection whose end sat on a context row.

**Esc** does nothing to context. It is a view setting like regex, not a level: Esc keeps [FS]'s chain (list → field → close).

**Persistence.**
- It has the same lifetime as the regex/case/word toggles.
- It survives a query change: the rows rebuild and the flag stays.
- It survives growth and tail-follow. A pinned view stays pinned, because `doc_tail_pinned` (`tail.odin:25-31`) and `filter_max_top` count rows, context included.
- It survives jump-and-return: the flag is not touched by `filter_jump`, and `Filter_Return.top_line` resolves through the row model.
- It survives reload: add `context = f.context` to `doc_reload_carry_take`'s explicit `Find` copy (`tail.odin:≈360-371`).

## 2. The row model

**Assignment rule.** Let `L_i` = `filter_line_nos[i]` (exact, counted by the worker). For each match i:
- `prev_hi = L_{i-1} + after_{i-1}`, with `prev_hi = 0` for i = 0;
- `lo_i = max(L_i - N, prev_hi + 1, 1)`;
- `gap_i = 1` if `i > 0 && L_i - N > prev_hi + 1`, else 0;
- `hi_i = min(L_i + N, L_{i+1} - 1)` for every match but the last;
- for the last: `hi = L + min(N, tail_after)`, where `tail_after` is a bounded forward walk that counts which of the next N lines exist.

A line inside two radii belongs to the earlier match's after-context. A line that is itself a match is always a `Match` row. There are no leading or trailing gaps (grep's convention).

**Counts are pure arithmetic on line numbers.** No bytes are read except the one tail walk:

```odin
FILTER_CONTEXT_LINES :: 3
FILTER_CTX_SCAN_CAP  :: 64 * 1024    // per context line, each direction; measure in X7
FILTER_CTX_LC        :: 256
Filter_Gap :: enum u8 {Hidden, Unread}
Filter_Row :: struct {kind: Filter_Row_Kind, line_start, line_no, fi: int, gap: Filter_Gap, hidden: int} // [FS] doc.odin:≈1819 + gap/hidden

Filter_Ctx :: struct {
	n:          int,           // radius in effect; 0 = rows ARE the matches, nothing built
	gen:        u64,           // doc.filter_gen it describes
	valid:      int,           // filter_lines[:valid] folded into base (lowered by the writers below)
	base:       [dynamic]int,  // base[i] = row index of match i's first row (its Gap, else its first before-line, else itself)
	tail_after: int,           // after-context lines that exist past the last match...
	tail_len:   int,           // ...measured at this pt.length (-1 = not yet)
	lc_ri:      [FILTER_CTX_LC]int, // context line-start cache, direct-mapped by ri; value ri+1 (0 = empty)
	lc_off:     [FILTER_CTX_LC]int, // its line start, or -1 = unreadable within the cap
}
// Document gains filter_ctx: Filter_Ctx; Find gains context: bool.
filter_ctx_sync        :: proc(doc: ^Document)  // at the entry of filter_row_count/at/of; O(matches added since valid)
filter_ctx_counts      :: proc(doc: ^Document, i: int) -> (gap, before, after: int)
filter_ctx_line_start  :: proc(doc: ^Document, i, delta: int) -> (ls: int, ok: bool) // walk from filter_lines[i]; cached
filter_lines_push      :: proc(doc: ^Document, ls, line_no: int) // THE writers of filter_lines/filter_line_nos;
filter_lines_trim      :: proc(doc: ^Document, n: int)           // each lowers filter_ctx.valid
filter_lines_reset     :: proc(doc: ^Document)
```

**Mapping.**
- `filter_row_at(ri)`:
  1. `i = upper_bound(base, ri) - 1`, `k = ri - base[i]`.
  2. A `Gap` if `gap_i && k == 0`. Its `line_start` is the next row's start (the reserved semantics, `doc.odin:≈1858` [FS]); `hidden = lo_i - prev_hi - 1`.
  3. Then the before-lines, the `Match` (`line_start = filter_lines[i]`), then the after-lines.
  4. A `Context` row's `line_no` is `L_i ± d`. Its start comes from a cached bounded walk of d lines.
  5. A walk that hits `FILTER_CTX_SCAN_CAP` gives a `Gap` with `gap = .Unread` for that line and every line beyond it in that direction. That is Shape A answered honestly: drawn as "line too long to show", never a guessed offset.
- `filter_row_of(off)`:
  1. `i` = the last match with `filter_lines[i] <= off`, by binary search on `filter_lines`.
  2. Candidates: match i's line and after-lines (walk forward up to `after_i` lines), then match i+1's before-lines (walk back).
  3. The answer is the last row whose start ≤ off, which is never a Gap.
  4. Cost: O(log n) plus at most N bounded line scans.
- [FS]'s fix-round `filter_row_of` binary-searches rows by calling `filter_row_at` at each probe (`doc.odin:≈1850`). Under context, every probe would be a walk, so X2 replaces it with the match-level search above.

**Memory and cost.**
- `base` is 8 B per match: 800 KB at `MAX_MATCHES` = 100k (`find.odin:23`). The cache is 4 KB.
- The rebuild after a restart is O(n) integer work. Appends are incremental from `valid - 1`, because adding match i+1 changes match i's `hi`.

**Procs that must go through the accessors.**

Still direct on the [FS] working tree:
- `gutter_layout` takes the gutter width from the last `filter_line_nos` (`doc.odin:330-331`). Under context that is wrong once the last match's after-lines add a digit. Use `filter_row_at(count - 1).line_no`.
- The reload carry stores `filter_top` as a row index (`tail.odin:374`, `:419`). Carry the top row's `line_start` and re-resolve with `filter_row_of` after the re-run, as `find_hold_release` already does.
- The writers bypass the single-writer rule: `find_extend`'s pop loop (`find.odin:≈685-687`), `find_hold_release` (`≈775-781`), `search_reset` (`≈902-903`), the hold swap (`≈954-969`), `find_merge` (`≈1075-1077`). Route them through `filter_lines_*`.
- The banner's `len(filter_lines)` (`≈2324-2328`) counts matching lines. That is correct; keep it.

Already moved in [FS]'s fix round (the reviewer's findings). Re-verify at merge:
- `filter_row_of`
- `filter_off_listed`, now through `filter_row_holds` (`doc.odin:≈1867`, `≈2185`)
- the hold release's top-line lookup
- `h.top_line` in `find_recompute_core`
- `filter_return_apply`'s `found`
- caret moves skipping Gaps through `filter_caret_row` (`≈1877`, used throughout `filter_caret_move`)

Not yet Gap-aware on [FS]:
- `visible_next`'s filter branch (`doc.odin:≈2240`): a Gap must emit `start = end = vis_end = line_start`, `line_end = true`, no wrap test, no byte read;
- `filter_line_rows` (`≈1641`): a Gap is one row;
- `doc_selection_rects` (`≈5986`): skip `it.kind == .Gap`.

`doc_pos_at` needs nothing: a Gap's start is the next row's start, so a press on a Gap resolves to the next row by construction, as reserved.

## 3. Selection and copy

- **Context rows are selectable and copied.** Reading and copying the neighbourhood is the point.
- **A Gap is never selectable.** The caret skips it; the selection rects skip it.
- **Copy across a Gap emits `--` plus the line terminator**, like grep. It is emitted only when the selection has bytes on both sides of the gap. A silently joined excerpt reads as contiguous text.
- `filter_sel_text`'s `if r.kind == .Gap {continue}` (`doc.odin:≈5752`) becomes that emit.
- An `.Unread` gap also copies as `--`, and the copy notice says so: `[COPIED N LINES - 1 line too long to show was left out]`, through [FS]'s `filter_copy_notice` route.
- **Ctrl+A** = every row, context included. `filter_sel_range`'s `all` (`≈1977`) already starts at row 0's `line_start`, which becomes the first before-line.

## 4. Drawing

- **No new colour role.**
- **Context rows:** `Text_Muted`, with no lexer and no rule spans.
  - Muted-on-base is one of §17's six measured pairs. Alpha-dimmed syntax colours would be unmeasured pairs (§17: "measure the text on the highlight").
  - Skipping `doc_lex_state_at(…, LEX_FILTER_RESYNC_WINDOW)` (`doc.odin:≈6820`) saves 4 KiB per row, on exactly the rows context multiplies.
  - Ctrl-held link spans stay.
- **Match rows** are unchanged, and only they carry match highlighting. A multi-line match's bytes on a context row are still highlighted by offset (`find_match_rects` works on offsets); that is correct, not an exception.
- **The gutter** shows each row's real `line_no` from `gutter_rows` (`≈6874`, already `it.line_no` and already skipping Gap). Numbers are contiguous within a group, so context is visibly contiguous; all numbers stay `Text_Muted` (§12). The caret row's number takes `Text_Primary` (§8).
- **Gap row:** the UI spec has no gap marker (§12 checked). It draws `-- 1,203 lines --` (or `-- line too long to show --`) in `Text_Muted` at `GUTTER.clip_x`, not panned by `H_SCROLL`. The line count is exact from `hidden`.

## 5. Growth and re-runs (the invalidation rules)

- **The index keys on two things:** `filter_gen` (row *meaning*, the selection's contract) and the writers' low-water mark `valid`.
- **Never on `filter_gen` alone.** `find_extend` pops trailing matches and re-appends *without* bumping `filter_gen` (`find.odin:≈685`). An index keyed only on `filter_gen` would keep stale `base` entries. That is the same shape as the stale-selection copy bug the [FS] review found.
- **Tail append:** the extension trims and re-appends through `filter_lines_*`. `tail_after` is re-walked when `tail_len != pt.length`. Rows grow; `filter_gen` and the selection survive.
- **Regex `Find_Hold` re-run:** the old list and the old index stay on screen through the hold. The release resets the list, so `valid = 0` and the index rebuilds once.
- **Edits** happen outside the read-only list, so the search restarts: `filter_gen` bumps and the index rebuilds.
- **Reload:** `doc^ = fresh` zeroes `filter_ctx`; `Find.context` and the top line are carried (§1, §2).

## 6. Performance (multi-GB file, 100k matches, N = 3)

- Building `base` is about 100k integer operations on the main thread, incremental per merge.
- Rows resolve viewport-first: only drawn rows (plus `filter_row_of` probes) walk, and only through the cache.
- Worst-case cold frame: drawn rows × 3 lines × `FILTER_CTX_SCAN_CAP`, only on lines over 8 KiB (`RENDER_LINE_CAP`, `doc.odin:21`).
- Nothing touches the search worker.
- If X7 measures a hitch, the next lever is having the worker record each match's context line starts in its one pass (about 6 ints per match). It is deliberately not done now: `find.odin`'s scan is shared with the block-read work.

## 7. Tests and sabotages

1. **`filterctxtest`.**
   - Reference oracle: a brute-force `filter_rows_reference(line_nos, N, total)`.
   - Property test over random line sets: `filter_row_at` for every ri, and `filter_row_of` at every line start and mid-line offset, both against the oracle.
   - Worked case: matches {1, 3, 10, 11, 30}, N = 3. Expected rows: lines 1–14, then a Gap hiding 15–26, then 27–30 plus tail lines.
   - Sabotages: `>` → `>=` in the gap test; no `L_{i+1} - 1` clip (duplicate lines).
2. **`filterseamtest`, extended with context on.**
   - The `Draw_Trace` rows (`ri`, `line_no`, `start`) equal `filter_row_at`.
   - `doc_pos_at` at each row's y lands on that row (a Gap gives the next row's start), and `filter_target_at().row` agrees.
   - No selection rect sits at a Gap's y.
   - Copying one row gives exactly its bytes; copying across a gap gives `a\n--\nb`.
   - Sabotages: `doc_selection_rects` without the Gap skip; `visible_next` reading bytes for a Gap (the next line is drawn twice).
3. **`filterctxkeytest`:** Down and Up cross a gap, Home/End, Shift+arrows across a gap. Sabotage: `filter_caret_row` → `ri ± 1` → the caret sticks at the gap.
4. **`filterctxgrowtest`.**
   - An append adds after-lines without a `filter_gen` bump, and the selection is kept.
   - A new match within the radius merges with no gap.
   - A held regex re-run gives rows equal to a fresh build.
   - The toggle and the top line survive a reload.
   - Sabotage: key the index on `filter_gen` only → pop-and-re-append leaves a row/line mismatch.
5. **Anchor test:** a row right-clicked at screen row 10 is still at screen row 10 after Show Context.
6. **`filterreturntest`, extended:** jump from a context row and return.
7. **`filterctxperf`** (printed, not gated): build time, cold and warm 60-row frames, memory, at 100k matches.

## 8. Tasks, in dependency order (after [FS] merges)

- **X1. Single writer and migrations.** `filter_lines_*` with a source guard: `filter_lines[` / `filter_line_nos[` appear in code only in the row model and the writers. Move `gutter_layout` and the reload carry. No visible change.
- **X2. The arithmetic row model.** `Filter_Ctx`, the walks and cache, the match-level `filter_row_of`. Test 1, driven by setting `Find.context` from the test.
- **X3. Consumers.** Gap and Unread rows in `visible_next` and `filter_line_rows`, the selection rects, copy `--`, the notice. Tests 2 and 3.
- **X4. The toggle.** Command, Alt+X, `Find.context`, the reload carry, anchoring, recheck, banner text. Test 5.
- **X5. Drawing.** Muted context rows with no lexing; the Gap label.
- **X6. Growth and return.** Tests 4 and 6.
- **X7. Performance probe and cap tuning.** Test 7.
- **X8. The context-menu row.** After Spec 1's C6.
- **HANDOFF entry.**

## 9. Owner decisions (my recommendation first)

1. **Model:** one global toggle at ±3 (recommended), or stepping radius 0/1/3/5, or per-row.
2. **Context look:** `Text_Muted` with no colouring (recommended), or full colours dimmed by alpha (unmeasured contrast).
3. **Copy across a gap:** emit `--` (recommended), or join silently.
4. **Chord:** Alt+X (recommended), or menu and palette only.

**Overlaps:**
- `doc.odin`'s row model, which Spec 1's `filter_target_at` consumes.
- `filter_cmd_class` and the command table: the new `Filter_Context_Toggle`.
- `find.odin`: [FS]'s fix round is editing the same writers now, and the block-read branch (T4–T9) also edits the absorb path.
- `doc_draw`'s lex block (`doc.odin:≈6740`), where [FT] changes `highlight_lexer_for(doc.path)` to read the file type.
- `tail.odin`'s reload carry.

### Critical files for implementation
- E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb\src\program\doc.odin
- E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb\src\program\find.odin
- E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb\src\program\tail.odin
- E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb\src\program\commands.odin
- E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb\src\program\test_modes.odin

---

**Citation legend (both specs).**
- **[FS]** is `feat/filter-selection`: worktree `E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb`, HEAD `7b514aa`, plus its uncommitted fix-round working tree. `git status` showed `commands/doc/find/links/main/palette.odin` modified. While I was reading, line numbers in `doc.odin`, `find.odin` and `commands.odin` moved between two greps. Proc names are the stable reference; `≈` marks lines from that live tree.
- **[FT]** is `feat/file-type`: worktree `…\agent-ac270dfd606f74e85`, HEAD `4093f91`.
- **[main]** is `E:\Code\Newtpad` at v0.96.0.
- Paths are under `src/program/` unless they say otherwise.

---

## Owner decisions (Wyatt, 2026-12-09)

- §9.1: one global switch at 3 lines each side. No step control, no per-row context.
- §9.2 to §9.4 stand as recommended (muted context rows, `--` on a copy across a gap, Alt+X).
