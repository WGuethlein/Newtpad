# Reported, not yet scheduled

Bugs Wyatt reports from daily use **between** live passes, and the audit findings that are still open.
A live-pass checklist covers one release; this file catches everything else, so a report made
mid-batch is not lost to a chat transcript.

The other two lists: [requested-features.md](requested-features.md) for what is owed or asked for, and
[features.md](features.md) for what already works.

**How to use it:** when a batch is being scoped, read this file. When an item ships, delete it from here
and record it in the HANDOFF entry instead. This file is a queue, not a history.

**Last verified 2026-12-18, at v0.142.0 (main `12ddb2a`).** Every item below was checked by reading the
code path it names, in that tree. Nothing was run. The file:line references are from that tree. Items
that were fixed or that name code that no longer exists were deleted; the hand-off report of that pass
lists each one with the commit or HANDOFF section that fixed it.

**Not in this file: the 2026-12-09 audit.** Its own index is
[audits/2026-12-09/README.md](audits/2026-12-09/README.md), and
[14-verification.md](audits/2026-12-09/14-verification.md) has a "Fix status" table. HANDOFF §6df–§6dj,
§6dq, §6dr and §6eb fixed most of its CRITICAL and HIGH items. The 2026-12-18 pass did not re-verify the
rest of that audit. Do that before you schedule work from it.

---

## The 2026-08-04 full-repo audit: what is still open

Six read-only passes over the tree, one per subsystem. The reports, with the mechanism, the failure
scenario and a fix sketch for each item, are in **[audits/2026-08-04/](audits/2026-08-04/)**. Their
line numbers are from August; use the ones below. **Read the report before you schedule an item.**

These came from reading, not from running, and no test observes them. Each fix needs a test that fails
without it.

Of the 8 CRITICAL and 22 HIGH items, these were closed after August: the mapped-save fault (§6dj
`dead2f4`, then no mapping at all, §6ea), the detach copy (obsolete: `doc_detach_mapping` is gone,
§6ea), `css_format` and `url(` (§6eb `c7b5780`), a filter with no sort (§6di `539fb66`), the lex index
after an edit (§6dq `52d56e4`), the preview hit-test indent (§6dr `a798556`), the palette's target
commands (§6dp `ddeca7c`), the palette's keyboard walk (§6cu `5622bb2`), the palette hover (§6ch
`96ec8b3`), context-menu arrows (§6dp), the five fixed on the day (§6cg, tests §6ci), and the last
CRITICAL item, `Ctrl+S` over a file another program changed (§6fe, v0.142.1). No CRITICAL item is open.

### HIGH

- **Save As onto the tab's own file under another spelling skips the changed-on-disk question.**
  `save_same_path` compares spellings (case and separators only), so an 8.3 short name, a symlink
  or junction, or a UNC path for a mapped drive names the same file as a different path: the stage
  in `save_request` does not run, and a file another program changed is overwritten with no
  question. Found by the §6fe review. A fix compares file IDs (`plat.file_stamp_id` on both paths)
  when the spellings differ. `commands.odin` `save_same_path`, `save_request`.
- **Word navigation is uncapped.** `pt_word_left` / `pt_word_right` call `class_at`, one `pt_read`
  per byte, with no cap, on the input thread. A 4 MB base64 line is one word, so one `Ctrl+→` freezes
  the window. `base/words.odin:43-63`, called from `doc.odin:6149,6154`.
  [01-buffer-core.md](audits/2026-08-04/01-buffer-core.md).
- **`doc_absorb_append` reads an unbounded tail.** The append is read into one allocation of
  `now.size - old` bytes, on the input thread. A log that grows by 1 GB between two polls asks for
  1 GB. `doc.odin:4951`. [02-doc-session.md](audits/2026-08-04/02-doc-session.md).
- **A failed backup write is silent.** When `file_write_atomic` fails, the tab gets no backup and
  no note, so on restore the tab reopens from disk without its unsaved edits. `session.odin:448-453`.
- **A BOM-less UTF-16 file gains a BOM on save.** `encoding_bom` ignores `add_bom` for UTF-16 LE and
  BE. `base/encoding.odin:423-428`.
- **An orphan window store is deleted with its backups** when its `session.txt` reads but no tab
  could be restored. `session.odin:279-280`.
- **The atomic commit ignores `FlushFileBuffers` and `CloseHandle`.** A failed flush still commits.
  `platform/file.odin:699-700`.
- **Line endings: LF / CRLF rewrite the whole buffer with no size cap.** `doc_set_line_ending` does
  `pt_collect` of the whole document on the input thread, from one click on the status bar.
  `doc.odin:4845-4868`, called from `commands.odin:3292,3294`.
- **`html_format` refuses most real HTML pages.** Void elements (`<meta>`, `<br>`, `<img>`) written
  without `/>` are read as open elements, so the extent scan never finds their end and the command
  refuses. `features.md` states this limit. `base/xml_format.odin:182`
  (`xml_elem_extent`; no void list), from `base/html_format.odin:119`.
  [04-markdown-table.md](audits/2026-08-04/04-markdown-table.md).
- **A Markdown table splits on an escaped pipe.** `\|` in a cell makes a phantom column. The
  escape-aware split exists, but only the HTML reader's shadow uses it (`esc = doc.html_out != nil`).
  `markdown.odin:860-867`.
- **Copying a preview table: a row whose FIRST cell is empty loses its leading tab**, so that row
  pastes one column to the left. The rest of this HIGH (a tab per span, not per column) was fixed in
  §6dz (`a137cd8`); this part is owed there. Now LOW. `markdown.odin:5075-5084`.
