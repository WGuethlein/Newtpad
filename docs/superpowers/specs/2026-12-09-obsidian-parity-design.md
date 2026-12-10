# SPEC 2: Markdown preview, Obsidian parity (structure first)

Citations are main v0.96.0 unless marked. Reference artefacts live in `%TEMP%\newtpad-audit\obsidian\`:
- `cdp.mjs`
- `ref-structure.json`
- `ref-structure.png` and `ref-structure-2.png`
- `newtpad-structure.png` and `newtpad-structure-2.png`
- fixture `vault\structure.md`

The isolated Obsidian instance is verified working (1.12.7; CDP on port 9333).

## 2.0 What "exact same in every situation" means here

**Order of parity:**
1. **Structure:** block model, containers and nesting, break behaviour, lazy continuation, tight vs loose.
2. **Geometry:** indents, gaps, heights, wrap width, line count per block.
3. **Typography and colour.**

**"Exact" is defined as the comparison suite in §2.3 passing against reference dumps from real Obsidian**, with tolerances per class:
- **A:** pixel-level parity is expected.
- **B:** look identical; behaviour differs by design because there is no vault.
- **C:** out of scope; Newtpad shows a defined substitute.

Every known difference is either an open inventory row or an owner-approved B/C entry in a ledger. Nothing is "approximately fine".

**Key architectural fact behind most structural rows:**
- Newtpad's preview is a **flat list of per-source-line blocks** (`Md_Kind`, `markdown.odin:2705`, classified per line in `md_classify`, `:2784`), with `level` as a number. Containers such as blockquote, list and callout do not exist as structure. Quote bars are drawn per block, and a list inside a quote is never parsed.
- Obsidian is a container tree (`blockquote > p, ul > li`; see `ref-structure.json`).
- The core change (batch 2) is a **container path per block**, not a DOM: `Md_Class` gains `path: [MD_MAX_NEST]Md_Container` (`{kind: Quote|Bullet|Ordered|Task|Callout, marker_col, callout_type}`) and `depth`.
  - The path is computed by the line classifier from the line's prefix plus lazy-continuation rules.
  - Decorations that belong to a container (one continuous quote bar, indent guides, the callout box) are drawn per block over `[slot_top - gap, slot_top + h]` whenever the previous block shares that container prefix.
  - This keeps the viewport-first walk (`md_walk`, `:4639`) and one-layout-per-widget, with no whole-document tree.

## 2.1 Inventory

**Notation:**
- "Obs" values are read from `ref-structure.json`: dark theme, 16px, sizer 604–700px wide, dpr 1. Unmarked CSS values come from `app.css` via 02 §B6.
- Newtpad status values: **ok**, **approx**, **raw** (source shown), **wrong**.
- Size: S, M, L.

### Seed rows from the coordinator's captures (verified against the code)

| # | Construct | Structure: Obsidian | Structure: Newtpad now | Style deltas | Class | Size |
|---|---|---|---|---|---|---|
| 1 | Soft line break | `p` containing `<br>` (non-strict breaks are the default) | **wrong:** joined with a space in `md_join_run` (`:3475`; only hard breaks become newlines, `:3498`) | — | A | S |
| 2 | Consecutive `>` lines | one `blockquote > p` (lines joined by `<br>`); `>` + empty line separates paragraphs; one continuous 2px bar; p at +26px (2px + 24px padding) | **wrong:** one `.Quote` block per line with gaps in the bar; an empty `>` is an empty barred row | Obs text = normal colour; Newtpad `Md_Quote` (`:3777`) | A | M (container path) |
| 3 | List inside a quote | `blockquote > ul > li`, margin-top 16 | **raw** `- list in quote` | — | A | M |
| 4 | Nested lists | `ul > li > ul`; li content +25.9px at level 1, +36px per level (2.25em); vertical indent guides; grey markers (`--list-marker-color: text-faint`) | approx geometry; **no guides**; accent bullets | marker colour | A | M |
| 5 | Done task | `li.is-checked`: colour text-muted (179) **and line-through** (`--checklist-done-decoration`) | dim only (`md_task_prose_style`, `:2510`) | strike missing | A | S |
| 6 | Column | readable line width: max 700px, centred | `Md_Column.Full` default; Centre = 700 at S=16 (`:2002`) | — | A (config) | — (harness runs both) |
| 7 | Headings | `h1` colour inherit (text), weights h1 700 / h2–h6 600, h2 margin-top 40 bottom 16 | colour `Md_Heading` (`:3767`); weight 700 at every level (`:3960`); gap after a paragraph larger than 40 | colour, weight, gap | A | S–M (needs a semibold face) |
| 8 | External link | `a.external-link`: underline + external-link icon (::after) | plain coloured link | underline, icon | A | S |
| 9 | Inline title | `div.inline-title` (filename) | none | — | **excluded** (decision P9) | — |
| 10 | Callout `> [!note] T` | `div.callout` (radius, tint, padding 12 12 12 24), `.callout-title` (icon 18px + title, colour blue `rgb(2,122,255)`), `.callout-content > p` | **raw**: quote rows with literal `[!note]`. No callout code exists (0 hits for "callout" in `markdown.odin`); §6de never claimed it. | — | A | M |
| 11 | Fence `python` | `pre.language-python > code` with Prism tokens (keyword, function, punctuation, string-interpolation, comment) | mono, one colour (no Python lexer) | see §2.2 | A (via SPEC 1) | M |
| 12 | Table | `table` shrink-to-fit (110px wide), proportional font, `th` bold, rows 29.8px, margin 16 | full width, mono (§9.3 "always mono", `:1512`), regular header | font, weight, width, padding | A | M (decision P5) |
| 13 | `==hl==` | `mark`, `--text-highlight-bg` | raw | — | A | S |
| 14 | `#tag` | `a.tag` pill (radius 2em, padding-x 0.65em, bg accent 0.1) | raw | — | A look / B click | S |
| 15 | `[[wikilink]]` | `a.internal-link.is-unresolved`: brackets hidden, accent, opacity 0.7 | raw | — | B | M |
| 16 | `hr` | 2px, margin 32/32 | 2px; margins differ | gap | A | S |

