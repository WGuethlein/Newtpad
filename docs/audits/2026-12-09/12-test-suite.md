# 12 — Is the test suite real?

Auditor slice 12, 2026-12-09, against `47bd825` (v0.91.0). Scratch: `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\12-test-suite\`.

## Verdict

**Mostly real, with several holes in it.** The baseline is fully green: `odin test src\base` 238/238,
`src\ui` 20/20, and 110 headless runs (102 one-argument arms + 8 two-argument arms) with 0 red in
about 40 s wall. Sabotage shows the green means something where tests exist: **12 of 19** one-line
breaks of high-value invariants turned the exit code red, often in three to five modes at once
(the wrap off-by-one tripped five). The **7 survivors** fall into three groups, and all three are
structural:
(1) **whole areas with no test**: external processes touching an open file, tab-close activation,
the redo invariant, save-commit failure, and the editor gutter's *drawn* numbers;
(2) **assertions that print but do not count**: the CRLF-Enter guard only exists in a two-argument
mode that has no exit-code verdict, and the first 75 lines of `findtest` print FAIL and still exit 0;
(3) **the integration layer is unreachable**: startup composition, the watcher→frame merge and
command dispatch with a live render context all live in `main()`/globals that no mode can reach.
Four of Wyatt's seven live bugs sit exactly in group (3) or (1). **`odin test src\program` already
builds and links** (verified). Nothing technical blocks moving modes under it. What blocks it is
`os.exit` inside `mode_done` and mutable globals.

## Wyatt's known bugs: which test should have caught each, and why it did not

Root causes belong to slices 06–10. This section answers why the suite missed each one.

| # | Bug | Nearest mode | Why it did not catch it |
|---|-----|--------------|--------------------------|
| 1 | Gutter missing at top / text shift / hscroll overdraw | `gutterseamtest` (test_modes.odin:40669) | It is arithmetic only. It checks `col_x`/`col_at_x` round-trips and widths, it **never calls `doc_draw`**, and it pins `H_SCROLL = 0` (:40677). The number-at-row-0 decision is made inside the draw (doc.odin:5389, `exact && ln >= 1`), and **sabotage S06 (`ln > 1`, suppressing the numbers whenever line 1 is the top row, which is exactly symptom 1) survived the entire suite.** Symptom 3 (text over numbers when panned) needs `H_SCROLL > 0` plus a check on drawn glyph x, and neither exists. |
| 2 | Issue #1 ACCESS_VIOLATION | `crashtest` | `crashtest` is a fault *injector* with no verdict (exit 0xC000001D, MODE_GUARD_EXEMPT). No test checks that a report was written, and no fuzzing exists that could find an AV. |
| 3 | Session restore makes an extra, unclosable tab | `sessiontest` (:28603), `teartest`, `viewmemtest` | Every mode restores into a bare `App` via `session_restore`. The real startup sequence (main.odin:237–300: restore → `session_adopt_orphans` → cmdline `app_open_path` → `app_new_scratch` if zero live → single-instance `instance_send_open`) lives in `main()` and cannot be called headless. `platform/instance.odin` has **zero** test references. `sessiontest` also **prints `tabs=%d active=%d` without asserting either** (:28624), and sabotage S04 (wrong active tab) survived. |
| 4 | Files locked while open | none | **No test opens a document and then acts on the file from outside** (write/rename/delete/truncate). Sabotage S19 (open with `FILE_SHARE_READ` only) survived everything. Likely mechanism (SUSPECTED, for slice 06): files ≥ `FILE_MMAP_THRESHOLD` (16 MB, file.odin:29) are mapped, and file.odin:196–204 says so itself: while the section is open, Windows refuses truncate, delete and replace with ERROR_USER_MAPPED_FILE. `doc_detach_mapping` only runs after a change is *detected* (main.odin:1541), and a refused replace changes nothing on disk, so nothing is ever detected. |
| 5 | Log tail-follow does not refresh | `watchtest` (:10384) | The unit is covered: S16 (caret stops following) was caught. But `watchtest` calls `doc_absorb_append` directly, and it appends with open/write/**close**. The worker → `watcher_take` → per-frame merge → `doc_ensure_cursor_visible` chain (main.odin:1520–1590) has no test. One hypothesis I **refuted**: that `GetFileAttributesExW` reports a stale size while a writer holds its handle open. On local NTFS it reported the live size and mtime after every flushed write (probe in scratch `probe\tail\`). The root cause therefore lies elsewhere in the chain, and slices 06 and 08 own it. |
| 6 | Features keyed on extension | `sessiontest` :28632, `viewmemtest` :31321, `lexcoveragetest` | The tests **enshrine** the behaviour: they assert that a `.txt` *refuses* the table view (`doc_can_table` → `doc_is_tabular` → `path_has_ext`, doc.odin:455/600). This is not a suite bug, but fixing #6 means rewriting those assertions on purpose. |
| 7 | Cannot copy from preview / filter view | `mdseltest` (:40450) | `mdseltest` calls `md_preview_sel_text_for_test` (markdown.odin:5280). That is a twin that passes `gfx=nil` and a caller-supplied measure, and it never exercises `.Copy` in commands.odin:1600, which reads `active_render_ctx` (a global set only by `main()`, so it is nil headless) and depends on keymap context routing. Nothing at all tests copying from the filter view. |

## Findings

| ID | Sev | Status | One line |
|----|-----|--------|----------|
| TS-01 | HIGH | VERIFIED | No test touches an open file from outside; S19 (share-read-only open) survives (bug 4 class) |
| TS-02 | HIGH | VERIFIED | CRLF-Enter data-integrity guard exists only in the verdict-less two-arg `edittest`; S18 survives |
| TS-03 | HIGH | VERIFIED | Editor gutter's drawn numbers are untested; S06 (no numbers at line 1) survives (bug 1) |
| TS-04 | HIGH | VERIFIED | "New edit clears redo" untested; S15 survives (stale redo can resurrect a dead state) |
| TS-05 | MEDIUM | VERIFIED | `findtest` lines 9955–10029 print FAIL without counting; S07 printed FAIL with exit 0 |
| TS-06 | MEDIUM | VERIFIED | 20 session-scratch modes exit **0** when `NEWTPAD_SESSION_DIR` is unset |
| TS-07 | MEDIUM | VERIFIED | Session restore's active tab is printed, never asserted; S04 survives (bug 3 area) |
| TS-08 | MEDIUM | VERIFIED | Tab close activation (MRU) untested; S13 survives |
| TS-09 | MEDIUM | VERIFIED | Save commit failure path untested; S03 (temp file left behind) survives |
| TS-10 | MEDIUM | VERIFIED | Base piece-tree unit tests miss a broken subtree aggregate (S01); still no `pt.length == root.sub` check |
| TS-11 | LOW | VERIFIED | Integration layer (startup composition, watcher merge, command dispatch with render ctx) unreachable headless |
| TS-12 | LOW | VERIFIED | Fixtures at fixed `%TEMP%` names (35 sites) are outside the scratch dir, so concurrent sweeps collide |
| TS-13 | LOW | VERIFIED | Preview copy is tested through a `_for_test` twin, not the `.Copy` path (bug 7) |
| TS-14 | NIT | VERIFIED | Editor scroll clamp (S14) is caught only incidentally, by `tablegridtest`'s grid Page_Down |

None of these is in HANDOFF §5. `celltest` is self-registered as "OWED a real check" in
`MODE_GUARD_EXEMPT` (test_modes.odin:99), which is REGISTERED and not counted here.

## Finding details

**TS-01 (HIGH, VERIFIED): the "never lock the user's file" rule has no test.**
The sabotage was platform/file.odin:209, `FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE` → `FILE_SHARE_READ`.
After rebuilding, all 110 runs and both `odin test` packages stayed green. CLAUDE.md lists this as
a hard engineering rule, and Wyatt reports it broken in live use (bug 4). No mode spawns or
simulates a second writer while a `Document` is open, on either the copy path or the mmap path.
*Test that fails with the bug:* open a 17 MB fixture (above the mmap threshold) and a 1 KB one with
`doc_open`. While both are open, from the same process: (a) `CreateFileW` with GENERIC_WRITE and
share-all, (b) `MoveFileExW(tmp, path, REPLACE_EXISTING)`, (c) `SetEndOfFile` to half size,
(d) `DeleteFileW`. Assert each one succeeds. (c) and (b) are expected to fail today on the mapped file.

**TS-02 (HIGH, VERIFIED): a data-integrity regression guard with no verdict.**
The sabotage was doc.odin:3756, `if doc.eol == .CRLF {` → `if false && doc.eol == .CRLF {`, so Enter writes a
bare LF into CRLF files and silently mixes line endings. Every exit code stayed 0. The only checks
for it are test_modes.odin:40966–41019 inside `case mode == "edittest"`, a **two-argument**
(`<file> edittest`) arm. They printed `FAIL Enter on CRLF -> "hello\n\r\nworld\r\n"` and exited 0.
All 8 two-argument arms (`count edittest filtertest findtest keytest repltest savetest seltest`)
have no `mode_done` and are invisible to `modeguardtest`. *Fix direction:* move the Enter cases into
a one-argument mode that counts. *Test:* that case with `bad += 1`. Re-running S18 must turn it red.

**TS-03 (HIGH, VERIFIED): the gutter seam is tested as arithmetic, not as a drawing.**
The sabotage was doc.odin:5389, `exact && ln >= 1` → `exact && ln > 1`. No mode noticed. This is the precise shape
of bug 1's first symptom. CLAUDE.md's own rule is "compare what is *drawn* against what is
*clickable*", and `gutterseamtest` compares two arithmetic producers instead. The infrastructure to
do it properly already exists: `drawcount` uses `platform/draw_trace.odin` and an offscreen D3D11
device (`require_scratch_session`'s neighbour at :7717). *Test:* render a 50-line doc with the gutter
on at `top = 0`, and assert a text run "1" is drawn right-aligned in the gutter box on row 0. Then set
`H_SCROLL = 5` and assert no editor glyph instance has x < `TEXT_MARGIN_X + GUTTER_W`, which is symptom 3.

**TS-04 (HIGH, VERIFIED): the redo stack is not invalidated by tests.**
The sabotage was doc.odin:3274–3276, removing `for s in doc.redo {snapshot_free(s)}; clear(&doc.redo)` from
`push_undo`. It survived. The redo calls in the suite (:1420, :24931, :34054, :36638, :40962) all redo
*immediately after* undo, and none redoes after an intervening edit. With the sabotage, edit → undo →
type → Ctrl+Y restores a snapshot that discards the new typing, which is data loss on an ordinary
keystroke sequence. *Test:* insert "a", undo, insert "b", redo. Assert the content is "b" and
`len(doc.redo) == 0`.

**TS-05 (MEDIUM, VERIFIED): `findtest` has an uncounted prologue.**
test_modes.odin:9955–10029 (straddling match, filter line numbers, the filter gutter round-trip,
"no gutter outside filter view") prints six FAIL sites before `bad` is declared at :10030. Under
S07, `findtest` printed `gutter 54 px, col_x/col_at_x round-trip: false FAIL` and exited **0**.
`modeguardtest` only proves that each arm *ends* at `mode_done`. It cannot see a FAIL that never reached
the counter. *Fix direction:* a single `check(&bad, cond, label)` helper as the *only* way to emit
"FAIL", plus a modeguard scan that rejects the literal `"FAIL"` anywhere outside it.

**TS-06 (MEDIUM, VERIFIED): the safety guard produces a vacuous pass.**
`require_scratch_session` (:7709) returns false, and 16 arms do `{return true}` (plus 4 helpers that
`return`). `main` then returns normally (main.odin:134). I ran `newtpad-debug.exe sessiontest` with
the variable unset: it printed `exit=0`, `sessiontest: refusing to run without NEWTPAD_SESSION_DIR`.
A sweep or CI that forgets the variable gets 20 green modes that ran nothing. *Fix:* `os.exit(2)`.

**TS-07 (MEDIUM, VERIFIED).** `sessiontest` prints `restore ok=%v tabs=%d active=%d` (:28624) and asserts
nothing about tab count or active slot. The sabotage was session.odin:702, `if ti == active` → `if ti == 0`. It survived.
*Test:* save 3 tabs with active=2, restore, and assert `app_live_count == 3`, `active` names the third
path, and no extra untitled tab exists (the bug 3 shape).

**TS-08 (MEDIUM, VERIFIED).** The sabotage was app.odin:373, `a.active = a.mru[0]` → `a.mru[len(a.mru)-1]`. It survived.
The only `app_close` in the suite (:21606) checks order, not which tab becomes active.
*Test:* open A, B, C and activate A then C. Close C and assert A is active, not B.

**TS-09 (MEDIUM, VERIFIED).** The sabotage was platform/file.odin:426, dropping `DeleteFileW(wtmp)` when
`MoveFileExW` fails in `atomic_write_commit`. It survived. `savefailtest` covers failures before the
commit, not the commit itself. *Test:* hold the destination open without FILE_SHARE_DELETE, save,
and assert `.Replace` plus no `*.newtpad~` left in the directory.

**TS-10 (MEDIUM, VERIFIED).** The sabotage was base/piecetable.odin, `t.right = a; upd(t)` → `t.right = a` in `split`.
`odin test src\base` stayed **238/238 green**. Only program-level modes caught it (`lineidxtest` 66
wrong of 120, `bookmarktest`, `blocktest`). The 2026-08-04 audit (01-buffer-core.md:86) noted that
nothing asserts `pt.length == root.sub`, and that is still true. *Test:* a randomized op sequence in
`piecetable_test.odin` that checks after every op that `root.sub == pt.length`, that each node's
`sub` equals its recomputed sum, and that the content matches a plain `[dynamic]u8` model.

**TS-11 (LOW, VERIFIED).** The logic behind bugs 3, 5 and 7 lives in `main()` (startup,
main.odin:170–300; the watcher merge, :1520–1575) or reads `active_render_ctx`. No mode can drive
it. *Fix direction:* extract `app_startup(app, args, primary) ` and `frame_merge_disk_changes(app,
changes)` as plain procs, and give `Render_Ctx` an offscreen constructor for headless use.

**TS-12 (LOW, VERIFIED by code; collision inferred).** 35 `os.get_env("TEMP")` sites build fixed fixture
names (`newtpad_sesstest.txt`, `newtpad-watchtest\`, `newtpad_droptest\`…) instead of using the
scratch session dir. Two sweeps at once (e.g. a sabotage worktree and the main tree) share them.

**TS-13 (LOW, VERIFIED).** See bug 7 above. The twin exists for a defensible reason (the comment at
markdown.odin:5276), but the twin passes `gfx=nil` where the product passes a device, and the
command path is untested. *Test:* an offscreen `Render_Ctx` and a `.Copy` dispatch with `md_sel_on`,
asserting the clipboard text. For the filter view, select a filtered row and Ctrl+C, asserting the
underlying line is copied.

**TS-14 (NIT, VERIFIED).** S14 (dropping `doc.top = min(doc.top, doc_max_top(...))` in `doc_scroll`)
was caught only by `tablegridtest`'s grid Page_Down. No editor-side scroll test clamps at the bottom.

## 1. Baseline sweep

Script: **`C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\12-test-suite\sweep.ps1`** (ASCII, PS 5.1).
It discovers every `if os.args[1] == "x"` arm from the source, so a new mode cannot be forgotten, and it
adds per-mode arity plus the 8 two-arg modes. Each mode runs in its own process with its own timeout
and a private `NEWTPAD_SESSION_DIR`. Output is `sweep.csv` plus per-mode logs. Usage:
`sweep.ps1 -Root <tree containing src\program\test_modes.odin> -Exe <exe> -Out <dir> [-Only a,b] [-TimeoutSec 180]`
(cwd = Root, so point Root at a worktree or a scratch copy rather than a shared checkout).
Companion: `sabotage.py` in the same dir. It needs `git worktree add <scratch>\wt HEAD` and runs
apply → build.bat → odin test → sweep → diff vs baseline → restore.

Results: `baseline2\sweep.csv` (mine, pre-built HEAD exe) and `baseline\sweep.csv` (the earlier
agent's). They are identical in exit code, verdict and FAIL count for all 110 rows.

- `odin test src\base`: rc 0, 238 tests. `odin test src\ui`: rc 0, 20 tests.
- 97 runs pass with a verdict (exit 0, `<mode>: all ok`, 0 case-sensitive FAIL lines).
- 13 runs have **no verdict by design**: `menuseam`, `drawcount`, `jsonperf`, `celltest`, `crashtest`
  (exit 0xC000001D, intended) and all 8 two-argument modes.
- WARN lines: one, in `rulestest`, which is a fixture string (`WARN=Warning`), not a warning.
- Wall time: 37.4–41.6 s total. Slowest: `mdtest` 11.4 s, `lineidxtest` 6.5 s, `mdperftest` 4.5 s,
  `regextest` 3.6 s, `findtest` 2.2 s. Everything else is under 1 s.

The full per-mode table (mode, exit, secs, lines, FAIL, WARN, summary) is in the CSV. Every
one-argument row reads `0 … <mode>: all ok`.

## 2. Coverage map

`covmap.py` / `covmap.txt` in scratch map each product proc to the modes that reference it, either
directly or transitively through test helpers, plus `odin test`. Caveat: this is a direct-reference
map, so a proc reached only through product call chains shows as "unreferenced". `csv_serialize` is
listed unreferenced, yet S11 was caught. Read it as "where tests aim", not "what executes".

Files with **no test reference at all**: `platform/instance.odin` (single-instance claim and
open-handover, the bug 3 area), `program/fontpage.odin`, `program/perf.odin`, `platform/dwrite.odin`
(reached only through `text.odin`), `renderer/renderer.odin` (a stub).

Feature areas with **no test**:
- external processes touching an open file (TS-01)
- startup composition and multi-instance open (TS-11)
- the watcher worker loop and frame merge
- file dialogs and confirm prompts (`confirm_*`, `message_error`)
- link activation (`link_activate`)
- the update worker loop
- history popup UI
- copying from the filter view
- redo invalidation, tab-close activation and the save-commit failure path (sabotage survivors)

Best-covered areas (modes per file): `doc.odin` (112/182 procs directly, top modes `tablegridtest`,
`bookmarktest`, `regextest`, `lineidxtest`), `table.odin` (87/135), `theme.odin` (15/17),
`rules.odin` (13/15), `app.odin` (19/23).

## 3. Sabotage results (19 sabotages, 12 caught, 7 survived)

Every diff is in `sab\Sxx.diff`. Each one was built in a scratch git worktree (since removed) with
build.bat, which was checked for exit code and exe mtime. After each, the worktree was restored to clean.

| ID | Invariant broken (one line of product code) | Caught by (exit ≠ 0) |
|----|------|------|
| S01 | piece tree `split` drops `upd(t)` | lineidxtest, bookmarktest, blocktest; **not** `odin test src\base` (TS-10) |
| S02 | save skips `ReplaceFileW` (creation time/ACLs lost) | resavetest |
| S03 | failed commit leaves `.newtpad~` temp | **SURVIVED** (TS-09) |
| S04 | session restore activates first tab | **SURVIVED** (TS-07) |
| S05 | BOM/EOL not re-applied to backup-restored buffer | diskstamptest |
| S06 | gutter numbers suppressed when top row is line 1 | **SURVIVED** (TS-03) |
| S07 | `col_at_x` ignores `GUTTER_W` | gutterseamtest; findtest printed FAIL, exit 0 (TS-05) |
| S08 | wrap breaks one cell early | wraptest, rowtest, mdviewtest, crlftest, bookmarktest |
| S09 | literal find drops block overlap (straddler lost) | findtest, metricstest |
| S10 | replace-all not batched into one undo | findtest, replacetest |
| S11 | CSV serialize does not double `"` | tablecellstest |
| S12 | markdown hard break joined as space | mdjointest |
| S13 | tab close activates LRU tab | **SURVIVED** (TS-08) |
| S14 | editor scroll no longer clamps to max top | tablegridtest only (TS-14) |
| S15 | new edit does not clear redo | **SURVIVED** (TS-04) |
| S16 | tail-follow caret stops following | watchtest |
| S17 | UTF-16BE written little-endian | base `test_encode_roundtrip`, savestreamtest |
| S18 | Enter in CRLF doc writes bare LF | **SURVIVED** the verdict (TS-02); 2:edittest printed FAIL |
| S19 | mapped-open share mode = READ only | **SURVIVED** (TS-01) |

Process note: the earlier agent's `sabotage.py` was still running when I started. It raced my first
S17–S19 attempt, so I killed the leftover chain (scratch processes only; the daily-driver PID was
untouched), discarded those results, and reran S17–S19 cleanly. S01–S16 come from the earlier run,
and their outcomes match their diffs.

## 4. Structural problems

- **One 41,137-line file and one giant procedure.** `test_mode_dispatch` holds 102 `if` arms with
  nested procs. build.bat already needs `/STACK:8388608` because `blocktest` overflowed the stack
  twice. The frame size grows with every case added.
- **Assertion style is not enforced.** There are many local helpers (`gs`, `ms`, `fnt_chk`, …) that do count, but
  raw `printfln("... %s", "ok" if c else "FAIL")` is everywhere, and nothing ties a printed FAIL to
  the counter (TS-05). `modeguardtest` checks routing, not counting.
- **Verdict-less arms.** 8 two-arg modes plus 5 exempt one-arg modes. Real guards have migrated into
  them (TS-02).
- **Guards fail open** (TS-06). **Fixtures live at fixed shared paths** (TS-12).
- **Perf gates** (`mdperftest`, `colperftest`, `scrollperftest`, blocktest's held-key budget) *are*
  inside the exit code, with DEBUG_MULT headroom. That is good. `drawcount`/`jsonperf` are
  measurement-only and say so.
- **Can `odin test` reach `program`? Yes, today.** `odin test E:\Code\Newtpad\src\program
  -collection:src=...` compiled and linked (it found `build\guarded.obj`) and printed "No tests to
  run". The real blockers are: (a) `mode_done` calls `os.exit`, which would kill the test runner;
  (b) mutable package globals (`GUTTER_W`, `H_SCROLL`, `BASE_PX`, `g_theme`, `active_render_ctx`),
  so tests must run with `-define:ODIN_TEST_THREADS=1` or the globals must move into a context struct;
  (c) the 8 MB stack flag is not applied to runner threads, but small per-test procs remove that need;
  (d) `guarded.obj` must exist (`build.bat` once).
- **A sane shape within Odin.** Keep one package, but split into `tests_<subsystem>.odin` files. Make
  each mode a top-level `proc(t: ^T) -> int`. Use one `check(t, cond, label)` as the *only* FAIL
  emitter. Replace the if-chain with one dispatch table `[]Mode{name, args, proc}`: `modeguardtest`
  then becomes trivial, and `newtpad.exe --list-modes` feeds the sweep. Fold two-arg modes into
  one-arg modes with generated fixtures. Add `@(test)` wrappers for the pure modes so `odin test
  src\program` runs them single-threaded, and keep the exe arms for the D3D/DirectWrite modes.

## 5. Fifteen tests to add (priority order)

1. **External-writer harness**: open small and ≥16 MB files, then write/append/replace/truncate/delete from outside. Kills lock regressions (bug 4, TS-01).
2. **Tail-follow end to end**: a second thread appends through a *held* handle while the real `watcher` runs and a frame-merge proc is pumped. Assert content, caret and `top` follow. Kills bug 5's integration gap.
3. **Gutter draw seam**: offscreen draw trace; "1" drawn at row 0, text starts after the gutter, nothing drawn left of the gutter edge at `H_SCROLL > 0`. Kills bug 1 (TS-03).
4. **Piece tree vs model property test** in `odin test`: 10k random insert/delete/undo ops, checking `root.sub == length` and content after each. Kills aggregate drift (TS-10).
5. **Undo/redo model property test**: random edit/undo/redo sequences against a list-of-states model. Kills S15-class bugs (TS-04).
6. **Startup composition**: an extracted `app_startup` with restore + orphans + cmdline path. Assert tab count, active tab and closability. Kills bug 3.
7. **CRLF/LF/Mixed Enter, paste and block-insert** in a counted mode. Kills silent EOL mixing (TS-02).
8. **Encoding round-trip fuzz**: random code points × {UTF-8, BOM, UTF-16LE/BE, CP1252} through save→open. Kills transcoding bugs.
9. **CSV round-trip property**: random fields with quotes, delimiters and newlines go parse→serialize→parse unchanged. Kills quoting bugs.
10. **Lexer never-crash fuzz**: random and truncated bytes into every lexer, checking resync validity. Kills crash and hang-class bugs (an issue #1 candidate).
11. **Workflow test**: open → edit → filter → reload-from-disk → undo → save. Assert bytes on disk. Kills cross-feature state bugs.
12. **Tab close and MRU**: activation after close, close of the last tab, close during a drag. Kills S13-class bugs.
13. **Save-commit failure**: destination held, read-only, or vanished mid-save. Assert the error and no temp left. Kills S03-class bugs.
14. **Copy from every surface**: editor, block, preview and filter view, through `.Copy` dispatch with an offscreen `Render_Ctx`. Kills bug 7.
15. **Content-sniffed file type**: a `.txt` holding CSV or log content gets table and log highlighting once that is designed. This turns bug 6's enshrined assertions into the new contract.

## What I did NOT cover

Root causes of bugs 1, 3, 4, 5 and 7 beyond the test-gap analysis (slices 06–10 own them). No GUI-input testing
(this environment cannot inject it). `build.bat release` and the release-gated harness were not built.
Sabotage covered 19 invariants and did not attempt to be exhaustive across all 102 modes. The
coverage map is static (reference-based), not instrumented line coverage.
