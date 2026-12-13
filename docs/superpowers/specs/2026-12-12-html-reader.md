# HTML reader view — design spec

Date 2026-12-12. Base: `main` at `ac52f62` (v0.132.0). Branch `feat/html-reader`.
Status: design only. No product code is in this commit.

Citations are `file:line` at `ac52f62`. Each claim about existing code is marked
**(verified)** when I read the lines, or **(unverified)** when I did not. Read the code
before you rely on an unverified claim.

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

## 1. The model in one paragraph

The HTML source is **converted to a Markdown text** (the *shadow*), and the shadow is shown by the
existing Markdown preview, running unchanged over a second, hidden `Document`. A pure converter in
`src/base` reads the HTML and writes the shadow plus four side tables: a **source map** (HTML offset
↔ shadow offset), the **anchors** (`id` → shadow offset), the **resources** (every link target and
image source, referred to from the shadow by a short token), and the **fences** (where each code
block starts and ends in the shadow). The Markdown code gets a small set of hooks, each gated on a
new `Document` field that a Markdown document never sets. That gate is what keeps decision 4: with
the gate off, every hooked procedure runs the code it runs today.

### 1.1 Why a shadow Markdown text, and not a new block producer

The Markdown preview has **no separate block model** to feed. It lays out straight from the source
bytes of the document it is given: `md_layout_build` reads lines through `md_line_at`
(`markdown.odin:834`, verified), blocks are keyed by their start byte, selection positions
(`Md_Pos`) and the scroll anchor (`Md_Anchor`) name source bytes, and the caches key on
`doc.revision` (`doc.odin:2754-2822`, verified). To "render through the same block model" there are
two ways:

| | A. Shadow Markdown in a hidden Document | B. A new producer of `Md_Layout` from an HTML tree |
|---|---|---|
| Code reused | all of layout, draw, selection, copy, links, images, scroll, column control | the draw only |
| New code | converter (~1.5k lines, pure) + hooks (~150 lines) | converter + a second layout path + selection/scroll over a new position type |
| Risk to decision 4 | hooks are gated; parity run proves it | high: layout code is shared and must branch |
| Risk to the reader | Markdown grammar quirks (§3.9) | none from Markdown |
| Size | fits 60 KB (§9) | does not |

**A is chosen.** Its one real risk is that `md_inline` is not CommonMark, so the converter must
write text that `md_inline` reads back exactly. §3.9 lists every quirk found, and the fuzz mode
(§8.4) checks the round trip on every run.

### 1.2 Why a hidden Document, and not a second piece tree on the same one

Every Markdown procedure takes `doc: ^Document` and reads more than the text: `doc.revision`,
`doc.offset_epoch`, `doc_lexer(doc)` for fence state (`md_fence_lexing`, `markdown.odin:3742`,
verified), `doc_is_file_backed`, the lex index. A second tree on the same Document means changing
~70 `doc.pt` reads and ~50 revision/epoch reads across `markdown.odin` and
`markdown_containers.odin` (counted with grep). A hidden Document has all of that for free.

What the hidden Document must NOT be asked is **chrome geometry**, because the real tab owns the
chrome. I checked what the preview's pane geometry reads: `md_pane_box` (`markdown.odin:5304`)
reads `doc.kind` and `doc.md_mode`, and calls `doc_editor_right` (`doc.odin:448`, reads
`doc.md_mode`) and `doc_content_box` (`doc.odin:1110`, reads nothing from `doc`) — all verified.
So the geometry is identical if the shadow's `md_mode` equals the real tab's. §5.3 makes that one
copy at one point per frame, and a debug assert compares `md_pane_box(doc)` with
`md_pane_box(shadow)` every frame.

---

## 2. Views, types and settings

### 2.1 The type decides; `filetype.odin` is the only place that decides

`.html`, `.htm`, `.xhtml` already map to `File_Type.Html` (`filetype.odin:180-182`, verified). The
`.Html` row (`highlight.odin:266`, verified) has `markdown = false` today, so `doc_can_markdown`
(`doc.odin:606`) refuses Ctrl+M on it.

Changes:

- `Type_Info` gets `reader: Reader_Kind` with `Reader_Kind :: enum u8 {None, Markdown, Html}`.
  The `markdown: bool` field is replaced by it. The Markdown row is `.Markdown`, the Html row
  `.Html`, every other row `.None` (zero).
- One reader in `filetype.odin`: `doc_reader(doc) -> Reader_Kind`. An untitled buffer whose type is
  not Html answers `.Markdown` (today's "untitled allows every view" rule,
  `doc_is_markdownish`, `filetype.odin:620`, verified). `doc_is_markdownish` becomes
  `doc_reader(doc) != .None`. `doc_type_view_blocks` (`filetype.odin:442`) and `doc_type_set`
  (`filetype.odin:581`) read `reader != .None` where they read `markdown` today.
- `filetypeseamtest` (unverified name of what it asserts) must still pass: no consumer outside
  `filetype.odin` compares a type to `.Html` to choose the reader.

So a sniffed HTML (a `.txt` whose content sniffs as HTML) can enter Split/Read by Ctrl+M, and a
guess never changes the view by itself (`app_apply_view_defaults`, `app.odin:358`, verified).

### 2.2 The family default: a separate, learned `html_default`

`md_default` is one family default learned by Ctrl+M (`commands.odin:1885`, verified) and applied
on a fresh open (`app.odin:373`, verified). If HTML shared it, a user who reads Markdown in Read
would get every `.html` opened in Read, which breaks decision 2 ("opens in Write").

- `Settings.html_default: Md_Mode`, zero = `.Off` = Write. Key `html_default` in `settings.txt`,
  range-checked like `md_default` (`settings.odin:398`).
- Learned on the same terms as `md_default`: `remember_views` on, and `type_src == .Extension`.
  The learning site in `commands.odin:1885` writes `html_default` when `doc_reader(doc) == .Html`,
  else `md_default`.
- Applied in `app_apply_view_defaults` (`app.odin:358`): `md_mode = html_default` for an Html
  reader, `md_default` otherwise.
- **No Settings row** (principle 3). The "Remember last view" description changes from "a Markdown
  or CSV file" to "a Markdown, HTML or CSV file". See open question Q1.

### 2.3 The footer, the menu, Ctrl+M

No new code. The footer's Write · Split · Read switch is shown whenever `doc_can_markdown(doc)`
(`footer.odin:410`, verified), Ctrl+M is `Toggle_Preview` (`commands.odin:607`, verified), and the
View menu's Markdown view submenu is gated the same way (`menu.odin:876`, `menu.odin:2183`,
verified). The submenu title still reads "Markdown view" on an HTML tab. See Q5.

### 2.4 The remote-images Setting

One new setting, **General ▸ "Images from the internet"**, segmented **Ask** (default) / **Load**.
Key `html_remote_images 0|1`. Description: "For HTML files in Read and Split. Ask shows a box you
can click instead of each image." The model is in §6.1.

---

## 3. Parsing and conversion (`src/base`, pure)

Three files, all pure, all reachable by `odin test src\base`:

- `base/html_tokenize.odin` — the tokenizer and character references.
- `base/html_entities.odin` — the named-reference table (a sorted `[]struct{name: string, cp: [2]rune}`).
- `base/html_reader.odin` — the converter. Entry point:

```odin
Html_Out :: struct {
	md:        [dynamic]u8,          // the shadow Markdown, UTF-8, LF only
	smap:      [dynamic]Html_Map,    // sorted by both fields, §3.8
	anchors:   map[string]u32,       // id -> shadow offset of its block
	res:       [dynamic]Html_Res,    // index = the N in a `nwt:N` token
	fences:    [dynamic]Html_Fence,  // [start, end) in the shadow, + info word
	title:     string,
	truncated: Html_Trunc,           // .None / .Source_Cap / .Output_Cap / .Read_Fault
}
Html_Map   :: struct {src, md: u32}
Html_Res   :: struct {kind: Html_Res_Kind, url: string, host: string, alt: string, w, h: u16}
Html_Res_Kind :: enum u8 {Link_Url, Link_Path, Image_Local, Image_Remote, Image_Data, Image_Insecure, Image_Local_Host}
Html_Fence :: struct {start, end: u32, info: string}

// `src` is read through `read` in blocks, so a worker can stream a 100 MB file
// through pt_view without one 100 MB copy. `cancel` is polled once per block.
html_to_md :: proc(read: Html_Reader_Source, limits: Html_Limits, cancel: ^bool, out: ^Html_Out) -> bool
```

