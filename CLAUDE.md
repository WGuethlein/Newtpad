# Newtpad

A Windows-first notepad replacement in the spirit of File Pilot (filepilot.tech): ultra-fast, ultra-small (~2–3 MB single exe), fully handmade. Opens any text-ish file natively (txt, json, env, md, csv, logs, xml, yaml, toml...). Shipped commercial product, not a toy.

**Read [HANDOFF.md](HANDOFF.md) at the start of any substantial session** — it has the full decision log, rationale, and current state. Research corpus lives in [research/](research/).

**Read [docs/ui-spec/](docs/ui-spec/) before designing any UI change** — it is the corpus for them, section by section. It only landed in the tree on 2026-07-29; batches 12–16 cited it secondhand through each other's design docs, and details got lost that way (§9.3 specifies a *serif*, not just "proportional"; §16 names a recommended icon direction with its palette). Do not quote a section you have not opened. It is a *target state*, not an audit — where it and the code disagree about what should exist, it wins; about what does exist, the code wins.

**Read [docs/development-loop.md](docs/development-loop.md) before starting any batch of work** — it is *how* work gets done here (ask first → spec → plan → subagent per task → review every task → whole-branch review → sabotage the tests → HANDOFF entry → merge → install), plus the operational traps that have each cost real time. Every rule in it is attached to the bug that produced it.

**An orchestrator session reads [docs/orchestrator-runbook.md](docs/orchestrator-runbook.md)** — how subagents are briefed, the merge loop as commands, the release artifacts, and the safety rules (keys, the real Newtpad, hidden test windows).

**Current phase: shipped daily driver, paying down debt.** Newtpad is ~11k lines of Odin that Wyatt uses as his Notepad replacement every day: tabs, session restore, find/replace/filter, command palette, menus, settings, word wrap, per-monitor DPI. It builds, installs, and opens multi-GB files. Live use is now the main bug source — this environment cannot inject GUI input, so interactive behavior is verified by headless test modes plus Wyatt's real-world passes. *Amended 2026-12-11 (HANDOFF §6eo):* the Hearth UI (docs/ui-spec) shipped across v0.118.0–v0.127.0, so the line count and the menus described above are outdated: the tree is ~85k lines of product code plus ~69k of test code, the menu bar is File / Edit / View with submenus (folded into a ☰ button when tabs need the room), and Settings is a sheet. Interactive behavior is now also checked by real-input passes through the hidden driver (`tools\drive\realclicktest.py`). *Amended 2026-12-18 (v0.142.0):* the tree is ~103k lines of product code plus ~84k of test code. Ship-readiness has landed: a built-in installer, a daily update check with Ed25519-signed updates, crash reports with a kept PDB per release, and license keys with a Sublime-style reminder. The commercial model is decided (HANDOFF "Where things stand"); **1.0.0 is the first version sold**, and the website, Paddle and the replacement for the Sustainable Use License come before it.

Priorities, in order: (1) correctness and data-loss bugs, (2) the UI overhaul and the renderer/ui extraction, (3) ship-readiness (signing, updater, crash reporting), (4) features. See HANDOFF.md §6 for the roadmap and §5 for the debt register.

## Working with Wyatt

- **Always ask clarifying questions before launching substantial work. Never rubber-stamp a request.** Surface the 2–4 decisions that would change the outcome and ask first. This is a standing, explicit instruction.
- Wyatt directs; Claude writes the code. Present recommendations with reasoning, flag uncertainty honestly, and distinguish verified facts from judgment.

## Locked decisions (do not relitigate without new evidence — see HANDOFF.md for rationale)

