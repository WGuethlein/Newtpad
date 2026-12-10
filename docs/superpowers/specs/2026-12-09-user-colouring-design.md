# SPEC 1: More built-in colouring, and user-definable colouring ("linting")

Status: design spec for owner review. It assumes `feat/file-type` (v0.99.0, worktree `agent-ac270dfd…`) is merged first. In the citations, `ft:` means a file:line on that branch and `main:` means v0.96.0.

## 1.1 What exists

**Built-in lexers and the file types they serve.** After the file-type branch, the source is `FILE_TYPES`, ft:`src/program/highlight.odin:245-277`, one row per `File_Type` from ft:`filetype.odin:33-65`. All lexers are pure procs in `src/base`.

| Lexer (base) | File_Type rows | Cross-line state |
|---|---|---|
| `lex_log` (pattern-based) | Log | none |
| `lex_json` | Json | none |
| `lex_xml` | Xml, Html | `<!-- -->`, anchor `-->` with no validator |
| `lex_c` + `Keyword_Set` (main:`lex_c.odin:90`) | C, Cpp, CSharp, Java, JavaScript, TypeScript, Go, Rust, Odin, Css, Sql | `/* */`; Rust and Odin nest (depth kept in the state byte); anchor `*/` + `lex_c_resync_valid` (main:`lex_c.odin:869`) |
| `lex_markdown` | Markdown | fences; the validator always rejects |
| `lex_delimited` | Csv, Tsv, Csv_Semicolon, Psv | none |
| `lex_config` | Ini, Toml, Env, Config | none (TOML multi-line strings are not understood) |
| `lex_yaml` | Yaml | block scalars; the validator always rejects |
| `lex_shell` + `Shell_Set` | Shell, Batch, PowerShell | only PowerShell's `<# #>`, anchor `#>` |
| none | Plain, **Python** and Sass (name only) | — |

**How spans reach the draw.**
- `doc_draw` (main:`doc.odin:5822/5850`) gets the row's starting state from `doc_lex_state_at`.
- `highlight_row_spans` (ft:`highlight.odin:556`) runs `doc_lexer(doc)`.
- Each `Token{start,len,kind}` (main:`lex.odin:66`) becomes a `Text_Span` through `TOKEN_KIND_ROLE` (ft:`highlight.odin:329`) and `g_theme`.
- At main:`doc.odin:5865-5871` the row merges three producers with **links > lexer > rules** (`highlight_merge_row`, ft:`highlight.odin:524`). The merge is capped at `HL_MERGE_MAX_PRODUCERS = 3` and `HL_MAX_ROW_TOKENS = 512`. Past the cap, colouring stops but the row still draws.

**Per-line state model.**
- `Lex_State` is exactly one byte (main:`lex.odin:55-59`, `#assert`). Lexers can treat the raw byte as a small integer; `lex_c` keeps nesting depth there.
- Small files get `Lex_State_Index` (main:`lex_index.odin:48`): a worker thread over `doc.original` records one state per line plus `opens`. It is valid only while `revision` and `lexer` identity are unchanged (`lex_index_valid`, `:162`).
- Huge or mapped files, and every file after its first edit, use `lex_resync_state` (`:437`). It scans backwards up to `LEX_RESYNC_WINDOW` (64 KiB), or 4 KiB in the filter view, for `resync_anchor`, validates each candidate (capped at 256 candidates and 64 KiB), and lexes forward. If no anchor is found it is a cap hit and the state is `.Normal`.
- **Lexer identity is load-bearing.** It is compared in `lex_index_valid` (`:168`), in `doc_type_set` (ft:`filetype.odin:422`, which restarts the index), and in the markdown layout-cache key (`Md_Layout.fence_lex`, main:`markdown.odin:3168`).

**`rules.txt`** (main:`src/program/rules.odin`):
- **Can express:** a literal, case-sensitive substring mapped to a `Color_Role` name.
  - Matched anywhere in every visible row of every file type.
  - Longest match at a position wins; the last duplicate line wins.
- **Cannot express:** anchors, wildcards, character classes, case folding, captures, per-file-type scoping, multi-line constructs, or colouring a word that a lexer already coloured (rules sit below the lexer).
- **Caps:**
  - `RULES_MAX` 64 rules (one u64 mask), `:65`.
  - `RULES_PATTERN_MAX` 64 bytes, `:71`.
  - `RULES_MAX_ROW_SPANS` 256, `:83`.
  - `RULES_MAX_ROW_PROBES` 4096, `:115`; the adversarial worst case is about 0.4 ms per frame in release.
- **Reload:** on save through `rules_reload_if_active` (main:`commands.odin:678`, and the watcher at `main.odin:1451`). Refused lines are counted and reported in a note.

## 1.2 More built-in formats: ranked, with the cheapest honest vehicle for each

**Demand evidence is thin per language.**
- Python is the only named gap. It has been "the most likely single objection in a launch thread" since `docs/marketing/marketable-features.md:272`, and it was caught by the coverage test (main:`highlight.odin:344-361`).
- Otherwise the audience is the log, config, data and scratchpad crowd (`research/demand-side-feature-research.md` §A, §B5, and §C "Highlighting / color rules… disproportionately loved by log users").
- Competitor report 02 Part A #7 and B5.

The ranking therefore weighs that audience over language popularity. There are three vehicles:
- **EXT**: add an extension row to an existing type. Cost is near zero.
- **DATA**: a definition in the new format, shipped embedded with `#load`. Cost is about 30–80 lines of data plus a golden fixture.
- **HAND**: a new hand-written lexer. Cost is about 350 lines (05-base: "127–503 lines, ~350 typical… no shared helpers").

