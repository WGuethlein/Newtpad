# SPEC 1 — File type: detected from content, with an override (known bug 6)

## 0. What gets built

Each document gets one resolved type field: `doc.file_type: File_Type`, plus `doc.type_src: Type_Source` saying why it has that type.

- **One producer, one table.** `doc_file_type(doc)` is the only reader. `doc_type_set` is the only writer. One enumerated array, `FILE_TYPES : [File_Type]Type_Info`, replaces the five extension tables. Every consumer reads the field, never `doc.path`.
- **Precedence:** user choice > remembered choice > known extension > content sniff (generic extensions only) > Plain.
- **When resolution runs:** at open, reload, Save As, and a few growth events. It never runs on an edit.
- **UI:** the existing language cell and a new `Set File Type` command open a palette list. The choice is remembered in a small path-keyed store with LRU eviction.
- **Prerequisite:** T-01/T-02 (plus T-13 and the T-03 one-liner) are fixed first in this batch. Sniffed CSVs then enter the same editable grid as `.csv` files, with no read-only special case.

## 1. Today: the five tables and every call site, and how each migrates

| # | Table / gate (file:line) | Call sites | Migration |
|---|---|---|---|
| 1 | `EXT_LEXERS` `highlight.odin:233-278`; `highlight_lexer_for(path)` `highlight.odin:367-376` (last `.` of the whole path, `equal_fold`) | `doc.odin:5345` (doc_draw); `highlight.odin:692` (per-row spans); `lex_index.odin:135` (start), `:168` (valid), `:356` (doc_lex_state_at); `markdown.odin:2212` (fence pseudo-path `"x."+tag`); `highlight.odin:332` (self-check) | The rows become the lexer columns of `FILE_TYPES`; extensions move to `EXT_TYPES`. The five document callers call `doc_lexer(doc)`. The fence calls `file_type_for_ext("."+tag)` and then `FILE_TYPES[t].lexer`. `highlight_lexer_for` is deleted. |
| 2 | `LANG_NAMES` + `highlight_language_name` `highlight.odin:393-443` (uppercase-extension fallback) | status cell `doc.odin:1356` | `FILE_TYPES[t].name`. The cell shows the type, not the extension. |
| 3 | tabular list, inline: `doc_is_tabular` `doc.odin:455-457` (`.csv .tsv .tab .psv`) | `doc_can_table` `doc.odin:600-602` → `menu.odin:198,1176`, `palette.odin:242`, `view.odin:63`, `commands.odin:1953`; learning at `commands.odin:2014` | `doc_is_tabular = FILE_TYPES[t].delim != 0 \|\| doc.path == ""`. The untitled rule (`path_has_ext("") == true`, `doc.odin:444`) is kept. Learning at `:2014` is gated on `type_src == .Extension`. |
| 4 | `MARKDOWN_EXTS` `doc.odin:465` + `doc_is_markdownish` `:466-468` | `doc_can_markdown` `:603-605` → `menu.odin:200,1178`, `palette.odin:243`, `view.odin:56`, `commands.odin:2136`; learning `:2170` | `FILE_TYPES[t].markdown` (untitled stays allowed). Learning gated as in #3. |
| 5 | formatter lists in `format_kind_for` `doc.odin:538-568` (`.json`; css/scss/sass; 11 XML extensions; 5 HTML extensions; then a first-byte sniff) | `commands.odin:1844` | Use `FILE_TYPES[t].formatter`. If that is `.None`, keep the existing 64-byte first-byte fallback unchanged. That fallback is what makes Format Document work on a `.log` (the §6bm request). |
| 5b | `table_choose_delim` `table.odin:3645-3661` (case-sensitive `has_suffix(doc.path,".tsv")`, then tab-vs-comma on line 1) | `commands.odin:1983`, `view.odin:69` | Use `FILE_TYPES[t].delim`. Otherwise (untitled or user-forced) use `doc.type_sniff.delim`. Otherwise count all four delimiters on the first record. No path is read. This fixes 09-11/T-04 (`;` and `\|`). |
| guards | `highlight_ext_tables_ok`/`highlight_markdown_exts_ok`/`highlight_check_ext_tables` `highlight.odin:293-336`, called from `diag.odin:67`; `DELIBERATELY_PLAIN_EXTS` `highlight.odin:361` | lexcoveragetest | `file_types_check()` keeps only the rule "stateful ⇒ anchor". The markdown-drift check becomes structurally impossible, because preview availability is now a column on the same row as the lexer. lexcoveragetest re-points: every extension in `text_exts.txt` resolves through `file_type_for_ext` to a type that has a lexer or is in the plain list. |
| not migrated | `links.odin:180` `link_is_text_ext` | — | This is about a link's target, not the document. State that in the HANDOFF entry. |
| text | rules seed text `rules.odin:534,562` ("On a .txt…") | — | Reword: "on a file with no syntax colouring". |

## 2. The model

New file `src/program/file_type.odin`:

```odin
File_Type :: enum u8 {
	Plain,                      // zero value: "Plain Text"; correct for doc_new and pseudo-tabs
	Log,
	Csv, Tsv, Csv_Semicolon, Psv,
	Json, Xml, Html, Markdown, Yaml,
	Ini, Toml, Env, Config,
	Shell, Batch, PowerShell,
	C, Cpp, CSharp, Java, JavaScript, TypeScript, Go, Rust, Odin, Css, Sql,
	Python, Sass,               // name only: no lexer (Sass: formatter .None, fixes 05-02)
}
Type_Source :: enum u8 {Default, Extension, Sniffed, Remembered, User}
Type_Info :: struct {
	name:            string,               // status cell + picker, e.g. "CSV (semicolon)"
	key:             string,               // stable token for filetypes.txt/session, e.g. "csv-semicolon"
	lexer:           Lexer_Proc,
	stateful:        bool,
	resync_anchor:   string,
	resync_validate: Resync_Validate_Proc,
	delim:           u8,                   // 0 = not delimited; else the grid's AND the lexer's delimiter
	markdown:        bool,                 // Ctrl+M views
	formatter:       Format_Kind,
	sniffable:       bool,                 // can sniffing produce it (asserted by the seam test)
}
FILE_TYPES := [File_Type]Type_Info{ ... }  // enumerated array: a missing row is a compile error
EXT_TYPES := [?]struct{ext: string, type: File_Type}{ {".csv", .Csv}, {".tab", .Tsv}, {".psv", .Psv}, ... }
BASENAME_TYPES := [?]struct{name: string, type: File_Type}{ {".gitignore", .Config}, {".env", .Env} } // plus prefix ".env."
GENERIC_EXTS := []string{"", ".txt", ".text", ".dat", ".out", ".tmp", ".bak", ".old", ".orig"}

Ext_Strength :: enum u8 {Generic, Known}
file_type_for_ext  :: proc(ext: string) -> (t: File_Type, ok: bool)
file_type_for_path :: proc(path: string) -> (t: File_Type, strength: Ext_Strength)
doc_file_type :: #force_inline proc(doc: ^Document) -> File_Type {return doc.file_type if doc != nil else .Plain}
doc_type_info :: proc(doc: ^Document) -> ^Type_Info
doc_lexer     :: proc(doc: ^Document) -> (Lexer_Proc, bool, string, Resync_Validate_Proc)
Resolve_Why :: enum u8 {Open, Reload, Path_Changed, Appended, Pasted_Into_Empty, Restored}
doc_type_resolve  :: proc(doc: ^Document, why: Resolve_Why)        // the only resolver
doc_type_set      :: proc(doc: ^Document, t: File_Type, src: Type_Source) -> (changed: bool) // the only writer
doc_type_set_user :: proc(doc: ^Document, t: Maybe(File_Type)) -> (remembered: bool) // picker; nil = auto-detect
lex_index_restart :: proc(doc: ^Document) // stop + clear arrays + start
```

New `Document` fields, next to `filter` (`doc.odin:2161`):

```odin
file_type:  File_Type,
type_src:   Type_Source,
type_sniff: base.Sniff_Result,
```

**How `file_type_for_path` reads a path.**
- It takes the basename and checks `BASENAME_TYPES` first.
- It strips one rotation suffix if the last extension is all digits (`.1`) or a date (`.2026-12-09`, `.20261209`). So `app.log.1` resolves to `.log`, which today gets nothing.
- An extension that is unknown or in `GENERIC_EXTS` is `.Generic`.
- `.log` is Known (Log). `.txt` is Generic.

**Mapping decisions the table forces**, all visible changes for the owner (09-12):
- `.svg .xaml .xsd .xsl .xslt .plist .csproj .props .targets .resx` → Xml (they gain XML colouring).
- `.htm .xhtml .vue .svelte` → Html (they gain `lex_xml`).
- `.scss` → Css (gains colouring).
- `.cc` → Cpp, `.cmd` → Batch (both gain a lexer).
- `.tab` → Tsv, `.psv` → Psv (they gain delimited colouring). That needs two one-line adapters, `lex_delimited_ssv_adapt` and `lex_delimited_psv_adapt`, beside `highlight.odin:142-148`.
- `.sass` → Sass, which has formatter `.None` (fixes 05-02).
- `.jsonc` stays unmapped. It becomes Generic, so it is sniffed as JSON. Format Document behaves exactly as today: the first-byte sniff already picks JSON for it.
- `.theme` → Plain. The status cell then reads "Plain Text" instead of "Theme".

**Precedence, implemented once in `doc_type_resolve`:**
1. `src ∈ {User, Remembered}` is kept unless `why == .Path_Changed` and the new extension is Known and maps to a different type. That case is open decision 4.
2. If the path is in the type memory, the type is `.Remembered`.
3. If the extension is Known, the type is `.Extension`. **Sniffing never overrides a Known extension**, the same as `format_kind_for`'s rule at `doc.odin:528-531`: a broken `.json` gets JSON's error message, not "don't know".
4. If the extension is Generic, sniff. A decided verdict gives `.Sniffed`.
5. If the verdict is undecided and `why ∈ {Reload, Appended}` and the previous `src` was `.Sniffed`, keep the previous type. This stops flicker on a rotated or truncated log.
6. Otherwise the type is Plain with `.Default`.

