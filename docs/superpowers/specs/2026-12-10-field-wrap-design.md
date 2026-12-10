# SPEC: Field wrap (logs wrap at their field boundaries)

Save as `docs/superpowers/specs/2026-12-10-field-wrap-design.md`. Status: design. Build it after filter-context-lines (owner decision 4).

Citations are `main` at `088db17` (v0.108.0). Paths are under `src/program/` unless they say otherwise. Proc names are the stable reference, because line numbers drift.

---

## 0. What the owner asked for, and what binds

The owner's words: a toggle "where lines would wrap into a tabbed block or something, with coloring/etc for ease of reading", for a work log whose lines run past 250 characters.

His four decisions bind this spec:

1. **Layout.** Lines wrap at field boundaries with a hanging indent:
   - the leading fields stay on the first visual row;
   - each later field starts its own indented row;
   - the message comes last;
   - each field gets its own colour role;
   - it is the same model as word wrap, so selection, copy, find and filter are unchanged.
2. **Field source.** A `.lang` log definition supplies the fields. When none applies, an automatic delimiter fallback does. The user can correct it with his own `.lang`.
3. **Trigger.** A per-tab toggle (View menu, palette, status bar, a chord), remembered per file type like the md/table defaults. No settings row.
4. **Order.** Built after filter-context-lines.

Example fixture line. The names are invented; never use the owner's data.

```
<2026-12-02 10:20:02.574-05:00>,<0:51200:7312>,<LumenAgent.exe>,<TaskBroker.cpp(412)>,<acme::lumen::core::TaskBroker::OnTaskFinished>,<TASK_BROKER>,<debug>, Evaluating task completion: pid=2210 path='\device\harddiskvolume2\program files\lumen\worker.exe' state=done
```

Drawn under field wrap (header through `exe`, indent 4):

```
  12 <2026-12-02 10:20:02.574-05:00>,<0:51200:7312>,<LumenAgent.exe>,
         <TaskBroker.cpp(412)>,
         <acme::lumen::core::TaskBroker::OnTaskFinished>,
         <TASK_BROKER>,
         <debug>,
         Evaluating task completion: pid=2210 path='\device\harddiskvolume2\program
           files\lumen\worker.exe' state=done
```

- The delimiter bytes (`,` and `, `) stay at the end of the row before the break.
- A row is a byte range of the source. Nothing is inserted.
- A field longer than the measure wraps inside itself by the word-wrap rule, at indent + 2.

---

## 1. The row model

### 1.1 Where rows come from today (one producer already exists)

Every row break in the editor and the filter view comes from `wrap_row_end(doc, t, p, cols, line_start)` (`doc.odin:785`). It is called with the logical line's start. Every hanging-indent offset comes from `wrap_indent_cells` (`doc.odin:748`) through `row_indent_cells` (`doc.odin:771`). §6cc/§6ce made these two the single producers.

Their consumers:

- **Row walk.** `visible_next` (`doc.odin:2232`): the filter branch at 2248-2252 and the editor branch at 2272-2273, both passing `it.line_st`.
- **Navigation, scroll and caret.**
  - `eff_next_row` 907, `eff_row_start` 915, `eff_prev_row` 927, `eff_row_end` 957;
  - `next_visual_row` 849, `visual_row_start` 859, `prev_visual_row` 870;
  - `doc_max_top` 6522, `doc_scroll` 6617, `doc_ensure_cursor_visible` 6735, `doc_reanchor_view` 6711, `doc_scroll_to_fraction` 5839;
  - the vertical caret moves at 5883-5908.
- **Filter view.** `filter_line_rows` 1625, `filter_vrow_end` 1657, `filter_next_row` 1670, `filter_back_rows` 1679, `filter_max_top` 1720.
- **The indent offset.**
  - the draw: `ind_x` at 7091;
  - the caret: 7255;
  - `doc_pos_at`: 6358 and 6363;
  - `doc_selection_rects`: 6387;
  - `find_match_rects`: `find.odin:2178`;
  - `links_layout`: `links.odin:709` and `:747`.
- **Gutter.** `gutter_rows` (7304) numbers a row only when `start == it.line_st`. Continuation rows are already blank (v0.94.0's rule).

There is no separate wrap cache. A row start is recomputed by calling `wrap_row_end` from the line start.

**So field wrap enters at exactly two procs, and nothing else changes shape:**

1. **`wrap_row_end`** gains a field break: the row ends at the first field-break offset `b > p` of its logical line, if that comes before the word-wrap break. It returns `(b, false)`, a mid-line break, exactly like a wrap point. So `next_visual_row` (`return e, e > p`), `Visible_Iter.fresh` (stays false), the gutter's blank continuation rows, `eff_*`, the filter walk and the context rows all follow with no edit.
2. **The hang** moves into one new producer, `row_hang_cells`. Both `wrap_row_end`'s budget (790-792) and `row_indent_cells` (771) call it. Draw, caret, click, selection rects, find rects and link hits stay on one number. This is the §6cc/§6ce seam.

```odin
// fields.odin (new, program)
FIELD_INDENT       :: 4   // cells; a definition may say 2..8 ([fields] indent)
FIELD_CACHE_N      :: 64  // direct-mapped by line start

// THE hang for the row starting at row_start of the logical line at line_start.
// 0 on a first row. Under field wrap with a split for this line: the field
// indent on a row that starts at a field break, and the field indent +
// WRAP_INDENT_EXTRA on a continuation inside a field. Otherwise
// wrap_indent_cells (today's rule). Clamped to cols / WRAP_INDENT_MAX_FRAC
// in both cases.
row_hang_cells :: proc(doc: ^Document, t: ^plat.Text, line_start, row_start, cols: int) -> int

// The first field break strictly after p on line_start's line, or -1.
field_next_break :: proc(doc: ^Document, line_start, p: int) -> int

// The cached split of the logical line at ls, or ok=false
// (no field wrap, no source, not a real line start, longer than
// FIELD_LINE_CAP, pattern miss, or budget out).
field_line_split :: proc(doc: ^Document, ls: int) -> (s: ^base.Field_Split, ok: bool)
```

**The edits:**

- **`wrap_row_end`, at 790-792.** It becomes:

  ```odin
  if line_start >= 0 && p > line_start {
      c = max(1, c - row_hang_cells(doc, t, line_start, p, cols))
  }
  brk := field_next_break(doc, line_start, p) if line_start >= 0 else -1
  ```

  In the inner loop, before the `'\n'` test: `if brk >= 0 && pos + i >= brk {return brk, false}`. A break is always before the line's `'\n'` (§2.1), so the newline test is never shadowed.
- **`row_indent_cells`.** After its existing capped `ls` and the `!exact || ls >= row_start` early-out, it returns `row_hang_cells(doc, t, ls, row_start, cols)`. Its `!doc_wraps(doc)` guard stays.
- **`doc_wraps`** (687) gains `|| doc.field_wrap`. Field wrap implies wrap, so these follow with no edit:
  - `line_wrap_decision` (644);
  - `eff_wrap_at` (713);
  - H_SCROLL forced to 0 (269);
  - `doc_update_max_hscroll`/`doc_max_hscroll` return 0 (6583, 6610);
  - `doc_view_cols` gets `wrapping` (`main.odin:2053`, `:2883`);
  - `filter_line_wraps` (1618);
  - `block_blocked_by_view` refuses column selection (`block.odin:127`).

**`Document` gains:**

- `field_wrap: bool`
- `fields: Field_Source` (§2.3)
- `field_cache: [FIELD_CACHE_N]Field_Cache_Entry`

All three are zero-initialised. `doc^ = fresh` on reload zeroes the cache and the source; `field_wrap` is carried by `Doc_View` (§4.5).

### 1.2 The Shape A trap this must not fall into

`eff_wrap_at` (711) returns `pt_line_start_cap(off, WRAP_START_CAP)`, which may be a **non-exact** start when `doc_wraps` is true (713 returns before the `exact` check). A deep row of a line longer than 8 KiB is therefore asked about with a fake "line start" 8 KiB back. If the next `'\n'` lies within 8 KiB after that fake start, a naive `field_line_split` would read a fake line and split it with confidence. That is a confident wrong answer.

**Rule.** `field_line_split(ls)` first checks the one-byte predicate `ls == 0 || byte_at(doc, ls - 1) == '\n'`. When it fails, the answer is no split, and it is cached negative.

Only then does it read `[ls, ls + FIELD_LINE_CAP + 1)`. No `'\n'` in that window means no split (the line is too long).

`FIELD_LINE_CAP :: WRAP_START_CAP`, with `#assert(FIELD_LINE_CAP <= RENDER_LINE_CAP)`. For any line within the cap, every row's `pt_line_start_cap` is exact, so `visible_next` (with the real `line_st`) and `eff_*` (with `eff_wrap_at`'s `s`) ask about the same line and get the same answer. Lines over the cap get plain word wrap, exactly as today.

