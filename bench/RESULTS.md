# Buffer benchmark — results

## Fragmentation spike (2026-07-18)

Purpose: the devil's-advocate pass identified the load-bearing assumption of the
whole buffer benchmark — *"a piece table measured fresh (1 piece) represents its
steady-state performance."* This spike falsifies or confirms it before building
the full harness. Source: `bench/frag_spike.odin` (64 MB in-memory original,
50k scattered single-char inserts, linear piece list).

### Numbers (Odin `-o:speed`, this machine)

| measurement | result |
|---|---|
| raw contiguous scan (64 MB, count 'z') | ~21 ms (cold, ran first) |
| piece scan, fresh (1 piece) | ~12 ms |
| piece scan, fragmented (100k pieces) | ~12 ms |
| **scan slowdown from fragmentation** | **1.03×** |
| insert batch, first 5k (→10k pieces) | 6.3 ms |
| insert batch, last 5k (→100k pieces) | 147 ms |
| **insert scaling (last/first batch)** | **23.6×** |
| avg bytes/piece at 100k pieces | 671 |

### Findings

1. **Fragmentation does NOT hurt whole-buffer scan (1.03×).** Walking a 100k-piece
   list to scan every byte is as fast as scanning one contiguous piece — the
   per-boundary overhead is negligible when average piece size is hundreds of
   bytes. **The A1 fear (search collapses after editing) is refuted** for
   sequential scan. Filter-as-you-type over a piece table is viable.
   - Caveat: not tested at pathological avg-piece << 100 bytes (would need
     millions of pieces on 64 MB), but insert cost (below) makes reaching that
     state impractical anyway.
   - The "fresh 0.58× vs raw" line is a cache-warming artifact (raw scan ran
     first, cold); both warm scans are ~12 ms. Not a real piece-table win.

2. **A naive linear-piece-list piece table has O(n²) insert (23.6× scaling).**
   Each insert does a linear find + `inject_at` shift, both O(pieces). Confirmed
   quadratic. A linear-list piece table is **dead for heavy/scattered editing.**
   To be a viable contender a piece table MUST be a **piece *tree*** (balanced /
   red-black, VS Code "piece tree" style) for O(log n) insert — the exact
   complexity HANDOFF §3 hoped to avoid, now confirmed mandatory.
   - Note: scattered random inserts are worst-case for *both* structures. A gap
     buffer also pays O(n) per *random* insert (gap move), but real typing is
     *local* (gap already at cursor → O(1)). The scattered case models
     multi-cursor / bulk edits.

### Decision impact

The benchmark's central question **changes**:
- OLD: "Does piece-table search collapse under fragmentation?" → **No.**
- NEW: "Is a piece-*tree*'s implementation complexity worth it over a gap
  buffer's simplicity?" — given gap buffer's O(n) gap-move and O(filesize) open
  vs piece table's O(1) open + never-lock + free undo.

Implication for the full harness: the piece-table contender must be implemented
as a **piece tree**, or it loses on insert by construction. That raises the cost
of the piece-table path and must weigh in the final call (and strengthens the
"gap buffer under a size threshold" hybrid option).

Still to measure in the full harness (per the revised methodology): random
viewport-extract (per-frame hot path), never-lock + file-changed-underneath
correctness (pass/fail), private/committed memory at open and post-scan, cold
open asymptotics, varied search selectivity + single-line file, controlled
allocators.

## Targeted harness (2026-07-18)

Source: `bench/harness/main.odin` (naive array, gap buffer, mmap piece table).
Real files 10/100/1024 MB. Odin `-o:speed`, this machine.

| workload | naive | gap | piece (mmap) |
|---|---|---|---|
| open 10 MB | 7.1 ms | 6.6 ms | **0.08 ms** |
| open 100 MB | 62.8 ms | 57.0 ms | **0.10 ms** |
| open 1 GB | 596 ms | 572 ms | **0.12 ms** |
| private mem after 1 GB | 1024 MB | 1025 MB | **0 MB** (file-backed) |
| local typing / insert (median) | 2.7 ms (dead) | **~0 ns** | 2.6 µs |
| local typing / insert (p99) | 6.7 ms | 0.65 ms | 9.1 µs |
| viewport 4 KB read (median) | 0.4 µs | 1.7 µs | 2.3 µs |
| whole 1 GB scan | 186 ms | 197 ms | 409 ms cold / 196 ms warm |
| rename while mapped | n/a | n/a | **PASS** |

Reads:
- **Open + memory are decisive.** naive/gap open is O(filesize) (~0.57 ms/MB) and
  commits the whole file to *private* RAM. At 1 GB: 0.6 s + 1 GB; at 8 GB: ~5 s +
  8 GB. The piece table (mmap) opens in O(1) at any size with ~0 private memory
  (original is file-backed, reclaimable). **Only the mmap approach meets "opens
  any file instantly incl. multi-GB, low memory."** Gap/naive are disqualified
  for large files.
- **Typing:** gap ~0 ns (O(1) at cursor) is its one real win; piece 2.6 µs is
  imperceptible; naive 2.7 ms/keystroke (memmoves half the file) is dead.
- **Viewport extract** (the per-frame hot path) is trivially sub-frame for all
  three (piece 2.3 µs on a fresh/lightly-edited buffer).
- **Scan:** piece cold 409 ms is the lazy page-fault-in (the read cost naive/gap
  paid at open); warm it's 196 ms ≈ the others. Piece defers the read to
  touch-time — the viewport-first win: only visible pages fault in.

## Adversarial "break the winner" pass + verification (2026-07-18)

Spawned a devils-advocate agent on the emerging winner (piece-tree over
lifetime-mmap). It raised 7 attacks; the headline one was **empirically tested
and REFUTED**, the rest stand as needs-mitigation:

- **[REFUTED by direct test]** "A live mapping blocks DELETE → never-lock
  violation." `bench/lock_test/main.odin` on this Win11 (26200): `DeleteFileW`
  while mapped **succeeds**, the file is removed from the namespace, and the
  mapped view keeps reading the unlinked data (no crash) — modern NTFS
  POSIX-unlink semantics (Win10 1709+). Rename also succeeds. **Never-lock is
  honored for delete AND rename.** Caveat: verify on FAT32/USB and SMB paths
  (older/remote filesystems may differ) — treat those as copy-on-open.
