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
python $D dialog save_file=C:\temp\out.txt      # answer the next Save As with a path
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

- **Mouse** (`mouse`, `layout`, clicking by widget name) is T4: not implemented. A
  Ctrl+click on a link therefore cannot be driven yet (its shell stub is in place).
- **Tear-off / multi-window** is T6: a driven tear-off is refused and recorded; a
  same-namespace second launch is refused, not handed off.
- **MCP server and replay/promote** are T7: not implemented.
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
