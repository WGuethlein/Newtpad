# Requested and owed features

One of three lists: **bugs** live in [reported-bugs.md](reported-bugs.md), **what already works** in
[features.md](features.md), and everything owed or asked for lives here.
Same rule as the bug list: **when an item ships, delete it from here and record it in the HANDOFF entry
instead** (and add it to `features.md`). This is a queue, not a history.

First compiled 2026-07-30 from HANDOFF §5/§6, every `### Owed` section, `docs/ui-spec/`, the 2026-07-25
forgotten-feature audit, the live-pass files and the project memory. **Last revised 2026-12-18, at
v0.142.0 (main `12ddb2a`):** shipped items were deleted after a check in the code (the command table,
the Settings sheet, the menus and the files the HANDOFF entry names), and §3 was rewritten from the
commerce decisions of 2026-12-13/14. An item marked *(not re-verified 2026-12-18)* was kept as it was
because that pass did not read its code. Where an item was **decided** one way or the other, that is
recorded: several items here were ruled out once, and to raise one again is a reopening, not a new idea.

---

## 1. Asked for directly, unscheduled

### Format minified JavaScript — asked for 2026-08-02, deliberately NOT built

Wyatt, after JSON/CSS/XML shipped: *"add js for later future request"*. The reason it is not built is
not effort. **The technique the other formatters use cannot be made safe for JavaScript.** JSON, CSS,
XML and HTML are token re-emitters, safe because whitespace is not significant (or, in XML and HTML,
can be detected locally). JavaScript has Automatic Semicolon Insertion (`return\n  x` returns
`undefined`), a `/` that is a regex or a division depending on parse context, and template literals
that nest expressions. So a JS formatter is a real parser plus a printer (Prettier is about 100k lines),
and a partial one is **worse than none**: this command edits the buffer, and its failure mode is code
that silently does something different. If it is ever built first-party, it needs its own spec, a real
parser and a differential test that re-parses the output and proves the AST is unchanged. It is a good
example for the plugin system.

### Mermaid diagrams and math in the Markdown preview — DECIDED: V2, as a plugin, no WebView2