**Where resolution is called.** It is called inside the constructors, not by their callers. Dozens of headless modes build documents through `doc_from_content(content, "x.csv", .UTF8)` and expect a grid, so a caller-side call would silently break them.
- `doc_open` (`doc.odin:2211-2281`): end of the proc, `.Open`.
- `doc_from_content` (`doc.odin:2286-2302`): `.Restored`.
- `doc_new` (`doc.odin:2202`): stays Plain with no call.
- The path change in `doc_save_err` (`doc.odin:2574-2579`): `.Path_Changed`.
- `doc_reload_forced` (`doc.odin:3521-3565`): this does `doc^ = fresh`, so the type has to be carried. Add `file_type` and `type_src` to `Doc_View` (`view.odin:14-36`) and to its capture/apply, then call `.Reload` after the apply.

**Never on edit.** The comment at `doc.odin:472-477` explains it: a gate that follows edits flickers menu rows. §6db's fixed-home rule applies to the cell too. And every lexer change rebuilds the lex index (`lex_index_valid` compares lexers at `lex_index.odin:168-169`).

**Side effects inside `doc_type_set`.** This is the only place the type changes, so every consequence lives here:
- If the lexer changed, call `lex_index_restart(doc)`. Without the restart, the index is invalid permanently (the registered HIGH pattern).
- If `doc.table` is on and the new `delim == 0` with a path, call `leave_table_view(doc)` (`commands.odin:1377`, which commits an open cell edit first).
- If `doc.table` is on and the delimiter changed: commit the open edit, set `doc.table_delim`, then run `table_sort_clear`, `table_filter_clear`, `clear(&doc.table_widths)` and `table_user_widths_clear`.
- If `md_mode != .Off` and the new type is not markdown (with a path), set `md_mode = .Off` through the same steps `.Toggle_Preview`'s off-branch takes (`commands.odin:2131…`).
- Untitled documents keep "any view allowed".

**Family defaults.** `app_apply_view_defaults` (`app.odin:322-336`) passes `table_default` / `md_default` only when `type_src ∈ {Extension, Remembered, User}`, never for `.Sniffed`. A sniffed `.txt` never opens as a grid by itself, which keeps §11's settings row true ("Applied when a .csv/.tsv file opens fresh"). The learning sites (`commands.odin:2014`, `:2170`) learn only from `.Extension`. This is 11-table-ui items 2 and 5.

## 3. The sniffers

They live in `base`, where they are pure and reachable by `odin test`. New file `src/base/sniff.odin`, plus `src/base/csv.odin` (the single CSV grammar from §4).

```odin
Sniff_Kind :: enum u8 {Unknown, Delimited, Log, Json, Xml, Html, Yaml, Ini, Shell, PowerShell, Python, Batch}
Sniff_Result :: struct {
	kind:      Sniff_Kind,
	delim:     u8,    // Delimited only: ',', '\t', ';', '|'
	cols:      int,   // Delimited: modal field count
	lines:     int,   // non-empty records examined
	hits:      int,   // records that supported the verdict (shown in the picker)
	undecided: bool,  // too little evidence AND the sample was not the whole buffer
}
SNIFF_TYPE_BYTES :: 64 * 1024
SNIFF_TYPE_LINES :: 50
sniff_type :: proc(head: []u8, whole: bool) -> Sniff_Result
```

**Input.** `doc_type_resolve` reads `min(SNIFF_TYPE_BYTES, pt.length)` bytes with `base.pt_read`. That read is guarded by `safe_copy` on mapped originals. It runs on the decoded UTF-8 buffer, so the BOM is already stripped and UTF-16 is already transcoded.
- `whole = pt.length <= SNIFF_TYPE_BYTES`.
- When the sample is not whole, the last partial line is dropped.
- A trailing `\r` is stripped per line. 05-05 shows CRLF breaking lexers that keep it.
- Blank lines are skipped.

**Cost.** One pass per candidate over at most 64 KiB, on the main thread at open: well under 1 ms. It is measured in the unit test as a WARN-gated wall-clock check (development-loop §6 convention), not in the exit code. Huge mapped files cost exactly the same, because only the head is read.

The sniffers run in this order; the first decided verdict wins, except where noted.

1. **Shebang and `@echo off`** (unambiguous).
   - Line 0 `#!`: take the interpreter's last path component, or the token after `env` (skipping `-S`).
   - `sh bash zsh ksh dash ash` → Shell; `pwsh powershell` → PowerShell; `python*` → Python; `node` → JavaScript; anything else → Unknown.
   - Line 0 `@echo off` (case-insensitive) → Batch.

2. **JSON.** The first non-space byte is `{` or `[`, and a bounded structural tokenizer accepts the sample.
   - The tokenizer handles strings with escapes, numbers, literals, punctuation and a bracket stack (depth cap 256; overflow → Unknown).
   - It accepts if no grammar error occurs before the sample ends, ending either balanced (with only whitespace after) or truncated mid-structure when `!whole`.
   - It also accepts a newline-separated run of top-level objects (NDJSON / JSON Lines).
   - This rejects `[INFO] x` (after `[`, `INFO` is not a value) and `[2026-01-01 …]` (`2026` followed by `-`). 09-§6 asked for exactly this.

3. **XML / HTML.** The first non-space byte is `<`, after skipping `<!-- … -->` comments within the sample.
   - `<!DOCTYPE html` or `<html` (case-insensitive) → Html.
   - `<?xml` → Xml.
   - `<` + letter → Xml, if the sample also contains `</` or `/>`.
   - An unextensioned blob of tags gets XML, the conservative direction `format_kind_for` already chose (`doc.odin:543-549`).

