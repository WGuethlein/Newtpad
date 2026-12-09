# Audit 2026-12-09 — slice 04: code quality (structure and maintainability)

Read-only audit of HEAD 47bd825 (v0.91.0). Not a bug hunt; bugs found in passing are recorded briefly.
Evidence tags: VERIFIED = ran or traced end to end. SUSPECTED = plausible from reading; the confirming test is named.

## Verdict

The code is far more disciplined than its size suggests. Layering is clean (no upward import; no Win32 or COM
type above `platform`; only 8 procs in 1,418 are unreferenced). Nearly every cap carries a "can the caller
tell" flag, the command table really is the single source, error handling on file and COM calls is thorough,
and the layout rule is honoured on almost every widget. The structural debt is concentrated in four places:

1. **Test code is the largest thing in the repo.** `test_modes.odin` is 41,137 lines, 52% of the `program`
   package, and `test_mode_dispatch` is one 32,864-line proc. It ships in every debug build and forces an
   8 MB stack flag onto the release exe.
2. **Three god procs plus a god file.** `main` is 1,615 lines, `command_dispatch` 1,107, `render_frame` 658.
   `doc.odin` is 5,586 lines and `Document` has 99 fields.
3. **The frame is built twice by hand.** The main loop and `render_frame` each re-derive the same layout state.
   Several hit-tests read state the draw wrote.
4. **One real runtime leak:** the watcher thread's temp allocator is never freed (04-01).

Two pieces of documentation are stale in ways that mislead (CLAUDE.md, section 12). Release tooling has two
stale-exe hazards (section 11).

Size, for scale: product Odin is 51,925 lines (base 6,672; platform 6,835; program 38,107; ui 303; renderer 8),
not the "~11k" CLAUDE.md states. Add 41k lines of `test_modes.odin` and about 5k of `*_test.odin`.

## Known-bug root causes in this slice

None of Wyatt's seven live-use bugs is primarily a structure bug. Two structural facts bear on them:

- **Bug 1 (gutter).** `GUTTER_W`, `TOP_INSET`, `H_SCROLL`, `CHROME_TOP`, `CONTENT_TOP`, `TEXT_MARGIN_X` and
  `SCROLLBAR_W` are mutable package globals (doc.odin:91-241). They are written by `doc_update_gutter`,
  `doc_update_top_inset` and `doc_update_hscroll`, called from two places that must agree by hand
  (main.odin:463-512 and 2268-2293). `col_x`, `col_at_x`, `doc_view_cols` and every `*_rects` proc read them
  as implicit parameters. A layout answer therefore depends on which update ran last, which is the right
  shape for "enabling it shifts the text" and "only after scrolling". I did not trace the symptom; that is
  slice 07. The slice-07 agent should start at `doc_update_gutter` (doc.odin:295) and at the draw's `row == 0`
  seeding of `gut_ok` (doc.odin:5382-5395), which is gated on `doc_line_no_at` returning `exact`.
- **Feature "right-click in the filter view" and "full context menu".** The menu system is already a single
  layout (`menu_dropdown_rect`, 6 callers) with `menu.ctx_col` as a payload slot, so a context menu is cheap.
  The blocker is that menu scroll state (`menu.rows`) is draw-written (04-04).

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 04-01 | MEDIUM | VERIFIED (measured) | `watch_worker` never frees its temp allocator; leaks ~2*(len+1) bytes per watched file per second, for the life of the process |
| 04-02 | MEDIUM | VERIFIED | `test_mode_dispatch` is one 32,864-line proc in a 41k-line file; its 8 MB stack flag also ships in the release exe |
| 04-03 | MEDIUM | VERIFIED | 14 product procs exceed 200 lines; `main` 1,615, `command_dispatch` 1,107, `render_frame` 658 |
| 04-04 | MEDIUM | VERIFIED | Hit-test state is written by the draw (menu.rows, history.top/rows, settings_top, table_cols); the per-frame layout prelude is duplicated in two places |
| 04-05 | MEDIUM | VERIFIED | `build\newtpad.exe` is shared by debug and release; `install.ps1 -SkipBuild` and `build-installer.ps1 -SkipBuild` ship whatever is there (right now a 7.09 MB debug console exe) |
| 04-06 | LOW | SUSPECTED | `release.ps1` ignores `git push` exit codes then runs `gh release create`; no test gate anywhere before a release |
| 04-07 | LOW | VERIFIED | Second-instance and drag-drop hand-off silently drops paths over 1,024 bytes and the 17th file onward, and WM_COPYDATA still returns 1 |
| 04-08 | LOW | VERIFIED | History panel, settings page and font page have no `*_layout()`; draw and hit-test each compute their own coordinates |
| 04-09 | LOW | SUSPECTED | Table header hover (unclipped) and header click (clipped to `table_right`) disagree in the scrollbar lane |
| 04-10 | LOW | VERIFIED | CLAUDE.md is untracked (`.gitignore:18`) while claiming to be checked in, and three of its statements are stale |
| 04-11 | LOW | VERIFIED | `md_inline`'s `allocator` parameter is ignored by its inner `flush` (latent temp-in-heap); only default callers today |
| 04-12 | LOW | SUSPECTED | `quads_draw` is called once per link underline (a Map+Draw each); quads past `MAX_QUADS` are dropped and only counted in a debug trace |
| 04-13 | NIT | VERIFIED | `-vet` yields 21 real diagnostics; `-strict-style` fails on two bare scope blocks and stops checking |

## Section-by-section

### 1. Layer boundaries