**Today (§6dv, v0.109.0):** `$math$`, `$$math$$` and ```` ```mermaid ```` show as labeled source
blocks, not rendered. The parity ledger carries them as class C (out of scope).

**Decisions:** 2026-07-31, not in the core exe, deferred on **cost**, not on scope (a layered
Sugiyama-style layout is 1,500–2,500 lines before parsing). 2026-08-02 (*"drop mermaid … for v2+"*): it
waits for V2 and becomes the plugin system's motivating example. 2026-12-13 (P04): *"Avoid WebView2 if
it can be avoided."* The use case is Wyatt's spec-driven design work.

**Three questions to settle before a spec, because the third is a day-one design decision:**

1. Static render in the preview (the baseline)?
2. Live render as you type (sets a latency budget for the layout engine)?
3. Click a node to jump to the section that describes it (needs source byte offsets through every
   node: easy if designed in, painful to retrofit)?

**Scope:** name a subset, do not chase "full Mermaid" (about 15 diagram types, each with its own
grammar and layout). The subset that fits spec work: `flowchart`/`graph` and `sequenceDiagram`;
`stateDiagram` comes almost free from the flowchart engine. **Needs first:** line/curve primitives
(everything today is axis-aligned quads) and the plugin boundary itself, designed for a viewer that
returns geometry and hit regions, not only text or a bitmap.

### A live HTML/CSS editor — DECIDED 2026-12-13 (P05): a second product, later

Not a Newtpad feature. Recorded so nobody adds it to the core.

### Find in All Tabs: a results list — owed (§6ee)

Every match across the tabs in one panel. Without it the filter view (`Ctrl+L`) cannot span tabs.

### Regex across lines — a decision for Wyatt (§6eb)

Since v0.113.0 `^` and `$` are per line, and a regex that spans lines (`o\nb`) finds nothing. A
multi-line opt-in is his call. Also owed there: a line longer than one search block plus slack is still
split, so `^`/`$` can be wrong on it.

---

## 2. Owed to the UI spec

The Hearth UI (`docs/ui-spec/`, direction D) shipped across v0.118.0–v0.130.0 (HANDOFF §6ef–§6er), with
the owner's look-and-feel decisions in §6ew/§6ex. **The current owed list for the chrome is the "Still
owed after Hearth (one list)" at the end of HANDOFF §6er**: owner questions (the scrollbar when the file
fits, many tabs, the mark's corners, the icon, the Font screen's order, the 76-column measure, the
preview's top in Split, the find card's Tab order, the view switches, the Shift chords, the tooltip
words), the palette's bar takes no press, "a pick list keeping its full 400 px height" (needs a
reproduction), link titles as tooltips in the preview, and the log rows' level-token weight.

**The Markdown preview's owed list is the parity ledger**, `tools/obsidian-ref/known-diffs.json` (178
rows on 2026-12-18: class A = wrong, a batch owns the fix; B = accepted, with the reason; C = out of
scope). `tools/obsidian-ref/run.py` fails on a new difference and on a ledgered one that went away.
HANDOFF §6dr has the method.

Spec items that are not on either list:

- **§15, the drop ring.** The 2 px accent ring while a file is dragged over the window is not built.
  Newtpad uses `DragAcceptFiles` + `WM_DROPFILES`, which gives no drag-over event. It needs OLE
  `IDropTarget` (`OleInitialize`, `RegisterDragDrop`, a hand-written COM vtable in `platform`). Its own
  batch, deferred 2026-08-02.
- **§16, a document icon per associated extension** (the installer registers one `DefaultIcon` for
  all of them, `install.odin:98`), and **a monochrome variant** for the notification area *(not
  re-verified 2026-12-18)*.
- **§18, a UIA provider / screen-reader support.** §6aa decided that the beta and the paid V1 ship
  without it, and that it rides with a later UI refresh.
- **§9, outside the ledger:**
  - **Concealment** (hide `#`/`**` on lines without the caret). **Not in the UI spec**: §9.2 asks the
    editor only to dim the marks, which shipped in v0.60.0. Wyatt asked for it. It makes the drawn
    column differ from the byte column, so the caret, selection, find, links, hit-tests, h-scroll,
    wrap and Home/End all have to learn hidden runs, and a line's geometry starts to depend on the
    caret. Needs its own spec before code.
  - **A rich-text copy (`CF_HTML`)** from the preview, so a paste into Word keeps bold and headings.
    A second clipboard format and serializer (`markdown.odin:6497`).
  - **Sub-block Split scroll sync** over a long hard-wrapped paragraph. Today the sync is per block,
    which is what §9.4 asks for. The hard half is the inverse map in `md_anchor_top_byte`
    *(not re-verified 2026-12-18)*.

---

## 3. Roadmap: to the first sale, and after

The plan of record as of 2026-12-18. Sources: `docs/ui-redesign/decisions/answers-2026-12-13.md`
(Parts 4, 7, 9, 10, 11), `research/commerce-2026-12-13.md`, and the website/licensing spec
`docs/superpowers/specs/2026-12-14-website-licensing.md` on branch `claude/spec-website-licensing-a9bfa1`
(**not merged into main**; the latest commit there is `c7c8274`, which adds Paddle's refund and
chargeback fees and open question Q10).

### What is decided

