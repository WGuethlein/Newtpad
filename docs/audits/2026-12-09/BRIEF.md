# Audit 2026-12-09 — shared brief for every audit agent

Wyatt asked for a full audit of Newtpad (v0.91.0): bugs, test-suite validity, code quality, the
product vision, competitor features, and whether Odin was the right language. You are one of ~13
agents working concurrently, each on one slice. An orchestrator will merge the reports, and an
independent verifier will re-derive every HIGH finding, so **be precise and be honest about what
you verified versus what you suspect.**

## Read first

- `CLAUDE.md` (locked decisions, hard engineering rules).
- `docs/development-loop.md` §4 (the two recurring bug shapes) and §6 (operational traps — the
  headless-mode argument-order traps WILL hang you if you skip this).
- `HANDOFF.md` is 9.4k lines. Do NOT read it whole. `grep -n '^## ' HANDOFF.md` for the index, then
  read only the sections relevant to your slice. §5 is the live debt register; §7 lists every
  headless test mode.
- `docs/audits/2026-08-04/` holds the previous full audit. Skim the file for your slice so you
  do not re-report what it found; say whether its findings were fixed.

## Hard rules

- **READ-ONLY on the source tree.** Do not edit anything under `src/`, do not edit HANDOFF/CLAUDE,
  do not commit, do not switch branches, do not stash. The only file you write is your report.
- **Do not run `build.bat` or `odin build`** (other agents share this checkout) unless your slice
  brief explicitly says you are the one agent allowed to. `odin check` and `odin test` are fine.
- A pre-built debug exe is at `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\newtpad-debug.exe`
  (built from HEAD today). You may run its headless modes to confirm a suspicion. Before you do:
  set `NEWTPAD_SESSION_DIR` to a fresh temp directory of your own (e.g.
  `$env:TEMP\newtpad-audit\<your-slice>\session`), check the mode's argument order in
  `src/program/test_modes.odin`, and always run with a timeout — a mode that misses its dispatch
  arm falls through to the real GUI window and hangs forever.
- **Never touch the running `newtpad.exe` process** (Wyatt's daily driver, PID varies) and never
  read or write `%APPDATA%\Newtpad`.
- Put scratch files (fixtures, scripts) under `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\<your-slice>\`.
- You may write throwaway Odin test files only in that scratch dir, never in the repo.

## What a finding looks like

For each one:

- **ID** (`<SLICE>-NN`), **severity**: CRITICAL (data loss / crash on common path), HIGH (wrong
  behaviour a user will hit), MEDIUM, LOW, NIT.
- **Status**: `VERIFIED` (you ran something or the code path is unambiguous and you traced it end to
  end) or `SUSPECTED` (plausible from reading; say what would confirm it).
- `file:line` references, the mechanism in 2–6 sentences, a concrete trigger (inputs/state → wrong
  result), a suggested fix direction, and **the test that would fail with the bug present**.
- Say if it is already in HANDOFF §5 (then mark `REGISTERED`, don't count it as new).

Hunt by name for the two recurring shapes:
- **Shape A** — a bounded/capped scan that returns a confident answer after truncation.
- **Shape B** — a correct function fed the wrong input or its result read in the wrong coordinate
  space; any widget whose draw, hit-test, hover and cursor do not share one `*_layout()`.

Prefer five real findings with evidence over thirty guesses. Do not pad. If your slice is clean in
some area, say so in one line — that is information too.

## Wyatt's known bugs from live use (root-cause the ones in your slice)

1. **Line numbers**: the gutter does not appear at the top of the document — only after scrolling;
   enabling it shifts the text; and when scrolled horizontally the text draws over the numbers.
2. **GitHub issue #1** — `ACCESS_VIOLATION` at `0x7ff7a2bbc234` in 0.91.0, never reproduced.
3. **Session restore**: opening a new window with previously opened tabs creates an extra tab that
   cannot be closed.
4. **Files are locked while open**, despite the "never lock the user's file" rule.
5. **Log refresh does not work**; when at the bottom of a growing file new lines do not appear
   (tail-follow).
6. **Features keyed on file extension**: a log or CSV saved as `.txt` gets no highlighting and the
   table view (Ctrl+T) is unavailable.
7. **Cannot copy from the markdown preview pane, nor from the Ctrl+L (filter) view.**

For a known bug in your slice, the root cause with `file:line` is the single most valuable thing
you can deliver. State the mechanism, why existing tests did not catch it, and the minimal fix.
Do not fix it.

## Requested features (context only — note anything in your slice that helps or blocks them)

- Right-click in the Ctrl+L filter view to inspect surrounding lines without losing the filter.
- A full right-click context menu.
- Markdown preview identical to Obsidian's, including code highlighting.
- More highlighting formats ("linting" in Wyatt's words = colouring, not checking) and a way for
  users to add their own.

## Deliverable

Write your report to `docs/audits/2026-12-09/<NN>-<slice>.md` (name given in your slice brief).
Structure: one-paragraph verdict → known-bug root causes → findings table (ID, severity, status,
one line) → finding details → what you did NOT cover. Then reply to the orchestrator with at most
250 words: the verdict, the count by severity, the top three findings by ID, and the report path.