**A 100 MB single line.** Every fake start fails the predicate with one byte read. The real start (offset 0) costs one capped 8 KiB read, cached. So no hang and no unbounded walk.

### 1.3 The cache

```odin
Field_Cache_Entry :: struct {
    ls:    int,               // key
    rev:   u64,               // doc.revision when filled
    gen:   u64,               // doc.fields.gen when filled
    ok:    bool,
    split: base.Field_Split,  // offsets relative to ls
}
```

- **Indexing.** Direct-mapped, slot `(ls >> 4) % FIELD_CACHE_N`. A hit needs `ls`, `rev` and `gen` to match.
- **Main thread only.** `wrap_row_end` needs a `^plat.Text` and is never called from a worker.
- **Width-independent.** Breaks are byte offsets, so a resize never invalidates it.
- **`doc.revision` covers every content change.** Edits, appends and whole-buffer replacements all bump it (`doc.odin:2784-2791`).
- **Why direct-mapped is fine.** `eff_prev_row`'s loops call `wrap_row_end` many times per line, and all hit one slot. A 60-row frame touches at most about 60 distinct starts.
- **Counter.** `field_split_fills` (a package int, like `hl_bytes_examined`) lets the perf test prove the cost tracks the viewport.

### 1.4 What each consumer gets, verified against the code