- **[valid, needs-mitigation]** Truncate/shrink-underneath (or NTFS-*compressed*
  files, which is routine) faults on access (`EXCEPTION_IN_PAGE_ERROR`). Mechanism
  fix: guard mapped reads with **frame-scoped SEH `__try/__except`** (NOT global
  `AddVectoredExceptionHandler` — wrong tool, can't cleanly resume, and would see
  D3D/DWrite COM exceptions), and/or do all mapped reads on **worker threads that
  copy into private memory** so the UI thread never faults a mapped page.
- **[valid]** Network-drive/USB stall: a page fault on a mapped view blocks the
  faulting thread for the SMB timeout (tens of seconds). Never fault mapped memory
  on the UI thread → same worker-copy rule.
- **[valid]** Live-append (log tail): the view is frozen at map-time size; growth
  needs an explicit remap-on-grow protocol (feeds the V2 tail feature).
- **[valid]** 1 GB single-line file: the buffer open is O(1), but the **line-index**
  (scrollbar extent, go-to-line, viewport line layout) is the hidden O(n) cost —
  a separate background/cancellable subsystem, not a buffer concern. Its acceptance
  test is the single-line file.
- **[valid]** Empty/zero-byte file: `CreateFileMapping` fails on 0 bytes → need a
  floor case (copy/empty-buffer path).
- **[valid]** Two paths (copy small / mmap large): define save + undo uniformly to
  avoid mode-boundary bugs.

## DECISION (recommended)

**Buffer = piece TREE (RB-balanced) over the original, with the original mmapped
for large files and copied into the add-arena for small ones.**
- Piece *tree* (not linear list) — frag spike settled this (linear = O(n^2)).
- mmap large / copy small — copy below a generous threshold is crash-immune and
  simple; the mmap's only real payoff (instant open, ~0 memory) matters only for
  big files. Mmap honors never-lock (delete + rename verified).
- Mitigations to bake in (not optional): SEH-guarded mapped reads on worker threads
  only; empty-file floor case; remap-on-grow for tails; a separate background
  line-index subsystem for the "instant open" product promise.

This upgrades the locked decision "Piece table over mmapped original + append arena —
*pending week-1 benchmark*" line from PENDING to **DATA-VALIDATED**, with the
piece-tree + copy-small-mmap-large + SEH-worker-reads refinements.

---

## Big-file baseline on the mapped storage (2026-12-09, block-read spec T0)

The "before" for the block-read spec's storage swap (T8,
`docs/superpowers/specs/2026-12-09-block-read-source-design.md` section 7): every
number here is today's `main` (v0.99.0, `7321932`), which still MAPS any file of
16 MB or more. T8's after-run is judged against these medians with the thresholds
at the end of this section.

**Machine.** Intel i9-13900K, 64 GB RAM, NVMe SSDs; `%TEMP%` on C: (NTFS), the
`bench/data` fixture on E: (**ReFS** -- corrected 2026-12-10; this line said NTFS,
while every raw `test1024` output in the directory below says `volume ReFS`).
Windows 11 Pro 26300. So `test1024` measures the mapped path on ReFS and the two
`mkfixture` files measure it on NTFS.

**Build.** `build.bat release tests` (`-o:speed`, harness compiled in, console
subsystem), copied aside before the runs so later builds in the worktree could not
touch it. The only change from `main` is the measurement mode itself: two queries
were added to `bigfileperf` (below).

**Method.** `newtpad bigfileperf <file> <out.txt>` warm x3 and `--cold` x3 per
fixture (`--cold` = the FILE_FLAG_NO_BUFFERING open+close purge T0 verified,
`cold_purge_opened = 1` in every cold run). Before each run the total CPU was
sampled for 5 s (`\Processor(_Total)\% Processor Time`, 1 s x 5) and the run
waited while it was 15% or more. It never had to wait. Medians and [min-max] of
the three; the raw `out.txt` of every run and the load log are in
`bench/bigfileperf/2026-12-09-before/`.

| fixture | warm runs: load | cold runs: load |
|---|---|---|
| `log4608` -- `mkfixture %TEMP%\np_bench_4608.log 4608 log` (4.5 GB, 46.7 M lines) | 8.9 / 6.9 / 3.7 % | 7.5 / 3.3 / 3.8 % |
| `oneline1024` -- `mkfixture ... 1024 oneline` (1 GB, one line) | 4.3 / 3.1 / 7.6 % | 3.7 / 3.1 / 5.3 % |
| `test1024` -- `bench/data/test_1024MB.txt` (1 GB, 18.2 M lines, not a mkfixture log) | 3.6 / 2.4 / 4.6 % | 5.3 / 2.8 / 4.2 % |

