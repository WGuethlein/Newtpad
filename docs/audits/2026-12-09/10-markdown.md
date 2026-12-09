# 10 — Markdown source view, Split, preview (audit 2026-12-09, v0.91.0 @ 47bd825)

## Verdict

Known bug #7, preview half, has a clean root cause: **a mouse drag in the preview has never worked,
and it is not a v0.91.0 regression.** It was broken in the commit that added the feature (9269d56,
v0.62.0). The read-only swallow zeroes `window.mouse_down`, which persists across frames, on the
same frame as the press that starts the selection. So the drag that should extend the selection on
frame 2 never sees the button held. Every test of this area runs one frame with `down = true`, so
they all stay green. The keyboard route (Ctrl+A, then Ctrl+C) does work, but past roughly 256
rendered blocks it puts a **silently truncated** copy on the clipboard. That second bug is new and
verified. There are two more reasons copying feels broken. A bare click followed by Ctrl+C shows
"the selection is too large for the clipboard". And the click-to-glyph mapping is shifted by the
block's indent in lists, quotes and code fences: the prior audit found this in August, it is
registered and it is still unfixed. Outside copy, the preview's markdown support is a single-pass
approximation. It is fine for plain prose, headings, lists, quotes, tables and fences. None of the
Obsidian-specific syntax is rendered (callouts, wikilinks, embeds, `==hl==`, `%%comments%%`,
footnotes, math, mermaid). The block parser has a few wrong-output cases worth fixing; they are
listed below. Every headless mode in this slice was green: mdtest, mdviewtest, splittest,
mdjointest, mdfencetest, mdperftest, mdtabletest, mdhittest, mdseltest, mdzebratest and
pressroutetest. That proves only that none of them watches these paths.

## Known bug #7 (preview half): root cause

There are four layers. A user hits them in this order.

**1. The drag dies one frame after the press (MD-01, HIGH, VERIFIED, NEW).**
- `main.odin:1159-1169`. On the press frame `press_route` returns `.Sel_Start`. The loop sets
  `md_sel_a = md_sel_b = pos` and `md_sel_drag = true`.
- `main.odin:1176-1180`. Then the swallow runs `if ro && (pressed || down) { ...; window.mouse_down = false }`.
- `mouse_down` is persistent platform state. Only `WM_LBUTTONDOWN` sets it (`window.odin:1004`), and
  only `WM_LBUTTONUP` clears it (`window.odin:1017`). Also, `WM_MOUSEMOVE` updates `mouse_x/y` only
  while `mouse_down` is true (`window.odin:1008-1014`).
- On frame 2, `mouse_down` is therefore false. `press_route` needs `sel_drag && down` to return
  `.Sel_Extend` (`main.odin:1998`), so it returns `.None`. Line 1175 then clears `md_sel_drag`. The
  pointer coordinates have stopped updating as well.
- Result: every mouse gesture in the preview, in both full Preview and the Split preview pane,
  leaves a zero-width selection.
- `Drag_Latches` (`main.odin:1893`) exists so that ongoing drags are not swallowed. It lists the
  scrollbars, the divider, column resize and menu scroll, but **not `doc.md_sel_drag`**. That is the
  same failure shape as the §6bu/hscroll and col_resize incidents written in `ro_surface_swallows`'
  own comment.
- The comment at `main.odin:1135-1139` says "a drag has to be started and extended here or it dies
  the frame after the press". The intent was right, but the code does not deliver it, because the
  extension is read on a later frame, after the swallow has run.
- **Why tests are green.** `pressroutetest` drives `press_route` as a pure function, one frame at a
  time, with `down` supplied by the test. Its `Sel_Extend` row passes `down = true`, which the real
  loop never supplies after frame 1. §6de states "press_route ... PASSES ... the inert preview is
  **not** in the routing". That is true and beside the point: the bug is the feedback between
  frames.
