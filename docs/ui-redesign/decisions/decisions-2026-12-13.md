# Newtpad: open decisions and hand checks, 2026-12-13

For: Wyatt. State: `main` at v0.134.0. The installed exe on your machine was replaced on 2026-12-13 at 10:12. Settings > About shows its version: it must be v0.134.0 for the new checks H19 to H26.

This report replaces the report of 2026-12-12. You did not answer that report, so all of its items are here again, with the same numbers. New in this report: [Part 5](#part-5-html-reader-new-in-v01340) (the HTML reader), [Part 6](#part-6-security) (security), the checks H19 to H26, and v0.133.0 and v0.134.0 in [Part 7](#part-7-what-shipped-v01270-to-v01340).

**Time:** about 2.5 hours in total. Part 1 takes about 30 minutes. Part 2 takes about 15 minutes. Part 3 takes about 70 minutes at the computer. Part 4 takes about 15 minutes. Part 5 takes about 20 minutes. Part 6 takes about 5 minutes. You can do the parts on different days.

**How to answer:** go to the [Answer sheet](#answer-sheet) at the end. Copy it, fill in each blank, and send it back. A blank line means "I do not answer now". Then the item stays as it is now.

**Pictures:** click a picture to see it at full size. In the HTML file, "Fit to page" under the picture makes it fit again.

## Contents

| Part | What | Count |
|---|---|---|
| 1 | [Look-and-feel decisions](#part-1-look-and-feel-decisions) | 21 decisions (D01 to D21) |
| 2 | [Wording reviews](#part-2-wording-reviews) | 3 tables (W01 to W03) |
| 3 | [Hand checks](#part-3-hand-checks) | 26 checks (H01 to H26; H19 to H26 are new) |
| 4 | [Product and commerce](#part-4-product-and-commerce) | 12 questions (P01 to P12) |
| 5 | [HTML reader (new in v0.134.0)](#part-5-html-reader-new-in-v01340) | 12 decisions (R01 to R12) |
| 6 | [Security](#part-6-security) | 2 decisions (S01 to S02) |
| 7 | [What shipped (v0.127.0 to v0.134.0)](#part-7-what-shipped-v01270-to-v01340) | 8 versions |
| - | [Answer sheet](#answer-sheet) | one line for each item: 76 lines |

Each decision has this order: the question, the options, the picture, the recommendation with one reason, and what stays if you do not answer. In every picture, the option marked "as now" or "as built" is the one you use today, unless the item says other.

---

## Part 1: Look-and-feel decisions

### D01. The app icon

**Question:** Which icon goes in the taskbar, the Start menu and Explorer?

- **A (as built in v0.130.0):** the specification's icon (§16a). A page with a border, two lines and the clay caret. It is the same drawing as the mark in the title row.
- **B:** the icon until v0.129.0. A full square with the caret beside the lines. It does not match the mark in the window.

[![D01: the app icon, A and B on a light and a dark taskbar](../progress/batch-9/q-owed-icon.png)](../progress/batch-9/q-owed-icon.png)

**Recommendation:** none. The icon is the identity of the product, so this choice is yours.

**If you do not answer:** A stays (the new icon).

### D02. The corners of the app mark and the icon

**Question:** What corner radius do the mark in the title row and the icon use?

- **A (as built since Hearth batch 2):** radius 3 units.
- **B (the specification's number):** radius 2 units.

[![D02: corner radius 3 against 2, in the title row and at 16 to 256 px](../progress/batch-9/q-owed-mark.png)](../progress/batch-9/q-owed-mark.png)

**Recommendation:** A. At 16 px, radius 2 looks almost square (HANDOFF §6eh says the same).

**If you do not answer:** A stays (radius 3).

### D03. Prose width

**Question:** With word wrap on, do Markdown and plain text wrap at 76 columns, centred, or at the window width?

- **A (the specification, §8):** at most 76 columns, centred in the pane. Logs, code and data keep the full width. Not built. The picture of A is a drawing.
- **B (as now):** the text wraps at the width of the window. This is your own request of 2026-08-05 (HANDOFF §6cw: "it should be reflective of the width"). The old 100-column cap was removed for it.

[![D03: 76 columns centred against the window width](../progress/batch-9/q-batch9c-measure.png)](../progress/batch-9/q-batch9c-measure.png)

**Recommendation:** B. It is what you asked for after live use. A 76-column width can come later as a setting, if you want one.

**If you do not answer:** B stays (window width).

### D04. The top of the preview in Split

**Question:** In Split, the editor's first line is now 20 px below the title row. Does the preview stay at 16 px, or move to 20 px to match?

- **A (as built):** the preview stays at 16 px. Its first line is 4 px higher than the editor's first line.
- **B:** the preview moves down to 20 px, the same as the editor.

[![D04: preview top 16 px against 20 px in Split](../progress/batch-9/q-batch9c-preview-top.png)](../progress/batch-9/q-batch9c-preview-top.png)

**Recommendation:** A. 16 px is the Obsidian value, and the preview is measured against Obsidian pixel for pixel.

**If you do not answer:** A stays (16 px).

### D05. Tab order in the find card

**Question:** What order does Tab use in the find card?

- **A (as built):** the fields first. Tab goes from Find to Replace, as it always did. Then it goes to the buttons and the chips. Tab from the query into the filter list is kept.
- **B (the specification, §18.2):** strictly left to right, in visual order.

[![D05: the Tab order, fields first against left to right](../progress/batch-9/q-batch9c-find-tab.png)](../progress/batch-9/q-batch9c-find-tab.png)

**Recommendation:** A. Tab from Find to Replace is what your hands already know.

**If you do not answer:** A stays (fields first).

### D06. The Lift (the flat shadow under menus and cards)

**Question:** How strong is the Lift?

- **A (as now):** light `#3C2C1C12`. It is almost not visible in both themes.
- **B (stronger):** light `#3C2C1C2E`, dark `#0000008C`.

You can answer for each theme, for example "B light, A dark".

[![D06: the Lift under a menu, A against B, light and dark](../progress/batch-9/q-batch9b-lift.png)](../progress/batch-9/q-batch9b-lift.png)

**Recommendation:** B in the light theme. HANDOFF §6ei records that the Lift is almost not visible today.

**If you do not answer:** A stays in both themes.

### D07. The dark Scrim (the dim behind Settings and questions)

**Question:** In dark themes, how dark is the dim behind the Settings sheet and the question dialog?

- **A (as now):** `#00000080` (50 % black).
- **B:** `#000000B3` (70 % black).

[![D07: the dark Scrim, A against B](../progress/batch-9/q-batch9b-scrim.png)](../progress/batch-9/q-batch9b-scrim.png)

**Recommendation:** B. HANDOFF §6em records that A separates the sheet from a dark editor very little.

**If you do not answer:** A stays.

### D08. The light Scrim

**Question:** In light themes, how dark is the dim behind the Settings sheet and the question dialog?

- **A (as now):** `#3B2A1A33`.
- **B:** `#30241845`.
- **C (the specification):** `#261E1657`.

The second picture (batch 8) uses these letters. The first picture (batch 4) is older and uses its own letters: in it, "A" is the specification's value.

[![D08: the light Scrim, batch 4 picture](../progress/batch-4/q-batch4-scrim.png)](../progress/batch-4/q-batch4-scrim.png)

[![D08: the light Scrim under the Settings sheet, A, B and C](../progress/batch-8/q-batch8-scrim.png)](../progress/batch-8/q-batch8-scrim.png)

**Recommendation:** B. A almost does not separate the sheet from the editor. C looks heavy behind a sheet that covers most of the window.

**If you do not answer:** A stays.

### D09. Which tabs show the footer's view switches

**Question:** Which tabs show the "Text | Table" and "Write | Split | Read" switches in the footer?

- **A (as now):** every tab that can use them. An untitled Plain Text tab shows both switches.
- **B:** only Markdown tabs show Write | Split | Read, and only CSV and TSV tabs show Text | Table.

The specification (§13.1) names Markdown tabs and CSV/TSV tabs. It does not say that other tabs must not show them.

[![D09: the view switches, A against B](../progress/batch-9/q-batch9-switches.png)](../progress/batch-9/q-batch9-switches.png)

**Recommendation:** B. On a plain tab the switches are of little use, and on an untitled tab Text | Table drops out of the footer below about 480 px.

**If you do not answer:** A stays.

### D10. The order of the Font screen

**Question:** In the Font screen (inside Settings), is the preview at the top or at the bottom?

- **A (as built; the specification's order, §11.7):** the preview first, then the family list, then Style and Size. At 1280 x 800, you scroll to see Style and Size.
- **B:** the preview last. At 1280 x 800, you scroll to see the preview.

[![D10: the Font screen at 1280 x 800, preview first against last](../progress/batch-9/q-owed-font-screen.png)](../progress/batch-9/q-owed-font-screen.png)

**Recommendation:** A. You see the effect of a font before you change Style or Size.

**If you do not answer:** A stays.

### D11. Many tabs

**Question:** With many tabs, do you want more tabs with cut names, or fewer tabs with whole names?

- **A (as built; the specification's rule, §4.4 and §5):** tabs shrink to 96 px before any tab goes into "+N". At 1280 px with 13 tabs: 8 tabs show, with cut names, and 5 are behind "+5".
- **B:** a 140 px minimum. At 1280 px with 13 tabs: 5 tabs show, with whole names, and 8 are behind "+8".

[![D11: 13 tabs at 96 px against 140 px](../progress/batch-9/q-owed-tabs.png)](../progress/batch-9/q-owed-tabs.png)

**Recommendation:** A. You can see and click more tabs, and the full path is in the tooltip.

**If you do not answer:** A stays (96 px).

### D12. The scrollbar when the whole file fits

**Question:** When the whole file fits in the window, does the scrollbar show?

- **A (as built; the specification, §8, "always visible"):** a thumb of full height shows.
- **B:** no scrollbar shows.

[![D12: the scrollbar when the file fits, A against B](../progress/batch-9/q-owed-scrollbar-fits.png)](../progress/batch-9/q-owed-scrollbar-fits.png)

**Recommendation:** B. A full-height thumb tells you nothing and adds a line on a short file.

**If you do not answer:** A stays (the bar shows).

### D13. Line command chords

**Question:** Do the three line commands from v0.116.0 keep their Ctrl+Alt chords, or move to the Ctrl+Shift chords that Sublime and VS Code use?

They got Ctrl+Alt because a key binding had no Shift bit. Since v0.128.0 it has one, with tests. No default chord uses it yet.

| Command | Now (A) | Option B | What the B chord does today |
|---|---|---|---|
| Duplicate Line | Ctrl+Alt+D | Ctrl+Shift+D | the same as Ctrl+D (Select Next) |
| Delete Line | Ctrl+Alt+K | Ctrl+Shift+K | nothing |
| Reopen Closed Tab | Ctrl+Alt+T | Ctrl+Shift+T | the same as Ctrl+T (Table view) |

(Today a chord without Shift also answers with Shift held. That is why Ctrl+Shift+D and Ctrl+Shift+T do what Ctrl+D and Ctrl+T do.)

- **A:** keep Ctrl+Alt+D, Ctrl+Alt+K, Ctrl+Alt+T.
- **B:** move them to Ctrl+Shift+D, Ctrl+Shift+K, Ctrl+Shift+T.

**Recommendation:** B. These are the chords users know from Sublime, VS Code and every browser (Ctrl+Shift+T), and the Shift bit is already built and tested.

**If you do not answer:** A stays (Ctrl+Alt).

### D14. May keys.txt name Shift?

**Question:** Can a line in `keys.txt` name Shift (for example `ctrl+shift+k = Delete_Line`)?

- **A (as now):** no. keys.txt refuses a chord that names Shift.
- **B:** yes.

**Recommendation:** B. If D13 is B, a user who wants to move those chords again needs Shift in keys.txt.

**If you do not answer:** A stays (keys.txt refuses Shift).

### D15. The other chords that use Ctrl+Alt only because Shift was missing

**Question:** The source code says that three more chords are substitutes, for the same reason as D13. Do they move too?

| Command | Now | The usual chord (from the code comments) |
|---|---|---|
| Save As | Ctrl+Alt+S | Ctrl+Shift+S |
| Format Document | Ctrl+Alt+F | Shift+Alt+F (VS Code) |
| Field wrap | Ctrl+Alt+Z | Alt+Shift+Z |

- **A:** keep them.
- **B:** move all three.
- **Or:** name the ones to move.

This item is not in HANDOFF as a question. It comes from the comments in `src/program/commands.odin`.

**Recommendation:** none. It depends on your answer to D13.

**If you do not answer:** A stays.

### D16. Tooltip words that are not in the specification

**Question:** Do you accept the tooltip words below? Write a new text in the last column of any row you want to change.

The board shows each tooltip in light and dark:

[![D16: board 9b, the tooltips](../progress/batch-9/board-batch-9b.png)](../progress/batch-9/board-batch-9b.png)

Every tooltip the product shows today (from `src/program/tooltip.odin`). The chord in brackets comes from the keymap, so it follows keys.txt.

| # | Where | Text now | From the spec? | Change to |
|---|---|---|---|---|
| T1 | A tab (after 500 ms) | the full path of the file (nothing on an untitled tab) | yes, §4.4 | |
| T2 | × on a tab with unsaved changes | Not saved. Close tab | yes, §4.4 | |
| T3 | × on a saved tab | Close tab (Ctrl+W) | **no** | |
| T4 | Search button | Search commands and tabs (Ctrl+P) | yes, §4.2 | |
| T5 | ☰ button (narrow window) | Menu (Alt) | yes, §5 | |
| T6 | + button | New tab (Ctrl+N) | **no** | |
| T7 | +N button | 1 more tab / N more tabs | **no** | |
| T8 | Find card count, when its box cuts it | the full count text | yes, §12.1 | |
| T9 | Find Previous / Next, dimmed, with a query | No results | spec asks for a reason (§18.3); the words are ours | |
| T10 | Find Previous / Next, dimmed, no query | Type the text to find | spec asks for a reason (§18.3); the words are ours | |
| T11 | Footer: position | Go to line (Ctrl+G) | **no** | |
| T12 | Footer: file type | Change the file type | **no** | |
| T13 | Footer: encoding | Change the encoding | **no** | |
| T14 | Footer: line endings | Change the line endings | **no** | |
| T15 | Footer: tab size | Change the tab size | **no** | |
| T16 | Footer: zoom | Back to 100 % (Ctrl+0) | **no** | |
| T17 | Footer: Markdown switch | Markdown view (Ctrl+M) | **no** | |
| T18 | Footer: table switch | Table view (Ctrl+T) | **no** | |
| T19 | Footer: filter | Go to the list of lines | **no** | |
| T20 | Footer: following (tail) | Stop following the file | **no** | |
| T21 | Footer: field wrap | One field per row (Ctrl+Alt+Z) | **no** | |

The footer cells Saved, Selection and Info have no tooltip.

**Recommendation:** accept all, then change single rows as you like. Each one says what a click does, in a few words.

**If you do not answer:** all words stay as now.

### D17. The default view for Markdown and CSV files

**Question:** In which view do Markdown files and CSV/TSV files open?

- **A (as now):** Markdown opens in Write. CSV and TSV open in Text.
- **B (the specification, §11.3, shows these in bold):** Markdown opens in Split. CSV and TSV open in Table.

Batch 8 kept A and left this for you (HANDOFF §6em, `batch-8/settings.md`). It is in Settings > General for each user.

**Recommendation:** A. A change of default changes behaviour for every user, and "Remember last view" already keeps the view a user picks.

**If you do not answer:** A stays.

### D18. The default text font

**Question:** What is the default font for the text you edit?

- **A (as now):** Consolas.
- **B (the specification, §11.3):** Cascadia Mono.

This item is not in HANDOFF as a question. It is a difference between `batch-8/settings.md` and the specification, found while this report was written.

**Recommendation:** A. Consolas is on every Windows version, so the default never falls back.

**If you do not answer:** A stays.

### D19. Link titles as tooltips in the preview

**Question:** Do you want a link's title (`[text](url "title")`) to show as a tooltip in Read and Split?

- **A:** yes. This changes how the preview reads a link (HANDOFF §6eq, §6er: "it waits for the owner"). The specification (§9.2, row 8) lists a "title tooltip".
- **B:** not now.

**Recommendation:** B. Few Markdown files use link titles, and the change touches the preview parser that the Obsidian parity tests guard.

**If you do not answer:** B (nothing is built).

### D20. A font that the scan finds after Settings opens

**Question:** The font list in Settings is built once, when the sheet opens. A font family that the background scan finds after that shows only at the next open. Your decision of 2026-08-04 was "it joins when the worker lands". Do you accept the change?

- **A (as built in v0.127.0):** the list does not change while the sheet is open.
- **B:** a found family joins the open list.

The list that changed while the sheet was open is the cause of the bug where a row set a different font (HANDOFF §6eo, A1).

**Recommendation:** A. It removes the cause of the wrong-font bug, and the cost is one close and open of Settings.

**If you do not answer:** A stays.

### D21. Anything else in the boards

**Question:** Do you see anything you want changed in the progress boards? This is free text.

Boards to look at, if you have time: `batch-9/board-batch-9a.png` (focus), `board-batch-9c.png` (high contrast), `board-batch-9d.png` (scrollbars, divider, column control, padding, log rows), `board-batch-9e.png` (menus, Font screen, icon). They are in `docs/ui-redesign/progress/batch-9/` and are not in this report, because of their size.

**If you do not answer:** nothing changes.

---

## Part 2: Wording reviews

These are tables to read. Corrections are welcome. Write the row number and the new text.

### W01. The question dialogs (`batch-7/wording.md`)

**What it is:** every question that was a Windows message box at v0.123.0, and the in-app question that replaced it. It also lists the errors that became notices. **7 question rows and 8 error rows.** File: [batch-7/wording.md](../progress/batch-7/wording.md).

The rows most worth a look (data loss, changed defaults):

| # | Where | New title / body | Buttons | Enter | Esc |
|---|---|---|---|---|---|
| 1 | Close a file tab with unsaved changes | **Save changes to {name}?** / If you close it without saving, your changes are lost. | Save · Close without saving · Cancel | Save | Cancel |
| 1u | Close an untitled tab with text | **Save this text?** / This tab has text that is not saved in a file. If you close it without saving, the text is gone. | Save… · Close without saving · Cancel | Save… | Cancel |
| 2 | Reload from Disk with unsaved changes | **Reload {name} from disk?** / Newtpad reads the file again. The changes you have not saved in this tab are lost. | Reload · Cancel | **Cancel** | Cancel |
| 3 | Reopen with an encoding, unsaved changes | **Reopen {name} as {enc}?** / Newtpad reads the file again from disk. The changes you have not saved in this tab are lost. | Reopen · Cancel | Cancel | Cancel |
| 4 | Save Windows-1252 text that has no Windows-1252 form | **Some text cannot be saved as {enc}** / {n} characters in {name} have no {enc} form and will be saved as "?". | Save as UTF-8 · Save as {enc} · Cancel | Save as UTF-8 | Cancel |
| 5 | Save over a file that changed before Newtpad kept a copy | **{name} changed on disk** / Newtpad could not keep a copy of the file before it changed, so parts of this tab may be missing. Save to a new file, or save over the changed one? | Save as… · Save over it · Cancel | **Save as…** (was: save over) | Cancel (new) |
| 6 | Replace all with Find in All Tabs | **Replace {N} matches in {K} tabs?** / Each tab gets one undo step for its changes. | Replace all · Cancel | Replace all | Cancel |
| e1 | A save failed (notice) | Could not save {name}. {reason} | Save as… · Try again | | |
| e2 | Replace all stopped early (notice) | Replaced N occurrences. There may be more: the search had not finished, or found more matches than it tracks at once. | Replace all again | | |
| e3 | A newer release (notice, not a question) | Newtpad {tag} is available. You are running {ver}. | Open releases page · Not now | | |

A button that loses data answers only to Alt+letter: Cl**o**se without saving (Alt+O), **R**eload / **R**eopen (Alt+R), Save as Win**d**ows-1252 (Alt+D), Save **o**ver it (Alt+O).

<!-- FULL:batch-7/wording.md -->

### W02. The notices (`batch-9/notices.md`)

**What it is:** the 103 notice strings that were `[BRACKET CAPS]`, with the old and the new text. **103 rows.** File: [batch-9/notices.md](../progress/batch-9/notices.md).

The rows most worth a look (refusals, data, awkward words):

| # | New text | Shown by |
|---|---|---|
| 10 | The column edit was not done. A row could not be read, or the selection has more than %d rows. | Typing or deleting in a column selection |
| 22 | %s was not done. The text is over the limit of %d MB or %d lines. | Sort, dedupe |
| 24 | %s was not done. The file changed on disk while it was read. | Sort, dedupe, line commands, reflow |
| 35 | The filter view is read-only. Press Enter to edit the line. | A writing key in the filter view |
| 36 | Nearby lines are on. They show in the filter view. | Alt+X with no filter |
| 47 | This view is read-only. Go back to the text to edit. | An editing key in Table or Read |
| 60 | %d folder%s not opened: Newtpad opens files, not folders. Also, %d file%s could not be read. | Drop or open |
| 83 | %s. It was not applied, and its last good version stays in use. | Saving a .lang file |
| 89 | The task was not changed. The preview was out of date, so try again. | Toggle Task |
| 96 | Undone. The sort and the filter were removed: %s. | Undo in the table view |

<!-- FULL:batch-9/notices.md -->

### W03. The Settings labels (`batch-8/settings.md`)

**What it is:** every setting, its label, its control, its default and its key in `settings.txt`. **30 rows, 4 file-only keys.** File: [batch-8/settings.md](../progress/batch-8/settings.md).

The rows most worth a look (labels that changed, defaults):

| Section | Label | Control | Default | Before (v0.124.0) |
|---|---|---|---|---|
| General | Remember last view | switch | on | "Remember last view used" |
| General | Markdown files open in | Write / Split / Read | Write | "Markdown default view" (see D17) |
| General | CSV and TSV files open in | Text / Table | Text | "Table default view" (see D17) |
| Appearance | Text font | select + "Font options…" | Consolas | Font tab, "Family" (see D18) |
| Appearance | Reading font | Sans / Serif | Sans | "Preview font" |
| Editor | Word wrap for new tabs | switch | off | "Word wrap new documents" |
| Editor | Reflow column | stepper 20-200, steps of 4 | 80 | "Reflow column" |
| Editor | Links | On Ctrl / Always underlined / Always tinted | On Ctrl | "Show links" |
| Advanced | Colour rules | button "Edit…" | - | View menu / palette only |
| About | Updates | "Check for updates" | - | Help menu / palette |

<!-- FULL:batch-8/settings.md -->

---

## Part 3: Hand checks

This environment cannot put real mouse and keyboard input into the real app. Only you can do these checks. Do them on the installed Newtpad (Settings > About shows the version: v0.131.0 or later for H01 to H18, v0.134.0 for H19 to H26).

For each check, write **P** (pass) or **F** (fail) on the answer sheet. For an F, add one line: what you saw.

### H01. Drag the window by a gap between tabs

1. Open three or more tabs.
2. Put the pointer in the gap between two tabs (not on a tab).
3. Press and drag.

**Correct:** the window moves. No tab moves.

Result: __

### H02. Double-click the title row to maximize

1. With the window not maximized, double-click an empty part of the title row (right of the last tab, or a gap between tabs).
2. Double-click it again.

**Correct:** the first double-click maximizes the window. The second restores it. No tab opens or closes.

Result: __

### H03. The snap flyout on the maximize button

1. Put the pointer on the maximize button and keep it there for about 1 second.

**Correct:** the Windows snap layouts flyout opens under the button.

Result: __

### H04. The system menu on a right-click

1. Right-click an empty part of the title row.

**Correct:** the Windows system menu opens (Restore, Move, Size, Minimize, Maximize, Close).

Result: __

### H05. A monitor with another DPI

Do this only if you have two monitors with different scale settings.

1. Drag the window to the other monitor.
2. Click a tab, File, the search button and the minimize button.
3. Snap the window to one half of the screen (Win+Left). Click a tab again.

**Correct:** the window draws at the new size. Each click hits the control under the pointer. Nothing is cut or blurred.

Result: __

### H06. Tear off a tab

1. Open two or more tabs.
2. Drag one tab down, out of the title row, into the text area, and release.

**Correct:** the tab opens in a new Newtpad window with its text. The first window keeps the other tabs. A small move (less than 4 px) does not tear the tab off.

Result: __

### H07. F6 focus walk

1. Click in the text. Press F6 several times.
2. Then press Shift+F6 several times.
3. Press F6 until the title row has the ring. Press Tab, then Enter on a menu title.
4. Press Esc. Press Space on a tab.
5. Click in the text with the mouse.

**Correct:** F6 goes title row, text, find card (if open), filter band (if shown), footer, and round again. Shift+F6 goes back. A 2 px ring shows on the focused control. Enter opens the menu. After Esc, the ring is back on the title. Space activates the tab. A mouse click removes the ring.

Result: __

### H08. Tooltips

1. Rest the pointer for half a second on: a tab with a file, the × of a saved tab, the × of a tab with changes, the + button, the search button, a footer cell.
2. With a tooltip shown, press a key.

**Correct:** each tooltip shows after about 500 ms, below the control (above it in the footer), with the words in D16. It fades in quickly. A key hides it. No tooltip takes the keyboard. No tooltip shows while a menu is open.

Result: __

### H09. Footer buttons in Text, Table, Read and Split

1. Open a CSV file. Click each footer cell (position, type, encoding, line endings, tab size, zoom, the switches) in Text view, then click Table and do it again.
2. Open a Markdown file. Do the same in Write, Split and Read.
3. In an empty untitled tab, click Read, then click each footer cell.

**Correct:** each cell does its action in every view. A flyout opens from its own cell. Write in Table view leaves the grid. (This was broken before v0.126.0.)

Result: __

### H10. The Settings font list sets the font the row shows

1. Press Ctrl+, to open Settings. Go to Appearance.
2. Open the Text font list. Click a font far down the list.
3. Close and open Settings. Open "Font options…". Click three different fonts in the family list.

**Correct:** each time, the editor uses the font whose name you clicked, and the list shows that name as selected. (Before v0.127.0, the row "MingLiU_MSCS-ExtB" set "MS Gothic".)

Result: __

### H11. Copy from a code block in the Markdown preview

1. Open a Markdown file with a fenced code block. Go to Read.
2. Drag to select some lines inside the code block. Press Ctrl+C. Paste in another tab.
3. Do the same in Split. Also try right-click > Copy.

**Correct:** the selection is visible on the code block (in light and dark). The paste has the code text.

Result: __

### H12. Close and open Newtpad five times (the exit fix)

1. Close Newtpad with the × button.
2. Wait 2 seconds. Open Newtpad again.
3. Do this five times. Once, open it by a double-click on a file in Explorer.

**Correct:** Newtpad opens every time, with your tabs restored.

**If it does not open:** do NOT end the process in Task Manager. Report it at once. A full dump of the hung process (`procdump -ma <pid>`) must be taken before it is ended, because the cause of the old hang is still not known (HANDOFF §6es).

Result: __

### H13. Open a file while Newtpad is minimized

1. Minimize Newtpad.
2. Double-click a text file in Explorer.

**Correct:** the Newtpad window restores, comes to the front and shows the file in a new tab. No second window opens. (This part of the exit fix has no automatic test.)

Result: __

### H14. High contrast mode

Do this only if you use high contrast.

1. Turn on a Windows contrast theme (Settings > Accessibility > Contrast themes).
2. In Newtpad: select text, hover a tab, hover the caption buttons, open a menu, open Settings, close a tab with changes (the question).

**Correct:** every hovered or selected item shows its text in the theme's highlight text colour, readable on the highlight. The close button uses the highlight colour, not red. Floating surfaces have a 2 px border. (The tests use only Windows' "Night sky" colours.)

Result: __

### H15. The new scrollbars

1. Open a long file. Hover the scrollbar, then drag the thumb.
2. Click in the scrollbar lane above and below the thumb.
3. Open a wide CSV file in Table view. Drag the horizontal bar.
4. Open a menu in a short window so that it scrolls. Drag its bar.

**Correct:** the thumb is 8 px wide with round ends and no track. It changes colour on hover, and again while you drag. Each drag follows the pointer. A click in the lane moves the view.

Result: __

### H16. The Split divider

1. Open a Markdown file in Split.
2. Drag the divider left and right.
3. Double-click the divider.

**Correct:** the pointer is a left-right arrow on the divider. The line gets thicker on hover and during the drag. Each side stays at least 320 px. The double-click puts the divider in the middle.

Result: __

### H17. Typing with an IME while a question opens

Do this only if you use an input method (for example Japanese or Chinese input).

1. Make an edit in a tab. Start to compose text with the IME.
2. Press Ctrl+W while you compose.

**Correct:** the question shows. Your composition does not answer it. Nothing is lost. (HANDOFF §6el: not tried on a real IME.)

Result: __

### H18. Anything else from daily use

**Question:** Did you see any other fault since v0.127.0? Free text.

Result: __

### H19. Open a real saved web page in Read

1. In your browser, save a web page you read often (Ctrl+S). Use "Webpage, Complete" if your browser has it, so the pictures are saved in a folder beside the page.
2. Open the `.html` file in Newtpad.
3. Click Read in the footer (or press Ctrl+M until Read shows).

**Correct:** the file opens in Write (the source), or in the view you used last for an HTML file if "Remember last view" is on. Read shows the headings, paragraphs, lists, quotes, code, tables and links of the page, in the look of the Markdown preview. There are no styles, scripts or forms. Pictures from the saved folder show. A picture from the internet is a box with its site name and an action (see R11). If a part of the page reads badly, write it in R12.

Result: __

### H20. Split while you type HTML

1. Make a new file and save it as `test.html`.
2. Click Split.
3. Type: `<h1>Title</h1><p>Some <b>bold</b> text and a <a href="#end">link</a>.</p><ul><li>one</li><li>two</li></ul><p id="end">End.</p>`

**Correct:** the preview changes when you stop for a moment. It keeps your place and does not jump to the top. Nothing flickers. While the setting is Ask, an `<img src="https://...">` that you type stays a box.

Result: __

### H21. "Show all images from the internet" loads only after the click

This check sends requests to the sites that the page names, after your click.

1. In Settings > General, make sure that "Images from the internet" is Ask.
2. Open a saved page that has pictures from the internet (for example one saved as "HTML only"). Click Read.
3. Look at the boxes. Do not click yet. Scroll the page, click Split, then Read again.
4. Click "Show all images from the internet in this file (N sites)" on one box.
5. Close the tab. Open the file again, in Read.

**Correct:** before the click, every remote picture is a box with its site and its alt text, and none loads, also when you scroll or change the view. After the click, the pictures load in that tab. A picture that cannot load says "Could not load the image from {site}." with "Try again". After you open the file again, the boxes are back (the permission is not saved).

Result: __

### H22. The Settings row "Images from the internet"

1. Press Ctrl+, and go to General. Find "Images from the internet" (Ask | Load).
2. Set Load. Open a page with pictures from the internet in Read.
3. Set Ask again. Open a different page with pictures from the internet.

**Correct:** with Load, the pictures load with no click. The change also applies to a tab that is already open. With Ask, the boxes come back for a new tab.

Result: __

### H23. A `#id` link scrolls to its part of the page

1. Open a page with a table of contents that links to parts of the same page (`href="#..."`). The `test.html` from H20 is enough.
2. In Read, Ctrl+click one of these links.
3. Do it again in Split.

**Correct:** Read scrolls to that part. In Split, the editor follows. A link to a name that is not in the page shows the notice "No part of this file is named #id."

Result: __

### H24. Copy text from the Read view

1. Open a saved page in Read.
2. Drag to select some text across a heading and a paragraph. Press Ctrl+C.
3. Paste in another tab. Also try right-click > Copy.

**Correct:** the selection shows while you drag. The paste has the text you selected.

Result: __

### H25. Close and open Newtpad five times, with HTML tabs open

This is H12 again, on v0.134.0. It is new because v0.134.0 adds two workers that download pictures. They must stop at exit in at most 1.5 seconds (spec §14.4).

1. Keep one `.html` tab open in Read, with pictures from the internet loaded (from H21).
2. Close Newtpad with the × button. Wait 2 seconds. Open Newtpad again.
3. Do this five times.

**Correct:** Newtpad opens every time, with your tabs restored.

**If it does not open:** do NOT end the process in Task Manager. Tell the assistant at once. A full dump of the hung process (`procdump -ma <pid>`) must be taken before it is ended (HANDOFF §6es).

Result: __

### H26. A Markdown note with a local picture still shows it

v0.133.0 added a guard on picture paths (see S01). This check makes sure that a normal note is not blocked.

1. On a local drive (for example C:), put a picture beside a Markdown note. In the note, write `![test](name.png)` with the picture's file name.
2. Open the note in Read, then in Split.

**Correct:** the picture shows in both views.

Result: __

---

## Part 4: Product and commerce

From `docs/product-model.md` §8. Each line has the recommendation of that document. Read §3 to §7 of it for the reasons.

| # | Question | Recommendation in product-model.md |
|---|---|---|
| P01 | **Model.** One product with all features, 14 quiet days, then a reminder that never blocks (model C, Sublime-style)? Or a free tier with Pro features (model A)? | Model C. Nothing cheap to gate is worth paying for, so model A has no good Pro list. |
| P02 | **Price.** $29 one-time, $24 early? Or another number? | $29, $24 for early buyers. |
| P03 | **Updates.** A 3-year window with cheaper renewal? Lifetime? Or two tiers like File Pilot? | 3-year window, renewal about $15. Lifetime gives a solo developer no repeat income. |
| P04 | **Math and Mermaid.** Not a paid gate, and if built, one WebView2 host shared with the HTML view? | Yes: not a gate; one shared WebView2 host. |
| P05 | **The live HTML/CSS editor.** A second product, researched after V1 sells? Or the main plan, with Newtpad as the free funnel? | A second product, planned only after V1 has sold for some months. |
| P06 | **Signing.** Are you in the USA or Canada? As an individual or a company? | (A fact to give. Azure Artifact Signing for individuals is USA and Canada only.) |
| P07 | **Store.** Investigate the MSIX route before you buy a certificate? | Yes, one investigation first. The Store re-signs for free, with no SmartScreen warning. |
| P08 | **Merchant.** Paddle or Stripe Managed Payments? | Paddle. Stable, and File Pilot uses it. |
| P09 | **Key issue at beta volume.** A hosted webhook, or keys you sign by hand? | Keys signed by hand with a local tool until sales justify the webhook. |
| P10 | **Name on the key.** Is "Licensed to <name>" in About acceptable? | Yes. It is the only anti-sharing measure. |
| P11 | **Release PDB.** `-debug -o:speed` with a separate release log level? | Yes, and `release.ps1` archives the PDB for each tag. |
| P12 | **Live driver / MCP.** Test-only, or a free shipped feature later? | Not now. If shipped, free, after a security review. |

**Note on P04 (new):** product-model.md was written when the HTML view was planned on WebView2. The HTML reader that shipped in v0.134.0 is handmade and uses no WebView2 (spec §0, decision 1). So there is no WebView2 host to share now. P04 now asks only: math and Mermaid are not a paid gate, and if built, they get their own WebView2 host.

**If you do not answer:** nothing about commerce is built. Signing and the licence work wait for P01 and P06.

---

## Part 5: HTML reader (new in v0.134.0)

**What it is:** an `.html`, `.htm` or `.xhtml` file now has Write, Split and Read, as a Markdown file has. It opens in Write (the source). Read shows the structure of the page in the look of the Markdown preview: headings, paragraphs, lists, quotes, code, tables, links and pictures. It is a reader, not a browser: no styles, no scripts, no forms (HANDOFF §6ev, spec `docs/superpowers/specs/2026-12-12-html-reader.md`).

Your decisions of spec §0 are built: a reader, the Markdown views, open in Write, local pictures show, pictures from the internet do not load by default, the look of the Markdown preview does not change. The items below are the open questions. The build follows the default of each until you answer.

### R01. Reader mode: drop the navigation, sidebars and footer?

**Question:** A web page often starts with a site header and a menu, and ends with lists of footer links. Does Read show them?

- **A (as built):** show all content. The header, the menu and the footer lists are in Read, in the order of the page source. Nothing that the author wrote is hidden.
- **B (mock, not built):** Read removes `<header>`, `<nav>`, `<aside>` and `<footer>`. The article comes first and the page ends after it. A cookie banner or an advertisement that is a plain `<div>` still shows (you can see this in the picture). Write still shows the full source.

[![R01: Read with all content (A) against Read without header, navigation, sidebars and footer (B)](../progress/html-reader/q-html-reader-mode.png)](../progress/html-reader/q-html-reader-mode.png)

**Recommendation:** B later, with a way to show all content. A stays for now, because it never hides text. (The spec, §12 Q6, recommended A only: "show everything".)

**If you do not answer:** A stays (all content).

### R02. The consent action: all sites or one site (Q7)

**Question:** In Ask, what does the action on a picture box allow?

- **A (as built):** one action for all sites: "Show all images from the internet in this file (N sites)". One click loads the pictures from every site that the page names, in that tab.
- **B (mock, not built):** one action for each site: "Show images from cdn.example.com". It is more precise, but it adds a click for each site and a state for each site (spec §12 Q7).

[![R02: one action for all sites (A) against one action for each site (B)](../progress/html-reader/q-html-consent.png)](../progress/html-reader/q-html-consent.png)

**Recommendation:** A. You decide once for each page, and the number of sites is in the text before you click.

**If you do not answer:** A stays.

### R03. The action text on each picture box

**Question:** On a page with many pictures, does every box show the full action text?

- **A (as built):** every box says "Show all images from the internet in this file (N sites)". Each box says exactly what a click does.
- **B (mock, painted over the A picture):** the first box has the full text. Every later box says only "Show images". A click on any box does the same as in A: all pictures in the file, for this tab.

[![R03: the full text on every box (A) against the full text on the first box only (B)](../progress/html-reader/q-html-placeholder-text.png)](../progress/html-reader/q-html-placeholder-text.png)

**Recommendation:** B. The same long sentence on every box is noise, and the first box still tells the full scope. (The cost: a box far down the page does not say "all sites" by itself.)

**If you do not answer:** A stays.

### R04. A list item that starts with a heading

**Question:** In HTML, a list item can start with a heading. The Markdown preview draws a heading only on a line of its own. How does Read show it?

- **A (as built):** the number is on its own line. The heading is under it and keeps its heading size.
- **B (mock, drawn from hand-edited Markdown):** a heading that starts an item becomes bold text on the line of the number. It is not drawn as a heading. Code and pictures stay under the number, as in A.

[![R04: the number on its own line (A) against the heading as bold text on the number line (B)](../progress/html-reader/q-html-list-items.png)](../progress/html-reader/q-html-list-items.png)

**Recommendation:** B. The number and its title read as one line, as in the page. An empty number line looks like a fault.

**If you do not answer:** A stays.

### R05. A Settings row "HTML files open in" (Q1)

**Question:** Do HTML files get their own row in Settings > General, as "Markdown files open in" has?

- **A (as built):** no row. HTML learns its own default view from the last view you used on an HTML file (when "Remember last view" is on). It is kept apart from the Markdown default, so a Read on a `.html` does not change how a `.md` opens.
- **B:** add the row "HTML files open in: Write / Split / Read".

**Recommendation (spec §12):** A. HTML learns its own default, and each added option is a cost (product principle 3).

**If you do not answer:** A stays (no row).

### R06. Pictures from the internet in the Markdown preview too (Q2)

**Question:** Does the Markdown preview get the same Ask / Load rule for pictures from the internet?

- **A (as now):** no. The Markdown preview never loads a picture from the internet. It shows "Remote image not loaded".
- **B:** yes. Markdown uses the same Ask / Load setting and the same action as HTML.

The spec (§12 Q2) gives no recommendation. It says that B closes a row of the Obsidian parity list, but changes how the Markdown preview behaves.

**Recommendation (this report, not the spec):** A for now. Your decision 4 of the spec says that the Markdown preview does not change in this work, and B needs its own check against the parity tests.

**If you do not answer:** A stays (HTML only).

### R07. `http://` pictures (Q3)

**Question:** Does Newtpad load a picture whose address starts with `http://` (not `https://`)?

- **A (as built):** never. The box says "Not loaded: {site} does not use a secure address."
- **B:** load it after your consent, as an `https://` picture.

**Recommendation (spec §12):** A. A plain `http://` request can be read and changed on the way. The fetch also refuses a redirect from `https` to `http`.

**If you do not answer:** A stays (never).

### R08. Links with `../` (Q4)

**Question:** A link such as `../other/page.html` walks up to the parent folder. Markdown refuses this today, and HTML does the same. Web sites use `../` a lot. Do such links open?

- **A (as built):** refused, as in Markdown. Ctrl+click shows "Could not find ...".
- **B:** allow the parent walk, in a later change, for both Markdown and HTML.

**Recommendation (spec §12):** B, in a later change, for both views. A stays in this version.

**If you do not answer:** A stays (refused).

### R09. The name of the "Markdown view" menu (Q5)

**Question:** On an HTML tab, the View menu says "Markdown view", and the palette says "Markdown Preview / Split". Do they get a new name?

- **A (as built):** no change.
- **B:** rename to "Reading view" in a later change.

**Recommendation (spec §12):** B, later. The name "Markdown view" is wrong on an HTML tab.

**If you do not answer:** A stays (no change).

### R10. A system proxy

**Facts (HANDOFF §6ev, spec §14.4):** before Newtpad sends a request for a picture, it checks the address it connected to. It refuses an address on this computer or on a private network. Behind a system proxy, the connected address is the proxy's. So:

- a proxy on a private address (the usual company network) refuses every picture: "Could not load the image from {site}." with "Try again";
- a proxy on a public address is checked in place of the picture's site.

This is "fail closed": the check never lets a request go to an address inside your network.

**Question 1:** Do you use a system proxy (for example at work, or from a VPN client)?

**Question 2:**

- **A (as built):** keep fail closed.
- **B:** change the rule. The sources contain no design for B. If you answer B, a design comes first.

**Recommendation (this report):** A, if you do not use a proxy. Then the rule costs you nothing.

**If you do not answer:** A stays.

### R11. Pictures from the internet: Ask or Load by default

**Question:** What is the default of Settings > General > "Images from the internet"?

- **A (as built):** Ask. A picture from the internet is a box with its site (in punycode, so a look-alike name cannot pose as another site) and its alt text. One click on the action, or the palette command "Show Images from the Internet", allows that tab until it closes. The permission is kept when the file is reloaded and is never saved.
- **B:** Load. Every HTML tab loads pictures from the internet when they come into view.

**What Ask guarantees:** in Ask, opening a file, changing the view, scrolling and restoring the session never start a request. Nothing reaches the network: no DNS lookup, no connection, no worker thread. The test `htmlremotetest` counts the requests, threads and connections, and all are 0.

**What you give away when you allow (A after the click, or B):** each site sees your IP address, the time, and that this file was opened. Tracking pixels use this. Nothing else is sent: no cookies, no referrer, no file path, no version (`User-Agent: Newtpad`). Only `https` on port 443, at most 8 MB and 15 s for each picture, nothing is written to disk.

[![R11: Ask, after the click, the palette command and the Settings row, light and dark](../progress/html-reader/board-html-1.png)](../progress/html-reader/board-html-1.png)

**Recommendation:** A. It is your decision of spec §0 ("remote images do not load by default"), and a file you open must not tell a server that you opened it.

**If you do not answer:** A stays (Ask).

### R12. What it looks like: anything that reads badly?

**Question:** Look at the pictures. Does anything read badly? Free text.

The first board is in R11 (the pictures from the internet). The board below shows the top of six test pages in Read, light and dark: a news article in "div soup" with the navigation first, a documentation page, list items that start with blocks, an e-mail layout-table page, a minified one-line page and a page built only by scripts. The pages are hand-written; no real site's content is in them. A third board with the same pages scrolled down is in `docs/ui-redesign/progress/html-reader/board-html-3.png` (not in this report, because of its size).

[![R12: six test pages in Read, top of each, light and dark](../progress/html-reader/board-html-2.png)](../progress/html-reader/board-html-2.png)

Known limits, from HANDOFF §6ev (no decision needed now):

- A table inside a list item shows as one paragraph for each cell.
- A picture path that starts with `/` (for example `/static/x.png`) is "could not be found", because a saved file has no site root.
- A page built only by scripts shows a notice, not the page.

**If you do not answer:** nothing changes.

---

## Part 6: Security

### S01. Pictures from a network share or a mapped network drive

**Facts (HANDOFF §6eu, v0.133.0):** before v0.133.0, a note opened in Read or Split could make Newtpad open a picture on another computer, with no click: for example `![x](\\host\share\x.png)`. Windows then sends your Windows login hash (NTLM) to that computer, which can keep it and try to crack it or use it. A downloaded README was enough. A dropped share also held the picture worker for more than 100 s, and no picture in any tab loaded while it waited.

Since v0.133.0, the Markdown and HTML previews do not read a picture from a network share (`\\server\share\...`) or from a mapped network drive (for example `Z:` mapped to a server). The Markdown box says "could not be found", as for a missing file. The HTML box says "Not loaded: this image is on another computer." Links on such a drive are plain text, as before.

**This is a cost you can see:** a note that you keep on a share or a mapped drive no longer shows its pictures in the preview.

**Question:** Do you keep notes with pictures on a network share or a mapped network drive?

- **A (as built):** no. Keep the rule.
- **B:** yes. Then a different rule is needed. The sources contain no design for it. HANDOFF §6eu says that for a mapped drive the risk is the long wait, not the login hash, because the connection to that server already exists.

**Recommendation:** A, if you do not keep notes there.

**If you do not answer:** A stays.

Known limits, from HANDOFF §6eu (no decision needed now): a junction or link on a local drive that points at a share still reaches it; a drive letter that you map after Newtpad starts counts as local until a restart; Recent Files checks each recorded path on the main thread, so a dropped share there can freeze a frame.

### S02. Ctrl+click on a link to a network path

**Facts (HANDOFF §6eu, "Still open"):** Ctrl+click on a link to a network path (`\\server\...`) still opens Explorer at that path. Explorer connects to the server, and Windows can send your login hash to it. It is a user action, but a click on a link in a file from the internet is the usual way this attack is delivered.

**Question:** What does Ctrl+click on a link to a network path do?

- **A (as now):** keep it. Explorer opens the path.
- **B:** ask first. A question names the server before Explorer opens.
- **C:** refuse a server that is not already connected.

**Recommendation:** B. One question stops a click in an untrusted file from sending your login hash, and you can still open your own shares.

**If you do not answer:** A stays (no question).

---

## Part 7: What shipped (v0.127.0 to v0.134.0)

| Version | HANDOFF | What changed | Release exe |
|---|---|---|---|
| v0.127.0 | §6eo | The Settings font list sets the font its row shows (stable sort, list not rebuilt while open). Size pass: 157 KB smaller. High contrast theme. Real-click harness fixes. | 2,455,040 bytes |
| v0.128.0 | §6ep | High contrast on every hover and selection. F6 focus regions and one focus ring. Tooltips. Shift bit in key bindings (no chord moved). Notices as sentences. Empty-tab hint. About shows the build date. | 2,478,080 bytes |
| v0.129.0 | §6eq | Scrollbars and Split divider on one layout each (8 px thumb, divider double-click). Column control restyle. Log error rows tinted. Editor top padding 20 px. Find card buttons and chips are Tab stops. "Untitled". Tooltip fade. Filter view hits filled. | 2,490,880 bytes |
| v0.130.0 | §6er | Test-mode guard hole closed. Menu panel scrollbar on the shared layout. Font screen: preview first. Third menu level drops at 480 px. New app icon (§16a; see D01). Sheet and question focus on one ring. | 2,499,584 bytes |
| v0.131.0 | §6es | The exit ghost fix: hard exit at the end of a run, a 10 s teardown watchdog, the closing window gives up the primary mark, and the hand-over times out after 3 s. | 2,492,416 bytes |
| v0.132.0 | §6et | `diskmergetest` was flaky from a worktree on E:. The fault was in the test's clock. No product change. | (no product change) |
| v0.133.0 | §6eu | Picture paths in a previewed note get one guard (`path_auto_readable`): no network share, mapped network drive, device path or pipe is read without a click (see S01). Links use the same guard. | 2,500,608 bytes (as measured in §6ev) |
| v0.134.0 | §6ev | The HTML reader: `.html`, `.htm` and `.xhtml` get Write, Split and Read. Pictures from the internet behind Ask / Load (see Part 5). Its own learned default view. | 2,618,368 bytes (+117,760) |

---

## Answer sheet

Copy this, fill in the blanks, and send it back. Leave a blank empty to keep what is now.

```
D01 App icon (A new / B old): __
D02 Mark corners (A 3 / B 2): __
D03 Prose width (A 76 cols / B window width): __
D04 Preview top in Split (A 16 / B 20): __
D05 Find card Tab order (A fields first / B left to right): __
D06 Lift (A as now / B stronger; per theme OK): __
D07 Dark Scrim (A 50% / B 70%): __
D08 Light Scrim (A / B / C): __
D09 View switches (A all tabs / B Markdown and CSV only): __
D10 Font screen (A preview first / B last): __
D11 Many tabs (A 96 px / B 140 px): __
D12 Scrollbar when file fits (A show / B hide): __
D13 Line chords (A Ctrl+Alt / B Ctrl+Shift): __
D14 keys.txt may name Shift (A no / B yes): __
D15 Save As, Format, Field wrap chords (A keep / B move / list): __
D16 Tooltip words (accept / T#: new text): __
D17 Default views (A Write+Text / B Split+Table): __
D18 Default text font (A Consolas / B Cascadia Mono): __
D19 Link titles as preview tooltips (A yes / B not now): __
D20 Font list fixed while Settings is open (A accept / B live): __
D21 Other changes from the boards: __
W01 Question wording corrections: __
W02 Notice wording corrections: __
W03 Settings label corrections: __
H01 Drag by gap between tabs (P/F): __
H02 Double-click title row maximizes (P/F): __
H03 Snap flyout on maximize (P/F): __
H04 System menu on right-click (P/F): __
H05 Other-DPI monitor, then click (P/F/skip): __
H06 Tear off a tab (P/F): __
H07 F6 focus walk (P/F): __
H08 Tooltips (P/F): __
H09 Footer in Text/Table/Read/Split (P/F): __
H10 Settings font list sets the shown font (P/F): __
H11 Copy from preview code block (P/F): __
H12 Close and reopen five times (P/F): __
H13 Open a file while minimized (P/F): __
H14 High contrast (P/F/skip): __
H15 Scrollbars (P/F): __
H16 Split divider, double-click (P/F): __
H17 IME with a question (P/F/skip): __
H18 Other faults seen: __
H19 Saved web page in Read (P/F): __
H20 Split while typing HTML (P/F): __
H21 Pictures load only after "Show all images" (P/F): __
H22 Settings "Images from the internet" Ask/Load (P/F): __
H23 #id link scrolls (P/F): __
H24 Copy text from Read (P/F): __
H25 Close and reopen five times with HTML tabs (P/F): __
H26 Markdown note with a local picture (P/F): __
P01 Model (C / A): __
P02 Price: __
P03 Updates (3-year / lifetime / two tiers): __
P04 Math and Mermaid (no gate, own WebView2 host / other): __
P05 HTML/CSS editor (later second product / main plan): __
P06 Country, individual or company: __
P07 Investigate MSIX first (yes / no): __
P08 Merchant (Paddle / Stripe): __
P09 Keys (by hand / webhook): __
P10 "Licensed to <name>" (yes / no): __
P11 Release PDB with own log level (yes / no): __
P12 Live driver / MCP (test-only / ship later): __
R01 Reader mode (A all content / B drop nav, sidebars, footer later): __
R02 Consent action (A all sites / B one per site): __
R03 Action text on boxes (A full on every box / B full on first only): __
R04 List item with a heading (A number on own line / B bold on number line): __
R05 Settings row "HTML files open in" (A none / B add): __
R06 Internet pictures in Markdown preview (A no / B yes): __
R07 http:// pictures (A never / B after consent): __
R08 ../ links (A refused / B allow later, both views): __
R09 "Markdown view" menu name (A unchanged / B "Reading view" later): __
R10 Proxy (do you use one: yes/no; A keep fail closed / B change): __
R11 Internet pictures default (A Ask / B Load): __
R12 Anything that reads badly in the boards: __
S01 Notes with pictures on a share or mapped drive (A no, keep rule / B yes): __
S02 Ctrl+click on a network-path link (A keep / B ask first / C refuse unconnected): __
```
