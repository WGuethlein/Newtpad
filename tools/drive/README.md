# tools/drive — drive a debug Newtpad from a shell

`newtpad drive` (debug builds only) runs a copy of Newtpad that takes its input
from a named pipe instead of the keyboard and mouse. `newtpad_drive.py` is the
client. Design: `docs/superpowers/specs/2026-12-09-live-driver-design.md`;
history and rationale: HANDOFF §6dg.

## What a driven instance will and will not do

- It never moves the real pointer, never takes focus or the foreground, and drops
  every real input that reaches its window (keys, mouse, wheel, activation, drops).
- It uses its own window class and single-instance mutex, so it cannot see or be
  seen by your Newtpad. A **second** driven launch in the same namespace exits 2
  ("already has a driven instance") instead of handing its file over.
- It refuses to start unless `NEWTPAD_SESSION_DIR` is set to a scratch directory —
  never the real store (`%APPDATA%\Newtpad`) or the install directory
  (`%LOCALAPPDATA%\Newtpad`), each checked both as the shell's known folder and as
  the environment variable, after expanding `..`, case and 8.3 short names.
- **Nothing reaches outside its window.** Every side channel is stubbed in the
  platform layer and *recorded* instead (see "Events"):
  - the **clipboard** is virtual (see below) — the real one is never opened;
  - every **modal dialog** (Open, Save As, the save/discard/reopen/encoding
    questions, error boxes, the update prompt) is answered by the dialog queue,
    or at once with its safe default;
  - **shell** launches (links, Reveal in Explorer, Open Logs/Themes Folder) open
    no browser or Explorer window;
  - the **network** (Check for Updates) gets a canned "up to date";
  - **child processes** are refused: dragging a tab out of the window (tear-off)
    is a recorded no-op until T6;
  - the crash box never appears (a crash just ends the process).

The client always runs a **copy** of `build\newtpad.exe` from
`%TEMP%\newtpad-drive\<ns>\bin` (so your `build.bat` is never blocked by a locked
exe), with no console, logging to `%TEMP%\newtpad-drive\<ns>\newtpad.log`. Files you
open are copied into `%TEMP%\newtpad-drive\<ns>\files` first, so originals are
never edited. It refuses any exe outside this repo's `build\`, and any exe whose PE
subsystem is not console (a release build has no driver).

```powershell
.\build.bat                                     # debug build; release has no driver
$D = "tools\drive\newtpad_drive.py"

python $D start --hidden --fresh notes.txt     # hidden: nothing on screen at all
python $D start --fresh notes.txt              # visible at 2560,32 (right monitor), never activated
python $D --ns other start --hidden            # a second, independent instance

python $D type "hello world"
python $D key ctrl+end
python $D key down --repeat 5
python $D type "Z" --shot C:\temp\z.png         # PNG of the very frame that drew the Z
python $D state                                 # everything
python $D state --sections doc,status
python $D shot C:\temp\frame.png                # the frame as presented
python $D shot C:\temp\tabs.png --region 0,0,400,40 --zoom 3

python $D clipboard set "pasted text"           # what a driven Ctrl+V pastes
python $D key ctrl+v
python $D clipboard get                         # what a driven Ctrl+C / Ctrl+X left
python $D dialog confirm_discard=discard        # answer the NEXT save/discard question
python $D dialog save_file=out.txt              # answer the next Save As (inside the instance's scratch only)
python $D dialog --clear
python $D clock 2100                            # advance the virtual clock (autosave fires)
python $D wait frames 3
python $D wait ms 500                           # real time; the virtual clock moves 500 too
python $D wait idle 10000                       # until workers are quiet (timeout ms)

python $D stop                                  # quit (hot-exits into the scratch session)
python $D stop --kill                           # terminate
python $D kill-all                              # every driven newtpad.exe under %TEMP%\newtpad-drive, nothing else
python $D list

python tools\drive\selftest.py                  # every check, ALL HIDDEN
python tools\drive\selftest.py --visible        # + the one check that shows a window
.\build\newtpad.exe drivetest                   # the in-process platform checks, hidden
.\build\newtpad.exe drivetest --visible         # + the shown-but-not-activated checks
```

**Both test runners are hidden by default.** `selftest.py --visible` adds the one
hidden-vs-visible pixel comparison, and `drivetest --visible` adds the checks that a
*shown* window is not activated; each shows a window at 2560,32 without activating
it. Only use them when the owner is not gaming on that monitor.

