# SPEC 1: Context (right-click) menus on every surface

## 1. What exists today

**Declaration.**
- A menu row is a `Menu_Item` (`menu.odin:79-113` [FS]): `cmd`, `checked(app,it)`, `enabled(app)`, `payload`, `text`. A row with `cmd == .None` is a separator.
- Context menus are package-level slices: `preview_menu_items` `:688`, `table_header_menu_items` `:715`, `tab_menu_items` `:792`.
- Labels come from `command_table[cmd].title`. The chord column comes from `command_chord(it.cmd)` (`:1592`), and a disabled row's reason replaces it (`item_disabled_reason` `:1172`).

**State and target.**
- `Menu_State` (`:802-907`) holds `ctx`, `ctx_items`, `ctx_x/y`, and three loose target ints: `ctx_col`, `ctx_tab`, `ctx_payload`.
- `menu_init` (`:912-926`) never initialises `ctx_tab`, so it is 0 at startup. That is U-04's root.

**Opening.**
- `menu_open_ctx` (`:1276`) pre-arms the first enabled row (`:1289-1296`) even on a mouse open. That contradicts the `item` field's own contract (`:814-818`: only a keyboard open pre-arms).
- `menu_open_tab_ctx` (`:1320`) hard-codes y to the bar's bottom edge.
- `menu_open_at` (`:1233`) is the bar's entry point and clears `ctx`.

**Layout producers.** One layout is held by convention across six procs, not by one struct:
- `menu_origin` `:1447`
- `menu_dropdown_rect` `:1648`: flips up `:1700-1708`, slides x `:1709`
- `rows_fitting` `:1809`, `item_h` `:1717`
- `menu_vbar` `:1779`, `menu_item_at` `:1966`, `menu_dropdown_hit` `:2018`
- `dropdown_w` `:2061`, `menu_gutter` `:2046`

Two defects in that set:
- **Seam defect.** `menu_dropdown_rect` sums row heights with `MENU_ITEM_H if it.cmd != .None else MENU_ITEM_H*0.4` (`:1654`). `item_h` gives a `.None` row that carries text a full row (`:1718`). So the filter dropdown's search row is measured 0.4 high by the box and 1.0 high by the draw and the hit-test.
- `menu_scroll_to_item` (`:1954`) is still called from the draw (`:1519`). The comment at `:1945-1948` admits it breaks the CLAUDE.md rule.

**Dismissal.**
- `menu_close` `:968`; focus loss at `main.odin:547-550` [FS].
- `menu_hit_test` (`:1059-1115`) reacts only to `mouse_pressed` (`:1060`). It consumes every left click while a dropdown is open (`:1085-1111`).
- `consume_click` (`:1122`) also clears the middle flag, but only on a left press. So:
  - a right press never dismisses (U-02);
  - a middle press while a tab menu is open falls through to `tabs_hit_test` (`ui_tabs.odin:436`), which can close the very tab the menu targets.

**Keyboard: broken for every context menu.**
- `key_route` routes to `Ctx.Menu` (`commands.odin:1099-1113` [FS]), and Esc reaches `.Menu_Close`.
- `.Menu_Item_Next/Prev` (`commands.odin:≈2564-2570`) calls `menu_open_at(app, 0)` whenever `open < 0`, which is always true for a context menu. **Down replaces any context menu with the File dropdown.** `menu_open_at`'s comment at `menu.odin:1234-1242` describes this shape.
- `.Menu_Activate` (`≈2737-2745`) requires `open >= 0`, so **Enter does nothing** on a context menu.
- `menu_step` (`:1221`) indexes `menus[mi]` only.
- Result: today's three context menus are mouse-only.

**Right-press readers.**
- The platform sets `mouse_right_pressed` on `WM_RBUTTONDOWN` (`platform/window.odin:1153-1173`).
- It is read in three places:
  - `tabs_hit_test` (`ui_tabs.odin:455-484`) activates the tab, then opens its menu;
  - the table header (`main.odin:936-940` [FS]);
  - the preview (`main.odin:962-969` [FS]).
- It is cleared unconditionally by `window_clear_oneshot_presses` (`platform/window.odin:714`), called at `main.odin:982` [FS] (`:981` [main]).
- The editor press (`main.odin:1311-1338` [FS]) and the filter press (`:1298-1308`) both sit below that clear.
- **Confirmed:** the editor text area, gutter, grid body cells and filter view have no right-click handling. Audit 11 (`11-table-ui.md:428-432`) agrees.