**Reading the search rows.** The find bar stops at 100,000 matches. `the` hits the
cap after 66.8 MB of the generated logs and `\d{4}-\d\d` after 9.8 MB, so those two
rows time the MATCH path over a few MB, not a scan of the file. Two queries were
added that match nothing and therefore scan every byte: `status=999` (literal) and
`status=9\d\d` (regex; the fixture's status is only ever 200, 404 or 500). Those,
and `FATAL` (214 matches in the 4.5 GB log), are the real throughputs. In
`test1024` neither `FATAL` nor `\d{4}-\d\d` occurs, so both are whole-file there.

**Reading the cold rows.** The purge runs before the open, so cold affects open
and the index build (which reads every byte); by the time the scroll, search and
save phases run, the index has made the file warm again. Cold scroll/search/save
numbers are therefore warm numbers measured a second time, and their spread is the
honest noise figure for a single-run p99 (wheel p99 0.97-2.47 ms warm on the same
file, for example).
#### log4608

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 5.590 [5.580-5.772] | 9.274 [8.716-9.858] |
| index build (ms) | 4,009.946 [3,888.403-4,021.477] | 5,600.038 [5,589.347-5,678.461] |
| index throughput (MB/s) | 1,149.143 [1,145.848-1,185.062] | 822.852 [811.487-824.425] |
| wheel p50 (ms) | 0.551 [0.540-0.562] | 0.550 [0.541-0.566] |
| wheel p99 | 2.219 [0.967-2.471] | 2.534 [2.273-3.196] |
| wheel max | 2.593 [2.497-3.064] | 3.198 [2.356-3.202] |
| page p50 | 0.644 [0.644-0.650] | 0.639 [0.633-0.656] |
| page p99 | 0.955 [0.940-1.018] | 2.546 [1.178-2.901] |
| page max | 1.041 [1.025-1.070] | 2.691 [1.193-4.924] |
| jump-to-end p50 | 0.617 [0.613-0.629] | 0.635 [0.608-0.639] |
| jump-to-end p99 | 0.755 [0.700-0.814] | 0.833 [0.692-1.139] |
| jump-to-end max | 0.755 [0.700-0.814] | 0.833 [0.692-1.139] |
| scrollbar drag p50 | 0.501 [0.500-0.506] | 0.505 [0.497-0.515] |
| scrollbar drag p99 | 0.778 [0.768-0.794] | 0.763 [0.625-3.655] |
| scrollbar drag max | 0.782 [0.770-3.418] | 2.748 [0.745-3.890] |
| rare literal `FATAL` (MB/s, whole file) | 524.467 [489.958-544.974] | 541.215 [539.291-554.615] |
| common literal `the` (MB/s, capped) | 482.131 [465.768-485.079] | 458.660 [417.259-493.847] |
| ...MB scanned before the cap | 66.812 [66.812-66.812] | 66.812 [66.812-66.812] |
| regex `\d{4}-\d\d` (MB/s) | 32.915 [32.332-34.331] | 33.919 [32.671-34.006] |
| ...MB scanned | 9.799 [9.799-9.799] | 9.799 [9.799-9.799] |
| whole-file literal `status=999` (MB/s) | 442.847 [437.449-477.884] | 463.907 [461.416-473.059] |
| whole-file regex `status=9\d\d` (MB/s) | 129.411 [124.188-130.027] | 133.336 [131.242-135.538] |
| save (MB/s) | 1,136.754 [1,124.684-1,147.425] | 1,173.886 [1,171.555-1,179.676] |
| private after open (MB) | 104.430 [104.082-105.027] | 103.793 [103.363-104.031] |
| private at end = peak private (MB) | 182.551 [154.406-182.676] | 240.449 [225.062-254.508] |
| working set after search (MB) | 4,748.895 [4,720.195-4,752.930] | 4,806.758 [4,792.449-4,821.277] |
| peak working set (MB) | 4,763.312 [4,734.949-4,767.383] | 4,821.199 [4,806.891-4,835.816] |

#### oneline1024

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 7.910 [7.803-8.077] | 10.060 [9.435-12.022] |
| index build (ms) | 856.876 [853.295-887.518] | 1,169.797 [1,152.471-1,180.644] |
| index throughput (MB/s) | 1,195.038 [1,153.780-1,200.054] | 875.365 [867.323-888.525] |
| wheel p50 (ms) | 2.385 [2.384-2.431] | 2.390 [2.342-2.397] |
| wheel p99 | 4.374 [2.993-4.491] | 3.367 [2.886-4.403] |
| wheel max | 4.508 [3.649-4.582] | 4.439 [3.524-4.474] |
| page p50 | 2.564 [2.539-2.616] | 2.575 [2.532-2.593] |
| page p99 | 4.280 [3.272-4.765] | 4.769 [3.139-4.853] |
| page max | 4.649 [3.494-4.766] | 4.874 [3.393-5.034] |
| jump-to-end p50 | 2.795 [2.770-2.805] | 2.800 [2.790-4.340] |
| jump-to-end p99 | 3.194 [2.970-4.577] | 3.665 [2.911-11.547] |
| jump-to-end max | 3.194 [2.970-4.577] | 3.665 [2.911-11.547] |
| scrollbar drag p50 | 2.345 [2.326-2.414] | 2.356 [2.318-2.406] |
| scrollbar drag p99 | 3.151 [3.029-3.703] | 3.629 [3.218-4.536] |
| scrollbar drag max | 3.231 [3.173-3.744] | 3.667 [3.634-5.180] |
| rare literal `FATAL` (MB/s, whole file) | 516.137 [512.438-530.128] | 519.369 [518.165-527.573] |
| common literal `the` (MB/s, capped) | 433.179 [420.148-459.552] | 457.205 [386.221-498.452] |
| ...MB scanned before the cap | 66.812 [66.812-66.812] | 66.812 [66.812-66.812] |
| regex `\d{4}-\d\d` (MB/s) | 31.894 [30.020-32.738] | 33.367 [32.014-34.561] |
| ...MB scanned | 9.750 [9.750-9.750] | 9.750 [9.750-9.750] |
| whole-file literal `status=999` (MB/s) | 459.286 [456.855-472.075] | 453.311 [414.668-456.813] |
| whole-file regex `status=9\d\d` (MB/s) | 123.965 [122.798-133.727] | 123.771 [122.931-132.228] |
| save (MB/s) | 1,086.978 [1,085.260-1,089.782] | 1,085.499 [1,078.689-1,112.768] |
| private after open (MB) | 95.699 [95.410-96.055] | 95.562 [95.297-96.922] |
| private at end = peak private (MB) | 113.379 [113.301-114.055] | 113.332 [113.324-114.719] |
| working set after search (MB) | 1,104.770 [1,104.715-1,104.902] | 1,105.016 [1,104.934-1,105.203] |
| peak working set (MB) | 1,121.992 [1,121.941-1,122.129] | 1,122.227 [1,122.145-1,122.410] |

#### test1024

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 5.082 [5.027-5.334] | 8.233 [7.073-8.341] |
| index build (ms) | 861.876 [857.088-867.831] | 1,478.801 [1,475.702-1,500.837] |
| index throughput (MB/s) | 1,188.106 [1,179.954-1,194.744] | 692.453 [682.286-693.907] |
| wheel p50 (ms) | 0.474 [0.467-0.479] | 0.467 [0.467-0.473] |
| wheel p99 | 0.851 [0.684-3.856] | 0.708 [0.653-3.045] |
| wheel max | 3.347 [2.667-4.120] | 3.099 [0.691-3.307] |
| page p50 | 0.561 [0.561-0.567] | 0.564 [0.558-0.581] |
| page p99 | 0.831 [0.754-1.007] | 0.776 [0.721-0.827] |
| page max | 0.832 [0.821-1.028] | 0.823 [0.794-0.973] |
| jump-to-end p50 | 0.508 [0.506-0.510] | 0.517 [0.505-0.534] |
| jump-to-end p99 | 0.584 [0.575-0.762] | 0.659 [0.528-0.899] |
| jump-to-end max | 0.584 [0.575-0.762] | 0.659 [0.528-0.899] |
| scrollbar drag p50 | 0.426 [0.423-0.426] | 0.422 [0.416-0.427] |
| scrollbar drag p99 | 0.763 [0.675-0.790] | 0.622 [0.501-0.676] |
| scrollbar drag max | 0.803 [0.679-0.887] | 0.678 [0.511-0.733] |
| rare literal `FATAL` (MB/s, whole file) | 529.301 [516.463-536.759] | 543.082 [520.528-548.057] |
| common literal `the` (MB/s, capped) | 461.164 [402.021-471.690] | 464.477 [461.308-476.881] |
| ...MB scanned before the cap | 2.812 [2.812-2.812] | 2.812 [2.812-2.812] |
| regex `\d{4}-\d\d` (MB/s) | 48.458 [47.051-49.950] | 48.031 [47.921-48.107] |
| ...MB scanned | 1,024.000 [1,024.000-1,024.000] | 1,024.000 [1,024.000-1,024.000] |
| whole-file literal `status=999` (MB/s) | 624.549 [614.229-634.175] | 603.984 [581.428-639.454] |
| whole-file regex `status=9\d\d` (MB/s) | 206.308 [203.304-208.253] | 204.755 [202.678-207.391] |
| save (MB/s) | 947.914 [936.071-955.153] | 917.742 [917.084-918.810] |
| private after open (MB) | 96.316 [96.184-96.367] | 95.262 [94.781-95.520] |
| private at end = peak private (MB) | 144.059 [144.004-158.270] | 142.520 [128.848-171.727] |
| working set after search (MB) | 1,134.957 [1,134.875-1,149.402] | 1,134.566 [1,120.473-1,163.398] |
| peak working set (MB) | 1,145.090 [1,145.020-1,159.531] | 1,144.711 [1,130.547-1,173.512] |

### Pass thresholds for T8, against these medians (spec section 7)

Open: warm <= max(1.2x, baseline + 2 ms), cold <= 1.5x. Index (stride hash
included): warm <= 1.15x, cold <= 1.10x. Scroll p99 (all four kinds): warm <= 16.6
ms AND <= baseline + 1 ms; cold random-jump (jump-to-end and drag) p99 <= 1.5x.
Literal / regex throughput >= 0.9x (whole-file rows; the capped rows are listed
for completeness). Save >= 0.9x warm. Peak private <= baseline + 16 MB. Working
set after search: reported, not gated (it should fall far below these, since
mapped pages stop counting).

| threshold | log4608 | oneline1024 | test1024 |
|---|---|---|---|
| open -> first frame, warm (ms) | <= 7.59 | <= 9.91 | <= 7.08 |
| open -> first frame, cold (ms) | <= 13.91 | <= 15.09 | <= 12.35 |
| index build, warm (ms) | <= 4611 | <= 985 | <= 991 |
| index build, cold (ms) | <= 6160 | <= 1273 (re-measured; was 1287) | <= 1627 |
| wheel p99, warm (ms) | <= 3.22 | <= 5.37 | <= 1.85 |
| page p99, warm (ms) | <= 1.96 | <= 5.28 | <= 1.83 |
| jump-to-end p99, warm / cold (ms) | <= 1.76 / 1.25 | <= 4.19 / 5.50 | <= 1.58 / 0.99 |
| scrollbar drag p99, warm / cold (ms) | <= 1.78 / 1.14 | <= 4.15 / 5.44 | <= 1.76 / 0.93 |
| `FATAL`, warm / cold (MB/s) | >= 472.0 / 487.1 | >= 464.5 / 467.4 | >= 476.4 / 488.8 |
| `status=999`, warm / cold (MB/s) | >= 398.6 / 417.5 | >= 413.4 / 408.0 | >= 562.1 / 543.6 |
| `status=9\d\d`, warm / cold (MB/s) | >= 116.5 / 120.0 | >= 111.6 / 111.4 | >= 185.7 / 184.3 |
| `\d{4}-\d\d` whole file (test1024 only), warm / cold | -- | -- | >= 43.6 / 43.2 |
| save, warm (MB/s) | >= 1023.1 | >= 978.3 | >= 853.1 |
| peak private, warm / cold (MB) | <= 198.6 / 256.4 | <= 129.4 / 129.3 | <= 160.1 / 158.5 |

**Caveat on the scroll gates.** "<= baseline + 1 ms" against a single run's p99 is
tighter than this machine's run-to-run spread on the same build (test1024 wheel p99
0.68-3.86 ms warm). Judge T8 on medians of three runs, as here, and re-run a
failing family before reading it as a regression.

