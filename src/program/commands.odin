// Layer: program — the command table: every editor action declared once. The
// enumerated `command_table` (compiler forces a row per Command_Id) holds palette
// metadata; `default_bindings` is the keymap (key chord + context -> command),
// separated from the metadata so keys are rebindable later (a user overlay);
// `command_dispatch` is the single behavior switch. This replaces the old split
// between the platform VK->Key_Cmd switch and the program Key_Cmd->action switch.
package main

import fmt "src:say"
import "core:mem"
import filepath "src:pathname"
import "core:strings"
import "core:unicode/utf8"
import base "src:base"
import plat "src:platform"

// Where a binding is active. Find mode is modal (doc.find.active); the same chord
// can mean different things per context (Enter = newline vs confirm-search).
Ctx :: enum u8 {
	Editor,
	Find,
	Palette,
	Menu,
	History,
	// The filter view's list, when it has the keyboard (fsel.focus): its own rows
	// first, then .Find's, then .Editor's for every modifier minus the writers
	// (resolve_key). Last, so no existing context changes value.
	Filter_List,
	// The footer has the keyboard (F6; footer.odin): Left/Right move between its
	// cells, Enter opens one, Esc or F6 gives the keyboard back.
	Footer,
	// The title row or the band has the keyboard (F6; focus.odin, spec):
	// Tab and the arrows move between its controls, Enter opens one, Esc gives the
	// keyboard back. Last, so no existing context changes value.
	Region,
}

Command_Id :: enum u8 {
	None = 0,
	// editor
	Cursor_Left,
	Cursor_Right,
	Cursor_Up,
	Cursor_Down,
	Cursor_Home,
	Cursor_End,
	Doc_Start,
	Doc_End,
	Word_Left,
	Word_Right,
	Page_Up,
	Page_Down,
	Backspace,
	Delete_Fwd,
	Delete_Word_Back,
	Insert_Newline,
	Insert_Tab,
	Undo,
	Redo,
	Select_All,
	Copy,
	Cut,
	Paste,
	Save,
	Save_As,
	Find_Open,
	Replace_Open,
	Filter_Open,
	Goto_Line,
	Open_Link,
	Clear_Selection,
	Move_Line_Up,
	Move_Line_Down,
	Block_Extend_Left,
	Block_Extend_Right,
	Block_Extend_Up,
	Block_Extend_Down,
	Toggle_Wrap,
	Toggle_Field_Wrap, // log lines break at their fields (fields.odin, the project notes)
	Toggle_Table,
	Toggle_Preview,
	// Opens the palette's type picker for the active document. The status bar's
	// language cell runs it too.
	Set_File_Type,
	Bookmark_Toggle,
	// ONE cycle command, not a next/prev pair: Binding is (key, ctrl, alt, ctx)
	// and shift is not part of a chord (see Binding's own comment and the
	// Ctrl+Alt+S scar below), so F2 and Shift+F2 cannot be two rows. The
	// direction is read off ev.shift in the dispatch, exactly as
	// doc_cursor_left(doc, ev.shift) reads it.
	Bookmark_Cycle,
	// Sort/dedupe the selected lines (the whole document with no selection).
	// THREE commands, not two with a modifier: shift is not part of a chord
	// (see Binding, and Bookmark_Cycle above), so a descending variant cannot
	// be Shift+something and has to be its own row. All three are palette-only
	// -- no default chord, because adding one is a keys.txt line now.
	Sort_Lines,
	Sort_Lines_Desc,
	Unwrap_Lines,
	Reflow_Paragraph,
	Remove_Duplicate_Lines,
	Format_Document,
	// The table header's context menu (menu.odin's table_header_menu_items).
	// Dispatched against the menu's target column (menu_cmd_col over app.menu.target,
	// which menu_close deliberately preserves past the row's pick) because there is
	// no persistent "current column" in the table view outside an open cell
	// edit (table_edit_col). Excluded from the palette below for exactly that
	// reason: the palette has no column to name.
	Table_Sort_Asc,
	Table_Sort_Desc,
	Table_Sort_Then_Asc,
	Table_Sort_Then_Desc,
	Table_Sort_Remove,
	Table_Sort_Clear,
	Table_First_Row_Is_Data,
	Table_Filter_Open,
	Table_Filter_Toggle,
	Table_Filter_All,
	Table_Filter_Clear,
	// tab strip context menu
	Tab_Reveal,
	Tab_Copy_Path,
	Tab_Close_This,
	Tab_Close_Others,
	// command palette
	Palette_Open,
	Palette_Close,
	Palette_Confirm,
	Palette_Next,
	Palette_Prev,
	Palette_Backspace,
	// tabs
	Tab_New,
	Tab_Open,
	Tab_Close,
	Tab_Next,
	Tab_Prev,
	Exit,
	Reload,
	// encoding / line endings
	Enc_UTF8,
	Enc_UTF16LE,
	Enc_CP1252,
	Reopen_UTF8,
	Reopen_UTF16LE,
	Reopen_CP1252,
	Eol_LF,
	Eol_CRLF,
	// menu bar navigation
	Menu_Close,
	Menu_Next,
	Menu_Prev,
	Menu_Item_Next,
	Menu_Item_Prev,
	Menu_Activate,
	Menu_Search_Back,
	// the Settings sheet (settings_sheet.odin)
	Settings_Open,
	Settings_File_Edit,
	Theme_Edit,
	Keys_Edit,
	Rules_Edit,
	Open_Logs_Folder,
	Open_Recovered_Folder,
	Open_Themes_Folder,
	Open_Languages_Folder,
	// help
	Check_For_Updates,
	// the updater and the built-in installer (update_apply.odin, install.odin)
	Update_Install,
	Update_Restart,
	Install_Newtpad,
	Install_Decline,
	// the license (license.odin)
	License_Enter,
	License_Remove,
	License_Buy,
	// the sheet's Font screen (Edit > Font)
	Font_Open,
	Zoom_In,
	Zoom_Out,
	Zoom_Reset,
	// undo history panel
	History_Open,
	History_Close,
	History_Next,
	History_Prev,
	History_Jump,
	// find mode
	Find_Close,
	Find_Backspace,
	// Caret motion and Delete inside a chrome text field -- the find query, the
	// replace field and the palette query (Hearth batch 2, chrome_field.odin).
	// ONE set for all three: each acts on whichever field holds the keys, bound
	// in both .Find and .Palette. Shift is read in the action (extend the
	// selection), the F2 / Ctrl+Tab pattern, since a Binding has no shift bit.
	// The fields were append-only before, so these keys did nothing there.
	Field_Left,
	Field_Right,
	Field_Home,
	Field_End,
	Field_Delete,
	// Ctrl+V into the query/replace field. It has to be its own row, in the
	// .Find context, because the alternative is what this fixes: with no .Find
	// binding the chord fell through resolve_key to the editor's .Paste and the
	// clipboard landed in the DOCUMENT while the find bar had focus -- and the
	// viewport is not editable while it does, so the text could not be taken
	// back out without closing the bar first. The owner, live use, 2026-07-29.
	Find_Paste,
	Find_Confirm,
	// The two step verbs, split out for exactly the reason the replace verbs
	// below were: .Find_Confirm reads DIRECTION off the shift key in the action,
	// so "search backwards" could be spelled by one gesture and named nowhere. A
	// button carries no key event, so the find bar's `↑` had nothing to dispatch.
	// Naming them also puts both in the palette and the menus, which the design asks for
	// ("every command in it is also in a menu") and which Shift+Enter never was.
	Find_Step_Next,
	Find_Step_Prev,
	Find_Field_Toggle,
	Find_Toggle_Regex,
	Find_Toggle_Case,
	Find_Toggle_Word,
	Find_Toggle_Filter,
	Find_Toggle_Replace_Mode,
	// The two replace verbs, as commands rather than as branches inside
	// .Find_Confirm. They have to be their own rows to be REACHABLE: a palette
	// entry, a menu row and a button all dispatch a Command_Id and carry no key
	// event, so "Enter with ctrl held, in the replace field" could be spelled by
	// exactly one gesture and named nowhere. It was worse than that -- the ctrl
	// branch was dead. Binding matches (key, ctrl, alt, ctx) exactly and the
	// only Enter rows were ctrl=false, so Ctrl+Enter resolved to .None and
	// Replace All had no key, no palette entry and no button. That is precisely
	// the report this fixes.
	Find_Replace_One,
	Find_Replace_All,
	// The Undo button of the "Replaced" notice: that replace and nothing else
	// (find_undo.odin). Not Undo, which takes back whatever is the newest change.
	Replace_Undo,
	// The texts whose lines the filter hides (find_hide.odin). Which one: Menu_State.ctx_payload.
	Hide_Lines, // a context menu's "Hide lines with ...": the selection, or the word
	Hide_Type, // open the row where one is typed
	Hide_Confirm, // that row's Enter
	Hide_Edit, // a label's text: correct it
	Hide_Remove, // a label's x
	Hide_Delete, // Delete with the keyboard on a label, or on a row of the list
	Hide_List, // "+7 more"
	Hide_Clear, // "Show all of these again"
	Show_As_Text, // the filter bar's button over a table and in the reader
	Find_Filter_Page_Up,
	Find_Filter_Page_Down,
	// The filter view's own verbs. Targetless
	// outside a live filter list, so none of them is offered in the palette.
	// Filter_Jump: leave the filter for the full document at the filter caret --
	// Enter with list focus and a double-click both dispatch it.
	Filter_Jump,
	// Keyboard focus between the query field and the list: Down or Tab in the
	// field gives the list the keys, Esc or Tab in the list gives them back.
	Filter_Focus_List,
	Filter_Focus_Field,
	// The keyboard's way to a context menu (Apps): opens the active surface's
	// menu at the caret. Plumbing, like the Menu_* commands -- not in the palette.
	Context_Menu,
	// Flip the `[ ]`/`[x]` of the task at the caret's line -- or, from a click on a
	// preview checkbox, of the task that was clicked (md_task_toggle_dispatch,
	// markdown_containers.odin). One byte, one undo step.
	Md_Toggle_Task,
	// Context-menu rows with no meaning outside the menu that captured their
	// target (command_table's `.Menu` column): the link that was under the
	// pointer, the grid cell that was right-clicked. Added at the END so no
	// existing Command_Id changes value.
	Open_Link_At,
	Copy_Cell,
	Copy_Row,
	Table_Filter_To_Value,
	Table_Copy_Lost, // the button of table_lose's error card
	// The filter view's context lines, on or off: Alt+X in the find
	// bar, the palette, and the checkable row in the filter view's menu.
	Filter_Context_Toggle,
	// Line editing, case, select-next, reopen and recent files. One
	// block at the END, so no existing Command_Id changes value. Line commands
	// live in linecmd.odin, select-next in wordhi.odin, the last two in recent.odin.
	Duplicate_Line,
	Delete_Line,
	Join_Lines,
	Toggle_Line_Comment,
	Upper_Case,
	Lower_Case,
	Title_Case,
	Trim_Trailing_Whitespace,
	Select_Next_Occurrence,
	Reopen_Closed_Tab,
	Open_Recent,
	// Find in All Tabs (find_all.odin): the find bar's scope chip, Alt+A.
	Find_Toggle_All_Tabs,
	// Hearth batch 4: the submenu widget and the rows that set a state. Menu_Sub
	// opens the row's submenu; the three *_Set rows carry their value in
	// Menu_Item.payload.
	Menu_Sub,
	Menu_First,
	Menu_Last,
	Md_View_Set,
	File_Type_Set,
	Theme_Set,
	// Hearth batch 8: a Settings sheet select's row (payload = the row; the
	// select is app.sheet.menu_ctl).
	Settings_Pick,
	// Hearth batch 5: the footer's tab-size flyout row (payload = the width) and
	// the footer's keyboard (footer.odin).
	Tab_Width_Set,
	Footer_Focus,
	Footer_Prev,
	Footer_Next,
	Footer_Activate,
	Footer_Leave,
	// Hearth batch 9b: keyboard focus regions (focus.odin, the UI design).
	Region_Next, // F6; Shift+F6 goes back (shift is read in the action)
	Region_Leave,
	Region_Item_Prev,
	Region_Item_Next,
	Region_Activate,
	// HTML reader spec (T8): what a click on a remote image's placeholder does,
	// for the active tab: allow images from the internet for this session.
	Html_Show_Remote_Images,
	// Alt+Shift+Page Up and Page Down: the column rectangle, a page of rows at a time.
	Block_Extend_Page_Up,
	Block_Extend_Page_Down,
	// The footer's Following cell: a page up for the view alone, which ends the
	// following. Not Page_Up, which takes the caret along.
	Stop_Following,
	// The list of all tabs (all_list.odin): Ctrl+Shift+F; Space or Delete on a row; Ctrl+Up and Ctrl+Down.
	All_Tabs_List,
	List_Leave_Out,
	List_Prev_Tab,
	List_Next_Tab,
	// The standard keys of every editor: Ctrl+Del, Ctrl+1 to Ctrl+9, F5, F10, F11, F1
	// and Ctrl+Shift+N.
	Delete_Word_Fwd,
	Tab_1, // in this order: app_switch_to's number is the distance from here
	Tab_2,
	Tab_3,
	Tab_4,
	Tab_5,
	Tab_6,
	Tab_7,
	Tab_8,
	Tab_Last,
	Insert_Time_Date,
	Menu_Mode,
	Toggle_Full_Screen,
	Keyboard_Shortcuts,
	New_Window,
	// The button above a file that another program waits for (waited.odin).
	Wait_Save_Close,
	// Several carets (carets_cmd.odin).
	Add_Caret_Above,
	Add_Caret_Below,
	Select_All_Occurrences,
	Remove_Last_Caret,
}

// What a command acts on. `.Active` (the zero value) acts on the active document
// as it stands -- every chord and palette entry. `.Menu` acts on a context menu's
// captured Menu_Target (menu.odin) and is reachable ONLY from that menu: it has no
// meaning without one, so it is out of the palette (command_in_palette) and out
// of keys.txt (command_from_name), by this one column rather than by a list.
Command_Target :: enum u8 {
	Active,
	Menu,
}

// Palette metadata for a command. (Behavior is in command_dispatch; key chords
// are in default_bindings.)
Command :: struct {
	title:    string,
	category: string,
	target:   Command_Target,
}

// One row per Command_Id — the array is total over the enum, so a new command
// can't be forgotten here. `.None` is the unbound sentinel.
command_table := [Command_Id]Command {
	.None                     = {},
	.Cursor_Left              = {"Move Left", "Cursor", .Active},
	.Cursor_Right             = {"Move Right", "Cursor", .Active},
	.Cursor_Up                = {"Move Up", "Cursor", .Active},
	.Cursor_Down              = {"Move Down", "Cursor", .Active},
	.Cursor_Home              = {"Move to Line Start", "Cursor", .Active},
	.Cursor_End               = {"Move to Line End", "Cursor", .Active},
	.Doc_Start                = {"Go to Start of File", "Cursor", .Active},
	.Doc_End                  = {"Go to End of File", "Cursor", .Active},
	.Word_Left                = {"Move Word Left", "Cursor", .Active},
	.Word_Right               = {"Move Word Right", "Cursor", .Active},
	.Page_Up                  = {"Page Up", "Cursor", .Active},
	.Page_Down                = {"Page Down", "Cursor", .Active},
	.Backspace                = {"Delete Backward", "Edit", .Active},
	.Delete_Fwd               = {"Delete Forward", "Edit", .Active},
	.Delete_Word_Back         = {"Delete Word Backward", "Edit", .Active},
	.Insert_Newline           = {"Insert Newline", "Edit", .Active},
	.Insert_Tab               = {"Insert Tab", "Edit", .Active},
	.Undo                     = {"Undo", "Edit", .Active},
	.Redo                     = {"Redo", "Edit", .Active},
	.Select_All               = {"Select All", "Edit", .Active},
	.Copy                     = {"Copy", "Edit", .Active},
	.Cut                      = {"Cut", "Edit", .Active},
	.Paste                    = {"Paste", "Edit", .Active},
	.Save                     = {"Save", "File", .Active},
	.Save_As                  = {"Save As…", "File", .Active},
	.Find_Open                = {"Find", "Search", .Active},
	.Replace_Open             = {"Replace", "Search", .Active},
	.Filter_Open              = {"Filter to Matching Lines", "Search", .Active},
	.Goto_Line                = {"Go to Line…", "Cursor", .Active},
	.Hide_Lines               = {title = "Hide Lines With This Text", category = "Search", target = .Menu},
	.Hide_Type                = {"Hide Lines With…", "Search", .Active},
	.Hide_Confirm             = {title = "Hide Lines: Confirm", category = "Search", target = .Menu},
	.Hide_Edit                = {title = "Hide Lines: Correct a Text", category = "Search", target = .Menu},
	.Hide_Remove              = {title = "Hide Lines: Show Again", category = "Search", target = .Menu},
	.Hide_Delete              = {title = "Hide Lines: Delete", category = "Search", target = .Menu},
	.Hide_List                = {title = "Hide Lines: All Texts", category = "Search", target = .Menu},
	.Hide_Clear               = {"Show All Hidden Lines Again", "Search", .Active},
	.Open_Link                = {"Open Link Under Cursor", "File", .Active},
	.Clear_Selection          = {"Clear Selection", "Cursor", .Active},
	.Move_Line_Up             = {"Move Line Up", "Edit", .Active},
	.Move_Line_Down           = {"Move Line Down", "Edit", .Active},
	.Block_Extend_Left        = {"Extend Column Selection Left", "Edit", .Active},
	.Block_Extend_Right       = {"Extend Column Selection Right", "Edit", .Active},
	.Block_Extend_Up          = {"Extend Column Selection Up", "Edit", .Active},
	.Block_Extend_Down        = {"Extend Column Selection Down", "Edit", .Active},
	// No "Toggle" verb: every one of these carries a check mark, which already
	// says it is a toggle, and the word cost seven characters of menu width on
	// three of the four longest rows.
	.Toggle_Wrap              = {"Word Wrap", "View", .Active},
	.Toggle_Field_Wrap        = {"Field Wrap", "View", .Active},
	.Toggle_Table            = {"Table View (CSV/TSV)", "View", .Active},
	.Toggle_Preview           = {"Markdown Preview / Split", "View", .Active},
	.Set_File_Type            = {"File Type…", "View", .Active},
	.Bookmark_Toggle          = {"Toggle Bookmark on This Line", "Cursor", .Active},
	.Bookmark_Cycle           = {"Go to Next Bookmark (Shift: Previous)", "Cursor", .Active},
	// The titles carry the two things a user would otherwise have to discover by
	// running the command on real data: the scope (selection, else the whole
	// file) and, for dedupe, that the match is exact -- `Foo` and `foo` are two
	// different lines, even though the SORT compares case-insensitively. The
	// palette shows the title and nothing else, so anything not in it is not said.
	// The parenthetical qualifiers these three used to carry -- "(selection, or
	// whole file)" twice and "(exact match, keeps the first)" -- were affordable
	// while the palette was their only route. They are not affordable as MENU rows:
	// dropdown_w sizes a panel from its widest label, and 53 characters of
	// "Remove Duplicate Lines (exact match, keeps the first)" made the Edit menu
	// wider than the whole menu bar. They also set the palette's width floor at
	// ~700px, which is why it is 720 against the UI design 7's 560.
	//
	// The behavior they described is not lost: it is in the project notes, and the case
	// that actually needs saying at the moment of choosing -- the 16 MB / 1,000,000
	// line refusal -- is what command_disabled_hint puts in the accelerator column.
	.Unwrap_Lines             = {"Unwrap Selected Lines", "Edit", .Active},
	.Reflow_Paragraph         = {"Reflow Paragraph at Wrap Column", "Edit", .Active},
	.Sort_Lines               = {"Sort Lines", "Edit", .Active},
	.Sort_Lines_Desc          = {"Sort Lines Descending", "Edit", .Active},
	.Remove_Duplicate_Lines   = {"Remove Duplicate Lines", "Edit", .Active},
	.Format_Document          = {"Format Document", "Edit", .Active},
	.Table_Sort_Asc           = {title = "Sort A to Z", category = "Table", target = .Menu},
	.Table_Sort_Desc          = {title = "Sort Z to A", category = "Table", target = .Menu},
	.Table_Sort_Then_Asc      = {title = "Then by A to Z", category = "Table", target = .Menu},
	.Table_Sort_Then_Desc     = {title = "Then by Z to A", category = "Table", target = .Menu},
	.Table_Sort_Remove        = {title = "Remove from Sort", category = "Table", target = .Menu},
	.Table_Sort_Clear         = {title = "Clear Sort", category = "Table", target = .Menu},
	.Table_First_Row_Is_Data  = {"First Row Is Data", "Table", .Active},
	.Table_Filter_Open        = {title = "Filter…", category = "Table", target = .Menu},
	.Table_Filter_Toggle      = {title = "Filter: Toggle Value", category = "Table", target = .Menu},
	.Table_Filter_All         = {title = "(Select All)", category = "Table", target = .Menu},
	.Table_Filter_Clear       = {title = "Clear Filter", category = "Table", target = .Menu},
	.Tab_Reveal               = {title = "Show in File Explorer", category = "Tab", target = .Menu},
	.Tab_Copy_Path            = {title = "Copy File Path", category = "Tab", target = .Menu},
	.Tab_Close_This           = {title = "Close Tab", category = "Tab", target = .Menu},
	.Tab_Close_Others         = {title = "Close Other Tabs", category = "Tab", target = .Menu},
	.Palette_Open             = {"Command Palette", "View", .Active},
	.Palette_Close            = {"Palette: Close", "View", .Active},
	.Palette_Confirm          = {"Palette: Confirm", "View", .Active},
	.Palette_Next             = {"Palette: Next", "View", .Active},
	.Palette_Prev             = {"Palette: Previous", "View", .Active},
	.Palette_Backspace        = {"Palette: Delete Backward", "View", .Active},
	.Tab_New                  = {"New Tab", "Tabs", .Active},
	.Tab_Open                 = {"Open File…", "Tabs", .Active},
	.Tab_Close                = {"Close Tab", "Tabs", .Active},
	.Tab_Next                 = {"Next Tab", "Tabs", .Active},
	.Tab_Prev                 = {"Previous Tab", "Tabs", .Active},
	.Exit                     = {"Exit", "File", .Active},
	.Reload                   = {"Reload from Disk", "File", .Active},
	.Enc_UTF8                 = {"Save as UTF-8", "Encoding", .Active},
	.Enc_UTF16LE              = {"Save as UTF-16 LE", "Encoding", .Active},
	.Enc_CP1252               = {"Save as Windows-1252", "Encoding", .Active},
	.Reopen_UTF8              = {"Reopen as UTF-8", "Encoding", .Active},
	.Reopen_UTF16LE           = {"Reopen as UTF-16 LE", "Encoding", .Active},
	.Reopen_CP1252            = {"Reopen as Windows-1252", "Encoding", .Active},
	.Eol_LF                   = {"Line Endings: LF (Unix)", "Encoding", .Active},
	.Eol_CRLF                 = {"Line Endings: CRLF (Windows)", "Encoding", .Active},
	.Menu_Close               = {"Menu: Close", "View", .Active},
	.Menu_Next                = {"Menu: Next", "View", .Active},
	.Menu_Prev                = {"Menu: Previous", "View", .Active},
	.Menu_Item_Next           = {"Menu: Next Item", "View", .Active},
	.Menu_Item_Prev           = {"Menu: Previous Item", "View", .Active},
	.Menu_Activate            = {"Menu: Activate Item", "View", .Active},
	.Menu_Search_Back         = {"Menu: Search Delete Backward", "View", .Active},
	.Settings_Open            = {"Settings", "View", .Active},
	.Settings_File_Edit       = {"Open Settings File", "View", .Active},
	.Theme_Edit               = {"Edit Current Theme…", "View", .Active},
	.Keys_Edit                = {"Edit Keybindings…", "View", .Active},
	.Rules_Edit               = {"Edit Color Rules…", "View", .Active},
	.Open_Logs_Folder         = {"Open Logs Folder", "View", .Active},
	.Open_Recovered_Folder    = {"Open Recovered Folder", "View", .Active},
	.Open_Themes_Folder       = {"Open Themes Folder", "View", .Active},
	.Open_Languages_Folder    = {"Open Languages Folder", "View", .Active},
	// The only command in the product that touches the network, and the title
	// says so. The user should not have to guess which row leaves the machine,
	// and the menu row and the palette entry both read from this one string.
	.Check_For_Updates        = {"Check for Updates (contacts GitHub)", "Help", .Active},
	// The download, too, says where it goes.
	.Update_Install           = {"Install Update (downloads from GitHub)", "Help", .Active},
	.Update_Restart           = {"Restart to Finish Update", "Help", .Active},
	.Install_Newtpad          = {"Install Newtpad on This PC", "Help", .Active},
	// The install offer's "Don't ask again". Not in the palette: it is an answer.
	.Install_Decline          = {"Don't Offer to Install", "Help", .Active},
	// The license (license.odin). Enter reads the clipboard; Buy opens the web page.
	.License_Enter            = {"Enter License Key (pastes from the clipboard)", "Help", .Active},
	.License_Remove           = {"Remove License Key", "Help", .Active},
	.License_Buy              = {"Buy a License (opens newtpad.com)", "Help", .Active},
	.Font_Open                = {"Font...", "Edit", .Active},
	.Zoom_In                  = {"Zoom In", "View", .Active},
	.Zoom_Out                 = {"Zoom Out", "View", .Active},
	.Zoom_Reset               = {"Reset Zoom", "View", .Active},
	.History_Open             = {"Undo History", "Edit", .Active},
	.History_Close            = {"History: Close", "Edit", .Active},
	.History_Next             = {"History: Next", "Edit", .Active},
	.History_Prev             = {"History: Previous", "Edit", .Active},
	.History_Jump             = {"History: Jump to State", "Edit", .Active},
	.Find_Close               = {"Close Find", "Search", .Active},
	.Find_Backspace           = {"Find: Delete Backward", "Search", .Active},
	.Field_Left               = {"Field: Caret Left", "Search", .Active},
	.Field_Right              = {"Field: Caret Right", "Search", .Active},
	.Field_Home               = {"Field: Caret to Start", "Search", .Active},
	.Field_End                = {"Field: Caret to End", "Search", .Active},
	.Field_Delete             = {"Field: Delete Forward", "Search", .Active},
	.Find_Paste               = {"Find: Paste", "Search", .Active},
	.Find_Confirm             = {"Find: Confirm", "Search", .Active},
	.Find_Step_Next           = {"Find: Next Match", "Search", .Active},
	.Find_Step_Prev           = {"Find: Previous Match", "Search", .Active},
	.Find_Field_Toggle        = {"Find: Toggle Field", "Search", .Active},
	.Find_Toggle_Regex        = {"Find: Regex", "Search", .Active},
	.Find_Toggle_Case         = {"Find: Match Case", "Search", .Active},
	.Find_Toggle_Word         = {"Find: Whole Word", "Search", .Active},
	.Find_Toggle_Filter       = {"Find: Toggle Filter View", "Search", .Active},
	.Find_Toggle_Replace_Mode = {"Find: Toggle Replace", "Search", .Active},
	// Plain names, not "Find: ..." -- these are the two things a user came to
	// the replace row to do, and they are what gets typed into the palette.
	.Find_Replace_One         = {"Replace Match", "Search", .Active},
	.Find_Replace_All         = {"Replace All", "Search", .Active},
	.Replace_Undo             = {"Undo the Replace", "Search", .Active},
	.Show_As_Text             = {"Show as Text", "Search", .Active},
	.Find_Filter_Page_Up      = {"Find: Filter Page Up", "Search", .Active},
	.Find_Filter_Page_Down    = {"Find: Filter Page Down", "Search", .Active},
	// The filter view's context menu shows this title (filter_ctx_items); it is
	// in no palette (command_in_palette) and Enter is its only chord.
	.Filter_Jump              = {"Go to Line in Document", "Search", .Active},
	.Filter_Focus_List        = {"Filter: Focus the List", "Search", .Active},
	.Filter_Focus_Field       = {"Filter: Focus the Query", "Search", .Active},
	.Context_Menu             = {"Context Menu", "View", .Active},
	.Md_Toggle_Task           = {"Toggle Task Checkbox", "Edit", .Active},
	.Open_Link_At             = {title = "Open Link", category = "File", target = .Menu},
	.Copy_Cell                = {title = "Copy Cell", category = "Table", target = .Menu},
	.Copy_Row                 = {title = "Copy Row", category = "Table", target = .Menu},
	.Table_Copy_Lost          = {title = "Copy the Text of the Cell", category = "Table", target = .Menu},
	.Table_Filter_To_Value    = {title = "Filter to This Value", category = "Table", target = .Menu},
	.Filter_Context_Toggle    = {"Show Context Lines", "Search", .Active},
	.Duplicate_Line           = {"Duplicate Line", "Edit", .Active},
	.Delete_Line              = {"Delete Line", "Edit", .Active},
	.Join_Lines               = {"Join Lines", "Edit", .Active},
	.Toggle_Line_Comment      = {"Toggle Line Comment", "Edit", .Active},
	.Upper_Case               = {"Upper Case", "Edit", .Active},
	.Lower_Case               = {"Lower Case", "Edit", .Active},
	.Title_Case               = {"Title Case", "Edit", .Active},
	.Trim_Trailing_Whitespace = {"Trim Trailing Whitespace", "Edit", .Active},
	.Select_Next_Occurrence   = {"Select Next Occurrence", "Search", .Active},
	.Reopen_Closed_Tab        = {"Reopen Closed Tab", "Tabs", .Active},
	.Open_Recent              = {"Open Recent…", "File", .Active},
	.Find_Toggle_All_Tabs     = {"Find: All Tabs", "Search", .Active},
	// .Menu: a submenu row, and the three rows that set a value from a submenu
	// (Markdown view, File type, Theme). Each needs the row it was picked from --
	// its payload -- so none of them has a meaning in the palette or keys.txt.
	.Menu_Sub                 = {title = "Menu: Open Submenu", category = "View", target = .Menu},
	.Menu_First               = {"Menu: First Item", "View", .Active},
	.Menu_Last                = {"Menu: Last Item", "View", .Active},
	.Md_View_Set              = {title = "Markdown View", category = "View", target = .Menu},
	.File_Type_Set            = {title = "File Type", category = "View", target = .Menu},
	.Theme_Set                = {title = "Theme", category = "View", target = .Menu},
	.Settings_Pick            = {title = "Settings: Choose", category = "View", target = .Menu},
	.Tab_Width_Set            = {title = "Tab Size", category = "View", target = .Menu},
	.Footer_Focus             = {"Focus the Status Bar", "View", .Active},
	.Footer_Prev              = {"Status Bar: Previous Item", "View", .Active},
	.Footer_Next              = {"Status Bar: Next Item", "View", .Active},
	.Footer_Activate          = {"Status Bar: Open Item", "View", .Active},
	.Footer_Leave             = {"Status Bar: Back to the Text", "View", .Active},
	.Region_Next              = {"Focus the Next Part of the Window", "View", .Active},
	.Region_Leave             = {"Focus: Back to the Text", "View", .Active},
	.Region_Item_Prev         = {"Focus: Previous Item", "View", .Active},
	.Region_Item_Next         = {"Focus: Next Item", "View", .Active},
	.Region_Activate          = {"Focus: Open Item", "View", .Active},
	.Html_Show_Remote_Images  = {"Show Images from the Internet", "View", .Active},
	.Block_Extend_Page_Up     = {"Extend Column Selection a Page Up", "Edit", .Active},
	.Block_Extend_Page_Down   = {"Extend Column Selection a Page Down", "Edit", .Active},
	.Stop_Following           = {"Stop Following the End of the File", "View", .Active},
	.All_Tabs_List            = {"Find in All Tabs", "Search", .Active},
	.List_Leave_Out           = {"List of All Tabs: Leave the Line Out", "Search", .Active},
	.List_Prev_Tab            = {"List of All Tabs: Previous Tab", "Search", .Active},
	.List_Next_Tab            = {"List of All Tabs: Next Tab", "Search", .Active},
	.Delete_Word_Fwd          = {"Delete Word Forward", "Edit", .Active},
	.Tab_1                    = {"Go to Tab 1", "Tabs", .Active},
	.Tab_2                    = {"Go to Tab 2", "Tabs", .Active},
	.Tab_3                    = {"Go to Tab 3", "Tabs", .Active},
	.Tab_4                    = {"Go to Tab 4", "Tabs", .Active},
	.Tab_5                    = {"Go to Tab 5", "Tabs", .Active},
	.Tab_6                    = {"Go to Tab 6", "Tabs", .Active},
	.Tab_7                    = {"Go to Tab 7", "Tabs", .Active},
	.Tab_8                    = {"Go to Tab 8", "Tabs", .Active},
	.Tab_Last                 = {"Go to Last Tab", "Tabs", .Active},
	.Insert_Time_Date         = {"Insert Time and Date", "Edit", .Active},
	.Menu_Mode                = {"Menu Bar", "View", .Active},
	.Toggle_Full_Screen       = {"Full Screen", "View", .Active},
	.Keyboard_Shortcuts       = {"Keyboard Shortcuts", "Help", .Active},
	.New_Window               = {"New Window", "File", .Active},
	.Wait_Save_Close          = {"Save and Close", "File", .Active},
	.Add_Caret_Above          = {"Add Caret Above", "Cursor", .Active},
	.Add_Caret_Below          = {"Add Caret Below", "Cursor", .Active},
	.Select_All_Occurrences   = {"Select All Occurrences", "Search", .Active},
	.Remove_Last_Caret        = {"Remove Last Caret", "Cursor", .Active},
}