**No keyboard opener.**
- There is no `Key` for VK_APPS (`platform/window.odin:240-253`).
- A bare or shifted F10 arrives as `WM_SYSKEYDOWN` and is handed to `DefWindowProc` by `key_belongs_to_windows` (`:273-276`, used at `:1092-1095`). So Shift+F10 never reaches the key queue.

**U-04 is still open on [FS].**
- `command_in_palette` (`palette.odin:113-156`) excludes only the six sorts.
- `command_needs_menu_target` (`commands.odin:≈1397-1411`) lists 14 commands, but only `command_from_name` (`keymap.odin:291`) reads it.

**Dispatch rule.**
- Menu picks run as `doc = frame_command(mcmd, …)` (`main.odin:662-665`).
- HANDOFF §6df (`HANDOFF.md:9392-9396`): "The planned context menu is the next dispatch site and must go through `frame_command` or that check fails."

**Precedent for a pinned target** [FT]: `palette_pick_target` (`palette.odin:221-226`) finds the document by `gen` by walking `app.docs`, never through a stored pointer. `palette_execute`'s `.Pick` arm (`:797-812`) does nothing if that document is gone.

**Verdict: one generic "menu at a point with a target" can serve every surface.** `menu_items` / `menu_origin` (`:1435-1453`) are already anchor-agnostic. What is missing:
- a typed target instead of three ints;
- one `Menu_Layout` struct;
- keyboard navigation for context menus;
- a single right-press reader;
- a keyboard opener.

## 2. The target model

**Rule:** a context menu acts on a `Menu_Target` captured when it opens, never on "the active document's caret at click time later".

```odin
Menu_Surface :: enum u8 {None, Tab, Table_Header, Table_Filter, Editor, Gutter, Preview, Table_Cell, Filter}

Text_Target   :: struct {off: int, anchor, cursor: int, block: bool, link: Link_Hit, has_link: bool}
Gutter_Target :: struct {line_start, line_no: int, anchor, cursor: int}        // the line the press selected
Preview_Target:: struct {a, b: Md_Pos, on: bool, link_text: string, link: Link, has_link: bool} // link_text App-owned (copied)
Cell_Target   :: struct {row, col, fs, fe: int}                                // fs/fe: the field's byte span (table_cell_at)
Header_Target :: struct {col: int}
Tab_Target    :: struct {slot: int}
Filter_Row_Target :: struct {tg: Filter_Target, anchor, caret: int, all, focus: bool, filter_gen: u64}

Menu_Target :: struct {
	surface: Menu_Surface,
	doc_gen: u64,   // the target document, found BY GEN (palette_pick_target precedent); never a stored pointer
	epoch:   u64,   // doc.offset_epoch at capture (below)
	v: union {Text_Target, Gutter_Target, Preview_Target, Cell_Target, Header_Target, Tab_Target, Filter_Row_Target},
}
// Menu_State: ctx_col and ctx_tab are DELETED; `target: Menu_Target` replaces them.
// ctx_payload stays: it names a row inside the filter dropdown, not a target.
```

**A new `Document.offset_epoch: u64`.**
- Bumped by every write that can invalidate an existing byte offset: `pt_edit_replace`, `apply_snapshot`, `doc_reload_forced` (it does `doc^ = fresh` and deliberately keeps `gen`, so `gen` cannot tell a reload apart), and `doc_recover_from_fault`.
- **Not** bumped by `doc_absorb_append`. An append never moves an earlier offset, and a menu open on a growing log must survive the watcher's once-a-second absorb.
- `revision` cannot serve here: an append bumps it (`tail.odin:93-107`).

**Commands declare their target class once, in the command table.**

```odin
Command_Target :: enum u8 {Active, Menu}            // zero = Active
Command :: struct {title, category: string, target: Command_Target}
command_needs_menu_target :: proc(cmd: Command_Id) -> bool {return command_table[cmd].target == .Menu}
// command_in_palette (palette.odin:113): `if command_needs_menu_target(cmd) {return false}` first.
```

That closes U-04's class by construction. Every `.Menu` command is out of the palette and out of `keys.txt` through one column, and a new targeted command cannot be added without choosing its class.
- `.Menu`: `Tab_Reveal`, `Tab_Copy_Path`, `Tab_Close_This`, `Tab_Close_Others`, the six `Table_Sort_*`, `Table_Filter_Open/Toggle/All/Clear`, and the new `Open_Link_At`, `Copy_Cell`, `Copy_Row`.
- `.Active` (the default): everything else.