## Index cost of the stride hashes (2026-12-10, block-read spec T6)

The same three fixtures, method and machine as the baseline above, with the T6 build (`build.bat
release tests` of `feat/block-read-pin` before the rebase): the index worker of a mapped document
now hashes every 64 KB stride (`base.stride_hash`) as it scans. Load before each run 1.7-11.6 %,
never waited. Raw outputs in `bench/bigfileperf/2026-12-10-hash/`.

| index build, median (ms) | baseline | with hashes | change |
|---|---|---|---|
| log4608 warm | 4009.9 | 3987.4 | -0.6 % |
| log4608 cold | 5600.0 | 5906.6 | +5.5 % |
| oneline1024 warm | 856.9 | 905.7 | +5.7 % |
| oneline1024 cold | 1169.8 | 1351.4 | +15.5 % |
| test1024 warm | 861.9 | 876.4 | +1.7 % |
| test1024 cold | 1478.8 | 1505.4 | +1.8 % |

The one row over budget was re-measured **interleaved** (before, after, before, after... three
pairs, cold): before 1276.8 / 1277.3 / 1281.5 ms, with hashes 1309.6 / 1323.5 / 1428.5 ms -- a
median cost of **+3.6 %**. The 1169.8 ms baseline median came from a different hour of the same
disk; cold reads are what moved, not the hashing (a CPU cost, about 15-50 ms per GB whether warm or
cold). **Accepted: hashing stays in the index scan, no hash-on-demand.** Every other metric is
within the run-to-run spread of the baseline (search and save unchanged; scroll unchanged).

### The oneline1024 cold index row, re-measured (2026-12-10, review round 1)

The review found the T8 gate for this row (<= 1287 ms, 1.10x the T0 median) only 0.7 % above the
interleaved baseline median just above (1277.3 ms): a gate with no room in it, because the two
baselines came from different hours of the same disk. Re-measured on the **T0 baseline exe itself**
(`7321932`, `build.bat release tests`, built aside from a `git archive`), same fixture
(`mkfixture %TEMP%\np_bench_1024_oneline.txt 1024 oneline`, NTFS), same method, three `--cold`
runs on a quiet machine. Raw outputs and the load log in `bench/bigfileperf/2026-12-10-remeasure/`.

