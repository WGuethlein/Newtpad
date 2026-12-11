# Competitors, December 2026: where Newtpad stands

Date: 2026-12-10. Newtpad v0.115.0. This updates `docs/audits/2026-12-09/02-competitors.md`
(v0.91.0). Since that audit, Newtpad shipped most of its top items: context menus, filter context,
file-type detection, tail-follow, field wrap, Obsidian parity. Its deep dives (B1–B6) are not
repeated here.

**Method.** Half 1: I drove a hidden debug build (namespace `comp`, scratch session) and ran
`bigfileperf` on a `build.bat release tests` exe. Half 2: facts from vendor pages, release lists,
published tests and user threads, each with a source `[Sn]`. I ran no third-party program.
**UNVERIFIED** = no source found. "rep." = reported by a user.

---

## Half 1 — What Newtpad is today

### 1.1 What I did with the driver

I started one hidden driven instance with five files:

- a `.txt` file;
- a `.md` file (headings, a list, a table, a callout, a Python fence);
- a `.csv` file (with a quoted comma);
- a one-line `.json` file;
- a 200 MB log (`newtpad mkfixture big.log 200 log`: 2,026,826 lines).

I used every feature named in the inventory below with "D". Then I stopped and restarted the
instance to test session restore. Screenshots stay in the scratch directory.

### 1.2 Feature inventory

Confidence: **D** = I verified it with the driver on 2026-12-10. **H** = I read it in HANDOFF §6,
`docs/features.md` or `commands.odin` and did not drive it.

| Area | Feature | State | Conf. |
|---|---|---|---|
| Shell | Tabs, Ctrl+Tab, click to switch | Works | D |
| Shell | Session restore with unsaved edits (hot exit) | Five tabs came back. The unsaved `cfg.json` came back with its edit | D |
| Shell | Command palette (Ctrl+P) | Tab switcher. `>` gives 73 commands with key hints and categories | D |
| Shell | Menu bar (File, Edit, View, Encoding, Help) | Present. Can be hidden in Settings | D |
| Shell | Right-click menus | Editor: Cut, Copy, Paste, Select All, Find, Filter. Tab: Reveal, Copy Full Path, Close, Close Others | D |
| Shell | Settings as a tab, keyboard driven | Sections Session, Appearance, Editor. Values change with Left/Right | D |
| Shell | Themes | Dark and Light (switched live). Also custom `.theme` files and Obsidian Dark and Light | D (Dark/Light), H (others) |
| Shell | Rebindable keys, colour rules, user `.lang` files | Present as editable files | H |
| Shell | Check for updates, crash reports, installer | Present | H |
| Text | Find, replace, replace all, case, whole word, regex | Works. Replace All changed the file | D |
| Text | Block (column) selection, move line up/down | Present | H |
| Text | Sort lines, remove duplicates, unwrap, reflow | Present | H |
| Text | Bookmarks, undo-history panel | Present | H |
| Text | Format Document (JSON, XML, CSS, HTML) | One-line JSON became 14 lines | D |
| Text | Encodings | Detects and reopens as UTF-8, UTF-16LE and CP1252. Saves LF or CRLF. Shows "Mixed" line endings | D (Mixed), H (others) |
| Type | File Type… picker with "Detect from content" | Picked "Log" for `big.log`, with "50 of 50 lines" as the evidence | D |
| Logs | Opens a 200 MB log | Line count exact at once. Syntax colours for time, level and worker | D |
| Logs | Ctrl+L filter | 40,192 ERROR lines out of 2,026,826, with true line numbers in the gutter | D |
| Logs | Alt+X context lines | ±3 lines. The view grew from 40,192 to 299,744 rows. Alt+X again turns it off | D |
| Logs | Tail-follow of a growing file | Stays at the bottom while the file grows | H (§6dh) |
| Logs | Field wrap (Ctrl+Alt+Z) | For comma-field vendor logs. On the space-separated fixture it said "no fields found" | D |
| Logs | Large files hold no file handle | The file is read through a source that closes its handle when idle | H (§6ea), and `idle_handle_open = 0` in `bigfileperf` |
| CSV | Table grid (Ctrl+T) | 3 columns, 4 rows. The quoted "Paris, FR" stayed in one cell | D |
| CSV | Sort, multi-column sort, filter by value | Present | H |
| Markdown | Ctrl+M cycle: preview, split, source | All three worked | D |
| Markdown | Tables, callouts, code colours in the preview | Rendered in Obsidian style | D |
| Markdown | Images, embeds, inline HTML, math, Mermaid, properties panel | Present | H (§6dv, §6dz) |