**How commands receive the target.** `command_dispatch` keeps its signature.

```odin
menu_open_target  :: proc(app: ^App, items: []Menu_Item, x, y: f32, tg: Menu_Target, keyboard := false) // replaces menu_open_ctx/menu_open_tab_ctx; pre-arms a row only when keyboard
menu_target_doc   :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool)  // by gen over app.docs
menu_target_valid :: proc(app: ^App) -> bool  // doc live by gen; for doc surfaces it is ACTIVE; epoch equal; Filter: filter_gen equal
menu_target_apply :: proc(app: ^App) -> bool  // re-imposes the snapshot, or refuses with app_note("[THE MENU'S TARGET CHANGED - right-click again]")
menu_target_col   :: proc(app: ^App) -> (col: int, ok: bool)       // Header/Cell/Table_Filter surfaces only
menu_target_tab   :: proc(app: ^App) -> (doc: ^Document, slot: int, ok: bool)
menu_run_pick     :: proc(app: ^App, it: Menu_Item, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) // ONE route for click and Enter
@(require_results)
frame_menu_command :: proc(it: Menu_Item, app: ^App, window: ^plat.Window, text: ^plat.Text, rows: int) -> ^Document // = menu_run_pick + app_active
```

What `menu_run_pick` does:
1. Close the menu.
2. For an `.Active` command on a document surface, call `menu_target_apply`. That writes the captured selection back onto the target document:
   - Editor/Gutter: `doc.anchor/cursor`;
   - Filter: `fsel` (via `filter_sel_set` or a direct restore, as in `filter_return_apply`);
   - Preview: `md_sel_a/b/on`.

   The existing command then reads exactly what was right-clicked.
3. Dispatch.

`.Menu` commands read `menu_target_*` instead. Each accessor checks `surface`, so a stale or mismatched target refuses instead of defaulting to column 0 or slot 0.

**Why the apply step is needed.** With the menu open, the keyboard goes to `Ctx.Menu`, and clicks outside are consumed. But the find worker's first merge can still auto-select a match (`f.jumped == false`), moving the document selection under an open editor menu. Typed characters also still reach the find field (see §6).

**Stale-target handling.** This is the v0.92.0 use-after-free class.
- The target never holds a `^Document`; it resolves by gen at every use.
- `app_activate` (`app.odin:250`, the single route every tab switch takes per §6di): close a context menu whose `doc_gen` is not the new active document's.
- `app_close` (`app.odin:395`): close it when the closed document is the target.
- `doc_take_disk_change` needs nothing: a reload bumps `offset_epoch`, and the pick refuses.
- A query change while a filter menu is open bumps `filter_gen`; the pick refuses.
- `window.dpi_changed`: close (all metrics change).

## 3. Right-click semantics

| Surface | Press inside the selection | Press outside |
|---|---|---|
| Editor | Keep the selection. Inside a live column rectangle also keeps it (`block_active`). | `doc.cursor = doc.anchor = off`; `md_sel_clear`; `block_clear`. Same as every editor in 02-competitors B1. |
| Gutter | Inside a multi-line selection: keep it. | Select the whole line (`doc_select_line_at`, the triple-click proc), matching VS Code and N++. |
| Filter view | Keep `fsel`. | `filter_sel_set(off, false)`, `focus = true`. The same as a left Place (`frame_filter_select`, `main.odin:2270`), through `filter_target_at`. |
| Preview | Keep `md_sel`. | Collapse it to the press point. |
| Grid cell / header | n/a | n/a. A cell open for editing is settled first (`table_edit_settle`). |
| Tab | n/a | Unchanged: activates, then opens (`ui_tabs.odin:455-477`). |

