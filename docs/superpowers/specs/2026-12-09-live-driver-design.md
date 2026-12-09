# Live driver for Newtpad: design spec

Everything below comes from reading the tree at `E:\Code\Newtpad` (HEAD as of 2026-12-09). I changed nothing. File:line references are to current source.

## 0. What I found, and what pushes back on the chosen direction

The chosen direction holds: a debug-only `newtpad drive`, a named pipe polled at the input point, a Python client and an MCP wrapper. I push back on four details, each with evidence.

1. **Do not inject with `PostMessage`. Use `SendMessageW` from the app's own thread, wrapped in an "injecting" flag.**
   - **Reason 1: modifier state.** A posted `WM_KEYDOWN` gets its modifiers from `GetKeyState` (`window.odin:977-979`), which reads the thread's real key state, not the message.
   - **Reason 2: no `WM_CHAR`.** `TranslateMessage` (`window.odin:686`) turns a posted key into a character using the real keyboard state, so a virtual Ctrl+A would type "a".
   - **Reason 3: real input looks the same.** A posted message is indistinguishable from the owner's real mouse. Windows sends wheel events to the background window under the pointer ("scroll inactive windows"), and it sends real `WM_MOUSEMOVE`, `WM_NCHITTEST` and `WM_SETCURSOR` to whatever window the pointer is over.
   - **The fix.** A same-thread `SendMessageW` calls the real `wnd_proc` synchronously. In drive mode `wnd_proc` then drops every input message that did not arrive under the injecting flag. The true `wnd_proc` still runs, and the owner's mouse cannot reach the run.
2. **Never inject a non-client caption or border press.** `WM_NCLBUTTONDOWN` with `HT_CAPTION` or a border code falls through to `DefWindowProc` (`window.odin:863-874` handles only min/max/close). `DefWindowProc` then enters the modal move/size loop, which tracks the real pointer. The driver must refuse these presses.
3. **Run a copy of the exe, not `build\newtpad.exe`.** A running driven instance locks `build\newtpad.exe`, so the next `build.bat` fails. That is the "locked exe" trap again. The client copies the exe and its pdb into the scratch directory and runs the copy. The tear-off then also respawns the copy, because it uses `exe_path()` (`file.odin:870`).
4. **The debug exe is a console-subsystem process.** Spawned normally, its console window would appear and could take focus. The client must use `CREATE_NO_WINDOW` and send stdout and stderr to a log file.

Odin core has no PNG encoder (`core/image/png` only loads; `bmp` and `qoi` can save). So the exe writes raw BGRA, and the Python client encodes the PNG with the standard library's `zlib` and `struct`.

---

## 1. Input injection fidelity

### Mechanism

The new platform file `src/platform/drive.odin` lives entirely inside `when NEWTPAD_TESTS`. It holds one plain global that the context-free `wnd_proc` can read:

```odin
Drive_Input :: struct {
	on, hidden:       bool,
	injecting:        bool,      // true only inside drive_send's SendMessageW
	ns:               string,    // [a-z0-9-]{1,32}
	ctrl, shift, alt: bool,      // the virtual GetKeyState
	px, py:           i32,       // virtual pointer, client px; (-1,-1) = outside
	clock_ms:         u32,       // virtual GetTickCount for click counting
	hwnd:             win.HWND,
}
@(private) g_drive: Drive_Input
```

`drive_send` sets `injecting`, calls `SendMessageW(w.hwnd, …)` and clears the flag. Messages that `DefWindowProc` raises in response (for example Alt+F4 → `WM_SYSCOMMAND` → `WM_CLOSE`) arrive while the flag is still set, which is correct. A same-thread `SendMessageW` never pumps, so a real queued message cannot slip in during an injection.

### Filter

At the top of the `wnd_proc` switch (`window.odin:705`):

```odin
when NEWTPAD_TESTS {
	if g_drive.on && !g_drive.injecting && drive_is_input_msg(msg) {
		return drive_swallow(hwnd, msg, wparam, lparam)
	}
}
```