### 1.3 Measurements

**Exe size.** The release `newtpad.exe` is **2,248,192 bytes (2.14 MiB)**. It is one file with no
runtime and no installer needed. The release build took 19 s. That is a cold full build, so it is
above the 5 s rule in CLAUDE.md. I did not measure an incremental build.

**Cold start to first frame.** A release exe cannot be driven, and a visible launch would show a
window on the owner's screen. So I give three numbers and say what each one is:

| Number | What it measures | Value | Source |
|---|---|---|---|
| Process start → first frame on screen, release | The last measured product start | **~220 ms**, of which 133 ms is `D3D11CreateDevice` | HANDOFF §6ba (2026-07-31), not measured today |
| Driver `start` → pipe ready, debug | Python client start + copy exe + launch + first frame. The pipe opens on the first frame | 401–456 ms (5 runs, including 5 tabs and the 200 MB log) | D, today |
| Open → first frame, release-tests exe | `app_open_path` to the first rendered frame. The GPU device already exists | **4.8 ms** (small file), **5.4–6.7 ms** (200 MB warm), **7.6 ms** (200 MB cold) | `bigfileperf`, today |

So the honest claim is: about a quarter of a second from launch to a full window. After the window
exists, a file of any size opens in under 8 ms.

**Large file (200 MB log, `-o:speed`, 3 warm runs and 1 cold run).**

| Metric | Warm | Cold (cache purged) |
|---|---|---|
| Open → first frame | 5.4–6.7 ms | 7.6 ms |
| Full line index (2.03 M lines) | 70–72 ms (about 2.8 GB/s) | 140 ms |
| Scroll frame p99 (wheel / page / drag / jump to end) | 2.8 / 0.5 / 0.4 / 0.5 ms | — |
| Find a rare literal, whole file | 264–294 ms (about 700 MB/s) | — |
| Whole-file regex with no match | 1.62–1.68 s (about 120 MB/s) | — |
| Save | 131–148 ms (about 1.4 GB/s) | — |
| Working set, one idle 200 MB tab | 67–71 MB | 67 MB |
| Working set before any file (GPU device and fonts loaded) | 49–53 MB | — |

The working set in the harness is about 50 MB before a file opens. A driven debug instance with
one small file used 84 MB. Reported numbers for Notepad++ (~32 MB) and Sublime (~20 MB) are lower
[S12]. **Newtpad is not the smallest in memory.** It is small on disk and fast to open.

### 1.4 What felt missing or slow (driver session)

1. **No line number deep in a big file.** At Ctrl+End in the 200 MB log, the status bar showed
   `Col 1` and no `Ln`. The cap is by design: no line number past 4 MiB. But on a log, "which line am
   I on?" is a basic question. The filter gutter does show true line numbers.
2. **Line-editing basics are absent.** There are no commands for duplicate line, delete line, join
   lines, toggle comment, change case or trim trailing whitespace. Every power notepad has them.
3. **Ctrl+L reuses the find query.** With a stale query in the find bar, Ctrl+L filtered on that
   query. Typing then appended to it. I had to clear the field by hand. This may be intended, but a
   first-time user will not expect it.
4. **Themes are not in the palette.** `>theme` finds "Open Themes Folder" and "Edit Current Theme…".
   It does not find a quick theme switch. You must open Settings.
5. **Field wrap is narrow.** It works on comma-field vendor logs. It found nothing on a common
   `time LEVEL [worker] message` log.
6. **Notice overlaps the status label.** A notice was drawn over the "Markdown Split" view label.
   The driver's frozen clock kept it up longer than normal, but the overlap is real while it shows.
7. **No reopen-closed-tab and no recent-files list.** There is no command for either in
   `commands.odin`.
8. **Whole-file regex is slow compared with literal search:** 120 MB/s against 700 MB/s. On a 2 GB
   log, a regex that matches nothing takes about 17 s.

Nothing crashed. `tripped` stayed 0, so no side channel left the window.

---

## Half 2 — The competitors, from sources

### 2.1 The numbers

"—" means no source was found (**UNVERIFIED**). RAM and start times from users are single anecdotes.
Do not compare them to the decimal place.

