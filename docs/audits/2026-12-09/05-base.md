# 05-base — buffer, encoding, lexers, formatters

## Verdict

**The piece tree is sound. Damage comes in through the edges that feed it.**

- **Piece tree:** a new randomized model test ran 8 seeds × 20,000 ops. It covered boundary-biased and out-of-range edits, inserts of exactly `ADD_CHUNK_MIN` and around `ADD_CHUNK_MAX`, snapshot/restore and live `pt_view`s. It found zero content divergences. I proved the test can fail: a sabotaged `pt_delete` produced 3,799 divergences on the first seed. The test also showed the treap's heap order is violated after every mid-piece split. That is harmless today (depth stays logarithmic).
- **Formatters:** this is where the real damage is. Format Document **silently rewrites valid CSS into broken CSS** for three common shapes (`:not(:last-child)`, `.sass` files, unquoted `url()`). It **truncates XML declarations** that contain a `>`, so the DOCTYPE of an Illustrator SVG loses its closing `]>`. It **converts CRLF files to LF** behind `doc.eol`'s back.
- **Encoding:** the 4 KB head-only sniff is a textbook Shape A. A Windows-1252 file that is pure ASCII for its first 4 KB opens as UTF-8, shows mojibake, and then refuses Copy and Cut on any selection containing an accented character.
- **Lexers:** none is O(n²). All 121 runs (11 lexers × 11 patterns, each over a 1 MB line) took 0.18 s in total. CRLF breaks YAML outright, though: production hands every lexer the line *with* its `\r`, and no lexer test in the tree contains a `\r`.
- **Previous audit:** every 2026-08-04 finding in this slice that I checked is **still present**, and **none is in HANDOFF §5**.

## Known-bug root causes

**#6 — features keyed on file extension (in slice).** How a file gets its lexer, exactly:

- `highlight_lexer_for(path)` (`src/program/highlight.odin:367-376`) takes the substring after the last `.` of the **path**. It does a case-insensitive lookup in the hand-maintained table `EXT_LEXERS` (`highlight.odin:233-278`, 38 rows). The **only input is the path**. There is no content sniff, no per-document override, and no setting.
- That one function is called at 7 sites, and every one passes `doc.path`:
  - `highlight.odin:692` — `highlight_row_spans`, the per-row draw.
  - `lex_index.odin:135` — `lex_index_start`, which decides whether to build the background index.
  - `lex_index.odin:168` — `lex_index_valid`, which invalidates the index when the lexer changes.
  - `lex_index.odin:356` — `doc_lex_state_at`, which resolves resync state.
  - `doc.odin:5345`.
  - `markdown.odin:2212` — fence tags, via a pseudo-path `x.<tag>`.
  - `highlight.odin:332` — the startup self-check.
- The other gates are separate extension lists, so a fix has to touch each of them:
  - Table view (Ctrl+T): `doc_is_tabular` (`doc.odin:455-456`, `.csv .tsv .tab .psv`), consumed at `doc.odin:601` and `commands.odin:2007`.
  - Markdown views: `MARKDOWN_EXTS` / `doc_is_markdownish` (`doc.odin:465-467`).
  - Format Document: `format_kind_for` (`doc.odin:538-568`). It has its own extension lists, but it is the only gate that already has a content sniff (first non-space byte).
  - Status-bar language name: `LANG_NAMES` (`highlight.odin:393-443`).
- **Minimal fix shape:** add one per-document resolved "language" field (`Document.lang`, zero = derive from the extension). Set it from:
  - the extension, as today;
  - a cheap bounded sniff when the extension is `.txt`/none — e.g. ≥N of the first K lines start with a timestamp/level → log; a consistent delimiter count across the first K lines → CSV;
  - a manual "Set Language" command.

  Then make `highlight_lexer_for`, `doc_is_tabular`, `doc_is_markdownish` and `format_kind_for` read it instead of the path. `lex_index_valid`'s "lexer changed" check keeps working unchanged. The sniff must report `exact=false` when it runs out of sample, so it does not become another Shape A.
