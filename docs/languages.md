# Language definitions (`*.lang`)

A language definition tells Newtpad which files a language is for and how to
colour them. It is a small text file in your **languages folder**: run **Open
Languages Folder** from the command palette. That folder is
`%APPDATA%\Newtpad\languages`, or `<NEWTPAD_SESSION_DIR>\languages` when that
variable is set. If the folder has no `.lang` file yet, Newtpad writes a
commented `example.lang` there.

- **Save to apply.** Saving a `.lang` file from Newtpad reloads every
  definition, and every open tab of that type recolours at once. An edit made
  in another editor is picked up the same way, provided the file is open in a
  Newtpad tab (the file watcher reloads it).
- **Mistakes never break colouring.** If a file has an error, Newtpad shows
  `[name.lang:LINE: message -- not applied; its last good version stays in use]`
  and leaves that language exactly as it was. Nothing in the file is applied
  until the whole file is valid.
- **Colours are theme roles, never RGB.** The theme decides what `Syn_Keyword`
  or `Warning` looks like, so one definition works in every theme.
- **Up to 32 files** are loaded, in name order. A further file is skipped, and
  a notice says so.

Newtpad's own built-in languages are written in the same format; their
sources are in `src/program/langs/`. A user file whose `id` matches a built-in
id (for example `id = "python"`) **replaces** that built-in. A user file that
lists an extension a built-in uses (for example `.log`) **claims** it: user
definitions are asked first.

## The file format

The format is a strict subset of TOML, so the file itself colours as TOML. A
file may hold only these things:

- `key = value` lines
- `[table]` and `[[array-table]]` headers
- `#` comments

A value is one of five things:

- a `"double-quoted"` string, which takes `\"`, `\\`, `\t` and `\n` escapes;
- a `'single-quoted'` string, which is literal: write patterns this way;
- an integer;
- `true` or `false`;
- an array of strings on one or more lines, for example `[".py", ".pyw"]`.

The format has no inline tables, no dotted keys, no multi-line strings and no
includes. A file may be at most 64 KB.

An **unknown key or table** produces a warning in the log, and the definition
still loads. This lets an older Newtpad read a file written for a newer one.

### Top level

| Key | Required | Meaning |
|---|---|---|
| `format` | yes, **first** | Always `1`. A higher number is refused with "made for a newer Newtpad". |
| `id` | yes | 1–32 characters: `a-z`, `0-9` and `-`. Remembered per file as `lang:<id>`. Matching a built-in id replaces that built-in. |
| `name` | yes | 1–40 bytes. Shown in the status bar and in **Set File Type**. |

### `[files]`: which files are this language

| Key | Meaning |
|---|---|
| `extensions` | Up to 16 extensions, each starting with a dot, for example `[".py", ".pyw"]`. Matched case-insensitively. |
| `filenames` | Up to 16 whole file names, for example `["Dockerfile", "Containerfile"]`. These are checked before extensions. |
| `fence` | Up to 8 Markdown fence tags, so a ```` ```py ```` block is coloured by this definition. |

### `[detect]`: recognising content

Detection is used for a file whose name no type claims, and for a `.log`
file. Newtpad reads the start of the file and offers it to each definition in
turn, user definitions first. The first definition that matches any of the
following keys wins.

| Key | Meaning |
|---|---|
| `shebang` | Interpreter names, for example `["python", "python3"]`. Matches `#!/usr/bin/python3`, and also `#!/usr/bin/env python3` (including `env -S`). Only the interpreter counts: `#!/bin/sh` followed by `exec python3` is not Python. |
| `first_line` | A pattern that the first non-blank line must match. |
| `sample_line` | A pattern. The file matches if at least `min_matches` of its first 8 non-blank lines match it. |
| `min_matches` | 1–8, and requires `sample_line`. Defaults to 1. |
| `confirm_line` | A second signal. When it is set, a `first_line` or `sample_line` hit counts only if some **other** line among the first 32 non-blank lines also matches it. The built-in Diff uses it so that a note beginning `--- ` is not a diff: a diff also has a `+++ ` line or an `@@` hunk header. Requires `first_line` or `sample_line`. |

Two rules keep detection cheap and unsurprising:

- **One budget for all definitions.** Every definition asked about one file
  shares 65,536 pattern steps. A file is never looked at more slowly because
  more definitions are installed; the worst case measured, 32 pathological
  definitions ahead of every built-in over a 64 KB head, is 0.08 ms. Once
  the budget is spent, the definitions still waiting answer no.