| Product | Price | Download | Idle RAM | Cold start | Large-file ceiling | Last release (alive?) |
|---|---|---|---|---|---|---|
| **Newtpad** | not yet sold ($29 proposed in `docs/product-model.md`) | **2.14 MiB exe** | 49–71 MB WS (harness) | ~220 ms (HANDOFF) | 200 MB measured today. Multi-GB per CLAUDE.md, not measured today | v0.115.0, 2026-12-10 |
| Win11 Notepad | free, preinstalled | — | ~87 MB with 4 small files, rep. [S9] | — | No published limit. ~1 GB rep. [S8] | Store app. Latest seen v11.2512.10.0, Jan 2026 [S4] |
| Notepad++ | free, GPL | 6.72 MB installer [S11] | ~32 MB rep. [S12] | — | **~2 GB hard limit**, even 64-bit [S13] | 8.9.9.1, 2026-11-12 [S11] |
| Notepad3 | free, BSD-3 | 4.65 MB installer [S16] | — | — | No limit. Warns above 4 MB [S76] | 7.26.602.1, 2026-06-02 [S16] |
| Notepad4 | free, BSD-3 | ~1.1 MB zip [S18] | — | — | — | v26.10, 2026-10-18 [S18] |
| Sublime Text 4 | $99 personal, 3 years of updates [S20] | — | ~20 MB rep. [S12] | — | No limit. A 2 GB JSON crashed, rep. (ST3 era) [S21] | build 4215, 2026-09-25 [S19] |
| VS Code | free | — | ~322 MB rep. [S12] | ~1 s rep. | Syntax colour off above 20 MB or 300 K lines. Not synced to extensions above 50 MB [S22] | 1.150, Dec 2026 [S23] |
| EmEditor Pro | $60 first year, then $45/year, or $6/month [S26] | — | — | Vendor: "58% faster" in v25.1 [S27] | **16 TB** claimed [S24]. Edit while loading [S80] | v26.4, 2026-11-06. v26.5 preview 2026-12-08 [S27] |
| EmEditor Free | free, personal use only [S25] | same exe | — | — | Large File Controller, CSV and Filter are Pro only [S25] | as above |
| UltraEdit | $99.95/year subscription [S28] | — | — | — | "10 GB+" [S29]. 42 GB in >2 min, rep. [S66] | 2026.1, Oct 2026 [S30] |
| CudaText | free | — | — | Vendor: ~0.3 s with 30 plugins (Linux) [S31] | Hex viewer for "10 Gb logs". No editor limit given [S31] | 1.241.1.0, Dec 2026 [S32] |
| Kate (Windows) | free | — | — | — | 1 GB unresponsive [S35]. 4.5 GB froze at 45 GB RAM [S34] | 26.12.0, 2026-12-10 [S33] |
| Textadept | free, MIT | — | "low" rep. [S37] | Faster than Notepad, rep. [S37] | — | 13.1, 2026-11-01 [S36] |
| Zed | free (paid team tier) [S39] | ~400 MB installed, rep. [S41] | ~213 MB rep. [S41] | "<1 s" to "minutes", rep. [S41] | — | Stable on Windows since 2025-10-15 [S38]. 1.32.0, 2026-12-09 [S40] |
| klogg | free, GPLv3 | 13 MB setup [S43] | — | — | "10+ Gb is not a problem" [S42] | Last stable v22.06 (2022). Dev build Nov 2024 [S43]. **Semi-dormant** |
| glogg | free | — | — | — | — | Last commit 2018 [S45]. **Dead** |
| BareTail / Pro | free with a nag screen (or $25) / $35 [S46][S47] | 220 KB exe [S46] | — | — | ">2 GB" [S46] | 2006 [S46]. **Dead** |
| SnakeTail | free, GPLv3 | 278 KB zip [S48] | "independent of file size" [S48] | — | — | 1.9.9, 2026-11-08 [S48] |
| LogExpert | free | 7.7 MB setup [S50] | — | — | Search on 1.7 GB took >4 min, rep. [S51] | v1.50.0, 2026-10-03 [S50] |
| Large Text File Viewer | freeware | 572 KB exe [S52] | — | "instant" (listing) [S52] | 248 GB claimed by a third party, UNVERIFIED | 5.2, 2018. **Dead** |
| V File Viewer | $20, 6 years of upgrades [S53] | 8.7 MB [S53] | — | — | "100 gigabytes" [S53] | V16 SR1, date UNVERIFIED |
| Typora | $14.99, 3 devices [S54] | ~89–93 MB rep. [S56] | — | — | **~2 MB hard limit** [S55] | 1.14.18, date UNVERIFIED [S54] |
| Obsidian | free, also for work since 2025-02 [S57] | 236 MB (v1.6.5) [S58] | 250–700 MB rep. [S59] | slow, rep. [S69] | Trouble above ~1 MB. Renderer crashes on 1–5 MB files, rep. [S60] | 1.15.1, 2026-11-12 [S62] |
| File Pilot (model) | free in beta. Perpetual licence planned. ~$40–50 / ~$200–250 rep., UNVERIFIED [S63][S64] | 2.46 MB [S63] | ~17 MB rep. [S64] | "milliseconds" (vendor) [S63] | n/a (file manager) | beta v0.8.5, 2026-08-31 [S65] |