The converter is **streaming and iterative**: one pass, one explicit stack, no recursion anywhere
(hostile nesting cannot overflow the thread stack).

### 3.1 Tokenizer

A forgiving tokenizer modelled on the HTML Living Standard's tokenizer states, cut down to what a
reader needs. It never fails; every byte sequence produces some token stream.

| Input | Token |
|---|---|
| `<` + ASCII letter | start tag. Name = letters/digits/`-` up to whitespace, `/` or `>`, lowercased ASCII. |
| `</` + ASCII letter | end tag (attributes parsed and thrown away). |
| `</` + `>` | nothing (dropped, as the standard does). |
| `</` + other | bogus comment to the next `>`. |
| `<!--` | comment to the next `-->`. **Unclosed: to end of file** (the standard's rule). |
| `<!DOCTYPE`, `<!` other, `<?` | bogus comment to the next `>`. `<!ENTITY` is never expanded: there is no DTD processing, so XML-style entity bombs cannot exist. |
| `<![CDATA[` | bogus comment to `>` (we have no foreign content, §3.3). |
| `<` + anything else | the text `<`. A stray `<` is text. |
| `&...` | a character reference, §3.4. In text and in attribute values. |
| EOF inside a tag | the tag is dropped. |

Attributes: `name`, `name=value`, `name="value"`, `name='value'`. An unterminated quoted value runs
to end of file (the standard's rule; a truncated file shows what came before it). The tokenizer
scans every attribute but **stores only the whitelisted ones** — `href src srcset alt title id name
start type checked class align width height` — and each stored value is capped (§3.7). A duplicate
attribute keeps the first (the standard's rule).

Raw-text elements: after `<script>`, `<style>`, `<textarea>`, `<title>`, `<xmp>`, `<iframe>`,
`<noembed>`, `<noframes>` the tokenizer skips to the matching `</name` (ASCII case-insensitive)
followed by whitespace, `/` or `>`. Inside `<title>` and `<textarea>` references are decoded
(RCDATA); in the others they are not. `<plaintext>` makes the rest of the file text.
`<noscript>` is **not** raw text: we are a user agent with scripting off, so its content is
markup and is shown (§3.3).

Input bytes: the editor has already decoded the file to UTF-8 (`encoding.odin`), so the converter
sees UTF-8. `<meta charset>` is ignored: the decoded text is the truth, and a wrong guess is fixed
the same way as in Write (the footer's Encoding ▸ Reopen with). Invalid UTF-8 and U+0000 become
U+FFFD. CR and CRLF become LF.

### 3.2 Tree-less conversion with an open-element stack

No DOM is built. The converter keeps:

- `stack: [HTML_MAX_DEPTH]Html_Open` — the open elements, each with its kind (§3.3), the inline
  state at the time it opened, and its shadow offset.
- inline counters `bold, ital, strike, under, mark, sub, sup, kbd, code: u8` (saturate at 64).
- the current **paragraph builder** (inline text with Markdown inline syntax, §3.5).
- the **container path**: the list / list item / blockquote nesting that becomes line prefixes.
- the **table builder** when inside a `<table>` (§3.6).

Rules (a simplified "tree construction" — the standard's insertion modes reduced to what changes
the output):

- **Implied end tags.** A block start tag (§3.3 "block" and "container" rows) closes an open `<p>`.
  `<li>` closes an open `<li>` up to the nearest list. `<dt>`/`<dd>` close an open `<dt>`/`<dd>` up
  to the nearest `<dl>`. `<tr>` closes an open `<td>`/`<th>`/`<tr>`. `<td>`/`<th>` close an open
  cell. `<h1>`–`<h6>` close an open heading. `<option>` content is dropped anyway.
- **An end tag** pops the stack down to the nearest open element of that name, closing everything
  above it. An end tag with no matching open element is ignored. `</p>` with no open `<p>` emits an
  empty paragraph break (the standard inserts an empty `<p>`; it renders as nothing).
- **Inline formatting is counters, not stack entries.** `<b>` increments `bold`, `</b>` decrements
  it if it is above zero. So misnesting such as `<b><i>x</b>y</i>` gives *x* bold+italic and *y*
  italic, which is what the standard's adoption agency gives. Counters **persist across block
  boundaries** (the standard reconstructs active formatting elements in the next block:
  `<p><b>a</p><p>b` renders *b* bold in a browser) and are **saved and restored at table cells and
  captions** (the standard's formatting markers), so formatting never leaks out of a cell.
- **Void elements** (`area base br col embed hr img input link meta source track wbr`) never go on
  the stack. A self-closing `/>` on a non-void element is ignored (the standard's rule).
- **Depth limit.** Past `HTML_MAX_DEPTH` (512) open elements, a start tag of a non-void element is
  not pushed; an `overflow` counter goes up, and the next end tags of any name take it down first.
  Text is still emitted. So a million nested `<div>`s costs one counter, not a stack.
- **Rendered nesting limit.** Lists and blockquotes become Markdown containers, and the preview
  draws at most `MD_MAX_NEST` (8) levels (`markdown_containers.odin:39`, verified). Deeper
  containers add no prefix: their content continues at the eighth level. Tables nest at most 4
  deep; a deeper table is flattened to text (§3.6).

### 3.3 Tag map

"Block" = flushes the paragraph before and after, no markup of its own. "Transparent inline" =
its tags are ignored, its text flows. "Dropped" = the element and everything inside it is skipped.

| Tags | Becomes |
|---|---|
| `h1`–`h6` | ATX heading `#`…`######` + inline text. A `<br>` inside is a space. |
| `p` | paragraph |
| `br` | `<br>` in the shadow — the preview's whitelist turns it into a line break (`md_html_toggle`, `markdown.odin:2482-2497`, verified). Two in a row stay two. |
| `hr` | `***` on its own line (never `---`: see §3.9, front matter and setext). |
| `ul`, `ol` (`start=`), `menu` | list container; `ol` numbers from `start` (default 1), counted by the converter. |
| `li` | list item `- ` or `N. `; content indented to the item's content column. A `<li>` outside a list is a `- ` item of an implied list. |
| `li` whose first content is `<input type=checkbox [checked]>` | task item `- [ ] ` / `- [x] ` — drawn, never toggleable (§4.5). |
| `blockquote` | `> ` container |
| `pre` | fenced code block. Content verbatim after reference decoding; tags inside are ignored except `<br>` (a newline); the first LF right after `<pre>` is dropped (the standard's rule). Fence = backticks, length `max(3, longest backtick run inside + 1)`. Info word from `class="language-X"` or `lang-X` on the `<pre>` or on a `<code>` that is its first child; `md_fence_lexer` (`markdown.odin:2563`) then colours it through `file_type_for_ext`, as it does a Markdown fence. |
| `code`, `tt`, `samp` | inline code span. Backtick run length `k+1`, where `k` is the longest run inside; one space of padding when the content starts or ends with a backtick. Tags inside are ignored (text kept). |
| `b`, `strong` | bold. `i`, `em`, `cite`, `dfn`, `var`, `address`(inline use) → italic. `s`, `strike`, `del` → strike. `u`, `ins` → `<u>`. `mark` → `<mark>`. `sub`, `sup`, `kbd` → `<sub>` `<sup>` `<kbd>` (all on the preview's whitelist, verified at `markdown.odin:2495`). |
| `q` | text wrapped in “ ” |
| `a href=` | link, §4.1. `a name=` / `a id=` → anchor, §4.3. |
| `img` | image block, §3.5 and §6 |
| `picture` | transparent; its `<img>` is used, `<source>` ignored |
| `table` and children | §3.6 |
| `dl` / `dt` / `dd` | `dt` → a paragraph in bold; `dd` → a plain paragraph after it. No indent: the preview has no definition list and this costs nothing. |
| `div section article main header footer nav aside figure figcaption details summary center fieldset legend hgroup search body html form` | block (transparent) |
| `span font abbr small big time label data bdi bdo ruby rb rt rp wbr output button meter progress` | transparent inline (`wbr` emits nothing) |
| `noscript` | transparent: scripting is off, so its content is what a browser with scripts off shows |
| `object` | transparent: its content is the fallback for a plugin we will never run |
| `input` (other than the task case), `select`, `option`, `optgroup`, `datalist` | dropped (forms are out of scope; a `<select>`'s options as text are noise) |
| `head` (and `meta link base style script` inside it) | dropped, except `title` |
| `title` | the document title. Emitted as an H1 at the top of the shadow **unless** the first block of the body is a heading with the same text (ASCII case-insensitive, whitespace-collapsed). Decided at the end of conversion; the map is built with a bias so no offset moves. |
| `script style template iframe noembed noframes textarea svg math canvas video audio embed applet frameset frame dialog` | dropped with their content. `svg` and `math` are dropped because their text (`<title>`, `<mi>`) is not readable on its own. `dialog` is closed by default. |
| any unknown tag (custom elements, `<o:p>`, typos) | transparent inline if its name is in `html_is_inline` (`base/html_format.odin:98`, verified, reused), else block |
| comments, doctype, processing instructions | dropped |
| `base href=` | **ignored.** Links resolve against the file's folder only (§4.1). |

### 3.4 Character references

- Numeric `&#123;` / `&#x7B;`: decoded. 0, surrogates and values above U+10FFFF → U+FFFD. 0x80–0x9F
  are remapped through the Windows-1252 table (the standard's rule). More than 8 digits → U+FFFD
  after consuming the digits. A missing `;` is accepted.
- Named: a table of **~260 names** — all of Latin-1 (`nbsp` … `yuml`), the HTML 4 symbols and Greek
  letters (`alpha` … `omega`, `Alpha` … `Omega`), arrows, math basics (`le ge ne minus times
  divide plusmn sum prod infin`), typography (`mdash ndash hellip lsquo rsquo ldquo rdquo bull
  middot laquo raquo trade copy reg deg`), `apos`. Binary search over the sorted table. Size about
  4 KB. The full 2,231-name table is ~30 KB and does not fit the budget; see §10.
- The legacy no-semicolon forms (`&amp &lt &gt &quot &nbsp &copy &reg`) are decoded in text when
  the next byte is not alphanumeric; in an attribute value they are decoded only when the next
  byte is not `=` or alphanumeric (the standard's rule, so `?a=1&copy=2` stays a URL).
- An unknown name stays literal (`&foo;` shows `&foo;`), as in a browser.
- **No recursion:** a decoded reference is never scanned again, so expansion is linear. The worst
  case is a 2-codepoint named reference (`&nGt;`-style, 5 input bytes → 6 output bytes).

### 3.5 Inline flow and whitespace

- **Collapsing.** Outside `<pre>`, a run of ASCII whitespace (`space tab LF FF CR`) becomes one
  space. Leading space at the start of a block is dropped; trailing space at the end of a block and
  before a `<br>` is dropped. U+00A0 (`&nbsp;`) is kept and never collapsed. Other Unicode spaces
  are text.
- **Paragraph line length.** The shadow paragraph is written as lines of at most
  `HTML_MD_LINE` (2,000) bytes, broken at a space that is **outside** every inline construct (link,
  code span, tag pair). `md_para_bounds` joins them back into one paragraph (soft breaks)
  (`markdown.odin` header, lines 8-13, verified). A single word longer than `HTML_MD_LINE` is split
  at a UTF-8 boundary with no space, so it cannot reach `RENDER_LINE_CAP` (8,192, `doc.odin:22`,
  verified). A paragraph longer than `HTML_MD_PARA` (64 KB) is closed and a new one started; the
  reader sees a paragraph gap at that point.
- **Images inside text** are hoisted: the paragraph is closed, the image is written as its own
  block (`md_embed_of` draws an image only as a paragraph of exactly one embed —
  `markdown_images.odin:313-341`, verified), and a new paragraph starts after it with the same
  inline state. The shadow line is `![ALT|W](nwt:N)` or `![ALT|WxH](nwt:N)` when `width`/`height`
  are plain integers (the preview's size suffix, `md_embed_size`, verified). `ALT` has `]`, `|`
  and newlines replaced by spaces. An `<img>` in a data table cell becomes its alt text in italics.
- **An image inside a link** with no other text: the image block, then a one-line paragraph that is
  the link, labelled with the alt text, else the link's host, else "Link".

### 3.6 Tables

A `<table>` is buffered until its `</table>` (or until the enclosing element closes). Each cell is
buffered as **blocks** (a nested emitter with no container prefix), so the table can still be
written either way at the end:

- **Data table** (the default): GFM pipe table. Header = the `<thead>` row, else the first row
  whose cells are all `<th>`, else the first row (a documented difference from a browser, which
  draws no header; the preview needs one). Separator row from each header cell's `align`
  attribute (`left|center|right`). Column count = the widest row, capped at
  `MD_TABLE_MAX_COLS` (32, `markdown.odin:548`, verified); extra cells are joined into the last
  with a space. Short rows are padded. `colspan`/`rowspan` are ignored. A cell's blocks are joined
  with `<br>`; a list item in a cell starts with `• `; `|` in cell text is written `\|` (§3.9).
  `<caption>` becomes an italic paragraph before the table.
- **Layout table**: a table any of whose cells contains a block-level element (`p`, a heading, a
  list, `blockquote`, `pre`, `hr`, a nested table, `div` holding any of those). Old sites lay
  pages out with these, and a pipe table of whole pages is unreadable. Each cell's blocks are
  written in document order as ordinary blocks. No heuristic beyond this one rule.
- Nesting: tables nest 4 deep. A fifth level is flattened to its cell texts joined by spaces.
- A data table larger than `MD_TABLE_BUDGET` (1 MiB, `markdown.odin:547`, verified) is still
  written whole; the preview already draws such a block on fixed columns.

### 3.7 Limits (numbers)

| Limit | Value | When hit |
|---|---|---|
| `HTML_MAX_DEPTH` open elements | 512 | deeper start tags only count (§3.2) |
| rendered container nesting | 8 (`MD_MAX_NEST`) | content stays at level 8 |
| table nesting | 4 | flattened to text |
| table columns | 32 (`MD_TABLE_MAX_COLS`) | extra cells join the last |
| inline counters | 64 each | saturate |
| tag name stored | 64 bytes | longer name = unknown element |
| attribute value stored: `href`, `src` (non-data), `srcset` | 8 KB | longer: the link/image is dropped, text kept |
| attribute value stored: `src` with `data:` | 8 MB | longer: placeholder "too large" |
| attribute value stored: `alt`, `title` | 1 KB | truncated at a UTF-8 boundary |
| attribute value stored: `id`, `name`, `class` | 256 bytes | longer: ignored |
| anchors per document | 100,000 | later ids ignored |
| resources per document | 100,000 | later links become text, later images alt text |
| resource bytes per document (all `data:` copies) | 64 MB | later data images: "too large" |
| shadow line | 2,000 bytes (`HTML_MD_LINE`) | soft-broken (§3.5) |
| shadow paragraph | 64 KB (`HTML_MD_PARA`) | a new paragraph |
| source converted (`HTML_SRC_CAP`) | 256 MB | stop; notice block at the end |
| shadow size (`HTML_OUT_CAP`) | 64 MB | stop; notice block at the end |
| source map density | one entry per block, at most one per 256 shadow bytes | coalesced |

The notice block is a paragraph: *"The rest of this file is not shown here (it is larger than the
reader shows). Switch to Write to see all of it."* (`truncated` says which cap.)

Hostile inputs and what bounds them:

- **Deep nesting** (`<div>`×10⁶): the stack stops at 512, containers at 8 — O(n) time, O(1) memory.
- **Huge attribute values** (a 50 MB `title`): scanned in O(n), stored capped; no copy past the cap.
- **Reference expansion**: linear, ≤ 1.2× (§3.4); no DTD.
- **100 MB one-line minified file**: a streaming pass on a worker (§5.2), lines in the shadow are
  re-broken (§3.5), and both caps stop runaway output. Throughput target ≥ 100 MB/s (§8.6).
- **Unclosed everything**: EOF closes every open element; an unclosed comment or raw-text element
  swallows the rest of the file, exactly as in a browser, and the shadow ends there.
- **Output amplification**: Markdown escaping can at most double punctuation, and container
  prefixes are bounded (8 levels × 4 bytes per shadow line of ≥ 1 byte). `HTML_OUT_CAP` is the
  backstop.

### 3.8 Source map, anchors, fences

- `smap` gets one `{src, md}` pair at every emitted block start (and inside a long paragraph, at
  each soft line break that is ≥ 256 shadow bytes after the last pair). Both fields are
  non-decreasing; a converter test asserts it. Buffered tables write their pairs in row order, so
  order holds.
- `html_md_to_src(md_off)` and `html_src_to_md(src_off)` are binary searches for the last pair at
  or before the offset. They are the only mapping, used by scroll sync (§5.4).
- `anchors[id] = md offset of the block that holds the element` (the start of the current
  paragraph, or the next block when the element is a block itself).
- `fences` lists every code block the converter wrote, so the preview never has to guess fence
  state (§3.9 item 7).

### 3.9 Writing Markdown that `md_inline` reads back exactly

The preview's grammar is Obsidian-flavoured and in places not CommonMark. I read it; the converter
follows **what it does**, not the spec:

1. **Escapes.** `md_inline` takes `\` + a byte from `md_escapable` literally
   (`markdown.odin:2214`, `:2550`, verified), and the escape case is tested before the `<` case
   (`:2286`), so `\<` is a literal `<`. The converter escapes every `md_escapable` byte in text.
   This also kills every line-start block marker (`#`, `-`, `+`, `*`, `>`, `1.`, `|`, `=`, `~`,
   `` ` ``) and setext underlines, because none of them survive with a backslash in front.
2. **Link labels are raw.** `[label](url)` takes `s[i+1 : first ']']` as the label with no escape
   processing (`markdown.odin:2339-2352`, verified). So inside a label the converter writes text
   **unescaped**, and a `]` in the label splits the link: `[a](t)\][b](t)` — the `]` itself is not
   linked. Bold/italic around a whole link is written outside it (`**[a](t)**`); formatting on part
   of a label is dropped.
3. **Link and image destinations end at the first `)`.** All destinations are tokens `nwt:N`
   (no `)`, no spaces), and the real URL lives in `res[N]` (§4.1).
4. **Obsidian syntax ignores escapes.** `md_cont_inline` runs **after** `md_inline` has removed
   the backslashes, and turns `%%…%%`, `==…==`, `#tag`, `[[…]]` and `[^n]` into comments, marks,
   tags, wikilinks and footnotes (`markdown_containers.odin:1823-1936`, verified). Real prose has
   "a == b" and "see #include". **Hook H1** (§4.6) skips that pass for the shadow.
5. **Bare URLs** are linked by `md_split_bare_links` (`markdown.odin:4839`, `:4965`, verified). A
   browser does not link them. **Hook H2** skips it for the shadow.
6. **Table cells split on every `|`.** `md_split_cells` uses `strings.split(s, "|")`
   (`markdown.odin:805-812`, verified) although `md_is_table_row` honours `\|` (`:779`). **Hook H3**
   makes the split honour `\|` for the shadow only.
7. **Fence state above the pane** comes from a Markdown resync or the lex index
   (`md_fence_seed`, `markdown.odin:3748`; `md_fence_known`, `:3722`, verified), which is a guess
   past `LEX_RESYNC_WINDOW` (64 KB, `lex_index.odin:351`). **Hook H4** answers both from
   `fences` (exact, O(log n)) for the shadow.
8. **Front matter** is detected at byte 0 (`md_front_matter_end`, `markdown.odin:2712`). The
   converter never writes `---` (hr is `***`) and every text `-` is escaped, so the shadow cannot
   start with front matter. A converter test asserts the shadow never starts with `---`.
9. **Callouts** (`> [!note]`) need a raw `[!` (`md_callout_head`, `markdown_containers.odin:202`,
   unverified that it reads the raw line — check in T3). The converter escapes `[`, so the raw
   line has `\[!`.
10. **Inline math** `$…$`: `$` is escaped (item 1).
11. **Inline HTML** in the shadow is only the whitelist tags the converter writes on purpose
    (`<br> <u> <mark> <sub> <sup> <kbd>`). Every `<` in text is escaped.

The fuzz mode (§8.4) is the proof: for every generated document, the text the preview's
`md_inline`+`md_cont_inline` (with the dialect gate on) produces per block equals the converter's
own expected plain text for that block.

---

## 4. Links, anchors, images (local), selection

### 4.1 Links

Every `href` becomes a resource `res[N]` and the shadow link `[label](nwt:N)`, or an anchor link
`[label](#id)` (§4.3). Classification, at conversion time:

| `href` | Resource | Click (Ctrl+click, as in Markdown) |
|---|---|---|
| `https://…`, `http://…`, `mailto:…` (≤ 8 KB, no control bytes) | `.Link_Url` | `link_follow` → `plat.shell_open_url`, through `url_is_openable` (`links.odin:979-1003`, verified) — the browser opens it, exactly as a Markdown link |
| relative path (`a.html`, `img/x.png`, `sub/b.htm#s`) | `.Link_Path`: percent-decoded, `/` → `\`, query and fragment stripped | `link_target_path` resolves against the file's folder (`links.odin:853`, verified) → `link_activate`: a text-ish file opens as a tab, anything else is revealed in Explorer, nothing is executed |
| `file:///C:/…` | `.Link_Path` with the decoded absolute path | same |
| `../x.html` | `.Link_Path`, but `link_target_path` refuses `..` (`links.odin:874`, verified) | "Could not find …" notice, as in Markdown. See Q4. |
| `javascript:`, `vbscript:`, `data:`, any other scheme, empty | no resource; the label is plain text | — |

The fragment of a cross-file link is ignored in v1 (the target opens in its family default view,
usually Write, where an `id` has no meaning).

**Hook H5** (§4.6): in `md_block_links` (`markdown.odin:7434`, verified), for the shadow, a span
whose `url` is `nwt:N` is resolved to `res[N]` before `link_whole` is called, so `Md_Link_Hit.url`,
`.text` and `.link` carry the real target. The underline, the hand cursor, Ctrl+click
(`main.odin:1411`, verified), the link context menu (`main.odin:2066`) and the hover all read
`md_preview_link_at`, so they cannot disagree.

### 4.2 Local images and `data:` images

`<img src>` classification:

| `src` | Resource |
|---|---|
| relative or `file:` path | `.Image_Local` → resolved by `link_target_path` and loaded by the existing worker (`md_img_request`, `markdown_images.odin:139`, verified) — the same cache, caps and eviction as Markdown |
| `data:image/…;base64,…` or percent-encoded | `.Image_Data` (copied, ≤ 8 MB). Decoded on the image worker, never on the main thread; no network, so no permission |
| `https://host[:443]/…` | `.Image_Remote` (§6) |
| `http://…` | `.Image_Insecure` — never fetched (§6.4) |
| `https://` to `localhost`, an IP literal, or a name with no dot | `.Image_Local_Host` — never fetched (§6.4) |
| no `src`, but `srcset` | the first URL of `srcset`, then as above |

**Hook H6**: in `md_embed_layout` (`markdown_images.odin:369`, verified), for the shadow, a target
`nwt:N` is resolved through `res[N]` before the existing branches. Local images then take the
existing path unchanged; the other kinds take §6's placeholder path.

### 4.3 Anchors

`[label](#id)` in the shadow. **Hook H5** turns a `#id` span into an `Md_Link_Hit` with a new field
`anchor: string` (empty for every Markdown link). The click handler at `main.odin:1411` gets one
branch: an anchor hit calls `html_anchor_scroll(doc, id)`, which looks the id up in
`anchors`, finds the shadow block (`md_block_at_byte`), and moves through `md_preview_scroll`
(`main.odin:3040`, verified) so the editor follows in Split. An unknown id gives the notice
"No part of this file is named #id." Anchor links need Ctrl+click like every preview link (one
rule for all links).

### 4.4 Selection and copy

Unchanged code. The preview's selection lives in `md_sel_a/b/on` on the Document the preview runs
over (`doc.odin:2763-2766`, verified), so on the shadow. Copy is `md_preview_sel_text`
(`markdown.odin:6451`), which copies rendered text, and code blocks copy their code, as in Markdown.
When a new shadow replaces the old one (§5.2), the selection is cleared: its positions name blocks
of the old shadow.

### 4.5 What stays read-only

The shadow is never edited. **Hook H7**: `md_task_toggle_dispatch`
(`markdown_containers.odin:2169`, verified) returns at once for the shadow, and
`md_preview_task_at` answers false, so no hand cursor appears over an HTML checkbox. Callout folds
cannot occur (item 9 of §3.9).

### 4.6 The hooks into the Markdown code, all of them

A new field `Document.md_dialect: Md_Dialect`, `enum u8 {Obsidian, Html}`. Zero is Obsidian, so
every existing Document is unchanged by construction. Only `html_view_build` sets `.Html`, and only
on the shadow.

| Hook | Where | With `.Html` |
|---|---|---|
| H1 | `md_cont_inline` (`markdown_containers.odin:1823`) | return the runs unchanged (keep the leading-space trim) |
| H2 | `md_split_bare_links` callers (`markdown.odin:4839`, `:4965`) | do not split bare URLs |
| H3 | `md_split_cells` (`markdown.odin:805`, 5 callers) | an `esc` parameter: split only on unescaped `\|`, then unescape |
| H4 | `md_fence_seed`, `md_fence_known` (`markdown.odin:3748`, `:3722`) | answer from `fences` |
| H5 | `md_block_links` (`markdown.odin:7434`) | `nwt:N` → `res[N]`; `#id` → anchor hit |
| H6 | `md_embed_layout` (`markdown_images.odin:369`) | `nwt:N` → `res[N]`; remote / data / insecure branches |
| H7 | `md_task_toggle_dispatch`, `md_preview_task_at` | refuse |
| H8 | `Md_Link_Hit` | new field `anchor`, and a new producer for the remote placeholder (§6.5) |

Each hook is `if doc.md_dialect == .Html { … }` around new code, with the old code untouched in the
other branch. The parity run (`parity:obsidian`, 0 new) is what proves decision 4; `mdtest` and
`mdperftest` must be unchanged.

---

## 5. Threading and the view wiring (`src/program`)

### 5.1 `Html_View` and the shadow's lifetime

```odin
Html_View :: struct {
	shadow:     ^Document,     // heap-boxed; kind .Text, file_type .Markdown, md_dialect .Html,
	                           // path = a clone of the tab's path (for link/image resolution)
	out:        base.Html_Out, // the tables the hooks read; owned
	src_rev:    u64,           // the tab's doc.revision this shadow was built from
	partial:    bool,          // a prefix shadow; the full one is on its way (§5.2)
	remote_ok:  bool,          // the user allowed remote images in this tab (§6.1)
	job:        Html_Job,      // worker state, §5.2
}
Document.html: ^Html_View   // nil unless the tab is an HTML reader in Split/Read at least once
```

- Built lazily the first frame a tab with `doc_reader(doc) == .Html` is in Split or Read.
- Kept while the tab stays HTML, so Write → Read is instant on the second switch.
- Freed in `doc_close` (`doc.odin:3338`) next to `md_layout_reset` (`doc.odin:3400`, verified):
  stop the job, `doc_close(shadow)` (which calls `md_layout_reset(shadow)` and so
  `md_images_forget(shadow)`), free the tables, free the box. An explicit, audited free, as the
  memory row in CLAUDE.md requires.
- **Reload** (`doc_reload`, `doc.odin:4963-5008`, verified) calls `doc_close` and then moves a fresh
  Document in. `remote_ok` is carried through `doc_reload_carry_take/put` (the existing carry), and
  the shadow is rebuilt from the new bytes. Not persisted in the session: a restored tab asks again.
- A type change away from Html (`doc_type_set`, `filetype.odin:563`) turns the view off as it does
  for Markdown today, and frees `doc.html`.

### 5.2 Main thread vs worker

| Work | Thread | Bound |
|---|---|---|
| Deciding the shadow is stale (`src_rev != doc.revision`) | main | O(1) per frame |
| Converting a source ≤ `HTML_SYNC_MAX` (256 KB, the same value as `SEARCH_SYNC_MAX`, `find.odin:36`, verified) | main, inline, at the frame's merge point | measured ≤ 2 ms release (§8.6) |
| Converting the **first 256 KB** of a larger source, once, when the view first opens | main, inline | same budget; the open elements are closed at the cut, and a last block says "Reading the rest of the file…" — so no frame shows emptiness |
| Converting a larger source whole | **worker** (one thread per tab job, like the lex index) | ≥ 100 MB/s target; abort by a polled `cancel` flag once per 64 KB block |
| Reading the source for the worker | worker, through `base.pt_view(&doc.pt, stream = true)` (`piecetable.odin:320`, verified) — the view the other workers use; a file-source document reads in blocks, and a refused read (`pt.fault`) stops the job with `truncated = .Read_Fault` | the hold-slicing rules of the file source apply unchanged |
| Building the shadow `Document` from `out.md` | worker (`doc_from_content` on owned bytes; unverified that it touches nothing main-thread-only — check in T5) | — |
| Swapping the shadow in | main, at the one merge point per frame | O(1) pointer swap + map lookups |
| Layout, draw, hit-test of the shadow | main, viewport-first, exactly as Markdown | unchanged |
| Image decode, remote fetch | image worker, net worker (§6) | unchanged / §6 |

**The swap** keeps the reader in place: before it, `src := html_md_to_src(old, shadow.md_top.block)`;
after it, `shadow.md_top = md_anchor_from_top(ctx, html_src_to_md(new, src))`. The old shadow is
freed after the swap, on the main thread.

### 5.3 Split while typing

Every edit bumps `doc.revision`.

- **≤ 256 KB:** reconvert inline at most once per frame, at the merge point, when the revision
  moved. The preview is never stale by more than the frame.
- **> 256 KB:** a new worker job starts `HTML_REBUILD_DEBOUNCE_MS` (150 ms) after the last edit,
  the same debounce shape as the lex index rebuild (`lex_index_frame`, `LEX_REBUILD_DEBOUNCE_MS`,
  unverified value). A running job is cancelled first. The preview shows the previous shadow until
  the new one lands. For a 10 MB file that is about 100 ms + 150 ms.
- **Incremental reparse is not built.** HTML state at an offset depends on everything before it
  (open elements, raw-text and comment state), so an incremental parser needs checkpoints and a
  re-convergence test. The full reparse measures inside the budgets above. Build checkpoints only
  if `htmlperftest` or Wyatt's real use shows lag, and record it in HANDOFF if so.

**The md_mode mirror.** At the top of the frame's preview work, `html_view_sync(doc)` copies
`doc.md_mode` to `doc.html.shadow.md_mode`. It is the only writer of the shadow's `md_mode`. In
debug builds it asserts `md_pane_box(doc) == md_pane_box(shadow)` (§1.2).

### 5.4 Which Document each call site gets

One helper, `md_pdoc(doc) -> ^Document`: the shadow for an HTML reader, else `doc`. The rule:

- Anything that reads or writes `md_top`, `md_sel_*`, `md_max*`, `md_slot*`, the md caches,
  `md_layout`, links, images, tasks, folds, or the preview's text → **`md_pdoc(doc)`**.
- `doc.md_mode`, `doc.top`, `doc.md_sync_top`, the caret, the editor, the chrome → **`doc`**.

Call sites to route (grep at `ac52f62`): 34 in `main.odin`, 2 in `commands.odin`, 1 in `doc.odin`,
2 in `drive.odin`, 1 in `find.odin` (`md_sel_clear`, `find.odin:2675`), 4 in `menu.odin`, and the
preview scrollbar (`main.odin:3025`, which divides by `doc.pt.length` — it must be the shadow's).
Each routed site is listed in the T3 brief and reviewed one by one: this is the "correct function
fed the wrong input" shape the project has sixteen bugs of.

**Scroll sync through the map.** The three places where today the preview's block byte and the
editor's byte are the same number:

| Site | Today | HTML reader |
|---|---|---|
| editor → preview, `main.odin:1737` | `md_anchor_from_top(&c, doc.top)` | `md_anchor_from_top(&c, html_src_to_md(h, doc.top))` |
| preview → editor, `md_preview_scroll` (`main.odin:3040`) | `doc.top = md_anchor_top_byte(c, a)` | `doc.top = pt_line_start(&doc.pt, html_md_to_src(h, md_anchor_top_byte(c, a)))` |
| double-click sync, `md_split_click_sync` (`main.odin:2862`) | `doc.top = pt_line_start(&doc.pt, blk)` | `blk` mapped by `html_md_to_src` first |

These three get one helper pair, `md_sync_to_preview(doc, top)` and `md_sync_to_editor(doc, md_off)`,
which are the identity for Markdown. `md_sync_top` stays on the real tab.

---

## 6. Remote images

### 6.1 The permission model — chosen

**A global Setting, Ask (default) / Load, plus a per-tab, per-session "allow" that the placeholder
gives in one click.** No per-host list.

| Option | For | Against |
|---|---|---|
| Per image | finest | 30 clicks for a page of 30 images; the first request already told the server the file was opened |
| **Per document, this session** (chosen, with the Setting) | one click per page, matches the decision the user makes ("I trust this file"); what mail clients do ("Download pictures" per message) | the next session asks again — which is the safe default |
| Per host, remembered | fewer clicks over time | a hidden, persistent list the user cannot see needs a screen to manage it — an option that leaks core design (principle 3); and one file can name many hosts |
| Global switch only | simplest | either never loads, or loads for every file the user ever opens — no middle |

So:

- **Ask** (default): a remote image shows a placeholder. A click on any placeholder sets
  `doc.html.remote_ok` and loads **every** remote image of that tab. It lasts until the tab
  closes, survives a reload, and is not saved in the session.
- **Load**: remote images in every HTML tab load when they come into view. This is the user's
  standing allowance, made in Settings.
- The palette command **"Show Images from the Internet"** (`Html_Show_Remote_Images`, one row in
  the `[Command_Id]Command` table, enabled only on an HTML tab in Split/Read that has a remote image
  not yet allowed) does the same as the click, for the keyboard.
- **Opening a file, switching views, scrolling and session restore never start a request in Ask.**
  The URL never leaves the converter's resource table until `remote_ok` or Load is true: no DNS,
  no TCP, no prefetch.
- The Markdown preview is not changed: its remote images still say "Remote image not loaded"
  (`markdown_images.odin:399-400`, verified). See Q2.

### 6.2 The fetch

New in `platform/http.odin`, beside `http_get` (which stays as it is for the update check, so
`httptest` needs no change):

```odin
Http_Request :: struct {host, path: string, max_bytes, timeout_ms: int, accept: Http_Accept, cancel: ^bool}
Http_Response :: struct {status: int, res: Http_Result, location: string, body: []u8}
http_fetch :: proc(r: Http_Request, allocator := context.allocator) -> Http_Response
```

| Property | Value | Why |
|---|---|---|
| Scheme | **https only**, port 443 | the request leaves the machine; plaintext would show the URL path to every hop. `http_get` already has no plaintext path (`http.odin:258-260`, verified). |
| Hosts | `http_host_ok` (`http.odin:122`, verified) plus: refuse `localhost`, any IPv4/IPv6 literal, any name without a dot | a local file must not make the PC send requests into the LAN (routers, printers) |
| Method / body | GET, no body | — |
| Headers sent | User-Agent `Newtpad` (`HTTP_USER_AGENT`, `http.odin:81`, verified: no version, no OS, no id); `Accept: image/png,image/jpeg,image/gif,image/webp,image/*;q=0.5` (a constant, not caller text) | nothing that identifies the user or the file |
| Cookies, auth | off (`WINHTTP_DISABLE_COOKIES`, `…AUTHENTICATION`, set on the request handle, `http.odin:273`, verified) | — |
| Referer | none (WinHTTP sends none unless given) | the file's path never leaves the PC |
| Redirects | WinHTTP's off (`WINHTTP_DISABLE_REDIRECTS`); **followed by hand, at most 3**, read from `WINHTTP_QUERY_LOCATION`. Each target is re-checked by every rule above; https → http is refused | CDNs redirect; following by hand keeps every hop under our rules |
| Timeouts | 5,000 ms per WinHTTP phase (`WinHttpSetTimeouts`), and a 15 s wall cap per image checked between reads | a dead host costs one placeholder, never the UI |
| Size | `HTML_IMG_NET_CAP` = 8 MB, enforced inside the read loop (`Http_Sink`, `http.odin:95-114`) | the server decides what it sends; we decide what we keep |
| Decoded size | `MD_IMG_DECODE_CAP` (64 MB, `markdown_images.odin:32`) via `image_decode` (`image.odin:156`, worker-only, verified) | unchanged |
| Formats | what WIC decodes: PNG, JPEG, GIF (first frame), BMP, ICO, TIFF; WebP where Windows has the codec (unverified per Windows build). SVG is not decoded → "could not be shown" | no new decoder |
| TLS | the system's certificate checks, never relaxed | — |
| Proxy | the system proxy (`WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY`, as `http_get`) | — |
| Session | one WinHTTP session per net worker, reused across requests | a TLS handshake per host, not per image |
| Concurrency | **2 net worker threads**, FIFO queue, created on the first allowed fetch | a page of 50 images loads in reasonable time without a fan-out |

### 6.3 Caches (every repeated fetch has one)

1. **Texture cache** — the existing `g_md_imgs`, keyed by the absolute URL string, owner = the
   shadow, LRU, 256 MB / 128 entries (`markdown_images.odin:34-35`, `:174-227`, verified).
2. **Encoded-bytes cache** — new, in memory, keyed by URL, LRU, `HTML_NET_CACHE_CAP` = 32 MB, at
   most 256 entries, for the process lifetime. A texture evicted by scrolling, a second tab with the
   same page, or a reload decodes from here and does not fetch again.
3. **Failure cache** — a URL that failed (network, status, too large, not an image) is remembered
   for the process; its placeholder says why and offers "Try again", which drops the entry and
   queues one new fetch. No automatic retry.
4. Duplicate requests while one is pending are joined (`md_img_find` before queueing, as today).

**Nothing is written to disk.** No disk cache means no record of what pages were read, no folder
to clean, and no eviction policy on disk. WinHTTP does not use the WinINet cache (unverified for
every Windows version; check in T6 with a cache-folder listing before and after).

### 6.4 Placeholder text, per state

The placeholder is the existing embed-message block (`md_embed_layout`'s message path,
`markdown_images.odin:421-432`, verified): the same 14 px secondary text, so it looks like the
Markdown preview's own placeholders. One extra span, in link colour, is the action.

| State | Text | Action span |
|---|---|---|
| Ask | Image from **{host}**: {alt, else the file name} | " Show images from the internet" |
| Queued / loading | Loading image from {host}… | — |
| Failed / bad status / timeout | Could not load the image from {host}. | " Try again" |
| Too large | The image from {host} is too large to show. | — |
| Not decodable | The image from {host} could not be shown. | — |
| `http://` | Not loaded: {host} does not use a secure address. | — |
| Local host / IP | Not loaded: {host} is on this computer or network. | — |
| `data:` too large | The image in this file is too large to show. | — |

A one-line note under the first Ask placeholder only? **No** — every placeholder carries the same
action, so there is nothing to discover. The Settings description carries the privacy sentence.

### 6.5 One layout for the placeholder

The action span is a span of the block's `Md_Layout` like any link text. Its rectangles come from
`md_span_boxes` and nowhere else, the same producer the underline and `md_link_at` use
(`markdown.odin:3524`, `:3596`, verified). A new style bit `.Allow` marks it. `md_block_links`
(H8) emits an `Md_Link_Hit` with `allow = true` for it; a new `md_preview_allow_at(...)` reads
`md_preview_link_at`'s hits and returns the first `allow` hit under the point. Consumers: the hand
cursor (`main.odin:1351` chain), the **plain** click (beside the task click at `main.odin:1389`,
which is a plain click too — verified), the driver's `layout` names (`preview.allow[k]`). Nothing
computes a placeholder coordinate twice.

### 6.6 Privacy notes (for the HANDOFF entry and the Settings text)

- Allowing remote images tells each image's server your IP address, the time, and — through the
  URL — that this file was opened. A 1×1 "tracking pixel" exists for exactly this. That is why the
  default is Ask and why the allowance is per tab and not saved.
- Nothing else is sent: no cookies, no referrer, no file path, no version.
- Links are never fetched; a Ctrl+click hands the URL to the browser, as in Markdown.
- `data:` images and local images never use the network.

---

## 7. Where the code lives

| Layer | File | What |
|---|---|---|
| base | `html_tokenize.odin`, `html_entities.odin`, `html_reader.odin`, `html_reader_test.odin`, `html_fuzz.odin` (the generator, like `lang_fuzz.odin:34`) | tokenizer, references, converter, maps; pure, no `program` types, `odin test`-able |
| base | `base64` decode for `data:` (a few lines, in `html_reader.odin` or a tiny `base64.odin`) | pure |
| platform | `http.odin` | `http_fetch` (§6.2); no program types |
| program | `filetype.odin` | `Reader_Kind`, `doc_reader` — the only type decision |
| program | `highlight.odin` | the two rows' `reader` values |
| program | `html_view.odin` (new) | `Html_View`, build/swap/sync/job, `md_pdoc`, map helpers, anchor scroll, remote permission, the net worker and the bytes/failure caches, `md_preview_allow_at` |
| program | `markdown.odin`, `markdown_containers.odin`, `markdown_images.odin` | hooks H1–H8, each gated on `md_dialect == .Html` |
| program | `main.odin`, `commands.odin`, `menu.odin`, `drive.odin`, `find.odin`, `doc.odin` | `md_pdoc` routing, the three sync sites, the plain-click branch, `doc_close` free, reload carry |
| program | `settings.odin`, `settings_sheet.odin`, `app.odin` | `html_default`, `html_remote_images`, one Settings row, the default view |
| ui | none | the placeholder has no geometry of its own; it is spans |

`renderer` is not touched: the preview still draws directly (CLAUDE.md, the 2026-12-11 amendment).

---

## 8. Tests

Every test below names its **sabotage** — the bug it must fail under. The implementer runs the
sabotage, records the failing output in the task report, and restores.

### 8.1 `odin test src\base` — `html_reader_test.odin`

| # | Case | Sabotage that must fail it |
|---|---|---|
| 1 | `h1`–`h6` → `#`…; heading with `<br>` | emit `#` for every level |
| 2 | whitespace: runs, leading/trailing, before `<br>`, `&nbsp;` kept | collapse U+00A0 too |
| 3 | `ul`/`ol start=3`/nested 3 deep, implied `</li>` | drop the implied-close rule |
| 4 | `<p>` closed by `<div>`, `<ul>`, `<table>` | drop the implied `</p>` |
| 5 | misnesting `<b><i>x</b>y</i>`; formatting across `</p><p>`; not out of a cell | make counters a stack |
| 6 | script/style/template/svg/iframe/textarea dropped, `</script` inside a JS string ends it | treat script as normal markup |
| 7 | references: named, numeric, hex, invalid → U+FFFD, 0x80 → €, legacy `&copy` in text vs `?a&copy=1` in href, unknown stays literal | drop the 1252 remap |
| 8 | escaping: `# x`, `1. x`, `- x`, `> x`, `*x*`, `` `x` ``, `a \| b`, `[[x]]`, `#tag`, `==x==`, `%%x%%`, `$x$`, `<b>` as text | skip escaping `#` |
| 9 | `pre`: verbatim, first LF dropped, a ```` ``` ```` inside → 4-tick fence, `class="language-json"` → info `json` | fixed 3-tick fence |
| 10 | tables: thead, th-row, no-header, align, 40 columns, ragged rows, `\|` in a cell, caption, layout table → blocks | always data table |
| 11 | `img`: hoisted from mid-paragraph; alt with `]`/`\|`; width/height; each resource kind | leave the image inline |
| 12 | links: https, mailto, relative with spaces and `%20`, `file:///`, `javascript:` → text, `#id`, label with `]` | put the raw URL in the shadow |
| 13 | anchors: `id` on a block, on an inline inside a paragraph, `a name` | record the next block for an inline id |
| 14 | depth: 1,000,000 nested `<div>` and `<ul>` → no crash, O(1) stack, content present | recurse |
| 15 | a 10 MB `title=` attribute, a 10 MB text node with no space | copy attributes uncapped (memory assert) |
| 16 | unclosed `<!--`, unclosed `"`, EOF in a tag, stray `<` and `</>` | treat `<` + space as a tag |
| 17 | `smap` non-decreasing in both fields; covers byte 0; `html_src_to_md(html_md_to_src(x))` lands in the same block | write table rows' pairs at `</table>` with the table's offset |
| 18 | `title` rule: emitted; not duplicated when the first heading matches | always emit it |
| 19 | the shadow never starts with `---`; never has a line > `HTML_MD_LINE` | write hr as `---` |
| 20 | caps: `HTML_OUT_CAP` hit → `truncated = .Output_Cap` and the notice block is last | ignore the cap |
| 21 | `cancel` set mid-run → returns false within one block | never poll |

### 8.2 Headless modes (`test_modes.odin`; set `NEWTPAD_SESSION_DIR` first)

| Mode | Checks | Sabotage |
|---|---|---|
| `htmlreadertest` | Through the real preview: for a corpus of 30 fixtures (hand-written plus three saved real pages under `tests/html/`), every block's rendered text (`md_dump_for_test`, `markdown.odin:8108`) equals the converter's expected text; block kinds (heading/list/quote/fence/table/image) match; H1–H4 active; `md_pane_box(doc) == md_pane_box(shadow)` in Split and Read at 3 window sizes | remove H1 (a `#tag` fixture fails); stop the md_mode mirror (geometry differs) |
| `htmlviewtest` | `.html` opens in Write; Ctrl+M cycles Write → Split → Read; learning writes `html_default` not `md_default` (then a `.md` opens per `md_default`); session restore keeps Read; reload keeps `remote_ok` and rebuilds the shadow; changing type to Plain turns the view off and frees `doc.html` (pointer is nil, and the old shadow's images are forgotten) | learn into `md_default` |
| `htmlsynctest` | Split: editor top at a deep heading → preview shows that block; preview scroll → editor top is the mapped line; double-click sync; anchor Ctrl+click scrolls to the id's block and the editor follows | use the identity map |
| `htmllinktest` | hits: `https` → a URL link; relative → a path link resolved beside the file; `..` → refused; `javascript:` → no hit; hover cursor and click read one producer | resolve `nwt:N` in the click path only (hover then disagrees) |
| `htmlremotetest` | With an injected fetcher (`g_html_fetch_fake`, NEWTPAD_TESTS only — no real network in tests) and `drive` network events: Ask → **0 fetches** on open, Read, scroll to end, session restore; one placeholder click → one fetch per unique https URL, none for http/IP/localhost; second tab with the same page → 0 new fetches (bytes cache); redirect ×3 ok, ×4 refused, https→http refused; 9 MB body → Too_Large; timeout → Failed, "Try again" → exactly one new fetch; Load setting → fetches without a click | auto-allow on open (count > 0); drop the redirect re-check |
| `htmlplaceholdertest` (seam) | the drawn action span's rectangle (from `md_dump`) against `md_preview_allow_at`: points 1 px inside each corner hit, 1 px outside miss; at pane widths where the span wraps and where it does not; in Read and Split; at 100 % and 150 % zoom | offset the hit rectangle by 1 px; compute the hit from the block rect instead of the span boxes |
| `htmlimagetest` | local image beside the file shows (`md_images_bytes() > 0`); `data:` PNG shows with 0 network events; a 9 MB `data:` → "too large" | decode `data:` on the main thread (`image_decode` returns `.Main_Thread`) |

### 8.3 Unchanged suites that must stay green

`mdtest`, `mdperftest` (same numbers within its headroom), `mdimagetest`, `httptest`,
`filetypeseamtest`, `statusbartest`, `settingstest`, the sweep (`tools/sweep.ps1 -Parity`), and
**`parity:obsidian` with 0 new and 0 fixed-but-ledgered**. That last one is decision 4's proof.

### 8.4 Fuzz mode `htmlfuzztest` (like `langfuzztest`, `test_modes.odin:21876`)

- 10,000 documents per run from a fixed, printed seed: a grammar of every tag in §3.3, random
  attributes and values (including quotes, `&`, `>`), every reference form, random text from a
  pool that includes every `md_escapable` byte, `#tag`, `==`, `%%`, `[[`, `]`, `|`, `` ` ``, and
  random mutations (byte deletes/inserts/swaps) of the 30 corpus fixtures.
- Each document: convert, then build the shadow and lay it out headless. Assert: no crash; time per
  document under its budget; shadow valid UTF-8, no CR, no line over `HTML_MD_LINE`; `smap`
  monotonic; every `nwt:N` in the shadow is a valid index; every fence in `fences` is a fence where
  the preview draws one; **the rendered text of every block equals the converter's expected
  text** (the round trip of §3.9).
- Sabotage: remove H1, or stop escaping `|` in cells — the fuzz run must find a failure within
  the 10,000.

### 8.5 Hostile corpus (part of `htmlreadertest`)

Generated in the mode, not committed: 1,000,000 nested `<div>`; 1,000,000 `<b>` with no close;
a 50 MB `alt=` attribute; 1,000,000 `&amp;`; a 100 MB one-line minified page (a real page
repeated); an unclosed `<!--` at byte 10; 100,000 anchors; a 2,000 × 40 table. Each must finish
under its budget with memory under `HTML_OUT_CAP` + 2 × source.

### 8.6 Perf mode `htmlperftest` (release budgets; debug multiplies by its measured `DEBUG_MULT`, as `mdperftest` does)

| Measure | Budget |
|---|---|
| convert a 256 KB typical page (inline path) | ≤ 2 ms |
| convert throughput, 100 MB minified, worker | ≥ 100 MB/s (≤ 1 s) |
| first frame of Read on the 100 MB file (prefix path) | ≤ 16 ms |
| a Split keystroke on a 200 KB page (reconvert + frame) | ≤ 4 ms added over Markdown Split on a file of the same size |
| shadow swap on the main thread | ≤ 0.5 ms |
| Read scroll frame on a converted 10 MB page | within `mdperftest`'s own frame budget |
| release exe growth (`build.bat release`, bytes before/after) | ≤ 60 KB (61,440 bytes) |

---

## 9. Size budget

Estimate, to be measured after T2 and again at the end: tokenizer + converter ~22 KB of code,
entity table ~4 KB, `http_fetch` + redirect + net worker + caches ~8 KB, view wiring and hooks
~8 KB, the setting row and command ~1 KB. About **45 KB**, leaving ~15 KB. If T2 measures over
30 KB on its own, stop and report before T3 (the entity table is the first thing to cut, to
Latin-1 + typography, ~2 KB).

---

## 10. Out of scope

CSS of any kind (colours, fonts, `display`, `float`, `hidden` — an element hidden by CSS is shown);
JavaScript; forms and their controls; iframes and frames; `<base href>`; video, audio, canvas, SVG
and MathML; image maps; `srcset`/`sizes` selection beyond "first URL"; animated GIFs (first frame);
lazy-loading attributes (`data-src`); editing in Read view; find in Read view (Find is off in Read
today, `find.odin:544`, verified — unchanged); printing; "reader mode" article extraction
(dropping `nav`, `aside`, `footer` by guessing); the full 2,231-name entity table; remote images in
the Markdown preview; a disk image cache; HTTP (non-TLS) images; non-443 ports; cookies or any
authenticated fetch; following a cross-file link's `#fragment`; incremental reparse; `.mht`/`.mhtml`;
email (`.eml`) HTML parts.

---

## 11. Implementation tasks

Each task builds, passes every existing suite, and adds the test named. Review after every task;
the T3 review must check every `md_pdoc` site by name.

| # | Task | Files | Proved by |
|---|---|---|---|
| T1 | **Tokenizer and references** — `html_token` stream, raw-text states, attribute whitelist and caps, the ~260-name table, numeric + 1252 rules | `base/html_tokenize.odin`, `base/html_entities.odin`, tests | `odin test src\base`: cases 6, 7, 15, 16 (+ tokenizer-level cases) |
| T2 | **Converter** — stack, implied ends, counters, tag map, whitespace, `pre`, tables (data/layout), images, links/resources, anchors, fences, `smap`, title, caps, `cancel`; measure exe growth | `base/html_reader.odin`, tests | `odin test src\base`: cases 1–5, 8–14, 17–21; size note in the report |
| T3 | **Type, views, settings, the shadow (inline path)** — `Reader_Kind`, `doc_reader`, `html_default`, `Html_View` lifetime + reload carry, `md_dialect`, hooks H1–H4, `md_pdoc` routing at every site, md_mode mirror + assert, scroll-sync helpers | `filetype.odin`, `highlight.odin`, `settings.odin`, `app.odin`, `commands.odin`, `doc.odin`, `html_view.odin`, `markdown*.odin`, `main.odin`, `menu.odin`, `drive.odin`, `find.odin` | `htmlviewtest`, `htmlsynctest` (map part), `htmlreadertest` (text + geometry), `parity:obsidian` 0 new |
| T4 | **Links, anchors, local and `data:` images, read-only tasks** — H5–H7, anchor scroll, notices | `markdown.odin`, `markdown_images.odin`, `markdown_containers.odin`, `html_view.odin`, `main.odin` | `htmllinktest`, `htmlsynctest` (anchor part), `htmlimagetest` |
| T5 | **Large files** — worker conversion over `pt_view`, prefix path, debounce + cancel, swap at the merge point keeping `md_top`, fault handling | `html_view.odin`, `main.odin` | `htmlperftest` (convert, first frame, keystroke, swap), `htmlreadertest` hostile corpus |
| T6 | **`http_fetch` and the net worker** — redirects by hand, host rules, Accept, cancel, 2 workers, bytes cache, failure cache, test fetcher | `platform/http.odin`, `html_view.odin` | `httptest` unchanged + new pure cases (host rules, redirect re-check), `htmlremotetest` (fetch-layer part) |
| T7 | **The permission model and the placeholder** — Setting row, `remote_ok`, command, placeholder states and `.Allow` span, `md_preview_allow_at`, plain-click and cursor, driver names | `settings*.odin`, `commands.odin`, `markdown.odin`, `markdown_images.odin`, `html_view.odin`, `main.odin`, `drive.odin` | `htmlremotetest` (all), `htmlplaceholdertest`, `settingstest` |
| T8 | **Fuzz, sweep, size, HANDOFF** — `htmlfuzztest`, full sweep with `-Parity`, release size before/after, HANDOFF §6 entry with the privacy notes and every carried finding | `base/html_fuzz.odin`, `test_modes.odin`, `HANDOFF.md`, `docs/features.md` | `htmlfuzztest`, the sweep, the size number |

---

## 12. Open questions for the owner (work proceeds on the default)

**Q1. A Settings row "HTML files open in"?** Recommendation: **no row.** HTML opens in Write and
learns its own default from Ctrl+M, like Markdown's learning, and "Remember last view" governs it.
A row is one more option for a rarely changed choice. *Default: no row; the Remember-last-view
description names HTML.*

**Q2. Remote images in the Markdown preview too?** Obsidian loads them, so it would close a parity
row, but it changes what Markdown does today. Recommendation: **not in this batch**; if wanted,
the same Ask/Load model extends to Markdown in a later batch with its own parity run. *Default:
HTML only.*

**Q3. `http://` images?** Recommendation: **never fetched** — the user's IP, the URL and the image
travel in plain text, and old pages that still use http are mostly dead links. *Default: refused,
with the placeholder saying why.*

**Q4. `../` links.** Markdown refuses a parent walk (`links.odin:874`), and HTML sites use `../`
all the time. Recommendation: **allow `..` for local paths in both views** in a later change,
because the refusal protects nothing a user's own Ctrl+click needs protecting from (Explorer
reveals, nothing runs) — but that is a Markdown behaviour change. *Default: refused in this batch,
same as Markdown.*

**Q5. The View menu says "Markdown view" on an HTML tab.** Recommendation: rename the submenu
"Reading view" for every file type in a small follow-up. *Default: no change in this batch.*

**Q6. Drop `nav`/`aside`/`footer` like a browser's reader mode?** It makes real sites cleaner and
can hide content the user wanted. Recommendation: **no** — show everything; predictable beats
clever. *Default: shown.*

---

## 13. Risks

1. **The `md_pdoc` routing.** ~45 call sites must each pass the right Document. A wrong one shows
   as a selection, scroll or hit that is off for HTML only. Mitigation: the rule in §5.4, a site
   list in the T3 brief, the geometry assert, and a test per interaction.
2. **Markdown grammar drift.** A later change to `md_inline` or `md_cont_inline` can break the
   reader's round trip without touching an HTML file. Mitigation: `htmlfuzztest` runs in the
   sweep, so the Markdown change fails the HTML test.
3. **Lifetime of the shadow across reload and type change** — a use-after-free shape.
   Mitigation: one free site (`doc_close`), pointer-identity checks in `htmlviewtest`.
4. **Real pages look poor.** Modern sites are `div` soup with navigation lists at the top; the
   reader shows them faithfully, which can read badly. This is decision 1's trade, stated, not a
   bug. Wyatt's live pass on real saved pages decides whether Q6 comes back.
5. **WIC on untrusted bytes from the network.** Image decoding is an attack surface and runs
   in-process. Mitigation: consent first, https only, 8 MB cap, decode on a worker; the same
   decoder Explorer uses on downloaded files.
6. **Size.** The entity table and the converter are the bulk. Measured at T2 with a stop rule (§9).
