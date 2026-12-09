# 01 — Vision: the dream, and the build measured against it

Audit 2026-12-09, slice 01. Tree at `47bd825` (v0.91.0, tagged 2026-09-04). Read-only; nothing was
built or run. "VERIFIED" below means I grepped or counted it in `src/` today; "DOC" means I am
relaying a document's claim without re-deriving it; "SUSPECTED" means read, not traced end to end.

## Verdict

Newtpad has **over-delivered on features and under-delivered on its own identity claims.** The V1
feature list from the 2026-07-18 research is done and then some — the build has a CSV grid with
two-key sort and Excel-style filters, an Obsidian-matched markdown preview, five document
formatters, tab tear-off and an undo-history panel, none of which the original V1 asked for. The exe
is 1.45 MB, comfortably inside the 2–3 MB promise. But the three sentences the marketing file leads
with after "it opens big files" — **never locks your file, tails a live log, works by what the file
is** — are exactly Wyatt's live bugs 4, 5 and 6, and the product cannot honestly be sold on them
today. Meanwhile **nothing on the commercial path has moved since the 2026-08-04 audit**: no
certificate, no licence code, no trial, no landing page, an installer that has never been run, and
the market research's own launch date (2026-10-06) passed two months ago with zero commits after
2026-09-04. The distance to V1 is no longer features. It is (1) making the headline claims true,
(2) the commerce and distribution machinery, and (3) deciding whether "customize everything" amends
the plugin lock — a decision Wyatt's newest request (user-defined highlighting) now forces.

---

## 1. The vision in one page

**What it is.** "The text-editor analog of File Pilot": a Windows-first Notepad replacement that is
ultra-fast, ultra-small (one ~2–3 MB exe), fully handmade (own UI, own text pipeline, own lexers),
and a **shipped commercial product, not a toy** (CLAUDE.md; HANDOFF §1). Scope "closer to Windows
Notepad than Notepad++".

**Who it is for.** Three descriptions exist, and they have narrowed over time:

| Date | Source | Buyer |
|---|---|---|
| 2026-07-18 | `research/demand-side-feature-research.md` §A | People fleeing Win11 Notepad's AI/telemetry/lag; the scratchpad user; the log/sysadmin crowd |
| 2026-08-04 | `docs/audits/2026-08-04/08-market-research.md` §2.2 | **"The second window"** — the Windows sysadmin / DevOps / support / data-ops engineer who already has an IDE open and needs somewhere else for the log, the CSV, the config, the scratch buffer |
| 2026-08-04 | `requested-features.md` §6 | That wedge adopted as the scope test: *"would they use Newtpad for this, or Alt-Tab to the IDE that is already open?"* |

One-line positioning on record: *"The other window. Newtpad opens the log, the CSV, the config and
the scratch buffer — instantly, at any size, without locking the file."*

