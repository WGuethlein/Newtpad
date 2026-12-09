# 06-platform: Win32, file IO, locking, renderer back end

Auditor slice 06. Read-only. The experiments were scratch PowerShell/P-Invoke probes that make the same calls as `file.odin`, plus one throwaway Odin program that imports `src:platform` and was built into the scratch dir (`C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\06-platform\`, see `out\` and `race\`). The checkout's build was not used, and nothing under `src/` was touched.

## Verdict

Known bug #4 is real and has one mechanism: **files of 16 MB or more stay memory-mapped for as long as the tab is open.** While the mapping exists, Windows refuses truncation and `CREATE_ALWAYS` rewrites by every other program with `ERROR_USER_MAPPED_FILE` (1224). This was measured: `[IO.File]::WriteAllText` fails, and so do `SetEndOfFile` and `TRUNCATE_EXISTING`. The "detach on change" escape hatch cannot fire, because the operation it waits for is the one the lock blocks. When a reload or a session restore opens such a file, it is mapped again.

Small files really are copied and closed. No handle stays open on them, but the read itself briefly holds a handle without `FILE_SHARE_DELETE`.

The worst finding is not the lock. It is that **any external rewrite that makes a UTF-8 file larger is treated as an append** (06-01). The tab then silently shows the old text with the tail of the new file spliced on. This happens on an ordinary path (another editor saves, `git checkout`), and a later save writes the mix to disk.

Known bug #5 has several detection-side causes, all traced:
- **Open/reload race:** the stamp is taken after the read. The race was measured.
- **Non-UTF-8 and BOM logs:** they take the reload path, which never follows the tail.
- **Symlinks:** the watcher never sees the target change.

The renderer back end checks out: atlas growth, device loss, DPI, long paths and streamed save all pass. `http.odin` is tight. Three findings from the 2026-08-04 audit are still unfixed.

## Known-bug root causes

### #4 — files locked while open (root cause VERIFIED)

**Mechanism**
1. **The large-file branch maps and keeps the mapping.** `src/platform/file.odin:187` mmaps when `n >= FILE_MMAP_THRESHOLD` (16 MB, `:29`) and the path is on a live `DRIVE_FIXED`. `:206-231` then keeps `fv.hmap` and `fv.view` open; only the file handle is closed. They are released only by `file_close` (`file.odin:842`), which is called from:
   - `doc_close` (`doc.odin:2429`)
   - `doc_recover_from_fault` (`doc.odin:2504`)
   - `doc_detach_mapping` (`doc.odin:3451`)
2. **`doc_detach_mapping` has exactly one caller:** the watcher merge at `main.odin:1544`. It runs only after `file_stamp` has *changed*.
3. **Truncate/rewrite never changes the file, so detach never runs.** Those operations fail with 1224 before anything changes, so there is no change to detect. The other program gets "a user-mapped section open" and Newtpad never learns about it.
4. **Re-opening maps again.** A reload of a large file re-maps it: `doc_reload_forced` → `doc_open` (`doc.odin:3523` → `:2212` → `file.odin:187`). So does session restore, and so does a tear-off, which is a second process. The detach is therefore undone as soon as a non-append change is handled.

**Measured** (probe in `out\probe-map.txt` / `out\probe-none.txt`). A holder process makes the exact `CreateFileW(share R|W|D)` → `CreateFileMappingW` → `MapViewOfFile` → `CloseHandle(file)` sequence. A second process then tries each operation:

| Operation by other process | No holder | Newtpad-style mapping held |
|---|---|---|
| append (`FILE_APPEND_DATA`) | OK | OK |
| overwrite in place | OK | OK |
| extend (`SetEndOfFile` larger) | OK | OK |
| **truncate (`SetEndOfFile` smaller)** | OK | **1224** |
| **`TRUNCATE_EXISTING` open** | OK | **1224** |
| **`CREATE_ALWAYS` rewrite** | OK | **1224** |
| **.NET `File.WriteAllText`** | OK | **"user-mapped section open"** |
| delete | OK | OK (Win11 POSIX delete semantics) |
| rename away | OK | OK |
| replace-by-rename (`MoveFileEx` over) | OK | OK |
| `ReplaceFileW` over | OK | OK |

The comment at `file.odin:4` ("delete + rename verified to work while mapped") is true. It omits truncate and rewrite, which are what copytruncate log rotation and most editors' saves do.

**Small files (< 16 MB)** are copied and closed: `os.read_entire_file` at `file.odin:188`. Its `open` uses `FILE_SHARE_READ|FILE_SHARE_WRITE` with **no `FILE_SHARE_DELETE`** (`odin/dist/core/os/file_windows.odin:104`). For the length of each read, a rename or delete by a rotating logger fails with a sharing violation. That is transient, but it repeats every second for logs that take the reload path (see 06-07). If Wyatt saw a lock on a file under 16 MB, this is the only Newtpad-side mechanism I found.

**Why tests missed it.** No test runs a second process against an open mapped document. `bench/` verified only delete and rename, the two operations that do succeed.

**Fix options**
1. **Never hold a mapping.** Back `original` with on-demand `ReadFile` reads through a bounded page cache, using short-lived share-everything handles, the same as `file_read_range`. No lock, no SEH class (a shrunk file gives a short read, not a fault), and it also retires bug #2's whole category. Cost: a thread-safe cache under `pt_view` readers, and per-read syscalls (amortised by caching 64 KB–1 MB blocks). **This is my recommendation.**
2. **Copy everything** (no mmap). Simple, no lock. But RAM equals file size, and opening multi-GB files is slow unless the copy streams on a worker while the viewport reads first.
3. **Keep mmap, detach proactively.** Copy to private memory on a worker right after open, then unmap. The lock shrinks to the copy window. Same RAM cost as option 2, but open stays instant.
4. **Keep mmap and also detach on reload/restore.** This only patches the re-map. The core lock from first open remains, so it is not a fix.

### #5 — tail-follow, detection side

**How detection works.** `watch.odin` polls `GetFileAttributesExW` (size + last-write FILETIME) once per second (`WATCH_INTERVAL_MS`, `:24`) for at most 64 tabs, with the active tab first. Any difference is reported.

**The stamp itself is not stale on local NTFS.** Measured in `out\stamp.txt` and `out\stamp2-*.txt`: with a logger holding its handle and calling `WriteFile` (no flush), `GetFileAttributesExW` shows the new size within the same second. A fresh handle plus `GetFileSizeEx` sees nothing more. A writer with a 4 KB user-space buffer shows nothing until its buffer flushes, but no reader can see that.

**The merge** (`main.odin:1525-1574`):
- detach → if modified, flag `disk_changed`
- else `doc_absorb_append`
- else `doc_reload`

**Places where it silently does nothing, or does the wrong thing**
- **06-03:** open/reload stamp race (measured). Bytes written between the read and the stamp are never shown until the next write. The next change then always takes the reload path.
- **06-04:** BOM, UTF-16 and CP1252 logs always reload (`doc.odin:3470`). `doc_reload_forced` restores the *old* caret offset (`:3543`), so the view never follows the tail. Follow also exists only when the caret is at EOF (`:3491`), not when the view is scrolled to the bottom.
- **06-05:** a symlinked log never produces a stamp change.
- **`doc.modified` set:** only `disk_changed` is set, and no new lines appear. This is by design.
- **More than 64 open tabs:** files beyond the cap are not polled (`watch.odin:43`).
- **Background tabs:** absorb moves the caret, but `doc_ensure_cursor_visible` runs only for the active tab when the caret moved that frame (`main.odin:1587`). A background tab's view does not follow.
- **Short read in absorb:** the code comment says it is "retried on the next poll" (`doc.odin:3461`). In fact `main.odin:1558` falls straight through to a full `doc_reload`.

### #2 — every read of mapped memory not routed through `safe_copy` (exhaustive)

Every `original` read goes through `read_rec` → `safe_copy` (`base/piecetable.odin:245-252`). `piece_src` has no other caller. The other guarded paths:
- the line-index worker (`doc.odin:2462-2468`, `idx.guard`)
- the doc_open sniff and transcode (`:2231`, `:2254`)
- detach and recover (`:3447`, `:2499`)
- the only `pt_view` worker, search (`find.odin:660`, which reads through `read_rec`)
- the lex index, which refuses mapped files (`lex_index.odin:136`)

`decode_to_utf8` on UTF-8 returns a slice without reading it (`base/encoding.odin:237`).

**The single unguarded read** is `doc.odin:2278`, `base.detect_line_ending(doc.original)`. It reads up to 4 KB of the mapping directly on the UI thread, one line after the guarded sniff of the same pages. If the guarded sniff *faulted* (and set `recovered`), this line touches the same bad page unguarded and the process dies. This is the 2026-08-04 audit's LOW, **still unfixed** (06-09). Fix: `detect_line_ending(head[:n])` on the mapped branch.

Nothing else in the platform layer reads a mapping. Two related gaps:
- A fault during a save is *caught* but its zeros are written to disk (06-06).
- Neither the save nor `doc_detach_mapping` checks `safe_copy`'s result (06-06).

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 06-01 | HIGH | VERIFIED (trace) | Any external rewrite that grows a UTF-8 (no BOM) file is absorbed as an "append": the buffer becomes old text + tail of new, silently |
| 06-02 | HIGH | VERIFIED (experiment + trace) | Files of 16 MB or more stay mapped: other programs cannot truncate or rewrite them; detach never fires; reload/restore re-map (known bug #4) |
| 06-03 | MEDIUM | VERIFIED (experiment) | `doc_open`/`doc_reload` take `disk_stamp` after reading: appended bytes are missed, and the absorb/tail path is lost for good |
| 06-04 | MEDIUM | VERIFIED (trace) | Reload path never follows the tail: BOM/UTF-16/CP1252 logs and every 06-03 hit keep the old caret offset (bug #5) |
| 06-05 | MEDIUM | VERIFIED (API experiment + trace) | Symlinks: watcher stats the link (size 0, never changes); `file_read_all` reads 0 bytes; save replaces the link with a regular file |
| 06-06 | MEDIUM | VERIFIED (trace) | A mapped-read fault during save writes zero pages and reports success; `doc_detach_mapping` silently keeps zeros |
| 06-07 | LOW | VERIFIED (trace) | Small-file reads open without `FILE_SHARE_DELETE`; a logger's rename/delete can fail during every open/reload |
| 06-08 | LOW | VERIFIED (experiment) | Save error messages misattribute: read-only target → "another program has it open"; stale read-only temp → "check folder permissions"; hard links silently split |
| 06-09 | LOW | VERIFIED (prior audit, unfixed) | `detect_line_ending(doc.original)` is the one unguarded mapped read (bug #2 surface) |
| 06-10 | LOW | VERIFIED (trace) | Ctrl+C of a selection with any invalid UTF-8 byte silently does nothing |
| 06-11 | MEDIUM | SUSPECTED | Saving a mapped file on a DRIVE_FIXED volume without POSIX delete (exFAT/FAT32 external SSD) fails against Newtpad's own mapping; the message blames "another program" |
| 06-12 | NIT | VERIFIED (trace) | Reload confirm uses the Save/Discard/Cancel box; "Yes (Save)" silently does nothing |

These 2026-08-04 findings were re-checked and are **still present**. They are not counted as new:
- **Clipboard truncates at the first NUL** (prior HIGH), `clipboard.odin:29`. Cut then deletes the whole selection (`commands.odin:1661`), so the text after the NUL survives only in undo.
- **`gfx_resize` commits the buffer size before `ResizeBuffers`** (prior MEDIUM). Its HRESULT is still dropped (`gfx.odin:309-317`).
- **D3D11 init is `.HARDWARE` only** (prior HIGH), with no WARP fallback (`gfx.odin:113`). The failure is reported only via `eprintln` (`main.odin:184-186`), so the release build exits silently.

The prior CRITICALs are **fixed**: invalid UTF-8 no longer dereferences nil, and Cut no longer deletes when the clipboard write fails.

## Finding details

### 06-01 — HIGH — growth is assumed to be an append (VERIFIED by trace)

`main.odin:1556` calls `doc_absorb_append(d, c.stamp.size)` for any unmodified tab whose stamp changed. `doc_absorb_append` (`doc.odin:3466-3506`) checks only:
- encoding is UTF-8 with no BOM
- `pt.length == disk_stamp.size`
- `new_size > old`

It then reads `[old, new_size)` from disk and appends it. Nothing checks that bytes `[0, old)` on disk are still the buffer, or that it is even the same file: an atomic-rename save by another editor changes the file ID. `disk_stamp` is then set to the new stamp (`main.odin:1557`), so the watcher never reports it again.

**Trigger.** Open `a.txt` = `"alpha\ngamma\n"` (12 B). In another editor, insert `"beta\n"` in the middle and save (17 B). Newtpad now shows `"alpha\ngamma\n"` + `"mma\n\n"` — wrong content, no indicator, not marked modified. The same happens with `git checkout` or `git pull` touching an open file, or any tool that rewrites a status/JSON file and grows it. If the user then edits and saves, the external change is destroyed on disk.

**Fix direction:**
- Before absorbing, re-read a window of the old tail (e.g. `[old-4096, old)`) and compare it with the buffer.
- Better still, also record the file ID (`GetFileInformationByHandle` volume serial + index) in `File_Stamp`, and refuse to absorb when it changed.
- On mismatch, fall through to `doc_reload`.

**Failing test:** `watchtest` plus a case that writes a longer file with a different prefix, merges, and asserts `doc_debug_string == file bytes`. Today it would read back the spliced string.

### 06-02 — HIGH — mapped files are locked against truncate/rewrite (VERIFIED, known bug #4)

See the root-cause section above. Code: `file.odin:187-233`, `main.odin:1544` (sole detach caller), `doc.odin:3523` (reload re-maps).

**Trigger.** Open a 20 MB `.log`. A rotator doing copytruncate, or any program saving with `CREATE_ALWAYS`/`TRUNCATE_EXISTING`, now fails with 1224 for as long as the tab is open.

**Failing test:** a headless mode that runs `doc_open` on a fixture of 16 MB or more, then spawns a child (or uses a second handle in the same process — 1224 also applies in-process) to `CreateFileW(..., TRUNCATE_EXISTING)`, and asserts success.

### 06-03 — MEDIUM — stamp taken after the read (VERIFIED by experiment)

`doc.odin:2279` (`doc_open`) and `:3553` (`doc_reload_forced`) call `file_stamp` *after* the bytes have been read. If a writer appends in between, then `disk_stamp.size > pt.length`. Two consequences:
1. If the writer then goes quiet, the watcher sees `now == disk_stamp` and never reports. **The appended lines are never shown.**
2. On the next write, `doc_absorb_append` refuses (`:3476`, length mismatch) and falls to `doc_reload`, which loses tail-follow (06-04). Every later reload re-rolls the same race.

**Measured** with `race\race.exe` (it imports `src:platform` and does `file_open_readonly` then `file_stamp` while a thread appends a line about every ms):
- 200 KB copy path: **2/300 opens** came back with the stamp ahead of the buffer.
- 20 MB mapped path: **2/300 opens**, the first one showing `read=20971520 stamp=20971660`.

**Fix:** stat through the same handle *before* reading (`GetFileInformationByHandle`), and set `size = bytes actually read`. A later growth then always shows up as a difference and the absorb precondition holds.

**Failing test:** this race harness, asserting `len(bytes) == stamp.size` over N opens with a concurrent writer.

### 06-04 — MEDIUM — reload loses tail-follow (VERIFIED by trace)

Logs written with a UTF-8 BOM, as UTF-16, or with any CP1252 byte are refused by absorb (`doc.odin:3470`) and go through `doc_reload` on every growth, which is a full re-read each second. `doc_reload_forced` clamps the *previous* caret and top offsets (`:3543-3545`): the caret stays at the old EOF and is no longer at the end, so lines arrive below the viewport. `watchtest` asserts that absorb is refused for UTF-16 and BOM files, but nothing asserts what the reload path does to the view.

Follow is also keyed only to `doc.cursor >= pt.length` (`:3491`). A user who scrolled to the bottom with the wheel or scrollbar, with the caret elsewhere (the caret starts at offset 0 on open), never follows. I suspect this is the case Wyatt hit; confirm with him.

**Fix:**
- In `doc_reload_forced`, if the caret was at EOF (or the view was at the bottom), place it at the new EOF.
- Base "following" on the view-at-bottom state, not only on the caret.

**Failing test:** open a BOM-UTF-8 fixture, put the caret at EOF, append, merge, and assert `cursor == pt.length`.

### 06-05 — MEDIUM — symlinks (VERIFIED: API experiment; code path traced)

Measured in `out\save-semantics.txt`:
- `GetFileAttributesExW` on a symlink returns the *link's* data: size 0, attributes 0x420.
- Appending to the target does not change the link's stamp (`changed=False`).

Consequences:
1. **The watcher never detects changes** to a symlinked file (`watch.odin:162` → `file.odin:262-273`). `disk_stamp.size` is 0 while `pt.length` is not, so absorb is never possible either.
2. **`file_read_all` returns an empty buffer** (`file.odin:337-341`: `st.size == 0 → make([]u8, 0)`). So a symlinked `settings.txt`, theme or session file (a dotfiles setup) silently loads as empty.
3. **Saving through a link replaces the link** with a regular file and leaves the target unchanged. `ReplaceFileW` fails with 1464 (`ERROR_SYMLINK_NOT_SUPPORTED`), then the `MoveFileExW` fallback renames the temp over the *link* (`file.odin:420-429`). The user's real file never receives the edit.

**Fix:**
- Stamp through a handle opened without `FILE_FLAG_OPEN_REPARSE_POINT` (`GetFileInformationByHandle`), or use `FindFirstFile` on the final path.
- Resolve the final path (`GetFinalPathNameByHandleW`) before an atomic save.

**Failing test:** in `longpathtest`'s style, create a symlink, save via it, and assert the target's content and that the link is still a reparse point.

### 06-06 — MEDIUM — mapped faults during save and detach are written out (VERIFIED by trace)

`doc_save_err` (`doc.odin:2550-2573`) streams `pt_read` chunks. When `safe_copy` faults, `read_rec` zero-fills and sets `pt.fault`, but `pt_read` still returns the full count. The loop writes the zeros, `atomic_write_commit` replaces the file, and the function returns `.None` with `modified = false`. `doc_fault_pending` is consulted only later in the frame (`main.odin:1704`).

Similarly, `doc_detach_mapping` ignores `safe_copy`'s result (`doc.odin:3447`). It sets neither `recovered` nor `modified`. For a modified tab (`main.odin:1553`), the zeroed pages become the buffer, and a later save writes them out.

**Trigger** (suspected frequency, low on plain NTFS because the 1224 lock blocks shrinking): a 16 MB+ file in a OneDrive Files-On-Demand folder (DRIVE_FIXED) that goes offline, a bad sector, or an NTFS-compressed file that fails to decompress.

**Fix:** `pt_take_fault` after the loop → abort and return an error. In detach, set `recovered`/`modified` on a false return.

**Failing test:** `sehtest`-style, with the original pointing at a `PAGE_NOACCESS` region and `doc_save_err` asserted to fail.

### 06-07 — LOW — no FILE_SHARE_DELETE on small-file reads (VERIFIED by trace)

`file.odin:188` → `core:os` `open` uses share mode `READ|WRITE` (`core/os/file_windows.odin:104`). During each open, and each per-second reload of a non-absorbable log (06-04), a rename or delete by another process gets `ERROR_SHARING_VIOLATION`. The `save.ps1` probe shows the same share mode blocking `ReplaceFileW` (err 32).

**Fix:** read small files with `file_read_range`, which already opens share-everything.

### 06-08 — LOW — save failure messages (VERIFIED by experiment, `out\save-semantics.txt`)

- **Read-only target:** `ReplaceFileW` and `MoveFileExW` both fail with err 5, giving `.Replace` → "Another program may have the file open" (`file.odin:614`). The cause is the read-only attribute.
- **Stale read-only `.newtpad~`:** `.Create_Temp` → "Check permissions on that folder".
- **Hard link:** `ReplaceFileW` splits it — `a` gets the new content, `b` keeps the old — silently.
- **Target held open by a share-R|W writer:** fails with `.Replace`. The message is correct, but Notepad can save there (in-place write) and Newtpad cannot.

**Fix:** carry `GetLastError` into `Write_Error` and word the message from it.

### 06-09 — LOW — unguarded `detect_line_ending` (prior audit, unfixed)

`doc.odin:2278`. See the #2 section above.

### 06-10 — LOW — Copy silently fails on invalid UTF-8 (VERIFIED by trace)

`clipboard_set_text` correctly returns false when `utf8_to_wstring` refuses (`clipboard.odin:18`). `commands.odin:1632` ignores the result, so Ctrl+C on a selection with one stray high byte (a UTF-8-detected log) does nothing: no clipboard change, no message. Cut reports it; Copy does not. Bug #7 (copy from the preview and filter view) is outside this slice, but this is another way Copy "doesn't work". Fix: substitute U+FFFD rather than refusing, or at least `app_error` the failure.

### 06-11 — MEDIUM — own mapping blocks save on non-NTFS fixed drives (SUSPECTED)

The probe's delete, rename and `ReplaceFileW` succeed only because NTFS on Win11 uses POSIX delete semantics. exFAT and FAT32 do not, and external USB SSDs often report `DRIVE_FIXED`, so `drive_is_fixed_live` maps on them. There, `atomic_write_commit`'s replace and rename of a file *Newtpad itself* has mapped should fail. The user then sees "Another program may have the file open" and cannot save at all.

**Confirm:** create an exFAT VHD (admin needed), open a 20 MB file, save. **Fix:** detach before commit when `fv.mapped`, or fix 06-02 option 1.

### 06-12 — NIT — Reload confirm dialog

`commands.odin:2223` asks via `confirm_discard` ("Save changes to X?" Yes/No/Cancel). Yes (`.Save`) breaks without saving or reloading. Use `confirm_question`-style wording, e.g. "Discard changes and reload?"

## Clean, in one line each

- **`http.odin`:** HTTPS-only (`WINHTTP_FLAG_SECURE` on the only path). Redirects, cookies and auth are disabled at request level. The size cap is applied inside the read loop, and WinHTTP's default certificate validation is untouched (no `SECURITY_FLAG_IGNORE_*`). Nothing is downloaded or executed: the updater only opens the releases URL in the browser (`update.odin:384`).
- **Long paths:** `longpathtest` all ok, including the 239–247 mixed-prefix boundary and `ReplaceFileW` accepting `\\?\`.
- **Save atomicity:** flush, then `ReplaceFileW` (ACLs, ADS and creation time preserved — `resavetest` ok). The streamed save matches the reference for all 5 encodings (`savestreamtest`). Disk-full and missing-dir errors are classified (`savefailtest`).
- **Atlas:** grows 1024 → 4096 on a real device and does not latch full (`atlasgrowtest`, `atlastest`).
- **Device loss:** handled and reported (`devicelosttest`).
- **DPI:** metric floors and single-scaling correct (`dpitest`).
- **`sehtest`:** the guard catches a real page fault.
- **`watchtest` and `diskstamptest`:** both ok. They cover pure appends only, which is why 06-01 and 06-03 pass them.
- **`file_read_range`:** uses `SetFilePointerEx` (the 4 GB fix holds) and closes its handle on every path. `CreateFileMappingW` failure is checked (prior P1 #6 fixed).

## What I did NOT cover

- `text.odin`, `shape.odin`, `quads.odin`, `dwrite.odin`, `fontscan.odin` were not read line by line. Only their tests were run.
- `crash.odin` handler safety was left to slice 13. I saw that the heap allocations noted in 2026-08-04 remain (`crash.odin:262`, `:324`, `utf8_to_wstring`).
- `window.odin` message handling was skimmed: only the drop-path buffers were checked.
- Network shares (SMB attribute caching, the redirector's stamp lag) were not tested: no share was available.
- exFAT behaviour (06-11) was not tested.
- `file_read_range` with `count >= 4 GB` truncates the `DWORD` read size. Unreachable in practice, so not listed.