4. **Log and delimited.** Both are evaluated, then arbitrated.
   - **Log, per line.** A line qualifies if one of these holds:
     - (a) `lg_scan_iso(line) >= 10` at column 0, or after a leading `[`;
     - (b) `lg_scan_bracketed(line) > 0`;
     - (c) a syslog stamp `Mmm dd HH:MM:SS` (also `Mmm  d`);
     - (d) a time of day `HH:MM:SS` at column 0;
     - (e) a whole-word level token in the first 40 bytes: `ERROR WARNING WARN INFO DEBUG TRACE FATAL CRITICAL`. FATAL and CRITICAL are added to `LEVEL_WORDS` for the sniff only; the lexer list is unchanged.
   - **Log verdict.** Continuation lines (leading space or tab, or `at `) leave the denominator. Then: at least 60% of up to 50 records qualify, and at least 3 qualify; or `whole` and at least 2 records, all qualifying.
   - **Scanner visibility.** `lg_scan_iso`, `lg_scan_bracketed` and `lg_scan_level` are `@(private="file")` at `base/lex_log.odin:26,64,90`. Lift them to `@(private)` (package-visible) so the sniffer and the lexer share one definition.
   - **Delimited.** For each candidate in `\t , ; |`, count fields per record with the same `csv_next_field` iterator the grid uses (§4). Quotes open only at field start. A record whose quote is still open at the line end continues onto the next physical line; that is bounded by the sample.
   - **Delimited verdict.** All of: modal field count k ≥ 2; at least 5 records (or `whole` and ≥ 3); at least 90% of records have exactly k fields; the first record has k fields.
   - **Comma prose guard.** For `,` additionally require: k ≥ 3, or 100% consistency; no more than 25% of fields begin with a space; median field length ≤ 40 bytes; no more than 30% of records end in `. ! ?`.
   - **Pipe guard.** For `|`, reject records that start and end with `|`. Those are Markdown or ASCII-art tables.
   - **Semicolon vs comma.** If both qualify and every comma sits between two digits, choose `;`. These are EU decimal-comma Excel exports, where `1,5;2,3` is consistent for both delimiters.
   - **Tie-break.** Highest consistency, then most fields; tab beats comma.
   - **Log vs delimited arbitration.** If both qualify, Delimited wins when consistency ≥ 98%, k ≥ 3, and the timestamp is a whole first field (directly followed by the delimiter). That is the common sensor-CSV shape `2026-01-01 10:00,temp,42`. Otherwise Log wins, for example `ts | INFO | msg`.

5. **YAML**, only with a marker: first non-comment line `%YAML…` or `---`, and at least 2 of the next 10 non-blank lines match `^\s*[A-Za-z_][\w.-]*:(\s|$)` or `^\s*- `. Without a marker, YAML is indistinguishable from prose like `Note: …` and email headers.

6. **INI**: first non-blank non-comment (`;` `#`) line matches `^\[[^\]]+\]\s*$`, and at least 60% of the following non-blank non-comment lines are `key = value` or `[section]`, with at least 3 such lines. `[INFO] msg` fails because content follows the `]`. TOML-style files sniff as Ini; the same config lexer colours both.

7. **Otherwise Unknown.** `undecided = !whole && lines < 5`.

**Markdown is never sniffed.**
- Markdown is prose with optional punctuation. Any threshold low enough to catch real notes also catches ordinary text.
- A false positive is expensive. It turns on emphasis colouring of `my_var_name` (05-12). It also offers Ctrl+M, and if the family default view is ever allowed for sniffed types, a `.txt` would open in Split.
- Users already name markdown `.md`. The picker covers the rest in one step.
- CSS, SQL and the C family are not sniffable either: no first-line signature. `sniffable` is `false` in their rows.

**Shape A: how a confident wrong answer is avoided, seen, and corrected.**
- Sniffing never runs on a Known extension.
- Each verdict needs a minimum number of supporting records, and a short non-whole sample yields `undecided` rather than a guess. That is 05-base's "report `exact=false` when out of sample", stated as a field.
- A wrong sniff costs colouring and an offered Ctrl+T, nothing more. A sniff never enters a view by itself (§2).
- The verdict is visible: the status cell shows the type name, and the picker's first row states the evidence ("Detected: CSV (semicolon) · 6 columns in 20 of 20 lines").
- Correction is one click or `Set File Type`, and it is remembered.

**When the sniff re-runs:**
- open; reload, including Reopen As an encoding (it re-decodes);
- Save As to a Generic extension;
- an append (`doc_absorb_append`, `doc.odin:3466-3507`) while `type_src == .Sniffed && type_sniff.undecided`. This covers an empty log that starts filling, and the decision lands once rather than flickering;
- the first paste into an empty untitled buffer;
- session restore of an untitled backup;
- the picker's "Detect from content" row.

It never runs on typing or any other edit.

## 4. Table view on sniffed CSV: T-01/T-02 are a prerequisite in this batch

**Recommendation: fix them first** (task S1). Do not ship a read-only grid for sniffed files.
- A read-only special case is a second grid mode keyed on `type_src`. It would be fixed and deleted one batch later.
- T-01 is CRITICAL data loss on `.csv` files today, regardless of bug 6.
- The fix is small and testable at function level.

