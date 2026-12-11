# UI direction D "Hearth" — build plan

**Spec:** [`docs/ui-spec/newtpad-ui-spec-v1.md`](../../ui-spec/newtpad-ui-spec-v1.md) (rewritten
2026-12-11 for D). **Prototype:** `docs/ui-redesign/direction-d/`. **Base:** v0.117.0.
**Process:** `docs/development-loop.md` for every batch — spec section → plan → subagent per
task → review → whole-branch review → sabotage → HANDOFF entry → merge → install → release.

Each batch below ships alone as a coherent release. Each lists scope, files, layout producers,
tests, sabotages, risks, size (S ≤ 1 day, M 2–4 days, L a week or more of agent work), and a
**picture gate**: the screenshots that go to Wyatt's phone before the merge. Pictures come from
the hidden driver (`newtpad drive --pipe … --hidden`, `screenshot`), light and dark, at 100 % and
150 %, unless a batch says otherwise. No picture is taken on his main screen.

## Order, and where it differs from the brief

The brief proposed seven batches. This plan has nine, for two reasons:

1. **Chrome text is split from the pipeline (batches 1 and 2).** Switching the chrome to
   proportional text touches every width in every widget (`label_cw` / `chord_cw` are read by
   every producer). That is a different risk from a shader field and a palette, and it is what
   makes every later batch possible. Done once, across all widgets, it also means no release ever
   shows two chrome fonts.
2. **The question dialog is split from Settings (batches 7 and 8).** Replacing `MessageBoxW`
   makes ~21 callers asynchronous, among them `request_close_tab`'s save / discard. That is a
   data-loss path (CLAUDE.md priority 1) and gets the full review loop; the Settings sheet is
   ordinary UI and should not share its review.

| # | Batch | Size | Ships as |
|---|---|---|---|
| 1 | Palette, theme roles, Follow Windows, rect stroke, draw list | M | new colours on today's shapes |
| 2 | Chrome text (Segoe UI Variable, proportional) and icons | L | today's shapes in the new face |
| 3 | The title-bar row: menus + card tabs + captions + narrow rule | L | D's top of the window |
| 4 | Menus, submenus, context menus, palette | L | D's menus |
| 5 | Footer and flyouts | M | D's bottom of the window |
| 6 | Find card and matching-lines band | M | D's search |
| 7 | In-app question dialog and notices | L | no more Win32 message boxes |
| 8 | Settings sheet and Font screen | M | D's Settings |
| 9 | Focus regions, high contrast, editor details, empty state | M | D complete |

## Half-old, half-new screens

These cannot be avoided; each is listed with how the batch hides it.

| After batch | What is mixed | How it is hidden |
|---|---|---|
| 1 | D's colours on v0.117.0 shapes (square menus, pill tabs, status bar) | The roles change everywhere at once; old shapes in new colours read as one app. The status bar keeps `Bg_Panel` (now D's `frame`), so it still has a fill until batch 5. |
| 2 | Segoe UI chrome on old shapes; old Settings page | All chrome text changes in one release. The Settings page, Font page and history panel switch face too. |
| 3 | D's title bar over the old status bar, old menus | The new row's menus open today's dropdown (restyled by batch 1's colours). The `Menu bar` setting is added as a row in today's Settings page. |
| 3–6 | Notices still in the status bar line | They already are today; batch 7 moves them. |
| 1–6 | Win32 message boxes | Batch 1 sets `DWMWA_USE_IMMERSIVE_DARK_MODE`; the boxes look as they do today. |
| 1–7 | Keyboard-only Settings page | It takes D's colours, face and rows (batch 2); batch 8 replaces it. |

## The renderer extraction

CLAUDE.md lists `src/renderer` as an 8-line stub and its extraction as owed work. **Recommendation:
start it in batch 1, narrowly, and finish it after batch 9 as its own batch.**

- Batch 1 creates `renderer.Draw_List` (ordered rect / glyph-run / icon / scissor commands,
  merged into one draw per run of a kind) and `renderer.flush`, and moves the **chrome** to it.
  D multiplies small rects (cards, lifts, borders, chips); without batching, the draw-call count
  grows with every batch. The editor and preview keep calling `quads_draw` / `shaped_draw`.