| Rank | Format | Vehicle | Notes |
|---|---|---|---|
| 1 | **Python** `.py .pyw .pyi`, shebang | DATA | Triple-quoted strings are toggle regions (§1.3.6). f-string interpolation stays string-coloured (an honest gap). |
| 2 | **JSON Lines** `.jsonl .ndjson` | EXT → Json | `lex_json` is line-local, so it is exactly right. High value for log users. |
| 3 | JSONC `.jsonc`, `tsconfig.json`-style comments | DATA | `//` and `/* */` plus JSON keys via a match. |
| 4 | **diff/patch** `.diff .patch` | DATA | Line-start matches only: `+` Success, `-` Danger, `@@` Accent, headers Md_Heading. |
| 5 | **Windows .reg** | DATA | `[HKEY_…]` sections, `"name"=dword:` values. Squarely Windows. |
| 6 | **IIS W3C log**, Apache/nginx **access log**, **syslog** (RFC 3164/5424) | DATA (log formats) | Detected by content. These are the dogfood for the log half of the format. |
| 7 | `.properties .editorconfig .gitattributes .npmrc` | EXT → Config | `lex_config` already handles `key=value` and `#` comments. |
| 8 | Dockerfile (`Dockerfile`, `*.dockerfile`) | DATA | Filename claim; case-insensitive instructions at line start. |
| 9 | nginx conf (`nginx.conf`, by content) | DATA | `.conf` stays Config unless content detection matches. |
| 10 | Makefile (`Makefile`, `GNUmakefile`, `*.mk`) | DATA | Targets via `^[\w.-]+:`, `$(VAR)`. |
| 11 | `.jsx .tsx .mjs .cjs` / `.psm1 .psd1` / `.bash .zsh` | EXT → JS/TS / PowerShell / Shell | Zero cost. JSX tags are not coloured. |
| 12 | Lua | DATA | `--[[ ]]`, `[[ ]]`; both end in `]]`, which gives one anchor. |
| 13 | CMake (`CMakeLists.txt`, `.cmake`) | DATA | |
| 14 | Ruby | DATA (partial) | Heredocs and `%w[]` are not expressible. The gaps are stated in the file header. |
| 15 | PHP | defer | Mixed HTML and PHP needs nested grammars, which the format forbids by design. |
| — | Windows event exports | none | `.evtx` is binary and out of scope. Event Viewer's CSV and XML exports already get CSV and XML. |
| — | Batch, SQL, PowerShell, Go, Rust, C#, Java | already HAND | Unchanged. |

**About 80% of the candidate list (11 of 13 DATA or EXT rows) is expressible as data.** That is the proof the format is worth having.

**Recommendation on existing hand lexers:** do **not** migrate them now. They are tested, and some carry features the format deliberately lacks: JS regex literals, Rust lifetimes, `type_intro`, YAML block scalars. Revisit a `lex_c` keyword-set migration only once the engine's golden suite exists, as a size win under principle 5.

## 1.3 The format

**Resolution of the three proposals.**
- **Taken from 02:** a declarative, line-oriented file of rules and regions, roles not RGB, delimited regions as the only multi-line primitive, samples validated at load, and hot reload.
- **Taken from 01:** the `languages\*.lang` location and name, the `rules.txt` precedent, an explicit amendment to the plugin lock, and "no regex engine on the frame path".
- **Taken from 05:** the "data, not code" engine shape (a `Keyword_Set`-like table feeding one generic engine).
- **Rejected from 02:** general regex and inline TOML tables.
- **Rejected from 01:** "no patterns at all". The 02 log sketch cannot be written without captures and character classes.

The result: **a strict TOML subset (so the file itself highlights as TOML), interpreted by one generic base-layer engine, with a small possessive pattern language instead of regex.**

### 1.3.1 Location, discovery, reload

- **Location:** `%APPDATA%\Newtpad\languages\*.lang`, built through `session_dir()` so `NEWTPAD_SESSION_DIR` redirects it. This mirrors `themes_dir` (main:`theme.odin:525`).
- **Discovery:**
  - The folder is read at startup after the theme loads.
  - At most `LANG_USER_MAX = 32` files are loaded, sorted by filename. The 33rd and later are skipped with a notice.
  - Built-in definitions are embedded (`#load` of `src/program/langs/*.lang`) and compiled at startup before user files.
- **Hot reload:**
  - Saving any file under the languages folder inside Newtpad calls `langs_reload_if_active(app, path)` next to the theme and rules hooks (main:`commands.odin:672-678`), and also from the watcher path (`main.odin:1451`).
  - On reload, every file is reparsed. Definitions keep their slot by `id` (§1.3.7).
  - Documents not pinned by the user re-resolve their type with a new `Resolve_Why.Langs_Changed`.
- **A user file with the same `id` as a built-in DATA definition replaces it** (decision D3). Hand lexers cannot be replaced.

### 1.3.2 File grammar (complete)

```
file     := line* EOF
line     := WS* ( comment | header | pair )? WS* comment? EOL        -- one key per line
comment  := '#' <any byte but EOL>*
header   := '[' WS* name WS* ']' | '[[' WS* name WS* ']]'
name     := 'files' | 'detect' | 'syntax' | 'levels'                  -- single tables
          | 'keywords' | 'region' | 'match' | 'sample'                -- arrays of tables ([[...]])
pair     := key WS* '=' WS* value
key      := [A-Za-z0-9_-]{1,48}                                        -- in [levels]: the level word
value    := basic | literal | integer | bool | array
basic    := '"' ( [^"\\\n] | '\\' ( '"' | '\\' | 'n' | 't' ) )* '"'
literal  := "'" [^'\n]* "'"                     -- TOML literal string: patterns go here, no escaping
integer  := [0-9]{1,6}
bool     := 'true' | 'false'
array    := '[' WS_NL* ( value ( WS_NL* ',' WS_NL* value )* ( WS_NL* ',' )? )? WS_NL* ']'
                                                -- may span lines; comments allowed between elements
```