### Remaining constructs

| Construct | Obsidian structure and style | Newtpad now | Class | Size |
|---|---|---|---|---|
| ATX headings, closing `##` | h-level; closing hashes stripped | approx; `## T ##` keeps hashes | A | S |
| h6 | 1em/600, **not** uppercase | CAPS (§9.3) and uppercases URLs (MD-05, `:3955`) | A | S (drop CAPS: P6) |
| Setext headings | h1/h2 | ok | A | — |
| Paragraph spacing | `p` margin 16/16, collapsed | approx; verify against the dump | A | S |
| Lazy continuation in quote or list | continues the container | ok for list/quote, flat | A | (container path) |
| Tight vs loose lists | loose: `li > p` with margins | not modelled | A | M |
| Code block inside a list | `li > pre` indented to content | breaks the list | A | M |
| Heading adjacent to a list | normal margins | approx | A | S |
| Nested quotes `> >` | nested `blockquote`, bars at each level | per-line bars | A | (row 2) |
| Ordered list | `ol` decimal, marker text-faint; marker right-aligned before content | `1.` with no gap (png) | A | S |
| Bullets | `.list-bullet` 0.3em dot at content −12.8px | approx; accent colour | A | S |
| Emphasis and strong | `em` / `strong` (weight +200) | approx (MD-10 flanking) | A | S |
| Strikethrough | `del` | approx (unclosed strikes the rest of the line) | A | S |
| Inline code | `code`, 0.875em mono, padding, radius | approx; cyan `Md_Code` | A | S |
| Links (inline / reference / autolink / bare URL) | `a.external-link`; Obsidian linkifies bare URLs | approx / raw / `<>` shown / raw (MD-08) | A | M |
| Images `![](x)` local | `img`, scaled to width | wrong (MD-14) | C (P4) | — |
| Remote images | `img` | wrong | C | — |
| Embeds `![[x]]` | `.internal-embed`, 2px accent border, transclusion | raw | B | M |
| Wikilink `[[x\|alias]]`, `[[x#h]]` | link text `alias` / `x > h` | raw | B | M |
| Footnotes | `sup` ref + `section.footnotes` with divider | raw | A | M |
| `%%comment%%`, `<!-- -->` | hidden | visible (MD-13) | A | S |
| Front matter | `.metadata-container` properties panel (zero-size in the fixture: properties hidden when empty) | card (`:2399`) | B (P7) | M |
| Math `$…$`, `$$…$$` | MathJax | raw | C | — |
| Mermaid | diagram | mono block | C | — |
| Inline HTML / HTML blocks | sanitised, rendered | raw | A for a whitelist, C for the rest (P8) | M |
| Tables: alignment, escaped pipe, false positives | alignment honoured; GFM needs a delimiter row | approx; MD-15; MD-07 (`:684`) | A | S |
| Fenced code: matching close, `~~~` | CommonMark | MD-06 (`:2784`, `:2951`) | A | S |
| Indented code (4 spaces) | `pre` | wrong (rendered as a paragraph) | A | S |
| Line width / wrap | the 700px column, or the pane | ok via column states | A | — |
| Heading and list fold arrows, copy-code button | hover chrome | none | excluded (P9) | — |
| Task checkbox click | toggles the source | not clickable | B (P3) | S |

