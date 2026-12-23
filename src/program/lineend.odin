// Layer: program -- the "Line endings" command: the conversion itself is a text edit
// (doc_set_line_ending, doc.odin); this says what the user cannot see.
package main

import "core:fmt"
import base "src:base"

// A conversion shows in the footer, and so does a mode that changed with no line break
// to rewrite. The rest changes nothing on the screen, so it is said.
line_ending_dispatch :: proc(app: ^App, doc: ^Document, eol: base.Line_Ending) {
	if doc == nil || doc.kind != .Text {return}
	switch doc_set_line_ending(doc, eol) {
	case .Converted, .Mode_Only, .No_Memory: // notice_tick says the last one
	case .Same:
		app_note(app, fmt.tprintf("The line endings are %s already.", base.line_ending_name(eol)))
	case .Unreadable:
		app_error(app, "Could not change the line endings. A part of the file could not be read.")
	}
}

// The line ending for a command that writes the whole text again (Format Document): the
// one most of its line breaks have. Not the mode, which is what the first 4 KB said.
// The mode decides for a text with no line break, or as many of each.
eol_to_keep :: proc(text: []u8, mode: base.Line_Ending) -> base.Line_Ending {
	p: base.Eol_Pass
	base.eol_pass(&p, text, nil)
	if p.crlf != p.lf {return .CRLF if p.crlf > p.lf else .LF}
	return .CRLF if mode == .CRLF else .LF
}