- **A log stays a log.** A `.log` file, or a `.txt` file whose content is a
  log, is re-typed only by a definition **you** wrote. The built-in IIS Log,
  Access Log and Syslog are chosen from Set File Type: beside the built-in
  Log type they lack its level and number colours, and their colours
  outrank `rules.txt`. Detection never runs again on an append once a file's
  type is decided.

### `[syntax]`: the basic scanner

| Key | Default | Meaning |
|---|---|---|
| `line_comment` | none | Up to 4 markers, each 1–8 bytes, for example `["#", "//"]`. Everything from the marker to the end of the line is `Syn_Comment`. The FIRST marker is also what Edit > Toggle Line Comment (Ctrl+/) inserts and removes for this type; with no marker, the command says the type has no line comment. |
| `line_comment_at_start` | `false` | When `true`, a marker counts only as the first non-blank thing on its line. Use it for INI-style `;` comments. |
| `numbers` | `true` | Colours numbers as `Syn_Number`, using the same number scanner as the built-in lexers. |
| `number_separator` | `""` | One digit-group character, for example `"_"`. |
| `word_chars` | none | Extra characters that continue a word, besides letters, digits and `_`. For example, `"-"` lets `background-color` be a single keyword. |
| `operators` | none | Characters coloured `Syn_Punct`, for example `"+-*/=<>!"`. |
| `punctuation` | none | Characters coloured `Syn_Punct`, for example `"()[]{},;"`. |

### `[[keywords]]`: word lists (up to 16 groups)

| Key | Meaning |
|---|---|
| `role` | Required. The role every word in this group gets. |
| `words` | Required. In total, up to 2048 words, each at most 48 bytes. |
| `case` | `"sensitive"` (the default) or `"insensitive"`. |

A word is coloured only when it stands alone. A keyword `in` does not colour
the `in` inside `print`. When two groups list the same word, the first group
wins.

### `[[region]]`: strings, comments and other spans (up to 16)

| Key | Meaning |
|---|---|
| `role` | Required. |
| `begin` | Required. 1–8 bytes, matched literally. |
| `end` | 1–8 bytes. Leave it out to mean "to the end of the line". |
| `escape` | One character that hides the next byte from `end`, for example `'\'`. |
| `prefix` | Up to 16 characters that may come before `begin` (at most 2 of them) and are coloured with it. For example, `prefix = "rbfRBF"` covers Python's `rb"..."`. |
| `multiline` | `true` lets the region continue onto the next lines. At most 15 regions per file may set this. Requires an `end`. |
| `nest` | `true` lets `begin` open a deeper level inside the region, as in Lua `--[[ ]]` or Swift `/* /* */ */`. Requires `multiline` and an `end` different from `begin`. Depth is tracked up to 16. |

Where two regions could start at the same position, the longer `begin` wins,
so `"""` beats `"`. Inside a region, Newtpad looks only at that region's
escape, its end and (with `nest`) its begin. Nothing else can start inside a
string or a comment.

### `[[match]]`: patterns (up to 32)