- `NEWTPAD_PREVIEW_DIAG` would not have found it either. `diag_preview_press` logs only on
  `window.mouse_pressed` frames (`main.odin:1148`), and every gate passes on the press frame.
- The earlier agent's two-frame model of the loop prints
  `frame1 action=Sel_Start ro=true ; frame2 (button still physically held) down=false action=None`.
- **Minimal fix:**
  - At `main.odin:1176-1180`, keep zeroing `mouse_pressed` and `mouse_middle_pressed`, but zero
    `mouse_down` only `if !doc.md_sel_drag`.
  - At `main.odin:1386`, add `&& !doc.md_sel_drag` to the editor's drag-select guard. Without it, a
    held button over the preview would start drag-selecting the editor through `doc_pos_at`, using
    preview-pane coordinates.
  - Not part of the minimal fix: with this change, a drag past the pane edge stops extending, because
    `md_preview_pos_at` refuses points outside the pane and there is no auto-scroll.
- **Failing test.** Move the swallow's decision into `Press_Route` (for example a `zero_down` field),
  so the loop applies it at one point. Then make `pressroutetest` run a 3-frame sequence (press, held,
  held) that feeds each frame's swallow back into the next frame's `down`. Assert frame 2 is
  `.Sel_Extend`. Today it is `.None`.

**2. The copy then reports a false error (MD-03, MEDIUM, VERIFIED, NEW).**
- After a bare click, `md_sel_on = true` with `a == b`.
- Ctrl+C reaches `.Copy` (`commands.odin:1604`). `md_preview_sel_text` → `md_sel_text` →
  `md_sel_range` refuses a zero-width selection (`markdown.odin:4560`) and returns `("", false)`.
- `commands.odin:1612` then shows **"Could not copy: the selection is too large for the clipboard"**.
  The comment there assumes the only failure is the `MD_COPY_MAX` refusal.
- §6de fixed the context menu's Copy for this state (`md_sel_ok`). Ctrl+C was left out.
- Fix: gate on `md_sel_ok(doc)`. Either fall through to the editor copy or no-op, and keep the error
  only for `MD_COPY_MAX`.
- Test: a key-route or command test with `md_sel_on` and `a == b` that asserts no `app_error`.

**3. Select All + Copy truncates past ~256 blocks (MD-02, HIGH, VERIFIED, NEW).** See the detail
below. This is the one copy route that works, and on a medium-length note it puts a silently
truncated copy on the clipboard.

**4. Even with a working drag, the wrong characters get selected in indented blocks (MD-04, HIGH,
VERIFIED, REGISTERED).** `md_block_pos_at` uses `cx + g.x` (`markdown.odin:5470`). The draw, the
highlight and the links all use `md_block_origin(lay, cx) = cx + lay.indent` (`:6159`, `:5358`,
`:6163`, `:6211`). This was reported in `docs/audits/2026-08-04/04-markdown-table.md:101` and
indexed in `docs/reported-bugs.md:75`, and is still unfixed 24 minor versions later.

**What the rebuild did not break.** The selection model (Md_Pos keyed on the glyph's span and
offset), the highlight draw, and Ctrl+A in full Preview are intact. The per-kind copy formatting
still runs (list bullets are kept; table cells are tab-separated, see MD-12). v0.91.0 added **no
callouts** (there is no `callout` anywhere in `markdown.odin`), so "selection across callouts" does
not apply. Across code blocks, tables and lists, selection and copy work except for MD-02, MD-04 and
MD-12.

**Ctrl+C routing.** There is no pane-focus concept.
- `key_route` (`commands.odin:972-1057`) resolves Ctrl+C to `.Copy` in the `.Editor` context.
- `.Copy` prefers the preview whenever `md_sel_on` is set (`commands.odin:1604`). Otherwise it
  copies the editor's selection, which in Split is markdown source.
