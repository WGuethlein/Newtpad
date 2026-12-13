// Layer: program -- the HTML reader view (HTML reader spec §5).
//
// The HTML source is converted (base.html_to_md) into a Markdown text, and the
// Markdown preview draws that text from a second, hidden Document: the SHADOW.
// This file owns the shadow's lifetime and the one accessor every preview call
// site goes through.
//
// T3 (this file's first part): the shadow, its one free site, md_pdoc, the sync
// map, and H4's fence answer. The worker, the swap's place rules (px carry, drag
// deferral) and the first-open prefix are T6. Until then NOTHING in the product
// builds a shadow: the Html row's reader is .None, so no tab gets Split or Read,
// and only the test modes call html_view_build_sync.
package main

import "core:fmt"
import "core:strings"
import base "src:base"
import plat "src:platform"

// On the real tab (Document.html). Only the fields T3 uses.
Html_View :: struct {
	shadow:    ^Document, // the current shadow; nil until the first build lands
	gen:       u64, // bumped at every swap; a Preview_Target from another gen is refused
	built_rev: u64, // the tab's revision the current shadow came from
}

// Every shadow's revision is at least this, and above every shadow's before it,
// whichever tab it belonged to. The spec asks for prev.revision + 1 (a new shadow
// at a freed shadow's address must not hit a cache keyed rawptr(doc) + revision);
// one counter for all shadows also covers the same address reused by ANOTHER tab's
// shadow, and the base keeps it clear of every revision a Markdown document reaches.
@(private = "file")
g_html_rev: u64 = 1 << 48

// Every swap's gen, process-wide. Per view it would restart at 1 after a free and
// a rebuild (a type change away and back), and a Preview_Target taken before the
// free would match the new view's gen and be accepted against a different shadow.
@(private = "file")
g_html_gen: u64

when NEWTPAD_TESTS {
	html_shadow_built: int // html_shadow_into calls
	html_shadow_freed: int // html_shadow_free calls that freed a shadow
	doc_type_resolve_count: int // doc_type_resolve calls (the shadow must make none)
}

// THE ACCESSOR (spec §5.4): the Document the preview reads and writes -- the
// shadow for a tab with an HTML reader, the tab itself otherwise. Everything the
// preview owns (md_top, md_sel_*, md_max*, md_slot*, the layout and its caches,
// links, images, folds, preview text) goes through it; the editor's state
// (md_mode, top, md_sync_top, caret, chrome, the menu's doc_gen) stays on the tab.
//
// It copies the tab's md_mode onto the shadow on EVERY call, so a hit-test in the
// same frame as Ctrl+M cannot see a stale mode: md_pane_box reads only kind and
// md_mode from the Document it is given, so the two boxes are then the same box.
md_pdoc :: proc(doc: ^Document) -> ^Document {
	if doc == nil || doc.html == nil || doc.html.shadow == nil {return doc}
	s := doc.html.shadow
	s.md_mode = doc.md_mode
	when ODIN_DEBUG {
		a0, a1, a2, a3, _ := md_pane_box(doc, 1280, 800, 0.5)
		b0, b1, b2, b3, _ := md_pane_box(s, 1280, 800, 0.5)
		assert(a0 == b0 && a1 == b1 && a2 == b2 && a3 == b3, "md_pdoc: the shadow's pane is not the tab's")
	}
	return s
}

// The tab's Preview_Target generation: 0 for every tab without a shadow.
html_gen :: proc(doc: ^Document) -> u64 {
	return doc.html.gen if doc != nil && doc.html != nil else 0
}

// Editor -> preview (spec §5.4): the shadow offset of the block that holds source
// offset `top`. The identity for every Markdown document.
md_sync_to_preview :: proc(doc: ^Document, top: int) -> int {
	if doc.html == nil || doc.html.shadow == nil {return top}
	return base.html_src_to_md(doc.html.shadow.html_out, top)
}

// Preview -> editor: the source line holding the block at shadow offset `md_off`,
// or `html` false (and `md_off` back) for a Markdown document. The line start is
// CAPPED (review #3): an uncapped pt_line_start on a one-line 100 MB page would
// read back to byte 0 on every wheel tick. When the cap is reached the floor is the
// top, as the editor's own upward scroll uses it (doc.odin, prev_row_start_capped).
@(optimization_mode = "favor_size")
md_sync_to_editor :: proc(doc: ^Document, md_off: int) -> (src: int, html: bool) {
	if doc.html == nil || doc.html.shadow == nil {return md_off, false}
	src, _ = base.pt_line_start_cap(&doc.pt, base.html_md_to_src(doc.html.shadow.html_out, md_off), RENDER_LINE_CAP)
	return src, true
}

