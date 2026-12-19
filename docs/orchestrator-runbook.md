# Orchestrator runbook

How a Claude session runs Newtpad work through subagents. First written 2026-12-13 for the hand-over
from Fable to Opus (it lived in the ignored `.superpowers/` folder); moved here and rewritten
2026-12-18 so a fresh clone has it. **Read HANDOFF.md "Where things stand" first**: it has the
current state and the open-work table. This file is the *how*.

## Roles

Wyatt directs. The orchestrator session briefs subagents, reviews their work, merges, tests,
releases, installs, and reports. Subagents use model `opus` with `isolation: worktree`.
At most 3 agents at once. Never two agents on the same files.

## Rules that are easy to break

- **Messages to Wyatt:** ASD-STE100 Simplified Technical English. Put the outcome first, use tables
  for parallel items, use no em-dashes, use American English. Open questions and pictures go in ONE
  report file (`docs/ui-redesign/decisions/`), never as loose pictures. When he is on his phone,
  `AskUserQuestion` works.
- **Ask before substantial work** (2–4 decisions that change the outcome). Small fixes may go ahead.
- **Git:** commits by Wyatt's configured git user only. NO Co-Authored-By and no AI attribution.
  Subjects are imperative and under ~65 chars.
- **Never touch** his running Newtpad, `%APPDATA%\Newtpad`, or `%LOCALAPPDATA%\Newtpad` (except the
  install copy when no real Newtpad runs). Never touch his Obsidian vault "Main" or
  `%APPDATA%\obsidian`. Never read, copy or print anything in `%USERPROFILE%\.newtpad-release\`
  except through `tools\sign` and `release.ps1`.
- **Test windows:** hidden, no real mouse or keyboard input, no focus steal. No network traffic from
  tests to any machine but this one.
- Never run `newtpad.exe` with an argument that is not ONE known mode name. The known exceptions are
  `updatetest live` and `updateapplytest hold`.
- **Product constraints:** no WebView2. "No AI" positioning (the live driver and MCP stay test-only).
  Pricing text never says "one-time".
- **Always push and release** each version, and install after each merge if no real Newtpad runs.
- **Version numbers:** use the last number for most work, the middle number only for a new feature area
  or a redesign, and 1.0.0 for the first sale (development-loop.md "Version bump"). Parallel branches
  take the next free number at merge.
- The full `realclicktest` (~2.5 h) is NOT run before a release (Wyatt, 2026-12-13: "we can skip 3hr
  tests"). Run it only when click handling changed a lot, and say so.

## Briefing a subagent

Give it: the goal; the files and the HANDOFF section number it writes (`§6<next letter>`); the
version; what it must not touch (other agents' files, the keys, the real Newtpad); "do not push,
merge, tag, release or install"; the checks to run (`odin test`, targeted modes, `tools\sweep.ps1`,
`seamtest`); sabotage of each new test with the FAIL line quoted; and "hand back with commits,
checks, sizes, open questions". Tell it to use Python with `encoding="utf-8"` or the Edit tool for
file edits, and never PowerShell `Get-Content`/`Set-Content` on source. Tell it never to run
`newtpad_drive.py kill-all`.

**A subagent's report is a claim.** Run the checks yourself on the merged tree.

**Risky work** (security, threads, data paths, keys, the updater): before the merge, spawn a read-only
`devils-advocate` review of the branch diff. Fix the findings on the branch (send them back to the
agent that wrote it), then merge.

## The merge loop (one branch = one version)

```powershell
cd E:\Code\Newtpad
git merge --no-ff --no-commit <branch>
# conflicts: version.odin -> take the higher version; HANDOFF.md -> keep both sides
.\build.bat *> $null; "build $LASTEXITCODE"
$env:NEWTPAD_SESSION_DIR = "$env:TEMP\newtpad-merge-sess"; New-Item -ItemType Directory -Force $env:NEWTPAD_SESSION_DIR | Out-Null
# targeted modes, one per line:  & .\build\newtpad.exe <mode> 2>&1 | Select-Object -Last 1
powershell -NoProfile -ExecutionPolicy Bypass -File tools\sweep.ps1 -Root E:\Code\Newtpad [-Parity] -Out "$env:TEMP\sweep-N"
#   run it in the background; ~6 min without -Parity, ~22 min with it; need "TOTAL ... red=0"
python tools\drive\seamtest.py          # ~5 min, "all ok"
git commit -q -m "Merge <what> (vX.Y.Z)"
$ErrorActionPreference = 'Continue'
.\release.ps1 2>&1 | ForEach-Object { "$_" }   # builds release, signs the .sig, keeps the PDB, tags, pushes, creates the GitHub release
$real = Get-Process newtpad -ErrorAction SilentlyContinue | Where-Object { $_.Path -like "$env:LOCALAPPDATA\Newtpad\*" }
if ($real) { "REAL NEWTPAD RUNNING - not installed" } else { Copy-Item build\newtpad.exe "$env:LOCALAPPDATA\Newtpad\newtpad.exe" -Force }
.\build.bat *> $null                     # back to the debug exe (tests and the driver need it)
git worktree unlock .claude\worktrees\<agent>; git worktree remove --force .claude\worktrees\<agent>; git worktree prune; git branch -d <branch>
```

Notes on the loop:

- **Do not redirect `release.ps1` with `*>` or `2>&1` into a file under `$ErrorActionPreference =
  'Stop'`.** git writes normal messages to stderr; v0.139.0 and v0.140.0 stopped after the tag and were
  finished by hand. `release.ps1` itself now judges its pushes by exit code (749ab65).
- `release.ps1` refuses a dirty tree. A local report file (for example a rendered `.html`) goes in
  `.git\info\exclude`, not in a commit.
- If the merged tree is byte-identical to the tree the agent tested (main did not move), its full
  sweep and seamtest results hold; run only targeted modes. Say so in the report.
- **Sweep reds:** first check whether another session ran driven tests or a parity run at the same
  time. Timing budgets (findtest, langfuzztest, mdperftest) miss under load; rerun alone. A red that
  stays red alone is a real failure.
- If the ghost-process problem returns (Newtpad does not open), do NOT end the process: take a dump
  first (`procdump -ma <pid>`), see HANDOFF §6es.

## Release artifacts

| Artifact | Where | Uploaded |
|---|---|---|
| `newtpad.exe` | GitHub Release asset | yes |
| `newtpad.exe.sig` | GitHub Release asset (the updater checks it) | yes |
| `newtpad.pdb` + a copy of exe and sig | `%USERPROFILE%\.newtpad-release\symbols\<tag>\` | **no** (it holds source paths) |

To read a crash dump: HANDOFF §6fa ("Crash-resolution proof") has the `cdb` commands.

## Selling a license (manual, beta volume)

```powershell
odin build tools\sign -collection:src=src -out:build\newtpad-sign.exe
build\newtpad-sign.exe license --name "Buyer Name" --order <Paddle order ID>   # renewal: add --date YYYY-MM-DD
build\newtpad-sign.exe revoked-lint src\program\license_revoked.txt           # before a release
```

The website, Paddle and email flow is being specified on branch `claude/spec-website-licensing-a9bfa1`.

## Where the history is

- `HANDOFF.md` §6 entries: what each batch built and why.
- `docs/ui-redesign/decisions/answers-*.md`: Wyatt's answers, verbatim where it matters.
- `.superpowers/sdd/progress.md` (ignored, local only): the orchestrator's dated status log.
