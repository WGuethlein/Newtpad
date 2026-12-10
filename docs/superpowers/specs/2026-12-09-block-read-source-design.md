# Spec: large files read in blocks on demand (no memory mapping) for Newtpad

Status: design only. I read the code but changed nothing. Every file:line below was checked against the tree as it is today.

Sources read:
- `CLAUDE.md`
- `docs/development-loop.md` §3–§6
- `docs/audits/2026-12-09/06-platform.md` in full
- `08-session-shell.md` (08-02, 08-03, 08-04, 08-10)
- `05-base.md` (the piece-tree notes)
- the code: `src/platform/file.odin`, `seh.odin`, `guarded_copy.c`, `src/base/piecetable.odin`, `src/base/encoding.odin`, `src/program/doc.odin`, `find.odin`, `lex_index.odin`, `session.odin`, `main.odin`, `watch.odin`, `commands.odin`, the parts of `test_modes.odin` that matter here, and `bench/`.

## Summary

Every file of 16 MB or more becomes a **file-backed `Source`**:
- one share-everything handle, held for the life of the tab and opened with `FILE_FLAG_OVERLAPPED`;
- a small per-document block cache (64 KB blocks, 128 of them, 8 MB at most) used **only by the main thread**;
- workers read straight into their own buffers ("stream" reads) and never touch the cache;
- after every read from disk, a stamp check through the handle, plus a per-64 KB "stride hash" that the line-index worker records as it scans.

Reads never fault. A changed file produces a short read and a flag, never a mixture of old and new text.

A **dirty** file-backed document gets its original copied in the background to a private **spool** file, so unsaved work never depends on bytes another program can rewrite. This is the data-loss-critical rule (§5).

06-01, 06-03, 06-06, 06-07 and 06-09 are fixed along the way. Once no mapping remains, the SEH shim is deleted.

---

## 1. Every consumer of the mapped original

The mapping is created at `src/platform/file.odin:187-233` (`file_open_readonly`). Its slice is `File_View.bytes` (`file.odin:156-161`), stored as `Document.fv` and `Document.original` (`doc.odin:1834-1836`).

| # | Seam (file:line) | Thread | What it does with the mapping | Class |
|---|---|---|---|---|
| 1 | `base/piecetable.odin:165-172` `pt_init` | main | Stores the slice as `Piece_Table.original` | **holds slice** |
| 2 | `piecetable.odin:228-233` `piece_src` → `:237-257` `read_rec` | every `pt_read` caller: main, plus the search worker through a view | Re-slices `original`, then copies through `safe_copy` (`:251`); a fault zero-fills and sets `pt.fault` | copy-based (easy) |
| 3 | `piecetable.odin:304-313` `pt_view` | main creates it, search worker reads it | Aliases the `original` slice into the view | **holds slice** |
| 4 | `doc.odin:2212-2234` `doc_open` sniff | main | Copies the 4 KB head through `safe_copy` | copy-based |
| 5 | `doc.odin:2252-2264` transcode branch | main | Copies the whole mapping through `safe_copy` into private memory | copy-based (whole file) |
| 6 | `doc.odin:2266` `decode_to_utf8` (UTF-8 case, `encoding.odin:237`) | main | Returns `bytes[bom:]` aliasing the mapping → `doc.original` | **holds slice** |
| 7 | `doc.odin:2270-2271, 2277` | main | `idx.content = doc.original`; `idx.guard = mapped && !owned_orig` | **holds slice** |
| 8 | `doc.odin:2278` `detect_line_ending(doc.original)` | main | **Unguarded direct read** of up to 4 KB (06-09) | **holds slice (bug)** |
| 9 | `doc.odin:2433-2477` `index_worker` | index worker | Reads `c[i:end]` directly; when `guard` is set it copies through `safe_copy` into `buf` first (`:2461-2468`) | copy-based when guarded; holds slice |
| 10 | `doc.odin:2485-2512` `doc_recover_from_fault` | main | Whole-file `safe_copy` (result ignored), repoints `pt.original`, unmaps | copy-based (delete) |
| 11 | `doc.odin:3441-3457` `doc_detach_mapping` (only caller `main.odin:1544`) | main | Same as #10; `safe_copy` result ignored (06-06) | copy-based (delete) |
| 12 | `doc.odin:2423-2429` `doc_close` | main | `file_close` unmaps | lifetime |
| 13 | `doc.odin:3424-3425` `doc_set_line_ending` | main | `idx.content = doc.original` | **holds slice** |
| 14 | `doc.odin:2693, 2707` `doc_line_no_at` | main | Uses only `len(idx.content)`; the bytes are read through `pt_read` (`:2731-2756`) | length only |
| 15 | `find.odin:650-661` inline pass, then `pt_view` + `search_worker` (`:665-669`); `scan_literal` `:897`, `scan_regex` `:1021+` | main (64 KB first-paint pass) + search worker | `pt_read` in `SEARCH_BLOCK` (256 KB) chunks; fault → `s.fault` | copy-based |
| 16 | `lex_index.odin:134-143` | main → lex worker | Refuses when `doc.fv.mapped`; the worker reads `content` directly (memory only) | unaffected (predicate only) |
| 17 | `markdown.odin:3030`, `commands.odin:682-760` (`reopen_with_encoding`), `lex_index.odin:137` | main | `doc.fv.mapped` used only as a predicate | rename the predicate |
| 18 | `doc.odin:2550-2573` `doc_save_err` | main | Streams `pt_read` in 1 MB chunks; never checks the fault (06-06) | copy-based (needs a guard) |
| 19 | `session.odin:139` (handover), `:379` (backup) `pt_collect` | main | Collects the whole buffer through `pt_read` | copy-based (needs a guard) |
| 20 | `doc.odin:4201`, `reflow.odin:242`, `table.odin:295, 1588, 1939, 4578`, `doc.odin:2756` | main | `pt_read` + `pt_faulted` checks | copy-based (semantics kept) |
| 21 | `main.odin:126` `seh_install`; `main.odin:1704-1707` `doc_fault_pending` → recover | main | Arms the guard; per-frame recovery | lifecycle |
| 22 | `test_modes.odin`: 1003, 1014 (`li_truth(d.original…)`), 1668 and 37782 (swap `base.safe_copy` for a faulting copy), 1718 (`d.original = small`), 8269 (`sehtest`), 15665 (`conv.original`) | test | Slices and the injection hook | must migrate |

**Pure-slice holders that must change:** #1, #3, #6, #7, #8, #9, #13 and the tests in #22. Everything else already copies.

**Threads that read the original:** the main thread, the index worker and the search worker. The lex worker reads private memory only. There are no other `pt_view` users (`grep thread.create`: settings font scan, update, watch — none of them touch documents).

### How the piece tree reads an `original` piece across block boundaries

`Piece{from_add=false, start, len}` is an offset range in the original's coordinates (file offset minus the BOM), and it can span any number of blocks.

`read_rec` already splits a request at piece boundaries. For each original piece it will call `src_read(&pt.src, p.start + piece_off, dsub, pt.stream)` exactly once. `src_read` then walks blocks:

```
blk = off / SRC_BLOCK; within = off % SRC_BLOCK
take = min(SRC_BLOCK - within, remaining)
copy from the cached block, advance, repeat
```