- `base` imports only `core:*`. VERIFIED by grep of every import line. No `src:` import at all.
- `platform` imports `base` (4 files) and `core:`/`vendor:`. It never imports `ui` or `program`.
- `ui` imports only `core:unicode/utf8` (and `core:testing` in its test). Pure arithmetic, as CLAUDE.md says.
- `program` imports `plat`, `base`, `ui`. No `core:sys/windows` or `vendor:directx` in `program`, `ui` or `base`
  (`grep -l`, empty). No upward import anywhere.
- Types crossing the seam from `platform` into `program` are engine types, not Win32: `plat.Text` 309 uses,
  `plat.Quad` 132, `plat.Window` 99, `plat.Text_Span` 93, `plat.Gfx` 43.
- **Renderer extraction sizing.** `src/renderer/renderer.odin` is 8 lines. The work lives in
  `platform/quads.odin` (304), `text.odin` (1,717), `shape.odin` (697), `dwrite.odin` (180) and `gfx.odin` (385).
  The extraction is 3.3k lines moved plus about 700 reference sites in `program`, mostly renames:
  `plat.quads_draw` 89 call sites, `plat.text_*` 194, `plat.shape_*` 11, `plat.gfx_*` 7.
  `text.odin` is the hard part: it interleaves D3D resource creation (`gfx`) with DirectWrite (`dwrite`).
  The natural cut is `renderer` = quads + text + shape + atlas, importing `platform` for `Gfx` and the DWrite
  factory. Estimate: 2 to 3 days, no behaviour change.
- The vertex-shader NDC transform is copy-pasted between `quads.odin:90` and `text.odin:459` (HLSL strings),
  worth fixing when the renderer is extracted.

### 2. Size

All procs over 200 lines in product code (script: top-level `name :: proc` to the next column-0 `}`;
`test_modes.odin` excluded):

| Lines | Proc | Where |
|---|---|---|
| 1615 | `main` | main.odin:114 |
| 1107 | `command_dispatch` | commands.odin:1420 |
| 658 | `render_frame` | main.odin:2261 |
| 542 | `md_layout_build` | markdown.odin:3545 |
| 506 | `table_draw` | table.odin:3878 |
| 481 | `md_selftest` | markdown.odin:29 |
| 359 | `wnd_proc` | window.odin:692 |
| 277 | `doc_draw` | doc.odin:5310 |
| 265 | `md_block_draw` | markdown.odin:6210 |
| 250 | `status_bar_layout` | doc.odin:1170 |
| 248 | `lex_c` | lex_c.odin:526 |
| 232 | `css_format` | css_format.odin:32 |
| 227 | `shape_spans` | shape.odin:230 |
| 227 | `lex_markdown` | lex_markdown.odin:219 |

Plus `test_mode_dispatch`, 8265 to 41129 of test_modes.odin = 32,864 lines (04-02).

Natural seams:
- `main` is setup (to about line 400), the per-frame update, input routing, and shutdown. The input phase
  contains `press_route`, `md_split_click_*` and similar, which have already been peeled off. Next peels:
  "app init", "events to commands", "per-frame update", "autosave and shutdown".
- `command_dispatch` is a flat `switch` over 134 ids. Its length is not a defect. A split by `Ctx` (Editor,
  Find, Palette, Menu, Settings, History, Font) into `dispatch_editor`, `dispatch_find` and so on is mechanical.
- `render_frame` has clear passes: preview, grid, editor, scrollbars, find bar, status bar, overlays.
- `table_draw`, `md_layout_build` and `md_block_draw` are the three big pass-structured draws.

**God structs.**
- `Document` (doc.odin:1832-2169) has 99 top-level fields over 337 lines. Writers are mostly local: only 10
  fields are assigned from 3 or more files and 23 from 2 or more. The two broad ones are `cursor` and `anchor`
  (8 files each: block, commands, doc, find, links, main, reflow, session) and `top` (6 files). These are the
  fields to put behind setters first, since every selection bug routes through them.
- `App` has 22 fields. Healthy.
- `doc.odin` itself is a 5,586-line grab bag: document model, undo, sort, gutter, scrollbars geometry, status
  bar layout, line index, save. Seams: `undo.odin`, `status_bar.odin`, `line_index.odin`, `gutter.odin`, `save.odin`.

### 3. One layout per widget

| Widget | Producer | Draw | Hit | Hover / cursor | Verdict |
|---|---|---|---|---|---|
| Tabs | `tabs_layout` (ui_tabs.odin:197) | yes | yes | yes | OK (7 callers, all in-file) |
| Menu bar titles | `menu_title_rect` (menu.odin:1345) | yes | yes | yes | OK |
| Menu dropdown | `menu_dropdown_rect` (menu.odin:1646) | yes | yes | yes | OK for geometry; `menu.rows` is draw-written (04-04) |
| Palette | `palette_layout` (palette.odin:303) | yes | yes | yes | OK |
| Find bar row | `find_controls` (find.odin:301) via `ui.pack` | yes | `find_control_at` | yes | OK; the input box width and the controls' `avail` repeat one formula (find.odin:282, 335) |
| Replace buttons | `find_actions` (find.odin:401) | yes | `find_action_at` | yes | OK, and refuses at the producer when read-only |
| Status bar | `status_bar_layout` (doc.odin:1170) | yes | `status_cell_at` | yes | OK; 250 lines but one producer |
| Vertical scrollbar | `vscrollbar_geo` / `md_vscrollbar_geo` (main.odin:2109, 2225) | yes | `g_vbar_*` latch | yes | Deliberate: draw-latched, one frame stale (comment at main.odin:2150). Violates "no scroll resolution in draw" in letter, not in effect |
| Horizontal scrollbar | `hscrollbar_geo` (main.odin:1865) | yes | yes (main.odin:830) | yes | OK |
| Gutter | `GUTTER_W` global, `gutter_box_w` | yes | via `col_at_x` | n/a | One number, but a mutable global (see known bugs) |
| Table grid and header | `table_cols_layout` (table.odin:2749), `table_header_layout` (3390) | yes | `table_header_at`, `table_edge_at`, `table_cell_at` | yes | Mostly OK; see 04-09 |
| Table filter dropdown | the menu system, `menu.ctx_col` | yes | yes | yes | OK |
| Split divider | `md_divider_rect` (doc.odin:406) | yes | main.odin:804, 1250 | yes | OK |
| Preview pane | `md_pane_box` (13 callers) | yes | yes | yes | OK |
| Links | `links_layout` (links.odin:636) | yes | `links_hit` | yes | OK; the draw, hover and Ctrl+click read the same list |
| Match, selection, bookmark, current-line rects | four near-identical `*_rects` procs over `visible_begin` | yes | n/a | n/a | OK, but duplicated (section 5) |
| History panel | none | `history_draw` | `history_row_at` | `history_hover_update` | **No producer** (04-08) |
| Settings page | none (`rowh := sx(46)` is a local in `settings_draw`) | yes | keyboard only | n/a | No mouse input, so nothing diverges today. Any mouse support makes the draw the second producer |
| Font page | none | yes | keyboard only | n/a | Same |