| run | load (5 s before) | index build, cold (ms) |
|---|---|---|
| 1 | 4.4 % | 1168.3 |
| 2 | 3.3 % | 1137.8 |
| 3 | 9.0 % | 1157.7 |
| **median** | | **1157.7** |

The same hour as the T0 median (1169.8 ms, -1.0 %), not the interleaved session's (1277.3 ms):
that session was the slow one. **The gate is recomputed from this median: 1.10 x 1157.7 =
1273 ms** (the table above is updated).

Then, still quiet, interleaved with the branch's head (`release tests`, stride hashes in the index
scan) to see what the gate leaves for T8:

| pair | baseline (ms) | with hashes (ms) |
|---|---|---|
| 1 | 1132.8 | 1188.9 |
| 2 | 1146.4 | 1273.1 |
| 3 | 1241.6 | 1323.6 |
| **median** | **1146.4** | **1273.1 (+11.1 %)** |

**This is the finding that matters for T8: the hashes alone put this row AT its gate** (1273.1
against 1273). The earlier "+3.6 %" came from the slow session, where cold reads dominated and
hid the CPU cost; on a quiet disk the one-line fixture's index is CPU-bound enough for the hash
(~15-50 ms per GB) to show. D11's 15 % hash budget still holds (+11.1 %), but the spec's T8 gate
"index build (stride hash included), cold <= 1.10x" leaves this row no room for the file source's
own cost. Not decided here; owed to T8 (HANDOFF §6do): either the gate is read against a
with-hashes baseline, or the hash gets faster.

## Big-file after-run on the file source (2026-12-10, block-read spec T8/T9)

The "after" for T8: the same three fixtures, the same harness, against the
baseline medians and the pass thresholds above. Every file of 16 MB or more now
opens through `plat.File_Source` (no mapping, no handle while idle; HANDOFF §6ea).

**Machine.** The same as the baseline: i9-13900K, 64 GB, Windows 11 Pro 26300,
`%TEMP%` on C: (NTFS), `bench/data` on E: (ReFS).

**Build.** `build.bat release tests` of `feat/block-read-swap` after the T9 commit
(`bcc78e2`), copied aside before the runs. The harness gained rows the baseline
does not have: `hash pass done, from open` (the stride hashes now run after the
line count, see below), `private idle` and `handle open while idle` (sampled once
the hash pass is done and the 250 ms idle close has fired), and a memory sample
after each scroll family.

**Method.** As the baseline: warm x3 and `--cold` x3 per fixture, CPU load sampled
for 5 s before each run, waiting while it was 15% or more (one wait, log4608 warm
2). Medians and [min-max]. Raw outputs and the load log are in
`bench/bigfileperf/2026-12-10-after/`.

**The index row changed meaning.** The baseline's `index build` included nothing
after the line count; T6 put the stride hashes inside the count, and T8 moved them
into a second pass after it (`index_hash_pass`), so the line count publishes first.
The gate says "stride hash included", so the index rows below are judged on `hash
pass done, from open`, which covers both passes and the open itself.

#### after: log4608

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 11.049 [10.592-14.243] | 16.863 [13.639-18.608] |
| index build (ms) | 1,953.402 [1,785.251-2,098.538] | 3,722.047 [3,574.804-4,500.906] |
| index throughput (MB/s) | 2,358.961 [2,195.815-2,581.149] | 1,238.029 [1,023.794-1,289.022] |
| hash pass done, from open (ms) | 3,570.432 [2,883.721-3,872.463] | 4,914.950 [4,376.996-5,617.421] |
| wheel p50 (ms) | 0.285 [0.257-0.335] | 0.279 [0.269-0.436] |
| wheel p99 | 2.525 [2.246-2.781] | 2.784 [2.302-3.566] |
| wheel max | 2.533 [2.513-3.042] | 3.642 [3.503-3.834] |
| page p50 | 0.272 [0.266-0.369] | 0.290 [0.272-0.299] |
| page p99 | 0.558 [0.502-3.031] | 0.595 [0.580-0.730] |
| page max | 2.578 [0.612-3.945] | 0.792 [0.670-2.227] |
| jump-to-end p50 | 0.426 [0.274-0.538] | 0.274 [0.264-0.280] |
| jump-to-end p99 | 0.516 [0.472-0.614] | 0.555 [0.485-0.651] |
| scrollbar drag p50 | 0.252 [0.246-0.424] | 0.255 [0.243-0.272] |
| scrollbar drag p99 | 0.485 [0.442-0.676] | 0.585 [0.421-0.631] |
| scrollbar drag max | 0.513 [0.484-0.705] | 0.621 [0.457-2.346] |
| rare literal `FATAL` (MB/s) | 509.021 [484.844-536.876] | 576.741 [558.477-605.091] |
| common literal `the` (MB/s, capped) | 410.512 [387.989-563.245] | 441.257 [421.243-598.455] |
| regex `\d{4}-\d\d` (MB/s) | 25.945 [23.929-26.333] | 28.449 [25.820-30.745] |
| whole-file literal `status=999` (MB/s) | 474.182 [454.603-485.899] | 461.743 [449.077-524.567] |
| whole-file regex `status=9\d\d` (MB/s) | 113.446 [109.430-115.613] | 116.904 [109.228-126.098] |
| save (MB/s) | 1,465.923 [1,192.737-1,539.161] | 1,427.610 [1,407.551-1,580.636] |
| private after open (MB) | 104.641 [103.898-104.969] | 103.621 [103.477-104.105] |
| private idle, after the hash pass (MB) | 103.637 [103.188-103.645] | 102.617 [102.477-103.234] |
| working set idle (MB) | 71.957 [71.652-75.352] | 71.820 [71.719-72.000] |
| handle open while idle | 0.000 [0.000-0.000] | 0.000 [0.000-0.000] |
| private after scroll (MB) | 199.680 [185.102-227.941] | 241.984 [227.750-242.309] |
| private at end = peak private (MB) | 202.770 [188.340-231.172] | 245.227 [230.918-245.516] |
| working set after search (MB) | 169.945 [155.609-202.250] | 213.215 [198.836-213.215] |
| peak working set (MB) | 184.504 [170.129-216.727] | 227.715 [213.406-227.758] |