| Decision | Choice |
|---|---|
| Language | **Odin** (C is the named fallback if Odin becomes untenable) |
| Renderer | **D3D11 + DXGI flip-model** — never OpenGL |
| Text | **DirectWrite as glyph rasterizer only** → cached alpha glyph atlas → instanced quads |
| UI | Fully handmade **immediate-mode**; no frameworks, no Dear ImGui in the product |
| Memory | **The heap, plus `free_all(context.temp_allocator)` once per frame.** Documents are heap-boxed for stable addresses, with explicit audited frees in `doc_close`. *Amended 2026-07-27 (Wyatt's decision, HANDOFF §6aa fork 3)* — this row used to specify arenas on VirtualAlloc with grouped lifetimes, which never existed in any form and had no measured problem behind it; the per-document arena was separately refuted on its own merits (2026-07-18 DA: `pt.add` grows for the document's life, and undo snapshots are freed individually mid-session, so an arena can neither own nor free them). Two audits cited the old text as though it described the code. **Build arenas only if a measurement asks for them, and amend this row again when you do.** *Amended again 2026-07-29 (HANDOFF §6au)* — `resize_temp_begin`'s per-invocation `runtime.Arena` for `on_resize`'s repaint is exactly such an arena, and this row is the amendment. It needs to be its own arena rather than sharing the main loop's `context.temp_allocator` because `WM_SIZE` can arrive while an outer frame is still mid-repaint (nested `on_resize`, or a modal resize loop reentering); measured demand is 174.7–210.7 KB at realistic pane heights, and `arena_init`+`arena_destroy` costs 3.31–6.41 µs/frame — 0.02–0.04% of a 60 Hz budget. The arena it replaced (a fixed 64 KB `mem.Arena` over a shared `@(static)` buffer) was itself never amended here and is what shipped the Split-resize crash — the lesson is procedural, not just architectural: an arena that ships without amending this row is debt whether or not anyone notices at the time. |
| Buffer | **Piece tree (treap) over the original + chunked append arena** — copy small files into private memory, mmap large ones. *Benchmark-validated 2026-07-18* (see bench/RESULTS.md). Treap, not red-black: same O(log n), less code. Mapped reads go through the SEH shim (`safe_copy`); the add arena is chunked so a `pt_view` stays valid across edits for worker threads. *Amended 2026-12-10 (HANDOFF §6ea, block-read spec T8/T9):* nothing is memory-mapped any more. A UTF-8 file of 16 MB or more (`FILE_SOURCE_THRESHOLD`) on a local fixed NTFS/ReFS volume is read through `plat.File_Source`: 64 KB blocks on demand, a 128-block main-thread cache, stream reads for workers, per-stride hashes as the change witness, and a private spool (the pin) once the document is edited. Smaller, non-UTF-8 and remote files are private copies. The SEH shim (`safe_copy`, `seh.odin`, `guarded_copy.c`) is deleted; a changed file now shows up as a refused read (`pt.fault`), never a page fault. The text above ("mmap large ones", "the SEH shim") describes the code before this date. |
| Plugins | Post-V1 only; **narrow C-ABI** (formatters + viewers), worker threads, timeouts, never generic scripting |
| Scope | Notepad-first, not Notepad++/IDE. No LSP, no project trees, no terminal. |

## Product principles (File Pilot's five rules, adopted)

1. Speed everywhere — clicking, tabs, find, open: instant. Speed is a first-order effect that unlocks features (filter-as-you-type).
2. Minimal modern UI — content owns the screen; command palette (Sublime-style) is the universal access point.
3. Simplicity — every added option signals leakage in core design. Fight options.
4. Personalization only at the edges — fonts, theme, hotkeys, animations. Core design is ours.
5. Small standalone exe — size reflects absence of complexity. No install required; optional embedded installer.

## Hard engineering rules

