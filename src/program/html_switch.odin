// Layer: program -- the switch for the HTML view: Write / Split / Read for an .html file.
//
//	build.bat html            a debug build with the view, build\newtpad-html.exe
//	-define:NEWTPAD_HTML_VIEW=true
//
// OFF, in debug and in release: the owner's decision of 2026-12-19 and 2026-12-24, no HTML
// view in 1.0. The code stays, and the gate builds it once with the switch on and runs its
// tests (step `htmlview`), so that it does not rot.
//
// What is behind it: html_view.odin and html_net.odin whole, and the places below that ask
// HTML_VIEW themselves. What is not: the colors of HTML, Format document for HTML (its own
// check reads a page with a part of base/html_reader.odin), HTML tags inside a Markdown
// note, and pictures in Markdown.
//
// WITH THE VIEW OFF an .html file is a text file with colors, like .xml:
//   - its type has no reader (FILE_TYPES), so no view, no switch in the footer, no submenu;
//   - what an older version stored is kept and not used: the lines `html_default` and
//     `html_remote_images` of settings.txt, a key for Html_Show_Remote_Images in keys.txt
//     (command_absent), and the view of a tab in the session (Document.md_kept).
package main

import "core:time"
import plat "src:platform"

HTML_VIEW :: #config(NEWTPAD_HTML_VIEW, false)

// A command that this build does not have. It is offered nowhere, and a line of keys.txt
// that names it is passed over without a word: the file is right for another version.
command_absent :: proc(cmd: Command_Id) -> bool {
	when HTML_VIEW {return false} else {return cmd == .Html_Show_Remote_Images}
}

// Is `doc` the hidden Document that the preview of an HTML tab draws (html_shadow_into)? The
// gate of every hook in markdown*.odin.
is_shadow :: #force_inline proc(doc: ^Document) -> bool {
	when HTML_VIEW {return doc != nil && doc.html_out != nil} else {return false}
}

// What the swap needs to place the reader: a scroll context over the new shadow.
// nil (a test's synchronous build) re-derives the place from the editor instead.
Html_Place :: struct {
	gfx:           ^plat.Gfx,
	text:          ^plat.Text,
	px:            f32,
	winw, winh:    f32,
	split:         f32,
	hold:          bool, // the preview's scrollbar thumb is being dragged: no swap now
}

Html_Action :: enum u8 {
	None,
	Allow, // "Show all images from the internet in this file (N sites)"
	Retry, // "Try again" after a failed download
}

when !HTML_VIEW {
	// What the rest of the program calls, for a build with no HTML view: no tab has a shadow,
	// and nothing is converted, asked for or fetched.
	Html_View :: struct {}
	g_html_act :: struct {
		on: bool,
	}{}

	md_pdoc :: #force_inline proc(doc: ^Document) -> ^Document {return doc}
	md_sync_to_preview :: #force_inline proc(doc: ^Document, top: int) -> int {return top}
	md_sync_to_editor :: #force_inline proc(doc: ^Document, md_off: int) -> (src: int, html: bool) {return md_off, false}
	md_preview_allow_at :: #force_inline proc(gfx: ^plat.Gfx, text: ^plat.Text, doc: ^Document, px, winw, winh, split_frac, mx, my: f32) -> (Md_Link_Hit, bool) {return {}, false}
	html_unready :: #force_inline proc(doc: ^Document) -> bool {return false}
	html_reads :: #force_inline proc(doc: ^Document) -> bool {return false}
	html_gen :: #force_inline proc(doc: ^Document) -> u64 {return 0}
	html_view_free :: #force_inline proc(doc: ^Document) {}
	html_view_note_edit :: #force_inline proc(doc: ^Document, at, removed, added: int, whole := false) {}
	html_view_wait_ms :: #force_inline proc(doc: ^Document, now: time.Tick) -> (ms: int, ok: bool) {return}
	html_reader_frame :: #force_inline proc(app: ^App, doc: ^Document, now: time.Tick, place: ^Html_Place) {}
	html_action_frame :: #force_inline proc(gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, split: f32, ctrl: bool) -> bool {return false}
	html_action_of :: #force_inline proc(doc: ^Document, url: string) -> Html_Action {return .None}
	html_anchor_scroll :: #force_inline proc(doc: ^Document, c: ^Md_Scroll_Ctx, t: ^plat.Text, id: string, rows: int) -> bool {return false}
	html_embed :: #force_inline proc(e: ^Md_Layout, doc: ^Document, emb: Md_Embed, measure: f32) -> (msg, act, act_url: string) {return}
	html_fence_seed :: #force_inline proc(doc: ^Document, top_byte: int) -> (in_fence: Md_Fence, fence_lex: Lexer_Proc) {return}
	html_link_target :: #force_inline proc(doc: ^Document, url: string) -> (target: string, l: Link, anchor: string, ok: bool) {return}
	html_remote_offer :: #force_inline proc(d: ^Document) -> bool {return false}
	html_allow :: #force_inline proc(tab: ^Document) {}
	html_net_stop :: #force_inline proc() -> bool {return true}
}

// --- the view that a tab had in a version with the HTML view ------------------------------

// The view of `doc` for the session, the closed tabs, the crash journal and a reload: the one
// it is in, or the one that it cannot have here (Document.md_kept), so that a version with the
// view finds it again. Contextless: the crash filter calls it.
doc_md_stored :: proc "contextless" (doc: ^Document) -> Md_Mode {
	when !HTML_VIEW {
		if doc.md_mode == .Off && !doc.table && (doc.file_type == .Html || doc.later != nil) {return doc.md_kept}
	}
	return doc.md_mode
}
