# 13 — GitHub issue #1 and crash safety

Auditor slice 13. Read-only. The only file written to the repo is this report. Scratch work, scripts and
downloads are in `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\13-crash-issue\`.

## Verdict

**Issue #1 can be resolved to a function and a call chain with high confidence, and the evidence points to a
memory-safety bug, not a piece-table logic bug.** The fault is at RVA `0x3c234` in the v0.91.0 release exe:
`read_rec` (`src/base/piecetable.odin:238`) loading `t.left.sub` through a garbage `t.left`. It was reached from a
**mouse-wheel scroll up** in the plain text view (`main.odin:1516` → `doc_scroll` → `eff_prev_row` →
`prev_row_start_capped` → `pt_line_start_cap` → `pt_read` → `read_rec`) on the main thread, 23.7 minutes into
the session. Earlier in the same `eff_prev_row` call the same root node had already been walked without
faulting, so its memory changed underneath the main thread. A live, owned tree cannot change on that path;
memory that has been freed and handed to someone else can. **The most likely source is a use-after-free I
verified in the frame loop:** `doc` is captured before `tabs_hit_test` (`main.odin:713`) and `tab_detach`
(`main.odin:724`), and both can `free()` the active Document. `doc` is not re-read until `main.odin:1583`, yet
everything in between, the wheel scroll included, dereferences it and writes to it. The physical trigger is
ordinary: middle-click the active tab to close it, and the wheel ticks as it is pressed. That specific link is
SUSPECTED. The UAF itself is VERIFIED in code, and it is the same bug the key loop was fixed for at
`main.odin:621-632`, left in place on the mouse path. The `.dmp` that would settle it is **not on this machine**
(see below). The crash pipeline works in debug builds, but release reports cannot be symbolised, carry no module
base, and its crash test never runs the hot-exit save.

## What exists locally (permission granted for this read)

`%APPDATA%\Newtpad\crashes\` holds 4 reports (8 files). **None of them is issue #1's**:

| File | Date | Version | Exception | Where |
|---|---|---|---|---|
| crash-571418203 .txt/.dmp (1.3 MB) | 2026-07-26 01:37 | 0.13.0 debug | ILLEGAL_INSTRUCTION (Odin panic) | `highlight_check_ext_tables` at startup (`.xml` lexer had no resync_anchor); historical, fixed long ago |
| crash-571869812 .txt/.dmp (1.3 MB) | 2026-07-26 01:44 | 0.13.0 debug | same | same, a repeat 7 minutes later |
| crash-165130546 .txt/.dmp (32.8 MB) | 2026-07-29 19:35 | 0.31.0 release | 0xC000008C via `RaiseException`, inside a WndProc during a theme/DPI `SendMessage` chain | not analysed (old version, no matching exe kept) |
| crash-165176218 .txt/.dmp (32.6 MB) | 2026-07-29 19:35 | 0.31.0 release | identical stack | a repeat 46 s later |

Issue #1's report names `C:\Users\wguethlein\AppData\Roaming\Newtpad\crashes`, and it came from Windows build
26200. This machine is user `Wyatt` on build 26300. **The issue came from Wyatt's other machine, and
`crash-413204031.dmp` has to be fetched from there.** No local crash shares an RVA with issue #1, so there is no
repeat-crash evidence for it.

## Known bug #2 (issue #1): root cause

### Resolving the address

The `.txt` (from the issue attachment) gives the fault `0x7ff7a2bbc234` and seven raw newtpad frames. It has
**no module base**. Method:

1. The asset was downloaded with `gh release download v0.91.0`. Its SHA-256 is `54f8fc90…eccada`, which matches
   the release's published digest. (A previous agent had used the *installed* exe, hash `ea979ecb…`. Same size,
   different bytes: that is a locally built install, not the release. Its candidate functions (`0x3c130`,
   `0x8b730`) are wrong for this crash.) Tag v0.91.0 == HEAD `47bd825`, so HEAD's source is the crashing source.
2. ASLR bases are 64 KiB-aligned, and `.text` spans RVA `0x1000–0xF1530`. Every frame has to fall inside `.text`,
   which leaves two candidate bases: `0x7ff7a2b80000` and `0x7ff7a2b90000`.
3. Each candidate was scored against `dumpbin /disasm` plus `.pdata` (`scripts\resolve.py`). At base
   `0x7ff7a2b90000`, 6 of 8 addresses fall mid-instruction. At **`0x7ff7a2b80000`, every return address
   immediately follows a `call` to exactly the function that holds the next-inner frame**: a perfect, chained
   match. The handler frame also lands in `crash_filter`'s call site. I treat this base as certain.

| Frame | RVA | Function (start) | Identified as | Evidence |
|---|---|---|---|---|
| fault | 3c234 | 3c1f0 | `base.read_rec` | bounds-check locations `piecetable.odin:230/232/247/248`. `[rdx+18h]`=`t.left`, `[r10+30h]`=`left.sub`, matching the Node layout |
| ret | 5023b | 50160 | `base.pt_line_start_cap`, with `pt_read` inlined | location `piecetable.odin:440`, 4096-byte stack buffer, `[rbx+40h]` root, `[rbx+48h]` length |
| ret | 8bf7a | 8bce0 | `eff_prev_row` (`doc.odin:946`) | pt at `doc+0x50`, cap `0x2000`=RENDER_LINE_CAP, `byte_at(p-1)=='\n'` test. The final call is the inlined `prev_row_start_capped` (`doc.odin:4862`) on the no-wrap branch (`:960` or `:964`) |
| ret | d3c3f | d3ad0 | `doc_scroll` (`doc.odin:4963`), negative-delta loop | `doc.top=[rsi+C8h] = eff_prev_row(doc,t,doc.top,doc.view_cols)` |
| ret | 33d7a | 1f140 (main loop) | `main.odin:1516` wheel branch | preceded by `GetKeyState(0x10 /*VK_SHIFT*/)` and the `doc.wrap` test, matching `:1511`. `doc.filter` is tested just above |
| ret | 11071 | 10fc0 | `main` | |
| ret | e1b7f | e1a70 | `__scrt_common_main_seh` | main thread |

**The faulting instruction is `mov r12, [r10+30h]`.** In it, `r10 = root.left`, which had just been loaded from
`[root+18h]`. That load succeeded, so `root` points at readable heap memory, but its `left` field holds a
garbage pointer.

### Why this rules out a treap logic bug (VERIFIED from the disassembly)

On every path through `eff_prev_row` that reaches the faulting call at `8bf75`, the **same root** has already been
walked from the top by an earlier `read_rec` in the same call. Those earlier walks are `byte_at` at `8bd64`,
`pt_line_start_cap` at `8bd93`/`8be56`, and `line_wrap_decision` (`7c8e0`). The top-level `read_rec` loads
`root.left.sub` unconditionally, so those walks performed the exact load that later faulted, and it succeeded
then. The one way to skip them all is `pt.length == 0`, and that path never calls `read_rec` at all. Nothing
between those walks and the fault writes to the tree: it is a read-only path, and no worker ever touches a live
`doc.pt`. Search works on a `pt_view` clone made on the main thread, and the indexers read `doc.original`. So
**the memory at `root` was rewritten during the call. It was not a live tree: it was freed memory that another
allocation now owns**, written either by this thread (DirectWrite or the `cell_cache` map growing inside
`text_cell_width_at`) or by any worker. Without the register dump this rests on the backtrace being accurate.
`RtlCaptureStackBackTrace` through `KiUserExceptionDispatcher` uses `.pdata` unwinding and is reliable on x64.

### Most likely mechanism: stale `doc` after a tab close in the same frame (CRASH-01)

- `main.odin:460` captures `doc := app_active(&app)`. It is refreshed after the key loop, the palette, the menu
  and the history panel (`:632, :653, :671, :692, :702`) but **not after `tabs_hit_test` (`:713`) or
  `tab_detach` (`:724`)**. The next refresh is `:1583`.
- `tabs_hit_test` → `request_close_tab` → `app_close` (`ui_tabs.odin:520`, `commands.odin:813`, `app.odin:362-364`)
  runs `doc_close` (which calls `pt_destroy`, freeing every node but leaving `doc.pt.root` pointing at them) and
  then `free(a.docs[slot])`. A close button or a **middle-click** (`ui_tabs.odin:515`, `hit_close =
  win.mouse_middle_pressed || …`) on the **active** tab frees the very box `doc` points at. `tab_detach`
  (`ui_tabs.odin:700`) does the same thing to the dragged tab, and dragging a tab activates it first.
- From `:733` to `:1516` the frame reads `doc.kind`, `doc.pt.length`, `doc.md_mode` and more, and the wheel
  branch calls `doc_scroll(doc, …)`. That call walks the freed tree and **writes `doc.top` into the freed box**,
  which is heap corruption as well as a stale read.
- The trigger is ordinary. The wheel *is* the middle button on most mice: pressing it to close a tab commonly
  ticks it too, and wheel up gives the negative delta this stack shows. Wheel events over the tab strip are
  not filtered (`main.odin:1470`). Both arrive in the same frame because the loop drains all queued input at
  once.
- It usually does not crash: the freed box and nodes keep their old bytes until something reuses them.
  That fits "never reproduced" and a crash after 23 minutes of use.
- The precedent is in the code. `main.odin:621-631` documents and fixes exactly this UAF for Ctrl+W in the key
  loop ("`doc` is captured once per frame … a command run one keystroke earlier may have freed"). The fix was
  per-iteration re-reads in that loop. The mouse paths were not covered.

**Why tests missed it:** the frame loop is not reachable from any headless mode (HANDOFF §7, and
`diag.odin:163`). Freed Windows heap memory also stays readable, so the bug only shows when the block has been
reused. There is no ASan or poisoning allocator in any test configuration.

**Minimal fix:** re-read `doc = app_active(&app)` immediately after `tabs_hit_test` and after the tear-off
block (`main.odin:713` and `:727`). The fix that closes the whole class is to make `app_close` *defer* the
`free()` to the end of the frame (a pending-free list drained after rendering), so no captured `^Document`
can dangle within a frame.

**The test that would fail with the bug present:** a headless mode that builds an `App` with two docs, then
calls `tabs_hit_test` with `mouse_middle_pressed` on the active tab's rect and `scroll_delta = -3`, and then
runs the frame's post-tab-strip section. The section can be extracted into a proc, which is the same move that
made `key_route` testable. Run it under a poisoning allocator that fills on free (or
`-sanitize:address`). With the bug present, `doc_scroll` reads the poison. Simpler and weaker: assert that the
pointer the wheel branch receives is still in `app.docs`. To check the test, reintroduce the bug by deleting
the re-read.

**Confidence:** location and call chain HIGH (verified). "Freed memory, not a logic bug" HIGH (verified
inference, given the backtrace). "The freed memory is the active Document closed by a tab click in the same
frame" MEDIUM: it is the only freed-Document path I found that reaches `main.odin:1516`, but the `.dmp`
(registers, and the exception's data address) would confirm or refute it. Wyatt should copy
`%APPDATA%\Newtpad\crashes\crash-413204031.dmp` from the machine that produced the issue. In the dump, check
the second exception parameter (bad address), `r10`, and whether `r14`/`doc` still appears in `app.docs`.

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| CRASH-01 | CRITICAL | VERIFIED (code); SUSPECTED as issue #1's cause | Stale `doc` after `tabs_hit_test`/`tab_detach` frees the active Document: reads **and writes** to freed memory for the rest of the frame |
| CRASH-02 | HIGH | VERIFIED | Release crash reports cannot be resolved: no PDB is produced or archived, and the `.txt` has no module base or RVAs |
| CRASH-03 | MEDIUM | VERIFIED | `.txt` omits the exception parameters (read/write, faulting data address) and registers, the two facts that would have settled issue #1 without the dump |
| CRASH-04 | MEDIUM | VERIFIED | Breadcrumb log nearly empty in release (3 lines over 23 min): tab close, activate, detach and commands are not logged at a retained level |
| CRASH-05 | MEDIUM | VERIFIED | The `.dmp` cannot be attached to a GitHub issue (extension not accepted and/or larger than 25 MB). The prefilled issue tells the user to attach it anyway |
| CRASH-06 | MEDIUM | VERIFIED | Privacy: the attachments the issue asks for carry the Windows user name and opened file paths (`.txt`) and heap contents, which can include document text (`.dmp`). The dialog says nothing about this |
| CRASH-07 | MEDIUM | VERIFIED | `crashtest` never exercises the hot-exit save (`on_fatal` is skipped: no primary `App`), and release builds compile `crashtest` out, so the shipped crash path is untested |
| CRASH-08 | LOW | SUSPECTED | `g_crash.handling` is a plain bool. A second thread faulting during `on_fatal` returns EXECUTE_HANDLER and kills the process mid-save (the session write is atomic, so the worst case is one stale cycle, not corruption) |
| CRASH-09 | LOW | VERIFIED | `command_dispatch` at `main.odin:1201/1229/1231` (status cells, find actions) also skips the `doc` re-read. No current command there frees a tab, but the next one will |
| CRASH-10 | NIT | VERIFIED | `exception_name` lacks 0xC000008C (the 0.31.0 crashes print `EXCEPTION`). Crash files are named by uptime ms and opened `CREATE_ALWAYS`, so a collision silently overwrites an old report |

## Finding details

### CRASH-01: use-after-free of the active Document after a tab-strip close (CRITICAL)

The mechanism, trigger, fix and test are all given above. Two more points:

- This is also a **heap-corruption writer**, not just a stale reader. `doc_scroll` stores to `doc.top`; other
  branches between `:733` and `:1516` (scrollbar drag, selection, h-scroll clamp at `:1514`) store through `doc`
  as well. Once the box has been reused, those stores corrupt whatever object now lives there. That can surface
  later as an apparently unrelated crash anywhere.
- When the closed tab was the last one, `app_new_scratch` very likely gets the same freed block back for the new
  Document. That makes the stale pointer accidentally valid, which is why the most common single-tab case never
  shows it.

Not in HANDOFF §5 or the 2026-08-04 audit (grepped for `tabs_hit_test`, stale `doc`, issue #1).

### CRASH-02: release crashes cannot be symbolised (HIGH)

`build.bat release` uses `-o:speed -subsystem:windows` with no `-debug`, so no PDB exists. The release exe's
debug directory is empty. `crash.odin:298/311`'s `symbolize` therefore prints bare addresses, and
`write_report` never prints `GetModuleHandleW(nil)`. Issue #1 was only resolvable because the frame chain
happened to be long enough to pin the ASLR base by brute force. A crash with 1–2 newtpad frames would not be.
**Fix:** build release with `-debug` alongside `-o:speed` (the PDB is a side file, so exe size is unchanged;
verify that), archive `newtpad.pdb` per tag (a release asset or a private store, not shipped to users), and
print `module base`, the PE timestamp and `RVA` per frame in the `.txt`.

### CRASH-03: no exception parameters or registers in the `.txt` (MEDIUM)

`crash_filter` reads only `ExceptionCode` and `ExceptionAddress`. For an ACCESS_VIOLATION,
`ExceptionInformation[0..1]` gives read or write and the faulting **data** address. Here that is the value of
`root.left`, which would show whether it is poison, a small integer or a stale heap pointer. Add those two and
the GPRs from `info.ContextRecord`. Everything needed is on the stack and requires no allocation.

### CRASH-04: breadcrumbs too thin to reconstruct a crash (MEDIUM)

The 0.91.0 report retained 3 log lines covering 1,420 seconds. `diag_cmd` logs at debug level, and tab
close/activate/detach and session restore log nothing. A retained `INF tab close slot=N active=true` line
would have confirmed or killed CRASH-01 from the `.txt` alone. Log tab lifecycle events at info, without paths
(see CRASH-06).

### CRASH-05: the dump cannot reach the issue (MEDIUM)

The issue notes "the .dmp upload failed". The 0.31.0 dumps on disk are 32.8 MB, above GitHub's attachment
size limit. `.dmp` is also, as far as I know, not an accepted attachment extension (UNVERIFIED: check
GitHub's current list). The dump flags `DataSegs | IndirectlyReferencedMemory | WithThreadInfo`
(`crash.odin:281`) pull in a lot of heap. **Fix direction:** write a second, small dump (`MiniDumpNormal` plus
the faulting thread's referenced memory) for sharing, and tell the user to zip it. Or say in the dialog that
the dump stays local and should be sent privately.

### CRASH-06: privacy of the attachments (MEDIUM)

The issue URL is clean, verified at `crash.odin:122-149`: it holds only numbers and literal exception names.
The attachments are not. The `.txt` log ring includes the crash directory, which contains the Windows user
name (`wguethlein` is visible in issue #1, publicly), and `diag_open` (`diag.odin:194`) logs the full path of
every opened file. The `.dmp` contains heap memory reachable from the stacks, which in this app includes
document bytes. The dialog (`crash.odin:205-212`) and the prefilled body both encourage attaching them to a
**public** issue with no warning. Fix: redact `%USERPROFILE%` and file paths in the `.txt`, and warn that the
`.dmp` may contain document text.

### CRASH-07: the crash test does not test what it claims (MEDIUM)

`test_modes.odin:21471-21475` says the handler "must … save the session". I ran
`newtpad-debug.exe crashtest null` with a private `NEWTPAD_SESSION_DIR`. It exited `0xC0000005` and wrote
`crash-*.dmp` (3.2 MB) and a symbolised `.txt`. Good. But no session file was written: `diag_on_fatal` skips
`session_save` unless `g_diag.primary && g_diag.app != nil`, which crashtest never sets up. **Whether hot-exit
data survives a crash is therefore untested.** The same mode in the release exe does nothing (exit 0):
`NEWTPAD_TESTS=false` gates it out. The `release tests` build exists but nothing runs the crash path through
it. Fix: give crashtest a minimal primary `App` with one dirty doc, and assert that the backup and session
files exist after the fault.

### CRASH-08: a concurrent second fault kills the save (LOW, SUSPECTED)

`crash.odin:162-163` uses a non-atomic `handling` flag. If a worker faults while the main thread is in
`on_fatal`, the worker's filter returns `EXCEPTION_EXECUTE_HANDLER`, and the process terminates under the
save. `file_write_atomic` (temp file plus `ReplaceFileW`) keeps the previous session intact, so the loss is
"edits since the last periodic save", not corruption. Fix: have the second thread block (sleep forever)
instead of returning.

## Other candidate causes considered (ranked), and why they rank below CRASH-01

1. **Stale `doc` after a tab close (CRASH-01):** fits every constraint: main thread, wheel-up path, freed tree.
2. **A dangling `doc.pt.root` from undo/redo or reload:** reviewed `pt_restore`/`apply_snapshot`/`doc_undo`/
   `doc_redo`/`push_undo` (`doc.odin:3136-3379`) and `split`/`merge`/`pt_delete`. Ownership is consistent:
   each snapshot tree is owned exactly once, and `doc_reload` overwrites `doc^`. Nothing found.
3. **Unguarded mapped-memory reads after a file shrinks:** excluded. The fault is on a heap *node* pointer, not a
   read of `original`, and `original` reads go through `safe_copy` (an indirect call at `3c3f6`).
4. **Worker-thread race on the live tree:** excluded as a *direct* writer, because no worker touches `doc.pt`
   (`pt_view` is only taken on the main thread, at `find.odin:660`). A worker remains plausible as the thread
   that *reused* already-freed memory.
5. **Temp-allocator data kept across frames, atlas growth, the Split-resize class (§6au):** excluded by the
   stack. No `on_resize`, no renderer frames, and no temp-arena pointer on this path.

## What I did NOT cover

- Issue #1's actual `.dmp`: it is on the other machine. No register-level confirmation of CRASH-01.
- The 0.31.0 `0xC000008C` crashes (two on this machine, from a WndProc during a theme/DPI message): no
  matching 0.31.0 exe was fetched and the version is long superseded. Their `.dmp`s are copied to
  `...\13-crash-issue\local-crashes\` if anyone wants them.
- I did not build anything, and I did not write or run the CRASH-01 regression test. Proving the UAF fires needs
  the frame-loop section extracted, or ASan.
- I did not audit every other stale-pointer capture in the frame loop beyond `doc` (for example `ed_right` or
  geometry captured before `tabs_hit_test`).