### 2.2 Each product in a few lines

**Windows 11 Notepad.** Microsoft's built-in editor. It now has tabs, session restore, spellcheck on by
default [S1], a formatting toolbar with Markdown source [S2], tables [S3], and strikethrough and nested
lists [S4]. AI Write, Rewrite and Summarize need a Microsoft account. A Settings switch turns them
off [S3][S5]. Microsoft cut some Copilot entry points in March 2026 [S6]. Markdown links caused an
8.8-severity remote code bug (CVE-2026-20841) [S7]. No filter or tail. The HN thread on its
Markdown (353 points) mostly asks for plain text, no AI, no account, instant start, low memory [S10].

**Notepad++.** The default free alternative. It uses Scintilla and a dense Win32 UI. View > Monitoring
gives `tail -f`, but blocks editing while it runs [S14]. To filter lines you need Mark plus "remove
unmarked lines", or a plugin. Markdown preview needs a plugin. Its hard ceiling is about 2 GB [S13].
Its update channel was hijacked from June 2025 and this was disclosed in February 2026 [S15]. Some
users now distrust it for that reason [S10].

**Notepad3 and Notepad4.** Small Scintilla notepads, classic Win32 UI, no log filter, no Markdown
preview [S17][S18].

**Sublime Text 4.** Native, fast, $99. Users complain about the licence nag [S70]. Preview, tail and
filter need packages.

**VS Code.** Everything through extensions. The complaint is weight: ~322 MB idle [S12], 600 MB on
projects [S71].

**EmEditor.** The strongest rival for huge files and logs: 16 TB claimed [S24], Filter, CSV mode,
and since v26.3–26.4 an editable "Fast View" with `/tail` [S27]. Classic Win32 toolbars. Subscription
only since 2024. Free is personal-use and has no Filter [S25].

**UltraEdit.** Enterprise, ribbon UI, subscription [S28]. Live Markdown preview and 10 GB files
[S29]. An AI chat since 2026.0 [S30]. Users complain about price and auto-renewal [S73].

**CudaText, Kate, Textadept.** Free, alive, not aimed at logs. Users like CudaText's speed and
dislike its UI [S77]. Kate freezes on 1–4.5 GB files [S34][S35][S72].

**Zed.** A GPU-rendered code editor, stable on Windows since October 2025 [S38]. Users praise the
speed. They complain that Alt-key menus fail and that it does not feel like a native Win32 app [S41].
It is an IDE, not a notepad.

**klogg.** The reference GUI log viewer, "best GUI option" for multi-GB logs [S67]. A filtered pane
under the main view, highlighter sets, follow [S42]. Read-only. Open regex-crash issues and no
stable release since 2022 [S44].

**BareTail and SnakeTail.** Tail-only viewers. BareTail has colour rules; filter-tail is in paid
Pro [S47]. SnakeTail follows rotating logs and Event Logs [S48].

**LogExpert.** The most active free log tool. Tail, filter tab, highlighting, columnizers; needs
.NET 10 [S49]. Users praise live filtering of the tail [S78] and complain about slow loading of large
files [S79].

**LTFV, V, Typora.** LTFV is dead and has no UTF-8 [S52]. V is a file manager with a 100 GB viewer
[S53]. Typora hides the Markdown syntax and refuses files above about 2 MB [S55].

**Obsidian.** A free Electron notes app. Newtpad matches its reading view on purpose (§6dr–§6dv). It
needs 250–700 MB of RAM [S59] and crashes on Markdown files of a few MB [S60]. It opens a loose `.md`
only since 1.14.2 (early access) [S61].

**File Pilot.** The model, not an editor: a handmade 2.46 MB file manager with a palette [S63]. HN
praised speed, size and the dark UI; it criticised closed source and price [S64][S74]. Still beta,
free until v1 [S65].

---

## Half 3 — Where Newtpad stands

### 3.1 The matrix

Columns: Newtpad and the eight most relevant competitors. **✓** = has it. **~** = partial, or only
with a plugin. **✗** = does not have it. A star (*) marks a cell from general knowledge of the
product, not from a source fetched today. Treat a starred cell as a lead.

