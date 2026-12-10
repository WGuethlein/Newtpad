# 14 — Independent verification of the CRITICAL and HIGH findings (reports 04–13)

Verifier, 2026-12-09, against HEAD `47bd825` (v0.91.0). Read-only on the source tree. Every finding below was
re-derived from the cited code; where a cheap experiment existed it was run against **product code**, not a copy:

- **Probes** were `odin test` files dropped into a throwaway `git worktree` of HEAD
  (`%TEMP%\newtpad-audit\14-verify\wt`, removed at the end). They call the real `doc_open`, `doc_from_content`,
  `table_cell_at_index` → `table_field_at`, `table_edit_start/commit` → `doc_replace_range`, `doc_absorb_append`,
  `find_*`, `doc_reflow`, `css_format`, `xml_format`, `html_format` and `detect_encoding`. Copies are kept in
  `%TEMP%\newtpad-audit\14-verify\probes\`. Slice 07's probe file was re-run unchanged in the worktree after
  confirming its tree was byte-identical to HEAD except for the probe (`diff -rq`), so it exercises product code.
- **Ran-product-code** means the pre-built debug exe's headless modes, with `NEWTPAD_SESSION_DIR` set to
  `%TEMP%\newtpad-audit\14-verify\session` and a 20 s timeout per run.
- No build of the main checkout was run, and nothing under `%APPDATA%\Newtpad` or the running `newtpad.exe` was touched.

Skipped on instruction (fix branch in progress): 08-01, MD-01, MD-02, MD-03. Report 04 has no CRITICAL or HIGH.

## Summary table

| ID | Reported | Verdict | Evidence | One line |
|---|---|---|---|---|
| T-01 | CRITICAL | **CONFIRMED** | probe (real Document) | `5" pipe,steel,3`: click col 0 + click-away → line becomes `"5"" pipe"`, `steel,3` gone; col 1 refused |
| T-02 | HIGH | **CONFIRMED** | probe (real Document) | Untouched commit: `"b"`→`b`, `"b"x`→`b`, `a,"line1`→`a,line1`; identical bytes still push an undo step (revision 0→1) |
| T-03 | CRITICAL | **CONFIRMED-BUT-LOWER (HIGH)** | probe (real Document) | Offsets go stale exactly as claimed, but the draw and the editor read the same stale `offs`, so writes land on the row the grid *shows*; the damage is a corrupted view (fragment rows, last row hidden) that invites a wrong edit, not a silent write elsewhere |
| 06-01 | HIGH | **CONFIRMED** (arguably CRITICAL) | probe | `alpha\ngamma\n` rewritten to `alpha\nbeta\ngamma\n` → absorb=true, buffer `alpha\ngamma\namma\n`, not marked modified |
| 07-04 | CRITICAL | **CONFIRMED** | probe | `reflow.odin(226:12) Invalid slice length for make: -1` → Illegal_Instruction; LF control case fine |
| 05-01 | HIGH | **CONFIRMED** → **FIXED** `c7b5780` (fix/audit-highs) | probe | `li:not(:last-child)` → `li:not(: last-child)`; `img:first-child` inside `:has()` likewise |
| 05-02 | HIGH | **CONFIRMED** | probe + trace | Indented Sass → `a color: red &: hover color: blue`, reported as `[FORMATTED]` (undoable) |
| 05-03 | HIGH | **CONFIRMED** → **FIXED** `614c39a` (fix/audit-highs) | probe | DOCTYPE subset loses `]>`; `<?php echo "a>b"; ?>` → `<?php echo "a>` |
| 05-04 | HIGH | **CONFIRMED** → **FIXED** `75fa971` (fix/audit-highs) | probe + trace | `0xE9` at byte 4500 → `.UTF8`; at byte 100 → `.CP1252`. No other validation pass exists |
| CRASH-01 | CRITICAL | **CONFIRMED** (UAF); link to issue #1 **UNDETERMINED** | code-trace | No `doc` re-read between `tabs_hit_test` (713) / `tab_detach` (724) and `:1583`; `doc.kind` read at `:733` and wheel `doc_scroll` writes `doc.top` |
| 09-01 | HIGH | **CONFIRMED** → **FIXED** `ba783d4` (fix/audit-highs) | ran-product-code | `^ERROR` → 1 match (want 2), `ERROR$` → 0 (want 1), `ERROR.*` → 1 match ending at 31 |
| 09-02 | HIGH | **CONFIRMED** | probe | Caret at EOF, find open, absorb an append → cursor 5 / anchor 0 (first match selected) |
| 09-03 | HIGH | **CONFIRMED** | probe | Filter, `filter_top`=80 (max), absorb an append → `filter_top`=0 |
| 08-05 | HIGH | **CONFIRMED** → **FIXED** `0b07d65` (fix/audit-highs) | code-trace | `instance_claim()` runs before `!detach`; mutex handle never closed; nothing else ever releases or re-claims |
| U-04 | HIGH | **CONFIRMED** | code-trace | Palette filters only by `command_in_palette`; `command_needs_menu_target` is consulted only by `keymap.odin:291`; `ctx_tab` is 0 at startup |
| MD-04 | HIGH | **CONFIRMED** (REGISTERED) | code-trace | `md_block_pos_at` uses `cx + g.x`; draw/highlight/links use `md_block_origin` = `cx + lay.indent` |
| 07-01 | HIGH | **CONFIRMED** | probe (real `doc_draw`, offscreen D3D11) | `line_no_at(0)=(0,true)` fails `ln >= 1`; gutter pixels at top=0: **0**; second line labelled "1" |
| 07-02 | HIGH | **CONFIRMED** | probe + trace | Cover strip is `TEXT_MARGIN_X` wide (`main.odin:2465`); gutter band 5558 vs 1403 lit px with H_SCROLL=4 |
| 07-03 | HIGH | **CONFIRMED** | probe | New doc: `ckpt_n=0`, every line refuses; 14 B + 310 KB paste refuses from byte 131 088 |
| 07-05 | HIGH | **CONFIRMED** | probe | CRLF paragraph reflowed → 3 CRLF + 4 bare LF; save does not normalise |
| 07-06 | HIGH | **CONFIRMED** | probe | `eff_next_row` drops `line_start`; 119/136 rows off-grid; 10/20 wheel notches off-grid; plain prose 3/10 Down misses |
| 06-02 | HIGH | **CONFIRMED** (narrowed) | probe | 17 MB file via `doc_open`: TRUNCATE_EXISTING fails **1224**; append, `MoveFileEx(REPLACE_EXISTING)` and `DeleteFile` **succeed** |
| 08-02 | HIGH | **CONFIRMED** | code-trace | `at_end := doc.cursor >= doc.pt.length` (`doc.odin:3491`) is the only follow rule; nothing view-based after the merge |
| 08-03 | HIGH | **CONFIRMED** | code-trace | `doc_reload_forced` clamps the old caret (`:3543`), `doc^ = fresh` zeroes find/filter |
| TS-01 | HIGH | **CONFIRMED** (evidence weaker than stated) | code-trace | No test acts on an open file from outside; but S19 was near a no-op sabotage (see notes) |
| TS-02 | HIGH | **CONFIRMED** → **FIXED** `ecdcaf5` (fix/audit-highs) | code-trace | CRLF-Enter checks at `test_modes.odin:40966-41019` only `printfln`, no `bad +=`, no `mode_done` |
| TS-03 | HIGH | **CONFIRMED** | code-trace + 07-01 probe | Zero `doc_draw(` calls in `test_modes.odin`; 07-01 is live while every mode is green |
| TS-04 | HIGH | **CONFIRMED-BUT-LOWER (MEDIUM)** | code-trace | Gap is real, but product code is correct today (`push_undo` clears redo, `doc.odin:3275-3276`); a missing regression guard, not a shipped defect |
| CRASH-02 | HIGH | **CONFIRMED-BUT-LOWER (MEDIUM)** → **FIXED** `4cc3875 (partial: PDB owed)` (fix/audit-highs) | code-trace | Release is `-o:speed` without `-debug` → no PDB; `.txt` has absolute addresses only. Not user-facing, and the `.dmp` carries the module list |

