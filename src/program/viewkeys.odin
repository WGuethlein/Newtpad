// Layer: program -- the caret's keys in the views that draw no caret (the table's are in
// table_cell.odin), what a key that writes says there, and which commands show the caret.
package main

import fmt "src:say"
import plat "src:platform"

// Does `cmd` move the caret or edit at it? Then the caret is shown afterwards, also when
// its position did not change: Ctrl+Home after a scroll, from a caret that is
// already there. (The frame shows a caret that DID move without being asked.)
command_shows_caret :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .Cursor_Left, .Cursor_Right, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End,
	     .Word_Left, .Word_Right, .Page_Up, .Page_Down,
	     .Block_Extend_Left, .Block_Extend_Right, .Block_Extend_Up, .Block_Extend_Down, .Block_Extend_Page_Up, .Block_Extend_Page_Down,
	     .Bookmark_Cycle, .Select_Next_Occurrence, .Select_All_Occurrences, .Add_Caret_Above, .Add_Caret_Below, .Remove_Last_Caret:
		return true
	case .Eol_LF, .Eol_CRLF: // every byte is rewritten, and nothing happens at the caret
		return false
	}
	return command_mutates_doc(cmd)
}

// A command that one press runs once: held down, the key would open window after window,
// turn something on and off as fast as the keyboard repeats, or change the whole text again
// and again (Replace all of "cat" with "cat cat" doubles it each time, and its Undo button
// takes back one round). What repeats is what goes on step by step: the caret, a typed letter,
// Backspace, Undo, Paste, the commands of one line, Replace (one match, and then the next).
command_runs_once :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .New_Window, .Toggle_Full_Screen, .Menu_Mode, .Keyboard_Shortcuts,
	     .Find_Replace_All, .Select_All_Occurrences, .Insert_Time_Date, .Toggle_Line_Comment, .Md_Toggle_Task,
	     .Sort_Lines, .Sort_Lines_Desc, .Remove_Duplicate_Lines, .Unwrap_Lines, .Reflow_Paragraph,
	     .Upper_Case, .Lower_Case, .Title_Case, .Trim_Trailing_Whitespace, .Format_Document, .Eol_LF, .Eol_CRLF:
		return true
	}
	return false
}

// The key that is down. ONE PRESS IS ONE RUN of such a command, whatever the way to it: its own
// key, Enter or Space on a button, a menu, the palette, the answer to a question. The repeats
// of that key do nothing at all until it is pressed again. They must not: what has the
// keyboard after the command is something else than before it, and they would act there.
Key_Held :: struct {
	repeat: bool, // the event of now is a repeat
	done:   bool, // the press ran a command that runs once
	chord:  bool, // the press was with Ctrl or Alt
}

// Every event that a key makes goes through here first. False: it is a repeat that does nothing.
key_held_event :: proc(app: ^App, ev: plat.Input_Event) -> bool {
	if ev.kind != .Key && ev.kind != .Char && ev.kind != .Sys_Char {return true}
	app.key_held.repeat = ev.repeat
	if !ev.repeat {
		app.key_held.done = false
		app.key_held.chord = ev.ctrl || ev.alt
	}
	// WHAT BEGAN WITH CTRL OR ALT NEVER TYPES. Of Ctrl+C or Ctrl+D held a moment too long, Ctrl
	// often goes up first: the repeats are a plain letter then (or Enter, or Tab), and it
	// replaced what was selected, at every caret. A caret key and Backspace may go on.
	if ev.repeat && app.key_held.chord && !ev.ctrl && !ev.alt {
		if ev.kind != .Key || ev.key == .Enter || ev.key == .Tab {return false}
	}
	return !app.key_held.done
}

// May `cmd` run now? (command_dispatch)
key_held_runs :: proc(app: ^App, cmd: Command_Id) -> bool {
	if app == nil || !command_runs_once(cmd) {return true}
	if app.key_held.repeat {return false}
	app.key_held.done = true
	return true
}

// Text typed in Read view, or an edit that a view does not take: say so, and name the key
// that leads to the text. Once for a row of keys, not a new notice for each.
@(optimization_mode = "favor_size")
view_read_only_note :: proc(app: ^App, doc: ^Document) {
	msg: string
	if doc.table {
		chord := command_chord(.Toggle_Table)
		msg = fmt.tprintf("This does not work in the table. Press %s to edit the text.", chord) if chord != "" else "This does not work in the table. Turn off Table view to edit the text."
	} else {
		chord := command_chord(.Toggle_Preview)
		msg = fmt.tprintf("This view is read-only. Press %s to write.", chord) if chord != "" else "This view is read-only. Choose Write in View > Markdown view."
	}
	if app_notice_active(app) && app.notice == msg {return}
	for w in app.notice_wait {if w.text == msg {return}}
	app_note(app, msg)
}

// A caret key in Read view, which draws no caret, moves the view; in the table it moves
// the current cell (table_cell.odin). True when it was taken. The document's caret is
// hidden in both, so no key may leave a selection behind that a later Copy or Delete acts
// on.
@(optimization_mode = "favor_size")
view_key :: proc(app: ^App, doc: ^Document, t: ^plat.Text, w: ^plat.Window, cmd: Command_Id, ev: plat.Key_Event, rows: int) -> bool {
	if doc == nil || doc.kind != .Text {return false}
	if doc.table {return table_cmd(app, doc, t, w, cmd, ev, rows)}
	if doc.md_mode == .Preview {return read_key(app, doc, t, cmd, rows)}
	return false
}

// Read view: a page less one line, a line, the top, the bottom. The keys that go
// sideways have nothing to do.
@(private = "file")
read_key :: proc(app: ^App, doc: ^Document, t: ^plat.Text, cmd: Command_Id, rows: int) -> bool {
	#partial switch cmd {
	case .Cursor_Left, .Cursor_Right, .Word_Left, .Word_Right:
		return true
	case .Page_Up, .Page_Down, .Cursor_Up, .Cursor_Down, .Cursor_Home, .Cursor_End, .Doc_Start, .Doc_End:
	case:
		return false
	}
	rc := active_render_ctx
	if rc == nil || rc.window == nil {return false}
	c, ok := md_scroll_ctx(rc.gfx, t, md_pdoc(doc), rc.px, f32(rc.window.width), f32(rc.window.height), app.settings.split_frac)
	if !ok {return true} // nothing laid out yet
	to: Md_Anchor
	line := md_wheel_px(&c)
	#partial switch cmd {
	case .Page_Up:
		to = md_scroll_px(&c, c.doc.md_top, line - c.pane)
	case .Page_Down:
		to = md_scroll_px(&c, c.doc.md_top, c.pane - line)
	case .Cursor_Up:
		to = md_scroll_px(&c, c.doc.md_top, -line)
	case .Cursor_Down:
		to = md_scroll_px(&c, c.doc.md_top, line)
	case .Cursor_End, .Doc_End:
		to = md_max_anchor(&c)
	}
	md_preview_scroll(doc, &c, t, to, rows)
	return true
}
