# Marketable features

The sales-facing list. The other three are engineering lists:

| File | Holds |
|---|---|
| **marketing/marketable-features.md** (this file) | **what we can truthfully sell, and what we cannot** |
| [../features.md](../features.md) | what is built and working today, in engineering terms |
| [../requested-features.md](../requested-features.md) | what is owed, asked for, or still unbuilt |
| [../reported-bugs.md](../reported-bugs.md) | open defects from daily use |

**The rule of this file: every claim carries its evidence and its limit in the same entry.**
A claim with no `src/` or measurement behind it does not go in. A claim whose limit would embarrass us
in a review thread goes in *with* the limit written down, so whoever writes the copy knows where the
edge is before a customer finds it.

This is deliberate, not cautious. The product's story is that it does exactly what it says, and the
fastest way to lose that story is a landing page that oversells by 10% and gets caught. File Pilot's
credibility comes from claims that survive being tested.

Started 2026-08-04 at v0.66.0. **Re-verified 2026-12-19 at v0.142.1** (main `6d4ff45`): every claim,
proof and limit was checked against `../features.md` (verified at v0.142.0) and against `src/` where
the claim is a number or a limit. Measurements marked "2026-12-19" were taken that day with the named
headless mode on the debug build (`build.bat`), on an i9-13900K with CPU load at 1 to 5%. Debug builds
are slower than the shipped build, so a debug number is an upper bound, not the shipped figure. Any
number this file used to carry that was not re-measured is in [Numbers still owed](#numbers-still-owed).

---

## The five headline claims

Ranked by how much work each does in a purchase decision.

### 1. It opens multi-gigabyte files instantly, and keeps working in them

**Claim:** open a multi-gigabyte log and it is on screen at once: scroll to the end, search it, filter
it. No progress bar, no "file too large", no waiting.

**Proof:** a UTF-8 file of 16 MB or more (`FILE_SOURCE_THRESHOLD`, `src/platform/file.odin:32`) on a
local fixed NTFS or ReFS volume is read through the file source: 64 KB blocks on demand, at most 128
cached blocks (8 MB) per file (`src/platform/file_source.odin:134-135`), and nothing read that the
screen does not need (`../features.md` "Opening files"). The viewport walks lines on demand, so a scroll
position never costs a scan from the start. Line counting, search and syntax highlighting are
viewport-scoped with background workers behind them.

Measured 2026-12-19 with `bigfileperf` on a 2,049 MB, 26.2 million-line log (debug build, warm file
cache, 1280x720):

| What | Result |
|---|---|
| Open call | 12.7 ms |
| Open to first frame on screen | 17.3 ms |
| Private memory added by the open | 10.8 MB (83.6 MB before, 94.4 MB after) |
| Line count of all 26.2 million lines, on a worker | 1.63 s |
| Scroll (wheel, page, jump to end, drag), p99 per frame | 0.98 to 1.04 ms |
| Handle held while idle | none |

**Limit (state it):** block reads apply only to UTF-8 files on local fixed NTFS/ReFS volumes. A file
on a network share or a USB stick, and a file in another encoding, is copied whole into memory, which
costs time and RAM in proportion to its size. Do not claim "4 GB" in copy until a 4 GB file has been
measured (see Numbers still owed); 2 GB is the measured size. Whole-file search on the 2 GB file took
about 21 s in the debug build, so do not claim fast whole-file search until the shipped build is
measured.

**Why it sells:** this is the wedge. It is the one thing Notepad, Notepad++ and VS Code all visibly
fail at, and the failure is dramatic and reproducible on a machine the buyer already owns.

### 2. It never locks your file

**Claim:** Newtpad open on a log does not stop your build, your service, or another program from
writing, moving or deleting it.

**Proof:** no handle is kept while Newtpad is idle. A large document opens the file
share-read/write/delete only to read, and closes it 250 ms after the last read
(`FILE_SOURCE_IDLE_MS`, `src/platform/file_source.odin:140`). Background work (index, search) holds it
in slices of at most 50 ms (`FILE_SOURCE_SLICE_MS`, `:144`). Once you edit a large document, its
original is copied to a private spool, so your edits never depend on bytes another program can change.
External changes are found by polling time and size once a second (`WATCH_INTERVAL_MS`,
`src/program/watch.odin:25`), never by a held handle. `srcidletest` (a second process renames a new
file over one an idle tab has open) and `extmutatetest` (14 outside operations against clean and
edited large tabs) both passed on 2026-12-19.

**Limit:** during one of those background slices (at most 50 ms), another program that renames a new
file over the open one can be refused with a sharing error and has to retry. `srcidletest` checks that
a rename-over with a 1-second retry budget succeeds even while the hash pass runs.

**Why it sells:** every sysadmin has been burned by an editor holding a lock. It is a small claim that
signals the whole product's character.

### 3. A live log tails itself, without losing your place

**Claim:** point it at a log a service is writing and new lines appear as they land. Your caret,
selection, search results and bookmarks all keep their meaning.

**Proof:** a background worker checks each open file once a second (`src/program/watch.odin:25`). A
file that only grew is taken in as an append, not a reload, after Newtpad proves it is an append: the
same file ID and the same bytes before the old end (all of them up to 16 MB, samples and stride hashes
above). The view follows the tail when its last row is on screen, and the footer says `Following`
(`../features.md` "External changes").

**Limit:** UTF-8, BOM-less buffers only. A tab with unsaved edits is never reloaded: it says the file
changed and leaves the choice to you. At most 64 open files are watched (`WATCH_MAX`,
`src/program/watch.odin:44`).

### 4. Filter-as-you-type

**Claim:** `Ctrl+L` collapses a million-line log to just the lines matching what you are typing, with
their real line numbers, updating on every keystroke. Click a line to jump to it in the whole file.
`Alt+X` adds context lines around each match.

**Proof:** `../features.md` "Finding things". Searching runs on a worker, so the filter fills in as
results arrive rather than blanking the screen. A buffer up to 256 KB is scanned inline
(`SEARCH_SYNC_MAX`, `src/program/find.odin:36`); a larger one gets a bounded 64 KB first-paint pass
(`SEARCH_FIRST_PAINT`, `find.odin:113`) plus a worker for the rest, so a keystroke never waits on file
size. Measured 2026-12-19 with `findtest` (debug build, 8 MB buffer): 0.66 ms for an ordinary literal,
0.89 ms for an ordinary regex, 15.34 ms worst case (a hard-backtracking regex on a buffer with no
newlines), against a 16.7 ms frame.

**Limit:** at most 100,000 matches are tracked at once (`MAX_MATCHES`, `find.odin:24`), and Replace
All says so rather than silently replacing a prefix. A regex cannot span lines. A line longer than one
search block can still be split.

**Why it sells:** this is the feature people do not know they want until they see it, and it is a
direct consequence of the speed work: exactly the "speed unlocks features" argument in the product
principles. It demos in four seconds.

### 5. One 2.7 MB exe, no runtime, no telemetry

**Claim:** the whole product is a single file. It runs portable from any folder, or installs itself
per user with one click. No runtime, no account, no telemetry.

**Proof:** the published v0.142.1 `newtpad.exe` is **2,857,984 bytes (2.73 MB)** (GitHub release
asset, checked with `gh release view v0.142.1` on 2026-12-19; a local `build.bat release` of the same
commit gave 2,863,104 bytes). Its only runtime dependencies are DLLs Windows already ships. Every
network request the product can make is listed in [Trust and diagnostics](#trust-and-diagnostics);
none of them carries your text.

**Limit:** the exe is **not yet code-signed**, so SmartScreen will warn on first run (see "Cannot
claim yet" below). It is not "no network": by default it asks GitHub once a day, at start, whether a
newer version exists (one setting turns that off).

**Why it sells:** it is the proof of the other four claims rather than a claim of its own. "2.7 MB" is
how you make "fast" believable in one number.

---

## By area

### Opening and saving

| Claim | Evidence | Limit to state |
|---|---|---|
| Opens any text-ish file; 34 extensions registered for Open with by the installer | `text_exts.txt` (34 entries), `src/program/install.odin:99` | Any other extension opens by hand |
| Encoding detected: UTF-8, UTF-16 LE/BE by BOM, BOM-less UTF-16 by NUL parity, Windows-1252 fallback | `../features.md` "Opening files" | Re-decoding as anything but UTF-8 reads the whole file, so it refuses above 64 MB (`REOPEN_TRANSCODE_MAX_BYTES`, `src/program/commands.odin:1083`). A BOM-less UTF-16 file gains a BOM on save |
| Line endings detected and **preserved**: LF, CRLF, or `Mixed` | same | None |
| **Writes are atomic**: temp file, then rename, streamed in 1 MB chunks | `../features.md` "Saving" | None |
| **Save asks before it writes over a file another program changed** (Save as… / Save over it / Cancel, with Save as… focused) | `src/program/commands.odin:974-1000`, the question at `src/program/question.odin:319`; `savechangedtest` passed 2026-12-19 | Same bytes under a new timestamp (a sync tool, a `touch`) do not ask below 16 MB, where the bytes are hashed (`commands.odin:934`); above 16 MB any change of time or size asks. A deleted file is written back without a question. On a network share Windows can report another machine's change some seconds late |
| **A save that would lose characters asks first**: counts the losses, offers Save as UTF-8 / Save as Windows-1252 / Cancel | `../features.md` "Saving" | None |
| A failed save always says so, with *Save as…* and *Try again* | same | None |
| Hands a path to the already-running window rather than starting a second process | `../features.md` "Opening files" | None |

The three save claims together are worth more in copy than they look: they are the difference between
"a text editor" and "a tool that will not eat your file". Notepad itself gets the lossy-save case
wrong, and the changed-on-disk question is the one every editor that silently overwrote a teammate's
change should have asked.

### Tabs and the session

- **Hot exit and session restore.** Closing the window never prompts. Open tabs come back on the next
  launch with caret, scroll, wrap, encoding, view and bookmarks, and **unsaved tabs come back with
  their unsaved text**, from per-tab backups. The session is also saved about two seconds after input
  settles, so a crash or power cut loses little (`../features.md` "Tabs and the session").
- *Limits:* at most 64 tabs are restored (`MAX_SESSION_TABS`, `src/program/session.odin:41`). A dirty
  buffer over 128 MB is **not** backed up (`BACKUP_MAX`, `session.odin:59`), and the status bar says
  so.
- **Reopen closed tab** (`Ctrl+Shift+T`, last 20) and **Open recent** (last 30).
- **Drag a tab out** to give it a window of its own.

### Finding things

- **Incremental find** with every match highlighted as you type and the nearest one selected.
- **Match ticks on the scrollbar**, drawn *under* the thumb so the marks you can see are the matches
  that are off screen. A small, well-considered touch.
- Match case, whole word, and **regular expressions** with `$1` / `${12}` / `$&` / `$$` in the
  replacement.
- **Find in all tabs** (`Alt+A`): the count reads `3 of 41 in 4 tabs`, and Replace All asks once and
  makes one undo step per tab.
- **Replace All reports its count** and says so rather than silently replacing a prefix when it hits
  the 100,000-match ceiling.

### Views: the "it is not just a text box" argument

| View | Claim | Limit to state |
|---|---|---|
| **Markdown Write / Split / Read** (`Ctrl+M`) | Read is built to match Obsidian's reading view: headings, tables, task lists (the checkbox toggles the source), callouts, nested lists, footnote references, front matter as a properties panel, autolinks, wikilinks, local images, fenced code colored by language tag. Split has a draggable divider and double-click-to-sync-scroll. Copying from Read gives the rendered text, and a table pastes into a spreadsheet's columns. | Math and Mermaid show as labeled source, not rendered. Read is select-and-copy only. The remaining differences from Obsidian are listed one per row in `tools/obsidian-ref/known-diffs.json`. Split syncs per block |
| **HTML reader** (`Ctrl+M` on `.html .htm .xhtml`) | The same Write / Split / Read views for a web page: headings, paragraphs, lists, code, tables, links and local images. **A reader, not a browser: no browser engine, no WebView2, no scripts, no CSS, no forms.** A page that keeps its text inside scripts says so. | The whole page shows, navigation and footer included. Find does not search Read. Images from the internet do not load unless you allow them (see Trust) |
| **CSV/TSV as a real grid** (`Ctrl+T`) | Sticky header, auto-detected delimiter, **editable cells**, **click-to-sort up to two columns as a view that never rewrites the file**, **Excel-style filter by column value with type-to-search**, numeric/date right-align, malformed rows marked, not hidden. Only visible rows are parsed, so a multi-GB CSV scrolls like any other file. | A quoted field spanning a newline is not one row (an edit in its continuation line is refused, with a message). Sorting is not kept across sessions. Sort and filter refuse past 100,000 data rows, and say why (`TABLE_SORT_MAX`, `src/program/table.odin:1108`) |
| **Word wrap** (`Alt+Z`) | Wrapped lines keep their indent plus two columns (`WRAP_INDENT_EXTRA`, `src/program/doc.odin:760`), so a wrapped stack trace still reads as one block. **Field wrap** (`Alt+Shift+Z`) breaks structured log lines at their fields, one per row. | The hanging indent is capped at a quarter of the text width (`WRAP_INDENT_MAX_FRAC`, `doc.odin:770`). Wrap follows the window width; there is no column cap |
| **Zoom** | 14 steps, 50 to 400% (`ZOOM_STEPS`, `src/program/settings.odin:34`), and it scales the **document only**: chrome keeps its size, so zooming in never makes the menus unreadable. | None |

The sort-is-a-view property is the strongest single sentence available about the grid: *"sorting a
4 GB CSV rewrites nothing: it is a permutation over row offsets, and editing a cell while sorted
still writes to that cell's own line."* (The sort itself refuses past 100,000 rows; the sentence is
about the file, not the sort's reach. Do not imply a 4 GB CSV sorts.)

### Syntax highlighting

Viewport-scoped: only visible rows are lexed, with state resynced from an anchor (and a lex-state
index) rather than from the top of the file, so it is instant at any file size.

**Counted 2026-12-19, and mind the different numbers; do not conflate them in copy:**

- **48 built-in file types** (`File_Type`, `src/program/filetype.odin:33`, `Plain` through
  `Handlebars`; the 32 `User_NN` slots after them are for your own definitions).
- **30 of them use hand-written lexers**, from **9 lexer files** in `src/base/` (`lex_c`, `lex_config`,
  `lex_delimited`, `lex_json`, `lex_log`, `lex_markdown`, `lex_shell`, `lex_xml`, `lex_yaml`), including
  **11 C-family keyword vocabularies** (C, C++, C#, Java, JavaScript, TypeScript, Go, Rust, Odin, CSS,
  SQL: `src/base/lex_c.odin:1287-2264`) and **3 shell dialects** (bash, Windows batch, PowerShell:
  `src/base/lex_shell.odin:673-732`).
- **18 use built-in language definitions** (`.lang` files in `src/program/langs/`, run by one generic
  engine, `src/base/lex_lang.odin`): Python, Dockerfile, Makefile, Registry, JSON with Comments, Diff,
  four log formats, Lua, Ruby, PHP, Kotlin, Swift, Vue, Svelte, Handlebars. **You can write your own**,
  and saving one recolors every open tab (`docs/languages.md`).
- **34 extensions are registered with Explorer** so they open in Newtpad on a double-click
  (`text_exts.txt`). Any other extension still opens by hand.

"Hand-written lexers, no plugins, no language servers, and a plain-text format for adding your own
language" is the honest and the better line; the type count is the supporting number, not the
headline.

**Python is highlighted now** (`src/program/langs/python.lang`), through a language definition, not a
hand-written lexer. Its stated limits (`python.lang:3-4`): f-string `{expressions}` are colored as
string, and a decorator's arguments are not colored. Say "highlighting", not "Python support"; there is
no language server and never will be.

**Color rules** (`rules.txt`) are a differentiated feature: `pattern = Role_Name` per line, naming a
*theme role* rather than an RGB value, so the same file reads correctly in every theme and re-colors
instantly on a theme switch. Saving the file applies it on the next frame. *Limit:* literal substrings
only, case-sensitive, up to 64 rules.

### Links and paths: the underrated one

Build logs, stack traces and linter output are full of paths, and **Ctrl+click follows them**:
absolute, rooted, `./`, and paths relative to the document's folder, with a **`:123` or `:123:45`
suffix understood** so it jumps to the line and column. A text-ish target opens as a tab; anything
else is *revealed* in Explorer, **never executed**. Works in the document, in table cells, and in Read.

**A local link that would not resolve is not decorated, so an underline on a local path is a
promise.** That sentence is good copy and it is also what the code does.

**Network links ask first** (trusted servers). A link to `\\server\share\...`, `smb://` or a mapped
network drive is decorated by its shape, with no network access. Ctrl+click opens it at once when the
server is in Windows' *Local intranet* or *Trusted sites* zone or on Newtpad's own list; else a question
explains that Windows will send your sign-in to that computer, with Cancel focused.

**Limits:** a text file on a share is revealed in Explorer, not opened as a tab. A `..` parent walk is
refused. A network link is decorated without being checked, so its underline is not a promise that the
target exists.

### Text handling

- **Multilingual text renders** via per-codepoint font fallback: Latin, Cyrillic, Greek, CJK, accents
  and symbols. **CJK and emoji have correct caret, selection and hit-testing**: re-verified 2026-12-19
  by `emojitest`, which measures `A<emoji>B` as 4 cells and puts cell 3 at byte 5, past the 4-byte
  emoji rather than inside it.
- **Limit:** no complex-script shaping. Arabic contextual forms, RTL and Indic reordering cannot work on
  a fixed cell grid, which is a locked architectural decision, not a to-do. Emoji draw monochrome, by
  choice.

### The keyboard and the interface

- **Command palette** (`Ctrl+P`) with four modes by prefix: open tabs and commands together, `>`
  commands only, `:` go to line, `?` help (`src/program/palette.odin:408-414`). Fuzzy matching with
  fzf-style bonuses and a **recency tie-break that learns from menu use as well as palette use**. It
  also hosts Open recent and the file-type picker.
- **Rebindable keys** in a plain text file: `keys.txt` is seeded with every default binding commented
  out plus every command that has no default chord, and **saving it re-reads it**, so a binding can be
  tried without restarting. It refuses three things, each with a stated reason (it binds the editor
  only, so nothing can trap you in a modal surface; `Esc`, `Ctrl+S` and `Ctrl+P` are reserved,
  `src/program/keymap.odin:21-22,212`; plain letters and digits type characters).
- **One title row** (the Hearth UI): menus, tabs and the window buttons share one row, with Windows'
  snap layouts on maximize. Settings is a sheet over the window (`Ctrl+,`), with five pages.
- **Themes:** Follow Windows (default), Light, Dark, two Obsidian themes, and your own `.theme` files.
  **Live theme editing** exports the active theme, opens it as a tab, and re-applies it every time you
  save. Windows high contrast is honored.
- **Undo history panel**: jump straight to any past state. Every past state is a cloned piece tree, so
  a jump is a tree swap, not a replay.
- **Column / block editing**: `Alt+drag` or `Alt+Shift+arrows`, with typing, `Tab`, delete, copy and
  cut all as one undo entry. *Limit:* at most 300 rows (`BLOCK_EDIT_MAX_LINES`,
  `src/program/block.odin:929`), and not with word wrap, field wrap, Split or the filter view.
- **Line commands**: duplicate, delete, join, move up/down, toggle comment, sort, dedupe, change case,
  reflow; each one undo step.
- **Per-monitor DPI v2**: drag between a 4K and a 1080p monitor and everything rescales.

### Install, updates and the license

- **The exe is its own installer.** Started from anywhere but its install folder, it asks once:
  *Install Newtpad on this PC?* It installs **per user, with no admin rights**, to
  `%LOCALAPPDATA%\Newtpad`: a Start menu shortcut, Open with for the 34 extensions, the user PATH, and
  an entry in Settings ▸ Apps (`src/program/install.odin:6-7,99`). `--uninstall` removes it, and asks
  separately (No by default) before sending your settings and unsaved tabs to the Recycle Bin. You can
  say no and run it portable.
- **Signed updates.** A newer release is a quiet notice, never a forced update. One click downloads it
  and **checks its Ed25519 signature** against a public key compiled into the exe; an unsigned, wrongly
  signed or not-newer file is refused (`src/base/release_sig.odin`, `src/program/update_apply.odin:98-110`).
  Every failure puts the old exe back and says so.
- **The daily check can be turned off**: Settings ▸ About ▸ *Check at start* (on by default,
  `src/program/settings.odin:309`). The check runs at most once every 24 hours
  (`UPDATE_AUTO_SECONDS`, `src/program/update.odin:603`); *Check for updates* still works by hand.
- **The license never gets in the way.** Every feature works with or without a key. After 14 quiet days
  (`LICENSE_QUIET_DAYS`, `src/base/license.odin:54`), the first save of each day shows one quiet notice;
  it never blocks and never repeats that day. Keys are checked offline. A key covers updates released
  for 3 years from its date (`LICENSE_YEARS`, `license.odin:55`), and the version you have keeps
  working after that.

### Engineering proof points

These are for the "how" section of a landing page, the HN comment thread, and any technical
interview. Each is measured or traced in the tree, not asserted.

| Claim | The number, and where it came from |
|---|---|
| **Editing cost does not depend on file size** | Piece tree (treap): every insert and delete is O(log n) whether the file is 2 KB or 2 GB (`src/base/piecetable.odin:117-155` merge/split, `:212-235` insert/delete). An independent audit (2026-08-04, `../audits/2026-08-04/`) traced split/merge/rotate case by case and found no defect in the structure |
| **A 2 GB file costs about 11 MB to open** | `bigfileperf`, 2026-12-19, debug build: private memory 83.6 MB before the open, 94.4 MB after. The block cache is capped at 128 x 64 KB per file (`src/platform/file_source.odin:134-135`) |
| **Undo is proportional to edits, not bytes** | Every past state is a cloned piece tree, so jumping to one is a tree swap, not a replay (`piecetable.odin:290-299`, `pt_restore` at `:342`) |
| **Search runs concurrently on a buffer that is being edited** | The add arena is chunked and chunks never move, so a `pt_view` stays valid across edits: the worker needs no lock and no copy (`piecetable.odin:24-35`, `pt_view` at `:320`) |
| **A keystroke in the find box never waits on the file** | 64 KB searched inline so the frame you typed into already shows results; the worker resumes exactly where that stopped and no byte is scanned twice (`Search.swept`, `src/program/find.odin:192`). Debug-build numbers in headline claim 4 |
| **A whole frame is a few dozen draw calls** | 37 on a 2,000-line log at 1280x720 (33 `text_draw` + 4 `quads_draw`), measured 2026-12-19 by the in-tree `drawcount` mode. Text is GPU-instanced from a cached glyph atlas |
| **No launch flash** | The window is created hidden and shown only after the first frame is presented (`src/platform/window.odin:761`, `src/program/main.odin:1792`) |
| **A file that changes under a large document is a refused read, not a crash** | Reads of a large file are checked against per-stride hashes; a mismatch is a refused read (`pt.fault`, `piecetable.odin:64-75`) and the tab becomes a flagged recovered copy (`../features.md` "External changes") |
| **Save checks the disk at the moment it saves** | A stat at save time, not the last poll, plus an XXH64 byte witness for files under 16 MB (`src/base/disk_hash.odin`, `src/program/commands.odin:974-1000`) |
| **Updates are signed** | Ed25519 over the release, public key compiled in (`src/base/release_sig.odin`) |
| **Bounded scans admit when they gave up** | The capped scanners return an `exact` flag rather than a confident wrong answer (`piecetable.odin:450,509`): this project's most-repeated bug class, named and guarded |
| **An atomic save keeps what the file was** | `ReplaceFileW` (`src/platform/file.odin:709`), so ACLs, alternate data streams and the `Zone.Identifier` mark survive a save; a plain write-and-rename loses all three |
| **Long paths work without the registry opt-in** | `src/platform/path.odin`: the `\\?\` form is applied at the file-I/O seam. *Limit:* some program-level path code still builds paths itself (`keymap.odin`, `rules.odin`, `perf.odin`, `diag.odin`; `../reported-bugs.md`), so say "file I/O", not "everywhere" |

**One number to be careful with:** the command table has **180 commands** (`Command_Id`,
`src/program/commands.odin:38`, not counting `.None`). It is true but oversells, because many are
cursor moves and context-menu actions. Prefer "everything is one `Ctrl+P` away" to a count that invites
someone to go counting. (The palette and menu split was not re-counted at v0.142.1.)

### Trust and diagnostics

This section is worth writing into the marketing copy explicitly, because it is unusual for a small
paid tool and it is cheap to verify.

- **No AI.** Newtpad has no AI features and sends none of your text anywhere. (No AI service is
  called anywhere in `src/`; the network list below is complete.)
- **No telemetry. No account.** These are **all** the network requests Newtpad itself makes, from the
  code (`src/platform/http.odin` is the one HTTP client; its only callers are the three below):
  1. **The update check:** one HTTPS GET of `https://api.github.com/repos/WGuethlein/Newtpad/releases/latest`
     (`src/program/update.odin:33-34,371`), with `User-Agent: Newtpad` and nothing else: no cookies, no
     auth, no machine or user ID (`http.odin:105-110,274-279`). At most once a day at start when *Check
     at start* is on, or when you choose *Check for updates*.
  2. **The update download**, only when you click Update: `newtpad.exe.sig` and `newtpad.exe` from
     the GitHub release (`update_apply.odin:36-38,100-104`), following GitHub's redirect to its asset
     host.
  3. **Images from the internet in HTML Read**, only when you allow them (the default is Ask; Settings
     ▸ General ▸ *Images from the internet*): HTTPS on port 443 only, never a local or private address,
     no cookies, no referrer, nothing written to disk, 8 MB per image (`src/program/html_net.odin:47,358`).
     *Limit:* the image's URL comes from the page, so its server learns that URL, as it would from a
     browser.
- **Windows networking, not Newtpad's own requests:** opening a file or a link on a share makes Windows
  connect to that computer (a network link asks first unless the server is trusted), and the zone check
  for a network link asks Windows (`MapUrlToZone`, `src/platform/trust.odin`). Links, *Buy license*
  and the crash box's *prefilled GitHub issue* open your browser, and only on a click.
- **Crash handling that saves your work first**, then writes a minidump and a text report with the
  newest 160 log breadcrumbs (`src/platform/crash.odin:454`), then offers a prefilled GitHub issue that
  holds the version, the exception, the address and the Windows build, no document text
  (`crash.odin:200-215`). It warns that the `.dmp` can hold text from your files. **Nothing is ever sent
  automatically.**
- **GPU loss** (driver update, TDR, RDP change) writes the session, says what happened, and exits
  cleanly rather than freezing with your text inside it (`src/platform/gfx.odin:368,475`).
- Everything it stores lives in one folder (`%APPDATA%\Newtpad`), redirectable with the
  `NEWTPAD_SESSION_DIR` environment variable. The installed exe lives in `%LOCALAPPDATA%\Newtpad`.

---

## Cannot claim yet

Keep this section current. Anything here that gets written into copy is a lie with a date on it.

| Not claimable | Why | Where it is tracked |
|---|---|---|
| "Signed, installs cleanly" | The exe is **not code-signed**. SmartScreen will warn on first run. (Updates are signed with Newtpad's own Ed25519 key; that is not Authenticode and does not satisfy SmartScreen.) | Ship-readiness; signing waits on Azure Artifact Signing (HANDOFF "Where things stand") |
| "The updater and installer are proven" | No real update has gone through the updater yet, and installer hand checks 3 to 5 are still owed | HANDOFF "Where things stand", open work #3 and #5 |
| "Buy it today" / a sales license | `LICENSE.txt` is still the Sustainable Use License, and the website and Paddle are not done. *Buy license* opens `https://newtpad.com/buy` (`src/program/license.odin:32`) | HANDOFF open work #1 and #2 |
| "One-time purchase" | Never write "one-time": updates are paid after a 3-year window (owner decision) | `docs/ui-redesign/decisions/answers-2026-12-13.md` |
| "Handles any language" | No complex-script shaping; RTL/Indic are architecturally out | `../requested-features.md` §4 |
| "Color emoji" | Deliberately monochrome | as above |
| "Instant on network files" / "on any drive" | Block reads, and the open and memory numbers above, are for local fixed NTFS/ReFS volumes only; a file on a share or a USB stick is copied whole. A text file reached by a link on a share is revealed in Explorer, not opened as a tab | `../features.md` "Opening files", "Links and paths" |
| "Fast whole-file search on huge files" | Only measured in a debug build (about 21 s for 2 GB). The shipped build is not measured | Numbers still owed |
| "Formats any HTML" | HTML with void elements written without `/>` (`<meta>`, `<br>`, `<img>`) is refused: most real pages | `../features.md` "Format document", `../reported-bugs.md` |
| "Idles at zero CPU" | It sleeps on the message queue when idle (`src/program/main.odin:528`), but wakes about once a second to check files and at each caret blink. Idle CPU has not been measured | Numbers still owed |
| Claims about who or what wrote the code ("handmade by a human", "written by one person") | The "No AI" claim is about the product only. Whether to say anything about authorship is the owner's decision, and this file does not make it | Wyatt |

---

## Positioning notes

*To be completed from the market research pass. Placeholder so the file has one home for it.*

The contrast that appears to do the most work, pending research:

- **vs. Notepad**: everything, but specifically: it will not eat your file (lossy-save and
  changed-on-disk questions, atomic writes), and it opens the log.
- **vs. Notepad++**: speed on large files, a modern UI, and the grid/Markdown/HTML views. Notepad++ is
  free and entrenched; the case has to be made on the large-file wedge, not on features in general.
- **vs. VS Code**: a 2.7 MB exe against a full IDE install (size to be measured, see below), instant
  start, and no project/workspace ceremony to read one file. Not competing on capability; competing on
  *not being an IDE*.
- **vs. paid large-file viewers**: Newtpad is an *editor* you would also use for everything else, not
  a single-purpose viewer.

---

## Numbers still owed

Each was either in this file before 2026-12-19 and not re-measured, or is needed for a claim above.
Measure with the named mode, on the shipped build where possible, and say whether the machine was
under load (`Get-CimInstance Win32_Processor` LoadPercentage).

| Number | How to measure | Why it is owed |
|---|---|---|
| Open to first frame, memory and index time on a **4 GB** file | `bigfileperf <file> <out.txt>` | Only 2 GB was measured; headline copy has used "4 GB" |
| The same in the **shipped (release) build**, and **cold** (`--cold`) | `bigfileperf` needs a console build with test modes; a release-optimized console variant does not exist yet | All 2026-12-19 numbers are debug build, warm cache |
| Whole-file search throughput, shipped build | `bigfileperf` (`search_*` rows) | Debug build gave about 96 MB/s literal, 52 MB/s regex; too slow to claim, likely not representative |
| Find keystroke cost at `-o:speed` | `findtest` first-paint table on an optimized console build | The old figures (0.10 ms literal, 0.29 ms regex, 2026-08-04 audit) were not re-measured |
| Draw calls with Markdown Read, the palette and a menu open | `drawcount <file> --palette`, `--menu` | Only a plain log was measured (37) |
| Cold start to first frame, and the old "196 ms white box" | No headless mode measures a real launch; needs a timed launch on Wyatt's machine | The old number was from before the hidden-window fix and was never re-measured |
| Idle CPU with one tab open | A timed `Get-Process` CPU sample over a minute, window idle | Needed before any "idle" claim |
| VS Code and Notepad++ install sizes | Measure a current install on the same machine | The old "~350 MB" for VS Code had no source |
| How long an unreachable UNC path blocks a stat | Needs an unreachable server | The old "over 100 seconds" was not re-measured; it now only explains a design choice |