Counts: **26 CONFIRMED, 3 CONFIRMED-BUT-LOWER (T-03, TS-04, CRASH-02), 0 REFUTED, 0 UNDETERMINED** (one sub-claim,
CRASH-01 as the cause of issue #1, is UNDETERMINED).

## Fix status — `fix/audit-highs` (v0.114.0, 2026-12-10)

Each fix has a test that failed with the bug reintroduced; HANDOFF §6eb has root cause, test and what is owed.

| ID | Status | Commit |
|---|---|---|
| 09-01 | FIXED — regex `^`/`$` per line, not per 256 KB block (`regexlinetest`) | `ba783d4` |
| 05-01 | FIXED — CSS formatter refuses unless the output re-tokenizes to the input | `c7b5780` |
| 05-03 | FIXED — XML formatter: PI/DOCTYPE extents, stray text refused, event-stream backstop | `614c39a` |
| 05-04 | FIXED — encoding judged on 64 KB head + middle/tail samples (whole file ≤16 MB in memory) | `75fa971` |
| 08-05 | FIXED — `--detach` never claims the mutex; hand-off finds the window marked primary (`instancetest`) | `0b07d65` |
| 04-01 | FIXED — watcher frees its own temp arena every poll (`watchtest`) | `2131c10` |
| 04-05 | FIXED — `install.ps1 -SkipBuild` refuses a non-release exe (PE subsystem + size, `tools\exe_kind.ps1 -SelfTest`) | `02d7e58` |
| CRASH-02 | PARTIAL — `.txt` has module base, PE timestamp, per-frame RVAs; release PDB not built (owed, see §6eb) | `4cc3875` |
| CRASH-03..07 | FIXED — data address + registers; newest 160 breadcrumbs, tab lifecycle at info; no home folder or paths; dump kept private; hot-exit save tested (`crashreporttest`) | `4cc3875` |
| T-05 | FIXED — visible rows past the 500-row sample add columns (`tablegridtest`) | `28524da` |
| TS-02 / TS-05 / TS-06 | FIXED — `entereoltest` counted; `findtest` prologue counted; scratch-session refusal exits 2 | `ecdcaf5` |

## Per-finding notes

### Priority 1 — data loss

**T-01 / T-02** (`table.odin:3665` `csv_fields`, `:4451` `csv_field_ranges`, `:4505` `table_field_at`,
`:4761` `table_edit_commit`, `main.odin:1054-1058`). The reporting agent had only tested copies. Re-run through the
real path: `doc_from_content` → `table_compute_widths` → `table_cell_at_index` (which ends in the same
`table_field_at` the pixel hit-test `table_cell_at` uses) → `table_edit_start` → `table_edit_commit` with nothing
typed (`probes\zz_v14_table_test.odin`, `v14_table_commit`):

```
"h0,h1,h2\n5\" pipe,steel,3\n..."  r0 c0: span=[9,24) val="5\" pipe" -> "h0,h1,h2\n\"5\"\" pipe\"\n..."   (steel,3 deleted)
                                   r0 c1: table_cell_at_index REFUSED (cols=3)
"a, \"x,y\",c"   c1: span=[11,17) val=" \"x"  -> "a,\" \"\"x\",c"   (,y" deleted)
"a,\"b\",c"      c1 -> "a,b,c"               (quotes stripped)
"a,b,c"          c1 -> identical, but revision 0 -> 1 (undo step pushed)
"a,\"b\"x,c"     c1 -> "a,b,c"               (x deleted)
"a,\"line1\nline2\",c" c1 -> "a,line1\nline2\",c" (opening quote dropped)
```

Refutation attempts that failed: `table_edit_line_intact` compares the line bytes captured at start, which are
unchanged, so it passes; `doc_replace_range` has no equality short-circuit (only `count==0 && len(text)==0`);
`table_edit_commit` has no "value unchanged" check. `doc.modified` could not be measured here because
`doc_from_content` starts `modified=true`; the pushed undo step (revision bump) is the observable stand-in.

**T-03** (`table.odin:2432`). Probe `v14_table_filter_shift`: `k,v\na,1\nb,2\nc,3\nd,4\n`, `table_filter_open(col 0)`
→ `nkeys=0`, `offs=[4,8,12,16]`. Edit row 0 col 1 to `11111` → buffer `a,11111…`, `offs` still `[4,8,12,16]`.
`table_row_start(1)` = 8, which is mid-line (inside `a,11111`). A second edit on visible row 2 landed on `b,2`
(offset 12), not `c,3`. The chain in the report is exact. **Why downgraded:** the draw resolves rows through the
same `table_row_start`/`table_row_next` and the same stale `offs`, so visible row 2 is *drawn* as `b,2` and the
edit lands on the bytes the user is looking at. The visible symptoms are a fragment row (`111`) and the last data
row vanishing. An edit typed into the fragment row splices into the middle of a real line, which is wrong but
visible. HIGH (wrong behaviour a user will hit, visibly corrupt grid), not silent loss. The one-line fix stands.

**06-01** (`doc.odin:3466-3506`, `main.odin:1556`). Probe `v14_absorb_prefix`: `doc_open` a 12-byte file, rewrite
it to 17 bytes with an inserted middle line, call `doc_absorb_append(d, 17)` as the merge does → returns true, buffer
`"alpha\ngamma\namma\n"` (the report's illustrative string was slightly off; the mechanism is exact). No prefix or
file-ID check exists. Not marked modified, so a later edit+save writes the spliced text over the other program's
file. I would rate it CRITICAL by the brief's own rubric (silent data loss on a common path: `git checkout`, any
tool that grows a file in place), but leave that call to the orchestrator.

**07-04** (`reflow.odin:221-226`). Re-ran slice 07's `audit_reflow_crlf_caret` (product `doc_reflow`, 2-line
CRLF, caret at 3, no selection, cols=0): `reflow.odin(226:12) Invalid slice length for make: -1`, then
`Illegal_Instruction`. Control `audit_reflow_lf_caret` → `Ok`. `reflow_dispatch` (`:307`) refuses only a live block
selection, so Edit ▸ Unwrap / Reflow reaches it. One correction to the report: `make_slice_error_loc` *is*
`@(disabled=ODIN_NO_BOUNDS_CHECK)` (`base/runtime/error_checks.odin:341`), but `build.bat release` does not pass
`-no-bounds-check` (`build.bat:43`), so the conclusion holds: the shipped exe traps.