#### after: oneline1024

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 10.399 [9.451-15.339] | 12.190 [12.110-12.739] |
| index build (ms) | 366.369 [363.716-478.923] | 781.559 [779.831-794.648] |
| index throughput (MB/s) | 2,794.994 [2,138.130-2,815.386] | 1,310.201 [1,288.621-1,313.106] |
| hash pass done, from open (ms) | 623.887 [556.556-997.433] | 956.604 [940.313-958.097] |
| wheel p50 (ms) | 1.920 [1.891-2.170] | 1.927 [1.923-1.975] |
| wheel p99 | 4.019 [2.980-4.429] | 3.360 [2.967-3.962] |
| wheel max | 4.167 [3.124-4.511] | 4.008 [2.985-4.323] |
| page p50 | 2.018 [2.004-2.095] | 2.031 [2.027-2.096] |
| page p99 | 3.277 [2.299-4.274] | 4.183 [3.726-4.222] |
| page max | 3.609 [2.937-4.303] | 4.239 [4.199-4.387] |
| jump-to-end p50 | 1.999 [1.985-3.009] | 2.041 [2.026-2.044] |
| jump-to-end p99 | 2.496 [2.310-4.110] | 2.403 [2.193-4.142] |
| scrollbar drag p50 | 1.967 [1.947-2.281] | 2.003 [1.969-2.028] |
| scrollbar drag p99 | 2.986 [2.968-4.388] | 2.987 [2.438-4.406] |
| scrollbar drag max | 4.070 [2.997-4.562] | 3.000 [2.652-8.388] |
| rare literal `FATAL` (MB/s) | 685.199 [584.300-703.452] | 698.136 [655.652-737.130] |
| common literal `the` (MB/s, capped) | 616.727 [609.340-619.871] | 631.843 [626.701-637.643] |
| regex `\d{4}-\d\d` (MB/s) | 33.736 [33.484-34.082] | 33.895 [33.567-34.077] |
| whole-file literal `status=999` (MB/s) | 630.998 [624.046-649.647] | 626.000 [602.211-654.740] |
| whole-file regex `status=9\d\d` (MB/s) | 128.095 [126.931-134.056] | 130.692 [121.758-131.327] |
| save (MB/s) | 1,490.425 [1,382.786-1,503.527] | 1,530.146 [1,455.997-1,558.720] |
| private after open (MB) | 101.711 [101.363-101.922] | 101.656 [101.398-102.688] |
| private idle, after the hash pass (MB) | 100.988 [100.621-101.195] | 100.996 [100.668-101.957] |
| working set idle (MB) | 70.277 [70.266-70.379] | 70.316 [70.219-70.516] |
| handle open while idle | 0.000 [0.000-0.000] | 0.000 [0.000-0.000] |
| private after scroll (MB) | 126.676 [126.477-127.227] | 127.582 [126.766-141.078] |
| private at end = peak private (MB) | 126.484 [126.418-127.004] | 127.387 [126.496-141.332] |
| working set after search (MB) | 96.031 [95.930-96.172] | 96.121 [95.867-110.305] |
| peak working set (MB) | 113.301 [113.191-113.391] | 113.398 [113.117-127.566] |

#### after: test1024

| metric | warm median [min-max] | cold median [min-max] |
|---|---|---|
| open -> first frame (ms) | 5.598 [5.184-6.094] | 8.537 [8.498-8.845] |
| index build (ms) | 364.245 [362.235-373.119] | 979.476 [976.862-984.893] |
| index throughput (MB/s) | 2,811.297 [2,744.433-2,826.898] | 1,045.457 [1,039.707-1,048.254] |
| hash pass done, from open (ms) | 567.740 [561.483-571.167] | 1,136.672 [1,134.919-1,146.066] |
| wheel p50 (ms) | 0.180 [0.178-0.187] | 0.192 [0.177-0.203] |
| wheel p99 | 2.589 [2.505-3.054] | 3.517 [2.368-3.697] |
| wheel max | 3.122 [2.612-3.164] | 3.749 [2.868-4.035] |
| page p50 | 0.181 [0.180-0.183] | 0.191 [0.188-0.194] |
| page p99 | 0.356 [0.324-0.382] | 0.347 [0.340-0.485] |
| page max | 0.382 [0.359-0.386] | 0.491 [0.355-0.627] |
| jump-to-end p50 | 0.188 [0.186-0.211] | 0.195 [0.190-0.221] |
| jump-to-end p99 | 0.235 [0.211-0.242] | 0.295 [0.249-0.396] |
| scrollbar drag p50 | 0.202 [0.202-0.208] | 0.225 [0.199-0.225] |
| scrollbar drag p99 | 0.410 [0.337-0.485] | 0.501 [0.314-0.503] |
| scrollbar drag max | 0.461 [0.376-0.486] | 0.537 [0.475-0.549] |
| rare literal `FATAL` (MB/s) | 720.411 [716.406-722.386] | 721.538 [714.820-727.426] |
| common literal `the` (MB/s, capped) | 568.492 [541.386-575.636] | 588.315 [459.604-610.352] |
| regex `\d{4}-\d\d` (MB/s) | 48.948 [48.946-50.615] | 48.408 [48.321-50.114] |
| whole-file literal `status=999` (MB/s) | 770.405 [763.520-771.743] | 769.039 [732.114-782.683] |
| whole-file regex `status=9\d\d` (MB/s) | 227.972 [203.059-228.079] | 228.898 [219.723-233.164] |
| save (MB/s) | 1,197.451 [1,169.417-1,199.254] | 1,231.072 [1,209.158-1,237.891] |
| private after open (MB) | 101.441 [101.297-102.922] | 101.695 [100.684-102.480] |
| private idle, after the hash pass (MB) | 100.746 [100.570-101.922] | 100.820 [99.961-101.605] |
| working set idle (MB) | 70.199 [69.938-70.418] | 69.984 [69.891-70.188] |
| handle open while idle | 0.000 [0.000-0.000] | 0.000 [0.000-0.000] |
| private after scroll (MB) | 198.480 [198.402-199.492] | 197.656 [170.066-241.844] |
| private at end = peak private (MB) | 200.363 [199.820-200.820] | 199.078 [171.383-243.172] |
| working set after search (MB) | 169.289 [169.141-169.559] | 169.137 [140.289-212.191] |
| peak working set (MB) | 179.484 [179.391-179.816] | 179.387 [150.516-222.434] |

### Gate verdicts (medians; threshold in brackets)