If `src_read` returns `n < len(dsub)`, `read_rec` zero-fills `dsub[n:]` and sets `pt.fault`. That is exactly what `safe_copy` produces today. As a result `pt_read` keeps its "returns the full count" contract, and the roughly 40 callers that ignore the count (05-base: `piecetable.odin:341, 440, 508`) see no change.

---

## 2. Source abstraction and block cache

### `base/source.odin` (new; no Win32)

```odin
SRC_BLOCK :: 64 * 1024 // == LINE_CKPT_STRIDE; #assert in program/doc.odin

Source_Read_Proc :: #type proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int

Source :: struct {
	bytes:   []u8,             // memory-backed content (small, transcoded, restored, test); nil when file-backed
	guarded: bool,             // TRANSITIONAL (T4–T8): bytes alias a mapping, so copy through safe_copy
	impl:    rawptr,           // file-backed: ^plat.File_Source (opaque to base)
	read:    Source_Read_Proc, // file-backed backend
	len:     int,
}

src_from_bytes :: proc(b: []u8, guarded := false) -> Source
src_is_memory  :: proc(s: ^Source) -> bool
// Copies up to len(dst) bytes at `off`. Returns n < len(dst) only past s.len or on a
// backend refusal (file changed, I/O error). Never faults, never blocks on a lock held
// across I/O by another thread.
src_read       :: proc(s: ^Source, off: int, dst: []u8, stream := false) -> int
stride_hash    :: proc(b: []u8) -> u64 // pure, odin-test-able (8-byte multiply-xor; ~5-10 GB/s)
```

### Piece tree changes (`piecetable.odin`)

- `original: []u8` becomes `src: Source`, plus `stream: bool`.
- `pt_init(original: []u8)` stays as a wrapper over `pt_init_src(src: Source) -> Piece_Table`, so `piecetable_test.odin` and every `doc_from_content` test still compile.
- `pt_view :: proc(pt: ^Piece_Table, allocator := context.allocator, stream := true) -> Piece_Table` copies `src` by value. Views are for workers only, so the default is `stream = true`.
- `pt_read_ex :: proc(pt: ^Piece_Table, pos: int, dst: []u8, stream: bool) -> int`; `pt_read` calls it with `pt.stream`.

### Block size: 64 KB (recommended over 256 KB and 1 MB)

- **Viewport demand is small.** A screen is about 60 rows × ~100–200 B, and `RENDER_LINE_CAP` (8 KB, `doc.odin:21`) bounds a row. `pt_line_start_cap` scans backward in 4 KB steps. The bounded scans are 64 KB to 1 MB: `LEX_RESYNC_WINDOW` 64 KB (`lex_index.odin:249`), `CKPT_SCAN_CAP` 128 KB (`doc.odin:1654`), `STATUS_COL_CAP` 1 MB (`:4417`). A random jump or a scrollbar drag touches one to three new blocks per frame. At 64 KB a miss is one syscall plus a 64 KB kernel copy, about 15–30 µs warm. At 1 MB it is about 150 µs warm and a 1 MB copy, for bytes the frame never draws.
- **It aligns with the line index.** `LINE_CKPT_STRIDE` is 64 KB (`doc.odin:1633`), so **block k is checkpoint stride k**. That is what lets a stride hash verify a cache fill exactly (§4) at no extra bookkeeping.
- **The search block does not matter.** `SEARCH_BLOCK` is 256 KB (`find.odin:29`), but search does not use the cache (stream reads). 64 KB still divides it, so aligned worker reads cover whole strides for verification.
- **More regions per MB.** The same 8 MB holds 128 separate places in the file (bookmarks, find jumps, the caret and the top of the view) instead of 8.

### Capacity and eviction

- 128 slots × 64 KB = **8 MB per file-backed document**, allocated lazily slot by slot.
- `file_source_trim` releases the cache when a tab stops being active. Refills come from the OS cache, about 15 µs per block.
- Eviction is LRU through a per-slot `u64` tick, with a linear scan of 128 entries on a miss. That is about 100 ns against a syscall of more than 10 µs, so it needs no list or hash structure.
- There is a one-entry "last block" memo for the 1- and 2-byte reads (`byte_at`, `pt_crlf_at`, `pt_row_vis_end`).
- The benchmark (§7) counts misses per frame. Size the capacity to twice the measured worst-case per-frame working set; 8 MB is the starting value.

### Thread safety (recommended)

**One cache per source, used only by the main thread. Workers bypass it.**
- The index worker and the search worker (through a `pt_view` with `stream = true`) and the pin worker call the backend directly with `pread` into their own buffers.
- A read of at least `SRC_BULK = 4 * SRC_BLOCK` on the cached path is also treated as stream. This covers save, `pt_collect`, replace-all, sort and format without touching their callers.
- So the cache mutex (`core:sync` `Mutex` or SRWLOCK) is in practice uncontended. The main thread holds it across a fill because nothing else waits on it.
- Reason: sequential scans would flush the viewport out of a shared LRU (scan pollution). Per-thread caches would triple the memory for no hit rate.
- Debug builds assert that the cached path runs on the main thread. Record the main thread id at `seh_install`'s replacement init.

The handle is opened with `FILE_FLAG_OVERLAPPED`. Every read is positioned (`OVERLAPPED.Offset/OffsetHigh`) and waited with `GetOverlappedResult(…, TRUE)` on a thread-local manual-reset event. With a synchronous handle, the I/O manager serializes all I/O on the file object lock, so a main-thread miss would queue behind a worker's 256 KB read. That is microseconds when warm but milliseconds cold, and tens of ms on an HDD. This needs confirming in T0; see D5.

### Platform API (`platform/file_source.odin`, new)

```odin
Src_State :: enum u8 {Ok, Grown, Changed, Io_Error, Frozen}
Pin_State :: enum u8 {None, Running, Done, Failed}

File_Source :: struct { /* h, retired_h, id/vol, skip, len, open stamp, lock, slots, mem,
                           tick, state (atomic), hashes []u64, hash_n (atomic),
                           pin fields, hit/miss counters */ }

file_source_open    :: proc(path: string) -> (fs: ^File_Source, stamp: File_Stamp, ok: bool)
file_source_set_skip:: proc(fs: ^File_Source, skip: int) // BOM length, after the sniff; sets len = size - skip
file_source_as_source :: proc(fs: ^File_Source) -> base.Source
file_source_read    :: proc(impl: rawptr, off: int, dst: []u8, stream: bool) -> int // a Source_Read_Proc
file_source_state   :: proc(fs: ^File_Source) -> Src_State
file_source_live_stamp :: proc(fs: ^File_Source) -> File_Stamp // GetFileInformationByHandleEx through the held handle
file_source_publish_hash :: proc(fs: ^File_Source, k: int, h: u64) // index worker, in k order
file_source_hash    :: proc(fs: ^File_Source, k: int) -> (h: u64, ok: bool)
file_source_trim    :: proc(fs: ^File_Source)
file_source_pin_start :: proc(fs: ^File_Source, spool_path: string) -> bool
file_source_pin_poll  :: proc(fs: ^File_Source) -> (st: Pin_State, done, total: i64)
file_source_stats   :: proc(fs: ^File_Source) -> (hits, misses, backend_reads: u64)
file_source_close   :: proc(fs: ^File_Source) // caller has joined every worker first
```