// H4 (spec §3.9 item 9): the shadow's fence state at `top_byte`, from the
// converter's fence list -- exact at any depth, where the lexer's resync is a
// guess past LEX_RESYNC_WINDOW. A fence holds `top_byte` when it starts before it
// and ends after it: the opener line itself is outside (the walk reads it), the
// closer line inside (the walk closes on it). `fences` is in shadow order.
@(optimization_mode = "favor_size")
html_fence_seed :: proc(doc: ^Document, top_byte: int) -> (in_fence: Md_Fence, fence_lex: Lexer_Proc) {
	fs := doc.html_out.fences[:]
	lo, hi := 0, len(fs)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(fs[mid].start) < top_byte {lo = mid + 1} else {hi = mid}
	}
	if lo == 0 || top_byte >= int(fs[lo - 1].end) {return}
	f := fs[lo - 1]
	// The opener's run, past any container prefix (`> `, a list indent): the
	// converter writes backtick fences only, and the info word separately.
	buf: [RENDER_LINE_CAP]u8
	line, _, _ := md_line_at(doc, int(f.start), buf[:])
	n := 0
	if i := strings.index_byte(line, '`'); i >= 0 {
		for i + n < len(line) && line[i + n] == '`' {n += 1}
	}
	in_fence = {'`', u8(clamp(n, 3, 255))}
	fence_lex = md_fence_lexer(f.info)
	return
}

// THE ONE FREE SITE of a shadow (spec §5.1): the Document, then the side tables
// its text lives in, then the box. A shadow owns no image (md_img_owner names the
// tab), so this forgets none. `s^` is nil after.
@(optimization_mode = "favor_size")
html_shadow_free :: proc(s: ^^Document) {
	d := s^
	if d == nil {return}
	out := d.html_out
	doc_close(d)
	if out != nil {
		base.html_out_destroy(out)
		free(out)
	}
	free(d)
	s^ = nil
	when NEWTPAD_TESTS {html_shadow_freed += 1}
}

// The tab's reader state, all of it. From doc_close (the tab closes or reloads)
// and doc_type_set (the type stops being Html).
@(optimization_mode = "favor_size")
html_view_free :: proc(doc: ^Document) {
	v := doc.html
	if v == nil {return}
	html_shadow_free(&v.shadow)
	free(v)
	doc.html = nil
	// md_sync_top held a shadow offset; as a Markdown (or plain) tab it would be
	// read as the tab's own, and the preview would keep a stale top until the
	// editor scrolls. -1 makes the next frame re-derive it.
	doc.md_sync_top = -1
}

// Put `out` on screen as the tab's new shadow (spec §5.2's swap, the part T3
// needs): build it against the old one, bump gen, free the old one. The reader's
// place is re-derived from the editor on the next frame (md_sync_top no longer
// matches doc.top), which is the spec's rule for a partial shadow; T6 adds the
// px-preserving rule and the drag deferral. Takes ownership of `out`.
@(optimization_mode = "favor_size")
html_view_swap :: proc(doc: ^Document, out: ^base.Html_Out) {
	if doc.html == nil {doc.html = new(Html_View)}
	v := doc.html
	old := v.shadow
	s := new(Document)
	html_shadow_into(s, out, old, doc)
	g_html_rev = max(g_html_rev, s.revision) + 1
	s.revision = g_html_rev
	v.shadow = s
	g_html_gen += 1
	v.gen = g_html_gen
	v.built_rev = doc.revision
	html_shadow_free(&old)
	doc.md_sync_top = -1
}

// --- links, anchors, images (T5: hooks H5, H6, and the anchor click) -------------

// The resource a shadow destination `nwt:N` names, or ok false for anything else
// (the converter writes no other destination but `#id`).
@(optimization_mode = "favor_size")
html_res_of :: proc(doc: ^Document, url: string) -> (r: ^base.Html_Res, ok: bool) {
	if doc.html_out == nil || !strings.has_prefix(url, "nwt:") || len(url) == 4 || len(url) > 12 {return}
	n := 0
	for c in transmute([]u8)url[4:] {
		if c < '0' || c > '9' {return}
		n = n * 10 + int(c - '0')
	}
	if n >= len(doc.html_out.res) {return}
	return &doc.html_out.res[n], true
}

// H5 (spec §4.1, §4.3): what a shadow link span's destination stands for, as
// md_block_links hands it on -- the real target and its Link, or for `#id` the
// anchor. The ONE resolution: the underline, the hand cursor, the Ctrl+click and
// the context menu all read md_preview_link_at's hits, which come from here.
//
// A .Link_Url goes through link_whole (url_is_openable: the schemes a Markdown
// link may open). A .Link_Path is a path by the converter's classification -- not
// by looks_like_path's guess at a bare token -- so `photo.jpg` is a link here as
// `<a href>` made it one; link_resolve anchors it to the file's folder (the
// shadow's path is the tab's), refuses `..`, and stats it only through link_stat
// (plat.path_auto_readable), exactly as a Markdown link's target.
@(optimization_mode = "favor_size")
html_link_target :: proc(doc: ^Document, url: string) -> (target: string, l: Link, anchor: string, ok: bool) {
	if len(url) > 1 && url[0] == '#' {return url, {}, url[1:], true}
	r, rok := html_res_of(doc, url)
	if !rok {return}
	#partial switch r.kind {
	case .Link_Url:
		l, ok = link_whole(r.url)
		ok = ok && l.kind == .URL
	case .Link_Path:
		l, ok = Link{len = len(r.url), kind = .Path, target_len = len(r.url)}, len(r.url) > 0
	}
	return r.url, l, "", ok
}

