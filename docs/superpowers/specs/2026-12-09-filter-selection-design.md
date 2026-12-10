# SPEC 2 — Selection and copy in the Ctrl+L filter view (known bug 7, filter half), built as a base for later features

## 0. What gets built

The filter view becomes **a read-only editor over a subset of lines**. Its geometry stays exactly where it is today: `visible_begin`/`visible_next` (`doc.odin:1011`, `:1566-1616`), `doc_pos_at` (`:4691-4712`) and `doc_selection_rects` (`:4716-4742`) already walk filter rows.

What is new:
- a **filter selection held as document byte offsets** (`doc.fsel`), separate from the document's own selection;
- a caret drawn by `doc_draw`'s existing caret code;
- a list-focus keyboard context;
- a copy that joins the visible lines;
- jump-and-return;
- a row model with reserved kinds (`Match`/`Context`/`Gap`);
- an eighth drag latch;
- `filter_target_at` for the future context menu.

A single click no longer leaves the view. Double-click or Enter jumps.

## 1. How the filter view works today

**State** (`doc.odin:2161-2168`): `filter`, `filter_lines` (sorted, deduped line starts), `filter_line_nos` (1-based, from the scan), `filter_top` (an index into `filter_lines`).
- They are filled in `find_merge` (`find.odin:716-722`) whether or not the filter is on.
- They are cleared in `search_reset` (`find.odin:618-620`), which also resets `filter_top = 0`.
- `doc_filtering` is `filter && len(filter_lines) > 0` (`doc.odin:1530-1532`). With nothing matched yet, the view shows the whole document.

**Rows.** In `visible_next`'s filter branch (`doc.odin:1569-1574`), row r is `filter_lines[filter_top + r]`, with `end = pt_line_end_cap(start, RENDER_LINE_CAP)`, never wrapped.
- The draw (`doc.odin:5379-5584`) resolves the lex state per row (`:5491-5495`). Its gutter number is `filter_line_nos[filter_top + row]` (`:5454-5467`).
- The gutter width comes from `doc_update_gutter` (`:298-302`).
- There is no H_SCROLL in the filter view: `doc_update_hscroll` `:259`, `doc_update_max_hscroll`/`doc_max_hscroll` `:4929,4956`, `hscroll_model` `main.odin:1890`.

**Press.** `main.odin:1278-1282`: any left press while `doc_filtering` calls `find_filter_click` (`find.odin:1991-2001`) through `doc_filter_line_at` (`doc.odin:1549-1564`, which refuses off-row y).
- That sets the caret to the line start, then `find_set_filter(doc,false)` (`find.odin:1970-1976`).
- It also zeroes `mouse_pressed` and `mouse_down`, so drag, double-click and triple-click never reach the editor press at `main.odin:1285-1312`. The view is gone before frame 2.

**Wheel.** `main.odin:1800-1803` clamps by `doc_filter_max_top` (`doc.odin:1526-1528`). The page keys are `Find_Filter_Page_*` (`commands.odin:531-532,2525-2528`).

**Keys.**
- `key_route` (`commands.odin:972-1058`) picks `.Find` whenever the find bar is active (`:1033-1034`).
- `resolve_key` (`:891-928`) falls back from `.Find` to `.Editor` only for Ctrl/Alt chords, and refuses writers through `find_fallback_writes_doc` (`:870-876`). Unmodified arrows therefore do nothing.
- Enter is `.Find_Confirm` → `find_next`/`find_prev` (`:2473-2496`). `find_select_current` (`find.odin:1517-1540`) moves the hidden document selection and finds `filter_top` with an uncapped `pt_line_start` and a linear scan (09-13).
- Typing goes to the query (`main.odin:501-502`).

**Ctrl+C / Ctrl+A.** Through the Editor fallback to `.Copy` (`commands.odin:1600-1640`, which copies `doc_selected_text`, i.e. the hidden document selection) and `.Select_All` (`:1575`, which selects the whole unfiltered file invisibly).

**Drawing.**
- `render_frame` skips find-match rects and selection rects under `doc.filter` (`main.odin:2540`), the current-line tint (`:2531`) and links (`:2564`). Ctrl+click links are gated off at `main.odin:1215`, `:1248`.
- **Latent leak, verified:** `doc_draw`'s caret block (`doc.odin:5557-5572`) draws `doc.cursor` if the hidden caret happens to lie on a visible filtered row.

**Leaving the view:**
- `find_set_filter(false)`: from Ctrl+L in Find context (`commands.odin:2518`) and from the click.
- `find_close`: sets `doc.filter=false` directly (`find.odin:219-223`).
- `.Find_Open`: also sets `doc.filter=false` directly (`commands.odin:1710`), bypassing `find_set_filter`'s block clear and jump spending.

