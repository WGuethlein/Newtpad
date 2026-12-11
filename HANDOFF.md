# Newtpad — Handoff & State

Rewritten 2026-07-18 after a mid-project audit (devil's-advocate + code review). This is the
living state doc: what Newtpad is, what works now, how it's built, the debt we're carrying, and
the roadmap. Research corpus in [research/](research/); buffer benchmark in [bench/](bench/).

**The constitution (`CLAUDE.md`) is gitignored and exists only on Wyatt's disk.** That is a
deliberate choice, but it means the document defining the locked decisions, the hard engineering
rules and the git conventions has no backup, no history, and is invisible to a fresh clone — while
this file, which repeatedly defers to it, is committed. Losing it loses the *why* behind every
decision here. Worth revisiting: tracking it costs nothing and the reasons for keeping it out are
worth restating if they still hold.

**How work gets done here is written down: [docs/development-loop.md](docs/development-loop.md).**
Read it before starting a batch. It is the loop batches 1–4 (§6s–§6w) converged on — ask the
outcome-changing questions, spec, plan, a fresh subagent per task, a review after every task, a
whole-branch review at the end, sabotage every test, then HANDOFF entry → version bump → merge →
`install.ps1`. It also carries the two bug *shapes* this codebase keeps producing and the
operational traps that have each cost a session real time. Unlike `CLAUDE.md`, it is committed.

### Where things stand — read this first (2026-08-01)

**v0.37.0 is merged, tagged, released and installed.** Newtpad is Wyatt's daily Notepad replacement and
has been all along. Everything below `§6` is a dated log of how it got here; **§6bd is the newest**,
§6bc was earlier the same day, and §6ax–§6bb were the day before.

**v0.37.0 made the markdown preview use CommonMark's paragraph model.** It had been rendering **one
source line as one paragraph**, so every hard-wrapped document — HANDOFF.md, a README, a spec — read as
a wall of one-line paragraphs while the blank line that actually separates two of them contributed
nothing. That is the bug Wyatt reported twice. Consecutive prose lines now join and re-flow, hard breaks
survive, an unmarked line after a bullet or a `>` continues that block, and setext headings work. §6bd
has the entry; four things from it matter before touching anything nearby:

- **A joined paragraph starts ABOVE its own line**, and the fixed 24-line run-up could not find its
  start. That broke Split scroll sync — the preview drew from line 0 while the editor sat at line 100.
  **`md_block_start_at` is the fix and every byte-to-block resolver goes through it.** It also cured the
  front-matter run-up imprecision open since batch 17.
- **`md_para_run` is a byte-WINDOW memo** — it answers for bytes it has never seen, on the premise that
  `md_para_bounds` is entry-independent. That premise is heavily probed but not proved, and it is what
  an 8× speedup is bought with (a 2000-line paragraph went 13.4 → 1.6 ms/frame).
- **`md_classify` is still pure and must stay that way.** Both predecessor-dependent features — lazy
  continuation and setext — live in the bounds layer, as *extent* decisions rather than kind decisions.
- **`mdtest` silently went 0 → 20 failures mid-batch** because it printed `FAIL` and exited 0. Six modes
  had that; 60 of 86 still do (see §5).

**Two live passes are outstanding and both are Wyatt's** — this environment cannot inject GUI input, so
everything about how these two releases *look* is an inference from source:

| Checklist | Covers | Why it matters |
|---|---|---|
| [docs/live-pass-v0.37.0.md](docs/live-pass-v0.37.0.md) | the preview's paragraph model | it changed how **every** markdown document looks, and setext changes documents that already exist |
| [docs/live-pass-v0.36.0.md](docs/live-pass-v0.36.0.md) | multi-column sort | §1 is the data-loss seam — edit a moved row while sorted, save, verify elsewhere |

**Next batch is 20, Excel-style column filtering** — the other half of what Wyatt asked for on
2026-07-31. Two decisions are already taken (it refuses past `TABLE_SORT_MAX`; it is exclusive with
`Ctrl+L`), the header menu exists to hang a `Filter` row on, and `table_header_layout` is the one
producer of header geometry. See `requested-features.md` §1.

**Batch 19 shipped multi-column sort** — the table view sorts by up to two columns, first-selected-wins,
through a header menu (hover chevron or right-click), Ctrl+click, and the plain click that already
existed. **Column filtering is batch 20 and is not built.** §6bc has the full entry; four things from it
are worth knowing before touching anything nearby:

- **The key cap is 2, and it is a measurement, not a preference.** Three keys at the 100,000-row ceiling
  cost ~460 ms of release freeze against one key's ~258 ms. Changing it needs a fresh measurement *and* a
  decision about the summary row's wording.
- **`ctx_col` is valid only between a `menu_open_ctx` and the dispatch of the row it produced.** It
  deliberately survives `menu_close`; that is what makes a menu row picked on column N act on column N.
- **`menutest` and `settingstest` printed `FAIL` and exited 0** until this batch. **`menuseam` still
  exits 0 whatever it finds and always will** — it is a falsifier, so sweep it by diffing its printed
  line, never by exit code.
- **Eleven comments in one batch claimed evidence they did not have**, every one caught by review and
  none by a test. See §6bc — the pattern matters more than the instances.

**The three live queues are the entry point for new work, not this file:**

| File | Holds |
|---|---|
| [docs/reported-bugs.md](docs/reported-bugs.md) | bugs reported from daily use, not yet fixed |
| [docs/requested-features.md](docs/requested-features.md) | everything owed or asked for, with the decisions already taken |
| [docs/features.md](docs/features.md) | what already works — check here before believing "X is missing" |

They are **queues, not histories**: when an item ships it is deleted from them and recorded in a `§6`
entry here. If one of them and this file disagree about what is owed, the queue is newer.

**What shipped on 2026-07-31 (v0.33.0 → v0.35.0, six releases in a day):**

- **Batch 18 finished** — §10's table view is complete: row numbers, click-to-sort, numeric/date
  right-align, drag-to-resize and double-click-to-fit, malformed-row marking, a summary row. **The sort
  is view-only and never rewrites the file**, and editing a cell while sorted still writes to that
  cell's own line (§6ax).
- **A sparse line index** (§14's owed piece) — `doc_line_no_at(byte) -> (line_no, exact)`, bounded, with
  checkpoints repaired on every edit so row numbers survive editing *and* saving. Three table features
  were blocked on this and nobody had named it (§6ax).
- **Six live-use defects** across two passes (§6ay, §6az), including the grid's horizontal scroll, which
  was panning by *column index* while its scrollbar thumb was sized in *pixels*.
- **The window no longer flashes white on launch** — it was 196 ms of empty window in front of
  `gfx_init`, present since long before it was noticed (§6ba).
- **`Ctrl+A` no longer selects the trailing blank rows**, a deliberate divergence from VS Code, Notepad
  and Sublime (§6bb).
- **The exe finally has a version resource.** It shipped with empty `FileVersion`/`CompanyName`/
  `ProductName` for its entire life, which is one half of why a GitHub download tripped Defender.

**Verified by Wyatt on real pixels, 2026-07-31:** Ctrl+A, the launch change (focus is correct from the
shortcut and from Explorer), and the table view. Those live-pass items are closed; do not re-raise them.

**The one thing outstanding that needs a person, not code:** a **Defender false-positive submission**,
which needs Wyatt's account. VirusTotal on v0.33.0 returned **1 detection of ~40** — Microsoft
`Trojan:Win32/Wacatac.B!ml`, the `!ml` suffix being their own marker for a machine-learning verdict —
while every other ML engine on the panel returned clean. Nothing is vendored and the updater cannot
download or execute anything; both were verified. Details in `requested-features.md` §3.

**Where the roadmap stands.** §6aa is still the plan of record: the V1 feature list is done, the UI
overhaul and the `renderer`/`ui` extraction are V2, and a free public beta precedes the paid V1. Two
things still block a beta and both are Wyatt's: **code signing** (the pipeline is signing-*ready*;
never handle a certificate or its password) and a licence that grants a tester something.

**The `renderer`/`ui` extraction got measurably harder today and this is the moment to know it.**
`doc.odin` → `table.odin` went from **1 call site to 8**, all pointing upward under the planned
boundary; the sharpest is `pt_edit_replace` → `table_sort_shift`, the buffer-write primitive now calling
into a view module beside `ckpt_repair` and `bookmarks_shift_replace`. That was the right call — "hook
the one procedure nothing can avoid" is why the sort's lifetime is correct by construction rather than
by seven remembered call sites — but **design the observer list before extracting, not during** (§6ax).

**Two claims that were checked and found false, recorded so they are not re-derived:**

- `odin check src/program` **does** catch undeclared names and exit 1, so development-loop §5's
  per-commit bisectability sweep is not vacuous. A fixing agent reported the opposite (§6az).
- `WATCH_MAX` 32 → 64 was named as the likely cause of a startup/shutdown regression. Measured, the old
  value was *slower*, and **there was no regression at all** — five tagged builds timed identically
  (§6ba). Fixing that by inspection would have reverted a good change and left the symptom.

**The recurring failure this project has not solved.** Eleven consecutive batches have shipped draft
test code that **could not fail** — an assertion whose fixture never reaches the condition it names.
Today alone: `palettetest`, `hscrolltest` and `tablegridtest` each printed `FAIL` and exited **0**, and
several freshly written assertions were found vacuous by sabotage, including ones written minutes
earlier by the agent that then caught them. **Sabotage discipline (development-loop.md §3) is the only
thing that has ever caught these.** Do not skip it, and record the actual failure output — "I verified
it fails" without the output has been wrong more than once.

**Traps that cost real time today**, beyond those already in development-loop.md §6:

- `Set-Content -Encoding UTF8` adds a **BOM** and corrupted two source files. Use the Write/Edit tools.
- A sabotage that **fails to compile** is indistinguishable from a sabotage that breaks nothing — the
  stale exe runs and prints `0 failures`. Check the build's exit code before believing a green run.
- `build.bat` prints a harmless `'vswhere.exe' is not recognized` line. It is **not** a failure.

## 1. What Newtpad is

Wyatt's project: a **notepad replacement for Windows** — the text-editor analog of File Pilot
(filepilot.tech). Identity: **ultra-fast, ultra-small, fully handmade, shipped commercial
product.** Scope closer to Windows Notepad than Notepad++, with working plugins post-V1. Wyatt
directs the work. Standing rule: **ask the outcome-changing questions before substantial work;
never rubber-stamp.**

## 2. Current state — what works (30+ commits, one day)

A genuinely usable editor, built end-to-end:
- **Open** any file: copy small (<16 MB) into private memory, mmap large (instant, ~0 private
  memory, never-lock verified). Encoding detect/decode (UTF-8 / UTF-16 LE+BE via BOM). No-arg
  launch = empty scratch buffer.
- **View**: D3D11 + DXGI flip-model; DirectWrite→ClearType glyph atlas→instanced quads;
  byte-offset viewport that walks lines on demand (instant at any size); byte-proportional
  scrollbar; background thread counts total lines for the status bar.
- **Edit**: piece-tree buffer (treap) with insert/delete/undo/redo; caret; text input; arrows/
  Home/End/Page/word-nav (Ctrl+arrows, Ctrl+Backspace); selection (shift + mouse, double-click
  word, triple-click line); clipboard (Ctrl+C/X/V, Ctrl+A) via CF_UNICODETEXT.
- **Save**: Ctrl+S; native Save-As dialog for scratch/unnamed; re-encodes to the file's original
  encoding; atomic (temp + rename, never-lock); CRLF preserved.
- **Find/Replace**: Ctrl+F find, Ctrl+H replace, incremental highlight + next/prev (wrap),
  Ctrl+R regex (via `core:text/regex`), Ctrl+L filter-to-matching-lines.
- **Multilingual**: per-codepoint font fallback (Consolas + Microsoft YaHei CJK + Segoe UI
  Symbol + Segoe UI). Latin/Cyrillic/Greek/CJK/accents/symbols render.

**Note:** §2 describes the first day and is kept as a snapshot of it, not as current state. Much more
has shipped since — tabs, session restore, command palette, menu bar, settings, font selection, undo
history, zoom, word wrap, external-change detection, per-monitor DPI, single-instance, an installer,
multi-column sort, column filtering. **§6b onward is the accurate record; read the LAST `§6<letter>`
section for the most recent state** rather than a section named here, which is a pointer that goes
stale every batch and has done so repeatedly.

Verified: **229 `odin test` cases** in `src/base` (encoding, line-nav, piece tree, lossy-encoding
detection) plus the headless modes in `test_modes.odin` — see §7 for the list that a sweep must
cover, and read it rather than a shorter one carried in a batch plan: `hscrolltest` was dropped from
one such list and the seam it owns went unrun for two releases (§6bu). Wyatt daily-drives the editor,
which is now the main source of bugs, because this environment cannot inject GUI input.

## 3. Architecture as-built

Layers (dependency order): **base → platform → program**. (`renderer`/`ui` are empty stubs; the
planned `renderer (quads)` and `ui (immediate-mode)` split hasn't been extracted — their work
lives in `platform/{quads,text}.odin` and `program/{doc,main,find}.odin`. **The boundary that
matters — all Win32/COM/D3D isolated in `platform`, plain-data types exposed upward — is genuinely
clean and verified by the audit.**)

- `base/` (pure, no platform): `piecetable.odin` (treap piece tree + line-nav), `encoding.odin`
  (detect/decode/encode), `lines.odin`. Tests alongside.
- `platform/` (all Win32/COM): `window.odin` (window + input queue), `gfx.odin` (device/
  swapchain/frame), `quads.odin` (instanced solid-quad pipeline), `text.odin` (DirectWrite +
  ClearType glyph atlas + font fallback), `dwrite.odin` (hand-declared DirectWrite COM),
  `file.odin` (mmap/copy open, atomic write, Save dialog), `clipboard.odin`.
- `program/` (frame loop, documents, all UI). Fourteen files — this list was three for a long
  time while eleven more shipped, so keep it current:
  - `main.odin` — frame loop, input dispatch, `render_frame`, status bar, device-lost handling.
  - `app.odin` — the tab model: slot array of `^Document` (stable addresses), MRU, activate.
  - `doc.odin` — `Document`: buffer, cursor, selection, undo/redo, viewport, line index, wrap,
    filter, gutter, external-change state, history helpers.
  - `find.odin` — find/replace/regex/filter and the background search worker.
  - `commands.odin` — the `[Command_Id]Command` table, keymap, and `command_dispatch`.
  - `menu.odin` — menu bar, dropdowns, mnemonics, scroll resolution.
  - `palette.odin` — Ctrl+P overlay, prefix modes, fzf-style scoring.
  - `ui_tabs.odin` — the tab strip in the custom caption.
  - `settings.odin` / `fontpage.odin` — Settings and Font, which are tabs, not modal takeovers.
  - `history.odin` — the undo-history panel.
  - `session.odin` — hot exit: `session.txt` plus per-buffer backups.
  - `watch.odin` — external-change detection on a worker (timestamp polling, never a held handle).
  - `links.odin` — clickable URLs and file paths: detection, resolution, safety (§6l).
  - `test_modes.odin` — the headless harness. **Note it is `package main`, so it ships inside the
    release exe;** moving it behind a build flag is tracked in §5.

Key mechanisms: buffer = treap keyed by byte position (O(log n)); undo = tree clone/restore;
one background job (line-count worker, cancel flag + atomics); frame = `gfx_begin_frame` (clear +
reset blend) → find/selection highlight quads → text → caret/scrollbar quads → find bar/status →
`gfx_end_frame` → `free_all(temp_allocator)`.

## 4. Locked decisions (do not relitigate without new evidence)

Odin; D3D11 + DXGI flip-model; DirectWrite-as-rasterizer → alpha/ClearType atlas → instanced
quads; handmade immediate-mode UI; **buffer = piece tree over copy-small / mmap-large**
(benchmark-validated, `bench/RESULTS.md`; treap chosen over red-black — same O(log n), less
code); plugins post-V1 (narrow C-ABI). Refuted claims recorded in `research/`.

## 5. Debt register (from the 2026-07-18 audit)

**Status: P0 and P1 below are DONE** (see §6 items 1–2 for how, and §6k for a second, larger sweep
on 2026-07-19). The list is kept because the reasoning is still the best statement of *why* these
were the priorities. Read P2 as the live list, with these amendments:

- ~~**60 of 86 headless mode entry points print `FAIL` with no `os.exit` on any path.**~~ **DONE
  2026-08-02 (§6bv), and the pass was smaller than this entry made it sound.** The scan was right
  about the count and wrong about the shape: **396 of the 403 `FAIL` lines were correctness
  assertions and only 7 were wall-clock gates**, and **55 of the 60 modes already kept a counter and
  printed the verdict** — they computed the answer and threw it away. Every mode now ends at a shared
  `mode_done`, and **`modeguardtest` fails the build's sweep if a new one does not.** Four modes were
  found asserting nothing at all (`sehtest` printed whether the SEH guard caught a page fault and
  never checked it; `vnavtest`'s seven assertions; `dpitest`'s linearity check; `regextest`'s planted
  needle), which is the *other* half of the disease this entry only named half of: an exit code
  cannot fail on an assertion that was never counted. `menuseam`, `drawcount` and `jsonperf` stay at
  exit 0 by name and with a stated reason.
- ~~**`md_table_ensure`'s cache key omits `md_table_budget` / `md_table_max_rows`.**~~ **FIXED
  2026-08-02 (§6bw).** Real, reachable and measured: without the key a lowered budget read back the
  production-budget entry — `oversize=false, window=9313` where the correct answer is a bounded
  ~4.9 KB window. `mdtabletest` had been defending against it by hand, clearing `doc.md_table` before
  every budget change; the guarantee lived in seven copies at the call sites instead of in the cache.
  The key now carries it and four of those clears are gone, so removing the key check fails
  `mdtabletest` in three places.
- ~~**`md_table_bounds` has the same coverage gap `md_para_bounds` had.**~~ **WITHDRAWN 2026-08-02 —
  the claim was false, and how it got here matters more than the claim.** The covering assertion
  (*"bounds() trips oversize with a bounded window"*) has existed since **2026-07-25**, six days
  before this entry said it was missing. Deleting `if r - p > md_table_budget` today fails
  `mdtabletest` on exactly that assertion.
  **The entry is an artefact of the bug §6bv fixed.** On 2026-08-01 `mdtabletest` ended
  `fmt.println("mdtabletest: FAILURES" …)` / `return true` — no exit code. Reproduced at that commit
  in a worktree: with the guard deleted the assertion **fired and printed FAIL, and the process
  exited 0**. A reviewer sabotaging the guard and reading the exit code saw 0 and concluded "not
  covered". The method was broken, not the coverage, and the conclusion was recorded here as
  *verified*.
  **The generalisation, which is the reason to keep this text rather than delete the entry: any
  "X is not covered, confirmed by sabotage" reached before 2026-08-02 was reached with an instrument
  that could not read.** Re-verify such a claim before scheduling work off it — the whole cost of
  this one was two days of a debt register carrying an item that never existed.
- **Scroll resolution still happens inside the draw**, against CLAUDE.md's hard rule ("a widget's
  geometry is produced by exactly one `*_layout()` procedure… scroll resolution must not happen
  inside the draw"). `menu_draw_dropdown` calls `menu_scroll_to_item`, which writes `menu.top`.
  Made edge-triggered in §6bt after it silently reverted every scrollbar drag — **that removed the
  bug, not the violation**, and the violation is what let a second writer of `top` go unnoticed for
  as long as there was only one. The fix is to call it from the places that MOVE the highlight
  (`menu_step`, the keyboard handlers), which need the dropdown height and therefore the rect;
  worth doing with the `renderer`/`ui` extraction rather than alone. This entry exists because the
  same shape cost three consecutive releases (§6br → §6bt → §6bu), each one a different procedure
  claiming state the drag needed.

- ~~**Arenas on VirtualAlloc: still zero implementation.**~~ **RESOLVED by amendment, 2026-07-27.**
  This entry was stale: CLAUDE.md's Memory row no longer specifies arenas. It records that the arena
  text described something which never existed in any form and had no measured problem behind it, and
  ends "build arenas only if a measurement asks for them, and amend this row again when you do." The
  decision and the code agree; nothing is owed. Left visible rather than deleted because *this entry*
  was cited as outstanding debt repeatedly after the amendment had already landed.
- ~~**`\?\` long paths: still zero implementation.**~~ **Platform layer DONE (2026-07-26, batch 7
  task 3.)** `src/platform/path.odin` — `long_path_form` / `wide_path`, every file-I/O call in
  `file.odin` converted, `longpathtest` covering the rule table plus a real 292-character round trip.
  **The program layer is not converted:** ~15 `os.*` filesystem calls in `session.odin`,
  `settings.odin`, `theme.odin` and `diag.odin` (`make_directory`, `read_entire_file`,
  `write_entire_file`, `exists`, `stat`, `remove`, `rename`, `open`) still inherit `core:os`'s
  `_fix_long_path`, which returns the path unchanged whenever HKLM `LongPathsEnabled` is set — the
  registry opt-in CLAUDE.md forbids depending on, and one that does nothing without the
  `longPathAware` manifest entry we deliberately do not ship. Not urgent: every one of those paths
  is under `%APPDATA%\Newtpad` and short. **It was reachable, though** — `NEWTPAD_SESSION_DIR`
  redirects the whole store, so a long override lost the session, the settings, the log and the crash
  artefacts, each silently.

  **DONE 2026-07-29 (§6an).** `plat.file_read_all` was added, because `core:os`'s `read_entire_file`
  goes through `_fix_long_path`, which returns the path unchanged without the HKLM opt-in — so every
  program-layer read had a silent 260-character ceiling. The directory creates, deletes, existence
  checks, reads and the theme write in `session.odin`, `settings.odin`, `theme.odin` and `diag.odin`
  now route through `plat`. What remains on `core:os` is `diag.odin`'s append-mode log handle
  (`os.open` / `os.stat` / `os.rename`), which needs a `plat` append primitive that does not exist —
  one file, and the least damaging of the set to lose.
- ~~**Test modes ship in the release binary.**~~ **DONE (2026-07-26, §6z.)** `NEWTPAD_TESTS`
  (`#config`, defaults to `ODIN_DEBUG`) gates the whole file; release went 1,494,528 → 1,055,744
  bytes. `build.bat release tests` puts it back for `-o:speed` measurements.
- ~~**Carried from batch 6 (§6z), none blocking**~~ — **all five DONE (2026-07-27, §6ab task 5.)**
  The reopen cap now stats at the reopen and refuses on a failed stat; Save/Save As/Paste are dead
  on the pseudo-tabs; `menutest` asserts the `checked` predicates flip; `session_restore` says why
  it skips `app_apply_view_defaults`; and a lone CR survives a paste. Two of them turned out bigger
  than the entry: the pseudo-tab gate was **menu-only and the command palette walked past it**, so
  the batch-6 encoding bug was still live by mouse, and the fix moved to one shared
  `command_allowed_on` predicate covering eight commands.
- **Carried from batch 7 (task 2, true tab stops):** `line_cell_col` (`doc.odin`) reads at most
  `VISIBLE_COLS * 4` = 8192 bytes from the row start and **silently truncates** past that — no
  `exact` flag, unlike `pt_line_start_cap`. Shape A, and `block_delete` is now subject to it: it
  measures the deleted run's column forward from the row start instead of subtracting the run's own
  width (the subtraction is circular under true tab stops), so a rectangle more than ~2048 cells into
  a row would get a too-small column. **Not currently reachable** — `cell_lo` comes from
  `caret_line_start_cell`, which has the *identical* bound, so the seed cannot outrun it — and
  deliberately **not** widened, because widening one of the two identical bounds would make them
  disagree. **The right fix, when it is done:** have `line_cell_col` return an `exact` flag and have
  `block_delete` refuse when it is false, matching the refusal contract `caret_line_start_cell`
  already has. Both bounds move together or neither does.
- **`keys.txt` can bind the plumbing commands the palette deliberately hides.** `command_from_name`
  (`keymap.odin`) accepts every `Command_Id`, including the ones `command_in_palette` (`palette.odin`)
  filters out precisely because they are not things a user invokes — `Menu_Activate`, `History_Jump`,
  `Settings_Close` and the rest. Audited during the batch 9 task 1 review: **every** dispatch case for
  those is either guarded by "is that surface open" or prompts, so nothing currently reachable
  misbehaves, and this is not a defect today. **Nothing enforces it, though**, and batch 9 adds
  commands: the class is a plumbing command becoming dispatchable from the Editor with no surface
  open. The fix, if a case ever needs one, is to reuse `command_in_palette` as the parse-time filter
  — one predicate, shared with the seed writer that already uses it — never a second list.
- **A markdown table wider than the Preview pane is clipped with no way to reach the rest.**
  Surfaced 2026-07-27 while fixing the horizontal scrollbar: Preview lays prose out to the pane, so
  the pane itself correctly has no horizontal axis and the bar is now hidden there (Wyatt's call).
  A wide `| a | b | ... |` table is the one thing in a preview that genuinely overflows. The fix is
  to scroll the **table element**, not the pane — a different mechanism from either the text view's
  cell pan or the grid's column pan, which is why it was deliberately kept out of that fix.
- **The app redraws at vsync when idle** — no `WaitMessage` anywhere. A core burnt on a static
  screen, which also multiplies every other per-frame cost.
- **The text pipeline batches nothing** — one heap allocation, two buffer maps and one draw call
  per string, 74 call sites, several inside per-row loops. This is the prerequisite for an
  always-on line-number gutter (see `drawcount` in §6k).
- ~~**`build.bat release` is roughly 2x the ~5 s rule**~~ — **essentially resolved, measured
  2026-07-27 at v0.17.0.** Warm, consecutive runs on this machine: `build.bat release` **5.12 / 5.07 /
  5.07 / 5.31 / 5.08 s** (1,060,352 bytes); `build.bat release tests` **6.94 / 6.91 s**
  (1,594,880 bytes); debug 1.07 s. **The harness accounts for ~1.85 s**, so §6z's `NEWTPAD_TESTS`
  gating is what closed the gap — the old 10.2 s figure was measured at v0.13.0 with
  `test_modes.odin` (now ~11k lines) still compiled into the release. Nothing in batch 7 targeted
  build time. At 5.1 s the rule is met to within noise, so **do not spend a batch-8 task on this**;
  re-measure if it drifts back. The earlier entry's own history is the caution: the "5.8 s before
  this batch" figure it once carried was stale and made highlighting look like a 2.7 s regression.
  Still true from that entry: the `@(test)` corpus is not the cost (removing all twelve
  `src/base/*_test.odin` changed nothing), and the remainder is LLVM at `-o:speed`.
- **`pt_insert` never coalesces adjacent appends, so a multi-row edit fragments the tree and every
  subsequent READ pays for it.** This was misdiagnosed twice before being measured; the numbers below
  are instrumented, release build, 2,000-row rectangle, and the four phases sum to wall-clock within
  0.1%:

  | press | total | row-start walk | cell→byte resolve | snapshot | splice | pieces |
  |---|---|---|---|---|---|---|
  | 1 | 6.75 ms | 3.16 | 3.15 | 0.00 | 0.41 | 4,001 |
  | 20 | 63.97 ms | 30.42 | 30.46 | 2.27 | 0.81 | 42,001 |

  Piece count grows by exactly `rows` per press, and both `block_step_lines` and `block_row_range`
  read *through* the tree, so after N presses each row costs ~N times what it did on press 1. **The
  cost is 95% reads.** §6y blamed splice fragmentation (right about the cause, wrong that it bills to
  the writes — the splice itself is 1.3%); §6z then blamed the undo snapshot and proposed coalescing
  (wrong: forcing *zero* snapshots on presses 2..N, strictly better than coalescing, moved press 20
  by **0.9 ms — 1.4%**). Both corrections are recorded because the second was more confident and less
  right than the first.

  **The fix that follows from the measurement:** have `block_apply` read `[first_row_start,
  last_row_end)` once, edit it in a temp buffer, and issue **one** `pt_delete` + **one** `pt_insert`
  rather than 2N splices. Piece count then stays flat across a held key and every press costs what
  press 1 costs — 6.75 ms at 2,000 rows, inside a 25 ms budget, which would let
  `BLOCK_EDIT_MAX_LINES` go from **300** back to thousands. Two things it must handle: the region
  read needs its own byte cap (2,000 rows of long lines is unbounded), and `doc.nl_delta` plus find
  invalidation currently ride on the per-row `doc_replace_sel`.

  Note `pt_insert`'s missing coalescing is **not** block-specific — ordinary held-key typing also
  adds a piece per character.
- **Coalescing consecutive block edits into one undo entry is still worth doing**, but as correctness,
  not performance: 20 presses is currently 20 Ctrl+Z, and with `UNDO_MAX :: 200` a long hold evicts
  the pre-run state entirely, which is a small data-loss path. Do not attach a cap raise to it.
- **`Highlight_Row_Cache.cur_buf` is a row-sized token budget filled from a whole line.** On
  `doc_row_lex_spans`'s whole-line path the 512-span array covers a logical line of up to
  `RENDER_LINE_CAP` (8192) bytes, so a dense enough wrapped line — measured: a 4.5 KB minified-JS
  line at 200 columns — colours its first four visual rows and leaves the next nineteen bare.
  `state_out` stays correct (every lexer keeps scanning past a full `out`), so this is visual only,
  and it is 4x better than v0.12.0's 64-token budget. **The obvious fix is wrong:** setting
  `whole_line = false` on saturation makes the fall-through lex `[start,end)` with a `state_in`
  resolved at `lls`. Either re-lex the row's own extent for spans while keeping the cached state, or
  decide the refusal in `doc_row_lex_extent` before any state is resolved.
- **`a.docs` can now grow without bound within a session.** `app_add` (`app.odin`) used to reuse the
  first nil slot; it now only reclaims a *trailing* nil (see its comment) so tab display order stays
  the order tabs were added, per Wyatt: "I don't want random order tabs, unacceptable." The cost is
  one dead slot per middle-close/reopen cycle. Measured: 100 close/open cycles on a middle tab ->
  `slots=104 live=4`, order still monotonic, `active` and every `mru` entry still pointing at a live
  slot, and a restart (session save/restore) compacts back down. Carried deliberately, not fixed:
  8 bytes per dead slot plus one skipped nil check in the ~10-15 walks over `a.docs` per frame is
  unmeasurable at any session length a user would reach before restarting. **Constraint for whenever
  this is compacted:** it must be a re-indexing pass that walks `a.docs`, builds an old-slot ->
  new-slot map, and remaps `active`, every `mru` entry, and every in-flight `Watch_Entry.slot`
  (`watch.odin`) through it -- never a hole-fill (reusing a freed slot for the next add). A hole-fill
  is exactly the bug this entry exists because it was removed.
- **`replace_sel_raw` (`doc.odin:2183`) does not clamp its range.** Pre-existing, shared with
  `find_replace_current`, and out of scope for the Task 15 review that surfaced it (batch's live-pass
  0.27.0 pass on Replace All). Until now the only caller reachable from the UI was a single-splice
  path; making `find_replace_all` reachable from a button and a menu row means the same unclamped
  range is now exercised up to `MAX_MATCHES` times per press instead of once, widening the blast
  radius of any future out-of-range bug from one splice to a saturated pass's worth. Not fixed here —
  the clamp belongs to whoever owns `replace_sel_raw`'s contract, not to the task that merely gave it
  more callers.
- **~274 unchecked `make` calls on `context.temp_allocator` across the tree, all subject to the same
  trap the resize crash used.** `#optional_allocator_error` silently drops the allocator error on every
  one of them, so a genuine process-level out-of-memory anywhere else in a frame still produces a
  zero-length slice fed to the next line, not a graceful degrade. §6au fixed the resize path's own
  arena (which cannot refuse short of process OOM); it did not fix the shape everywhere. No plan to
  audit all ~274 at once — the fix, if this is ever worth doing broadly, is a checked-alloc helper that
  fails a frame instead of trapping it, applied where a reviewer next finds this shape.
- **`markdown.odin:2154` passes `context.temp_allocator` as `shape_run`'s PERSISTENT allocator
  argument** (the parameter is `allocator := context.allocator` at `shape.odin:184`, not a scratch
  param). Benign today — only `.line_h` is read off the returned `Shaped`, the rest is discarded — but
  `plat.shaped_free` called on a value built this way would `delete` temp-arena memory through the heap
  allocator. Same shape as `shape.odin:397`, which indexes `boxes` allocated on `shape_spans`'
  caller-supplied `allocator`, not a stray temp `make` inside `shape.odin` itself: whoever hands
  `shape_spans`/`shape_run` a resize-scoped temp allocator and then persists or frees the result owns
  this footgun. §6au.
- **The growing resize arena (§6au) made a new invariant load-bearing that nothing enforces.**
  `resize_temp_end` calls `arena_destroy`, which returns its block to the heap — unlike the old shared
  `@(static)` buffer, which stayed mapped for the process's life. Any pointer that escapes a resize
  repaint's temp arena and is dereferenced later is now a REAL use-after-free (freed, unmapped memory),
  not a stale-but-readable value. Clear today: `Md_Layout`'s persisted fields are all on
  `context.allocator` and `md_layout_free` deletes them through it. Audit-only, not enforced by any
  assertion or type.
- **Deviation from the UI spec, decided in review (batch 18, F5): the table view's empty-cell em dash
  is `Text_Muted`, not the `text_dim` §10 literally names.** `theme.odin` labels `Text_Dim` "DISABLED
  ONLY — never live text" at 2.9:1 Dark / 2.8:1 Light, below the AA floor; §18 justifies that exemption
  as WCAG's disabled-control exemption, "redundant with the control not responding." The dash is
  neither disabled nor redundant — its entire job is to distinguish "empty, and we parsed it" from
  "missing / short row," a distinction group C's warning bar exists to give the *other* case — so a
  reader who cannot resolve the dash loses exactly the information it was added to convey. That is
  live content. `table.odin`'s `TABLE_EMPTY_CELL` comment and `themetest`'s allowlist (`test_modes.odin`,
  the `Text_Dim` guard) were both reverted to reflect this: the guard is back to 0 uses in `table.odin`,
  same as every file without a genuinely disabled control. The one real exemption left in the tree is
  `settings.odin`'s range-end guillemet, which is dim *because* it is a control that cannot be stepped
  further — the case the WCAG exemption actually describes.

  **This decision settles three sites, not one** — §10 also names `text_dim` for group B's row-number
  gutter (not yet built) and §15 for the empty-tab hints (ditto). Both should follow the same reasoning
  (a hint or a row number a reader cannot resolve is lost information, not a disabled affordance) unless
  whoever builds them finds a reason the dash's argument doesn't transfer. Overturn here, in one place,
  rather than re-litigating per site.
- ~~**Carried from batch 18 review (F4): scrolling or resizing while a table cell edit is open
  desynchronises the edit box from the bytes it writes.**~~ **FIXED** in batch 18 (`table_edit_hold` /
  `table_edit_anchored`, `table.odin`; one call per frame in `main.odin`). One guard rather than a
  commit bolted onto each scroll route: it asks the seam directly — does the drawn row still name the
  line the captured span lies on, and does that row still fit under the sticky header — so the
  scrollbar drag, Page Up/Down, a find jump, a session restore and a window resize are all covered.
  Covered by `tablegridtest`'s `tg_edit_anchor`; both halves of the guard were sabotaged separately and
  each failed exactly the routes it owns. **Its Wheel route was never evidence for the guard**: the
  wheel arm commits inline in the frame loop and the test replays that arm by hand, so those four
  assertions stay green with the guard deleted — verified 2026-07-30, and the entry used to claim the
  test *"drives all five routes."* It drives five; four of them were the guard's. A sixth route,
  `Wheel_Bare`, now runs the same scroll with the inline commit omitted, which is what the frame loop
  would look like if that line were ever removed: with the guard sabotaged, `Wheel` stays green on all
  four assertions and `Wheel_Bare` fails all four. The wheel is covered by something falsifiable now,
  and `Wheel` stays as documentation of the inline commit, whose hand-copy can drift.
- **A REORDER under a live cell edit needed a third compare, and the first version of the guard did
  not have it** (reviewed 2026-07-30). The entry above used to claim the row-start compare caught a
  sort as well. **It did not, and the claim was the trap:** the compare was `table_row_start(doc, r) ==
  doc.table_edit_line`, two *byte offsets*, and a permutation of lines that all have the same byte
  length leaves the r-th line starting at the r-th offset. That is not a contrived fixture — it is what
  an export looks like (`00012,2026-01-14,ACTIVE`: zero-padded ids, ISO dates, fixed status codes).
  Edit row 11's id, sort, rows 11 and 12 swap, the compare reads "nothing moved", and `[s,e)` now spans
  row 12's id field, which `table_edit_commit` then splices the typed value over. Not live — no sort
  exists and `Sort_Lines` is refused in table view — but it was owed to the task that builds the sort,
  in the exact document that task would have read.
  **Fixed by making the identity the line's own bytes** (`table_edit_snap`, `table_edit_line_intact`):
  the line, capped at `RENDER_LINE_CAP`, is copied at edit start and compared each frame. A reordering
  cannot forge that — any line differing in one byte fails — and the one thing it cannot distinguish,
  a swap of two *byte-identical* lines, is the case where it does not need to: the value lands on a row
  indistinguishable from the one clicked and no other row's data is touched. A generation counter was
  the alternative and was rejected because whoever writes the sort has to remember to bump it, which is
  the exact class of miss the one-guard design exists to close.
  **`table_edit_commit` now refuses a stale span outright rather than committing it** — the one case
  where the user's keystrokes are dropped instead of kept, because a rewrite leaves nowhere safe to
  write. It is in the *write*, not in the frame guard, because Enter, the wheel arm, `leave_table_view`
  and `.Toggle_Table` all reach the splice without passing the guard. Covered by `tg_edit_permute`
  (Guard / Enter / Control routes, equal-length fixture); with the byte-offset compare restored it
  fails 5 assertions, and the Enter route loses row 12's id outright (`"00013,…" appears 0 time(s)`).
- ~~**Reported by Wyatt 2026-07-29 (D1): Ctrl+V with the find bar focused pasted into the DOCUMENT.**~~
  **FIXED** in batch 18 (`resolve_key` / `find_fallback_writes_doc`, `commands.odin`; `.Find_Paste`,
  `find_paste`, `find.odin`). Recorded here because `docs/reported-bugs.md`'s own rule says a shipped
  item is deleted from the queue and written up here instead, and the first pass deleted it without
  writing anything — the widest-blast-radius fix in the branch existed only in a commit message.
  **It was never only about paste.** `resolve_key` falls the `.Find` context back to the `.Editor`
  bindings for *modified* chords, which is deliberate and right for reads (Ctrl+S, Ctrl+P, the tab
  chords should not die because a bar is open) — but it handed the find bar **six writers**: Ctrl+V
  pasted, Ctrl+X cut the document's selection, Ctrl+Z/Ctrl+Y undid and redid it, Ctrl+Backspace deleted
  a word behind an invisible caret, and Alt+Up/Down moved document lines. All of them under a bar whose
  viewport takes no keystrokes, so **nothing typed there could be taken back without closing the bar
  first.**
  **The document really did become dirty**, which is what makes this data loss rather than a curiosity:
  dirty tab, save prompt on close, and no undo reachable while the bar is open. Measured by walking
  `pt.length` through the chords: **18 → 6 → 18 → 6 → 0**.
  **And the filter bar IS the find bar** (`find_open(doc, …)` plus `doc.filter`), which is the surface
  Wyatt reported it on — so plain Find and Replace had exactly the same hole on exactly the same chords.
  **Fixed as a class, not as six chords**: `find_fallback_writes_doc` refuses the fallback for anything
  `command_mutates_doc` names, with `.Find_Replace_One` / `.Find_Replace_All` as the two stated
  exceptions (they are declared in `.Editor` and not in `.Find`, so the fallback is the only way they
  reach the replace row). Ctrl+V then got a real binding, `.Find_Paste` → `find_paste`, which takes the
  clipboard's first line into the focused field. **Read `find_fallback_writes_doc`'s own comment before
  trusting the word "class"** — the predicate it composes from is the table-view read-only set, not the
  buffer writers, and the difference is written up there.
  **Two asymmetries were left behind on purpose, and they are the ones to look at first if this comes
  back:** `Alt+Shift+Left/Right` still extends a **column rectangle** from the find bar while
  `Alt+Shift+Up/Down` no longer does (the vertical pair are on the mutating predicate, the horizontal
  pair are not — a column selection is not a write, so neither is wrong, but the pair now behaves
  differently); and `Ctrl+C`/`Ctrl+A` still act on the **document**, not on the query, because the find
  fields have no selection model at all (`find_backspace` deletes from the end; there is no caret). Both
  are reads. A `Find_Select_All` / `Find_Copy` pair would close the second, and `keytest` pins both as
  deliberate so the next reader knows nobody forgot them.
- **Carried from batch 18 review (F6): table zebra-band parity is viewport-anchored, so every
  odd-row scroll inverts every band.** Documented and accepted as shippable in `table_draw`'s own
  comment (parity by visible row index, not absolute file position, because the absolute index needs an
  unbounded newline count from byte 0). The reviewer's correction, recorded for whoever builds group B:
  **parity needs one bit, not a count.** `doc.top` only ever moves by known row deltas from a known-even
  anchor (the wheel, the page keys, the scrollbar), so a parity bit maintained alongside `doc.top` costs
  nothing and needs no walk from byte 0 — unlike group B's row-number gutter, which needs the real
  absolute row number and *is* unbounded. Decide count-on-demand-with-a-cache vs. viewport-relative
  numbering once, in group B, and let the zebra's parity ride on whichever it picks rather than solving
  the cheaper problem twice.
- **Carried from batch 18 review (F10): a header line longer than `RENDER_LINE_CAP` puts
  `table_data_start` inside line 0**, so "data row 0" becomes the header's own tail instead of the
  first real data line. The draw and the hit-test still agree (both read through `table_data_start`), so
  this is not a wrong-row write — but `table_data_start` is the single normalisation point the wheel
  routes `doc.top` through on both sides of a scroll (§10's group A design), so a capped offset becomes
  a *persisted* scroll position rather than a one-frame glitch. Not fixed: `RENDER_LINE_CAP` headers are
  not a real CSV shape, and the fix (an `exact` flag on `pt_line_end_cap`, matching the `line_cell_col`
  entry above) is shared infrastructure, not table-specific.
- **Two brittle assertions from batch 18's `tablegridtest`, flagged in review for whoever touches
  their neighbourhood next:** `nnorm == 2` (the wheel-normalisation check) counts occurrences of the
  literal substring `"table_data_start(doc)"` across the whole of `main.odin`, so any unrelated third
  call site — added for any reason — fails the test with no connection to what it is meant to guard.
  `nsep == 0` rejects *any* `Border_Subtle` use in `table.odin` on the theory that the column rules are
  gone for good; group C's planned malformed-row bar is exactly the kind of addition that would trip it
  for a reason unrelated to column rules reappearing. Neither is wrong today; both are counting
  substrings as a proxy for an intent the count cannot actually distinguish from an unrelated match.

Ranked. P0 = fix before building more; P1 = cheap correctness/cleanliness now; P2 = deferred but
tracked.

**P0 — live hard-rule violations (break the "never freeze/crash on huge files" promise):**
1. **Unguarded mapped-page reads on the UI thread.** `decode_to_utf8` aliases the mmap for large
   UTF-8 files (no copy), so `pt_read`/`pt_line_end`/find/nav touch mapped pages on the UI
   thread. NTFS-compressed files fault routinely; network/USB disconnect → UI freezes for the
   SMB timeout then crashes (`EXCEPTION_IN_PAGE_ERROR`). No SEH guard exists. `bench/RESULTS.md`
   called this "not optional." Fix: SEH `__try/__except` around mapped reads and/or copy-into-
   private on a worker; never fault a mapped page on the UI thread.
2. **`pt_line_end` scans to EOF uncapped, every frame** (`base/piecetable.odin`). A multi-GB
   single-line file freezes (scans gigabytes/frame). Same shape: regex `pt_collect` materializes
   the whole buffer per keystroke (`find.odin`). Fix: cap the forward scan to viewport-width +
   margin; treat "no newline within N" as a long line; gate regex by size / background it.

**P1 — real bugs + cleanups, cheap now:**
3. **Save-As path leak / inconsistent ownership** (`main.odin`/`doc.odin`): dialog returns a heap
   path, repeated saves leak, `doc.path` is sometimes borrowed (`args[1]`) sometimes heap, never
   freed. Fix: `path_owned` flag, free in `doc_close`.
4. **Dead line-index anchors** (`doc.odin`): `anchors`/`anchor_count` are written but never read
   (goto-line was removed; scrollbar is byte-proportional). Delete them (keep `line_count`).
5. **Atlas-full writes out of bounds** (`text.odin`): only logs, keeps packing past 1024². Real
   GPU corruption on a big multilingual doc. Fix: stop caching / clamp when full (real eviction
   is P2).
6. `CreateFileMappingW` result unchecked before `MapViewOfFile` (`file.odin`).
7. **Duplicated viewport-line-walk** in `doc_draw`/`doc_selection_rects`/`find_match_rects`/
   `doc_pos_at` with magic constants (`12`,`10`,`1.5`). Extract a `visible_lines` iterator +
   shared layout constants.
8. **7 headless test-modes clutter `main.odin`** (~125 lines) and pull `doc_debug_string` (leaks)
   into the product path. Move to a gated harness / `tools`.
9. **Long-line rendering**: `line_buf[2048]` truncates draw but caret/selection use true `end` →
   caret misplaced on minified JSON/logs.

**P2 — deferred, tracked (mostly locked decisions not yet needed):**
- **Arenas on VirtualAlloc + grouped lifetimes** — unimplemented (heap + `free_all(temp)`/frame).
  Fine now, but **decide before tabs**: the `&doc.idx`→worker + single-`defer doc_close` pattern
  is correct only for one never-moved Document; tabs (Documents in a reallocating array) break it.
  Establish heap-boxed, stable-address Documents + the per-document arena together, before tabs.
- **Complex-script shaping** (Arabic/Indic/ligatures via `IDWriteTextAnalyzer`) — the chosen
  follow-up to per-codepoint fallback. Related: the caret/hit-test/selection/find rects assume a
  **monospace column** (4 sites) → misaligned on CJK/emoji. Real fix needs per-glyph x positions
  (comes with shaping).
- **Color emoji** (needs a color-glyph path).
- **Command/hotkey/option codegen from a data file** — hardcoded now (VK→cmd in `window.odin`,
  cmd→action in `main.odin`). Cheap retrofit; do it with the command palette (shared registry).
- ~~**Glyph-atlas eviction** (LRU/generational + atlas-full repack)~~ — **REFUTED, not deferred
  (2026-07-26, §6ab).** Measured before batch 7 spent a night on it: at 4096² the atlas holds
  **61,425** glyphs at 16px and **9,768** at 48px (300% DPI), growth 1024→4096 is observed against a
  real device, and `atlas_full` does not latch (`atlastest`, `atlasgrowtest`). Grow-then-recycle
  already exists from §6j. One screen of text is far fewer distinct glyphs than the capacity, so the
  "your text silently vanishes" failure the 2026-07-25 audit ranked Tier 2 is **not reachable by a
  real document.** The belief traced to one stale comment in `text.odin` that outlived its fix by
  seven months. Do not re-add this without a measurement that contradicts the above.
- **Non-local link targets never resolve** (`\\server\share\x`, `smb://`, and every link — even a
  relative one — inside a document opened from a UNC path or mapped network drive). Refusing to stat
  is what fixed the >100 s UI-thread freeze (§6aq); restoring the coverage needs an async resolver
  worker, `watch.odin`-shaped. See §6aq's Owed list for the full writeup.
- **reindex-on-edit** (line count/scrollbar drift approximately after big edits).
- **Precompiled `.cso` shaders** (drop the `d3dcompiler_47.dll` runtime dep) — before ship.
- **Per-frame allocations** in `text_draw` (make/delete per line) — reuse a scratch buffer.
- **`renderer`/`ui` layer extraction** — do it during the planned V1 UI rewrite, not before.

## 6. Roadmap (prioritized)

1. **[P0] Mapped-read safety — DONE (2026-07-18).** `doc_draw` uses `pt_line_end_cap` (bounded
   per-frame scan); mmap only for large files on a local fixed drive (network/removable/UNC copy).
   **SEH guard shipped:** a C shim (`src/platform/guarded_copy.c` → `build/guarded.obj`) wraps reads
   of the mapped original in `__try/__except`, installed into `base` via the `safe_copy` proc hook;
   `read_rec` and the index worker both route through it. On a fault the document detaches into a
   private copy, re-indexes, and flags itself RECOVERED in the status line. Proven by `newtpad
   sehtest` (catches a real page fault; process survives). **Sliver closed (2026-07-19):** search now
   runs on a worker (§6e), so nothing on the main thread scans unboundedly. Roadmap item 1 is fully
   done.
2. **[P1] Correctness + cleanliness sweep — DONE.** Save-As leak, dead anchors, atlas guard,
   `CreateFileMapping` null-check, mid-index line-count all fixed. Cleanliness landed: the four screen
   passes now share one capped `Visible_Iter` + layout helpers (killing the `12`/`10`/`1.5` magic and
   two more lingering uncapped-scan hazards in selection/find-match rects); the 8 headless test-modes
   moved to `test_modes.odin`; caret/selection/matches clip to `VISIBLE_COLS`.
3. **[feature] Monospace cell grid + fixed caret — DONE (2026-07-18).** Chose the terminal-style
   cell grid (refterm precedent) over `IDWriteTextAnalyzer` shaping — keeps "DirectWrite as rasterizer
   only" intact and suits the LTR log/csv/json/code files. `text_cell_width` classifies each codepoint
   as 0/1/2 cells (wide by measured advance, zero-width by codepoint block); the renderer advances by
   cells and the editor's caret/selection/hit-test map offset↔cell through the same primitive, so they
   agree with the glyphs. Verified by `celltest` + a CJK/kana screenshot. **Deferred:** ligatures,
   proportional fonts, RTL/bidi, tab stops, Indic spacing/nonspacing marks.
4. **[feature] Tabs + session restore** — see the sequenced plan in §Decisions (2026-07-18).
   Documents become heap-boxed (stable addresses), NOT arena-owned; full session restore incl.
   crash-safe unsaved buffers.
5. **[feature] UI chrome** — command palette (Sublime-style), status bar, filename in title,
   draggable scrollbar; commands become a runtime enumerated table (no codegen). See §Decisions.
6. **[polish] Atlas eviction, reindex-on-edit, precompiled shaders, per-frame alloc cleanup,
   renderer/ui extraction** — before/as-part-of the V1 UI rewrite.

Beyond V1 core (from the validated feature list): column/block edit, zoom, themes, Explorer
"Open with" + drag-drop + `file.txt:123`. (Go-to-line and word wrap have since landed.) Then the
V2 plugin API + first-party proofs.

**Container/archive tree viewer (post-V1, plugin-shaped)** — parked as a V2 plugin proof, not V1
scope. Open a container (JAR/ZIP, and by extension tar, .docx/.xlsx, .pak) and show a tree of its
entries; clicking one opens that member in a tab. This is the canonical exercise of the *viewer*
half of the locked C-ABI: the plugin reads a file and yields (a) a tree of named entries and (b) a
byte range/stream per entry, with the core never learning the format. Two things to keep straight:
**decompilation is not part of it** (jd-gui's `.class` → Java source would be a separate, much
heavier formatter/decompiler plugin, optional and later); and it introduces Newtpad's **first side
panel**, which cuts against Product Principle #2 — so the tree must be toggleable and present only
while a container is open, never permanent chrome.

## 6b. Decisions — Tabs + UI chrome (2026-07-18)

Preceded by a precedent-scout sweep (4coder/File Pilot/Sublime/VS Code/Notepad++ multi-doc memory,
session restore, command palette, command codegen, huge-file scrollbar) and a devil's-advocate pass
on the architecture. Two locked decisions were refined **with that DA as the new evidence**:

- **Per-document arena → deferred.** A bump arena can't own a Document: `pt.add` grows for the life
  of the doc (geometric realloc series abandoned into the arena = leak) and undo/redo snapshots are
  freed individually mid-session (an arena frees only wholesale). Tabs actually need **stable
  Document addresses** — heap-box Documents (slot array of `^Document`); keep the audited `doc_close`
  frees. Arena is used only for the immutable original-bytes copy. Memory rule updated to match.
- **Command codegen → runtime enumerated table.** `[Command_Id]Command` enumerated array (compiler
  forces a row per variant) + `#assert` discharges "declare once, register once" and collapses the
  two switches (VK→cmd in platform, cmd→action in program) without a second build-time toolchain
  step. Command rule updated to match. Rebindable keys = a runtime user-keymap overlay, not codegen.
- **Generational handles → deferred** (plain slot array): V1's single cancel-join-on-close index
  worker has no cross-frame stale-resolve bug; add handles when a job re-resolves a handle across a
  frame boundary (deferred-merge reindex, background-save-then-notify).
- **Indexer threads → capped pool (2–4) landing WITH tabs**, and restore indexes lazily (on first
  view), so reopening N tabs doesn't spawn N workers all faulting mmap pages at once.
- **Session restore = full & crash-safe:** tiny `%APPDATA%\Newtpad\session.json` (paths + cursor +
  scroll + encoding + mtime/size + active tab); one backup file per dirty/untitled buffer in
  `backups\` with an embedded first-line header, written via atomic temp+rename, snapshotted on the
  main thread (`pt_snapshot`) and serialized **off-thread** (no periodic `pt_collect` hitch);
  startup sweeps orphan `*.tmp`; clean tabs reopen lazily; missing→placeholder; changed→trust disk
  for clean, keep backup+flag for dirty; huge/network→defer mmap. Cleanly disable-able.

**Build sequence** (revised per DA; commit incrementally):
1. **Command table — DONE.** Platform emits OS-neutral `plat.Key` codes; `commands.odin` holds the
   `[Command_Id]Command` metadata table, `default_bindings` keymap (chord+context→command), and one
   `command_dispatch`. `keytest` verifies resolution + dispatch.
2. **Multi-document core + tab strip — DONE (core).** `app.odin` = slot array of `^Document` (stable
   addresses, nil slots reused), MRU-on-close, lazy-on-activate indexing. Tab commands (Ctrl+N/O/W,
   Ctrl+Tab, Ctrl+PageUp/Dn) in the table. `ui_tabs.odin` strip: click-switch, ×/middle-click close,
   elided titles, active highlight; content offset below the strip. **Deferred:** overflow
   horizontal scroll, MRU-on-hold (needs key-up), "+" new-tab button.
3. **Session restore — DONE (hot-exit).** `session.odin`: hand-rolled `session.txt` (one line/tab:
   cursor/anchor/top/wrap/enc/backup-idx/path) + per-buffer content backups for dirty/untitled;
   atomic writes, referenced-backups-before-pointer ordering, `*.tmp` startup sweep; saves on close +
   debounced ~2s autosave. **Deferred:** off-thread serialize (still main-thread `pt_collect` — hitch
   only on a very large dirty buffer), `had_bom` persistence, placeholder tab for a deleted file.
   Also **word wrap — DONE** (Alt+Z, per-doc, window-edge, live re-flow) landed alongside tabs.
4. **Command palette + fuzzy finder — DONE.** `palette.odin`: Ctrl+P overlay, prefix modes
   (none=tabs, `>`=commands, `:`=go-to-line), fzf-style scoring, `.Palette` input context, lists from
   the command table. **Deferred:** matched-char highlighting; O(n) goto line walk.
5. **Chrome — DONE.** Status bar (Ln/Col + encoding + lines/*/Wrap; line number cached + 4MB-capped
   so no unbounded per-frame scan), window title = `[*]filename - Newtpad`, draggable scrollbar
   (byte-proportional, snap to line start). **Deferred:** O(log n) line numbers via treap newline
   counts (currently capped); line-proportional scrollbar after index; matched-char highlight in
   palette.

**Tabs + UI-chrome roadmap COMPLETE (2026-07-19).** Command table · tabs (strip, MRU, session) ·
word wrap · command palette · chrome. Landed after the roadmap closed: scrolling bound to real
content (no over-scroll past the bottom), and a **custom Win11 title bar** — tabs live in the
caption alongside menu/+/window buttons, no OS caption at all. Then a live-use fix: Down on the
last line did nothing instead of clamping to the document end, so shift+Down never selected to the
end of the last line (`newtpad vnavtest` covers both wrapped and unwrapped edges).

**Next up (2026-07-19):** Wyatt is daily-driving Newtpad as his Notepad replacement, so the
priority order is (1) make it installable/usable as the default text editor — **DONE**, (2) pay
down the deferred items above, (3) fresh feature pass, (4) ship-readiness. Live use is now the main
bug source — this environment can't inject GUI input, so Wyatt's real-world passes are the signal.

## 6c. Daily-driver install (2026-07-19)

**Single instance.** A second launch used to fork a second process, and two processes race on the
one `session.txt` + shared `backups\` — last writer wins and the other's unsaved buffers are gone
(`session_save` deletes unreferenced backups). Now `platform/instance.odin` takes a session-local
named mutex; a non-owner resolves its path to absolute (the running instance has a different CWD),
hands it over via `WM_COPYDATA`, focuses that window and exits. `main` drains the queue each frame
into `app_open_path`, which activates an existing tab if the file is already open. Hand-off failure
(owner starting/stopping) falls through to running normally but **skips session save**, so the
primary keeps sole ownership. Verified: 3 launches → 1 process/3 tabs, relative paths, bare
relaunch = focus only, reopen = no duplicate.

**`install.ps1`** — builds release (**0.69 MB**), copies to `%LOCALAPPDATA%\Newtpad`, registers
`HKCU\...\Applications\newtpad.exe` (command / FriendlyAppName / DefaultIcon / SupportedTypes +
per-extension `OpenWithList`) for ~24 text-ish extensions, adds the dir to user PATH. Installing
to a separate dir from `build\` matters: a rebuild can't yank the binary out from under the running
copy. `-Uninstall` fully reverses (verified: keys, dir, PATH all gone); `-Force` stops a running
instance; `-SkipBuild` reuses `build\`. **Deliberately does not seize the default `.txt` handler** —
Win10/11 tamper-check the UserChoice hash, so "Open with → Always" is a manual one-time click per
extension. IFEO `notepad.exe` hijack was considered and rejected (system-wide HKLM).

**Known gap:** if a Newtpad instance is elevated and a launch isn't (or vice versa), UIPI blocks
the `SendMessage`, and the second launch falls through to its own non-session-owning process.

**GUI subsystem.** Release builds with `-subsystem:windows` — Odin defaults to console, so
launching the app also opened a console window. Debug stays console so `test_modes.odin` can print;
**run headless modes against the debug exe**, not the installed one.

## 6d. Regex on large files — bounded, not fixed (2026-07-19) — SUPERSEDED by §6e

Kept for the measurements (~16–19 ms/MB for `core:text/regex`, which is why no synchronous cap could
be both responsive and useful). `REGEX_SCAN_CAP` and the block-scan cap are gone; the line-aligned
block structure survives inside the worker, so the block-boundary caveat below still applies.

`recompute_regex` called `pt_collect` per keystroke, materializing the whole document to hand
`core:text/regex` a string — a full copy per keypress, and on a multi-GB file the allocation itself
is the failure. Now it scans **line-aligned blocks** (`REGEX_BLOCK` 1 MB, `REGEX_LINE_SLACK` 64 KB
to reach a line end, keeping the newline with its line), bounded by `REGEX_SCAN_CAP`. Partial
results set `find.truncated`, shown as a trailing `+` on the match counter. Cost: a pattern
spanning a block boundary won't match; line-scoped patterns are unaffected.

**This bounds the stall; it does not make regex fast.** `newtpad regextest <mb>` measures
**~16–19 ms/MB** for the Odin regex engine, so one 16 ms frame buys ~1 MB — no cap is both
responsive and useful. 8 MB was chosen as a latency budget (~130 ms worst keystroke, down from
~620 ms at a 32 MB cap). Verified correct where fully scanned (needle at 4 MB / 8 MB found; 64 MB
correctly reports truncated).

**The actual fix, still open:** run the search on a worker over a `pt_snapshot`, cancel on query
change, merge results once per frame — the locked job pattern, and the same shape as the existing
line-count indexer. The open design question is snapshot cost vs. reading a piece table that the
main thread may be editing. Literal search is chunked and fast, and regex is opt-in (Ctrl+R), so
the exposure is narrow — but it's the last live piece of roadmap item 1.

## 6e. Background search worker — DONE (2026-07-19)

Closed §6d and the last of roadmap item 1. Landed as three commits, because a devil's-advocate pass
on the spec below found that three of its mechanisms didn't hold. **The spec as written would have
shipped a use-after-free and a P0 regression** — worth remembering as evidence for why the
red-team step is not optional.

**What the DA overturned:**
- *"Clone the piece tree"* protected nothing. `piece_src` indexes `pt.add`, a `[dynamic]u8` whose
  `append` reallocs and frees the old block; cloning `root` clones nodes only. Add-sourced reads also
  bypass `safe_copy`, so the SEH guard wouldn't have caught it. The cited precedent was false too:
  `index_worker` never calls `pt_read` — it scans the immutable `original`, which is exactly why it
  needs no join. **Fix: chunk the add arena** (commit 1). Chunks are allocated once and never move,
  an insert never spans one, and `pt_view` copies the tree + chunk *headers* while aliasing the bytes.
  A view now stays valid across any number of edits, so the worker is safe by construction rather
  than by auditing join sites forever.
- *"Append to dynamic arrays, publish an atomic count"* is not a valid protocol — `append` moves the
  base pointer under the reader. **Fix:** arrays preallocated at `MAX_MATCHES`, written by index.
- *"Delete `REGEX_SCAN_CAP`"* would have un-bounded the **main thread**: `find_recompute` built
  `filter_lines` with `pt_line_start`/`pt_next_line_start`, both uncapped backward scans, and the
  8 MB cap had been bounding them by accident. A match at 2 GB in a single-line file would scan 2 GB
  backward on the main thread — re-opening the P0 roadmap item 1 had just closed. **Fix:** the worker
  computes each match's line start during its linear pass, and the merge is incremental.
- `orig_fault` was a non-atomic **global**, so a background tab's fault recovered whichever document
  was active — unmapping an innocent file and marking it modified. Pre-existing tabs bug; fixed
  per-`Piece_Table` in commit 2, which also gives the worker its own fault sink.
- `truncated` **cannot** be deleted: `MAX_MATCHES` is orthogonal to the scan cap and still saturates.
  Only `REGEX_SCAN_CAP` is gone. §6e's original done-criterion was wrong on this point.

**As built.** Buffers ≤ `SEARCH_SYNC_MAX` (256 KB) scan inline — a thread spawn plus a tree clone per
keystroke would cost more than the scan. Larger ones scan on a worker over a `pt_view`, publishing
per 256 KB block. Every edit path (`push_undo`, `apply_snapshot`) stops the worker and sets `dirty`;
the restart happens once at the next `find_merge`, so replace-all's edit-per-match loop costs one
restart, not one per match. Auto-select fires once per query, so late results never yank the
viewport. Regex churn goes to a private `Dynamic_Arena` reset per block — `core:text/regex` allocates
its `saved` arrays from the ambient allocator and never frees them, which on a 64 MB scan would both
leak and contend with the UI thread's heap lock.

**Measured (`newtpad regextest 64`):** worst keystroke **0.45 ms** (was ~130 ms at the cap), needle at
64 MB **found** (was not found at all), 200 edits mid-search survive and the needle re-finds at the
correct shifted offset. `newtpad findtest` covers the literal path's block-boundary overlap and the
worker-computed line starts.

**Known gaps, deliberately deferred:**
- **No viewport-first synchronous pass** (the spec's pass 1). Chosen to keep the concurrency change
  reviewable on its own. Consequence: on a large file, matches stream in rather than appearing
  instantly, and **filter view (Ctrl+L) shows an empty screen** until the worker finds the first
  match — it renders `filter_lines`, so a viewport-scoped pass wouldn't help it anyway; it needs a
  from-offset-0 pass that fills `rows`. This is the main thing still owed against "no frame ever
  shows emptiness."
- **A background tab's worker keeps running** after a tab switch. Harmless (it terminates on its own
  and its results merge when you return) but it burns a core.
- **`pt_view` clones the tree per restart**, i.e. per find-bar keystroke. Proportional to piece count,
  so a session with tens of thousands of scattered edits makes this expensive; debouncing the restart
  by ~50 ms of idle is the fix if it ever shows up.

<details><summary>Original spec, for the record</summary>

**Shape: viewport-first + background fill.** Two passes, because they solve different problems.
1. *Synchronous, bounded:* search the visible byte range + a margin and publish immediately, so
   highlights are never absent for a frame. This is the existing capped path, just scoped to the
   viewport instead of the file head.
2. *Worker:* full linear pass from offset 0, publishing incrementally. Linear (not viewport-outward)
   keeps `matches` sorted, which next/prev, `find_match_rects` and the filter view all assume.
   Viewport-outward would need a sort before every merge — not worth it.

**Mirror `Line_Index` (`doc.odin:172`), do not invent a second pattern.** Same fields and lifecycle:
`done`/`cancel`/`fault` as atomics, `th: ^thread.Thread`, cancel-store + join + destroy on teardown,
and `guard: bool` to route reads through the SEH shim when the buffer is a live mapping.

**The real hazard — do not skip this.** Pieces point into the original mapping *and* the append
arena, and `pt.add` reallocs as the user types, freeing the block a worker may be mid-read on. So:
- **Cancel + join the search worker before any document mutation.** Editing invalidates results
  anyway. Typing in the *find bar* doesn't mutate the document, so the common incremental-find case
  never joins — the join only costs on a real edit.
- Do **not** `pt_collect` a snapshot for the worker: that is the multi-GB copy §6d just removed.
  Clone the piece tree instead (cheap — proportional to piece count, not bytes) and read via
  `pt_read`, exactly as `index_worker` does.

**Merge once per frame, single-writer.** Worker appends to its own arrays and publishes an atomic
`count`; the main thread reads `count` with acquire semantics and consumes only indices `< count`.
Append-only + one writer means no lock. Never mutate the worker's arrays from the main thread.

**Cancel on:** query change, document edit, find close, tab switch, document close. Restart on
query change rather than trying to reuse partial results.

**Done when:** `find.truncated` and `REGEX_SCAN_CAP` are gone (the cap exists only because search was
synchronous); a 64 MB buffer keeps keystrokes at frame rate; the needle planted at the end of the
file is found. Extend `newtpad regextest <mb>` — it already plants a needle past every block
boundary and prints per-keystroke latency, so it's the natural acceptance test. Add a case that
edits the document mid-search to prove the cancel-join path.

**Worth doing first:** run `/devils-advocate` on this design before writing code. It is a
concurrency change against a buffer the main thread mutates, which is exactly where an unchallenged
plan ships a use-after-free.

</details>

## 6f. Session data loss + input fixes (2026-07-19)

**Data loss, fixed.** Launching with a file argument skipped `session_restore` entirely; the exit
save then wrote a one-tab session and **deleted every backup it didn't reference**. Leaving a dirty
scratch tab, closing, then opening any file from Explorer destroyed that scratch. The
single-instance hand-off masked it whenever an instance was already running, so it was
*intermittent*. Now: restore first, then open the argument as an extra tab (matching what the
hand-off path always did). A session that exists but fails to load also suppresses the backup
sweep — those backups belong to tabs we never adopted. `newtpad sessionlosstest <file> [old]`
reproduces both behaviours.

**Tests no longer stomp the real session.** `session_dir` honours `NEWTPAD_SESSION_DIR`; without it
`sessiontest` wrote to, and then reset, `%APPDATA%\Newtpad` — i.e. a daily driver's live tabs.

**Find swallowed every editor chord.** `resolve_key` had no context fallback, so with the find bar
open Ctrl+S/P/A/C/Z/N all resolved to `.None` — which is why Ctrl+A and Ctrl+P looked broken.
Find now falls back to the editor keymap **for ctrl/alt chords only**: an unmodified fallback would
send plain Delete to `Delete_Fwd` and the arrows to the caret, so typing a query would quietly edit
the document. The palette deliberately does not fall back at all — it is a text field first.

## 6g. Per-monitor DPI v2 (2026-07-19)

Roadmap/V1 item: "crisp per-monitor DPI as an explicit V1 quality goal." The process was
DPI-unaware, so on any non-96-DPI display the compositor bitmap-stretched the window — swapchain
included — and every glyph the ClearType atlas rasterizes was resampled to mush.

**Verified on hardware:** dragging between monitors of different DPI works. `newtpad dpitest`
covers 100–300% plus clamping from `dpi=0` to `dpi=100000`.

**What the red-team pass overturned in the design** (it found a fatal flaw *in the plan*, not the
code — the second time that has paid for itself):
- **Integer `char_w` computed program-side was a regression at every scale, including 100%.**
  `text_draw` advances its own pen by `t.char_em * px` and takes no cell-width parameter; the
  program's `col_x` grid used `text_char_width`. They agreed only because both were the same
  unrounded fraction. Rounding one side drifts them ~0.2px/column for Consolas at 16px — ~400px
  across a full `VISIBLE_COLS` line, sliding find highlights and the caret off the glyphs.
  **Fix: round inside `text_char_width` and have `text_draw` call it**, so there is one definition.
  `line_height` rounds for the same reason (at 105%, px=17 makes px*1.5 fractional → half a pixel
  of drift per row, a full row by row 40).
- **`dpi == 0` crashes.** `GetDpiForWindow` returns 0 for a bad HWND; a zero scale divides into
  `+Inf`, and Odin's f32→int on Inf is poison — negative `rows` indexing the visible-line iterator.
  Clamped to [96, 960]; `dp()` floors at 1px.
- **Atlas discard does not defuse exhaustion, it amplifies it.** Glyph area grows with scale², and
  six distinct chrome font sizes meant six independent ASCII sets — most of a 1024² atlas at 300%
  before one CJK character. Chrome collapsed to **two** sizes (`UI_PX`, `UI_SMALL_PX`). A full
  atlas no longer caches the miss (so a reset recovers) and sets a flag instead of silently
  drawing holes while the pen advances.
- **`WM_NCCREATE` DPI capture was unnecessary**; capture after `CreateWindowExW` instead, avoiding
  the `CW_USEDEFAULT` quirk and `w.hwnd` still being nil that early.
- **Virtual-screen swapchain sizing would cost ~199 MB** on triple-4K, for a bug `gfx_resize`
  already handles by growing. Dropped.

**As built.** Manifest (`src/platform/newtpad.manifest` → `.rc` → `.res` via `-resource:`) declares
`PerMonitorV2` — the manifest applies before the loader, and the API form is refused once a
manifest sets it. `build.bat` builds the `.res` beside the SEH shim under one vcvars call.
**A bare `odin build` skips `-resource:` and produces a DPI-unaware exe** — fine for headless
modes, wrong for anything you look at. `WM_DPICHANGED` updates the DPI and runs the program
callback *before* honouring the suggested rect, because that `SetWindowPos` sends a nested
`WM_SIZE` that repaints; ignoring the suggested rect breaks cursor-relative drag and risks a
recursive DPI-change cycle. Non-client metrics are computed in the platform from `w.dpi` rather
than mirrored from the program, so they're right during window creation instead of zero for a
frame. `WM_NCCALCSIZE` uses `GetSystemMetricsForDpi` — the plain call returns primary-monitor
values once per-monitor aware, so a window maximized on a second monitor inset wrongly.

Layout constants became **runtime variables** written once in `metrics_recompute` (single window →
one DPI in play, so no context object threaded through every draw call). The scrollbar's three
disagreeing widths (16 hit-test / 14+12 drawn / 18 reserved) collapsed to one `SCROLLBAR_W`;
scaled independently the reservation would have let wrapped text render under the bar.

**Still open:** `WM_GETDPISCALEDSIZE` for cell-aligned window sizing (a partial cell column at the
edge is cosmetic); atlas dimension still fixed at 1024² regardless of DPI; per-DPI atlas
coexistence deliberately not done (discard-and-rebuild instead).

**Process note:** editing source through shell `Get-Content`/`Set-Content` pipelines re-encoded
three files (UTF-8 read as CP1252, written back as UTF-8), double-encoding every non-ASCII
character and adding a BOM — the tab close glyph `×` rendered as `Ã—`. Use the editor for files
with non-ASCII content.

## 6j. UI build-out + the seam-bug class (2026-07-19)

24 commits: menu bar, settings, font selection, undo history, zoom, external-change
detection, encoding. Most of the *bugs* found were one class, which is the part worth
carrying forward.

**Shipped:** menu bar (File/Edit/View + gear, full Alt mnemonics, scrolling dropdowns,
hover-to-switch); Settings and Font as **tabs**, not full-window takeovers; font
family/style/size from a curated list; undo history panel with jump-to-state; Ctrl+/- zoom;
external-change detection + log tailing; Windows-1252 and BOM-less UTF-16 detection; filter
line numbers; palette showing shortcuts, `?` help, and clickable results.

### The seam-bug class — read this before adding a widget

Sixteen bugs this session were **the same shape: a correct, tested function fed the wrong
input, or its result read in the wrong space.** Never a wrong algorithm. Examples:

- `menu_item_at` had **no x parameter** — every point at a row's height was a live menu row
  across the whole window, so clicking into the document to dismiss a menu ran Save/Reload/Exit.
- Menu draw measured its bottom from the box origin, hit-test from the items origin (1px apart).
  A dropdown that fit exactly lost its last row on screen while it stayed clickable — Edit > Font
  was an invisible live strip.
- `metrics_recompute` scaled `TAB_STRIP_H`, then two call sites `dp()`'d the result. Scale
  squared. Invisible at 100%.
- `history_row_at` returned a screen-relative index while the panel scrolls by `top`.
- `doc_absorb_append` derived a file offset from `len(original)+appended`, which is wrong after a
  save — it re-read the user's own saved edits and duplicated them into their file.
- Hover read `win.mouse_y`, which `WM_MOUSEMOVE` only updates **while a button is held**.

**Countermeasure, now applied:** one `*_layout()` per widget, consumed by the draw *and* the
hit-test *and* the hover. `menu_dropdown_rect`, `palette_layout`, `history` (stored `rows`/`top`),
`doc_visible_rows`/`doc_filter_max_top`/`GUTTER_W`. If you add a widget, do this first.

**And test the seam, not the unit.** These tests all passed while the bugs shipped, because they
verified one function against another *that already agreed*. The menu test compared the hit-test
to `rows_fitting` — but there were **three** expressions for "rows that fit" and the draw was the
odd one out. A seam test must compare *what is drawn* to *what is clickable*, at boundary sizes,
and be verified by reintroducing the divergence and watching it fail. `menutest` does this now.

### Also fixed (live bugs, found by red-teaming designs not yet written)

- **Save failures were silent** in release: reported via `eprintfln`, but release is
  `-subsystem:windows` so stderr is discarded. Ctrl+S on a file held open by another process did
  nothing and said nothing. Now a dialog naming the cause.
- **Glyph atlas dropped glyphs silently** — text vanished while the pen advanced. A CJK page needs
  ~3000 glyphs and 1024² held 1196: reachable before any font work. **Correction (2026-07-19): only
  the status-bar clause of this actually shipped.** The growth and recycling did not work at all.
  `atlas_relieve` refuses while `t.drawing`, and its only caller was inside `text_draw`, so the
  guard was always true: the atlas stayed at 1024² for the life of the process and `ATLAS_MAX` was
  dead code. Fixed by deferring relief to `text_frame_begin`, the one point per frame with no
  instance queue live. **Why it went unnoticed for a day:** `atlastest` only exercises
  `text_atlas_fit_count`, which is arithmetic that *assumes* growth works — it passed throughout.
  `atlasgrowtest` now drives real glyphs through a real device and watches 1024 → 4096. This is the
  cleanest example in the repo of a fix that existed in the commit message and not in the binary.
- **mmap locks the file** (`ERROR_USER_MAPPED_FILE`), so a service could not rotate a log we had
  open — a silent violation of "never lock the user's file". Detaches to a private copy on any
  detected change.
- `WM_CAPTURECHANGED` never cleared `mouse_down`, so a drag interrupted by a dialog left the caret
  being dragged every frame.

### Known-good process notes

- **Never edit source through shell text round-trips.** `Get-Content`/`Set-Content` re-encoded three
  files (UTF-8 read as CP1252, written back as UTF-8), double-encoding every non-ASCII character —
  the tab close glyph `×` became `Ã—`. It was committed and rode along for two more commits. Use the
  editor for anything with non-ASCII content.
- Odin's exhaustive `switch` over an enum is a genuine safety net — adding a `Command_Id`,
  `Palette_Mode` or `Encoding` fails the build at every site that must handle it. Don't reach for
  `#partial` to silence it.

## 6h. Filter view — wanted next (Wyatt, 2026-07-19)

Filter-to-matching-lines is a V1 headline feature and the one Wyatt singled out as liking. Three
requests from live use, none urgent:

1. ~~**Line numbers in a gutter.**~~ **DONE (2026-07-19).** The search worker counts newlines during
   the pass it already makes, so the numbers are free; `filter_line_nos` parallels `filter_lines`.
   `GUTTER_W` is one value added by both `col_x` and `col_at_x`, so the drawn column and the
   hit-tested column cannot disagree. Generalising it to normal editing is now a small step.
2. **Select a line to jump to it** in the unfiltered document. Cheap: `filter_lines[i]` is already
   the byte offset of the line start, so it is a click-to-`set_cursor` plus leaving filter mode.
3. **Edit text while filtered.** Genuinely harder: edits shift every offset after them, so
   `filter_lines` and the match list both invalidate on each keystroke — the same invalidation the
   search worker already handles (`find_invalidate`), but the *view* must also stay stable so the
   line you are typing on doesn't move out from under you. Needs a design pass.

Also fixed in passing (2026-07-19): filter used to scroll to the caret-nearest match unclamped, so
a match near the end of the file showed two or three lines above a screen of empty rows.

## 6i. Requested features — BOTH SHIPPED (Wyatt, 2026-07-19)

Kept because the design notes were the plan these were built to, and the hygiene problems named
here were real. **This section said "not yet built" for two features that had already landed, and
cited a grep for `mtime`/`GetFileTime`/reload that returns plenty of hits.** Stale docs that
confidently assert absence are worse than no docs: they send the next session off to build a
second copy of something.

**1. Undo history list, Photoshop-style — DONE.** `history.odin`: a panel listing undo states with
jump-to-state, driven by `doc_history_len`/`doc_history_current`/`doc_history_goto`. Covered by
`historytest`.

The buffer supported this better than most editors would: `doc.undo` is a `[dynamic]Snapshot` and
each holds a **cloned piece tree**, so every past state was already materialised — jumping to state
*n* is `apply_snapshot` plus moving everything after it to the redo stack.

The two hygiene problems this exposed:
- **Coalescing** — `push_undo` continues a run for consecutive `.Type` edits with no caret jump, so
  typing a paragraph is not hundreds of entries.
- **`doc.undo` is capped** at `UNDO_MAX` (200), oldest evicted. That cap has a sharp edge worth
  remembering: it is why Replace All had to become a single batched entry (2026-07-19). Replacing
  more than 200 occurrences pushed the pre-replace state off the end of the stack and made the
  original unreachable by any number of Ctrl+Z. `replacetest` runs 300 matches to hold that line.

**2. Auto-reload when a file changes on disk — DONE.** `watch.odin` polls `GetFileAttributesExW`
(size + last-write) per open tab on a worker thread — never a held handle, per the never-lock rule.
`main.odin` drains the results once per frame: a clean tab that grew absorbs the append, a clean
tab that changed otherwise reloads preserving position by byte offset, and a modified tab is
flagged rather than silently discarded. mmap detaches to a private copy on any detected change,
because a mapping locks the file against a rotating writer.

Three bugs found in this area later (2026-07-19, all fixed — see §6k):
- A restored dirty tab carried no disk stamp, so the watcher reported a change within a second of
  every launch and told the user to reload away the work hot exit had just restored.
- Nothing recorded the stamp once a change was reported and not acted on, so the same change was
  re-reported every second forever, rewriting the session and every dirty buffer's backup each time.
- `doc_reload` never restarted the line index, so the status bar read "0 lines, indexing 0%" from
  the first reload onward — on the log-tailing path the feature exists for.

## 6k. Audit, then the correctness sweep (2026-07-19)

A multi-agent audit read the code, docs and goals against two bars — daily-driver completeness and
commercial ship-readiness — and every finding went through three-vote adversarial verification
(2 of 3 refutes killed it). 85 raw findings, **61 confirmed, 16 refuted**. The full report is a
working artifact, not committed; what matters is distilled here.

### Falsifiers before fixes

Two claims the plan leaned on were measured rather than assumed, and one of them was wrong:

- **`menuseam`** — would a `LAYOUT → INPUT → COMMIT → DRAW` frame resolve scroll twice and diverge?
  **Yes, in 9 of 9 scrolling cases.** Resolving with the highlighted item at *k* gives `top=0`, at
  *k+1* gives `top=1`: the hit-test would accept rows `[0,6)` while the draw painted `[1,7)`. That
  is the seam-bug class reintroduced at frame granularity by the very design meant to prevent it.
  **One layout call per frame is therefore mandatory** in the extraction. Today's code is fine — it
  resolves once inside the draw and the hit-test reads the cached `top`, deliberately one frame
  stale and self-consistent.
- **`drawcount`** — does an always-on gutter double per-frame draw calls? **No: ×1.68** at
  1280×720 (26 rows, 38 `text_draw`, 4 `quads_draw`). It approaches ×2 only as the window grows,
  since per-row work is already 68% of `text_draw`. The ordering conclusion survives — batch before
  the gutter — but on a real number.

### Fixed this session

Data loss and correctness, each with a headless test, and where there was an observable failure
mode the test was verified by reintroducing the bug and watching it fail:

- **Ctrl+S read a freed path.** `doc_save_err` clones the incoming path, then frees `doc.path` —
  which the caller's slice aliased on a re-save. The failure dialog, whose whole job is naming the
  file that would not save, was the one reading freed memory. `savepathtest` pins it by pointer
  identity, because the freed bytes usually still read back correctly and a content check would
  pass with the bug present.
- **Replace All destroyed undo.** One entry per match, against `UNDO_MAX` 200: replacing 300
  occurrences pushed 200 entries, evicted 100, and left the original unreachable by any number of
  Ctrl+Z. Now one batched entry. With the batching removed `replacetest` reports exactly that.
- **Replace with an empty string was a silent no-op** — it went through `doc_insert_text`, which
  returns early on empty input before deleting the selection.
- **The watcher fought session restore**: a restored dirty tab carried no disk stamp, so within a
  second of every launch it told the user to reload away the work hot exit had just restored; and
  an unacknowledged change was re-reported every second forever, rewriting the session and every
  backup each time. Session format 3 carries mtime/size (and `had_bom`/`eol`, which restore also
  forgot); formats 1 and 2 still read.
- **`doc_reload` never restarted the line index** — "0 lines, indexing 0%" from the first reload
  onward, on the log-tailing path the feature exists for.
- **The glyph atlas could never grow.** See the correction in §6j; this is the important one.
- **The caret column scanned the whole buffer every frame.** `doc_cursor_col` called the uncapped
  `pt_line_start`, measured at **223 ms** on a 100 MB single-line file in a debug build (the
  audit's `-o:speed` harness said 27.9 ms). Now capped and cached: 2.3 ms on a cursor move, 0 after.
  Past the cap the column is reported as unknown rather than wrong.
- **The atomic write was neither durable nor faithful.** No `FlushFileBuffers` before the rename,
  so a power loss could commit the rename with the data still in cache — strictly worse than the
  plain overwrite the scheme replaced. And `MoveFileExW` substitutes a *new* file: forcing the old
  path showed a Hidden file with an alternate data stream come back Archive with the stream gone.
  **`Zone.Identifier` is an ADS**, so every save silently stripped mark-of-the-web from downloaded
  files. Existing files now go through `ReplaceFileW`.
- **Saving as Windows-1252 silently substituted `?`.** `rune_to_cp1252` always reported this per
  character; the encoder discarded the answer. Now counted first, and the user is offered UTF-8.
- **`WM_CHAR` treated a UTF-16 code unit as a rune**, so emoji inserted two lone surrogates that
  cannot encode as valid UTF-8. **`SetFilePointer`** was compared against a value that is legal at
  every 4 GB boundary, hiding the tail of large logs. Both fixed; both rest on reasoning, not an
  executed test (see §7).
- **The GPU going away froze the editor.** `Present`'s HRESULT was discarded, so a driver update or
  TDR left a window that never updated while the loop called into dead COM objects, holding every
  unsaved buffer. Now detected; the session is saved first, the reason named, and the process
  exits. **Transparent recovery was deliberately not attempted** — a real removal cannot be
  provoked here, and an untested recovery path that runs only during a GPU fault is a worse failure
  mode than a clean exit that preserves the work.
- **`doc_open` sniffed and transcoded straight out of the mapping**, outside the SEH guard, on the
  main thread. `EXCEPTION_IN_PAGE_ERROR` is not catchable in Odin: a log rotated mid-open killed
  the process and every other tab's unsaved work.
- Smaller: the history panel's selected row indexed the active document's undo stack but lived on
  `App`, so a tab switch pointed it at the wrong buffer; `text_draw` classified cell widths against
  the UI font while drawing document text; `view_cols` had two definitions in one frame.

### What the audit got wrong, and the lesson that generalises

16 findings were refuted, including one that mattered: **"no IME support, CJK users cannot type" is
false** — `window.odin` falls through to `DefWindowProcW`, so IMM32 handles composition and commit.
The real gap is only composition-window positioning. Others: the `HWND` "leak" into the program
layer is a disclosed, deliberate seam; the atlas-warning-latches finding had accurate mechanics but
a false premise.

The generalisable lesson is the atlas: **a fix can exist in the commit message and not in the
binary, and a passing test suite will not tell you.** `atlastest` exercised arithmetic that assumed
growth worked. Prefer a check that cannot pass with the bug present.

### Deferred, with reasons

- **High-contrast support** is blocked on the colour token layer, not on effort. There are ~51
  hardcoded colour literals; routing them through `GetSysColor` *is* the UI overhaul's token work.
  A partial job would leave some elements readable and others not, which for an accessibility
  feature is worse than none because it claims support it does not deliver. It should land as the
  first consumer of the token layer.
- **Replace All still acts on the match list as it stands** — but now says so when the search was
  truncated or still running, instead of replacing a prefix in silence.
- Still open from the audit: no syntax highlighting, no line-number gutter outside filter view, no
  drag-and-drop open, Shift cannot be part of a chord, no theme/light mode, no recent files, no
  crash reporting, unsigned binary, no updater, no LICENSE, no UIA provider, no `\?\` long paths,
  no VirtualAlloc arenas, and the app still redraws at vsync when idle with no `WaitMessage`.

## 6l. Clickable links and file paths — DONE (2026-07-19)

Ctrl+click a URL or a file path in a document and go there. Built unsupervised in one pass along
with its prerequisite; `linktest` covers the parts that are testable without GUI input, and the
parts that are not are listed at the end of this section.

**As built.** Ctrl+hover underlines links in blue and turns the pointer into a hand; Ctrl+click
opens. Plain click still places the caret, so you can click into the middle of a URL to edit it.
`Open Link Under Cursor` is in the command table, so this is not mouse-only and appears in the
palette by name — deliberately left unbound, because Shift cannot currently be part of a chord
(audit finding F4) and every sensible single-modifier chord is taken.

Detected: URLs (`http`, `https`, `mailto`), absolute drive paths, UNC paths, relative paths, and
any of those with a `:123` or `:123:45` suffix.

**The prerequisite, `text_draw_spans`.** `text_draw` took one flat colour per call, so no part of a
line could be recoloured or underlined. The new primitive walks the runes and a sorted span list
together — one pass, no per-rune search — and `text_draw` is now a wrapper that passes no spans.
**Syntax highlighting (audit finding F1) wants exactly this primitive**, and should be its second
consumer. `text_span_cells` gives a byte range's cell range, for placing decorations on the same
grid the glyphs advance along.

**Safety, which is most of the design.** Text the user is reading may have been written by anyone,
so a link in it is untrusted input:

- URL schemes are **whitelisted**, not blacklisted. `search-ms:`, `ms-msdt:` (Follina) and
  `ms-officecmd:` are delivered exactly this way and the list of dangerous handlers grows.
- Paths are **stat'd first** — a broken link reaches no handler at all.
- A text-ish file opens as a tab; **anything else is revealed in Explorer**, so nothing we did
  executed it. `shell_open_url` re-checks the whitelist itself, so a caller that forgets cannot
  open a handler URL by accident.
- Relative paths anchor to the document's own folder and nothing else: no process CWD (which is
  wherever Explorer launched us), no `PATH`, and **a parent walk is refused rather than resolved**.
  An untitled buffer has no anchor, so relative links do not resolve there.

**Where links end** is the whole difficulty, and the rules are heuristics — say so rather than
pretending otherwise. Trailing sentence punctuation is trimmed; a closing bracket is kept when it
is balanced within the run, so `A_(b)` in a wiki URL survives while `(see http://x)` does not.
A token carrying a URI scheme is refused outright: `ms-msdt:/id` contains a slash and sailed
straight through the path heuristic, and although `link_resolve` would never have opened it, it
rendered **underlined** — advertising a target we would decline. A whitelist on the URL branch does
not help if the path branch picks the same string up.

**`WM_SETCURSOR` is now handled at all**, which it never was — the window class set one `IDC_ARROW`
for the life of the process. That also unblocks the I-beam over text (audit finding F5); the
plumbing is there and only the policy is missing.

### The seam this produced, and what caught it

`links_layout` is the single producer of link geometry: the underline, the glyph colouring, the
hover and the click all read the same `Link_Hit`. That is supposed to make divergence impossible —
and it still shipped a bug, until the test caught it.

The hit-test used `col_at_x`, which **rounds to the nearest caret boundary**, because that is what
click-to-place-caret needs. The underline is drawn from the cell index. Half a cell of shift meant
a link's **first cell was clickable from outside it and its last cell was not clickable at all**.
`cell_at_x` is the inside-the-cell version and now sits beside `col_at_x` with the distinction
written down.

Right function, wrong space — the §6j class exactly, in code written specifically to avoid it. It
was caught only because `linktest` compares the drawn span to the clickable span **at both edges**,
which is the shape §6j says a seam test must have. Sharing one struct was not sufficient; the two
consumers still read it through different transforms.

### Open questions for the next session

Design questions I could not settle alone, in rough priority:

1. **Word wrap is not handled.** A link spanning two visual rows currently gets one `Link_Hit` for
   whatever lands on each row, since `links_layout` scans per visual row — so the halves underline
   independently and each resolves the partial text, which usually fails. Wrapped rows need the
   link detected on the *logical* line and then split into per-row segments. Filter view is
   excluded for the same reason (it renders `filter_lines` through a different path).
2. **Should a link inside a selection still activate on Ctrl+click, or does selection win?**
   Currently the link wins, because the check runs before the caret handling.
3. **Should the underline show without Ctrl?** It is Ctrl-gated now, which keeps the document clean
   and costs nothing, but it also means links are invisible until you know to hold Ctrl. VS Code
   has the same property and people do not discover it.
4. **No binding for `Open Link Under Cursor`.** Worth one once Shift-in-chords lands (F4).
5. **`link_activate` jumps to a column in bytes, not cells** — wrong for a CJK line. Nothing points
   at it today because compiler output is ASCII, but it is inconsistent with the rest of the grid.
6. **Extension list is duplicated.** `TEXT_EXTS` in `links.odin` restates what `install.ps1`
   registers. Two lists that must agree and nothing enforces it.
7. Whether directories should open as a *tab* listing contents rather than revealing in Explorer —
   that edges toward the parked container/tree viewer (§6), so it was left alone.

**Not covered by any test, because this environment cannot inject input:** the Ctrl+hover cursor
change, the actual Ctrl+click gesture, and whether the underline lands where it looks like it
should on screen. `linktest` covers detection, resolution, the scheme whitelist, and the
drawn-vs-clickable span agreement. **A live pass is owed on this feature specifically** — try a
wrapped line, a CJK line, and a path with spaces.

## 6m. Live-use bug pass (2026-07-20)

Wyatt spent a day daily-driving Newtpad and reported a batch of bugs. Four were fixed and
verified this pass; the two biggest (huge-file crash/lockup) were root-caused with evidence but
their fixes are involved enough to want Wyatt's sign-off first, so they are written up here rather
than shipped blind. Three feature requests are captured at the end.

### Fixed and committed

- **Filter banner drawn half under the menu bar (Ctrl+L).** The green `FILTER …` banner sat at
  `CONTENT_TOP − 20`, but the gap between the menu bar and the first content row is only
  `TEXT_MARGIN_Y` (10px), so half of it was hidden under the menu. Added a filter-only top inset
  (`FILTER_BANNER_H`, `doc_update_top_inset`): the row math — baseline, rect, hit-test and row
  count — all add it, so the document shifts down together and the banner gets a clean strip below
  the menu. Set once per frame in both layout sites (main loop + `render_frame`) so draw and
  hit-test agree. Zero unless filtering, so nothing else moves.
- **Markdown `[label](target)` not recognised.** `links_scan` took the whole run as one bogus
  relative path (parens are not delimiters — that is deliberate, so wiki URLs like `/a_(b)`
  survive). Added a markdown branch that pulls the target out of the parens; only it underlines and
  resolves. `linktest` covers URL, path-with-`:line`, and the negative (`[plain](word)`).
- **`smb://host/share/path` not recognised.** Rejected by `has_uri_scheme` (correctly — it is a
  URI, not a path), so it fell through every branch. Detect it explicitly and, in `link_resolve`,
  rewrite to the Windows UNC form `\\host\share\path` (Windows has no `smb:` handler), which then
  flows through the same stat-first path safety as any other path — text-ish opens in a tab,
  anything else reveals in Explorer. `:line` suffix survives the `smb:` colon (drive-letter guard).
- **Drag-select died at the bottom bar.** Dragging a selection down into the find/status strip
  zeroed `mouse_down` unconditionally, killing the drag and its auto-scroll the instant the pointer
  touched the bar — so a selection could never be dragged below the last visible line. Now only a
  *fresh press* in the strip is consumed; an in-progress drag continues, and auto-scroll fires
  across the whole bottom edge (into the bar, or past the window with capture held) instead of only
  the last row's height. **Unverified without a live mouse pass** — this environment can't inject
  drag input. The exact "stop when the mouse is off the screen" wish is still open (see questions).

### Root-caused, NOT yet fixed — the huge-file P0 (needs sign-off)

A background investigation reproduced against real multi-GB files (2.28 GB opened and indexed fine
on both the mmap and copy paths — no crash, no integer overflow; the build is 64-bit so
`int(info.size)` does not truncate at 2^31). Open and the steady frame are already capped
(`pt_line_end_cap`, status caps, O(1) scrollbar). The failures are on *interaction*:

1. **1 GB "lockup" — the viewport/nav scans are uncapped on the main thread.** `doc_scroll`,
   `doc_max_top`, `doc_ensure_cursor_visible`, `doc_scroll_to_fraction` and the cursor-movement
   helpers call the **uncapped** `pt_line_start`/`pt_line_end` (piecetable.odin:327,344), whose cost
   is O(line length). Measured strictly linear: **350 ms per `pt_line_start` at 1 GB** on heap, ~1.7×
   that through the SEH-guarded mmap read plus cold-page disk I/O — so **~0.5–1 s of UI-thread stall
   on every wheel tick / PageUp-Dn / arrow / scrollbar drag** on a long-line file. This is a direct
   violation of the "never freeze on huge files" hard rule. **It requires long lines** (minified
   JSON, a single-line log, long records); a normal short-line 1 GB file does not hit it, and there
   the lockup is more likely the index worker faulting all pages into the working set. Note this is
   almost certainly Wyatt's case: he asked for a horizontal scrollbar, i.e. word wrap is off, and
   the non-wrap scroll path is exactly the uncapped one (the wrap path already bounds by view width).
   **Fix (proposed): make `doc_scroll`/`doc_max_top`/`doc_ensure_cursor_visible`/`scroll_to_fraction`
   step by capped visual rows, the same way `doc_draw`'s `Visible_Iter` already does** — for
   short-line files behaviour is identical; on long lines scrolling then matches what is actually
   drawn (today the renderer shows a long line as capped 8192-byte rows while scroll steps a whole
   logical line, so they already disagree). This is a **navigation-semantics change on pathological
   lines** and touches the one-layout viewport core, which is why it wants sign-off + a headless
   perf/correctness test (extend `colperftest`) rather than a blind edit.

2. **2 GB "crash" — not reproduced; two live hypotheses.** No crashing path was found by inspection
   or headless runs. Most likely: **(a)** the same uncapped-scan stall, ~2× worse plus a ~2 GB mmap
   working set, leaves the app unresponsive long enough to be "not responding"/killed and *perceived*
   as a crash ("almost no resource usage" fits mmap — file-backed pages are standby, not private).
   **(b) The save/autosave path.** `doc_save_err` (doc.odin:638) and the ~2 s **session autosave**
   (`session_save` → `pt_collect` for every *modified* buffer, session.odin:114; gated on `d.modified`,
   which is why a fresh open doesn't hit it) do `pt_collect` **+** `encode_from_utf8` — two full-buffer
   allocations, **~4–6 GB transient for a 2 GB doc — on the main thread**. One accidental keystroke in
   a huge file therefore arms a guaranteed multi-second freeze, and a plausible OOM crash, ~2 s later
   on a timer. This fits "opened fast, then died" better than anything else. **Fix (proposed): move
   `pt_collect`+encode+write off the main thread (or stream to disk) for large buffers**, and/or a
   stopgap size-cap on the periodic autosave backup — but the backup is the only crash-safe copy of
   unsaved edits, so the trade-off (huge dirty buffer loses crash-protection) is Wyatt's call, not a
   blind edit. **To confirm which hypothesis:** does the 2 GB file die ~2 s after you touch/edit it
   (→ save path), or only when you scroll/navigate (→ scan path)? Machine RAM and a crash dump would
   settle it.

### Deferred, needs Wyatt input (not code-ready)

- **Blurry fonts at max zoom.** Not diagnosable without a screenshot. Glyphs are rasterized at the
  exact display px (`fontEmSize = px`, `Glyph_Key.px`) and point-sampled 1:1, so there is no obvious
  scaling blur in the code. Candidates: DirectWrite `.NATURAL` rendering mode (text.odin:904) is
  tuned for small sizes — `.NATURAL_SYMMETRIC` is Microsoft's recommendation for large/scaled text;
  or a sub-pixel quad-alignment issue at large px. Switching the mode affects *all* text and can't be
  verified blind, so it's held for a screenshot + a compare pass.

### Requested features to document (not built)

- **Horizontal scrollbar / horizontal viewport shift** (Wyatt's #1 ask). With word wrap off, long
  lines run off the right edge (clipped at `VISIBLE_COLS`=2048 and the window edge) and there is no
  way to pan right. **Design:** add a per-doc `left_col` (cells); `col_x`/`col_at_x`/`cell_at_x` are
  already the single source of column geometry, so subtracting/adding `left_col` there shifts the
  caret, selection, find rects, links and hit-test together — but `doc_draw` reads the raw line from
  column 0 and would need to skip `left_col` cells (cells ≠ bytes on CJK/tabs), and a new draggable
  horizontal scrollbar widget above the status bar is a fresh chrome seam. This is the exact
  one-layout surface HANDOFF §6j warns is bug-prone, and it can't be GUI-tested here, so it wants a
  dedicated pass with a drawn-vs-clickable seam test and a live loop with Wyatt. Interacts with the
  huge-file scan fix (panning a long line must stay capped).
- **`.csv`/`.db` table-view toggle** (like a markdown edit/preview toggle — note Newtpad has no
  markdown preview yet either, so this is a new "view mode" concept). A parsed, columnized read-only
  view of tabular data with a keystroke back to raw text. `Tab_Kind` already models non-text tabs
  (Settings/Font); a view-mode flag on a text doc is the lighter option. `.db` (SQLite) means a
  reader/parser dependency and edges toward the parked container/viewer plugin work (§6) — probably
  a V2 plugin, whereas `.csv`/`.tsv` table view is plausible V1. Open questions: editable or
  read-only; how wide columns/large tables are handled given the huge-file rules; is this the first
  use of the parked side-panel/view-mode chrome.
- **Tab drag — reorder within the strip, and tear off to a new window.** Reorder is contained
  (`ui_tabs.odin` + the `docs` slot array + MRU). Tear-off-to-new-window is much larger: Newtpad is
  deliberately single-instance with one process owning the session + backups (§6c), so a second
  window is either a second top-level window in the same process (new window/gfx/atlas plumbing) or a
  second process (which the single-instance mutex + shared session explicitly prevent). Reorder is a
  reasonable standalone task; tear-off needs a design decision about the process/window model first.

**Force-wrap long lines — DONE (v0.4.0).** A third layout between all-scroll and
all-wrap: with global wrap off, a line past `WRAP_LONG_CELLS` (1024) wraps to the window
while shorter lines stay single, horizontally-scrollable rows. `eff_wrap_at` decides per
line, **bounded to `RENDER_LINE_CAP`** so viewport/caret nav costs no more than the capped
no-wrap stepping — a multi-GB single line stays a capped no-wrap row and can't freeze
(`scrollperftest` <6ms on 128 MB; the earlier mixed-layout version scanned 256 KB per step
and blew the frame budget — the cap is load-bearing). The iterator carries a `wrapped` flag;
`col_x`/`col_at_x`/`cell_at_x` take a per-row offset so a wrapped row ignores the pan while
the lines around it keep it, and `doc_max_hscroll` excludes wrapped lines. `wraplongtest`
covers it. **Consequence:** a single line longer than `RENDER_LINE_CAP` (~8192 cells) doesn't
wrap — it still uses horizontal scroll (bounded). Raising that limit means making the wrap
decision cheaper than a full backward scan (cache per line), a follow-up. (Links on wrapped
rows are handled correctly as of v0.5.0 — see below.)

**Open questions carried forward (the ones from last night + this pass):**
- The 7 link questions in §6l (wrap-spanning links, selection-vs-Ctrl+click, underline-without-Ctrl,
  a binding for *Open Link Under Cursor*, byte-vs-cell column jump on CJK, the duplicated extension
  list, directories-as-tab-vs-Explorer).
- Drag-select: what should "stop when the mouse is off the screen" mean exactly — keep auto-scrolling
  while held past the edge (standard, what the fix now does), or halt once the pointer leaves the
  window/monitor?
- Huge-file P0: approve the two proposed fixes, and answer the 2 GB "when does it die" question above.

## 6n. Second pass — Wyatt's answers acted on (2026-07-20)

Wyatt answered the §6m open questions and the §6l link questions and said to use my
judgement on the huge-file fixes and the scrollbar. Cut as two releases:
**v0.2.0** (correctness + huge-file P0 + versioning) and **v0.3.0** (horizontal scroll +
remaining link work). Versioning is now real: `src/program/version.odin` is the single
source (`NEWTPAD_VERSION`), shown on the Settings page and by `newtpad --version`;
`release.ps1` builds the release exe, tags `v<version>`, and pushes (a GitHub Release with
the exe attached needs `gh`, which isn't installed — the exe upload is manual for now).

### Shipped this pass (all with a headless guard where testable)

- **Huge-file lockup (P0) — FIXED.** `doc_scroll`/`doc_max_top`/`doc_ensure_cursor_visible`/
  `doc_scroll_to_fraction` now step by capped rows (`row_start_capped`/`next_row_start_capped`/
  `prev_row_start_capped`, all bounded to `RENDER_LINE_CAP`, matching the renderer). Identical
  to before for any line < 8 KB; bounded on long lines. `scrollperftest`: the uncapped
  `pt_line_start` on 512 MB = 1151 ms, capped ops all < 3 ms; short-line scrolling still lands
  on real line starts.
- **Huge-file "2 GB crash" (P0) — mitigated.** The autosave/`session_save` `pt_collect`+write
  of a multi-GB dirty buffer (the prime suspect: multi-second freeze + OOM on the ~2 s timer)
  is now capped at `BACKUP_MAX` (128 MB). Above it a dirty buffer isn't backed up — the tab is
  still recorded (a saved file reopens from disk) and the status bar warns its unsaved edits
  aren't crash-protected. `doc_save_err`'s explicit-save `pt_collect`+encode is still on the
  main thread; streaming/off-thread serialize is the remaining owed work. **Wyatt's note:** the
  2 GB death was "pretty quick" after interaction, which is consistent with either the scan
  stall or this timer — both are now addressed.
- **Horizontal scrolling — DONE** (Wyatt's #1 ask). Per-doc `h_scroll` (cells) mirrored into an
  `H_SCROLL` global that `col_x` subtracts and `col_at_x`/`cell_at_x` add — so caret, selection,
  find, links, draw and hit-test shift through the one column primitive. Shift+wheel pans;
  caret-follow keeps a caret arrowed/typed off the right edge on screen; a draggable bottom
  scrollbar (`hscrollbar_geo` single-sources its draw + drag hit-test). Disabled while wrapping
  or filtering; bounded to the widest *visible* line (no whole-file scan). `hscrolltest` asserts
  drawn column == hit-tested column at both viewport edges across pan offsets, and the thumb
  round-trips. **Live pass owed** (no GUI input here). Known cosmetic cost: the bar overlays the
  bottom ~8 px of the last row rather than reserving a strip. Lines wider than `VISIBLE_COLS`
  (2048 cells) still can't be panned past that — the pre-existing draw clip, now the h-scroll cap.
- **Ctrl+F in filter view — FIXED.** It was bound to `Find_Close` in the find context, so it
  dropped to the viewport; now `Find_Open` (which also leaves filter mode and focuses the query).
  Escape still closes.
- **Link column jump on CJK (§6l Q5) — FIXED.** The `:line:col` jump added col−1 *bytes*; now it
  maps the 1-based *cell* column (what the status bar shows) through the line's glyph widths.
  `link_activate` takes the text pipeline.
- **Relative directory links (§6l Q7) — confirmed + tested.** `./dir` / `.\dir` resolve against
  the document folder and reveal in Explorer (never opened as a tab). `linktest` covers it.
- **One extension list (§6l Q6) — DONE.** `text_exts.txt` at the repo root is the single source:
  `links.odin` `#load`s it at compile time, `install.ps1` reads it at run time. The two
  hand-maintained copies that had drifted are gone.
- **Show-links setting (§6l Q3) — DONE.** Settings > Show links: On Ctrl (default) / Always
  underlined / Always tinted (colour, no underline). Activation stays Ctrl+click. Persisted.
- **Markdown + smb links, filter banner, drag-select** — from the first pass, all in v0.2.0.

### Still open (Wyatt wants these; deferred with a plan, not code)

- **Links spanning wrapped lines (§6l Q1) — DONE (v0.5.0).** `links_layout` scans a wrapped
  line's link on the *logical* line (once, cached across its rows) and splits it into per-row
  segments; `Link_Hit` now carries a row-relative draw span (`span_start`/`span_len`) decoupled
  from the full resolve target (`text`+`link`), plus a `wrapped` flag so the underline and click
  hit-test use the row's own offset. `linktest` plants a URL that char-breaks across three
  wrapped rows and checks the segments cover it and each resolves whole. Live pass still worth it.
- **Blurry text at high *zoom* — FIXED (v0.6.0).** It was ClearType subpixel fringing magnified:
  the swapchain is `SCALING_NONE` (1:1) and glyphs rasterize at the exact px, so it was never
  scaling blur — the 3-channel `CLEARTYPE_3x1` coverage's coloured subpixels read as soft/chromatic
  when a glyph is large. Now the same ClearType coverage is **averaged to one grayscale value**
  (`glyph_get`), the shader samples one channel and straight-alpha-blends (was dual-source), and the
  rendering mode is `NATURAL_SYMMETRIC`. Note: asking DirectWrite for an `ALIASED_1x1` texture under
  a ClearType rendering mode returns an *empty* glyph — the averaging trick is why this stays on the
  working `CLEARTYPE_3x1` path. `blurtest` compiles the shaders and checks glyphs rasterize inked
  16px–200px (headless — the look still wants a live eye). Also **Ctrl+wheel now scrolls** (Ctrl is
  the link-highlight modifier); zoom moved to Ctrl+= / Ctrl+- / Ctrl+0 and Settings. (§6l Q2 "selection vs
  link" and Q4 "a binding for Open Link Under Cursor" — Wyatt: keep link-wins; make the binding
  choosable once user keybind customization exists, which is separate future work.)

## 6o. Four-in-one-pass batch (2026-07-20, v0.7.0)

Wyatt asked for all four remaining options in one pass to bug-hunt the next day. All shipped
in v0.7.0; the two GUI-feel ones want a live pass (headless can't inject drags or judge a grid).

- **Streamed save (P1 data-safety) — DONE.** `doc_save_err` streamed in rune-aligned 1 MB chunks
  instead of `pt_collect` + `encode_from_utf8` (two whole-buffer allocs, the multi-GB OOM). UTF-8
  writes buffer bytes directly; other encodings transcode a chunk at a time and free it, so the
  peak is one chunk. New `Atomic_Write` begin/write/commit in `file.odin` (`file_write_atomic` is
  now a one-chunk wrapper, same `ReplaceFileW` durability); `encode_body_from_utf8` / `encoding_bom`
  / `utf8_complete_len` in `base`. `savestreamtest` proves byte-identical output vs the whole-buffer
  encoder across the 1 MB boundary for UTF-8/16LE/16BE/CP1252 with multibyte runes straddling it.
- **Tab drag to reorder — DONE (live pass owed).** Press a tab and drag; it bubbles past neighbours
  (adjacent swaps) so the active/highlighted tab follows the cursor, no floating render. `app_swap_tabs`
  swaps two slots' docs and remaps `active` + `mru` (both slot indices; the watcher's per-doc gen
  check discards a stale in-flight result). `tabreordertest` covers the bookkeeping. Tear-off-to-a-
  new-window still deferred (fights single-instance).
- **CSV/TSV table view (Ctrl+T) — DONE (live pass owed).** `table.odin`: toggle to a read-only
  columnized grid; bounded (only visible rows parsed, only their fields set column widths, so a
  multi-GB CSV is fine). Delimiter chosen on turn-on (tab for .tsv, else majority of the first line);
  Shift+wheel pans columns; header row banded when the file's first line is on screen. v1 limits:
  read-only, quotes parse within a line but not across a newline, columns past the window clip.
  `csvtest` covers the field parser.
- **Idle CPU — DONE.** The loop blocked at vsync (a pinned core). It now `MsgWaitForMultipleObjectsEx`
  (QS_ALLINPUT) when idle — waking instantly on input/events — spinning only for a held drag
  auto-scrolling past an edge, polling every 200 ms while a worker publishes and every 1 s otherwise
  (so a disk change still surfaces within the watcher's cadence). Hover/Ctrl-highlight still update
  because a move or Ctrl press is itself a waking message. **Can't be verified headlessly** — watch
  for any input lag or a stale frame after a background change during Wyatt's pass.

## 6p. Markdown views + table editing (2026-07-20, v0.8.0)

Wyatt asked for a markdown viewer/editor toggle with a live side-by-side split ("rich as
feasible"), then a batch of table fixes after live-driving the grid. All shipped; the visual
pieces (split layout, in-cell editing feel) want Wyatt's live pass.

- **Markdown preview + split (Ctrl+M) — DONE.** `markdown.odin`: `Md_Mode {Off, Preview, Split}`,
  cycled by Ctrl+M (and the View menu). Preview replaces the text pass with a line-based rendered
  view; Split draws the editor on the left and a live preview on the right of a divider
  (`doc_editor_right`, `MD_SPLIT_FRAC 0.5`), each with its own scroll (`md_top`, wheel routes to
  the half under the cursor). Inline parser (`md_inline`) handles `**`/`__` bold (synthetic, drawn
  twice offset a texel — no bold face in the atlas), `*`/`_` italic (tint), `` ` `` code, and
  `[label](url)` links; block level does headings, rules, block-quotes, lists, and table rows.
  `mdtest` covers the block classifiers and the inline parser (rendering itself needs a live eye).
- **Table view menu + palette — DONE.** Ctrl+T (Toggle Table View) and Ctrl+M (Toggle Markdown
  Preview) are in the View menu with their chords and in the palette, so neither is undiscoverable.
  Menu predicates `is_table` / `is_md_view` check/enable the rows.
- **Table columns no longer shift on scroll — DONE.** Column widths come from a one-time sample of
  the first `TABLE_SAMPLE` (500) rows (`table_compute_widths`), cached in `doc.table_widths`, not
  recomputed from the currently-visible rows — so scrolling a wider header off-screen and narrower
  data in no longer reflows the grid. Recomputed on open and after a cell edit.
- **Links inside table cells (Ctrl+click) — DONE.** Cells sit at arbitrary column x's, not the
  uniform text grid, so raw-line link detection lit the whole row. `table_links` positions each
  link in pixels to match `table_draw`'s layout and `table_link_hit` is a pixel-rect test; Ctrl+hover
  shows the hand and Ctrl+click activates only the link under the pointer.
- **Edit cells in place — DONE (live pass owed).** Click a cell to edit it: the buffer draws over
  the cell with a caret + highlight box, keeping the grid's exact look. Enter/Tab commit (Tab steps
  to the next cell), Esc cancels, click-away and scroll commit. The commit splices only the edited
  field's raw byte span (`csv_field_ranges`, quote-aware) with the re-serialized value
  (`csv_serialize`, quotes only when needed) through the document's undo as one step
  (`doc_replace_range`), then re-fits columns. An external reload mid-edit drops the pending edit so
  a commit never writes at a stale offset. `tablecellstest` covers the range parser, the serializer,
  and the full replace-a-field splice.

## 6q. Live-use fixes on the 0.8.0 batch (2026-07-20, v0.8.1)

Wyatt drove the 0.8.0 build and reported three things the same evening; all fixed.

- **Markdown Split showed one pane on top of the other, unreadable — FIXED.** The editor pass
  draws full window width and there is no scissor rect, so in Split its lines ran *under* the
  right-half preview. Now the right half `[er,w]x[pvtop,pvbot]` is painted back to the background
  before the divider + preview draw, giving two clean side-by-side panes. **Scroll is now shared:**
  both panes render from `doc.top` (the separate `md_top` and the `md_scroll_*` helpers are gone),
  and the preview's wheel and scrollbar drive `doc.top` too, so the halves stay anchored to the same
  source line. Divider position is the single `doc_editor_right(doc,w)` used by the editor scrollbar,
  the read-only-consume boundary, and the preview's `x0`. Needs a live eye on the visual result.
- **A stationary press highlighted lines and scrolled — FIXED.** The `mouse_down` branch treated
  any held button as an active drag: it re-extended the selection and auto-scrolled every frame, so
  holding still (especially near an edge) ran away. A selection drag now begins only once the pointer
  moves past `DRAG_SLOP` (3 px, DPI-scaled) from the press (`press_x/press_y`, `sel_dragging`); once
  dragging it stays dragging, so holding at an edge still auto-scrolls. A plain press-and-hold does
  nothing. Re-armed on every press.
- **Ctrl+T / Ctrl+M worked on any file — now gated by type.** Table view only opens on delimited
  files (`.csv/.tsv/.tab/.psv`), a markdown view only on markdown files (`.md` family) — but a
  new/**untitled** buffer (empty path) is allowed into either, since its type isn't decided yet
  (`doc_is_tabular` / `doc_is_markdownish` / `doc_can_table` / `doc_can_markdown` in doc.odin). The
  gate is in `command_dispatch`, so the hotkey, palette, and menu click all honour it; the menu rows
  grey out and the palette hides the command. **Toggling a mode OFF is always allowed**, so a file
  saved to a new extension while in a view can never get stuck in it.

### Red-team of the 0.8.x view features (2026-07-20)

A devils-advocate pass over the four view features (editable cells, split, drag threshold,
type gate) found one blocking bug and one cosmetic-but-real geometry bug; both fixed before
tagging 0.8.1. The other two verdicts were SURVIVES.

- **FATAL — table view was not actually read-only. FIXED.** Only *typed characters* were blocked
  in table view; every key that resolves to a command (Backspace, Delete, Enter, Cut, Paste, Undo,
  Redo) fell through to `command_dispatch` in the **editor** context and mutated the buffer at
  `doc.cursor` — a stale offset carried over from text view, because entering table view never
  resets the caret. The grid redraws from `doc.top`, so the edit was invisible: the "read-only"
  grid silently corrupted the CSV at an unrelated place. Fix: `command_mutates_doc(cmd)` + a guard
  at the top of `command_dispatch` that drops every mutating command while `doc.table` is set
  (the grid's only write is `table_edit_commit`'s single-field splice). This also closes the
  mid-edit hazard where an Undo/Paste shrank the buffer under an open cell edit and staled its
  captured span. `doc_replace_range` also clamps its range now (defence in depth — the piece tree
  already guards out-of-range `pt_delete`/`pt_insert` internally, so the hypothesised *crash* was
  not actually reachable, but a misplaced splice would have been). `tablereadonlytest` guards the
  classification and the clamp; falsified by removing `.Backspace` from the set and watching it fail.
- **Split hscrollbar bled over the preview. FIXED.** `hscrollbar_geo` was built from the full window
  width, so a long editor line ran its track and drag-mapping across the preview pane. Now both the
  draw and the hit-test pass `doc_editor_right` as the width, so it stays in the editor half.
- **Double-click-then-drag doesn't extend by word (SURVIVES, pre-existing).** The drag branch was
  already gated `mouse_count == 1` before the slop fix, so this never worked — not a regression from
  0.8.1. Minor UX nicety; left for later (would need word/line-granular extension).
- **Type gate edges (SURVIVES, cosmetic).** A saved file with *no extension* can't enter table view
  (only untitled buffers with an empty path are unrestricted); and a view persists after Save-As
  changes the type (still toggleable off, just not back on). Neither loses data.

## 6r. Logging + crash suite (2026-07-21, v0.9.0)

A comprehensive logging/debug layer so crashes and "random" bugs come with evidence. Three
pieces across the layers; the crash path is proven end-to-end by `crashtest` (below), but a
real save-on-crash with open tabs is only exercisable live.

- **`base/log.odin` — always-on ring logger.** A fixed 1024-line in-memory ring (`LOG_RING`,
  `LOG_LINE_MAX` 240 B/line) plus an optional sink. The ring *is* the breadcrumb trail; a crash
  report folds it in so a bug arrives with the sequence that produced it. Allocation-free hot path
  (format into a stack buffer, copy into the ring under a short mutex), safe from worker threads.
  Levels Debug/Info/Warn/Error; base stays filesystem/Win32-free (sink injected like `safe_copy`).
- **`platform/crash.odin` — the safety net.** `SetUnhandledExceptionFilter` → on a hard fault:
  (1) write a `.dmp` **minidump** (dbghelp, links automatically) *first*, before any log/alloc, so
  nothing downstream can cost us the forensics; (2) log the fault; (3) **save the user's work** via
  an injected hook; (4) write a `.txt` report — exception name/address **symbolized** when a PDB is
  present (debug build resolves e.g. `main::test_mode_dispatch +0x…`), a backtrace, and the log
  ring; (5) a friendly message box (suppressible via `crash_set_silent` for tests). Runs without an
  Odin context and can't trust the heap, so it leans on stack buffers + pure Win32. Re-entrancy
  guarded. Reports land in `%APPDATA%\Newtpad\crashes\`.
- **`program/diag.odin` — the wiring.** `diag_init` arms the logger with a **file sink**
  (`%APPDATA%\Newtpad\logs\newtpad.log`, append, rolled to `.old` past 2 MB) and installs the crash
  handler with `on_fatal = session_save(app, sweep=false)` — a crash must never sweep backups.
  **Odin panics/asserts route through the same path:** `context.assertion_failure_proc` (set on
  main's context so it flows down the whole loop) logs the reason and `intrinsics.trap()`s; the
  trap's illegal-instruction fault lands in the crash filter, so a panic gets the identical dump +
  report + save as an access violation. Every dispatched command drops a breadcrumb (`diag_cmd`).
- **Still to do (noted, not built):** a live debug overlay (frame time / doc state — GUI, can't be
  headless-tested), a "Copy Diagnostics" command, and a hang watchdog for the frozen-frame class.
  Symbolized offline analysis of a *release* `.dmp` needs the release PDB archived per version.

### Verifying the crash suite
- `logtest` — ring level-gating, oldest-first dump, wrap-around retention. Pure, headless.
- `crashtest <null|panic|assert|oob>` — **triggers a real fault** and confirms the whole path:
  silent (no dialog), writes a real `.dmp` + `.txt`, saves. The process then dies with the fault,
  so the harness checks the files exist and the exit code is the exception (0xC0000005 for `null`,
  0xC000001D for the trap-based panic/assert). **Set `NEWTPAD_SESSION_DIR` first** so artifacts land
  in a temp dir. Verified 2026-07-21: all four kinds produced a ~1.4 MB dump + a report with the
  faulting frame symbolized and the breadcrumb trail intact.

## 6s. Live-use bug batch 1 (2026-07-25, branch `fix/live-bug-batch-1`)

Six bugs Wyatt reported from daily-driving 0.9.0. Design in
`docs/superpowers/specs/2026-07-24-bug-batch-1-design.md`, task plan in
`docs/superpowers/plans/2026-07-24-bug-batch-1.md`. The four *features* from the same report
(Alt+arrow line move, drag-and-drop open, per-file-family view memory, resizable split) are
deliberately deferred to a second branch.

**Two of the six were the same seam** — `visible_next`, the capped line iterator every screen pass
reads. That is the third time this shape has produced multiple bugs (see §6j), and it is why the
fixes went in at the iterator rather than at the symptoms.

- **Bug 2, phantom trailing row.** `next_row_start_capped` returned `length` for two different
  facts: "the next row starts at `length`" (true after a trailing newline, where a final empty row
  legitimately renders) and "there is no next row" (true at EOF with no newline). So every buffer
  without a trailing newline — i.e. **every scratch buffer** — emitted a phantom row at
  `[length, length]`, and because the caret loop assigns on *every* matching row, the phantom
  overwrote the real hit. Caret one row below the text at column 0, never following it. Now
  `(start, ok)`, propagated through `next_visual_row` / `eff_next_row` and their four walkers.
  Watch out: `visible_next`'s wrap branch has its own inline EOF logic and never calls
  `eff_next_row`, so a test written against the iterator cannot exercise the stepper.
- **Bug 4, CRLF phantom cell.** A row is `[start, end)` with `end` at the LF, so on CRLF it held the
  trailing CR — and only the *text draw* stripped it. `visible_next` now reports `vis_end` (backed by
  `base.pt_row_vis_end`), consumed by the caret, hit-test, selection, link scan and h-scroll width.
  **CRLF is atomic for the caret** (Wyatt approved): `End` stops on the content end, the arrows cross
  the pair in one step, and one Delete or Backspace at a break consumes the whole pair. That last
  part was missed on the first pass: making `End` land on the CR silently changed what `doc_delete_fwd`
  does, so Delete removed only the CR, the document still rendered as two lines (the keystroke looked
  dead), and a lone LF went to disk in a CRLF file. All five consumers now share `base.pt_crlf_at`.
  `pt_row_vis_end` strips only a genuine pair — `line_end` is also true at EOF and at a synthetic
  `RENDER_LINE_CAP` boundary, and stripping there made `End`/click stop at one offset while
  `Ctrl+End` reached another.
  *Diagnosis correction worth keeping:* of the four symptoms Wyatt reported, only the positional ones
  (caret past EOL, selection extent, click clamp) reproduced. `plat.text_cells` is literally
  `text_cell_width` summed, and CR measures 0 cells, so "wrap breaks one column early" did not
  reproduce and "Col reads one too high" was never established (`doc_cursor_col` measures
  line-start→cursor and never touches the CR). **If a wrap-width issue shows up again it is a
  different bug.** C0 controls are now in `plat.is_zero_width` so that zero is true by construction
  rather than a DirectWrite accident, and the untestable wrap-budget skip that assumed otherwise is
  gone.
- **Bug 10, word nav asymmetry.** Ctrl+Right landed on word *ends*, Ctrl+Left on word *starts*. New
  `base/words.odin`: three classes (word / punct / space), both directions landing on token starts.
  It lives in `base` because the old predicate was file-private in `package main` where `odin test`
  could not reach it — which is why the asymmetry had no test. A line break is whitespace and is
  crossed, not stopped on. Non-ASCII punctuation still classes as a word character (needs rune
  decoding in the nav loop); recorded as an accepted limitation.
- **Bug 5, `(no matches)` flicker.** Every edit clears the match arrays and restarts the worker, and
  the status text tested only `len(matches) == 0`. Now a sticky last-published count shown while
  `search_running`. The reset belongs in the four *query-edit* paths only — `find_recompute` is also
  called by replace, so resetting there wipes the value that stops the flicker. And the sticky copy
  goes *after* `find_merge`'s jump block, or `f.current` is still -1 and the bar reads `(0/N)`.
  The test fixture must exceed `SEARCH_SYNC_MAX` (256 KiB) or the search runs inline and the
  assertion passes with the bug present.
- **Bug 3, Ctrl+H spacing.** The caret now marks the focused field and reserves nothing in the other.
  The first attempt gave it a fixed-width slot in both states, which made both agree at *two* spaces
  — the exact string from the bug report. The accepted trade: the count shifts one cell when focus
  moves. **No automated test, by Wyatt's decision** — asserting on glyph advances would test
  DirectWrite's metrics, not our layout.
- **Bug 8, markdown table columns.** Was: each row advanced `x` by its own cell widths, so columns
  could not line up by construction; the separator row was skipped instead of becoming a rule; and
  `strings.trim(line, "| ")` ate empty leading cells. Now a two-pass measure **cached per table
  block**, keyed on `{start, end, revision}`, four slots round-robin. Widths are a property of the
  block, not of the visible rows — measuring from visible rows makes them a function of scroll
  position, which Wyatt rejected outright. Hard-won details:
  - Bound both scans from the **entry point**, never from the moving `start`: `start - q` is
    invariantly zero (the loop assigns both), so a guard written that way is dead and the walk runs
    to byte 0 through the *uncapped* `pt_line_start`.
  - Derive `oversize` from the **window** (`trunc_back || trunc_fwd || (end-start) > budget ||
    total_rows > cap`), not from which guard fired. Deriving it from the guards made the flag — and
    therefore every column width — depend on where the viewport entered the block, which is the
    scroll shift the design exists to prevent. The same trap recurs in the row dimension.
  - Bound **iterations** as well as bytes: each scanned row costs two fixed 4 KB `pt_read`s
    regardless of row length, so a byte budget alone does not bound the work.
  - A non-line-start entry is forced oversize: `markdown_draw` walks a `>RENDER_LINE_CAP` line in
    capped segments, so `p` is not always a line start.
- **`Document.revision`** (new) is the cache key: monotonic, bumped in `push_undo` *before* the
  `doc.batch` early return. The comment claiming "every edit path routes through here" was **false** —
  `apply_snapshot`, `doc_absorb_append`, `doc_reload` and `doc_recover_from_fault` all bypass it and
  now bump directly. `doc_reload` replaces the whole `Document`, so it carries the old value forward
  and bumps rather than resetting to zero.

**The lesson this batch adds to §6j.** Not just "test the seam" — **confirm the symptom before
designing its fix.** Two of the six symptoms did not reproduce as reported, and the code written for
them shipped with assertions that passed either way. One line measuring the CR's cell width up front
would have removed nine lines of code and a round of review. Relatedly, three separate tests in this
batch could not fail as first written: one reused a `Document` so the cache short-circuited the very
property under test, one compared the two word-nav walks index-for-index (structurally impossible),
and one used a fixture below the async search threshold. **A test written from a plan is not a test
until it has been watched failing.**

**Owed, not done:** Wyatt's live pass on all six symptoms (this environment cannot inject GUI input);
the visual check on bug 3; and a real ≥100k-row pipe-delimited log in Split markdown mode with
keystroke frame timing, to confirm `MD_TABLE_MAX_ROWS = 1024` is the right number.

**Note:** release is now ~1.10 MB (was 0.87 MB at 0.9.0). `test_modes.odin` still ships in the
release binary and this batch added ~730 lines to it — the §5 debt item "gate the harness behind a
build flag" is now the largest single contributor to binary size.

## 6t. Live-feature batch 2 (2026-07-25, branch `feat/live-feature-batch-2`, v0.11.0)

The four *features* §6s deferred from the 0.9.0 live-use report, plus the prerequisite Enter/`doc.eol`
fix §6s's scope note called out. Design in `docs/superpowers/specs/2026-07-25-feature-batch-2-design.md`,
plan in `docs/superpowers/plans/2026-07-25-feature-batch-2.md`, per-task briefs/reports in
`.superpowers/sdd/task-{1..5}-{brief,report}.md`.

- **Enter writes the document's own line ending (prerequisite, task 1).** `doc_insert_newline` wrote a
  bare LF regardless of `doc.eol`, so every Enter in a CRLF file mixed the file's own endings, and
  since `doc.eol` is detected only at open, the status bar kept claiming CRLF while the bytes drifted
  to mixed. Flagged, not assumed, as priority-1 correctness and a hard prerequisite for task 2's
  terminator rule below — a line move that preserves terminator identity is meaningless if the newline
  it moved was already wrong.
- **Alt+Up/Alt+Down move the selected range (task 2).** One undo per press, no-op at the first/last
  line, byte-preserving. The real design work was the **terminator model**: carrying each line's own
  terminator forced synthesizing one when the piece landing first was the unterminated last line, and
  synthesis wrote `doc.eol` over a break the user never touched — on a `.Mixed` document that silently
  converted a CRLF to an LF elsewhere in the file. Terminators now keep their byte positions and the
  *lines* swap between them, so nothing is ever synthesized. Four scans plus a full-line temp
  alloc/copy/insert were uncapped; now bounded by `MOVE_LINE_BUDGET` (2 MB) with a bail — not a
  truncation — on a cap hit, since reverting the bail while keeping the capped scans corrupts the
  buffer. Table view is read-only, so line move joined `command_mutates_doc`'s guard list (a fixed,
  silent CSV-corruption path).
- **Files dropped onto the window open as tabs (task 3).** Reuses the existing `WM_COPYDATA`
  open-paths queue rather than standing up a second one; `app_consume_open_requests` is the one path
  both the frame loop and `droptest` drive. Fixed along the way: `DragQueryFileW` truncates an
  overlong path silently with no way to detect it from the return value, so `wbuf` (sized in wide
  chars, where `OPEN_PATH_MAX` bounds UTF-8 bytes) now queries the true length first and skips rather
  than opening a shorter, wrong path. Also fixed: `on_drop_files` called `runtime.default_context()`
  inside a window procedure, which silently discards `context.assertion_failure_proc` — the
  `diag_assert_fail` hook `main()` installs to route panics through the crash reporter — so a panic in
  that handler would have bypassed crash reporting entirely. **Same latent gap flagged, not fixed, in
  `on_resize`/`on_dpi`** (main.odin): both call `default_context()` and never restore the assertion
  hook.
- **The Markdown Split divider is draggable (task 4).** `doc_editor_right` stays the sole source of the
  split x (grep-confirmed repo-wide); `Settings.split_frac` is one global fraction, not per-file, per
  Wyatt's call. Three clamps (load, save, drag), `settings_save` fires on mouse-up only (not per
  frame). Fixed: `md_divider_rect` spanned the full window height below the chrome with no upper
  y-bound on the hit-test, so in Split mode a press in the find/status bar strip at the divider's x
  started a spurious drag and settings save — that strip had never been interactive before (the quad
  was decorative). The rect now stops at `winh - doc_bottom_bar_h(doc)`, tracking the find bar being
  open, and both the hit-test and the draw read the same rect fields.
- **Per-family view memory (task 5, this pass).** Wyatt's complaint: switch a `.md` to Split, open
  another `.md`, and it comes back plain. His call: one remembered default **per family** (markdown ->
  Off/Preview/Split, tabular -> Off/Table), learned implicitly from the last view toggled, with a
  `remember_views` Settings toggle that turns "learn" into "pin." Three new `Settings` fields
  (`md_default`, `table_default`, `remember_views`; `md_default` range-checked on load exactly like
  `link_style`/`font_style` — an out-of-range value degrades to `.Off`, never an invalid enum), three
  appended `SETTINGS_ROWS` (appended, not inserted — the value display is an index-based `switch i`
  against that array), and `app_apply_view_defaults(a, doc)`.
  - **The fresh-open/session-restore seam, checked before wiring anything up:** `app_open_path`
    (dialog, command-line arg, drag-drop, link-open — every route in main.odin/links.odin) is the one
    fresh-open entry point, and it alone now calls `app_apply_view_defaults` after `doc_open` succeeds.
    `session_restore` builds its Documents directly via `doc_open`/`doc_from_content` and calls neither
    `app_open_path` nor `app_apply_view_defaults` — the two paths already didn't share code, so no
    opt-out flag was needed. Sabotage-tested: wiring the call into `session_restore`'s restore loop
    made the restore assertion in `viewmemtest` fail exactly as expected (a restored `.md` tab flipped
    to the family default instead of staying as left); reverted before commit.
  - **Finding, not fixed — logged here as debt:** `session.txt` does not persist `md_mode`/`table` per
    tab today (only `wrap` is). A restored tab's view always comes back `.Off`/`false` regardless of
    what it was before the restart, independent of this feature. `viewmemtest`'s restore assertion
    therefore proves the property that actually matters — `app_apply_view_defaults` is unreachable from
    the restore path, so it can never overwrite a per-tab value — rather than a genuinely round-tripped
    one. Persisting `md_mode`/`table` in the session format is separate, future work; this task's
    protection holds either way.
  - Deliberately **not** wired into `app_new_scratch`: an untitled buffer's path is `""`, and
    `doc_is_markdownish("")`/`doc_is_tabular("")` both return true ("don't limit an unnamed buffer" —
    see doc.odin), so applying the family default there would silently open every new blank tab in
    Split/Table whenever a default was set, before the buffer has a file type at all. Family defaults
    apply only where the family is actually known: a path with an extension.

**Owed, not done:** Wyatt's live pass (Alt+arrow with real auto-repeat; an Explorer drag of several
files and of a folder; dragging the divider and confirming it survives a restart; opening a `.md`
after leaving the previous one in Split — this environment cannot inject GUI input). The
`on_resize`/`on_dpi` `default_context()` gap flagged under task 3. Persisting `md_mode`/`table` per tab
in the session format (task 5 finding above). The project-wide forgotten-feature audit that follows
this batch, per Wyatt's decision to keep it a separate written report rather than fold it in here.

**Found by the whole-branch review, recorded rather than fixed:**

- **Paste still writes clipboard bytes verbatim** (`commands.odin`). The Windows clipboard is CRLF by
  convention, so pasting multi-line text into an LF file produces exactly the silent line-ending
  mixing task 0 was justified by — via the most common way multi-line text enters a buffer. Task 0's
  sweep judged paste "correctly left alone" on the grounds that a paste should preserve what was
  copied. Defensible, but it is the opposite conclusion from task 0 on the same harm, so it is
  written down here rather than left as an undocumented split decision.
- **`doc_reload` loses the view.** It rebuilds via `doc_open` preserving `wrap` but not
  `md_mode`/`table`, so an external-change reload silently resets a tab's view. Pre-existing, but this
  batch makes it visible: with `md_default = .Split`, a reload now disagrees with what a fresh open of
  the same file would do.
- **`test_modes.odin` grew ~600 more lines** (five new modes). §6s already flagged it as the largest
  single contributor to release binary size, since it is `package main` and ships in the release exe.
  Gating the harness behind a build flag is now the highest-value size item by a wide margin.
- **Six test modes wrote real user state.** `splittest`, `viewmemtest`, `settingstest`, `sessiontest`,
  `diskstamptest` and `sessionlosstest` all wrote to `session_dir()`, which falls back to the real
  per-user Newtpad folder under `%APPDATA%` — so running any of them bare destroyed real settings and
  the session store including unsaved-tab backups. They now refuse to run without
  `NEWTPAD_SESSION_DIR`. A documented constraint that nothing enforced was not a constraint.

**Out of scope, confirmed still out:** rebindable keys, a duplicate-line command (offered and
declined), per-family split fractions, opening a folder's contents.

## 6u. Next up — the feature audit and the batch plan (2026-07-25)

After batches 1 and 2 shipped (§6s, §6t), Wyatt asked for a sweep of the whole tree for features
that were promised and never delivered. The result is
[docs/2026-07-25-forgotten-feature-audit.md](docs/2026-07-25-forgotten-feature-audit.md). **Read it
before starting anything below** — it is the evidence, this section is only the plan.

**The audit's first pass was wrong in a way worth remembering.** It swept for `TODO` markers and
deferred-work comments, which by construction cannot find a feature nobody ever started — and nobody
leaves a TODO for work they never began. Reading `research/demand-side-feature-research.md` and
CLAUDE.md's product principles *as commitments* is what actually surfaced the gaps. The largest:

- **There is no syntax highlighting at all.** Zero lexers; every "highlight" in the tree is a
  find-match or selection rectangle; `doc_draw` paints every byte of every file one colour. CLAUDE.md
  states lex/highlight as a hard rule and the viewport-first machinery was built to serve it.
- **Column/block editing was V1 decision #1** (research §G, the "consensus #1 gap" flagged by 4 of 6
  research lenses) and was never started.
- **Themes, rebindable keys and an embedded installer** are all named in CLAUDE.md's product
  principles and none exist. 107 hardcoded colour literals across 14 files.
- Logging *is* real (`%APPDATA%\Newtpad\logs\newtpad.log`, on by default since 0.9.0) — it is simply
  undiscoverable, with no command or menu entry.

### Decisions taken with Wyatt, 2026-07-25 — do not relitigate

1. **Theme model first, then syntax highlighting.** Highlighting introduces ~5 new colour roles per
   format; if themes come after, every one is hardcoded and then migrated. The colour model lands
   first so lexers emit *role names*, never RGB. (The audit's own suggested order had this backwards;
   this supersedes it.)
2. **Column editing = rectangular select + edit.** Alt+drag or Ctrl+Shift+arrows makes a rectangle;
   typing replaces across every row; Backspace/Delete work across it; a zero-width rectangle acts as N
   carets in one column so lines can be prefixed; copy/paste handles the block as rows. **Ctrl+D
   select-next-occurrence is explicitly out** — that is the multi-cursor work research §G deferred to
   V2.
3. **Installer: build it unsigned but signing-ready.** A real self-contained installer (no PowerShell
   execution policy, proper uninstall entry) plus a release script with the signing step stubbed and
   documented, so it becomes one command the day a certificate exists. **Signing itself is blocked on
   Wyatt** — it needs a purchased code-signing certificate (OV cert, or Azure Trusted Signing). Claude
   cannot produce one, and must never handle a certificate password.

### Batch plan

| Batch | Contents |
|---|---|
| **3** | Colour model + themes — the foundation; must precede highlighting |
| **4** | Syntax highlighting — lexers emitting theme roles |
| **5** | Column/block editing |
| **6** | Session persists `md_mode`/`table`; `doc_reload` keeps the view; the `on_resize`/`on_dpi` crash-reporter fix; an "Open Logs Folder" command; encoding commands in the menus |
| **7** | Ship-readiness: real installer, signing pipeline, gate `test_modes.odin` behind a build flag, glyph-atlas eviction |
| **8** | Tier-3 wins: rebindable keys, tab stops, sort/dedupe lines, keyword→colour rules, bookmarks, scrollbar match marks |

Each batch: spec in `docs/superpowers/specs/`, plan in `docs/superpowers/plans/`, executed one task at
a time with a fresh implementer and a review per task, then Wyatt's live pass. That loop caught a
data-integrity regression in each of the last two batches; do not skip the review round.

### Batch 3 design, as agreed

- `program/theme.odin`: a `Color_Role` enum covering every semantic slot, and
  `Theme :: [Color_Role][4]f32` — a **total array over the enum**, so a new role cannot be forgotten.
  Same compiler-enforced pattern as `[Command_Id]Command`, with a matching `#assert`. A global
  `g_theme` read by array index keeps the per-row draw cost to an index, not a lookup.
- **Roles** come from the existing 107 literals (text, caret, selection, find-match, gutter,
  scrollbar, tab active/inactive, menu, palette, status, link, the ten `MD_*`, table, history,
  divider) **plus the syntax roles batch 4 will need** — keyword, string, number, comment, type,
  punctuation. Declaring those now is the entire reason this batch goes first.
- `markdown.odin` already has the right shape (`MD_TEXT`, `MD_HEAD`, `MD_CODE`…) — named roles, just
  compile-time and per-file. Generalise that; do not invent a second pattern.
- **Theme files** at `%APPDATA%\Newtpad\themes\*.theme`, `role #rrggbb` lines — the same key/value
  shape as `settings.txt`, unknown keys ignored, so old and new builds interoperate. One Settings row
  to pick a theme. **Not** a colour picker per role; that is the "fight options" line.
- **Ship a light theme, not only the current dark one.** Building dark alone proves nothing — a light
  background is what exposes every colour that silently assumed dark (muted greys that vanish,
  overlays tuned against a dark base). It is the test that can actually fail.
- **Testing:** headless `themetest` — every role set in every built-in theme (no zero-value black
  holes), file round-trip, unknown role ignored, malformed colour degrades rather than corrupting.
  Plus the compile-time `#assert` on the array length.

### Repo state at handoff

`main` @ 0.11.0, working tree clean, both feature branches merged (`fix/live-bug-batch-1`,
`feat/live-feature-batch-2` — safe to delete). The installed binary at
`%LOCALAPPDATA%\Newtpad\newtpad.exe` is the merged build. **`main` is ~68 commits ahead of
`origin/main` — nothing has been pushed.**

**Live pass still owed** on batch 2: Alt+arrow with real auto-repeat, an Explorer drag of several
files and of a folder, dragging the split divider and confirming it survives a restart, and opening a
`.md` after leaving the previous one in Split. This environment cannot inject GUI input, so those are
Wyatt's to confirm.

## 6v. Colour model and themes (2026-07-25, v0.12.0, branch `feat/theme-model`)

Batch 3 of the six in §6u, and the first of them to ship. Themes are named in CLAUDE.md principle 4 and
had never existed: 107 hardcoded colour literals across 14 files, zero occurrences of "theme".

Design in `docs/superpowers/specs/2026-07-25-theme-model-design.md`, plan in
`docs/superpowers/plans/2026-07-25-theme-model.md`.

**Why this went before syntax highlighting.** Highlighting introduces ~5 colour roles per format; if
the model landed after it, every one would be written as RGB and migrated immediately. Batch 4's
lexers can now emit role names from their first line. Nine `Syn_*` roles are already declared and
deliberately unused — magenta in Dark as a "missing texture" marker, real values in Light. **Do not
delete them as dead code.**

### The model

`Color_Role` enum, `Theme :: [Color_Role][4]f32`, one global `g_theme` read by array index in the
per-frame path. The total-array-over-the-enum shape means a new role forces every theme to supply a
value — and note *why* that holds: **Odin rejects an incomplete keyed enumerated-array composite
literal at compile time**, verified empirically against this repo's compiler. The `#assert` next to it
guards something narrower (that `Theme` stays defined in terms of the enum rather than being
hand-rolled to a fixed size); the comment there says so.

### 66 roles became 25, and the guard changed with it

A faithful one-role-per-literal model came to 66 — a theme nobody would author. Clustering the 61
distinct values by chroma and luminance found the real structure: **ten neutral tiers absorbing 42
near-duplicate greys across 81 sites**, plus **fifteen semantic accents**. `Text_Muted` alone was seven
shades doing one job across 18 sites.

Consequence: **Dark is deliberately not pixel-identical to v0.11.0** — roughly 50 sites shift slightly.
That forfeited the original mechanical guard ("if any pixel changes, the migration is wrong"), replaced
by: every role must hold **one of the literals its row in the spec's merge table lists**, encoded as
data in `themetest` and transcribed from the spec rather than from `theme_dark`. A typo lands on no
list and fails; an intended merge passes.

Five of `markdown.odin`'s ten `MD_*` roles dissolved into generic neutrals, so **markdown body text is
no longer themeable independently of chrome text**. Each dissolved role is traced to its new home in
`theme.odin`'s per-role comments.

### The light theme is what made this worth doing

Every colour in the tree was chosen against a dark background over months. A dark-only model is
indistinguishable from a rename. Light, judged by arithmetic since nothing here can see a screen,
found four real defects that would otherwise have shipped:

- **The caret was invisible** — Dark's `#F2D959` computes to **1.42:1** on white. Light's is `#946200`
  at 5.30:1: deepened, not lightened.
- **Three highlight fills were near-invisible**, each a case where the fill is the *only* cue:
  `Find_Match_Bg` at **1.28:1**, `Selection_Doc` (in-document text selection) at **1.48:1**, and
  `Selection_List` (menu hover, history selection — keyboard menu navigation has no other indicator) at
  **1.12:1**. All now clear 1.6:1.

The first contrast audit measured text-on-background pairs exhaustively and **missed all three fills**,
because a fill sits on a surface rather than carrying text. The lesson worth keeping: *audit fills
against their surfaces, not just foregrounds against backgrounds.*

`Danger` is the only role deliberately shared between themes — a solid hover fill never blended with
chrome, and Windows renders that hover the same red under either system theme. The shared-role
mechanism defaults to "must differ", so a role that accidentally matches fails loudly.

### Theme files

`%APPDATA%\Newtpad\themes\*.theme`, `role #rrggbb` lines, mirroring `settings_load` — unknown keys
ignored, so old and new builds interoperate. A partial file overlays a built-in; a malformed colour
(`#zzz`, `#12`, no `#`, wrong length, empty, trailing garbage) leaves that role at its built-in value
and **never** at black, which would be an invisible hole rather than an obvious error.

A `base dark|light` key, recognised **anywhere in the file**, says which built-in a custom theme
extends. Without it a light-based custom theme was inexpressible at any level of partiality, and a
Light user selecting any partial custom theme silently got Dark's entire scheme back.

One Settings row picks a theme, by name rather than index. The row list now scrolls — the eighth row
overflowed at 150% DPI on a 1366×768 screen and overprinted the version string, while staying
keyboard-selectable off-screen.

### Two things the batch got wrong that are worth remembering

- **The document canvas survived all five task reviews.** `main.odin`'s `gfx_begin_frame` passed the
  clear colour as three loose `f32` arguments, not a `[4]f32` composite — invisible to every grep in
  the batch, all of which matched `{r, g, b, a}`. Under Light that was near-black text on a near-black
  canvas across the whole document body, with correct chrome around it. Caught only by the
  whole-branch review. **A migration grep is only as good as the shapes it looks for.**
- **`themetest` proves the palette, never the mapping.** Nothing checks that a call site uses the role
  the merge table assigned it; swapping two roles at any of the 107 sites still passes. The mapping
  rests entirely on human review, which is why each task's review re-derived every substitution by
  hand.

### Owed and open

- **Wyatt's live pass.** Ranked in the review; the top three: switch to Light and confirm the document
  body is actually white with readable text; open a menu and History in Light and confirm the selected
  row is visible; check Settings at 150% DPI on the 1366×768 laptop. Then the Dark regression sites that
  actually moved — disabled menu items (now brighter, may not read as greyed out), inactive tabs,
  the scrollbar thumb, markdown bullets.
- **Two role splits, deferred for Wyatt's decision.** `Border_Subtle` serves a table hairline *and* the
  active-tab elevated fill; on light, `Bg_Base` is `#FFFFFF` so nothing can be lighter and both jobs are
  forced to want "darker" — the argument is geometric, not numeric. `Text_Muted` is simultaneously
  gutter/hint text *and* the scrollbar thumb, so darkening it for legibility darkens the thumb. Both are
  the same underlying issue: the neutral ramp was clustered by luminance without separating fills from
  foregrounds.
- **`table.odin`'s header/body text cue is gone** — both land in `Text_Primary`. The header keeps its
  `Bg_Raised` band, so the row is still identifiable; only the text-weight difference went.
- Minor, carried: a `theme_name` clone per Settings cycle press with no free; a file named
  `Dark.theme`/`Light.theme` lists but can never load; custom-theme cycling follows directory order and
  is unstable between runs; a later invalid `base` line does not reset an earlier valid one.
- **Layer note for the `renderer`/`ui` extraction:** this makes it *easier* — 107 embedded design
  decisions left the draw code — but `Color_Role`/`Theme`/`g_theme` live in `package main` today. When
  `ui` becomes its own package it will need them, and `ui`→`program` is backwards, so `theme.odin` will
  have to **split**: type and built-ins down into `ui`, the loader staying in `program` because it
  depends on `session_dir()`. A split, not a move.

## 6w. Syntax highlighting (2026-07-26, v0.13.0, branch `feat/syntax-highlighting`)

Batch 4 of the six in §6u, following §6v's colour model. There was **no syntax highlighting at all**
before this batch — every "highlight" in the tree was a find-match or selection rectangle, and
`doc_draw` painted every byte of every file one colour. Design in
`docs/superpowers/specs/2026-07-25-syntax-highlighting-design.md`, five tasks executed one lexer-family
at a time with a review per task (`.superpowers/sdd/task-{1..5}-report.md`).

**The pipeline needed no renderer changes.** `plat.text_draw_spans` already existed and `links.odin`
already fed it `[]Text_Span` per row — highlighting is a second span producer on that same proven seam.
Every lexer is a pure function in `src/base` (`line []u8, state_in Lex_State -> tokens, state_out`),
mapped to a `Color_Role` only in `program/highlight.odin`, which is what keeps every lexer testable with
`odin test src\base` alone, no `Document`, no GPU.

### The state strategy, and its documented failure mode

Colouring the row at `doc.top` needs the lexer's state *there* (inside a block comment? a block
scalar?), and `doc.top` can be any byte offset in a multi-GB file. Two paths, mirroring the existing
copy-small/mmap-large split:

- **Small files**: a background per-line `Lex_State` index (`program/lex_index.odin`), built once,
  always exact — mirrors `Line_Index` field-for-field.
- **Huge (mapped) files**: a bounded backward resync — scan back up to a window (64 KiB, 4 KiB while
  filtering) for a position unambiguously `.Normal`, then lex forward. **Documented failure mode**: a
  construct longer than the window mis-colours until scrolled to its start.

Two lessons this batch paid for more than once and are worth restating for whoever adds an eighth
lexer: **(1)** a stateful lexer must keep *scanning* for state past its token-buffer cap even once it
stops *emitting* — shipped wrong twice (Task 3's `lex_xml`, Task 4's C-family resync validator) before
every stateful lexer got a small-`out` test proving it. **(2)** a keyword table nobody tests for a
*specific* word is a table with a hole in it — Task 4's Go table shipped missing `func` (the language's
single most common keyword) because its only fixture reached every coloured word through `type_intro`.
Every keyword table added since asserts at least one real word from the plain `keywords` list, not just
`type_intro`.

### Coverage — the seven lexers, and where `.sql`/`.css` landed

| Lexer | Extensions | State |
|---|---|---|
| Log (pattern, not grammar) | `.log` | none |
| JSON | `.json` | none |
| XML/HTML | `.xml .html` | `<!-- -->` (anchor `-->`, trusted unconditionally) |
| C-family (one grammar, keyword-set data) | `.c .h .cpp .hpp .cs .java .js .ts .go .rs .odin .css .sql` | `/* */`, nesting depth for Rust/Odin |
| Markdown (source view only) | `.md .markdown` | fenced code blocks |
| Delimited | `.csv .tsv` | none |
| Config | `.ini .toml .cfg .conf .env .gitignore` | none |
| YAML | `.yaml .yml` | block scalars (`|`/`>`) |
| Shell | `.sh .bat .ps1` | only `.ps1`'s `<# #>` |

**`.css` and `.sql` fold into the C-family grammar** rather than earning their own lexers (one more
`Keyword_Set` each, `CSS_KW`/`SQL_KW` in `lex_c.odin`) — both disclose a real, bounded gap from reusing
the grammar unmodified rather than teaching it a new comment marker: CSS has no `//` line comment at
all, so a stylesheet's `url(https://...)` mis-colours everything after the `//` to end-of-line (bounded
to that one line, self-correcting on the next); SQL's real line comment is `--`, which this grammar
doesn't recognize either, so a `-- SELECT the right index` comment has `SELECT` colour as a Keyword
*inside* the comment — the sharper of the two, since SQL comments routinely contain real SQL words.
Both are stated as a deliberate trade (fixing them means teaching the shared C-family matcher a
second, per-language line-comment marker — a change to reviewed matching logic, not a new data table)
rather than fixed unilaterally; a real follow-up candidate if it bites in practice.

**Markdown colours the SOURCE view.** `markdown.odin`'s Ctrl+M styled preview is a completely separate
feature, untouched.

**One config lexer honestly serves six of the eight `.ini`-family extensions** (`.ini .toml .cfg .conf
.env .gitignore`) — genuinely shared shape: an optional comment, an optional `[section]` header, an
optional `key = value` pair, otherwise plain pattern text. **YAML got its own, separate, stateful
lexer** rather than being squeezed in: significant indentation and multi-line block scalars are not
line-local the way the other six are.

**YAML's block scalar depth DOES fit `Lex_State`'s one byte** (verified by building it, not assumed —
same raw-byte-as-depth trick Task 4 proved for C-family comment nesting: the byte holds the introducing
key's indent + 1). What does **not** fit is a resync anchor for huge/mapped files: the scalar's end is
the *following* line's indentation relative to an arbitrarily distant key, which
`Resync_Validate_Proc`'s one-physical-line signature cannot express at all. Markdown's fenced code
block has an unrelated but similarly-shaped problem: ` ``` ` **toggles** state (same bytes open and
close it), so "the last occurrence in a window" doesn't say whether it opened or closed without knowing
parity since a genuinely unambiguous point. Both are registered stateful (so the small-file background
index — which never touches the anchor, it just scans from the true start — stays exact) with a
resync validator that **always rejects**, so a huge file of either kind always cap-hits to `.Normal` on
resync, not merely when a construct outgrows the window the way every other stateful entry's failure
mode works. Stated explicitly rather than approximated, per the task brief's own instruction.

**A real, unrelated gap the coverage test caught before this task even wrote a lexer**: `.py` is in
`text_exts.txt` (34 entries) and in the design doc's own "34 extensions" count, but no lexer was ever
assigned to it across any of the four earlier tasks — nobody had noticed. `program/highlight.odin` now
carries an explicit `DELIBERATELY_PLAIN_EXTS` list (`.txt`, `.py`) rather than leaving "no lexer" as an
absence nobody asserts over, and `newtpad lexcoveragetest` (new headless mode) asserts every extension
in the *actual* `text_exts.txt` resolves to one or the other — this is the check that outlives the
task: adding a 35th extension without a lexer or a plain-list entry now fails a test instead of being
noticed on screen.

### Verification

`odin test src\base` (192 tests, all passing, zero new leaks beyond the pre-existing `pt_collect`
warnings), `lexstatetest`/`highlighttest`/`lexcoveragetest`/`rowtest`/`crlftest`/`mdtabletest`/
`splittest`/`movelinetest`/`themetest`/`settingstest` all green. Every stateful lexer (markdown, yaml,
`.ps1`) has a zero-capacity-`out` test proving its state transition is computed before, and independent
of, whether a token could be written — the direct descendant of the Task 3/4 bug shape.

**`build.bat release` is past the ~5 s rule, but this batch is not why.** The first draft of this
entry said "5.8 s before this batch, ~8.3–8.7 s now," which would have sent someone hunting a 2.7 s
regression inside these five tasks. The 5.8 s came from the plan and was stale. Measured A/B on this
machine, same toolchain, warm, three runs each: **v0.12.0 8.1 s, v0.13.0 10.2 s**; debug 1.1 s at
both. So the rule was already breached by ~60% before batch 4 started and this adds ~2 s of LLVM at
`-o:speed` on ~4,000 new lines. Now in the §5 debt register, where it belongs. Removing all twelve
`src/base/*_test.odin` files changes nothing, so the `@(test)` corpus is not the cause.

### The whole-branch review, and the shape it kept finding

The final review's most useful finding was not a bug but a **pattern**: *a component reads a bounded
or truncated slice, cannot tell it was truncated, and returns a confident answer anyway.* Six
commits on this branch exist because of it — `lex_xml` at its row buffer, `lex_c_resync_valid` at
its 256-token buffer, the same again at a truncated line. Told to go looking for a fourth, the
review found it in `doc_row_lex_spans`; told to go looking for a fifth, the fix pass found it in
`links.odin` — pre-existing, nothing to do with highlighting, and the worse bug of the two: with
word wrap on, a URL past ~4 KB into a logical line was **neither underlined nor clickable**. Both
had the same root: `pt_line_start_cap` returns `(floor, exact)` and both call sites discarded
`exact`, so a scan floor that *slides with the row* was used as a line start.

The fix is one shared decision — `doc_row_lex_extent` (`doc.odin`) returns the byte range a row's
spans come from and whether that range is a whole logical line, and **both** consumers (the span
builder and `doc_draw`'s first-row state bootstrap) ask it. That is "one layout per widget" applied
to a lexing extent, and it removes the diverge-across-two-sites mechanism rather than patching one
side. `links_layout` got the same treatment.

Two things worth keeping from how that landed:

- **Two commits on this branch did not compile.** `git bisect` would have hit them. Both were
  "wire it up" commits where an interface change and its call-site updates were split across a
  commit boundary; both were fixed by the very next commit. Squashed before merge, and every one of
  the 25 commits now passes `odin check src/program`. Worth checking on any branch that changes a
  signature in one commit and its callers in another.
- **One guard cannot be sabotage-tested, and that is now asserted rather than left as a
  coincidence.** Removing `doc_row_lex_extent`'s `exact` check leaves every test green — because
  `WRAP_START_CAP == RENDER_LINE_CAP` means the *other* guard catches the same rows.
  `#assert(WRAP_START_CAP >= RENDER_LINE_CAP)` is what keeps that true; drop the cap below and the
  guard becomes load-bearing with nothing testing it.

### Owed and open

- **v0.13.0 release — DONE (2026-07-26).**
  [Release v0.13.0](https://github.com/WGuethlein/Newtpad/releases/tag/v0.13.0), tag on `main`,
  `newtpad.exe` (1.26 MB) attached. Wyatt's call: **just v0.13.0, no backfill** — v0.10.0–v0.12.0
  stay untagged, and the auto-generated notes span back to v0.9.0, so four batches appear as one
  release. Tag history is therefore permanently out of step with version history; that is known and
  accepted, not an oversight to "fix" later.
  - **The `gh`-not-on-PATH trap was live and is now fixed in the script.** `gh` 2.96.0 was installed
    but absent from this session's PATH, exactly as predicted. `release.ps1` no longer gates on
    `Get-Command gh` alone: it falls back to `C:\Program Files\GitHub CLI\gh.exe`, and if it still
    cannot find `gh` it **exits non-zero** instead of printing the manual-upload message as though
    the release had succeeded. It also checks `$LASTEXITCODE` after `gh release create`.
  - **The notes say the build is unsigned**, since the repo is public and every download trips
    SmartScreen. Signing is blocked on Wyatt buying a certificate (§6u batch 7) — Claude must never
    handle the certificate password.
  - **An em dash in `release.ps1` shipped as mojibake into the published notes.** PowerShell 5.1
    decodes a BOM-less `.ps1` as ANSI, so the character was already corrupt before `gh` was invoked;
    the release body was repaired and the note is now ASCII-only with a comment saying why. The
    general form of this trap is in `docs/development-loop.md` §6. Verifying by reading `gh`'s
    output in the console would not have caught it — the console mangles it identically. The check
    that worked was dumping the bytes GitHub actually stored.
  - **The release exe is 1.26 MB**, against the 0.90 MB recorded in §7 (2026-07-19). Growth is
    consistent with `test_modes.odin` shipping in `package main` (§5) plus batch 4's lexers. Not
    investigated; §7's figure is now stale.
- **Wyatt's live pass** — one file of each family, in both themes. The nine `Syn_*` roles were chosen
  by arithmetic in batch 3 (§6v) and have never been seen against real code, Light especially.
- The two "always cap-hit" resync gaps above (YAML, Markdown) are correct by construction but untested
  against a genuinely multi-GB file of either kind in the wild.
- `.py` has no lexer at all — a real follow-up task, not a guess this batch was willing to make (see
  `DELIBERATELY_PLAIN_EXTS`'s own comment, `program/highlight.odin`).
- SQL's `--` comment gap and CSS's `//`-in-`url()` gap (above) are both real, disclosed trade-offs, not
  fixed — see `CSS_KW`/`SQL_KW`'s own comments in `lex_c.odin`. One `line_comment` field on
  `Keyword_Set` closes both; the reason it wasn't done here is that it changes reviewed matching
  logic rather than adding a data table.
- **`cur_buf` saturation on the whole-line path** — now in the §5 debt register, with the reason the
  obvious fix is wrong. Visual only; state stays correct.
- The release-build overrun is in §5 now, correctly attributed. Not this batch's to fix.
- `links_layout`'s fragment fallback can emit a hit for text that is not a link in the document (a
  URL cut across a wrap point leaves a tail that scans as a `.Path`). It cannot become a different
  *site* — a URL needs a whitelisted scheme — and a spurious path only resolves if such a file
  exists beside the document, so the worst case is an underline that does nothing. Documented at the
  call site.

### What only Wyatt can check, ranked

Nothing in this environment can see a screen, and the nine `Syn_*` colours were chosen by arithmetic
in §6v and have never been rendered against real code.

1. **The `Syn_*` colours against real code, in Light and Dark.** Sharpest pairs: `Syn_Comment` vs
   `Text_Muted` (the gutter line numbers sit right beside it), `Syn_Punct` vs `Text_Primary` (if
   punctuation reads as body text, every `.Punct` token in this batch is wasted work), and
   `Syn_Json_Key`/`Syn_Xml_Attr`, two roles with no precedent in any editor's default theme.
2. **A minified `.json`, `.css` or `.xml` with word wrap on.** Where the `cur_buf` limit above shows:
   colour stops partway down the line. Confirm whether that reads as "unfinished" or just "long
   line."
3. **Scroll a large `.c` or `.xml` fast.** The documented resync failure mode looks, on screen, like
   *colour changing while you scroll* — the same byte coloured differently at different `doc.top`.
   Correct by design; only Wyatt can say whether it's tolerable or the 64 KiB window needs raising.
4. **Filter mode on a large `.c`/`.xml`/`.md`, typing live.** Per-row resync on every keystroke, and
   filter-as-you-type is a stated speed promise. The one path here that could break it.
5. **Ctrl-hover a URL inside a comment.** Links win by dropping the intersecting syntax span
   *whole*, so the entire comment loses its colour, not just the URL's bytes. Tested and correct;
   confirm it doesn't look like a glitch.
6. **A `.md` file in source view, then Ctrl+M.** Two features colouring one file — confirm they read
   as deliberate.

## 6x. Theme tuning loop (2026-07-26, v0.14.0, branch `feat/theme-tuning-loop`)

Wyatt's live pass on batch 4 found it in about a minute: **every syntax-highlighted file rendered
identically magenta in Dark** — JSON, YAML, CSV and Markdown all the same colour. Not a bad palette.
Dark's nine `Syn_*` roles were still literally `{1, 0, 1, 1}`, the "missing texture" marker §6v
planted for roles nothing consumed yet. Batch 4 shipped the lexers that consume them and **filled in
Light only**. It went out in v0.13.0 and was tagged, released and installed that way.

Design in `docs/superpowers/specs/2026-07-26-theme-tuning-loop-design.md`, plan in
`docs/superpowers/plans/2026-07-26-theme-tuning-loop.md`.

### Why this is a batch and not a one-line fix

Filling in nine values is trivial. What is not trivial is that the nine values were **chosen by
arithmetic and had never been seen by a human eye** — the same condition that produced the bug. Asked
how he wanted to tune them, Wyatt chose live-reloading a theme file over per-role inputs in Settings.
That is also the answer CLAUDE.md principle 3 wants: 34 colour pickers is precisely the chrome that
signals leakage in core design.

Two facts found while exploring turned that into real work:

- **The built-in themes have no file.** `theme_resolve` answers `Dark` and `Light` from
  `theme_dark()`/`theme_light()` without ever consulting disk. The theme Wyatt actually runs could
  not be reloaded, because there was nothing to reload.
- **No `.theme` file existed anywhere and nothing in the product created one.** The format shipped in
  batch 3 documented only in a source comment. A feature with no discoverable way to use it.

So the batch had to *supply* the file before it could watch it. **Edit Current Theme** exports the
active theme to `themes\Dark Custom.theme` (all 34 roles, with section comments), switches to it, and
opens it as a tab. Edit a colour, Ctrl+S, the window updates. Newtpad became the editor of its own
theme, which is the right shape for this product.

### What made the parser change worth doing

The nine `Syn_*` roles were also **unsettable from a file** — `theme_role_from_key` was a
hand-written 25-case switch and they were simply absent. So the file mechanism could not have worked
around the magenta even if a file had existed.

The fix is not "add nine cases". Export needs role→key and the parser needs key→role, and two
hand-maintained 34-entry mappings drift silently. Both now come from one `[Color_Role]string` **total
array**, so a role added without a key is a *compile error* — the same guarantee `Theme` and
`[Command_Id]Command` already carry. Sabotage-verified as a compile error, not a test failure:
`Unhandled enumerated array case: Syn_Xml_Attr`.

### Three things this batch got wrong

- **A test that could not fail, and the spec was the reason.** The export round-trip was guarded by a
  "second export is byte-identical" fixed-point check. Truncation is *idempotent*, so truncation is
  also a fixed point — the check was structurally incapable of catching the regression it was written
  for, and the drift bound of `1/255` admitted both. The property that separates them is accuracy:
  rounding errs by at most half a step. Bound tightened to `0.5/255`, which Dark's own `0.12` green
  channel (`30.6`) now separates. **The implementer found this by actually running the sabotage and
  reporting that nothing failed** — exactly what §3 of the development loop is for.
- **`delete()` on a static string literal, caught only by the whole-branch review.** `theme_edit_current`
  freed the old `settings.theme_name` before cloning the new one. But `settings_default` sets
  `theme_name = "Dark"` — a literal in `.rdata` — and `settings_load` only clones when `settings.txt`
  actually carries that key. **On a fresh install with no settings file, the first use of Edit Current
  Theme would `HeapFree` a pointer into read-only memory.** All six per-task reviews missed it because
  every test assigned `strings.clone("Dark")` on the line before the call, so the literal path was
  never executed. The free is gone (the site now matches the Settings cycle, which also does not free),
  and a test now drives it from a defaulted `Settings` with no clone.
- **A second test that did not observe the line it was named for.** The edit-loop case printed
  `reresolved=` but computed it from the test's *own* `theme_resolve` call, so deleting the real
  assignment in `theme_edit_current` left it green. Restructured to write the file first and assert
  `g_theme` moved with no intervening resolve; sabotage now yields `reresolved=false`.

The pattern across all three: **the tests were written by the same process that wrote the code, and
agreed with it.** Sabotage caught one, a reviewer with the whole branch in view caught the other two.

### Also in this batch

- Dark's nine syntax colours mirror Light's hue families (indigo→periwinkle, teal→cyan, rust→salmon…),
  ratios computed against `Bg_Base` rather than eyeballed. Two pairs are now **asserted** rather than
  left to Wyatt's eye: `Syn_Comment` must stay clear of `Text_Muted` (the gutter numbers sit right
  beside comments) and `Syn_Punct` clear of `Text_Primary`. Both were items 1 on §6w's
  "only Wyatt can check" list; they are tests now.
- A stray `Dark.theme` or `Light.theme` no longer lists in Settings. `theme_resolve` short-circuits on
  those names before touching disk, so such a file was an entry that silently did nothing — the
  "lists but can never load" defect §6v recorded and carried.
- The dropped-folder note was invisible for a findable reason: it is appended to the end of the status
  line and drawn in `Text_Dim` unless `warn` is set, which a notice did not set. Now the line goes
  amber for its four seconds and the message joins the `[BRACKETED CAPS]` idiom the other loud
  conditions use, counting folders and unreadable files separately.

### Owed and open

- **Wyatt's tuning pass is the point of the batch.** Run **Edit Current Theme** (View menu or the
  palette), tune, save. Sample files for it are at `C:\Users\Wyatt\Newtpad-testfiles` — `big.c`,
  `big.xml`, `big.md` (40/40/20 MB), `minified.json` and `minified.css` (single-line, for the
  `cur_buf` limit), and `links-in-comments.c`.
- **Light's `Syn_*` values are still provisional.** Deliberately untouched — the tuning loop is what
  settles them, and changing them blind would be guessing twice.
- **Carried, triaged CARRY by the whole-branch review:** `theme_export`'s `base` line defaults to
  `dark` for any non-`Light` name (unreachable via no-overwrite, and cosmetic since all 34 roles are
  written); the Settings theme cycle still leaks a `theme_name` clone per press (§6v already recorded
  it — now consistent with the export site rather than divergent); `themes_dir_ensure` swallows every
  `make_directory` error, not just "already exists"; and `theme_reapply_if_active` normalises case and
  separators but not relative or `..` paths.
- **`app_open_path` dedupes on a raw path compare** while this batch's theme comparison normalises. A
  theme file opened once by drop and once by the command can land in two tabs. Pre-existing dedupe
  behaviour, no data loss (the watcher marks the stale one), noted because the two comparisons are now
  visibly inconsistent.
- **For the `renderer`/`ui` extraction:** this made the split *easier* — replacing the switch with a
  data table removed a `program`-only dependency, and the App-coupled procs are grouped at the file
  tail. One concrete tidy-up: `theme_role_keys` and its two accessors are pure and belong with
  `Color_Role`, but sit below the `// --- theme files ---` banner. Move them above it and the eventual
  cut is one horizontal line.

## 6y. Column / block editing (2026-07-26, v0.15.0, branch `feat/column-editing`)

Batch 5 of §6u, and **V1 decision #1** — research §G's "consensus #1 gap", flagged by four of six
research lenses and never started until now. Alt+drag or Alt+Shift+arrows makes a rectangle; typing
replaces across every row; a zero-width rectangle acts as N carets so lines can be prefixed;
Backspace/Delete work across it; copy/cut yield the rows as lines. Ctrl+D stayed out, per §6u.

Design in `docs/superpowers/specs/2026-07-26-column-editing-design.md`, plan beside it.

### The fork that had to be answered first

A rectangle is defined over screen rows. With word wrap **on**, one logical line is many visual rows,
so "rows 10-13" means either four wrapped fragments of a single line or four whole lines — and those
produce different edits from the same gesture, with the visual reading depending on window width.
The spec stopped and asked rather than guessing. **Wyatt chose: column select requires wrap off.** It
is the only option where the same gesture on the same file always produces the same edit.

That answer is why `block_*` fields mean *logical* lines everywhere, and why four separate toggles
(wrap, markdown preview/split, filter, table) must clear a live rectangle.

**§6u's own gesture choice was wrong for this codebase and was overridden.** It named
Ctrl+Shift+arrows; but `default_bindings` matches on `(key, ctrl, alt, ctx)` with **shift read by the
action, not part of the chord** (`commands.odin:232`), so Ctrl+Shift+arrow is *already* word-wise
select-extend. Taking it would have broken word selection. Alt+Shift+arrows is the free equivalent,
and matches VS Code and Sublime.

### The model changed mid-batch, and that was the right call

The rectangle was first stored as `(logical line index, cell)`. It is now **`(byte offset of the
line's first byte, cell)`**, changed in `d69d85e` after task 4's review measured what a line number
actually costs here: **Newtpad has no line index.** Turning one back into a byte offset walks from
byte 0.

- A 10-row rectangle at line 28,000 of a 500 KiB log cost **48 ms per frame, steady state** — and
  `main.odin` does not wait for messages while `mouse_down`, so an Alt+drag paid it every frame.
  About 20 fps on an ordinary log file.
- Worse, `doc_line_start_of_index` capped at 512 KiB while creation allowed 4 MiB, so **a rectangle
  665 KiB deep created successfully and drew zero quads** — a selection the user can make and cannot
  see, which copy and edit would then have acted on.

Re-anchoring by byte offset took it to **0.079 ms**, and deleted `doc_line_start_of_index`,
`DOC_LINE_INDEX_CAP`, `block_lines_forward` and `caret_line_cell` outright. Doing it at task 4,
before copy and edit were written, is the only reason it was cheap. **The lesson generalises: a
coordinate that is cheap in one representation is not automatically cheap in this buffer, and the
piece tree makes byte offsets the natural currency.**

### One conversion point, and it held

`block_row_range` is the only place cell columns become byte ranges; the draw, the copy and the edit
all ask it. That is CLAUDE.md's "one layout per widget" applied to a non-widget, the same move batch 4
made with `doc_row_lex_extent`. The whole-branch review verified no second cell-counting walk exists
anywhere in the branch. It is why the drawn rectangle and the edited rectangle cannot disagree — and
every place they *did* disagree this batch was somewhere that bypassed it, never inside it.

### What this batch got wrong — nine defects, none found by the code's own tests

Every task passed its own tests and still carried a real defect. Each was found by a reviewer writing
independent probes rather than reading the report. In order:

- **A rune split at the 4096-byte chunk boundary, reported as success.** The refill guard was dead
  code: `utf8.decode_rune` returns `(RUNE_ERROR, 1)` for an incomplete tail, so `i + sz > n` could
  never be true. Copy would have emitted invalid UTF-8; edit would have corrupted the buffer.
- **Truncation refused on row *length***, so any rectangle over a minified JSON/CSS/log line resolved
  to nothing — and the test had baked that wrong expectation in for five successor tasks.
- **A 151 ms freeze**: `DOC_LINE_INDEX_CAP` bounded nothing, because the walk stepped through the
  *uncapped* `pt_line_end`. Now 1.16 ms.
- **A rectangle anchored at line 0 when the true line was 600000** — both axes fell back to 0 past
  their caps while still reporting success.
- **Every Alt+drag stranded the app in menu keyboard mode**, because `WM_LBUTTONDOWN` never set
  `alt_used`, so releasing Alt read as a bare Alt tap.
- **The wrap refusal checked `doc.wrap` instead of `doc_wraps()`**, so Markdown Split — which
  force-wraps — allowed a rectangle recording logical lines against wrapped rows.
- **A phantom undo entry that destroyed the redo stack:** an all-short rectangle's Cut changed no
  bytes but still opened a batch, setting `modified` and clearing redo.
- **A stale rectangle survived find-replace**, so the draw highlighted one row while Ctrl+X cut three
  — destroying text the user never saw selected.
- **An invisible linear selection coexisted with a rectangle.** `doc.anchor` was never collapsed on a
  successful Alt+drag, and the draw shows the rectangle *instead of* the linear span. Alt+drag down 50
  lines then Ctrl+V replaced all 50. Found only by the whole-branch review; the two models are now
  mutually exclusive by construction.

**The through-line: a test written by the same process that wrote the code agrees with it.** Two tests
on this branch were found structurally incapable of failing — one with a 450x margin, one measuring
press #0 of an operation whose cost climbs with every press. Sabotage caught some; independent probes
caught the rest. The reviewers that found the most were the ones told to *write a probe*, not to read.

### The cap is a workaround, and should be recorded as one

`BLOCK_EDIT_MAX_LINES` went **10,000 → 2,000 → 300** across the batch. Each keystroke issues N
independent splices, so the treap fragments and steady-state cost climbs with every press: at a
2,000-row cap, press 20 cost **69.5 ms**; at 300 it is 8.2 ms. Over the cap the edit is refused whole,
with a note — never a partial rectangular edit, which is unrecoverable-looking damage.

**300 rows is a real functional limit on a feature whose headline use is "prefix every line", and
1,000-line files are ordinary.** The cause is the per-press fragmentation, not the row count: a single
batched multi-range splice would remove the climb and let the cap go back to thousands. Added to §5 as
debt. The cap is the right call *today* — the failure mode is a refusal, not damage — but it is a
workaround.

### Owed and open

- **Wyatt's live pass, ranked** (this environment cannot inject GUI input, so every gesture claim is
  inference from source):
  1. **Alt+drag, then Ctrl+V / Enter / Tab.** The invisible-linear-selection fix. This was the merge
     blocker.
  2. **Alt+drag on a CSV → Ctrl+T → edit a cell → Ctrl+T → Ctrl+X.** The table-view hole.
  3. **Alt+drag, then Ctrl+M twice into Split.** Does the rectangle vanish, or draw somewhere wrong?
  4. **Held Backspace or a held character over a ~300-row rectangle**, in the *release* build. The
     headless cost test runs debug.
  5. **Alt+drag that never moves** (a click). Old rectangle clears, caret lands where clicked?
  6. **Alt+drag while wrapped, then Alt+Z.** Note appears once, not per frame; gesture works after.
  7. **Alt+Shift+Up/Down vs bare Alt+Up/Down** — the bare one must still move the line, with no
     menu-mode stranding on Alt release.
  8. **Ctrl+C from a CRLF file, pasted into another app.**
- **Padding applies to width-replaces**, so a rectangle dragged past a ragged right edge lengthens
  short rows on the first keystroke. Matches Sublime and VS Code, deliberate, one undo recovers — but
  it is the behaviour most likely to surprise.
- **Bisecting into this branch hits real runtime bugs.** All 16 commits compile, but commits before
  `d69d85e` ship the 48 ms freeze and undrawable rectangles, and before `88414e9` the phantom-undo Cut.
- **For the `renderer`/`ui` extraction:** `block.odin` never imports `App` and returns `[]plat.Quad`
  exactly as `doc_selection_rects` does, so it moves cleanly into `ui`. The drag latches were folded
  into one `Block_Drag` struct rather than left as a fourth group of loose locals in the frame loop.

### The live pass, and what it found (v0.15.1)

Wyatt used column editing at a real keyboard the day it shipped. Four findings, all real, none
visible to any headless test:

- **The test suite was destroying his clipboard.** `blocktest` wrote `"PP"` to the *real* Windows
  clipboard to prove Paste no longer wipes a rectangle; he hit Ctrl+V mid-pass and got the fixture.
  The first fix added save/restore to one case and left three others — **the unit restored while the
  mode still lost data**, which is exactly the seam-versus-unit failure §6j is about, committed by a
  round whose whole purpose was fixing that class of bug. Now the save/restore wraps the entire mode
  via `defer`, and a seam assertion sets a sentinel before any case and checks it after all of them.
  A reviewer proved the miss by setting a sentinel by hand and watching it die.
- **The wrap refusal named the wrong key.** `doc_wraps` is `doc.wrap || md_mode == .Split`, but the
  note always said "press Alt+Z" — which does nothing in Markdown Split, where Ctrl+M is the way out.
  Split now has its own refusal reason and its own note.
- **A refused Alt+drag left a linear selection behind.** The cursor moved before the refusal was
  checked, so a refused column gesture silently became an ordinary selection — Wyatt saw a full-row
  highlight that survived toggling wrap, because it had never been a rectangle. A previous round had
  called this "defensible, kept deliberately"; the live pass disagreed. A refused gesture now leaves
  the selection exactly as it found it.
- **Tab now acts across the rectangle** (Wyatt's decision), routed through `block_replace` so it
  inherits bottom-up ordering, the single undo entry, the row cap and virtual-space padding. Enter
  still clears, deliberately — splitting N lines from one keystroke is rarely what anyone wants.

Also: `blocktest` hit `STATUS_STACK_OVERFLOW` twice. The cause is total per-procedure frame size
(Odin gives each nested proc its own frame, and two `App` structs in one callee doubles a frame
already sitting on `test_mode_dispatch`'s), **not** the number of sibling blocks as first recorded.
`build.bat` now passes `/STACK:8388608` so the next person adding a case does not hit a crash with
an invisible cause.

**The per-keystroke cost was diagnosed twice by reading and both answers were wrong.** §6y blamed
splice fragmentation; a later session blamed the undo snapshot (`pt_snapshot` is `clone(pt.root)`,
taken per keystroke) and got as far as choosing "coalesce consecutive block edits" as the fix. An
implementer then instrumented it before building, per the falsifiers-before-fixes rule, and found the
snapshot is **3.5%** of press 20 — forcing zero snapshots on presses 2..N moved it by 0.9 ms. The
cost is 95% *reads*: `pt_insert` never coalesces adjacent appends, so pieces grow by one per row per
press and both row walks read through an ever-more-fragmented tree. Full table and the fix that
follows are in §5.

**The lesson is the process one.** The second diagnosis was more confident than the first and less
right, and it was written into this document as settled fact before anyone measured. The only reason
it did not ship is that the implementer's brief carried an explicit stop condition — *if the snapshot
is not dominant, report BLOCKED rather than build the wrong fix* — and they used it.

## 6z. View persistence, encoding surface, four debts (2026-07-26, v0.16.0, branch `feat/batch-6`)

Batch 6 of §6u. Ten tasks, 22 commits. §6u listed five items; three more came off the §5 debt
register when Wyatt scoped it. Design in `docs/superpowers/specs/2026-07-26-batch-6-design.md`,
plan beside it.

**Shipped:** a tab's view (`wrap` + `md_mode` + `table`) now survives both a restart and an
external-change reload; a mis-detected file can be reopened under a chosen encoding; the eight
encoding commands are in a new top-level `Encoding` menu instead of palette-only; `Open Logs
Folder` makes the log discoverable after seven months of it being written and unreachable; the
crash reporter stays armed inside `on_resize`/`on_dpi`; a held column edit is one undo step; paste
normalises line endings; and the headless harness no longer ships in the release exe.

### One value, one validator — and the spec was wrong about why

Session restore and `doc_reload` are the same problem twice: both put a view onto a `Document` they
did not create, both carried `wrap` open-coded, both dropped `md_mode`/`table` on the floor. They
now share `Doc_View` + `doc_view_apply` (`src/program/view.odin`) — the same move `block_row_range`
and `doc_row_lex_extent` made, for the same reason.

**The spec claimed that validator would degrade a view when a file stopped fitting it — a rotated
log falling out of Table view. That is false**, and writing the plan is what caught it:
`doc_can_table`/`doc_can_markdown` gate on the *extension*, and neither reload nor restore changes a
path, so a rotated `.csv` keeps its grid. The guard's real job is a view arriving from somewhere
else — another build's session file, a hand-edited one, an out-of-range enum. That distinction is
not pedantic: the test the spec originally called for could never have failed. The shipped test
hand-writes a v4 session line putting a table view on a `.txt`, which can.

Session format 3 → 4 (two appended fields, tolerant ladder, v1-v3 still load). `table_delim` is
deliberately not persisted — `doc_view_apply` re-derives it, which cannot go stale against the file.

### What this batch got wrong

Every task passed its own review; the failures are all in the seams between them.

- **A `viewmemtest` assertion went stale the moment format 4 landed, and nothing noticed for eight
  tasks.** "Session restore wins over the family default" asserted `md_mode == .Off` — and said so
  in its own comment, because `session.txt` carried only `wrap` when it was written, so the value
  was constant whether the restore path was buggy or not. Task 2 made it real and the assertion
  started failing. **Task 2 never ran the mode, and task 2's reviewer verified the property by
  reading the call graph instead of running it.** Task 10's implementer found the failure and
  reported it as pre-existing and unrelated. It now asserts `.Preview` against a `.Split` family
  default — strictly stronger — sabotage-verified by wiring `app_apply_view_defaults` into
  `session_restore` and watching it fail. **A test whose own comment admits its value is constant
  either way is a test to revisit the moment the thing it measures becomes variable.**
- **Two vacuous tests, one of them written by this session's controller.** `doc_batch_end_run`'s
  `continued` branch was dead code with a comment claiming an accumulation that never happened
  (`push_undo` zeroes the run token before the batch guard — that position *is* the break
  condition); a reviewer proved it by instrumenting the branch and watching it never fire once
  across the whole of `blocktest`. And the first `.History_Jump` test asserted that a live rectangle
  was cleared — which passed with the fix sabotaged, because `apply_snapshot` clears one itself. The
  property that actually depends on `command_mutates_doc` is the **table** guard, and the rewritten
  test fails correctly.
- **A comment that explained a hazard that cannot happen.** The plan's `doc_reload` ordering comment
  said the view must be applied after `doc.path` is restored or the gates would see an empty path.
  `doc_open` clones the path into `fresh`, so it is never empty. The implementer noticed when the
  sabotage failed through the wrong channel and left the comment as drafted anyway; the reviewer
  caught it. The ordering does matter — via the `top` clamp, not the path.
- **The `Encoding` menu made a pre-existing data-integrity hole reachable.** `.Eol_LF`/`.Eol_CRLF`
  were missing from `command_mutates_doc`, and `doc_set_line_ending` rewrites the entire buffer
  (`pt_delete(0, length)` + `pt_insert`). Both dispatch guards key on that predicate, so: Alt+drag a
  rectangle on an LF file, Encoding ▸ CRLF, Ctrl+X — every row start had shifted by one byte per
  preceding line and the cut took text never highlighted. Palette-reachable on `main` since the
  commands existed; **putting them in a menu is what turned it into something a user would actually
  do.** The whole-branch review found it, and its re-review then found `.History_Jump` missing for
  the identical reason. Both are now in the predicate. *A batch that only makes an existing
  capability easier to reach still owns the consequences of that reachability.*
- **A sabotage step opened a real Explorer window on the desktop.** Weakening `shell_open_folder`'s
  `is_dir` guard let a real path reach `ShellExecuteW`. The permanent tests now assert on pure
  argument-builder procs (`explorer_folder_arg`/`explorer_select_arg`) and cannot reach the shell —
  which also fixed the unquoted path that would have opened the wrong folder for any user whose
  profile name contains a space.

### Decisions taken with Wyatt during the batch

- **Reopen refuses above 64 MB rather than confirming.** A forced non-UTF-8 encoding on a mapped
  file transcodes synchronously on the UI thread — one menu click on a 500 MB log is a multi-second
  freeze, on the property Newtpad advertises. The failure mode is now a refusal that changes
  nothing, the same shape as `BLOCK_EDIT_MAX_LINES`. Scoped to `enc != .UTF8`, which exactly matches
  `doc_open`'s own transcode branch. **The cap reads `doc.disk_stamp.size` and therefore fails open
  when the stamp is absent or stale** — best-effort, tracked in §5.
- **The grid and the markdown views now exclude each other live.** Both gates let an *untitled*
  buffer into any view, so Ctrl+T then Ctrl+M produced `table && md_mode == .Split` — the state
  `view.odin` refuses to restore. Format 4 fixed the restart case and left the live one.
- **Line-ending conversion stayed out of the menu scope discussion** — the commands already existed;
  only the reopen trio is new.

### Release size

`build.bat release` **1,494,528 → 1,055,744 bytes (-29.4%)**, both numbers remeasured independently
by a reviewer rather than taken from the implementer. `build.bat release tests` is the way back in —
`-o:speed` with the harness and the console subsystem, because §6y's held-key column cost is a
release-build measurement and gating without that row would have made it impossible for good.

### Owed

- **Wyatt's live pass**, ranked: (1) the `Encoding` menu on a real window — four titles in the
  caption, the check mark tracking the active document, Reopen greyed on an untitled buffer;
  (2) Reopen as Windows-1252 on a mis-detected file, and the confirm on a dirty tab defaulting to
  Cancel; (3) a `.md` left in Split and a `.csv` left in Table, closed and reopened — the whole point
  of the batch; (4) a held character over a ~300-row rectangle, then **one** Ctrl+Z; (5) Ctrl+T then
  Ctrl+M on an untitled buffer; (6) View ▸ Open Logs Folder.
- **Nothing in this batch was verified against real GUI input.** Every claim about what happens when
  you click something is inference from source plus a headless assertion.
- Carried findings are in §5.

## 6aa. The road to V1 (2026-07-26)

Wyatt asked for the whole plan from v0.16.0 to a shipped V1 and answered the four forks that decide
its shape. **This supersedes §6u's batch table for batches 7-8** — the contents moved, and two
things left V1 entirely.

### Where V1 actually stands

Of `research/demand-side-feature-research.md` §G's six V1 decisions, **five have shipped**:
column/block editing (§6y), filter-to-matches (§6e, §6h), the scratch buffer as a hot-exit primitive
with a Settings toggle (§6b), per-monitor DPI (§6g), and the session-restore toggle. The sixth —
first-party JSON/CSV/XML reformat — was decided *out* of V1 and held to the V2 plugin proofs.

**The V1 feature list is done.** What separates v0.16.0 from a shippable product is hard-rule debt,
distribution machinery, and one batch of promises made in CLAUDE.md's own product principles. Worth
stating plainly, because it changes what the remaining batches are *for*: they are mostly not
feature work, and a session that opens this file looking for the next feature to build will
misread the state.

### The four forks, as answered

1. **The UI overhaul and the `renderer`/`ui` extraction move to V2, as its first item.** CLAUDE.md
   ranks them priority 2, but `research/newtpad-research-report.md:129` records File Pilot's own
   advice: budget exactly one UI rewrite and do it *after* V1, once real use cases exist. The
   research wins — shipping is what produces the use cases the rewrite is supposed to be informed
   by. It is also the difference between V1 being four batches away and ten.

   **REVERSED 2026-08-04 by Wyatt (§6cg).** *"RE the UI, it's gotten better but it still hasn't
   matched the ui spec given by Claude design especially in menus, i think this needs to be reworked
   before a v1 release."* **The UI rework is a V1 gate again, and CLAUDE.md's priority-2 ranking is
   the live one.** The reversal is not a contradiction of File Pilot's advice so much as a different
   reading of where we are in it: the advice is "budget exactly one rewrite and do it after real
   use", and eleven months of Wyatt driving this daily *is* the real use — the use cases the rewrite
   was meant to wait for already exist, and the spec written from them is sitting in `docs/ui-spec/`
   unmatched. Menus are the named gap. Note this also un-defers fork 4 (accessibility rode with the
   UI refresh); **that has NOT been re-decided** — do not read an accessibility commitment into this.
2. **A free public beta precedes the paid V1.** "V1" is therefore two milestones, and the commerce
   work (trial, offline license key, storefront) sits *after* the beta rather than before it.
3. **Rebindable keys are in V1.** Named in CLAUDE.md principle 4; the hard half — the data-declared
   `[Command_Id]Command` table with its `#assert` — has existed since the tabs batch. Only the user
   overlay is missing.
4. **Accessibility rides with the UI refresh, i.e. V2.** High-contrast is blocked on the colour-token
   layer rather than on effort (§6k), and a UIA provider written against a UI about to be rewritten
   is work done twice. Note what this decides: **the beta and the paid V1 both ship with no
   screen-reader support.** A deliberate, dated choice — not an oversight to rediscover.

### The batches

| Batch | Theme | Contents |
|---|---|---|
| **7** | Silent failures | Glyph-atlas eviction · `\\?\` long paths · tab stops · CSS `//` + SQL `--` comment markers · the §5 findings carried out of batch 6 |
| **8** | Engine debt | Release build time back under the ~5 s rule · precompiled `.cso` shaders · batch the text pipeline · settle the VirtualAlloc-arena decision |
| **9** | Keys and navigation | Rebindable-key overlay · bookmarks · scrollbar match marks · filter click-to-jump · filter's first paint |
| **10** | Text operations | Sort lines / remove duplicates · keyword→colour rules · whatever live use has surfaced by then |
| **11** | Distribution | Real self-contained installer · signing pipeline built signing-*ready* · updater · LICENSE/EULA · a way for a beta tester to send a crash |
| — | **BETA** | Landing page, download, publish the price early and hold it (File Pilot precedent) |
| **12** | Commerce | Trial · offline license key · storefront — informed by beta feedback |
| — | **V1** | |

Batches 9 and 10 are one body of work split on a guess; the split is provisional and belongs to
whoever plans them.

**Batch 7 is the one to spec next.** Its four items are independent of each other, which makes it
the cleanest fan-out on the list, and every one of them is a wrong behaviour a user can hit today:
the atlas silently drops glyphs while the pen advances, a path over ~260 characters simply fails to
open, tabs render as one cell so indented code and `.tsv` are wrong, and a `--` SQL comment colours
its own contents as keywords.

**Batch 8's arena row is a decision, not an implementation.** CLAUDE.md's memory rule describes
arenas on VirtualAlloc that have never existed; the honest options are to build them or to amend the
rule. Recommendation on the evidence available: **amend.** There is no measured allocation problem,
the per-document arena was already refuted once on its own merits (§6b), and a locked decision that
describes code nobody has written is worse than no rule. Do not let a batch default into building it.

### Explicitly out of V1

Ruled out here, so the next audit does not resurface them as gaps: code folding, macros /
record-replay, file compare / diff, print and print preview, spellcheck, and global-hotkey quick
capture — all from research §C, none ever ruled in. Also out, by earlier decision: first-party
reformat, full multi-cursor, and plugins (all V2), and the container/archive tree viewer (§6).

### The gate on the beta that is not a batch

**Wyatt's live passes are now on the critical path, not beside it.** Nothing in this codebase has
ever been verified against real GUI input except by Wyatt — this environment cannot inject any. Two
are owed before strangers see the product: **§6x's theme-tuning pass** (Dark's syntax colours were
chosen by arithmetic and have been looked at once, and they are the first thing every beta tester
will see) and **§6z's list** on batch 6. A public beta is the mechanism that finally converts this
debt into other people's testing, which is an argument for reaching it sooner rather than for
skipping the two passes.

### Also worth doing, independent of any batch

`CLAUDE.md` is gitignored and exists only on Wyatt's disk (see the note at the top of this file,
still true). It defines every locked decision, the hard engineering rules and the git conventions,
and it has no backup, no history, and is invisible to a fresh clone. Tracking it costs nothing.

## 6ab. Tab stops, long paths, and two beliefs that were not true (2026-07-27, v0.17.0, branch `feat/batch-7`)

Batch 7 of §6aa, the first batch down the road to V1, executed overnight with Wyatt asleep. Six
tasks, 35 commits. Design in `docs/superpowers/specs/2026-07-26-batch-7-design.md`, plan beside it.

**Merge policy for this batch was different and deliberate:** merged to `main`, **`install.ps1` NOT
run.** Wyatt's call — unreviewed overnight code should not reach the daily driver before he has
looked at it. The standing "reinstall after every merge" rule resumes once he has done the live pass
below.

**Shipped:** tabs advance to real tab stops at a configurable width; paths over 260 characters open,
save and stat; `.css` and `.sql` get their own line-comment rules; the five findings batch 6 carried
are closed; and 131 lexer assertions can print their numbers when they fail.

### The headline is that two planned items were not real, and measuring cost twenty minutes

§6aa listed five items for this batch. **Two of them did not exist as described**, and both were
found by running a measurement rather than reading a comment.

- **Glyph-atlas eviction — refuted, dropped from the batch.** The 2026-07-25 audit ranked it Tier 2
  with the sharpest failure description on its list: *"the only item whose failure mode is 'your text
  silently vanishes.'"* HANDOFF §5 and the roadmap carried it too. All three traced to one comment in
  `text.odin` — *"Atlas is grow-only for now; eviction is required before ship"* — that **outlived the
  §6j fix by seven months.** Measured: at 4096² the atlas holds **61,425** glyphs at 16px and
  **9,768** at 48px (300% DPI), growth 1024→4096 is observed against a real device, and `atlas_full`
  never latches. One screen of text is nowhere near that many *distinct* glyphs. Nothing was built;
  the comment, §5, the roadmap and the audit were corrected instead.
- **"Tabs render as one cell" — wrong on the number.** `TAB_CELLS :: 4` was already there, and
  `text.odin` carried the stale claim *directly above* the live constant. The real gap was
  fixed-width vs true stops, which is what shipped.

**The generalisable lesson, and it is the most useful thing this batch produced: a claim of presence
is exercised by every build; a claim of absence is never re-tested.** Three sections of this file and
a whole audit document inherited two false beliefs from two comments, and no test could have caught
either, because nothing tests a sentence. When a doc says a thing is missing, the cheap move is to go
and measure before you go and build.

### True tab stops — the column is the whole difficulty

A tab's width depends on where it starts, which is exactly why `TAB_CELLS` was a constant: the
per-rune `text_cell_width` had no column to work with. Making tabs real meant threading a column
through every measurement, across ~21 sites — squarely the Shape-B class (*a correct, tested function
fed the wrong input*).

**The technique that made it safe was making the parameter required, not defaulted, and letting the
compiler enumerate the sites.** A defaulted `col := 0` would have compiled everywhere unchanged and
left the wrong behaviour at precisely the sites the task existed to find. Done twice: task 1 for
`text_cell_width_at`, task 2 for the three wrappers.

**Tab stops are measured from the visual row start.** With wrap off — the normal case, the only case
for `.tsv`, and the only case column editing permits (§6y) — a visual row *is* its logical line, so
this is exactly right. With wrap on, a tab on a *continuation* row aligns to that row rather than to
the logical line: bounded, rare (leading indentation lives on the first visual row), and now the one
behaviour in the tree with a test that can actually see it.

### What this batch got wrong

**The plan was wrong twice, and a reviewer caught it both times. The spec was right both times.**

- The plan's investigation concluded that no `col0` parameter was needed on the three wrapper procs,
  from an audit table of their *direct* callers. It missed that the wrappers hardcode an origin of 0
  internally, and that **two of their callers are reachable from a keystroke**: Tab inside a column
  selection, and Backspace on a rectangle after a tab, where the caret jumped to the row start on
  every row. The spec had proposed exactly the parameter the plan removed. Corrected in flight, in a
  box left in the plan rather than by a silent edit.
- The plan told task 2 to fix `block_delete` by passing the deleted run's starting column to
  `text_cells`. **That instruction is circular** — the column being passed is the value being
  computed. The implementer removed the call and measured forward with `line_cell_col` instead, which
  also fixed a right-edge straddle that was wrong even under fixed-width tabs.
- The plan's own arithmetic for its headline test case was wrong (`text_cells("a\tb")` is 5, not 6),
  and it declared that case unable to fail. It can, and does.
- **The pseudo-tab gate landed menu-only and the command palette walked straight past it.** Task 5
  gated Save/Save As/Paste in the `menus` table; `palette.odin` calls `command_dispatch` directly and
  never consults `item_enabled`. So Settings ▸ Ctrl+P ▸ `>Paste` still pasted into the settings page,
  which is the bug the commit message claimed to have removed. The fix moved to one shared
  `command_allowed_on` predicate that both routes consult — and it turned out to cover **eight**
  commands, not three: `Enc_*` and `Eol_*` had the identical bypass, meaning **the batch-6 encoding
  data-integrity bug was still reachable by mouse.** Two places enforcing one rule is how they
  diverge; this is CLAUDE.md's "one layout per widget" applied to a policy rather than a geometry.

**Three tests could not fail, and each was caught by sabotage rather than by review:**

- Task 1's acceptance criterion — "all ten suites pass unchanged" — was *met and nearly worthless*.
  Sabotaging the tab branch to true tab stops moved **two non-timing lines in the entire corpus**,
  both in `celltest`, because every tab in every fixture is a *leading* tab and a tab at column 0 is
  4 cells under both behaviours. Measured independently by the implementer and the reviewer. That
  finding is why task 2 added a fixture per uncovered consumer instead of trusting green.
- The controller's own seam test in `hscrolltest` passed under sabotage: `line_cell_col` and
  `line_offset_at_cell` are inverses *whatever a tab measures*, so a round-trip cannot see tab stops
  at all. It needed absolute-column assertions, which go red on seven rows.
- A `longpathtest` row sized its fixture from `LONG_PATH_THRESHOLD`, so sabotaging the threshold
  moved the fixture too and the row stayed green. It now writes the Win32 number out as the fact it
  is.

**And the evidence itself was broken.** `ctok_eq`/`tok_eq` in eight `src/base` test files formatted
failures as `"got {%d,%d,%v}"`. Odin's `fmt` reads a literal `{` as a brace-index verb, so it printed
`%!(MISSING CLOSE BRACE)` *and desynchronised the rest of the argument list*, mis-binding the `want`
triple too. **131 assertion sites across 109 tests have had unreadable failure output since each file
was written** — which is precisely the output the sabotage step depends on reading, and three of
those files' headers cite recorded sabotage transcripts that were garbled when recorded.

### Deliberately carried, each triaged by the whole-branch review

- `line_cell_col` silently truncates past 8192 bytes with no `exact` flag, and `block_delete` now
  depends on it. Verified harmless today: `caret_line_start_cell` computes the seed *through the same
  proc*, so the seed cannot outrun the bound, and `block_row_range` refuses rather than guessing. The
  recorded fix is an `exact` flag plus a refusal; widening one of two identical bounds would be the
  actual bug.
- ~21 `os.*` filesystem calls in the program layer are unconverted and inherit `core:os`'s
  registry-dependent long-path behaviour. All under `%APPDATA%\Newtpad`; reachable only via a long
  `NEWTPAD_SESSION_DIR`. Needs a `plat` read/write pair that does not exist yet.
- `zoom_pct` **and** `split_frac` carry the same save/load 0-handling asymmetry that `tab_width` just
  fixed — a hand-edited `settings.txt` with a `0` loads as the minimum but saves as the default.
  Third and fourth instances of the shape; both reachable only by hand-editing.
- CSS `url(https://x/a/*/b)` can now open a real block comment persisting to the next `*/`, because
  the old `//` swallow was accidentally shielding it. Judged worth it (a `/*` inside an unquoted URL
  path is essentially unheard of; quoted URLs are immune) and **pinned by a test asserting the losing
  behaviour**, so closing it later must be deliberate.
- `lex_yaml` has a Shape-A-*shaped* loop that is not a live bug — every `state_out` write happens
  above the capped loop and returns immediately. One edit from becoming real.
- 17 source comments across 8 files cite `.superpowers/sdd/task-N-report.md` paths, which are
  **gitignored and collide every batch**. Pre-existing; those citations were already dangling.

### Owed

- **Wyatt's live pass**, ranked: (1) a file with indented code and a ragged `.tsv`, and a mid-line
  click on a tabbed row — tab stops are the most visual change in the batch and *nothing here was
  verified against real GUI input*; (2) Settings ▸ Tab width 4 → 8 with a CSV grid and a markdown
  preview open; (3) Settings ▸ Ctrl+P ▸ `>Paste` ▸ Enter, then close the tab — it should close
  silently; (4) opening, saving and Save-As on a path over 260 characters, including from Explorer
  and by drag-drop; (5) Encoding ▸ Reopen on a mis-detected file.
- **Then `install.ps1`**, which this batch deliberately did not run.
- The two live passes still owed from before: §6x's theme tuning (Dark's syntax colours have been
  seen once) and §6z's batch-6 list.

### Unplanned finding: the release build time is no longer over the rule

§5 records `build.bat release` at **10.2 s** against the ~5 s rule, measured at v0.13.0, and §6aa
made fixing it batch 8's first item. Re-measured at the end of this batch, warm, three consecutive
runs: **5.12 / 5.07 / 5.07 s.** Release exe 1,060,352 bytes.

Nothing in batch 7 targeted build time, so the suspect was §6z's `NEWTPAD_TESTS` gating removing
`test_modes.odin` — now ~11k lines — from the release compile, with the 10.2 s figure predating it.
**A/B'd rather than assumed:** `build.bat release tests` is **6.94 / 6.91 s** against release's
**5.1 s**, so the harness is ~1.85 s of it and the gating is indeed what closed the gap. §5's entry
is updated with both series. **Batch 8 should not spend a task on this** — the rule is met to within
noise. Third time in this file that a debt entry outlived its cause; the entry now carries its
measurement so the next reader can tell.

### Operational traps found, for `docs/development-loop.md` §6

- **After `build.bat release`, `NEWTPAD_TESTS` gates out `test_modes.odin`, so *every* mode name
  falls through to opening the real GUI and hanging** — not just `drawcount`. More generally, **any
  unrecognized first argument does this**, which is how a typo'd mode name costs a timeout.
- **`build.bat` invoked through the Bash tool hangs**; run it through PowerShell.
- PowerShell 5.1's `Set-Content -Encoding UTF8` writes a **BOM into `.odin` source**. It did, to
  `menu.odin`, mid-batch. §6 already warns about the read direction; this is the write direction.
- The §5.3 bisectability loop **fails on every commit, including known-good ones**, unless
  `build\guarded.obj` and `build\newtpad.res` are copied into the extracted tree and the invocation
  carries `-resource:` and `/STACK:8388608`. Prove the harness on a known-good control first.

## 6ac. The horizontal scrollbar scrolled the wrong number (2026-07-27, v0.17.1)

Wyatt, from live use, within minutes of batch 7 merging: *"the horizontal scrollbar doesn't work when
in Ctrl+M and Ctrl+T views."* Both were real. Branch `fix/hscroll-grid-preview`.

**v0.17.0 was merged but never cut** — batch 7 landed under the overnight merge-don't-install policy
and no tag was made, so this release is the first one carrying it.

### What it was

The bar asked one question — how far can this pan? — of `doc_max_hscroll`, which only ever measures
the **widest source-text line**, and wrote its answer to `doc.h_scroll`. Neither is right outside the
plain text view:

- **The grid pans `doc.table_col`, by whole columns**, and has since before the bar existed —
  Shift+wheel drives it. `table.odin` contains **zero** references to `H_SCROLL`.
- **Markdown Preview has no horizontal axis at all**; it lays out to the pane width. Also zero
  references.

So in both views the bar appeared (source lines *are* long), dragged, and moved nothing. Markdown
**Split** was never affected — `doc_wraps` already returns true there, which the new tests confirm
rather than assume.

### The fix, and why it is shaped this way

`hscroll_model` (`main.odin`) is now the single authority for **which number the bar pans** —
`Cells` for text, `Columns` for the grid, `None` where the content lays out to fit — and the
geometry, the drag and the draw all ask it. `hscroll_set` is the only writer the drag uses, so it
cannot set a field the draw does not read. This is CLAUDE.md's "one layout per widget" applied to a
policy rather than a geometry, the same move `command_allowed_on` made in §6ab.

`table_cols_fitting` (`table.odin`) sizes the thumb using the same advance the draw uses, rather than
a second nearly-identical loop.

**One deliberate deviation from the option Wyatt picked.** He chose cell-level panning for the grid
over "scroll by whole columns"; the grid *already* pans by column via Shift+wheel, so cell-level
would have given one view two scroll models. Wired to the existing column pan instead, and told him.

### Worth keeping

- **The bug was reproduced before it was fixed.** Reverting the model prints the report back:
  `drag wrote h_scroll=152, which the grid never reads`. Nine assertions red sabotaged, zero clean.
- **Two self-inflicted errors caught by the discipline, not by luck.** The first grid fixture used the
  temp allocator for content `doc_from_content` takes ownership of (`owned_orig = true`), so
  `doc_close` freed temp memory — instant `0xC0000374` heap corruption, no output at all. And the
  first sabotage patched the *wrong occurrence* of an identical line elsewhere in `main.odin`, so the
  grid cases stayed green and looked vacuous when they were merely un-sabotaged. Both are arguments
  for reading which line the patch actually landed on.
- The new block reports through **its own counter**, not the shared `bad` — the pre-existing summary
  line beside it is `if bad == 0`, so an unrelated failure silently suppresses it. Same shared-counter
  smell §6ab fixed once already.

### The follow-up (v0.17.2): the bar moved on click and froze on drag

Wyatt, on the v0.17.1 build: *"it only moves when you click, not when you hold and drag."* A second,
independent bug that the first fix **made reachable** — the bar had to work before anyone could
notice it did not drag.

The read-only swallow (`main.odin`) consumes a press on the grid, a full Preview, or a Split's
preview half, because those take no caret. Consuming means zeroing `window.mouse_down` — **and that
is persistent platform state**, set on `WM_LBUTTONDOWN` and cleared on `WM_LBUTTONUP`. Zero it
mid-gesture and the drag dies twice over: the latch sees `!mouse_down` and clears itself, and
`WM_MOUSEMOVE` only updates `mouse_x` *while* `mouse_down` is set, so the pointer stops moving too.

The guard already excluded `scrollbar_drag`, `md_preview_drag` and `divider_drag`. **`hscrollbar_drag`
was simply missing from the list** — invisible for as long as the horizontal bar was dead in those
views, and invisible in the plain text view because `ro` is false there so nothing is swallowed.

Fixed by making the latch list a `Drag_Latches` struct behind one pure predicate,
`ro_surface_swallows`, so the list is a thing that can be tested rather than four `&&` clauses nobody
re-reads. The test asserts each latch vetoes the swallow **and** that an ordinary press still *is*
swallowed — without that second half a predicate returning `false` unconditionally would pass.
Sabotage (dropping `hscroll`) reddens exactly three cases.

**Checked for a second instance, per §4 of the loop:** the bottom-strip block ten lines below does the
same zeroing, but guards on `mouse_pressed` (a fresh press) rather than `mouse_down`, so a held drag
passes through it safely. One instance, not a class.

### Owed

Nothing was verified against real GUI input. Wyatt's pass: a wide CSV in Ctrl+T — **hold and drag**
the bar, not just click it — and confirm Shift+wheel still agrees with it; a long-lined `.md` in
Ctrl+M (no bar at all); and a plain long-lined text file (unchanged).

## 6ad. Keys and navigation (2026-07-27, v0.18.0, branch `feat/batch-9`)

Batch 9 of §6aa — the first of the two feature batches between here and the beta. Five items, 28
commits. Design in `docs/superpowers/specs/2026-07-27-batch-9-design.md`, plan beside it.

**Shipped:** a `keys.txt` user keymap overlay · bookmarks with `Ctrl+F2` / `F2` / `Shift+F2`,
persisted · find-match ticks on the scrollbar · click a filtered line to jump to it · and filter view
finally paints on the first frame.

### Decisions taken with Wyatt, 2026-07-27 — do not relitigate

- **Rebindable keys are a file, not a capture UI.** The UI is a whole widget (conflict detection,
  reserved chords, reset-to-default) and is its own batch; the file matches the shape `settings.txt`
  and the theme files already use. Revisit only if the file is painful in real use.
- **Bookmarks: simple toggle plus next/prev, persisted. No numbered bookmarks** — they would consume
  nine chords, and `Ctrl+1..9` is what most editors use for tab switching.
- Taken at the same time, for batch 11: **proprietary free-beta EULA**, and a **manual-check-only
  updater** (no background traffic — research §D lists no-telemetry as a hard expectation).

### What the batch had to work around

**Shift is not part of a chord.** `Binding` is `(key, ctrl, alt, ctx)`, and `commands.odin:252` and
`:294` both say so — §6y was caught by this once already. So bookmarks ship **one** cycle command
reading `ev.shift` for direction, and `keys.txt` **refuses** a `shift+` chord rather than silently
binding the `ctrl+` half. Silently binding something the user did not ask for is the worse failure.

**There were no F-keys in the tree.** `plat.Key` had none and `vk_to_key` no cases, so `VK_F2`
resolved to `.None` and every function key was swallowed. Adding F1–F12 **silently broke Alt+F4** —
the pump let Alt+F4 and F10 reach `DefWindowProc` only because `vk_to_key` returned `.None` for them,
an accident of the key set rather than a decision. Caught by the implementer, fixed via
`key_belongs_to_windows`, and rebased into the F-key commit so no commit in history carries the
regression.

### The lesson that generalises: what the compiler does and does not enforce

The implementer's first write-up said *"growing an enum puts zero pressure on code that switches on
values."* The reviewer tested Odin directly and that is **too strong** — a plain `switch` over an
enum *is* exhaustive, and compiler pressure did work here (the total `[plat.Key]string` array failed
to build until twelve rows were added). The accurate version, which is worth keeping:

> Odin's exhaustive `switch` and total array literals give **structural** pressure — every value has
> an entry. They give **no** pressure on **semantic** questions — which values must be treated
> specially. And none at all at the three sites that opt out: `#partial switch`, a `case:` default,
> and a **value comparison**, which is not a switch at all. `wnd_proc`'s `if key == .None` was the
> third kind, and `vk_to_key`'s switch is over `win.WPARAM`, not over `Key`. Growing an enum is a
> behavioural change at every `==`/`!=` site against it, and those are invisible by construction.

### The bound, and the plan's number being wrong

Filter's first paint adds a **synchronous** scan on the UI thread, which is a hard-rule violation if
the bound is wrong. The plan pointed at `SEARCH_SYNC_MAX` (256 KB) as the precedent. Measured, it
spends **13.90 ms of a 16.7 ms frame** on `[A-Za-z]+@[a-z]+` — a pattern someone might plausibly
type — and **fails outright in debug at 20.35 ms**. Shipped **`SEARCH_FIRST_PAINT = 64 KB`** instead.

Then the review found a **worse pattern**: `(the|fox|dog)+x` at 10.79 ms, and the budget was on bytes
*offered*, not consumed — `pt_line_end_cap` returns `p+cap` when it finds no newline, so a file with
no newline in its first 128 KB (minified JSON, a single-line dump) scanned **2×** the budget. Fixed
by reserving the run-on *inside* the budget, so regex first paint covers ~48 KB and literal still 64.
Re-measured worst case **10.98 ms release / 15.5 ms debug**. The falsifier is in the shipped test and
**gated** — it fails the suite over a frame — which is the "a test that has never failed proves
nothing" rule applied to a *number* rather than a branch.

**Also corrected: §6e's claim that "filter view shows an empty screen" was never literally true.**
`visible_next` falls back to the unfiltered document while `filter_lines` is empty, and has since
2026-07-19. The real defects were no rows on the first frame when the head of the file *did* match,
and a banner that said "searching" **forever** on a query with no matches. Both fixed.

### What this batch got wrong

**Six tests could not fail, and every one was found by sabotage rather than by reading.** One in
task 1, three in task 2, one in task 3 that the implementer found in their own test, and a sixth that
only the whole-branch review caught (`mark_bucket_h`, the entire shape-A guard against a track taller
than `MAX_QUADS` — every fixture used a 100–700 px track, so the guard could be deleted with the
suite green). The pattern across all six is the same: **the assertion measured the fixture, or the
buffer, or a value that was constant either way.**

**Two correct functions composed wrongly, and a structural invariant is exactly the check that could
not see it.** `bookmarks_shift_delete` collapsed a bookmark at `at+n` down to `at`; `bookmarks_shift_insert`
then declined to push it back out because its rule was `b > at`. Each half right alone. Result:
**bookmark a line, put the caret two lines above it, press Alt+Down, and the bookmark silently jumps
two lines up** — reachable also via replace-all on a newline-terminated pattern and paste over a line
selection. The invariant ("every entry is a real line start") held throughout, which is why 57
assertions saw nothing. Fixed by collapsing the two procs into **one** rule over one seam
(`pt_edit_replace`), so no pair of calls can express the old composition.

**Two draw-order defects that no per-task review could see**, both the batch-3 shape at a different
seam: every task reasoned about *one* neighbour in `render_frame` and none asked what runs *after* its
block or what else replaces the text pass. The bottom bar painted over the last 2.5% of the match
track — exactly the off-screen matches the ticks exist to show — and bookmark marks were drawn in
full Markdown Preview at source-line positions, pointing at nothing. Fixing the first meant collapsing
**five** copies of `h - CHROME_TOP` into one `scrollbar_track`.

**A test that asserted something the app did not honour.** `find_filter_click` set
`cursor == anchor` and the test agreed — but `find_merge` ran later in the same frame and converted
it into a selection, so clicking a filtered row and typing one character **overwrote the matched
word.** CLAUDE.md §6j's shape with the test on the wrong side of it.

### Deliberately carried

Regex first paint covers ~48 KB rather than 64 (the run-on is reserved inside the budget; both
alternatives were priced and worse). The debug timing gate uses a measured 1.4× multiplier, so the
release gate is the only real one and it sits at 67% used. `.Find_Open`/`.Filter_Open` still set
`doc.filter` directly, so "one path in and out" is not literally true. `doc_close` frees six other
`[dynamic]` fields without nilling them. `keys.txt` accepts plumbing commands the palette hides. No
marks on the Split preview bar and no bookmark marks on the scrollbar — the second mark kind is a
precedence-and-colour question, not free. §6d's block-boundary limitation gained one more instance.

### Owed

**Nothing in this batch was verified against real GUI input** — all five items are things you click or
press. Wyatt's pass, ranked: (1) **Alt+F4 still closes the window** — the regression that nearly
shipped; (2) `Ctrl+F2` / `F2` / `Shift+F2`, and a bookmark mark surviving a horizontal scroll;
(3) a refused `keys.txt` line showing `[KEYS.TXT: n LINES REFUSED ...]`, and `alt+f4 = Save_File`
being refused; (4) whether a 2 px amber tick reads on both the Dark and Light tracks, and whether a
dense set is informative or noise — if noise the fix is a taller bucket, not a dimmer colour;
(5) whether ~48 KB regex / 64 KB literal first paint is enough on his real logs; (6) click a filtered
row, then type.

## 6ae. Text operations (2026-07-27, v0.19.0, branch `feat/batch-10`)

Batch 10 of §6aa — **the last feature batch before the beta.** Three commands and a colour-rule file,
all from research §C's secondary list, all aimed at the log-and-data audience Newtpad courts.

**Shipped:** `Sort Lines` / `Sort Lines (descending)` / `Remove Duplicate Lines`, and
`%APPDATA%\Newtpad\rules.txt` keyword→colour rules.

### Decisions taken with Wyatt, 2026-07-27

Sort acts on the selected lines expanded to whole lines, or the whole document; ascending with a
descending variant; **no case-sensitivity or numeric-order options** (principle 3). Dedupe removes
**all** duplicates keeping the first, not `uniq`-style adjacent-only, which silently leaves
duplicates on unsorted input and reads as broken. Colour rules live in a file, global, naming
`Color_Role`s so a rule cannot invent a colour and reads correctly in both themes.

**Precedence was decided in the plan rather than at the keyboard: links > lexer > rules.** Rules are
lowest so they can never punch holes in real syntax colouring — a rule matching `error` inside a JSON
string would recolour part of a token and make correct code look broken, which is worse than a rule
not showing.

### The consequence of that precedence, and the honest fix

**On a `.log`, six of the nine rules the seeded file shipped as its own starter block did nothing.**
`lex_log` already colours `ERROR WARNING WARN INFO DEBUG TRACE`, so a rule for any of them is dropped
— measured one at a time against `drawcount`'s frame digest, six of nine byte-identical. The user's
first act after *Edit Colour Rules...* is to uncomment that block, and the file itself supplied the
expectation that then reads as broken.

The whole-branch review blocked the merge on it. **The precedence did not change** — it is right —
but the seeded header now names the six words `lex_log` owns, says plainly that a rule for them
changes nothing on a `.log`, and splits the starter block into "these show on a .log" and "these do
not, but do on a .txt". *A feature whose own documentation creates a false expectation is broken in
the only way the user can see.*

### What this batch got right, and it is worth copying

Sort and dedupe are **the strongest-verified feature of the last three batches**, and the reason is
one decision: **every assertion compares the whole buffer byte-for-byte**, never a line count or a
length. The reviewer drove 45 hand-built fixtures through it — empty document, `"\n"`, `"\n\n\n"`,
lone CR, CRLF without a trailing terminator, mid-line-to-mid-line selections, reverse selections,
mixed endings both orders — and found no path that corrupts a byte.

Two structural choices did the work. **`hi` lands at the last line's *content* end**, so the
trailing-newline question survives by construction rather than by a special case — those bytes are
never read and never written, and a CRLF region cannot end on half a terminator. And **the region is
read once and written once**, which is what actually delivers the single undo entry.

### What it got wrong

- **A live column rectangle turned "sort the selection" into "sort the whole file."** Every
  `command_mutates_doc` command not on an exception list gets `block_collapse_linear`, which is
  `anchor = cursor` — so sort then saw no selection and took the whole-document branch. Column-select
  five rows of a 200k-line log, sort, and the entire file reorders. Recoverable with one Ctrl+Z, and
  untested until the review found it. Now refuses with a note.
- **The plan named the wrong mechanism for the one-undo-entry property.** It credited
  `doc_batch_begin`/`end`; verified by deletion, that pair is **inert** here — remove it and five
  suites still pass, because `push_undo(.Replace)` never coalesces and both paths end identically.
  What delivers the property is the single write. Kept as the guard for when a second write appears,
  now commented as inert, and the plan is amended in place.
- **Two "cannot be falsified" claims were false.** A shipped comment said a stray `\r` cannot change
  sort order "because CR sorts before every printable byte" — TAB is 0x09, below CR's 0x0D, and
  `key` / `key\tvalue` in a CRLF file reorders. And `sort_split_lines`' count identity was justified
  by "`buf` never ends with a terminator", which is untrue when the region's last line is empty. Both
  conclusions survived; both reasons were wrong, and the reasons are what the next reader trusts.
- **`drawcount` never loaded `rules.txt`**, so the first before/after measurement was bit-identical
  and meaningless — a false green on the one instrument built to prevent exactly that.
- **The cost bound was aimed at the wrong lever.** The plan said cap the rule count; measured, cost
  at 64 rules spans **20,000×** depending on the *rules*, not their number. The bound that works is a
  second-byte index plus a per-row probe budget.

### Deliberately carried

The sort folds **ASCII case only**; non-ASCII compares by UTF-8 byte order, so `Ä`/`ä` do not fold —
defensible under principle 3, and bytewise UTF-8 *is* codepoint order so ordering stays sensible
within a script. A live column rectangle **refuses** rather than sorting the rectangle's row span
(sorting cells has two honest readings and principle 3 says offer neither). A rule pattern cannot
start with `#`; matching is case-sensitive; a match straddling a wrap boundary is not coloured; rules
do not reach Markdown preview or the grid. The per-row probe budget is a silent truncation, not a
refusal — the same shape as `HL_MAX_ROW_TOKENS`, with 10× headroom on the worst realistic row.

**Shape A, swept and confirmed, all pre-existing on `main` and none introduced here:**
`doc_move_lines`' `read_range` (`doc.odin`) ignores `pt_read`'s return and the fault flag across four
reads and then **writes** — a truncated mmap splices NULs into the document, and Alt+Up is a held key.
`block_text` is read-then-clipboard-then-delete on Cut. Sort's own instance was fixed here (it peeks
`pt_faulted` and refuses; **taking** the flag would have traded a corruption bug for a
recovery-never-runs bug). `doc.odin` first when this is picked up.

**Also carried from batch 9, still unmeasured:** `find_mark_rects` is O(matches) to 100,000 per
frame, the only non-viewport-proportional per-frame cost on the cumulative ledger. `drawcount` has no
timing yet — that is the natural next thing for it.

### Owed

Nothing was verified against real GUI input. Wyatt's pass: sort and dedupe on a real selection and on
a whole file (and confirm one Ctrl+Z restores it); the refusal when a column rectangle is live; and
*Edit Colour Rules...* — write `FATAL = Danger` on a `.log` and confirm it shows, then `ERROR` and
confirm it does not, which is the behaviour the header now explains rather than the bug it looks like.

## 6af. Ship-readiness (2026-07-27, v0.20.0, branch `feat/batch-11`)

Batch 11 of §6aa — the last batch before a public beta, and the first that is not about the editor.
It is about handing the editor to a stranger.

**Shipped:** the first HTTP in the tree (`platform/http.odin`, hand-declared WinHTTP) · `Help ▸ Check
for Updates` on a worker · a crash dialog that can open the crashes folder or a prefilled GitHub
issue · `LICENSE.txt` + `THIRD-PARTY-NOTICES.txt` · `installer/newtpad.iss` with `build-installer.ps1`
· a stubbed, documented signing step.

### Decisions taken with Wyatt, 2026-07-27

Installer: **Inno Setup**. Updater: **manual check only**, GitHub Releases API, no background traffic
— research §D lists phoning home as something this audience actively rejects. Crash reports: **open
the folder, offer a prefilled issue**, nothing sent automatically. **No beta expiry** — honour-system
per `research/newtpad-research-report.md:117`, which also removes the worst failure mode: a time bomb
that bricks every tester's editor if V1 slips.

**The license went round twice, and the second answer is the one to keep.** A hand-drafted EULA was
written, and Wyatt's call was that a bespoke AI-written license is the wrong artifact when standard
lawyer-drafted ones exist. It was dropped unpushed. Reading the actual PolyForm texts rather than
trusting memory then showed that **no single standard license covers all four constraints** — usable
at work, usable by hobbyists, plugins permitted, no redistribution:

| | commercial | hobby | new works | no redistribution |
|---|---|---|---|---|
| Strict | ✗ | ✓ | **✗** | ✓ |
| Internal Use | ✓ | **✗** | ✓ | ✓ |
| Shield / Perimeter | ✓ | ✓ | ✓ | **✗** |

**PolyForm Internal Use 1.0.0**, verbatim, on two grounds: it explicitly grants a *Changes and New
Works License*, so a community plugin is unambiguously permitted (Strict forbids new works outright
and is plugin-hostile), and it forbids distribution, which is what protects a product intended to be
sold. **Its hole is live and named below.**

### The finding that matters most, and it is about not losing work

Inno Setup's **default** `CloseApplications=yes` hands a running application to the Windows Restart
Manager, which asks via `WM_QUERYENDSESSION`/`WM_ENDSESSION` and **force-terminates anything that
does not comply**. `window.odin:539` handles `WM_CLOSE` and `WM_DESTROY` and nothing else — there is
no `WM_ENDSESSION` handler anywhere in the tree. So the default would have killed Newtpad, skipped
the hot-exit write at `main.odin:902`, and **lost every unsaved tab, silently, while the install
looked like it succeeded.**

`CloseApplications=no`, with `PrepareToInstall` posting a real `WM_CLOSE` to the
`NewtpadWindowClass` window and then waiting on the single-instance mutex for the *process* to exit
— not the window, because the process outlives the window during the session write. 60 s, then
abort with nothing written. **No `TerminateProcess` anywhere.** `AppMutex` is deliberately unset; it
would block before `PrepareToInstall` could run.

This is the requirement the whole task existed for: `install.ps1`'s answer has always been "close
Newtpad first, and never `-Force`."

### What this batch got wrong

- **The exit bound was misdocumented.** `UPDATE_TIMEOUT_MS` is **per WinHTTP phase**, not for the
  whole call — resolve, connect and send stack inside one `WinHttpSendRequest`, and
  `WINHTTP_OPTION_CONNECT_RETRIES` defaults to 5. The true worst case on a black-holed route is tens
  of seconds, not four. And there is **no `window_destroy` in this tree**, so the window sits on
  screen with a dead pump for the whole join and Windows ghosts it as "Not Responding". No data is at
  risk (`session_save` runs first). Comment corrected; the real fix is in §5.
- **A comment was backwards on the one call that works.** `WINHTTP_OPTION_DISABLE_FEATURE` is
  request-level only, so the session-level call silently fails — but the pair was commented as though
  the session set it and the request merely restated it, inviting someone to delete the working half.
- **`updatetest` reached the network on every run**, against a plan that asked for opt-in. Its
  sibling `httptest` complied and it did not. Now gated behind `updatetest live`.
- **A report claimed a `dropdown_w` regression that does not exist.** The new 35-char menu title was
  said to widen every dropdown; measured, the widest existing row is `Toggle_Preview` at 31 + `Ctrl+M`
  = 37. Worth recording because it is the one finding this session where the *implementer* was
  pessimistic rather than optimistic.

### Deliberately carried

- **The license grants a hobbyist tester nothing.** PolyForm Internal Use's only permitted purpose is
  *internal business operations*, and it is the installer's first page. Accepted knowingly as the
  cheapest of the four holes — but the beta audience is substantially hobbyists, so **this needs
  Wyatt's decision before the beta is announced, not after.** The standard fix is dual-licensing with
  PolyForm Noncommercial 1.0.0: two verbatim files, no bespoke text, hole closed.
- **The update worker is joined at exit, and should not be.** The join exists only because
  `Update_Check` lives in a local of `main` and `diag_shutdown` runs after `app_destroy`, so a
  detached worker would write into a dead frame and log into a closed sink. Move it to package-level
  storage and `update_stop` becomes `atomic_store(&cancel, true)` with no wait. ~15 lines.
- The updater goes permanently silent on any tag not exactly `vN.N.N` — correct code, an undocumented
  constraint on how releases must be named.
- `.iss` writes `REG_EXPAND_SZ` where `install.ps1` writes `REG_SZ` (same string, verified no
  duplicate PATH entry). No `.ico` yet. `install.ps1 -Force` still hard-kills, and that is the loop
  run after every merge.
- **Shape A, still open from §6ae:** `doc_move_lines`' `read_range` ignores `pt_read`'s return and the
  fault flag across four reads and then writes.

### Verified, and honestly not verified

Verified: 11/11 commits build (harness proven falsifiable first); 201 base tests; the ISCC-absent
skip exits 0; the `.iss` registration list matches `text_exts.txt` **exactly, 34 extensions** — the
plan said "~24" and `install.ps1` won; no certificate material anywhere; `build.bat` still one Odin
invocation.

**Not verified, and this is the batch where it matters most: the installer has never been compiled.**
Inno Setup is deliberately absent from this machine. `newtpad.iss` has never been run, and neither
has install, `/SILENT`, upgrade, upgrade-over-running, uninstall, the PATH code, the license page, or
the graceful-close path — **which is the single most important thing in the batch and the one whose
failure loses work.** Wyatt installing it on a real machine is the test.

### Owed — and this is now the beta checklist

**Wyatt's, and blocking a beta:** decide the hobbyist license hole; buy a code-signing certificate
(the pipeline is stubbed and ready; note `research/newtpad-research-report.md:116` — signing barely
helps SmartScreen for an unknown publisher, so budget reputation time, not just money); a storefront
and a landing page; and the two live passes — §6x's theme tuning, and a real pass over batches 7-11,
none of which has been verified against real GUI input.

**Buildable, not blocked:** `winget install JRSoftware.InnoSetup`, then compile the `.iss` and run it.

## 6ag. The two markdown views were never input surfaces (2026-07-28, v0.20.1, branch `fix/split-wrap-and-preview-readonly`)

The first two findings from the live pass §6af asked for. Wyatt: *"when i was in the rendered view even
though i cant see the cursor/flashing line i could still edit the file"* and *"on split view when i click
my cursor to somewhere on the raw / editable side, it moves my screen and then itll make me highlight the
entire page instantly."* Both were real, both were one bug written twice.

### The shape

Both views were built as **draw** paths and reviewed as draw paths. `markdown_draw` and `table_draw`
replace the text pass, `md_divider_rect` and `doc_editor_right` were tested against each other
(`splittest`), and `ro_surface_swallows` covers the mouse. Nothing asked what happens when you **type**
into them, or where a **click** lands. So the rule each needed was spelled out at its call site — 
`doc.table` at one guard, `doc.wrap` at another — instead of asked of the one procedure that owns it,
and the second view was simply forgotten at every site.

### Split: one widget, two row grids

`visible_next` decides wrapping twice. For the first visible row it asks `eff_wrap_at`, which asks
`doc_wraps` — word wrap **or** Markdown Split. For every logical line after that it asked
`line_wrap_decision`, which opened `if doc.wrap`: the raw field, blind to Split. So with Split on and
Alt+Z off, the draw and the hit-test laid out everything below the first row **unwrapped**, while
`doc_scroll`, `eff_row_start` and `doc_ensure_cursor_visible` — all of which go through `eff_wrap_at` —
kept wrapping.

The user-visible chain: a click low in the editor pane resolves through `doc_pos_at` (unwrapped grid) to
an offset the scroll machinery (wrapped grid) believes is below the viewport, so `doc_ensure_cursor_visible`
scrolls to "reveal" a line that was already on screen — *it moves my screen* — and with the button still
down, the next frame re-runs `doc_pos_at` against the moved view, giving a cursor far from the anchor —
*highlight the entire page*. `line_wrap_decision` now asks `doc_wraps`.

**§6ac asserted the opposite of this in writing**: *"Markdown Split was never affected — `doc_wraps`
already returns true there, which the new tests confirm rather than assume."* Both halves were true and
the conclusion was still wrong, because `doc_wraps` returning true says nothing about whether the layout
path **asks** it. That is worth more than the fix: a predicate being correct is not evidence that its
callers use it, and "the tests confirm rather than assume" was about a different test's subject.

The same bug explains the comment at `main.odin`'s Split draw — *"the editor pass above draws full-window
width, so its lines bleed into the right half"*. They bled because they were not being wrapped. The
repaint that hides it is still there and is now genuinely just a scissor stand-in.

### Preview: documented read-only, enforced nowhere

`markdown.odin` has called `.Preview` a *"full-window rendered view (read-only)"* since it was written.
The mouse honoured it (`ro_surface_swallows`); the keyboard never did. Typing ran `editor_input_rune`,
and Backspace, Delete, Enter, Tab, Paste, Cut, Undo, the sort commands and the whole-buffer line-ending
rewrite all reached the buffer through `command_dispatch` — every one of them editing at a caret that is
not drawn. `doc_read_only_view` (`doc.odin`) is now the single answer, consumed by the typed-character
loop and the mutating-command guard. Split is deliberately **not** in it: its left half is the editor.

**One extra hole found on the way, and it was already open in the grid.** Replace cannot go on
`command_mutates_doc` — in the search field that same `.Find_Confirm` is `find_next`, which a read-only
view must still allow — so the top-of-proc guard never saw it. It therefore has its own refusal in the
one arm that writes. Until this commit, the table guard's own comment claiming `table_edit_commit` is its
only buffer write was **false**, and had been for as long as it had been written. Ctrl+H, Enter in the
grid spliced the document.

### Verification

`mdviewtest`. The seam check compares the drawn row grid against the scrolled one row for row, then
asserts the consequence — a click on any visible row must leave `doc.top` put. Sabotage, one fix at a
time, rebuilt between each:

- `doc.wrap` restored → `drawn row grid == scrolled row grid` FAILs at row 3 (`drawn=1628 scrolled=1545`),
  and `a click ... leaves the view put` FAILs at row 27 (`top 1448 -> 1462`).
- guard restored to `doc.table` → `first through: Backspace`, length 41 → 40.
- Replace guard alone removed → length 41 → 39.

**Two things this got right that are worth copying.** The seam runs at *both* wrap settings: with wrap on
the two grids agreed even with the bug present, so a test covering only that case could never have caught
it — the passing configuration is part of the test, as the control. And the first Replace check used a
same-length replacement, so it rested entirely on the `modified` flag and would have missed a write that
forgot to set it; the replacement is now shorter than the query, and the sabotage output is what exposed
that, not review.

**What it got wrong:** the `doc.table`-sabotage run also reddened the Replace check, because the leaked
Backspace had already set `modified`. A contaminated signal is not a signal — it needed its own isolated
run to prove anything, and got one.

### Owed

- The **typed-character** half rests on `doc_read_only_view` being asserted directly; the loop it guards
  lives inside the frame loop and is not callable headless. Same arrangement as `ro_surface_swallows`,
  and it carries the same risk: `main.odin` can drift from the predicate without a test noticing.
- Wyatt's live pass over batches 7–11 is still owed; these were its first two findings.

## 6ah. UI foundation (2026-07-28, v0.21.0, branch `feat/batch-12-ui-foundation`)

The first batch of the UI overhaul (CLAUDE.md priority 2). Source material: a 21-section UI
specification produced with Claude Design, plus an HTML visual reference with the same content
rendered. Spec: `docs/superpowers/specs/2026-07-28-batch-12-ui-foundation-design.md`. Plan:
`docs/superpowers/plans/2026-07-28-batch-12-ui-foundation.md`.

**Shipped:** six new colour roles and both built-ins repainted warm · `hairline()` and `ui_px_even()`
· the §2 chrome metrics · a rounded-box SDF in the quad pipeline with a real-device readback test ·
the interface font separated from the document font.

### Read the specification the way it asks to be read

It says so itself, and it earns the caveat:

> This is a target state, not an audit of the codebase. It was written from screenshots,
> `Light Custom.theme`, and the colour-rules file — nothing else. **If the code and this document
> conflict on a fact, the code wins.**

Auditing it first is most of the value this batch produced, because **three of its sections describe
work that is already done**: §3 (DPI) is ~80% built — `newtpad.manifest` declares `PerMonitorV2` and
`window.odin:623` already does suggested-rect → resize → rebuild with *"Order matters"* written above
it; §4.1 (caption ownership) is complete; §14 (10 GB) is two-thirds built. Its 13 build steps are
about 8 batches, not 13, and the batch map is in the design spec's last section.

### Four values in the specification are wrong, and the tests are what said so

- **`scrollbar_thumb` is annotated "3.0 against bg_base" in both theme files and measures 1.42 (Dark)
  and 1.67 (Light).** Two themes, one mistake, so it is systematic rather than a typo — and §18 cites
  that 3.0 as a WCAG 1.4.11 compliance point, so shipping the literal values would have made an
  accessibility claim the palette does not meet. Replaced with values that measure 3.14 and 3.10, and
  `themetest` now asserts the pair so a later retune cannot quietly drop back under.
- **`syn_comment` is set to `text_muted`'s exact value in both files.** `themetest` has required those
  to differ since §6w, because the gutter line numbers are `Text_Muted` and sit immediately beside
  comment text — a fact no screenshot shows. Wyatt's call was to make comments green and keep the dark
  one muted; the check then caught the *first* green too (0.055 channel diff against a 0.10 floor).
- **`md_bold`, `md_list_mark` and `table_zebra` are aliases**, each set to the value of a role that
  already exists. Folded into `Text_Bright`, `Accent` and a derivation instead. Six roles, not nine.
- The §19 code shapes are illustrative and the spec says so; `Quad` keeps its name and
  `metrics_recompute` keeps its globals.

### The metrics work was smaller than the specification thought, for a good reason

§3 rule 3 — *"round every metric once, at the point of scaling, into a struct… never scale at the call
site"* — is a defect the spec correctly predicted from screenshots. But `metrics_recompute`
(`main.odin:1448`) **already writes 21 named globals in exactly one place**, and already carries the
incident: a value scaled at its call site *"was being scaled a second time by one of them, squaring it
and pushing the OS drag region into the content."* So this extended a working pattern rather than
introducing the spec's struct, per the spec's own §0.

The rule used for what earns a name: a value in §2.1–2.4, or one two procedures must agree on, or one
a hit-test and a draw both read. A genuinely local offset with one reader stays on `sx()` — 167
globals would be worse than 167 call sites, and `UI_SCALE`'s own comment says it exists for exactly
those.

**The scrollbar had one number doing two jobs** and nobody had noticed, because they were only ever
the same number: every "right edge of content" computation subtracts `SCROLLBAR_W`, and the track quad
used it as its width. Split into a 14px lane and the 8px bar drawn inside it, which is where §2.3's
6px inset comes from. Same shape as the `Border_Subtle` split `theme.odin` records as **still open**.

### The pipeline: three things the test found that reasoning had not

`quadsdftest` renders on a real offscreen D3D11 device and reads the pixels back — which needed a
readback path in `gfx.odin`. CLAUDE.md asks for a real device over arithmetic when the claim is about
the GPU, and this claim rests on `fwidth`, a hardware derivative no CPU port of the distance function
would exercise. It earned that:

1. **The pass bound no blend state at all** (*"opaque; don't inherit the text pass's blend"*), which
   was correct while every edge was hard. A distance field resolves its edge *in alpha*, so without
   blending every antialiased boundary wrote partial coverage as an opaque colour.
2. **A shadow's falloff lies outside the rectangle, and the pixel shader only runs where there is
   geometry.** Shadows rendered as *nothing whatsoever* until the vertex shader grew the quad by the
   blur radius.
3. **`fwidth` ramps coverage over the last pixel or two inside *any* edge**, so routing every quad
   through the field would have softened the border of every existing piece of chrome — measured at
   r=244 where it had been 255. `radius == 0 && softness == 0` therefore returns the colour and never
   touches the field. That bypass is the compatibility contract, not an optimisation, and it is what
   lets this land under the whole UI at once.

### Two things this batch got wrong

- **The plan's first draft cited three things that do not exist as described**: it invented
  `Font_Set.Ui` and a chrome-routing step when `Font_Set.UI`/`.Doc` have existed since the atlas was
  written (Task 5 shrank to one field and one load call); it told the implementer to "confirm" whether
  the theme key table is generated when it is keyed over `Color_Role` and therefore compile-enforced;
  and it described the metrics work as building a struct from nothing. All three were caught by
  checking the plan against the code *before* committing it — which is the plan self-review step
  earning its place, since `development-loop.md` §1 lists cited-but-nonexistent procedures as the
  characteristic plan failure.
- **The first `quadsdftest` read the wrong channel.** It asserted coverage on alpha, but the frame is
  cleared to *opaque* black, so every pixel returns `a=255` whether drawn over or not — three checks
  failed for that reason rather than for a defect in the shader. Coverage is the colour channel.

### Owed

- **The absorbed-set assertions in `themetest` are gone.** They required every role to still hold one
  of its pre-migration literals — the right guard while §6v's migration was in flight, and a lock on
  ever retuning the palette afterwards. All 25 fired at once here and not one reported a defect. The
  contrast pairs replace them.
- **§3.8's fourth alignment check is not asserted**, and `metricstest` says why: tabs start at
  `MENU_W` because the hamburger sits there, so the active tab's left edge is not meant to match the
  editor's left padding until batch 13 rebuilds the rail.
- **Monaspace embedding is batch 20.** Fonts resolve by filename from `%SystemRoot%\Fonts\`; embedding
  needs hand-written `IDWriteFontFileLoader`/`IDWriteFontFileStream` vtables and a rewrite of
  `THIRD-PARTY-NOTICES.txt`'s claim that the project *"bundles and redistributes no third-party
  components."*
- **Nothing passes a radius or a softness yet.** The pipeline is built and tested; the tab pills,
  menu panels, focus rings and shadows that use it are batch 13.
- **§19's gamma-correct linear blending is not done.** It changes every measured ratio in §1 and
  deserves its own before/after, not a line in a four-item batch.
- **No live pass yet.** Every claim here is a headless measurement; the chrome sizes, the warm palette
  and the green comments have not been looked at on screen.

## 6ai. Wyatt's first live pass on batch 12 (2026-07-28, v0.21.1)

Three reports, on branches `fix/scrollbar-grab` and the colour work merged with it. All three turned
out to be measurable defects rather than taste, which is the useful pattern: a live pass finds things
a headless suite is not looking for, and then the suite can be taught to look.

### "if i click and hold on one of the edges of the rectangle it shoots to make the cursor center"

Both scrollbars re-derived the scroll position from the raw pointer on **every frame of the drag**, so
a press-and-hold re-ran the rail-click jump continuously. Wyatt's own follow-up diagnosis was the
precise one: the rail-click jump is correct and *"it's overwriting the click, hold drag"*.

Two things had to change for the fix to be exact rather than approximate:

- **The vertical thumb's geometry lived inside `render_frame`, computed twice**, so the drag could not
  see the thumb at all — which is *why* it mapped the pointer instead. `vscrollbar_geo` is now the one
  layout, consumed by both draws and by the press hit-test. The hit-test reads the bar **as last
  drawn**, one frame stale, and that is the correct staleness: the question a press asks is whether
  the pointer was on the thumb the user can see.
- **The forward and inverse maps disagreed.** `geo` positioned the thumb across the whole track while
  the drag inverted across the thumb's *travel*, so pressing the thumb and holding perfectly still
  moved the document by ~3% of its length. A thumb travels the track minus its own height.

`hscrolltest` had a thumb round-trip and it passed throughout, because it round-tripped the thumb
**centre** through a `pos_at` that took a pointer and subtracted half a thumb — so it round-tripped
through the centring rather than through the geometry. **No test on either axis ever compared a drawn
thumb position against the position a drag recovers from it.** That is the gap, not the arithmetic.

### "as an orange/green colorblind person… not enough of a difference between the text and comments and strings"

Measured under simulation, exactly right: body text vs strings **dE 6.4**, strings vs numbers **12.8**.
Green strings beside amber numbers is the pair that collapses under red-green deficiency.

Red-green deficiency flattens the palette onto lightness × blue-yellow, so five hues cannot be told
apart by hue. **Strings moved to teal** (differing from amber on the axis that survives); **comments
stayed green** — the convention is worth keeping — but now carry their cue in being *dim*. Worst
adjacent pair: 6.4 → **15.7** (Dark), → **10.9** (Light).

**The values came from a search against the simulation, not from taste, and that mattered:** a
hand-tuned attempt at the same brief scored **7.9**, worse than the search *and* worse than it looked.
Chroma is capped so nothing turned neon, and contrast is capped at **both** ends — an unconstrained
search drove Light's comments to near-black to win on lightness, which is precisely the
"contrastmaxxed" outcome Wyatt asked to avoid.

`themetest` now simulates deuteranopia and protanopia (Viénot-Brettel-Mollon) and scores the worse of
the two. It checks only pairs that sit adjacent in real code: requiring *every* pair to differ is
unachievable under a deficiency that removes a dimension, and chasing it is what produces garish
palettes.

### "on light/dark it's a bit hard to see the text"

Not perceived weight — **live chrome text was drawn in `Text_Dim`**, the disabled-only tier at 2.9:1
(Dark) and 2.8:1 (Light), below the AA floor by design. `theme.odin` labels that role, in as many
words, *"DISABLED ONLY -- never live text."* It was carrying inactive tab labels, the close button,
the menu and palette accelerator chords, and a setting reading "Off". An inactive tab is not a
disabled control; it is a document you can click, carrying the filename you are looking for.

The decorative `Text_Dim` uses were left alone (scroll-hint arrows, markdown bullets and the quote
bar) — batch 14 re-picks those against new layouts.

### "it wasn't toggling in the viewport" (v0.21.2)

Reported as everything word-wrapping with no horizontal scrollbar, then withdrawn as unreproducible
with the detail that mattered: Alt+Z was not taking effect until the files were closed and reopened.

**Most likely not a defect in what it did, but in what it said.** Wyatt's `settings.txt` carries
`md_default 1` — `.Preview` — so every `.md` file opens rendered. In that view `hscroll_model` returns
early (a preview has no horizontal axis), `markdown_draw` lays out to the pane, and nothing reads
`doc.wrap`. All three symptoms, all designed.

What was **not** designed: `.Toggle_Wrap` flipped `doc.wrap` unconditionally in three views that
ignore it — the grid, Preview and Split — so the key did nothing, silently, with no way to tell that
from a broken build. It now refuses and names the key that leaves the view, matching block.odin's
`Wrap_On`/`Split_On` refusals. Refusing rather than flipping quietly is the point: a flip you cannot
see leaves the setting somewhere you did not choose, and you find out later in a different file.

**The diagnosis is unconfirmed and the hole is worth recording**: the status bar reads
`Markdown Preview (Ctrl+M)` throughout, so it should have said so the whole time. If a later report
describes the same symptoms on a plain `.txt`, this fix is not the cause and the search starts again.

**And this class is not reachable from here.** This environment cannot press Alt+Z, so "the key did
nothing visible" is invisible to every headless test. What is checkable — and now checked, with plain
text as the control — is that the command leaves the flag alone and posts a reason.

### Owed

- **`Text_Dim` misuse has no guard.** Nothing stops the next widget reaching for it; the roles carry
  the contract only in a comment. A draw-time assertion would need the text pass to know which role it
  was handed, which it does not.
- The batch-12 owed list (§6ah) is unchanged: nothing passes a radius yet, gamma-correct blending, and
  Monaspace embedding.

## 6aj. The shell (2026-07-29, v0.22.0, branch `feat/batch-13-shell`)

Batch 13 of the UI overhaul: the tab rail, the focus ring, caption geometry and the window floor.
Spec: `docs/superpowers/specs/2026-07-29-batch-13-shell-design.md`.

**Motion is dropped deliberately, and the reason is in the spec so it is not re-added by someone
reading §18.** 50ms fades mean waking the message loop per hover, which trades away the idle-cost-zero
property CLAUDE.md and §19 both state outright. For a notepad whose whole pitch is instant, it is the
least valuable thing in the specification and the only one that costs an architectural property.

### Six walkers, agreeing by coincidence

The rail had **six** places computing their own `x` from `MENU_W - tab_scroll` and stepping by
`TAB_W`. They agreed because the width was a constant. Two were already wrong in ways that hid:

- `tabs_drag_update` recovered a tab index with `int(rel / (TAB_W + TAB_GAP))` — meaningless the moment
  widths differ.
- `tabs_right` ignored `tab_scroll` entirely, **and it feeds the non-client hit-test that decides where
  the window can be dragged.** Wrong there is either a dead strip of rail or a tab you cannot click
  because the OS took the press as a window drag.

`tabs_layout` is now the one geometry. The extraction landed first, with widths still fixed, so
anything that moved on screen was a bug; variable width came second, on top of it.

### What the audit corrected about the spec — and about me

- **§4.2's dirty marker existed**, as a `*` prepended to the label in `tab_title`. I told Wyatt it did
  not exist at all; that was wrong, and the correction matters because prepending is *precisely* what
  §4.2 says not to do — it moves the truncation point the moment a file is modified. It is now a mark
  in a slot reserved on every tab whether occupied or not.
- **End-elision was losing the extension.** Middle elision keeps both ends, and sabotage shows why
  directly: two different files both render as `2026-07-27-batch-…`.

### Two places the specification was not followed, both deliberate

- **The focus ring is four edge quads, not one annular SDF instance.** §18 asks for the latter; the
  pipeline resolves a *filled* rounded box and has no annular term, and adding one changes every quad's
  shader for a shape a handful of widgets use. Recorded rather than silently substituted — swap it if
  the ring ever needs a radius that reads.
- **The `×` in the close button and the `>_` are still glyphs**, while minimise/maximise/close became
  geometry. The caption buttons had to change because they sit in the non-client strip and had to
  follow §2.1's sizing; the rest can wait for a reason.

### What this batch got wrong

**The first sabotage passed.** Reintroducing the uniform-width division in the seam test did not fail,
because with fixed widths the old arithmetic still agrees — the test was vacuous for the check that
mattered most. Rather than record it as covered, `tabseamtest` gained a hand-built *non-uniform*
layout where sabotage does fail. That case then failed immediately, and it was the **test's** arithmetic
that was wrong, not the code (a tab at `x=100, w=132` ends at 231, not 232).

The focus-ring test also failed for the wrong reason first: `g_theme` is filled at startup by the
product and is all-zero in a headless mode, so "is the ring drawn" answered no because every role was
transparent black.

### Wyatt's live pass on v0.22.0 (v0.22.1)

*"13 looks good other than the tabs not actually being pills"*, then a screenshot, then the palette
bug he had been chasing for days.

- **The tabs were never pills.** `TAB_H_96` was written into the batch-12 plan and never into the
  code, so a tab stayed `TAB_STRIP_H - sx(4)` — 36 tall in a 40 rail, hard against the bottom, rounded
  on its top two corners. **The radius was drawing the whole time; the shape was the browser tab it had
  always been.** Now 30 tall, centred with 5px above and below, rounded on all four, and `TAB_GAP` is
  the specified 3 rather than 1 (at 1px the pills read as one bar).
- **The orange line under the active tab was the focus ring escaping the rail.** It draws *outside* its
  element, so an element flush against its container pushes it past — bottom edge at y=43 in a 40px
  rail, painting over the menu bar. Wyatt read it as a highlighting bug, which is a fair reading of an
  accent line where nothing is focused. It now clamps to its surface.
- **The ring was lighting on every keystroke**, because it was gated on the platform's "last input was
  a key" latch — and typing a character is a key. Focus is about where input is *going*, and a
  character goes to the document.
- **The palette drew its text on half pixels.** Its origin is `(width - w) / 2`; at the panel's maximum
  width an odd window width put `x0` on a half pixel, so every glyph sampled between texels in the
  alpha atlas and the run came out smeared. That is the whole reason it looked intermittent, and why
  *"if i move the left edge of the window 1 pixel it goes to look normal"*. `snap()` now exists for
  coordinates text is positioned from.

**Two tests were passing on paths they never exercised.** The per-corner radius selection had only ever
been checked with `{10,10,10,10}` — which a mapping returning one corner for all four would also pass —
while the tab shipped a release on `{6,6,0,0}`. And `metricstest` now checks **both window-width
parities**: testing one proves nothing about a bug whose entire shape is parity.

### Owed

- **The palette's category and accelerator columns collide** (`CursorCtrl+Home`, `FileCtrl+Alt+S`) —
  visible in Wyatt's screenshot and already named in UI spec §7. Batch 14.
- **Nothing enforces the §5 drop order above the floor.** `WM_GETMINMAXINFO` stops the overlap, but
  status cells, the `+` and the menu bar do not yet drop in order as the window narrows — they simply
  stop being drawn when they no longer fit.
- **The rail does not scroll to follow the active tab** when it is off-screen; the overflow count opens
  the palette instead, which reaches it but does not show it in place.
- **No live pass.** Pills, the ring, the caption geometry and the elision are all unverified on screen.

## 6ak. The chrome surfaces (2026-07-29, v0.23.0, branch `feat/batch-14-surfaces`)

Batch 14: menus (§6), the command palette (§7), Settings (§11) and the status bar (§13).

### What the spec got right, and the one thing it did not

**§6's first complaint is already fixed here.** *"The check mark shifts the label — ✓ is drawn in the
text run"* — it is not; `menu_draw_dropdown` draws the mark and the label as separate calls, the label
at a fixed `x0 + sx(28)` gutter. The specification was written from a screenshot of an older build.
The other three §6 defects were all real.

**The palette collision Wyatt photographed** (`CursorCtrl+Home`, `FileCtrl+Alt+S`) was a column drawn
**left-aligned at a fixed 130px from the right** while the accelerator beside it was right-aligned — so
the gap between them was whatever the category's length left over. Both are now right-aligned into
columns sized from the widest value in the whole table, so neither moves as you type and the
accelerators line up vertically. That last part is the only reason to draw them in a mono face at all.

### The width budget, which is where this could have gone wrong quietly

Giving disabled rows a reason means the accelerator column sometimes holds `Markdown files only`
instead of `Ctrl+M`. `dropdown_w` budgeted for the accelerator alone, so the reason would have been
clipped **by exactly the width the shortcut used to need** — a defect that only appears on the rows
that are disabled, which are the rows nobody clicks. The wording is therefore a pure function of the
command (`command_disabled_hint`), separate from the decision about whether to *show* it, so the sizing
can see it. `menutest` asserts every dropdown fits its own widest row; sabotaging the budget back to
the accelerator alone fails on View at 304 against 344 needed.

Dropdowns are also sized **per menu** now. Every one used to inherit the widest row in the entire menu
bar, so File was as wide as View's longest item.

### Text_Dim again

The status bar was drawn in `Text_Dim` — the disabled-only tier at 2.9:1, labelled *"never live text"*
in `theme.odin` — on every frame. That is the third surface carrying it (tab labels and the accelerator
chords were the first two, §6ai). **The role still has no guard**, and this is the evidence that a
comment is not one.

### Owed

- **The status bar's cells are not clickable** (§13: *"Encoding opens the encoding menu, LF toggles
  line endings"*), and there are no dividers between them — it is two text runs, not cells.
- **§7's ranking is unchanged**: still the existing filter, not the spec's exact-prefix >
  word-start > anywhere with recency tie-breaks.
- **§11's page margins and row padding** are untouched; only the selected-row treatment changed.
- **No live pass.**

## 6al. Find, replace and filter (2026-07-29, v0.24.0, branch `feat/batch-15-find`)

Batch 15: UI spec §12. Decisions taken with Wyatt — move the bar to the top rather than fixing its
content in place, build the two missing search modes, and fold the filter band into `Accent_Wash`.

### The bar was hiding the status line

Find and the status line shared the bottom strip through **one `if/else`**, so opening find removed the
file's encoding, line endings and cursor position from the window entirely. They are independent now.
`doc_bottom_bar_h` answered two different questions depending on state; it answers one.

**`TOP_INSET` is deliberately a single value.** The filter banner and the find bar both inset the
content, and `row_baseline_y`, `row_rect_y`, `row_at_y`, `doc_visible_rows`, the markdown panes and the
table all measure from it. Two addends is how a hit-test ends up one bar out of step with the draw —
the §6j shape, on the one change most able to produce it.

### Moving the bar moved a hazard with it

The bottom strip has always swallowed a fresh press, because `doc_pos_at` clamps an out-of-range row
onto the last visible one. The **top had no such guard**, and `row_at_y` goes *negative* above the
content — so a click in the search field would have clamped to row 0 and silently moved the caret. The
guard moved with the bar. It swallows only a fresh press, leaving an in-progress selection drag to keep
auto-scrolling, for the same reason the bottom one does.

### Two search modes that did not exist

Search was **always case-folded**, with no way to ask for exact case, and there was **no whole-word mode
at all** — so §12's "three toggles, always visible" was showing one. Both are in the literal scan now.

Whole-word carries **one byte across block boundaries** rather than re-reading: the scan's buffer
overlaps *forward* by `len(q)-1` so a match spanning a boundary is found, but the character *before* a
match at a block's first byte lives in the previous block. Underscore counts as a word character, which
is what stops `cat` matching inside `cat_x` — and is precisely what a naive alphanumeric test lets
through. That is the case the test pins.

### The three holes, filled before moving on (v0.24.1)

All three were shipped visible and inert, which is the worst shape for a defect: it looks finished.

- **Regex ignored two of the three modes.** `{.Case_Insensitive}` was hardcoded into
  `create_iterator`, and there was no word handling at all. Whole-word is a **post-filter** on the
  regex path rather than wrapping the pattern in ``: the pattern is the user's, and splicing anchors
  into it changes what alternation means (`a|b` becomes `a|b`). Filtering the *result* asks the
  same question the literal path asks, through the same `is_word_byte`, so the two agree by
  construction.
- **An uncompilable pattern reported "no matches"** — indistinguishable from a pattern that compiled
  and matched nothing, and meaning something entirely different. It says so where the count goes, and
  the flag clears on the next search so a corrected pattern is not still marked invalid.
- **The chips were computed inside `render_frame`**, so they were drawn to look pressable with nothing
  to hit-test against. `find_toggles` is one geometry consumed by the draw and the click.

### Owed

- **No live pass.**

## 6am. Clearing the orphaned debt (2026-07-29, v0.25.0, branch `fix/orphaned-debt`)

Wyatt asked for everything outstanding that no future batch would pick up. Batches 16–20 cover §8, §9,
§10, §14, §15, §16, §17 and Monaspace; everything below belonged to a batch that had already closed.

### `Text_Dim` finally has a guard, and it needed one

The disabled-only tier at 2.9:1 was drawn as **live text three separate times** — tab labels (§6ai),
the accelerator chords (§6ai), the whole status bar (§6ak) — while `theme.odin` said *"DISABLED ONLY —
never live text"* on that role the entire time. **A comment is not a mechanism.**

`themetest` now `#load`s the program sources at compile time and counts `g_theme[.Text_Dim]` against a
per-file allowlist. That is the only mechanism available: Odin cannot introspect a package, and the
draw call takes a *colour*, not a role, so nothing at runtime can know which tier it was handed.

Seven of the eight remaining uses were misuse and are fixed (markdown bullets → `Accent`, the quote bar
→ `Md_Quote`, four "there is more" indicators and a palette hint → `Text_Muted`). **One survives and is
correct**: the guillemet dimmed at the end of a settings range — a control that genuinely cannot step
further, which is what §11.1 asks for.

### A dead field, and the bug hiding under it

`app.tab_scroll` was **declared, read in four places, and never written**. The rail had never scrolled,
so Ctrl+Tab could land on a tab that was simply not drawn — the overflow count said "+3" and the
palette was the only way to reach one.

Fixing it exposed a second bug: `place` **stopped advancing `x`** at the first tab that did not fit, so
every overflowing tab shared one position and the strip's total width was unknowable — which makes any
scroll offset computed from it nonsense. Positions are absolute now; visibility is a separate question.
Invisible for as long as the rail never scrolled, which was always.

### The rest

- **Status cells** (§13): dividers, each clickable to the command it names, and §5's drop order
  enforced — measured against what the left group actually needs, so it holds at any DPI and font.
  Previously the right group kept drawing until it collided with the left one.
- **Palette ranking** (§7): exact prefix beats any subsequence score, ties break by recency. Recorded
  in `command_dispatch`, where every route converges, so a command run from a *menu* teaches the
  palette too.
- **Settings page margin** 32 → 28, matching its own value column (§11).
- **The stale worktree is gone.** Its one unique commit was byte-identical to one already on `main`
  under a different SHA. The branch is kept — deleting that is the half that cannot be undone.

### What this batch got wrong

The palette ranking test dispatched `.Save_As` to seed recency. That command **opens a file dialog**,
which is modal, so the headless run hung with no output — the fall-through trap `development-loop.md`
§6 documents, reached from a direction it does not mention. The counter is seeded directly now.

### Still owed, deliberately

- **`src/renderer` and `src/ui` are still stubs.** I described §19's SDF pipeline as "the renderer
  extraction" during batch 12; it is not. It was built in `platform/quads.odin` and is a *prerequisite*
  for the extraction, not the extraction. CLAUDE.md's as-built caveat stands unchanged.
- **§19's gamma-correct blending** — it changes every measured ratio in §1 and wants its own
  before/after.
- **`\?\` long paths, program layer** — ~15 `os.*` calls under `%APPDATA%`, reachable via
  `NEWTPAD_SESSION_DIR`.
- **Arenas on VirtualAlloc** — CLAUDE.md's locked-decision row says build them or amend the row.
- **§3.8's tab-edge alignment check** — still not meaningful; tabs start at `MENU_W`.
- **No live pass on batches 12–15** beyond two screenshots.

## 6an. Gamma, and the last of the orphaned debt (2026-07-29, v0.26.0, branch `fix/remaining-orphans`)

The remainder of what no batch would pick up. Wyatt chose to ship gamma directly rather than behind a
setting or after a live pass.

### Blending now happens in linear light

Text was composited as `text*cov + dst*(1-cov)` on **gamma-encoded** values. That weights
partially-covered pixels wrongly and thins light glyphs on a dark page — §19 says so outright, and it
is one honest candidate for the chrome text Wyatt reported as hard to read.

The render-target **view** is sRGB-typed and both pixel shaders decode their colour. Two properties
make this safe to land under everything at once:

- **Opaque fills are unchanged by construction.** The shader decodes, the hardware encodes, so a solid
  quad lands on the bytes it always did.
- **Only blended pixels move** — glyph antialiasing and the SDF's edges. Measured: a square corner's
  antialiased pixel 215 → 236, the focus ring 183 → 201. Heavier, which is the fix.

The type is on the **view**, not the buffer: a view may only reinterpret a *typeless* resource, so the
offscreen texture became `TYPELESS`. An sRGB view over a typed UNORM texture is `E_INVALIDARG`, which
is what it returned first.

**A test was asserting the wrong answer.** `quadsdftest` demanded 100..155 for a half-alpha blend and
passed at 128. Half of linear 1.0 encodes to about 186; 128 is what you get by blending gamma-encoded
values, which is exactly the defect. The check now expects the right figure and names the wrong one.

### The program layer is off `core:os` paths

`read_entire_file` goes through `_fix_long_path`, which returns the path **unchanged** without the HKLM
opt-in — the registry dependency CLAUDE.md forbids relying on, and one that does nothing without a
manifest entry this app deliberately does not ship. So every program-layer read had a silent
260-character ceiling, reachable through `NEWTPAD_SESSION_DIR`.

`plat.file_read_all` closes it; the creates, deletes, existence checks and the theme write route
through `plat`. **`diag.odin`'s append-mode log handle remains** — it needs a `plat` append primitive
that does not exist, and it is the least damaging of the set to lose.

### Two debt entries were stale, not outstanding

- **Arenas.** CLAUDE.md's Memory row was amended on 2026-07-27 and no longer specifies them. §5 kept
  listing it as owed, and it was cited as outstanding several times after the amendment landed. The
  entry is now marked resolved rather than deleted, because the failure mode was re-reporting it.
- **§3.8's tab-edge alignment check** does not apply to this layout: the rail opens with the `>_`
  button by deliberate choice (§7.1), so the tab edge and the text margin were never two views of one
  measurement. Recorded as **declined**, not pending — it had been carried as "belongs with batch 13",
  and batch 13 has been and gone.

## 6ao. The gamma change shipped washed out (2026-07-29, v0.26.1)

Wyatt, within minutes of v0.26.0, with a screenshot: *"all washed out"*.

`ClearRenderTargetView` on an sRGB-typed view treats its colour as **linear** and encodes it on write —
exactly as a shader return value is treated. The caller hands it an sRGB value, because a theme file
says `#221F1C`. So the canvas came out a full gamma stop bright while everything drawn *on top of it*
was correct. Measured: `#221F1C` landed as `#66625D`.

**I asserted "opaque fills are unchanged by construction" in §6an and it was false.** It held for the
two shaders, and I never looked at the clear. That is the failure mode of moving a pipeline's colour
space: every producer has to move, and the one that is not a shader is the one you forget.

`quadsdftest` now reads the cleared canvas back and requires the bytes the theme asked for. It asserts
the **round trip** rather than a computed constant, because the property is that an opaque colour
survives the pipeline unchanged — which is what makes an authored hex the hex you see. Sabotage
reproduces `#66625D`.

It is the only such producer; every other colour reaches the target through a shader.

## 6ap. Markdown, part one (2026-07-29, v0.27.0, branch `feat/batch-16-markdown` + `feat/batch-16-rest`)

Batch 16 of the UI overhaul: §9.2's construct list, in the parser and the preview. Wyatt scoped it to
the 13 numbered items and skipped the four dashed ones (images, footnotes, raw HTML, setext).

### What landed

**Inline:** strikethrough (`~~`), backslash escapes, task list items, YAML front matter.
**Block:** nested blockquotes, fenced code coloured by its language tag.

**The escape fix reaches past markdown.** `C:	empile.txt` used to toggle italics and restyle the
rest of the line, and `\*` never produced a literal asterisk. The escapable set is restricted to
CommonMark's punctuation on purpose — escaping a letter is not an escape, it is a backslash followed by
a letter, and treating it as one eats backslashes out of Windows paths.

**Nested blockquotes were silently wrong**, not missing: `md_quote` stripped one `>` and returned the
rest verbatim, so `>> two` put the second marker into the quoted *text* and a reply inside a reply
rendered identically to a single quote.

**Fenced code resolves its lexer through `highlight_lexer_for`** by building a pseudo-path, rather than
growing a second tag→lexer table. One mapping means a lexer added for a file extension works inside a
fence for free, and the two cannot drift on what `cs` means.

### Caught on the way

The table column separator had been moved onto `Md_Quote` during the `Text_Dim` sweep. It is a table
border, which §1 assigns to `Md_Rule`. Fixed.

### Owed — and the largest item is deliberate

- **Concealment is NOT done.** Wyatt chose §9.4's "hide the marks on non-caret lines, like Obsidian"
  over dimming them. It is not built, and the reason is recorded rather than glossed: hiding characters
  makes the *drawn* column stop matching the *byte* column, and `line_cell_col` / `line_offset_at_cell`
  are the documented seam between those two. Concealment has to go **inside that pair and nowhere
  else**, with the seam test extended — which is a batch's work, not a tail-end addition to a long
  session that had already shipped one visibly broken release.
- **Links, autolinks and reference links** (§9.2 item 8) are unchanged — inline `[a](b)` works, the
  other two forms do not.
- **Lists do not nest visually** beyond their indent; `md_list` reports depth and the preview indents,
  but there is no per-level bullet cycling.
- **§9.3's preview type scale and proportional face** are batch 17 and untouched.

## 6aq. The first live pass on the UI overhaul (2026-07-28/29, v0.28.0 + v0.29.0, branch `fix/live-pass-0.27`)

**Read §6ar for the second release's summary and its cross-cutting findings.** This section grew as the
batch ran, so it carries per-task detail for tasks 1–3 (shipped as v0.28.0) and, from "Part two"
onward, for tasks 10–13 as well. §6ar covers the batch as a whole.

Wyatt ran [the v0.27.0 checklist](docs/live-pass-v0.27.0.md) against his daily driver and annotated it.
Seventeen defects. **v0.28.0 carried the first three**, cut mid-batch at his request so the fixes
reached his daily driver; the remaining thirteen shipped as v0.29.0. The spec is
[2026-07-28-live-pass-0.27-fixes-design.md](docs/superpowers/specs/2026-07-28-live-pass-0.27-fixes-design.md),
the plan is [2026-07-28-live-pass-0.27-fixes.md](docs/superpowers/plans/2026-07-28-live-pass-0.27-fixes.md),
and the live ledger is `.superpowers/sdd/progress.md`.

### What landed

**Chrome glyphs were drawn at fractional pixel positions.** An integer-sized glyph quad at a
fractional origin resamples across texel boundaries, which put a seam through every character in the
tabs and menus. Document text was never affected, because `text_char_width` rounds the advance so
column *n* starts exactly at *n·cell_w* — the chrome had no equivalent discipline
(`tab_base_y = ty + TAB_H*0.5 + UI_SMALL_PX*0.35`, and tab x positions off a fractional shrink step).
Fixed in one place, `text_draw_spans`, rather than in the dozens of callers.

**The viewport wasted a row, and the markdown preview overhung the status bar.** Both are row-budget
bugs but not the same one, and the *reported* cause was wrong: both `markdown_draw` call sites already
subtracted the status bar height. The real fault was that the loop bound compared a **baseline**
against the content bottom and then drew a full line height below it. Separately, `doc_visible_rows`
truncated the partial row away entirely.

**Fenced code blocks lost their state above the viewport.** `markdown_draw` began at `top_byte` with
`in_fence := false`, so scrolling past an opening fence rendered the block as prose *and* let the
closing fence toggle the state ON — turning the rest of the file into a code block. Wyatt reported
those as two defects; they are one lost bit. The plain editor had already solved this
(`doc_lex_state_at`), and the preview simply never asked.

### What this batch got wrong

**The plan's test code was wrong in all three tasks, in the way that matters.** Task 1's measured an
empty list (a device-less `Text` reports its atlas full, so nothing was recorded and "all positions
are integral" was vacuously true). Task 2's permitted a full row of overflow, and a second assertion
would have *failed a correct implementation*. Task 3's read lexer state directly — nothing it asserted
changed when the bug was reintroduced, so its own sabotage step would have printed `0 failures`.
Every one was caught downstream, none by the plan's self-review. **The lesson is narrower than "write
better tests": ask what value each assertion would reject.** Two of these asserted a property the bug
also satisfied.

**Two of the plan's root-cause hypotheses were wrong**, and the investigate-first steps are what caught
them — Task 2's `ybot` premise, and Task 3's "binary search the index", which is not implementable
over an alternating run sequence (no monotone predicate; galloping backward can step over a nearer
transition). The latter needed a sorted `opens` array of fence-open offsets instead.

**Task 2 introduced a regression and fixed it before merge.** Making the partial row clickable meant
`doc_pos_at` moved to the drawn budget while `doc_ensure_cursor_visible` stayed on the visible one, so
a click in the bottom sliver scrolled the view one line and a drag there scrolled one row *per frame* —
inside the band the code explicitly reserves as non-auto-scrolling. Exactly the §6j shape, inside the
task that had been warned about §6j.

**The plan cited four test modes that do not exist.** `seltest` fell through to the GUI path, opened a
window, and locked the exe against the next build. Verify a mode before citing it:
`grep -o 'os.args\[1\] == "[a-z]*"' src/program/test_modes.odin | sort -u`.

### Found on the way, unreported by anyone

- **The markdown lexer never recognised `~~~` fences** — only backticks. Seeding the preview from the
  lexer is sound only if both agree what a fence is, so tilde fences would have kept the bug intact.
- **Six of the eight extensions `doc_is_markdownish` admits had no lexer registered.** `.mkd`, `.mdx`,
  `.mdown`, `.mdwn`, `.mdtext` and `.mtext` reach Ctrl+M preview but resolved to a nil lexer, so the
  fence fix would not have applied to them at all. Both lists are now guarded against drifting again.
- **The drawer and the lexer disagreed about indented fences** in a way that is *parity*, not set
  membership: an odd number of 4-space-indented fence lines above the viewport flipped the seed the
  wrong way and painted code background over prose. That would have been a **new** wrong answer
  introduced by the fix. The two now share one indent rule.

### Owed

- **The fence fix has no end-to-end coverage.** Reverting `markdown_draw` to `in_fence := false` while
  leaving `md_fence_seed` intact leaves every suite green — a reviewer proved it. The draw needs a D3D
  device, so the seam is verified by reading code only. Closing it means driving `markdown_draw`
  through a headless GPU and inspecting the emitted `Md_Code_Bg` quads.
- **Keyboard navigation past the drawn boundary is untested.** Correct by inspection (the landing
  calculation is unchanged), but no assertion covers "cursor moves beyond `drawn` → view scrolls".
- **`fence_state` is not seeded**, so scrolling into the middle of a `json`/`c` fence whose content has
  an open `/* */` colours the visible remainder wrong. Bounded to the viewport; better than pre-fix.
- **Markdown headings can still overhang** the content box and are now clipped mid-glyph. Better than
  painting over the status bar, but the loop needs per-row height measurement to do properly.
- **The grid/CSV view still wastes its last row** — it stayed wholly on `doc_visible_rows`.
- **There is no scissor-rect facility anywhere in the renderer.** Task 2 used a cover strip, matching
  two existing precedents. A real scissor is its own renderer task.
- **Thirteen live-pass defects remain**, including both scrollbars, tab ordering, the link
  over-capture, and Replace All. See the ledger.
- **The horizontal scrollbar's range never shrinks within a session.** `Document.max_cells_seen` is a
  high-water mark: `doc_max_hscroll` scans only the visible rows (viewport-first) and raises the mark,
  never lowers it. That is what fixed *"the horizontal scrollbar only allows expanding if the large row
  is on screen"* — the range used to collapse the moment the wide line scrolled off. **The cost, which
  Wyatt accepted (2026-07-28) rather than pay for a background full-document scan:** delete the longest
  line and the bar keeps offering pan into content that no longer exists, for the rest of the session.
  Measured — one 400-cell line plus 50 short ones gives `doc_max_hscroll` = 323; after deleting the long
  line through `doc_replace_sel` it is still 323. Only a reload (`doc_reload_forced` replaces the whole
  struct) clears it. A correct reset would have to know the new widest line, i.e. rescan the document on
  every edit, which is exactly the work the high-water mark exists to avoid. **If this is ever revisited,
  the shape is the async resolver's**: a worker that scans off the UI thread and lowers the mark between
  frames. Note also that `doc_max_hscroll` is a getter that **mutates the `Document` from the draw path**
  — main-thread only, not idempotent, not job-safe.
- **Non-local link targets are not resolved on the UI thread** (task 9 of this batch, commit
  `97f92fb` + a re-review fixup). `GetFileAttributesW` on an unreachable UNC host was measured
  blocking the caller for over 100 seconds, and `links_layout` runs on the UI thread every frame
  Ctrl is held or Show-links is "always" — so a single dead `\\host\share\out.log` in a pasted
  build log froze the editor. `plat.path_is_local` (`file.odin`) now refuses to stat anything on a
  `DRIVE_REMOTE` letter or a bare UNC path, and `links.odin`'s `link_stat` is the one place link
  resolution touches the filesystem, so the refusal cannot be bypassed by any of the three routes
  (Ctrl+click, the table view, the Open Link command). **What it costs the user:** `\\server\share\x`
  and `smb://server/share/x` targets are permanently plain text — never underlined, never openable —
  and so is every link (including a plain relative one) inside a document opened *from* a UNC path
  or a mapped network drive, because the anchor folder fails the same check. Removable drives (USB)
  and RAM disks are unaffected; only `DRIVE_REMOTE` (and `DRIVE_NO_ROOT_DIR`/`DRIVE_UNKNOWN`/
  `DRIVE_CDROM`) are refused, not "anything but `DRIVE_FIXED`" — a re-review caught the broader
  version. **The real fix** is an async resolver: a worker that stats off the UI thread and feeds
  answers back into `link_cache` between frames, the same shape `watch.odin` already uses for
  external-change polling (copy inputs, work in private memory, merge once per frame, poll a cancel
  flag). Deliberately kept out of this batch as a design change, not a bug fix.
- **And the async resolver is owed as a TIME bound, not just as network coverage.** `links_layout`
  still performs filesystem stats **on the frame path** — up to three times per frame while Ctrl is
  held, every frame when Show-links is "always", and `doc.top` is part of the cache generation, so
  every scroll step re-stats the whole screen. The only bound today is `LINK_RESOLVE_BUDGET`, which
  caps a **count of stats, not the time they take**, and `path_is_local` only excludes `DRIVE_REMOTE` /
  `DRIVE_NO_ROOT_DIR` / `DRIVE_UNKNOWN` / `DRIVE_CDROM`. A **fixed** volume that happens to be slow —
  a OneDrive/Dropbox sync root, a filesystem filter driver from an AV product, a cold spinning disk —
  passes `path_is_local` and blocks the UI thread anyway. Measured: **3.32 ms/frame** scrolling a
  document with 200 missing local targets. Nothing in the tree makes that impossible; only the async
  resolver does, because it is the only design where a slow stat cannot be on the frame path at all.

### Part two: tasks 10–13 — checkbox tick, done-item colour, quote markers, front matter (2026-07-29, branch `fix/live-pass-0.27`)

Four more items off [the v0.27.0 checklist](docs/live-pass-v0.27.0.md), each its own commit
(`.superpowers/sdd/task-10-13-report.md` has the full per-task writeup: what the brief got wrong, the
test, the sabotage).

**What landed:**
- **Task 10 — the task-list checkbox's tick is centred on the box**, not low-and-right. It is now
  geometry (`md_tick_quads`, a stepped X of small quads) rather than a glyph, so the centring is exact
  by construction and mdtest asserts it to 0.05px.
- **Task 11 — a completed task item mutes every colour, not just the base-coloured prose.** Themed runs
  (bold, code, links, italics) used to ignore the mute entirely; `md_run_color` now applies it after role
  resolution, and `MD_DONE_MUTE :: 0.26` is a *derived* placeholder (solves `mute(Text_Primary) ==
  Text_Muted` for both themes, doesn't land exactly on either).
- **Task 12 — every `>` in a nested blockquote gets the same syntax-colour role**, not just the first
  marker (`src/base/lex_markdown.odin`).
- **Task 13 — YAML front matter draws as one card**, not a 2px bar per line (the old bar was the
  blockquote's own decoration, borrowed by accident).

**A 2026-07 review found eight defects in that landing**, fixed in the same branch:

- **A done item's prose was muted TWICE.** The done branch set the base colour to `Text_Muted` *and*
  handed it to `md_run_color`'s mute step, which lerps toward the page a second time — contrast against
  `Bg_Base` measured 5.4:1 → 3.58:1 in Dark and 6.0:1 → 3.28:1 in Light, both under the 4.5:1 floor every
  text role in `theme.odin` is annotated against. Fixed by keeping the base at `Text_Primary` and letting
  the mute step do the only muting (`md_task_prose_style`, `markdown.odin`).
- **The fix for that bug had no test coverage at the call site.** Sabotaging `markdown_draw`'s task
  branch directly (not the shared procedures underneath it) printed `0 failures` — mdtest only ever drove
  `md_run_color`/`md_mute` with hand-picked arguments, never asked what the draw itself passes. Closed two
  ways: `md_task_prose_style` is now the ONE procedure both the draw and mdtest call, and `mdtest` gained
  a draw-level pass (`md_draw_selftest`, `test_modes.odin`) that renders through a real offscreen D3D11
  device (the `quadsdftest`/`Headless_Gpu` precedent) and reads back actual pixels — the done-item prose
  colour and the front-matter card's row-advance are both verified against a REAL render, not a copy of
  the logic. **That claim originally read "sabotaging either call site now fails a test", and it was
  false in one direction** — the whole-branch review restored the *original* Task 11 defect
  (`task_col = g_theme[.Text_Muted]` with `task_mute` left at 0) and the whole suite still printed
  `mdtest: 0 failures`. The draw-level pass sampled only the **plain prose** glyph, and asserted
  `near(mute(Text_Primary, 0.26))` — which, by `MD_DONE_MUTE`'s own derivation, *is* ≈ `Text_Muted`,
  i.e. the pre-fix colour. It rejected "muted twice" and could not tell "muted once" from "not muted at
  all". Closed 2026-07-29 by sampling a **styled** run as well: the fixture is now ``- [x] IIII `II` ``
  and its undone twin, and the code span is asserted muted relative to the undone item's identical
  span. A styled run's colour does not depend on the base at all, so only the mute step can move it.
  Verified by re-running the sabotage: **2 failures**. The front-matter call site was already covered
  and still is.
- **The `MD_DONE_MUTE` self-test pinned an exact tier** (0.05 per channel) when the true dual-theme
  intersection is roughly [0.232, 0.264] — 0.003 from the shipped value, so a plausible eye-tune (0.30)
  already failed it with a message that said nothing about the constant being tunable. Reframed as
  direction/ordering assertions (mutes strictly toward the page, lands in the ballpark of `Text_Muted`,
  widened and explicitly labelled as bounding a placeholder) plus a new assertion on the PLAIN prose run
  specifically, which is the one the double-mute bug actually broke and the old test never reached.
- **The checkbox tick could leave a sub-pixel gap along its diagonal** (spacing `span/(steps-1)` came out
  to 1.15px against a 1px square) and, at a small enough box (`bs < 4·st`), **could escape the box
  entirely** (`arm` exceeding `bs`). Both fixed in `md_tick_quads`; the escape case is now in mdtest too.
- **Two `quads_draw` calls per done checkbox** (border, then tick) merged into one instance list and one
  call.
- **`md_front_matter_end`'s fence check read a shorter buffer (512B) than `markdown_draw`'s own**
  (`RENDER_LINE_CAP`, 8192B), so a line that trims to `` --- `` within the short buffer but not in full
  would be a fence to one and a plain row to the other, oversizing the card. Both now read the same
  amount.

**Placeholders, still awaiting Wyatt's eye** (unchanged from Task 11/13's own landing, restated here since
this is the entry that was owed): `MD_DONE_MUTE` and the front-matter card's surface/radius/inset are
first drafts, not tuned values — see their doc comments in `markdown.odin`. **The specific question for
the next live pass:** Wyatt's original report on front matter was "I don't know what this is supposed to
look like... it shows as muted, **I see the start and end `---`**, and I see like a quote bar on the side
but it's thinner" (`docs/live-pass-v0.27.0.md`). The card fix intentionally removes those visible `---`
delimiters — the card IS the delimiter now, per UI spec 9.2. Confirm that's what he meant, not just "stop
drawing the quote bar."

## 6ar. The live pass, finished (2026-07-29, v0.29.0, branch `fix/live-pass-0.27`)

The remaining thirteen of Wyatt's seventeen. Per-task detail for tasks 1–3 and 10–13 is in §6aq; this
section is the batch as a whole and the cross-cutting findings a per-task review structurally could not
see. Wyatt was asleep for most of it, having granted control to finish and continue.

### The defects he reported, and what they actually were

Four of the thirteen were not what the report or the plan said they were, and finding that out was worth
more than the fixes:

- **The vertical scrollbar stopping at 80%** was the thumb mapped against `doc.pt.length` instead of the
  scrollable range. `doc.top` peaks at `doc_max_top`, never the file length, so the thumb fell short by
  exactly the visible fraction of the file. The real defect was in `doc_scroll_to_fraction`, not
  `vbar_drag_to` where the plan pointed.
- **"Ctrl+H has no replace all"** — Replace All *existed* and was **dead code**. It hung off `ev.ctrl`
  inside `.Find_Confirm`, but `lookup_binding` matches `(key, ctrl, alt, ctx)` exactly and every `.Enter`
  row is `ctrl=false`, so the branch was unreachable from every route. The symptom is fully explained.
- **"The first `>` is green"** was not the table-separator role drift the plan suspected; `lex_markdown`
  tokenised only the first marker. And `Md_Quote` is unreachable from a lexer at all — it is a
  program-layer `Color_Role`, and lexers emit `Token_Kind`.
- **Tabs appearing mid-rail** was `app_add` reusing the first nil slot. The plan's premise that session
  restore stored slot indices was wrong — it already stored display order — but restore was still a
  second route, by *persisting and re-serving* a scrambled order.

### Found on the way, unreported by anyone

- **Replace All corrupted the buffer while reporting success.** `"aa"` over `"aaaa"` publishes three
  overlapping matches for four bytes; the loop applied all three, each splicing into what the last had
  written, producing `"b"` instead of `"bb"` — and returning 3. A wrong document with a plausible count
  is the worst combination there is. `find_keep_set` now takes the leftmost non-overlapping subset.
- **The link resolve-gate introduced a content-triggered denial of service.** Gating decoration on
  `link_resolve` put a `stat` on the frame path — up to three times per frame while Ctrl is merely held.
  A single dead UNC path in a pasted stack trace froze the UI thread for **over 100 seconds**, measured.
  Ctrl is held during Ctrl+S, so the unsaved buffer was held hostage. `watch.odin`'s own header records
  why: "the main thread must never block on the filesystem." Fixed by refusing non-local targets without
  any filesystem call.
- **The silent no-op on link activation existed at three sites**, not the one the plan named — the
  editor, the table view's Ctrl+click, and the `Open_Link` palette command. Neither of the latter two has
  a decoration gate, so Wyatt's report may well have come from there.
- **A done task item's prose was muted twice**, dropping contrast to 3.58:1 Dark and 3.28:1 Light —
  under the 4.5 floor every text role in `theme.odin` is annotated against.

### What this batch got wrong, and it is the same thing eight times

**The plan's draft test code was wrong in every single task.** Not occasionally — every one. The shapes:

- measured an **empty list** (a device-less `Text` reports its atlas full, so nothing was recorded and
  "all positions are integral" was vacuously true);
- asserted **integrality** when the bug was a 1px shift *between* integers;
- **subtracted the same global** production added, so a wrong value cancelled out of both sides;
- asserted a property **the bug also satisfies**;
- used a tolerance **loose enough to admit the defect** (1px, where the error was 0.34px);
- was verified only by **the number the function chose to report**;
- **would not have compiled** — six of seven procedure names in one task did not exist;
- and **would have failed a correct implementation** (an arithmetic error in the controller's own
  derivation of `MD_DONE_MUTE`: the real factors are 0.298/0.220, not 0.28/0.24).

Two survived to the whole-branch review and were caught only there: `mdtest` could not reject the
done-item colour defect, and `tabseamtest` could not reject the tab-gap defect — **the exact bugs Wyatt
reported, reintroducible with the whole suite green.** Worse, HANDOFF affirmatively claimed the coverage
existed. Both are fixed and both now bite under sabotage.

**The operational lesson, stated so the next session can use it:** "write a test" is not the discipline.
The discipline is *ask what value this assertion would reject*, and then prove it by reintroducing the
bug. Six of the eight above pass that question trivially once it is asked out loud.

### Also worth knowing

- **The plan cited four test modes that do not exist** (`seltest`, `keytest`, `scrollbartest`,
  `tablayouttest`). `seltest` fell through to the GUI path, opened a window, and locked the exe against
  the next build. List them with
  `grep -o 'os.args\[1\] == "[a-z]*"' src/program/test_modes.odin | sort -u`.
- **A headless-GPU markdown test now exists.** `md_draw_selftest` drives `markdown_draw` through
  `Headless_Gpu` + `gfx_readback_bgra` and samples pixels. That closes a class of blindness the project
  carried for two batches, and it is reusable — the fence-seed coverage gap §6aq lists as owed can now be
  closed with it rather than carried further. **That is the highest-value follow-up on the list.**
- **Task 16 correctly produced no code.** The encoding dropdown's width was measured against its own
  longest row and they match; the labels are simply long. "No defect, here are the numbers" is a
  successful outcome.

### Owed (in addition to §6aq's list)

- **The batch made the `renderer`/`ui` extraction harder in five places**, none fatal, all worth having
  before that work is planned: `find_actions` is UI geometry in a program-layer file that now depends on
  `UI_SCALE`, the text metrics, the keymap *and* document state at once; `vscrollbar_geo` stopped being
  arithmetic and became a document query (it walks the piece tree); `doc_max_hscroll` writes to the
  `Document` from the draw path, so the draw is no longer idempotent; `links_layout` performs filesystem
  I/O and owns a process-global cache, and the draw calls it; and `render_frame` now queries the live OS
  cursor inside the draw for a hover fill, against "events queue to the frame arena".
- **The front-matter card is a third consumer of the no-scissor cover strip.** Measured at 2170px tall
  for a 60-line block, drawn as one unclipped quad. A real scissor facility is its own renderer task.
- **`Replace All`'s Edit-menu row draws enabled and no-ops in table view and full Preview.** `item_enabled`
  consults `command_allowed_on` but not `doc_read_only_view`. Pre-existing pattern (`.Paste` has it too),
  but it is the same defect Task 15 deliberately fixed for the buttons, in the same commit that added the
  row.
- **Literal `$1` in a regex replacement writes the characters `$1`.** Pinned by a test so it cannot change
  silently, but Replace All made it far more reachable — it now has a key, a palette entry and a button.
  Product call for Wyatt.
- **`replace_sel_raw` does not clamp its range**, unlike `doc_replace_range`. Pre-existing and shared with
  `find_replace_current`, but making `find_replace_all` reachable widens the blast radius from one splice
  to many.

## 6as. The regressions the live pass created, and regex to a standard (2026-07-29, v0.30.0, branch `fix/live-pass-regressions`)

Five defects v0.28.0/v0.29.0 introduced or made reachable, plus one feature Wyatt asked for by name:
*"fix the bugs these generated that you mentioned… regex should be true to a standard."*
Spec: [2026-07-29-live-pass-regressions-design.md](docs/superpowers/specs/2026-07-29-live-pass-regressions-design.md).

### Regex replacement now implements the .NET / JavaScript substitution standard

`$1`–`$9`, `${n}`, `$0`/`$&`, `$$`. The standard was chosen because the find bar already matches VS Code
deliberately — Wyatt picked all-Alt toggles for that reason — so a user who knows one knows the other.

**Two things made this much harder than it looks, and both are worth knowing before touching it.**

**Odin's `regex.Capture` compacts unset groups out and silently renumbers everything after them.** With
`x(y)?(z)`, `pos[1]` is group 2. All three capture-building paths in the stdlib `continue` past every
unset pair and pack. There is no way to recover true numbering through the public API, so **Newtpad
drives the regex VM directly**. That couples us to non-public stdlib internals: a signature change
breaks the build (fine), but a *semantic* change to the `saved` layout would be silent. The `${9}` and
`\B` tests are the guard.

**The engine cannot anchor a match at an offset** — the compiler injects a forward scan and
`Assert_Start` is literally `sp == 0`. Captures are therefore recovered by re-matching over a window read
from the piece table, then **verifying the re-match reproduces the published span**. The window carries
one byte of left context (what `\b`/`\B` need) and runs to and *including* the line's newline (what `$`
needs).

**That last clause was a shipped data-loss bug for one commit.** Excluding the newline made `Assert_End`
true at every ordinary line end where the scan, over a 256 KB block, had it false. `/(a)$|(a)/` wrote the
wrong group on every line, and `/(ab)$|(a)/` fell back to empty groups and **deleted the captured text
from the document**. The span check does not save you: it accepts any *route* to the same span,
including a different alternation branch with different groups.

**Owed:** `$` is still window-relative on a line longer than `REGEX_SUBST_TAIL` (64 bytes past the match).
Bounded — verification rejects, groups go empty, `$0`/`$&` stay correct, no wrong bytes — but real. `^`
has the same shape and needs a 256 KB block boundary. A proper fix needs the engine to distinguish
end-of-window from end-of-string, which `core:text/regex` cannot express.

### The other five

- **Mutating menu rows now grey out in table view and Preview.** `item_enabled` consulted
  `command_allowed_on` but not `doc_read_only_view`, so `Replace All` painted live and no-opped — *the
  same defect the Replace All task had deliberately fixed for the buttons*, in the commit that added the
  row. `.Paste` had the identical hole; fixing the predicate fixed both.
- **The horizontal scroll range shrinks again when you delete the longest line.** The high-water mark is
  now keyed on `doc.revision`. Every revision bump is a genuine content change — nothing bumps it on a
  repaint, scroll, resize, tab switch or settings change — with one benign exception: `doc_set_line_ending`
  bumps it without changing any measured width, so LF↔CRLF momentarily collapses the range and it re-grows.
- **A non-local link now reveals in Explorer on Ctrl+click** instead of doing nothing. `explorer.exe
  /select` resolves the path in *its own process*, off our UI thread, so it costs nothing. Decoration
  stays off — we still cannot promise it will open.
- **Front matter shows its `---` delimiters again**, as muted text inside the card. Wyatt had said "i see
  the start and end `---`"; the card removed them and he was never asked. The card is `2 × line_h` taller
  for it. Still a placeholder.
- **Markdown rows are admitted against their own height**, so a heading is no longer let in against the
  body line height and then clipped through the middle of its glyphs. `md_row_geom` produces `ink` and
  `adv` once, consumed by the fit decision and the advance — the two-producers shape §6j records sixteen
  instances of.

### What this batch got wrong

**Two more tests that could not fail**, both caught only by the reviewer deleting the fix and watching
the suite stay green:

- The non-local-link fix had **no seam coverage at all** — the whole branch could be removed with
  `linktest` reporting zero failures, because the test only exercised the pure helper.
- The menu fix and its test both enumerated through **the same classifier**, so removing
  `.Find_Replace_All` from `command_mutates_doc` — the exact command the bug was reported for — broke
  nothing.

**An implementer caught themselves writing a third**, and their generalisation is the useful artifact:
*any test expression that calls the code under test is suspect.* Theirs located a row via the same
procedure that sized the card, so shrinking the card moved the expectation with it.

**A security coupling was left undocumented and is now recorded.** Dropping the stat means
`explorer_select_arg` builds `/select,"<path>"` by plain concatenation from arbitrary document text.
That is safe **only** because `is_delim` lists `"` as a token boundary, so a scanned token can never
contain a quote. Relax `is_delim` later to support quoted paths with spaces — a plausible request — and a
Ctrl+click becomes argument injection. A test now pins `"` as a delimiter.

**Process note, mine:** a sabotage experiment ended in `git checkout` on a file whose fix was still
uncommitted, and destroyed it. Commit the fix *before* verifying that removing it breaks something.

### Owed

- **Soft wrap is still not in the admit budget**, so a wrapped block at the bottom can overhang by its
  continuation rows. Affects every block kind equally. Producing that height ahead of the draw needs
  either a second walk of `md_draw_inline`'s word loop or a bound passed into it.
- **`render_frame` still mutates the `Document`** via `hscroll_model`'s `.Columns` branch and
  `md_table_ensure`. This batch removed one mutation, not the class.
- **`hscroll_model`'s `rows` parameter is unused** in the whole procedure.
- **Front-matter rows are no longer individually admitted** — the block draws whole (bounded at 64 lines)
  and the cover strip trims it on a very short pane.

## 6at. The preview stops being a monospace document, and Newtpad gets an icon (2026-07-29, v0.31.0, branch `feat/batch-17-preview`)

Batch 17: [UI spec](docs/ui-spec/newtpad-ui-spec-v1.md) §9.1's block/span/shaper model, §9.3's type scale,
§9.4's Split sync, and §16's application icon — the last of which was a **beta blocker**, since no `.ico`
existed in the tree at all. Thirty commits, all bisectable.

**The spec landed in the tree this session** (`docs/ui-spec/`). It had lived in a chat upload folder, so
batches 12–16 all cited it *secondhand* through each other's design docs and no session ever read the
source. That is how §9.3's "serif, **deliberately**" got carried forward as an unqualified "proportional
face", and how §16 stayed an unspecified TODO when it names a recommended direction and its exact
palette. Read `docs/ui-spec/README.md` before designing any UI change.

### What landed

**The preview no longer uses the character grid.** §9.1's argument is that it never needed to: the grid
exists to make caret arithmetic, column selection and hit-testing O(1), and the preview has no caret, no
selection anchor, no column and no editing. So it now has a block list, a span list per block, a real
proportional shaper, a layout cache, and a scroll offset in **pixels**.

**§9.3's type scale in full** — all seven heading sizes as `round(k * S)`, weight 700 from **real Georgia
bold** rather than the synthetic double-draw, the colour roles, body-vs-mono faces, all eleven
space-above/below values, 1.65 line height, the 72ch measure and 40px padding. Georgia because §9.3 says
serif deliberately — *"it is what separates 'document' from 'UI'"* — and because Wyatt chose not to embed
a face this batch. Source Serif 4 and Monaspace Neon ride with batch 20's in-memory font path.

**The icon: §16's "Caret on paper"**, seven sizes each drawn at its own size (the 16px and 20px variants
drop the third text line, because three 2px bars inside 16px mush), fixed warm paper in both themes
because Windows caches the icon and one that flickers looks broken.

### What this batch got wrong

**Three tasks refused to half-land work and proposed splits. Two were right, and that is the batch's best
outcome.** Task 2 was dispatched to do the whole rewrite and came back `NEEDS_CONTEXT` having found two
prerequisites nobody had scoped: `shape_run` took one face and one size per call, so §9.3's inline code
at 0.92 S mono *inside* 1.00 S prose was inexpressible — and it cannot be composed per-span, because
greedy breaking reaches **backwards** and rewrites already-placed glyphs when a word straddles a span
boundary. Separately there was no bold body face at all, so the type scale would have shipped its size
column and silently dropped its weight column. Both became task 2a.

**The whole-branch review found four blockers, and the worst was in the headline feature.** Scrolling up
inside the document's **first block** teleported to the top — 100% reproducible on any file whose first
block is taller than one wheel notch, which is any heading, any fence, any front-matter card, any
wrapping paragraph. `md_probe_back` returns `n == 0` exactly when the anchor is in block 0, and that
branch discarded the target it had just computed.

**And the assertion covering that region asserted the buggy value.** *"900px back up returns to the top
exactly (0/0.0)"* — the fixture only ever scrolled up from a position where `{0,0}` was correct. This is
the batch's sharpest lesson: **a point assertion at a convenient position is how a 100%-reproducible bug
ships.** What found it was a *sweep* — wheel reversibility over many positions and six fixtures — and the
same sweep found a second defect nobody had reported: `md_at_offset`'s clamp was inclusive, so it emitted
`px == gap + h`, a position that is really the next block's origin expressed in the previous block's
coordinates. 18–45% of wheel round-trips were not the identity, and the scrollbar could read a full block
ahead of the content.

**Ten sabotages came back green.** The review sabotaged 28 properties; 15 failed with assertions naming
the actual defect, and ten passed — among them §9.3's 72ch measure for *indented* blocks, the cover strip
without which the anchor block paints over the tab rail, `md_pane_owns`'s left bound (without which
Split's *editor* half routes to the preview), and `.Blank`'s revision key. All four now have tests. The
link seam was verified in x and **not in y**: the rect's `y` could move a pixel and the underline's
`base_y` nine, with the suite green.

**A guard that credited itself with a fix, twice.** `md_layout_slot`'s live-entry check was dead code —
LRU already provided the property — and the branch correctly found and deleted it. Then the branch's own
final commit added `md_split_click_gate`'s pane bound, which duplicated the identical predicate inside
`md_block_at_y`; removing either alone left the suite green. Deleted, and the two mis-named assertions
renamed to say what they actually test.

### Performance, measured rather than inferred

`md_preview_frac` was doing **two anchor-resolving walks inside the draw** — 1.95 ms of a 3.4 ms scroll
frame, more than `markdown_draw` itself, re-deriving geometry the draw had produced three lines earlier.
Against CLAUDE.md's *"scroll resolution must not happen inside the draw."* Now cached: **3.322 → 0.001
ms**, whole scroll frame **7.24 → 4.17 ms**.

Everything else inside budget: cold first pass 2.26 ms, warm 1.10, theme change 0.32, DPI 100→150% 0.31,
resize 0.42 per width step, edit 0.84.

### Size

Release **1,249,792** bytes against `main`'s 1,206,272 — **+43,520 (+3.6%)** for a shaper, a block model,
a layout cache, a pixel scroll model and an icon. The icon's first version was **+296 KB** on its own,
because its 256px entry was an *uncompressed* PNG — a quarter-megabyte for five rectangles, against
product principle 5. A hand-rolled DEFLATE took that entry 262 KB → 3.1 KB, and a later pass stored the
48 and 64 entries as PNG too, taking 24 KB off the branch.

### Owed

- **§9.3:** h6 caps and tracking (h6 is currently identical to h5); the *Preview font* setting §9.3 asks
  for; the caption/meta row (computed, deliberately unread).
- **§9.4:** preview selection and copy — **a silent omission, not a recorded deferral**; the heading
  tick-mark rail; the divider's `border_subtle` colour and 320px minimum pane.
- **§9.1:** the screen *below* the viewport is laid out; the screen *above* only on the scroll-up gesture.
  Disclosed and defensible — three screens per pass, three passes a frame, thrashes the cache — but not
  what §9.1 says.
- **An untagged or unknown-tag fence body draws on the proportional body face**, because the
  `fence_lex == nil` path falls through to `md_inline` whose runs carry no `.Code` style. There is no
  `odin` lexer, so most fences in this project's own docs render proportional. A product decision.
- **And a stronger suspicion worth its own task:** a fence body's slot heights came out pixel-identical
  under two font families with materially different advances, while inline code moved as expected — so
  something on the fence-body path is not advance-aware, and if so its wrap points are wrong.
- **`Md_Walk_Block.lay`'s pointer-safety argument holds only for `md_pass`**, the sole incrementer of
  `md_layout_pass`. Every `md_scroll_ctx`-based walk stamps entries with the *previous* pass id, so a full
  table can evict entries those walks hold. Safe today only because none of them dereferences `lay` — the
  first scroll-path consumer that does gets a use-after-free.
- **`MD_RUNUP_LINES :: 24` does not reliably clear front matter** (`MD_FM_MAX_LINES` is 64). Self-disclosed.
  **HANDOFF §4 Shape A, instance eight.**
- **"An edit rebuilds exactly ONE block" is fixture-specific.** Measured on the UI spec it is ~22 blocks
  per keystroke, because every `Blank`, `Table` and `Front_Matter` block keys on `doc.revision`.
- **What this added to the `renderer`/`ui` extraction debt:** `shape.odin` is three layers in one file (a
  pure line breaker, a GPU submit path that touches `g_draw`, and a DirectWrite metrics query);
  `Document.md_layout` puts a platform type permanently in the document model, ~75 KB per markdown
  document freed only by `doc_close`; `markdown.odin` went 1,113 → 3,214 lines and is now parser plus
  layout engine plus cache plus widget; `main.odin` gained four more widget procedures.
- **Links inside markdown tables are not clickable.** Disclosed, with the right reason: a table row's
  glyphs are placed in character cells, so emitting rects today means a second producer of the same
  positions — the defect this batch exists to remove. Owed: route a table row through `shape_spans`.

## 6au. The Split-resize crash, and the review that closed the gaps in the fix (2026-07-29, v0.31.1, branch `fix/split-resize-crash`)

Wyatt's daily driver: drag the right window edge in markdown Split view and Newtpad died with
`STATUS_ARRAY_BOUNDS_EXCEEDED` inside `plat.shape_spans`. §6at's shaper made every visible preview
block rebuild on every width change (`measure` is part of the `Md_Layout` cache key), and `on_resize`
ran that whole repaint on a **fixed 64 KB `mem.Arena`** over a **shared `@(static)` buffer**. Past the
arena's end `make`'s `#optional_allocator_error` drops the allocator error, the caller gets a
zero-length slice, and `shape.odin:246` indexes it. The fix — swap the fixed `mem.Arena` for a
per-invocation, growing `runtime.Arena` (`resize_temp_begin`/`resize_temp_end`, `main.odin`) — is
correct and genuinely cannot refuse short of process OOM. A review of that fix found four things
needing a fix and two claims needing correction; this entry is that review closing out.

### The test that documented the bug without preventing it

`resizetemptest` compared demand against the *old* 64 KB constant, so it would go on passing whatever
the new arena did — it never observed **growth**, the property the fix actually delivers. Proof: a
reviewer sabotage restored a fixed 256 KB `mem.Arena` over a shared `@(static)` buffer (reinstating
both original defects) and the suite stayed green. The test now also asks the allocator
`resize_temp_begin` actually produces for `RESIZE_TEMP_BLOCK + 1` bytes in one request and asserts it
succeeds — impossible on any fixed buffer, trivially true for a growing one. Sabotaged and confirmed:

```
  ok   the resize temp allocator refused nothing (0 refusals over 63 widths)
  ok   one repaint outgrows v0.31.0's fixed 64 KB arena, so 1 is not vacuous (102865 > 65536)
  ok   resize_temp_begin (growth probe) produced an allocator
  FAIL a single 262145-byte request (RESIZE_TEMP_BLOCK + 1) succeeds -- impossible on any fixed-size buffer (err=Out_Of_Memory)
resizetemptest: 1 failures
```

restored, and green again with `err=None`.

### A failed `arena_init` used to permanently desync the swapchain

`on_resize` returned before `plat.gfx_resize` whenever the arena failed to grow. v0.31.0 called
`gfx_resize` unconditionally (its `arena_init` could not fail). `window.resized` is only set
pre-callback (startup); once `main.odin` installs `on_resize`, nothing else ever re-syncs
`gfx.width`/`gfx.height` to the window. Under memory pressure, an `arena_init` failing on the *last*
`WM_SIZE` of a drag would leave the swapchain permanently mismatched with the window — content drawn
outside the viewport, hit-tests disagreeing with the draw, until the next resize that happened to
succeed. Fixed by hoisting `gfx_resize` above `resize_temp_begin`: `gfx_resize`/`gfx_create_rtv`
allocate no Odin memory, so this is free and can no longer be the thing that fails.

### A skipped test used to report success

`rt_run` returned `0` on a missing fixture or a failed `headless_gpu_init`, so the mode printed
`resizetemptest: 0 failures` with no `FAIL` token — a `Select-String -CaseSensitive "FAIL"` harness
would record that as a pass. Any machine without the fixture, or without a D3D device (RDP, CI), got a
permanent silent green on the one test guarding this crash. Same class as the fixture-below-
`SEARCH_SYNC_MAX` incident (`docs/development-loop.md` §3). **Decision: a skip now fails loudly rather
than passing silently** — both skip paths route through `rchk` with `ok=false`, so they print `FAIL
... UNVERIFIED` and count against `bad`. Verified from a directory without the fixture:

```
resizetemptest:
  FAIL could not open fixture -- resize regression UNVERIFIED (run from the repo root)
resizetemptest: 1 failures
```

### Two claims the review corrected

**The "one block" sizing claim was wrong.** `RESIZE_TEMP_BLOCK`'s comment said 256 KB covers "the
measured 100.5 KB preview plus the rest of the frame in one block." Measured at a realistic pane
height (the shipped harness pins pane height 900 and `UI_SCALE` 1, which cannot see this): the preview
alone asks for **174.7 KB at 2100px** and **210.7 KB at 3200px**. The rest of the frame draws out of
the same arena *before* the preview does, so the common case takes a **second** block, not one — 1–2
mallocs per resize frame. The judgment call holds regardless: `arena_init(256 KB)` + `arena_destroy`
measures **3.31 µs/frame** steady state (**6.41 µs** when a second block is taken) against 16,666 µs
at 60 Hz — 0.02–0.04% of budget either way. Comment corrected in `main.odin`.

**The "independent use-after-free from re-entrant `on_resize`" claim was not demonstrated.** The old
comment stated as fact that a DPI change resizes the window from inside `on_dpi`, causing `WM_SIZE` to
arrive nested with an outer `on_resize` still on the stack, and cited a comment line as if it were
code proving it. It is not: `on_dpi` only calls `metrics_recompute` and `text_reset_atlas`; the
`SetWindowPos` that actually resizes lives in `window.odin`'s `WM_DPICHANGED` handler and runs *after*
`on_dpi` returns — so the real sequence is `WM_DPICHANGED → on_dpi (returns) → WM_SIZE → one
on_resize`, not a nested one. The only message pump is `window_pump_events`, called only from the main
loop, never from inside `render_frame`. A fault-stack review found exactly one `on_resize` frame. The
aliasing bug in the old shared-`@(static)`-buffer design was real, and removing the static buffer
closes it regardless of reachability — but the comment now says what is actually known: a closed
latent defect, not a demonstrated crash mechanism. Hedged in `main.odin`.

### The three trap sites, and what removing the static buffer changed about them

All three ultimately trace to the same shape — an unchecked `make` past the arena's end returning a
zero-length slice that the next line indexes — but they are not identical:

1. `shape.odin:246` — the shipped crash. Indexes a `Span_Metrics` array built from an unchecked `make`.
2. `shape.odin:397` — indexes `boxes`, which is allocated on the **caller-supplied** `allocator`
   parameter to `shape_spans`, not a stray temp `make` inside `shape.odin` itself. Same shape, different
   producer: whoever calls `shape_spans` with a resize-scoped temp allocator and then dereferences the
   result owns this one.
3. `markdown.odin:2154` — `plat.shape_run`'s **persistent** allocator argument is passed
   `context.temp_allocator`, so a `Shaped`'s `glyphs`/`line_boxes` land on the resize arena. Benign
   today (only `.line_h` is read), documented in place as the adjacent footgun it is.

**A new invariant the growing arena creates, and nothing enforces it:** `resize_temp_end` calls
`arena_destroy`, which returns the block to the **heap** — unlike the old shared `@(static)` buffer,
which stayed mapped for the process's life. Any pointer that escapes a resize repaint's temp arena and
is dereferenced later is now a **real** use-after-free (freed, unmapped memory), not a stale-but-
readable value. Clear today — `Md_Layout`'s persisted fields are all on `context.allocator` and
`md_layout_free` deletes them through it — but it is load-bearing and audit-only. Documented at the
markdown.odin:2154 site.

### The systemic residual, unfixed on purpose

This batch fixed the resize path's OWN arena. It did not fix the shape everywhere: roughly 274 `make`
calls across the tree run on `context.temp_allocator` with `#optional_allocator_error` silently
discarding the result, unchecked. A genuine process-level OOM anywhere else in the frame still becomes
a bounds trap identical in kind to the one this batch fixed — this batch narrowed the blast radius of
*this* crash to zero, not the class of crash. Added to the §5 debt register.

### Amending CLAUDE.md's Memory row

The Memory row says *"Build arenas only if a measurement asks for them, and amend this row again when
you do."* v0.31.0's fixed `mem.Arena` was itself an unamended arena that row would have forbidden —
nobody amended it then, and that arena is what shipped the crash. `resize_temp_begin` needs its own
arena because it must not share the main loop's: an outer frame may be mid-way through that one when
`WM_SIZE` arrives. Measured (above): 174.7–210.7 KB real demand, 3.31–6.41 µs/frame cost. Amended in
CLAUDE.md (gitignored — will not appear in this commit).

### Owed

- **The 274-unchecked-`make` exposure** (above) — added to §5.
- **`markdown.odin:2154`'s temp-allocator-as-persistent-allocator footgun** — documented in place, not
  fixed; added to §5.
- **The persisted-temp-pointer use-after-free invariant** the growing arena introduces — documented in
  place, not enforced by anything; added to §5.

## 6av. Four live-use defects in the new preview (2026-07-30, v0.32.0, branch `fix/preview-partial-blocks`)

Wyatt's first real pass over batch 17's preview, all four reported with screenshots. Spec:
[2026-07-29-preview-partial-blocks-design.md](docs/superpowers/specs/2026-07-29-preview-partial-blocks-design.md).

### What broke, and why each was invisible to the suite

**A block that did not fit was refused whole, so the pane showed emptiness.** A heading rendered, then
~200px of blank; expanding the window **one pixel** made the entire following paragraph appear. Blocks
were atomic because `md_block_fits`'s own comment says *"there is no scissor rect in this renderer… so
the only way a block is not cut through the middle of its glyphs is for it not to be ADMITTED."* True for
a one-line heading; wrong for a paragraph of N shaped lines, and a violation of CLAUDE.md's *"No frame
ever shows emptiness."* The pre-batch-17 renderer admitted per source line and simply stopped
mid-paragraph. Now it admits per shaped line, which the shaper already had the boxes for.

**Preview tables ignored the measure entirely** and ran off the pane edge, because `md_layout_build`'s
`case .Table` returned *before* the span-building section — so a table got no spans, no shaping, and
nothing in its path knew the measure existed. Cells now wrap inside columns fitted to the measure, and a
row's height is its tallest cell.

**Clicking the preview in Split shifted the editor.** That was §9.1's click-to-sync working as designed;
**binding it to a plain single press was the defect.** A single click is how people focus a pane. Moved to
a double press. `mouse_count` turned out to be the *press index* within a double-click cluster, wrapping
3→1 — not a gesture count.

**"It's not respecting the spaces all the time"** was **none of the three things it looked like.** Runs of
spaces do not collapse (the preview is *more* literal than CommonMark), indentation is preserved, and the
shaper drops nothing — 0 space drops across 175 blocks. The real cause: `md_table_cols` was fed
`text_char_width`, which rounds the mono advance to a whole pixel **for the editor's grid**, while table
cells are laid out by the proportional shaper at the font's *real* advance. 8.0000 against 8.2471 at 16px,
so every table cell at its natural width broke at its last space and dropped a word onto a second line.
**The rounding error changes sign with document size** — which is exactly why `mdtest`'s `px_=24` table
sections were all green while the shipped 16px default was broken. The new test sweeps sizes and asserts
its own precondition that the sweep covers the broken side.

### Found on the way

**An `_` inside a word opened emphasis and ate itself.** `(stb_sprintf aside)` drew as
`(stbsprintf aside)` and italicised the rest of the block. CommonMark specifies that `_` cannot open or
close emphasis intraword — the asymmetry with `*` exists so identifiers survive — and this repo's own docs
are full of snake_case. Fixed with a flanking test at the two `_` branches.

### What this batch got wrong

**A guard was armed for a predicted failure, and it fired.** Batch 17's review found that
`md_kind_lines`' divisible set had to be *exactly* the kinds reaching `shaped_draw`, with nothing
enforcing it, and predicted the failure verbatim: shaping table cells would make `.Table` reach
`shaped_draw`, and if it were not simultaneously added to the divisible side a wrapped table would
**silently render one line** while `mdtabletest` stayed green. A deferred panic was added for exactly that.
The tables task then hit it. **This is the first time a predicted-and-guarded failure was caught by its own
guard rather than by a user** — worth repeating as a technique.

**Two more vacuous tests, both proven by sabotage rather than argument.** The per-line task shipped a
thumb that pinned at its 24px floor for the whole traversal of a paragraph taller than the pane and then
snapped — nothing in the suite read `thumb_h`. And the tables task's entire column-alignment section
rejected nothing: neither fixture row actually wrapped, so the assertion reading *"though one row's other
cell wraps"* compared two identical one-line rows, and a real "columns don't align" sabotage passed green.
**That is eight batches in a row where the draft test code was wrong**, and the recurring shape is the
same: an assertion whose fixture does not reach the condition it names.

**A report claimed a perf fixture change was reverted when it was not**, so a published baseline moved
silently. `mdperftest` also had no threshold at all — it printed and unconditionally reported `0 failures`.
It has one now.

### Owed

- **§9.2 item 6 asks for zebra rows in the preview table.** Still unimplemented, and the tables work
  doubled down on per-column rules instead. Pre-existing, not introduced here.
- **The oversize table fallback drops real columns as a first resort** — a >1 MB table is bounded to 4
  columns at 16 cells, while the measured path squeezes toward 1 cell before dropping anything. The cheap
  honest fix keeps the O(1) property: scan the entry row for its own cell count so the count is not
  invented.
- ~~**`md_link_at` has no y bound**, and neither call site applies one, so a `forced` oversized block's
  link rects stay clickable past the status bar.~~ **FIXED** in batch 18. `md_preview_link_at`
  (`markdown.odin`) is now the one entry point for both the hand cursor and the Ctrl+click, and the
  bound is inside it, applied to the POINT rather than to the rectangles — one bound, and a straddling
  rect keeps exactly its visible half clickable. Bounding the rects in `markdown_links` was rejected:
  it needs the pane box in a second place, and it would make `mdtest`'s partial-admission sweep pass
  by construction (its "no drawn line's bottom exceeds `ybot`" is only a real assertion while that
  producer still reports overflow). Covered by `mdtest`'s `md_link_bound_selftest`, which measures the
  overflow before probing it.
- **Every source line is its own `.Para`**, so two adjacent prose lines look like two paragraphs.
  CommonMark joins them with a space at the break. **A design question, not a bug** — and the one remaining
  reading of Wyatt's "spaces" report if the table fix turns out not to be what he saw.
- **The intraword fix is a per-delimiter open/close test, not a delimiter stack.** An unmatched `_` opener
  still leaks italics to the end of the block — the same pre-existing gap `*` has.
- Partial table admission is correct but untested; `mdtabletest` still cannot fail for any
  table-*rendering* reason at all.

## 6aw. The table view's appearance, and three data paths that wrote to the wrong place (2026-07-30, v0.33.0, branch `feat/batch-18-table-view`)

**Batch 18 is partial and shipped anyway**, on Wyatt's call, because one of the defects in it modified
files. Spec: [2026-07-30-batch-18-table-view-design.md](docs/superpowers/specs/2026-07-30-batch-18-table-view-design.md).
Tasks 1–2 of six are done; row numbers, column fit, numeric alignment, sort, malformed-row marking and
the summary row are still owed, along with §15's empty tab and §8's editor details.

### The table view got §10's appearance

Wyatt asked directly whether the CSV work had shipped. It had not — the view had cell machinery, editing
and links, but none of §10's treatment.

**A `table_zebra` colour role had to exist first.** `grep Table src/program/theme.odin` returned nothing,
and §10's central claim is *"Column rules are gone. `table_zebra` carries the eye instead."* Then: column
rules deleted in favour of zebra banding (§10 — a line per column is *"8 extra quads per screen and it
makes the grid louder than the data"*), an em dash in empty cells so a blank column stops reading as
broken parsing, a real sticky header (`bg_raised` + a 1px `border_strong` rule), and §10's metrics —
header 30px, rows 26px, padding `0 10`.

**§10 was overruled on one colour, deliberately.** It names `text_dim` for the em dash, but `theme.odin`
labels that role "DISABLED ONLY — never live text" at 2.8:1, below the AA floor, and §18 justifies the
exemption as WCAG's *disabled-control* exemption. The em dash is live content whose entire job is
distinguishing "empty, and we parsed it" from "missing". `Text_Muted` (4.9/5.4) instead. **That one
decision also covers §10's row-number gutter and §15's empty-tab hints** — recorded in §5 so it can be
overturned in one place rather than three.

### Three data paths that wrote to the wrong place

**The find and filter bars were writing into the document.** Wyatt reported `Ctrl+V` pasting into the
viewport, unremovable while the bar had focus. The hole was `resolve_key`'s `.Find` → `.Editor` fallback
for **every** Ctrl/Alt chord, so `Ctrl+X`, `Ctrl+Z`, `Ctrl+Y`, `Ctrl+Backspace` and `Alt+Up/Down` wrote
too — and since the filter bar *is* the find bar, plain Find and Replace had the same hole. **The document
did become `modified`**: dirty tab, save prompt, no undo without closing the bar, with `pt.length`
measured walking 18 → 6 → 18 → 6 → 0 across six writers. Fixed at the context resolution, so the class
rather than the instance. Full detail in §5.

**A cell edit that scrolled off its own row wrote to the wrong line.** `doc.table_edit_row` is a *visible*
index while `table_edit_s/e` are absolute bytes captured at edit start. Seven scroll routes existed and
only two committed the edit. One per-frame guard now asks the seam directly rather than adding a commit
to each route — the resize is not a scroll route at all and would have been missed again.

**Link rects below the pane were invisible but clickable.** `md_link_at` had no y bound and neither call
site applied one, so Ctrl+clicking the status bar could open a link the user could not see.

### What this batch got wrong

**A guard shipped that could not do the job its own HANDOFF entry claimed.** The cell-edit anchor compared
byte *offsets*, so permuting equal-length lines — a fixed-width CSV with zero-padded IDs, ISO dates and
fixed status codes, which is what exports look like — left the r-th line starting at the same offset. The
guard passes and the edit writes onto the wrong row. **Not reachable today because no sort exists: it was
a trap laid precisely for the task that builds the sort, in the entry that task would read.** Now anchored
to the line's own bytes, and `table_edit_commit` refuses a stale span rather than committing it. A
generation counter was rejected because the sort's author has to remember to bump it — the exact class of
miss the one-guard design closes.

**A mode whose assertions could not fail, running nowhere.** `keytest` had the find-bar hole *asserted as
correct behaviour*, and its `key_chk` neither counted failures nor set an exit code — so it printed `FAIL`
and exited 0. It was also a two-argument mode, so no sweep ran it. All three fixed. The question it
raises is the useful one: **what else does the suite pin that nobody decided?**

**Two more tests that rejected nothing**, both proven by sabotage rather than argument: the grid had two y
producers — `table_row_rect_y` for the band, `table_row_baseline_y` for the glyphs — and `tablegridtest`
probed only the band, so a **full-row** divergence between drawn and clickable passed every suite. And
§10's colours, the rule's thickness and the band's parity were entirely unasserted; changing all three at
once left everything green. **That is nine batches running where the draft test code was wrong**, and the
shape is the same every time: an assertion whose fixture never reaches the condition it names.

**Page Down in the grid scrolled backwards.** `doc_scroll_rows` was introduced because "three things have
to hold the same number." There were four; the page keys got the editor's count.

### Owed

- **Batch 18 tasks 3–6:** row numbers, column fit, numeric right-align, header resize; then sort,
  malformed-row marking and the summary row; then §15's empty tab and §8's editor details (of which the
  caret blink is the one item with a non-obvious interaction — it needs a wakeup the frame loop schedules).
- **Zebra parity is viewport-anchored**, so bands invert on an odd-row scroll. Parity needs one *bit*, not
  a count, and should ride on whatever group B decides for the row-number gutter's absolute index.
- **The sort inherits two constraints nothing enforces:** keystrokes are dropped on a reorder (a UX
  decision worth making deliberately rather than inheriting), and `Sort_Lines` is still refused in table
  view by `doc_read_only_view && command_mutates_doc`, so enabling it means loosening that guard.
- **`keytest`, `palettetest`, `lineidxtest` and `resavetest` exit non-zero; nothing else does** — notably
  not `tablegridtest`, which asserts a hundred things about a data-loss seam and still only prints them.
  Correct in each case that has one, but the suite's failure signalling is inconsistent and a sweep that
  greps for `FAIL` case-insensitively matches "0 failures"; worth deciding once for all modes.
- Two asymmetries left by the find-bar fix: `Alt+Shift+Left/Right` still extends a column rectangle from
  the find bar while `Alt+Shift+Up/Down` no longer does, and `Ctrl+C`/`Ctrl+A` still act on the document.
- `find_paste` truncates silently at 1024 bytes — defensible for a one-row query field, but nobody was
  asked.

## 6ax. The rest of the table view, and the index that three features were waiting on (2026-07-31, v0.34.0, branch `feat/batch-18-rest`)

Batch 18 finished — §10 groups B and C — plus three of the four queued bugs and the exe's missing
version resource. 34 commits. Plan:
[2026-07-31-batch-18-rest.md](docs/superpowers/plans/2026-07-31-batch-18-rest.md). Wyatt's scope call
kept §15's empty tab and §8's editor details owed.

### The blocker nobody had named: there was no absolute row index

Three separate §10 rules were unbuilt for the same reason, and `table.odin` said so in its own words —
zebra parity rode the *visible* row index because *"a data row's absolute index is not knowable without
counting newlines from byte 0, which is unbounded on a multi-GB CSV"*. Row numbers need it, the sort
needs it to enumerate rows at all, and §6aw had already deferred parity to *"whatever group B decides
for the row-number gutter's absolute index"*. `Line_Index` walked every newline on a worker thread and
published **only a total**.

So the first task was §14's owed sparse index, which `requested-features.md` had listed as two-thirds
built: checkpoints every 64 KiB plus `doc_line_no_at(at) -> (line_no, exact)`, bounded by a binary
search plus one stride of forward scanning.

**The plan specified a 4096-*line* stride and was wrong.** A line stride makes the array's size
unknowable up front, forcing a `[dynamic]` the worker grows — **which reallocates and frees the backing
store under a reader mid-lookup**, and no amount of ordering the published count fixes a moved base
pointer. A byte stride makes the size exact, so it is allocated once before the worker exists. Worth
recording because the plan was reviewed and shipped that defect anyway; the implementer caught it.

### The gutter blanked after every save, and that was not acceptable

The first version gated on an `edit_floor` that only ever *falls*, and `doc_save` does not restart the
index — so editing one cell near the top of a CSV blanked every row number below it and **saving did
not bring them back**. Wyatt rejected it directly.

The root cause is a coordinate-space split: checkpoints record `(offset, line_no)` in the **original
file's** coordinates while `doc_line_no_at` is asked in **document** offsets, and those coincide only
while the document is unedited. A save writes bytes to disk and reconciles nothing.

The fix is a second mode. Before the worker is `done`, the old scheme byte-for-byte. After, the array
moves into **document coordinates** and is repaired on every edit — shift the entries above, compact
out the destroyed, leave `offset <= at` alone — found by binary search and bounded by an explicit
`CKPT_SCAN_CAP`. Undo, redo and history-jump carry a cloned array on the `Snapshot`; every other
tree-swapping path routes through `doc_index_start`, which clears the flag. **Ten such paths were
enumerated by grep, not by memory**, because a missed one returns a confidently wrong line number
rather than a blank. Cost: 4.99 ns/entry, ~5 µs per edit at 64 MB.

### What group C got right, and the bug the enumeration found

The sort is a permutation over row offsets landing in `table_row_start` **and nowhere else**. The draw
no longer walks lines itself — it takes row 0 from the producer and steps with `table_row_next`, which
*is* that producer's own step, so "what is drawn == what is clickable" is construction rather than two
walks agreeing. `doc.top` stays a real byte offset in every mode, which is what leaves the edit anchor,
view exit, session and find jumps working untouched.

**Walking the consumer list found a real bug that no test had.** `table_abs_rows` built a *run* of
consecutive line numbers from a single lookup — correct only while visible rows are consecutive lines.
Under a sort the gutter would have printed 1 2 3 4 5 over lines 5 1 3 2 4, with the zebra parity
following it. That is the whole argument for the enumeration being a required step and not a
formality.

### What this batch got wrong

**The sort's ceiling was a round number pretending to be a measurement.** `TABLE_SORT_MAX` was
1,000,000 and the comment claimed that was *"where a synchronous build stops being instant"*. Measured:
**2,046 ms at `-o:speed`**. A two-second stall on a header click is not a slow feature, it is a hung
window, and product principle 1 does not exempt a click on a column header. Now 100,000, which measures
285 ms — **and the number is in the comment, so the next person to raise it has to argue with a
measurement instead of a vibe.** The refusal test spelled the old ceiling out as a literal and went red
on a change it should have had no opinion about; it now parses the number back out of the message and
compares it to the constant, which is strictly stronger — a literal cannot tell "the ceiling changed"
from "the message stopped naming a ceiling at all".

**The row-number gutter shipped an eighth instance of Shape A and the whole-branch review caught it.**
`table_abs_rows` asserted *"visible rows are consecutive lines by construction"*. False:
`pt_line_end_cap` returns a synthetic break at `RENDER_LINE_CAP`, so a CSV row over 8 KB — a
description or JSON column, not an exotic file — becomes several visible rows, and every row below it
was numbered wrongly **with `exact = true`**, in the one procedure whose second result exists to
prevent exactly that. `table_row_next` now reports whether the step was a real newline, and
continuation rows land as `TABLE_ABS_NONE`. The same byte peek exposed a smaller pre-existing defect:
the step returned `e + 1` at a synthetic break, swallowing one content byte per 8 KiB.

**`Ctrl+T` off did not clear the sort, while a comment nearby said it did.** `leave_table_view` clears
it with a written policy — *"the sort is a property of the VIEW"* — and `.Toggle_Table`'s own
off-branch cleared the column widths, called `table_user_widths_clear`, and stopped. So the sort
silently reappeared on the next toggle, and worse, `table_sort_shift` gates on `s.col` rather than on
`doc.table`, so a document that had *once* been in the grid ran an O(rows) pass per keystroke **in the
plain text editor**. The fix also found a third leave path the review had not named (`doc_view_apply`).

**Roughly ten assertions across this branch could not fail**, most of them in freshly written test
code, and three separate agents caught their *own* vacuous sabotages — one used a scope-scoped `defer`
that ran before the mutation it was meant to sabotage; one asserted a substring that matched the
original line inside the damaged one; one wrote a "no sort in the summary" check that stayed green
because a stale refusal clause hid the stale sort. That is ten consecutive batches in which draft test
code was wrong, and the shape has not changed: **an assertion whose fixture never reaches the condition
it names.**

### Also landed

- **The exe had no version resource at all** — empty `FileVersion`, `CompanyName`, `ProductName`,
  `FileDescription` on every build ever shipped. Generated from `NEWTPAD_VERSION` so a bump still
  touches one file, with `version.odin` added to `res-stale.ps1`'s sources, and `release.ps1` now
  refuses to tag when the built exe's `FileVersion` disagrees with the version it derived. Context in
  §5: a GitHub download failed with "Virus detected" and VirusTotal returned **1 of ~40**, Microsoft's
  `Wacatac.B!ml`, while every other ML engine on the panel returned clean.
- **`command_named`** — palette/menu/status-bar/find-bar dispatch passes a zero `Key_Event`, so two
  `Block_Extend` rows that gate on `ev.shift` were listed, matched, highlighted, run, and did nothing.
  Fixed at the class: a modifier gate written to preserve a *bare chord* must not apply to an
  invocation the user named.
- **The watcher cap.** `MAX_TABS :: 32` was the watcher's budget and its own comment had to say so
  because the name claimed otherwise. Now `WATCH_MAX :: 64` in `watch.odin`, and **the active document
  is published first regardless of slot** — a cap has to fall somewhere but not on the buffer the user
  is about to save over.
- **Four modes given real exit codes** (`palettetest`, `lineidxtest`, `resavetest`, `tablegridtest`),
  and `resavetest`/`watchtest` made one-argument. `palettetest` printed `FAIL` from four places and
  exited 0 from all of them.

### Owed

- **A live pass on the mouse work.** `table_edge_at`, `table_col_resize`, `table_col_fit` and the
  `Drag_Latches` entry are all tested directly, but the drag/double-click/cursor wiring in `main.odin`
  is verified **by reading source only** — this environment cannot inject GUI input. Also worth a look:
  a CSV whose first data row has a >8 KB field (the tail row should show no number, rows below should
  read correctly), and edit → save → gutter.
- **`Ctrl+A` trailing blank rows is investigated and decided but not built.** Measured: the rows are
  real bytes. Wyatt's three decisions are in `docs/reported-bugs.md`, along with the two constraints
  that will otherwise be missed — the rule is row-aware rather than a whitespace trim, and the backward
  scan needs a cap or it freezes on a huge blank tail.
- **The `renderer`/`ui` extraction got measurably harder.** `doc.odin` → `table.odin` went from **1 call
  site to 8**, all pointing upward under the planned boundary; the sharpest is `pt_edit_replace` →
  `table_sort_shift`, the buffer-write primitive now calling into a view module beside `ckpt_repair` and
  `bookmarks_shift_replace`. This was the right call here — "hook the one procedure nothing can avoid"
  is why the sort's lifetime is correct by construction — but **design the observer list before
  extracting, not during.**
- A growing log's tail loses its row numbers past `CKPT_SCAN_CAP`: `ckpt_repair` shifts and compacts but
  never *adds* a checkpoint, so an append over 128 KiB outruns the scan. It refuses rather than guessing.
- `Replace All` pays the checkpoint repair per match (~0.4 s for 10k matches on 512 MB, **estimated, not
  measured** — the one number on the branch that is arithmetic).
- `table_byte_at` is a **third** copy of the same three-line byte peek (`doc.odin`'s `byte_at`,
  `block.odin`'s `block_byte_at`). Promote one to `base`.
- HANDOFF §7's mode list is materially incomplete against the ~80 modes actually dispatched.
- The zebra parity on a continuation row falls back to `r % 2`, so a split row can band oddly.

## 6ay. The first live pass on the table view (2026-07-31, v0.34.1, branch `fix/table-live-pass-0.34`)

Wyatt found four defects within an hour of v0.34.0 installing. **Two of them were not what they looked
like, and that is the useful part of this entry.**

**The column stretching was §10 working exactly as written.** *"Distribute leftover width
proportionally"* is implemented faithfully in `table_leftover_cells`, and on a wide window it hands the
spare width to the columns — making a 10-character date column ~400px. Nothing was broken. **Wyatt
overruled §10 on live evidence:** columns now default to their content width and the leftover is not
distributed at all, with drag-to-resize and double-click-to-fit unchanged as the override. The
deviation is recorded in the code in `TABLE_EMPTY_CELL`'s style so an audit does not restore it.
`table_leftover_cells` was deleted rather than left uncalled — a dead procedure whose comments describe
a rule the file no longer follows is worse than no procedure.

**The sort reset already existed.** `table_sort_click` has always cycled ascending → descending → the
file's own order. The defect was that nothing said so. Three affordances were proposed and Wyatt
rejected all three with the question that actually matters: *"how will the person know what to click
and where to reset."* **The generalisable answer: a bare 3-click cycle cannot be made discoverable,
only labelled** — either the interface says the words, or the user must already know. So it split into
the two questions a first-time user has: *"can I click this?"* is answered by a header hover state with
a 45%-alpha ghost arrow in the slot the solid one will occupy, and *"how do I undo it?"* is answered by
the summary row reading `sorted by Date desc · click to clear`, with those words as the hit target.

The other two were ordinary: the summary row and the h-scrollbar shared a band and overlapped (fixed by
making `table_bottom_band_h` reserve both as one number, rather than nudging a constant in the draw —
the scrollbar's drag hit-test reads the same geometry and would have diverged), and the sort arrow drew
underneath the header label. The arrow now has **one producer** consumed by both the hover and the
sorted draw, and its slot is reserved *before* the label is truncated **and** feeds the right-alignment
nudge — §10 right-aligns date columns into exactly the pixels the arrow occupies.

### What this pass got wrong, or nearly did

**A sabotage revealed that two of the new arrow-overlap assertions would have been vacuous on
v0.34.0**: under the stretching layout no header ever filled its column, so an arrow could not overlap
a label no matter what. The precondition is now asserted rather than assumed. That is the eleventh
consecutive batch in which draft test code could not fail, and the shape has not changed.

**The header now carries three behaviours on one rect** — sort click, resize drag, hover — in a surface
whose hit-testing is a data-loss seam. Precedence is explicit (resize edge ±4px beats hover beats
nothing) and swept every 3px across the header band at 100/125/150% asserting `hover == (!edge &&
header_cell)`, 0 disagreements. At the bottom the h-scrollbar wins the shared pixel with the summary
row, on the grounds that a drag lost mid-motion is unrecoverable while a missed click costs one click.

### Owed

- ~~**None of the appearance has been rendered.**~~ **CONFIRMED by Wyatt on real pixels, 2026-07-31:
  *"table looks good"*.** Closed. The open sub-items it listed — `Bg_Hover` against `Bg_Raised` in
  **Light**, the ghost arrow's legibility, and whether the ~2-cell arrow slot truncates a real header —
  were not individually enumerated back, so treat them as passing in Dark at 96 DPI and no more than
  that.
- **The per-column dropdown supersedes the item-3 fix.** Wyatt asked for multi-column sort and
  Excel-style column filtering in the same message; a labelled dropdown (Sort ascending / Sort
  descending / Clear sort / Filter) is the real answer to discoverability rather than a patch. The
  hover state survives it; the summary-row wording would become redundant. See `requested-features.md`,
  which also flags that a distinct-value list is **the first UI here that cannot be viewport-bounded**.

## 6az. The grid gets a right edge and a real horizontal scroll (2026-07-31, v0.34.2, branch `fix/table-hscroll`)

Two more from Wyatt minutes after v0.34.1, and the first is **fallout from v0.34.1's own fix**.

**The table had no right edge.** Bands were drawn to `table_right(width)` — the whole window — which
was invisible while columns stretched to meet it. The moment columns became content-width, that became
hundreds of pixels of banded emptiness and the table read as broken rather than narrow. New producer
`table_content_right(cols, width)` takes the **layout slice** rather than re-summing widths, and the
zebra, header band, header rule and hover lift all end there. `table_cols_layout`'s "a band starting
24px in reads as a box" argument is now explicitly scoped to the *left* edge, with the opposite rule
stated for the right, so the two no longer read as contradictory. The summary strip deliberately stays
full width — it is chrome, and a one-column CSV's `click to clear` run would hang off a clipped band.

**The horizontal scroll snapped in two units at once**, and Wyatt's read of it was literally correct:
*"it's like it's trying to snap to two different things."* `doc.table_col` was a **column index** while
the thumb's `span` came from `table_cols_fitting`, a **column count derived from a pixel measurement**.
Those agree only when every column is the same width, so the thumb resized as it moved. He also called
the fix: *"i'm not sure the horizontal scroll should snap at all, maybe just act like any other view."*

`doc.table_col` → `doc.table_hscroll_px`; `table_start_col`, `table_max_col` and `table_cols_fitting`
deleted rather than adapted; `table_cols_layout` **no longer takes a scroll parameter at all** — it
reads it from the document, so no caller can lay out a different axis than the hit-test beside it. That
is the seam defence, and it is stronger than the old signature was.

Two side effects worth knowing: the old `max = table_cols - 1` gave *any* table with 2+ columns a
scrollbar even when it fit — now shown only on real overflow. And session migration turned out to be a
non-issue, **verified rather than assumed**: `table_col` was never persisted in any unit, and
`doc_view_apply` zeroes the field on every restore.

### What this pass got wrong

**`hscrolltest` printed `FAIL` and exited 0** — the `keytest` shape for the fourth time this week,
found only because a sabotage produced a failure line and a zero status. And its 40-column fixture had
**uniform widths**, so a column-count span and a pixel span were the same number scaled: the thumb-size
check was structurally incapable of failing, which is precisely why the bug it should have caught
shipped. Both fixed.

**A claim in the fixing agent's report did not survive checking.** It reported that
`odin check src/program` exits 0 with undefined identifiers in the tree, and therefore that
development-loop §5's per-commit bisectability sweep "may not be checking anything". **That is false**
— tested directly with an undeclared call appended to `version.odin`, `odin check` reports
`Error: Undeclared name` and exits 1. There may be a narrower real gap (the sweep passes no
`-define:NEWTPAD_TESTS`, so it checks a third configuration that neither `build.bat` invocation does),
but the sweep is not vacuous. Recorded because an unchallenged claim of that size would have had
someone rewrite a working process.

### Owed

- ~~**None of this has been rendered.**~~ **CONFIRMED by Wyatt, 2026-07-31: *"table looks good"*.** The
  narrow-table right edge reads correctly and the pixel h-scroll is accepted. Closed.
- Confirm whether the `-define:NEWTPAD_TESTS` gap above is real, and if so make the bisectability sweep
  check the configuration that actually ships.

## 6ba. The white flash was real and the regression was not (2026-07-31, v0.34.3, branch `fix/startup-shutdown`)

Wyatt: *"when opening and closing the app it's no longer snappy... it'll show a white box for a split
second, then close/open."* Two reports in one sentence, and they turned out to be **one real defect and
one false alarm** — which is only knowable because this was measured before anything was changed.

### There is no regression, and the suspicion was mine

v0.32.0, v0.33.0, v0.34.0, v0.34.1 and v0.34.2 were each built from their tags and timed with the same
harness against Wyatt's real session (6 tabs including a 1.05 GB file): **white flash 196 ms and
WM_CLOSE→exit 89–157 ms in all five**, flat within noise. Nothing that shipped that day made it slower.
The flash had been there all along and was noticed for the first time.

**The prime suspect was wrong, and wrong in the interesting direction.** `WATCH_MAX` had gone 32 → 64
that morning (§6ax) and the entry named it *"the most likely regression and it is ours"*. At 40 open
tabs, where the values actually differ, `watcher_stop` measured **26.9 ms at 32** and **18.2 ms at
64** — the old value was *slower*. Had this been fixed by inspection, the change would have been
reverted, the symptom would have remained, and the revert would have looked like a fix that failed for
some other reason. **This is the argument for the measure-first rule in one paragraph.**

The other three suspects: line-index join **0.00 ms** (including the 1.05 GB tab, and including closing
300 ms after launch mid-scan — `index_worker` polls cancel every 64 KB); snapshot checkpoint frees
**0.00 ms** (a restored session has an empty undo stack); `session_save` **33 ms**, the largest thing
left on the exit path and deliberately untouched, because it writes the backups that are the only copy
of an unsaved buffer.

### What was actually wrong

**`CreateWindowExW` passed `WS_VISIBLE`**, so an empty window went up 20 ms into startup and DWM
composited it long before D3D presented anything — solid `FFFFFF` on real desktop pixels by ~85 ms,
still white at ~200 ms, first Newtpad frame at ~220 ms. What filled the gap was **`gfx_init` at 133 ms**
of D3D11 device and swapchain creation: nothing wasteful in it, it simply must not be watched. The
window is now created hidden, shown after the first present, and hidden again the instant the loop
exits. **The non-obvious part: a hidden window is sent no `WM_PAINT`**, so the first loop iteration has
to skip the idle wait or startup becomes 1220 ms.

**And `watch_worker` slept its poll interval in twenty 50 ms naps**, so exit paid out whatever was left
of one — 24 ms median, 58 ms worst. Now a posted `sync.Sema`: **0.13 ms**.

| | before | after |
|---|---|---|
| white box on screen | **196 ms** | **0 ms** |
| WM_CLOSE → exit | 129 ms | **77 ms** |
| `watcher_stop` | 24.2 ms (4–58) | **0.13 ms** |
| window starts vanishing | 40–105 ms | ~7 ms |

**Wyatt signed off the trade** this makes: nothing on screen for ~220 ms and then a finished window,
where before an empty white one appeared at 28 ms. Time to a *usable* window is unchanged either way.
He also chose to keep `perf.odin` — an environment-gated (`NEWTPAD_PERF`) mark timeline, free when
unset, added because a GUI-subsystem exe cannot print and this project keeps needing numbers it has no
way to take.

### Owed

- ~~**Does the window still take focus on launch?**~~ **CONFIRMED by Wyatt, 2026-07-31: *"launch is
  better"*.** This was the batch's one real risk — `WS_VISIBLE` at creation got activation from the
  shell's launch rules for free, and a window shown 220 ms later does not, so `window_show` calls
  `SetForegroundWindow` explicitly. Verified from a real shell launch, which this environment cannot
  reproduce. Closed. Original note kept below for the mechanism: one line to
  reverse.
- **High DPI is unverified**; everything was measured at 96 DPI.
- **220 ms to first frame is 133 ms of `D3D11CreateDevice`.** Getting on screen sooner means painting a
  themed placeholder before the GPU is ready — a design decision, not a bug fix, and Wyatt was offered
  it and chose the blank.

## 6bb. Ctrl+A stops selecting the blank tail (2026-07-31, v0.35.0, branch `feat/ctrl-a-trim`)

Wyatt, 2026-07-29: *"if you ctrl+A on a document with a lot of blank rows at the end, it captures those
rows in the Ctrl+A, I don't think it should do this. One failure spot for this though is spaces between
paragraphs, those should be captured."*

**A deliberate divergence from VS Code, Notepad and Sublime**, all of which select the entire buffer.
Recorded as a decision rather than left to look like an accident, because someone will eventually ask
why Newtpad differs.

### The investigation that preceded it, kept because it settled the kind of bug this was

Measured against a real build on nine fixtures with known trailing-newline counts: **the trailing rows
are real bytes in the file.** `rows == newlines + 1` in every one — including the no-trailing-newline
case that would have exposed a phantom row — and `Select_All` set `cursor == pt.length` every time.
Sabotage-verified by reintroducing the historical `next_row_start_capped` phantom-row bug, which made
the no-trailing-newline fixture emit phantom rows. **So this was a select-all policy question, not a
rendering bug** — and that answer is what decided the whole shape of the fix. Two things found on the
way: `doc_visible_rows` is pure viewport geometry rather than a content count (it returned 20 for every
fixture including the empty one), and `doc_selection_rects` skips the final empty row, so N trailing
newlines highlight N−1 blank rows — which is what the report described seeing, and is a faithful
drawing of real bytes.

### The rule, and Wyatt's four decisions

**It is row-aware, not a whitespace trim.** `base.pt_content_end_cap` scans back to the last non-blank
byte and then returns **that row's** end. A naive backward whitespace scan would eat the trailing spaces
of `"alpha\nbeta   "`, which is content on a content line.

1. **A second `Ctrl+A` extends to the whole buffer.** Measured first: a trimming select-all leaves 5
   bytes and 6 blank rows on the five-newline fixture after Delete, so delete-all had to stay reachable
   rather than being quietly lost.
2. **Whitespace-only rows count as blank.**
3. **An all-blank document selects everything** — so `Ctrl+A` never visibly does nothing and Cut/Copy
   stay live.
4. **The selection includes the last content line's terminator**, both bytes of a CRLF, so copying an
   ordinary newline-terminated file stays byte-identical to before. Only files with a *run* of trailing
   blanks change at all.

### Two design calls worth reading

**The second-press state is derived, not stored.** One line — `if doc.anchor == 0 && doc.cursor == end
{end = doc.pt.length}`. A stored `select_all_trimmed` flag would need clearing from every caret move,
edit, `apply_snapshot`, reload, EOL conversion and tab switch: the same maintenance shape as
`command_mutates_doc`, which this file records being patched three times for three separate misses.
Deriving it makes the reset rule *"anything that changes the selection"* with no list to forget. Three
consequences, each asserted rather than left implicit: a third press trims again (Ctrl+A toggles); a tab
switch away and back does **not** reset, because the trim is still what is on screen; and undo extends,
because `apply_snapshot` restores the trimmed selection.

**The backward scan is capped at 1 MiB** (`SELECT_ALL_TRIM_CAP`, matching `STATUS_COL_CAP`). An
unbounded scan on the input thread is §4's Shape A, which this codebase has produced eight times, and a
multi-GB log with a huge blank tail would have frozen `Ctrl+A` with no way to tell it had been
truncated. `exact = false` means the cap ran out, and the fallback is today's `pt.length`. Reaching
offset 0 is a *real* answer, so decision 3's whole-buffer result is a finding rather than a fallback.
Measured: a 16 MB blank tail costs 2.522 ms against a 1 MB tail's 2.506 ms — and that comparison is the
assertion, rather than a fixed threshold that would drift with the machine.

### What this found on the way

**`doc_sort_lines` IS selection-scoped**, correcting the investigation's own "not affected" list. So
`Ctrl+A` then Sort changed behaviour: `"b\na\n\n\n"` now sorts to `"a\nb\n\n\n"` where it previously
gave `"\n\na\nb\n"` with the blank rows floating to the top. An improvement, and now pinned by a test
rather than left to be rediscovered.

**A sabotage that looked like the fix holding.** One formulation put a bare `return` above live code;
Odin rejected it, `build.bat` failed, and the *stale* exe ran and printed `0 failures`. Echoing the
build's exit code is what caught it. Worth knowing generally: **a sabotage that fails to compile is
indistinguishable from a sabotage that fails to break anything**, unless the build status is checked.

Base tests 204 → **211**; `selalltest` is one-argument, exits non-zero, and is in §7 and
development-loop §6.

### Owed

- ~~**No live GUI pass.**~~ **CONFIRMED by Wyatt, 2026-07-31: *"ctrl+a wworks"*.** Closed.
- The 1 MiB cap is judgement matched to an existing constant, not a measurement of what users have.
- Wrapped documents are not covered by the selection-rect and scroll assertions.

## 6bc. Multi-column sort (2026-08-01, v0.36.0, branch `feat/batch-19-multi-sort`)

Wyatt, 2026-07-31: *"multiple sort of columns, first column selected to sort takes precedence. would
also be nice to filter columns, and have a dropdown list of all items in the column to filter like
powerbi/excel has."* **Split in two on his decision: this is the sort half. Column filtering is batch 20**
— the sort is a key vector over machinery that already existed, while filtering changes the visible row
*set*, which every consumer of the grid reads.

Eight tasks, 28 commits, a fresh implementer and an independent reviewer per task.

### What it does

`Table_Sort.col`/`desc` became a key vector — `keys: [TABLE_SORT_KEYS_MAX]Sort_Key` + `nkeys`, where
**array order IS precedence**, so "first column selected wins" is a property of the data structure rather
than a rule anything enforces. Three gestures: a plain header click still cycles that column alone
asc → desc → clear; **Ctrl+click** cycles one key asc → desc → removed; and a **header menu** — a hover
chevron or a right-click — carries Sort ascending / descending / Then by ascending / descending / Remove
from sort / Clear sort, with disabled states that tell the truth.

**`offs`/`perm`/`rank` never changed meaning, `doc.top` is still a real byte offset in every mode, and
both lifetime hooks are untouched.** Only *how `perm` is computed* changed. That was the design's central
bet and it paid: the data-loss seam of the feature needed no new machinery.

### The measurement moved the design, which is why it came before the cap

The plan required timing k=3 at the 100,000-row ceiling **before** the cap was fixed, with the cap named
as the variable — because the tempting response to a slow number is to keep the feature as designed and
accept the stall. Measured at 100,000 rows, debug: **1 key 371–395 ms, 2 keys ~556 ms (1.50×), 3 keys
690–702 ms (~1.8×)**. Converted at the tree's own ×0.665 ratio: roughly 258 / 370 / 460 ms of release
freeze. `build.bat release` is `-subsystem:windows` and cannot print, so **every release figure here is
converted, never measured**, and the constants say so.

**Wyatt's call: two keys, not three.** Recorded with the honest caveat that the number does not make the
choice obvious — the cost is a **constant factor** (3× the keys buys 1.8× the time), so the cap is a weak
lever, and two keys still costs ~360 ms. The case for stopping at two is that "sort by department, then
by name" is the query people actually have and nobody asked for a third key.

**A pre-existing error the measurement exposed:** `TABLE_SORT_MAX`'s comment claimed 205 ms at 100,000
rows, extrapolated *linearly* from a measured 2,046 ms at 1,000,000. Measured directly it is ~258 ms — the
shipped single-key sort was already ~26% slower than its own comment said. The comment is fixed; the
constant was right.

### The bug that would have looked like someone else's fault

`menu_close` zeroed `ctx_col` **before** the picked command read it, so all six commands would have acted
on **column 0** whatever column opened the menu — while `item_enabled` was still evaluated *before* the
close and so greyed correctly for the real column. **Draw and effect disagreeing**, which is the exact
thing `Menu_Item.enabled`'s own comment and CLAUDE.md's one-layout rule exist to prevent.

It was caught in task 5's review, in the task that *chose* the read, while nothing could yet reach it.
Had it survived one more task it would have surfaced as "task 6's right-click is broken". **The fix — stop
clearing `ctx_col` in `menu_close` — creates a constraint worth knowing: `ctx_col` is valid only between
a `menu_open_ctx` and the dispatch of the row it produced.** `command_from_name` now refuses the six via
`command_needs_menu_target`, so a hand-written `keys.txt` chord cannot reach them from outside a menu and
sort whatever column was last touched.

### What this batch got wrong

**Eleven comments claimed evidence they did not have.** Not one was caught by a test; every one was
caught by a reviewer. They were: a cap presented as measured before the comparator that would produce the
measurement existed; a 205 ms figure left standing 37 lines from a directly-measured 258 ms for the same
quantity; a ratio quoted "over five runs" with three written down; a lifetime rule stated as a fact about
what an unwritten task *would* do; a Win32 claim that `DefWindowProc` synthesises `WM_CONTEXTMENU` from
`WM_RBUTTONDOWN` (it is `WM_RBUTTONUP`); a comment naming `table_header_col_at` where the code calls
`table_header_cell_at`; a "the one menu whose widest row is a reason" contradicted by output the same test
prints two lines above; a claim that a predicate was the single definition of the key cap while a second
definition sat 112 lines away with dead code attached; a "the only mode that exits non-zero" that was
false before the batch started and more false after it; a `#assert` cited as "below" from ~900 lines away;
and a `tg_sort's C4` pointer that now resolves to a real but wrong test case.

**This is the same shape as the CLAUDE.md rows that had to be amended twice, and it is a review-only
defect class.** The countermeasure that worked was naming it in every reviewer prompt with a running
count. Worth carrying forward: **a comment asserting a number, an API's behaviour, or another
procedure's name is a claim, and this codebase gets those wrong roughly once per task.**

**Two test modes printed their failure counts and exited 0** — `menutest` and `settingstest`, the same
defect §7 already recorded for three others. Any sweep run against those two before 2026-08-01 was
non-diagnostic. Both now follow `palettetest`'s guard. Separately, **`menuseam` legitimately exits 0
whatever it finds** — it is a falsifier, its answer moved 14/14 → 12/12 under a sabotage with the exit
code unchanged, and it must be swept by diffing its printed line.

**`odin check src/program -collection:src=src` was reported as exiting 0 with real errors for the second
time**, by a second agent. Tested directly with three deliberate type errors: it reports all three and
exits 1. §6az already recorded the first false claim. The likely cause is reading PowerShell's `$?`
instead of `$LASTEXITCODE` after a native command. **The bisectability sweep is not vacuous** — all 28
commits pass it.

**Two brief-level defects made it into dispatches.** Task 6's brief specified a right-click step when
**no right-button plumbing existed anywhere in the tree** — no `WM_RBUTTONDOWN`, no `mouse_right_pressed`
— so the task had to add it to `src/platform/window.odin`, outside its stated file list. And task 7's
brief simultaneously required the arrows to come out of `table_header_layout` and forbade changing what
`table_header_layout` produces; the arrow was never in it. Both were reported rather than papered over,
which is the behaviour the "a cited procedure that does not exist is a plan defect" rule was written for.

### What the sabotage caught that review did not

**The arena sabotage crashes the process.** Materialising a sort key's string inside the row loop instead
of after the arena stops growing kills it with an access violation on the 100,000-row fixture. Strong
evidence the rule is load-bearing — with a caveat worth keeping: the crash is incidental to heap layout,
and the same bug on a smaller fixture would be **silent wrong-order corruption** instead.

**Two assertions were vacuous in ways only sabotage could show.** `table_sort_drop`'s scroll-to-top had
*zero* coverage — deleting the line left every mode green — and the naive fix would also have been
vacuous, because the row at sorted position 0 is the same physical row before and after that particular
drop, so `doc.top` was coincidentally correct either way. A poisoned sentinel is what made it real. And
the DPI sweep for label/mark overlap was passing a sort-state predicate on a document with **no sort**,
so it tested `false` at every scale.

### The `renderer`/`ui` extraction got harder again, and here is the list

§6ax recorded batch 18 taking `doc.odin` → `table.odin` from 1 call site to 8. This branch adds **16 more
upward call sites**, concentrated in one file:

- **`menu.odin` → `table.odin`: 0 → 9.** `table_sorted`, `table_sort_key`, `table_sort_can_add` and
  `TABLE_SORT_KEYS_MAX`, plus **`table_header_menu_items`** — a table-specific menu table declared inside
  the menu widget, naming six `Command_Id`s. **That slice is the hardest single item**: extracting `ui`
  gives it no home that knows about both menus and tables.
- **`commands.odin` → `app.menu.ctx_col`: 5 new reads.** Transient widget state is now the argument
  channel for six commands, and by design it must outlive `menu_close`. Enforced by three comments and
  `command_needs_menu_target` — nothing structural.
- **Header geometry now depends on document sort state.** `table_header_layout` →
  `table_sort_digits_shown` → `doc.table_sort.nkeys`. Before this branch the header's geometry was a
  function of columns and DPI alone.
- **`main.odin` → `menu_open_ctx`: 2 new sites** in the table input branch.
- **Platform: no new upward pressure.** The right-button addition crosses upward as a plain `bool`, the
  same shape as the existing `mouse_middle_pressed`.

Same direction as batch 18, roughly double the volume. **Design the observer list before extracting.**

### Owed

- **No live GUI pass.** This environment cannot inject GUI input, so the chevron's hover, the right-click,
  Ctrl+click, the menu's placement against a window edge and the `.Hand` cursor are all inferences from
  source. Every task report says so plainly and none claimed otherwise.
- **The summary row does not fit a minimum-width window (318px).** The 2-key line ends at 850px and its
  clickable run at 730px — but **the one-key line already ended at 602px before this branch**, so the
  threshold moved rather than being created. Not a correctness bug: the hit rect and the glyphs share one
  x, and Clear Sort in the header menu works at any width. What to do about it is a product call and it
  is Wyatt's.
- **The cap note is the clause that gets cut** between 730 and 850px, deliberately — the control was
  protected ahead of the explanation. Reversible in one line.
- The precedence digit is drawn as a glyph rather than quads. The quads rule is about U+25B2/U+25BC not
  being guaranteed in an arbitrary monospace face; a face that cannot draw `'1'` cannot draw the CSV
  either.
- **If the active tab changes while a context menu is open**, a row greyed for document A dispatches
  against document B. Pre-existing for every menu in the app, not introduced here, and not fixed here.
- Release timings are converted from debug, never measured.

Base tests unchanged at 211. `tablesorttest` is new, one-argument, exits non-zero, and is in §7 and
development-loop §6.

## 6bd. The preview stops being a line-per-paragraph document (2026-08-01, v0.37.0, branch `fix/preview-paragraph-join`)

Wyatt reported this twice — 2026-07-29 with a side-by-side screenshot (*"it looks like it's not
respecting the spaces all the time"*), and again on v0.35.0 after a fix that turned out to be a
different bug: *"still see it… it's like it's messing up the formatting of sentences, etc."*
`reported-bugs.md` had already named the leading candidate and it was right.

### The root cause, and why the earlier fix missed

`md_classify` classified **one source line at a time**. `.Para`'s content was that whole line and every
one got `e.below = m.para_below` (0.80 × S), while `.Blank` collapsed to **zero** height. So in any
hard-wrapped document — HANDOFF.md, a README, a spec — every source line rendered as its own paragraph
with a full paragraph gap under it, and the blank line that actually separates two paragraphs
contributed nothing on top of that. A sentence spanning two source lines became two visible paragraphs.

"Not respecting the spaces" is the same defect from the other side: CommonMark inserts a space when it
joins two lines of a paragraph, and there was no join for a space to be inserted into.

### What it does now

CommonMark's paragraph model in the preview: consecutive prose lines join into one paragraph re-flowed
to the pane width, blank lines are the real separator, and **hard breaks are honoured** (two or more
trailing spaces, or a trailing backslash → `'\n'`, which the shaper already broke on). Wyatt also chose
two additions: **lazy continuation** — an unmarked line after a list item or blockquote continues *that*
block with its indent and marker instead of becoming a stray un-indented paragraph — and **setext
headings**, `Title` over `===` or `---`.

### The design bet, and where it was wrong

The spec's bet was that this was small: a block could already span many visual lines and be taller than
the pane (`Md_Anchor` carries a sub-block offset, `md_block_admit` admits per line), so joining should
need no new scroll machinery. **Spans, wrapping, span boxes, links, admit and height did all follow with
no change** — that half held.

**What it missed is that a joined paragraph starts ABOVE its own line.** `md_layout_build` is reached
not only from a forward walk, where the entry byte is always a real block start, but from
`md_block_at_byte` and `md_anchor_walk`, whose entry is `MD_RUNUP_LINES` (24) of run-up back from an
arbitrary byte. On a hard-wrapped document that lands *inside* the paragraph. Measured on
`md_scroll_selftest`'s 200-line fixture: editor top at byte 1200, `md_anchor_from_top` answered block
**912** — 1200 minus 24 lines of 12 bytes, exactly — and **the preview drew from line 0 while the editor
half sat at line 100.** Split-view scroll sync, broken on any long prose document.

That became an unplanned task on Wyatt's decision: `md_block_start_at` snaps every byte-to-block
resolver to the containing block's true start, so a walk always enters a block at its real beginning.
Two alternatives were refuted rather than deferred — setting `e.start = ps` breaks the cache lookup,
which is keyed by the entry byte, and refusing to join on mid-run entry reintroduces exactly the
scroll-dependent rendering the design exists to prevent.

**It also cured something older.** `MD_RUNUP_LINES`' own comment had recorded since batch 17 that a
run-up landing inside 25–65 lines of front matter misreads it, and was honest that a clean 30-line
fixture was *"an absence of a demonstrated defect, not a proof the case is handled."* The snap closes
it: `md_wheel_selftest`'s 30- and 50-line front-matter fixtures each went from a documented one-failure
exception to strict, and removing only that branch reverts them byte-for-byte.

**A sibling is still open:** a collapsed blank run longer than 24 lines is the same defect class. Its
block is chunked at `MD_BLANK_RUN_MAX`, so "the run's first blank line" is not the containing block's
start, and answering properly means modelling the chunking. Bounded, unmeasured, and named in
`md_block_start_at`'s comment rather than left silent.

### The performance regression, and the fixture that could not see it

The snap asks `md_para_bounds` per resolver call. `mdperftest`'s fixture was blank-separated
**single-line** paragraphs, so each scan covered ~1 line and the mode reported "unchanged". On
hard-wrapped prose with no blank lines, measured in debug:

| fixture | before the snap | after | after the memo |
|---|---|---|---|
| 20 × 100-line paragraphs | 5.414 ms | 6.117 ms | 5.193 ms |
| one 2000-line paragraph | 6.134 ms | **13.431 ms** (over the 11.7 ms gate) | **1.633 ms** |
| one 4000-line paragraph | 35.0 ms | 39.3 ms | **1.615 ms** |

`md_para_run` — a four-slot **byte-window** memo keyed on `doc.revision` plus both runtime budgets —
fixed it, and paid off the join's own debt as well as the snap's: the 4000-line case is back to what it
cost before the join existed (1.73 ms, reconstructed directly). **The hard-wrapped fixtures are now in
`mdperftest`**, which was the actual root cause — without them the regression is invisible to the next
person who measures. All figures are **measured debug**; `build.bat release` is `-subsystem:windows` and
cannot print, so no release number is claimed.

**The memo's soundness rests on `md_para_bounds` being entry-independent** — it answers for bytes it has
never seen. That is asserted by several `mdjointest` cases and was probed by a reviewer over ~15k byte
positions × 10 call orders × 40 fixtures with zero divergences, but it is not *proved*. It is the
assumption the 8× is bought with.

### Two decisions worth not relitigating

**Lazy continuation is an EXTENT problem, not a KIND problem.** The plan specified that `md_para_bounds`
grow an `owner: Md_Class` return so a continuation line could inherit its predecessor's kind. The
implementer refused, correctly: because the snap means `md_layout_build` is *always* entered on the
marker line, `md_classify` already yields the right kind, level and bullet there. An `owner` return
would have been a second producer of a block's kind with no consumer. **`md_classify` stays pure** — one
line in, one class out — and the predecessor dependency lives entirely in the bounds layer.

**The setext underline had to go into the bounds layer too**, for the same reason the snap exists: the
underline byte belongs to the heading block, so an anchor landing on it must resolve to the paragraph's
start or a walk renders a heading while an anchor renders a rule. The plan's recipe (extend `e.end` in
`md_layout_build`) would have reintroduced the divergence.

### What this batch got wrong

**Comments claiming evidence they did not have, in six consecutive review rounds.** §6bc recorded eleven
in one batch and named it a review-only defect class; it recurred here immediately, including in text
written by a round whose explicit job was fixing a wrong comment. The worst was a commit message saying
a probe had *confirmed* a branch unreachable — a later reviewer reached it with two probes. The source
is corrected; the message stands, and is recorded here rather than rewritten.

**Nine assertions that could not fail**, every one found by sabotage rather than by review-by-reading.
Three hid the same way: they asserted a value that a **redundant code path also produced**, so deleting
the guard they were named for left them green. Worth carrying forward as a named sub-pattern.

**My own plan was wrong four times, and every subagent that caught it was right.** Both of Task 1's
sabotage recipes were vacuous — they did not catch the bugs they named. One fix instruction said "fix
the comment" when the comment was a symptom and the coverage gap was the defect, costing a whole round.
Task 4's `owner` return and Task 5's promotion site were both refuted by their implementers. **A plan's
sabotage steps need re-deriving by the implementer, exactly like its test code.**

**And I shipped one myself.** The scroll round-trip test's first draft scrolled 480 px, which stayed
inside the *first* block where the snap is the identity — deleting `md_block_start_at` from
`md_runup_start` left the whole mode green. It now has to reach a later block and visit three of them.

**`mdtest` went from 0 to 20 failures and nothing noticed**, because it printed `FAIL` and exited 0.
Six modes had that defect and were fixed here (`mdtest`, `linktest`, `mdviewtest`, `splittest`,
`mdfencetest`, `mdtabletest`, plus `mdperftest`). **60 of 86 mode entry points still do** — see §5.

**`cmd.exe /c build.bat` can report exit 0 while the compile failed**, leaving a stale exe that prints
`0 failures`. Hit for real twice, once by me. Build through PowerShell and check that
`(Get-Item build\newtpad.exe).LastWriteTime` moved. This is a sharper form of the trap the "where things
stand" section already records.

### Owed

- **No live GUI pass.** This environment cannot inject input, so how the re-flowed prose actually reads,
  whether the paragraph gaps are now right, and whether a wrapped bullet looks correct are all
  inferences from source. **A live pass is required before this is called done.**
- **Split sync over a long hard-wrapped paragraph is now coarse** — the preview pins to the paragraph's
  top. This is `docs/ui-spec` §9.4 (*"scroll sync by block, not by line"*) being honoured for the first
  time; the finer old behaviour was an artefact of every line accidentally being its own block.
  Sub-block sync is achievable — `Md_Anchor` already carries a within-block pixel offset and
  `lay.sh.line_boxes` already gives per-visual-line geometry. The missing piece is a map from a source
  byte to an offset in `e.joined`, and **the hard half is the inverse**, which `md_scroll_scalar`'s own
  comment calls hard-won.
- **A blockquote written with `>` on every line still renders as N stacked blocks with a segmented bar**
  (13 px gaps between 26 px segments, measured). Pre-existing — but this batch makes it *inconsistent*,
  because the lazily-continued form now renders as one clean bar. Joining a run of *marked* quote lines
  is its own small task.
- **Setext changes existing documents**: prose directly over `---` now renders as an h2 rather than a
  paragraph plus a rule. No file in this repo is affected (the one hit is front matter at byte 0).
- `md_para_bounds`' `!trunc_fwd` term on the setext promotion is unfalsifiable — removing it leaves five
  modes green. Honest defensive code, documented as such so a later "simplification" knows the green
  suite is not evidence.

Base tests unchanged at 211. `mdjointest` is new, one-argument, exits non-zero, and is in §7 and
development-loop §6. 46 headless modes clean; all 18 commits pass the bisectability sweep.

## 6be. What the two live passes actually found (2026-08-01, v0.38.0, branch `live-pass-fixes-v0.38`)

v0.36.0 (multi-column sort) and v0.37.0 (the preview's paragraph model) both shipped with **no live
GUI pass at all** — this environment cannot inject input — so both went out with a checklist attached.
Wyatt drove both end to end on 2026-08-01. This entry is the table half of what came back; the
preview half is queued, not built.

**The single most useful outcome is not a fix.** §2's Ctrl+click cycle — the core of v0.36.0, three
gestures no test can observe — was left unchecked with no note, which read as a failure and was
scoped as one. It was "I missed that section but they all worked." A blank checkbox is not a report,
and asking cost one question where guessing would have cost a batch.

### The four table defects, and what each one really was

**A. A second sort key truncated every header in the grid.** `table_draw`'s header pass asked
`table_sort_digits_shown` — a *document-wide* predicate — once outside its loop and handed that one
answer to `table_header_label_col` for every column. The precedence digit is drawn on at most two
columns; the reserve was paid by all of them, so a second key cost every header name **two cells**
(measured: 8 → 6). Wyatt reported it as "the column headers truncate and don't show the rest of the
text until you expand the columns, but the column doesn't change horizontal size" — and the column
genuinely does not, which is what made it confusing. `table_sort_digit_col` answers per column now.

The interesting part is *why the uniform rule was right and still is, for the chevron*. Reserving a
mark's slot only where it is drawn makes the label re-truncate as the pointer crosses the header —
text moving under the mouse. That argument is sound for the chevron, which follows hover, and vacuous
for the digit, which changes only when its own column becomes a key. **One comment covering two marks
let the weaker case inherit the stronger case's justification.** Worth watching for elsewhere.

**B. The header menu was unreachable on a short window.** `menu_dropdown_rect` capped height downward
only. Its own comment said a flip-up was owed *"if a context-menu anchor is ever near the bottom"* and
then argued the case was unreachable because column headers sit at the top of the grid. They do. On a
short enough window the top of the grid **is** near the bottom of the window. The unreachability
argument was about the anchor being unusual; what made it reachable was the window being small.

The fix is small and the seam is not: the draw and the hit-test each called `menu_origin` for their
own y and asked the rect only for x/w/h, so a flip in either alone paints the menu in one place and
accepts clicks in another. `menu_dropdown_rect` returns `y0` now and both consumers read it.
Sabotaging exactly that — leaving `menu_item_at` on `menu_origin` — makes all six selectable rows
hit-test as `-1`, and **the pre-existing drawn-rows-equal-clickable-rows case does not catch it**,
because nothing in it ever flips. A seam test only covers the states it visits.

**C. Clearing a sort dropped the reader at an arbitrary row.** Every transition except the two that
*clear* set `doc.top` to the top of the new order. The clear paths deliberately did not, reasoning
that `doc.top` was "already a real byte offset in the file's own order". It is — the offset of
whichever row happened to be on top **in sorted order**, which in file order is nowhere in
particular. Hence "sometimes the bottom, sometimes the middle". *Being valid was never the property
that mattered; being predictable was.* All four in-grid clear routes go through one producer,
`table_sort_scroll_top`; the three that clear because the grid is being **left** keep their place,
which is what the text view wants.

**D. Blanks now follow the arrow** — first ascending, last descending (Wyatt's call). The old comment
argued "no value is not the smallest value" at length. Half of that argument was always the real one
and survives: the flag keeps an empty cell out of the *comparison*, which is what stops a numeric key
parsing it as `0.0` and dropping a blank into the middle of the data. Only which end has changed.

### Two things this batch got wrong

- **A and C share a commit.** Both are `table.odin` and both land against `tablesorttest`; splitting
  them needed hunk surgery that risked a non-building intermediate, which §5.3 forbids outright. The
  commit says so. If this recurs, do the two fixes in two passes over the file rather than one.
- **The header-seam sweep in `tablegridtest` mirrored bug A rather than catching it.** It passed
  `table_sort_digits_shown(&d)` to `table_header_label_col` for every column — the same document-wide
  answer the draw used — so it measured the unsorted columns against a label a cell *narrower* than
  the draw gave them, and the reserve those columns were wrongly paying was invisible to it. **A test
  that reproduces the production expression cannot falsify it.** It now asks the per-column predicate
  and counts how many columns the digit checks actually covered, so a predicate that never reserves
  fails the precondition instead of passing everything.

### Owed

- **E — a sorted cell should re-sort on commit** (Wyatt's call, same pass). Deliberately not in this
  batch: it touches `table_edit_commit`, the data-loss seam §1 of the live pass exists to cover, and
  it gets its own spec and its own review.
- **F — a headerless CSV is still assumed to have a header.** Reported in the same pass. Needs a
  heuristic and probably a toggle; it is a task, not a fix.
- **The preview half of the v0.37.0 pass**: a Tab inside a fenced code block draws `.notdef`;
  dragging the scrollbar ghosts the Split sync while the wheel is clean; a blank line may no longer
  visibly end a list item. All three are in `docs/reported-bugs.md`.
- Two items were **answered, not fixed**: trailing-two-spaces for a hard break, and setext turning
  prose over `---` into a heading. Both are CommonMark and both are what v0.37.0 intended.

Sabotage run on all four fixes, output recorded in the commit messages. 46 headless modes clean; all
five commits pass the bisectability sweep.

## 6bf. The edit re-sorts, and two preview defects (2026-08-01, v0.39.0, branch `feat/resort-on-commit`)

The rest of the two live passes. v0.38.0 (§6be) took the four table defects; this takes the decision
that was held back from it and two of the three preview reports.

### E — an edited row moves to where its new value belongs

`table_sort_shift` kept the permutation's **offsets** true across a commit. Nothing kept its **order**
true, so a cell edit left its row sitting where the old value had put it.

**One row moves; the file is not re-scanned.** `table_sort_build` is a full pass over every sorted row
— ~250 ms at the 100,000-row ceiling, ~360 ms with two keys — and paying that on every Enter would
make editing a large sorted CSV unusable. `table_sort_reposition` pulls the row out of the
permutation, binary-searches its slot and reinserts: about seventeen line reads at that ceiling.

Three things about it are worth carrying forward:

- **The comparator is not restated.** The search calls `sort_less_keys`, the same procedure the sort
  itself calls. A second comparison written out for the search would have been the fifth copy of the
  empty-and-direction rules.
- **Probe keys come from the temp allocator, not a shared arena.** `table_sort_build` materialises its
  keys only after its arena stops growing, because a realloc leaves earlier keys pointing into freed
  blocks — the ACCESS VIOLATION recorded in its own comment. A binary search compares each probe
  immediately, so it would meet that hazard on *every* probe.
- **It refuses the edit that makes a numeric key non-numeric**, and falls back to a full rebuild —
  the only thing that can re-decide a column's type. Sabotaging that refusal is not subtle: `N/A`
  reaches `sort_number`, reads as `0.0`, and sorts ahead of `2` and `10`. A typo presented as a
  number, which is what `Sort_Field.empty` exists to prevent for blanks.

**Tab commits without reordering** (Wyatt's call), and it is a decision twice over. Tab means "the
next cell in this row", and a row that jumped on every Tab would slide out from under a held key — but
it also captures a **visible row index** before the commit and consumes it after, so a reorder there
would open the next cell on a different row entirely. Shape B, in a gesture nobody would think to test.

**And a fourth sabotage caught something the other three could not.** Rebuilding `rank` off by one
leaves `perm` looking like a perfectly plausible order; no assertion about row order can see it. It
was caught only by the structural check — perm is a permutation of every row *and* rank is its exact
inverse — which is the shape worth copying whenever a procedure rewrites two arrays that mean the
same thing twice.

### A bug found while building it: `doc.top` was not carried across a cell splice

Older than E, and not in any report. An edit that inserts or removes bytes moves every offset after
it; `table_sort_shift` fixes the permutation's, and nothing fixed the scroll's.

Barely reachable in the **text** view — an edit happens at a caret, and a caret off the top of the
screen has already scrolled `doc.top` to itself. Constant in the **grid** once a sort is live, because
sorted order is not file order: editing any visible cell whose row sits *above* the top-of-screen row
**in the file** left `doc.top` one byte short of a line start, and `table_sort_pos` — deliberately
forgiving about a mid-line offset — resolved it to the row before. The grid slid up by one row on an
edit that had nothing to do with the scroll.

Found because a test asserted where a row was *after* two commits rather than one. The single-commit
version of the same test passes with the bug present.

### A tab in a fenced code block drew `.notdef`

No font has a glyph for U+0009. `text_cell_width_at`'s comment says exactly this for the grid — *"a
tab must never reach the glyph-metrics path"* — and the shaper computed the advance correctly
(`text_advance`) and then queued the glyph anyway, so `rune_face` resolved it to index 0 and the draw
rasterized a hollow rectangle.

Dropped in the shaper rather than skipped at the draw: one answer instead of one per draw path, and it
is what the zero-width branch beside it already does. **Only the tab** — other control characters keep
their box, which is the honest rendering of a byte with no business being there.

Verified on a real device, because the claim is about what reaches the GPU: three tabs put no ink on
an offscreen surface that an `X` through the identical path does ink.

### A list ended with an item's gap instead of a paragraph's

§9.3 gives a list item *"0.25 S **between items**"*. The layout spent it as the `below` of every item
including the last, so leaving a list was 4 px where entering one was 13 px — measured, before
anything was touched, with a throwaway probe over `md_walk`.

Wyatt reported this as *"a blank line still ends a list item"* failing. **The first half of that was
fine**: the prose after a list really is its own `.Para` block and was never swallowed into the item.
Only the space was wrong. Worth recording because the report named a correctness bug and the defect
was cosmetic — the probe is what told them apart, and guessing from the report would have sent the fix
into the join.

The override is a **look back** in `md_walk`, not a look ahead: a block cannot know whether its list
has ended, but the walk knows what it just passed. It fires on **prose and blanks only**. Every other
kind carries its own space-above from §9.3 and is already at least a paragraph's worth — except an
**h1, whose space-above is 0 on purpose**, and raising that would be this fix second-guessing the spec
on a case nobody reported. `mdtest`'s list-then-h1 pair caught exactly that, which is why the rule is
narrow rather than "any block after a list".

A **loose** list — items separated by blank lines — now takes a paragraph gap between its items too.
That is what CommonMark means by loose and what a browser renders. Tight lists are untouched.

### Not fixed: the scrollbar drag "ghosts" the Split sync

*"Grabbing the vertical scrollbar seems to have a ghosting type of thing on scrolling that way, with
the scroll wheel it looks fine"* — reported for both halves.

**Investigated and deliberately not fixed, because nothing was proven.** Two hypotheses were checked
and both died:

- *The sync lags a frame behind the drag.* It does not. The 9.4 sync resolves at one point per frame
  (`main.odin`), after every path that could move either side and before the draw reads them, and the
  drag handlers run well above it.
- *`g_vbar_preview` is never written in Split, so the drag maps through stale geometry.* It is
  written — there is a second draw site for the Split case (`main.odin:2095`) that maintains it.

What remains is a **cost** hypothesis with real evidence behind it but no proof of the symptom:
`md_preview_frac` is measured at **3.322 ms** per call (markdown.odin's own note), and a drag pays
that every frame while a wheel notch pays it once. That would read as stutter under a continuous
gesture and be invisible under a discrete one, which matches the report exactly — and would equally be
explained by half a dozen other things. **This environment cannot inject GUI input**, so "ghosting" is
a word nothing here can observe.

**What it needs is one observation**: does the *content* trail the thumb, or does the thumb itself
stutter under the cursor? The first points at the sync, the second at the frame cost, and they are
different fixes. Do not guess at this one — the scroll model is where this project has been burned
most.

Sabotage run on all four fixes (six sabotages: no reposition, no numeric refusal, rank off by one,
`doc.top` unshifted, tab requeued, gap override removed). 46 headless modes clean; `shapetest` and
`mdjointest` grow cases, and `md_block_gaps_for_test` exposes the walk's gaps as a plain shape so
spacing can be asserted as a sum over blocks rather than read back out of `Md_Metrics` — which would
pass with the walk broken.

## 6bg. Headerless CSVs, and tearing a tab into its own window (2026-08-01, v0.40.0, branch `feat/headerless-csv`)

The last two items from Wyatt's reported-bugs list. One turned out smaller than its entry claimed and
one turned out much smaller, for the same reason: **the entry was written from a few minutes of
reading and both guessed at the hard part.** Worth remembering before scoping off that file again.

### A CSV with no header row

Line 0 was unconditionally the header, so a headerless file showed its first row of **real data** in
the sticky band — where it could not be edited, sorted, found or counted. §10's *"silently dropping
data in a data viewer is the worst possible failure"*, happening to exactly one row.

**Three producers branch on `doc.table_headerless` and nothing else may**: `table_first_data_row`,
`table_header_fields`, `table_row_count`. Every other consumer in the grid already resolves through
one of those three, which is what made this a small change rather than a sweep — and is the payoff
from the one-producer discipline the sort work has been paying into.

**The heuristic answers only on positive evidence.** A column is numeric-consistent when every
non-empty cell *below* line 0 parses as a number and there is at least one; if any such column also
has a number on line 0, line 0 is data, because a title is a name and a name is not a number. It
cannot recognise an all-text headerless file and says so rather than guessing. **Three of its five
test cases exist to pin that it stays quiet** — a detector that fired too eagerly would take the
titles off every ordinary CSV, which is far worse than the bug being fixed.

Columns are labelled `A`, `B`, `C` when there is no header — **not `1`, `2`, `3`**, because a bare
digit in that band is ambiguous with the precedence digits v0.36.0 draws in the same cell, and the two
can appear together. One producer (`table_col_label`) so the summary row's prose and the band agree by
construction.

**Three-valued mode, not a bool.** `Auto` is not a third answer about the file, it is the absence of
an answer *from a person*, and the two persist differently: an answer is worth remembering and
teaching a family default from, a guess is worth re-deciding. The family default is **adopted** rather
than consulted, which is what lets `doc_view_apply` resolve without knowing about `App`.

Flipping the flag **clears the sort** — the row set gains or loses a row at the front, so every offset
in the permutation is one row out and a visible row would resolve to the line beside the one drawn,
which the cell editor writes through.

### Tearing a tab off — much closer to supported than its entry assumed

`reported-bugs.md` recorded the design question as *"tear-off means a new process… both windows would
be writing the same `%APPDATA%\Newtpad` session."* **That is already solved.** `main.odin`'s `primary`
flag gates every session interaction there is — restore, autosave, hot-exit save, crash binding — so a
non-primary process already runs a complete editor that does not touch the session store. The entry
had identified the right risk and not checked whether the code already handled it.

What was actually missing was three small things: the drag never detached, there was no process-spawn
helper, and a spawned `newtpad.exe <path>` would have handed its path **straight back** to the primary
via `instance_send_open` and exited — the single-instance hand-off doing exactly its job at the one
moment it is not wanted. Hence `--detach`, whose only effect is to skip that hand-off.

Decisions taken with Wyatt: **saved, unmodified tabs only** (a torn-off window has no crash
protection, so handing it unsaved work would remove protection at the moment the user is moving
something they care about); **release outside the window** as the gesture; **at the pointer, sized
like the source**.

`tab_detach` **spawns before it closes**. A close-then-spawn loses the tab outright whenever
`CreateProcessW` fails, and the tab is the only record of where the user was in that file.

**Verified end to end for real, not just headlessly**: launching `--detach 300 200 700 500 <path>`
with another Newtpad already running produced a window at exactly `300,200 700x500` with the file
loaded and the process still alive — i.e. it did not hand off. The gesture itself is the only part no
test here can reach.

### `teartest` is new, and `bookmarktest` was lying

`teartest` — one argument, exits non-zero, in §7's list. It deliberately does **not** test the success
path: detaching for real puts a window on the desktop, and a suite that does that on every sweep is a
suite nobody runs. Everything up to the spawn is covered.

**`bookmarktest` printed `FAIL` and exited 0 for its whole life.** It pinned session format 5, which
this batch bumped to 6, and the sweep called it green because the sweep reads exit codes. That is the
**tenth** mode caught this way in one day (development-loop §6 counted nine). It was found by widening
the sweep to grep for the `FAIL` *string* as well as the exit code — which is now the only honest way
to run one, and the earlier sweeps in this session were weaker for not doing it.

### Owed

- The **scrollbar-drag ghosting** from §6bf is still open and still needs one observation from Wyatt.
- The **menu/Ctrl+F focus complaint** is untouched. It needs a driven session or a focus-transition
  audit, not a guess.
- A torn-off window's tabs are outside hot-exit. Acceptable today because only saved files can be torn
  off; if that restriction is ever lifted, this is the thing that has to be solved first.

## 6bh. Any tab can be torn off now (2026-08-01, v0.41.0, branch `feat/headerless-csv`)

Wyatt, from live use of v0.40.0: *"i can only drag tabs that don't have edits, you should be able to
drag all tabs."* He is right, and the restriction was **solving the problem the wrong way round**.

The reasoning behind saved-only was sound as far as it went: a torn-off window is a second process,
a second process is not the primary instance, so it has nowhere to put a crash backup — therefore
don't let unsaved work go there. The mistake was treating "it has nowhere to put a backup" as a fact
about the architecture rather than as the thing to fix. **Give the new window a store of its own and
the restriction evaporates.**

### What travels, and what does not

A path could not carry a dirty or untitled tab, so the whole document does: `handover_write` puts
encoding, BOM, line ending, caret, scroll, path and bytes into one file under the session directory
and the child rebuilds from it. One file rather than a longer command line, so argv stays five numbers
and a filename and cannot lose a field to quoting — and it is the same shape `session.txt` already
uses, so there is one reader idiom in that file rather than two.

**A clean tab carries no bytes.** It has a file on disk that says the same thing, and the receiving
window reopens from it — which also puts a large file back on the mmap path. This matters more than it
sounds: `BACKUP_MAX` guards the *dirty* case only (a clean buffer is never backed up because it never
needs to be), so without this a clean multi-GB file would have been collected into memory and written
out to move its tab. The size ceiling and the byte payload answer the same question from two
directions and neither is redundant.

The one refusal left is a **dirty** buffer past `BACKUP_MAX`, for the measured reason `session_save`
already refuses it: a full in-memory copy plus a full write on the main thread is a multi-second
freeze and a real OOM risk at multi-GB.

### The store, and who picks it up

A `--detach` process claims `windows\<pid>` under the session root and owns it exactly as the primary
owns the shared one — same `session_save`, same autosave timer, same backups. `primary` was doing two
jobs and has been split: `owns_store` (may write *a* store) is what the session paths gate on now,
while `primary` still means "owns the *shared* session" and is still what keeps a torn-off window out
of it.

**Liveness is a lock file, not a pid.** Pids are reused, and adopting a live window's store would take
its tabs out from under it. The lock handle is held open for the process's life and Windows closes it
on death *by any means* — so "can this file be opened exclusively" is an exact test for "the owning
window is gone", including a hard kill, which is the case the whole thing exists for.

**The store survives a clean exit on purpose.** It is tempting to delete it so that "a store exists"
means "a window crashed" — and that would be wrong, because closing a window here is a **hot exit and
not a prompt**: `session_save` has just written the unsaved buffers into it precisely so they are not
lost. Deleting them would make closing a torn-off window the one way to destroy work in this editor.

### Two things this batch got wrong, both caught by looking

- **A test started launching a real window.** `teartest`'s refusal case used an untitled buffer with
  content — refused when it was written, and detachable the moment dirty tabs were allowed out. So the
  suite silently began spawning a second Newtpad on every run, and the sweep hung. The fixture is now
  the empty scratch, which is refused for a structural reason that will not drift, and the case says
  so. **A test whose fixture depends on the rule under test will rot when the rule changes.**
- **The adopter deleted a store whose restore had failed.** A store that could not be read may still
  hold backups — the unsaved work of the window that died — and removing it on a transient read error
  would destroy exactly what the mechanism exists to preserve. It now deletes only on a successful
  adoption, or when there is no `session.txt` at all (backups written before the file that names them,
  recoverable by nobody). Found while cleaning up after a manual probe, not by a test.

And one piece of vacuous coverage caught by sabotage: the first version of the adoption test asserted
`lock_try` directly, which proves the lock is held and **nothing about whether the adopter consults
it** — removing the liveness check left it green. It now drives `session_adopt_orphans` against a
store that is still open and asserts nothing is taken.

### Verified by hand, since no test can drag

A hand-written handover launched through `--detach` produced a window titled `*untitled` — dirty, no
path — with the handover file consumed. The gesture itself is still the only part nothing here can
reach.

### Owed

**A torn-off window's tabs come back at the next primary *startup*, not immediately.** Close a
torn-off window with unsaved edits while the main window is still running and that work is safe on
disk but invisible until Newtpad is restarted, which will read as lost. The fix is a live hand-back
over the existing `WM_COPYDATA` channel — the primary already receives messages on it — and it is
maybe 30 lines. It was left out to stop this batch growing further; it is the first thing to do if
tear-off gets used in anger.

## 6bi. The first UI-spec debt batch (2026-08-01, v0.42.0)

Wyatt's order for what remains: **UI debt, then the small user-reported gaps, then JSON formatting,
then column filtering.** This is the first of those. Scoped as "daily-visible polish": small,
self-contained, and things he looks at every day. Five of six shipped; the sixth is scoped and
deliberately not built, below.

### The caret blinks (§8), and it is the app's only timer

There was no blink of any kind — the caret was simply always drawn. §8 asks for 500ms, *"stop blinking
while typing and for 500ms after"*, and §10 constrains **how**: *"the caret blink is the one timer —
its own 500ms tick, redraw only on phase change."*

That constraint is the whole design. This frame loop does not spin; it blocks on the message queue and
wakes on input. So the loop asks `caret_blink_wait_ms` how long it may sleep, wakes for the phase
change and nothing else. `elapsed` is milliseconds since the last input, which is where "solid while
typing" falls out for free.

**Two things gate the timer off**, and both matter for the "idle cost zero" claim: a view that draws no
caret (asked through `doc_read_only_view`, whose own comment already says the grid and Preview have
none), and an **inactive window** — which needed a new `Window.active`, because a blink that keeps
running in the background wakes the process twice a second forever to redraw a window nobody is
looking at.

The phase is computed **once per frame into `Render_Ctx`** and read by both the sleep and the draw. If
each sampled the clock itself they would sample it at different instants — the loop waking for a
change the draw had already made.

On by default with a setting to turn it off (Wyatt's call). §12's Reduce-motion row already names the
caret as a thing that stops moving when motion is reduced, so this is one of the few options that
earns its place against principle 3.

### Current-line tint (§8), off by default

`Text_Primary` at 3% rather than a new theme role: a role would have to be authored into every theme
file for a surface whose entire definition is "the text colour, nearly invisible", and deriving it
follows the theme into Light automatically.

**The caret's visual row, not its logical line.** §8's warning — *"more turns a wrapped paragraph into
a stripe"* — is about opacity, but the same argument settles the extent: tinting every row of a
wrapped paragraph paints a block, which is that stripe arriving by another route.

Drawn **first**, under the find-match and selection quads: at 3% it would otherwise wash the brighter
marks it sits over, and those are the ones the reader is looking for.

### The split divider (§9.4): `Border_Subtle`, and a real 320px minimum

The colour was `Border_Strong`, which is what the table header's rule and the menu borders use — at
that weight the split reads as two windows rather than two halves of one document.

**The 320px minimum pane could not be a fraction, and that is the interesting half.** `SPLIT_MIN`/
`SPLIT_MAX` are 0.15/0.85, and on a 3440px monitor 0.15 is 516px so the minimum never bites, while on
a 900px window it is 135px — a preview two words wide. The rule is now pixels, enforced in
`doc_editor_right`, which every pane boundary in the app already resolves through (`md_pane_box`,
`md_pane_owns`, `md_divider_rect`, the scrollbar's hit x). One producer, so the draw, the hit-test, the
wrap width and the drag all get it at once. The fraction clamp survives as a sanity bound on a value
read off disk, where there is no window to measure against.

A window too narrow for two minimum panes splits down the middle rather than refusing — the user asked
for a split and must see one.

### h6 is caps (§9.3)

The one heading level with no size of its own: §9.3 gives h5 and h6 the same 1.00 S and weight, so
without this an h6 was indistinguishable from an h5. Uppercased on the block's **text**, not at the
draw — the shaper measures what it is given, and a draw-time transform would size every line against
lower-case metrics and paint wider glyphs into the box, which is §6j's seam in its narrowest form.

§9.3 also asks for **tracking** on h6 and this does not add it: the shaper has no letter-spacing
parameter. Recorded rather than quietly dropped.

### NOT built: joining a `>`-marked blockquote — and the estimate in the queue was wrong

`requested-features.md` called this *"the same `md_join_run` machinery, a different predicate. **Small
and self-contained.**"* **It is not**, and the next person should not start it believing that.

Both scans in `md_para_bounds` continue a run on `md_is_run_line`, which is `.Para` only. Accepting a
`>`-marked line means the predicate depends on **the run's kind**, and the kind is established by the
entry line — while the whole contract of `md_para_bounds` is that its answer is **entry-independent**
(any byte in the run yields the same bounds, which is what `md_block_start_at`'s snap and the layout
memo both rest on). It also has to compose with the existing lazy continuation, because `> a` / `b` /
`> c` is one quote in CommonMark, so the rule is "marked lines at the same depth **plus** lazily
continued unmarked ones" — a change to the run model, interacting with the budget guards, the memo key
and the setext promotion.

It is worth doing and it needs its own spec, a fixture set covering mixed marked/unmarked runs, and
the entry-independence property asserted from several bytes of the same run. **Do not treat it as a
predicate tweak.**

### `surfacetest` is new

One argument, exits non-zero, in §7's list. The blink's phase **and its wait** are asserted together
and then walked across twelve phases to prove they agree — a phase that changes at a time the loop
never wakes for is a caret that blinks only when something else nudges the app, and neither assertion
states that on its own.

The blink cases were briefly written into `teartest`, which is named for the tear-off; they were moved
rather than left there.

## 6bj. The two user-reported gaps (2026-08-01, v0.43.0)

Second item in Wyatt's order. Both were relayed from a user on 2026-07-31 and both turned out to be
*surfaces missing for actions that already existed*, which is why they are one small batch.

### Open Themes Folder

*"i want to create a new .theme file but not sure where the themes folder is on my machine."*

The cause was sharper than "undiscoverable": **for that user the folder did not exist.** `theme.odin`
deliberately does not create `%APPDATA%\Newtpad\themes` at startup — a bare read of `settings.txt` was
`mkdir`-ing it for everyone who had never touched a theme — so someone following the Settings row's
advice found nothing there and could not tell a wrong path from an empty right one.

So the fix is `themes_dir_**ensure**`, not `themes_dir`: asking for the folder is exactly the moment
it should come into existence, which is the distinction those two procedures were split over. This is
their first caller that is a user action rather than a write. Modelled on `Open_Logs_Folder`, which
exists for the same reason — the 2026-07-25 audit found logging on by default with no way to reach it.

Placed next to `Theme_Edit` in the View menu rather than at the end: someone who has just edited a
theme is the person who needs to know where theme files live.

### The tab strip's context menu

*"if you could right click the tabs to open the folder it's located in."* The action already existed —
`plat.shell_reveal` is what a non-text link resolves to — and there was **no right-click on the strip
at all**.

**Four rows, decided once with Wyatt before building**, because `requested-features.md` warned that a
tab menu invites every other per-tab command and principle 3 says fight options: Reveal in Explorer,
Copy Full Path, Close Tab, Close Other Tabs. Pin and Close to the Right were considered and left out —
pin is real state with its own ordering rules, not another row.

**The target is the whole design.** A right-click does **not** activate the tab it opens on, so every
row and every command resolves through `app.menu.ctx_tab` and never through the active document. A
menu that read the active document would explain, grey out and act on the wrong file whenever the two
differ — and closing the wrong tab is the version of that mistake that costs something. `ctx_tab` is a
**slot**, not a display index, because two of the four rows close tabs and a display index does not
survive that.

`Tab_Close_This` is deliberately a separate command from `Tab_Close` (Ctrl+W): the same words mean
different tabs. Both are in `command_needs_menu_target`, so a keymap line naming one is refused for
having no target — the same rule the six sort commands follow.

The file rows are **greyed with a reason** rather than hidden. A menu that changes shape per tab
defeats muscle memory, and the disabled-reason column already existed for exactly this.

### A latent crash found by the test, not by the feature

`request_close_tab` dereferenced `w.hwnd` with no nil guard, while its neighbours in the same file
(the lossy-encoding confirm, the reopen confirm) all use `w.hwnd if w != nil else nil`. Every
production caller passes a window so it was unreachable in the product — and driving it from a test
mode with a dirty tab is an **access violation**, which is how it surfaced. Fixed to match its
neighbours.

Two fixture lessons came with it, both recorded because they will recur: a test that closes tabs must
**activate** them first (`app_close` picks the next tab off the MRU and opens a fresh scratch when
that list empties, so a fixture where only one tab was activated grows a third tab on the first
close), and a test that closes tabs must use **clean** documents unless it means to answer a discard
dialog — `doc_from_content` marks every buffer it builds as modified.

> **Correction (2026-12-09, §6df):** the first lesson was the bug, not the fixture. Session restore
> builds exactly that shape for real, so the "third tab" was known bug 3 (audit 08-01) seen and
> dismissed four months early.

### Owed, and reported during this batch

Two tear-off defects from live use, in `reported-bugs.md` and **not fixed at Wyatt's direction**:
dragging a tab into the viewport does nothing (the detach gesture only fires outside the *window*,
which was the option chosen at scoping and is the wrong one in use), and dragging the **only** tab
spawns a second window and leaves an empty scratch behind (the refusal asks about the document and
never about the strip). They interact: making the viewport a detach region without fixing the
single-tab count makes the second far easier to hit.

## 6bk. Format JSON (2026-08-02, v0.44.0)

Third in Wyatt's order. Requested 2026-07-30 with a `.log` file that is one unreadable line and a
`tasks.json` showing the wanted result: **VS Code's Format Document, for JSON.**

### It reopens a locked decision, deliberately

HANDOFF §6aa put first-party JSON/CSV/XML reformat **out** of V1 and held it as the V2 plugin proof —
the thing that demonstrates the C-ABI formatter boundary works. Wyatt's call, asked directly:
**build it into V1.** The plugin system can prove itself on a viewer, or on a formatter for a
language Newtpad has no lexer for. A feature he wants beats a demo that does not exist yet.

### A rewrite, not a parse

There is no AST, no map, no value type. The input is walked token by token and re-emitted with
newlines and indentation between them, and that is the **requirement** rather than a shortcut: key
order must be preserved, and parse-to-map-and-re-emit loses it. It also means a number is re-emitted
as the bytes the file had, so `1.50` and `1e3` survive as written instead of round-tripping through a
float, and a string is emitted verbatim rather than re-escaped — `\uXXXX`, lone surrogates and
everything above ASCII are decisions that can change what the file means, and the formatter's job is
whitespace.

**It shares the lexer's scanners.** `lj_scan_string`, `lj_scan_number` and `lj_scan_keyword` went
package-visible for this and nothing else. The highlighter and the formatter must agree byte for byte
about where a string ends — an escape rule differing by one byte is enough to colour one span and
rewrite another. That is what makes *"do not write a second JSON parser"* true rather than
aspirational, and the test that pins it is `{"a":"{\"b\":1}"}`: structure inside a string is text.

**Unlike the lexer, it validates.** `lex_json`'s header says it *"colours, it does not validate"* —
an unterminated string colours to the line's end, an unbalanced brace is just punctuation. Right for
colouring, wrong when the output replaces the user's file.

**Four positions, not a bool.** The state is `Value | Key | Colon | Sep`, because an object has four
and a bool cannot tell a key from a value — with a bool, `{"a" 1}` reads as two values in a row and
formats happily into something that is not JSON. That was caught by a test, not by reading.

### Edit, with a ceiling

Wyatt's call again: format the buffer, not a view. **64 MB**, not `BACKUP_MAX`'s 128, because the
output is *larger* than the input by exactly what the command adds, and the peak holds the source, the
output and the piece tree's copy at once. Refusing loudly is the house style — `table_sort_build`
refuses past 100,000 rows and the summary row says so.

Invalid JSON is **marked, not silently refused** (§10's rule for malformed CSV rows): the buffer is
untouched, the caret moves to the offending byte, and the note names what is wrong there.

### Two things a sabotage pass found, and neither was the thing being sabotaged

- **The format buffers were on the frame's temp allocator.** Removing the ceiling to check the test
  could fail revealed the refusal coming back as *"unexpected character"* rather than a size refusal —
  the temp arena could not serve the allocation. Both buffers are on the heap with explicit frees now,
  which is the argument `table_sort_build`'s comment already makes: the temp arena is freed but never
  **shrunk**, so one format of a 60 MB file would leave a ~190 MB high-water mark for the process's
  life.
- **The ceiling test was vacuous**, twice over. "The buffer is untouched" is satisfied by *any*
  refusal, so it passed with the ceiling deleted; it now asserts the **note**, which says which guard
  fired. And its fixture was built on the temp allocator, so it was over the ceiling by length while
  being malformed by content — over-the-ceiling for the wrong reason. Built on the heap now, and with
  the ceiling removed all three of its assertions fail.

Also caught, and worth repeating because it is in development-loop §6 and I did it anyway: piping
`build.bat` through `Out-Null` without checking `$LASTEXITCODE` ran a **stale exe** and made a
sabotage look uncaught.

### `jsontest` is new

One argument, exits non-zero, in §7's list. The **formatter** is unit-tested in `src/base` (shapes,
key order, escapes, idempotence, every refusal, the depth bound, error offsets) — 218 base tests now.
`jsontest` covers only what those cannot see: that the command writes the buffer, that it undoes, that
an invalid file survives with the caret on the fault, and that the ceiling refuses.

One behaviour worth knowing: an **untitled** buffer is offered the command. `path_has_ext` answers
true for an empty path on the stated rule that a new buffer *"is allowed into any view — you don't
know what it will become"*, and JSON pasted into a scratch tab is exactly when someone reaches for
this. `.jsonc` is deliberately excluded: it permits comments the formatter refuses.

## 6bl. The JSON ceiling was argued, not measured — and the tab menu's dead first row (2026-08-02, v0.45.0)

Both from Wyatt within minutes of v0.44.0.

### *"how realistic is the 64MB limit... i feel like we often have double that size as average"*

He is right, and the failure is a process one worth naming: **`JSON_FORMAT_MAX` was picked by
reasoning about allocation and never measured.** The reasoning was coherent — the output is bigger
than the input, the piece tree copies it, so be conservative — and it produced a number that refuses
his *typical* file.

`newtpad jsonperf <file>` now answers the question instead. On a realistic 128 MB minified export:

```
input 128.0 MB  ->  output 264.5 MB (2.07x),  format 2126 ms,  peak 529 MB
```

So his average file costs about **two seconds and half a gigabyte**. That is a real pause and an
acceptable one for a deliberate action on a file that size; it is not a reason to refuse. The ceiling
is **256 MB**, giving that average 2x headroom and putting the worst case near four seconds and a
gigabyte.

**The peak dropped by 128 MB for one moved line.** `src` was freed by `defer`, so it stayed live
across `doc_replace_range` — which makes the piece tree's own copy of the output — putting
`src + 2*out` in memory at once. Freeing it the instant the format returns takes the 128 MB case from
657 MB to 529 MB.

**The ceiling test had to change shape.** It drove the command end to end through a fixture built just
over the limit, which was honest at 64 MB and is not at 256: padding, concatenation and the
document's copy come to roughly three quarters of a gigabyte of transient allocation *on every
sweep*. The boundary is now asserted on `json_format_too_large`, the predicate the command itself
calls, at exactly the limit and one byte past it.

### The tab context menu's first row was dead

*"the right click on tab does not open explorer to the path"*

**`menu_hit_test` claims the whole band `[TAB_STRIP_H, TAB_STRIP_H + MENU_BAR_H)` for the menu BAR
before it looks at any open dropdown.** The tab menu was anchored at `TAB_STRIP_H`, so its first row
sat inside that band: clicking it read as "empty bar area", closed the menu and ran nothing. It was
always the first row, whichever row that was — Reveal happened to be first.

The anchor moved to `TAB_STRIP_H + MENU_BAR_H`, and — the part that matters for next time — **the y
is now `menu_open_tab_ctx`'s, not the caller's.** It was a constant at a call site no test could
reach; it is a property of the menu, and `surfacetest` asserts it. Sabotaging it back to
`TAB_STRIP_H` fails that assertion with `40, needs >= 70`.

### Right-click now activates the tab

*"if you right click a different, non-active tab i think it should swap to that tab as a visual
queue"* — which reverses §6bj's decision that "a right-click is a question, not a switch". He is
right: a menu whose rows say *Close Tab* and *Reveal in Explorer* while a **different** tab is
highlighted gives the reader nothing to bind those words to.

**The `ctx_tab` targeting stays and is not now redundant.** It is what makes the rows correct in the
frame before the activation lands, and it keeps the four commands honest about which tab they act on
rather than depending on a side effect of opening the menu.

### The recurring process failure, twice in one batch

`development-loop.md` §6 says to build through PowerShell and check `$LASTEXITCODE`, because a piped
build can leave a stale exe and make a sabotage look uncaught. **It happened twice here** — once
piping through `Out-Null`, once building from Bash with output discarded — and both times the
conclusion drawn from the stale binary was wrong. The rule is not about the shell; it is that a
sabotage result is only evidence if the binary is known to be new.

## 6bm. Format JSON gets a chord, and stops being gated on `.json` (2026-08-02, v0.46.0)

*"json formatting worked, it needs a keybind though"* — **Ctrl+Alt+F**.

VS Code's Format Document is Shift+Alt+F and **that cannot be expressed here**: `Binding` has no
`shift` field, which is the same reason Save As is Ctrl+Alt+S rather than Ctrl+Shift+S. Ctrl+Alt+F is
its nearest expressible neighbour and keeps the F. Only Ctrl+Alt+Enter and Ctrl+Alt+S were taken.

### The extension gate was wrong, and the request said so

Adding the chord surfaced it: the command was gated on `doc_can_json`, which meant `.json` only — and
Wyatt's original request was illustrated with **a `.log` file that is one enormous unreadable line**.
The gate excluded the motivating example.

An extension is a good gate for a **view**, where entering the wrong one wastes a keystroke and
nothing else. It is the wrong gate for a command whose failure is already informative: pressing this
on something that is not JSON says so and puts the caret on the first byte that is not. JSON turns up
in `.log`, in `.txt`, in a scratch buffer pasted from a terminal, and in files with no extension.
`doc_can_json` is now "any text document", the `.jsonc` carve-out is gone with it, and the disabled
reason it carried is deleted rather than left saying something untrue.

### A latent hazard noticed while sabotaging

Binding Format to Ctrl+F (to check the test could fail) did **not** shadow Find — `resolve_key`
returns the FIRST match and Find_Open is declared earlier, so the duplicate was simply dead. That is
a silent outcome either way: a hand-written keymap that duplicates an existing chord gets no
diagnostic, it just does nothing. Not fixed, and worth knowing before someone debugs a binding that
"does not work".

## 6bn. Format Document: CSS, SCSS and XML join JSON (2026-08-02, v0.47.0)

*"go ahead and all css/scss and xml... add js for later future request"*.

**One command, three formatters.** `Format_Json` became `Format_Document`, still on Ctrl+Alt+F, and
`format_kind_for` picks: extension first, then the first non-space byte of the buffer. The sniff is
the original request — the `.log` file that motivated JSON has no extension to go on — and it also
covers a scratch buffer pasted from a terminal. **Extension wins over content**, so a broken `.json`
still gets the JSON error pointing at the byte that is wrong, rather than "I don't know what this is".

**CSS is guessed from content only by its extension, never by sniffing.** A stylesheet can begin with
a letter, a dot, a hash, an `@` or a comment, none exclusive to it — claiming every file that is not
JSON or XML is how a formatter comes to rewrite somebody's prose.

### CSS/SCSS: one lookahead, and SCSS comes free

Whitespace is never significant in CSS, so the same token-re-emitter shape as JSON works. SCSS is not
a second mode: nesting is more `{}`, `$vars` and `&` are ordinary tokens, and the only real addition
is the `//` comment.

**The one hard part is that `:` and `,` each do two jobs.** `a:hover` must not become `a: hover`,
while `color:red` must. The rule is a bounded forward scan at paren depth 0: a declaration ends at
`;` or `}`, a selector ends at `{`, and whichever comes first decides. SCSS sharpens it, because
there a selector and a declaration live in the same block. Similarly `,` breaks a selector list onto
separate lines but must stay inline inside `rgba(0, 0, 0, .5)` — paren depth answers that one.

**Only comments read the source's newlines.** Everything else is deliberately reflowed, but a
comment's placement is authorship: a licence header sits on its own line because someone put it
there, and `color: /* was blue */ red` is inline for the same reason.

### XML: the rule is narrower on purpose

This is the one where whitespace **can** be significant, and no attribute has to say so. The rule
Wyatt chose: an element whose own content is only elements/comments/whitespace is laid out; an element
with any non-whitespace text in **its own content** is copied byte for byte, whole subtree.

**Immediate level, not the whole subtree** — and the first version got that wrong. Asking about the
entire subtree meant one `<name>Ada</name>` anywhere made the whole document verbatim: perfectly safe
and completely useless. Laying an element out inserts whitespace *into that element's content and
nowhere else*, so only text directly inside it can be harmed; text three levels down is protected by
the same question being asked about its own parent.

The rejected alternatives are recorded in the file: honouring `xml:space="preserve"` amounts to
rewriting significant whitespace in the ~all documents that never set it, and a hardcoded
`pre`/`textarea` list works for HTML and guesses wrong on every other vocabulary.

### A use-after-free I introduced two versions earlier

The "already formatted" check compared `out` against `src` **after** `delete(src)` — added in v0.45.0
when the source was freed early to cut the peak. Freed memory usually still holds its bytes, so the
test could not see it. The comparison is computed before the free now.

### Not built, and it is not about effort: JavaScript

Recorded in `requested-features.md` with the reasoning. ASI, the regex-versus-division ambiguity and
nested template literals each make a token-level rewrite **unsafe rather than imperfect** — the
failure mode is silently changing what the code does, on a command that edits the buffer. It needs a
real parser and a differential test that re-parses to prove the AST is unchanged. It is now the
plugin system's best motivating example, which is what §6aa wanted a formatter for in the first place.

229 base tests (up from 218): the three formatters are unit-tested there, including idempotence for
each — pressing the command twice must equal pressing it once, and for XML that is where a naive
implementation drifts, because the newlines it just wrote look like text on the second pass.

## 6bo. Both tear-off defects (2026-08-02, v0.48.0)

The two reported against v0.41.0 and documented at Wyatt's direction. They interacted, and were fixed
together for that reason.

### Dropping into the viewport now detaches

The gesture was "the pointer left the window", chosen at scoping over "drag below the strip by a
clear margin". In use it is the wrong one: dragging a tab down into the document is what every
browser treats as a tear-off, and **on a maximised window there is barely anywhere to go that IS
outside**. Both rules are live now — the window one still catches a drag onto another monitor.

The threshold is one tab's height below the strip: far enough that a sloppy reorder cannot reach it,
near enough that dragging into the document obviously qualifies. `teartest` brackets it on both sides,
because the rule this has to stay out of the way of is the ordinary reorder.

### The only tab goes nowhere

Tearing off the last tab spawned a second window holding the document and then closed the only tab
here — which, because a window never fails to a closed state, left a **fresh empty scratch** behind.
Two windows where there was one, and the original blank.

The count is asked in `tab_detach` rather than in `tab_can_detach`, because it is a question about the
**strip** and not about the document, and it is asked before the spawn so the "spawn before you close"
ordering is undisturbed.

**The sabotage for this one spawned a real window and hung the test run** — the detached child
inherits stdout, so the pipe never closed. That is worth knowing before someone sabotages it again:
the hang IS the evidence. The stray window and the store it left behind were cleaned up by hand.

### A third thing, found while cleaning up after that

`%APPDATA%\Newtpad\windows` held an **immortal orphan**: a torn-off window's store with a valid
header, zero tabs and no backups. `session_adopt_orphans` removed a store only when the restore
*succeeded* or when `session.txt` was *absent*, so a readable-but-empty one was retried on every
launch forever.

The distinction that matters is **"could we read it"**, not "did it give us anything". A store whose
file cannot be read may still hold the unsaved work of a window that died, and deleting it on a
transient read error would destroy exactly what the mechanism exists to preserve. A store that reads
fine and holds nothing is finished business. Both cases are now explicit.

## 6bp. Column filtering — batch 20 (2026-08-02, v0.49.0)

*"would also be nice to filter columns, and have a dropdown list of all items in the column to filter
like powerbi/excel has."* The sort half shipped in v0.36.0; this is the rest, and it closes §10's
table work.

Decisions with Wyatt: **checkboxes with Select All**, **refuse past `TABLE_SORT_MAX`** (the sort's
answer and the sort's limit), **filter and sort compose**, **exclusive with `Ctrl+L`**.

### `view` is the whole design

`Table_Filter.view` is the sort's `perm` **with the hidden rows removed** — data-row indices in
display order. So the filter composes with the sort rather than being a second row model beside it,
and every consumer that already resolved a visible row through `table_sort_row_at` keeps working by
reading one more indirection. With no sort it is the same array built from file order, which is what
lets a filter exist without one.

Three producers changed and nothing else: `table_sort_rows`, `table_sort_perm_row`, `table_sort_pos`.
`table_row_start` gained one new predicate — `table_indexed` (sorted **or** filtered) — because a
filter also resolves rows through the index, and leaving it walking lines would resolve a visible row
to a **hidden** one. That is the cell editor writing to a row the user cannot see, and it is what the
seam test drives.

**The sabotage is the proof:** point `table_row_start` back at `table_sorted` and an edit to visible
row 1 lands on `a,2` instead of `c,4` — a value written to the wrong row, exactly the shape
`table_edit_line_intact` exists to catch.

### Three real bugs the tests found, none of them the feature itself

- **Zero-is-init, again.** `Table_Filter.col` started at 0, which is **a valid column**, so every
  fresh document read as "filtered by column 0", built a view over every row, and sent every row-set
  consumer down the filter path. `Sort_Key.col` records this exact trap and pays for it with an
  explicit `TABLE_SORT_NONE` reset; the filter uses an explicit `active` bool, which cannot be got
  wrong.
- **The filter outlived its own index.** `doc_index_start` clears the sort — which empties `offs` —
  and `view` indexes into `offs`. A live filter over an empty index is every row resolving to nothing.
  Every site that invalidates the row index now clears the filter with it: the two share `offs`, so
  they share a lifetime.
- **A re-sort left a stale view.** `perm` is rebuilt and `offs` with it, so a live filter is
  re-applied at the one place `perm` is produced — not in each of `table_sort_set/add/drop/cycle`,
  which is four chances to miss the fifth.

### The dropdown is the context menu, not a new widget

`Menu_Item` gained a `payload`, and `checked` now takes the item — so a **generated** row set can say
which value each row is. The filter's dropdown is then the same draw, hit-test, scroll, keyboard and
edge clamp the header and tab menus already use, instead of a second scrolling list with its own bugs.

The rows live in an **App-owned** buffer, not the frame's temp allocator: `menu_open_ctx` keeps the
slice and a menu survives into the next frame, which its own comment names as the trap for exactly
this kind of caller.

`(Select All)` is a **three-way** control: ticked means everything shows, so pressing it while ticked
hides everything — which is what you press before picking two values out of two hundred.

### The summary row says how many are HIDDEN

Not a filtered count, because `table_row_count` walks lines and knows nothing about a filter. A grid
showing 12 rows under a line reading "4,000 rows" reports a different file; "4,000 rows · filtered by
status (3,988 hidden)" is two facts that reconcile. It sits outside the clickable run, which already
means "clear the sort" — one target cannot mean two things.

### Owed

- The filter is **not persisted** in the session. The sort is not either, and for the same reason
  (`Doc_View` carries neither), so this is consistent rather than an oversight — but a filter is more
  expensive to rebuild by hand than a sort.
- ~~A value list is capped at `TABLE_FILTER_VALUES_MAX` (512) and the scan is linear over the distinct
  set, so a column with thousands of unique values stops adding rather than degrading. Values past
  the cap are **kept**, never hidden — hiding rows on the strength of a list that stopped early would
  remove data the user was never shown a checkbox for.~~ **Paid off in §6br, one day later, after it
  turned out to be reachable on a 1,000-row CSV.** This entry is the reason the bug survived review:
  it reads as a bounded, deliberate trade, and the number that makes it a *defect* rather than a
  trade — how many rows a truncated list leaves uncontrollable — is not in it.

## 6bq. The filter dropdown, made usable (2026-08-02, v0.50.0)

Four complaints against v0.49.0, all about the dropdown rather than the filtering under it:

> *"on the filter, there's no scroll bar, it shouldn't be the full vertical height of the window...
> something reasonable"* — *"when you click it the menu goes away and it doesn't look like it actually
> filters anything"* — *"there should also be a search bar of sorts in this menu of the column
> choices... it's annoying to scroll to find the one you need"*

### The click bug was a reopen bug

`.Table_Filter_Open` re-scanned the column and re-ticked every value **on every invocation**, and the
command that ticks a row reopens the dropdown. So a tick was applied and then immediately erased by
the reopen — the grid really did filter, for less than a frame. It now early-returns when the same
column already has a live filter, and only the dropdown is reopened.

The other half was `menu_hit_test` closing the menu on any pick. `command_keeps_menu_open` names the
two commands that must not (`.Table_Filter_Toggle`, `.Table_Filter_All`) — a checkbox list you have to
reopen after every tick is not a checkbox list.

### The row cap applies to generated lists only, and menutest is why

`MENU_MAX_ROWS` (12) shipped unconditional in the first build of this fix. The **Edit** menu is twelve
commands and five separators — fourteen rows' worth — so Font became an unreachable row again, which
is the precise bug the `more_above`/`more_below` arrows were added for. `menutest`'s hover probe caught
it within the same sweep.

The cap now applies only when `menu_is_filter_dropdown` holds. A hand-written menu cannot run away —
a person typed every row of it — and only the window-height clamp has ever applied there. Both halves
are pinned: `menutest` asserts every bar menu gets its full height on a tall window, `tablesorttest`
asserts a sixty-value list is capped at twelve rows on a 2000px one. Reapplying the cap
unconditionally fails the first; removing it fails the second.

With a cap there is finally something to scroll, so the dropdown grew a proportional scrollbar
(drawn, not draggable — the wheel and arrows are how you move) and `menu_wheel`, which is the mouse
route into `menu.top` that the scroll state had lacked since the day it was written.

### The search box is an ITEM, not a band

`Menu_Item.text` makes a `.None` row a **label** instead of a rule. That one field is the whole
mechanism: `item_enabled` already refuses `.None`, `menu_item_at` already returns −1 for it, and
`menu_step` already walks past it — so the search box is un-pickable, un-highlightable and correctly
clipped without a line of new machinery.

A band above the rows was the alternative and would have threaded its height through
`menu_dropdown_rect`, the draw, the hit-test, `rows_fitting`, `menu_wheel` and `menu_scroll_to_item`.
Six consumers of one coordinate is the shape of every seam bug in this file. `item_h` is the only
procedure that learned anything, and sabotaging it back to separator height fails four assertions —
including *a click on the first value row hit-tests to it (4, want 3)*, which is a tick landing on the
wrong value.

**The payload is the true value index, never the row's position.** A search that hides rows therefore
cannot make a click tick the wrong value. Sabotaged to a running position, five assertions fail.

Typing routes through `menu_filter_query_rune`, checked **first** in main.odin's character drain — the
dropdown is on top of everything and, unlike a bar menu, has a field. Backspace needs its own
`.Menu_Search_Back` command rather than a `.Menu`-context binding of `.Backspace`: main.odin closes the
menu on any non-menu chord, so binding the editor's Backspace here would dismiss the dropdown *and*
delete a character from the document behind it. Both refuse when there is nothing to take, so an open
menu never silently eats an edit.

`(Select All)` is deliberately **not** filtered by the query — "type three letters, Select All" means
all of the matches, which is the operation the search exists to make possible. The query is cleared on
every open and close; a stale one would silently pre-filter the next column with a word that has
nothing to do with it, and `tablesorttest` fails on one leftover byte.

### Owed

- The search row scrolls off the top like any other row. Pinning it would mean the draw emitting a row
  the hit-test computes differently, which is the trade this design exists to refuse. Revisit only if
  a long list makes it actually annoying.
- The match is ASCII case folding, hand-rolled. A Unicode fold is a table this layer has no business
  carrying; the values are the column's own text.

## 6br. Five filter-dropdown defects, and the one that was two (2026-08-02, v0.51.0)

v0.50.0 shipped that morning. Wyatt drove it on `customers-1000.csv` and came back with five
complaints:

> *"scrollbar direction in the filter menu is wrong. when you filter, and deselect all it shows rows
> still, it should hide anything other than the filter. when you select something it does go to the
> top but there are the other unfiltered rows below there. in the filter menu if you click in between
> options it closes the modal. i think the names/numbers in the modal should be alphabetical/numerical
> ascending"*

### Two of the five were one bug, and the arithmetic identified it before any code was read

`TABLE_FILTER_VALUES_MAX` stopped the distinct list at 512; `keep()` deliberately **kept** any value
the list never saw. Together: on a column with more than 512 distinct values, rows carrying the 513th
onward are visible under **every** selection, including none of it.

```
customers-1000.csv, column "First Name":  536 distinct
listed distinct:              512
rows with an unlisted value:   27
first such row: 925    last: 1000
```

His screenshot read `1,000 rows · 12 columns · filtered by First Name (973 hidden)` over 27 rows
numbered 925 → 1000. Not a near match — the arithmetic. "Deselect all still shows rows" and "the other
unfiltered rows below there" are the same defect seen twice: values are collected in first-seen order,
so the cap is hit partway through the file and every unlisted value lives in its **tail**. That is why
it read as the grid giving up below a certain row rather than as a membership bug, and it is the most
useful thing in this entry — *where* the survivors clustered was the evidence that named the cause.

### The cap is gone, not raised, and the reason is that it never bought what it claimed

Its comment said it existed because the distinct scan is quadratic. True, and it bounded a **second**
scan nobody had noticed: `keep()` was also linear over `values`, and `keep()` runs on every checkbox
click rather than once per open. One `map[string]int` deletes both, and with it the cap's entire
justification. The remaining ceiling is the one already doing the work — `TABLE_SORT_MAX` refuses to
filter past 100,000 rows, and a 100,000-row file has at most 100,000 distinct values, so there is no
unbounded case to defend.

Wyatt proposed PowerBI's "5k then Load more" and was talked out of it, which is worth recording
because the argument generalises: **load-more would have reintroduced this exact defect as a design
feature.** A partial load is a value with no checkbox, and `(Select All)` becomes ambiguous about
whether it means the loaded 5,000 or all 40,000. PowerBI needs paging because its list is a remote
query over a dataset it does not hold; ours is a local scan of a file already mapped, so the pattern
would have been imported without the constraint that produced it.

### The list ascends now, which overrules a comment that argued the other way

`Table_Filter.values` said first-seen order was deliberate — "the list is a picture of the column, and
sorting it hides whether the data is grouped" — and `ts_case_filter` asserted it. Both were amended
rather than worked around. The old argument was not wrong about what first-seen order *shows*; it was
wrong about what the list is *for*. Nobody reads a 536-row checkbox list as a picture of a column;
they look for one name in it.

Numeric columns compare numerically, decided by `table_is_number` over every non-empty value — the
same predicate `table_sort_build` settles each sort key with, deliberately, so the two features cannot
come to disagree about which column is a number column. Text folds case with a case-sensitive
tiebreak, because without it `"ABC"` and `"abc"` are mutually not-less and the list reshuffles between
two opens for no visible reason. Blanks last, which is **not** the sort's empty-follows-the-arrow rule:
that exists because a sort has a direction, and this list has none.

It happens once, at the end of `table_filter_open`, **before `f.active` is set**. That ordering is
load-bearing and is written down in both places that depend on it: `Menu_Item.payload` indexes
`values`/`on`, so a reorder after a tick existed would re-point every checkbox — tick `Alvin`, hide
`Andrew`. The other half of the guarantee is in commands.odin, where reopening an already-filtered
column deliberately does not rescan. Either fact changing alone breaks the other.

### Two seam bugs, both the same shape, and the second was found reviewing the first

`menu_item_at` returns −1 for two unrelated situations — outside the menu, and on a row that cannot be
picked. `menu_hit_test` had only that one sentinel, so a click on the separator was read as a click on
the document and dismissed the menu. `menu_dropdown_hit` answers the second question from the same
`menu_dropdown_rect`, and the dropdown branch became three outcomes instead of two.

Writing that comment produced the claim that the **scrollbar strip** was one of the regions reaching
the dead-space path. Checking it before shipping the sentence showed the opposite: the strip is drawn
at `x0 + w - bw`, *inside* the dropdown's width, and `menu_item_at` bounded x by the full `w` — so a
click aimed at the thumb resolved to the row behind it and **ticked a value**. Sabotaged, that click
returns `.Table_Filter_Toggle` instead of `.None`.

Latent because it needs a list long enough to scroll, which the value list rarely was at 512 and
always is now — the same shape as the `doc_close` leak below. `scrollbar_w` is now one producer for
"is there a strip and how wide", consumed by the draw that paints it and the hit-test that refuses it.

**The lesson is not about scrollbars.** A comment asserting something about a *sibling* region of the
widget it documents is a claim, and checking it cost two minutes and found a real defect. Both bugs in
this section are development-loop.md §4 Shape B.

### `doc_close` never freed the filter

`table_sort_free` sat alone on that line for the whole life of the feature: `offs`, `perm` and `rank`
were released, and the filter's clone-per-distinct-value, three arrays and map were not. Bounded at
512 small strings while the cap existed; unbounded to `TABLE_SORT_MAX` the moment it came off. Fixed
in this batch rather than filed, because this batch is what made it matter.

### The wheel

`plat.Window.scroll_delta` is `+down / −up`, and every other consumer in the tree adds it —
`doc.filter_top`, `doc.h_scroll`, `doc.table_hscroll_px`, `doc_scroll`'s row step. `menu_wheel` was the
one subtractor. The thumb was never wrong; it tracks `menu.top` faithfully, and `menu.top` ran
backwards. The test asserts the **sign**, because one asserting only "top changed" passes against the
bug — and under the sabotage one of its four assertions did pass by coincidence, which is the argument
for asserting more than one point on a scroll range.

### What this batch got wrong

- **The design doc shipped a claim about the scrollbar that was false**, and it was only caught because
  writing the same claim into a code comment prompted a check. The doc is corrected, but the lesson is
  that a spec written from investigation carries investigation's unverified asides into the code.
- **The uncapped-values test crashed rather than failed under its own sabotage.** With the cap
  restored, `f.on[599]` on a 512-entry array faults with `0xC000008C` — so the four FAIL lines printed
  and then the run died before the rest of the suite. Now guarded. A test whose failure mode is a
  bounds fault reports less than one whose failure mode is a message, even though neither is green.

### Owed

- **The `▲`/`▼` arrows have the scrollbar's old problem and keep it deliberately.** They are drawn at
  `x0 + dw - sx(16)`, left of the strip and over row text, so clicking one ticks the row behind it.
  Left alone because they are muted `UI_SMALL_PX` glyphs with no button affordance — a click there
  reads as aimed at the row — and excluding them would carve a dead notch out of the middle-right of
  two rows, which is worse than what it fixes. Revisit only if they ever become clickable controls.
- **The filter is still not persisted in the session**, unchanged from §6bq.
- `dropdown_w` and `menu_dropdown_rect` walk every item to find the widest row, and are called several
  times a frame. At the old 512 cap that was invisible; at 100,000 values it is ~1 ms/frame of pure
  measurement. Not measured under load yet, and the fix if it bites is a width memoised on
  `menu.ctx_items` (the only two places it changes are `menu_open_ctx` and `menu_filter_requery`).

## 6bs. The dropdown's scrollbar becomes a control (2026-08-02, v0.52.0)

> *"scroll wheel works, scrollbar doesn't in that modal"* (Wyatt, live use of v0.51.0)

### §6br removed the objection that was blocking this

The bar shipped in v0.50.0 as **drawn, not draggable**, and its comment gave the reason: a drag
*"would need its own hit-test inside a surface whose every other pixel already means 'pick this
row'"*. That was true when it was written and stopped being true one release later — §6br excluded
the strip from the row hit-test to stop it ticking checkboxes, which is precisely the "own hit-test"
the objection said was missing. **The blocker had already been removed as a side effect of fixing
something else, and nobody noticed until Wyatt tried to drag it.** Worth watching for: a
*"deliberately not done"* comment can be invalidated by an unrelated change, and nothing re-reads it.

### It reuses the document's bar rather than deriving a second one

`vbar_grab_at` and `vbar_frac_at` are used verbatim on a `Vbar` built by `menu_vbar`. Their
exact-inverse property — press the thumb, hold perfectly still, the list does not move — was paid for
once on the editor's bar after an earlier version disagreed with its own inverse by
`track_h / (track_h - thumb_h)`. Re-deriving it here in row units would have been re-buying it, and
main.odin's comment on `vbar_frac_at` asks for exactly this: the bars map onto different models, and
the only thing keeping them honest is that the pointer-to-fraction half is identical. Sabotaged
(`scroll_grab = 0`), pressing the thumb jumps the list six rows.

A press on the bare track **jumps** rather than paging, because that is what `vbar_grab_at` returning
0 already means for the document's bar — Wyatt asked for it to *"act like the regular vertical
scrollbar"*, and one bar in the app behaving differently is worse than either rule.

### `menu_vbar` is now the one producer, and it fixed a latent disagreement

Four consumers: the draw, `menu_item_at`'s lane exclusion, the drag's press, and the drag's step.
Building it exposed that the thumb's position was derived in the draw from `total - app.menu.rows`,
which is **not** the range a drag can reach — rows are not all one height (a separator is 0.4 of one),
so the reachable last-top depends on where you start. `menu_scroll_last` is now the single definition
that `menu_wheel`, the thumb's position and the drag's mapping all use, so "the thumb hits the bottom
exactly when the last row is on screen" is a property rather than an arithmetic coincidence.

The bar is 8 wide in a 12 lane (`MENU_SCROLLBAR_W_96` / `MENU_SCROLLBAR_LANE_96`), the same
drawn-versus-grabbable split `SCROLLBAR_W_96` (14) and `SCROLLBAR_TRACK_W_96` (8) make for the
document. 4px was unhittable; collapsing the two numbers means choosing between an ugly bar and an
unhittable one.

### The one trap, and it is documented in the file it came from

`menu_scroll_mouse` clears `window.mouse_pressed` and **never** `window.mouse_down`. `mouse_down` is
persistent platform state, and zeroing it mid-gesture kills the drag twice over: the latch sees
`!mouse_down` next frame and clears itself, and `WM_MOUSEMOVE` only updates the pointer while the
button is held, so the coordinate stops moving too. That is verbatim the bug `Drag_Latches`' comment
records for the grid's horizontal bar (v0.17.1). Sabotaged by adding the clear, the drag moves on the
press frame and then freezes — `top 0 + 12 visible` after dragging to the bottom — which is exactly
how Wyatt described that older bug.

The consequence is that `app.menu.scroll_drag` has to be excluded **at** main.odin's caret branch
rather than by consuming the event, joining the four latches already listed there. It also joins the
`polling` set, or the list only moves when some other event happens to wake the frame loop.

The latch lives on `Menu_State`, not as a main.odin local like `scrollbar_drag`, so `menu_close` can
end it: Escape mid-drag would otherwise leave it set with no dropdown under it.

### Owed

- **`menu_scroll_last` is O(n · rows) and is now called several times a frame** (the draw, the
  hit-test, and each drag step), joining `dropdown_w`'s existing per-frame walk. At Wyatt's 536-value
  list that is ~28k operations a frame — nothing. At the 100,000-value ceiling the filter now permits
  it is several milliseconds, and it would be the first thing to fix if a huge column ever feels
  sticky. Both are the same fix: memoise on `menu.ctx_items`, which changes in exactly two places
  (`menu_open_ctx` and `menu_filter_requery`). Not done now because nothing has measured it.
- The `▲`/`▼` arrows still hit-test to the row behind them, unchanged from §6br and for the same
  reason.

## 6bt. The draw owned `top`, so the drag did nothing (2026-08-02, v0.53.0)

> *"the scrollbar still does not work on that modal"* (Wyatt, live use of v0.52.0)

**§6bs shipped broken with every one of its assertions green.** That is the whole value of this
entry, and the failure is not the scrollbar — it is what the tests were allowed to skip.

### What was actually wrong

`menu_draw_dropdown` calls `menu_scroll_to_item` on **every frame**, which pulls `top` to wherever it
must be for `menu.item` to stay visible. `menu_open_ctx` sets `item` to the first enabled row —
`(Select All)`, index 1. So a drag to row 51 was reverted to 1 before the frame reached the screen,
every frame, forever.

**The wheel escaped it by luck, which is why the bug looked like it was about the scrollbar.**
Wheeling holds the pointer over a row, and `menu_hover_item` retargets `item` to that row each frame,
so the pull is a no-op against a highlight that is visible by construction. Dragging holds the pointer
on the scrollbar's *lane* — which §6br had just taught `menu_item_at` to refuse — so `item` stayed
stale and the pull was not a no-op. **§6br's fix is what exposed §6bs's bug**, and neither is wrong on
its own.

### The rule that was already written down

CLAUDE.md: *"scroll resolution must not happen inside the draw."* It was, and had been since the
dropdown first outgrew a short window. Nothing noticed while the only thing that moved `top` was the
highlight itself — the draw and the input phase agreed because there was only one writer. The moment
a second writer existed, the draw won every argument.

`menu_scroll_to_item` is now **edge-triggered**: it fires when the highlight *moves*, not on every
frame it is drawn. "Keep the highlighted row visible" is a rule about a transition; applied every
frame it silently becomes "the highlight must be visible at all times", and those are different rules
with the same name. `item_scrolled` records what `top` was last resolved against, with `-2` as the
never-resolved sentinel at each of the five places that reset the highlight.

### Why the tests passed, and what they now do

Every assertion in §6bs drove `menu_scroll_mouse` and **never drew**. The drag worked perfectly in a
world with no draw. Three things came out of fixing that:

1. The regression test calls `menu_scroll_to_item` — what the draw calls — not `menu_resolve_top`.
   The pure resolver still answers *"pull it back to 1"*, correctly; the question was never what it
   returns, it was whether the draw is entitled to ask. A test that could only reach the resolver
   could not see the bug at all, so the procedure lost its `@(private = "file")`.
2. The test has to **model a frame having already drawn** before the drag. Without that it opens and
   drags before anything rendered, which no user can do, and it fails on the legitimately-owed first
   resolve rather than on the bug.
3. It asserts **both directions**. "The draw leaves a dragged list alone" is satisfied just as well by
   deleting the feature, which would break arrow-key navigation through any list taller than its box —
   so it also asserts that moving the highlight still scrolls it into view.

Sabotaged back to level-triggered: `top 1, dragged to 51`.

### What this batch got wrong

- **Shipping §6bs at all.** The gap between "menu_scroll_mouse sets `top`" and "the list moves on
  screen" is a whole frame's worth of code, and nothing in the suite crossed it. I told Wyatt the
  untested case was main.odin's *ordering*; it was the draw, one layer further on.
- **The pattern to take from this:** when a change adds a second writer to a piece of state, the test
  that matters is not "does my writer write" — it is "who else writes this, and who wins". `top` had
  exactly one other writer and it ran later every frame.

### Owed

- **`menu_scroll_to_item` still runs inside the draw.** Edge-triggering removes the bug, not the
  CLAUDE.md violation. The real fix is calling it from the places that move the highlight — `menu_step`
  and the keyboard handlers — which need the dropdown height, hence the rect, hence `t` and the window
  dimensions. Worth doing with the renderer/ui extraction rather than alone.
- `menu_scroll_last`'s cost, unchanged from §6bs.

## 6bu. The grid ate the drag, and the arrows sat on the bar (2026-08-02, v0.54.0)

> *"clicking the bar works not but not hold and drag, also it looks liek the arrows are underneath
> it?"* (Wyatt, live use of v0.53.0)

### The drag: a latch that lived outside the struct built to catch it

`ro_surface_swallows` zeroes `window.mouse_down` on every press over a read-only surface, and
**the grid is one**. `Drag_Latches` exists precisely so a cross-frame drag can veto that — its
comment records the v0.17.1 bug where `hscroll` was missing from the list and the grid's horizontal
bar *"moved on click and froze on drag"*. That is verbatim this report, one latch later.

`app.menu.scroll_drag` was never a field of `Drag_Latches`. The press frame worked (the scrollbar runs
before the swallow), and the swallow killed `mouse_down` before the next frame, so the drag ended
after exactly one frame. **The filter dropdown only ever opens over the grid, so this was not an edge
case for it — it was the only path**, which is why the feature looked completely dead rather than
flaky.

**The guard that should have caught this is real and did not fire, and that is the lesson.**
`hscrolltest` enumerates every latch and is protected by `#assert(size_of(Drag_Latches) == 5)`, so a
new *field* cannot go untested. But the assert only fires when the struct changes, and v0.52.0 added
the latch as `app.menu.scroll_drag` and never touched the struct. **The invariant enforced is "every
field is tested"; the one needed is "every cross-frame drag latch is a field."** The assert (now 6)
and the enumeration say so in as many words now. Sabotaged by dropping `menu_scroll` from the
predicate: `hscrolltest` fails 3/3 and exits 1.

I also swept the wrong list. `hscrolltest` is named in §7's required modes and was not in the
ten-mode list I had been running from the batch's own plan — so the one mode that covers this exact
seam went unrun for two releases. The sweep for this batch was the full §7 list, 48 modes.

### The arrows are gone, and that is subtraction rather than relocation

They were drawn at `dw - sx(16)` while the bar's lane starts at `dw - sx(12)`: a muted glyph sitting
across the thumb's travel, exactly as Wyatt saw. Moving them left would have put them back over row
text, which is where they already hit-tested to the row behind them (§6br's Owed).

Removing them costs nothing, and that is **checkable rather than a matter of taste**: an arrow drew
when `top > 0` or `top + rows < len(items)`, and either makes `len(items) > rows` true, which is
exactly when the scrollbar draws. The arrow set was a strict subset of the bar's, so the bar says
everything they said and adds how much and where — and now it can be grabbed. They existed because
for one release there was nothing else to say it.

### What this batch got wrong

- **Three releases to fix one feature**, and each fix exposed the next layer: the row hit-test
  (§6br) → the draw owning `top` (§6bt) → the frame owning `mouse_down` (here). Each was a different
  procedure claiming the state the drag needed. A dropdown scrollbar touches the hit-test, the draw
  and the input phase, and I tested it against one of the three at a time.
- **The pattern, stated once more because it keeps recurring in this feature:** every one of these
  was another owner of shared state — `menu.item` vs `top`, the draw vs the input phase, the grid vs
  the drag. The question that would have found all three on the first pass is *"what else writes
  this, and who runs last?"*

## 6bv. The headless modes can fail now (2026-08-02, v0.55.0, branch `fix/test-mode-exit-codes`)

§5 had carried this for two days as *"60 of 86 modes print `FAIL` with no `os.exit`… **nobody has
done that pass**"*. This is that pass. It is the first batch in a while aimed at the harness rather
than the product, and the reason to do it before anything else was that **every other verification
in this project rests on it.**

### The entry overstated the work and understated the problem

Both halves are worth recording, because the entry is what deterred anyone from starting.

**Overstated:** it read as 60 bespoke judgment calls. A scan of the actual `FAIL` sites says
otherwise — **396 of the 403 were correctness assertions and 7 were wall-clock gates**, and **55 of
the 60 modes already kept a `bad` counter or a `fail` flag and already printed the verdict.** Two
idioms covered nearly everything (`"csvtest: 0 failures"` and `"themetest: all ok"`), so for most
modes the missing piece was one line. The pass was mechanical for 53 of them.

**Understated, and this is the part that mattered:** an exit code cannot fail on an assertion nobody
counted, and **four modes were asserting into the void.**

- **`sehtest` printed whether the SEH guard caught a real page fault and never checked the bool.**
  That guard is what stands between a mapped-file page fault and a hard crash. The worst thing this
  mode could possibly discover, it would have reported at exit 0.
- **`vnavtest`'s `chk` printed and did not count** — all seven caret-edge assertions were decorative,
  the identical shape to `key_chk`, which had a live FAIL sitting in the tree for a year.
- **`dpitest`'s column-grid linearity check** printed `FAIL` and never touched `bad`.
- **`regextest` never counted its planted needle at all** — neither "found" nor "re-found after
  editing mid-search", the second of which is the use-after-free guard.

So the static scan that produced "60" was measuring the symptom. **A mode with no exit code and a
mode with an uncounted assertion look identical from outside and need different fixes**, and only
one of them was written down.

### The fix is a shared exit, not 60 tails

Every mode now ends at `mode_done(name, bad)` or `mode_done_flag(name, fail)`, which prints the
summary and exits 1. The point of routing it through one procedure is that the exit is part of the
single statement that ends the mode — `return mode_done(...)` — rather than a line underneath it
that the next mode's author has to remember. The 20 modes that were *already* correct were converted
too, so the invariant is "every mode ends here" rather than "most do".

**`modeguardtest` is what makes that true of the next mode rather than only of today's.** It reads
`test_modes.odin` and fails if a dispatch arm returns without routing through the shared exit, if a
name handed to `mode_done` matches no arm (a typo silently unguards the mode it meant to name), or if
an exemption has gone stale. Exemptions are a struct with a mandatory reason, because an exemption
list is how a rule quietly stops applying.

**It is a source-text check, which §7 rightly flags as brittle** (`tablegridtest` is the cautionary
tale). The difference is that the thing being guarded *is* source text — "no arm returns without the
shared exit" is a property of how the file is written — and Odin's `#assert` takes constants, so
there is no compile-time form. It also does **not** claim `mode_done` is on every *path* through a
mode, only that each mode names itself to it. That is the shape of the regression that produced the
60.

**The guard found two things on its first run**, which is the argument for it existing:
`mdtabletest` and `splittest` used `if fail {os.exit(1)}` and so were behaviourally correct but
outside the invariant, and `raw`/`live` had been put in the exemption list by hand — except they are
two-argument modes (`newtpad <file> raw`) that no `os.args[1]` arm dispatches, so the entries read as
coverage and were not. The stale-exemption check caught the exemption list I had just written.

### Timing gates stay out of the exit code, and that is a decision

Wyatt's call, and the reason is the same one this batch exists to serve: a bare millisecond
threshold on a debug build reddens when the machine is busy, and **a sweep that cries wolf is one
people learn to ignore** — which is precisely how 60 modes drifted. `colperftest`, `scrollperftest`
and `regextest` now print `WARN` and do not fail. **`mdperftest` and `rulestest` keep theirs**, and
the distinction is not taste: both carry a *measured* debug multiplier (`DEBUG_MULT`, and rulestest's
8.5× debug-vs-release figure) rather than a bare number, and both exist to be that gate — demoting
them would leave a mode named "perf" incapable of failing, recreating the disease.

Grep `FAIL` for correctness, `WARN` for timing. §7 says so now.

### Verification

87 modes swept green, 229 `odin test` cases pass, and **seven sabotages were applied in one build
and every one produced exit 1**: the SEH guard forced to report it did not catch, a wrong expectation
in `vnavtest`, a non-linear column grid in `dpitest`, `regextest`'s needle forced missing, an
injected count in `csvtest`, a forced flag in `crlftest`, and `blurtest` reverted to a bare
`return true` — which `modeguardtest` named by mode. `sessionlosstest` needed no fixture at all: it
ships its own sabotage switch (`sessionlosstest <file> old` reproduces the data loss), and it now
exits 1 there, which is the check on the check.

### What this batch did not do

- **`celltest` prints a cell/byte round trip it never asserts on.** It is exempt *by name with the
  reason written as owed work*, not because it earned an exemption. Giving it a real assertion is a
  different job from wiring up exit codes and was not smuggled into this one.
- **`modeguardtest` cannot see the two-argument modes** (`<file> count|filtertest|repltest|…`), which
  are switch cases rather than `os.args[1]` arms. They are outside the invariant today.
- **Nothing was fixed in the product.** The sweep was green before and after; this batch changed only
  what the harness is able to notice.

## 6bw. One of the two md_table debts was real (2026-08-02, v0.56.0, branch `fix/md-table-test-gaps`)

Both §5 items were reproduced before either was fixed. **One was real; the other never existed**, and
the second is the more useful finding.

### `md_table_ensure`'s cache key — real, and the fix moves a guarantee out of the call sites

`md_table_budget` and `md_table_max_rows` are runtime variables so a test can drive
`md_table_bounds` into the oversize path on a 9 KB fixture instead of a >1 MB one. They were inputs
to the scan and **not part of the cache key**, so a lowered budget read back an entry measured at the
production one — same revision, same containing range, wrong bounds. Measured by deleting one
`doc.md_table = {}`: `md_table_ensure` returned **`oversize=false, start=0, window=9313`** where the
lowered budget's answer is a bounded ~4.9 KB window.

**`mdtabletest` was already defending against this, by hand, in seven places.** Every budget change
was paired with a manual cache clear. That worked, and it could not scale — the guarantee lived in
seven copies at the call sites rather than in the cache, so the first case that forgot one would
assert against stale numbers and pass. `Md_Para_Cache` keyed on its own budget from the start
(`md_para_run`); this is the same fix one cache later, which is where §5 found it.

Four of the seven clears are now gone — the ones that existed only for staleness. **Three stay and
are not redundant**: they force a *cold re-measure from a different entry offset*, which is the
entry-independence property, and the budget is identical across those calls so the key cannot help.
Sabotaged by dropping the key check: `mdtabletest` fails in **three** places, one per removed clear.

### `md_table_bounds`' "coverage gap" — the claim was false, and the instrument was the reason

§5 said deleting `if r - p > md_table_budget` left `mdtabletest` at exit 0, *verified by a reviewer*.
It does not: it fails on the assertion *"bounds() trips oversize with a bounded window"*, which
`git log -S` dates to **2026-07-25**, six days before the entry claimed the coverage was missing.

**The entry is an artefact of the bug §6bv fixed the day before.** On 2026-08-01 `mdtabletest` ended
with `fmt.println("mdtabletest: FAILURES" …)` and `return true`. Checked out that commit in a
worktree, deleted the same guard, built and ran it: **the assertion fired and printed FAIL, and the
process exited 0.** A reviewer who sabotaged and read the exit code saw exactly what the entry
records, and drew the only conclusion that reading was consistent with.

So a broken instrument did not merely hide defects — **it manufactured one**, and the false item then
sat in the debt register for two days with "verified" attached to it, which is the thing that makes
it expensive rather than merely wrong. §5 now carries the generalisation: **any "not covered,
confirmed by sabotage" conclusion reached before 2026-08-02 was reached with an instrument that could
not read.** Re-verify before scheduling work off one.

**What this says about the method, and it is not "sabotage is unreliable":** sabotage is still the
only way to know a test can fail. The lesson is narrower and sharper — **read the mode's output, not
just its exit code**, which is what §7 has always said about the falsifiers and what this batch had
to learn about everything else. The assertion was printing `FAIL` the whole time. Nobody looked.

### What this batch did not do

Nothing in the product changed. `md_table_budget` is constant in the shipped exe, so the stale-key
read was unreachable outside the harness — this is a **test-integrity** fix, and the sweep was green
before and after. It is the second batch in a row aimed at whether verification works rather than at
what Newtpad does, and that is now finished; the next batch is product work.

## 6bx. Four small features (2026-08-02, v0.57.0, branch `feat/small-features-batch`)

The first user-visible batch since v0.54.0 — two before it were both aimed at the harness. Four items
from `requested-features.md`, chosen for being cheap and unblocked: **§8's line-number gutter**, **§8's
100-column wrap cap**, **§15's three empty-tab hints**, and **HTML in Format Document**.

Reading the spec and the code first changed the batch's shape three times, which is the argument for
doing that before scoping rather than after.

### The gutter was mostly already there, and the code said so

`GUTTER_W` has existed for the filter view and is already single-sourced through `col_x`, `col_at_x`
and `doc_view_cols`. `doc.odin`'s own comment predicted this batch: *"Latent only because the gutter is
filter-view-only today; it goes live the moment the gutter generalizes to normal editing."* So the work
was a setting, a width rule, and a draw — not a geometry change.

**Width: 44px minimum, growing past four digits.** §8 says "44px right-aligned + 12px gap"; §14 opens
10 GB logs, where a hundred-million-line file needs nine digits. Wyatt's call: honour the spec at normal
sizes, widen only when the digits demand it. Sized from `doc_line_count` and **not** from the largest
number on screen — a width that tracked the viewport would change while scrolling, and since `col_x`
adds it, the whole text column would slide under the caret as the wheel turned.

**One `doc_line_no_at` call per screen, not per row.** Copied from `table_abs_rows`, and for its
measured reason rather than for symmetry: that procedure's comment puts the call at 153.3 µs in a debug
build, so a per-row producer would spend 6.1 ms of a 40-row repaint re-counting the same bytes.

Three things the draw had to get right that the queue entry did not mention:

- **It draws OUTSIDE the `if n > 0` block.** A blank line produces no bytes and skips that block
  entirely — a gutter inside it would silently skip every empty line. The filter view's own gutter *is*
  inside it and has always had this gap, invisible only because a filtered row matched something.
- **`.Doc`, explicitly.** `plat.text_draw` defaults to the **UI** font, but the right-alignment is
  computed from `char_w`, the *document's* cell width. Drawing digits in the UI face right-aligns them
  against a measure they are not drawn in, and they creep as soon as the two families differ — which is
  the default (Cascadia Mono UI, Consolas doc). **The existing filter gutter had this bug**; fixed in
  passing.
- **A wrapped line is numbered once**, on its first visual row, or a wrapped paragraph reads as N lines.

### The seam is what got tested

`GUTTER_W` is read by both `col_x` (what is **drawn**) and `col_at_x` (what is **clicked**), which is
precisely the hazard CLAUDE.md's one-layout rule exists for — §6j's sixteen bugs were all a correct
function fed the wrong input or read in the wrong space. `gutterseamtest` therefore compares the draw's
column geometry against the hit-test's over 400 columns with a gutter present, rather than checking that
a width formula returns a number. It also pins scroll-invariance, the digit growth, and the wrap cap.

**Sabotaged three ways in one build.** Dropping `GUTTER_W` from `col_at_x` fails **all 400 columns** —
the "every click lands a fixed offset right of the glyph" bug. Removing the cap and flattening the digit
growth each fail their own assertions.

### The two call sites that must agree

`doc_update_gutter` is called from the main loop **and** from `render_frame`'s resize repaint, and
`doc_view_cols`'s comment records the bug where those two disagreed: one subtracted `GUTTER_W` and the
other did not, so a resize wrapped to a different width than the frame before it. The new flag defaults
to `false`, so passing it at one site and not the other would be that bug again **in a form the compiler
cannot catch**. Both sites pass it; the comment at each says why.

The wrap cap lives inside `doc_view_cols` for the same reason — a rule applied at one call site and not
the other is that bug — and is gated on `wrapping`, because in an unwrapped document `view_cols` is the
usable width that horizontal scrolling reads, and clamping it to 100 would tell h-scroll the window is
narrower than it is.

### `themetest` caught the hints, and was right to

§15 specifies `text_dim` for the three hints. `Text_Dim` is 2.9:1, the theme file marks it **DISABLED
ONLY**, and `themetest` enforces zero uses in `main.odin`. It failed the build.

**The spec contradicts itself here and §18 wins.** The exemption WCAG grants is for controls that are
dim *because they are disabled*; `table.odin`'s em-dash was **reverted** out of that allowlist in batch
18 on the grounds that live information is not chrome. These hints are instructions meant to be read, so
they are the same shape. They draw in `Text_Muted`, which clears AA and is where the dash went.
**Recorded rather than silently diverged, and Wyatt's to overrule.**

### HTML: the caveat was the whole job

`requested-features.md` called HTML "cheap and NOT blocked ... with the caveat that its whitespace
significance is broader". The caveat is the feature. `xml_format`'s existing rule — any element with
text of its own goes out byte for byte — already protects `<p>Hello <b>x</b>!</p>`. It does **not**
protect element-only content made of inline elements:

    <div><span>a</span><span>b</span></div>

The div has no text of its own, so `xml_format` lays it out, and the newline between the spans collapses
to a rendered **space**: "ab" becomes "a b". Silently changing what a document says is exactly why a
JavaScript formatter was refused outright, so shipping the plain reuse would have contradicted the
standard the JS entry set.

`html_format` adds one rule — lay an element out only when every element directly inside it is
block-level — sharing `xml_format`'s tokeniser through one `html` flag rather than forking it. Self-
closing inline children (`<br/>`, `<img/>`) need their own case; they never reach the `.Open` branch.

**The inline table IS the "hardcoded list of text-ish element names" `xml_format`'s header rejects, and
that is not a reversal.** That rejection is about XML, where the elements whose whitespace matters have
names nobody can enumerate, so a list guesses wrong on every vocabulary but one. HTML is that one
vocabulary. The list is wrong for XML for precisely the reason it is right here.

HTML is **extension-only**. `<` cannot distinguish it from XML, and guessing toward `.Xml` is the safe
direction. A test asserts `xml_format` is unchanged by the new predicate.

### What this batch did not do, and one thing it found

- **The §15 drop ring is not built, and it is not small.** Newtpad uses `DragAcceptFiles` +
  `WM_DROPFILES`, which delivers the drop and gives **no drag-over notification at all** — there is no
  event to draw a ring from. It needs OLE `IDropTarget`: `OleInitialize`, `RegisterDragDrop`, and a
  hand-rolled COM vtable in the platform layer, changing how dropped files arrive. Deferred to its own
  batch with Wyatt's agreement, not overlooked.
- **`caret_blink` and `current_line` (v0.42.0) have no UI whatsoever** — no settings row, no menu item,
  no command — so they are settable only by hand-editing `settings.txt`. Found while looking for the
  precedent to copy. **A default-off option nobody can turn on has not shipped**, so the gutter got a
  settings row and `Ctrl+Shift+L` instead of copying it. The other two are now owed work in
  `requested-features.md` §8.
- **`SETTINGS_ROWS` must be appended to, never inserted into** — `settings_draw`'s value switch is
  index-based against that array, so an insert shifts every later row's value onto the wrong label. The
  array says so; worth knowing before the next row.
- §8's **wrap indent** is now the last item owed from that section.

## 6by. The settings arrows never worked (2026-08-02, v0.58.0, branch `fix/settings-row-keys`)

> *"i can't change the line number setting"* … *"it's not responding to the left/right arrow on the
> settings menu at all"* … *"it just stays off"* (Wyatt, on v0.57.0)

Reported against the row added an hour earlier, and **the row was not the bug.** Every boolean row on
the settings page had ignored Left/Right since the page was written; the new one is merely what made
someone try.

### The root cause, and why the first look missed it

Left and Right *are* bound in the `.Settings` context (`.Right → Settings_Inc`, `.Left →
Settings_Dec`), and both reach `settings_toggle_row(rc, row, ±1)`. Every boolean row was written
`if dir == 0 {x = !x}` — **Enter only** — so an arrow key arrived, matched the case, and did nothing.
`features.md` has always advertised both: *"`Enter` activates · `←`/`→` step a value"*.

Five rows were affected: Restore session, Word wrap, Table default view, Remember last view, and Line
numbers. A two-valued setting lands on the other value whichever way it is stepped, so `dir` carries
no information here and is ignored rather than being turned into an Off-is-left rule nothing else in
the page follows.

**The first diagnostic pass got it wrong in an instructive way.** It drove every row with Enter and
*fell back* to Right only when Enter did nothing — and reported all rows OK, including the one being
reported as broken. A fallback collapses two assertions into one and passes a row that answers Enter
and ignores the arrows, which is the exact defect. The check now tests the two affordances
**separately**, and that is what the report was really about: Wyatt was pressing arrows, and the first
version of the test agreed with the bug.

### It found a second dead row nobody had reported

**"Interface font" answered nothing at all — not Enter, not the arrows — on a fresh Settings page.**
`font_choices` is built by `font_choices_refresh`, which ran only when the **Font page** opened.
`fontpage.odin` fills it lazily (`if len(font_choices) == 0 {font_choices_refresh()}`); the Settings
page's case 9 was guarded on `len(font_choices) > 0` with no refresh, so opening Settings without ever
visiting Font left it cycling an empty slice. The guard read as "no fonts installed" when it meant
"nobody has looked yet". Fixed with the same lazy call `fontpage.odin` already had.

Two rows out of eleven were dead in different ways, and **neither was covered by anything** —
`settingstest` checked the save/load round trip and never once pressed a key at the page.

### What was owed and is now paid

`settingstest` drives the real `settings_toggle_row` over **every** row and asserts Enter and
Left/Right independently. Two rows legitimately *reset* rather than cycle (Zoom, Tab width), so Enter
is a correct no-op when the value is already the default — the fixture moves both off it first rather
than failing them for behaving correctly, which the first version did.

Sabotaged both ways in one build: restoring `if dir == 0` on Line numbers and deleting the lazy
refresh fails rows 10 and 09 respectively, each naming itself.

### The lesson, which is not "test the new row"

A row that draws a label and a value but answers no key **looks identical to a working one in a
screenshot**, and this environment cannot press a key at it — so the only thing that could ever have
caught either row is a check that drives the dispatch. The generalisable form: *when a table drives
behaviour by index, test every index, not the one just added.* Both defects here predate the batch
that got blamed for them.

## 6bz. Markdown marks draw dimmer — and "concealment" is not what §9 asks for (2026-08-02, v0.60.0, branch `feat/md-mark-dimming`)

Wyatt picked "concealment" off the feature list, and reading the spec before scoping it turned up
that **the spec does not ask for concealment at all.**

### The word was doing two jobs

`requested-features.md` §9 carried *"Concealment — hide `#`/`**` on non-caret lines, Obsidian-style.
**Wyatt chose this**"*, and §5's debt register treated it as spec'd work. **`docs/ui-spec` contains no
occurrence of the word.** What §9.2's support table actually says, per pane:

| # | Feature | Editor pane | Preview pane |
|---|---|---|---|
| 1 | ATX headings | `md_heading`, bold, **marks dimmed** | size scale §9.3 |
| 2 | bold / italic | `md_bold` weight, `md_italic` slant | real faces, **marks hidden** |

**"Marks hidden" is the PREVIEW column.** The editor column says *dimmed*. Hiding marks in the editor
is an Obsidian-style feature on top of the spec, and it is the expensive one — it breaks the identity
between the drawn column and the byte column, which is the seam §6j records sixteen bugs against, so
caret placement, selection rects, find highlights, link underlines, click hit-testing, h-scroll extent,
wrap width and Home/End all have to learn about hidden runs, and a line's geometry becomes
caret-dependent, which nothing in the editor currently is.

**Neither was built.** `# Heading` was emitted as ONE `.Keyword` token over the whole line and
`**bold**` as one over the whole span, so the marks drew in the *heading's own colour* — the loudest
thing on the line, which is the opposite of the spec. Presented to Wyatt as a fork; he took the
dimming.

### The fix is a lexer change and nothing else

Each construct now emits mark tokens around its content: `#` run as `.Punct` + text as `.Keyword`;
`**` / `__` as `.Punct` + text as `.Keyword` + `.Punct`; the same for one-byte italic delimiters.
**`Syn_Punct` needed no new theme role** — it is #888176 at 4.2:1 and is documented as "braces, pipes,
commas", and a markdown mark *is* punctuation. No theme-file format change, and `TOKEN_KIND_ROLE` is a
total enumerated array so the mapping is compile-enforced.

**Zero geometry change.** Same bytes, same columns, same caret arithmetic — which is the entire reason
this was worth doing first, and the entire reason it is not concealment.

Deliberately **not** included: inline-code backticks and `~~strikethrough~~`. §9.2 names marks only for
rows 1 and 2, and extending it further is a judgment call rather than the spec's, so it is left for
Wyatt to ask for rather than smuggled in.

### Tested at both layers, sabotaged at both

The token shape is unit-tested (`lex_markdown_test.odin`, five existing tests updated because they
encoded the one-token shape, plus a new marks-only case for a bare `###`). The **colour** claim is
tested in `highlighttest` through `highlight_row_spans` — the procedure the draw actually calls —
rather than by re-reading `TOKEN_KIND_ROLE`, so it cannot pass by agreeing with a mapping the draw
does not use.

Sabotaged by restoring the single heading token: `highlighttest` fails the heading case and 2 unit
tests fail with it.

### What is still owed

Concealment proper is **not** cancelled — it is now correctly described as an extra-spec feature with
a real cost, waiting on Wyatt having seen the dimming. If he still wants it, it needs its own spec
enumerating the seam decisions before any code.

## 6ca. Three settings rows, and two features that were mis-sized (2026-08-02, v0.61.0, branch `feat/smalls-batch`)

A four-item "smalls" batch. **Three shipped; two of the four turned out not to be small**, and the
evidence for that is the useful part of this entry.

### What shipped

- **Settings rows for `caret_blink` and `current_line`.** Both shipped in v0.42.0 with **no UI at all**
  — no row, no menu item, no command — so they were settable only by hand-editing `settings.txt`. A
  default-off option nobody can turn on has not really shipped. Found while looking for the pattern to
  copy for the gutter row (§6bx); closed now.
- **A Preview font setting (§9.3).** Cycles every installed `BODY_FAMILIES` face, then **the editor's
  own family last**, which §9.3 asks for in as many words — "for people who want the preview to match
  the source". The platform layer had already anticipated it: `find_family`'s comment cites that line
  and already allows a mono family into the `.Body` chain while forbidding the reverse (proportional
  glyphs on the editor's cell grid). `Text.body_pref` carries the preference so `text_load_faces`
  stays the single door every `Text` goes through.
  Applied at **startup as well as from the row** — `text_init` runs before `settings_load`, so the
  saved preference had never been seen, the same gap the `tab_width` comment beside it records.
  No preview cache invalidation is needed: the layout cache keys on `plat.text_face_gen`, which
  `text_load_family` bumps, so every advance measured against the old face misses by construction.

### Wrap indent is not small, and this list said it was

§8's *"a wrapped line continues at the original indent + 2 columns"* reads like a draw offset. It is
not. `wrap_row_end` takes a uniform `cols` and has **7 call sites**; a hanging indent means
continuation rows have **fewer usable columns**, so the wrap decision stops being
per-row-independent — and the draw origin, the caret x, `col_at_x`'s hit-test and the selection rects
all need the per-row indent too. That is the drawn-column-vs-byte-column seam §6j records sixteen bugs
against, milder than concealment but the same shape. **Pulled from the batch rather than half-built**,
and `requested-features.md` now says so where it used to say "small".

### Zebra rows: the finding is why it is not a one-liner

A zebra band needs the row's **parity within its table block**. The preview lays out and caches **one
row per `Md_Layout` entry**, keyed on that row's own line — so parity cannot be baked into the entry:
inserting a row at the top of a table flips every following row's parity while those entries stay
valid, and the table kinds are not in `md_layout_extern_dep`. **Parity belongs to the draw WALK, not
to the block.** The fix is a running counter in the walk, reset when the block changes
(`md_table_ensure`'s `.start` identifies it), and it has to compose with the partial-admit path.
Deferred with that written down rather than discovered later.

### The sabotage found a coverage gap the every-row check could not

`settingstest`'s "every row answers Enter and the arrows" (§6by) covers the two new boolean rows for
free — which is the argument for testing every index rather than the one just added. It does **not**
cover the Preview font row's *choice list*: removing the editor's family from
`preview_font_choices` left **every settings assertion green**, because the row still cycles the
serifs perfectly well without it. §9.3's requirement is about what is offered, not about the row
responding, so it needed its own assertion — now three: the list has more than one entry, the last
entry is the editor's mono family, and every other entry is a real `BODY_FAMILIES` face. Re-sabotaged
after adding them: it fails naming `"Segoe UI"` as the last choice.

## 6cb. The preview is selectable and copyable (2026-08-02, v0.62.0, branch `feat/preview-selection`)

UI spec §9.4: *"Preview is selectable and copyable. Read-only does not mean inert."* A silent
omission — never a recorded deferral — and the last big §9 item that was not a judgment call.

### The model, and why it is not a byte offset

An endpoint is **`Md_Pos{block, span, off}`**: the block's start byte, the index of one of the block's
SHAPE spans, and a byte offset inside that span's text. That triple is exactly what
`plat.Shaped_Glyph` already records for every glyph the shaper places, so the hit-test reads the glyph
the draw emitted rather than re-deriving a position from advances.

**Not a source byte offset**, deliberately: the rendered text is not the source (`# Heading` renders as
`Heading`), so a source offset cannot name a position in what the reader is looking at — which is the
thing being selected. Keying on the block's start byte also means an edit that moves a block moves its
selection with it, exactly as it moves the scroll anchor, rather than needing its own repair.

### Three producers that had to agree

The hit-test, the highlight and the copy are three answers to "what is selected", and all three read
`lay.sh.glyphs` / `lay.shape`. The hit-test and the highlight ride **`md_pass`** — the single walk the
draw, the links and the scroll already share — for the reason `md_preview_link_at`'s header gives: a
second walk is a second chance to place a block somewhere the draw did not.

The **copy** cannot use `md_pass`, because a selection reaches past the pane. It uses `md_walk`, the
same primitive underneath, from `md_runup_start` — which is what carries **fence state** forward. A
hand-rolled "classify each line from the first block" would not, so a selection starting inside a
fenced block would disagree with the screen about what the lines after it even are.

Highlights are **one quad per visual line**, not per glyph — §8's "Selection is a run of rects".

### Copy format: Wyatt asked for "like Obsidian"

Obsidian's reading view is HTML, so a **plain-text** copy out of it keeps list bullets, tab-separates
table cells (which is what makes a pasted table land in a spreadsheet's columns) and copies a link as
its label. That is what this produces. The list bullet needed explicit handling: it is drawn from
`cls.bullet` at an offset rather than being one of the shaped spans, so a copy that only walked spans
would have lost it and a bulleted list would paste as a run of fragments.

**Not done, and named rather than left to be discovered:** Obsidian also puts a **rich-text** flavour
on the clipboard, which is why pasting into Word keeps bold and headings. That is `CF_HTML` — a second
clipboard format and a second serializer.

`MD_COPY_MAX` (4 MB of source) bounds it and refuses loudly, the `JSON_FORMAT_MAX` / `TABLE_SORT_MAX`
idiom rather than a new one. The number is a starting point, not a measurement, and says so.

### Two behaviours changed, both worth Wyatt's eye

- **Ctrl+A in full Preview now selects the RENDERED text, not the document.** `selalltest` pinned the
  old meaning and failed — correctly. That assertion was right while the preview had no selection of
  its own; there was nothing else Ctrl+A could mean there. **The cost is real: Ctrl+A then Ctrl+C in
  Preview used to copy the markdown SOURCE and now copies the rendered text.** Ctrl+M out of Preview
  is how you copy the source. Flagged for the live pass.
- **One selection in the window at a time** (Wyatt's call). Taking a preview selection clears the
  editor's and an editor press clears the preview's, so Ctrl+C is never ambiguous about which of two
  highlights it meant.

**Double-click-to-select-a-word is NOT offered**, and that is a conflict rather than an omission: the
second press of a cluster is already Split's click-to-sync-scroll gesture. One input cannot mean two
things, and that gesture shipped first.

### What the sabotage caught that the tests did not

Dropping the tab between table cells failed immediately. **Dropping the START trim did not** — the
partial-selection assertions ("shorter than everything", "does not reach the next block") were both
still true when a mid-paragraph copy silently began at the span's start. The range is now pinned
exactly (`"irst "`), and re-sabotaging fails naming `"First "`.

### The trap this batch paid for

Inserting a declaration immediately before an existing one **steals its `@(private = "file")`
attribute**, and the failure surfaces at a distant call site as "Undeclared name" in a different file —
`Md_Pos` became file-private and `Md_Walk_Block` silently lost its marker. Check what an insertion
point is attached to before inserting above it.

## 6cc. Wrap indent, the last §8 item (2026-08-02, v0.63.0, branch `feat/wrap-indent`)

§8: *"a wrapped line continues at the original indent + 2 columns, so wrapped prose stays visually
distinct from a new line."* Pulled from the smalls batch (§6ca) once it turned out not to be small;
this is it done properly, and **§8 is now complete**.

### Why it was never a draw offset

A hanging indent makes a continuation row **narrower**, so the wrap decision stops being
per-row-independent: `wrap_row_end` took a uniform `cols` and had seven call sites, none of which knew
whether the row they were measuring was a first row or a continuation. Threading the LOGICAL line's
start through them is what makes the question answerable — and every one of those walkers already had
it in hand (`ls`, `pls`, `base.pt_line_start`), so it cost a parameter rather than a redesign. The
visible iterator gained `line_st` because its existing `fresh` flag says whether the NEXT row starts a
line, which is one row too late.

### One producer, because this is the §6j seam

`row_indent_cells(doc, t, row_start, cols)` answers from a row start alone, and **the draw, the caret
and the click hit-test all call it**. A continuation row broken at one width and painted at another,
or painted at one origin and clicked in another, is exactly the drawn-column-vs-byte-column shape that
§6j records sixteen bugs against — so the offset exists in one place and is added by the draw and
subtracted by the hit-test.

### The guard rail §8 does not give

A 90-column indent at a 100-column measure leaves eight usable columns, which is worse than no indent.
`WRAP_INDENT_MAX_FRAC` clamps the hang to **a quarter of the measure**, so a continuation row always
keeps three quarters of the width. **Chosen, not measured**, and the constant says so.

### A comment that the feature made false

`wrap_row_end`'s tab-stop note justified its continuation-row deviation with *"leading indentation
lives on the first visual row, where the origin is right"*. This makes that untrue — a continuation
row now starts at a non-zero x. The reason was deleted rather than left standing as a claim the code
no longer supports; the convention itself is unchanged.

### Tested at the seam, sabotaged two ways

`wrapindenttest` drives **`doc_pos_at`, the real hit-test**, rather than re-deriving a formula that
would agree with itself: a click at a continuation row's text start must be that row's first byte, and
columns 1/3/7 must be +1/+3/+7 so the test is not satisfied by everything collapsing to the row start.

- Dropping the indent from the hit-test fails all four click assertions, each landing **exactly 10
  characters** (the hang) too far in.
- Dropping it from the wrap decision fails the width assertion: a continuation row plus its hang no
  longer fits the measure (39 + 10 > 40), which is text overrunning the right edge.

**Every wrap-sensitive mode passed BEFORE the test existed** — `wraptest`, `wraplongtest`, `vnavtest`,
`rowtest`, `splittest`, `tabstoptest` — because none of them asserts anything about the indent. Green
neighbours are not coverage.

## 6cd. Zebra rows in the preview's tables (2026-08-02, v0.64.0, branch `feat/preview-zebra`)

§9.2 item 6 asks the preview for *"real table, md_rule borders, zebra"*. The borders shipped in batch
17; the zebra did not, and §6ca is where the reason it is not a one-liner was worked out.

### Parity belongs to the walk, not to the cached block

The preview lays out and caches **one row per `Md_Layout` entry**, keyed on that row's own line. So a
row's stripe cannot be baked into its entry: **inserting a row at the top of a table flips every
following row's parity** while those entries stay valid, and the table kinds are not in
`md_layout_extern_dep`. Parity is a property of position within the table, which only the walk knows.

### And the walk alone is not enough either

`md_placer` begins at the **anchor**, so rows above the viewport are never visited. Counting parity
from the first *visible* row would make the stripes flip as the table scrolled — the exact defect this
feature would be reported for. So the first visible row's index is counted from the **table's own
start** (`md_table_row_index`, one bounded newline scan over the cache's window, once per table per
frame) and every row after it increments.

`Table_Zebra` already existed for §10's grid, so no new theme role and no `.theme` format change.

### Layering, and one bound

The band goes **under the selection**, which goes under everything else: at 1.05:1 against `Bg_Base` it
would otherwise wash out a highlight sitting on it. It uses **`ad.h`**, not `lay.h` — a row whose
second wrapped line the pane refused must not have its band painted below the glyphs that were
admitted, the same bound the fence body's background and the quote bar already take.

Header and separator never stripe, and data rows alternate **starting with the second**, so the first
data row reads against the page and the band is what separates it from the next.

### The sabotage that mattered was the one the first test missed

Two rounds, and the second is the point:

- Removing the band is caught by a **differential pixel test** on a real offscreen render — an 8-row
  table paints 9,216 `Table_Zebra` pixels and a **one-row** table paints **0**, so "found some
  zebra-coloured pixels" cannot pass by accident.
- **Counting parity from the first visible row instead of the table's start was NOT caught**, because
  the test rendered at anchor 0, where those two are the same number. The scroll-invariance property —
  the entire reason for the design — was untested by a test written to check it.

Fixed by rendering **anchored at a striped row** and sampling the top of the pane: correct code stripes
it (12 px), the sabotage leaves it bare (0 px). A property about scrolling needs a test that scrolls.

## 6ce. Four things the wrap indent moved and did not take with it (2026-08-02, v0.65.0, branch `fix/wrap-indent-misses`)

§6cc added the hanging indent to the **text draw** and the **caret** and called the seam covered. It
was not. Four other producers position content per row, and every one of them was still drawing at the
old origin — so on a continuation row the glyphs moved right and these stayed at the margin.

Found by asking the question the batch should have asked itself: **grep every `col_x` call site**, not
just the ones the feature's own test touched.

| Site | What was wrong |
|---|---|
| `doc.odin` — the **second `text_draw` branch** | a row with **no** syntax/link/rule spans takes the other path, so **plain prose** drew at the wrong origin while highlighted text drew at the right one. In the very procedure §6cc edited. |
| `doc_selection_rects` | the highlight sat to the left of the text it was highlighting |
| `find_match_rects` | same, for find hits |
| `links_layout` / `links_hit` / the underline quad | the underline **and** the clickable band both at the margin — the decoration and the hit-test agreed with each other and disagreed with the glyphs |

`Link_Hit` gained an `indent` field rather than the consumers recomputing it: `links_layout` is the
only one of the three that walks rows, so it is the only one that knows a row's start. The underline
adds it and `links_hit` subtracts it, which is what keeps what is underlined and what is clickable the
same pixels.

**`block.odin`'s rects were checked and are correct as they stand** — `block_blocked_by_view` refuses a
column rectangle under wrap, so those rows never have an indent. The current-line tint spans the full
width and bookmark marks sit left of `col_x(char_w, 0)`; neither needs it.

### The lesson is about the test, not the code

§6cc's test drove `doc_pos_at` and was genuinely good — it caught two real sabotages. It just never
asked whether anything **other than the caret and the glyphs** knew about the indent. **A seam test
that covers one pair of producers is not a seam test for the feature**, and "I added the offset where
I was already editing" is exactly how the other four got missed.

Two fixture bugs while writing the new assertions, both worth keeping:

- `"gamma"` sits inside the first 39 cells, so searching for it tested nothing about the indent.
- `"zeta"` begins at byte 39, which is **both** row 0's break offset and row 1's start, and
  `find_match_rects` attributes a match at that exact boundary to the **earlier** row. Pre-existing and
  unrelated to the indent, but it made a correct implementation look broken.

And the assertion that had to be tightened: `x >= margin + indent` passes without the indent whenever
the match is far enough along the row. Pinned to the match's own column plus the hang; sabotage then
fails it.

## 6cf. Basic emoji already worked, and the entry saying otherwise was wrong (2026-08-02, v0.66.0, branch `feat/emoji-basic`)

Wyatt asked for complex-script shaping — *"it should be able to handle any language"* — and, once the
architectural conflict was put to him, deferred it: *"spec this tomorrow, skip it for now."* He also
scoped emoji: *"don't put color emoji only the basic ones supported"*, and chose **monochrome glyphs
with correct width**.

### The emoji work turned out to be a measurement, not a change

`requested-features.md` §4 said *"the caret/hit-test/selection/find rects assume a monospace column, so
they misalign on CJK and emoji"*. **They do not**, and `emojitest` is the evidence:

- U+1F600, U+1F44D, U+1F525 and U+2764 all resolve to real inked glyphs through **`seguisym.ttf`** —
  the fallback chain has no emoji font and does not need one for these. They render monochrome, which
  is exactly what was asked for.
- Each occupies **2 cells**, an ASCII letter still occupies 1, and `"A😀B"` measures 4.
- `text_bytes_for_cells` puts cell 3 at byte 5 — past the whole 4-byte emoji, so the caret lands on the
  far side of it rather than inside the surrogate pair.

**The reason there is no misalignment is structural**: the draw advances by `cells * cell_w`
(`text_walk_glyphs`) using the *same* `text_cell_width_at` the caret, the selection and the hit-test
read. One origin, no second arithmetic. §4 has been corrected rather than left to send someone at a
problem that does not exist — the second stale entry caught today (§6bw was the first).

### An assertion I wrote and then deleted

The obvious-looking check — "no glyph paints wider than its reserved cells" — **fails on plain ASCII**:
`A` at 24px rasterizes to a 15px bitmap against a 13px advance, because side bearings and the
rasterizer's antialiasing padding both widen the ink box. A glyph's bitmap exceeding its advance is
ordinary typography, not overflow. The comment in `emojitest` says so, so it is not "fixed" back in.

Sabotaged by disabling the wide classification (`adv_em > 1.5 * char_em`): four assertions fail,
including the cell↔byte round trip landing at byte 6 instead of 5.

### What the shaping spec has to answer tomorrow

Recorded in §4 in full, but the short version: **CJK, Latin and monochrome emoji already work.** Arabic
contextual forms, RTL and Indic reordering **cannot** work on a fixed cell grid, and the grid is a
locked decision (CLAUDE.md; `ui-spec` §9.1's *"the editor pane keeps the grid untouched"*). Bidi also
makes a logically contiguous selection visually discontiguous and makes column editing meaningless in
an RTL run. **The preview is the cheap half and is not blocked** — it already has a grid-free
proportional shaper whose own header names `IDWriteTextAnalyzer` as the missing piece.

## 6cg. The full-repo audit (2026-08-04, v0.67.0, branch `chore/audit-2026-08-04`)

Wyatt asked for a whole-tree bug / efficiency / quality pass, an inventory of everything unbuilt, and
market research. Six read-only subsystem audits ran in parallel — buffer, doc/session, find/lex,
markdown/table, platform, UI shell — plus a feature inventory and a market pass. **77 findings: 8
critical, 22 high, 23 medium, 24 low.** Full reports are in `docs/audits/2026-08-04/`;
`reported-bugs.md` carries the triage index.

**The most useful single fact is a negative one.** The headless sweep was green before the audit and
green after — 95 modes, zero `FAIL` — and `odin test src/base` is 230/230. Every one of the 77
findings is in territory no test observes. That is *why* they survived, and it is the argument for
the rule that each fix needs its own failing test before anyone believes it. A green sweep here
measures the tests, not the code.

**Five landed:**

- **`Ctrl+C` crashed the process.** `win.utf8_to_wstring` routes through `utf8_to_utf16_alloc`, which
  passes `MB_ERR_INVALID_CHARS` — so it returns nil on *any* invalid UTF-8 byte, and
  `clipboard.odin:14` dereferenced that nil on the next line. Reachable in ordinary use: encoding
  detection sniffs only the head of the file, so a document whose first window is clean UTF-8 but
  which carries a stray high byte further down is held as `.UTF8` with the raw bytes intact.
- **`Cut` deleted the selection even when the clipboard write failed** — the text then existed in
  neither place. `clipboard_set_text` was `void` and silent on all four of its failure paths;
  it returns `ok` now, and two leaked `HGLOBAL`s went with it (abandoned on a failed `GlobalLock`,
  and on a `SetClipboardData` whose result was never checked, so ownership was assumed to transfer
  when it had not).
- **A middle-click in the document body latched `mouse_middle_pressed` forever.** All five clears
  were region-conditional and none covered the document body. `main.odin:433` counts the flag as
  input, so `last_input` refreshed every frame for the rest of the session: **the 2 s debounced
  session autosave never ran again**, the caret stopped blinking, the app never idled, and the next
  `Ctrl+P` was born already "clicked" at the stale coordinate. One line, at the same point the right
  button is cleared — whose comment had already worked out the reasoning.
- **Whole-word search accepted `cat` inside `cats` at every 256 KB block edge.** The block overlap
  was `len(q)-1`: enough for the last candidate in a block to be *found*, one byte short of what
  whole-word needs to *judge* it, so `after` defaulted to 0 and read as a word boundary. The existing
  whole-word fixture is 39 bytes, where the first block is also the last and `after == 0` genuinely
  means end-of-file — which is exactly why it passed.
- **A find match spanning two visual rows was highlighted on the first row only.**
  `find_match_rects` emitted one rect per match and advanced; `doc_selection_rects` walks the
  identical iterator with a range test and drew the same bytes correctly, so the two disagreed on
  screen for the same match. Now the range rule, and the initial skip no longer drops matches that
  *start* above the viewport and run into it.

### What this batch got wrong

**None of the five has a failing test.** They were verified by reading, by a 64-mode regression
sweep that stayed green, and by a clean build — which is the standard this project has explicitly
recorded as insufficient ("the glyph atlas grew only in the commit message"). They are landed
because three of them are crashes or data loss in a daily driver and the fixes are small and local,
not because they are proven. **The sabotage cases are owed and should lead the next batch.**

The second thing: the sweep script wrote here reported "PROBLEMS 64" on a completely clean run,
because `Start-Process -PassThru` left `ExitCode` null and `$null -ne 0`. The `FAIL`-line grep was
the signal that actually worked, which is the same lesson §6bv already recorded from the other
direction — read the output, not the integer.

### Three items are worse than already recorded

1. **`base`'s own scanners drop `pt_read`'s return and never check `pt.fault`**
   (`piecetable.odin:341,440,508`). §6af/§6ba record this shape as swept and confirmed *for
   `doc.odin`* — **the sweep never reached `base`.** On a faulting mapped read `safe_copy` zero-fills
   and still returns a full count, so `pt_line_start` walks back to offset 0 and
   `pt_content_end_cap` stops at the first NUL claiming `exact=true`.
2. **`html_format` refuses every real HTML page** — void elements (`<meta>`, `<br>`, `<img>`) parse
   as unclosed — while `features.md` documents HTML reformat as working.
3. **The `\\?\` long-path debt has regrown** into `keymap.odin`, `rules.odin` and `perf.odin`. §5
   still says only `diag.odin`'s append handle remains.

### Docs corrected, and one left for Wyatt

`features.md` carried three stale limits, all the same shape — a feature shipped, got its own new
section, and the old limit line elsewhere went untouched: the exe size (1.21 → 1.38 MB), "the
preview cannot be selected or copied" (contradicted two sections earlier in the same file since
v0.62.0), and the CJK/emoji misalignment claim (measured false at v0.66.0, corrected in
`requested-features.md` §4 but not here). §7's binary sizes were 33 minor versions stale.

**Left uncorrected deliberately: CLAUDE.md says `\\?\` long paths are "unimplemented — there is not
one `\\?\` in the tree".** They are implemented (`platform/path.odin`, `wide_path`, used throughout
`file.odin`). That file is Wyatt's, so it is flagged rather than edited. `requested-features.md` is
also **missing its `## 2` heading**, so ~100 lines of UI-spec debt currently read as though they sit
under "asked for directly by Wyatt".

### The inventory and the market pass

`docs/audits/2026-08-04/07-feature-inventory.md` groups every unbuilt item A–H (9 asked-for, 27
ui-spec, 32 engineering debt, 12 ship-readiness, 10 deferred, 13 decided-against, 6 fell-through-
the-cracks, 8 already-built-docs-stale). Group H is the one to read first: **rebindable keys are
fully built and shipped** while `requested-features.md` §3 still lists them as a V1 gap, and
`WaitMessage` is implemented while the queue still carries it as owed — refuted 2026-07-25 and
re-copied back in on 2026-07-30.

`08-market-research.md` recommends **$39 launch → $49, perpetual with a 12-month update window**, and
argues the wedge is *not* large files (EmEditor Free and klogg give that away at $0) but the
**"second window"** for the sysadmin who has an IDE open and needs somewhere else for logs, CSVs and
configs. It contradicts the existing corpus in four places, most usefully: the handmade/small-exe
story is the entire *distribution* ticket and buys **zero** price tolerance.

## 6ch. Menu finish, batch 1 (2026-08-04, v0.68.0, branch `feat/menu-finish`)

First batch of the UI rework that §6aa fork 1 now gates V1 on. Deliberately the *finish* half of
`ui-spec` §6 plus the one state bug the menus share with the palette — **not** the `renderer`/`ui`
extraction. Scoped from [ui-spec-gaps/2026-08-04-menus.md](../docs/ui-spec-gaps/2026-08-04-menus.md)
and [-palette.md](../docs/ui-spec-gaps/2026-08-04-palette.md), which enumerate §6 and §7 line by line
(14 and 13 requirements).

**Landed, each sabotage-verified against a printed `FAIL` line rather than an exit code:**

- **The text operations have menu rows.** Sort Lines, Sort Lines Descending, Remove Duplicate Lines
  and Open Link Under Cursor were palette-only, against §7's *"every command in it is also in a menu
  — the palette is a faster route, never the only route"*, and **nothing in the product surfaced
  them**: someone who did not already know the names could not find them.
- **Their titles lost the parentheticals** (37–53 chars → 10–22), and the scope is stated *live*
  instead. `menu_item_label` appends `(Selection)` when there is one. `sortlinestest` was defending
  those parentheticals and was right to — the palette showed the title and nothing else, and there
  was no other route — so the assertion **moved rather than weakened**: it now reads what the user
  sees, in *both* states, which the old one could not. A static title saying "selection, or whole
  file" never told you which of the two you were about to get.
- **The panel has §6's geometry.** The width budget was `+8 character cells` for the gutter, the gap
  and both content edges while the draw hardcoded a 28px label origin and a 12px right inset — two
  procedures owning one measurement, landing close enough at the default font and drifting with any
  other. Both read named constants now, and the gutter comes from `menu_gutter`, one producer.
- **The check gutter is conditional and 26px**, per §6.1. File, Edit and Help had been paying an
  indent for a column nothing could draw into.
- **The row highlight is inset 5px a side** — §6 calls a highlight that runs edge to edge *"the
  single biggest reason the menus read as unfinished in the screenshots"*, and the filter dropdown's
  search row two lines above it had always inset itself while the item highlight never did.
- **Dropdowns open 2px below the bar**, and width measurement goes through `text_cells` rather than
  `len()` (a byte count is a cell count only for ASCII, and the filter's rows are arbitrary CSV
  values, so a wide CJK value budgeted half the width it drew).
- **The pointer can no longer move the palette's keyboard cursor.** `palette_hover` runs every frame
  off the *live* cursor and wrote `palette.selected`, so a pointer resting anywhere over the list
  overwrote the arrow keys before the next frame drew them — the keys read as inert and **Enter ran
  whatever the mouse was lying on.** Split into `selected` (keyboard, authoritative, what Enter
  reads) and `hover` (pointer, visual only). That split is also §6's *"two selection colours"*, so
  the palette now draws the accent fill for the keyboard cursor and `bg_hover` for the pointer.
- **The palette's top edge is 88**, per §7. `CHROME_TOP` is 70, so 88 clears it by 18; at the old 44
  the palette's top edge was **inside the menu bar and drew over it**. A bug wearing a preference's
  clothes.

### What this batch got wrong, and one thing the gap list got wrong

**`ui-spec-gaps` M5 ("no horizontal flip") was never a gap.** `menu_dropdown_rect` already ends
`x0 = min(ox, max(0, width - w))`, which clamps the panel inside the window. The gap list was built
by searching for the spec's vocabulary, and a correct implementation using different vocabulary read
as absent. **Grep for the behaviour, not the word.** Corrected in place rather than deleted, because
the failure mode is the durable part.

**Two assertions had to be checked for vacuity, and one nearly was.** `menutest`'s "every dropdown
fits its widest row" passed *unchanged* after the width formula was rewritten end to end, which is
the shape §6bv warns about — sabotaging `dropdown_w` to 0.6× failed it in all five menus, so it is
real. The new gutter assertion carries its own coverage guard (`3 menus with, 3 without`) precisely
so it cannot go vacuous if every menu ever grows a checkable row.

### Deliberately not done

- **The MENU half of the selection split.** `menu_hover_item` writes `menu.item`, which the keyboard
  also owns — the identical disease — but the menu's **click path resolves through the same field**,
  so re-routing it is a bigger change than the palette's. **Top of the next batch.**
- **The palette's 560px width.** The titles that made it unreachable are gone, but a row carries
  label + category + accelerator and nobody has measured the new worst case. A clipped palette is
  worse than a wide one.
- **§6.2's four-row cap assertion**, and the View menu's five-row customisation group with it. The
  assertion is the part that matters; without it this regresses a third time.
- **Live values for Zoom / Tab width.** The hook exists now and the text operations use it.
- **Motion (§6's 50ms opacity)**, with the reduce-motion setting it depends on. An animation with no
  way to disable it is a regression against a position that is already "ships with no screen-reader
  support".

### Still owed from the morning

The five fixes in §6cg — the `Ctrl+C` crash, the `Cut` data loss, the middle-click latch and the two
find defects — **still have no failing tests.** Wyatt chose this batch ahead of that debt. It has now
been carried across two batches and should not slip a third time.

## 6ci. The five fixes get their tests (2026-08-04, v0.69.0, branch `test/v0670-fix-coverage`)

§6cg shipped five fixes with no failing test and said so; §6ch carried the debt a second time. This
pays it. **All five now have a test that fails without the fix**, each sabotage-verified against a
printed `FAIL` line — and writing them found a sixth defect.

### The new defect the tests found

**A refused copy used to wipe the clipboard.** `clipboard_set_text` opened the clipboard and called
`EmptyClipboard()` *before* attempting the UTF-16 conversion, so a copy it could not perform had
already destroyed whatever the user had before discovering it had nothing to replace it with. And
"could not perform" is reachable in ordinary use — that is exactly what §6cg's nil-conversion fix is
about. Everything that can fail now happens before the clipboard is opened: convert, allocate, fill,
then Open/Empty/Set.

It was found the way a user would find it: the new test wiped a sentinel a later case in the same
mode depended on, and the sabotage run shows the damage as `Ctrl+V landed in the query` failing two
assertions downstream of the wipe.

### The whole-word fixture took four attempts, and the first three passed

Worth reading before sizing a fixture in `find.odin`'s scan, because each wrong version *passed*:

1. **The offset must be exactly `SEARCH_FIRST_PAINT - 1`.** The defect needs `k + len(q) < got` to be
   precisely false, so the match must start where `k + len(q) == got`. One byte either side and the
   byte after the match *is* read, the guard holds, and the case is vacuous. The first version used
   `- 3`.
2. **The document must exceed `SEARCH_SYNC_MAX`.** A 64 KB fixture scans inline as a single block —
   and that block is the *last*, where `after == 0` genuinely means end-of-file and the guard is
   correct. Only the bounded first-paint pass over a larger buffer produces a non-final block.
3. **The byte before the match must not be a word byte.** Padding with `'x'` meant whole-word rejected
   the match on the *before* test and never reached the *after* test the case is about.

**Three plausible fixtures, three green runs, nothing tested.** This is the clearest instance yet of
why the sabotage step is not optional.

### Two other things worth keeping

- **`window_clear_oneshot_presses`** now names the invariant that the right and middle presses have no
  terminal consumer and must be cleared whether or not anything read them. It is a proc rather than
  two inline lines specifically so a test can call it — the environment cannot inject GUI input (§7),
  so driving the real frame loop was never an option. The **left** button is deliberately excluded and
  the test asserts that too: the caret path claims every left press, so clearing it would eat clicks.
- **One test reads global OS state and is guarded on its own precondition.** The clipboard-survival
  check needs a sentinel placed by the very operation whose failure mode it is testing, so any
  clipboard manager or RDP session holding the clipboard briefly makes it flake. It flaked once during
  development; unguarded it reports a product bug when the environment was merely busy. **A test that
  reads the real clipboard, registry or filesystem needs this shape.**

### One honest limit

**Sabotaging the clipboard nil guard does not print `FAIL`, it faults** — the mode dies before it can
report. That is still a read of the fix (a clean run versus an access violation), but it is the one
case in the tree where the evidence is the exit code rather than a line of output. The comment says
so, because a silent crash must not be read as a passing run.

## 6cj. `ui-spec` §6 is done except motion (2026-08-04, v0.70.0, branch `feat/menu-finish-2`)

Second and last menu-finish batch. **§6's 14 requirements are now all met but one**, and §7's
geometry line with them. What is left of §6 is M6 (the 50ms opacity fade), deliberately held with the
reduce-motion setting it depends on.

- **The menu's selection split**, the half §6ch deferred. `menu_hover_item` runs every frame off the
  live cursor — it must, since `WM_MOUSEMOVE` only records a position while a button is held — and it
  wrote `menu.item`, so a pointer resting over a dropdown decided what Enter would run. It writes
  `menu.hover` now, and the draw gives them §6's two weights: accent fill with `bg_base` text for the
  keyboard cursor, `bg_hover` for the pointer, hover skipped on the keyboard row so the weaker fill
  never paints over the stronger.
- **Live values** (§6's last list item): `Reset Zoom (125%)`, `Font (tab width 4)`.
- **The four-row cap is an assertion**, and §7's palette width is **measured**.

### The deferral in §6ch was more cautious than it needed to be

§6ch called the menu split "a bigger change than the palette's" because "its click path resolves
through the same field". **That was wrong, and checking took one grep.** `menu_hit_test` resolves a
click through `menu_item_at` *directly* and reads neither field — only the keyboard cursor and the
draw ever depended on `item`. The second worry (an accent fill appearing on a menu opened by mouse)
was also already handled: **only the keyboard-open path arms `item`**, so a mouse-opened menu has
`item == -1` until an arrow key moves it.

Worth recording because the caution was not free — it split one small change across two batches. The
lesson is not "be less careful", it is **"check the specific claim before scheduling around it"**:
the claim was about one procedure and was answerable in a minute.

### Two things the assertions caught that comments had not

- **`menutest`'s new four-row check failed on its first run** — `View's longest run between dividers
  is 5 rows (max 4)`. That group had a comment directly above it quoting the rule, and
  `Open_Themes_Folder` had been added underneath the comment anyway. **Prose does not defend
  itself.** The fix cuts by kind (three rows that edit a config file, two that open a folder), which
  makes View six groups where §6.2 says five — taken deliberately, since §6.2's complaint was
  *"eighteen items, three dividers, one rhythm"*; group-by-kind and the cap are the durable rules and
  five was a description of the item set it was written against.
- **`palettetest` now measures the palette instead of arguing about it.** §6ch left the width at 720
  against §7's 560 because nobody had measured the worst case. Measured: **514 needed, so 560 fits
  with 46px spare** — reachable only because the three sentence-length command titles came down in
  §6ch (at 53 characters the floor was near 700, which is where 720 came from). The assertion means a
  future long title fails a test rather than clipping a row silently.

### Owed

Everything remaining is §7, not §6, and lives in
[ui-spec-gaps/2026-08-04-palette.md](../docs/ui-spec-gaps/2026-08-04-palette.md): the palette does not
scroll (`PALETTE_MAX_ROWS` truncates — also the audit's HIGH "selection walks past the drawn rows"),
bare text does not search commands, there is no dimmed prefix hint, the rail glyph is a hamburger
rather than `>_`, there is no menu-bar *Commands* item, and two items are **decisions rather than
gaps**: whether `Ctrl+Tab` should keep cycling in strip order or open the palette MRU-filtered, and
whether a command may be palette-only.

## 6ck. The mockups were never read (2026-08-04, v0.71.0, branch `feat/visual-spec-1`)

**Read this before trusting any "matches the spec" claim in §6ch or §6cj.**

Wyatt put screenshots of the running app beside the spec's mockups: *"it still doesn't look anything
like the spec... it looks completely different in some parts."* He was right, and the cause is a
method failure, not a missed item.

**`docs/ui-spec/` holds two files.** The gap lists in §6ch/§6cj were built from
`newtpad-ui-spec-v1.md` — the prose, 57 KB. `newtpad-ui-spec-v1.html` is **185 KB with 493 mockup
elements**, and it is where the visual target lives. "§6 is done except motion" was true of §6's
fourteen *prose rules* and was read as *matches the spec*, which it is not and was never measured.
**CLAUDE.md said to read `docs/ui-spec/` — the directory, not one file in it.**

Content in the HTML and nowhere in the markdown: `Toggle Word Wrap`, `Show Menu Bar`,
`go to line · type a number`, `All 349`, `249 of 778`, `4 of 62`, `sqlReaderQuery`. Two rows in the
palette mockup (`Unwrap Selected Lines`, `Reflow Paragraph at Wrap Column`) are commands the product
does not have at all — so the mockups are not a rendering of the current product either.

The real list is [ui-spec-gaps/2026-08-04-visual-gaps.md](../docs/ui-spec-gaps/2026-08-04-visual-gaps.md).
§6ch/§6cj's status lines are kept under a correction header rather than edited away, so the overclaim
stays visible.

### The tiebreak rule, and two named exceptions

**Wyatt, 2026-08-04: *"mockup generally wins"*.** Where mockup and prose disagree, build the mockup.

Two exceptions, both decided individually and both landing on the prose — and they share a shape
worth noticing: **the prose states a reason, the mockup only shows a result.**

1. **The `Toggle` verb** — *"keep toggle off"*. `Word Wrap`, not `Toggle Word Wrap`, against a mockup
   that shows the verb on all three toggles.
2. **The disabled row** — a greyed row shows *why* (`CSV and TSV only`), not its accelerator, against
   a mockup that keeps `Ctrl+T` and explains nothing. A both-columns variant was offered and rejected
   on width: `dropdown_w` sizes a panel from its widest row.

### What landed

Only the palette, and it opens by **undoing a regression from §6ch**: v0.68.0 gave the palette's
selected row the accent fill with `bg_base` text, which is §6's rule for **menus** applied to a
surface §7 never asks it of. The §7 mockup shows a raised fill; the §6 mockup *does* show the accent
(its `Settings` row). Right rule, wrong surface. A full-strength accent bar sweeping down a list on
every keystroke is a different thing from a menu's one deliberate highlight.

Then the structure: the input row is a `>` prompt and the query, per the mockup, instead of a caption
that was not what an input field is for and that vanished the moment you typed. The prefix legend is
a permanent dimmed footer — visible when you need it rather than only before you start. The count
reads `4 of 62`; the denominator is what makes the numerator mean anything.

### Sequencing note that cost nothing to record and would have cost real time to discover

**The status bar is blocked, not merely pending.** Its mockup wants three cells the product does not
have (`42.1 KB`, the language cell, `Tab 4`) — and the audit found the bar already **drops
right-hand cells from the draw while `status_cell_at` still walks them**, so a click on a narrow
window fires `.Eol_CRLF` and rewrites the buffer. Every cell added widens that blast radius. **Fix
the mismatch first.**

### What is still unbuilt, in rough order of visual impact

The **find bar** is the largest: its mockup is a bordered input with a live `3 / 349`, `↑ ↓`
buttons, a `✕`, and real `Replace` / `All 349` **buttons** — and **nothing in Newtpad has ever drawn
a button.** That is a new primitive, and it needs one `*_layout()` producer feeding the draw, the
hit-test and the hover before any of it is drawn, or it will reproduce the class §6j is named after.
Then the status bar (above), the font screen (breadcrumb, bracketed right-aligned values, a
`Ligatures` row, a syntax-highlighted preview sample), and the menu's missing `Show Menu Bar` row.

## 6cl. The font screen, and three decisions taken properly (2026-08-04, v0.72.0, branch `feat/visual-spec-2`)

Second pass under the mockup-wins rule (§6ck). **The font screen now matches §11.1**: a
`Settings › Editor font` breadcrumb instead of a bare title (with `Esc goes back` to match the trail
it now promises), values right-aligned and bracketed by their chevrons instead of floating mid-row
with the arrows stranded 260px away, `PREVIEW`, and the mockup's syntax-coloured code sample.

The sample is coloured by the **real** json lexer through the **real** `Token_Kind → Color_Role`
map, so it cannot drift from what the editor draws for the same bytes. That map was file-private in
`highlight.odin` and is now reachable through `token_kind_role`; the table itself stays private, so
it keeps one definition.

### A test that would have gone on passing

The sample's first test carried **its own copy of the sample string**. Two copies of one literal,
free to drift, and the test would have kept passing while the page drew something else — found only
because the sabotage failed to fail. The sample is `FONT_PREVIEW_SAMPLE` at package scope now and the
test reads the bytes the page draws.

The assertion checks token **kinds by name**, not a token count, because the failure it guards is
silent: if the lexer stops claiming these bytes the sample still renders, just flat, and nothing
looks broken. The sabotage proves the point — stripping the quotes gives `5 tokens, json_key=false
string=false`, which a count-based check would have passed.

**No seam test, deliberately:** the font page is keyboard-only and has no hit-test, so there is no
draw-versus-click divergence to hold. If it ever gains mouse rows it needs a `*_layout()` producer
first — the draw computes its coordinates inline today.

### Process: blockers are questions, not prose

**Wyatt, 2026-08-04: *"if it has a blocker, ask me the question, don't keep it hidden in prose."***

§6ck wrote three blockers into `visual-gaps.md` and moved on, and he had to ask why three of four
surfaces were unbuilt. A blocker written into a doc is a blocker he finds later or never; it looks
like diligence and functions as a decision made silently on his behalf. **Ask first, record the
answer second — the doc entry is the minutes, not the mechanism.**

All three are now decided, by him:

1. **Status bar — fix the draw/hit-test mismatch FIRST, then add the mockup's cells.** The bar drops
   right-hand cells from the draw on a narrow window while `status_cell_at` walks all of them, so a
   click can fire `.Eol_CRLF` and rewrite the buffer. The drop order becomes one producer read by
   both, with a seam test at narrow widths, before `42.1 KB` / language / `Tab 4` are added.
2. **Find bar — build the button primitive properly first.** Spec, then one `*_layout()` producer
   feeding draw + hit-test + hover, with seam tests, then the find bar on top. It is the foundation
   the find bar, the status cells and every future control sit on, and the piece that stops §6j's
   seam-bug class repeating.
3. **`Show Menu Bar` — build the feature**, not just the row: a Settings toggle plus hide/reveal, with
   `Alt` revealing the bar and `☰` opening the same menus. Real chrome-layout work, since
   `CHROME_TOP` changes when the bar is hidden and every y below it reads that.

## 6cm. The status-bar seam (2026-08-04, v0.73.0, branch `feat/status-seam`)

First half of Wyatt's "fix the mismatch first, then add the cells". **The data-loss path is closed.**

The bar dropped right-hand cells that would collide with the left group, and did it *after*
`status_cells` returned, in `main.odin`. `status_cell_at` called the same `status_cells` and walked
everything it got — so on a narrow window a cell was **invisible and still clickable**, and a click
where the `LF` cell had been dispatched `.Eol_CRLF`: a whole-buffer rewrite from a click on blank
space. The drop is inside `status_cells` now, so what it returns is what is drawn *and* what is
hit-tested.

**The plan in `2026-08-04-status-bar-plan.md` assumed worse than reality.** It called for measuring
the left group once per frame and threading it through App state, because the draw built that string
inline from state the hit-test lacks. Extracting `status_left_text` showed it needs only `doc` and
`text` — both of which the hit-test's caller already holds. No frame-loop state. Worth remembering
that a plan written from a read is a hypothesis: check its premise before paying its price.

### A test that encoded the bug as intent

The assertion this replaced read: *"status_cells itself does not drop — the caller does, so the
geometry stays one thing."* Backwards — the caller dropping is precisely what made the geometry two
things. **And it passed vacuously**, because on a clean empty document the left group is short enough
that nothing drops at 420 either. A test can name a defect as a design goal and stay green for
months; this one did.

The replacement uses a long left group (`recovered` adds a 55-character warning — the realistic case,
since the bar is widest exactly when something is wrong) and asserts that every cell a wide window
drops is unclickable at the narrow width, at the x it used to occupy.

**What it cannot catch, stated in the code:** the leak assertion goes vacuous under the same sabotage
that fails the primary one, and neither can see the *draw* — re-add a post-filter in `main.odin` and
both still pass. That wants the draw reporting what it drew, `drawcount`-style. **Owed.**

### Still owed on this surface

~~The mockup's three cells — `42.1 KB`, the language cell, `Tab 4` — are **not** added yet.~~
**Done in §6cn.** The buffer warning below turned out to understate the problem — see there.

## 6cm-z. SESSION HANDOFF — the UI rework, v0.74.0 → v0.85.0 (2026-08-04/05)

**Read this instead of §6cn–§6cy if you only have five minutes.** Those twelve entries are the batches;
this is what they add up to and what is still owed. The UI entry point is
[docs/ui-spec-gaps/README.md](docs/ui-spec-gaps/README.md), current as of v0.85.0.

### What this session was

It began as one task: **sweep every `ui-spec` section's mockup against the running app and give one
honest total.** Twelve releases later it had also built `src/ui`, rebuilt the find bar, shipped Show Menu
Bar, font enumeration, settings groups and the markdown table card, and fixed six bugs — two of which had
been shipping for several releases.

### The 12 shipped batches

| § | Version | What |
|---|---|---|
| 6cn | v0.74.0 | The sweep itself; menu labels; `Commands Ctrl+P` replaces the gear |
| 6co | v0.75.0 | **`src/ui` becomes real**; the find bar rebuilt on it |
| 6cp | v0.76.0 | Show Menu Bar — setting, Alt reveal, `☰`; `chrome_apply` consolidates 16 copies of one formula |
| 6cq | v0.77.0 | §5's 360px collapse; the filled checkbox; `status_cells` onto `ui.pack` |
| 6cr | v0.78.0 | Settings group headers, via 30 switch cases moved onto a stable id |
| 6cs | v0.79.0 | Font enumeration — 22 families against the curated 14 |
| 6ct | v0.80.0 | The scan's 431 MB temp arena; an Alt reveal that stuck for the session |
| 6cu | v0.81.0 | Palette scrolling (the audit's open HIGH); labels drawn a byte at a time |
| 6cv | v0.82.0 | §9.4's bordered markdown table card |
| 6cw | v0.83.0 | Wrap follows the width; table cell padding |
| 6cx | v0.84.0 | Two assertions the sweeps kept missing |
| 6cy | v0.85.0 | Every control on `ui.Button` |

### The register moved from 59 to ~24, twice downward

**13 of the original 59 items were never real** — already built, and filed from reading rather than
checking. Six more were struck by decision (C3–C6). 21 shipped.

**The mechanism matters more than the number.** The spec's values are deliberately quiet: `md_code_bg` is
eight units off `bg_base`, `table_zebra` four. At half scale they vanish, and "I cannot see it in a
screenshot" got written down as "it is missing" — for zebra, sorting, the header band, the code-span
fill, the bullet glyphs, the dimmed done-text, the font page's breadcrumb, and its caps `PREVIEW`.

> **Verify at 1:1 or read the producer. A capture is evidence of presence, never of absence.**

### The four corrections that changed the plan

1. **A button primitive already existed** — `Find_Action`, since 2026-07-28, with the full one-producer
   discipline. Both the README and the gap doc said *"nothing in Newtpad has ever drawn a button"*. The
   find bar was a promotion job, not greenfield work.
2. **The find bar's chips and live count already shipped.**
3. **§9 markdown was nearly done**, not the large hole it was billed as.
4. **`scrollbar_thumb`'s deviation was already decided** in `theme.odin` on a measurement, and became C3.

And one anti-correction worth keeping: **I escalated `menuseam`'s 17 `DIVERGES` lines as a live HIGH
outranking the whole queue. It is not a bug.** The mode's own header says so — it is a falsifier asking
whether a *proposed* two-layout-pass frame would be stable. `development-loop.md` §6 names that exact
trap two lines after the sentence I quoted while making the mistake.

### `src/ui` — why it was possible now

The stub said it *"produces draw intent for the renderer"*, which is why it sat empty for sixteen
batches: a `ui` that draws needs `plat.Gfx`, `plat.Text` and the theme, and the theme lives in `program`.

CLAUDE.md's rule is narrower — one `*_layout()` producer consumed by the draw, the hit-test, the hover
and the cursor — and **never says the producer must draw.** Splitting there gives pure arithmetic over
`f32` and strings: no COM, no device, no theme, no `Document`. It is the first layer besides `base` that
`odin test` can reach.

> **`ui` decides where things are; `program` decides what they look like.** Advances cross the seam as
> numbers in `Metrics`, never as types; `Button.tag` is an `int`, not a `Command_Id`.

`pack()` is the drop rule, with §6cq's lesson kept: **decide survival first, place second** — that is what
keeps a right-aligned group flush instead of leaving a hole, and what lets a drop order be *intentional*
rather than positional.

### Six bugs, and where each came from

| Bug | Found by |
|---|---|
| `Ctrl+=` in `key_names` would make `ctrl+= = Zoom_In` unparseable and silently break every existing keys.txt | Reasoning about the parser before writing the test |
| Status cells dropped in the wrong order (§5 says the language survives longest) | Adding the cells |
| `status_cells` took a slice, so a 5th cell would vanish from the draw AND the hit-test alike — no symptom at all | Reading the call sites |
| `font_scan`'s temp arena reached **443.8 MB** (671 files, 431 MB of fonts) | Measuring, not reasoning |
| An Alt reveal stuck for the whole session on the Settings/Font pages | Asking what clears it |
| Palette labels drawn a **byte** at a time — `Save As…` as three boxes, for 7 releases | The screenshot taken to verify something else |

Plus `NSimSun` resolving but never loading, because `.ttc` collections were opened as `.TRUETYPE` face 0 —
so *every* collection family silently gave you a different font than the one you picked.

### Process lessons, each of which recurred

- **An assertion with slack is one that something eventually drifts into.** Four times this session: a 1px
  centring tolerance that admitted the defect; a gap check that reduced to `trow <= trow * 1.5`; a
  header-band probe that measured glyph ink; and "label and chord sit inside the box", which absorbed a
  6px drift. **Where a value is derivable, assert the value, not a bound.**
- **Sweep the modes the CHANGE can reach, not the list your batch wrote down.** `gutterseamtest` and
  `rulestest` both went red for releases; the second for **nine**, over a label.
- **A silent mode is not a passing mode** — a release build is GUI-subsystem and prints nothing, and a
  stray `newtpad` holding the exe means a "rebuild" quietly tests the old binary.
- **Sabotages need isolating too.** Two applied together *masked* each other: the locale bug selected a
  single-byte name record, leaving the UTF-16 bug nothing to corrupt.
- **A premise made false by a decision is not a regression.** Seven `mdtest` assertions plus one in
  `gutterseamtest` existed to prove caps Wyatt removed. They were rewritten to the new rule — **not
  relaxed.** Loosening a bound until it passes is how a test stops rejecting the bug it was written for.
- **I committed straight to `main` twice.** The second time I moved the commits onto a branch and merged
  properly rather than flagging it a second time.

### Owed, in the order I would take it

1. **Extract the frame loop's context selection into a proc.** §6ct's Alt-reveal fix is verified only by a
   live pass — its test drives `menu_close` directly and cannot prove the frame loop *reaches* it, because
   the context choice is inline in `main.odin`. Smallest real improvement available, and it closes the one
   piece of this session whose coverage is admitted to be incidental.
2. **The preview vs Obsidian — DEFERRED BY WYATT** (2026-08-05: *"push it off because there are other
   issues"*). Diagnosed in the register: a fence with no resolved lexer renders in the **proportional
   serif** face (`.Fence_Body` never sets `fallback_set`, which defaults to `Body`); ` ```powershell `
   maps to no lexer although `.ps1` has a real stateful one; no lang label. **Two of the three are ~2
   lines** and would transform the screenshots he compared.
3. `Status_Cell` still carries its own cell geometry — it uses `ui.pack` but not `ui.Button`. Deliberately
   left out of §6cy to keep the status bar out of a refactor it did not need.
4. A `mdtest` fixture that measures a table's own height directly, so the separator collapse stops
   depending on incidental coverage.
5. **Three that need a decision, not work:** §5's `+N` overflow vs the mockup's scrolling rail; §10's
   columns not filling the pane; §2's per-role type scale now that Argon is struck.

### Verification state at v0.85.0

All **94** one-argument test modes pass (minus the three falsifiers that exit 0 whatever they find, and
the two deliberate crashers), plus **238** `base` tests and **13** `ui` tests. Every commit on every
branch this session was checked to build independently.

### Where to start

[docs/ui-spec-gaps/README.md](docs/ui-spec-gaps/README.md) → the full sweep → this entry. Then
[docs/development-loop.md](docs/development-loop.md), whose §6 traps bit **four times** this session and
are worth reading as a checklist rather than as background.

## 6cn. The whole spec swept, and the first batch off it (2026-08-04, v0.74.0, branch `ui-polish-batch`)

Every earlier gap list came from five surfaces Wyatt happened to screenshot. This opened **all 19
sections' mockups** in a live browser, extracted each one's DOM with its inline styles (exact labels,
hex values, px metrics, font per element), and put the running binary beside it. Written up in
[docs/ui-spec-gaps/2026-08-04-full-sweep.md](docs/ui-spec-gaps/2026-08-04-full-sweep.md), which is now
the live document; the README points at it.

### The sweep's number moved by a third, downward

59 → **~42**. Three struck by Wyatt's decision, eight struck because they were **already built**, six
shipped here. That direction matters more than the number: a gap list that overstates is a plan that
buys work nobody needed.

### What the earlier lists had wrong, and why

Four corrections, each load-bearing for the queue:

1. **`find.odin` has had a button primitive since 2026-07-28** (`cf6d711`). `Find_Action` is a
   labelled box with its chord, one producer feeding draw, hover, cursor and hit-test, seam-tested,
   and it drops rather than clips when narrow. Both README and the gap doc said *"nothing in Newtpad
   has ever drawn a button"*. The find bar is therefore a promotion job, not greenfield.
2. **The find bar's chips and live count already ship**, styled and danger-coloured at zero.
3. **§9 markdown is nearly done**, not the large hole it was billed as.
4. **`scrollbar_thumb`'s deviation was already decided** in `theme.odin` on a measurement (the spec's
   `#3E3833` claims 3.0:1 and computes 1.42:1). It is now **C3**, beside C1 and C2.

**The mechanism behind the eight false positives is the durable lesson.** They were called absent from
downscaled screenshots. The spec's values are deliberately quiet — `md_code_bg` is eight units off
`bg_base`, `table_zebra` four — so at half scale they genuinely vanish. Zebra, view-only sorting, the
`Bg_Raised` header band and its `Border_Strong` rule, the rounded `Md_Code_Bg` box behind inline code,
the bullet glyphs, the dimmed done-text, the font page's breadcrumb and its caps `PREVIEW` all ship,
several with comments citing the very mockup they were said to be missing from. **Verify at 1:1 or
read the producer. A capture is evidence of presence, never of absence.**

### And one where I inverted a falsifier

`menuseam` printing 17 `DIVERGES` was escalated to Wyatt as a live correctness bug outranking the
whole queue. It is not one. `menu_scroll_to_item` runs exactly once, inside the draw, and
`menu_item_at` reads the `top` the previous draw cached — one frame stale on purpose, self-consistent.
The mode's own header says `TODAY'S CODE DOES NOT HAVE THIS BUG`; it measures whether a **proposed**
two-layout-pass frame would be stable, and "no" is why the frame is not shaped that way.
`development-loop.md` §6 names this trap two lines after the sentence quoted while making the mistake.
**A falsifier's output is a design answer, not a verdict.**

### What shipped

- **Menu labels** — `Find: Regex`, six `...` → `…`, `Zoom In` reads `Ctrl+=`.
- **`Commands  Ctrl+P` replaces the settings gear** at the menu bar's right end (§4). This reverses a
  deliberate choice — `menu.odin`'s header argued the gear matched Windows 11 Notepad — so the header
  now records the reversal rather than describing a control that is gone.
- **The status bar's four cells** — `Markdown │ UTF-8 │ LF │ Tab 4`, plus a size in the left group.
- **Settings** names its fourth key: `Left/Right adjust`.

### Three bugs found while adding those

**`Ctrl+=` cannot be done in `key_names`.** That array is the `keys.txt` grammar as well as the menu
string, and `keymap_parse` splits a line on its **first** `=` — so naming the key `"="` makes
`ctrl+= = Zoom_In` parse as the chord `ctrl+` with no key, and stops resolving every `keys.txt` already
spelling it `"+"`, silently, since a malformed chord is skipped rather than reported. It is a display
substitution in `fmt_chord` instead. Applying the wrong fix deliberately fails **five** `keymaptest`
assertions including the seeded file Newtpad writes for itself, which drops 49 bindings → 48 with one
refusal: the app would ship a keymap it cannot parse.

**The status cells' drop order was backwards.** Cells were placed right-to-left and the loop dropped
`out[n-1]`, the *leftmost*, so encoding went before line endings. §5 says `Tab width → LF → UTF-8 →
language` and its 700px mockup keeps `Markdown · UTF-8` — the language is the last to go. With two
cells that was one wrong cell; with four it would have kept `Tab 4` and dropped the language. Dropping
now precedes placement, so the group also stays flush right instead of leaving a hole.

**The `[4]Status_Cell` warning understated it.** §6cm said extra cells would "vanish silently", which
is right but not the worst of it: `status_cells` took a *slice* and returned a prefix, so a fifth cell
would have been missing from the draw **and** the hit-test identically — no misclick, no artifact,
nothing to notice. It takes `^[STATUS_CELL_MAX]Status_Cell` now; an undersized buffer is a compile
error naming the call site. Verified by shrinking one to `[2]`.

### Two things this batch got wrong

**The sweep shipped with eight false positives and I quoted its total as a plan before checking any of
them.** The corrections came only because Phase 3 read the code before editing it. Had it started
editing, it would have "fixed" already-correct code and the diff would have looked like progress.

**`menuseam` was escalated without reading the mode's own header.** It cost a spawned task chip and a
recommendation that the queue be reordered around a non-bug.

### Owed

- The ticked checkbox outlines its box and draws an `✕`; §9.4 fills it and draws `✓`. Not done because
  `md_tick_quads` is deliberately a hand-built stepped X (quads, not a glyph — "a glyph is one font
  substitution away from being a box") with a centring assertion in `mdtest`. Both the fill and the
  glyph must change together or the tick goes invisible.
- The preview's table is text-with-rules, not §9.4's bordered card.
- Phase 4, **font enumeration**: off-thread, excluding symbol charsets, merged with the curated table
  so known families keep their exact style files. Not started. `text.odin:164`'s comment argues
  against enumeration on three grounds; two are answerable, and the third — localized family names —
  is unsolved and must be named rather than dropped.
- The left group is still one text run, not §13's three bordered cells. It carries five variable-length
  warning banners, which is why; the mockup has nowhere to put those.

## 6co. `src/ui` becomes real, and the find bar moves onto it (2026-08-04, v0.75.0, branch `feat/ui-layer`)

Wyatt's three calls: start `src/ui` properly rather than adding a `program/control.odin`; move the
chips inline per the mockup; drop the Filter pill first, then the steppers, then close.

### Why this package sat empty for sixteen batches, and what unlocked it

The stub said `ui` "produces draw intent for the renderer". A `ui` that draws needs `plat.Gfx`,
`plat.Text` and the theme — and the theme is in `program`. So every previous run at this extraction
had to move the theme down first, which is how one button becomes a rewrite.

CLAUDE.md's rule is narrower than "ui draws":

> A widget's geometry is produced by exactly one `*_layout()` procedure, consumed by the draw *and*
> the hit-test *and* the hover *and* the cursor.

**It never says the producer must draw.** Splitting there gives a package that is pure arithmetic over
`f32` and strings — no COM, no device, no theme, no `Document`. It satisfies "never calls Win32/COM
directly" by construction rather than by discipline, and it is **the first layer besides `base` that
`odin test` can reach**.

**The boundary, for whoever extends it: `ui` decides where things are; `program` decides what they
look like.** Advances cross the seam as numbers in `Metrics`, not as types, and `Button.tag` is an
`int` rather than a `Command_Id` so nothing down there names a type that lives up here.

`pack()` is the drop rule the status bar hand-rolled in §6cn, with that batch's lesson kept: **decide
survival first, place second.** That is what keeps a right-aligned group flush instead of leaving a
hole, and what lets the order be *intentional* rather than positional — the find bar drops its Filter
pill before its close button, which no positional rule can express.

### The find bar

`find_toggles` owned three chips pinned hard right; everything else on the row was drawn inline in
`render_frame`. It is now `find_controls`, one producer for all seven controls, with
`find_control_at` reading it. The row is spec §12's: 46px caption, bordered field with a 2px accent
ring and a real 2×15 caret, count right-aligned in a 62px column, chips inline, steppers, Filter pill,
close.

**Two commands had to exist first.** `.Find_Confirm` reads direction off the shift key *inside the
action*, so "search backwards" was a gesture with no name and the `↑` had nothing to dispatch.
`Find_Step_Next` / `Find_Step_Prev` also put both in the palette and the menus — §7 asks for exactly
that, and `Shift+Enter` never satisfied it.

**The count follows the spec's format**: `3 / 349`, `0 / 0` in danger. A count that stays a count keeps
its column instead of changing width and shoving the chips sideways as you type.

### The bug this batch would not have found by reading

**`ui` measured labels in bytes.** Odin's `len()` on a string is bytes, and every glyph the row
actually uses — `↑ ↓ ✕` — is multi-byte UTF-8, so a 3-byte arrow centred as though it were three cells
and landed a cell and a half left. It was invisible in the pure tests because those used ASCII, and it
only appeared when the real glyphs went in. `cells()` counts runes now; the test is pinned and was
sabotaged back to bytes to watch it fail.

The generalisable bit: **a pure layer's tests are only as honest as the data they use.** ASCII fixtures
in a package whose entire job is measuring chrome glyphs tested the arithmetic and not the domain.

### Owed

- The replace row still uses `find_actions`' own geometry rather than `ui`. It is already single-
  producer and seam-tested, so this is tidying, not a fix.
- Filter mode's banner is §12's third mockup and untouched.
- `menu_bar_command` (§6cn) and `status_cells` predate `ui` and could both be expressed with it. Doing
  so would delete two hand-rolled drop rules.

## 6cp. Show Menu Bar, and the sixteen-author formula (2026-08-04, v0.76.0, branch `feat/show-menu-bar`)

UI spec 11's `Show menu bar`, defaulting **on** — "menu bar ships visible" is a locked decision. Off
reclaims the 30px; Alt reveals the bar temporarily; the tab rail's button becomes a hamburger onto the
same menus.

Wyatt's three calls: **temporary reveal** (Explorer/Office convention, not a latch — a latch makes Alt
a second Settings toggle), **push rather than overlay** (`CHROME_TOP` grows while revealed, reusing the
existing layout path with no overlay special-case), and **the hamburger replaces `>_`** in the rail's
existing 44px slot rather than sitting beside it.

### The part that was already a bug

`CHROME_TOP = TAB_STRIP_H + MENU_BAR_H` was written out at **sixteen sites** — `metrics_recompute` plus
fifteen in `test_modes.odin`. A formula with sixteen authors, and the exact shape of every seam bug in
§6j. Adding a term to it in one place would have left every headless mode laying its window out as
though the bar were always there, and the modes would have gone on passing.

It is `chrome_apply()` now, reading one flag, and `menu_bar_apply` sets that flag **once per frame,
before either the input pass or the draw touches a coordinate**. That ordering is the whole risk of
this feature: if the bar existed for the draw but not for the hit-test, the first row of clicks in the
document would disappear into a bar that is not there.

### The reveal is cleared in one place

`menu.revealed` is transient and `menu_close` clears it. Esc, a picked command and a click away all
funnel through there already, so none of them has to remember the bar separately — the alternative is
three dismissal paths each needing to know about a fourth thing.

### Verification

`metricstest` pins the arithmetic (hidden chrome top is the rail alone; hiding reclaims exactly
`MENU_BAR_H`; content top stays derived) and the seam (a click on a title is consumed when shown and
**not** consumed when hidden). Sabotaged twice: leaving the hit-test owning the row while hidden fails
the click assertion; making `chrome_apply` ignore the flag fails three. Live pass confirms the whole
cycle — bar hidden with `☰`, Alt reveals with mnemonics underlined and pushes content down, Esc puts it
away and `☰` returns.

### Owed

- **§5's 360px collapse is still not wired.** The narrow-window case and the *setting* case now share
  the mechanism (`MENU_BAR_SHOWN`), so it is one condition away — but nothing sets it from width yet,
  and the two want different reveal behaviour (a setting is a preference; a width collapse is not).
- `menu_bar_apply` runs per frame and is idempotent. If a future pass wants it edge-triggered, the flag
  is the thing to watch, not the callers.

## 6cq. The three things §6cp owed (2026-08-04, v0.77.0, branch `feat/ui-followups`)

### §5's 360px floor

The bar now collapses below 360px whatever the setting says, and **Alt cannot force it back up** —
revealing a row whose own titles are clipped is precisely the state the collapse exists to avoid. The
width and the setting are two independent reasons the bar can be absent, and the width one wins.
`menu_bar_apply` takes the window width; `metricstest` pins the floor, the exact-at-floor case, and
that the setting still applies above it.

### The ticked checkbox, and a bug in the first attempt

§9.2 item 9 and §9.4 both show an accent-**filled** box with a dark tick. It was an accent *outline*
with an X in it, which reads as "rejected" rather than "done". Now filled, with the tick knocked out in
`Bg_Base`.

**The first attempt escaped its box.** Strokes ran to `w` and `h`, but every quad is `st` square drawn
*from* its origin, so ink landed at `w + st`. Invisible at normal sizes and caught immediately by
`mdtest`'s degenerate case — a checkbox smaller than `4*st`, which is there because of Finding 5. The
endpoints span `(w - st, h - st)` now.

Worth recording: the 0.05px centring assertion **still means what it meant**. A check leans, so its ink
is not symmetric — but the *span* it occupies is centred by construction (first stroke starts at the
left edge, second ends at the right, vertex touches the bottom, second stroke's end touches the top).
The assertion was always about the span, so a shape change did not require weakening it. Changing a
drawing and then loosening the test that measured it is how a tolerance ends up admitting the defect,
which is exactly what that assertion's own comment records happening once already.

### `status_cells` now uses `ui.pack`

It hand-rolled the drop: a `group_w` helper and a walk that decremented a count — the same rule the
find bar needed a day later and would have written a second time. Decide-then-place still happens; it
happens in one tested place now. Sabotaged the language cell's priority to confirm §5's order is still
pinned through the new path.

### Owed, with honest costs

- **Font enumeration (Phase 4)** — Wyatt chose off-thread with symbol charsets excluded. Not started.
  It is DirectWrite COM on a worker thread (`GetSystemFontCollection`, per-family `IsMonospacedFont`,
  charset filtering, localized family names) plus a `font_choices_refresh` call site that assumes a
  synchronous rebuild. **Its own batch**, not a tail-end addition. `text.odin:164`'s comment argues
  against enumeration on three grounds; two are answerable and the third — localized names — is
  unsolved and must be named rather than dropped.
- **Settings group headers (B14)** — bigger than it looks, and the reason is worth writing down before
  someone starts it casually. `SETTINGS_ROWS` carries a comment warning that the value switch is
  index-based, so rows may only be *appended*; grouping requires *reordering*. That means converting
  **30 index-based cases across `settings_draw` and `settings_toggle_row`** onto a stable id enum
  first — which is a good change on its own merits, since the index coupling is a documented trap.
  Then the headers add vertical space to a list whose scroll math assumes a fixed row height.
- The preview's markdown table is still text-with-rules rather than §9.4's bordered card.
- `menu_bar_command` and the find bar's replace row still carry their own geometry; both are
  single-producer and seam-tested, so that is tidying rather than a fix.

## 6cr. Settings group headers, and the index coupling that blocked them (2026-08-04, v0.78.0, branch `feat/ui-followups`)

B14, closed. SESSION / APPEARANCE / EDITOR / VIEWS, with the rows regrouped under them. The mockup has
no EDITOR because it does not carry Newtpad's editor rows.

### The reason this was never a small job

`settings_draw` and `settings_toggle_row` both switched on the row's **index**, which is why
`SETTINGS_ROWS` carried a comment forbidding insertion — appending was safe, inserting silently gave
every later row someone else's value and someone else's toggle. Grouping requires *reordering*, so the
headers were blocked behind converting **30 cases across two procs** onto a `Setting_Id`.

Worth it beyond the headers: a row's behaviour now follows it wherever it moves, and the compiler
checks both switches are total. Verified by swapping two rows and watching nothing change.

`settings_row_h` is the single producer of a row's full height, header included, consumed by the
fitting walk, the scroll resolver and the draw. A header taking space in one and not the others would
place rows a header's worth off from where the selection thought they were.

### Two test gaps the change opened, and what they teach

**An assertion that passed by coincidence.** `settingstest` asserted "row 8 is Tab width" and then
drove index 8. After the regrouping Tab width *still* landed at 8, so it went on passing while
testing nothing about the thing it named. It looks the row up by id now.

**A check that only asked whether something changed.** The every-row loop asserted a row changed
*some* setting — enough while position was identity, and not enough once it isn't. It diffs the
serialized settings now (`settings_serialize`, split out of `settings_save`) and asserts each row moves
**the key its id names**, plus that no two rows share an id. The duplicate case is the copy-paste
failure and is completely silent: both rows toggle the same setting and both "correctly" report moving
it. Confirmed by duplicating one — and the first version of that guard was accidentally inserted into
`regextest` instead, where it ran and passed and proved nothing, which is its own small lesson about
anchoring an edit on a variable name that appears in more than one mode.

**What it deliberately does not check**, stated in the test so nobody reads more into it: the
**label→id** link. Swapping two ids so "Line numbers" toggles the caret blink passes everything —
tried it. Pinning that means pinning copy, so a wording change would fail the suite for no defect. It
is left to review, where `{.Gutter, "", "Line numbers"}` is right or wrong on sight.

### Owed

**Font enumeration (Phase 4)** is the last thing on the near queue, and untouched. DirectWrite COM on a
worker thread, symbol charsets excluded, merged with the curated table so known families keep their
exact style files. `text.odin:164`'s comment argues against enumeration on three grounds; two are
answerable and the third — localized family names — is unsolved and must be named rather than dropped.

Also still open: the preview's markdown table is text-with-rules rather than §9.4's bordered card, and
`menu_bar_command` / the find bar's replace row still carry their own geometry rather than `ui`'s.

## 6cs. Font enumeration — the near queue is empty (2026-08-05, v0.79.0, branch `feat/font-enumeration`)

Phase 4 of the polish batch, and the last item on the UI near queue. **22 monospaced families on this
machine against the curated 14**, including the CJK mono faces (MS Gothic, SimSun, NSimSun, the
MingLiU-ExtB set) the grid has been able to render since `text_cell_width_at` learned width 2.

### The design call: no `IDWriteFontCollection`

The obvious route is the system font collection. Getting from a family back to the file it lives in
needs `IDWriteFontFace → GetFiles → IDWriteFontFile → GetLoader → QueryInterface →
IDWriteLocalFontFileLoader → GetFilePathFromKey`, plus the collection/family/font/localized-strings
chain for the name — **eight interfaces to hand-bind**, in a `dwrite.odin` that binds four and leaves
every unused vtable slot as `rawptr`. A hand-written vtable is not compiler-checked: miscount the slots
and you call a different method with the wrong arguments, which is a crash if you are lucky.

Instead: walk the two font directories, and read each file's own `name` table
([`base/sfnt.odin`](src/base/sfnt.odin)). No new COM, and **pure**, so it is testable with `odin test` —
which the COM route never could be. en-US only, because the chosen family goes into `settings.txt` as a
plain string and has to mean the same thing on a machine with a different display language.

The monospace test is a **measurement, not a flag**. `IsMonospacedFont` is a ninth interface and reports
the font's claim about itself; measuring six advances is cheaper to reach *and stricter*, because it
tests the property the cell grid actually depends on. It doubles as the symbol filter — Marlett,
Wingdings, Webdings and Symbol fail it twice over (varying advances **and** missing glyphs).

**Per-user fonts load now.** "Install for me only" is the Windows installer's default and puts nothing
in `%SystemRoot%\Fonts`, which is where most developer fonts land. `add_face` took a bare filename and
could not reach them at all.

### Two bugs found by making one assertion stronger

**`font_family_known` had to be added because nothing else discriminated.** `text_load_family` returns
`true` for an unknown name — it loads the Consolas fallback, which *is* a face — so the bool cannot tell
"found it" from "fell back". The first version of the check compared cell widths instead, and **both
measured 18.00**, because a stroke font and Consolas genuinely share an advance ratio. It passed while
proving nothing, and it printed a comparison that read like evidence.

**With that in place, `NSimSun` resolved and would not load.** It lives in `simsun.ttc`, and
`text_load_family` passed `.TRUETYPE` with face index 0 for everything. *Every* `.ttc` family was
affected — resolving, loading face 0, erroring nothing, and quietly giving you a different font than the
one you picked. The container kind comes from the extension now, and `Font_Family` carries a face index
per style slot.

`fontscantest` deliberately **prefers a `.ttc` family**, because picking any non-curated one exercised a
`.ttf` and missed this. That is the generalisable bit: a test that picks an arbitrary member of a set
tests an arbitrary member of a set. Pick the case that broke.

### `text.odin`'s comment against enumeration

Rewritten rather than deleted, with what happened to each of its three grounds: the main-thread cost is
answered by moving it off-thread and starting it lazily; the "CJK faces would wreck the grid" half was
simply **wrong**, and excluding them would have been the bug; and the COM count was the real objection
and an **undercount**. AutoCAD's TrueType technical fonts (`ISOCT*`, `Monotxt`) do pass and are offered —
they genuinely are monospaced text faces, however odd a choice — and that is stated rather than
quietly filtered.

### Owed

- The preview's markdown table is still text-with-rules, not §9.4's bordered card.
- `menu_bar_command` and the find bar's replace row still carry their own geometry rather than `ui`'s.
- `font_scan` reads every font file in both directories to get its name. Fine here (22 families, no
  perceptible delay off-thread) and worth measuring on a machine with hundreds before assuming.

## 6ct. Two bugs §6cs shipped (2026-08-05, v0.80.0, branch `fix/scan-memory-and-stuck-reveal`)

### 431 MB of temp memory, off-thread where nothing would notice

`font_scan` reads every font file whole to get its name, into `context.temp_allocator`, and never freed
it. `%SystemRoot%\Fonts` is **671 files and 431 MB** on this machine, so the worker's arena grew to the
total size of every installed font.

**Measured, not reasoned:** peak working set **443.8 MB** without a per-file `free_all`, **55.2 MB**
with. A 1.4 MB program briefly holding 400+ MB. It shipped in v0.79.0 because the mode it is tested by
asserts *what the scan found*, and a memory figure is invisible to that.

CLAUDE.md pairs the heap with one `free_all` per **frame**; a worker has no frame, so the loop iteration
is the unit. The glob's path list had to move off temp memory first, since it outlives the reset — which
is the trap in any per-iteration reset and worth expecting rather than discovering.

### An Alt reveal that stuck for the session

`.Font` and `.Settings` outrank `.Menu` in main.odin's context priority. So on those pages an Alt tap
set `revealed = true` and **no later key was ever routed to `.Menu`** to reach `menu_close`. The bar
stayed down for the rest of the session, holding content 30px lower, on a page where Alt reaches
nothing. Focus loss was the only recovery.

Fixed where the existing "a global chord taken while the menu is open should close it first" rule already
lives: any key routed outside the menus ends a reveal. Written as *that* rather than "not on the settings
page", because naming the two contexts that outrank `.Menu` today would go stale on the third.

**§6cp claimed this could not happen** — "every dismissal path already funnels through `menu_close`". That
was true of the paths I looked at and false of the one I did not, and the reason is structural: the
reveal's exit lives in the menu subsystem while the thing that decides whether the menu subsystem sees a
key at all lives in the frame loop.

### The limit of the test, recorded in the test

It drives `menu_close` directly, so it pins that the exit clears both flags and that `MENU_BAR_SHOWN`
follows. **It does not prove the frame loop reaches that exit — and reaching it was the bug.** The
context selection is inline in `main.odin` and cannot be called from a mode; deleting the guard leaves
the test green. Verified live instead (Alt on the Settings page reveals; one Down puts it back).

Extracting that context choice into a proc is what would make it testable, and is the smallest real
improvement available to the next session on this surface.

## 6cu. The palette's open HIGH, and a bug the fix's own screenshot revealed (2026-08-05, v0.81.0, branch `fix/palette-scroll-and-runes`)

Started as a re-count of the register and turned into two fixes, which is the useful part: **both were
found by checking, and neither was a spec gap.**

### The audit's HIGH, closed

`palette_move` clamped `selected` to `len(results)-1` while the draw emitted at most `PALETTE_MAX_ROWS`
rows *starting at result 0*. With 74 commands the twelfth Down put the highlight on a row nobody could
see — **and Enter still ran it.** Running an unseen command is the defect; the vanished highlight was
the symptom.

The list scrolls now. Resolution happens in the **input phase** (`palette_move`, `palette_recompute`),
not in the layout — writing it back from a proc the draw calls would be scroll resolution inside the
draw, which CLAUDE.md forbids outright and which `menu_scroll_to_item` is already carrying a note owed
against. The hit-test adds the offset too: without that, a click on the first visible row picked result
0 whatever was scrolled to, the same divergence in the other direction.

`palettetest` walks Down through every result and back up, asserting the selection stays inside the
window **the layout reports** rather than checking the pure resolver — which could be perfect while the
draw ignored it.

### "Save As???"

The screenshot verifying the scroll fix showed six command titles rendering their ellipsis as three
replacement boxes. `palette_draw_match` walked `0 ..< len(label)` and drew `label[i:i+1]` — **one
byte** — so a multi-byte rune became that many invalid one-byte draws.

Invisible while every command title was ASCII. It appeared the moment six of them took a real ellipsis
in **v0.74.0**, in the palette only, because the menus draw a label in one call. Seven releases with the
bug in it. It walks runes now and advances by **cells**, so a full-width name cannot overlap itself
either.

**The lesson is about where the two bugs came from.** Neither is a mockup divergence; neither would have
been found by comparing a surface against §7. One came from re-reading code I had already filed as
"open", the other from *looking at the screenshot I took to prove something else*. A visual register is
not a bug list.

### Two of my own mistakes, kept

The first scroll test called `palette_row_at` with `(width, height)` where `(mx, my)` belong and
"failed" on my own argument order. And its stray-step counter recorded the **last** stray while the
message said "first" — under sabotage it reported step 77 when the selection had been off-screen since
step 12. A message that misstates what it measured is the same defect as a test that measures nothing,
and this session has now hit it three times.

### The register, re-counted

**~24 remaining**, from 59 originally: 12 shipped, 13 struck as already built, 5 struck by decision. The
number has moved downward twice, both times because items were filed from *reading* rather than
*checking*. Quote the current figure, not a remembered one.

Also struck this pass: §18's gamma-correct blending (`quads.odin` does `srgb_to_linear` on an sRGB-typed
target for both the quad and text paths), §10's malformed-row warning bar (`table_row_malformed` draws
it), and §8's gutter, which derives its width from the line count rather than the spec's fixed 44 —
better, not worse.

### Owed

- §9.4's bordered markdown-table card is the largest single visual item left.
- `menu_bar_command` and the find bar's replace row still carry their own geometry rather than `ui`'s.
- Extracting the frame loop's context selection into a proc, so the Alt-reveal wiring (§6ct) becomes
  testable.

## 6cv. The markdown table becomes a card (2026-08-05, v0.82.0, branch `feat/md-table-card`)

§9.4's bordered table card — the largest single visual item the sweep had left. 1px `Md_Rule` border at
radius 6, header row on `Bg_Raised`, and the separator row gone.

### Built per row, because a table IS per row

A table reaches the draw as **one block per row**, each admitted independently by the viewport. So the
card is assembled from row fragments: side edges on every row, the top edge and its corners only on the
first, the bottom only on the last. Every quad reads `ad.h`, never `lay.h` — a partly admitted last row
must not paint a bottom edge, and on a card that is worse than an overhang, because a bottom edge
mid-table asserts "the table ends here" about a table that does not.

`md_layout_build` attributes `tbl_first` / `tbl_last`, since it already calls `md_table_ensure` and that
cache carries the table's byte range. Asking again from the draw would be a second producer of "where
does this table begin", and a frame where the two disagreed would draw a card with two tops or none.

### The separator row

Collapsed to a hairline, drawing nothing. It used to take a full mono line from the empty-block fallback
— a band between header and body wide enough to read as a missing row — and to draw its own `md_rule`,
which was correct before the card and is now a second answer to a boundary the header band's colour
change already makes. §9.4 has no separator row at all.

**A named exception:** the column rules **stay**, against the mockup (Wyatt's call). Unlike §10's grid,
the preview has no zebra to carry structure in their place. Rows also stay variable rather than the
mockup's 26px, because wrapping was Wyatt's 2026-07-29 decision and the mockup was drawn against a
two-column table where nothing needed to wrap.

### Three bad probes, all caught by sabotage

Every one of them was in the test, and every one would have passed a review:

1. Sampled the row's vertical **middle** — where the glyphs are — so it compared header ink against body
   ink and stayed green with the band deleted.
2. Moved to a top strip that turned out to be `Bg_Base`, so it compared noise.
3. Compared `row1_y - hdr_y` against `trow * 1.5` with `hdr_y := row1_y - trow` — which reduces to
   `trow <= trow * 1.5` and is **true for every input**. A tautology dressed as a measurement.

The band is now located by **scanning for `Bg_Raised`** rather than computing where it ought to be. A
probe derived from data cannot be off by a row, and this is the third time this session that a
placement computed from arithmetic measured the wrong thing.

### One claim I could not establish, and did not dress up

The band-to-row1 measurement **does not move** when the separator collapse is reverted, and I could not
work out why within that fixture. Rather than tune the bound until it looked like a guard, the test says
so. What actually catches the revert is a front-matter rule-position assertion further down the same
mode, because every block below the table shifts — **real coverage, but incidental, and incidental
coverage is one refactor from vanishing.**

**Owed: a fixture that measures a table's own height directly.** That is the assertion this task should
have produced and did not.

## 6cw. Two spec rules overruled by live use (2026-08-05, v0.83.0, branch `fix/wrap-width-and-table-padding`)

Both from Wyatt using v0.82.0 on his own README.

### Table cell padding

`MD_TABLE_PAD` is the gap *between* columns with the rule down its middle, so it kept text off the
rules — and did nothing at the two ends. Column 0 started at `x=0` and the last column's right edge
**was** the card's border, so the first and last cell of every row sat flush against it.
`MD_TABLE_INSET` is one cell at each end, taken out of the fit's budget **first** so the inset cannot
push the last column past the border the fit exists to keep it inside. `md_table_lead` adds 4px of
leading for the vertical half.

### Wrap follows the width — two spec caps removed

Wyatt: *"word wrap doesn't wrap on every width, it wraps to an extent then stops, it should be
reflective of the width, same with markdown preview."*

Two deliberate spec rules were doing it: the editor's 100-character `WRAP_COL_CAP` (§8, *"on a maximised
1440p window an uncapped wrap gives 200-character lines"*) and the preview's 72ch measure (§9.3). Both
arguments are sound in the abstract. On a ~120-column pane both left a band of dead space that reads as
**broken layout, not as a typographic choice**.

The editor's cap is gone outright. The preview's is now **per kind**: prose keeps 72ch, tables and
fenced code get the whole pane.

**The reasoning, because it is the transferable part.** A measure exists so the eye can find the next
line of *continuous prose*. A table cell is a short independent phrase and the eye never travels the
row — so the rule does not apply, and applying it backfires: squeeze the same columns into 72ch and each
gets narrower, so each cell wraps *more*. Wyatt's four-column screenshot broke
`docs/01-specification.md` across two lines **mid-filename**. That is more eye travel, not less. **The
cap made the table less readable in exactly the way it was meant to prevent.**

Moving the cap out of `md_content_span` had to happen regardless: keyed on the capped value, a table's
layout would not invalidate when the pane grew from 100ch to 140ch, because the key never moved.

### `Md_Layout.wrap_w`

`measure` is the cache key and is now the pane, so it stopped meaning "the width this block was shaped
to" — and the two meanings had silently diverged. `mdtest`'s indent-overflow check read
`e.measure - e.indent` as a prose block's limit and began comparing against the whole pane. `wrap_w`
records the effective measure; `measure` answers "has the pane changed".

### Seven assertions rewritten, none relaxed

- **Four** existed to prove "the 72ch cap binds" — a premise now deliberately false. They pin the new
  rule instead: the span is the pane, and the pane is wide enough that the *prose* cap still binds.
- **Two** computed a table row's height as `line_height(m.table)` while the layout had grown leading —
  two expressions for one number. `md_table_lead` is now the single producer and the probes read it.
- **One** (ui scale) lost its precondition: the measure is no longer scale-invariant, because the pane
  differs with scaled padding. It pins what still holds and still serves the assertions beneath it.

Recorded because the distinction matters: **a failing assertion whose premise a decision made false is
not a regression, and is not licence to loosen a bound.** Relaxing until green is how a test stops
rejecting the bug it was written for — which this file has already recorded happening once, to the
checkbox centring tolerance.

## 6cx. Two assertions the sweeps kept missing (2026-08-05, v0.84.0, branch `fix/wrap-cap-assertion`)

No feature work. Two red assertions found by finally sweeping **every** mode instead of a list written
from the change.

- **`gutterseamtest`** asserted `doc_view_cols(3000, cw, true) == WRAP_COL_CAP`. v0.83.0 removed the
  cap. Rewritten to pin the new rule as an **equality between the wrapped and unwrapped answers**,
  rather than `> WRAP_COL_CAP` — a bound above the old cap would also pass if some new, larger cap
  appeared.
- **`rulestest`** expected `"Edit Colour Rules..."`. The label took a real ellipsis in **v0.74.0**, so
  it had been failing for **nine releases** with nothing noticing.

### Why they were missed, which is the actual finding

Every sweep this session ran a list *I* wrote from the change I had just made. `development-loop.md` §6
says exactly this: *"Sweep HANDOFF §7's list, not the shorter one your batch plan wrote down. A plan
naturally names the modes it expects to touch; the sweep has to cover the modes the CHANGE can reach,
and those are not the same set."* It cites `hscrolltest` going unrun for two releases. This is the same
failure twice more in one session, and the ellipsis one is worse because a *label* change is exactly the
kind that reaches modes no one would list.

**All 94 one-argument modes now pass** (minus the three falsifiers that exit 0 regardless and the two
deliberate crashers).

### Three harness traps, each of which produced a wrong conclusion

1. **A silent mode looks like a passing mode.** The first `gutterseamtest` run printed nothing and
   exited 0 — because `build
ewtpad.exe` was the **release** build at the time, GUI subsystem,
   detached from the console. §6 warns about this for `--version`; it applies to every mode.
2. **A stray process silently protects a stale binary.** The debug rebuild failed `LNK1104` because a
   newtpad left over from a screenshot still held the exe. Had the linker not refused, the re-run would
   have tested the old binary and "passed".
3. **`Start-Process -PassThru` + `WaitForExit(ms)` leaves `$p.ExitCode` unpopulated** in PowerShell 5.1,
   which reads as a failure for *every* mode — and the loop leaked a process that hung the whole sweep,
   which is what made a mode look like it was falling through to the GUI. **No mode hangs on its own.**
   Run them directly and read `$LASTEXITCODE`.

## 6cy. Every control on one geometry (2026-08-05, v0.85.0, branch `refactor/controls-on-ui`)

`find_actions` and `menu_bar_command` each computed a box, a label origin and a chord origin by hand —
which is `ui.button_layout`'s job, written a second and third time. Both are `ui.Button` now, and their
hit-tests read `ui.button_hit`. No behaviour change; verified live with both on screen at once.

### `ui.Metrics.snap`

`find_actions` was careful about something a naive fold would have dropped: it rounded every coordinate
to a whole pixel, *"so the glyphs land on whole pixels rather than sampling between texels in the alpha
atlas"*.

Rounding belongs in the **producer**, not the draw. The alternative is a draw that rounds and a
hit-test that does not — and half a pixel of divergence between them is the same seam bug as thirty,
only harder to see. Opt-in because it is not free: rounding a *centred* glyph moves it up to half a
pixel off centre, which is right for chrome text and wrong for a test asserting exact symmetry.

`menu_bar_command_at` still checks x only, and now records why: `menu_hit_test` has already established
the click is inside the bar row, and `button_hit`'s vertical bounds are the 22px item box inside a 30px
row — using it would make the top and bottom 4px of the bar dead where they are currently live.

### The sabotage found a gap instead of confirming the work

Shifting the shared chord origin by 6px was caught by **nothing**. `menutest` and `metricstest` compare
the *box* against the hit-test and never ask where the text inside it went, and the `ui` test "label and
chord sit inside the box" has slack a 6px drift fits inside. The chord's offset from the label is pinned
exactly now.

**That is the fourth assertion this session that passed with room to spare until something moved into
it** — after the checkbox centring tolerance, the palette's tautological gap check, and the table
header-band probe that measured glyph ink. The pattern is worth naming: *an assertion written as "inside
the box" or "within N" is measuring a bound, not a position, and a bound with slack is a bound something
will eventually drift into.* Where a value is derivable, assert the value.

### Owed

- Extract the frame loop's context selection into a proc, so §6ct's Alt-reveal wiring becomes testable
  rather than only live-verified. Next in the queue.
- `Status_Cell` still carries its own geometry. It uses `ui.pack` for the drop but not `ui.Button` for
  the cells; deliberately left alone this pass to keep the status bar out of a refactor it did not need.
- The preview-vs-Obsidian work (fence face, `powershell` alias, lang label) is **deferred by Wyatt**,
  2026-08-05 — see the register's diagnosis. Two of the three are ~2 lines.

## 6cz. The frame loop's key routing becomes a proc (2026-08-05, v0.86.0, branch `refactor/key-route-proc`)

The item §6cy and §6cm-z both put first. §6ct's stuck Alt reveal was fixed on 2026-08-05 and could only
be verified by a live pass, because the thing that was broken — *whether the frame loop reaches
`menu_close`* — lived inline in `main.odin`'s key loop and no headless mode could call it. Its test
drives `menu_close` directly, which pins what the exit does and nothing about the wiring; §6ct recorded
that limit in the test rather than letting a green line read as more than it was.

`key_route` (`commands.odin`) is that loop body, minus `command_dispatch`. **Wyatt took the widest of the
three scopes offered**, so it is the whole per-event decision in one place: the table cell-edit intercept,
the context priority (`.Font`/`.Settings` > `.History` > `.Menu` > `.Palette` > `.Find` > `.Editor`),
`resolve_key`, and both `menu_close` rules. The loop is now three lines.

### It performs the effects rather than returning a flag

A proc that returned "the caller should close the menu" would rebuild the exact seam §6ct came from — a
decision in one place, its effect in another, and nothing able to observe the join. Calling `menu_close`
inside means a mode asserts `app.menu.revealed` after the call and has proved the chain end to end. The
one uncovered step is now a single call in the loop body, down from the whole decision.

It takes **no `^plat.Window` and no `^plat.Text`** — every callee on these paths is `app`/`doc`-only —
which is what makes it reachable at all. `command_dispatch` is what needs the window, and it stayed put.

### The priority is tested by peeling

Every surface is switched on at once and then turned off from the top, so each assertion states which
context *beats the ones still active*. Six independent setups would pass with the chain in any order;
this cannot. Hoisting `.Menu` above `.Settings` as a sabotage failed three `keytest` lines and four in
`metricstest`.

`metricstest`'s §6ct block now routes a real key event on a real Settings page instead of calling
`menu_close` itself, and its comment no longer has to admit the gap.

### Seven isolated sabotages, each with its own failure

Applied and reverted one at a time, per the lesson from the locale/UTF-16 pair that masked each other.
The first three were mine; the next three exist because the review **passed them green** and are the
real value of this branch's review round; the seventh covers the fix below.

| Sabotage | Result |
|---|---|
| Delete `if ctx != .Menu && app.menu.revealed` — **the deletion §6ct says leaves the suite green** | `keytest` 1 FAIL, `metricstest` 3 FAIL |
| Hoist `.Menu` above the full-page surfaces | `keytest` 3 FAIL, `metricstest` 4 FAIL |
| Drop `!ev.ctrl && !ev.alt` from the cell-edit guard | `keytest` 1 FAIL |
| Narrow that guard to `(ctx == .Settings \|\| ctx == .Font)` — the instance form its own comment argues against | was **green**; now `keytest` 1 FAIL |
| Drop only `!ev.alt`, keeping `!ev.ctrl` | was **green**; now `keytest` 1 FAIL |
| Read Tab's `next_row` **after** a resorting commit — the arm's own documented Shape B bug | was **green in every table mode**; now `keytest` 1 FAIL |
| Remove the per-iteration `doc` re-read | `keytest` 1 FAIL |

### What the review found that the sabotages did not

The whole-diff review confirmed the extraction is **verbatim** (it diffed the two regions and got code
identical), and then broke the *coverage* four times. Three were the middle rows above. Each is now one
more assertion:

- **The reveal rule is a class, and nothing said so.** Narrowing it to the two contexts that outrank
  `.Menu` today passed everything — and the history panel outranks `.Menu` too, so under the narrowed
  rule an Alt tap with it open sticks the bar for the session. **§6ct verbatim, on a surface that already
  ships.** The rule's comment argued exactly this and no test held it to it.
- **`tablesorttest` covers the Tab arm by reimplementing it** — it calls `table_edit_commit(resort =
  false)` and then `table_cell_at_index` in the order the arm calls them. That pins the callees and not
  the wiring: **the same "pins what the exit does, not that anything reaches it" gap this branch exists
  to close, one layer down.** The new case drives `key_route(.Tab)` on a real sorted grid and asserts the
  *value* of the cell Tab opens (`"2"` if the row held, `"1"` if it moved).
- **A guard with two halves needs two sabotages.** "Drop `!ev.ctrl && !ev.alt`" reads like coverage of
  the guard and was coverage of one half.

### A use-after-free the extraction made visible

`main.odin` captured `doc` once per frame and re-read it only **after** the key loop. `Ctrl+W` reaches
`app_close`, which does `free(a.docs[slot])` — and `command_dispatch` derives its own `doc :=
app_active(app)` and never touches the caller's, so **`key_route` was the single consumer of a pointer a
command run one keystroke earlier may have freed.** Its first statement is `doc.table`; if the freed
bytes read true with an unmodified key, `table_edit_commit` *wrote* through it. Two key events in one
frame is ordinary — holding Ctrl+W on auto-repeat is enough.

Pre-existing and byte-identical on `main`; the extraction did not cause it, it gave it one call site and
a name, which is how the review saw it. **Wyatt's call (2026-08-05): re-read `doc` per iteration in
`main.odin`** — one line, the live call site can never pass a freed pointer, and `key_route` keeps a
parameter the new Tab-arm case needs (it drives a standalone grid that is not the App's active document).

Pinned two ways, because a source check alone would not have caught the free and a state check alone
could not see the loop: **pointer identity** (`Ctrl+W` frees the box a frame-long capture holds — identity,
not content comparison, per development-loop §3 on use-after-free), and an **order** check over
`main.odin`'s source between two landmarks rather than one literal line, so a rename inside the loop does
not break it while a re-read moved back out of it does.

### The negative assertion is the one that matters

"A key routed outside the menus ends the reveal" passes under `menu_close` called unconditionally. The
line beside it — *a key going **to** the menu keeps it* — is what makes the pair mean the rule. Same
shape as the four slack assertions §6cy names, caught before it shipped rather than after.

### What the sweep found, which is the point of sweeping the whole list

`tablegridtest` went red. Not a behaviour regression: its **F1** check counts the literal string
`command_dispatch(cmd, ev, &app, window, &text, srows)` in `main.odin`'s source, because the frame loop
has no message pump under test and a source count was all that was left. `cmd` became `r.cmd` and the
count went to zero.

That is the check working — it cannot tell a rename from the regression, so it reports both. The literal
is restated exactly and now carries a note saying so, because the wrong repair is to loosen the count.
**This is `rulestest`'s shape** (red for nine releases over a label) caught on the first sweep instead of
the ninth, and only because the sweep ran all 85 runnable modes rather than the four the change looked
like it touched.

### Three timeouts from one documented trap

`filtertest`, `repltest` and `savetest` were each run with a path and no further argument. All three
carry `&& len(os.args) > 3` on their `case`, so a short invocation misses the arm, reaches `case:` and
**falls through to the real GUI**, where it sits until killed. §7 listed the eight file-argument modes
and not their arity; it does now.

### Owed

- `Status_Cell` still carries its own geometry (`ui.pack`, not `ui.Button`) — unchanged from §6cy.
- The preview-vs-Obsidian work stays **deferred by Wyatt**.
- `Key_Route.ctx` is **undefined when `consumed`** — the cell-edit arms return before a context is
  chosen and `Ctx`'s zero value is `.Editor`, so an intercepted key reads as an editor route. Nothing
  reads it in that case today; the field says so. `Ctx.None = 0` is the fix if a caller ever needs to.
- `if r.consumed {continue}` is defensive rather than load-bearing as things stand: every side effect in
  `command_dispatch`'s prologue is gated on `cmd != .None`. The first unconditional statement added there
  makes the line matter overnight, which is what its comment is for.
- `.Font` vs `.Settings` relative order is untestable by construction — both live on one `doc.kind`.

## 6da. The status bar becomes cells, and the +N was never clickable (2026-08-05, v0.87.0, branch `fix/tab-overflow-and-status-cells`)

§13's last three items, the `Status_Cell`-onto-`ui.Button` refactor §6cy left out, and one live bug
Wyatt reported while choosing the batch. Built from the **mockup DOM**, not the prose — which caught two
things the prose alone would have got wrong.

### The `+N` overflow count has never been clickable

*"+N but currently it doesn't work"* (Wyatt, live use). It never has.

`WM_NCHITTEST` returns `HT_CLIENT` only for `x < win.tabs_right` and `HT_CAPTION` past it, so a press
there is an OS window drag the program never sees. `tabs_right` walked the drawn tabs and the `+`
button — and when tabs overflow, **both of those are placed inside `limit - over_w`, entirely to the
LEFT of the indicator.** The count is drawn only when tabs overflow, which is exactly when it was
unreachable: at 320px with three tabs the client region ended at **76** while the indicator spanned
**130..182**.

`tabseamtest` was green throughout, and its own header says why: it compares the rail as drawn against
the rail as hit-tested — *within the rail*. It never compared either against the bound that decides
whether the rail is **reached at all**. That bound is a platform field written from a program walk, and
nothing owned the seam between them. It does now, asserted as the derivable value: the client region
ends exactly at the indicator's right edge.

**A register that compares pictures cannot find this.** §5's `+N` was filed as a decision to make, and
the thing needing a decision was also broken.

### §13: one producer for the whole bar

The left group was a single text run. That cost two things beyond looking wrong: §13's divider rule
spans the bar, so a producer owning only the right group could not state it; and the right group's DROP
is measured against the left group's width, so while the left was a string the drop was measured in
characters against a box in pixels.

`status_bar_layout` now produces both groups as `ui.Button`s, and the draw, the click and the cursor all
consume that one list. `Status_Cell` is gone — a labelled box with its label already placed IS
`button_layout`'s job, and `tag` carries the `Command_Id` as an `int`, so `ui` still names nothing that
lives above it.

**Two corrections the mockup DOM produced, which the prose would not have:**

1. The register said *"the first cell in each group has none"* about the dividers. **Wrong** — the right
   group's leading cell (`Markdown`) carries a `border-left` too, floating mid-bar. The rule is "every
   cell but the bar's very first", which is also simpler to test: a **count**, not a bound.
2. §13's ⚠ — *"`status_cells` guards on `len(out) < 2`… three more cells overflow it silently"* — has
   been **stale since v0.77.0** and survived four re-counts of that document. The fixed-array pointer
   makes an undersized buffer a compile error. It mattered immediately: this change took the cell count
   from 4 to 8.

### Errors replace a modal, which is the point of the rule

§13: *"Errors take the whole bar in danger until dismissed. **Nothing in this app should ever need a
modal dialog.**"* The dialog that rule is aimed at was `report_save`'s `message_error` — a failed save
put up a message box that had to be clicked before anything else could happen. It is now the bar.

**Dismissal is any keystroke or a click on the bar** (Wyatt's call; the spec never says). Cleared
**before** input is drained, not after, and that ordering is the whole subtlety: a `Ctrl+S` that fails
raises the error during that same frame's dispatch, so clearing afterwards would wipe the error the
keystroke just produced and the failure would flash for zero frames.

Only the save failure converts in this batch. The other `[BRACKETED CAPS]` notes stay `.Info` — a sticky
red bar for `[NO MATCHES TO REPLACE]` would be worse than what ships. Converting the rest is owed, one
judgement per message.

### Decisions taken

| | Decision |
|---|---|
| §5 overflow | **`+N` stays**; the mockup's `‹ ›` scrolling rail is not built. |
| §10 columns | **Leave the slack.** Stretching a 4-column CSV across 1280px reads worse, and the 8-40 character clamp already does the useful part. |
| §2 type scale | **Keep the two sizes.** The 13 role/size pairs were largely how §2 separated chrome roles inside one PROPORTIONAL family; C4 killed that. |
| Selection cell | The mockup's `42 selected, 3 lines` in accent, and **the size cell stays** — §13's prose replaces the line count and says nothing about the size. |
| Left-group clicks | `Ln, Col` → Go To Line. The other two have no honest verb. |

### Sabotages

`statusbartest` is a new one-argument mode (in §7's list) with ~37 assertions, and the old metricstest
block moved into it. Four sabotages, one at a time:

| Sabotage | Result |
|---|---|
| Divider on the bar's first cell | 2 FAIL |
| `Saved` given an ordinary drop priority | 1 FAIL (survived to 572px where the others reached 456) |
| Clear the error *after* the drain instead of before | 1 FAIL |
| Shift the left cells' boxes | 1 FAIL |

**The fourth is the interesting one, because it did not fail the way I expected.** Shifting the box
moves the label with it — `button_layout` derives one from the other — so the seam assertion could not
see it and only the absolute-position check did. That is the refactor working: with one producer, box
and label cannot diverge. The divergence that IS still possible is the *draw* reading `c.x` where it
should read `c.tx`, and nothing catches that. Owed.

### What the review found, which is where the value of this batch is

The whole-diff review confirmed the reversal, the buffer bound, the drop maths, the memory handling
and the `tabs_right` fix by re-deriving each — and then broke four things, two of them with probes it
built and ran.

**1. A failed save reached NOBODY on a non-`.Text` tab.** The producer's `doc.kind != .Text` early
return sat *above* the error check, so on Settings or the font page the bar drew nothing — and
`report_save`'s modal was already gone. It is reachable: `request_close_tab` is **not gated on the
active tab** (the rail's `✕`, `.Tab_Close_This` whose own comment says *"a right-click does not
activate here"*, `.Tab_Close_Others`), so a dirty file tab can be closed and saved while Settings is in
front. **An error belongs to the window, not to the document, because the thing that failed may not be
on screen.** `report_save`'s own header has said *"silence here is a data-loss bug"* the whole time.

**2. Deleting every data-safety warning left the suite 37/37 green.** `status_message_run` returning
`""` kills `[RECOVERED COPY]`, `[FILE DELETED ON DISK]`, `[CHANGED ON DISK]`, `[GLYPH CACHE FULL]` and
`[LARGE FILE — unsaved edits are NOT auto-backed up]`. Nothing asserted `L.msg`, `L.msg_x` or `L.warn`:
they are not cells, so the cell assertions could not see them, and they are the part of this bar whose
absence actually costs a user something. **The block this mode replaced at least read the concatenated
string.**

**3. A one-pixel seam, at every scale but the one the test ran at.** The right group stepped by the
UNROUNDED width while `button_layout` laid the box out at the ROUNDED one, and `rnd(a) + rnd(b) ≠
rnd(a+b)`. Since `status_cell_at` returns the first cell containing the point, an overlap makes a
cell's leftmost pixel column dispatch its **left neighbour's** command — on this row that includes a
whole-buffer re-decode and a whole-buffer line-ending rewrite. **Exactly the accident the drop was
moved into the producer to prevent, one pixel wide.** Invisible at `UI_SCALE 1` with an integer
advance, which is where the first version of `statusbartest` ran. Fixed with `ui.snap_w`, and the mode
now sweeps five scales × five fractional advances × every width from 320 to 1600.

**4. A 4 MiB scan back on the drag path, inside the draw.** `doc_sel_line_count` memoised on the range,
and a drag-select changes `hi` every frame — so it missed every frame at up to `STATUS_LINE_CAP`.
`block.odin:709` records that exact scan being **measured at ~3 ms** and removed from that exact path.
Its own `SEL_LINE_CAP` is 256 KiB now, and a selection past it reports bytes and no line count, which
is `doc_cursor_line`'s contract. The memo also gained the buffer length, which its neighbour
`doc_cursor_col` carries and `doc_cursor_line` does not — without it an undo restoring both endpoints
leaves a stale count.

Plus three smaller ones taken: the scrollbar drag had a top y bound and no bottom one, so with §13's
cells flush to the window edge it swallowed the last cell's padding and the error bar's dismissal
target; the view-name indicator vanished when the whole right group dropped, which is when there is
*more* room for it, not less; and three comments claimed a pointer-cursor consumer that does not exist.

Each fix was sabotage-verified on its own: the unsnapped width (1577 overlaps, worst at scale 2.00),
the deleted warnings (2 FAIL), the kind gate ahead of the error check (2 FAIL).

### What is not verified

**The bar has not been seen at 1:1.** The geometry is asserted at the value level and a real offscreen
frame renders clean through `drawcount`, but the computer-use app resolver does not find Newtpad (no
Start-menu entry), so no capture was taken. Colours, the divider's height and whether the bar reads as
crowded are owed to a live pass.

### Owed

- The draw could read `c.x` where it means `c.tx` and no test would notice.
- The remaining `[BRACKETED CAPS]` notices are still `.Info`; several are real failures
  (`[CUT FAILED …]`, `[REOPEN FAILED …]`, `[THEME NOT SAVED …]`) and should probably be `.Error`.
- `.Tab_Close_Others` saves in a loop and each failure overwrites the last, so N failures produce one
  message naming one file.
- §13 wants **mono digits so `Ln 9 → Ln 10` does not shift the row**. Cell widths track label length, so
  it still shifts cells 1–2 and every divider by one advance. A fixed-width slot per numeric cell is the
  fix; not attempted here.
- `status_cell_at` conflates "no cell here" with "a cell whose command is `.None`" — three cells carry
  `.None`, so a tag-identity check passes for them regardless. The overlap sweep uses index identity
  instead, which is what has teeth.
- No pointer-cursor affordance on the cells, though §13 says every cell is clickable.
- §13's "numbers in Neon, words in Argon" stays dead with C4.

## 6db. The cells stop moving, and six notices become errors (2026-08-06, v0.88.0, branch `feat/cell-stability-and-focus-ring`)

What §6da owed, plus a premise failure in the next register item that is worth more than the code.

### The bar wobbled, and cells made it obvious

§13 asks for *"a fixed home for each, so your eye learns where to look"*. **`Col` changes on ordinary
typing**, and while the numbers were printed unpadded one more digit widened cell 0 — pushing the two
cells to its right *and all six dividers* across by an advance. The old single text run had the same
wobble and only ever moved trailing text; turning the group into cells with dividers is what made a
pre-existing defect visible. Numbers are right-aligned in a slot now.

**The floor is the part that took a test to find.** Sizing the `Ln` slot from the document's line count
alone is not stable: `doc_line_count` **grows while the background index runs**, so it re-widened the
cell partway through opening a large file — the same jitter one keystroke at a time, once per digit
crossed. `max(4, digits)` covers 9999 lines outright and only ever grows past that. I reasoned my way to
the document-magnitude version and the assertion rejected it.

The check is an exact equality of every box across caret positions straddling `Col 9/10`, `Col 99/100`
and `Ln 9/10` — not a tolerance, because the value is derivable (HANDOFF §7). Sabotaging the padding
fails it 27 times.

### Six notices become errors

An `.Error` is for *an operation the user asked for that did not happen and cost something*. Six qualify:
the cut whose clipboard write failed (**nothing was deleted, and the user thinks it was**), the reload
that could not read, the copy that was too large (the clipboard still holds something older, which is
the dangerous case), and `keys.txt` / `rules.txt` / a theme that could not be written.

**Everything else stays `.Info` deliberately.** A sticky red bar for `[NO DUPLICATE LINES]` or
`[ALREADY FORMATTED]` would be worse than what ships. The distinction is failure versus refusal or
report, and it has to be made one message at a time — a class rule would sweep up the twenty that are
guidance. The six were rewritten from `[BRACKETED CAPS]` into sentences, matching
`plat.write_error_text`, because the bar is a different surface from the centred transient.

`Tab_Close_Others` reported **one** failure when several tabs refused to close: the App holds one message
and each overwrote the last. It counts them now — and it clones the reason rather than aliasing
`app.notice`, which the next failing iteration frees. **That was a use-after-free in the first version of
this fix, in the same shape §6cz found in the frame loop.** Written down because I wrote it a day after
fixing the other one.

### §18's focus ring is not a polish item, and the register says it is

Checked before building, and it does not survive the check. §18's rule is explicit:

> Applies to: tabs, the `>_` button, caption buttons, menu-bar items, menu rows, palette rows, settings
> rows, find fields and toggles, table headers, the split divider. **If a thing can be reached with Tab,
> it draws the ring.**

**Nothing can be reached with Tab.** `Tab` is bound in exactly two contexts — `.Editor` → `Insert_Tab`
and `.Find` → `Find_Field_Toggle` — and there is no chrome tab order at all. `focus_ring_draw` has one
production caller (`ui_tabs.odin:779`), and `kbd_tab_focus`, the flag gating it, is set only by
`Ctrl+Tab`/`Ctrl+PgUp`/`Ctrl+PgDn`. Its own comment has said so since v0.22.0: *"a stand-in for a real
chrome focus model… when that exists this becomes one case of it."*

So the item as filed — "extend the focus ring past tabs" — would either draw a **second** keyboard
indicator on the four surfaces that already have one (menu rows, palette rows and settings rows all
show keyboard selection as a fill today), or draw an indicator for a state that **can never occur** on
the six that are not keyboard-reachable at all. The blocker is reachability, not drawing, and §18 says
so in the same sentence the register quoted half of.

**Left unbuilt, and put to Wyatt as a scope question rather than silently skipped or silently
half-built.** The real work is a chrome focus model with `Tab`/`Shift+Tab` over rail → menu bar →
editor → find bar, plus `Esc` backing out one level — which §18 also asks for, under "keyboard
completeness", and which is a feature.

### Owed

- Everything §6da owed that is still open: the `c.x`/`c.tx` draw gap, no pointer cursor on the cells.
- `[KEYS.TXT NOT AVAILABLE]` and `[RULES.TXT NOT AVAILABLE]` are precondition failures left as `.Info`;
  they are the closest calls in the twenty that stayed.
- The selection cell still resizes as the selection grows. It is inherently variable and only while
  selecting, so it was left alone; a slot for it would have to be sized from the buffer.

## 6dc. Two commands the palette promised, and two rail bugs from live use (2026-08-06, v0.89.0, branch `feat/reflow-and-unwrap`)

### §16 was never missing — the fourteenth item filed from reading

The register said *"No icon work exists."* The icon shipped in **v0.31.0** (§6at, titled *"Newtpad gets
an icon"*): `src/platform/newtpad.ico` is committed, `tools/gen_icon` generates it, `newtpad.rc` embeds
it as ICON resource id 1 — which is what gives the exe its Explorer and taskbar icon — and **`icontest`
has been in §7's required sweep the whole time**, printing 39 `OK` lines that assert the seven sizes,
the no-scaling rule, the `#F2EBE0` paper, the `#D99B62` caret and the two/three-line rule the entry
called absent. Every sweep since v0.31.0 ran it.

**The evidence was already running.** Before filing anything as absent, grep the mode list for it. What
§16 genuinely still wants is a per-extension *document* icon, which is a different and smaller thing.

### Unwrap and Reflow

§7's palette mockup lists both by name; neither existed. One operation with two settings of the same
dial. Wyatt's two calls: **the column is a setting** (default 80) rather than the view, because wrap has
followed the window since v0.83.0 and a window-relative reflow is not repeatable across a resize; and
**with no selection they act on the paragraph at the caret**.

`reflow_block_start` is deliberately **not** `md_para_bounds`. That proc answers the preview's question
and resolves lazy continuation, because CommonMark says a rendered paragraph swallows it. An edit needs
the opposite bias: never silently merge two things the user can see as separate. A heading, list item,
blockquote, fence or table row ends a run and is copied through byte for byte.

One `doc_replace_range` for the whole region, so a multi-paragraph reflow is **one** undo entry.

### The sabotage found a dead guard I had reasoned my way into

The break decision carried `&& line_cells > ind_cells`, with a comment claiming it stopped a word wider
than the column from breaking forever. **Deleting it left every assertion green** — and the reason is
structural, not a gap in the test: the word is appended *after* the branch unconditionally, so a
continuation line always holds a word by the time the next one is checked and the condition is
invariantly true. A dead check, of the shape `development-loop` §1 lists among the defects that got
through plan review. Removed, with the real explanation in its place.

A second vacuous pass, caught by reading output rather than the verdict: the indent case used a
**four-space** fixture, which `reflow_block_start` treats as an indented code block — so the line was
copied through untouched and *"every line keeps the indent"* was trivially true of one unmodified line.
Two spaces now, with a precondition asserting it broke at all.

### Two live-use bugs, one of them mine

Wyatt, with a screenshot: *"at certain sizes theres a large gab on the left"* and *"when in this exact
size, theres nowhere on the top row that i can grab the window and move it"*.

**The second is a regression from v0.87.0.** `WM_NCHITTEST` returns `HT_CLIENT` below `win.tabs_right`
and `HT_CAPTION` above it. v0.87.0 correctly stretched `tabs_right` to cover the `+N` count — which sits
flush at `limit - over_w`, so `tabs_right` became `limit` **exactly** and the caption region went to zero
width. Before that fix the indicator was unclickable *and* the strip was draggable; the fix traded one
for the other without noticing there was a trade. `TAB_DRAG_RESERVE_96` is subtracted in
**`tabs_limit`** rather than special-cased in the hit-test, so every producer on the rail already
respects it and `tabs_right` cannot reach it by construction.

**The first**: `place` refuses to draw a tab that is not fully inside the strip — rightly, since one
clipped at the left shows a truncated name with no marker — so an arbitrary scroll offset leaves the
straddling tab undrawn and up to `TAB_MAX_W` of rail empty. `tabs_reveal_active` snaps to a tab
boundary now.

**Snapping UP, not down, and the existing test is what established that.** The first version snapped
down and failed *"revealing brings the active tab on screen"*: snapping down moves the strip right,
which pushes the active tab toward the far edge and can put it back past `span` — the reveal then
silently fails on the tab you just switched to, which is worse than the hole. My comment had asserted
the opposite.

### Three more assertions refusing the change, all correct

`menutest` — adding two rows made Edit's longest unbroken run six against §6's cap of four. They got
their own divider, which they earn anyway: sort and dedupe **reorder** lines, these two **rewrap** them.
`settingstest` — the round-trip fixture left `reflow_col` at zero, which the normaliser turns into the
default on load; and its row loop moves the reset-style rows off their defaults so Enter is observable,
with a comment saying *"Two rows"* that is now three. **The count in that comment was load-bearing.**

### Owed

- The `§18` focus-ring scope question is still open (see §6db).
- Everything §6da and §6db owed that is still open.
- A four-space-indented paragraph can never be reflowed: it reads as an indented code block. Correct for
  markdown, arguable for plain prose, and left as the safe default.

## 6dd. The owed status-bar bugs, and two register items (2026-08-06, v0.90.0, branch `fix/owed-status-bar-bugs`)

Everything §6da and §6db left on the Owed list, plus §7's footer and §9's blockquote bar.

### Three bugs that were on a list rather than fixed

**The selection cell resized on every frame of a drag-select**, shuffling the size cell and its divider
the whole time you dragged. Both numbers are slotted now — **floors of 4 and 2 rather than the
document's magnitude**, because the maximum here is the buffer LENGTH and slotting to that would put
eight spaces in front of a three-byte selection in a large file.

**The cells act on click and did not change the pointer.** §13: *"Every cell is clickable. A status bar
that only reports is half a status bar."* Same producer as the draw and the click, so the affordance
appears over exactly the cells that act — including the ones that dropped at this width, which is the
half a hardcoded row test would get wrong.

**Both `ui.Button` draws take the label origin AND the baseline from the producer now.** The status draw
was computing its own `base_y`; equal by construction, and a second place for it to be derived.

### The assertion for the third was itself weak, and the sabotage is what showed it

`main.odin` has **two** `ui.Button` draws — the find bar's action row and the status cells. The first
version of the check looked for `c.label, c.tx,` *anywhere* in the file, so sabotaging the **status**
draw left it green on the strength of the **find bar's**. It counts both now.

That is the second time in two sessions that a source-text assertion was satisfied by the wrong call
site. The pattern is worth naming: **a source check must identify WHICH call it is about**, by matching
enough of the call to be unique, or it is an assertion about the file rather than about the code.

### A use-after-free in a test, found by an exit code

The new palette block reached for `a`, the mode's outer `App` — which `palettetest` destroys ~300 lines
earlier. The mode exited **0xC0000005** with every printed line still reading `ok`. Same shape as the
frame loop's own use-after-free in §6cz, and just as invisible from the verdict; the block builds its
own `App` now. **A mode that crashes has no failing line to grep for — the exit code is the only
evidence, which is exactly why §6bv made them load-bearing.**

### §7's footer is a live form

The mockup renders three runs once a prefix is typed — the prefix in accent, the argument in primary
text, the hint dimmed: `: 124  go to line · type a number`. The legend answers *"what can I type here"*;
once the user has answered that themselves, the footer should say what THIS will do and echo the
argument, so a mistyped number is visible without looking back up at the input. The resting legend is a
named constant so the draw and the test cannot drift into two spellings.

### §9's blockquote bar

Drawn in `Md_Quote` — which is the quote **text's** role, so the bar read as decoration. §9.4 gives it
`border-left: 2px solid #d99b62`, the only `border-left` value in the section. Only the bar moved; the
text stays muted, the same split the bullet glyph already uses.

### Owed

- The §18 focus-model scope question, still open (§6db).
- `[KEYS.TXT NOT AVAILABLE]` / `[RULES.TXT NOT AVAILABLE]` are precondition failures still filed as
  `.Info`; the closest calls among the twenty that stayed.
- A four-space-indented paragraph still cannot be reflowed — it reads as an indented code block.
- Nobody has seen any of this session's visual work at 1:1.

## 6de. The markdown preview, rebuilt against Obsidian (2026-09-03, v0.91.0, branch `feat/preview-obsidian`)

C7 made the preview a pre-release blocker and did not size it. Wyatt's brief, in his words:

> it should look like we ripped the viewport out of obsidian and dropped it into newtpad respecting
> the colors/etc of the theme

and, on Split:

> the scroll is weird, it's blocky… it should be smooth. overall its like a 5 year olds rendition of
> the feature

Spec: `docs/superpowers/specs/2026-09-03-preview-obsidian-design.md`. Plan:
`docs/superpowers/plans/2026-09-03-preview-obsidian.md`.

### The target stopped being a matter of taste

Obsidian is installed on this machine, so `app.css` comes out of `obsidian.asar` (a four-`u32`
header, then a JSON directory; the extraction is eight lines of Python and is in the spec). Every
constant below was read from the stylesheet that draws the thing we are compared against.

**And the target is WYATT's Obsidian, not stock.** His vault's `app.json` has
**`readableLineLength: false`**, so the reading view he put beside ours has no 700px column and no
centring — text fills the pane. A spec written against stock defaults would have specced a narrow
centred column as "matching Obsidian" while the thing being matched was full-bleed. His theme is
`"obsidian"` (dark, stock, no snippets, no font override), so `--font-default` resolves to **Segoe
UI** and the comparison is like-for-like against our own Dark.

### What changed

| | |
|---|---|
| Type scale | Obsidian's 1.618 / 1.462 / 1.318 / 1.188 / 1.076 / 1.0. Ours was 1.85 at the top and 1.0 by h5 — far more contrasty. |
| Heading leading | **Per level** (1.2 → 1.5). It was `line_height()`, the editor GRID's 1.5, so all six sat at one ratio. Tight headings over loose body is most of Obsidian's texture. |
| Rhythm | **Flat**, with one pair rule: 1.0 S either side of every heading, 2.5 S only when it FOLLOWS content. Ours was a graduated ladder per level. |
| First block | No space above it, whatever kind. That generalises what `head_above[1]` hardcoded for h1 alone. |
| Body face | **Segoe UI.** §9.3's serif overruled — C7's named exception. |
| Code | 0.80 S, tables at full body size, both from Obsidian's tokens. |
| Block geometry | One `--radius-s` for both radii (ours were 3 and 6), 24px quote inset, 2px bar and rule, non-square fence padding, real inline-code padding. |
| Lists | The **content** is the anchor and the marker hangs 0.8em off it, which is the reverse of what we did — and the indent moved from the monitor to the text (3ch, then 2.25em). |
| Column | Four states, **Full by default**. §9.3's 72ch is gone. |
| Heading rules | **Dropped.** Obsidian draws none; Wyatt chose it with the two side by side. |
| Fences | Mono face for a lexer-less fence, and ` ```powershell ` resolves at last. |
| Split sync | Interpolates **inside** a block instead of jumping between them. |

### Four things worth keeping

**The sweep's fence diagnosis named the wrong line.** It blamed `fallback_set`, which is real and did
default to `.Body` — and is read at exactly one place, the empty-block height fallback, so setting it
fixes nothing. The face comes from `md_run_set`. The same fall-through also ran `md_inline` over code,
so `**x**` inside a fence rendered as emphasis and lost its asterisks. *Reading a symptom off the
source found the right block and the wrong line.*

**The seam check caught a bug before it shipped.** Taking Obsidian's 20px margin from the pane's true
edge put the content origin 4px left of `x0`, and `md_preview_pos_at` refuses any press with
`mx < x0` — so the first four pixels of every line would have been drawn and not clickable. §9.3's
40px padding had hidden that gate the whole time by being wider than `TEXT_MARGIN_X`.

**`press_route` exists, and it PASSES.** Three preview bugs in a row hid in the frame loop, and each
time the answer was another headless test of a procedure the loop *calls* rather than of the loop's
own decision. The decision is now a pure function with a truth table over every gate — and it is
green at every combination, so the inert preview is **not** in the routing. That is the finding.
`NEWTPAD_PREVIEW_DIAG` is still owed a run and is now looking upstream of the gates.

**Right-click was never built, not broken.** `window_clear_oneshot_presses` takes the right press
whether or not anything read it, and the table header's branch was its only reader in the whole
frame — while the preview's press handling sits fifty lines below the clear.

### The sabotage pass earned most of this batch

Twenty-five defects reintroduced. **Three shipped-looking changes had no assertion at all** and were
found only this way: the fixed-pixel decorations had no value checks (the scale table covers only the
S-derived rows, and the UI_SCALE case asserts they *move* without saying what they are), the list
marker's hang is an `Md_Layout` field `md_metrics` cannot see, and the font reorder would have had no
test at all — every existing font check asks whether the face is *proportional*, which both orders
satisfy.

**Slack hid three more, each the exact size of the defect.** The gap table compares with ±1px and the
thematic break's change is 2px against 1; the same table added `+ hairline()` to its h1 and h2
heights, so removing the heading rule moved them by exactly the tolerance; and it named `hairline()`
as the break's expected height, which is *the test agreeing with the bug*. All three now assert values.

**Five fixtures went quiet rather than red**, which is worse: `mdjointest`'s descent clamped at the
ceiling and saw two blocks instead of three; `mdhittest`'s fixed-offset probes fell into gaps a
shorter h1 opened, so its selection copied `""`; the faces fixture stopped diverging between families
**twice** (inline code shrank, then `.Full` widened the pane) and was fixed by *binding its column*
rather than raising its span count a third time; and the `ui_scale` cache-key case was watching the
list indent, which stopped moving with DPI. Each was fixed by strengthening the fixture, not the bound.

**Two test-harness bugs passed for the wrong reason.** `md_layout_build_for_test` hands
`in_fence = false` unconditionally, so a test asking for a fence body got a paragraph; and
`mdfencetest` never set `g_theme`, so eight tokens counted as "one colour" — which read as broken
highlighting and was an unpainted palette.

### The whole-branch review found three blockers, and all three were mine

An independent reviewer, given the diff and the named risks. It is the reason this shipped correct
rather than nearly correct, and each finding names a failure of my own process rather than an
oversight in the design.

**A fenced block's background painted 222px past the column.** The origin moved to a single producer;
the WIDTH did not follow. Five draws (`.Rule`, both fence caps, `.Fence_Body`, the front-matter card)
still measured from the pane's right edge, plus the table extent clamp. Fixed by handing
`md_block_draw` the column's right edge rather than the pane's, so every one of them follows at once.

**The seam assertion that should have caught it was the producer agreeing with itself.** It compared
`md_content_span`'s output for one state against its output for another — never against anything
DRAWN. The replacement measures the painted band's own pixels and misses by 222px against the defect.
*A seam test has to have the draw on one side of it.*

**The hover control never appeared.** `WM_MOUSEMOVE` updates `window.mouse_x/y` only while a button
is held, so the reveal would have fired on PRESS and then stayed forever — leaving an invisible
86x20 target that silently changed the reader's column on first contact. The comment saying exactly
this sits **twelve lines above** the call site I wrote.

**And `themetest` was red the whole time.** The control used `Text_Dim`, which that mode forbids in
live text at 2.9:1. It was not in the list I swept — which is the trap the register already names, in
those words: *sweep the modes the CHANGE can reach, not the list your batch wrote down.* I wrote a
list in the plan and then swept the list.

Six smaller findings came with them: Copy offered after a bare click (the predicate read the
`md_sel_on` flag rather than asking whether the selection had any WIDTH, then failed with "too large
for the clipboard"); Select All taking the editor from a Split preview's own menu; a missing overlay
guard at the control's click site; a snapped strip box rounded independently of its own cells, on a
path no test reached because every `ui` case used `snap = false` while the product sets it true; a
comment naming a procedure that does not exist; and one claiming "20px on every side" with three
horizontal readers.

**The lesson worth keeping is not any of the six.** It is that twenty-five sabotages, forty green
modes and a spec derived from primary sources still shipped a control that could not be seen and a
band a fifth of a pane too wide — and that the reviewer found all of it from the diff in one pass.
The sabotage step proves an assertion can fail; it cannot tell you the assertion is pointed at the
wrong thing.

### Owed

- **The `NEWTPAD_PREVIEW_DIAG` run.** Still the only evidence that can name the inert-preview bug, and
  now pointed upstream of the gates rather than among them.
- **`W7b`, eased scrolling.** Deferred, not refused. It needs §17's `scroll → 0ms` row amended (C8)
  and §11's Reduce motion setting (`SPI_GETCLIENTAREAANIMATION`) built first, and it should be costed
  only if Wyatt says the pixel sync is still blocky.
- `window.odin` hardcodes three lines per wheel notch rather than reading `SPI_GETWHEELSCROLLLINES`.
  `scroll_delta` is shared with the editor, so it is wider than this batch.
- Images and footnotes remain §9.2 gaps, as `preview-compare.md` §8 says.
- **Nobody has seen any of this at 1:1.** `docs/preview-compare.md` in both applications is the pass
  that decides whether §3's numbers produced the thing they describe.

## 6df. Three known bugs, fixed in the frame loop (2026-12-09, v0.92.0, branch `fix/known-bugs-1`)

Batch 1 of the 2026-12-09 audit (`docs/audits/2026-12-09/`; `README.md` is the merged report): known
bugs 2, 3 and the preview half of 7. All three lived in, or one call away from, main.odin's frame
loop — the one path this environment cannot execute — so most of the work was lifting the loop's
decisions into procs a headless mode can drive in the loop's own order.

### The three bugs

**08-01 (bug 3): an untitled tab that cannot be closed.** `session_restore` `app_add`-ed every tab
and activated one, so the MRU held one slot. `app_close` read "the MRU is empty" as "the strip is
empty" and opened a scratch with N-1 restored tabs still live — and that scratch, now the only MRU
entry, came back on every close. Fixed on both sides, deliberately: restore seeds the MRU with every
restored tab, and `app_close` falls back to a live display neighbour (right, then left) through
`app_activate` before it ever opens a scratch. The MRU is a preference order; the live slots are the
truth. **The seeded order is distance from the active tab, right neighbour first** (active, +1, -1,
+2, …). The first version used display order, so closing tab 7 of 10 after a relaunch jumped to tab
1; distance order makes the first close land where `app_close`'s own fallback would.

**This bug was seen in §6bj and filed as a fixture lesson** — "a fixture where only one tab was
activated grows a third tab on the first close". Session restore builds that shape for real. A
correction pointer is there now. *When a fixture has to be built a particular way to avoid a
symptom, ask whether production ever builds it the other way.*

**CRASH-01 (bug 2): a use-after-free of the active Document.** The loop captured `doc` once. A
middle-click or the close glyph on the active tab freed it inside `tabs_hit_test`, and the same
frame's wheel tick — the wheel *is* the middle button on most mice — ran `doc_scroll` on the freed
box and stored `doc.top` into it. That is GitHub issue #1's stack. Every phase that can close, tear
off or switch the active tab now hands the document back: `frame_tab_strip`, `frame_command`,
`frame_link_follow`, each `@(require_results)`; the wheel is `frame_wheel` so `stalefocustest` can
run strip-then-wheel with whatever pointer the frame holds, checked by **pointer identity**. CRASH-09
(the status-cell and find-bar dispatches skipping the re-read) is the same fix.

Three things came with it. **The palette and history clicks now dispatch `.Palette_Confirm` /
`.History_Jump`**, the commands their Enter keys already ran — and the history click had been calling
`history_activate` directly, past `command_dispatch`'s read-only guard, so a *click* on a history row
rewrote the buffer under the table grid that the *key* was refused for. **`frame_doc_resync`** re-takes
the per-document numbers (`rows/drawn/trows/srows`, the top inset, gutter, `view_cols`, the `h_scroll`
clamp) whenever a phase changes the active document — by pointer *and* `gen`, because a closed tab
and a fresh scratch can share an address. Before it, a frame that switched tabs hit-tested the new
tab with the old tab's budgets for the rest of that frame. **And the call sites are guarded by
source text**, because `@(require_results)` accepts `_ = frame_tab_strip(...)` — the review proved it
by doing it with every test green. `stalefocustest` reads main.odin with comments stripped: every
`frame_*` phase call is `doc = …`, and `command_dispatch`, `link_follow`, `tabs_hit_test` and
`tab_detach` appear in code only inside their wrapper. **The planned context menu is the next
dispatch site and must go through `frame_command` or that check fails.**

**MD-01/02/03 (bug 7, preview half): selecting and copying in the preview.** A drag died on frame 2:
the read-only swallow zeroed the persistent `window.mouse_down` on the press that started the
selection, and the selection was never a drag latch — the §6bu/`col_resize` shape a third time.
`md_sel` is now the seventh `Drag_Latches` field, the swallow leaves the held button to a live
selection, and the editor's drag branch stands aside for it. `frame_press_route` and
`frame_preview_select` are the loop's own calls, and `mdseldragtest` runs them frame after frame on
one `Window`, feeding each frame's swallow into the next — the feedback every earlier one-frame test
could not see. MD-02: `md_sel_text` walked repeatedly under one layout pass, so copy-all aliased cache
slots past ~256 blocks; each walk gets its own pass. MD-03: Ctrl+C on a zero-width selection is a
silent no-op, not a false "too large".

### Two things this batch got wrong

**The seventh latch leaked, and the review found it.** `md_sel_drag` was cleared in one place,
`frame_preview_select`, which runs only under the content gate (`mouse_y >= CHROME_TOP`) — and
`mouse_y` freezes wherever a held drag left it. Release above the content, or switch tabs mid-drag,
and the latch outlived the button; the next press was then not swallowed (the latch is what turns the
swallow off) and fell through to the editor, placing the caret from preview pixels. The other six
latches never had this shape because each is cleared by an unconditional `!mouse_down` check outside
any gate. Now `frame_md_sel_settle` runs at the top of every frame (a release *or a fresh press* ends
the gesture) and `app_activate` drops the latch on the tab it leaves. *Adding a field to
`Drag_Latches` is half of a latch's contract; ending it on every route the button comes up is the
other half, and nothing enumerates that half yet.*

**A commit left `tablegridtest` red.** The CRASH-01 commit renamed the keyboard dispatch to
`doc = frame_command(...)`, which broke `tablegridtest`'s load-bearing source string; the repair
landed two commits later. HEAD was green, so the sweep was too. It was folded back with a rebase and
every commit was then built and run — *sweep per commit when a branch edits strings another mode
reads.*

### Owed

- **The tear-off path and the editor drag branch's `!doc.md_sel_drag` guard have no headless test.**
  `tab_detach` inside `frame_tab_strip` and the editor's selection branch are reachable only through
  the real loop. A live driver is planned (`docs/superpowers/specs/2026-12-09-live-driver-design.md`).
- **MD-04 is still open:** a preview click in a list, quote or fence ignores the block indent and lands
  3–9 characters right. It shows more now that dragging works.
- **CRASH-01 is a confirmed use-after-free, not the proven cause of GitHub issue #1.** The stack
  matches; the `.dmp` is on another machine and has not been opened against this build.
- `frame_doc_resync`'s `gen` half has no test that fails without it (nothing forces `new()` to reuse
  the freed address), and it re-takes the numbers only when the *document* changes — a find-bar click
  that toggles the filter banner on the same document is still one frame stale, as it always was.

New modes, all one-argument and in §7: `mruclosetest`, `stalefocustest`, `mdseldragtest`.

## 6dg. The live driver: keyboard-driving a real, hidden Newtpad (2026-12-09, v0.93.0, branch `feat/live-driver`)

Spec: `docs/superpowers/specs/2026-12-09-live-driver-design.md`. Usage: `tools/drive/README.md`.
Every "this environment cannot inject GUI input" in this file was the reason a class of bug —
the tear-off path, the editor drag guard, every keyboard claim — shipped on reasoning alone. The
driver is the first way to run the *real* frame loop under scripted input and look at the frame it
drew. It is debug-only: everything is behind `when NEWTPAD_TESTS`, and a release exe given `drive`
exits 3.

### How it is built, and why each piece

- **`newtpad drive --pipe <ns> …` + `tools/drive/newtpad_drive.py`.** One JSON line per request over
  `\\.\pipe\newtpad-drive-<ns>`, polled (overlapped) once per frame on the main thread, so a command
  runs *inside* a frame, exactly where real input would be handled.
- **Input is `SendMessageW` to our own window under `g_drive.injecting`.** Same thread, synchronous,
  through the real `wnd_proc` — so keys take exactly the path a keystroke does (`WM_KEYDOWN` →
  key_events, `WM_CHAR` → runes, surrogate pairing, control-character dropping). `SendInput` was
  rejected: it goes to whatever has focus, which is the owner's game.
- **Real input is dropped.** With drive mode on and the flag clear, `wnd_proc` discards keyboard,
  mouse, wheel, activation and drop messages, and `WM_NCHITTEST` answers `HTCLIENT`, so a stray real
  click cannot close, move or resize the window. Modifiers are virtual (`key_ctrl_down` reads the
  driver's state, not `GetKeyState`), and so is the pointer.
- **No activation, ever.** `WS_EX_NOACTIVATE`, `SW_SHOWNOACTIVATE`, `SWP_NOACTIVATE`; maximize and
  caption drags are refused (risk R1: DefWindowProc's loops may activate or track the real pointer);
  minimize is `SW_SHOWMINNOACTIVE`, or nothing when hidden. Every reply carries a
  `foreground_changed` warning if the foreground window is ever ours.
- **Namespaced class and mutex** (`NewtpadWindowClass.drive.<ns>`): a driven instance cannot find,
  or be found by, the owner's running Newtpad — otherwise `newtpad drive x.txt` would hand `x.txt`
  to his instance and exit.
- **Screenshots are captured before Present**, from the back buffer, so a screenshot is the frame
  as drawn even when hidden or occluded, and `type … shot:true` captures the frame that drew the key.
- **The client runs a copy of the exe** from `%TEMP%\newtpad-drive\<ns>\bin`, so `build.bat` is never
  blocked by a locked `build\newtpad.exe`, and copies opened files into the scratch dir first.
- **A virtual clock.** `app_now` reads `vclock_ms` in drive mode, which moves only on `clock` and
  `wait ms`. Two screenshots with no input between them are byte-identical; caret blink, notice
  expiry and the autosave debounce happen only when a script says time passed.

### Safety properties, each with its test and its sabotage

Every sabotage here was run, and judged on its `FAIL` lines; none put anything on screen.

| Property | Test | Sabotage → result |
|---|---|---|
| Real input dropped; no activation; namespaced class | `drivetest` platform part | (first round, T2) |
| Session guard: refuses the known-folder `RoamingAppData\Newtpad` even with `%APPDATA%` faked, `%LOCALAPPDATA%\Newtpad`, the env `%APPDATA%\Newtpad`, case/`..`/8.3 variants | `drivetest` guard part; `selftest.py` refuse (with a FAKE `%APPDATA%`, so a broken guard harms nothing) | drop the known-folder root → 2 FAIL ("the real store (known folder) is refused even with %APPDATA% pointed elsewhere") |
| Clipboard is virtual | `drivetest` sinks; `selftest.py sinks`: `GetClipboardSequenceNumber` unchanged across driven Ctrl+A/C/X/V | bypass the gate → the tripwire fires before `OpenClipboard` instead; 13 FAIL across sinks incl. "pasted 'abc' twice from the virtual clipboard (bytes 3)", `tripped 12` |
| Every modal answered by the oracle or its default, promptly | Ctrl+W on a dirty tab replies in 0.2 s with `events.dialogs[0].answered == "default-cancel"`; queued `discard`/`save_file`/`open_file` | bypass → "events.dialogs[0] = confirm_discard, answered default-cancel -- got []" |
| Shell / process / network stubbed | Open Logs Folder → `events.shell` open_folder; Check for Updates → `events.network` canned; `process_spawn` refused | bypass → "events.shell records open_folder … []", "events.network … []" |
| A bypassed gate is caught without the real call | `tripped == 0` on every run | bypass → `tripped 12`/`17` |
| A second launch in a live namespace exits 2, never `instance_send_open` | `selftest.py second` | remove the refusal → "the second launch exits 2 … (got 0: could not create the pipe)" |
| The virtual clock gates autosave | `selftest.py clock`: 2.5 s real time does not autosave; `clock 2100` does | remove the advance → "clock advance 2100 moves the virtual clock (300)", "…the autosave fires" FAIL |
| A stalled client is dropped at 5 s | `selftest.py stall` | disable the check → the next client gives up at 10 s with "pipe busy"; 3 FAIL |

**How the tripwire works:** each stubbed sink has, right before its real OS call, `if drive_trip(...)
{return <failure>}` — in drive mode a call that got past the stub is counted and *refused*, not
made. So a sabotaged gate fails the test instead of opening the owner's clipboard or a dialog.

### What the first review found, and how it was closed

1. **BLOCKER — side channels were live.** The clipboard, every `MessageBoxW` and common dialog,
   `ShellExecuteW`, the tear-off's `CreateProcessW` and WinHTTP all acted for real; `events` was an
   always-empty placeholder. Closed by the gates above. Routed modals: `message_error`,
   `confirm_question` (the update prompt), `confirm_discard`, `confirm_reopen`,
   `confirm_lossy_encoding`, `file_open_dialog`, `file_save_dialog`; the crash box is forced silent.
   There is no TaskDialog, ChooseFont or IFileDialog in `src`.
2. **UNSAFE — a second same-namespace launch** called `instance_send_open`, which restores and
   foregrounds the first window. Now exit 2 in `main.odin`, plus a tripwire in `instance_send_open`.
   Foreground audit: `instance.odin`'s `AllowSetForegroundWindow`/`SW_RESTORE`/`SetForegroundWindow`
   — unreachable when driven; `window_show`'s `SW_SHOW`+`SetForegroundWindow` — `SW_SHOWNOACTIVATE`
   or nothing when hidden; `wnd_proc`'s `SW_MAXIMIZE`/`SW_RESTORE` — no-op; `SW_MINIMIZE` —
   `SW_SHOWMINNOACTIVE` or nothing; `SetCapture` — skipped; `SetWindowPos` — already
   `SWP_NOACTIVATE`. No `BringWindowToTop`, `SetFocus` or `SetActiveWindow` anywhere.
3. Session guard trusted `%APPDATA%`; now `SHGetKnownFolderPath` + `GetLongPathNameW`, case-folded,
   and refuses `%LOCALAPPDATA%\Newtpad`. A silent client held the one pipe instance forever; now
   dropped at 5 s, and the client says `pipe busy`. `clock`/`wait {frames|ms|idle}` added
   (`wait idle` has its own blockers: `doc_workers_quiet` never goes quiet after an edit with the
   find bar closed, because only an open bar clears `find.dirty`). `drive_count_newlines` replaced
   by `doc_line_at`. Both runners hidden by default.

### Owed

- **T4 — mouse and layout:** `mouse`/`layout` commands and clicking by widget name. Until then a
  Ctrl+click on a link, any drag, and the tab strip's gestures are not drivable.
- **T6 — driven tear-off / multi-window:** tear-off is a recorded no-op; a same-namespace second
  launch is refused, not handed off. The tear-off path (§6df Owed) is still untested.
- **T7 — MCP server and replay/promote** of a transcript into a regression mode.
- Maximize stays refused until R1 is measured.
- The existing sweep modes that test the clipboard (`selalltest` and friends) still write and
  restore the **real** clipboard. Pre-existing; not driven instances, so not gated.

### Traps

- **Never drive a release exe**, and never run a mode against an exe you did not just build: an
  unknown mode falls through to the real GUI. This happened during this round (development-loop §6):
  a relative exe path resolved by .NET into the main checkout ran v0.92.0's GUI for 60 s.
- **A mistyped mode falls through to the real GUI** — the same `case:` trap as §7's arity note. The
  release `drive` arm exists so that `newtpad drive` never does; its cost is that a release Newtpad
  cannot open a file literally named `drive` as its first argument (`.\drive` works).
- **Strays:** `--idle-exit` (900 s) and `--parent-pid` reap most; finish with
  `newtpad_drive.py kill-all` and an empty `list`.

## 6dh. The gutter, Reflow on CRLF, and tail-follow by the view (2026-12-09, v0.94.0, branch `fix/known-bugs-2`)

Batch 2 of the 2026-12-09 audit (`docs/audits/2026-12-09/README.md` is the merged report): the
line-number gutter (07-01/02/03), Reflow and Unwrap on CRLF files (07-04), and known bug 5, a growing
file that did not follow.

### The three fixes and what was actually wrong

**The gutter.** Three separate faults behind "the line numbers are broken".

- *Every number was one low, and line 1 had none.* The walk was seeded from `doc_line_no_at`, which
  answers **0-based** (newlines before the offset), and guarded on `ln >= 1` as if it were 1-based. So
  the top row of a file was skipped and every row drawn was the line above's number.
- *Panned text painted over the numbers.* The horizontal-scroll cover strip was `TEXT_MARGIN_X` wide —
  a width older than the editing gutter that never grew by it — and the numbers were drawn before the
  text, so a glyph panned left of column 0 landed on them. The strip now spans `[0, clip_x)` and the
  numbers draw after it.
- *Numbers vanished for good past 128 KB of new text.* An empty document's index published **no**
  checkpoint, `doc_line_no_at` refuses with none, and `ckpt_adopt` promoted that empty array — so a new
  tab never numbered anything. And `ckpt_repair` only moves and removes entries: an insert widens the
  gap it lands in, and any gap past `CKPT_SCAN_CAP` (128 KB) is a refusal. Paste or tail-append past
  that and every row in it went blank permanently. `ckpt_extend` now gives inserted text checkpoints
  of its own, and measures the whole **gap**, not just the insert (see what this batch got wrong).

`gutter_layout` exists because the gutter had no one producer: the draw, the cover strip, `col_x`'s
family and `doc_view_cols` each derived "where text starts" as margin-plus-something, and the strip
was the one that fell behind. `GUTTER` is the frame's answer, and every consumer reads `clip_x`;
`GUTTER_W` is gone.

**Reflow and Unwrap crashed on any CRLF paragraph with a line after it.** The paragraph walk stepped
to `hi + 1`, which on a CRLF line is the `'\n'` of the pair; the next span then ended one byte before
its own start and `make` was handed `-1`. It steps by the terminator's length now, lines carry their
own terminator through the rewrite, and a caret on a blank or structural line is refused rather than
grown into both neighbours. Reflow on an empty document says *not in a paragraph*, not *already like
that*.

**Tail-follow was gated on the caret.** `doc_absorb_append` moved a caret that sat at EOF and the frame
scrolled to it. So a view scrolled to the bottom with the caret at the top — where opening a file
leaves it — never followed, and a reader who scrolled up to read something was dragged back down on
every append. **Wyatt's decision: follow when the view is scrolled to the bottom**, read from the same
scroll model the scrollbar uses (`doc_max_top`, `doc_filter_max_top`), so it holds with wrap on and in
the filter view. **And his second: a `Following` cell** in the status bar while that is happening, so a
view that moves on its own has a visible reason. It shows only on a grown file taller than the view,
in the ordinary cells' colour (§13 gives colour to the selection count and `Saved` only), and a click
scrolls one page up — the same command Page Up runs in that view — which unpins and so is the "stop
following" control without a mode of its own. Neither §13 nor §6da/§6db names a better verb.

`doc_merge_disk_change` exists so the test drives what the loop runs: the watcher's
modified/append/reload decision moved into it **verbatim**, with only the pin read before and applied
after. `tailfollowtest` never calls `doc_tail_follow` directly, so a merge path that forgot it fails.

### An append no longer restarts the search

Restarting cleared `current` and `jumped`, so the next merge re-selected the caret-nearest match and
scrolled to it, and it emptied the filter list — which on a file over `SEARCH_SYNC_MAX` showed the
unfiltered document until the worker caught up. Now:

- **Literal**, query without a `'\n'`: drop the matches on the old last line and resume from its start.
  That equals a fresh search by argument — the literal scan does not depend on block boundaries, a
  match that cannot span a newline and was not found before lies wholly on that line, and every
  whole-word judgement the append can change is for a match on it — and `tailfollowtest` asserts the
  equality, list, count and cap flag, at the seam.
- **Regex, or a literal query holding a `'\n'`** (`find_open` seeds the query from a selection): the
  argument fails — `o\nb` starts lines above the resume point, and regex results depend on where its
  blocks fall (09-01), which a buffer that crosses `SEARCH_SYNC_MAX` by growing even splits differently
  from byte 0. These **re-run from the top behind a hold** (`Find_Hold`): the published matches, the
  current one, the selection, the filter list and its top row stay exactly as they are until the new
  set is complete, then are replaced in one merge that keeps the current match and the top row by
  offset. Equal to a fresh search because it is one. An append during a held re-run is applied after
  the release, so a file that grows faster than it can be scanned still shows a complete answer
  between re-runs rather than never finishing.

### What a reload keeps, and what it drops on purpose

A reload (BOM, UTF-16, CP1252, any rewrite) rebuilds the Document, and on a tailed log that is every
second. It keeps the find bar's settings and re-runs the search without the auto-jump, making the old
current match current again by offset; the filter view and its top row; horizontal scroll, the view's
size, the tab's `gen` (the watcher matches reports by it), `tail_grown`, and the pin. **Bookmarks are
kept all-or-nothing**: only when the new text is byte-identical to the old from offset 0 through the
end of the last bookmarked line, compared directly and capped at 4 MB (`RELOAD_BOOKMARK_CAP`). Undo
history is dropped: it describes a buffer that is gone.

### What this batch got wrong

**The seam test could not fail.** The first `tailfollowtest` had no match on or after the line the
extension resumes from, so deleting the trim that drops and re-finds those matches left it green. It
now asserts extension == fresh search for a match on the old last line, a match completed across the
old EOF, whole-word at the seam, case-insensitive, blank-line appends, forty log lines arriving seven bytes at a time, the
100,000 cap reached during an extension, regex across lines (plain and filtered), and a literal
newline query — the last one only after the first fixture for it also passed under sabotage, because
the scan's newline tracking lags `len(query) - 1` bytes and happened to cover it.

**Bookmarks were kept by byte offset.** The first version kept any bookmark still preceded by a
`'\n'`. After a rotation or a same-length rewrite that is a confident wrong answer — the offset is a
line start of a *different* line. It is the all-or-nothing prefix rule now.

**The regex extension returned a wrong match list**, and the argument above shows it could not have
been fixed by resuming further back. **`ckpt_extend` measured to the end of the insert, not the gap**,
so three 60 KB pastes at the top each passed the early-out and together blanked the numbers.
**`find_detach_view` restarted a finished search whose worker was already joined.** **The `Following`
cell took Accent**, which §13 gives to the selection count.

| Sabotage | Result |
|---|---|
| Remove the trim at the resume line | 6 FAIL (`lastline`, `word`, `nocase`, `blank`, `trickle`, `cap`) |
| Let regex resume like literal | 4 FAIL (`regexnl` `[11]` vs `[3, 11]`, `regexnlfilter`, both hold checks) |
| Ignore a `'\n'` in a literal query | 1 FAIL (`literalnlword`: `[2]` vs `[]`) |
| Re-run without the hold | 3 FAIL (no hold; rows/top/current moved; top row 0, current -1 after) |
| Bookmark compare always true | 1 FAIL (the rewritten file keeps `[386]`) |
| `find_detach_view` requires a live thread | 1 FAIL (current 3 → 0 after a restart) |
| Gap early-out back to insert-only | 2 FAIL (`paste 2`: 33 blank; `paste 3`: 95 blank) |
| `Following` in Accent / no taller-than-view gate / `.None` command | 1 FAIL each |
| Reflow on empty back to `.Unchanged` | 2 FAIL |

### Owed

- **Regex on a big tailed file re-runs the whole search on every append.** Correct and still on
  screen, but a scan per append; a resumable regex needs 09-01 (regex matching per block, not per
  line) fixed first, and **09-01 is a separate open HIGH**.
- **A scan still running on a mapped (≥ 16 MB) file restarts on the first growth**: the worker holds
  a view of the mapping, so `doc_detach_mapping` has to stop it. Only a finished search survives.
- **The `Following` cell's deviations:** §13 does not list it; there is no pointer cursor on any cell
  (§6da); and lost bookmarks raise **no notice** — none exists, and `doc_merge_disk_change` has no App.
- **`GUTTER` is a frame cache.** `col_x` reads it, so anything that changes `TEXT_MARGIN_X` (a DPI
  change) is stale until the next `doc_update_gutter`; `render_frame` calls that first, which is why it
  holds. It starts at the 96-DPI margin rather than zero for headless modes that never run a frame.
- **The block-read branch will rewrite `doc_absorb_append`'s verification.** It must keep calling
  `find_absorb_append` and must not move the caret — following is `doc_tail_follow`'s decision now.

## 6di. The grid's CSV data-loss fixes (2026-12-09, v0.95.0, branch `fix/table-csv-data-loss`)

Task S1 of `docs/superpowers/specs/2026-12-09-file-type-design.md`, the prerequisite for sniffed CSVs
entering the editable grid: audit 11's T-01, T-02, T-03, T-08 and T-13 (`docs/audits/2026-12-09/README.md`
is the merged report), plus what the review of the batch found.

### One grammar, structurally

**T-01 was two parsers disagreeing.** A cell's value came from `csv_fields` (a quote opens only at a
field's first byte) and its byte range from `csv_field_ranges` (a quote anywhere toggles). On
`5" pipe,steel,3` the value was `steel` and the range was the rest of the line, so a click and a
click-away replaced `steel,3` with one cell. Fixing either parser to match the other leaves two
encodings of one grammar that will drift again. `base.csv_next_field` is now the only one: it returns
each field's raw span with its flags (`quoted`, `open`, `trailing`, `cont`), the value is derived from
that span, and `csv_fields`, `csv_field_into` (sort, filter) and the editor's spans are thin views over
it. Agreement is not checked into being; there is nothing left to disagree.

**The no-op commit (T-02).** Every click-away used to commit: modified flag, undo step, quoting
stripped. `table_edit_commit` now compares the edit buffer to `table_edit_orig` and writes nothing —
no modified flag, no undo step, no revision bump — when they match. **Quoting is preserved**: a field
that was quoted is written back quoted (`force_quote`). Re-serialising an *unedited* value does not
always reproduce its raw bytes, in two cases: trailing bytes after a closing quote (`"b"x` has value
`bx` and re-serialises as `"bx"`), and a stray quote in an unquoted field (`5" pipe` re-serialises as
`"5"" pipe"`). Both are safe only because the no-op guard never re-serialises an unedited cell; an
edited one is rewritten in canonical form, which is the user's change.

**T-03's real extent.** The spec's one-liner (run `table_sort_shift` when a filter is live, not only a
sort) was necessary and not sufficient. Tracing every writer of the shared `offs` found two more:
clearing the sort under a live filter cleared the filter's offsets too and blanked the grid, and a
commit that moved the edited row did not re-apply the filter. **T-08**: Undo/Redo work in the grid
whenever no cell is open (`table_undo_allowed`, read by both the dispatch guard and Edit > Undo), and
since this review they **re-derive** the sort keys and the filter's unticked values over the restored
bytes instead of dropping them (one filter pass). When either cannot be re-applied the notice names
which and why — over `TABLE_SORT_MAX` rows, no rows, or (filter only) **its column is gone**: an undo
that removes the filtered column drops the filter instead of leaving a grid with every row hidden.
**T-13**: any row of a line over `RENDER_LINE_CAP` refuses, with a notice.

### Multi-line records (the review's blocker)

The grid draws one row per physical line, so a quoted field holding a newline (`a,"line1\nline2",c`)
spans rows. The batch refused the *first* line's open field and left the continuation lines editable:
editing `line2",c` as a row rewrote the record. **A row that begins inside a quote opened earlier is
now refused** (`[THIS ROW CONTINUES A MULTI-LINE RECORD - edit it in the text view]`), by click and by
Tab alike (Tab now shows the click's notice for every refusal; it is the only key that opens a cell).
Continuation rows still draw as separate rows with the stray quote visible — grouping them is owed.

Knowing whether a row begins inside a quote needs every byte before it. `base.csv_scan` is a streaming
state machine over the same grammar (`csv_line_ends_in_quote` is the reference built on
`csv_next_field`, and a property test holds the two equal at every line start and across any resume
point). `Table_Quote_Scan` caches the state at 256 KiB checkpoints plus a front; a write at `at` drops
everything past `at` (`table_quote_invalidate`, called from `pt_edit_replace`, `apply_snapshot` and
`doc_index_start`, so edits, undo, redo, reload and append all reach it). **The bound is Shape A
honoured**: one click may extend the scan by at most 16 MiB (`table_quote_step`) and answers
`Pending` (`STILL CHECKING`) if it does not reach the row; past 256 MiB (`table_quote_cap`) it answers
`Unknown` and refuses. It never guesses "not in a quote". **Measured** (csvedittest's cost line, 32 MiB):
755 MiB/s in an `-o:speed` build, so a step is ~21 ms of a click; 156 MiB/s in debug (~103 ms). An ask
behind the front re-reads at most one stride: 0.33 ms release.

### The pending-edit rule

An open cell is **committed** (`table_edit_settle`) before save and save-as (`save_checked`), close
(`close_needs_prompt` — so a clean tab with typed text now asks), tab switch (`app_activate`, every
route), tear-off (`tab_detach`), window close and GPU loss (`app_settle_cell_edits` before the
session write), reopen-with-encoding, the Reload command and Format Document. View switches and the
wheel already committed. **An external change to the file commits too** (`doc_take_disk_change`,
before the detach and the merge): typed text makes the tab modified, so the merge takes its modified
branch — the buffer is left alone, an append is *not* absorbed, `disk_changed` is set and the user
chooses; an untouched cell just closes and the append is absorbed or the rewrite reloaded as before.
(The first version of this batch *cancelled* here on an unmodified tab, which threw typed text away
on every append to a growing CSV — the second review's blocker.) Escape is the only cancel. The idle
session autosave deliberately does not settle: it would close a cell under the user's typing. Before,
Ctrl+S saved without the edit and closing a clean tab dropped it.

`table_view_reset` drops a filter then a sort with no filter pass; the old pair re-applied the filter
over every row and then threw it away (counter `table_filter_passes`, asserted zero on six paths).

### What this batch got wrong

- **`ce_edit`'s assertion was self-referential**: it checked that only the returned span changed, which
  any span passes, T-01's whole-line one included. It now names the field's raw text.
- **The spec's T-03 one-liner was incomplete** (above).
- **The continuation-line hole**: the open-field refusal looked at one line and the record spans several.
- `tablecellstest` part 5 compared the three views with each other, which cannot fail once they are one
  iterator; it now compares each with fixture values.

| Sabotage | Result |
|---|---|
| No continuation refusal | 8+ FAIL (repros A and B, rows after a record, invalidation 1) |
| `table_quote_invalidate` returns at once | 4 FAIL (edit above, text edit, undo, redo) |
| No invalidation in `apply_snapshot` | 2 FAIL (undo, redo) |
| Cap answers Known/not-in-quote | 2 FAIL (both rows past the cap open) |
| No settle in save / close / switch | 4 / 2 / 1 FAIL |
| Undo predicate without `!table_editing` | 3 FAIL (menu row, chord, key path) |
| `table_view_reset` back to sort-then-filter | 7 FAIL (one pass on each of six paths; undo 2) |
| `table_undo` does not re-derive | 5 FAIL |
| Drop trailing bytes in `csv_field_value` | 2 FAIL (`tablecellstest` fixture) |
| Base: `Quote_Seen` `"` → `Unquoted` | `test_csv_scan_property_carry` fails |
| Disk change back to cancel-on-unmodified | 5 FAIL (typed + append; typed + rewrite) |
| `table_quote_invalidate` keeps checkpoints within one stride of the write | 2 FAIL (quote typed above a checkpoint; quote deleted) |
| No `table_quote_invalidate` in `doc_index_start` | 2 FAIL (fault recovery zeroes a record's closing quote) |
| `table_filter_open` accepts a column no row has | 3 FAIL (undo drops the column: grid empty, no notice) |

The second review also found **no fixture had ever crossed a 256 KiB stride**, so no checkpoint
existed in any test and keeping a stale one passed everything; `csvedittest` now builds a 600 KB file.
The `doc_index_start` invalidation looked redundant with `pt_edit_replace`'s and is not:
`doc_recover_from_fault` changes bytes without an edit. It is reached through a real SEH-caught fault
on test memory (`plat.seh_test_region*`, test-only), not a simulated one.

`tablesorttest` is unchanged by it: 1 key 374 → 379 ms, 2 keys 559 → 561 ms (debug, 100k rows).

### Owed

- **T-05**: the column count is still sampled from 500 lines; wider later rows are not drawn or editable.
- **`lex_delimited` still has its own quote handling** — a third encoding of the grammar, for colouring.
- **Grid row grouping for multi-line records**: continuation rows refuse but still draw as rows, and
  sort/filter treat each physical line as a row.
- Records past 256 MiB cannot be edited in the grid at all; a background scan could lift that.
- The idle autosave writes a session that lacks an open cell's text until the cell is committed.
- **After an edit near the top of a very large file, reaching a far row costs several `STILL CHECKING`
  clicks again**: the write drops every checkpoint past it, and only clicks extend the scan (16 MiB
  each). A background scan would remove this.
- A sort key on a column an undo removed is kept (it sorts every row as empty, i.e. file order);
  only the filter is dropped with a notice.

## 6dj. A larger file is not an append: stamps by identity, verified absorbs, save-abort (2026-12-09, v0.96.0, branch `fix/disk-change-verify`)

The block-read spec's **T2 and T3 only** (`docs/superpowers/specs/2026-12-09-block-read-source-design.md`),
which fix audit findings on *today's* storage — the mapping stays. Findings: 06-01, 06-03, 06-05
(detection half), 06-06, 06-07, 06-09 of `docs/audits/2026-12-09/06-platform.md`; the merged report
is `docs/audits/2026-12-09/README.md`.

### What was wrong

**06-01 (rated CRITICAL by the verification pass, `14-verification.md`): size growth alone was treated
as an append.** `doc_absorb_append` checked UTF-8/no-BOM, `pt.length == disk_stamp.size` and
`new > old`, then read `[old, new)` and appended it. Another editor inserting `beta\n` into
`alpha\ngamma\n` grows the file too, and the tab silently became `alpha\ngamma\namma\n` — not marked
modified, so the next edit and save wrote the splice over the other program's file. Any in-place
save, `git checkout`/`git pull`, or a tool that rewrites and grows a status file took this path.
Nothing in the tree compared a single byte of the old prefix, and the stamp could not tell "the same
file, grown" from "a different file renamed over it".

**06-03: the stamp was taken after the read**, so an append landing in between was counted by the
stamp and missing from the buffer: the watcher saw no change and the lines never showed (measured
2 opens in 300). **06-07:** the small-file read went through `core:os`, whose share mode has no
`FILE_SHARE_DELETE`. **06-05:** `GetFileAttributesExW` stats a symlink, not its target (size 0, never
changes). **06-06:** a mapped-read fault during save was zero-filled, written and reported as success.
**06-09:** `detect_line_ending(doc.original)` was the one unguarded read of a mapping.

### What changed

- **`File_Stamp` can carry the file's identity** — volume serial and the 128-bit `FILE_ID_INFO` id
  (64-bit index fallback). **`file_stamp_same`** compares IDs only when both sides have one; the
  watcher asks it through `watch_stamp_changed`, never `==`.
- **The poll stays a cheap stat; the ID is taken through a handle only where it is needed.**
  `file_stamp` is `GetFileAttributesExW` again (size + mtime, no handle of ours, no ID).
  `file_stamp_id` opens a `FILE_READ_ATTRIBUTES`, share-all, `FILE_FLAG_BACKUP_SEMANTICS` handle and
  is called (a) at open/reload — `File_View.stamp`, through the read's own handle; (b) inside
  `doc_absorb_append`, on the handle it reads with anyway; (c) once after a save; (d) once per restored
  dirty tab; (e) by the watcher's `watch_poll` **only after the cheap stat has already seen a
  change**. The exception is a **reparse point**: `GetFileAttributesExW` reports a symlink's own size
  (0) and mtime, which never change when the target grows, so a path whose attributes say
  `REPARSE_POINT` is stamped through the handle on every poll (06-05's detection half).
  The first version of this branch put the ID on every poll, and the review measured what that cost:
  see the lock-window table below.
- **Stamp before the read.** `File_Reader` (open share-all, stamp, positioned reads, stamp, close) and
  `file_read_snapshot`: S0, read exactly `S0.size`, S1; accept if same ID, no shrink, full read;
  retry three times, then keep what arrived with `size = n` so the next poll must differ. The mapped
  path stamps before `CreateFileMappingW` and re-checks after (truncation is impossible from then on).
  `File_View.stamp` is what `doc_open` adopts; the post-read stats in `doc_open` and
  `doc_reload_forced` are gone. `file_reader_open` closes a handle whose stamp failed itself rather
  than handing it back for every caller to remember — `file_open_readonly` used to return on
  `!s0.ok` with the `GENERIC_READ` handle open, and a leaked handle fails every rename-over of that
  file (error 5) for the life of the process.
- **No session format bump.** The store is format 6, byte for byte what v0.94.0 writes and reads.
  The first version of this branch added the volume and ID as format 7 *ahead of the path*, and an
  older build reading that takes `<vol> <id> <path>` as the path: clean tabs silently vanish, dirty
  ones restore under a bogus name, and the old build then rewrites the store without them. Instead
  `session_restore_stamp` reads the live identity once per restored dirty tab and adopts it **only
  when the file's size and mtime still equal the recorded stamp**; a file that changed while Newtpad
  was closed keeps the recorded, ID-less stamp (adopting the new file's ID would vouch for bytes the
  buffer never saw), the watcher reports the size/mtime difference, and the identity gate answers
  "cannot tell" exactly as it did before IDs existed.
- **`doc_absorb_append(doc, now: File_Stamp)`** — the identity + prefix rule:
  1. *identity*: the watcher's stamp, the read handle's S0 and `disk_stamp` must be one file when IDs
     are known (catches atomic-rename saves, checkouts, rotate-by-rename);
  2. *prefix*: the disk's `[0, old)` must still be the buffer — **in full up to
     `VERIFY_FULL_MAX` = `FILE_MMAP_THRESHOLD` (16 MB), i.e. every document the open copied**, in
     256 KB chunks; above it the 64 KB head, 64 KB tail and eight 16 KB samples at
     `(L - 16K) * i / 9`; all through the handle the new bytes are then read from;
  3. read `[old, now.size)`, S1 must be the same file and no smaller; `disk_stamp = S0` with
     `size = old + taken`, set inside absorb (the merge no longer overwrites it).
  It still calls `find_absorb_append`, still does not move the caret, and the pin/follow logic stays
  in `doc_merge_disk_change`; v0.95.0's `doc_take_disk_change` (settle → detach → merge) is the
  frame loop's entry and the tests' (`dm_merge` calls it with `watch_poll`'s stamp).
- **A mapped original is never its own witness.** It is the file's pages, coherent with every write,
  so `pt_read` vs disk compares the file with itself; and `doc_take_disk_change` detaches *before* the
  merge, after the change, so the private copy is no better. `Verify_Snap` captures the same regions
  at open (through `safe_copy`): **256 KB per mapped (≥ 16 MB) document**, one allocation, at most
  1.6% of the file; the tail region moves with each absorb; it is freed once the original no longer
  aliases the file (detached, or after a save, which puts a new file object at the path).
- **The save's stamp records the size Newtpad WROTE**, with the mtime and ID read back. It used to
  read the whole stamp back after the commit, so a line another program appended in that gap was
  counted by the stamp and missing from the buffer: never shown, and erased by the next save (the
  06-03 shape on the save side). Now the next poll sees a larger file and the merge absorbs it.
- **Save aborts** with `Write_Error.Source_Changed` ("The original file changed on disk while saving …
  Nothing was written; use Save As.") when the piece tree faulted during the stream — after the loop,
  **before** `atomic_write_commit`, flag peeked not taken. **The autosave keeps the last good
  backup** (`Document.backup_slot`, see `session_keep_backup` for the position cases) and the
  hand-over refuses.
- **06-09:** the mapped branch's line ending comes from the guarded head copy.
- **A short or mistyped test mode no longer opens the GUI** (debug builds; `mode_precheck`). Before
  any arm runs, the argv is checked against the dispatch arms, read from `test_modes.odin`'s own text
  (`#load`): a known mode below its arm's `len(os.args) > N` guard prints its `MODE_USAGE` line and
  exits 2; a name that is not an existing path and looks like a mode (ends in `test`, or within two
  edits of one) but matches no arm prints "unknown test mode" and exits 2. `modeguardtest` fails on a
  guarded arm with no usage line, on a guard the scan cannot read, and runs this exe as a child to
  prove `sessionlosstest` (no file), a misspelling and `<file> findtest` (no query) exit 2 within 2 s.
  Three GUI fall-throughs on 2026-12-09, two with a window on the owner's screen.

### Measured

**The poll's lock window** (`newtpad stamplockprobe`, measurement, exempt from `mode_done`). A second
process (`fsmutate move_loop`) renames a copy of the file over it 3000 times — `MoveFileExW
REPLACE_EXISTING`, which fails with error 5 whenever someone has the file open — while this process
stats the path in a tight loop. `move_loop`'s copy keeps size and mtime, so the poll's baseline still
matches: the steady state of a watched file that has not changed. Four runs (debug ×3, `release tests`
×1), failures out of 3000:

| Stat in the loop | Failed rename-overs |
|---|---|
| old stat — `GetFileAttributesExW`, no handle (the pre-branch poll) | 81 – 198 |
| before — `file_stamp_id`, a handle per call (this branch's first poll) | 229 – 468 |
| after — `watch_poll` (cheap stat; handle only after a change) | 60 – 185, 0 handles opened |

The review measured 136–137 / 409–500 on its machine; the ratio (about 3×) reproduces. A tight loop
is the worst case — the real poll runs once a second — so read the rows against each other. The
"after" row is the old stat's window: the poll opens nothing until a file has changed, and then once.

**The cost of a full verify at 16 MB** (`diskmergetest`'s `dm_verify_cost_part`, printed, not gated):
**about 10 ms** (10.2–11.3 ms, `release tests` build; ~50 ms debug) for a plain append to a
16,770,000-byte copied document, warm cache — identity, the full chunked compare, and the read.
Separately, **the first open of the file after another program wrote it costs 36–44 ms** on this
machine, which is real-time AV scanning a modified file; any absorb pays that, before and after this
branch (the old absorb opened the file to read the appended bytes). The verify runs only when the file
GREW and at most once per watcher poll (`WATCH_INTERVAL_MS` = 1 s), however often the file grows,
because the poll coalesces growth. So a busy log just under 16 MB costs ≤ ~1% of the main thread in an
optimized build, and the hitch is under one 60 Hz frame. **The incremental verify was therefore not
built.** It would not have been much cheaper anyway: soundness needs every disk byte of `[0, old)` read
again each time (a same-ID rewrite can change any of them), so a running hash of the buffer saves only
the `pt_read` and compare half. Off-thread verification is the real lever if this ever matters.

### The honest limit, by storage class

- **Copied (< 16 MB, local fixed drive): no gap.** Every byte of the old prefix is compared on every
  growth. The review's repro — 2.5 MB, one byte changed between samples 4 and 5 by a same-ID in-place
  rewrite that also appends ten lines — is now refused and reloaded, and the edit + save that follows
  keeps the other program's byte (`dm_stale_middle_part`, at 2.5 MB and at 16,770,000 bytes).
- **Mapped (≥ 16 MB, local fixed drive): sampled, against the open-time witness.** A same-ID in-place
  rewrite that changes only bytes between the samples and grows the file passes the verify. The
  FIRST growth after it is still handled correctly *for the visible text*: `doc_take_disk_change`
  detaches (a private copy of the file as it now is, change included) and the absorb appends the new
  tail, so the buffer matches the file and the index is rebuilt. But **undo history recorded before
  it still references the old bytes' offsets and now sits on changed ones** — an undo past that point
  can put text back that matches neither version. **After that the document is private**, and a
  second such change between samples is absorbed against private, stale bytes: the tab shows the old
  middle, is not marked modified, and the next edit + save writes the stale region over the other
  program's change — the outcome the copied class just lost.
- **Copied off a non-fixed drive above 16 MB (network, removable): sampled, and private from the
  start**, so it has that stale-region-then-save outcome on the first such change. (A full compare
  there would re-read the whole file over SMB once a second.)
- Both sampled classes need an in-place, length-preserving edit in an unsampled gap *plus* growth:
  inserting or deleting anything shifts every later sample and is caught. The block-read spec's work
  (T6's stride hashes over a held-while-reading source, T7's pin, T8's swap) is what closes it;
  nothing on today's storage does.

On today's mapping the vacuous compare would still have produced the file's bytes for a same-ID
rewrite (coherence + detach); what it gets wrong is the *decision* — absorbing and keeping derived
offsets instead of reloading. `dm_mapped_rewrite_part` asserts the decision (`appended == 0`). Under
T8's file source cached old blocks sit beside fresh ones and the same compare is a splice; the witness
is built now so that swap inherits it.

### Tests and sabotages

`diskmergetest` (one argument, exits non-zero, needs `NEWTPAD_SESSION_DIR`, ~6 s) drives every
external change through a **second process** (`fsmutate`, via `plat.process_run_wait`; ops outside
`FSMUTATE_OPS`: `move_from <path> <src>` — rename-over, new ID — `rewrite_from <path> <src>` — in
place, same ID — and `move_loop <path> <n>`, whose exit code is a count, for `stamplockprobe`) and
then the frame loop's own `doc_take_disk_change` with `watch_poll`'s stamp. `diskstamptest` covers
restore's identity adoption (unchanged → the live ID; changed while closed → unknown, and the poll
reports it), the poll opening no handle on an unchanged file and exactly one after a change, a golden
line read by v0.94.0's grammar (header `newtpad-session 6`, `split_n(…, 15)`, path = `parts[14]`), and
a symlink (Developer Mode allows unprivileged symlinks here; elsewhere it prints `SKIP … NOT RUN`).
`watchtest`, `blocktest` and `csvedittest` moved to the new absorb signature. Every sabotage below was
applied, built (exe timestamp checked), run, read, and restored:

| Guard | Sabotage | FAIL lines |
|---|---|---|
| Full compare to 16 MB | `VERIFY_FULL_MAX :: 1 << 20` | `the growth is refused … (appended 100)` and `after an edit and a save the file is the other program's bytes plus the edit (byte 1241807 on disk: "8", theirs "Z")`, at 2.5 MB and just under 16 MB |
| Cheap poll | `watch_poll` stats through `file_stamp_id` | `ten polls of the unchanged file: no change, 10 handle opens (want 0)` |
| Reparse → handle | drop the `REPARSE_POINT` branch | `the link's stamp is the target's size (0, want 4)`, `an append to the target changes the link's stamp (0 -> 0)` |
| Handle leak | the pre-fix reader + `if !rok \|\| !s0.ok {return}` | `fsmutate move_over … code=5`, `a second process renamed a file over it afterwards (no handle was leaked)` |
| Restore adopts | skip the adoption | `unchanged since the session was written: the live ID is adopted` (+2) |
| …only when unchanged | adopt whenever the file exists | `changed while closed: the recorded stamp is kept, identity unknown` |
| No format bump | write `newtpad-session 7` | `header: "newtpad-session 7"` |
| Save stamp = written | keep the read-back size | `the stamp records the 13 bytes Newtpad wrote (says 40)`, `the merge absorbed the line (appended 0)` |
| Witness tail copy | skip the copy only | `the witness's tail is byte-for-byte the file's last bytes`, `the second plain append … (appended 21)` |
| Identity gate | `if !same` never returns | `the buffer is the new file, by a reload (appended 100)` (now on a mapped 18 MB file: a copied one is caught by the full compare too) |
| Pre-check usage table | drop `colperftest`'s line | `colperftest: arm guards on 3 arguments but MODE_USAGE has no line for it` |
| Pre-check name rule | treat everything as mode-like | `a file name that does not exist yet passes (the GUI creates it)` |
| 06-03 | return S1 (stamp after the read) | 3 FAIL (`8 bytes, stamp says 25`; merge reloads, appended 0) — first round |
| Prefix check | drop `doc_verify_prefix` | 5 FAIL incl. `"alpha\ngamma\namma\n"` — first round |
| Vacuous compare | mapped doc uses `pt_read` | 1 FAIL (mapped rewrite absorbed) — first round |
| Save abort | skip the check | 3 FAIL (file became `edit \0\0…`) — first round |
| Backup keep | write regardless | 2 FAIL (backup and restore `GOOD LATER \0…`) — first round |
| Hand-over | no refusal | 1 FAIL — first round |
| 06-09 | `detect_line_ending(doc.original)` | 1 FAIL (CRLF read from the mapping) — first round |

**Not sabotaged in the loosening direction: the pre-check's end-to-end child cases.** A pre-check that
lets `sessionlosstest` through makes the child fall through to the real window, which would sit on the
owner's screen for the 2 s timeout. The stricter-direction sabotage above and the pure-decision checks
are what was run.

### Deviations from the spec

- No `doc_disk_change` extraction: v0.94.0's `doc_merge_disk_change`, now wrapped by v0.95.0's
  `doc_take_disk_change`, is that seam.
- **No session format 7** (spec §4 asked for it); see above for why, and for what restore does instead.
- **The poll is not the spec's handle stat** (§4 "The stamp"): measured to widen the rename-over
  window about 3×, so the handle is taken only where the ID is needed.
- Samples are 16 KB, not 64 KB strides, and the full compare reaches 16 MB rather than 1 MB. Save
  offers Save As in its message only — `report_save` is in `commands.odin`.
- "Source changed during the stream" means a fault on today's storage; an in-place overwrite of a
  mapped file mid-save is undetectable until T6.

### Owed

T4–T9 of the block-read spec: `base.Source` over the mapping (T4), `File_Source` — **open only while
reading, per Amendment 1** (T5) — stride hashes and sampled-stride verification (T6), the pin to a
private spool (T7), the swap (T8), and deleting the SEH shim (T9). Those close the sampled classes
above; until then a mapped or non-fixed-drive document over 16 MB has the stated limit. Also: saving
*through* a symlink still replaces the link (06-05's other half); `Source_Changed` has no Save As
action of its own; a full verify runs on the UI thread (≈10 ms at 16 MB, optimized) — off-thread is
the lever if a measurement ever asks; the pre-check does not see an arm whose arity check lives inside
its body, nor a misspelling more than two edits away that does not end in `test`.

## 6dk. The live driver, T4: mouse, `layout`, a virtual clipboard everywhere, and MCP (2026-12-09, v0.100.0, branch `feat/live-driver-mouse`)

§6dg drove the keyboard. This drives the mouse, names every clickable thing from the producers the
frame hit-tests against, takes every headless mode off the owner's real clipboard, and puts the
driver behind an MCP server. Usage: `tools/drive/README.md`. All of it is `when NEWTPAD_TESTS`;
the release exe is the same size before and after: 1,540,608 bytes at the old merge-base, and
**1,640,960 bytes on `main` (7321932) and on this branch rebased onto it**, both built from a
same-length scratch path (Odin embeds source paths for its panic locations, so a build from a
longer directory name is 512 bytes bigger and looks like a product change when it is not).
`drawcount`'s 22 lines are identical between the two.

### Mouse: the virtual pointer, and what is refused

- `mouse move|press|release|click|drag|wheel` injects `WM_MOUSEMOVE` / button messages /
  `WM_MOUSEWHEEL` / `WM_MOUSEHWHEEL` with `SendMessageW` under `g_drive.injecting`, exactly as §6dg
  does keys. The pointer is `g_drive.px/py`; the real pointer never moves and **`SetCapture` is
  never called**. A drag is one interpolated move per frame, so a multi-frame drag exercises the
  per-frame drag code the way a hand does.
- **A release is always delivered**, in client coordinates, wherever the pointer is — the thing
  capture does for a real drag. Without it a drag released above the window left `mouse_down` set
  (found by the seam test before it was fixed). Right and middle UPs are not sent: the product has
  no handler, and `DefWindowProc` turns a right-up on the caption into the system menu.
- **Every press is classified by the window's own `window_nc_hit`** before it is sent. Caption and
  border presses are refused (`refused_nonclient`): `DefWindowProc` would enter the OS move/size
  loop, which tracks the *real* pointer. Maximize is refused (R1, as §6dg). **Minimize is refused
  too** (review fix): it used to go in as `SW_SHOWMINNOACTIVE` on a visible driven window, and a
  window with no taskbar button is parked by the shell wherever its minimized arrangement says —
  possibly as a small title bar at the bottom-left of the *primary* monitor, the one the owner
  games on — which was never measured, and nothing but the driver could restore it.
  `drive_press_allowed` refuses it and wnd_proc's `HT_MINBUTTON` case is a driven no-op as the
  second line. Close goes in as the real `WM_NCLBUTTONDOWN`, so a close click runs the real close
  path, dialogs included.
- `tab_detach` stays a no-op (refused and recorded): a tab dragged off the strip is T6.
- **Two product facts the driver surfaced.** `WM_MOUSEHWHEEL` is unhandled — a tilt does nothing,
  and the reply says so; **Shift+wheel** is the product's horizontal scroll. And `frame_wheel` scrolls
  whatever is under `window.mouse_x/y`, so a wheel is aimed by moving the pointer first (the driver
  does this).

### `layout`: names that resolve through producers, never through the dump

Each widget's rect comes from the producer its hit-test reads — `tabs_layout`, `menu_title_rect`,
`menu_bar_command`, `palette_layout`, `find_controls`/`find_actions`, `status_bar_layout`,
`md_column_control`, `table_header_layout`, `links_layout`, the scrollbar thumbs. Where the product
has only a predicate (dropdown rows: `menu_item_at`; history rows: `history_row_at`; table cells:
`table_cell_at`; palette rows: `palette_row_at`; the caption buttons: `WM_NCHITTEST`), the predicate
is probed and its runs become the rects, so the table cannot name a spot the click would not reach.
`caret` is the quad `render_frame` drew that frame (one gated assignment in the draw). `mouse
on:"<name>"` resolves the name against the table built at the *previous* frame end and clicks the
floor of its centre. The palette is modal: while it is up the table is the palette plus the caption.
Each reply also carries `dispatched` — every command `frame_command` ran while it was in flight,
with the palette's pick — so a click's effect is named by the product, not guessed by the test.

**Text positions are exposed** (review fix): `mouse at:{offset}` / `at:{line,col}`, and a drag's
`to_at`, find their point by *probing `doc_pos_at`* — the predicate the editor's own press asks —
per drawn row: the row's two ends bracket the target, then a binary search along x finds the first
pixel that resolves to it. There is still no offset→pixel formula anywhere, so nothing can drift
from the click; a position no drawn pixel reaches is `not_visible` (scroll first), and a view the
editor press does not serve (overlay, grid, filter, full Preview) is `not_exposed`.

**Not exposed** (listed by `layout` under `not_exposed`, each with its reason): `settings.*` — the
Settings and Font pages have no mouse targets at all (`main` zeroes every press while
`doc.kind != .Text`), so this is blocked by the *product*: a real user cannot click a settings row
either, and the driver can only expose one once a settings hit-test exists; preview text and preview links —
`md_preview_pos_at` / `md_preview_link_at` answer pixel→thing only, with no rect side (a drag across
`md.pane` covers selection); `table.edge[c]` — the resize grab is a ±4 px predicate
(`table_edge_at`) with no rect; scrollbar *tracks* — a track press lands relative to the thumb, so
it has no single effect (thumbs are exposed); `menu.vbar` — `menu_vbar_at` exists but only the
column filter's dropdown overflows, so it waits for a test; filter rows — exposed as `editor` with
effect `filter_caret` (a click places the filter view's caret, a double click jumps — §6dl). Each is the next producer to extract when a test needs it.

### State

`state.window` gains `hover` (the first `layout` widget under the pointer), `buttons`,
`click_count`, and `drags` for every cross-frame latch (`Drag_Latches` plus the tab drag, the text
selection drag and the Alt block flag). `select`/`block_alt` are `main`'s locals, which the
product re-arms at the next press rather than clearing at release (harmless — every reader also
needs `mouse_down`), so the dump reports them only while the button is held. `state.doc` gains
`block`, `table_edit`, `md_sel` (with the text Ctrl+C would copy), `md_column`, `table_sorted`,
`table_sort_cols`. The frame-end hook builds `Drag_Latches` with **named** fields and an `#assert`
on its size beside the list (review fix: every latch is a bool, so the positional literal mapped by
order alone — a latch inserted mid-struct but appended there would have read its neighbour's value;
a named literal zeroes an omitted field silently, hence the assert). §6dl's `filter_sel` is the
eighth latch and is reported as `drags.filter_sel`. The rebase onto §6dl is what showed the
positional form's one saving grace: Odin rejects a positional literal with too *few* values, so
the old hook stopped building rather than misreporting.

### The seam test (`tools/drive/seamtest.py`, selftest group `t4`)

At **318×240, 1280×720 and 1920×1150** it clicks the centre of every `layout` widget across five
surfaces (text + second tab, every menu row, the find bar, the palette, a CSV grid, a Split .md)
and asserts each widget's named effect against the state change and `dispatched` — then, at
1280×720, Shift+click, double/triple click, an Alt+drag column block, wheel ±3 round trip,
Shift+wheel, a 10-frame preview drag that selects text, a drag released at y=-30 that leaves no
latch, a drag released over the close button that does not close, and every refusal.
**Green: 49 / 127 / 127 widget clicks at the three sizes, plus 20 gesture checks** (~11 min on a
debug build; it was the bulk of `selftest.py`'s 686 s — see *Runtime* below for the default now).

**The seam test found two things in this branch before it shipped.** The off-window release (above)
and **producers that lay out past the window**: at 318×240 `palette_layout` places rows 4–11 below
the bottom edge and the sort summary's *clear* sits at x≈400 in a 318-px window, and the first run
dutifully "clicked" them into the resize border. `layout` now clips every producer rect to the part
the window's own hit-test calls client and drops what clips to nothing. Whether the summary's clear
should stay reachable at that width is a product question, recorded here, not changed.

**Sabotages, both run for real and judged on FAIL lines:** (1) offset `tab[i].close` by +37 px in
the dump only (`drive_layout`'s `add`), so `on:` resolves to the wrong spot — at 800×600:
`FAIL 800x600 tab[0].close: closes slot 0 (2 -> 2 tabs)` and
`FAIL 800x600 tab[1].close: closes slot 1 (2 -> 3 tabs)` (the click landed on the next tab and the
plus). The same offset on *every* rect pressed `caption.max`'s shifted centre onto close and killed
the instance — a louder version of the same miss. The offset on `status.cell[*]` did **not** fail at
318×240: the cells are wider than 37 px and two of them have effect `none`, which a miss cannot
violate. (2) `window_nc_hit` answers `HT_MAXBUTTON` for the close strip: `FAIL 318x240
caption.close is in the layout`. Both restored and re-run green.

**Review fixes to the seam test.** The effect-`none` hole above is closed: each `none` status cell
is now clicked just inside and just outside both of its edges, and each of those points must
dispatch exactly what the layout says is there (the neighbour's command, or nothing). The same
+37 px status sabotage now fails at both sizes: `FAIL 1280x720 status.cell[1] (301 lines) column
left of it, x=188: dispatches ['Goto_Line'] as the layout says (status.cell[0]) -- got []`. Palette
rows carry `pick_cmd`/`pick_slot` and the click must pick *that* (sabotage: rows shifted one row
down → `FAIL 1280x720 palette.row[0] (Go to Start of File): Palette_Confirm picks {'pick_cmd':
'Doc_Start'} -- [... 'Doc_End']`, eleven more); a header click must sort *that* column (sabotage:
headers shifted one column → `FAIL 1280x720 table.header[0]: sorts the grid by column 0 (sort
columns [1])`); `link[k]` rects are kept only where `links_hit` resolves their centre to the same
link. `at` was sabotaged by one column (`FAIL mouse at:{line 5, col 10} puts the caret there (got
line 5 col 11, None)`, seven FAILs). **Still weakly checked:** `palette`/`palette.query` and
`menu.dropdown` (stays open), `md.pane` (a click leaves the caret alone), disabled `menu.item`s
(dispatch nothing), `editor`/`gutter` (the caret moved — `at` covers *where*), `caret`,
`table.header[c].chevron` (a menu opened, not whose), `status.error` and `history.row[k]` (no
fixture raises them), `tabs.overflow`; menu rows run only under `--full`.

**Runtime.** The default (selftest `t4`, so `tools\sweep.ps1`) is now **one size, every part but
the menus**: 75 widget clicks plus the gestures in ~2.5 min (text 58 s, status edges 5 s, find 20 s,
palette 27 s, grid 35 s, markdown 13 s, close 2 s, gestures 20 s). `seamtest.py --full` keeps the
three sizes and the menus (~12 min); run it when a producer or the window's edges change.

### Every headless mode runs on a virtual clipboard

`test_mode_dispatch` now turns `clipboard_set_virtual(true)` on at entry for every mode except
`clipboardrealtest`, and off again if no mode matched (so the GUI fall-through keeps the real one).
The sweep used to write the owner's clipboard from a dozen modes. `clipboardrealtest` is the one
mode on the real clipboard — it saves the current text, round-trips, asserts the counter moved and
restores — and **runs only when the owner asks** (not run in this batch). `tools\sweep.ps1` (now in
the repo, ASCII) runs every mode it finds plus `selftest.py` and skips `clipboardrealtest`.

**The planned proof did not work, and the one that replaced it is in process.** The brief was to
show `GetClipboardSequenceNumber` unchanged across the sweep. The first full sweep moved it
7225 → 7695, and an idle sample with **no Newtpad running** moved it 20 in 30 s: something on this
machine changes the clipboard about once a second. So the counter cannot prove anything here, and
a sweep that failed on it would cry wolf on every run. Instead the platform counts every
`OpenClipboard` the process reaches (`clipboard_real_opens`), and `mode_done` / `mode_done_flag`
fail any mode that was switched to virtual and reached it — the switch's decision is kept in
`test_modes.odin`, so a broken `clipboard_is_virtual` cannot excuse itself. Sabotaged for real
(the virtual branch counting an open): `FAIL blocktest opened the REAL clipboard 9 time(s) while it
was meant to be virtual`, and `clipguardtest` failed both its own count check and the guard; green
again after restoring. The counter is still logged per step (`ClipSeq`) as a cross-check, and
`-StrictClip` makes it fatal on a quiet machine. Not covered: the exempt modes that skip
`mode_done`, and driven instances (the driver selftest's own sequence-number check across
Ctrl+C/X/V spans milliseconds, so it has not flaked, but it rests on the same counter; what
actually stops a driven instance is the §6dg tripwire in front of each `OpenClipboard`).

**Final sweep on HEAD:** 122 rows — 105 ok, 17 no-verdict (the exempt measurements and the
two-argument modes), **0 red, 0 FAIL lines**. The counter moved 0 across every one of the 121
headless-mode steps and 120 across the 686 s selftest step; each selftest group run alone (t2,
refuse, t3, sinks, clock, second, mcp) moved it 0, and a 45 s idle sample straight afterwards moved
it 20 — so the selftest figure is the machine, not the driver.

**Sweep after the review fixes, rebased onto 7321932:** 133 rows in **345 s** (was ~800 s, almost
all of it the seam test) — 115 ok, 17 no-verdict, **1 red: `tablesorttest`**, on its timing ratio
`2 keys cost under 1.80x one key (2.12x)`. That check is flaky on `main` too: three runs each gave
1.81 / 1.64 / 1.87 on this branch and 1.84 / 1.65 / 1.71 on 7321932 (one FAIL on main). It is a
wall-clock ratio on a debug build and wants headroom or a release-build gate, not this branch. The
selftest step (fast seam subset + MCP smoke) took 216 s, all ok; the clipboard counter moved 0
across every step.

### MCP server

`tools/drive/newtpad_mcp.py`, JSON-RPC 2.0 over stdio, stdlib only, registered in `.mcp.json`:
eleven tools (`newtpad_start/stop/key/type/mouse/state/layout/screenshot/wait/clipboard/dialog`).
`start` is hidden by default and passes the server's pid as `--parent-pid`, so instances die with
it; `screenshot` returns an MCP `image` block. `mcp_smoke.py` (selftest group `mcp`) drives it end to
end: initialize, the tool list, an unknown method, type → state → layout → click → screenshot (PNG
magic) → clipboard → a refused press as `isError` → stop, and no instance left.

**Review fixes.** A queued `save_file` answer is where a driven Save As *writes*, and an `open_file`
answer is a file a driven Ctrl+S then writes in place; both used to pass through unchecked, so an
MCP client could write anywhere the owner can. `newtpad_dialog` and the CLI's `dialog` now resolve
every path (`realpath`) and refuse one outside the instance's scratch directory; a relative path
lands in its `files` dir. `newtpad_start`'s `files` must be regular files. On stdin close the
server now kills every instance it started, rather than relying on `--parent-pid` alone. No tool
takes an exe path (it always runs a copy of `build\newtpad.exe`), the screenshot goes through a
temp file the server deletes, and `.mcp.json`'s command is `python tools\drive\newtpad_mcp.py`,
relative to the repo. `mcp_smoke.py` now checks the refusals and the stdin-close cleanup; with the
path check and both cleanups removed it printed five FAILs, among them `FAIL newtpad_dialog: a
save_file path outside the instance's scratch is refused` and `FAIL stdin closed: the server exited
(code 0) and its instance is gone (alive True)`.

### `main.odin` hunks (three, all gated)

`frame_command` records each dispatch (`drive_note_command`); `render_frame` stores the drawn caret
quad into `g_drive_caret`; the frame-end hook passes the drag latches, `sel_dragging`,
`block_drag.alt`, `drawn` and `trows` into `Drive_Frame`.

### Owed

- **T6 tear-off / multi-window**: a drag off the strip is still refused.
- **Replay/promote** (T7's other half): transcripts are written but cannot be replayed or promoted
  into a headless mode; **seed regressions** — none of the reported-bugs list is yet a driven script.
- The not-exposed producers above, in the order tests need them. `settings.*` needs a **product**
  settings hit-test first (the page takes no mouse today).
- **Product bug, not fixed — the grid's sort summary is cut off at narrow widths.** Repro: a CSV in
  table view at `--size 318,240` (hidden), click `table.header[0]`, then `layout`:
  `table.summary.clear` is at x=235 with w=77 — clipped to the window — while at 1280×720 the same
  label is 333 px wide; the screenshot shows the status line ending in `sorted b`, so the "click to
  clear" text, and two thirds of the button, are past the right edge. `table_summary_layout` places
  it after the row/column counts with no regard for the width.
- **Measure where a minimized, taskbar-less driven window is parked**, on a spare desktop, before
  letting the driver minimize.
- The full seam test is slow (~12 min) because it restarts the instance to return to a known
  state; a cheaper reset would let all of it run on every sweep.
- `WM_MOUSEHWHEEL` is unhandled in the product — a tilt wheel does nothing. Product decision, not
  driver work.

## 6dl. The filter view becomes a read-only editor (2026-12-09, v0.97.0, branch `feat/filter-selection`)

Spec: `docs/superpowers/specs/2026-12-09-filter-selection-design.md` (F1–F7; F8 not in this batch).
Findings it answers: `docs/audits/2026-12-09/README.md`, chiefly 09-07, 09-09 and 09-10.

### The model

- **A row model** (`filter_row_count/at/of`, `Filter_Row{kind, line_start, line_no, fi}`) is the only
  way anything reads the list. `visible_next`, the gutter, the scroll clamps, the copy, the return and
  `filter_target_at` all go through it. Kinds `Match/Context/Gap` are **reserved**: this batch makes
  only `.Match`; context lines later change `filter_row_*` and the draw's per-kind style, nothing else.
- **`filter_gen`** is bumped by every `search_reset` and kept by a held re-run and an append extension.
  A filter selection is live only while its `gen` matches — a query change drops it, growth does not.
- **`Filter_Sel`** is the view's own caret and selection, in byte offsets, written by one proc
  (`filter_sel_set`). `all` is Ctrl+A resolved at use time, so it covers rows appended after it. The
  document caret is hidden in the filter view; drawing it was the hidden-caret leak.
- **The hidden caret is guarded structurally, not command by command.** `filter_cmd_class`
  (commands.odin) is an exhaustive switch over `Command_Id` with no default, so a new command does not
  compile until it is classified: **List** (acts on the filter caret/selection: movement, paging,
  Select All, Copy, Clear Selection, Bookmark Toggle/Cycle), **Writer** (refused with
  `[READ-ONLY - press Enter to edit]` from every route, keys included),
  **Bar** (the find bar's verbs; Replace Match is a writer from list focus), **Jump**, and **Pass**
  (touches neither, or reads the caret only through the view accessors `doc_view_point`,
  `doc_view_sel_text`, `doc_view_goto_line`). `filterkeytest` dispatches **every** command (138) with
  list focus, under drive mode's dialog/shell/network stubs, and fails if the hidden caret, the hidden
  selection, a byte or the revision moved. **The allow-list** is three, each on purpose:
  `Filter_Jump` (Enter leaves at the filter caret), `Find_Open` (Ctrl+F leaves the same way, seeded
  from the filter selection, Ctrl+L comes back) and `Find_Replace_All` (the bar's verb over the matches).
- **Go To Line in the filter view** (`:N`): a listed line moves the filter caret there and the list
  keeps the view; an unlisted one leaves the filter at that line the way Enter does, return remembered.
  §12 "Filter keeps original line numbers" is why `:N` means document line N either way.
- **Wrap (F7):** the scroll position is `(filter_top, filter_top_off)`; each listed line wraps
  through `wrap_row_end` with its own start; `filter_scroll`, `filter_max_top`, `filter_next_row` /
  `filter_back_rows` step visual rows. Callers with no `^plat.Text` bound the row index loosely
  (`doc_filter_max_top` answers count-1 under wrap) and `filter_clamp_top` tightens it once per frame,
  before the draw. Lines past `WRAP_START_CAP` stay capped rows.
- **`filter_target_at` / `filter_target_caret`** are exposed for the context menu to come, built from
  the same producers the draw and the press read.

### What changes for the daily user

- **A single click places the caret; a double-click or Enter jumps** (was: a single click jumped).
  Drag and Shift+click select; there is no double-click word selection in the list.
- **Down or Tab** in the query field gives the list the keys; arrows, Home/End, the word keys,
  Ctrl+Home/End, PageUp/Down and Shift variants work as in the editor. **Esc** goes one level back
  (list → field → closed). Typing, Backspace or Ctrl+V refocus the query.
- **Ctrl+C** copies the visible filtered lines, partial first and last, each joined by its own line
  ending, with no terminator after the last. **Over 32 MB the copy is refused whole** with an error and
  the clipboard is untouched. A copy from a truncated or still-searching list says so; the banner
  shows the count as a floor (`286+`) when the search stopped at the match limit (09-07).
- **Ctrl+L after a jump returns to the same scroll position and selection.** An edit in between keeps
  the place (shifted with the edit) and drops the selection; a different query starts at the top.
  `.Filter_Open` no longer moves the caret to a match on a small file (09-10).
- **The filter view is read-only**: every writer from the menu, palette or keys is refused, and says
  so (`[READ-ONLY - press Enter to edit]`). **Replace All stays
  allowed.** F2 cycles the bookmarks on listed lines; Ctrl+G, Open Link, Ctrl+F and Ctrl+H act on the
  filter caret and selection; the status bar's Ln/Col and selection count are the list's.
- Horizontal scroll works in the filter view (09-09, non-wrap half); wrap works with wrap on.
- The editor's Copy now reports a clipboard that refuses the text instead of dropping the failure.

### What this batch got wrong, and what is owed

- **The copy dropped the last terminator** for a selection ending at a row start (Shift+Down from
  column 0): the walk stopped *before* the row containing `hi`. Every headless test passed; the live
  driver walk-through (2,000-line log, Ctrl+L → `ERROR` → Down → Shift+Down ×3 → Ctrl+C) caught it,
  and `filtercopytest` now holds the case.
- **`filter_return_apply` first restored to a half-published list** on a file over `SEARCH_SYNC_MAX`:
  it read `search.done` after the merge had read the count. "Finished" now means merged to the end.
- **Review round, fixed before merge:**
  - **The stale-selection copy.** Select the last row of a file with no final newline; the log
    appends to that line so it stops matching; the row leaves the list but the selection was still
    current by `filter_gen`, and Ctrl+C copied the hidden line. Two halves now: `filter_sel_walk`
    walks LISTED rows only (a stale end copies less, never a hidden line), and `filter_sel_recheck`
    drops a selection whose end is unlisted once the extension has merged to the end (or the hold has
    released). Deliberately *not* right after the trim: every append to an unterminated last line
    trims it, and dropping there loses the selection even when the line is re-found. Held through
    `doc_take_disk_change` for the literal and the regex (hold) paths, and for Ctrl+A.
  - **The caret-reading commands.** F2 moved the hidden caret, Ctrl+G moved it, Open Link launched
    the link under it, Ctrl+F/Ctrl+H seeded from the hidden selection. Fixed as a class (above).
  - **The invisible banner.** It was drawn at `CHROME_TOP`, under the find bar, so the reserved inset
    showed as an empty band and §12's banner was never on screen. `filter_banner_band` is now the one
    producer of its rect, for the inset and the draw; `filterseamtest` reads it back off a real frame.
  - From the walk-through: the query field drew its ring and caret with the list focused (two carets;
    now one predicate, `find_list_has_keys`); the status bar's Ln/Col and §13 selection count came from
    the hidden caret (now the filter caret and the copy's own measure, `filter_sel_measure`); the
    driver gained a `state.filter` section. The redone walk then caught one more: the status bar's
    centred `[NOTE]` was never clamped against the left cell group, and a selection widens that
    group, so the read-only note overprinted `124 selected` and the size cell. The note is clamped
    past the group's end now (pre-existing for every note), and the read-only wording is short.
  - **Audit 07-06, fixed in its own commit:** the editor's `eff_next_row` called `next_visual_row`
    without the line start, so Down and the wheel landed off the drawn rows in indented wrapped prose.
    `wrapindenttest` holds Down and the wheel to `visible_next`'s rows, and `filterkeytest` now compares
    the filter's Up/Down with the editor's under wrap too.
- **Row kinds:** the accessors are the only readers of the list (`filter_lines` is read directly only
  by its producers and the banner's match count), navigation skips `.Gap` (`filter_caret_row`), and
  `filter_row_holds` answers "is this offset on this row's line". Context/Gap rows themselves are owed.
- **Owed:** Context/Gap rows; the filter view's context menu (`filter_target_at` is ready for it);
  `longpathtest`'s flaky `ReplaceFileW` probe — a real intermittent in save: no retry on a sharing
  violation, it falls back to `MoveFileExW`, which loses ACLs and alternate streams but no data — owed
  to the block-read branch, which is editing `file.odin`; `FILTER_COPY_MAX` is unmeasured against a
  100k-line Ctrl+A; a live mouse pass (the driver has no mouse until T4); 09-01 (regex per block) is untouched and does not crash the filter;
  `tail.odin`'s reload carry restores `filter_top` without `filter_top_off` (the frame clamp keeps it
  safe; the sub-row is lost on reload).
- **Deviations from the spec:** small necessary hunks in `app.odin` (drop the latches on tab switch)
  and `palette.odin` (hide the three new list commands); `tail.odin`'s three pin procs migrated to
  `filter_max_top`; `find_open` gained `no_jump`; the restore also accepts an unchanged buffer
  revision, because re-opening the bar re-runs the search and bumps `gen` without changing a byte.

New modes, all one-argument and in §7: `filterseamtest`, `filterseldragtest`, `filterkeytest`,
`filtercopytest`, `filterreturntest`.

## 6dm. One file type per document, detected for generic files (2026-12-09, v0.98.0, branch `feat/file-type`)

Tasks S2–S7 of `docs/superpowers/specs/2026-12-09-file-type-design.md` (S1 is §6di): known bug 6, "Ctrl+T
only works on .csv/.tsv", and the colouring half of the same problem — a `.txt` log was never coloured
because an extension was the only input anything had. Audit context: `docs/audits/2026-12-09/README.md`
(09-12, T-04, U-04).

### One producer, and what it replaced

A document's type is a field, `doc.file_type` (with `type_src` and the last `type_sniff`), resolved at a
handful of events and then read. `doc_file_type` is the only reader, `doc_type_set` the only writer,
`doc_type_resolve` the only place the precedence lives (`src/program/filetype.odin`). It replaced **five
extension lists**, each consulted by its own consumer on every call: `EXT_LEXERS` (colouring),
`LANG_NAMES` (the status cell, which uppercased unknown extensions), the grid's four tabular extensions,
`MARKDOWN_EXTS`, and the formatter's lists. They disagreed (09-12): `.svg` coloured as nothing but
formatted as XML, `.sass` was sent to the CSS formatter (05-02), `.psv`/`;` files opened as one column
(T-04). Now `FILE_TYPES: [File_Type]Type_Info` (highlight.odin, beside the lexer adapters) is the one
table — name, store key, lexer, stateful/resync, delimiter, markdown, formatter, sniffable — and every
consumer reads a row: the draw and the lex index (`doc_lexer`), the grid and preview gates, the
palette's offered rows, menu enablement, Format Document, the grid's delimiter, and the status cell.
`EXT_TYPES` maps extensions to types and is read only by the producer.

**Precedence:** user choice > remembered choice > known extension > content sniff (generic extensions
only: none, `.txt .text .dat .out .tmp .bak .old .orig`) > Plain Text. **When it resolves:** open,
reload, Save As, session restore, an append to a file whose last look was too short to judge, the first
paste into an empty untitled buffer, and "Detect from content". **Never on an edit.** A guess never
changes the view by itself: the learned grid/preview defaults apply only to a type the extension or the
user named, and only an extension-typed file teaches them.

### The sniffers (`src/base/sniff.odin`, `sniff_type(head, whole)`)

Shape A: one bounded look at the first 64 KiB / 50 logical lines; every verdict needs a minimum count;
unsure → Unknown (Plain Text); a non-whole sample with fewer than 5 non-blank lines says `undecided`.

| Sniffer | Rule and threshold | Declines |
|---|---|---|
| binary | NUL, or >10% control bytes | everything after it |
| shebang / `@echo off` | first line: sh/bash/zsh, pwsh, python, node; `@echo off` any case | |
| JSON | a real structural tokenizer (depth 256), object/array or NDJSON (needs a newline); truncated JSON only when the sample is not whole | `[INFO] started`, `[date] msg` — first-byte JSON was the sabotage that proved this |
| XML / HTML | `<?xml` or `<!doctype` (→ XML; `<!doctype html` → HTML), or a **root element**: an opening, non-self-closing tag at the document's start (comments skipped), whose first non-space content is another `<`, and — when the sample is whole — whose matching `</name>` is the last thing in the file. Root `html` → HTML | prose opening with an inline tag (`<b>Note</b>: the office…`), an HTML fragment with text after its first tag |
| Log | **at the line start**: an ISO stamp (bare or after `[`), a syslog stamp, a bracketed stamp holding a time or date, or a level word (bare, `[LEVEL]`, `<LEVEL>`); a bare `HH:MM:SS` only when a level follows it. On **≥70%** of records and ≥3 (a whole file of ≥2 needs all); indented / `at ` continuation lines don't count | notes with times of day (`09:15:00 standup`), a to-do list naming WARNING/ERROR mid-line, a numbered list in brackets (`[1] milk`) |
| Delimited (`\t , ; \|`) | via `csv_next_field`, multi-line records allowed: ≥2 columns, ≥5 records (3 if whole), ≥90% with the first record's count. Ties: consistency, then columns, then that order | **prose** on `,` and `;` (2 columns need 100%; >25% fields starting with a space, median field >40, or >30% records ending `.!?` reject); **terminator** (2 columns, ≥50% empty last field); **pipe tables** (≥50% framed `\|…\|`, or any Markdown delimiter row `---\|---`); **decimal commas** (`;` wins when every comma sits between digits); **thousands separators** (`,` refused when any comma has a digit before it and exactly three digits then a non-digit after it, unquoted — `1,234`; a quoted `"1,234"` field is still CSV) |
| Log vs Delimited | delimited wins only at ≥98%, ≥3 columns, and the stamp is the whole first field (`ts,host,value` CSV) | `ts \| INFO \| msg` stays a log |
| YAML | `%YAML`, `---`, or k8s `apiVersion:`+`kind:`, plus ≥2 YAML-shaped lines of the next 10 | markdown front matter (prose after the second `---`) |
| INI / TOML | first content line `[section]`, then ≥3 and ≥60% key=value / section lines | |

Markdown, CSS, SQL and the C family are never sniffed (no first-line signature). The corpus in
`filetypeseamtest` — prose with commas, a one-column list, a log, a log with commas in messages, TSV,
semicolon CSV, JSON, XML, a README, C source as `.txt`, empty, blank-only, binary-ish, one line — all
resolve as expected. **One known confusion**, reported rather than failed: CSV under a 20-line prose
preamble stays Plain Text (the first 50 lines are mostly prose); Set File Type is the answer.

### Remembered choices

`filetypes.txt` under the session **root** (honours `NEWTPAD_SESSION_DIR`; shared by a torn-off
window rather than split per window): `newtpad-filetypes 1`, then `<key> <path>` most recently set
first, 512 kept. Types are stored by key, never by enum integer. A lookup re-reads the file whenever
its stamp has moved since the last read (so another window's choice counts at the next open, not the
next restart); every set re-reads, applies its one change, evicts, and writes atomically, so two
windows do not erase each other — at worst a set racing another between its read and its rename loses
that one entry, never the file. Paths are keyed by identity (`plat.path_identity`: `\\?\` stripped,
8.3 components expanded through `GetLongPathNameW`, the parent expanded for a file not yet created),
then compared case-insensitively with `/` = `\`. **In a headless test mode with no
`NEWTPAD_SESSION_DIR` there is no store** (reads and writes refuse), and `mode_done` fails any mode
that leaves an entry the store did not hold when it started. A corrupt file is an empty store; an unknown
key drops its line; a **newer** format is ignored and never overwritten. Detect forgets the entry;
Save As carries it; a file moved outside Newtpad is sniffed again. A failed write keeps the type for
the session and says so (`app_error`). **The session format was not bumped** (a parallel branch owns
`session.odin`): an untitled tab's chosen type lasts only for the session.

### What the user sees

- The language cell names the type — "Plain Text" for an unknown extension, not `XYZ` — and a click
  opens the picker. View > **File Type: CSV…** and the palette's **File Type…** open it too: Detect
  from content (with the evidence, e.g. `CSV · 4 columns, 7 of 7 lines`), then every type, matched by
  name or extension (`yml` finds YAML). The pick lands on the document it was opened for, pinned by
  generation — U-04's targetless-command shape does not apply to it. The pick list draws no `>`
  (that is the Commands prefix, and typed there it is matched as text) and shows "Type to filter
  file types" while the query is empty.
- A `.txt` log is coloured as a log; a `.txt` CSV is coloured and Ctrl+T opens the grid; `.psv` and
  semicolon CSVs open with the right delimiter. Table View's disabled hint reads "delimited text only —
  File Type…"; Ctrl+T on a type without a delimiter says `[NO TABLE FOR PLAIN TEXT - set View > File
  Type… to CSV or TSV]`, and Ctrl+M on a non-markdown type `[NO PREVIEW FOR … - … to Markdown]`.

**What a SNIFFED type enables, and what it does not.** Colouring, the status cell's name, and the
gates — Ctrl+T on a sniffed CSV, Ctrl+M on nothing (Markdown is never sniffed). It **never changes the
view by itself**: no sniffed file opens in the grid, a re-sniff on reload or append can never take an
open grid or preview away (resolve step 6, below), and the learned grid/preview defaults are neither
applied to nor taught by a sniffed type. Format Document runs only for JSON / XML / HTML, as before.

**Behaviour changes for files with KNOWN extensions** (everything here was decided by one of the five
old lists, which disagreed):

| Files | Now |
|---|---|
| `.svg .xaml .xsd .xsl .xslt .plist .csproj .props .targets .resx` | XML lexer and status `XML` (`.svg` was formatted as XML but coloured as nothing) |
| `.htm .xhtml .vue .svelte` | HTML lexer, status `HTML` |
| `.scss` / `.cc` / `.cmd` | CSS / C++ / Batch |
| `.tab` / `.psv` | TSV / PSV, the grid's delimiter fixed (`\t` / `\|`; `.psv` used to open as one column, T-04) |
| `.env.local`, `.env.production` … | Env |
| `app.log.1` (rotated names) | Log |
| `.sass` | no longer sent to the CSS formatter (05-02) |
| the status cell | the type's name: `Config` for `.cfg`/`.conf` (was `CFG`/`CONF`), `XML` for `.svg` (was `SVG`) |
| unknown extensions (`.rb .lua` …) | sniffed like `.txt`; `Plain Text` when nothing fits (was the uppercased extension) |

### What this batch got wrong

- **A type change on an activated document left a stateful lexer without its index**: the restart only
  restarted a *running* index, so `.txt` → Markdown never built one. The seam test's user rows caught it.
  The fix then nearly shipped a worse bug — starting the worker after an edit, when it scans
  `doc.original` and stamps the current revision, publishes states for text the buffer no longer holds.
  It now starts only over an unedited buffer (`base.pt_is_original`).
- **The spec's append rule could not fire**: "re-sniff while `.Sniffed && undecided`" never holds for an
  empty log (it is whole, so decided-Unknown, so `.Default`). It is now: `.Default`, the last look was
  whole, and it saw fewer than 5 lines.
- After the store landed, the seam test's user rows remembered types for its own fixture paths and
  later cases opened them as Remembered; each case now starts with an empty store.

| Sabotage | Result |
|---|---|
| prose guard off | `prose with regular commas: kind Delimited, want Unknown` (LF+CRLF) |
| first-byte JSON | 3 logs and truncated JSON misread (`bracketed log: kind Json, want Log`) |
| no decimal-comma rule / no CR strip | `delim ',', want ';'` / 3 CRLF cases |
| `has_suffix(doc.path, ".tsv")` in `table_choose_delim` | 12+ seam FAIL (`.TSV … want '\t'`) |
| draw reads the path's lexer | source guard: `highlight.odin uses file_type_for_path(` |
| `table_default` applied to a sniff | viewmemtest: `sniffed .txt CSV opens as text … table=true` |
| re-resolve on edit | seam 2 FAIL, statusbartest 1 |
| no reload carry | `reload keeps the user's Plain Text…` + undecided-reload FAIL |
| old restart guard / no pristine check | 90 seam FAIL / 1 FAIL |
| pick targets the active tab | palettetest 2 FAIL |
| cell back to Settings | statusbartest 1, a seam FAIL on every case |
| store: no case fold / no re-read / overwrite newer / evict off by one | 1 / 2 / 1 / 1 typememtest FAIL |

### Review round 1: what it found, and what changed

- **A reload could throw a sniffed CSV out of the grid.** An editor rewriting `sales.txt` was caught
  half-written (two lines): a *whole* file, so not `undecided`, so it re-sniffed to Plain Text — and
  `doc_view_apply` then dropped the grid. Resolve step 5 now treats "whole, Unknown, fewer than
  `SNIFF_MIN_RECORDS` lines" on a Reload/Append as too little to judge (a log rotated to empty stays
  "Log"), and **step 6: a guess never changes the view** — on Reload/Append/Save As a re-sniff that would
  make the open grid or preview impossible keeps the type the view was opened on. Only a type from the
  user or the file's name may take a view away. `doc_reload_forced` re-resolves *after*
  `doc_view_apply`, so step 6 can see the grid. The grid's delimiter now comes from the type, not the
  view carried across the reload (a CSV rewritten as `;` re-delimits). Tested through
  `doc_take_disk_change`, the path the watcher takes.
- **`statusbartest` wrote "fixture.txt" into the real `filetypes.txt`** through `doc_type_set_user`. It
  uses the non-persisting setter now, the store refuses to exist in a headless mode without a scratch
  root, and `mode_done` fails any mode that leaves an entry.
- **The source guard scanned a hand-kept `#load` list** that had already missed `perf.odin` and
  `update.odin`. It lists `src\program` at test time (repo root as cwd, like `modeguardtest`), fails if
  it cannot, and exempts exactly `filetype.odin` and `test_modes.odin`.
- **"A decided .txt is not re-sniffed by an append" could not fail** (prose plus CSV never re-sniffs to
  anything else). It appends twenty log lines to a decided CSV — 77% log, so a fresh look says Log.
- Ctrl+T / Ctrl+M on a closed gate were silent (notices above). The pick list drew the Commands `>`.
  The View row read "File Type (CSV (semicolon))…". The store read once per process, keyed on the
  spelling of a path, and nothing tested two writers.
- **Sniffer mis-calls**, each now a corpus row expected Plain Text (base and `filetypeseamtest`): a
  list of thousands-separated numbers (was CSV), a bare Markdown table (was PSV), prose opening with
  `<b>` (was XML), notes with times of day and a to-do list naming WARNING/INFO (were Log). Rules in
  the table above; every earlier true positive still passes, and new ones pin the boundary (a
  time-of-day log with levels, Python logging, IRC-style `[12:01]` logs, a CSV with a quoted `"1,234"`,
  an XML root with children, an HTML root without a doctype). **Given up:** a log whose level sits
  mid-line after a free-form prefix (`myhost app: ERROR x`) with no stamp is now Plain Text.
- **Two older grid defects seen in the walk.** The header clipped `price` to `pric`: a column sized by
  its header measured the name without the cells `table_header_label_col` takes for the sort arrow and
  chevron (a 5-cell name in an 8-cell column kept 4). Widths now include that reserve at the draw's
  metrics (`table_widths_at`; `table_draw` refits on zoom/DPI). And a 6-row CSV drew a 7th numbered row
  of dashes: `table_row_next` stepped onto the zero-length line after the final newline, which
  `table_row_count` had always excluded. `table_is_row_start` is now the one rule for the draw, the
  link layout, the gutter, the sort and the count. `tablegridtest` asserts the header fits at four UI
  scales and that the draw's walk equals the footer's count.

| Sabotage (round 1) | Result |
|---|---|
| step 5 without the short-whole rule | `rotation to empty keeps "Log" (Log -> Plain/Default)` |
| step 6 off | `a rewrite to prose does not throw the grid away (table false, Plain/Default)` |
| append always re-sniffs | `a .txt already judged CSV stays CSV … (Csv -> Log/Sniffed)` |
| view's delimiter wins | `doc_view_apply takes the type's delimiter … delim ','` |
| a new unlisted file reads `.tsv` | `zz_sabotage.odin:5 reads a path's extension outside filetype.odin` |
| statusbartest back on the user setter | `statusbartest left an entry in the type store: "csv-semicolon fixture.txt"` |
| no headless refusal / no stamp re-read / no identity key | typememtest 1 / 3 / 2 FAIL |
| `>` in the pick list / width from the bare title / silent Ctrl+T | palettetest 2 / menutest 1 / palettetest 1 |
| each new sniffer rule removed (7 rules) | the matching corpus row FAILs, LF and CRLF |
| header without its marks / no refit / terminator is a row | tablegridtest 3 / 1 / 4 FAIL |

Walk (hidden, `scratchpad\ft\walk2`): a `.txt` log reads "Log"; a `.txt` CSV in the grid shows
`price` whole and "6 rows" over six rows; rewritten mid-write it stays CSV in the grid (one row,
malformed bar) and rewritten whole it shows seven; the picker has no `>` and a placeholder; Plain
Text then Ctrl+T shows the notice; after a restart the file is still Plain Text.

### Owed

- **T-05**: the grid's column count is still sampled from the first 500 lines.
- A user's manual column width is not refitted when zoom changes the header reserve (it is the
  user's width).
- **`lex_delimited` keeps its own quote handling** — a third encoding of the CSV grammar, for colour.
- **User-definable colouring rules** are a separate feature, and this table is where their types
  register: `File_Type` is a compile-time enum, so a user grammar needs a runtime tail on `FILE_TYPES`
  (types past a `User_First` sentinel indexing a loaded slice of `Type_Info`, name and key from the
  rules file, the lexer an interpreter over the grammar, the resync anchor derived from its comment
  and string rules), and a runtime overlay checked before `EXT_TYPES`. `filetypes.txt` already stores
  types by key, so a `user:<name>` key round-trips without a format change.
- Session format 7 / handover 2 (untitled overrides across restart), deferred with `session.odin`.

## 6dn. The piece tree reads through a Source, and the file source exists (2026-12-09, v0.99.0, branch `feat/block-read-source`)

The block-read spec's **T4 and T5 only** (`docs/superpowers/specs/2026-12-09-block-read-source-design.md`,
including **Amendment 1**). **No user-visible behaviour changed:** every document still maps a file of
16 MB or more exactly as in v0.96.0, and nothing in the product calls the new file source yet.

### T4 — `base.Source`, and why the piece tree reads through it

The piece tree used to hold its original as `original: []u8` and copy out of it through `safe_copy`.
That shape cannot express "a large file read in blocks on demand": the bytes are not in memory, a
read can be refused, and a refusal must look like today's fault and nothing worse. So the original is
now a **`base.Source`** (`src/base/source.odin`): either memory (`bytes`, with `guarded` set while it
aliases a mapping — transitional, T4–T9) or a backend behind a `Source_Read_Proc` (`impl` is opaque to
`base`; the platform's `File_Source` is the first). The contract: `src_read` copies up to `len(dst)`
and returns FEWER only past the end or when the backend refuses; it never faults.

- `Piece_Table.src` replaces `original`; `pt_init` is a wrapper over `pt_init_src`. **`read_rec`
  makes one `src_read` per original piece** (the source walks its own blocks) and zero-fills a short
  count and raises `pt.fault` — what a faulted `safe_copy` produced — so `pt_read` keeps its
  full-count contract and its ~40 count-ignoring callers see no change.
- `Piece_Table.stream`, `pt_read_ex(…, stream)`, and **`pt_view(…, stream := true)`**: a worker's
  view never goes through a file source's main-thread cache.
- **Private memory is now copied plainly**, not through the SEH shim (which `seh_install` had made the
  global copy for every original read, private or mapped). Only a guarded source uses `safe_copy`.
- `Line_Index.content` → `Line_Index.src` (by value); `idx.guard` is gone. The worker scans private
  memory in place and copies anything else chunk by chunk with a stream read; a short copy is
  `idx.fault`. `doc_line_no_at` bounds on `idx.total`. `#assert(base.SRC_BLOCK == LINE_CKPT_STRIDE)`.
- **`doc_is_file_backed`** replaces the `doc.fv.mapped` predicates in `doc.odin`, `tail.odin` and
  `lex_index.odin` (it is `doc.fv.mapped` until T8). v0.96.0's verify (`tail.odin`: head/tail/sample
  witness for mapped documents, full compare for memory ones) is unchanged.
- **The tests' fault injection moved to a refusing test `Source`** (`test_fault_source`): `lineidxtest`
  (a faulted read refuses `exact`), `sortlinestest` (a faulted region is never written back),
  `diskmergetest` (save abort; backup keep). They used to swap the global `base.safe_copy`, which no
  longer runs for private memory. `diskmergetest`'s 06-09 case still swaps it: the mapped sniff in
  `doc_open` still calls `safe_copy` directly, and is deleted in T8/T9.

### T5 — `File_Source` (`src/platform/file_source.odin`), used by nothing yet

Overlapped positioned reads; a 64 KB × 128-slot cache (8 MB, slots allocated as they fill), LRU by
tick with a linear scan, a one-entry memo; owner-thread only, no lock, and a debug check of the thread
on every cached read. Stream reads, and cached-path reads of at least `SRC_BULK` (256 KB), go straight
to the file and never touch the cache. States `Ok`/`Grown` (soft) and `Changed`/`Io_Error`/`Frozen`
(hard; `Frozen` is the owner's acknowledgement, `file_source_freeze`). `file_source_trim`, and stats
(hits, misses, memo hits, backend reads, opens, closes).

**Amendment 1's handle policy, as built.** No handle while idle: the file is opened (share R|W|D,
`FILE_FLAG_OVERLAPPED`) on the first disk read of a burst and closed **250 ms** after the last
(`FILE_SOURCE_IDLE_MS`). `file_source_hold`/`_release` keep it open across a background job.
**Identity on every open:** the handle's volume + file ID and size are compared with what
`file_source_open` recorded before any byte is served; a different ID, a size below `skip + len`, or a
missing file is `Changed`. After every disk read a two-call stamp through the same handle: shorter than
the source, a read error or a short read inside the length → hard, **and the bytes just read are
discarded**. A hard source never asks the disk again (no open, no read) and closes its handle; blocks
it cached before are still served, uncached ones come back short. A file system without IDs must also
keep its mtime (stricter than needed; T8 uses file sources only on NTFS/ReFS).

**The idle close is a threadpool timer, not a main-thread tick.** The frame loop sleeps in
`GetMessage` while the editor is idle, so a tick would stop exactly when nobody is reading — the last
read before the user walks away would keep the handle open until the next input, which is when a log
rotator runs. The lock (an SRWLOCK) guards only the handle's lifetime and is never held across a read
or an open; two threads racing to open keep one handle and close the other.

**The measured matrix** (`lockprobe`, NTFS, 17 MB fixture, one child process per cell):

| op | none | mapping | plain | src-idle | src-held |
|---|---|---|---|---|---|
| truncate, trunc_existing, create_always_*, copytruncate | 0 | 1224 | 0 | 0 | 0 |
| overwrite_inplace, extend, append, delete, rename_away, replacefile_over, delete_recreate | 0 | 0 | 0 | 0 | 0 |
| **move_over** (MoveFileExW REPLACE_EXISTING) | 0 | 0 | **5** | **0** | **5** |

The idle source blocks nothing. The held source is the plain handle, by construction — the one window
Amendment 1 accepts, bounded by the job.

### Benchmark gate for T4 — NOISY

`bigfileperf` on a 256 MB `mkfixture` log (mapped, so every read is a guarded memory read), `build.bat
release tests` exes of `main` (1872739) and of T4, three interleaved warm runs each, medians.
**NOISY: the owner was using the machine**; read the rows against each other, not as a baseline.

| metric | before | after |
|---|---|---|
| open → first frame | 4.99 ms | 4.52 ms |
| index build | 234.9 ms (1090 MB/s) | 228.3 ms (1121 MB/s) |
| wheel p50 / p99 | 0.561 / 0.848 ms | 0.566 / 1.352 ms |
| page p99 / jump-to-end p99 | 0.853 / 0.656 ms | 0.901 / 0.791 ms |
| drag p50 / p99 | 0.510 / 0.790 ms | 0.518 / 0.750 ms |
| rare / common literal | 558 / 457 MB/s | 564 / 536 MB/s |
| regex | 32.4 MB/s | 34.3 MB/s |
| save | 968 MB/s | 1053 MB/s |

No measurable cost; the p99 spread (single runs of 2.7–18 ms on both sides) is the machine. The
official baseline is still T8's job, on a quiet machine, before the swap.

### Tests and sabotages

`odin test src\base`: `source_test.odin` — a tiny-block (4 B) fake source: a read spanning three
blocks and two pieces makes exactly one call per piece; a refusal mid-piece zero-fills, keeps the full
count and raises `fault`; a view survives 3,000 edits and issues only stream reads; the memory backend's
bounds and guarded refusal. `lineidxtest` gains the worker over a revoked guarded page and over a
refusing source. **`srctest`** (one argument, ~7 s, spawns `fsmutate`) covers the rest — see §7.

| Guard | Sabotage | FAIL lines |
|---|---|---|
| short read raises fault | drop `pt.fault = true` in `read_rec` | `…and refuses once that read faults (1957, exact=true)`; `a region read that faulted refuses: Unchanged (want Faulted)`; `the file on disk is untouched ("edit \x00…")` |
| worker copies a guarded source | scan in place when guarded | `lineidxtest` dies with 0xC0000005 |
| worker stops on a short copy | ignore the count | `a guarded scan over a faulting page stops with idx.fault` (+3) |
| identity on open | drop the ID compare | `not one byte of the new file is served at an old offset (cached path 4096 bytes, stream 65536 bytes)`; `move_over: the next uncached read is refused (64 bytes, Grown)` |
| idle close | the timer never closes | `move_over: … a second process's move_over exits 5 (want 0)` (+12) |
| Frozen | a hard state stops refusing the disk | `six more reads ask the disk nothing (backend reads +0, opens +6)`; `…and still nothing is served (4096 / 65536 bytes)` |
| post-read stamp | drop the size check | `a full read of new bytes is discarded: 65536 bytes, Grown` |
| LRU | evict slot 0 | `the 129th block evicts one; blocks 0 and 2 still hit (misses +2, hits +2)` |
| bulk bypass | only `stream` bypasses | `…and never touch the cache (hits +5, misses +0, backend reads +1)` |
| memo | no memo | `a second read of the same block is the memo's (memo +0)` |
| owner-thread check | removed | `a cached read from another thread trips the debug check (owner 0, stranger 0)` |
| close releases | `file_source_close` keeps the handle | `after file_source_close a rename-over succeeds at once (exit 5)` |

### What this batch got wrong

- `srctest`'s concurrent case first freed its own fixture path (`free_all` of the frame arena inside
  the loop), so the cleanup removed nothing and left 8 MB per run in `%TEMP%`. The check that replaced
  it was a delete, which **cannot see a leaked handle** — a share-delete handle allows delete. It is a
  rename-over now, and the leak sabotage above is what showed the difference.

### Deviations from the spec

- **`Document.original` stays** (the memory bytes the document owns or aliases); `doc.pt.src` is built
  over it. No `doc_original_bytes`. `markdown.odin:3030` keeps its `doc.fv.mapped` predicate (outside
  this branch's files); it is the same answer until T8.
- A faulted **guarded** read now comes back as all zeros for its piece-range, where `safe_copy` kept
  the bytes before the faulting page. Those bytes were already declared invalid by `pt.fault`.
- Not built here (T6/T7): `file_source_live_stamp`, `publish_hash`/`hash`, the pin, `retired_h`.
  `file_source_set_skip` and `file_source_as_source` exist for T8.
- The owner thread is the thread that called `file_source_open`, not a process-wide main-thread id
  recorded at `seh_install` (that file is outside this branch; per source is also the tighter rule).
- A hold does not open the file; the job's first read does.
- D5 (overlapped vs synchronous, a main-thread miss timed under a concurrent worker) is not measured:
  `srctest` proves correctness of the two together, not latency.

### Amendment 1 — what proved underspecified

1. **"Clean document: reload" cannot apply to a delete or a rename-away.** Under the mapping a deleted
   or renamed file stayed readable; a file source refuses (`Changed`, the path is gone) and only its
   cached blocks survive. T8 must decide what a clean tab of a deleted large file shows.
2. **Cached old blocks outlive the change.** "After a replace or delete the old bytes are gone" is true
   of the disk, not of up to 8 MB of cache. That keeps the "never new bytes at old offsets" promise,
   but a frozen document is a mix of real old text and zeroed ranges until it is reloaded or recovered.
3. **The held window is real and can be long:** an index build or search over a 4 GB file holds the
   handle for seconds, and every atomic save by another program fails with 5 meanwhile (measured above).
4. **Every burst after an idle second pays an open plus an identity stamp**, and §6dj measured the first
   data-access open after another program wrote the file at 36–44 ms (AV). Whether 250 ms is right is
   T8's measurement (`bigfileperf` with scroll pauses); nothing here measured the reopen cost.
5. **"Changed, then Frozen"** did not say who moves it; here `Frozen` is the owner's acknowledgement,
   and every hard state refuses alike.

### Owed

**T6** stride hashes (the index worker publishes them; fill and stream reads verify; absorb samples by
stride) — the one detector for a same-ID rewrite that keeps the file at least as large, which a file
source today reports as `Grown` and then reads. **T7** the pin to a private spool. **T8** the swap,
with the official `bigfileperf` baseline recorded on a quiet machine first, `file_source_trim` on
deactivate, and the deleted-file decision above. **T9** delete the SEH shim, `Source.guarded` and
`safe_copy`, and amend CLAUDE.md's Buffer row and the "never lock the user's file" rule to
Amendment 1's text.

## 6do. Reopen by identity, sliced holds, stride hashes and the pin (2026-12-10, v0.107.0, branch `feat/block-read-pin`)

*Version: 0.107.0, not 0.105.0 — the Prism batch (§6du, 0.105.0) and Obsidian parity batch 2
(0.106.0) merged while this branch was in review; rebased onto `main` 7a4f435.*

The block-read spec's **T0, the T5 carry-overs (Amendment 2), T6 and T7**
(`docs/superpowers/specs/2026-12-09-block-read-source-design.md`). **No user-visible behaviour
changed for any real document** except two: a mapped document (16 MB or more) now gets its prefix
verified against stride hashes on every growth, and every save's commit now retries a brief sharing
error. Documents still map their file; the file source, the pin and `src_damaged` run only under the
test switch `doc_source_threshold` until T8.

### T0 — the baseline, before anything moved

`bench/RESULTS.md`, section "Big-file baseline on the mapped storage (2026-12-09, block-read spec
T0)", raw outputs in `bench/bigfileperf/2026-12-09-before/`. Main at `7321932`, `build.bat release
tests`, three fixtures (4.5 GB log, 1 GB one-line, `bench/data/test_1024MB.txt`), warm ×3 and
`--cold` ×3, medians with min–max; CPU load sampled before every run (2.4–8.9 %, never waited). The
section ends with spec §7's thresholds turned into numbers per fixture — **T8 is judged against that
table**. Two queries were added to `bigfileperf` that match nothing (`status=999`, `status=9\d\d`):
the find bar's 100,000-match cap stopped `the` after 66.8 MB and `\d{4}-\d\d` after 9.8 MB of the
generated logs, so those rows never measured a scan.

### Reopen by identity and sliced holds (Amendment 2a, 2c)

- **Every reopen is `OpenFileById`** with the volume + file ID recorded at open; the volume root is
  opened (attributes only) as the hint for the call and closed before it returns. A file another
  program **renames** stays readable; a deleted or replaced one (`move_over`, `replacefile_over`,
  `delete`) cannot be reopened and the source goes `Changed`. A volume with no file ID is refused at
  `file_source_open`.
- **Sliced holds.** A held handle (index, pin) is closed once it has been open
  `FILE_SOURCE_SLICE_MS` (50) and no read is in flight; the job's next read reopens it by ID, with
  the identity check. Measured: a second process retrying `MoveFileExW` back to back landed after
  **48 ms** of a job that had done 952 reads, and the job then saw `Changed` and stopped with no
  byte of the new file. Control (slicing off): exit 5 for the whole 1.5 s budget.
- **A sharing violation on reopen (32/33)** is retried (2/5/10 ms) and then refuses THAT read
  without going hard; the next read tries again.
- A failed `CreateEventW` is `Io_Error`, never a short read with `Ok`. `file_source_close` asserts
  `users == 0 && holds == 0` (a test hook records instead). `markdown.odin` asks
  `doc_is_file_backed`.
- **`atomic_write_commit` retries** 10/20/40/80 ms on 32/5/1175/1176, around `ReplaceFileW` and
  around the `MoveFileExW` fallback, separately. Fault injection in `savestreamtest`.
  `longpathtest`: 20/20 green.

### T6 — stride hashes

`base.stride_hash` (64-bit, four lanes) and `base.Stride_Hashes` (one per 64 KB stride, published
in order behind an atomic count). The index worker publishes one per stride on its first scan — for
a file source into the source, for a **mapped document into `doc.shash`** (kept across the detach,
dropped by a save).

- **File source:** every cache fill and every whole stride of a stream read is compared with its
  published hash; a mismatch is `Changed`. This is the one detector for a same-ID rewrite that keeps
  the file at least as large, which size and mtime report as `Grown`.
- **Mapped documents, today:** `doc_verify_prefix` checks a rotating **sweep** of the published
  strides — 32 of them plus the first and the last, a different share on each growth, so every
  stride is checked once in `ceil(n / 32)` growths — plus the absorbed bytes `[L, old)` against
  `pt_read` (in full up to 256 KB, two edges and 8 moving samples above), on top of the old
  head/tail/sample witness. *(Review round 1 changed this: as first landed it checked EVERY
  published stride up to 64 MB and every absorbed byte up to 16 MB, on every growth — see below.)*
  **The T5 reviewer's repro is closed** for a change in the growth's sweep: an 18 MB mapped log
  rewritten in place with one byte changed between samples 4 and 5, plus an append, is refused and
  reloaded; a change outside it is reached by a later growth's sweep (`diskmergetest`'s tail loop).
  The old byte never reached the save even before, because the mapping is coherent with the writer
  — the wrong *decision* was the bug; T8's cache would have made it a splice.
- **Cost** (`bench/RESULTS.md`, "Index cost of the stride hashes"): index build medians −0.6 % to
  +5.7 % warm, +1.8 % to +5.5 % cold on the three T0 fixtures; the one-line fixture's cold row
  read +15.5 % against the T0 median but **+3.6 %** re-measured interleaved with the baseline exe
  (cold disk reads moved between the two hours, not the hashing). Inside the 15 % budget, so the
  hashes stay in the index scan. **Re-measured on a quiet disk in review round 1: +11.1 %, which
  puts that row AT its recomputed T8 gate** (`bench/RESULTS.md`, "The oneline1024 cold index row,
  re-measured"). The per-growth cost of the verify is the review-round table below.
- **Window left (spec D10):** a stride not yet hashed, changed in place, read before the index
  reaches it.

### T7 — the pin

**The rule: a document with unsaved edits never depends on bytes another program can change.**
`doc_pin_poll` runs once per frame for every tab (`main.odin`, after the fault reaction). A
file-source document that becomes modified starts `file_source_pin_start`: a worker copies the
original in 1 MB chunks — each a checked stream read, so the identity, the post-read stamp and the
stride hashes all apply — into `spool-<pid>-<n>.tmp` under `%LOCALAPPDATA%\Newtpad\spool`
(`NEWTPAD_SESSION_DIR\spool` in tests), `CREATE_NEW`, `TEMPORARY | DELETE_ON_CLOSE`, share-read
only. Refused up front when the spool's volume has less than `len + 256 MB` free. When the copy
completes, `pinned` flips atomically: every read is a positioned read of the spool and the
original's handle is retired. Status: `Securing original… N%`; `[NOT SECURED …]` when refused.
Leftover spools are swept at startup (a live one refuses the delete). `doc_close` joins the pin.

A change the source sees before the pin completes — a pin that fails `Source_Changed`, or a read
fault — makes a dirty document **`src_damaged`**: the source is frozen (cached blocks still served,
nothing new ever), the status bar says `[ORIGINAL CHANGED ON DISK - parts of this document may be
lost]`, and a save to the same path asks first (`commands.odin`, `save_checked`). A clean document
reloads.

### Tests and sabotages

`srctest` (now ~25 s) and the new **`pintest`** (one argument, needs `NEWTPAD_SESSION_DIR`, ~4 s).
pintest drives real documents through the frame loop's two steps while a second process changes
the original: pinned then `move_over` / `create_always_same` / `delete` → the buffer is the edit
plus the old file **byte for byte**, and Save As writes exactly that; a change during the pin or
with the pin disabled → `src_damaged`, no byte of the new file; no space → refused, no spool; a
clean document reloads; leftovers swept. `diskmergetest` gains the 18 MB between-samples repro and
the verify-cost line. `tablesorttest`'s cost gate is now a **byte count** (see below).

| Guard | Sabotage | FAIL lines (abridged) |
|---|---|---|
| commit retry | no retry | 5 rows, e.g. `replace: 32 x3, then it lands (… attempts replace 1 move 1 …)` |
| retry only on sharing errors | retry any error | `a non-sharing error is not retried (… replace 5 move 5 …)` |
| transient not hard | transient → hard | `…the source stays Io_Error, one transient refusal counted (+0)` |
| lock never held across I/O | lock around the read | `…leaves the lock free (stalled true, lock free false)`; owner's read 77946 ms |
| event failure | short read, Ok | `CreateEventW fails: … (0 bytes, Ok)` |
| no-ID refusal | accept | `…file_source_open refuses (ok true)` |
| close check | none | `…trips the check (users -1, holds -1)` |
| slicing | `slice_ms = max` | `sliced: the rename-over landed (exit 5) after 1530 ms …` (+3) |
| reopen by ID | reopen by path | `rename_away: the file still reads … (0 / 0 bytes, Changed)` |
| stride check on read | none | `cached: rewritten in place … (64 bytes, Grown)` (+5, incl. the mid-copy pin) |
| pin swap | never set `pinned` | `move_over after the pin (exit 5) …` (+7) |
| space check | none | `one byte short of len + margin: refused (Running None) …` |
| pinned retires the handle | keep it | `…the original's handle is retired (open true)` (+5) |
| absorb hash verify | off | `the growth is refused as an append … (appended 100, …)` |
| index publishes hashes | off | `…published every stride hash (0 of 275)`; pintest `create_always_same mid-pin … src_damaged false` (+3) |
| dirty fault → damaged | → recovered | `…the document is src_damaged (false)` ×2 |
| spool DELETE_ON_CLOSE | off | `…one spool while open, none after close (1, 1)` (+3) |
| sweep | deletes nothing | `spool-* removed (false)` |
| sort reads once | re-read per key | `…2 keys read the file once, like one key (823562909 bytes against 411783503)` |
| pin starts on an edit | never | `move_over: the edit starts the pin (status "" …) … (pinned false …)` (+19; the Save As row then fails with `Source_Changed`, which is the save abort doing its job) |

### What this batch got wrong

- **`tablesorttest`'s ratio gate measured nothing.** It is not noise: at idle, best of 5, 2 keys
  cost 1.79–1.85× one key against a 1.80× bound (the 1.47–1.52× in its comment were single runs
  whose first build paid the warm-up). And the regression it claimed to catch — a pass per key —
  measured 1.81–1.98×, inside the spread: the line read is a small share of a build dominated by
  the comparator. Replaced with a counting `Source`: the 2-key build must read no more bytes than
  the 1-key one (exact, load-proof); the time ratio is printed and WARNs at 0.95k. 20/20 green under
  ~65 % CPU load. Side finding: the build reads ~4 KB per 26-byte row (411 MB for a 2.6 MB file),
  `pt_line_end_cap`'s read-ahead — harmless in memory, worth a look before T8 puts a file source
  under a sort.
- Two of my own sabotages were wrong on the first try (one left the hook outside the lock, one
  removed only one of the two slice-close sites) and passed; the table above is the corrected run.
- `srctest` waits used `time.sleep(1 ms)` loop counts as timeouts; a sleep is a timer tick (~15 ms),
  so "20,000 iterations" is five minutes, not twenty seconds. `dm_index_wait` waits by the clock.

### Deviations and what the spec got wrong

- **Slicing only helps a program that retries tightly.** The gap between slices is the reopen
  (~0.1 ms per 50 ms). A back-to-back retry lands within one slice; a save that sleeps between
  tries (our own 10/20/40/80 ms commit retry, most editors' none) almost never does. The spec's
  "short retry budget" holds only for the tight retrier.
- The pin starts while the index may still be running; a stride it copies before it is hashed is
  window D10, same as any read. *(Review round 1 narrowed this: see "the pin copied a mix".)*
- `fsmutate` (outside the listed files) gained `move_over_retry <path> <ms>`.

### Review round 1 (four commits on top)

**A growth cost the main thread 12-14 ms at 63 MB.** `VERIFY_HASH_FULL_MAX = 64 MB` re-read and
re-hashed the whole prefix on every growth of a tailed log, and up to 16 MB of absorbed bytes were
compared too — against ~0.1 ms for v0.104.0's witness. Now a growth checks a rotating sweep (above)
and samples absorbed bytes past 256 KB. Measured in release (`build.bat release tests`,
`NEWTPAD_GROWTH_MB=20,63,1024 newtpad diskmergetest`, load 12 %), steady state (detached), 16
growths each, a one-line append per growth:

| size | strides | merge p50 | merge max | first open after the write, alone (p50) |
|---|---|---|---|---|
| 20 MB | 320 | 0.54 ms | 0.59 ms | 37.8 ms |
| 63 MB | 1008 | 0.58 ms | 0.85 ms | 114.5 ms |
| 1 GB | 16384 | 0.57 ms | 1.23 ms | 1769 ms |

The sweep was 64 strides first: 0.89 / 1.02 ms p50 at 20 / 63 MB, at the 1 ms budget, so it is 32.
(Replaces the debug-only "47.8 ms at 17.2 MB", which was mostly the open in the last column.)

**The last column is a finding, not ours to fix here, and it dwarfs everything else.** The first
open of the file after another process wrote it costs ~1.8 ms per MB on this machine, in every
absorb, since v0.104.0 and before (`doc_absorb_append` opens a reader per growth). It is real-time
AV, and it depends on WHO wrote and opened: with the unsigned test exe writing and opening, 37.8 ms
at 20 MB; with PowerShell appending to and opening the same 200 MB text file, 0.1-0.8 ms. So what a
real logger plus the signed release exe pay is **unmeasured — owed before anyone tails a 1 GB log
on this build**: 1.8 s of main thread per growth would be a frozen window once a second.

`diskmergetest` gained the reviewer's tail loop, permanent and bounded (~11 s debug, most of it
the AV open at 200 MB): a writer thread appending CRLF lines the whole time, the watcher's poll,
`doc_take_disk_change`; 20 MB and 200 MB (`NEWTPAD_GROWTH_MB` overrides, and makes the measured
growths 16 instead of 8) must be 0 reloads (`doc_reload_count`) with the buffer equal to the file
at the end, then the measured growths, also 0 reloads; and one byte changed in place at 1 MB
partway through must be **exactly one** reload, with the buffer equal to the file.

**The pin copied a mix.** Reproduced as the reviewer wrote it: 20 MB, no index run, the block at
5 MB read (cached), one byte there rewritten in place (same ID, same size), an edit: the pin copied
the new byte, pinned, `src_damaged = false`, state `Grown`; the cache showed 'A', the spool held
the new byte, and eviction would have changed the buffer silently. `File_Source.seen` now records
the hash of the FIRST read of each stride by anyone (a cache fill, the index, the pin; one CAS'd
`u64` per stride); a refill, the pin's copy and the index's scan must agree with it or the source
goes hard. The pin also **publishes** its hashes (`stride_hash_offer`), so later fills and absorbs
are held to the spool, and the index compares every stride it scans rather than skipping published
ones. `stride_hash_publish` now serialises its writers (the index and the pin can reach the same k
together). Result: the repro is `src_damaged`, never pinned, the cached old byte on screen, no byte
of the new file. **The window that is left, stated plainly:** an in-place, same-size change to a
stride that nothing has read or hashed yet, made before the first edit's pin reaches it, is
undetectable without a full hash — there is no earlier read to disagree with, so the pin's copy is
the first truth there is, and the buffer shows it consistently (pintest's no-cache row asserts
exactly that). The index closes the window as it advances.

**NITs.** A pin refused for no space is retried each minute (the space check writes nothing); one
refused for a spool error, after the next edit and at most once a minute; the status bar says
which (`pin_retry_ms`, test-overridable). `spool_path_new` adds the wall clock and skips existing
names (a same-pid leftover from a dead run failed every pin with `Spool`); **not separately tested**
— a same-pid previous run cannot be staged in-process. `save_checked`: `save_same_path` (case and
separator insensitive) and No now opens Save As — the dialog half is untestable headless; the
compare has a pintest row. pintest's waits are clock-bounded (`pnt_within`, 20 s): under the
retry sabotage it finished in 15 s, where a stuck loop used to cost ~5 min each. **The "undo to
clean" case the review asked to drop does not exist** on the branch (no pintest or srctest row
undoes anything); nothing was removed.

| Guard | Sabotage | FAIL lines |
|---|---|---|
| no false mismatch | `verify_against_hashes` always refuses | `FAIL 10 growths, every one absorbed: no reload (10)`; 200 MB `(2)`; `...16 of 16, 16 reloads`; poke `exactly one reload (11)` (8 failures) |
| the sweep rotates | `first := 0` | `the growth is refused ... (appended 100, ...)`; `exactly one reload (0)`; `the buffer is the file ... (first difference at 1048576)` |
| the pin checks its copy | skip `file_source_note_hash` in the pin | `cached, then changed in place: ... src_damaged false, pinned true (state Grown)`; `no byte of the new file in the buffer ...` |
| a cache fill is a witness | fill records nothing | `precondition: stride 80 cached and its first read recorded (false)` + the two above |
| the pin is retried | `doc_pin_retry` never runs | `space back: retried once ... (pinned false, retries 0)`; `after an edit: retried once ... (pinned false, retries 0)` |
| path compare | `==` | `case and separators do not make a different file; a different name does` |

**Third-party savers during a held job (Amendment 3, measured by the reviewer, decided):**

| Saver, while a job holds the source (50 ms slices) | Lands |
|---|---|
| Newtpad's own save (`ReplaceFileW`, 10/20/40/80 ms retry) | 12/12, first try |
| a `MoveFileExW` saver with sleeping backoff | 0/12 |
| the same, with the handle closed ~10 ms in every 50 ms slice | 12/12, at +22 % warm index cost |

**Decision for T8: keep 50 ms slices with NO forced gap.** Newtpad's own saves are unaffected; a
third-party `MoveFileExW` saver with backoff may fail while a multi-GB index runs. The 10 ms gap is
the known remedy if a user reports it — not implemented.

`srctest` once failed `replacefile_over: ... exits 1175 (want 0)` (a second process's
`ReplaceFileW` refused, `ERROR_UNABLE_TO_REMOVE_REPLACED`) and passed on every rerun; the case
touches no code this round changed. Logged as a flake to watch, likely AV holding the file.

### Owed

**T8** the swap, judged against §T0's threshold table with after-runs on a quiet machine, plus
`extmutatetest` (a second process during a real index/search/pin, end to end), the save rebase after
a commit (today a save over a not-yet-pinned source makes the next read reload the saved file), the
search worker's hold, and `file_source_trim` on deactivate. **T9** delete the SEH shim,
`Source.guarded` and `safe_copy`, and amend CLAUDE.md's Buffer row and the never-lock rule. The
**"file is gone, N MB not available"** state for a clean tab whose file was deleted (today:
recovered copy with gaps). **Hot exit over 128 MB** via a persisted spool. From review round 1:
**the first-open-after-a-write cost** measured with a real logger and the signed release exe
(1.8 s per growth at 1 GB with the unsigned test exe; a frozen window if it holds); **the T8 cold
index gate for oneline1024** has no room once the hashes are in (+11.1 % against a 1.10x gate):
judge it against a with-hashes baseline or make the hash cheaper, and say which; the 10 ms slice
gap if a user reports a failed save during an index (Amendment 3).

## 6dp. Context menus act on a target, and the editor has one (2026-12-09, v0.104.0, branch `feat/context-menu`)

Spec: `docs/superpowers/specs/2026-12-09-context-menu-design.md`. Tasks C1–C5 of it; C6–C9 are owed.

### The target model, and why

A context menu now carries a `Menu_Target` (menu.odin): the surface, the document **by gen**, the
document's `offset_epoch` at capture, and the surface's payload (`Text_Target`, `Gutter_Target`,
`Preview_Target`, `Header_Target`, `Tab_Target`). `command_table` grew a `target` column; a `.Menu`
command resolves through `menu_cmd_col` / `menu_cmd_tab` and refuses with
`MENU_TARGET_STALE_NOTE` when the target is gone. A context pick of an `.Active` command on a document
surface goes through `menu_target_apply` first, which puts the captured selection back, so Copy
copies what was right-clicked even if a find merge moved the selection under the open menu.
`Document.offset_epoch` bumps on every write that can move a byte offset: `pt_edit_replace` (except
a pure append at the end — a tailed log keeps its menu), `apply_snapshot`, recovery and a forced
reload. U-04: a `.Menu` command is never in the palette or `keys.txt` — `command_in_palette` reads
the column, and `palettetest` walks every `Command_Id`.

### What was wrong with the old menus

- `ctx_col` and `ctx_tab` were **slots and columns read at pick time**: close the tab, let a new one
  land in its slot, and Close Tab closed the newcomer (`ctxmenutargettest` (c) reproduces it).
- Down on a context menu took `open < 0` for the bare bar and **replaced it with File**.
- The dropdown's draw **resolved scroll itself**; the height sum measured the filter's search row at
  0.4 of a row, so the last value fell off an unscrolled list; a context menu at the right edge slid
  under the pointer instead of flipping. A tab switch or DPI change left the menu up over the wrong
  document; the palette's exclusion of menu commands was a hand list of six.

### One producer

`menu_layout` is the dropdown's only geometry: box, rows (`Menu_Row_Rect`), lane, bar. The draw, the
hit-test, the wheel and the scrollbar read it; `menu_settle` resolves scroll in the input phase.
`ctxmenuseamtest` holds the drawn rows (`Menu_Draw_Trace`) against it over 792 menus and checks
`doc_caret_point` (the Apps-key anchor) against `doc_draw`'s caret — both go through
`row_caret_point`. **Corrected in review round 1:** as first landed, the trace appended the
LAYOUT's own `Menu_Row_Rect` (and the layout's box), so it compared the producer with itself — a
draw changed to `y := y0 + sx(1) + f32(i - L.top) * MENU_ITEM_H` (ignoring separator heights)
passed `ctxmenuseamtest`, `menutest`, `menuseam` and `ctxmenusurfacetest`. The trace now records
the panel quad and each row's `{i, y, h}` as handed to the quad and text calls; that sabotage
fails it (`row 5 drawn at {y = 141}, laid out at {y = 124.2}`). It was the only draw trace this
branch added; `doc_draw`'s returned caret is what the caller paints, so the caret check is sound.
Right presses below the tab strip have one reader, `frame_context_press`, routed
by the pure `ctx_press_route` (truth table in `pressroutetest`); picks run only as
`doc = frame_menu_command(` (`stalefocustest`'s source guard).

### Owner's decisions, as built

Short menus exactly as spec §4 (editor: Cut, Copy, Paste, Select All | Find, Filter Lines; gutter:
Copy, Cut | Toggle Bookmark). A tab switch closes the menu. A gutter right-click selects the line
unless a selection already covers it. No menus on status cells or find fields (consumed). A right
press outside an open menu closes it and reopens at the new point. Typed characters are swallowed
while a context menu is open; a right press while the left button is held is ignored.

**Ctrl chords while a context menu is open close it and do nothing else** (Ctrl+C, Ctrl+W…). ui-spec
§6 says nothing about dismissal, so this is recorded as the decided behaviour rather than changed:
Esc and a click outside close without acting, and so does any other chord. Revisit only if the owner
asks for chords to fall through.

### Review round 1 (2026-12-10)

- **Column-selection targets.** `Text_Target` now carries the rectangle's four corners. Find's
  first merge (`find_select_current`) clears a block WITHOUT bumping `offset_epoch`, and the pick used
  to re-impose a collapsed anchor/cursor: Cut and Copy did nothing, Paste inserted at a point.
  `menu_target_apply` now puts the rectangle back when the epoch matches, and refuses with the stale
  notice when the view cannot hold one (filter, wrap). `ctxmenutargettest` (f); with the old branch
  restored it prints `FAIL Copy after find cleared the block copies the captured rectangle
  ("sentinel", want "bc\nfg")`.
- **Shift+F10 is implemented.** One path, `context_key` (window.odin), queues the bare `.Apps`
  event for: the Apps key's RELEASE (its down is swallowed), Shift+F10's first down (Ctrl and Alt
  excluded), and a `WM_CONTEXTMENU` with lParam -1 from anything else. Neither key reaches
  DefWindowProc, so it cannot raise a second request or arm the F10 `SC_KEYMENU` loop on the up
  (`f10_ctx` swallows that up too). A `WM_CONTEXTMENU` with a point queues nothing and goes on to
  DefWindowProc (system menu over the caption, nothing over the client). Drive mode filters real
  `WM_CONTEXTMENU`; the driver allows `shift+f10` and still refuses bare F10, Alt+F10, and Shift+F10
  while a `mods` Alt is held. Verified hidden (`ctxfix`): Shift+F10 and Apps each dispatch exactly
  one `Context_Menu`, the box opens at the caret, menu-bar mode stays off, and the instance keeps
  answering (Esc, Ctrl+Home, typing). `seamtest.py`'s fast gestures now check both.
- **Driver `layout` for menus** reads the panel (`items_y0`, `h`) and rows from `menu_layout`
  instead of probing `menu_item_at` over `menu_dropdown_rect`'s box, which began 1 px above the rows
  and so dropped the editor menu's last row (`menu.item[6]`). With the old code restored,
  `seamtest.py` prints `FAIL apps: layout reports every clickable row of the editor menu
  ([0, 1, 2, 3, 5])`.

### What went wrong

- Adding the `target` field broke 125 positional `{title, category}` rows; they now carry `.Active`.
- `menutest`'s preview Copy probe read live state; the row now reads the target, so the probe
  captures one the way the right press does.
- `menuseam`'s before line was not captured before editing; it was taken from a detached worktree at
  `7321932`. Identical before and after (16/16 diverge; idempotent true).
- `tablesorttest`'s 1.80× timing gate failed under load — on the base build too (1.88×). Not this
  branch.

### Owed

**C6** (the filter-list menu; its right press is consumed today), **C7** (the grid cell menu, with
Filter to This Value; consumed today), **C8**, **C9**. The Apps key and Shift+F10 do nothing in the
table grid or the filter list yet. Shift+F10 was verified through the driver's injected messages
(the same wnd_proc path), not a physical keyboard: the owner's first real press is the check that
Windows delivers nothing extra.

## 6dr. Obsidian parity, batch 1: a measured reference, a ledger, and the typography (2026-12-10, v0.101.0, branch `feat/obsidian-parity-1`)

Wyatt: "I want the markdown previewer to look the exact same as obsidian's in every situation". This
batch makes "exact" a test rather than an adjective, fixes the audit's parser bugs (MD-04/05/06/07/10),
and does the typography and spacing. Batches 2–4 below own the rest.

### What "exact" means now

`tools/obsidian-ref/` (README there is the manual):

- **References.** `refresh.mjs` drives an isolated Obsidian 1.12.7 over CDP. For each fixture it
  records the reading view's box tree: rects, text-line boxes, computed styles and Chromium's
  resolved platform font per node. It pins a 1280×4000 viewport at dpr 1 and webFrame zoom 1.
  Configs are `dark-r700` and `light-r700`, and only dark is compared until batch 4 brings the
  themes. Fixtures (31, `fixtures/*.md`) and refs (~360 KB, deduplicated and delta-encoded styles)
  are checked in `-text`, so they stay byte-exact.
- **The Newtpad side.** The debug driver's `preview` command dumps the same tree from the real
  layout pass (`md_pass(..., dump)`, grouped into Obsidian-like containers by `md_dump_nodes`).
- **The comparer.** `compare.py` works in order: structure, then geometry (±1.5 px), then style.
  Colours compare as sets of theme roles, and markers compare as kinds.
- **The ledger.** `known-diffs.json` holds one row per known difference, each with a class and an
  owning task:
  - **A**: we are wrong and a batch owns the fix.
  - **B**: an accepted approximation or a capture artifact, with the reason stated.
  - **C**: out of scope for now (math, Mermaid, images).

  `run.py` fails on a NEW difference AND on a ledgered one that has gone. A fix therefore has to
  delete its rows (`--write-ledger`), and a regression cannot hide.
- **Self-tests.** `run.py` gates on the comparer's own selftest: 9 sabotages, one per rule.
- **Sweep.** `sweep.ps1 -Parity` runs the suite as an extra step.
- **One namespace per worktree.** Set `NEWTPAD_OBSREF_NS`. During this batch a batch-2 worktree
  shared `obsref`, and its pre-fix build answered my runs. The symptom was a `tasks` dump showing
  an uppercased h6.
- **Rebuild before trusting a run.** The suite and the side-by-side script drive whatever
  `build\newtpad.exe` is. One set of PNGs here was taken from a still-sabotaged binary.

**Obsidian rules (owner, 2026-12-09):**
- Only the isolated test instance may be launched, closed or placed. Identify it by port 9333 or
  its scratch `--user-data-dir`, never by process name.
- Use CDP, never synthetic input.
- A placed window goes on the right monitor (2560,32, 1920×1200), not activated.
- **The real vault "Main" and `%APPDATA%\obsidian` are never deleted, modified, moved or written
  to, and Main is never opened in the test instance.**

### The architectural finding

The preview is a **flat list of per-line blocks**. Obsidian is a **container tree**: a `<li>` encloses
its nested list, a blockquote encloses its paragraphs, a callout is a box. Most of what is left in the
ledger is that one fact:
- per-line quote blocks with gaps between them, where Obsidian has one `<p>`
- a nested item's parent box
- indentation guides
- callouts
- a table's wrapper margin

Batch 2 adds a container path; patching the flat list further would be the sixteen-bug shape again.

### What changed in behaviour

- **Every source line break renders as a break.** This is Obsidian's default (strictLineBreaks
  off). It was CommonMark's space-join. mdjointest changed deliberately:
  - joined content is now `"alpha\nbeta\ngamma"` and similar
  - its three former "not a hard break" controls (no marker, one trailing space, a trailing tab)
    now expect 2 line boxes
  - mdtest's "a paragraph JOINS into it" now expects the probe to move exactly one line rather
    than 0
- **Headings.**
  - Exact sizes (25.888 px …) and line heights, with CSS leading: the box may be shorter than
    the ink (`shape_spans(css_leading)`), and the admit test reads the ink bottom.
  - h1–h3 draw Segoe UI Bold (a new `.Heading` font set); h4–h6 and `**bold**` draw Semibold
    (Obsidian's 600; Segoe UI's bold file is now `seguisb.ttf`).
- **Code** draws on a new `.Code` set (Cascadia Mono, then Consolas) at 0.875 S. It no longer
  follows Settings > Font.
- **Blank lines** no longer spend the gap: paragraph, blank, heading is 40 px, not 56.
- **Lists.**
  - Items carry 0.075 em padding instead of a gap below, so they are 26.4 px and touch.
  - Leaving a nested item adds each closed level's padding.
  - Markers sit on the text baseline in the muted tier (Obsidian's `--text-faint`; was Accent).
  - Ordered markers are "1. " flush to the text.
  - Nested ordered items step 3ch.
  - The task box is 1 em, 1.5 em left of the text.
  - Done tasks are struck through.
- **Rules** have 32 px margins.
- **Links** are always underlined in the preview.
- **`md_column` defaults to Centre**, Obsidian's readable width (`settings.odin:312`). It is
  persisted, so an existing settings.txt keeps its value.
- **`Glyph_Key.px` is 1/64 px**, not a truncated u16, so fractional sizes no longer share atlas
  entries.
- **Two latent bugs found by the new geometry.**
  - `md_probe_back` counted the walk's unusable first block toward its height, so an up-scroll
    lost its remainder.
  - A `faces:` fixture and a `band[fence]` fixture had gone vacuous. Both are re-sized, with the
    sweep that sized them recorded.
- **T5 (audit):**
  - MD-04: hit-test at the drawn origin.
  - MD-05: no h6 caps.
  - MD-06: a fence closes only on its own marker.
  - MD-07: a table needs a delimiter row.
  - MD-10: delimiters open only when a closer follows. `*` has no flanking test, as in Obsidian.

### §6de's parity claims were never measured

§6de said the preview was rebuilt "against Obsidian". It was rebuilt against Obsidian's **app.css
read as text**, never against a running Obsidian. The capture showed that several of its readings
were wrong:
- code is 14 px, not `--font-smallest` 0.8 em
- heading weights are 700/680/660/640/620/600, not "700 everywhere"
- bold is 600
- rules are 32 px
- list spacing is padding, not a gap

Treat any parity statement older than this section as unverified.

### Ledger

| | rows | by kind | by construct |
|---|---|---|---|
| T4, first honest ledger | 264 (A 252, C 12) | geometry 142, style 77, text 17, structure 15, lines 13 | list 85, heading 73, paragraph 36, quote 36, code 24, table 5, rule 4, callout 1 |
| after T5 | 261 | | |
| after T6 | **107** (A 90, B 5, C 12) | geometry 43, style 32, structure 13, text 12, lines 7 | quote 33, paragraph 22, heading 18, list 15, code 12, table 5, callout 1, rule 1 |

The 107 remaining rows by owner: b2-containers 39, b4-colour 27, b3-code 15, b3-substitutes 12,
b2-syntax 6, b2-table 6, T6-code 2 (B, a Chromium platform-font artifact).

### Verification

`tools\sweep.ps1 -Parity` on the rebased HEAD: 135 modes, 0 red, 391 s; parity 107 differences,
all ledgered. `odin test src\base` 260/260, `odin test src\ui` 20/20. Sabotages that went red:
- blank-run transparency removed: `FAIL new: headings-all ... gap-above obs=40.0 npad=56`
- list padding removed: `FAIL new: tasks ... height obs=26.4 npad=24`
- `md_probe_back` fix reverted: mdjointest `coming back lands on the same anchor (px 16.0, want 0.0)`
- comparer self-test: 9 sabotages, one per rule; a ghost ledger row and a deleted one both FAIL

### What this batch got wrong

- **The first reference capture failed its own viewport assertion** (dpr 0.913, from the
  instance's zoom level).
- **The ledger compared markers as booleans and colours as single roles.** Both were wrong for
  Chromium (`::marker` has no element; `--code-normal` equals `--text-normal`).
- **A -U0 patch split misplaced hunks.** -U3 per-hunk splitting replaced it.
- **One build ran before the coordinator's gate.** It was disclosed at the time.
- **The namespace collision and the stale-binary PNGs above.**
- **Spec errors the measurements exposed:**
  - heading weights
  - bold weight
  - `*` flanking (Obsidian italicises `2 * 3 = 6 and 4 * 5`)
  - pipes inside code spans still split GFM table cells

### Owed

- **Batch 2: containers.** Blockquote paragraphs, nested `<li>` boxes, indentation guides,
  callouts, table wrapper and font. Also Obsidian syntax: highlight, tags, wikilinks, footnotes,
  comments, closing `##` hashes.
- **Batch 3: code and substitutes.** Fence syntax colours, indented code, labelled source for
  math and Mermaid, local images.
- **Batch 4: Obsidian Dark/Light themes.** Heading, link, marker and done-task colours, then turn
  on the light config.
- **Not caught by the comparer** (no box to compare; seen in the side-by-sides):
  - inline-code padding should advance the text (Obsidian shifts the following text 8.4 px)
  - the external-link icon
  - `1)` markers render as `1.` in Obsidian

## 6dq. Language definitions: one `.lang` file per language (2026-12-09, v0.102.0, branch `feat/lang-definitions`)

"Linting" in the owner's request means **colouring**. Newtpad now colours a language from a
declarative definition. A definition is either a built-in embedded from `src/program/langs/*.lang`
or a user file in `<session root>\languages\` (honours `NEWTPAD_SESSION_DIR`). The first wave of
built-ins is in that format. Three hand lexers (PowerShell, cmd, C#) learned their languages'
real shapes. The user reference is `docs/languages.md`. The design spec is
`docs/superpowers/specs/2026-12-09-user-colouring-design.md` (§1).

### The format, and why

The three audit proposals were:

1. TextMate/Sublime grammars, which means regex;
2. a Lua-ish scripting hook;
3. a declarative table.

Owner decisions picked the third: **a strict TOML subset**, so the file colours as TOML in
Newtpad itself.

- **Inert data only.** The file holds keys, strings, integers, bools and string arrays. It has
  no includes, paths, commands or inline tables. It cannot read or run anything.
- **All or nothing.** Any error rejects the whole file, and the last good version stays in use.
  The notice reads `[name.lang:LINE: msg -- not applied; its last good version stays in use]`.
  A half-loaded grammar would mis-colour a file with nothing to say why.
- **Warnings still load.** Unknown keys and tables, and `[[sample]]` mismatches, are warnings.
- **Roles, never RGB.** Only the 24 foreground roles in `LANG_FG_ROLES` are allowed. Fill roles
  are refused by name.
- **Claims and replacement.** A user file may claim any extension, including built-in ones like
  `.log`, and replaces a built-in by `id`. `rules.txt` is unchanged.
- **Self-test.** `[[sample]]` golden spans run on every load. Every built-in ships with some, and
  `langtest` holds them.

### Why no regex

`core:text/regex` renumbers captures when a group does not take part, and `roles = [...]` is
keyed by group number. It is also a Pike VM, and its semantics are block-scoped. These patterns
run per visible row, per rule, on the frame path.

`lang_pat.odin` is instead a ~700-line possessive PEG:

- no backtracking: quantifiers never give back, and `|` is ordered choice;
- each attempt is linear in the line;
- groups are fixed by `(` position, and a group in an abandoned branch is cleared;
- caps of 200 bytes, 128 nodes, 9 groups and depth 4.

The authoring cost is documented: `\w+x` never matches, and `(m|ms)\b` fails on `30ms`.

### The bounded-resync state model

`Lex_State` stays one byte:

- the low 4 bits are the multiline region number (1..15);
- the high 4 bits are the nesting depth minus 1.

**Matches never change state.** A match is cut before any comment marker or region `begin`, and
group spans are clamped to the match. So the state depends only on the structural scan: not on
the rules, the step budget, or the size of `out`. The tests run with a budget of 0 and with
`out` empty to prove it.

Resync uses a **single anchor**: the common `end` of the multiline regions. `resync_reject_all`
is set when any of these holds:

- a region toggles (`begin == end`, like Python's `"""`);
- a region nests;
- the multiline regions have more than one distinct end.

The validator then refuses every candidate. *Round 2 changed what happens next, and round 3
narrowed it:* for these definitions only, a window that cannot be resolved (`cap_hit`) does not
guess `.Normal` while an index is building or owed -- the rows are drawn uncoloured until it lands,
then repainted. Everywhere else a cap hit colours from `.Normal`, as on `main` (see "Round 3"
below).

### The budget

`LANG_ROW_STEPS :: 2048` pattern steps per line, shared by all `[[match]]` rules. When the budget
runs out:

- the rest of the line gets no match spans (it is never coloured by a guess);
- the structure scan still runs;
- `budget_hits` and `hot_rule` feed one notice naming `file:line` (`langs_frame`).

The value was measured rather than guessed. A step costs ~6.6 ns. The first value, 8192, cost
2.8 ms per 60-row frame on an adversarial line without ever hitting the budget, and `langperftest`
failed on it. 2048 measures **849 µs** worst-case for a 60-row frame (gate 1000). A realistic
Python frame is **24 µs** (gate 200). *Round 2:* that number bounded the rules, not the frame --
see below; every loop is now charged and the worst frame is **925 µs**.

### Built-ins: data vs hand lexers

**Data (17):**

- python, dockerfile, makefile, reg
- jsonc, diff
- iis-log, access-log, syslog
- lua, ruby, php, kotlin, swift
- vue, svelte, handlebars

**Aliased onto existing hand lexers:**

- JSON Lines (`.jsonl`, `.ndjson`) uses the JSON lexer.
- JSX/TSX use the JS/TS lexers.
- `.bash`/`.zsh` use the shell lexer, and `.psm1`/`.psd1` the PowerShell lexer.

**Stay hand lexers:** C/C++/C#/Java/JS/TS/Go/Rust/CSS/SQL/shell/PowerShell/cmd/JSON/XML/YAML/TOML/INI/markdown/log.

Recorded limits per built-in:

- **jsonc:** keys colour as strings.
- **lua:** only level-0 long brackets.
- **ruby:** no heredocs, `%w` or regex literals.
- **php:** PHP only, no HTML.
- **vue/svelte:** the `<script>`/`<style>` bodies are not lexed, and an apostrophe in text opens
  a one-line string.
- **handlebars:** the HTML is not lexed.
- **JSX:** tags are not coloured.

### Hand-lexer improvements

The goldens are in `lang_handlex_test.odin`.

- **PowerShell:**
  - Verb-Noun cmdlets become `.Function`.
  - `-Name` parameters become `.Param` (after whitespace, `(` or `{`).
  - Scoped variables like `$env:X` are recognised.
  - Aliases are coloured only in command position.
  - Backtick escapes and the doubled `""` replace the backslash approximation, which closed
    `"C:\temp\"` late.
  - `@"`/`@'` here-strings are line state: they open only at end of line and close only at
    column 0.
  - `<# #>` block comments are handled.
- **cmd:**
  - Built-in commands are coloured in command position.
  - `REM` and `::` comments are recognised.
  - `:labels` are recognised.
  - `/switches` are coloured, but only after whitespace.
  - `%VAR%`, `%~dp0`, `%%i`, `%%~nxf` and `!delayed!` variables are recognised.
  - Echo text stays text.
- **C#:**
  - Verbatim `@""`, interpolated `$""`/`$@""` (holes may nest strings) and raw `"""` strings are
    recognised. These are same-line only.
  - Attributes at line start are handled, including dotted names, `return:`/`assembly:` targets
    and comma lists.
  - `@identifier` is recognised.
  - `#region` labels are coloured as comments.
  - Contextual keywords were already in `CS_KW`.

There are two new `Token_Kind`s:

- `.Function` borrows `Syn_Xml_Attr`;
- `.Param` borrows `Syn_Punct`.

`Token` gained a `role: u8` for `.Lang` tokens. `token_role(tok)` is the one token→role mapping,
used by the editor rows and by markdown.

### Wiring (for review)

- **Slots:** 49 slots, 17 built-in and 32 user (`File_Type.User_00..31`), each with fixed
  trampolines.
- **Reload:** stops every lang-typed document's lex index, swaps the definitions, bumps
  `g_lang_gen` (markdown's theme hash includes it), restarts the indexes, and re-resolves types
  with `.Langs_Changed`.
- **Detection:** `file_type_for_path` asks `langs_claim_path` first. `[detect]` (shebang /
  `first_line` / `sample_line`) runs in the sniff path and refines `.log`.
- **Remembered choices:** unknown `lang:` keys survive in the type memory, so a removed file's
  choice comes back with it.
- **Command:** **Open Languages Folder**, which seeds `example.lang`.
- **`main.odin` hunks (3):**
  1. `langs_startup(&app); defer langs_destroy()` after the rules load;
  2. `langs_reload_if_active(&app, d.path)` in the watcher, beside `rules_reload_if_active`;
  3. `langs_frame(&app)` after `update_poll`.
- **Files touched outside the brief's list:**
  - `palette.odin`: `pick_type_score` made public; empty-name rows skipped; search matches
    definition extensions.
  - `markdown.odin`: fences and `token_role`.
  - A mechanical `Token{a, b, .K}` → `Token{a, b, .K, 0}` change in lex_config, lex_delimited,
    lex_json, lex_log, lex_markdown, lex_xml and lex_yaml.

### Tests, sabotages, numbers

Every sabotage below was reverted afterwards, and each FAIL was recorded first.

| Guard | Sabotage | FAIL lines |
|---|---|---|
| budget | `LANG_ROW_STEPS :: 1 << 30` | `the adversarial line stops at the budget (7040 steps of 1073741824)`; `...a 60-row frame of it costs 2720 us (gate 1000 us)`; `...the hits are counted for the notice (0)`; base `test_lang_budget: the hit is counted` |
| matches never hide structure | skip the structural cut | `test_lang_match_never_hides_structure: the comment opens even…`; `test_lang_fuzz_small: 84 fuzz failures` |
| `^` only at column 0 | matcher ignores `anchored` | `test_pat_semantics: ^ never matches mid-line` |
| CRLF | drop the `\r` strip | `CRLF lexes like LF: "let a = \"x…` (×3) |
| scan past `out` | stop when `out` is full | `test_lang_engine_invariants: state with no out matches state…` (×3) |
| toggle / nest anchors | trust a lone toggle; trust a lone nest | `a lone toggle (begin == end) trusts no anchor…`; `a lone nesting region trusts no anchor…` |
| abandoned groups cleared | drop the clear | `an abandoned branch's group is unset ([[0, …` |
| group clamp | drop the clamp and the empty skip | `test_lang_fuzz_small: 145 fuzz failures` |
| fill roles refused | no fill check | `want line 5 "background role", got line 5 "unknown…` |
| `g_lang_gen` in the md hash | `h = h` | `a reload rebuilds the fence's block (0)` |
| unknown `lang:` kept | `keep_raw := false` | `an unknown lang: entry survives another write (…)` |
| last good version kept | drop it on a failure | `...and its last good version stays loaded` |
| index restart on reload | skip it | `the index was restarted and finished`; `...against the NEW definition: no comment on line 2 now` |
| PS escapes | backslash escape back on | `lang_handlex_test: "if ($count -gt 0 …` golden mismatches |
| C# verbatim strings | skip `lc_scan_cs_string` | `"var path = @\"C:\\temp\\\"; …"` golden mismatches |
| docs examples | a wrong `expect` | `docs example 1:37: sample: "CR-1190" is drawn as Syn_Number, expected Syn_String` |

Two sabotages caught nothing, and the reason was understood each time:

- Moving the engine's `^` mask is redundant with the matcher's own check, which is what the
  `^` row above sabotages.
- `max`/`min` in place of `clamp` was equivalent while the empty-span skip stayed. Removing the
  skip too is the group-clamp row above.

**Fuzz:** 10,000 definitions × 20 lines with 0 failures, in 2.3 s (`langfuzztest`, seed
`0x6c616e67`). Its first run found the group-clamp bug: a group span painted over a following
line comment.

**Before / after** (main at 7321932 → this branch):

| Mode | Before | After |
|---|---|---|
| `highlighttest` | 15 ok | 15 ok |
| `lexstatetest` | 10 ok | 10 ok |
| `lexcoveragetest` | 36 ok | 36 ok |
| `filetypeseamtest` | 251 ok | 251 ok |
| `scrollperftest 128` (uncapped scan / +1 scroll) | 249 / 1.43 ms | 239 / 1.42 ms |
| `colperftest 128` (uncapped scan / first call) | 269 / 1.81 ms | 257 / 1.83 ms |

**Release exe:** 1,642,496 bytes on main (v0.100.0), **1,820,160** here (+174 KB, 1.74 MB),
inside the 2–3 MB target. The 17 embedded sources plus the engine account for it.

**Live** (driver, hidden, namespace `lang`):

- Python, PowerShell, cmd and C# samples were shown, plus a user `shiplog.lang` for an invented
  log format.
- That definition was edited and saved from inside Newtpad. `DELAYED` turned from Warning to
  Danger at once, with the notice `[LANGUAGES RELOADED - 1 user definition]`.
- A broken save showed the file:line error and kept the old colours.

### What went wrong

- **The budget was a guess at first (8192).** It was the perf mode, not review, that showed it
  never bit and cost 2.8 ms a frame. Its constant now says it was measured.
- **The fuzz generator's first version produced 22% parseable definitions**, so it fuzzed the
  parser's error paths rather than the engine. It now builds well-formed patterns, with 1-in-5
  "atom soup", and fails if fewer than a quarter parse.
- **`PAT_MAX_NODES` was 64**, and real built-ins (Kotlin, Swift) needed more. It is now 128, the
  i8-link limit.
- **The reload notice said "this language was not loaded"** when the last good version was in
  fact kept. The first live save of a broken file showed it, and the wording is fixed.
- **`lexcoveragetest` and `palettetest` encoded the old world.** The first assumed every
  extension resolves through `file_type_for_ext`; the second assumed every `File_Type` is a picker
  row. The sweep caught both. They now resolve through `file_type_for_path` and count only named
  types.
- **`tablesorttest`'s "2 keys under 1.80× one key"** went red once in the sweep (1.80×), while a
  sabotage build ran beside it. Alone it measured 1.63× and then 1.79×. That gate is at the noise
  floor and is not this branch's code.

### Review round 2 (2026-12-10)

Five findings, all real except half of one.

1. **The budget did not bound the frame.** It charged `[[match]]` attempts only; the region-begin
   re-checks, the comment scan, keyword lookups and numbers were free. The reviewer's 8 KB row
   (16 near-miss begins + `a{1,255}`) cost **9.3 ms** a frame. `lex_lang` is now two passes: a
   skeleton walk (shift-and over all region begins and comment markers, 64 positions per block,
   bit-scan run skipping) decides structure, and `lx_colour` colours each gap between structural
   events, charging matches, keywords (4) and numbers (2). Worst 60-row frame of four adversarial
   8 KB shapes, `-o:speed`: **925 µs** (operator near misses); the reviewer's is 306 µs. Gate
   1000 µs, debug gate 12 ms (measured debug multiplier 8-10x). The fuzzer makes every 8th
   definition adversarial on 8 KB lines and bounds each row's time. Budget out now leaves the
   *whole rest* of the row uncoloured and sets `lang_last_budget_hit`.
   Sabotage (an uncharged re-check of every begin after each match): `FAIL near-miss begins +
   a{1,255}: a 60-row frame of 8 KB rows costs 80759 us (gate 12000 us, debug build)` and the fuzzer
   `FAIL a 8192-byte row took 1306200 ns (bound 898720 ns, 2048 steps)`. Removing the keyword and
   number charges: `FAIL a keyword and a number every two bytes: ... 13983 us (gate 12000 us)`.
2. **Huge-file resync guessed for toggle/nest definitions.** When the 64 KB lookback cannot
   resolve the state (`cap_hit`), the rows are now drawn **uncoloured** (`hl_rows_unknown`) until
   the background lex index covers them, then repainted (`lex_index_pending` keeps the frame loop
   polling). ~~The hand lexers keep their resync but stop guessing the same way: XML/HTML, Markdown,
   YAML, PowerShell, C-family, CSS, SQL.~~ **Wrong, and reverted in round 3:** applied to the hand
   lexers, with an index that was never rebuilt after an edit, one keystroke in a 150 KB C# or
   PowerShell file greyed out every row past 64 KB with no block comment in reach, until the file
   was reopened. Sabotage (lex anyway): `FAIL no index yet: 12 rows drawn, 28 syntax spans on them
   -- none, not a guess`. The markdown preview's fence check (`markdown.odin`) still treats unknown
   as Normal.
3. **`diff.lang` claimed notes.** `[detect]` gained `confirm_line`, a second signal on another of
   the first 32 non-blank lines: Diff needs `+++ ` or `@@ -N`; IIS a second `#Directive:`; Registry
   a `[HK...` key; Dockerfile a second instruction. Syslog and access-log now require a month
   name, and access-log an IP address. `filetypeseamtest` has the three diffs (unified, `diff
   --git`, svn `Index:`) plus one negative per built-in rule; the old rules fail six of them
   (`FAIL dashes.txt -> Diff (must not be Diff)`, `diary.txt -> Syslog`, `chat.txt -> Access Log`,
   `changelog.txt -> IIS Log`, `regnote.txt -> Registry`, `letter.txt -> Dockerfile`).
4. **Detection cost and log re-typing.** (a) One `LANG_DETECT_STEPS` budget shared by every
   definition per resolve: 32 pathological definitions ahead of the built-ins over a 64 KB head
   cost **79 µs** (`-o:speed`), 503 µs debug; per-definition budgets cost 18.4 ms debug
   (`FAIL detect: the worst resolve costs 18447 us`). (b) Was already true, half the finding:
   an append re-sniffs nothing decided. Now proved: `tail.log`/`tail.txt` -- 1 detect pass on
   open, 0 over 20 appends; letting `.log` re-detect on append gives `FAIL tail.log: ... 20 appends
   ran it 20 times`. (c) Screenshots of syslog, access and IIS samples under v0.100.0's `Log` and
   under the definitions: Syslog lost INFO/DEBUG level colours, numbers and strings; all three
   outranked `rules.txt` (POST, favicon, sshd went to the definition's colour). **Decision: the
   built-in log formats never re-type a `.log` or a log-shaped `.txt`;** only the user's own
   definitions may. They are a Set File Type choice (rules.txt still applies on top -- checked
   live with Syslog picked). `auth.log`/`kern.log`/`daemon.log`/`access.log` are no longer claimed
   by name, and the seeded `example.lang`'s `[detect]` ships commented out (it matched every
   ISO-timestamped log). Sabotage: `FAIL w3c.log -> IIS Log want Log` and the same for syslog and
   access.
5. **NITs.** `.lang` files are stat'ed before reading; `name` refuses control bytes and invalid
   UTF-8; PowerShell colours a hyphenated bareword as a cmdlet only in command position (now also
   after `=` and a closing `#>`) with an approved verb or a following `-Parameter` (`npm run
   build-prod`, `yyyy-MM-dd` in `$()` stay plain); cmd echo text honours quotes; Vue/Svelte take
   `'...'` as a match, so prose apostrophes colour nothing; the docs list five value kinds, say
   `[levels]` is case-insensitive, and define `\w` (ASCII word bytes plus every non-ASCII byte,
   never `word_chars`), `\s` (space, tab, CR, VT, FF) and `\b` (the definition's word set).

**Version and merge.** Local `main` moved during the round: it is at `9f80f05` (Obsidian parity
batch 1, **v0.101.0**), so `0.102.0` here is already the next free number. *Round 3 rebased the
branch onto `9f80f05`* and resolved the three conflicts there: `version.odin` (0.102.0),
`HANDOFF.md` (§6dr, then §6dq), and `md_layout_build` in `markdown.odin`, where main added a
`cset` argument and this branch replaced `highlight_kind_role(tk.kind)` -- the resolution is
`g_theme[token_role(tk)], px, cset`. Every commit passes `odin check` after the rebase. The
Obsidian parity suite (namespace `obslang`) passes on the rebased branch: 31 fixtures, 107 ledger
rows before and after, 0 new, 0 fixed-but-ledgered -- the Python fence colouring moved no
`b3-code` row, so the ledger was not rewritten. **Round-3 sweep** (`-Parity`, rebased HEAD): 138
modes, 1 red -- `tablesorttest`, whose sweep row read 42 failures while the log beside it showed
only the 1.80x timing gate (the default `%TEMP%\newtpad-sweep` is shared with any other worktree
sweeping at the time). Alone it ran green, green, then red on that gate alone (1.79x, 1.65x,
1.95x). **Release exe:** 1,846,784 bytes (+11 KB on round 2).

**Release exe after round 2:** 1,835,520 bytes (+15 KB on round 1). **Sweep:** 136 modes, 0 red.

### Round 3 (2026-12-10): the uncoloured-rows regression, and the index rebuild

**What round 2 broke.** Finding 2's fix (24bf963) was applied, on an over-broad instruction, to
every stateful lexer, while the lex index was never rebuilt after an edit. Open a 150 KB C# or
PowerShell file, type one character, and every row past the first 64 KB with no `*/` / `#>` in
reach drew with no syntax colour until the file was reopened. On `main` those rows coloured from
`.Normal`, which is right for almost all code.

**1. The hand lexers are back to `main`.** `doc_lex_state_known` (lex_index.odin) reports "unknown"
in one case only: a cap hit, for a `.lang` definition with `resync_reject_all`
(`lex_resync_untrusted`), while `lex_index_pending` -- an index building or owed. Every other cap
hit colours from `.Normal`: the hand lexers, definitions with a validated anchor, and a toggle
definition in a file no index will ever cover (mapped, or >= `FILE_MMAP_THRESHOLD`, 16 MB --
there "uncoloured until the index lands" would mean forever, so it takes `main`'s guess and its
documented failure mode).

**2. The index is rebuilt after edits.** Not a structural problem: the piece tree's add arena is
chunked precisely so a `pt_view` survives edits (§ Buffer), and the find worker already lives on
one. `lex_index_frame(doc, now)` runs once per frame for the active document after `find_merge`:
when `lex_index_rebuild_wanted` (stateful lexer, not mapped, under 16 MB, no index built or
building for this revision and lexer), it waits until the revision has been unchanged for
`LEX_REBUILD_DEBOUNCE_MS` (300) and then `lex_index_rebuild_start` takes a `pt_view`, and a worker
copies it into private memory (peak extra = the document's size, freed when the scan ends) and
runs the same line loop as the first build. A newer edit sets the old worker's cancel flag at
once; the next start joins it. `lex_index_stop` destroys the view after the join, and `doc_close`
already stops the index before `pt_destroy`. `lex_index_pending` now includes "owed", so main's
loop polls at 200 ms until the rebuild lands. Two adjacent fixes: `lex_index_start` refuses an
edited buffer (it would lex `original` and stamp the current revision -- reachable through
`app_activate` on a restored tab with unsaved edits), and the rebuild covers that case instead.

**Tests** (`lexstatetest`): a 240 KB C# and PowerShell file, indexed, edited once at byte 0, drawn
at 160 KB with the resync asserted to cap: every row's spans equal a second, unedited, indexed
document's at the same offset (12 rows, 132 and 60 spans). A 216 KB Python file with a 200 KB
docstring: twenty keystrokes 10 ms apart above it and twenty inside it, a frame after each --
every frame draws no syntax span past the window and none from the inverted state, no rebuild
starts during the burst, none 100 ms after, exactly one at 350 ms, and the frame after it lands
is coloured right with no unknown row. `langtest`'s round-2 case now asserts the unknown is owed.

| Sabotage | FAIL lines |
|---|---|
| the blanket rule back (`if cap_hit {return state, false}`) | `FAIL big.cs: an edited file past 64 KB with no block comment in reach draws main's colours (12 rows differ of 12)`, same for `big.ps1`, and `...no row is unknown after the edit (12)` |
| "owed" not pending | `FAIL edit outside, keystroke 1: no row is coloured from the inverted state (11)`; `...12 rows drawn, 28 syntax spans on them -- none, not a guess` |
| no debounce (rebuild on first sight of a revision) | `FAIL edit outside: 20 keystrokes 10 ms apart started no rebuild (20)` |
| no rebuild | `FAIL edit outside: 350 ms after it, exactly one rebuild started (0)`; `FAIL edit outside: no row is unknown after the rebuild (12)` |

`scrollperftest 128`: +1 scroll 1.47 ms; `colperftest 128`: first call 1.83 ms -- unchanged.

### The Plugins amendment (to apply to CLAUDE.md; not applied here)

Replace the Plugins row with:

> | Plugins | Post-V1 only; **narrow C-ABI** (formatters + viewers), worker threads, timeouts, never generic scripting. *Amended 2026-12-09 (HANDOFF §6dq):* **colouring is not a plugin.** A language is added by a declarative `languages\*.lang` file (strict TOML subset, possessive no-backtracking patterns, theme roles only; docs/languages.md). It is inert data, not code: it cannot read, run or allocate past fixed caps, a per-row step budget bounds its cost on the frame path, and a file with any error is rejected whole while its last good version stays in use. Built-ins ship in the same format, embedded. This does not open the door to scripting: anything a `.lang` file cannot express stays a hand lexer in `base`. |

### Owed

- **The rest of the wave** (candidates, not yet demand-checked): Perl, R, Dart, Elixir, Haskell, Scala, Zig, Nim, HCL/Terraform,
  GraphQL, Protobuf, CMake, Nix, AsciiDoc/RST, LaTeX, Apache/nginx config, W3C extended logs
  beyond IIS, and Windows Event exports.
- **Mixed-language templates:** HTML with embedded `<script>`/`<style>`, PHP inside HTML, the
  bodies of Vue and Svelte, and Handlebars' HTML. This needs a region that hands off to another
  lexer and a state encoding with room for it.
- **Deferred token roles:** `Function` and `Param` borrow `Syn_Xml_Attr` and `Syn_Punct`. Real
  `Syn_Function` / `Syn_Param` theme roles need a theme-format change and ui-spec §17 work.
- **Same-line-only constructs:**
  - C# multi-line verbatim and raw strings;
  - Ruby heredocs;
  - PowerShell here-strings inside an expression.
- **Resync for toggle and nest definitions:** needs a two-anchor or parity scheme.
- **Rebuild granularity:** the round-3 rebuild re-lexes the whole document (< 16 MB) once per
  pause in typing, and copies it once on the worker to do so. That is cheap at the sizes it runs
  at; an incremental rebuild from the edit point is the next step if a measurement asks for one.
- **Only the active document is ticked.** A toggle definition's rows in a document that is drawn
  but not active would stay uncoloured until it becomes active -- moot while only the active
  document's text is drawn, but a two-document split would need `lex_index_frame` per pane.
- **Watcher reload:** happens only for `.lang` files open in a tab. An edit in another editor to a
  file that is not open applies at the next start.
- **Picker search:** "Set File Type" searches extensions only for definitions. Hand-lexer rows
  search by name.
## 6ds. Obsidian parity, batch 2: containers, callouts, Obsidian syntax, the task toggle (2026-12-10, v0.106.0, branch `feat/obsidian-parity-2`)

Spec: `docs/superpowers/specs/2026-12-09-obsidian-parity-design.md`, batch 2. Rebased onto batch 1 (§6dr), then onto main at v0.105.0 (the Obsidian themes, §6dt; context menus, §6dp; Prism code tokens, §6du); the ledger was regenerated by the comparer after each rebase, not hand-merged. Version 0.106.0: main is 0.105.0. The original write-up below is followed by **the finishing pass**, which supersedes its "not done" and "owed" items where they conflict.

**The container path.** Every preview block now carries a `Md_Path` (`markdown_containers.odin`): the stack of quote / callout / list-item boxes its line sits in, with `first` marking the boxes opened on that line. `md_ctx_step` derives it from the previous line's `Md_Ctx` and the line text, CommonMark-style, including **lazy continuation** (a bare line continues the innermost paragraph of a quote or item). The walk threads `ctx` from block to block (`lay.in_ctx` / `lay.out_ctx`, and `in_ctx` is part of the layout cache key).

**The look-back bound.** A walk that starts mid-document seeds the context with `md_ctx_seed`: it scans up from the start line for a **reset** (a blank line not followed by a lazy-able line, a heading, a rule, byte 0), at most `MD_CTX_LOOKBACK` = 256 lines and `MD_CTX_BUDGET` = 64 KB. Past the bound the seed answers `exact = false`, and the line is read **locally**: a `>` line is a plain quote, never a guessed callout or deeper nesting. A wrong guess is never confident; it is at worst shallower than the truth. `mdconttest` pins both sides of the bound and the budget.

**Decoration continuity.** Quote bars, callout boxes and indent guides are drawn per block, each segment spanning `[y - gap, y + h]` when the block shares that container with the one above (`md_cont_shares`), so the gap between two blocks is painted by the lower one. `mdconttest` checks every pixel row of a bar, a box and a guide at 16 and 23 px. Segments and fence bands are snapped to whole pixels: with batch 1's 1.2 px item padding, blocks land at fractional y, and two translucent bands antialiasing a shared row drew a visible seam (found in the side-by-sides, not by a test).

**Callouts.** All 13 types and their aliases, default titles, `+`/`-` fold markers, nested callouts (20 px above, measured), lists and fences inside. Geometry from the dumps: 12/24/12 padding, a 20.8 px title row, 16 px content margins, tails carried by the block that closes the callout (`lay.ccloses`, `lay.ctail`). **Icon decision:** a single glyph from the UI font per type (`MD_CALLOUT_ICON`), not Lucide SVGs; there is no vector path renderer, and adding one for 13 icons is not worth a dependency. The icons differ from Obsidian's in shape, not position or size. **`[!x]-` renders expanded**, as the brief asked; Obsidian renders it collapsed. Ledgered as class C. Decide whether to keep it.

**Obsidian syntax.** These post-process `md_inline`'s runs (`md_cont_inline`):
- `==highlight==`
- `#tag` pills
- `[[wikilink|alias]]`
- hidden `%%comments%%`, including whole comment-only paragraphs
- footnote references, numbered by first reference, with the definitions section below its rule

Obsidian **strikes through done tasks and mutes them**: the reference dump shows `line-through` and `--text-muted` on a checked item. *(Corrected 2026-12-10: this line used to say Obsidian does not strike them, which the dump contradicts.)* Newtpad strikes and mutes them too; the mute colour is batch 4's.

**The task toggle.** There are two routes, and both go through the `Md_Toggle_Task` command, so the write is one byte and one undo step:
- **A click** on a preview checkbox. `md_preview_task_at` hit-tests with the same `md_pass` the draw runs; the dump's marker rectangle is the draw's expression, and a seam test compares the drawn ink against it.
- **The palette**, at the caret's line.

**Safety rule.** The write re-derives the box from the buffer. The line's path must end in a task opened on that line, outside a fence, and the three bytes there must be `[`, the state the click saw, then `]`. Anything else is refused with a note, and nothing is written. The table and filter views are refused. The command is not on `command_mutates_doc`: that list is refused in every read-only view, and the Preview is one. `filter_cmd_class` is `.Writer`. Split works; undo is tested in Split, since the Preview refuses Undo.

**Tables.** A row's pitch is Obsidian's: a 1.3 em line, 4 px padding each side and a 1 px border, so 29.8 px at 16 px. The first row keeps 32 px above, because the wrapper margin does not collapse. **Not done:** cells are still the mono face on the character grid, so there is no proportional font, bold header, 8 px side padding, or alignment. That is a rewrite of the column fit, not a hook. It is owed.

**Ledger (dark-r700).** Main had 107 rows. The branch has 99: 77 on the 31 old fixtures and 22 on the 8 new ones. Of the 39 rows fixed, 36 came from the container path and the syntax, and 3 from tables.

| Construct | Before | After |
|---|---|---|
| quote | 33 | 12 |
| list | 15 | 25 |
| paragraph | 22 | 23 |
| callout | 1 | 6 |
| table | 5 | 2 |

Most of the list growth is new fixtures. Classes: A 70, B 15, C 14.

**What this batch got wrong.**
- **An Odin `defer` on a named result.** Callout padding was set in a `defer` on a named result; the caller never saw it. `md_cont_finish` is now an explicit call.
- **Two models of blank lines.** Before the rebase, blank lines advanced; batch 1 made them carry their gap forward. The blank-air collapse counted that gap twice, and nested callout titles lost 4 px. Found by the comparer after the rebase.
- **Fence open inside a container.** Batch 1's `Md_Fence` read the opener from the raw line, prefix included, so a fence inside a callout never opened. Found the same way.
- **The fence tail.** A fence closing a callout painted its code background over the callout's tail. Found in a side-by-side.

**Owed.**
- An item of several blocks (a p, a fence or a nested list after it) pads each List block, where Obsidian pads once at the item's top and bottom. This is 10 rows of 1.2 px.
- Proportional tables.
- Footnote refs are 13 px and not raised; the shaper has no baseline shift.
- A faint 2 px band under a folded callout's title.
- mdperftest whole-frame on `hardwrap 20x100`: main 2.63 ms, branch 4.80 ms. `mixed`: 3.72 → 4.15 ms. The cost is the context seed per walk, and should be cached per anchor.

**The finishing pass (review + completion, same branch).**

- **The toggle, reviewed.** The palette route is refused in the full Preview, where no caret is drawn. A click refused by a guard no longer leaves its line pending for the next palette run (`command_dispatch` consumes it on entry). The write also refuses an offset that is not a line start, and a context seed that hit its look-back bound. Sabotaged six ways; each FAILs.
- **The seed, cached.** `md_ctx_seed` ran per walk and cost `hardwrap 20x100` 3.87 ms a frame against main's 2.27. Containers now record the line they opened on (`Md_Container.at`), and the seed is memoised per document, keyed on the entry byte and `doc.revision`; an entry below a cached one joins its scan. The branch is back to main's numbers (debug whole frame, branch / main: mixed 3.40 / 3.44 ms, 20x100 2.31 / 2.27, 1x4000 1.35 / 1.34). `mdperftest` gates a 51k-line container fixture at 20 seed lines a frame (it reads 2.3), and `mdconttest` compares cached and uncached seeds at every line start in three orders.
- **Colours** go through `md_palette()` and the theme roles of §6dt; the ledger has no colour rows.
- **Lists.** An item is padded once, below everything it holds, not once per block (the "10 rows of 1.2 px" owed above). `mdjointest` pins the gap, the exit, and the one-padding item.
- **`[!x]-` collapses**, as Obsidian does, and a click on the title flips it. Flips live on the document (`md_fold_flips`, 16 slots keyed on the title's offset) and are dropped when `offset_epoch` moves, so an edit or reload never flips the wrong callout. A collapsed body is skipped by `md_fold_skip` (a 4-slot memo), and a walk that enters inside one jumps to its end. The "2 px band under a folded title" was not reproduced and needed no fix.
- **Fills composite in sRGB.** The render target blends in linear light, so a 10% wash drew like 25%. `md_over` composites a callout's wash (and a nested one's, through its parent) before drawing it.
- **Footnote references are superscript.** `plat.Shape_Span` gained `rise` and `box`: the glyph sits its rise above the shared baseline and the line grows at the top, as CSS `vertical-align: super` does.
- **Tables are Obsidian's grid.** Columns are fitted in pixels from advances measured in the face each cell is drawn in (the body face, the header bold), cached per table and type scale (`md_table_px`), with 8 px padding a side, a 1 px collapsed border and Obsidian's 6ch minimum. Wrapped lines sit at 1.3 em with the row padding once. The draw paints every cell's border from the same `tcols` (one producer); the old gutter rules and the rounded card are gone. A table's bottom margin no longer collapses with the next block's (the structure fixture's 48 px to the rule). The source and split table editors are untouched. **Not done:** a table inside a container still renders as its paragraph text, and a table wider than the column falls back to fixed columns rather than scrolling; neither has a fixture yet.

**Ledger after the finishing pass (dark-r700), regenerated on main v0.105.0:** 112 rows on main → 72 (non-token rows 72 → 32; the 40 token rows are batch 3's, unchanged). By task: b3-code 47, b3-substitutes 12, b2-syntax 6, b2-containers 4 (from 39), T6-code 2, T6-lists 1; b2-table is gone (from 6). Classes A 19, B 13, C 40. The B rows are reasoned in `known-diffs.json`: Chrome's sub-pixel list and footnote heights, and the callout code block's 3 px (a b3-code row).

## 6dt. Obsidian Dark and Obsidian Light: the preview's colours, exactly (2026-12-10, v0.103.0, branch `feat/obsidian-themes`)

Owner decision P11 (spec `2026-12-09-obsidian-parity-design.md`): structure, geometry and
typography match Obsidian under every theme; **Obsidian's colours come only with two new built-in
themes**, and with one of them selected the preview's colours must be Obsidian's default theme's.
This is the colour half of batch 4 (the 27 `b4-colour` ledger rows). Version 0.104.0, not 0.102.0:
`feat/lang-definitions` already claims 0.102.0 and `feat/obsidian-parity-1` carried 0.103.0.

### What was built

- **Two built-in themes**, `Obsidian Dark` and `Obsidian Light` (`theme.odin`), listed in the
  Settings cycle after Dark and Light. Built-in names now come from one table, `THEME_BUILTINS`;
  `theme_resolve`, `theme_available_names`, `theme_active_file_path`, `theme_export_target` and
  the export's `base` line used to spell "Dark"/"Light" out separately. A theme file can say
  `base obsidian-dark` / `base obsidian-light`.
- **Four preview roles**, the only ones Obsidian needs that no role holds:

  | role | why it exists (Obsidian) | Dark/Light value (derived) |
  |---|---|---|
  | `Md_Done` | done-task prose is `--checklist-done-color`, a tier between text and the marker | `md_mute(Text_Primary, MD_DONE_MUTE)`, the expression the draw used |
  | `Md_Strike` | `del` keeps `--text-normal`; Newtpad mutes struck text | `Text_Muted` |
  | `Md_Table_Head` | `--table-header-background` is transparent | `Bg_Raised` |
  | `Md_Table_Zebra` | `--table-row-alt-background` is transparent, but the CSV grid's band (`Table_Zebra`) must survive | `Table_Zebra` |

  Dark and Light **derive** them (`theme_derive`, `THEME_DERIVED`), so neither changes: before/after
  screenshots of 8 fixtures under Dark and under Light are **byte-identical** (driver PNGs, SHA-256).
  A file theme on a Dark/Light base re-derives any of the four it does not name, so retuning
  `text_primary` still moves the done colour; a file that names one pins it; an Obsidian base
  re-derives nothing. No other role was added: everything else Obsidian draws maps onto an existing
  role (table below), including the quote bar and the checked box (`Accent` = `--interactive-accent`
  = `--blockquote-border-color` = `--checkbox-color`), the tick (`Bg_Base` = `--checkbox-marker-color`)
  and inline-code vs code-block backgrounds (one variable in Obsidian).
- **`md_palette()`** (`markdown.odin`): every non-text colour the preview paints, resolved once.
  `md_block_draw` paints from it and the preview dump reports from it, so the colour the comparer
  checks is the one on screen. The markdown edits are otherwise line-level: two draw lookups moved
  to the new roles, `md_task_prose_style` returns `Md_Done`, and `md_run_color` mutes only a run that
  took a role of its own (so done prose is muted once, as before).
- **The comparer compares colours as values.** `run.py` runs `dark-r700` under Obsidian Dark and
  `light-r700` under Obsidian Light (a fresh scratch `settings.txt`), and refuses a dump whose page
  colour is not the reference's `--background-primary` -- the proof that light is really exercised.
  `compare.py`'s `exact` mode checks each leaf's text colour, inline-run colours, and the decorations:
  `bg` (pre), `code-bg`, `border` (hr), `cell-border`, `head-bg`, `zebra-bg`, `quote-bar`, `marker`,
  `box-border`, `box-fill`, `box-tick`. Transparent reference fills compare as the page. Where the
  reference has no element (a `::marker`, the tick's `::after` mask) the variable stands in. The
  comparer's self-test gained four exact-mode sabotages.

### Where every colour came from

Values are Obsidian 1.12.7's. **Dump** = the reference dumps (`ref/*/head.vars` and computed
styles). **CSS** = read over CDP from the isolated instance (port 9333) on a detached probe
element: `body`'s custom-property declarations plus the theme class's, copied inline onto an element
with class `theme-dark`/`theme-light`. The probe changes no setting, so it cannot disturb another
agent's capture. Every value the dumps also carry agreed with the probe. A translucent variable is
stored composited over the surface noted, because a role is opaque.

| role | Obsidian variable | Dark | Light | from |
|---|---|---|---|---|
| Bg_Base | `--background-primary` | 30,30,30 | 255,255,255 | dump |
| Bg_Panel | `--background-secondary` (titlebar, tabs) | 38 | 246 | CSS |
| Bg_Raised | `--background-modifier-form-field` | 42 | 255 | CSS |
| Bg_Hover | `--background-modifier-hover` over `--background-secondary` | 53 | 230 | CSS |
| Border_Subtle | `--background-modifier-border` | 54 | 224 | CSS |
| Border_Strong | `--background-modifier-border-focus` | 85 | 189 | CSS |
| Text_Muted | `--text-faint` (= `--list-marker-color`, `--checkbox-border-color`) | 102 | 171 | dump |
| Text_Dim | `--color-base-40` (below faint: disabled only) | 85 | 189 | CSS |
| Text_Secondary | `--text-muted` | 179 | 92 | dump |
| Text_Primary | `--text-normal` | 218 | 34 | dump |
| Text_Bright | `--text-normal` (`--bold-color` unset; nothing is brighter) | 218 | 34 | dump |
| Selection_Doc | `--text-selection` over the page | 66,50,101 | 232,222,253 | CSS |
| Selection_List | `--background-modifier-active-hover` over `--background-secondary` | 48,43,59 | 235,231,246 | CSS |
| Caret | `--caret-color` | 218 | 34 | CSS |
| Accent, Focus_Ring | `--interactive-accent` (= checkbox, quote bar) | 138,92,245 | 152,115,247 | dump |
| Accent_Wash | `--background-modifier-active-hover` over the page | 41,36,52 | 243,239,254 | CSS |
| Scrollbar_Thumb | `--scrollbar-thumb-bg` over the page | 53 | 230 | CSS |
| Table_Zebra (CSV grid) | `--background-primary-alt` | 36 | 250 | CSS |
| Find_Match_Bg | `--text-highlight-bg` over the page | 120,101,18 | 255,236,153 | dump |
| Link | `--link-color` = `--link-external-color` | 166,138,249 | 138,92,245 | dump |
| Warning / Danger / Success | `--text-warning` / `--background-modifier-error` / `--text-success` | 233,151,63 / 251,70,76 / 68,207,110 | 236,117,0 / 233,49,71 / 8,185,78 | CSS |
| Md_Heading, Md_Italic | `--h1..h6-color`, `--italic-color` unset: `--text-normal` | 218 | 34 | dump |
| Md_Code | `--code-normal` | 218 | 34 | dump |
| Md_Code_Bg | `--code-background` (inline and block) | 36 | 250 | dump |
| Md_Quote | blockquote text is `--text-normal` | 218 | 34 | dump |
| Md_Rule | `--hr-color` = `--table-border-color` | 54 | 224 | dump |
| Md_Done | `--checklist-done-color` | 179 | 92 | dump |
| Md_Strike | `del` colour, `--text-normal` | 218 | 34 | dump |
| Md_Table_Head, Md_Table_Zebra | transparent: the page | 30 | 255 | dump |
| Bookmark | `--text-accent` | 166,138,249 | 138,92,245 | CSS |
| Match_Mark | `--color-orange` | 233,151,63 | 236,117,0 | CSS |
| Syn_Keyword | `--code-keyword` | 250,153,205 | 213,57,132 | dump |
| Syn_String, Syn_Xml_Attr | `--code-string` (Prism attr-name is string) | 68,207,110 | 8,185,78 | dump |
| Syn_Number | `--code-value` | 168,130,255 | 120,82,238 | dump |
| Syn_Comment | `--code-comment` | 102 | 171 | dump |
| Syn_Type | `--code-function` (Prism class-name) | 224,222,113 | 224,172,0 | dump |
| Syn_Punct | `--code-punctuation` | 179 | 92 | dump |
| Syn_Json_Key | `--code-property` | 83,223,221 | 0,191,188 | CSS |
| Syn_Xml_Tag | `--code-tag` | 251,70,76 | 233,49,71 | CSS |

The chrome rows (panel, hover, borders, selection list, wash, thumb, bookmark, match mark) are
Obsidian's app colours, so the whole window is coherent. They are **not** checked by the comparer,
which sees only the preview.

**Obsidian's palette fails four of the model's rules.** themetest records each as a documented
exception that must keep failing, so the list cannot go stale. They are Obsidian's choices, not
"fixed":
- `Text_Muted` on the page: 2.90 / 2.30
- `Find_Match_Bg` in dark: 4.09
- `Scrollbar_Thumb`: 1.36 / 1.25
- `Syn_Comment == Text_Muted` (`--code-comment` is `--text-faint`)

The colourblind-separation floor is not asserted for these two themes.

### For batch 2 (callouts, highlight, tags, wikilinks)

Use these existing roles; under the Obsidian themes they already hold Obsidian's values:
- `==highlight==` background: **`Find_Match_Bg`** (`--text-highlight-bg` over the page, both themes).
- `#tag` text: **`Link`** (`--tag-color`). Pill fill: **`Accent_Wash`** (rgba(accent, 0.1) over the
  page, exactly).
- Resolved wikilink: **`Link`**.

Roles are needed only for what has no value yet: the tag pill's border (rgba(accent, 0.15)), an
unresolved link's 0.7 opacity, and the callout colours (`--callout-*`). Add them the 6dt way: one
line of justification each, a derived default in Dark and Light (`theme_derive`) so those themes
do not move, and an explicit value in both Obsidian themes. Then paint and dump them through
`md_palette()`.

### Ledger

| | dark-r700 | light-r700 |
|---|---|---|
| before (role comparison, dark only) | 107 rows, 27 `b4-colour` | not run |
| after (exact values, Obsidian themes) | 81 rows, **0 `b4-colour`** | 81 rows, **0 `b4-colour`** |
| after rebase onto v0.102.0 (`.lang` Python) | 79 rows, **0 `b4-colour`** | 79 rows, **0 `b4-colour`** |

The 29 rows that went (27 `b4-colour`, plus a fence and an image row whose colour-role reading had
gone stale) were all colour rows. The exact comparison then found colour rows the role mapping
could not express:
- the Python fence's first token (`fence-python` and `structure`): Prism `keyword`, but main had no
  Python lexer. **Closed by the rebase:** `python.lang` classes `def` as Keyword, and `Syn_Keyword`
  already held `--code-keyword`, so all four rows dropped as fixed with no change here.
- the missing-image notice in `--text-muted` (`b3-substitutes`, C), one per config, still ledgered.

The light config's rows are the dark config's, key for key, apart from that notice. That is the theme independence
of structure, geometry and typography, measured. `--write-ledger` now inherits a row's
class/task/note from the same key in another config.

### Code-block tokens (spec 2.2)

Under the Obsidian themes, `Syn_*` hold the Prism palette for the token kinds Newtpad emits.
**Unrepresentable until the code-token batch** (no `Token_Kind`, or a lexer that classes it
differently):
- `function`/`builtin` (`--code-function`): function names render plain. Only class names reach
  it, through `Syn_Type`.
- `operator` (`--code-operator`): emitted as Punct, so it takes `--code-punctuation`.
- `boolean` (`--code-value`): coloured as Keyword.
- `attr-value` (`--code-function`): emitted as String, green instead of yellow.
- `property`/`variable`/`parameter` (`--code-property`): only JSON keys reach it.
- `regex`/`important` (`--code-important`): none.
- `interpolation`: none.
- Python: `python.lang` (v0.102.0) now colours keywords exactly; its other classes go through the
  same `Token_Kind`s and so share the gaps above.

`highlight_kind_role(tk.kind)` was not touched, for `feat/lang-definitions`.

### Side by side (Obsidian left, Newtpad right; dark 9 fixtures, light 4)

Every measured colour matches. Checked by eye and by pixel probe:
- the hr is 54,54,54, two rows in both
- the link underline is 1px, link-coloured, 13px below the ink top in both
- strike, done, marker, quote-bar, checkbox and code colours all match

What still differs is not colour:
- the external-link icon
- inline-code padding
- the quote and callout containers, highlight, tags and wikilinks (batch 2)
- table row rules: Obsidian rules every cell edge, Newtpad draws a card and column rules (batch 2)
- Python tokens (no lexer when the PNGs were taken, before the rebase)
- a ~10px vertical offset between the two crops. Unverified, but probably the crop origins (the
  sizer's top against the pane's column top); the comparer's gap and height rows are the
  measurement, not these PNGs

### The external-link icon: decided, not built

Obsidian draws a ~11px grey box-and-arrow (peak ~136/255 in dark) inside the link's
`padding-right: 14.4px` (0.9 em). The underline stops at the text.

Building it is a layout change, not a colour one. The run needs 0.9 em of advance after
`.external-link`, which moves every following glyph under every theme. That is the structure
batch's span work, and it is outside this batch's "colour lookups only" brief while
`feat/obsidian-parity-2` is editing the layout.

The design when it is built:
- A padded tail on a Link span in `md_layout_build`.
- Drawn as quads, not a font glyph: the open box is 3 rects and the arrow is a `md_tick_quads`-style
  diagonal staircase plus a 2-rect head.
- Coloured by a new derived role (Obsidian's grey is `--icon-color`-like; measure it first).
- Fidelity: pixel-close at 100%, not path-exact.
- The fallback is Segoe Fluent Icons U+E8A7, then Segoe MDL2 Assets. It needs a new font set and
  draws a different arrow, so it is second choice.

### What this batch got wrong

- **The first CSS-variable probe returned dark values for `theme-light`.** Obsidian resolves its
  semantic variables on `body`, so a child with class `theme-light` inherited dark's resolved
  values. The CDP read looked authoritative. Validating every value against the dumps' `head.vars`
  is what caught it, and copying `body`'s declarations onto the probe fixed it.
- **themetest's passing exception lines first said "FAILS if it starts passing".** The sweep's
  case-sensitive `FAIL` grep would have marked a green themetest red. Reworded before the sweep.
- **The role comparison had been hiding two colour rows per config.** Prism's colours are in no
  `ROLE_MAP` entry, so the fence's first token was never compared. "0 colour rows" under the old
  comparer was partly vacuous.

### Owed

- **The external-link icon**: the design is above.
- **Styled runs inside a done task** still mute `MD_DONE_MUTE` toward the page (bold, italic, link,
  code). Obsidian inherits the done colour for bold and italic and keeps link and code colours. The
  comparer cannot see it: it checks a leaf's first run, and no fixture puts emphasis in a done item.
- **`theme_export` writes the four derived roles explicitly**, so an exported "Dark Custom" pins
  them: retuning `text_primary` there no longer moves `md_done`. Write them commented out.
- **The colourblind-separation check** for the Obsidian themes, as a report.
- **Selection, hover and the chrome rows** are composites of translucent Obsidian colours over an
  assumed surface. The comparer measures none of them.

### Verification

Recorded at land time, rebased onto `main` at v0.102.0 (`e998a56`):
- `.\tools\sweep.ps1 -Parity` covered 138 modes with 1 red: `tablesorttest`'s timing gate "2 keys
  under 1.80x one key" (1.82-1.83x). It is just as red on the pre-branch baseline exe (1.87x), and
  §6dq/§6dr record the same flake. All of themetest, mdparitytest and the 12 `md*` modes are ok,
  and both parity configs are 31 fixtures, 79 differences, 0 new, 0 errors.
  - The sweep before the rebase also showed `tablereadonlytest`, `taborder` and `longpathtest` red.
    Run alone they passed on both this branch's exe and the baseline, and they were green in the
    sweep after the rebase. Read them as contention with other worktrees' runs.
- `odin test src\base`: 282/282. `src\ui`: 20/20. Every commit `odin check`s from a clean
  `git archive`.
- `.\build.bat release` succeeded (1,844,736 bytes), and debug was rebuilt after it.
- Pixel identity: 8 fixtures under Dark and Light, before and after, are byte-identical PNGs.
- Sabotages, each restored afterwards:
  - Obsidian Dark `Md_Code_Bg` set to 36,36,39 gives
    `FAIL new: dark-r700 fence-plain|style|pre@:plain code line indented|bg obs=rgb(36, 36, 36) npad=rgb(36, 36, 39)`,
    plus the `inline-mix` `code-bg` and `structure` `bg` rows.
  - Obsidian Light `Md_Heading` set to 34,34,40 gives
    `FAIL new: light-r700 headings-all|style|h1@:Heading 1|color obs=rgb(34, 34, 34) npad=rgb(34, 34, 40)`,
    and the same for every heading.
  - With `md_palette().quote_bar` set to Link, the run gives
    `FAIL new: light-r700 quote-nested|style|p@blockquote:outer|quote-bar obs=rgb(152, 115, 247) npad=rgb(138, 92, 245)`.
  - When the light config is run under "Light", the result is
    `FAIL error: tasks: page rgb(250, 248, 243) is not light-r700's --background-primary (255, 255, 255)`.
  - With `theme_derive`'s Md_Strike set to Text_Primary, themetest exits 1 with
    `FAIL Dark Md_Strike is Text_Muted` and `FAIL ...and text_muted moves Md_Strike`.

## 6du. Obsidian parity, batch 3: code fences coloured as Prism colours them (2026-12-10, v0.105.0, branch `feat/obsidian-code-tokens`)

**Goal.** Fence bodies in the preview should colour exactly as Obsidian's reading view does
(Prism, under Obsidian Dark and Obsidian Light), and they should do so without changing one
pixel of the editor under Dark or Light. The 14 `b3-code` ledger rows per config were the
starting point. All 14 were geometry or structure rows.

**Measurement.** There are 23 new `code-*` fixtures, one per language plus aliases, with
references captured from the isolated Obsidian 1.12.7. `compare.py` diffs tokens per byte
range: Prism class against the drawn colour. Its `retoken` selftest is the sabotage. The
baseline was **850 mismatched ranges** under dark-r700.

### Kinds and roles (the minimum)

Five new `Token_Kind`s: `Operator`, `Important`, `Property` (→ `Syn_Json_Key`), `Constant`
(→ `Syn_Xml_Tag`) and `Unstyled`. There are three new roles: `Syn_Function`, `Syn_Operator` and
`Syn_Important`. They are set only in the two Obsidian themes, and `theme_extended(t)` is what
tells those themes apart.

The other Prism colours already had a role. Prism needs ten colours in all: the three new roles
plus the existing ones. Adding fewer would have merged two Prism colours into one; adding more
would have created roles no theme sets.

Every token also carries `legacy`, the kind the pre-6du lexer gave those bytes:
- `token_role` uses `TOKEN_KIND_LEGACY[legacy]` under a legacy theme and `TOKEN_KIND_ROLE[kind]`
  under an extended one.
- An `Unstyled` token is plain under extended themes and keeps its old kind under legacy ones.

When a pre-6du token is split for colour, its pieces carry `TOKEN_PIECE` in the role byte
(`#include` becomes `#` + `include`; an overlay can also cut a string at an interpolation). Only
`.Lang` tokens otherwise use that byte.

**Dark and Light are unchanged by construction.** The pre-6du goldens assert `legacy_view`, and
`same_legacy_bytes` checks every byte. As a further check, the editor was screenshotted under
Dark and Light for 22 sample files: all **44 hashes are identical to main**.

### Prism → role

| Prism class | Role |
|---|---|
| keyword | Syn_Keyword |
| string, attr-name, inserted | Syn_String |
| number, boolean | Syn_Number |
| function, builtin, class-name, atrule, attr-value | Syn_Function |
| operator, tag, constant, env, deleted | Syn_Operator / Xml_Tag |
| punctuation | Syn_Punct |
| property, variable, parameter, url | Syn_Json_Key |
| important, regex | Syn_Important |
| comment | Syn_Comment |
| everything else | plain |

### How each language got there

- **lex_c (C-family, CSS, SQL).**
  - Table flags drive Prism's ident classes: booleans, functions, cap-class, consts,
    `prop_access`, `colon_op`, macro bang and annotations.
  - Operators and `.` became tokens.
  - CSS goes through `lex_css_prism`.
- **JSON, YAML.** Changed in place.
- **TOML, INI, XML/HTML, bash, PowerShell, batch.** `lex_prism.odin` classifies the line and
  `lex_overlay` splices the classification over the old lexer's tokens, which keeps the old
  kind as `legacy`.
- **Markdown lexer.** Now uses Prism's markdown classes.
- **.lang operators.** Take the `role_operator` role.
- **Fence aliases.** javascript/typescript/rust/golang/batch fences resolve to their own lexers.
  Before this, js and ts both fell to the C lexer.

### Per-language mismatched ranges, dark-r700 (light is identical)

| Fixture | Before | After | Fixture | Before | After |
|---|---|---|---|---|---|
| aliases | 38 | 5 | json | 10 | 0 |
| bash | 36 | 0 | markdown | 10 | 0 |
| batch | 31 | 0 | powershell | 45 | 0 |
| c | 49 | 0 | python | 24 | 14 |
| cpp | 39 | 0 | rust | 109 | 1 |
| csharp | 34 | 10 | sql | 24 | 0 |
| css | 26 | 0 | toml | 21 | 0 |
| diff | 2 | 2 | typescript | 75 | 14 |
| go | 28 | 0 | xml | 38 | 0 |
| html | 55 | 0 | yaml | 25 | 1 |
| ini | 18 | 0 | fence-python, structure | 6 | 6 |
| java | 45 | 2 | javascript | 62 | 9 |

The total went from **850 to 64**.

**Geometry.** Fence lines now sit on `m.body_lead`, 24 px, as Obsidian's do; they were on
`line_height(m.code)`, 21 px. This fixed nine `b3-code` rows per config. Two lines of
`markdown.odin` changed:
- `md_layout_build`, the `.Fence_Body` lead;
- `md_dump_base`, which mirrors it.

The ledger moved from 14 `b3-code` rows per config to **47**. Five are old rows: indented code
blocks. The other 42 are newly measured token and style rows. Those 42 had always been there;
before this batch no fixture measured them.

### What a line lexer cannot match (class C, ledgered)

These need a parser:
- the interiors of template literals, C# interpolations and f-strings, which Prism re-lexes as
  code;
- generic `<>` in TS, C# and Java, as opposed to the comparison operators;
- class-name uses picked out by position (`new X`, `: X`);
- JS parameters;
- C# `?.`.

### What this batch got wrong along the way

- `legacy_view` first joined *any* two touching tokens that both had an explicit legacy. That
  also joined `>>` and `<a`, which were always two tokens. `TOKEN_PIECE` replaced the guess.
- lexstatetest counted Xml_Tag spans. The overlay legitimately splits spans, so it now counts
  bytes.
- The pitch commit left mdtest's fence-gap rows expecting the code face's leading (51 px for a
  one-line fence); the sweep caught it, and ba28951 fixes the expectation separately, so the
  pitch commit itself is red in mdtest.
- One parity run measured a stale exe: an instance I had started held `build\newtpad.exe` open,
  so the link failed. A link error must stop the run; it does not now.

### Owed (class A/B rows carry the detail)

- **Indented code blocks.** The block classifier is in the part of `markdown.odin` that
  `feat/obsidian-parity-2` is editing.
- **Bold for `important` and `bold` tokens in fences.** Prism draws them bold; the preview draws a
  fence run in one weight.
- **Rust `#[...]` attributes.** Prism colours the whole attribute as one attr-name.
- **The YAML sequence `-`.**
- **A nested fence inside ` ```md`**, coloured by its own language.
- **A per-theme alternate role in `.lang`.** Python's `print`/`len`/`self`/decorator need it, and
  so do diff's headers and coords.
- **```ps1 and ```c++ (class B, a decision for Wyatt).** Prism has no such alias, so Obsidian
  draws them plain. Newtpad colours them.

**Performance.** Measured on the debug build, base → new:
- langperftest Python 60-row: 28.3 → 29.0 µs.
- Adversarial frame: 816 → 794 µs.
- scrollperftest and colperftest do not lex; their numbers moved within noise.

**Verification (rebased on `main` 7e1a48f, v0.104.0):** `odin test src\base` 293 green and
`src\ui` 20 green at every commit (`odin check` too). The ledger was regenerated for both
configs after the rebase: 224 rows, 0 new, 0 fixed-but-ledgered. Sweep `-Parity`: 141 modes.
mdtest (fixed above) and tablesorttest were red. tablesorttest failed only its 1.80x gate,
and main's own exe also crosses that gate when run alternately (1.63-1.90x against
1.77-1.87x here). The editor under Dark and Light is unchanged: 44 of 44 screenshot hashes
match. **Release exe:** 1,913,856 bytes.


## 6dv. Obsidian parity, batch 4: images, embeds, inline HTML, math and mermaid (2026-12-10, v0.109.0, branch `feat/obsidian-parity-4`)

**Goal.** Close the non-code ledger rows (b3-substitutes, b2-syntax, b2-containers, T6) and
add the Obsidian constructs the preview did not draw at all: local images, note embeds,
inline HTML, autolinks, `$math$`/`$$math$$` and mermaid. Every row ends either fixed or
classed B/C with a one-line reason. 19 new fixtures carry the measurement
(`tools/obsidian-ref/fixtures`, refs captured from the isolated Obsidian).

### What was built

- **Local images** (`markdown_images.odin`, `platform/image.odin`). `![alt](path)` and
  `![[x.png]]`, `|300` and `|300x200`, are a block at the image's natural size, capped to the
  column, with Obsidian's 6 px baseline gap under it (a 120x80 image's p is 86 high). Paths
  resolve beside the document. `![[x]]` is a sibling lookup. Missing, undecodable, oversized
  and remote images show a centred muted notice (37 px at 14 px, as Obsidian's
  `mod-empty`). **Nothing is ever fetched**: a remote URL is never queued.
- **Note embeds (P2).** `![[note]]` is a box with a 2 px accent bar and the note's name, which
  Ctrl+click opens through the same `md_wiki_hit` a `[[link]]` uses. There is no
  transclusion. A missing note says so and creates nothing.
- **Inline HTML (P8).** Whitelisted tags render: `u`, `kbd`, `sub`, `sup`, `mark`, `b`,
  `strong`, `i`, `em`, `s`, `del`, `br` and `<!-- -->`. Anything else shows its source muted.
- **Autolinks and the external-link icon.** The icon is measured into the run (the span's
  `pad_r`), so it wraps with the link and is part of its hit rect.
- **Inline box padding.** `Shape_Span.pad_l`/`pad_r` replace drawing code and kbd chips
  over their neighbours. The shaper's wrap test includes the trailing pad.
- **Math and mermaid (P10)** are labelled source blocks on the code surface. The dump emits
  them as Obsidian's `div.math-block` / `div.mermaid`, so what follows still pairs.
- The four SHOULD-FIX items from the v0.106 whole-Obsidian review, as their own commits:
  - A task toggle refuses a guessed fence state.
  - Fold flips shift through edits.
  - `md_fold_skip` is budgeted at 2048 lines / 1 MB.
  - `refresh.mjs` refuses a vault that is not the scratch one.

### The WIC design

1. The layout asks `md_img_request(abs)`. A miss appends a `Pending` entry and queues a
   job. The UI thread never stats, reads or decodes a file.
2. One worker thread does the work for each job:
   - stat and read the file (share-everything, no held handle);
   - check the file cap (64 MB);
   - run `plat.image_decode`, i.e. WIC from memory through an `IWICStream`;
   - check the decoded-size cap (64 MB, read from the header before any pixel is
     allocated);
   - convert to 32bpp RGBA and post the pixels.
3. `image_decode` returns `.Main_Thread` on the UI thread (`image_set_main_thread` in
   `main`). A frame never waits on a decode.
4. `md_images_merge` runs once per frame in `main`, before any draw:
   - one immutable `R8G8B8A8_UNORM_SRGB` texture per result;
   - the pixels are freed;
   - `g_md_img_gen` is bumped. A block laid out while pending is keyed on it, so it
     relayouts when the decode lands.
5. An LRU byte cap (256 MB) evicts the least recently drawn entry. An image drawn this frame
   is never evicted. Closing a tab (`md_layout_reset`) drops its images.

Images are drawn through their own small instanced pipeline (`image_draw`), cropped to the
admitted height.

### Ledger (per config; dark-r700 and light-r700 identical)

The rows on `main` before this batch, 72 per config:

| task | rows |
|---|---|
| b3-substitutes | 12 |
| b2-syntax | 6 |
| b2-containers | 4 |
| T6-code | 2 |
| T6-lists | 1 |
| b3-code | 47 (class C, not this batch's) |

After this batch there are 89 rows per config (178 in all). The parity run shows 0 new
differences and 0 fixed-but-ledgered.

| task | before | after |
|---|---|---|
| b3-substitutes | 12 | 2 C (the math/image `out-of-scope` rows Obsidian renders) |
| b2-syntax | 6 | 2 B (the footnote back-reference is text, not a link) |
| b2-containers | 4 | 4 B: list-quote's li height is reclassed A to B, the same cause as quote-list-quote (the li's rect holds the nested quote's 16 px margin; every drawn position matches) |
| T6-code | 2 | 2 B (Chromium's font report, a capture artifact) |
| T6-lists | 1 | **0**: fixed, the first footnote's 1.05 px li padding below the rule |
| b4-embeds (new) | | 14 C (no transclusion) |
| b4-math (new) | | 2 C (no renderer) |
| b4-html (new) | | 1 B (comparer line grouping), 1 C (span/abbr are not whitelisted) |
| b4-table-wide (new) | | 3 B (wrap, by choice) |
| b4-nested-table (new) | | 4 A, owed |
| b4-properties (new) | | 3 A, blocked on a decision |
| b4-kerning (new) | | 4 A, owed |

The new A rows are not hidden: each is named in "What remains" below.

Not ledgered:

- **Images.** `images` compares with **0 differences** (natural size, `|w`, `|wxh`, the
  column cap and the missing-image notice).
- **The external-link icon.** It is measured into the run and produces no difference: the
  comparer sees the run's width, which matches.

### What remains (owed)

- **Properties (`b4-properties`, A).** Not built. This is blocked on a decision: Obsidian's
  Properties panel (a heading, key column 144 px, pills, an Add-property row) would replace
  the visible `---` delimiters Wyatt asked for on the 2026-07-29 live pass. Which wins?
- **A table inside a quote, list or callout (`b4-nested-table`, A).** It reads as
  paragraphs because `md_table_ensure` scans raw lines that still carry the container
  prefix.
- **Pair kerning (`b4-kerning`, A).** Runs drift 1.6–4.4 px after "Te"/"Ta" and italic
  faces.
- **Wide tables are B.** They wrap by Wyatt's 2026-07-29 choice; Obsidian scrolls them.
- **Embeds are C** (no transclusion), and so is math/mermaid (no renderer).

### What this batch got wrong

- **`if ok {defer CoUninitialize()}`.** A defer runs at the end of *its* block, so COM was
  torn down before the first call and every decode failed. mdimagetest caught it on its
  first run.
- **The driver's fixture copy.** The driver copies only the `.md` into its scratch dir, so
  the first image parity run measured "could not be found" for every image. `run.py` now
  copies the fixture images beside it, and re-asks while `images_pending` is set in the
  dump head.
- **Fold flips.** Batch 2 dropped them on every `offset_epoch`. Fixed here (fix 2).

### Tests and sabotages

`mdimagetest` is new. Each sabotage below FAILs, and each was restored after:

| Sabotage | What failed |
|---|---|
| main-thread refusal removed | "a decode asked on the UI thread is refused (None)" |
| decoded-size cap removed | the 100 MiB PNG's "too large" notice |
| corrupt-image notice removed | "could not be loaded" |
| eviction removed | "cache within its cap (96000 <= 57600)" |
| generation key removed | "relayouts at the natural size once it lands (0 x 0)" |
| forget-on-close removed | "closing the tab forgets its images" |

### main.odin hunks

1. `plat.image_set_main_thread()` after `gfx_init`.
2. `md_images_pending()` in the idle-poll condition.
3. `md_images_merge(&gfx)` after `window_pump_events`.
4. The Ctrl+click wiki branch: an `[[x]]` with no such sibling notes "No note named x
   beside this file" instead of following.

### Other hunks outside the batch's files

- `doc.odin` `pt_edit_replace` calls `md_fold_shift` (fix 2). This one may conflict with
  `feat/block-read-pin`.
- `platform/shape.odin` adds the span pads.

### Owed

- The properties decision above.
- Nested tables.
- Kerning.
- A live pass on the image notice wording and on the embed box.

## 6dw. The filter-view, grid-cell and link menus, and the driver's ctxmenu names (2026-12-10, v0.108.0, branch `feat/context-menu-2`)

Spec: `docs/superpowers/specs/2026-12-09-context-menu-design.md`, tasks C6–C9 (C1–C5 are §6dp).

### Three new menus, each on its own target

- **Filter view** (`filter_ctx_items`): Copy, Select All | Go to Line in Document (`.Filter_Jump`,
  retitled from "Filter: Go to Line") | Toggle Bookmark on This Line. The press goes through
  `filter_target_at`, the producer the left Place reads. Inside the live filter selection it keeps
  the selection; outside it places the FILTER caret and gives the list the keys. The target is a
  `Filter_Row_Target`: the pressed row and offset, the filter selection, and `filter_gen`. A query
  change while the menu is open restarts the search, and the pick refuses with the stale notice.
  `menu_target_apply` restores the filter selection and never touches the hidden document caret.
  Toggle Bookmark marks the pressed row. The Apps key opens the same menu at the filter caret.
- **Grid cell** (`table_cell_ctx_items`): Copy Cell, Copy Row | Sort Ascending, Sort Descending
  (aimed at the cell's column) | Filter Column…, Filter to This Value, Clear Filter. The target is a
  `Cell_Target`: the visible row, column, editing span and the row's line. It is valid only while
  that visible row still starts at that line, because a sort or a filter change moves no byte and
  `offset_epoch` cannot see it. A cell the editor refuses (a continuation row, a capped row, an open
  quote) still gets the menu: Copy Cell and Copy Row copy what the cell shows, through
  `table_row_shown_line`. The draw now reads through that same proc. With no cell open the Apps key
  opens nothing in the grid. With a cell open it settles the edit and opens at that cell.
- **Header** keeps its own menu on `Header_Target`.

### Filter to This Value

`table_filter_to_value` (`.Table_Filter_To_Value`, `.Menu`) works through the column filter's own
machinery and its one key expression (`table_filter_key`). With no filter it opens one on the cell's
column and ticks only the value. On the same column it re-ticks. On ANOTHER column it adds a
`Table_Pin{col, val}`, an exact-value condition ANDed into `table_filter_apply`'s per-row check,
which is the owner's "a second use adds that filter". Clear Filter drops the pins with everything
else. `table_undo` re-derives the pins by value, and the summary names every filtered column. The
dropdown still edits one column: **Filter Column… on a column other than the live filter's still
replaces the whole filter, pins included.**

### Link rows (C8)

The editor, filter-view and preview menus gain an Open Link row (`.Open_Link_At`, `.Menu`) when the
press lands on a URL or path. They use `links_hit` over `links_layout` and `md_preview_link_at`, so
there is no second detection. The target copies the link's text into `Menu_State.link_buf`. The pick
opens that link wherever the caret has gone since, even onto another link (`ctxmenutargettest` (i)).
In drive mode the shell call is recorded, not executed. `filter_cmd_class` puts all four new commands
in `.Pass`, not `.List`: each reads only its captured target, and `filterkeytest`'s every-command run
plus its new menu-pick half hold that.

### Driver names (C9)

A context menu is now `ctxmenu.item[k]`, with k the index into the item slice. Separators are
listed with `sep:true`. Every row carries `enabled`, `hover` and `kbd`. The rest of the menu is
`ctxmenu` (the box), `ctxmenu.vbar` and `ctxmenu.target` (`{surface, doc_gen, has_link}`). All of it
comes from the same loop over `menu_layout`. Bar dropdowns keep `menu.item[k]` / `menu.dropdown`.
`seamtest.py`'s fast gestures right-click the editor, the filter view and a grid cell, click a row by
name and check the virtual clipboard. Moving the rows one row down in the dump only produces 5 FAILs
("editor: ctxmenu.item[1] copied the selection ('sentinel', want 'alpha')").

### What the batch got wrong

- **The cell menu's press settled first, then hit-tested.** A commit clears `table_widths` until
  the next draw, so a right-click on a cell being edited found no column and opened nothing. Now it
  resolves the cell from the frame that was pressed, settles, and requires the slot to still hold
  that row (shifted by the splice). `ctxmenusurfacetest` prints `FAIL cell: Copy Cell after a right
  press on an open edit: ... (None, nil)` with the old order. The Apps key reads the column x before
  it settles, for the same reason.
- The spec says Open Link is `.List`/`.Jump` class in the filter view. It is `.Pass`, because it
  moves nothing.
- The spec's filter seam step clicks `ctxmenu.item[1]`. In the filter menu that row is Select All,
  so the seam test clicks item 0 (Copy) instead.

### Sabotage (each restored)

`filter_gen` check dropped → `FAIL after a query change the filter menu's Copy refuses ("row 0", "")`.
Cell line check dropped → `FAIL after a sort moved the row, Copy Cell refuses ("b", "")` and Filter
to This Value filtered. `menu_target_apply` moving the document caret → `FAIL no filter-menu pick
outside the allow-list moves the hidden caret (6 did)`. A cell case removed → `FAIL coverage: the
grid cell menu's Copy_Row row has no case`.

### Owed

- **Show Context** (the filter menu's "show the hidden lines around this one") is absent, as the
  brief required. There is no command for it yet.
- Apps in the grid with no cell open opens nothing. The grid has no keyboard cell position.
- Pins have no UI of their own. The only way to remove one is Clear Filter, or replacing the filter
  from a header.
- The link row in the preview was verified headless (`ctxmenusurfacetest`), not live.


## 6dx. Context lines in the filter view (2026-12-10, v0.110.0, branch `feat/filter-context`)

Spec: `docs/superpowers/specs/2026-12-09-filter-context-lines-design.md`, tasks X1–X8.

### What the owner asked, and decided

*"I want to be able to right-click and inspect the surrounding lines without losing the ctrl+L
page."* Decided: ONE global switch at ±3 (no radius stepping, no per-row expand); Alt+X in the find
bar and list, "Show Context Lines" in the palette, and a checkable row in the filter view's menu;
context rows in `Text_Muted` with no syntax or rule colour; a copy across a gap puts `--` on its own
line; a gap is never selectable; the toggle keeps the clicked (or caret, or top) row on the same
screen row; the switch survives a query change, growth, Enter-and-Ctrl+L and a reload.

### The model

Rows are arithmetic over the match list, never materialised. `Filter_Ctx` holds `base[i]`, the
first row of match i's group (a prefix sum), plus the last match's `tail_after` and a 256-entry
cache of context line starts. Match i's group is `[Gap] before… Match after…`; `before`/`after`
are clipped by the neighbours (`after = min(N, L[i+1]-1-L[i])`), and a gap exists iff the groups do
not touch. `filter_row_at` is a binary search on `base`; `filter_row_of` is a binary search on the
matches, then a short walk. Line starts come from bounded walks (`FILTER_CTX_SCAN_CAP`, 64 KB):
a line the walk cannot cross is an honest `.Unread` gap row ("-- line too long to show --"), never a
guessed offset (Shape A). A Gap row has no bytes and starts where the next row does; under wrap the
scroll position is a `Filter_VPos{ri, vs}`, so a gap is one screen row both ways.

The list has ONE writer: `filter_lines_push/trim/trim_at/reset/take/put`, and `filterctxtest`'s
source guard fails any other `filter_lines[` or `filter_line_nos[` outside the writers and the row
model. Every writer lowers the low-water mark `valid`.

### Tail-follow and the hold

An append goes through `find_extend`'s trim-and-rescan, which keeps `filter_gen`, so rows grow
under a live selection and the selection survives. The index rebuilds from `valid - 1` (adding a
match changes its predecessor's after-count), and the tail is re-walked whenever the length or the
last match changes. A held regex re-run keeps the old list and index on screen; the release resets
the list, so the index rebuilds once. `filterctxgrowtest` holds every one of these against a fresh
build. Live: the appended match merged into the bottom group and the selection stayed (driver walk).

### The two bugs the earlier reviews warned about

- **An index keyed on `filter_gen` alone** keeps stale `base` after a pop-and-re-append, which
  keeps the gen. Keyed on gen AND `valid`. The frame loop happens to read the rows between the trim
  and the re-push, which hid the sabotage from the end-to-end case; the writer-level case (trim,
  push, no read between) is the one that fails: `FAIL trim then push, unread between: ... row count
  15, want 17`.
- **The top stored as a row index** (or as a line start alone) lands on the wrong row when a Gap is
  on top, because a Gap shares the next row's start. The reload carry, the hold and the Enter/Ctrl+L
  return all store `(line, gaps back)` through `filter_top_ref`/`filter_top_resolve`. Sabotaged in
  the return: `FAIL Ctrl+L comes back with context on and the Gap still on top (row 8 Context, want 7)`.

### Sabotages (each restored)

`>`→`>=` in the gap test (221 random cases differ), no neighbour clip (duplicate lines), the Unread
step without its `'\n'` check, `doc_selection_rects` without the Gap skip (3 rects, one at the gap),
`visible_next` reading a Gap's bytes (8 FAILs: the next line drawn twice), the caret-row Gap skip
(the caret sticks), the anchor not set (8 FAILs), the label panned with `H_SCROLL`, context rows in
the primary colour, the lexer run on context rows, and `menu_run_pick` without its pressed-row hunk.

### What the batch got wrong

- `filterctxtest`'s first pixel check compared two black images: the mode never set `g_theme`, so
  every colour was zero and the panned-label sabotage passed. It now sets the theme and asserts both
  images have ink.
- The X5 commit skipped match highlights on Context rows; spec §4 keeps a multi-line match's tail
  highlighted there. Reverted in the X6 commit.
- The spec's `filterseamtest`/`filterctxkeytest` extensions live in `filterctxtest` instead.
- The menu row reads "Show Context Lines" (the command's title), not "Show Context".
- The first ctxmenusurfacetest anchor case could not fail (after `menu_target_apply` the caret IS the
  pressed row); it now presses inside a kept selection.

### Measured (`filterctxperf`, debug, printed not gated)

100k matches over 1M lines: the index builds in ~1.6 ms, holds ~785 KB; 60-row frames are ~0.4–3 ms
cold and under 1 ms warm. At the cap (62 KB context lines) a cold frame costs ~5 ms more than a warm
one; the rest is drawing long lines, which the editor view pays the same. Skipping the lex resync on
context rows saves ~0.002 ms a frame on an indexed file. The cap stays 64 KB. Nothing touches the
search worker.

### Owed

- **Field wrap must keep:** a Gap is one row and never wraps (`filter_line_rows` returns it alone;
  do not ask `filter_line_wraps` about a Gap's line start — it is the next row's); `filter_top_off`
  is 0 on a Gap; Context rows take no spans (no lexer, no rules — and no field spans, per its own
  sabotage list); the scroll position is `Filter_VPos`, and `filter_next_row`/`filter_back_rows` are
  wrappers over `filter_vpos_*` now, not the line numbers its spec cites.
- Wheel-to-bottom, Enter, Ctrl+L came back one row higher (top 383, was 384) in the driver walk:
  the wheel and the return clamp with different row counts. Not checked against main.
- The driver's `layout` does not name gap rows; `state.filter.top_rows` gives the kinds instead.
- `.Unread` labels every line past an unreadable one "too long", though only the first is.

## 6dy. Field wrap: one field per row for structured logs (2026-12-10, v0.111.0, branch `feat/field-wrap`)

Spec: `docs/superpowers/specs/2026-12-10-field-wrap-design.md`, tasks F1–F7 (F8 not done).

### What the owner asked, and decided

The request was to read a vendor log of `<stamp>,<ids>,<exe>,<source>,<function>,<module>,<level>, message`
lines without scrolling sideways or getting a word-wrapped smear. The view mode is radio-like with
word wrap: none / Word Wrap (Alt+Z) / Field Wrap (**Ctrl+Alt+Z**, D4). The owner's decisions:

- **D1:** the header row holds stamp, ids and exe, and the level gets its own row.
- **D5:** key=value colouring applies only when the type IS Angle-Field Log.
- **D2, D3, D6, D7, D8** stand as the spec recommends:
  - D2: a definition's split is borrowed while the type stays Log.
  - D3: field roles beat `rules.txt` on the fields they colour; rules keep the message.
  - D6: the status label goes in the existing view-name slot.
  - D7: a sniffed type is never remembered.
  - D8: indent is 4, plus 2 inside a field.

### The row model

Field breaks are mid-line breaks returned by `wrap_row_end`, the one row producer. Nothing else
computes a field row, so the following all follow from that one function: the draw, hit-test,
caret, Up/Down, selection rects, copy, the gutter, `doc_max_top`, the scrollbar, the filter view's
`filter_line_rows`, and tail-follow.

`row_hang_cells` is the one hang producer: the header row has none, field rows get `indent`, and
continuations inside a field get `indent + 2`. Breaks are honoured only on a true line start
("the byte before `ls` is a newline", Shape A). A row start deep inside a long line costs one
predicate byte and never a split. The split reads at most `FIELD_LINE_CAP + 1` bytes
(`FIELD_LINE_CAP == WRAP_START_CAP`, 8192). Longer lines word-wrap as before.

Splits are cached in a 64-entry direct-mapped table, `doc.field_cache`, keyed by (line start,
revision, source gen). `field_split_fills`/`field_split_bytes` count the misses and reads.

### The `[fields]` grammar (`.lang`, docs/languages.md)

```toml
[fields]
pattern = '^(<[^>]*>),(<[^>]*>),...\s*'   # must start with ^; case-sensitive; one flat group per field
names   = ["time", "ids", ...]            # one per group; [a-z0-9_-], <= 16 bytes, unique
roles   = ["Text_Muted", "", "@level"]    # optional; a role name, "" (uncoloured) or "@level" ([levels])
header  = "exe"                           # last field on the first row; default the first field
indent  = 4                               # 2..8
```

- A nested group is a load error ("fields are flat -- one group per field").
- The match end is where the message starts; when the match reaches the line end there is no
  message.
- A split costs at most `FIELD_SPLIT_STEPS` (= `LANG_ROW_STEPS`) pattern steps. Running out means
  no split at all, never a partial one. It also counts `budget_hits` and names `[fields]` in the
  slow-definition notice.
- `[[sample]]` can carry `fields = [...]` goldens.
- Four built-ins ship `[fields]`: the new `angle-field-log.lang` (a sniffable type, fence
  `angle-log`), `syslog`, `access-log` and `iis-log`.

### Where the split comes from (D2), and the fallback's honesty rule

`field_source_resolve` tries these in order:

1. the type's own definition, if it has `[fields]`;
2. for Plain/Log only, the first definition with `[fields]` whose `[detect]` claims the head,
   user definitions first, under one shared step budget (**the type does not change**);
3. the automatic fallback;
4. nothing.

It re-resolves on a type change, on a `g_lang_gen` bump (a `.lang` reload), and on an append while
undecided.

The **automatic fallback** (`fields_auto_detect`):
- It samples up to 50 lines, skipping blank lines, indented lines and `at ` stack frames.
- Candidates are:
  - Bracketed: `<…>`, `[…]` or `"…"` tokens split by `,`, `;` or space;
  - Tab;
  - Pipe: ` | `.
- A candidate qualifies only when ≥90% of at least 5 lines share one field count ≥2.
- Bracketed beats Tab beats Pipe. **Two qualifying candidates that disagree give nothing.**
- A line with fewer fields than the count is not split. Extra separators belong to the message.

**The honesty rule:** the fallback may decline but never guess. When it declines (prose, a
mixed file), the status reads `Field Wrap - no fields found (Ctrl+Alt+Z)` and the rows word-wrap,
so the user learns the mode is on and why nothing broke.

### Colour (D3, D5)

`doc_row_field_spans` puts each field's role span into the lexer's slot of the merge. It drops
lexer spans that intersect a coloured field, so the rules still colour the message and any
uncoloured fields. Context rows in the filter view take no field spans, like everything else
there. With field wrap off, no field spans are produced.

### The toggle and its memory

`Toggle_Field_Wrap` (View menu row with a check, the palette, Ctrl+Alt+Z) is `.Pass` in
`filter_cmd_class` and targets `.Active`.

- **Refused** in Preview and Split, and in table view. Column select is refused while it is on
  (`block_wrap_refusal`).
- **Toggling it re-anchors `top`** to its line start.
- **Remembered per named type** in `settings.field_wrap_types`, a comma list of type keys, at most
  64. `field_wrap_learn` writes it only when the type is User or Extension. Opening a file of a
  remembered type turns it on (`app_apply_view_defaults`). A Sniffed or Plain type neither learns
  nor applies (D7).
- **Session:** the wrap column writes `2`, and a restore maps 2 to `field_wrap` with `wrap` also
  set underneath. `Doc_View.field_wrap` carries it across tab moves.
- **Driver state:** `doc.field_wrap` and `doc.fields` (the source: the definition id,
  `auto-bracketed`/`-tab`/`-pipe`, or "").

### Tests

**New modes:**
- `fieldseamtest`, `fieldnavtest` (F1): drawn == clickable == caret at boundary widths, and
  Up/Down/Home/End/copy.
- `fieldsourcetest`: resolution, the fallback corpus, re-resolve.
- `fieldcolourtest`: spans, merge, D3/D5, real pixels.
- `fieldfiltertest`: the filter view, context rows, the toggle, refusals, and a source guard over
  the main/menu/drive/block hunks.
- `fieldmemtest`: settings, session, `Doc_View`.
- `fieldperftest`: 60 cold 8 KB near-miss splits under the shipped definition and under an
  adversarial `[fields]`, gated at 1000 µs × 12 in debug (measured ~2.1 ms for both, debug). Also
  a 100 MB single line: open, field wrap, Ctrl+End, Ctrl+Home and 50 wheel frames, worst frame
  3.1 ms, and a deep-in-the-line frame reads 1 byte.

**Extended modes:** `tailfollowtest` (pinned follows under field wrap, plain and in the filter
view, where the bottom is `(filter_top, filter_top_off)`), `langtest`, `keytest`.

**Base:** `fields_test.odin` (4 cases).

**Sabotages, each run and each failing** (26 in all):
- F1: the hang through the wrong producer, `eff_row_start` falling back to word wrap's, and
  others.
- F2: the nested-group check, a partial split on out-of-steps.
- F3: a 50% threshold, ties regardless of count, built-ins skipped, no lgen re-resolve, a step 2
  that changes the type.
- F4: lexer spans kept inside fields, spans with field wrap off.
- F5: `filter_line_rows` without field breaks, spans on Context rows, no block guard, no radio
  behaviour.
- F6: learning or applying on Sniffed, the session writing 1.
- F7: `FIELD_SPLIT_STEPS` 1<<30 (`81266 us`), no cache (`130 fills, 1 lines`), no Shape A
  predicate (`reads 8193 bytes`), no read cap (`65538 bytes, 1 fills`).

**Live:** a hidden driver walk (namespace `fwrap`) over a 500-line invented-name vendor `.log`:
- Ctrl+Alt+Z resolved `angle-field-log` (borrowed while the type stayed Log).
- The Ctrl+L filter with Alt+X context showed field rows, with context rows plain.
- A drag across five field rows copied exactly the selected 120 bytes, with no inserted breaks.
- File Type set to Angle-Field Log.
- View > Field Wrap by name turned it off.

### What this batch got wrong (and fixed)

- `fieldcolourtest`'s first colour checks compared zeros: the headless `g_theme` was unset, the
  same trap as §6dx. It now sets `theme_dark()` and asserts the fixture's roles really differ.
- An inline `Pat_Prog` grew every `Lang_Def` by ~8 KB. It is now a heap pointer allocated only
  for `[fields]`. (The `[32]Lang_Def` stack warning predates the branch: 951,808 bytes on main,
  953,600 here.)
- `fmt.tprintf` read `{4}` in a test's `.lang` text as an argument index.
- `fieldperftest`'s first 100 MB run left Ctrl+End's top at 0. The headless path does not run the
  main loop's caret follow, so the test calls `doc_ensure_cursor_visible` as the loop does.
- `tailfollowtest`'s first filter case compared against `doc_filter_max_top`, which under wrap is
  only a row bound. The real bottom is `filter_max_top`'s (row, offset).

### Deviations from the spec

- **The menu order:** Word Wrap, Field Wrap, File Type…, then a separator. The original order
  failed `menutest`'s 4-row-run rule, and File Type must stay in group 0.
- **Files outside the list:**
  - `block.odin`: the column-select refusal.
  - `settings.odin`: `field_wrap_types`.
  - `main.odin`, two hunks: Shift+wheel pans only when `!doc_wraps(doc)`, and the view-name slot
    reads `field_wrap_label`.
- **A vendor `.txt` sniffs as Angle-Field Log** through the existing built-in `langs_detect`, not
  as Log (F8 not done). Under D7 a sniffed type never learns or applies, so a vendor `.txt`
  does not remember field wrap. Setting File Type → Log or Angle-Field Log once fixes that file.
- **Home/End are logical-line based** under field wrap, not row based.
- **`Field_Split` gained `indent`.**
- **The fallback's level check uses its own `FIELD_LEVEL_WORDS`:** `sniff_level_at` is
  file-private.
- **A restored `2` also sets `wrap`.**

### Owed

- **F8:** make a vendor `.txt` sniff as Log, which is D7's other half.
- The column-select refusal note still says "press Alt+Z". From field wrap, that gives word wrap,
  not none.
- **The File Type picker disagrees with the open-time sniff.** On the vendor `.log`, the picker's
  "Detect from content" row reads "CSV · 8 columns" (its `pick_sniff` is the delimited sniff), while
  open-time sniffing of the same content as `.txt` resolves Angle-Field Log. Not checked against
  main; likely pre-existing.
- **The field-wrap view name is not in the driver state.** It rides in the mode slot, not a
  `status.cells` entry; the walk verified it from screenshots.
- **Not shipped:** key=value colouring on a borrowed split, and field-aware Home/End.


## 6dz. Copying out of preview blocks, the properties panel, and the filter's bottom row (2026-12-10, v0.112.0, branch `fix/preview-copy-and-properties`)

v0.111.0 is `feat/field-wrap`'s; this branch takes 0.112.0.

### "I couldn't copy from blocks in the preview"

Reproduced with the hidden driver (`pvfix`) in Preview and in Split. Every block kind was tested
four ways: a drag inside the block, a drag from a paragraph into it, a drag across the whole block,
and a drag from the air above it. Each was copied with Ctrl+C and with the menu's Copy. Ctrl+A was
also copied.

- **What was broken.** Every press that landed on no glyph anchored the selection at the END OF THE
  DOCUMENT. That covers the air between blocks, a fence's padding, a blank line inside a fence, a
  rule, and a drawn image. So "from the air above it" copied the tail of the document. "Whole" on a
  fence was empty in Preview, and ran from the fence to the end of the file in Split. A drag that
  started on a glyph worked, which is why it looked intermittent. The menu's Copy matched Ctrl+C in
  every case. MD-03's false "selection too large" notice did not come back.
- **Root cause.** `md_pass`'s probe (markdown.odin:5922 before the fix, :6099 now) admitted a point
  only inside a block's own band, and `md_block_pos_at` refused a block with no glyphs. A point that
  fell through every block reached `md_preview_pos_at`'s "below every block" clamp. Now a point
  above a text block resolves to that block's start, and glyphless blocks are passed over.
  `md_block_pos_at` (:6616) picks the nearest admitted line rather than "line 0 if above, else the
  last". The old rule put padding above a wrapped table cell on the row's LAST line.
- **Copy format.** The fence's ``` lines and a table's separator row no longer count as lines (they
  used to add a blank line around code and under a header). Ctrl+A no longer ends in a newline.
  Separators now come from the layout (`Md_Span.after`). This also fixed a table cell of two runs
  (`**ripe** plum`), which copied with a tab inside it.
- **Why the earlier tests missed it.** v0.62.0's mdseltest set positions directly. v0.92.0's
  mdseldragtest pressed only on paragraph glyphs. v0.106.0's mdhittest round-trips only drawn
  glyphs. None of them ever pressed in the air, in a fence's padding, or on a glyphless block.
- **New tests.** `mdseldragtest` adds two checks, each run in Preview and in Split:
  - `md_preview_pos_at` is monotone down the whole pane at 1%, 50% and 99% of the column;
  - a drag from the air above each construct to the air above the next copies exactly its text, for
    each of 16 constructs.
- **Sabotages** (each restored):
  - the old probe gives 34 FAILs, the first being `x at 1% of the column: a lower point never
    resolves earlier in the text (y 134 -> ... block = 10 ... after ... block = 532 ...)`;
  - counting structural lines gives `table: ... (got "Name\tQty\n\napple\t3...")`;
  - the old line clamp gives `x at 1% ...: (y 779 -> Md_Pos{block = 362, span = 0, off = 0} after
    ... off = 160)`;
  - a tab after every table span gives `table: ... (got "...ripe\t plum\t7")`.
- **After the fix**, the walk copies every kind correctly in both modes. A drawn image is still not
  selectable: it has no text, and Obsidian's plain-text copy has none for it either.

### The properties panel (P7, owner 2026-12-10: "forget the hyphen thing, just make it look like Obsidian")

- **What it is.** Front matter renders as Obsidian's panel. There is a muted "Properties" heading.
  Each key is muted and its value sits at x 148 of the column. Strings, numbers, booleans and dates
  show as text. Lists show as outlined pills (`.Pill`, Border_Subtle). `tags`/`tag` use the #tag
  pill. The `---` lines are not drawn, and there are no type icons.
- **Geometry.** Obsidian's numbers at 16 px, scaled with S (`md_fm_geom`): the panel sits 4 px left
  of the column, the first row is at 43.3, rows are 29 px and 3 px apart, and there is 32 px below
  it.
- **How it is built.** It is SHAPED TEXT. `md_fm_layout` shapes the heading and each row (key and
  value as two `shape_columns` columns) into the block's one Shaped. So the draw, the hit-test, the
  selection and the copy all read the same layout. `.Front_Matter` moved to the shaped side of
  `md_kind_lines`. The panel copies as `key<TAB>value` lines, with pills joined by ", " and the
  heading left out.
- **Empty or unparseable front matter.** Front matter that is empty, or that has only comments,
  becomes a zero-height `.Blank`, as Obsidian draws nothing for it.
- **What it does not handle.** `md_fm_parse` is not a YAML parser. Nested mappings and block
  scalars' bodies are not rows.
- **Fixtures.** `properties-lists`, `-tags`, `-empty` and `-not-top` were added, with references from
  the isolated Obsidian.
- **Ledger.** The `x` row and the body's `gap-above` row are closed in both configs. The container
  height row stays, now class B, in all three panel fixtures. Obsidian draws an "Add property"
  button row (29 px plus its gaps), which a read-only preview should not draw. Its number and
  checkbox rows are also 28 px where ours are 29. `-empty` and `-not-top` match exactly.
- **Tests.** mdtest's card checks were replaced with parser checks and a real render:
  - the height is md_fm_geom's arithmetic for two rows, and the rule below sits there;
  - no `-` run is drawn;
  - the key is muted ink and the value is primary ink;
  - Ctrl+A copies `IIII\tIIII\ntags\tone, two`.
- **Panel sabotages:**
  - with no separators, Ctrl+A copies `"IIIIIIIItagsonetwo"`;
  - with the row gap left out of the height, mdtest reports `the panel is two rows tall (163.9, want
    168.4)`.
- **Other test change.** mdtest's 50-line wheel fixture now sweeps 100 notches: the panel is taller
  than the card it replaced.

### Filter return: wheel to the bottom, Enter, Ctrl+L came back one row higher

- **Reproduced, and not a regression.** The driver reproduced it on HEAD, and on v0.109.0 built in a
  scratch worktree (since removed): top 374, then 373, in both. So it predates context lines, but it
  is a real off-by-one.
- **Cause.** The filter view is a row shorter than the full document because of its banner, and
  Ctrl+L read the full document's row count twice. `filter_return_apply` clamped against the stale
  `doc.view_rows`. Then the frame's own `filter_clamp_top` used rows that `frame_doc_resync` had not
  re-taken, because it re-ran only when the DOCUMENT changed.
- **Fix.** The restore clamps only to the row count. Frame_Doc is also keyed on the top inset, which
  is a main.odin hunk: `inset` in Frame_Doc and the key in `frame_doc_resync`. The find bar opening
  or closing now re-takes the rows mid-frame too.
- **Tests.** filterreturntest adds the bottom-row return and the resync check.
- **Sabotages:**
  - `FAIL Ctrl+L comes back at the bottom row the jump left (79, want 80)`;
  - `FAIL the frame re-takes its rows when Ctrl+L moves the top inset (rows 27, view_rows 26, want 26)`.
- **Live.** After the fix the driver shows 374, then 374. The same stale-rows clamp exists in
  find.odin's match auto-scroll (:787) and in tail.odin (:535). Neither was touched.

### Owed

- The empty-first-cell case: a table row whose first cell is empty loses that leading tab on copy.
- The properties panel shows a date as written (`2024-03-15`), where Obsidian shows a locale date
  input, and a boolean as `true`/`false` text rather than a checkbox.
- `md_fm_parse` handles the front-matter shapes seen in practice. A file that needs real YAML
  (anchors, flow mappings, multi-line scalars) will show fewer rows than Obsidian.
- The ledger's panel height row (B) closes only if an "Add property" row is ever wanted.


## 6ea. Large files open through the file source; the mapping and the SEH shim are gone (2026-12-10, v0.115.0, branch `feat/block-read-swap`)

v0.113.0 is `fix/audit-highs` (§6eb) and v0.114.0 is `fix/split-preview-raw` (§6ec); this branch takes 0.115.0. It is T8 and T9 of
`docs/superpowers/specs/2026-12-09-block-read-source-design.md`. §6dn and §6do built the
file source and the pin behind a test switch; this branch switches every document to it.

### What changed

- **T8. Every UTF-8 file of 16 MB or more (`plat.FILE_SOURCE_THRESHOLD`) on a local fixed
  NTFS/ReFS volume opens through `plat.File_Source`.** `doc_open_source` stats first (a small
  file is opened once, not twice), opens the source, sniffs the encoding through it, and
  hands back. Everything else (small, non-UTF-8, remote, removable, FAT, no file ID) is a
  private copy. `file.odin` no longer maps anything; `File_View` is `{bytes, stamp}`.
- **No handle and no mapping while idle.** The source closes its handle 250 ms after its last
  read; workers hold it in slices of at most 50 ms. `app.odin` calls the new `doc_deactivate`
  on the tab you leave, which trims the 8 MB block cache.
- **The stride hashes moved out of the line count.** The index worker counts lines first and
  publishes `done`, then `index_hash_pass` reads the file a second time and publishes the
  hashes. Until it finishes, `doc_hashes_ready` is false: `doc_absorb_append` refuses (the
  document reloads instead), and the merge in `tail.odin` waits on `doc_hashes_pending`.
- **T9. Deleted:** `platform/seh.odin`, `platform/guarded_copy.c`, the `cl` step in
  `build.bat`, `plat.seh_install`, `base.safe_copy` and `default_copy`, `Source.guarded`,
  the mapped branches of `doc_open` and `doc_recover_from_fault`, `doc.fv.mapped`,
  `sehtest`, and `dm_faulting`. A file that changes underneath a document now shows up as a
  short read (`pt.fault`), never a page fault.
- **Readers that changed.** `doc.odin` (open, the index worker, `index_hash_pass`,
  `doc_deactivate`, `doc_hashes_ready/pending`, the absorb guard, fault recovery,
  `doc_is_file_backed` = `fsrc != nil`); `tail.odin` (the merge waits for the hashes);
  `find.odin` (the search job holds the source, `Search.fsrc`); `app.odin` (deactivate);
  `lex_index.odin` and `markdown.odin` (`FILE_SOURCE_THRESHOLD` and `doc_is_file_backed`
  instead of `fv.mapped`); `base/encoding.odin` (`detect_encoding_src` has no guarded case);
  `base/source.odin`, `base/piecetable.odin`. `main.odin`: `seh_install` removed, four
  comments rewritten; no logic change.
- **CLAUDE.md**: the Buffer row and the "never lock the user's file" rule each got a dated
  amendment that cites this section. The old text stays.

### Tests

- New: `extmutatetest` (14 `fsmutate` operations x clean / dirty-pinned / dirty-unpinned on a
  17 MB tab at the real threshold, through the frame's merge, then a save; plus a growth
  before the hashes are ready; 199 checks, ~30 s, needs `NEWTPAD_SESSION_DIR`) and
  `srcidletest` (a second process renames over a file that an idle tab has open, and during
  the hash pass; ~1 s).
- Migrated: the `dm_*` parts of `diskmergetest`, `csvedittest`'s quote-fault case, `lockprobe`
  (the Mapping row is gone), `lineidxtest`'s worker-source part.
- Sabotages, each restored after:
  - Idle close disabled: `srcidletest` FAIL "after 250 ms idle the source holds no handle
    (false), and a second process renamed a new file over it (exit 5, want 0)".
  - Damage flag skipped: `extmutatetest` FAIL "truncate/Unpinned: unpinned, hard ->
    src_damaged false, no byte of the new file" (and trunc_existing, create_always_*).
  - Hashes-ready guard removed: `extmutatetest` FAIL "nohash: refused as an append and
    reloaded (exit 0, appended 100, reloads +0) ... the changed byte on screen is the new one".
- Hidden driver smoke (ns `bread`, 17 MB log): open, an outside append absorbed (237,679 ->
  237,680 lines, no reload), an in-place overwrite and a truncate both reloaded clean.

### Numbers (bench/RESULTS.md, "Big-file after-run on the file source")

- Index including the hashes: 0.71-0.89x the baseline on every fixture, warm and cold. The
  line count alone is 2.1-2.4x faster (test1024 warm 862 -> 364 ms).
- Search, save, page, jump and drag: all pass.
- **Idle memory, 2 GB file: 100.8 MB private, no handle held** (82.3 MB before the open: the
  document costs ~18.5 MB). The baseline's working set after a search was 1.1 GB per GB.
- The first after-run missed four rows (open, test1024 wheel p99, log4608 regex, peak
  private). Round 2 below fixed or explained each one.

### Round 2 (the review's fix round; bench/RESULTS.md "Round 2")

- **Open.** A trace put ~0.85 ms in `GetVolumePathNameW` (the volume root a reopen by ID
  needs) and ~0.8 ms in `langs_ensure`. `volume_root` now uses the drive letter's root
  when its volume serial is the file's, and asks Windows only on a mismatch (a folder
  mount). The `langs_ensure` cost was a harness defect: main.odin loads the languages at
  startup, `bigfileperf` did not, so it now calls `langs_startup` too. After: log4608 warm
  7.47 ms (gate 7.59), cold 8.87; oneline1024 8.55 / 11.42; test1024 4.95 / 8.52. All pass,
  log4608 warm by 0.12 ms.
- **Peak private and wheel p99: the GPU queue.** "The driver" meant the GPU driver.
  `bigfileperf` renders offscreen and never presents, so the GPU driver queues frames
  without bound. `--gpusync` drains the GPU after each frame, outside the clock
  (`plat.gfx_wait_idle`, test builds). With the queue drained, interleaved with main
  patched the same way: test1024 private at end 111.4 MB (main 104.6, +7 = the bounded
  block cache), log4608 113.3 (main 114.4). Every scroll p99 is about half of main's
  (test1024 wheel 0.37 ms). Those rows are judged on `--gpusync` from now on.
- **D13 is fixed: a save keeps the undo history.** `doc_pin_settle` runs before any save
  over the document's own file that has undo or redo history. It starts the pin or waits
  for it, so the old original is in the spool before the replace. The piece tree and the
  undo stack stay, and nothing reloads. The coordinator suggested re-pointing the source
  at the new file instead, but the undo snapshots are piece trees over the OLD file's
  offsets, so those bytes must stay readable. Test: `extmutatetest`'s `saveundo` (a 20 MB
  file, one edit, a save before any frame, then Ctrl+Z gives the file as opened and
  Ctrl+Y the saved one). Sabotaged (no settle): FAIL "after the save the buffer is the
  file (false) ... no reload (+1), and Ctrl+Z gives the file as opened (false)".
- **langperftest under load.** Its adversarial row is pure `lex_lang` over memory, so no
  `src_read` is involved. Main's debug exe failed it the same way (1484 us) while the
  machine was busy. The exact step count stays the gate; the time is gated only in
  optimized builds (~150 us).
- **The regex row** is main's. Interleaved: T0 126.8 MB/s, main 111.3, this branch 113.5.
  The drop is `fix/audit-highs`'s per-line matcher (`ba783d4`).

### Deviations from the spec

- D10's window (a growth before the hashes is a reload, not an append) now lasts until the hash
  pass reaches the stride, not until the index is done.
- D13 as amended in round 2: a save secures the original in the spool first, so the
  source never goes hard from our own save. If the pin cannot be made (the test switch,
  a full volume, or the original changed under it), the save still goes ahead and the
  document reloads after it, which loses its history. Saving the bytes comes first.

### Owed

- Long paths (`\\?\`) are still not used by the file source.
- A save whose pin cannot be made still costs the history (above). Keeping the old file
  under a backup name (ReplaceFileW's backup, same volume) would cover it.
- `doc_pin_settle` blocks the main thread for the rest of the copy (about as long as the
  save's own write). A progress note would help on multi-GB files.
- oneline1024 was not rerun with the GPU drained.

## 6eb. Audit HIGHs: regex lines, formatters, encoding, instance, watcher, installer, crash reports, tests (2026-12-10, v0.113.0, branch `fix/audit-highs`)

This branch landed first and took 0.113.0; `feat/block-read-swap` takes 0.114.0. It fixes the 2026-12-09 audit
findings named below, one commit each. Every fix has a test that failed with the bug put back (the FAIL line
is quoted). `docs/audits/2026-12-09/14-verification.md` has a "Fix status" table with the commits.

### 09-01 — regex `^` and `$` were block-scoped (`ba783d4`)

- **Root cause.** `scan_regex` ran one VM over a 256 KB block, so `^`/`$` meant the block's start and end.
- **Fix.** One iterator per block, reset per line (`it.vm.memory` = the line, CR stripped). The
  substitution window in `find_subst_one` is the same line.
- **Test.** New `regexlinetest`; findtest and tailfollowtest expectations moved to line semantics.
  Sabotage: `FAIL ^ERROR matches the two lines that start with it (0+5; want 0+5 15+5)`.
- **Changed behaviour.** A regex that spans lines (`o\nb`) now finds nothing. A multi-line opt-in is a
  decision for Wyatt. Regex over 64 MB in debug: ~1085 ms before, ~1220 ms after.
- **Owed.** A line longer than SEARCH_BLOCK + slack is still split, so `^`/`$` can be wrong there.

### 05-01 / 05-03 — formatters that changed the document (`c7b5780`, `614c39a`)

- **CSS.** `:not(:last-child)` got a space after the colon. Colons inside parens, `url(` and `#{}` are
  now copied as written, and a tokenizer backstop (`css_same`) refuses with `.Changes_Meaning`.
- **XML.** `<?php "a>b" ?>` and a DOCTYPE internal subset were cut; empty elements were expanded.
  PIs end at `?>`, `<!` honours quotes and `[]`, stray top-level text is refused, and an event-stream
  backstop (`xml_same`) refuses anything else that would change.
- **Tests.** Base tests `test_css_format_audit_inputs`, `test_xml_format_audit_inputs`, `test_css_same`,
  `test_xml_same`. Without the backstops: `got "li:not(: last-child) {...}"`, `got "<r>\n  <a>\n  </a>..."`.
- **Owed.** The XML verifier does not know HTML inline whitespace. 05-02 (.sass) was already fixed.

### 05-04 — encoding judged on the first 4 KB (`75fa971`)

- **Fix.** `detect_encoding_src` reads through `src_read`: the 64 KB head, then the whole file if it is
  in memory and ≤16 MB, else middle and tail samples. `utf8_valid_prefix` judges a cut sequence's
  present bytes. `doc_open` and `doc_open_source` call it (sniff lines only; the read paths are untouched).
- **Test.** enctest's 100 KB late-CP1252 case; base `test_detect_encoding_past_the_head`. Sabotage:
  `FAIL a Windows-1252 byte at 100 KB is Windows-1252: enc=UTF8`.
- **Owed.** `exact=false` is not yet shown as "UTF-8 (guessed)". A large mapped file is sampled, not proven.

### 08-05 — a torn-off window held the single-instance mutex (`0b07d65`)

- **Root cause.** `instance_claim() && !detach` claimed first, so every torn-off window held the mutex
  for life. With the main window closed, each launch handed its file to a torn-off window. The hand-off
  also used FindWindowW, which returns the first window of the class.
- **Fix.** `instance_startup_claim` checks `detach` first. The primary marks its window with a property
  (`instance_mark_primary`), and the hand-off finds that window.
- **Test.** New `instancetest`: two real processes on a private mutex name, plus two test windows.
  Sabotage: `FAIL with only a torn-off window alive, a new launch IS primary (child false, parent false)`;
  `FAIL the hand-off finds the PRIMARY's window`.

### 04-01 — the watcher leaked its temp arena (`2131c10`)

- **Fix.** `watch_worker` frees its own `context.temp_allocator` every cycle; `plat.file_stamp`'s wide
  path went there and nothing freed it (~54 B a stat, ~63 MB a day with six tabs).
- **Test.** watchtest, 60 polls of 3 long paths. Sabotage: `FAIL the watcher's temp arena holds 82440 bytes`.

### 04-05 — `install.ps1 -SkipBuild` installed a debug exe (`02d7e58`)

- **Fix.** `tools\exe_kind.ps1` reads the PE subsystem (2 = GUI) and the size (< 3 MB). install.ps1
  refuses before it stops Newtpad or copies, and says why.
- **Test.** `tools\exe_kind.ps1 -SelfTest` (synthetic PE files, plus the order in install.ps1).
  Sabotage: `FAIL install.ps1 refuses a non-release exe before it stops Newtpad or copies (refuse -1)`.
  It is not in the sweep; run it by hand.

### CRASH-02..07 — crash reports (`4cc3875`)

- **02 (partial).** The `.txt` has the image base, size, PE timestamp, the fault RVA and `newtpad+0x…`
  per frame. **Owed: a release PDB.** Measured: `-debug -o:speed` adds 5 KB to the exe and writes an
  8.5 MB PDB, but it sets ODIN_DEBUG (log level Debug in release, `file_source.odin:543`). A linker-only
  `/DEBUG /OPT:REF /OPT:ICF` PDB adds 512 bytes but holds publics only: Odin procs resolve to compiler-rt
  names (`_modti3 +0x115eb`). Wyatt's call; then release.ps1 must archive the PDB per tag.
- **03.** Access violations print `access: write at 0x0`; the registers follow.
- **04.** The report keeps the NEWEST 160 lines (it kept the oldest that fitted). Tab add/activate/
  close/detach and non-keystroke commands log at info, without paths.
- **05/06.** The home folder is written `%USERPROFILE%`; opens log the size only (not the path; not the extension,
  which filetypeseamtest counts as a type decision outside filetype.odin). The dialog and the issue body say the `.dmp` can hold document text and must not be posted.
  A small shareable dump is not written (owed).
- **07.** `crashtest` builds a primary App with a dirty tab when a scratch session dir is set.
  New `crashreporttest` crashes it as a child and checks the report, session.txt and the backup.
- **Sabotages** (all at once, 11 FAILs), e.g. `FAIL session.txt was written by the crash handler`;
  oldest-first report: `FAIL the NEWEST line before the fault is in the report, past a full ring`.
- **Seen.** In a `release tests` build `crashtest null` dies as ILLEGAL_INSTRUCTION (the optimizer
  turns the null store into ud2), so crashreporttest's 0xC0000005 check is debug-build only.
- **Not done.** CRASH-08 (non-atomic `handling`), CRASH-09, CRASH-10.

### T-05 and the tests that could not fail (`28524da`, `ecdcaf5`)

- **T-05.** `table_widths_cover_visible`, called by `table_draw` before it reads the widths, appends a
  column for each field a visible row has beyond the sample. Sampled columns never resize.
  Test: tablegridtest, 600 rows of `a,b,c` then `a,b,c,d,e`. Sabotage: `FAIL scrolled to rows of 5
  fields: 5 columns (widths 3, drawn 3)`.
- **TS-02.** The CRLF Enter checks moved from two-argument edittest to a counted `entereoltest`.
  Sabotage: `FAIL Enter on CRLF -> "hello\n\r\nworld\r\n"`, exit 1.
- **TS-05.** findtest's prologue is counted (`bad` first). Sabotage S07: `FAIL gutter 54 px,
  col_x/col_at_x round-trip: false`, now in the count.
- **TS-06.** `require_scratch_session` exits 2 (sessiontest without the variable: exit 2, was 0).
- **Owed.** The audit's modeguard scan that rejects a literal FAIL outside the check helper.

### The defs stack array (`391ec71`)

langperftest's `defs: [32]Lang_Def` is heap-allocated.

### Field wrap owed items and the 320 KB (`1240f17`, `9e47c0c`)

- **Refusal text.** Column select under field wrap said "press Alt+Z" (which gives word wrap, which
  refuses again). New refusals `.Field_Wrap_On` / `.Field_And_Word_Wrap_On` name Ctrl+Alt+Z (and then
  Alt+Z). One `block_refusal_note` replaces the two copies. Test: fieldfiltertest.
- **Driver state.** `doc.field_wrap_label`, from `field_wrap_label`. Test: selftest t2.
- **Release size.** Measured with `build.bat release`: v0.111.0's first parent 2,158,080 bytes;
  v0.111.0 2,489,344; main (v0.112.0) 2,508,288. `.text` grew 321 KB. A per-function diff of
  `-debug -o:speed` builds put ~100 KB each on `main`, `app_open_path` and `session_restore`: the
  64-entry split cache was inline in Document (10.7 KB), and LLVM compiles every by-value Document copy
  as a per-field copy. The cache is now one process-wide table (keyed by the field source's gen,
  which is never reused across documents). **This branch's release: 2,242,560 bytes.** Test:
  fieldsourcetest (two documents share the cache; `size_of(Document)` ≤ 16 KB). Sabotage:
  `FAIL two documents ... (pipe 3, vendor 3, pipe again 3; want 3, 7, 3)`, `FAIL Document is 23776 bytes`.
- **Lesson.** A big fixed array in Document costs code at every by-value copy, not just memory.

### main.odin hunks

- `instance_startup_claim` (new proc) and its call: `primary := instance_startup_claim(detach)`.
- `if primary {plat.instance_mark_primary(window)}` after `window_create`.
- The Alt-drag refusal switch became `block_refusal_note(refusal)`.

stalefocustest is green.


## 6ec. An untitled buffer's Split preview drew raw source after a fence (2026-12-10, v0.114.0, branch `fix/split-preview-raw`)

Owner, live use: *"Certain scrolls in the preview split make the preview lose its formatting."* His
screenshot: an untitled, modified tab (945 lines, a pasted Markdown test document), Markdown Split,
the right pane showing section 14 ("Math (MathJax)") as raw source lines on a code background, and
the type cell reading **Plain Text**.

### Reproduction

Driver, hidden, namespace `splitraw`: a generated 945-line document with section 14 at line 666,
pasted into an untitled tab (virtual clipboard, Ctrl+V), Ctrl+M twice. The type cell reads Plain
Text **from the paste on**, before any scroll. Wheeling the preview put a blockquote and the next
fence opener inside a code block (the frame after a run-up that started inside a fence). The new
mode `splitrawtest` reproduces it headless, through the producers the frame uses
(`md_anchor_from_top` for the source pane's scroll, `md_scroll_px` by `md_wheel_px` for the
preview's wheel, `md_pass` with the parity dump for the placement):

    FAIL md_fence_seed says "in a fence" at all 40 body lines (40 said not)
    FAIL source scroll: nothing below the closing fence draws as code (2 of 210 tops did, first at byte 1259)

The same bytes under `control.md` pass every line.

### The hypotheses

- **H1 (a re-sniff flips the type): false.** Markdown is never sniffed (§6dm), so a pasted untitled
  buffer is Plain Text from the start and stays Plain Text; nothing re-resolves the type on a scroll,
  an edit or the index rebuild (`doc_type_resolve` runs only at the §6dm events). The cell was honest.
  `splitrawtest` asserts the type is unchanged across every scroll it drives.
- **H2 (an unknown lex state falls back to raw): true in substance, but not through a fallback.** The
  preview has no "draw source" path. It drew source because it believed it was inside a fence.
- **H3 (the math path mis-parses): not the cause, but two defects found** (below).

### Root cause

`md_fence_seed` (`src/program/markdown.odin:3780` at `35fb2a8`) asked
`doc_lex_state_at` for the fence state at the walk's first byte. That reads the **document's** lexer,
and `doc_lex_state_known` (`src/program/lex_index.odin:488`) answers `.Normal` at once when the lexer
is not stateful. Plain Text has no lexer. But `doc_is_markdownish` admits every untitled buffer into
the markdown views, so the walk of an untitled buffer was seeded "not in a fence" at every byte. When
a walk began inside a fence -- the run-up above an anchor, or `md_ctx_seed`'s look-back reset line
landing in a fence body -- the CLOSING fence opened one, and everything after it drew as code until
the next fence line. In the owner's file that ran through all of section 14. **Which scrolls:** any
that puts the start of the preview's walk (or its container seed's reset line) inside a fenced block
-- a source-pane scroll of any kind (wheel, PageDown, scrollbar, Ctrl+End; all go through
`md_sync_top` → `md_anchor_from_top`) and the preview's own wheel. `md_fence_known` already used
Markdown's grammar for this case; its sibling did not.

**Why the tests did not catch it:** every md*/split* fixture is built under a `.md` name
(`mdfencetest` uses `x.md`), so the lexer was always Markdown's. The comment above `md_fence_seed`
even listed "an unsaved buffer switched into preview" as a known way to seed `false` -- written when
that was an extension-lookup edge, and never revisited when untitled buffers became Plain Text.

### The fix

`md_fence_lexing(doc)` is the one answer to "which lexer reads the fence state": the document's own
when its type is Markdown (`own`; its index may answer), else `base.lex_markdown` with the Markdown
row's anchor and validator. `md_fence_seed` and `md_fence_known` both read it. When not `own`, the
seed uses `lex_resync_state` (exact within `LEX_RESYNC_WINDOW` of byte 0) and does not ask
`lex_index_fence_open`, whose openers belong to the document's own lexer.

**Not done, deliberately:** the brief proposed "a type that is not Markdown drops the view to
Source". That would take Ctrl+M away from every untitled buffer, which is the very case the owner
was using, and it targeted H1, which is false. The type cell stays "Plain Text" in Split; whether a
paste into an empty untitled buffer should be sniffed as Markdown is a product question (§6dm says
Markdown is never sniffed) and is listed below.

### H3: the math section

From the drive screenshot after the fix: `\$5 and \$10` render as `$5 and $10`, inline `$...$` as
code-face spans, and the `\int`, `vmatrix` and `aligned` blocks as labelled "math" source blocks.
Two defects:

1. **Fixed: a line-final `\\` lost a backslash.** The paragraph join strips a trailing `\` as a
   hard-break marker, so `f(x) &= (x + 1)^2 \\` showed as `... \`. `md_join_run` now keeps the lines
   as written when the joined run is a math block (`md_math_block`).
2. **Owed: the `cases` block is not one block.** `|x| = \begin{cases} ... \end{cases}` starts with a
   pipe, `md_line_sig` does not call it paragraph text, and the run breaks: `$$`, the TeX line and
   `$$` draw as three paragraphs. Obsidian parses `$$` at block level, so anything may sit inside.
   The fix is to make `$$ ... $$` a block construct (a fence-like extent) rather than a joined
   paragraph -- which §6dv avoided because the fence seed knows nothing of `$$`. Not a bug-fix-sized
   change.

### Sabotage

| Sabotage | Result |
|---|---|
| `md_fence_lexing` returns the document's own lexer always (`if true {return l, a, v, true}`) | `FAIL md_fence_seed says "in a fence" at all 40 body lines (40 said not)`; `FAIL source scroll: nothing below the closing fence draws as code (2 of 210 tops did, first at byte 1259)` |
| `md_join_run` without the math-block swap | `FAIL the aligned block keeps its line-final \\ (a TeX row break, shown as written)` (untitled and control) |

Screenshots (scratchpad, not in the tree): before `splitraw\wheel\s04.png`, after
`splitraw\wheel2\s04.png` and `splitraw\after_math.png`.

### Owed

- **Past 64 KB, an untitled buffer's fence seed is still a guess.** It has no Markdown lex index, so
  past `LEX_RESYNC_WINDOW` the resync caps and answers `.Normal` (the old answer). A `.md` file has
  the index. Closing it means lexing a buffer shown in a markdown view as Markdown in the index too.
- The `cases` block (H3 item 2).
- Whether a paste into an empty untitled buffer should sniff Markdown -- Wyatt's call (§6dm).
  *Decided and shipped in §6ee: yes, on two distinct strong marks, never-typed tabs only.*
- `splitrawtest`'s wheel half never failed on its fixture: the preview's own run-up did not land in a
  fence there. The driver showed the wheel case live; a fixture that pins it is owed.

**`main.odin`: no hunk.** Files touched: `markdown.odin`, `test_modes.odin` (one new file-private
proc and one dispatch arm; the `defs` array is not touched), `version.odin`, this file.


## 6ed. Line commands, word highlight + Select Next, Reopen Closed Tab, Recent Files (2026-12-11, v0.116.0, branch `feat/edit-commands`)

Three of the five gaps in `docs/research/competitors-2026-12.md` §3.4 (gaps 1, 2 and 4; gaps 3 and 5
are `feat/find-all-tabs`). New files: `linecmd.odin`, `wordhi.odin`, `recent.odin`,
`test_editcmd.odin` (the bodies of the three new modes; their arms stay in `test_modes.odin` so
`modeguardtest` reads them).

### Gap 1 -- line editing commands (`linecmd.odin`)

- **Duplicate Line** (Ctrl+Alt+D), **Delete Line** (Ctrl+Alt+K), **Join Lines** (Ctrl+J), **Toggle
  Line Comment** (Ctrl+/), **Upper / Lower / Title Case**, **Trim Trailing Whitespace** (palette).
- **One shape, `doc_sort_lines`':** resolve a whole-line region, read it once, build the
  replacement, ONE `doc_replace_range` in a batch. So each is one undo step, a refusal changes
  nothing, and a no-op pushes no undo entry. Every read is capped at `LINE_CMD_MAX_BYTES`
  (= `SORT_MAX_BYTES`, 16 MB); a 100 MB single line costs one capped scan and a notice.
- **Region rule:** the caret's line, or every line the selection touches, **except a selection
  ending at column 0 of a line does not take that line** (VS Code). `doc_move_lines` now follows the
  same rule -- a behaviour change for Alt+Up/Down.
- Terminators are positional: Duplicate copies the region's own break (or the doc's EOL on an
  unterminated last line); Delete on the last line takes the break *before* it. A file without a
  final newline keeps none; CRLF stays CRLF.
- **Toggle Line Comment** is VS Code's rule: off only when every non-blank line is commented; on
  inserts `token + " "` at the common indent; blank lines untouched. The token is the new
  `Type_Info.line_comment`: hand-lexed rows in `FILE_TYPES`, and a `.lang` definition's FIRST
  `line_comment` marker (`langs_write_row`; documented in `docs/languages.md`). No token -> notice
  `[NO LINE COMMENT FOR JSON]`.
- **Case** uses `core:unicode` simple mappings; invalid UTF-8 bytes are copied. Its title table
  holds only digraphs, so Title falls back to upper. A bare caret converts the word under it.
- **Read-only views** (table, Preview) and a **live column rectangle** refuse *with a notice*
  (`command_is_line_edit`); before, the read-only guard was silent for every command.
- **Chords.** `Binding` has no shift bit (keys.txt rejects shift), so Sublime's Ctrl+Shift+D/K/T
  cannot be expressed; Ctrl+Alt is the house "variant" pattern. Ctrl+/ needed a new platform
  `Key.Slash` (VK_OEM_2 and keypad divide). Ctrl+R stays unbound.
- **Menus.** The Edit dropdown had room for ONE more row at 720 px before running under the status
  bar (the driver walk caught it; `menutest` did not). Toggle Line Comment joins the Format group;
  the rest are chord-and-palette only. There is no submenu widget, so no "Convert Case" submenu.

### Gap 2 -- selected-word highlight and Select Next (`wordhi.odin`)

- A single-line word selection of 1..200 bytes lights its other **whole-word, case-sensitive** uses
  on **visible rows only**, read under a per-frame budget (64 x `RENDER_LINE_CAP`, 256 hits). A bare
  caret lights nothing. Off in table, Preview, a filter view the list does not own, a rectangle.
- **One producer:** `find_match_rects`' body moved to `range_rects`, and the highlight draws through
  it -- so wrap, field wrap, hanging indent and h-scroll agree with the find highlight by
  construction. Theme role `Bg_Hover` (no new role); drawn below find matches and the selection.
- **Ctrl+D (Select Next Occurrence):** no selection -> the caret's word; a selection -> its next
  use (whole-word when the selection is a bounded word, substring otherwise), wrapping with
  `[SELECT NEXT WRAPPED TO THE TOP]`. Scans at most 64 MB on the input thread, then says to use
  Find. In the filter list it answers with a notice.
- **Owed: multi-cursor.** Ctrl+D moves the one selection; there is no multi-caret model (the
  column rectangle is the only multi-range selection). Ctrl+D adding a caret is the real feature.

### Gap 4 -- Reopen Closed Tab and Recent Files (`recent.odin`)

- **Reopen (Ctrl+Alt+T):** `request_close_tab` pushes a file-backed text tab (caret, selection,
  top, wrap, field wrap, md mode, table) on a 20-entry stack; a torn-off tab is not closed and is
  not pushed. Reopen reads the file **from disk** -- discarded edits stay discarded, untitled tabs
  are not kept. A gone file -> notice, entry dropped.
- **Persisted as `closed.txt` beside `session.txt`, not as a section of it.** Every session reader
  takes each line after `active` with six or more fields as a TAB, so a section would come back as
  phantom tabs in an older build (the §6dn rule). `session.txt` stays byte-for-byte format 6;
  `reopentest` restores a previous-format store with no `closed.txt`. Loaded only for the window's
  own store, not for adopted orphans.
- **Recent Files:** `app_open_path` records the path in `recent.txt` beside `filetypes.txt`
  (`session_root`), 30 entries, most recent first, case-folded dedupe. Same store discipline as
  `filetypes.txt`: stamp-checked cache, re-read before every write, atomic write, a newer format
  never overwritten, no store at all in a headless run without `NEWTPAD_SESSION_DIR`.
- **File > Open Recent…** opens a palette pick mode (`Pick_Kind.Recent_Files`): name, folder
  right-aligned and tail-clipped, a file missing when the list opened dimmed. Picking a gone file
  removes it with `[X IS GONE - removed from Recent Files]`. Empty -> `[NO RECENT FILES]`.

### Tests

`linecmdtest`, `wordhitest`, `reopentest` (one argument; `reopentest` needs `NEWTPAD_SESSION_DIR`).
Boundaries: first/last line, no final newline, CRLF, col-0 end, multi-byte, empty doc, undo/redo per
case, read-only and rectangle refusal through `command_dispatch`, a 100 MB single line (every
command under 2 s, refused), the shipped chords. `wordhitest`'s seam half compares the highlight's
rects with `find_match_rects`' at a word-wrap boundary and across a `RENDER_LINE_CAP` row split.

| Sabotage | Result |
|---|---|
| `line_cmd_region` without the column-0 rule | `FAIL selection ending at column 0 does not take that line: Ok "a\nb\na\nb\nc" (want "a\na\nb\nc")` (+8 more) |
| `word_hi_ranges` without the read past the row end | `FAIL capped row split: 2 highlight rects == 4 find rects, position and size` |
| `closed_reopen` without restoring cursor/anchor | `FAIL selection, scroll and wrap restored: [0,0] top 6 wrap true` |

`filetypeseamtest` flagged `strings.equal_fold` on paths as type decisions; path identity goes
through `same_file_name` instead.

### Owed

- Multi-cursor (above).
- Delete Line, Join Lines, the case changes and Trim are palette/chord only; the Edit menu is full
  at 720 px. A menu redesign (the UI direction work) is where they get rows.
- The status bar's `*` stays after undoing back to the saved text (seen in the walk; pre-existing).

**`main.odin`: one hunk**, in `render_frame` before the find-match draw: the word-highlight quads
(`word_hi_rects`). Files touched besides the new ones: `window.odin`, `drive.odin` (Key.Slash),
`keymap.odin`, `filetype.odin`, `highlight.odin`, `langs.odin`, `app.odin`, `commands.odin`,
`doc.odin` (`doc_move_lines` col-0), `find.odin` (body moved to `range_rects`), `menu.odin`,
`palette.odin`, `session.odin` (`closed_load`), `test_modes.odin` (three arms), `version.odin`,
`docs/languages.md`, this file. Release exe 2,311,680 bytes.
## 6ee. Ln past 4 MiB, Find in All Tabs, Markdown on paste (2026-12-11, v0.117.0, branch `feat/find-all-tabs`)

Three of the competitors doc's five gaps (gaps 3 and 5, and the paste half of the type story).
0.116.0 is `feat/edit-commands`'s; this is 0.117.0 whichever lands first.

### 1. The status bar showed no `Ln` past ~4 MiB

**Root cause:** `doc_line_at` (doc.odin:6222-6225 at v0.115.0) returned 0 for any offset past
`STATUS_LINE_CAP` (4 MiB) and otherwise counted newlines from byte 0. It never asked the line
index, which the gutter (`doc_line_no_at`) already used. So on a 200 MB log the caret at the end
read `Col 1` with no line, while the gutter beside it drew the exact number.

**Why no test caught it:** the blank was the CONTRACT. The comment above it said "0 past it", the
driver reported it as `line_capped`, and the one test that named the cap (blocktest, "doc_cursor_line
returns 0 (unknown) past that cap") quoted it as a known limit. No test at v0.115.0 put a caret
past 4 MiB and read the status cell, so nothing compared it with the gutter beside it.

**Fix (one producer):** `doc_line_at(doc, off) -> (line, exact)`. In order: the index
(`doc_line_no_at`, exact); under the cap, a count from byte 0 (exact); within the cap above the
index's `edit_floor`, a count from the floor (exact); else `doc_line_estimate`, the nearest
checkpoint plus the measured density, shown as `Ln ~N`. Never blank. `doc_cursor_line` caches on
(cursor, `offset_epoch`), so an edit that moves bytes recomputes. `doc_line_offset(doc, n)` is the
reverse (binary search over checkpoints, then a walk), used by Go To Line (Ctrl+G and `:N`), so
`:2026826` lands on the line the cell then shows. The driver reports `line`, `line_exact`,
`line_capped`.

`statuslinetest` (200 MB fixture made by `mkfixture`, deleted after): offsets 0, 4 MiB±1, middle,
end, before and after the index, a half-built index, Go To Line at the end and the middle (under
50 ms), Ctrl+End round trip, gutter row 0 against `doc_line_at`, an edit at the top.

### 2. Find in All Tabs

- **The toggle:** an `All tabs` chip in the find bar, `Alt+A` in the `.Find` context, palette
  `Find: All Tabs`, View menu (checked, enabled only with a second tab). Drawn only while more than
  one TEXT tab is open. Off at launch, never saved (`App.find_all`). `find_scope(app)` is the one
  answer, handed to `find_controls` / `find_control_at` / `find_input_box` / `find_count_right` by
  the draw, the click, the hover and the driver's layout alike. With it on the chip is drop rank 0:
  it changes what every other control does, so it is the last thing a narrow bar hides.
- **Count:** `3 of 41 in 4 tabs` (`41 in 4 tabs` with no current match, `+` while any count runs
  or hits the cap, `0 / 0` in danger when none). The active tab's own search plus a
  **count-only search** of every other text tab: `Find_Count` (find.odin), the same scan and
  worker as `search_worker` with the result arrays off (`emit` skips them when `matches == nil`),
  file sources held in the same slices. Keyed on (`find_query_key`, `revision`, `pt.length`);
  `find_invalidate` also stops it on every edit (two layers: the sabotage needed both removed).
  `find_all_tick` (main loop, after `find_merge`) reaps and restarts; at most 2 large-tab workers
  at once, small tabs inline. `find_all_running` keeps the loop polling.
- **Stepping:** F3 / Shift+F3 (new `.Find` binding, shift read in the action), Enter /
  Shift+Enter, the steppers. Inside the tab it is `find_next` / `find_prev`. Past the last match
  (once settled) or before the first (any time: matches publish in offset order) it moves to the
  nearest tab in strip order with a count above zero, wrapping; `find_all_adopt` copies the query,
  replacement and toggles; `Find.hop` (±1) has `find_merge` select that tab's first match, or its
  last once its scan is done. `fsel.reveal` makes the main loop scroll the switched-to tab.
- **Replace All:** one question, `Replace 41 matches in 4 tabs?` (`+` while partial), then
  `find_all_replace_all`: per tab adopt, `find_wait`, `find_replace_all` (one undo step per tab),
  read-only views skipped and counted, a bar that was closed is closed again.
- **Filter (Ctrl+L) stays this tab's.** The pill reads `Filter tab` while the scope is on.

**Owed:** a results list (every match across tabs in one panel). Without it the filter view cannot
span tabs either. And the one-tab count column (62 px) already crowds the field at 640 px with a
five-digit count (`1 / 19853`); that is older than this change.

`findalltest` (one-argument): one tab (no chip, Alt+A refuses), three tabs including a 20 MB file
on the file source (counts, the text, no bar opened and no arrays kept by a count), F3 across tabs
both ways with wrapping, Shift+F3 from a tab still scanning, an edit in a background tab, regex
`^ERROR` per line, Replace All with one undo per tab, and the seam: drawn == clickable for every
control at 13 widths × 3 scopes, the count clear of the field, the chip present whenever the scope
is on.

### 3. Markdown on paste

`base.sniff_markdown` (sniff.odin §8), asked by `doc_type_resolve(.Pasted_Into_Empty, fresh)` only
when `fresh` (the tab's `revision` was 0 before the paste: never typed, even if emptied again),
untitled, still Default, and only after `sniff_type` and the user's `[detect]` definitions said
nothing. It needs `SNIFF_MD_MIN_MARKS` = 2 DISTINCT marks: ATX heading, a CLOSED fence, a list block
(2+ consecutive items, not `key: value`), a link whose target looks like an address, a table header
over a delimiter row, front matter. Inside a fence no other mark counts. A YAML veto: 3+ column-0
`key: value` lines making up 30% or more. Result: `.Markdown`, source `.Sniffed` (not learned,
enters no view), notice `Detected Markdown — File Type… to change`. The corpus found two false hits
on the first run, `[a-z](foo|bar)` and `make # see [x](y)`; both now in `MD_CASES`.

`pastemdtest` (one-argument, virtual clipboard): README, one heading line, one dash line, a shell
script, CSV, typed-then-emptied, a second paste, a named empty file.

### Sabotage

| Sabotage | Result |
|---|---|
| `doc_line_at` skips the index (`ok && false`) | `FAIL   indexed: offset 4194305 is line 40786, exact, and the cell says so (got 40786 exact=false, cell 40786~true)` (11 failures) |
| `find_input_box` lays out without the scope | `FAIL   w=1280 offered=true on=false: 8 controls, 4 drawn-but-not-clicked, ...` (26) |
| count staleness: no `rev`/`length` check AND no `find_count_stop` in `find_invalidate` | `FAIL   the edit makes it stale` (4) |
| `find_all_step` never moves tabs | `FAIL   F3 past a's last match opens the big tab on its FIRST match (active 0, current 0)` (6) |
| the backward edge waits for a settled scan (the driver walk found this) | `FAIL   Shift+F3 before the first match of a tab still scanning goes back to a's LAST (active 1, current 0)` |
| the count column back to a fixed 150 px (the walk saw it clipped) | `FAIL   w=1280 offered=true on=true: ..., field clear false` (13) |
| the chip keeps drop rank 1 when on | `FAIL   w=0560 offered=true on=true: 3 controls, ..., mode shown false` (3) |
| `fresh := was_empty` | `FAIL   typed first, then emptied: never re-typed: type Markdown (want Plain)` |
| `SNIFF_MD_MIN_MARKS :: 1` | `FAIL   one heading-like line stays Plain: type Markdown (want Plain)` (2) |
| the link target need not be an address | `shell script with comments: marks {Heading, Link}` (odin test) |

**`main.odin`: six hunks, all Find in All Tabs.** (1) the idle-poll condition adds
`find_all_running(&app)`; (2) the find bar click passes `find_scope(&app)` to `find_control_at`;
(3) `find_all_tick(&app)` after `find_merge`, and the ensure-visible condition also runs when
`fsel.reveal` is set on a tab switch; (4) `render_frame` computes `scope` once and hands it to the
hover and `find_input_box`; (5) the count text and its colour come from `find_bar_count`;
(6) `find_controls` gets `scope`. `stalefocustest` green.


## 6ef. Hearth batch 1: palette, roles, Follow Windows, rect stroke, draw list (2026-12-11, v0.118.0, branch `ui/hearth-1`)

Batch 1 of `docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`, against `docs/ui-spec/` §1, §19.
Colours only: no layout, no proportional chrome text, no title-row merge. Pictures:
`docs/ui-redesign/progress/batch-1/` (`board-batch-1.png` is v0.117.0 against this build).

### 1. The draw list (`src/renderer/renderer.odin`)

`renderer.Draw_List` holds rects (`plat.Quad`) and glyph instances in paint order, as commands
merged when the kind repeats; `flush` submits one `quads_draw` / `text_submit` per run (chunked at
`MAX_QUADS` / `MAX_TEXT_INSTANCES`). Temp allocator, no new arena. `platform/text.odin` gains
`text_glyphs` (shape a run into instances without drawing) and `text_submit`. Glyph instances can be
deferred to a frame-end flush because the atlas only grows or recycles in `text_frame_begin`.

Only the CHROME uses it (`render_frame` from the filter banner on: tabs, Font / Settings / history
pages, menus, palette, find bar, status bar). The editor and preview still draw directly: batch 10.

`drawcount <file> [--find q] [--menu] [--palette]` (the two new flags, plus `chrome draws issued` and
a `render_frame CPU` median over 200 frames). `server.log`, 1280x720, debug build, this machine:

| View | v0.117.0 draws | v0.117.0 CPU | batch 1 draws (chrome runs) | batch 1 CPU |
|---|---|---|---|---|
| plain | 68 | 1162 µs | 47 (19) | 1145 µs |
| `--menu` | 94 | 1214 µs | 61 (33) | 1192 µs |
| `--palette` | 74 | 1186 µs | 50 (22) | 1160 µs |
| `--find ERROR` | 85 | 1459 µs | 56 (25) | 1478 µs |

With the draw list alone (before any colour moved) the frame digests were IDENTICAL to v0.117.0's
on all four: the stream did not change, only its submission. CPU is inside run-to-run noise.
**These are the numbers later batches
assert ≤ against.** The spec's §19.3 budget (≤ 24 draws with a menu open) is NOT met: about 28 of
the draws are the document passes, which stay direct until batch 10, and strict paint order limits
merging where rects and text alternate (a menu row is fill, label, hint). The next lever is per-layer
ordering inside a surface (all of its rects, then all of its text).

### 2. `Quad.stroke`

`stroke: f32` taken from the padding (`_pad: [2]f32`, still 64 bytes; `draw_trace.odin` asserts the
size and `offset_of(stroke) == 52`, the `ISTROKE` input offset). A stroked instance always takes the
SDF path. **Deviation from §19.1's HLSL:** the ring uses a LINEAR one-pixel ramp on both edges
(`saturate(0.5 - d/aa) * saturate(0.5 + (d + stroke)/aa)`), not the fill's `smoothstep`: smoothstep's
ramp is two pixels wide, so a 1 px border on whole pixels lands as 0.71 + 0.16 over two columns,
which reads as blurred. The fill path is unchanged (pixel-identical). The focus ring is one
instance (was four quads). Cost: none measurable (one more float per instance, the branch is
uniform per instance).

`quadsdftest` adds, on the headless GPU at 100/125/150/200 % and stroke 1 and round(2s): every
straight edge exactly k full pixels then empty, the middle empty, the square corner cut away, and
the coverage summed over the corner = the quarter annulus's area within 2 %.

### 3. Roles

Every existing role in Dark and Light takes §1.1/§1.2's value; `Link`, `Bookmark`, every `Syn_*`
and every preview role keep v0.117.0's. **13 new roles**, not the 14 the spec counts (its table
lists 13): `Bg_Sunk Bg_Press Segment_On Control_Border Accent_Hover Accent_Pressed On_Accent
Accent_Text Find_Match_Current On_Match_Current Log_Error_Row Lift Scrim`, plus **8 `Md_*` twins**
(the spec expected five): `Md_Text Md_Bold Md_Secondary Md_Muted Md_Accent Md_Accent_Wash Md_Mark
Md_Border` — `Text_Bright` (bold), `Find_Match_Bg` (==mark==) and `Border_Subtle` (the property
pill) were the three reads it did not list. 56 → 77 roles. The quiet grey (S1) is ONE constant per
theme, `HEARTH_QUIET_LIGHT` / `HEARTH_QUIET_DARK` (`#6F675B` / `#A09B93`).

`theme_parse_hex` accepts `#rrggbbaa`; export writes the alpha when it is below 1. `Lift` and
`Scrim` are stored with alpha (`THEME_ALPHA_ROLES`); an alpha on any other role is applied, not
clamped.

**The derive rule** (`THEME_DERIVATIONS`, replacing `THEME_DERIVED` / `theme_derive`): a role a file
did not set is re-derived ONLY when the file changed one of its sources (in dependency order, so a
derived role counts as changed for the rows below it); otherwise it keeps the base's value. So a
v0.117.0 export (it names all 56 old roles) derives every new role from its own colours and every
twin equals the chrome role it set — its preview is v0.117.0's — while `base dark` + `accent
#00ff00` re-derives only the accent family and `Md_Accent`. The three constant roles
(`On_Match_Current`, `Lift`, `Scrim`) re-derive when the file sets `bg_base`. On an Obsidian base
the five preview roles Obsidian states (`Md_Done Md_Strike Md_Table_Head Md_Table_Zebra
Md_Link_Icon`) are pinned (`Theme_Builtin.pinned`), as before; the twins are not. The Obsidian
built-ins derive D's roles from their own neutrals (`theme_derive_all`).

Chrome wiring (commit "Draw the chrome in the Hearth roles"): menus, palette and history are
`Bg_Raised` with a flat `Lift` (offset `sx(3)`) drawn first; the palette draws LAST in the chrome,
over a full-window `Scrim`; the menu keyboard row is `Selection_List` (= hover) with `Text_Primary`,
not the accent slab; checks are `Accent`; disabled menu labels `Text_Dim` (the Text_Dim guard now
allows menu.odin one use); separators `Border_Subtle`; menu titles `Text_Secondary`; the filter
search row and the find field interior `Bg_Sunk`; text on accent chips `On_Accent`; small accent
text (palette matches, prefixes, lit find hints, Settings "On", the history's current row)
`Accent_Text`; the tab strip is `Bg_Panel` (frame); the caption close hover is Windows' `#C42B1C`
with a white glyph, a constant, not `Danger`. No literal colours remain in chrome draw code except
that one, which the spec requires.

### 4. Follow Windows

`THEME_FOLLOW_WINDOWS :: "Follow Windows"` resolves through `theme_builtin` (so resolve, file path,
export target and the Settings list all answer for the theme on screen) by `g_system_light`, which
is ZERO (dark) unless `main()` reads `plat.system_apps_use_light()` (`AppsUseLightTheme`: 1 or missing
light, 0 dark). Re-read only when `WM_SETTINGCHANGE`'s lParam is exactly `"ImmersiveColorSet"`
(`Window.theme_changed`), handled by `theme_follow_system`; `theme_frame_sync` sets
`DWMWA_USE_IMMERSIVE_DARK_MODE` whenever the theme's base (page luminance) changes. `settings_default`
is Follow Windows; `settings_load` sets Dark before parsing an EXISTING file, so a file with no
theme line stays Dark. A driven instance never reads the registry: `--system-theme light|dark` and
`{"cmd":"system_theme","light":B}` (python: `start(system_theme=)`, `system-theme light|dark`).

### 5. The preview freeze, proved

`mdparitytest` renders a fixture with every coloured construct under Dark and Light, then again
with all 36 roles the preview must not read scrambled to loud colours (only `Bg_Base`,
`Selection_Doc`, `Link`, `Md_*`, `Syn_*` kept): 0 bytes differ. `themetest` holds each twin and
`Md_Done/Strike/Table_*/Link_Icon` against `tools/theme-fixtures/{dark,light}-v0117.theme` within
half an 8-bit step. The parity harness (`NEWTPAD_OBSREF_NS=hearth1`): 0 new, 0 fixed, both configs.
The page colour and selection change on purpose (§1.4).

### 6. Tests and sabotages

`themetest` (Hearth part, `theme_hearth_test`): spec values, all four built-ins, Obsidian twins,
v0.117.0 fixtures, the accent-only file, `#rrggbbaa`, the 7/9-digit export round trip; 22 new
contrast pairs (4.5 text, 3.0 for `Control_Border`, caret, focus ring). NEW `followwindowstest`
(one-argument). `mdtest`, `mdzebratest` and the front-matter checks now read the twins.

| Sabotage | Result |
|---|---|
| drop the stroke term | `FAIL focus ring: the middle is left alone (r=217)`, `FAIL stroke 1 @100%: each straight edge is exactly 1 full pixel(s) then empty (no smear)` |
| stroke with the fill's smoothstep | `FAIL stroke 1 @100%: corner coverage 11.51 px^2 = quarter annulus 11.78 (within 2%)` |
| `quote_bar = g_theme[.Accent]` | `FAIL Dark: 36 chrome roles scrambled, preview pixels identical (528 bytes differ, first at px 40,459)` (and Light) |
| `base_col := g_theme[.Text_Primary]` | `FAIL Dark: ... (8238 bytes differ, first at px 50,245)` |
| light quiet grey `#8F877B` | `FAIL Light Text_Muted on Bg_Base: 3.43:1 (need 4.5)` (+4 more) |
| the derive rule never derives | `FAIL Dark v0.117.0 file: Bg_Sunk derives from its own Bg_Panel, not D's` (and the other new roles) |
| Follow Windows re-themes an explicit choice | `FAIL explicit Dark: a system flip leaves it Dark` (and Light) |

### 7. What this batch got wrong, and what is owed

- The spec's 14 / five-twin counts were wrong (13 / eight); the draw budget is not met (above).
- `statusbartest` and the Text_Dim guard are source-text checks; the draw list broke the first
  (fixed by updating the needle). Source greps keep costing a round.
- `tools/drive/selftest.py` pinned v0.117.0's Dark `Bg_Base` (`#221F1C`) as a literal; the final sweep caught it (`FAIL an editor pixel is Bg_Base #221F1C +-1 -- got #1C1B1A`). Now `#1C1B1A`. Batch 1's own runs missed it because the selftest only runs in the sweep.
- `md_task_prose_style(false)` is dead code (only ever called with `true`); a sabotage there
  proved nothing and was replaced.
- One parity run reported 2 "new" rows in `dark-r700 embeds` (an image not yet decoded); a rerun of
  that fixture was clean. The harness races image decode.
- Owed: the spec's contrast NOTICE for an alpha on a non-alpha role (§17); `Bg_Press`,
  `Segment_On`, `Control_Border`, `Find_Match_Current`, `Log_Error_Row` have no consumer yet
  (batches 4–9); per-layer draw ordering; the Settings page's footer note overlaps "More settings"
  at 800 px (v0.117.0 does the same).

**`main.odin` hunks:** (1) `import rd`; (2) startup: read the system answer (not when driven),
resolve, set the DWM frame; (3) per frame: `theme_follow_system` + `theme_frame_sync`; (4)
`render_frame` begins a draw list before the filter banner and every chrome draw goes through
`rd.rects` / `rd.text`; (5) find field `Bg_Sunk`, chip text `On_Accent`, lit hints `Accent_Text`;
(6) the palette draws after the status bar; (7) `rd.flush` + `g_chrome_runs` before present.
`stalefocustest` green.


## 6eg. Hearth batch 2: chrome text and icons (2026-12-11, v0.119.0, branch `ui/hearth-2`)

Batch 2 of `docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`, against `docs/ui-spec/` §2.5, §2.6.
The chrome's text leaves the monospace cell grid; no control moves and no row height changes.
Pictures: `docs/ui-redesign/progress/batch-2/` — `board-batch-2a..2d.png` (batch 1 left, batch 2
right, light then dark), `2e` (640 px wide), `2f` (150 %, and the icon sheet).

### 1. The text path

`Font_Set` gains `.UI_Semibold` and `.Icon`. `text_load_ui_faces` asks DirectWrite for **Segoe UI
Variable Text**, then **Segoe UI**; `text_ui_face` reports which one loaded. Chrome runs are walked
with the face's DESIGN-METRIC advances (`advance_get` / `prop_advance`, scaled to px), cached per
(set, glyph, px). **Deviation from the spec:** no `shape_run`, so no kerning and no ligatures; it is
the same walk the measure uses, so draw and hit test agree by construction. Segoe UI Variable's
digits are proportional, so counts and the status bar use emulated tabular figures
(`figures`: every digit on the widest digit's advance, centred) and pad with U+2007.

`program/chrome_text.odin` is the one producer: `chrome_size`, `chrome_text_w` (a two-generation
width map, `CHROME_W_CAP` 1024 entries, rotated not cleared), `chrome_measure` (a
`ui.Metrics.measure`, which every `ui` producer now calls in place of `len * cw`),
`chrome_metrics`, `chrome_baseline(_off)` (centred on the face's cap height), `chrome_text`, and
`chrome_text_fit` (`Fit_Mode` `.End` / `.Middle` / `.Start`, all measured). Sizes from
`metrics_recompute`, dp-rounded: `UI_TITLE_PX` 18, `UI_HEAD_PX` 16 semibold, `UI_QUERY_PX` 15,
`UI_ROW_PX` 14, `UI_PX` 13, `UI_SMALL_PX` 12; `dpitest` holds all six at 96–192 dpi.

**Font fallback, measured (`dpitest`):** `.UI` resolves to Segoe UI Variable Text on this machine;
with that family forced missing it falls back to Segoe UI. **The two are metric-identical** (the
same advance for every run tried: `iiii` 12.6, `WWWW` 48.6, "Settings and Window" 122.3 at 13 px),
so a width cannot tell them apart; the test tells them apart by raster coverage ('g' at 40 px:
153,496,340 against 152,955,338). A machine without the variable font gets the same layout.

### 2. Line icons

`ui/icons.odin`: 22 icons (§2.6) plus four caption glyphs (min, max, restore, close) as stroke lists on a 16-unit grid;
`text_icon_cached` / `text_icon_put` rasterise one into the glyph atlas under `Font_Set.Icon` per
(id, px), CPU-side, whole-pixel quads. 22 at 16 px = **5,632 bytes** of atlas. Batch 2 places them
only as the caption buttons (`ui_tabs.odin`, which drew a staircase of 1 px quads for the X). The
picture is `icons-16px.png` (both themes, Text_Primary and Text_Muted rows).

### 3. Fields

`ui/field.odin` + `program/chrome_field.odin`: `Field_State {caret, anchor, known}`, one
`chrome_field_layout` over the text's measured glyph stops (`text_x_stops`), read by the draw, the
press, the drag, the I-beam and the caret. Find, replace and the palette query have a caret, a
selection, click, shift-click and drag-select (`g_field_drag` keeps the editor's own drag off the
held button). New commands `Field_Left/Right/Home/End/Delete`, bound in `.Find` and `.Palette`;
`resolve_key` keeps them away from the filter list (`is_field_cmd`). No IME.

The Interface font setting is gone: `Setting_Id.Ui_Font`, the row and `ui_font_family` are removed;
an old file's `ui_font_family` line is parsed and ignored, and not written back (`settingstest`).

### 4. What moved to Segoe UI, by producer

Tabs (`tab_elide` / tab layout, `ui_tabs.odin`), menu bar titles and dropdowns (`menu.odin`),
context menu, palette (query field, rows, categories and chords right-aligned on the measured widest,
footer, File Type and Recent pickers; `palette.odin`), find bar (labels, fields, count, toggles,
action chips, hints; `main.odin` + `find.odin`), filter banner, status bar (`status_metrics`,
`doc.odin`), Settings (title semibold 16, rows 14, help 12, values; `settings.odin`), Font page
(`fontpage.odin`), undo history (`history.odin`), empty-document hints (two measured columns).

**Still monospace, and why:** the editor, gutter, filter-view rows and the Markdown preview — by the
batch's terms (parity harness below). The Markdown column-toggle glyphs (▏▎▍▌): Segoe UI has no
Block Elements, so they stay in the document face, measured (`chrome_measure_doc`), until they
become icons.

### 5. Costs

`drawcount` on batch 1's `server.log`, 1280x720, debug, this machine (batch 1 rebuilt from
`088e6d2` and run in the same session):

| View | batch 1 draws (chrome) | batch 1 CPU | batch 2 draws (chrome) | batch 2 CPU |
|---|---|---|---|---|
| plain | 56 (19) | 1132 µs | 56 (19) | 1136–1156 µs |
| `--menu` | 79 (33) | 1176 µs | 79 (33) | 1192–1222 µs |
| `--palette` | 61 (22) | 1115 µs | 60 (22) | 1140–1179 µs |
| `--find ERROR` | 73 (25) | 1445 µs | 72 (23) | 1473–1524 µs |

(§6ef's 47/61/50/56 were taken on other content; this table re-measured both builds.) The palette
first came out at 24 chrome runs: the caret drawn after the query text split a rect run.
`chrome_field_draw_marks` draws the caret and selection with the panel's rects (22). CPU is 1–5 %
up, inside the run-to-run spread seen across two runs. Steady frame: **the width cache hits 100 %**
(1,460 hits / 0 misses over 20 frames plain, 3,060 / 0 with the find bar), 0 rotations; atlas use
plain 56 `.UI` glyphs, 3 icons, 70 `.Doc`; a steady frame rasterises nothing.

### 6. Tests and sabotages

NEW `chromeseamtest`: renders real frames at 640/1280 px × 96/120/144/192 dpi with tab names in
CJK, emoji, Hebrew, a 300-character name and an `i`-run, captures every glyph instance the GPU is
given (`plat.draw_capture`), and fails any glyph outside the box the layout hit-tests (tab label and
close zone, menu titles, status cells, find controls and fields, palette panel), any empty label box
and any loose elision. NEW `chromefieldtest` (field carets, boundary and half-glyph clicks, drawn
glyphs against the probe, at 4 scales; find rows 0/1; palette press/drag/insert). NEW
`lineicontest`. `dpitest` gains sizes and the fallback; `drawcount` gains the cache and atlas lines.
`findtest`, `fonttest`, `menutest`, `keymaptest`, `keytest`, `filterseldragtest`, `statusbartest`
held the old behaviour or source text and were updated (the field keys exist now; Bold maps to
`.UI_Semibold` in the chrome).

| Sabotage | Result |
|---|---|
| `tab_elide` fits by the `.Doc` cell | `FAIL 0640 px @100% Editor : 16 boxes, 110 glyphs, 3 straddling, ... -- tab 3 label: glyph x 289..303 vs box 179..291`; `tabseamtest`: `FAIL i-run 72.1 px and W-run 189.1 px both fit 120` |
| status cells measured as runes × cell × 0.8 | `FAIL 0640 px @100% Editor : ... status cell 2 " ...5 B": glyph x 242..249 vs box 200..245` (8 configs) |
| field stops shifted half a glyph | 52 FAIL lines, e.g. `FAIL 100% wide "iiiiWWWWiiii": boundary clicks 1 off, half-glyph clicks 12 off, carets 12 off (worst 6.17 px)` |

Honest limit: a status cell measured as runes × the FULL cell does not overflow (Consolas is wider
than Segoe UI), so the status sabotage needed the 0.8; a narrower wrong measure is what it catches.

Parity (`NEWTPAD_OBSREF_NS=hearth2`): the sweep's run reported 2 new and 3 "fixed" rows, all in
`dark-r700 embeds` `p@:#1` (the image-decode race §6ef already names); a rerun of both configs:
**0 new, 0 fixed-but-ledgered, 0 errors**, 89 / 89 differences as ledgered. Sweep: 172 modes, the
one red row that parity run, `selftest: all ok` (no expected value changed).

**Exe size: over budget.** Release 2,388,480 bytes, +35,840 on 2,352,640 (+34,304 on `088e6d2`
rebuilt here, 2,354,176); the plan allowed 16 KB. A linker-map diff shows no single cause: `.text`
+23.7 KB across the new procedures (`chrome_text_w` 4.7 KB with its inlined map, `chrome_text_fit`
2.7 KB, `caption_btn` +3.3 KB with the icon path, `chrome_field_layout` 1.7 KB, `advance_get` 1.5 KB,
`main` +4.9 KB of field input), `.rdata` +3 KB, type info +1.3 KB. Not fixed here; the first lever is
the width cache's map (a fixed open-addressed table would be smaller), then `#force_no_inline` on the
chrome producers that `-o:speed` copies into each caller.

### 7. What this batch got wrong, and what is owed

- No shaping or kerning (above). Owed if a chrome string ever needs it (Arabic, Devanagari).
- The plan named the new tests `fieldseamtest` and `icontest`; both names were taken (the find
  bar's field seam and the app icon), hence `chromefieldtest` and `lineicontest`.
- Six old-behaviour assertions were found by the sweep, not before it; source-text needles again.
- The picture gate found the Settings restore-off note drawn over "more below" whenever the list
  scrolls (§6ef listed it as owed). The note now follows the version on its line.
- The driver gains `--dpi N` (and `start(dpi=)`): this machine's monitors are all 100 %, and the
  150 % picture needed one. It pins `window.dpi` at startup; a hidden window gets no WM_DPICHANGED.
- Owed: icons anywhere but the caption buttons (batches 4–9); the Markdown toggle glyphs as icons;
  the menu bar title keeps its hover after a menu closes under a still pointer (visible in the
  640 px pictures; not new).

**`main.odin` hunks:** (1) after `window_create`: a driven `--dpi` pins `window.dpi`; (2) startup no
longer reads `ui_font_family`; (3) palette: a press in the query field places the caret and starts
a field drag, ahead of `palette_click`; (4) find bar: a press in a field places the caret, the drag
extends it, `g_field_drag` cleared on release; (5) I-beam over the find fields; (6) the editor's
drag-select is skipped while `g_field_drag` is set; (7) status bar click hit-test without the cell
width; (8) empty-document hints as two measured columns; (9) the filter banner, find bar (fields,
count, toggles, chips, hints) and status bar draw through `chrome_text` on measured widths;
(10) `hint_find` measured with a fixed 16 px gap; (11) `metrics_recompute` sets the six chrome
sizes. `stalefocustest` green.


## 6eh. Hearth batch 3: the title-bar row (2026-12-11, v0.120.0, branch `ui/hearth-3`)

Batch 3 of `docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`, against `docs/ui-spec/` §4, §5,
§16. File, Edit and View move into the title-bar row; tabs become raised cards. Pictures:
`docs/ui-redesign/progress/batch-3/` — `board-batch-3a.png` (batch 2 against batch 3, both menu
modes, a menu opened from the row, hover and inactive, light and dark), `board-batch-3b.png`
(1400 down to 360 px, 13 tabs, 150 %).

### 1. One producer for the row

`ui/titlebar.odin` `title_bar_layout(in, metrics, measure, tabs_buf) -> Title_Layout` places
everything in the row: the app mark, the menu titles (or the folded ☰ button), the divider, the
tab cards, `+N ▾`, `+`, the drag area, search and the three caption buttons. `ui/tab.odin`
`tab_layout(card)` places the inside of a card: label box, 22 px close slot, 24 px close target
(full card height), dirty dot. Both are pure `f32` arithmetic and `odin test src\ui` reaches them
(5 new tests). `program/ui_tabs.odin` `title_bar(app, win, text, width)` feeds it (labels, titles,
the mode) and returns `Title_Bar` (the layout plus each shown tab's document and fitted label).
Every consumer reads that: `tabs_draw`, `tabs_hit_test`, `tabs_drag_update`, `menu_hit_test`,
`menu_hover_update`, `menu_origin` (dropdown anchor), the driver's `layout` and `state.tabs`, and
the tests. **Removed:** `tabs_layout`, `tab_elide`, `tabs_reveal_active`, `app.tab_scroll` (the
rail no longer scrolls), `menu_title_rect`, `menu_title_at`, `menu_bar_command(_at)`,
`menu_bar_baseline`, `Menu_State.revealed`, `window.tabs_right`.

### 2. The hit-test map

`ui.title_controls(L, out)` lists the rects that are the program's: each title (merged) or one
strip from x 0 to the last title's right edge (own row), ☰, each tab card, `+N`, `+`, search.
`title_publish` (called by `tabs_draw` every frame, and by `metrics_recompute` so `on_resize`
and a DPI change publish before any draw) copies them into `Window.caption_controls`
(`CAPTION_CONTROLS_MAX` 128; an `#assert` holds the ui maximum under it) with `caption_row_h`.
`window_nc_hit`: the resize borders first (not when zoomed, so the top edge above the tabs is
HTTOP while restored); then, above `titlebar_h`, the caption buttons (only inside the 40 px row,
`HTMINBUTTON`/`HTMAXBUTTON`/`HTCLOSE` from the platform's own width), then a published rect →
`HTCLIENT`, else `HTCAPTION`. So the mark, the divider, the gaps between cards, the 5 px above and
below a card and the drag area all drag the window, double-click maximise and right-click the
system menu — the OS's own handling, nothing new in the program. `ui.title_hit(L, x, y)` answers
the same question from the layout (Caption, Title, Menu_Button, Menu_Row, Tab, Tab_Close,
Overflow, Plus, Search, Cap_*); the seam test holds the two equal.

### 3. Narrow windows and overflow, as built

One ordered table, `ui.TITLE_GIVE_WAY` (owner decision: tabs give way first, menus last):
**Tabs_Shrink** (water-filling down to 96 px) → **Tabs_Overflow** (the first k tabs that fit at
96, the active tab swapped into the last shown slot, the rest behind `+N ▾`, which opens the
palette) → **Search** → **Menus** (titles fold into ☰; ☰ opens File, ← → walk the
rest) → **Plus** → **Mark** (drag minimum 40 → 24) → **Divider** (not in the spec: needed so the
active tab fits at 360). Own row skips Menus and Divider. Breakpoints measured by `narrowtest`
(100 %, 4 tabs): shrink ≤952, overflow ≤912, search ≤664, menus ≤624, plus ≤424, mark ≤392,
divider ≤360. Floor: `MIN_W_96` 318 → **360** × 240 (`WM_GETMINMAXINFO`). Encoding and Help stay
in the row this batch (the plan moves them into View and ⋯ in batch 4, which brings submenus).

### 4. The setting and the migration

`Settings.show_menu_bar` → `menu_own_row`; the row is "Menu bar: In title bar / Own row"
(`menu_bar_row 0|1` in settings.txt). An old file's `show_menu_bar 0` or `1` is read and ignored,
so both land on In title bar; a save drops the line. The v1 Alt reveal is gone: Alt still enters
keyboard menu mode and underlines the mnemonics, but never adds a row. Removed: the `>_` button
and the "Commands Ctrl+P" item — the search button, Ctrl+P and View ▸ Search commands remain.
The `>_` mark slot now holds the §16a app mark (paper, two lines, an `Accent` caret).

### 5. Tests and sabotages

NEW `captionseamtest` (~1 s): 4 scales × 2 modes × {1,4,12,40} tabs × 13 widths, 2,509,668 pixel
columns at three heights in the row (six in own-row mode). Per column: `window_nc_hit` equals what
`title_hit` says; "painted as a control" (the active card's border and `+N`'s fill at rest, plus
whatever the draw adds when each control in turn is hovered at its centre) ⇔ not `HTCAPTION`;
the restored top edge is a resize edge; every glyph in the row is inside a control or a caption
button and every control holds a glyph; the drag area keeps its minimum. NEW `narrowtest`
(1600 → 360 by 8, 2 scales × 2 modes × 4/12 tabs: no overlap, the active tab shown, steps only in
table order and never given back, drag ≥ minimum, tabs ≥ 96; the window floor at 4 dpis).
`tabseamtest` rewritten on `title_bar`/`tab_layout` (every column of a card hits that tab and
reorders to it, close ⊂ card, the 24 px target, label clears the slot, dirty does not move the
label, the 4 px reorder threshold, middle elision). `menutest` gains both modes × 1280/400 px:
Alt+letter opens each menu below the title area, → wraps, a click on each title (or ☰) opens it
under itself, own row never folds. `metricstest` gains the setting, migration and Alt checks.
Driver walk (hidden, `hearth3`): 12 files, layout names, drag area refused as non-client, a tab
dragged over the third moves there, a tear-off reaches `tab_detach` (spawn refused and recorded),
closing a dirty tab asks. `tools/drive/seamtest.py`'s floor size is 360 × 240; `palette_commands`
and `menubar.commands` are gone, `titlebar.search|menu|drag` are new.

| Sabotage | Result |
|---|---|
| titles drawn 3 px right of their rects | `FAIL @100% Merged 01 tabs: ... 54 mismatches -- first: 640 px: (34,20) nothing painted but WM_NCHITTEST 1 (Title)` |
| last tab's published rect runs over the drag area | `FAIL @100% Merged 01 tabs: ... 5569 mismatches -- first: 360 px: (177,20) WM_NCHITTEST 1, layout Caption` (+3 `odin test src\ui` failures) |
| gaps dropped (one rect over all cards) | `FAIL @100% Merged 04 tabs: ... 1360 mismatches -- first: 560 px: (79,20) nothing painted but WM_NCHITTEST 1 (Tab)` |
| tab minimum 80 | `narrowtest`: `FAIL @100% Merged 04 tabs: ... 33 bad widths -- first 912: a tab is 94, below 96` |
| `HTSYSMENU` for the mark | `FAIL @100% Merged 01 tabs: ... 624 mismatches -- first: 360 px: (12,1) WM_NCHITTEST 3, layout Caption` |

**Verified by hit-test only, not by a real pointer:** that Windows drags, maximises on
double-click, shows the system menu on right-click and shows snap layouts over maximise — all
follow from the HT codes, which are tested; the driver refuses non-client presses by design.
Maximised, snapped and mixed-DPI moves are the same code path (`titlebar_h` and the controls are
republished on every resize and DPI change) but were not exercised on a real monitor.

Sweep (`-Parity`, `NEWTPAD_OBSREF_NS=hearth3`): 174 modes, `selftest: all ok` (no expected value
changed). Three red rows were this batch's and are fixed: `themetest` (the inactive window's
close glyph used `Text_Dim`, now `Text_Muted`), `keytest` (menu mode is now ended by a route past
it, so the precedence check sets it again) and `surfacetest` (the tab menu's anchor rule is now
`CHROME_TOP`). Parity's red row was `dark-r700 embeds` `p@:#1` again (§6eg's image-decode race);
a rerun: 0 new, 0 fixed-but-ledgered, 0 errors, both configs.

**Exe size:** release 2,409,472 bytes, **+20,992** on 2,388,480 (the row's layout producer, the new
draw and the menu-bar setting; not broken down further).

### 6. What this batch got wrong, and what is owed

- The tab-reorder swap first exchanged the view slots after `app_swap_tabs`, so a drag moved the
  tab one place and then lost it; `tabseamtest`'s threshold check caught it.
- The dropdown anchors below the whole title area (spec §6.2 hangs it from the title), so a panel
  never covers pixels the OS owns. The tab context menu anchors at the row's bottom.
- Owed: tooltips (none exist in the product; the spec's tab, × and caption tooltips wait for
  batch 9); ☰ opens File rather than a menu of menus (batch 4's submenus); Encoding and Help into
  View and ⋯ (batch 4); the dirty-close dialog (batch 7).
- `tools/gen_icon` does **not** match §16a: its caret is `#D99B62` left of the lines, with no
  border and lines `#B3A897`; §16a and the in-window mark have a `#B9B0A2` border, `#8A8076`
  lines above a `#B0542A` caret. Not regenerated here (the shipped .ico and `icontest`'s committed
  bytes would change); owed.
- At 1280 px with 13 tabs every shown tab is at its 96 px minimum, so names elide ("not….md").
  That is the rule (shrink before overflow); a later batch may prefer fewer, wider tabs.
- The mark's 2-unit corner radius reads as nearly square at 16 px (direction D's board renders it
  softer).

**`main.odin` hunks:** (1) the Alt tap no longer reveals a menu row; (2) the comment before
`menu_bar_apply`; (3) tab release: tear off only if the drag moved past the threshold, then clear
`tab_drag_moved`; (4) `render_frame` no longer calls `tabs_reveal_active`; (5)
`metrics_recompute` drops the old tab-strip sizes and ends by setting `titlebar_h`,
`caption_row_h` and publishing `title_bar`. `stalefocustest` green.


## 6ei. Hearth batch 4: menus, submenus, context menus, palette (2026-12-11, v0.121.0, branch `ui/hearth-4`)

Scope as the Hearth plan (`docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`) gives batch 4.

**Menus (spec §6.2–§6.5).** Three bar menus, File / Edit / View, in sentence case with icons in a
leading column on every row. Encoding (two headings), Line endings, Zoom, File type, Theme
(generated from the theme files), Markdown view, Lines and Change case are submenus. Help's rows
and the editor-config rows left the menus for the palette (`menutest` names each). Panels: radius
12, 6 padding, 30 px rows, radius-6 row fill, a flat Lift, Border_Strong ring, right-aligned muted
key hints, a disabled reason in the hint column. A bar menu hangs 4 px under its title and 2 px left
of it, in the title row as in the own row; the open panels are published to `WM_NCHITTEST` as client
boxes (`Window.popup_controls`) because the top rows lie over the caption.

- **One producer for the chain.** `ui.menu_panel_layout` (new, `src/ui/menu.odin`, unit-tested)
  places one panel: Below (a title), Point (a context menu, flips left/up), Side (a submenu: content
  4 px from the parent row, first row level with it, flips left; with room on neither side it hangs
  from the window's right edge). `menu_chain` lays out every open level; draw, hit-test, hover,
  wheel, keyboard scroll and the driver read it.
- **Submenus.** A submenu row is `cmd = .Menu_Sub` plus a `Menu_Sub_Id`. It opens after a 120 ms
  rest (`menu_pointer`, driver clock aware; `main.odin` wakes the idle wait for it) or on Right /
  Enter; Left and Esc close one level. **Diagonal moves:** when the pointer leaves the parent row
  for an open submenu, the rows inside the triangle from that point to the submenu's near edge take
  no hover, and every move inside it restarts the 120 ms timer, so crossing other rows does not swap
  the submenu out. A click on a submenu row opens it at once.
- **☰** (folded titles) opens a root list (File / Edit / View); each row opens that whole menu as a
  submenu.
- **Keyboard:** Home / End (`Menu_First` / `Menu_Last`), type-ahead to the next row starting with
  the letter, Esc one level at a time.
- **Title highlight bug:** a title the menu closed under no longer stays lit under a still pointer
  (`menu_title_quiet`; lit again once the pointer moves).
- Context menus share the producer; the editor's carries `Find "word"` / `Show only lines with
  "word"` and, on Markdown, a Markdown view submenu. Value rows run payload commands
  (`Md_View_Set`, `File_Type_Set`, `Theme_Set`).

**Palette (spec §7).** 620 wide at 64, radius 12, a 48 px input row (search icon, 15 px query,
count or "Lines 1 to N" on the right), 34 px rows `[icon | label | sub text | key hint]`, section
headings, a hint row, list max 400 then scroll. Empty query: Recently used (the last three commands
run from the palette, session only) then the other tabs, most recent first. A typed query: Open tabs
then Commands. Empty and no-result states are message rows. Only one row is highlighted: the
pointer's while it moves, else the keyboard's. Geometry in `ui.palette_panel_layout`. The `>`
glyph is gone; `>`, `:` and `?` still work.

**Deviations from the spec, on purpose:** Format document stays live on every text file (spec:
JSON only); Field wrap is not greyed to "Log files only"; the app mark's radius is 3 units, not 2
(at 16 px 2 read as square). `gen_icon` is batch 2's (§16) and is untouched.

**Tests.** New `submenutest`: rest timer, the diagonal path (crosses Change case for several 40 ms
steps and Lines stays open), rest on another row closes, keys, placement and flip, ☰ → Edit → Lines
at 480 px, the quiet title, and drawn == laid out == clickable for every menu and each of its
submenus at 3 windows × 100/125/150/200 %. `menutest` now walks every `Command_Id`: each is a menu
row or a palette entry (chord-only verbs named), every row of every table (`menu_tables`) names a
command, every row spec §6.4 lists is in a bar menu, and every bar menu and submenu opens whole at
1280×720. `palettetest` gains sections / empty / no-result / recent and a row seam at 1280×800 and
360×240. Sabotages, each restored: drop View's Word wrap row → `FAIL every row spec §6.4 lists is
in File, Edit or View (missing: ["Toggle_Wrap"])`; no safe triangle → `FAIL Lines stayed open the
whole way`; delay 0 → `FAIL resting on Lines: closed at 100 ms (depth 1)`; chain hit-test ignores
separators → `FAIL File 360x240 @1.00: panel 0 row 4 hit-tests as 4`; palette layout ignores
`top` → `FAIL walking Down ... (first stray at step 10)`; no headings → `FAIL empty query: Recently
used (2), then the OTHER tabs (2)`.

**Pictures:** `docs/ui-redesign/progress/batch-4/` (41 shots, `board-batch-4a/b/c.png`,
`q-batch4-scrim.png`). **Still wrong / open:** the light Scrim (spec `#261E1657`) reads grey —
`q-batch4-scrim.png` proposes `#3B2A1A33`, Wyatt to choose; the Lift is barely visible in both
themes; at 480 px a third level covers its parent's label (the second stays readable); the
palette list keeps its full 400 px when a pick list ends mid-row.

**`main.odin` hunks:** (1) the character loop gives a typed letter to the menu's type-ahead while a
menu is open; (2) the idle wait wakes for a pending submenu (`menu_sub_wait_ms`). `stalefocustest`
green.


## 6ej. Hearth batch 5: the footer and its flyouts (2026-12-11, v0.122.0, branch `ui/hearth-5`)

Scope as the Hearth plan gives batch 5, against `docs/ui-spec/` §13, with the owner's q4 = A.

**The footer (spec §13.1).** 28 px, no fill, no border, no dividers. Position (`Ln 12, Col 4`, a
selection count on the left when there is one) and the file type are always shown. Encoding, line
endings and tab size show when the pointer is over the footer, when the keyboard is in it (F6), for
1 s after the pointer leaves, **or at rest when they are unusual**: an encoding other than UTF-8;
Mixed line endings (in `Warning`); a file whose first 64 KB is indented with tabs, or with tabs and
spaces both ("Tab size: 4 · mixed indent", in `Warning`; `doc_indent`, cached on the revision).
CRLF is not unusual on Windows. Below 300 px of window height the hover cells never show. The
left side carries `Saved` (1.5 s, Success), the filter count ("18 of 340 lines", focuses the list),
the selection (Accent), `Following` (a page up stops it), and on hover "340 lines · 12.4 KB".
Zoom shows when it is not 100 % (click: back to 100 %). Markdown tabs get Write · Split · Read,
CSV/TSV tabs Text · Table, as segmented switches. The warnings run and the centred Info notice stay
in the room between the sides; an error still holds the whole bar until batch 7 makes it a notice.

- **No jump.** `ui.footer_layout` (`src/ui/footer.odin`, unit-tested) lays the right side out from
  the right edge in two passes: the cells shown at rest first, then — only when revealed — the
  hover cells further left. A rest cell that may drop measures against the left side's REST cells
  only, so a hover cell on the left cannot push a rest cell off as the pointer arrives (the first
  version did, at ~365 px at 200 %; `statusbartest` now walks every width).
- **Drop order.** Hover and unusual cells drop from the left end first; position, type and the view
  switch are `keep` and drop only when they would leave the bar. *Deviation:* spec §5 says the
  Markdown switch never drops; below ~420 px position + type + a three-segment switch do not fit, and
  a cell drawn off the window is worse than one reached from View.
- **One producer.** `doc_footer_layout` (`program/footer.odin`) feeds draw, click, hover, the
  pointer shape, keyboard focus, the flyout anchor, `statusbartest` and the driver's
  `status.cell[k]` (+ `.seg[s]`). Widths come from `chrome_text_w`'s cache: a second layout of an
  unchanged footer measures nothing (checked).

**Flyouts (spec §13.2).** `ui.picker_layout` anchors a box above its cell: bottom 6 above the
footer, right edge on the cell's right, slid to stay 8 inside the window, cut to the room above.
The file-type flyout is the palette's type list (`Palette_Metrics.anchor`); encoding, line endings
and tab size are menu panels (`Menu_Anchor.Above`), 290 wide, with a note row (`Menu_Item.note`).
Encoding: "Reopen with" / "Save with" (today's commands, so Reopen still asks before it drops
edits). Tab size: 2 / 4 / 8 (`Tab_Width_Set`, saved) and "Other… (Settings)". Position opens Go to
line. **Keyboard:** F6 from the text or the find bar puts the focus on the position cell; Left /
Right move; Enter opens; Esc closes a flyout back to its cell, then gives the keyboard back to the
text; any press gives it back.

**Where each old status fact went:** Ln/Col → position cell; line count and size → one hover;
encoding / line endings / tab → one hover (or at rest when unusual); file type → always; dirty
` *` → the tab's dot (already there); selection, Saved, Following, filter count → left cells;
Wrap / Field wrap labels → View menu checks, and while field wrap is on a left cell says so ("Field wrap: no fields found" when it found none; a click turns it off); Markdown / Table labels → the switches.

**Tests.** `statusbartest` rewritten on the footer: quiet set; no rest cell moves on reveal (two
documents, 4 scales, 1600→360 by 1 px, two heights); unusual cells at rest and the indent cache
following an edit; selection, Saved, error, warnings run; the seam (every cell hit-tests as itself
at its edges and the footer's top and bottom rows, 4 scales, 320–1600 px); the narrow rule; each
flyout anchored on its own cell at 4 scales × 1280×800 / 640×480 / 480×800 / 360×240; flyout
picks change the tab; F6 / arrows / Enter / Esc; where each old fact lives. `src/ui`: six new tests
(`footer_*`, `palette_flyout_anchored`, `picker_anchor_flip_clamp`, `menu_footer_flyout`).
Sabotages, each restored: Enc never unusual → `FAIL an encoding other than UTF-8 shows at rest`;
flyout anchored on the position cell → `FAIL every flyout hangs from its own cell, inside the window
(24 of 51 wrong; ...)`; right side in one pass in spec order → `FAIL revealing the hover cells moves
no cell shown at rest (401 moved, 65 gone ...)` and `FAIL ...because every hover cell sits left of
every rest cell (1398 inside)`; the first floor rule → `FAIL ... (0 moved, 694 gone ...; Enc gone at
369 @2.00)`; in `src/ui`, the pass order swapped → `w=1280: hover cell 4 (right 1272) sits inside
the rest cells (from 1060)`.

**Frame cost** (`drawcount` on `footer.odin`, 200 frames): render_frame median 661.6 µs → 655.8 µs
(p90 755.8 → 732.6); chrome draws 15 → 4.

**Pictures:** `docs/ui-redesign/progress/batch-5/` (44 shots, `board-batch-5a..h.png`, before
against after with footer close-ups). **Still wrong / open:** the position text keeps batch 2's
figure-space slots, which read as gaps when the numbers are short (`Ln    1, Col   1`); the type
flyout cuts "Detect from content" to "Detect from con…" at 290 px; the Mixed note takes two rows.

**`main.odin` hunks:** (1) the idle wait wakes for the footer's linger (`footer_wait_ms`); (2) the
character loop swallows typed characters while the footer has the keyboard; (3) after the palette's
hover, `footer_hover_update`, and a left press takes the keyboard back from the footer (a right
press does it in `frame_context_press`); (4) a press on the footer runs `footer_activate`; (5) the
pointer is a hand over a cell that acts; (6) the inline status-bar draw is `footer_draw`.
`stalefocustest` green.


## 7. Build environment (Windows, this machine)

- **`build.bat` is the one build script.** `build.bat` = debug, **console subsystem** so the
  headless modes can print. `build.bat release` = `-o:speed -subsystem:windows`, the shipped exe.
  Append `run` to launch. Both embed `newtpad.res` (the per-monitor-v2 DPI manifest) and link
  `guarded.obj` (the SEH shim). **A bare `odin build` omits both.** If you edit `guarded_copy.c` or
  `newtpad.manifest`, delete the matching file in `build\` to force a rebuild.
- Sizes as of 2026-07-19: **debug ~1.3 MB, release 0.90 MB** (target 2-3 MB). Release grew from
  0.69 MB when the headless harness expanded — `test_modes.odin` is `package main`, so every test
  mode ships inside the customer's binary. Tracked in §5.
  **Re-measured 2026-08-04 at v0.66.0: debug 6,614,016 bytes (6.31 MB), release 1,445,376 bytes
  (1.38 MB).** Release is up 54% on the 0.90 MB figure above and still comfortably inside the 2-3 MB
  target, so this is drift worth knowing rather than a problem. The §5 entry that explains it is
  resolved — `NEWTPAD_TESTS` gates the harness out of release — so the growth since is real product
  code (markdown, tables, sort/filter), not the harness coming back.
- Tests: `odin test src\base -collection:src=src` (20 cases: encoding, line-nav, piece tree,
  lossy-encoding detection; since 2026-12-09 also `csv_test.odin`, the grid's one CSV grammar,
  including a random-line property test that the raw field spans tile the line).
- `csvedittest` (one argument, needs `NEWTPAD_SESSION_DIR`, 2026-12-09) is the grid cell editor
  against the audit's data-loss findings, through documents opened from files: a click and a
  click-away writes nothing, an edit changes no byte outside its field, quoting is kept, open
  (multi-line) fields and over-`RENDER_LINE_CAP` rows refuse, edits under a filter with and without
  a sort land on the drawn row, clearing a sort keeps a filter, and Undo/Redo work in the grid.
  **It owns two guards no other mode checks:** the no-op commit (`ce_untouched`: an unedited cell
  committed writes zero bytes and leaves the tab clean, revision unchanged) and T-03's full extent
  (edits under a filter, sorted and unsorted, land on the drawn row and the filter survives them).
  Since §6di it also owns multi-line records (continuation rows refuse; the quote-state cache
  across an edit above, a text edit, undo, redo and an append; the step and cap; checkpoints on a
  600 KB file; fault recovery), the pending-edit rule (Ctrl+S, close, tab switch and exit commit an
  open cell; an on-disk append or rewrite through `doc_take_disk_change`), the zero-pass
  `table_view_reset`, the Undo predicate's `!table_editing` through `key_route`, and prints the
  quote scan's cost line.
- **Headless test modes** (debug exe). **Set `NEWTPAD_SESSION_DIR` to a temp dir first** or the
  session modes write to, and reset, the real store under `%APPDATA%\Newtpad`:
  - **`.\tools\sweep.ps1` runs this whole list** (§6dk): every one-argument dispatch arm it finds
    in `test_modes.odin`, the two-argument file modes with their arity, then
    `python tools\drive\selftest.py` (hidden) last. Own process, timeout and session dir per mode;
    it greps `FAIL` as well as the exit code. **Every headless mode now runs on the virtual
    clipboard**, and `mode_done` fails any mode whose process reached `OpenClipboard`. The sweep
    also logs `GetClipboardSequenceNumber` per step (`ClipSeq`) against an idle sample, as a
    cross-check only — on this machine something else moves it ~0.7×/s with no Newtpad running.
    `-StrictClip` fails on any movement, for a quiet machine. Exits non-zero on any red row.
    Prefer it to a hand-assembled list.
  - **`clipboardrealtest` touches the REAL clipboard; run it only when asked.** It is the one mode
    left on the real path (a set/get round trip that must move the counter, with the old text put
    back), and `sweep.ps1` skips it. `clipguardtest` is its in-process mirror for the virtual path.
  - The harness itself: `modeguardtest [path]` — run it first; it is the check that the rest of
    this list can fail at all. Since v0.96.0 it also guards the argv pre-check that stops a short or
    mistyped mode with exit 2 instead of opening the GUI (§6dj), running this exe as a child to prove
    it.
  - Grid:  — what the grid draws as a link against what it treats as clickable.
  - Editor surface: `gutterseamtest` — the line-number gutter, tested where the draw and the
    hit-test meet rather than at the width formula. `gutterdrawtest` — the gutter as *drawn*:
    render_frame offscreen, compared pixel for pixel against brute-force line numbers.
  - Grid: `gridlinktest` — what the grid *draws* as a link against what it treats as *clickable*,
    plus whether those links resolve. Written for the still-open "links do not open in table view"
    report; green, which is what eliminated the geometry hypothesis (see `reported-bugs.md`).
  - Rendering / platform: `dpitest`, `atlastest`, `atlasgrowtest`, `devicelosttest`,
    `celltest`, `blurtest`, `followwindowstest` (Follow Windows: the system flip, an explicit choice held, the DWM frame attribute read back; §6ef), `chromeseamtest` (every chrome glyph actually submitted, against the box the layout clicks, 640/1280 px at 100/125/150/200 %, hostile tab names; §6eg), `chromefieldtest` (find / replace / palette fields: carets, clicks, drag against the drawn glyphs; §6eg), `lineicontest` (the 22 line icons: atlas entries, whole-pixel quads, ≤ 8 KB; `NEWTPAD_ICON_SHEET=<bmp>` writes the picture; §6eg), `drawcount <file> [--find q] [--menu] [--palette]` (also the chrome width cache and atlas use per face, §6eg), `drivetest [--visible]` (the live driver's input
    filter, virtual modifiers, no-activate window, session guard and side-channel stubs; the pipe,
    screenshots, clock and stall drop are `python tools\drive\selftest.py [--visible]`; its `t4`
    group is `tools\drive\seamtest.py`, every `layout` widget clicked at three sizes, and its `mcp`
    group is `tools\drive\mcp_smoke.py`). **Both are hidden by default** — nothing appears on
    screen; `--visible` adds the checks that need a shown window, which sits at 2560,32 and is never
    activated. See §6dg and §6dk.
  - Logging / crash: `logtest`, `crashtest <null|panic|assert|oob>` (triggers a real fault; set
    `NEWTPAD_SESSION_DIR` first — writes .dmp/.txt to its crashes dir, then exits with the fault)
  - Title-bar row (§6eh): `captionseamtest` (every pixel column of the row: drawn as a control
    against `WM_NCHITTEST`, 4 scales × 2 menu modes × 4 tab counts × 13 widths, ~1 s),
    `narrowtest` (the give-way order from 1600 to 360 px, and the 360 × 240 floor).
  - UI surfaces: `menutest`, `menuseam`, `palettetest`, `settingstest`, `fonttest`, `historytest`,
    `linktest`, `tabreordertest`
  - Document / editing: `vnavtest`, `wraptest`, `wraplongtest`, `colperftest <mb>`,
    `scrollperftest <mb>`, `hscrolltest`, `csvtest`, `tablecellstest`, `tablereadonlytest`,
    `tablegridtest`,
    `mdtest`, `mdviewtest`, `splittest`, `replacetest`, `findtest`, `regextest <mb>`, `metricstest`,
    `quadsdftest`, `scrollgrabtest`, `tabseamtest` (on `title_bar`, §6eh), `lineidxtest [file]`, `selalltest`,
    `tablesorttest`, `csvedittest`, `mdjointest`, `mdfencetest`, `mdperftest`, `mdtabletest`, `blocktest`,
    `statusbartest`, `reflowtest`, `mdhittest`, `pressroutetest`, `stalefocustest`, `mdseldragtest`,
    `teartest`, `surfacetest`, `jsontest`, `linecmdtest`, `wordhitest`, `reopentest` (§6ed)
    `teartest`, `surfacetest`, `jsontest`
  - Since §6ee (all one-argument, need `NEWTPAD_SESSION_DIR`): `statuslinetest` (the `Ln` cell,
    Go To Line and the gutter on a 200 MB fixture it makes and deletes, ~3 s), `findalltest` (Find
    in All Tabs, with a 20 MB file under `%TEMP%` it deletes, and the chip's drawn == clickable
    seam, ~2 s), `pastemdtest` (Markdown on paste, virtual clipboard). The Markdown corpus is
    `odin test src\base` (`MD_CASES` in `sniff_test.odin`).
  - Menus and submenus (§6ei): `submenutest` (the 120 ms rest, the diagonal triangle, the keys, flip, the hamburger root, and the whole chain drawn == laid out == clickable at four scales); `menutest` also walks every command for reach.
  - The footer (§6ej): `statusbartest` now tests the Hearth footer — no rest cell moves on reveal
    (every width 1600→360 at four scales), the unusual rule, the seam, every flyout anchored on its
    own cell down to 360 × 240, flyout picks, F6 / arrows / Enter / Esc, and where each old status
    fact lives (~2 s; needs `NEWTPAD_SESSION_DIR`, the tab-size pick saves settings).
  - Context menus (§6dp): `ctxmenuseamtest` (one `menu_layout`, drawn == laid out == clickable over
    6 surfaces × 3 windows × 4 scales × 11 anchors, the flip-left, the lane; and `doc_caret_point`
    against `doc_draw`'s caret), `ctxmenutargettest` (target by gen and `offset_epoch`; tab switch and
    a handed-over file close the menu; a pick re-imposes the captured selection),
    `ctxmenusurfacetest` (every editor and gutter row from a real right press). All one-argument;
    the last two need `NEWTPAD_SESSION_DIR` and use the driver's virtual clipboard.
  - Filter view (§6dl): `filterseamtest` (drawn vs clickable vs gutter, wrap on and off, offscreen
    device, and the banner band and one focus ring off a real `render_frame`), `filterseldragtest`
    (the multi-frame drag, the 8th latch, releases on frames the list does not own), `filterkeytest`
    (keys vs the editor, read-only rule, wrap scrolling, the status bar, and every `Command_Id` against
    the hidden caret — needs `NEWTPAD_SESSION_DIR`), `filtercopytest`, `filterreturntest`;
    context lines (§6dx): `filterctxtest` (the source guard, the row model against an oracle,
    drawn == clickable with gaps, copy, keys, the toggle's anchor, the muted draw off real pixels),
    `filterctxgrowtest` (append, merge, pop-and-re-append, held re-run, reload), and `filterctxperf`
    (printed, not gated)
  - Field wrap (§6dy): `fieldseamtest`, `fieldnavtest`, `fieldsourcetest`, `fieldcolourtest`,
    `fieldfiltertest` (with a source guard over its main/menu/drive/block hunks), `fieldmemtest`
    and `fieldperftest` (gated, debug ×12; makes a 100 MB single line in memory). All
    one-argument; `fieldsourcetest`, `fieldmemtest` and `fieldperftest` need `NEWTPAD_SESSION_DIR`
    (they write user `.lang` files and settings). `tailfollowtest` covers field wrap too.
  - File type (§6dm): `filetypeseamtest` — every consumer of a document's type agrees with it across
    (name × content × constructor × source), the sniff corpus, the resolve events, and a source guard
    that nothing outside `filetype.odin` reads an extension; `typememtest` — the remembered-choice
    store. Both one-argument and need `NEWTPAD_SESSION_DIR`.
  - Language definitions (§6dq): `langtest` — every built-in `.lang` loads clean, and its
    `[[sample]]` golden spans, extensions, file names, fences and picker row all hold. It also
    covers the user folder under `NEWTPAD_SESSION_DIR`: a claim over `.log`, a broken file named
    by file:line with its last good version kept, replacement by id, the 32-file cap, unknown
    `lang:` keys kept, a reload that restarts the lex index and rebuilds markdown fences, and
    docs/languages.md's two worked examples. `langfuzztest` — 10,000 generated definitions × 20
    lines (no bad token, no budget overrun, state independent of `out` and of the budget, ~2.5 s).
    `langperftest` — a Python frame (gate 200 µs) and an adversarial rule held to
    `LANG_ROW_STEPS` (a 60-row frame within 1000 µs). All three are one-argument and need
    `NEWTPAD_SESSION_DIR`. Engine-level goldens and the hand-lexer goldens are in
    `odin test src\base` (`lang_test.odin` and `lang_handlex_test.odin`).
  - Files / session: `savepathtest <dir>`, `savestreamtest`, `savefailtest <dir>`, `resavetest [file]`,
    `diskstamptest`, `sessiontest`, `sessionlosstest <file> [old]`, `watchtest [dir]`,
    `bookmarktest`, `mruclosetest`, `tailfollowtest`, `diskmergetest` (external changes by a
    second process through the merge: 06-01/06-03/06-06/06-09, §6dj), `srctest` (the block-read
    file source, which every large document has used since §6ea: its cache, no handle while idle, identity on every
    open, hard/Frozen, holds, a worker beside the main thread; spawns `fsmutate`; ~7 s, §6dn;
    since §6do also reopen by ID, sliced holds with a second process's rename-over landing during a
    job, transient refusals, stride hashes and the pin at the source; ~25 s), `pintest` (the pin
    through real documents under the test switch while a second process changes the original;
    needs `NEWTPAD_SESSION_DIR`, the spool lives under it; ~4 s, §6do), `extmutatetest` (every
    `fsmutate` operation against a 17 MB tab at the real threshold, clean / dirty-pinned /
    dirty-unpinned, plus a growth before the stride hashes are ready; needs `NEWTPAD_SESSION_DIR`;
    ~30 s, §6ea), `srcidletest` (a second process's rename-over lands while a tab is open and
    idle, and during the index's hash pass; ~1 s, §6ea). `savestreamtest` also
    fault-injects the save commit's retry (§6do).
  - **Exit codes are now load-bearing (2026-08-02, §6bv).** Every mode that reports a verdict ends at
    `mode_done` / `mode_done_flag`, which prints the summary and exits 1 on any failure, so
    `newtpad <mode>; echo $LASTEXITCODE` is a real check. **Run `modeguardtest` in every sweep** — it
    reads `src/program/test_modes.odin` and fails if a mode returns without routing through the
    shared exit, if a name handed to `mode_done` matches no dispatch arm, or if an exemption has gone
    stale. It needs the repo root as the working directory, or a path argument.
  - **Grepping `FAIL` is still correct and still worth doing**, because the three exempt modes report
    nothing to an exit code: `menuseam` and `drawcount` are falsifiers and `jsonperf` is a
    measurement. **`WARN` is the other string to grep** — it marks the wall-clock gates that are
    deliberately outside the exit code (`colperftest`, `scrollperftest`, `regextest`), because a
    bare ms threshold on a debug build reddens on machine load and a sweep that cries wolf is one
    people stop reading. `mdperftest` and `rulestest` keep their gates in the exit code: both carry
    a *measured* debug multiplier rather than a bare number, and both exist to be that gate.
  - File-argument modes: `<file> count|keytest|findtest|filtertest|repltest|edittest|seltest|savetest`
  - **Four of those eight need a THIRD argument** — their `case` arms carry `&& len(os.args) > 3`
    (`> 4` for `repltest`). A short invocation used to miss the arm, hit `case:` and fall through to
    the real window, where it hung until something killed it; a debug exe from v0.96.0 on prints the
    usage line and exits 2 instead (§6dj). An older exe still opens the window.
    `findtest <file> <query> [rx]`, `filtertest <file> <query>`, `repltest <file> <query> <repl>`,
    `savetest <file> <outpath>`. Cost three separate timeouts in one sweep on 2026-08-05 — the trap
    development-loop.md §6 already names, from a list that named the modes and not their arity.
    `count`, `edittest`, `seltest` and `keytest` take the path alone.
  - `jsonperf <file.json>` is a **measurement**, not a test: it prints input/output size, format
    time and peak bytes for one file and always exits 0. It exists because `JSON_FORMAT_MAX` was
    first picked by reasoning and the reasoning was wrong (§6bl). Re-measure with it before moving
    that constant.
  - **Big-file baseline (block-read spec §7, T0, 2026-12-09).** `mkfixture <path> <MB> [log|oneline]
    [--force]` writes a deterministic fixture (refuses outside `%TEMP%` without `--force`, and
    refuses to overwrite anything that is not its own earlier output of the same kind; exits
    non-zero on a refusal). `bigfileperf <file> <out.txt> [--cold] [--purgeprobe]` is a
    **measurement** (always exits 0, exempt in `modeguardtest`): the spec's metrics table as
    `name<TAB>value<TAB>unit` lines on stdout and in `<out.txt>`, so it works from a
    `build.bat release tests` exe too. `--cold` purges the file's cache pages before the open
    (`FILE_FLAG_NO_BUFFERING` open+close, which T0 measured as working on NTFS and ReFS);
    `--purgeprobe` re-measures that claim. Both are bare-safe: no arguments prints usage.
  - **Lock matrix (block-read spec §8, T1, 2026-12-09).** `lockprobe [dir]` is a **measurement**
    (exits 0, exempt): for each holder {none, `file_open_readonly`'s mapping, a plain
    share-all handle, a share-0 control, a `File_Source` left idle past its idle close, a
    `File_Source` held by a job (§6dn)} it spawns this exe's `fsmutate` per operation through
    `plat.process_run_wait` and prints the exit-code matrix, then harness self-checks that print
    `FAIL` when the harness itself is broken (control row must refuse everything, the mapping must
    be real, the idle source must hold no handle and the held one must, a hung child must be
    killed). Dir defaults under `%TEMP%`; ~18 s.
    `fsmutate <op> <path> [arg]` is the **helper** it spawns: one raw-Win32 operation, exit 0 or
    the Win32 error, through `mode_done_code` (which `modeguardtest` accepts as the shared exit).
    Bare, it prints usage and the op list and exits 0. Two ops take a source file as `arg` and are
    deliberately NOT in `FSMUTATE_OPS` (lockprobe passes no arg): `move_from` (rename-over, new
    file ID) and `rewrite_from` (in place, same ID) — `diskmergetest`'s other editor (§6dj).
    A third, `move_loop <path> <n>`, renames a copy of the file over itself n times and exits with
    **how many failed** (a count, not a Win32 error) for `stamplockprobe [n]`, the **measurement**
    (exits 0, exempt) of how often the change poll fails another program's rename-over: old stat,
    a handle per stat, and the shipped `watch_poll`, 3000 renames each, ~10 s (§6dj's table).
    A fourth, `move_over_retry <path> <ms>`, is `move_over` retried back to back for up to `ms`
    (exit = the last error) — `srctest`/`pintest`'s rename-over between two slices (§6do).
  - Two are **falsifiers**, not regression tests — they measure a claim rather than guard a
    behaviour: `menuseam` (does resolving scroll twice in one frame diverge? yes, in every case
    where the dropdown does not fit) and `drawcount` (what does a frame actually cost? 26 rows,
    38 `text_draw`, 4 `quads_draw`).
- **Odin** `dev-2026-07a` at `C:\Users\Wyatt\odin\dist`, on user PATH. **MSVC** from VS Community
  2026 (v18). **Windows SDK** `10.0.28000.0` (had to be added via the VS Installer — VS shipped
  without the C++ desktop SDK; Odin needs the import libs, else "Windows SDK not found").
- `src/{base,platform,renderer,ui,program}` — one Odin package per dir (Odin compiles a package
  at once → free "unity build"). `program` is `package main`. `renderer` and `ui` are still stubs.
- **This environment cannot inject GUI keyboard or mouse input — now only partly true (§6dg, v0.93.0;
  §6dk, v0.100.0).** The live driver drives keyboard *and mouse* input into a real, hidden debug
  Newtpad through its real frame loop and screenshots the true frame, so keyboard and click claims
  can now be executed rather than inferred. **Tear-off** is still not drivable (T6 owed), real OS
  input is still not injected (the driver posts to its own window; it never moves the pointer), and
  a driven instance stubs the clipboard, dialogs, shell and network — so anything *through* those is
  still unverified end to end. Otherwise interactive behaviour is verified by headless modes plus
  screenshots, and every claim about what happens when you click something is an inference from
  source. A live pass by Wyatt is still worth it per feature. Two fixes
  currently rest on reasoning rather than an executed test: non-BMP input (`WM_CHAR` surrogate
  pairing) and the 4 GB `SetFilePointerEx` boundary.

## 8. Working agreements

- **Ask the 2-4 outcome-changing questions first; never rubber-stamp.** Surface locked-decision
  impacts explicitly.
- Distill Wyatt's source material into `research/`; keep the report the single source of truth.
- Flag verified vs judgment; run devil's-advocate on significant designs before recommending.
- **Git identity:** every commit/push/merge under Wyatt Guethlein's account only — no third-party
  attribution anywhere. History reads like a human engineer's: incremental logical commits, plain
  imperative messages.