| Topic | Decision | Source |
|---|---|---|
| Model | One paid product, every feature on. **Sublime-style evaluation:** free to evaluate, no time limit enforced, continued use needs a license (honor system). Nothing is ever locked, blocked or watermarked. | P01, spec W2 |
| Reminder | 14 quiet days from the first run, then a quiet notice at most once a day, at the first save of the day. Never modal. **Built** (v0.141.0, §6fc). | D5 |
| Price | **$30.** $25 for early buyers, through a $5 Paddle discount code that ends at V1. The text never says "one-time". | P02, P03, D8 |
| Updates | A key gives 3 years of updates. A renewal gives 3 more years from the renewal date, at **$15**. A version you have keeps working. | P03, D7, spec W6 |
| Key | Ed25519-signed text: name, Paddle order ID, dates, key ID. No email. Checked offline. Signed by hand with `newtpad-sign` at beta volume. **Built**; key `k1` is trusted (`src/program/license_pubkey.txt`), so the reminder, the price and Buy are live. | P09, P10, D4 |
| Merchant | Paddle Billing, merchant of record. The owner sells as an individual in the USA. | P06, P08 |
| Installer, updater | Built into newtpad.exe; the updater checks once a day and trusts only our own Ed25519 signature. **Built** (v0.138.0, §6ez). | Part 7 |
| Channel | A signed direct download first. **A free Microsoft Store listing later**; the same Paddle key unlocks it (0% Store fee). | D1, D3 |
| Signing | **Azure Artifact Signing** (about $9.99 a month), later. The owner opens the account himself. No certificate gives instant SmartScreen trust since 2024. | D2 |
| Name | The product stays **Newtpad**. newtpad.com/.org/.net/.dev are bought. No paid name clearance; he may file the mark himself later (about $350, one class). | Part 10 |
| License text | One "Newtpad License" for the exe and the source replaces the Sustainable Use License from the first paid version. Claude drafts it and the other legal pages from public models; each says no lawyer reviewed it; a lawyer review when sales pay for it. | spec W1, W3 |
| Refunds | 30 days, full refund, no questions. A refunded key is revoked in a later release and Newtpad keeps working as an evaluation copy. | spec W5 |
| Website | Static, handmade, on Cloudflare (registrar, DNS, Pages, email forwarding). No tracker, no cookie banner, no third-party script except on `/buy`. | spec W4 |
| Version numbers | Last number for most releases; the middle number for a new feature area or a UI redesign; **1.0.0 is the first version sold to the public**. Until then 0.x. Written in `docs/development-loop.md` (the HANDOFF entry step). | Part 11 |

### Before the first sale (the spec's phase 1)

Mostly the owner's steps, with Claude writing text and pages:

1. Domain hygiene and email (`support@newtpad.com` forwarding, SPF, DMARC, null-mail records on the
   three other domains).
2. Draft the Newtpad License, Terms of Sale, Refund Policy and Privacy Policy. The owner approves each.
3. **One small product batch:** replace `LICENSE.txt` with the Newtpad License, and change the
   Settings ▸ About "License terms" row, which still says "Sustainable Use License 1.0"
   (`settings_sheet.odin:392`). This is the only product change phase 1 needs.
4. Build `site/` and connect Cloudflare Pages. The app's Buy button already opens
   `https://newtpad.com/buy` (`LICENSE_BUY_URL`), so that page must exist before the first sale.
5. Paddle sandbox, then live and its domain review; the order list and the key email template.
6. The first sale, released as **1.0.0** under the version rule.

### After the first sales (the spec's phase 2 and 3)

- Azure Artifact Signing, wired into `Invoke-CodeSign` in `release.ps1`; change the site's unsigned
  note.
- `release.ps1` writes the version, size and SHA-256 into `/download` and greps `site/` for "one-time".
- The app's Renew button opens `/renew` (Q2; it opens `/buy` today).
- A changelog page; a local order helper if orders pass about 5 a day.
- The Microsoft Store: a D-U-N-S number and a Store **Company** account (a seller must not use an
  Individual account), then a Store build. MSIX breaks the self-updater, the built-in installer, the
  PATH and Open with writes, and can delete `%APPDATA%\Newtpad` on uninstall, so it needs a Store
  build variant (research §1).
- The trademark filing; a lawyer's review of the legal pages, when sales pay for them.

### Still open

- **The spec's open questions Q2–Q10** (§10 of the spec): the Renew URL, whether a self-built copy needs
  a license, the state law, the seller name, paid plugins, volume licenses, the `.dev` domain, the ™
  mark, and Paddle's fee on a refund (Q10: plan for the worst case, the full fee lost).
- **"V1" against "1.0.0".** Part 11 says 1.0.0 is the first public sale. The spec (2026-12-14) says the
  $25 early price runs "until version 1.0" and that phase 2 is "after the first sales, before V1". Both
  cannot be true. Ask Wyatt which one "V1" means before the `EARLY` code and the `/buy` text are set.