### 4. Events and state rule

Draw procs that write state, found by scanning `*draw*`, `*layout*` and `*_geo` procs for assignments to
`doc.`, `app.` and package globals:

- `history_draw` writes `app.history.top` and `app.history.rows` (history.odin:100-105). `history_row_at` reads
  them. This is literally scroll resolution inside the draw.
- `menu_draw_dropdown` writes `app.menu.rows` (menu.odin:1518). The hit-test and drag code read it (1537, 1621).
- `settings_draw` writes `app.settings_top` (settings.odin:892).
- `table_draw` writes `doc.table_cols` (table.odin:3889). main.odin:1810 patches around the first frame
  ("table_draw sets this, but not before frame 1").
- `render_frame` re-runs `menu_bar_apply`, `doc_update_top_inset`, `doc_update_gutter`, the `doc.view_cols`
  assignment and `doc_update_hscroll`. The main loop runs the same five at main.odin:458-512. The reason is
  legitimate (a WM_SIZE repaint bypasses the loop), but it is two hand-synchronised producers; comments at
  main.odin:2272-2289 record the bug where they disagreed. `rows` computed at main.odin:2274 is unused (vet).
  A single `frame_prepare(rc)` called by both would remove the duplication.
- `g_vbar_editor` / `g_vbar_preview` are written by the draw and read by the next frame's press test. Deliberate and documented.

Input acted on during draw: none found. The draw procs consume cursor positions
(`plat.window_cursor_client`) but do not mutate anything but the state above.

### 5. Duplication (top 10, verified by reading both sides)

1. Frame-prelude layout updates: main.odin:458-512 and 2268-2293 (above).
2. `visible_begin`/`visible_next` rect producers: `doc_selection_rects` doc.odin:4716, `find_match_rects`
   find.odin:1749, `block_selection_rects` block.odin:759, `doc_bookmark_rects` doc.odin:4805,
   `doc_current_line_rect` doc.odin:4765, and `links_layout` links.odin:636. The iterator is shared (10 callers); the per-row walk around it is not.
3. `lex_c_resync_valid` (lex_c.odin:869), `lex_shell_resync_valid` (lex_shell.odin:403), and the yaml and
   markdown siblings: the same token-vs-candidate check, with the same `n == len(toks)` bail-out.
4. `*_reload_if_active` with a nested `norm :: proc` path normaliser repeated verbatim: keymap.odin:523-534,
   rules.odin:471-480, theme.odin:922-934.
5. The mmap-to-private copy: doc.odin:2498 (fault recovery) and doc.odin:3446 (unmap before save).
6. `encode_from_utf8` and `decode` UTF-16 and CP1252 loops, encoding.odin:348-366 and 393-413.
7. Block column editors: the `starts`/`block_step_lines` collector at block.odin:1039-1050 and 1151-1162
   (`block_cut`/`block_apply`).
8. Markdown run-to-span drafting for table cells and for paragraphs: markdown.odin:3857-3880 and 3957-3989.
9. Open and Save dialogs: file.odin:501-512 and 530-540 (`OPENFILENAMEW` setup).
10. Quad and text vertex shaders (quads.odin:90, text.odin:459).

### 6. Memory

- **Temp allocator on a worker thread: finding 04-01.** `watch_worker` (watch.odin:~140) calls `plat.file_stamp`
  per watched file per second. `file_stamp` calls `wide_path`, which allocates the wide string on
  `context.temp_allocator` (path.odin:185-189). The only `free_all(context.temp_allocator)` is the main loop's
  (main.odin:1714) and one in `fontscan.odin:137`. A worker thread has its own temp arena that nothing frees.
  Measured with a scratch program reproducing the call (scratch dir `04-code-quality\leak\leak.odin`):
  200,000 `file_stamp` calls on a 26-character path grew `total_used` from 54 to 10,800,000 bytes (exactly 54 B
  per call = 2 * (26 + 1)), capacity 4 MB to 12 MB. Rate at a typical path (about 60 chars): about 122 B per
  stat. A daily driver with 6 tabs open leaks about 63 MB/day, 20 tabs about 210 MB/day, and memory is only
  returned at exit. Fix direction: `defer free_all(context.temp_allocator)` around each loop iteration of
  `watch_worker`, or give `file_stamp` a stack buffer. Test that fails with the bug: run the watcher for N ticks
  and assert the worker's `runtime.Default_Temp_Allocator.arena.total_used` stays under a bound. The other
  workers (index, search, lex index, update, font scan) are one-shot threads whose thread-local temp arenas
  are destroyed at thread exit.