| row | log4608 | oneline1024 | test1024 |
|---|---|---|---|
| open -> first frame, warm | **FAIL** 11.05 [<= 7.59] | **FAIL** 10.40 [<= 9.91] | pass 5.60 [<= 7.08] |
| open -> first frame, cold | **FAIL** 16.86 [<= 13.91] | pass 12.19 [<= 15.09] | pass 8.54 [<= 12.35] |
| index incl. hashes, warm | pass 3570 [<= 4611] | pass 624 [<= 985] | pass 568 [<= 991] |
| index incl. hashes, cold | pass 4915 [<= 6160] | pass 957 [<= 1273] | pass 1137 [<= 1627] |
| wheel p99, warm | pass 2.53 [<= 3.22] | pass 4.02 [<= 5.37] | **FAIL** 2.59 [<= 1.85] |
| page p99, warm | pass 0.56 [<= 1.96] | pass 3.28 [<= 5.28] | pass 0.36 [<= 1.83] |
| jump-to-end p99, warm / cold | pass 0.52 / 0.56 | pass 2.50 / 2.40 | pass 0.24 / 0.30 |
| scrollbar drag p99, warm / cold | pass 0.49 / 0.59 | pass 2.99 / 2.99 | pass 0.41 / 0.50 |
| `FATAL`, warm / cold | pass 509 / 577 | pass 685 / 698 | pass 720 / 722 |
| `status=999`, warm / cold | pass 474 / 462 | pass 631 / 626 | pass 770 / 769 |
| `status=9\d\d`, warm / cold | **FAIL** 113.4 / 116.9 [>= 116.5 / 120.0] | pass 128.1 / 130.7 | pass 228.0 / 228.9 |
| `\d{4}-\d\d` whole file | -- | -- | pass 48.9 / 48.4 |
| save, warm | pass 1466 | pass 1490 | pass 1197 |
| peak private, warm / cold | **FAIL** 202.8 / pass 245.2 [<= 198.6 / 256.4] | pass 126.5 / 127.4 | **FAIL** 200.4 / 199.1 [<= 160.1 / 158.5] |

**Open.** On log4608 the open call is 4.3-8.1 ms against the baseline's 1.4-1.6.
A temporary trace in `doc_open_source` (three warm runs, removed again) put it in
two places: `plat.file_source_open` 1.2-2.5 ms (the volume and drive checks, the
file-ID stamp and the timer) and `doc_type_resolve` 2.0-3.7 ms; the stat, the head
read, the setup and the verify witness are 0.07-0.42 ms each. Not fixed here.

**Wheel p99 on test1024.** The baseline's own warm spread on this row was 0.68-3.86
ms; the after-run's is 2.51-3.05, inside it, while its p50 fell from 0.47 to 0.18.
All four families stay far under 16.6 ms. Read as noise against a single-run p99,
per the caveat above, but it is a miss against the threshold as written.

**`status=9\d\d` on log4608.** 0.88x the baseline warm and cold. The literal rows
on the same file are 1.07x and 1.00x, and the same regex on the other fixtures is
1.03-1.12x. Not investigated.

**Peak private.** Idle private is flat (100-104 MB on every fixture, about 18 MB
over the process before it opens anything). The growth to the peak happens during
the wheel scroll, inside `render_frame`, in steps of about 14.5 MB, and varies from
run to run (log4608 warm 188-231 MB). With the file source switched off in a probe
build the same phase grew about 75 MB, close to the baseline's 60. Unverified
hypothesis: frames are now 2-3x faster (wheel p50 0.47 -> 0.18 ms on test1024), so
more of them are in flight and the driver commits more private memory for its
renamed buffers. The file source's own memory is bounded (an 8 MB cache, the
stride hashes and `seen[]`: 16 bytes per 64 KB of file). An unresolved gate miss.

### Idle memory for a 2 GB file

`bigfileperf %TEMP%
p_bench_2048.log` (2 GB, `mkfixture ... 2048 log`), warm, one
run: private before the open 82.3 MB, after the open 101.6, after the index 101.8,
**idle 100.8 MB with no handle held** (`idle_handle_open 0`), working set idle 70.4
MB. The document costs about 18.5 MB of private memory at idle, for 2 GB of file;
the baseline mapped the file, so its working set after a search was 1.1 GB per GB.
Raw output: `bench/bigfileperf/2026-12-10-after/log2048-idle-memory.txt`.

## Round 2: the open cost (2026-12-10, block-read spec T8 review)

The after-run above missed the open gate on log4608 (warm 11.05 vs <= 7.59 ms, cold
16.86 vs <= 13.91) and oneline1024 warm (10.40 vs <= 9.91).

**Where the time went.** A temporary trace in `doc_open_source`, `file_source_open`
and `doc_type_resolve`, three warm log4608 opens (us):

| step | run 1 | run 2 |
|---|---|---|
| stat (`plat.file_stamp`) | 42 | 32 |
| `file_source_open`: CreateFileW | 20 | 19 |
| ... handle_stamp (3 GetFileInformationByHandleEx) | 9 | 8 |
| ... GetVolumeInformationByHandleW (NTFS/ReFS check) | 6 | 5 |
| ... **GetVolumePathNameW** (the volume root for reopen by ID) | **862** | **849** |
| ... stride hashes + `seen[]` (73,728 entries each) | 225 | 163 |
| head read + encoding sniff | 252 | 201 |
| verify witness (`verify_snap_capture`) | 198 | 165 |
| `doc_type_resolve`: type memory lookup | 1085 | 968 |
| ... of which **`langs_ensure`** (parse every built-in `.lang`) | 893 | 733 |
| ... `langs_detect` | 48 | 47 |

Nothing is read twice in identity, nothing pre-fills the cache, and nothing spools.
Two calls carry it:

- **GetVolumePathNameW, ~0.85 ms.** Now `volume_root` tries the drive letter's root
  first (one CreateFileW + one handle_stamp, ~30 us) and keeps it when the root's
  volume serial is the file's. Only a mismatch (a volume mounted in a folder) asks
  GetVolumePathNameW. Sabotaged (a wrong root letter): srctest and extmutatetest
  each fail every reopen-by-ID row ("FAIL rename_away: the file still reads ... 0 / 0
  bytes, Changed").
- **`langs_ensure`, ~0.8 ms, a harness defect.** The product parses the built-in
  language definitions at startup (`langs_startup` in main.odin, before any
  document resolves its type). `bigfileperf` never called it, so its first open paid
  for it. It now calls `langs_startup` the same way. The v0.99 baseline had no
  language definitions, so it never paid this.

Also: `file_source_set_skip` no longer reallocates the hashes and drops the cache when
the offset does not move (no BOM, the usual case), and `detect_encoding_src` reads its
head sample through the cache, so block 0 is read from disk once, not twice.

**Current main, for reference.** Interleaved with this branch on log4608 warm (raw in
`bench/bigfileperf/2026-12-10-round2/regex/`): main (mapped) open -> first frame 6.70 /
7.56 / 5.86 ms with `langs_startup` in the harness; before it, 8.52 / 11.25 / 8.68 without.
The v0.99 gate is tight for main too.

### After (full run, same method as the after-run above)

`build.bat release tests` of the branch with all round-2 fixes; warm x3, cold x3, load
sampled before each run. Raw: `bench/bigfileperf/2026-12-10-round2/full/`.

| open -> first frame (ms) | log4608 | oneline1024 | test1024 |
|---|---|---|---|
| warm, after-run | 11.05 | 10.40 | 5.60 |
| **warm, round 2** | **7.47** [6.22-8.71] (gate <= 7.59) | **8.55** [8.46-11.27] (<= 9.91) | **4.95** (<= 7.08) |
| cold, after-run | 16.86 | 12.19 | 8.54 |
| **cold, round 2** | **8.87** (<= 13.91) | **11.42** (<= 15.09) | **8.52** (<= 12.35) |

All six open rows pass. log4608 warm is inside the gate by 0.12 ms on the median, and
one of three runs was over it (8.71).

## Round 2: peak private and wheel p99 are the GPU queue, not the source

The after-run's peak private (test1024 200.4 vs <= 160.1 MB) and test1024 wheel p99
(2.59 vs <= 1.85 ms) were blamed on "the driver" without a check. "Driver" meant the
GPU driver, not the test driver: `bigfileperf` has no capture buffer. It renders
offscreen and never presents; `gfx_end_frame` only calls Flush. Nothing bounds how many
frames the GPU driver queues, and each queued frame's WRITE_DISCARD maps can get a fresh
buffer. The product presents on a flip-model swap chain, and Present bounds the queue.

**The check.** `bigfileperf --gpusync` waits for the GPU after every frame through a
D3D11 event query (`plat.gfx_wait_idle`, test builds only). The wait is outside the
clock, so it changes what is queued, not what is timed. The same harness was patched
into an archive of current main (`7986bd3`, mapped), and the two were run interleaved
(raw: `bench/bigfileperf/2026-12-10-gpusync/` and `.../2026-12-10-round2/sync/`).

test1024, three runs each, private at end (MB):

| | no wait | GPU drained each frame |
|---|---|---|
| main (mapped) | 149.4 / 149.1 / 177.3 | 105.0 / 105.2 / 105.5 |
| this branch | 198.6 / 182.7 / 169.1 | 112.3 / 111.8 / 111.9 |

GPU drained, medians of three:

| | log4608 main | log4608 branch | test1024 main | test1024 branch |
|---|---|---|---|---|
| private at end (MB) | 114.4 | **113.3** | 104.6 | **111.4** |
| wheel p99 (ms) | 0.96 | **0.56** | 0.80 | **0.37** |
| page p99 | 1.10 | **0.57** | 0.86 | **0.38** |
| jump-to-end p99 | 1.05 | **0.51** | 0.62 | **0.38** |
| scrollbar drag p99 | 0.97 | **0.56** | 0.68 | **0.40** |

So the growth is queue depth. It scales with how fast frames are made, and this branch
makes them 2-3x faster. With the queue bounded, the branch's memory is main's plus about
7 MB on test1024 (the block cache is bounded at 8 MB) and level on log4608. Every scroll
p99 halves. The test1024 wheel p99 spike was the CPU blocking on a full queue.

**Gate decision.** The peak-private and scroll-p99 rows are judged on `--gpusync` runs
against main run the same way, because without it they measure a queue that the product
never builds. The no-wait numbers stay in the full run as reported data (log4608 peak
243.7 / 258.3, test1024 196.9 / 184.2). They are not a verdict on the source.

## Round 2: the log4608 regex row, interleaved

`status=9\d\d` over the whole of log4608 was 0.88x the baseline in the after-run.
Three warm runs each, alternating the T0 baseline exe (v0.99, mapped), current main
(`7986bd3`, mapped, with the round-2 harness) and this branch (raw:
`bench/bigfileperf/2026-12-10-round2/regex/`):

| MB/s | T0 baseline | current main | this branch |
|---|---|---|---|
| whole-file regex `status=9\d\d` | 126.8 [123.6-134.7] | 111.3 [109.2-125.1] | 113.5 [113.1-123.7] |
| whole-file literal `status=999` | 456.5 [455.8-460.7] | 523.6 [512.4-537.6] | 566.3 [561.8-621.1] |

The branch is level with main or ahead of it. The drop from the baseline is in main:
`fix/audit-highs` changed the regex matcher to match per line, not per 256 KB block
(`ba783d4`). The file source does not cost the regex row anything. The full run's
`status=9\d\d` misses (log4608 cold 118.4 vs >= 120.0, test1024 warm 181.4 vs >= 185.7)
are that matcher change against a v0.99 threshold. Not this branch.

## Round 2 verdict, against the T8 thresholds

"After" = round 2: the full run for open, index, search and save, and the GPU-drained
runs for scroll and memory, per the decision above. "Before" = the after-run.

| row | log4608 before -> after | oneline1024 before -> after | test1024 before -> after |
|---|---|---|---|
| open, warm | FAIL 11.05 -> **pass 7.47** | FAIL 10.40 -> **pass 8.55** | pass 5.60 -> pass 4.95 |
| open, cold | FAIL 16.86 -> **pass 8.87** | pass 12.19 -> pass 11.42 | pass 8.54 -> pass 8.52 |
| index incl. hashes, warm / cold | pass / pass | pass / pass | pass / pass |
| wheel p99, warm | pass 2.53 -> pass 0.56 | pass 4.02 -> pass 3.68 (no wait) | FAIL 2.59 -> **pass 0.37** |
| page / jump / drag p99 | pass -> pass | pass -> pass (no wait) | pass -> pass |
| `FATAL`, `status=999` | pass -> pass | pass -> pass | pass -> pass |
| `status=9\d\d` | FAIL 113.4 -> main's level (113.5 vs main 111.3) | pass -> pass | pass -> main's matcher (181.4 vs >= 185.7) |
| save | pass -> pass | pass -> pass | pass -> pass |
| peak private, GPU drained | FAIL 202.8 -> **113.3** (main 114.4) | pass 126.5 -> 125.3 (no wait) | FAIL 200.4 -> **111.4** (main 104.6) |

oneline1024 was not rerun with the GPU drained. Its no-wait rows pass apart from cold
peak private, 139.5 against <= 129.3: the same queue.