- **A Defender false-positive submission** is still Wyatt's to file (his account):
  <https://www.microsoft.com/en-us/wdsi/filesubmission>, as "Software developer". Evidence from
  2026-07-31: a GitHub download of v0.33.0 was blocked as `Trojan:Win32/Wacatac.B!ml`, 1 of about 40
  engines on VirusTotal and the only ML engine that flagged it, which is the shape of a false positive
  on an unsigned, new, low-prevalence exe. Signing is the other half of the fix.

### V2

- **Plugins** — narrow C-ABI (formatters + viewers), worker threads, timeouts, never generic scripting.
  Parked until the beta has feedback; see §4 for what a plugin *is*. Mermaid and math (§1) are the
  motivating example.
- **Accessibility** (UIA), per §2.
- **Full multi-cursor.**

---

## 4. Never decided either way

| Feature | Why it matters here | Cost |
|---|---|---|
| **Global hotkey / always-on-top quick capture** | *"a whole product category"*; the "second window" is a scratchpad | Medium |
| **Macros / record-replay** | repetitive text work over logs is the wedge; overlaps regex find/replace | Medium |
| **Print / print preview** | requested; arguably outside "fast viewer" | Medium |
| **"Treat single newlines as breaks"** in the preview (GitHub-comment style) | from the v0.37.0 live pass: a soft line break renders as a space (CommonMark), so address blocks need two trailing spaces. A setting, not a parser change, if it keeps costing him | Small |

### What a plugin IS — PARKED until after the free public beta (Wyatt, 2026-08-04)

Plugins are staying; what they are is not settled. Wyatt: *"i still want plugins, i think being able to
customize everything should be a feature, i don't want to limit people, i also think this leads to a
healthier community."* Re-open this when the beta has feedback, and read the whole of it then.

- **Closed source does not block a plugin community** (Obsidian, Sublime Text, IDA Pro).
- **The real conflict is with the locked decision.** CLAUDE.md locks plugins as a narrow C-ABI, never
  generic scripting. "Customize everything" reads as a scripting runtime, so the broad reading is an
  amendment to a locked decision and must be recorded as one.
- **The ABI has lost its motivating examples:** the formatters shipped first-party, the archive tree is
  cut (§6), and Mermaid (§1) needs more than "a viewer returns text or a bitmap". Choose a use case
  before the interface.
- **Costs specific to Newtpad:** native DLLs end the single-exe story; loading native code from a user
  folder is worse for AV heuristics; every plugin crash arrives as a Newtpad crash report.
- **The cheap middle:** extend the declarative files (`theme.theme`, `keys.txt`, `rules.txt`, and since
  §6dq the `.lang` definitions) — much of "customize everything" with no code-execution boundary. It
  does limit people, so it is a trade.

### Complex-script shaping — asked for 2026-08-02, then "spec this tomorrow, skip it for now"