- The copy produces RENDERED text (`md_sel_block_text`), not source.
- A press in the preview sets `doc.anchor = doc.cursor`, which drops the editor selection. Keyboard
  input still goes to the editor caret.

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| MD-01 | HIGH | VERIFIED | Preview drag-select dies on frame 2. The swallow zeroes persistent `mouse_down`, and `md_sel_drag` is not a latch. Root cause of bug #7 (preview). |
| MD-02 | HIGH | VERIFIED | `md_sel_text` never bumps `md_layout_pass`, so its walks overwrite layout slots they still hold. Preview copy silently drops content past ~256 blocks. |
| MD-03 | MEDIUM | VERIFIED | Ctrl+C after a bare click in the preview shows "selection is too large for the clipboard". |
| MD-04 | HIGH | VERIFIED, REGISTERED | Hit-test ignores `lay.indent`. A click in a list, quote or fence resolves 3 to 9 characters to the right. |
| MD-05 | MEDIUM | VERIFIED | h6 is uppercased before inline parsing, so link URLs and inline code inside an h6 are uppercased (Ctrl+click opens the wrong URL). |
| MD-06 | MEDIUM | VERIFIED | Any fence line closes any open fence: no char or length match, and an info string is allowed. A `~~~` or ```` ```` ```` fence that shows ``` breaks. |
| MD-07 | MEDIUM | VERIFIED, REGISTERED | Any line with two or more `\|` is a table row: prose, and inline code containing pipes (`` `a \| b \| c` ``). |
| MD-08 | LOW | VERIFIED, REGISTERED (part) | Link destination parsing: stops at the first `)` (registered); the `"title"` is kept as part of the URL (new). |
| MD-09 | LOW | VERIFIED | Fence-language aliases are stale or missing. `js`/`ts` use the C lexer although JS and TS lexers exist; `rust`, `golang`, `cmd`, `htm` and `python` get no colouring. |
| MD-10 | LOW | VERIFIED | Unclosed `` ` ``, `*` and `~~` style the rest of the line. `*` has no flanking test (`2 * 3 = 6 and 4 * 5` turns italic). Double-backtick spans are broken. |
| MD-11 | LOW | VERIFIED (code) | A preview selection is never adjusted or cleared on edit. In Split, typing leaves byte-keyed endpoints stale; the block-start comment claims otherwise. |
| MD-12 | LOW | VERIFIED, REGISTERED (part) | Copy format: tab per span, not per column (registered); the separator row adds an empty line; front matter is dropped; task state is lost. |
| MD-13 | LOW | VERIFIED | `%%comment%%` and `<!-- -->` render visibly and are copied. Obsidian hides both. |
| MD-14 | LOW | VERIFIED | `![alt](src)` renders as a literal `!` followed by a link labelled `alt`. |
| MD-15 | LOW | VERIFIED, REGISTERED | Escaped `\|` inside a table cell splits the cell. |

## Finding details

### MD-01: preview drag-select is dead (HIGH, VERIFIED)
Covered in the root-cause section above. Severity is HIGH because mouse selection, the primary way
to select text, has done nothing since v0.62.0. Wyatt's report of 2026-08-06, quoted in
`test_modes.odin:39743`, says *"i can't drag, right-click, etc, copy, anything on the preview"*. That
is this bug. `mdhittest` was written in response and tests only that a pixel resolves to *some*
position.

### MD-02: preview copy silently truncates (HIGH, VERIFIED, NEW)
**Where.** `markdown.odin:5238-5256` (`md_sel_text`). The pointer-safety argument it relies on is at
`markdown.odin:4505-4515`, and the eviction rule at `:4266-4274`.

**Mechanism.**
- `Md_Walk_Block.lay` is a pointer into the 256-slot layout cache. It is safe only if no walk evicts
  an entry it still holds, and that rests on each pass getting a fresh `md_layout_pass` stamp.
- Only `md_pass` increments the stamp (`:4936`). `md_sel_text` loops `md_walk` repeatedly (up to 256
  blocks per call) without incrementing it.