- **Temp results stored in structs that outlive the frame:** none found. I grepped for field assignments from
  `tprintf` / `temp_allocator` / `wide_path` across `program`; the one hit is a local (markdown.odin:4077).
  The patterns that do cross frames clone properly (`app_note` clones, `link_cache.anchor` clones,
  `Md_Layout.store` is one owned clone, "so nothing here points at the temp arena").
- `md_inline`'s `flush` closure clones runs onto `context.temp_allocator` regardless of the proc's `allocator`
  parameter (markdown.odin:2075). All callers use the default today, so it is latent (04-11).
- **`doc_close` pairing** (doc.odin:2363): I diffed every heap-owning field of `Document` against the frees.
  All covered, including `md_layout` via `md_layout_reset`, filter and sort via `table_*_free`, snapshots, and
  `owned_orig`/`path_owned`. The fixed-size `md_table`/`md_para` caches are POD. Clean. A note: headers are
  zeroed after free for some arrays only (bookmarks, lex_idx), a consistency nit.
- **Arenas not in CLAUDE.md's Memory row:** the row records the resize arena. I found `mem.dynamic_arena`
  used in find.odin:1118 and 1449 (per-search scratch and per-run sub-arena), freed on the same path. Small and
  local, but not mentioned in the row, which says "build arenas only if a measurement asks"; worth a one-line amendment.

### 7. Error handling

Good overall. Save goes through `atomic_write_begin/commit` with a `Write_Error` that is surfaced
(doc.odin:2537-2575). Session and settings writes use `file_write_atomic` and return `bool`. Device loss is
handled (gfx.odin:69-75, 290, 373). Ignored results that remain, all low value:
- `plat.dir_create` unchecked at session.odin:227, 228, 308, 316, 362, theme.odin:541, diag.odin:54, 56.
  If the store directory cannot be created, the subsequent atomic write reports it.
- `plat.file_delete` unchecked at session.odin:162, 333, 335 and ui_tabs.odin:694 (backup cleanup; a leftover
  file only wastes space).
- `os.remove` / `os.rename` for log rotation (diag.odin:84-85), `os.write_entire_file` in perf.odin:80 (`_ =`).
- `quads_draw` and `text_submit_instances` skip a failed `Map` but still issue the Draw, so a failed upload
  would redraw the previous contents. NIT; the failure has never been observed.

### 8. Caps (complete list from the grep of `*_CAP`/`*_MAX`/`MAX_*`/`*_BUDGET`/`*_LIMIT`)

"Tell?" = whether the caller or the user can tell the cap was hit. The Shape-A seed is every row with "No".

