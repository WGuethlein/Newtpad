# Newtpad UI specification v2 — direction D, "Hearth"

The target look of Newtpad from v0.118 on. It replaces the 2026-07 v1 text section by section and
keeps v1's numbering, so a citation such as "ui-spec §4.1" or "§9.3" still lands on the section
that now answers it. The companion `newtpad-ui-spec-v1.html` shows the tokens, type, radii and
icons, and the pictures. The build order is
[`docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`](../superpowers/specs/2026-12-11-ui-hearth-plan.md).

Every section starts with a three-line note: what was **kept**, what was **changed**, what was
**dropped**, and why. Read that note before you quote a section that existed in v1.

Sources, in order of authority: the owner's decisions (§0), the D prototype
(`docs/ui-redesign/direction-d/index.html`, its README and `shots/`), this text, the code at
v0.117.0. The prototype is HTML and draws with a browser; where it does something the quad
renderer cannot, this text says what is drawn instead, and this text wins.

---

## 0. How to use this document

> **Changed from the 2026-07 spec:** kept "target state, not an audit", "values not code shape",
> and every lock except one. Changed: the menu-bar lock (merged row by default), the shell, and the
> accessibility lock now names the grey it forces. Dropped: Monaspace Argon/Neon and the 2a shell.
> Why: the owner chose direction D on 2026-12-11 and answered four questions (below).

**This is a target state.** Unlike v1 it was written against the code at v0.117.0, so most
sections name the procedure that draws a thing today and the producer that will own it. Where it
says "today", that is a fact about v0.117.0; where it says "target", it is the deliverable.

- **Values are the deliverable, code shape is advice.** Struct and procedure names in §4–§19 that
  do not exist yet are proposals. Sizes, colours, role names, wording and behaviour are binding.
- **If the code and this document conflict on what exists, the code wins. On what should exist,
  this document wins** unless the owner says otherwise (the rule from `README.md`).
- **One layout per widget** (CLAUDE.md, HANDOFF §6j) is part of every widget section: each names
  its single `*_layout` producer and which layer it lives in. **`ui` decides where things are and
  `program` decides what they look like**: geometry in `src/ui` (pure arithmetic over `f32`,
  `odin test`-able), paint and state in `src/program`.
- Sizes are logical pixels at 96 DPI (100 %). §3 says how they scale.

**Shell (target):** one 40 px title-bar row — app mark · File Edit View · raised-card tabs · `+` ·
drag area · search · caption buttons — over the editor, and a 28 px quiet footer with no border
and no fill. Floating surfaces (menus, palette, find card, flyouts, notices, the Settings sheet,
the question dialog) are raised cards with a 1 px border, a 12 px corner and a flat 3 px "lift".

### 0.1 Locks

| | Lock | Source |
|---|---|---|
| Look | **Direction D "Hearth"**: C's structure (tabs on top, File / Edit / View visible, footer facts are buttons) with A's character (warm neutrals, one accent, calm spacing, Settings as a sheet). Not Windows-native looking. **Nothing from direction B.** | Owner, "D is the base" |
| Accent | **Clay** `#B0542A` light / `#E5946A` dark. One accent, state only. No accent setting (§11.4). | Owner, Q1 = A |
| Menu bar | **Ships visible. By default File / Edit / View share the title-bar row with the tabs.** A setting moves them to their own 30 px row. *Amends v1's "menu bar ships visible": the menu stays visible; its row is merged by default.* The v1 "Show menu bar: off" mode is removed (§11.4). | Owner, Q2 = A + "setting toggle? I personally like the same row" |
| Tabs | **Raised card**: a small rounded card, detached from the bar. | Owner, Q3 = A |
| Footer | **Quiet**: position and file type always; tab size, line endings, encoding on hover or when unusual; every cell is a button with a flyout. | Owner, Q4 = A |
| Theme | **Default Follow Windows**; Light and Dark as choices. Dark is C's near-neutral dark, warmed (§1). | Owner: theme "should follow windows" |
| Serif | **No serif by default.** "Reading font: Sans / Serif", default Sans. | Owner: "I DO NOT want serif on markdown by default, you can make it a setting" |
| Preview | **The rendered Markdown document is not redesigned.** It stays matched to Obsidian (ui-spec-gaps C7, HANDOFF §6dr–§6dv). Only the chrome around it changes. The Obsidian Dark / Light themes stay. | Owner |
| Settings | **A centred sheet over the dimmed editor**, mouse-first real controls. | Owner (from A) |
| Audience | General Windows users who replace Notepad. Conventions beat cleverness. | Owner, v1 |
| Title bar | The app owns it (§4.1's checklist). | v1, kept |
| DPI | 1440p + 1080p side by side; rounding rules are hard rules (§3). | v1, kept |
| Big files | The filter stays smooth to 10 GB; no modal, ever (§14). | v1, kept |
| Themes | May use any colour. Warn once, never clamp (§17). | v1, kept |
| Motion | 50 ms, five places (§18). | v1, kept |
| Accessibility | **WCAG AA (4.5:1) for all text that is not disabled**, 3:1 for non-text controls. This lock is why the quiet grey is darker than the prototype's (§1.1, picture `s1-quiet-grey.png`). | v1, kept |
| Questions | No Win32 message box for a question the app asks. One in-app dialog (§11.5). The crash reporter is the one exception. | D |

### 0.2 Open questions (the work proceeds on the default)

Each has a picture in `docs/ui-redesign/direction-d/shots/`. The prototype does not decide these,
and each changes what gets built.

| # | Question | Picture | Default |
|---|---|---|---|
| S1 | The quiet grey (footer, shortcuts, hints, descriptions): AA-adjusted, or the prototype's lighter grey that fails AA in light? | `s1-quiet-grey.png` | **A**, AA grey `#6F675B` / `#A09B93` |
| S2 | Find options: an Options menu plus a chip for each option that is on, or four chips always visible? | `s2-find-options.png` | **A**, menu + active chips |
| S3 | Obsidian Dark / Light and `.theme` files: a "More themes" list beside the three segments, or one list for everything? | `s3-theme-list.png` | **A**, segments + list |
| S4 | In a narrow window, do the tabs or File / Edit / View give way first? | `s4-narrow-window.png` | **A**, tabs first, menus last |

### 0.3 The owner's decisions of 2026-12-13

From `docs/ui-redesign/decisions/answers-2026-12-13.md` (questions and pictures in
`decisions-2026-12-13.md`). Each one is also an "Amended 2026-12-13" note in the section it changes.
Where this list and older text below disagree, this list wins.

| # | Decision | Section |
|---|---|---|
| D01 | The app icon is §16a's (as built in v0.130.0). | §16 |
| D02 | The app mark and the icon use **radius 3**, not 2. | §4.5, §16 |
| D03 | **No 76-column prose measure.** Wrapped text uses the window width. | §8 |
| D04 | In Split, the preview's first line stays **16 px** below the title row (the editor's is 20). | §9.4 |
| D05 | The find card's Tab order is **fields first** (Find, then Replace), then buttons and chips. | §12.1, §18.2 |
| D06 | **Lift** light `#3C2C1C2E`, dark `#0000008C`. | §1.2 |
| D07 | **Scrim**, dark: `#000000B3`. | §1.2 |
| D08 | **Scrim**, light: `#30241845`. | §1.2 |
| D09 | The footer's **Write · Split · Read** shows only on a tab whose type has a reader (Markdown, HTML); **Text · Table** only on CSV / TSV (delimited) tabs. | §13.1 |
| D10 | The Font screen keeps the preview first. | §11.7 |
| D11 | Tabs shrink to 96 px before "+N". | §4.4 |
| D12 | **No scrollbar when the whole file fits.** | §8 |
| D13 | Duplicate line **Ctrl+Shift+D**, Delete line **Ctrl+Shift+K**, Reopen closed tab **Ctrl+Shift+T**. | §6.4 |
| D14 | `keys.txt` may name Shift (`ctrl+shift+k = Delete_Line`). | §6.4 |
| D15 | Save as **Ctrl+Shift+S**, Format document **Alt+Shift+F** (VS Code's Shift+Alt+F), Wrap log lines at fields **Alt+Shift+Z**. | §6.4 |
| D16 | The tooltip words as built are accepted. | — |
| D17 | Markdown opens in **Write** and CSV / TSV in **Text** by default; the Settings rows change it. | §11.3 |
| D18 | The default text font is **Consolas**. | §11.3 |
| D19 | Link titles as tooltips in the preview: **not built**. | §9.2 |
| D20 | The Settings font list does not change while the sheet is open. | §11.3, §11.7 |

The wording reviews W01 (question dialogs), W02 (notices) and W03 (Settings labels) are approved
as written.

---

## 1. Theme files

> **Changed from the 2026-07 spec:** kept the role system, `base dark|light` inheritance, the
> five palette rules and "warn, never clamp". Changed: every neutral and the accent of the built-in
> Dark and Light themes, 14 new roles, `#rrggbbaa` in theme files, Follow Windows. Dropped: the
> paste-ready v1 files (they described the old look). Why: D's surfaces (frame, sunk, press, lift,
> scrim) have no role today, and a themer cannot change what has no name.

### 1.0 What a role is, today and after

Today (`src/program/theme.odin`) a theme is `[Color_Role][4]f32`, 56 roles, four built-ins
(`THEME_BUILTINS`: Dark, Light, Obsidian Dark, Obsidian Light), files in `%APPDATA%\Newtpad\themes\`
parsed by `theme_load_file`: a `base <name>` line picks the built-in to inherit, then
`role #rrggbb` lines overlay it; roles in `THEME_DERIVED` the file did not set are recomputed by
`theme_derive`. **All of that stays.** The changes:

1. **New roles** (table 1.2). Each has a derivation, so a nine-line theme file still works and a
   file written for v0.117.0 still loads (it gets D's shapes in its own colours).
2. **`theme_parse_hex` accepts `#rrggbbaa`** as well as `#rrggbb`. Only `Lift` and `Scrim` are
   meant to be translucent; an alpha on any other role is applied and named once in the contrast
   notice (§17), never clamped.
3. **Store alphas, not resolved hex** (v1 §1.3) is now literal: `Lift` and `Scrim` are stored with
   their alpha and composited by the GPU.
4. **The Markdown preview stops reading chrome roles** (1.4), so D can change the chrome without
   changing a preview pixel.

### 1.1 Neutrals and text — existing roles, new values

D's token names (the prototype's CSS variables) are kept in the first column so the prototype,
the README and this text can be read side by side. Ratios are WCAG contrast, computed.

| D token | Role (existing) | Light | Dark | Used for |
|---|---|---|---|---|
| `frame` | `Bg_Panel` | `#F3F0EA` | `#201F1E` | Title bar, own menu row, settings nav column. *Not the footer any more.* |
| `editor` | `Bg_Base` | `#FCFBF8` | `#1C1B1A` | Document, footer, preview page, filter list. |
| `raised` | `Bg_Raised` | `#FFFFFF` | `#2A2927` | Active tab, menus, palette, find card, flyouts, sheet, dialog, notice, select and stepper fills. |
| `hover` | `Bg_Hover` | `#ECE7DE` | `#302F2D` | Hover on any row, button, tab, menu title; the open menu's title; keyboard row in a list. |
| `line` | `Border_Subtle` | `#E5E0D6` | `#33312F` | The one frame hairline (under the title bar), separators, active tab border, gap rows. |
| `line-2` | `Border_Strong` | `#D5CEC1` | `#43413E` | Border of every floating surface and of selects, steppers, secondary buttons. |
| `text` | `Text_Primary` | `#2A2621` | `#F1EEE9` | Document text, labels. 14.5 : 1 / 14.9 : 1 on `editor`. |
| `text` | `Text_Bright` | `#2A2621` | `#F1EEE9` | Same value as `Text_Primary`: D has one strong text colour. The role stays for themes and the table header. |
| `text-2` | `Text_Secondary` | `#5F584E` | `#C3BEB6` | Menu titles, inactive tabs, secondary labels, quiet buttons. 6.8 / 9.3. |
| `text-3` | `Text_Muted` | **`#6F675B`** | **`#A09B93`** | Footer, shortcuts, hints, descriptions, line numbers, gap rows. 5.4 / 6.2 on `editor`, ≥ 4.5 on `frame`, `raised`, `hover`. **The prototype's `#8F877B` / `#959088` measure 3.4 / 5.4 on `editor` and 2.9 / 4.2 on a hovered row; light fails the AA lock.** Open question S1. |
| — | `Text_Dim` | `#A9A194` | `#6A6660` | Disabled labels and disabled icons only (WCAG exempts them). |
| `sel` | `Selection_Doc` | `#E8DECF` | `#3D372F` | Text selection in the editor and preview. `text` on it 11.3 / 10.2. |
| — | `Selection_List` | `#ECE7DE` | `#302F2D` | Keyboard row in a list = `hover`. D uses one fill for mouse and keyboard (§6.3). |
| — | `Scrollbar_Thumb` | `#948D80` | `#746B61` | Unchanged values; 3.1 : 1 against the new `editor` in both (§8). |
| — | `Table_Zebra` | `#F6F3EE` | `#211F1E` | Table view's alternate row (§10). |

### 1.2 New roles