**05-01 / 05-02 / 05-03 / 05-04**. Probe `probes\zz_v14_base_test.odin` (`v14_base`), run in `src\base`:

```
li:not(:last-child){margin:0}      -> "li:not(: last-child) {\n  margin: 0\n}\n"
a:has(> img:first-child){x:y}      -> "a:has(> img: first-child) {..."
@media (min-width:600px){a{b:c}}   -> "@media (min-width: 600px) {..."   (control: correct)
"a\n  color: red\n  &:hover\n..."  -> "a color: red &: hover color: blue\n"  err=None
<!DOCTYPE … [ <!ENTITY …> ]> <svg> -> output keeps "[" and the ENTITY, drops "]>"
<?php echo "a>b"; ?>               -> "<?php echo \"a>"
detect_encoding: 0xE9 @4500/5000 -> UTF8 ; 0xE9 @100/200 -> CP1252
```

The Format Document arm (`commands.odin:1842-1903`) has no content-preservation check, so each output is written
as one undoable edit and announced `[FORMATTED]`. `.sass` is routed at `doc.odin:541`. For 05-04, `detect_encoding`
has exactly two callers (`doc.odin:2234/2236`) and nothing re-validates later; the clipboard's
`MB_ERR_INVALID_CHARS` refusal (`clipboard.odin:18-25`) is real. All four are undoable, which is why HIGH and not
CRITICAL is right.

