# Notices: the old wording and the new

**Approved by the owner, 2026-12-13** (wording review W02 in `docs/ui-redesign/decisions/answers-2026-12-13.md`). No row was changed.

Hearth batch 9b, part D. UI spec §11.6: a notice is one or two sentences in sentence
case, with no `[BRACKET CAPS]` prefix and no "Error:" label. When a notice has two
sentences, the first says what happened and the second says what to do; the card
draws the first one in the stronger colour.

`%d` and `%s` are filled in when the notice shows. Where a command or a file type is
named, it is written as the menus write it ("Sort Lines", "Plain Text"), not in
capitals. "Markdown preview" is "Read" and "Markdown split" is "Split", the names the
footer switch uses (spec §9.4).

The notices that were already sentences ("Copied 3 lines.", "Could not copy: ...",
the save and reload errors, the update notices) did not change and are not listed.

| # | Old | New | Shown by |
|---|---|---|---|
| 1 | `[REOPEN REFUSED - the file could not be measured, so its cost is unknown]` | Could not reopen with that encoding. The size of the file could not be read. | Reopen with encoding |
| 2 | `[REOPEN REFUSED - re-decoding reads the whole file at once, and this one is over the %d MB limit]` | Could not reopen with that encoding. The file is over the %d MB limit for this. | Reopen with encoding |
| 3 | `[REOPENED AS %s]` | Reopened as %s. | Reopen with encoding |
| 4 | `[COLUMN SELECT NEEDS WRAP OFF - press Alt+Z]` | Column selection needs word wrap off. Press Alt+Z. | Alt+drag, Alt+Shift+arrows |
| 5 | `[COLUMN SELECT NEEDS FIELD WRAP OFF - press Ctrl+Alt+Z]` | Column selection needs field wrap off. Press Ctrl+Alt+Z. | Alt+drag, Alt+Shift+arrows |
| 6 | `[COLUMN SELECT NEEDS WRAP OFF - press Ctrl+Alt+Z, then Alt+Z]` | Column selection needs field wrap and word wrap off. Press Ctrl+Alt+Z, then Alt+Z. | Alt+drag, Alt+Shift+arrows |
| 7 | `[COLUMN SELECT NEEDS SPLIT OFF - press Ctrl+M]` | Column selection does not work in Split. Press Ctrl+M to leave it. | Alt+drag, Alt+Shift+arrows |
| 8 | `[COLUMN SELECT UNAVAILABLE - TURN OFF FILTER]` | Column selection does not work in the filter view. Show all lines first. | Alt+drag, Alt+Shift+arrows |
| 9 | `[COLUMN SELECT UNAVAILABLE HERE - the line is too far into a very large file]` | Column selection is not available here. The line is too far into a very large file. | Alt+drag, Alt+Shift+arrows |
| 10 | `[COLUMN EDIT REFUSED - a row could not be read, or the rectangle spans more than %d rows]` | The column edit was not done. A row could not be read, or the selection has more than %d rows. | Typing or deleting in a column selection |
| 11 | `[COLUMN COPY REFUSED - a row could not be read, or the rectangle spans more than %d rows]` | The column was not copied. A row could not be read, or the selection has more than %d rows. | Ctrl+C on a column selection |
| 12 | `[COLUMN CUT REFUSED - a row could not be read, or the rectangle spans more than %d rows]` | The column was not cut. A row could not be read, or the selection has more than %d rows. | Ctrl+X on a column selection |
| 13 | `[NO MATCHES TO REPLACE]` | No matches to replace. | Replace, Replace all |
| 14 | `[REPLACED %d OCCURRENCE(S)]` | Replaced %d %s. | Replace all ("1 match" / "12 matches") |
| 15 | `[NO BOOKMARKS]` | No bookmarks. | F2 |
| 16 | `[NO BOOKMARKS - press Ctrl+F2 to set one]` | No bookmarks. Press Ctrl+F2 to set one. | F2 |
| 17 | `[NO BOOKMARKS ON LISTED LINES]` | No bookmarks on the lines shown. | F2 in the filter view |
| 18 | `[BOOKMARK UNAVAILABLE HERE - the line is too far into a very large file]` | Bookmarks are not available here. The line is too far into a very large file. | Ctrl+F2 |
| 19 | `[NO DUPLICATE LINES]` | No duplicate lines. | Remove Duplicate Lines |
| 20 | `[ALREADY SORTED]` | The lines are already sorted. | Sort Lines |
| 21 | `[%s UNAVAILABLE - column selection is live; press Escape first]` | %s does not work on a column selection. Press Escape first. | Sort, dedupe, line commands, reflow |
| 22 | `[%s REFUSED - over the %d MB / %d line limit]` | %s was not done. The text is over the limit of %d MB or %d lines. | Sort, dedupe |
| 23 | `[%s UNAVAILABLE HERE - a line runs longer than it can scan]` | %s is not available here. A line is too long to scan. | Sort, dedupe, line commands, reflow |
| 24 | `[%s REFUSED - the file changed on disk while it was being read]` | %s was not done. The file changed on disk while it was read. | Sort, dedupe, line commands, reflow |
| 25 | `[%s - NOTHING TO CHANGE]` | %s: nothing to change. | Line commands |
| 26 | `[%s REFUSED - over the %d MB limit]` | %s was not done. The text is over the %d MB limit. | Line commands, reflow |
| 27 | `[NO LINE COMMENT FOR %s]` | No line comment for %s. | Toggle Line Comment |
| 28 | `[JOIN LINES - no line below to join]` | Nothing to join. There is no line below. | Join Lines |
| 29 | `[NOTHING TO %s - the paragraph is already like that]` | %s: nothing to change. The paragraph is already like that. | Reflow, Unwrap |
| 30 | `[NOTHING TO %s - the caret is not in a paragraph]` | %s: nothing to change. The caret is not in a paragraph. | Reflow, Unwrap |
| 31 | `[COPIED %d LINES - the filter stopped at the match limit]` | Copied %d lines. The filter stopped at the match limit, so there can be more. | Ctrl+C in the filter view |
| 32 | `[COPIED %d LINES - the filter is still searching]` | Copied %d lines. The filter is still searching, so there can be more. | Ctrl+C in the filter view |
| 33 | `[COPIED %d LINES - 1 line too long to show was left out]` | Copied %d lines. 1 line too long to show was left out. | Ctrl+C in the filter view |
| 34 | `[COPIED %d LINES - %d lines too long to show were left out]` | Copied %d lines. %d lines too long to show were left out. | Ctrl+C in the filter view |
| 35 | `[READ-ONLY - press Enter to edit]` | The filter view is read-only. Press Enter to edit the line. | A writing key in the filter view |
| 36 | `[CONTEXT LINES ON - shown in the filter view]` | Nearby lines are on. They show in the filter view. | Alt+X with no filter |
| 37 | `[CONTEXT LINES OFF]` | Nearby lines are off. | Alt+X with no filter |
| 38 | `[ALL TABS NEEDS A SECOND TAB]` | Find in all tabs needs a second tab. | Alt+A with one tab |
| 39 | `[SELECT NEXT UNAVAILABLE IN THE FILTER VIEW - press Enter first]` | Select Next does not work in the filter view. Press Enter first. | Ctrl+D |
| 40 | `[SELECT NEXT UNAVAILABLE IN THIS VIEW]` | Select Next does not work in this view. | Ctrl+D |
| 41 | `[SELECT NEXT WRAPPED TO THE TOP]` | Select Next went back to the top. | Ctrl+D |
| 42 | `[NO OTHER OCCURRENCE]` | No other occurrence. | Ctrl+D |
| 43 | `[NO WORD AT THE CARET]` | No word at the caret. | Ctrl+D |
| 44 | `[SELECT NEXT REFUSED - the selection is over %d bytes]` | Select Next was not done. The selection is over %d bytes. | Ctrl+D |
| 45 | `[NO NEXT OCCURRENCE IN %d MB - use Find (Ctrl+F)]` | No next occurrence in the next %d MB. Use Find (Ctrl+F). | Ctrl+D |
| 46 | `[SELECT NEXT REFUSED - the file changed on disk while it was being read]` | Select Next was not done. The file changed on disk while it was read. | Ctrl+D |
| 47 | `[READ-ONLY VIEW - leave the table or preview to edit]` | This view is read-only. Go back to the text to edit. | An editing key in Table or Read |
| 48 | `[WORD WRAP DOESN'T APPLY IN TABLE VIEW - press Ctrl+T]` | Word wrap does not apply in the table view. Press Ctrl+T to go back to the text. | Alt+Z |
| 49 | `[WORD WRAP DOESN'T APPLY IN MARKDOWN PREVIEW - press Ctrl+M]` | Word wrap does not apply in Read. Press Ctrl+M to change the view. | Alt+Z |
| 50 | `[MARKDOWN SPLIT ALWAYS WRAPS - press Ctrl+M to leave it]` | Split always wraps. Press Ctrl+M to leave it. | Alt+Z, Ctrl+Alt+Z |
| 51 | `[FIELD WRAP DOESN'T APPLY IN TABLE VIEW - press Ctrl+T]` | Field wrap does not apply in the table view. Press Ctrl+T to go back to the text. | Ctrl+Alt+Z |
| 52 | `[FIELD WRAP DOESN'T APPLY IN MARKDOWN PREVIEW - press Ctrl+M]` | Field wrap does not apply in Read. Press Ctrl+M to change the view. | Ctrl+Alt+Z |
| 53 | `[NO TABLE FOR %s - set View > File Type… to CSV or TSV]` | No table for %s. Set View > File Type… to CSV or TSV. | Ctrl+T |
| 54 | `[NO PREVIEW FOR %s - set View > File Type… to Markdown]` | No preview for %s. Set View > File Type… to Markdown. | Ctrl+M |
| 55 | `[TOO LARGE TO FILTER -- OVER %d ROWS]` | Too many rows to filter. The limit is %d rows. | Table filter |
| 56 | `[NO CLOSED TABS TO REOPEN]` | No closed tabs to reopen. | Ctrl+Alt+T |
| 57 | `[COULD NOT REOPEN %s - the file is gone]` | Could not reopen %s. The file is gone. | Ctrl+Alt+T |
| 58 | `[NO RECENT FILES]` | No recent files. | Recent Files |
| 59 | `[%s IS GONE - removed from Recent Files]` | %s is gone. It was removed from Recent Files. | Recent Files |
| 60 | `[FOLDERS NOT OPENED - %d folder%s skipped (Newtpad opens files, not folders); %d file%s could not be read]` | %d folder%s not opened: Newtpad opens files, not folders. Also, %d file%s could not be read. | Drop or open |
| 61 | `[FOLDERS NOT OPENED - %d folder%s skipped. Newtpad opens files, not folders]` | %d folder%s not opened. Newtpad opens files, not folders. | Drop or open |
| 62 | `[FILE NOT OPENED - %d file%s could not be read]` | Not opened: %d file%s could not be read. | Drop or open |
| 63 | `[No note named %s beside this file]` | No note named %s beside this file. | A wikilink in the preview |
| 64 | `[COULD NOT OPEN THE LOGS FOLDER]` | Could not open the logs folder. | View > Open Logs Folder |
| 65 | `[COULD NOT REVEAL THE FILE]` | Could not show the file in File Explorer. | Show in File Explorer |
| 66 | `[PATH COPIED]` | Path copied. | Copy file path |
| 67 | `[COULD NOT OPEN THE THEMES FOLDER]` | Could not open the themes folder. | Open Themes Folder |
| 68 | `[COULD NOT OPEN THE LANGUAGES FOLDER]` | Could not open the languages folder. | Open Languages Folder |
| 69 | `[TOO LARGE TO FORMAT -- %d MB LIMIT]` | The file is too large to format. The limit is %d MB. | Format Document |
| 70 | `[NOTHING TO FORMAT -- EXPECTED JSON, CSS OR XML]` | Nothing to format. Format works on JSON, CSS and XML. | Format Document |
| 71 | `[NOT VALID %s -- %s]` | This is not valid %s. %s | Format Document |
| 72 | `[ALREADY FORMATTED]` | Already formatted. | Format Document |
| 73 | `[FORMATTED]` | Formatted. | Format Document |
| 74 | `[KEYS.TXT: %d LINE%s REFUSED - see the log (View > Open Logs Folder)]` | keys.txt: %d line%s refused. See the log (View > Open Logs Folder). | Saving keys.txt |
| 75 | `[KEYS.TXT NOT AVAILABLE - the settings folder could not be found]` | keys.txt is not available. The settings folder could not be found. | Edit Keybindings |
| 76 | `[RULES.TXT: %d LINE%s REFUSED - see the log (View > Open Logs Folder)]` | rules.txt: %d line%s refused. See the log (View > Open Logs Folder). | Saving rules.txt |
| 77 | `[RULES.TXT NOT AVAILABLE - the settings folder could not be found]` | rules.txt is not available. The settings folder could not be found. | Edit Colour Rules |
| 78 | `[SETTINGS.TXT NOT AVAILABLE - the settings folder could not be found]` | settings.txt is not available. The settings folder could not be found. | Settings > Advanced |
| 79 | `[LANGUAGES RELOADED - %d warning%s, see the log]` | Languages reloaded with %d warning%s. See the log (View > Open Logs Folder). | Saving a .lang file |
| 80 | `[LANGUAGES RELOADED - %d user definition%s]` | Languages reloaded: %d user definition%s. | Saving a .lang file |
| 81 | `[%d LANGUAGE FILE%s NOT LOADED - see the log]` | %d language file%s not loaded. See the log (View > Open Logs Folder). | Start |
| 82 | `[%d LANGUAGE FILE%s SKIPPED - at most %d are loaded]` | %d language file%s skipped. At most %d are loaded. | Start |
| 83 | `[%s -- not applied; its last good version stays in use]` | %s. It was not applied, and its last good version stays in use. | Saving a .lang file |
| 84 | `[%s:%d: the [fields] pattern is too slow for some lines - those lines are not field-wrapped]` | %s:%d: the [fields] pattern is too slow for some lines. Those lines are not field-wrapped. | A language definition |
| 85 | `[%s:%d: a [[match]] rule is too slow for some lines - those lines are drawn partly uncoloured]` | %s:%d: a [[match]] rule is too slow for some lines. Those lines are drawn partly uncoloured. | A language definition |
| 86 | `[TASK NOT TOGGLED - not from the table or filter view]` | The task was not changed. This does not work from the table or the filter view. | Toggle Task |
| 87 | `[NO TASK HERE - click a checkbox in the preview, or use Split]` | No task here. Click a checkbox in Read, or use Split. | Toggle Task |
| 88 | `[NO TASK HERE - the line is not a task item]` | No task here. The line is not a task item. | Toggle Task |
| 89 | `[TASK NOT TOGGLED - the preview was out of date]` | The task was not changed. The preview was out of date, so try again. | Toggle Task |
| 90 | `[THE MENU'S TARGET CHANGED - right-click again]` | The text under the menu changed. Right-click again. | A context menu row |
| 91 | `[THIS CELL CONTINUES ON THE NEXT LINE - edit it in the text view]` | This cell continues on the next line. Edit it in the text view. | Editing a table cell |
| 92 | `[THIS ROW IS LONGER THAN %d BYTES - edit it in the text view]` | This row is longer than %d bytes. Edit it in the text view. | Editing a table cell |
| 93 | `[THIS ROW CONTINUES A MULTI-LINE RECORD - edit it in the text view]` | This row continues a multi-line record. Edit it in the text view. | Editing a table cell |
| 94 | `[STILL CHECKING EARLIER ROWS FOR MULTI-LINE RECORDS - try again]` | Still checking earlier rows for multi-line records. Try again in a moment. | Editing a table cell |
| 95 | `[THIS ROW CANNOT BE CHECKED FOR MULTI-LINE RECORDS - edit it in the text view]` | This row cannot be checked for multi-line records. Edit it in the text view. | Editing a table cell |
| 96 | `[UNDONE - SORT AND FILTER DROPPED: %s]` | Undone. The sort and the filter were removed: %s. | Undo in the table view |
| 97 | `[UNDONE - SORT DROPPED: %s; FILTER DROPPED: %s]` | Undone. The sort was removed: %s. The filter was removed: %s. | Undo in the table view |
| 98 | `[UNDONE - SORT DROPPED: %s]` | Undone. The sort was removed: %s. | Undo in the table view |
| 99 | `[UNDONE - FILTER DROPPED: %s]` | Undone. The filter was removed: %s. | Undo in the table view |
| 100 | `THE FILE IS OVER %d ROWS` | the file is over %d rows | (the reason in the four lines above) |
| 101 | `ITS COLUMN IS GONE` | its column is gone | (the reason in the four lines above) |
| 102 | `NO ROWS TO APPLY IT TO` | there are no rows to apply it to | (the reason in the four lines above) |
| 103 | `[COULD NOT CHECK FOR UPDATES]` | Could not check for updates. | Check for Updates |

103 strings. The list is generated from the same table the change was applied with, so
it cannot name a wording the code does not have.