| D token | NEW role | Light | Dark | Derived, when a file does not set it | Used for |
|---|---|---|---|---|---|
| `sunk` | `Bg_Sunk` | `#F1EDE6` | `#242322` | `Bg_Panel` | Text fields, segmented tracks, inline code in the editor. |
| `press` | `Bg_Press` | `#E3DDD1` | `#393735` | `Bg_Hover` moved 6 % toward `Text_Primary` | Pressed fill of rows, buttons, tabs, footer cells; the tab close glyph's hover. |
| `seg-on` | `Segment_On` | `#FFFFFF` | `#43413D` | `Bg_Raised` (light base) / `Border_Strong` (dark base) | The selected segment of a segmented control. |
| — | `Control_Border` | `#8F877B` | `#807B74` | `Text_Muted` mixed 50 % toward `Border_Strong` | The off-track of a switch and a checkbox outline: the controls whose shape is the only cue. 3.5 : 1 on `raised` (WCAG 1.4.11). |
| `accent-2` | `Accent_Hover` | `#97451F` | `#EDA883` | `Accent` 15 % toward `Text_Primary` | Hover of a primary button. |
| — | `Accent_Pressed` | `#823F1C` | `#D8865C` | `Accent` 25 % toward `Text_Primary` (light) / 10 % toward `Bg_Base` (dark) | Pressed primary button. |
| `on-accent` | `On_Accent` | `#FFFFFF` | `#1C1B1A` | white if `Accent` luminance < 0.4, else `Bg_Base` | Text and icons on an accent fill. 5.1 / 7.2. |
| — | `Accent_Text` | `#97451F` | `#E5946A` | `Accent_Hover` (light base) / `Accent` (dark base) | The accent as 12–13 px TEXT: link buttons ("Show all lines"), chips, matched letters in the palette. Light `Accent` is 4.1 : 1 on `hover` and 4.2 on `wash`, below AA; `#97451F` is 5.4 / 5.5. |
| `mark-cur` | `Find_Match_Current` | `#E5A245` | `#C08A2E` | `Find_Match_Bg` 40 % toward `Accent` | The current find hit's fill, plus a 1 px `Accent` ring. |
| — | `On_Match_Current` | `#1C1B1A` | `#1C1B1A` | `#1C1B1A` | Text on the current hit (7.9 / 5.7). Dark `text` on `#C08A2E` would be 2.6. |
| `log-row` | `Log_Error_Row` | `#FBEDE9` | `#2B201D` | `Danger` at 8 % over `Bg_Base` | Full-width tint behind a log line whose level token is ERROR, FATAL or CRITICAL (Log types only; §8). |
| `lift` | `Lift` | `#3C2C1C2E` | `#0000008C` | `#00000018` | The flat 3 px offset rect under a floating surface (§19). |
| `scrim` | `Scrim` | `#30241845` | `#000000B3` | `#00000066` | Full-window dim behind the Settings sheet, the question dialog and the palette. |

> **Amended 2026-12-13 (owner decisions D06, D07, D08; HANDOFF §6ew).** `Lift` was `#3C2C1C12` /
> `#00000047` and was almost not visible in either theme; the dark `Scrim` was `#00000080` and
> separated the sheet from a dark editor very little; the light `Scrim` was `#3B2A1A33` and almost
> did not separate the sheet from the editor (the heavier option, `#261E1657`, looked heavy behind
> a sheet that covers most of the window). The derived column (a theme file that does not set the
> role) is unchanged. High contrast keeps both transparent (§17.2).

Existing state roles, new values:

| D token | Role | Light | Dark |
|---|---|---|---|
| `accent` | `Accent`, `Caret`, `Focus_Ring`, `Match_Mark` | `#B0542A` | `#E5946A` |
| `wash` | `Accent_Wash` | `#F6E8DE` | `#3A2A21` |
| `danger` | `Danger` | `#B3261E` | `#F08A7E` |
| `warn` | `Warning` | `#8A5D00` | `#E3B65E` |
| `ok` | `Success` | `#2F6B47` | `#9DC9A0` |
| `mark` | `Find_Match_Bg` | `#F6E3B4` | `#54431F` |

`Link` and `Bookmark` keep their v0.117.0 values; batch 1 re-measures them on the new `editor`
(both moved by under 3 %).

**The caption close button's red is not a role.** `#C42B1C` on hover, `#A3251A` pressed, white
glyph (5.7 : 1): it is the Windows convention, it must look the same in every theme, and a themer
recolouring it is the bug, not the feature.

**Count:** 14 new roles here, 56 → 70, plus up to five `Md_*` twins (§1.4). All 14 derive, so none is required in a file. This is above the
"66 became 25" bar of HANDOFF §6v deliberately: each is a surface or state D draws and a themer
could reasonably want; none is a per-widget role.

### 1.3 Rules the palette obeys (kept from v1, two amended)

- **One accent, state only.** Caret, focus ring, the dirty dot, checkmarks, a switch that is on,
  the primary button, matched letters, the selected nav row's bar, the matching-lines wash, a
  current find hit's ring. Nothing decorative is clay. *(Kept.)*
- **Warm neutrals.** D's are warmer than C's grey and cooler than v1's paper; chroma stays under
  0.02. *(Kept.)*
- **Five syntax hues, no more.** *(Kept.)*
- **Type does hierarchy, colour does state.** *(Kept.)*
- **Measure text on what it sits on** — every pair above is measured on its real surface. *(Kept.)*
- **Amended: shadows are flat.** No blur anywhere; the one "shadow" is `Lift` (§19).
- **Amended: chrome and preview are separate palettes.** §1.4.

### 1.4 The preview keeps its colours

The preview reads eight chrome roles today: `Text_Primary`, `Text_Bright`, `Text_Secondary`,
`Text_Muted`, `Accent`, `Accent_Wash`, `Bg_Raised`, `Border_Subtle` (and `Link`,
`Selection_Doc`, `Bg_Base`), across `markdown*.odin`. D changes six of them. **Target: every
preview read of a chrome role goes through an `Md_*` role whose built-in value in Dark and Light
is exactly what that chrome role held at v0.117.0.** Reuse an existing `Md_*` role where its value
is already identical; otherwise add one (expected: `Md_Text`, `Md_Muted`, `Md_Secondary`,
`Md_Accent`, `Md_Accent_Wash`; each derives from the chrome role it replaces, so file themes do
not change). The Obsidian themes state the same values they state today.

Two things in the preview do change, on purpose: the page colour (`Bg_Base`, so the preview and the
editor pane of a Split stay one surface: `#FAF8F3` → `#FCFBF8`, `#221F1C` → `#1C1B1A`) and the
selection colour (`Selection_Doc`, which is chrome state). The plan's batch 1 proves the rest with
a pixel comparison (`mdparitytest` / `mdcontshot` before and after, masked to the page colour).

### 1.5 Syntax colours and the built-in themes

- **`Syn_*` roles keep their v0.117.0 values in Dark and Light.** They were tuned in HANDOFF
  §6x and re-measure above their old ratios on D's backgrounds (light page is 1 % lighter, dark
  page 3 % darker). The prototype's three small differences (JSON string green, number amber, bold
  keys) are a later tuning pass, not part of D.
- **Built-in names do not change.** "Dark" and "Light" now mean D's dark and light. The v0.117.0
  values are not kept as a "Classic" theme (principle 3); a user who wants them back writes a
  theme file, and the v0.117.0 files in git are that file.
- **Obsidian Dark and Obsidian Light stay**, full themes, as today. Their new roles derive from
  their neutrals, so the chrome is Obsidian-coloured with D's shapes, and their preview is
  unchanged by construction.
- **A user's existing `.theme` files keep working.** `base dark` / `base light` now inherit D's
  values for every role the file does not set. A file that set only `accent` gets D's chrome with
  its own accent — which is the point of `base` inheritance (v1 §17).

### 1.6 Follow Windows

`Settings.theme_name` gains the reserved value **`"Follow Windows"`**, the default for a new
settings file. An existing `settings.txt` keeps the name it has (the owner's current "Dark" stays
Dark). Resolution, in `theme_resolve`:

- Read `HKCU\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize\AppsUseLightTheme`
  (DWORD). 1 or missing → **Light**; 0 → **Dark**. One registry read, cached; re-read only on
  `WM_SETTINGCHANGE` whose `lParam` string is `"ImmersiveColorSet"`.
- A change applies at once, in the next frame, with no animation (§18).
- Follow Windows pairs the two built-ins. It does not pair Obsidian Dark / Light or file themes.
- Every resolved theme also sets `DWMWA_USE_IMMERSIVE_DARK_MODE` (attribute 20) on the window, so
  the DWM border, the snap preview and the system menu match the theme's `base`.
- High contrast overrides all of this (§17.2).

---

## 2. Metrics, type, icons

> **Changed from the 2026-07 spec:** kept the 4 px grid, "measure once, round once", the editor
> metrics, "nothing below 11.5 px". Changed: every chrome height and radius (title bar with menus,
> 30 px menu rows, 12 px floating corners), the chrome face (Segoe UI Variable, proportional), an
> icon set. Dropped: Monaspace Argon and Neon, the tab rail metrics, the 26 px status bar, the
> mono accelerator column. Why: D's look; Argon was "the single most coder-y thing" (README).

### 2.1 Chrome

```
title bar row            40      Bg_Panel, 1 px Border_Subtle at the bottom (the one frame hairline)
  left padding           12
  app mark               16 x 16, then 6 gap
  menu title (File...)   26 tall, padding 0 8, radius 6, Text_Secondary 13 px
  menu/tab divider       1 x 16 Border_Strong, margin 0 10 0 6
tab                      30 tall (5 above, 5 below in the row), radius 8 all corners
  padding                0 4 0 12 (label, then the 22 px close slot)
  width                  natural = label + 12 + 4 + 22 + 6; clamped to [96, 200]
  gap between tabs       4
  close slot             22 x 22, radius 6; hit area 24 x 30 (full tab height)
  dirty dot              7 px circle, Accent, centred in the close slot
new-tab button           28 x 28, radius 6, 2 left margin
drag area                the remaining width, min 40 (24 at the 360 floor)
search button            32 x 28, radius 6, 4 right margin
caption button           46 x 40, glyph box 10 x 10
own menu row (option)    30 tall, Bg_Panel, padding 0 8, 1 px Border_Subtle at the bottom
footer                   28 tall, Bg_Base, no border, padding 0 8 0 10
  footer cell            22 tall, padding 0 8, radius 6, gap 2; hit area = full footer height
icon button (ib)         28 x 28, radius 6, icon 16
```

### 2.2 Surfaces

```
floating surface         Bg_Raised, 1 px Border_Strong, radius 12, Lift 3 px
menu panel               padding 6; width measured (§6.2); min 220
menu row                 30 tall, radius 6, padding 0 10 0 8; icon column 16 + 10 gap
  key hint               12 px Text_Muted, 28 left margin
  separator              1 px Border_Subtle, margin 5 vertical, 6 horizontal
  group heading          12 px Text_Muted, padding 8 10 4 (palette and pickers only)
palette                  620 wide (min(620, W - 32)), top 64 below the window top, padding 0
  input row              48 tall, padding 0 16, 1 px Border_Subtle below
  result row             34 tall
  list                   max 400 tall, padding 6
  hint row               padding 8 16, 12 px, 1 px Border_Subtle above
picker (flyout)          290 wide; query field 34 tall in a 6 margin; list max 330; note row
find card                452 wide, padding 6, 12 from the editor's top and 24 from its right
  row                    36 tall; field 30 tall, radius 6, Bg_Sunk, padding 0 10
matching-lines band      40 tall, Accent_Wash, padding 0 10 0 20, 1 px Border_Subtle below
settings sheet           800 x 560 (min(800, W - 48) x min(560, H - 48)), centred
  nav column             200 wide, Bg_Panel, 1 px Border_Subtle right, padding 16 8
  body                   padding 24 32
  setting row            padding 14 0, 1 px Border_Subtle between rows
question dialog          440 wide, padding 22 22 18, centred, top at 40 % of the window
notice                   min(420, W - 32) wide, 16 above the footer, centred, padding 12 8 12 14
button                   30 tall, padding 0 14, radius 6
switch                   32 x 18 track (radius 9), 12 px knob, 3 inset
segmented                track padding 2, gap 2, radius 8; segment radius 6;
                         segment 20 tall in the footer, 26 in Settings; padding 0 10 / 0 12
stepper                  30 tall, buttons 30 wide, value 48 wide, radius 6
select                   30 tall, min 160 wide, padding 0 10 0 12, radius 6
checkbox                 16 x 16, radius 4
chip                     24 tall, padding 0 4 0 8, radius 4
tooltip                  24 tall, padding 0 8, radius 6, 12 px, Bg_Raised + Border_Strong
```

### 2.3 Editor

```
top padding              20      (v1: 16; D draws 20, the text no longer meets a menu bar)
side padding             24
line height              1.6 x font size, rounded to an even integer (unchanged)
caret width              2
gutter                   unchanged: off by default, right-aligned + 12 gap
prose measure            76 columns, centred, for Markdown and Plain text WITH word wrap on (§8)
scrollbar                8 wide thumb, radius 4, inset 3 from the right edge (§8)
```

### 2.4 Radii and spacing — the whole list

```
4    checkbox, chips
6    rows, buttons, fields, footer cells, menu titles, icon buttons, segments, tab close slot
8    tabs, segmented tracks
12   menus, palette, find card, pickers, Settings sheet, question dialog, notice
0    editor, title bar, footer, table rows, the window (DWM rounds the window, §4.1)
```

Nothing larger than 12 (v1 capped at 8; D rounds floating surfaces more to read as cards, and
§21 still forbids the 16 px "slop" radius). Spacing scale: 4, 8, 12, 16, 24, 32.

### 2.5 Type

**Chrome face: Segoe UI Variable Text**, fallback **Segoe UI** (Windows 10 has no Segoe UI
Variable). Both ship with Windows; nothing is embedded. **Editor face: unchanged** — the user's
`font_family` (Cascadia Mono by default, Consolas fallback), on the cell grid. **Preview face:
unchanged** — Segoe UI (`BODY_FAMILIES`), or Georgia when Reading font = Serif (§9.3).

| Role | Size / line (px at 96 DPI) | Weight | Colour |
|---|---|---|---|
| Settings section title, sheet heading | 18 / 24 | 600 | `Text_Primary` |
| Sheet nav title, dialog title | 16 / 22 | 600 | `Text_Primary` |
| Palette query, find field text | 15 / 20 (palette), 13 / 18 (find) | 400 | `Text_Primary` |
| Settings row label | 14 / 20 | 400 | `Text_Primary` |
| Chrome body: menu titles, tabs, menu rows, buttons, band, notices | 13 / 18 | 400 (600 for emphasis: counts in the band, primary button, selected segment, notice title) | per widget |
| Caption: footer, key hints, descriptions, group headings, gap rows | 12 / 16 | 400 | `Text_Muted` |
| Editor | user setting, default 14 / 22.4 at 100 % zoom | 400 | `Text_Primary` |

- **Nothing below 12 px** in chrome (v1's floor was 11.5 for a mono face; 12 is Segoe's smallest
  comfortable size).
- **Digits:** Segoe UI's default figures are tabular, so `Ln 9` → `Ln 10` does not shift the row.
  Verify on both faces in batch 1; if a face is proportional, request `tnum`.
- **Key hints are in the chrome face**, right-aligned. v1's mono accelerator column is dropped:
  right alignment already lines the `Ctrl+` hints up at their end, and a mono run in a sans menu is
  the coder-y look D removes.
