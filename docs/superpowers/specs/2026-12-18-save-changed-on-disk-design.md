# Save asks before it overwrites a file that changed on disk

2026-12-18. Fixes the one open CRITICAL item in `docs/reported-bugs.md` (open since the 2026-08-04
audit). Ships as v0.142.1.

## The bug

`Ctrl+S` calls `save_request` (`commands.odin`), which checks `src_damaged` and the encoding, then
writes. It never looks at the file on disk:

1. **It does not read `doc.disk_changed`.** The watcher sets that flag when a file changes under a tab
   with unsaved edits (`doc_merge_disk_change`, `tail.odin`). The status bar shows
   `[CHANGED ON DISK ...]`, and then Save writes over the other program's version and
   `doc_save_err` clears the flag.
2. **It does not stat the file.** The watcher polls about once a second. A change inside that window
   is not known to the tab at all, on a dirty tab or a clean one.

Both end the same way: another program's bytes are gone with no question.

## Decisions (Wyatt, 2026-12-18)

| # | Decision |
|---|---|
| D1 | The question has three buttons: **Save as… / Save over it / Cancel**, the same as `.Save_Damaged`. Focus starts on Save as. Reload stays in the File menu. |
| D2 | **A changed timestamp with the same bytes does not ask**, where Newtpad can prove the bytes are the same (files below 16 MB). Larger files ask on any timestamp or size change. |
| D3 | **A deleted file does not ask.** Save writes it back, as today. Nothing is overwritten. |
| D4 | Medium loop: spec, plan, one implementer, one reviewer, sabotage, HANDOFF, release. |

## Design

### One new stage in `save_request`

Order of the stages: `src_damaged` (exists), **changed on disk (new)**, lossy encoding (exists),
write.

The new stage runs only when the save goes onto the document's own file
(`doc.path != "" && save_same_path(path, doc.path)`). Save As to another path is not checked: the
system dialog already asked about that file.

```
now := plat.file_stamp(path)                      // stat NOW, on the UI thread
if !now.ok                      -> no question (D3: the file is gone or cannot be read)
changed := doc.disk_changed || !plat.file_stamp_same(now, doc.disk_stamp)
if !changed                     -> no question
if now matches doc.save_over    -> no question (the user already agreed to overwrite THIS version)
if save_disk_same_bytes(doc, now) -> no question; doc.disk_stamp = now; doc.disk_changed = false
else                            -> question_ask(.Save_Changed), return .Asked
```

Notes:

- The check runs for a clean tab too. A clean tab whose file changed inside the poll window would
  write its old text over the new file.
- The stat is synchronous. That is acceptable: the write that follows opens the same path and would
  block on the same dead share. No new blocking point is added to a path that did not touch the file.
- `file_stamp` gives no file ID, and `file_stamp_same` already treats an unknown ID as "cannot tell".
  Do not compare stamps with `==`.
- A stamp that was not ok (the file was missing or unreachable) and is ok now is a change. Somebody
  put a file there.

### The byte witness (D2)

The tab does not keep "the bytes on disk as last seen" once it has been saved and edited again, so
the witness is a hash, not a compare against the buffer.

New fields on `Document` (zero is "unknown", which is the safe value):

| Field | Meaning |
|---|---|
| `disk_hash: u64`, `disk_hash_size: i64`, `disk_hash_ok: bool` | A 64-bit hash and the length of the raw file bytes (BOM included, before decoding) as Newtpad last read or wrote them. |
| `save_over: plat.File_Stamp` | The disk version the user agreed to overwrite. |

Where the witness is set:

| Event | Witness |
|---|---|
| `doc_open` of a private-copy file (below `FILE_SOURCE_THRESHOLD`) | hash of the raw bytes read |
| `doc_save_err` success | hash accumulated over the bytes handed to `atomic_write` (BOM first), any size |
| `doc_reload` / `doc_reload_forced` | whatever the fresh `doc_open` produced. Verify that the swap carries the fields. |
| `doc_absorb_append` | `disk_hash_ok = false` (keep it simple; an absorbed log then asks on a stamp change) |
| file-source documents, a tab restored from a session backup, `doc_from_content` | unknown |