| Key | Meaning |
|---|---|
| `pattern` | Required. See [Patterns](#patterns). |
| `role` | Colours the whole match. |
| `roles` | Colours by group: `roles[0]` is the whole match and `roles[1]` is group 1. `""` leaves that part uncoloured, and `"@level"` looks the matched word up in `[levels]`. A definition gives exactly one of `role` or `roles`. |
| `case` | `"sensitive"` (default) or `"insensitive"` (ASCII only). |
| `to_eol` | `true` colours everything from the match to the end of the line with `roles[0]`. |

Rules are tried in file order at every position, and the first one that
matches wins. A match:

- **never hides structure.** Newtpad first finds where every string, comment
  and other region starts and ends on the line, and only then runs the rules
  in the plain text between them. A match is cut short where the next region
  begins, so a rule can never stop a string or comment from opening, never
  colours inside one, and never changes how the next line is coloured.
- **comes before numbers and keywords.** A rule that matches `v1.2.3` takes it
  before the number scanner can.
- **never starts at whitespace.** The scanner steps over spaces and tabs
  between tokens, so write `'\[\w+\]'`, not `'\s*\[\w+\]'`.

### `[levels]`: words for `@level`

Each entry is `WORD = "Role"`, with up to 64 entries. Matching is
**case-insensitive** (ASCII): `ERROR = "Danger"` also colours `error` and
`Error`. A word that is not listed stays uncoloured.

### `[[sample]]`: a self-test (up to 16)

| Key | Meaning |
|---|---|
| `line` | A line of the language. |
| `expect` | Entries of the form `"text=Role"`. Each one says that the first occurrence of `text` in `line` is coloured with `Role` throughout. |
| `fields` | Only with `[fields]`: the text of each field in order, `""` for one that is absent. Checked by splitting `line` with `[fields]`. |

Samples are checked every time the file loads. A mismatch is a **warning**
that names the sample's line, and the definition still loads. Every built-in
ships with samples, and Newtpad's tests run them.

### `[fields]`: where field wrap breaks a line

**Field wrap** (View > Field Wrap, Alt+Shift+Z) breaks a long log line into
rows at its fields: the first few fields stay on the first row, each later
field starts its own indented row, and the message comes last. `[fields]` says
where the fields are. It changes nothing else: the type, the detection and the
colouring with field wrap off are exactly as if it were not there.

| Key | Type | Meaning |
|---|---|---|
| `pattern` | string | Must start with `^`. Each `(group)` is one field, numbered by its `(`. The **end of the whole match** is where the message begins, so end the pattern with the separator before the message (`,\s*`). Never capture the message: `(.*)` costs a step per byte. Groups may not nest. |
| `names` | array | One name per group, in order: `a-z`, `0-9`, `_`, `-`, at most 16 characters, each different. |
| `roles` | array | Optional. One per group: a text role, `""` (uncoloured, so the file's own colouring shows), or `"@level"` (look the field up in `[levels]`, ignoring one pair of `<>`, `[]`, `()` or quotes around it). Drawn only under field wrap. |
| `header` | string | The name of the last field on the first row. Default: the first field. |
| `indent` | number | The indent of a field row, 2 to 8 cells. Default 4. A field too long for the window wraps inside itself 2 cells further in. |

A line the pattern does not match, or that it gives up on (the same per-line
budget as colouring), is not split at all, never split partway: it wraps like
any other line. Known limit: a pattern like `<[^>]*>` stops early on a field
that itself holds `>` (a C++ name such as `Foo<int>::Bar`), so that line does
not split; write a looser pattern if your logs have them.

A `.log` file stays the Log type under field wrap. If one of your definitions
(or a built-in log format) has `[fields]` and its `[detect]` matches the file,
field wrap borrows its fields without changing the type, so the Log colouring
and your `rules.txt` stay. With no definition, Newtpad looks for bracketed,
tab-separated or ` | `-separated fields on its own, and when it is not sure it
does not guess: the status bar says "no fields found" and the lines word-wrap.

```toml
format = 1
id = "bracket-log"
name = "Bracket Log"

[detect]
sample_line = '^\[\d{4}-\d\d-\d\d [^\]]*\] \[\a+\]'
min_matches = 3

[levels]
error = "Danger"
warn = "Warning"

[fields]
pattern = '^(\[[^\]]*\]) (\[\a+\]) (\[[^\]]*\])\s*'
names = ["time", "level", "module"]
roles = ["Text_Muted", "@level", "Syn_Keyword"]
header = "level"

[[sample]]
line = '[2026-12-02 10:20:02] [error] [net] connection reset by peer'
fields = ["[2026-12-02 10:20:02]", "[error]", "[net]"]
```

## Patterns

Patterns are not regular expressions. They are a small language in which
**nothing ever backtracks**, which is what keeps colouring fast on every
frame:

- **Every quantifier is possessive.** `\w+` takes every word character it can
  and never gives one back. As a result, `\w+x` can never match, because the
  `\w+` already ate the `x`. Say what *stops* a run instead, as in `[^x]+x`.
- **`|` is ordered choice.** The first alternative that matches is kept, so
  put longer alternatives first. `\d+(m|ms)\b` fails on `30ms`: `m` matches
  and is committed, then `\b` fails, and `ms` is never tried. Write
  `(ms|m)`. (An alternative that fails by itself, as `s` does at the `m` of
  `30ms`, still lets the next one be tried.)

| Syntax | Meaning |
|---|---|
| `abc` | Literal bytes. `\` before any ASCII punctuation makes it literal (`\.`, `\[`, `\(`), and `\t` is a tab. |
| `.` | Any one character (a whole UTF-8 sequence). |
| `\d` `\w` `\s` `\h` | Digit; word character (`[A-Za-z0-9_]` and every byte of a non-ASCII character, so `é` is one; `word_chars` does **not** change it); whitespace (space, tab, `\r`, vertical tab, form feed); hex digit. |
| `\D` `\W` `\S` `\H` | The opposite of each, consuming one whole character. |
| `\a` `\u` `\l` | ASCII letter; upper-case letter; lower-case letter. |
| `[abc]` `[a-z]` `[^"]` | A set, which may contain `\d \w \s \h \a \u \l`. |
| `(...)` | A group, numbered by the position of its `(`, up to 9 groups nested at most 4 deep. A group that does not take part in a match is empty, and its number is never reused. |
| `a\|b` | Ordered choice. |
| `?` `*` `+` `{n}` `{n,}` `{n,m}` | Repeats, all possessive, with `n` and `m` at most 255. |
| `^` | Only at the very start of a pattern: the match must begin at column 0. |
| `\b` | A word boundary, judged by the definition's own word characters (letters, digits, `_` and its `word_chars`), so with `word_chars = "-"` there is no boundary inside `max-width`. It cannot be repeated. |

A pattern may be at most 200 bytes and 128 parts.

## Roles

A definition can use only text (foreground) roles:

`Syn_Keyword` `Syn_String` `Syn_Number` `Syn_Comment` `Syn_Type` `Syn_Punct`
`Syn_Json_Key` `Syn_Xml_Tag` `Syn_Xml_Attr` `Text_Primary` `Text_Secondary`
`Text_Muted` `Text_Dim` `Text_Bright` `Accent` `Link` `Warning` `Danger`
`Success` `Md_Heading` `Md_Code` `Md_Italic` `Md_Quote` `Bookmark`

Role names are case-insensitive. Background roles (`Bg_*`, selection, and
so on) are refused with a message of their own, because a token coloured with
a fill would be invisible. A `#rrggbb` colour is refused for the same reason:
roles keep a definition working in every theme.

## Limits

These limits are deliberate, and each one names what it costs.

- **A per-row budget.** Everything a definition does on one line shares 2048
  steps: each `[[match]]` attempt costs its pattern steps, each keyword lookup
  4 and each number 2. Real definitions spend a few hundred on a typical
  line. A pathological definition on a very long line runs out, and then the
  **whole rest of that line** is drawn uncoloured (never coloured by a guess),
  while strings and comments are still tracked so the next line starts right.
  Newtpad says once which rule ran out (`name.lang:LINE`). The worst case
  measured, a 60-row frame of 8 KB lines built to defeat the engine, is
  0.93 ms.
- **Regions are found without patterns.** `begin` and `end` are literal
  strings. A construct whose end depends on its start, such as a Ruby heredoc
  or a C# raw string with an arbitrary number of quotes, cannot be expressed.
- **One line of context.** Only "inside which multiline region, how deep" is
  carried from one line to the next.
- **Large files and toggles.** A file under 16 MB is coloured from the top
  by a background index. The index is built when the file is first shown,
  and rebuilt in the background 0.3 s after you stop typing (never while you
  type). Until it is ready, and always in a file of 16 MB or more, the view
  finds out whether it starts inside a string or comment by looking back up
  to 64 KB for a closing delimiter it can trust. If there is none within
  reach (and the top of the file is not either), it assumes ordinary code,
  which is right almost everywhere. The built-in lexers check `*/` for C,
  C++, C#, Java, JavaScript, TypeScript, Go, Rust, Odin, CSS and SQL; `-->`
  for XML and HTML; `#>` for PowerShell; a code fence for Markdown; and a line
  start for YAML.

  Two kinds of region can never be trusted that way:
  - a region whose `begin` equals its `end`, such as Python's `"""`;
  - a region with `nest`.

  The same goes for a definition whose multiline regions end differently.
  For such a language, "ordinary code" is a coin flip: inside a long
  docstring it would colour the prose as code. So while an index is being
  built (just after opening, or for the 0.3 s after an edit plus the build
  itself), rows more than 64 KB below such a region's start are drawn
  **without syntax colour** (links and colour rules still show), and repaint
  as soon as the index lands. In a file of 16 MB or more no index is ever
  built, so there the view assumes ordinary code like the built-ins do, and
  a docstring longer than 64 KB can show inverted colours until you scroll
  to its start.
- **No embedded languages.** A definition colours one language. Vue, Svelte
  and Handlebars templates colour their own syntax, but not the HTML, script
  or style inside.

## Error messages

An error rejects the whole file. The error names the file and the line, and
the last good version stays in use.

| Message | Fix |
|---|---|
| `the first setting must be format = 1` | Put `format = 1` before everything else. |
| `made for a newer Newtpad (format N; this one reads format 1)` | Update Newtpad, or rewrite the file for format 1. |
| `id may only hold lower-case letters, digits and '-'` | For example `id = "my-log"`. |
| `X is set twice` | Remove one of the two lines. |
| `quoted keys are not supported` / `dotted keys are not supported` | Write `key = value` with a bare key. |
| `unknown value (strings are quoted, booleans are true or false)` | Quote the string: `"Danger"`, not `Danger`. |
| `unterminated array (missing ']')` | The error names the line where the array opened. |
| `extensions start with a dot, e.g. ".py"` | |
| `unknown role "X"` | Use a role name from [Roles](#roles). |
| `X is a background role -- a definition can only use text colours` | Pick a text role. |
| `[[keywords]] needs a role` / `needs words = [...]` | |
| `[[region]] needs a role` / `needs begin` | |
| `a multiline region needs an end` | |
| `nest = true needs multiline = true` / `needs an end different from begin` | |
| `more than 15 multiline regions` | |
| `[[match]] needs a pattern` / `needs exactly one of role or roles` | |
| `pattern: ...` | The pattern error itself, for example `unbalanced ')'`, `^ only at the start of a pattern`, `more than 9 groups`, `(more than 128 parts)`. |
| `roles lists N entries but the pattern has only M group(s)` | `roles[0]` is the whole match, so a pattern with 2 groups takes at most 3 roles. |
| `to_eol colours the rest of the line with roles[0] -- give the whole match a role` | |
| `min_matches needs sample_line` | |
| `expect entries are "text=Role"` | |
| `id "X" is already used by another file` | Two user files share an id. The later file, in name order, is not loaded. |

The following are **warnings**. The definition still loads, and the warning
goes to the log; a notice reports the count.

- `unknown key X -- ignored`
- `unknown table [X] -- ignored`
- a `[[sample]]` that comes out differently from its `expect`

## Example 1: a log format

This example colours an invented application log:

```
2026-12-09T14:03:21.004Z [dock-7] INBOUND  crate=CR-1182 weight=412kg
2026-12-09T14:03:22.481Z [dock-2] DELAYED  crate=CR-1190 reason="crane offline"
```

```toml
format = 1
id = "shiplog"
name = "Ship Log"

[files]
extensions = [".shiplog"]

[detect]
sample_line = '^\d{4}-\d\d-\d\dT[\d:.]+Z \['
min_matches = 3

[syntax]
numbers = false

# Timestamp muted, source in accent, the event word by its level.
[[match]]
pattern = '^(\d{4}-\d\d-\d\dT[\d:.]+Z)\s+\[([\w-]+)\]\s+(\w+)'
roles = ["", "Text_Muted", "Accent", "@level"]

[levels]
INBOUND = "Success"
OUTBOUND = "Syn_Keyword"
DELAYED = "Warning"
LOST = "Danger"

# key=value pairs
[[match]]
pattern = '(\w+)=([\w.-]+)'
roles = ["", "Syn_Json_Key", "Syn_Number"]

[[region]]
role = "Syn_String"
begin = '"'
end = '"'

[[sample]]
line = '2026-12-09T14:03:22.481Z [dock-2] DELAYED  crate=CR-1190'
expect = ["dock-2=Accent", "DELAYED=Warning", "crate=Syn_Json_Key", "CR-1190=Syn_Number"]
```

The `.shiplog` extension claims files by name. The `[detect]` block also
catches the same log saved as `.log` or with no extension.

## Example 2: a keyword language

This example is a small scripting language with `--` comments, nesting block
comments, two string forms and case-insensitive keywords:

```toml
format = 1
id = "tinyscript"
name = "TinyScript"

[files]
extensions = [".tiny"]
fence = ["tiny", "tinyscript"]

[detect]
shebang = ["tiny"]

[syntax]
line_comment = ["--"]
number_separator = "_"
operators = "+-*/=<>!&|"
punctuation = "()[]{},;:."

[[keywords]]
role = "Syn_Keyword"
case = "insensitive"
words = ["if", "then", "else", "end", "while", "do", "fn", "return", "let", "and", "or", "not"]

[[keywords]]
role = "Syn_Type"
words = ["int", "str", "bool", "list"]

[[keywords]]
role = "Syn_Number"
words = ["true", "false", "nil"]

# {- block comments {- nest -} -}
[[region]]
role = "Syn_Comment"
begin = '{-'
end = '-}'
multiline = true
nest = true

[[region]]
role = "Syn_String"
begin = '"'
end = '"'
escape = '\'

[[region]]
role = "Syn_String"
begin = "'"
end = "'"

# A call: the name before "(".
[[match]]
pattern = '(\a\w*)\('
roles = ["", "Syn_Xml_Attr"]

[[sample]]
line = 'let n = count("a b") -- words'
expect = ["let=Syn_Keyword", "count=Syn_Xml_Attr", "\"a b\"=Syn_String", "-- words=Syn_Comment"]
```

`--` is the line comment, so it does not need a region. The call rule leaves
group 0 empty (`""`), so the `(` stays punctuation. Note the order inside the
call pattern: `\a\w*` stops by itself at `(`, because `(` is not a word
character. A possessive `.+\(` would eat the `(` and never match.