- **Font sets.** `plat.Font_Set` gains `UI_Semibold`. `.UI` loads "Segoe UI Variable Text" at 400,
  `.UI_Semibold` at 600 (DirectWrite returns the variable font's named instance through
  `GetFirstMatchingFont`; on Windows 10 it returns Segoe UI / Segoe UI Semibold). Confirm both on
  a Windows 10 VM or by forcing the fallback; this is unverified.
- **The `Interface font` setting goes** (§11.4). `settings.ui_font_family` is ignored on load.

**Chrome text becomes proportional.** Today chrome is drawn by `text_draw` (text.odin) on a
monospace grid: the pen advances `cells * text_char_width`, and every chrome width is
`len * label_cw`. D needs per-glyph advances. **The preview already draws proportional text**:
`shape_run` / `shape_spans` (shape.odin) lay it out and `shaped_draw` draws it. Target:

- `chrome_text(gfx, t, s, x, baseline, px, set, color)` and `chrome_text_w(t, s, px, set) -> f32`
  in `program`, both over `shape_run` in single-line, no-wrap mode (`max_width` = +inf). The pen x
  of each run starts on a whole pixel; glyphs inside a run keep fractional advances (as the
  preview does).
- **`chrome_text_fit(s, max_w, mode)`** returns the string to draw with an ellipsis: `.Middle`
  for tab names (keeps the extension, v1 §4.2), `.End` everywhere else.
- **Glyph x-stops** (`shape_run`'s positions) are the one source for a caret, a selection and a
  click inside a chrome text field (find, replace, palette, picker query) and for the Alt
  access-key underline (§6.1). One producer per field: `field_layout`.
- **`ui.Metrics` stops carrying `label_cw` / `chord_cw`.** It carries `measure: proc(s: string,
  size: ui.Text_Size) -> f32` — a function value, so no platform type crosses into `ui`, and
  `odin test` passes a fake with a fixed advance. `ui.Button` keeps its fields; `button_width`
  calls `measure`.
- Vertical centring: `baseline = row_y + round((row_h - (ascent + descent)) / 2 + ascent)`, with
  ascent and descent from `text_vmetrics` at the scaled pixel size.
- Cost: a measure is a sum of cached advances; no string cache is needed until `drawcount` says so.

### 2.6 Icons

Twenty-two line icons on a **16 × 16 grid, 1.5 px stroke, round caps and joins**, drawn in the
colour of the text beside them. They are Newtpad's own (not Segoe Fluent Icons, which is
Windows 11 only). Geometry, in grid units (the prototype's SVG, binding):

| Id | Geometry |
|---|---|
| `plus` | line (8,3.5)–(8,12.5); line (3.5,8)–(12.5,8) |
| `close` | lines (4.5,4.5)–(11.5,11.5), (11.5,4.5)–(4.5,11.5); drawn 14 px in tabs and cards |
| `search` | circle c(7,7) r4.5; line (10.5,10.5)–(14,14) |
| `open` | folder: rounded path M2 4.5 c0-.6 .4-1 1-1 h3 l1.5 1.5 H13 c.6 0 1 .4 1 1 V12 c0 .6-.4 1-1 1 H3 c-.6 0-1-.4-1-1 z |
| `save` | path M3.5 2.5 h7 l2 2 v8 a1 1 0 0 1-1 1 h-8 a1 1 0 0 1-1-1 v-9 a1 1 0 0 1 1-1 z; path M5.5 13.5 v-4 h5 v4 |
| `undo` | path M5.5 3.5 L2.5 6.5 l3 3; path M2.5 6.5 H10 a3.5 3.5 0 0 1 0 7 H7.5 |
| `redo` | mirror of `undo`: M10.5 3.5 l3 3-3 3; M13.5 6.5 H6 a3.5 3.5 0 0 0 0 7 h2.5 |
| `cut` | circles c(4.5,11.5) r2, c(11.5,11.5) r2; lines (6,10)–(12,2.5), (10,10)–(4,2.5) |
| `copy` | rect (5.5,5.5) 8×8 rx1.5; path M10.5 5.5 V4 a1.5 1.5 0 0 0-1.5-1.5 H4 A1.5 1.5 0 0 0 2.5 4 v5 A1.5 1.5 0 0 0 4 10.5 h1.5 |
| `paste` | path M5.5 3 H4 a1 1 0 0 0-1 1 v9 a1 1 0 0 0 1 1 h8 a1 1 0 0 0 1-1 V4 a1 1 0 0 0-1-1 h-1.5; rect (5.5,1.75) 5×2.5 rx1 |
| `replace` | M2.5 5.5 h9 M9 3 l2.5 2.5 L9 8 M13.5 10.5 h-9 M7 8 l-2.5 2.5 L7 13 |
| `lines` | M2.5 4 h11 M5.5 8 h8 M5.5 12 h8; dots (2.5,8), (2.5,12) (zero-length round-capped segments) |
| `goto_line` | M2.5 8 h8 M8 5 l3 3-3 3 M13.5 3 v10 |
| `wrap` | M2.5 4 h11 M2.5 8 h9 a2 2 0 0 1 0 4 H8.5 M10 10.5 L8.5 12 l1.5 1.5 M2.5 12 h3 |
| `options` | M2.5 5 h6 M11.5 5 h2 M2.5 11 h2 M7.5 11 h6; circles c(10,5) r1.5, c(6,11) r1.5 |
| `settings` | circle c(8,8) r2; eight spokes: M8 1.75v1.5 M8 12.75v1.5 M1.75 8h1.5 M12.75 8h1.5 M3.6 3.6l1.05 1.05 M11.35 11.35l1.05 1.05 M3.6 12.4l1.05-1.05 M11.35 4.65l1.05-1.05 |
| `theme` | circle c(8,8) r5.5; left half filled |
| `document` | path M4 1.75 h5 l3 3 v8.5 a1 1 0 0 1-1 1 H4 a1 1 0 0 1-1-1 v-10.5 a1 1 0 0 1 1-1 z; M9 1.75 v3 h3 |
| `check` | M3.5 8.5 l3 3 6-7 |
| `chevron` | M4 6 l4 4 4-4 (down); up, right and left are rotations; drawn 12 px in menus |
| `menu` | M2.5 4 h11 M2.5 8 h11 M2.5 12 h11 (the ☰ of §5; not in the prototype) |
| `alert` | circle c(8,8) r6; line (8,5)–(8,8.5); dot (8,11) (Error notices; not in the prototype) |

Plus the caption glyphs (§4.3), which are drawn with a 1 px stroke in a 10 px box, and the app mark
(§16), which is rects.

**Where icons appear** (and nowhere else): new tab, tab close, title-bar search, the find card
(search, up, down, options, close, replace), the band's close, about 14 menu rows (New tab, Open,
Save, Undo, Redo, Cut, Copy, Paste, Find, Replace, Show only matching lines, Go to line, Word wrap,
Search commands, Theme, Settings), context-menu rows for the same commands, palette rows whose
command has one, and `document` for tabs and recent files in the palette. Every other menu row
keeps an empty icon column so labels align.

**How they are drawn: rasterised on the CPU from the table above into the glyph atlas.** An
`Icon_Id` enum, an `ICON_PATHS` table of primitives (line, arc, circle, filled half-disc,
rounded rect) in grid units, and `icon_raster(id, px) -> alpha` which computes, per pixel, the
distance to the nearest primitive and writes `clamp(0.5 + stroke/2 - d, 0, 1)` (analytic AA, the
same edge function as §19). Arcs and the path `a` commands are flattened to short segments at
table-build time. Rasters are cached in the existing atlas under a reserved `Font_Set.Icon` key,
`(icon, px in 1/64)`, and drawn by the glyph pass, so an icon costs one glyph quad and takes its
colour from the draw call. Rebuilt on DPI change with the rest of the atlas.

Why not the alternatives: the SDF rect pipeline cannot draw diagonals or arcs (it is axis-aligned
rounded boxes), and a pre-rasterised bitmap atlas looks soft at 125 % and 175 % unless it carries
every size (20 icons × 7 sizes ≈ 90 KB of alpha). **Size budget: ≤ 8 KB** of exe (table ≈ 3 KB,
rasteriser ≈ 3 KB of code) against the 3 MB limit; the release exe is 2.31 MB at v0.117.0.

---

## 3. DPI

> **Changed from the 2026-07 spec:** kept every rule. Changed: the test matrix names D's widgets;
> there is no metrics struct (globals written by `metrics_recompute`), and this text says so.
> Dropped: "one atlas per (family, size, weight, DPI)" — the atlas is shared and keyed by pixel
> size; it resets on a DPI change. Why: matches the code; the rules are what matter.

Already built (HANDOFF §6g): per-monitor v2 in the manifest, `WM_DPICHANGED` → `on_dpi` →
`metrics_recompute` + `text_reset_atlas` → the suggested rect, `window_min_size` scaled.

1. **One writer.** Every chrome metric in §2 is a `*_96` constant and a same-named variable written
   only by `metrics_recompute` via `dp()`. Never scale at a call site (the "scale squared" bug of
   §6j). D's new metrics join the same pattern.
2. **Round once:** `v = round(v96 * s)`. Hairlines and strokes: `max(1, floor(s))`, snapped to an
   integer position. Radii: `round(r * s)`. The lift offset: `max(1, round(3 * s))`.
3. **Fonts:** chrome pixel size = `round(size * s)` (13 px → 16 at 125 %, 20 at 150 %, 23 at 175 %,
   26 at 200 %). The editor keeps its even-rounding rule (cell grid, line height).
4. **Icons** are rasterised at `round(16 * s)` (or 14 / 12 / 10 for their smaller uses) with a
   stroke of `1.5 * s` — not scaled bitmaps.
5. **Caption glyph:** box `round(10 * s)`, stroke `max(1, round(s))`.
6. **Test matrix:** 100 / 125 / 150 / 175 / 200 %, and a drag between a 1440p and a 1080p monitor.
   At each: the title-bar hairline, a tab card's border and corner, the caption glyphs, a menu
   panel's border and lift, the footer's cell hover, and that the active tab's left edge does not
   shift between hover and rest.

---

## 4. Window shell

> **Changed from the 2026-07 spec:** kept the caption-area checklist, middle-click close,
> middle-ellipsis, tear-off (which exists today). Changed: one row holds the app mark, the menus
> and the tabs; tabs are raised cards; the dirty marker is a dot that becomes × on hover; closing a
> dirty tab asks in an in-app dialog. Dropped: the `>_` button, the pill rail, the inline
> Save · Discard · Cancel in the rail. Why: D; the owner's Q2 and Q3.

### 4.1 Owning the caption area — checklist

Built today in `window.odin` (`window_nc_hit`, `WM_NCCALCSIZE`, `DWMWCP_ROUND`). What D changes:

```
WM_NCHITTEST   HTCLIENT over every CONTROL in the row: the menu titles (or the ☰), each tab,
               the overflow button, +, the search button.
               HTCAPTION over everything else in the row: the 12 px left pad, the app mark,
               the gaps between menu titles and between tabs, the divider, the drag area.
               HTMINBUTTON / HTMAXBUTTON / HTCLOSE over the three caption buttons.
               HTMAXBUTTON is what makes Windows 11 snap layouts appear on hover.
               The app mark is HTCAPTION, NOT HTSYSMENU: Windows closes a window on a
               double-click of HTSYSMENU, and the mark sits 6 px from File.
               Resize borders (6 px) as today, not when maximised.
WM_NCCALCSIZE  unchanged (caption removed; maximised inset by SM_CXFRAME + padded border)
double-click   on HTCAPTION = maximise / restore (Windows does it)
right-click    on HTCAPTION = the system menu (Windows does it via WM_CONTEXTMENU)
DWM corners    DWMWCP_ROUND; do not draw a window radius
inactive       menu titles and inactive tab labels Text_Secondary -> Text_Muted; caption glyphs
               -> Text_Muted; the active tab keeps its card. One value, on WM_ACTIVATE.
maximised      no change to the row; DWM drops the corner radius
```

**The hit test reads the layout, it does not recompute it.** `window_nc_hit` is in `platform`
and cannot call `program`. Target: `title_bar_layout` (§4.2) runs whenever its inputs change
(resize, DPI, a tab opened or closed, the setting) — including inside `on_resize` — and
publishes `win.caption_controls: [MAX_CAPTION_CONTROLS]Rect` and `win.caption_buttons` to the
platform window, which `window_nc_hit` tests. There is no second geometry. A seam test asserts
that every rect the draw paints as a control is `HTCLIENT` and every other pixel of the row is
`HTCAPTION` or a caption button (§4.7).

### 4.2 The title-bar row