The parts, with where each is fixed now:

1. **One grammar** (T-01; `table.odin:3665-3698` `csv_fields` vs `:4451-4479` `csv_field_ranges`, mixed together in `table_field_at` `:4505-4523`). New `src/base/csv.odin`:

   ```odin
   Csv_Field :: struct {
   	s, e:     int,  // raw span in the record, quotes included, delimiter excluded
   	quoted:   bool, // first byte was '"'
   	open:     bool, // quote still open at end of input: the record continues on the next physical line
   	trailing: bool, // bytes after the closing quote before the delimiter ("b"x)
   }
   csv_next_field       :: proc(line: string, delim: u8, pos: ^int) -> (f: Csv_Field, ok: bool) // allocation-free
   csv_field_value      :: proc(line: string, f: Csv_Field, allocator := context.temp_allocator) -> string
   csv_field_value_into :: proc(line: string, f: Csv_Field, out: []u8) -> string // for the sort
   ```

   - The grammar is `csv_fields`'s: a quote opens only at field start; `""` escapes inside; a trailing delimiter means a final empty field.
   - The raw span runs to the next delimiter outside an open quote.
   - The value is the unquoted body plus any trailing raw bytes appended. `csv_fields` silently drops `x` in `"b"x`; nothing in a cell may be hidden.
   - `csv_fields`, `csv_field_into` (`table.odin:3719`) and `csv_field_ranges` become thin views over the iterator. Every consumer (draw, widths, sort, filter, edit) is then one grammar by construction.
   - The sniffer uses the same iterator.

2. **`open` fields are not editable.** `table_field_at` returns `ok=false` for them. The click path reports `app_note("[THIS CELL CONTINUES ON THE NEXT LINE - edit it in the text view]")`. That replaces T-02's "multi-line record loses its opening quote".

3. **Untouched commit is a no-op** (T-02). Add `table_edit_orig: [dynamic]u8` beside `table_edit_buf` (`doc.odin:1951`) and fill it in `table_edit_start` (`table.odin:4563-4597`). In `table_edit_commit` (`:4761`), immediately after the `!doc.table_editing` check, add:

   ```odin
   if string(doc.table_edit_buf[:]) == string(doc.table_edit_orig[:]) {doc.table_editing = false; return}
   ```

   It goes before `block_clear` and `doc_replace_range`: no modified flag, no undo entry, no revision bump. Also free the new array in `doc_close` (`doc.odin:2408`).

4. **Preserve quoting.** `csv_serialize(value, delim, force_quote := false)` (`table.odin:4484`); the commit passes `force_quote = field.quoted`. Quote-all exports keep their style on the cells that are edited.

5. **T-13.** `table_field_at` refuses when `pt_line_end_cap(…, RENDER_LINE_CAP)` stopped at the cap rather than at `\n` or EOF. A cell crossing 8 KiB is otherwise edited as if the line ended there. Sniffed logs-as-CSV make long lines likelier.

6. **T-03 one-liner** (registered CRITICAL, `table.odin:2432`):

   ```odin
   if (s.nkeys == 0 && !doc.table_filter.active) || len(s.offs) == 0 {return}
   ```

   It sits on the same write path. Recommended as its own commit in S1.

## 5. UI

**Status cell.** Change `doc.odin:1356` to:

```odin
cands[rn] = {FILE_TYPES[doc_file_type(doc)].name, .Set_File_Type, 1, false}
```

and rewrite the `:1339-1343` comment. ui-spec §13 asks for exactly this ("the language opens the lexer list").
- Drop priority 1 is unchanged.
- The right group is placed right to left (`doc.odin:1400-1407`) and the language cell is its leftmost cell after `Saved`. A wider or narrower label therefore moves only itself and `Saved`; Encoding, LF and Tab stay put. The left group is unaffected.
- The label changes only on a resolution event, never per keystroke, which honours §6db's fixed home.

**Command and palette.**
- New `Command_Id.Set_File_Type`, with `command_table` row `{"File Type…", "View"}`.
- Its dispatch calls `palette_open_pick(app, .File_Type)`, following the `.Goto_Line` precedent (`commands.odin:1725-1730`).
- The status-cell click reaches it through the existing `status_cell_at` → `frame_command` path (`main.odin:1123-1124`), so the §6df source guard holds.
- In `palette.odin`:

  ```odin
  Palette_Mode :: enum {Tabs, Commands, Goto, Help, Pick}   // :15-20
  Pick_Kind :: enum u8 {None, File_Type}
  Palette.pick: Pick_Kind                                   // :40-61
  Palette_Result.item: int  // Pick: -1 = "Detect from content", else int(File_Type)
  palette_open_pick :: proc(app: ^App, kind: Pick_Kind)
  ```

- `palette_recompute` (`:209-262`) checks `pick != .None` first and ignores prefixes in that case.
- Rows: "Detect from content", with the current verdict and evidence in the right-aligned category column (§7), then every type.
- The active type and the detected type are marked in the category column. No second colour (§7: "no second colour").
- Matching uses the type name plus its `EXT_TYPES` aliases, so `yml` finds YAML.
- `.Palette_Confirm` in pick mode calls `doc_type_set_user(app_active(app), …)`. `palette_close` clears `pick`.