## Namespaces: `--ns` / `NEWTPAD_DRIVE_NS`

Every driven instance lives in a namespace `<ns>` (`[a-z0-9-]{1,32}`, default
`agent`). The namespace names the pipe `\\.\pipe\newtpad-drive-<ns>`, the window
class, the mutex, and the scratch directory `%TEMP%\newtpad-drive\<ns>`. Pass it as
`--ns <ns>` **before** the subcommand (`python $D --ns other state`), or set
`NEWTPAD_DRIVE_NS` once for a shell. Two namespaces are fully independent; one
namespace holds one instance (a second `start` refuses while the first lives).

## Commands and replies

Chords are `ctrl+`/`shift+`/`alt+` plus a key name from keymap.odin's `key_names`
(case-insensitive: `a`..`z`, `0`..`9`, `f1`..`f12`, `enter`, `esc`, `tab`,
`backspace`, `del`, `home`, `end`, `pgup`, `pgdn`, `left`/`right`/`up`/`down`,
`space`, ...). Note `del`, `esc`, `pgup` and `pgdn` -- `delete`, `escape`,
`pageup` and `pagedown` are refused as `bad_chord`. Bare `F10` and `alt+space`
are refused: they would open a modal system-menu loop.

Every command prints one JSON reply. Errors are `{"ok":false,"error":{"code":...}}`
and exit 1. Requests are one JSON line per connection. Each request and reply is
appended to `<session>\drive\transcript.jsonl`.

The pipe has one instance. A client that connects and sends no complete line within
**5 s** is dropped (`hello` reports `stalled_clients`), so a stuck client cannot hold
everyone else off. A client that cannot get the pipe for its 10 s connect window
fails with **`pipe busy`** (another client is mid-command); one that finds no pipe
at all fails with `no driver on ...`.

### `state`

Sections: `window, tabs, doc, overlay, status, notice, settings, jobs, filter`. Values
come from the producers the frame itself uses. Notes:

- `filter` is the filter view's own state: `owns` (the list owns the view),
  `list_has_keys`, `rows`, `top_ri`/`top_off`, `gen`, the `banner` text and its band
  (`banner_y`, `banner_h`); `sel` = `live, focus, all, anchor, caret, anchor_line,
  caret_line, caret_col, lo, hi`, the `text` Ctrl+C would copy (first 4 KiB; `truncated`
  says when there is more), its `copy` result and `lines`; and `return` = the Ctrl+L
  place (`valid, pending, top_line`). The `doc` section's caret is the HIDDEN document
  caret while the list owns the view.

