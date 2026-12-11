# UI redesign research: reference apps and Windows conventions

Research date: 2026-12-10. Scope: how the owner's reference apps (Obsidian, Typora, iA Writer, Zed, Linear, Raycast) and Windows 11 / Windows 11 Notepad handle frame, menus, status, find, settings, palette, type, colour, icons and spacing. Also what users dislike about Notepad++ and about the new Windows Notepad.

Conventions:
- A URL after a claim is the source that was read (fetched or a search-result summary of that page).
- **[unverified]** = from memory or a secondary source only. Check before you build on it.
- **[page failed]** = the page did not load; noted where it matters.

---

## 1. The frame: title bar, tabs, file name

- **Windows guidance.** Standard title bar is 32 px; it grows to 48 px if it holds a search box or a person picture. Window icon 16 px, 16 px from the left edge. Title uses Segoe UI Variable *caption* style. All empty space must drag; right-click shows the system menu; double-click toggles maximize. Title elements go semi-transparent when the window is inactive. "If you use tabs as the main element of your app, use the title bar space and keep caption controls anchored to the right." https://learn.microsoft.com/en-us/windows/apps/design/basics/titlebar-design
- **Caption buttons.** Microsoft names the glyphs (E921 minimize, E922 maximize, E923 restore, E8BB close) and says backplates are full-bleed, with rest/hover/pressed/active/inactive states (same URL). The 46 px width is not in that doc. It is consistent with a third-party mod's doc (46 px at 100% scale, https://windhawk.net/mods/caption-buttons-customizer) and Chromium's 32 px caption height (https://chromium.googlesource.com/chromium/src.git/+/fafff21/ui/views/window/caption_button_layout_constants.cc). Treat 46 x 32 epx as **[unverified as an official spec]**; read the live value from the system metric.
- **Snap layouts.** They show on maximize-button hover. A custom-drawn title bar must return `HTMAXBUTTON` from `WM_NCHITTEST` over its maximize button, or snap layouts do not appear. Support a minimum window width of 500 epx at most, ideally 330 epx or less. https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-snap-layout-menu
- **Windows 11 Notepad.** Tabs in the title bar since January 2023 (Notepad 11.2212.33.0). Untitled tabs take a name from their content; the unsaved indicator is a dot on the tab; closing a dirty tab focuses it and prompts. https://blogs.windows.com/windows-insider/2023/01/19/tabs-in-notepad-begins-rolling-out-to-windows-insiders/ , https://www.howtogeek.com/866590/notepad-is-getting-tabs-on-windows-11/ . Windows Terminal and File Explorer use the same tabs-in-title-bar pattern **[unverified, from memory]**.
- **Obsidian.** Three window-frame styles: Obsidian frame, Native frame, Hidden frame. Hidden (no title bar, "only the top row of tabs") became the default in 1.0. https://obsidian.md/help/appearance , https://obsidian.md/blog/1-0-theme-migration-guide
- **Zed.** Custom title bar with project name, branch name, user menu and an optional `show_menus` (default false); all toggleable. Tab close button shows on hover by default; file icons on tabs off by default. https://zed.dev/docs/visual-customization
- **Typora.** Native Windows title bar and menu bar; file name in the window title **[unverified, from memory]**.
- **iA Writer.** On macOS the file title sits in the window title and can be renamed in place **[unverified, from memory]**; no Windows-specific source found.
- **Linear (2026 refresh).** Desktop tabs became "more compact, with smaller icon-only tabs and rounded corners instead of spanning the full screen width." https://linear.app/blog/behind-the-latest-design-refresh

**Implications for Newtpad**
- Put tabs in a 32 px title bar (Notepad, Terminal, Obsidian pattern). Drop the separate title line. Keep three caption buttons right-anchored, about 46 epx each, full-bleed hover, red close.
- Hit-test the maximize button as `HTMAXBUTTON` or Windows 11 users lose snap layouts; this is the one Windows behaviour users notice at once.
- Show "dirty" as a dot on the tab (it swaps with the close "x" on hover, Notepad style). Do not put status text in the tab.
- Dim title-bar content when the window is inactive.

## 2. The menu

- **Windows 11 Notepad:** menu bar reduced to **File, Edit, View**, plus a gear for Settings. Word wrap moved from Format into View. https://www.thurrott.com/books/windows-11-field-guide/productivity-apps/334641/notepad-25h2 (search summary), https://www.windowscentral.com/software-apps/windows-11/10-features-you-probably-didnt-know-about-notepad-for-windows-11 (search summary). Exact menu list **[partly unverified]**.
- **Obsidian:** no visible menu bar in the default (hidden) frame. A left **ribbon** of icons holds commands; new vaults hide it, and "most of its actions are still available from the Command palette." Settings, help and vault switcher sit in a profile area at the bottom of the left sidebar. https://obsidian.md/help/User+interface/Ribbon
- **Typora:** native menu bar (File, Edit, Paragraph, Format, View, Themes, Help) **[menu list unverified, from memory]**.
- **Zed:** application menu (hidden in the title bar by default on Linux/Windows via `show_menus: false`), command palette, few icons. https://zed.dev/docs/visual-customization
- **Linear:** Cmd/Ctrl+K command menu "gives you access to all actions applicable to your view or selection" plus a sidebar; right-click menus show each action with its shortcut, as a way to learn them. https://linear.app/changelog/2019-10-07-contextual-command-menu , https://linear.app/blog/invisible-details
- **Raycast:** the product is the palette; there is no menu.
- **Windows menu guidance:** icons in menus only for the most-used, well-known or self-explaining commands; "Cryptic icons aren't helpful, create visual clutter." Menu icons are 16 x 16. https://learn.microsoft.com/en-us/windows/apps/design/controls/menus

**Implications for Newtpad**
- Replace File/Edit/View/Encoding/Help with either (a) Notepad's three menus, or (b) one "hamburger"/app menu plus the palette. Encoding belongs in a status-bar picker, not a top-level menu.
- Make the right-click menu do Linear's job: common actions with shortcuts shown right-aligned, which teaches keys without "key hints everywhere".
- Keep the palette the hub, but never the *only* path for a non-technical user (Obsidian keeps a gear icon for Settings for this reason).

## 3. The status line

- **Windows 11 Notepad:** status bar on by default: Ln/Col, character count (document, or "selection of total" when text is selected; added December 2023), zoom %, line ending, encoding. https://www.ghacks.net/2023/12/08/windows-11s-notepad-is-getting-a-character-count-on-the-status-bar/ , https://en.wikipedia.org/wiki/Windows_Notepad . Exact order **[unverified, from memory]**: `Ln 1, Col 1 | 0 characters | 100% | Windows (CRLF) | UTF-8`.
- **Obsidian:** small status bar in the bottom-right corner only; word count plugin shows words and characters (not clickable); Sync shows status and opens a log on click. Plugins add items. https://obsidian.md/help/status-bar
- **Zed:** status bar items are buttons that open pickers: cursor position (opens go-to-line), language (opens language picker), line endings (off by default), encoding. Encoding default is `"non_utf8"`: **hidden for UTF-8 without BOM, shown only when unusual.** https://zed.dev/docs/visual-customization
- **Typora:** word count in the status bar on Windows (title bar on macOS); click opens a popover with words, characters, lines, reading time. Status bar can be hidden in Preferences > Appearance. https://support.typora.io/Word-Count/
- **iA Writer:** no dense status bar; a word/character/reading-time counter **[unverified, from memory]**.
- **Modified state:** dot on the tab (Notepad, above). Zed and VS Code use the same dot **[Zed/VS Code dot unverified, from memory]**.

**Implications for Newtpad**
- Adopt Zed's rule: **show the default silently, show the exception.** UTF-8 and the file's native line ending need no cell; UTF-16, BOM, mixed endings or read-only get a visible chip.
- Every cell that remains is a button that opens a picker (Zed), not a read-out.
- Target at most 3-4 items, right-aligned, Obsidian-sized. Ln/Col and character count are what Notepad users expect to see.

## 4. Find and replace

- **Windows 11 Notepad:** the 2021 redesign merged the old two dialogs into one floating bar at the top of the document (Ctrl+F, Ctrl+H). https://blogs.windows.com/windows-insider/2021/12/07/redesigned-notepad-for-windows-11-begins-rolling-out-to-windows-insiders/ , https://www.theregister.com/2021/12/08/notepad_windows_11_update/
- **Zed:** buffer search bar with toggles for case sensitivity, whole word, regex, and a replace toggle that expands a second row. Source-code and third-party descriptions only: https://deepwiki.com/zed-industries/zed/4.4-search-system . Official docs page not found.
- **Obsidian:** Ctrl+F find, Ctrl+H replace; Previous/Next, Find all, Replace, Replace all. https://obsidian.md/help/find-and-replace . It has **no** match-case, whole-word or regex options in the in-file bar; users ask for them on the forum and plugins fill the gap. https://forum.obsidian.md/t/improve-single-file-find-search-by-adding-selection-casing-whole-word-regexp/29660
- **Typora:** Ctrl+F find panel, Ctrl+H find-and-replace panel; regex support and a "current match / total" indicator since 1.3. https://support.typora.io/Search , https://support.typora.io/What's-New-1.3

**Implications for Newtpad**
- One bar at the top of the text pane, not a dialog. Find row by default; Replace row expands below.
- Show "3 of 17" in the field. Put case/word/regex behind small icon toggles (Zed) so non-technical users see a plain search box; Obsidian shows a writer-first app can ship without them, but log/config users need them.

## 5. Settings

- **Obsidian:** settings open embedded (a modal) by default, optionally in a separate window. Sections: Options (General, Editor, Files and links, Appearance, Hotkeys...), Core plugins, Community plugins. Search exists on the Hotkeys and plugin pages, not globally. https://obsidian.md/help/settings . Left-sidebar layout **[from memory, page does not state it]**.
- **Typora:** native Preferences window with sections including Markdown, Appearance (themes), Export, Image. https://support.typora.io/Images , https://support.typora.io/About-Themes/ (Full section list **[unverified]**.)
- **Zed:** `settings.json` only until fall 2025; a graphical **Settings Editor** shipped then: "a window with categories on the left and controls on the right," in its own window because user settings are global. Reason: "impossible to make new settings discoverable with a simple JSON file." https://zed.dev/blog/settings-ui (2025-12-12)
- **Windows 11 Notepad:** a settings page (gear) with App theme (Light / Dark / Use system setting, default system), Font (family, style, size, live preview), word wrap, startup behaviour, and later an "Advanced features" toggle for AI. https://www.windowscentral.com/software-apps/windows-11/10-features-you-probably-didnt-know-about-notepad-for-windows-11 , https://blogs.windows.com/windows-insider/2021/12/07/redesigned-notepad-for-windows-11-begins-rolling-out-to-windows-insiders/

**Implications for Newtpad**
- A settings page with a left category list and right controls is the convention in all of Obsidian, Zed and Notepad. Keep it short: Notepad's page fits on one screen.
- Font choice needs a live preview (Notepad). Keep a "open settings file" escape hatch for power users (Zed kept JSON).

## 6. Command palette

- **Raycast:** one search bar on top, focused on open. Empty state shows Favorites first, then recent items. Fuzzy match ("msg" finds Messages); ranking: alias, fuzzy title score, subtitle/keywords, then frecency. Aliases show as a tag beside the name. https://manual.raycast.com/search-bar . Ctrl/Cmd+K opens an **Action Panel** for the selected item; the first action is primary and runs on Enter; actions are in named sections; each shows its shortcut on the right; searching flattens sections into one list. https://manual.raycast.com/action-panel . The bottom bar showing the primary action and "Actions ⌘K" **[unverified, from memory; the manual does not describe it]**. Raycast also ships on Windows (Ctrl+K) per the same manual.
- **Linear:** Cmd/Ctrl+K, contextual to the current view/selection; `?` opens the full shortcut list. https://linear.app/changelog/2019-10-07-contextual-command-menu , https://linear.app/blog/invisible-details
- **Obsidian:** Ctrl+P; recently used commands at top (since 1.8.3); once you type, shorter matches rank above recent ones; initial-letter fuzzy match ("scf" finds "Save current file"); pinned commands; hotkeys shown beside commands. https://obsidian.md/help/Plugins/Command+palette
- **VS Code Quick Pick:** labelled separators for groups, icons, a description and a one-line detail per item, optional title with global buttons. https://code.visualstudio.com/api/ux-guidelines/quick-picks
- **Zed:** Ctrl+Shift+P palette, hotkeys right-aligned **[unverified, from memory]**.
- Match highlighting (bold or accent-coloured matched characters) is common to all of these **[unverified, from memory; no doc states it]**.

**Implications for Newtpad**
- Empty state = recent commands and recent files (Raycast/Obsidian), not the full alphabetical list.
- Rows: optional 16 px icon, name in UI font, matched letters emphasised, shortcut right-aligned in a muted keycap style. Groups by labelled separator only when the query is empty.
- Replace the `>_` glyph with a plain search field placeholder ("Search commands and files").
- Consider a footer line with the Enter action name; it teaches without hint clutter.

## 7. Typography

- **iA Writer:** Mono, Duo, Quattro, all built on IBM Plex and reworked to a common look (square dots, revised a/j/f/l/t/y/Q). Duospace gives m, M, w, W 1.5 width. Reasoning: monospace says "this text is work in progress" and slows the writer to a careful pace; wider word spaces aid discernibility. Proportional Nitti made people "read measurably less text." Quattro (four widths) moves nearer to proportional and "saves space on small screens" while keeping wide word spaces and monospaced punctuation. https://ia.net/topics/in-search-of-the-perfect-writing-font , https://ia.net/topics/a-typographic-christmas , widths per https://blakewatson.com/journal/almost-monospaced-the-perfect-fonts-for-writing/
- **Typora:** 6 built-in themes https://support.typora.io/About-Themes/ ; names (Github default, Newsprint serif, Night, Pixyll, Whitey) **[unverified, from memory]**.
- **Linear:** Inter for body, Inter Display for headings (2024 redesign). https://linear.app/blog/how-we-redesigned-the-linear-ui . The ~13 px body size is from third-party extracts only, e.g. https://www.webdesignhot.com/design.md/linear/ **[unverified]**.
- **Zed:** "Zed Plex" names were retired (they broke the OFL "Plex" reserved name). UI font `.ZedSans` = IBM Plex Sans; buffer font `.ZedMono` = Lilex (better ligatures and box drawing). UI default is the system font; UI 16, buffer 15. https://zed.dev/docs/visual-customization , https://git.secluded.site/zed/commit/bd61eb08898e379ae1f093895738d805af726430
- **Windows 11 / Segoe UI Variable:** weight axis 100-700 and an automatic optical-size axis (8-36 pt) that opens counters at small sizes. Ramp: Caption 12/16, Body 14/20, Body Strong 14/20 semibold, Body Large 18/24, Subtitle 20/28 (Display semibold), Title 28/36. Minimums: 12 px regular, 14 px semibold. Sentence case for all UI text. No bold or italic in the ramp; use Semibold. https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography

**Implications for Newtpad**
- Chrome text (tabs, menus, status, palette) in **Segoe UI Variable**, Body 14 px for menus and palette, Caption 12 px for status and tab labels. Use the Text optical size for <= 14 px (DirectWrite: set the `opsz` axis to the point size).
- Monospace only inside the editor. For prose files a duospace/proportional option (iA) and the serif from the UI spec are the "writing-first" edge.
- Semibold, not bold. Sentence case for every label.

## 8. Colour

- **Linear 2024:** theme generator in LCH from three inputs, "base color, accent color, and contrast" (was 98 variables); LCH gives even perceived lightness, also drives elevation levels; reduced blue in the chrome. https://linear.app/blog/how-we-redesigned-the-linear-ui . **2026 refresh:** moved from cool blue-ish grey to a "warmer gray"; sidebar dimmed so content leads; fewer, softer separators: "Structure should be felt not seen." https://linear.app/blog/behind-the-latest-design-refresh . The lavender/indigo accent itself **[unverified, from memory]**.
- **Obsidian:** accent `--accent-h: 258; --accent-s: 88%; --accent-l: 66%`; purple `#7852ee` light, `#a882ff` dark; colours mixed in OKLCH since 1.13. https://docs.obsidian.md/Reference/CSS+variables/Foundations/Colors
- **iA Writer:** light and dark themes, "invert colors" option, selectable highlight colour. https://ia.net/writer/support/basics/settings/settings-mac (search summary). Warm paper background and blue cursor **[unverified, from memory]**.
- **Windows 11:** system accent for selection, focus and primary buttons **[unverified here; no page fetched]**.

**Implications for Newtpad**
- Generate the palette from base + accent + contrast in OKLCH (Linear/Obsidian method). This also gives elevation steps for palette and menus without hand-tuning.
- Use a slightly warm neutral, not blue-grey. Dim chrome relative to text; prefer background steps over 1 px lines.
- One accent, used for cursor, selection, focus ring and the active tab marker only. Offer "Windows accent" as the default accent so the app feels native.

## 9. Light vs dark defaults

| App | Default | Source |
|---|---|---|
| Windows 11 Notepad | Follow system | https://blogs.windows.com/windows-insider/2021/12/07/redesigned-notepad-for-windows-11-begins-rolling-out-to-windows-insiders/ |
| Obsidian | Adapt to system | https://obsidian.md/help/appearance |
| Zed | System; One Light / One Dark | https://zed.dev/docs/themes |
| Linear | Light, dark or system offered; default not stated | https://linear.app/docs/account-preferences |
| iA Writer | Light and dark offered | https://ia.net/writer/support/basics/settings/settings-mac |
| Typora | Light (Github) **[unverified]** | — |

**Implications for Newtpad**
- Default to **follow system**, not dark. Every reference app with a stated default does this. Ship a light theme that is as finished as the dark one.

## 10. Iconography

- **Obsidian uses Lucide** (confirmed): https://docs.obsidian.md/Plugins/User+interface/Icons , https://docs.obsidian.md/Reference/CSS+variables/Foundations/Icons . Obsidian sizes: xs 14, s 16, m 18, l 18; stroke 2 px at 14/16, 1.75 px at 18. It ships most, not all, of Lucide.
- **Lucide rules:** 24 x 24 canvas, 2 px stroke, round caps and joins, 1 px padding, 2 px corner radius (1 px under 8 px), at least 2 px between elements. ISC licence **[licence from memory]**. https://lucide.dev/guide/design/icon-design-guide . At 16 px that renders as a 1.33 px stroke.
- **Fluent System Icons:** Regular, Filled, Light and Color sets; MIT licence. https://github.com/microsoft/fluentui-system-icons . Use Filled for selected states; regular for actions. https://fluent2.microsoft.design/iconography . Sizes 16/20/24/28/32/48 **[unverified, from memory]**.
- **Phosphor:** six weights (Thin, Light, Regular, Bold, Fill, Duotone), MIT **[unverified: phosphoricons.com refused the connection]**.
- Windows menu icons are 16 x 16. https://learn.microsoft.com/en-us/windows/apps/design/controls/menus

**Implications for Newtpad**
- 16 px line icons at an effective 1.25-1.5 px stroke is consistent with both Lucide-at-16 and Obsidian. Fluent System Icons Regular is the most "native Windows" choice; Lucide is the Obsidian look. Both are permissive licences; draw a small handmade subset (about 20 glyphs) in one style rather than mixing.
- Fewer icons (Linear 2026 cut icon use). Icons only where meaning is standard (search, settings, close, new tab).

## 11. Spacing and radii

- **Windows 11:** 8 px radius for windows, flyouts, dialogs, menus; 4 px for in-page controls (buttons, text boxes, list backplates), tooltips and bars; 0 px where straight edges meet and on maximized/snapped windows. `ControlCornerRadius` 4, `OverlayCornerRadius` 8. https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/geometry
- **Fluent 2 spacing:** 4 px base; ramp 0, 2, 4, 6, 8, 10, 12, 16, 20, 24, 28, 32, 36, 40, 48, 52, 56 (2/6/10 exist to align icon padding). https://fluent2.microsoft.design/layout
- **Linear:** separators softened, rounded tab corners, compact tabs (2026). https://linear.app/blog/behind-the-latest-design-refresh . Concrete values (28 px controls, 6 x 8 px nav padding, 4 px grid) are third-party extracts only **[unverified]**: https://open-design.ai/plugins/design-system-linear-app/
- **Raycast:** no official spacing spec found.

**Implications for Newtpad**
- Adopt Fluent's numbers wholesale: 4 px grid, 4 px control radius, 8 px overlay radius (palette, menus, find bar if floating), 0 px for docked bars.
- Row heights: 32 px title/tab bar, about 28-32 px palette and menu rows, 24 px status bar **[last two are judgement, not sourced]**.

## 12. Windows 11 conventions users expect (summary)

- 32 px title bar, tabs in it, right-anchored caption buttons with snap layouts on maximize hover (sections 1 and 11).
- Context menus: 8 px radius, 16 px icons only for well-known commands, separators between groups, shortcuts right-aligned (menu doc above; accelerator alignment **[from memory]**).
- Segoe UI Variable, Body 14/20, Caption 12/16, sentence case, semibold not bold (section 7).
- Light/dark follows system; accent colour from the system (section 9).
- Mica is the default title-bar material, but Microsoft also says title bars should "blend with the rest of the window if possible" — a flat fill is within guidance. https://learn.microsoft.com/en-us/windows/apps/design/basics/titlebar-design

## 13. What users dislike: Notepad++ and the new Notepad

**Notepad++ (the "coder-y" look to avoid)**
- "looks like a legacy app stuck in the Windows 95 era"; tab style "so old fashioned"; asks for whole-app dark mode and flat icons; comparisons to VS Code/Atom as cleaner. Counter-view: function over form, muscle memory, ribbons waste vertical space. https://community.notepad-plus-plus.org/topic/250/it-s-time-for-ui-update/43
- Toolbar complaints: added spacing between toolbar buttons, flat black/white icons, large-icon sets users "loathe". https://community.notepad-plus-plus.org/topic/25975/toolbar-spacing-has-changed-in-latest-version/3 , https://community.notepad-plus-plus.org/post/94402 . The project added custom toolbar icon sets in 8.4.2. https://notepad-plus-plus.org/news/v842-released
- "Too many distracting menu options" that cannot be switched off, and the most complex of the lightweight editors. https://elevenforum.com/t/opinion-notepad-with-tabs-is-terrible.29706/page-6 (search summary; **[page failed: 403]**), https://www.ghacks.net/2011/06/22/trimming-the-fat-in-notepad/
- No Reddit or Hacker News threads surfaced in four searches; claims about those forums are **[not found]**.

**Windows 11 Notepad (users who want plain Notepad)**
- AI rewrite added (announced 2024-11-06; Copilot in Notepad 2025), criticised as out of place in a "quick and dirty" tool. https://www.theregister.com/2025/05/23/microsoft_ai_notepad , https://en.wikipedia.org/wiki/Windows_Notepad
- Markdown formatting (2025) and tables drew "what happened to the app we loved?" coverage. https://www.windowscentral.com/software-apps/microsoft-adds-tables-and-more-ai-to-notepad-what-happened-to-the-app-we-loved , https://it.slashdot.org/story/25/11/24/1512259/the-slow-transformation-of-notepad-into-something-else-entirely-continues
- April 2026: Copilot button renamed to a pen "Writing tools"; "AI features" setting renamed "Advanced features"; critics call it cosmetic. https://www.techpowerup.com/348135/microsoft-starts-removing-copilot-from-notepad-snipping-tool-and-more-in-windows-11 , https://www.windowscentral.com/microsoft/windows-11/microsoft-finally-begins-removing-copilot-from-notepad-on-windows-11-but-the-ai-still-persists
- Demand signal: an ex-Microsoft engineer's 2.5 KB "no bloat" Notepad got wide coverage. https://cybernews.com/news/microsoft-notepad-reimagined-tinyretropad/ , https://techradar.com/computing/windows/pure-old-school-windows-ex-microsoft-engineer-shrinks-down-notepad-to-2-5-kilobytes-with-no-bloat-no-telemetry-no-nonsense
- Neowin editorial "Notepad is losing its focus" **[page failed: 403]**: https://www.neowin.net/editorials/notepad-is-losing-its-focus/

**Implications for Newtpad**
- "Coder-y" in users' words = toolbar icon rows, many top-level menus, old tab shapes, partial dark mode, options you cannot hide. Avoid all five.
- "Bloat" in users' words = features that change what Notepad *is* (AI, rich formatting, sign-in), not visual polish. A modern look is welcome; extra modes are not.
- Positioning: look like Windows 11 Notepad's best version, behave like old Notepad, be faster than both.

---

## Sources (cited above)

1. https://learn.microsoft.com/en-us/windows/apps/design/basics/titlebar-design
2. https://learn.microsoft.com/en-us/windows/apps/desktop/modernize/ui/apply-snap-layout-menu
3. https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/geometry
4. https://learn.microsoft.com/en-us/windows/apps/design/signature-experiences/typography
5. https://learn.microsoft.com/en-us/windows/apps/design/controls/menus
6. https://fluent2.microsoft.design/layout
7. https://fluent2.microsoft.design/iconography
8. https://github.com/microsoft/fluentui-system-icons
9. https://windhawk.net/mods/caption-buttons-customizer
10. https://chromium.googlesource.com/chromium/src.git/+/fafff21/ui/views/window/caption_button_layout_constants.cc
11. https://blogs.windows.com/windows-insider/2021/12/07/redesigned-notepad-for-windows-11-begins-rolling-out-to-windows-insiders/
12. https://blogs.windows.com/windows-insider/2023/01/19/tabs-in-notepad-begins-rolling-out-to-windows-insiders/
13. https://www.howtogeek.com/866590/notepad-is-getting-tabs-on-windows-11/
14. https://www.ghacks.net/2023/12/08/windows-11s-notepad-is-getting-a-character-count-on-the-status-bar/
15. https://en.wikipedia.org/wiki/Windows_Notepad
16. https://www.theregister.com/2021/12/08/notepad_windows_11_update/
17. https://www.thurrott.com/books/windows-11-field-guide/productivity-apps/334641/notepad-25h2
18. https://www.windowscentral.com/software-apps/windows-11/10-features-you-probably-didnt-know-about-notepad-for-windows-11
19. https://obsidian.md/help/appearance
20. https://obsidian.md/blog/1-0-theme-migration-guide
21. https://obsidian.md/help/User+interface/Ribbon
22. https://obsidian.md/help/status-bar
23. https://obsidian.md/help/find-and-replace
24. https://obsidian.md/help/settings
25. https://obsidian.md/help/Plugins/Command+palette
26. https://forum.obsidian.md/t/improve-single-file-find-search-by-adding-selection-casing-whole-word-regexp/29660
27. https://docs.obsidian.md/Plugins/User+interface/Icons
28. https://docs.obsidian.md/Reference/CSS+variables/Foundations/Icons
29. https://docs.obsidian.md/Reference/CSS+variables/Foundations/Colors
30. https://support.typora.io/Word-Count/
31. https://support.typora.io/About-Themes/
32. https://support.typora.io/Search
33. https://support.typora.io/What's-New-1.3
34. https://support.typora.io/Images
35. https://ia.net/topics/in-search-of-the-perfect-writing-font
36. https://ia.net/topics/a-typographic-christmas
37. https://ia.net/writer/support/basics/settings/settings-mac
38. https://blakewatson.com/journal/almost-monospaced-the-perfect-fonts-for-writing/
39. https://zed.dev/docs/visual-customization
40. https://zed.dev/docs/themes
41. https://zed.dev/blog/settings-ui
42. https://git.secluded.site/zed/commit/bd61eb08898e379ae1f093895738d805af726430
43. https://deepwiki.com/zed-industries/zed/4.4-search-system
44. https://linear.app/blog/how-we-redesigned-the-linear-ui
45. https://linear.app/blog/behind-the-latest-design-refresh
46. https://linear.app/blog/invisible-details
47. https://linear.app/changelog/2019-10-07-contextual-command-menu
48. https://linear.app/docs/account-preferences
49. https://www.webdesignhot.com/design.md/linear/
50. https://open-design.ai/plugins/design-system-linear-app/
51. https://manual.raycast.com/search-bar
52. https://manual.raycast.com/action-panel
53. https://code.visualstudio.com/api/ux-guidelines/quick-picks
54. https://lucide.dev/guide/design/icon-design-guide
55. https://community.notepad-plus-plus.org/topic/250/it-s-time-for-ui-update/43
56. https://community.notepad-plus-plus.org/topic/25975/toolbar-spacing-has-changed-in-latest-version/3
57. https://community.notepad-plus-plus.org/post/94402
58. https://notepad-plus-plus.org/news/v842-released
59. https://elevenforum.com/t/opinion-notepad-with-tabs-is-terrible.29706/page-6
60. https://www.ghacks.net/2011/06/22/trimming-the-fat-in-notepad/
61. https://www.theregister.com/2025/05/23/microsoft_ai_notepad
62. https://www.windowscentral.com/software-apps/microsoft-adds-tables-and-more-ai-to-notepad-what-happened-to-the-app-we-loved
63. https://it.slashdot.org/story/25/11/24/1512259/the-slow-transformation-of-notepad-into-something-else-entirely-continues
64. https://www.techpowerup.com/348135/microsoft-starts-removing-copilot-from-notepad-snipping-tool-and-more-in-windows-11
65. https://www.windowscentral.com/microsoft/windows-11/microsoft-finally-begins-removing-copilot-from-notepad-on-windows-11-but-the-ai-still-persists
66. https://cybernews.com/news/microsoft-notepad-reimagined-tinyretropad/
67. https://techradar.com/computing/windows/pure-old-school-windows-ex-microsoft-engineer-shrinks-down-notepad-to-2-5-kilobytes-with-no-bloat-no-telemetry-no-nonsense
68. https://www.neowin.net/editorials/notepad-is-losing-its-focus/ (failed to load, 403)

Pages that failed: zed.dev/blog/zed-plex (404), phosphoricons.com (connection refused), neowin editorial (403), elevenforum thread (403), ghacks 2025 Notepad formatting article (403), PC Gamer Copilot article (body not served), obsidian.md Customization/Appearance (404, replaced by /help/appearance).
