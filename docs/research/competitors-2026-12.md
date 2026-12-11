# Competitors, December 2026: where Newtpad stands

Date: 2026-12-10. Newtpad v0.115.0. This updates `docs/audits/2026-12-09/02-competitors.md`
(written at v0.91.0). That audit ranked features to add. Since then, Newtpad has shipped many of
them: context menus on every surface, filter context lines, content-based file type, tail-follow,
field wrap, and Obsidian parity. This document does not repeat the deep dives (B1–B6) in that audit.
It asks a different question: where does Newtpad stand against the field today?

**Method.**

- **Half 1:** I built Newtpad and drove it through its live driver. The driver ran hidden, in
  namespace `comp`, with a scratch session directory. I measured performance with `bigfileperf` on a
  `build.bat release tests` exe.
- **Half 2:** All competitor facts come from documentation, release pages, published tests and user
  threads. Each fact has a source number `[Sn]` from the list at the end. I did not download, install
  or run any third-party program. **UNVERIFIED** marks a fact that I could not find in a source. "rep."
  means "reported by a user, not published by the vendor".
- **Half 3:** The matrix and the judgements.

---

## Half 1 — What Newtpad is today

### 1.1 What I did with the driver

I started one hidden driven instance with five files:

- a `.txt` file;
- a `.md` file (headings, a list, a table, a callout, a Python fence);
- a `.csv` file (with a quoted comma);
- a one-line `.json` file;
- a 200 MB log (`newtpad mkfixture big.log 200 log`: 2,026,826 lines).

I used tabs, find, replace, Ctrl+L filter, Alt+X context, Ctrl+Alt+Z field wrap, Ctrl+M preview and
split, Ctrl+T table, the Ctrl+P palette, right-click menus, File Type…, Settings and the theme. Then I
stopped the instance and started it again to test session restore. I took screenshots from the
driver. They are in the scratch directory and are not committed.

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
6. **Notice overlaps the status label.** A notice from a previous tab ("NO PREVIEW FOR PLAIN TEXT")
   was drawn over the "Markdown Split" view label. The driver's frozen virtual clock kept the notice up
   longer than a real one would stay. But while a notice shows, it overlaps the label.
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
8.8-severity remote code bug (CVE-2026-20841, fixed February 2026) [S7]. It has no regex, filter or
tail. Users complain about bloat, AI and trust. Lon.tv measured ~87 MB of RAM against ~1.7 MB for a
retro clone [S9]. The HN thread on Markdown (353 points) mostly asks for "plain text, no feature
creep", "no AI, no account", instant start and low memory [S10].

**Notepad++.** The default free alternative. It uses Scintilla and a dense Win32 UI. View > Monitoring
gives `tail -f`, but blocks editing while it runs [S14]. To filter lines you need Mark plus "remove
unmarked lines", or a plugin. Markdown preview needs a plugin. Its hard ceiling is about 2 GB [S13].
Its update channel was hijacked from June 2025 and this was disclosed in February 2026 [S15]. Some
users now distrust it for that reason [S10].

**Notepad3 and Notepad4.** Small Scintilla notepads with a classic Win32 UI. Notepad3 has PCRE2
regex, encryption and a file-change watcher [S17]. Notepad4 has CommonMark and GFM highlighting, but
no preview [S18]. Neither has a log filter or tail.

**Sublime Text 4.** A native, fast, commercial editor. It is the model for Newtpad's palette. Users
complain about the "Upgrade Required" licence nag [S70]. Markdown preview, tail and filter need
packages. Large-file reports are old and mixed [S21].

**VS Code as a notepad.** It has everything through extensions. Its Markdown preview is built in. Its
weight is the complaint: ~322 MB idle [S12], 600 MB on projects [S71]. Above 20 MB it turns off syntax
colour, by design [S22].

**EmEditor.** The strongest direct rival for huge files and logs. It claims 16 TB [S24]. It has Filter
(Pro), CSV mode, the Large File Controller, and from v26.3–26.4 an editable "Fast View" with `/tail`
[S27]. It is a classic Win32 UI with many toolbars. It costs $45–60 a year. The lifetime licence ended
in 2024 (`docs/product-model.md`). Free covers personal use only and has no Filter [S25]. Markdown
preview through a plugin is UNVERIFIED.

**UltraEdit.** An enterprise editor with a dense ribbon UI and a subscription [S28]. It has a live
GFM Markdown preview and opens files of 10 GB and more [S29]. Version 2026.0 added an AI chat [S30].
Users complain about the price and about auto-renewal [S73].

**CudaText, Kate, Textadept.** Free and alive. CudaText is Sublime-like and starts fast [S31]. Users
praise its responsive developer and dislike the UI [S77]. Kate on Windows has a Markdown preview
plugin. Its bug tracker shows freezes on 1–4.5 GB files [S34][S35][S72]. Textadept is minimal and
scripted in Lua. It "can still chug" on long lines [S37]. None of the three is aimed at logs.

**Zed.** A GPU-rendered Rust code editor. It has been stable on Windows since October 2025 and
reached 1.0 in April 2026 [S38][S39]. Reported: 400 MB installed and 213 MB idle. Users say it feels
"more akin to a video game than a native win32 process", and Alt-key menus do not work [S41]. It is
fast, but it is an IDE, not a notepad.

**klogg (and glogg).** The reference GUI log viewer. Users call it the "best GUI option" for
multi-GB logs [S67]. It has a filtered pane under the main view, highlighter sets, follow mode and
>2 G lines [S42]. It is read-only. No stable release since 2022. Open issues include regex crashes
[S44]. glogg is dead [S45].

**BareTail and SnakeTail.** Tail tools. BareTail is a 220 KB exe from 2006 with coloured line
rules. Filter-tail is in the paid Pro [S46][S47]. SnakeTail follows rotating logs and Event Logs and
is still maintained [S48]. Both are viewers only.

**LogExpert.** The most active free log tool: v1.50.0 in October 2026. It has tail, a filter tab,
highlighting, columnizers and plugins [S49][S50]. It needs .NET 10. Users praise filtering the tail
in real time [S78]. They complain about slow loading of large files and a memory leak [S79]. A
third-party test timed its search on 1.7 GB at more than 4 minutes [S51].

**Large Text File Viewer and V File Viewer.** LTFV is a dead 572 KB freeware viewer with no UTF-8
support [S52]. V is a $20 file manager with a fast viewer for 100 GB files, a grep and a tail [S53].

**Typora.** A $14.99 Electron editor that hides the Markdown syntax [S54]. It refuses files above about
2 MB [S55].

**Obsidian.** A free Electron app for notes in a "vault". It renders callouts, wikilinks, math and
Mermaid, and Newtpad matches its reading view on purpose (§6dr–§6dv). It needs 250–700 MB of RAM
[S59] and crashes on Markdown files of a few MB [S60]. Since 1.14.2 (September 2026, early access) it
can open a loose `.md` file from outside a vault [S61].

**File Pilot.** Not an editor. It is the model: a handmade C file manager, 2.46 MB, with a command
palette and rebindable hotkeys [S63]. Its HN launch got 331 points. Users praised the speed, the size
and the dark UI. They complained that it is closed source, about the price and about missing previews
[S64][S74]. It is still in beta (v0.8.5) and is free until v1 [S65].