- **Formats with lexers today** (31 extensions → 10 grammars): log, json, xml/html, C/C++/C#/Java/JS/TS/Go/Rust/Odin/CSS/SQL (one `lex_c` engine + `Keyword_Set` tables), markdown (8 extensions), csv/tsv, ini/cfg/conf/env/gitignore/toml, yaml/yml, sh/bat/ps1.
- **Visible gaps:**
  - `.htm` is named "HTML" in `LANG_NAMES` but has no lexer.
  - `.scss`/`.sass` are formatted but not highlighted.
  - `.cmd`, `.jsx`, `.tsx`, `.mjs`, `.jsonc`, `.svg`, `.xaml`, `.csproj` and `.py` are plain.
- **Cost of adding a format, as input for user-definable highlighting:**
  - A C-family language is a `Keyword_Set` literal (~60–120 lines in `lex_c.odin`) + a 3-line adapter + a validator wrapper + one `EXT_LEXERS` row.
  - A new grammar is a whole file: 127 (`lex_delimited`) to 503 (`lex_shell`) lines, ~350 typical. Each file duplicates its own number/quote scanners, and the 2026-08-04 audit (03) found five of them have drifted.
  - There are no shared helpers, and `lex_c.odin` alone is 1,877 lines.
  - The cheapest user-definable path is **data, not code**: let users supply a `Keyword_Set`-shaped table (keywords/types/comment markers/string quotes) for the generic `lex_c` engine. That covers most "colour my config/DSL" requests without a plugin ABI.

**#1–#5, #7** are outside this slice. One tangential note on #7: if Wyatt's copy failures were on a file whose accented characters appear only after the first 4 KB, finding 05-05 would make Copy fail there in *every* view. That is speculative and not traced into the filter or preview copy paths.

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 05-01 | HIGH | VERIFIED | CSS formatter adds a space after every colon inside parens: `li:not(:last-child)` → `li:not(: last-child)`, an invalid selector |
| 05-02 | HIGH | VERIFIED | `.sass` (indented syntax) is routed to `css_format`, which collapses the whole file onto one line |
| 05-03 | HIGH | VERIFIED | `xml_format` ends `<!…>`/`<?…?>` at the first `>`; DOCTYPE internal subsets lose `]>` and PIs are truncated |
| 05-04 | HIGH | VERIFIED | Encoding sniff reads 4 KB only: a Windows-1252 file that is ASCII for 4 KB opens as UTF-8 → mojibake + Copy/Cut refuse |
| 05-05 | MEDIUM | VERIFIED | YAML lexer treats `\r` as content: on CRLF YAML, parent keys, `---` and block scalars are mis-coloured (11/19 probe lines) |
| 05-06 | MEDIUM | VERIFIED | Format Document emits LF into a CRLF document (mixed for XML/CSS verbatim parts); `doc.eol` still says CRLF |
| 05-07 | MEDIUM | VERIFIED | `xml_format` inserts whitespace into empty elements and replaces whitespace-only content |
| 05-08 | MEDIUM | VERIFIED | SCSS `#{…}` interpolation is formatted as nested blocks — output is not the same stylesheet |
| 05-09 | LOW | VERIFIED | CSV/TSV: the last column's numbers are never coloured on a CRLF file |
| 05-10 | LOW | VERIFIED | Treap heap order is violated after every mid-piece split (~12% of nodes); fix verified |
| 05-11 | LOW | VERIFIED | UTF-16 lone surrogates become U+FFFD on open and are rewritten on save without notice |
| 05-12 | LOW | VERIFIED | Markdown lexer colours intraword `_` and spaced `*` as emphasis (`my_var_name`, `2 * 3 * 4`) |
| 05-13 | LOW | VERIFIED | Rust lifetimes (`<'a>`, `&'a`) are lexed as char literals spanning to the next `'` |
| 05-14 | NIT | VERIFIED | A UTF-32LE BOM is detected as UTF-16LE (displays NULs; the bytes still round-trip on save) |
| 05-15 | NIT | VERIFIED | The base test suite leaks `pt_collect` buffers; the tracker's leak warnings are ignored, so a real leak would also pass |

**Previously reported (2026-08-04), re-checked, still unfixed, not in §5:**