- Once every slot carries the current stamp, `md_layout_slot` returns slot 0 for every new block.
  The walk then hands back many `blk.lay` pointers that all alias one slot, and the copy emits
  whichever layout was built into that slot last.
- HANDOFF §5, around line 4454, predicted exactly this: *"the first scroll-path consumer that does
  [dereference lay] gets a use-after-free"*. `md_sel_text` is that consumer.

**Evidence.** A probe in a scratch copy of the tree selects all and then copies (Ctrl+A, Ctrl+C in
full Preview):

| Document | Lines present in the copy | Last line present |
|---|---|---|
| fence, 100 / 200 lines | 100 / 200 of 200 | yes |
| fence, 300 lines | 255 of 300 | no |
| fence, 600 lines | 256 of 600 (one duplicated) | no |
| list, 300 items | 256 of 300 | no |
| paragraphs separated by blank lines, 250 | **128 of 250** | no |

Blank runs count as blocks, so a note with only ~128 paragraphs is enough. `ok = true` in every case,
so no error is shown.

**Fix (verified in scratch).** Add `md_layout_pass += 1` before each `md_walk` call in the
`md_sel_text` loop. With it, every case above returns every line exactly once (300/300 and 600/600,
for example). Don't move the bump into `md_walk` itself without checking `md_pass`'s nested walks:
a bump there would make the entries `md_pass` holds evictable.

**Test.** An `mdseltest` case that selects all on a 300-line fence and on 200 blank-separated
paragraphs. Assert that every line appears once and the last line is present. Sabotage the test by
removing the bump. The existing fixtures are a handful of blocks, which is why the suite is green.

### MD-03: false "too large" error (MEDIUM, VERIFIED)
Covered above, at `commands.odin:1604-1615` and `markdown.odin:4557-4563`. Because of MD-01, this is
the message Wyatt gets on every mouse attempt to copy from the preview.

### MD-04: hit-test drops the indent (HIGH, VERIFIED, REGISTERED)
**Where.** `markdown.odin:5470`, `gx := cx + g.x`. The fallback at `:5521` has the same problem.

**Evidence.** A probe at a quarter of the way into each drawn glyph, at 16px:

| Block | Indent | Glyphs mis-resolved | First glyph resolves to offset |
|---|---|---|---|
| `- list` | 25.9px | 31 of 31 | 6 (want 0) |
| nested list | 61.9px | 33 of 33 | 9 |
| `> quote` | 24px | 27 of 27 | 3 |
| `> > quote` | 48px | 28 of 28 | 7 |
| paragraph | 0 | 0 | — |

Fence bodies share the problem (`e.indent = m.fence_pad_x`, `:3760`), so code blocks, the most-copied
thing in a preview, are hit too.

**Why tests are green.** `mdhittest`'s seam check probes a link in a paragraph, where the indent is 0.
Its other probes only check that a position is "resolved" or "different".

**Fix.** Use `md_block_origin(blk.lay, cx)` in `md_block_pos_at`.

**Test.** For each block kind, sweep the drawn glyph x's (`md_block_origin + g.x`) and assert
`(span, off)` round-trips.

### MD-05: h6 uppercases URLs and code (MEDIUM, VERIFIED)
**Where.** `markdown.odin:3954-3956`. `strings.to_upper(content)` runs **before** `md_inline`.

**Evidence.** The probe input `###### see [docs](http://Example.com/Path)` produces the URL
`HTTP://EXAMPLE.COM/PATH`.

**Effect.** URL paths are case-sensitive, so Ctrl+click opens the wrong page. Inline code inside an
h6 is also shown altered, and copy yields the uppercased text.

**Fix.** Uppercase each non-link, non-code run's text after `md_inline`. The shaper still measures
the uppercased text, so the seam argument in the comment holds.

**Test.** An h6 containing a link: assert `spans[i].url` is unchanged.

