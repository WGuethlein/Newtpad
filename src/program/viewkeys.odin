// Layer: program -- the caret's keys in the views that draw no caret (the table, Read
// view), what a key that writes says there, and which commands show the caret.
package main

import "core:fmt"
import base "src:base"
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

// Text typed, or an edit asked for, in a view that takes none: say so, and name the key
// that leads to the text. Once for a row of keys, not a new notice for each.
view_read_only_note :: proc(app: ^App, doc: ^Document) {
	msg: string
	if doc.table {
		chord := command_chord(.Toggle_Table)
		msg = fmt.tprintf("Click a cell to change it, or press %s to edit the text.", chord) if chord != "" else "Click a cell to change it, or turn off Table view to edit the text."
	} else {
		chord := command_chord(.Toggle_Preview)
		msg = fmt.tprintf("This view is read-only. Press %s to write.", chord) if chord != "" else "This view is read-only. Choose Write in View > Markdown view."
	}
	if app_notice_active(app) && app.notice == msg {return}
	for w in app.notice_wait {if w.text == msg {return}}
	app_note(app, msg)
}

// A caret key in a view with no caret: it moves the view. True when it was taken. The
// document's caret is hidden there, so no key may leave a selection behind that a later
// Copy or Delete acts on.
view_key :: proc(app: ^App, doc: ^Document, t: ^plat.Text, cmd: Command_Id, rows: int) -> bool {
	if doc == nil || doc.kind != .Text {return false}
	if doc.table {return grid_key(doc, t, cmd, rows)}
	if doc.md_mode == .Preview {return read_key(app, doc, t, cmd, rows)}
	return false
}

// The table. The page keys scroll it by a page of its rows. In file order the hidden
// caret goes along, on the same row of the screen, so the footer's line number and the
// way back to the text are where the reader is. A sorted or filtered table has no such
// order, so there the keys only scroll.
@(private = "file")
grid_key :: proc(doc: ^Document, t: ^plat.Text, cmd: Command_Id, rows: int) -> bool {
	indexed := table_indexed(doc)
	#partial switch cmd {
	case .Page_Up, .Page_Down:
	case .Doc_Start:
		if !indexed {return false}
		table_sort_scroll_top(doc)
		return true
	case .Doc_End:
		if !indexed {return false}
		doc.top = doc_max_top(doc, t, rows)
		return true
	case:
		return false
	}
	slot := 0
	if !indexed {
		ls, _ := base.pt_line_start_cap(&doc.pt, doc.cursor, RENDER_LINE_CAP)
		for r in 0 ..< rows {
			p, ok := table_row_start(doc, r)
			if !ok {break}
			if p == ls {slot = r;break}
		}
	}
	// Normalized on both sides, as the wheel does it: the header owns line 0, so a top
	// of 0 and a top on line 1 are the same place.
	if s, ok := table_data_start(doc); ok {doc.top = s}
	was := doc.top
	doc_scroll(doc, t, max(rows - 1, 1) * (1 if cmd == .Page_Down else -1), rows)
	if s, ok := table_data_start(doc); ok {doc.top = s}
	if indexed {return true}
	// The view could not move: the first or the last row there is.
	if doc.top == was {slot = 0 if cmd == .Page_Up else max(rows - 1, 0)}
	for ; slot >= 0; slot -= 1 {
		if p, ok := table_row_start(doc, slot); ok {
			doc.cursor, doc.anchor = p, p
			break
		}
	}
	return true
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