**Return.** Ctrl+L comes back with `filter_top = 0` (`find.odin:1973`), so the place in the list is lost.

**Right press.** Read only by the table header and the preview (`main.odin:919`, `:945`), then cleared at `:965`.

## 2. The selection model

**Decision: document byte offsets, constrained to listed rows.** Not (row, column).

The reasons:
- Filtered rows are a strictly ascending subset of document lines. A range [lo, hi) in document space, read through the row set, is exactly "the visible filtered lines, partial first and last". `doc_selection_rects`' per-row test `lo <= end && hi > start` (`doc.odin:4726`) already draws that correctly, row by row, through the same iterator.
- Offsets survive the list growing: tail-follow and worker appends add rows after the end, and neither moves an existing offset.
- Offsets survive changing the radius N when context rows arrive. Row indices would renumber; offsets would not.
- Offsets are what jump-and-return, bookmarks, links and the future context menu all consume.

```odin
Filter_Sel :: struct {
	on:     bool,   // a filter caret exists
	focus:  bool,   // the LIST owns the keyboard, not the query field
	all:    bool,   // Ctrl+A: every listed row, resolved at use time (tracks growth)
	anchor: int,    // document byte offsets; each lies on a listed row
	caret:  int,
	gen:    u64,    // doc.filter_gen when written; a mismatch discards the selection
	drag, dragging: bool,         // the 8th Drag_Latches field + the drag-slop arm
	press_x, press_y: i32,
}
// Document gains: fsel: Filter_Sel, filter_gen: u64, filter_top_off: int, filter_return: Filter_Return
filter_list_owns  :: proc(doc: ^Document) -> bool // doc_filtering && find.active && !doc_read_only_view
filter_sel_live   :: proc(doc: ^Document) -> bool // fsel.on && fsel.gen == doc.filter_gen && filter_list_owns
filter_sel_range  :: proc(doc: ^Document) -> (lo, hi: int, ok: bool) // `all` → first row start .. max(int)
filter_sel_set    :: proc(doc: ^Document, off: int, extend: bool)  // the ONE writer; clears `all` and md_sel
filter_sel_clear  :: proc(doc: ^Document)
doc_view_sel_range :: proc(doc: ^Document) -> (lo, hi: int)        // filter range when filter_list_owns, else doc_sel_range
doc_view_caret     :: proc(doc: ^Document) -> (off: int, show: bool) // filter caret iff fsel.focus; doc.cursor outside filter
```

**Invalidation.**
- `search_reset` (`find.odin:586-621`) bumps `doc.filter_gen`. That covers a query change, any toggle change, and any edit-driven restart (Replace All, an Edit-menu undo). Each makes the selection stale and the selection is dropped lazily.
- This is a **contract with the parallel batch**: their append-extension path must **not** bump `filter_gen` and must not clear `filter_lines`. Then the selection survives growth.
- Recommended: discard on a query change rather than remap. The rows mean different things after a requery, and keeping a selection whose lines vanished would be guessing.

**Read-only.**
- While `filter_list_owns`, `command_dispatch` refuses `command_mutates_doc` commands; they can arrive from the Edit menu, which bypasses the Find fallback refusal.
- `Find_Replace_*` stays allowed: it is the bar's own action, and not in that set.
- Typing with list focus clears `fsel.focus` and goes to the query, exactly the existing `main.odin:501-502` path plus `filter_list_blur(doc)`.
- Backspace in list focus does the same through `.Find_Backspace`.

## 3. Caret, drawing, scrolling: one layout producer

- **Caret.** `doc_draw`'s caret block (`doc.odin:5559`) tests `doc_view_caret(doc)` instead of `doc.cursor`. That fixes the hidden-caret leak, and it gives the same 2px caret, the same `caret_on` blink phase (`Render_Ctx.caret_on`, `main.odin:1830`) and the same `col_x`/`rhs`/`ind_x` origin as the glyphs (§8 metrics). The filter caret is shown only with list focus.
- **Selection.** `doc_selection_rects` reads `doc_view_sel_range`. `main.odin:2540`'s `!doc.filter` gate becomes `!doc.filter || filter_list_owns(doc)`, so the selection draws in the filter view. Use `!doc_filtering` for the unfiltered fallback state, so a document selection shows there too.
- **Hit-test.** Press, drag and shift-click all use `doc_pos_at` unchanged. It already walks the filter rows, honours `H_SCROLL` and the hanging indent, and clamps below the last row to the last row's end, which is the editor's convention for a click on empty space.
- `doc_filter_line_at` stays for the gutter, row-only.
- **Horizontal scroll (09-09, non-wrap half).**
  - Remove the `doc.filter` exclusions at `doc.odin:259`, `:4929`, `:4956`, `:5054` and `main.odin:1890`.
  - The filter iterator is row-local, so `col_x`'s pan works.
  - `max_cells_seen` is measured over filtered rows by the same `visible_next` walk (`:4940-4946`).
  - `main.odin:693` (vertical scrollbar hidden under filter) stays as it is.