### Priority 2 — CRASH-01

Read `main.odin:455-1590`. Every assignment to `doc` in that range: `:460` (capture), `:632` (per key-loop
iteration), `:653`, `:671`, `:692`, `:702`, then **`:1583`**. There is **no** re-read after `tabs_hit_test` (`:713`)
or the tear-off `tab_detach` (`:724`), and no shadowing `doc :=` in between. I found no re-read the report missed.

The free is real: `tabs_hit_test` → `hit_close = win.mouse_middle_pressed || mx >= r.close_x` (`ui_tabs.odin:515`)
→ `request_close_tab` (`commands.odin:784`) → `app_close` → `doc_close(a.docs[slot]); free(a.docs[slot])`
(`app.odin:362-363`). `tab_detach` (`ui_tabs.odin:648`) calls `app_close` on the dragged slot, and the drag began
with `app_activate`, so that slot is the active one. The first use after the free is unconditional:
`if doc.kind != .Text` at `:733`, then `doc_editor_right(doc, …)`, `doc.pt.length`. The wheel branch (`:1470-1519`)
calls `doc_scroll(doc, …)` (writes `doc.top`) or writes `doc.h_scroll` / `doc.filter_top` into the freed box.

Two refinements, not refutations:
- With **one** tab open, `app_close` immediately calls `app_new_scratch` (`app.odin:375`), which allocates a
  same-sized `Document` and will often reuse the just-freed block, so `doc` silently aliases the new scratch tab.
  The dangerous case is closing the active tab while **other** tabs remain, which is the common one.