// A default key binding. Matching uses (key, ctrl, alt) within a context. A
// command may have several bindings (e.g. Find_Close on Esc and Ctrl+F).
//
// THE SHIFT BIT. Until it existed shift was never part of a
// chord: a row answered with or without Shift, and the action read ev.shift
// (selection extend, search direction, Ctrl+Shift+Tab). A row WITH the bit
// answers only while Shift is held, and a chord with Shift held matches its own
// row FIRST -- so Ctrl+Shift+S is Save As beside Ctrl+S's Save (lookup_binding).
// A row WITHOUT the bit still answers with Shift held when no Shift row claims
// the chord, which is what keeps Shift+arrow, Shift+Tab, Ctrl+Shift+Tab,
// Shift+F3 and Ctrl+Shift+= working exactly as before -- except for the few
// commands in shift_fallback_refused, whose Shift chord means something else
// elsewhere. Six default rows set it since the owner's D13/D15 (2026-12-13), and
// keys.txt may name shift since D14.
Binding :: struct {
	key:   plat.Key,
	ctrl:  bool,
	alt:   bool,
	ctx:   Ctx,
	cmd:   Command_Id,
	shift: bool,
}

default_bindings := []Binding {
	// --- editor context ---   {key, ctrl, alt, ctx, cmd, shift}
	{.Left, false, false, .Editor, .Cursor_Left, false},
	{.Right, false, false, .Editor, .Cursor_Right, false},
	{.Up, false, false, .Editor, .Cursor_Up, false},
	{.Down, false, false, .Editor, .Cursor_Down, false},
	{.Home, false, false, .Editor, .Cursor_Home, false},
	{.End, false, false, .Editor, .Cursor_End, false},
	{.Left, true, false, .Editor, .Word_Left, false},
	{.Right, true, false, .Editor, .Word_Right, false},
	{.Page_Up, false, false, .Editor, .Page_Up, false},
	{.Page_Down, false, false, .Editor, .Page_Down, false},
	{.Backspace, false, false, .Editor, .Backspace, false},
	{.Backspace, true, false, .Editor, .Delete_Word_Back, false},
	{.Delete, false, false, .Editor, .Delete_Fwd, false},
	{.Enter, false, false, .Editor, .Insert_Newline, false},
	{.Tab, false, false, .Editor, .Insert_Tab, false},
	{.Home, true, false, .Editor, .Doc_Start, false}, // Ctrl+Home
	{.End, true, false, .Editor, .Doc_End, false}, // Ctrl+End
	{.Z, true, false, .Editor, .Undo, false},
	{.Y, true, false, .Editor, .Redo, false},
	{.A, true, false, .Editor, .Select_All, false},
	{.C, true, false, .Editor, .Copy, false},
	{.X, true, false, .Editor, .Cut, false},
	{.V, true, false, .Editor, .Paste, false},
	{.S, true, false, .Editor, .Save, false},
	{.F, true, false, .Editor, .Find_Open, false},
	{.F, true, false, .Editor, .All_Tabs_List, true}, // Ctrl+Shift+F
	// The keyboard's way to the context menu a right-click opens.
	{.Apps, false, false, .Editor, .Context_Menu, false},
	{.H, true, false, .Editor, .Replace_Open, false},
	{.L, true, false, .Editor, .Filter_Open, false}, // Ctrl+L opens find with the filter armed
	{.G, true, false, .Editor, .Goto_Line, false}, // Ctrl+G
	// The Shift chords.
	// Each was a Ctrl+Alt substitute until then, only because a Binding had no
	// Shift bit; the Ctrl+Alt rows are gone, not kept as second chords. A
	// keys.txt line still binds any chord to them (keymap.odin).
	{.S, true, false, .Editor, .Save_As, true}, // Ctrl+Shift+S (was Ctrl+Alt+S)
	// Redo's second chord, as in Sublime, VS Code and most of Windows. Ctrl+Y stays first, so the menus still teach it.
	{.Z, true, false, .Editor, .Redo, true}, // Ctrl+Shift+Z
	// VS Code's Shift+Alt+F, shown as Alt+Shift+F: command_chord writes the
	// modifiers in one order everywhere (Ctrl, Alt, Shift). Alt+F alone is still
	// the File menu's mnemonic (input.odin asks alt_char_claimed).
	{.F, false, true, .Editor, .Format_Document, true}, // was Ctrl+Alt+F
	// The two replace verbs, declared in .Editor and NOT in .Find, deliberately.
	// resolve_key falls the Find context back to the editor keymap for modified
	// chords (see its comment), so one row here binds the chord in both places --
	// and command_chord prefers an Editor row, so the palette, the menus and the
	// buttons on the replace row all teach the same string. Two rows would be two
	// chances to disagree. From the document (find shut) they open the replace
	// bar rather than doing nothing, which is the honest answer to "replace what?".
	{.Enter, true, false, .Editor, .Find_Replace_One, false}, // Ctrl+Enter
	{.Enter, true, true, .Editor, .Find_Replace_All, false}, // Ctrl+Alt+Enter
	{.Escape, false, false, .Editor, .Clear_Selection, false},
	{.Up, false, true, .Editor, .Move_Line_Up, false}, // Alt+Up (Alt+Shift+Up extends a column selection -- shift read in the action)
	{.Down, false, true, .Editor, .Move_Line_Down, false}, // Alt+Down (Alt+Shift+Down extends a column selection -- shift read in the action)
	// Alt+Left/Right were unbound before this feature. The chord itself
	// carries no shift bit (Binding has none -- shift is read by the
	// action), so a bare Alt+Left/Right lands on these same two rows; the
	// action must keep doing nothing without shift, exactly as the unbound
	// key did before this task.
	{.Left, false, true, .Editor, .Block_Extend_Left, false}, // Alt+Left / Alt+Shift+Left
	{.Right, false, true, .Editor, .Block_Extend_Right, false}, // Alt+Right / Alt+Shift+Right
	// With the Shift bit: Alt+Page Up without Shift stays free.
	{.Page_Up, false, true, .Editor, .Block_Extend_Page_Up, true},
	{.Page_Down, false, true, .Editor, .Block_Extend_Page_Down, true},
	{.Z, false, true, .Editor, .Toggle_Wrap, false}, // Alt+Z
	// Alt+Shift+Z beside Alt+Z: a row of its own, so the menu and the
	// palette can show it (spec is why it was never a shift read in the action).
	{.Z, false, true, .Editor, .Toggle_Field_Wrap, true}, // Alt+Shift+Z (was Ctrl+Alt+Z)
	{.T, true, false, .Editor, .Toggle_Table, false}, // Ctrl+T: CSV/TSV table view
	{.M, true, false, .Editor, .Toggle_Preview, false}, // Ctrl+M: markdown preview -> split -> off
	{.Plus, true, false, .Editor, .Zoom_In, false}, // Ctrl+= / Ctrl+numpad+
	{.Minus, true, false, .Editor, .Zoom_Out, false}, // Ctrl+- / Ctrl+numpad-
	{.Num0, true, false, .Editor, .Zoom_Reset, false}, // Ctrl+0
	{.P, true, false, .Editor, .Palette_Open, false}, // Ctrl+P
	{.Comma, true, false, .Editor, .Settings_Open, false}, // Ctrl+,
	{.F2, true, false, .Editor, .Bookmark_Toggle, false}, // Ctrl+F2
	{.F2, false, false, .Editor, .Bookmark_Cycle, false}, // F2 / Shift+F2 -- shift read in the action
	// --- palette context ---
	{.P, true, false, .Palette, .Palette_Close, false},
	{.Escape, false, false, .Palette, .Palette_Close, false},
	{.Enter, false, false, .Palette, .Palette_Confirm, false},
	{.Up, false, false, .Palette, .Palette_Prev, false},
	{.Down, false, false, .Palette, .Palette_Next, false},
	{.Backspace, false, false, .Palette, .Palette_Backspace, false},
	{.Left, false, false, .Palette, .Field_Left, false},
	{.Right, false, false, .Palette, .Field_Right, false},
	{.Home, false, false, .Palette, .Field_Home, false},
	{.End, false, false, .Palette, .Field_End, false},
	{.Delete, false, false, .Palette, .Field_Delete, false},
	{.N, true, false, .Editor, .Tab_New, false},
	{.O, true, false, .Editor, .Tab_Open, false},
	{.W, true, false, .Editor, .Tab_Close, false},
	{.Tab, true, false, .Editor, .Tab_Next, false}, // Ctrl+Tab (Shift -> previous, in the action)
	{.Page_Up, true, false, .Editor, .Tab_Prev, false},
	{.Page_Down, true, false, .Editor, .Tab_Next, false},
	// --- history context ---
	{.Escape, false, false, .History, .History_Close, false},
	{.Down, false, false, .History, .History_Next, false},
	{.Up, false, false, .History, .History_Prev, false},
	{.Enter, false, false, .History, .History_Jump, false},
	// --- menu context ---
	{.Escape, false, false, .Menu, .Menu_Close, false},
	{.Left, false, false, .Menu, .Menu_Prev, false},
	{.Right, false, false, .Menu, .Menu_Next, false},
	{.Down, false, false, .Menu, .Menu_Item_Next, false},
	{.Up, false, false, .Menu, .Menu_Item_Prev, false},
	{.Enter, false, false, .Menu, .Menu_Activate, false},
	{.Home, false, false, .Menu, .Menu_First, false},
	{.End, false, false, .Menu, .Menu_Last, false},
	// Backspace edits the filter dropdown's search box, and does nothing at all on
	// every other menu. It is a MENU command rather than a .Menu-context binding of
	// .Backspace because main.odin closes the menu on any non-menu chord -- binding
	// the editor's Backspace here would dismiss the dropdown and delete a character
	// from the document behind it, which is the shape of bug this whole context
	// system exists to prevent.
	{.Backspace, false, false, .Menu, .Menu_Search_Back, false},
	// --- find context ---
	// The Apps key opens the surface's context menu with the find bar up too.
	// Declared here rather than left to the Editor fallback, which .Find grants
	// only to MODIFIED chords; .Filter_List reaches it through .Find.
	{.Apps, false, false, .Find, .Context_Menu, false},
	{.Escape, false, false, .Find, .Find_Close, false},
	{.F, true, false, .Find, .Find_Open, false}, // switch to search view (leaves filter); Escape closes
	{.F, true, false, .Find, .All_Tabs_List, true},
	{.Backspace, false, false, .Find, .Find_Backspace, false},
	// The field's caret keys. Unmodified Left/Right/Home/End/Delete reached
	// nothing in .Find before (its editor fallback is modified chords only), so
	// these take no key from anyone. resolve_key keeps them OUT of .Filter_List,
	// whose arrows and Home/End belong to the list (is_field_cmd).
	{.Left, false, false, .Find, .Field_Left, false},
	{.Right, false, false, .Find, .Field_Right, false},
	{.Home, false, false, .Find, .Field_Home, false},
	{.End, false, false, .Find, .Field_End, false},
	{.Delete, false, false, .Find, .Field_Delete, false},
	// Ctrl+V belongs to the FIELD, not to the document behind it. Declared here
	// rather than left to resolve_key's editor fallback, which is what sent it to
	// .Paste; find_fallback_writes_doc now refuses that fallback as well, so this
	// row and that refusal are belt and braces for the same hole.
	{.V, true, false, .Find, .Find_Paste, false},
	{.Enter, false, false, .Find, .Find_Confirm, false},
	{.Tab, false, false, .Find, .Find_Field_Toggle, false},
	// All three toggles are Alt, matching VS Code: Alt+C case, Alt+W whole
	// word, Alt+R regex. Not Ctrl -- Ctrl+C, Ctrl+W and Ctrl+R already mean
	// copy, close-tab and (until this line) regex-via-a-different-chord, and a
	// find bar that stole any of them would be worse than the modes are
	// worth. Ctrl+R is retired outright, not left as a second way to toggle
	// regex: one chord per command, and the seeded keys.txt header only
	// documents alt+<letter> as the mnemonic-shadowing surprise, not this one.
	{.R, false, true, .Find, .Find_Toggle_Regex, false},
	{.C, false, true, .Find, .Find_Toggle_Case, false},
	{.W, false, true, .Find, .Find_Toggle_Word, false},
	// The filter view's context lines. X for conteXt: C, R and W are
	// taken, and Alt+X is no menu mnemonic (F/E/V/N/H).
	{.X, false, true, .Find, .Filter_Context_Toggle, false},
	{.L, true, false, .Find, .Find_Toggle_Filter, false},
	{.H, true, false, .Find, .Find_Toggle_Replace_Mode, false},
	{.Page_Up, false, false, .Find, .Find_Filter_Page_Up, false},
	{.Page_Down, false, false, .Find, .Find_Filter_Page_Down, false},
	// Down from the query field gives the list the keyboard (a no-op unless the
	// filter view is showing rows). Tab does too, via .Find_Field_Toggle's arm.
	{.Down, false, false, .Find, .Filter_Focus_List, false},
	// --- filter list context (fsel.focus) ---
	// Only what differs from .Find and .Editor; resolve_key falls through to
	// those for everything else (the arrows, Home/End, Ctrl+A, Ctrl+C...).
	{.Enter, false, false, .Filter_List, .Filter_Jump, false},
	// Esc ends the filter from here. From the field the same command first comes here
	// (.Find_Close's arm), so one press never ends a filter that has lines to go to.
	{.Escape, false, false, .Filter_List, .Find_Close, false},
	{.Tab, false, false, .Filter_List, .Find_Field_Toggle, false}, // on to the buttons; Shift+Tab back to the field
	// The page keys are the editor's own commands here, which filter_command
	// turns into a scroll of the list -- as they scroll the editor (doc_scroll
	// moves no caret either). Their own rows only so .Find's Find_Filter_Page_*
	// do not win the lookup first: the list routes what the editor routes.
	{.Page_Up, false, false, .Filter_List, .Page_Up, false},
	{.Page_Down, false, false, .Filter_List, .Page_Down, false},
	// Of the list of all tabs. In the filter of one tab they say what is so there.
	{.Delete, false, false, .Filter_List, .List_Leave_Out, false}, // Space too (frame_char)
	{.Up, true, false, .Filter_List, .List_Prev_Tab, false},
	{.Down, true, false, .Filter_List, .List_Next_Tab, false},
	// --- the project notes: line editing, select next, reopen (one block, last) ---
	// Sublime's and VS Code's Ctrl+Shift+D / Ctrl+Shift+K, and every browser's
	// Ctrl+Shift+T. They were Ctrl+Alt+D/K/T until the
	// Shift bit could express them. Ctrl+D (Duplicate in Notepad++) goes to
	// Select Next, as in Sublime and VS Code.
	{.D, true, false, .Editor, .Duplicate_Line, true}, // Ctrl+Shift+D
	{.K, true, false, .Editor, .Delete_Line, true}, // Ctrl+Shift+K
	{.J, true, false, .Editor, .Join_Lines, false}, // Ctrl+J
	{.Slash, true, false, .Editor, .Toggle_Line_Comment, false}, // Ctrl+/
	{.D, true, false, .Editor, .Select_Next_Occurrence, false}, // Ctrl+D
	// Several carets (carets_cmd.odin): VS Code's and Sublime's keys.
	{.Up, true, true, .Editor, .Add_Caret_Above, false}, // Ctrl+Alt+Up
	{.Down, true, true, .Editor, .Add_Caret_Below, false}, // Ctrl+Alt+Down
	{.U, true, false, .Editor, .Remove_Last_Caret, false}, // Ctrl+U
	{.L, true, false, .Editor, .Select_All_Occurrences, true}, // Ctrl+Shift+L
	{.Enter, false, true, .Find, .Select_All_Occurrences, false}, // Alt+Enter: every match
	{.T, true, false, .Editor, .Reopen_Closed_Tab, true}, // Ctrl+Shift+T
	// --- Find in All Tabs ---
	// Alt+A for All, beside Alt+C/W/R; A is no menu mnemonic (F/E/V/N/H).
	{.A, false, true, .Find, .Find_Toggle_All_Tabs, false},
	// F3 / Shift+F3 step from the bar (shift read in the action), the chord every
	// notepad uses; Enter / Shift+Enter still do.
	{.F3, false, false, .Find, .Find_Step_Next, false},
	// --- the footer ---
	// F6 takes the keyboard to the footer and back (spec's region cycle,
	// with the footer as the one region this batch adds).
	{.Escape, false, false, .Footer, .Footer_Leave, false},
	{.Left, false, false, .Footer, .Footer_Prev, false},
	{.Right, false, false, .Footer, .Footer_Next, false},
	{.Tab, false, false, .Footer, .Footer_Next, false}, // Shift+Tab goes back (shift read in the action)
	{.Enter, false, false, .Footer, .Footer_Activate, false},
	// --- focus regions ---
	// F6 walks title row -> editor -> find card -> band -> footer; Shift+F6 walks
	// back (shift read in the action, as F2 / Shift+F2). It was the footer's own
	// toggle from batch 5 until this batch. .Filter_List reaches the .Find row.
	{.F6, false, false, .Editor, .Region_Next, false},
	{.F6, false, false, .Find, .Region_Next, false},
	{.F6, false, false, .Footer, .Region_Next, false},
	{.F6, false, false, .Region, .Region_Next, false},
	{.Escape, false, false, .Region, .Region_Leave, false},
	{.Left, false, false, .Region, .Region_Item_Prev, false},
	{.Right, false, false, .Region, .Region_Item_Next, false},
	{.Tab, false, false, .Region, .Region_Item_Next, false}, // Shift+Tab goes back
	{.Enter, false, false, .Region, .Region_Activate, false},
	{.Delete, false, false, .Region, .Hide_Delete, false}, // on the label of a hidden text
	{.Delete, false, false, .Menu, .Hide_Delete, false}, // ...or its row in the list
	// --- the standard keys ---
	{.Delete, true, false, .Editor, .Delete_Word_Fwd, false}, // Ctrl+Del
	{.F3, false, false, .Editor, .Find_Step_Next, false}, // with the card closed: the last search again
	{.F5, false, false, .Editor, .Insert_Time_Date, false},
	{.N, true, false, .Editor, .New_Window, true}, // Ctrl+Shift+N
	// Ctrl+0 is the zoom, as in every program with one.
	{.Num1, true, false, .Editor, .Tab_1, false},
	{.Num2, true, false, .Editor, .Tab_2, false},
	{.Num3, true, false, .Editor, .Tab_3, false},
	{.Num4, true, false, .Editor, .Tab_4, false},
	{.Num5, true, false, .Editor, .Tab_5, false},
	{.Num6, true, false, .Editor, .Tab_6, false},
	{.Num7, true, false, .Editor, .Tab_7, false},
	{.Num8, true, false, .Editor, .Tab_8, false},
	{.Num9, true, false, .Editor, .Tab_Last, false},
	// Without Ctrl or Alt a key does not fall back to the editor's rows, so these three
	// have one where they must work.
	{.F1, false, false, .Editor, .Keyboard_Shortcuts, false},
	{.F1, false, false, .Find, .Keyboard_Shortcuts, false},
	{.F11, false, false, .Editor, .Toggle_Full_Screen, false},
	{.F11, false, false, .Find, .Toggle_Full_Screen, false},
	{.F10, false, false, .Editor, .Menu_Mode, false},
	{.F10, false, false, .Find, .Menu_Mode, false},
	{.F10, false, false, .Menu, .Menu_Mode, false},
	{.F10, false, false, .Footer, .Menu_Mode, false},
	{.F10, false, false, .Region, .Menu_Mode, false},
}

// Human-readable chord for a command, e.g. "Ctrl+S", or "" if unbound. The first
// Editor-context binding wins, since that is the one a user would press from the
// document. Used by the palette and the menu — the keymap is the only place that
// knows the shortcuts, so anything that teaches them has to read it from here
// rather than repeat them in a second table that can drift.
// A user overlay changes the answer, so this reads the overlay too. Without
// that, rebinding Save to Ctrl+J would leave every menu and palette row still
// teaching Ctrl+S — a shortcut that no longer works. The keymap being the only
// place that knows the shortcuts is exactly why this proc exists; consulting
// only half of the keymap would reintroduce the drift it was written to stop.
//
// Three sources, in this order, and EVERY candidate — default or overlay — has
// to answer the same question first: does this chord still resolve to this
// command? A row that teaches a chord which now runs something ELSE is worse
// than a row that teaches nothing, and a keys.txt can produce that from either
// side (a later duplicate line beats an earlier one, so an overlay row is no
// more self-evidently live than a default one).
//
//  1. THE DEFAULT EDITOR CHORD, IF IT STILL RESOLVES. The distinction that
//     matters is between a keys.txt line that ADDS a chord and one that
//     REPLACES it. `ctrl+k = Undo` leaves Ctrl+Z alone; the user asked for one
//     more way in, not for the one they already know to be un-taught, so the
//     menus keep saying Ctrl+Z. Unbinding Ctrl+Z, or giving it to Redo, makes
//     this test fail — and then, and only then, the overlay's chord is what
//     gets taught. "The overlay wins" alone would collapse the two cases.
//  2. THE OVERLAY'S OWN ROW, last-wins inside the file (the order
//     keymap_lookup resolves in). This is the answer for a rebind, and the
//     only answer a command with no default chord at all can have —
//     `ctrl+alt+o = Open_Link` is the whole reason the seed lists those.
//  3. ANY OTHER CONTEXT'S DEFAULT, so mode-local commands (the find toggles)
//     still teach their key instead of showing blank. Last, because an Editor
//     chord is the one a user would press from the document.
//
// All three are no-ops with no keys.txt: an empty overlay makes resolve_key the
// plain default lookup, and no two default_bindings rows share a (key, ctrl,
// alt, ctx) — keymaptest pins that — so nothing can fail its own guard.
@(optimization_mode = "favor_size")
command_chord :: proc(cmd: Command_Id, allocator := context.temp_allocator) -> string {
	if cmd == .None {return ""}
	fmt_chord :: proc(b: Binding, allocator: mem.Allocator) -> string {
		parts: [5]string
		n := 0
		if b.ctrl {parts[n] = "Ctrl+";n += 1}
		if b.alt {parts[n] = "Alt+";n += 1}
		if b.shift {parts[n] = "Shift+";n += 1}
		parts[n] = key_name(b.key)
		// DISPLAY ONLY, and it has to happen here rather than in key_names: the
		// key is unshifted on a US layout, so "Ctrl+=" is what the user actually
		// presses and what the UI design the design mockup shows -- but key_names is also
		// the keys.txt grammar, and keymap_parse splits a line on its first '='.
		// Renaming the key there would make `ctrl+= = Zoom_In` unparseable and
		// would silently break every keys.txt already spelling it "+".
		if b.key == .Plus {parts[n] = "="}
		n += 1
		return strings.concatenate(parts[:n], allocator)
	}
	for b in default_bindings {
		if b.cmd != cmd || b.ctx != .Editor {continue}
		if resolve_key(b.key, b.ctrl, b.alt, b.ctx, b.shift) != cmd {continue}
		return fmt_chord(b, allocator)
	}
	#reverse for e in g_keymap.entries {
		if e.cmd != cmd {continue}
		if resolve_key(e.key, e.ctrl, e.alt, e.ctx, e.shift) != cmd {continue}
		return fmt_chord(e, allocator)
	}
	for b in default_bindings {
		if b.cmd != cmd || b.ctx == .Editor {continue}
		if resolve_key(b.key, b.ctrl, b.alt, b.ctx, b.shift) != cmd {continue}
		return fmt_chord(b, allocator)
	}
	return ""
}

// Show a save failure. Silence here is a data-loss bug: the user believes the
// file was written, and in a release build (-subsystem:windows) stderr is gone.
//
// the UI design 13: "Errors take the whole bar in danger until dismissed -- Could not
// save: file is read-only. NOTHING IN THIS APP SHOULD EVER NEED A MODAL DIALOG."
// This proc was the modal that rule names: a failed save put up a message box
// that had to be clicked before anything else could happen.
//
// Since Hearth batch 7 (spec: "errors are not questions") a failed save is
// an Error notice with the actions that can help (save_error_actions). `app`
// is never nil on a real path (every save starts at command_dispatch, which has
// one); without one the failure goes to the log and stderr, never to a modal.
@(optimization_mode = "favor_size")
report_save :: proc(app: ^App, out: Save_Outcome, path: string, doc: ^Document) -> bool {
	if out.err == .None {
		fmt.printfln("Newtpad: saved %s", path)
		return true
	}
	if app == nil {
		base.log_error("save failed with no window to tell: %s", plat.write_error_text(out.err, path))
		fmt.eprintln(plat.write_error_text(out.err, path))
		return false
	}
	// In place of the card of an earlier try: it would go on showing the old reason, and
	// this one would wait behind it.
	save_error_clear(app, doc.gen)
	own := doc.path != "" && save_same_path(path, doc.path)
	acts, n := save_error_actions(out.err, own)
	id := Notice_Id.Save_Read_Only if out.err == .Read_Only else .Save_Failed
	notice_error(app, save_error_text(out, path, own), id, acts[:n], doc.gen)
	return false
}