**Menu.**
- View group 1 (`menu.odin:597-599`) gains `{cmd = .Set_File_Type, enabled = has_doc}`. That makes 4 rows, within §6's "nothing longer than four rows" and §7's "every command in it is also in a menu".
- `menu_item_label` (`menu.odin:425`) gets an arm producing "File Type (CSV)…", following §6's "live values in labels".
- `command_disabled_hint` (`menu.odin:1154-1155`): "CSV and TSV only" becomes "delimited text only — File Type…".

**No new Settings rows** (principle 3).

## 6. Remembering the choice per file

```odin
FILE_TYPE_MEMORY_MAX :: 512
Type_Memory_Entry :: struct {path_key: string, type: File_Type}
g_type_memory: [dynamic]Type_Memory_Entry      // most recently SET first; loaded once
type_memory_load   :: proc()                    // at startup, beside the rules/keys loads
type_memory_lookup :: proc(path: string) -> (File_Type, bool)
type_memory_set    :: proc(path: string, t: Maybe(File_Type)) -> bool
type_memory_key    :: proc(path: string, allocator := context.temp_allocator) -> string // '/'→'\', ASCII case-fold
```

- **Where:** `session_dir()\filetypes.txt`, so it honours `NEWTPAD_SESSION_DIR` for tests.
- **Format:**

  ```
  newtpad-filetypes 1
  <key> <path...>
  ```

  The path is last because it may contain spaces (the session convention), and types are stored by `key`, not by enum integer.
- **The cache rule** ("every repeated OS fetch gets a cache with an eviction scheme"):
  - The file is read once at startup.
  - `type_memory_set` re-reads it from disk, applies the change, moves the entry to the front, and evicts past 512 (oldest set first). Then it writes with `file_write_atomic`.
  - The re-read is what keeps two windows, such as a torn-off tab, from erasing each other's entries; last writer wins per entry.
  - "Detect from content" deletes the entry.
- **Write failure:** the type still applies for this session, and `app_error("Could not remember the file type: the settings folder is not writable")`. That is §6db's `.Error` class: the user asked for something and it did not happen.
- **Moves:** the store is keyed by path. A file moved outside Newtpad loses its entry and is sniffed again. No file-ID API exists in the platform layer: `File_Stamp` at `platform/file.odin:237` has only mtime and size. A Save As inside Newtpad writes an entry for the new path while the override survives (see §2).
- **Session format 7** (`session.odin:423-450`; ladder `:567-579` gains `ver >= 7 → nf = 16`):
  - Append one token ahead of the path: `FILE_TYPES[t].key` when `type_src ∈ {User, Remembered}`, else `-`.
  - This follows the `table_header_mode` precedent at `:439-443`: persist the user's answer, not the resolved value, so sniffed types are derived again on restore.
  - It is what keeps an untitled tab's override across a restart, because an untitled tab has no path to remember.
  - Restore precedence: session field > memory > extension > sniff.
- **Handover:** `HANDOVER_VERSION` (`session.odin:95`) goes to `newtpad-handover 2`, with the same token before the path. The reader accepts 1.

## 7. Edge cases

- **Untitled buffers.**
  - `path_has_ext("")` semantics stay: any view is allowed.
  - The sniff runs on the first paste into an empty untitled buffer (the `.Paste` arm, `commands.odin:1674-1683`), and at restore of an untitled backup. Never on typing.
  - Save As then resolves `.Path_Changed`.
- **Type change in the grid** is handled by `doc_type_set` (§2): commit the edit, then leave or re-delimit. In Preview or Split it turns markdown off if the new type is not markdown.
- **Views are never entered automatically.** Choosing CSV does not switch to the grid; Ctrl+T is now offered. This keeps "the type" and "the view" separate decisions, with no surprise mode switch.
- **"Not available at this size."**
  - The grid has no row ceiling. Sort and filter refuse past `TABLE_SORT_MAX` (`table.odin:1081`) and already say so in the summary row.
  - The column count is still sampled from 500 lines (T-05, Shape A). That is out of scope and listed under risks.
  - Format Document keeps `FORMAT_MAX` (`doc.odin:502`).
  - The lex index is never built for mapped files (`lex_index.odin:137`), so a type change on a 10 GB file costs nothing extra.
  - The type is always settable, and each view reports its own limit.
- **Encoding.**
  - The sniff sees decoded UTF-8.
  - A CP1252 file mis-detected as UTF-8 (05-04) is still sniffed correctly; every sniff pattern is ASCII.
  - Reopen As goes through the reload path, so it re-sniffs, but a decided earlier verdict is kept if the new one is undecided.
- **Tail-follow:** an `Appended` re-sniff only while undecided, and the decision lands once.
- **Fence highlighting** keeps working through `file_type_for_ext`. `md_fence_seed` needs the markdown lexer: the `Markdown` row has it, by construction.

## 8. Tests and sabotages

**`src/base/sniff_test.odin`** (in `odin test src\base`). Corpus:

| Fixture | Expected |
|---|---|
| comma CSV with quoted commas and one multi-line record | Delimited, `,` |
| semicolon CSV with decimal commas | Delimited, `;` |
| TSV | Delimited, `\t` |
| PSV | Delimited, `\|` |
| Markdown pipe table | Unknown |
| three prose paragraphs with commas | Unknown |
| ISO log, bracketed log, syslog, level-only log, log with stack traces | Log |
| sensor CSV with a timestamp first field | Delimited |
| `ts \| INFO \| msg` | Log |
| JSON object, JSON array, NDJSON | Json |
| `[INFO] started` | Log, **not** Json |
| `<?xml`, SVG without declaration, HTML doctype | Xml / Xml / Html |
| YAML with `---`, k8s YAML | Yaml |
| `Note: x` prose | Unknown |
| INI, TOML | Ini |
| `#!/usr/bin/env -S bash`, `#!/usr/bin/pwsh` | Shell / PowerShell |
| `@echo off` | Batch |
| empty, one line `whole` | Unknown, `undecided=false` |
| 3 log lines, not whole | `undecided=true` |
| 64 KiB of `a` | Unknown, timed |

Also: a CRLF twin of every fixture gives the same verdict.

| Sabotage | Expected failure |
|---|---|
| remove the comma prose guard | the prose fixture becomes Delimited |
| remove the JSON structural check | `[INFO]` becomes Json |
| remove the decimal-comma rule | the semicolon fixture becomes `,` |
| remove the CR strip | the CRLF twins diverge |

**CSV grammar** (`odin test` plus `tablecellstest`). Corpus: `5" pipe,steel,3`, `a, "x,y",c`, `a,"b"x,c`, `a,"unterminated`, quote-all lines, the trailing-delimiter case.
- For every line, the three views agree on field count and values.
- Splicing `csv_serialize(value(i), force_quote = quoted)` into span i leaves every other field's value unchanged.

| Sabotage | Expected failure |
|---|---|
| restore `in_q`-anywhere in the ranges view | fails on `5" pipe` |

**`tablegridtest` additions:**
- Click a cell of `a,"b",c` and commit without typing: buffer byte-identical, `!doc.modified`, revision unchanged. Sabotage: remove the equality return.
- An `open` cell refuses to start editing.
- A line over 8 KiB refuses past the cap.
- Filter with no sort, then a length-changing edit: the rows below still resolve. Sabotage: restore `:2432`.

**`filetypeseamtest`** (new, one-argument; the "every consumer agrees" seam test).
- The matrix:
  - extension: `.csv .txt "" .log.1 .json .md .xyz .tsv(upper-case .TSV) untitled`;
  - content: comma CSV, semicolon CSV, log, JSON, prose, markdown;
  - source: extension / sniff / user.
- Each case is built through both `doc_open` (temp files under `NEWTPAD_SESSION_DIR`) and `doc_from_content`.
- Assert, for `t := doc_file_type(doc)`:
  - `doc_lexer(doc) == FILE_TYPES[t].lexer`;
  - `doc_can_table` == (`delim != 0` or untitled);
  - `doc_can_markdown` == (`markdown` or untitled);
  - the palette shows `Toggle_Table` iff `doc_can_table`;
  - `format_kind_for` == `formatter`, or the first-byte fallback when `formatter == .None`;
  - `table_choose_delim == delim` (and `.TSV` gives a tab);
  - the language cell from `status_bar_layout` == `name`, with tag `.Set_File_Type`;
  - `lex_index_start` spawns iff the lexer is stateful and the file is unmapped;
  - after `doc_type_set_user(.Markdown)` on a `.txt`, the lex index is rebuilt for the new lexer (`lex_index_valid`) and the menu enablement flips.
- **Source guard:** read `highlight.odin`, `doc.odin`, `table.odin`, `lex_index.odin`, `markdown.odin` and `commands.odin` with comments stripped, the way `stalefocustest` does. Assert there is no `path_has_ext(`, no `highlight_lexer_for(`, no `has_suffix(doc.path`, and no `MARKDOWN_EXTS`. `file_type.odin` is the only place an extension is read.

| Sabotage | Expected failure |
|---|---|
| reintroduce `strings.has_suffix(doc.path, ".tsv")` in `table_choose_delim` | the guard and the upper-case `.TSV` case |
| make `doc_draw` read `highlight_lexer_for(doc.path)` again | the guard, and the lexer assertion on sniffed docs |
| apply `table_default` to `.Sniffed` | the "sniffed `.txt` opens as text" case |

**`statusbartest` additions:**
- Across type labels "Plain Text" ↔ "CSV (semicolon)", the boxes of Encoding, LF and Tab are exactly equal (an equality, as §6db did).
- Typing into a sniffed document leaves the label unchanged. Sabotage: re-resolve on edit.

**`palettetest` additions:**
- Pick mode lists every type plus the detect row; `semi` filters to CSV (semicolon); `yml` finds YAML.
- Enter sets `.User` and writes `filetypes.txt`.
- Esc changes nothing.

**`typememtest`** (new):
- set, reload the store, reopen → the type is restored;
- the 513th entry evicts the oldest;
- "Detect" removes the entry;
- two-writer merge;
- Save As carries the choice;
- a moved file falls back to the sniff.

**`sessiontest`:**
- A format-7 round trip with an untitled override.
- A format-6 file restores, with the type taken from extension or sniff.
- Handover 2 and 1 both read.

**`viewmemtest`:** a sniffed `.txt` never takes a family default; learning ignores sniffed files.

**`lexcoveragetest`:** re-pointed as described in §1.

## 9. Tasks, in dependency order (each reviewable alone)