The program layer gets `Document.fsrc: ^plat.File_Source`, which is nil for memory documents. `doc_is_file_backed(doc)` replaces every `doc.fv.mapped` predicate (table row 17).

### What a view holds, and why it stays valid

A view holds:
- `Source` by value: the `bytes` slice, or the `impl` pointer plus `len`;
- the cloned tree;
- a copy of the add-chunk headers.

**Across edits:** sources are immutable in content, and the cache is internal to `impl`.

**Across reload and close:** keep the existing discipline rather than adding refcounts. `doc_close` already joins search (`search_release`, `doc.odin:2400-2401` area) and the index worker (`:2410-2415`) **before** the original is released. The pin worker is added to that join list, then `file_source_close`.

**Across the pin swap:** `impl` is stable. The backend handle is swapped with an atomic store, and the old handle is **retired, not closed** — closed only when no worker is running or at `file_source_close`. That way no in-flight stream read ever uses a closed handle, and no lock is held across I/O.

---

## 3. Handle policy

**What the 06 experiment measured:** a held *mapping* (`06-platform.md`, table under #4). It did **not** measure a plain held handle.
- With the mapping held, truncate, `TRUNCATE_EXISTING`, `CREATE_ALWAYS` and .NET `WriteAllText` fail with 1224.
- Append, overwrite, extend, delete, rename, `MoveFileEx`-over and `ReplaceFileW` succeed.

1224 is the mapping's error (`ERROR_USER_MAPPED_FILE`), so a share-R|W|D handle with no section should block none of these on NTFS with Win11 POSIX delete semantics. That is the expectation, **not yet measured**: T1 reruns the same matrix with a plain held handle through the helper process.

**What happens to OUR handle:**

| Outside operation | Same file object? | Our reads afterwards |
|---|---|---|
| Rename away | yes, handle follows | Old content, unchanged. The watcher reports the path gone (`disk_gone`). |
| Delete (POSIX) | yes, unlinked | Old content. **The clusters stay allocated until we close** (same as mmap today). |
| Replace by rename (`MoveFileEx`, `ReplaceFileW`, git checkout, editors' atomic save) | our object is unlinked; the path names a new file | **Old content — stale but consistent.** The watcher sees a new stamp and file ID. |
| Append, extend | yes | Prefix unchanged; size grows → `Grown` (soft) |
| Truncate, `TRUNCATE_EXISTING`, `CREATE_ALWAYS` rewrite, copytruncate rotation | yes | Short reads / new bytes → `Changed` (hard) once detected (§4) |
| In-place same-size overwrite | yes | Detected by mtime or by stride hash (§4) |
| Volume gone (USB, network) | — | Read error → `Io_Error` (hard) |

### Options compared

- **Held handle (recommended).** It is the only option where replace-by-rename and delete leave us reading the version the buffer was built from. For a dirty document that is the difference between "stale but consistent" and "original gone". Cost: one handle per large tab; zero per read.
- **Open per miss.** `CreateFileW` costs about 10–30 µs on local NTFS, plus whatever a minifilter or AV scan on a data-access open adds (variable, sometimes hundreds of µs), and about 1–5 ms per open on SMB. Worse, **it loses identity**: after an atomic replace it silently reads the *new* file at old offsets, which is precisely spliced text. `OpenFileById` would fix identity, but it needs a volume hint handle (another held handle) and cannot open a deleted file. Rejected.
- **Held with idle close.** On reopen it must check the file ID, and after a replace or delete the original is unrecoverable. That is data loss for a dirty, unpinned document. Rejected.

### Rule text after the change

> **Never lock the user's file.** Every handle we open on it is share-read|write|delete, and no mapping is ever made of it. A large document holds one such handle for its life; on NTFS that blocks no rename, delete, truncate, overwrite or replace by any other program (`extmutatetest` measures every case). External-change detection is by stamp polling, plus a stamp check through that handle on every read from disk. A document with unsaved edits never depends on bytes another program can change: its original is copied to a private spool.

---

## 4. Consistency when the file changes underneath

### The stamp

`File_Stamp` (`file.odin:237-241`) gains `vol: u64` and `id: [16]u8` (`FILE_ID_INFO`, 128-bit, so ReFS works).

`file_stamp(path)` (`file.odin:263-274`) changes:
- **Today:** `GetFileAttributesExW`.
- **New:** `CreateFileW(path, FILE_READ_ATTRIBUTES, share all, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS)`, then `GetFileInformationByHandleEx` (`FileBasicInfo`, `FileStandardInfo`, `FileIdInfo`), then close.

Two side effects:
- It follows symlinks, which fixes the *detection* half of 06-05. Saving through a link remains separate.
- Without data access the open triggers no AV scan.

The watcher (`watch.odin:162-168`) compares with `file_stamp_same :: proc(a, b: File_Stamp) -> bool`. That function compares `id`/`vol` only when both are non-zero. Session restore carries stamps recorded without an ID (`session.odin:432-433, 599`), and a plain `==` would report a change at every launch — the exact bug the comment at `session.odin:386-390` describes. Also bump the session format to 7 to persist `vol`/`id`.

### Detection on every disk read (file source)

After every backend read (cached fill or stream), `file_source_live_stamp(fs)` runs through the held handle. That is 1–3 syscalls, about 1–3 µs locally: noise next to a 64 KB read, and about 30 ms per 4 GB of stream reads.

- **End-of-file below `skip + len`, a read error, or a short read inside `len`** → `Changed` / `Io_Error` (**hard**). The bytes just read are discarded and the source returns short.
- **mtime changed and size at least as large** → `Grown` (soft). Reads continue on the assumption that the prefix is intact.
- **Stride-hash check on every fill and every fully covered aligned stride of a stream read:** if `k < hash_n` and `stride_hash(block) != hashes[k]` → `Changed` (hard), bytes discarded.
  - This catches the cases mtime cannot: a rewrite that *grows* the file (`CREATE_ALWAYS` + larger content looks like an append to size and mtime), an in-place same-size overwrite, and a writer whose mtime lags.
  - The index worker computes the hashes as it streams (it already reads every byte). Cost: 8 B per 64 KB (512 KB for 4 GB) and one hash pass in the worker.
- **Once hard, a source never asks the disk again** (`Frozen`). Cached blocks (old version) are still served; uncached ones are short. **It therefore never serves a new-version byte at an old offset after detection.**

**Remaining undetectable window:** a block that is not yet hashed (the index has not reached it) and that changed in place with an mtime that has not moved (a writer using a writable mapping, before it flushes). That is narrow; D10.

### Response (main thread, once per frame)

The existing `main.odin:1704` hook stays: `doc_fault_pending` (`doc.odin:2518`) also ORs `file_source_state() >= .Changed`. `doc_recover_from_fault` is rewritten:

- **Clean file-backed** → `doc_reload` (O(1) reopen plus a background re-index). It must preserve "was following the tail"; that is 08-03, see the dependency note in §9.
- **Dirty and pinned** → nothing to do; reads come from the spool.
- **Dirty and not pinned** (or the pin failed) → `doc.src_damaged = true`:
  - the source is `Frozen`;
  - the status bar shows `[ORIGINAL CHANGED ON DISK — parts of this document may be lost]`;
  - Save to the same path asks through `confirm_question` (Save As is offered);
  - the session backup keeps its previous good copy (§5).
- **Memory-backed** (transitional mapped document): today's behaviour until T9.

### The watcher merge, extracted

`main.odin:1525-1574` is extracted into `doc_disk_change :: proc(d: ^Document, now: plat.File_Stamp)` so that tests drive the same seam (CLAUDE.md: "test the seam, not the unit"). `doc_detach_mapping` and its call (`main.odin:1544`) are deleted. New logic:

```
!now.ok                       → disk_gone (our handle still reads; nothing else)
d.modified                    → disk_changed; if file-backed && !pinned → doc_verify_prefix; on mismatch src_damaged
doc_absorb_append(d, now)     → ok
else                          → doc_reload
```

### 06-01 fix: `doc_absorb_append :: proc(doc: ^Document, now: plat.File_Stamp) -> bool`

Today it takes `new_size: i64` (`doc.odin:3466`). New sequence:

1. **Existing gates** (`:3469-3478`): UTF-8 with no BOM; `pt.length == disk_stamp.size`; `now.size > old`.
2. **Identity:** if both IDs are known and `(now.vol, now.id) != (disk_stamp.vol, disk_stamp.id)` → false. This catches atomic-replace saves, `git checkout`, and rotate-by-rename followed by recreate.
3. Open one share-all handle (`file_open_shared`). Take the handle stamp S0 and require the same ID and `S0.size >= now.size`.
4. **Prefix verification.** If `old <= 1 MB`: full compare of `[0, old)` against `pt_read` (memory-backed and private, cost at most 1 MB). Otherwise:
   - head `[0, 64K)` and tail `[old-64K, old)`;
   - up to 8 sampled strides at deterministic `k = (old/64K) * i/9`, plus the last partial stride.

   **What to compare against:**
   - **Memory-backed or pinned:** `pt_read` of the same document range. The document is unmodified, so document bytes equal the bytes as they were.
   - **File-backed and unpinned: never compare against `pt_read`.** It reads the *same file object* and the comparison is vacuous.
     - Head and tail are compared against 64 KB snapshots copied into `doc.head_snap` / `doc.tail_snap` at open. That is 128 KB per file-backed document. `tail_snap` is refreshed after each absorb from the bytes absorbed.
     - Strides are compared with `stride_hash` against `file_source_hash(k)`, skipped where `!ok`.

   Cost: at most 640 KB of cached reads and compares, about 50–150 µs, paid only on a change.
5. Read `[old, now.size)` from the same handle. Take S1. If its ID changed or `S1.size < S0.size` → false.
6. Set `disk_stamp = {S0's mtime/id, size = old + len(chunk)}`. If more arrived in between, the next poll differs and absorbs again (the 06-03 shape).

**Honest limit:** a same-ID rewrite that grows the file and keeps the head, the tail and every sampled stride byte-identical is absorbed wrongly. Name it in the comment.

### 06-03 fix: stamp before the read, retry

A new procedure for small and memory files replaces `os.read_entire_file` (`file.odin:188`). It also fixes 06-07: the share mode becomes R|W|D.

```odin
file_read_snapshot :: proc(path: string, allocator := context.allocator) -> (bytes: []u8, stamp: File_Stamp, ok: bool)
```

1. Open share-all; S0 = handle stamp.
2. Read exactly `S0.size` bytes; S1 = handle stamp.
3. If the ID is the same, `S1.size >= S0.size` and `n == S0.size` → accept with `stamp = S0`.
   - Any bytes appended after S0 then show as `size > disk_stamp.size` on the next poll: an absorb, not a lost tail.
4. If the file shrank or changed mid-read (`S1.mtime != S0.mtime` with a short read) → retry, up to 3 times.
5. After 3 failures, accept with `stamp.size = n` so the next poll must differ.

For file-backed sources, `file_source_open` returns S0, taken through the handle before any read, and `len = S0.size - skip`.

The UI-thread `file_stamp` calls at `doc.odin:2279` and `:3553` go away: `doc_open` returns the stamp. That shortens the "five UI-thread stat callers" list in the comment at `file.odin:244-262`.

### Truncation and rotation

| Event | Clean document | Dirty document |
|---|---|---|
| copytruncate (copy, truncate to 0, append) | Shrink → hard → reload; the watcher also sees `size < old` → absorb refuses → reload | Covered by the pin; unpinned → `src_damaged` |
| rename-rotate (`log` → `log.1`, new `log`) | Our handle follows `log.1`; the watcher sees a new ID at the path → absorb refuses (identity) → reload of the new `log` | `disk_changed`; still consistent (old file object) |
| delete | `disk_gone`; still readable; disk space held until close (D9) | same |

---

## 5. Unsaved edits over a large original (data-loss-critical)

### What happens today

- **Dirty documents of 128 MB or less:** `session_save` calls `pt_collect` on the buffer every ~2 s autosave (`session.odin:378-384`) and writes a backup. The backup reads the original through `pt_read`. If the original is wrong at that moment, **the backup is wrong**, and on restore it *becomes* the document (`session.odin:660-664`).
- **Dirty documents over 128 MB** (`BACKUP_MAX`, `:58`): **not backed up at all**. They restore from disk and the edits are lost; the status bar warns (`doc_backup_skipped`, `:62`). Handover refuses them (`:136-137`).
- **Save** (`doc.odin:2550-2573`): streams `pt_read` of the live tree, **which reads the original during the write of the temp file**. A faulted read is written out as zeros and reported as success (06-06).
- **Today's protection is the lock itself.** Truncate and rewrite fail with 1224, so a dirty mapped document could only be hurt by an in-place overwrite. The mapping is coherent with the cache, so it sees new bytes, and `doc_detach_mapping` then copies those new bytes as though they were the original.

**Removing the lock removes that protection.** Copytruncate, `CREATE_ALWAYS` saves and .NET `WriteAllText` all become able to change bytes a dirty document still references.

### Precedent

This is from memory and unverified; `precedent-scout` should confirm it before the decision is locked.
- **Vim** loads all text into its own block store (memline, backed by the swap file).
- **EmEditor and UltraEdit** copy large files to temp files for editing.
- **Notepad++, Sublime and VS Code** load everything into RAM.
- **klogg/glogg** are read-only viewers that re-index on change.

No mainstream editor I know of edits against a mutable original without a private copy.

### Recommended rule

**A dirty document never depends on bytes another program can change.**

1. **Pin on first edit.**
   - Once per frame, next to the fault check at `main.odin:1704`, `doc_pin_poll(d)` runs over every tab. A file-backed document with `modified` set and pin `None` starts `file_source_pin_start`.
   - Driving it from the frame loop rather than from `push_undo` (`doc.odin:3264`) catches all three `modified = true` paths (`:3264`, `:3332`, `:3387`).
   - The pin worker stream-copies `[skip, skip+len)` in 1 MB reads into a spool file (path: D2). The spool is opened `CREATE_NEW`, `GENERIC_READ|WRITE`, share read, with `FILE_ATTRIBUTE_TEMPORARY | FILE_FLAG_DELETE_ON_CLOSE`, so a crash cleans it up.
   - It checks the handle stamp and the stride hashes on every read.
   - **Before starting**, `GetDiskFreeSpaceExW` must show at least `len` plus 256 MB. Otherwise the pin fails and the status bar names the unprotected file.
   - **On completion:** atomic swap of the backend handle to the spool, the old handle retired. The spool is now the original. The cache stays valid (same bytes).
   - **On failure** (a hard change or an I/O error mid-pin) → `src_damaged`, as in §4.
   - The status bar shows `Securing original… N%` while it runs.
2. **The window before the pin completes** is protected by §4's detection: no new-version byte is ever served at an old offset. A change in the window leaves the document `src_damaged` and frozen rather than silently mixed. The window is seconds (about 3 s for 4 GB from a warm cache on NVMe); D1 names the cost.
3. **Save** (`doc_save_err`):
   - After the stream loop and **before** `atomic_write_commit`, if `pt_take_fault(&doc.pt)` or the source state is at least `Changed` → `atomic_write_abort` and return a new `Write_Error.Source_Changed`. Text: "The original file changed on disk while saving. Nothing was written; use Save As."
   - This is also the 06-06 fix, and it lands early (T3) against today's mapping.
4. **Session backup and handover** (`session.odin:379`, `:139`):
   - After `pt_collect`, if `pt_faulted` or the source state is at least `Changed`, **do not write** that backup.
   - Keep the previous `backup-N` and mark it `used[ti] = true` so the sweep at `:456-459` does not delete it.
   - Handover refuses.
5. **After save,** the document keeps its source: the spool, or the orphaned old file object if the document was clean. Undo snapshots reference its offsets. This is the same as mmap today (D13).
6. **Hot exit for dirty documents over 128 MB** becomes *possible* with a persisted spool plus a serialized piece list and add chunks. That is a follow-up, not this batch (D12).

Large non-UTF-8 files stay private RAM copies (transcoded at `doc.odin:2252`) and are unaffected. Remote and removable drives stay private copies (D3).

---

## 6. Does the SEH shim remain necessary?

**No.** `CreateFileMappingW`/`MapViewOfFile` appear only at `file.odin:218, 223`. Nothing else in `src/` maps memory. `crash.odin` uses its own exception filter and does not depend on the shim.

**Deletable once T8 lands:**
- `src/platform/guarded_copy.c`; `src/platform/seh.odin` (`guarded_copy`, `seh_install`, `seh_selftest`).
- The `cl /c guarded_copy.c` step and the `guarded.obj` cache check in `build.bat:18-20, 85-86`.
  - vcvars stays: `rc` still needs it. This removes one compiler, not MSVC.
- `main.odin:126-127` (`seh_install`).
- `base.safe_copy` and `default_copy` (`piecetable.odin:46-59`), and `Source.guarded`.
- `File_View.hmap/view/mapped`, `file_close`'s unmap branch (`file.odin:842-849`), `drive_is_fixed_live`'s mmap use (`:88-93`), and the mmap half of the file header comment (`file.odin:1-4`). `FILE_MMAP_THRESHOLD` (`:29`) is renamed to `FILE_SOURCE_THRESHOLD`.
- `Line_Index.guard` (`doc.odin` struct, set at `:2277, 2511, 3455`) and the guard branch in `index_worker` (`:2461-2468`).
- `doc_detach_mapping` (`:3432-3457`) and its call at `main.odin:1544`.
- The whole-file `safe_copy` in `doc_recover_from_fault` (rewritten per §4).
- The mapped-sniff special case (`doc.odin:2220-2236`).
- The `sehtest` mode (`test_modes.odin:8269-8276`) and its sweep-list entries in HANDOFF §7 and `modeguardtest`.

**Stays:**
- `pt.fault`, `pt_take_fault` and `pt_faulted`. They now mean "the source refused a read". The comments in `piecetable.odin:61-84` are reworded.
- `Lex_State_Index.fault`.

---

## 7. Performance plan (the approved benchmark)

**Existing modes are not enough.**
- `colperftest` and `scrollperftest` (`test_modes.odin:27274, 27338`) build documents with `doc_from_content`, i.e. private memory. They never touch the mapped or file-backed path.
- `regextest` (`:8282`) and `lineidxtest` (`:39715`) test correctness, not throughput.
- `bench/harness` measures its own toy piece table, not product code.
- `drawcount` and `headless_gpu_init` (`:7746`) provide offscreen rendering to reuse.

### New mode: `newtpad bigfileperf <file> <out.txt>`

Results go to a file because the release build is GUI-subsystem. It is a measurement and exits 0, like `drawcount`/`jsonperf`; it is swept by diffing its output. It uses only public document APIs (`doc_open`, `doc_index_start`, `find_recompute` + wait, `doc_scroll`, `doc_scroll_to_fraction` (`doc.odin:4453`), `doc_ensure_cursor_visible` (`:5040`), `doc_draw` offscreen, `doc_save_err`). **So the same mode runs unchanged before and after the swap.**

| Metric | How |
|---|---|
| Open to first frame | `doc_open` → first offscreen `doc_draw` complete (ms) |
| Line-index build | `doc_index_start` → `doc_index_done` (ms); `/s` throughput |
| Wheel | 200 × `doc_scroll(±3)` at 20 random tops, each followed by a draw: p50/p99/max frame ms |
| Page | 200 × PgDn-equivalent plus draw |
| Jump to end | caret = length, `doc_ensure_cursor_visible`, draw |
| Scrollbar drag | 200 × `doc_scroll_to_fraction(random)`, each followed by a draw |
| Literal / regex search | `find_recompute` → done; MB/s; queries: rare literal, common literal, `\d{4}-\d\d` |
| Save | one-byte edit, then `doc_save_err` to a temp path on the same volume; MB/s |
| Memory | `GetProcessMemoryInfo` `PrivateUsage`, `WorkingSetSize`, `PeakWorkingSetSize` after open, index, search and scroll |
| Cache (after the swap) | `file_source_stats`: misses per frame, backend reads |

**Fixtures:** a new helper `newtpad mkfixture <path> <MB> [log|oneline]` writes to `%TEMP%`, never committed. Use the existing 1 GB `bench/data/test_1024MB.txt` plus a generated 4.5 GB log and a 1 GB single-line file.

**Cold versus warm:** warm = second run. Cold:
- First try: `CreateFileW(FILE_FLAG_NO_BUFFERING)` then close. On NTFS this should flush and purge that file's cache section when no other cached handle exists. **Unverified; T0 must prove it** by measuring the first-read time.
- Fallback: Wyatt runs Sysinternals `RAMMap -Es` (it needs admin, so it stays a manual owner-run step).

Run on the release build (`-o:speed`).

### Pass thresholds against the mmap baseline (recorded in `bench/RESULTS.md`)

| Metric | Warm | Cold |
|---|---|---|
| Open to first frame | ≤ max(1.2× baseline, baseline + 2 ms) | ≤ 1.5× |
| Index build (stride hash included) | ≤ 1.15× | ≤ 1.10× (I/O-bound) |
| Scroll p99 (all four kinds) | ≤ 16.6 ms **and** ≤ baseline + 1 ms | random-jump p99 ≤ 1.5× |
| Literal / regex throughput | ≥ 0.9× | ≥ 0.9× |
| Save throughput | ≥ 0.9× | — |
| Peak private bytes | ≤ baseline + 16 MB (1 GB and 4.5 GB) | same |
| Working set after search | expected far *below* baseline (mapped pages no longer count); report it, do not gate on it | |
| Lock (pass/fail) | truncate, `TRUNCATE_EXISTING`, `CREATE_ALWAYS` succeed with the tab open | |

---

## 8. Tests

### Infrastructure

There is **no precedent for a test that spawns a process.** `teartest` deliberately does not (`test_modes.odin:4927-4939`), and `plat.process_spawn` (`file.odin:887-918`) detaches and drops the handles.

Add `plat.process_run_wait :: proc(exe: string, args: []string, timeout_ms: u32) -> (exit_code: u32, ok: bool)`, which keeps `hProcess`, waits and reads `GetExitCodeProcess`. Spawn the test's own binary (`plat.exe_path`) in a helper mode:

`newtpad fsmutate <op> <path> [arg]`

- It does exactly one filesystem operation with raw Win32 calls and exits 0, or `GetLastError()`.
- Operations: `truncate`, `trunc_existing`, `create_always_smaller|same|larger`, `overwrite_inplace`, `extend`, `append`, `delete`, `rename_away`, `move_over`, `replacefile_over`, `delete_recreate`, `copytruncate`.
- It routes through `mode_done` and is registered with `modeguardtest` as a helper.

The operation names come from 06's matrix. An in-process handle would show the same sharing semantics (06 notes 1224 applies in-process), but a real second process is what the owner asked for and what a logger is.

### `newtpad extmutatetest` (new; one argument, exits non-zero, needs `NEWTPAD_SESSION_DIR`, added to HANDOFF §7's list)

**Fixture:** 17 MB on purpose, above the real threshold. A lowered-threshold variable for the fast cases is allowed, following the `reopen_transcode_max_bytes` precedent (`commands.odin:707`), but at least one case must stay above 16 MB. Old lines are `A%08d\n` and new lines `B%08d\n`, so **every 64 KB block differs** between versions and a splice is detectable.

For each operation × {clean, dirty (one inserted line at 1 MB, pin forced complete), dirty-unpinned (pin disabled through a test hook)}:

1. Open the document, wait for `doc_index_done`, and read 3 random regions (so some blocks are cached and some are not).
2. Spawn `fsmutate`. **Assert `exit == 0`.** The operation succeeded: no lock.
3. **No splice:** before any merge, read the whole document in 64 KB steps through `pt_read`. Each step must equal the *old* bytes at that offset, or have raised `pt.fault`. A step that equals the new file's bytes where old ≠ new is FAIL.
4. Call `doc_disk_change(d, plat.file_stamp(path))` and then run the fault hook. Assert:
   - clean → `doc_debug_string == bytes on disk`, or `disk_gone` with the old content for delete and rename;
   - dirty and pinned → buffer == old + edit exactly, `disk_changed` set;
   - dirty and unpinned, hard operations → `src_damaged`, and the buffer never contains a `B` line.
5. Dirty: `doc_save_err` to the original path → the file == old + edit (pinned). For unpinned, damaged documents: `.Source_Changed` and the disk file is untouched.
6. Autosave after a hard change on an unpinned document → the previous `backup-N` is unchanged.
7. The process survives every case. There is no fault path left to crash, but the run itself is the assertion.

**Plus:**
- The **06-01 case** in `watchtest`: `"alpha\ngamma\n"` → rewrite to `"alpha\nbeta\ngamma\n"`; assert the content equals the file.
- A **same-ID rewrite-larger** case where only a sampled stride differs.
- A **replace-by-rename** case where head and tail are identical, so only the ID check can catch it.

**06-03 race:** a test hook `when NEWTPAD_TESTS { file_read_hook: proc() }` runs between S0 and the read and appends a line. That makes the old 2/300 statistical race deterministic. Assert `pt.length == disk_stamp.size`, and that the next `doc_disk_change` absorbs the line.

**Migrated fault-injection tests:**
- `lineidxtest` `li_part_fault` (`test_modes.odin:1637-1680`) and the case at `:37767-37791` swap `base.safe_copy` for a faulting copy. They move to a **faulting test `Source`**: `base.Source{impl = &state, read = failing_read, len = …}` that zero-fills and returns short. The program-level index and search code therefore sees exactly the backend's refusal.
- `piecetable_test.odin` gains cross-block cases with a tiny-block fake source: a read spanning 3 blocks and 2 pieces, a short read mid-piece raising `fault`, and a view surviving edits over a file-backed-shaped source.

**New `srctest` (one argument):** exercises `File_Source` directly:
- LRU eviction at 129 blocks;
- the memo;
- a short read at end of file;
- shrink → hard and `Frozen` (no later disk reads, checked through `backend_reads`);
- a stride-hash mismatch → hard;
- `Grown` stays soft;
- the pin swap under a concurrent stream reader;
- the retired handle not closed while a worker runs.

### Sabotage for each (development-loop §3: record the FAIL output)

| Guard | Sabotage | Must fail in |
|---|---|---|
| No lock | Keep `CreateFileMappingW`/`MapViewOfFile` in `file_source_open` | `extmutatetest` step 2 (exit 1224) |
| Post-read stamp check | Skip `file_source_live_stamp` after the fill | step 3 for `truncate`/`create_always_smaller` |
| Stride-hash verify | Skip the hash compare | step 3 for `create_always_larger` and `overwrite_inplace` (mtime-equal variant set through `SetFileTime`) |
| Frozen after hard | Clear the state after reporting | step 3 (a later read serves `B`) |
| 06-01 prefix check | Remove step 4 of absorb | `watchtest` 06-01 case |
| ID check | Remove step 2 of absorb | the replace-by-rename case |
| Vacuous compare | Compare file-backed head/tail against `pt_read` instead of the snapshots | the `create_always_larger` clean case |
| 06-03 | Move S0 after the read | the deterministic race hook |
| Pin | Disable `doc_pin_poll` | dirty-pinned row, step 4 |
| Save abort | Remove the post-loop check | step 5, unpinned row |
| Backup keep | Write the backup regardless | step 6 |
| Watcher ID 0 rule | Use `==` instead of `file_stamp_same` | `diskstamptest` restored-tab case (spurious `disk_changed`) |

---

## 9. Task breakdown (dependency order; every commit builds)

Verify each commit builds with the `git archive` loop in development-loop §5.3.

**T0 — Baseline.**
- Add `bigfileperf`, `mkfixture`, and a `file_source_stats`-free path, so the mode runs on today's mmap.
- Verify the cold-cache purge method.
- Record the 1 GB / 4.5 GB / 1 GB-single-line × cold/warm baseline in `bench/RESULTS.md` (new dated section).
- No product change.

**T1 — Second-process harness and lock matrix.**
- `plat.process_run_wait` and the `fsmutate` helper mode.
- A measurement mode `lockprobe` that prints the 06 matrix for {no holder, mapping held, plain share-all handle held}, plus exFAT/FAT where available (D8).
- No pass/fail yet, because the mapping row fails by design on `main`.

**T2 — Stamps and 06-03 / 06-07.**
- `File_Stamp` gains `vol`/`id`; `file_stamp` goes through a `FILE_READ_ATTRIBUTES` handle; `file_stamp_same`; the watcher uses it.
- Session format 7 persists the ID.
- `file_read_snapshot` (stamp before the read, retry) replaces `os.read_entire_file` (`file.odin:188`).
- `doc_open`/`doc_reload_forced` take the returned stamp (deletes the UI stat at `doc.odin:2279, 3553`).
- Tests: deterministic race hook; `diskstamptest` restored-ID case.

**T3 — 06-01 and 06-06 on today's code.**
- Extract `doc_disk_change` from `main.odin:1525-1574`.
- `doc_absorb_append(doc, now: File_Stamp)` with the ID gate and prefix verification: full compare ≤ 1 MB, head/tail snapshots for mapped documents.
- The save aborts on fault → `Write_Error.Source_Changed`.
- The backup and handover keep the last good copy on fault.
- Also fixes the 06-09 line (`detect_line_ending(head[:n])`).
- `watchtest` cases.

**T4 — `base.Source` over the existing mapping (no behaviour change).**
- `Source`, `src_read` with a memory backend; `guarded` → `safe_copy`.
- `Piece_Table.src`, `pt_init_src`, `pt_view(stream)`, `pt_read_ex`; `read_rec` zero-fill and fault.
- `Line_Index.content` → `src` (the worker always copies when guarded; `idx.guard` removed); `doc_set_line_ending` (`:3424`); `doc_line_no_at` uses `idx.total`.
- `doc_is_file_backed` replaces the `fv.mapped` predicates.
- Migrate the test injections at `test_modes.odin:1668, 37782, 1003, 1014, 1718, 15665` to a faulting `Source` and `doc_original_bytes`.

**T5 — `File_Source` (platform), not yet used by documents.**
- Overlapped held handle, cache, stream bypass, `SRC_BULK`, post-read stamp, states, `Frozen`, trim, stats.
- `srctest`.

**T6 — Stride hashes.**
- `base.stride_hash` (with an `odin test`); the index worker publishes into `File_Source` when file-backed; fill and stream verification; absorb sampling.
- `#assert(SRC_BLOCK == LINE_CKPT_STRIDE)`.
- Re-run `bigfileperf` for the index-build cost (D11).

**T7 — Pin.**
- `file_source_pin_start/poll`; spool path; the free-space check; `doc_pin_poll` in the frame loop; joined in `doc_close`.
- `src_damaged` state, its status text, and the save confirm.
- `srctest` pin cases.
- A no-op for memory documents, so it still lands safely before the swap.

**T8 — The swap.**
- `doc_open` uses `File_Source` for files ≥ `FILE_SOURCE_THRESHOLD` on a local NTFS/ReFS fixed volume (D3, D8).
- Sniff, eol and BOM come from the head block; non-UTF-8 → a stream-read private copy, then close the source.
- Delete the mapping path, `doc_detach_mapping` and `main.odin:1544`; rewrite `doc_recover_from_fault` per §4.
- `file_source_trim` on deactivate.
- `extmutatetest` lands green.
- `bigfileperf` after-numbers against the T0 thresholds; failing a threshold blocks the merge.

**T9 — Remove the SEH shim and amend the docs.**
- Everything in §6.
- CLAUDE.md Buffer row: "copy small files into private memory, **read large ones in blocks on demand** through a held share-everything handle and a per-document block cache; a dirty large document's original is spooled privately". Delete the "Mapped reads go through the SEH shim" sentence.
- The rule text from §3.
- Comments that cite mmap: `file.odin:1-4`, `commands.odin:682-705`, `lex_index.odin:21-33, 73`, `markdown.odin:3021-3030`, `session.odin:89-92`, `watch.odin:8`.
- HANDOFF §6 entry, version bump.

**T10 (optional, recommended) — Flat-memory tail-follow.**
- For a clean, unpinned file-backed document whose ID is unchanged, absorb extends the source (`len += n`, an original piece appended at the end) instead of copying into the add arena. Memory stays flat while tailing a log for days.

**Do not cut a release between T8 and T7's completion.** T7 lands before T8 in this order, so the merged batch is always safe.

**Separate but adjacent:** 08-02 and 08-03 (reload strands follow) are not in this batch. T8 turns more changes into reloads, so 08-03's "was at EOF → new EOF" should land first or alongside.

---

## 10. Risks and open decisions (each with a recommended answer)

| # | Decision / risk | Recommendation |
|---|---|---|
| D1 | Pin on first edit costs a full background copy (disk space = file size; about 3 s per 4 GB warm on NVMe, much longer on an HDD; SSD writes). The alternative is detect-only (`src_damaged`, no copy). | **Pin.** Data loss is priority #1 and every precedent keeps a private copy. Show progress; fail loudly on low space. |
| D2 | Spool location. The session dir is `%APPDATA%` (Roaming) (`session.odin:311-315`), and a multi-GB file in a roaming profile is wrong. | **`%LOCALAPPDATA%\Newtpad\spool`**, overridden by `NEWTPAD_SESSION_DIR` for tests; `DELETE_ON_CLOSE`. Sweep leftovers in `session_sweep_tmp`. |
| D3 | Large files on remote or removable volumes: file source, or a private RAM copy as today? | **Keep the RAM copy** (today's `!drive_is_fixed_live` branch). Main-thread misses on SMB could block for the redirector timeout, and the watcher header forbids that. |
| D4 | Block 64 KB × 128 = 8 MB per document; trim on deactivate. | **Yes**; resize from T8's miss counts. |
| D5 | Overlapped versus synchronous handle. | **`FILE_FLAG_OVERLAPPED`** (no file-object serialization between the main thread and workers). Confirm in T0/T5 by timing a main-thread miss under a concurrent worker. |
| D6 | Rule wording. | The text in §3. |
| D7 | Threshold. | **Keep 16 MB.** |
| D8 | A held handle on exFAT/FAT (including USB SSDs reporting `DRIVE_FIXED`, 06-11) may block delete-then-recreate and "Safely remove". Unmeasured. | Check `GetVolumeInformationByHandleW`; **file source only on NTFS/ReFS**, everything else takes the RAM-copy branch. T1 measures it where a volume is available. |
| D9 | After delete or replace, the orphaned old file's clusters stay allocated while the tab is open (same as mmap today). | **Accept and document.** A clean document reloads on replace, which releases it. |
| D10 | Undetectable window: in-place change to a not-yet-hashed stride with an unmoved mtime. | **Accept**; name it in the code comment. The pin narrows it for dirty documents. |
| D11 | The stride hash adds CPU to the index build. | **Accept if ≤ 15%** (T0/T6 measure it); otherwise hash only on demand. |
| D12 | Hot exit for dirty documents over 128 MB through a persisted spool and piece list. | **Follow-up batch**; out of scope here. |
| D13 | After save, rebase onto the new file (dropping the spool and old handle) versus keeping the source. | **Keep** (undo snapshots reference the old offsets; parity with today). |
| D14 | Large UTF-16/CP1252 files remain full RAM transcodes. | **Out of scope**; unchanged. |
| R1 | The cache's main-thread-only invariant is easy to break later (a new worker using `pt_read` on the live tree). | Debug-build thread assert on the cached path. `pt_view` defaults to `stream = true`. |
| R2 | ID-unknown stamps from older sessions. | `file_stamp_same` treats 0 as unknown; format 7 persists the ID. |
| R3 | T8 changes the open path for every large file at once. | T0/T8 benchmark gate, `extmutatetest`, and Wyatt's live pass on a 4 GB log before the release. |

### Critical files for implementation
- `E:\Code\Newtpad\src\base\piecetable.odin`
- `E:\Code\Newtpad\src\platform\file.odin` (plus a new `E:\Code\Newtpad\src\platform\file_source.odin`)
- `E:\Code\Newtpad\src\program\doc.odin`
- `E:\Code\Newtpad\src\program\main.odin` (watcher merge `:1525-1574`, fault hook `:1704`)
- `E:\Code\Newtpad\src\program\session.odin` and `E:\Code\Newtpad\src\program\test_modes.odin`

---

## Owner decisions (Wyatt, 2026-12-09)

- The direction is approved: no memory mapping; index and read on demand; design document and benchmark first.
- D1: **Pin.** Copy the original to a private spool on the first edit of a large file.
- D6 / §3: **Held share-everything handle.** The rule text in §3 replaces "never held handles".
- D3 / D8: **Block reads only on local NTFS/ReFS.** Network, removable and other file systems keep the private RAM copy.
- All other decisions stand as recommended until a measurement says otherwise.

## Amendment 1 (2026-12-09): the held handle blocks rename-over; open only while reading

**Measured by `lockprobe` (T1), NTFS and ReFS identical.** A plain handle held with
share-read|write|delete and no mapping makes `MoveFileExW(MOVEFILE_REPLACE_EXISTING)` over the
file fail with ERROR_ACCESS_DENIED (5). Every other operation in the matrix succeeds. Today's
mapping allows that call and blocks truncate / TRUNCATE_EXISTING / CREATE_ALWAYS / copytruncate
with 1224. Section 3's claim that a held share-everything handle "blocks no rename, delete,
truncate, overwrite or replace" is therefore false, and D6 as first decided is withdrawn.

**Owner decision (Wyatt): open only while reading.** This replaces "held for the life of the tab"
everywhere in this spec:

- `File_Source` holds NO handle while idle. It opens the file (share-all, overlapped) on the first
  disk read of a burst and closes it a short time after the last read (idle close; start at
  250 ms and measure). A cache hit opens nothing.
- A background job (index build, search, pin) keeps the source open for its duration through a
  hold count (`file_source_hold` / `file_source_release`), so it does not reopen per block. This is
  the one accepted window in which a rename-over by another program can fail, and it is bounded by
  the job. `extmutatetest` must assert rename-over succeeds when no job is running and no read
  happened within the idle-close time.
- **Identity on every open.** Each open compares the handle's file ID, volume and size against the
  source's recorded identity before any byte is served. A different ID, or a size below
  `skip + len`, is a hard change (`Changed`, then `Frozen`): no byte of the new file is ever served
  at an old offset. This removes the "stale but consistent old file object" behaviour in section 3's
  table: after a replace or delete the old bytes are gone.
  - Clean document: reload (as before).
  - Dirty and pinned: unaffected; reads come from the spool, and the original is not opened again.
  - Dirty and not yet pinned: `src_damaged`, as in section 4. The pin worker holds the source open
    while it copies, so the exposed window is from the first edit to the start of the pin.
- D9 (clusters of a deleted file stay allocated while the tab is open) no longer applies.
- D13: after a save the source is re-pointed to the file just written (new identity) once undo
  no longer needs the old offsets, or stays on the spool; the implementer must decide with the
  undo snapshots in view and say which.
- Rule text for CLAUDE.md: "Never lock the user's file. No mapping is ever made of it and no handle
  is kept on it while idle: a large document opens it share-read|write|delete only to read, and
  closes it shortly after. `extmutatetest` measures every outside operation. A document with
  unsaved edits never depends on bytes another program can change: its original is copied to a
  private spool."

## Amendment 2 (2026-12-09): answers to the five problems T5 found in Amendment 1

T4 and T5 are merged (v0.99.0); nothing uses `File_Source` yet. The T5 implementer and its reviewer
found five gaps in Amendment 1. Decisions (engineering, inside the owner's rule "open only while
reading"):

- **(a) Reopen by identity, not by path.** `File_Source` reopens with `OpenFileById` (recorded
  volume + 128-bit ID), so a file another program RENAMES stays readable. A file that was deleted
  or replaced cannot be reopened: the source goes hard. The document layer then keeps what is
  cached and shows a clear state ("file is gone, N MB not available") with Close and Save As; a
  clean document reloads when a file exists at the path again. `OpenFileById` needs a volume hint
  handle: open the volume root (or the parent directory) only for the call, never hold it.
- **(b) Frozen document.** Clean: reload at once. Dirty and pinned: read the spool. Dirty and not
  yet pinned: `src_damaged` (read-only, save refused, a warning). The save abort on `pt_faulted`
  (v0.96.0) stays the last line of defence.
- **(c) Sliced holds.** A background job (index, search, pin) never holds the handle longer than
  about 50 ms: it releases and re-acquires between slices; each re-acquire repeats the identity
  check. Measured reopen cost on an unchanged warm file: 77 / 127 / 1649 µs (min / median / max),
  so the overhead is about 0.25%. `extmutatetest` must show a second process's rename-over
  succeeding DURING a long job within a short retry budget.
- **(d) Idle time stays 250 ms** for every tab, the active one included.
- **(e) Changed → Frozen** is done by the main thread's per-frame poll, next to
  `doc_fault_pending`: it runs the reaction in (b), then calls `file_source_freeze`. Reads are
  already refused from `Changed` onward, so the timing affects bookkeeping, not data safety.

Carried from the T5 review (fix before T8 wires the source in): a transient sharing violation
(error 32/33) on open must retry and then refuse WITHOUT going hard; `file_source_open` refuses a
volume with no file ID; `srctest` must detect a lock held across I/O; `markdown.odin` still reads
`fv.mapped`; assert `users == 0 && holds == 0` in `file_source_close`; a failed `CreateEventW` must
not return a short read with state `Ok`. For T8: recover/detach copy `doc.original`, which is nil
for a file source; the `doc_open` sniff, transcode and verify snapshot read `fv.bytes`; save's
`MoveFileExW` fallback fails with error 5 while our own handle is inside its idle window, and the
source must be rebased after the commit. `atomic_write_commit` gets a short retry (about
10/20/40/80 ms) on errors 32/5/1175/1176 around `ReplaceFileW` and around the `MoveFileExW`
fallback (the cause of `longpathtest`'s flake, and a real intermittent in save).

## Amendment 3 (2026-12-10, measured): third-party savers during a held job

A long job (the index, the pin) holds the source's handle for 50 ms slices. The branch's review
measured what that does to a save from another process landing while a multi-GB index runs, 12
attempts each:

| Saver, while a job holds the source (50 ms slices) | Lands |
|---|---|
| Newtpad's own save (`ReplaceFileW`, 10/20/40/80 ms retry) | 12/12, first try |
| a `MoveFileExW` saver with sleeping backoff | 0/12 |
| the same, with the handle closed ~10 ms in every 50 ms slice | 12/12, at +22 % warm index cost |

**Decision for T8: keep 50 ms slices with NO forced gap by default.** Newtpad's own saves are
unaffected; the cost falls on third-party savers that rename over the file while a multi-GB job
runs. The forced ~10 ms gap per 50 ms slice is the known remedy, at +22 % warm index cost: adopt
it if a user reports a failed save during an index or pin. Not implemented.
