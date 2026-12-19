# Plan: Save asks before it overwrites a file that changed on disk

Spec: `docs/superpowers/specs/2026-12-18-save-changed-on-disk-design.md`. Branch
`fix/save-changed-on-disk`. Version 0.142.1. HANDOFF section `§6fe`.

One implementer, four commits, each of which builds (`odin check src/program -collection:src=src`).

## Task 1: the byte witness

Files: `src/program/doc.odin` (fields, `doc_open`, `doc_save_err`, `doc_reload_forced`,
`doc_absorb_append`), one small home for the two hash procedures.

1. Add `disk_hash`, `disk_hash_size`, `disk_hash_ok`, `save_over` to `Document`, next to
   `disk_stamp`.
2. Two procedures, one place: a streaming hash (begin / update / end, or seed-and-fold) and
   `disk_hash_bytes(b: []u8) -> u64` built on it.
3. `doc_open`: in the private-copy branch, hash the raw file bytes before any decode.
4. `doc_save_err`: fold every slice handed to `plat.atomic_write` into the hash; after the commit set
   the three witness fields (`disk_hash_size = written`) and zero `save_over`.
5. `doc_reload_forced`: make sure the swap from `fresh` carries the witness, and zero `save_over`.
6. `doc_absorb_append`: `disk_hash_ok = false` on success.
7. Measure the release exe size before and after (`build.bat release`), report the delta.

Commit: `Record a hash of the file as last read or written`

## Task 2: the stage and the question

Files: `src/program/commands.odin` (`save_request`, `save_disk_same_bytes`),
`src/program/question.odin` (`Question_Kind.Save_Changed`, `Question.stamp`, `question_view`, the
oracle mapping, `question_run`, the `.Save_Damaged` continuation), `src/program/drive.odin` only if
a kind table there needs the new kind.

Follow the spec's pseudo-code exactly, in the stage order damaged → changed → lossy.

Commit: `Ask before Save overwrites a file that changed on disk`

## Task 3: `savechangedtest` and the sabotage pass

Files: a new `src/program/test_savechanged.odin` (pattern: `test_question.odin`), the dispatch line in
`test_modes.odin`, the kind lists in `test_question.odin`, the mode list `tools\sweep.ps1` reads if
modes are listed by name.

The thirteen cases of the spec, then every row of the sabotage table. For each sabotage: edit,
`build.bat`, check the exit code, run `savechangedtest`, copy the FAIL line into the report, restore.

Commit: `Test Save against a file that changed on disk`

## Task 4: docs and version

`docs/reported-bugs.md`, `docs/features.md`, `HANDOFF.md` (`§6fe` + "Where things stand"),
`src/program/version.odin` → 0.142.1.

Commit: `Record the Save-over-changed-file fix (v0.142.1)`

## Checks before hand-back

```powershell
.\build.bat *> $null; "build $LASTEXITCODE"
odin test src\base -collection:src=src
$env:NEWTPAD_SESSION_DIR = "$env:TEMP\newtpad-savechanged-sess"; New-Item -ItemType Directory -Force $env:NEWTPAD_SESSION_DIR | Out-Null
& .\build\newtpad.exe savechangedtest 2>&1 | Select-Object -Last 3
& .\build\newtpad.exe questiontest 2>&1 | Select-Object -Last 1
& .\build\newtpad.exe pintest 2>&1 | Select-Object -Last 1
& .\build\newtpad.exe tailfollowtest 2>&1 | Select-Object -Last 1
powershell -NoProfile -ExecutionPolicy Bypass -File tools\sweep.ps1 -Root <worktree> -Out "$env:TEMP\sweep-savechanged"   # need "TOTAL ... red=0"
```
