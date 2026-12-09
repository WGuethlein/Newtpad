# Audit 2026-12-09: merged report (Newtpad v0.91.0, commit 47bd825)

This file merges reports [01](01-vision.md) to [14](14-verification.md). It adds no new findings. Every line traces to one of those reports.
Report [14](14-verification.md) is the independent check. Where 14 changed a severity or narrowed a claim, this file uses the 14 version and says so.
Where two reports disagree, this file shows both and marks the row CONFLICT.

How to read the words in this file:

- **Severity.** CRITICAL means data loss or a crash on a common path. HIGH means wrong behavior that a user will meet. Then MEDIUM, LOW and NIT.
- **Evidence.** "Probe" means 14 ran product code in a scratch test. "Code trace" means a person traced the code path and ran nothing. "Ran product exe" means a headless mode of the debug exe.
- **Size.** Small means about a day or less. Medium means a few days. Large means a week or more. The size comes from the report where it gave one. Otherwise it is an estimate of this merge, marked "(est.)".
- **Skipped by 14.** 14 did not check 08-01, MD-01, MD-02 and MD-03. A fix branch was in progress. They keep the severity from their own reports.

---

## 1. Summary

1. Newtpad v0.91.0 works as a daily-use editor. The release exe is 1.45 MB, and the feature set is wider than the first V1 plan ([01](01-vision.md)).
2. The audit found 153 findings with IDs: 3 CRITICAL, 30 HIGH, 56 MEDIUM, 53 LOW and 11 NIT. These use the severities after 14's changes (see the counting note in section 4).
3. Report 14 re-derived all 29 CRITICAL and HIGH findings in reports 04 to 13. It confirmed 26, lowered 3 (T-03, TS-04, CRASH-02) and refuted none.
4. The worst risks are silent data loss. Clicking a cell in the CSV grid can delete the rest of a row ([T-01](11-table-ui.md)). A file that another program grows can be spliced into old text ([06-01](06-platform.md)). Unwrap on a CRLF file crashes the app ([07-04](07-doc-editing.md)).
5. GitHub issue #1 most likely comes from a use-after-free of a closed tab ([CRASH-01](13-crash-issue.md)). 14 confirmed the use-after-free in code. Nobody has proved that it caused issue #1. The `.dmp` file on the other machine can settle this.
6. All seven known bugs now have a root cause with file and line. None of them comes from the language.
7. Three headline sales claims are false today: "never locks your file", "a live log tails itself", and "works by what the file is". They match known bugs 4, 5 and 6 ([01](01-vision.md)).
8. Nothing on the commerce and distribution path moved since the 2026-08-04 audit. There is no signing, no licence code, no landing page and no installer test.
9. On the language question, the answer is: stay on Odin, with mitigations. Confidence is about 80% ([03](03-language.md)).
10. The test suite is mostly real. `odin test` passes 238 base tests and 20 ui tests, and 110 headless runs are all green ([12](12-test-suite.md)).
11. But 7 of 19 deliberate one-line breaks of important rules did not turn the suite red. Whole areas have no test: outside writers on an open file, tab-close activation, and the drawn gutter.
12. The code layers are clean. The debt sits in a 41,137-line test file, three very long procedures, a frame prelude written twice, and one real memory leak in the watcher thread ([04](04-code-quality.md)).
13. The recommended order of work is in section 10. Data loss and crashes come first, then the known bugs, then the test gaps, then features. The owner decides this order.

---

## 2. The seven known bugs

Notes:

- Batch 1 is bugs 2, 3 and 7-preview. It is in progress on branch `fix/known-bugs-1`.
- Batch 2 is bugs 1, 5, 6 and 7-filter, plus the Reflow CRLF crash [07-04](07-doc-editing.md).
- Bug 4 is a separate design ("index and read on demand"). The owner approved it. It uses no memory mapping.
- 14 says [MD-04](10-markdown.md) should ride with the MD-01 fix, because the wrong click position only shows once dragging works.

| # | Bug | Root cause (file:line) | Verified how | Fix size | Batch |
|---|---|---|---|---|---|
| 1 | Line numbers: gutter missing at top, text shifts, text draws over numbers when scrolled right | (a) `doc.odin:5390` tests `exact && ln >= 1`, but `doc_line_no_at` is 0-based. At the top of the file no number is drawn, and every other number is one too low. (c) The cover strip at `main.odin:2463-2466` is `TEXT_MARGIN_X` wide, not `TEXT_MARGIN_X + GUTTER_W`. (b) The shift is by design (56 px), and (a) makes it look like a bug. Also [07-03](07-doc-editing.md): new tabs get no numbers. | Probe through the real `doc_draw` on an offscreen D3D11 device. 14 re-ran it: 0 lit gutter pixels at top=0, 1403 at top=line 2, 5558 vs 1403 with H_SCROLL=4. | Small for the fix. The seam test is extra work (medium, est.) | Batch 2 |
| 2 | GitHub issue #1: ACCESS_VIOLATION at `0x7ff7a2bbc234` | Fault in `read_rec` (`piecetable.odin:238`) from a wheel scroll (`main.odin:1516`). `doc` is read at `main.odin:460`. `tabs_hit_test` (`:713`) or `tab_detach` (`:724`) can free the active Document. The next re-read is `:1583`. | Resolved from the release exe by disassembly ([13](13-crash-issue.md)). 14 confirmed the use-after-free by code trace. The link to issue #1 is UNDETERMINED until the `.dmp` file is read. | Small: re-read `doc` after `:713` and `:727`. Medium for the class fix (defer the free to end of frame) | Batch 1 |
| 3 | Session restore: an extra tab that cannot be closed | `session.odin:701` adds every restored tab. `session.odin:713` activates only one. The MRU list then holds one slot. `app_close` (`app.odin:371-376`) finds it empty and makes a new untitled tab. That tab respawns on every close. ([08-01](08-session-shell.md)) | Measured in a scratch `odin test` by report 08. Skipped by 14. | Small | Batch 1 |
| 4 | Files are locked while open | Files of 16 MB or more stay mapped for the life of the tab (`file.odin:187-233`). The only detach call is `main.odin:1544`, and it runs after a change is seen. ([06-02](06-platform.md)) | Probe by 14 on product `doc_open` (17 MB file). `TRUNCATE_EXISTING` fails with error 1224. Append, replace-by-rename and delete succeed. See the narrowing below. | Large | Separate design |
| 5 | Log refresh and tail-follow do not work | Follow tests only "caret at end of file" (`doc.odin:3491-3495`), not the view. A reload clamps the old caret and zeroes find and filter (`doc.odin:3521-3546`). Find and filter restart on every append (`find.odin:615-620`). The file stamp is taken after the read (`doc.odin:2279`, `:3553`). ([08-02](08-session-shell.md), [08-03](08-session-shell.md), [06-03](06-platform.md), [06-04](06-platform.md), [09-02](09-find-filter-highlight.md), [09-03](09-find-filter-highlight.md)) | 14 probed 09-02 and 09-03. 14 traced 08-02 and 08-03 in code. Report 06 measured the stamp race (2 of 300 opens). The watcher and the stamp are not the cause. | Medium | Batch 2 |
| 6 | Features keyed on file extension | `highlight_lexer_for(path)` (`highlight.odin:367-376`) reads only the path. Table view uses `doc_is_tabular` (`doc.odin:455-456`). Five extension tables exist. There is no per-document type and no override. ([05](05-base.md), [09](09-find-filter-highlight.md), [11](11-table-ui.md)) | Read in code by three reports. No probe. Not an item in 14. | Medium | Batch 2 |
| 7a | Cannot copy from the markdown preview | Drag select dies on frame 2. The read-only swallow zeroes `window.mouse_down` (`main.odin:1176-1180`) and `md_sel_drag` is not a latch. Select All + Copy also drops content past about 256 blocks: `md_sel_text` never bumps `md_layout_pass` (`markdown.odin:5238-5256`). Ctrl+C after a bare click shows a false "too large" error (`commands.odin:1612`). Clicks map to the wrong glyph in lists, quotes and fences (`markdown.odin:5470`). ([MD-01](10-markdown.md), [MD-02](10-markdown.md), [MD-03](10-markdown.md), [MD-04](10-markdown.md)) | Report 10: two-frame model and scratch probes. 14 confirmed MD-04 by code trace and skipped the other three. | Small for MD-01, MD-02 (one line), MD-03 and MD-04 | Batch 1 |
| 7b | Cannot copy from the Ctrl+L filter view | The filter view has no selection model. Every press calls `find_filter_click` (`find.odin:1991-2001`), which leaves the view. Ctrl+C copies the hidden document selection. ([09](09-find-filter-highlight.md), section "#7 filter half") | Code trace by report 09. Not an item in 14. | Medium (est.). The report says "not a one-liner". The owner must decide if single click stays "jump to line" | Batch 2 |

Narrowing by 14 for bug 4:

- Report 06 said other programs cannot truncate or rewrite the file. 14 confirms this only for in-place rewriters (`CREATE_ALWAYS`, `TRUNCATE_EXISTING`, copytruncate log rotation, `Set-Content`).
- Rename-replace and delete work on Windows 11. They also change the file stamp, so detach then runs.
- Only files of 16 MB or more on fixed drives map. 14 did not prove that this is the whole of bug 4. If locks happen on small files, the next suspect is [06-07](06-platform.md): small-file reads open without `FILE_SHARE_DELETE`.

CONFLICT on bug 4: [01](01-vision.md) (GAP-01) says a rotate, delete or replace attempt fails with `ERROR_USER_MAPPED_FILE`. [06](06-platform.md) measured, and 14 confirmed, that delete, rename and replace succeed. Use the 06 and 14 version.

Other notes on the seven bugs:

- Bug 2: 13 resolved the address with a base of `0x7ff7a2b80000`. The first guess in an earlier attempt used the installed exe, which is a different binary. [03](03-language.md) says: if the crash is a use-after-free, count it as an eleventh memory-safety incident. It does not change the language verdict.
- Bug 5: [06](06-platform.md) suspects that the real case is "scrolled to bottom, caret elsewhere". It asks the owner to confirm.
- Bug 7 in the table grid: [T-07](11-table-ui.md) says nothing can be copied from the grid. The same family, not on the owner's list.
- Link click in table view ("links do not open"): [11](11-table-ui.md) did not find a root cause. `gridlinktest` is green. The leading idea is that a plain click starts a cell edit. Status: SUSPECTED.

---

## 3. All CRITICAL and HIGH findings

Order: severity first. Inside a severity, rows that corrupt or lose data come first. Then wrong behavior. Then the test and vision gaps.
"Carried" means the finding is from the 2026-08-04 audit and 14 confirmed it is still in the code (or the reporting slice did).

### 3.1 CRITICAL

