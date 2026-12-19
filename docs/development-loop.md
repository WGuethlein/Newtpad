# The development loop

How work gets done on Newtpad. Written 2026-07-26, after four batches (§6s–§6w in
[HANDOFF.md](../HANDOFF.md)) settled into a loop that reliably catches things a single pass does
not. It exists because Wyatt asked that a new chat behave exactly like the one that built batches
1–4, and a loop that lives only in a conversation dies with it.

This is not process for its own sake. Every rule below is here because skipping it shipped a bug.
Where that's true the incident is named, because a rule with its incident attached survives and a
rule without one gets optimized away by the next session that's in a hurry.

---

## 0. Before anything: ask

CLAUDE.md states it and it is the most-violated rule, so it goes first.

**Ask 2–4 questions whose answers would change what you build.** Not clarifications, not
confirmations — decisions. Then wait. This applies to a bug batch, a feature, a refactor, and
"quick, just add X."

The test for a good question: if both answers lead to the same code, don't ask it. If one answer
means a per-document cache and the other means a global one, ask it.

Real examples that changed the outcome:

- *"Word wrap is on — is the shift you're seeing in the first ten rows the source text, or the
  renderer?"* → it was the renderer, and the answer redirected the whole markdown-table task.
- *"Should Ctrl+D be part of column editing?"* → no, and that removed a task.
- *"Surely those 44 roles can drop to 3–5"* → Wyatt's own push-back, which turned 66 proposed
  color roles into 25 and made the theme model something a human would actually author.

Never rubber-stamp. If the request has an obvious problem, say so in a sentence or two and then
build the thing anyway under a stated assumption — scaling the work down is Wyatt's call, not
yours.

---

## 1. Spec, then plan, then execute

In that order, as separate artifacts, even when the work looks small. Wyatt has interrupted a
session mid-turn with *"well, start the work flow, don't just jump into it"* — diving into code is
the failure mode, and it happens when the work feels obvious.

| Stage | Skill | Artifact |
|---|---|---|
| Brainstorm → design | `superpowers:brainstorming` | `docs/superpowers/specs/YYYY-MM-DD-<topic>-design.md` |
| Design → tasks | `superpowers:writing-plans` | `docs/superpowers/plans/YYYY-MM-DD-<topic>.md` |
| Tasks → code | `superpowers:subagent-driven-development` | commits + a HANDOFF entry |

The spec is where decisions and their *reasons* live; the plan is where exact code, exact commands
and exact expected output live. A plan step that says "add appropriate error handling" is a plan
failure — write the code.

**The plan is not above review.** Reviewers found defects *in the plan* repeatedly, and the plan was
authored by the same process that executed it. When a reviewer says the plan is wrong, fix the plan
before the code. A sample of what got through plan self-review and was caught downstream:

- a symmetry test that compared index-for-index and was structurally incapable of passing
- a fixture sized below `SEARCH_SYNC_MAX`, so search ran inline and the test could never fail
- a cited procedure, `find_busy`, that does not exist (it's `search_running`)
- a bounds guard where the expression was invariantly zero — a dead check over an unbounded scan
- a "fixed-width caret slot" that preserved the exact double-space Wyatt had screenshotted

---

## 2. Execution: one subagent per task, review after every task

Follow `superpowers:subagent-driven-development`. The parts that matter most here:

**A fresh implementer per task.** It gets a task brief file, a report file path, and the interfaces
from neighboring tasks — not the session's history. Pasted history is the single biggest waste;
one observed dispatch hit 42k characters of which 99% was prior-task summaries.

**A reviewer after every task, without exception.** Two verdicts required: spec compliance *and*
code quality. The reviewer prompt must say, in substance:

> Do not trust the implementer's report. Re-derive its claims independently from the code.
> Here are the specific risks this task carries: […]. Categorize findings by actual severity and
> acknowledge what was done well before listing issues.

Naming the risks is what makes the difference. A reviewer told "review this diff" finds style; a
reviewer told "this task threads state across a bounded scan — check what happens when the scan
hits its bound" finds the bug.

**One fix subagent per review round, with the complete findings list.** Not one fixer per finding —
each rebuilds context and re-runs suites, and a per-finding fix wave has cost more than all of a
batch's tasks combined.

**A whole-branch review at the end, on the most capable model.** Point it at what the per-task
reviews *structurally could not see*: cross-cutting invariants, whether the app is correct at every
commit, whether counters and assertions actually observe the thing they're named after, whether the
batch made the planned `renderer`/`ui` extraction harder. Hand it every finding the batch carried
deliberately and make it triage each one: carry, or block?

Batch 3's whole-branch review is the argument for this stage. `main.odin` passed the document
canvas clear color to `gfx_begin_frame` as three loose `f32` arguments rather than a `[4]f32`.
Every migration grep in the batch matched `{r, g, b, a}`, so it was invisible to all five task
reviews. Under the new Light theme that was near-black text on a near-black canvas across the
entire document body, with correct chrome around it.

**Keep a durable ledger.** `.superpowers/sdd/progress.md`, one line per completed task with its
commit range. Conversation memory does not survive compaction; controllers that lost their place
have re-dispatched entire completed task sequences.

---

## 3. Sabotage discipline

CLAUDE.md: **"A test that has never failed proves nothing."** Operationally:

1. Write the fix and the test.
2. **Reintroduce the bug.** Run the test. Watch it fail. Record the exact output.
3. Restore the fix. Run it again.
4. Put the failure output in the report. "I verified it fails" without the output is not evidence.

This is the single highest-yield rule in the file. Things it has caught:

- A "fixed" glyph atlas that grew only in the commit message.
- A no-shift test that reused one `Document`, so the cache short-circuited it and it passed
  regardless.
- `lexstatetest`'s "resync cost is window-bounded, not file-bounded" check, which asserted
  `small == big` and passed — while the counter it measured could not see the 64 KiB window read
  that the check is named after. Vacuous for as long as it existed.
- `highlighttest`'s "wrapped row past `WRAP_START_CAP`" case, where sabotaging the guard the comment
  spends two paragraphs on leaves every assertion green. The reason turned out to be sound
  (`WRAP_START_CAP == RENDER_LINE_CAP`, so a second guard catches the same rows) but it was a
  coincidence of two constants, not a property — so it is now `#assert`-ed.

Prefer a check that *cannot* pass with the bug present: pointer identity over content comparison
when the bug is a use-after-free; a real device over arithmetic when the claim is about the GPU.

---

## 4. The shape that keeps recurring

Newtpad's bugs are not randomly distributed. Two shapes account for most of them, and looking for
them by name is more productive than reading a diff top to bottom.

**Shape A — a bounded scan reports a confident wrong answer.** A procedure reads a capped or
truncated slice, cannot tell that it was truncated, and returns as though it saw everything. Seven
instances so far, six of them in one batch:

- `lex_xml` stopped scanning when its *token buffer* filled, so a `<!--` after token 64 was
  invisible and corrupted every later line's state.
- `lex_c_resync_valid` did the same at its own 256-token buffer.
- Then again at a truncated line.
- `doc_row_lex_spans` discarded `pt_line_start_cap`'s `exact` flag and used a scan floor that
  *slides with the row* as though it were a line start.
- `links_layout` had the identical bug with a 4096-byte cap — with word wrap on, a URL past ~4 KB
  into a logical line was neither underlined nor clickable.

When you find one, **go looking for the next one**. Both the fourth and fifth instances were found
only because a reviewer was explicitly told "three of these have been fixed; is the shape gone
everywhere, or is there a fourth?"

**Shape B — a correct, tested function fed the wrong input, or its result read in the wrong space.**
Sixteen bugs in one session were all this. The countermeasure is CLAUDE.md's **one layout per
widget**: a widget's geometry comes from exactly one `*_layout()` procedure, consumed by the draw
*and* the hit-test *and* the hover *and* the cursor. **Test the seam, not the unit** — compare what
is *drawn* against what is *clickable*, at boundary sizes.

The syntax-highlighting fix applied this to a non-widget and it worked: `doc_row_lex_extent` makes
the extent decision once, and both the span builder and `doc_draw`'s state bootstrap ask it, rather
than each deriving it and diverging.

**Shape C — a path from the document's text is touched with no user action.** A document is
attacker-controllable text. Every automatic reader (a decoration, an existence check, a preview
image, anything a worker fetches) asks `plat.path_auto_readable` before it stats or opens a path
it got from the text — never `path_is_local` alone, never nothing. The image worker shipped for
24 releases with no guard while `link_stat` beside it had one, and `![x](\\host\share\x.png)`
sent the user's NTLM credentials to `host` on preview (HANDOFF §6eu). When you add a reader, add
it to that producer's caller list, and test it with a root that counts foreign keys instead of
opening them, so a sabotage cannot reach the network.

---

## 5. Landing the work

1. **HANDOFF entry** — a new `§6<letter>` section. Not a changelog: what was built, *why* it was
   built that way, what it got wrong, and what is owed. The "two things this batch got wrong"
   sections have been more useful to later sessions than any of the success descriptions.
2. **Version bump** — `src/program/version.odin`, in the same commit as the HANDOFF entry.
   `release.ps1` greps this file, so the tag and the binary cannot disagree. *The rule (owner's
   decision, 2026-12-14; before it, nearly every batch was a minor bump, which is how 0.142 happened):*
   - **Last number (0.142.0 → 0.142.1):** fixes, polish, small features, tests, docs. Most releases.
   - **Middle number (0.142.x → 0.143.0):** a new feature area (license, installer, HTML reader) or a
     UI redesign. Resets the last number to 0.
   - **First number:** 1.0.0 is the first version sold to the public. After that, only a major change.
   - Parallel branches: each takes the next free number at merge, not when the branch starts.
3. **Verify every commit builds.** If the branch changed a signature in one commit and its callers
   in another, it is not bisectable. Batch 4 shipped two such commits and they were squashed before
   merge. To check without mutating anything:

   ```bash
   for c in $(git rev-list --reverse main..HEAD); do d=$(mktemp -d); git archive "$c" | tar -x -C "$d"; ( cd "$d" && odin check src/program -collection:src=src >/dev/null 2>&1 ) && echo "ok   $c" || echo "FAIL $c"; done
   ```

   Archive the **whole tree**, not just `src/` — `links.odin` does `#load("../../text_exts.txt")`
   and a partial archive fails for that reason alone, which looks exactly like a real failure.
4. **Merge to `main`.**
5. **Install** — a standing instruction after every merge. Check `Get-Process newtpad` first.
   *Amended 2026-12-18:* since §6ez, `install.ps1` calls `newtpad.exe --install`, refuses while
   Newtpad runs, and has no `-Force` (a hard kill skipped the hot-exit session write and lost
   unsaved tabs). After a release, the orchestrator copies `build\newtpad.exe` over
   `%LOCALAPPDATA%\Newtpad\newtpad.exe` when no real Newtpad runs (docs/orchestrator-runbook.md).
6. **Push and cut the release, every time, without asking.** Wyatt, 2026-07-29: *"just always
   put out a push and release."* Run `release.ps1` **bare** — never piped through `2>&1`, see the
   trap in §6. This replaces the old rule ("push only when Wyatt asks, every time"), which cost a
   round trip that never changed the answer: he runs Newtpad as his daily driver on more than one
   machine, and a fix sitting unpushed is a fix he does not have.

   **`install.ps1` is still conditional.** Check `Get-Process newtpad` first; if it is running, say
   so and leave it to him. `-Force` skips the hot-exit session write and loses unsaved tabs.

---

## 6. Operational traps

Each of these cost real time at least once.

**Builds and the exe**

- `build.bat` = debug, console subsystem, so headless modes can print. `build.bat release` =
  `-o:speed -subsystem:windows`, the shipped exe. A bare `odin build` omits the DPI manifest and is
  wrong for anything visual.
- **The exe is at `build\newtpad.exe`**, not the repo root.
- `--version` exists but prints nothing in a release build — GUI subsystem, detached from the
  console.

**Tests**

- `odin test src\base -collection:src=src` for pure logic. Everything else is a headless mode in
  `src/program/test_modes.odin`.
- **Set `NEWTPAD_SESSION_DIR` to a temp directory first.** Six modes used to write to the real store
  under `%APPDATA%\Newtpad`; they now refuse without it, but set it anyway.
- Argument order is per-mode and unforgiving: `edittest`/`seltest` take the path **first**.
  **`keytest` no longer needs one** (2026-07-30) — `newtpad keytest`
  works, `newtpad <path> keytest` still works, and it belongs in every regression sweep from now on.
  **`watchtest`'s directory is optional as of 2026-07-31** (it defaults under `%TEMP%`), and
  `lineidxtest` is one-argument with an optional path; both belong in every sweep. **`tablegridtest`
  is one-argument and was missing from HANDOFF §7's list entirely until 2026-07-31** — it existed,
  it asserted a hundred things about a data-loss seam, and no required list named it. It is in §7
  now. **`resavetest` is one-argument as of 2026-07-31 too** — `newtpad resavetest` builds its own
  fixture under `%TEMP%`, asserts the bytes, the creation time and an alternate data stream, and
  exits non-zero; `newtpad resavetest <file>` still saves over a file you name and leaves it there.
  It belongs in every sweep. Bare, it used to fall through to the GUI and hang, so it was in no
  required list, nothing ran it, and a stale assertion that the D1 keymap fix had invalidated sat in
  the tree printing `FAIL` to nobody. **A mode nothing runs is worse than no mode.** When you add one,
  make it one-argument and put it in a list. **`selalltest` is the first one added under that rule
  (2026-07-31)** — `newtpad selalltest`, no path, covers Ctrl+A's trailing-blank-row trim end to end
  (the row rule, the second-press extend and what resets it, the 1 MiB scan cap, and the eight
  consumers of the selection), exits non-zero, and counts a missing `NEWTPAD_SESSION_DIR` as a
  failure rather than skipping the part that needs it. It belongs in every sweep.
  **`tablesorttest` is the second (2026-08-01)** — `newtpad tablesorttest`, no path, ~16 cases over
  multi-column sort: the key vector, precedence, per-key numeric detection, empty-last on a secondary
  key, both click cycles, the header seam, the menu's disabled states, the summary row's clickable span
  and the cost at the row ceiling. Same rules — one argument, exits non-zero, a missing
  `NEWTPAD_SESSION_DIR` is a failure. It belongs in every sweep.
  **`mdjointest` is the third (2026-08-01)** — `newtpad mdjointest`, no path, covers the preview's
  CommonMark paragraph model: `md_para_bounds`' entry independence and each of its budget guards, the
  byte-window memo checked against its own producer, the joined text, hard breaks, lazy continuation
  for list items and blockquotes, setext headings, the layout cache across an edit that *grows* a
  block, and a scroll round trip across a joined paragraph. Same rules, and it belongs in every sweep.
- **`cmd.exe /c build.bat` can report exit 0 while the compile FAILED**, leaving the previous exe in
  place — which then runs and prints `0 failures`. Hit for real twice on 2026-08-01, once while
  verifying a sabotage, and it is the same hazard as the compile-failure note below with a different
  cause: the shell, not the sabotage. Build through PowerShell (`.\build.bat`, then check
  `$LASTEXITCODE`) and confirm `(Get-Item build\newtpad.exe).LastWriteTime` moved before believing any
  test result.
- **Nine modes have been caught printing `FAIL` and exiting 0, all on 2026-08-01**, in three rounds:
  `menutest` and `settingstest`; then `mdtest`; then `linktest`, `mdviewtest`, `splittest`,
  `mdfencetest`, `mdtabletest` and `mdperftest`. All nine are fixed. `mdtest` is the one that cost
  something: it went from `0 failures` to `20 failures` between two commits on the paragraph-join
  branch and the branch stayed green to every sweep that read exit codes.
  **The sweep is clean as of 2026-08-02 (v0.55.0, HANDOFF §6bv).** All 60 route through `mode_done`
  now and `modeguardtest` fails if a new mode does not — **run it first in every sweep.** What is
  worth keeping from the old text is the method, because it is still the only way to trust a mode:
  sabotage something the mode covers, rebuild (confirm the build's exit code — a sabotage that fails
  to compile runs the stale exe and prints `0 failures`), run the mode, read its exit code.
  **`menuseam`, `drawcount` and `jsonperf` legitimately exit 0 whatever they find**, because they are
  falsifiers and measurements rather than pass/fail tests. `menuseam`'s answer moved 14/14 → 12/12
  under a sabotage with the exit code unchanged throughout, so sweep those three by diffing their
  printed line. Check for that shape before adding a guard to a mode.
- **Read the mode's OUTPUT, not just its exit code — a sabotage judged on the exit code alone can
  invent debt that does not exist.** On 2026-08-01 a reviewer deleted a real guard in
  `md_table_bounds`, read `mdtabletest`'s exit code, saw 0, and recorded "this guard is not covered"
  in HANDOFF §5 as *verified*. The assertion covering it had existed since 2026-07-25 and **was
  printing `FAIL` the whole time** — the mode simply had no `os.exit` yet. Reproduced in a worktree
  at that commit (§6bw). The false item then sat in the debt register for two days. Exit codes work
  now, but the habit is the durable part: a sabotage is confirmed by the FAIL line you can read, not
  by an integer.
- **An exit code cannot fail on an assertion nobody counted, and that is a separate bug from a
  missing exit code** — they look identical from outside the process. The 2026-08-01 scan counted
  modes with no `os.exit` and so found 60; the pass that fixed them found **four more where the
  assertion itself was decorative**, including `sehtest`, which printed whether the SEH guard caught
  a real page fault and never looked at the bool. When auditing a mode, ask both questions: does a
  failure reach the counter, and does the counter reach the exit? A helper that prints without taking
  the counter by pointer (`chk :: proc(got, want: int, …)`) is the tell.
- **`drawcount` is safe to run as of batch 8** — `newtpad drawcount <file>` renders offscreen (no
  window, no message pump), prints its numbers and exits, and a bare `newtpad drawcount` prints
  usage. **The old rule here was right to forbid it but wrong about why**, and the difference is the
  useful part: measured under a watchdog before the change, the windowed `drawcount <file>` **exited
  in 0.3 s** — it opened a visible window whose DPI and mouse position moved the reading, which is
  reason enough not to trust it, but it did not hang. What hung past 20 s was **bare `drawcount`
  with no path**, falling through to the real GUI. So the hazard was never this mode; it was the
  missing-argument fall-through, which is the trap the rest of this bullet describes. **As of
  2026-12-09 (v0.96.0, HANDOFF §6dj) a debug exe refuses it before any arm runs:** if `os.args[1]`
  names a mode (or `os.args[2]` a `<file> <mode>` one) and the argument count is below that arm's
  `len(os.args) > N` guard, it prints the mode's usage line and exits 2; if `os.args[1]` is not an
  existing path and looks like a mode name (ends in `test`, or within two edits of a real one) but no
  arm answers to it, it prints "unknown test mode" and exits 2. The arms are read from
  `test_modes.odin`'s own text (`#load`), so the table cannot go stale, and `modeguardtest` fails on
  a guarded arm with no `MODE_USAGE` line, on a guard written in a form the pre-check cannot read,
  and — by running the exe as a child — on a short or mistyped mode that does not exit 2 within 2 s.
  It happened three times on 2026-12-09, twice with a window on the owner's screen. **A fourth
  time on 2026-12-12 (HANDOFF §6eq):** a helper joined three mode names with commas into ONE
  argument, which the "looks like a mode" test did not read as a mode. As of v0.130.0 (§6er) the
  argument is cut into tokens, case is ignored, an unknown option (`--hidden`) and an unknown mode
  after a file are refused too, and `modeguardtest` runs its child cases only when every pure
  decision is right, so a sabotage of the guard cannot open a window. **Pass one mode name per
  run, and check it against `test_modes.odin` first.** **What it does
  not cover:** an exe built before it (a stale or a *release* exe — the trap below), an arm whose
  arity check lives inside its body instead of on the arm line, and a misspelling more than two edits
  away that does not end in `test`. So the rest of this bullet still applies. `keytest` used to take `<path> <mode>`, two
  arguments, and with only one it fell through to opening the real GUI window and hung; it takes either
  form now (see the bullet above). **`edittest` and `seltest` still do it when their two arguments are
  in the wrong order** — the path comes FIRST — and that cost a ten-minute timeout once. Any
  file-argument mode can do this; check the argument order in `test_modes.odin` before running one.
- **A test mode can grow a stack overflow.** The trigger is total per-procedure frame size, not a
  sibling count — it is not "three or more inline blocks." `test_mode_dispatch` is one enormous
  procedure with an already-large frame; a callee that holds two `App` structs live at once
  (inline, or via a local proc that itself calls another local proc without returning first) adds
  its own full frame on top of that, and `blocktest` has hit a real `STATUS_STACK_OVERFLOW` twice
  this way — the same two `App`s, called one at a time from separate local procs, did not overflow.
  Pull each new case into its own local proc, and keep each proc to one `App`/`Document` at a time;
  the existing `block_test_*` procs are that pattern. `build.bat` now also raises the thread stack
  to 8 MB via `-extra-linker-flags:"/STACK:8388608"`, so this is a higher ceiling, not just a
  comment convention — but it is still a ceiling, not an excuse to stop watching frame size.
- **`Select-String "FAIL"` is case-insensitive** and happily matches "0 failures" in a passing
  summary. Use `-CaseSensitive`.
- **The sweep is a script now: `.\tools\sweep.ps1`** (HANDOFF §6dk). It finds every one-argument
  mode in `test_modes.odin` itself, runs the two-argument ones with their arity, greps `FAIL` with
  the exit code, and runs `python tools\drive\selftest.py` (hidden) last. Every headless mode runs
  on the virtual clipboard since v0.97.0, and `mode_done` fails a mode that reached
  `OpenClipboard`. **Do not use `GetClipboardSequenceNumber` as the proof on Wyatt's machine** —
  something there moves it about once a second with nothing of ours running; the sweep logs it as
  a cross-check only. **Never add `clipboardrealtest` to a sweep**: it writes the owner's real
  clipboard by design and runs only when he asks. A hand-typed mode list is how §7's modes went
  unrun before.
- **Sweep HANDOFF §7's list, not the shorter one your batch plan wrote down.** A plan naturally names
  the modes it expects to touch; the sweep has to cover the modes the *change* can reach, and those
  are not the same set. `hscrolltest` owns the `ro_surface_swallows` latch enumeration — the exact
  seam that broke the dropdown scrollbar drag — and it was not in the ten-mode list carried through
  the v0.51–v0.53 batch, so it went unrun for two releases while every sweep reported clean
  (2026-08-02, §6bu). It was in §7 the whole time.
- **A `#assert` guards the invariant it names, which may not be the invariant you need.**
  `hscrolltest` has `#assert(size_of(Drag_Latches) == N)` so a new *field* cannot go untested — and
  it did not fire when a new drag latch was added as `app.menu.scroll_drag` **outside** the struct.
  "Every field is tested" is not "every cross-frame drag latch is a field." When a guard does not
  fire for a bug in its own subject area, ask which of the two invariants it actually encodes.
- **"It exited" means the PROCESS is gone, not that `main` returned.** The owner's Newtpad wrote
  "Newtpad exiting", saved its session, and stayed as a process for 21 hours, hung after `main`
  in a DLL detach; its hidden window then took every later start (HANDOFF §6es, 2026-12-12). Every
  shutdown test before that read the log, the session file or a pipe closing, and all of them
  were true for the ghost. A test about exit holds a handle to the process and waits on it
  (`tools\drive\exittest.py`). And when a ghost is found: **take a dump before you end it**
  (`procdump -ma <pid>`). The evidence of that one is gone.

**Shell**

- Bash heredocs mangle backslashes here. For file content, write with the `Write` tool or splice via
  a scratchpad file — don't build Windows paths inside a heredoc.
- PowerShell 5.1's `Get-Content -Raw` decodes UTF-8 as ANSI. It has already corrupted every em dash
  in HANDOFF.md once. Pass the encoding explicitly, or use the `Read` tool.
- **PowerShell 5.1 decodes a BOM-less `.ps1` as ANSI too** — so a non-ASCII character written into a
  script by the `Write`/`Edit` tools is already mojibake by the time the script runs, before any
  command sees it. An em dash in `release.ps1`'s notes string shipped as `â€"` into the published
  v0.13.0 release notes. Keep script string literals ASCII, or save the script with a BOM. **Reading
  the command's output back in the console does not catch this** — the console mangles it the same
  way, so it looks correct. Dump the bytes of what actually landed.
- PowerShell 5.1 has no `&&`, no `||`, no ternary, no `?.`. Use `; if ($?) { }`.
- **PowerShell 5.1 re-parses quotes when passing arguments to a native command**, so a `"` inside a
  here-string reaches `git commit -m` as an argument break — the tail of the message then arrives as
  a pathspec and the commit fails. Write the message to a file and use `git commit -F`.
- **`install.ps1` cannot complete after a version bump — use `install.ps1 -SkipBuild`.** Hit on
  2026-08-04. `build.bat release` enters `:msvc_artifacts`, whose `vswhere` line prints a *harmless*
  `'vswhere.exe' is not recognized` to stderr (build.bat's own comment at line 74 explains why: the
  sub-shell re-parses the `(x86)` in the path, and `VSPATH` still resolves). `install.ps1` sets
  `$ErrorActionPreference = 'Stop'`, PowerShell 5.1 wraps that stderr line in an ErrorRecord, and the
  install dies at "Building release..." having installed nothing. **The build itself succeeded every
  time.** Run `.\build.bat release` yourself, confirm the exe's `LastWriteTime` moved, then
  `.\install.ps1 -SkipBuild`. Same family as the `release.ps1` trap below, and the same tell: a
  native command's stderr is not a failure. **Do not "fix" it by reaching for `-Force`** — that flag
  hard-kills a running Newtpad and skips the hot-exit session write.
- **Never pipe `.\release.ps1` (or any script that runs `git push`) through `2>&1`.** PowerShell 5.1
  wraps each stderr line from a native command in an ErrorRecord, and `git push` writes its progress
  there — so with the script's `$ErrorActionPreference = 'Stop'` the push "fails" and the script
  aborts *after* tagging and pushing the branch but *before* pushing the tag and creating the
  Release. Recovering means pushing the tag and running `gh release create` by hand, and
  `release.ps1` cannot simply be re-run because it refuses an existing tag. Run it bare.
- **The `Write`/`Edit` tools can silently rewrite a whole file from CRLF to LF.** It happened twice
  on one branch. `.gitattributes` normalizes storage so nothing corrupts, but the working tree ends up
  inconsistent and the diff balloons. Check `git diff --stat` before committing and confirm the line
  count matches what you actually changed.
- Bash working directory persists between calls; shell variables do not.

**Git**

- **Commits, merges, tags and PR bodies are authored solely by Wyatt Guethlein.** Never
  `Co-Authored-By: Claude`, never "Generated with Claude Code", never a robot emoji, never any other
  AI attribution. `.claude/settings.json` sets `includeCoAuthoredBy: false` — do not override it.
  This applies to every subagent you dispatch; put it in their prompt.
- Interactive rebase works here only through `GIT_SEQUENCE_EDITOR` / `GIT_EDITOR`; the `-i` flag has
  no terminal to open.
- Commit in logical, incremental units. The history should read like a person building the project.

**Editing Odin source from a shell**

Both of these cost several failed builds in one session (2026-09-03) and neither is guessable.

- **A `\n` inside a bash heredoc does not survive.** Writing an Odin string literal such as
  `src := "***\n"` through a `python - <<'PY'` heredoc — even a quoted one — arrives as a REAL
  newline, which is a `Syntax Error: Invalid string literal` and an unterminated string. It happened
  four times before the pattern was recognized, twice producing a broken file that then had to be
  found by eye. **Anything containing a backslash escape goes through the Edit/Write tool, not a
  heredoc.** The failure is silent at write time and only shows up at the compiler.
- **The tree has MIXED line endings.** `src/program/markdown.odin` and `test_modes.odin` are CRLF;
  `src/program/settings.odin` is LF. A script that matches on `"...\n"` therefore finds nothing in
  half the files and reports a missing anchor, which reads as "the code moved" rather than "the
  newline is wrong". `cat -A` in Git Bash normalizes the endings and will tell you the file is LF
  when it is not — read the bytes in Python if it matters. Detect per file
  (`NL = '\r\n' if '\r\n' in s else '\n'`) or, better, use the Edit tool, which handles it.

**The live driver (`tools/drive`, HANDOFF §6dg)**

The owner is often using this machine — a game on the main monitor, his installed Newtpad as his
editor — while an agent drives a debug build. Each of these put, or nearly put, something on his
screen.

- **Never drive or "test" a release exe, and never run a mode against an exe you have not just
  built.** A mode name the exe does not know falls through to `case:` and the real, visible GUI
  (a debug exe from v0.96.0 on refuses a mode-like name it does not know, exit 2; an older one, or
  a release exe, has no such check). On 2026-12-09 a sabotage run launched `build\newtpad.exe` by a *relative* path from a .NET
  `ProcessStartInfo`; .NET resolves relative paths against `[Environment]::CurrentDirectory`, which
  was the **main checkout**, not the worktree PowerShell was sitting in. That exe was v0.92.0 with
  no `drivetest`, so a visible Newtpad window sat on the desktop for 60 s until the harness killed
  it. **Pass absolute exe paths to anything that starts a process, and to `[IO.File]`** — the same
  resolution wrote an empty `drive.odin` into the main checkout in the same session.
- **Both test runners are hidden by default:** `newtpad drivetest` and
  `python tools\drive\selftest.py`. Only `--visible` shows a window (at 2560,32, never activated).
  Do not pass it while the owner is gaming.
- **Strays:** a driven instance exits on `--idle-exit` (900 s) or when `--parent-pid` dies, but a
  killed harness can still leave one. Finish every session with
  `python tools\drive\newtpad_drive.py kill-all` (it only touches `newtpad.exe` processes whose
  image is under `%TEMP%\newtpad-drive`) and check `list` is empty.
- **A sabotage script must refuse to sabotage twice.** Applying the same sabotage twice saved the
  already-sabotaged file as the "original", and the restore then put the sabotage back. Keep the
  saved originals until restore, refuse an apply over an existing save, and grep for the sabotage
  marker after every restore.
- **A driven click must span frames; a one-frame click is not a real click.** Until §6en every
  driven click put the press and the release in the same frame, so no test ever showed the product
  a HELD button. The footer shipped dead over a table grid, Read and Split (a read-only swallow
  with no bottom bound ate the held press before the footer saw it), and every seam test passed.
  `click` now holds the button `hold` frames (default 1). Use `--same-frame` only to compare with
  the old shape, and run `realclicktest.py` when a change touches input routing.
- **A refused key is a stop, not a step.** `key escape` (the name is `esc`) came back as a quiet
  `ok:false`, the script went on, and the "bug" it then reported was a flyout it never closed.
  `nd.send` now raises on `bad_chord` and the CLI exits 1. Check every reply's `ok` in a
  hand-written script anyway.

**Signing**

- **Never handle a code-signing certificate password.** Signing is blocked on Wyatt purchasing a
  certificate; build the pipeline signing-*ready* and stop there.

---

## 7. Where to look first in a new session

**As of 2026-08-05 the live work is the UI rework, which is now a V1 gate. Start at
[docs/ui-spec-gaps/README.md](ui-spec-gaps/README.md)** — current as of v0.85.0, it carries the state,
the six named exceptions to "mockup wins", the reading order, the next action, and the traps this work
has hit. Then **HANDOFF §6cm-z**, the session handoff for v0.74.0 → v0.85.0, which is the five-minute
version of the twelve batch entries §6cn–§6cy that follow it.

**§6 of this file bit four times in that session.** Read it as a checklist, not as background. The two
that cost the most:

- *"Sweep HANDOFF §7's list, not the shorter one your batch plan wrote down"* — `gutterseamtest` and
  `rulestest` both went red for releases, the second for nine, over a label change nobody would have
  listed a mode for.
- A **silent** mode is not a passing mode: a release build is GUI-subsystem and prints nothing, and a
  stray `newtpad` holding the exe makes a "rebuild" test the old binary.

And one rule that session added, from four separate instances: **an assertion with slack is one that
something eventually drifts into.** A 1px centering tolerance that admitted the defect it was written
for; a gap check that reduced to `trow <= trow * 1.5`; a probe that measured glyph ink instead of the
fill it named; and "label and chord sit inside the box", which absorbed a 6px drift. **Where a value is
derivable, assert the value, not a bound.**

Then the standing list:

1. [HANDOFF.md](../HANDOFF.md) §6u — the batch plan and the decisions taken with Wyatt.
2. HANDOFF.md's last `§6<letter>` — what shipped most recently and what it owes.
3. HANDOFF.md §5 — the live debt register.
4. [CLAUDE.md](../CLAUDE.md) — locked decisions and hard engineering rules. Note the "as-built
   caveat" markers: several rows describe intent, not code, and say so.
5. This file.
