# 03 — Is Odin the right language?

Audit 2026-12-09, slice 03-language. Every claim is tagged **VERIFIED-in-repo** (I ran it or read
the code/commit today), **CITED** (URL given), or **JUDGMENT**.

## Verdict

**Stay on Odin, with mitigations. Confidence: about 80%.** The repo's own history does not support
"we chose wrong". Five months and 974 commits produced exactly one stdlib defect that cost real time
(`core:text/regex` capture renumbering), no compiler miscompile, one mandatory C shim of 26 lines,
a 0.21 s type-check and a ~5 s release build of a ~1.4 MB exe. The bugs that dominated the project
— Shape A (bounded scan answers confidently) and Shape B (right function, wrong input/space), plus
tests that could not fail — are logic bugs that C, C++, Zig and Rust would all have shipped
unchanged. Roughly ten real memory-safety bugs exist in the record against well over a hundred
seam/scan/test-validity bugs; a borrow checker would have caught about half of the ten. A rewrite
of ~57k product lines plus a 41k-line harness would spend months to buy protection against the
minority class. What Odin *is* costing is not the language but how it is being held: an
unreproducible five-month-old nightly, no sanitizer or `-vet` in the loop, an unfiled upstream bug
with a workaround that depends on non-public internals, and AI agents that hold false beliefs about
Odin semantics. Those are fixable in days, and they are the findings below.

## Known-bug root causes

None of Wyatt's seven live bugs is caused by the language (JUDGMENT, from the slice descriptions;
other slices own the root causes). Two notes that bear on the language question:

- **Bug 2 (issue #1, `ACCESS_VIOLATION`)** is the class Rust would most plausibly have prevented, if
  it turns out to be a use-after-free in safe-Rust-expressible code. It is one unreproduced crash;
  slice 13 owns it. If slice 13 finds it is a UAF of the `key_route` shape, count it as an eleventh
  memory-safety incident, not as a change to the verdict.
- **Bug 4 (files locked)** is a Win32 share-mode/mapping question, identical in every language.

## Findings

| ID | Severity | Status | One line |
|---|---|---|---|
| LANG-01 | MEDIUM | VERIFIED | The compiler is an unreproducible nightly, mis-documented, never upgraded, with no version check in the build |
| LANG-02 | MEDIUM | VERIFIED (bug) / CITED (still upstream) | `core:text/regex` capture bug was never filed; workaround couples the product to non-public VM internals |
| LANG-03 | LOW | VERIFIED | Pinned stdlib's `strconv.parse_int` returns `ok=true` on overflow; 16 product call sites trust it |
| LANG-04 | MEDIUM | REGISTERED | ~274 unchecked `make` on the temp allocator (`#optional_allocator_error`) — the shape behind the Split-resize crash |
| LANG-05 | LOW | VERIFIED (available) / SUSPECTED (effective) | AddressSanitizer has never been run, though the pinned compiler offers it |
| LANG-06 | LOW | VERIFIED | `-vet` is not in the build; 36 diagnostics today, 14 of them shadowing |
| LANG-07 | LOW | SUSPECTED | "`odin test` cannot reach `package main`" is a belief the repo acts on but never tested |
| LANG-08 | LOW | VERIFIED | Agents repeatedly asserted wrong Odin semantics; nothing in the repo teaches them the right ones |

Count: 0 CRITICAL, 0 HIGH, 3 MEDIUM (one REGISTERED), 5 LOW.

### LANG-01 — the compiler is a nightly nobody can reproduce (MEDIUM, VERIFIED)

`odin version` on this machine prints `dev-2026-07-nightly:819fdc7`. `HANDOFF.md:9419` and the slice
brief call it `dev-2026-07a`, a tagged monthly release. These are not the same artifact.
`build.bat` invokes whatever `odin` is on PATH and checks nothing. `git log` shows no compiler
upgrade in the project's life (first commit 2026-07-18, last 2026-09-04). Upstream has shipped
monthly releases through at least `dev-2026-11`, with `dev-2026-12` listed as newer (CITED:
https://newreleases.io/project/github/odin-lang/Odin/release/dev-2026-11).

Consequences: a second machine (Wyatt uses more than one) or a reinstall will silently build with a
different compiler; the regex workaround's dependence on VM internals (LANG-02) and the `fmt`
behaviour the harness prints through are both version-sensitive; and fixes are being missed
(LANG-03). `dev-2026-11` alone carries two changes this tree would notice: BREAKING `core:fmt`
width padding (#7724 — the tree has ~450 width verbs, nearly all in `test_modes.odin`, plus
`crash.odin:345`, `diag.odin:99`, `keymap.odin:618`) and `wmain`/UTF-8 `os.args` (#8124). It also
adds flow-based stack escape analysis (#7802) and better debug info (#7823) that the project would
benefit from (all CITED, same URL).

Fix direction: pin a tagged monthly release, record its exact `odin version` string in one file,
and have `build.bat` fail when the string differs. Upgrade deliberately once per quarter on a
branch, running the full §7 sweep. Test that fails with the bug present: a build-script check that
compares `odin version` against the pinned string — it fails today against the documented
`dev-2026-07a`.

### LANG-02 — the regex bug is unfiled and the workaround rides on internals (MEDIUM)

VERIFIED today: `docs/odin-regex-capture-bug/main.odin`, copied to scratch and run under the pinned
compiler, still prints `x(y)?(z)` on `"xz"` → `len(groups) = 2`, `groups[1] = "z"`. The compacting
loop is at `core/text/regex/regex.odin:338-359` and `:418-426` in the installed toolchain. CITED:
upstream `master` still has the same `continue` / `n += 1` loop
(https://raw.githubusercontent.com/odin-lang/Odin/master/core/text/regex/regex.odin, fetched today,
read through a summarising fetch — worth one direct look before filing). The repo's write-up says
"Ready to file upstream as-is" (`docs/odin-regex-capture-bug.md:8`); I found no sign it was filed.

The product therefore imports `core:text/regex/virtual_machine` and `core:text/regex/common`
(`src/program/find.odin`) and reads the VM's `saved` layout directly. HANDOFF §6as states the risk
itself: a signature change breaks the build, a semantic change to `saved` is silent, and regex
replace writes into the user's document. The same section records two further engine limits with no
workaround: no anchored-at-offset match, and no way to distinguish end-of-window from end-of-string
(`$`/`^` are window-relative on long lines — REGISTERED there as owed).

Would another language have avoided it: yes, any of them. Rust's `regex` crate, PCRE2 from C/C++,
or .NET-grade engines number groups correctly and support anchored search. This is the single
clearest "niche ecosystem" cost in the repo. JUDGMENT: about one batch (§6as) of extra work plus a
one-commit shipped data-loss bug that came from the re-match workaround.

Fix direction: file the bug (it is written). Longer term, a regex engine is the one component where
"hand-roll or vendor a single-file C library" (PCRE2 is not single-file; a small Thompson/Pike VM in
`src/base` is ~600 lines and would be `odin test`-able) beats depending on `core:`. Test that fails
with the bug present: the existing `${9}` / `\B` cases in `findtest`/`linktest`, plus a new
compile-time canary that runs the upstream public API on `x(y)?(z)` and fails loudly the day
upstream changes behaviour in either direction.

### LANG-03 — `parse_int` reports success on overflow (LOW, VERIFIED)

Scratch program under the pinned compiler:

```
99999999999999999999999 -> 200376420520689663 true
9223372036854775808     -> -9223372036854775808 true
18446744073709551617    -> 1 true
```

Upstream fixed this in `dev-2026-11` (#7616, CITED above). Product call sites: `palette.odin:652`
(Go to Line), `main.odin:69`, `session.odin:198` and `:518`, `settings.odin:374-432`,
`theme.odin:554-556`. Trigger: Ctrl+P, `:18446744073709551617`, Enter → caret goes to line 1 instead
of the last line or a refusal (`doc_goto_line`, `doc.odin:4466`, takes the wrapped value). Every
other site I read clamps or range-checks the result, so the visible damage is confined to wrong
navigation and a hand-edited `settings.txt` value wrapping to something in range. Fix: upgrade
(LANG-01) or wrap `parse_int` in a length-checked helper. Failing test: a `palettetest` row asserting
a 20-digit line number lands on the last line.

### LANG-04 — `#optional_allocator_error` drops allocation failure (MEDIUM, REGISTERED)

Already in HANDOFF §5 (`HANDOFF.md:420-427`): ~274 `make` calls on `context.temp_allocator` whose
error is silently discarded, yielding a zero-length slice that the next line indexes. This is the
mechanism of the v0.31.0 Split-resize crash (§6au). It is a genuine Odin design footgun — C returns
NULL (equally ignorable), Zig forces `try`, Rust aborts. Note what happened next, though: Odin's
bounds check turned it into a deterministic `STATUS_ARRAY_BOUNDS_EXCEEDED` at `shape.odin:246` with
a symbolised frame, not heap corruption. In C that line is a silent out-of-bounds write. Not counted
as new.

### LANG-05 — AddressSanitizer has never been used (LOW)

VERIFIED: `odin build -help` on the pinned compiler lists `-sanitize:address|memory|thread`;
`odin test src/base -collection:src=src -debug -sanitize:address` is accepted and reports 238 tests
passing. SUSPECTED: that the binary was actually instrumented — the run took the same 47 ms as the
uninstrumented one, and I did not plant a UAF to confirm. A 2026 forum thread reports ASan on
Windows with Odin detecting stack use-after-free, with an interception warning under `odin run`
(CITED: https://forum.odin-lang.org/t/issue-asan-interception-error-unhandled-instruction-on-windows-dev-2026-04/1741).
`HANDOFF.md` contains no mention of a sanitizer. Every UAF in the record was found by a human-style
review or, once, by an exit code (§6dd); three of them (`key_route`, the JSON compare-after-`delete`,
the notice alias) are exactly what ASan reports on first execution. Fix direction: one sabotage —
reintroduce the §6cz `key_route` UAF in a scratch worktree, build the debug exe with
`-sanitize:address`, run `keytest`; if it fires, add an ASan sweep of the headless modes to the
pre-merge list. That experiment is the test.

### LANG-06 — `-vet` is not in the build (LOW, VERIFIED)

`odin check src/program -collection:src=src -vet` reports 36 diagnostics: 21 unused declarations, 14
shadowed declarations, 1 pointer-comparison style. Shadowing is adjacent to Shape B (the right name
bound to the wrong value). Cost to adopt: an afternoon to clear 36, then `-vet-shadowing
-vet-unused` in `build.bat`. I did not inspect whether any of the 14 is a live bug.

### LANG-07 — the 41k-line harness is not forced by the language (LOW, SUSPECTED)

`HANDOFF.md:1685` says a predicate was untested because it was "file-private in `package main` where
`odin test` could not reach it", and the `ui` layer is described as "the first layer besides `base`
that `odin test` can reach". VERIFIED: `odin test src/program -collection:src=src` is accepted and
answers "No tests to run" in 0.57 s — the compiler does not refuse `package main`. NOT verified: that
a `@(test)` proc there links and runs (it needs `build\guarded.obj`, and I did not add a test to the
tree). JUDGMENT: the real reasons the harness is 60+ hand-dispatched modes in one file are that tests
need a D3D device and an `App`, and that the modes predate the question. Odin's test runner would
give per-test isolation, a tracking allocator (it reported `pt_collect` leaks in `src/base` today for
free) and no argument-order/GUI-fall-through traps — the trap class that fills development-loop §6.
What would confirm it: one `@(test)` in `src/program` that builds an `App` headlessly.

Related NIT: `HANDOFF.md:9361` says "20 cases" for `odin test src\base`; the run today is 238.

### LANG-08 — agents hold wrong beliefs about Odin (LOW, VERIFIED)

Catalogued from the record; each cost a review round or shipped:

| Incident | Where | Odin-specific? |
|---|---|---|
| `"{%d,%d,%v}"` in 131 assertion sites: `fmt` reads `{` as a verb, so failure output was garbage for the life of eight test files | `HANDOFF.md:2820` | Yes |
| `len(string)` used as a cell count; arrows mis-centred | `HANDOFF.md:8175` | Partly (Go has the same rule) |
| "Growing an enum puts zero pressure on code that switches on values" — false, plain `switch` is exhaustive | `HANDOFF.md:3006` | Yes |
| Zero value `0` is a valid column, so an unset sort key meant "column 0" | `table.odin:1136,1292,1428,1824` | Yes (zero-is-init) |
| f32 `+Inf` → int cast feeding a row count | `HANDOFF.md:919` | No (UB in C too) |
| `make` on a full fixed arena returns an empty slice, not an error | §6au | Yes |
| "`odin test` cannot reach `package main`" | `HANDOFF.md:1685` | Yes (LANG-07) |
| Two commits that did not compile; a plan citing a proc that does not exist | `HANDOFF.md:2170`, dev-loop §1 | No — codebase recall, not language |
| `\n` and CRLF mangling when editing source from a shell | dev-loop §6 | No — tooling |

JUDGMENT: about half the list is genuinely "the model knows less Odin than it knows C or Rust".
None is a syntax-level failure — the compiler caught those in 0.2 s, which is why they left no
record. The surviving errors are semantic beliefs the compiler cannot check. CITED context:
low-resource languages measurably trail Python/Java in LLM code generation
(https://arxiv.org/html/2501.19085v1, https://arxiv.org/html/2410.03981v3); I found no benchmark
that measures Odin specifically, so the size of the gap for Odin is unknown. Fix direction: a short
`docs/odin-traps.md` (the seven Odin-specific rows above, each with its incident) that CLAUDE.md
tells every implementer to read. Cheap, and it is the same incident-attached-rule format the repo
already trusts.

## Evidence: what Odin cost and gave

### Incident catalogue (language/toolchain only)

| # | Incident | Cost | Avoided in another language? |
|---|---|---|---|
| 1 | `core:text/regex` capture renumbering; no anchored match | ~1 batch, one shipped data-loss commit, permanent coupling | Yes: Rust, C/C++ with PCRE2 |
| 2 | No `__try`/`__except` → `guarded_copy.c` (26 lines) + MSVC `cl` in the build | Small, one-time; adds vcvars to `build.bat` | C/C++ native. Rust and Zig need the same shim or a vectored handler |
| 3 | No DirectWrite bindings → hand-declared vtables, slot order positional and unchecked (`dwrite.odin`, `shape.odin`, `fontscan.odin`) | Bounded; predicted by the research report. No vtable-order bug is recorded | C/C++: headers. Rust: `windows-rs` generates them. Zig: zigwin32, with gaps |
| 4 | `#optional_allocator_error` | One shipped crash (§6au), 274 latent sites | Zig yes; Rust aborts; C no |
| 5 | `STATUS_STACK_OVERFLOW` in `blocktest`, twice | Hours; `/STACK:8388608` | No — large value-type frames overflow in C/Rust/Zig too |
| 6 | `fmt` brace verb | 131 unreadable assertions, undetected for weeks | printf-family has `%` traps of its own; Rust's `format!` is compile-checked |
| 7 | `core:os` long-path handling is registry-dependent | Worked around in `file.odin:164,329`, `path.odin:40,194` | C: same work. Rust std handles `\\?\` itself |
| 8 | No package introspection, `#assert` takes constants only, no compile-time loop | Source-text tests (`themetest`, `modeguardtest`), hand-unrolled tables (`highlight.odin:292,327`) | Zig comptime yes; Rust macros partly; C no |
| 9 | Missing Win32 declarations (WinHTTP, MessageBox constants, hit-test codes) | Trivial, ~6 files | C/C++ and `windows-rs` have them all |

No compiler miscompile, codegen bug, or compiler crash appears anywhere in HANDOFF, the commit log
or `src/` comments (VERIFIED by grep for `miscompil`, `compiler bug`, `workaround`; the only stdlib
defect documented is #1).

### What the language gave (VERIFIED-in-repo unless marked)

- **Compile speed.** `odin check src/program` over all 97.9k lines: **210 ms** (49 ms parse, 158 ms
  check; measured today with `-show-timings`). `odin test src/base`: 238 tests, 47 ms run, 0.73 s
  wall including the build. HANDOFF §5 records debug build 1.07 s, release 5.1 s, release+harness
  6.9 s at v0.17.0 (not re-measured — this slice may not build). This is what makes the
  sabotage-rebuild-rerun discipline affordable; JUDGMENT: at Rust debug-build speeds for a crate
  this size (tens of seconds incremental with `windows-rs`), the project's highest-yield rule gets
  several times more expensive, and it is run hundreds of times per batch.
- **Size.** Release 1,445,376 bytes at v0.66.0 (`HANDOFF.md:9356`), inside the 2–3 MB target with no
  effort spent on it.
- **Bounds checks and exhaustive `switch`.** The Split-resize bug crashed deterministically with a
  named frame instead of corrupting the heap. `[Command_Id]Command`, `[plat.Key]string` and theme
  role tables fail the build when a row is missing (`HANDOFF.md:1023, 2288, 3009`).
- **COM is not painful.** D3D11/DXGI come from `vendor:directx`; call sites read
  `face->GetGlyphIndices(...)`, `if hr := factory->CreateFontFace(...); !win.SUCCEEDED(hr)` — 105
  such calls across `platform/`. That is on par with C++ and better than C's `lpVtbl` macros.
- **Stdlib use is light.** Imports are `core:strings`, `fmt`, `os`, `mem`, `unicode/utf8`,
  `strconv`, `thread`, `sync`, `time`, `sys/windows`, plus regex. Hand-rolled by choice: piece tree,
  encodings, 10 lexers, JSON/CSS/XML/HTML formatters, SFNT name-table reader, WinHTTP client,
  minidump crash handler, shaping glue. JUDGMENT: the product principle ("when in doubt, hand-roll")
  means the thin ecosystem bites less here than it would on a project that wanted crates.
- **Crash symbolication works**: minidump + PDB-symbolised report + breadcrumb ring, with Odin
  panics routed through the same filter (§6r). Release PDBs are not archived per version
  (REGISTERED in §6r as owed) — that, not the language, is why issue #1's address is hard to resolve.

### Bug-class census

Method: `git log --no-merges` (887 commits), grep of subject+body for memory-safety vocabulary, then
reading each hit; HANDOFF keyword counts as a cross-check. It is a census by reading, not a
classifier — treat the numbers as ±30%.

**Memory-safety bugs that existed in code (10):** freed path handed to the save reporter (`b1326ba`);
freeing a possibly-static theme name (`74c540d`); Save-As leak and atlas overflow (`6fe3d12`);
Split-resize zero-length slice (§6au); JSON "already formatted" compare after `delete` (§6bn);
`key_route` reading a `doc` freed by Ctrl+W (§6cz); notice aliasing in Close Others (§6db);
clipboard nil dereference on invalid UTF-8 (`da43b77`); UAF inside `palettetest` itself (§6dd);
two leaked `HGLOBAL`s (`da43b77`). One more was caught at design time (search worker reading a
reallocating `[dynamic]u8`, §6e).

**Would a borrow checker have caught them?** JUDGMENT: 5 of 10 clearly (freed path, static free,
compare-after-free, `key_route`, notice alias, and the design-time one). Not the clipboard nil (FFI
return), not the `HGLOBAL` leaks (FFI ownership), not the arena exhaustion (Rust would abort — still
a crash), and the atlas overflow would be a panic. In safe Rust the piece-tree/undo/session
structures here would likely be index-based anyway, which converts UAF into stale-index logic bugs.

**Logic/seam bugs:** development-loop §4 records 7 Shape A and "sixteen in one session" Shape B;
HANDOFF mentions seam/same-shape vocabulary 121 times and truncation/cap vocabulary 96 times against
15 for use-after-free; nine test modes printed FAIL and exited 0; four more had decorative
assertions. Of 124 fix-shaped commit subjects, 8–10 are memory safety. **The dominant class is logic
and test validity by roughly ten to one, and no mainstream language's type system addresses it.**
All seven of Wyatt's current live bugs read as this class.

## Outside view (CITED)

- **Status.** Odin has no 1.0; the README still says "The Odin compiler is still in development";
  releases are monthly `dev-YYYY-MM` tags (https://github.com/odin-lang/Odin — 12.5k stars, ~21.7k
  commits, 502 open issues, 194 open PRs as fetched today). I found no written stability policy and
  no 1.0 date. The 2026 Q1 newsletter says in so many words that pre-1.0 API changes are in bounds
  (https://odin-lang.org/news/newsletter-2026-q1/).
- **Breaking changes are real but announced.** `core:os` was replaced wholesale in `dev-2026-03`
  with the old package parked at `core:os/old` for removal later in 2026
  (https://odin-lang.org/news/moving-towards-a-new-core-os,
  https://newreleases.io/project/github/odin-lang/Odin/release/dev-2026-03). Newtpad started after
  that and imports the new `core:os` (VERIFIED), so it missed the largest break of the year.
  `dev-2026-11` breaks `core:fmt` padding and `core:compress`.
- **Compiler bug classes still being fixed in late 2026:** under-aligned temporaries, SIMD lowering,
  map-key hashing for unusual types, debug-info locations, a thread-pool race (`dev-2026-11` notes).
  None touches a feature this repo uses heavily; JUDGMENT.
- **Shipped commercial software.** JangaFX's EmberGen is written in Odin and is reported in use at
  150–200 studios (https://odin-lang.org/showcase/embergen/,
  https://80.lv/articles/jangafx-reveals-2026-roadmap). JangaFX keeps its own compiler fork
  (https://github.com/jangafx/Odin). That is one substantial commercial desktop GPU application, and
  a sponsor with a direct interest in the compiler staying alive.
- **Bus factor.** The language is creator-led (Ginger Bill), funded by sponsorship
  (https://github.com/sponsors/odin-lang). I could not find a contributor-concentration figure.
  JUDGMENT: real risk, mitigated by the compiler being a single LLVM front end that a vendored copy
  of keeps working indefinitely on Windows x64, and by C being a mechanical translation target.

### Comparison for this project (JUDGMENT unless marked)

| Axis | Odin (now) | C | C++ | Rust | Zig |
|---|---|---|---|---|---|
| Win32/COM | `vendor:directx` + hand DWrite vtables; `->` calls | Headers for everything; `lpVtbl` noise | Best: headers, ComPtr | `windows-rs` complete, verbose, `unsafe` everywhere at the seam | zigwin32, gaps (research report) |
| SEH for mmap faults | C shim | Native | Native | Shim or VEH | Shim or VEH |
| Memory safety vs. this repo's bugs | Bounds checks; no lifetime checks | Neither | Neither by default | Catches ~5 of 10; none of the dominant class | Bounds + optional-safety; no lifetimes |
| Compile speed | 0.2 s check, ~5 s release (VERIFIED) | Similar unity build | Slower | Much slower | Fast, improving |
| Exe size | 1.4 MB (VERIFIED) | Smaller | Similar | Achievable with effort | Small |
| Regex / Unicode segmentation | Weakest point | PCRE2, ICU via OS | Same | Best (`regex`, `unicode-segmentation`) | Thin |
| Signing, updater, crash reports | Win32 calls — language-neutral | Same | Same | Crates exist | Same as Odin |
| Stability | Pre-1.0, monthly, announced breaks | Frozen | Stable | Stable, editions | Pre-1.0, larger breaks (0.16 rewrote I/O: https://ziglang.org/download/0.16.0/release-notes.html) |
| LLM proficiency | Lowest of the five, unmeasured | High | High | High | Low and churned by breaking releases |
| Precedent | EmberGen | File Pilot is C (https://filepilot.tech/) | Sublime, Notepad++ | Zed — whose Windows port took a D3D11 backend, a DirectWrite rasteriser and well over a year (https://zed.dev/blog/windows-progress-report, https://zed.dev/blog/zed-for-windows-is-here) | Ghostty (not Windows) |

Zig is strictly worse than Odin on the two axes where Odin is weak (stability, LLM data). C++ gains
COM and library access and loses compile speed and the exhaustiveness/bounds guarantees the repo
leans on. C is the honest alternative: it is what File Pilot ships, LLMs write it fluently, and
nothing here could not be expressed in it — at the price of the bounds checks that made §6au a clean
crash, the exhaustive tables, slices, and `defer`. Rust is the only option that buys a new guarantee,
and it buys it against the minority bug class while taxing the edit-compile-sabotage loop that
catches the majority class.

### Rewrite economics (JUDGMENT)

- **Cost.** 57k product lines + 41k harness. The harness is the expensive half: it is the only
  record of what "correct" means for interactive behaviour, and each mode was validated by sabotage
  against the Odin code. A port invalidates every one of those validations. Even with agents doing
  the typing, expect 2–4 months before the port is as trusted as today's build, during which the
  seven live bugs and the UI rework wait.
- **Risk.** A translation re-rolls every Shape A/B seam. The repo's own data says that is where its
  bugs come from.
- **Gain.** To C: LLM fluency and library access, minus safety nets. To Rust: about half of a
  ten-item bug class, plus `regex`.
- **Partial move.** Sensible in exactly one direction, and the locked decisions already allow it:
  the planned plugin boundary is a narrow C ABI, and `guarded_copy.c` shows the build can link a
  foreign object. If a component ever needs an ecosystem Odin lacks (a regex engine, grapheme
  segmentation, a JS formatter), build or vendor it behind that C ABI rather than migrating the
  host.

## The three strongest arguments against this verdict

1. **The agents, not Wyatt, write the code, and they know Odin least.** LANG-08's list is the
   visible part. The invisible part is every review round spent re-deriving semantics a model would
   simply know in C or Rust. The repo cannot measure that tax, and it compounds for as long as the
   project lives. If it is 15% of all agent effort, a C port pays for itself within a year. I have
   no way to bound it from the repo, and no Odin-specific benchmark exists.
2. **The memory-safety count is a floor.** Ten found means ten found by review, luck and one exit
   code, in a codebase with no sanitizer and a hand-audited free discipline. Issue #1 is an
   unreproduced access violation in the shipped build. A daily-driver editor whose worst failure is
   losing the user's text is exactly the product where "the minority class" is the one that matters
   most. If LANG-05's experiment shows ASan lighting up across the headless modes, this argument
   gets much stronger.
3. **Pre-1.0 with one principal author is a real continuity risk for a commercial product.** The
   project dodged the 2026 `core:os` break by starting in July. It will not dodge the next one, and
   LANG-01 shows the current answer is "never upgrade", which converts language risk into an
   ever-growing upgrade cliff plus unfixed stdlib bugs (LANG-03).

## Triggers that should reopen the question

- A **compiler miscompile** in shipped code (none so far), or any wrong-code bug that takes more than
  a day to isolate.
- An upgrade (LANG-01) that costs more than two days, or two consecutive upgrades that each break
  the tree silently rather than at compile time.
- LANG-05's ASan sweep finds **more than three** new memory errors, or issue #1 and a second field
  crash both root-cause to use-after-free.
- A V1 requirement needs an ecosystem Odin lacks and cannot sit behind a C ABI — full Unicode
  grapheme segmentation/bidi and an accessibility (UI Automation) provider are the two most likely.
  UIA is a large hand-declared COM surface *implemented* by the app, a harder direction than
  consuming DirectWrite.
- Odin's principal author or JangaFX's sponsorship changes materially, or monthly releases stop for
  a quarter.
- A measured comparison shows agents completing the same Newtpad task materially faster or with
  fewer review rounds in C (cheap to run: port `src/base/piecetable.odin` + its tests to C with the
  same loop and compare rounds).

## Mitigations, in order of value

1. **Pin and verify the compiler** (LANG-01): tagged release, version string checked by `build.bat`,
   toolchain zip archived with each release alongside the PDB. Then upgrade once to `dev-2026-11`
   or later on a branch.
2. **File the regex bug** (LANG-02) and add the upstream-behaviour canary.
3. **Run the ASan experiment** (LANG-05); adopt a sanitizer sweep if it fires on the known UAF.
4. **Write `docs/odin-traps.md`** from LANG-08 and point CLAUDE.md at it.
5. **Turn on `-vet-shadowing -vet-unused`** (LANG-06).
6. **Add a checked temp-`make` helper** where reviewers next touch the shape (LANG-04, as §5 already
   plans).
7. **Try one `@(test)` in `src/program`** (LANG-07) before the harness grows further.
8. **Keep C genuinely available as the fallback**: no new dependence on Odin-only runtime features
   (`context` tricks, `any`, RTTI) in `base`; the tree is already close to C-shaped.

## What I did not cover

- I did not run `build.bat`, so build times and exe sizes are HANDOFF's figures, not re-measured.
- I did not confirm ASan actually instruments under the pinned compiler, nor run it against the
  headless modes.
- I did not inspect the 14 `-vet` shadowing hits for live bugs.
- I did not read the Odin issue tracker directly to confirm the regex bug is unreported; the
  "still present on master" claim rests on one summarised fetch of the source file.
- I could not find an Odin-specific LLM benchmark, a contributor-concentration number, or a stated
  1.0 timeline; statements about each are absence-of-evidence.
- The RAD Debugger / RemedyBG / OLS experience is untested here — no one debugs this project
  interactively (agents cannot), so the repo holds no evidence either way.
- The census is a keyword-guided read of HANDOFF and commit messages, not a line-by-line
  classification of 974 commits.
- The 2026-08-04 audit has no language slice, so there is nothing prior to mark fixed or unfixed.