**The five product principles** (File Pilot's, adopted verbatim — CLAUDE.md; Wookash notes):

1. Speed everywhere — a first-order effect that unlocks features (filter-as-you-type).
2. Minimal modern UI — content owns the screen; the command palette is the universal access point.
3. Simplicity — every added option signals leakage in core design. Fight options.
4. Personalization only at the edges — fonts, theme, hotkeys, animations.
5. Small standalone exe — size reflects absence of complexity; no install required.

**What "done" (V1) means** (HANDOFF §6aa, as amended):

- The six demand-side decisions (research §G): column/block editing, filter-to-matches, the scratch
  buffer as a hot-exit primitive, per-monitor DPI, a session-restore toggle — and first-party
  reformat *held out* to V2.
- Rebindable keys (fork 3).
- **The UI matching `docs/ui-spec/`** — moved to V2 on 2026-07-26, **moved back to a V1 gate by
  Wyatt on 2026-08-04**, with the markdown preview measured against Obsidian (C7, 2026-08-06).
- **A free public beta precedes the paid V1** (fork 2): landing page, download, signed build, price
  published early and held. Then commerce: trial, offline licence key, storefront.
- Deliberately *not* in V1: accessibility/UIA (fork 4 — "the beta and the paid V1 both ship with no
  screen-reader support"; the 08-04 reversal explicitly did not re-decide this).

**Explicitly out of scope.** LSP, project trees, terminal, git (CLAUDE.md scope row). Code folding,
file diff, spellcheck, the archive tree viewer, embedded Monaspace, theme contrast warnings, the
Explorer preview handler (cut 2026-08-04). Colour emoji, DRM/online checks, generic scripting.
Deferred to V2: plugins (narrow C-ABI), full multi-cursor, mermaid, complex-script shaping.

**Commercial intent.** Closed source, paid, perpetual licence, no subscription, no DRM, offline
honour-system key, unlimited no-signup trial. Recommended (not yet accepted on record) price:
**$39 launch / $49 standard, 12 months of updates**, Paddle as merchant of record, Show HN as the
launch lever, handmade/1.4 MB story as the distribution ticket rather than the pitch
(`08-market-research.md` §1.4, §2.3, §3).

---

## 2. V1 commitments → status

Source column is where the commitment was made. Evidence is `src/` unless marked DOC.

### 2a. The research V1 list and the §G decisions

| Commitment | Source | Status | Evidence |
|---|---|---|---|
| Single ~2–3 MB portable exe | CLAUDE.md, research §3 | **Shipped** | VERIFIED: v0.91.0 release asset `newtpad.exe` = **1,518,592 bytes (1.45 MB)** (`gh release view v0.91.0`; installed copy matches) |
| Multi-GB files open instantly | research §3 | **Shipped** | `platform/file.odin:29` `FILE_MMAP_THRESHOLD :: 16 MB`, mapped above |
| Encoding detect + convert, CRLF/LF | research §3 | **Shipped** | `base/encoding.odin` (UTF-8/16LE/16BE/CP1252); `.Eol_CRLF` etc. in `commands.odin:135,328` |
| Tabs + session restore, with an off switch | research §3, §G6 | **Shipped, with a live defect** | `settings.odin:565` Restore_Session; `main.odin:237`. Known bug 3 (extra unclosable tab on a new window) is in this path |
| Scratch buffer as hot-exit primitive | §G3 | **Shipped** | DOC `features.md` "Tabs and the session"; limits: 64 tabs restored, no backup >128 MB |
| Find/replace + regex + filter-as-you-type | research §3, §G2 | **Shipped** | `.Filter_Open` `commands.odin:59,426`; worker in `find.odin`. **But the filter view cannot be copied from (known bug 7)** — for a log user the result of a filter is the thing they want to paste |
| Unlimited undo | research §3 | **Partial** | DOC: `UNDO_MAX :: 200` (08-04 inventory C9). "Unlimited" was never true |
| Hand-rolled lexers: txt/json/env/ini/md/csv/log/xml/yaml/toml + C-like | research §3 | **Shipped, extension-keyed** | VERIFIED `highlight.odin:233-277`: 38 extensions, 9 lexers. `.py` deliberately plain (`highlight.odin:361`). **Lexer chosen by extension only** — known bug 6 |
| Command palette, every command rebindable | research §3, §6aa fork 3 | **Shipped** | `palette.odin`; `keymap.odin` (keys.txt overlay). Note `requested-features.md` §3 still says "only the user overlay is missing" — stale since v0.18.0 |
| Go to line, word wrap, zoom, light/dark | research §3 | **Shipped** | `.Goto_Line` `commands.odin:60`; Wrap_Default/Zoom/Theme rows in `settings.odin` |
| Explorer "Open with", drag-drop, `file.txt:123` | research §3 | **Shipped** (DOC for the CLI form) | `links.odin:41` Line_Ref; `parse_args` `main.odin:157`; `text_exts.txt` |
| Column/block editing | §G1 | **Shipped** | `block.odin` (1,371 lines); `.Block_Extend_*` `commands.odin:65-68`. 08-04 market research said two of these palette rows were dead — not re-checked here |
| Per-monitor DPI v2 | §G5 | **Shipped** | DOC HANDOFF §6g; `dpitest` |
| First-party JSON/CSV/XML reformat **held to V2** | §G4, §6aa | **Contradicted — shipped in V1** | VERIFIED `base/{json,css,xml,html}_format.odin` (958 lines), `.Format_Document` `commands.odin:89,433`. See GAP-06 |
| Sort lines / dedupe, bookmarks, keyword→colour rules, scrollbar match marks | §6aa batches 9–10 | **Shipped** | `commands.odin:72,84-85,1164`; `rules.odin` |
| Syntax highlighting viewport-first | CLAUDE.md hard rule | **Shipped** | DOC HANDOFF §6w; an open 08-04 HIGH says one keystroke permanently invalidates the lex index past 64 KiB for md/yaml/rust/odin — not re-checked |

### 2b. The gates added after the feature list

| Commitment | Source | Status | Evidence |
|---|---|---|---|
| UI matches `docs/ui-spec/` | Wyatt 2026-08-04 | **Partial** — "~24 remain" of 59 | DOC `ui-spec-gaps/README.md` (v0.91.0). 14 of the 59 were never real |
| Markdown preview "like we ripped the viewport out of Obsidian" | C7, §6de | **Partial, unverified at 1:1** | Built v0.91.0 from Obsidian's stylesheet; §6de Owed: *"Nobody has seen any of this at 1:1."* Still owed: images, footnotes, autolinks/reference links, CF_HTML copy, an inert-preview bug awaiting a diag run. Wyatt has since re-requested "identical to Obsidian, including code highlighting" (BRIEF) — so by his own measure this gate is not closed |
| Menus to spec | Wyatt 2026-08-04 (the named gap) | **Mostly shipped** | DOC §6ch, §6cj ("§6 is done except motion") |
| A full right-click context menu | BRIEF (new) | **Missing** | VERIFIED: `menu_open_ctx` has exactly three content callers — table header (`main.odin:916,971`), tab (`menu.odin:1319`), preview (`main.odin:999`). **The plain text editor has no context menu at all.** For a product sold as a Notepad replacement this is the single most conspicuous absent convention; ui-spec §0 says "conventions beat cleverness" |
| Motion (50 ms budget), Reduce motion, Follow Windows theme, high contrast | ui-spec §11, §17, §18 | **Missing** | VERIFIED: no `CLIENTAREAANIMATION` / `HIGHCONTRAST` anywhere in `src/` |
| Accessibility / UIA | ui-spec §18 | **Missing by decision** | VERIFIED: no `IRawElementProvider`/`UIAutomation` in `src/`. §6aa fork 4 |

### 2c. Distribution and commerce (the beta and paid-V1 gates)

| Commitment | Source | Status | Evidence |
|---|---|---|---|
| Code signing | §6aa batch 11 | **Missing — stub only** | VERIFIED `release.ps1:46-58`: `Invoke-CodeSign` prints "skipped" and signs nothing even when a thumbprint is set. Blocked on Wyatt buying a certificate |
| Defender false-positive submission | `requested-features.md` §3 | **Not done** (DOC) | Needs Wyatt's account |
| Real installer | §6aa batch 11 | **Partial — written, never run** | `installer/newtpad.iss` exists; DOC (`features.md:61`, inventory D3): install / upgrade-over-running / uninstall never executed |
| Updater | batch 11 | **Shipped** | `program/update.odin` (one HTTPS GET, no download-and-run) |
| Crash reporting a tester can send | batch 11 | **Shipped, and it has produced its first report** | `platform/crash.odin`; GitHub issue #1 (2026-09-09, open) arrived through it |
| LICENSE / EULA | batch 11 | **Shipped** | `LICENSE.txt`, `THIRD-PARTY-NOTICES.txt` at repo root |
| Landing page, download page, published price | §6aa BETA row | **Missing** | Nothing in the tree; no HANDOFF entry after §6cg mentions one |
| Trial, offline licence key, storefront | §6aa batch 12 | **Missing** | VERIFIED: no licence/trial/activation code in `src/` (the grep hits are comments and the word "trial" in unrelated text) |
| The two live passes that gate the beta (§6x theme tuning, §6z) | §6aa | **Unknown / owed** | DOC; `docs/live-pass-v0.60.0.md` covers 12 releases never walked |

**Read across the three tables:** 2a is green with two contradictions; 2b is amber; **2c is almost
entirely red and is the same red it was on 2026-08-04.**

---

## 3. Principle drift

### GAP-01 — The headline sales claims are the live bugs (severity: HIGH)

`docs/marketing/marketable-features.md` ranks five claims "by how much work each does in a purchase
decision". Claims 2 and 3 are, verbatim, *"It never locks your file"* and *"A live log tails itself,
without losing your place"*; the market research names them as closing capability #1 for the
"second window" buyer. Wyatt's live-use list (BRIEF) says: **4. files are locked while open; 5. log
refresh does not work, new lines do not appear at the bottom.** The marketing file's own rule is
"every claim carries its evidence" — the evidence cited is `features.md`, i.e. another document.

What I could establish by reading (root cause belongs to the file/watch slice):

- VERIFIED: any file ≥ 16 MB on a local fixed drive is memory-mapped and the mapping is **held for
  the life of the tab** (`platform/file.odin:187-224`; `fv.hmap` closed only at `:845`).
  `doc_detach_mapping` has exactly one caller, `main.odin:1544`, and it runs only **after the
  watcher has observed a change**. So for a large log that nothing has written to yet, the pin is a
  state, not "a moment" as `features.md:41-44` puts it: a rotate/delete/replace attempt fails with
  `ERROR_USER_MAPPED_FILE`, and a *failed* operation changes no timestamp for the watcher to see.
  The files this bites are exactly the ones the positioning is about (big live logs).
- VERIFIED: the first observed append to a mapped file calls `doc_detach_mapping` — per the 08-04
  audit's still-listed CRITICAL #3, an uncapped whole-file private copy on the input thread. So
  "opens a 4 GB log at ~0 private memory" and "tails it" cannot both hold for the same file.
- VERIFIED: tail-follow is conditional on three things a user cannot see — UTF-8 without BOM
  (`doc.odin:3470`), buffer length exactly equal to the last stamp (`:3476`), and the caret already
  at end of buffer (`:3493`). Clean, small, UTF-16 or BOM'd logs fall to `doc_reload` instead.
- SUSPECTED for small files (bug 4 as Wyatt describes it is not limited to large ones) — not traced.

The rule CLAUDE.md states as hard — "Never lock the user's file… mmap paths must handle files that
grow/change underneath" — is met for *change* and not for *the other program's attempt to change*.

### GAP-02 — "What kind of file is this" is answered by the extension alone (severity: HIGH)

The promise in CLAUDE.md's first paragraph is "opens any text-ish file natively". VERIFIED:
highlighting is `EXT_LEXERS`, a table keyed on extension (`highlight.odin:233-277`,
`highlight_lexer_for(path)` at `:367`); table view is `path_has_ext(doc.path, {".csv", ".tsv",
".tab", ".psv"})` (`doc.odin:456`). A log saved as `.txt` is plain; a CSV saved as `.txt` cannot
enter the grid (known bug 6). The product already knows how to do better — Format Document sniffs
the first non-space byte when the extension is unhelpful (`doc.odin:519-551`), because Wyatt asked
for exactly that. `doc.odin:474` records the reason table availability does *not* sniff (it would
flicker while typing); that is an argument for a per-tab "treat as…" override, which does not exist
either. There is **no command to set a tab's language or view by hand**, and the status bar has no
language cell that could host one (ui-spec §13 specifies one). For the "second window" buyer —
whose files arrive as `export (3).txt` and `app.log.1` — this is a first-ten-minutes failure.

### GAP-03 — "Fight options" (severity: MEDIUM — drifting, not yet lost)

VERIFIED counts:

| Surface | Count | Where |
|---|---|---|
| Settings rows | **16**, in four groups | `settings.odin:561-584` |
| Font page rows | 3 (family, style, size) | `fontpage.odin:25` |
| Persisted keys in `settings.txt` | 22 | `settings.odin:369-451` |
| User-editable config files, live-reloaded | 3 (`.theme`, `keys.txt`, `rules.txt`) | `theme.odin`, `keymap.odin`, `rules.odin` |
| In-content controls | 1 (preview column: Full/Left/Centre/Right) | §6de |
| Commands | 134 enum members incl. `.None` | `commands.odin` |

The UI spec's own target list is 13 rows, and it says "group headers earn their keep at ten". 16 is
not a scandal. The drift is in *which* rows were added, because several are exactly what Principle 3
calls leakage — a toggle shipped instead of a decision: **Blink the caret**, **Highlight the current
line**, **Show links** (a three-way style), **Reflow column** separate from wrap, **Remember last
view used**, **Show menu bar**, and the preview's four-state column chosen because the spec's 72ch
and Wyatt's own Obsidian disagreed. Each was individually reasonable. Collectively the settings page
has grown 13 → 16 in the same period the product has been *removing* scope elsewhere on principle
(theme contrast warnings were cut as "options fighting"). The trend to watch is Wyatt's
"customize everything… I don't want to limit people" (2026-08-04) — that sentence and Principle 3
cannot both be the rule; see §5.

Where the principle is being honoured well: themes are a file, not a colour picker; keys are a file;
there is no per-language settings page; zoom scales the document only.

### GAP-04 — "Small exe; size reflects absence of complexity" (severity: LOW for size, MEDIUM for what it reflects)

Size is fine and the trend is known: 0.69 MB (07-19) → 1.06 (v0.17) → 1.38 (v0.66) → **1.45 MB
(v0.91.0)**. Still half the floor of the 2–3 MB target.

The second half of the principle is where the drift is. VERIFIED line counts today:

| | Lines |
|---|---|
| `src/program` excluding the harness | 38,107 |
| `src/base` excluding tests | 6,672 |
| `src/platform` | 6,835 |
| `src/ui` excluding tests | 303 |
| **Product code** | **~51,900** |
| `test_modes.odin` alone | 41,137 |

**CLAUDE.md still says "~11k lines of Odin"**, and `requested-features.md` used "an 11k-line
product" as the *price argument* for deferring mermaid ("a layout engine is 1,500–2,500 lines in an
11k-line product"). The product is roughly five times that. The mermaid decision may well still be
right, but the denominator it was argued from is wrong, and any future "too big for core" argument
should be made against ~52k.

Also unmeasured since v0.17.0: **the ~5 s full-rebuild rule.** The last recorded numbers are
5.07–5.31 s at a 1.06 MB exe (HANDOFF §5 L350-356). The exe is 43% larger now. I was not permitted
to build; treat the rule as *unverified, probably broken* until someone times `build.bat release`.

And two release-shape leftovers: shaders are still compiled at startup from embedded HLSL, keeping
the `d3dcompiler_47.dll` dependency (`platform/quads.odin:8` — "wanted before ship", comment only),
and `NEWTPAD_TESTS` correctly gates the harness out of release (`build.bat:43`).

### GAP-05 — "Notepad-first, not Notepad++/IDE" (severity: MEDIUM — the scope moved, and the constitution did not)

VERIFIED: `markdown.odin` (6,574) + `table.odin` (4,913) = **11,487 lines — 30% of the non-test
program, and more than the editor core** (`doc.odin` 5,586 + `find.odin` 2,039). The two "views" are
now the largest things in a product whose scope row says "closer to Windows Notepad than Notepad++".
The last entire batch (v0.91.0) was typography parity with a different product's reading view.

I do not think this is a mistake. The 08-04 market research argues, with evidence, that the CSV grid
is the capability with the *least* free competition and one of three that close a sale; and
`requested-features.md` §1 already worked out that "is it an IDE feature" was the wrong test. But
the honest statement is that **Newtpad's scope is no longer "Notepad-first". It is "the second
window": a viewer-editor for logs, tables, configs and notes.** CLAUDE.md's scope row, the "~11k
lines" line, and the Locked Decisions table all still describe the earlier product. That matters
practically: every agent that reads the constitution is told to resist exactly the work Wyatt keeps
(correctly) asking for, and the markdown preview in particular has no scope ceiling on record —
"identical to Obsidian" is an open-ended target (images, footnotes, callouts, embeds, mermaid,
math…) for a surface the buyer in §2.2 of the market research barely uses. The research's own
ranking puts markdown under "supporting, not leading".

The scope question worth putting to Wyatt plainly: **is the Obsidian-grade preview for the buyer, or
for Wyatt?** Both are legitimate (he is the daily driver and the only tester), but they imply
different stopping points.

### GAP-06 — Decisions reversed by shipping rather than by deciding (severity: LOW, pattern MEDIUM)

- Research §G4 / §6aa: first-party reformat is **out of V1, held as the V2 plugin proof**. Then
  Format JSON shipped (v0.44.0), then CSS/SCSS/XML, then HTML. `requested-features.md` §3 still
  lists it under V2 with "Wyatt may have just moved this". The consequence was noticed afterwards:
  *"the ABI has lost both its motivating examples."*
- §6aa fork 1: UI overhaul is V2 → reversed to V1 on 2026-08-04 (this one *was* recorded properly).
- ui-spec §9.3 serif body → overruled by C7; §8 wrap cap → removed; §9.4 block sync → overruled.
- "Glyph-atlas eviction" and "arenas on VirtualAlloc" — rules that described code that never
  existed, amended after two audits had cited them as fact.

The pattern is healthy when it ends in an amendment (arenas, C1–C9) and unhealthy when the shipped
code is the only record (reformat). CLAUDE.md's "do not relitigate without new evidence" is being
applied to agents but not to feature requests.

### GAP-07 — "Speed everywhere" (severity: LOW — the principle best kept, but thinly measured)

Numbers that exist (all DOC; none re-measured today):

| What | Number | Source |
|---|---|---|
| Launch to first frame | **220 ms**, of which 133 ms is `D3D11CreateDevice` | HANDOFF §6ba |
| Find, 8 MB buffer, `-o:speed` | 0.10 ms literal / 0.29 ms regex per keystroke | marketing file |
| A frame | 38 `text_draw` + 4 `quads_draw` | `drawcount` |
| Two-key sort at 100k rows | ~258 ms (one key), ~460 ms (three — hence the cap of 2) | §6bc |
| 2000-line markdown paragraph | 13.4 → 1.6 ms/frame | §6bd |
| Block edit, 20th press | 63.97 ms, 95% reads (unfixed: `pt_insert` never coalesces) | §5 |
| Links layout scrolling 200 missing targets | 3.32 ms/frame, with filesystem stats on the frame path | §5 |

What does *not* exist: any number for the headline claim. There is no recorded time-to-first-paint
for a 4 GB file, no scroll-to-end time, no filter-arm latency on a multi-GB log, and no comparison
against Notepad++/EmEditor/klogg — which the market research says is the 30-second demo the whole
launch hangs on. The slow paths that are known are all on the input thread and all open from the
08-04 audit (DOC, not re-verified): `Ctrl+→` over a 4 MB token (0.2–0.4 s, auto-repeating), the
whole-file detach copy, the text pipeline's one-allocation-two-maps-one-draw per string.

Idle cost: the marketing file's "Cannot claim yet" row says the app redraws at vsync when idle.
**That row is false** — VERIFIED `main.odin:429` blocks in `plat.window_wait_message`. This absence
claim has now survived three refutations (07-25 audit, 08-04 inventory H3, today) and is costing
the product a true selling point.

### GAP-08 — "Minimal modern UI; the palette is the universal access point" (severity: LOW)

Held, with one self-inflicted wound. The menu bar ships visible (a recorded client decision). The
`☰` moved from "opens the palette" to "opens the menus", and `Commands Ctrl+P` took a menu-bar slot.
No side panels exist; the archive tree was cut specifically to keep it that way. The wound is the
missing editor context menu (table 2b): "content owns the screen" was never meant to mean a
right-click on the content does nothing. And 134 commands with 72 palette-exposed means the palette
is not in fact universal — the BRIEF's request to right-click a filtered line for context is a sign
that some actions only make sense *at a location*, which a palette cannot express.

---

## 4. Hard engineering rules the docs admit are unmet — current truth

| Rule (CLAUDE.md) | What CLAUDE.md says | Truth in code today |
|---|---|---|
| Long paths via `\\?\` | "**Unimplemented as of 2026-07-19 — there is not one `\\?\` in the tree.**" | **CLAUDE.md is wrong, in the product's favour.** VERIFIED: `platform/path.odin`, `file.odin`, `instance.odin`, `window.odin`, `text.odin` all carry it. **Residual gap, VERIFIED still open since the 08-04 audit flagged it:** `keymap.odin:488,656,658`, `rules.odin:440,597,599`, `perf.odin:80`, `diag.odin:87` use `core:os` directly and bypass the seam. Reachable only when the config dir itself is deep (`NEWTPAD_SESSION_DIR`). The CLAUDE.md sentence was flagged for Wyatt on 2026-08-04 and is unchanged |
| Layer boundaries: `renderer` (quads only) | "still an 8-line stub… extracting `renderer` is still planned work" | **Accurate.** VERIFIED `src/renderer/` is one 8-line file. The work lives in `platform/{quads,text}.odin` |
| `src/ui` | "real — holds control geometry… `Status_Cell` has not been moved onto it yet" | **Accurate but generous.** VERIFIED 303 non-test lines in `control.odin`. It is a button/pack geometry library; the immediate-mode UI itself is ~38k lines in `program`. "Fully handmade immediate-mode UI" is true; "a `ui` layer" is 0.8% true |
| Events queue to the frame arena, processed at one point per frame | "*Partially honoured*" | **Accurate; still partial.** VERIFIED: `links_layout` is called from the hit-test and the draw (`main.odin:1311,1332,2396`) and stats the filesystem; `doc_max_hscroll` mutates the document from the frame path (`main.odin:1514,1829`). `key_route`/`press_route` (§6cz, §6de) are real progress toward one decision point |
| One layout per widget; scroll resolution must not happen inside the draw | Stated as absolute | **Violated in one known place.** VERIFIED: the dropdown draw path still calls `menu_scroll_to_item` (`menu.odin:1517`), which writes `menu.top`. Registered in §5; the shape that cost three releases. And known bug 1 (gutter absent at top, text over numbers when h-scrolled) is, on its face, this rule failing for the gutter — another slice owns the root cause |
| Never lock the user's file | Stated as absolute | **Violated for mapped files** — GAP-01 |
| Viewport-first; "no frame ever shows emptiness" | Stated as absolute | Largely held (DOC). Known bug 1 is a frame that shows a missing gutter |
| Memory row (arenas) | Amended twice, honest | Accurate |
| Commands declared once, "`#assert` on length" | Stated | **Half true.** VERIFIED `command_table := [Command_Id]Command{…}` (`commands.odin:224`) — an enumerated array, so the compiler enforces totality by construction. There is **no `#assert`** in `commands.odin` (there is one in `theme.odin:250`). Harmless, but the rule text describes a line that is not there |
| Full rebuild under ~5 s | Stated | **Unmeasured since v0.17.0** — GAP-04 |
| Every repeated OS fetch gets a cache with eviction | Stated | Not audited here |
| Dependency bar | Stated | Held: one C shim (`guarded_copy.c`), no vendored libraries (DOC, `THIRD-PARTY-NOTICES.txt`) |

Also worth a line: HANDOFF's opening still says CLAUDE.md "is gitignored and exists only on Wyatt's
disk". **That is stale** — VERIFIED `git ls-files CLAUDE.md` lists it, so it is tracked. The warning
that the constitution "has no backup, no history" (repeated in §6aa) no longer applies.

---

## 5. The newly requested features against the vision

| Request (BRIEF) | Fit | Strain |
|---|---|---|
| **Right-click in the Ctrl+L view to see surrounding lines without losing the filter** | **Squarely on-vision.** Research §B2 asked for exactly this on day one: "ideally a separate pane with ±N context". It is the log-triage capability the market research calls the daily-use half of the large-file story | None on principle. Mechanically it needs (a) a context-menu surface in the editor, which does not exist, and (b) the filter view to be a first-class surface — which it is not yet, given it cannot even be copied from (bug 7). Do bug 7 first; they are the same missing layer |
| **A full right-click context menu** | **On-vision and overdue.** ui-spec §0: "conventions beat cleverness". The Wookash notes even say how: "keep our context menu 100% our own" — never `IContextMenu` | Only Principle 2 if it becomes a dumping ground. The machinery exists (`menu_open_ctx`, three callers); this is wiring plus a decision about contents. Keep it to location-dependent actions |
| **Markdown preview identical to Obsidian, incl. code highlighting** | Consistent with C7, already a V1 gate | **The largest strain on scope** — GAP-05. "Identical" has no stopping point: images, footnotes, callouts, embeds, math and mermaid are all part of Obsidian's reading view, and mermaid was deliberately deferred on cost. Fence highlighting is bounded and cheap *if* the lexer exists; today fences resolve through the same extension table, so "more languages in fences" and "more highlighting formats" are one piece of work. **Needs a written definition of "identical" — a fixture list — before another batch is spent on it** |
| **More highlighting formats** | On-vision. `.py` has had no lexer since day one and the marketing file calls it "the most likely single objection in a launch thread" | Each first-party lexer is hand-written code in the exe forever. Nine lexers is ~a third of `base`. This is the pressure that makes the next row attractive |
| **A way for users to add their own highlighting** | Fits Principle 4 (personalization at the edges) *if* declarative | **This is the request that meets the plugin lock head-on** — below |

### User-definable highlighting vs. "plugins post-V1, narrow C-ABI, never generic scripting"

The lock has three clauses, and the request touches each differently:

1. **"Post-V1."** Wyatt parked plugins until after the beta on 2026-08-04. A user-lexer mechanism
   shipped before then is either *not a plugin* or it is an unrecorded reversal. Say which.
2. **"Narrow C-ABI (formatters + viewers)."** A lexer is neither. A native-DLL lexer would be a
   third plugin kind, and it would be called per visible row on the frame path — the lock's
   "worker threads, timeouts" clause exists precisely so third-party code is never there. It would
   also end the single-exe story and worsen the AV posture during the SmartScreen window
   (`requested-features.md` §4 costs 1–2). **A DLL lexer is the wrong shape. I would rule it out.**
3. **"Never generic scripting."** A *declarative* grammar file is not scripting, and the product
   already has the exact precedent: `rules.txt` maps a pattern to a **theme role name**, reloads on
   save, and needs no restart. `requested-features.md` §4 already names this as "the cheap middle…
   user-defined lexers… no code-execution boundary, no DLL and no AV surface."

So the vision-compatible form exists and is cheap in concept: a `languages\*.lang` file declaring
extensions (and optionally a first-line sniff — which also addresses GAP-02), line/block comment
markers, string delimiters, a keyword list per role, and a number rule; compiled into the same
token stream the built-in lexers emit; roles, never RGB. That covers Python, Lua, Ruby, Dockerfile,
Makefile, most config dialects — the long tail — and it could *replace* several of the eleven
hand-written C-family vocabularies, which is the direction Principle 5 points.

Three honest costs:

- **It is a locked-decision amendment and should be recorded as one**, the way the arena row was.
  Suggested wording: "user-defined *data* (themes, keys, colour rules, language definitions) is
  core and declarative; user-supplied *code* is the plugin system and stays post-V1."
- **The state machine is the hard part, not the keywords.** Every stateful built-in carries a
  hand-written `resync_anchor` + `resync_validate` pair (`highlight.odin:233-277`) so that
  highlighting is correct when you land in the middle of a 4 GB file. A user grammar needs that
  derived automatically from its block-comment/string declarations, or user languages silently
  mis-colour past 64 KiB — the exact failure the 08-04 audit already found in four built-ins. A
  design that cannot answer this should not start.
- **The moment it takes regexes, it inherits TextMate-grammar expectations** ("why can't I just
  drop in the VS Code grammar?") and a per-row regex cost on the frame path. Decide the ceiling up
  front: fixed-vocabulary declarations, not a regex engine. That *does* limit people — which is the
  thing Wyatt said he did not want — so it is a trade to put to him, not a free win.

Tree-sitter remains what the research said it was: revisit only if grammar-driven highlighting is
demanded, cost unmeasured. This request is that demand arriving; the answer should still be no
until someone measures binary and startup impact.

---

## 6. What most separates today's build from a shippable commercial V1 — ranked

1. **The headline claims are not true on Wyatt's own machine** (GAP-01, bugs 4 and 5). Never-locks
   and tail-follow are marketing claims 2 and 3 and the named closing capability for the buyer.
   Until they hold for a ≥16 MB live log — and a test fails when they do not — there is no honest
   landing page. Includes the three data-loss CRITICALs still listed open from 2026-08-04
   (faulted mapped save writes zeros; `Ctrl+S` overwrites an externally changed file — VERIFIED
   that nothing on the save path reads `disk_changed`: `commands.odin` never mentions it and
   `doc_save_err` only clears it, at `doc.odin:2584`; the uncapped detach copy). Priority 1 in CLAUDE.md is "correctness and data-loss bugs"; these have
   waited four months behind typography.
2. **An unreproduced crash in the released build, from the first external-channel report** (issue
   #1, open since 2026-09-09). One crash report in the first week of a tagged release, with a
   tester population of roughly one, is a rate that cannot go to strangers.
3. **No commerce exists at all** — licence key, trial state, reminder, storefront, price decision.
   Net-new product code that must respect "no telemetry, no timers", plus Paddle verification lead
   time. Unchanged since 2026-08-04.
4. **Unsigned, flagged by Defender, installer never run.** Signing is a stub; the false-positive
   submission is unfiled; the SmartScreen reputation clock (2–8 weeks, cannot be bought) has not
   started. All three are blocked on Wyatt personally, and each week they wait is a week added to
   the earliest possible launch.
5. **Files are recognised by extension only, with no manual override** (GAP-02, bug 6). First-ten-
   minutes failure for the target buyer; cheap relative to its visibility.
6. **Basic editor conventions missing or broken**: no right-click menu in the text editor; cannot
   copy from the filter view or (per bug 7) the preview; the line-number gutter misdraws (bug 1);
   session restore manufactures an unclosable tab (bug 3). None is deep; together they are what a
   reviewer writes about.
7. **Verification debt on real pixels.** Nothing has ever been verified against GUI input except by
   Wyatt, and the owed list has only grown: the v0.60.0 pass (12 releases), §6x theme tuning, and
   the v0.91.0 preview at 1:1. A public beta is the mechanism the plan itself names for converting
   this debt — which is an argument for reaching beta with a *smaller* surface, not a more
   Obsidian-like one.
8. **The UI-spec gate has no finish line.** "~24 items remain", the preview's target is another
   product's stylesheet, and "identical to Obsidian" was re-requested after the batch that was
   meant to deliver it. Without a written, finite definition of done for §9, this gate absorbs
   every future batch (GAP-05).
9. **No measured proof of the speed claim, and no public artefact** — no benchmark of the 4 GB
   open/scroll/filter against the named competitors, no landing page, no engineering post. The
   market research's nine-week plan assumed these; none exist, and its launch date has passed.
10. **The constitution describes a different product** (GAP-04/05/06; §4). "~11k lines",
    "Notepad-first", "long paths unimplemented", "`#assert` on length", a V2 roadmap that still
    lists shipped features. Not user-visible — but every session starts by reading it, and three
    audits in a row have spent effort rediscovering which sentences are false.

**The one-sentence version:** the product is ahead of its plan on features and four months behind
it on everything a stranger with a credit card would touch first.

---

## Findings index

| ID | Severity (distance from vision) | Status | One line |
|---|---|---|---|
| GAP-01 | HIGH | VERIFIED (mapping lifetime, tail preconditions); root cause of bugs 4/5 SUSPECTED | Marketing claims 2 and 3 are Wyatt's live bugs 4 and 5 |
| GAP-02 | HIGH | VERIFIED | Language and table view keyed on extension only; no manual override (bug 6) |
| GAP-03 | MEDIUM | VERIFIED (counts) | 16 settings rows vs. the spec's 13; several are toggles-instead-of-decisions |
| GAP-04 | LOW / MEDIUM | VERIFIED (size, lines); build time UNMEASURED | 1.45 MB is fine; "~11k lines" is ~52k; the 5 s rebuild rule unmeasured since v0.17 |
| GAP-05 | MEDIUM | VERIFIED (line counts) | Markdown + table are 30% of the program; scope is "second window", constitution still says "Notepad-first" |
| GAP-06 | LOW | VERIFIED | Reformat shipped in V1 against a recorded decision; roadmap doc never updated |
| GAP-07 | LOW | DOC | No measurement exists for the headline large-file claim; a true idle-CPU claim is still listed as unclaimable |
| GAP-08 | LOW | VERIFIED | No context menu on the text editor |
| GAP-09 | HIGH | VERIFIED | Commerce/distribution (table 2c) unchanged since 2026-08-04; planned launch date passed |
| GAP-10 | LOW | VERIFIED | CLAUDE.md hard-rule text wrong in four places (§4) |

Previous audit (`2026-08-04/07-feature-inventory.md`, `08-market-research.md`): its group-H "already
built, docs stale" corrections were mostly applied to the queue files; **not** applied: CLAUDE.md's
long-path sentence, the marketing file's idle-CPU row, `requested-features.md` §3's rebindable-keys
and reformat lines, and the `core:os` bypasses in `keymap/rules/perf/diag`. Its D-group
(ship-readiness) is unchanged except that the installer comment about a missing `.ico` was not
re-checked.

## What I did not cover

- No build, no headless modes, no timing. Every performance number is relayed from a document.
- Root causes of the seven known bugs — I established only what bears on the vision (GAP-01, -02).
- `docs/2026-07-25-forgotten-feature-audit.md` was read by heading and through HANDOFF §6u's summary
  of it, not line by line. `docs/features.md` was read to line 130 plus headings.
- `docs/ui-spec/newtpad-ui-spec-v1.md`: §0, §11, §20, §21 read in full; other sections by heading.
  The HTML mockups were not opened. Per-section spec conformance is relayed from
  `ui-spec-gaps/README.md`.
- The 08-04 audit's open CRITICAL/HIGH items are cited as "still listed open"; only the `Ctrl+S` /
  `disk_changed` one was spot-checked.
- Whether the two `Block_Extend_Left/Right` palette rows are still dead; the "cache with eviction"
  rule.
- Competitor state after 2026-08-04 — a separate slice.
