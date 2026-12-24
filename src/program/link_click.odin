// Layer: program -- the links of the preview pane (Read view, and the preview half of
// Split) under the pointer: a Ctrl+click, and the tooltip that says where one goes.
package main

import fmt "src:say"
import "core:hash"
import "core:strings"
import base "src:base"
import plat "src:platform"
import ui "src:ui"

// Follow the preview's link under a fresh Ctrl+press, and take the press. The loop
// calls this BEFORE the read-only swallow (frame_preview_select): that one clears
// every press over the pane, Ctrl or not, and a check behind it never sees one.
//
// The hit is md_preview_link_at's, the producer the underline, the hand cursor and
// the context menu read. Not for the editor's half: its links are on the cell grid,
// and the loop follows them where it places the caret. Returns the active document,
// which a link to a file changes.
frame_preview_link_click :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px, split_frac: f32, rows: int) -> (active: ^Document, taken: bool) {
	if doc == nil || doc.kind != .Text || doc.md_mode == .Off || doc.table || doc.filter {return doc, false}
	if !window.mouse_pressed || !plat.key_ctrl_down() || app_content_overlay_active(app) {return doc, false}
	W, H := f32(window.width), f32(window.height)
	h, found := md_preview_link_at(gfx, text, md_pdoc(doc), px, W, H, split_frac, f32(window.mouse_x), f32(window.mouse_y))
	if !found {return doc, false}
	active = doc
	switch {
	case h.action != .None:
	// The HTML reader's placeholder action is no link, and
	// html_action_frame has already taken its press.
	case h.missing != "":
		// A wikilink or embed with no note beside the file (P1): say so.
		app_note(app, fmt.tprintf("No note named %s beside this file.", h.missing))
	case HTML_VIEW && h.anchor != "":
		// The HTML reader's `#id`: scroll to it, open nothing.
		c, ok := md_scroll_ctx(gfx, text, md_pdoc(doc), px, W, H, split_frac)
		if !ok || !html_anchor_scroll(doc, &c, text, h.anchor, rows) {
			app_note(app, fmt.tprintf("No part of this file is named #%s.", h.anchor))
		}
	case:
		active = frame_link_follow(app, text, window, doc, h.text, h.link)
	}
	window.mouse_pressed = false
	window.mouse_down = false
	return active, true
}

// --- where a link goes ------------------------------------------------------------------
//
// The words of a link can name one address and open another, so the tooltip says the
// one that opens: the text plat.url_for_shell gives the browser, or the path that
// link_target_path gives Explorer. Never the text as written in the document.

Link_Tip :: struct {
	rect: ui.Rect,
	key:  int, // the words' hash: the same link over two lines is one target
	buf:  [1024]u8,
	n:    int, // 0: the pointer is on no link
}

// The preview's link under the pointer, for tooltip_target. Before tooltip_update, in
// the same frame: a resting pointer sends no other one.
link_tip_update :: proc(app: ^App, gfx: ^plat.Gfx, text: ^plat.Text, window: ^plat.Window, doc: ^Document, px: f32) {
	tip := &app.link_tip
	tip.n = 0
	if doc == nil || doc.kind != .Text || doc.md_mode == .Off || doc.table || doc.filter {return}
	cx, cy := title_pointer(window)
	h, found := md_preview_link_at(gfx, text, md_pdoc(doc), px, f32(window.width), f32(window.height), app.settings.split_frac, f32(cx), f32(cy))
	if !found || h.action != .None {return}
	s := link_tip_text(md_pdoc(doc), &h)
	tip.n = copy(tip.buf[:], s)
	tip.rect = {h.rect.pos.x, h.rect.pos.y, h.rect.size.x, h.rect.size.y}
	tip.key = int(hash.fnv32a(tip.buf[:tip.n]))
}

link_tip_text :: proc(doc: ^Document, h: ^Md_Link_Hit) -> string {
	HOW :: "  (Ctrl+click)"
	if h.missing != "" {return fmt.tprintf("No note named %s beside this file", h.missing)}
	if h.anchor != "" {return fmt.tprintf("#%s in this file%s", h.anchor, HOW)}
	if why := link_refusal(doc, h.text, h.link); why != "" {return why}
	raw := h.text[h.link.start:h.link.start + h.link.target_len]
	if h.link.kind == .URL {
		url, _ := plat.url_for_shell(raw) // link_refusal asked it already
		if site := link_tip_site(url); site != "" {return fmt.tprintf("%s: %s%s", site, url, HOW)}
		return fmt.tprintf("%s%s", url, HOW)
	}
	if about_tab_target(doc, raw) {return "Opens the notices" + HOW}
	path, ok := link_target_path(doc, raw)
	if !ok {return fmt.tprintf("Could not find %s", raw)}
	return fmt.tprintf("%s%s", path, HOW)
}

// The site alone, to stand before an address whose start does not show it: a name
// before an `@` ("https://bank.example@other.example"), or one so long that its end,
// the part that counts, can be cut off with the rest.
LINK_TIP_SITE_MAX :: 48
@(optimization_mode = "favor_size")
link_tip_site :: proc(url: string) -> string {
	i := strings.index(url, "://")
	if i < 0 {return ""}
	auth := url[i + 3:]
	if e := strings.index_any(auth, "/?#"); e >= 0 {auth = auth[:e]}
	site := auth[base.find_last_byte(auth, '@') + 1:]
	if len(site) == len(auth) && len(site) <= LINK_TIP_SITE_MAX {return ""}
	// Only ASCII is left in it (url_for_shell).
	if len(site) > LINK_TIP_SITE_MAX {return fmt.tprintf("…%s", site[len(site) - LINK_TIP_SITE_MAX:])}
	return site
}