- **Visibility.** New `filter_ensure_caret_visible(doc, t, rows, drawn)`. It moves `filter_top` (and `filter_top_off` once F7 lands) so that the caret's row is within `[top, top + drawn)`, landing on the last fully visible row (the `doc_ensure_cursor_visible` contract, `doc.odin:5030-5040`). It pans `h_scroll` the same way as `:5054-5063`.
  - It is called from the update phase at `main.odin:1462`, which gains a filter branch keyed on `fsel.caret` changing. It never runs in the draw.
- **Gutter.** The number comes from the row model, `it.line_no` (§6), not `filter_top + row` (`doc.odin:5455`). Under wrap and context rows, row ≠ line index.
- **Wrap (F7, after the parallel batch).** When `doc_wraps(doc)`, each filtered line wraps through `wrap_row_end(d, t, start, view_cols, line_st)` with `line_st = row.line_start`.
  - The scroll position becomes `(filter_top, filter_top_off)`, where `filter_top_off` is the visual-row start within that line (0 meaning the line start), like `doc.top`'s mid-line rows.
  - New producers:

    ```odin
    filter_scroll    :: proc(doc: ^Document, t: ^plat.Text, delta, rows: int)
    filter_max_top   :: proc(doc: ^Document, t: ^plat.Text, rows: int) -> (ri, off: int) // replaces doc_filter_max_top(doc, rows)
    filter_prev_row  :: proc(doc: ^Document, t: ^plat.Text, vs: int) -> int
    filter_next_row  :: proc(doc: ^Document, t: ^plat.Text, vs: int) -> (int, bool)
    ```

  - `filter_prev_row`/`filter_next_row` step within a line through the `eff_*` steppers and across lines through the row model. Lines beyond `WRAP_START_CAP` stay capped rows, as in the editor.
  - Without wrap, everything stays line-granular.

## 4. Copy limits and honest failure

```odin
FILTER_COPY_MAX :: 32 * 1024 * 1024   // measure before moving it (a jsonperf-style probe)
Filter_Copy :: enum u8 {Ok, Empty, Too_Large, Unreadable}
filter_sel_text :: proc(doc: ^Document, limit := FILTER_COPY_MAX, allocator := context.allocator) -> (s: string, res: Filter_Copy, lines: int)
```

- The walk goes from `filter_row_of(lo)` to `filter_row_of(hi)`; with `all`, it goes over every listed row.
- For each Match or Context row:
  - The **real** line end comes from `pt_line_end_cap(ls, budget_left + 1)`, not the display row's 8 KiB cap. A line past `RENDER_LINE_CAP` is copied whole, which avoids a Shape A truncation.
  - The segment is `[max(lo, ls), min(hi, line_vis_end))`.
  - Rows are separated by **that line's own terminator bytes** (`\n` or `\r\n`). That is "the document's line ending" for LF and CRLF documents, and the honest answer for `.Mixed`.
  - There is no trailing terminator after the last row.
- Gap rows emit nothing (reserved).

**Failure handling:**
- Over the limit → `Too_Large`. The clipboard is untouched. `app_error("Could not copy: the selection is over 32 MB")`: refuse the whole copy, the MD_COPY_MAX precedent (`markdown.odin:5211`, `commands.odin:1611-1620`). A partial clipboard is the dangerous case §6db named.
- An empty range is a silent no-op (MD-03 precedent, `commands.odin:1605-1611`).
- A `clipboard_set_text` failure → `app_error`. Today's `.Copy` ignores the return value (`commands.odin:1638-1639`). 05-04's invalid UTF-8 makes this reachable.
- A copy that succeeded but is incomplete says so with `app_note`:
  - `[COPIED N LINES - the filter stopped at the match limit]` when `find.truncated`;
  - `[COPIED N LINES - the filter is still searching]` when `filter_searching(doc)` (`find.odin:1909`).
- 09-07 (the banner hides truncation, `find.odin:1924-1938`) gets its `+` in this task. The copy notice and the banner must tell the same story.

## 5. Jump and return