**Producer: `title_bar_layout` (NEW, `src/ui/titlebar.odin`).** Inputs: the window width,
the row mode (merged / own row), the measured widths of File / Edit / View, each tab's natural
width (label measured by `program`), the active tab index, and the metrics. Output: rects for the
app mark, each menu title or the ☰, the divider, each visible tab and its close slot, the
overflow button and its count, `+`, the drag area, search, the three caption buttons, and which
items were dropped. Consumers: the draw (`program/ui_tabs.odin`'s successor), the client
hit-test and hover, `window_nc_hit` (published rects), keyboard focus (§18), and the driver's
`layout` dump. It replaces `tabs_layout`'s geometry and `menu_title_rect` / `menu_bar_command`.
Drop and fit decisions use `ui.pack`, which already exists for this kind of priority rule.

Left to right, merged mode:

```
12 pad · mark 16 · 6 · [File][Edit][View] · divider · [tab][tab]…[+N ▾] · + · drag · search · [–][□][×]
```

- **Menu titles:** 13 px `Text_Secondary`, 26 tall, radius 6. Hover: `Bg_Hover`, `Text_Primary`.
  Open: the same fill while its menu is up. Access-key underline after a lone Alt (§6.1).
- **Divider:** 1 × 16 `Border_Strong`, only in merged mode.
- **Search button:** `search` icon, `Text_Secondary`; opens the palette. Tooltip
  "Search commands and tabs (Ctrl+P)".

### 4.3 Caption buttons

46 × 40 each, glyph in a 10 × 10 box at stroke `max(1, round(s))`, `Text_Secondary`.

| Button | Glyph | Rest | Hover | Pressed |
|---|---|---|---|---|
| Minimise | line (0,5.5)–(10,5.5) | none | `Bg_Hover` | `Bg_Press` |
| Maximise | rounded square (0.5,0.5) 9 × 9, r 1.5 | none | `Bg_Hover` | `Bg_Press` |
| Restore | two offset rounded squares, as Windows | none | `Bg_Hover` | `Bg_Press` |
| Close | `close` geometry in 10 × 10 | none | `#C42B1C`, white glyph | `#A3251A`, white glyph |

Drawn through the icon rasteriser (§2.6), not as stepped 1 px squares (today's `caption_btn`).
Hover comes from `WM_NCMOUSEMOVE` / `WM_NCMOUSELEAVE` for the three HT codes, as today.

### 4.4 Tabs — the raised card

**Producer:** the tab rects come from `title_bar_layout`; the per-tab inner layout (label box,
close slot, dirty dot) from `tab_layout(tab_rect, has_close) -> Tab_Parts` (NEW, `src/ui`), used
by the draw, the hover, the close hit and the drag.

| State | Fill | Border | Label | Close slot |
|---|---|---|---|---|
| Inactive, rest | none | none | `Text_Secondary` | empty (or the dot) |
| Inactive, hover | `Bg_Hover` | none | `Text_Secondary` | × in `Text_Muted` |
| Active | `Bg_Raised` | 1 px `Border_Subtle` | `Text_Primary` | × in `Text_Muted` |
| Active, window inactive | `Bg_Raised` | 1 px `Border_Subtle` | `Text_Secondary` | × in `Text_Dim` |
| Dragged | `Bg_Raised` | 1 px `Border_Strong` | `Text_Primary` | as active, plus `Lift` |

The active card also has a 1 px flat lift (`Lift` at the same radius, offset 1 px down) — the
prototype's `0 1px 0` shadow. Corners 8 on all four sides; the card does not touch the bar's
hairline (5 px above and below).

- **Dirty:** a 7 px `Accent` dot in the close slot on every dirty tab, active or not. Hovering the
  close slot of a dirty tab shows × instead (Notepad's convention). Tooltip on that ×: "Not saved.
  Close tab". The label does not move when a tab becomes dirty: the slot is always reserved.
- **Close:** click the slot; middle-click anywhere on a tab; Ctrl+W. Close glyph hover: `Bg_Press`
  fill in the 22 px slot, glyph `Text_Primary`.
- **Name:** file name, middle-ellipsised to fit (`chrome_text_fit(.Middle)`); "Untitled" for a new
  tab. Two open tabs with the same name both append their parent folder in `Text_Muted`. The full
  path is the tooltip after 500 ms.
- **Width:** natural (label + padding + slot), clamped to 96..200. When the row is short, all tabs
  shrink together toward 96, then overflow (§5).
- **Overflow:** a `+N ▾` button (26 tall, radius 6, `Bg_Hover` fill, 13 px `Text_Secondary`)
  right after the last visible tab. Click opens the palette filtered to open tabs (today's
  `tabs.overflow` behaviour, restyled). **The active tab is always visible**: if it would fall
  into the overflow, the last visible slot shows it instead.
- **Reorder:** drag with a 4 px threshold; the card lifts (Dragged row above); the others slide in
  50 ms (§18). **Tear-off stays** (`tab_detach`, today): dropping a tab more than 24 px below the
  row opens it in a new window. Dropping it back on the row reorders.
- **Context menu:** today's `tab_menu_items`, restyled (§6.5).

### 4.5 The app mark

16 × 16, drawn from rects (§16a, the same drawing as the app icon at 16 px): paper
`#F2EBE0` rounded 3 with a 1 px `#B9B0A2` border, two text lines `#8A8076` (7 × 1.2 and 5 × 1.2),
and a 1.6 × 3 caret in the live `Accent`. The paper, border and lines are constants in every theme
(it is the product's mark); only the caret follows the accent. Not clickable (HTCAPTION). It
replaces today's `>_` button.

> **Amended 2026-12-13 (owner decision D02; HANDOFF §6ew).** Radius **3**, as built since Hearth batch 2; this section said 2.
> At 16 px, radius 2 looks almost square (HANDOFF §6eh). The icon (§16) uses the same radius.

### 4.6 Menu bar position — the "Own row" option

Setting **Menu bar: In title bar / Own row** (§11.4), default In title bar. In Own row:

- the title-bar row loses the menu titles and the divider (the mark is followed by the tabs);
- a 30 px row below it holds File / Edit / View at the left (same buttons, padding 0 8), with a
  1 px `Border_Subtle` below; the title bar's own hairline is not drawn (one line, not two);
- the menu row is `HTCLIENT` everywhere except its empty right part, which is `HTCAPTION` too
  (it is part of the title area, and a user will try to drag it);
- the same `title_bar_layout` produces both rows (`mode` is an input), so the menus have one
  producer in either mode.

### 4.7 Tests this section owes

- **Caption seam:** at 13 widths × 4 scales × both modes × {1, 4, 12 tabs}, every pixel of the row
  is classified by `window_nc_hit` the same way the draw classifies it (control → HTCLIENT,
  caption buttons → their HT code, everything else → HTCAPTION). Sabotage: drop the gaps from the
  published rects; the test must fail.
- **Drawn == clickable** for every tab, close slot, overflow and `+`, at the same matrix.
- **Snap layouts:** the driver's `layout` names `caption.max`; a headless check that
  `window_nc_hit` returns `HTMAXBUTTON` across its whole rect.

---

## 5. Narrow windows — what gives way

> **Changed from the 2026-07 spec:** kept the idea (things leave in reverse order of need, a real
> enforced floor). Changed: the order and the floor, because menus and tabs now share one row.
> Dropped: the status-cell drop order (the footer is quiet by default, §13.1). Why: one row of
> chrome; open question S4 (picture `s4-narrow-window.png`).

**The rule (default, S4 = A): tabs give way first, File / Edit / View last.** `title_bar_layout`
fits the row in this order, each step only when the previous one is not enough:

1. Tabs shrink together from natural width toward **96 px**.
2. Tabs past the space go behind **`+N ▾`** (the active tab stays visible).
3. The **search button** drops (Ctrl+P and View ▸ Search commands stay).
4. **File / Edit / View fold into one ☰ button** (28 × 28, `menu` icon, tooltip "Menu (Alt)").
   ☰ opens File; ← → move to Edit and View as on the bar. Alt still works.
5. **`+`** drops (Ctrl+N, File ▸ New tab).
6. The **app mark** drops, and the drag area's minimum falls from 40 to 24.
7. **Floor: 360 × 240 logical**, enforced by `WM_GETMINMAXINFO` (`window_min_size`, today
   318 × 240). At 360 the row holds ☰, one tab at 96, `+N`, a drag area and the captions.

Breakpoints at 100 % with seven tabs, from the nominal widths in §2.1 (File 38, Edit 39, View 44
measured in Segoe UI Variable 13 px; the test asserts the rule, not these numbers, because the
measured widths move with the font):

| Client width | Row |
|---|---|
| ≥ 1240 | everything at natural width |
| ~ 900 | tabs at 96, three behind `+3` |
| < 544 | search gone |
| < 508 | ☰ instead of File / Edit / View |
| < 406 | `+` gone |
| < 382 | app mark gone, drag min 24 |
| 360 | floor |

**In Own-row mode** the menu row never folds (File / Edit / View need 121 px), and the title bar
runs the same order without steps 4: tabs, overflow, search, `+`, mark.

**Height:** below 300 px the footer's hover-only cells stay hidden even on hover; the find card
and the band keep their sizes (they scroll the editor under them).

The footer at narrow widths: the always cells (position, type) and the Markdown
Write · Split · Read switch never drop; hover cells that do not fit are not shown; the left
slot ("Not saved", "18 of 340 lines shown") ellipsises first.

---

## 6. Menus

> **Changed from the 2026-07 spec:** kept the check gutter (now the icon column), no "Toggle"
> verb, disabled-reason text, Alt underlines, live values in labels, the highlight inset, the
> grouping rule. Changed: 12 px panels with a lift, 30 px rows, icons on ~14 rows, submenus,
> one highlight fill for mouse and keyboard, three menus instead of five. Dropped: the mono
> accelerator column, the accent keyboard slab, the Encoding and Help menus, "Commands Ctrl+P".
> Why: D (C's menus, A's calm); the Edit menu is full at 720 px today (HANDOFF §6ed).

### 6.1 Menu titles and the keyboard

- File / Edit / View, in the title-bar row (§4.2) or their own row (§4.6), or behind ☰ (§5).
- **A lone Alt** (press and release with nothing between) enters menu-bar mode, as today
  (`alt_tapped` → `app.menu.mode`): access keys underline (1 px `Text_Primary`, under the
  mnemonic's glyph x-range from `field_layout`'s stops, at `baseline + max(1, round(2 s))`), File
  gets the hover fill and the focus ring, ↓ / Enter / Space opens it, ← → move, Esc leaves.
  **Alt+F / Alt+E / Alt+V** open directly. A second lone Alt or a click elsewhere leaves.
- With a menu open, hovering another title switches to it (today's hover-to-switch).
- Shift+F10 and the Apps key open the context menu of the focused surface (today's
  `context_key`); bare F10 stays Windows' (`key_belongs_to_windows`).

### 6.2 The menu panel

**Producer: `menu_layout` (existing, `menu.odin`) → moves its geometry to `src/ui/menu.odin`
as `menu_panel_layout(rows: []Menu_Row_In, anchor, work_area, metrics) -> Menu_Layout`**, where
`Menu_Row_In` is plain data (kind: item / separator / heading; label width, hint width, has icon,
has submenu). `program` builds the rows from `menus` / the context tables and measures the text;
`ui` places them. Consumers: draw, hit, hover, keyboard row, scroll, submenu anchor, the driver's
`menu.item[k]` / `ctxmenu.item[k]`. `menutest`, `menuseam` and `ctxmenuseamtest` keep their
names and their seams.

```
panel     Bg_Raised, 1 px Border_Strong, radius 12, padding 6, Lift 3 px
row       30 tall, radius 6, padding 0 10 0 8
          [icon 16 | 10 gap | label (flex) | 28 | key hint, right-aligned | 16 | › 12 if submenu]
width     6 + 8 + 16 + 10 + widest label + 28 + widest hint + (28 if any submenu) + 10 + 6,
          min 220, max min(480, work-area width - 16). Measured once on open.
separator 1 px Border_Subtle, 5 above and below, inset 6
place     top menus: left = title left - 2, top = title bottom + 4.
          Flip left/up to stay 8 px inside the work area (today's flip rule).
scroll    when taller than the work area - 16: rows scroll inside the panel, today's menu_vbar,
          restyled as §8's scrollbar
```

| Row state | Fill | Label | Icon | Hint |
|---|---|---|---|---|
| Rest | none | `Text_Primary` | `Text_Secondary` | `Text_Muted` |
| Hover or keyboard row | `Bg_Hover` | `Text_Primary` | `Text_Primary` | `Text_Muted` |
| Pressed | `Bg_Press` | `Text_Primary` | `Text_Primary` | `Text_Muted` |
| Checked | as above | as above | `check` in `Accent` (replaces the icon) | as above |
| Disabled | none, no hover | `Text_Dim` | `Text_Dim` | the reason, `Text_Muted` (v1 rule kept: "CSV and TSV files only") |

- **One fill for mouse and keyboard** (`Bg_Hover`). Only one row is highlighted at a time, so the
  two never need telling apart; the solid accent slab of v0.117.0 is louder than the text.
- **Live values in labels** stay: `Back to 100 % (now 125 %)` in Zoom.
- **Motion:** opacity only, 50 ms (§18). Highlight moves instantly.

### 6.3 Submenus (NEW widget)

There is no submenu today (`Menu_Item` has no `sub` field; "Convert Case was asked for as a
submenu", HANDOFF §6ed). D needs them for Zoom, Markdown view, File type, Encoding, Line endings,
Theme, Lines and Change case.

- `Menu_Item.sub: ^[]Menu_Item` (or an index into a table); the row draws `chevron` right in
  `Text_Muted`.
- **Open:** pointer rests 120 ms on the row, a click, → or Enter. **Close:** ←, Esc (one level),
  or the pointer resting 120 ms on another row of the parent. The 120 ms rest is what lets the
  pointer cross the parent diagonally into the submenu without closing it.
- **Place:** left = parent row's right + 4 - 6 (panels overlap their padding), top = row top - 6
  so the first sub row lines up with the parent row. Flip left if it would leave the work area.
- Same `menu_panel_layout`; the submenu is a second `Menu_Layout` anchored on a row rect.
- Depth is 1. No submenu inside a submenu.

### 6.4 The three menus

> **Amended 2026-12-13 (owner decisions D13, D14, D15; HANDOFF §6ew).** The chords that were Ctrl+Alt only because a key binding
> had no Shift bit move to the Shift chords other editors use: Reopen closed tab Ctrl+Shift+T,
> Save as Ctrl+Shift+S, Duplicate line Ctrl+Shift+D and Delete line Ctrl+Shift+K (Edit ▸ Lines),
> Format document Alt+Shift+F (VS Code's Shift+Alt+F; Newtpad writes every chord's modifiers in
> one order, Ctrl, Alt, Shift), Wrap log lines at fields Alt+Shift+Z. The Ctrl+Alt chords are
> removed, not kept as second chords. A chord with Shift held matches its own row first; with no
> Shift row it does what the chord without Shift does (Shift+arrow, Shift+Tab, Ctrl+Shift+Tab are
> unchanged), except that Ctrl+Shift+Z does nothing and Ctrl+Shift+S is never a plain Save.
> `keys.txt` may name Shift (D14), and a `keys.txt` line still wins over every default.

**Groups of at most four rows; no menu taller than 15 rows plus separators** (it must fit a
720 px window without scrolling); anything more goes into a submenu. Every row is an existing
`Command_Id`, or a submenu of them. Icons in brackets.

**File**

| Row | Command | Key |
|---|---|---|
| (plus) New tab | `Tab_New` | Ctrl+N |
| (open) Open… | `Tab_Open` | Ctrl+O |
| Open recent… | `Open_Recent` (palette pick, §7.3) | |
| Reopen closed tab | `Reopen_Closed_Tab` | Ctrl+Shift+T |
| — | | |
| (save) Save | `Save` | Ctrl+S |
| Save as… | `Save_As` | Ctrl+Shift+S |
| Reload from disk | `Reload` | |
| — | | |
| Show in File Explorer | `Tab_Reveal` | |
| Copy file path | `Tab_Copy_Path` | |
| Open link | `Open_Link` | |
| — | | |
| Close tab | `Tab_Close` | Ctrl+W |
| Exit | `Exit` | |

**Edit**

| Row | Command | Key |
|---|---|---|
| (undo) Undo | `Undo` | Ctrl+Z |
| (redo) Redo | `Redo` | Ctrl+Y |
| Undo history… | `History_Open` | |
| — | | |
| (cut) Cut / (copy) Copy / (paste) Paste | `Cut` `Copy` `Paste` | Ctrl+X/C/V |
| Select all | `Select_All` | Ctrl+A |
| — | | |
| (search) Find… | `Find_Open` | Ctrl+F |
| (replace) Replace… | `Replace_Open` | Ctrl+H |
| (lines) Show only matching lines | `Filter_Open` (checked while on) | Ctrl+L |
| (goto_line) Go to line… | `Goto_Line` | Ctrl+G |
| — | | |
| Lines ▸ | Sort lines, Sort lines Z to A, Remove duplicate lines — Duplicate line, Delete line, Join lines, Move line up, Move line down — Unwrap lines, Reflow paragraph, Trim trailing whitespace | |
| Change case ▸ | UPPER CASE, lower case, Title Case | |
| Toggle line comment | `Toggle_Line_Comment` | Ctrl+/ |
| Format document | `Format_Document` (disabled: "JSON files only") | Alt+Shift+F |

`Find_Replace_All` leaves the menu: it is a button in the find card and a palette command.
`Font_Open` leaves Edit: it is Settings ▸ Appearance ▸ Text font.

**View**

| Row | Command | Key |
|---|---|---|
| (search) Search commands… | `Palette_Open` | Ctrl+P |
| — | | |
| (wrap) Word wrap | `Toggle_Wrap` ✓ | Alt+Z |
| Wrap log lines at fields | `Toggle_Field_Wrap` ✓ (disabled: "Log files only") | Alt+Shift+Z |
| Markdown view ▸ | Write / Split / Read ✓ (disabled: "Markdown files only") | Ctrl+M cycles |
| Table view | `Toggle_Table` ✓ (disabled: "CSV and TSV files only") | Ctrl+T |
| — | | |
| File type ▸ | Detect automatically · six common types ✓ · More file types… | |
| Encoding ▸ | *Reopen as:* UTF-8, UTF-16 LE, Windows-1252 · *Save as:* UTF-8 ✓, UTF-16 LE, Windows-1252 | |
| Line endings ▸ | Windows (CRLF) ✓, Unix (LF) | |
| — | | |
| Zoom ▸ | Zoom in Ctrl+=, Zoom out Ctrl+-, Back to 100 % (now N %) Ctrl+0 | |
| — | | |
| (theme) Theme ▸ | Follow Windows, Light, Dark ✓ · other themes · "Windows is set to Dark now" (disabled, information) | |
| (settings) Settings | `Settings_Open` | (none today) |

Leaving View: `Find_Toggle_Regex` and `Find_Toggle_All_Tabs` (find options, §12), `Theme_Edit`,
`Keys_Edit`, `Rules_Edit`, `Open_Themes_Folder`, `Open_Logs_Folder` (Settings ▸ Advanced, §11.3,
and the palette). **The Encoding menu** becomes View ▸ Encoding and the footer cell. **The Help
menu** (`Check_For_Updates`) becomes Settings ▸ About and the palette. Every command keeps a
palette entry, so "every command in the palette is also in a menu" (v1 §7) becomes "…in a menu or
in Settings".

Submenu rows set a state, so they carry a payload rather than one `Command_Id` each (`Menu_Item`
already has `payload`). `Command_Id` is `enum u8` with ~185 values; new ids are added sparingly.
The keys in these tables are today's defaults (`commands.odin`); the menu shows the user's
actual binding through `command_chord`, as today.

### 6.5 Context menus

Same panel, same rows, same producer, today's target model (`Menu_Target`, HANDOFF §6dp/§6dw)
unchanged. Placement: at the pointer, flipped to stay in the work area (today's rule). Icons on
Cut, Copy, Paste, Find and Show only matching lines. Item tables keep their contents
(`editor_ctx_items`, `editor_link_ctx_items`, `gutter_ctx_items`, `filter_ctx_items`,
`filter_link_ctx_items`, `table_cell_ctx_items`, `tab_menu_items`, `preview_menu_items`,
`table_header_menu_items`, `preview_link_menu_items`) with two label changes:

- **Name the word.** With a selection or a word under the pointer: `Find "ERROR"` and
  `Show only lines with "ERROR"`, the word in straight double quotes, cut to 24 characters with an
  end ellipsis. Without one: `Find…`.
- **Markdown view ▸** (submenu) on the editor and preview menus of a Markdown tab, replacing the
  Toggle row.

---

## 7. Command palette

> **Changed from the 2026-07 spec:** kept fuzzy ranking biased to word starts, recency, `:` for a
> line, open tabs as results, matched letters in the accent, "never full height". Changed: 620 wide
> at 64 px, a dimmed scrim, sections with headings, an icon column, sub text (paths), the empty
> state. Dropped: the advertised `>` prefix and the `>_` entry point. Why: D/B's best palette rows
> (README); a Notepad user has no `>` habit.

### 7.1 Geometry and rows

**Producer: `palette_layout` (existing, `palette.odin`)**; its geometry moves to `src/ui` with
the same split as menus (rows in, rects out). Consumers unchanged (draw, hit, hover, scroll,
`palette.row[k]`).

```
panel        620 wide, centred, top 64; Bg_Raised, Border_Strong, radius 12, Lift; padding 0
scrim        Scrim over the whole window (the palette is modal)
input row    48 tall: search icon (Text_Muted) · 10 · query 15 px · result count, 12 px Text_Muted, right
list         padding 6, max 400 tall, then scroll
heading      12 px Text_Muted, padding 8 10 4: "Recently used", "Open tabs", "Commands", "Recent files"
row          34 tall, radius 6: [icon 16 | 10 | label 13 px (flex) | sub text 12 px Text_Muted,
             max 260, end-ellipsis | 28 | key hint 12 px Text_Muted]
hint row     12 px Text_Muted, padding 8 16, Border_Subtle above
```

- **Matched letters:** `Accent_Text`, weight 600. No other ranking display.
- **Row states:** as menu rows (§6.2). The highlighted row starts at the first result.
- **Empty query:** "Recently used" (the last three commands run from the palette) then
  "Open tabs" (other tabs, most recent first, sub text = path or "Not saved"). Hint row:
  "Type : and a number to go to a line".
- **Typed query:** "Open tabs" then "Commands", each fuzzy-ranked. Nothing: `Nothing matches "x".`
- **Prefixes:** `:N` go to line (single row "Go to line N" · "of 340"), `>` commands only (still
  works, not advertised), `?` the help list (kept, today's `Help` mode). Ctrl+Tab and the tab
  overflow open it filtered to tabs (today).

### 7.2 Modes

Today's `Palette_Mode` (Tabs, Commands, Goto, Help, Pick) and `Pick_Kind` (File_Type,
Recent_Files) stay. Restyled:

- **Go to line** (`:`, Ctrl+G, a click on the footer's position): placeholder "Go to line", the
  count hint "Lines 1 to 340" in the input row's right side; Enter goes; `Ln ~N` estimates
  (HANDOFF §6ee) show as "about line N".
- **Recent files** (File ▸ Open recent…): rows = `document` icon, name, folder as sub text
  tail-clipped; a file missing when the list opened in `Text_Dim` with sub text "Not found".
  Empty: "No recent files yet."
- **File type** stays a palette pick when opened from the palette or View ▸ File type ▸ More file
  types…; from the footer it opens as the anchored flyout (§13.2), the same list model.

### 7.3 The entry points

Ctrl+P (and Ctrl+K as today, if bound), the title-bar search button, View ▸ Search commands….
The `>_` button and the "Commands Ctrl+P" menu-bar item are removed.

---

## 8. Editor surface

> **Changed from the 2026-07 spec:** kept the caret (2 px, blink setting), the gutter, selection
> as runs of rects, overlay scrollbars always visible with tick marks, link underline, wrap indent.
> Changed: 20 px top padding, the 76-column centred measure for prose (was a 100-column cap),
> a rounded 8 px thumb, the error-line tint. Dropped: nothing. Why: D (from A).

- **Padding:** 20 top, 24 sides.
- **Caret:** 2 px `Caret` (= accent), 500 ms blink when the setting is on (it exists:
  `caret_blink`). Stops blinking while typing and 500 ms after.
- **Selection:** `Selection_Doc`. Word highlight (`Bg_Hover`, HANDOFF §6ed) unchanged.
- **Find hits:** others `Find_Match_Bg`, text keeps its colour; current `Find_Match_Current`,
  text `On_Match_Current`, plus a 1 px `Accent` ring (§19 stroke). Radius 2.
- **Log error rows:** in Log types, a line whose level token is ERROR, FATAL or CRITICAL gets a
  full-width `Log_Error_Row` tint under the text and selection. Its level token draws in `Danger`,
  weight 700 (a `syn_*`/level role, as today).
- **Prose measure:** for Markdown and Plain text with word wrap on, the text column is at most
  76 columns wide and centred in the pane (left margin = max(24, (pane - 76 cols) / 2)). Logs,
  code and data keep full width. Word wrap off: no cap. This is a geometry change in the wrap
  producer (`wrap_row_end` and the row x-origin), so every consumer (caret, hit, selection,
  gutter) follows it by construction.

  > **Amended 2026-12-13 (owner decision D03; HANDOFF §6ew).** **Not built: no 76-column measure.** Wrapped text uses the
  > width of the window, as the owner asked on 2026-08-05 (HANDOFF §6cw). A measure can come later
  > as a setting if he asks for one.
- **Scrollbars** (vertical and horizontal): thumb 8 wide (or tall), radius 4, `Scrollbar_Thumb`;
  hover `Text_Muted`; dragged `Text_Secondary`. No track fill, no arrows. Inset 3 from the edge
  in a 14 px lane (the lane is the hit area, today's `vscrollbar_geo` / `hscrollbar_geo`). Min
  thumb 24. Tick marks 3 × 2 in `Match_Mark` (find hits) and `Bookmark`, unchanged.

  > **Amended 2026-12-13 (owner decision D12; HANDOFF §6ew).** **No scrollbar when the whole file fits**; the text above
  > said "always visible", which drew a thumb of full height that told the user nothing.
- **Links:** `Link` + a 1 px underline at 35 % alpha, 100 % on Ctrl-hover (unchanged).
- **Drop target:** dragging a file over the window draws a 2 px `Accent` inset ring on the editor
  area only (radius 0).

---

## 9. Markdown — the priority

> **Changed from the 2026-07 spec:** kept §9.1–§9.4 as the record of how the preview was built
> and matched to Obsidian. Changed: the Reading font (Sans default, Serif option), the names
> Write / Split / Read, the chrome around the preview (§9.5). Dropped: Monaspace Neon (read
> "Neon" in §9.2 as the editor's monospace face). Why: the owner froze the rendered document.

### 9.1 The grid is not the obstacle

**The preview pane does not need the grid at all.** The grid exists to make caret
arithmetic, column selection and hit-testing O(1). The preview has no caret, no selection
anchor, no column and no editing — it is read-only output. So it can use free
proportional layout while the editor pane keeps the grid untouched.

```
What the preview actually needs
1. a block list           Block :: struct { kind, level, spans: []Span, indent }
2. a span list per block  Span  :: struct { text, style_flags, colour_role }
3. one text shaper        given a font + a max width, emit positioned glyphs
                          and a height  -- this is the only new code
4. a scroll offset in PIXELS, not lines

Because it is read-only, you never map a pixel back to a character except for
one case: click-to-sync-scroll, which only needs the nearest BLOCK, not the
nearest glyph. Store each block's y range and binary-search it.

The shaper, in full
Proportional text needs per-glyph advances: one DirectWrite call
(IDWriteFontFace->GetDesignGlyphMetrics) or one stbtt_GetCodepointHMetrics per
glyph, cached in the same atlas map. Line breaking is greedy: accumulate
advances, break at the last space before max width. Greedy is what browsers do
for body text. No Knuth-Plass, no hyphenation.

Cost
Layout only the visible blocks plus a screen above and below. Cache each
block's laid-out glyph positions, keyed by (block index, pane width).
Invalidate a block on edit; invalidate all on resize or zoom. A 778-line
document lays out ~40 visible blocks -- microseconds, once, per width.
```

Preview glyphs go into the same atlas and the same instanced draw call as everything
else. No new pipeline.

### 9.2 Support list

Client put current support at roughly 50%, so this is a target list to diff against the
parser rather than a list of what is missing. CommonMark plus the four GFM extensions
people actually type, ordered by how often the absence is noticed.

| # | Feature | Editor pane (in grid) | Preview pane |
|---|---|---|---|
| 1 | ATX headings 1–6 | `md_heading`, bold, marks dimmed | size scale §9.3, h1/h2 get a rule |
| 2 | bold / italic / both | `md_bold` weight, `md_italic` slant | real bold + italic faces, marks hidden |
| 3 | inline code | `md_code` on `md_code_bg`, 3px radius | same, always Neon even in serif body |
| 4 | fenced code + lexer | `md_code_bg` block, `syn_*` inside | 6px radius block, 12px padding, lang label |
| 5 | lists, nested, ordered | `md_list_mark`, indent guides off | hanging indent, real bullets, 24px per level |
| 6 | tables + alignment | `syn_punct` pipes, aligned columns | real table, `md_rule` borders, zebra |
| 7 | blockquote, nested | `md_quote` text, 2px accent bar | 2px bar + 16px inset per level |
| 8 | links, autolinks, refs | `link` + underline, target dimmed | text only, Ctrl+click opens, ~~title tooltip~~ (not built, D19) |
| 9 | task list items | accent `[x]`, `text_muted` `[ ]` | 14px box, accent tick, done text dimmed |
| 10 | thematic break `---` | `md_rule`, as typed | 1px `md_rule`, 24px above and below |
| 11 | strikethrough | `text_muted` + 1px line | 1px line at x-height centre |
| 12 | YAML front matter | `syn_comment`, collapsible | a small key/value card at the top |
| 13 | escapes, hard breaks | backslash in `syn_punct` | honoured |
| — | images | path as a link | placeholder box with the alt text; loading images means a decoder |
| — | footnotes | `link` colour | superscript + a list at the end |
| — | raw HTML | `syn_xml_tag` | show the source verbatim, never render it |
| — | setext headings | `md_heading` | treat as h1/h2 — cheap, rarely typed |

> **Amended 2026-12-13 (owner decision D19; HANDOFF §6ew).** A link's title (`[text](url "title")`) is **not** shown as a
> tooltip (row 8): few files use titles, and the change touches the parser the Obsidian parity
> tests guard.

### 9.3 Preview type scale

> **Amended 2026-12-10 (Obsidian parity, decisions P5/P6; HANDOFF §6dr, §6de)**, and kept as
> the binding state. Body face Segoe UI; h1–h6 weights 700 / 680 / 660 / 640 / 620 / 600; h6
> without caps; tables in the body face with a bold header, Obsidian's shrink-to-fit grid. The
> scale below is v1's and is superseded wherever the preview code (`markdown*.odin`, tuned by
> `mdparitytest`) differs: **D does not change one preview measurement.**

**Reading font: Sans (default) / Serif** (§11.4). Sans = `BODY_FAMILIES` (Segoe UI first),
which is what the preview uses at v0.117.0. Serif = Georgia (on every Windows install; nothing is
embedded, so v1's Source Serif 4 idea is dropped). Only the body face changes; headings follow
the body face, code stays in the editor's monospace face. A `preview_font` value saved by an
older build that names another family is honoured until the user picks Sans or Serif; Settings
shows it as a third, selected segment with that family's name.

### 9.4 Split view rules

v1's rules stand, with today's facts:

- **Dim the syntax, don't hide it** in the editor pane. *(Kept.)*
- **Scroll sync by block** — built (`md_split_click_sync` and the block map). *(Kept.)*
- **Ctrl+M cycles Write → Split → Read → Write.** D names the three states "Write", "Split"
  and "Read" in every label (footer switch, View ▸ Markdown view, Settings). In code they stay
  `md_default` Off / Split / Preview.
- **Preview is selectable and copyable.** *(Kept, built.)*
- **Divider** (producer: `md_divider_rect` → **`split_layout`** in `src/ui`, returning both
  panes, the divider line and its hit band): a 1 px `Border_Subtle` line, an 8 px hit band
  centred on it, cursor `IDC_SIZEWE`. Hover and drag: the line becomes 2 px `Border_Strong`.
  Min 320 px each side; double-click resets to 50 / 50. Drag follows the pointer with no motion.
- **The top of the two panes.** *Amended 2026-12-13 (owner decision D04; HANDOFF §6ew); this section
  was silent.* The editor's first line is 20 px below the title row (§8); the preview's stays at
  **16 px**, Obsidian's value, so in Split the preview's first line is 4 px higher than the
  editor's. The preview is measured against Obsidian pixel for pixel (§1.4).

### 9.5 The preview's chrome

Only these change; the page itself does not (§1.4).

- **Write · Split · Read switch** in the footer (§13.1), a segmented control, 20 tall. This is the
  visible toggle D adds; it replaces nothing (today the only visible toggle is the View menu).
- **Column control** (`md_column_control_draw`, the hover-revealed Full / Left / Centre / Right
  segmented control at the preview's top right): restyled as §2.2's segmented control on a
  `Bg_Raised` card with `Border_Strong` and `Lift`, radius 12, revealed on hover as today.
  Producer `md_column_control` stays; its geometry moves to `segmented_layout` in `src/ui`.
- **Scrollbars** are §8's. The heading tick rail stays as it is.
- **Context menu** (`preview_menu_items`): §6.5's panel.

---

## 10. Table view

> **Changed from the 2026-07 spec:** kept every rule below; it describes the CSV / TSV view.
> Changed: role values only (D's neutrals), the header fill (`Bg_Sunk`), and the Text · Table
> switch in the footer. Dropped: "tnum" wording tied to Monaspace. Why: D does not redesign the
> table grid; it is document content, like the preview.

- **No column rules;** `Table_Zebra` carries the eye.
- **Row numbers:** 56 px right-aligned gutter in `Text_Muted`, `Text_Secondary` on the current row.
- **Empty cells show an em dash** in `Text_Dim`.
- **Header:** `Bg_Sunk` + a 1 px `Border_Strong` rule beneath, sticky, click to sort with an
  `Accent` arrow. View-only sort.
- **Numeric and date columns right-align** (sample of 200 rows).
- **Column widths from a sample;** drag a header edge; double-click to fit.
- **Malformed rows** get a 2 px `Warning` bar on the left edge and stay in place.
- **Switch:** the footer's Text · Table segmented control (§13.1) and Ctrl+T.

Metrics: header 30, rows 26, cell padding 0 10. Producer: the table layout in `doc.odin`
(unchanged by D).

---

## 11. Settings, the question dialog, notices

> **Changed from the 2026-07 spec:** kept "rows pad, they do not fix", live application with no
> Apply button, the Font screen's content and copy. Changed: Settings is a centred sheet with
> mouse-first controls (it was a keyboard-driven tab), new groups, four new settings, three
> removed; questions move from Win32 message boxes into one in-app dialog; notices move from the
> status bar into a card. Dropped: `‹ ›` cycling values, the accent-wash selected row. Why: A's
> sheet, chosen by the owner; "nothing in this app should need a Win32 dialog".

### 11.1 The sheet

**Producer: `settings_sheet_layout` (NEW, `src/ui/sheet.odin`)** — sheet rect, nav rows, body
rect, the scroll range, and for each setting row its label, description and control rects. The
controls' inner geometry comes from one producer each (11.2). Consumers: draw, hit, hover,
keyboard focus, scroll, the driver's `settings.row[k]` / `settings.ctl[k]`. Replaces
`settings_draw`'s inline geometry (`settings.odin`) and the full-page tab.

```
scrim      Scrim over the whole window, editor still drawn beneath
sheet      min(800, W - 48) x min(560, H - 48), centred; Bg_Raised, Border_Strong, radius 12, Lift
nav        200 wide, Bg_Panel, 1 px Border_Subtle right, padding 16 8
  title    "Settings", 16 / 22 600, padding 4 12 12
  row      32 tall, radius 6, padding 0 12, 13 px Text_Secondary;
           hover Bg_Hover; selected Bg_Hover + Text_Primary + 3 x 16 Accent bar at x = 0, radius 2
body       padding 24 32, scrolls alone (§8 scrollbar)
  heading  section name 18 / 24 600, then one line 12 px Text_Muted ("Changes apply at once.")
  row      label 14 / 20 Text_Primary, description 12 / 16 Text_Muted below it (max 2 lines,
           wraps); control right-aligned, vertically centred; padding 14 0; 1 px Border_Subtle
           between rows. Label column min 200, control column = its control's width.
close      28 x 28 icon button, top right of the body, 12 in
```

- **Opens** from View ▸ Settings and the palette (`Settings_Open`). It is modal:
  the editor beneath does not take input. **Esc or the close button closes it.** The sheet opens
  on the group it was last closed on.
- **Everything applies at once.** No Apply, no Cancel; settings are saved as today.
- **Narrow windows:** below 640 wide the nav becomes a row of segments above the body (General ·
  Appearance · Editor · Advanced · About), and the sheet fills the window minus 16 on each side.
- **Font options** opens §11.6's Font screen *inside* the sheet body with a breadcrumb
  "Appearance › Text font" (a link back), not as a tab.

### 11.2 Controls

Each has one geometry producer in `src/ui/control.odin` (`segmented_layout` and `button_layout`
exist; the rest are NEW) and is painted by one procedure in `program`.

| Control | Producer | Rest | Hover | Pressed | Focus | Disabled |
|---|---|---|---|---|---|---|
| Switch | `switch_layout` | off: track `Bg_Sunk` + 1 px `Control_Border`, knob `Control_Border`; on: track `Accent`, knob `On_Accent` | track 6 % toward `Text_Primary` | knob widens 2 px | ring on the track | `Text_Dim`, no hover |
| Segmented | `segmented_layout` | track `Bg_Sunk`; selected `Segment_On` + 1 px `Border_Subtle`, label 600 `Text_Primary`; others `Text_Secondary` | unselected label `Text_Primary`, fill `Bg_Hover` | `Bg_Press` | ring on the focused segment | `Text_Dim` |
| Stepper | `stepper_layout` | `Bg_Raised`, 1 px `Border_Strong`; `−` `+` buttons, value 13 px 600 centred | button `Bg_Hover` | `Bg_Press` | ring on the whole stepper; ← → / ↑ ↓ step | at a limit, that button `Text_Dim` |
| Select | `select_layout` | `Bg_Raised`, 1 px `Border_Strong`, label + `chevron` | `Bg_Hover` | `Bg_Press`; opens a §6.2 menu panel under it with a check on the current item | ring | `Text_Dim` |
| Button | `button_layout` | secondary: `Bg_Raised` + `Border_Strong`, `Text_Primary`; primary: `Accent`, `On_Accent`, 600 | `Bg_Hover` / `Accent_Hover` | `Bg_Press` / `Accent_Pressed` | ring | `Text_Dim` on `Bg_Sunk` |
| Link button | `button_layout` | no fill, `Accent_Text` | underline | `Accent_Pressed` text | ring | `Text_Dim` |
| Checkbox | `checkbox_layout` | 16 × 16 radius 4, 1 px `Control_Border`; checked `Accent` fill + `check` in `On_Accent` | border `Text_Secondary` | `Bg_Press` | ring | `Text_Dim` |
| Text field | `field_layout` | `Bg_Sunk`, radius 6, no border | — | — | 1 px `Accent` border + ring | `Text_Dim` |

The focus ring is §18.2's, on keyboard focus only.

### 11.3 The settings — every one

Existing settings keep their storage keys in `settings.txt`. NEW and CHANGED are marked.

> **Amended 2026-12-13 (owner decisions D17, D18, D20; HANDOFF §6ew).** Markdown files open in **Write** and CSV / TSV files in
> **Text** by default (this table had Split and Table in bold); each user changes it in the two
> General rows, and "Remember last view" keeps the view a user picks. The default text font is
> **Consolas** (this table had Cascadia Mono): it is on every Windows version, so the default never
> falls back. The font list is built when the sheet opens and **does not change while it is open**:
> a family the background scan finds later joins at the next open (the list that changed while
> open was the cause of a row setting a different font, HANDOFF §6eo A1). The labels are W03's,
> approved.

**General**

| Setting | Control | Values (default **bold**) | Description |
|---|---|---|---|
| Restore session | switch | **On** / Off | Reopen your tabs when Newtpad starts, with text that is not saved. |
| Remember last view | switch | **On** / Off | When you change the view of a Markdown or CSV file, use that view for the next one. |
| Markdown files open in | segmented | **Write** / Split / Read | (`md_default`; today's default kept, D17) |
| CSV and TSV files open in | segmented | **Text** / Table | (`table_default`, D17) |

**Appearance**

| Setting | Control | Values | Description |
|---|---|---|---|
| Theme — CHANGED | segmented + select (S3 = A) | **Follow Windows** / Light / Dark; "More themes" lists Obsidian Dark, Obsidian Light and every `.theme` file | Follow Windows changes with your Windows light or dark setting. |
| Menu bar — NEW | segmented | **In title bar** / Own row | Where File, Edit and View go. |
| Text font | select + link button "Font options…" | the monospace families (`font_family`), **Consolas** (D18) | Font for the text you edit. |
| Reading font — NEW | segmented | **Sans** / Serif | Font for Markdown in Read and Split views. Code stays monospace. |
| Zoom | stepper | today's range and steps, **100 %** | Ctrl+= and Ctrl+- also change it. |

**Editor**

| Setting | Control | Values | Description |
|---|---|---|---|
| Word wrap for new tabs | switch | **Off** | Long lines fold to the window. Alt+Z changes one tab. |
| Tab size | stepper | 1–16, **4** | Columns a Tab moves to. |
| Reflow column | stepper | today's range, today's default | Where Reflow paragraph breaks lines. |
| Line numbers | switch | today's default | |
| Blink the caret | switch | today's default | |
| Highlight the current line | switch | today's default | |
| Links | select | On Ctrl / Always underlined / Always tinted | How links in text look. Ctrl+click opens one. |

**Advanced** — rows with a secondary button each: Theme file "Edit…" (`Theme_Edit`), Keyboard
shortcuts "Edit…" (`Keys_Edit`), Colour rules "Edit…" (`Rules_Edit`), Folders "Themes" "Logs"
"Languages" (`Open_*_Folder`). Description of each: what the file is, one line.

**About** — "Newtpad {version}", the build date, "Check for updates" (`Check_For_Updates`,
primary button) and the result in the row's description, the licence line, the logs folder link.
*Amended 2026-12-13 (HANDOFF §6ez):* the Updates button is one button with three verbs: "Check
for updates", "Update to {version}" once a newer release is found (`Update_Install`), "Restart
now" once it is installed (`Update_Restart`). A switch row "Check at start" (`update_auto`, on
by default): once a day, at start, on a worker. On a copy that is not the installed one, a row
"Install" with a secondary button "Install Newtpad on this PC" (`Install_Newtpad`).

**Removed settings** (principle 3):

- **Interface font** — chrome is Segoe UI Variable (§2.5); a mono chrome font is the look D
  removes. `ui_font_family` is ignored and dropped on the next save.
- **Show menu bar: off** — replaced by Menu bar In title bar / Own row. `show_menu_bar=0`
  migrates to In title bar: the menus take 121 px of a row the user already has, and narrow
  windows fold them into ☰ anyway (§5).
- **Accent** — not shipped. The prototype's Teal and Amber cost three more palettes to measure
  for contrast in two themes, and one more question for every user. A theme file can set
  `accent` (and the derived roles follow), which is the edge where personalisation lives.
- **Reduce motion** (v1 NEW, never built) — Newtpad follows the Windows animation setting (§18).

### 11.4 Other screens

- **Undo history** (`history_draw`) stays a tab screen; it uses the sheet's body styles (row,
  heading, Text_Muted descriptions) on `Bg_Base`.
- **Theme, keys and rules files** open as normal text tabs, as today.

### 11.5 The question dialog

**Producer: `question_layout` (NEW, `src/ui/question.odin`)**: card, title, body (wrapped with
`shape_run`'s greedy break, max 3 lines), buttons right-aligned (or stacked full-width below
360 px). **Replaces every `MessageBoxW` question in `platform/file.odin`** — `confirm_discard`,
`confirm_question`, `confirm_reopen`, `confirm_lossy_encoding`, and `message_error` — except
the crash reporter (`crash.odin`), which runs when the renderer may be dead.

```
scrim     Scrim; the window is modal while the dialog is up
card      440 wide (min(440, W - 32)), padding 22 22 18, centred; top edge at 40 % of the
          window height minus half the card; Bg_Raised, Border_Strong, radius 12, Lift
title     16 / 22 600 Text_Primary
body      13 / 20 Text_Secondary, 8 below the title
buttons   30 tall, gap 8, 20 below the body; order: primary, other, Cancel (right end)
```

- **Keys:** the primary button has focus when the dialog opens, unless the primary loses data
  (then Cancel has focus). Enter = the focused button, Esc = Cancel, Tab / Shift+Tab move, and
  each button's underlined letter works without Alt.
- **Becomes asynchronous.** A message box blocks inside the caller; the dialog cannot. Each caller
  passes a continuation (`Question{kind, doc, on_answer}`) and returns; the answer runs the rest
  next frame. The driver's `drive_trip` stubs become `drive answer <button>`.

**Wording** (the target; batch 6 checks each caller's real choices before it changes one):

| Question | Title | Body | Buttons |
|---|---|---|---|
| Close a dirty tab | Save changes to {name}? | If you close it without saving, your changes are lost. | **Save** · Close without saving · Cancel |
| … untitled | Save this text? | This tab has text that is not saved in a file. If you close it without saving, the text is gone. | **Save…** · Close without saving · Cancel |
| Reopen as an encoding | Reopen {name} as {encoding}? | Newtpad reads the file again from disk. The changes you have not saved in this tab are lost. | Reopen · **Cancel** (focus) |
| Save in an encoding that loses characters | Some text cannot be saved as {encoding} | {n} characters have no {encoding} form and will be saved as "?". | **Save as UTF-8** · Save as {encoding} · Cancel |
| Other yes / no questions (`confirm_question` callers, the updater) | the caller's question, as a sentence | one sentence that says what happens | the caller's verbs, never "Yes" / "No" |

**Errors are not questions.** `message_error` callers (save failed, open failed) become an
Error notice (11.6) with actions, e.g. *Could not save notes.txt. The file is read-only.*
[Save as…] [Try again]. Nothing that only informs is modal.

### 11.6 Notices

**Producer: `notice_layout` (NEW, `src/ui`)**: card, icon, text (max 3 lines), actions, close.
Replaces the status-bar notice line (`Notice_Kind` Info / Success / Error and its drawing in
`render_frame`). `Notice_Kind` stays.

```
card      min(420, W - 32) wide, centred, bottom edge 16 above the footer;
          Bg_Raised, Border_Strong, radius 12, Lift; padding 12 8 12 14
row       [icon 16 | 10 | text 13 / 18 (flex) | actions | close 28]
icon      Info: none; Success: check in Success; Error: `alert` in Danger
text      first sentence 600 Text_Primary when the notice has two parts, rest Text_Secondary
actions   link buttons in Accent_Text, 12 gap
```

- **Info and Success hide after 7 s**; the timer pauses while the pointer or keyboard focus is in
  the card. **Error stays** until closed or acted on.
- **One at a time.** A new notice replaces an Info or Success one; it waits behind an Error.
- **A plain save shows no card** — the footer says "Saved" for 1.5 s (§13.1).
- **Wording:** sentences in sentence case, no `[BRACKET CAPS]` prefixes, no "Error:" label (the
  icon says it). Headless tests that match notice strings move to `Notice_Kind` + a stable
  `notice.id`, not the English text.
- Motion: opacity, 50 ms (§18).

### 11.7 Font screen (inside the sheet)

v1 §11.1's content stands: the breadcrumb, the real-work preview (pangram, `il1| oO0 -> == !=`, a
coloured code sample), the explanatory line about proportional fonts (12 px `Text_Muted`), live
application. Controls become §11.2's: Family select, Style segmented, Size stepper, Ligatures
switch only if `font_page_draw` has it today. It edits the editor font only (the interface font is
gone; the reading font is §11.3's segmented control).

---

## 12. Find, Replace, Filter

> **Changed from the 2026-07 spec:** kept the count beside the field, selection seeds the search,
> Enter / Shift+Enter / F3, Esc keeps the caret, inline regex errors, original line numbers in the
> filter. Changed: a floating card at the top right instead of a bar; options in a menu with
> chips for the ones that are on (S2); All tabs is a chip; the filter is a band with a sentence;
> gap rows. Dropped: the full-width bar and `Aa ab| .*` glyph toggles. Why: D (C's card), and
> glyph toggles mean nothing to a general user.

### 12.1 The find card

> **Amended 2026-12-13 (owner decision D05; HANDOFF §6ew).** **Tab order is fields first:** Tab goes from Find to Replace,
> as it always did, then to the buttons and the chips; Tab from the query into the filter list is
> kept. §18.2's "visual order" does not apply inside the find card.

**Producer: `find_card_layout` (NEW, `src/ui/find.odin`)**, replacing `find_controls`,
`find_actions` and `find_input_box` (`find.odin`). Output: card rect; per row the field, its
text box (from `field_layout`), the chip rects, the count, and every button. Consumers: draw,
hit, hover, caret / selection / click in the field, keyboard focus, `findalltest`'s seam (drawn
== clickable at 13 widths × 3 scopes, kept), the driver's `find.ctl[k]`, and **ensure-visible**:
the card rect is an obstruction, so a hit is never scrolled under it.

```
card       452 wide (min(452, editor width - 32)); 12 below the editor's top, 24 from its right;
           Bg_Raised, Border_Strong, radius 12, Lift; padding 6
find row   36: [field (flex) | 6 | count | up | down | options | close]
  field    30 tall, Bg_Sunk, radius 6, padding 0 10; search icon 16 Text_Muted, 8, query 13 px,
           then the active chips, right-aligned inside the field
  count    12 px Text_Muted, "3 of 349", min 64 wide so it does not jump; "No results" in Danger
  buttons  28 x 28 icon buttons: chevron up, chevron down, options, close
replace row 36 (Replace only): [field (flex, replace icon) | 6 | Replace | Replace all]
           buttons 30 tall secondary; Replace all is a secondary button too
```

**Options (S2 = A).** The `options` button opens a §6.2 menu with four checked rows: Match case
(Alt+C), Whole word (Alt+W), Regular expression (Alt+R), All open tabs (Alt+A) — today's
`Find_Toggle_*` commands and keys. **Each option that is on shows a chip inside the field**:
"Match case ×", "Whole word ×", "Regex ×", "All tabs ×" — 24 tall, radius 4, `Accent_Wash` fill,
12 px `Accent_Text`; the × turns it off. When the chips would leave the query box under 120 px they
fold into one chip, "3 options". All tabs is offered only when `find_scope(app).offered`, as today.

- **No results:** the field gets a 1 px `Danger` border, the count says "No results" in `Danger`.
- **Invalid regex:** the same border; the count's place holds the reason ("Unclosed group") in
  `Danger`, end-ellipsised, full text in the tooltip.
- **All tabs:** the count reads "12 in 3 tabs"; Enter moves through tabs as today.
- **Keys kept:** Ctrl+F, Ctrl+H, Enter, Shift+Enter, F3, Shift+F3, Esc, Alt+C / W / R / A.

### 12.2 The matching-lines band (filter)

**Producer: `filter_band_layout` (NEW, `src/ui`)**, replacing `filter_banner_band`
(`doc.odin`). It owns the band rect and its controls; the editor's top edge moves down by the
band's height (the same input the gutter, wrap and hit-test already take from
`filter_banner_band`).

```
band     40 tall, full editor width, Accent_Wash, padding 0 10 0 20, 1 px Border_Subtle below
left     lines icon 16 Accent_Text · 10 · "Showing 18 of 340 lines with "ERROR"" 13 px,
         numbers 600 Text_Primary, rest Text_Secondary; the query in straight quotes,
         end-ellipsised at 40 % of the band
right    "Show nearby lines" switch (Filter_Context_Toggle) · 16 · "Show all lines" link button
         (Accent_Text) · close 28 x 28
progress 2 px Accent bar on the band's bottom edge, width = fraction scanned, while scanning
```

- **While scanning:** "18 lines so far…" then the full sentence. Esc cancels and keeps results.
- **Gap rows** (`filter_gap_label`): where lines are hidden, one row at line height,
  `Bg_Sunk`, text "41 lines hidden" 12 px `Text_Muted` at the text's left edge, 1 px
  `Border_Subtle` above and below. Clicking it does what a click does today.
- **Line numbers** stay the original numbers, `Text_Muted`.
- Ctrl+L (`Filter_Open`) and Edit ▸ Show only matching lines open it; the find card's query
  drives it, as today.

---

## 13. Status bar — the footer

> **Changed from the 2026-07 spec:** kept "every cell is clickable", "Saved for 1.5 s", the
> selection count. Changed: 28 px, no fill (`Bg_Base`) and no border; quiet by default (position
> and file type always; encoding, line endings, tab size on hover or when unusual); each cell opens
> a flyout. Dropped: cell dividers, the line count and file size cells, errors filling the bar
> (they are notices, §11.6). Why: the owner's Q4 = A.

### 13.1 Cells

**Producer: `status_bar_layout` (exists, `doc.odin`, returns `ui.Button` cells) → `footer_layout`
in `src/ui`**, taking a list of cells (label, priority, side, shown) and the width; output
cell rects with hit areas the full 28 px height. Consumers: draw, hit, hover, the flyout anchor,
keyboard focus, `statusbartest`, the driver's `status.cell[k]`.

```
footer   28 tall, Bg_Base, no border; padding 0 8 0 10
cell     22 tall, radius 6, padding 0 8, gap 2; 12 px Text_Muted
         hover Bg_Hover + Text_Primary; pressed Bg_Press; flyout open = hover look
```

| Side | Cell | Shown | Click |
|---|---|---|---|
| left | "Not saved" / "Saved" | "Saved" for 1.5 s after a save (in `Success`); "Not saved" never — the tab's dot says it | — |
| left | "18 of 340 lines" | while the filter is on | focuses the band |
| left | "42 selected" (and ", 3 lines") | with a selection | — |
| left | "Following" | while tailing a growing file | stops following |
| right | Write · Split · Read | tabs whose type has a reader (Markdown, HTML), and a tab in Split or Read; segmented, 20 tall | sets the view |
| right | Text · Table | CSV / TSV and other delimited tabs, and a tab in Table | sets the view |
| right | "125 %" | zoom ≠ 100 % | back to 100 % |
| right | "Tab size: 4" | on hover | indent flyout |
| right | "CRLF" / "LF" / "Mixed" | on hover, or always when Mixed (`Warning` text) | line endings flyout |
| right | "UTF-8" / "UTF-16 LE" / "Windows-1252" | on hover, or always when not UTF-8 | encoding flyout |
| right | file type ("Markdown") | always | file type flyout |
| right | "Ln 124, Col 94" | always (`Ln ~N` when estimated, HANDOFF §6ee) | the palette at ":" |

- **"On hover"** means while the pointer is anywhere over the footer, or keyboard focus is in it
  (F6), and for 1 s after the pointer leaves. Cells appear and disappear with no motion, and the
  always cells do not move when they do (right side is laid out from the right edge).
- Order from the right edge: position, file type, encoding, line endings, tab size, zoom, the
  view switch. At narrow widths cells drop from the left end of that list (§5).
- **Errors** are not drawn in the footer any more; the "Danger fills the bar" state is gone.

> **Amended 2026-12-13 (owner decision D09; HANDOFF §6ew).** The two view switches show **only** on a tab whose type has
> the views: Write · Split · Read on a type with a reader (Markdown; HTML since v0.134.0), Text ·
> Table on delimited data. An untitled or Plain Text tab shows neither — this section named the
> tabs but did not say others must not show them, and an untitled tab showed both. The commands
> are not gated: Ctrl+M, Ctrl+T, View ▸ Markdown view, View ▸ Table view and the palette still put
> an untitled tab in those views, and a tab that is in one shows its switch, so the way back is
> on screen. Set File Type to Markdown on an untitled tab and the switch appears.

### 13.2 Flyouts

**Producer: `picker_layout` (NEW, `src/ui`)** — one list widget for every flyout, the same row
model as the palette (§7). Anchored above its cell: bottom edge 6 above the footer, right edge on
the cell's right (flipped left to stay 8 in the window). 290 wide; Bg_Raised, Border_Strong,
radius 12, Lift; optional query field (34 tall, 6 margin); list max 330; optional note row
(12 px `Text_Muted`, Border_Subtle above). Esc closes; ↑ ↓ Enter work; typing filters when there is
a query field.

| Flyout | Query | Rows | Note |
|---|---|---|---|
| File type | "Search file types" | "Detect automatically", then every type, the current one checked (today's `Pick_Kind.File_Type` list) | "Changes how this tab is coloured. The file is not changed." |
| Encoding | none | heading "Reopen with" — UTF-8, UTF-16 LE, Windows-1252; heading "Save with" — the same three, current checked | "Reopen reads the file again from disk." |
| Line endings | none | Windows (CRLF), Unix (LF); current checked | "Mixed" files: "This file has both. Pick one to use for all lines." |
| Tab size | none | 2, 4, 8, current checked; "Other… (Settings)" | "For all files." (`tab_width` is one global setting) |
| Position | — | opens the palette in Go to line mode, not a flyout | — |

---

## 14. 10 GB and still smooth

> **Changed from the 2026-07 spec:** kept every UI rule. Changed: the mechanism text, which
> described memory mapping; the block reader replaced it (HANDOFF §6ea, CLAUDE.md's Buffer row).
> The progress hairline now lives on the band (§12.2). Dropped: the mmap block. Why: the code.

The mechanism is `plat.File_Source` (64 KB blocks on demand, workers stream, a spool once edited)
and the existing line-index and filter workers. The UI rules:

1. **No modal, ever.** The first screen of text shows before the index exists.
2. **Progress is a hairline:** 2 px `Accent` along the bottom of the band, width = fraction
   scanned, gone at 100 %. The only loading affordance in the app.
3. **Counts are provisional:** "1,284 lines so far…", then "Showing 1,284 of 134,217,728 lines".
   Never a spinner. `Ln ~N` where the line number is estimated.
4. **Esc cancels** and keeps the partial results.
5. **The scrollbar is honest:** thumb size reflects bytes, not lines found.
6. **Typing stays live:** the filter query debounces, cancels and restarts.
7. **Degrade one thing only, and say so** in one sentence (an Info notice, once per tab).

---

## 15. The empty tab and first run

> **Changed from the 2026-07 spec:** kept "the caret is already there", no splash, no recent-files
> grid. Changed: one hint line instead of three, and it says the words. Dropped: the three
> bottom-left hints. Why: D (A's empty state); general users.

- **New tab:** the caret at the text origin, blinking. On the line below it, one line of
  13 px `Text_Muted` chrome text: "Type, or drop a file here · Ctrl+O to open". It goes on the first
  keystroke or drop, never fades.
- **First run** (no settings file): one empty tab, Follow Windows, menus in the title bar. No
  welcome screen, no tour. *Amended 2026-12-13 (owner decision, HANDOFF §6ez):* "no notice"
  has one exception. A copy that is not the installed one (a download, a portable copy) shows
  one Info notice at start: "Install Newtpad on this PC? It adds Newtpad to the Start menu and
  to Open with." with **Install** and **Don't ask again**. It is a notice (§11.6), never a
  modal, and it shows at every start until the user installs or says no. The installed copy
  never shows it.
- **Drop target:** §8.

---

## 16. Icon

> **Changed from the 2026-07 spec:** kept 16a "caret on paper" as the choice (v1 recommended it)
> and the sizes. Changed: the same drawing is now the in-window app mark (§4.5). Dropped: 16b and
> 16c. Why: D puts the mark in the title bar, so the icon and the window must match.

- **16a Caret on paper:** paper `#F2EBE0` with a `#B9B0A2` border, two text lines `#8A8076`, the
  clay caret `#B0542A`. One `.ico` with 16, 20, 24, 32, 48, 64, 256, each drawn for its size
  (`tools/gen_icon`; batch 2 checks its output against this description and the 16 px app mark).
- The icon does **not** change with the theme. The in-window mark's caret does (it is `Accent`).
- *Amended 2026-12-13 (owner decisions D01, D02; HANDOFF §6ew):* 16a is the icon (as built in
  v0.130.0), and its paper's corner radius is **3** units, the same as the app mark (§4.5).
- Still owed for a product: a document icon per associated extension and a monochrome
  notification-area variant.

---

## 17. Themes and colour rules

> **Changed from the 2026-07 spec:** kept "never clamp, warn once", `base` inheritance, the theme
> file as a tab, the colour-rules notes. Changed: the contrast pairs (D's roles), the warning is a
> notice, Follow Windows is built (§1.6), high contrast is specified. Dropped: "ship one
> high-contrast theme" (Windows' own high-contrast colours are used instead). Why: D's roles; HC
> users have already chosen their colours.

**Contrast warning** — an Info notice (§11.6), once per save of a theme file:
*Text on the editor background is 2.9 : 1, below the 4.5 : 1 needed. Applied anyway.*
[Show all]. Pairs checked: `Text_Primary` on `Bg_Base`; `Text_Secondary` on `Bg_Panel`;
`Text_Muted` on `Bg_Base` and on `Bg_Hover`; `Text_Primary` on `Selection_Doc`; `Text_Primary`
on `Find_Match_Bg`; `On_Match_Current` on `Find_Match_Current`; `On_Accent` on `Accent`;
`Accent_Text` on `Accent_Wash`.

- **Theme editing stays a normal tab** (`Theme_Edit`); Ctrl+S applies it live.
- **Themes shipped:** Light, Dark, Obsidian Light, Obsidian Dark, plus Follow Windows.

### 17.1 Colour rules — UI notes

v1's two notes stand: say when a colour rule is inactive because the lexer coloured the line
first (now an Info notice), and keep `Bg_*` roles out of the rules docs and warn when a rule
uses one.

### 17.2 High contrast

On `SPI_GETHIGHCONTRAST` with `HCF_HIGHCONTRASTON` (read at start, re-read on
`WM_SETTINGCHANGE` and `WM_SYSCOLORCHANGE`), Newtpad ignores the chosen theme and builds one from
`GetSysColor`:

| Roles | System colour |
|---|---|
| every `Bg_*`, `Segment_On`, `Table_Zebra`, `Accent_Wash`, `Log_Error_Row` | `COLOR_WINDOW` |
| every `Text_*` except `Text_Dim`, every `Syn_*`, every `Md_*` text role | `COLOR_WINDOWTEXT` |
| `Text_Dim` | `COLOR_GRAYTEXT` |
| `Border_*`, `Control_Border`, `Scrollbar_Thumb` | `COLOR_WINDOWTEXT` |
| `Bg_Hover`, `Bg_Press`, `Selection_*`, `Accent`, `Accent_*`, `Find_Match_*`, `Focus_Ring`, `Caret` | `COLOR_HIGHLIGHT`; text on them `COLOR_HIGHLIGHTTEXT` (`On_Accent`, `On_Match_Current`) |
| `Link`, `Accent_Text` | `COLOR_HOTLIGHT` |
| `Danger`, `Warning`, `Success` | `COLOR_WINDOWTEXT` (state is also carried by icon and text) |
| `Lift` | fully transparent (no lift) |
| `Scrim` | fully transparent; floating surfaces get a 2 px border instead of 1 |

The caption close button uses `COLOR_HIGHLIGHT` instead of red. The app mark keeps its colours.

---

## 18. Motion, focus, accessibility

> **Changed from the 2026-07 spec:** kept 50 ms, colour or opacity only, the AA rules, "be honest
> about screen readers". Changed: the list of animated things (floating surfaces), a real focus
> model with F6 regions, the ring's 2 px offset. Dropped: the Reduce motion setting (Windows'
> setting is followed), "chrome scales with the interface font". Why: D's surfaces; the interface
> font is gone.

### 18.1 Motion

```
hover and pressed fills (tabs, rows, buttons, cells)  50 ms ease-out, colour only
tab reorder                                           50 ms ease-out, x only
floating surfaces appear (menus, flyouts, palette,    50 ms, opacity only; no scale, no slide;
  find card, sheet, dialog, notice, tooltips)         disappear 0 ms
everything else                                       0 ms: caret, scroll, typing, selection,
                                                      resize, divider, theme change, zoom
```

`SPI_GETCLIENTAREAANIMATION` false → every duration is 0 and the caret does not blink.

### 18.2 Focus and the keyboard

- **Regions, in F6 order:** title bar (menus, tabs, `+`, search) → editor → find card → band →
  footer. Shift+F6 goes back. A region that is not shown is skipped. F6 is a new binding.
- **Inside a region:** Tab / Shift+Tab move between controls in visual order (the find card
  is the exception: fields first, §12.1, D05); ← → move along the
  title bar and the footer; Enter or Space activates. In the editor, Tab types a tab (it does not
  move focus) — F6 is the way out.
- **Floating surfaces trap focus** (menus, palette, flyouts, sheet, dialog) and return it to the
  control that opened them when they close.
- **Alt** — §6.1. **Esc** backs out one level and never loses work.
- **The ring:** 2 px `Focus_Ring`, 2 px outside the control, the control's radius + 2. Drawn with
  the stroke parameter (§19) as one instance. **Keyboard focus only** (set on a key that moved
  focus, cleared on a pointer press).
- **Producer:** focus is state in `program` (`Focus_Id`: region + index); the ring's rect is
  always the focused control's rect from its own layout producer. No widget draws its own ring.

### 18.3 States, everywhere

| State | Rule |
|---|---|
| Hover | `Bg_Hover` fill, label to `Text_Primary`. Never a border change alone. |
| Pressed | `Bg_Press` (primary: `Accent_Pressed`). |
| Selected / on | Checked = `check` in `Accent`; on-switch = `Accent` track; selected segment = `Segment_On`; current tab = card. |
| Disabled | `Text_Dim` label and icon, no hover, no pressed, and the reason in the hint column or tooltip. Disabled controls still take keyboard focus in menus (to read the reason). |

### 18.4 Accessibility

- **1.4.3:** every text pair in §1 is AA except `Text_Dim` on disabled controls (exempt).
- **1.4.11:** caret, focus ring, switch and checkbox outlines (`Control_Border`), scrollbar
  thumb ≥ 3 : 1. Hairlines are decorative and never the only cue.
- **1.4.1:** the dirty dot also turns into × with a "Not saved" tooltip, and the footer says
  "Saved"; the current hit differs by fill, ring and the count; malformed rows have a bar.
- **Hit targets ≥ 24 × 24.** The tab close glyph is 14 in a 24 × 30 hit area.
- **Screen readers:** not supported in v1 (no UI Automation provider). Say so in the docs.
- **Text size:** the editor zooms (Ctrl+=). Chrome follows DPI only; Windows' "Text size"
  setting (`TextScaleFactor`) is not followed yet — out of scope for D, recorded as owed.
- **Gamma-correct blending** is kept as written in v1 (§19).

---

## 19. Rendering pipeline

> **Changed from the 2026-07 spec:** kept one SDF rounded-rect shader for every rect, no blur
> pass, render on demand. Changed: the instance struct is the as-built 64-byte `Quad` plus a
> `stroke` field; shadows are flat offset rects; icons go through the glyph atlas; batching comes
> from a draw list (the start of `src/renderer`). Dropped: "two draw calls per frame" as a fact
> (it is a target; today each `quads_draw` call is its own draw). Why: the code at v0.117.0.

### 19.1 Rects

As built (`platform/quads.odin`): `Quad{pos, size, color, radius [4]f32 (TL TR BR BL), softness,
_pad [3]f32}`, 64 bytes, drawn by `QUAD_HLSL`'s `sd_round_box` with `fwidth` anti-aliasing and a
hard fast path. **Target: one new field in the pad, so the size stays 64 bytes:**

```odin
Quad :: struct {
    pos, size: [2]f32,
    color:     [4]f32,
    radius:    [4]f32,      // per corner
    softness:  f32,         // kept; unused by D
    stroke:    f32,         // NEW: 0 = filled; > 0 = a ring this many px wide, inside the edge
    _pad:      [2]f32,
}
```

```hlsl
float d   = sd_round_box(local, half, r);
float w   = fwidth(d);
float cov = saturate(0.5 - d / w);                    // fill coverage, as today
if (stroke > 0) cov *= saturate(0.5 + (d + stroke) / w);   // ring: inside edge minus inner edge
```

- **A bordered card is two instances:** the border colour filled, then the fill inset by 1 px
  with radius − 1. (Or one fill + one stroke ring; the two-fill form needs no shader change and is
  what batch 1 uses if the ring is not ready.) **Hairlines** are 1 px fills on whole pixels.
- **Circles** (dirty dot, switch knob) are rects with radius = half the size.
- **The lift** is one filled instance in `Lift`, same size and radius as the surface, offset
  `max(1, round(3 s))` down, drawn before it. No softness, no blur.
- **The focus ring** is one stroke instance (§18.2), replacing today's four quads.

### 19.2 Glyphs and icons

DirectWrite rasterises glyphs into the one shared atlas (1024 → 4096, `Glyph_Key{set, face,
index, px}`), as built; `text_reset_atlas` on DPI change. **Icons** (§2.6) are rasterised on the
CPU into the same atlas under `Font_Set.Icon` and drawn as glyph quads with the caller's colour.

### 19.3 Draw list and batching — the start of `src/renderer`

Today every `quads_draw` call maps the buffer and issues its own `DrawInstanced`, and glyph runs
draw separately (`drawcount` counts them). D adds many small rects (cards, lifts, borders,
chips). **Target: a `renderer.Draw_List`** in `src/renderer` — an ordered list of commands
(rects, glyph runs, icon glyphs, scissor changes), each command appending instances; consecutive
commands of the same kind merge into one draw. `program` fills it; one `renderer.flush` submits
it. The chrome moves to it in batch 1; the editor and preview move later (plan, "the renderer
extraction").

**Budget** (asserted by `drawcount` and a timing mode): a full chrome frame with a menu open
≤ 24 draw calls and ≤ 1,500 rect instances; ≤ 1 ms CPU to build at 4K on the owner's machine;
no per-frame heap allocation (temp allocator only, as CLAUDE.md's Memory row).

### 19.4 Rules kept from v1

- Blend in linear (the shader converts sRGB → linear, as built).
- Render on demand; idle cost zero; the caret blink is the one timer.
- Snap every edge to whole device pixels before it reaches the shader (`snap()`).

---

## 20. Build order

> **Changed from the 2026-07 spec:** kept "ordered by dependency". Changed: the list is D's.
> Dropped: v1's 13 steps (most are built). Why: the plan document owns the order now.

The order, sizes, tests and picture gates live in
[`docs/superpowers/specs/2026-12-11-ui-hearth-plan.md`](../superpowers/specs/2026-12-11-ui-hearth-plan.md).
In short: (1) roles, Follow Windows, rect stroke, draw list; (2) proportional chrome text and
icons; (3) the title-bar row; (4) menus, submenus, context menus, palette; (5) footer and
flyouts; (6) find card and band; (7) question dialog and notices; (8) Settings sheet;
(9) focus regions, high contrast, scrollbars, editor details, empty state.

---

## 21. Anti-slop constraints

> **Changed from the 2026-07 spec:** kept the list. Changed: the radius cap is 12 (floating
> surfaces only), and the "shadows on two surfaces" rule names D's floating surfaces. Dropped:
> nothing. Why: D rounds cards more and lifts every floating surface by 3 px.

- One accent, used only for state.
- Warm neutrals, so the surface reads as paper rather than tooling.
- Radii 4 / 6 / 8 / 12; 12 only on floating surfaces. Never 16.
- No gradient. No blur. No translucency over content except the `Scrim` behind a modal.
- The lift is flat and only under things that float (menus, palette, flyouts, find card, sheet,
  dialog, notice, the active tab's 1 px).
- Icons only where §2.6 lists them; no emoji anywhere.
- Type does the hierarchy; colour marks state.
- The calm comes from the warmth of the greys and the space around the text.