- **Copy truncates at the first NUL.** `clipboard_set_text` counts UTF-16 units up to the first 0, so
  a selection that holds a NUL byte copies only the part before it, and **Cut then deletes all of
  it**. `platform/clipboard.odin:58`, Cut at `commands.odin:2522`.
  [05-platform.md](audits/2026-08-04/05-platform.md).
- **The crash filter allocates and takes a lock before it saves the work.** Two `fmt.tprintf` calls
  (temp arena, so the heap) run before the minidump, and `base.log_error` takes `g_log.mu`, a
  non-recursive mutex, before `on_fatal`. A fault inside the logger or the heap can hang the filter
  before any tab is saved. `platform/crash.odin:259-272`.
- **No D3D11 hardware device: Newtpad exits with no message.** `gfx_init` asks only for `.HARDWARE`
  (no WARP fallback), and the failure goes to `eprintln`, which a GUI-subsystem release exe has no
  console for. `platform/gfx.odin:113`, `main.odin:244-247`.

### Worse than first recorded

1. **`base`'s own line scanners ignore a refused read.** `pt_line_start`, `pt_line_start_cap` and
   `pt_content_end_cap` drop `pt_read`'s return and never read `pt.fault`
   (`base/piecetable.odin:352,450,509`). The mapping is gone (§6ea), but the shape stays: when the
   file source refuses a read, `read_rec` fills zeros and raises `pt.fault`
   (`piecetable.odin:254-257`). For the rest of that frame `pt_line_start` can walk back to offset 0
   and `pt_content_end_cap` can stop at the first NUL and say `exact = true`. The frame's fault
   recovery runs after.
2. **The `\\?\` long-path debt grew.** These still open paths through `core:os` and not through
   `wide_path`: `keymap.odin:496,668-670`, `rules.odin:446,605-607`, `perf.odin:80`, and the log's
   roll and append in `diag.odin:93-96`.

---

## Found 2026-08-02 while testing the wrap indent: a find match that starts ON a wrap point

**Not reported from use; found by a fixture that landed on the boundary** (HANDOFF §6ce).

With word wrap on, `range_rects` (the one range-to-rects producer, shared by find and the word
highlight since §6ed) takes a match into a row when `starts[mi] <= end`, where `end` is the row's
break offset (`wordhi.odin:83`). A match that starts at exactly that byte is drawn on the next row,
because the break offset is also the next row's start. Today the next row is highlighted correctly,
and the row above also gets a 2 px sliver at its right end (the `max(ex - sx, 2)` at `wordhi.odin:102`).

**Narrow:** it needs a match that starts at the exact wrap point. **The fix is a bound:** for a wrapped
row that is not a line end, take a match only when its first byte is `< end`.

## Reported 2026-08-02: closing the last tab of one window among several

*"if an A instance only has one tab and another B instance is open... it should close A instance
instead of creating the unititled file"*

**Not yet investigated.** `app_close` ends with a fresh scratch when the strip is empty
(`app.odin:468`). That is right for the only window, and wrong when a second window exists.

Two things to settle first, because they are different questions:

- **Which windows count.** A second Newtpad is a separate process (§6bg), so "is another window open"
  is a question for the OS. The single-instance mutex says only whether a primary exists (§6eb moved
  torn-off windows off it); a "close me if I am not the last" rule needs to enumerate the windows.
- **What closing the window does to unsaved work.** Closing a window is a hot exit, not a prompt
  (§6bh), so "close A" must still write A's store. A torn-off window's store is adopted by the next
  primary; a primary that closes itself is a different case and needs checking.

Related: dragging the only tab of a window is refused (§6bo). If this rule lands, look at that refusal
again for the two-window case.

## Reported 2026-08-01: web links do not open from the CSV table view

*"web links highlight on click but dont open the default broswer tab on click"*, then: *"i'd always
tested it on the csv table view... it works in a regular text/json but not in table view."*

**Not reproduced. It waits for one observation from Wyatt.** `gridlinktest` (v0.59.0) is green: every
drawn underline and every glyph box of a link hit-tests, no link is clickable from another row, the
link text survives, and each link resolves to an http target. Everything from the pixel to
`plat.shell_open_url` is verified; the real click and the shell call are not.

Where it is now: the Ctrl+click path is `main.odin:1039` (`table_link_hit`, `table.odin:4082`). Since
§6ey every link click goes through `link_follow` (`links.odin:994`) and `link_net_route`. Since §6dw a
right-click on a cell link gives a context menu with **Open link** (`.Open_Link_At`), which is a second
way to test the same target. The 2026-12-09 audit (README, "SUSPECTED") adds one idea: a plain click
starts a cell edit.

**The question that splits it:** *when you Ctrl+click a link in the grid, does a dialog or notice
appear?* `link_follow` is loud on every failure path.

- **A message** → the click arrives, and the failure is in the resolve or in the shell call. The
  message names which.
- **Nothing** → the click never reached `link_follow`: look at `table_link_hit`'s band
  (`l.y - px` to `l.y - px + row_h`) against the underline the draw puts at `tl.y + sx(2)`, and at
  the cell-edit press path.

And does **right-click ▸ Open link** on the same cell work?

## Reported 2026-08-01: menu and Ctrl+F interactions feel awkward

*"there are a lot of interactions in and out of menus like Ctrl+F that are awkward but it's hard to
expalin these now."*

**Vague on purpose: he could not pin it down and said so.** The report is older than the Hearth find
card (§6ek), the new menus (§6ei), the focus regions (F6, §6ep) and the modal focus work (§6er), so
part of it can be gone. Ask him whether he still feels it before anyone looks.

Do not guess at a fix. It needs a session where he drives and says what he expects, or a live pass on
focus changes only: what has the keyboard after the find card opens and closes, after Esc, after a
menu opens over the find card, and what happens to the caret and the selection at each step.
CLAUDE.md's event rule is still only partly honored, so a structural cause is plausible.
