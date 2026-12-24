// Layer: program -- letters that are typed while the text under them is read again.
//
// The first edit of a clean large file finds that another program replaced it
// (doc_source_fresh). The tab reads the new text, and that edit was aimed at a text that is
// not there any more. So were the letters after it: a person who types a sentence looks up
// at its end. Before, the first letter was dropped and the rest of the word went to the old
// place in the new text.
//
// So nothing edits that tab until the typing pauses, or the caret goes somewhere else. What
// is typed until then goes into an error card, with a button that copies it, as a cell does
// that cannot be written (table_lose).
package main

import fmt "src:say"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import base "src:base"

TYPED_HELD_MS :: 1000

Typed_Held :: struct {
	gen:            u64, // the tab; 0: none
	last:           time.Tick, // of the last key
	cursor, anchor: int,
	revision:       u64,
	text:           [dynamic]u8, // heap
	said:           [dynamic]u8, // heap: the text on the card
	copies:         bool, // the button that was pressed is that card's (table_lost_copy)
}

typed_held_begin :: proc(app: ^App, doc: ^Document) {
	h := &app.typed
	clear(&h.text)
	h.gen, h.last, h.cursor, h.anchor, h.revision = doc.gen, app_now(), doc.cursor, doc.anchor, doc.revision
}

// Is an edit of `doc` still one that was begun for the old text?
@(optimization_mode = "favor_size")
typed_held_on :: proc(app: ^App, doc: ^Document) -> bool {
	h := &app.typed
	if h.gen == 0 || doc == nil || h.gen != doc.gen {return false}
	if h.cursor != doc.cursor || h.anchor != doc.anchor || h.revision != doc.revision || time.duration_milliseconds(app_since(h.last)) >= TYPED_HELD_MS {
		h.gen = 0
		return false
	}
	return true
}

// An edit was refused (edit_may_begin): what it would have written is kept.
@(optimization_mode = "favor_size")
typed_held_rune :: proc(app: ^App, doc: ^Document, r: rune) {
	if app == nil || !typed_held_on(app, doc) {return}
	h := &app.typed
	h.last = app_now()
	b, n := utf8.encode_rune(r)
	append(&h.text, ..b[:n])
	typed_held_card(app, doc)
}

@(optimization_mode = "favor_size")
typed_held_command :: proc(app: ^App, doc: ^Document, cmd: Command_Id) {
	if app == nil || !typed_held_on(app, doc) {return}
	h := &app.typed
	h.last = app_now()
	#partial switch cmd {
	case .Insert_Newline:
		append(&h.text, '\n')
	case .Insert_Tab:
		append(&h.text, '\t')
	case .Backspace:
		if len(h.text) == 0 {return} // the notice of the refused key stays
		resize(&h.text, base.whole_back(h.text[:], len(h.text)))
		typed_held_card(app, doc)
	}
}

@(private = "file")
@(optimization_mode = "favor_size")
typed_held_card :: proc(app: ^App, doc: ^Document) {
	text := string(app.typed.text[:])
	if len(text) > 0 && strings.trim_space(text) == "" {return} // the notice of the refused key stays
	notice_clear_for(app, .Source_Reread, doc.gen)
	if text == "" {return}
	clear(&app.typed.said)
	append(&app.typed.said, text)
	notice_error(app, fmt.tprintf("%s changed on disk and was read again. What you typed is not in the new text: %s", doc_display_name(doc), lost_text_short(text)), .Source_Reread, {{"Copy the text", .Table_Copy_Lost, ""}}, doc.gen)
}
