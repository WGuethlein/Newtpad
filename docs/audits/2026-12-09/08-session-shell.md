# 08 — Session, tabs, windows, frame loop (bug hunt)

Auditor slice 08. Read-only on `src/`. Evidence comes from reading the code, from throwaway `odin test`
cases compiled from a scratch copy of the tree
(`C:\Users\Wyatt\AppData\Local\Temp\newtpad-audit\08-session-shell\tree\src\program\zz_audit_test.odin`),
and from the HEAD debug exe's headless modes, each run with its own `NEWTPAD_SESSION_DIR`.

## Verdict

The session format, its atomic writes and the version ladder hold up. The bugs are in the **state
around** the session. **Known bug #3 has one root cause, verified:** `session_restore` adds every tab
but activates only one, so `App.mru` holds a single slot. Closing that tab empties the MRU, and
`app_close` then creates a new untitled tab even though other restored tabs are still open. That new
tab respawns every time you close it. HANDOFF §6bj found this exact behaviour, labelled it "an
artefact of the fixture", and wrote "every real tab has been activated by the path that opened it" —
which is false for restore. **Known bug #5 is two program-side defects layered together.** (1)
Tail-follow is keyed only on the caret sitting at EOF, never on the viewport, so scrolling to the
bottom with the wheel or scrollbar follows nothing. (2) Any change that falls back to `doc_reload`
leaves the caret at the old end, so follow stops for good after one reload. The same reload also wipes
the filter view, the find state and the bookmarks. Changes that fall back this way include a BOM, a
non-UTF-8 log, a non-append rewrite, or the open/stamp race. The frame loop and the watcher are not
the cause: the loop wakes at least once a second, and `GetFileAttributesExW` sees appends live (I
measured this). Tear-off windows have three real defects: they keep the single-instance mutex alive,
they ignore the user's settings, and they skip the GPU-lost save. Headless modes run: all 13 listed
pass, and none of them can see these bugs.

## Known-bug root causes

### Bug #3 — "opening a window with previously opened tabs creates a new, undeleteable tab" → 08-01

- **Mechanism:** `session.odin:701` calls `app_add` once per restored tab. `app_add` (`app.odin:220-232`)
  does not touch `mru`. Only one `app_activate` runs, at `session.odin:713`, so after restore
  `mru == [active]`. `app_close` (`app.odin:371-376`) closes the active tab, empties `mru`, and takes
  the `else` branch: `app_new_scratch`. That branch is meant for the last tab, but here N-1 restored
  tabs are still live. The new scratch is the only thing in `mru`, so closing it empties `mru` again
  and creates another one. `app_add` pops the trailing nil, so it even reuses the same slot.
- **Measured** (scratch `odin test` `audit_restore_close_respawns`, three restored clean tabs):
  `restore ok=true live=3 active=0 mru=[0]` → close active → `live=3 active=3 path="" mru=[3]` →
  close that → `live=3 active=3 path="" mru=[3]`. The untitled tab cannot be closed until you click
  one of the other restored tabs, which puts it into `mru`.