| Prior | Sev | Item | Re-check |
|---|---|---|---|
| 04 | CRITICAL | `css_format` has no `url(` handling despite its header (`css_format.odin:13`) | Re-ran: `url(http://…)` minified → refused; multi-line → `url(http: //…)`, and `paren` stays stuck so every later selector colon gains a space (`b:hover` → `b: hover`, also via `url(//cdn…)`); `url(data:…;base64,…)` is split at `;` |
| 04 | HIGH | `html_format` refuses every page containing a void element | Re-ran: `<meta>`, `<br>` → `.Truncated`. Also refuses any `<script>` containing `<` |
| 04 | MEDIUM | `xml_format` deletes text outside the root (`xml_format.odin:217-223`) | Re-ran: `hello <b>x</b>` → `<b>x</b>`; `<r/>\ntrailing junk` → junk gone |
| 04 | LOW | `css_format` collapses spaces inside `url()` | Code unchanged |
| 03 | HIGH | Any edit permanently kills the lex index; Markdown/YAML resync always cap-hits to `.Normal` | Unchanged. Also `doc_lex_state_at` discards `cap_hit` (`lex_index.odin:361`) — Shape A |
| 03 | MEDIUM | YAML `"\n"` resync anchor makes every newline a candidate | Unchanged (`highlight.odin:273-274`) |
| 03 | MEDIUM / LOW ×2 | Number-scanner drift; single-quote escapes; `mk_leading_spaces` skips tabs | Unchanged |
| 05-platform | MEDIUM | `detect_line_ending(doc.original)` reads the mapping outside the SEH guard (`doc.odin:2278`) | Unchanged. Crashes exactly when the guarded head read at `:2231` just caught a fault |
| 01 | HIGH | Word navigation: uncapped, one `pt_read` per byte (`words.odin:43-63`) | Unchanged |
| 01 | MEDIUM | `pt_line_end` spins forever if `pt.length` ≠ tree size (`piecetable.odin:355-363`) | Unchanged. My first sabotage of the scratch copy (shrinking a piece) hung the model test, consistent with this |
| 01 | MEDIUM | Base scanners ignore `pt_read`'s return and `pt.fault` (`piecetable.odin:341,440,508`) | Unchanged |
| 01 | MEDIUM | Crash reporter takes the log mutex (`log.odin:135-146`) | Unchanged |
| 01 | LOW | UTF-16 odd trailing byte dropped | Re-ran: still dropped |
| 01 | LOW | `looks_utf8` accepts surrogates/overlongs | Re-ran: `ED A0 80` → UTF8 |
| 01 | LOW | `lines.odin` dead; `pt_view` ignores its allocator; negative `cap` unguarded; `pt_view_destroy` leaves a dangling header; `log` reads without the lock | All unchanged |

## Finding details

### 05-01 [HIGH, VERIFIED] CSS formatter breaks pseudo-classes nested in functional pseudo-classes

- **Where:** `src/base/css_format.odin:212-218`: `if paren > 0 || decl_colon(src, i) {append(&buf, ' ')}`.
- **Mechanism:** the comment says "Inside parens it is always a value (`(min-width: 600px)`)". That holds for media queries and false for `:not()`, `:is()`, `:where()`, `:has()` and `::slotted()`, whose arguments are selectors. Every `:` inside them gains a trailing space, and `: last-child` is not a pseudo-class.
- **Effect:** browsers drop a rule with an invalid selector, so the whole rule silently stops applying.
- **Trigger** (probe): `li:not(:last-child){margin:0}` → `li:not(: last-child) {…}`. Also `:is(h1,h2):hover` is fine, but `a:has(> img:first-child)` → `img: first-child`. `li:not(:last-child)` is in most real stylesheets.
- **Fix direction:** track whether the innermost paren was opened by a `:`-prefixed function (selector context) or not (value / media-feature context). Apply the "always a value" rule only in the latter.
- **Failing test:** `css_ok(t, "li:not(:last-child){margin:0}", 2, "li:not(:last-child) {\n  margin: 0\n}\n", …)`. The existing `test_css_format_colon_is_ambiguous` only covers top-level `a:hover`.

### 05-02 [HIGH, VERIFIED] `.sass` files are flattened

- **Where:** `src/program/doc.odin:541` routes `.sass` to `.Css`. `css_format` collapses all whitespace (`css_format.odin:106-113`) on the premise (header line 3) that whitespace is never significant. In the indented Sass syntax, indentation and newlines *are* the block structure.
- **Trigger** (probe): `"a\n  color: red\n  &:hover\n    color: blue\n"` → `"a color: red &: hover color: blue\n"`. No error, so the command reports `[FORMATTED]`. Undo restores the file, but nothing warns the user.
- **Fix:** drop `.sass` from `format_kind_for`, so it falls to `[NOTHING TO FORMAT]`.
- **Failing test:** a `fmtcmd`-style mode that formats a `.sass` buffer and asserts it is unchanged or refused.

