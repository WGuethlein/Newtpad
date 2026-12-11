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