| Constant | File:line | Value | At the cap | Tell? |
|---|---|---|---|---|
| `MAX_MATCHES` | find.odin:23 | 100,000 | scan stops, `truncated` set (find.odin:855) | Yes: count shows "N / M+"; Replace All returns `complete` |
| `SEARCH_SYNC_MAX` | find.odin:35 | 256 KB | above it, worker + `SEARCH_FIRST_PAINT`; not a limit | n/a |
| `FIND_CTL_MAX` | find.odin:246 | 7 | fixed array, equals controls | n/a |
| `FIND_PASTE_CAP` | find.odin:513 | 1,024 | first line, truncated | Partly: the field is visible |
| `RENDER_LINE_CAP` | doc.odin:21 | 8,192 B | a longer logical line is shown as several capped rows | Yes: `exact` flags on `pt_line_*_cap` |
| `WRAP_START_CAP` | doc.odin:648 | = RENDER_LINE_CAP | `exact=false`, no wrap | Yes |
| `WRAP_COL_CAP` | doc.odin:333 | 100 | "not applied" (dead constant) | n/a |
| `CKPT_SCAN_CAP` | doc.odin:1654 | 2*stride | `doc_line_no_at` refuses | Yes: `exact=false` |
| `STATUS_LINE_CAP` | doc.odin:4355 | 4 MiB | line number 0 = "cannot state" | Yes (status drops the cell) |
| `SEL_LINE_CAP` | doc.odin:4384 | 256 KiB | selection line count 0 | Yes |
| `STATUS_COL_CAP` | doc.odin:4417 | 1 MiB | column not stated | Yes |
| `SELECT_ALL_TRIM_CAP` | doc.odin:4564 | 1 MiB | uses `exact` | Yes |
| `MOVE_LINE_BUDGET` | doc.odin:3813 | 2 MiB | move-line refuses | Yes (refuses) |
| `BOOKMARK_LINE_CAP` | doc.odin:3103 | 2 MiB | bookmark toggle refuses | Yes (commands.odin:1785 note) |
| `SORT_MAX_BYTES` / `SORT_MAX_LINES` | doc.odin:3998 / 4003 | 16 MiB / 1M | `.Too_Big`, `[SORT REFUSED]` note | Yes |
| `FORMAT_MAX` | doc.odin:502 | 256 MiB | refuses with note | Yes |
| `REOPEN_TRANSCODE_MAX_BYTES` | commands.odin:700 | 64 MiB | refuses | Not traced |
| `UNDO_MAX` | doc.odin:1773 | 200 | oldest snapshot evicted | **No** (silent; documented in comments only) |
| `BLOCK_ROW_CAP` / `BLOCK_LINE_STEP_CAP` | block.odin:42, 57 | 8,192 / 1 MiB | `truncated`, refuse | Yes |
| `BLOCK_EDIT_MAX_LINES` | block.odin:902 | 300 | refuses | Yes (return false) |
| `LINK_SCAN_CAP` | links.odin:82 | 4,096 | links past it on a huge line are not detected | **No** (silent by design) |
| `LINK_RESOLVE_BUDGET` | links.odin:481 | 256 / generation | resolves over several frames | n/a |
| `HL_MAX_ROW_TOKENS` | highlight.odin:530 | 512 | later rows of a dense line are uncoloured; state stays correct | **No** (HANDOFF §5, REGISTERED) |
| `HL_MERGE_MAX_PRODUCERS` | highlight.odin:544 | 3 | fixed array | n/a |
| `RULES_MAX` / `RULES_PATTERN_MAX` | rules.odin:65, 71 | 64 / 64 B | excess ignored with `log_warn` and in the seeded header | Partly (log only) |
| `RULES_MAX_ROW_SPANS` / `_PROBES` | rules.odin:83, 115 | 256 / 4,096 | row colouring stops | **No** |
| `LEX_RESYNC_MAX_CANDIDATES` / `_VALIDATE_BYTES` | lex_index.odin:292, 302 | 256 / 64 KiB | resync gives up, falls back | Internal |
| `TABLE_SORT_MAX` | table.odin:1081 | 100,000 | "too large to sort" in the summary; filter refuses | Yes |
| `TABLE_SORT_KEYS_MAX` | table.odin:1133 | 2 | 3rd key replaces | Not traced |
| `TABLE_COL_MAX` | table.odin:63 | 40 cells | longer fields truncate | Yes (visibly clipped) |
| `TABLE_COL_DRAG_MAX` | table.odin:2819 | 500 | clamp | n/a |
| `MD_TABLE_BUDGET`, `_MAX_COLS`, `_MAX_CELLS`, `_MAX_ROWS` | markdown.odin:542, 543, 591, 612 | 1 MiB / 32 / 40 / 1,024 | `oversize` flag, fixed columns | Yes (flag; HANDOFF §5 history) |
| `MD_PARA_BUDGET`, `_MAX_LINES` | markdown.odin:640, 641 | 256 KiB / 4,096 | paragraph bounded | Yes (flag) |
| `MD_COPY_MAX` | markdown.odin:5211 | 4 MiB | copy returns `"", false` | Yes (commands.odin:1610 note) |
| `MD_FM_MAX_LINES`, `MD_BLANK_RUN_MAX`, `MD_MAX_EMPTY_BLOCKS` | markdown.odin:2320, 3128, 3144 | 64 each | front-matter / blank-run handling | Not traced |
| `MAX_QUADS` | quads.odin:36 | 4,096 | extra quads dropped, counted in `g_draw.quad_clamped` | **No** to the user; debug trace only (04-12) |
| `MAX_TEXT_INSTANCES` | text.odin:43 | 4,096 | extra glyphs dropped, `g_draw.text_clamped` | **No** to the user |
| `ATLAS_MAX`, `MAX_FACES` | text.odin:42, 44 | 4,096 px / 8 | atlas recycles once per frame, `atlas_full` shown in the status bar; `add_face` returns false | Yes |
| `TAB_WIDTH_MAX` | text.odin:973 | 16 | clamp | n/a |
| `OPEN_PATH_MAX`, `OPEN_QUEUE` | window.odin:134, 133 | 1,024 B / 16 | path dropped, queue overflow dropped, WM_COPYDATA returns 1 | **No** (04-07) |
| `DPI_MAX` | window.odin:98 | 960 | clamp | n/a |
| `DIR_PATH_MAX_PLAIN` | path.odin:69 | 248 | switches to `\\?\` form | n/a |
| `MAX_SESSION_TABS` | session.odin:40 | 64 | tabs beyond the 64th are not persisted (loops at session.odin:334, 367, 457) | **No**: not traced to a user message |
| `SESSION_BOOKMARKS_MAX` | session.odin:48 | 256 | extra bookmarks not restored | **No** |
| `BACKUP_MAX` | session.odin:58 | 128 MiB | dirty buffer past it is not backed up | Handled specially (ui_tabs.odin:625 comment: close prompts) |
| `WATCH_MAX` | watch.odin:43 | 64 | active doc published first, rest in slot order | **No** for tabs 65+ |
| `PERF_MAX` | perf.odin:19 | 128 | diagnostic marks | n/a |
| `LOG_LINE_MAX`, `LOG_FILE_MAX` | log.odin:25, diag.odin:26 | 240 B / 2 MiB | line truncates; file rolls | Yes (rolled to `.old`) |
| `UPDATE_MAX_BYTES`, `UPDATE_TAG_MAX` | update.odin:40, 66 | 256 KiB / 64 | response refused | Not traced |
| `PALETTE_MAX_ROWS`, `MENU_MAX_ROWS` | palette.odin:264, menu.odin:55 | 12 | list scrolls | Yes |
| `FONT_SIZE_MAX`, `SPLIT_MAX`, `REFLOW_COL_MAX`, `REFLOW_MAX_BYTES` | settings.odin:21, 27, reflow.odin:20, 34 | 72 / 0.85 / 200 / 16 MiB | clamp / refuse | Yes for reflow (refuses) |
| `*_MAX_DEPTH` | css_format 18, json_format 36, xml_format 32, lex_c 191, lex_yaml 185 | 128/256/256/255/254 | formatter refuses or lexer stops nesting | Formatters report; lexers silent |
| `LX_ENTITY_SCAN_CAP` | lex_xml.odin:73 | 32 | entity not recognised | **No** |
| `ADD_CHUNK_MAX` | piecetable.odin:35 | 1 MiB | chunk growth ceiling, not a limit | n/a |
| `STATUS_CELL_MAX`, `STATUS_LEFT_MAX`, `STATUS_RIGHT_MAX` | doc.odin:1082-1089 | 8 / 3 / 5 | fixed arrays | n/a |

Not tied to a name but worth the list: the `[256]Token` and `[512]Token` stack buffers in the lexer resync
validators and `hl` rows return "cannot say" on a full buffer (conservative, correct). `MAX_SESSION_TABS` and
`SESSION_BOOKMARKS_MAX` are the two session caps I did not see surfaced to the user; slice 08 should confirm.

### 9. Commands table

`command_table := [Command_Id]Command` (commands.odin:224) is total over a `u8` enum of 134 ids, so a missing
row is a compile error; headroom is 121 more ids before the enum must widen. `command_dispatch` is the single
behaviour switch (all 134 ids have a `case`), and the key path goes through `default_bindings` (only one raw
`ev.key ==` test remained in main.odin and commands.odin combined). Script result:
- 90 ids have a default binding, 72 appear in a menu row, 4 are reachable from neither: `Block_Extend_Up`,
  `Block_Extend_Down`, `Find_Step_Next`, `Find_Step_Prev` (palette-only; the find bar buttons dispatch the
  step commands). No id is entirely unreachable.
- **Weakness:** `command_in_palette` (palette.odin:113) is a hand-maintained deny-list inside the same enum as
  user commands. Navigation verbs (`Menu_*`, `Settings_*`, `Font_*`, `History_*`, `Palette_*`, `Find_Backspace`...)
  share the enum with real commands, so a new internal verb defaults to appearing in the palette. A `visibility`
  field on `Command` would remove the deny-list. A second deny-list, `command_needs_menu_target`, exists for the
  table-sort rows. Menu labels come from `Menu_Item.cmd` via the table; I did not find a second label table.

### 10. Dead code, TODO, line endings, vet

- **Dead code.** Of 1,418 procs in non-test files, 8 are referenced nowhere: `log_set_level`, `log_level`
  (log.odin), `draw_counts` (draw_trace.odin), `diag_open` (diag.odin), `visual_row_start`, `prev_visual_row`
  (doc.odin), `find_scanned` (find.odin), `font_family_for` (settings.odin). 37 more are referenced only by
  test code (`*_for_test` helpers, `seh_selftest`, `gfx_destroy`: there is no product teardown of the device).
  `WRAP_COL_CAP` is a self-described dead constant (doc.odin:333).
- **TODO/FIXME/HACK/XXX:** none in product code. The only matches are the literal word TODO in the seeded
  `rules.txt` text (rules.odin:266, 534-559) and 2 in `test_modes.odin`.
- **Line endings.** All 92 `.odin` and `.c` files, `build.bat`, the `.ps1` files and the two top docs are CRLF
  in the working tree. The repo stores LF (`.gitattributes`: `* text=auto`, `*.bat eol=crlf`; `core.autocrlf=true`).
  Consistent; no mixed files.
- **`odin check src/program -collection:src=src -vet -strict-style`:** stops at two syntax errors, so it checks
  nothing else: `main.odin:2841` and `doc.odin:5285`, bare `{ ... }` scope blocks that violate the 1TBS rule.
- **`-vet` alone:** 36 diagnostics. 15 are false positives (test_modes.odin's imports look unused because
  `odin check` defaults `NEWTPAD_TESTS` to `ODIN_DEBUG`, i.e. off). 21 are real:
  unused import (settings.odin:13 `os`), unused variables (xml_format.odin:211 `name`, ui_tabs.odin:228 `pass`,
  menu.odin:1505 `cw`, main.odin:2274 `rows`, piecetable_test.odin:110 and 146 `i`), one `transmute` that should
  be `cast` (window.odin:372), and 14 shadowing warnings. Five of them are `ok` shadowing the declaration at
  main.odin:183 inside the 1,615-line `main` (lines 788, 1057, 1131, 1477, 1666; plus `c` 888, 1230; `over` 1311;
  `hovered` 2805). `build.bat` does not use `-vet`, which is how unused symbols accumulate.

### 11. Scripts

- **`build.bat`.** One `odin build`, exit code propagated. `release` selects `-o:speed -subsystem:windows
  -define:NEWTPAD_TESTS=false`. `build\guarded.obj` is cached by absence only (the file says to delete it by hand
  after editing `guarded_copy.c`; `guarded.obj` is dated 2026-07-29 and the source 2026-07-18, so it is current).
  `newtpad.res` has the timestamp check (`tools\res-stale.ps1`); the two caches are invalidated inconsistently.
  `/STACK:8388608` applies to every build, including the shipped exe (04-02).
- **04-05 stale exe.** `build\newtpad.exe` is the output of both debug and release. Right now it is the debug
  build: 7,086,080 bytes, console subsystem, dated Dec 9 17:30 (HANDOFF records release at about 1.4 MB).
  `install.ps1 -SkipBuild` copies it to `%LOCALAPPDATA%\Newtpad` and registers "Open with" without checking
  that it is a release build, and `build-installer.ps1 -SkipBuild` would wrap it into a setup.exe. Fix: build
  release to a different directory (`build\release\`), or have both scripts check
  `NEWTPAD_TESTS`-gated markers, e.g. PE subsystem == GUI and size. Test: run `install.ps1 -SkipBuild -WhatIf`
  after a debug build and expect refusal.
- **04-06 `release.ps1`.** It refuses a dirty tree and an existing tag, builds release, and verifies the exe's
  `FileVersion` equals `version.odin` (good; this catches the stale-`.res` case). But `git push origin $branch`
  and `git push origin $tag` are not checked (`$ErrorActionPreference = 'Stop'` does not trip on native exit
  codes in PS 5.1). If the push fails, `gh release create $tag` still runs and, with no remote tag, GitHub creates
  one from the default branch head, which may not be the commit that was built. SUSPECTED: confirm with
  `-DryRun` on a repo with a rejecting remote. No script runs any test or sweep before a release. There is no
  `.github` directory and no sweep runner script in the repo; the "sweep" in docs/development-loop.md is run by hand.
  The branch released need not be `main`.
- Other: `tools/gen-version-rh.ps1` generates the version resource from `version.odin` (single source, good).
  `text_exts.txt` is shared by `install.ps1`, `build-installer.ps1` and `#load`ed by `links.odin` (good; and
  note it also keys extension-based features, which is Wyatt's bug 6).