// The card of a failed save of this tab goes: what it said is answered.
save_error_clear :: proc(app: ^App, gen: u64) {
	notice_clear_for(app, .Save_Failed, gen)
	notice_clear_for(app, .Save_Read_Only, gen)
}

// Save, after checking the document's encoding can actually hold its contents.
// Windows-1252 cannot represent an em-dash, a curly quote or an emoji, and
// encode_from_utf8 substituted '?' for each one and reported success -- so
// pasting modern text into a legacy file destroyed it silently. Returns true if
// the file was written.
//
// The lossy check collects the buffer, and so does the save, so a CP1252 file is
// collected twice. Acceptable while CP1252 means "small legacy file"; if that
// stops being true, have doc_save_err report the loss instead.
// Do two paths name the same file, as far as their spelling can tell? Case and
// separator insensitive (NTFS and ReFS are case-insensitive by default). Not
// a resolution of links or 8.3 names: it is save_same_file's no-I/O first step,
// and a "no" from it alone is not a "different file".
@(optimization_mode = "favor_size")
save_same_path :: #force_no_inline proc(a, b: string) -> bool {
	na, _ := strings.replace_all(a, "/", "\\", context.temp_allocator)
	nb, _ := strings.replace_all(b, "/", "\\", context.temp_allocator)
	return strings.equal_fold(na, nb)
}

Same_File :: enum u8 {
	Different,
	Same,
	Unknown, // identity could not be read: every caller treats it as Same
}

// Is `path` the document's own file, however it is spelled (an 8.3 name, a
// mapped drive for a UNC path, a junction, a hard link, \\?\, `..`)? Data safety
// spec: a Save As onto the tab's own file under another spelling skipped the
// changed-on-disk question, the damaged-original question and the pin settle.
// By FILE IDENTITY (volume serial + file ID). The order of the steps bounds the
// opens: 0 for the tab's own spelling, 1 for a new name or a target on another
// volume, 2 only when the target exists on the volume the tab's file was last
// seen on (or the tab's stamp has no ID).
@(optimization_mode = "favor_size")
save_same_file :: proc(doc: ^Document, path: string) -> Same_File {
	if doc.path == "" {return .Different}
	if save_same_path(path, doc.path) {return .Same}
	t, why := plat.file_identity_why(path)
	if why == .Not_Found {return .Different} // nothing there to overwrite
	if !t.ok || !plat.file_stamp_has_id(t) {return .Unknown}
	if plat.file_stamp_has_id(doc.disk_stamp) {
		// A rename-over stays on its volume, so another volume proves "another
		// file". The recorded ID alone cannot prove it on the same volume: another
		// program's atomic save gave the file at doc.path a new ID.
		if t.vol != doc.disk_stamp.vol {return .Different}
		if t.id == doc.disk_stamp.id {return .Same}
	}
	o, why2 := plat.file_identity_why(doc.path)
	if why2 == .Not_Found {return .Different} // the tab's file is gone; the target is another
	if !o.ok || !plat.file_stamp_has_id(o) {return .Unknown}
	return .Same if o.vol == t.vol && o.id == t.id else .Different
}

// Is the file on disk the version the user agreed to overwrite ("Save over
// it")? Mtime and size: the agreement was to what they were shown, and a file
// changed again since is a new question. A file that could not be stat'd when
// asked (`over_unreadable`) matches only while it still cannot be (`now_unreadable`):
// one that became readable in between is a new question, not a pass.
save_over_matches :: proc(over: plat.File_Stamp, over_unreadable: bool, now: plat.File_Stamp, now_unreadable: bool) -> bool {
	if now_unreadable {return over_unreadable}
	return over.ok && now.ok && over.mtime == now.mtime && over.size == now.size && plat.file_stamp_same_file(over, now)
}

// Does the file on disk hold exactly the bytes Newtpad last read or wrote? The
// byte witness (Document.disk_hash), for a stamp that changed. True ONLY when it
// can prove it: a witness, the same size, below FILE_SOURCE_THRESHOLD (a larger
// file is not read whole to compare), a read of exactly that many bytes, and an
// equal hash. Every other case is false, which asks: a guard whose unknown case
// is its unsafe case is not a guard. `path` is the file the save writes and
// `now` was taken from: the document's own, possibly under another spelling.
@(optimization_mode = "favor_size")
save_disk_same_bytes :: proc(doc: ^Document, now: plat.File_Stamp, path: string) -> bool {
	if !doc.disk_hash_ok || !now.ok {return false}
	if now.size != doc.disk_hash_size || now.size >= plat.FILE_SOURCE_THRESHOLD {return false}
	b, ok := plat.file_read_all(path, context.temp_allocator)
	if !ok || i64(len(b)) != doc.disk_hash_size {return false}
	return base.disk_hash_bytes(b) == doc.disk_hash
}

// What a save request came to. ASKED is the new one: the save
// needs the user's answer first (the original changed on disk, or the encoding
// would lose characters), a question is queued, and the save -- and whatever was
// to follow it, `after` -- continues in question_run when it is answered.
Save_Result :: enum u8 {
	Failed,
	Saved,
	Asked,
	Running, // it goes on beside the window, and lands in a later frame (save_run.odin)
}

// Save, after the three checks that may need a question, in this order: the
// original was damaged, the file changed on disk, the encoding would lose
// characters. The checks are STAGES: question_run re-enters with the ones already
// answered skipped (the changed-on-disk stage by Document.save_over instead of a
// flag), so each is asked at most once per save (and again only when what it
// asked about changed).
// The file a save replaces can be the original of ANOTHER tab: Save As over a large file
// that is open there and read in blocks. That tab's unsaved text needs its original, so
// it is secured first, as that tab's own save does (doc_save_before). When that cannot
// be done, nothing is written. A tab with nothing unsaved in it reads the new file.
@(optimization_mode = "favor_size")
save_secure_others :: proc(app: ^App, doc: ^Document, path: string) -> bool {
	if app == nil {return true}
	for o in app.docs {
		if o == nil || o == doc || doc_text_here(o) || o.src_damaged || o.recovered {continue}
		if !o.modified && len(o.redo) == 0 {continue}
		if save_same_file(o, path) == .Different || doc_pin_settle(o) || !o.modified {continue}
		app_error(app, fmt.tprintf("Could not save %s. Another tab has unsaved changes in that file, and there is no room to keep the original that they need. Save that tab first.", filepath.base(path)))
		return false
	}
	return true
}

// ...and after the save, that new file. Now and not when the watcher tells: this is
// Newtpad's own doing, and the next key can be in that tab.
save_reread_others :: proc(app: ^App, doc: ^Document, path: string) {
	for o in app.docs {
		if o == nil || o == doc || o.modified || doc_text_here(o) || save_same_file(o, path) == .Different {continue}
		// Not only Gone: a save into the file itself (doc_save_into) leaves the same file,
		// longer or not, with other bytes in it.
		if plat.file_source_look(o.fsrc) != .Same {doc_reload(o)}
	}
}

@(optimization_mode = "favor_size")
save_request :: proc(app: ^App, doc: ^Document, path: string, w: ^plat.Window, after := Save_After.None, skip_damaged := false, skip_lossy := false, over := Save_Over.No) -> Save_Result {
	if doc_unread(doc) {
		app_note(app, fmt.tprintf("Newtpad is still reading %s. Try again in a moment.", save_error_name(doc.path)))
		return .Failed
	}
	// An open grid cell is committed BEFORE anything reads the buffer: what is
	// written is what the user sees (table_edit_settle). Here rather than in the
	// .Save arm so Save As and the close prompt's Save get it too.
	// It stays open, and what the save wrote is its old value now.
	table_edit_flush(doc)
	doc.table_edit_flushed = 0
	// The file that this save writes, found once: everything below that looks at the
	// disk looks at `target.real`. A save that cannot start says so before it asks
	// anything.
	target := plat.save_target(path)
	if target.err != .None {
		report_save(app, {err = target.err, code = target.code}, path, doc)
		return .Failed
	}
	if store_backup_named(target.real) && store_backup_is(target.real) {
		notice_error(app, "Newtpad did not save here, because it writes its own backups over this file. Choose another folder.", .Save_Failed, {{"Save As…", .Save_As, ""}}, doc.gen)
		return .Failed
	}
	if res, taken := save_run_meets(app, doc, path, target.real, after); taken {return res}
	// Is the target the document's own file, however it is spelled? Asked once,
	// by file identity (save_same_file; data safety spec): a Save As dialog
	// hands back its own spelling, and an 8.3 name, a mapped drive, a junction or
	// a hard link passed a string compare as "another file". Unknown is Same:
	// the stages below decide whether to ask, and their unknown cases ask.
	own := save_same_file(doc, path)
	// The version that the save may replace. The write below can take long, so the save looks
	// again at its end, and for every way of writing (plat.commit_expect_holds).
	expect := plat.Commit_Expect{on = over != .Any}
	if own == .Different {
		// The person chose this file in the system's dialog a moment ago.
		expect.was, expect.why = plat.file_look(target.real)
		if (over == .That_One || over == .Dialog) && (expect.was.ok || expect.why != .Not_Found) && !save_over_matches(doc.save_over, doc.save_over_unreadable, expect.was, !expect.was.ok) {
			return save_moved(app, doc, path, target.real, w, false, after, skip_damaged, skip_lossy, over)
		}
	} else {
		expect.was, expect.why = doc.disk_stamp, .Not_Found
	}
	over := Save_Over.No if over == .Dialog else over // it was about this look
	// Another spelling of the same (or maybe the same) file: the question carries
	// the path the user picked, and "Save over it" writes there, not to doc.path.
	alias := own != .Different && !save_same_path(path, doc.path)
	question_target := path if alias else ""
	// The original changed on disk under unsaved edits before it was secured
	// (block-read spec section 4, src_damaged): writing back over it is asked, not
	// assumed. Save As to another file is not -- it overwrites nothing of theirs.
	if !skip_damaged && doc.src_damaged && own != .Different {
		if app == nil {return .Failed}
		// The document's own path does not travel (the answer reads it then); an
		// alias does.
		question_ask(app, Question{kind = .Save_Damaged, after = after, target = question_target}, doc)
		return .Asked
	}
	// Another program changed the file since Newtpad read or wrote it: writing over it is asked, not assumed. The watcher's disk_changed is
	// not enough on its own -- it polls about once a second, and a change inside
	// that window is not known to the tab at all, clean or dirty -- so the file is
	// stat'd NOW. Only a save onto the document's own file: Save As elsewhere
	// asked about its target in the system dialog. No skip flag: a "Save over it"
	// answer re-enters with save_over set, and this stage stats again. `over`: the
	// second such answer in one save is about whatever is there.
	if own != .Different {
		// A stat on the UI thread, beside the write to the same path that follows
		// (plat.file_stamp's list of such callers). WITH its failure class: only a
		// file that is NOT FOUND may be written back without a question.
		// Access denied, a pending delete or a share error is a file that may still
		// hold another program's bytes, and the unknown case is the one that asks.
		//
		// Through a link the file's identity is asked too: a link that names another
		// file since the open can show the size and the time of the first one. So can a file
		// that another program put in the place of this one, with the old time on it.
		now, why := plat.file_stamp_why(target.real)
		if now.ok && (target.link || plat.file_stamp_has_id(doc.disk_stamp)) {now, why = plat.file_look(target.real)}
		unreadable := !now.ok && why != .Not_Found
		if now.ok || unreadable {
			changed := unreadable || doc.disk_changed || !plat.commit_expect_holds(target.real, {true, doc.disk_stamp, .Not_Found})
			agreed := changed && save_over_matches(doc.save_over, doc.save_over_unreadable, now, unreadable)
			if agreed {expect.was, expect.why = doc.save_over, .Other}
			if changed && !agreed && over != .Any {
				if !unreadable && save_disk_same_bytes(doc, now, target.real) {
					// A new timestamp over the same bytes (a sync tool, a touch, a
					// save of identical text): nothing of theirs to lose.
					doc.disk_stamp = now
					doc.disk_changed = false
					expect.was = now
				} else {
					if app == nil {return .Failed}
					question_ask(app, Question{kind = .Save_Changed, after = after, stamp = now, unreadable = unreadable, target = question_target, over = over}, doc)
					return .Asked
				}
			}
		}
	}
	if !skip_lossy {
		if lost := doc_save_lost(doc); lost > 0 {
			if app == nil {return .Failed}
			// A Save As target travels whole (question_ask keeps a heap copy); the
			// document's own path does not travel at all.
			// So does what the file was that they chose there: it can change under the question.
			chosen := own == .Different && over == .No
			question_ask(app, Question{kind = .Lossy_Encoding, after = after, over = .Dialog if chosen else over, stamp = expect.was if chosen else {}, unreadable = chosen && !expect.was.ok && expect.why != .Not_Found, enc = doc.enc, lost = lost - int(doc_odd_lost(doc)), odd = doc_odd_lost(doc), target = path}, doc)
			return .Asked
		}
	}
	// The notice carries the tab it is about from the moment it is posted: its
	// actions run on that tab or on none (notice_press), never on whatever tab
	// happens to be active, and never on a card posted earlier.
	if !save_secure_others(app, doc, path) {return .Failed}
	if res, ran := save_run_start(app, doc, path, target, w, own != .Different, expect, over, after, skip_damaged, skip_lossy); ran {return res}
	out := doc_save_to(doc, path, target, app, expect)
	if out.err == .Target_Changed {return save_moved(app, doc, path, target.real, w, own != .Different, after, skip_damaged, skip_lossy, over)}
	return save_done(app, doc, path, out, after, w)
}

// Another program saved its own text into the file while Newtpad wrote. Nothing on the disk
// was touched, and the tab is unsaved. For the tab's own file the save begins again, and
// its look at the file asks, or finds the same bytes under a new time. A Save as over
// another file asks here: the person chose to replace what was there then.
SAVE_AGAIN_MAX :: 3
g_save_again: int // a save that goes on beside the window takes it along (Save_Run.tries)
@(optimization_mode = "favor_size")
save_moved :: proc(app: ^App, doc: ^Document, path, real: string, w: ^plat.Window, own: bool, after: Save_After, skip_damaged, skip_lossy: bool, over: Save_Over) -> Save_Result {
	over := Save_Over.No if over == .Dialog else over
	g_save_again += 1
	defer g_save_again -= 1
	// (A program that writes the same bytes again and again: at some time it is enough.)
	if app == nil || g_save_again > SAVE_AGAIN_MAX {return save_done(app, doc, path, {err = .Target_Changed}, .None, w)}
	if own {return save_request(app, doc, path, w, after, skip_damaged, skip_lossy, over)}
	now, why := plat.file_look(real)
	question_ask(app, Question{kind = .Save_Changed, after = after, stamp = now, unreadable = !now.ok && why != .Not_Found, target = path, over = over}, doc)
	return .Asked
}

// What follows a save, whichever way it went.
@(optimization_mode = "favor_size")
save_done :: proc(app: ^App, doc: ^Document, path: string, out: Save_Outcome, after: Save_After, w: ^plat.Window) -> Save_Result {
	saved := report_save(app, out, path, doc)
	if saved && app != nil {
		save_reread_others(app, doc, path)
		// The UI design 13: "Saved for 1.5s in success, then gone. No toast, no dialog,
		// no sound." A save that succeeds currently says nothing at all, so the
		// only confirmation is the asterisk disappearing from a tab you may not be
		// looking at. app_note already owns the transient-message lifetime.
		// (The person can be in another tab by the end of a long save.)
		if doc == app_active(app) {app_note(app, "Saved", .Success)} else {app_note_program(app, fmt.tprintf("%s is saved.", save_error_name(path)))}
		// Saving the active theme's own file re-applies it -- this is the loop
		// that makes tuning a theme possible without a rebuild. `path`, not
		// doc.path: doc_save_err frees and reallocates doc.path.
		theme_reapply_if_active(app, path)
		// Same loop for the keymap: saving keys.txt re-reads it, so a binding can
		// be tried without restarting. All three are called unconditionally and
		// each checks the path itself.
		keymap_reload_if_active(app, path)
		// And for the color rules: saving rules.txt recolors the next frame.
		rules_reload_if_active(app, path)
		// And for language definitions: saving a .lang in the languages folder
		// reloads every definition and recolors every open tab (langs.odin).
		langs_reload_if_active(app, path)
		// And settings.txt, opened from Settings ▸ Advanced.
		settings_reload_if_active(app, path)
		// A save that failed earlier and now went through: its error is answered.
		save_error_clear(app, doc.gen)
	}
	if !saved {return .Failed}
	// The close prompt's Save: the tab closes only once its text is on disk.
	if save_closes_tab(after) && app != nil {
		for d, i in app.docs {
			if d == doc {
				close_now(app, i, w)
				break
			}
		}
	}
	return .Saved
}

// How large a file may be and still be re-decoded under a forced encoding.
//
// Reopening as anything but UTF-8 transcodes, and doc_open's transcode branch
// materializes the whole file on the UI thread: a private copy of the bytes,
// then decode_to_utf8 into a second allocation. Above
// plat.FILE_SOURCE_THRESHOLD (16 MB) the file is read in blocks precisely so that none of
// that happens at open time, and one menu click would undo it -- on a 500 MB log
// that is a multi-second freeze on the "opens multi-GB files" property, and if
// the allocation fails the document comes back EMPTY, which a following Ctrl+S
// then writes over the user's file.
//
// So it refuses above a cap, the same shape as a column edit refusing past
// BLOCK_EDIT_MAX_LINES: a refusal that changes nothing beats a partial result.
// 64 MB is four times the file-source threshold. Below 16 MB the bytes were copied into
// private memory at open time anyway, so a transcode there adds nothing new in
// kind; between 16 and 64 MB sits the band of large-but-ordinary logs and dumps
// where a mis-detected encoding is still worth correcting and the cost is a
// tenth of a second. 64 MB bounds the transient allocation at roughly 3x that.
//
// A variable, not a constant, only so enctest can lower it and prove the refusal
// without carrying a 64 MB fixture. Nothing in the product writes it.
REOPEN_TRANSCODE_MAX_BYTES :: i64(64 * 1024 * 1024)
reopen_transcode_max_bytes := REOPEN_TRANSCODE_MAX_BYTES

// Re-read the file under `enc`. Confirms first when there are unsaved changes:
// this discards the buffer, and a menu row that silently destroys work is worse
// than no row. A failed read leaves the document exactly as it was -- doc_open
// fails before doc_reload_forced touches anything.
//
// `confirmed` is the question's answer coming back (question_run): the cap checks
// run AGAIN -- the file may have grown while the question showed -- and the
// question is not asked twice.
@(optimization_mode = "favor_size")
reopen_with_encoding :: proc(app: ^App, doc: ^Document, w: ^plat.Window, enc: base.Encoding, confirmed := false) {
	if doc == nil || doc.path == "" || save_run_busy(app, doc) {return}
	// Before the confirm, not after: refusing is not a decision the user should
	// be asked to discard unsaved work for first. Only the transcoding rows are
	// capped -- doc_open takes the private copy only when the resolved encoding
	// is not UTF-8, so Reopen as UTF-8 keeps the file source and costs nothing extra
	// however large the file is.
	//
	// Stat NOW rather than reading doc.disk_stamp.size, which is what this used
	// to do and what made the cap fail OPEN on exactly the two cases it exists
	// for: the stamp is 0 when the last stat failed (a dropped share), and it is
	// stale on a restored dirty tab, which carries the size the session recorded
	// -- so a file that grew to 500 MB while Newtpad was closed reported its old
	// size and the cap waved the transcode through. The size that matters is the
	// size doc_open is about to read, and that is only knowable now.
	//
	// A failed stat REFUSES. Being wrong in that direction costs a menu row that
	// does nothing and says why; being wrong in the other costs the multi-second
	// UI freeze the cap exists to prevent, on a file we could not even measure.
	// A guard whose unknown case is its unsafe case is not a guard.
	//
	// The stat is synchronous on the UI thread and can block for the redirector
	// timeout on a dropped share (see plat.file_stamp), so the order below is
	// load-bearing and an earlier version of this comment had it wrong: refusing
	// is NOT "strictly less blocking than proceeding" in every branch.
	//
	// The recorded stamp gets to REFUSE for free -- if what we last saw was
	// already over the cap, or could not be measured at all, the answer cannot
	// change in the safe direction and the old code refused it with zero
	// syscalls. Blocking for thirty seconds only to print the same message would
	// be a regression introduced by the fix.
	//
	// The stamp does not get to APPROVE: that is the whole bug (below). So the
	// stat runs exactly on the branch where the reopen it gates was about to open
	// and read the same path -- one timeout instead of one, never a new one on a
	// path that was going to stay untouched.
	//
	// A not-ok stamp does not wedge the rows shut either: the watcher re-stats
	// every open file from its worker thread and publishes the result
	// (main.odin), so a share that comes back clears the stamp within a poll
	// without the UI thread blocking at all.
	if enc != .UTF8 {
		ok, size := doc.disk_stamp.ok, doc.disk_stamp.size
		if ok && size <= reopen_transcode_max_bytes {
			st := plat.file_stamp(doc.path)
			ok, size = st.ok, st.size
		}
		if !ok {
			app_note(app, "Could not reopen with that encoding. The size of the file could not be read.")
			return
		}
		if size > reopen_transcode_max_bytes {
			app_note(
				app,
				fmt.tprintf(
					"Could not reopen with that encoding. The file is over the %d MB limit for this.",
					reopen_transcode_max_bytes / (1024 * 1024),
				),
			)
			return
		}
	}
	// The reopen discards the buffer, and the confirm below is keyed on `modified`:
	// an open cell's text has to be IN the buffer for the user to be asked about it.
	table_edit_settle(doc)
	if doc.modified && !confirmed {
		question_ask(app, Question{kind = .Reopen_Encoding, enc = enc}, doc)
		return
	}
	if !reload_discarding(app, doc, enc) {
		app_error(app, fmt.tprintf("Could not reopen %s. The file could not be read.", doc_display_name(doc)))
		return
	}
	app_note(app, fmt.tprintf("Reopened as %s.", enc_name(enc)))
}

// Does closing `d` need the save prompt? An open grid cell is committed FIRST: its
// typed text is unsaved work, and on a clean tab it was the ONLY unsaved work -- so
// the tab closed without a prompt and the text went with it (table_edit_settle).
// Its own procedure so csvedittest can reach the decision.
close_needs_prompt :: proc(d: ^Document) -> bool {
	table_edit_flush(d)
	return doc_unsaved(d)
}

// Close a tab, asking to save first if it has unsaved changes. Since Hearth batch
// 7 the asking is the question queue's: a dirty tab queues a Close_Tab question
// and this returns with the tab still open; the answer closes it (or saves and
// then closes it, or does nothing) in question_run. A second request for the same
// tab while its question is queued queues nothing. A Save canceled in the file
// dialog or a save that fails keeps the tab (save_request).
@(optimization_mode = "favor_size")
request_close_tab :: proc(app: ^App, slot: int, w: ^plat.Window) {
	if slot < 0 || slot >= len(app.docs) || app.docs[slot] == nil {
		return
	}
	d := app.docs[slot]
	needs := close_needs_prompt(d)
	if save_run_close_tab(d) {return}
	// The file was replaced and the open cell could not be written. The tab stays, and the
	// card with its text shows (table_lost_tick).
	if table_lost_due() {return}
	if needs {
		question_ask(app, Question{kind = .Close_Tab}, d)
		return
	}
	close_now(app, slot, w)
}

// --- closing the window ----------------------------------
//
// THE ONE GATE for every close that a person starts: the X, Alt+F4, File > Exit,
// the taskbar, "Restart now", and a sign-out that waited. main.odin asks it at the
// one place where the frame loop ends for Window.should_close. Returns true when the
// window stays open: it asked, or a file waits to be opened; false, and it closes.
//
// Every unsaved text is put where the next start shows it (session_keep). A tab
// whose text cannot be kept gets the ordinary close question, in tab order, all of
// them queued at once. After the last answer the gate runs again
// (window_close_settle), because the text can have changed; it lets the window go
// when nothing is left to ask. "Close without saving" is only a note until then
// (Close_Mark): the gate throws those texts away as its last step. So it ends for
// every answer: a Save leaves nothing unsaved, a note is not asked about again while
// it holds, and a Cancel, or a save that did not happen, ends the close and drops
// the notes (window_close_stop).
//
// Not through here, each because nobody can answer: a graphics device lost for good
// (main.odin) and the forced end of a session (on_end_session) call session_keep
// themselves; a crash writes the journal (emergency.odin); a killed process has its
// last autosave.
window_close_request :: proc(app: ^App, w: ^plat.Window, owns, can_sweep: bool) -> bool {
	// The tab the user was on: the questions bring others to the front, and the next
	// start opens where they were. Before the drop, which ends an earlier round.
	if !app.closing {
		d := app_active(app)
		app.close_from = d.gen if d != nil else 0
	}
	// A question that is up, of an earlier round or of its own, takes its safe
	// answer: the close asks what is still open now.
	question_drop_all(app)
	app_settle_cell_edits(app)
	// An open cell could not be written: its text is shown first (table_lost_tick).
	if (table_lost_due() || save_run_close_window(app)) && !w.destroyed {
		w.should_close = false
		return true
	}
	// The window itself is gone (WM_DESTROY): no question can be seen or answered, and
	// a note whose close did not end is no answer.
	if w.destroyed {
		session_keep(app, owns, can_sweep, forced = true)
		license_close(app)
		return false
	}
	// A noted tab is unsaved work like any other here: only its question is left out.
	for r in session_keep(app, owns, can_sweep) {
		if d := app.docs[r.slot]; !window_close_marked(app, d) {
			question_ask(app, Question{kind = .Close_Tab, closing = true, why = r.why}, d)
		}
	}
	// THE OTHER REASON TO ASK: Git, or another program, waits for the file and reads it when
	// this window is gone. A text that is only kept for the next start would come too late, and
	// the caller would go on with the old one.
	for d in app.docs {
		if d != nil && d.waited > 0 && doc_unsaved(d) && !window_close_marked(app, d) {question_ask(app, Question{kind = .Close_Tab, closing = true}, d)}
	}
	if !question_active(app) {
		// A file that another launch handed over while a question showed (main.odin
		// holds it back then). That launch is gone, so nobody else opens it: the close
		// ends here, before anything is thrown away, and the file opens in the next
		// frame. The user asked for it after they asked to close.
		if w.open_count > 0 {
			if plat.exit_restart_waits() {app_note_program(app, "Newtpad did not restart, because a file was opened. Restart again when you are ready.")}
			window_close_stop(app, app.active)
			w.should_close = false
			return true
		}
		waits_window_closes(app) // each of them is saved, or its loss was chosen
		window_close_discard(app)
		if app.closing {
			for d, i in app.docs {if d != nil && d.gen == app.close_from {app_activate(app, i)}}
			app.closing = false
		}
		license_close(app)
		return false
	}
	app.closing = true
	w.should_close = false
	plat.window_ask_attention(w)
	return true
}

// Once per frame, after the questions: every one of a close is answered, so the
// close goes on, through the gate again. And what a sign-out would be told now.
window_close_settle :: proc(app: ^App, w: ^plat.Window, owns: bool) {
	waits_frame(app, w)
	w.end_session_block = session_risk_known(app, owns)
	if app.closing && !question_active(app) && !save_run_any() {w.should_close = true}
}

// The close ends here and the window stays open, at the tab in `slot`: Cancel, or a
// Save that failed or was canceled. The questions behind it are not asked, the notes
// go (each of those tabs is as it was before the close), and "Restart now" is off, or
// the next ordinary close would start Newtpad again.
@(optimization_mode = "favor_size")
window_close_stop :: #force_no_inline proc(app: ^App, slot: int) {
	app.closing = false
	clear(&app.close_marks)
	question_drop_all(app)
	plat.exit_restart_disarm()
	app_activate(app, slot)
}

// "Close without saving" while the window closes: a note, and nothing else, until the
// window really goes. The text, its undo history and its backup stay, and everything
// but the gate goes on seeing unsaved work: the autosave, the crash journal, a
// sign-out. The note is about the tab as the user saw it: its text, and what was known
// about its file. When one of them changes, the note no longer fits, and the gate asks
// about the tab again.
Close_Mark :: struct {
	gen, revision, epoch: u64,
	length:               int,
	gone, changed:        bool, // Document.disk_gone, Document.disk_changed
}

@(private = "file")
close_mark_of :: proc(d: ^Document) -> Close_Mark {
	return {d.gen, d.revision, d.offset_epoch, d.pt.length, d.disk_gone, d.disk_changed}
}

@(optimization_mode = "favor_size")
window_close_mark :: proc(app: ^App, d: ^Document) {append(&app.close_marks, close_mark_of(d))}

@(private = "file")
window_close_marked :: proc(app: ^App, d: ^Document) -> bool {
	now := close_mark_of(d)
	for m in app.close_marks {if m == now {return true}}
	return false
}

