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
	     .Bookmark_Cycle, .Select_Next_Occurrence:
		return true
	case .Eol_LF, .Eol_CRLF: // every byte is rewritten, and nothing happens at the caret
		return false
	}
	return command_mutates_doc(cmd)
}

// A command that one press runs once: held down, the key would open window after window,
// or turn a mode on and off as fast as the keyboard repeats.
command_runs_once :: proc(cmd: Command_Id) -> bool {
	#partial switch cmd {
	case .New_Window, .Toggle_Full_Screen, .Menu_Mode, .Keyboard_Shortcuts:
		return true
	}
	return false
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