- No inline tables, no dotted keys, no dates, no floats, no multi-line strings.
- A value of a type the key does not take is a parse error.
- **Encoding:** UTF-8. A BOM is skipped. CRLF is accepted.

### 1.3.3 Keys (complete)

**Top level** (before any header):

| Key | Required | Meaning |
|---|---|---|
| `format = 1` | yes, and must be the first pair | Format version (§1.3.10). |
| `id` | yes | `[a-z0-9-]{1,32}`. Stable key; `filetypes.txt` stores it as `lang:<id>`. |
| `name` | yes | ≤ 40 bytes. Status cell and picker label. |

**`[files]`**
- `extensions = [".py", …]` — ≤ 16 entries, case-insensitive.
- `filenames = ["Dockerfile", …]` — ≤ 16, whole basename, case-insensitive.
- `fence = ["python","py"]` — ≤ 8 markdown info strings.

**`[detect]`** — only consulted for generic names (§1.3.8).
- `shebang = ["python3", …]` — matches when line 1 starts with `#!` and its last path word or `env` argument equals an entry.
- `first_line = 'pattern'` — matched against the first non-blank line.
- `sample_line = 'pattern'` with `min_matches = N` (1–8) — at least N of the first 8 non-blank lines match.

**`[syntax]`**

| Key | Default | Meaning |
|---|---|---|
| `word_chars` | `"_"` | Extra bytes that continue a word, besides ASCII letters, digits and bytes ≥ 0x80. |
| `line_comment` | — | ≤ 4 markers, each ≤ 8 bytes. |
| `line_comment_at_start` | false | Only after leading whitespace (batch `REM`/`::` style). |
| `numbers` | true | Use the shared number scanner. |
| `number_separator` | `""` | One byte, for example `"_"`. |
| `operators` | `""` | Byte set coloured `Syn_Punct`. Becomes `Syn_Operator` once SPEC 2 batch 3 adds that role. |
| `punctuation` | `""` | Byte set coloured `Syn_Punct`. |

**`[[keywords]]`** (≤ 16 groups, ≤ 2048 words in total, each word ≤ 48 bytes)
- `role = "Role_Name"`
- `words = [ … ]`
- `case = "sensitive" | "insensitive"` (default sensitive)