`save_disk_same_bytes(doc, now)` returns true only when all of these hold: `doc.disk_hash_ok`,
`now.size == doc.disk_hash_size`, `now.size < plat.FILE_SOURCE_THRESHOLD`, `plat.file_read_all`
succeeds with exactly that many bytes, and the hash is equal. Every other case returns false (ask).
A guard whose unknown case is its unsafe case is not a guard.

The hash must be a streaming one so the save can feed it chunk by chunk. Use
`core:hash/xxhash` XXH3-64 streaming if it adds little to the exe (measure the release exe before and
after and report the delta); otherwise the existing `base.fnv64`. Put the choice behind two small
procedures in one place so open, save and the check cannot use different hashes.

### The question

`Question_Kind.Save_Changed`, modeled on `.Save_Damaged` in every table that lists kinds
(`question_view`, the driver's oracle mapping, `question_run`, and the kind lists in
`test_question.odin`).

- Title: `"<name> changed on disk"`
- Body: `"Another program changed this file on disk. Save to a new file, or save over the changed one?"`
  (review round 1: it was "after Newtpad read it", but the question is also asked after Newtpad
  wrote the file)
- Buttons: `{"Save as…", "Save over it", "Cancel"}`, roles `{.Primary, .Other, .Cancel}`, keys
  `{'a','o','c'}`, destructive `{false, true, false}`, `focus = 0`, `esc = .Cancel`.
- The question carries the stamp it asked about (`now`).

Continuations in `question_run`:

| Answer | Action |
|---|---|
| Primary (Save as…) | The save dialog, then `save_request(app, d, np, w, q.after)`. The same file picked again asks again. |
| Other (Save over it) | `d.save_over = q.stamp`, then `save_request(app, d, question_save_path(q, d), w, q.after, skip_damaged = true)`. No `skip_changed` flag: the stage runs again, stats again, and passes only if the disk is still the version the user saw. If the file changed again while the question was open, it is asked again. |
| Cancel | Nothing. The tab stays modified and `disk_changed` stays set. |

`save_over` matches when `now.ok`, and mtime and size are equal. It is cleared (zeroed) by a
successful save and by a reload. It is not cleared by a failed save: the user agreed to overwrite
that version, and a retry must not ask again.

`.Save_Damaged` answered "Save over it" has already asked about the changed file: its continuation
sets `d.save_over = plat.file_stamp(d.path)` before it calls `save_request`, so the user does not get
two questions about one fact.

The lossy-encoding continuations need no change. They re-enter `save_request`, and the new stage
checks the disk again by itself.

### What does not change

- `doc_save_err` still clears `disk_changed` on success. That is now correct: the user answered.
- The status-bar text.
- The watcher. It still sets `disk_changed` on a stamp change alone, so the status bar can warn about
  a change that the save then finds to be the same bytes. Owed, not in this batch: run the byte
  witness in `doc_merge_disk_change` too.
- The window between the check and the atomic commit (milliseconds) stays open. No design without a
  lock on the file closes it, and Newtpad never locks the user's file.

## Tests

A new headless mode `savechangedtest` (one argument, sweepable, scratch session required), driving
`save_request`, `doc_merge_disk_change` and `question_run` on real files in a temp folder. Each case
asserts the bytes on disk, not only the return value.