- Whether this is issue #1's crash is **UNDETERMINED**. Slice 13's address resolution is internally consistent, but
  only the `.dmp` (`crash-413204031.dmp`, on the other machine) settles it: check `ExceptionInformation[1]`,
  `r10`, and whether the `doc` register still appears in `app.docs`. CRASH-09 (same skip at `:1201/1229/1231`) is
  the same class.

### Priority 3

**09-01**. Ran the debug exe: `"ERROR a\nINFO b\nERROR c\nx ERROR\n"`, `<file> findtest <q> rx`:
`^ERROR` → `matches=1 offsets: 0`; `ERROR$` → `matches=0`; `ERROR.*` → `matches=1`, `next -> cursor 31`. Exactly as
reported.

**09-02 / 09-03**. Probe `probes\zz_v14_find_test.odin` through `doc_open` + `find_open` + `find_input_rune` +
`find_wait` + the real `doc_absorb_append` on a file that was actually grown on disk. 09-02: caret set to EOF
(790) → after the append, `cursor=5 anchor=0 current=0` (the first `ERROR`). 09-03: `filter_top` 80 (the max) →
`0` after the append (max now 81). Mechanism: `find_invalidate` → `find_merge` → `find_recompute` → `search_reset`
(`find.odin:615-620`) clears `jumped`, `current`, `filter_lines`, `filter_top`. The ">256 KB flickers unfiltered"
half of 09-03 was not run; it follows from `SEARCH_FIRST_PAINT` but is unmeasured.

**08-05**. `main.odin:170` `primary := plat.instance_claim() && !detach`; `instance_claim`
(`instance.odin:42-46`) keeps `instance_mutex` for the process lifetime. The only call sites of `instance_claim`
are `main.odin:170/178`; there is no `ReleaseMutex`, no `CloseHandle(instance_mutex)` and no re-claim anywhere.
`instance_send_open` uses `FindWindowW(WINDOW_CLASS, nil)`, which cannot tell a torn-off window from the primary.
The two-process experiment that would turn this into ran-code: start the debug exe as `--detach …` holding the
mutex, then call `CreateMutexW` from a second process and observe `ERROR_ALREADY_EXISTS`. Named-mutex lifetime
is documented Win32 behaviour, so I did not run it.

**U-04**. `palette.odin:238` is the only filter on the command list (plus two view gates); `palette_execute`
(`:639-641`) dispatches directly. `command_needs_menu_target` (`commands.odin:1317`) is read only by
`keymap.odin:291`. `menu_init` (`menu.odin:912`) never sets `ctx_tab`, so it is the zero value 0 until a menu
opens. `.Tab_Close_This` titles itself "Close Tab" (`commands.odin:306`). **This contradicts report 08**, which
lists the prior audit's "palette Close Tab hits slot 0" HIGH as fixed via `command_needs_menu_target`
(`08-session-shell.md` line 113): that fix closed the keymap route only. U-04 is right; 08's "fixed" is wrong.

**MD-04**. `markdown.odin:5470` `gx := cx + g.x`; `:5013` passes the same `cx` that `md_block_draw` (`:6211`)
turns into `md_block_origin(lay, cx)` = `cx + lay.indent` (`:6159`), as do the highlight (`:5358`) and the links
(`:6163`). Not re-measured; the code is unambiguous. It only becomes visible once MD-01's drag fix lands, so it
should ride with that branch.