| Feature | Newtpad | Win11 Notepad | Notepad++ | Sublime 4 | VS Code | EmEditor Pro | klogg | LogExpert | Obsidian |
|---|---|---|---|---|---|---|---|---|---|
| **Notepad core** | | | | | | | | | |
| Size on disk | ✓ 2.1 MB | ~ bundled | ✓ 6.7 MB | ~* | ✗* | ~* | ~ 13 MB | ~ 7.7 MB +.NET | ✗ 236 MB |
| Tabs + restore unsaved | ✓ | ✓ | ✓* | ✓* | ✓* | ✓* | ✗ viewer | ✗ viewer | ✓* |
| Command palette | ✓ 73 cmds | ✗* | ✗* plugin | ✓ | ✓ | ~* | ✗* | ✗* | ✓* |
| Regex find/replace | ✓ | ✗* | ✓ | ✓ | ✓ | ✓* | ✓ find only | ✓ find only | ~* |
| Line basics (dup, comment, case, trim) | ✗ | ✗* | ✓* | ✓* | ✓* | ✓* | ✗ | ✗ | ~* |
| Multi-cursor / select next | ✗ | ✗* | ~* | ✓* | ✓* | ✓* | ✗ | ✗ | ✓* |
| Block (column) select | ✓ | ✗* | ✓* | ✓* | ✓* | ✓* | ✗ | ✗ | ~* |
| Encodings | ~ 3 | ~* | ✓ many* | ✓* | ✓* | ✓ many* | ✓ uchardet | ~* | ✗ UTF-8* |
| Format JSON/XML | ✓ | ✗* | ~ plugin* | ~ package* | ✓* | ~* | ✗ | ✗ | ✗* |
| Spellcheck | ✗ | ✓ | ~ plugin* | ✓* | ~ ext* | ✓* | ✗ | ✗ | ✓* |
| AI / account prompts | ✗ none | AI needs account | ✗ | ✗ | Copilot* | ✗* | ✗ | ✗ | ✗* |
| **Logs** | | | | | | | | | |
| Files > 2 GB | ✓ (CLAUDE.md) | ✗ ~1 GB | ✗ 2 GB cap | ~ | ~ no colour >20 MB | ✓ 16 TB | ✓ 10+ GB | ~ slow | ✗ |
| Filter to matching lines | ✓ Ctrl+L | ✗ | ~ Mark* | ✗ package* | ✗ ext* | ✓ | ✓ pane | ✓ tab | ✗ |
| Context lines around a hit | ✓ Alt+X ±3 | ✗ | ✗ | ✗ | ✗* | ✓* | ~ main pane | ~* | ✗ |
| Tail-follow | ✓ (H) | ✗ | ~ no editing | ✗* | ~ reload* | ✓ | ✓ | ✓ | ✗ |
| Colour rules / highlight sets | ✓ rules + `.lang` | ✗ | ~ UDL* | ✓ syntax | ✓ ext | ✓* | ✓ sets | ✓ | ✗ |
| Edit the log in place | ✓ | ✓ small | ✓ ≤2 GB | ✓ | ✓ | ✓ | ✗ | ✗ | ✗ |
| CSV grid | ✓ sort, filter | ✗ | ✗ plugin* | ✗ | ~ ext* | ✓ CSV mode | ✗ | ~ columnizer | ✗ |
| **Markdown** | | | | | | | | | |
| Rendered preview | ✓ | ~ formatting view | ~ plugin | ~ package* | ✓* | ~ plugin? | ✗ | ✗ | ✓ |
| Split live preview | ✓ | ✗ | ~ plugin* | ~* | ✓* | ✗* | ✗ | ✗ | ✓ |
| Callouts, wikilinks, math, Mermaid | ✓ (H) | ✗ | ✗ | ✗ | ~ ext* | ✗* | ✗ | ✗ | ✓ |
| Markdown files > 5 MB | ✓ | ✓* | ✓ | ✓ | ✓ | ✓ | ✗ | ✗ | ✗ crashes |
| Price | not yet ($29?) | free | free | $99 | free | $45–60/yr | free | free | free |

### 3.2 (a) Where Newtpad is clearly ahead

1. **Huge files in a small exe.** A 200 MB log reached its first frame in **5.4–7.6 ms** and had a full
   line index in **70 ms** warm and **140 ms** cold. Its scroll p99 stayed under 3 ms. The exe is **2.14
   MiB**. Notepad++ stops at 2 GB [S13]. Typora stops at 2 MB [S55]. VS Code turns off syntax colour
   above 20 MB [S22]. Kate froze on 1 GB [S35]. Only EmEditor (subscription) and the read-only
   viewers go further.