- After batch 9 (batch 10, M, not part of D): move the editor and preview to the draw list, move
  `quads.odin`'s pipeline and the glyph pass from `platform` into `renderer`, and leave
  `platform` with the device, swap chain and DirectWrite only. Doing it during D would put a
  rewrite of the hottest draw path under a visual redesign's review, where the pictures hide its
  bugs.

---

## Batch 1 — palette, theme roles, Follow Windows, rect stroke, draw list (M)

**Scope (spec §1, §2.4, §17.2 partly, §19.1, §19.3):**
- D's values for every existing role in Dark and Light (§1.1, §1.2's state roles).
- The 14 new roles with derivations (§1.2), in `Color_Role`, `THEME_DERIVED` and `theme_derive`.
- `theme_parse_hex` accepts `#rrggbbaa`.
- The `Md_*` twins that freeze the preview (§1.4); every `markdown*.odin` read of a chrome role
  moves to its twin.
- Follow Windows (§1.6): the reserved name, the registry read, `WM_SETTINGCHANGE`
  "ImmersiveColorSet", `DWMWA_USE_IMMERSIVE_DARK_MODE`, the default for a new settings file only.
- `Quad.stroke` and the shader term (§19.1); the focus ring becomes one instance.
- `renderer.Draw_List` + `flush` for chrome (§19.3).

**Files:** `program/theme.odin`, `program/settings.odin`, `program/markdown*.odin` (role reads
only), `platform/quads.odin` (struct, HLSL), `platform/window.odin` (DWM attribute,
`WM_SETTINGCHANGE` forwarding), `platform/` registry read (new small proc), `renderer/renderer.odin`,
`program/main.odin` (chrome draws through the list), `program/draw_trace.odin` (size assert stays 64).

**Producers:** none changed. (`theme_resolve` is not a layout.)

**Tests:**
- `themetest` extended: every new role resolves in all four built-ins and in a file with only
  `base dark` + `accent #00ff00` (derived roles follow); `#rrggbbaa` parses; a 7-digit and a
  9-digit value round-trip.
- NEW `follow_windows_test`: `theme_resolve` with a fake registry value 0 / 1 / missing; a
  settings file with `theme_name=Dark` stays Dark; a missing settings file resolves Follow
  Windows.
- `mdparitytest` + `mdcontshot`: preview pixels before and after, with the page colour masked,
  are identical in Dark and Light. **This is the proof of §1.4.**
- `quadsdftest` extended: a stroke instance's coverage at the centre is 0 and at the ring is
  ~1, on the headless GPU; a 64-byte `size_of(Quad)` assert.
- `drawcount`: the chrome's draw calls fall (the number is recorded in HANDOFF, then asserted ≤ in
  every later batch).
- Contrast: a test computes every pair in §1.1 / §1.2 and fails under 4.5 : 1 (text) or 3 : 1
  (Control_Border, thumb, caret).

**Sabotages:** read one preview role from its chrome role again → `mdparitytest` must fail;
drop the stroke term → `quadsdftest` must fail; set light `Text_Muted` to the prototype's
`#8F877B` → the contrast test must fail.

**Risks:** an `Md_*` twin missed (caught by the pixel test); the DWM attribute is a no-op before
Windows 10 20H1 (harmless).

**Picture gate:** the editor with a log file, a menu open and the find bar open, light and dark;
the same Markdown file in Split in v0.117.0 and in this build side by side (the preview must look
the same).

## Batch 2 — chrome text and icons (L)

**Scope (§2.5, §2.6, §3):**
- `Font_Set.UI` = Segoe UI Variable Text 400, new `.UI_Semibold` 600, fallback Segoe UI.
- `chrome_text`, `chrome_text_w`, `chrome_text_fit(.Middle/.End)` over `shape_run`.
- `ui.Metrics.measure` replaces `label_cw` / `chord_cw`; every producer that read them now
  measures (`status_bar_layout`, `tabs_layout`, `menu_layout`, `palette_layout`,
  `find_controls`, `settings_draw`, `md_column_control`, `segmented_layout`, `button_layout`).
