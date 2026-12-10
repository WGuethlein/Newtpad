# tools/obsidian-ref -- the preview against real Obsidian

"Exact" for the markdown preview (HANDOFF 6dr) means: **`run.py` passes**. It compares
Newtpad's preview box tree against reference dumps captured from a real, isolated
Obsidian, and every difference is either fixed or a row in `known-diffs.json`.

| file | what |
|---|---|
| `fixtures/*.md` | the corpus: one construct per file, plus the combinations that matter structurally |
| `ref/<config>/*.json` | Obsidian's box tree per fixture (checked in; `ref/VERSION` pins the Obsidian build) |
| `refresh.mjs` | captures `ref/` from the isolated Obsidian over CDP (Node 24, no dependencies) |
| `compare.py` | one reference against one Newtpad dump: structure, then geometry, then style |
| `run.py` | the suite: drives a hidden Newtpad per fixture, compares, checks the ledger |
| `known-diffs.json` | the ledger of KNOWN differences, each classified (A/B/C) and owned by a batch |

Configs: `dark-r700` (Obsidian dark, readable line length on -- 700px centred column)
and `light-r700`. The suite runs BOTH (HANDOFF 6dt): `dark-r700` with Newtpad on the
built-in `Obsidian Dark` theme and `light-r700` on `Obsidian Light`, chosen through
the scratch session's `settings.txt`. A run refuses a dump whose page colour is not
the reference's `--background-primary`, so a config cannot silently run under the
wrong theme. Structure, geometry and typography are theme-independent (the two
configs ledger the same rows); colours are compared as VALUES (rgb within 1/255):
each leaf's text and inline-run colours, plus the decorations `md_palette()` paints --
code backgrounds, the hr and table rules, table header and band fills, the quote bar,
list markers and the checkbox (border, fill, tick). `compare.py` without `exact=True`
still compares colour ROLES, for a dump taken under any other theme.

## Running

```powershell
.\build.bat                                   # debug build: the driver lives only there
python tools\obsidian-ref\run.py              # all fixtures, both configs; FAILs on a new or a fixed-but-ledgered diff
python tools\obsidian-ref\run.py --only lists-nested,tasks --config light-r700
python tools\obsidian-ref\run.py --write-ledger   # after a fix: rewrites the ledger, keeps classifications
python tools\obsidian-ref\compare.py ref\dark-r700\tasks.json %TEMP%\newtpad-obsref\npad\dark-r700\tasks.json
.\tools\sweep.ps1 -Parity                     # the sweep with this suite as an extra step
```