// The window goes: throw away what the notes say, all of it now. A tab with a file is
// read again from disk, so that it is in the next start's session as a clean tab; an
// untitled one closes, and so does one whose file is gone or cannot be read. The read
// blocks as any Reload does: a file of 16 MB or more on a local disk is only opened,
// not read (block reads); a smaller one, or one on a network share, is read whole.
//
// By gen, one tab at a time: closing the last one opens a fresh tab, and the slots move.
@(private = "file")
window_close_discard :: proc(app: ^App) {
	for m in app.close_marks {
		for d, slot in app.docs {
			if d == nil || d.gen != m.gen {continue}
			// Changed since, and kept: no answer for this text. Or saved: a tab asked about
			// again after its file changed is what the old note saw once it is saved over it.
			if close_mark_of(d) != m || !doc_unsaved(d) {break}
			if d.path != "" && !d.disk_gone && reload_discarding(app, d) && !doc_unsaved(d) {break}
			close_now(app, slot)
			break
		}
	}
	clear(&app.close_marks)
}

// Read the tab's file again at the user's word, `force_enc` as in doc_reload_forced.
// The tab's copy in the Recovered folder (an earlier close that was canceled can have
// put it there, recovered_keep) goes with the text, or the next start would bring back
// what was thrown away. Only after the read worked: until then the tab still has the
// text, and that file can be its only copy on disk.
@(optimization_mode = "favor_size")
reload_discarding :: proc(app: ^App, d: ^Document, force_enc: Maybe(base.Encoding) = nil) -> bool {
	file, stamp := strings.clone(d.recovered_file, context.temp_allocator), d.recovered_stamp
	backup := d.backup_slot
	if !doc_reload_forced(d, force_enc) {return false}
	backup_drop(backup)
	if file != "" {
		d.recovered_file, d.recovered_stamp = strings.clone(file), stamp // the reload let go of it
		recovered_release(app, d)
	}
	half_saved_let_go(d)
	half_saved_open_say(app, d)
	return true
}

// The user overlay (keys.txt, see keymap.odin) is consulted FIRST; only a chord
// it does not mention falls through to default_bindings. The second return
// value is load-bearing: an overlay entry whose command is .None means the user
// unbound the chord, and returning .None *without* consulting the defaults is
// the only way that can work.
//
// keymap_lookup answers only for .Editor, so every other context reaches the
// defaults untouched by design (keymap.odin, rule 1).
//
// THE SHIFT ORDER (owner decision D13, 2026-12-13; see Binding):
//   1. the chord exactly as pressed, Shift included -- the overlay's line for it,
//      then a default row. So Ctrl+Shift+K is Delete Line even when keys.txt
//      rebinds Ctrl+K, and `ctrl+shift+s =` in keys.txt unbinds Save As rather
//      than letting Ctrl+Shift+S fall to Save.
//   2. only with Shift held and nothing in step 1: the same chord WITHOUT Shift,
//      the overlay's then the defaults' -- every row answered that way before
//      the bit existed, and the action reads ev.shift (Shift+arrow, Shift+Tab,
//      Ctrl+Shift+Tab, Shift+F3, Alt+Shift+Up). Unless that command is one whose
//      Shift chord means something else (shift_fallback_refused): then nothing.
// A row with the bit never answers without Shift.
@(private = "file")
@(optimization_mode = "favor_size")
lookup_binding :: proc(key: plat.Key, ctrl, alt: bool, ctx: Ctx, shift := false) -> Command_Id {
	if cmd, found := keymap_lookup(key, ctrl, alt, ctx, shift); found {
		return cmd
	}
	for b in default_bindings {
		if b.shift == shift && b.key == key && b.ctrl == ctrl && b.alt == alt && b.ctx == ctx {
			return b.cmd
		}
	}
	if !shift {return .None}
	cmd, found := keymap_lookup(key, ctrl, alt, ctx, false)
	if !found {
		for b in default_bindings {
			if !b.shift && b.key == key && b.ctrl == ctrl && b.alt == alt && b.ctx == ctx {
				cmd, found = b.cmd, true
				break
			}
		}
	}
	if !found || shift_fallback_refused(cmd) {return .None}
	return cmd
}

// Commands a Shift chord must NOT reach by falling back to their Shift-less row
// (lookup_binding, step 2), because the Shift chord means something else in the
// editors people know, and running this command instead would surprise them:
//   Undo  Ctrl+Shift+Z is Redo in Sublime, VS Code and most of Windows. Falling
//         back made it UNDO -- the opposite of what was asked. It is Redo's own
//         row since the owner's Q01 (2026-12-13), so today this never triggers;
//         listed so that if that row ever goes, Ctrl+Shift+Z does nothing
//         rather than undo.
//   Save  Ctrl+Shift+S is Save As (its own row since D15, so today this never
//         triggers). Listed so that if that row ever goes, Ctrl+Shift+S does
//         nothing instead of a plain Save over the file the user meant to save
//         under a new name -- the owner's "never Save" rule, held by the code.
// Every other row keeps answering with Shift held, as before the Shift bit.
shift_fallback_refused :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Undo, .Save:
		return true
	}
	return false
}

// Is an Alt+<letter> character (WM_SYSCHAR) already a key binding, so the menu
// mnemonics (input.odin) must leave it alone? With the Shift it was typed with:
// Shift+Alt+F is Format Document (D15), and the File menu must not ALSO open on it. A
// plain Alt+F still opens the File menu.
alt_char_claimed :: proc(k: plat.Key, shift: bool) -> bool {
	return resolve_key(k, false, true, .Editor) != .None || (shift && resolve_key(k, false, true, .Editor, true) != .None)
}

// May a chord the FIND context did not claim reach the editor keymap? Composed
// from command_mutates_doc rather than listing the buffer writers again, so the
// six chords of the Ctrl+V report are refused as a class rather than one at a
// time.
//
// BE PRECISE ABOUT WHICH CLASS. command_mutates_doc is the TABLE-VIEW READ-ONLY
// predicate -- "commands table view and Markdown Preview must block" -- and that
// set overlaps the buffer writers without being them. A writer added to it is
// refused here for free; a writer that has no reason to be on it is not, and two
// already exist: Ctrl+T (.Toggle_Table) and Ctrl+M (.Toggle_Preview) both reach a
// doc_replace_range through table_edit_commit (the .Toggle_Table arm below, and
// leave_table_view). Neither is on the predicate, so neither is refused here.
//
// That is benign and is left alone deliberately: what those two commit is the
// user's own cell text into the cell the user typed it in, which is the intended
// semantics of leaving the view, not a write behind an invisible caret. But it
// means this proc guarantees "no command table view blocks falls through", NOT
// "no command that writes the buffer falls through". Anyone adding a writer has to
// think about this proc; the composition does not do it for them.
//
// The two replace verbs are the exception, and they are the reason this is a
// predicate rather than `!command_mutates_doc`. Ctrl+Enter / Ctrl+Alt+Enter are
// declared in .Editor and NOT in .Find deliberately (see default_bindings), so
// the fallback is the ONLY way they reach the replace row -- the surface whose
// whole purpose is running them. Refusing them here would take Replace Match and
// Replace All off the keyboard everywhere they are meant to be pressed.
//
// They are also the safe exception rather than a hole: replace_dispatch writes
// through find_replace_current / find_replace_all, which act on the query's
// matches, and the .Find_Confirm arm carries its own doc_read_only_view refusal.
// Neither writes at doc.cursor, which is the invisible caret this refusal exists
// to keep out of reach.
@(private = "file")
find_fallback_writes_doc :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Find_Replace_One, .Find_Replace_All:
		return false
	// Not the text's Undo from here: the last ACTION, which can be letters in the field
	// or the replace that was just made (find_undo_run, ahead of every other arm).
	case .Undo, .Redo:
		return false
	}
	return command_mutates_doc(cmd)
}

// Map a key press to a command within the active context (shift ignored here; the
// action reads it). First matching binding wins; a user overlay would prepend.
//
// Find falls back to the editor keymap for *modified* chords only. Without the
// fallback, opening the find bar killed every global chord — Ctrl+S, Ctrl+P,
// Ctrl+A, Ctrl+C, Ctrl+Z, Ctrl+N all resolved to nothing, which is what made
// Ctrl+A and Ctrl+P look broken. The ctrl/alt restriction is the important half:
// an unmodified fallback would send plain Delete to Delete_Fwd and the arrows to
// the caret, so typing a query would quietly edit and navigate the document.
// Unmodified keys stay owned by the mode.
//
// The palette does not fall back at all: it is a text field first, and every
// printable key belongs to its query.
// The chrome text fields' caret keys (Field_*). The filter list must not take
// them from .Find: there the arrows and Home/End move the list's caret.
is_field_cmd :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Field_Left, .Field_Right, .Field_Home, .Field_End, .Field_Delete:
		return true
	}
	return false
}

@(optimization_mode = "favor_size")
resolve_key :: #force_no_inline proc(key: plat.Key, ctrl, alt: bool, ctx: Ctx, shift := false) -> Command_Id {
	if cmd := lookup_binding(key, ctrl, alt, ctx, shift); cmd != .None {
		return cmd
	}
	// The menu falls back for the same reason find does — a global chord should
	// not die because a dropdown happens to be open. The palette is the one true
	// exception, being a text field.
	//
	// The find bar is a text field too, and the fallback above gave it every
	// MODIFIED editor chord including the ones that write to the buffer. That is
	// the whole of the Ctrl+V report and it was never only
	// about paste: with the query focused, Ctrl+X cut the document's selection,
	// Ctrl+Z/Ctrl+Y undid and redid the document, Ctrl+Backspace deleted a word
	// behind an invisible caret and Alt+Up/Down moved document lines -- all of
	// them under a bar whose viewport takes no keystrokes, so nothing typed there
	// could be taken back without closing the bar first. Refuse the fallback for
	// the writers; the reads (Ctrl+S, Ctrl+P, Ctrl+A, Ctrl+C, the tab chords) are
	// exactly why the fallback exists and are untouched.
	//
	// The menu is deliberately NOT covered: it is a dropdown, not a field, the
	// document behind it is still the focused surface, and is_menu_cmd's caller
	// closes the menu before the command runs.
	if ctx == .Find && (ctrl || alt) {
		cmd := lookup_binding(key, ctrl, alt, .Editor, shift)
		if find_fallback_writes_doc(cmd) {return .None}
		return cmd
	}
	// The filter list: its own rows above, then the
	// find bar's (Backspace edits the query, Ctrl+L/Alt+C toggle, Esc is its own
	// row), then the EDITOR's for every modifier -- unmodified included, which is
	// the difference from .Find: the list is a read-only editor, so the arrows,
	// Home/End and Page keys belong to it. The writers are refused exactly as in
	// .Find, so Delete and Ctrl+Z reach nothing. Going through .Editor is also
	// what gives a keys.txt overlay (which binds .Editor only) to the list.
	// Down is the field's way INTO the list; from the list it is a caret move.
	if ctx == .Filter_List {
		if cmd := lookup_binding(key, ctrl, alt, .Find, shift); cmd != .None && cmd != .Filter_Focus_List && !is_field_cmd(cmd) {return cmd}
		cmd := lookup_binding(key, ctrl, alt, .Editor, shift)
		if find_fallback_writes_doc(cmd) {return .None}
		return cmd
	}
	if ctx == .Menu && (ctrl || alt) {
		return lookup_binding(key, ctrl, alt, .Editor, shift)
	}
	// The footer is not a field: a modified chord (Ctrl+S, Ctrl+Tab) still works
	// from it, and the unmodified keys it does not use reach nothing.
	if (ctx == .Footer || ctx == .Region) && (ctrl || alt) {
		return lookup_binding(key, ctrl, alt, .Editor, shift)
	}
	// The history panel is a side panel, not a mode: it owns only its navigation
	// keys and everything else still edits the document. It has no text field, so
	// there is no reason for it to swallow Backspace or the other editing keys.
	if ctx == .History {
		return lookup_binding(key, ctrl, alt, .Editor, shift)
	}
	return .None
}

// What one key event resolves to, before command_dispatch runs it.
Key_Route :: struct {
	cmd:      Command_Id, // .None when nothing is bound, or when the cell editor took it
	// UNDEFINED WHEN `consumed`. The cell-edit arms return before a context is
	// chosen, and Ctx's zero value is .Editor -- so a consumed key reads as an
	// editor route and is indistinguishable from a real one. Nothing reads it in
	// that case today; a test asserting `.ctx == .Editor` on an intercepted key
	// would be a guaranteed green that means nothing.
	ctx:      Ctx,
	consumed: bool, // the cell editor handled it; the caller must not dispatch
}

// Everything the frame loop does with a key event except run it. Lifted out of
// main.odin's loop body on 2026-08-05; the loop is now `key_route` + `continue`
// on consumed + `command_dispatch`.
//
// THE REASON IS A TEST, not tidiness. An earlier change fixed an Alt reveal that stuck for the
// whole session on the Settings and Font pages -- those contexts outrank .Menu
// below, so after an Alt tap no later key was ever routed to .Menu and nothing
// reached menu_close. Its test could only drive menu_close directly, which pins
// what the exit DOES and not that the loop REACHES it, and reaching it was the
// bug. The exit lives in the menu subsystem; the thing deciding whether the menu
// subsystem sees a key at all lived inline in a frame loop no mode can call.
//
// So this performs the menu_close calls rather than returning "the caller should
// close the menu": a decision here and its effect back in main.odin would rebuild
// the exact seam an earlier change came from. A test asserting app.menu.mode after this
// returns proves the chain; a test asserting a returned bool proves the decision
// and nothing about the wiring.
//
// It takes no ^plat.Window and no ^plat.Text, which is what makes it reachable
// from a headless mode with only an App and a Document -- every callee on these
// paths is app/doc-only. command_dispatch is what needs the window, and it stays
// in the loop.
//
// `doc` is a parameter rather than app_active(app) because the frame loop
// captures it once per frame and re-reads it only AFTER the key loop, while the
// .Find arm below reads app_active(app).find.active fresh. That asymmetry is
// preserved exactly: this was an extraction, not a fix. It means two key events
// in one frame across a Ctrl+Tab resolve the second one's context from the
// PREVIOUS document's kind. Pre-existing, rare, and now in one place if it is
// ever worth changing.
key_route :: proc(app: ^App, doc: ^Document, ev: plat.Key_Event, trows: int) -> Key_Route {
	// A cell that is open in the table owns the editing keys (a small text field), before
	// they resolve to editor commands (table_cell.odin).
	if doc.table && table_field_key(app, doc, ev, trows) {return {consumed = true}}
	// Context is per-event; palette/find/menu/tab-switch can change it
	// mid-loop. Priority: menu > palette > find > editor.
	// (The Settings sheet is not a context: it takes its keys before this runs,
	// sheet_take_input, as the question dialog does.)
	ctx := Ctx.Editor
	if app.history.open {
		ctx = .History
	} else if menu_is_active(app) {
		ctx = .Menu
	} else if app.palette.active {
		ctx = .Palette
	} else if app.footer.focus {
		// Below the menu and the palette: a flyout opened from the footer has the
		// keys while it is open, and Esc there hands them back here.
		ctx = .Footer
	} else if focus_chrome(app, app_active(app)) {
		// The title row or the band (F6): below the menu and the palette for the
		// same reason, so a menu opened from a focused title hands the keys back
		// to that title when it closes.
		ctx = .Region
	} else if ad := app_active(app); ad.find.active && !find_text_has_keys(ad) {
		ctx = .Find
		// The list has the keyboard: fsel.focus, and only while it actually owns
		// the view, so a stale focus flag can never route arrows anywhere.
		if find_list_has_keys(ad) {ctx = .Filter_List}
	}
	cmd := resolve_key(ev.key, ev.ctrl, ev.alt, ctx, ev.shift)
	// The TEXT has the keyboard and Find is still open: the editor's keys, and two of
	// Find's own where the editor has nothing better for them -- F3 steps on from the
	// caret, and Esc closes Find (with no column selection for it to end first).
	if ad := app_active(app); ctx == .Editor && find_text_has_keys(ad) && (cmd == .None || cmd == .Clear_Selection) {
		#partial switch f := resolve_key(ev.key, ev.ctrl, ev.alt, .Find, ev.shift); f {
		case .Find_Step_Next, .Find_Step_Prev:
			cmd = f
		case .Find_Close:
			if !block_active(ad) && !carets_on(ad) {cmd = f}
		}
	}
	// A BUTTON of Find has the keyboard: Find's own chords work from it as from its
	// fields (Ctrl+L, Alt+C, F3...), not the text's.
	if ctx == .Region && app.focus.region == .Find && (ev.ctrl || ev.alt || ev.key == .F3) {
		if f := lookup_binding(ev.key, ev.ctrl, ev.alt, .Find, ev.shift); f != .None {cmd = f}
	}
	// Delete leaves a line out of the list of all tabs. In the filter of one tab it is a writer.
	if ad := app_active(app); cmd == .List_Leave_Out && (ad == nil || !ad.find.all.on) {cmd = .None}
	// A writer the list refused (Delete, Ctrl+Z, Ctrl+X... with list focus) says
	// so. resolve_key refuses it -- it never reaches command_dispatch, so no
	// later frame can send it to a different document -- and the notice is the
	// half of the refusal the user sees; silent, it read as a dead key.
	if ctx == .Filter_List && cmd == .None && find_fallback_writes_doc(lookup_binding(ev.key, ev.ctrl, ev.alt, .Editor, ev.shift)) {
		app_note(app, FILTER_READ_ONLY_NOTE)
	}
	// A global chord taken while the menu is open should close it first.
	if ctx == .Menu && cmd != .None && !is_menu_cmd(cmd) {
		menu_close(app)
	}
	// ...and a key that routed SOMEWHERE ELSE ENTIRELY ends Alt's keyboard mode.
	//
	// The mode is cleared by menu_close, and every dismissal used to reach it
	// -- but .Font and .Settings outranked .Menu in the priority above (until
	// batch 8 made them the Settings sheet; .History still does), so on
	// those pages an Alt tap entered the mode and then NO later key was ever
	// routed to .Menu to close it. Until Hearth batch 3 the tap also REVEALED a
	// hidden menu bar, which then stayed down for the rest of the session,
	// holding the content 30px lower. The reveal is gone (the menus are always
	// in the title bar or their own row); the stuck mode -- underlined access
	// keys that nothing would clear -- is the same bug with less to show.
	//
	// Written as "any key not going to the menus" rather than "not on the
	// settings page": the bug was one instance of a class, and naming the two
	// contexts that outrank .Menu today would go stale the moment a third
	// full-page surface is added.
	if ctx != .Menu && app.menu.mode {
		menu_close(app)
	}
	// CTRL+A IN A CHROME TEXT FIELD SELECTS THE FIELD. The find
	// card's two fields and the palette's query have had a selection model since
	// batch 6 (chrome_field.odin); before that the chord fell through to the
	// document "by decision", because a field had no selection to put it in.
	// Ctrl+A in a field you are typing in that selects the text behind the card
	// reads as a bug -- and the next keystroke typed into the field would not
	// replace what Ctrl+A seemed to select.
	// The palette's own table binds no Ctrl+A (it resolves to .None there), so the
	// chord is matched by what the EDITOR binds it to -- a user's remap included.
	if cmd == .Select_All || (ctx == .Palette && cmd == .None && lookup_binding(ev.key, ev.ctrl, ev.alt, .Editor, ev.shift) == .Select_All) {
		if ctx == .Palette {
			field_select_all(&app.palette.fstate, app.palette.query[:])
			return {consumed = true}
		}
		if ctx == .Find {
			find_field_select_all(app_active(app))
			return {consumed = true}
		}
	}
	return {cmd = cmd, ctx = ctx}
}

// block_extend (block.odin) takes no ^App -- that file has never imported
// the App type, keeping its layering the same as before this feature -- so
// the one caller that has `app` in scope turns a refusal into the status
// note here instead. Shared by every Block_Extend_* dispatch case and the
// two Move_Line_Up/Down branches below, so the message can't drift between
// call sites.
@(private = "file")
@(optimization_mode = "favor_size")
block_extend_dispatch :: proc(app: ^App, doc: ^Document, t: ^plat.Text, dline, dcell: int) {
	if note := block_refusal_note(block_extend(doc, t, dline, dcell)); note != "" {app_note(app, note)}
}

// The status note for a column-select refusal. ONE table, read by the keyboard
// path above and the Alt-drag in main.odin, which used to carry a copy each --
// and both copies told a field-wrapped view to "press Alt+Z", which switches to
// word wrap and refuses again (an earlier change owed).
block_refusal_note :: proc(r: Block_Refusal) -> string {
	switch r {
	case .Wrap_On:
		return "Column selection needs word wrap off. Press Alt+Z."
	case .Field_Wrap_On:
		return "Column selection needs field wrap off. Press Alt+Shift+Z."
	case .Field_And_Word_Wrap_On:
		return "Column selection needs field wrap and word wrap off. Press Alt+Shift+Z, then Alt+Z."
	case .Split_On:
		return "Column selection does not work in Split. Press Ctrl+M to leave it."
	case .Filter_On:
		return "Column selection does not work in the filter view. Show all lines first."
	case .Caret_Unresolved:
		return "Column selection is not available here. The line is too far into a very large file."
	case .None:
	}
	return ""
}

// A step of the find card, with its match shown: also when it is the only one and the
// caret is on it already. With no match the view stays where the user put it.
@(private = "file")
find_step_shown :: proc(app: ^App, doc: ^Document, forward: bool) {
	find_step(app, doc, forward)
	if d := app_active(app); d != nil && find_total(d) > 0 {d.fsel.reveal = true}
}

// The single path for both replace verbs, from every surface that can run them:
// the two buttons on the replace row, the palette, and Ctrl+Enter /
// Ctrl+Alt+Enter (which reach here from the document as well as from the bar,
// because resolve_key falls Find back to the editor keymap for modified chords).
//
// The opening guard is the one that matters. Run from the palette with find
// SHUT, there is no query, and no search has run. Opening the replace bar instead answers the only question
// the user can actually be asked at that point, which is "replace what, with
// what". Same for an empty query: the bar is the answer, not a dialog.
@(private = "file")
@(optimization_mode = "favor_size")
replace_dispatch :: proc(app: ^App, doc: ^Document, w: ^plat.Window, all: bool) {
	if doc == nil {return}
	if !doc.find.active || !doc.find.replace_mode || len(doc.find.query) == 0 || doc.find.hide.row { // that row covers the replacement
		find_open(doc, true)
		return
	}
	if !all {
		replace_next(app, doc)
		return
	}
	if search_bad_pattern(doc) {
		app_note(app, REGEX_BAD_NOTE)
		return
	}
	// Find in All Tabs: one question for the whole operation, then one undo step per tab
	// (find_all_replace_all).
	if app != nil && find_scope(app).on && app_active(app) == doc {
		replace_tabs_start(app, doc)
		return
	}
	replace_one_tab_run(app, doc)
}

// REPLACE, one match: the button, its key, and Enter in the replace field. One press
// replaces the match that the view shows as the current one, and the next one below it
// becomes the current one. What the person does not look at is not replaced:
//
//   - with no current match, or with the caret somewhere else, the press only shows the
//     match it comes to from there;
//   - below the last match it stops and says so. It does not start again at the top.
@(optimization_mode = "favor_size")
replace_next :: proc(app: ^App, doc: ^Document) {
	if search_bad_pattern(doc) {
		app_note(app, REGEX_BAD_NOTE)
		return
	}
	f := &doc.find
	if f.aim != 0 || f.dirty {find_merge(doc)}
	if f.aim != 0 {return} // the search has not come to the next match yet
	if find_ended(doc) {
		app_note(app, replace_ended_text(app, doc))
		return
	}
	if f.current < 0 || find_current_left(doc) {
		if find_total(doc) > 0 {find_step(app, doc, true)}
		return
	}
	if find_replace_current(doc) {
		app_note(app, replace_faulted_text(doc))
		return
	}
	if find_ended(doc) {app_note(app, replace_ended_text(app, doc))}
}

@(private = "file")
@(optimization_mode = "favor_size")
replace_ended_text :: proc(app: ^App, doc: ^Document) -> string {
	n := find_total(doc)
	more, how := n > 0, "from the top"
	if find_scope(app).on {
		if t := find_all_totals(app); t.total > n {more, how = true, "in the next tab"}
	}
	if !more {return "That was the last match."}
	ch := command_chord(.Find_Step_Next)
	if ch == "" {ch = "Next match"}
	return fmt.tprintf("No more matches below. %s goes on %s.", ch, how)
}

// THE NUMBER IN THE QUESTION IS THE NUMBER THAT IS REPLACED. So the question waits until every
// tab is counted, also those whose files are still to be read, as Replace all in one tab waits
// for its search (Replace_Owed; replace_all_tick goes on from here). Not for tabs that are not
// read because memory is short: that can last for ever, so the question names them.
@(optimization_mode = "favor_size")
replace_tabs_start :: proc(app: ^App, doc: ^Document) {
	if counted, _ := find_all_counted(app); find_settled(doc) && counted {
		replace_tabs_ask(app, doc)
		return
	}
	find_merge(doc)
	doc.find.owed = replace_owed_now(app, doc)
	notice_post(app, REPLACE_TABS_OWED_NOTE, .Info, .Replace_Owed, gen = doc.gen)
}

@(private = "file")
replace_tabs_counted :: proc(app: ^App) -> bool {
	counted, _ := find_all_counted(app)
	return counted
}

// Ask Replace_Tabs about the tabs as they are now, and FREEZE what was asked
// about: each tab that holds (or may hold) a match, by gen, with its change
// witness, and the query. The answer replaces in exactly those tabs, and re-asks
// when any of them changed in between (question_run).
@(optimization_mode = "favor_size")
replace_tabs_ask :: proc(app: ^App, doc: ^Document) {
	t := find_all_totals(app)
	if t.total == 0 && !t.partial {
		app_note(app, "No matches to replace.")
		return
	}
	key := find_query_key(doc)
	set := make([dynamic]Replace_Tab, context.temp_allocator)
	for d in app.docs {
		if d == nil || d.kind != .Text {continue}
		if n, partial := find_all_tab_count(app, d, key); n == 0 && !partial {continue}
		append(&set, Replace_Tab{gen = d.gen, revision = d.revision, epoch = d.offset_epoch, length = d.pt.length})
	}
	_, unread := find_all_counted(app)
	question_ask(app, Question{kind = .Replace_Tabs, gen = doc.gen, total = t.total, tabs = t.tabs, unread = unread, partial = t.partial || t.unread, key = key, set = set[:]})
}

// Find in All Tabs' Replace all, once its question is answered (question_run):
// in the confirmed tabs only.
@(optimization_mode = "favor_size")
replace_all_tabs_run :: proc(app: ^App, only: []Replace_Tab) {
	app.key_held.done = true // Enter answered the question, and the button that asked it has the keys again
	r := find_all_replace_all(app, only)
	note := fmt.tprintf("Replaced %s in %s.", count_noun(r.replaced, "match", "matches"), count_noun(r.tabs, "tab", "tabs"))
	if r.skipped > 0 {note = fmt.tprintf("%s %s skipped.", note, count_noun(r.skipped, "read-only view", "read-only views"))}
	if r.refused != "" {note = fmt.tprintf("%s Not in %s: %s", note, r.refused, r.why)}
	if r.more > 0 {note = fmt.tprintf("%s Also not in %s.", note, count_noun(r.more, "other tab", "other tabs"))}
	if hide_on(app_active(app)) {note = fmt.tprintf("%s In %s: %s", note, doc_display_name(app_active(app)), HIDE_REPLACED)}
	if r.changed {replaced_notice(app, note, 0)} else {app_note(app, note)}
}

// "Replaced ...", with its Undo while there is something to undo.
@(optimization_mode = "favor_size")
replaced_notice :: proc(app: ^App, note: string, gen: u64) {
	if !replace_undo_live(app) {
		app_note(app, note)
		return
	}
	notice_post(app, note, .Info, .Replaced, {{"Undo", .Replace_Undo, ""}}, gen)
}

// A `$` group could not be read: the file changed on disk (find_replace_all_ex).
REPLACE_VIEW_NOTE :: "Replace does not work in this view. Go back to the text first."

// Why the file could not be read in the middle of a replace. A source that is not given up
// yet was only refused the file: another program has it open and does not share it.
@(optimization_mode = "favor_size")
replace_faulted_text :: proc(doc: ^Document) -> string {
	why := "The file changed on disk while it was read."
	if doc.fsrc != nil {
		if code := plat.file_source_failure(doc.fsrc); code != 0 {
			why, _ = open_error_text({plat.open_error_of(code, true), code})
		} else if plat.file_source_state(doc.fsrc) < .Changed {
			why = "Another program has the file open and does not share it."
		}
	}
	return fmt.tprintf("Nothing was replaced. %s", why)
}

@(private = "file")
@(optimization_mode = "favor_size")
replace_one_tab_run :: proc(app: ^App, doc: ^Document) {
	if !find_settled(doc) {
		// The matches are not all known yet. Not a wait in here: a file of several GB takes
		// seconds, and the window would stand still.
		find_merge(doc) // an edit of this frame starts its search here, not after the press
		doc.find.owed = replace_owed_now(app, doc)
		if app != nil {notice_post(app, REPLACE_OWED_NOTE, .Info, .Replace_Owed, gen = doc.gen)}
		return
	}
	if doc.find.owed.on {
		doc.find.owed = {}
		notice_clear_for(app, .Replace_Owed, doc.gen)
	}
	before := doc.state_id
	r := find_replace_all_ex(doc)
	changed := replace_undo_add(app, doc, before, true)
	if app == nil {return}
	if text := replace_refused_text(doc, r); text != "" {
		app_note(app, text)
		return
	}
	if r.why == .No_Memory {return} // said by notice_tick, as for every edit
	if !r.complete {
		// Replacing again would stop at the same place.
		notice_error(app, fmt.tprintf("Replaced %s. The rest of the file could not be read: another program changed it.", count_noun(r.replaced, "match", "matches")), .Replace_Incomplete, {{"Undo", .Replace_Undo, ""}}, doc.gen)
		return
	}
	// A completed Replace All that matched nothing changes no pixel, so without
	// this the button reads as broken -- the same argument sort_lines_dispatch's
	// .Unchanged note makes. The success count is worth saying too: the whole
	// complaint behind this feature was a row that never told you anything.
	if r.replaced == 0 {
		app_note(app, "No matches to replace.")
	} else {
		note := fmt.tprintf("Replaced %s.", count_noun(r.replaced, "match", "matches"))
		if hide_on(doc) {note = fmt.tprintf("%s %s", note, HIDE_REPLACED)}
		if changed {replaced_notice(app, note, doc.gen)} else {app_note(app, note)}
	}
}