- Untracked clutter in the working tree: `test/`, `test1/`, `additional-transcripts/` (gitignored); `bench/data`
  is 1.2 GB (gitignored).

### 12. Docs health

- **CLAUDE.md is untracked.** `.gitignore:18` is `/CLAUDE.md` (and `/.claude/` at line 17), so the project's
  instruction file and its skills and agents exist only on this disk. The system prompt describes CLAUDE.md as
  "checked into the codebase". Either un-ignore it or stop describing it that way (04-10).
- **Where CLAUDE.md does not match the code (checked):**
  1. "~11k lines of Odin": 51,925 product lines.
  2. "Long paths ... Unimplemented ... not one `\\?\` in the tree": `platform/path.odin` implements
     `long_path_form` with a 248-char threshold, and `wide_path` routes every file call through it.
  3. "`Status_Cell` has not been moved onto [`ui`] yet": the status bar is `ui.Button`-based
     (`status_bar_layout`, `status_cell_at` uses `ui.button_hit`); only a comment still mentions `Status_Cell`.
  4. "Events queue to the frame arena": partly stale, as the file itself says, and 04-04 adds the draw-written state.
  Matches I did check: treap piece tree (priority-keyed merge), D3D11 flip-model, `[Command_Id]Command`, memory row.
- **HANDOFF.md: 9,438 lines, 117 `##` sections, 435 `###` sections.** The live material (what Newtpad is, current
  state, architecture, locked decisions) is lines 148-232. The next 387 lines are a "debt register" that mixes
  struck-through DONE entries with live ones. The remaining 8,800 lines are about 100 dated diary entries
  (`## 6b` to `## 6de`), several of 130 to 205 lines, out of numeric order (6j before 6h, "6cm-z"), each cited by
  section letter from code comments (261 `§6x` references).
  **Proposed restructure:**
  1. Keep `HANDOFF.md` at 300 to 400 lines: what it is, current state, architecture, locked decisions,
     roadmap, and a link list. Nothing dated.
  2. `docs/debt.md`: only open items, one paragraph each, with a link to the log entry that explains why.
     Move DONE and WITHDRAWN items out. Today the open items are buried in strikethrough history.
  3. `docs/log/YYYY-MM-DD-<slug>.md`, one file per old `## 6xx`, produced by a script that splits on `^## 6`
     and keeps the existing section id in the filename (`6w-syntax-highlighting.md`) so `§6w` references in
     comments still resolve with a one-line lookup table in `docs/log/README.md`.
  4. A rule in development-loop.md: a batch writes one log file and edits `debt.md`; it does not append to HANDOFF.
  5. Ship alongside a check in `modeguardtest`-style tooling: every `§6xx` cited in code exists as a log file.
  First step that can ship alone: the splitting script plus `docs/log/` (no content changes, fully reversible).