| Consumer | What it gets |
|---|---|
| Draw / Draw_Trace | `visible_next` rows; `x0 = col_x + row_indent_cells` |
| Click (`doc_pos_at` 6345) | the same walk and the same `row_indent_cells` |
| Caret x (7255) | `row_indent_cells` |
| Up/Down/PageUp/wheel | `eff_*` with `ls` (audit 07-06's fix already passes it) |
| Selection rects (6370), find rects (`find.odin:2178`), links (`links.odin:709,747`) | the same row walk and indent |
| Scroll range, tail pin | `doc_max_top` (6522) walks `eff_prev_row`; `filter_max_top` walks `filter_back_rows`. Field rows count as rows, so pinning is exact. |
| Gutter | one number per logical line; field rows are continuations, so blank (v0.94.0) |
| Copy/cut | the selection is a byte range, so the source bytes go out, with no newline or indent added |
| Find/replace | unchanged (offset-based) |
| Filter view | `filter_line_rows`/`visible_next`'s filter branch pass `r.line_start`, so listed lines field-wrap |
| Context rows (next feature) | a `Context` row's `line_start` is a real line start, so it field-wraps. A `Gap` has zero bytes and does no wrap test (context spec §2), so it is unaffected. |

The caret moves across field rows as in word wrap. A caret exactly at a break offset belongs to the row after it (`eff_row_start`'s `off < e`), as at a wrap point.

---

## 2. Field detection

### 2.1 The split (base, pure, budgeted)

```odin
// src/base/fields.odin (new)
FIELD_MAX         :: PAT_MAX_GROUPS        // 9 fields, + the message
FIELD_SPLIT_STEPS :: LANG_ROW_STEPS        // 2048, measured (§6dq); one budget per line
Field_Split :: struct {
    n:      u8,                          // fields found
    header: u8,                          // fields 0..header-1 sit on the first row
    lo, hi: [FIELD_MAX]i32,              // field k's bytes, relative to the line; -1 = absent
    msg:    i32,                         // the message's first byte, or -1 (none/empty)
    role:   [FIELD_MAX]u8,               // LANG_ROLE_NONE / LANG_ROLE_LEVEL / an fg index
    breaks: [FIELD_MAX + 1]i32,          // ascending break offsets (derived)
    nb:     u8,
}
lang_fields_split  :: proc(d: ^Lang_Def, line: []u8, steps: ^int) -> (s: Field_Split, ok: bool)
fields_auto_split  :: proc(a: ^Field_Auto, line: []u8) -> (s: Field_Split, ok: bool)
fields_breaks      :: proc(s: ^Field_Split, line_len: int) // fills breaks/nb from lo/msg/header
```

**Breaks.** For each present field k ≥ `header`, `lo[k]` is a break. So is `msg` when `0 < msg < len(line minus CR)`. Breaks are strictly ascending. A break at 0 or one equal to the previous is dropped. The bytes between fields are delimiters and stay on the previous row.

**Never partial.**

- If the pattern runs out of steps (`out_of_steps`), the line has **no split**.
- If any present capture is out of order or overlaps the previous one, the line has **no split**.
- In either case the line word-wraps.

A partial split would put later fields into "the message" with confidence. That is Shape A. The budget hit is counted on the definition's own `budget_hits`/`hot_rule`, so `langs_frame`'s existing notice names `file:line`. No new notice path.

### 2.2 The `.lang` grammar addition: `[fields]`

This is a new single table in `lang.odin`:

- `Table` enum (202) and `TABLE_NAMES` (507) gain `.Fields = "fields"`.
- `p_header`'s non-array branch accepts it, and "appears twice" is an error (555).
- `p_apply` (669) gains a `.Fields` arm.
- `Lang_Def` (118) gains the fields below.
- The format stays `format = 1`: an older build warns "unknown table [fields] -- ignored" (542), which is the right degradation.

| Key | Type | Meaning |
|---|---|---|
| `pattern` | string | **Must start with `^`** (error otherwise). Compiled by `pat_compile` (`lang_pat.odin:167`), case-sensitive. Each capture group is one field, numbered by `(` position (`lang_pat.odin:31`). The **end of the whole match** is where the message begins, so put the separator before the message in the pattern (`,\s*`). The rest of the line is the message. Never capture the message: `(.*)` would cost one step per byte. |
| `names` | string array | One name per group, in order; 1..`PAT_MAX_GROUPS`; names unique, `[a-z0-9_-]`, ≤ 16 bytes. Error if the count ≠ the pattern's group count. |
| `roles` | string array | One per group, like `[[match]] roles`: a foreground role name (`LANG_FG_ROLES`, `langs.odin:71`), `""` = uncoloured (the document's lexer and `rules.txt` show through), or `"@level"` = look the field up in `[levels]` (`LANG_ROLE_LEVEL`, `lang.odin:68`). For a field, the lookup key is the capture trimmed of blanks and **one enclosing pair** of `<>`, `[]`, `()`, `""` or `''`, so `<debug>` finds `debug`. Case-insensitive, as `[levels]` is. Not found = uncoloured. |
| `header` | string | Name of the last field on the first row. Default: the first field. |
| `indent` | int | Field hang in cells, 2..8. Default `FIELD_INDENT` (4). |

Two further changes:

- **Groups must not nest.** A nested group is a compile error: "fields are flat -- one group per field". This is checked from each group node's `g_lo/g_hi` (`lang_pat.odin:64`).
- **`[[sample]]` gains `fields`.** A string array of the expected field texts in order (`""` = absent). `lang_check_samples` (`lex_lang.odin:780`) splits the sample line with `[fields]` and **warns** on a mismatch, like spans. Every built-in with `[fields]` ships one, and `langtest` holds it.

`[fields]` never changes a definition's type, detection or colouring when field wrap is off. Its roles are drawn **only** under field wrap (§3).

### 2.3 Which source a document uses

```odin
Field_Source_Kind :: enum u8 {None, Definition, Auto}
Field_Source :: struct {
    kind:      Field_Source_Kind,
    slot:      int,              // lang slot for .Definition
    auto:      base.Field_Auto,  // for .Auto
    key_type:  File_Type,        // resolved for this type...
    key_lgen:  u64,              // ...and this g_lang_gen
    undecided: bool,             // the sample was whole and too short to judge
    gen:       u64,              // bumped on every re-resolve; the cache key
}
doc_field_source :: proc(doc: ^Document) -> ^Field_Source // lazy: re-resolves when key_type/key_lgen moved
```

**Resolution order** (decided once per key, and only while `field_wrap` is on; the head is read once):

1. The document's type **is** a definition with `[fields]` (the user chose it, a user definition claimed it, or the extension names it): `.Definition`, that slot.
2. Otherwise, for types `Plain` or `Log` only: run `[detect]` (`lang_detect`, `lex_lang.odin:704`) of every **loaded definition that has `[fields]`** over the head (`SNIFF_TYPE_BYTES`). User definitions go first, then built-ins, sharing one `LANG_DETECT_STEPS` budget, exactly as `langs_detect` (`langs.odin:270`) does. The first hit gives `.Definition`. **The type does not change.** This is a new proc, `langs_detect_fields(doc) -> (slot, ok)`, beside `langs_detect`.
3. Otherwise, for `Plain`/`Log`: the automatic fallback (§2.4). If confident, `.Auto`.
4. Otherwise `.None`. The rows word-wrap, and the status bar says so (§4.3).

**Recommendation (decision D2): the field split may come from a definition whose `[detect]` matches while the type stays `Log`.**

- v0.102.0's rule (§6dq review round 2, `filetype.odin:360-372`) is that built-in log formats never **re-type** a file, because re-typing lost Log's level and number colours and outranked `rules.txt`.
- Taking only the **boundaries** changes neither the lexer nor the precedence. The owner keeps type `Log`, `lex_log` colouring and `rules.txt`; field wrap borrows the split.
- Step 1 still lets him pick the type himself (Set File Type → Angle-Field Log) for the definition's own `[[match]]` colouring.

**Why not other types:**

- A CSV row has the grid.
- Markdown has its own views.
- In code, "fields" are meaningless.

For those types, steps 2 and 3 are skipped. Field wrap still toggles there but resolves `.None` and word-wraps, so the toggle never refuses for type reasons.

**Re-resolve triggers.** All of these are automatic through the key; nothing is pushed:

- a type change (`doc_type_set`, `filetype.odin:531`);
- `g_lang_gen` bumps (`langs.odin:134`, a `.lang` reload);
- a reload (`doc^ = fresh` zeroes the source);
- an append while `undecided` (an empty log that starts filling), mirroring `doc_type_append_resniffs` (`filetype.odin:462`).

`gen` is bumped on each re-resolve. It is part of the cache key, so the old splits die.

### 2.4 The automatic fallback (Shape A honest)

```odin
Field_Auto_Kind :: enum u8 {None, Bracketed, Tab, Pipe}
Field_Auto :: struct {
    kind:   Field_Auto_Kind,
    open:   u8,  // Bracketed: '<' '[' or '"'
    sep:    u8,  // Bracketed: ',' ';' or ' '
    count:  int, // structured fields before the message (the modal count)
    header: int, // fields on the first row
}
fields_auto_detect :: proc(sample: []u8, whole: bool) -> (a: Field_Auto, undecided: bool)
```

**The look.** It is the sniffer's: the first 64 KiB, the first 50 non-blank logical lines, with indented and `at ` continuation lines skipped (`sniff.odin`'s log rule).

**The candidates**, each measured as the **leading structured prefix** of a line (the message may contain anything):

- **Bracketed.** A maximal run from column 0 of `open…close` tokens (`<…>`, `[…]` or `"…"`, with no nested opener and a closer within 512 bytes), joined by `sep` with optional spaces. Fields are the tokens; the message is what follows the last `sep`. This covers `>,<`, `],[` and `;` or `,` between bracketed or quoted fields.
- **Tab.** The count is the modal number of tabs.
- **Pipe.** The count is the modal number of ` | ` separators.

For Tab and Pipe, the line splits at its first `count` separators and the rest is the message.

**The verdict.** A candidate qualifies when **≥ 90 %** of the sampled lines (and ≥ 5 of them, or every line of a whole sample of ≥ 2) give the **same** count, with count ≥ 2.

- If several qualify: Bracketed, then Tab, then Pipe. If two qualify with different counts, the answer is **None**. Ambiguity is not a split.
- A whole sample under 5 lines means `undecided`, and it is re-asked on append (§2.3).
- On a line where a confident candidate does not reproduce `count`, that line gets **no split** and word-wraps. It is never forced.

**Header.**

- Field 0 is on the first row.
- So is field 1 when field 0 is a timestamp (`lg_scan_iso`/`lg_scan_bracketed` on its inner text, `lex_log.odin`) and field 1's inner text is a level word (the sniffer's `sniff_level_at`).
- Otherwise header = 1.

Auto fields carry **no roles** (all `LANG_ROLE_NONE`) except a level field, which gets the Log lexer's own level colour through the lexer slot (§3). The auto path gives layout, not invented colour.

**Not in the fallback:**

- bare `,` or `;` (prose and CSV; the grid owns delimited text);
- a bare space.

### 2.5 The shipped definitions

**New built-in: `langs/angle-field-log.lang`.**

- This adds one `File_Type` row, `.Angle_Field_Log`, after `.Syslog` (`filetype.odin:74`). It must sit before `User_00`. Store keys are strings, so no on-disk enum integer moves (§6dm).
- `LANG_BUILTINS` (`langs.odin:44`) gains `{"angle-field-log", .Angle_Field_Log, #load(...)}`.
- `LANG_BUILTIN_N :: 18`.

```toml
# Angle-bracket field log: comma-separated <fields>, then free text -- a
# built-in language definition. Common in vendor service logs:
#   <stamp>,<session:pid:tid>,<exe>,<file(line)>,<function>,<module>,<level>, message
format = 1
id = "angle-field-log"
name = "Angle-Field Log"

[files]
# No extension: a .log is the built-in Log type (HANDOFF §6dq). Set File Type
# picks this; field wrap borrows its [fields] without re-typing (spec §2.3).
fence = ["angle-log"]

[detect]
# An ISO stamp in angle brackets opens the line, and another <field> follows.
sample_line = '^<\d{4}-\d\d-\d\d[ T]\d\d:\d\d:\d\d[.\d]*([+-]\d\d:?\d\d|Z)?>,<'
min_matches = 3

[syntax]
numbers = false

[levels]
trace = "Text_Muted"
debug = "Text_Muted"
verbose = "Text_Muted"
info = "Text_Secondary"
notice = "Text_Secondary"
warn = "Warning"
warning = "Warning"
error = "Danger"
err = "Danger"
critical = "Danger"
fatal = "Danger"

[fields]
pattern = '^(<\d{4}-\d\d-\d\d[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),(<[^>]*>),\s*'
names = ["time", "ids", "exe", "source", "function", "module", "level"]
roles = ["Text_Muted", "Syn_Number", "Syn_Xml_Tag", "Syn_String", "Syn_Type", "Syn_Keyword", "@level"]
header = "exe"
indent = 4

# Colouring when this IS the file's type (field wrap off or on):
[[match]]
pattern = '^<[^>]*>'
role = "Text_Muted"

[[match]]
pattern = '<(trace|debug|verbose)>'
role = "Text_Muted"
case = "insensitive"

[[match]]
pattern = '<(warn|warning)>'
role = "Warning"
case = "insensitive"

[[match]]
pattern = '<(error|err|critical|fatal)>'
role = "Danger"
case = "insensitive"

# key=value in the message: the key muted, the value by kind.
[[match]]
pattern = '\b([\w.]+)=(''[^'']*''|"[^"]*"|\d+\b|\S+)'
roles = ["", "Text_Muted", "Syn_String"]

[[sample]]
line = "<2026-12-02 10:20:02.574-05:00>,<0:51200:7312>,<LumenAgent.exe>,<TaskBroker.cpp(412)>,<acme::lumen::core::TaskBroker::OnTaskFinished>,<TASK_BROKER>,<debug>, Evaluating task completion: pid=2210 state=done"
expect = ["<debug>=Text_Muted", "pid=Text_Muted", "2210=Syn_String"]
fields = ["<2026-12-02 10:20:02.574-05:00>", "<0:51200:7312>", "<LumenAgent.exe>", "<TaskBroker.cpp(412)>", "<acme::lumen::core::TaskBroker::OnTaskFinished>", "<TASK_BROKER>", "<debug>"]
```

Notes on this definition:

- **Pattern size.** About 105 bytes and about 45 nodes, under `PAT_MAX_SRC` 200 and `PAT_MAX_NODES` 128.
- **Cost.** About 1 step per prefix byte, so a 250-byte prefix costs about 260 steps against a 2048 budget.
- **Known limit (stated in `docs/languages.md`).** A C++ function field holding `>` (`Foo<int>::Bar`) ends the `[^>]*` early, and the line **does not split**: it word-wraps. Honest, and the user can write a looser `.lang`.
- **The `''` inside a single-quoted string.** The implementer checks `p_string`'s literal rules (`lang.odin:369`). If a doubled quote is not supported, the value alternative is written `"[^"]*"|\d+\b|\S+` and the quoted-path case colours as `\S+`.
- **Role choices.** `Syn_Function` is avoided because `lang_role_legacy` (`highlight.odin:421-429`) draws it **plain** under the legacy Dark/Light themes. The function field uses `Syn_Type`, which every theme draws.

**Fields added to the shipped log definitions:**

- **`syslog.lang`**: header row = everything before the message, so field wrap gives the line a header row plus an indented message row. (`(<\d+>)?` may be absent; an absent field is no break, §2.1.)

  ```toml
  [fields]
  pattern = '^(<\d+>)?(\u\l\l [ \d]\d \d\d:\d\d:\d\d) (\S+) ([\w./-]+\[?\d*\]?):\s*'
  names = ["pri", "time", "host", "program"]
  roles = ["Text_Muted", "Text_Muted", "Syn_Type", "Syn_Keyword"]
  header = "program"
  ```

- **`access-log.lang`**: status and bytes stay one field, uncoloured, so the definition's 2xx/4xx/5xx `[[match]]` colours or `lex_log` still show through.

  ```toml
  [fields]
  pattern = '^(\S+ \S+ \S+) (\[[^\]]*\]) ("[^"]*") (\d{3} \S+) ?("[^"]*")? ?("[^"]*")?\s*'
  names = ["client", "time", "request", "status", "referer", "agent"]
  roles = ["Syn_Type", "Text_Muted", "Syn_String", "", "Syn_String", "Text_Muted"]
  header = "time"
  ```

- **`iis-log.lang`**: the column order is whatever `#Fields:` says, which a per-line pattern cannot know. V1 gives the stamp a row and the rest as the message. Directive lines (`#…`) do not match, so they do not split.

  ```toml
  [fields]
  pattern = '^(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d) '
  names = ["time"]
  roles = ["Text_Muted"]
  ```

---

## 3. Colouring

### 3.1 Where field spans enter

In `doc_draw`'s lex slot (7171-7179), after `doc_row_lex_spans`. Under field wrap, with `field_line_split(it.line_st)` ok and a row kind that is not `Context` or `Gap`, the slot's spans become:

```odin
// Field roles over the row, then the lexer's spans only where no coloured field is.
// One producer for the merge: highlight_merge_row's three slots stay links > lexer > rules.
doc_row_field_spans :: proc(doc: ^Document, s: ^base.Field_Split, ls, start, end: int,
                            lex: []plat.Text_Span, out: []plat.Text_Span) -> int
```

1. Emit one span per **coloured** field (role ≠ NONE, and `@level` found), clipped to the row `[start, end)` and rebased to row-relative.
2. Keep each lexer span that does not intersect an emitted field span.
3. Merge the two by start. Both are already sorted.

So:

- **The message**, and any field with role `""` or an unmatched `@level`, keeps the document's lexer (`lex_log` for type `Log`: levels, numbers, strings).
- **`rules.txt`** stays the lowest producer (`highlight_merge_spans_n`, `highlight.odin:581`; precedence comment `rules.odin:22-29`). It colours inside the message and inside uncoloured fields. It loses to a coloured field exactly as it loses to a lexer token today, by being dropped whole.
- **This is decision D3.** The recommendation is "rules colour the message and uncoloured fields; field roles win on the fields they colour". It mirrors the existing lexer-over-rules decision. The other answer, rules over fields, would need a fourth producer and `HL_MERGE_MAX_PRODUCERS` raised (`highlight.odin:533`).
- **Context rows** draw `Text_Muted` with no lexer (context spec §4), so they get no field spans either. They keep the field **layout**. This is coordination point C1.
- **Under field wrap only.** With field wrap off, nothing here runs and colouring is byte-for-byte today's.

### 3.2 Roles: no new theme roles

All fields map onto existing `LANG_FG_ROLES` (`langs.odin:71`):

- timestamp → `Text_Muted`
- ids → `Syn_Number`
- exe → `Syn_Xml_Tag`
- source file(line) → `Syn_String`
- function → `Syn_Type`
- module → `Syn_Keyword`
- level → `[levels]` (`Text_Muted`/`Text_Secondary`/`Warning`/`Danger`)
- message → the document's lexer

§6v's budget is untouched. This is one table, `LANG_FG_ROLES`, read through `token_role`'s rules. The implementer converts a field role index to a colour through the same `LANG_FG_ROLES[r]` and `lang_role_legacy` path `token_role` (`highlight.odin:444`) uses, by building a `base.Token{kind = .Lang, role = r}` and calling `token_role`. No second mapping.

**`key=value` in the message.** It is expressible in the mini-language within budget: the `[[match]]` rule above costs about 3 steps per byte of a `key=value` and 1 per non-candidate byte through `match_first`. It colours only when the type **is** Angle-Field Log (that definition's lexer). Under type `Log` with a borrowed split, the message is `lex_log`'s. **Decision D5: V1 ships it this way**, with no mechanism to run a borrowed definition's `[[match]]` over a `Log` message.

### 3.3 No indent guide

ui-spec §8 (opened) specifies the hang ("original indent + 2 columns") and warns against stripes ("more turns a wrapped paragraph into stripes"). It specifies no guide line. Field wrap draws none. The hang plus the field colours separate rows.

---

## 4. The toggle

### 4.1 The command

- **`Command_Id`** gains `Toggle_Field_Wrap` after `Toggle_Wrap` (`commands.odin:73`). The table row (beside 309) is `.Toggle_Field_Wrap = {"Field Wrap", "View", .Active}`. Following the comment at 306-308, there is no "Toggle" verb; the check mark says it.
- **`filter_cmd_class`.** Joins the `.Pass` arm at 1649: `case .Toggle_Wrap, .Toggle_Field_Wrap, .Toggle_Table, …`. It moves `doc.top`/`filter_top_off` and the mode, never the caret or a byte. `filterkeytest` dispatches it from list focus.
- **Refusals**, the same three notes as `.Toggle_Wrap` (2315-2328), worded for this command:
  - table view: `[FIELD WRAP DOESN'T APPLY IN TABLE VIEW - press Ctrl+T]`;
  - Markdown Preview: `[FIELD WRAP DOESN'T APPLY IN MARKDOWN PREVIEW - press Ctrl+M]`;
  - Markdown Split: `[MARKDOWN SPLIT ALWAYS WRAPS - press Ctrl+M to leave it]`.
- **The action:**
  1. `doc.field_wrap = !doc.field_wrap`.
  2. `doc.top = base.pt_line_start(&doc.pt, doc.top)` (as 2330).
  3. Clear a live block (as 2331-2335).
  4. In the filter view, `doc.filter_top_off = 0`; `filter_clamp_top` (1766) settles it next frame.
  5. Learn the per-type default (§4.4).
  6. When turning on, call `doc_field_source(doc)` once, so the status label is right on the next frame.
- **Word wrap is radio-like.** `.Toggle_Wrap` under field wrap becomes `doc.field_wrap = false; doc.wrap = true`. Alt+Z from a field-wrapped view gives word wrap, and Alt+Z again gives none. `doc.wrap` keeps the user's word-wrap choice untouched while field wrap is on, so Ctrl+Alt+Z off returns to it.

### 4.2 Chord: Ctrl+Alt+Z (decision D4)

`Binding` has no shift bit (`commands.odin:446`; `keymap.odin` header rule 4), so Alt+Shift+Z is **not expressible** as a chord. Three options were weighed:

- **Ctrl+Alt+Z (recommended).** Free: no Ctrl+Alt+Z row in `default_bindings` (454-650 checked). It keeps the Z family for wrap, `command_chord` shows it in the menu and palette, and Ctrl+Alt is the existing "modified variant" pattern (Ctrl+Alt+S Save As, Ctrl+Alt+F Format). Risk: AltGr = Ctrl+Alt on some layouts; Z is not an AltGr letter on the common ones.
- **Alt+Shift+Z with shift read in `.Toggle_Wrap`'s action** (the `F2`/`Shift+F2` precedent at 519). Rejected: the menu and palette cannot show the chord, so it is hidden.
- **Cycling Alt+Z** off → word → field. Rejected: it changes a daily chord's meaning, and leaving word wrap would take two presses.

The row is `{.Z, true, true, .Editor, .Toggle_Field_Wrap}, // Ctrl+Alt+Z`. `keys.txt` can rebind it (an `.Editor` row).

### 4.3 Menu, palette, status bar, context menus

- **View menu** (`menu.odin:622`): `{cmd = .Toggle_Field_Wrap, checked = is_field_wrapped, enabled = has_doc}` right after Word Wrap. `is_wrapped` (179-182) becomes `d.wrap && !d.field_wrap`, so the two checks never both show.
- **Palette**: listed by the command table automatically ("Field Wrap", View).
- **Status bar.** There is **no wrap cell** in §13 or the code (`status_bar_layout`, `doc.odin:1178`; the right group is Following, Saved, language, encoding, EOL, tab width).
  - Word wrap shows as the **view name** between the two groups (`main.odin:3506`: `"    Wrap"`). That slot is deliberately not a cell: "the menus own the view".
  - Field wrap uses the same slot: `"    Field Wrap (Ctrl+Alt+Z)"`, or `"    Field Wrap - no fields found (Ctrl+Alt+Z)"` when the source is `.None`. That second label is the Shape A honesty made visible: the user sees why rows did not break.
  - Nothing moves. No `STATUS_CELL_MAX`/`STATUS_RIGHT_MAX` change (1071-1079).
  - **Decision D6.** The owner listed the status bar as a trigger. The recommendation is the label only, consistent with §6da/§6db refusing a hidden cycle and Wrap having no cell. The alternative is a clickable transient cell between `Saved` and the language cell. It would move nothing to its right, because the group is flush right. It means `STATUS_CELL_MAX` 10, `STATUS_RIGHT_MAX` 7, and `statusbartest`'s saturation and drop assertions extended.
- **Context menus.** None.
  - `editor_ctx_items` (`menu.odin:1033`) excludes Word Wrap on purpose (comment at 1029-1032, principle 3). Field Wrap follows.
  - `filter_ctx_items` (1076) has no wrap row. Its reserved slot between the separators is Show Context's. `Filter_Row_Target` (994) and `filter_target_at` (`doc.odin:2140`) need nothing. They resolve through `visible_next` and `filter_row_*`, so a right-click on a field row targets that row's bytes by construction.
  - The grid-cell menu is not applicable: Toggle_Field_Wrap is refused in table view.

### 4.4 Remembered per file type

The md/table defaults (`settings.odin:76-94`; learned at `commands.odin:2400` and 2565-2608; applied by `app_apply_view_defaults`, `app.odin:348`) are **per family** booleans. Field wrap is per **type**, so it needs a set.

- **Storage.** A new `settings.txt` key, `field_wrap_types <key>,<key>,…`, of `FILE_TYPES` store keys (`log`, `syslog`, `angle-field-log`, `lang:<id>`), most recently set first, at most 64. It is written by `settings_save` (482) and parsed tolerantly (an unknown key is kept as a string so a removed `.lang`'s entry survives, as `filetypes.txt` does, §6dq). There is no settings row (owner decision 3).
- **Learning**, in `.Toggle_Field_Wrap`. When `app.settings.remember_views && doc_type_is_named(doc)` (`filetype.odin:453`: Extension, User, Remembered; **never** Sniffed or Default), add the type's key when it turns on and remove it when it turns off. Then `settings_save`.
  - This is per type, so a User/Remembered type teaches it. Unlike the family `table_default`, which only an extension may teach because it is applied to every file of the family (2394-2399), here the type is exactly what the user named.
  - The rule kept from v0.98.0 is that a **sniffed** type never teaches and never applies.
- **Applying.** `app_apply_view_defaults` (fresh open only; it already returns for `!doc_type_is_named`, 354) sets `doc.field_wrap = type_key in field_wrap_types`. Restore never calls it (`session.odin:572-584`). The session carries the tab's own state (§4.5).
- **Caveat for the owner (decision D7).** A `.txt` copy of the vendor log sniffs **Plain Text**, not Log. `sniff.odin:616` accepts a stamp only after `[`, and `620` accepts `<` only before a level word. So it is neither named nor learned.
  - Field wrap still **works** on it: source steps 2-3 run for `Plain`.
  - It is just not remembered unless he sets File Type → Log once (User → remembered by path).
  - Optional task F8 makes the sniffer accept `<` + ISO stamp. It must not let the XML sniffer's root-element rule (`sniff.odin:437`) claim `<2026-…`, which starts with a digit and is not a name.

### 4.5 The view value, reload, session

- **`Doc_View`** (`view.odin:14`) gains `field_wrap: bool`:
  - `doc_view_capture` copies it;
  - `doc_view_apply` sets `doc.field_wrap = v.field_wrap && doc.kind == .Text`, cleared if the grid or a markdown view won (those refuse it).
  
  The reload carry (`doc.odin:4867/4906`) then keeps it for free.
- **Session.** The `<wrap>` column (`session.odin:501` writes `1 if d.wrap else 0`; 719 reads `pint(parts[3]) != 0`) writes **2** for field wrap. The reader maps 2 to `field_wrap = true, wrap = true`.
  - An older build reads 2 as `!= 0`, so word wrap: a safe degradation.
  - There is **no format bump**, because the session file is owned by in-flight work (§6dm). The one-line reader change at 719 and 815 is flagged to the block-read owner.
- **Other `doc.wrap` readers** that mean "is the view wrapping". A source guard in the seam test asserts these sites read `doc_wraps` or `field_wrap`:
  - `main.odin:2130` (Shift+wheel pans when `!doc.wrap`) becomes `!doc_wraps(doc)`. This is pre-existing for Split too, and harmless (`H_SCROLL` is forced 0) but wrong state.
  - `main.odin:3506`: the label (§4.3).
  - `menu.odin:181`: `is_wrapped`.
  - `drive.odin:1909`: add `"field_wrap"` and `"fields"` (the source kind and slot name) to the driver's state JSON.
  - `block.odin:503` (`if doc.wrap` in the Split note): unchanged, because block refusal already reads `doc_wraps` (127).

### 4.6 Interactions

| With | Behaviour |
|---|---|
| Word wrap | Radio-like (§4.1). Field wrap implies wrapping; `doc.wrap` is preserved underneath. |
| Reflow / Unwrap | Allowed; they rewrite source paragraphs (`reflow.odin`) and read no wrap state. A field-wrapped log line is one line to them. |
| Column selection | Refused, as under wrap (`block_blocked_by_view` via `doc_wraps`). |
| Split / Preview | Refused (§4.1); Split already force-wraps. |
| Table view | Refused. |
| Ctrl+L filter | Works: listed lines and Context rows field-wrap (§1.4). Ctrl+L after a jump restores `(filter_top, filter_top_off)`, which `filter_clamp_top` snaps to a real row start (1705-1709). |
| Tail-follow | Pinned by row count (`doc_max_top`, `filter_max_top`), so it follows as rows appear. `tailfollowtest` holds it (§5). |
| Go to Line | Lands on the logical line's first row (`eff_row_start`). |
| Bookmarks | Line-anchored; the mark sits on the line's first row as today. F2 works. |
| Find, Replace, Replace All | Unchanged (offsets). |
| Horizontal scroll | Off (`H_SCROLL` 0, 269). |
| Format Document, encodings, EOL | Unaffected. A CRLF line's CR is past every break (§2.1 trims CR before computing `msg`). |

---

## 5. Tests and sabotages

Every test is run green, then sabotaged with the FAIL lines recorded, then restored (development-loop §3). The fixtures are synthesised from invented names: `vendor.log` with 2,000 lines, mixed levels, 3 lines over 8 KiB, 2 lines with `Foo<int>` functions, and 1 stack-trace continuation line.

1. **`base/fields_test.odin`** (`odin test src\base`).
   - `lang_fields_split` on the fixture gives the exact field texts and `breaks`. A `Foo<int>` line gives no split. An absent optional group gives no break.
   - Out of steps gives `ok = false` and `n = 0`.
   - The `fields_auto_detect` corpus:

     | Input | Verdict |
     |---|---|
     | angle-comma log | Bracketed, 7 |
     | `[ts] [lvl] [mod] msg` | Bracketed |
     | tab log | Tab |
     | ` \| ` log | Pipe |
     | prose with commas | None |
     | CSV | None |
     | 60 % mixed | None |
     | two qualifying candidates with different counts | None |
     | 3-line whole sample | undecided |

   - The grammar: `[fields]` without `^`, a names/groups count mismatch, a nested group and a duplicate name are each an error with `file:line`. A `fields` sample mismatch is a warning.
   - Sabotages:
     - return the partial split on `out_of_steps`;
     - threshold 50 %;
     - Bracketed wins ties regardless of count;
     - drop the nested-group check.
2. **`fieldseamtest`** (headless GPU, like `filterseamtest`; `Draw_Trace`). Field wrap on `vendor.log` at three measures:
   - wide (every field one row);
   - the function field's cell width exactly, and ±1 (the boundary);
   - narrow, 30 cols (the function field wraps inside itself at hang + 2).

   For every drawn row:
   - `doc_pos_at` at the row's y and the hang's first cell gives `start`; columns 1, 3 and 7 give `+1/+3/+7` (the §6cc shape);
   - `x0 == col_x(char_w,0) + row_indent_cells*char_w`, with the indent equal to `FIELD_INDENT` on break rows and `FIELD_INDENT + 2` on in-field continuations;
   - a full-line selection gives one `doc_selection_rects` rect per row at that row's y and `x0`;
   - `find_match_rects` for a word on a field row sits at `x0 + its column`;
   - `gutter_rows` numbers only the line's first row;
   - `eff_next_row` chained from the line start equals the drawn starts, and `eff_prev_row` back equals them reversed;
   - `doc_max_top`'s walk equals the drawn row count at the bottom;
   - each expected field start is a row start, and fields 0-2 share row 0;
   - the >8 KiB lines have no field break (word-wrapped).

   Sabotages:
   - `row_indent_cells` still calls `wrap_indent_cells` (click and `x0` off by exactly the hang difference);
   - `field_next_break` consulted only from `visible_next` (eff chain ≠ drawn);
   - drop the real-line-start predicate (§1.2; the 9 KiB line splits a fake line, asserted via a deep-row `eff_row_start`);
   - `wrap_row_end` ignores the field hang in its budget (a row plus its hang overruns the measure, §6cc's width assertion).

   A source guard covers the `doc.wrap` readers in §4.5.
3. **`fieldnavtest`.**
   - Down/Up from each row lands on the next/previous drawn row (by start), through the real key dispatch.
   - Home/End stay within the row. PageDown moves the viewport's row count.
   - Shift+Down×3 from a field start, then Ctrl+C, equals the source bytes `[a, b)`. Ctrl+A copy equals the file.
   - Sabotages:
     - `eff_next_row` without `ls` (the audit 07-06 shape);
     - `wrap_row_end` returns `line_end = true` at a field break, treating it as a newline. `next_visual_row` then skips a byte, so the copy loses one byte and Down skips the break byte.
4. **`fieldfiltertest`.** Ctrl+L `debug` with field wrap on:
   - `Draw_Trace` rows equal `filter_next_row`'s chain;
   - `filter_target_at` per row gives that row's line;
   - the selection rects follow;
   - with context on (after X4), `Context` rows are field-split but carry no field spans (C1), and `Gap` rows draw one row.

   Sabotages: `filter_line_rows` passes `-1` as the line start; field spans applied to `Context` rows.
5. **`fieldsourcetest`** (scratch `NEWTPAD_SESSION_DIR`).

   | Input | Expected |
   |---|---|
   | `vendor.log` | type stays Log; source Definition(angle-field-log) |
   | the same as `.txt` | Plain; source Definition |
   | type set to Angle-Field Log | Definition (step 1) |
   | user `.lang` with `[fields]` and a matching `[detect]` | wins over the built-in |
   | `.lang` reload with changed `[fields]` | a new `gen`, re-split rows |
   | pipe log | Auto |
   | prose | None, and the label says "no fields found" |
   | empty log | undecided; after 6 appended lines, Auto |

   Sabotages: built-ins skipped in `langs_detect_fields`; no re-resolve on `g_lang_gen`; type changed by step 2.
6. **`fieldcolourtest`** (headless, like `highlighttest`).
   - Field spans appear on coloured fields with the `[levels]` colour for `<error>`.
   - The message keeps `lex_log` spans.
   - A `rules.txt` rule `pid=` colours inside the message; a rule matching inside `<TASK_BROKER>` (coloured) is dropped whole.
   - Field wrap off gives spans byte-identical to today's.
   - Sabotages: lexer spans kept inside coloured fields (overlap; the merge precondition fails); field spans drawn with field wrap off.
7. **`fieldperftest`** (gated like `langperftest`).
   - A 60-row frame of 8 KiB lines whose prefix is near-miss `<<<<…` under a definition: worst cold frame < 1000 µs release (12 ms debug); `field_split_fills` ≤ visible logical lines.
   - A **100 MB single-line file**: open, field wrap on, Ctrl+End, Ctrl+Home, 50 wheel frames. Bounded time, and bytes read per frame ≤ viewport × `RENDER_LINE_CAP`.
   - Sabotages:
     - `FIELD_SPLIT_STEPS :: 1<<30`;
     - no cache (`fills` explodes);
     - drop the line-start predicate (a split on the fake start);
     - drop the `FIELD_LINE_CAP` read cap.
8. **`fieldmemtest`** (scratch session dir).
   - Toggle on a `.log`, and `field_wrap_types` holds `log`; a second `.log` opens field-wrapped.
   - A sniffed `.txt` log: the toggle teaches nothing, and it opens unwrapped.
   - A User-set type teaches.
   - Off removes the key. `remember_views` off learns nothing.
   - Session round trip writes column value 2, and the restore gives field wrap.
   - Reload keeps it.
   - Sabotages: learn on Sniffed; apply on Sniffed; the session writes 1.
9. **`tailfollowtest`, extended** with field wrap on. Appends of 3-5-row records follow while pinned. The `Following` cell shows. It works in the filter view too. Scrolling up unpins.
10. **Updated existing modes.**
    - `filterkeytest`: the new command, classified `.Pass`, moves nothing from list focus.
    - `menutest`: View row order and checks.
    - `palettetest`: listed.
    - `statusbartest`: the mode label, and no cell count change (or D6's cell).
    - `langtest`: the built-in `fields` samples.
    - `lexcoveragetest`/`filetypeseamtest`: the new type row, and a negative `[detect]` per built-in (a note with `<b>`-like angle text is not angle-field-log).
11. **Driver walk** (hidden, namespace `field`, `scratchpad\field\walk`). Look at each step:
    1. Open the synthesised `vendor.log`. Then Ctrl+Alt+Z, and screenshot at 1400 px and at 700 px (in-field wraps).
    2. Check the `state` JSON: `field_wrap`, `fields:"angle-field-log"`.
    3. Ctrl+L `error`, screenshot, then Down×2, Shift+Down×2, Ctrl+C: the virtual clipboard equals the source bytes.
    4. Alt+Z, which shows word wrap. Ctrl+Alt+Z.
    5. Close and reopen: field-wrapped (remembered).
    6. Open `notes.txt` (prose) and Ctrl+Alt+Z: the label reads "no fields found".

---

## 6. Tasks, in dependency order

Each task is reviewable alone.

- **F1. The row producer, fixed splitter, no UI.**
  - Add `doc.field_wrap` and extend `doc_wraps`.
  - `src/base/fields.odin` gets `Field_Split`, `fields_breaks`, and a hard-coded angle-comma splitter (`fields_angle_split`, to be replaced in F3).
  - `fields.odin` gets the cache, `field_line_split` with the line-start predicate and `FIELD_LINE_CAP`, `field_next_break` and `row_hang_cells`.
  - Edit `wrap_row_end` and `row_indent_cells`.
  - Tests 2 and 3, driven by setting `doc.field_wrap` from the test.
- **F2. `[fields]` in the grammar.**
  - `lang.odin` table, keys, validation, compile; `Lang_Def` fields; `lang_fields_split`; the sample `fields`.
  - The new built-in `angle-field-log.lang`, the `File_Type` row and `LANG_BUILTIN_N`.
  - `[fields]` for syslog, access-log and iis-log.
  - `docs/languages.md`.
  - Test 1 (grammar half) and `langtest`.
- **F3. The source.**
  - `fields_auto_detect`/`fields_auto_split` (base).
  - `Field_Source`, `doc_field_source`, `langs_detect_fields`, the cache key `gen`.
  - F1's fixed splitter is deleted.
  - Tests 1 (auto half) and 5.
- **F4. Colouring.** `doc_row_field_spans` in `doc_draw`'s lex slot, `@level` with bracket trim, Context-row exemption. Test 6.
- **F5. The toggle.**
  - The command, Ctrl+Alt+Z, the View row, `is_wrapped`, refusals, `Toggle_Wrap` radio, `filter_cmd_class`.
  - The mode label (or D6's cell).
  - `Doc_View`, the reload carry, the session column value 2, the Shift+wheel fix, the driver state.
  - Test 4 and the updates in test 10.
- **F6. Per-type memory.** `field_wrap_types` in settings, learn and apply. Test 8.
- **F7. Performance, growth, walk.** Test 7, test 9, the driver walk, HANDOFF entry, version bump.
- **F8 (optional, D7).** The sniffer accepts a `<`-bracketed ISO stamp as a log stamp, with corpus rows: true positive, and an XML-root negative. The sabotage is the old rule (`vendor.txt -> Plain want Log`).

---

## 7. Owner decisions (recommendation first)

| # | Question | Recommendation | Alternatives and cost |
|---|---|---|---|
| D1 | Which fields share the first row for the vendor format | Header through `exe` (stamp, ids, exe: about 60 cells); the level gets its own row with its `[levels]` colour | Header through `time` only; or through `level` (about 200 cells, so it word-wraps anyway and defeats the purpose). Fields cannot be reordered (rows are source bytes), so stamp and level cannot share a row unless everything between them does. |
| D2 | May a definition's `[fields]` apply while the type stays `Log`? | Yes: the split is borrowed, the type, lexer and `rules.txt` stay (§2.3) | Only when the user picks the type: safer, but his `.log` would get only the auto fallback. |
| D3 | `rules.txt` versus field roles | Field roles win on the fields they colour; rules colour the message and uncoloured fields (mirrors lexer > rules) | Rules over everything: needs a 4th merge producer. Or no field roles under `rules.txt`. |
| D4 | Chord | **Ctrl+Alt+Z** | Alt+Shift+Z read in the action (cannot show in the menus); a cycle on Alt+Z (changes a daily chord). |
| D5 | `key=value` colouring in V1 | Only when the type **is** Angle-Field Log (its `[[match]]` rule); a borrowed split keeps `lex_log`'s message | Run the borrowed definition's `[[match]]` over the message: a second lexer on one row, more design. |
| D6 | Status bar | The existing view-name slot: `Field Wrap (Ctrl+Alt+Z)` / `… - no fields found` | A clickable transient cell left of the language cell (`STATUS_CELL_MAX` 10). |
| D7 | A sniffed `.txt` log is never remembered (v0.98.0 rule) | Keep the rule, plus F8 so the vendor `.txt` sniffs as Log; he can also set File Type → Log once | Let a sniffed Log apply and teach: contradicts "a guess never changes the view". |
| D8 | Indent width | 4 cells (`FIELD_INDENT`), +2 inside a field (§8's continuation rule); per-definition `indent` 2..8 | Align field rows under the second field's column: wider and fragile at narrow widths. |

---

## 8. Coordination with in-flight work

- **Filter-context-lines (built first).**
  - It owns `visible_next`'s filter branch (the Gap rule), `filter_row_*`, `doc_selection_rects`'s Gap skip and `doc_draw`'s per-kind style. Field wrap edits none of those.
  - It composes through `wrap_row_end(…, r.line_start)`, which a `Context` row passes like a match.
  - **C1:** context rows get the field layout but no field colour (muted, no lexer). F4's `doc_row_field_spans` is skipped when `it.kind != .Match`.
  - **C2:** the context spec's `filter_ctx_line_start` cache and this spec's field cache are independent (different keys).
  - **C3:** both specs extend `filterseamtest` and `tailfollowtest`. Field wrap's extension is written against the merged context version.
- **`feat/obsidian-parity-4`**: markdown only. No overlap: field wrap is refused in Preview and Split, and `doc_wraps` already includes Split.
- **`feat/block-read` T8** (storage): no code overlap. The one shared file is `session.odin`: the value 2 in the wrap column (§4.5) is a two-line reader change, flagged to whoever holds it. There is no format bump.
- **v0.108.0's menus**: no new rows. `filter_ctx_items`' reserved Show Context slot is untouched. `Filter_Row_Target`/`filter_target_at` need nothing: they resolve through the same row walk.

### Critical files for implementation

- E:\Code\Newtpad\src\program\doc.odin: `wrap_row_end` 785, `row_indent_cells` 771, `doc_wraps` 687, `eff_wrap_at` 711, `visible_next` 2232, the `doc_draw` lex slot 7171-7204, `Document` 2528.
- E:\Code\Newtpad\src\base\lang.odin, plus a new src\base\fields.odin: the `[fields]` table, `lang_fields_split`, the auto fallback.
- E:\Code\Newtpad\src\program\langs.odin, plus a new src\program\langs\angle-field-log.lang and src\program\fields.odin: built-ins, `langs_detect_fields`, `Field_Source`, the cache.
- E:\Code\Newtpad\src\program\commands.odin: `Toggle_Field_Wrap`, the Ctrl+Alt+Z row, `filter_cmd_class` 1649, `Toggle_Wrap` 2299.
- E:\Code\Newtpad\src\program\view.odin, app.odin 348, settings.odin, session.odin 501/719/815, menu.odin 179/622, main.odin 2130/3506: the view value, memory and label.

---

## Owner decisions (Wyatt, 2026-12-10)

- D1: the header row holds the timestamp, the ids and the exe; the level gets its own row.
- D4: the chord is Ctrl+Alt+Z.
- D5: `key=value` colouring in the message only when the file type IS the vendor format; a borrowed split keeps the `Log` type's message colouring.
- D2, D3, D6, D7, D8 stand as recommended.