**Gesture.** Enter (list focus) and double-click both dispatch the **same command**, `.Filter_Jump`. Double-click goes through `doc = frame_command(.Filter_Jump, …)`; that is §6df's rule, and HANDOFF says the context menu must as well.
- The jump sets `doc.cursor = doc.anchor = fsel.caret` (the same byte, so the column is kept).
- It saves `Filter_Return`, then `find_set_filter(doc, false)`. The find bar stays open.
- The main loop's existing ensure-visible (`main.odin:1462`) brings the line on screen.

```odin
Filter_Return :: struct {
	valid:          bool,
	key:            u64,   // hash(query bytes, regex, case_sens, whole_word) at the jump
	top_line:       int,   // line start of the first visible row (shifted by edits)
	top_off:        int,   // F7: wrap sub-row start within it
	anchor, caret:  int,   // the selection (shifted by edits)
	all:            bool,
	gen:            u64,   // selection restored only if filter_gen still equals this
	pending:        bool,  // restore waiting for the list to contain top_line, or the search to finish
}
find_query_key      :: proc(doc: ^Document) -> u64
filter_jump         :: proc(doc: ^Document) -> bool                       // .Filter_Jump's body
filter_return_shift :: proc(doc: ^Document, at, n: int, text: []u8)      // in pt_edit_replace beside bookmarks_shift_replace (doc.odin:3067)
filter_return_apply :: proc(doc: ^Document)                              // from find_set_filter(on=true) and from find_merge while pending
```

**Return** is the chord the banner already advertises: Ctrl+L.
- In Find context this is `.Find_Toggle_Filter`. In Editor context, after Esc, it is `.Filter_Open`, which now sets the filter **before** `find_open` and goes through `find_set_filter`. That also fixes 09-10 at `commands.odin:1714-1724`.
- `find_set_filter(true)` restores from `filter_return` when `key` matches. The top line is found by `filter_row_of` (binary search). If that line has not been published yet, the restore stays `pending` and `find_merge` retries.
- The selection is restored only if `gen` still matches. An edit in the full document bumps `gen`, which drops the selection but keeps the place.
- A different query gives today's fresh start at the top.
- `doc_reload` zeroes the struct (`doc^ = fresh`), consistent with how 09-04 currently treats all find state.

## 6. Row model reserved for inline context lines

```odin
Filter_Row_Kind :: enum u8 {Match, Context, Gap}    // this batch produces only .Match
Filter_Row :: struct {kind: Filter_Row_Kind, line_start, line_no, fi: int} // fi = owning match's filter_lines index
filter_row_count :: proc(doc: ^Document) -> int
filter_row_at    :: proc(doc: ^Document, ri: int) -> (r: Filter_Row, ok: bool)
filter_row_of    :: proc(doc: ^Document, off: int) -> (ri: int, ok: bool) // binary search; ok iff line_start(ri) <= off < line_start(ri+1)
// Visible_Iter (doc.odin:992-1009) gains: ri: int, kind: Filter_Row_Kind, line_no: int —
// set by visible_next for the row it just returned. The 7-value return is unchanged, so no other caller moves.
```

- `filter_top` becomes an index into rows (`ri`). Today `ri == fi`.
- Every consumer goes through these procs, not `filter_lines` directly:
  - `visible_next`'s filter branch, which advances `it.ri` on `line_end`;
  - the gutter number, from `it.line_no`;
  - the wheel and page clamps, `doc_filter_max_top`;
  - `find_select_current`'s scroll, which becomes a binary search and fixes 09-13;
  - copy, `filter_target_at`, `filter_ensure_caret_visible`, `filter_return_apply`.