### Owner decision table (B and C behaviours)

| # | Item | Recommended answer |
|---|---|---|
| P1 | Wikilinks `[[x]]` / `\|alias` / `#h` | Render as `a.internal-link` (accent colour, no brackets, alias text, `x > h`). **Resolved** if `x.md` exists beside the file (case-insensitive); otherwise unresolved style (opacity 0.7). Ctrl+click opens the sibling in a tab, or notes "No note named x beside this file". |
| P2 | Embeds `![[x]]` | Box with a 2px accent left border, padding 24, showing the target name. Ctrl+click opens it. **No transclusion** (B). An image target follows P4. |
| P3 | Task checkbox click | Toggles `[ ]`/`[x]` in the buffer as one undo step (Obsidian does). Otherwise it is read-only. |
| P4 | Images (local and remote) | **C:** a placeholder box with the alt text, the filename and an image glyph, sized to one line. No decoder now. WIC is the later path for local images; remote never (no network). |
| P5 | Table font | Proportional with a bold header (matches Obsidian). This overrides §9.3 "always mono". |
| P6 | h6 CAPS | Drop it (Obsidian has none). This also kills MD-05. |
| P7 | Front matter | Obsidian-style properties rows (key muted, value), no type icons. |
| P8 | Inline HTML | A for `b i em strong code br kbd sub sup mark u s del`; everything else is C (shown as muted source). HTML comments are hidden. |
| P9 | Inline title, fold arrows, copy button | Excluded from parity. The harness turns the inline title off. |
| P10 | Math / mermaid | **C:** inline math as a mono chip; `$$`/mermaid as a code block labelled `math`/`mermaid`. |
| P11 | Colours | Structure, geometry and typography are class A under **any** theme. Colours are class A **under the Obsidian fixture themes** (§2.3). Ship those as optional `Obsidian Dark/Light.theme` data. Keep Newtpad Dark as the default. |

## 2.2 Code-block highlighting

Read from the extracted `app.css` (02 scratch). The Obsidian palette is dark / light.