Per-fixture reports land in `%TEMP%\newtpad-<ns>\<config>.<fixture>.txt`, the Newtpad
dumps in `%TEMP%\newtpad-<ns>\npad\`. Every Newtpad instance is HIDDEN (`--size 1280,2400`:
the reference viewport's width, and tall enough for the longest fixture).

**One namespace per worktree.** `<ns>` is `NEWTPAD_OBSREF_NS`, default `obsref`. Two
worktrees running the suite at once on the same namespace answer each other's pipe with
the other branch's build, and overwrite each other's dumps -- it happened during batch 1,
when a batch-2 branch's pre-fix build answered a batch-1 run. Set a distinct namespace in
any worktree that is not the only one running the suite. And rebuild before trusting a
run: the suite drives whatever `build\newtpad.exe` is, not the source.

## The ledger

Each row: `config, key (fixture|kind|block|field), kind, class, task, note`.

- `kind`: `structure` (block sequence/nesting, task state, markers, table cells),
  `lines` (line-box count, first character of each line), `text`, `inline` (the run
  styles), `geometry` (text-x, width, gap-above, height, line-pitch, marker-dx), `style`
  (font, font-size, font-weight, line-height, color-role).
- `class`: **A** pixel parity expected; **B** looks identical, behaves differently by
  design (no vault); **C** out of scope, a defined substitute is shown.
- `task`: the batch that owns it (`b2-containers`, `b2-syntax`, `b3-code`, `b4-bc`, ...).

`run.py` fails on a difference that is not in the ledger AND on a ledger row that no
longer reproduces, so the ledger can only shrink honestly. `--write-ledger` keeps the
class/task/note of rows that still match and marks new rows `?`.

## Capturing references

### The rules (owner, 2026-12-09, superseding the stricter first brief)

- Only the ISOLATED test Obsidian is driven: the one started with its own
  `--user-data-dir` under `%TEMP%\newtpad-audit\obsidian\userdata` and a
  `--remote-debugging-port`. Identify it by the port or by that command line, never
  by process name.
- It may be launched, relaunched, closed, and its window bounds set as the work needs
  (prefer CDP; if a window is placed, put it on the right monitor, x=2560 y=32,
  1920x1200, and do not activate it). Never synthesise real input (no SendInput, no
  computer-use; `refresh.mjs` refuses to run if any script here contains an
  Input-domain CDP call).
- **The owner's real vault "Main" and his real Obsidian configuration
  (`%APPDATA%\obsidian`) are never deleted, modified, moved or written to.** Never open
  Main in the test instance, never write fixtures anywhere but the scratch vault, never
  close or drive his real Obsidian process.

### Launching the isolated instance

The trick that makes it isolated is a **pre-seeded `obsidian.json`** in the scratch
user-data-dir, which names only the scratch vault, so the instance never sees (or
offers) the owner's vaults:

```
%TEMP%\newtpad-audit\obsidian\userdata\obsidian.json
{"vaults":{"a1b2c3d4e5f60718":{"path":"C:\\Users\\Wyatt\\AppData\\Local\\Temp\\newtpad-audit\\obsidian\\vault","ts":1765300000000,"open":true}}}
```

The vault holds `.obsidian\` with `app.json` = `{}` and `appearance.json` = `{}` (stock
defaults); `refresh.mjs` sets `showInlineTitle:false` and `strictLineBreaks:false`
through `app.vault.setConfig` and switches theme/readable width per config.

```powershell
& "$env:LOCALAPPDATA\Programs\Obsidian\Obsidian.exe" `
    --user-data-dir="$env:TEMP\newtpad-audit\obsidian\userdata" `
    --remote-debugging-port=9333 --window-position=2600,80 --window-size=1280,900
```

**Version pinning.** The references were captured on the build in `ref/VERSION`
(1.12.7). The isolated instance auto-downloaded `obsidian-1.15.1.asar` into its
user-data-dir on its first run, so a relaunch runs 1.15.1 unless that file is deleted
from the SCRATCH user-data-dir first. `refresh.mjs` refuses when the running version
differs from `ref/VERSION` unless `--accept-version` is passed, which rewrites every
reference in one commit.

### Refreshing

```powershell
node tools\obsidian-ref\refresh.mjs                       # every fixture, dark-r700 and light-r700
node tools\obsidian-ref\refresh.mjs --only tasks --configs dark-r700
```

Per capture: fixtures are copied to `<vault>\parity\`; the viewport is fixed with
`Emulation.setDeviceMetricsOverride` at 1280x4000, device scale 1 (tall so the
virtualised reading view renders every section) and cleared afterwards; sidebars are
collapsed; the theme is `app.changeTheme('obsidian'|'moonstone')`; the note opens in
reading view; the dump waits for `document.fonts.ready`, every `code.language-*` to be
`is-loaded` and two animation frames; it asserts the viewport, dpr 1, the theme and a
700px sizer before writing. Text runs carry per-line-box rects (`Range.getClientRects`)
and the first character of each line box; text-bearing nodes carry the resolved
platform font (`CSS.getPlatformFontsForNode`). PNGs (clipped to the sizer) go to
`%TEMP%\newtpad-obsidian-ref\png\` and are never committed.