REPLACE_OWED_NOTE :: "The search still runs. All matches are replaced when it is done."
REPLACE_TABS_OWED_NOTE :: "The search still runs. Newtpad asks you when all tabs are counted."

// Why nothing was replaced, or "".
@(optimization_mode = "favor_size")
replace_refused_text :: proc(doc: ^Document, r: Replace_All) -> string {
	#partial switch r.why {
	case .Faulted:
		return replace_faulted_text(doc)
	case .Stopped:
		return "The replace was stopped. Nothing was changed."
	case .Not_All:
		return "There was not enough memory to find all matches. Nothing was changed."
	case .No_Room:
		return many_refused_text(find_total(doc), r.need)
	}
	return ""
}

// A Replace All that was pressed while its search still ran. It is for what the person saw at
// the press: that text, these fields and options, this tab. Another one of them ends it.
Replace_Owed :: struct {
	on:     bool,
	search: u64, // Document.filter_gen: each new search has another one, a line added to the file has not
	fields: u64, // both fields and the options
}

REPLACE_ENDED_TEXT :: "Nothing was replaced, because the text changed."
REPLACE_ENDED_FIELDS :: "Nothing was replaced, because the search or the replacement changed."
REPLACE_ENDED_TAB :: "Nothing was replaced, because you went to another tab."

@(private = "file")
@(optimization_mode = "favor_size")
replace_owed_now :: proc(app: ^App, doc: ^Document) -> Replace_Owed {
	h := filter_key(doc)
	for b in doc.find.replace {h = (h ~ u64(b)) * 1099511628211}
	h = (h ~ u64(len(doc.find.replace))) * 1099511628211
	if find_scope(app).on {h += 1}
	return {true, doc.filter_gen, h}
}

// Once per frame, after find_merge (find_all_tick): a Replace All that waits for its
// search. The one place where a wait ends, so it never ends without a word -- but when the
// person closed Find, which says it already.
replace_all_tick :: proc(app: ^App) {
	for d in app.docs {
		if d == nil || !d.find.owed.on {continue}
		now, was := replace_owed_now(app, d), d.find.owed
		why := ""
		switch {
		case !d.find.active:
		case d != app_active(app):
			why = REPLACE_ENDED_TAB
		case now.fields != was.fields || !d.find.replace_mode:
			why = REPLACE_ENDED_FIELDS
		case now != was:
			why = REPLACE_ENDED_TEXT
		case doc_read_only_view(d):
			why = REPLACE_VIEW_NOTE
		case !find_settled(d):
			continue
		case find_scope(app).on && !replace_tabs_counted(app):
			continue
		case find_scope(app).on:
			d.find.owed = {}
			notice_clear_for(app, .Replace_Owed, d.gen)
			replace_tabs_ask(app, d)
			return
		case:
			if edit_may_begin(app, d) {
				replace_one_tab_run(app, d)
				return
			}
			// edit_may_begin says why itself.
		}
		d.find.owed = {}
		notice_clear_for(app, .Replace_Owed, d.gen)
		if why != "" {notice_post(app, why, .Info, .Replace_Owed, gen = d.gen)}
	}
}

// The one note every rectangle-wide EDIT refusal posts. block_replace and
// block_delete refuse for exactly the two reasons the copy and the cut already
// refuse for -- an unresolvable row, or a rectangle deeper than
// BLOCK_EDIT_MAX_LINES -- and the row count is read off the constant rather
// than written out, because it has already moved once (10,000 -> 2,000) and a
// literal would have drifted silently.
//
// The refusal is the whole edit or none of it: block_apply leaves the buffer
// byte-identical, so this note is the only thing that happened.
@(private = "file")
@(optimization_mode = "favor_size")
block_edit_note :: proc(app: ^App) {
	app_note(app, fmt.tprintf("The column edit was not done. A row could not be read, or the selection has more than %d rows.", BLOCK_EDIT_MAX_LINES))
}

// The note for all three of Sort Lines / Sort Lines Descending / Remove
// Duplicate Lines, in one place for the reason block_edit_note is: three copies
// of a refusal message drift, and the cap is read off the constant rather than
// written out because BLOCK_EDIT_MAX_LINES has already moved once and a literal
// would have gone stale silently.
//
// The .Unchanged note is not decoration. The user has just picked these by name
// -- from the palette, or from Edit's text-operations group -- so with nothing to
// do and nothing said, the command reads as broken; the same argument
// .Bookmark_Cycle's "No bookmarks." makes. And .Unchanged specifically means NO
// undo entry was pushed (doc_sort_lines returns before doc_batch_begin), so
// there is not even a history row to notice.
//
// (This note used to say "all three commands are palette-only". They stopped
// being palette-only when they got menu rows, per the UI design 7's "every command in
// it is also in a menu" -- the argument survives the change, the premise did not.)
@(private = "file")
sort_lines_dispatch :: proc(app: ^App, doc: ^Document, mode: Sort_Mode) {
	// Name the command the user actually ran. A single shared "[SORT ...]" told
	// someone who had just run Remove Duplicate Lines that a SORT was refused --
	// an operation they never asked for, in a product where the note bar is the
	// only feedback a palette-only command has.
	what := "Remove Duplicate Lines" if mode == .Dedupe else "Sort Lines"
	// A rectangle is a COLUMN; these three commands only speak rows. Refuse
	// rather than guess -- "sort the rectangle's rows by their whole-line
	// content" and "sort them by the cells the rectangle actually covers" are
	// both honest readings of the same gesture, and principle 3's answer to an
	// operation with two meanings is to offer neither. BLOCK_EDIT_MAX_LINES'
	// refusal has the same shape, and adding a chord or a row-span variant later
	// is a change to this one branch.
	//
	// Without this the escalation was the largest on the command_mutates_doc
	// list: the block-clear branch in command_dispatch runs block_collapse_linear
	// (`doc.anchor = doc.cursor`) for every mutating command not on its exception
	// list, so doc_sort_lines saw !doc_has_sel and sorted the WHOLE FILE. Five
	// column-selected rows of a 200k-line log reordered the lot and dropped every
	// bookmark in it. The three commands are on that exception list now, which is
	// what lets this refusal be reached at all.
	//
	// Leave the rectangle live, exactly like every other block refusal
	// (block_extend's own comment in block.odin makes this an invariant): a
	// refusal that also destroys the gesture's state costs the user the selection
	// they spent the drag making, for nothing.
	if doc != nil && block_active(doc) {
		app_note(app, fmt.tprintf("%s does not work on a column selection. Press Escape first.", what))
		return
	}
	switch doc_sort_lines(doc, mode) {
	case .Ok:
	// The document visibly changed; a note would be noise.
	case .Unchanged:
		if doc != nil && doc.kind == .Text {
			app_note(app, "No duplicate lines." if mode == .Dedupe else "The lines are already sorted.")
		}
	case .Too_Big:
		// Short enough to read at a glance. The old wording explained the
		// implementation ("read and rewritten in one go") in 110 characters; what
		// the user can act on is the two numbers.
		app_note(app, fmt.tprintf("%s was not done. The text is over the limit of %d MB or %d lines.", what, SORT_MAX_BYTES / (1024 * 1024), SORT_MAX_LINES))
	case .Unresolved:
		app_note(app, fmt.tprintf("%s is not available here. A line is too long to scan.", what))
	case .Faulted:
		// The file changed on disk mid-read. main.odin's recovery reacts at the
		// end of this frame and prints its own line; say here
		// that the command did not run, because from the user's side it simply
		// did nothing.
		app_note(app, fmt.tprintf("%s was not done. The file changed on disk while it was read.", what))
	}
}

// The typed-character path when a rectangle is live: one character replaces the
// rectangle's cell range on every row it spans (or, at zero width, is inserted
// on every row -- prefixing a column). main.odin's char loop calls this instead
// of doc_insert_rune so the choice lives beside the Backspace/Delete cases that
// make the same one, and so a headless test can drive the real decision rather
// than a copy of it.
//
// Control characters never reach here (the platform char path filters them), so
// there is no newline case to worry about: Enter is .Insert_Newline, which
// drops the rectangle with every other block-unaware mutating command below.
editor_input_rune :: proc(app: ^App, doc: ^Document, t: ^plat.Text, r: rune) {
	if !edit_may_begin(app, doc) {
		typed_held_rune(app, doc, r)
		return
	}
	if block_active(doc) {
		buf, n := utf8.encode_rune(r)
		if !block_replace(doc, t, buf[:n]) {block_edit_note(app)}
		return
	}
	if carets_on(doc) {
		carets_type(doc, t, r)
		return
	}
	doc_insert_rune(doc, r)
}

// Run a command. `rows` is the visible row count (page moves); `w` supplies the
// HWND for clipboard / Save-dialog. The active-context split means each command
// is unambiguous here.
// May an edit of `doc` begin? THE FIRST LINE OF EVERY WAY TO EDIT, before it takes an
// offset (doc.odin doc_source_fresh says why). There are four:
//
//   editor_input_rune     a typed character, a column of them
//   command_dispatch      every command that edits (command_edits_text): a key, the
//                         menu, the palette, a button, a click on a checkbox or on a
//                         row of the history, paste, cut, undo, the driver
//   table_edit_commit     a cell of the grid, whatever closes it
//   question_run          Replace in all tabs, for each tab, before the first one
//
// When the text was read again, the edit was aimed at one that is not there any more.
// It is dropped, with everything that wants to edit until the typing pauses
// (typed_held.odin), and a notice says so. A new command that edits goes into command_edits_text and into the list of
// savedstatetest part 20; test builds count an edit that did not ask (g_edit_unchecked).
@(optimization_mode = "favor_size")
edit_may_begin :: proc(app: ^App, doc: ^Document) -> bool {
	table_lost_hold(app, doc)
	if app != nil && (app.edits_dropped || typed_held_on(app, doc)) {return false}
	fresh := doc_source_fresh(doc)
	if fresh == .Ready {return true}
	if app != nil {
		app.edits_dropped = true
		if fresh == .Reread {typed_held_begin(app, doc)}
		edit_refused_note(app, doc, fresh)
	}
	return false
}

@(optimization_mode = "favor_size")
edit_refused_note :: proc(app: ^App, doc: ^Document, fresh: Source_Fresh) {
	name := doc_display_name(doc)
	if fresh == .Gone {
		notice_post(app, fmt.tprintf("%s is not on disk any more, and this tab holds only a part of it. It cannot be edited. Copy what you need.", name), .Info, .Source_Gone, gen = doc.gen)
	} else {
		notice_post(app, fmt.tprintf("%s changed on disk and was read again. What you just typed or pressed was not used.", name), .Info, .Source_Reread, gen = doc.gen)
	}
}

// Every command that can change the text or how it is written. Wider than
// command_mutates_doc, which is about views that must not be edited: these also
// begin an edit there, or one of a kind that needs no such guard.
command_edits_text :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252, .Format_Document, .Md_Toggle_Task, .Find_Confirm, .Replace_Undo:
		return true
	}
	return command_mutates_doc(cmd)
}

// Commands that write to the document buffer. Table view blocks every one of
// them (see the guard in command_dispatch): the grid is read-only text and the
// only writes are the controlled cell-edit splice (table_edit_commit).
command_mutates_doc :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Backspace, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd, .Insert_Newline, .Insert_Tab, .Insert_Time_Date, .Undo, .Redo, .Cut, .Paste,
	     .Move_Line_Up, .Move_Line_Down,
	     // One replace over a whole-line region -- the same kind of edit
	     // Alt+Up/Down already is, and for the same reasons it has to be listed
	     // here: table view must block it (the grid is read-only and a caret left
	     // over from text view would rewrite the file underneath it), and a live
	     // column rectangle has to be seen at all -- these five are the one entry
	     // on this list that REFUSES under a rectangle rather than dropping it,
	     // and they only get the chance because membership here is what routes
	     // them through the block branch in command_dispatch.
	     .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines, .Unwrap_Lines, .Reflow_Paragraph:
		return true
	// Changing the line ending rewrites the ENTIRE buffer -- doc_set_line_ending
	// does pt_delete(0, length) followed by pt_insert -- so every line start after
	// the first moves by one byte per preceding line. Nothing looks like an edit
	// less and few things are a bigger one. Left out, both guards below missed it:
	// a live rectangle kept byte offsets naming rows that had shifted (Alt+drag,
	// Encoding > CRLF, Ctrl+X cut bytes the user never saw highlighted), and an
	// in-progress table cell edit kept a captured byte span that table_edit_commit
	// would then splice at the wrong place. Same shape as the find_replace_all and
	// Toggle_Table holes fixed in earlier batches.
	case .Eol_LF, .Eol_CRLF:
		return true
	// Same class one level up: jumping to a history state is apply_snapshot ->
	// pt_restore, a whole-tree replacement, exactly what .Undo and .Redo above are.
	// It was missed for the same reason -- it does not look like an edit. The
	// rectangle is not what this protects (apply_snapshot clears one itself); the
	// TABLE guard is. Edit > Undo History is enabled on any document, a click in
	// the menu bar lands above CONTENT_TOP so an in-progress cell edit is never
	// committed on the way, and without this the panel then rewrites the buffer
	// under a captured cell span that table_edit_commit will splice into.
	case .History_Jump:
		return true
	// Both write to the buffer, and unlike .Find_Confirm -- which is find_next in
	// the search field and a replace in the replace field, so it can be neither
	// on this list nor off it -- these two mean one thing wherever they are run
	// from. Membership is what gets them the read-only-view refusal and the
	// stale-rectangle drop at the top of command_dispatch; the find procs clear a
	// live rectangle themselves as well (find.odin explains why that belt is
	// worth its braces), so the guard here is additive, not a substitute.
	case .Find_Replace_One, .Find_Replace_All:
		return true
	// The line commands (linecmd.odin): each one region replace, like a sort.
	case .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace:
		return true
	}
	return false
}

// Run one of the line commands and post its note. A live column rectangle is
// refused, not collapsed: these read the selection as their scope, so collapsing
// it would silently change WHICH lines they act on (sort_lines_dispatch's reason).
@(private = "file")
@(optimization_mode = "favor_size")
line_cmd_dispatch :: proc(app: ^App, doc: ^Document, cmd: Command_Id) {
	if doc == nil || doc.kind != .Text {return}
	what := command_table[cmd].title
	if block_active(doc) {
		app_note(app, fmt.tprintf("%s does not work on a column selection. Press Escape first.", what))
		return
	}
	r: Line_Result
	#partial switch cmd {
	case .Duplicate_Line:
		r = doc_duplicate_lines(doc)
	case .Delete_Line:
		r = doc_delete_lines(doc)
	case .Join_Lines:
		r = doc_join_lines(doc)
	case .Toggle_Line_Comment:
		r = doc_toggle_line_comment(doc)
	case .Upper_Case:
		r = doc_change_case(doc, .Upper)
	case .Lower_Case:
		r = doc_change_case(doc, .Lower)
	case .Title_Case:
		r = doc_change_case(doc, .Title)
	case .Trim_Trailing_Whitespace:
		r = doc_trim_trailing(doc)
	}
	if note := line_result_note(doc, r, what); note != "" {app_note(app, note)}
}

// Rows whose click does NOT dismiss the dropdown they were clicked in.
//
// A menu closing on every click is right for a command and wrong for a
// multi-select: the column filter's rows are checkboxes, and ticking one, having
// the list vanish and reopening it to tick a second is not a gesture anyone would
// design. Escape and a click outside still close it, which is how every
// multi-select popup behaves.
//
// Deliberately a short, named list rather than a flag on Menu_Item: staying open
// is a property of what the command DOES, and a row that stayed open by accident
// -- a flag someone copied onto a new item -- would be a menu that will not go
// away.
command_keeps_menu_open :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Table_Filter_Toggle, .Table_Filter_All, .Hide_Remove:
		return true
	}
	return false
}

// Does `cmd` act on a context menu's captured target rather than on the active
// document? Read off command_table's `target` column -- one place, so a new menu
// command is out of the palette and keys.txt by being declared `.Menu`, not by
// being added to a second list. The six sort rows act on the column the menu was
// opened on (menu_target_col), the four tab rows on the tab's document by gen
// (menu_target_tab), the filter rows on the column and a row payload: none of
// which a chord or the palette can supply.
command_needs_menu_target :: proc(cmd: Command_Id) -> bool {
	return command_table[cmd].target == .Menu
}

// May `cmd` run against `doc`? The single answer to that question, and both
// routes to a command consult it: the menu grays the row out (item_enabled,
// menu.odin) and command_dispatch refuses outright.
//
// One predicate rather than one per route, because the routes are not equal.
// Settings and Font are TABS, not overlays, so app_active returns a Document for
// them -- a pseudo-document with no file, no encoding and no line endings. This
// rule used to live entirely in the `menus` table, as a per-row `enabled`
// predicate, and the command palette walked straight past it: palette_execute
// calls command_dispatch directly and consults no row, the palette draws OVER
// the Settings page, and palette_click runs before the pseudo-tab mouse-swallow
// in main.odin. So Settings -> View > Command Palette > Paste did the exact
// thing the menu gate was added to stop: the clipboard landed in a buffer
// nothing draws, the pseudo-tab went .modified, and closing it raised a
// save-changes dialog for a page with no file. A rule enforced at one of two
// entry points is not enforced.
//
// Composed from command_mutates_doc rather than listing the buffer writers a
// second time, so a mutating command added there is gated here for free. The
// three extras are not buffer writes: Save/Save_As put the empty pseudo-buffer
// through a Save dialog, and Enc_* sets doc.modified without touching the text.
//
// A nil document answers "allowed": whether a command needs a document at all is
// the row's own business (has_doc and friends in menu.odin), and the dispatch
// arms that can meet a nil doc already handle one. This proc answers only the
// question the two routes disagreed about -- what KIND of document it is.
@(optimization_mode = "favor_size")
command_allowed_on :: proc(cmd: Command_Id, doc: ^Document) -> bool {
	if about_tab_refuses(cmd, doc) {return false}
	if doc == nil || doc.kind == .Text {return true}
	if command_mutates_doc(cmd) {return false}
	#partial switch cmd {
	case .Save, .Save_As, .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252:
		return false
	}
	return true
}

// Leave the grid, doing everything .Toggle_Table's own off-branch does rather
// than assigning the field. A dangling cell edit holds a byte span captured
// before whatever happens next, and table_edit_commit is the only thing that
// closes it (it splices, drops the rectangle and refits); the widths go so the
// next turn-on measures the content as it then is. Used by .Toggle_Preview,
// which must turn the grid off because the two views are mutually exclusive, and
// by doc_type_set (filetype.odin) when a document stops being delimited text.
leave_table_view :: proc(doc: ^Document) {
	if !doc.table {return}
	// No reorder: the sort is cleared a few lines below, and reordering a grid the
	// user is in the act of leaving would be work nobody ever sees.
	if doc.table_editing {table_edit_commit(doc, resort = false)}
	doc.table = false
	clear(&doc.table_widths)
	// The sort is a property of the VIEW, not of the document: leaving the grid
	// leaves the file's own order, and doc.top is already a real line offset (the
	// invariant Table_Sort's block comment exists to hold), so the text view opens
	// on whatever row was at the top of the sorted screen. Cleared AFTER the commit
	// above, which needs the permutation to resolve its own row.
	table_view_reset(doc)
}

// Set a document's Markdown view. Ctrl+M's cycle and View > Markdown view both come through here, so a mode change has one set of consequences.
@(optimization_mode = "favor_size")
md_view_set :: proc(app: ^App, doc: ^Document, m: Md_Mode) {
	if doc == nil {return}
	if m == doc.md_mode {
		// WRITE FROM THE GRID. The grid keeps md_mode at Off, so the
		// footer's Write segment was "already current" there and a click on it
		// did nothing -- a dead button on any tab that shows both switches (an
		// untitled one). Write is the text editor: from the grid it leaves it.
		if m == .Off && doc.table {
			leave_table_view(doc)
			doc_top_to_line_start(doc)
		}
		return
	}
	if doc.md_mode == .Off {
		// The other half of the mutual exclusion .Toggle_Table enforces.
		// Through leave_table_view, not doc.table = false: an in-cell
		// edit left dangling here would keep a byte span nothing will
		// ever splice, and the fitted widths would be reused against
		// content that has moved on.
		leave_table_view(doc)
		doc_top_to_line_start(doc)
	}
	doc.md_mode = m
	// Split makes doc_wraps true, so it changes what a rectangle's
	// (line start, cell) pair means exactly the way Alt+Z does. Cleared for every
	// mode transition, not just the one into Split: leaving Split re-narrows the
	// meaning the other way. block.odin's four operations refuse under doc_wraps
	// too (block_stale_view), but this is the one place that removes the stale
	// rectangle the user would otherwise still see highlighted.
	if block_active(doc) {block_clear(doc)}
	// Learn the family default so the next file of this type opens the same
	// way. Gated on remember_views: with it off the Settings value is a pin,
	// not a running average of what you last did. Also gated on the type
	// coming from the EXTENSION: doc_is_markdownish is true for an untitled
	// buffer, so without this an untitled Ctrl+M would teach the family a
	// default from a buffer that was never actually markdown.
	//
	// The family is the READER: an HTML file teaches
	// html_default and a Markdown file md_default, so a .html left in Read does not
	// open the next .md in Read, nor the reverse.
	if app.settings.remember_views && doc.type_src == .Extension {
		switch doc_reader(doc) {
		case .Html:
			when HTML_VIEW {
				app.settings.html_default = doc.md_mode
				settings_save(app.settings)
			}
		case .Markdown:
			app.settings.md_default = doc.md_mode
			settings_save(app.settings)
		case .None:
		}
	}
}

// Was this command invoked BY NAME -- a palette row, a menu row, a status-bar
// cell, a find-bar button -- rather than by pressing its chord?
//
// The discriminator is Key.None, which is zero (platform/window.odin) and which
// the keyboard can never deliver: the message pump translates the VK code first
// and drops the event outright when vk_to_key returns .None, so nothing with a
// .None key is ever queued. So main.odin's key drain and .Menu_Activate (which
// forwards the Enter that activated the row) always carry a real key, while
// every by-name route dispatches a zero Key_Event -- palette_execute
// (palette.odin), and main.odin's menu hit-test, status-bar cell and find-bar
// button/mode chip. That already made ev.key the thing telling the two routes
// apart; this only gives it a name, so an arm can say which one it means.
//
// What it is FOR: an arm gated on a modifier in order to preserve what the BARE
// chord does must not apply that gate to a named invocation. A bare Alt+Left has
// to keep doing nothing, exactly as an unbound key does -- but a user who found
// "Extend Column Selection Left" in the palette and pressed Enter on it has
// already said what they want, and there is no bare chord to protect. Without
// this the command was listed, matched, highlighted, run, and did nothing.
//
// NOT a general "was a modifier held" question. An arm that reads ev.shift as a
// DIRECTION (.Bookmark_Cycle, .Tab_Next, .Find_Confirm, the cursor moves) is
// already right without it -- unshifted means forward, and forward is what a
// named invocation should do. Only an arm whose non-modifier path is EMPTY has
// the shape this fixes; as of this writing that is .Block_Extend_Left and
// .Block_Extend_Right and nothing else.
command_named :: proc(ev: plat.Key_Event) -> bool {return ev.key == .None}

// Ctrl+C in the filter view: the visible filtered lines, or an honest
// refusal. Over the limit the clipboard is left untouched and an error says so;
// an empty selection is silent; a clipboard that refuses is an error rather
// than the silent no-op the editor's Copy has always been. `limit` is a
// parameter so filtercopytest can reach the refusal without 32 MB of fixture.
filter_copy :: proc(app: ^App, doc: ^Document, w: ^plat.Window, limit := FILTER_COPY_MAX) {
	unread := 0
	s, res, lines := filter_sel_text(doc, limit, context.allocator, &unread)
	defer delete(s)
	switch res {
	case .Empty:
	case .Too_Large:
		app_error(app, fmt.tprintf("Could not copy: the selection is over %d MB", limit / (1024 * 1024)) if limit >= 1024 * 1024 else fmt.tprintf("Could not copy: the selection is over %d bytes", limit))
	case .Unreadable:
		app_error(app, "Could not copy: part of the file could not be read")
	case .Ok:
		ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd if w != nil else nil, s)
		if !ok {
			app_error(app, clip_fail_text(why, false))
			return
		}
		// One note per copy: a partial copy and NUL characters can both apply
		// (a filtered crash log is where NULs are likeliest).
		note := filter_copy_notice(doc, lines, unread)
		if nul := clip_inexact_text(nuls, stray, false); nul != "" {
			note = nul if note == "" else fmt.tprintf("%s %s", note, strings.trim_prefix(nul, "Copied. "))
		}
		if note != "" {app_note(app, note)}
	}
}

// Why a Copy or Cut did not reach the clipboard, in the user's terms. A Cut
// that failed deleted nothing, and says so.
@(optimization_mode = "favor_size")
clip_fail_text :: #force_no_inline proc(why: plat.Clip_Set_Fail, cut: bool) -> string {
	#partial switch why {
	case .Too_Large:
		return "The selection is too large to copy. Nothing was deleted." if cut else "The selection is too large to copy."
	case .Exact:
		return "Could not cut: the clipboard did not take the exact text of the selection. Nothing was deleted" if cut else "Could not copy: the clipboard did not take the exact text of the selection"
	}
	return "Could not cut: the clipboard could not be written. Nothing was deleted" if cut else "Could not copy: the clipboard did not accept the text"
}

// Said once per Copy or Cut that other programs do not get exactly: NUL characters, which
// the Windows clipboard cannot carry, and bytes that are no character. A paste in Newtpad
// gets both back (the private block, clipboard.odin).
clip_inexact_note :: proc(app: ^App, nuls, stray: int, cut: bool) {
	if t := clip_inexact_text(nuls, stray, cut); t != "" {app_note(app, t)}
}

// The note's words; "" when the copy is exact.
@(optimization_mode = "favor_size")
clip_inexact_text :: proc(nuls, stray: int, cut: bool) -> string {
	if nuls <= 0 && stray <= 0 {return ""}
	t := "Cut." if cut else "Copied."
	switch {
	case nuls == 1:
		t = fmt.tprintf("%s 1 NUL character shows as ␀ in other programs; a paste in Newtpad keeps it.", t)
	case nuls > 1:
		t = fmt.tprintf("%s %d NUL characters show as ␀ in other programs; a paste in Newtpad keeps them.", t, nuls)
	}
	switch {
	case stray == 1:
		t = fmt.tprintf("%s 1 character could not be copied exactly. Other programs get \uFFFD in its place; a paste in Newtpad keeps it.", t)
	case stray > 1:
		t = fmt.tprintf("%s %d characters could not be copied exactly. Other programs get \uFFFD in their place; a paste in Newtpad keeps them.", t, stray)
	}
	return t
}

// A copy that succeeded but is not the whole story says so, in the same words
// the banner uses for the same condition (filter_banner_text): there was no memory
// for more matches, or the search has not finished. Or -- context lines -- it
// crossed `unread` lines too long to show, which the copy left out (`--` in
// their place).
filter_copy_notice :: proc(doc: ^Document, lines: int, unread := 0) -> string {
	copied := count_lines(lines)
	if doc.find.truncated {
		return fmt.tprintf("Copied %s. There was no memory for more matches, so there can be more lines.", copied)
	}
	if filter_searching(doc) {
		return fmt.tprintf("Copied %s. The filter is still searching, so there can be more.", copied)
	}
	if unread > 0 {
		return fmt.tprintf("Copied %s. %s too long to show %s left out.", copied, count_lines(unread), "was" if unread == 1 else "were")
	}
	return ""
}

// command_dispatch's filter-view interception. Returns true when it handled (or
// refused) the command; false lets the ordinary arm run.
//
// THE STRUCTURAL RULE. While the list owns the view the document's
// caret and selection are hidden, so a command that reads or moves doc.cursor /
// doc.anchor acts on text nobody can see -- F2 moved it, Ctrl+G moved it, Open Link
// launched the link under it and Ctrl+F seeded the query from it, each found one
// at a time by a review. So every command is CLASSIFIED, in filter_cmd_class's
// exhaustive switch: a new Command_Id does not compile until someone decides which
// class it is in, and filterkeytest runs every one of them from list focus and
// fails if the hidden caret, the hidden selection or a byte moved outside the
// allow-list.
Filter_Cmd_Class :: enum u8 {
	// Reads neither the document caret nor its selection and writes no byte --
	// or reads them only through the view accessors (doc_view_point,
	// doc_view_sel_text, doc_view_goto_line), which answer from the filter caret
	// while the list owns the view. The ordinary arm runs.
	Pass,
	// Acts on the FILTER caret and selection instead: the arm below.
	List,
	// Writes the buffer. Refused, with the read-only notice, from every route.
	Writer,
	// The find bar's own verbs. Steps move the hidden caret only from the FIELD
	// (find_select_current keeps it still with list focus); Replace Match is a
	// writer from list focus; Replace All writes on purpose (ALLOW-LISTED).
	Bar,
	// Leaves the filter for the full document on purpose, the way Enter does, so
	// the document caret moves (ALLOW-LISTED): Enter / double-click, and Ctrl+F.
	Jump,
}