- `field_layout` (glyph x-stops) for the find, replace and palette fields: caret, selection, click.
- The icon table, `icon_raster`, `Font_Set.Icon` atlas keys; caption glyphs drawn with it.
- The Interface font setting is removed (`ui_font_family` ignored on load).

**Files:** `platform/text.odin`, `platform/shape.odin`, `ui/control.odin`, NEW `program/icons.odin`
(table + raster), every producer above, `program/settings.odin`.

**Producers changed:** all listed above (inputs only: widths come from `measure`). NEW
`field_layout` (`src/ui`).

**Tests:**
- `odin test src/ui`: `pack`, `button_layout`, `segmented_layout` with a fake `measure` (fixed
  advance and a proportional table).
- `metricstest`, `dpitest`: at 100–200 %, chrome px = round(size·s); the `.UI` face resolves
  (and resolves to Segoe UI when the variable font is forced missing).
- Seams: `tabseamtest`, `menuseam`, `ctxmenuseamtest`, `statusbartest`, `palettetest`,
  `findalltest`, `settingstest` all pass unchanged in shape — drawn == clickable with
  proportional widths.
- NEW `fieldseamtest`: for strings with i / W / CJK / an emoji, a click at each glyph stop puts
  the caret at that index, and the drawn caret x equals the stop.
- NEW `icontest`: each icon rasterised at 16, 20, 24, 28 px has coverage inside its bounding box
  only, and a stroke's centre pixel ≥ 0.9; the atlas key differs per px.
- Exe size: `tools\exe_kind.ps1` release size recorded; growth ≤ 16 KB.

**Sabotages:** leave one producer on a fixed advance → its seam test must fail on a string with
`W` and `i`; offset `field_layout`'s stops by half a glyph → `fieldseamtest` must fail.

**Risks:** missed width sites (the seam tests are the net); Segoe UI Variable named-instance
lookup through `GetFirstMatchingFont` unverified on Windows 10 — test the fallback on a VM or by
forcing it; proportional text costs more per frame (measure with `drawcount` timing).

**Picture gate:** File menu, palette with results, status bar, Settings page — light and dark, at
100 % and 150 %; one picture of all 22 icons at 16 px in both themes.

## Batch 3 — the title-bar row (L)

