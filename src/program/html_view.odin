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

import "core:strings"
import base "src:base"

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