- **Never lock the user's file.** Share-everything opens; external-change detection via timestamp polling, never held handles. mmap paths must handle files that grow/change underneath. *Amended 2026-12-10 (HANDOFF §6ea):* no mapping is ever made of the file, and no handle is kept on it while idle. A large document opens it share-read|write|delete (reopened by file ID, identity checked on every open) only to read, and closes it 250 ms after the last read; a background job (index, search, pin) holds it in slices of at most 50 ms, so another program's rename-over can fail only inside a slice and lands on a short retry. `extmutatetest` measures every outside operation and `srcidletest` the idle case. A document with unsaved edits never depends on bytes another program can change: its original is copied to a private spool.
- **Viewport-first:** lex/highlight/measure visible lines + margin; background threads fill the rest. No frame ever shows emptiness.
- **Layer boundaries:** `base` → `platform` (all Win32/COM isolated here) → `renderer` (quads only) → `ui` → `program`. Platform types never leak upward. UTF-8 internally; wide chars only at the platform seam. **As-built caveat, amended 2026-08-05:** `src/renderer` is still an 8-line stub and its work lives in `platform/{quads,text}.odin`. **`src/ui` is real** — it holds control GEOMETRY (`Button`, `pack`, opt-in pixel snapping) and every control in the product reads it: the find bar's row and replace buttons, and the menu bar's `Commands` item. The split that made it possible is that **`ui` decides where things are and `program` decides what they look like**: CLAUDE.md's one-producer rule never said the producer must draw, so `ui` is pure arithmetic over `f32` and strings — no COM, no device, no theme, no `Document` — which also makes it the first layer besides `base` that `odin test` can reach. Text advances cross the seam as numbers in `Metrics`, never as types, and `Button.tag` is an `int` rather than a `Command_Id` so nothing there names a type that lives upward. `Status_Cell` has not been moved onto it yet. Extracting `renderer` is still planned work. *Amended 2026-12-11 (HANDOFF §6ef, Hearth batch 1):* `src/renderer` is no longer a stub. It holds `Draw_List` + `flush`: the chrome (tabs, menus, palette, find bar, status bar, Settings, Font, history) appends rects and glyph runs in paint order and one flush submits them, one draw per run of a kind. It imports `platform` and calls `quads_draw` / `text_submit`; the pipelines themselves still live in `platform/{quads,text}.odin`, and the editor and preview still draw directly. Moving those (and the pipelines) is batch 10 of the Hearth plan.
- **One layout per widget.** A widget's geometry is produced by exactly one `*_layout()` procedure, consumed by the draw *and* the hit-test *and* the hover *and* the cursor. No procedure may both compute a coordinate and consume it, and scroll resolution must not happen inside the draw. **And test the seam, not the unit:** compare what is *drawn* against what is *clickable*, at boundary sizes, and verify the test by reintroducing the divergence and watching it fail. This rule exists because sixteen bugs in one session were all the same shape — a correct, tested function fed the wrong input, or its result read in the wrong space. See HANDOFF §6j.
- **Main thread builds UI and handles input, nothing else.** Jobs copy their inputs, work in private memory, merge results once per frame, abort via polled flag.
- **Events queue to the frame arena**, processed at one point per frame — no logic inside UI building. *(Partially honored: input is drained from the platform queue but acted on at several points in the frame, and some widgets still resolve state during the draw. Tightening this is part of the renderer/ui extraction.)*
- **Zero-is-initialization everywhere** (Odin default — don't fight it).
- Long paths: `\\?\` prefixed wide paths internally; never depend on the registry opt-in. **Unimplemented as of 2026-07-19** — there is not one `\\?\` in the tree. Treat as owed work, not as a description of the code.
- Full rebuild must stay under ~5 s. One small build script. No build system sprawl. *As built, 2026-12-18 (HANDOFF §6fa):* debug ~6.2 s, release ~21 s (LLVM optimization of one large module; the PDB adds ~4.6 s). Only `-use-separate-modules` gets near 5 s, and it makes lexing 2.3× slower. Whether to amend this rule to debug builds only is Wyatt's open decision.
- Commands/hotkeys declared once in a single enumerated table (`[Command_Id]Command`), registration compiler-enforced (`#assert` on length). *(2026-07-18, DA evidence:* the enumerated array satisfies "declare once" without a separate build-time codegen step, keeping the build a single Odin invocation. Add codegen only if non-Odin authoring is ever needed. See HANDOFF §Decisions.) Rebindable keys are a runtime user-keymap overlay, not codegen.
- Every repeated OS fetch gets a cache with an eviction scheme.
- Dependency bar: OS APIs + at most a couple of trusted single-file libraries, each individually justified. When in doubt, hand-roll.

## Verifying a change

- Build with `build.bat` (debug, console — headless modes print there). `build.bat release` is the shipped GUI-subsystem exe. A bare `odin build` omits the DPI manifest and is wrong for anything visual.
- `odin test src\base -collection:src=src` for pure logic. Headless modes in `test_modes.odin` for everything else — **set `NEWTPAD_SESSION_DIR` to a temp dir first**, or the session modes write to the real store under `%APPDATA%\Newtpad`.
- **A test that has never failed proves nothing.** Where a fix has an observable failure mode, reintroduce the bug, watch the test fail, then restore. Several "fixed" items turned out not to be — the glyph atlas grew only in the commit message — and this is what catches that.
- Prefer a check that cannot pass with the bug present: pointer identity over content comparison when the bug is a use-after-free, a real device over arithmetic when the claim is about the GPU.

## Git conventions

- **All commits, pushes, and merges are authored solely by Wyatt Guethlein's git account.** Never set Claude as author or committer, never add `Co-Authored-By: Claude`, "Generated with Claude Code", robot emoji, or any AI attribution to commit messages, merge commits, tags, or PR bodies. (`.claude/settings.json` sets `includeCoAuthoredBy: false` — do not override it.)
- Write commits, merges, and pushes exactly as a human engineer working on their own project would: imperative-mood subject under ~65 chars, body only when the *why* isn't obvious from the diff, no boilerplate, no changelog-dumps.
- Commit in logical, incremental units as the work progresses — the history should read like a person building the project, not one giant squash per session.
- Normal human branching hygiene: feature branches for risky work, fast-forward or ordinary merge commits as appropriate, push when a unit of work is complete and building.

## Project skills & agents

- `/devils-advocate <decision or design>` — structured adversarial attack before committing to anything significant. Use it liberally; it exists because unchallenged plans ship bugs.
- `/ideate <problem>` — divergent idea generation through Newtpad-specific lenses, then convergence with scoring.
- `/delegate <task>` — pick the right subagent pattern (fan-out templates for benchmarks, research sweeps, adversarial verification).
- Agents: `devils-advocate` (spawnable red-team reviewer), `precedent-scout` (how did Zed/4coder/File Pilot/refterm solve X?).