- **Exact repro:** Open three files and close Newtpad. Relaunch with no arguments. Without clicking any
  other tab, press Ctrl+W (or click the active tab's ×). An "untitled" tab appears. Ctrl+W on it
  brings it straight back.
- **Same shape, other routes:** `session_adopt_orphans` → `session_restore(a, d)` activates only the
  orphan's active tab (`mru` ≤ 2 entries). The `--detach` and command-line paths activate their single
  tab, which is correct.
- **Why the tests miss it:** `sessiontest` and `sessionlosstest` restore and then never close a tab.
  `teartest`, `tabseamtest` and `tabreordertest` build their fixtures by activating every tab by hand.
  `test_modes.odin:4853-4858` says so explicitly and calls the respawn "an artefact of the fixture".
- **Minimal fix:** Either (a) make `session_restore` append every restored slot to the end of
  `a.mru` (display order), or (b) have `app_close` fall back to the nearest live slot via
  `app_activate` (not a raw `a.active =`, or the lazy index never starts) before it creates a scratch.
  (a) is the narrower fix; (b) also protects any future path that `app_add`s without activating.
- **Failing test:** In `sessiontest`, after restoring the 2-tab session, `app_close(&b, b.active)` and
  assert `app_live_count == 1` and that no tab has `path == "" && pt.length == 0`. This fails today:
  the count is 2 and one tab is untitled.

### Bug #5 — "log refresh doesn't work; at the bottom new lines do not show" → 08-02, 08-03, 08-04, 08-10

The chain, in order:

1. **Poll and wake (clean).** The watcher worker stats each file every 1 s (`watch.odin:146-179`). The
   frame loop waits at most 1000 ms in `MsgWaitForMultipleObjectsEx`
   (`main.odin:419,429`; `window.odin:28-29`), so the loop runs even when the window is idle or
   unfocused. Worst-case latency is about 2 s.
2. **Stat (clean).** `file_stamp` uses `GetFileAttributesExW`. I checked it live: while a writer held
   the file open and flushed every 1.2 s, size and mtime updated on every poll (7→108→209→310 bytes).
   A held-open log writer is not the cause.
3. **Decision (`main.odin:1552-1561`).** Modified → banner only. Clean → `doc_absorb_append`;
   otherwise `doc_reload`. Absorb needs UTF-8 without a BOM, `pt.length == disk_stamp.size` and
   growth (`doc.odin:3470-3478`). The hint from the other slice is correct.
4. **Follow (`doc.odin:3491-3499`).** `at_end := doc.cursor >= doc.pt.length` is the **only**
   follow rule. The view moves only because the caret moved (`main.odin:1587-1589`). Being scrolled to
   the bottom with the caret anywhere else follows nothing → **08-02**.
5. **Fallback reload (`doc.odin:3521-3568`).** The caret is clamped to its **old** offset, so it is no
   longer at EOF and follow is lost for the rest of the session. `doc^ = fresh` also zeroes the filter
   view, the find state, the bookmarks, the table sort/filter, `h_scroll` and `gen` → **08-03**.
6. **Open/stamp race.** `doc_open` stamps the file **after** reading it, so a log that grows in that
   window gets a stamp larger than the buffer, absorb is refused, and a reload runs → **08-04**.

There is a manual `.Reload` command (`commands.odin:2217-2227`). It works on an unmodified file, but it
has the same caret-at-old-offset and state-wipe behaviour.

**Why `watchtest` and `diskstamptest` pass:** `watchtest` sets `doc.cursor = doc.pt.length` itself
(`test_modes.odin` ~10424, "pretend the caret was at EOF") and calls `doc_absorb_append` directly. It
never exercises the main-loop branch, the viewport, or what a reload does to an EOF caret or the
filter. Its reload case asserts only `cursor == 5`. `diskstamptest` covers stamp bookkeeping, not
following.

## Findings

| ID | Sev | Status | One line |
|---|---|---|---|
| 08-01 | HIGH | VERIFIED | Restored tabs never enter the MRU; closing the active one spawns an untitled tab that respawns on every close (bug #3) |
| 08-02 | HIGH | VERIFIED | Tail-follow is caret-only; a viewport scrolled to the bottom never follows a growing log (bug #5) |
| 08-03 | HIGH | VERIFIED | Any reload strands the caret at the old EOF, so follow is lost for good; it also wipes filter, find, bookmarks, sort/filter and `gen` |
| 08-04 | MEDIUM | VERIFIED | `doc_open`/`doc_reload` stamp after reading; a log that grows in between forces the reload path (feeds 08-03) |
| 08-05 | HIGH | VERIFIED (code + documented Win32 semantics; not run live) | A torn-off window holds the single-instance mutex open; after the main window closes, every launch just focuses the torn-off window and the main session is unreachable |
| 08-06 | MEDIUM | VERIFIED | Torn-off windows load settings, keys.txt and rules.txt from their per-window store, so they run on defaults |
| 08-07 | MEDIUM | VERIFIED (read) | Work that arrives without input (adopted orphan tabs, a torn-off handover) is not written to any store until the first input; the source was already deleted |
| 08-08 | MEDIUM | VERIFIED (read) | Tabs past the 64th are silently left out of `session_save`; their unsaved buffers are lost on hot exit |
| 08-09 | MEDIUM | VERIFIED (read) | The GPU-lost path saves only `if primary`, so a torn-off window's unsaved work is not saved there (and the dialog says so) |
| 08-10 | MEDIUM | VERIFIED (read) | Every watched-file change sets `session_dirty`, so a tailing log rewrites session.txt and every dirty buffer's backup about once a second |
| 08-11 | LOW | VERIFIED (read) | `--detach x y w h <path>` deletes `<path>` unconditionally, before checking that it is a handover |
| 08-12 | LOW | VERIFIED (read) | Handover files are never swept (the comment claims they are); a child that fails init strands a dirty tab's only copy in one |
| 08-13 | LOW | SUSPECTED | Open hand-off silently drops files: >16 per pump, >1024 bytes, extra argv; a bad argv path only goes to stderr |
| 08-14 | NIT | VERIFIED (read) | Stale tear-off comment; active index shifts after a malformed session line; enc/eol not range-checked from disk |

Still present from the 2026-08-04 audit (`02-doc-session.md`), so not new: backups keyed by display
position (`session.odin:380`, MEDIUM); a failed backup write silently downgrades the tab (`:378-384`,
HIGH); an orphan store whose `session.txt` reads but yields zero tabs is deleted with its backups
(`:271-275`, HIGH); `doc_reload_forced` zeroes `gen` (LOW — still true, measured `gen 1 -> 0`). The
earlier `06-ui-shell` CRITICAL (middle-click latch) **is fixed** (`window_clear_oneshot_presses`,
`window.odin:593`). So is the palette "Close Tab hits slot 0" HIGH (`command_needs_menu_target`,
`commands.odin:1324`). None of 08-01..08-14 is in the HANDOFF §5 register.

## Finding details

### 08-01 — MRU not seeded by restore → undeleteable untitled tab (HIGH, VERIFIED)
See the Bug #3 section above. `app.odin:371-376`, `session.odin:701,713`.

### 08-02 — Tail-follow ignores the viewport (HIGH, VERIFIED)
`doc.odin:3491-3499` decides follow from the caret alone. The only thing that moves the view afterwards
is `main.odin:1587` "caret moved on this tab". Common ways to be at the bottom without the caret at EOF
all fail to follow:
- dragging the scrollbar or wheeling to the end (the caret stays at 0 after an open);
- clicking on the last text line of a file that ends in `\n` (the caret is at `length-1` or earlier,
  not on the empty trailing line);
- a restored tab, whose caret is wherever it was last session while the file has grown since.

**Trigger:** open a 500-line log, drag the scrollbar to the bottom, then append lines → nothing
visible changes. **Fix:** decide `at_end` from the caret **or** from the viewport (`doc.top` at
`doc_max_top` for the pre-append length, the same producer the scroll clamp uses). When the view is
pinned, re-pin `doc.top` after the append. Handle the filter and table views explicitly. **Failing
test:** in `watchtest`, set `doc.top = doc_max_top(...)`, put the caret at 0, absorb an append, and
assert that the last line is inside `[top, top+rows)`.

### 08-03 — Reload strands the caret and wipes the view state (HIGH, VERIFIED)
`doc.odin:3526-3545` restores the caret by byte offset. A caret that was at EOF lands at the old EOF,
so `at_end` is false on every later append and follow is dead for the rest of the session. `doc^ =
fresh` (`:3536`) also zeroes everything `doc_view_capture` does not carry (`view.odin:28-36`), and
`doc_view_apply` clears the table sort and filter (`view.odin:54`).

Measured (scratch test `audit_reload_wipes`, caret at EOF, non-append rewrite):
`gen 1 -> 0`, `filter=false find.active=false query="" bookmarks=0`, `cursor=21 length=37 (caret
followed tail: false)`.

The reload branch is reached by:
- every change to a log with a BOM or a UTF-16/ANSI log (`doc.odin:3470`);
- any rewrite or rotation;
- 08-04.

So for those logs, Ctrl+L filtering collapses about once a second. **Fix:** in `doc_reload_forced`,
map "was at EOF" → "at new EOF". Carry the filter flag, the find query and its active state across
the rebuild, and keep `gen` (`doc.gen = old_gen`). Bookmarks can only be kept when the old bytes are a
prefix of the new ones. **Failing test:** the scratch `audit_reload_wipes` above, asserted instead of
printed.

### 08-04 — Open/stamp race forces the reload path (MEDIUM, VERIFIED)
`doc_open` reads or maps the file and then calls `plat.file_stamp(path)` at `doc.odin:2279`.
`doc_reload_forced:3553` does the same. If the writer appends in between, `disk_stamp.size >
pt.length` and absorb is refused (`:3476`), so the next change reloads (08-03). Measured by the scratch
test `audit_absorb_race`: `pt.length=9 stamp.size=18` → `absorb = false`. Each reload re-rolls the
race, so a log that is written to continuously can stay on the reload path. **Fix:** take the stamp
before the read and set `disk_stamp.size` to the byte count actually loaded (for UTF-8 without a BOM),
so the next poll absorbs exactly what was missed.

### 08-05 — Torn-off windows keep the instance mutex alive; the main session becomes unreachable (HIGH)
`main.odin:170`: `primary := plat.instance_claim() && !detach`. `instance_claim` runs first, so the
`--detach` child also `CreateMutexW`s `Local\NewtpadSingleInstance` and keeps the handle for its whole
life (`instance.odin:42-46`, never closed). A named mutex exists while any handle is open, and
`CreateMutexW` then reports `ERROR_ALREADY_EXISTS`.

**Trigger:**
1. Tear off a tab.
2. Close the main window.
3. Launch Newtpad from Start, the taskbar or Explorer.

`instance_claim` → false. `instance_send_open` → `FindWindowW(WINDOW_CLASS)` finds the **torn-off**
window (same class), which is focused and the launch exits. The main session's tabs cannot be reached
until every torn-off window is closed, and files opened from Explorer land in the torn-off window's
private store. While the main window is alive, `FindWindowW` can also pick a torn-off window (it
returns the first match in z-order), so an Explorer open can land in the wrong window.

**Fix:** `primary := !detach && plat.instance_claim()`, and give the primary's window a marker (a
window property, or a different class) that `instance_send_open` targets. **Test:** a headless
`instance_claim` sequence — claim in process A as detached, exit the primary, and assert a fresh claim
returns true. This needs a two-process harness. Status: the code path is unambiguous; I did not drive
it live because the GUI cannot be driven here.

### 08-06 — Torn-off windows run on default settings (MEDIUM, VERIFIED)
`settings_load`, `keymap_path` and `rules_path` all resolve through `session_dir()`, which a detached
process overrides to `windows\<pid>` (`session.odin:223-235,298-301`). Measured (scratch
`audit_window_store_settings`): primary store `theme="Light" font_size=21 gutter=true` → window store
`theme="Dark" font_size=16 gutter=false`. keys.txt and rules.txt also point into
`windows\<pid>\`. Settings changed in a torn-off window are written there and deleted when the store
is later adopted. **Fix:** settings, keymap and rules resolve through `session_root()`; only
session.txt, the backups and handovers use the per-window dir. **Failing test:** that scratch test,
asserted.

### 08-07 — Arrived work is not persisted until the first input (MEDIUM, VERIFIED by reading)
`session_dirty` starts false (`main.odin:371`) and is set only by input, open requests or the watcher
(`:440,453,1573`). Two cases follow:
- **Adoption.** `session_adopt_orphans` reads an orphan's backups into memory and then
  `dir_remove_all`s the orphan store (`session.odin:256,271-275`).
- **Tear-off.** `handover_read` deletes the handover before the child has written anything
  (`session.odin:162`).

In both cases the only copy of unsaved work is in RAM until the user touches something. A hard kill,
a power loss or a logoff in that window loses it. The crash handler covers only crashes. **Fix:** set
`session_dirty = true` (or save immediately) after a successful adoption or handover. **Test:** adopt
an orphan with one dirty backup, then without any input assert the root store's `session.txt` names
it.

### 08-08 — More than 64 tabs: the extras are silently not saved (MEDIUM, VERIFIED by reading)
`session.odin:369`: `if d == nil || ti >= MAX_SESSION_TABS {continue}`. Tab 65 and later get no line
and no backup. Closing the window is a hot exit with no prompt (`commands.odin` `.Exit` comment), so a
dirty or untitled buffer past the 64th tab is lost. **Fix:** raise the cap and key `used[]` off a
dynamic array, or at minimum refuse a hot exit and prompt for the overflow. **Test:** 70 untitled
dirty tabs → save → restore → assert 70.

### 08-09 — The GPU-lost save skips torn-off windows (MEDIUM, VERIFIED by reading)
`main.odin:1694`: `saved := primary && session_save(...)`. Every other save site uses `owns_store`
(`:1710,1720`). A torn-off window that loses its device exits without saving and tells the user so.
**Fix:** use `owns_store`.

### 08-10 — A tailing log forces a full session rewrite per change (MEDIUM, VERIFIED by reading)
`main.odin:1573` sets `session_dirty = true` for every watched change, including a clean absorb. Watcher
changes do not refresh `last_input`, so the 2 s debounce at `:1710` passes on the next frame.
`session_save` then re-collects and rewrites **every** dirty buffer's backup, up to 128 MB each, plus
session.txt — about once a second for as long as a log grows. **Fix:** do not dirty the session for a
clean-tab absorb, and skip a backup whose `revision` has not changed since the last write.

### 08-11 — `--detach` deletes an arbitrary path (LOW, VERIFIED by reading)
`main.odin:271` → `handover_read(path)` → `plat.file_delete(path)` at `session.odin:162`, before the
header is checked. `newtpad --detach 0 0 800 600 C:\any\file.txt` deletes that file. **Fix:** require
the path to sit in the session dir and to be named `handover-*`, and delete it only after the header
validates.

### 08-12 — Handover files are never swept (LOW, VERIFIED by reading)
The comment at `session.odin:112-115` says `session_sweep_tmp` sweeps leftover handovers. It only
deletes `session.txt.newtpad~` and `backups\backup-N.newtpad~` (`:327-337`). The parent closes the tab
as soon as `process_spawn` succeeds (`ui_tabs.odin:690-700`). If the child then fails `gfx_init`,
`text_init` or `quads_init` (`main.odin:183-202` return before `:271`), the dirty tab's only copy is a
handover file that nothing reads or cleans up.

### 08-13 — The open hand-off drops files silently (LOW, SUSPECTED)
- **The queue.** `window.odin:715` ignores a `WM_COPYDATA` payload over `OPEN_PATH_MAX` (1024) bytes or
  beyond `OPEN_QUEUE` (16) per pump, with no notice. Opening 20+ files at once from Explorer (one
  process each) could plausibly overflow one pump.
- **The command line.** `parse_args` (`main.odin:26-38`) takes only `args[1]`. On the primary path,
  a missing or directory argument goes only to `eprintfln` (`:297-299`), which is invisible in the
  release (GUI-subsystem) build. The hand-off path, by contrast, shows a notice for those
  (`app_consume_open_requests`).

To confirm: send 20 `WM_COPYDATA`s before one pump.

### 08-14 — Nits (VERIFIED by reading)
- `main.odin:153-156` still says a tear-off "refuses to tear off anything unsaved"; v0.41.0 removed
  that.
- `session_restore` `continue`s on a line with fewer than 6 fields **before** `ti += 1`
  (`session.odin:580`), so `active` points one tab late after a malformed line.
- `enc` (`:585`, handover `:175`) and `eol` (`:604`) are cast from disk without a range check. An
  out-of-range `enc` falls through `encode_from_utf8` to UTF-16BE output. Only a hand-edited or
  corrupt store can reach either.
- A CRLF-edited session.txt leaves `\r` on every path and drops every tab.

## Areas checked and clean (one line each)
- Session write atomicity and the version ladder: `file_write_atomic` everywhere, and the ladder is
  tested with spaced paths. `sessiontest` passes.
- Orphan liveness: lock-file test (`path.odin:271-306`) is sound against pid reuse.
- Watcher: active document is published first, gen-guarded, joins promptly. The loop wakes ≤1 s when idle.
- Updater: check-only, no download or exec, constant URL. The exit-join stall is already self-documented in
  `update.odin:42-60`.
- Close-while-dragging: `tab_detach` re-resolves the slot and refuses nil and empty scratch tabs.
- Headless modes (HEAD exe, private session dirs): `sessiontest`, `sessionlosstest <file>`,
  `teartest`, `tabseamtest`, `tabreordertest`, `taborder`, `watchtest`, `diskstamptest`,
  `bookmarktest`, `historytest`, `pressroutetest`, `surfacetest`, `keytest` all print `all ok`.

## Not covered
`key_route` (§6cz) beyond the `pressroutetest`/`keytest` run; tab-overflow geometry beyond the
`tabseamtest` run; live idle-CPU measurement; anything that needs real GUI input (tear-off gesture,
two-process instance races). Bug #4 (locking: a mapped file over 16 MB blocks truncation and
rotation until a change is seen, and `doc_reload` re-maps it) belongs to slice 06 and is only noted.