**07-01 / 07-02 / 07-03 / 07-05 / 07-06**. Slice 07's probe file re-run unchanged (`probes\zz_07probe_test.odin`):

```
AUDIT gutter: line_no_at(0) = 0 exact=true ; seed condition `exact && ln >= 1` at top = false ; 2nd line label "1"
AUDIT pix(a): GUTTER_W=56; gutter-box pixels lit with top=0: 0; with top=line 2: 1403
AUDIT pix(c): H_SCROLL=4; gutter band [24,80) lit: 5558 vs 1403; identical=false
AUDIT newdoc: line_no_at(0|6|11) exact=false (ckpt_n=0 ckpt_doc=true lines=3)
AUDIT bigpaste: 310904 bytes; doc_line_no_at refuses from byte 131088 onward (ckpt_n=1)
AUDIT reflow-sel: eol=CRLF result=Ok -> 3 CRLF, 4 BARE LF
AUDIT wrap: 136 drawn rows, eff_next_row disagrees on 119; 20 single-row scrolls, 10 off-grid
AUDIT down-plain: Down from column 0 misses row i+1's start 3/10 times
```

The pixel probe draws through the real `doc_draw` on a real offscreen device; its cover strip is a hand copy of
`main.odin:2463-2466`, which I checked is `size = {TEXT_MARGIN_X, …}`. `gut_line` is only ever advanced by
`+= 1` per logical line (`doc.odin:5582`), so the seeded off-by-one carries to every number. `eff_next_row`
(`doc.odin:926-929`) discards `eff_wrap_at`'s `ls` and calls `next_visual_row` with the default `line_start = -1`.
For 07-05, `convert_line_endings` has exactly two product callers (paste, `doc_set_line_ending`); save does not
normalise, so the mixed endings reach disk.

**06-02**. Probe `v14_mapped_lock`: a 17 MB `.log` opened with `doc_open` (mapped=true). From the same process:
`CreateFileW(TRUNCATE_EXISTING)` **fails 1224**; an append via `OPEN_EXISTING` + `WriteFile` **succeeds**;
`MoveFileExW(tmp, path, REPLACE_EXISTING)` **succeeds**; `DeleteFileW` **succeeds**. So the report's "cannot
truncate or rewrite" is right for in-place rewriters (`CREATE_ALWAYS`/`TRUNCATE_EXISTING`: Notepad-style saves,
copytruncate rotators, `Set-Content`) and wrong for rename-replace and delete, which work (and which change the
stamp, so detach then fires). Only files ≥ `FILE_MMAP_THRESHOLD` (16 MB) on fixed drives. Whether this fully
explains Wyatt's bug #4 (he may hit it on small files) is not established by anything here.

**08-02 / 08-03**. `doc_absorb_append` decides follow from `doc.cursor >= doc.pt.length` only
(`doc.odin:3491-3495`); the frame merge then scrolls only if the caret moved (`main.odin:1587`). No view-at-bottom
rule exists anywhere. `doc_reload_forced` (`doc.odin:3521-3546`) clamps the *old* cursor/anchor/top into the new
length and replaces the struct wholesale (`doc^ = fresh`), so `find` and `filter` are zeroed and only
`Doc_View`'s fields come back. Not run; unambiguous by reading.

**TS-01**. True that no mode opens a document and then writes, truncates, renames or deletes it from outside
(grep of `test_modes.odin` for `TRUNCATE_EXISTING`/`SetEndOfFile`/`ERROR_USER_MAPPED` → none in that role).
**But the sabotage cited as evidence (S19, share mode → `FILE_SHARE_READ` at `file.odin:209`) is close to a
no-op:** that handle is closed by `CloseHandle(hfile)` right after `MapViewOfFile` (`file.odin:223`), and the
small-file path never uses it. Its survival says little; the absence of any such test is the real evidence. Kept at
HIGH only because 06-02 is a real lock that shipped through this gap.