### 05-03 [HIGH, VERIFIED] XML declarations, DOCTYPE subsets and PIs are cut at the first `>`

- **Where:** `src/base/xml_format.odin:79-84`. Any `<?` or `<!` token (other than a comment or CDATA) ends at the first `>`. It does not skip quotes, `[`…`]` internal subsets, or look for `?>`. The remainder becomes `.Text` at depth 0, which `xml_format.odin:217-223` discards.
- **Trigger:** an Adobe Illustrator SVG with the usual `<!DOCTYPE svg PUBLIC "…" "…" [ <!ENTITY ns_svg "…"> ]>` header. The output keeps `<!DOCTYPE … [` and the `<!ENTITY …>` lines but **loses `]>`**, so the file is no longer well-formed (probe `svg-illustrator`). Likewise `<?php echo "a>b"; ?>` → `<?php echo "a>` (probe `pi-with-gt`).
- **Fix direction:** for `<?`, scan to `?>`. For `<!DOCTYPE`, track `[`/`]` depth and quotes. Separately, make `.Text` at depth 0 that is not whitespace a hard error, not a drop. That also closes the 2026-08-04 top-level-text finding, and is the general backstop: nothing should be droppable.
- **Failing test:** `xml_format` of the SVG header above must contain `]>`; an XML-mode test asserting that no non-whitespace input byte is lost.

### 05-04 [HIGH, VERIFIED] Encoding detection is Shape A: a confident UTF-8 answer from a 4 KB sample

- **Where:** `src/base/encoding.odin:31` (`SNIFF :: 4096`) and `:85-116`. Called at `doc.odin:2234` (mapped) and `:2236`. The unmapped path passes the whole file, but `detect_encoding` still caps at 4096.
- **Mechanism:** with no BOM and a pure-ASCII head, `looks_utf8(head)` is true, so the result is `.UTF8` with no "I only looked at 4 KB" signal. The UTF-8 path does not transcode (`encoding.odin:237-239`), so the file's CP1252 high bytes sit raw in the buffer as invalid UTF-8.
- **Consequences:**
  - (a) They render as replacement glyphs.
  - (b) `clipboard_set_text` refuses any selection containing one (`platform/clipboard.odin:18-25`, `MB_ERR_INVALID_CHARS`). Copy fails, and Cut refuses (`commands.odin:1661-1665`), including Ctrl+A, Ctrl+C.
  - (c) If the user types a non-ASCII character and saves, the file ends up mixing CP1252 and UTF-8.
- **Trigger:** an Excel "CSV (Comma delimited)" export (ANSI) whose first accented name is past row ~60. Probe: 5,000 bytes of `a` with `0xE9` at offset 4500 → `.UTF8`.
- The status bar says "UTF-8" with no hint. Encoding ▸ Reopen As is the escape hatch, but only once the user realises.
- **Fix direction:**
  - For files under `FILE_MMAP_THRESHOLD`, which are copied into private memory anyway, validate the whole buffer (a 16 MB UTF-8 validation is a few ms).
  - Above it, validate a bounded number of additional samples (middle, tail) and report `exact=false`, so the UI can say "UTF-8 (guessed)".
- **Failing test:** `detect_encoding` on 4096 × `'a'` + `"caf\xE9"` must return `.CP1252`. Today it returns `.UTF8`.

### 05-05 [MEDIUM, VERIFIED] YAML lexer is broken on CRLF files

- **Where:** `src/base/lex_yaml.odin:75`. `ym_is_ws` is space/tab only. It is used for:
  - the key terminator (`:249`, `':'` must be followed by whitespace or EOL);
  - block-scalar trailing content (`:199-200`);
  - the doc marker (`:166`);
  - blankness (`:214-215`).