| Prism classes | Obsidian var → colour | Newtpad today | Plan |
|---|---|---|---|
| comment, prolog, doctype, cdata | `--code-comment` = text-faint `#666666` / `#ababab` | Comment → `Syn_Comment` | same |
| keyword | `--code-keyword` pink `#fa99cd` / `#d53984` | Keyword → `Syn_Keyword` | same |
| string, char, attr-name, selector, inserted | `--code-string` green `#44cf6e` / `#08b94e` | String; **attr-name is `Xml_Attr`** | preview remap: `Xml_Attr` → string role |
| boolean, number | `--code-value` purple `#a882ff` / `#7852ee` | Number; booleans are Keyword | remap `true/false/null` per language |
| function, builtin, class-name, attr-value, atrule, property-access | `--code-function` yellow `#e0de71` / `#e0ac00` | **none**; Type for class names; String for attr values | add `Token_Kind.Function` + **`Syn_Function`**; `lex_c` and `lang` `functions` (identifier followed by `(`); remap Type and XML attr-value |
| operator | `--code-operator` red `#fb464c` / `#e93147` | Punct | add `Token_Kind.Operator` + **`Syn_Operator`**; `lex_c` splits its per-byte Punct by byte set |
| punctuation | `--code-punctuation` = text-muted | Punct | same |
| property, variable, parameter, url, entity, (CSS string) | `--code-property` cyan `#53dfdd` / `#00bfbc` | Json_Key | remap |
| tag, constant, symbol, deleted | `--code-tag` red | Xml_Tag | same |
| regex, important | `--code-important` orange `#e9973f` / `#ec7500` | none (JS regex is String) | add **`Syn_Important`** |
| normal text | `--code-normal` | — | — |

**Where Newtpad tokenises differently** (visible differences, with the cost of closing each):
- Function names: S per lexer.
- Python f-string interpolation (Prism `interpolation` punctuation inside a string): M, via a format-2 nested-region feature; leave it.
- Template literals `${}`: M, leave.
- JSON `true/null`: S.
- HTML attribute values in yellow: S (remap).
- CSS selectors, property names and values: M.
- Markdown-in-markdown: leave.