**Scope (§4, §5, §16):** `title_bar_layout` with merged and own-row modes; card tabs with the dirty
dot, close slot, overflow `+N ▾`, `+`, drag reorder and tear-off restyled; the app mark; search
button; caption buttons with icon glyphs; inactive-window colours; the narrow rule and the
360 × 240 floor; caption holes published to `window_nc_hit`; the `Menu bar` setting (added as a
row in today's Settings page); `show_menu_bar=0` migrates; the `>_` button and the "Commands"
item go. Dropdowns are today's (restyled by batches 1–2).

**Files:** NEW `ui/titlebar.odin`, NEW `ui/tab.odin` (`tab_layout`), `program/ui_tabs.odin`,
`program/menu.odin` (title rects → layout), `platform/window.odin` (`window_nc_hit` reads the
published rects; `window_min_size`), `program/settings.odin`, `tools/gen_icon` (check against 16a).

**Producers:** NEW `title_bar_layout`, `tab_layout`. REMOVED: `tabs_layout`'s geometry,
`menu_title_rect`, `menu_bar_command`.

**Tests:**
- NEW `captionseamtest` (§4.7): 13 widths × 4 scales × 2 modes × {1, 4, 12} tabs — every pixel
  of the row: drawn as a control ⇔ `HTCLIENT`; caption buttons ⇔ their HT code; else
  `HTCAPTION`.
- `tabseamtest` rewritten on `tab_layout`: card, close slot and dot drawn == clickable.
- NEW `narrowtest`: the §5 order at every width from 1600 down to 360 in 8 px steps — nothing
  overlaps, the active tab is always visible, items drop only in the listed order, the drag area
  ≥ its minimum.
- Driver walk (`tools/drive`): open 12 files, drag a tab, tear one off, close a dirty one
  (today's inline prompt stays until batch 7), maximise by double-clicking the drag area,
  `layout` dump checked.
- `menutest`: Alt, Alt+F, ← → still reach every menu in both modes.

**Sabotages:** drop the gaps between tabs from the published rects → `captionseamtest` must fail;
let a tab shrink below 96 → `narrowtest` must fail; return `HTSYSMENU` for the mark →
`captionseamtest` must fail.

**Risks:** Windows 11 snap layouts depend on `HTMAXBUTTON` from `WM_NCHITTEST` (built today; the
test guards it); a wrong `HTCLIENT` / `HTCAPTION` split makes the window undraggable or tabs
unclickable — the highest-ranked risk of D; `on_resize` must recompute the layout before
publishing (the nested-resize path of §6au).

**Picture gate:** the row at 1400, 900, 600, 440 and 360 px; own-row mode at 1400; a dirty tab, a
hovered dirty tab (×), the overflow; light and dark at 150 %; the window inactive.

## Batch 4 — menus, submenus, context menus, palette (L)

**Scope (§6, §7):** `menu_panel_layout` in `src/ui`; 12 px panels with lift; icons, key hints,
checks, disabled reasons; the submenu widget (120 ms rest, flip); the three menus of §6.4 (Encoding
and Help menus go); context menus restyled with "name the word" labels; the palette's sections,
icons, sub text, empty state, scrim; the Recent files and File type picks restyled.

**Files:** NEW `ui/menu.odin`, `program/menu.odin` (item tables, `Menu_Item.sub`),
`program/palette.odin`, `program/commands.odin` (labels; few or no new ids).

**Producers:** `menu_layout` → `menu_panel_layout` (`src/ui`); `palette_layout` geometry →
`src/ui`.

**Tests:** `menutest`, `menuseam`, `ctxmenuseamtest`, `palettetest` on the new producers;
NEW `submenutest` (open by rest, keep open across a diagonal path, close on another row, flip
at the right edge, ← → Esc); every command reachable from a menu or Settings (a table check over
`Command_Id`); no menu taller than a 720 px window (assert); driver walk of all three menus.

**Sabotages:** close the submenu immediately on leaving its parent row → the diagonal-path case
must fail; remove one row from View → the reachability check must fail.

**Risks:** the submenu is a new interaction with timing; `Command_Id` is `u8` (~185 used) — keep
submenu rows as payloads, not ids.

**Picture gate:** File, Edit (with Lines ▸ open), View (with Theme ▸ open), the editor context menu
on a selected word, the palette empty and with "sav" typed — light and dark.

## Batch 5 — footer and flyouts (M)

**Scope (§13):** `footer_layout`; quiet cells with hover reveal; the Write · Split · Read and
Text · Table switches; `picker_layout` and the four flyouts; Ln/Col opens Go to line; the
status-bar fill and border go; errors stay in the footer line until batch 7 moves them.

**Files:** NEW `ui/footer.odin`, NEW `ui/picker.odin`, `program/doc.odin`
(`status_bar_layout` → caller), `program/main.odin` (the inline status-bar draw goes).

**Producers:** `status_bar_layout` → `footer_layout` (`src/ui`); NEW `picker_layout`.

**Tests:** `statusbartest` on `footer_layout`: always cells never move when hover cells appear;
cells drop in order at narrow widths; hit = full 28 px; NEW `pickertest` (anchor, flip, keyboard,
filter); flyout actions change the tab (reopen as encoding goes through today's confirmation).

**Sabotages:** lay the right side out from the left → "always cells never move" must fail.

**Risks:** hover-reveal can flicker at the footer edge (1 s linger); notices still render in the
footer line — keep them readable on `Bg_Base`.

**Picture gate:** footer at rest, hovered, with a non-UTF-8 file, Markdown in Split; each flyout
open — light and dark.

## Batch 6 — find card and band (M)

**Scope (§12, §14):** `find_card_layout`; the Options menu and active chips (S2 = A); All tabs as a
chip; no-results and regex-error states; replace row; ensure-visible obstruction;
`filter_band_layout` with the sentence, nearby-lines switch, Show all lines, progress hairline;
gap rows; current-hit colours (`Find_Match_Current`, `On_Match_Current`, ring).

**Files:** NEW `ui/find.odin`, `program/find.odin`, `program/doc.odin` (`filter_banner_band`,
`filter_gap_label`), `program/main.odin` (inline find and banner draws go).

**Producers:** `find_controls` / `find_actions` / `find_input_box` → `find_card_layout`;
`filter_banner_band` → `filter_band_layout`.

**Tests:** `findalltest` (13 widths × 3 scopes) on the card; NEW: a hit under the card is
scrolled clear; chip fold at narrow widths; the band's top edge equals the editor's text top in
the gutter, wrap and hit-test (one input); 10 GB progress (existing big-file modes) shows the
hairline and "so far".

**Sabotages:** ignore the card rect in ensure-visible → the obstruction test must fail.

**Risks:** the card covers text at the top right; ensure-visible must treat it as an obstruction
and the horizontal scroll too.

**Picture gate:** find with two chips on, no results, a regex error, replace, All tabs; the band on a
log file with gap rows and the nearby-lines switch on — light and dark.

## Batch 7 — question dialog and notices (L, full review loop)

**Scope (§11.5, §11.6):** `question_layout` and the async `Question` continuation; every
`MessageBoxW` caller except `crash.odin` moved; wording per §11.5 after each caller's real choices
are checked; `message_error` → Error notices with actions; `notice_layout` card with timers;
notice strings to sentences; tests that grep notice text move to `notice.id`; the driver's
`drive_trip` stubs become `drive answer`.

**Files:** NEW `ui/question.odin`, NEW `ui/notice.odin`, `platform/file.odin` (the boxes go),
`program/commands.odin` (`request_close_tab` and the `confirm_question` callers), `program/update.odin`,
`program/main.odin`, `program/test_modes.odin`, `tools/drive/*`.

**Producers:** NEW `question_layout`, `notice_layout`.

**Tests:** for every former call site, a headless mode drives each answer and checks the outcome
(saved / discarded / cancelled, file bytes on disk); closing the window or the session saving
while a dialog is up loses nothing (the dirty tab survives in the session store); Esc = Cancel;
focus starts on Cancel when the primary loses data; notice timers pause on hover.

**Sabotages:** drop the continuation on window close → the "nothing lost" test must fail; make
Enter = Close without saving → the discard test must fail.

**Risks:** **data loss** — a continuation that never runs, or runs against a closed tab; re-entrancy
(a second close request while a dialog is up must queue, not stack); ~21 call sites.

**Picture gate:** each dialog, light and dark; an Error notice with actions; a Success notice.

## Batch 8 — Settings sheet and Font screen (M)

**Scope (§11.1–§11.4, §11.7):** `settings_sheet_layout`; switch, stepper, select, checkbox
producers; the groups of §11.3 with the new settings (Theme segments + More themes per S3 = A,
Menu bar, Reading font) and the removed ones; the Font screen inside the sheet with a breadcrumb;
narrow-window nav as segments; History restyled.

**Files:** NEW `ui/sheet.odin`, `ui/control.odin`, `program/settings.odin`, the font page,
`program/history*.odin`.

**Producers:** NEW `settings_sheet_layout`, `switch_layout`, `stepper_layout`, `select_layout`,
`checkbox_layout`.

**Tests:** `settingstest` on the sheet: every row's control drawn == clickable at 3 sizes ×
2 scales; every setting in `Settings` has a row (table check) except the removed ones; each control
changes its setting and `settings.txt` round-trips; a legacy `preview_font` and
`show_menu_bar=0` migrate.

**Sabotages:** remove a row → the table check must fail.

**Risks:** the sheet must not take keys meant for the editor beneath (modal); a select's menu over
the sheet uses the menu producer.

**Picture gate:** each of the five groups, light and dark; the Font screen; the sheet at 600 px wide.

## Batch 9 — focus regions, high contrast, the rest (M)

**Scope (§8, §9.4–9.5, §15, §17.2, §18):** F6 / Shift+F6 regions, Tab inside regions, focus trap
and return, the one focus ring; high contrast from `GetSysColor`; scrollbars (8 px rounded thumb)
on `scrollbar_layout`; the split divider on `split_layout`; the column control restyle; editor
padding 20 / 24 and the 76-column prose measure; log error rows; the empty-tab hint; tooltips.

**Files:** `program/main.odin`, NEW `ui/scrollbar.odin`, `ui/split.odin`, `program/theme.odin`,
`program/markdown.odin` (column control only), `program/doc.odin` (wrap origin).

**Producers:** `vscrollbar_geo` / `hscrollbar_geo` → `scrollbar_layout`; `md_divider_rect` →
`split_layout`; the wrap producer gains the measure origin.

**Tests:** NEW `focustest` (F6 visits regions in order and skips hidden ones; every control in
each region reachable by Tab; the ring rect equals the control's layout rect); NEW `hctest` (a
fake high-contrast state maps every role per §17.2); `gutterdrawtest` and the wrap seams with the
measure on; `splittest` on `split_layout`.

**Sabotages:** draw the ring from a recomputed rect → `focustest` must fail.

**Picture gate:** the full window in high contrast (Windows' "Night sky" colours); a Markdown file
with the 76-column measure; the empty tab; keyboard focus on a tab, a footer cell and a find chip.

---

## Risk register (ranked)

| # | Risk | Batch | Mitigation |
|---|---|---|---|
| 1 | **Merged title row hit-testing**: tabs, menus and drag area share a row; a wrong split makes the window undraggable or controls dead; snap layouts need `HTMAXBUTTON`. | 3 | One producer publishes the rects; `captionseamtest` classifies every pixel; picture gate at five widths. |
| 2 | **Async questions lose data**: a dropped continuation or re-entrant close. | 7 | Full review loop; per-site outcome tests incl. bytes on disk; queue, never stack. |
| 3 | **Proportional chrome widths**: any site still on `label_cw` mis-hits. | 2 | `measure` replaces the fields (compile errors find the sites); every seam test reruns. |
| 4 | **Per-monitor DPI**: icon raster sizes, stroke widths, lift offset, caption holes after `WM_DPICHANGED`. | 2, 3 | Rasters keyed by px and rebuilt with the atlas; `dpitest` + `captionseamtest` at 5 scales; a 1440p ↔ 1080p drag in Wyatt's pass. |
| 5 | **Perf**: D adds many rects; draws are unbatched today. | 1 | Draw list in batch 1; `drawcount` ceiling asserted in every batch; ≤ 1 ms chrome build at 4K. |
| 6 | **Segoe UI Variable on Windows 10** and the DirectWrite named-instance lookup. | 2 | Fallback to Segoe UI / Semibold; a forced-fallback test; a Windows 10 VM check before release. |
| 7 | **The preview moves** when chrome roles change. | 1 | `Md_*` twins; pixel comparison with the page colour masked. |
| 8 | **Exe size**: icons, rasteriser, new widgets. | 2–9 | ≤ 8 KB for icons; size recorded each batch via `tools\exe_kind.ps1`; limit 3 MB (2.31 MB now). |
| 9 | **Notice-string tests** break when wording changes. | 7 | Tests match `notice.id`, not English. |
| 10 | **`Command_Id` is `u8`** (~185 used). | 4 | Submenu choices are payloads; no new ids without need. |
| 11 | **User theme files** change look through `base` inheritance. | 1 | Intended (§1.5); one line in the release notes. |

## Out of scope

- The rendered Markdown document (it stays matched to Obsidian); the table grid's design.
- An accent setting; Teal and Amber.
- Anything from direction B.
- Windows' "Text size" scaling of chrome; a UI Automation provider (screen readers).
- New commands that do not exist today: New window, Save all, defaults for new files' encoding and
  line endings.
- Mica, acrylic, blur, any animation not in §18.1.
- Retuning syntax colours to the prototype's.
- The crash reporter's dialog (it stays a Win32 box).
- Per-extension document icons and a tray icon (§16, owed separately).
- The full renderer extraction (batch 10, after D).
