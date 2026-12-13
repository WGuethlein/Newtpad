# HTML reader view — design spec

Date 2026-12-12. Base: `main` at `ac52f62` (v0.132.0). Branch `feat/html-reader`.
Status: design only. No product code is in this branch.
Revision 2: revised against the red-team review of revision 1 (verdict REVISE; the architecture
survives). The review-response table is §14.

Citations are `file:line` at `ac52f62`. Each claim about existing code is marked **(verified)** when
I read the lines, or **(unverified)** when I did not. Read the code before you rely on an unverified
claim.

**Prerequisite.** Branch `fix/image-path-local` (v0.133.0) adds ONE producer that decides "may this
document-derived path be read without a user action" and puts it in front of the shipped image
worker. This spec calls that producer `path_readable_unprompted` (a placeholder name; use whatever
that branch names it) and adds no rule of its own. This branch rebases on it before T5.

---

## 0. Owner decisions (fixed)

1. A **reader**, not a browser. No WebView2, no CSS layout, no scripts. It shows structure only.
   It renders through the **same block model and renderer as the Markdown preview**, so it looks
   the same. Size budget: **+60 KB** on the release exe (2.38 MB today; hard limit 3 MB).
2. Views are the Markdown views. An `.html`/`.htm` file opens in **Write**. The footer shows
   Write / Split / Read. "Remember last view" applies. Split updates while the user types.
3. Local images show. **Remote images do not load by default.** A placeholder (alt text + host)
   lets the user allow them, and there is a Setting. Opening a file never touches the network
   unless the user allowed it.
4. The Markdown preview's look does not change. The Obsidian parity ledger stays at **0 new**.

---

## 1. The model

The HTML source is **converted to a Markdown text** (the *shadow*) on a worker. The shadow is shown
by the existing Markdown preview, running over a second, hidden `Document`. A pure converter in
`src/base` reads the HTML and writes the shadow plus side tables: a **source map** (HTML offset ↔
shadow offset), the **anchors** (`id` → shadow offset), the **resources** (every link target and
image source, referred to from the shadow by a short token `nwt:N`), and the **fences** (where each
code block starts and ends). The side tables are **owned by the shadow Document**
(`shadow.html_out`, §5.1), so every hook reaches them from the `doc` it already receives, and they
are swapped and freed with the shadow.

The Markdown code gets a fixed list of hooks (§4.6), each gated on `doc.html_out != nil`. Every
Markdown document has `html_out == nil` (zero), so with the gate off each hooked procedure runs the
code it runs today. That is how decision 4 holds; the parity run is the proof.

### 1.1 Why a shadow Markdown text, and not a new block producer

The Markdown preview has **no separate block model** to feed. It lays out straight from the source
bytes of the document it is given: `md_layout_build` reads lines through `md_line_at`
(`markdown.odin:834`, verified); blocks are keyed by their start byte; selection (`Md_Pos`) and the
scroll anchor (`Md_Anchor`) name source bytes; the caches key on `doc.revision`
(`doc.odin:2754-2822`, verified). The preview is ~11k lines (`markdown.odin` 8372,
`markdown_containers.odin` 2321, `markdown_images.odin` 433).

| | A. Shadow Markdown in a hidden Document | B. A new producer of `Md_Layout` from an HTML tree |
|---|---|---|
| Code reused | layout, draw, selection, copy, links, images, scroll, column control | the draw only |
| New code | converter (pure) + hooks | converter + a second layout path + selection/scroll over a new position type |
| Risk to decision 4 | hooks are gated; parity run proves it | high: refactoring frozen code under the parity guard |
| Risk to the reader | Markdown grammar quirks (§3.9) | none from Markdown |
| Size | fits 60 KB only with the levers in §9 | does not fit |

**A is chosen.** Its known risk is that `md_inline` is not CommonMark, so the converter must write
text that the preview reads back exactly. §3.9 lists every quirk found by reading every Obsidian
construct, not only `md_inline`. The fuzz mode (§8.4) compares text, run styles and block kinds on
every run.

### 1.2 Why a hidden Document, and what it must not be asked

Every Markdown procedure takes `doc: ^Document` and reads more than the text: `doc.revision`,
`doc.offset_epoch`, `doc_lexer(doc)` for fence state (`md_fence_lexing`, `markdown.odin:3742`,
verified), `doc_is_file_backed`, the lex index. A second tree on the same Document would mean
changing ~70 `doc.pt` reads and ~50 revision/epoch reads (grep). A hidden Document has all of that.

What the hidden Document must NOT be asked:

- **Chrome geometry.** `md_pane_box` (`markdown.odin:5304`) reads `doc.kind` and `doc.md_mode`,
  and calls `doc_editor_right` (`doc.odin:448`, reads `doc.md_mode`) and `doc_content_box`
  (`doc.odin:1110`, reads nothing from `doc`) — all verified. So the geometry is identical when
  the shadow's `md_mode` equals the tab's. `md_pdoc` copies it **on every call** (§5.4).
- **Identity-keyed process state.** Image ownership (`owner = rawptr(doc)`,
  `markdown_images.odin:145`, verified), the footnote cache (`g_md_fn`, keyed `doc` + revision +
  length, `markdown_containers.odin:2017`, verified), the wikilink cache (`rawptr(doc)` + revision,
  `:2288`, verified) and menu targets (`doc_gen` + `offset_epoch`, `menu.odin:1402-1418`, verified).
  §5.1 and §5.2 say how each is handled.
- **Type resolution.** The shadow is built by its own constructor, which resolves nothing (§5.1).

---

## 2. Views, types and settings

### 2.1 The type decides; `filetype.odin` is the only place that decides

`.html`, `.htm`, `.xhtml` already map to `File_Type.Html` (`filetype.odin:180-182`, verified). The
`.Html` row (`highlight.odin:266`, verified) has `markdown = false` today, so `doc_can_markdown`
(`doc.odin:606`) refuses Ctrl+M on it.

Changes:

- `Type_Info` gets `reader: Reader_Kind`, `Reader_Kind :: enum u8 {None, Markdown, Html}`, which
  replaces `markdown: bool`. Markdown row `.Markdown`; every other row `.None` (zero).
- **The Html row stays `.None` until the last task (T9).** Until then no user can reach the reader;
  every task is tested through `odin test` and headless modes, which set
  `FILE_TYPES[.Html].reader = .Html` at the start of the mode (`FILE_TYPES` is a mutable global:
  the language definitions write rows into it at startup — unverified that a test may write it
  after `langs_ensure`; check in T3). Each task can ship dark.
- One reader in `filetype.odin`: `doc_reader(doc) -> Reader_Kind`. An untitled buffer whose row is
  `.None` answers `.Markdown` (today's "untitled allows every view", `doc_is_markdownish`,
  `filetype.odin:620`, verified). `doc_is_markdownish` becomes `doc_reader(doc) != .None`.
  `doc_type_view_blocks` (`:442`) and `doc_type_set` (`:581`) read `reader != .None`.
- No consumer outside `filetype.odin` compares a type to `.Html` to choose the reader.

A sniffed HTML (a `.txt` whose content sniffs as HTML) can enter Split/Read by Ctrl+M; a guess never
changes the view by itself (`app_apply_view_defaults`, `app.odin:358`, verified).

### 2.2 The family default: a separate, learned `html_default`

`md_default` is one family default learned by Ctrl+M (`commands.odin:1885`, verified) and applied
on a fresh open (`app.odin:373`, verified). If HTML shared it, a user who reads Markdown in Read
would get every `.html` in Read, which breaks decision 2.

- `Settings.html_default: Md_Mode`, zero = `.Off` = Write. Key `html_default`, range-checked like
  `md_default` (`settings.odin:398`).
- Learned on the same terms: `remember_views` on and `type_src == .Extension`. The learning site
  (`commands.odin:1885`) writes `html_default` when `doc_reader(doc) == .Html`, else `md_default`.
- Applied in `app_apply_view_defaults` (`app.odin:358`).
- **No Settings row** (principle 3; Q1). "Remember last view" says "a Markdown, HTML or CSV file".

### 2.3 The footer, the menu, Ctrl+M

No new code. The footer switch shows whenever `doc_can_markdown(doc)` (`footer.odin:410`,
verified); Ctrl+M is `Toggle_Preview` (`commands.odin:607`, verified); the View menu's Markdown
view submenu is gated the same way (`menu.odin:876`, `:2183`, verified). Its title still reads
"Markdown view" on an HTML tab (Q5).

### 2.4 The remote-images Setting

General ▸ **"Images from the internet"**, segmented **Ask** (default) / **Load**. Key
`html_remote_images 0|1`. Description: "For HTML files in Read and Split. Ask shows a box you click
to load them. The sites can see that you opened the file." The model is §6.1.

---

## 3. Parsing and conversion (`src/base`, pure)

Files, all pure, all reachable by `odin test src\base`:

- `base/md_escape.odin` — **`md_escapable`, moved here** from `markdown.odin:2550` (where it is
  `@(private="file")`, verified). `markdown.odin` calls `base.md_escapable`. One producer, so the
  converter's escaping cannot drift from the preview's (review #5). The parity run proves the move
  changed nothing.
- `base/html_tokenize.odin` — tokenizer and character references.
- `base/html_entities.odin` — the named-reference table.
- `base/html_reader.odin` — the converter:

```odin
Html_Out :: struct {
	md:        [dynamic]u8,          // the shadow Markdown, UTF-8, LF only
	smap:      [dynamic]Html_Map,    // non-decreasing in both fields, §3.8
	anchors:   map[string]u32,       // id -> shadow offset of its block
	res:       [dynamic]Html_Res,    // index = N in `nwt:N`
	fences:    [dynamic]Html_Fence,  // [start, end) in the shadow + info word
	title:     string,
	str_bytes: int,                  // all resource/anchor strings, for HTML_STR_CAP
	data_bytes:int,                  // all data: payloads, for HTML_DATA_CAP
	scripted_empty: bool,            // no visible block, and the source has <script> (§3.10)
	truncated: Html_Trunc,           // .None / .Source_Cap / .Output_Cap / .Read_Fault
	owner:     rawptr,               // the real tab; set by html_view, never by the converter
}
Html_Map   :: struct {src, md: u32}
Html_Res   :: struct {kind: Html_Res_Kind, url: string, host: string, alt: string, w, h: u16, hash: u64}
Html_Res_Kind :: enum u8 {Link_Url, Link_Path, Image_Local, Image_Remote, Image_Data, Image_Refused}
Html_Fence :: struct {start, end: u32, info: string}

// Streams `read` in 64 KB blocks. Polls `cancel` once per block.
html_to_md :: proc(read: Html_Reader_Source, limits: Html_Limits, cancel: ^bool, out: ^Html_Out) -> bool
```

The converter is **streaming and iterative**: one pass, one explicit stack, no recursion. All its
procedures carry `@(optimization_mode = "favor_size")` (§9); `htmlperftest` checks that this keeps
the throughput budget.

### 3.1 Tokenizer

A forgiving tokenizer modelled on the HTML Living Standard's states, cut down to what a reader
needs. It never fails.

| Input | Token |
|---|---|
| `<` + ASCII letter | start tag. Name = letters/digits/`-` up to whitespace, `/` or `>`, lowercased ASCII. |
| `</` + ASCII letter | end tag (attributes scanned and thrown away). |
| `</>` | nothing. |
| `</` + other | bogus comment to the next `>`. |
| `<!--` | comment to the next `-->`. **Unclosed: to end of file** (the standard's rule). |
| `<!DOCTYPE`, `<!` other, `<?`, `<![CDATA[` | bogus comment to the next `>`. No DTD is processed, so entity-expansion bombs cannot exist. |
| `<` + anything else | the text `<`. |
| `&...` | a character reference, §3.4. |
| EOF inside a tag | the tag is dropped. |

Attributes: `name`, `name=value`, `name="value"`, `name='value'`. An unterminated quoted value runs
to EOF (the standard's rule). Every attribute is scanned; **only these are stored**: `href src
srcset alt title id name start type checked class align width height`, each capped (§3.7). A
duplicate attribute keeps the first.

Raw-text elements: after `<script>`, `<style>`, `<textarea>`, `<title>`, `<xmp>`, `<iframe>`,
`<noembed>`, `<noframes>`, skip to `</name` (ASCII case-insensitive) followed by whitespace, `/` or
`>`. References are decoded in `<title>` and `<textarea>` only. `<plaintext>` makes the rest text.
`<noscript>` is markup (we are a user agent with scripting off).

Input bytes: the editor has already decoded the file to UTF-8. `<meta charset>` is ignored; a wrong
guess is fixed as in Write (Encoding ▸ Reopen with). Invalid UTF-8 and U+0000 → U+FFFD. CR, CRLF → LF.

### 3.2 Tree-less conversion

No DOM. The converter keeps:

- `stack: [HTML_MAX_DEPTH]Html_Open` — the open elements: kind, saved inline state, shadow offset.
- **`open_count: [Html_Tag]u16`** — how many of each tag kind are open. "Is a `<p>`/`<li>`/`<a>`/
  table cell open?" is O(1). A pop to a named element walks the stack only when `open_count` says
  one is open, so an unmatched end tag costs O(1) (review #10: 511 open `<div>` + 64K unmatched
  `</x>` is 64K O(1) checks, not 33M compares).
- inline counters `bold, ital, strike, under, mark, sub, sup, kbd, code: u8` (saturate at 64).
- the paragraph builder, the container path (lists, items, quotes → line prefixes), and the table
  builder (§3.6).

Rules:

- **Implied end tags.** A block start tag closes an open `<p>`. `<li>` closes an open `<li>` up to
  the nearest list. `<dt>`/`<dd>` close each other up to the nearest `<dl>`. `<tr>` closes an open
  cell/row. `<td>`/`<th>` close an open cell. `<h1>`–`<h6>` close an open heading. **`<a>` closes an
  open `<a>`** (the standard's rule; review #8, so an unclosed `<a>` cannot swallow the page into
  one label).
- **End tags** pop down to the nearest open element of that name; with no match they are ignored.
  `</p>` with none open emits an empty paragraph break.
- **Inline formatting is counters.** `<b>` increments `bold`, `</b>` decrements it if above zero.
  Misnesting `<b><i>x</b>y</i>` gives *x* bold-italic, *y* italic, as the adoption agency does.
  Counters persist across blocks (the standard reconstructs active formatting) and are saved and
  restored at table cells and captions (formatting markers), so nothing leaks out of a cell.
- **Void elements** never go on the stack. `/>` on a non-void element is ignored.
- **Depth limit.** Past `HTML_MAX_DEPTH` (512), a non-void start tag is not pushed; an `overflow`
  counter rises, and the next end tags lower it first. Text is kept.
- **Rendered nesting.** Lists and quotes render at most `MD_MAX_NEST` (8) deep
  (`markdown_containers.odin:39`, verified); deeper content stays at level 8. Tables nest 4 deep.

### 3.3 Tag map

"Block" = flushes the paragraph, no markup. "Transparent inline" = tags ignored, text flows.
"Dropped" = the element and its content are skipped.

| Tags | Becomes |
|---|---|
| `h1`–`h6` | ATX heading + inline text, capped at `HTML_MD_HEADING` (1,000 bytes); the rest continues as a paragraph (§3.5). `<br>` inside is a space. |
| `p` | paragraph |
| `br` | `<br>` in the shadow (whitelisted by `md_html_toggle`, `markdown.odin:2482-2497`, verified) |
| `hr` | `***` (never `---`; §3.9 item 8) |
| `ul`, `ol start=`, `menu` | list; `ol` numbered by the converter from `start` |
| `li` | `- ` / `N. ` item; a stray `<li>` gets an implied list |
| `li` whose first content is `<input type=checkbox [checked]>` | `- [ ] ` / `- [x] `, never toggleable (§4.5) |
| `blockquote` | `> ` |
| `pre` | fenced code: verbatim after decoding; inner tags ignored except `<br>`; first LF after `<pre>` dropped; fence length `max(3, longest backtick run + 1)`; info word from `class="language-X"`/`lang-X` on `pre` or its first `code`; coloured by `md_fence_lexer` (`markdown.odin:2563`). Fence body lines are not soft-broken (§3.5). |
| `code`, `tt`, `samp` | inline code span (backtick run `k+1`; space padding when needed). Inner tags ignored. Split into consecutive spans at `HTML_MD_LINE` (§3.5). |
| `b strong` → bold; `i em cite dfn var` → italic; `s strike del` → strike; `u ins` → `<u>`; `mark sub sup kbd` → `<mark>` `<sub>` `<sup>` `<kbd>` (whitelist, `markdown.odin:2495`, verified) | |
| `q` | text in “ ” |
| `a href=` | link, §4.1. **A link whose label is empty after collapsing is dropped** (review #9: `[](x)` is not a link to `md_inline`, which needs `rb > 0`, `markdown.odin:2341-2342`, verified, and would draw literally). An image-only link: §3.5. `a name=`/`id=` → anchor. |
| `img` | image block, §3.5, §4.2, §6 |
| `picture` | transparent; its `<img>` is used |
| `table` … | §3.6 |
| `dl dt dd` | `dt` → bold paragraph; `dd` → plain paragraph |
| `div section article main header footer nav aside figure figcaption details summary center fieldset legend hgroup search body html form address` | block |
| `span font abbr small big time label data bdi bdo ruby rb rt rp wbr output button meter progress` | transparent inline |
| `noscript`, `object` | transparent (scripts off; plugins never run) |
| `input` (other than the task case), `select option optgroup datalist` | dropped |
| `head` | dropped, except `title` |
| `title` | an H1 at the top **unless** the first body block is a heading with the same text; decided at the end, map built with a bias |
| `script style template iframe noembed noframes textarea svg math canvas video audio embed applet frameset frame dialog` | dropped with content |
| unknown tags | transparent inline if `html_is_inline` (`base/html_format.odin:98`, verified, reused), else block |
| comments, doctype, PIs | dropped |
| `base href=` | ignored; links resolve against the file's folder only |

### 3.4 Character references

- Numeric `&#123;` / `&#x7B;`: 0, surrogates, > U+10FFFF → U+FFFD; 0x80–0x9F via Windows-1252;
  more than 8 digits → U+FFFD; missing `;` accepted.
- Named: ~260 names (Latin-1, HTML 4 symbols and Greek, arrows, math basics, typography, `apos`),
  sorted, binary search, ~4 KB. The full 2,231-name table (~30 KB) does not fit (§10). First size
  lever: cut to ~100 names (§9).
- Legacy no-`;` forms (`amp lt gt quot nbsp copy reg`) decoded in text when the next byte is not
  alphanumeric; in attributes only when the next byte is not `=` or alphanumeric.
- Unknown names stay literal. No recursion; worst case 5 input bytes → 6 output bytes.

### 3.5 Inline flow, whitespace and line lengths

- **Collapsing.** Outside `<pre>`, ASCII whitespace runs → one space; dropped at block start, block
  end and before `<br>`. U+00A0 is kept and never collapsed.
- **Line lengths, per construct** (review #8). `md_line_at` caps a line at `RENDER_LINE_CAP`
  (8,192, `doc.odin:22`; `markdown.odin:834-840`, verified), and some constructs cannot be
  soft-broken because their grammar is one line. So:

| Construct | Rule | Max shadow line |
|---|---|---|
| paragraph text | soft-broken at a space outside every inline construct; `md_para_bounds` joins it back | `HTML_MD_LINE` 2,000 |
| a word with no space | split at a UTF-8 boundary | 2,000 |
| link label | a label longer than 1,000 bytes is written as **consecutive links to the same `nwt:N`**, each ≤ 1,000 | 2,000 |
| code span | split into consecutive spans ≤ 1,000 | 2,000 |
| heading | text capped at `HTML_MD_HEADING` 1,000; the rest continues as a paragraph | ~1,010 |
| table row | a table any of whose rows would exceed **6,000 bytes** is written as a **layout table** (§3.6) | 6,000 |
| fence body line | verbatim; **exempt**. A line over 8,192 is drawn in capped segments, as the Markdown preview already draws a long fence line. | unbounded (drawn capped) |
| paragraph | closed at `HTML_MD_PARA` 64 KB and a new one started | — |

- **Images inside text** are hoisted: the paragraph closes, the image is its own block (`md_embed_of`
  draws only a paragraph of exactly one embed, `markdown_images.odin:313-341`, verified), and a new
  paragraph resumes with the same inline state. Shadow line `![ALT|W](nwt:N)` / `![ALT|WxH](nwt:N)`
  (`md_embed_size`, verified); `ALT` has `]`, `|`, newlines → spaces. In a data-table cell an image
  is its alt text in italics.
- **An image-only link**: the image block, then a one-line link paragraph labelled with the alt
  text, else the host, else "Link".

### 3.6 Tables

A `<table>` is buffered until it closes. Cells are stored in **one byte buffer per table** with an
index of `(start, len, flags)` per cell — no allocation per cell (review #10). Each cell is
converted as blocks by a nested emitter, so the table can be written either way:

- **Data table** (default): GFM pipe table. Header = `<thead>` row, else the first all-`<th>` row,
  else the first row (the preview needs one). Separator from `align`. Columns = the widest row,
  capped at 32 (`MD_TABLE_MAX_COLS`, `markdown.odin:548`, verified); extra cells join the last.
  Short rows padded; `colspan`/`rowspan` ignored. A cell's blocks join with `<br>`; a list item in a
  cell starts with `• `; a `|` in cell text is `\|` (H3). `<caption>` → italic paragraph before.
- **Layout table**: any cell holds a block element (`p`, heading, list, `blockquote`, `pre`, `hr`,
  nested table, a `div` holding one of those), **or any row would exceed 6,000 shadow bytes**. Each
  cell's blocks are written in order as ordinary blocks.
- Nesting: 4 deep; a fifth level is flattened to text joined by spaces.

### 3.7 Limits (numbers)

| Limit | Value | When hit |
|---|---|---|
| `HTML_MAX_DEPTH` | 512 open elements | deeper start tags only count |
| rendered nesting | 8 | content stays at level 8 |
| table nesting | 4 | flattened |
| table columns | 32 | extra cells join the last |
| table row | 6,000 shadow bytes | the table is a layout table |
| inline counters | 64 | saturate |
| tag name stored | 64 bytes | unknown element |
| `href`, `src` (non-data), `srcset` value | 8 KB | link/image dropped, text kept |
| one `data:` `src` | 8 MB | placeholder "too large" |
| `alt`, `title` | 1 KB | truncated at a UTF-8 boundary |
| `id`, `name`, `class` | 256 bytes | ignored |
| anchors | 100,000 | later ids ignored |
| resources | 100,000 | later links → text; later images → alt text |
| **`HTML_STR_CAP`: all resource + anchor strings** | **16 MB** (review #18) | later links → text; later images → alt text; later ids ignored |
| **`HTML_DATA_CAP`: all `data:` payloads** | **32 MB** | later data images "too large" |
| shadow line | 2,000 (fences exempt, tables 6,000) | §3.5 |
| shadow paragraph | 64 KB | new paragraph |
| `HTML_SRC_CAP` source converted | 256 MB | stop; notice block |
| `HTML_OUT_CAP` shadow | 64 MB | stop; notice block |
| source map | ≤ 1 entry per 256 shadow bytes | coalesced; ≤ 2 MB |
| prefix conversion on first open (§5.2) | 64 KB of source | the rest on the worker |

**Peak memory bound** for one tab: shadow ≤ 64 MB + map ≤ 2 MB + strings ≤ 16 MB + data ≤ 32 MB +
table buffer ≤ the table's own shadow bytes (inside the 64 MB) + one in-flight job's copy of the
same. The source is streamed through `pt_view`, so it adds no copy. Worst case ≈ 2 × 114 MB during a
swap. A finished job whose result was never merged is freed in `doc_close` (review #18).

The notice block: *"The rest of this file is not shown here. It is larger than the reader shows.
Switch to Write to see all of it."*

Hostile inputs:

- **Deep nesting**: the stack stops at 512, containers at 8; O(n) time.
- **Unmatched end tags**: O(1) each via `open_count`.
- **Huge attributes**: scanned O(n), stored capped.
- **Many links**: `HTML_STR_CAP` bounds strings, not just counts.
- **Reference expansion**: linear; no DTD.
- **100 MB one-line minified file**: worker, streaming; per-construct line rules; both caps.
- **Unclosed comment / raw-text element**: swallows to EOF, as in a browser.
- **Output amplification**: escaping ≤ 2× punctuation; prefixes bounded; `HTML_OUT_CAP` backstop.

### 3.8 Source map, anchors, fences

- `smap`: one `{src, md}` pair per block start, and inside a long paragraph at a soft break ≥ 256
  shadow bytes after the last pair. Both fields non-decreasing (tested). Buffered tables write
  their pairs in row order.
- `html_md_to_src` / `html_src_to_md`: binary searches; the only mapping (§5.4).
- `anchors[id]` = the shadow offset of the block that holds the element.
- `fences`: every code block written, so the preview never guesses fence state (H4).

### 3.9 Writing Markdown the preview reads back exactly

The preview's grammar is Obsidian-flavoured. The list below was built by grepping **every Obsidian
construct detector** in `markdown*.odin` (`%%`, `==`, `#`, `[[`, `![[`, `[^`, `$$`, `$`, `[!`,
`---`, bare URLs, `<!--`, mermaid), not only `md_inline` (review #5):

1. **Escapes.** `md_inline` takes `\` + an escapable byte literally (`markdown.odin:2214`, `:2550`,
   verified), before the `<` case (`:2286`). The converter escapes every `base.md_escapable` byte in
   text. This kills every line-start block marker, setext underlines, `$$` math paragraphs
   (`md_math_block` needs a raw `$$` prefix, `markdown.odin:2409`, verified), `![[` embeds
   (`markdown_images.odin:316`, raw prefix, verified), footnote definitions (`[^` raw line prefix,
   `markdown_containers.odin:2047`, verified), callouts (`[!`) and `<!--` comment paragraphs.
2. **Link labels are raw** (`markdown.odin:2339-2352`, verified): labels are written unescaped; a
   `]` splits the link into `[a](nwt:N)\][b](nwt:N)`; formatting around a whole link is written
   outside it; formatting on part of a label is dropped.
3. **Destinations end at the first `)`**: all destinations are `nwt:N` tokens.
4. **Obsidian inline syntax ignores escapes.** `md_cont_inline` runs after the backslashes are gone
   and makes `%%…%%`, `==…==`, `#tag`, `[[…]]`, `[^n]` into comments, marks, tags, wikilinks,
   footnotes (`markdown_containers.odin:1823-1936`, verified). **H1** skips it for the shadow.
5. **`%%`-only paragraphs disappear.** `md_cont_all_comment` (`markdown_containers.odin:1971-1995`,
   called from block layout at `:964`, verified) blanks a paragraph whose text is only `%%…%%`.
   `%` is not escapable (`markdown.odin:2552`, verified), so `<p>%%G</p>` would vanish. **H9**
   skips it for the shadow (review #5).
6. **Bare URLs** are linked by `md_split_bare_links` (`markdown.odin:4839`, `:4965`). **H2** skips it.
7. **Table cells split on every `|`** (`md_split_cells`, `markdown.odin:805-812`, verified), though
   `md_is_table_row` honours `\|` (`:779`). **H3** honours `\|` for the shadow.
8. **Front matter** at byte 0: hr is `***`, every text `-` is escaped; a test asserts the shadow
   never starts with `---`.
9. **Fence state above the pane** is a guess past 64 KB (`md_fence_seed` `:3748`, `md_fence_known`
   `:3722`, `LEX_RESYNC_WINDOW` `lex_index.odin:351`, verified). **H4** answers from `fences`.
10. **Footnote multiline flag**: `strings.contains(e.src, "[^")` (`markdown_containers.odin:963`,
    verified) matches the escaped `\[^` too. Effect: the block is re-laid out per revision — a cost,
    not a wrong render. Accepted, no hook.
11. **Mermaid**: a fence whose info word is `mermaid` draws as labelled source
    (`markdown.odin:4616`, verified). The converter writes the `class="language-mermaid"` info word
    as given; the reader then shows labelled source, as the Markdown preview does. Accepted.
12. **Inline HTML** in the shadow is only the whitelist the converter writes; every text `<` is escaped.

### 3.10 A page built by scripts

When the conversion ends with no visible block and the source held at least one `<script>`,
`scripted_empty` is set and the shadow is one paragraph: *"This page is built by scripts, which
Newtpad does not run. Switch to Write to see its source."* (review #19). A page with no scripts and
no content shows *"This file has no text to show."*

---

## 4. Links, anchors, images, selection

### 4.1 Links

Every `href` becomes `res[N]` and `[label](nwt:N)`, or `[label](#id)` for a fragment. The `href` is
**percent-decoded first**, then classified:

| `href` after decoding | Resource | Ctrl+click |
|---|---|---|
| `https://`, `http://`, `mailto:` (≤ 8 KB, no control bytes) | `.Link_Url` | `link_follow` → `plat.shell_open_url` via `url_is_openable` (`links.odin:979-1003`, verified): the browser opens it |
| `//host/...` | `.Link_Url` as `https://host/...` | the browser |
| relative path | `.Link_Path` (`/` → `\`, query and fragment stripped) | `link_target_path` against the file's folder (`links.odin:853`, verified) → `link_activate`: text-ish files open as tabs, the rest is revealed, nothing runs |
| `file:///C:/...` | `.Link_Path`, absolute | same |
| `file://host/...`, a UNC result, `\\?\`, `\\.\` | **no resource**; plain text | — |
| `../x` | `.Link_Path`; `link_target_path` refuses `..` (`links.odin:874`, verified) | "Could not find …" (Q4) |
| `javascript:`, `vbscript:`, `data:`, other schemes | no resource | — |

A cross-file link's fragment is ignored in v1.

**H5**: in `md_block_links` (`markdown.odin:7434`, verified), for the shadow, `nwt:N` resolves to
`res[N]` before `link_whole`, so `Md_Link_Hit` carries the real target. Underline, hand cursor,
Ctrl+click (`main.odin:1411`), link context menu (`main.odin:2066`) and hover all read
`md_preview_link_at`, so they cannot disagree.

### 4.2 Images (local and `data:`)

`src` is **percent-decoded first** (so `%2F%2Fhost` cannot slip past), then classified. The local
rule is the prerequisite branch's producer, not a new one (review #1):

| `src` after decoding | Resource |
|---|---|
| relative path, or `file:///C:/...` | resolve with `link_target_path`; then **`path_readable_unprompted(abs)`** (from `fix/image-path-local`): true → `.Image_Local`; false → `.Image_Refused` |
| `//host/...` (scheme-relative) | `.Image_Remote` as `https://host/...` — **behind consent** |
| `file://host/...`, any UNC result, `\\?\`, `\\.\` | `.Image_Refused` — never read, never fetched |
| `data:image/...;base64,...` or percent-encoded | `.Image_Data` (≤ 8 MB, within `HTML_DATA_CAP`) |
| `https://host[:443]/...` | `.Image_Remote` (§6) |
| `http://...`, another port, an IP-literal/`localhost` host | `.Image_Refused` with its reason (§6.4) |
| no `src`, but `srcset` | the first `srcset` URL, then as above |

So opening a downloaded page in Read can never open an SMB connection or a device path: every
document-derived path goes through the one producer, and the remote forms wait for consent.

**H6**: in `md_embed_layout` (`markdown_images.odin:369`, verified), for the shadow, `nwt:N`
resolves through `res[N]` before the existing branches. Local images then take the existing path.

**The image job carries its source** (review #14): the worker today reads `job.key` as a file path
(`markdown_images.odin:101-108`, verified). The job gets a kind: `File` (path, as today), `Bytes`
(a `data:` payload already decoded from base64 on the worker, or downloaded bytes from §6). The
cache key is `res.hash` (64-bit hash of kind + URL/path/payload) plus the length, so `md_img_find`
(`:132`, a linear string compare, verified) never compares an 8 MB string.

**Decoding is restricted for the reader** (review #13): `image_decode` today calls
`CreateDecoderFromStream(stream, nil, 0, …)` (`image.odin:174`, verified), which picks any
registered codec. For every image the reader shows — local, `data:` and remote — the worker first
checks magic bytes (PNG `89 50 4E 47`, JPEG `FF D8 FF`, GIF `GIF87a`/`GIF89a`, WebP `RIFF....WEBP`)
and then calls `CreateDecoder` with that container's GUID and the Microsoft built-in vendor GUID.
Other bytes → "could not be shown". Markdown's image path keeps today's call (decision 4), via a
`formats` parameter whose zero value is today's behaviour.

**Tiny images are dropped** (review #14): lazy-load pages use 1×1 transparent `data:` GIFs with
`width`/`height`, and `md_image_size` honours `sw×sh` exactly (`markdown_images.odin:346-358`,
verified), so they would draw as large blank boxes. In the reader, an image whose natural size is
2×2 pixels or less gets zero height and no placeholder.

**Ownership** (review #2): `md_img_request` takes the owner from `md_img_owner(doc)` — the real tab
(`doc.html_out.owner`) for a shadow, `doc` otherwise. A shadow swap or free forgets nothing; the
real tab's `doc_close` forgets its images. So images stay Ready across a rebuild and never collapse
to their waiting height.

### 4.3 Anchors

`[label](#id)`. **H5** turns it into an `Md_Link_Hit` with a new field `anchor` (empty for every
Markdown link). The click branch at `main.odin:1411` calls `html_anchor_scroll(doc, id)`: look up
`anchors`, find the block (`md_block_at_byte`), move through `md_preview_scroll`
(`main.odin:3040`, verified) so the editor follows in Split. Unknown id → notice "No part of this
file is named #id." Ctrl+click, as every preview link.

### 4.4 Selection and copy

Unchanged code. Selection lives in `md_sel_*` on the shadow (`doc.odin:2763-2766`, verified); copy
is `md_preview_sel_text` (`markdown.odin:6451`). A swap clears the selection — but **no swap
happens while `md_sel_drag` is set** (§5.2).

### 4.5 Read-only

**H7**: `md_task_toggle_dispatch` (`markdown_containers.odin:2169`, verified) returns when
`doc.html_out != nil` **or `doc_reader(doc) == .Html`**. The second half matters: the palette route
acts on the caret's line of the document it is given (`:2180-2208`, verified), which for an HTML
tab in Split is the HTML source, and could rewrite a `- [ ]` that happens to be in it (review #19).
`md_preview_task_at` answers false for the shadow.

### 4.6 The hooks, all of them

Gate: `doc.html_out != nil`. Built from a grep of every Obsidian construct (§3.9).

| Hook | Where | For the shadow |
|---|---|---|
| H1 | `md_cont_inline` (`markdown_containers.odin:1823`) | return runs unchanged (keep the leading-space trim) |
| H2 | `md_split_bare_links` callers (`markdown.odin:4839`, `:4965`) | no bare-URL links |
| H3 | `md_split_cells` (`markdown.odin:805`, 5 callers) | split on unescaped `\|` only, then unescape |
| H4 | `md_fence_seed`, `md_fence_known` (`:3748`, `:3722`) | answer from `fences` |
| H5 | `md_block_links` (`:7434`) | `nwt:N` → `res[N]`; `#id` → anchor hit; `.Allow` span → allow hit (§6.5) |
| H6 | `md_embed_layout` (`markdown_images.odin:369`) | resource kinds, placeholders, tiny drop |
| H7 | `md_task_toggle_dispatch`, `md_preview_task_at` | refuse (also for the real HTML tab) |
| H8 | `Md_Link_Hit` | new fields `anchor`, `allow` |
| H9 | `md_cont_all_comment` call (`markdown_containers.odin:964`) | never blank a paragraph |
| — | `md_img_request` | owner from `md_img_owner(doc)` |
| — | `image_decode` | `formats` parameter (zero = today) |

---

## 5. Threading and the view wiring (`src/program`)

### 5.1 The shadow and its lifetime

```odin
Html_View :: struct {           // on the real tab: Document.html: ^Html_View
	shadow:     ^Document,      // current shadow; nil until the first build lands
	gen:        u64,            // bumped at every swap; part of Preview_Target validity
	built_rev:  u64,            // the tab's revision the current shadow came from
	partial:    bool,           // the current shadow is the first-open prefix
	remote_ok:  bool,           // §6.1
	seen:       map[u64]i64,    // resource hash -> first-seen time (§6.6 typing throttle)
	job:        Html_Job,       // worker state
}
Document.html_out: ^base.Html_Out   // set ONLY on a shadow; the hook gate
```

- **The side tables belong to the shadow** (review #7): `shadow.html_out` is built with it and freed
  with it. Hooks H4–H6 read `doc.html_out` from the `doc` they are given; there is no lookup from a
  shadow to its tab's state, and no window in which a hook reads the old tables against the new text.
- **Constructor** (review #4): `html_shadow_into(d: ^Document, out: ^base.Html_Out, prev: ^Document,
  tab: ^Document)` in `doc.odin`, on the **main thread**, in place (no by-value `Document`; HANDOFF
  §6eo records ~10 KB of code per by-value copy site). It does what `doc_from_content_into`
  (`doc.odin:3252-3268`, verified) does **minus `doc_type_resolve`**: that call reads
  `g_type_memory` (`filetype.odin:363-364`), which the main thread writes, and with the `.html`
  path the extension would make the shadow `.Html` (`:370-386`, verified). Instead it sets
  `file_type = .Markdown`, `type_src = .Default`, `path = clone(tab.path)`, takes `out.md` as the
  original (`pt_init`, O(1) over owned bytes), sets `html_out = out`, `html_out.owner = tab`, and
  `md_mode = tab.md_mode`. It starts no line index or lex index (H4 makes them unnecessary).
- **Revision and epoch carry** (review #6): `d.revision = prev.revision + 1` and
  `d.offset_epoch = prev.offset_epoch + 1` when there is a previous shadow, as `doc_reload` does
  (`doc.odin:4959-4972`, verified). So caches keyed by `rawptr(doc)` + revision (`g_md_fn`,
  `md_wiki_cache`) cannot hit on a new shadow allocated at a freed address — the ABA case
  `links.odin:534-543` documents.
- **Free**: `doc_close` (`doc.odin:3338`) frees `doc.html`: cancel and join the job, free a finished
  unmerged result, `doc_close(shadow)`, free `html_out`, free the box. One audited free site.
  `md_images_forget(tab)` (already called through `md_layout_reset(tab)`, `doc.odin:3400`) drops
  the images, because the tab is their owner.
- **Reload** (`doc.odin:4963-5008`, verified: `doc_close` then a fresh Document): `remote_ok` rides
  the existing `doc_reload_carry_take/put`; the shadow is rebuilt.
- **Type change** away from Html: the view turns off as for Markdown (`doc_type_set`,
  `filetype.odin:563`), and `doc.html` is freed.

### 5.2 One conversion path: the worker (review #10, reviewer's simplification taken)

| Work | Thread |
|---|---|
| Notice the shadow is stale (`built_rev != doc.revision`) | main, O(1) |
| **Every conversion**, any size | **worker** (one job per tab), over `base.pt_view(&doc.pt, stream = true)` (`piecetable.odin:320`, verified); 64 KB blocks; `cancel` polled per block; a refused read (`pt.fault`) ends it with `.Read_Fault` |
| **First open only** (no shadow yet): convert the first **64 KB** of source | main, inline, once. Open elements are closed at the cut; a last block says "Reading the rest of the file…". Bounded by O(1) tag checks and the cell buffer; budget ≤ 2 ms (§8.6). This is the only main-thread conversion, and it exists so no frame shows emptiness. |
| Build the shadow Document from a finished `Html_Out` | main, at the merge point (§5.1) |
| Layout, draw, hit-test | main, viewport-first, unchanged |

**Debounce.** A job starts `HTML_DEBOUNCE_MS` = **60 ms** after the last edit (Split typing), or at
once when the view opens or the file reloads. A running job is cancelled first. A 256 KB page
converts in ~2–4 ms on the worker, so Split shows the edit ~65 ms after the last keystroke. Larger
files show it when the job lands.

**The swap**, at the frame's one merge point:

1. **Deferred while `shadow.md_sel_drag` is set** (review #6: a swap mid-drag would reset the drag,
   and `main.odin:2720-2723` would then clear `mouse_down`, verified). The result waits; the job
   is not restarted.
2. Build the new shadow (§5.1), carrying revision and epoch.
3. **Keep the reader's place** (review #16):
   - If the old shadow was `partial` (first open, or session restore of a large tab), the place is
     re-derived from the tab: `src = doc.top` (whatever `md_sync_top` mirrored). The prefix clamp
     cannot lose the restored position.
   - Else `src = html_md_to_src(old, old.md_top.block)`, and `src` is shifted by the edit's byte
     delta if the edit lies before it. The new anchor is
     `{block = block containing html_src_to_md(new, src), px = old.md_top.px}` — **`px` is
     carried** when the block's source start is unchanged, so typing does not snap the preview to
     the top of the block; otherwise `px = 0`.
4. Clear the selection; bump `html.gen`; free the old shadow (main thread).

**Menu targets** (review #6): `Preview_Target` (`menu.odin:1141`, verified) gets `html_gen: u64`.
`menu_target_valid` (`menu.odin:1413-1418`, verified) refuses a Preview_Target whose `html_gen`
differs from the tab's `html.gen`. So a right-click before a swap and Copy after it says the
target moved instead of copying the wrong text.

**Incremental reparse is not built.** HTML state at an offset depends on everything before it. Full
reparse on the worker is inside the budgets; build checkpoints only if `htmlperftest` or real use
shows lag.

### 5.3 (merged into §5.2)

### 5.4 Which Document each call site gets

`md_pdoc(doc) -> ^Document`: the shadow for an HTML reader, else `doc`. **It copies
`doc.md_mode` to the shadow on every call** (review #19), so a hit-test in the same frame as Ctrl+M
cannot see a stale mode. In debug builds it asserts `md_pane_box(doc) == md_pane_box(shadow)`.
While a tab has no shadow yet (the first frame of first open runs the prefix inline, so this is only
the instant before it), `md_pdoc` returns `doc` and the preview paths early-out on
`doc_reader(doc) == .Html && doc.html.shadow == nil`.

- Reads or writes of `md_top`, `md_sel_*`, `md_max*`, `md_slot*`, md caches, `md_layout`, links,
  images, tasks, folds, preview text → **`md_pdoc(doc)`**.
- `doc.md_mode`, `doc.top`, `doc.md_sync_top`, caret, editor, chrome, menu `doc_gen` → **`doc`**.

Sites (grep at `ac52f62`): 34 in `main.odin`, 2 `commands.odin`, 1 `doc.odin`, 2 `drive.odin`,
1 `find.odin` (`md_sel_clear`, `:2675`), 4 `menu.odin`, and the preview scrollbar
(`main.odin:3025`, divides by `doc.pt.length`). The T3 brief lists each by name; the T3 review
checks each.

**Scroll sync through the map, with capped line starts** (review #3). `pt_line_start` has no bound
(`piecetable.odin:352-367`, verified); on a one-line 100 MB file it would scan to byte 0 through the
file source on every wheel tick. The sync uses `base.pt_line_start_cap(&doc.pt, x, RENDER_LINE_CAP)`
(`piecetable.odin:450`, verified), as `md_task_toggle_dispatch` already does
(`markdown_containers.odin:2191`, verified). When it is not exact, the editor top is the capped
floor (unverified that the editor accepts a `RENDER_LINE_CAP`-floor offset as a top in a wrapped
view — check in T3; if not, keep the editor where it is).

| Site | Today | HTML reader |
|---|---|---|
| editor → preview, `main.odin:1737` | `md_anchor_from_top(&c, doc.top)` | `md_anchor_from_top(&c, html_src_to_md(out, doc.top))` |
| preview → editor, `md_preview_scroll` (`main.odin:3040`) | `doc.top = md_anchor_top_byte(c, a)` | `doc.top = pt_line_start_cap(&doc.pt, html_md_to_src(out, md_anchor_top_byte(c, a)), RENDER_LINE_CAP)` |
| double-click sync, `md_split_click_sync` (`main.odin:2862`; the line start at `:2873`) | `pt_line_start(&doc.pt, blk)` | `pt_line_start_cap(&doc.pt, html_md_to_src(out, blk), RENDER_LINE_CAP)` |

These go through `md_sync_to_preview(doc, top)` / `md_sync_to_editor(doc, md_off)`, the identity for
Markdown. `md_sync_top` stays on the tab.

---

## 6. Remote images

### 6.1 The permission model — chosen

**A global Setting, Ask (default) / Load, plus a per-tab, per-session allowance that the placeholder
gives in one click.** No per-host list.

| Option | For | Against |
|---|---|---|
| Per image | finest | 30 clicks for 30 images; the first request already reveals the open |
| **Per document, this session** (chosen) | one decision per page, as mail clients do ("Download pictures" per message) | asks again next session — the safe default |
| Per host, remembered | fewer clicks | hidden, saved state that needs a screen to manage (principle 3) |
| Global switch only | simplest | no middle between never and always |

- **Ask**: a remote image is a placeholder. Clicking its action sets `doc.html.remote_ok` and loads
  every remote image in that tab. The action says so: **"Show all images from the internet in this
  file (N sites)"**, N = distinct hosts among the tab's remote resources (review #19; wording is Q7).
  It lasts until the tab closes, survives a reload, and is not saved in the session.
- **Load**: every HTML tab loads remote images as they come into view.
- Palette command **"Show Images from the Internet"** (`Html_Show_Remote_Images`, one row of the
  `[Command_Id]Command` table; enabled on an HTML tab in Split/Read with an un-allowed remote image).
- **In Ask, opening, switching views, scrolling and session restore never start a request.** A
  remote URL never leaves the resource table: no DNS, no TCP, no prefetch. Scheme-relative `//host`
  sources are remote and wait for consent (§4.2).
- The Markdown preview is unchanged ("Remote image not loaded", `markdown_images.odin:399-400`,
  verified; Q2).

### 6.2 The fetch

`platform/http.odin` gains `http_fetch`; `http_get` stays as it is for the update check.

```odin
Http_Request  :: struct {host, path: string, max_bytes, timeout_ms: int, cancel: ^bool}
Http_Hop      :: struct {status: int, res: Http_Result, location: string, body: []u8, peer_ok: bool}
// ONE network hop: connect, peer-address check, send, read. The only proc that touches WinHTTP.
http_hop  :: proc(r: Http_Request, allocator := context.allocator) -> Http_Hop
// The policy: host rules, redirects (each hop re-checked), size, deadline. Calls g_http_hop.
http_fetch :: proc(url: string, max_bytes, timeout_ms: int, cancel: ^bool, allocator := context.allocator) -> Http_Hop
g_http_hop := http_hop   // NEWTPAD_TESTS only: a mode may replace ONE HOP, never http_fetch (review #15)
```

| Property | Value |
|---|---|
| Scheme / port | **https, port 443 only**. `http://` and other ports are refused before any hop (so `https://localhost.:5001/` is refused by the port rule alone). |
| Host, before connect | ASCII after IDN → punycode (`IdnToAscii`, linked from `normaliz.lib`: the SDK's `kernel32.lib` does not list it; at run time `normaliz.dll` and `kernel32.dll` both resolve it to `kernelbase.dll` — verified at T7, §14.2). The rules below run on the IDN **result** (`１２７.０.０.１` → `127.0.0.1` is refused). `http_host_ok` (`http.odin:122`, verified), plus refuse: `localhost` and `localhost.`, any name ending `.localhost`, names with no dot, and **any host that parses as an IPv4 address in any form `inet_aton` accepts** (`127.1`, `0x7f.1`, `0177.0.0.1`, `2130706433`) or as IPv6. One pure classifier, `base.host_is_literal_or_local`, with a table test. |
| **Peer address, after connect** (review #11) | `WinHttpSetStatusCallback` for `WINHTTP_CALLBACK_STATUS_CONNECTED_TO_SERVER`; the callback receives the peer IP string. If it is loopback, unspecified, private (10/8, 172.16/12, 192.168/16), link-local (169.254/16, fe80::/10), CGNAT (100.64/10), ULA (fc00::/7), or an IPv4-mapped form of one of these, the callback closes the request handle, and the hop returns `.Network` with `peer_ok = false`. This runs **on every hop**, so DNS names that resolve inward (`nip.io`, rebinding) are caught where they connect. **Verified at T7** (§14.2): a listener on 127.0.0.1 that records every byte receives **none** — no request line over plain HTTP, no ClientHello over TLS — when the callback refuses; keep-alive is off so every hop makes its own connection and the callback fires on every hop, and a hop whose request went out with no callback is refused (fail closed). Same classifier as above, over parsed addresses. |
| Method, headers | GET; User-Agent `Newtpad` (`http.odin:81`, verified: no version, OS or id); `Accept: image/png,image/jpeg,image/gif,image/webp;q=0.9,*/*;q=0.1` — a constant |
| Cookies, auth, referrer | off (`WINHTTP_DISABLE_COOKIES`/`AUTHENTICATION` on the request handle, `http.odin:273`, verified); no Referer is ever set |
| Redirects | WinHTTP's off; followed by `http_fetch`, at most **3**, from `WINHTTP_QUERY_LOCATION`; each target re-checked by scheme, port, host rules and the peer check; https → http refused |
| Timeouts | 5,000 ms per WinHTTP phase; 15 s wall cap per image, checked between reads. One receive wait can run past the cap (§14.2), so the worst case is 15 + 5 s |
| Size | `HTML_IMG_NET_CAP` 8 MB inside the read loop (`Http_Sink`, `http.odin:95-114`) |
| Decode | §4.2's magic-byte allowlist and built-in Microsoft codecs only; `MD_IMG_DECODE_CAP` 64 MB |
| TLS, proxy | system certificate checks, never relaxed; system proxy as `http_get` |
| Session, workers | one WinHTTP session per net worker, reused; **2 net workers**, FIFO, created on the first allowed fetch |

### 6.3 Caches (every repeated fetch has one, each with eviction)

1. **Textures** — the existing `g_md_imgs`, owner = the real tab, LRU, 256 MB / 128 entries
   (`markdown_images.odin:34-35`, `:174-227`, verified).
2. **Downloaded bytes** — new, in memory, keyed by URL hash, LRU, **32 MB / 256 entries**, process
   lifetime. A texture evicted by scrolling, a second tab with the same page, or a rebuild decodes
   from here.
3. **Failures** — keyed by URL hash, **LRU, 512 entries** (review #12: no unbounded "for the
   process"). The placeholder says why and offers "Try again", which drops the entry and queues
   one fetch. No automatic retry.
4. Duplicate pending requests are joined by hash.

**Nothing is written to disk.** WinHTTP does not use the WinINet cache (checked at T7 on Windows 11
26300: a local fetch with `Cache-Control: max-age=86400` left `INetCache` at 283 files before and
after, none written during the run; not checked on other Windows versions).

### 6.4 Placeholder text

The existing embed-message block (`markdown_images.odin:421-432`, verified): same 14 px secondary
text as Markdown's placeholders, plus one link-coloured action span.

| State | Text | Action |
|---|---|---|
| Ask | Image from **{host}**: {alt, else file name} | " Show all images from the internet in this file (N sites)" |
| Waiting (typing throttle, §6.6) / loading | Loading image from {host}… | — |
| Failed / bad status / timeout | Could not load the image from {host}. | " Try again" |
| Too large | The image from {host} is too large to show. | — |
| Not an allowed format | The image from {host} could not be shown. | — |
| `http://` | Not loaded: {host} does not use a secure address. | — |
| other port, local host, IP literal, inward peer | Not loaded: {host} is on this computer or network. | — |
| UNC, device or refused local path | Not loaded: this image is on another computer. | — |
| `data:` too large | The image in this file is too large to show. | — |

Hosts are shown in punycode (review #19), so a look-alike Unicode host cannot pose as another.

### 6.5 One layout for the placeholder action

The action span is a span of the block's `Md_Layout`. Its rectangles come from `md_span_boxes` and
nowhere else (`markdown.odin:3524`; `md_link_at` `:3596`, verified). Style bit `.Allow`. H5 emits an
`Md_Link_Hit` with `allow = true`; `md_preview_allow_at(...)` returns the first allow hit under the
point, from `md_preview_link_at`'s hits. Consumers:

- hand cursor (the `main.odin:1351` chain);
- **plain click: press and release on the same allow span** (review #19). The press records the
  span's resource index; the release acts only if the same span is under the pointer;
- **Ctrl+click**: the Ctrl+click path (`main.odin:1411`, verified) checks `h.allow` before
  `frame_link_follow`, so an allow hit is never followed as a link (review #19);
- the driver's `layout` names `preview.allow[k]`.

### 6.6 Typing in Split does not fetch per keystroke (review #12)

With Load or `remote_ok`, typing `<img src="https://example.com/a.png">` would otherwise produce a
new resource per keystroke (`e.c`, `ex.co`, …), each a DNS lookup. Rule: a remote resource is
fetched when **its URL was in the shadow built from the tab's unedited bytes** (revision equal to
the last open, reload or save), **or** it has been present in every shadow for **1 s**
(`html.seen[hash]` = first-seen time; entries absent from the newest shadow are dropped from
`seen`). Until then the placeholder says "Loading image from {host}…".

### 6.7 Privacy notes (for HANDOFF and the Settings text)

- Allowing remote images tells each server your IP address, the time and — through the URL — that
  this file was opened. Tracking pixels exist for this. Hence Ask by default, per tab, not saved.
  This first-fetch leak after consent is accepted by design.
- Nothing else is sent: no cookies, referrer, file path or version.
- No document-derived path reaches SMB, WebDAV or a device without a user action (§4.2, and the
  prerequisite branch for Markdown).
- Links are never fetched; Ctrl+click hands the URL to the browser.

---

## 7. Where the code lives

| Layer | File | What |
|---|---|---|
| base | `md_escape.odin` | `md_escapable`, moved; the one producer |
| base | `html_tokenize.odin`, `html_entities.odin`, `html_reader.odin`, `html_reader_test.odin`, `html_fuzz.odin` | tokenizer, references, converter, maps, generator (like `lang_fuzz.odin:34`) |
| base | `host_rules.odin` (+ test) | `host_is_literal_or_local`, the IP-literal parser, the peer-address classifier |
| platform | `http.odin` | `http_hop`, `http_fetch`, `g_http_hop` |
| platform | `image.odin` | `formats` parameter: magic check + `CreateDecoder` with container and vendor GUIDs |
| program | `filetype.odin`, `highlight.odin` | `Reader_Kind`, `doc_reader`; the rows |
| program | `doc.odin` | `html_shadow_into`, `html_out` field, `doc_close` free |
| program | `html_view.odin` (new) | `Html_View`, job, swap, `md_pdoc`, maps, anchor scroll, permission, net workers, caches, throttle, `md_preview_allow_at` |
| program | `markdown*.odin` | H1–H9, image owner and job kinds |
| program | `main.odin`, `commands.odin`, `menu.odin`, `drive.odin`, `find.odin` | routing, sync sites, click paths, menu target gen |
| program | `settings.odin`, `settings_sheet.odin`, `app.odin` | `html_default`, `html_remote_images`, the row |
| ui | none | the placeholder is spans |

`renderer` is not touched.

---

## 8. Tests

Each test names the **sabotage** it must fail under; the implementer runs it, records the failing
output, restores.

### 8.1 `odin test src\base`

`html_reader_test.odin`:

| # | Case | Sabotage |
|---|---|---|
| 1 | `h1`–`h6`; heading with `<br>`; a 5,000-byte heading continues as a paragraph | `#` for every level; no heading cap |
| 2 | whitespace rules; `&nbsp;` kept | collapse U+00A0 |
| 3 | lists: `start=3`, 3 deep, implied `</li>` | no implied close |
| 4 | `<p>` closed by `<div>`, `<ul>`, `<table>` | no implied `</p>` |
| 5 | misnesting; formatting across `</p><p>`; not out of a cell | counters as a stack |
| 6 | script/style/template/svg/iframe/textarea dropped; `</script` in a JS string ends it | script as markup |
| 7 | references (named, numeric, hex, invalid, 0x80 → €, legacy in text vs href, unknown literal) | drop the 1252 remap |
| 8 | escaping every `base.md_escapable` byte; `%%G` paragraph present | skip `#` |
| 9 | `pre`: verbatim, first LF, 4-tick fence, info word; a 20,000-byte line kept whole | fixed 3-tick fence |
| 10 | tables: thead, th-row, none, align, 40 cols, ragged, `\|`, caption, block cell → layout, a 7,000-byte row → layout | always data table |
| 11 | `img` hoisting; alt with `]`/`\|`; sizes; every resource kind incl. `//host` → remote, `file://host` → refused, `%2F%2Fhost` → remote, `\\?\`/`\\.\` → refused | classify before percent-decoding |
| 12 | links: https, mailto, `//host`, relative with `%20`, `file:///`, `javascript:` → text, `#id`, label with `]`, **empty label dropped**, 3,000-byte label → 3 consecutive links, unclosed `<a>` closed by the next `<a>` | keep empty-label links |
| 13 | anchors: block id, inline id, `a name` | next block for an inline id |
| 14 | 1,000,000 nested `<div>`/`<ul>`: no crash, O(1) stack | recurse |
| 15 | 511 open `<div>` + 64K `</x>` and 64K `<dd>`: under 20 ms in debug | linear stack scan |
| 16 | 10 MB `title=`; 10 MB word | uncapped copy (memory assert) |
| 17 | 100,000 links × 8 KB hrefs: `str_bytes ≤ HTML_STR_CAP`, later links are text | no aggregate cap |
| 18 | unclosed `<!--`, unclosed `"`, EOF in a tag, stray `<`, `</>` | `<` + space as a tag |
| 19 | `smap` monotonic, covers 0, round-trips to the same block | table pairs at `</table>` |
| 20 | title rule | always emit |
| 21 | shadow never starts with `---`; **no line over 2,000 bytes except fence bodies and table rows (≤ 6,000)** | hr as `---` |
| 22 | caps → `truncated` + the notice last | ignore the cap |
| 23 | `cancel` mid-run → false within one block | never poll |
| 24 | scripts-only page → `scripted_empty` + its notice | — (assert the text) |

`host_rules_test.odin`: `localhost`, `localhost.`, `a.localhost`, `intranet`, `127.1`, `0x7f.1`,
`0177.0.0.1`, `2130706433`, `[::1]`, `::ffff:127.0.0.1`, `10.0.0.1`, `172.31.255.255`,
`100.64.0.1`, `169.254.1.1`, `fe80::1`, `fd00::1` all refused; `example.com`, `8.8.8.8`-as-peer
allowed. Sabotage: drop the octal/hex parse → `0x7f.1` passes.

`md_escape_test.odin`: the moved table equals the old list byte for byte (pasted from
`markdown.odin:2552` in the test). Sabotage: drop one byte.

### 8.2 Headless modes (set `NEWTPAD_SESSION_DIR`; each sets `FILE_TYPES[.Html].reader = .Html` until T9)

| Mode | Checks | Sabotage |
|---|---|---|
| `htmlreadertest` | 30 fixtures (hand-written + three saved real pages, `tests/html/`): per block, rendered text, **per-run style bits** and **block kind** (from `md_dump_for_test`, `markdown.odin:8108`) equal the fixture's hand-written expectation; `md_pane_box(doc) == md_pane_box(shadow)` in Split and Read at 3 sizes, including the frame Ctrl+M changes the mode; hostile corpus (§8.5) | remove H1 (`#tag`), H9 (`%%G`), or the per-call md_mode copy |
| `htmlshadowtest` | the shadow is `.Markdown` with `.html` path; constructor never reads `g_type_memory` (a counter); revision/epoch carried across 3 swaps; a new shadow at a reused address does not hit `g_md_fn`/`md_wiki_cache`; images stay Ready across 10 swaps with **zero new decodes**; `doc_close` frees everything (pointer nil, `md_images_bytes()` back to before) | owner = shadow (decodes > 0); resolve type in the constructor |
| `htmlviewtest` (T9) | opens in Write; Ctrl+M cycle; learning writes `html_default`, a `.md` follows `md_default`; restore keeps Read **and the position** of a large tab; reload keeps `remote_ok`; type change frees `doc.html` | learn into `md_default`; derive the swap place from the prefix's `md_top` |
| `htmlsynctest` | editor ↔ preview through the map; double-click sync; anchor scroll; on a **100 MB one-line** file, a wheel tick reads ≤ `RENDER_LINE_CAP` bytes of source (a read counter) | uncapped `pt_line_start` |
| `htmlswaptest` | a swap is deferred while `md_sel_drag` is set and lands after release; a Preview_Target from before a swap is refused after it; typing in Split keeps `md_top.px` | swap during a drag; no `html_gen` in the target |
| `htmllinktest` | link kinds; `..` refused; `javascript:` no hit; hover and click one producer; H7 refuses the palette task toggle on an HTML tab in Split | resolve `nwt:N` in the click path only |
| `htmlimagetest` | local image shows; `data:` PNG shows with 0 network events; 1×1 `data:` GIF with `width=600` draws nothing; a `data:` TIFF and a JPEG with a PNG header → "could not be shown"; `![](\\.\pipe\x)` and `//host/x.png` never reach the file worker (a counter) | decode with `CreateDecoderFromStream(nil)`; no tiny drop |
| `htmlremotetest` | **`g_http_hop` replaced** (the real `http_fetch` runs host rules, redirects, size and deadline): Ask → 0 hops on open, Read, scroll, restore; click → one hop per unique https URL, none for http/IP/`localhost.`/port 5001; second tab → 0 hops (bytes cache); 3 redirects ok, 4 refused, https→http refused, a redirect to `127.1` refused; a hop returning `peer_ok = false` → "on this computer or network"; 9 MB → too large; failure → "Try again" → exactly one hop; failure cache holds 512 and evicts the oldest; typing a URL char by char in Split with Load → 0 hops until 1 s stable; Load → hops without a click | auto-allow on open; skip the per-hop re-check; fetch per keystroke |
| `htmlplaceholdertest` (seam) | drawn action-span rectangle (from `md_dump`) vs `md_preview_allow_at`: 1 px inside each corner hits, 1 px outside misses; wrapped and unwrapped widths; Read and Split; 100 % and 150 %; press on the span + release elsewhere does nothing; Ctrl+click on it allows and follows no link | offset the hit by 1 px; act on press; let Ctrl+click reach `frame_link_follow` |

### 8.3 Suites that must stay green at every task

`mdtest`, `mdperftest` (within its headroom), `mdimagetest`, `httptest` (unchanged — `http_get` is
untouched), `filetypeseamtest`, `statusbartest`, `settingstest`, the sweep
(`tools/sweep.ps1 -Parity`), and **`parity:obsidian` 0 new, 0 fixed-but-ledgered** — decision 4's
proof, run at T1 (the `md_escapable` move), T3 (hooks), T5 (image path) and T9.

### 8.4 Fuzz mode `htmlfuzztest` (like `langfuzztest`, `test_modes.odin:21876`)

- 10,000 documents per run from a printed seed: every tag of §3.3, random attributes, every
  reference form, text from a pool with every `base.md_escapable` byte plus `%%`, `==`, `#tag`,
  `[[`, `]`, `|`, `` ` ``, `$$`; and mutations of the 30 fixtures.
- **The oracle is independent of the shadow text** (review #17): the converter also emits, from
  the HTML events and not from the Markdown it writes, an *intent stream* — per block its kind
  (paragraph, heading level, list item depth, quote depth, fence, table cell, image) and per run its
  text and style bits (bold, ital, strike, code, link, under, mark, sub, sup, kbd). The mode lays
  out the shadow headless and compares `md_dump`'s blocks and runs against the intent stream:
  **kind, text and style bits**.
- Also asserted: no crash, time per document in budget, valid UTF-8, no CR, line rules of §3.5,
  `smap` monotonic, every `nwt:N` valid, every `fences` entry is where the preview draws a fence.
- Sabotage: remove H1, stop escaping `|` in cells, or drop the outside-the-link bold rule — each
  must fail within the 10,000.

### 8.5 Hostile corpus (generated in `htmlreadertest`)

1,000,000 nested `<div>`; 1,000,000 unclosed `<b>`; 511 `<div>` + 64K `</x>`; a 50 MB `alt=`;
1,000,000 `&amp;`; 100,000 × 8 KB hrefs; a 100 MB one-line page; an unclosed `<!--` at byte 10;
100,000 anchors; a 2,000 × 40 table; a 1×10⁶-cell row. Each finishes in budget, with peak memory
inside §3.7's bound.

### 8.6 Perf mode `htmlperftest` (release budgets; debug × its measured `DEBUG_MULT`, as `mdperftest`)

| Measure | Budget |
|---|---|
| first-open prefix: 64 KB typical page, and 64 KB of §8.5's unmatched-tag input (main thread) | ≤ 2 ms each |
| worker: 256 KB page | ≤ 5 ms |
| worker throughput, 100 MB minified, **with `favor_size`** | ≥ 60 MB/s (amended at T7, §14) |
| Split keystroke → preview updated (200 KB page) | ≤ 100 ms wall; ≤ 1 ms main-thread work per frame over Markdown Split |
| swap on the main thread (constructor + place) | ≤ 2 ms (amended at T7, §14) |
| Read scroll frame, converted 10 MB page | inside `mdperftest`'s frame budget |
| release exe growth | ≤ 60 KB (61,440 bytes) |

---

## 9. Size budget — honest estimate and real levers

Precedent: Hearth batch 2 planned 16 KB and measured **+35.8 KB** (HANDOFF §6eg: "Release
2,388,480 bytes, +35,840 … the plan allowed 16 KB", verified), with no single cause. And HANDOFF
§6eo records ~10 KB of code per by-value `Document` copy site (verified). Revision 1's +45 KB was a
plan-style number; plans here have run at about 2×.

| Part | Naive (default optimisation) |
|---|---|
| tokenizer + converter + tables + fuzz-free paths | 30–40 KB |
| entity table (~260) | 4 KB |
| `http_hop`/`http_fetch`, host rules, status callback | 8–10 KB |
| net workers, caches, throttle | 5–7 KB |
| view wiring, swap, routing, hooks, menu gen | 10–14 KB |
| image formats, job kinds, setting row, command | 3–4 KB |
| **total** | **60–79 KB** |

So the honest naive range is **60–80 KB**: over budget. Plan to land under 60 KB with levers, in
this order:

1. **`@(optimization_mode = "favor_size")`** on every new procedure except the tokenizer's inner
   byte loop. Precedent (HANDOFF §6eo): favor_size on 35 cold procedures was the largest
   non-structural saving; the converter runs on a worker, so its speed budget (§8.6) has room.
   Expected −20 to −30 % of the new code.
2. **No by-value `Document` anywhere**: `html_shadow_into` builds in place; review rejects any
   `Document` return or copy.
3. **One table-builder path**: data and layout tables share the cell buffer and nested emitter.
4. **Drop features, in this order**, each with a test removed: the `<title>` H1 rule; `dl`/`q`;
   the entity table down to ~100 names (−2 KB); `srcset`; the second net worker (no size, simpler);
   `data:` images (base64 + job kind, ~2 KB).

**Stop rule.** After T2, build release with the base code referenced from a headless mode and
measure. If base alone is over **30 KB** with favor_size, stop and report with the linker-map diff
before T3. After T7, if the total is over **55 KB**, apply lever 4 in order until under, and report.

---

## 10. Out of scope

CSS (colours, fonts, `display`, `float`, `hidden`); JavaScript; forms; iframes; `<base href>`; video,
audio, canvas, SVG, MathML; image maps; `srcset`/`sizes` beyond the first URL; animation (first
frame); `data-src` lazy attributes; editing in Read; find in Read (off today, `find.odin:544`,
verified); printing; reader-mode extraction (Q6); the full entity table; remote images in the
Markdown preview (Q2); a disk cache; http images (Q3); non-443 ports; cookies; cross-file
fragments; incremental reparse; `.mht`; email HTML.

---

## 11. Implementation tasks

Every task builds, passes every existing suite and its own test, and **ships dark**: the Html row's
reader stays `.None` until T9, so no user path reaches new code before then. Review after every
task.

| # | Task | Files | Proved by |
|---|---|---|---|
| T1 | **Shared escaping, tokenizer, references** — move `md_escapable` to base and call it from `markdown.odin`; the tokenizer; the entity table | `base/md_escape.odin`, `base/html_tokenize.odin`, `base/html_entities.odin`, `markdown.odin`, tests | `odin test src\base` (escape table, 6, 7, 16, 18); `mdtest` and `parity:obsidian` 0 new |
| T2 | **Converter** — stack + `open_count`, implied ends, counters, tag map, per-construct line rules, cell buffer, data/layout tables, images, percent-decoded classification, links, anchors, fences, `smap`, caps, `cancel`, intent stream, scripted-empty; **size stop-rule measurement** | `base/html_reader.odin`, `base/host_rules.odin`, tests | `odin test src\base` (1–5, 8–15, 17, 19–24, host rules); size number in the report |
| T3 | **Shadow plumbing, dark** — `html_out` field, `html_shadow_into`, revision/epoch carry, image owner, `md_pdoc` with per-call mode copy, routing at every site, hooks H1–H4 + H9, capped sync helpers, `Reader_Kind`/`doc_reader` (Html row `.None`), synchronous build helper used only by tests | `doc.odin`, `filetype.odin`, `highlight.odin`, `html_view.odin`, `markdown*.odin`, `main.odin`, `commands.odin`, `menu.odin`, `drive.odin`, `find.odin` | `htmlshadowtest`, `htmlsynctest`, `htmlreadertest` (fixtures + geometry); `parity:obsidian` 0 new |
| T4 | **Fuzz and the oracle** — `htmlfuzztest` with the intent-stream comparison; hostile corpus | `base/html_fuzz.odin`, `test_modes.odin` | `htmlfuzztest` (and its three sabotages), `htmlreadertest` hostile corpus |
| T5 | **Links, anchors, images, read-only** — H5–H7, anchor scroll, job kinds and hashed keys, `data:` decode on the worker, magic-byte + built-in-codec decode for the reader, tiny-image drop, use of the prerequisite's `path_readable_unprompted` (rebase on `fix/image-path-local` first) | `markdown.odin`, `markdown_images.odin`, `markdown_containers.odin`, `platform/image.odin`, `html_view.odin`, `main.odin` | `htmllinktest`, `htmlimagetest`; `mdimagetest` and `parity:obsidian` unchanged |
| T6 | **The worker path** — job over `pt_view`, 60 ms debounce, cancel, first-open 64 KB prefix, swap at the merge point (drag deferral, place rules, px carry, partial re-derive), `html_gen` in `Preview_Target` | `html_view.odin`, `main.odin`, `menu.odin` | `htmlswaptest`, `htmlperftest` |
| T7 | **The fetch** — `http_hop` with the peer-address callback, `http_fetch` with host rules and redirects, `g_http_hop`, IDN, 2 net workers, bytes LRU, failure LRU | `platform/http.odin`, `base/host_rules.odin`, `html_view.odin` | `httptest` unchanged; `htmlremotetest` fetch-layer cases (hop faked, policy real) |
| T8 | **Consent and placeholders** — Setting row and key, `remote_ok` + reload carry, the command, placeholder states, `.Allow` span, `md_preview_allow_at`, press-release click, Ctrl+click handling, typing throttle, driver names | `settings*.odin`, `commands.odin`, `markdown.odin`, `markdown_images.odin`, `html_view.odin`, `main.odin`, `drive.odin` | `htmlremotetest` (all), `htmlplaceholdertest`, `settingstest` |
| T9 | **Ship** — Html row `reader = .Html`; `html_default` learning and apply; Remember-last-view text; full sweep with `-Parity`; release size before/after; HANDOFF §6 entry with privacy notes and carried findings; `docs/features.md` | `highlight.odin`, `settings.odin`, `app.odin`, `commands.odin`, `settings_sheet.odin`, `HANDOFF.md`, `docs/features.md` | `htmlviewtest`, the sweep, the size number |

---

## 12. Open questions for the owner (work proceeds on the default)

**Q1. A Settings row "HTML files open in"?** Recommendation: no; HTML learns its own default.
*Default: no row.*

**Q2. Remote images in the Markdown preview too?** It would close a parity row but changes Markdown
behaviour. *Default: HTML only.*

**Q3. `http://` images?** Recommendation: never fetched. *Default: refused, with a reason.*

**Q4. `../` links.** Markdown refuses a parent walk (`links.odin:874`); HTML sites use `../` a lot.
Recommendation: allow it in a later change, for both views. *Default: refused in this batch.*

**Q5. "Markdown view" menu title on an HTML tab.** Recommendation: rename to "Reading view" later.
*Default: no change.*

**Q6. Drop `nav`/`aside`/`footer` like a reader mode?** Recommendation: no; show everything.
*Default: shown.*

**Q7 (new, from review #19). The consent wording.** One click loads images from every site the
page names. Recommendation: **"Show all images from the internet in this file (N sites)"** on
every placeholder, so the scope is visible before the click. The alternative is a per-host action
("Show images from cdn.example.com"), which is more precise but adds a click per host and a
per-host state. *Default: the all-sites wording above.*

---

## 13. Risks

1. **The `md_pdoc` routing.** ~45 sites. A wrong one is an HTML-only off-by-a-document bug.
   Mitigation: the rule in §5.4, a named site list, the per-call geometry assert, a test per
   interaction.
2. **Markdown grammar drift.** A later change to the preview's inline or block grammar can break
   the round trip without touching HTML. Mitigation: `htmlfuzztest` (kind + text + style) in the
   sweep; `md_escapable` has one producer.
3. **Shadow lifetime** across swap, reload, type change and close — a use-after-free shape.
   Mitigation: one free site, the owner on the tab, pointer and counter checks in `htmlshadowtest`.
4. **The peer-address check depends on WinHTTP callback timing** (§6.2, unverified). If WinHTTP sends
   request bytes before the callback can abort, the check still stops the body being used but not
   the GET reaching the inward host. T7 must test this with a local server; if it fails, fall back
   to resolving with `GetAddrInfoW` first, refusing on any inward address, and accepting the
   rebinding window as a residual risk recorded in HANDOFF. **Closed at T7:** the callback runs
   before any byte is written (§14.2); no fallback, no rebinding window.
5. **Size.** The naive estimate is over budget; the levers in §9 are real but must be measured.
6. **Real pages may read poorly** (div soup). Decision 1's trade; Q6.
7. **WIC on untrusted bytes.** Narrowed to four built-in Microsoft codecs by magic bytes, behind
   consent for remote, on a worker, size-capped. The residual is the built-in codecs themselves.

---

## 14. Review response

Revision 1 was red-teamed (19 attacks). Each attack's evidence was checked in the code before it
was accepted. All 19 are accepted; none is rejected.

| # | Attack | Verdict | Evidence checked | Now covered in |
|---|---|---|---|---|
| 1 | UNC, `//host`, `file://host`, device paths reach SMB or block the image worker with no consent | **Accepted** | `link_target_path` accepts `\\` as absolute (`links.odin:858-863`); the image worker stats and reads with no `path_is_local` (`markdown_images.odin:101-108`); `link_stat` has the check (`links.odin:818`) | §4.1, §4.2 (percent-decode first; `//host` remote behind consent; `file://host`/UNC/`\\?\`/`\\.\` refused; the prerequisite branch's one producer), §6.7, tests 11, `htmlimagetest` |
| 2 | Image textures owned by the shadow are thrown away at every swap | **Accepted** | `owner = rawptr(doc)` (`markdown_images.odin:145`); `md_images_forget` by owner (`:238-243`); `md_layout_reset` from `doc_close` (`doc.odin:3400`) | §4.2 Ownership, §5.1, `htmlshadowtest` |
| 3 | Uncapped `pt_line_start` in the sync paths | **Accepted** | `pt_line_start` has no bound (`piecetable.odin:352-367`); `pt_line_start_cap` exists (`:450`) and is used at `markdown_containers.odin:2191` | §5.4, `htmlsynctest` |
| 4 | Building the shadow on a worker races `g_type_memory` and makes it `.Html` | **Accepted** | `doc_from_content_into` calls `doc_type_resolve(.Restored)` (`doc.odin:3268`); resolve reads the type memory and the extension (`filetype.odin:363-386`) | §5.1 Constructor (main thread, no resolution), §5.2, `htmlshadowtest` |
| 5 | `md_cont_all_comment` hides `%%` paragraphs; `%` cannot be escaped; `md_escapable` is file-private | **Accepted** | `markdown_containers.odin:964`, `:1971-1995`; `markdown.odin:2550-2552` (`@(private="file")`, no `%`) | §3 (`base/md_escape.odin`), §3.9 items 1 and 5, H9, tests 8, `htmlreadertest`, T1 |
| 6 | New shadows start at revision/epoch 0; menu targets validated against the tab; swap during a drag | **Accepted** | `menu_target_valid` uses the tab's gen and epoch (`menu.odin:1413-1418`) and writes `md_sel_*` (`:1472-1473`); `g_md_fn` and `md_wiki_cache` key on doc + revision (`markdown_containers.odin:2017`, `:2288`); `main.odin:2723` clears `mouse_down` unless `md_sel_drag` | §5.1 carry, §5.2 swap steps 1 and 4 and menu targets, `htmlswaptest` |
| 7 | Side tables unreachable from the shadow | **Accepted** | the hooks' procedures receive only the shadow `doc` (`md_fence_seed`, `md_block_links`, `md_embed_layout` signatures) | §1, §5.1 (`shadow.html_out`, gate `html_out != nil`) |
| 8 | Line-length promise vs constructs that cannot be soft-broken | **Accepted** | `md_line_at` caps at `RENDER_LINE_CAP` (`markdown.odin:834-840`); GFM rows, ATX headings, labels, code spans are one-line constructs | §3.5 table of per-construct rules, §3.2 (`<a>` closes `<a>`), §3.6 (6,000-byte rows → layout), test 21 restated |
| 9 | Empty-label links render literally | **Accepted** | `if rb > 0` (`markdown.odin:2342`) | §3.3 `a` row, test 12 |
| 10 | Main-thread inline path unbounded; borrowed constant | **Accepted** | `SEARCH_SYNC_MAX` bounds a memchr scan (`find.odin:36`) | §5.2 (worker is the only conversion path; 64 KB prefix on first open only), §3.2 `open_count`, §3.6 cell buffer, tests 15, §8.6 |
| 11 | Host rules bypassable (`localhost.`, `127.1`, hex/octal, inward DNS) | **Accepted** | `http_host_ok` checks characters only (`http.odin:122-133`) | §6.2 (literal parser, per-hop peer-address check, port 443 only), `host_rules_test`, `htmlremotetest`, risk 4 |
| 12 | Fetch per keystroke; failure cache unbounded | **Accepted** | follows from §5.3 of revision 1 (a new resource per edit) and "for the process" | §6.6 throttle, §6.3 failure LRU 512, `htmlremotetest` |
| 13 | WIC picks any installed codec | **Accepted** | `CreateDecoderFromStream(stream, nil, 0, &dec)` (`image.odin:174`) | §4.2 Decoding, §6.2, `htmlimagetest` |
| 14 | `data:`/remote don't fit the path-keyed worker; linear key compare; 1×1 spacers | **Accepted** | worker reads `job.key` as a path (`markdown_images.odin:101-108`); `md_img_find` compares strings (`:132-135`); `md_image_size` honours `sw×sh` (`:346-358`) | §4.2 job kinds, hashed keys, tiny drop; `htmlimagetest` |
| 15 | Plan not incremental; fake fetcher replaces the whole fetch; size optimistic | **Accepted** | precedent +35.8 KB vs 16 KB (HANDOFF §6eg); ~10 KB per by-value Document (§6eo) | §2.1 (row `.None` until T9), §11 (every task dark), §6.2 (`g_http_hop` replaces one hop), §9 |
| 16 | Restore position lost; px dropped while typing | **Accepted** | revision 1's swap formula used only `md_top.block` | §5.2 swap step 3, `htmlviewtest`, `htmlswaptest` |
| 17 | Fuzz oracle compares text against the same converter | **Accepted** | revision 1 §8.4 | §8.4 intent stream (kind + text + style), `htmlreadertest` hand-written expectations |
| 18 | No aggregate cap on resource strings | **Accepted** | revision 1 caps counts and per-string sizes only | §3.7 `HTML_STR_CAP` 16 MB, `HTML_DATA_CAP` 32 MB, peak-memory bound, unmerged result freed in `doc_close`, test 17 |
| 19 | Consent wording; Ctrl+click on the action; press/release; punycode; empty scripted page; md_mode per call; H7 on the real doc | **Accepted** | Ctrl+click path `main.odin:1411` follows any hit; palette task route acts on the caret line of the given doc (`markdown_containers.odin:2180-2208`) | §6.1 + Q7, §6.4, §6.5, §3.10, §5.4, §4.5 |

### 14.1 Budgets amended (owner decision, at T7)

Two §8.6 budgets were measured at T6 and missed. The owner changed the budgets, not the design:

- **Worker throughput: ≥ 100 MB/s → ≥ 60 MB/s.** Measured 72 MB/s on the 100 MB minified page in
  the optimized build. `favor_size` on the converter stays (§9 lever 1); the size budget is the
  harder limit.
- **Swap frame: ≤ 0.5 ms → ≤ 2 ms.** Measured 0.78–1.27 ms (constructor + place). The rule that
  every anchor producer ends in `md_scroll_clamp` stays.

`htmlperftest` gates on the new numbers.

### 14.2 T7 findings (the fetch)

- **The peer check runs before any byte is sent (risk 4: closed).** WinHTTP calls the status
  callback with `CONNECTED_TO_SERVER` after the TCP connect and before it writes to the socket.
  `htmlremotetest` binds a listener on 127.0.0.1 and points a test-only hop at it: with the check
  on, the listener accepts the connection and receives 0 bytes over plain HTTP and 0 over TLS (no
  ClientHello). With the check removed it receives 168 and 156 bytes. So the `GetAddrInfoW`
  fallback is not needed, and there is no DNS-rebinding window: the address checked is the address
  connected to, on every hop.
- **Keep-alive is off** (`WINHTTP_DISABLE_KEEP_ALIVE`): a reused connection would make no
  callback. Each hop costs its own TCP and TLS handshake. A request that went out with no callback
  is refused.
- **One request sends exactly** `GET <path> HTTP/1.1`, `Connection: Close`, the fixed `Accept`,
  `User-Agent: Newtpad`, `Host` — recorded from the wire by the listener.
- **`WinHttpReadData` in synchronous mode waits to fill its buffer** (measured: a server sending a
  byte per 100 ms held one read for the whole body). The hop asks `WinHttpQueryDataAvailable` first
  and reads only that. Setting `WINHTTP_OPTION_RECEIVE_TIMEOUT` mid-response did not shorten a
  wait already set, so one receive phase can run past the wall cap.
- **Interface, as built:** `http_fetch(url, max_bytes, timeout_ms, cancel, session, allocator)`;
  `Http_Request` carries `phase_ms`, `deadline` and `session`; `Http_Hop` adds `refused`
  (`Not_Https`, `Local`, `Redirects`, `Bad_Url`: the placeholder's reason) and `hops`. A test may
  replace `plat.g_http_hop` (test builds only); a test-only `http_hop_test` reaches another port,
  plain HTTP, or the check off, for the listener only.
- **The typing throttle is `base.Html_Seen`** (pure, the clock a parameter). T7 has the logic and
  its tests; wiring it into the swap is T8.
- **Open for T8 (needs a decision):** an `Image_Remote` resource's `url` is the
  **percent-decoded** form (§4.2 classifies after decoding). The fetch re-encodes only bytes
  outside printable ASCII, so `%25`, `%2F`, `%3F`, `%23` in a source URL reach the server as `%`,
  `/`, `?`, `#`. The fetch should be given the raw URL (with the decoded one kept for the rules).
- **Open (needs a decision): a proxy.** Behind the system proxy the connected address is the
  proxy's. A proxy on a private address (the usual corporate case) therefore refuses every image;
  a public proxy is checked instead of the image host. Fail-closed both ways, as built.
- **Size (§9 stop rule).** T7 ships dark, so the release links almost none of it: +512 bytes over
  T6 (the image worker's bytes-job branch). With a temporary, uncommitted probe that calls
  everything T8 will (`html_net_image`, merge, retry, state, pending, the throttle), it links
  **+24,064 bytes** over T6 (the worker with the inlined fetch, hop, URL split and join is 12.3 KB;
  the callback with the inlined address classifier 2.4 KB). §9 estimated 13–17 KB. Release sizes:
  main at 10e32e6 2,500,608; T6 (ef81cc5) 2,578,944 (+78,336); T7 2,579,456; T7 linked 2,603,008
  (+102,400 over main). The stop rule's 55 KB is passed already at T6; lever 4 cannot close a
  gap of this size, so the decision is the owner's.

### 14.3 T6 review fixes (at T8)

- **A refused read is retried.** A job whose view faulted (`.Read_Fault`) is swapped in, so the
  page shows what was read and its notice, but the shadow stays stale: a new job starts after
  1 s, then 2, 4, 8 s, with no edit. `doc_fault_pending` cannot see a view's fault.
- **Edits on both sides of the place** (one edit over it, Replace All, a line-ending change, two
  edits in one debounce) carry nothing: the place is re-derived from the editor, which did not
  move. Before, the preview jumped to the span's start (the top of the file for a line ending).
- **The frame loop wakes every 25 ms while a job runs**, not every 5 ms. A result lands at most
  25 ms late.
- **A job that has run for the debounce (60 ms) is not cancelled** by a newer edit. It lands,
  and the next job follows. So a file appended to faster than it converts still shows more than
  its prefix. Residual: typing faster than one key per 60 ms with no pause still cancels each
  young job; the page updates at the first pause, as before.
- **`html_view_wait_ms` has `html_view_frame`'s gate**, so a tab whose type has no HTML reader
  never wakes the loop.
- **Folds are not carried, because a shadow cannot hold one.** A fold is a callout title
  (`> [!type]-`), and the converter escapes `[`, `]`, `!` and `-` in every text run, so
  `[!note]-` in a page is text (`htmlswaptest`, "folds"; the sabotage that stops escaping those
  four bytes makes two callout titles appear). The swap therefore has no fold to lose. If the
  converter ever writes callouts (`<details>`?), carry the flips md → src → shift → md then.
- A swap also waits while the preview's scrollbar thumb is dragged, as during a selection drag.

### 14.4 T8 as built (consent, placeholders, the fetch wired)

- **The gate.** `html_remote_embed` (`html_view.odin`) is the only caller of `html_net_image`,
  so the only way into the network. It runs for a remote image's block in the layout, and asks
  only when the tab is allowed (`remote_ok`, or the Setting is Load) **and** the typing throttle
  says the URL may go. In Ask nothing is queued and no worker thread is made: `htmlremotetest`
  counts queued fetches, threads started and hops, all 0, over open, Split, Read and a second open
  as a restore makes it.
- **The raw URL is fetched (closes §14.2's open item).** `Html_Res.fetch` keeps an
  `Image_Remote`'s URL as written (`//host/…` gets `https:` in front); `url` stays the decoded form
  the rules classified. A source written with an encoded scheme (`%2F%2Fhost/…`) has no raw URL
  to give, and its decoded one is fetched. `http_fetch` runs every host rule on what it is given,
  so this widens nothing.
- **Consent per tab, for the session.** `remote_ok` lives on the tab's `Html_View`: never saved,
  kept across a reload of the file (`Reload_Carry.remote_ok`, as §6.1 says), and dropped with the
  view when the type stops being HTML. Setting Ask → Load applies to open tabs on the next frame
  (`g_md_img_gen`).
- **`Md_Link_Hit.action`** (`.Allow`, `.Retry`), not §6.5's `allow: bool`: "Try again" is the same
  kind of span, and it is never a link either.
- **The click.** `html_action_frame` runs in the main loop **before** the read-only swallow
  (`frame_preview_select`), which eats every press over the Read pane; it takes the press itself
  and latches it, and the swallow keeps the held button while the latch is on. A press on the
  action does nothing until the release, and the release acts only over the same action. A
  Ctrl+click acts on the press. `htmlplaceholdertest` checks the proc and the geometry;
  `tools/drive/htmlconsenttest.py` checks the real loop (the first wiring put the call after the
  swallow, and only the driven test could see that).
- **Stopping.** When the last reader tab closes, queued fetches are dropped and running ones are
  cancelled (an epoch and a per-worker flag; `http_fetch` polls the flag). At exit `html_net_stop`
  joins the workers for at most 1.5 s, inside the 10 s teardown watchdog; a worker still inside
  one blocking WinHTTP phase is ended by the hard exit (HANDOFF §6es).
- **The frame loop** wakes every 100 ms while a download is out, and once when the throttle's
  next URL may go.
- **The Settings row is hidden while no file type has the HTML reader** (dark until T9), so the
  product never shows a choice that nothing reads. `settingstest` checks both sides.
- **Proxy: fail-closed, as built.** The peer check runs on the address WinHTTP connects to. Behind
  a system proxy that is the proxy's: one on a private address (the usual company network)
  refuses every image ("Could not load the image from {host}. Try again"); a public proxy is
  checked instead of the image host. No proxy-specific code. Changing this needs an owner
  decision.
- **A wrapped line's last space** is part of the action's box (the shaper gives it its width), so
  the action can be clicked on the space after its last word at a wrap. Links behave the same.