filter_cmd_class :: proc(cmd: Command_Id) -> Filter_Cmd_Class {
	switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End, .Word_Left, .Word_Right,
	     .Page_Up, .Page_Down, .Select_All, .Copy, .Clear_Selection, .Bookmark_Toggle, .Bookmark_Cycle:
		return .List
	case .Backspace, .Delete_Fwd, .Delete_Word_Back, .Delete_Word_Fwd, .Insert_Newline, .Insert_Tab, .Insert_Time_Date, .Undo, .Redo, .Cut, .Paste,
	     .Move_Line_Up, .Move_Line_Down, .Sort_Lines, .Sort_Lines_Desc, .Unwrap_Lines, .Reflow_Paragraph, .Remove_Duplicate_Lines,
	     // Not on command_mutates_doc (its own path rewrites the whole buffer).
	     .Format_Document,
	     .Eol_LF, .Eol_CRLF, .History_Jump, .Md_Toggle_Task:
		return .Writer
	case .Find_Confirm, .Find_Step_Next, .Find_Step_Prev, .Find_Replace_One, .Find_Replace_All, .Replace_Undo:
		return .Bar
	case .Filter_Jump, .Find_Open:
		return .Jump
	// Through the view accessors: Open Link reads doc_view_point; Replace and
	// Filter open seed from doc_view_sel_text (find_seed); Go To Line opens the
	// palette, whose `:N` runs doc_view_goto_line on Palette_Confirm.
	case .Open_Link, .Replace_Open, .Filter_Open, .Goto_Line, .Palette_Confirm:
		return .Pass
	// Column select refuses under the filter itself (block_extend's .Filter_On),
	// with its own note, before it reads the caret.
	case .Block_Extend_Left, .Block_Extend_Right, .Block_Extend_Up, .Block_Extend_Down, .Block_Extend_Page_Up, .Block_Extend_Page_Down:
		return .Pass
	// View toggles: they move doc.top or the mode, never the caret or a byte.
	case .Toggle_Wrap, .Toggle_Field_Wrap, .Toggle_Table, .Toggle_Preview, .Set_File_Type:
		return .Pass
	// The HTML reader's consent: view state of the tab, never the caret or a byte.
	case .Html_Show_Remote_Images:
		return .Pass
	// File and encoding: what is saved or re-read, not where the caret is. A
	// reload keeps the caret where it was (doc_reload_forced).
	case .Save, .Save_As, .Reload, .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252, .Reopen_UTF8, .Reopen_UTF16LE, .Reopen_CP1252, .Wait_Save_Close:
		return .Pass
	// The find bar's state and fields, and the list's own focus and paging.
	case .Find_Close, .Find_Backspace, .Find_Paste, .Find_Field_Toggle, .Find_Toggle_Regex, .Find_Toggle_Case, .Find_Toggle_Word,
	     .Hide_Lines, .Hide_Type, .Hide_Confirm, .Hide_Edit, .Hide_Remove, .Hide_Delete, .Hide_List, .Hide_Clear,
	     .Find_Toggle_Filter, .Find_Toggle_Replace_Mode, .Show_As_Text, .Find_Filter_Page_Up, .Find_Filter_Page_Down, .Filter_Focus_List, .Filter_Focus_Field:
		return .Pass
	// The chrome fields' caret keys: a field's bytes and caret, never the
	// document's (resolve_key does not hand them to the list).
	case .Field_Left, .Field_Right, .Field_Home, .Field_End, .Field_Delete:
		return .Pass
	// The scope chip: bar state, no caret, no byte.
	case .Find_Toggle_All_Tabs, .All_Tabs_List:
		return .Pass
	// They are about the list of all tabs (all_command), and nothing in the filter of one.
	case .List_Leave_Out:
		return .Writer
	case .List_Prev_Tab, .List_Next_Tab:
		return .List
	// Hearth batch 4's menu verbs and value rows: the menu's own state, a view
	// mode (Md_View_Set, as Toggle_Preview), the file type (as Set_File_Type)
	// and the theme -- never the caret or a byte.
	case .Menu_Sub, .Menu_First, .Menu_Last, .Md_View_Set, .File_Type_Set, .Theme_Set:
		return .Pass
	// Hearth batch 5's footer: its focus, and a setting (the tab size). What a
	// footer cell runs goes through its own command's class (command_dispatch).
	case .Tab_Width_Set, .Footer_Focus, .Footer_Prev, .Footer_Next, .Footer_Activate, .Footer_Leave:
		return .Pass
	// The focus regions: who has the keyboard. What a focused control runs goes
	// through its own command's class (command_dispatch).
	case .Region_Next, .Region_Leave, .Region_Item_Prev, .Region_Item_Next, .Region_Activate:
		return .Pass
	// The grid's, guarded on doc.table (inert while the filter list owns a text view).
	case .Table_Sort_Asc, .Table_Sort_Desc, .Table_Sort_Then_Asc, .Table_Sort_Then_Desc, .Table_Sort_Remove, .Table_Sort_Clear,
	     .Table_First_Row_Is_Data, .Table_Filter_Open, .Table_Filter_Toggle, .Table_Filter_All, .Table_Filter_Clear:
		return .Pass
	// Window, tabs, menus, palette, settings, font, history panel, help: app state.
	case .None, .Tab_Reveal, .Tab_Copy_Path, .Tab_Close_This, .Tab_Close_Others, .Palette_Open, .Palette_Close, .Palette_Next,
	     .Palette_Prev, .Palette_Backspace, .Tab_New, .Tab_Open, .Tab_Close, .Tab_Next, .Tab_Prev, .Exit, .Menu_Close, .Menu_Next,
	     .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_Activate, .Menu_Search_Back, .Settings_Open, .Settings_File_Edit,
	     .Settings_Pick, .Theme_Edit, .Keys_Edit, .Rules_Edit,
	     .Open_Logs_Folder, .Open_Recovered_Folder, .Open_Themes_Folder, .Open_Languages_Folder, .Check_For_Updates, .Update_Install, .Update_Restart, .Install_Newtpad, .Install_Decline, .License_Enter, .License_Remove, .License_Buy, .Font_Open, .Zoom_In, .Zoom_Out, .Zoom_Reset, .History_Open, .History_Close, .History_Next, .History_Prev:
		return .Pass
	// Opens a menu and moves nothing: the editor menu's anchor is read through
	// doc_view_caret, and the filter list gets no menu until its own (owed, C6).
	case .Context_Menu:
		return .Pass
	// The context menus' own rows. Each reads ONLY its captured Menu_Target:
	// Open Link At the link the press found (never a caret's line), the grid's
	// three the right-clicked cell (and are inert while the filter list owns a
	// text view, which is not a grid). None reads or moves the document caret or
	// writes a byte, so the ordinary arm runs. filterkeytest dispatches each of
	// them by name and as a filter-menu pick with the list focused.
	case .Open_Link_At, .Copy_Cell, .Copy_Row, .Table_Filter_To_Value, .Table_Copy_Lost:
		return .Pass
	// A view setting, like the regex toggle: it rebuilds the rows and moves the
	// filter's own top, never the document caret or a byte. Turning it off
	// re-checks the FILTER selection (filter_context_set).
	case .Filter_Context_Toggle:
		return .Pass
	// The line commands write the buffer. Select Next would move the hidden
	// caret, so it is the list's -- which answers it with a notice (filter_command).
	// Reopen and Open Recent are tab and palette state.
	case .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace:
		return .Writer
	case .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		return .List
	case .Reopen_Closed_Tab, .Open_Recent:
		return .Pass
	// It scrolls the list, or the text, and moves no caret.
	case .Stop_Following:
		return .Pass
	// Tabs, windows and the menu bar.
	case .Tab_1, .Tab_2, .Tab_3, .Tab_4, .Tab_5, .Tab_6, .Tab_7, .Tab_8, .Tab_Last, .New_Window, .Toggle_Full_Screen, .Menu_Mode, .Keyboard_Shortcuts:
		return .Pass
	}
	return .Pass
}

// The notice a refused writer shows, from a key, the menu or the palette alike:
// The UI design bracketed-caps notice, naming the way out. A key used to be silent, so
// Delete or Ctrl+Z with list focus looked like a dead key. SHORT because it now
// fires on every refused keystroke and the centered notice is not clamped against
// the status bar's cells: the batch's 66-character wording overprinted `N
// selected` and the size cell in the live walk at 1100 px.
FILTER_READ_ONLY_NOTE :: "The filter view is read-only. Press Enter to edit the line."

@(private = "file")
filter_command :: proc(app: ^App, doc: ^Document, cmd: Command_Id, ev: plat.Key_Event, w: ^plat.Window, t: ^plat.Text, rows: int) -> bool {
	focus := doc.fsel.focus
	switch filter_cmd_class(cmd) {
	case .Pass:
		return false
	case .Writer:
		app_note(app, FILTER_READ_ONLY_NOTE)
		return true
	case .Bar:
		// Replace Match from the list (or Enter in the replace field while the
		// list has the keys) is a write at the current match the user is not
		// looking at from there: refused. Everything else is the bar's.
		if focus && (cmd == .Find_Replace_One || (cmd == .Find_Confirm && doc.find.field == 1 && !doc.find.hide.row)) {
			app_note(app, FILTER_READ_ONLY_NOTE)
			return true
		}
		return false
	case .Jump:
		#partial switch cmd {
		case .Find_Open:
			// Ctrl+F leaves the filter for the plain search. The seed is read
			// FIRST, from the filter selection the user can see; then the filter
			// ends as it always does (Ctrl+L comes back), and Find's own
			// nearest-match select runs from where the text is then.
			seed, has := find_seed(doc)
			had := focus_in_field(app, doc)
			filter_end(doc)
			find_open_seeded(doc, false, seed, has)
			if !had {field_select_all(&doc.find.fstate[0], doc.find.query[:])}
			focus_chrome_leave(app)
			return true
		}
		return false // .Filter_Jump: its own arm
	case .List:
	}
	#partial switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Word_Left, .Word_Right, .Doc_Start, .Doc_End:
		if focus {
			filter_caret_move(doc, t, cmd, ev.shift)
			doc.fsel.reveal = true
		}
	case .Page_Up, .Page_Down:
		dir := 1 if cmd == .Page_Down else -1
		if focus {
			filter_caret_page(doc, t, dir, rows, ev.shift)
			doc.fsel.reveal = true
		} else {
			filter_scroll(doc, t, dir * (rows - 1), rows) // visual rows, so wrap pages too
		}
	case .Select_All:
		filter_select_all(doc)
	case .Copy:
		filter_copy(app, doc, w)
	case .Clear_Selection:
		// Collapse the FILTER selection onto its caret (Ctrl+A's `all` included).
		if filter_sel_live(doc) {filter_sel_set(doc, doc.fsel.caret, false)}
	case .Bookmark_Toggle:
		// On the FILTER caret's line, through the editor's own toggle.
		at, ok := doc_view_point(doc)
		if !ok {break}
		if _, tok := doc_bookmark_toggle_at(doc, at); !tok {
			app_note(app, "Bookmarks are not available here. The line is too far into a very large file.")
		}
	case .Bookmark_Cycle:
		// Over the LISTED marks, moving the filter caret; ev.shift is the
		// direction, as in the editor.
		if filter_bookmark_cycle(doc, ev.shift) {
			doc.fsel.reveal = true
		} else {
			app_note(app, "No bookmarks on the lines shown.")
		}
	case .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		// The list is matches from all over the file; a caret at "the next occurrence" would
		// be in a line that is not shown. Say so (Enter leaves the filter first).
		app_note(app, carets_view_note(doc))
	}
	return true
}