## Ranking: top 10 structural debts (future-bug risk x cost)

| # | Debt | Why it ranks | First step that can ship alone |
|---|---|---|---|
| 1 | Watcher-thread temp leak (04-01) | Certain, measurable, daily-driver; 10-minute fix | `defer free_all(context.temp_allocator)` per iteration in `watch_worker`, plus a test over `total_used` |
| 2 | Two hand-synchronised per-frame preludes and mutable layout globals (04-04) | The gutter-shift and wrap bugs come from here; each past fix is a comment that "must match the main loop" | `frame_prepare(rc)` called from both the loop and `render_frame`; no behaviour change |
| 3 | Stale exe in `build\` shared by debug and release (04-05) | Can ship a debug build to the daily driver or a customer | Output release to `build\release\`; `install.ps1` refuses otherwise |
| 4 | `test_mode_dispatch` 32,864-line proc (04-02) | Blocks `odin test`, forced the stack flag, makes any edit to tests a 41k-line compile unit | Convert to `[]Mode{name, proc}` in place; `modeguardtest` becomes a table check |
| 5 | `main` / `command_dispatch` / `render_frame` god procs (04-03) | Every UI change lands in them; 5 `ok` shadowings in `main` | Peel "events to commands" out of `main`; split `command_dispatch` by `Ctx` |
| 6 | Draw-written hit-test state, and layout-less pages (04-04, 04-08) | The draw/hit divergence shape is the repo's number one bug class | `history_layout` and `menu_rows_fitting` pure procs, called by both |
| 7 | No gate before release (04-06) | Every release is built from whatever branch is checked out, untested | `tools\sweep.ps1` that runs all headless modes with timeouts and exits non-zero; `release.ps1` calls it |
| 8 | `Document` (99 fields) and `doc.odin` (5.6k lines) | `cursor`/`anchor` written from 8 files; any selection invariant is unenforceable | Move undo, status bar and line index into their own files, then add `doc_set_selection` |
| 9 | HANDOFF.md 9.4k lines; CLAUDE.md untracked and stale | Decisions get re-derived and quoted secondhand (the CLAUDE.md note says this already happened) | The log-split script (section 12); commit CLAUDE.md |
| 10 | Renderer extraction and duplicated shader code | Planned work, 2 to 3 days, unlocks testing the text and quad layers | Move `quads.odin` first (304 lines, no DirectWrite dependency) |

## Finding details

### 04-01 MEDIUM VERIFIED: watcher thread leaks its temp allocator
- Where: `watch_worker` (watch.odin:~140-175) -> `plat.file_stamp` (file.odin:262) -> `wide_path` (path.odin:185).
- Mechanism: `wide_path` allocates the wide path on `context.temp_allocator`. On the main thread the frame loop
  frees it (main.odin:1714). `watch_worker` runs on its own thread with its own thread-local temp arena that
  nothing frees. It stats every watched path once per `WATCH_INTERVAL_MS` (1,000 ms), up to `WATCH_MAX` (64) paths.
- Trigger: leave Newtpad open with files open. Measured: 200,000 stats of a 26-char path = 10.8 MB retained,
  54 B per call. At 6 tabs and about 60-char paths, about 63 MB/day; at 20 tabs about 210 MB/day.
- Fix: free per iteration, or avoid temp allocation in `file_stamp`.
- Test that fails now: start `watcher_start`, publish 3 entries, wait 5 ticks, assert the worker's temp arena
  `total_used` is below a few KB. Reproduction harness: `...\newtpad-audit\04-code-quality\leak\leak.odin`.

### 04-02 MEDIUM VERIFIED: test harness structure
`test_modes.odin` is 41,137 lines; `test_mode_dispatch` spans 8,265 to 41,129. The file's own comments and
build.bat record two real `STATUS_STACK_OVERFLOW` crashes from nested test procs inside it, fixed by raising the
linker stack to 8 MB for every build, including release. Under `odin check` the file's imports are reported
unused (it only compiles `when NEWTPAD_TESTS`). Mode names are enforced by source-text scanning
(`modeguardtest`). Fix direction: a `Mode :: struct{name: string, run: proc() -> bool}` table with each mode a
top-level proc, so that the guard becomes a table property and the stack frame shrinks.

### 04-03 MEDIUM VERIFIED: god procs
See the table in section 2. The practical cost is shadowing: five `ok`, plus `c`, `over`, `hovered`, inside
`main`'s 1,615 lines, each a chance to read the wrong variable.

### 04-04 MEDIUM VERIFIED: draw-written state and duplicated frame prelude
See section 4. Test that fails with the bug present: call the hit-test (`history_row_at`, `menu_item_at`) on a
fresh `App` before any draw and compare with the result after one draw; they should be equal. Today the first
returns -1 because `rows` is 0.

### 04-05 / 04-06 scripts
See section 11.

### 04-07 LOW VERIFIED: hand-off drops silently
window.odin:715 accepts a WM_COPYDATA path only if `n <= OPEN_PATH_MAX` (1,024) and `open_count < OPEN_QUEUE`
(16), and returns 1 either way (line 722). WM_DROPFILES breaks at the 16th entry ("overflow is dropped, as
documented") and skips over-long paths. Trigger: select 20 files, drag them onto the window; 16 open, no
message. Fix direction: raise the queue or grow it, or report the dropped count via `app_note`. Test: drop 17
paths, assert 17 tabs or a visible note.

### 04-08 LOW VERIFIED: layout-less pages
`history_row_at` recomputes `x0 = width - HISTORY_W - SCROLLBAR_W` and `y = CONTENT_TOP + sx(28)` (history.odin:77-79),
the same expressions `history_draw` uses (lines 88, 106-107, 110). They agree today only because both were
typed from the same constants. This is the shape CLAUDE.md names. Test: compare the rects drawn with the
rects hit-tested at boundary heights (`rows` = 1, `rows` = `max_rows`).

### 04-09 LOW SUSPECTED: header hover vs click in the scroll lane
`render_frame` highlights the header with `table_header_hover_col` (unclipped: table.odin:2923), while a click
goes through `table_header_at`, which clips the body rect to `table_right` (table.odin:3412-3414). With the
last column extending past `table_right`, a pointer in the 14 px scrollbar lane over the header band lights a
header that does not respond. Confirm by hovering there with a wide CSV; the test is `table_header_hover_col`
at `mx >= table_right(width)` should return `ok = false`.

### 04-10 / 04-11 / 04-12 / 04-13
As in the table. 04-12: `render_frame`'s link underline loop (main.odin:2384-2405) calls `plat.quads_draw` with
a one-element slice per link, each doing `Map(WRITE_DISCARD)` and a draw call; a screen of a URL list is dozens
of draw calls where one would do. SUSPECTED perf only; `draw_trace` can measure it.

## What I did not cover

- I did not build, and did not run any headless mode, so every "VERIFIED" here is by reading or by the scratch
  leak program, not by a running Newtpad. The one measurement (04-01) compiled `platform` into a scratch exe
  outside the repo.
- Caps marked "Not traced" in section 8 were enumerated but not followed to the user-visible behaviour.
- I did not audit `base` lexers beyond their caps and the resync duplicates, the test suite's validity (slice 12),
  or any of Wyatt's seven bugs beyond the structural pointers above.
- Duplicate detection was a 4-line-window text match plus manual review of the top hits; semantic duplicates
  (the same logic with different names) were found only where I read both sides.