- **S1. CSV correctness (prerequisite).**
  - `base/csv.odin` iterator; `table.odin` views over it; `table_edit_orig` plus the no-op commit; quoting preserved; `open` and T-13 refusals; the T-03 one-liner as a separate commit.
  - Tests: `tablecellstest`, `tablegridtest`, base unit test.
  - Risks for the reviewer: the sort path's allocation-free claim (`csv_field_into`); the `table_edit_line_intact` interplay.
- **S2. Sniffer in `base`.** `sniff.odin` and `sniff_test.odin`; lift the `lg_*` scanners to package-private. No wiring yet.
- **S3. Type table, field and migration (extension only).**
  - `file_type.odin`; the `Document` fields; resolution inside the constructors and at the save path change; every row of §1 migrated; `file_types_check`; lexcoveragetest re-pointed; the two delimiter adapters; the rules seed text.
  - The only behaviour change is the documented consolidation list.
  - Test: `filetypeseamtest` with the extension rows and the source guard.
- **S4. Sniff wiring and the type-change machinery.**
  - Generic extensions are sniffed; `doc_type_set` side effects; `Doc_View` carry for reload; re-sniff hooks (reload, append-undecided, paste-into-empty, restore); family default and learning gated on source.
  - Tests: the full `filetypeseamtest` matrix, `viewmemtest`.
- **S5. UI.** `Set_File_Type`, palette Pick mode, the status cell dispatch, the View row with live label, the disabled hint. Tests: `statusbartest`, `palettetest`, `menutest`.
- **S6. Persistence.** `filetypes.txt`, session format 7, handover 2. Tests: `typememtest`, `sessiontest`.
- **S7. Close-out.** HANDOFF §6dg entry, version bump; §7's mode list gains `filetypeseamtest` and `typememtest`.

## 10. Where this touches Spec 2 or the parallel batch

**Parallel batch `fix/known-bugs-2`:**
- `doc_absorb_append` (`doc.odin:3466-3507`): S4 adds the append re-sniff hook where they change tail-follow. Land it after them and keep it to one call, `doc_type_resolve(doc, .Appended)`.
- `doc_reload_forced` (`doc.odin:3521-3565`) and `Doc_View` (`view.odin`): S4 carries the type here. They may carry find state here for 09-04. Same region, additive.
- `doc_draw` (`doc.odin:5345`): S3 changes only the lexer line. Their gutter work is at `:5379-5467`. Small textual proximity.

**Spec 2:**
- Both add `Command_Id`s, `command_table` rows and binding rows (`commands.odin` enums and tables). These are mechanical conflicts; land the specs in sequence.
- Both edit the `Document` struct and `test_modes.odin`.
- Both edit `doc_draw`, on different lines.
- `doc_lex_state_at` serves the filter rows' per-row state (`doc.odin:5495`), and S3 changes its lexer source. The filter view's colouring follows the type with no Spec 2 work.

## 11. Risks and open decisions (recommendation first)

1. **Fix T-01/T-02 in this batch, or use a read-only grid for sniffed files?** Fix them (S1). Read-only is a second grid mode that would be thrown away.
2. **Label for a sniffed type?** The plain name, with the evidence in the picker. "CSV (auto)" costs width in a drop-priority group and adds a second convention.
3. **Family default views on sniffed types?** Never. A guess must not change the view.
4. **Save As with a user override to a different Known extension?** Drop the override. Keep it if the new extension is Generic or maps to the same type.
5. **Unknown extensions now read "Plain Text", not the uppercased extension?** Accept. The cell names what drives colouring. Alternative: keep the old fallback only for Plain + unknown extension.
6. **Accept the consolidation changes in §2** (XML/HTML colouring on more extensions; `.scss`, `.cc`, `.cmd`, `.tab`, `.psv` gain lexers; `.sass` stops being formatted)? Accept. The table forces a decision per row anyway.
7. **Memory store:** 512 entries, LRU by set time, path-keyed (moves lose it). Accept.
8. **YAML and INI only with strong markers; Markdown never sniffed.** Accept.
9. **Untitled sniff on the first paste into an empty buffer?** Yes. It is a deliberate act and lands once.
10. **Risk: T-05.** The column count is sampled from 500 lines, and logs-as-CSV will hit it more often. File it; do not fix it here.
11. **Risk:** `lex_delimited` (`base/lex_delimited.odin:95`) has its own quote handling. Colouring can still disagree with the grid on malformed rows. It is cosmetic; recommended follow-up: drive it from `csv_next_field`.
12. **Risk:** U-04 (the palette runs targetless tab commands). The new Pick mode must not inherit that path. `Set_File_Type` always targets the active document, which is correct for both the cell and the palette.

### Critical Files for Implementation (Spec 1)
- E:\Code\Newtpad\src\program\highlight.odin
- E:\Code\Newtpad\src\program\doc.odin
- E:\Code\Newtpad\src\program\table.odin
- E:\Code\Newtpad\src\program\palette.odin
- E:\Code\Newtpad\src\program\session.odin

---

## Owner decisions (Wyatt, 2026-12-09)

- Detect from content, with an override; remember the choice per file. (Taken before this spec.)
- §11.5: the status cell shows the real type ("Plain Text", "CSV", "Log"), not the uppercased extension.
- §11.1: T-01/T-02 are fixed first, in this batch. All other §11 items stand as recommended.