`drive_is_input_msg` covers these messages:
- `WM_MOUSEMOVE`
- `WM_{L,M,R}BUTTON{DOWN,UP,DBLCLK}`
- `WM_MOUSEWHEEL` and `WM_MOUSEHWHEEL`
- `WM_{SYS,}KEY{DOWN,UP}`, `WM_CHAR`, `WM_SYSCHAR`
- `WM_NC{L,R}BUTTON*`
- `WM_ACTIVATE`, `WM_CAPTURECHANGED`, `WM_DROPFILES`
- `WM_NCHITTEST` (swallowed as `HTCLIENT`, so a real click can never become a caption drag or `HT_CLOSE`)
- `WM_SETCURSOR` (passed to `DefWindowProc`, so the owner's pointer shape is not changed by `window.odin:885-891`)

### Every place that reads live OS state instead of message parameters

| Site | Reads | Override in drive mode |
|---|---|---|
| `window.odin:537-550` `key_ctrl_down` / `key_shift_down` / `key_alt_down` | `GetKeyState` | Return `g_drive.ctrl/shift/alt`. These three procs cover all 17 program call sites (main.odin 856, 877, 923, 1034, 1054, 1093, 1117, 1130, 1154, 1289, 1322, 1381, 1482, 1511, 2324, 2349, 2393, 2590). |
| `window.odin:977-979` (WM_KEYDOWN) | `GetKeyState` ×3 | One private helper, `mod_down(vk)`, that both this site and the procs above call. |
| `window.odin:1003` (WM_LBUTTONDOWN shift) | `GetKeyState` | Same helper. |
| `window.odin:991-992` | `GetTickCount`, `GetDoubleClickTime` | `click_now()` returns `g_drive.clock_ms`. The double-click time is pinned to 500 ms, because it is a per-machine setting. |
| `window.odin:598-611` `window_cursor_client` | `GetCursorPos` | Return `(g_drive.px, g_drive.py)`. This covers all 12 hover readers: history.odin:63, menu.odin:1030, 1045, 1467, palette.odin:379, ui_tabs.odin:779, main.odin:1249, 2322, 2344, 2588, 2734, 2807. |
| `window.odin:622-626` `cursor_screen` | `GetCursorPos` | Window origin from `GetWindowRect(g_drive.hwnd)` plus the virtual pointer. Its only user is the tear-off at `ui_tabs.odin:672`. |
| `window.odin:1006` / `1018` | `SetCapture` / `ReleaseCapture` | Skipped. `tabs_drag_outside` (`ui_tabs.odin:592`) needs capture only to keep receiving moves outside the window, and injected moves can carry any coordinate, including negative ones. |
| `window.odin:946-952` WM_CAPTURECHANGED | — | Real ones are filtered. The driver can inject one deliberately to test the "capture lost mid-drag" path. |
| `window.odin:823-862` WM_NCHITTEST | `ScreenToClient`, `IsZoomed` | Extract a pure `window_nc_hit(w: ^Window, x, y: i32, zoomed: bool) -> int`, not gated. `wnd_proc` and the layout dump both call it. A click is non-client exactly when this returns something other than `HT_CLIENT`. |
| `window.odin:865-869` min/max | `ShowWindow` (activates) | Minimize uses `SW_SHOWMINNOACTIVE`. Maximize is risk R1 in §10. |
| `window.odin:28-30` `window_wait_message` | `MsgWaitForMultipleObjectsEx(0,…)` | Add the pipe's overlapped event, and the parent-process handle if there is one (§5). |
| `main.odin:372, 427, 441, 1663, 1710`; `app.odin:107, 126, 131` | `time.tick_now` / `tick_since` | A virtual clock (§5). |

### Messages a driven action sends

All go through `drive_send` and follow the US layout.

**Typing.** `type "Ab"` produces, per character:
- `WM_KEYDOWN VK_SHIFT` (virtual shift on), then `WM_KEYDOWN 'A'`, `WM_CHAR 'A'`, `WM_KEYUP 'A'`, `WM_KEYUP VK_SHIFT`
- then `WM_KEYDOWN 'B'`, `WM_CHAR 'b'`, `WM_KEYUP 'B'`

Typing therefore produces a `Key_Event` alongside each character, exactly as `TranslateMessage` does in real use. Characters with no key on the table (é, emoji) send only `WM_CHAR`, as an IME would. Characters outside the BMP send two `WM_CHAR` surrogates, which exercises `window.odin:905-917`. `\n` is `VK_RETURN` plus `WM_CHAR 13`, and `\t` is `VK_TAB` plus `WM_CHAR 9`. Both characters are then filtered at `window.odin:918`, which is also what happens for real.

**Chords.** `key "ctrl+shift+l"` sends `WM_KEYDOWN` for `VK_CONTROL` and then `VK_SHIFT` (each translates to `.None` and reaches `DefWindowProc`, as in real use), then `WM_KEYDOWN 'L'` and the control character `WM_CHAR 0x0C` (dropped by the `r>=32` check), then the key-ups in reverse order.

**Alt.**
- Alt chords use `WM_SYSKEYDOWN` with lParam bit 29 set, followed by `WM_SYSCHAR`.
- A bare `alt` sends `WM_SYSKEYDOWN VK_MENU` then `WM_SYSKEYUP VK_MENU`, which sets `alt_tapped` (`window.odin:941-944`).
- `alt+f4` passes through `key_belongs_to_windows` to `DefWindowProc`, which closes the window.
- **Refused:** bare `f10` and `alt+space`. `DefWindowProc` would enter the system-menu modal loop, which takes the keyboard.

**Mouse.** Each mouse action sets `g_drive.px/py` first, then sends:
- `WM_MOUSEMOVE`, with `MK_LBUTTON` while a button is held
- `WM_LBUTTONDOWN` / `WM_LBUTTONUP`, `WM_RBUTTONDOWN` / `WM_RBUTTONUP` (`DefWindowProc` raises a harmless `WM_CONTEXTMENU`), `WM_MBUTTONDOWN` / `WM_MBUTTONUP`
- `WM_MOUSEWHEEL` with the delta in the high word of wParam and **screen** coordinates in lParam

Before a press, the driver asks `window_nc_hit`:
- `HT_MINBUTTON`, `HT_MAXBUTTON` or `HT_CLOSE` → `WM_NCLBUTTONDOWN` with that code (handled entirely in `wnd_proc`).
- Caption or border → refused with `nc_drag_refused`.

Screen↔client conversion lives in one helper, `drive_client_to_screen`, so it is not repeated at each site.

**Double clicks are explicit.** Before every new `mouse` command the virtual click clock jumps forward 10 s, so two separate commands can never merge into a double click however slowly the agent works. `"clicks":2` (or 3) sends its press pairs 1 ms apart in virtual time, at the same point, which makes the platform's own counter (`window.odin:992-1002`) report 2 or 3.

**Frame granularity matters.** In one frame the loop drains characters (`main.odin:534`) **before** keys (`main.odin:612`). So by default the driver puts one input event per frame: a key-down plus its `WM_CHAR` count as one event, as they do in real use. `"burst":true` puts a whole string or a repeat into one frame. That reproduces fast typing and the held-Ctrl+W case `main.odin:621` describes. The queues cap at 64 entries (`window.odin:297-300`), and a burst overflows them the same way real input would.

---

## 2. Focus without stealing focus

**Window creation in drive mode.**
- `CreateWindowExW` gets ex-style `WS_EX_NOACTIVATE`; today it passes `0` (`window.odin:418`).
- The `SWP_FRAMECHANGED` call at `window.odin:457` gains `SWP_NOACTIVATE`.
- `DragAcceptFiles(false)` replaces `window.odin:462`, so the owner cannot drop files onto a driven window by accident.
- A `NOACTIVATE` window has no taskbar button and does not appear in Alt+Tab.

**Showing the window.** `window_show` (`window.odin:480-484`) calls `SW_SHOW` and then `SetForegroundWindow`. In drive mode it calls `ShowWindow(SW_SHOWNOACTIVATE)` and skips `SetForegroundWindow`. With `--hidden` it does nothing at all. The Python client also passes `STARTF_USESHOWWINDOW` with `wShowWindow = SW_SHOWNOACTIVATE`, so the "first `ShowWindow` uses STARTUPINFO" rule cannot activate the window.

**What depends on being active.**
- **`w.active` (`window.odin:273`).** It starts `true` (`window.odin:357`), and a `NOACTIVATE` window never receives `WM_ACTIVATE`, so a driven window behaves as the foreground one. `caret_blinking` checks it at `main.odin:54`, so the caret blinks.
- **`focus_lost` (`window.odin:317`, set at 958-961, consumed at `main.odin:576-579`).** It closes menus via `menu_close`, clears the Alt gesture state and ends a drag (`mouse_down=false`).
- **Nothing else.** `wnd_proc` has no `WM_KILLFOCUS` or `WM_SETFOCUS` case. The palette and find bar do **not** close on deactivation; only the menu does. A driven run can now confirm that against the real loop.

**Simulating focus.** `focus {"active":false}` injects `WM_ACTIVATE(WA_INACTIVE)`. `focus {"active":true}` injects `WM_ACTIVATE(WA_ACTIVE)`. Real `WM_ACTIVATE` messages are filtered.

**Foreground guard.** Every command records `GetForegroundWindow()` and `GetActiveWindow()` before it runs and after its reply frame. If either becomes the driven window, the reply gets `"warning":"foreground_changed"` and the transcript logs it loudly.

---

## 3. Screenshot of the true frame

**Capture the swapchain back buffer before `Present`.** The swapchain is `FLIP_DISCARD`, `B8G8R8A8_UNORM`, sized larger than the window, with `Scaling NONE` (`gfx.odin:255-269`). After `Present` the back buffer's contents are undefined, so the copy has to happen first.

Inside `gfx_end_frame` (`gfx.odin:353`), just before `Present` (`gfx.odin:372`):

```odin
when NEWTPAD_TESTS { if gfx.capture_armed { gfx_capture_copy(gfx) } }
```

`gfx_capture_copy` gets `GetBuffer(0)`; in D3D11's flip model that is always the current back buffer. It then runs `CopySubresourceRegion` over the box `[0,width)×[0,height)` into a STAGING texture of matching UNORM format. This reuses the row-pitch loop from `gfx_readback_bgra` (`gfx.odin:182-221`); generalize that proc rather than copying it.

New procs:

```odin
gfx_capture_arm  :: proc(gfx: ^Gfx)
gfx_capture_take :: proc(gfx: ^Gfx, allocator := context.allocator) -> (bgra: []u8, w, h: i32, ok: bool)
```

`take` maps the staging texture after `render_frame` returns; `Map` waits for the copy. The `on_resize` repaint also goes through `gfx_end_frame`, so an armed capture during a resize returns the newest frame.

The bytes are sRGB-encoded exactly as displayed, because the RTV is `_SRGB` over a UNORM buffer (`gfx.odin:32-35`). The alpha byte is meaningless and the encoder drops it.

**Hidden windows.** Because the capture precedes `Present`, it does not depend on whether DWM composites the window. Present on an occluded or hidden flip-model window returns `S_OK` or `DXGI_STATUS_OCCLUDED`. `gfx_end_frame` treats only `REMOVED` and `RESET` as lost (`gfx.odin:373`), so nothing breaks. **Recommendation:** `--hidden` keeps the real swapchain (the most faithful frame) and simply never shows the window. Task 3 verifies hidden equals visible pixel-for-pixel. Fall back to `gfx_init_offscreen` only if that check fails. The one known difference from what the owner sees is DWM's rounded-corner clip, which lies outside the back buffer.

**Encoding.**
1. The `screenshot` command arms the capture, forces one frame and writes `<session_dir>\drive\shots\shot-<frame>.bgra`: an 8-byte magic `NPDRAW01`, then `u32` width, `u32` height, then BGRA rows top-down.
2. The reply carries the path. The pipe never carries pixels.
3. The Python client crops (`region`), zooms by integer nearest-neighbour (`zoom` 2–4) or downsamples (`scale` 0.5). It reorders channels with extended-slice assignment (`rgb[0::3] = row[2::4]`, and so on, fast in pure Python) and writes an RGB PNG from `IHDR`, `zlib.compress(level=6)` and `IEND`, using `zlib.crc32`.
4. The MCP tool also returns the PNG inline as an `image` content block.

---

## 4. State dump and layout

### `state`

Built in `program/drive.odin` from the producers the frame itself uses. Example reply:

```json
{"id":9,"ok":true,"frame":412,"vclock_ms":12500,
 "window":{"x":2560,"y":32,"w":1280,"h":720,"dpi":96,"scale":1.0,"visible":true,"maximized":false,
   "active":true,"kbd_nav":false,"cursor":"IBeam","pointer":[640,300],
   "mods":{"ctrl":false,"shift":false,"alt":false},"mouse_down":false,"title":"*notes.txt - Newtpad"},
 "tabs":[{"slot":0,"label":"notes.txt","path":"C:\\…\\files\\notes.txt","dirty":true,"active":true,"kind":"text","drawn":true}],
 "doc":{"slot":0,"kind":"text","enc":"UTF-8","eol":"CRLF","bytes":1234,"lines":57,"lines_exact":true,
   "caret":{"offset":120,"line":5,"col":12},"anchor":{"offset":110,"line":5,"col":2},
   "selection":{"start":110,"end":120,"text":"hello wor","truncated":false},
   "top_offset":0,"h_scroll":0,"wrap":false,
   "view":"text","md_mode":"off","table":false,"table_editing":false,"filter":false,"read_only_view":false,
   "modified":true,"disk_changed":false,"disk_gone":false,"recovered":false},
 "overlay":{"menu":{"mode":false,"open":-1,"title":null,"item":-1,"ctx":false,"revealed":false},
   "palette":{"active":false,"mode":"Commands","query":"","selected":0,"results":[]},
   "find":{"active":true,"replace_mode":false,"field":0,"query":"err","replace":"","regex":false,"case":false,"word":false,
           "matches":12,"current":3,"truncated":false,"dirty":false},
   "history":{"open":false}},
 "status":{"error":null,"cells":["Ln 5, Col 12","57 lines","1.2 KB","UTF-8","CRLF","Plain Text","Tab 4"],"msg":"","warn":false},
 "notice":{"text":"","kind":"Info","info_active":false,"saved_active":false,"error_active":false},
 "settings":{…json.marshal(app.settings)…},
 "jobs":{"index_done":true,"index_progress":1.0,"lex_index_done":true,"search_running":false,
         "update_running":false,"session_dirty":true,"idle":true,"idle_blockers":[]},
 "events":{"dialogs":[],"shell":[],"spawned":[],"clipboard_writes":1}}
```

Sources:
- **`window`:** `Window` fields (`window.odin:253-343`). `cursor` is `w.cursor`, the shape the frame chose. `title` comes from a new platform `window_get_title` (`GetWindowTextW`), which is the truth that `main.odin:1634-1644` sets.
- **`tabs`:** `tabs_layout` order (`ui_tabs.odin:197`). `label` is `tab_label` (`app.odin:462`), `dirty` is `d.modified`, `active` is `slot == app.active`, `drawn` is `Tab_Rect.drawn`.
- **`doc.bytes`:** `doc.pt.length`.
- **`doc.lines`:** `doc_line_count` (`doc.odin:2601`). It is partial while the index runs, so `lines_exact` is `doc_index_done` (`doc.odin:2760`).
- **`doc.caret`:** `doc_cursor_line` (`doc.odin:4356`) and `doc_cursor_col` (`doc.odin:4418`).
  - **Bounded-scan trap (Shape A):** `doc_cursor_line` returns 0 when the caret is past `STATUS_LINE_CAP` (4 MiB). The dump must report `"line":null,"line_capped":true`, never 0.
  - **Anchor:** computed under the same cap rule with the same `count_newlines`.
- **`doc.selection.text`:** capped at 4 KiB.
- **`doc.view`:** `.Settings`/`.Font` when `doc.kind != .Text`; otherwise `filter` when `doc.filter`, `table` when `doc.table`, `preview`/`split` from `doc.md_mode` (`markdown.odin:511`), else `text`.
- **`overlay`:** `app.menu` (`menu.odin:802`) plus `menu_is_active` (`menu.odin:991`); `app.palette` (`palette.odin:40`); `doc.find` (`doc.odin:2172`), with `matches = len(find.matches)`; `app.history.open`.
- **`status`:** **`status_bar_layout` itself** (`doc.odin:1170`): labels from `L.cells`, plus `L.err`, `L.msg`, `L.warn`. To keep the draw and the dump from diverging (Shape B), add one helper, `status_bar_layout_frame(rc: ^Render_Ctx, out: ^[STATUS_CELL_MAX]ui.Button) -> Status_Bar`. It computes `cw` once, the way `main.odin:2842` does, and the draw, `status_cell_at` and the dump all call it.
- **`notice`:** `app.notice` / `notice_kind`, `app_notice_active`, `app_saved_active`, `app_error_active` (`app.odin:125-137`).
- **`jobs`:** per-document index, lex index and search procs (`doc.odin:2760`, `lex_index.odin:147`, `find.odin:818`), and `update_running` (`update.odin:308`). `session_dirty` is a local of `main()` and arrives through `Drive_Frame` (§8). Move `doc_workers_quiet` (`test_modes.odin:7975`, file-private) somewhere both test modes and the driver can share it.
- **`events`:** drained from the platform side channels (§5) since the previous reply.

`"sections":["doc","status"]` limits a state reply to the sections named.

### `layout`

Every rectangle is `[x, y, w, h]` in client pixels, the same space as screenshots and `mouse.at`. Each entry names its `source`.

| Widget names | Producer | Cost |
|---|---|---|
| `tab[i]`, `tab[i].close`, `tabs.plus`, `tabs.overflow` | `tabs_layout` (`ui_tabs.odin:197`): `x`, `w`, `close_x`, `drawn`, `plus_x/on`, `over_x/w/on`; y from 0 to `TAB_STRIP_H` | cheap |
| `menu_button` | `[0, 0, MENU_W, TAB_STRIP_H]`, the region `ui_tabs.odin:786` hover-tests | cheap |
| `caption.min` / `caption.max` / `caption.close` (`"nc":true`) | the new `window_nc_hit` plus `window_caption_btn_w` (`window.odin:62`) | cheap |
| `menubar.<Title>`, `menubar.commands` | `menu_title_rect` (`menu.odin:1345`), `menu_bar_command` (`menu.odin:1387`); only when the bar is shown | cheap |
| `menu.dropdown`, `menu.item[k]` (with label) | `menu_dropdown_rect` (`menu.odin:1646`). Items have **no rectangle producer**, so they come from **probing the real hit-test** `menu_item_at` (`menu.odin:1964`) once per pixel row across the dropdown and grouping runs; source `probe:menu_item_at` | ~h calls, fine |
| `palette`, `palette.query`, `palette.row[k]` | `palette_layout` (`palette.odin:303`): box, `qh`, `rowh`, `nres`, `top` | cheap |
| `find.action[<Cmd>]` | `find_actions` (`find.odin:401`), which returns `ui.Button`s | cheap |
| `status.cell[k]` (with label) | `status_bar_layout_frame` | cheap |
| `vscroll.editor`, `vscroll.preview` | `g_vbar_editor` / `g_vbar_preview`, exactly what the last frame drew and what the next frame hit-tests (`main.odin:2504-2507`) | free |
| `hscroll` | `hscrollbar_geo(doc, ed_right, h, hscroll_model(…))`, the same call as `main.odin:827-830` | cheap |
| `md.divider` | `md_divider_rect` (`doc.odin:406`) | cheap |
| `table.header[c]`, `table.sort[c]` | `table_header_layout` (`table.odin:3390`), `table_cols_layout` (2749) | medium |
| `history.row[k]` | probe `history_row_at` (`history.odin:71`) | cheap |
| `editor` | the content rectangle: `CHROME_TOP` plus inset, to `ed_right`, to `h - doc_bottom_bar_h` | cheap |

Name resolution: `mouse {"op":"click","on":"tab[1].close"}` resolves the name to its rectangle's centre **at the moment of execution**, from the same producer, and fails with `no_such_widget` if the widget is absent or not drawn.

Clicking text by line and column needs an offset-to-pixel producer. I found none that is general (only `doc_current_line_rect`, `doc.odin:4765`). That is open question Q8, not part of this design.

---

## 5. Determinism and waiting

### Frame stepping

A command becomes a queue of `Drive_Step`s; each step is the messages injected before one frame. The wait condition at `main.odin:413` gains `&& !drive_wants_frame(&drv)`. While steps are queued or a frame count is pending, the loop spins exactly like a held drag. The reply is written after the frame that consumed the last step has been rendered and presented, and before `free_all` at `main.odin:1714`.

### Waking the idle wait

`window_wait_message` (`window.odin:28`) becomes, inside a `when` block, `MsgWaitForMultipleObjectsEx(n, &handles[0], …)`. The handles are:
- the pipe's overlapped-I/O event, signalled by a pending `ConnectNamedPipe` or `ReadFile`;
- optionally, the parent process handle (`--parent-pid`).

A command arriving therefore wakes the loop immediately, whatever the current idle timeout (200 or 1000 ms, or the caret-blink wait; `main.odin:418-429`).

### `wait` forms

| Form | Behaviour |
|---|---|
| `{"frames":N}` | Forces N frames. |
| `{"until":"idle","timeout_ms":T}` | Idle means all of: no queued steps; no unconsumed `Window` input; `!mouse_down && !app.tab_drag`; every live document's workers quiet (shared `doc_workers_quiet`) and `!find.dirty`; `!update_running`; and at least one frame presented after the last step. On timeout the reply is `ok:false`, code `timeout`, with `idle_blockers` (e.g. `["doc[2].index"]`). |
| `{"ms":N}` | Pumps real frames for N ms of real time. The virtual clock advances by the same real elapsed time. This is how the watcher (`WATCH_INTERVAL_MS` = 1000, a real-time worker in `watch.odin`) gets to see a growing log, and how the 2 s autosave debounce (`main.odin:1710`) and the 4 s / 1.5 s notices pass. |

A "wait until this state holds" is done by the client, polling `wait {ms:100}` and `state`, so the exe stays small. The log-growth workflow is: append to the file, then call `wait_until("doc.lines", ">=", 1000)`.

### Virtual clock

A non-gated `app_now :: proc() -> time.Tick` replaces the eight `time.tick_now` / `tick_since` sites listed in §1. In release it is `time.tick_now()`. In drive mode it returns `drive_epoch + vclock`, which **moves only during `wait.ms`** or `clock {"advance_ms":N}`.

Consequences:
- **Caret phase is deterministic.** After any input, elapsed time is 0, so the caret is visible (`caret_blink_visible`, `doc.odin:5010`).
- **Notices persist until time is advanced,** so screenshots of them are deterministic.
- **Autosave waits for advanced time.** It never fires until the agent advances at least 2 s. That is a documented behaviour difference.
- **Harmless idle wake-ups.** The idle loop still wakes in real time for the blink (`caret_blink_wait_ms`, `doc.odin:5022`) and finds nothing changed.

### Virtual clipboard

`clipboard_set_text` and `clipboard_get_text` (`clipboard.odin:9`, `58`) branch in drive mode to a process-local buffer. The failure behaviour is preserved: the UTF-8 to UTF-16 conversion still runs first, so invalid UTF-8 still returns `false` and the cut-refuses-to-delete path (`commands.odin:1661`) still works. Commands: `clipboard {"op":"get"}` → `{"text":"…"}`; `clipboard {"op":"set","text":"…"}`. Call sites: `commands.odin:1607, 1623, 1632, 1644, 1661, 1668, 2337, 2454`.

### Dialog oracle

Every modal goes through `platform/file.odin`, plus the crash box:
- `file_save_dialog` (:511), `file_open_dialog` (:526)
- `message_error` (:590), `confirm_question` (:624), `confirm_discard` (:630), `confirm_reopen` (:646), `confirm_lossy_encoding` (:671)
- the crash box at `crash.odin:214`

In drive mode each one asks `drive_dialog_answer(kind, text)` instead of calling `MessageBoxW` or `GetOpenFileNameW`. The answer comes from a FIFO the agent fills with `dialog {"queue":[{"kind":"confirm_discard","answer":"discard"},{"kind":"save_file","path":"C:\\…\\out.txt"}]}`. An unexpected dialog gets the policy answer (`"unexpected":"cancel"` by default, or `"fail"`, which also flags the reply as an error), and every dialog is reported in `events.dialogs` as `{kind, text, answer, queued}`.

Drive mode also calls `crash_set_silent(true)` (`crash.odin:49`). A crash then ends the process, the client sees the pipe close and reports `crashed` with the crash directory, which sits under the scratch session directory (`diag.odin:55-58`).

### Shell stubs

`shell_open_url` (`file.odin:725`), `shell_reveal` (`:784`, which already has the `shell_reveal_silent` pattern at `:763-787`) and `shell_open_folder` (`:806`) record into `events.shell` and return `true` without calling `ShellExecuteW`. Without this, a Ctrl+click on a link would open the owner's browser over his game.

### `drop`

`drop {"paths":[…]}` builds a real `HDROP` (a `GlobalAlloc` `DROPFILES` with a wide double-NUL list) and injects `WM_DROPFILES`. That runs the true `DragQueryFileW` path (`window.odin:721-768`), whose `DragFinish` frees the handle. This is the "open files" primitive. The other route is the real Ctrl+O with `dialog` queued.

---

## 6. Multi-window and multi-process isolation (safety-critical)

### How instances find each other today

There are exactly two discovery calls:
- **Mutex:** `CreateMutexW("Local\\NewtpadSingleInstance")` (`instance.odin:34`, `43-45`).
- **Window class:** `FindWindowW(WINDOW_CLASS)` (`instance.odin:52`). `WINDOW_CLASS` is `"NewtpadWindowClass"` (`window.odin:123`) and is registered at `window.odin:362`.

The only write channels follow from a successful `FindWindowW`:
- `SendMessageW(WM_COPYDATA, OPEN_REQUEST)` (`instance.odin:73`)
- `AllowSetForegroundWindow` and `SetForegroundWindow` (`instance.odin:71`, `77`)

On the receiving side, `wnd_proc` accepts `WM_COPYDATA` when `dwData == OPEN_REQUEST` (`window.odin:709-720`).

### Namespacing

With `ns` validated as `[a-z0-9-]{1,32}`:

| Name | Value |
|---|---|
| Mutex | `Local\NewtpadSingleInstance.drive.<ns>` |
| Window class | `NewtpadWindowClass.drive.<ns>`, from a new non-gated `window_class_name()` used at both `window.odin:362` and `instance.odin:52` |
| Pipe | `\\.\pipe\newtpad-drive-<ns>`; a torn-off child uses `…-<ns>-w<pid>` |
| Environment | `NEWTPAD_DRIVE=<ns>` exported by the driven process, so children inherit it |

### Proof that nothing leaks, from the code

1. **Owner → driven.** The owner runs a release exe. `drive_enable` cannot run there because it is compiled out, so the owner's `FindWindowW` looks only for `"NewtpadWindowClass"`. Class lookup is exact (case-insensitive), so `"NewtpadWindowClass.drive.<ns>"` never matches, and the owner never obtains a driven hwnd. Nothing in `src` enumerates windows (no `EnumWindows`; verified by grep). With `DragAcceptFiles(false)` and real input filtered, the owner cannot reach the driven window by Explorer drop or by clicking either.
2. **Driven → owner.** A driven process creates only the namespaced mutex, so `ERROR_ALREADY_EXISTS` can come only from another driven process in the same namespace. Its `instance_send_open` calls `FindWindowW(window_class_name())`, which can find only a same-namespace window. Its `SetForegroundWindow` target is that window too, and `window_show` no longer calls `SetForegroundWindow` in drive mode.
3. **Files.** Every store path goes through `session_root` (`session.odin:306-318`): settings, `keys.txt` (`keymap.odin:464-472`), rules, themes (`theme.odin:525`), `session.txt` and backups, `windows\<pid>` stores and their locks (`session.odin:223-235`), handover files (`session.odin:119-124`), logs and crashes (`diag.odin:51-58`). `os.get_env("APPDATA")` appears only at `session.odin:311`; the only other per-user path read is fonts under `LOCALAPPDATA` (`text.odin:282`), read-only. `drive_begin` refuses to start unless `NEWTPAD_SESSION_DIR` is set **and** its `GetFullPathNameW` form is neither `%APPDATA%\Newtpad` nor inside it. It reuses the spirit of `require_scratch_session` (`test_modes.odin:7709`) and goes further than it.
4. **Children.** The tear-off (`ui_tabs.odin:648-702`) spawns `exe_path() --detach …` through `process_spawn` (`file.odin:887`), which inherits the environment. `--detach` is never primary and never calls `instance_send_open` (`main.odin:170-171`), so even an undriven child could not leak. Drive mode still needs to reach it, or it would appear normally and take focus. So `main` treats `--detach` together with `NEWTPAD_DRIVE` as a driven child: same `ns`, no-activate show, its own pipe. In drive mode `process_spawn` returns the child's pid (a gated variant), and the parent's reply reports `events.spawned:[{"pid":…,"pipe":"\\\\.\\pipe\\newtpad-drive-<ns>-w<pid>"}]`. The client can also discover pipes by listing `\\.\pipe\` with `os.listdir`.
5. **Clipboard, shell, dialogs, foreground and capture** are virtual or stubbed (§2, §5).
6. **A release build given `drive`** would otherwise fall through to `parse_args`, treat "drive" as a path and hand it to the owner's running instance. Add a tiny non-gated arm before `instance_claim`: `if len(os.args) > 1 && os.args[1] == "drive" { when !NEWTPAD_TESTS { os.exit(3) } }`. Separately, the Python client refuses any exe outside the repo's `build\` and checks the PE header's subsystem field (3 = console, i.e. debug) before launching.
7. **A drift guard.** A source-text check in `drivetest`, like `modeguardtest`, keeps this true: every occurrence of `CreateMutexW`, `FindWindowW`, `WM_COPYDATA`, `SetForegroundWindow`, `ShellExecuteW`, `OpenClipboard`, `MessageBoxW`, `GetOpenFileNameW`, `GetSaveFileNameW` and `CreateProcessW` in `src/` must be on an allow-list of known, drive-covered sites. A new cross-process channel then fails the build sweep until it is namespaced.

**Pipe ACL.** Create it with `FILE_FLAG_FIRST_PIPE_INSTANCE`, which fails if a driver in the same namespace already exists, and `PIPE_REJECT_REMOTE_CLIENTS`. Give it an explicit owner-only DACL (SDDL `D:P(A;;GA;;;OW)`), because the default pipe DACL grants Everyone read access.

---

## 7. Protocol

**Transport.** Line-delimited UTF-8 JSON over a byte-mode pipe, one connection at a time. The client connects, writes one request line, reads one reply line and disconnects. The server answers an EOF by calling `DisconnectNamedPipe` and re-arming `ConnectNamedPipe`. The maximum request line is 1 MiB; larger text should use `type {"file":"…"}`.

**Request and reply shapes.**
```json
{"id":3,"cmd":"key","chord":"ctrl+shift+l"}
{"id":3,"ok":true,"frame":233,"vclock_ms":4000,"events":{"dialogs":[],"shell":[],"spawned":[]}}
{"id":4,"ok":false,"error":{"code":"bad_chord","message":"unknown key 'sihft' in 'ctrl+sihft+l'"}}
{"id":5,"batch":[{"cmd":"key","chord":"ctrl+l"},{"cmd":"type","text":"ERROR"},{"cmd":"wait","until":"idle","timeout_ms":3000}]}
{"id":5,"ok":true,"replies":[{…},{…},{…}]}
```
A batch stops at the first error, and its reply includes the replies completed so far.

| cmd | Args | Notes |
|---|---|---|
| `hello` | — | `{"protocol":1,"version":"0.x","pid":…,"ns":"…","pipe":"…","session_dir":"…","window":{x,y,w,h,dpi,visible},"frame":n}`. The pipe exists only after the first present, so "connectable" means "ready". |
| `key` | `chord` (the keys.txt grammar), `repeat`=1, `burst`=false | The chord is parsed into `plat.Key` plus modifiers using keymap.odin's chord parser, **not** its refusal rules (Alt+F4 must be drivable). VK codes stay in platform (`key_to_vk`, the inverse of `vk_to_key` at `window.odin:206`). Bare `f10` and `alt+space` are refused. |
| `type` | `text` or `file`, `burst`=false | US-layout table in platform. |
| `mods` | `down:[…]`, `up:[…]` | Held across later commands; injects the modifier key messages. |
| `mouse` | `op`: `move`, `click`, `down`, `up`, `drag`, `wheel`; `at:[x,y]` or `on:"name"`; `button`: left, right, middle; `clicks` 1–3; `to`, `steps`=8; `notches`; `mods:[…]` | `drag` = move, down, then `steps` moves (one per frame), then up. |
| `focus` | `active:bool` | |
| `window` | `op`: `resize {w,h}`, `move {x,y}`, `minimize`, `maximize`, `restore`, `close`, `dpi {dpi}` | `resize` uses `SetWindowPos` with `SWP_NOACTIVATE`, so `WM_SIZE` reaches `on_resize`. `dpi` injects `WM_DPICHANGED` with a suggested rectangle, exercising `window.odin:797-822` without a second monitor. |
| `drop` | `paths:[…]` | Real `HDROP`. |
| `clipboard` | `op`: `get` or `set`, `text` | |
| `dialog` | `queue:[…]`, `unexpected` | |
| `clock` | `advance_ms` | |
| `wait` | `frames` \| `until:"idle"` + `timeout_ms` \| `ms` | `timeout_ms` is at most 60000. |
| `screenshot` | — (crop and zoom are client-side) | `{"raw":"…\\shot-233.bgra","w":1280,"h":720,"frame":233}` |
| `state` | `sections:[…]` | |
| `layout` | `names:[…]` | |
| `log` | `tail:N` | The base log ring, for breadcrumbs. |
| `quit` | `mode`: `close` (`window_request_close`, then the normal hot-exit save into scratch) or `kill` | The reply is sent before the close. |

Error codes: `bad_json`, `unknown_cmd`, `bad_args`, `bad_chord`, `refused_modal_chord`, `nc_drag_refused`, `no_such_widget`, `timeout`, `queue_overflow`, `capture_failed`, `foreground_changed` (a warning).

**Transcript.** The exe appends every request and reply to `<session_dir>\drive\transcript.jsonl` as `{"frame":…,"req":{…},"rep":{…}}`. This happens exe-side so that CLI calls from separate processes are captured too.

**Regression tests.** Checked into `test/drive/<name>.jsonl`, one request per line, plus three client-side pseudo-commands:
- `{"cmd":"start","files":["fixtures/app.log"],"size":[1100,700],"hidden":true,"settings":"wrap_default = true\n"}`. Fixtures are **copied into scratch** before opening, so tests never modify checked-in files; `settings` pre-seeds `settings.txt` through the real loader.
- `{"cmd":"append","file":"app.log","text":"ERROR x\n"}` grows a scratch copy.
- `{"cmd":"expect","path":"overlay.find.matches","op":"==","value":3}` and `{"cmd":"expect_pixel","at":[5,5],"rgb":"#221F1C","tol":2}`.

Run them with `python tools\drive\newtpad_drive.py replay test\drive\*.jsonl`, which exits non-zero on any failed expect or error reply. `promote <transcript> --to test\drive\x.jsonl` strips replies and rewrites scratch paths to fixture paths; the agent then hand-picks the `expect` lines.

---

## 8. Code placement, size, and compiling out of release

| File | Layer | Contents | ~Lines |
|---|---|---|---|
| `src/platform/drive.odin` (new; whole file `when NEWTPAD_TESTS`) | platform | `Drive_Input` global; `drive_enable(ns: string, hidden: bool) -> bool`; `drive_key(w: ^Window, key: Key, ctrl, shift, alt: bool, down: bool)`; `drive_char(w: ^Window, r: rune, sys: bool)`; `drive_type_rune(w: ^Window, r: rune)` (US table); `drive_pointer(w: ^Window, x, y: i32)`; `drive_button(w: ^Window, b: Drive_Button, down: bool, x, y: i32) -> (hit: int, ok: bool)`; `drive_wheel(w: ^Window, notches, x, y: i32)`; `drive_activate(w: ^Window, active: bool)`; `drive_set_mods(ctrl, shift, alt: bool)`; `drive_clock_advance(ms: u32)`; `drive_drop(w: ^Window, paths: []string) -> bool`; `drive_window_op(w: ^Window, op: Drive_Window_Op, a, b: i32) -> bool`; `drive_foreground_snapshot(w: ^Window) -> Drive_Fg`; pipe `Drive_Pipe` with `drive_pipe_open(p: ^Drive_Pipe, name: string) -> bool`, `drive_pipe_poll(p: ^Drive_Pipe, lines: ^[dynamic]string)`, `drive_pipe_reply(p: ^Drive_Pipe, line: string) -> bool`, `drive_pipe_close(p: ^Drive_Pipe)`; dialog FIFO and events; virtual clipboard; shell events; `drive_write_raw(path: string, bgra: []u8, w, h: i32) -> bool` | 550 |
| `src/platform/window.odin` | platform | filter, overrides, `window_nc_hit` extraction, `window_class_name`, wait handles, no-activate create/show, `window_get_title` | +90 |
| `src/platform/gfx.odin` | platform | `capture_armed` field, `gfx_capture_arm`, `gfx_capture_take`, shared staging/row-copy helper | +70 |
| `src/platform/instance.odin` | platform | namespaced mutex and class | +10 |
| `src/platform/file.odin`, `clipboard.odin` | platform | dialog, shell and clipboard branches; `process_spawn` pid | +70 |
| `src/program/drive.odin` (new; `when NEWTPAD_TESTS`) | program | `Drive_Args` and `drive_parse_args(args: []string) -> (a: Drive_Args, is_drive: bool, err: string)`; `Driver`; `drive_begin(d: ^Driver, a: Drive_Args) -> bool` (session-dir validation, `plat.drive_enable`, `crash_set_silent`, `message_error_set_silent`, env export); `drive_wants_frame(d: ^Driver) -> bool`; `drive_frame_begin(d: ^Driver, w: ^plat.Window, app: ^App, t: ^plat.Text)`; `drive_frame_end(d: ^Driver, rc: ^Render_Ctx, f: Drive_Frame)`; `drive_end(d: ^Driver)`; JSON parsing (`core:encoding/json`); the step queue; `drive_state_json(sb: ^strings.Builder, rc: ^Render_Ctx, f: Drive_Frame, s: Drive_Sections)`; `drive_layout_json(sb: ^strings.Builder, rc: ^Render_Ctx, names: []string)`; `drive_resolve_widget(rc: ^Render_Ctx, name: string) -> (x, y: i32, ok: bool)`; transcript | 950 |
| `src/program/main.odin` | program | about 10 `when` hook sites: after `:134` (args, plus the release `exit(3)` arm), `:157`/`:177` (detach child pick-up), `:180` (pos/size), `:296-303` (open files through `app_consume_open_requests`, `main.odin:81`), `:413` (wait condition), after `:431` (`drive_frame_begin`), after `:1678` (`drive_frame_end`), before `:1717` (`drive_end`); `app_now` at 5 sites; `Drive_Frame{session_dirty, drag latches}` built from locals | +45 |
| `src/program/app.odin` | program | `app_now` and 3 call sites | +15 |
| `src/program/doc.odin` / `main.odin` | program | `status_bar_layout_frame`; `doc_workers_quiet` moved here | +20 |
| `src/program/test_modes.odin` | program | `drivetest` (one argument, through `mode_done`) | 300 |
| `tools/drive/newtpad_drive.py` | — | client library and CLI: `start`, `stop`, `send`, `shot` (PNG), `state`, `replay`, `promote`, `kill-all`; standard library only (json, struct, zlib, subprocess, ctypes, threading, argparse, base64) | 550 |
| `tools/drive/newtpad_mcp.py` | — | JSON-RPC 2.0 over stdio (`initialize`, `tools/list`, `tools/call`); the 9 tools; inline PNG images | 300 |
| `.mcp.json` (repo root) | — | registers the MCP server | 10 |
| `test/drive/*.jsonl`, `test/drive/fixtures/` | — | seed regressions | — |

**Layer rules.** All Win32 stays in `platform`: VK codes, `SendMessageW`, `HDROP`, pipes, foreground and activation checks. `program` sees `plat.Key`, `i32`, `string` and the opaque `Drive_Pipe`. The JSON, the state and layout dumps and the command semantics live in `program`, because they name `App` and `Document`.

**Compiling out of release.** Both new files wrap their entire contents in `when NEWTPAD_TESTS {}`, the `test_modes.odin:29-31` pattern; `platform` already mirrors the constant at `file.odin:37`. Every hook in shared code is `when NEWTPAD_TESTS { if g_drive.on {…} }`, so release carries no fields, branches or strings. The non-gated pieces are pure refactors (`window_nc_hit`, `window_class_name` returning the constant, `app_now` returning `tick_now`, `status_bar_layout_frame`) plus the 3-line `drive` exit arm. Check with the release exe's size before and after: only the arm should register. `build.bat release tests` keeps the driver for measurements at `-o:speed`.

---

## 9. Task breakdown, in dependency order

Every task ends with `modeguardtest` first, then its own check, then the §7 sweep.

**T1: Platform drive core (safety first).**
- **Scope:** `drive.odin` input half; the `window.odin` filter and overrides; `window_nc_hit`; no-activate create and show; namespaced class and mutex; `key_to_vk`.
- **Test:** `newtpad drivetest` creates a real window in drive mode, never shows it, pumps it, then asserts:
  - an injected Ctrl+S yields `key_events[0] == {.S, ctrl=true}`;
  - an injected `WM_CHAR` surrogate pair yields one rune;
  - a **real** `PostMessageW(WM_KEYDOWN)` and `PostMessageW(WM_LBUTTONDOWN)`, pumped through `window_pump_events`, leave every queue empty;
  - `window_cursor_client` returns the virtual point even after `SetCursorPos`-free real moves (it never reads `GetCursorPos`);
  - two press pairs in one `clicks:2` give `mouse_count == 2`, and two separate commands give 1;
  - `window_class_name() != "NewtpadWindowClass"`, and `FindWindowW("NewtpadWindowClass")` never returns this hwnd;
  - `GetActiveWindow() == nil` after show and after every window op;
  - real `WM_NCHITTEST` returns `HTCLIENT`.
- **Sabotage:**
  - Remove the filter → the posted-message assertion fails (paste the FAIL line).
  - Revert `key_ctrl_down` to `GetKeyState` → the Ctrl assertion fails.
  - Use `SW_SHOW` in `window_show` → `GetActiveWindow` is non-nil.
  - Do **not** use `SetForegroundWindow` as the sabotage: a background-launched process lacks foreground rights, so that sabotage can never fail. Thread activation is the observable one.

**T2: Pipe, driver skeleton and CLI.**
- **Scope:** pipe server, main hooks, `hello`, `key`, `type`, `mods`, `focus`, `state` (window, tabs, doc, overlay, status), `quit`, transcript, the release `exit(3)` arm, session-dir validation, exe copy to scratch, `CREATE_NO_WINDOW`, idle-exit, parent-pid.
- **Test:** `tools/drive/selftest.py` starts a hidden instance on an empty scratch directory, types `héllo😀`, and asserts `doc.bytes == 10`, `caret.col == 7`, `modified`, and the status cell `Ln 1, Col 7`. It sends Ctrl+Z and asserts bytes return to 0. Then `quit` and process exit within 5 s.
- **Further checks:**
  - `drive` with `NEWTPAD_SESSION_DIR` unset, or set to `%APPDATA%\Newtpad`, exits with code 2 and prints the reason.
  - Bare `newtpad drive` prints usage and exits; it never falls through to the GUI (the §6 fall-through trap).
  - `build.bat release` followed by `newtpad drive --pipe x` exits 3.
- **Sabotage:**
  - Delete the `drive_frame_begin` call → bytes stays 0.
  - Delete the `APPDATA` guard → the refusal check fails.
  - Delete the release arm → the exit code is no longer 3. Run this one only with `NEWTPAD_SESSION_DIR` scratch set **and** with the owner's Newtpad not running (`Get-Process newtpad`), because it would hand "drive" to his instance.

**T3: Screenshot.** **T1–T3 are the first vertical slice:** start, screenshot, key and state, which gives the agent eyes.
- **Scope:** capture before present, the raw file, the Python PNG encoder, crop, zoom and scale.
- **Test:**
  - The pixel at (5,5) equals `g_theme[.Bg_Base]` sRGB ±1. The test reads the theme through `state.settings` and the Dark theme constants.
  - A screenshot taken after typing "X" differs from the one before it inside the editor rectangle and nowhere in the tab strip.
  - Two screenshots with no input between them are byte-identical; this is where the virtual clock is first needed.
  - Hidden and visible renderings of the same script are pixel-identical in the client area.
  - The PNG decodes: the test re-reads it with a minimal stdlib PNG reader.
- **Sabotage:**
  - Move the copy after `Present` → the before/after or identical-twice assertions fail.
  - Drop `RowPitch` handling → the image shears and the pixel check fails.

**T4: Mouse and layout.**
- **Scope:** `mouse` (all ops), `on:` resolution, `layout` with every producer in the §4 table, menu-item probing, `status_bar_layout_frame`.
- **Test (the seam test this repo asks for):** at window sizes 318×240, 1280×720 and 1920×1150, for every widget returned by `layout`, click its centre through the real frame loop and assert the named effect. Examples: `tab[i]` → `active == slot`; `tab[i].close` → tab count −1; `status.cell[k]` → that cell's command effect; `menu.item[k]` → that command; `palette.row[k]` → its command; `caption.close` → process exit. Also: Shift+click extends the selection; an Alt+drag gives a column block; a wheel of 3 notches gives `top_offset` > 0.
- **Sabotage:**
  - Offset `tabs_layout`'s `close_x` by `TAB_CLOSE_W` in the dump only → the close click misses and the test fails. This proves the dump is verified against clicks rather than trusted.
  - Make `window_nc_hit` wrong for `HT_CLOSE` → `caption.close` fails.

**T5: Determinism and side channels.**
- **Scope:** `app_now` and the virtual clock, `wait frames/idle/ms`, `clock`, the virtual clipboard, the dialog oracle, shell stubs, `drop`.
- **Test:**
  - Read `GetClipboardSequenceNumber()` before and after Ctrl+A, Ctrl+C, Ctrl+V; it must be unchanged, and `clipboard get` returns the text. This check cannot pass while the real clipboard is touched.
  - Ctrl+W on a dirty tab with nothing queued returns promptly with `events.dialogs[0].kind == "confirm_discard"` and the tab still open. A hang here is the failure mode.
  - Ctrl+click on a URL gives `events.shell[0]` and no browser.
  - A notice is still active after 10 s real and gone after `clock advance 4100`.
  - Log growth: append 500 lines to a scratch log, then `wait_until doc.lines >= …` within 3 s.
  - `drop` of two files opens two tabs with the first one active (`main.odin:97`).
- **Sabotage:**
  - Bypass the clipboard branch → the sequence number moves.
  - Bypass the oracle → the `wait` times out (blocked on `MessageBoxW`), and the client reports `unresponsive`.
  - Revert one `app_now` site to `tick_now` → the "still active after 10 s" assertion fails.

**T6: Multi-window and isolation.**
- **Scope:** `NEWTPAD_DRIVE` propagation, the driven `--detach` child, `events.spawned`, pipe discovery, same-namespace second-launch hand-off, and the source-text allow-list guard.
- **Test:**
  - Drag `tab[1]` to y = `TAB_STRIP_H + 2×tab height` → `spawned` has one entry, the child's `hello` returns the dragged document, the child's `GetActiveWindow` is nil, and the parent has one fewer tab.
  - Run two namespaces `a` and `b` at once; launching `newtpad drive --pipe a f.txt` a second time hands `f.txt` to `a` and exits; `b` is unchanged.
  - The allow-list guard passes.
- **Sabotage:**
  - Remove `NEWTPAD_DRIVE` inheritance → the child has no pipe and the test fails, rather than leaving a stray window up.
  - Revert `window_class_name` to the constant → the cross-namespace assertion fails. This one is safe, because it is checked only via `FindWindowW` against namespace `b`, never against the owner's class.
  - Add a dummy `FindWindowW` in an unlisted file → the guard fails.

**T7: MCP server, replay and documentation.**
- **Scope:** `newtpad_mcp.py` (the 9 tools named in the brief, with `newtpad_mouse` covering every op and `newtpad_state` taking `sections`); `.mcp.json`; `replay` and `promote`; 3 seed regressions (Ctrl+L filter on a fixture log; line-number toggle plus a screenshot pixel check; tear-off); documentation.
- **Documentation updates:**
  - CLAUDE.md "Verifying a change": the "this environment cannot inject GUI input" sentence is now false.
  - `development-loop.md` §6: the new traps (the exe copy, never driving a release exe, `--hidden` for sweeps).
  - The HANDOFF §7 sweep gains `replay test\drive\*.jsonl` and `drivetest`, because a mode nothing runs is worse than no mode.
- **Test:** an MCP smoke script pipes `initialize`, `tools/list` and `tools/call newtpad_start/type/screenshot/stop` into the server and validates the JSON-RPC shapes and the PNG magic.
- **Sabotage:** change an `expect` value in a seed transcript → `replay` exits 1 with the failing path printed.

---

## 10. Risks and open questions for the owner

Each is a decision with a recommended answer.

- **R1. Maximize activates.**
  - **The problem:** `ShowWindow(SW_MAXIMIZE)` (`window.odin:869`) is documented to activate the window, and Windows has no non-activating maximize.
  - **What probably happens:** a background process cannot take the foreground, so it likely activates only within our thread and does not disturb the game. That is unverified.
  - **Recommendation:** allow maximize and restore in drive mode, keep the T1 `GetActiveWindow` and foreground guard on every window op, and if T1 measures any foreground change, refuse `maximize` in drive mode.
- **R2. GPU use while gaming.**
  - **The problem:** a second D3D11 device presents at vsync only while frames are being requested; idle costs nothing (the loop blocks).
  - **Recommendation:** default **visible** at `--pos 2560,32` for interactive sessions (the owner can watch); `--hidden` for replays and the sweep. Make the position configurable in one place: the client's `DEFAULT_POS`, overridable by the `NEWTPAD_DRIVE_POS` environment variable or the MCP server's `--pos`.
- **R3. Virtual clock or real time.**
  - **Recommendation:** virtual by default, with real time only inside `wait.ms`.
  - **Cost:** autosave and notice expiry need explicit time advances. That is a documented behaviour difference, and the price of byte-identical screenshots.
- **R4. Keyboard layout.**
  - **The problem:** `VkKeyScanW` would follow the owner's layout and change from machine to machine.
  - **Recommendation:** a built-in US table (about 40 lines). Characters not in it go through `WM_CHAR` only, as an IME would.
  - **Do not** call `LoadKeyboardLayout`; it can alter the user's input-language list.
- **R5. Dependencies.**
  - **Recommendation:** use `core:encoding/json` for request parsing. It is Odin core, debug-only and compiled out, so it does not count against the "couple of single-file libraries" bar. Output uses a `strings.Builder`, plus `json.marshal` for `Settings`.
- **R6. Taskbar presence.**
  - **The problem:** `WS_EX_NOACTIVATE` removes the taskbar button, so the owner cannot see or close a stuck driven window from the taskbar.
  - **Recommendation:** no taskbar button. Cover a stuck window with `--idle-exit 900` (self-close when no command arrives for 15 minutes), `--parent-pid` (self-close when the MCP server dies) and `newtpad_drive.py kill-all`.
  - **Do not** add `WS_EX_APPWINDOW`; one click on its button would activate the window.
- **R7. Exe copy versus running in place.**
  - **Recommendation:** always copy into scratch; otherwise the locked exe blocks every rebuild.
  - **Cost:** the agent must restart the driven instance after rebuilding, so `newtpad_start` reports the exe's build time.
- **R8. Text-position targeting.**
  - **The gap:** no general offset-to-pixel producer exists.
  - **Recommendation:** defer. Agents click via `layout` names and screenshot coordinates. If a reusable producer is needed, write it as a real `doc_offset_rect` that the caret draw also uses, never as a driver-only computation (Shape B).
- **R9. Update checks over the network.**
  - **The situation:** the update check is manual only (`update.odin:325`). A driven palette command could still reach `http_get` (`http.odin:183`).
  - **Recommendation:** in drive mode, have `http_get` return a canned "no update" and record a shell/network event. A driven run then never touches the network.
- **R10. Granting MCP to the agent.**
  - **Recommendation:** a project-level `.mcp.json` launching `python tools\drive\newtpad_mcp.py --exe build\newtpad.exe`. It takes effect after a Claude Code restart, which the owner does once. The shell CLI works without it.

### Critical files for implementation
- `E:\Code\Newtpad\src\platform\window.odin`
- `E:\Code\Newtpad\src\program\main.odin`
- `E:\Code\Newtpad\src\platform\gfx.odin`
- `E:\Code\Newtpad\src\platform\instance.odin`
- `E:\Code\Newtpad\src\platform\file.odin`

Other files the plan touches: `E:\Code\Newtpad\src\platform\clipboard.odin`, `E:\Code\Newtpad\src\program\app.odin`, `E:\Code\Newtpad\src\program\doc.odin` (status bar layout at :1170, line and column at :4356 and :4418), `E:\Code\Newtpad\src\program\ui_tabs.odin` (:197, :592, :672), `E:\Code\Newtpad\src\program\session.odin` (:306), `E:\Code\Newtpad\src\program\test_modes.odin` (:29, :7709, :7746, :7975), `E:\Code\Newtpad\build.bat`, and the new files `E:\Code\Newtpad\src\platform\drive.odin`, `E:\Code\Newtpad\src\program\drive.odin`, `E:\Code\Newtpad\tools\drive\newtpad_drive.py`, `E:\Code\Newtpad\tools\drive\newtpad_mcp.py` and `E:\Code\Newtpad\test\drive\`.

---

## Owner decisions (Wyatt, 2026-12-09)

- The test window goes on the right monitor (DISPLAY2, x=2560, y=32). The driver must not move the real pointer, use SendInput, or take focus.
- R1 to R10 are accepted as recommended.