| ID | Verified severity | Description | Evidence | Merged duplicates | New or carried |
|---|---|---|---|---|---|
| [T-01](11-table-ui.md) | CRITICAL (confirmed) | CSV grid. The cell value and the cell byte range come from two different quote parsers. Click a cell in `5" pipe,steel,3` and click away: the line becomes `"5"" pipe"` and `steel,3` is gone. Column 1 is refused. | Probe on real Document (14) | Shares the commit path with T-02. T-08 raises the cost (no undo in grid) | New |
| [07-04](07-doc-editing.md) | CRITICAL (confirmed) | Unwrap or Reflow with no selection on a CRLF file stops the app: `make` with length -1 at `reflow.odin:226`. The release exe traps too. Unsaved edits since the last backup are lost. | Probe on product `doc_reflow` (14). LF control case passes | Same CRLF family as 07-05 and 05-06 | New |
| [CRASH-01](13-crash-issue.md) | CRITICAL (confirmed; link to issue #1 UNDETERMINED) | Use-after-free of the active Document after a tab close or tear-off in the same frame. Later code reads and writes the freed box (`doc.top`, `doc.h_scroll`). This can corrupt other objects. | Code trace (14) | CRASH-09 (same class, other lines) | New |
| [Carried: css `url(`](05-base.md) | CRITICAL (2026-08-04 rating; 14 did not re-rate) | `css_format` has no `url(` handling. Minified `url(http://...)` is refused. Multi-line input becomes `url(http: //...)` and later `b:hover` becomes `b: hover`. `url(data:...;base64,...)` is split at `;`. | Probe (14) | — | Carried |
| [Carried: three August CRITICALs](01-vision.md) | CRITICAL (2026-08-04 rating; not re-checked by 14) | [01](01-vision.md) lists three as still open: a faulted mapped save writes zeros, Ctrl+S overwrites an externally changed file, and the uncapped detach copy. 01 spot-checked only the Ctrl+S one (nothing on the save path reads `disk_changed`). | 01 grep and read, one of three | See CONFLICT below | Carried |

CONFLICT on the faulted mapped save: [01](01-vision.md) lists it as an open August CRITICAL. [06-06](06-platform.md) rates the same area MEDIUM and says the frequency is low on plain NTFS. This file shows both. Nobody re-derived the August rating.

### 3.2 HIGH

| ID | Verified severity | Description | Evidence | Merged duplicates | New or carried |
|---|---|---|---|---|---|
| [06-01](06-platform.md) | HIGH (confirmed; 14 says "arguably CRITICAL") | An outside program rewrites an open UTF-8 file and makes it larger. Newtpad treats it as an append. The tab shows old text plus the tail of the new file, not marked modified. A later save writes the mix. Cause: `doc_absorb_append` (`doc.odin:3466-3506`) never checks the old bytes. | Probe: `alpha\ngamma\n` becomes `alpha\ngamma\namma\n` (14) | — | New |
| [T-02](11-table-ui.md) | HIGH (confirmed) | CSV grid. A click-away commits even when nothing was typed. It marks the file modified, strips quotes (`"b"` becomes `b`), and drops the opening quote of a multi-line quoted field. | Probe on real Document (14) | T-01 (commit path) | New |
| [T-03](11-table-ui.md) | HIGH. Reported CRITICAL. 14 lowered it. | A filter with no sort leaves row offsets stale after a cell edit (`table.odin:2432`). The draw and the editor read the same stale offsets, so edits land on the row shown. The damage is a corrupt view: fragment rows, a hidden last row. 14 calls it visible, not silent. The one-line fix stands. | Probe on real Document (14) | — | Carried (Aug CRITICAL) |
| [05-03](05-base.md) | HIGH (confirmed) | `xml_format` ends `<!...>` and `<?...?>` at the first `>`. A DOCTYPE with an internal subset loses `]>`. `<?php echo "a>b"; ?>` is cut. The command reports `[FORMATTED]`. Undoable. | Probe (14) | 05-07 (empty elements), carried "text outside root deleted" | New |
| [05-01](05-base.md) | HIGH (confirmed) | `css_format` adds a space after every colon inside parentheses. `li:not(:last-child)` becomes `li:not(: last-child)`. The rule stops working in browsers. | Probe (14) | 05-08 (SCSS `#{}`) | New |
| [05-02](05-base.md) | HIGH (confirmed) | `.sass` files go to `css_format`. The file collapses onto one line. Reported as `[FORMATTED]`. | Probe and trace (14) | — | New |
| [07-05](07-doc-editing.md) | HIGH (confirmed) | Reflow on a CRLF file writes bare LF terminators. Probe: 3 CRLF and 4 bare LF. Save does not fix it. | Probe (14) | 05-06 (Format Document emits LF), 07-07 (index half) | New |
| [05-04](05-base.md) | HIGH (confirmed) | Encoding sniff reads only 4 KB. A Windows-1252 file that is ASCII for 4 KB opens as UTF-8. Text shows wrong glyphs. Copy and Cut refuse any selection with those bytes. Byte 0xE9 at offset 4500 gives `.UTF8`. At offset 100 it gives `.CP1252`. | Probe and trace (14) | 06-10 (Copy fails silently), clipboard comment `clipboard.odin:18-24` | New |
| [Carried: failed backup write](08-session-shell.md) | HIGH (2026-08-04 rating; 14 confirmed present) | A failed backup write silently downgrades the tab (`session.odin:378-384`). No note to the user. | Code trace (14) | — | Carried |
| [Carried: orphan store deleted](08-session-shell.md) | HIGH (2026-08-04 rating; 14 confirmed present) | An orphan store whose `session.txt` reads but yields zero tabs is deleted with its backups (`session.odin:271-275`). | Code trace (14) | 08-07 (work not saved until first input) is a MEDIUM next to it | Carried |
| [Carried: clipboard stops at NUL](06-platform.md) | HIGH (2026-08-04 rating; 14 confirmed present) | Clipboard text stops at the first NUL (`clipboard.odin:29-31`). Cut then deletes the whole selection. The rest survives only in undo. | Code trace (14) | — | Carried |
| [MD-02](10-markdown.md) | HIGH (reported; skipped by 14) | Preview Select All + Copy drops content past about 256 blocks. `ok = true`, so no error shows. 128 of 250 blank-separated paragraphs are copied. One-line fix verified in scratch. | Scratch probe by report 10 | TS-13 (copy tested through a twin) | New |
| [09-01](09-find-filter-highlight.md) | HIGH (confirmed) | Regex runs over 256 KB blocks, not lines. `^ERROR` finds 1 of 2. `ERROR$` finds 0 of 1. `ERROR.*` is one match to the end of the block. Replace All can rewrite a whole block (undoable). | Ran product exe (14) | 09-05, 09-06 (same regex path) | New |
| [08-05](08-session-shell.md) | HIGH (confirmed) | A torn-off window keeps the single-instance mutex. After the main window closes, every launch focuses the torn-off window. The main session cannot be reached. | Code trace (14). Not run live | 08-06, 08-09 (other tear-off defects, MEDIUM) | New |
| [08-01](08-session-shell.md) | HIGH (reported; skipped by 14) | Restored tabs never enter the MRU. Closing the active tab makes an untitled tab that respawns. This is known bug 3. | Measured in scratch `odin test` (08) | TS-07, TS-08 (test gaps) | New |
| [06-02](06-platform.md) | HIGH (confirmed, narrowed) | Files of 16 MB or more stay mapped. Other programs cannot truncate or rewrite in place (error 1224). Delete and rename work. Reload and restore map again. This is known bug 4. | Probe (14) | TS-01, 12's bug-4 row, GAP-01 | New |
| [08-02](08-session-shell.md) | HIGH (confirmed) | Tail-follow depends on the caret only. A view scrolled to the bottom never follows. | Code trace (14) | 06-04, 09-04 | New |
| [08-03](08-session-shell.md) | HIGH (confirmed) | Any reload leaves the caret at the old end, so follow is lost. It also zeroes filter, find, bookmarks, sort and `gen`. Measured: `gen 1 -> 0`. | Code trace (14) | 06-04, 09-04 (find half) | New |
| [09-02](09-find-filter-highlight.md) | HIGH (confirmed) | Find bar open and caret at end of file: every log append re-selects the first match and scrolls to the top. | Probe (14) | 09-03 (same restart) | New |
| [09-03](09-find-filter-highlight.md) | HIGH (confirmed) | Filter view on a growing file: every append resets `filter_top` to 0 and clears `filter_lines`. The "flickers unfiltered over 256 KB" half was not run by 14. | Probe (14) | 09-02 | New |
| [07-01](07-doc-editing.md) | HIGH (confirmed) | Gutter draws nothing when line 0 is visible, and every number is one too low. This is known bug 1(a). | Probe through real `doc_draw` (14) | TS-03, 04's bug-1 notes | New |
| [07-02](07-doc-editing.md) | HIGH (confirmed) | The cover strip covers the margin only. Text scrolled sideways draws over the line numbers. Known bug 1(c). | Probe and trace (14) | TS-03 | New |
| [07-03](07-doc-editing.md) | HIGH (confirmed) | Gutter is blank forever on a new or empty tab. A small document that grows past 128 KB by editing loses numbers below that point. | Probe (14) | — | New |
| [07-06](07-doc-editing.md) | HIGH (confirmed) | Wrap row stepping drops the hanging indent. 119 of 136 rows disagree. Wheel scroll and Down arrow leave the drawn row grid. | Probe (14) | — | New |
| [MD-01](10-markdown.md) | HIGH (reported; skipped by 14) | Preview drag select dies on frame 2. This is the root cause of bug 7 (preview half). It has been broken since v0.62.0. | Code trace and two-frame model (10) | MD-03, TS-13 | New |
| [MD-04](10-markdown.md) | HIGH (confirmed) | Preview click mapping ignores the block indent. A click in a list, quote or fence lands 3 to 9 characters to the right. | Code trace (14). Registered | — | Carried (Aug, registered) |
| [U-04](11-table-ui.md) | HIGH (confirmed) | The palette offers tab-menu and filter-menu commands with no target tab. At startup, "Close Other Tabs" closes everything except slot 0. A second "Close Tab" row closes slot 0. Unsaved tabs still prompt. | Code trace (14) | CONFLICT with [08](08-session-shell.md), see below | Carried (Aug HIGH, half fixed) |
| [Carried: lex index dies on edit](05-base.md) | HIGH (2026-08-04 rating; 14 confirmed present) | One edit kills the lex-state index (`lex_index.odin:162-171`). 14 adds: "permanently" is too strong, but in practice the index stays dead for that tab. | Code trace (14). Registered | 09's registered item | Carried |
| [Carried: word navigation](05-base.md) | HIGH (2026-08-04 rating; 14 confirmed present) | Word navigation is uncapped and reads one byte at a time (`base/words.odin:43-63`). | Code trace (14) | — | Carried |
| [Carried: html_format](05-base.md) | HIGH (2026-08-04 rating; 14 confirmed present) | `html_format` refuses every page with a void element (`<meta>`, `<br>`). | Probe (14) | — | Carried |
| [Carried: set line ending copy](07-doc-editing.md) | HIGH (2026-08-04 rating; 14 confirmed present) | `doc_set_line_ending` collects the whole buffer with no cap (`doc.odin:3394`). | Code trace (14) | 07-07 | Carried |
| [Carried: no GPU fallback](06-platform.md) | HIGH (2026-08-04 rating; 14 confirmed present) | D3D11 starts with `.HARDWARE` only and has no WARP fallback (`gfx.odin:113`). The release exe exits silently on failure. | Code trace (14) | — | Carried |
| [GAP-01](01-vision.md) | HIGH (not re-checked by 14) | The headline sales claims 2 and 3 ("never locks", "tails itself") are known bugs 4 and 5. | 01 read and grep | 06-02, 08-02 | New |
| [GAP-02](01-vision.md) | HIGH (not re-checked by 14) | File type comes from the extension only, with no manual override. This is bug 6. | 01 read and grep | 09-12 | New |
| [GAP-09](01-vision.md) | HIGH (not re-checked by 14) | Commerce and distribution are unchanged since 2026-08-04. The planned launch date has passed. | 01 read | — | Carried |
| [TS-01](12-test-suite.md) | HIGH (confirmed; evidence weaker than stated) | No test acts on an open file from outside. 14 says sabotage S19 was close to a no-op. The missing test is the real evidence. | Code trace (14) | 06-02, bug 4 | New |
| [TS-02](12-test-suite.md) | HIGH (confirmed) | The CRLF-Enter guard prints FAIL but does not count. It lives in a two-argument mode with no exit-code verdict. | Code trace (14) | — | New |
| [TS-03](12-test-suite.md) | HIGH (confirmed) | No test calls `doc_draw`. 07-01 is live while every mode is green. | Code trace and 07-01 probe (14) | 07-01, 07-02 | New |

CONFLICT on [U-04](11-table-ui.md):

- [08](08-session-shell.md) says the palette "Close Tab hits slot 0" HIGH from August is fixed through `command_needs_menu_target`.
- [11](11-table-ui.md) says the fix covers only the keymap route. The palette route is open.
- 14 checked: U-04 is right, and 08's "fixed" is wrong.

Lowered by 14 (not in the HIGH table above):

- [TS-04](12-test-suite.md): reported HIGH, now MEDIUM. The test gap is real, but product code is correct (`push_undo` clears redo).
- [CRASH-02](13-crash-issue.md): reported HIGH, now MEDIUM. It hurts triage, not users.

---

## 4. MEDIUM findings

Counting note for the totals in the summary:

- Counts use IDs in reports 01 to 13 with 14's severities.
- They include T-03, MD-04 and the other items that 14 marks as carried or registered.
- The "Carried" rows in section 3 have no ID. They are not in the counts.
- [GAP-04](01-vision.md) is "LOW / MEDIUM" in its report. It is counted as LOW.
- [09](09-find-filter-highlight.md) says "LOW 4" in its text but lists 5 LOW rows. This file uses the table: 5.
- Report 02 gives no severities.

Total by verified severity: **CRITICAL 3, HIGH 30, MEDIUM 56, LOW 53, NIT 11.**

### 4.1 MEDIUM table

| Subsystem | ID | One line |
|---|---|---|
| Document and editing | [07-07](07-doc-editing.md) | `doc_set_line_ending` indexes the unconverted original. Line count is 4 instead of 14. The gutter goes blank. |
| Document and editing | [07-08](07-doc-editing.md) | A wrapped line longer than `WRAP_START_CAP` uses a made-up start. The caret row is wrong. |
| Document and editing | [07-10](07-doc-editing.md) | Copy and Cut read the whole selection with no cap. SUSPECTED. A fault gives zeros on the clipboard and deletes the text. |
| Base: formatters, encoding, lexers | [05-05](05-base.md) | The YAML lexer treats `\r` as content. 11 of 19 probe lines differ on CRLF. |
| Base: formatters, encoding, lexers | [05-06](05-base.md) | Format Document puts LF into a CRLF document. The line ending state still says CRLF. |
| Base: formatters, encoding, lexers | [05-07](05-base.md) | `xml_format` adds whitespace to empty elements. `<name></name>` changes meaning. |
| Base: formatters, encoding, lexers | [05-08](05-base.md) | SCSS `#{...}` is formatted as nested blocks. The output is a different stylesheet. |
| Platform and file IO | [06-03](06-platform.md) | The file stamp is taken after the read. Appended bytes are missed (2 of 300 opens). |
| Platform and file IO | [06-04](06-platform.md) | The reload path never follows the tail (BOM, UTF-16, CP1252 logs). |
| Platform and file IO | [06-05](06-platform.md) | Symlinks: the watcher never sees a change. A symlinked settings file loads as empty. Save replaces the link. |
| Platform and file IO | [06-06](06-platform.md) | A fault in mapped memory during save writes zero pages and reports success. See the CONFLICT in section 3.1. |
| Platform and file IO | [06-11](06-platform.md) | SUSPECTED. On exFAT or FAT32 fixed drives, Newtpad's own mapping may block its save. |
| Session, windows, frame loop | [08-04](08-session-shell.md) | The open and reload stamp race forces the reload path. Same root as 06-03. |
| Session, windows, frame loop | [08-06](08-session-shell.md) | Torn-off windows load settings, keys and rules from their own store, so they run on defaults. |
| Session, windows, frame loop | [08-07](08-session-shell.md) | Adopted or handed-over work is not written to any store until the first input. |
| Session, windows, frame loop | [08-08](08-session-shell.md) | Tabs past the 64th are not saved. Their unsaved text is lost on hot exit. |
| Session, windows, frame loop | [08-09](08-session-shell.md) | The GPU-lost save skips torn-off windows. |
| Session, windows, frame loop | [08-10](08-session-shell.md) | A growing log rewrites the session and every dirty backup about once a second. |
| Find, filter, colour | [09-04](09-find-filter-highlight.md) | Any non-append disk change closes the find bar and drops the query and filter. |
| Find, filter, colour | [09-05](09-find-filter-highlight.md) | A zero-width regex match ends the block. `b*` misses `bbb`. |
| Find, filter, colour | [09-06](09-find-filter-highlight.md) | Regex `.` splits a UTF-8 character. Replace can write invalid UTF-8. |
| Find, filter, colour | [09-07](09-find-filter-highlight.md) | The filter banner hides truncation at 100,000 matches. |
| Find, filter, colour | [09-08](09-find-filter-highlight.md) | The auto-select cap can select match 0 at the top when the caret is past 256 KB. |
| Find, filter, colour | [09-09](09-find-filter-highlight.md) | The filter view has no horizontal scroll and no wrap. The tail of a long line is unreadable. |
| Markdown | [MD-03](10-markdown.md) | Ctrl+C after a bare click in the preview shows a false "too large" error. Skipped by 14. |
| Markdown | [MD-05](10-markdown.md) | Heading level 6 is uppercased before parsing. Link URLs become uppercase. |
| Markdown | [MD-06](10-markdown.md) | Any fence line closes any open fence. A README that shows fences renders wrong. |
| Markdown | [MD-07](10-markdown.md) | Any line with two `\|` is a table row. Registered. |
| Table and chrome | [T-04](11-table-ui.md) | `.psv` and `;`-delimited files open as one column. |
| Table and chrome | [T-05](11-table-ui.md) | The column count comes from the first 500 lines. Wider later rows lose fields. |
| Table and chrome | [T-06](11-table-ui.md) | Numeric column titles (`name,2023,2024`) make the header a data row. |
| Table and chrome | [T-07](11-table-ui.md) | Nothing can be copied out of the grid. |
| Table and chrome | [T-08](11-table-ui.md) | Undo is refused in the grid. A cell edit, including a T-01 loss, cannot be undone there. |
| Test suite | [TS-04](12-test-suite.md) | (Lowered from HIGH by 14.) "A new edit clears redo" has no test. |
| Test suite | [TS-05](12-test-suite.md) | Part of `findtest` prints FAIL without counting. |
| Test suite | [TS-06](12-test-suite.md) | 20 session modes exit 0 when `NEWTPAD_SESSION_DIR` is unset. They run nothing. |
| Test suite | [TS-07](12-test-suite.md) | Session restore prints the active tab and never asserts it. |
| Test suite | [TS-08](12-test-suite.md) | Tab-close activation has no test. |
| Test suite | [TS-09](12-test-suite.md) | The save commit failure path has no test. |
| Test suite | [TS-10](12-test-suite.md) | Base piece-tree tests miss a broken subtree sum. |
| Crash and safety | [CRASH-02](13-crash-issue.md) | (Lowered from HIGH by 14.) Release crash reports cannot be resolved. No PDB, no module base. |
| Crash and safety | [CRASH-03](13-crash-issue.md) | The crash `.txt` has no exception parameters and no registers. |
| Crash and safety | [CRASH-04](13-crash-issue.md) | The breadcrumb log has 3 lines in 23 minutes in release. |
| Crash and safety | [CRASH-05](13-crash-issue.md) | The `.dmp` file is too large and may not be an accepted attachment type on GitHub (UNVERIFIED). |
| Crash and safety | [CRASH-06](13-crash-issue.md) | Privacy. The crash files carry the Windows user name, file paths and possibly document text. The dialog does not warn. |
| Crash and safety | [CRASH-07](13-crash-issue.md) | `crashtest` never tests the hot-exit save. Release builds compile it out. |
| Code quality | [04-01](04-code-quality.md) | The watcher thread leaks its temp allocator. Measured: 54 bytes per stat. About 63 MB per day with 6 tabs. |
| Code quality | [04-02](04-code-quality.md) | `test_mode_dispatch` is one 32,864-line procedure. Its 8 MB stack flag also ships in the release exe. |
| Code quality | [04-03](04-code-quality.md) | 14 product procedures are over 200 lines. `main` has 1,615. |
| Code quality | [04-04](04-code-quality.md) | The draw writes hit-test state. The frame prelude is written twice. |
| Code quality | [04-05](04-code-quality.md) | `build\newtpad.exe` is shared by debug and release. `install.ps1 -SkipBuild` can install a debug exe. |
| Language | [LANG-01](03-language.md) | The compiler is an unreproducible nightly, not the documented `dev-2026-07a`. |
| Language | [LANG-02](03-language.md) | The `core:text/regex` capture bug is not filed upstream. The workaround uses non-public VM internals. |
| Language | [LANG-04](03-language.md) | About 274 unchecked `make` calls on the temp allocator. Registered. |
| Vision | [GAP-03](01-vision.md) | 16 settings rows against a spec target of 13. Several are toggles instead of decisions. |
| Vision | [GAP-05](01-vision.md) | Markdown plus table code is 30% of the program. The constitution still says "Notepad-first". |

### 4.2 LOW and NIT: counts per report

Reports [02](02-competitors.md) and [14](14-verification.md) have no severity findings.

| Report | LOW | NIT |
|---|---|---|
| [01 vision](01-vision.md) | 5 (GAP-04 counted as LOW) | 0 |
| [03 language](03-language.md) | 5 | 0 |
| [04 code quality](04-code-quality.md) | 7 | 1 |
| [05 base](05-base.md) | 5 | 2 |
| [06 platform](06-platform.md) | 4 | 1 |
| [07 doc editing](07-doc-editing.md) | 1 | 0 |
| [08 session shell](08-session-shell.md) | 3 | 1 |
| [09 find filter highlight](09-find-filter-highlight.md) | 5 | 1 |
| [10 markdown](10-markdown.md) | 8 | 0 |
| [11 table and chrome](11-table-ui.md) | 5 | 3 |
| [12 test suite](12-test-suite.md) | 3 | 1 |
| [13 crash and issue](13-crash-issue.md) | 2 | 1 |
| **Total** | **53** | **11** |

---

## 5. Test suite

Source: [12](12-test-suite.md), with the 14 changes.

### 5.1 What is real

- `odin test src\base`: 238 of 238 pass. `odin test src\ui`: 20 of 20 pass.
- 110 headless runs (102 one-argument modes and 8 two-argument modes) show 0 red. Total time is about 40 seconds.
- 97 runs pass with a verdict line. 13 have no verdict by design.
- Performance gates (`mdperftest`, `colperftest`, `scrollperftest`) are inside the exit code.
- Sabotage works where tests exist. 12 of 19 one-line breaks turned the suite red. Some turned five modes red.
- `odin test src\program` already builds and links. It prints "No tests to run". The blockers are `os.exit` inside `mode_done` and mutable globals ([12](12-test-suite.md)). [03](03-language.md) found the same.
- [05](05-base.md) added a random model test for the piece tree (8 seeds times 20,000 operations). It found no content error, and a sabotage made it fail. It is in a scratch directory and not in the repo.

### 5.2 The seven sabotage survivors

| Sabotage | What was broken | Finding | Note |
|---|---|---|---|
| S19 | Mapped-open share mode set to READ only | [TS-01](12-test-suite.md) | 14: close to a no-op, because that handle closes right after mapping. The missing outside-writer test is the real gap. |
| S18 | Enter in a CRLF document writes bare LF | [TS-02](12-test-suite.md) | Check exists but prints only. |
| S06 | Gutter numbers hidden when line 1 is the top row | [TS-03](12-test-suite.md) | This is bug 1(a). |
| S15 | A new edit does not clear redo | [TS-04](12-test-suite.md) | 14 lowered it to MEDIUM. Product code is correct today. |
| S04 | Session restore activates the wrong tab | [TS-07](12-test-suite.md) | Bug 3 area. |
| S13 | Tab close activates the least recent tab | [TS-08](12-test-suite.md) | Bug 3 area. |
| S03 | A failed commit leaves a `.newtpad~` temp file | [TS-09](12-test-suite.md) | |

Related gaps:

- S01 (broken subtree sum in the piece tree) was caught by program modes but not by `odin test src\base` ([TS-10](12-test-suite.md)).
- [TS-05](12-test-suite.md), [TS-06](12-test-suite.md) and [TS-02](12-test-suite.md) are tests that cannot fail. They print FAIL, or skip silently, and exit 0.
- [05-15](05-base.md): `odin test src\base` prints leak warnings and still passes.
- Files with no test reference: `platform/instance.odin`, `fontpage.odin`, `perf.odin`, `dwrite.odin`.
- 14 notes that [12](12-test-suite.md) cites S19 as evidence for TS-01, and that this evidence is weak.

### 5.3 Top tests to add

Priority order, from [12](12-test-suite.md). Each test names the bug it would catch.

1. Outside-writer harness: open a small file and a 16 MB or larger file, then write, replace, truncate and delete from outside. (Bug 4, [TS-01](12-test-suite.md).)
2. Tail-follow end to end: a second thread appends through a held handle while the real watcher and a frame-merge procedure run. (Bug 5.)
3. Gutter draw seam: draw offscreen. Check that "1" appears at row 0, and that nothing draws left of the gutter edge when H_SCROLL is above 0. (Bug 1, [TS-03](12-test-suite.md).)
4. Piece tree against a plain byte model, with 10,000 random operations in `odin test`. Check `root.sub == length` after each ([TS-10](12-test-suite.md)).
5. Undo and redo model test with random edit, undo and redo ([TS-04](12-test-suite.md)).
6. Startup composition test: extract `app_startup`. Check tab count, active tab and that every tab can be closed. (Bug 3.)
7. CRLF, LF and mixed Enter, paste and block insert in a counted mode ([TS-02](12-test-suite.md)).
8. Encoding round trip with random code points through all five encodings.
9. CSV round trip with quotes, delimiters and newlines.
10. Lexer never-crash test with random and truncated bytes in every lexer.

Items 11 to 15 in [12](12-test-suite.md): a workflow test, tab close and MRU, save-commit failure, copy from every surface (bug 7), and a content-sniffed file type test (bug 6).

Tests named in other reports, which are not in the 12 list:

- One CSV test that checks both parsers agree on field count, and that an untouched commit leaves bytes identical ([T-01](11-table-ui.md), [T-02](11-table-ui.md)).
- A palette test that asserts no command is both `command_in_palette` and `command_needs_menu_target` ([U-04](11-table-ui.md)). It fails on 8 commands today.
- Absorb test with a changed prefix ([06-01](06-platform.md)).
- A reflow test run again with CRLF fixtures ([07-04](07-doc-editing.md)).
- Lexer LF and CRLF parity ([05-05](05-base.md)). Zero lexer tests contain `\r`.
- A frame-loop test for the stale `doc` pointer, under a poisoning allocator or `-sanitize:address` ([CRASH-01](13-crash-issue.md)).
- A watcher temp-arena bound ([04-01](04-code-quality.md)).
- A three-frame preview test, press then held then held ([MD-01](10-markdown.md)).

Test hygiene items: add one `check()` helper as the only way to print FAIL ([TS-05](12-test-suite.md)). Make guards exit with code 2 ([TS-06](12-test-suite.md)). Use per-run fixture directories ([TS-12](12-test-suite.md)). Make each rule's sabotage a standard step.

---

## 6. Code quality and structure

Source: [04](04-code-quality.md). The report says the code is "far more disciplined than its size suggests".

Good news in the report:

- No upward import. No Win32 or COM type above `platform`. Only 8 of 1,418 procedures are unreferenced.
- Most caps tell the caller that a cap fired. The command table is the single source of commands.
- The `doc_close` frees match every owning field of `Document`.
- Most widgets have one layout producer.

Size, for scale: 51,925 lines of product Odin (base 6,672, platform 6,835, program 38,107, ui 303, renderer 8). `test_modes.odin` adds 41,137 lines. CLAUDE.md says "about 11k".

Note on a small difference: [03](03-language.md) says "57k product lines". [01](01-vision.md) and [04](04-code-quality.md) say about 52k. The reports do not explain the gap.

### 6.1 Top structural debts and first step

| # | Debt | Why it ranks | First step that can ship alone |
|---|---|---|---|
| 1 | Watcher thread leaks its temp allocator ([04-01](04-code-quality.md)) | Certain, measured, a 10-minute fix | `defer free_all(context.temp_allocator)` in each loop turn of `watch_worker`, plus a test on `total_used` |
| 2 | Two hand-kept frame preludes and mutable layout globals ([04-04](04-code-quality.md)) | The gutter and wrap bugs come from here | One `frame_prepare(rc)` called by both the loop and `render_frame` |
| 3 | Stale exe in `build\` for debug and release ([04-05](04-code-quality.md)) | A debug build could reach the daily driver or a customer | Build release into `build\release\`. Make `install.ps1` refuse other builds |
| 4 | `test_mode_dispatch`, a 32,864-line procedure ([04-02](04-code-quality.md)) | Blocks `odin test`. Forced the 8 MB stack flag | Change it to a `[]Mode{name, proc}` table |
| 5 | God procedures: `main` (1,615 lines), `command_dispatch` (1,107), `render_frame` (658) ([04-03](04-code-quality.md)) | Every UI change lands there. 5 `ok` shadows in `main` | Move "events to commands" out of `main`. Split `command_dispatch` by context |
| 6 | Draw-written hit-test state, and pages with no layout procedure ([04-04](04-code-quality.md), [04-08](04-code-quality.md)) | Draw and hit-test divergence is the top bug class | `history_layout` and `menu_rows_fitting` as pure procedures used by both |
| 7 | No gate before release ([04-06](04-code-quality.md)) | `release.ps1` ignores push exit codes and runs no tests | `tools\sweep.ps1` that runs all modes and exits non-zero. `release.ps1` calls it |
| 8 | `Document` has 99 fields. `doc.odin` has 5,586 lines | `cursor` and `anchor` are written from 8 files | Move undo, status bar and line index to their own files. Then add `doc_set_selection` |
| 9 | HANDOFF.md has 9,438 lines. CLAUDE.md is stale | Decisions get quoted second-hand | Run a split script into `docs/log/`. Commit CLAUDE.md (see CONFLICT below) |
| 10 | Renderer extraction and duplicated shader code | Planned work. About 2 to 3 days | Move `quads.odin` first (304 lines, no DirectWrite) |

### 6.2 Other points from the code-quality report

- Renderer extraction: about 3.3k lines moved and about 700 reference sites, mostly renames ([04](04-code-quality.md)).
- `-vet` gives 36 diagnostics: 21 real and 15 false positives. `-strict-style` stops at two bare scope blocks ([04-13](04-code-quality.md); [03](03-language.md) LANG-06 counts the same 36).
- [04-07](04-code-quality.md) and [08-13](08-session-shell.md): the open hand-off drops paths over 1,024 bytes and the 17th file onward, and says nothing.
- [04-09](04-code-quality.md): table header hover and click disagree in the scrollbar lane. SUSPECTED.
- Dead code: 8 procedures. No TODO or FIXME in product code.

CONFLICT on CLAUDE.md:

- [04-10](04-code-quality.md) says CLAUDE.md is untracked (`.gitignore:18`).
- [01](01-vision.md) says `git ls-files CLAUDE.md` lists it, so it is tracked, and the HANDOFF warning that it has "no backup" is stale.
- Both are marked VERIFIED. 14 did not check. The owner can settle it with `git ls-files CLAUDE.md`.

CLAUDE.md statements that [01](01-vision.md) and [04](04-code-quality.md) both call wrong or stale:

- "About 11k lines". The code has about 52k.
- "Not one `\\?\` in the tree". `platform/path.odin` implements it. Small gaps remain in `keymap`, `rules`, `perf` and `diag`.
- "Notepad-first" scope. The product is now "the second window" ([GAP-05](01-vision.md)).
- "`#assert` on length" for the command table. The enumerated array enforces it without an `#assert`.
- The 5-second rebuild rule. It has not been measured since v0.17.0 ([GAP-04](01-vision.md)). [03](03-language.md) lists "about 5 s release" as VERIFIED in one table but says in its own "not covered" section that it did not run `build.bat`. Neither report measured it.

Other mismatch: [01](01-vision.md) says "72 palette-exposed" commands. [04](04-code-quality.md) says "72 appear in a menu row". The reports count different things and give the same number.

---

## 7. Language (Odin)

Source: [03](03-language.md).

**Verdict: stay on Odin, with mitigations. Confidence: about 80%.**

Reasons the report gives:

- About 5 months and 974 commits. One stdlib defect cost real time (`core:text/regex` capture renumbering). No compiler miscompile. One 26-line C shim.
- Type-check takes 0.21 s. Release build is about 5 s by HANDOFF figures (not re-measured, see section 6). Exe is about 1.4 MB.
- About 10 memory-safety bugs against well over 100 logic and test bugs. The report counts it as roughly ten to one. A borrow checker would have caught about half of the ten.
- A rewrite would cost 2 to 4 months and would throw away the sabotage record of the 41k-line harness.
- 14 confirms the issue #1 candidate (CRASH-01) is a use-after-free. [03](03-language.md) says to count that as an eleventh incident, not as a verdict change. The link to issue #1 is still UNDETERMINED.

What Odin costs, in the report's words: not the language itself, but "how it is being held". An unreproducible nightly, no sanitizer, no `-vet`, an unfiled upstream bug, and AI agents with false beliefs about Odin ([LANG-08](03-language.md)).

### 7.1 The three mitigations that matter

1. **Pin and check the compiler** ([LANG-01](03-language.md)). Use a tagged monthly release. Record the exact `odin version` string in one file. Make `build.bat` fail when it differs. Upgrade once a quarter on a branch.
2. **File the regex bug and add a canary test** ([LANG-02](03-language.md)). The write-up is ready in `docs/odin-regex-capture-bug.md`. The upstream `master` source still shows the loop (read through a summarizing fetch).
3. **Run the AddressSanitizer experiment** ([LANG-05](03-language.md)). `-sanitize:address` is accepted by the pinned compiler. Reintroduce the `key_route` use-after-free in a scratch worktree and see if it fires. If it does, add an ASan sweep of the headless modes to the pre-merge list.

The other five in the report: write `docs/odin-traps.md`, turn on `-vet-shadowing -vet-unused`, add a checked temp-`make` helper, try one `@(test)` in `src/program`, and keep C as a real fallback.

### 7.2 Triggers that should reopen the question

- A compiler miscompile in shipped code, or any wrong-code bug that takes more than a day to isolate.
- A compiler upgrade that costs more than two days, or two upgrades in a row that break the tree silently.
- The ASan sweep finds more than three new memory errors. Or issue #1 and a second field crash both come from use-after-free.
- A V1 requirement needs a library that Odin lacks and that cannot sit behind a C interface. Examples: grapheme segmentation and bidi, or a UI Automation provider.
- The principal author or the JangaFX sponsorship changes a lot, or monthly releases stop for a quarter.
- A measured test shows agents finish the same task faster or with fewer review rounds in C. The report suggests a port of `src/base/piecetable.odin` as the test.

The report gives three arguments against its own verdict: agents know Odin least, the memory-safety count is a floor, and Odin is pre-1.0 with one principal author. See [03](03-language.md).

---

## 8. Product vision gaps

Source: [01](01-vision.md). The report says the product is "ahead of its plan on features and four months behind it on everything a stranger with a credit card would touch first".

### 8.1 V1 gaps (ranked by the report)

| # | Gap | Source |
|---|---|---|
| 1 | The headline claims are not true on the owner's own machine: "never locks" and tail-follow. Includes the three August data-loss CRITICALs (see section 3.1). | [GAP-01](01-vision.md) |
| 2 | An unreproduced crash in the released build. Issue #1 has been open since 2026-09-09. | [13](13-crash-issue.md) |
| 3 | No commerce at all (see 8.2). | [GAP-09](01-vision.md) |
| 4 | Unsigned. Flagged by Defender. Installer never run. | [GAP-09](01-vision.md) |
| 5 | Files are known by extension only, with no manual override. | [GAP-02](01-vision.md) |
| 6 | Basic editor conventions are missing or broken: no right-click menu in the editor, no copy from filter view or preview, the gutter misdraws, session restore adds an unclosable tab. | [GAP-08](01-vision.md) |
| 7 | Verification debt on real pixels. The owed live passes only grew: the v0.60.0 pass (12 releases), the theme tuning pass, and the v0.91.0 preview at 1:1. | [01](01-vision.md) |
| 8 | The UI-spec gate has no finish line. "About 24 of 59 remain". "Identical to Obsidian" was asked again after the batch meant to deliver it. | [GAP-05](01-vision.md) |
| 9 | No measured proof of the speed claim. No benchmark for a 4 GB file against Notepad++, EmEditor or klogg. | [GAP-07](01-vision.md) |
| 10 | The constitution (CLAUDE.md) describes a different product. | [GAP-04](01-vision.md), [GAP-06](01-vision.md) |

### 8.2 Commerce and distribution items

All are unchanged since 2026-08-04 ([01](01-vision.md), table 2c).

| Item | State |
|---|---|
| Code signing | A stub. `release.ps1:46-58` prints "skipped" and signs nothing. Blocked on the owner buying a certificate. |
| Defender false-positive submission | Not done. Needs the owner's account. |
| SmartScreen reputation | The clock of 2 to 8 weeks has not started. It cannot be bought. |
| Installer | `installer/newtpad.iss` exists. Install, upgrade-over-running and uninstall were never executed (from docs). |
| Updater | Shipped. One HTTPS check, no download-and-run. |
| Crash reporting | Shipped. Issue #1 came through it. See [CRASH-02 to CRASH-07](13-crash-issue.md) for gaps. |
| Landing page, download page, published price | Missing. The market research proposed $39 launch and $49 standard, but this was not accepted on record. |
| Trial, offline licence key, storefront | Missing. No licence or trial code in `src/`. |
| Planned launch date | 2026-10-06. It passed two months ago. No commit after 2026-09-04. |
| Two live passes that gate the beta | Owed. |
| Release tooling | [04-05](04-code-quality.md) and [04-06](04-code-quality.md): stale-exe hazard and no test gate before release. |

### 8.3 Decisions for the owner that the vision report raises

- **Scope.** Is the Obsidian-grade preview for the buyer or for the owner? The market research ranks markdown as "supporting, not leading". Write a finite list of what "identical" means before the next batch ([GAP-05](01-vision.md)).
- **Plugin lock.** User-defined highlighting meets the lock "plugins post-V1". The report proposes this wording: "user-defined data is core and declarative; user-supplied code is the plugin system and stays post-V1". The owner decides.
- **Reformat.** Format JSON, CSS, XML and HTML shipped in V1 against a recorded V2 decision ([GAP-06](01-vision.md)).
- **Settings growth.** 16 rows against a target of 13. The owner's "customize everything" and Principle 3 ("fight options") cannot both be the rule ([GAP-03](01-vision.md)).
- **True selling point.** The idle-CPU claim is listed as "cannot claim", but the main loop blocks in `window_wait_message` (`main.odin:429`). The claim is true ([GAP-07](01-vision.md)).
- **Accessibility.** Not in V1 by decision. It was not re-decided.

---

## 9. Features from other apps

Source: [02](02-competitors.md). The "who has it" facts are mostly [RECALL] (from memory) in the report, except where it cites a URL. Costs are estimates from reading code, not from a spike.

### 9.1 Top 20 list (one line each)

| # | Feature | Cost | Note |
|---|---|---|---|
| 1 | Right-click menus on every surface | M | Owner asked. Every competitor has it. |
| 2 | Reliable tail-follow: stick to bottom, pause on scroll up, "following" chip | S-M | Bug 5. |
| 3 | Context lines around a filter hit | S-M | Owner asked. |
| 4 | Content-based type detection plus manual override, remembered per file | M | Bug 6. |
| 5 | Line-edit basics: duplicate, delete, join line, toggle comment, outdent | S | Only Move Line Up and Down exist today. |
| 6 | Trim trailing whitespace, tabs and spaces, case change | S | |
| 7 | User-defined colouring format (declarative file) | M | Owner asked. |
| 8 | Select next occurrence and mark all occurrences of the word | S for highlight, L for multi-cursor | |
| 9 | Show whitespace and line-end marks | S | |
| 10 | Matching bracket highlight and jump | S | |
| 11 | Find in all open tabs | M | |
| 12 | Paste as plain text and paste history | S | |
| 13 | Column statistics in the grid | M | Do not become a spreadsheet. |
| 14 | Persistent coloured line marks and filter by mark | M | Extends bookmarks. |
| 15 | Timestamp-aware log features (time range, jump to time) | L | Needs type detection first. |
| 16 | Split the same file in two views | L | Only if the filter context uses a split pane. |
| 17 | Recover list for sessions and snapshots | S | Hot exit exists. |
| 18 | Reopen closed tab and recent files | S | |
| 19 | View for binary-like files (show control characters) | M | |
| 20 | Compare two tabs (diff) | L | Out. Cut on 2026-08-04. Listed so it is not raised again. |

[02](02-competitors.md) also gives a separate ranked list of its own, with the Obsidian fidelity batch at 8 and the tab and recent-file items at 9.

### 9.2 Recommendations for the owner's requested features

| Request | Recommendation | Things to check first | Source |
|---|---|---|---|
| Right-click menus | Build editor first, then filter view, preview, gutter, table cell. Make every item an existing command. Use one `*_menu_items(ctx)` per surface. Keep the menu 100% Newtpad's own (no `IContextMenu`). Open on press. Keep the selection if the press is inside it. Add the Menu key and Shift+F10. | The menu system exists (`menu_open_ctx`, 3 callers today). One-shot presses are cleared at `main.odin:1015`, so a new reader must sit above that line. A right press outside an open menu does not close it ([U-02](11-table-ui.md)). Every menu-targeted command must go into `command_needs_menu_target`, and fix [U-04](11-table-ui.md) first. | [02 B1](02-competitors.md), [11](11-table-ui.md), [01](01-vision.md) |
| Surrounding lines in the filter view | Primary: inline context radius (grep -C style). Dimmed context lines, a `--` gap marker, a banner chip, and "Show Context Here" on right-click. Secondary: jump-and-return, so a click opens the line and Esc returns to the same filter position. A peek overlay is the smaller change. Do not build a klogg-style split now. | Do bug 7b first. The filter view has no selection model, and a click leaves the view. Inline expansion changes the `visible_next` filter branch, which every consumer uses. Re-entering the filter resets `filter_top`. | [02 B2](02-competitors.md), [09 feature input](09-find-filter-highlight.md), [01](01-vision.md) |
| Tail-follow | Derive "pinned" from the view, not the caret. Scrolling up un-pins. End or Ctrl+End pins. Show a `FOLLOWING` chip. Treat a shrink as a rotate. Poll the stamp at about 1 Hz. Prefer small private reads of the appended range over remapping. | Fix the root causes in section 2 (bug 5) first. Cover filter view, table view and background tabs. A background tab view does not follow today ([06](06-platform.md)). | [02 B3](02-competitors.md), [08](08-session-shell.md), [09](09-find-filter-highlight.md) |
| File type detection and override | Add a per-document file type, zero value = auto. One resolver reads override, then a cached sniff, then the extension. Fold the five extension tables into one `[File_Type]Type_Info` table. Add a "Set File Type" command and make the status bar language cell a picker. Save the type in `session.txt`. Sniff only when the extension says nothing (`.txt`, none, `.log.N`). Sniff once at open and never on edit. | `lex_index_valid` kills the index on a type change, so restart it. Tests assert today that `.txt` refuses the grid, so rewrite them on purpose. Do not widen the table gate before T-01 and T-02 are fixed. The learned table default must stay keyed on the extension. | [02 B4](02-competitors.md), [09](09-find-filter-highlight.md), [05](05-base.md), [11](11-table-ui.md) |
| User colouring rules | The reports agree on a declarative data file with theme role names, hot reload and no code. They disagree on the shape, see below. | Needs an owner decision on the plugin-lock wording. The hard part is resync after a jump into a 4 GB file. A user grammar must derive it from its comment and string rules, or it will mis-colour past 64 KiB. | [02 B5](02-competitors.md), [01 section 5](01-vision.md), [05](05-base.md) |
| Obsidian parity, remaining items | See 9.3. | Write the finite definition of "identical" first. | [02 B6](02-competitors.md), [10](10-markdown.md), [01](01-vision.md) |

CONFLICT on the shape of user colouring:

| Report | Proposal |
|---|---|
| [02](02-competitors.md) | A line-oriented `.syn` file in TOML style. Anchored regex rules, delimited regions, a level map, and sample lines checked at load. Uses the existing regex. |
| [01](01-vision.md) | A `languages\*.lang` file with extensions, optional first-line sniff, comment markers, string delimiters and keyword lists per role. No regex engine. It names a regex ceiling as a decision to put to the owner. |
| [05](05-base.md) | The cheapest path is data: a `Keyword_Set`-shaped table for the existing `lex_c` engine (keywords, types, comment markers, quotes). |

All three exclude a native-DLL lexer and Tree-sitter. 01 and 02 agree that a native lexer DLL is the wrong shape ("rule it out"). 02 allows regex rules. 01 says a regex-based design inherits TextMate expectations and costs per row on the frame path.

CONFLICT on right-click today:

- [02](02-competitors.md) says the editor, gutter, filter view, preview and table cell have no right-click.
- [01](01-vision.md), [09](09-find-filter-highlight.md), [10](10-markdown.md) and [11](11-table-ui.md) say the preview already has a context menu (`main.odin:995-999`). Three menus exist: tab, table header and preview.
- Use the 01, 09, 10 and 11 version.

### 9.3 Obsidian parity: remaining items

From [02 B6](02-competitors.md) (values read from the installed Obsidian stylesheet) and [10](10-markdown.md) (the parity inventory):

| Item | State today | Cost or note |
|---|---|---|
| Code token colours for fences (keyword `#fa99cd`, string `#44cf6e`, function `#e0de71`, number `#a882ff`, comment `#666666`, operator `#fb464c`, property `#53dfdd` in the dark theme) | Not mapped to Obsidian roles | The reports call this priority 1. |
| Fence language aliases: `js`, `ts` use the C lexer. `rust`, `golang`, `cmd`, `htm`, `python` get none | [MD-09](10-markdown.md) | Add aliases. Python has no lexer. |
| A generic fallback lexer so any fence gets strings, numbers and comments | Missing | Same piece of work as "more highlighting formats" ([01](01-vision.md)). |
| Callouts | Plain quote with literal `[!note]` | S-M. |
| `==highlight==`, `#tag` pills, footnotes, `%%comments%%` hiding | Raw text. Comments show and are copied ([MD-13](10-markdown.md)) | S-M each. |
| Wikilinks | Raw text | Reuses path-link code. |
| Embeds and images | Image renders as `!` plus a link ([MD-14](10-markdown.md)) | Large (image work). |
| Properties panel for front matter | A card, not Obsidian style | |
| Indent guides in nested lists | Not drawn | |
| Math and mermaid | Raw or mono block | Large. Render as source until an add-on exists. |
| Indented code (4 spaces) | Wrong: rendered as a paragraph ([10](10-markdown.md)) | |
| Fence close rule ([MD-06](10-markdown.md)), table false positives ([MD-07](10-markdown.md)), emphasis ([MD-10](10-markdown.md)), link title and parenthesis ([MD-08](10-markdown.md)) | Wrong output cases | Bounded fixes. |
| Bare URL linkify, reference links, inline HTML | Raw | |

Geometry (headings, lists, quotes, tables) was matched in v0.91.0. Nobody has seen it at 1:1 ([01](01-vision.md), HANDOFF 6de).

---

## 10. Recommended order of work

**This order is a recommendation. The owner accepts or changes it.** Item 1 and the batch definitions in section 2 come from the owner. Everything after item 1 is the proposal of this merge, built from the findings above.

Sizes use section 2's scale. "(est.)" means this merge estimated it.

1. **Batch 1 (in progress, branch `fix/known-bugs-1`): bugs 2, 3 and 7-preview.** CRASH-01 (re-read `doc` after `:713` and `:727`; the safer fix defers `free` to end of frame), [CRASH-09](13-crash-issue.md) (same class), 08-01, MD-01, MD-02, MD-03 and MD-04. Add the failing tests in section 5.3. Size: small to medium.
2. **Silent data-loss batch.** This is not a defined batch yet.
   - [06-01](06-platform.md): check the old tail and the file ID before absorbing. Small.
   - [T-01](11-table-ui.md), [T-02](11-table-ui.md), [T-03](11-table-ui.md) (one-line fix), [T-13](11-table-ui.md): one CSV parser. Skip the commit when nothing changed. Medium.
   - [T-08](11-table-ui.md): allow undo when no cell edit is open. Small.
   - [07-04](07-doc-editing.md) and [07-05](07-doc-editing.md): the Reflow CRLF crash. The owner put 07-04 in batch 2. This list suggests moving it here, because it is a crash. Small.
3. **Batch 2 (owner's definition): bugs 1, 5, 6 and 7-filter.** Add the 07-04 fix if it is not done in item 2.
   - Bug 1: [07-01](07-doc-editing.md), [07-02](07-doc-editing.md), [07-03](07-doc-editing.md) and the draw seam test. Small plus test.
   - Bug 5: [08-02](08-session-shell.md), [08-03](08-session-shell.md), [06-03](06-platform.md), [06-04](06-platform.md), [09-02](09-find-filter-highlight.md), [09-03](09-find-filter-highlight.md), [09-04](09-find-filter-highlight.md), [08-10](08-session-shell.md). Medium.
   - Bug 6: per-document type, sniff, "Set File Type", one table. Medium. Do it after T-01 and T-02.
   - Bug 7-filter: a filter-space selection. Medium (est.). The owner decides whether a single click stays "jump".
4. **Bug 4: "index and read on demand".** Separate design, owner-approved, no memory mapping. Large. Include the outside-writer harness ([TS-01](12-test-suite.md)) and decide about [06-07](06-platform.md) (`FILE_SHARE_DELETE` for small files) and [06-11](06-platform.md). [06-05](06-platform.md) (symlinks) fits the same area.
5. **Formatter and encoding corruption.** [05-01](05-base.md), [05-02](05-base.md), [05-03](05-base.md), the carried css `url(` and html void-element items, [05-06](05-base.md), [05-07](05-base.md), [05-08](05-base.md), [05-04](05-base.md) (validate the whole buffer under 16 MB). Small each, medium for 05-04. Add a rule to Format Document: no non-whitespace input byte may be lost ([05](05-base.md) suggests this backstop).
6. **Other HIGH behavior.**
   - [U-04](11-table-ui.md): one predicate for palette and keymap. Small. Do this before the context-menu work.
   - [09-01](09-find-filter-highlight.md): match regex per line. Medium. Do not just add `.Multiline`.
   - [07-06](07-doc-editing.md): wrap step fix. Small.
   - [08-05](08-session-shell.md): mutex claim order and a window marker. Small.
   - [08-06](08-session-shell.md), [08-07](08-session-shell.md), [08-08](08-session-shell.md), [08-09](08-session-shell.md). Small each.
   - Carried HIGH items: failed backup note, orphan store, clipboard NUL, lex index after edit, word navigation cap, WARP fallback. Small to medium (est.).
7. **Test gaps that hide bugs.** Items 3 to 10 of section 5.3, [TS-02](12-test-suite.md), [TS-05](12-test-suite.md), [TS-06](12-test-suite.md) (exit code 2), and the piece-tree model test from [05](05-base.md). Move `test_mode_dispatch` to a table ([04-02](04-code-quality.md)). Medium.
8. **Safety and tooling.**
   - [04-01](04-code-quality.md) (small), [04-05](04-code-quality.md) and [04-06](04-code-quality.md) (small to medium).
   - [LANG-01](03-language.md), [LANG-02](03-language.md), [LANG-05](03-language.md): pin the compiler, file the regex bug, run the ASan experiment.
   - Crash reporting: [CRASH-02](13-crash-issue.md) (PDB per tag, module base in the report), [CRASH-03](13-crash-issue.md), [CRASH-04](13-crash-issue.md), [CRASH-05](13-crash-issue.md), [CRASH-06](13-crash-issue.md), [CRASH-07](13-crash-issue.md). Medium.
   - Ask the owner to copy `crash-413204031.dmp` from the other machine. It settles whether CRASH-01 is issue #1.
9. **Structural debt.** Items 2, 5, 6 and 8 of section 6.1. Do the HANDOFF split and the CLAUDE.md fixes. Medium.
10. **Ship-readiness.** These need the owner. Buy a signing certificate. File the Defender submission. Run the installer. Decide the price. Build the landing page. Build the trial and licence key (large). Time the 5-second rebuild rule and measure the 4 GB open against competitors ([GAP-07](01-vision.md)). Start items that wait on the owner early, because the SmartScreen clock cannot be bought.
11. **Features, in this order.**
    - Editor context menu, then filter, gutter, preview and grid menus (medium).
    - Filter-view context lines and jump-and-return (small to medium; needs 3 and its selection model).
    - Line-edit basics and text tools: duplicate, delete, join, toggle comment, outdent, trim, case (small).
    - Show whitespace, bracket match, mark occurrences (small).
    - User-defined colouring (medium). Needs the owner's decision on shape and on the plugin-lock wording.
    - Obsidian parity items in 9.3. Needs the owner's finite definition first.
    - The rest of the top 20.

---

## 11. What the audit did not cover

### 11.1 By report

**[01 vision](01-vision.md)**

- No build, no headless modes, no timing. Performance numbers are copied from documents.
- Root causes of the seven bugs (only what bears on the vision).
- `docs/2026-07-25-forgotten-feature-audit.md` was read by heading. `docs/features.md` to line 130 plus headings.
- `docs/ui-spec/newtpad-ui-spec-v1.md`: sections 0, 11, 20 and 21 only. HTML mockups not opened.
- The open August CRITICAL and HIGH items: only the Ctrl+S one was spot-checked.
- Whether the two `Block_Extend_*` palette rows are still dead. The "cache with eviction" rule.
- Competitor state after 2026-08-04.

**[02 competitors](02-competitors.md)**

- Zed, CudaText, Notepad3 (apart from Notepad4), EditPad, LogExpert, SnakeTail, Tad, Typora and File Pilot were not fetched. Their details are from the demand corpus and memory.
- Kate's docs URL gave 404.
- klogg's click-to-jump and context-line options were not confirmed. Notepad++ Monitoring comes from forum summaries.
- Win11 Notepad, VS Code and Sublime menu items are from memory.
- Obsidian: no JavaScript behavior (callout folding, embeds), no plugins, no Prism language list.
- No Newtpad source changed or built. No headless modes run. No search-volume numbers. Costs are estimates.

**[03 language](03-language.md)**

- No `build.bat` run. Build time and exe size are HANDOFF figures.
- ASan was not shown to instrument the binary. It was not run on the headless modes.
- The 14 `-vet` shadowing hits were not read for live bugs.
- The Odin issue tracker was not read. The "still on master" claim rests on one summarized fetch.
- No Odin-specific LLM benchmark, contributor-concentration number or 1.0 timeline was found.
- Debugger experience (RAD Debugger, RemedyBG, OLS) is untested.
- The bug census is a keyword read of HANDOFF and commit messages (about plus or minus 30%).
- The August audit had no language slice.

**[04 code quality](04-code-quality.md)**

- No build and no headless mode. "VERIFIED" means read or the one scratch leak program.
- Caps marked "Not traced" were listed but not followed to user-visible behavior.
- Lexers beyond caps and resync copies, the test suite validity, and the seven bugs beyond structure.
- Duplicate detection used a 4-line text window and a manual review of top hits.

**[05 base](05-base.md)**

- Offsets above 4 GB were not run live (read only).
- Mapped originals that shrink, `sfnt.odin`, `json_format` beyond probes.
- 05-04 was not reproduced through the GUI or the exe.
- Lexer token-cap and state interaction was not run again. The August "checked and sound" was accepted.

**[06 platform](06-platform.md)**

- `text.odin`, `shape.odin`, `quads.odin`, `dwrite.odin`, `fontscan.odin` were not read line by line.
- `crash.odin` handler safety was left to report 13. `window.odin` was skimmed.
- Network shares (SMB) and exFAT behavior were not tested.
- `file_read_range` with 4 GB or more truncates a DWORD. Not reachable in practice.

**[07 doc editing](07-doc-editing.md)**

- The exit path and backup loss after the 07-04 trap.
- Column-edit undo atomicity beyond `blocktest`. Combining marks, surrogates and emoji at the caret. Undo memory growth.
- The cells-versus-bytes cap mismatch for multibyte lines (plausible, not probed).
- One probe (a 32 KB wrapped line walked row by row) ran past 500 s. It is unexplained and not a finding.

**[08 session shell](08-session-shell.md)**

- `key_route` beyond the two test modes. Tab-overflow geometry. Live idle CPU.
- Anything that needs real GUI input: the tear-off gesture and two-process races.

**[09 find, filter, colour](09-find-filter-highlight.md)**

- `src/base` lexers (report 05).
- Highlight window-edge and stale-span behavior beyond `doc_draw`'s bootstrap.
- Non-ASCII case folding. More than 4 GB (read only).
- A `findtest` timing gate failed once under machine load and passed on re-run. Report 09 treats it as environmental and not as a product bug.

**[10 markdown](10-markdown.md)**

- Scroll-sync accuracy beyond a green `splittest`.
- Main-thread cost of copying near 4 MB (suspected multi-second).
- Very long single lines in the preview. Table grid editing (report 11). `lex_markdown` (report 05). The live diagnostic run.
- No GUI was run.
- Process note: while patching a scratch copy, a relative path in PowerShell truncated `src\program\markdown.odin` to 0 bytes for about one minute. The agent restored it with `git checkout`. Another agent that ran `odin check` or `odin test` on `src/program` in that window may have seen a false failure. 14 reports that the tree was byte-identical to HEAD for its probes.

**[11 table and chrome](11-table-ui.md)**

- T-01 and T-02 were not run through a real Document in report 11. 14 did this.
- No GUI. T-09 and the "links do not open" report are not confirmed by eye.
- U-04 was read only (14 confirmed by code trace).
- `table_draw` header, arrow and chevron geometry and the summary row were skimmed.
- Filter dropdown speed at 100k values. Multi-GB grids. Pixel output of settings, font page, palette and menu draws.

**[12 test suite](12-test-suite.md)**

- Root causes of bugs 1, 3, 4, 5 and 7 beyond the test-gap analysis.
- No GUI input testing (the environment cannot inject it).
- `build.bat release` and the release harness were not built.
- 19 sabotages, not exhaustive over 102 modes. The coverage map is static, not line coverage.

**[13 crash and issue](13-crash-issue.md)**

- Issue #1's `.dmp`. It is on the other machine. So there is no register-level confirmation of CRASH-01.
- The two 0.31.0 `0xC000008C` crashes on this machine (old version, no matching exe).
- No build. No CRASH-01 regression test was written or run.
- Other stale-pointer captures in the frame loop beyond `doc` (for example `ed_right`).

**[14 verification](14-verification.md)**

- 08-01, MD-01, MD-02 and MD-03 (fix branch in progress). Report 04 has no CRITICAL or HIGH.
- It could not decide:
  - CRASH-01 as the cause of issue #1 (needs the `.dmp`).
  - The "flickers unfiltered over 256 KB" half of 09-03.
  - 08-05 live (needs a two-process mutex check).
  - Whether 06-02 is the whole of bug 4 (needs to know if locked files are 16 MB or larger).
- 14 did not build the main checkout and did not touch the running exe or `%APPDATA%\Newtpad`.

### 11.2 Notes from this merge

- 14 re-checked only CRITICAL and HIGH findings in reports 04 to 13. MEDIUM and lower items keep their own report's evidence level.
- [01](01-vision.md) HIGH items (GAP-01, 02, 09) and the August CRITICALs it lists are not in 14's scope.
- Report 02 has no severity ratings and no probe. Its feature costs are estimates.
- The 14 table lists "Not re-checked" for these carried items: `gfx_resize` order, backups keyed by display position, the 256 KB block allocation per keystroke and YAML resync cost, and the palette chord width cache.
- `SLICES.md` and `BRIEF.md` in the same directory are the assignment files. This merge did not use them as evidence.