- **Production passes the `\r`:** `lex_index.odin:104-113` lexes `c[pos:nl]`, and the draw path's `doc_row_lex_extent` (`doc.odin:5182`) uses `pt_line_end_cap`, which also stops at `\n`.
- **Effect on CRLF YAML** (probe, LF vs CRLF diff):
  - Every mapping key with no inline value (`services:\r`, `ports:\r`) gets no tokens.
  - `---\r` is uncoloured.
  - `script: |\r` never opens the block scalar, so its body is lexed as YAML.
  - A blank `\r` line inside a scalar ends it.
- Result: 11 of 19 lines differ.
- **Why tests missed it:** `grep '\r'` over `src/base/lex_*_test.odin` → **0** matches.
- **Fix:** treat `\r` as whitespace in `ym_is_ws`, or strip one trailing `\r` at the lexer call sites (one place: `highlight_row_spans` + the two worker/resync loops). Stripping at the call sites fixes every lexer at once.
- **Failing test:** the differential harness in the scratch dir (`zz_audit_crlf_test.odin`), which lexes a document with LF and CRLF and requires identical tokens (clipped) and identical states.

### 05-06 [MEDIUM, VERIFIED] Format Document silently changes a CRLF document's line endings

- **Where:** all four formatters emit `'\n'` (`css_format.odin:46`, `xml_format.odin:204`, `json_format`). `commands.odin:1903` inserts `out` verbatim; it never passes through `convert_line_endings(out, doc.eol)`.
- **Effect on a CRLF `.json`:** the buffer becomes all-LF while `doc.eol` (status bar, menu check) still says CRLF. The next Enter inserts `\r\n` (`doc.odin:3757`), so the file is now mixed.
- For XML and CSS, verbatim regions keep their `\r` (probes `crlf`, `crlf-comment`), so the output is mixed immediately.
- The same path also makes `unchanged` (`:1874`) false on an already-formatted CRLF file, so the command never says "already formatted" there.
- **Fix:** `if doc.eol == .CRLF {out = convert_line_endings(out, .CRLF)}` before the comparison.
- **Failing test:** format a CRLF JSON buffer through the command and assert no lone `\n` in the result.

### 05-07 [MEDIUM, VERIFIED] `xml_format` changes empty and whitespace-only element content

- **Where:** `xml_format.odin:257-268`. An element whose direct content is empty or whitespace-only has `has_text=false`, so it is laid out. That puts its close tag on a new indented line.
- **Probe:** `<name></name>` → `<name>\n  </name>` (the empty string becomes `"\n  "`). `<sep> </sep>` → the significant space is replaced by a newline and indent.
- **Why it matters:** empty-string config values (`.csproj` `<DefineConstants></DefineConstants>`, `.resx`, Android string resources) change meaning for any consumer that does not trim.
- **Fix:** an element with no child *elements* goes out verbatim.
- **Failing test:** `xml_format("<r><a></a></r>")` must contain `<a></a>`.

### 05-08 [MEDIUM, VERIFIED] SCSS interpolation is mangled

- **Where:** `css_format.odin:179-189` treats every `{` as a block open.
- **Probe:** `.a-#{$n}{width:#{$w}px}` → `.a-# {\n  $n\n}\n\n {\n  width:# {…`. That is no longer the same SCSS.
- **Fix:** copy `#{…}` verbatim, as is done for strings.
- **Failing test:** the input above round-trips its interpolations.

### 05-09 [LOW, VERIFIED] CSV/TSV: the last column is never coloured as a number on CRLF files

- **Where:** `lex_delimited.odin:117-120`. The field ends at the line end, so a field reading `4.5\r` fails `ld_field_is_number`.
- Excel's CSVs are CRLF, so the last numeric column is always plain.
- The same call-site `\r` strip from 05-05 fixes this.

### 05-10 [LOW, VERIFIED] Treap heap order is violated after splits

- **Where:** `piecetable.odin:157-162`. A mid-piece split frees `t` and builds the two halves with **fresh random priorities** (`mk` → `rprio`). The merged subtree is returned into a recursion whose ancestor, at lower priority, adopts it as a child.
- **Measured** (scratch `audit_pt_depth_patterns`, 100k ops): heap violations of 24,820–30,195 per tree on scattered inserts and deletes. Max depth was 70 (avg 28) versus ~45 for a proper treap.
- Correctness is unaffected (the model test is clean), and the depth is still logarithmic in practice. But the O(log n) guarantee the header cites rests on heap order, and nothing checks it.
- **Fix, verified in scratch:** both halves inherit `t.priority`. This gave 0 violations, unchanged depth, and the model test stayed clean.
- **Failing test:** the invariant checker in `zz_audit_pt_test.odin`, which asserts `child.priority <= parent.priority`.