**`[[region]]`** (≤ 16 in total, of which ≤ 15 may be `multiline = true`)
- `role`
- `begin`, ≤ 8 bytes, a literal.
- `end`, ≤ 8 bytes, a literal. Omitted means "to the end of the line" (a line comment with its own role).
- `escape`, one byte or `""`.
- `multiline` (default false; a non-multiline region also ends at EOL when unterminated).
- `nest` (default false; only meaningful when begin ≠ end).
- `prefix` (default `""`): up to 2 bytes from this set may immediately precede `begin` and are coloured with the region (Python's `rb"…"`).

**`[[match]]`** (≤ 32)
- `pattern = '…'`
- Either `role = "Role"` (the whole match) or `roles = ["", "Role", "@level", …]` (index *i* = capture group *i*; `""` = uncoloured; `roles[0]` = the whole match).
- `case = "insensitive"`
- `to_eol = true` (the span runs from the match start to the end of the line, for "colour the whole line" log rules).

**`[levels]`** (≤ 64): `WORD = "Role"`, matched case-insensitively against a capture whose role is `"@level"`. Unknown words stay uncoloured.

**`[[sample]]`** (≤ 16)
- `line = '…'`
- `expect = ["substring=Role", …]` — split at the last `=`, the `rules.txt` convention.
- Checked at load. A mismatch is a **warning notice**; the definition still loads (lnav's precedent: a sample is documentation that can rot, not a syntax error).

**Role names.** Accepted case-insensitively, through `theme_role_keys` (main:`theme.odin:578`):
- **Foreground roles only:** the nine `Syn_*`, `Text_Primary`, `Text_Secondary`, `Text_Muted`, `Text_Dim`, `Text_Bright`, `Accent`, `Link`, `Warning`, `Danger`, `Success`, `Md_Heading`, `Md_Code`, `Md_Italic`, `Md_Quote`, `Bookmark`.
- Fill roles (`Bg_*`, `Border_*`, `Selection_*`, `Caret`, `Focus_Ring`, `Scrollbar_Thumb`, `Table_Zebra`, `Find_Match_Bg`, `Match_Mark`, `Accent_Wash`, `Md_Code_Bg`, `Md_Rule`) are **errors** (ui-spec §17.1).
- A value starting with `#` is the error "roles, not colours".

**Engine precedence at each byte position, outside a region:**
1. Line comment marker.
2. Region begin, longest first (with prefix).
3. `[[match]]` rules in file order.
4. Number.
5. Word (keyword lookup).
6. Operator or punctuation byte.
7. Otherwise advance.

Inside a region, only its `escape`, its `end` and (when `nest`) its `begin` are recognised. Consequence: a match can never start inside a string or comment, which is the same as the built-in lexers.

### 1.3.4 Patterns: no regex on the draw path

**Decision: user rules do not use `core:text/regex`.** Three reasons:
- **Capture renumbering bug.** It renumbers captures when a group does not participate (`docs/odin-regex-capture-bug.md`, LANG-02). The `@level` mapping depends on group numbers.
- **Cost on the frame path.** It is a Pike VM, so there is no exponential blow-up (09, "checked and clean"), but it costs O(input × program). `find.odin:70-81` measures 7.8–11 ms per 48 KB for `(the|fox|dog)+x`. At 32 rules over a 60-row viewport that is several frames.
- **Different semantics.** It is block- not line-scoped (09-01).

Instead, Newtpad patterns are a hand-rolled (dependency bar: hand-roll), possessive, PEG-style subset that is linear per start position.

```
pattern := '^'? seq
seq     := item*
item    := atom quant?
atom    := lit | class | '(' alt ')' | '\b'
alt     := seq ( '|' seq )*                 -- ordered choice: first alternative that matches is COMMITTED
lit     := <byte not in metachars> | '\' metachar | '\t'
class   := '.' | '\d' | '\D' | '\w' | '\W' | '\s' | '\S' | '\h' (hex) | '\H' | '\a' (alpha) | '\u' (upper) | '\l' (lower)
         | '[' '^'? ( ch ( '-' ch )? )+ ']'           -- ch: lit or \d \w \s \h inside the set
quant   := '?' | '*' | '+' | '{' n '}' | '{' n ',' m? '}'      -- n,m <= 255; all POSSESSIVE (greedy, never give back)
metachars := \ . [ ] ( ) | ? * + { } ^
```

**Semantics:**
- `^` means the start of the slice handed to the lexer.
- `\b` uses `word_chars`.
- `.` and negated classes consume one whole UTF-8 sequence, which avoids 09-06's codepoint split.
- `case = "insensitive"` folds ASCII only.
- Groups are numbered by `(` position. A group that does not participate reports an empty capture, which deliberately avoids Odin's bug.
- A repeated group stops when an iteration consumes nothing.

**Compile-time caps** (errors with the file line):
- pattern ≤ 200 bytes
- ≤ 64 nodes
- ≤ 9 groups
- group nesting ≤ 4
- `{n,m}` ≤ 255
- `^` only first

**What possessive means for authors** (stated in the seed file):
- `\w+x` never matches, because `\w+` eats the `x`.
- Put longer alternatives first: `(ms|s)`, not `(s|ms)`.

**Every 02 sketch translates** (§1.3.11). The four rewrites needed: `(?:…)` becomes `(…)`, `[0-9a-f]` becomes `\h`, roles become real role names, and inline tables become `roles = [...]`.

**Per-row budget (the hard bound).**
- Each pattern step (one atom tested against one byte) increments a step counter. `LANG_ROW_STEPS = 8192` per lexer call, shared by all `[[match]]` rules on that call.
- A 256-bit FIRST set per rule, combined into `match_first: [256]u32`, skips positions where no rule can start. `^` rules are tried only at offset 0.
- **At the budget:**
  - The engine emits no more match spans for the rest of that call.
  - It keeps the structural scan (comments, regions, words), so `state_out` is always correct: matches never change state.
  - It increments `def.budget_hits` atomically.
- **Making the cut-off visible (Shape A):** the first hit per definition per session raises one note: `[python.lang:41: a [[match]] rule is too slow for some lines — those lines are drawn partly uncoloured]`. The rule named is the one that spent the most steps. Its line is recorded at compile time.
- **Worst case:** 8192 steps × (rows per frame), the same shape as `RULES_MAX_ROW_PROBES` (main:`rules.odin:115`). The gate in §1.7 holds a definition at its caps to ≤ 1 ms per frame in release.

### 1.3.5 Log formats: unify with `rules.txt`?

**Decision: no. `rules.txt` stays the simple, global, literal, lowest-priority layer.**
- **Different scope.** `rules.txt` applies to every file regardless of type. That is what "colour TODO everywhere" users want, and it is the "disproportionately loved" feature. A definition is per type.
- **Different cost model.** Literal multi-pattern matching with two index tables; nothing to learn.
- **Merging is worse either way.** It would force users to write a definition to colour one word, or give `rules.txt` a second syntax.

Log formats are `.lang` files with `[[match]]` + `[levels]` + `[detect]`. `rules.txt` keeps working on top of them (lexer > rules), and the seed header's rule 3 already explains that. Make the merge cap explicit: `HL_MERGE_MAX_PRODUCERS` stays 3, because a definition is the lexer producer, not a fourth producer.

### 1.3.6 Multi-line state: bounded, per line, resyncable

**State encoding in the one `Lex_State` byte:**
- `0` is Normal.
- Otherwise the low 4 bits hold the multiline region number *k* (1..15) and the high 4 bits hold the nesting depth minus 1 (0..15, saturating).
- At most 1 + 15×16 states. Nothing widens `Lex_State`, so the "must stay one byte" rule (main:`lex.odin:39-54`) holds, and `Lex_State_Index` and `opens` work unchanged.

**Index (small files):** unchanged. The worker calls the definition's trampoline. It is always exact.

**Resync (huge, mapped or edited files).** Anchors are derived from the definition, never written by the user:
- **Asymmetric multiline regions** (begin ≠ end):
  - The anchor set is the distinct `end` strings.
  - Validator `base.lang_resync_valid(def, line, candidate_end)` mirrors `lex_c_resync_valid`: lex the candidate's physical line from Normal; reject if the candidate end is inside a String-like region span or strictly inside a line comment.
  - Reject always when the region that the anchor closes is `nest = true`. That is the same false-accept argument as main:`lex_c.odin:852-868`.
- **Symmetric regions** (`"""`, `'''`) are **toggle regions** and have no unambiguous anchor. They are registered stateful with a validator that always rejects, which is markdown's and YAML's existing policy (ft:`highlight.odin:227-239`).
  - Small unedited files stay exact.
  - Huge files, and any file over 64 KiB after its first edit, cap-hit to Normal.
  - Stated in the seed file and in HANDOFF.
- **More than one distinct anchor:** generalise `lex_resync_state(…, anchor: string, …)` (main:`lex_index.odin:437`) to `anchors: []string` (scan for any). `Type_Info.resync_anchor` becomes `resync_anchors: []string`. Built-in rows keep one-element lists.

**Cost guarantee:** the resync stays bounded by the same three-window term (`lex_index.odin:402-406`). No user construct can make scrolling O(file): the worst case is a disclosed mis-colour, never a scan.

**Risk to fix separately:** "any edit permanently kills the lex index" (05, prior-03, unchanged). It turns every edited Python file over 64 KiB into the cap-hit case. Recommend a debounced index restart after edits, which also helps markdown and YAML. It is outside this spec.

### 1.3.7 Registration through the file-type table (overlap: `feat/file-type`)

- **`File_Type`** (ft:`filetype.odin:33`) gains:
  - named built-in DATA rows: `Diff, Registry, Iis_Log, Access_Log, Syslog, Dockerfile, Makefile, Lua, Jsonc, Nginx, Cmake, Ruby`. `Python` already exists.
  - 32 reserved members `User_00 … User_31`.
- **`FILE_TYPES`** stays the total enumerated array. User rows are written at load: `name`, `key = "lang:<id>"`, `lexer`, `stateful`, `resync_anchors`, `resync_validate`. An unloaded user row has `name = ""` and is invisible.
- **`Type_Info` gains:**
  - `lang_slot: i8` (-1 = none)
  - `fences: []string` — also the general fix for MD-09; `md_fence_lexer` (main:`markdown.odin:2183`) resolves through it instead of the alias switch.
  - `user: bool`
- **Lexer identity.** `Lexer_Proc` (ft:`highlight.odin:28`) has no context pointer, and identity is load-bearing (§1.1). So: `LANG_SLOTS :: 48` (16 built-in DATA + 32 user) explicit one-line trampolines `lang_lex_00 … lang_lex_47`, plus matching validators.
  - Trampoline `k` calls `base.lex_lang(&g_langs[k].def, …)`.
  - A slot's proc pointer is stable across reloads; the slot is chosen by `id`.
  - The alternative is adding `ctx: rawptr` to `Lexer_Proc`. It would collapse about 25 existing adapters, but it touches `lex_index`, `filetype`, `markdown` and every adapter in a branch-heavy week. Recommendation: trampolines now, `ctx` as a later cleanup.
- **Reload ordering** (worker safety: `Lang_Def` is read by index threads):
  1. For each document whose `doc_type_info(doc).lang_slot == k`, `lex_index_stop` (it joins).
  2. Swap the slot's def and free the old one.
  3. Bump `g_lang_gen`.
  4. `lex_index_restart`.
  - `g_lang_gen` must join the markdown layout-cache key beside `theme` (`Md_Layout`, main:`markdown.odin:3163`), because `fence_lex` keeps the same pointer while the definition changes.
- **Roles beyond `Token_Kind`.**
  - `Token_Kind` (main:`lex.odin:20`) gains `.Lang`.
  - `Token` gains `role: u8` in existing padding. `size_of(Token)` stays 24; assert it.
  - `highlight_row_spans` resolves `.Lang` through `g_langs[slot].palette[tok.role]`: role names are resolved to `Color_Role` at load in the program layer, so base never sees `Color_Role`.
  - The markdown fence colouring path must use the same helper, `token_color(info, tok)`. That is one producer.
- **Type memory.** `type_memory_read` drops lines with unknown keys (ft:`filetype.odin:602-603`), so a temporarily broken definition would erase remembered choices on the next write. Change it to **preserve unknown `lang:` lines verbatim** (overlap with the branch's fix round).

### 1.3.8 How a definition claims files (precedence, in `doc_type_resolve`, ft:`filetype.odin:261`)

1. User choice.
2. Remembered choice.
3. **User or DATA definition `filenames`/`extensions`.** These override a built-in extension; see D2. The override is logged.
4. Built-in known extension.
5. Generic names only, **definition `[detect]`** (`shebang`, `first_line`, `sample_line`/`min_matches`). Evaluated over the existing `doc_type_sniff` buffer (`SNIFF_TYPE_BYTES`, ft:`:355`), in slot order, user before built-in.
6. Built-in `sniff_type`.
7. Plain.

Detection runs only at the resolve events (never on an edit, never per frame), and only over a bounded sample. A pathological `[detect]` pattern is capped by a separate `LANG_DETECT_STEPS = 65536` per file.

### 1.3.9 Errors and security

**Errors: all or nothing per definition.**
- Any parse, compile, cap or role error skips the whole definition. A half-loaded grammar (for example a missing region) mis-colours a whole file silently, which is why this is stricter than `rules.txt`'s per-line tolerance.
- **On save inside Newtpad:** `[python.lang:14: unknown role "Syn_Keywrd" — this language was not loaded]`, naming the first error; the rest go to the log.
- **At startup:** one note `[1 LANGUAGE FILE NOT LOADED — see the log]`, plus a log line per error with `file:line`.
- Sample mismatches are warnings and do not block loading.

**Security.** Definitions are inert data:
- no include or import key
- no paths, environment variables, URLs, commands or code
- strings are never interpreted, except as patterns or literals

Memory is bounded by construction:
- file ≤ 64 KiB, refused before parsing
- all counts capped (§1.3.3)
- compiled definition ≤ 256 KiB, asserted after compile
- ≤ 48 slots

Matcher recursion depth ≤ 4 (group nesting) or iterative.

Allocation is heap with one owner struct and explicit `lang_destroy`, the `Color_Rules` pattern. **Not an arena**: CLAUDE.md's Memory row forbids an arena without an amendment.

### 1.3.10 Versioning

- `format = 1` is required.
- `format` greater than supported: the definition is skipped with `[x.lang: made for a newer Newtpad (format 2)]`.
- Unknown keys: a warning, then ignored. This is how later additions arrive without bumping the format: `functions = true` (identifier followed by `(` becomes `Syn_Function`, after SPEC 2 batch 3), and `operators` gaining a role.
- A semantic change to an existing key requires `format = 2`.

### 1.3.11 Proof of expressive power

**(a) 02's log sketch:**
```toml
format = 1
id = "app-log"
name = "App log"

[files]
extensions = [".log"]

[detect]
sample_line = '^\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d'
min_matches = 3

[syntax]
numbers = false

[[match]]
pattern = '^(\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d([.,]\d+)?)\s+(\w+)\s+\[([^\]]+)\]'
roles = ["", "Text_Muted", "", "@level", "Accent"]

[levels]
ERROR = "Danger"
FATAL = "Danger"
WARN = "Warning"
WARNING = "Warning"
INFO = "Success"
DEBUG = "Text_Muted"
TRACE = "Text_Muted"

[[match]]
pattern = '\b\d+(\.\d+)?(ms|us|s)\b'
role = "Syn_Number"

[[match]]
pattern = '\b\h{8}-\h{4}-\h{4}-\h{4}-\h{12}\b'
role = "Syn_Type"

[[sample]]
line = '2026-12-09 14:03:22,481 ERROR [worker-3] connect timed out after 30.0s'
expect = ["ERROR=Danger", "worker-3=Accent", "30.0s=Syn_Number"]
```

**(b) 02's keyword language:**
```toml
format = 1
id = "toy"
name = "Toy"

[files]
extensions = [".toy"]

[syntax]
line_comment = ["//"]
operators = "+-*/=<>!"
punctuation = "(){}[],;"

[[keywords]]
role = "Syn_Keyword"
words = ["let", "fn", "if", "else", "return", "while"]

[[keywords]]
role = "Syn_Type"
words = ["int", "str", "bool"]

[[region]]
role = "Syn_Comment"
begin = "/*"
end = "*/"
multiline = true

[[region]]
role = "Syn_String"
begin = '"'
end = '"'
escape = '\'

[[match]]
pattern = '\b\u[\w]*'
role = "Syn_Type"
```

**(c) Python:**
```toml
format = 1
id = "python"
name = "Python"

[files]
extensions = [".py", ".pyw", ".pyi"]
filenames = ["SConstruct", "SConscript"]
fence = ["python", "py", "python3"]

[detect]
shebang = ["python", "python3", "python2"]

[syntax]
line_comment = ["#"]
number_separator = "_"
operators = "+-*/%=<>!&|^~@"
punctuation = "()[]{},.:;"

[[keywords]]
role = "Syn_Keyword"
words = ["False", "None", "True", "and", "as", "assert", "async", "await", "break", "class",
         "continue", "def", "del", "elif", "else", "except", "finally", "for", "from", "global",
         "if", "import", "in", "is", "lambda", "nonlocal", "not", "or", "pass", "raise",
         "return", "try", "while", "with", "yield", "match", "case"]

[[keywords]]
role = "Syn_Type"
words = ["int", "float", "str", "bytes", "bool", "list", "dict", "set", "tuple", "object", "type"]

[[region]]
role = "Syn_String"
begin = '"""'
end = '"""'
escape = '\'
multiline = true
prefix = "rRbBuUfF"

[[region]]
role = "Syn_String"
begin = "'''"
end = "'''"
escape = '\'
multiline = true
prefix = "rRbBuUfF"

[[region]]
role = "Syn_String"
begin = '"'
end = '"'
escape = '\'
prefix = "rRbBuUfF"

[[region]]
role = "Syn_String"
begin = "'"
end = "'"
escape = '\'
prefix = "rRbBuUfF"

[[match]]
pattern = '@[\w.]+'
role = "Syn_Type"

[[match]]
pattern = '\b(def|class)\s+(\w+)'
roles = ["", "Syn_Keyword", "Syn_Type"]
```

Honest gaps:
- f-string `{…}` is string-coloured.
- `match`/`case` are coloured as keywords even when used as identifiers.
- Triple-quoted strings are toggle regions (§1.3.6).

**(d) A `key = value` config:**
```toml
format = 1
id = "kv"
name = "Key = Value"

[files]
extensions = [".settings"]

[syntax]
line_comment = ["#", ";", "!"]
line_comment_at_start = true

[[match]]
pattern = '^\s*(\[[^\]]*\])'
roles = ["", "Syn_Type"]

[[match]]
pattern = '^\s*([\w.-]+)\s*([=:])'
roles = ["", "Syn_Json_Key", "Syn_Punct"]

[[keywords]]
role = "Syn_Keyword"
case = "insensitive"
words = ["true", "false", "yes", "no", "on", "off", "null"]

[[region]]
role = "Syn_String"
begin = '"'
end = '"'
escape = '\'
```

### 1.3.12 Code shape (base is pure; program maps roles)

`src/base/lang.odin` (parser and compiler), `src/base/lang_pat.odin` (patterns), `src/base/lex_lang.odin` (engine):

```odin
Lang_Error  :: struct { line: int, msg: string }
Lang_Region :: struct { begin, end: string, escape: u8, prefix: string, multiline, nest, to_eol: bool, role: u8, state_id: u8 }
Pat_Prog    :: struct { nodes: [PAT_MAX_NODES]Pat_Node, n: u8, groups: u8, anchored: bool, first: [4]u64 }
Lang_Match  :: struct { prog: Pat_Prog, roles: [PAT_MAX_GROUPS + 1]u8 /*0xFF none, 0xFE @level*/, ci, to_eol: bool, src_line: int }
Lang_Def    :: struct {
	format: int, id, name: string,
	extensions, filenames, fences, shebangs: []string,
	first_line, sample_line: Maybe(Pat_Prog), min_matches: int,
	word: [4]u64, ops, punct: [4]u64, numbers: bool, num_sep: u8,
	line_comments: [4]string, n_lc: int, lc_at_start: bool,
	kw_words: []string, kw_roles: []u8, kw_ci: []bool, kw_hash: []u32,   // open addressing
	regions: [16]Lang_Region, n_regions: int,
	matches: [32]Lang_Match, n_matches: int, match_first: [256]u32,
	levels: []struct { word: string, role: u8 },
	roles: [32]string, role_lines: [32]int, n_roles: int,   // resolved to Color_Role in program
	anchors: [15]string, n_anchors: int, resync_reject_all: bool,
	samples: []Lang_Sample,
	budget_hits: int,                                      // atomic
	alloc: runtime.Allocator,
}
lang_parse        :: proc(src: string, allocator := context.allocator) -> (Lang_Def, [dynamic]Lang_Error)
lang_destroy      :: proc(d: ^Lang_Def)
lex_lang          :: proc(d: ^Lang_Def, line: []u8, state_in: Lex_State, out: []Token) -> (n: int, state_out: Lex_State)
lang_resync_valid :: proc(d: ^Lang_Def, line: []u8, candidate_end: int) -> bool
lang_detect       :: proc(d: ^Lang_Def, sample: []u8, whole: bool) -> bool
pat_compile       :: proc(src: string) -> (Pat_Prog, string /*error*/)
pat_match         :: proc(p: ^Pat_Prog, line: []u8, at: int, ci: bool, word: ^[4]u64, steps: ^int, caps: ^[PAT_MAX_GROUPS + 1][2]i32) -> (end: int, ok: bool)
```

`lex_lang` contract:
- It strips one trailing `\r` (the 05-05 lesson).
- It keeps scanning for state after `out` fills (the §6w lesson).
- It never emits overlapping or out-of-order tokens.

Program side, `src/program/langs.odin`:
```odin
Lang_Slot :: struct { def: base.Lang_Def, loaded, builtin: bool, path: string, palette: [32]Color_Role, file_type: File_Type }
g_langs: [LANG_SLOTS]Lang_Slot
g_lang_gen: u64
langs_dir, langs_dir_ensure :: proc() -> (string, bool)
langs_load_all          :: proc(app: ^App) -> (loaded, failed: int)
langs_reload_if_active  :: proc(app: ^App, path: string) -> bool
langs_open_folder       :: proc(app: ^App) -> bool
```

## 1.4 The plugin lock

A declarative data file is not a plugin:
- it executes nothing
- it cannot read anything
- its cost per row is fixed by the engine's budget, not by its author

**Exact replacement text for CLAUDE.md's Plugins row:**

> Post-V1 only; **narrow C-ABI** (formatters + viewers), worker threads, timeouts, never generic scripting. *Amended 2026-12-xx (SPEC user-colouring):* user-supplied **data** — themes, keys, colour rules and **language definitions** (`languages\*.lang`: a declarative, versioned, size-capped format whose only effect is token→theme-role colouring, interpreted by one built-in engine with a fixed per-row step budget) — is core personalization, not a plugin, and ships before V1. It cannot read files, run code, allocate past fixed caps, or make a frame wait past its budget. User-supplied **code** — DLLs, scripts, any lexer that is not data — is the plugin system and stays post-V1. A native lexer plugin is ruled out entirely: it would run per visible row on the frame path.

**Still post-V1:** the C-ABI for formatters and viewers, worker-thread hosting with timeouts, and any scripting.

## 1.5 UI

- **No settings rows.**
- Definitions appear in the **File Type…** picker beside the built-ins. They are sorted by name and suffixed ` (user)` when they come from the folder.
- The status cell shows `name`.
- **New command `Open_Languages_Folder`** ("Open Languages Folder", View menu and palette), mirroring `Open_Themes_Folder` (main:`commands.odin:156/347/2432`).
  - It creates the folder if needed.
  - If the folder holds no `.lang`, it writes `example.lang`: the Toy definition, fully commented, plus the log sketch commented out, the possessive-pattern rules and the role list. This follows the `rules_edit_current` precedent of seeding with documentation (main:`rules.odin:591`).
  - Then it opens the folder (`events.shell` under the driver).
- Update the `rules.txt` seed rule 3 to mention language files.

## 1.6 Theme roles

The enum has **41 roles today**, not 25: §6v's 25 plus nine `Syn_*`, `Bg_Hover`, `Focus_Ring`, `Accent_Wash`, `Bookmark`, `Match_Mark` and others (main:`theme.odin:30-234`). The syntax roles are:
- `Syn_Keyword`
- `Syn_String`
- `Syn_Number`
- `Syn_Comment`
- `Syn_Type`
- `Syn_Punct`
- `Syn_Json_Key`
- `Syn_Xml_Tag`
- `Syn_Xml_Attr`

**SPEC 1 adds no roles.** Everything in §1.3.11 uses those nine plus the semantic foregrounds (Danger, Warning, Success, Accent, Text_*).

SPEC 2 batch 3 adds exactly **three** (`Syn_Function`, `Syn_Operator`, `Syn_Important`). It justifies them by distinct Obsidian hues that no current role carries and that both the editor lexers and definitions would use. Theme files without the new keys inherit `base`'s values (main:`theme.odin` overlay rule).

## 1.7 Performance contract and tests

**Contract (release build):**
- The shipped Python definition over a 60-row viewport of real source costs ≤ 0.2 ms per frame.
- A definition at every cap (32 adversarial matches agreeing up to the last node, 2048 keywords, 16 regions) over 60 full-width (2048-byte) rows costs ≤ 1 ms per frame.
- The structural scan is O(len) through a first-byte dispatch table.
- Resync stays within §1.3.6's bound.

**Tests:**
- **`odin test src/base`:**
  - The parser for every key, cap and error, each asserting the error's line.
  - The pattern compiler and matcher, including possessive and ordered-choice semantics and the unset-group numbering.
  - `lex_lang` invariants: sorted, in bounds, `state_out` independent of `len(out)` (the zero-capacity-out test from §6w), and CRLF parity with LF (05-05's differential).
- **`langfuzztest`** (headless, seeded):
  - 10,000 random definitions from a grammar-aware generator, plus mutated real definitions, crossed with random and adversarial lines.
  - Asserts: never crashes; steps ≤ `LANG_ROW_STEPS`; tokens valid; deterministic; resync never reads more than the three-window bound (via `hl_resync_bytes_examined`).
- **`langgoldentest`:** for each built-in DATA definition, `test/lang/<id>.<ext>` plus a reviewed `test/lang/<id>.spans` of `(line, start, len, role)` rows. Also asserts that every `[[sample]]` passes.
- **`langperftest`:** the two release gates above. It **fails over budget**, the `rulestest` shape.
- **Seam and integration:**
  - A `.txt` typed to a user definition through `doc_type_set_user` draws spans through the literal `highlight_row_spans`.
  - Reload swaps the definition with an index running on another document (sabotage: skip the stop, then watch the leak or race under the debug allocator).
  - The layout cache invalidates on `g_lang_gen`.
  - An unknown `lang:` key survives in `filetypes.txt`.
  - `lexcoveragetest` extends to definition-claimed extensions.

**Sabotages** (each must turn a mode red):
- remove the step budget
- emit a match inside a region
- make `^` match mid-line
- drop the `\r` strip
- stop scanning state when `out` fills
- accept a nested-region anchor
- trust a symmetric anchor
- compact unset groups
- allow a `Bg_*` role
- half-apply a definition with an error
- forget `g_lang_gen` in the layout key
- drop the unknown-key preservation

## 1.8 Tasks in dependency order

0. **Prerequisite:** `feat/file-type` merged.
1. **Slice 1 (acceptance: "keywords + line comments + strings from a definition file colour a `.txt` set to that type"):**
   - Base: parser for top-level keys, `[files]`, `[syntax]` (comments, numbers, operators), `[[keywords]]` and non-multiline `[[region]]`; `lex_lang`.
   - Program: slots and trampolines, `languages` folder loading at startup, `User_xx` rows written into `FILE_TYPES`, the picker listing them, `.Lang` and `Token.role` with the palette, hot reload on save, error notices.
   - Tests: base unit tests and a `langslicetest` seam mode.
2. Multiline regions: state encoding, nesting, derived anchors and validator, `resync_anchors []string` in `lex_resync_state`, toggle policy, the reload stop/swap/restart sequence, and `g_lang_gen` in the markdown layout key. Extend `lexstatetest`.
3. The pattern language: compiler, matcher, budget, FIRST sets, captures, `[levels]`, `to_eol`, the budget-hit notice.
4. File claims: `filenames`, `extensions`, `[detect]`, the §1.3.8 precedence in `doc_type_resolve`, `Langs_Changed` re-resolve, `lang:` key preservation, and `fence` → `Type_Info.fences` (closes MD-09 for every type).
5. Built-in DATA definitions in §1.2 rank order, each with golden fixtures, plus the EXT rows.
6. `Open_Languages_Folder`, the `example.lang` seed, and the `rules.txt` seed wording.
7. Fuzz, performance gates and the sabotage pass; the HANDOFF entry; the CLAUDE.md Plugins amendment; the `features.md` and `marketable-features.md` Python row.

## 1.9 Owner decisions (each with a recommendation)

| # | Decision | Recommendation |
|---|---|---|
| D1 | Patterns: Newtpad's possessive mini-language instead of regex | **Mini-language.** Regex on the frame path brings a known Odin capture bug, O(n×m) cost and a block-scoped semantics bug. |
| D2 | May a user definition claim a built-in extension (`.log`, `.conf`)? | **Yes, user wins, logged.** That is the point of writing one. |
| D3 | May a user file with a built-in DATA definition's `id` replace it? | **Yes.** Users can fix Python's keyword list. |
| D4 | Keep `rules.txt` separate | **Yes** (§1.3.5). |
| D5 | Name and location `languages\*.lang`, TOML subset | **Yes.** |
| D6 | First built-in wave | Python, JSON Lines/JSONC, diff, `.reg`, IIS/access/syslog, Dockerfile, Makefile, plus the EXT rows. Defer PHP. |

## 1.10 Risks and overlaps

**Risks:**
- Toggle regions after an edit (the lex index dies on edit). Recommend the separate index-restart fix.
- Lexer-identity trampolines are a fixed pool (48).
- The build-time rule is already breached (§6w). The engine adds about 1,500 lines of base. Measure.
- Users will expect TextMate grammars; the seed file sets that expectation.

**Overlaps:**
- **`feat/file-type`:** `File_Type`/`FILE_TYPES`/`Type_Info` columns, the precedence, and `type_memory_read` unknown-key loss.
- **`feat/filter-selection`:** the filter view resolves state per row (`LEX_FILTER_RESYNC_WINDOW`); user definitions inherit the 4 KiB bound. Re-run its modes.
- **`feat/block-read-source`:** `lex_index_start`'s gate is now `doc_is_file_backed` (branch `lex_index.odin:137`). Rebase over it.
- **`feat/live-driver-mouse`:** none.

---

## Owner decisions (Wyatt, 2026-12-09)

- D1 to D5 stand as recommended (the possessive mini-language, no regex; a user file may claim a built-in extension and may replace a built-in DATA definition; `rules.txt` stays; `languages\*.lang`, TOML subset).
- D6, first built-in wave, widened by the owner to ALL four groups:
  1. Scripts and config: Python, Dockerfile, Makefile, `.reg`, JSON Lines, JSONC, diff/patch.
  2. Server logs: IIS, web access logs (nginx, Apache), syslog.
  3. More programming languages: Lua, Ruby, PHP, Kotlin, Swift.
  4. Web templates: Vue, Svelte, JSX, handlebars. The format's first version handles two languages in one file poorly; ship what it can express honestly and record the limit.
- The owner uses **C# and PowerShell** often, and **Windows PowerShell / cmd command lines**. C# (`lex_c`) and PowerShell/Batch (`lex_shell`) already have hand lexers; the work here is their quality: PowerShell cmdlet names (Verb-Noun), parameters (`-Name`), variables, common aliases; cmd built-in commands and switches; C# contextual keywords, attributes, string interpolation and verbatim strings. Put these at the top of the wave and compare the result against a real sample of each.