| # | Case | Must see |
|---|---|---|
| 1 | Dirty tab; file rewritten with a different size; no watcher pass | `.Asked`, head is `.Save_Changed`, disk still holds theirs |
| 2 | Dirty tab; file rewritten; `doc_merge_disk_change` ran (stamp now equal, `disk_changed` set) | `.Asked` |
| 3 | Dirty tab; file rewritten with the **same size**, different bytes, different mtime | `.Asked` |
| 4 | Dirty tab; the same bytes written again with a different mtime | `.Saved`, no question, disk holds the edit, `disk_changed` false |
| 5 | Dirty tab; file deleted | `.Saved`, no question, the file exists again |
| 6 | Each answer to case 1: Save as / Save over it / Cancel / Esc | new file + theirs kept / edit on disk / theirs kept and tab still modified and `disk_changed` still set |
| 7 | "Save over it", but the file is rewritten again between the question and the answer | asked a second time; disk holds the second rewrite |
| 8 | Save As to another path while the tab's own file changed | `.Saved`, no question |
| 9 | Save, edit, then (a) same bytes re-written with a new mtime: `.Saved`; (b) a different rewrite: `.Asked` | proves the witness set by the save |
| 10 | Clean tab; file rewritten inside the poll window; save | `.Asked` |
| 11 | CP1252 tab that is also lossy, file changed | `.Save_Changed` once, then `.Lossy_Encoding` once, then written |
| 12 | `.Save_Damaged` answered "Save over it" on a tab whose file also changed | one question only |
| 13 | A document with no witness (`doc_from_content` with a path and a stamp), same bytes, new mtime | `.Asked` (unknown is "ask") |

**Fixture trap:** cases 3, 4 and 9a need an mtime that really differs from the stamp the tab holds.
Assert in the test that it does (`!file_stamp_same(...)`) before the save, or the case cannot fail.
Set the time explicitly rather than sleeping if a helper exists.

Also: add `.Save_Changed` to the kind lists in `questiontest` (Esc is Cancel, the default loses no
data, no destructive letter is W or S).

### Sabotage (each must turn a named case red; quote the FAIL line)

| Sabotage | Must fail |
|---|---|
| Drop the stat (use `doc.disk_changed` alone) | 1, 10 |
| Drop the `doc.disk_changed` read (stat compare alone) | 2 |
| `save_disk_same_bytes` always true | 3 |
| `save_disk_same_bytes` always false | 4, 9a |
| Ask when `!now.ok` | 5 |
| "Save over it" passes without the stamp match (ignore `save_over`'s stamp, always pass) | 7 |
| "Save over it" does not set `save_over` | 6 (asks forever) |
| No witness set in `doc_save_err` | 9a |
| Check runs for Save As to another path | 8 |
| `.Save_Damaged` continuation does not set `save_over` | 12 |

Check the build's exit code before each sabotage run: a sabotage that does not compile runs the stale
exe and prints `0 failures`.

## Review round 1

The review found the first version correct against this spec, and found the same data loss by three
other routes. Each is fixed on this branch, with its own cases in `savechangedtest`.

1. **A torn-off dirty tab.** The new window built it from content and took a fresh stat, with
   `disk_changed` false, so a change the old window knew about (or one inside its poll window) was
   gone and Ctrl+S overwrote. The handover (format 2) now carries the stamp, `disk_changed`,
   `disk_gone` and the byte witness as plain numbers; `doc_from_handover` is the one construction
   for main.odin and the test. `save_over` never travels. A format-1 handover reads as nothing
   known (stamp not ok, no witness), which asks. A clean tab still reopens from the file.
2. **A restored tab whose file was gone at exit.** `session_restore_stamp` adopted the live stat
   for a record that was not ok, so a file created there while Newtpad was closed was overwritten.
   The stamp now stays not ok: the stage asks, the watcher reports it, and a file that is still
   gone is written back with no question (D3).
3. **A stat that fails for a file that exists** (access denied, delete pending, a share error) was
   read as "gone". `plat.file_stamp_why` gives the class; only not-found skips the question. Any
   other failure asks, and "Save over it" agrees to overwrite while the stat still fails that way
   (`save_over_unreadable`); a file that became readable and different in between is asked about
   again. The same for `.Save_Damaged`'s continuation.
4. **Wording.** The body no longer says "after Newtpad read it".

## Docs to change in the same branch

- `docs/reported-bugs.md`: delete the CRITICAL row.
- `docs/features.md` line ~77: remove "*Limit:* `Ctrl+S` does not ask" and describe the question.
- `HANDOFF.md`: a new `§6fe` entry; "Where things stand" item 0 removed, newest-entry pointer updated.
- `src/program/version.odin`: 0.142.1.