SPEC-FIRST, not scheduled. **What works** (`emojitest`): Latin, Greek, Cyrillic, CJK (two cells,
combining marks zero) and monochrome emoji, with the caret, selection and hit-test on the same cell
widths as the draw. **What cannot work on the cell grid** (a LOCKED decision): Arabic contextual forms
and RTL, Hebrew RTL, Indic reordering, bidi selections. **The preview is the cheap half**: it has a real
proportional shaper, and `shape.odin`'s header names `IDWriteTextAnalyzer` as the missing piece.
**Color emoji stay ruled out** (Wyatt, 2026-08-02: *"don't put color emoji only the basic ones
supported"*).

### Also never decided

- **Directories opening as a tab** that lists the contents, instead of a reveal in Explorer.

---

## 5. Feature-shaped engine work

Not user-facing features and not bugs: each changes what the product can do. HANDOFF §5 is the debt
register; this list is the part of it that changes behavior.

- **A text file on a network share opens as a reveal in Explorer, not as a tab** (§6ey, owed). Since
  v0.137.0 a network link is decorated by its shape and opens after a question or from the safe list;
  reading it into a tab would read on the UI thread, so it needs a worker.
- **A real scissor rect.** The renderer has none; clipping is a cover strip painted after the content.
- **Precompiled `.cso` shaders**, to drop the `d3dcompiler_47.dll` dependency (`platform/quads.odin:6-8`
  says before V1).
- **Move the editor, the preview and the pipelines onto `src/renderer`** — batch 10 of the Hearth plan.
  The chrome already draws through `Draw_List` + `flush` (§6ef).
- **`pt_insert` never coalesces adjacent appends**, so a multi-row edit fragments the tree *(not
  re-verified 2026-12-18)*.
- **Soft wrap is not in the Markdown admit budget**, so a wrapped block at the pane bottom can overhang
  *(not re-verified 2026-12-18)*.
- **The grid wastes its last row** — it stays on the fully visible row count *(not re-verified
  2026-12-18)*.
- **About 274 unchecked `make` calls on `context.temp_allocator`** (count from 2026-07). A real process
  OOM becomes a bounds trap almost anywhere; one of these shipped the v0.31.0 Split-resize crash.

---

## 6. Explicitly ruled out — do not resurface

Recorded so an audit does not raise them again. From HANDOFF §6aa unless noted.

### Cut 2026-08-04 by Wyatt, after the market research

The wedge is the **"second window"**: the sysadmin or support engineer who has an IDE open and needs
somewhere else for logs, CSVs and configs. The test: *would they use Newtpad for this, or Alt-Tab to the
IDE that is already open?*

- **Container / archive tree viewer** (JAR/ZIP/tar/.docx). It would be Newtpad's first side panel,
  against principle 2, and browsing archives is File Pilot's job.
- **Embedding Monaspace Neon + Argon.** Needs hand-written `IDWriteFontFileLoader`/`Stream` vtables and
  would end THIRD-PARTY-NOTICES' "bundles and redistributes no third-party components", which is the
  best press hook. The curated installed-font list satisfies principle 4.
- **Code folding, file compare/diff, spellcheck.** Diff is its own product category; folding is an IDE
  affordance; spellcheck serves a prose writer, not this buyer.
- **Theme contrast warnings.** A theme-authoring aid for about one author. (Follow Windows and high
  contrast were not cut; both shipped in Hearth, §6ef and §6eo/§6ep.)
- **Explorer preview handler (`IPreviewHandler`) + thumbnail handler.** Asked for 2026-08-02, deferred
  the same day, promoted to ruled out 2026-08-04. It must be a DLL hosted in `prevhost.exe` with a
  per-extension registration, so it is a second shipped artifact; it draws in a window we do not own;
  it is read-only by contract; and it must never lock the file. The built-in installer (§6ez) now
  exists, which removes part of the original blocker ("no install required"), but the second artifact
  and the single-exe principle remain. **A reopening needs that trade made explicitly.**

### Other rulings

- **No AI features in the product.** The live driver and its MCP server stay test-only (P12,
  2026-12-13).
- **No WebView2** if it can be avoided (P04), so no browser engine for the HTML reader, math or Mermaid.
  The HTML reader is "a reader, not a browser" (§6ev).
- **Beta expiry, DRM, online license checks.** Honor system: the key is checked offline, and nothing
  is ever locked (§6fc).
- **The word "one-time" in any pricing text** (P03).
- **LSP, project trees, terminal** — CLAUDE.md scope: Notepad-first, not an IDE.
- **Glyph-atlas eviction** — refuted by measurement (at 4096² the atlas holds 61,425 glyphs at 16 px).
  Do not add it again without a measurement that contradicts that.
- **Arenas on VirtualAlloc with grouped lifetimes** — build an arena only when a measurement asks, and
  amend the CLAUDE.md row when you do.
- **Command codegen from a data file** — the enumerated `[Command_Id]Command` table satisfies "declare
  once" without a build step (CLAUDE.md, 2026-07-18). Add codegen only if non-Odin authoring is needed.
- **Mermaid in the core exe** — deferred on cost and kept as a V2 plugin, deliberately not filed as
  "ruled out" (§1).