### MD-06: fence close does not match the opener (MEDIUM, VERIFIED by trace)
**Where.** `md_classify` `:2786-2787` returns `.Fence_Close` for *any* `md_is_fence_line` while
`in_fence`, and `md_is_fence_line` (`:2951-2960`) accepts any run of three or more backticks or
tildes followed by anything.

**CommonMark requires** that a closing fence use the same character, be at least as long as the
opener, and carry no info string.

**Trigger.** A README that documents markdown:
````
````md
```js
x
```
````
````
The fence ends at the inner ` ```js `. Everything after it renders inverted (prose as code, code as
prose) until the next fence line. The same happens when ` ``` ` sits inside a `~~~` block.

**Fix.**
- Carry the opener's character and length in the walk's fence state, beside `in_fence` and
  `fence_lex`.
- Have `md_classify` close only on a matching run with no info string.
- The layout cache key already includes `in_fence` and `fence_lex`, so the opener's character and
  length must join the key.

**Test.** Add the fixture above to mdfencetest and assert the inner lines are `.Fence_Body`.
`base/lex_markdown` (the editor colouring) was not checked for the same flaw; slice 05 owns it.

### MD-07: two pipes make a table row (MEDIUM, VERIFIED, REGISTERED)
**Where.** `md_is_table_row` (`:684-686`) is just `count("|") >= 2`. It needs no delimiter row and is
not code-span aware.

**Evidence.** `if a || b then c` produces a 3-column `.Table`. ``run `ls | grep x | wc` to count``
produces a table whose cells have broken code styling.

This was prior audit 04 finding "[MEDIUM] Any prose line containing two `|`". It is still present and
blocks Obsidian parity. GFM requires a header row followed by a delimiter row.

### MD-08: link destination (LOW, VERIFIED)
**Where.** `md_inline` `:2141-2154` scans to the first `)`.

- `[l](http://a.b/c_(d))` produces the URL `http://a.b/c_(d` followed by a stray `)`. This is
  registered as prior audit 04 LOW.
- New: `[l](http://a.b "title")` produces the URL `http://a.b "title"`, so Ctrl+click passes the
  quoted title to the shell. Link labels are also not inline-parsed: `[**b** x](u)` shows its
  asterisks.

### MD-09: fence-language table (LOW, VERIFIED)
**Where.** `md_fence_lexer` `:2183-2214`.

- `javascript`, `js`, `typescript` and `ts` are mapped to the `"c"` lexer. `EXT_LEXERS`
  (`highlight.odin:250-251`) has had dedicated `.js` and `.ts` lexers for some time, so JS and TS
  fences get C keywords.
- The comment at `:2181` says adding `.rs` "makes ```rust work for free". It does not: `rust` is
  tried as `.rust` and finds nothing. The same goes for `golang`, `cmd`, `htm`, `jsonc`, `jsx` and
  `tsx`. Python has no lexer at all.

**Colouring today.** Fences are coloured for c, h, cpp/c++, hpp, cs/csharp/c#, java, go, rs, odin,
css, sql, json, xml, html, md/markdown, yaml/yml, ini, cfg, conf, env, toml, gitignore,
sh/shell/bash/zsh/console, bat, ps1/powershell/pwsh/posh, log, csv and tsv. js/ts are coloured, but
with the C lexer. Everything else is mono and uncoloured.

**Fix.** Add aliases `js→js`, `ts→ts`, `rust→rs`, `golang→go`, `cmd→bat`, `htm→html`.

**Test.** An mdfencetest row per alias.

### MD-10: inline delimiters (LOW, VERIFIED)
`md_inline` (`:2069-2164`) is a toggle machine:

- an unclosed `` ` `` makes the rest of the line code;
- an unclosed `~~` strikes the rest of the line;
- `*` has no flanking test, so `2 * 3 = 6 and 4 * 5 = 20` italicises ` 3 = 6 and 4 `;
- a double-backtick span `` ``a`b`` `` breaks.