- `doc.caret.line` / `doc.anchor.line` are `null` past 4 MiB into the file (the
  status bar's cap); never 0.
- `status.cells` are the status bar's cell labels with their padding trimmed: the bar
  pads labels to fixed widths so numbers do not jitter, and the dump strips that.
  Compare with whitespace normalised (`" ".join(s.split())`).
- `window.w/h` are client pixels. **`--size W,H` is at 96 DPI**: `window_create`
  scales it by the DPI of the monitor the window is *placed* on (`--pos`, default
  2560,32 — hidden or not, a window has its monitor's DPI) and clamps it to that
  monitor's work area. So a screenshot is W×H on a 96-DPI monitor (the owner's right
  monitor is, which is what the selftest's 1100×600 check relies on) and
  W×H × dpi/96 elsewhere. `window.dpi` and `window.scale` say which.

### Events

Every reply carries `events` — what the side channels were asked to do **since the
previous reply** — and `tripped`:

```json
"events":{"dialogs":[{"kind":"confirm_discard","text":"Save changes to a.txt?","answer":"cancel","answered":"default-cancel"}],
          "clipboard":[{"op":"set","bytes":3}],
          "shell":[{"op":"open_url","target":"https://...","result":"recorded"}],
          "process":[{"op":"process_spawn","target":"\"...newtpad.exe\" \"--detach\" ...","result":"refused"}],
          "network":[{"op":"http_get","target":"api.github.com/...","result":"canned-no-update"}],
          "tripwire":[]},
"tripped":0
```

Every category is really collected; an empty array means nothing happened. Events
raised by a background thread (the update check) land in the next reply after they
happen. `tripped` is cumulative and must be 0: each stubbed call has a second,
fail-safe check right before the real OS call, and `tripped` counts how often that
fired — only possible if a stub was bypassed.

### Virtual clipboard

`clipboard get` → `{"text":..., "has_text":bool}`; `clipboard set <text>`. A driven
Ctrl+C / Ctrl+X writes it and Ctrl+V reads it. The real clipboard is never opened
(the selftest checks `GetClipboardSequenceNumber` across Ctrl+A/C/X/V). Invalid
UTF-8 still fails the copy exactly as it does for real.

### Dialog queue

`dialog` queues answers, first in first out:
`{"cmd":"dialog","queue":[{"kind":"confirm_discard","answer":"discard"},{"kind":"save_file","path":"C:\\x.txt"}]}`.

| kind | answers (first = default) |
|---|---|
| `open_file`, `save_file` | `cancel`, `ok` (with `path`; a `path` alone means ok) |
| `confirm_discard` | `cancel`, `save`, `discard` |
| `confirm_question` (the update prompt) | `no`, `yes` |
| `confirm_reopen` | `no`, `yes` |
| `confirm_lossy_encoding` | `cancel`, `utf8`, `anyway` |
| `message_error` | `ok` (recorded only; nothing to queue) |

A dialog is answered by the head of the queue **only if the head is for that kind**;
otherwise (empty queue, or a head for another dialog, which stays queued) it gets
its default immediately and is recorded `answered: "default-<answer>"`. A dialog
never blocks a driven instance.

`{"cmd":"ask"}` asks the active tab's close question now, as its close button
would; it fails `no_question` on a tab with no unsaved text. It is how a picture
puts a question over the Settings sheet, which takes every key and press that
could ask one. Queue `confirm_discard=hold` first to keep the question on screen.

**Paths are confined to the instance's scratch directory** (`%TEMP%\newtpad-drive\<ns>`)
by the CLI's `dialog` and by the MCP server's `newtpad_dialog`; a relative path is
taken relative to its `files` directory, where `start` copies fixtures. A queued
`save_file` path is where a driven Save As *writes*, and an `open_file` path is a
file a driven Ctrl+S then writes in place, so anywhere else would be a write to the
owner's disk. (A raw `send` of the JSON is not checked: that is the escape hatch for
the harness's own tests, never something an MCP client can reach.)

### Mouse and `layout` (T4)

`layout` lists every named widget a click can land on, from the **producers the
frame itself hit-tests against** (`tabs_layout`, `menu_title_rect`,
`menu_bar_command`, `palette_layout`, `find_controls` / `find_actions`,
`status_bar_layout`, `md_column_control`, `table_header_layout`, `links_layout`,
the scrollbar geometry, the caret quad render_frame drew). Where the product has
only a hit-test predicate (a dropdown's rows: `menu_item_at`; the history panel:
`history_row_at`; the caption buttons: `WM_NCHITTEST`), the predicate is probed
along a line and its runs become the rects — so the table can only say what a
click would reach. Every rect is clipped to the part of the window the window's own
hit-test calls client, and one that clips to nothing is not listed (at small sizes
the producers lay out past the edges). Each widget has `name`, `x/y/w/h`, `centre`, `effect` (what a
plain click does), and `cmd` / `slot` / `label` where they apply (a palette row also
has `pick_cmd` or `pick_slot`: what Palette_Confirm picks from it). `not_exposed`
lists what has no producer and why (Settings rows — the product itself takes no
mouse there — preview text and links, table column edges, scrollbar tracks, the
dropdown scrollbar). Names:
`tab[i]`, `tab[i].close`, `tabs.plus`, `tabs.overflow`, `titlebar.search`,
`titlebar.menu` (the ☰ when the titles fold), `titlebar.drag` (refused: the
window's), `caption.min|max|close`, `menubar.<title>`, `menu.item[k]`,
`menu.dropdown`, `palette.row[k]`, `palette.query`, `history.row[k]`,
`find.action[k]`, `find.ctl[k]`, `status.cell[k]`, `status.error`,
`md.column[i]`, `md.divider`, `md.pane`, `vscroll.editor`, `vscroll.preview`,
`hscroll`, `table.header[c]`, `table.header[c].chevron`, `table.cell[r][c]`,
`table.summary.clear`, `link[k]`, `caret`, `gutter`, `editor`. While the palette is
up it is modal and the table is the palette (plus the caption).

```
python tools/drive/newtpad_drive.py layout                     # or --name tab[0].close
python tools/drive/newtpad_drive.py mouse click --on "tab[1].close"
python tools/drive/newtpad_drive.py mouse click --on "status.cell[0]"
python tools/drive/newtpad_drive.py mouse drag --x 120 --y 200 --to 400,320 [--mods alt] [--steps 8]
python tools/drive/newtpad_drive.py mouse wheel --x 400 --y 300 --dy -3     # 3 notches down
python tools/drive/newtpad_drive.py mouse click --on editor --clicks 2      # word
python tools/drive/newtpad_drive.py mouse click --on "link[0]" --mods ctrl
python tools/drive/newtpad_drive.py send "{\"cmd\":\"mouse\",\"op\":\"click\",\"at\":{\"line\":5,\"col\":10}}"
python tools/drive/newtpad_drive.py send "{\"cmd\":\"mouse\",\"op\":\"drag\",\"at\":{\"offset\":40},\"to_at\":{\"line\":4,\"col\":15}}"
```

`mouse` ops: `move`, `press`, `release`, `click` (`clicks` 1–3, the click clock 1 ms
between; each press is **held for `hold` frames before its release, default 1** --
a real mouse button is down for several frames, and a click whose press and release
were one frame apart never showed the product a held button: §6en. `hold` 0 is the
old same-frame shape, `--same-frame` on the CLI, `--hold N` up to 120), `drag` (`to:[x,y]`, `to_on` or `to_at`, `steps`
interpolated moves one per frame), `wheel` (`dy` > 0 is up; `dx` is a tilt). The
point is `x,y` (client px), `on:"<name>"` (the rect's centre), `at:{"offset":N}` or
`at:{"line":L,"col":C}` (a text position, as `state.doc.caret` states it), or nothing
(where the virtual pointer is). **`at` is found by probing `doc_pos_at`** — the
predicate the editor's press itself asks — row by row and then by binary search
along x, so the point it clicks is one the press was shown to resolve to that exact
position; there is no second offset→pixel formula to drift. It fails with
`not_visible` when no drawn pixel reaches the position (scroll there first; a column
inside a tab or past the panned edge has none) and `not_exposed` when the editor
would not take the press (an overlay, the grid, the filter view, a full Preview).
`mods` are held for the whole of a click/drag/wheel; for
press/release hold them with `mods`. Replies carry `at`, `hit` (the window's own
hit-test: `client`, `min`, `close`, ...), `target`, and `dispatched` — every
command the frame loop ran through `frame_command` while this command was in
flight (a palette pick adds `pick_cmd` / `pick_slot`). `key`, `type`, `mods` and
`focus` replies carry `dispatched` too.

- A press on the caption, a border, **minimize** or **maximize** is refused
  (`refused_nonclient`) before anything is sent; close goes in as the real
  `WM_NCLBUTTONDOWN` and runs the real close path. Minimize is refused because a
  driven window has no taskbar button and where Windows parks such a window when it
  is minimized (possibly a small title bar at the bottom-left of the *primary*
  monitor) was never measured.
- A **release is always delivered**, in client coordinates, wherever it is — what
  capture does for a real drag — so a drag released above the window ends cleanly.
  The driver never calls `SetCapture` and never moves the real pointer.
- Right and middle UPs are not sent (the product has no handler; `DefWindowProc`
  would turn a right-up over the caption into the system menu).
- `dx` (a tilt) reaches `WM_MOUSEHWHEEL`, which the product does not handle; the
  reply says so. **Shift+wheel** is the product's horizontal scroll.

`state.window` gains `hover` (the first `layout` widget under the pointer, overlays
first), `buttons`, `click_count`, and `drags` (`vscroll hscroll preview divider
col_resize menu_scroll md_sel filter_sel tab select block_alt`; `select` and `block_alt` are
main()'s `sel_dragging` / `block_drag.alt`, which the product re-arms at the next
press rather than clearing at the release, so they read true only while the button
is held); `state.doc` gains `block`,
`table_edit`, `md_sel` (with the text Ctrl+C would copy), `md_column`,
`table_sorted`, `table_sort_cols` (the live sort's key columns, primary first).

`seamtest.py` clicks the centre of every widget and asserts each effect, plus
Shift+click, multi-click, Alt+drag column blocks, the wheel, a preview drag, a
release above the window, the refusals and `at`. A status cell whose own click does
nothing is checked at its **edges** instead (the columns just inside and just outside
each edge must dispatch what the layout says is there), because a click that misses
onto another dead spot also does nothing. **By default** (selftest group `t4`, and so
`tools\sweep.ps1`) it runs every part but the menus at 1280×720, about 3 minutes on a
debug build; **`python tools\drive\seamtest.py --full`** runs every part at 318×240,
1280×720 and 1920×1150 (~12 minutes) — run it when a change touches a producer or
the window's edges. `--parts` and `--sizes` pick pieces.

`realclicktest.py` (§6en) asks the other half: does HOW LONG the button is held
change what a click does? For every clickable widget on each surface (the text
tab, every menu and submenu, both context menus, the palette, the find card and its
options, the band, the footer over text, a grid, Split and Read, the grid, the
preview, every footer flyout, the tab overflow, a question, a notice, the Settings
sheet) it clicks once with `hold` 0 (the reference), then press -> 1, 3 and 10 held
frames -> release, and 3 frames with a 2 px move, each from a fresh start, and
asserts the same commands, tabs, view, caret, selection, overlays, notice and
question. Right presses are checked to keep their menu open through the hold. It
does not judge the reference (`seamtest.py` does). About 2.8 s per click, so the
whole pass is long: `--surfaces a,b` and several processes in parallel (each surface
has its own namespace, `rc-<surface>`), and `--exe` a COPY of the build so a rebuild
cannot change the exe under a running pass.

### MCP server (T7)

`newtpad_mcp.py` is a stdio MCP server (JSON-RPC 2.0, stdlib only) registered in the
repo's `.mcp.json`. Tools: `newtpad_start` (hidden by default; the instance dies
with the server), `newtpad_stop`, `newtpad_key`, `newtpad_type`, `newtpad_mouse`,
`newtpad_state`, `newtpad_layout`, `newtpad_screenshot` (an MCP image block,
`image/png`), `newtpad_wait`, `newtpad_clipboard`, `newtpad_dialog`. A failed tool
is a result with `isError`, never a dropped connection. No tool takes an exe path
(only `build\newtpad.exe`, a debug build, is ever run, from a copy); `files` must be
regular files and are copied into scratch; dialog paths stay inside the instance's
scratch (above); screenshots go through a temp file the server deletes. When the
server's stdin closes it kills every instance it started (and each one also exits on
its own through `--parent-pid`). `mcp_smoke.py` (selftest group `mcp`) drives it end
to end, the refusals and the stdin-close cleanup included.

### Time

The frame loop's clock is **virtual**: it moves only on `clock <ms>` and during
`wait ms`. So the caret never blinks, notices never expire on their own, two
screenshots with no input between them are byte-identical — and **autosave (a 2 s
debounce) never fires until you advance the clock** past it. `wait frames N` runs N
real frames; `wait ms N` runs real frames for N ms of real time and lands the
virtual clock exactly N later; `wait idle` waits (up to `timeout_ms`, default 5000)
until every document's index, lex and search workers are quiet, no find/filter
restart is pending, the update check is done and no button or tab drag is held — on
timeout it fails with `timeout` naming what is still busy. Real-time things outside
the frame loop (the file watcher's 1 s poll) need `wait ms`.

## What is still unsafe or unsupported

- **Tear-off / multi-window** is T6: a driven tear-off (a tab dragged off the strip)
  is refused and recorded; a same-namespace second launch is refused, not handed off.
- **Replay/promote and seed regressions** (the rest of T7) are not implemented.
- **Maximize** is refused (it may activate the window; spec risk R1 unmeasured).
- `newtpad drive` in a **release** build exits 3 and does nothing — which also means a
  release Newtpad cannot open a file literally named `drive` as its first argument
  (`newtpad .\drive` still works). Deliberate: the alternative hands "drive" to your
  running instance.
- **Never drive a release exe** and never run a debug exe by a relative path from a
  tool whose working directory you have not checked: a mode name the exe does not
  know falls through to the real, visible GUI.
- A driven instance that is left running exits on its own after `--idle-exit`
  seconds (default 900) or when `--parent-pid` dies; `kill-all` removes strays.
