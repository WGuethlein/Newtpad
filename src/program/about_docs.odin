// Layer: program -- the license terms and the third-party notices, inside the exe.
//
// Newtpad is one file, and most people get only that file. The terms they are
// said to accept, and the notices that parts of it must carry, therefore travel in
// it. About opens each one as a tab.
//
// THE TAB HAS NO FILE. Its text comes from the exe each time, so there is nothing
// on the disk that somebody can edit, that an update leaves behind with the terms of
// an older version, or that a session, Recent Files or Reopen Closed Tab can bring
// back. And it is READ-ONLY FOR GOOD: it has the Read view and no other, and takes no
// edit (about_tab_refuses).
//
// A tab with a text and no file is unsaved work everywhere else in Newtpad. This one
// is nobody's work, so whoever asks that question asks about_tab first: the session,
// the crash save, the message about lost work, the tear-off.
//
// Save As writes a copy, and as after every Save As the tab is that file from then
// on: an ordinary one, that can be edited. About then opens the exe's text again.
package main

import "core:strings"
import base "src:base"

ABOUT_LICENSE_TEXT :: #load("../../LICENSE.txt", string)
ABOUT_NOTICES_TEXT :: #load("../../THIRD-PARTY-NOTICES.txt", string)

About_Doc :: enum u8 {
	None,
	License,
	Notices,
}

// The tab's name, and its text (Markdown, both).
about_doc_name :: proc(which: About_Doc) -> (name, text: string) {
	switch which {
	case .None:
	case .License:
		return "Newtpad license terms", ABOUT_LICENSE_TEXT
	case .Notices:
		return "Third-party notices", ABOUT_NOTICES_TEXT
	}
	return "", ""
}

// Is this one of the two tabs? Contextless and two reads: the crash save asks it.
about_tab :: proc "contextless" (d: ^Document) -> bool {
	return d != nil && d.about != .None && d.path == ""
}

// The commands such a tab refuses: everything that changes the text, how it is
// saved, or the view. Save and Save As stay (both ask for a file name).
about_tab_refuses :: proc(cmd: Command_Id, d: ^Document) -> bool {
	if !about_tab(d) {return false}
	#partial switch cmd {
	case .Toggle_Preview, .Md_View_Set, .Show_As_Text, .Toggle_Wrap, .Toggle_Field_Wrap, .Toggle_Table, .Set_File_Type, .File_Type_Set, .Format_Document, .Md_Toggle_Task, .Reload, .Enc_UTF8, .Enc_UTF16LE, .Enc_CP1252, .Reopen_UTF8, .Reopen_UTF16LE, .Reopen_CP1252:
		return true
	}
	return command_mutates_doc(cmd)
}

// Open one of the two, or bring its tab to the front. Not through app_open_path:
// it is no file, and its view is no choice of the user's for other Markdown files.
about_doc_open :: proc(app: ^App, which: About_Doc) {
	_, text := about_doc_name(which)
	if text == "" {return}
	for d, i in app.docs {
		if about_tab(d) && d.about == which {
			app_activate(app, i)
			return
		}
	}
	d := new(Document)
	own := strings.clone(text)
	if len(own) != len(text) || !doc_from_content_into(d, transmute([]u8)own, "", .UTF8) {
		delete(own)
		free(d)
		app_note(app, "There is not enough memory to open this text.")
		return
	}
	d.about = which
	d.modified = false
	d.eol = base.detect_line_ending(d.original)
	doc_type_set(d, .Markdown, .Default)
	d.wrap, d.md_mode = true, .Preview
	app_activate(app, app_add(app, d))
}

// The license names the file with the notices, and the Read view draws a file name as
// a link. The tab has no folder to look in, and the text is in the exe: so the link
// opens the other tab. Three places ask, each before it looks for a file: whether it
// is a link at all (link_gate), what its tooltip says (link_tip_text), and the click.
ABOUT_NOTICES_FILE :: "THIRD-PARTY-NOTICES.txt"

about_tab_target :: proc(d: ^Document, target: string) -> bool {
	return about_tab(d) && target == ABOUT_NOTICES_FILE
}

// The click. True: answered. The tab opens at the frame's point, as after a press in
// About, because the caller still holds `d`.
about_tab_link :: proc(app: ^App, d: ^Document, target: string) -> bool {
	if !about_tab_target(d, target) {return false}
	app.sheet.about_doc = .Notices
	return true
}

// Once per frame, where the update worker's answer is taken: open what a press in
// About asked for. Not in the press itself, because the sheet's input runs while
// the frame still holds the tab that was in front; from here on it asks again.
about_doc_frame :: proc(app: ^App) {
	which := app.sheet.about_doc
	if which == .None {return}
	app.sheet.about_doc = .None
	about_doc_open(app, which)
}