**Preview palette.** Code tokens resolve through a **preview remap table** `(File_Type, Token_Kind) → Prism class → Color_Role`, in `markdown.odin` beside `md_fence_lexer`. Theme roles are used for everything, so a custom theme still recolours the preview (§6de's "respecting the theme"). Colour-exact parity is defined under the fixture Obsidian themes, whose `syn_*` values are the hues above.

**Languages with no lexer:** Prism colours many languages Newtpad cannot. Coverage grows through SPEC 1's DATA definitions and `fence` keys. An unknown fence stays mono and plain, which is what Obsidian does for an unknown language too.

## 2.3 Method: Obsidian versus Newtpad, box tree against box tree

**Reference side: `tools/obsidian-ref/`**
- `refresh.mjs` is built on `cdp.mjs`: Node 24, no dependencies.
- **Instance:** the isolated instance on `--remote-debugging-port=9333`, `--user-data-dir=%TEMP%\newtpad-obsidian-ref\userdata`.
  - `obsidian.json` is pre-seeded with the scratch vault. Its `.obsidian\` holds `app.json` with `showInlineTitle:false`, `strictLineBreaks:false`, and `readableLineLength` per config, plus an empty `appearance.json` (the default theme). The vault holds the fixture corpus copied in.
  - `refresh.mjs` launches the instance **only if** `DevToolsActivePort` is absent, using the first-launch flags. After that, **the window belongs to the owner**.
  - **Hard rule:** the tool never sends `Browser.setWindowBounds`, `Page.bringToFront`, `Target.activateTarget` or `window.focus`, and makes no Win32 window call. A self-check fails the tool if any of those strings appear in `tools/obsidian-ref/*.mjs`.
- **Version pinning:**
  - Every dump records `document.title`/`process.versions` (1.12.7 today) and the platform fonts.
  - The spike's own log shows the isolated instance **auto-downloaded 1.15.1** into its scratch `userdata`. The owner's roaming profile also holds `obsidian-1.15.1.asar`, so the next launch of either runs 1.15.1.
  - `refresh` therefore fails when the version differs from `test/preview-parity/ref/VERSION` unless `--accept-version` is passed, which rewrites every reference in one commit.
  - Also verify in the spike: whether an `updateDisabled`-style key in `obsidian.json` stops the download. Otherwise delete `userdata\obsidian-*.asar` before launch.
- **Per capture:**
  1. **Viewport through CDP only.** `Emulation.setDeviceMetricsOverride({width: 1280, height: 6000, deviceScaleFactor: 1, mobile: false})`. The tall height makes Obsidian's virtualised reading view render every section.
  2. Collapse the test instance's sidebars (`app.workspace.leftSplit.collapse()`, `rightSplit.collapse()`). This changes the test vault's UI, never the window.
  3. Set the theme. Verify `app.changeTheme('obsidian'|'moonstone')` or `app.vault.setConfig('theme', …)`.
  4. Set readable width with `app.vault.setConfig('readableLineLength', b)`.
  5. Open the fixture: `getLeaf(false).openFile(f, {state: {mode: 'preview'}})`.
  6. Await `document.fonts.ready`, every `code.language-*` reaching `is-loaded`, two `requestAnimationFrame`s, and, if exposed, every `previewMode.renderer.sections` entry being rendered (verify the property names).
  7. **Assert before dumping:** `innerWidth`, `innerHeight` and `devicePixelRatio` equal the override; the sizer width is 700 (R700) or the recorded full width (FULL).
  8. Dump, then `Page.captureScreenshot` clipped to the sizer (written to scratch only).
  9. `Emulation.clearDeviceMetricsOverride`.
- **Dump improvements over `cdp.mjs`:**
  - text nodes as `#text` children with **per-line-box rects** via `Range.getClientRects()` and their text
  - computed styles at every depth for block and inline nodes; keys add `text-decoration-line`, `border-radius`, `opacity`, `list-style-type`, `padding-right`, `width`
  - the resolved platform font per run (`CSS.getPlatformFontsForNode`, because `font-family` shows `"??"` for the interface fonts in the current dump)
  - `line: [start, end]` per top-level `el-*` from the renderer's sections
  - nodes with `display:none` or zero size dropped
- **Output:** `test/preview-parity/ref/<config>/<fixture>.json`, in exactly `ref-structure.json`'s shape (`version, theme, mode, viewport, dpr, sizerRect, sizerCss, tree{tag, cls, rect[x,y,w,h], text?, css{}, kids[]}`) plus `line` and `font`. Minified, one node per line.
- **Configs:** `dark-r700`, `dark-full` (the owner's own setting is `readableLineLength:false`, §6de), `light-r700`. Light is for colour only.

**Newtpad side: the `preview` driver command** (on `feat/live-driver-mouse`'s protocol; today `DRIVE_NOT_EXPOSED` lists preview text, branch `drive.odin:1037-1041`).
- **Request:** `{"cmd":"preview","measure_px":700}`.
  - `measure_px` is test-only and sets Centre with that measure, so FULL can match the reference sizer width.
- **Reply:** the **same shape and field names** as the reference.
  - `sizerRect = [cx, first block top, column width, total]`
  - `sizerCss` from `Md_Metrics`
  - `tree` with `tag/cls` drawn from the Obsidian vocabulary: `p`, `h1..6`, `ul/ol/li` (+`task-list-item`, `is-checked`), `blockquote`, `div.callout`, `pre > code.language-x > span.token.<prism class>`, `table/tr/th/td`, `hr`, `div.metadata-container`, inline `strong em code a.external-link a.internal-link a.tag mark del br #text`
  - `css` values from the run's face, px, weight and role colour (rgb)
  - `src: [byte_start, byte_end]` and `line`
- **Producer rule:** the geometry comes from **the real pass**. `md_pass` (`markdown.odin:4915`) gains an optional `dump: ^[dynamic]Md_Dump_Block` that rides the walk exactly as `sel_at` already does:

```odin
Md_Dump_Run   :: struct { style: Md_Styles, role: Color_Role, prism: u8, text: string, boxes: []Md_Span_Box }
Md_Dump_Block :: struct { kind: Md_Kind, cls: Md_Class, start, end: int, x, y, w, h, marker_x: f32, face: string, px, weight, line_h: f32, runs: []Md_Dump_Run }
md_dump_tree  :: proc(blocks: []Md_Dump_Block, b: ^strings.Builder)   // pure: groups by cls.path into containers; container rect = union of children
```

  - Block rect is `md_block_origin(lay, cx)` (`:6170`), the slot y, `wrap_w` and `h`.
  - Runs come from `lay.spans`, `lay.store` and `lay.boxes` (`md_span_boxes`).
  - `md_dump_tree` lives in `markdown.odin`, not in the driver, and is unit-tested.
  - The driver runs at `--size 1280x6000`, hidden, at 96 dpi, with S = 16px and a fixture Obsidian theme in `NEWTPAD_SESSION_DIR`. It **errors** unless the pass reached `pt.length` (the fixture must fit).

**Comparer: `tools/preview-parity/compare.py`** (Python, like the driver client).
1. **Normalise both sides:**
   - Unwrap `div.el-*`.
   - Drop the ignore list: `mod-header`, `inline-title`, `*collapse-indicator*`, `copy-code-button`, `markdown-preview-pusher`, `mod-footer`, empty `metadata-container`.
   - Merge adjacent same-style text runs.
   - Make coordinates relative: x from the sizer's left; y as gaps.
2. **Structure:**
   - Linearise block nodes to a pre-order sequence of keys `(tag, class subset, container path)`.
   - Align with LCS (Myers), anchored by source `line`.
   - Report inserts, deletes and substitutions, for example: `L13-16: obs blockquote>p(2 line boxes)+ul>li | npad quote,quote,quote(empty),quote`.
   - Also compare the **line-box count** and the **first character of each line box** per block. That catches wrap-width and soft-break differences.
3. **Geometry, for matched pairs:**
   - `x` (indent) ±1px
   - width ±1px
   - **gap to the previous matched block** ±1px (gaps, not absolute y, so one miss does not cascade)
   - height ±1px per line box
   - inline runs: x and width ±(1px + 0.5%). Both sides rasterise through DirectWrite, so advances should agree closely.
   - markers, checkboxes and bars ±1px
4. **Style:**
   - font family (resolved) exact
   - size ±0.1px
   - weight exact
   - line-height ±0.5px
   - colour exact under the fixture theme (ΔE2000 ≤ 1.5 for alpha blends)
   - background, border-left width and colour, decoration, radius ±1px

**Report** (per fixture and config), as `.txt` plus `.json` in scratch:
1. STRUCTURE mismatches.
2. GEOMETRY, worst first.
3. STYLE.
4. A side-by-side PNG (reference crop | Newtpad `shot` crop), scratch only.

**Regression suite (`tools/preview-parity/run.py`, wired into `tools/sweep.ps1`):**
- It runs Newtpad against the **committed** reference JSON. No Obsidian is needed.
- `test/preview-parity/known-diffs.json` is a ledger of `{fixture, config, path, field, inventory_row, decision}`.
- The run fails on any difference outside the ledger **and** on any ledger entry that no longer reproduces ("fixed — remove it").
- Refresh is `node tools/obsidian-ref/refresh.mjs --all [--config c]`.

**Fixture corpus: `test/preview-parity/fixtures/`.** About 45 files of ≤ 2 KB each, one construct per file plus combinations:
- `structure.md` (the seed)
- breaks-soft-hard
- para-spacing
- headings-all
- heading-after-list
- setext
- lists-tight
- lists-loose
- lists-nested-5
- ordered-styles
- tasks
- list-code-block
- list-quote
- quote-multiline
- quote-nested
- quote-list
- quote-lazy
- callout-each-type (13)
- callout-foldable
- callout-nested
- callout-in-list
- fence-each-language (one per lexer and definition)
- fence-tilde-nested
- indented-code
- table-align
- table-escapes
- table-false-positive
- hr-variants
- inline-mix
- links-all
- wikilinks
- embeds
- tags
- highlight
- footnotes
- comments
- front-matter
- math
- mermaid
- html-inline
- html-block
- images
- long-wrap (wrap width)
- non-ascii

**Size budget:** about 45 fixtures × 3 configs × ~20 KB ≈ 2.7 MB of JSON. Cap at **3 MB**; commit **no PNGs**.

**Remaining feasibility checks** (a few hours, run before T1; the launch, vault and CDP basics are verified):
- the light-theme switch API
- the renderer-sections API for `line`
- `getPlatformFontsForNode` under the override
- suppressing updates
- that the 6000px override renders every section

## 2.4 Defects to fix first

MD-01/02/03 were fixed in §6df. Still open:

| ID | Problem | Fix |
|---|---|---|
| **MD-04** | `md_block_pos_at` uses `cx + g.x` at `markdown.odin:5481` and in the fallback at `:5532` | `md_block_origin(blk.lay, cx)`, plus a round-trip sweep per block kind. Sabotage: revert. |
| MD-05 | h6 is uppercased before inline parsing | P6 |
| MD-06 | fence close does not match its opener | carry the opener's character and length in the walk and the cache key |
| MD-07 | two pipes make a table row | require a GFM delimiter row |
| MD-10 | inline delimiters | flanking rules plus closer lookahead |
| MD-08, MD-11, MD-12, MD-13, MD-14, MD-15 | — | as in the 10-markdown report |
| MD-09 | stale fence-language aliases (`js`/`ts` → C lexer at `:2192`, still present on the file-type branch) | closed by SPEC 1's `Type_Info.fences` |

## 2.5 Fonts

- **Obsidian body:** `--font-default` begins `ui-sans-serif, …, system-ui, "Segoe UI"` and resolves to Segoe UI on Windows; the dump will confirm through platform fonts.
- **Newtpad body:** already Segoe UI (§6de: "§9.3's serif overruled — C7's named exception").
- **The real conflict is therefore that ui-spec §9.3 still specifies a serif and "always mono" tables.** CLAUDE.md says the spec wins on what *should* exist.
  - **Recommendation:** amend ui-spec §9.3 to record the Segoe UI body, proportional tables (P5) and no h6 caps (P6).
- **Mono:** Obsidian `--font-monospace-default` is `ui-monospace, SFMono-Regular, "Cascadia Mono", …, "Consolas"`, which is Cascadia Mono when installed, otherwise Consolas. Newtpad's preview code uses `.Doc`, the editor's own face (`markdown.odin:3338`).
  - **Recommendation:** a preview code face that resolves like Obsidian (Cascadia Mono, then Consolas), independent of the editor font.
- **Headings** need weight 600, a Segoe UI Semibold face set.
- **Code size:** two `--code-size` declarations exist (1em and `--font-smaller`). Settle it from the dump; §6de chose 0.80 S.

## 2.6 Batches

1. **Harness and floor.**
   - T1 `refresh.mjs`, which absorbs the feasibility checks.
   - T2 `md_pass` dump plus `md_dump_tree` plus the `preview` driver command (on top of `feat/live-driver-mouse`).
   - T3 `compare.py` plus the ledger plus `run.py` plus the sweep hook.
   - T4 fixtures v1 and the first references.
   - T5 MD-04, MD-05, MD-06, MD-07, MD-10.
   - T6 typography and spacing: rows 1, 5, 7, 8, 16; ordered markers; bullet colour; headings 600; the h2 gap; code face.
   - Tests: every comparer rule has a sabotage (shift an indent by 2px, drop a block, swap a colour); `md_dump_tree` unit tests.
2. **Containers and Obsidian syntax.**
   - Container path (rows 2, 3, 4 with guides; tight and loose lists; code, quotes and lists nested).
   - Callouts (13 types, foldable, nested).
   - `==hl==`, tags (look), footnotes, comment hiding, tasks (P3), tables (P5).
3. **Code-token parity.**
   - `Syn_Function`, `Syn_Operator`, `Syn_Important` plus `Token_Kind` additions.
   - The `lex_c` function and operator split.
   - The preview remap table.
   - SPEC 1's definitions and fences.
   - Per-language fence fixtures.
4. **Class B and C.**
   - Wikilinks and embeds (P1, P2), properties (P7), the HTML whitelist (P8), placeholders for images, math and mermaid (P4, P10).
   - The optional Obsidian themes (P11).

Every batch ends with the ledger shrinking and a sabotage pass (development-loop §1–§4).

## 2.7 Risks and overlaps

**Risks:**
- The Obsidian version drifts (pinning above).
- Reading-view virtualisation.
- Chromium and DirectWrite advances differ slightly; tolerances may need one calibration round on `structure.md`.
- Container-path work touches the layout-cache key and `md_join_run`, so scroll-sync and selection modes must be re-run.
- The owner's Obsidian window must never be moved; enforced by the source guard.

**Overlaps:**
- **`feat/live-driver-mouse`:** the `preview` command and `DRIVE_NOT_EXPOSED`.
- **`feat/file-type`:** `md_fence_lexer` now reads `FILE_TYPES`.
- **`feat/filter-selection`:** none.
- **`feat/block-read-source`:** none.

### Critical Files for Implementation
- `E:\Code\Newtpad\.claude\worktrees\agent-ac270dfd606f74e85\src\program\filetype.odin`
- `E:\Code\Newtpad\.claude\worktrees\agent-ac270dfd606f74e85\src\program\highlight.odin`
- `E:\Code\Newtpad\src\program\lex_index.odin`
- `E:\Code\Newtpad\src\program\markdown.odin`
- `E:\Code\Newtpad\.claude\worktrees\agent-aaf6d681dcb68d0f2\src\program\drive.odin`
- `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\obsidian\cdp.mjs`
- `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\obsidian\ref-structure.json`

---

## Owner decisions (Wyatt, 2026-12-09)

- Parity is structural first (the owner's correction); the reference is a real, isolated Obsidian driven through CDP. The harness never moves, resizes, minimizes or activates the Obsidian window: the owner placed it (maximized, right monitor). Fix the viewport through CDP only.
- P11: Obsidian colours only with the new `Obsidian Dark` / `Obsidian Light` themes; other themes keep their own colours. Structure, geometry and typography match under every theme.
- P4 is changed: **local images are drawn** (Windows Imaging Component, no new library); remote images are a placeholder (no network use to draw a document).
- P10: math and Mermaid show as labelled source blocks for now. The owner wants real rendering to be possible later, perhaps as a premium feature; the product/commerce model is an open discussion (not decided here). Keep the block kinds and the fixture rows so a renderer can be added without changing the model.
- P1, P3, P5, P6, P7, P8, P9 stand as recommended (wikilinks resolve to a sibling note; a task checkbox click toggles the mark in the buffer; proportional tables with a bold header; no h6 caps; properties rows; the inline-HTML whitelist; no inline title).

## Owner decision 2026-12-10: properties

P7 stands: front matter renders as Obsidian's properties panel; the visible `---` lines of the
2026-07-29 request are withdrawn ("forget the hyphen thing, just make it look like Obsidian").