Other cases:
- **Shift+F10 / Menu key** open the menu for the focused surface:
  - at the caret (the editor's or the filter's);
  - at the cell being edited;
  - at the preview selection's start;
  - otherwise at the content's top-left.

  It uses `keyboard = true`, so row 0 is pre-armed with the accent fill (§6's "two selection colours").
- **Right press while the left button is held** (any drag latch, or `mouse_down`): ignored and cleared.
- **Right-button drag:** no gesture. The menu opens on the press, as the three existing menus do. Release is ignored, so a right-release over a row does not pick it.
- **Right press while an overlay is open:**
  - Over an open menu: inside → ignored. Outside → close it, then treat the press as a fresh right-click at that point (native Explorer behaviour). This fixes U-02.
  - Palette open → dismiss the palette, consume, no menu (the palette is modal, `main.odin:631-646`).
  - History panel: a press over the panel is consumed; elsewhere it proceeds.
  - Settings and Font pages: nothing.

## 4. Item lists

**One rule for disabled versus hidden.**
- Each surface has a fixed skeleton. A row the surface owns is greyed when it cannot act, with a reason where one exists (the tab menu's precedent, `menu.odin:765-768`).
- Only rows about *what is under the pointer* (a link) appear or disappear.
- The chord sits on the right through `command_chord`, already drawn at `:1592`. Targeted commands have none.

**Editor text** (`editor_ctx_items`), with or without a selection:
- Cut `.Cut`, Copy `.Copy` (both greyed without a selection, `has_sel`), Paste `.Paste`, Select All `.Select_All`
- separator
- Find `.Find_Open`, Filter Lines `.Filter_Open` (both seed their query from the selection)
- [on a link or file path only] separator, Open Link (**new** `.Open_Link_At`)
- Cut from the list: Undo/Redo, Delete, Sort Lines, Remove Duplicate Lines, Format Document, Word Wrap, Toggle Bookmark, Copy Link, Search the Web. Each has a chord and a menu-bar home; principle 3.
- Nothing for brackets or words.

**Gutter** (`gutter_ctx_items`): Copy, Cut, separator, Toggle Bookmark `.Bookmark_Toggle`. All existing. The press selected the line, so these act on it. "Go to Line" is cut: you are on it.

**Tab strip:** unchanged, four rows (`tab_menu_items`; the contents were "decided once" with Wyatt, `menu.odin:756-763`). Retargeted to `Tab_Target`.

**Status-bar cells:** no menu; they stay click-only. Every cell already is one command, and §13 says "Every cell is clickable". A menu per cell would duplicate that. A right press on the bar is consumed.

**Markdown preview:** today's Copy, Select All, separator, `.Toggle_Preview` (the "switch view" row), plus Open Link `.Open_Link_At` on a link (`md_preview_link_at`). Cut: Copy as Markdown, Scroll Editor to Here.

**Table grid cell** (`table_cell_ctx_items`):
- Copy Cell (**new** `.Copy_Cell`), Copy Row (**new** `.Copy_Row`)
- separator
- Sort Ascending `.Table_Sort_Asc`, Sort Descending `.Table_Sort_Desc` (aimed at the cell's column)
- separator
- Filter Column… `.Table_Filter_Open`, Clear Filter `.Table_Filter_Clear`
- Cut: Edit Cell (a left click already does it), Copy Column, Filter to This Value.

**Header cell:** `table_header_menu_items`, unchanged, on a `Header_Target`.

**Find-bar fields:** none in V1. There is no field selection model, so Cut and Copy have nothing to act on, and Paste already has Ctrl+V (`.Find_Paste`).

**Filter view** (`filter_ctx_items`):
- Copy `.Copy`, Select All `.Select_All`
- separator
- Show Context (Spec 2's `.Filter_Context_Toggle`, checkable), Go to Line in Document `.Filter_Jump`
- separator
- Toggle Bookmark `.Bookmark_Toggle`
- [on a link] Open Link `.Open_Link_At`
- Cut: Copy Line Number, Filter by Selection, Clear Filter.
- Until Spec 2 lands, Show Context is absent, not greyed. The skeleton grows with the feature.

**New commands, each justified against "fight options":**
- `Context_Menu`: the keyboard opener (Apps / Shift+F10). Plumbing; excluded from the palette like `Menu_*`.
- `Open_Link_At` (`.Menu`): the link under the pointer is not addressable by the caret when the press landed inside a selection. `Open_Link` reads the caret line (`commands.odin` `case .Open_Link`).
- `Copy_Cell`, `Copy_Row` (`.Menu`): audit T-07, "nothing can be copied from the grid". There is no non-menu equivalent.
- Every new `Command_Id` also needs an arm in [FS]'s exhaustive `filter_cmd_class` switch (`commands.odin:≈1567-1609`). The compiler enforces this.

## 5. Layout

**One producer:**

```odin
Menu_Row_Rect :: struct {i: int, y, h: f32}     // i = index into the item slice
Menu_Layout :: struct {
	x0, y0, w, h, items_y0: f32,
	top, count: int,
	rows: []Menu_Row_Rect,      // context.temp_allocator, rebuilt per call
	vbar: Vbar, lane: f32, gutter, pad: f32,
}
menu_layout :: proc(t: ^plat.Text, app: ^App, width, height: f32) -> Menu_Layout
```

- The draw, `menu_item_at`, `menu_dropdown_hit`, `menu_hover_item`, `menu_wheel`, `menu_scroll_mouse` and the driver's `layout` query all read it. `menu_dropdown_rect` and `rows_fitting` become its internals.
- Its height sum uses `item_h` (fixing the `:1654` mismatch).
- `menu_scroll_to_item` moves to the input phase, after keys and before the draw.

**Context-menu anchor.**
- The top-left goes at the pointer (or the keyboard anchor).
- If `ox + w > width`, flip left: `x0 = ox - w`. That is §6's "flip left if it would leave the work area", applied to the pointer.
- Then `x0 = max(0, x0)`. The existing up-flip stays for the vertical axis.

**Bounds are the window's client area.**
- The menu is an overlay in our own swapchain, not a popup HWND (immediate-mode, one D3D surface: CLAUDE.md, locked decisions). It cannot cross the window edge.
- Multi-monitor spans and negative screen coordinates are therefore irrelevant: everything is client coordinates.
- Per-monitor DPI: sizes are `sx()` at the window's DPI; a DPI change closes the menu.
- Max height is the window. The existing scrollbar (`menu_vbar`) handles a short window. There is no row cap: `MENU_MAX_ROWS` stays filter-dropdown-only.
- **No submenus in V1.**

**Keyboard.**

```odin
menu_step_items :: proc(app: ^App, items: []Menu_Item, from, dir: int) -> int
```
- `.Menu_Item_Next/Prev` use `menu_items(app)` when `ctx` is set.
- `.Menu_Next/Prev` do nothing on a context menu.
- `.Menu_Activate` on a context menu runs `menu_run_pick(ctx_items[item])`.
- Esc closes.

## 6. Input routing

```odin
Ctx_Press :: enum u8 {None, Swallow, Editor, Gutter, Filter, Preview, Table_Cell, Table_Header}
ctx_press_route :: proc(is_text, table: bool, md_mode: Md_Mode, filter_owns, overlay, left_down, gutter_on: bool,
                        mx, my, chrome_top, rows_top, content_bottom, gutter_clip_x, ed_right: f32, on_header: bool) -> Ctx_Press  // pure; pressroutetest
frame_context_press :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, char_w: f32, drawn, trows: int, kbd: bool)
doc_caret_point :: proc(doc: ^Document, t: ^plat.Text, px, char_w: f32, drawn: int) -> (x, y: f32, ok: bool) // visible_next walk; seam-tested against doc_draw's cx,cy
```

**Where it runs.**
- `frame_context_press` is the only reader of `mouse_right_pressed` below the tab strip.
- It sits above the clear at `main.odin:982` [FS] and replaces the header and preview readers (`:936-940`, `:962-969`).
- The tab strip keeps its own reader (`ui_tabs.odin:455`).
- `press_route` is not changed. It is the left button's decision; the right button gets its own route.
- `Drag_Latches` (`main.odin:2031`) is unaffected: a right press never touches `mouse_down`.

**Platform.**
- `Key.Apps` for VK_APPS.
- `WM_SYSKEYDOWN` F10 with Shift held → `Key.Apps`, `return 0`, not `DefWindowProc`.
- Binding `{.Apps, false, false, .Editor, .Context_Menu}`, reachable from `.Find` and `.Filter_List` through `resolve_key`'s Editor fallback.

**Overlay and Esc chain.**
- The menu is the top level of the Esc chain: Esc closes only the menu.
- A click outside **dismisses and is consumed.** §6 of the UI spec is silent; the existing code consumes (`menu.odin:1085-1086`, "as native menus do"). Keep it.
- A middle press while a dropdown is open is consumed too (extend `consume_click`).
- A right press outside closes the menu and is passed through to `frame_context_press`.
- **Typed characters while a context menu is open are swallowed.** Today the character loop (`main.odin:505-542`) edits the document or the query behind an open menu.

**Driver names** for the `mouse`/`layout` work on the live-driver branch (T4), all from `menu_layout`:
- `ctxmenu`: the panel rect.
- `ctxmenu.item[k]`: k is the index into the item slice, separators included and reported as `{sep: true}`, so indices are stable per surface. Each reports `{x, y, w, h, cmd: "<Command_Id name>", enabled, hover, kbd}`.
- `ctxmenu.vbar`: when shown.
- `ctxmenu.target`: `{surface, doc_gen}`.

## 7. Tests (each sabotage is run and its FAIL output recorded)

1. **`ctxmenuseamtest`.**
   - Matrix: every surface's list; windows 360×240, 800×600, 3000×2000; scale 1.0, 1.25, 1.5, 2.0; anchors at the four corners, at the edges ±1px, and centre.
   - For every row k: the draw-trace rect (`menu_draw_dropdown` writes a `Menu_Draw_Trace`, like `Draw_Trace`) equals `menu_layout().rows[k]`.
   - `menu_item_at` at the centre gives k; 1px above or below gives not-k; the lane gives -1.
   - Flip cases: `x0 + w <= width`, `x0 == ax - w`, `y0 + h <= height`.
   - Sabotages:
     - the draw takes y from `menu_origin` → the flip cases fail;
     - drop the lane exclusion → lane points pick a row;
     - restore the 0.4 label sum → the filter dropdown's last row fails.
2. **`ctxmenutargettest`.**
   - (a) Editor menu on tab A with selection `alpha`. Ctrl+Tab through `key_route` closes it. The clipboard sink is unchanged.
   - (b) Menu on A, then `app_consume_open_requests` makes B active → the menu is closed; `.Menu_Activate` runs nothing. Sabotage: remove the close in `app_activate` → Copy copies from B → FAIL.
   - (c) Tab menu on slot 2; middle-click closes slot 2; pick Close Tab → refused, every other tab survives. Sabotage: resolve by slot instead of gen → the tab that `app_add` put in that slot is closed.
   - (d) Find auto-select moves the selection while the menu is open → Copy yields `alpha`. Sabotage: skip `menu_target_apply`.
   - (e) A disk append while open → Copy still works. A rewrite → refused with the note. Sabotage: bump `offset_epoch` in absorb → (e)'s append case fails.
3. **`ctxmenusurfacetest`.**
   - A table of {surface, fixture, press point, expected effect per item}.
   - Each case runs `frame_context_press`, clicks `ctxmenu.item[k]` at the centre of its `menu_layout` rect through `menu_hit_test`, then `frame_menu_command`.
   - It asserts the effect against the captured target, deliberately placed where it differs from any other caret.
   - A coverage check fails if any row of any `*_ctx_items` slice has no expectation.
   - The clipboard goes to a `NEWTPAD_TESTS` sink, never the real one (§6dg Owed).
4. **`palettetest`:** for every `Command_Id`, `!(command_in_palette(c) && command_needs_menu_target(c))`. Sabotage: drop the check → 8 FAIL on [FS] today (four `Tab_*`, four `Table_Filter_*`), and more with the new commands.
5. **`stalefocustest` source guard (comments stripped).**
   - `mouse_right_pressed` appears in `main.odin` code only inside `frame_context_press`.
   - Menu picks appear only as `doc = frame_menu_command(`.
   - `menu_open_ctx(` and `ctx_tab` are gone.
6. **`pressroutetest`:** the `ctx_press_route` truth table.
7. **`keytest`:**
   - On an open context menu, Down / Up / Enter / Esc navigate its own rows. Sabotage: restore the `open < 0 → menu_open_at(0)` arm → "Down replaced the context menu with File".
   - `.Apps` and Shift+F10 resolve to `.Context_Menu`.
8. **Driven** (once T4 lands): right-click text, `layout` gives `ctxmenu.item[k]` rects, click `ctxmenu.item[1]` by name, check the virtual clipboard.

## 8. Tasks, in dependency order

- **C1. Editor menu, Cut/Copy/Paste/Select All, end to end.**
  - `Menu_Target` (Editor variant), `offset_epoch`, the `Command.target` column with U-04's palette check.
  - `ctx_press_route`/`frame_context_press`, taking over the header and preview readers unchanged.
  - The editor press rule; `editor_ctx_items` with four rows; `frame_menu_command`/`menu_run_pick`/`menu_target_apply`.
  - Close in `app_activate`/`app_close`; swallow characters.
  - Keyboard navigation for context menus (the Down/Enter bugs).
  - Tests 2(a, b, d, e), 4, 5, 6, 7, and 3 limited to the editor.
- **C2. `Menu_Layout` as one producer.** Horizontal flip, scroll resolution out of the draw, the height-sum fix, close on DPI change. Test 1.
- **C3. Migrate the tab, header, filter-dropdown and preview menus onto `Menu_Target`.** Delete `ctx_col`/`ctx_tab`; `.Menu` commands read the accessors. Test 2(c).
- **C4. Keyboard opener.** Platform `Key.Apps` and Shift+F10, `.Context_Menu`, `doc_caret_point` (seam-tested against `doc_draw`'s `cx, cy`).
- **C5. Gutter menu.**
- **C6. Filter-view menu.** Needs [FS] merged; consumes `filter_target_at` / `filter_target_caret`.
- **C7. Grid cell menu,** `Copy_Cell`, `Copy_Row` (T-07).
- **C8. Link rows and `Open_Link_At`** on the editor, filter and preview menus.
- **C9.** Driver widget names, the full `ctxmenusurfacetest`, HANDOFF entry.

## 9. Risks and open decisions (my recommendation first)

1. **Tab switch while a menu is open:** close the menu (recommended; native behaviour, and no invisible-target class), or act on the captured tab A.
2. **Gutter right-click selects the line:** yes.
3. **Status cells and find fields get no menu in V1:** yes.
4. **Grid gains Copy Cell and Copy Row; "filter to this value" is cut:** yes.
5. **Right press outside an open menu reopens at the new point:** yes. The alternative is close only.
6. **Shift+F10 via `WM_SYSKEYDOWN` interception.** Risk: whether `DefWindowProc` still starts the F10 menu loop on the key-up is unverified. Measure it with the driver, which refuses F10 today (`drive.odin:474`); the Apps key alone is the fallback.
7. **Links: "Open Link" only;** Copy Link Address is cut.

**Overlaps with Spec 2 and the in-flight branches:**
- `commands.odin`: `Command_Id`, `command_table`, bindings, `filter_cmd_class`. Spec 1 adds `Context_Menu`, `Open_Link_At`, `Copy_Cell`, `Copy_Row`; Spec 2 adds `Filter_Context_Toggle`.
- `palette.odin` `command_in_palette`: also touched by [FT]'s Pick mode and [FS]'s fix round (`palette_execute` Goto).
- `main.odin` around `:936-982`, near [FS]'s filter press block `:1298`.
- `doc.odin`'s `Document` struct: `offset_epoch` here, `filter_ctx` in Spec 2, `file_type` in [FT].
- `app.odin` `app_activate`: [FS] already edits its latch drop at `:259`.
- `test_modes.odin`, everyone.
- Sequencing: merge [FS], then [FT], then C1.

### Critical files for implementation
- E:\Code\Newtpad\src\program\menu.odin
- E:\Code\Newtpad\src\program\main.odin
- E:\Code\Newtpad\src\program\commands.odin
- E:\Code\Newtpad\src\program\app.odin
- E:\Code\Newtpad\src\platform\window.odin

---

**Citation legend (both specs).**
- **[FS]** is `feat/filter-selection`: worktree `E:\Code\Newtpad\.claude\worktrees\agent-aae82ab6b430ef0bb`, HEAD `7b514aa`, plus its uncommitted fix-round working tree. `git status` showed `commands/doc/find/links/main/palette.odin` modified. While I was reading, line numbers in `doc.odin`, `find.odin` and `commands.odin` moved between two greps. Proc names are the stable reference; `≈` marks lines from that live tree.
- **[FT]** is `feat/file-type`: worktree `…\agent-ac270dfd606f74e85`, HEAD `4093f91`.
- **[main]** is `E:\Code\Newtpad` at v0.96.0.
- Paths are under `src/program/` unless they say otherwise.

---

## Owner decisions (Wyatt, 2026-12-09)

- §9.1: a tab switch while a menu is open closes the menu.
- Menu size: the short lists in §4 stand.
- §9.4 is changed: the table cell menu ALSO gets "Filter to This Value" (a new `.Menu` command that filters the cell's column to the cell's value). Copy Cell and Copy Row stay.
- All other §9 items stand as recommended.