**TS-02**. The four `Enter on …` assertions at `test_modes.odin:40966-41019` compute `ok` and print, with no
`bad += 1` and no `mode_done` in that two-argument arm. Of the other `doc_insert_newline` call sites in tests
(`:317`, `:17959`, `:25185`, `:25440`), none asserts the terminator in a CRLF document. Their S18 sabotage result is
consistent with that.

**TS-03**. `grep 'doc_draw(' test_modes.odin` → 0 hits. `gutterseamtest` pins `H_SCROLL = 0` (`:40677`). 07-01 is
present today with the whole suite green, which is the failing sabotage this finding predicts.

**TS-04**. No test redoes after an intervening edit (all `doc_redo` sites at `:1420`, `:24931`, `:24982`,
`:34054`, `:36638`, `:36652`, `:37492`, `:40962` redo straight after undo). The product invariant holds
(`push_undo` frees and clears `doc.redo`, `doc.odin:3275-3276`). Downgraded: a missing guard on correct code.

**CRASH-02**. `build.bat:43` release flags have no `-debug`, so Odin emits no PDB; `release.ps1` never mentions one;
`write_report` (`crash.odin:286-316`) prints raw addresses and `symbolize` output only, with no module base.
Downgraded to MEDIUM: it hurts triage, not users, and the `.dmp` (module list included) plus the published exe
are enough to resolve an address, as slice 13 itself showed.

## What I could not determine, and what would settle it

- **CRASH-01 as the cause of issue #1**: needs `crash-413204031.dmp` from the other machine (exception
  parameters, `r10`, whether the faulting `doc` is in `app.docs`).
- **09-03's "flickers unfiltered" half on >256 KB files**: a probe with a ≥300 KB fixture whose first match is past
  64 KB, sampling `doc_filtering` between `find_recompute` and the worker's first publish.
- **08-05 live**: a two-process `CreateMutexW` check as described above.
- **06-02 as the whole of bug #4**: whether Wyatt's locked files are ≥16 MB. If he sees locks on small files, the
  cause is elsewhere (06-07, `FILE_SHARE_DELETE` missing on small-file opens, is the next suspect).

## Merge groups (same root cause, different IDs)