The `_` variant is documented as a known limitation (`:146-153`); `*`, `~~` and `` ` `` are not.
Fix direction: a lookahead for a matching closer before toggling, which is cheap and line-local.

### MD-11: selection endpoints go stale across edits (LOW, VERIFIED by grep and trace)
`Md_Pos.block` is a source byte offset. Nothing in the tree adjusts `md_sel_a/b` or clears them on an
edit: the only writers are `main.odin:1163`, `markdown.odin:4579` and `markdown.odin:5290`.

In Split, select in the preview (today only through Ctrl+A when the preview already holds a
selection) and then type in the editor, which keeps keyboard focus. The endpoints now name bytes that
are not block starts:

- the highlight's start is lost;
- after a select-all, the blocks appended past the old `pt.length` are excluded from Ctrl+C.

The comment at `:4519-4522` ("an edit that moves a block moves its selection with it") is not true of
the code.

**Fix.** Call `md_sel_clear` on any edit, or shift the endpoints with the edit.

**Test.** Select all in a Split preview, insert at byte 0, copy, and assert the new text is included.

### MD-12: copy formatting (LOW, VERIFIED)
**Where.** `md_sel_block_text` (`:5299-5332`).

The probe copies this document with select-all:
- front matter `title: x`
- `| h1 | h2 |` / `|---|---|` / `| a | b |`
- `- [ ] task one`
- a ```` ```js ```` fence

The result is `"\nHead\n\nh1\th2\n\na\tb\n\n• task one\n…\n\n\nlet x = 1;\n\n\n…"`. That shows four
problems:

- the front-matter card's visible text is missing;
- the separator row contributes an **empty line** between header and body, so a spreadsheet paste
  gets a blank row;
- task checkboxes copy as `•` with their state lost;
- each fence contributes two empty lines.

The tab-per-span problem (prior audit 04, HIGH) is still present at `:5328`.

### MD-13 / MD-14 / MD-15
- **MD-13.** `%%…%%` and `<!-- … -->` show as text. Obsidian's comment syntax exists so that content
  is hidden from the reading view, and this preview displays it and copies it.
- **MD-14.** An image renders as `!` followed by a link run labelled with the alt text (probe).
- **MD-15.** `| a \| b | c |` produces the cells `a \`, `b`, `c` (`md_split_cells` `:691-698`
  splits before escapes are processed). This is registered as prior audit 04 HIGH.

## Obsidian parity inventory (preview)

Status values: **ok** = correct, **approx** = approximate, **raw** = the source text is shown,
**wrong** = the output is incorrect.

| Construct | Status | Where / note |
|---|---|---|
| ATX headings h1–h6 | ok / approx | `md_heading_level` `:6478`. Closing `##` is kept (`## Title ##` shows "Title ##"). h6 is CAPS per §9.3 and breaks URLs (MD-05). |
| Setext headings | ok | `md_para_bounds` `:1098` |
| Paragraph join, lazy continuation | ok | `md_para_bounds`. Capped runs fall back to line-by-line, loudly bounded rather than a silent Shape A. |
| Hard break (`\` at EOL) | ok | probe |
| Two-space hard break | not checked | |
| `*em*` / `_em_` / `**b**` / `__b__` | approx | `md_inline` `:2069`. No delimiter stack; see MD-10. |
| `~~strike~~` | approx | Unclosed strikes the rest of the line. |
| Inline code | approx | Single backtick only. Unclosed makes the rest of the line code. |
| Inline links | approx | MD-08. The label is not inline-parsed. |
| Reference links / definitions | raw | |
| Autolinks `<url>` | approx | Linked, but the `<` `>` are shown. |
| Bare URLs (linkify) | raw | No URL detection in `md_inline`. Obsidian linkifies them. |
| Images `![]()` | wrong | MD-14 |
| Inline HTML / HTML blocks / entities | raw | `<b>x</b>` and `&amp;` are shown literally. |
| HTML comments | raw | MD-13 |
| Blockquotes, nested | ok | `md_quote_depth`. The hit-test is wrong (MD-04). |
| Bullet / ordered (`1.` `1)`) / nested lists | ok | `md_list`, plus the hang from §6de |
| Task lists | ok (display) | `md_task` `:2219`, drawn box and tick. Not clickable or toggleable. Copy loses state. |
| GFM tables + alignment | approx | `md_cell_align` `:702`. False positives (MD-07), escaped pipe (MD-15). |
| Thematic break (`---` `***` `* * *`) | ok | `md_is_rule` `:6486` |
| Fenced code (``` and ~~~) | approx | Close matching is wrong (MD-06). |
| Code-fence syntax colouring | approx | Colouring for ~30 tags through `md_fence_lexer`. js/ts use the C lexer; rust, golang, python, etc. get none (MD-09). |
| Indented code (4 spaces) | wrong | Rendered as a paragraph (probe). |
| Front matter (YAML) | approx | A card, delimiters drawn as text (by design). Not copied. |
| Callouts `> [!note]` | raw | A plain quote with the literal `[!note] Title` |
| Wikilinks `[[x]]`, embeds `![[x]]` | raw | |
| Tags `#tag` | raw | Not mistaken for a heading (a space is required), so this is correct-as-text. |
| `==highlight==` | raw | |
| Footnotes `[^1]` | raw | Listed as a §9.2 gap |
| `%%comments%%` | raw (visible) | MD-13 |
| Math `$…$`, `$$…$$` | raw | |
| Mermaid | approx | A mono, uncoloured code block, not a diagram |
| Definition lists | n/a | Obsidian does not render them either. |

