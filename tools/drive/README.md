# tools/drive — drive a debug Newtpad from a shell

`newtpad drive` (debug builds only) runs a copy of Newtpad that takes its input
from a named pipe instead of the keyboard and mouse. `newtpad_drive.py` is the
client. Design: `docs/superpowers/specs/2026-12-09-live-driver-design.md`.

A driven instance never moves the real pointer, never takes focus or the
foreground, drops every real input that reaches its window, uses its own window
class and single-instance mutex (so it cannot see or be seen by your Newtpad),
and refuses to start unless `NEWTPAD_SESSION_DIR` is a scratch directory. The
client always runs a **copy** of `build\newtpad.exe` from
`%TEMP%\newtpad-drive\<ns>\bin`, with no console, logging to
`%TEMP%\newtpad-drive\<ns>\newtpad.log`. Files you open are copied into
`%TEMP%\newtpad-drive\<ns>\files` first, so the originals are never edited.

```powershell
.\build.bat                                     # debug build; release has no driver
$D = "tools\drive\newtpad_drive.py"

python $D start --hidden --fresh notes.txt     # hidden: nothing on screen at all
python $D start --fresh notes.txt              # visible, at 2560,32 (right monitor), never activated
python $D --ns other start --hidden            # a second, independent instance

python $D type "hello world"
python $D key ctrl+end
python $D key down --repeat 5
python $D type "Z" --shot C:\temp\z.png         # PNG of the very frame that drew the Z
python $D state                                 # everything
python $D state --sections doc,status
python $D shot C:\temp\frame.png                # the frame as presented
python $D shot C:\temp\tabs.png --region 0,0,400,40 --zoom 3

python $D stop                                  # quit (hot-exits into the scratch session)
python $D stop --kill                           # terminate
python $D kill-all                              # every driven newtpad.exe under %TEMP%\newtpad-drive, nothing else
python $D list

python tools\drive\selftest.py                  # T2 + T3 checks, hidden instances
```

Chords are `ctrl+`/`shift+`/`alt+` plus a key name (`a`..`z`, `0`..`9`, `f1`..`f12`,
`enter`, `escape`, `tab`, `backspace`, `delete`, `home`, `end`, `pageup`,
`pagedown`, `left`/`right`/`up`/`down`, `space`, ...). Bare `F10` and `alt+space`
are refused: they would open a modal system menu loop.

Every command prints one JSON reply. Errors are `{"ok":false,"error":{"code":...}}`
and exit 1. The pipe is `\\.\pipe\newtpad-drive-<ns>`; requests are one JSON line
per connection. Each request and reply is appended to
`<session>\drive\transcript.jsonl`.

The clock is virtual in a driven instance: the caret never blinks and notices
never expire on their own, so two screenshots with no input between them are
byte-identical. The client never touches the real clipboard; do not send
copy/cut/paste chords to a driven instance yet (the virtual clipboard is later work).