@(optimization_mode = "favor_size")
command_dispatch :: proc(cmd: Command_Id, ev: plat.Key_Event, app: ^App, w: ^plat.Window, t: ^plat.Text, rows: int) {
	if !key_held_runs(app, cmd) {return}
	if cmd != .None {diag_cmd(cmd)} // breadcrumb: what the user was doing
	// Recency for the palette's tie-break. Recorded at the one point every route
	// to a command converges, so a command run from a MENU teaches the palette
	// exactly as one run from the palette does.
	if cmd != .None && app != nil {
		app.cmd_clock += 1
		app.cmd_used[cmd] = app.cmd_clock
	}
	doc := app_active(app)
	defer {
		find_row_settle(app_active(app))
		if app != nil {all_list_settle(app)}
	}
	// In the row where a hidden text is typed, the keys of the two replaces are Enter: the
	// replacement is not on the screen there.
	cmd := cmd
	if (cmd == .Find_Replace_One || cmd == .Find_Replace_All) && !command_named(ev) && doc != nil && doc.find.hide.row && doc.find.field == 1 && find_field_has_keys(doc) {cmd = .Hide_Confirm}
	// A pending task-checkbox click is CONSUMED by the first dispatch after it was
	// set, whatever that dispatch does: if a guard below refuses the click's
	// Md_Toggle_Task, the click must not survive to be acted on by a later palette
	// run of the same command, which would then toggle the clicked line rather
	// than the caret's.
	task_click, task_done := g_md_task_click, g_md_task_done
	g_md_task_click = -1
	// The document-kind gate, ahead of every other guard: it is the one rule the
	// menu and the palette have to agree on, and this is the point both of them
	// reach. Silent, exactly like the grayed-out menu row it mirrors -- there is
	// no note to show, because on a pseudo-tab there is no document the user
	// meant this for.
	if !command_allowed_on(cmd, doc) {return}
	// Ctrl+Z with the keyboard in Find: the last action first (find_undo.odin). Ahead of
	// the read-only guards, which are about the text: a field is always editable.
	if cmd == .Undo || cmd == .Redo {
		if doc != nil && doc.find.all.on && all_undo_is_next(app, doc, cmd == .Redo) {
			if cmd == .Undo {
				n := len(app.replaced)
				command_dispatch(.Replace_Undo, {}, app, w, t, rows)
				// It can be the replace of an hour ago, in tabs that are not on the screen.
				if m := len(app.replace_again); m > 0 && m == n {app_note(app, fmt.tprintf("The replace was undone in %s.", count_noun(m, "tab", "tabs")))}
			} else {
				replace_again_run(app)
			}
			all_undo_mark(app, doc)
			return
		}
		label, _ := hide_focused(app, doc, w, t)
		if find_undo_run(app, doc, cmd == .Redo) {
			hide_focus_settle(app, doc, w, t, label)
			return
		}
	}
	// A rendered view is read-only. Block every document-mutating command so a
	// caret left over from text view can't silently corrupt the file at an
	// unrelated offset, and so an in-cell edit's captured byte span can't be
	// invalidated under it by an undo/paste before it commits. Cell editing has
	// its own key path (intercepted before dispatch); the only buffer write in
	// table view is table_edit_commit's single-field splice.
	//
	// doc_read_only_view (doc.odin), not `doc.table`: this guard used to name the
	// grid directly and so never covered the full Markdown Preview, which is
	// documented read-only (markdown.odin) and draws no caret -- Backspace,
	// Enter, Tab, Paste, Cut, Undo and the whole-buffer line-ending rewrite all
	// ran against an invisible caret in the rendered view. The owner, live use,
	// 2026-07-28.
	//
	// Except Undo and Redo in the grid with no cell open:
	// table_undo_allowed carries why that is safe.
	//
	// And except the commands that write cells (table_takes), which view_key runs below.
	// With a cell open they work on its text.
	if doc != nil && doc.find.all.on && all_command(app, doc, cmd, ev, w) {return}
	if table_field_cmd(app, doc, w, cmd) {return}
	if doc_read_only_view(doc) && command_mutates_doc(cmd) && !table_undo_allowed(doc, cmd) && !table_takes(doc, cmd) {
		view_read_only_note(app, doc)
		return
	}
	// The filter view is a read-only editor over the filtered lines (filter-
	// selection spec): while its list owns the view, movement, Select All,
	// Copy and the bookmark toggle act on the FILTER caret, and the writers are
	// refused -- they reach here from the Edit menu and the palette too, which
	// bypass resolve_key's fallback refusal. One interception, so the hidden
	// document caret cannot be moved or written at from any route.
	if filter_list_owns(doc) && filter_command(app, doc, cmd, ev, w, t, rows) {return}
	// Read view draws no caret: its keys move the view. The table has a current cell.
	if view_key(app, doc, t, w, cmd, ev, rows) {return}
	// Enter in the search field finds; in the replace field it replaces.
	if doc != nil && command_edits_text(cmd) && !(cmd == .Find_Confirm && (doc.find.field == 0 || doc.find.hide.row)) && !edit_may_begin(app, doc) {
		typed_held_command(app, doc, cmd)
		return
	}
	// Every caret command ends with the caret on screen (the frame reads the request).
	if doc != nil && command_shows_caret(cmd) {doc.fsel.reveal = true}
	if doc != nil && block_active(doc) && carets_from_block(app, doc, w, t, cmd) {return}
	if doc != nil && carets_on(doc) && carets_command(app, doc, cmd, ev, w, t, rows) {return}
	// A live rectangle is only meaningful to the handful of commands that know
	// about it. Every OTHER document-mutating command edits at doc.cursor
	// through a path that writes doc.cursor directly rather than via set_cursor
	// (doc_insert_text, doc_move_lines), so the block_clear set_cursor performs
	// on an ordinary caret move never runs -- and the rectangle is left holding
	// byte offsets describing rows the edit has since moved. A following Ctrl+X
	// would then cut bytes the user never saw highlighted, which is the one
	// outcome this whole feature is built to make impossible. Drop the
	// rectangle first; the edit itself is unchanged.
	//
	// The exceptions handle it themselves: Backspace/Delete_Fwd edit the
	// rectangle, Cut clears it in block_cut_delete, Undo/Redo clear it in
	// apply_snapshot (doc.odin) because a restored tree may not have the rows
	// at all, and Insert_Tab -- the owner's call -- edits the rectangle exactly
	// like a typed character does (see the .Insert_Tab case below) rather
	// than clearing it and falling through to a single tab at the caret.
	// Insert_Newline, Paste and the word keys are not on it: the rectangle has become
	// carets by now (carets_from_block), and is only still here when that was refused.
	//
	// Sort_Lines / Sort_Lines_Desc / Remove_Duplicate_Lines are on the list for
	// the opposite reason to the rest of it: not because they edit the rectangle,
	// but because the collapse this branch performs is what made them dangerous.
	// Every other command here acts at the caret or on one line, so flattening the
	// selection first costs a line at worst; these read the selection as their
	// SCOPE, so a collapsed selection silently promoted them to the whole
	// document. They refuse in sort_lines_dispatch instead, and reaching that
	// refusal with the rectangle intact is the whole point of the exception.
	//
	// Unwrap_Lines / Reflow_Paragraph join them for the same reason with a
	// different worst case: a collapsed selection does not promote them to the
	// document (they fall back to the paragraph at the caret, which is bounded),
	// but it does silently change WHICH paragraph they act on -- the rectangle's
	// caret row rather than the rows the user drew. Refusing is the honest answer
	// to a gesture that means a column and a command that only speaks paragraphs.
	//
	// Alt+Shift+Up and Down run the Move Line commands, and with Shift those move the
	// rectangle's corner and no line. Ending the rectangle here is why it never grew
	// past two rows.
	extends := ev.shift && (cmd == .Move_Line_Up || cmd == .Move_Line_Down)
	if doc != nil && block_active(doc) && command_mutates_doc(cmd) && !extends {
		#partial switch cmd {
		case .Backspace, .Delete_Fwd, .Cut, .Undo, .Redo, .Insert_Tab,
		     .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines, .Unwrap_Lines, .Reflow_Paragraph,
		     // Refuse in line_cmd_dispatch, with the rectangle intact.
		     .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace:
		case:
			block_clear(doc)
			// Belt and braces for the invariant block_collapse_linear
			// (block.odin) establishes at the other end: nothing may leave a
			// linear selection live underneath a rectangle, because the
			// rectangle is what was DRAWN and this branch is exactly where
			// the command that follows (.Insert_Newline, .Paste,
			// .Delete_Word_Back, .Move_Line_*) would run against
			// doc.anchor..doc.cursor and delete it. With the gestures now
			// collapsing on success this is unreachable, which is the point:
			// if a future selection path forgets, the damage stops here
			// rather than reaching doc_insert_text.
			block_collapse_linear(doc)
		}
	}
	switch cmd {
	// --- editor ---
	case .Cursor_Left:
		doc_cursor_left(doc, ev.shift)
	case .Cursor_Right:
		doc_cursor_right(doc, ev.shift)
	case .Cursor_Up:
		doc_cursor_up(doc, t, ev.shift)
	case .Cursor_Down:
		doc_cursor_down(doc, t, ev.shift)
	case .Cursor_Home:
		doc_cursor_home(doc, ev.shift)
	case .Cursor_End:
		doc_cursor_end(doc, ev.shift)
	case .Word_Left:
		doc_word_left(doc, ev.shift)
	case .Word_Right:
		doc_word_right(doc, ev.shift)
	case .Page_Up:
		doc_cursor_page(doc, t, -1, rows, ev.shift)
	case .Page_Down:
		doc_cursor_page(doc, t, 1, rows, ev.shift)
	case .Backspace:
		// A live rectangle takes priority, exactly as it does for Copy and Cut
		// below. At zero width it is N carets and this deletes one cell to the
		// left of every one of them; with width it deletes the rectangle.
		if block_active(doc) {
			if !block_delete(doc, t, false) {block_edit_note(app)}
		} else {
			doc_backspace(doc)
		}
	case .Delete_Fwd:
		if block_active(doc) {
			if !block_delete(doc, t, true) {block_edit_note(app)}
		} else {
			doc_delete_fwd(doc)
		}
	case .Delete_Word_Back:
		doc_delete_word_back(doc)
	case .Delete_Word_Fwd:
		doc_delete_word_fwd(doc)
	case .Insert_Time_Date:
		doc_insert_text(doc, transmute([]u8)plat.clock_text(context.temp_allocator))
	case .Insert_Newline:
		doc_insert_newline(doc)
	case .Insert_Tab:
		// Tab arrives as WM_CHAR 0x09 too, but the char path filters control
		// characters, so the binding is what actually inserts it. A live
		// rectangle routes through block_replace exactly like a typed
		// character does in editor_input_rune -- one tab on every spanned row
		// (or, at zero width, one tab at each of N carets) -- so Tab inherits
		// everything already proven about block_replace/block_apply: bottom-
		// up ordering, one undo step for the whole rectangle, the
		// BLOCK_EDIT_MAX_LINES row cap, and virtual-space padding on rows
		// shorter than the rectangle's left edge. The owner's call (asked and
		// answered): this is what VS Code and Sublime do, and it is the
		// natural companion to the existing prefix-typing behavior.
		if block_active(doc) {
			if !block_replace(doc, t, []u8{'\t'}) {block_edit_note(app)}
		} else {
			doc_insert_rune(doc, '\t')
		}
	case .Doc_Start:
		doc_start(doc, ev.shift)
	case .Doc_End:
		doc_end(doc, ev.shift)
	case .Undo, .Redo:
		if !table_undo_allowed(doc, cmd) {
			if cmd == .Undo {doc_undo(doc)} else {doc_redo(doc)}
		} else if r := table_undo(doc, cmd == .Redo); !table_undo_kept(r) {
			// The restore happened; re-applying the sort or filter to it was refused.
			// Say which and why, rather than show the file's own order as though it
			// were the view the user had.
			app_note(app, table_undo_note(r))
		}
	case .Select_All:
		// The preview owns Ctrl+A whenever it is the pane being read. Only one
		// selection is ever live (doc.md_sel_on), so this is a check rather than a
		// contest between two highlights.
		//
		// IN SPLIT it owns it only when the preview ALREADY holds the selection --
		// the same precedence .Copy uses two arms below, and for the same reason:
		// with both panes on screen, the live highlight is the only evidence of
		// which one the reader is working in. Ctrl+A with the caret in the editor
		// and nothing selected in the preview still means the editor.
		//
		// This is what makes the preview's context menu row (menu.odin's
		// preview_menu_items) act on the preview in Split, in the flow that
		// matters: select something, right-click it, Select All to widen. The
		// residue, stated rather than hidden: a COLD right-click in a Split
		// preview -- no selection anywhere -- still selects the editor's text.
		// Fixing that properly needs a pane-focus concept the product does not
		// have, and a near-duplicate Command_Id for one menu row is the kind of
		// option principle 3 exists to refuse.
		if doc != nil && doc.kind == .Text && (doc.md_mode == .Preview || (doc.md_mode == .Split && md_pdoc(doc).md_sel_on)) {
			md_preview_select_all(md_pdoc(doc))
			doc.anchor = doc.cursor // drop the editor's, per the one-selection rule
		} else {
			doc_select_all(doc)
		}
	case .Copy:
		// A live PREVIEW selection takes priority, and can only be live when the
		// editor's is not -- taking either one clears the other, so there is never
		// a question of which highlight Ctrl+C meant.
		if doc != nil && md_pdoc(doc).md_sel_on {
			// A BARE CLICK in the preview sets md_sel_on with both ends equal. That
			// is an empty selection, and copying it is a no-op that says nothing --
			// it used to fall into the error below and report a zero-width
			// selection as "too large for the clipboard".
			// md_sel_ok is the one producer of "has width", the same question the
			// context menu grays its Copy row on.
			if !md_sel_ok(md_pdoc(doc)) {return}
			if rc := active_render_ctx; rc != nil && rc.window != nil {
				if s, sok := md_preview_sel_text(rc.gfx, t, md_pdoc(doc), rc.px, f32(rc.window.width), f32(rc.window.height), app.settings.split_frac); sok && s != "" {
					if !plat.clipboard_set_text(w.hwnd if w != nil else nil, s) {app_error(app, clip_fail_text(.None, false))}
				} else {
					// Loud rather than a silent no-op: the only way this fails is
					// the MD_COPY_MAX refusal, and a Ctrl+C that quietly does
					// nothing reads as a broken clipboard.
					app_error(app, "Could not copy: the selection is too large for the clipboard")
				}
			}
			return
		}
		// A live rectangle takes priority over the linear selection: the two
		// are mutually exclusive in practice, but block_active is the flag
		// that means "the user is column-selecting", the same predicate
		// block_selection_rects uses to pick between the two draws.
		if block_active(doc) {
			if s, ok := block_text(doc, t); ok {
				if s != "" {
					if ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd, s); ok {
						clip_parts_keep(doc, s)
						clip_inexact_note(app, nuls, stray, false)
					} else {
						app_error(app, clip_fail_text(why, false))
					}
				}
			} else {
				// Refuse rather than put a partial rectangle on the
				// clipboard while reporting success -- either a row could
				// not be resolved, or the rectangle spans more than
				// BLOCK_EDIT_MAX_LINES rows (block_text, block.odin).
				app_note(app, fmt.tprintf("The column was not copied. A row could not be read, or the selection has more than %d rows.", BLOCK_EDIT_MAX_LINES))
			}
		} else if s := doc_selected_text(doc, context.temp_allocator); s != "" {
			// The return value used to be dropped, so a clipboard that refused
			// the text (05-04's invalid UTF-8 makes that reachable) was a Ctrl+C
			// that silently did nothing. Filter-selection spec.
			if ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd, s); ok {
				clip_inexact_note(app, nuls, stray, false)
			} else {
				app_error(app, clip_fail_text(why, false))
			}
		}
	case .Cut:
		if block_active(doc) {
			if s, ok := block_text(doc, t); ok {
				// Delete only what reached the clipboard: a refused copy used to
				// fall through to the delete below (data safety 1, A6).
				if s != "" {
					cok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd, s)
					if !cok {
						app_error(app, clip_fail_text(why, true))
						return
					}
					clip_parts_keep(doc, s)
					clip_inexact_note(app, nuls, stray, true)
				}
				// block_cut_delete runs even when s == "" (a single
				// all-short row has nothing to copy) -- it always clears
				// the block on a non-refusal, empty rectangle or not, so a
				// Cut collapses the rectangle to a caret the same way every
				// other path does. Gating the delete on s != "" left an
				// all-short single-row rectangle live after Cut (block.odin,
				// block_cut_delete's own comment).
				if !block_cut_delete(doc, t) {
					// Refuses only if something changed between block_text's
					// own check above and this call -- report it rather than
					// silently leaving the clipboard write (if any) as the
					// only visible effect of a Cut that deleted nothing.
					app_note(app, fmt.tprintf("The column was not cut. A row could not be read, or the selection has more than %d rows.", BLOCK_EDIT_MAX_LINES))
				}
			} else {
				app_note(app, fmt.tprintf("The column was not cut. A row could not be read, or the selection has more than %d rows.", BLOCK_EDIT_MAX_LINES))
			}
		} else if s := doc_selected_text(doc, context.temp_allocator); s != "" {
			// Delete ONLY if the copy actually landed. A Cut whose clipboard write
			// failed used to delete the selection anyway, so the text existed in
			// neither place -- data loss on a path as ordinary as another app
			// holding the clipboard for a moment, or a stray high byte making the
			// UTF-16 conversion refuse.
			if ok, nuls, why, stray := plat.clipboard_set_text_nuls(w.hwnd, s); ok {
				doc_backspace(doc) // deletes the selection
				clip_inexact_note(app, nuls, stray, true)
			} else {
				app_error(app, clip_fail_text(why, true))
			}
		}
	case .Paste:
		clip := plat.clipboard_read(w.hwnd, context.temp_allocator)
		if clip.why == .No_Memory {doc.no_memory = true}
		if s := clip.text; s != "" {
			// The Windows clipboard is CRLF by convention, so pasting into an LF
			// file mixed the endings silently -- through the most common way
			// multi-line text enters a buffer. Copy and Cut are deliberately NOT
			// converted: what leaves the document is what the document holds, and
			// rewriting on the way out would corrupt a paste into another editor.
			norm := base.convert_line_endings(transmute([]u8)s, doc.eol, context.temp_allocator)
			if norm == nil && len(s) > 0 {
				doc.no_memory = true
				break
			}
			was_empty := doc.pt.length == 0
			// Never typed in: no edit of any kind yet (every edit bumps revision,
			// so typing and deleting it again does not count as fresh).
			fresh := was_empty && doc.revision == 0
			if !doc_insert_text(doc, norm) {break}
			// An untitled buffer gets one look at its content: the first paste
			// into it while empty (doc_type_resolve bounds it). Typing never does.
			// Markdown is called only on a never-typed tab, and said quietly.
			if was_empty && doc_type_resolve(doc, .Pasted_Into_Empty, fresh) {
				app_note(app, "This text looks like Markdown, so Newtpad shows it as Markdown. To change that, use View > File type.")
			}
			if clip.replaced > 0 {app_note(app, paste_replaced_text(clip.replaced))}
		}
	case .Save:
		p := doc.path
		if r := save_run_of(doc); r != nil {
			p = strings.clone(r.path, context.temp_allocator) // the name it is getting
		} else if p == "" {
			if np, ok := plat.file_save_dialog(w.hwnd, save_as_name(doc)); ok {
				p = np
			}
		} else {
			// doc_save_err frees doc.path (doc.odin), and p aliases that buffer on a
			// re-save -- so report_save formatted freed memory, on the most-used
			// command, and worst on the failure path: the dialog whose whole job is
			// naming the file that would not save is the one reading it. Give p the
			// same lifetime the dialog branch already has.
			p = strings.clone(p, context.temp_allocator)
		}
		if p != "" {
			save_request(app, doc, p, w)
		}
	case .Save_As:
		if save_run_busy(app, doc) {break}
		if p, ok := plat.file_save_dialog(w.hwnd, save_as_name(doc)); ok {
			save_request(app, doc, p, w)
		}
	case .Find_Open:
		// Ctrl+F means "search", including as the way out of filter view (Ctrl+L):
		// pressing it while filtering used to hit Find_Close and drop to the
		// viewport instead of switching to the normal search. Always leave filter
		// mode and focus the query; Escape is the way to close find.
		had := focus_in_field(app, doc)
		filter_end(doc)
		find_open_keyed(doc, false, had)
		focus_chrome_leave(app)
	case .Replace_Open:
		find_open_keyed(doc, true, focus_in_field(app, doc))
		focus_chrome_leave(app)
		if !find_replace_row(doc) {app_note(app, REPLACE_VIEW_NOTE)}
	case .Filter_Open:
		// The seed and the keyboard's place are read first: once the filter is on, the
		// text is not on the screen, so it has neither.
		seed, has := find_seed(doc)
		had := focus_in_field(app, doc)
		// The menu's row has a check mark while the filter is on, and picking a checked
		// row takes the mark off, as Ctrl+L does. Not when the field is still empty and a
		// word was named (the text's context menu): then the row says what to show.
		if doc.filter && doc.find.active && command_named(ev) && (doc_filtering(doc) || !has) {
			command_dispatch(.Find_Toggle_Filter, ev, app, w, t, rows)
			return
		}
		// Arm the filter and open find. With no query yet there is nothing to
		// filter, so the view stays whole until matches arrive — which is what
		// makes this filter-as-you-type rather than a blank screen.
		//
		// The filter is set FIRST, through find_set_filter (the one path in), and
		// the search starts with the jump-to-nearest-match already spent. Opening
		// the filter means "show me all of them", so the list starts at the top
		// -- or, after an Enter jump, at the place it was left (filter_return).
		// 09-10: this used to run find_open first and set `jumped` after it, by
		// when a file small enough to search in-line had already moved the caret.
		find_set_filter(doc, true, restore = false)
		find_open_seeded(doc, doc.find.active && doc.find.replace_mode, seed, has, no_jump = true)
		if !had {field_select_all(&doc.find.fstate[0], doc.find.query[:])}
		focus_chrome_leave(app) // a button of the card is no button of the bar
		// The restore waits for find_open's run, which re-publishes the rows (and
		// bumps filter_gen -- the revision check is what keeps the selection): it
		// resolves now, or from find_merge once the worker gets there.
		filter_return_apply(doc)
	case .Goto_Line:
		// Go-to-line lives in the palette as its ':' mode. Routing it through a
		// real command makes it findable by name and bindable; the palette closes
		// and reopens itself in that mode.
		palette_open(app)
		palette_input_rune(app, ':')
	case .Set_File_Type:
		// The type picker, for THE ACTIVE DOCUMENT -- pinned by generation when
		// it opens, so the pick cannot land on another tab (audit U-04's shape).
		palette_open_pick(app, .File_Type)
	case .Open_Link:
		// The keyboard route to what Ctrl+click does, so links are not a mouse-only
		// feature and the action shows up in the palette by name. Scans only the
		// caret's own line rather than the viewport.
		//
		// It also had the same silent return the Ctrl+click path did, with no
		// decoration in front of it to have filtered the target first:
		// link_at_cursor reports whatever links_scan finds on the caret's line.
		// link_follow says so rather than swallowing it.
		if line, l, found := link_at_cursor(doc); found {
			link_follow(app, t, w, doc, line, l)
		}
	case .Clear_Selection:
		doc.anchor = doc.cursor
		// Escape clears a normal selection; it must drop a live column
		// rectangle the same way, or it survives invisibly after the caret
		// looks like it has none.
		if block_active(doc) {block_clear(doc)}
	case .Move_Line_Up:
		// Shift isn't part of the chord (Binding has no shift field -- see
		// the comment above default_bindings), so Alt+Up and Alt+Shift+Up
		// both dispatch here; the action tells them apart. Shift held means
		// extend the column rectangle up a row instead of moving the line --
		// bare Alt+Up is unchanged from before this feature existed.
		if ev.shift {
			block_extend_dispatch(app, doc, t, -1, 0)
		} else {
			doc_move_lines(doc, -1)
		}
	case .Move_Line_Down:
		if ev.shift {
			block_extend_dispatch(app, doc, t, 1, 0)
		} else {
			doc_move_lines(doc, 1)
		}
	case .Block_Extend_Left:
		// Alt+Left carries no shift bit in the chord either (same reason as
		// Move_Line_Up above), and this binding used to not exist at all --
		// so a bare Alt+Left must keep doing nothing, exactly as an unbound
		// key does. Only Alt+Shift+Left may act.
		//
		// command_named is the escape hatch for the route that has no chord to
		// protect: both of these are in the palette, and palette_execute
		// dispatches a zero Key_Event, so on the shift test alone they were rows
		// that ran and did nothing. Their Up/Down siblings below never needed the
		// gate and so never grew the hole.
		if ev.shift || command_named(ev) {block_extend_dispatch(app, doc, t, 0, -1)}
	case .Block_Extend_Right:
		if ev.shift || command_named(ev) {block_extend_dispatch(app, doc, t, 0, 1)}
	case .Block_Extend_Up:
		// Unreachable from the default keymap (Alt+Up already means
		// Move_Line_Up, handled above) -- reachable only from the palette or
		// a future user rebind. There is no bare-key behavior to preserve
		// here, unlike Left/Right, so no shift check is needed.
		block_extend_dispatch(app, doc, t, -1, 0)
	case .Block_Extend_Down:
		block_extend_dispatch(app, doc, t, 1, 0)
	case .Block_Extend_Page_Up:
		block_extend_dispatch(app, doc, t, -max(rows - 1, 1), 0)
	case .Block_Extend_Page_Down:
		block_extend_dispatch(app, doc, t, max(rows - 1, 1), 0)
	case .Stop_Following:
		if doc_filtering(doc) {filter_scroll(doc, t, -(rows - 1), rows)} else {doc_scroll(doc, t, -(rows - 1), rows)}
	case .Bookmark_Toggle:
		// No note on success: the mark appears in the margin on the caret's own
		// row, which is on screen by definition, so a status line saying the
		// same thing is noise. The refusal DOES get one -- it is the caret's
		// line start being further than BOOKMARK_LINE_CAP away (one enormous
		// line), the same bound and the same "say so rather than guess" as
		// block_extend's .Caret_Unresolved, and a silent no-op reads as a dead
		// key.
		if _, ok := doc_bookmark_toggle(doc); !ok && doc != nil && doc.kind == .Text {
			app_note(app, "Bookmarks are not available here. The line is too far into a very large file.")
		}
	case .Bookmark_Cycle:
		// ev.shift is the direction. It is not in the chord and cannot be (see
		// Bookmark_Cycle's comment on Command_Id), so this is the only place the
		// two directions are distinguished.
		if !doc_bookmark_cycle(doc, ev.shift) && doc != nil && doc.kind == .Text {
			app_note(app, "No bookmarks. Press Ctrl+F2 to set one.")
		}
	case .Duplicate_Line, .Delete_Line, .Join_Lines, .Toggle_Line_Comment, .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace:
		line_cmd_dispatch(app, doc, cmd)
	case .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		carets_make_command(app, doc, t, cmd)
	case .Reopen_Closed_Tab:
		// (.Gone: app_open_path says why.)
		if r, _ := closed_reopen(app); r == .Empty {app_note(app, "No closed tabs to reopen.")}
	case .Open_Recent:
		if !palette_open_recent(app) {app_note(app, "No recent files.")}
	case .Sort_Lines:
		sort_lines_dispatch(app, doc, .Ascending)
	case .Sort_Lines_Desc:
		sort_lines_dispatch(app, doc, .Descending)
	case .Remove_Duplicate_Lines:
		sort_lines_dispatch(app, doc, .Dedupe)
	case .Unwrap_Lines:
		reflow_dispatch(app, doc, t, 0) // 0 columns: join, never break
	case .Reflow_Paragraph:
		reflow_dispatch(app, doc, t, app.settings.reflow_col)
	case .Format_Document:
		// VS Code's Format Document. The owner asked for it 2026-07-30 with a .log file
		// that is one unreadable line and a tasks.json showing the wanted result,
		// then for CSS/SCSS and XML on 2026-08-02. It EDITS the buffer -- undoable,
		// like any other edit -- rather than rendering a view, which is what "format
		// this file" means everywhere else and what he chose.
		//
		// ONE command for three languages, dispatching on format_kind_for: one
		// chord, one menu row, and the note says which formatter ran so it is never
		// a mystery. JavaScript is deliberately not among them -- see
		// the project notes; it needs a parser, not a token re-emitter.
		if doc == nil {break}
		// A whole-buffer rewrite: an open grid cell commits first, or its captured
		// span would name bytes the formatter moved and table_edit_line_intact would
		// then drop the typed text on the next commit (table_edit_settle).
		table_edit_settle(doc)
		// A CEILING, and it is the price of editing rather than viewing -- measured,
		// see FORMAT_MAX. Refusing loudly is the house style: the sort refuses past
		// 100,000 rows and says so, and a formatter that instead froze for a minute
		// on a 2 GB minified log would be the worse failure.
		if format_too_large(doc.pt.length) {
			app_note(app, fmt.tprintf("The file is too large to format. The limit is %d MB.", FORMAT_MAX / (1024 * 1024)))
			break
		}
		// THE HEAP, with explicit frees -- not the frame's temp allocator. Both of
		// these are file-sized (the output is the larger of the two, since indent is
		// what this adds), and the temp arena is freed but never SHRUNK: one format
		// of a 60 MB file would leave a ~190 MB high-water mark for the rest of the
		// process's life. It is also what a sabotage pass found here -- with the
		// ceiling removed, the failure was not the size guard but the temp arena
		// refusing the allocation, which then surfaced as "not valid JSON".
		kind := format_kind_for(doc)
		if kind == .None {
			app_note(app, "Nothing to format. Format works on JSON, CSS and XML.")
			break
		}
		src, have := base.pt_collect(&doc.pt, context.allocator)
		if !have {
			app_note(app, FORMAT_NO_MEMORY_NOTE)
			break
		}
		// Zeros where a read was refused are not the text, and a formatter that takes
		// them for content would write them. Peeked: the frame's recovery needs the flag.
		if base.pt_faulted(&doc.pt) {
			delete(src)
			app_note(app, "Could not format. A part of the file could not be read.")
			break
		}
		// The tab width, in spaces. The owner's call: the output matches how the editor
		// is already set up rather than hard-coding two. All three formatters take
		// it, so the file type does not change how the result is indented.
		tabw := plat.text_tab_width(t)
		out: []u8
		at, what, why := 0, "", ""
		limit := "" // the size or the memory stopped it, not the text
		meaning := false // the text is valid, but its spaces mean something
		switch kind {
		case .Json:
			e: base.Json_Error
			out, e, at = base.json_format(src, tabw, context.allocator, g_format_out_max)
			what, why = "JSON", base.json_error_text(e)
			limit = format_limit_note(e == .Output_Too_Large, e == .No_Memory)
		case .Css:
			e: base.Css_Error
			out, e, at = base.css_format(src, tabw, context.allocator, g_format_out_max)
			what, why, meaning = "CSS", base.css_error_text(e), e == .Changes_Meaning
			limit = format_limit_note(e == .Output_Too_Large, e == .No_Memory)
		case .Xml:
			e: base.Xml_Error
			out, e, at = base.xml_format(src, tabw, context.allocator, g_format_out_max)
			what, why, meaning = "XML", base.xml_error_text(e), e == .Changes_Meaning
			limit = format_limit_note(e == .Output_Too_Large, e == .No_Memory)
		case .Html:
			// Same errors and the same `at`, so it shares xml_error_text -- it is
			// xml_format with one more rule, not a second formatter.
			e: base.Xml_Error
			out, e, at = base.html_format(src, tabw, context.allocator, g_format_out_max)
			what, why, meaning = "HTML", base.xml_error_text(e), e == .Changes_Meaning
			limit = format_limit_note(e == .Output_Too_Large, e == .No_Memory)
		case .None:
		}
		// The formatters write LF. The text goes back with the line endings it had, and
		// before the compare below, or a formatted CRLF file would never be one.
		eol := eol_to_keep(src, doc.eol)
		if out != nil && (eol == .CRLF || base.find_byte(string(out), '\r') >= 0) {
			lf := out
			out = base.convert_line_endings(lf, eol, context.allocator)
			delete(lf)
			if out == nil {limit = FORMAT_NO_MEMORY_NOTE}
		}
		// COMPUTED BEFORE `src` IS FREED. This compared against `src` after the
		// delete below for one commit -- a use-after-free that the "already
		// formatted" test could not see, because freed memory usually still holds
		// the bytes that were in it.
		unchanged := out != nil && len(out) == len(src) && string(out) == string(src)
		// FREED IMMEDIATELY, not deferred. `out` is about twice `src` on real
		// minified JSON (measured: 128 MB in, 264 MB out), and doc_replace_range
		// below makes the piece tree's own copy of it -- so holding the source
		// across that call puts src + 2*out live at once. Dropping it here takes the
		// peak from 657 MB to 529 MB on that same file, for one moved line.
		delete(src)
		defer delete(out)
		if limit != "" {
			// Nothing is wrong with the text, so the caret stays where it is.
			app_note(app, limit)
			break
		}
		if out == nil {
			// MARKED, NOT SILENTLY REFUSED -- the rule the design applies to malformed CSV
			// rows. The caret goes to the offending byte so the reader is looking at
			// the problem rather than hunting for it, and the note names both what it
			// was read AS and what is wrong there -- the first matters now that three
			// formatters share one command.
			doc.cursor = clamp(at, 0, doc.pt.length)
			doc.anchor = doc.cursor
			// doc.top is left to the frame's own caret-follow
			// (doc_ensure_cursor_visible), which runs with the row counts this layer
			// does not have. Moving the caret is the whole request; scrolling to it
			// is what that pass already does for every other caret move.
			app_note(app, format_refused_text(doc, what, why, meaning))
			break
		}
		// Nothing to do, and saying so beats an undo entry that changes no bytes.
		if unchanged {
			app_note(app, "Already formatted.")
			break
		}
		if block_active(doc) {block_clear(doc)} // a rectangle cannot survive a whole-buffer rewrite
		if !doc_replace_range(doc, 0, doc.pt.length, out) {break}
		doc.eol, doc.eol_one = eol, true // every line break of the text is this one now
		doc.cursor, doc.anchor, doc.top = 0, 0, 0
		app_note(app, "Formatted.")
	case .Toggle_Wrap:
		// Refuse, with a reason, in the views that lay the document out
		// themselves and therefore ignore this flag entirely.
		//
		// It used to flip doc.wrap unconditionally. In the grid, in Markdown
		// Preview and in Markdown Split nothing reads the flag -- the grid draws
		// cells, markdown_draw replaces the text pass, and Split force-wraps via
		// doc_wraps regardless -- so Alt+Z was a key that did nothing, silently,
		// with no way to tell that from a broken build. The owner hit exactly that
		// and reported word wrap "wasn't toggling in the viewport".
		//
		// Refusing rather than flipping quietly is the point: a flip you cannot
		// see leaves the setting somewhere you did not choose, and you find out
		// when you leave the view. Same shape as block.odin's Wrap_On/Split_On
		// refusals, and each note names the key that gets you out, because "does
		// not apply here" is only useful with "here is how to leave here".
		if doc != nil && doc.kind == .Text {
			if doc.table {
				app_note(app, "Word wrap does not apply in the table view. Press Ctrl+T to go back to the text.")
				return
			}
			#partial switch doc.md_mode {
			case .Preview:
				app_note(app, "Word wrap does not apply in Read. Press Ctrl+M to change the view.")
				return
			case .Split:
				app_note(app, "Split always wraps. Press Ctrl+M to leave it.")
				return
			}
		}
		// Radio-like with field wrap: from a field-wrapped view,
		// Alt+Z gives word wrap, and Alt+Z again gives none.
		if doc.field_wrap {
			doc.field_wrap = false
			doc.wrap = true
			if doc_filtering(doc) {doc.filter_top_off = 0}
		} else {
			doc.wrap = !doc.wrap
		}
		doc_top_to_line_start(doc) // re-anchor top to a logical line start
		// Wrap changes what a rectangle's (line, cell) pair even means -- a
		// visual row stops being one logical line -- so a live block cannot
		// survive the toggle, the same reason the gesture itself refuses
		// while already wrapped (block_extend).
		if block_active(doc) {block_clear(doc)}
	case .Toggle_Field_Wrap:
		// Field wrap (fields.odin, the project notes): the same three refusals as Word
		// Wrap, for the same reason -- those views lay the document out
		// themselves -- each naming the key that leaves.
		if doc == nil || doc.kind != .Text {return}
		if doc.table {
			app_note(app, "Field wrap does not apply in the table view. Press Ctrl+T to go back to the text.")
			return
		}
		#partial switch doc.md_mode {
		case .Preview:
			app_note(app, "Field wrap does not apply in Read. Press Ctrl+M to change the view.")
			return
		case .Split:
			app_note(app, "Split always wraps. Press Ctrl+M to leave it.")
			return
		}
		// `doc.wrap` is left alone: it is the user's word-wrap choice underneath,
		// which turning field wrap off returns to.
		doc.field_wrap = !doc.field_wrap
		doc_top_to_line_start(doc)
		if block_active(doc) {block_clear(doc)}
		// The filter view's row offset is in the old rows; filter_clamp_top settles
		// the top on a real row next frame.
		if doc_filtering(doc) {doc.filter_top_off = 0}
		field_wrap_learn(app, doc) // per type, named types only (fields.odin)
		// Resolve now, so the status label is right on the very next frame.
		if doc.field_wrap {_ = doc_field_source(doc)}
	case .Toggle_Table:
		// Read-only grid view of a CSV/TSV. Re-anchor the top to a line start so a
		// row lands where the caret was, and pick the delimiter on first turn-on.
		if doc.kind == .Text && doc_can_table(doc) {
			// Don't leave an edit dangling -- and don't reorder for it either: the
			// off-branch below clears the sort, and the on-branch has none yet.
			if doc.table_editing {table_edit_commit(doc, resort = false)}
			// A rectangle cannot survive the toggle in either direction, the
			// same reason .Toggle_Wrap clears one. Table view is a grid of
			// cells with their own widths -- a (line start, cell) pair means
			// nothing there -- and, worse, the mutating-command guard above
			// RETURNS EARLY for every mutating command while doc.table is
			// set, so it never reaches the block-clear branch that would
			// otherwise drop a rectangle the buffer has moved out from under.
			// The whole-branch review's reproduction: Alt+drag on a CSV,
			// Ctrl+T, edit a cell (table_edit_commit splices through
			// doc_replace_range), Ctrl+T back, Ctrl+X -- and the cut took
			// bytes the user never saw highlighted. Identical shape to the
			// find_replace_all hole fixed earlier on this branch.
			if block_active(doc) {block_clear(doc)}
			// The place the user is at stays on the screen: the cell is where the caret is.
			if doc.table && table_cur_on_screen(doc, rows) || !doc.table && text_caret_on_screen(doc, rows) {
				doc.fsel.reveal = true
			}
			doc.table = !doc.table
			if doc.table {
				// The grid and a markdown view are mutually exclusive -- Split
				// force-wraps and the table guard above blocks every mutating
				// command, so a document in both is the state view.odin calls
				// undefined and doc_view_apply refuses to restore. Both gates
				// short-circuit true for an untitled buffer, so Ctrl+T then
				// Ctrl+M on a scratch tab reached it live; session format 4
				// persists both fields, so a restart quietly resolved it while
				// the live case stayed broken. Turning markdown off needs no
				// care beyond the field: its only companion state is the
				// rectangle, cleared just above for both directions.
				doc.md_mode = .Off
				doc.table_delim = table_choose_delim(doc)
				doc_top_to_line_start(doc)
				doc.table_hscroll_px = 0 // the grid always opens at its left edge
				// BEFORE the widths, not after: table_compute_widths excludes line 0
				// from its type decision only when line 0 is a header, so it has to
				// know which this file is before it samples.
				table_headerless_resolve(doc, app.settings.table_header_mode)
				table_compute_widths(doc, t) // fix the columns now, so they don't shift on scroll
			} else {
				clear(&doc.table_widths) // recompute on next open (content may have changed)
				// Manual column widths last as long as the grid is open, no
				// longer: the next open re-samples, and the column at index 3
				// after an edit may not be the column the user narrowed.
				table_user_widths_clear(doc)
				// ...and so does the sort, by leave_table_view's written policy: it
				// is a property of the VIEW, so leaving the grid leaves the file's
				// own order. This is the PRIMARY way to leave and it was the one
				// path that did not clear -- so the sort silently came back on the
				// next Ctrl+T, accent arrow and summary text and all, with nothing
				// having said it survived. It also left table_sort_shift running an
				// O(rows) pass per keystroke in the plain text editor for any
				// document that had been in the grid once.
				table_view_reset(doc)
			}
			// Learn the family default so the next tabular file opens the same way.
			// Gated on remember_views: with it off the Settings value is a pin, not a
			// running average of what you last did. Also gated on the type coming
			// from the EXTENSION: doc_is_tabular is true for an untitled buffer, and
			// for a .txt whose content looked like CSV -- and the default this
			// teaches is applied to files named .csv, so only a file named that way
			// may teach it.
			if app.settings.remember_views && doc.type_src == .Extension && doc_is_tabular(doc) {
				app.settings.table_default = doc.table
				settings_save(app.settings)
			}
		} else if doc.kind == .Text {
			// Ctrl+T on a file whose type has no delimiter used to do nothing at
			// all: the menu row says why it is disabled, but a chord has no row.
			// The type is the gate, so the notice names it and the way to change it.
			app_note(app, fmt.tprintf("No table for %s. To get one, set View > File type to CSV or TSV.", FILE_TYPES[doc_file_type(doc)].name))
		}
	// The header menu's six rows (menu.odin's table_header_menu_items), all
	// aimed at the target's column (menu_cmd_col), the one the menu was opened on. Guarded
	// on doc.table, not just doc != nil: none of the four operations below
	// check it themselves (table.odin), and building a sort on a document that
	// is not in the grid would leave it live for table_sort_shift to carry on
	// every future edit -- the same O(rows)-per-keystroke cost .Toggle_Table's
	// own off-branch clears the sort to avoid, a few cases above.
	case .Table_Sort_Asc:
		if col, ok := menu_cmd_col(app, doc); ok {table_sort_set(doc, col, false)}
	case .Table_Sort_Desc:
		if col, ok := menu_cmd_col(app, doc); ok {table_sort_set(doc, col, true)}
	case .Table_Sort_Then_Asc:
		if col, ok := menu_cmd_col(app, doc); ok {table_sort_add(doc, col, false)}
	case .Table_Sort_Then_Desc:
		if col, ok := menu_cmd_col(app, doc); ok {table_sort_add(doc, col, true)}
	case .Table_Sort_Remove:
		if col, ok := menu_cmd_col(app, doc); ok {table_sort_drop(doc, col)}
	case .Table_Sort_Clear:
		// Clears and lands on the file's first row, like the third header click and
		// like the summary row's own clear (main.odin). Unlike the three paths that
		// clear because the grid is being LEFT, which keep their place for the text
		// view -- see table_sort_scroll_top.
		if doc != nil && doc.table {table_sort_clear(doc);table_sort_scroll_top(doc)}
	// --- the column filter ---
	case .Table_Filter_Open:
		if doc == nil || !doc.table {break}
		// Ctrl+L and the column filter are EXCLUSIVE, settled when this batch was
		// split off: Ctrl+L has its own render path, scroll model and banner, so a
		// column predicate riding inside it would mean one row set with two owners.
		if doc.filter {doc.filter = false}
		// BEFORE menu_filter_items, not after. menu_open_target clears the search box on
		// every open, and the row set below is built as an argument to it -- so
		// leaving the clear to menu_open_target would build the rows through the old
		// query and then hide the box that explains why half of them are missing.
		app.menu.query_len = 0
		col, cok := menu_cmd_col(app, doc)
		if !cok {break}
		// The dropdown's target: the same column, as the FILTER's surface.
		ftg := menu_header_target(app, col, .Table_Filter)
		// REOPENING THE SAME COLUMN KEEPS THE SELECTION. table_filter_open rescans
		// and re-ticks everything, so without this every reopen silently undid the
		// filtering that was just done -- and since the dropdown closes on a click,
		// reopening is exactly what you do to untick a second value. That is what
		// "it doesn't look like it actually filters anything" was:
		// the filter worked and was thrown away a moment later.
		if table_filtered(doc) && doc.table_filter.col == col {
			table_cell_done(doc)
			table_filter_stays(doc)
			menu_open_target(app, menu_filter_items(app), app.menu.ctx_x, app.menu.ctx_y, ftg, app.menu.ctx_kbd)
			break
		}
		// The list of the values, anchored where the header menu was, so the two read as
		// one gesture. In a large table it opens when it is ready (table_list_frame).
		if why := table_not_made(.Kept, table_filter_open(doc, col, true, {app.menu.ctx_x, app.menu.ctx_y}, app.menu.ctx_kbd)); why != "" {app_note(app, why)}
		table_list_frame(app)
	case .Table_Filter_Toggle:
		if doc == nil || !doc.table {break}
		// The row's payload, left on the menu by the pick -- the same shape the
		// target uses, and for the same reason: the command runs after the menu that
		// chose it has closed.
		table_filter_check(doc, app.menu.ctx_payload)
	case .Table_Filter_All:
		if doc == nil || !doc.table {break}
		// A three-way control, not a button: ticked means everything is showing, so
		// clicking it then hides everything. Untick-all is what you press before
		// picking two values out of two hundred, and without it that is 198 clicks.
		table_filter_check(doc, -1, all = true, set = app.filter_found[:] if app.menu.ctx_payload == MENU_ALL_FOUND else nil)
	case .Table_Filter_Clear:
		if doc == nil || !doc.table {break}
		table_filter_clear(doc)
		table_sort_scroll_top(doc)
	// --- the grid cell's menu (table_cell_ctx_items): the right-clicked CELL ---
	case .Copy_Cell, .Copy_Row:
		// What the row SHOWS (table_row_shown_line, the draw's own read): a cell
		// the editor refuses -- a continuation row, a capped row, an open quote --
		// still copies what is on screen there. Copy Row is the row's raw source
		// bytes; Copy Cell its unquoted value, split the way the draw splits it.
		if doc == nil || !doc.table {break}
		d, c, ok := menu_cmd_cell(app)
		if !ok {break}
		// On a marked block, the block (the row says "Copy cells" then).
		if b, bok := table_block(d); cmd == .Copy_Cell && bok && b.many && table_block_has(d, b, c.line, c.col) {
			table_copy(app, d, w, false)
			break
		}
		piece := table_row_whole(d, c.line, TABLE_CHECK_WAIT)
		if piece == .Quote_Unknown {piece = .None} // as table_block_text
		if piece == .None {
			at, k := 0, 0
			for f in base.csv_next_field(table_row_shown_line(d, c.line), table_delim_of(d), &at) {
				if f.open && (cmd == .Copy_Row || k <= c.col) {piece = .Open_Field}
				k += 1
			}
		}
		if piece != .None {
			app_note(app, table_piece_note(piece))
			break
		}
		s := table_shown_cell(d, c.line, c.col) if cmd == .Copy_Cell else table_row_shown_line(d, c.line)
		if !plat.clipboard_set_text(w.hwnd if w != nil else nil, s) {
			app_error(app, "Could not copy: the clipboard did not accept the text")
		}
	case .Table_Copy_Lost:
		table_lost_copy(app, w)
	case .Table_Filter_To_Value:
		// The cell's column, filtered to exactly the cell's value, through the
		// column filter's own machinery (table_filter_to_value): on a column with no
		// filter it opens one ticking only this value; on the filtered column it
		// re-ticks to only this value; on ANOTHER column it adds this column's value
		// to the live filter. Clear Filter removes all of it.
		if doc == nil || !doc.table {break}
		d, c, ok := menu_cmd_cell(app)
		if !ok {break}
		// Exclusive with Ctrl+L, as .Table_Filter_Open is: one row set, one owner.
		if d.filter {d.filter = false}
		if why := table_not_made(.Kept, table_filter_to_value(d, c.col, c.line)); why != "" {app_note(app, why)}
	case .Open_Link_At:
		// THE link the press found, from the target's own copy -- never the caret's
		// line (.Open_Link's rule), so a pick after the caret, the selection or the
		// scroll moved still opens what was right-clicked. A stale target refuses
		// like every other .Menu row. link_follow is the one route every link takes
		// (Ctrl+click, .Open_Link); in drive mode the shell launch is recorded by the
		// platform's gate, not executed.
		d, _, ok := menu_target_doc(app)
		if !ok || !app.menu.target.has_link || !menu_target_valid(app) {
			app_note(app, MENU_TARGET_STALE_NOTE)
			break
		}
		link_follow(app, t, w, d, menu_target_link_text(app), app.menu.target.link)
	case .Table_First_Row_Is_Data:
		// Unlike the six rows above it this names no column, so it is NOT in
		// command_needs_menu_target and can be run from the palette as well as from
		// the header menu.
		if doc != nil && doc.table {
			table_edit_commit(doc, resort = false)
			// THE ROW SET CHANGES: the sort goes, and a filter looks for its rows again. Kept as
			// they are, a visible row would be the line beside the one that is drawn, and the
			// cell editor writes through that.
			table_sort_clear(doc)
			view := table_view_hold(doc)
			// The person has now answered, so the mode stops being Auto and the
			// heuristic stops being consulted for this document.
			doc.table_header_mode = .Header if doc.table_headerless else .Data
			table_headerless_resolve(doc, app.settings.table_header_mode)
			if why := table_undo_note(table_view_put(doc, &view), ""); why != "" {app_note(app, why)}
			table_sort_scroll_top(doc)
			// ...and the columns re-fit: line 0 has moved between the band and the
			// data, so it now counts toward a different one of the two.
			clear(&doc.table_widths)
			table_compute_widths(doc, t)
			// Learn the family default on exactly the terms .Toggle_Table learns
			// its own: only while remembering is on, and only from a file with a
			// path (doc_is_tabular short-circuits true for an untitled buffer, so
			// without that an untitled scratch tab would teach a default from a
			// buffer that was never a real table).
			if app.settings.remember_views && doc.path != "" {
				app.settings.table_header_mode = doc.table_header_mode
				settings_save(app.settings)
			}
		}
	case .Toggle_Preview:
		// Cycle Off -> Preview -> Split -> Off. The preview scrolls in pixels from
		// its own anchor (doc.md_top); re-anchoring doc.top to a line start here is
		// what the frame's sync then maps onto it, so turning the preview on lands
		// it on the block the caret's line is in.
		if doc.kind == .Text && doc_can_markdown(doc) {
			next := Md_Mode.Preview
			switch doc.md_mode {
			case .Off:
				next = .Preview
			case .Preview:
				next = .Split
			case .Split:
				next = .Off
			}
			md_view_set(app, doc, next)
		} else if doc.kind == .Text {
			// The same silence as Ctrl+T's, on Ctrl+M: say which type closed the gate.
			app_note(app, fmt.tprintf("No preview for %s. To get one, set View > File type to Markdown.", FILE_TYPES[doc_file_type(doc)].name))
		}
	case .Md_View_Set:
		// View > Markdown view > Write / Split / Read: the mode
		// the picked row names, through the one writer Ctrl+M's cycle uses.
		if doc.kind == .Text && doc_can_markdown(doc) {
			md_view_set(app, doc, Md_Mode(clamp(app.menu.ctx_payload, 0, len(Md_Mode) - 1)))
		}
	case .File_Type_Set:
		// View > File type > a type, or "Detect automatically" (payload -1): the
		// palette pick's two writers, so the menu and the list cannot disagree.
		if doc.kind == .Text {
			p := app.menu.ctx_payload
			remembered := doc_type_detect(doc) if p < 0 else doc_type_set_user(doc, File_Type(clamp(p, 0, len(File_Type) - 1)))
			if !remembered {app_error(app, "Could not remember the file type: the settings folder is not writable")}
		}
	case .Theme_Set:
		// View > Theme > a name: what the Settings row does, by name.
		menu_theme_apply(app, app.menu.ctx_payload)
	case .Tab_Width_Set:
		// The footer's tab-size flyout: the Settings row's value,
		// set by name, through the same apply and save.
		app.settings.tab_width = clamp(app.menu.ctx_payload, plat.TAB_WIDTH_MIN, plat.TAB_WIDTH_MAX)
		if rc := active_render_ctx; rc != nil {settings_apply(rc)}
		settings_save(app.settings)
	case .Footer_Focus:
		if doc != nil && doc.kind == .Text {focus_region_set(app, doc, .Footer, t, w)}
	case .Footer_Leave:
		footer_focus_leave(app)
	case .Region_Next:
		if w != nil {focus_cycle(app, doc, t, w, -1 if ev.shift else 1)}
	case .Region_Leave:
		app.focus, app.note_more = {}, false
	case .Region_Item_Prev, .Region_Item_Next:
		if w == nil {break}
		back := cmd == .Region_Item_Prev || (ev.key == .Tab && ev.shift)
		focus_step(app, doc, t, w, -1 if back else 1)
	case .Region_Activate:
		if w == nil {break}
		if next := focus_activate(app, doc, t, w); next != .None {
			command_dispatch(next, {}, app, w, t, rows)
		}
	case .Footer_Prev, .Footer_Next, .Footer_Activate:
		if doc == nil || w == nil {break}
		F := doc_footer_layout(app, doc, t, f32(w.width), f32(w.height))
		if cmd != .Footer_Activate {
			footer_focus_step(app, &F, -1 if cmd == .Footer_Prev || (ev.key == .Tab && ev.shift) else 1)
			break
		}
		c, seg := footer_focused(app, &F)
		if next := footer_activate(app, doc, c, seg, f32(w.width), true); next != .None {
			command_dispatch(next, {}, app, w, t, rows)
		}
	case .Menu_Sub:
	// A submenu row picked: menu_run_pick opens the submenu and never dispatches
	// this. Here only so the switch stays total over the ids that reach it.

	// --- command palette ---
	case .Palette_Open:
		palette_open(app)
	case .Palette_Close:
		palette_close(app)
	case .Palette_Confirm:
		palette_execute(app, w, t, rows)
	case .Palette_Next:
		palette_move(app, 1)
	case .Palette_Prev:
		palette_move(app, -1)
	case .Palette_Backspace:
		palette_backspace(app)

	// --- the chrome fields' caret keys ---
	//
	// The palette first: it is modal, so while it is up it holds the keys even
	// with the find bar open underneath.
	case .Field_Left, .Field_Right, .Field_Home, .Field_End:
		mv := Field_Move.Left
		#partial switch cmd {
		case .Field_Right:
			mv = .Right
		case .Field_Home:
			mv = .Home
		case .Field_End:
			mv = .End
		}
		if app.palette.active {
			palette_field_move(app, mv, ev.shift)
		} else if doc != nil && doc.find.active {
			find_field_move(doc, mv, ev.shift)
		}
	case .Field_Delete:
		if app.palette.active {
			palette_field_delete(app)
		} else if doc != nil && doc.find.active {
			doc.fsel.focus = false // an edit takes the keyboard back to the field
			find_field_delete(doc)
		}

	// --- tabs ---
	case .Tab_New:
		app_new_scratch(app)
	case .Tab_Open:
		if p, ok := plat.file_open_dialog(w.hwnd); ok {app_open_path(app, p)}
	case .Tab_Close:
		request_close_tab(app, app.active, w)
	case .Wait_Save_Close:
		wait_save_close(app, doc, w)
	case .Tab_Next:
		app.kbd_tab_focus = true // reached the rail by keyboard: draw the ring
		app_switch_relative(app, -1 if ev.shift else 1) // Shift+Ctrl+Tab -> previous
	case .Tab_Prev:
		app.kbd_tab_focus = true
		app_switch_relative(app, -1)
	case .Tab_1, .Tab_2, .Tab_3, .Tab_4, .Tab_5, .Tab_6, .Tab_7, .Tab_8:
		app.kbd_tab_focus = true
		app_switch_to(app, int(cmd) - int(Command_Id.Tab_1) + 1)
	case .Tab_Last:
		app.kbd_tab_focus = true
		app_switch_to(app, 0)
	case .New_Window:
		new_window(app, w)
	case .Toggle_Full_Screen:
		plat.window_full_screen_toggle(w)
	case .Menu_Mode:
		menu_mode_toggle(app)
	case .Keyboard_Shortcuts:
		// The command list, each command with its key: nothing to keep in step with the
		// keymap, and a person can search it and run what they find.
		menu_close(app)
		palette_open(app)
		palette_input_rune(app, '>')
	case .Enc_UTF8:
		doc_set_encoding(doc, .UTF8)
	case .Enc_UTF16LE:
		doc_set_encoding(doc, .UTF16LE)
	case .Enc_CP1252:
		doc_set_encoding(doc, .CP1252)
	case .Reopen_UTF8:
		reopen_with_encoding(app, doc, w, .UTF8)
	case .Reopen_UTF16LE:
		reopen_with_encoding(app, doc, w, .UTF16LE)
	case .Reopen_CP1252:
		reopen_with_encoding(app, doc, w, .CP1252)
	case .Eol_LF:
		line_ending_dispatch(app, doc, .LF)
	case .Eol_CRLF:
		line_ending_dispatch(app, doc, .CRLF)

	case .Reload:
		// Discards unsaved edits, so confirm when there are any. The buffer is
		// still in the session backup at this point, which is what makes the
		// choice recoverable rather than terminal.
		if doc.path == "" || save_run_busy(app, doc) {break}
		// A user-asked reload: the confirm is keyed on `modified`, so an open grid
		// cell's text goes into the buffer first or it would be discarded unasked.
		table_edit_settle(doc)
		// The message box this replaced asked "Save changes?" and only No reloaded
		// (Yes did nothing at all). The question now says what it does: Reload or
		// Cancel, with Cancel focused (question_view).
		// Only for text the user would lose: a tab that is unsaved only because its file
		// changed shows an older version of it, and asked to be shown the new one.
		if doc.modified && (doc_edited(doc) || doc.recovered || doc.src_damaged) {
			question_ask(app, Question{kind = .Reload}, doc)
			break
		}
		if !reload_discarding(app, doc) {
			app_error(app, fmt.tprintf("Could not reload %s. The file could not be read.", doc_display_name(doc)))
		}

	case .Exit:
		// The close button's own way: unsaved text is kept for the next start, and
		// only text that cannot be kept is asked about (window_close_request).
		plat.window_request_close(w)

	// --- menu bar ---
	case .Menu_Close, .Menu_Next, .Menu_Prev, .Menu_Item_Next, .Menu_Item_Prev, .Menu_First, .Menu_Last, .Menu_Activate:
		// The menu's keys, one level at a time over the open chain (menu_key,
		// menu.odin): Esc and Left close a submenu before anything else, Right and
		// Enter open one.
		menu_key(app, cmd, ev, w, t, rows)
	case .Menu_Search_Back:
		// Returns false on every menu that has no search box, and on an empty one.
		// Nothing else happens either way: a Backspace over a menu is not an edit.
		menu_filter_query_back(app)
	// --- undo history ---
	case .History_Open:
		menu_close(app)
		history_open(app)
	case .History_Close:
		history_close(app)
	case .History_Next:
		history_move(app, 1)
	case .History_Prev:
		history_move(app, -1)
	case .History_Jump:
		history_activate(app)

	case .Zoom_In, .Zoom_Out, .Zoom_Reset:
		if rc := active_render_ctx; rc != nil {
			zoom_adjust(rc, 1 if cmd == .Zoom_In else (-1 if cmd == .Zoom_Out else 0))
		}

	// --- the Settings sheet (settings_sheet.odin) ---
	case .Font_Open:
		menu_close(app)
		sheet_open(app, true)
	case .Settings_Open:
		menu_close(app)
		sheet_open(app, false)
	case .Settings_Pick:
		sheet_pick(app, app.menu.ctx_payload)
	case .Settings_File_Edit:
		menu_close(app)
		settings_file_edit(app)
	case .Theme_Edit:
		theme_edit_current(app)
	case .Keys_Edit:
		keymap_edit_current(app)
	case .Rules_Edit:
		rules_edit_current(app)
	case .Open_Logs_Folder:
		// Logging has been on by default since 0.9.0 and had no command, no menu
		// entry and no mention anywhere in the UI -- the audit found a working
		// feature nobody could reach. diag_init creates this directory on every
		// launch, so the miss below is a real failure, not a first-run case.
		if dir, ok := session_root(); ok {
			logs, _ := filepath.join({dir, "logs"}, context.temp_allocator)
			if !plat.shell_open_folder(logs) {
				app_note(app, "Could not open the logs folder.")
			}
		} else {
			app_note(app, "Could not open the logs folder.")
		}
	case .Open_Recovered_Folder:
		// Unsaved texts Newtpad could not restore at a start (session.odin, spec). Newtpad's own folder, never a path from document text, so
		// path_auto_readable does not apply. Created first: the command is in the
		// palette before anything was ever rescued.
		if dir, ok := recovered_dir(); !ok || !plat.shell_open_folder(dir) {
			app_note(app, "Could not open the Recovered folder.")
		}
	// --- the tab strip's context menu ---
	//
	// All four resolve the tab through menu_target_tab -- its DOCUMENT, by gen --
	// the same producer the menu's own enabled predicates read, so a row cannot
	// paint live and then act on a different tab, or on a tab that has since been
	// closed and had its slot reused. A target that has gone is refused, aloud.
	case .Tab_Reveal:
		if d, _, ok := menu_cmd_tab(app); ok && d.path != "" {
			// Reveal, not open: the user asked to see where the file is, and
			// nothing we did executed it. Same call a non-text link resolves to.
			if !plat.shell_reveal(d.path) {
				app_note(app, "Could not show the file in File Explorer.")
			}
		}
	case .Tab_Copy_Path:
		if d, _, ok := menu_cmd_tab(app); ok && d.path != "" {
			if plat.clipboard_set_text(w.hwnd if w != nil else nil, d.path) {
				app_note(app, "Path copied.")
			} else {
				app_error(app, clip_fail_text(.None, false))
			}
		}
	case .Tab_Close_This:
		// Distinct from .Tab_Close, which is Ctrl+W and closes the ACTIVE tab. This
		// one closes the tab the menu was opened on, which is frequently not the
		// active one -- a right-click does not activate here.
		//
		// Through request_close_tab, so an unsaved tab still asks. The menu is a
		// second route to closing, not a second policy about unsaved work.
		if _, slot, ok := menu_cmd_tab(app); ok {request_close_tab(app, slot, w)}
	case .Tab_Close_Others:
		// Backwards over the slots: request_close_tab may remove a slot. A clean tab
		// closes now; each tab with unsaved text queues its own Close_Tab question
		// (in this order, so the questions come up right to left as the message
		// boxes did), and each is answered on its own -- Cancel on one keeps that
		// tab and leaves the others' questions standing, as Cancel on one message
		// box did. A save that fails is its own Error notice; they queue behind one
		// another (notice.odin), so no failure is reported as "the last of N".
		if keep, _, ok := menu_cmd_tab(app); ok {
			for i := len(app.docs) - 1; i >= 0; i -= 1 {
				if app.docs[i] == nil || app.docs[i] == keep {continue}
				request_close_tab(app, i, w)
			}
		}
	case .Open_Themes_Folder:
		// A user could not find where to put a .theme file, and the cause was more
		// specific than "it is undiscoverable": for them the folder did not EXIST.
		// theme.odin deliberately does not create it at startup -- a bare read of
		// settings.txt was mkdir-ing a themes/ folder for every user who had never
		// touched a theme -- so someone following the Settings row's advice found
		// nothing there and could not tell a wrong path from an empty right one.
		//
		// themes_dir_ENSURE, not themes_dir: asking for the folder is exactly the
		// moment it should come into existence, which is the distinction those two
		// procedures were split over. This is the first caller that is a user
		// action rather than a write.
		if dir, ok := themes_dir_ensure(); ok {
			if !plat.shell_open_folder(dir) {
				app_note(app, "Could not open the themes folder.")
			}
		} else {
			app_note(app, "Could not open the themes folder.")
		}
	case .Open_Languages_Folder:
		// Same shape as the themes folder: created on asking, and seeded with a
		// commented example.lang when it holds no definition, so the first thing a
		// user sees there is a file that works (langs.odin).
		if !langs_open_folder(app) {app_note(app, "Could not open the languages folder.")}

	// --- help ---
	case .Check_For_Updates:
		// Starts a worker and returns immediately. The request itself must never
		// run here: this is the UI thread, and a synchronous connect on a captive
		// portal would freeze the window for the whole timeout. update_poll (the
		// frame loop) surfaces the answer. See update.odin.
		menu_close(app)
		update_start(app)
	case .Update_Install:
		// A worker again: the download and the check never run on this thread.
		menu_close(app)
		update_apply_start(app)
	case .Update_Restart:
		menu_close(app)
		update_restart(app, w)
	case .Install_Newtpad:
		menu_close(app)
		install_run(app)
	case .Install_Decline:
		install_decline(app)
	case .License_Enter:
		menu_close(app)
		license_enter_clipboard(app, w)
	case .License_Remove:
		menu_close(app)
		license_remove(app)
	case .License_Buy:
		// The browser opens only here: a click on Buy (About, the reminder, the
		// update note) or the palette row. Never on its own.
		menu_close(app)
		license_buy(app)

	case .Context_Menu:
		context_menu_key(app, t, w)
	// --- find mode ---
	case .Find_Close:
		// ESC GOES BACK ONE STEP, and one press never loses a search. In the filter the
		// first one, from a field, gives the list the keyboard and the filter stays; the
		// next one ends it. With no line listed there is nowhere to go, and it ends at
		// once. The end button and the palette (no key) always end it. Either way the
		// text, its options and the place in the list stay in the tab, and Ctrl+L brings
		// them back.
		//
		// In the row where a hidden text is typed, Esc takes that row away and nothing else.
		if ev.key == .Escape && doc.find.hide.row && doc.find.field == 1 && find_field_has_keys(doc) && app.focus.region != .Find {
			hide_row_close(doc)
			return
		}
		if ev.key == .Escape && !find_list_has_keys(doc) && filter_focus_list(doc) {return}
		filter_end(doc)
		find_close(doc)
	case .Find_Backspace:
		// From the filter list too (its keys fall through to .Find's): the edit
		// goes to the search text, as a letter typed there does (find_list_to_field).
		find_list_to_field(doc)
		find_backspace(doc)
	case .Find_Paste:
		// Guarded on find being open, not on the chord. NOT because the palette
		// can reach it -- it cannot: the same change that added this command put
		// it on command_in_palette's exclusion list and no menu row dispatches
		// it, so Ctrl+V with the bar open is the only route in today. The guard
		// is here because "the only caller checks" is not an invariant, and the
		// thing on the other side of it is a clipboard read: with the bar shut
		// there is no field for the text to land in, and find_paste would refuse
		// it anyway, so opening the Windows clipboard first would be work done
		// for a refusal. Guard the effect where the effect is.
		if doc != nil && doc.find.active {
			find_list_to_field(doc) // as typing does
			if s, ok := plat.clipboard_get_text(w.hwnd, context.temp_allocator); ok {
				find_paste(doc, s)
			}
		}
	case .Find_Step_Next:
		// Read-only-safe by construction: stepping moves the caret and the view,
		// and writes nothing. That is why these are NOT on command_mutates_doc
		// while .Find_Confirm cannot be -- in the replace field that same command
		// splices the buffer, and these two never can.
		// Shift reverses it: F3 / Shift+F3 are one row. Through find_step, which
		// moves to the next tab with matches when Find in All Tabs is on.
		if doc.find.active {find_step_shown(app, doc, !ev.shift)} else {find_again(app, doc, !ev.shift)}
	case .Find_Step_Prev:
		if doc.find.active {find_step_shown(app, doc, false)} else {find_again(app, doc, false)}
	case .Find_Confirm:
		if doc.find.field == 1 && doc.find.hide.row {
			hide_row_commit(app, doc)
		} else if doc.find.field == 1 {
			// Replace is a buffer write, and this is the one that got away: it
			// cannot go on command_mutates_doc (in the SEARCH field the very same
			// command is find_next/find_prev, which a read-only view must still
			// allow), so the guard at the top of this proc never saw it. That made
			// the table guard's own claim -- "the only buffer write in table view is
			// table_edit_commit's single-field splice" -- false for as long as it has
			// been written, and it would have left the same hole open in Markdown
			// Preview. Refuse here, in the one arm that actually writes.
			//
			// Silent, matching every other refusal these two views make; the Enter
			// simply does nothing, exactly as it does for Backspace or Paste.
			if doc_read_only_view(doc) {return}
			replace_next(app, doc)
		} else {
			find_step_shown(app, doc, !ev.shift)
		}
	case .Hide_Lines:
		if doc == nil || doc.kind != .Text {break}
		if text, ok := hide_ctx_text(app); ok {hide_run(app, doc, text)} else {command_dispatch(.Hide_Type, ev, app, w, t, rows)}
	case .Hide_Type:
		if doc == nil || doc.kind != .Text {break}
		if doc_read_only_view(doc) {
			app_note(app, HIDE_VIEW_NOTE)
			break
		}
		if !doc.filter || !doc.find.active {
			// As the filter's own command, but no selection becomes the search text.
			find_set_filter(doc, true, restore = false)
			find_open_seeded(doc, false, "", false, no_jump = true)
			filter_return_apply(doc)
		}
		focus_chrome_leave(app)
		hide_row_open(doc)
	case .Hide_Confirm:
		if doc != nil {hide_row_commit(app, doc)}
	case .Hide_Edit:
		if doc == nil || !doc.find.active || !doc.filter {break}
		if doc_read_only_view(doc) { // it has no row to type in
			app_note(app, HIDE_VIEW_NOTE)
			break
		}
		focus_chrome_leave(app)
		hide_row_open(doc, app.menu.ctx_payload)
	case .Hide_Remove:
		if doc == nil {break}
		hide_remove(doc, app.menu.ctx_payload)
		if hide_list_open_now(app) {hide_list_again(app, doc)}
	case .Hide_Delete:
		if doc == nil || w == nil {break}
		if hide_list_open_now(app) {
			hide_remove(doc, app.menu.item)
			hide_list_again(app, doc)
			break
		}
		if menu_is_active(app) {break}
		if i, more := hide_focused(app, doc, w, t); i >= 0 && !more {
			hide_remove(doc, i)
			hide_focus_settle(app, doc, w, t, i)
		}
	case .Hide_List:
		if doc == nil || w == nil || !doc.find.active {break}
		if V := find_card(doc, t, f32(w.width), find_env(app, doc)); V.more.box.w > 0 {hide_list_open(app, doc, V.more.box, app.focus.region == .Find)}
	case .Hide_Clear:
		if doc == nil || doc.kind != .Text {break}
		if len(doc.find.hide.texts) == 0 {app_note(app, HIDE_NONE_NOTE)}
		hide_clear(doc)
	case .Find_Field_Toggle:
		// Tab, from a field or from the list: one place on in the round of Find --
		// the search field, the replace field, the list, then the buttons and the
		// chips (find_focus_walk). Shift+Tab goes back.
		back := ev.key == .Tab && ev.shift
		if w != nil {
			find_focus_tab(app, doc, t, w, -1 if back else 1)
		} else if find_replace_row(doc) && !find_list_has_keys(doc) {
			find_give_field_keys(doc, 1 - doc.find.field)
		} else {
			_ = filter_focus_list(doc)
		}
	case .Find_Toggle_Case:
		find_toggle_case(doc)
	case .Find_Toggle_Word:
		find_toggle_word(doc)
	case .Filter_Context_Toggle:
		// Anchored on the filter caret's row (a right-click has just placed it),
		// else the top row: that row stays where it is on screen and its
		// neighbors open around it. The menu's pick anchors on the pressed row
		// instead (menu_run_pick).
		filter_context_toggle(doc, t, rows)
		if !doc_filtering(doc) {app_note(app, "Nearby lines are on. They show in the filter view." if doc.find.show_context else "Nearby lines are off.")}
	case .Find_Toggle_Regex:
		// Reachable from the palette with find closed, where it would otherwise
		// flip an invisible mode and start a search worker for a UI that isn't on
		// screen. Open find so the state it changes is visible.
		if !doc.find.active {find_open(doc, false)}
		find_toggle_regex(doc)
	case .Find_Toggle_Filter:
		// Deliberately not gated on having matches. The search runs on a worker,
		// so on a large file there are none for the first frames — gating here
		// made Ctrl+L do nothing at exactly the moment it was most wanted. The
		// view falls back to unfiltered until matches exist (doc_filtering).
		// find_set_filter (find.odin) is the single path in and out of the
		// filter view -- it also drops a live column rectangle, and its comment
		// is where the reason lives. Clicking a filtered row leaves through the
		// same proc.
		focus_chrome_leave(app) // a button of the card is no button of the bar
		if doc.filter {
			filter_end(doc)
			if find_sel_is_current(doc) {doc.fsel.reveal = true} // the card shows the match it counts from
		} else {
			filter_back_on(doc)
		}
	case .Find_Replace_One:
		replace_dispatch(app, doc, w, false)
	case .Find_Replace_All:
		replace_dispatch(app, doc, w, true)
	case .Replace_Undo:
		if app != nil {replace_undo_run(app)}
	case .Find_Toggle_Replace_Mode:
		// The row that goes takes no letters any more, and the one that comes is there to
		// be used: from the list or a button, the field gets the keyboard.
		find_give_field_keys(doc, 0)
		focus_chrome_leave(app)
		if doc.filter && doc_read_only_view(doc) && !doc.find.all.on {
			app_note(app, REPLACE_VIEW_NOTE)
			return
		}
		doc.find.replace_mode = !doc.find.replace_mode
		if doc.find.replace_mode && doc.find.all.on && len(doc.find.query) > 0 {find_give_field_keys(doc, 1)} // the lines are there already
	case .Show_As_Text:
		// The filter bar's button over a table and in the reader, which show the whole
		// file: the text, and in it the lines that match.
		if doc.table {command_dispatch(.Toggle_Table, ev, app, w, t, rows)}
		if doc.md_mode == .Preview {md_view_set(app, doc, .Off)}
		find_give_field_keys(doc, 0)
		filter_show_current(doc)
	case .Find_Filter_Page_Up:
		if doc.filter {filter_scroll(doc, t, -(rows - 1), rows)}
	case .Find_Filter_Page_Down:
		if doc.filter {filter_scroll(doc, t, rows - 1, rows)}
	case .Filter_Jump:
		_ = filter_jump(doc)
	case .Filter_Focus_List:
		_ = filter_focus_list(doc)
	case .Filter_Focus_Field:
		find_give_field_keys(doc, doc.find.field if doc != nil else 0)
	case .Md_Toggle_Task:
		md_task_toggle_dispatch(app, doc, task_click, task_done)
	case .Html_Show_Remote_Images:
		html_allow(doc)
	case .All_Tabs_List:
		all_list_open(app, doc)
	case .List_Leave_Out, .List_Prev_Tab, .List_Next_Tab: // all_command
	case .Find_Toggle_All_Tabs:
		// From the palette or the menu with the bar shut, open it: the scope is
		// state of the bar, and changing it where it cannot be seen is the hidden
		// mode the chips exist to prevent (.Find_Toggle_Regex's rule).
		if find_all_toggle(app) && !doc.find.active {find_open(doc, false)}

	case .None:
	// unbound: ignore
	}
}
