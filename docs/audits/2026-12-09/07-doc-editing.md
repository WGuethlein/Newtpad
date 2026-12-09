# 07 — doc-editing (document view, editing, gutter)

## Verdict

The line-number gutter's three reported symptoms all have specific causes in the code. (a) A guard
copied from the table view drops the whole gutter whenever the first visible line is line 0, and the
same mistake makes every number it does draw one too low. (c) The horizontal-scroll cover strip only
covers the left margin and not the gutter. (b) The shift itself is the design (box + gap is
reserved), but because of (a) the user sees the text move and no numbers arrive. A real seam test
would have caught all three. `gutterseamtest` never calls `doc_draw`, never reads a drawn number,
and pins `H_SCROLL = 0`. Outside the gutter: **Reflow/Unwrap crashes the process on any CRLF file
when nothing is selected**, and it writes bare LFs into CRLF files when something is. The wrap-aware
row stepper also drops the hanging indent, so wheel scrolling and Down-arrow in word-wrapped text
leave the drawn row grid. Undo grouping, column editing, clipboard normalisation on paste, and the
scrollbar math all look sound. Every listed headless mode is green, and that is part of the problem:
none of them exercises the states below.

All VERIFIED findings were confirmed by running code: scratch `odin test` probes compiled against
an unmodified copy of HEAD in `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\07-doc-editing\tree\`
(probe file `src\program\zz_audit_test.odin`, output in `..\run2.txt` and inline below). The gutter
probe renders `doc_draw` on a real offscreen D3D11 device and counts lit pixels.

## Known bug #1 (line-number gutter): root causes

**(a) The numbers are missing at the top and appear only after a scroll.** `doc.odin:5390`:

```odin
if ln, exact := doc_line_no_at(doc, start); exact && ln >= 1 {
    gut_line, gut_ok = ln, true
```

`doc_line_no_at` returns a **0-based** line number (its own comment at `doc.odin:2628`, the worker
at `doc.odin:2455`, and `li_truth` in test_modes all count "newlines strictly before"). When
`doc.top == 0` it returns `(0, true)`, so `ln >= 1` fails, `gut_ok` stays false, and **no row on the
screen gets a number**. Scroll down one line and `ln == 1`, so the gutter appears. Scroll back to the
top and it vanishes again. The guard was copied from `table_abs_rows` (`table.odin:925`). It is
correct there, because the header is line 0 and that procedure subtracts 1 (`out[i] = line - 1`).
The editing gutter copied the guard without the matching offset, so **every number it does draw is
one too low**: the second line of the file is labelled "1". Probe output:
`line_no_at(0) = 0 exact=true … seed condition at top = false; label drawn for 2nd line … = "1"`.
Pixels in the gutter box with top=0: **0**. With top on line 2: **1403**.

**(c) With horizontal scroll, the text draws over the numbers.** The gutter numbers are drawn inside
`doc_draw` *before* the row's text (`doc.odin:5431`). The text is then drawn from
`col_x(char_w, 0, rhs)` (`doc.odin:5547/5553`), which is `TEXT_MARGIN_X + GUTTER_W − H_SCROLL·cw`.
When panned, the first `H_SCROLL` cells land to the left of the text column, which is on top of the
gutter. The only thing that hides panned-off glyphs is render_frame's cover strip at
`main.odin:2463-2466`, and it is `TEXT_MARGIN_X` wide. That width predates the editing gutter and
never grew `+ GUTTER_W`. Probe: H_SCROLL=4. The gutter band's lit pixels are **5558** for a doc
with glyphs in columns 0..3 and **1403** for an identical doc with spaces there, so the text is
visible inside the gutter. Selection, find-match and link-underline quads have no left clip either
(`doc.odin:4734`, `main.odin:2407`), so they spill into the gutter the same way.

**(b) Turning line numbers on shifts the text.** By construction, `doc_update_gutter`
(`doc.odin:309`) reserves `gutter_box_w + 12px` (56px at 96 DPI) and `col_x` adds it, which is
§8's "44px + 12px gap". The shift is intended. What makes it read as a bug is (a): at the top of a
file the toggle moves the text 56px right and draws nothing in the space. With wrap on, it also
re-wraps (view_cols shrinks), and `doc.top` is not re-snapped to the new row grid (see 07-09). The
width itself is stable across scroll and indexing (`gutter_box_w` sizes from `doc_line_count`), so
nothing in the width computation is zero or stale at the first frame.

Two further causes of "the numbers aren't there", both VERIFIED (07-03): a new or empty tab never
gets numbers, and a document grown past 128 KB by editing loses them below that point.

**Why `gutterseamtest` stays green** (`test_modes.odin:40669-40775`). It checks
`col_x`↔`col_at_x` round trips, width formulas and the setting gate. It never calls `doc_draw`, so
it cannot see `gut_ok`/`gut_line`. It never asserts what number is printed or where. It sets
`H_SCROLL = 0` at the top and never changes it. It is a unit test of the width producer standing
in for a seam test.

**Minimal fix.**
1. `doc.odin:5390`: drop `&& ln >= 1` and seed `gut_line = ln + 1`.
2. Move the number pass out of `doc_draw` into a pass after the cover strip, using the same
   `visible_begin/visible_next` walk, and widen the strip at `main.odin:2465` to
   `TEXT_MARGIN_X + GUTTER_W`.
3. Publish a checkpoint at offset 0 for empty content (07-03).

**The seam test that fails today.** Render `doc_draw` plus the cover strip offscreen. Use
`gfx_init_offscreen` + `gfx_readback_bgra`, which already exist. Then assert:
- with `top = 0`, the gutter box `[TEXT_MARGIN_X, TEXT_MARGIN_X + box)` has lit pixels;
- the number drawn beside byte 0 is "1";
- with `H_SCROLL = 4`, the gutter band is pixel-identical between a doc with glyphs in columns 0..3
  and the same doc with spaces there.

All three fail on HEAD (the probe above is that test).

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 07-01 | HIGH | VERIFIED | Gutter refuses the whole screen when line 0 is visible, and labels every other line one too low (known bug 1a) |
| 07-02 | HIGH | VERIFIED | H-scroll cover strip is margin-wide, not margin+gutter: panned text draws over the numbers (known bug 1c) |
| 07-03 | HIGH | VERIFIED | Gutter is blank forever on a new/empty tab, and below 128 KB of edit-grown text in a small doc |
| 07-04 | CRITICAL | VERIFIED | Reflow/Unwrap with no selection panics (`make` with len −1) on any CRLF file; traps in release too |
| 07-05 | HIGH | VERIFIED | Reflow/Unwrap on a CRLF file inserts bare LF terminators (mixed endings written silently) |
| 07-06 | HIGH | VERIFIED | `eff_next_row` ignores the hanging indent: wheel scroll and Down-arrow leave the drawn wrap grid (Shape B) |
| 07-07 | MEDIUM | VERIFIED | `doc_set_line_ending` re-indexes the unconverted original: line count wrong (4 vs 14), gutter blank afterwards |
| 07-08 | MEDIUM | VERIFIED | Wrapped line longer than `WRAP_START_CAP`: `eff_row_start` walks from a synthetic start, so the caret's row is misidentified (Shape A) |
| 07-09 | LOW | SUSPECTED | `doc.top` is not re-snapped to the row grid when `view_cols` changes (gutter toggle, resize, zoom) |
| 07-10 | MEDIUM | SUSPECTED | Copy/Cut read the whole selection uncapped on the main thread with no fault check; Cut on a faulted mapping puts zeros on the clipboard and deletes the text |

None of these is in HANDOFF §5.

## Details

### 07-01 HIGH VERIFIED: gutter numbering seed (`doc.odin:5390-5392`)
Mechanism and evidence are above. Trigger: Settings ▸ Line numbers on, any file, view at the top,
and no numbers appear. Scroll down one line and the numbers appear, all one lower than the true
line. Fix: `exact` only, `gut_line = ln + 1`. Test: the offscreen seam test above, plus "label for
the row at byte 0 is `1`".

### 07-02 HIGH VERIFIED: panned text over the gutter (`main.odin:2463-2466`, `doc.odin:5431/5547`)
Trigger: line numbers on, wrap off, a line wider than the window, scroll right. The glyphs of the
scrolled-off columns overlay the numbers. Fix: strip width `TEXT_MARGIN_X + GUTTER_W`, with the
numbers drawn after it. Test: the pixel-identity assertion above.

### 07-03 HIGH VERIFIED: gutter refusals that never end
- **Empty or new document.** `index_worker` (`doc.odin:2440`) writes checkpoints only inside
  `for i < len(c)`, so empty content publishes `ckpt_n = 0`. `ckpt_adopt` then sets `ckpt_doc`, and
  `doc_line_no_at` returns `false` at `doc.odin:2689` for every offset, forever. Probe: a new doc
  with three typed lines gives `line_no_at(0|6|11) exact=false (ckpt_n=0 ckpt_doc=true lines=3)`.
  Every untitled tab therefore has a reserved, empty gutter.
- **A small doc grown by editing.** `ckpt_repair` moves entries and deletes them but never inserts
  new ones. A file under 64 KB has one checkpoint, so after a paste or typing past
  `CKPT_SCAN_CAP` (128 KB) every row below that refuses (`doc.odin:2730`). Probe: 14 bytes plus a
  310 KB paste refuses from byte 131 088 onward. The comment at `doc.odin:1650` promises a refusal
  that is "narrow instead of total". For a small document it is total.

Fix: publish entry 0 before the loop. Re-index on idle once a repaired gap exceeds the cap. Test:
`doc_new`, type three lines, `doc_line_no_at(d, 0) == (0, true)`.

### 07-04 CRITICAL VERIFIED: Reflow/Unwrap crash on CRLF (`reflow.odin:221-226`)
`hi` is `line_span_cap`'s `content_end`, which for a CRLF line is the offset of the `\r`. The
paragraph-growing loop sets `ns := hi + 1` ("past the terminator"), but that is the `\n`, which is
still inside a 2-byte terminator. `line_span_cap(ns)` then finds `nl = ns` and sees `\r` at
`nl-1`, so it returns `ns − 1`. `make([]u8, nl - ns)` is then `make(-1)`.
`runtime.make_slice_error_loc` traps unconditionally (`base/runtime/error_checks.odin:342`; it is
not gated on bounds checking), so the release build dies as well.

Trigger: a CRLF file (the Windows default), the caret on any line that has a following line, and
no selection. Then Edit ▸ Unwrap Selected Lines or Reflow Paragraph. Probe:
`reflow.odin(226:12) Invalid slice length for make: -1`, then Illegal_Instruction. The same probe
on LF is fine.

`reflowtest` uses `NL :: "\n"` for every fixture (`test_modes.odin:37026`), which is why it never
saw this. Unsaved edits since the last session backup are lost (the extent depends on slice 08's
backup cadence). Fix: advance by the terminator length that `line_span_cap` returns
(`ns := hi + term_len`), and do the same in the backward loop. Test: the reflowtest cases re-run
with `NL :: "\r\n"`.

### 07-05 HIGH VERIFIED: reflow writes bare LF into CRLF files (`reflow.odin:111, 163, 263, 275`)
`reflow_trim` strips `\r`, and the join, flush and copy-through paths append `'\n'` only. Probe:
a CRLF paragraph pair, reflowed with a selection at 40 cols, produces **3 CRLF and 4 bare LF**
terminators while `doc.eol` still says CRLF. Paste normalises through `convert_line_endings`
(`commands.odin:1674`); reflow does not. Fix: emit `doc.eol`'s terminator, or run the output
through `convert_line_endings` before `doc_replace_range`. Test: the same CRLF fixture asserts zero
bare LFs.

### 07-06 HIGH VERIFIED: wrap stepping ignores the hanging indent (`doc.odin:926-929`)
`eff_next_row` calls `next_visual_row(doc, t, p, cols)` without the `line_start` that `eff_wrap_at`
just returned. `wrap_row_end` therefore breaks a continuation row at the full `cols`, while
`visible_next` (the draw) breaks it at `cols − indent`. `WRAP_INDENT_EXTRA = 2` applies to every
line, so this hits plain unindented prose too. Callers affected:
- `doc_scroll` (wheel and page): `doc.top` lands on bytes that are not drawn row starts.
- `doc_cursor_down`: the caret lands in the wrong column, or skips a row.
- `doc_ensure_cursor_visible`'s walk.

Probes:
- Indented paragraph: 119 of 136 rows disagree, and 10 of 20 single-notch scrolls land off-grid.
  Down from row-start 52 lands at 87 inside row 64, not at 64.
- Unindented paragraph at 40 cols: Down from column 0 misses the next row's start 3 times in 10.

`vnavtest` only checks the first and last rows. Fix: `if wrap, ls := eff_wrap_at(...); wrap {return next_visual_row(doc, t, p, cols, ls)}`.
Test: walk `visible_next` from top=0 and assert `eff_next_row(starts[k]) == starts[k+1]` for every k.

### 07-07 MEDIUM VERIFIED: line-ending conversion breaks the line index (`doc.odin:3424-3426`)
After `pt_edit_replace(0, length, converted)`, the index is restarted on `doc.original` (the file as
it was opened) with `nl_delta = 0`. `doc_line_count` therefore reports the original's count. Probe:
open a 3-line file, add 10 lines, Encoding ▸ CRLF. The count is **4**, while the real count is 14.
Undo gives 14, and redo gives 4 again. This feeds the gutter width, the status bar and go-to-line.
`edit_floor` is now 0, so `doc_line_no_at` refuses everywhere and the gutter goes blank until
reopen (deliberate per the comment at `doc.odin:2337`, but the count is not).

The 2026-08-04 audit's 02 HIGH ("`doc_set_line_ending` collects the whole buffer uncapped") is
**still open**: `pt_collect` is at `doc.odin:3394`. Fix: index the converted buffer, or set
`nl_delta` to the converted count minus the original count. Test: the probe above.

### 07-08 MEDIUM VERIFIED: long wrapped line, synthetic line start (`doc.odin:738-740, 934-943`)
Under global wrap, `eff_wrap_at` returns `(true, s)` even when `pt_line_start_cap` reports
`exact = false`, and `s` is then an offset `WRAP_START_CAP` back rather than the real line start.
`eff_row_start` walks the row grid from there. Probe: an 18.9 KB line at 80 cols, drawn row 165
starts at 12272, and `eff_row_start(12273)` returns **12256**. The caret's row and Up/Down/Home are
then computed on a grid the screen does not show. Shape A: a capped scan answers confidently. Fix:
on `!exact`, step rows from a grid-consistent anchor, for example `doc.top` when the caret is on
screen, or refuse. Test: the probe asserts `eff_row_start(starts[k]+1) == starts[k]`.

### 07-09 LOW SUSPECTED: no re-snap of `doc.top` on a wrap-width change
Nothing re-aligns `doc.top` when `view_cols` changes: the gutter toggle, a resize, zoom, or a
split drag. A former row start becomes a mid-row byte, and the screen is laid out from it, so
scrolling up then down yields different breaks. To confirm, set top to row k, change view_cols,
and compare against the grid drawn from 0.

### 07-10 MEDIUM SUSPECTED: uncapped Copy/Cut (`doc.odin:3681-3689`, `commands.odin:1631-1666`)
`doc_selected_text` reads the whole selection with no cap (Ctrl+A, Ctrl+C on a multi-GB mapped
file is a main-thread multi-GB copy plus the UTF-16 conversion) and ignores `pt_faulted`. Cut on a
mapping that faults mid-read puts zero bytes on the clipboard and then deletes the real text. To
confirm, run `faulttest`-style truncation with a selection, then Cut.

## Cross-slice note (for 09)
Known bug #7 (no copy from the filter view): `find_filter_click` (`find.odin:1991-1999`) turns every
press into "jump to line and leave the filter", so no drag-selection can start. `render_frame` also
skips selection rects while filtering (`main.odin:2371`). The editor's Copy path itself is fine.

## Headless modes run (debug exe from HEAD, isolated session dir): all green
`gutterseamtest`, `vnavtest`, `wraptest`, `wraplongtest`, `wrapindenttest`, `hscrolltest`,
`selalltest`, `blocktest`, `reflowtest`, `metricstest`, `scrollgrabtest`, and `<file> edittest`,
`seltest` and `keytest` on a small CRLF/tab fixture. Their outputs are in the scratch dir
(`out_*.txt`). Every one passes on HEAD with findings 07-01 to 07-08 present.

## Not covered
- The process exit path and backup loss after the 07-04 trap (slice 08/13).
- Column-edit undo atomicity beyond what `blocktest` pins.
- Combining, surrogate and emoji clusters at the caret.
- Undo memory growth under `UNDO_MAX`.
- The cells-vs-bytes cap mismatch between `doc_max_hscroll` (`VISIBLE_COLS` cells) and the
  2048-*byte* `line_buf` for multibyte lines. Plausible Shape A, not probed.
- One earlier probe (a 32 KB wrapped line walked row by row through
  `eff_row_start/eff_prev_row/eff_next_row` for every row) ran past a 500 s timeout. It is
  unexplained. It may be O(rows²) probe cost in a debug build rather than a product hang, and is
  not reported as a finding.