### 05-11 [LOW, VERIFIED] Lone UTF-16 surrogates are rewritten silently

- **Where:** `encoding.odin:264-280`. An unpaired surrogate becomes `rune(unit)`, and `utf8.encode_rune` emits U+FFFD.
- On save, `FFFD` is written. The probe shows `00 D8` becomes `FD FF`, with no lossy count.
- It sits beside the already-registered odd-byte drop. The same fix applies: a `lossy` result on decode.

### 05-12 [LOW, VERIFIED] Markdown emphasis false positives

- **Probe:** `my_var_name and file_name_here.txt` colours `_var_` and `_here.` as emphasis, and `2 * 3 * 4` colours ` 3 `.
- CommonMark forbids intraword `_` emphasis and requires left-flanking delimiters. Every snake_case identifier in prose is tinted.
- **Fix:** apply the flanking rules (no `_` opener/closer adjacent to alphanumerics; no `*` opener followed by whitespace).

### 05-13 [LOW, VERIFIED] Rust lifetimes mis-coloured

- **Probe:** `impl<'a> Foo<'a>` → `'a> Foo<'` is a String token.
- The cross-line state stayed correct in all five probe lines, so this is visual only. Every generic Rust signature is affected.
- **Fix:** in `RUST_KW` mode, `'` followed by an identifier and then a non-`'` byte is a lifetime.

### 05-14 [NIT] A UTF-32LE BOM (`FF FE 00 00`) is read as UTF-16LE

`encoding.odin:78`. The file displays interleaved NULs. Save round-trips the bytes (BMP and astral both checked by reasoning over the unit pairs), so it is display only.

### 05-15 [NIT] Test hygiene

`odin test src\base` prints `+++ leak` warnings from `pt_collect` in several `test_pt_*` cases and still reports success. A real leak in base code would be equally invisible. Free the buffers or fail on tracker leaks.

## Test-suite judgement (key invariants)

1. **Buffer equals a byte model after arbitrary edits:** no randomized test in the repo; the example tests could miss most split bugs. A model test now exists in the scratch dir (proven to fail under sabotage) and should be moved in.
2. **Treap heap order / `sub` sums:** never asserted in the repo. Heap order is violated (05-10).
3. **`pt_view` survives edits:** `test_pt_view_survives_edits` reads after edits and would fail. Adequate.
4. **CSS formatter preserves content:** `test_css_format_preserves_content` uses only `url(a b.png)` and passes by accident (as noted in 2026-08-04). It cannot fail for 05-01, 05-08 or the `url()` bug.
5. **XML formatter never touches text:** has no empty element, DOCTYPE subset, PI or top-level text case. It cannot fail for 05-03 or 05-07.
6. **Lexer LF/CRLF parity:** zero lexer tests contain `\r`.
7. **Encoding detection:** every case is shorter than `SNIFF`, so the Shape A case is unreachable by the tests.
8. **Format idempotence:** tested for CSS and XML. Adequate for what it claims.

## Not covered

- I did not exercise `>4 GB` offsets live. By reading, all offsets are `int` (64-bit); the only narrow type is `Piece.chunk: i32` (chunk count), which is safe.
- I did not test mapped originals that shrink underneath (platform slice), `sfnt.odin`, or `json_format` beyond the probes (it refuses JSONC/NaN/BOM loudly and preserves number text verbatim — clean).
- I did not reproduce 05-04 through the GUI or headless exe; it was verified at the function level plus the code trace.
- I did not run lexer token-cap/state interaction tests again; I accepted 2026-08-04 audit 03's "checked and sound" for those.

Scratch artifacts (reusable): `C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\05-base\base\zz_audit_pt_test.odin` (randomized model + depth/heap stats), `zz_audit_crlf_test.odin` (LF/CRLF differential + 1 MB-line timing), `zz_audit_misc_test.odin` and `zz_audit_fmt2_test.odin` (formatter/encoding probes), `zz_audit_rust_test.odin`. Run with `odin test base -collection:src=E:\Code\Newtpad\src -define:ODIN_TEST_NAMES=base.<name>` from the `05-base` directory.