2. **Logs, CSV and Markdown in one editable tool.** Filter (40,192 hits in 2.03 M lines), ±3 context
   on one key, a CSV grid and an Obsidian-grade preview are all in the same 2 MB file. The tools that
   filter logs (klogg, LogExpert, BareTail) cannot edit. The tools that render Markdown well (Obsidian,
   Typora) die above a few MB. EmEditor and UltraEdit come closest, at $45–120 a year.
3. **No AI, no account, no runtime.** Win11 Notepad asks for a Microsoft account to use its AI [S3].
   It had a remote code bug in Markdown links [S7]. Users ask for "plain text, no AI, instant" [S10].
   Newtpad has no network feature except a manual update check. It needs no .NET (LogExpert needs .NET
   10) and no Electron (Obsidian, Typora, VS Code: 89–312 MB downloads).

### 3.3 (b) Where Newtpad is behind

| Gap | Who has it and what it does |
|---|---|
| Line-editing basics | Notepad++, Sublime, VS Code, Notepad3/4: duplicate line, delete line, join, toggle comment, upper/lower case, trim trailing whitespace. Each is one key |
| Multi-cursor, select next occurrence | Sublime and VS Code: Ctrl+D adds the next match to the selection. Notepad++ and Notepad4 highlight every occurrence of the word under the caret |
| Encodings | Notepad++ and EmEditor offer dozens of code pages (Shift-JIS, GBK, UTF-16BE and others). klogg auto-detects with uchardet [S42]. Newtpad offers 3 |
| Find in files / in all tabs | Notepad++, Sublime, VS Code, EmEditor: a results list with click-to-jump |
| Recent files, reopen closed tab | Every browser-style editor (VS Code, Sublime, Notepad++): Ctrl+Shift+T and a recent list |
| Line number deep in big files | EmEditor and klogg show it everywhere. Newtpad shows no `Ln` past 4 MiB into the file |
| Highlighter sets and marks for logs | klogg: switchable sets of regex → colour, plus marks that stay visible in the filtered view [S42] |
| Spellcheck | Win11 Notepad (on by default [S1]), Sublime, EmEditor |
| Memory | Reported idle RAM: Sublime ~20 MB and Notepad++ ~32 MB [S12]. Newtpad's harness: ~50 MB before a file opens |
| Price against free | Notepad++, Notepad3, klogg and LogExpert are free and good. Newtpad must earn a price |
| Trust signals | The Notepad++ hijack [S15] made users ask who signs an editor. Signing and a verified updater are owed work in CLAUDE.md priority 3 |

### 3.4 (c) The five gaps most worth closing