// The anchor click (spec §4.3): the block that holds `id`, put at the top of the
// preview through md_preview_scroll, so in Split the editor follows. False when
// no element of the page is named `id`.
@(optimization_mode = "favor_size")
html_anchor_scroll :: proc(doc: ^Document, c: ^Md_Scroll_Ctx, t: ^plat.Text, id: string, rows: int) -> bool {
	pd := md_pdoc(doc)
	if pd.html_out == nil || c.doc != pd {return false}
	off, found := pd.html_out.anchors[id]
	if !found {return false}
	md_preview_scroll(doc, c, t, md_anchor_from_top(c, int(off)), rows)
	return true
}

// H6 (spec §4.2): lay out the shadow's image block `![alt|w](nwt:N)`. Sets e's
// image fields as md_embed_layout's Markdown branch does and returns "", or
// returns the notice the block shows instead.
//
//   Image_Local   -> beside the file (link_target_path), then md_img_request with
//                    the reader's formats: THE DOOR (plat.path_auto_readable) is
//                    inside it, so a refused path is never queued, never read.
//   Image_Data    -> a bytes job keyed by the converter's hash (md_img_request_data).
//   Image_Remote  -> never fetched here: the "waiting for consent" notice (T8 adds
//                    the action that gives the consent).
//   Image_Refused -> the reason, from the url the converter kept.
//
// A decoded image of 2 x 2 px or less (a lazy-load spacer) is dropped: no image,
// no notice, and a hairline's height -- not the spec's zero, because every block
// must advance the walk by more than 0 (md_layout_build's table separator rule).
@(optimization_mode = "favor_size")
html_embed :: proc(e: ^Md_Layout, doc: ^Document, emb: Md_Embed, measure: f32) -> string {
	r, ok := html_res_of(doc, emb.target)
	if !ok {return "This image could not be shown."}
	name := r.alt
	if name == "" {
		name = r.url
		if k := strings.last_index_any(name, "\\/"); k >= 0 {name = name[k + 1:]}
	}
	tp :: proc(parts: ..string) -> string {return strings.concatenate(parts, context.temp_allocator)}
	img: ^Md_Img
	abs := ""
	#partial switch r.kind {
	case .Image_Local:
		a, aok := link_target_path(doc, r.url)
		if !aok {return tp("“", name, "” could not be found.")}
		abs = a
		img = md_img_request(doc, abs, plat.IMAGE_FORMATS_READER)
	case .Image_Data:
		if r.alt == "" {name = ""}
		img = md_img_request_data(doc, fmt.tprintf("data|%x|%d", r.hash, len(r.url)), r.url)
	case .Image_Remote:
		return tp("Image from ", r.host, ": ", name)
	case:
		switch {
		case r.url == "data:":
			return "The image in this file is too large to show."
		case len(r.url) >= 7 && strings.equal_fold(r.url[:7], "http://"):
			return tp("Not loaded: ", r.host, " does not use a secure address.")
		case len(r.url) >= 8 && strings.equal_fold(r.url[:8], "https://"):
			return tp("Not loaded: ", r.host, " is on this computer or network.")
		}
		return "Not loaded: this image is on another computer."
	}
	what := tp("“", name, "”") if name != "" else "The image in this file"
	e.img_gen = g_md_img_gen
	switch img.state {
	case .Pending:
		e.img_wait = true
	case .Ready:
		if img.w <= 2 && img.h <= 2 {
			e.img_drop = true
			return ""
		}
		e.img_key = strings.clone(img.key)
		e.img_w, e.img_h = md_image_size(img.w, img.h, emb.sw, emb.sh, max(1, measure - e.indent))
	case .Missing:
		if abs != "" && !plat.path_auto_readable(abs) {return "Not loaded: this image is on another computer."}
		return tp(what, " could not be found.")
	case .Failed:
		return tp(what, " could not be shown.")
	case .Too_Large:
		return tp(what, " is too large to show.")
	}
	return ""
}

when NEWTPAD_TESTS {
	// Convert the whole tab now and swap: the synchronous build the test modes use
	// until T6's worker exists. Never called by the product.
	html_view_build_sync :: proc(doc: ^Document) -> bool {
		out := new(base.Html_Out)
		if !base.html_to_md(base.html_source_pt(&doc.pt), {}, nil, out) {
			base.html_out_destroy(out)
			free(out)
			return false
		}
		html_view_swap(doc, out)
		return true
	}
}