**Reserved semantics for later:**
- A Context row's `line_no` is derived: match ± k, exact because the lines are contiguous.
- A Gap row has zero bytes (`start = end = vis_end =` the next row's `line_start`). Consumers check `it.kind == .Gap` to skip selection and caret placement. The draw paints the dimmed `--` marker.
- A press on a gap row resolves to the next row.

Adding radius N later changes only `filter_row_*` and the draw's per-kind styling. Selection, hit-test and copy are untouched, because they work in offsets and walk rows.

## 7. Context-menu target (exposed now, consumed later)

```odin
Filter_Target :: struct {
	ok:             bool,
	row:            Filter_Row,   // kind, line start, real line number
	off:            int,          // doc_pos_at's byte under the pointer
	in_sel:         bool,         // inside the live filter selection
	sel_lo, sel_hi: int,
	link:           Link_Hit,
	has_link:       bool,
}
filter_target_at    :: proc(doc: ^Document, t: ^plat.Text, mx, my, px, char_w: f32, rows: int) -> Filter_Target
filter_target_caret :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, rows: int) -> Filter_Target // Menu key / Shift+F10
```

It is built from the same walk as the draw (`doc_pos_at`, `filter_row_of`, `links_hit(links_layout(...))`).

The future right-click reads `mouse_right_pressed` beside `main.odin:919`/`:945`, before the clear at `:965`. Per 02-competitors B1:
- a press inside the selection keeps it; a press outside places the caret;
- the menu is built by one `filter_menu_items(target)`;
- it dispatches through `frame_command`.

## 8. Interactions

- **Find in filter.** With the field focused, Enter still steps matches. In filter mode, `find_select_current` also writes `fsel` to the match span (focus unchanged) and scrolls through `filter_row_of`.
  - 09-15: draw `find_match_rects` in the filter view too. Replace its `doc.top` pre-skip (`find.odin:1760`) with a binary search for the first match at or after `filter_row_at(filter_top).line_start`.
- **Bookmarks.** `doc_bookmark_rects` already works on filter rows (`doc.odin:4802-4805`). The bookmark-toggle command gets a filter arm that acts on the caret's line. Bookmark *navigation* in the filter view is out of scope.
- **Links.** Remove the `!doc.filter` gates at `main.odin:1215`, `:1248`, `:2564`. `links_layout` walks the same rows, and the Ctrl+click block (`:1248`) already runs before the filter press block (`:1278`), so precedence is right. 09-14 (`LINK_SCAN_CAP` straddle) is inherited, not fixed.
- **Rules colouring** is unchanged. It is drawn per row by `doc_draw` (`:5536-5539`), over the selection rects, as in the editor.
- **Split and Preview.**
  - The filter view exists wherever the text pass draws: the plain view and Split's editor half.
  - In the grid and full Preview, `filter_list_owns` is false (`doc_read_only_view`), so the model is inert.
  - In Split, filter presses count only when `mx < ed_right`.
  - One live selection per window, extending Wyatt's 2026-08-02 rule: `filter_sel_set` calls `md_sel_clear`, and `frame_preview_select`'s `.Sel_Start` clears `fsel`.
- **`Drag_Latches`** (`main.odin:1984-1986`) gains `filter_sel`, built from `doc.fsel.drag` at `:1025`. It is needed because in Split a drag crossing the divider gets `route.ro = true` from `ro_surface_swallows(...in_preview_half...)` (`:2011-2014`), which zeroes the held button.
  - **The latch contract, both halves:**
    - `frame_filter_sel_settle(window, doc)` sits beside `frame_md_sel_settle` at `main.odin:469`: `if !mouse_down || mouse_pressed {fsel.drag = false}`;
    - `app_activate` drops it on the tab being left (`app.odin:245`);
    - the editor drag branch excludes it (`main.odin:1313`: add `&& !doc.fsel.drag`);
    - hscrolltest's enumeration (`test_modes.odin:28530-28558`) gains `{filter_sel = true}` and `#assert(size_of(Drag_Latches) == 8)`.

**Mouse wiring.** The press handling becomes pure plus action, following the `press_route` / `frame_preview_select` precedent:

```odin
Filter_Press :: enum u8 {None, Place, Extend, Drag, Jump}
filter_press_route  :: proc(owns, in_editor_pane: bool, my, rows_top: f32, pressed, down, shift, ctrl: bool, clicks: int, sel_drag: bool) -> Filter_Press
frame_filter_select :: proc(text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, char_w: f32, drawn: int, act: Filter_Press) -> (jump: bool)
```

It replaces `main.odin:1278-1282`:
- **Place:** `filter_sel_set(off, extend = false)`, `focus = true`, arm the drag (3px slop, the editor's `DRAG_SLOP`), keep `mouse_down`.
- **Extend:** shift-click.
- **Drag:** `filter_sel_set(off, true)` once the slop is exceeded.
- **Jump:** `clicks == 2`.
- It consumes `mouse_pressed` only.
- The loop then runs `if jump {doc = frame_command(.Filter_Jump, …)}`.
- Ctrl+press stays with links.
- A press on the find bar or banner is still swallowed at `main.odin:1160-1166`.

**Keyboard wiring.**
- `Ctx` (`commands.odin:19-27`) gains `.Filter_List`. `key_route`'s Find arm (`:1033`) picks it when `fsel.focus && filter_list_owns(doc)`.
- `resolve_key` for `.Filter_List` looks up, in order:
  1. its own rows: Enter → `.Filter_Jump`; Escape → `.Filter_Focus_Field`; Page_Up/Page_Down → `.Page_Up`/`.Page_Down`;
  2. then `.Find`;
  3. then `.Editor` for **all** modifiers, refusing `find_fallback_writes_doc`.
- That last step gives the arrows, Home/End, the word keys, Ctrl+Home/End, Ctrl+A and Ctrl+C. It also gives the user's `keys.txt` editor overlay for free, since the overlay binds `.Editor` only (`keymap.odin:14-19`).
- In `.Find` context, Down → `.Filter_Focus_List`, which does nothing unless filtering.
- New commands `Filter_Jump`, `Filter_Focus_List` and `Filter_Focus_Field` are excluded from `command_in_palette`, so the palette offers no targetless command (the U-04 lesson).
- One interception in `command_dispatch`, beside the read-only guard (`commands.odin:1449`):

  ```odin
  if filter_list_owns(doc) && filter_command(app, doc, cmd, ev, t, rows) {return}
  ```

  `filter_command`:
  - moves the filter caret for `Cursor_*`, `Word_*`, `Page_*` and document start/end when `fsel.focus` (with `ev.shift` extending); it swallows them otherwise, so the hidden document caret never moves;
  - handles `Select_All`, with `all = true`, in either focus;
  - handles `Copy` in either focus;
  - handles the bookmark toggle;
  - refuses `command_mutates_doc`.
- Movement procs:

  ```odin
  filter_caret_left/right/home/end/word_left/word_right/up/down/page :: proc(doc: ^Document, t: ^plat.Text, select: bool)
  ```

  These are written over `filter_row_of` plus the editor's own `line_cell_col`, `line_offset_at_cell`, `pt_row_vis_end` and the `eff_*` steppers, keeping the cell column across rows like `doc_cursor_up/down` (`doc.odin:4496-4523`). End lands on `vis_end`, never on the CR.

## 9. Tests and sabotages

**`filterseamtest`** (new, one-argument; drawn vs hit-tested).
- Fixture: 400 lines, a match every 3rd line, tabs, CRLF, one 3000-column match line, one line over `RENDER_LINE_CAP`.
- Configurations: wrap off; h_scroll 0 and 2500; wrap on (after F7); a narrow and a wide window; 125% and 150% scale.
- At boundary y values (the first row's top pixel, the partial last drawn row, 1px below it, the banner's bottom pixel), assert:
  - the row start `doc_draw`'s walk drew at y == `doc_pos_at`'s row == `filter_target_at(...).row.line_start` == `doc_filter_line_at`, or a refusal on the banner;
  - the drawn gutter number == `filter_row_at(ri).line_no` == the real line number from `doc_line_no_at`;
  - caret x from `doc_draw`'s `cx` (focus on) round-trips through `doc_pos_at` at that x to the same offset;
  - `doc_selection_rects` extents == `col_x` of lo/hi on their rows;
  - the doc caret placed on a visible filtered row is **not** drawn without list focus.

| Sabotage | Expected failure |
|---|---|
| gutter index `filter_top + row + 1` | gutter assertion |
| caret `rhs = 0` in the filter view | the h_scroll = 2500 case |
| `doc_selection_rects` reading `doc_sel_range` | rects on the hidden selection |
| the old `doc.cursor` caret test | the hidden caret is drawn |

**`filterseldragtest`** (new, multi-frame, in the style of `mdseldragtest`, `test_modes.odin:2258-2403`).
- One `Window`, driven frame after frame in the loop's order:
  1. `frame_filter_sel_settle`;
  2. the content gate;
  3. `frame_press_route` with `Drag_Latches{filter_sel = doc.fsel.drag}` and `frame_preview_select`;
  4. `filter_press_route`;
  5. `frame_filter_select`.
- Each frame starts from the previous frame's swallow. The pointer moves only while `mouse_down` is set (WM_MOUSEMOVE's rule).
- Cases:
  - A drag across 3 rows gives the expected [lo, hi), and the editor branch never receives the press.
  - In Split, a drag across the divider stays alive. Sabotage: drop `filter_sel` from `Drag_Latches` and the drag dies on the crossing frame.
  - A release above the content ends the latch, and the next press is handled correctly.
  - A tab switch mid-drag drops the latch.
  - A double-click returns `jump` and `doc.cursor == fsel.caret`.
- Source guard (comments stripped): `frame_filter_sel_settle(window, doc)` appears exactly once, ahead of the content gate and of `drags := Drag_Latches{`; that literal contains `doc.fsel.drag`; the jump appears as `doc = frame_command(.Filter_Jump`; and `find_filter_click` no longer appears in `main.odin`.

**hscrolltest:** the enumeration plus `#assert(...) == 8`. **pressroutetest:** the `filter_press_route` truth table.

**`filterkeytest`** (new; keyboard parity with the editor).
- **Identity filter:** a fixture where every line contains `x`, literal query `x` (avoids 09-01's regex bug). For each of Left, Right, Up, Down, Home, End, Word L/R, PageUp/Down and Ctrl+Home/End, with Shift both off and on, and wrap off (and on after F7): run the editor command on document A and the filter arm on document B from the same offset. Assert equal caret and anchor.
- **Sparse filter** (every 3rd line): Down from line i lands on line i+3 at the same cell column; Up clamps at the first row; End never lands on the CR.
  - Sabotage: implement filter Down with `doc_cursor_down`, and the sparse case lands on hidden lines.
- **Routing:**
  - list focus gives `ctx == .Filter_List`;
  - a typed character clears focus and extends the query;
  - Delete, Ctrl+Z, Ctrl+V and Edit-menu Paste leave the buffer byte-identical and the revision unchanged;
  - Down in the field focuses the list;
  - Esc returns to the field.

**`filtercopytest`** (new).
- Copies the partial first and last lines exactly.
- LF, CRLF and Mixed documents each produce their own terminators.
- Ctrl+A then Ctrl+C equals the join of all listed lines.
- A line over 8 KiB is copied whole. Sabotage: use the display row's `vis_end`, and the copy is truncated.
- Over the limit (the `limit` parameter is lowered for the test, like `format_too_large`): `Too_Large`, the clipboard untouched, `app_error` set.
- A truncated list produces a notice containing "match limit".
- An empty selection is a no-op with no error.
- A query change discards the selection, through `gen`.
- An append extension keeps it. This case is gated on the parallel batch's append path.
- `all` covers rows appended after Ctrl+A.

**`filterreturntest`** (new).
- Enter jumps, then an edit above the line, then Ctrl+L: the top line is restored, shifted by the edit; the selection is dropped because the edit bumped `gen`.
- With no edit, the selection is restored.
- A changed query starts at the top.
- A restore while still searching resolves once published. This needs a fixture larger than `SEARCH_SYNC_MAX` so the worker path runs; the "fixture below the threshold" trap is in development-loop §1.
- Esc, then Ctrl+L, restores through `.Filter_Open`.

**`findtest`:** its existing "a single click jumps" assertions must be **intentionally** rewritten: a single click places the caret, a double-click jumps. The rewrite must be reviewed as a behaviour change, not a test fix.

## 10. Tasks, in dependency order

- **F1. Row model and generation counter, with no visible change.**
  - `Filter_Row*` procs; `Visible_Iter.ri/kind/line_no`; `filter_gen` bumped in `search_reset`; the gutter number from the row (`doc.odin:5455`); `doc_filter_max_top` through `filter_row_count`; `find_select_current` by binary search (09-13).
  - Test: `filterseamtest`, wrap off.
- **F2. Filter selection state, drawing and h-scroll.**
  - `Filter_Sel`; `doc_view_sel_range` and `doc_view_caret` wired into `doc_selection_rects` and `doc_draw` (which also fixes the hidden-caret leak); the `main.odin:2540` gate; H_SCROLL in the filter view; `filter_ensure_caret_visible` with its `main.odin:1462` branch.
  - Tests: `filterseamtest` caret, selection and h_scroll cases.
- **F3. Mouse.** `filter_press_route`, `frame_filter_select`, `.Filter_Jump` through `frame_command`, the 8th latch with settle and activate-drop and the editor-branch exclusion, the Split pane gate, md_sel/fsel mutual exclusion. Tests: `filterseldragtest`, `hscrolltest`, `pressroutetest`, `findtest` rewrite.
- **F4. Keyboard.** `Ctx.Filter_List`, the focus commands, `resolve_key` order, the `filter_command` interception, the movement procs, the read-only refusal, the typing-blurs rule. Tests: `filterkeytest`, `keytest`.
- **F5. Copy.** `filter_sel_text`, the notices, the clipboard-failure error, the 09-07 banner `+`. Test: `filtercopytest`.
- **F6. Jump and return.** `Filter_Return`, `filter_return_shift` in `pt_edit_replace`, the restore in `find_set_filter` and `.Filter_Open` (fixing 09-10 too), pending restore in `find_merge`. Test: `filterreturntest`.
- **F7. Wrap in the filter view.** Must come **after `fix/known-bugs-2` merges.** `filter_top_off`, `filter_scroll`, `filter_max_top`, the row steppers; every `doc_filter_max_top` caller migrated (`main.odin:1803`, `commands.odin:2526-2528`, `find.odin:1535`, and their tail pin). Tests: the wrap cases in `filterseamtest` and `filterkeytest`.
- **F8. Context target, links and match highlight.** `filter_target_at`/`filter_target_caret`, the link gates removed, `find_match_rects` in the filter view. Tests: the target-vs-drawn seam; a link drawn-vs-clickable seam in filter rows.
- **Close-out:** HANDOFF entry; §7 mode list gains the four new modes.

## 11. Overlaps

**With the parallel batch `fix/known-bugs-2`** (gutter, reflow, tail-follow):
- `search_reset` / `find_merge` (`find.odin:586-724`): F1 adds `filter_gen` here, and they add append-resume. The contract is in §2: an append must not bump `gen` or clear `filter_lines`. Any new reset path must bump it.
- `doc_draw`'s gutter block (`doc.odin:5383-5467`): F1 changes the filter number source where they fix bug 1. Rebase F1 onto theirs.
- `doc_update_gutter` (`:295-310`) and `doc_update_hscroll` (`:258-260`). **F2 turns on H_SCROLL in the filter view, which is exactly bug 1(c)'s condition** ("with horizontal scroll, text draws over the numbers"). F2 must land after their fix, and `filterseamtest` must include a gutter-overdraw assertion.
- `doc_filter_max_top` / `filter_top` pin: their tail-follow pins to the maximum top. F7 changes that producer's signature; F7 is sequenced after them and migrates their call.
- `main.odin`: F3 edits `:469`, `:1025`, `:1278-1282`, `:1313`, `:1462`; F2 and F8 edit `:1215`, `:1248`, `:2540`, `:2564`. They edit the watcher and reload region. Different blocks, same file.
- 09-04 (reload drops find state): if they carry find state across `doc_reload`, decide whether `fsel` and `filter_return` ride along. Recommended: drop `fsel`, keep `filter_return`'s line anchor.

**With Spec 1:**
- Both add `Command_Id` rows (`commands.odin:29+`, `command_table :224+`, bindings `:426-532`). Land them in sequence.
- Both edit the `Document` struct and `test_modes.odin`.
- Both edit `doc_draw` (Spec 1 at `:5345`; Spec 2 at the caret `:5559` and the gutter `:5455`).
- Spec 1's lexer source change automatically drives the filter rows' colouring through `doc_lex_state_at` (`doc.odin:5495`).
- Spec 1's palette Pick mode and Spec 2's `Ctx` change are independent.

## 12. Risks and open decisions (recommendation first)

1. **Single click places the caret; double-click or Enter jumps.** Yes, as the owner stated. Wyatt's muscle memory changes, so name it in the release notes.
2. **No double-click word selection in the filter view.** Correct; same trade as the preview (`main.odin:2092-2094`). Keyboard word selection still works.
3. **Esc with list focus:** back to the field (§18-style "one level back"); a second Esc closes find. The alternative is Esc closing immediately, as today.
4. **Typing with list focus:** refocus the query and type into it. The alternative is ignoring keystrokes.
5. **Copy limit 32 MiB, refuse the whole copy rather than copy part of it.** Yes, then measure a 100k-line Ctrl+A copy and adjust.
6. **Ctrl+A tracks growth (`all`).** Yes.
7. **Wrap in the filter view (F7) in this batch.** Yes, as the last task, after the parallel merge. It can be cut without affecting F1-F6, but without it a wrap-on user cannot read long filtered lines, because `H_SCROLL` is 0 whenever `doc_wraps`.
8. **Return chord:** Ctrl+L. No new chord.
9. **Filter view is read-only; Replace All stays allowed.** Yes.
10. **Risk:** the frame loop is untestable live. Everything the loop decides is a pure route proc plus a frame proc, with source guards, and a live pass by Wyatt is still owed. The live driver (`docs/superpowers/specs/2026-12-09-live-driver-design.md`) would cover the drag.
11. **Risk:** context priority mistakes (`.Find` vs `.Filter_List`) send arrows to the hidden caret. `filterkeytest`'s "hidden caret never moves" assertion guards this.
12. **Risk:** 09-01. Regex filters are block-scoped today, so `ERROR.*` shows one row. The selection model is correct, but users will meet that bug in this view first. It is owed separately.

### Critical Files for Implementation (Spec 2)
- E:\Code\Newtpad\src\program\doc.odin
- E:\Code\Newtpad\src\program\main.odin
- E:\Code\Newtpad\src\program\find.odin
- E:\Code\Newtpad\src\program\commands.odin
- E:\Code\Newtpad\src\program\test_modes.odin

---

## Owner decisions (Wyatt, 2026-12-09)

- Full selection in the filter view. (Taken before this spec.)
- §12.1: a single click places the caret; double-click or Enter jumps; Ctrl+L returns. No double-click word selection in the filter view.
- §12.3 / §12.4: Esc goes one level back (list, then field, then close); typing with list focus refocuses the query and types into it.
- All other §12 items stand as recommended.