## General hunt: areas checked and clean, briefly

- **Paragraph join budgets (Shape A).** `md_para_bounds` derives `capped` once from the window,
  measured from the entry point, and a capped run renders line by line. That is bounded and stated,
  not a confident truncated answer. Clean.
- **Table bounds.** The same discipline; the earlier agent's mdtabletest run was green. Clean.
- **Layout cache key.** It covers measure, px, ui_scale, theme, faces, fence state and revision for
  extern-dependent kinds. Zoom, DPI and column changes invalidate through the key. Clean.
- **Split divider drag.** `split_frac` is written live and saved on release. The layout re-keys on
  measure each frame, and LRU evicts the old entries. I found no §6au-style arena hazard on this
  path; the resize arena belongs to slice 08.
- **Preview link hit-test and draw.** Both use `md_block_origin` (one producer). Clean. The selection
  hit-test is the exception (MD-04).
- **Scroll paths that walk without bumping the pass** (`:5724`, `:5735`, `:5770`). They only read
  totals, so they are safe today, as HANDOFF already notes. MD-02 is the first consumer that broke
  that assumption.

## Not covered

- Scroll-sync accuracy beyond splittest being green.
- Main-thread cost of copying a near-4 MB select-all. It lays out and shapes every block on the UI
  thread; suspected multi-second, not measured.
- Very long single lines (over `RENDER_LINE_CAP`) in the preview.
- The table *grid* editing paths from §6aw (slice 11).
- `lex_markdown` in the editor (slice 05).
- The live DIAG run.

I did not run any GUI.

## Process note: an incident during this audit

While patching the **scratch** copy, a PowerShell call used a relative path with .NET
`File.WriteAllText`, which resolved against the repo. It **truncated `E:\Code\Newtpad\src\program\markdown.odin`
to 0 bytes for about one minute** (from roughly 17:57:12) and created an empty
`E:\Code\Newtpad\markdown.odin`. I restored the file with `git checkout -- src/program/markdown.odin`;
it had matched HEAD before the incident, as the session-start status showed. I deleted the stray file
and confirmed `git status` shows only `docs/audits/2026-12-09/`. Any other agent that ran
`odin check` or `odin test` on `src/program` in that window may have seen a spurious failure and
should re-run.

The probes are in
`C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\10-markdown\tree\src\program\audit_md_test.odin`
(scratch tree only). The earlier agent's mode logs are in the same directory.