| Group | IDs | Root |
|---|---|---|
| Gutter (bug #1) | 07-01, 07-02, TS-03, 04's bug-1 notes | `ln >= 1` seed + `TEXT_MARGIN_X`-wide cover strip; no draw-level test |
| Mapped-file lock (bug #4) | 06-02, TS-01, 12's bug-4 row | mmap ≥16 MB held until a change is detected; no external-writer test |
| Tail-follow (bug #5) | 08-02, 08-03, 06-04, 09-04 | Follow keyed to caret only; reload clamps old caret and zeroes find/filter (09-04 is 08-03's find half) |
| Append treated as full invalidation | 09-02, 09-03 (and the O(file) rescan) | `find_invalidate` → `search_reset` on every absorb |
| Open/stamp race | 06-03, 08-04 | `file_stamp` taken after the read |
| Whole-buffer rewriters emit bare LF | 07-05, 05-06 (and 07-07's index half) | Reflow/format output never passes through `convert_line_endings(…, doc.eol)` |
| Encoding sniff → copy refused | 05-04, 06-10, the clipboard comment at `clipboard.odin:18-24` | 4 KB sniff keeps invalid UTF-8 in a `.UTF8` doc; `MB_ERR_INVALID_CHARS` refuses |
| Delimiter choice | T-04, 09-11 | `table_choose_delim` returns only tab or comma; `.tsv` check case-sensitive |
| Hand-off drops paths | 04-07, 08-13 | 1,024-byte / 16-file caps in the WM_COPYDATA path |
| Stale `doc` in the frame loop | CRASH-01, CRASH-09 | Captured `^Document` not re-read after a call that can close a tab |
| Unguarded mapped read | 06-09, 05's carried "05-platform" row | `detect_line_ending(doc.original)` at `doc.odin:2278` |
| Lex index dies on edit | 05 carried (prior 03 HIGH), 09's registered item | `lex_index_valid` requires `built_for_revision == doc.revision` |
| Session restore (bug #3) | 08-01, TS-07, TS-08 | MRU not seeded on restore; restore/close activation untested |
| Preview copy (bug #7) | MD-01, MD-02, MD-03, TS-13 | Drag latch, layout-pass reuse; copy tested via a `_for_test` twin |
| Palette tab commands | U-04 vs 08's "fixed" note | One predicate covers keymap only — the reports **contradict**; U-04 is correct |

## Carried over from the 2026-08-04 audit — confirmed against the code

| Claimed by | Prior ID / sev | Item | Today |
|---|---|---|---|
| 11 (T-03) | `04-markdown-table.md:69`, CRITICAL | Filter without sort skips `table_sort_shift` | **Present** (`table.odin:2432`), probed; I rate HIGH (see T-03) |
| 05 | 04, CRITICAL | `css_format` has no `url(` handling | **Present**, probed: minified `url(http://…)` → `Truncated`; multi-line → `url(http: //…)` and the next `b:hover` → `b: hover`; `url(data:…;base64,…)` split at `;` |
| 05 | 04, HIGH | `html_format` refuses any page with a void element | **Present**, probed: `<meta …>`/`<br>` → `Truncated`, empty output |
| 05, 09 | 03, HIGH (REGISTERED, `reported-bugs.md:86`) | Any edit kills the lex index | **Present** (`lex_index.odin:162-171`). Nuance: "permanently" overstates it; `app_activate` restarts it when `lex_idx.th == nil`, but an edited document keeps a stopped-but-non-nil thread, so in practice it stays dead for that tab |
| 05 | 01, HIGH | Word navigation uncapped, one `pt_read` per byte | **Present** (`base/words.odin:43-63`, `class_at` per byte, no cap) |
| 06 | HIGH | Clipboard truncates at the first NUL | **Present** (`clipboard.odin:29-31` counts to the first 0 unit) |
| 06 | HIGH | D3D11 `.HARDWARE` only, no WARP | **Present** (`gfx.odin:113`), failure only `eprintfln` |
| 06 | MEDIUM | `gfx_resize` size before `ResizeBuffers`, HRESULT dropped | Not re-checked (below HIGH) |
| 06, 05 | LOW / MEDIUM | `detect_line_ending(doc.original)` unguarded on the mapping | **Present** (`doc.odin:2278`) |
| 07 | 02, HIGH | `doc_set_line_ending` collects the whole buffer uncapped | **Present** (`doc.odin:3394` `pt_collect`) |
| 08 | 02, HIGH | A failed backup write silently downgrades the tab | **Present** (`session.odin:378-384`: on failure `backup_idx` stays -1, no note) |
| 08 | 02, HIGH | Orphan store whose `session.txt` reads but yields zero tabs is deleted with its backups | **Present** (`session.odin:271-275` removes on "readable", regardless of what was adopted) |
| 08 | 02, MEDIUM / LOW | Backups keyed by display position; reload zeroes `gen` | Not re-checked beyond 08's measurement |
| 09 | 03 | `find_next` wraps at the published prefix | **Present** (`find.odin:1545`, `% len(f.matches)` of what is published so far) |
| 09 | 03 | 256 KB+ block allocation per keystroke; YAML resync cost | Not re-checked |
| 10 (MD-04) | `04-markdown-table.md:101`, REGISTERED | Preview hit-test ignores indent | **Present** (`markdown.odin:5470`) |
| 11 (U-04) | `06-ui-shell.md:98`, HIGH | Menu-target commands reachable from the palette | **Half fixed**: sorts excluded and keymap route refused; the palette route for the four tab and four filter commands is open |
| 11 (U-03) | LOW | Palette chord width cached forever | Not re-checked |
| 06 | CRITICAL ×2 | Invalid UTF-8 nil deref on copy; Cut deleting after a failed clipboard write | Reported **fixed**; the nil guard is visible at `clipboard.odin:18-26` |

## Scratch

Probes: `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\14-verify\probes\` (rerun by copying into a worktree's
`src\program` or `src\base` and `odin test <pkg> -collection:src=src -define:ODIN_TEST_NAMES=…`; the program package
needs `build\guarded.obj` in that worktree). Fixtures under `…\14-verify\fx\`. The worktree was removed with
`git worktree remove --force` and pruned.