| # | Gap | Cost | Principle it serves | Why now |
|---|---|---|---|---|
| 1 | **Line-editing bundle:** duplicate, delete and join lines, toggle comment, change case, trim trailing whitespace | **S** | Notepad-first scope. Speed everywhere (one key, one undo step) | Every competitor in the notepad column has it. Its absence is the first thing a Notepad++ user notices |
| 2 | **Highlight occurrences of the word under the caret, plus Ctrl+D select-next** (no general multi-cursor) | **S** (highlight) / **M** (select-next with one edit applied to all) | Speed (viewport-only work). Minimal UI | The demand research ranked it the top gap (`02-competitors.md` Part A #8) |
| 3 | **Line number everywhere in huge files** (status `Ln` and Go to Line past 4 MiB, from the index that is already exact) | **M** | Viewport-first. The log user is the wedge | The 200 MB log had an exact count of 2,026,826 lines, but the status bar could not say which one the caret was on |
| 4 | **Reopen closed tab and recent files, both in the palette** | **S** | The palette is the universal access point | Cheap with the session code that exists. Every browser and editor has Ctrl+Shift+T |
| 5 | **Find in all open tabs**, with one results list | **M** | Notepad-first: no project tree, but several open logs | It closes the gap with Notepad++ and EmEditor without building Find in Files |

Runners-up: more encodings (M, correctness), klogg-style highlight sets (M), and a theme switch in the
palette (S).

### 3.5 (d) What Newtpad should NOT build

| Competitor feature | Who | The principle that says no |
|---|---|---|
| AI write, rewrite, chat | Win11 Notepad, UltraEdit 2026, VS Code, Zed | Principle 3 (simplicity). The audience asks for "no AI" [S10]. It is a positioning asset |
| Accounts, sync, cloud publish | Obsidian, Win11 Notepad AI | Principle 5 (standalone tool). No network beyond the update check |
| Vaults, backlinks, graph, plugins market | Obsidian | Scope: Notepad-first, not a knowledge base |
| WYSIWYG Markdown editing that hides the syntax | Typora, Win11 Notepad formatting | Notepad-first: the file is text. Preview and split already cover reading |
| LSP, terminal, project tree, debugger | VS Code, Zed, Kate | Locked scope decision in CLAUDE.md |
| Generic scripting, macros language | EmEditor, Notepad++, Textadept (Lua) | Locked: plugins post-V1, narrow C-ABI, never generic scripting |
| File compare / diff | Notepad++ plugin, UltraEdit, EmEditor | Cut on 2026-08-04 (`docs/requested-features.md`) |
| Hex editor, archive browsing | CudaText, V File Viewer | Scope: text files only |
| Subscription pricing | EmEditor, UltraEdit | `docs/product-model.md` recommends one-time. Users complain about auto-renewal [S73] |
| Spellcheck on by default | Win11 Notepad | Principle 3: fight options. It was cut on 2026-08-04. HN users ask to turn it off [S10] |

### 3.6 (e) Positioning

Win11 Notepad is free, everywhere and getting heavier. Notepad++ is free but stops at 2 GB and has a
trust problem. EmEditor does huge files well, but by subscription. The log viewers cannot edit, and
the Markdown apps cannot open a large file. Newtpad is the only tool in this field that is one 2 MB
exe and does all three jobs: it edits, filters logs and previews Markdown, at any file size. The
landing-page sentence:

> **"A 2 MB Notepad that opens a 200 MB log in a blink, filters it as you type, and previews your
> Markdown like Obsidian. No AI, no account, no install."**

Use the 200 MB number until a multi-GB run is measured on a quiet machine. Do not claim "smallest
RAM". Sublime and Notepad++ are reported lower.

---

## What I could not verify

- **Newtpad:** release cold start was not measured today (220 ms is from HANDOFF §6ba, July 2026). I
  did not open a multi-GB file. Tail-follow, bookmarks, block select, the history panel, math and
  Mermaid were not driven. RAM figures are from the test harness and a debug build, not the shipped
  release exe.
- **Competitors:** cold-start times (no credible measurement for any product); idle RAM for most;
  download sizes for Sublime, VS Code, EmEditor and UltraEdit; Win11 Notepad's current Store version;
  File Pilot's current prices; Typora's release date; V File Viewer's date and ceiling; EmEditor's
  Markdown preview; Kate's and CudaText's Markdown plugins.
- **Sentiment:** no Reddit thread was readable. User opinion comes from HN, vendor forums, KDE Bugzilla,
  G2 and AlternativeTo. Starred matrix cells are from general knowledge.

## Sources (fetched 2026-12-10)

- S1 https://blogs.windows.com/windows-insider/2024/03/21/spellcheck-in-notepad-begins-rolling-out/
- S2 https://blogs.windows.com/windows-insider/2025/05/30/text-formatting-in-notepad-begin-rolling-out-to-windows-insiders/
- S3 https://blogs.windows.com/windows-insider/2025/11/21/notepad-update-begins-rolling-out-to-windows-insiders/
- S4 https://blogs.windows.com/windows-insider/2026/01/21/notepad-and-paint-updates-begin-rolling-out-to-windows-insiders/
- S5 https://pureinfotech.com/disable-rewrite-ai-notepad-windows-11/
- S6 https://windowslatest.com/2026/03/21/microsoft-responds-to-microslop-criticism-by-scaling-back-copilot-in-windows-11-starting-with-notepad-and-other-apps
- S7 https://www.thezdi.com/blog/2026/2/19/cve-2026-20841-arbitrary-code-execution-in-the-windows-notepad
- S8 https://petri.com/tip-for-opening-large-text-files-in-windows-11/
- S9 https://blog.lon.tv/2026/06/14/lets-talk-about-windows-11s-bloated-notepad-and-a-fix/
- S10 https://news.ycombinator.com/item?id=47154399
- S11 https://github.com/notepad-plus-plus/notepad-plus-plus/releases
- S12 https://www.alphr.com/visual-studio-code-vs-notepad-vs-sublime-text-vs-atom/
- S13 https://community.notepad-plus-plus.org/topic/14589/file-size-limit-on-the-notepad-7-x64
- S14 https://npp-user-manual.org/docs/views/
- S15 https://www.theregister.com/2026/02/18/notepadplusplus_security_update/
- S16 https://www.rizonesoft.com/downloads/notepad3/
- S17 https://github.com/rizonesoft/Notepad3
- S18 https://github.com/zufuliu/notepad4/releases
- S19 https://www.sublimetext.com/download
- S20 https://sublimehq.com/store/text
- S21 https://forum.sublimetext.com/t/sublime-text-performance-with-very-large-files/9832
- S22 https://raw.githubusercontent.com/microsoft/vscode/main/src/vs/editor/common/model/textModel.ts
- S23 https://github.com/microsoft/vscode/releases
- S24 https://www.emeditor.com/text-editor-features/large-file-support/
- S25 https://www.emeditor.com/text-editor-features/emeditor-free/
- S26 https://www.emeditor.com/buy/
- S27 https://www.emeditor.com/
- S28 https://www.ultraedit.com/pricing/
- S29 https://www.ultraedit.com/products/ultraedit/
- S30 https://www.ultraedit.com/blog/new-release-ultraedit-2026-0-ultraeditstudio-2026-0/
- S31 https://cudatext.github.io/
- S32 https://github.com/Alexey-T/CudaText/releases/tag/1.241.1.0
- S33 https://apps.kde.org/kate/
- S34 https://bugs.kde.org/show_bug.cgi?id=510494
- S35 https://bugs.kde.org/show_bug.cgi?id=351362
- S36 https://github.com/orbitalquark/textadept/releases
- S37 https://news.ycombinator.com/item?id=47204027
- S38 https://zed.dev/blog/zed-for-windows-is-here
- S39 https://zed.dev/blog/zed-1-0
- S40 https://zed.dev/releases/stable
- S41 https://news.ycombinator.com/item?id=45594920
- S42 https://github.com/variar/klogg
- S43 https://api.github.com/repos/variar/klogg/releases
- S44 https://github.com/variar/klogg/issues
- S45 https://api.github.com/repos/nickbnf/glogg/commits?per_page=1
- S46 https://www.baremetalsoft.com/baretail/
- S47 https://www.baremetalsoft.com/baretailpro/
- S48 https://github.com/snakefoot/snaketail-net (releases: https://api.github.com/repos/snakefoot/snaketail-net/releases)
- S49 https://github.com/LogExperts/LogExpert
- S50 https://api.github.com/repos/LogExperts/LogExpert/releases
- S51 https://esrlabs.github.io/chipmunk-docs/tech/performance/2020/01/21/dealing-with-huge-files
- S52 https://community.chocolatey.org/packages/large-text-file-viewer
- S53 https://www.fileviewer.com/ (https://www.fileviewer.com/Order.html, https://www.fileviewer.com/Download.html)
- S54 https://typora.io (https://typora.io/releases/stable)
- S55 https://dev.to/l1u7/fixing-the-file-is-too-large-to-render-in-typora-by-increasing-the-file-size-limit-hnc
- S56 https://filehorse.com/download-typora-64/63493
- S57 https://obsidian.md/blog/free-for-work/
- S58 https://forum.obsidian.md/t/obsidian-for-windows-1-6-5-installer-increased-in-size-from-79-mb-to-236-mb/84322
- S59 https://forum.obsidian.md/t/excessive-ram-usage/65789
- S60 https://forum.obsidian.md/t/renderer-exits-and-window-turns-black-while-indexing-large-markdown-files-obsidian-crash/115709
- S61 https://obsidian.md/changelog/2026-09-15-desktop-v1.14.2/
- S62 https://obsidian.md/changelog/
- S63 https://filepilot.tech (https://filepilot.tech/pricing)
- S64 https://news.ycombinator.com/item?id=43091466
- S65 https://filepilot.tech/starlog
- S66 https://www.ghacks.net/2018/02/22/how-to-open-gigabyte-sized-text-files-on-windows/
- S67 https://news.ycombinator.com/item?id=47500494
- S69 https://forum.obsidian.md/t/slow-start-even-with-all-plugins-disabled/95347
- S70 https://forum.sublimetext.com/t/after-recent-update-i-see-license-upgrade-required/57924
- S71 https://blog.logrocket.com/native-alternatives-vscode
- S72 https://bugs.kde.org/show_bug.cgi?id=514195
- S73 https://www.g2.com/products/ultraedit/pricing
- S74 https://andrewlock.net/windows-explorer-replacement-filepilot-is-awesome
- S76 https://www.github.com/rizonesoft/Notepad3/blob/master/Readme.txt
- S77 https://alternativeto.net/software/cudatext/reviews/
- S78 https://alternativeto.net/software/baretail/
- S79 https://github.com/LogExperts/LogExpert/issues?q=is%3Aissue+large+file
- S80 https://help.emeditor.com/en/features/huge_file.html
